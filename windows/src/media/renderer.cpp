#include "renderer.h"

#include "captionpaint.h"
#include "clipfx.h"
#include "looks.h"
#include "particles.h"
#include "primitives.h"
#include "fxstack.h"
#include "fxcatalog.h"
#include "gpu.h"
#include "blend.h"
#include "layer3d.h"
#include "shadow3d.h"
#include "motionblur.h"
#include "vectormask.h"

#include "timeline.h"
#include "transitions.h"
#include "textanimation.h"
#include "videosource.h"

#include <QFile>
#include <QFileInfo>
#include <QFont>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QHash>
#include <QImageReader>
#include <QJsonDocument>
#include <QMutex>
#include <QMutexLocker>
#include <QPainter>
#include <QPainterPath>
#include <QPen>
#include <QSet>
#include <QTextLayout>

#include <algorithm>
#include <cmath>
#include <numbers>
#include <vector>

namespace moga {
namespace {

constexpr int kMaxDecoders = 8;
constexpr qint64 kMaxStillBytes = 256 * 1024 * 1024;

double number(const QJsonObject &o, const char *key, double fallback = 0)
{
    return o.value(QLatin1String(key)).toDouble(fallback);
}

QColor color(const QJsonObject &o, const QColor &fallback)
{
    if (o.isEmpty())
        return fallback;
    const auto channel = [&o](const char *key) { return float(std::clamp(number(o, key), 0.0, 1.0)); };
    return QColor::fromRgbF(channel("r"), channel("g"), channel("b"), channel("a"));
}

QPainter::CompositionMode blendMode(const QString &name)
{
    static const QHash<QString, QPainter::CompositionMode> modes{
        {QStringLiteral("darken"), QPainter::CompositionMode_Darken},
        {QStringLiteral("multiply"), QPainter::CompositionMode_Multiply},
        {QStringLiteral("colorBurn"), QPainter::CompositionMode_ColorBurn},
        {QStringLiteral("lighten"), QPainter::CompositionMode_Lighten},
        {QStringLiteral("screen"), QPainter::CompositionMode_Screen},
        {QStringLiteral("colorDodge"), QPainter::CompositionMode_ColorDodge},
        {QStringLiteral("add"), QPainter::CompositionMode_Plus},
        {QStringLiteral("overlay"), QPainter::CompositionMode_Overlay},
        {QStringLiteral("softLight"), QPainter::CompositionMode_SoftLight},
        {QStringLiteral("hardLight"), QPainter::CompositionMode_HardLight},
        {QStringLiteral("difference"), QPainter::CompositionMode_Difference},
        {QStringLiteral("exclusion"), QPainter::CompositionMode_Exclusion},
    };
    return modes.value(name, QPainter::CompositionMode_SourceOver);
}

// MOGA: the track matte (MatteMode, like the Deathcore matte composite): the other clip's alpha
// or luminance, read from its premultiplied image, cuts this one. The premultiplied channels
// already fold their alpha, so scaling every channel by the coverage is the whole story.
void matteCut(QImage &layer, const QImage &matte, const QString &mode)
{
    if (layer.isNull() || matte.isNull() || layer.size() != matte.size())
        return;
    if (layer.format() != QImage::Format_ARGB32_Premultiplied)
        layer = layer.convertToFormat(QImage::Format_ARGB32_Premultiplied);
    const bool inverted = mode == QLatin1String("alphaInverted") || mode == QLatin1String("lumaInverted");
    const bool luma = mode.startsWith(QLatin1String("luma"));
    for (int y = 0; y < layer.height(); ++y) {
        QRgb *row = reinterpret_cast<QRgb *>(layer.scanLine(y));
        const QRgb *cut = reinterpret_cast<const QRgb *>(matte.constScanLine(y));
        for (int x = 0; x < layer.width(); ++x) {
            double cover = luma
                ? (0.2126 * qRed(cut[x]) + 0.587 * qGreen(cut[x]) + 0.114 * qBlue(cut[x])) / 255.0
                : qAlpha(cut[x]) / 255.0;
            cover = inverted ? 1.0 - cover : cover;
            cover = std::clamp(cover, 0.0, 1.0);
            row[x] = qRgba(int(qRed(row[x]) * cover), int(qGreen(row[x]) * cover),
                           int(qBlue(row[x]) * cover), int(qAlpha(row[x]) * cover));
        }
    }
}

// MOGA: a vector shape (ShapeSpec) is drawn as a full-frame image, transparent outside the
// shape, like the Mac's ShapeRenderer. width/height are fractions of the frame's short side;
// star and polygon vertices follow Shape.swift's unitVertices (radius 1, first tip up) stretched
// so the drawn bounds are the requested size; the outline is pixels of a 1080-high frame. Shapes
// do not change between frames, so results are cached briefly.
QImage shapeImage(const QJsonObject &spec, const QColor &fill, const QSize &canvas)
{
    static QMutex mutex;
    static QHash<QString, QImage> cache;
    const QString key = QString::fromUtf8(QJsonDocument(spec).toJson(QJsonDocument::Compact).toHex())
        + QStringLiteral("|%1|%2x%3").arg(fill.rgba()).arg(canvas.width()).arg(canvas.height());
    QMutexLocker lock(&mutex);
    if (const auto hit = cache.constFind(key); hit != cache.constEnd())
        return hit.value();

    const int w = canvas.width(), h = canvas.height();
    if (w <= 0 || h <= 0)
        return {};
    const auto kind = spec.value(QLatin1String("kind")).toString(QLatin1String("rectangle"));
    const bool rectangle = kind == QLatin1String("rectangle");
    const bool ellipse = kind == QLatin1String("ellipse");
    const bool pointy = kind == QLatin1String("triangle") || kind == QLatin1String("polygon")
        || kind == QLatin1String("star");
    if (!rectangle && !ellipse && !pointy)
        return {}; // the caller keeps a plain solid on the track, like an unknown spec on the Mac

    const double shortSide = std::min(w, h);
    const double hw = std::max(0.5, number(spec, "width", 0.5) * shortSide / 2.0);
    const double hh = std::max(0.5, number(spec, "height", 0.5) * shortSide / 2.0);
    const double cx = w / 2.0, cy = h / 2.0;
    const QRectF box(cx - hw, cy - hh, hw * 2, hh * 2);

    QPainterPath path;
    if (rectangle) {
        const double r = std::min(hw, hh) * std::clamp(number(spec, "corner", 0.0), 0.0, 100.0) / 100.0;
        if (r > 0.5)
            path.addRoundedRect(box, r, r);
        else
            path.addRect(box);
    } else if (ellipse) {
        path.addEllipse(box);
    } else {
        // Regular polygon or star on the unit circle, first tip up, stretched into the box. The
        // Mac draws these on a Core Graphics canvas whose y grows up, and Core Image flips that
        // back; here the same figure lands on screen, so the sign flips once.
        int n = std::clamp(int(number(spec, "points", 5.0)), 3, 12);
        const bool star = kind == QLatin1String("star");
        if (star)
            n *= 2;
        const double inner = std::clamp(number(spec, "inner", 45.0), 10.0, 90.0) / 100.0;
        std::vector<QPointF> unit;
        unit.reserve(n);
        double minX = 1, minY = 1, maxX = -1, maxY = -1;
        for (int i = 0; i < n; ++i) {
            const double a = std::numbers::pi / 2 + i * 2 * std::numbers::pi / n;
            const double radius = star && i % 2 == 1 ? inner : 1.0;
            const QPointF v(std::cos(a) * radius, std::sin(a) * radius);
            minX = std::min(minX, v.x()), maxX = std::max(maxX, v.x());
            minY = std::min(minY, v.y()), maxY = std::max(maxY, v.y());
            unit.push_back(v);
        }
        const double spanX = maxX - minX, spanY = maxY - minY;
        const double stretchX = spanX > 1e-9 ? hw * 2 / spanX : hw;
        const double stretchY = spanY > 1e-9 ? hh * 2 / spanY : hh;
        for (int i = 0; i < n; ++i) {
            const double x = cx - hw + (unit[size_t(i)].x() - minX) * stretchX;
            const double y = cy - hh + (maxY - unit[size_t(i)].y()) * stretchY;
            if (i == 0)
                path.moveTo(x, y);
            else
                path.lineTo(x, y);
        }
        path.closeSubpath();
    }

    QImage image(w, h, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    QPainter painter(&image);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.fillPath(path, fill);
    const double outline = number(spec, "outline", 0.0);
    if (outline > 0.01) {
        QPen pen(color(spec.value(QLatin1String("outlineColor")).toObject(), QColor(Qt::white)));
        pen.setWidthF(std::max(1.0, outline * h / 1080.0));
        pen.setJoinStyle(Qt::MiterJoin);
        painter.setPen(pen);
        painter.drawPath(path);
    }
    painter.end();

    if (cache.size() > 16)
        cache.clear();
    cache.insert(key, image);
    return image;
}

// Basic colour correction: the grade's sliders and wheels (GradeRecipe.apply), then the keyframed
// exposure, contrast and saturation.
struct Grade {
    double gain = 1, temperature = 0, tint = 0, contrast = 1, saturation = 1;
    double range[3][3] = {}; // shadows, midtones, highlights
    bool active = false;


    static Grade of(const Clip &clip, double u)
    {
        Grade g;
        const QJsonObject o = clip.raw.value(QLatin1String("grade")).toObject();
        if (!o.value(QLatin1String("off")).toBool()) {
            // Animated channels replace their static base. Never apply an exposure twice.
            const auto channel = [&](const QString &name, const char *field, double divisor=1.) {
                return timeline::animValue(clip,name,u).value_or(number(o,field)/divisor);
            };
            g.gain = std::exp2(channel("exposure","exposure"));
            g.temperature = channel("color.temp","temperature") / 50 * 0.12;
            g.tint = channel("color.tint","tint") / 50 * 0.1;
            g.contrast = 1 + channel("contrast","contrast",50) * 0.6;
            g.saturation = 1 + channel("saturation","saturation",100);
            const char *wheels[3] = {"shadows", "midtones", "highlights"};
            const char *levels[3] = {"shadowsLevel", "midtonesLevel", "highlightsLevel"};
            bool wheeled = false;
            for (int i = 0; i < 3; ++i) {
                const QJsonObject w = o.value(QLatin1String(wheels[i])).toObject();
                const double x = number(w, "x"), y = number(w, "y");
                const double m = std::min(1.0, std::hypot(x, y)) * 0.22;
                const double a = std::atan2(y, x), third = 2 * std::numbers::pi / 3;
                const double level = std::clamp(number(o, levels[i]), -100.0, 100.0) / 100 * 0.2;
                for (int c = 0; c < 3; ++c) {
                    g.range[i][c] = (m > 0 ? std::cos(a - c * third) * m : 0) + level;
                    wheeled = wheeled || g.range[i][c] != 0;
                }
            }
            g.active = wheeled || g.gain != 1 || g.temperature != 0 || g.tint != 0 || g.contrast != 1 || g.saturation != 1;
        }
        return g;
    }

    void apply(QImage &image) const
    {
        if (!active)
            return;
        image = image.convertToFormat(QImage::Format_ARGB32);
        {
            // The same grade on the GPU (media/gpu.cpp) when a Direct3D 11 device is alive.
            gpu::GradeParams params;
            params.gain = gain;
            params.temperature = temperature;
            params.tint = tint;
            params.contrast = contrast;
            params.saturation = saturation;
            for (int i = 0; i < 3; ++i)
                for (int ch = 0; ch < 3; ++ch)
                    params.range[i][ch] = range[i][ch];
            if (gpu::grade(image, params))
                return;
        }
        for (int y = 0; y < image.height(); ++y) {
            QRgb *line = reinterpret_cast<QRgb *>(image.scanLine(y));
            for (int x = 0; x < image.width(); ++x) {
                const QRgb p = line[x];
                double r = qRed(p) / 255.0, g = qGreen(p) / 255.0, b = qBlue(p) / 255.0;
                if (active) {
                    r = r * gain + temperature;
                    g = g * gain - tint;
                    b = b * gain - temperature;
                    const double l = std::clamp(0.2126 * r + 0.7152 * g + 0.0722 * b, 0.0, 1.0);
                    const double sh = 1 - l, mid = 4 * l * (1 - l);
                    r += range[0][0] * sh + range[1][0] * mid + range[2][0] * l;
                    g += range[0][1] * sh + range[1][1] * mid + range[2][1] * l;
                    b += range[0][2] * sh + range[1][2] * mid + range[2][2] * l;
                    r = (r - 0.5) * contrast + 0.5;
                    g = (g - 0.5) * contrast + 0.5;
                    b = (b - 0.5) * contrast + 0.5;
                    const double l2 = 0.2126 * r + 0.7152 * g + 0.0722 * b;
                    r = l2 + (r - l2) * saturation;
                    g = l2 + (g - l2) * saturation;
                    b = l2 + (b - l2) * saturation;
                }

                line[x] = qRgba(int(std::clamp(r, 0.0, 1.0) * 255 + 0.5), int(std::clamp(g, 0.0, 1.0) * 255 + 0.5),
                                int(std::clamp(b, 0.0, 1.0) * 255 + 0.5), qAlpha(p));
            }
        }
    }
};

// Three box blurs of the alpha channel, close to a Gaussian.
void blurAlpha(std::vector<uint8_t> &alpha, int w, int h, int radius)
{
    if (radius < 1)
        return;
    std::vector<uint8_t> line(size_t(std::max(w, h)));
    const auto pass = [&](uint8_t *start, int count, int step) {
        int sum = 0;
        const int size = 2 * radius + 1;
        for (int i = 0; i < count; ++i)
            line[size_t(i)] = start[i * step];
        for (int i = 0; i <= radius && i < count; ++i)
            sum += line[size_t(i)];
        for (int i = 0; i < count; ++i) {
            start[i * step] = uint8_t(sum / size);
            if (i + radius + 1 < count)
                sum += line[size_t(i + radius + 1)];
            if (i - radius >= 0)
                sum -= line[size_t(i - radius)];
        }
    };
    for (int n = 0; n < 3; ++n) {
        for (int y = 0; y < h; ++y)
            pass(alpha.data() + size_t(y) * size_t(w), w, 1);
        for (int x = 0; x < w; ++x)
            pass(alpha.data() + x, h, w);
    }
}

// Three box blurs of the four premultiplied channels, close to a Gaussian: the 3D depth of field
// (the Mac composites it with CIGaussianBlur; Qt has no such filter here, so the pixels are blurred
// in place). `radius` is the Gaussian sigma in pixels of this image.
QImage blurRGBA(const QImage &input, double radius)
{
    if (radius < 0.35 || input.isNull())
        return input;
    QImage work = input.convertToFormat(QImage::Format_ARGB32_Premultiplied);
    QImage out(work.size(), QImage::Format_ARGB32_Premultiplied);
    const int w = work.width(), h = work.height();
    const int r = std::clamp(int(std::round(radius)), 1, 160);
    if (gpu::blurBox(work, r))
        return work;
    const int size = 2 * r + 1;
    const auto pass = [&](bool horizontal) {
        const int lines = horizontal ? h : w, count = horizontal ? w : h;
        for (int line = 0; line < lines; ++line) {
            const auto pixelAt = [&](int i) {
                i = std::clamp(i, 0, count - 1);
                return horizontal ? work.pixel(i, line) : work.pixel(line, i);
            };
            int sr = 0, sg = 0, sb = 0, sa = 0;
            for (int i = -r; i <= r; ++i) {
                const QRgb p = pixelAt(i);
                sr += qRed(p); sg += qGreen(p); sb += qBlue(p); sa += qAlpha(p);
            }
            for (int i = 0; i < count; ++i) {
                const QRgb o = qRgba(sr / size, sg / size, sb / size, sa / size);
                if (horizontal) out.setPixel(i, line, o); else out.setPixel(line, i, o);
                const QRgb add = pixelAt(std::min(i + r + 1, count - 1)), sub = pixelAt(i - r);
                sr += qRed(add) - qRed(sub); sg += qGreen(add) - qGreen(sub);
                sb += qBlue(add) - qBlue(sub); sa += qAlpha(add) - qAlpha(sub);
            }
        }
        work = out.copy();
    };
    for (int n = 0; n < 3; ++n) {
        pass(true);
        pass(false);
    }
    return work;
}

void finishLayer(QImage &layer, const QJsonObject &raw)
{
    const int w=layer.width(), h=layer.height();
    const double k=h/1080.;
    QJsonObject shadow=raw.value("dropShadow").toObject();
    std::vector<uint8_t> alpha(size_t(w)*size_t(h));
    auto soften = [&](const QImage &image,double blur) {
        for (int y=0;y<h;++y) {
            const auto *line = reinterpret_cast<const QRgb *>(image.constScanLine(y));
            for (int x=0;x<w;++x) alpha[size_t(y)*w+x]=uint8_t(qAlpha(line[x]));
        }
        blurAlpha(alpha,w,h,qRound(std::clamp(blur,0.,300.)*k/3));
    };
    if (clipfx::enabled(raw,"mask")) {
        const auto m=raw.value("mask").toObject();
        QImage matte(layer.size(),QImage::Format_ARGB32_Premultiplied);
        const bool invert=m.value("keepOutside").toBool();
        matte.fill(invert ? Qt::white : Qt::transparent);
        const double mw=std::max(1.,number(m,"width",.6)*w), mh=std::max(1.,number(m,"height",.6)*h);
        const auto r=std::min(mw,mh)*std::clamp(number(m,"corners"),0.,100.)/200;
        {
            QPainter p(&matte);
            p.setRenderHint(QPainter::Antialiasing);
            p.translate(number(m,"x",.5)*w,number(m,"y",.5)*h);
            p.rotate(number(m,"rotation"));
            if (invert) p.setCompositionMode(QPainter::CompositionMode_DestinationOut);
            p.setPen(Qt::NoPen);
            p.setBrush(Qt::white);
            p.drawRoundedRect(QRectF(-mw/2,-mh/2,mw,mh),r,r);
        }
        if (number(m,"feather")>0) {
            soften(matte,number(m,"feather"));
            for (int y=0;y<h;++y) {
                auto *row=reinterpret_cast<QRgb *>(matte.scanLine(y));
                for (int x=0;x<w;++x) row[x]=qRgba(0,0,0,alpha[size_t(y)*w+x]);
            }
        }
        QPainter cut(&layer);
        cut.setCompositionMode(QPainter::CompositionMode_DestinationIn);
        cut.drawImage(0,0,matte);
        const double strength=std::clamp(number(m,"shadow")/100,0.,1.);
        if (strength>0 && !shadow.value("on").toBool())
            shadow={{"on",true},{"opacity",.8*strength},{"blur",12+48*strength},{"distance",4+14*strength}};
    }
    if (!shadow.value("on").toBool()) return;
    soften(layer,number(shadow,"blur",14));
    const auto tone=color(shadow.value("color").toObject(),Qt::black);
    const auto opacity=std::clamp(number(shadow,"opacity",.6),0.,1.);
    QImage under(layer.size(),QImage::Format_ARGB32_Premultiplied);
    for (int y=0;y<h;++y) {
        auto *row=reinterpret_cast<QRgb *>(under.scanLine(y));
        for (int x=0;x<w;++x)
            row[x]=qPremultiply(qRgba(tone.red(),tone.green(),tone.blue(),qRound(alpha[size_t(y)*w+x]*opacity)));
    }
    QPainter p(&layer);
    p.setCompositionMode(QPainter::CompositionMode_DestinationOver);
    p.drawImage(0,qRound(std::clamp(number(shadow,"distance",5),-500.,500.)*k),under);
}

QString substituteFamily(const QString &family)
{
    static const QHash<QString, QString> substitutes{
        {"Helvetica", "Arial"},          {"Helvetica Neue", "Arial"},   {"SF Pro", "Segoe UI"},
        {"SF Pro Display", "Segoe UI"},  {"SF Pro Text", "Segoe UI"},   {".AppleSystemUIFont", "Segoe UI"},
        {"Avenir", "Segoe UI"},          {"Avenir Next", "Segoe UI"},   {"Menlo", "Consolas"},
        {"Monaco", "Consolas"},          {"SF Mono", "Consolas"},       {"Courier", "Courier New"},
        {"Times", "Times New Roman"},    {"Futura", "Century Gothic"},  {"Optima", "Candara"},
        {"Gill Sans", "Gill Sans MT"},   {"Baskerville", "Baskerville Old Face"}};
    return substitutes.value(family, QStringLiteral("Segoe UI"));
}

// A title with its outline and shadow, on a picture padded around the text's box.
QImage titleImage(const QJsonObject &style, QSize canvas, double time = 0, double length = 0)
{
    const QString text = style.value(QLatin1String("string")).toString();
    if (text.isEmpty() || !qobject_cast<QGuiApplication *>(QCoreApplication::instance()))
        return {};
    const double k = canvas.height() / 1080.0;
    const double size = std::clamp(number(style, "size", 110) * k, 1.0, 4000.0);
    // "" is the system font; Mac families missing here get the closest Windows one. The project
    // keeps the name it has.
    QFont font = QGuiApplication::font();
    const QString family = style.value(QLatin1String("fontName")).toString();
    if (!family.isEmpty())
        font.setFamilies({family, substituteFamily(family), QStringLiteral("Arial")});
    font.setPixelSize(std::max(1, int(std::lround(size))));
    font.setBold(style.value(QLatin1String("bold")).toBool(true));

    QString wrapped = text;
    wrapped.replace(QLatin1Char('\n'), QChar::LineSeparator);
    QTextLayout layout(wrapped, font);
    QTextOption option;
    option.setWrapMode(QTextOption::WrapAtWordBoundaryOrAnywhere);
    layout.setTextOption(option);
    const double limit = canvas.width() * 0.94;
    double widest = 0, height = 0;
    layout.beginLayout();
    for (QTextLine line = layout.createLine(); line.isValid(); line = layout.createLine()) {
        line.setLineWidth(limit);
        line.setPosition(QPointF(0, height));
        height += line.height();
        widest = std::max(widest, line.naturalTextWidth());
    }
    layout.endLayout();

    const QJsonObject outline = style.value(QLatin1String("outline")).toObject();
    const QJsonObject shadow = style.value(QLatin1String("shadow")).toObject();
    const double outlineWidth = !outline.isEmpty() && outline.value(QLatin1String("on")).toBool(true)
        ? std::max(0.0, number(outline, "width", 6)) * k : 0;
    const bool shadowed = !shadow.isEmpty() && shadow.value(QLatin1String("on")).toBool(true);
    const double blur = shadowed ? std::max(0.0, number(shadow, "blur", 14)) * k : 0;
    const double distance = shadowed ? number(shadow, "distance", 5) * k : 0;
    const bool animated = style.value("animation").isObject();
    const TextAnimation motion(style.value("animation").toObject());
    const double margin = !animated ? 0 : motion.preset == "pop" ? .1*std::max(widest,height)
        : motion.preset == "slide" || motion.preset == "rise" || motion.preset == "drop" ? motion.distance*k : 0;
    const double pad = std::ceil(margin + size * 0.25 + outlineWidth + blur * 1.5 + std::abs(distance));
    const int w = int(std::ceil(widest) + pad * 2), h = int(std::ceil(height) + pad * 2);
    if (w <= 0 || h <= 0 || w >= 16384 || h >= 16384)
        return {};

    QImage letters(w, h, QImage::Format_ARGB32_Premultiplied);
    letters.fill(Qt::transparent);
    {
        QPainter painter(&letters);
        painter.setRenderHint(QPainter::Antialiasing);
        const QColor fill = color(style.value(QLatin1String("color")).toObject(), Qt::white);
        const auto draw = [&](const QPainterPath &path) {
            if (outlineWidth > 0) {
                const QColor edge = color(outline.value(QLatin1String("color")).toObject(), Qt::black);
                painter.strokePath(path, QPen(edge, outlineWidth * 2, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
            }
            painter.fillPath(path, fill);
        };
        if (animated)
            motion.paint(painter,layout,wrapped,widest,pad,k,time,length,draw);
        else {
            QPainterPath path;
            for (int i = 0; i < layout.lineCount(); ++i) {
                const QTextLine line = layout.lineAt(i);
                const QString part = wrapped.mid(line.textStart(), line.textLength()).remove(QChar::LineSeparator);
                const double x = pad + (widest - line.naturalTextWidth()) / 2;
                path.addText(QPointF(x, pad + line.y() + line.ascent()), font, part);
            }
            path.setFillRule(Qt::WindingFill);
            draw(path);
        }
    }
    if (!shadowed)
        return letters;

    std::vector<uint8_t> mask(size_t(w) * size_t(h));
    for (int y = 0; y < h; ++y) {
        const QRgb *line = reinterpret_cast<const QRgb *>(letters.constScanLine(y));
        for (int x = 0; x < w; ++x)
            mask[size_t(y) * size_t(w) + size_t(x)] = uint8_t(qAlpha(line[x]));
    }
    blurAlpha(mask, w, h, int(std::lround(blur / 3)));
    const QColor tone = color(shadow.value(QLatin1String("color")).toObject(), Qt::black);
    const double opacity = std::clamp(number(shadow, "opacity", 0.6), 0.0, 1.0);
    QImage under(w, h, QImage::Format_ARGB32_Premultiplied);
    for (int y = 0; y < h; ++y) {
        QRgb *line = reinterpret_cast<QRgb *>(under.scanLine(y));
        for (int x = 0; x < w; ++x) {
            const int a = int(mask[size_t(y) * size_t(w) + size_t(x)] * opacity);
            line[x] = qPremultiply(qRgba(tone.red(), tone.green(), tone.blue(), a));
        }
    }
    QImage out(w, h, QImage::Format_ARGB32_Premultiplied);
    out.fill(Qt::transparent);
    QPainter painter(&out);
    painter.drawImage(QPointF(0, distance), under);
    painter.drawImage(0, 0, letters);
    painter.end();
    return out;
}

// Keeps the left part of a canvas-sized layer, with the soft edge and faint glow of the Mac wipe.
void wipe(QImage &layer, double raw)
{
    const double p = raw * raw * (3 - 2 * raw);
    const double glowStrength = 0.35 * std::sin(raw * std::numbers::pi);
    const auto smoothstep = [](double a, double b, double x) {
        const double k = std::clamp((x - a) / (b - a), 0.0, 1.0);
        return k * k * (3 - 2 * k);
    };
    const int w = layer.width();
    std::vector<double> keep(static_cast<size_t>(w)), glow(static_cast<size_t>(w));
    for (int x = 0; x < w; ++x) {
        const double u = (x + 0.5) / w;
        keep[size_t(x)] = raw >= 1 ? 1 : raw <= 0 ? 0 : smoothstep(p + 0.02, p - 0.02, u);
        glow[size_t(x)] = smoothstep(0.04, 0, std::abs(u - p)) * glowStrength;
    }
    for (int y = 0; y < layer.height(); ++y) {
        QRgb *line = reinterpret_cast<QRgb *>(layer.scanLine(y));
        for (int x = 0; x < w; ++x) {
            const QRgb c = line[x];
            const int a = qAlpha(c);
            const double g = glow[size_t(x)], m = keep[size_t(x)];
            const auto mix = [a, g, m](int v) { return int((v + (a - v) * g) * m + 0.5); };
            line[x] = qRgba(mix(qRed(c)), mix(qGreen(c)), mix(qBlue(c)), int(a * m + 0.5));
        }
    }
}

} // namespace

struct FrameRenderer::Impl {
    struct Decoder {
        QString path;
        std::unique_ptr<VideoSource> source;
        quint64 usedInFrame = 0;
    };

    std::vector<Decoder> decoders;
    QHash<QString, QImage> stills;
    QHash<QByteArray, QImage> titles;
    QHash<QString, primitives::Mesh> models; // .moga3d primitives, by asset path
    QSet<QString> badModels;                 // files that are not a .moga3d primitive (not tried again)
    qint64 stillBytes = 0;
    quint64 frame = 0;
    const Composition *current = nullptr; // the composition being drawn: parents are looked up here
    // The viewer's 3D inspection camera (preview only): when it is not Active the 3D layers are drawn
    // through it instead of the composition's camera (Mac TimelineCompositor viewportOverride).
    const l3d::InspectState *inspect = nullptr;
    // What the shadow-casting lights of the composition being drawn see, and each caster's number in it.
    const std::vector<shadow3d::Map> *shadows = nullptr;
    QHash<QString, int> casterIds;

    // The parents of a clip, nearest first. A clip is never its own ancestor, and a parent that is
    // gone ends the chain (ParentChain.of).
    QList<const Clip *> ancestors(const Clip &clip) const { return current ? ancestorsIn(*current, clip) : QList<const Clip *>{}; }
    static QList<const Clip *> ancestorsIn(const Composition &comp, const Clip &clip)
    {
        QList<const Clip *> out;
        QSet<QString> seen{clip.id};
        QString id = clip.raw.value(QLatin1String("layer3D")).toObject().value(QLatin1String("parentID")).toString();
        while (!id.isEmpty() && !seen.contains(id)) {
            const Clip *parent = nullptr;
            for (const Clip &c : comp.clips)
                if (c.id == id)
                    parent = &c;
            if (!parent)
                break;
            seen.insert(id);
            out.append(parent);
            id = parent->raw.value(QLatin1String("layer3D")).toObject().value(QLatin1String("parentID")).toString();
        }
        return out;
    }

    // A decoder for `path` not yet used in this frame, preferring the one that reaches `seconds`
    // without seeking: two clips of one file in a transition each keep their own.
    VideoSource *decoder(const QString &path, double seconds)
    {
        Decoder *best = nullptr;
        double bestReach = 0;
        for (Decoder &candidate : decoders) {
            if (candidate.path != path || candidate.usedInFrame == frame)
                continue;
            const double reach = candidate.source->reach(seconds);
            const double score = reach < 0 ? 1e12 : reach;
            if (!best || score < bestReach) {
                best = &candidate;
                bestReach = score;
            }
        }
        if (!best) {
            auto source = std::make_unique<VideoSource>();
            if (!source->open(path))
                return nullptr;
            if (int(decoders.size()) >= kMaxDecoders) {
                const auto oldest = std::min_element(decoders.begin(), decoders.end(),
                    [](const Decoder &a, const Decoder &b) { return a.usedInFrame < b.usedInFrame; });
                decoders.erase(oldest);
            }
            decoders.push_back({path, std::move(source), 0});
            best = &decoders.back();
        }
        best->usedInFrame = frame;
        return best->source.get();
    }

    QImage still(const QString &path)
    {
        if (const auto it = stills.constFind(path); it != stills.constEnd())
            return *it;
        QImageReader reader(path);
        reader.setAutoTransform(true);
        QImage image = reader.read();
        if (image.isNull()) { // formats Qt has no plugin for
            VideoSource source;
            if (source.open(path))
                image = source.frameAt(0, QSize(16384, 16384));
        }
        if (!image.isNull())
            image = image.convertToFormat(image.hasAlphaChannel() ? QImage::Format_ARGB32_Premultiplied
                                                                  : QImage::Format_RGB32);
        if (stillBytes + image.sizeInBytes() > kMaxStillBytes) {
            stills.clear();
            stillBytes = 0;
        }
        stillBytes += image.sizeInBytes();
        stills.insert(path, image);
        return image;
    }

    QImage title(const QJsonObject &style, QSize canvas)
    {
        const QByteArray key = QJsonDocument(style).toJson(QJsonDocument::Compact)
            + QByteArray::number(canvas.width()) + 'x' + QByteArray::number(canvas.height());
        if (const auto it = titles.constFind(key); it != titles.constEnd())
            return *it;
        if (titles.size() > 64)
            titles.clear();
        const QImage image = titleImage(style, canvas);
        titles.insert(key, image);
        return image;
    }

    // The mesh of a .moga3d primitive, read once and kept.
    const primitives::Mesh *model(const QString &path)
    {
        if (const auto it = models.constFind(path); it != models.constEnd())
            return &it.value();
        if (badModels.contains(path))
            return nullptr;
        QFile file(path);
        if (!file.open(QIODevice::ReadOnly)) {
            badModels.insert(path);
            return nullptr;
        }
        const QFileInfo info(path);
        const auto parsed = primitives::parseModel(file.readAll(), info.suffix().toLower(), info.absolutePath());
        if (!parsed) {
            badModels.insert(path);
            return nullptr;
        }
        return &models.insert(path, *parsed).value();
    }

    // Draws a composition at `time` over `target` (the canvas).
    void compose(const Project &project, const Composition &comp, double time, QImage &target, int depth)
    {
        // A nested composition has its own scene: the outer one's parents and shadows come back after it.
        struct Restore {
            Impl &impl;
            const Composition *comp;
            const std::vector<shadow3d::Map> *shadows;
            QHash<QString, int> casters;
            ~Restore()
            {
                impl.current = comp;
                impl.shadows = shadows;
                impl.casterIds = casters;
            }
        } restore{*this, current, shadows, casterIds};
        current = &comp;
        shadows = nullptr;
        casterIds.clear();
        QList<QString> mattes;
        QHash<QString, QImage> matteImages;
        for (const Clip &c : comp.clips) {
            const QString matte = c.raw.value(QLatin1String("matteClipID")).toString();
            if (!matte.isEmpty())
                mattes.append(matte);
        }
        if (!mattes.isEmpty()) {
            // The matte providers are drawn once and stay out of the mix (like the Mac's
            // isMatte layers). Hidden tracks skip, so a hidden matte simply stops cutting.
            for (const Track &track : comp.videoTracks) {
                if (track.hidden)
                    continue;
                const QList<const Clip *> clips = timeline::trackClips(comp, track.id);
                for (qsizetype i = 0; i < clips.size(); ++i) {
                    const Clip &clip = *clips.at(i);
                    if (!mattes.contains(clip.id) || clip.kind == QLatin1String("audio")
                        || clip.kind == QLatin1String("text"))
                        continue;
                    const timeline::Plan plan = timeline::transitionPlan(project, comp.fps, clips, i);
                    if (time < clip.start - 1e-9 || time >= clip.end())
                        continue;
                    QImage scratch(target.size(), QImage::Format_ARGB32_Premultiplied);
                    scratch.fill(Qt::transparent);
                    drawClip(project, clip, plan, time, scratch, depth, &matteImages);
                    matteImages.insert(clip.id, std::move(scratch));
                }
            }
        }
        struct Item {
            const Clip *clip;
            timeline::Plan plan;
            bool threeD;
            double depth;
        };
        std::vector<Item> items;
        const l3d::Camera camera = cameraFor(comp, time, target.size());
        for (const Track &track : comp.videoTracks) {
            if (track.hidden)
                continue;
            const QList<const Clip *> clips = timeline::trackClips(comp, track.id);
            for (qsizetype i = 0; i < clips.size(); ++i) {
                const Clip &clip = *clips.at(i);
                if (clip.kind == QLatin1String("camera") || clip.kind == QLatin1String("light"))
                    continue; // they shape the 3D layers and draw nothing
                // A transition reaches at most its own length past a clip's edges.
                const double margin = std::max(
                    clip.transitionIn ? clip.transitionIn->duration : 0.0,
                    i + 1 < clips.size() && clips.at(i + 1)->transitionIn ? clips.at(i + 1)->transitionIn->duration : 0.0);
                if (time < clip.start - margin || time >= clip.end() + margin || mattes.contains(clip.id))
                    continue;
                const timeline::Plan plan = timeline::transitionPlan(project, comp.fps, clips, i);
                if (time < clip.start - plan.leadIn - 1e-9 || time >= clip.end() + plan.tailOut - 1e-9)
                    continue;
                const bool threeD = isThreeD(clip);
                items.push_back({&clip, plan, threeD,
                                 threeD ? l3d::depthOf(camera, l3d::point(worldModel(clip, ancestors(clip), time, target.size(), unitOf(target.size())),
                                                                          {0, 0, 0}))
                                        : 0.0});
            }
        }
        // 3D layers next to each other draw far to near; a flat layer in between keeps its place.
        for (size_t i = 0; i < items.size();) {
            if (!items[i].threeD) {
                ++i;
                continue;
            }
            size_t j = i;
            while (j < items.size() && items[j].threeD)
                ++j;
            std::stable_sort(items.begin() + qptrdiff(i), items.begin() + qptrdiff(j),
                             [](const Item &a, const Item &b) { return a.depth > b.depth; });
            i = j;
        }
        std::vector<shadow3d::Map> maps;
        {
            std::vector<l3d::Light> casting;
            for (const l3d::Light &l : lightsAt(comp, time, target.size()))
                if (l.castsShadows && (l.kind == QLatin1String("spot") || l.kind == QLatin1String("directional")))
                    casting.push_back(l);
            std::vector<shadow3d::Caster> casters;
            if (!casting.empty())
                for (const Item &item : items)
                    if (item.threeD || item.clip->kind == QLatin1String("model3D"))
                        addCaster(project, *item.clip, time, target.size(), depth, casters);
            if (!casters.empty())
                for (const l3d::Light &l : casting)
                    if (auto map = shadow3d::Map::build(l, casters))
                        maps.push_back(std::move(*map));
        }
        if (!maps.empty())
            shadows = &maps;
        for (const Item &item : items)
            drawClip(project, *item.clip, item.plan, time, target, depth,
                     matteImages.isEmpty() ? nullptr : &matteImages);
    }

    // ---- 3D ---------------------------------------------------------------------------------------

    static bool isThreeD(const Clip &clip)
    {
        return clip.kind != QLatin1String("audio") && clip.kind != QLatin1String("camera")
            && clip.kind != QLatin1String("light")
            && clip.raw.value(QLatin1String("layer3D")).toObject().value(QLatin1String("is3D")).toBool();
    }

    static double layerValue(const Clip &c, const char *track, double u, double fallback)
    {
        return timeline::animValue(c, QLatin1String(track), u).value_or(fallback);
    }

    // One step of a layer's chain at timeline time `tt`. Only a layer with its 3D switch on turns
    // in 3D or leaves Z = 0; the others stay flat.
    // Depths are stored in project pixels: on a smaller canvas (the preview) they shrink with it, so it shows
    // the export's perspective (Mac unitScale).
    static double unitOf(const Composition &comp, QSize canvas) { return double(canvas.height()) / std::max(1, comp.height); }
    double unitOf(QSize canvas) const { return current ? unitOf(*current, canvas) : 1.0; }
    static l3d::Local localOf(const Clip &c, double tt, double unit)
    {
        const double u = std::clamp(tt, c.start, c.end()) - c.start;
        const timeline::Framing g = timeline::framing(c, u);
        l3d::Local l;
        l.x = g.x;
        l.y = g.y;
        l.anchorX = g.anchorX;
        l.anchorY = g.anchorY;
        l.scale = g.scale;
        l.rotZ = g.rotation;
        if (isThreeD(c)) {
            const QJsonObject o = c.raw.value(QLatin1String("layer3D")).toObject();
            l.z = layerValue(c, "posZ", u, o.value("posZ").toDouble()) * unit;
            l.rotX = layerValue(c, "rotX", u, o.value("rotX").toDouble());
            l.rotY = layerValue(c, "rotY", u, o.value("rotY").toDouble());
            l.anchorZ = o.value("anchorZ").toDouble() * unit;
            if (!timeline::animValue(c, QStringLiteral("rotation"), u))
                l.rotZ = o.value("rotZ").toDouble();
        }
        return l;
    }

    // The layer's place in the world: its parents' steps from the farthest, then its own.
    static l3d::Mat4 worldModel(const Clip &clip, const QList<const Clip *> &parents, double tt, QSize canvas, double unit)
    {
        l3d::Mat4 m;
        for (qsizetype i = parents.size() - 1; i >= 0; --i)
            m = m * l3d::localMatrix(localOf(*parents.at(i), tt, unit), canvas.width(), canvas.height());
        return m * l3d::localMatrix(localOf(clip, tt, unit), canvas.width(), canvas.height());
    }

    // The world matrix of a .moga3d solid: its own step scales the unit solid uniformly (Mac: the
    // model node's scale is uniform) at a quarter of the frame per unit, placed like the plane
    // layers (parents included).
    static l3d::Mat4 meshWorld(const Clip &clip, const QList<const Clip *> &parents, double tt, QSize canvas, double unit)
    {
        l3d::Mat4 m;
        for (qsizetype i = parents.size() - 1; i >= 0; --i)
            m = m * l3d::localMatrix(localOf(*parents.at(i), tt, unit), canvas.width(), canvas.height());
        const l3d::Local l = localOf(clip, tt, unit);
        const double ax = l.anchorX * canvas.width(), ay = l.anchorY * canvas.height();
        const double solid = std::max(1.0, canvas.height() / 4.0);
        const l3d::Mat4 own = l3d::translation(l.x * canvas.width() + ax, l.y * canvas.height() + ay, l.z + l.anchorZ)
            * l3d::euler(l.rotX, l.rotY, l.rotZ)
            * l3d::scaling(l.scale * solid, l.scale * solid, l.scale * solid)
            * l3d::translation(-ax, -ay, -l.anchorZ);
        return m * own;
    }

    // A camera or a light with a parent moves with it: its points are measured in the parent's space
    // (Mac transformPoint). `keys` are the x, y and z of one point of `o`, already in canvas pixels.
    static std::optional<l3d::Mat4> parentWorld(const Composition &comp, const QJsonObject &o, double tt, QSize canvas)
    {
        const QString id = o.value(QLatin1String("parentID")).toString();
        if (id.isEmpty())
            return std::nullopt;
        for (const Clip &c : comp.clips)
            if (c.id == id)
                return worldModel(c, ancestorsIn(comp, c), tt, canvas, unitOf(comp, canvas));
        return std::nullopt;
    }
    static void movePoint(QJsonObject &o, const l3d::Mat4 &world, std::initializer_list<const char *> keys)
    {
        double v[3];
        int i = 0;
        for (const char *key : keys)
            v[i++] = o.value(QLatin1String(key)).toDouble();
        const l3d::Vec3 p = l3d::point(world, {v[0], v[1], v[2]});
        i = 0;
        for (const char *key : keys)
            o.insert(QLatin1String(key), i == 0 ? p.x : i == 1 ? p.y : p.z), ++i;
    }

    // The camera of the composition at `tt`: the topmost camera layer under the playhead, else the
    // composition's own camera, else the default one (a layer at Z = 0 appears at its flat size).
    static l3d::Camera cameraAt(const Composition &comp, double tt, QSize canvas)
    {
        const Clip *best = nullptr;
        qsizetype bestTrack = -1;
        for (const Clip &c : comp.clips) {
            if (c.kind != QLatin1String("camera") || tt < c.start || tt >= c.end()
                || !c.raw.value(QLatin1String("camera3D")).toObject().value("enabled").toBool())
                continue;
            qsizetype index = 0;
            for (qsizetype i = 0; i < comp.videoTracks.size(); ++i)
                if (comp.videoTracks.at(i).id == c.trackId)
                    index = i;
            if (!best || index > bestTrack || (index == bestTrack && c.start > best->start)) {
                best = &c;
                bestTrack = index;
            }
        }
        if (best) {
            QJsonObject o = best->raw.value(QLatin1String("camera3D")).toObject();
            const double u = tt - best->start;
            for (const char *key : {"posX", "posY", "posZ", "poiX", "poiY", "poiZ", "rotX", "rotY", "rotZ", "fov",
                                    "dofFocus", "dofAperture"})
                if (const auto v = timeline::animValue(*best, QStringLiteral("cam.") + QLatin1String(key), u))
                    o.insert(QLatin1String(key), *v);
            if (const auto parent = parentWorld(comp, o, tt, canvas)) {
                // Into canvas pixels, through the parent, and back to project pixels for scaled().
                const double unit = unitOf(comp, canvas);
                if (!o.contains(QLatin1String("posZ")))
                    o.insert(QLatin1String("posZ"), -1000.0);
                const l3d::Mat4 world = l3d::scaling(1 / unit, 1 / unit, 1 / unit) * *parent * l3d::scaling(unit, unit, unit);
                movePoint(o, world, {"posX", "posY", "posZ"});
                movePoint(o, world, {"poiX", "poiY", "poiZ"});
            }
            return l3d::scaled(l3d::cameraFrom(o, canvas.height()), unitOf(comp, canvas));
        }
        const QJsonObject global = comp.raw.value(QLatin1String("camera3D")).toObject();
        if (global.value("enabled").toBool())
            return l3d::scaled(l3d::cameraFrom(global, canvas.height()), unitOf(comp, canvas));
        return l3d::defaultCamera(canvas.height(), global.value("fov").toDouble(50));
    }

    // The camera every 3D layer is drawn with at `tt`: the viewer's inspection camera while the
    // person looks at the scene from outside (preview only), else the composition's own camera.
    l3d::Camera cameraFor(const Composition &comp, double tt, QSize canvas) const
    {
        if (inspect && inspect->view != l3d::Inspect::Active)
            return l3d::scaled(l3d::inspectionCamera(*inspect, canvas.height()), unitOf(comp, canvas));
        return cameraAt(comp, tt, canvas);
    }

    // The light layers under the playhead; the composition's own light only counts when there is none (Mac
    // activeLights).
    static std::vector<l3d::Light> lightsAt(const Composition &comp, double tt, QSize canvas)
    {
        std::vector<l3d::Light> out;
        const double unit = unitOf(comp, canvas);
        const auto read = [unit](const QJsonObject &o) {
            l3d::Light l;
            l.kind = o.value("kind").toString(QStringLiteral("point"));
            l.position = {o.value("posX").toDouble(400), o.value("posY").toDouble(-400), o.value("posZ").toDouble(-800)};
            l.target = {o.value("targetX").toDouble(), o.value("targetY").toDouble(), o.value("targetZ").toDouble()};
            const QJsonObject c = o.value("color").toObject();
            l.r = c.value("r").toDouble(1);
            l.g = c.value("g").toDouble(1);
            l.b = c.value("b").toDouble(1);
            l.intensity = o.value("intensity").toDouble(1);
            l.ambient = o.value("ambient").toDouble(0.35);
            l.specular = o.value("specular").toDouble(0.25);
            l.shininess = o.value("shininess").toDouble(32);
            l.cone = o.value("coneAngle").toDouble(60);
            l.feather = o.value("coneFeather").toDouble(50);
            l.falloff = o.value("falloff").toString(QStringLiteral("none"));
            l.falloffRadius = o.value("falloffRadius").toDouble(500);
            l.falloffDistance = o.value("falloffDistance").toDouble(1000) * unit;
            l.falloffRadius *= unit;
            l.position = l.position * unit;
            l.target = l.target * unit;
            l.castsShadows = o.value("castsShadows").toBool();
            l.darkness = std::clamp(o.value("shadowDarkness").toDouble(85) / 100, 0.0, 1.0);
            return l;
        };
        for (const Clip &c : comp.clips) {
            if (c.kind != QLatin1String("light") || tt < c.start || tt >= c.end())
                continue;
            QJsonObject o = c.raw.value(QLatin1String("light3D")).toObject();
            if (!o.value("enabled").toBool())
                continue;
            const double u = tt - c.start;
            for (const char *key : {"posX", "posY", "posZ", "intensity"})
                if (const auto v = timeline::animValue(c, QStringLiteral("light.") + QLatin1String(key), u))
                    o.insert(QLatin1String(key), *v);
            l3d::Light l = read(o);
            l.id = c.id;
            if (const auto parent = parentWorld(comp, o, tt, canvas)) {
                l.position = l3d::point(*parent, l.position);
                if (l.kind == QLatin1String("spot") || l.kind == QLatin1String("directional"))
                    l.target = l3d::point(*parent, l.target);
            }
            out.push_back(l);
        }
        if (const QJsonObject global = comp.raw.value(QLatin1String("light3D")).toObject();
            out.empty() && global.value("enabled").toBool())
            out.push_back(read(global));
        return out;
    }

    // Multiplies the picture by the light it gets and adds the highlights.
    static void light(QImage &image, const l3d::Shading &s)
    {
        if (image.isNull())
            return;
        if (image.format() != QImage::Format_ARGB32_Premultiplied)
            image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
        for (int y = 0; y < image.height(); ++y) {
            QRgb *line = reinterpret_cast<QRgb *>(image.scanLine(y));
            for (int x = 0; x < image.width(); ++x) {
                const QRgb c = line[x];
                const int a = qAlpha(c);
                if (!a)
                    continue;
                const auto mix = [a](int v, double d, double sp) {
                    return std::clamp(int(v * d + sp * a + 0.5), 0, a);
                };
                line[x] = qRgba(mix(qRed(c), s.dr, s.sr), mix(qGreen(c), s.dg, s.sg), mix(qBlue(c), s.db, s.sb), a);
            }
        }
    }

    // The same for a layer that shadows may fall on: `rect` is where the picture lies in the layer's plane.
    static void light(QImage &image, const shadow3d::Lit &lit, const l3d::Mat4 &model, const QRectF &rect, QSize canvas, int self)
    {
        if (lit.parts.empty()) {
            light(image, lit.base);
            return;
        }
        if (image.isNull())
            return;
        if (image.format() != QImage::Format_ARGB32_Premultiplied)
            image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
        const l3d::Vec3 right = l3d::direction(model, {rect.width() / image.width(), 0, 0});
        const l3d::Vec3 down = l3d::direction(model, {0, rect.height() / image.height(), 0});
        const l3d::Vec3 corner = l3d::point(model, {rect.x() - canvas.width() / 2.0, rect.y() - canvas.height() / 2.0, 0});
        const l3d::Vec3 normal = l3d::cross(right, down);
        for (int y = 0; y < image.height(); ++y) {
            QRgb *line = reinterpret_cast<QRgb *>(image.scanLine(y));
            for (int x = 0; x < image.width(); ++x) {
                const QRgb c = line[x];
                const int a = qAlpha(c);
                if (!a)
                    continue;
                const l3d::Shading s = lit.at(corner + right * (x + 0.5) + down * (y + 0.5), normal, self, false);
                const auto mix = [a](int v, double d, double sp) { return std::clamp(int(v * d + sp * a + 0.5), 0, a); };
                line[x] = qRgba(mix(qRed(c), s.dr, s.sr), mix(qGreen(c), s.dg, s.sg), mix(qBlue(c), s.db, s.sb), a);
            }
        }
    }

    // A 3D layer as the lights see it. A flat one is its own picture without place, light or effects, whose
    // alpha cuts the shadow; an extruded one adds its sides and back; a model is its mesh.
    void addCaster(const Project &project, const Clip &clip, double time, QSize canvas, int depth,
                   std::vector<shadow3d::Caster> &casters)
    {
        const QJsonObject layer = clip.raw.value(QLatin1String("layer3D")).toObject();
        if (!layer.value(QLatin1String("castsShadows")).toBool(true))
            return;
        const double held = std::clamp(time, clip.start, clip.end());
        shadow3d::Caster caster;
        caster.id = int(casters.size());
        caster.strength = timeline::fadeGain(clip, held)
            * std::clamp(timeline::animValue(clip, QStringLiteral("opacity"), held - clip.start).value_or(1), 0.0, 1.0);
        if (caster.strength <= 0.005)
            return;
        const auto addMesh = [&caster](const primitives::Mesh &mesh, const l3d::Mat4 &world) {
            std::vector<l3d::Vec3> points;
            points.reserve(mesh.vertices.size());
            for (const l3d::Vec3 &v : mesh.vertices)
                points.push_back(l3d::point(world, v));
            for (const primitives::Mesh::Tri &t : mesh.triangles)
                for (const int i : {t.a, t.b, t.c})
                    caster.triangles.push_back({points[size_t(i)]});
        };
        if (clip.kind == QLatin1String("model3D")) {
            const MediaAsset *asset = clip.assetId ? project.asset(*clip.assetId) : nullptr;
            const primitives::Mesh *mesh = asset && !asset->isOffline() ? model(asset->resolvedPath) : nullptr;
            if (!mesh)
                return;
            addMesh(*mesh, meshWorld(clip, ancestors(clip), held, canvas, unitOf(canvas)));
        } else {
            Clip flat = clip;
            for (const char *key : {"layer3D", "transform", "blend", "motionBlur", "matteClipID", "fx", "stylize", "mask",
                                    "dropShadow", "grade", "hueSaturation", "levels"})
                flat.raw.remove(QLatin1String(key));
            QJsonObject anim = flat.raw.value(QLatin1String("anim")).toObject();
            QJsonObject tracks = anim.value(QLatin1String("tracks")).toObject();
            for (const char *key : {"x", "y", "scale", "rotation", "opacity"})
                tracks.remove(QLatin1String(key));
            anim.insert(QLatin1String("tracks"), tracks);
            if (flat.raw.contains(QLatin1String("anim")))
                flat.raw.insert(QLatin1String("anim"), anim);
            flat.fadeIn = flat.fadeOut = 0;
            // The edge of a shadow is soft: 720 lines of outline are plenty.
            const QSize size = canvas.height() > 720 ? canvas.scaled(1 << 20, 720, Qt::KeepAspectRatio) : canvas;
            caster.coverage = QImage(size, QImage::Format_ARGB32_Premultiplied);
            caster.coverage.fill(Qt::transparent);
            drawClip(project, flat, {}, held, caster.coverage, depth);
            const l3d::Mat4 world = worldModel(clip, ancestors(clip), held, canvas, unitOf(canvas));
            const double hw = canvas.width() / 2.0, hh = canvas.height() / 2.0;
            const auto addPlane = [&](double z) {
                const shadow3d::Caster::Vertex tl{l3d::point(world, {-hw, -hh, z}), 0, 0}, tr{l3d::point(world, {hw, -hh, z}), 1, 0},
                    bl{l3d::point(world, {-hw, hh, z}), 0, 1}, br{l3d::point(world, {hw, hh, z}), 1, 1};
                for (const auto &v : {tl, tr, br, tl, br, bl})
                    caster.triangles.push_back(v);
            };
            addPlane(0);
            const double thick = clip.kind == QLatin1String("image")
                ? layer.value(QLatin1String("extrusionDepth")).toDouble() : 0;
            if (thick > 0.5) {
                addPlane(thick * unitOf(canvas));
                // The sides are opaque: a caster of their own, with the same number.
                shadow3d::Caster sides;
                sides.id = caster.id;
                sides.strength = caster.strength;
                std::swap(sides, caster);
                addMesh(wallMesh(sides.coverage, canvas, thick * unitOf(canvas)), world);
                casters.push_back(sides);
            }
        }
        casterIds.insert(clip.id, caster.id);
        casters.push_back(std::move(caster));
    }

    // The clip's vector masks with the animated numbers (vmask.<i>.feather|expansion|opacity|offsetX|offsetY).
    static QJsonArray animatedMasks(const Clip &clip, double u)
    {
        QJsonArray masks = clip.raw.value(QLatin1String("vectorMasks")).toArray();
        if (masks.isEmpty() || !clip.raw.value(QLatin1String("anim")).isObject())
            return masks;
        for (qsizetype i = 0; i < masks.size(); ++i) {
            QJsonObject m = masks.at(i).toObject();
            for (const char *key : {"feather", "expansion", "opacity", "offsetX", "offsetY", "strokeWidth", "strokeOpacity",
                                    "trimStart", "trimEnd", "trimOffset", "dashLength", "dashGap", "dashOffset",
                                    "taperStartLength", "taperEndLength", "taperStartWidth", "taperEndWidth",
                                    "waveAmount", "waveLength", "wavePhase", "brushHardness"})
                if (const auto v = timeline::animValue(clip, QStringLiteral("vmask.%1.%2").arg(i).arg(QLatin1String(key)), u))
                    m.insert(QLatin1String(key), *v);
            masks.replace(i, m);
        }
        return masks;
    }

    // The outline of `placed` (a layer's picture on its plane, at any size) pushed back `depth` canvas pixels.
    static primitives::Mesh wallMesh(const QImage &placed, QSize canvas, double depth)
    {
        primitives::Mesh mesh;
        const auto loops = primitives::outline(placed, 320);
        // Walls: every outline pushed back along the layer's Z (front at z = 0, back at z = depth),
        // in the layer's local plane pixels around the frame's centre (as l3d::projection does).
        const double hw = canvas.width() / 2.0, hh = canvas.height() / 2.0;
        const double sx = double(canvas.width()) / placed.width(), sy = double(canvas.height()) / placed.height();
        for (const auto &loop : loops) {
            const int base = int(mesh.vertices.size());
            for (const QPointF &pt : loop) // front ring
                mesh.vertices.push_back({pt.x() * sx - hw, pt.y() * sy - hh, 0});
            for (const QPointF &pt : loop) // back ring
                mesh.vertices.push_back({pt.x() * sx - hw, pt.y() * sy - hh, depth});
            const int n = int(loop.size());
            for (int i = 0; i < n; ++i) {
                const int j = (i + 1) % n;
                const int a = base + i, b = base + j, c = base + n + j, d = base + n + i;
                mesh.triangles.push_back({a, b, c});
                mesh.triangles.push_back({a, c, d});
            }
        }
        return mesh;
    }

    // The sides of an extruded image layer (Mac Silhouette + Model3DRenderer.extrudedImage): the
    // outline of the picture's opaque part pushed back by `depth` canvas pixels along the layer's own
    // Z, in the picture's average colour a little darker (the Mac's 0.72). The front face is the
    // layer's own picture, which the normal path draws over this.
    QImage extrudeWalls(const QImage &source, const QRectF &rect, QSize canvas, double depth, const l3d::Mat4 &model,
                        const l3d::Camera &cam, const std::vector<l3d::Light> &lights, const l3d::Material &material, int self)
    {
        QImage walls(canvas, QImage::Format_ARGB32_Premultiplied);
        walls.fill(Qt::transparent);
        if (source.isNull() || rect.isEmpty() || depth <= 0.0)
            return walls;
        // The picture as the layer shows it on the canvas plane: its opaque part is the outline.
        QImage placed(canvas, QImage::Format_ARGB32_Premultiplied);
        placed.fill(Qt::transparent);
        {
            QPainter painter(&placed);
            painter.setRenderHint(QPainter::SmoothPixmapTransform);
            painter.drawImage(rect, source);
        }
        primitives::Mesh mesh = wallMesh(placed, canvas, depth);
        if (mesh.triangles.empty())
            return walls;
        // The sides' colour: the average of what is opaque, a little darker (Mac Silhouette: 0.72).
        qint64 sr = 0, sg = 0, sb = 0, sa = 0;
        for (int y = 0; y < placed.height(); ++y) {
            const QRgb *line = reinterpret_cast<const QRgb *>(placed.constScanLine(y));
            for (int x = 0; x < placed.width(); ++x) {
                const int a = qAlpha(line[x]);
                if (!a)
                    continue;
                sr += qRed(line[x]);
                sg += qGreen(line[x]);
                sb += qBlue(line[x]);
                sa += a;
            }
        }
        mesh.color = sa > 0
            ? QColor(int(std::min(255.0, double(sr) * 255.0 / double(sa) * 0.72)),
                     int(std::min(255.0, double(sg) * 255.0 / double(sa) * 0.72)),
                     int(std::min(255.0, double(sb) * 255.0 / double(sa) * 0.72)))
            : QColor(128, 128, 128);
        primitives::rasterize(walls, mesh, model, cam, lights, material, 0.0, shadows, self);
        return walls;
    }

    // The part of a layer in front of the camera, when its plane passes through the camera's own: each canvas
    // pixel looks for its place in the layer. Null when nothing of it is in front.
    static QImage inFront(const QImage &source, const QColor &solid, const QRectF &rect, const l3d::Mat4 &model,
                          const l3d::Camera &cam, QSize canvas)
    {
        const double w = canvas.width(), h = canvas.height(), lens = (h / 2) / std::tan(cam.fovY * 0.5 * l3d::kDeg);
        const l3d::Vec3 u = l3d::direction(model, {1, 0, 0}), v = l3d::direction(model, {0, 1, 0});
        const l3d::Vec3 origin = l3d::point(model, {0, 0, 0}), normal = l3d::cross(u, v);
        const double offset = l3d::dot(origin - cam.position, normal);
        const double uu = l3d::dot(u, u), vv = l3d::dot(v, v);
        if (std::abs(offset) < 1e-9 || uu < 1e-12 || vv < 1e-12) // seen exactly edge-on
            return {};
        QImage out(canvas, QImage::Format_ARGB32_Premultiplied);
        out.fill(Qt::transparent);
        const QImage picture = solid.isValid() || source.format() == QImage::Format_ARGB32_Premultiplied
            ? source : source.convertToFormat(QImage::Format_ARGB32_Premultiplied);
        const QRgb plain = solid.isValid() ? qPremultiply(solid.rgba()) : 0;
        const auto sample = [&](double x, double y) -> QRgb { // bilinear, transparent outside
            const int x0 = int(std::floor(x)), y0 = int(std::floor(y));
            const double fx = x - x0, fy = y - y0;
            double sum[4] = {};
            for (int j = 0; j < 2; ++j)
                for (int i = 0; i < 2; ++i) {
                    const int px = std::clamp(x0 + i, 0, picture.width() - 1), py = std::clamp(y0 + j, 0, picture.height() - 1);
                    const QRgb c = reinterpret_cast<const QRgb *>(picture.constScanLine(py))[px];
                    const double k = (i ? fx : 1 - fx) * (j ? fy : 1 - fy);
                    sum[0] += k * qRed(c);
                    sum[1] += k * qGreen(c);
                    sum[2] += k * qBlue(c);
                    sum[3] += k * qAlpha(c);
                }
            return qRgba(int(sum[0] + 0.5), int(sum[1] + 0.5), int(sum[2] + 0.5), int(sum[3] + 0.5));
        };
        bool any = false;
        for (int y = 0; y < canvas.height(); ++y) {
            QRgb *line = reinterpret_cast<QRgb *>(out.scanLine(y));
            for (int x = 0; x < canvas.width(); ++x) {
                // The ray's depth grows by one per unit, so `t` is the depth where it meets the layer.
                const l3d::Vec3 ray = cam.forward + cam.right * ((x + 0.5 - w / 2) / lens) + cam.down * ((y + 0.5 - h / 2) / lens);
                const double along = l3d::dot(ray, normal);
                if (std::abs(along) < 1e-12)
                    continue;
                const double t = offset / along;
                if (t < 1.0)
                    continue;
                const l3d::Vec3 hit = cam.position + ray * t - origin;
                const double px = l3d::dot(hit, u) / uu + w / 2 - rect.x(), py = l3d::dot(hit, v) / vv + h / 2 - rect.y();
                if (px < 0 || py < 0 || px >= rect.width() || py >= rect.height())
                    continue;
                line[x] = solid.isValid() ? plain
                                          : sample(px / rect.width() * picture.width() - 0.5, py / rect.height() * picture.height() - 0.5);
                any = true;
            }
        }
        return any ? out : QImage();
    }

    // Camera bloom (Mac Model3DRenderer: SceneKit camera bloomIntensity = bloom/100*1.5, threshold =
    // bloomThreshold/100, blur 10 px): the bright parts of a 3D layer glow. In place, premultiplied add.
    void applyBloom(QImage &layer, const l3d::Camera &cam, double scale) const
    {
        if (cam.bloom <= 0.01 || layer.isNull())
            return;
        const double threshold = std::clamp(cam.bloomThreshold, 0.0, 100.0) / 100.0;
        QImage bright(layer.size(), QImage::Format_ARGB32_Premultiplied);
        bright.fill(Qt::transparent);
        for (int y = 0; y < layer.height(); ++y) {
            const QRgb *src = reinterpret_cast<const QRgb *>(layer.constScanLine(y));
            QRgb *dst = reinterpret_cast<QRgb *>(bright.scanLine(y));
            for (int x = 0; x < layer.width(); ++x) {
                const QRgb p = src[x];
                if (!qAlpha(p))
                    continue;
                const double luma = (0.2126 * qRed(p) + 0.7152 * qGreen(p) + 0.0722 * qBlue(p)) / 255.0;
                if (luma <= threshold)
                    continue;
                const double k = std::min(1.0, (luma - threshold) / std::max(1e-6, 1.0 - threshold));
                dst[x] = qRgba(int(qRed(p) * k), int(qGreen(p) * k), int(qBlue(p) * k), int(qAlpha(p) * k));
            }
        }
        const QImage glow = blurRGBA(bright, 10.0 * std::max(0.25, scale));
        const double intensity = std::clamp(cam.bloom, 0.0, 100.0) / 100.0 * 1.5;
        for (int y = 0; y < layer.height(); ++y) {
            const QRgb *g = reinterpret_cast<const QRgb *>(glow.constScanLine(y));
            QRgb *dst = reinterpret_cast<QRgb *>(layer.scanLine(y));
            for (int x = 0; x < layer.width(); ++x) {
                const QRgb a = dst[x], b = g[x];
                if (!b)
                    continue;
                dst[x] = qRgba(std::min(255, int(qRed(a) + qRed(b) * intensity)),
                               std::min(255, int(qGreen(a) + qGreen(b) * intensity)),
                               std::min(255, int(qBlue(a) + qBlue(b) * intensity)),
                               std::min(255, int(qAlpha(a) + qAlpha(b) * intensity)));
            }
        }
    }

    // A .moga3d primitive or a model file (.obj/.stl/.glb/.gltf): a real 3D solid rasterized on the
    // CPU with a z-buffer and lit by the scene's lights (Mac Model3DRenderer). The camera's bloom and
    // ambient occlusion apply.
    void drawModel(const Project &project, const Clip &clip, const timeline::Plan &plan, double time, QImage &target)
    {
        const Composition *comp = current;
        const MediaAsset *asset = clip.assetId ? project.asset(*clip.assetId) : nullptr;
        if (!comp || !asset || asset->isOffline())
            return;
        const primitives::Mesh *mesh = model(asset->resolvedPath);
        if (!mesh)
            return;
        const double held = std::clamp(time, clip.start, clip.end());
        const QSize canvas = target.size();
        QImage layer(canvas, QImage::Format_ARGB32_Premultiplied);
        layer.fill(Qt::transparent);
        const l3d::Camera cam = cameraFor(*comp, held, canvas);
        primitives::rasterize(layer, *mesh, meshWorld(clip, ancestors(clip), held, canvas, unitOf(canvas)), cam, lightsAt(*comp, held, canvas),
                              l3d::materialOf(clip.raw.value(QLatin1String("layer3D")).toObject()), cam.ambientOcclusion,
                              shadows, casterIds.value(clip.id, -1));
        applyBloom(layer, cam, canvas.height() / 1080.0);
        double opacity = timeline::fadeGain(clip, held)
            * std::clamp(timeline::animValue(clip, QStringLiteral("opacity"), held - clip.start).value_or(1), 0.0, 1.0);
        // A dissolve (or a transition without its own routine) fades the solid in, like the layers.
        if (plan.reveal && time < plan.reveal->end
            && (plan.reveal->kind == QLatin1String("dissolve") || !transitions::supports(plan.reveal->kind)))
            opacity *= plan.reveal->progress(time);
        QPainter painter(&target);
        painter.setOpacity(std::clamp(opacity, 0.0, 1.0));
        painter.setCompositionMode(blendMode(clip.raw.value(QLatin1String("blend")).toString()));
        painter.drawImage(0, 0, layer);
    }

    void drawClip(const Project &project, const Clip &clip, const timeline::Plan &plan, double time,
                  QImage &target, int depth, const QHash<QString, QImage> *mattes = nullptr)
    {
        // .moga3d primitives are drawn as real 3D solids (z-buffer mesh), not as a picture.
        if (clip.kind == QLatin1String("model3D")) {
            drawModel(project, clip, plan, time, target);
            return;
        }
        // In the extra a transition shows, fades and keyframes hold their value at that end.
        const double held = std::clamp(time, clip.start, clip.end());
        const double u = held - clip.start;
        double opacity = timeline::fadeGain(clip, held);

        bool extraTransition = false;
        double wipeAt = -1, slideAt = -1, white = 0;
        if (plan.reveal && time < plan.reveal->end) {
            const double p = plan.reveal->progress(time);
            const QString &kind = plan.reveal->kind;
            if (kind == QLatin1String("wipe"))
                wipeAt = p;
            else if (transitions::supports(kind))
                extraTransition = true;
            else if (kind == QLatin1String("push"))
                slideAt = p * p * (3 - 2 * p);
            else if (kind == QLatin1String("dipToWhite"))
                white = 1 - p;
            else
                opacity *= p; // dissolve, dip to black, and the kinds drawn as a dissolve
        }
        if (plan.conceal && time >= plan.conceal->start) {
            const double p = plan.conceal->progress(time);
            if (plan.conceal->kind == QLatin1String("dipToWhite"))
                white = std::max(white, p);
            else
                opacity *= 1 - p;
        }
        if (const auto k = timeline::animValue(clip, QStringLiteral("opacity"), u))
            opacity *= std::clamp(*k, 0.0, 1.0);
        if (opacity <= 0.0005)
            return;

        const Composition *comp = current;
        const QSize canvas = target.size();
        const timeline::Framing f = timeline::framing(clip, u);
        QImage source;
        QRectF rect(QPointF(0, 0), QSizeF(canvas));
        QColor solid;
        const auto fit = [&canvas](QSizeF size) {
            const double s = std::min(canvas.width() / size.width(), canvas.height() / size.height());
            const QSizeF fitted = size * s;
            return QRectF(QPointF((canvas.width() - fitted.width()) / 2, (canvas.height() - fitted.height()) / 2), fitted);
        };
        const MediaAsset *asset = clip.assetId ? project.asset(*clip.assetId) : nullptr;
        const QList<const Clip *> parents = ancestors(clip);
        const bool threeD = isThreeD(clip);

        if (clip.kind == QLatin1String("video")) {
            if (!asset || asset->resolvedPath.isEmpty())
                return;
            double seconds = timeline::sourceTime(clip, time);
            if (timeline::isReversed(clip)) {
                // Source time s of a reversed clip is time length - s in the file.
                seconds = asset->duration - seconds;
                if (!timeline::isFreeze(clip))
                    seconds -= 2e-3;
            }
            VideoSource *video = decoder(asset->resolvedPath, seconds);
            if (!video)
                return;
            const double zoom = std::clamp(f.scale, 1.0, 4.0);
            source = video->frameAt(seconds, QSize(int(std::ceil(canvas.width() * zoom)), int(std::ceil(canvas.height() * zoom))));
            if (source.isNull())
                return;
            rect = fit(source.size());
        } else if (clip.kind == QLatin1String("image")) {
            if (!asset || asset->resolvedPath.isEmpty())
                return;
            source = still(asset->resolvedPath);
            if (source.isNull())
                return;
            rect = fit(source.size());
        } else if (clip.kind == QLatin1String("text")) {
            const QJsonObject style = clip.raw.value(QLatin1String("text")).toObject();
            source = style.value("animation").isObject() ? titleImage(style,canvas,u,clip.duration) : title(style,canvas);
            if (source.isNull())
                return;
            rect = QRectF(std::round(number(style, "x", 0.5) * canvas.width() - source.width() / 2.0),
                          std::round(number(style, "y", 0.5) * canvas.height() - source.height() / 2.0),
                          source.width(), source.height());
        } else if (clip.kind == QLatin1String("solid")) {
            const Composition *sub = clip.precompId ? project.composition(*clip.precompId) : nullptr;
            if (sub) {
                if (depth >= timeline::kMaxPrecompDepth)
                    return;
                source = QImage(canvas, QImage::Format_ARGB32_Premultiplied);
                source.fill(Qt::transparent);
                const Composition inner = project.view(sub->id);
                compose(project, inner, time - clip.start + clip.sourceStart, source, depth + 1);
            } else {
                // A vector shape is drawn in place of the plain colour: its fill is that colour,
                // and masks, effects and blends compose over it like over any image.
                if (clip.raw.value(QLatin1String("shape")).isObject()) {
                    source = shapeImage(clip.raw.value(QLatin1String("shape")).toObject(),
                                        color(clip.raw.value(QLatin1String("color")).toObject(),
                                              QColor::fromRgbF(0.16f, 0.16f, 0.2f)),
                                        canvas);
                    if (source.isNull())
                        solid = color(clip.raw.value(QLatin1String("color")).toObject(),
                                      QColor::fromRgbF(0.16f, 0.16f, 0.2f));
                } else if (clip.raw.value(QLatin1String("particles")).isObject()) {
                    // The emitter draws on its own image; nothing alive keeps the frame empty.
                    source = particles::image(clip.raw.value(QLatin1String("particles")).toObject(),
                                              color(clip.raw.value(QLatin1String("color")).toObject(),
                                                    QColor::fromRgbF(1.0f, 0.9f, 0.4f)),
                                              u, canvas);
                    if (source.isNull())
                        return;
                } else {
                    solid = color(clip.raw.value(QLatin1String("color")).toObject(),
                                  QColor::fromRgbF(0.16f, 0.16f, 0.2f));
                }
            }
        } else {
            return; // camera, light, model3D
        }

        // Titles and solids are not graded: their colour is what is set.
        if (clip.kind != QLatin1String("text") && !solid.isValid()
            && !clip.raw.value(QLatin1String("shape")).isObject())
        {
            looks::apply(source,clip.raw.value("grade").toObject());
            Grade::of(clip, u).apply(source);
            clipfx::adjustPixels(source,clip.raw);
        }

        // Lights shade a 3D layer by the way it faces them.
        if (threeD && comp) {
            const std::vector<l3d::Light> lights = lightsAt(*comp, held, canvas);
            if (!lights.empty()
                && clip.raw.value(QLatin1String("layer3D")).toObject().value("acceptsLights").toBool(true)) {
                const l3d::Camera cam = cameraFor(*comp, held, canvas);
                const l3d::Mat4 world = worldModel(clip, parents, held, canvas, unitOf(canvas));
                const l3d::Vec3 normal = l3d::normalized(l3d::cross(l3d::direction(world, {1, 0, 0}), l3d::direction(world, {0, 1, 0})));
                const shadow3d::Lit lit = shadow3d::shade(lights, shadows, normal, l3d::point(world, {0, 0, 0}), cam.position,
                                                          l3d::materialOf(clip.raw.value(QLatin1String("layer3D")).toObject()));
                const l3d::Shading &s = lit.base;
                if (solid.isValid() && !lit.parts.empty()) { // a plain colour with a shadow on it is a picture
                    source = QImage(canvas, QImage::Format_ARGB32_Premultiplied);
                    source.fill(solid);
                    solid = QColor();
                }
                if (solid.isValid()) {
                    solid = QColor::fromRgbF(std::clamp(solid.redF() * s.dr + s.sr, 0.0, 1.0),
                                             std::clamp(solid.greenF() * s.dg + s.sg, 0.0, 1.0),
                                             std::clamp(solid.blueF() * s.db + s.sb, 0.0, 1.0), solid.alphaF());
                } else {
                    light(source, lit, world, rect, canvas, casterIds.value(clip.id, -1));
                }
            }
        }

        // Vector masks cut the clip's own picture, before the transform (they travel with it).
        if (const QJsonArray masks = animatedMasks(clip, u); !masks.isEmpty()) {
            QImage own(canvas, QImage::Format_ARGB32_Premultiplied);
            own.fill(Qt::transparent);
            {
                QPainter painter(&own);
                painter.setRenderHint(QPainter::SmoothPixmapTransform);
                if (solid.isValid())
                    painter.fillRect(rect, solid);
                else
                    painter.drawImage(rect, source);
            }
            vmask::apply(own, masks);
            source = own;
            rect = QRectF(QPointF(0, 0), QSizeF(canvas));
            solid = QColor();
        }

        // The layer's place at time `tt`: the parents' transforms first (Transform3D.worldMatrix,
        // flat), then its own, all around the centre of the frame.
        const auto localStep = [&canvas](QTransform &t, const timeline::Framing &g) {
            t.translate((g.x + g.anchorX) * canvas.width(), (g.y + g.anchorY) * canvas.height());
            t.rotate(g.rotation);
            t.scale(g.scale, g.scale);
            t.translate(-g.anchorX * canvas.width(), -g.anchorY * canvas.height());
        };
        bool behindCamera = false;
        const auto placeAt = [&](double tt) {
            if (threeD && comp) {
                // The layer's plane through the camera: a perspective quad (a homography).
                const auto t = l3d::projection(worldModel(clip, parents, tt, canvas, unitOf(canvas)), cameraFor(*comp, tt, canvas),
                                               QSizeF(canvas), rect);
                if (!t) {
                    behindCamera = true;
                    return QTransform(0, 0, 0, 0, 0, 0);
                }
                QTransform place = *t;
                if (slideAt >= 0)
                    place *= QTransform::fromTranslate((1 - slideAt) * canvas.width(), 0);
                return place;
            }
            QTransform t;
            t.translate(canvas.width() / 2.0, canvas.height() / 2.0);
            for (qsizetype i = parents.size() - 1; i >= 0; --i)
                localStep(t, timeline::framing(*parents.at(i), tt - parents.at(i)->start));
            localStep(t, timeline::framing(clip, std::clamp(tt, clip.start, clip.end()) - clip.start));
            t.translate(-canvas.width() / 2.0, -canvas.height() / 2.0);
            if (slideAt >= 0)
                t *= QTransform::fromTranslate((1 - slideAt) * canvas.width(), 0);
            return t;
        };
        QTransform transform = placeAt(held);
        // A layer that crosses the camera's plane has no whole quad to draw: the part in front is painted ray by
        // ray, and from here on the layer is that picture of the canvas.
        const QImage ownPicture = source;
        const QRectF ownRect = rect;
        const bool crossing = behindCamera;
        if (crossing) {
            source = inFront(source, solid, rect, worldModel(clip, parents, held, canvas, unitOf(canvas)),
                             cameraFor(*comp, held, canvas), canvas);
            if (source.isNull())
                return;
            solid = QColor();
            rect = QRectF(QPointF(0, 0), QSizeF(canvas));
            transform = slideAt >= 0 ? QTransform::fromTranslate((1 - slideAt) * canvas.width(), 0) : QTransform();
        }
        // Depth of field (the Mac's TimelineCompositor after the projection): with the camera's DoF
        // on, the layer is blurred by half the circle of confusion of its depth, measured on the
        // canvas and scaled into the layer's own pixels (its picture is blurred before it is placed).
        if (threeD && comp && !solid.isValid() && !source.isNull()) {
            const l3d::Camera dofCam = cameraFor(*comp, held, canvas);
            if (dofCam.active && dofCam.dofEnabled) {
                const double z = l3d::depthOf(dofCam, l3d::point(worldModel(clip, parents, held, canvas, unitOf(canvas)), {0, 0, 0}));
                const double radius = dofCam.circleOfConfusion(z) / 2;
                if (radius > 0.2) {
                    const double sx = std::hypot(transform.m11(), transform.m12());
                    const double sourceScale = sx * rect.width() / std::max(1.0, double(source.width()));
                    if (sourceScale > 1e-4)
                        source = blurRGBA(source, radius / sourceScale);
                }
            }
        }
        // 3D Extrude of an image layer (Mac Silhouette + extrudedImage): with extrusionDepth on, the
        // picture's outline is pushed back as the solid's sides; the picture stays on the front face.
        QImage walls;
        if (clip.kind == QLatin1String("image") && threeD && comp && !solid.isValid() && !source.isNull()) {
            const double extrusion = clip.raw.value(QLatin1String("layer3D")).toObject()
                .value(QLatin1String("extrusionDepth")).toDouble(0);
            if (extrusion > 0.5)
                walls = extrudeWalls(crossing ? ownPicture : source, crossing ? ownRect : rect, canvas, extrusion * unitOf(canvas), worldModel(clip, parents, held, canvas, unitOf(canvas)),
                                     cameraFor(*comp, held, canvas), lightsAt(*comp, held, canvas),
                                     l3d::materialOf(clip.raw.value(QLatin1String("layer3D")).toObject()),
                                     casterIds.value(clip.id, -1));
        }
        const bool rotated = f.rotation != 0 || !parents.isEmpty() || (threeD && transform.type() > QTransform::TxScale);

        // Motion blur: the shutter's samples of the layer's movement.
        std::vector<QTransform> shutter;
        if (comp && !crossing && clip.raw.value(QLatin1String("motionBlur")).toBool() && mblur::canBlur(clip.kind)) {
            const auto settings = mblur::parse(comp->raw.value(QLatin1String("motionBlur")).toObject(),
                                               comp->raw.value(QLatin1String("motionBlur")).isObject());
            if (settings && comp->fps > 0) {
                std::vector<QTransform> all;
                for (const double tt : mblur::times(*settings, time, comp->fps, settings->samples))
                    all.push_back(placeAt(tt));
                const bool still = std::all_of(all.begin(), all.end(), [&](const QTransform &t) { return t == all.front(); });
                if (!still) {
                    // One sample every 2 px of travel is enough: the corners' path, summed over the shutter.
                    const QPointF corners[] = {{0, 0}, {double(canvas.width()), 0}, {0, double(canvas.height())},
                                               {double(canvas.width()), double(canvas.height())}};
                    double travel = 0;
                    for (const QPointF &c : corners) {
                        const QPointF a = all.front().map(c), b = all[all.size() / 2].map(c), z = all.back().map(c);
                        travel = std::max(travel, std::hypot(b.x() - a.x(), b.y() - a.y())
                                                      + std::hypot(z.x() - b.x(), z.y() - b.y()));
                    }
                    const int n = std::min(settings->samples, std::max(2, int(std::ceil(std::min(travel, 1000.0) / 2)) + 1));
                    for (const double tt : mblur::times(*settings, time, comp->fps, n))
                        shutter.push_back(placeAt(tt));
                }
            }
        }

        const auto paintWith = [&](QPainter &painter, const QTransform &place) {
            painter.setRenderHint(QPainter::SmoothPixmapTransform);
            painter.setRenderHint(QPainter::Antialiasing, rotated);
            painter.setTransform(place);
            if (solid.isValid())
                painter.fillRect(rect, solid);
            else
                painter.drawImage(rect, source);
        };
        const auto paint = [&](QPainter &painter) { paintWith(painter, transform); };
        const QString blendKey = clip.raw.value(QLatin1String("blend")).toString();
        const auto customMode = blend::modeFor(blendKey);
        const QPainter::CompositionMode mode = blendMode(blendKey);

        // The track matte: whatever the layer ends up being is cut by another clip's coverage.
        const QString matteRef = clip.raw.value(QLatin1String("matteClipID")).toString();
        QImage mateImage = mattes && !matteRef.isEmpty() ? mattes->value(matteRef) : QImage();
        if (!mateImage.isNull() && mateImage.size() != target.size())
            mateImage = QImage(); // a matte of another size cuts nothing
        const QImage *mate = mateImage.isNull() ? nullptr : &mateImage;

        const bool effects = !clip.raw.value("fx").toArray().isEmpty() || clip.raw.value("stylize").isObject();
        const bool finish = clipfx::enabled(clip.raw,"mask") || clipfx::enabled(clip.raw,"dropShadow");
        if (!effects && !finish && wipeAt < 0 && white <= 0 && !extraTransition
            && customMode == blend::Mode::Native && !mate && shutter.empty()) {
            QPainter painter(&target);
            painter.setOpacity(opacity);
            painter.setCompositionMode(mode);
            if (!walls.isNull())
                painter.drawImage(0, 0, walls);
            paint(painter);
            return;
        }
        QImage layer(canvas, QImage::Format_ARGB32_Premultiplied);
        layer.fill(Qt::transparent);
        if (shutter.empty()) {
            QPainter painter(&layer);
            if (!walls.isNull())
                painter.drawImage(0, 0, walls);
            paint(painter);
        } else {
            // The mean of the samples, summed in integers so dim edges do not round away.
            const int w = canvas.width(), h = canvas.height(), n = int(shutter.size());
            // At most 64 samples of 255 (mblur::Settings::samples): 16320 fits a quint16, a quarter of the memory.
            std::vector<quint16> sum(size_t(w) * h * 4, 0);
            Q_ASSERT(n <= 257);
            QImage sample(canvas, QImage::Format_ARGB32_Premultiplied);
            for (const QTransform &place : shutter) {
                sample.fill(Qt::transparent);
                {
                    QPainter painter(&sample);
                    paintWith(painter, place);
                }
                for (int y = 0; y < h; ++y) {
                    const uchar *row = sample.constScanLine(y);
                    quint16 *acc = sum.data() + size_t(y) * w * 4;
                    for (int i = 0; i < w * 4; ++i)
                        acc[i] = quint16(acc[i] + row[i]);
                }
            }
            for (int y = 0; y < h; ++y) {
                uchar *row = layer.scanLine(y);
                const quint16 *acc = sum.data() + size_t(y) * w * 4;
                for (int i = 0; i < w * 4; ++i)
                    row[i] = uchar((int(acc[i]) + n / 2) / n);
            }
        }
        if (effects) fx::render(layer,clip,u,time);
        if (finish) finishLayer(layer,clip.raw);
        if (extraTransition)
            transitions::apply(layer, plan.reveal->kind, plan.reveal->progress(time));
        if (wipeAt >= 0)
            wipe(layer, wipeAt);
        if (white > 0) {
            QPainter painter(&layer);
            painter.setCompositionMode(QPainter::CompositionMode_SourceAtop);
            painter.fillRect(layer.rect(), QColor::fromRgbF(1, 1, 1, float(white)));
        }
        if (mate)
            matteCut(layer, *mate, clip.raw.value(QLatin1String("matteMode")).toString(QStringLiteral("alpha")));
        if (customMode != blend::Mode::Native) {
            blend::composite(target, layer, customMode, opacity);
            return;
        }
        QPainter painter(&target);
        painter.setOpacity(opacity);
        painter.setCompositionMode(mode);
        painter.drawImage(0, 0, layer);
    }
};

FrameRenderer::FrameRenderer() : d(std::make_unique<Impl>()) {}

FrameRenderer::~FrameRenderer() = default;

void FrameRenderer::clearCache()
{
    d->decoders.clear();
    d->stills.clear();
    d->titles.clear();
    d->models.clear();
    d->badModels.clear();
    d->stillBytes = 0;
}

std::optional<AxisGizmo> FrameRenderer::gizmo(const Composition &comp, const QString &clipId, double time,
                                              const l3d::InspectState *inspect)
{
    const Clip *clip = nullptr;
    for (const Clip &c : comp.clips)
        if (c.id == clipId)
            clip = &c;
    if (!clip || clip->kind == QLatin1String("audio") || clip->kind == QLatin1String("camera"))
        return std::nullopt;
    const QSize canvas(std::max(1, comp.width), std::max(1, comp.height));
    const double u = std::clamp(time, clip->start, clip->end()) - clip->start;
    AxisGizmo out;
    l3d::Mat4 world;
    l3d::Vec3 centre; // the middle of the picture, from the middle of the frame
    const bool light = clip->kind == QLatin1String("light");
    out.threeD = light || Impl::isThreeD(*clip);
    if (light) {
        const QJsonObject o = clip->raw.value(QLatin1String("light3D")).toObject();
        const char *const keys[] = {"posX", "posY", "posZ"};
        const double fallback[] = {400, -400, -800}; // as lightsAt
        for (int i = 0; i < 3; ++i)
            out.position[i] = timeline::animValue(*clip, QStringLiteral("light.") + QLatin1String(keys[i]), u)
                                  .value_or(o.value(QLatin1String(keys[i])).toDouble(fallback[i]));
        world = l3d::translation(out.position[0], out.position[1], out.position[2]);
        if (const auto parent = Impl::parentWorld(comp, o, time, canvas))
            world = *parent * world;
    } else {
        Impl impl;
        impl.current = &comp;
        world = Impl::worldModel(*clip, impl.ancestors(*clip), time, canvas, 1);
        if (clip->kind == QLatin1String("text")) {
            const QJsonObject style = clip->raw.value(QLatin1String("text")).toObject();
            centre = {(style.value("x").toDouble(0.5) - 0.5) * canvas.width(),
                      (style.value("y").toDouble(0.5) - 0.5) * canvas.height(), 0};
        }
    }
    const l3d::Camera camera = out.threeD
        ? (inspect && inspect->view != l3d::Inspect::Active ? l3d::inspectionCamera(*inspect, canvas.height())
                                                            : Impl::cameraAt(comp, time, canvas))
        : l3d::defaultCamera(canvas.height());
    const double length = std::max(140.0, std::min(canvas.width(), canvas.height()) * 0.16);
    const auto at = [&](l3d::Vec3 local) {
        return l3d::screenFraction(l3d::point(world, centre + local), camera, QSizeF(canvas));
    };
    const auto origin = at({});
    if (!origin)
        return std::nullopt;
    out.origin = *origin;
    out.x = at({length, 0, 0}).value_or(*origin);
    out.y = at({0, length, 0}).value_or(*origin);
    out.z = at({0, 0, length}).value_or(*origin);
    return out;
}

QImage FrameRenderer::render(const Project &project, const QString &compId, double time, QSize size, bool transparent,
                             const l3d::InspectState *inspect)
{
    if (size.isEmpty() || (!compId.isEmpty() && compId != project.activeCompId.value_or(QString())
                           && !project.composition(compId)))
        return {};
    const Composition comp = project.view(compId);
    if (comp.width <= 0 || comp.height <= 0)
        return {};
    ++d->frame;

    const double s = std::min(double(size.width()) / comp.width, double(size.height()) / comp.height);
    const QSize canvasSize(std::clamp(int(std::lround(comp.width * s)), 1, size.width()),
                           std::clamp(int(std::lround(comp.height * s)), 1, size.height()));
    QImage canvas(canvasSize, QImage::Format_ARGB32_Premultiplied);
    if (canvas.isNull())
        return {};
    canvas.fill(transparent ? Qt::transparent : Qt::black);
    d->inspect = inspect; // preview only: null on the export
    d->compose(project, comp, time, canvas, 0);
    d->inspect = nullptr;
    captions::paint(project, comp, time, canvas);
    if (canvasSize == size)
        return canvas;

    QImage framed(size, QImage::Format_ARGB32_Premultiplied);
    framed.fill(transparent ? Qt::transparent : Qt::black);
    QPainter painter(&framed);
    painter.drawImage((size.width() - canvasSize.width()) / 2, (size.height() - canvasSize.height()) / 2, canvas);
    painter.end();
    return framed;
}

void applyColor(QImage &image, const QJsonObject &grade)
{
    Clip clip;
    clip.raw.insert(QStringLiteral("grade"), grade);
    looks::apply(image, grade);
    Grade::of(clip, 0).apply(image);
}

QStringList unsupportedFeatures(const Project &project)
{
    QStringList out;
    const auto add = [&out](const QString &line) {
        if (!out.contains(line))
            out.append(line);
    };
    const auto isOn = [](const QJsonValue &v) {
        return v.isObject() && v.toObject().value(QLatin1String("on")).toBool(true);
    };

    const auto scan = [&](const QList<Clip> &clips) {
        for (const Clip &c : clips) {
            const QJsonObject &o = c.raw;
            if (c.kind == QLatin1String("model3D")) {
                // .moga3d primitives and .obj/.stl/.glb/.gltf/.dae and .usdz models are drawn.
                const MediaAsset *a = c.assetId ? project.asset(*c.assetId) : nullptr;
                const QString suffix = a ? QFileInfo(a->resolvedPath).suffix().toLower() : QString();
                static const QStringList drawn{QStringLiteral("moga3d"), QStringLiteral("obj"), QStringLiteral("stl"),
                                               QStringLiteral("glb"), QStringLiteral("gltf"), QStringLiteral("dae"), QStringLiteral("usdz")};
                if (!drawn.contains(suffix))
                    add(QStringLiteral("3D models (.%1)").arg(suffix));
            }
            if (isOn(o.value(QLatin1String("voiceIsolation"))))
                add(QStringLiteral("Voice isolation"));
            for (const auto &item:o.value("fx").toArray()) {
                const auto obj=item.toObject();
                if (obj.value("on").toBool(true) && !fx::find(obj.value("kind").toString()))
                    add("Unknown effect: "+obj.value("kind").toString());
            }
            for (const auto &mask : o.value(QLatin1String("vectorMasks")).toArray())
                if (mask.toObject().value(QLatin1String("followsTrack")).toBool())
                    add(QStringLiteral("Masks that follow a track"));
            if (!looks::available(o.value("grade").toObject().value("look").toString()))
                add(QStringLiteral("Color looks (LUT)"));
            const QString blend = o.value(QLatin1String("blend")).toString();
            if (!blend.isEmpty() && blend != QLatin1String("normal") && moga::blend::modeFor(blend) == moga::blend::Mode::Native
                && blendMode(blend) == QPainter::CompositionMode_SourceOver)
                add(QStringLiteral("Blend mode %1 (shown as normal)").arg(blend));
            if (c.transitionIn) {
                static const QStringList drawn{QStringLiteral("dissolve"), QStringLiteral("dipToBlack"),
                                               QStringLiteral("dipToWhite"), QStringLiteral("wipe"),
                                               QStringLiteral("slide"), QStringLiteral("push")};
                if (!drawn.contains(c.transitionIn->kind) && !transitions::supports(c.transitionIn->kind))
                    add(QStringLiteral("Transition %1 (shown as dissolve)").arg(c.transitionIn->kind));
            }
            const QJsonObject tracks = o.value(QLatin1String("anim")).toObject().value(QLatin1String("tracks")).toObject();
            static const QStringList animated{QStringLiteral("x"), QStringLiteral("y"), QStringLiteral("scale"),
                                              QStringLiteral("rotation"), QStringLiteral("opacity"),
                                              QStringLiteral("exposure"), QStringLiteral("contrast"),
                                              QStringLiteral("saturation"), QStringLiteral("color.temp"), QStringLiteral("color.tint"),
                                              QStringLiteral("posZ"), QStringLiteral("rotX"), QStringLiteral("rotY"),
                                              QStringLiteral("cam.posX"), QStringLiteral("cam.posY"), QStringLiteral("cam.posZ"),
                                              QStringLiteral("cam.poiX"), QStringLiteral("cam.poiY"), QStringLiteral("cam.poiZ"),
                                              QStringLiteral("cam.rotX"), QStringLiteral("cam.rotY"), QStringLiteral("cam.rotZ"),
                                              QStringLiteral("cam.fov"), QStringLiteral("cam.dofFocus"), QStringLiteral("cam.dofAperture"),
                                              QStringLiteral("light.posX"), QStringLiteral("light.posY"),
                                              QStringLiteral("light.posZ"), QStringLiteral("light.intensity")};
            const auto fxTracks=fx::tracks(o);
            for (const QString &key : tracks.keys())
                if (!animated.contains(key) && !fxTracks.contains(key) && !key.startsWith("stylize.") && !key.startsWith("vmask."))
                    add(QStringLiteral("Keyframes on %1").arg(key.startsWith(QLatin1String("fx.")) ? QStringLiteral("effects") : key));
            if (c.kind == QLatin1String("audio") && (std::abs(c.speed - 1) > 1e-6 || o.value(QLatin1String("ramp")).isObject()))
                add(QStringLiteral("Pitch correction on retimed audio (pitch follows speed)"));
        }
    };

    scan(project.clips);
    if (project.compositions)
        for (const Composition &c : *project.compositions)
            scan(c.clips);
    if (project.mainCompSnapshot)
        scan(project.mainCompSnapshot->clips);
    if (project.hdr.value_or(false))
        add(QStringLiteral("HDR (rendered as SDR)"));
    return out;
}

} // namespace moga
