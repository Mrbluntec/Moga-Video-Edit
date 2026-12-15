#include "transitions.h"
#include <QPainter>
#include <QStringList>
#include <algorithm>
#include <cmath>
#include <numbers>

namespace moga::transitions {
namespace {
constexpr double pi = std::numbers::pi;
enum Kind {
    linearWipe, blinds, flash, blur, slide, drop, colorPush, zoom, crossZoom, vertigo, whipPan,
    spin, pagePeel, curtain, kaleidoscope, heart, mosaic, star, roll, neon, shatter, waveCurtain,
    glitch, iris, burn, pixelDissolve, pinwheel, diamond, blindsH, checker, spiral, clockFace,
    stripes, bricks, aperture, box, zigzag, noise
};
const QStringList &names()
{
    static const QStringList result = QStringLiteral(
        "linearWipe blinds flash blur slide drop color_push zoom cross_zoom vertigo whip_pan "
        "spin page_peel curtain kaleidoscope heart mosaic star roll neon shatter wave_curtain "
        "glitch iris burn pixel_dissolve pinwheel diamond blinds_h checker spiral clock "
        "stripes bricks aperture box zigzag noise").split(QLatin1Char(' '));
    return result;
}

double frac(double x) { return x - std::floor(x); }
double hashCell(double x, double y) { return frac(std::sin(x * 127.1 + y * 311.7) * 43758.5453); }
double smooth(double x)
{
    x = std::clamp(x, 0., 1.);
    return x * x * (3 - 2 * x);
}

// Input and output are premultiplied, including the tinted edge of partially transparent clips.
QRgb shade(QRgb px, double alpha, double r = 0, double g = 0, double b = 0)
{
    const int a = qAlpha(px);
    auto channel = [&](int value, double lift) { return int(std::min(double(a), value + a * lift) * alpha + .5); };
    return qRgba(channel(qRed(px), r), channel(qGreen(px), g), channel(qBlue(px), b), int(a * alpha + .5));
}

struct Reveal {
    Kind kind;
    double t, p, pulse, pitch;
    QRgb sample(QRgb px, double u, double v) const
    {
        const double x = u - .5, y = v - .5;
        const auto angle = [&] { return (std::atan2(y, x) + pi) / (2 * pi); };
        auto edge = [&](double d, double feather, double glow, double r = 1, double g = 1, double b = 1) {
            const double a = feather ? smooth(.5 - d / (2 * feather)) : double(d <= 0);
            const double light = smooth(1 - std::abs(d) / glow) * pulse * .35;
            return shade(px, a, r * light, g * light, b * light);
        };
        double f;
        switch (kind) {
        case linearWipe: return shade(px, std::clamp((p * 1.15 - (.634*u + .366*v)) / .15, 0., 1.));
        case blinds: return shade(px, std::clamp((p * 1.2 - 2 * std::abs(frac(x * pitch + .5) - .5)) / .2, 0., 1.));
        case iris: return edge(std::hypot(x, y) - .85*p, .02, .04);
        case colorPush: {
            const double l = (.2126*qRed(px) + .7152*qGreen(px) + .0722*qBlue(px)) * 1.2 * pulse;
            const auto vivid = [&](int c) { return std::clamp(int(c * (1 + 1.2*pulse) - l), 0, qAlpha(px)); };
            px = qRgba(vivid(qRed(px)), vivid(qGreen(px)), vivid(qBlue(px)), qAlpha(px));
            return edge(u-p, .02, .04);
        }
        case star: {
            const double a = (frac(angle()*5) - .5) * 2*pi/5;
            return edge(std::hypot(x,y) - .75*p*std::cos(pi/5)/std::cos(a), .02, .04, 1, .9, .2);
        }
        case heart: {
            const double r = std::max(.0001, .75*p), hx = x/r, hy = (v-.45)/r;
            const double s = hx*hx + hy*hy - 1;
            return edge(s*s*s - hx*hx*hy*hy*hy, .04, .12, 1, .4, .7);
        }
        case curtain: return edge(std::abs(x) - .5*p, 0, .015);
        case waveCurtain: return edge(u - p - std::sin(v*8*pi)*.04*pulse, .02, .03, .5, .8, 1);
        case pinwheel: return frac(angle()*8) <= p ? px : 0;
        case pixelDissolve: return shade(px, smooth(.5 + (p - hashCell(std::floor(u*90), std::floor(v*90)))/.1));
        case roll: return edge(1-p-u, 0, .02);
        case pagePeel: return u+v >= 2-2.8*p ? px : 0;
        case shatter: return shade(px, smooth(((p-.4*hashCell(std::floor(u*12),std::floor(v*12)))/.6-.3)/.2));
        case burn: {
            const double d = (.2126*qRed(px)+.7152*qGreen(px)+.0722*qBlue(px))/std::max(1,qAlpha(px)) + 1.1*p - 1.05;
            const double fire = smooth(1-std::abs(d)/.08)*pulse;
            return shade(px, smooth(.5+d/.1), fire, .45*fire, .1*fire);
        }
        case diamond: f = std::abs(x)+std::abs(y); break;
        case blindsH: f = frac(v*10); break;
        case checker: f = .5*((int(u*10)+int(v*10))%2 + frac(u*10)); break;
        case spiral: f = frac(angle()+std::hypot(x,y)*2); break;
        case clockFace: f = angle(); break;
        case stripes: f = frac((u+v)*8); break;
        case bricks: f = hashCell(std::floor(u*14+.5*(int(v*12)%2)), std::floor(v*12)); break;
        case aperture: f = std::abs(y)*2; break;
        case box: f = std::hypot(.5-std::abs(x),.5-std::abs(y))*std::numbers::sqrt2; break;
        case zigzag: f = (int(v*12)+(int(v*12)%2 ? 1-u : u))/12; break;
        case noise: f = .65*u + .35*hashCell(std::floor(u*80), std::floor(v*80)); break;
        default: return px;
        }
        return shade(px, smooth(.5 + (t-f)/.05));
    }
};
} // namespace

bool supports(const QString &kind) { return names().contains(kind); }

void apply(QImage &layer, const QString &name, double t)
{
    const int index = int(names().indexOf(name));
    if (index < 0 || layer.isNull() || t >= 1)
        return;
    if (t <= 0) {
        layer.fill(Qt::transparent);
        return;
    }
    const Kind kind = Kind(index);
    const int w = layer.width(), h = layer.height();
    const double p = smooth(t), pulse = std::sin(pi*t);
    QImage src;
    if (kind == slide || kind == drop || kind == spin || kind == zoom || kind == crossZoom || kind == vertigo) {
        src = QImage(layer.size(), layer.format());
        src.fill(Qt::transparent);
        QPainter painter(&src);
        painter.setRenderHint(QPainter::SmoothPixmapTransform);
        painter.translate(w*.5, h*.5);
        if (kind == slide || kind == drop)
            painter.translate(kind == slide ? (1-p)*w : 0, kind == drop ? (1-p)*h : 0);
        else if (kind == spin) {
            painter.rotate(360*p);
            painter.setOpacity(smooth(p*2));
        } else {
            const double scale = 1 + (1-p)*(kind == zoom ? .5 : kind == crossZoom ? .4 : -.4);
            painter.scale(scale, scale);
            painter.setOpacity(p);
        }
        painter.drawImage(QPointF(-w*.5,-h*.5),layer);
        painter.end();
        layer.swap(src);
        if (kind != slide)
            return;
    }
    if (kind == mosaic || kind == blur || kind == slide) {
        const double scale = kind == mosaic ? std::min(1.,(2+54*pulse)/w) :
            1/(1+pulse*(kind == slide ? 2.5 : w*.022));
        const QSize small(std::max(1,qRound(w*scale)), std::max(1,qRound(h*scale)));
        layer = layer.scaled(small, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                    .scaled(layer.size(), Qt::IgnoreAspectRatio, kind == mosaic ? Qt::FastTransformation : Qt::SmoothTransformation);
        if (kind == slide)
            return;
    }
    if (kind == glitch || kind == whipPan || kind == kaleidoscope)
        src = layer;
    const Reveal mask{kind,t,p,pulse,w/std::max(4.,.12*std::min(w,h))};
    const double seg = 2*pi/(6+std::floor(6*pulse));
    const double q = t < .5 ? 4*t*t*t : 1-4*(1-t)*(1-t)*(1-t);
    const int split = qRound(w*pulse*(kind == glitch ? .01 : .012));
    for (int y=0; y<h; ++y) {
        QRgb *row = reinterpret_cast<QRgb *>(layer.scanLine(y));
        const double v = 1-(y+.5)/h;
        const int shift = kind == glitch ? qRound((hashCell(std::floor(v*16),std::floor(t*144))-.5)*.24*w*pulse) : qRound((1-q)*w);
        if (kind == glitch || kind == whipPan) {
            const auto *in = reinterpret_cast<const QRgb *>(src.constScanLine(y));
            auto at = [&](int x) -> QRgb { return x>=0 && x<w ? in[x] : 0; };
            for (int x=0; x<w; ++x) {
                const QRgb r=at(x-shift-split), g=at(x-shift), b=at(x-shift+split);
                row[x] = shade(qRgba(qRed(r),qGreen(g),qBlue(b),std::max({qAlpha(r),qAlpha(g),qAlpha(b)})),kind == glitch ? p : 1.);
            }
            continue;
        }
        for (int x=0; x<w; ++x) {
            const double u = (x+.5)/w;
            QRgb &px = row[x];
            if (kind == kaleidoscope) {
                const double r = std::hypot(u-.5,v-.5);
                const double a = std::abs(frac(std::atan2(v-.5,u-.5)/seg+.5)-.5)*seg;
                const int sx = int(w*(p*u+(1-p)*frac(.5+r*std::cos(a))));
                const int sy = int(h*(1-p*v-(1-p)*frac(.5+r*std::sin(a))));
                px = shade(src.pixel(std::clamp(sx,0,w-1),std::clamp(sy,0,h-1)),p);
            } else if (kind == flash)
                px = shade(px,t,.85*pulse,.85*pulse,.9*pulse);
            else if (kind == neon) {
                const double glow = 1.2*pulse*pulse;
                px = shade(px,t,(.48+.2*std::sin(t*2*pi))*glow,.1*glow,(.95+.05*std::cos(t*2*pi))*glow);
            } else if (kind == mosaic || kind == blur)
                px = shade(px,p);
            else
                px = mask.sample(px,u,v);
        }
    }
}
} // namespace moga::transitions
