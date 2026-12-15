#include "particles.h"

#include <QPainter>
#include <QPainterPath>
#include <QRadialGradient>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <numbers>
#include <vector>

namespace moga::particles {
namespace {

constexpr double pi = std::numbers::pi;

double number(const QJsonObject &o, const char *key, double fallback)
{
    return o.value(QLatin1String(key)).toDouble(fallback);
}

// The same stable hash as ParticleSpec.rand(): the particle born at k/rate keeps its
// trajectory between frames and exports. Ported 1:1 from Particles.swift.
double rand(int k, int salt, int seed)
{
    std::uint64_t h = std::uint64_t(std::uint64_t(k) * 73856093ull
        ^ std::uint64_t(salt) * 19349663ull ^ std::uint64_t(seed) * 83492791ull);
    h ^= h >> 33, h *= 0xff51afd7ed558ccdull;
    h ^= h >> 33, h *= 0xc4ceb9fe1a85ec53ull;
    h ^= h >> 33;
    return double(h % 1000000ull) / 1000000.0;
}

QString sprite(const QJsonObject &spec)
{
    return spec.value(QLatin1String("sprite")).toString(QStringLiteral("soft"));
}

struct Alive {
    double x, y, size, alpha, t, spin;
};

// The particles alive `time` seconds into the emission, in screen pixels (y down, so the same
// angle "0 upwards" as the Mac's Core Graphics view). Cap at 2000 drawn, like the Mac.
std::vector<Alive> alive(const QJsonObject &spec, double time, int w, int h)
{
    const double rate = std::clamp(number(spec, "rate", 40.0), 1.0, 300.0);
    const double life = std::clamp(number(spec, "life", 1.8), 0.2, 8.0);
    const double speed = number(spec, "speed", 0.3);
    const double angle = number(spec, "angle", 0.0);
    const double spread = number(spec, "spread", 40.0);
    const double gravity = number(spec, "gravity", 0.0);
    const double size = number(spec, "size", 0.03);
    const double sizeEnd = number(spec, "sizeEnd", 0.3);
    const double x = number(spec, "x", 0.5);
    const double y = number(spec, "y", 0.8);
    const double width = number(spec, "width", 0.0);
    const int seed = int(number(spec, "seed", 7.0));
    const double shortSide = std::min(w, h);

    const int first = int(std::max(0.0, std::ceil((time - life) * rate)));
    const int last = int(std::floor(time * rate));
    if (last < first)
        return {};
    const int count = std::min(last - first + 1, 2000);
    std::vector<Alive> out;
    out.reserve(size_t(count));
    for (int k = first; k < first + count; ++k) {
        const double age = time - double(k) / rate;
        const double t = age / life;
        if (t < 0 || t >= 1)
            continue;
        const double theta = (angle + (rand(k, 1, seed) - 0.5) * spread) * pi / 180.0;
        const double v = speed * (0.6 + 0.8 * rand(k, 2, seed));
        const double ex = x * w + (rand(k, 3, seed) - 0.5) * width * w;
        const double ey = y * h;
        // The Mac draws on a Core Graphics canvas whose y grows up; here the sign flips once.
        const double px = ex + std::sin(theta) * v * age * shortSide;
        const double py = ey - (std::cos(theta) * v * age - 0.5 * gravity * age * age) * shortSide;
        const double fadeIn = std::min(t / 0.1, 1.0);
        const double off = std::clamp((t - 0.55) / 0.45, 0.0, 1.0);
        const double alpha = fadeIn * (1 - off * off * (3 - 2 * off));
        const double s = std::max(size * shortSide * (1 + (sizeEnd - 1) * t) * (0.7 + 0.6 * rand(k, 4, seed)), 0.5);
        out.push_back(Alive{px, py, s, alpha, t, rand(k, 5, seed) * 360.0});
    }
    return out;
}

} // namespace

QStringList presets()
{
    static const QStringList result = QStringLiteral("sparks snow embers fireflies stars confetti")
                                          .split(QLatin1Char(' '));
    return result;
}

bool isPreset(const QString &name) { return presets().contains(name); }

QImage image(const QJsonObject &spec, const QColor &birth, double u, const QSize &canvas)
{
    const int w = canvas.width(), h = canvas.height();
    if (w <= 0 || h <= 0 || w > 16383 || h > 16383 || !birth.isValid())
        return {};
    const std::vector<Alive> live =
        alive(spec, u + (spec.value(QLatin1String("prewarm")).toBool(false) ? std::clamp(number(spec, "life", 1.8), 0.2, 8.0) : 0.0), w, h);
    if (live.empty())
        return {};

    const bool fadeColor = spec.value(QLatin1String("fadeColor")).toBool(true);
    const QJsonObject endObject = spec.value(QLatin1String("endColor")).toObject();
    const QColor end = endObject.isEmpty()
        ? QColor::fromRgbF(1.0, 0.2, 0.05, 1.0)
        : QColor::fromRgbF(float(number(endObject, "r", 1.0)), float(number(endObject, "g", 0.2)),
                           float(number(endObject, "b", 0.05)), float(number(endObject, "a", 1.0)));
    const QString kind = sprite(spec);
    const bool glows = kind == QLatin1String("soft") || kind == QLatin1String("spark");
    const int seed = int(number(spec, "seed", 7.0));

    QImage image(w, h, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    QPainter painter(&image);
    painter.setRenderHint(QPainter::Antialiasing, kind != QLatin1String("soft"));
    painter.setCompositionMode(glows ? QPainter::CompositionMode_Plus
                                     : QPainter::CompositionMode_SourceOver);
    for (const Alive &p : live) {
        const double e = fadeColor ? p.t : 0.0;
        QColor tone = birth;
        tone.setRedF(float(birth.redF() + (end.redF() - birth.redF()) * e));
        tone.setGreenF(float(birth.greenF() + (end.greenF() - birth.greenF()) * e));
        tone.setBlueF(float(birth.blueF() + (end.blueF() - birth.blueF()) * e));
        double alpha = std::clamp(p.alpha * birth.alphaF(), 0.0, 1.0);
        if (alpha <= 0.002)
            continue;
        const QPointF center(p.x, p.y);
        const double s = p.size;
        if (kind == QLatin1String("soft")) {
            QRadialGradient glow(center, s);
            glow.setColorAt(0, QColor::fromRgbF(tone.redF(), tone.greenF(), tone.blueF(), alpha));
            glow.setColorAt(1, QColor::fromRgbF(tone.redF(), tone.greenF(), tone.blueF(), 0.0f));
            painter.setBrush(glow);
            painter.setPen(Qt::NoPen);
            painter.drawEllipse(center, s, s);
        } else if (kind == QLatin1String("dot")) {
            painter.setPen(Qt::NoPen);
            painter.setBrush(QColor::fromRgbF(tone.redF(), tone.greenF(), tone.blueF(), alpha));
            painter.drawEllipse(center, s / 2, s / 2);
        } else if (kind == QLatin1String("spark")) {
            // A four-point star with a bright core, twinkling through its life.
            const double tw = 0.6 + 0.4 * std::sin(p.t * 24 + p.spin);
            const double lon = s * 1.6, thin = s * 0.14;
            QColor star = QColor::fromRgbF(tone.redF(), tone.greenF(), tone.blueF(), alpha * tw);
            QPainterPath path;
            path.moveTo(center.x(), center.y() - lon * 0.64);
            const auto corner = [&](double dx, double dy, int order) {
                path.lineTo(center.x() + dx, center.y() - dy);
            };
            path.lineTo(center.x() + thin, center.y() - thin);
            path.lineTo(center.x() + lon * 0.64, center.y());
            path.lineTo(center.x() + thin, center.y() + thin);
            path.lineTo(center.x(), center.y() + lon * 0.64);
            path.lineTo(center.x() - thin, center.y() + thin);
            path.lineTo(center.x() - lon * 0.64, center.y());
            path.lineTo(center.x() - thin, center.y() - thin);
            path.closeSubpath();
            painter.setPen(Qt::NoPen);
            painter.setBrush(star);
            painter.drawPath(path);
            QRadialGradient core(center, s * 0.7);
            core.setColorAt(0, QColor::fromRgbF(tone.redF(), tone.greenF(), tone.blueF(), alpha * tw * 0.8f));
            core.setColorAt(1, QColor::fromRgbF(tone.redF(), tone.greenF(), tone.blueF(), 0.0f));
            painter.setBrush(core);
            painter.drawEllipse(center, s * 0.7, s * 0.7);
        } else {
            // A square tumbles: it spins while falling, with its spin fixed per k.
            painter.save();
            painter.translate(center);
            painter.rotate((p.spin + p.t * 540) * pi / 180.0);
            painter.setPen(Qt::NoPen);
            painter.setBrush(QColor::fromRgbF(tone.redF(), tone.greenF(), tone.blueF(), alpha));
            painter.drawRect(QRectF(-s / 2, -s * 0.3, s, s * 0.6));
            painter.restore();
        }
    }
    painter.end();
    return image;
}

} // namespace moga::particles
