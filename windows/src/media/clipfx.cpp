#include "clipfx.h"
#include <algorithm>
#include <array>
#include <cmath>

namespace moga::clipfx {
namespace {
struct Shift { double hue, sat, light; int center; };
double smooth(double x) {
    x = std::clamp(x,0.,1.);
    return x*x*(3-2*x);
}
double change(double value, double delta) {
    return std::clamp(value + (delta < 0 ? value : 1-value)*delta,0.,1.);
}
}

void adjustPixels(QImage &image,const QJsonObject &raw)
{
    const auto levels = raw.value("levels").toObject();
    const auto screen = raw.value("greenScreen").toObject();
    const bool key = screen.value("on").toBool();
    const bool blue = screen.value("blue").toBool();
    const double low = .32*(1-std::clamp(screen.value("threshold").toDouble(40),0.,100.)/100)+.02;
    const double width = .01+std::clamp(screen.value("feather").toDouble(10),0.,100.)*.003;
    const auto ranges = raw.value("hueSaturation").toObject().value("shifts").toObject();
    std::array<Shift,7> shifts{};
    int count = 0;
    if (enabled(raw,"hueSaturation")) {
        int center = -60;
        for (const auto *name : {"master","reds","yellows","greens","cyans","blues","magentas"}) {
            const auto obj = ranges.value(name).toObject();
            Shift s{obj.value("hue").toDouble(),obj.value("saturation").toDouble()/100,
                    obj.value("lightness").toDouble()/100,center};
            if (s.hue || s.sat || s.light) shifts[count++] = s;
            center += 60;
        }
    }
    const bool level = levels.value("on").toBool();
    if ((!level && !key && !count) || image.isNull()) return;
    const double black = std::clamp(levels.value("black").toDouble(),0.,254.);
    const double span = std::clamp(levels.value("white").toDouble(255),black+1,255.)-black;
    const double power = 1/std::clamp(levels.value("midtones").toDouble(1),.01,9.99);
    std::array<int,256> lut{};
    for (int i=0;i<256;++i)
        lut[i] = level ? qRound(255*std::pow(std::clamp((i-black)/span,0.,1.),power)) : i;

    image = image.convertToFormat(QImage::Format_ARGB32);
    for (int y=0;y<image.height();++y) {
        auto *line = reinterpret_cast<QRgb *>(image.scanLine(y));
        for (int x=0;x<image.width();++x) {
            QRgb p = line[x];
            int alpha = qAlpha(p);
            if (!alpha) continue;
            if (count) {
                const auto hsl = QColor::fromRgb(p).toHsl();
                const double h = std::max(0.,double(hsl.hslHueF())*360);
                double dh=0,ds=0,dl=0;
                for (int i=0;i<count;++i) {
                    const auto &s = shifts[i];
                    const auto d = std::abs(h-s.center);
                    const double weight = s.center < 0 ? 1 : std::clamp((45-std::min(d,360-d))/30,0.,1.);
                    dh += s.hue*weight;
                    ds += s.sat*weight;
                    dl += s.light*weight;
                }
                const double hue = (h+dh)/360;
                p = QColor::fromHslF(float(hue-std::floor(hue)),float(change(hsl.hslSaturationF(),ds)),
                                     float(change(hsl.lightnessF(),dl))).rgb();
            }
            int r=lut[qRed(p)],g=lut[qGreen(p)],b=lut[qBlue(p)];
            if (key) {
                int &screenChannel = blue ? b : g;
                const int amount = screenChannel-std::max(r,blue ? g : b);
                alpha = qRound(alpha*(1-smooth((amount/255.-low)/width)));
                if (amount>0) screenChannel -= qRound(amount*smooth(amount/255./(low+width)));
            }
            line[x]=qRgba(r,g,b,alpha);
        }
    }
}
}
