#include "vectormask.h"

#include <QPainter>
#include <QPainterPath>

#include <algorithm>
#include <cmath>
#include <numbers>
#include <vector>

namespace moga::vmask {
namespace {

double num(const QJsonObject &o, const char *key, double fallback)
{
    return o.value(QLatin1String(key)).toDouble(fallback);
}

QPainterPath painterPath(const QJsonObject &path, double ox, double oy, QSize size)
{
    const QJsonArray vs = path.value("vertices").toArray();
    const auto pt = [&](const QJsonObject &v, double dx, double dy) {
        return QPointF((v.value("x").toDouble() + dx + ox) * size.width(),
                       (v.value("y").toDouble() + dy + oy) * size.height());
    };
    QPainterPath out;
    if (vs.size() < 2)
        return out;
    const auto curve = [&](const QJsonObject &a, const QJsonObject &b) {
        out.cubicTo(pt(a, a.value("outX").toDouble(), a.value("outY").toDouble()),
                    pt(b, b.value("inX").toDouble(), b.value("inY").toDouble()), pt(b, 0, 0));
    };
    out.moveTo(pt(vs.at(0).toObject(), 0, 0));
    for (qsizetype i = 1; i < vs.size(); ++i)
        curve(vs.at(i - 1).toObject(), vs.at(i).toObject());
    if (path.value("closed").toBool(true) && vs.size() > 2) {
        curve(vs.last().toObject(), vs.at(0).toObject());
        out.closeSubpath();
    }
    return out;
}

void boxBlur(std::vector<quint8> &buffer, int w, int h, int radius)
{
    if (radius < 1)
        return;
    std::vector<quint8> mid(buffer.size());
    const double inv = 1.0 / (2 * radius + 1);
    const auto at = [](int v, int n) { return std::clamp(v, 0, n - 1); };
    for (int y = 0; y < h; ++y) {
        const quint8 *row = buffer.data() + size_t(y) * w;
        int sum = 0;
        for (int x = -radius; x <= radius; ++x)
            sum += row[at(x, w)];
        for (int x = 0; x < w; ++x) {
            mid[size_t(y) * w + x] = quint8(std::lround(sum * inv));
            sum -= row[at(x - radius, w)];
            sum += row[at(x + radius + 1, w)];
        }
    }
    for (int x = 0; x < w; ++x) {
        int sum = 0;
        for (int y = -radius; y <= radius; ++y)
            sum += mid[size_t(at(y, h)) * w + x];
        for (int y = 0; y < h; ++y) {
            buffer[size_t(y) * w + x] = quint8(std::lround(sum * inv));
            sum -= mid[size_t(at(y - radius, h)) * w + x];
            sum += mid[size_t(at(y + radius + 1, h)) * w + x];
        }
    }
}

void slidingExtreme(const std::vector<quint8> &src, std::vector<quint8> &out, int count, int radius, bool maximum)
{
    std::vector<int> queue(static_cast<size_t>(count) + 0);
    int head = 0, tail = 0, right = -1;
    for (int i = 0; i < count; ++i) {
        const int hi = std::min(count - 1, i + radius);
        while (right < hi) {
            ++right;
            while (tail > head) {
                const quint8 prev = src[size_t(queue[size_t(tail - 1)])];
                if (maximum ? prev <= src[size_t(right)] : prev >= src[size_t(right)])
                    --tail;
                else
                    break;
            }
            queue[size_t(tail++)] = right;
        }
        while (queue[size_t(head)] < i - radius)
            ++head;
        out[size_t(i)] = src[size_t(queue[size_t(head)])];
    }
}

void morph(std::vector<quint8> &buffer, int w, int h, int radius, bool maximum)
{
    std::vector<quint8> line(size_t(std::max(w, h))), filtered(size_t(std::max(w, h)));
    for (int y = 0; y < h; ++y) {
        std::copy_n(buffer.begin() + size_t(y) * w, w, line.begin());
        slidingExtreme(line, filtered, w, radius, maximum);
        std::copy_n(filtered.begin(), w, buffer.begin() + size_t(y) * w);
    }
    for (int x = 0; x < w; ++x) {
        for (int y = 0; y < h; ++y)
            line[size_t(y)] = buffer[size_t(y) * w + x];
        slidingExtreme(line, filtered, h, radius, maximum);
        for (int y = 0; y < h; ++y)
            buffer[size_t(y) * w + x] = filtered[size_t(y)];
    }
}

std::vector<quint8> rasterize(const QJsonObject &mask, QSize size)
{
    const int w = size.width(), h = size.height();
    std::vector<quint8> out(size_t(w) * h, 0);
    const QJsonObject path = pathOf(mask);
    const QJsonArray vs = path.value("vertices").toArray();
    if (vs.size() < 3 || !path.value("closed").toBool(true) || !mask.value("fillEnabled").toBool(true))
        return out;
    QImage image(size, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    {
        QPainter painter(&image);
        painter.setRenderHint(QPainter::Antialiasing);
        painter.setPen(Qt::NoPen);
        painter.setBrush(Qt::white);
        painter.drawPath(painterPath(path, num(mask, "offsetX", 0), num(mask, "offsetY", 0), size));
    }
    for (int y = 0; y < h; ++y) {
        const QRgb *row = reinterpret_cast<const QRgb *>(image.constScanLine(y));
        for (int x = 0; x < w; ++x)
            out[size_t(y) * w + x] = quint8(qAlpha(row[x]));
    }
    return out;
}

} // namespace

QByteArray coverage(const QJsonArray &masks, QSize size)
{
    const int w = size.width(), h = size.height();
    const size_t count = size_t(w) * h;
    std::vector<quint8> acc(count, 0);
    const double scale = h / 1080.0;
    bool first = true;
    for (const QJsonValue &value : masks) {
        const QJsonObject mask = value.toObject();
        const QString shape = mask.value("shape").toString();
        const QJsonObject path = mask.value("path").toObject();
        if (shape == QLatin1String("freeform")
            && (!path.value("closed").toBool(true) || path.value("vertices").toArray().size() < 3))
            continue;
        if (mask.value("paintStyle").toString("reveal").toLower() == QLatin1String("ontransparent"))
            continue;
        std::vector<quint8> cover = rasterize(mask, size);
        const double expansion = num(mask, "expansion", 0) * scale;
        if (std::abs(expansion) >= 0.5)
            morph(cover, w, h, std::max(1, int(std::lround(std::abs(expansion)))), expansion > 0);
        const double feather = std::max(0.0, num(mask, "feather", 0)) * scale;
        if (feather >= 1)
            boxBlur(cover, w, h, std::max(1, int(std::lround(feather / 2))));
        if (mask.value("inverted").toBool(false))
            for (quint8 &c : cover)
                c = quint8(255 - c);
        const double opacity = std::clamp(num(mask, "opacity", 1), 0.0, 1.0);
        if (opacity < 0.999)
            for (quint8 &c : cover)
                c = quint8(std::lround(c * opacity));
        const QString mode = mask.value("mode").toString("add");
        const bool subtract = mode == QLatin1String("subtract"), intersect = mode == QLatin1String("intersect");
        const bool difference = mode == QLatin1String("difference");
        for (size_t i = 0; i < count; ++i) {
            const double m = cover[i] / 255.0;
            const double prev = first ? (subtract || intersect ? 1.0 : 0.0) : acc[i] / 255.0;
            double v;
            if (subtract)
                v = prev * (1 - m);
            else if (intersect)
                v = prev * m;
            else if (difference)
                v = prev + m - 2 * prev * m;
            else
                v = prev + m - prev * m;
            acc[i] = quint8(std::lround(std::clamp(v, 0.0, 1.0) * 255));
        }
        first = false;
    }
    if (first) // nothing drew: nothing cuts
        return {};
    return QByteArray(reinterpret_cast<const char *>(acc.data()), qsizetype(count));
}

void apply(QImage &layer, const QJsonArray &masks)
{
    if (masks.isEmpty() || layer.isNull())
        return;
    const QByteArray cover = coverage(masks, layer.size());
    if (cover.isEmpty())
        return;
    if (layer.format() != QImage::Format_ARGB32_Premultiplied)
        layer = layer.convertToFormat(QImage::Format_ARGB32_Premultiplied);
    const int w = layer.width();
    for (int y = 0; y < layer.height(); ++y) {
        QRgb *row = reinterpret_cast<QRgb *>(layer.scanLine(y));
        const quint8 *c = reinterpret_cast<const quint8 *>(cover.constData()) + size_t(y) * w;
        for (int x = 0; x < w; ++x) {
            const int k = c[x];
            if (k == 255)
                continue;
            row[x] = k == 0 ? 0u : qRgba(qRed(row[x]) * k / 255, qGreen(row[x]) * k / 255,
                                       qBlue(row[x]) * k / 255, qAlpha(row[x]) * k / 255);
        }
    }
}

} // namespace moga::vmask
