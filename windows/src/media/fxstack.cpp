#include "fxstack.h"
#include "fxcatalog.h"
#include "fxkernels.h"
#include "timeline.h"
#include <QPainter>
#include <cmath>

namespace moga::fx {
namespace {
void stylize(QImage &image,const Clip &clip,double u,double time)
{
    const auto obj=clip.raw.value("stylize").toObject();
    if (obj.isEmpty() || !obj.value("on").toBool(true)) return;
    const auto value=[&](const QString &name){
        return std::clamp(timeline::animValue(clip,"stylize."+name,u).value_or(obj.value(name).toDouble()),0.,100.);
    };
    const auto mirror=obj.value("mirror").toString();
    const double pixel=value("pixelate"), glitch=value("glitch"), split=value("aberration");
    const double vignette=value("vignette")*.01, grain=value("grain")*.0016;
    const int w=image.width(),h=image.height();
    if (mirror=="left" || mirror=="top") {
        QPainter p(&image);
        p.setCompositionMode(QPainter::CompositionMode_Source);
        p.setClipRect(mirror=="left" ? QRect(w/2,0,w-w/2,h) : QRect(0,h/2,w,h-h/2));
        p.drawImage(0,0,image.copy().mirrored(mirror=="left",mirror=="top"));
    }
    if (pixel>0) color(image,"mosaic",{{"size",pixel}},time);
    if (glitch>0) warp(image,"glitchVHS",{{"split",glitch},{"lines",glitch}},time);
    if (split>0) warp(image,"chromaticAberration",{{"amount",split},{"angle",0}},time);
    if (!vignette && !grain) return;
    quint32 seed=quint32(qint64(time*30))+17;
    for (int y=0;y<h;++y) {
        auto *line=reinterpret_cast<QRgb *>(image.scanLine(y));
        const double dy=(y+.5)*2/h-1;
        for (int x=0;x<w;++x) {
            const int a=qAlpha(line[x]);
            if (!a) continue;
            seed=1664525u*seed+1013904223u;
            const double noise=(double(seed>>16)/65535.-.5)*grain*a;
            const double dx=(x+.5)*2/w-1;
            const double k=1-vignette*std::clamp((dx*dx+dy*dy-.18)*.62,0.,1.);
            auto channel=[&](int v){return std::clamp(qRound(k*(v+noise)),0,a);};
            line[x]=qRgba(channel(qRed(line[x])),channel(qGreen(line[x])),channel(qBlue(line[x])),a);
        }
    }
}
}
void render(QImage &image,const Clip &clip,double u,double time)
{
    stylize(image,clip,u,time);
    for (const auto &item:clip.raw.value("fx").toArray()) {
        const auto obj=item.toObject();
        if (!obj.value("on").toBool(true)) continue;
        const auto kind=obj.value("kind").toString();
        const auto *def=find(kind);
        if (!def) continue;
        const auto stored=obj.value("values").toObject();
        const auto prefix="fx."+obj.value("id").toString().toUpper()+".";
        Values values;
        for (const auto &p:def->params) {
            const auto animated=timeline::animValue(clip,prefix+p.key,u);
            values.insert(p.key,std::clamp(animated.value_or(stored.value(p.key).toDouble(p.initial)),p.low,p.high));
        }
        const double amount=timeline::animValue(clip,prefix+"amount",u).value_or(stored.value("amount").toDouble(100));
        if (amount<=0) continue;
        QImage base;
        if (amount<99.5) base=image;
        if (!color(image,kind,values,time) && !warp(image,kind,values,time))
            light(image,kind,values,time);
        if (base.isNull()) continue;
        // Crossfade premultiplied channels including alpha.
        const int mix=qRound(amount*2.55);
        for (int y=0;y<image.height();++y) {
            auto *dst=image.scanLine(y);
            const auto *src=base.constScanLine(y);
            for (int x=0;x<image.width()*4;++x)
                dst[x]=uchar((src[x]*(255-mix)+dst[x]*mix+127)/255);
        }
    }
}
}
