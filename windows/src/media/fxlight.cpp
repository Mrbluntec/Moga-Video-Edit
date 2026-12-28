#include "fxkernels.h"
#include "gpu.h"

#include <QColor>
#include <algorithm>
#include <array>
#include <cmath>

namespace moga::fx {
namespace {

// Channels are in premultiplied 0..255 space throughout the kernel chain.
struct Pixel {
    double r, g, b, a;
    Pixel operator+(Pixel p) const { return {r+p.r,g+p.g,b+p.b,a+p.a}; }
    Pixel operator-(Pixel p) const { return {r-p.r,g-p.g,b-p.b,a-p.a}; }
    Pixel operator*(double k) const { return {r*k,g*k,b*k,a*k}; }
    QRgb rgba() const
    {
        const int alpha = int(std::clamp(a + 0.5, 0., 255.));
        auto channel = [alpha](double n) { return std::clamp(int(n + 0.5), 0, alpha); };
        return qRgba(channel(r), channel(g), channel(b), alpha);
    }
};

Pixel read(QRgb p) { return {double(qRed(p)),double(qGreen(p)),double(qBlue(p)),double(qAlpha(p))}; }
const QRgb *row(const QImage &im, int y) { return reinterpret_cast<const QRgb *>(im.constScanLine(y)); }

template<class F> void map(QImage &im, F fn)
{
    im.detach();
    for (int y = 0; y < im.height(); ++y) {
        auto *line = reinterpret_cast<QRgb *>(im.scanLine(y));
        for (int x = 0; x < im.width(); ++x)
            line[x] = fn(read(line[x]), x, y).rgba();
    }
}

// Sliding windows keep each pass linear regardless of the blur radius.
void box(QImage &im, QImage &tmp, int radius, bool vertical)
{
    if (!radius) return;
    const int w = im.width(), h = im.height();
    const int length = vertical ? h : w;
    const int stride = vertical ? w : 1;
    const double inv = 1. / (2 * radius + 1);
    auto *dest = reinterpret_cast<QRgb *>(tmp.bits());
    const auto *src = reinterpret_cast<const QRgb *>(im.constBits());
    for (int i = 0; i < (vertical ? w : h); ++i) {
        const int base = vertical ? i : i*w;
        auto sample = [&](int t) { return read(src[base + std::clamp(t,0,length-1)*stride]); };
        Pixel sum = sample(0) * (radius + 1);
        for (int j = 1; j <= radius; ++j)
            sum = sum + sample(j);
        for (int j = 0; j < length; ++j) {
            dest[base + j*stride] = (sum*inv).rgba();
            sum = sum + sample(j + radius + 1) - sample(j - radius);
        }
    }
    im.swap(tmp);
}

// Three unequal box widths approximate a Gaussian of the requested variance.
// Wide kernels use a smaller surface. Keep the short axis resolved for anamorphic halos.
QImage blur(const QImage &input, double sx, double sy = -1)
{
    if (sy < 0) sy = sx;
    if (std::max(sx,sy) < 0.35) return input;
    const int scale = std::clamp(int(std::min(sx,sy) / 3),1,16);
    QImage work = scale == 1 ? input.copy()
        : input.scaled(std::max(1,input.width()/scale), std::max(1,input.height()/scale),
                       Qt::IgnoreAspectRatio,Qt::SmoothTransformation).convertToFormat(QImage::Format_ARGB32_Premultiplied);
    std::array<gpu::BoxStep,6> steps;
    auto axis = [&](double sigma, bool vertical) {
        const double variance = std::pow(sigma / scale,2);
        const int lo = std::max(0,int(std::sqrt(variance + 0.25) - 0.5));
        const int extra = int(std::round(3*(variance - lo*(lo+1))/(2*(lo+1))));
        for (int pass = 0; pass < 3; ++pass)
            steps[size_t(pass + (vertical ? 3 : 0))] = {lo + int(pass < extra),vertical};
    };
    axis(sx,false);
    axis(sy,true);
    // All six passes in one trip to the card (media/gpu.cpp), or on the CPU.
    if (!gpu::boxPasses(work,steps)) {
        QImage tmp(work.size(),work.format());
        if (tmp.isNull()) return input;
        for (const auto &step : steps)
            box(work,tmp,step.radius,step.vertical);
    }
    return work.scaled(input.size(),Qt::IgnoreAspectRatio,Qt::SmoothTransformation);
}

Pixel tint(double hue, double sat)
{
    return read(QColor::fromHsv(int(hue)%360, std::clamp(int(sat*255),0,255),255).rgb());
}

// Additive light can extend beyond a matte. Only the visible energy expands coverage.
Pixel screen(Pixel p, Pixel light)
{
    auto combine = [](double x, double y) { return x + (1-x/255)*std::clamp(y,0.,255.); };
    const double coverage = std::max({light.r,light.g,light.b});
    return {combine(p.r,light.r),combine(p.g,light.g),combine(p.b,light.b),combine(p.a,coverage)};
}

void bloom(QImage &im, const QImage &halo, double gain, int shift = 0)
{
    map(im,[&](Pixel p,int x,int y) {
        const auto *line = row(halo,y);
        Pixel h = read(line[x]);
        if (shift) {
            h.r = qRed(line[std::max(0,x-shift)]);
            h.b = qBlue(line[std::min(im.width()-1,x+shift)]);
        }
        return screen(p,h*gain);
    });
}

void median(QImage &im)
{
    const QImage src = im;
    map(im,[&](Pixel p,int x,int y) {
        if (x < 1 || y < 1 || x+1 == src.width() || y+1 == src.height()) return p;
        std::array<QRgb,9> pixels;
        for (int j = -1; j <= 1; ++j)
            std::copy_n(row(src,y+j)+x-1,3,pixels.begin()+(j+1)*3);
        std::nth_element(pixels.begin(),pixels.begin()+4,pixels.end(),
                         [](QRgb a,QRgb b){ return qGray(a)<qGray(b); });
        return read(pixels[4]);
    });
}

void highlights(QImage &im,double threshold,double gain)
{
    map(im,[=](Pixel p,int,int) {
        auto bright = [&](double c) { return std::clamp((c-threshold*p.a)*gain,0.,p.a); };
        return Pixel{bright(p.r),bright(p.g),bright(p.b),p.a};
    });
}

} // namespace

bool light(QImage &image, const QString &kind, const Values &v, double time)
{
    const int w = image.width(), h = image.height();
    const double side = std::min(w,h);
    if (!side) return false;
    const auto pct = [&](const char *key) { return v.value(QLatin1String(key)) * 0.01; };
    const double radius = pct("radius"), strength = pct("intensity");
    const double cx = w*pct("centerX"), cy = h*pct("centerY");
    const double angle = v.value("angle") * 0.017453292519943295;
    const double dx = std::cos(angle), dy = -std::sin(angle);
    if (kind == "gaussianBlur") {
        image = blur(image,side*radius*0.05);
    } else if (kind == "directionalBlur" || kind == "radialBlur" || kind == "lightRays") {
        const bool linear = kind == "directionalBlur", rays = kind == "lightRays";
        const double distance = linear ? pct("length")*w*0.06 :
                                rays ? radius*side*0.09 : pct("amount")*side*0.055;
        if ((!rays && distance < 0.1) || (rays && strength <= 0)) return true;
        const int n = std::clamp(int(std::ceil(distance)),1,20);
        if (gpu::available()) {
            QImage src = image;
            if (rays) {
                if (!gpu::highlights(src, 1./3, 1.8))
                    highlights(src, 1./3, 1.8);
                if (gpu::rays(src, linear, dx, dy, cx, cy, side, distance, n, 0.0, false)
                    && gpu::bloomScreen(image, src, strength * 1.15, 0))
                    return true;
            } else if (gpu::rays(image, linear, dx, dy, cx, cy, side, distance, n, 0.0, false)) {
                return true;
            }
        }
        QImage src = image;
        if (rays) highlights(src,1./3,1.8);
        map(image,[&](Pixel p,int x,int y) {
            const double k = distance/n;
            const double ux = k*(linear ? dx : (cx-x)*2/side);
            const double uy = k*(linear ? dy : (cy-y)*2/side);
            Pixel sum{};
            for (int i = -n; i <= n; ++i) {
                const int xx = std::clamp(int(x+ux*i+0.5),0,w-1);
                const int yy = std::clamp(int(y+uy*i+0.5),0,h-1);
                sum = sum + read(row(src,yy)[xx]);
            }
            Pixel result = sum*(1./(2*n+1));
            return rays ? screen(p,result*(strength*1.15)) : result;
        });
    } else if (kind == "dreamBlur" || kind == "lensBlur") {
        const bool lens = kind == "lensBlur";
        const QImage soft = blur(image,std::min(100.,side*0.04*(lens ? pct("blur") : radius)));
        const double focus = pct("focus")*side*0.5, glow = pct("glow")*0.45;
        if (!lens && gpu::dreamBlur(image, soft, glow)) return true;
        if (lens && gpu::lensBlur(image, soft, focus, 0.4 * side)) return true;
        map(image,[&](Pixel p,int x,int y) {
            const Pixel b = read(row(soft,y)[x]);
            if (!lens) return screen(p*0.45+b*0.55,b*glow);
            const double d = std::hypot(x+0.5-w*0.5,y+0.5-h*0.5);
            return p+(b-p)*std::clamp((d-focus)/(0.4*side),0.,1.);
        });
    } else if (kind == "sharpen" || kind == "unsharpMask" || kind == "brushStrokes") {
        const bool brush = kind == "brushStrokes", sharpen = kind == "sharpen";
        if (brush) {
            const int passes = 1 + int(pct("size")*4);
            for (int i = 0; i < passes; ++i) median(image);
        }
        const double sigma = brush ? std::max(1.5,side*0.004) :
                             sharpen ? std::max(1.,side*0.003) : v.value("radius");
        const double amount = brush ? 1.1 : sharpen ? pct("strength")*2.2 : strength;
        const QImage soft = blur(image,sigma);
        const double levels = brush && pct("flatten") > 0.03 ? 32 - pct("flatten")*26 : 0;
        if (gpu::sharpen(image, soft, amount, levels)) return true;
        map(image,[&](Pixel p,int x,int y) {
            Pixel out = p+(p-read(row(soft,y)[x]))*amount;
            out.a = p.a;
            if (levels > 0 && p.a > 0) {
                const double step = p.a/levels;
                out.r = std::round(out.r/step)*step;
                out.g = std::round(out.g/step)*step;
                out.b = std::round(out.b/step)*step;
            }
            return out;
        });
    } else if (kind == "glow") {
        if (!gpu::bloomScreen(image, blur(image, std::max(0.5, radius * side * 0.06)), strength * 2, 0))
            bloom(image, blur(image, std::max(0.5, radius * side * 0.06)), strength * 2);
    } else if (kind == "deepGlow") {
        const double exposure = pct("exposure");
        if (exposure <= 0.005) return true;
        QImage bright = image;
        const double threshold = std::clamp(pct("threshold"),0.,0.95);
        if (!gpu::highlights(bright, threshold, 1 / (1 - threshold)))
            highlights(bright, threshold, 1 / (1 - threshold));
        const double amount = pct("tintAmount");
        const Pixel c = tint(v.value("tint"),0.9);
        const int tintRGB[3] = {int(c.r), int(c.g), int(c.b)};
        if (amount > 0) {
            if (!gpu::tintScale(bright, tintRGB, amount))
                map(bright,[&](Pixel p,int,int) {
                    return Pixel{p.r*(1+(c.r/255-1)*amount),p.g*(1+(c.g/255-1)*amount),
                                 p.b*(1+(c.b/255-1)*amount),p.a};
                });
        }
        const double aspect = pct("aspect");
        const double stretch = aspect < 0 ? 1/(1-aspect*2.2) : 1+aspect*2.2;
        const double base = std::max(1.,radius*side*0.032);
        QImage halo(image.size(),image.format());
        if (halo.isNull()) return true;
        halo.fill(Qt::transparent);
        struct Octave { double scale, weight; };
        constexpr Octave octaves[] = {{0.18,0.42},{0.42,0.28},{0.95,0.19},{2,0.12},{4,0.07}};
        for (auto oct : octaves) {
            const double r = std::min(220.,base*oct.scale);
            const QImage layer = blur(bright,r*stretch,r/stretch);
            if (!gpu::addScaled(halo, layer, oct.weight * exposure))
                map(halo,[&](Pixel p,int x,int y) {
                    return p+read(row(layer,y)[x])*(oct.weight*exposure);
                });
        }
        const int shift = std::max(0,int(std::round(pct("chroma")*side*0.012)));
        if (!gpu::bloomScreen(image, halo, 1, shift))
            bloom(image,halo,1,shift);
    } else if (kind == "lightWrap") {
        const auto soft = blur(image,std::max(1.,pct("width")*side*0.04));
        const Pixel c = tint(v.value("hue"),pct("saturation"));
        const int cRGB[3] = {int(c.r), int(c.g), int(c.b)};
        if (gpu::lightWrap(image, soft, cRGB, strength)) return true;
        map(image,[&](Pixel p,int x,int y) {
            const double rim = (1.-qAlpha(row(soft,y)[x])/255.)*strength;
            const Pixel lit = c*rim;
            return Pixel{p.r+(p.a-p.r)*lit.r/255,p.g+(p.a-p.g)*lit.g/255,
                         p.b+(p.a-p.b)*lit.b/255,p.a};
        });
    } else if (kind == "dropShadow") {
        const auto soft = blur(image,v.value("softness")*side*0.45/1080);
        const double dist = v.value("distance")*side/1080;
        const int ox = int(std::round(dx*dist)), oy = int(std::round(-dy*dist));
        const double opacity = pct("opacity");
        if (gpu::dropShadow(image, soft, ox, oy, opacity)) return true;
        map(image,[&](Pixel p,int x,int y) {
            if (x-ox >= 0 && x-ox < w && y-oy >= 0 && y-oy < h)
                p.a += (1-p.a/255)*qAlpha(row(soft,y-oy)[x-ox])*opacity;
            return p;
        });
    } else if (kind == "lightSweep") {
        const double span = std::abs(dx)*w+std::abs(dy)*h;
        const double center = (std::fmod(time*v.value("speed")/40,1.6)-0.8)*span;
        const double width = std::max(4.,pct("width")*span*0.6);
        if (gpu::lightSweep(image, dx, dy, center, width, strength)) return true;
        map(image,[&](Pixel p,int x,int y) {
            const double d = (x+0.5-w*0.5)*dx+(y+0.5-h*0.5)*dy-center;
            const double gain = std::max(0.,1-std::abs(d)/width)*strength;
            return Pixel{p.r+(p.a-p.r)*gain,p.g+(p.a-p.g)*gain,p.b+(p.a-p.b)*gain,p.a};
        });
    } else if (kind == "lensFlare") {
        const double brightness = pct("brightness");
        const double sun = side*0.045*(0.5+brightness);
        const Pixel c = tint(v.value("hue"),0.45);
        const int cRGB[3] = {int(c.r), int(c.g), int(c.b)};
        if (gpu::lensFlare(image, cx, cy, sun, brightness, cRGB)) return true;
        map(image,[&](Pixel p,int x,int y) {
            const double u = (x+0.5-cx)/sun, z = (y+0.5-cy)/sun;
            const double d2 = u*u+z*z;
            if (d2 > 144) return p;
            const double a = std::atan2(z,u);
            const double ray = std::pow(std::abs(std::cos(8*a)),16);
            const double energy = 1.4/(1+d2*d2)+0.65*brightness*ray/(1+0.2*d2);
            return screen(p,c*(brightness*1.15*energy));
        });
    } else if (kind == "emboss" || kind == "edgeDetect" || kind == "neonOutline") {
        const bool emboss = kind == "emboss", neon = kind == "neonOutline";
        const Pixel c = tint(v.value("hue"),0.9);
        const double k = neon ? 1+9*pct("edges") : 0.5+9*pct("strength");
        const int cRGB[3] = {int(c.r), int(c.g), int(c.b)};
        const QImage src = image;
        if (gpu::embossEdge(image, emboss ? 0 : neon ? 2 : 1, k, strength, cRGB)) {
            if (!neon) return true;
            const double glow = pct("glow");
            const QImage soft = blur(image, std::max(1., glow * side * 0.03));
            if (!gpu::bloomScreen(image, soft, glow * 2, 0)) {
                bloom(image, soft, glow * 2);
                map(image,[&](Pixel p,int x,int y) {
                    const Pixel original = read(row(src,y)[x])*0.22;
                    Pixel out = screen(original,p);
                    out.a = p.a;
                    return out;
                });
                return true;
            }
            if (gpu::neonFinal(image, src)) return true;
            map(image,[&](Pixel p,int x,int y) {
                const Pixel original = read(row(src,y)[x])*0.22;
                Pixel out = screen(original,p);
                out.a = p.a;
                return out;
            });
            return true;
        }
        map(image,[&](Pixel p,int x,int y) {
            const int l = std::max(0,x-1), r = std::min(w-1,x+1);
            const auto *prev = row(src,std::max(0,y-1)), *next = row(src,std::min(h-1,y+1));
            const auto *line = row(src,y);
            const Pixel gx = read(line[r])-read(line[l]);
            const Pixel gy = read(next[x])-read(prev[x]);
            if (emboss) {
                const Pixel delta = read(next[r])-read(prev[l])+(gx+gy)*0.5;
                Pixel result = p+delta*(3*strength);
                result.a = p.a;
                return result;
            }
            auto edge = [k](double a,double b) { return std::min(255.,std::sqrt(a*a+b*b)*k); };
            Pixel edges{edge(gx.r,gy.r),edge(gx.g,gy.g),edge(gx.b,gy.b),p.a};
            if (!neon) return edges;
            const double lum = (edges.r+edges.g+edges.b)/(3*255);
            Pixel light = c*(lum*2.2);
            light.a = p.a;
            return light;
        });
        if (neon) {
            const double glow = pct("glow");
            const QImage soft = blur(image, std::max(1., glow * side * 0.03));
            if (!gpu::bloomScreen(image, soft, glow * 2, 0))
                bloom(image, soft, glow * 2);
            map(image,[&](Pixel p,int x,int y) {
                const Pixel original = read(row(src,y)[x])*0.22;
                Pixel out = screen(original,p);
                out.a = p.a;
                return out;
            });
        }
    } else {
        return false;
    }
    return true;
}

} // namespace moga::fx

