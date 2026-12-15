#include "fxkernels.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <numbers>
#include <vector>

namespace moga::fx {
namespace {
constexpr double pi = std::numbers::pi;
double fract(double x) { return x - std::floor(x); }
double ease(double t) { return t*t*(3-2*t); }

// Two independent lanes per multiply. Interpolate all four premultiplied channels
// with the same weights, so edges against transparency stay free of dark halos.
QRgb mixPixel(QRgb a, QRgb b, unsigned t)
{
    constexpr unsigned mask = 0x00ff00ffu;
    const auto mix = [=](unsigned x, unsigned y) {
        return ((((x & mask)*(256-t) + (y & mask)*t + 0x00800080u) >> 8) & mask);
    };
    return mix(a,b) | (mix(a>>8,b>>8)<<8);
}

struct Sampler {
    const QRgb *bits;
    qsizetype stride;
    int w, h;

    explicit Sampler(const QImage &source)
        : bits(reinterpret_cast<const QRgb *>(source.constBits())), stride(source.bytesPerLine()/4),
          w(source.width()), h(source.height()) {}

    QRgb operator()(double x, double y) const
    {
        x = std::clamp(x,0.,w-1.);
        y = std::clamp(y,0.,h-1.);
        const int i=int(x), j=int(y);
        const unsigned fx=unsigned((x-i)*256+.5), fy=unsigned((y-j)*256+.5);
        const QRgb *p = bits + j*stride + i;
        QRgb top = fx ? mixPixel(p[0],p[1],fx) : p[0];
        if (!fy)
            return top;
        p += stride;
        return mixPixel(top, fx ? mixPixel(p[0],p[1],fx) : p[0],fy);
    }
};

QRgb rgba(double r, double g, double b, int a)
{
    const auto limit = [a](double c) { return std::clamp(int(c+.5),0,a); };
    return qRgba(limit(r),limit(g),limit(b),a);
}

// Local integer hash avoids shared RNG state. Scrubbing and export sample the same field.
double randomValue(int x, int y, unsigned seed)
{
    unsigned z = unsigned(x)*0x9e3779b9u + unsigned(y)*0x85ebca6bu + seed;
    z ^= z>>16;
    z *= 0x7feb352du;
    z ^= z>>15;
    z *= 0x846ca68bu;
    z ^= z>>16;
    return double(z>>8)*(1./16777216.)-.5;
}

double noise(double x,double y,unsigned seed)
{
    const int i=int(std::floor(x)), j=int(std::floor(y));
    const double a=ease(x-i), b=ease(y-j);
    auto row = [&](int iy) {
        return randomValue(i,iy,seed)*(1-a)+randomValue(i+1,iy,seed)*a;
    };
    return row(j)*(1-b)+row(j+1)*b;
}

// The original Echo Trails is a spatial stack, not a history of decoded frames.
void echoTrails(QImage &image, const Values &v)
{
    const double start=v.value("start")*.01, decay=v.value("decay")*.01;
    const int count=std::clamp(qRound(v.value("echoes")),1,8), mode=qRound(v.value("mode"));
    const double step=image.width()*.0006*v.value("offset");
    std::array<double,9> weights{};
    weights[0]=start;
    for (int i=1;i<=count;++i)
        weights[i]=weights[i-1]*decay;
    // Right to left makes earlier source pixels available without a second frame.
    for (int y=0;y<image.height();++y) {
        auto *row=reinterpret_cast<QRgb *>(image.scanLine(y));
        for (int x=image.width()-1;x>=0;--x) {
            const QRgb src=row[x];
            int a=qAlpha(src);
            double r=qRed(src)*start, g=qGreen(src)*start, b=qBlue(src)*start;
            for (int i=1;i<=count && x>=i*step && weights[i]>0;++i) {
                const double pos=x-i*step;
                const int left=int(pos);
                const QRgb p=mixPixel(row[left],row[std::min(x,left+1)],unsigned(256*(pos-left)));
                const double weight=weights[i];
                const auto combine=[&](double c,double d) {
                    switch (mode) {
                    case 1: return std::max(c,d*weight);
                    case 2: return std::min(c,d*weight);
                    case 3: return c*d*weight/255.;
                    default: return c+d*weight;
                    }
                };
                r=combine(r,qRed(p));
                g=combine(g,qGreen(p));
                b=combine(b,qBlue(p));
                a=std::max(a,qRound(qAlpha(p)*std::min(1.,weight)));
            }
            row[x]=rgba(r,g,b,a);
        }
    }
}

void film(QImage &image,const Values &v,double time)
{
    const int frame=int(std::floor(time*18));
    const double exposure=1+randomValue(frame,1,42)*v.value("flicker")*.005;
    const double grain=v.value("grain")*.0025, sepia=v.value("sepia")*.01;
    const double vignette=v.value("vignette")*.01;
    const int w=image.width(), h=image.height();
    for (int y=0;y<h;++y) {
        auto *row=reinterpret_cast<QRgb *>(image.scanLine(y));
        const double dy=(2.*y+1)/h-1;
        for (int x=0;x<w;++x) {
            const QRgb p=row[x];
            const int a=qAlpha(p);
            if (!a)
                continue;
            const double dx=(2.*x+1)/w-1;
            const double level=exposure*(1-vignette*ease(.5*(dx*dx+dy*dy)));
            const double additive=grain*randomValue(x,y,unsigned(frame))*a;
            const double r=qRed(p),g=qGreen(p),b=qBlue(p);
            const auto tint=[&](double c,double tone) {
                return (c+sepia*(std::min(double(a),tone)-c))*level+additive;
            };
            row[x]=rgba(tint(r,.393*r+.769*g+.189*b),tint(g,.349*r+.686*g+.168*b),
                        tint(b,.272*r+.534*g+.131*b),a);
        }
    }
}
} // namespace

bool warp(QImage &image,const QString &kind,const Values &v,double time)
{
    enum Effect { Bulge,Twirl,Wave,Heat,Kaleido,Tile,Turbulence,Optics,Sphere,Mirror,
                  Aberration,Split,Rough,VHS,Echo,CRT,Film,Cloud };
    static const QHash<QString,Effect> effects{
        {"bulge",Bulge},{"twirl",Twirl},{"waveWarp",Wave},{"heatHaze",Heat},
        {"kaleidoscope",Kaleido},{"motionTile",Tile},{"turbulentDisplace",Turbulence},
        {"opticsComp",Optics},{"spherize",Sphere},{"mirror",Mirror},
        {"chromaticAberration",Aberration},{"rgbSplit",Split},{"roughen",Rough},
        {"glitchVHS",VHS},{"echo",Echo},{"crtTV",CRT},{"oldFilm",Film},{"fractalNoise",Cloud}};
    const auto it=effects.constFind(kind);
    if (it==effects.cend())
        return false;
    if (image.isNull())
        return true;
    const Effect fx=it.value();
    // Keep procedural coordinates bounded for untrusted timeline metadata.
    time=std::isfinite(time) ? std::fmod(time,1000000.) : 0.;
    if (fx==Echo) {
        echoTrails(image,v);
        return true;
    }
    if (fx==Film) {
        film(image,v,time);
        return true;
    }
    const int w=image.width(), h=image.height();
    const double side=std::min(w,h), diag=std::hypot(w,h);
    const double cx=(fx==Sphere || fx==Mirror ? v.value("centerX")*.01 : .5)*w-.5;
    const double cy=(fx==Sphere ? v.value("centerY")*.01 : .5)*h-.5;
    const double angle=v.value("angle")*pi/180., cosine=std::cos(angle), sine=std::sin(angle);
    const double strength=v.value("strength")*.01, amount=v.value("amount")*.01;
    const double split=v.value("split")*.01, speed=v.value("speed");
    const double blend=v.value("blend")*.01, contrast=v.value("contrast")*.01;
    const double tiles=std::round(v.value("tiles")), scroll=time*v.value("scroll")*.01;
    if ((fx==Tile && tiles<=1) || (fx==Cloud && blend<=.005) ||
        (fx==Optics && std::abs(v.value("fov"))<=1) || (fx==Turbulence && amount*side*.5<=.2) ||
        (fx==Aberration && amount*side*.025<=.1) || (fx==Twirl && angle==0) ||
        ((fx==Bulge || fx==Sphere || fx==Heat || fx==Rough || fx==Wave) && strength==0))
        return true;

    const double radius=fx==Optics ? .58*diag : fx==CRT ? .55*diag :
        fx==Sphere ? std::max(10.,v.value("radius")*.0065*side) :
        std::max(1.,v.value("radius")*side*(fx==Twirl ? .009 : .008));
    const double bump=fx==Optics ? v.value("fov")*.0065 : fx==CRT ? -v.value("curve")*.0035 : strength;
    const double segment=2*pi/std::max(2.,std::round(v.value("count")));
    const double wavelength=std::max(12.,v.value("length")*.006*w);
    const double waveX=std::cos(.22*pi)*2*pi/wavelength, waveY=std::sin(.22*pi)*2*pi/wavelength;
    const double shift=fx==Aberration ? -amount*side*.025 : fx==CRT ? -v.value("fringe")*.0001*side :
                       fx==VHS ? split*w*.012 : split*w*.02;
    const double shiftX=cosine*shift, shiftY=-sine*shift;
    const double scan=fx==VHS ? v.value("lines")*.0025 : v.value("scan")*.003;
    const double pitch=std::max(1.,side*(fx==VHS ? .004 : .0022));
    const double cell=fx==Rough ? 1+v.value("grain")*.04 :
                      std::max(2.,v.value("scale")*.0004*side)*2;
    const double cells=std::max(2.,std::floor(w/std::max(4.,v.value("size")*.005*side)));
    const double drift=time*speed;
    std::vector<double> bands;
    if (fx==VHS) {
        bands.resize(h);
        const auto rnd=[&](int i) {
            return fract(std::sin(i*12.9898+std::floor(time*12)*78.233)*43758.5453);
        };
        for (int i=0;i<3+int(split*7);++i) {
            if (rnd(3*i+3)>=.3+.7*split)
                continue;
            const int height=std::max(1,qRound(h*(.015+rnd(3*i+1)*.07)));
            const int begin=qRound((1-rnd(3*i+2))*(h-height));
            std::fill_n(bands.begin()+begin,height,(rnd(7*i+5)-.5)*.24*w*split);
        }
    }

    QImage result(image.size(),QImage::Format_ARGB32_Premultiplied);
    if (result.isNull())
        return false;
    const Sampler source(image);
    for (int y=0;y<h;++y) {
        const auto *in=reinterpret_cast<const QRgb *>(image.constScanLine(y));
        auto *out=reinterpret_cast<QRgb *>(result.scanLine(y));
        const double dy=y-cy;
        const double stripes=fx==VHS || fx==CRT ? 1-scan*(1-std::cos(pi*(h-y-.5)/pitch)) : 1;
        const double wavePhase=(h-y-.5)*waveY-.03*pi*drift;
        const double ty=fract((y+.5)*tiles/h)*h-.5;
        for (int x=0;x<w;++x) {
            const double dx=x-cx;
            double sx=x, sy=y;
            switch (fx) {
            case Bulge: case Optics: case Sphere: case Twirl: case CRT: {
                const double r2=dx*dx+dy*dy;
                if (r2>=radius*radius && fx!=CRT) {
                    out[x]=in[x];
                    continue;
                }
                const double f=std::max(0.,1-std::sqrt(r2)/radius);
                if (fx==Twirl) {
                    const double a=angle*f*f;
                    const double c=std::cos(a),s=std::sin(a);
                    sx=cx+c*dx-s*dy;
                    sy=cy+s*dx+c*dy;
                } else {
                    const double scale=1-bump*f*f;
                    sx=cx+dx*scale;
                    sy=cy+dy*scale;
                }
                break;
            }
            case Mirror: {
                const double projection=2*std::max(0.,cosine*dx-sine*dy);
                sx-=projection*cosine;
                sy+=projection*sine;
                break;
            }
            case Kaleido: {
                const double a=std::abs(std::remainder(std::atan2(dy,dx)+angle,segment))-angle;
                const double r=std::sqrt(dx*dx+dy*dy);
                sx=cx+std::cos(a)*r;
                sy=cy+std::sin(a)*r;
                break;
            }
            case Tile:
                sx=fract((x+.5)*tiles/w-scroll)*w-.5;
                sy=ty;
                break;
            case Wave: {
                // First harmonic of the blurred stripe generator (sigma = .18 wavelengths).
                const double d=.151*strength*side*std::sin((x+.5)*waveX+wavePhase);
                sx+=d;
                sy-=d;
                break;
            }
            case Turbulence: {
                const double d=noise(x*cells/w-drift*1.4,y*cells/h+drift*.84,23)*amount*side*.5;
                sx+=d;
                sy-=d;
                break;
            }
            case Heat: case Rough: {
                const double u=x/cell, z=(y+(fx==Heat ? drift*6 : 0))/cell;
                const double distance=strength*side*(fx==Heat ? .16 : .25);
                sx+=distance*noise(u,z,112);
                sy+=distance*noise(u,z,876);
                break;
            }
            case Cloud: {
                const double a=noise((x-drift*1.2)/cell,(y+drift*.6)/cell,79);
                const double b=noise((x+drift*.72)/(cell*2.5),(y+drift*1.08)/(cell*2.5),313);
                const QRgb px=in[x];
                const int alpha=qAlpha(px);
                const double fog=alpha*blend*std::clamp(.5+contrast*(b+a*(1-2*std::abs(b))),0.,1.);
                out[x]=rgba(fog+(1-blend)*qRed(px),fog+(1-blend)*qGreen(px),fog+(1-blend)*qBlue(px),alpha);
                continue;
            }
            case VHS:
                if (x-bands[y]>=0 && x-bands[y]<w)
                    sx-=bands[y];
                break;
            default: break;
            }
            const QRgb center=source(sx,sy);
            if (fx==VHS || fx==Aberration || fx==Split || fx==CRT) {
                const QRgb red=source(sx+shiftX,sy+shiftY), blue=source(sx-shiftX,sy-shiftY);
                const double scale=fx==CRT ? stripes*(1-1.4*(dx*dx+dy*dy)/(diag*diag)) : stripes;
                // Keep the matte attached to the green channel, even across channel offsets.
                out[x]=rgba(qRed(red)*scale,qGreen(center)*scale,qBlue(blue)*scale,qAlpha(center));
            } else
                out[x]=center;
        }
    }
    image.swap(result);
    return true;
}
} // namespace moga::fx
