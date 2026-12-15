#include "vectormask.h"

#include <QPainter>
#include <QPainterPath>
#include <QPen>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <numbers>
#include <vector>

namespace moga::vmask {
namespace {

double num(const QJsonObject &o, const char *key, double fallback)
{
    const double v = o.value(QLatin1String(key)).toDouble(fallback);
    // A project from outside can hold any width; the hardness blur grows with it, so it stops at 2000 pt.
    if (std::strcmp(key, "strokeWidth") == 0)
        return std::isfinite(v) ? std::clamp(v, 0.0, 2000.0) : 0.0;
    return v;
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

struct Pt { QPointF p; double d; };

// The path as a polyline in pixels with its running length (the Bézier is sampled like the Mac does).
std::vector<Pt> samplePath(const QJsonObject &path, double ox, double oy, QSize size)
{
    const QJsonArray vs = path.value("vertices").toArray();
    std::vector<Pt> out;
    if (vs.size() < 2)
        return out;
    const bool closed = path.value("closed").toBool(true) && vs.size() > 2;
    const qsizetype segs = closed ? vs.size() : vs.size() - 1;
    const auto pt = [&](const QJsonObject &v, double dx, double dy) {
        return QPointF((v.value("x").toDouble() + dx + ox) * size.width(),
                       (v.value("y").toDouble() + dy + oy) * size.height());
    };
    double total = 0;
    for (qsizetype s = 0; s < segs; ++s) {
        const QJsonObject a = vs.at(s).toObject(), b = vs.at((s + 1) % vs.size()).toObject();
        const QPointF p0 = pt(a, 0, 0), p1 = pt(a, a.value("outX").toDouble(), a.value("outY").toDouble());
        const QPointF p2 = pt(b, b.value("inX").toDouble(), b.value("inY").toDouble()), p3 = pt(b, 0, 0);
        const auto len = [](QPointF u, QPointF v) { return std::hypot(v.x() - u.x(), v.y() - u.y()); };
        const double chord = len(p0, p3), ctrl = len(p0, p1) + len(p1, p2) + len(p2, p3);
        const int steps = std::max(8, std::min(96, int(std::lround(std::max(chord, ctrl) / 6))));
        for (int j = 0; j <= steps; ++j) {
            if (s > 0 && j == 0)
                continue;
            const double t = double(j) / steps, m = 1 - t;
            const QPointF q = m * m * m * p0 + 3 * m * m * t * p1 + 3 * m * t * t * p2 + t * t * t * p3;
            if (!out.empty())
                total += len(out.back().p, q);
            out.push_back({q, total});
        }
    }
    return out;
}

std::vector<std::vector<Pt>> trimmed(const std::vector<Pt> &pts, double startPct, double endPct, double offsetDeg)
{
    const double total = pts.back().d;
    const double a = std::clamp(startPct, 0.0, 100.0) / 100, b = std::clamp(endPct, 0.0, 100.0) / 100;
    const double lo = std::min(a, b), hi = std::max(a, b);
    if (hi - lo <= 0.0005)
        return {};
    const double off = std::fmod(offsetDeg / 360.0, 1.0);
    const auto slice = [&](double u0, double u1) {
        const double d0 = std::clamp(u0, 0.0, 1.0) * total, d1 = std::clamp(u1, 0.0, 1.0) * total;
        std::vector<Pt> res;
        if (d1 <= d0 + 0.05)
            return res;
        for (size_t i = 0; i + 1 < pts.size(); ++i) {
            const Pt &pa = pts[i], &pb = pts[i + 1];
            if (pb.d < d0)
                continue;
            if (pa.d > d1)
                break;
            const double span = std::max(0.0001, pb.d - pa.d);
            if (pa.d < d0 && pb.d >= d0)
                res.push_back({pa.p + (pb.p - pa.p) * ((d0 - pa.d) / span), d0});
            else if (res.empty())
                res.push_back(pa);
            if (pb.d <= d1) {
                res.push_back(pb);
            } else {
                res.push_back({pa.p + (pb.p - pa.p) * ((d1 - pa.d) / span), d1});
                break;
            }
        }
        return res;
    };
    if (hi - lo >= 0.999)
        return {pts};
    double s0 = std::fmod(lo + off, 1.0), s1 = std::fmod(hi + off, 1.0);
    if (s0 < 0) s0 += 1;
    if (s1 < 0) s1 += 1;
    std::vector<std::vector<Pt>> out;
    if (s0 < s1) {
        auto p = slice(s0, s1);
        if (p.size() >= 2) out.push_back(std::move(p));
    } else {
        auto p1 = slice(s0, 1.0), p2 = slice(0.0, s1);
        if (p1.size() >= 2) out.push_back(std::move(p1));
        if (p2.size() >= 2) out.push_back(std::move(p2));
    }
    return out;
}

// The After Effects stroke of a mask (Trim Paths, Dashes, Cap/Join/Miter, Taper, Wave), in white.
void drawStroke(QPainter &painter, const QJsonObject &mask, const QJsonObject &path, QSize size)
{
    const double scale = size.height() / 1080.0;
    const double lineW = std::max(1.0, num(mask, "strokeWidth", 0) * scale);
    const std::vector<Pt> sampled = samplePath(path, num(mask, "offsetX", 0), num(mask, "offsetY", 0), size);
    if (sampled.size() < 2 || sampled.back().d <= 0.5)
        return;
    const double trimStart = num(mask, "trimStart", 0), trimEnd = num(mask, "trimEnd", 100);
    const auto pieces = trimmed(sampled, trimStart, trimEnd, num(mask, "trimOffset", 0));
    if (pieces.empty())
        return;
    const QString capName = mask.value("strokeCap").toString("round").toLower();
    const QString joinName = mask.value("strokeJoin").toString("round").toLower();
    const Qt::PenCapStyle cap = capName == "butt" || capName == "flat" ? Qt::FlatCap
                              : capName == "square" ? Qt::SquareCap : Qt::RoundCap;
    const Qt::PenJoinStyle join = joinName == "miter" ? Qt::SvgMiterJoin
                                : joinName == "bevel" ? Qt::BevelJoin : Qt::RoundJoin;
    const double dashLength = num(mask, "dashLength", 0), dashGap = num(mask, "dashGap", 0);
    const double taperStartLen = num(mask, "taperStartLength", 0), taperEndLen = num(mask, "taperEndLength", 0);
    const bool hasTaper = taperStartLen > 0.01 || taperEndLen > 0.01;
    const bool hasWave = num(mask, "waveAmount", 0) > 0.01;
    const bool hasDash = dashLength > 0.25;
    const double dLen = std::max(1.0, dashLength * scale);
    const double dGap = std::max(1.0, (dashGap > 0.25 ? dashGap : dashLength) * scale);
    const double dOff = num(mask, "dashOffset", 0) * scale;

    if (!hasTaper && !hasWave) {
        QPen pen(Qt::white, lineW, Qt::SolidLine, cap, join);
        pen.setMiterLimit(std::max(1.0, num(mask, "miterLimit", 4)));
        if (hasDash) {
            pen.setDashPattern({dLen / lineW, dGap / lineW});
            pen.setDashOffset(dOff / lineW);
        }
        painter.setPen(pen);
        painter.setBrush(Qt::NoBrush);
        for (const auto &piece : pieces) {
            QPainterPath sub(piece[0].p);
            for (size_t k = 1; k < piece.size(); ++k)
                sub.lineTo(piece[k].p);
            if (path.value("closed").toBool(true) && std::abs(trimStart) < 0.01 && std::abs(trimEnd - 100) < 0.01
                && pieces.size() == 1)
                sub.closeSubpath();
            painter.drawPath(sub);
        }
        return;
    }

    // Variable width: a quad per sample step.
    const double tsl = std::clamp(taperStartLen, 0.0, 100.0) / 100, tel = std::clamp(taperEndLen, 0.0, 100.0) / 100;
    const double tsw = std::clamp(num(mask, "taperStartWidth", 0), 0.0, 100.0) / 100;
    const double tew = std::clamp(num(mask, "taperEndWidth", 0), 0.0, 100.0) / 100;
    const double amp = std::clamp(num(mask, "waveAmount", 0), 0.0, 100.0) / 100;
    const double waveLen = std::max(4.0, num(mask, "waveLength", 40) * scale);
    const double wavePhase = num(mask, "wavePhase", 0) * std::numbers::pi / 180;
    const double period = dLen + dGap;
    painter.setPen(Qt::NoPen);
    painter.setBrush(Qt::white);
    for (const auto &piece : pieces) {
        const double start = piece.front().d, plen = std::max(1.0, piece.back().d - start);
        const auto halfWidth = [&](double d) {
            const double u = std::clamp((d - start) / plen, 0.0, 1.0);
            double f = 1;
            if (tsl > 0.001 && u < tsl) {
                const double t = u / tsl;
                f *= tsw + (1 - tsw) * t * t * (3 - 2 * t);
            }
            if (tel > 0.001 && u > 1 - tel) {
                const double t = (1 - u) / tel;
                f *= tew + (1 - tew) * t * t * (3 - 2 * t);
            }
            if (amp > 0.001)
                f *= std::max(0.05, 1.0 + amp * 0.65 * std::sin((d - start) / waveLen * 2 * std::numbers::pi + wavePhase));
            return std::max(0.35, lineW * 0.5 * f);
        };
        for (size_t k = 0; k + 1 < piece.size(); ++k) {
            const Pt &a = piece[k], &b = piece[k + 1];
            if (hasDash) {
                double m = std::fmod((a.d + b.d) * 0.5 - start + dOff, period);
                if (m < 0) m += period;
                if (m > dLen)
                    continue;
            }
            const double rA = halfWidth(a.d), rB = halfWidth(b.d);
            const double dx = b.p.x() - a.p.x(), dy = b.p.y() - a.p.y(), len = std::hypot(dx, dy);
            if (len <= 0.01)
                continue;
            const QPointF n(-dy / len, dx / len);
            painter.drawPolygon(QPolygonF({a.p + n * rA, b.p + n * rB, b.p - n * rB, a.p - n * rA}));
            if (rA >= 0.75)
                painter.drawEllipse(a.p, rA, rA);
        }
        if (cap == Qt::RoundCap) {
            const double r = std::max(0.5, lineW * 0.5 * (tel > 0.001 ? tew : 1.0));
            painter.drawEllipse(piece.back().p, r, r);
        }
    }
}

// Coverage of a mask's fill and (unless `strokeToo` is false) its stroke.
std::vector<quint8> rasterize(const QJsonObject &mask, QSize size, bool strokeToo = true, bool fillToo = true)
{
    const int w = size.width(), h = size.height();
    std::vector<quint8> out(size_t(w) * h, 0);
    const QJsonObject path = pathOf(mask);
    const qsizetype count = path.value("vertices").toArray().size();
    const bool closed = path.value("closed").toBool(true);
    const bool fill = fillToo && count >= 3 && closed && mask.value("fillEnabled").toBool(true);
    const bool stroke = strokeToo && num(mask, "strokeWidth", 0) > 0 && count >= 2;
    if (!fill && !stroke)
        return out;
    QImage image(size, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    {
        QPainter painter(&image);
        painter.setRenderHint(QPainter::Antialiasing);
        if (fill) {
            painter.setPen(Qt::NoPen);
            painter.setBrush(Qt::white);
            painter.drawPath(painterPath(path, num(mask, "offsetX", 0), num(mask, "offsetY", 0), size));
        }
        if (stroke)
            drawStroke(painter, mask, path, size);
    }
    for (int y = 0; y < h; ++y) {
        const QRgb *row = reinterpret_cast<const QRgb *>(image.constScanLine(y));
        for (int x = 0; x < w; ++x)
            out[size_t(y) * w + x] = quint8(qAlpha(row[x]));
    }
    // Brush hardness softens the edge of the stroke.
    const double hardness = std::clamp(num(mask, "brushHardness", 100), 0.0, 100.0);
    if (stroke && hardness < 99) {
        const double soft = (1.0 - hardness / 100) * num(mask, "strokeWidth", 0) * (h / 1080.0) * 0.45;
        if (soft >= 1)
            boxBlur(out, w, h, std::max(1, int(std::lround(soft))));
    }
    return out;
}

bool strokeable(const QJsonObject &mask)
{
    return num(mask, "strokeWidth", 0) > 0 && pathOf(mask).value("vertices").toArray().size() >= 2;
}

bool closedFill(const QJsonObject &mask)
{
    const QJsonObject path = pathOf(mask);
    return mask.value("fillEnabled").toBool(true) && path.value("closed").toBool(true)
           && path.value("vertices").toArray().size() >= 3;
}

// Which masks cut ("reveal") and which paint their stroke over the picture.
bool cuts(const QJsonObject &mask)
{
    const QString style = mask.value("paintStyle").toString("reveal").toLower();
    if (style == QLatin1String("ontransparent"))
        return false;
    if (style == QLatin1String("onoriginal") || mask.value("strokeColor").isObject())
        return closedFill(mask);
    return true;
}

// The stroke is painted over the picture instead of being part of the cut.
bool strokeSeparate(const QJsonObject &mask)
{
    return mask.value("paintStyle").toString("reveal").toLower() == QLatin1String("onoriginal")
           || mask.value("strokeColor").isObject();
}

bool paints(const QJsonObject &mask)
{
    const QString style = mask.value("paintStyle").toString("reveal").toLower();
    return strokeable(mask) && (style == QLatin1String("onoriginal") || style == QLatin1String("ontransparent")
                                || mask.value("strokeColor").isObject());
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
        if (shape == QLatin1String("freeform") && !strokeable(mask)
            && (!path.value("closed").toBool(true) || path.value("vertices").toArray().size() < 3))
            continue;
        if (!cuts(mask))
            continue;
        // A coloured (or on-original) stroke is painted over the picture, not cut into it.
        std::vector<quint8> cover = rasterize(mask, size, !strokeSeparate(mask));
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
    if (layer.format() != QImage::Format_ARGB32_Premultiplied)
        layer = layer.convertToFormat(QImage::Format_ARGB32_Premultiplied);
    QJsonArray active, painted;
    bool onlyTransparent = true;
    for (const QJsonValue &value : masks) {
        const QJsonObject mask = value.toObject();
        const QJsonObject path = pathOf(mask);
        const bool openDead = mask.value("shape").toString() == QLatin1String("freeform")
                              && (!path.value("closed").toBool(true) || path.value("vertices").toArray().size() < 3);
        if (openDead && !strokeable(mask))
            continue;
        active.append(mask);
        if (mask.value("paintStyle").toString("reveal").toLower() != QLatin1String("ontransparent"))
            onlyTransparent = false;
        if (paints(mask))
            painted.append(mask);
    }
    if (active.isEmpty())
        return;
    if (onlyTransparent) {
        layer.fill(Qt::transparent);
    } else {
        const QByteArray cover = coverage(active, layer.size());
        if (!cover.isEmpty()) {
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
    }
    // The strokes with a colour of their own (or painted on the original / on transparent).
    const QSize size = layer.size();
    const double scale = size.height() / 1080.0;
    for (const QJsonValue &value : painted) {
        const QJsonObject mask = value.toObject();
        const QJsonObject col = mask.value("strokeColor").toObject();
        const double alphaMul = std::clamp(num(mask, "opacity", 1) * num(mask, "strokeOpacity", 1)
                                               * col.value("a").toDouble(1), 0.0, 1.0);
        if (alphaMul <= 0.001)
            continue;
        std::vector<quint8> cover = rasterize(mask, size, true, false);
        double blur = std::max(0.0, num(mask, "feather", 0)) * scale * 0.45;
        const double hardness = std::clamp(num(mask, "brushHardness", 100), 0.0, 100.0);
        if (hardness < 99)
            blur += (1.0 - hardness / 100) * num(mask, "strokeWidth", 0) * scale * 0.35;
        if (blur >= 0.5)
            boxBlur(cover, size.width(), size.height(), std::max(1, int(std::lround(blur))));
        const double r = std::clamp(col.value("r").toDouble(1), 0.0, 1.0), g = std::clamp(col.value("g").toDouble(1), 0.0, 1.0),
                     b = std::clamp(col.value("b").toDouble(1), 0.0, 1.0);
        for (int y = 0; y < size.height(); ++y) {
            QRgb *row = reinterpret_cast<QRgb *>(layer.scanLine(y));
            const quint8 *c = cover.data() + size_t(y) * size.width();
            for (int x = 0; x < size.width(); ++x) {
                if (!c[x])
                    continue;
                const double a = c[x] / 255.0 * alphaMul, keep = 1 - a;
                row[x] = qRgba(int(std::lround(r * 255 * a + qRed(row[x]) * keep)),
                               int(std::lround(g * 255 * a + qGreen(row[x]) * keep)),
                               int(std::lround(b * 255 * a + qBlue(row[x]) * keep)),
                               int(std::lround(255 * a + qAlpha(row[x]) * keep)));
            }
        }
    }
}

} // namespace moga::vmask
