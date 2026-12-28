#include "fxkernels.h"
#include "gpu.h"
#include "looks.h"

#include <QColor>
#include <QVector3D>
#include <algorithm>
#include <cmath>
#include <numbers>
#include <vector>

namespace moga::fx {
namespace {
using V = QVector3D;
float unit(float x) { return std::clamp(x, 0.f, 1.f); }
float luma(V c) { return QVector3D::dotProduct(c, {.2126f, .7152f, .0722f}); }
V mono(float x) { return {x, x, x}; }
V mix(V a, V b, float x) { return a + (b-a)*x; }
V hsv(double hue, float saturation, float brightness)
{
    const auto c = QColor::fromHsvF(float(hue/360 - std::floor(hue/360)), unit(saturation), unit(brightness));
    return {c.redF(), c.greenF(), c.blueF()};
}

// Dispatch once per frame. Colour functions work on straight RGB, mask functions scale premultiplied data.
template<class F> void pixels(QImage &img, F fn)
{
    for (int y = 0; y < img.height(); ++y) {
        auto *row = reinterpret_cast<QRgb *>(img.scanLine(y));
        for (int x = 0; x < img.width(); ++x)
            if (qAlpha(row[x])) row[x] = fn(row[x], x, y);
    }
}

template<class F> void rgb(QImage &img, F fn)
{
    pixels(img, [&](QRgb p, int x, int y) {
        const int a = qAlpha(p);
        const float scale = 1.f / float(a);
        const V out = fn(V(qRed(p)*scale, qGreen(p)*scale, qBlue(p)*scale), x, y);
        return qRgba(qRound(unit(out.x())*a), qRound(unit(out.y())*a), qRound(unit(out.z())*a), a);
    });
}

QRgb masked(QRgb p, float amount)
{
    if (amount >= 1) return p;
    if (amount <= 0) return 0;
    return qRgba(qRound(qRed(p)*amount), qRound(qGreen(p)*amount),
                 qRound(qBlue(p)*amount), qRound(qAlpha(p)*amount));
}

void mosaic(QImage &img, float size)
{
    const auto sample = [size](int n, int length) {
        const float center = length * .5f;
        const float index = std::round((n + .5f - center) / size);
        return std::clamp(int(center + index*size), 0, length-1);
    };
    const QImage source = img;
    std::vector<int> xs(size_t(img.width()));
    for (int x = 0; x < img.width(); ++x) xs[x] = sample(x, img.width());
    for (int y = 0; y < img.height(); ++y) {
        const auto *in = reinterpret_cast<const QRgb *>(source.constScanLine(sample(y, img.height())));
        auto *row = reinterpret_cast<QRgb *>(img.scanLine(y));
        for (int x = 0; x < img.width(); ++x) row[x] = in[xs[x]];
    }
}
} // namespace

bool color(QImage &image, const QString &kind, const Values &v, double)
{
    static const QHash<QString,QString> recipes{
        {"sepia","Sepia"}, {"filmPortra","Portra"}, {"dayNight","Day for night"},
        {"infrared","Infrared"}, {"cinematic","Cinematic"}, {"animeLook","Anime"}
    };
    const auto recipe = recipes.constFind(kind);
    if (recipe != recipes.cend()) {
        looks::apply(image, QJsonObject{{"look", recipe.value()}});
        image.convertTo(QImage::Format_ARGB32_Premultiplied);
        return true;
    }
    // The pixel kernels below run on the GPU when one is available (media/gpu.cpp, Direct3D 11).
    if (gpu::color(image, kind, v))
        return true;
    const auto pct = [&](const char *key) { return float(v.value(QLatin1String(key)) * .01); };
    const float w = float(image.width()), h = float(image.height()), side = std::min(w, h);
    if (kind == "channelShuffle") {
        const bool reverse = v["order"] >= .5;
        pixels(image, [=](QRgb p, int, int) {
            return reverse ? qRgba(qBlue(p), qRed(p), qGreen(p), qAlpha(p))
                           : qRgba(qGreen(p), qBlue(p), qRed(p), qAlpha(p));
        });
    } else if (kind == "roundCorners") {
        const float r = std::clamp(pct("radius"), 0.f, .5f)*side;
        const float f = std::max(1.f, pct("feather")*side);
        if (!r || side-f <= 2) return true;
        pixels(image, [=](QRgb p, int x, int y) {
            const float dx = r - std::min(x+.5f, w-x-.5f), dy = r - std::min(y+.5f, h-y-.5f);
            const float d = dx > 0 && dy > 0 ? std::sqrt(dx*dx + dy*dy) : std::max(dx,dy);
            const float t = unit((r-d)/f);
            return masked(p, t*t*(3-2*t));
        });
    } else if (kind == "bleachBypass") {
        const float contrast = 1 + pct("contrast")*.25f;
        rgb(image, [=](V c, int, int) {
            const float g = luma(c);
            for (int i = 0; i < 3; ++i) {
                const float m = c[i] < .5f ? 2*c[i]*g : 1-2*(1-c[i])*(1-g);
                c[i] += (m-c[i])*.55f;
            }
            return (mix(c, mono(luma(c)), .3f) - mono(.5f))*contrast + mono(.5f);
        });
    } else if (kind == "blackWhite") {
        const float contrast = 1 + pct("contrast")*.6f;
        rgb(image, [=](V c, int, int) { return mono(.5f + (luma(c)-.5f)*contrast); });
    } else if (kind == "invert") {
        pixels(image, [](QRgb p, int, int) {
            const int a = qAlpha(p);
            return qRgba(a-qRed(p), a-qGreen(p), a-qBlue(p), a);
        });
    } else if (kind == "channelMixer") {
        const V r(pct("rr"), pct("rg"), pct("rb")), g(pct("gr"), pct("gg"), pct("gb"));
        const V b(pct("br"), pct("bg"), pct("bb"));
        rgb(image, [=](V c, int, int) { return V(V::dotProduct(r,c), V::dotProduct(g,c), V::dotProduct(b,c)); });
    } else if (kind == "duoTone" || kind == "tint") {
        const bool tint = kind == "tint";
        const V a = tint ? hsv(v["blackHue"], .75f, .14f) : hsv(v["shadow"], .85f, .28f);
        const V b = tint ? hsv(v["whiteHue"], .45f, 1) : hsv(v["light"], .7f, 1);
        const float amount = tint ? pct("amount") : 1.f;
        rgb(image, [=](V c, int, int) { return mix(c, mix(a,b,luma(c)), amount); });
    } else if (kind == "tritone") {
        const V a = hsv(v["shadows"], .85f, .22f), b = hsv(v["midtones"], .75f, .62f);
        const V d = hsv(v["highlights"], .55f, 1);
        const float blend = pct("blend");
        rgb(image, [=](V c, int, int) {
            const float g = luma(c);
            return mix(c, mix(mix(a,b,g), mix(b,d,g), g), blend);
        });
    } else if (kind == "threshold") {
        const float level = pct("level");
        rgb(image, [=](V c, int, int) { return mono(luma(c) >= level ? 1.f : 0.f); });
    } else if (kind == "mosaic") {
        mosaic(image, std::max(2.f, pct("size")*side*.09f));
    } else if (kind == "posterize") {
        const float n = std::max(1.f, float(std::round(v["levels"]))-1.f);
        rgb(image, [=](V c, int, int) {
            for (int i = 0; i < 3; ++i) c[i] = std::round(c[i]*n)/n;
            return c;
        });
    } else if (kind == "unmult") {
        const float boost = pct("boost"), clip = pct("threshold");
        pixels(image, [=](QRgb p, int, int) {
            const float g = (.34f*qRed(p) + .59f*qGreen(p) + .14f*qBlue(p))/qAlpha(p);
            return masked(p, g*boost-clip);
        });
    } else if (kind == "fill") {
        const V fill = hsv(v["hue"], pct("sat"), pct("bri"));
        const float opacity = pct("opacity");
        rgb(image, [=](V c, int, int) { return mix(c, fill, opacity); });
    } else if (kind == "gradientRamp" || kind == "linearWipe" || kind == "venetianBlinds") {
        const float angle = float(v["angle"] * std::numbers::pi / 180.);
        // Core Image coordinates grow upwards.
        const float dx = std::cos(angle), dy = -std::sin(angle);
        if (kind == "gradientRamp") {
            const V a = hsv(v["startHue"], .85f, .9f), b = hsv(v["endHue"], .85f, .9f);
            const float blend = pct("blend"), sx = w*dx, sy = h*dy;
            const float inv = 1.f / std::max(1.f, sx*sx + sy*sy);
            rgb(image, [=](V c, int x, int y) {
                const float t = .5f + ((x+.5f-w*.5f)*sx + (y+.5f-h*.5f)*sy)*inv;
                return mix(c, mix(a,b,unit(t)), blend);
            });
            return true;
        }
        const float done = pct("completion");
        if (done <= .001f) return true;
        if (done >= .999f) {
            image.fill(Qt::transparent);
            return true;
        }
        const float pos = (done-.5f)*(std::abs(dx)*w + std::abs(dy)*h);
        const float feather = std::max(1.f, pct("feather")*side*.25f);
        const float period = std::max(4.f, pct("width")*side*.18f);
        const bool stripes = kind == "venetianBlinds";
        pixels(image, [=](QRgb p, int x, int y) {
            const float dist = (x+.5f-w*.5f)*dx + (y+.5f-h*.5f)*dy;
            if (!stripes) return masked(p, .5f + (dist-pos)/feather);
            const float phase = std::abs(dist - period*std::round(dist/period));
            return masked(p, .5f + (1-done)*period*.5f - phase);
        });
    } else {
        return false;
    }
    return true;
}
} // namespace moga::fx
