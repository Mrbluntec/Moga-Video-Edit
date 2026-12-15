#pragma once

#include <QImage>
#include <algorithm>
#include <array>
#include <cmath>

namespace moga::blend {

enum class Mode { Native, Hue, Saturation, Color, Luminosity };

inline Mode modeFor(const QString &key)
{
    if (key == "hue") return Mode::Hue;
    if (key == "saturation") return Mode::Saturation;
    if (key == "color") return Mode::Color;
    if (key == "luminosity") return Mode::Luminosity;
    return Mode::Native;
}

// Non-separable blend functions (W3C Compositing and Blending). Components are in [0,255].
using RGB = std::array<float, 3>;

inline float lum(const RGB &c) { return 0.30f*c[0] + 0.59f*c[1] + 0.11f*c[2]; }
inline float sat(const RGB &c)
{
    const auto [lo, hi] = std::minmax_element(c.begin(), c.end());
    return *hi - *lo;
}

inline RGB combine(const RGB &base, const RGB &top, Mode mode)
{
    RGB c = mode == Mode::Luminosity || mode == Mode::Saturation ? base : top;
    if (mode == Mode::Hue || mode == Mode::Saturation) {
        const float range = sat(c);
        const float factor = range > 0 ? sat(mode == Mode::Hue ? base : top) / range : 0;
        // A constant offset cancels when replacing luminance below.
        for (float &v : c) v *= factor;
    }
    const float l = lum(mode == Mode::Luminosity ? top : base);
    const float delta = l - lum(c);
    const auto [lo, hi] = std::minmax_element(c.begin(), c.end());
    const float minValue = *lo + delta, maxValue = *hi + delta;
    const float scale = minValue < 0 ? l / (l - minValue)
                      : maxValue > 255 ? (255 - l) / (maxValue - l) : 1;
    for (float &v : c) v = l + (v + delta - l) * scale;
    return c;
}

inline RGB rgb(QRgb c)
{
    const QRgb straight = qUnpremultiply(c);
    return {float(qRed(straight)), float(qGreen(straight)), float(qBlue(straight))};
}

// Both images use premultiplied ARGB32. Precomps may have a transparent backdrop.
inline void composite(QImage &target, const QImage &layer, Mode mode, double opacity)
{
    Q_ASSERT(target.size() == layer.size());
    for (int y = 0; y < target.height(); ++y) {
        const auto *src = reinterpret_cast<const QRgb *>(layer.constScanLine(y));
        auto *dst = reinterpret_cast<QRgb *>(target.scanLine(y));
        for (int x = 0; x < target.width(); ++x) {
            if (!qAlpha(src[x])) continue;
            const float a = float(opacity) * qAlpha(src[x]) / 255.f;
            const float b = qAlpha(dst[x]) / 255.f;
            const RGB top = rgb(src[x]), base = rgb(dst[x]);
            const RGB mixed = combine(base, top, mode);
            const int alpha = std::clamp(qRound(255.f * (a + b * (1 - a))), 0, 255);
            const auto channel = [&](int i) {
                return std::clamp(qRound(a * ((1 - b) * top[i] + b * mixed[i])
                                      + (1 - a) * b * base[i]), 0, alpha);
            };
            dst[x] = qRgba(channel(0), channel(1), channel(2), alpha);
        }
    }
}

} // namespace moga::blend
