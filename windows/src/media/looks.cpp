#include "looks.h"
#include <QFile>
#include <QFileInfo>
#include <QDateTime>
#include <QCache>
#include <QVector3D>
#include <cmath>
#include <algorithm>
#include <numbers>

namespace moga::looks {
using V = QVector3D;
const QStringList &names() {
    static const QStringList list{"Warm film","Golden hour","Film print","Teal and orange","Pastel",
        "Bleach bypass","Mono","Cool night","Portra","Cinematic","Anime","Day for night","Infrared",
        "Sepia","Moga duotone"};
    return list;
}

namespace {
float clamp(float x) { return std::clamp(x,0.f,1.f); }
V clip(V c) { return {clamp(c.x()),clamp(c.y()),clamp(c.z())}; }
float lum(V c) { return QVector3D::dotProduct(c,{.2126f,.7152f,.0722f}); }
float video(V c) { return QVector3D::dotProduct(c,{.299f,.587f,.114f}); }
V gray(float v) { return {v,v,v}; }
V sat(V c,float s) { return clip(c*s+gray(lum(c)*(1-s))); }
float smooth(float a,float b,float x) { float t=clamp((x-a)/(b-a)); return t*t*(3-2*t); }
V gammaRGB(V c,float g) {
    for (int i=0;i<3;++i) c[i]=std::pow(clamp(c[i]),g);
    return c;
}
V contrast(V c,float k) {
    for (int i=0;i<3;++i) c[i]=clamp(c[i]+k*2*(smooth(0,1,c[i])-c[i]));
    return c;
}
V split(V c,V lo,V hi) {
    const float l=lum(c);
    return clip(clip(c+lo*((1-l)*(1-l)))+hi*(l*l));
}
V hueBand(V c,float center,float width,float shift,float factor,float gain=1) {
    const QColor hsv=QColor::fromRgbF(c.x(),c.y(),c.z()).toHsv();
    const float h=hsv.hsvHueF()*360, s=hsv.hsvSaturationF();
    const float d=std::abs(std::remainder(h-center,360.f));
    if (d>=width || s<=0) return c;
    const float w=(.5f+.5f*std::cos(d/width*std::numbers::pi_v<float>))*clamp(s*2.5f);
    const auto q=QColor::fromHsvF(std::fmod(h+shift*w+360,360.f)/360,clamp(s*(1+(factor-1)*w)),
                                 clamp(hsv.valueF()*(1+(gain-1)*w)));
    return {q.redF(),q.greenF(),q.blueF()};
}

// Mirrors Model/ColorGrade.swift and DeathcoreLooks.swift. Evaluate once per LUT cell.
V recipe(int i,V c) {
    const auto l=lum(c), y=video(c);
    switch(i) {
    case 0: return sat(((c+V(.0632f,0,-.0632f))*1.096f-gray(.048f))*.97f+gray(.03f),.92f);
    case 1: return sat(contrast(split(c,{-.012f,0,.03f},{.085f,.04f,-.06f}),.08f),1.08f);
    case 2:
        c=gammaRGB(c+V(.126f,.0872f,.113f),.9273f);
        c=hueBand(c,28,22,4.3723f,1.1754f);
        c=hueBand(c,110,60,-6.7912f,.8993f);
        c=hueBand(c,210,45,-3.0058f,1.0943f);
        c=split(c,{-.2338f,-.1982f,-.2908f},{-.1016f,-.0275f,-.071f});
        c=sat(contrast(c,.1846f),.8248f);
        return hueBand(c,356,20,0,1.0324f,1.0304f)*.965f+gray(.035f);
    case 3: return sat((c+V(-.05f,.01f,.05f)*(1-l)+V(.06f,.01f,-.05f)*l)*1.144f-gray(.072f),1.1f);
    case 4: return sat(split(contrast(gammaRGB(c,.8f),-.36f)*.86f+gray(.14f),{.03f,0,.05f},{.01f,0,.012f}),.8f);
    case 5: return clip(contrast(sat(c,.42f),.42f)+V(-.01f,0,.008f));
    case 6: return gray(clamp(1.168f*l-.084f));
    case 7: return sat((c*std::exp2(-.25f)+V(-.0528f,0,.0528f))*1.072f-gray(.036f),.85f);
    case 8: {
        c=gammaRGB(c,.92f)*.88f+gray(.04f);
        const float v=video(c);
        c+=V(.04f,.015f,-.025f)*(smooth(.1f,.7f,v)*(1-smooth(.7f,1,v)));
        if (c.y()>std::max(c.x(),c.z())) c[1]=.85f*c.y()+.075f*(c.x()+c.z());
        return clip(c);
    }
    case 9: return clip((c+V(-.06f,.02f,.08f)*(1-smooth(.15f,.55f,y))
                       +V(.08f,.02f,-.06f)*smooth(.45f,.85f,y))*1.08f-gray(.04f));
    case 10:
        if (c.z()>c.x()*1.1f) c=clip(c*V(1,1.25f,1.15f));
        if (c.y()>std::max(c.x(),c.z())) c=clip(c*V(1.1f,1.3f,1));
        return gammaRGB(c*1.4f-gray(.4f*video(c)),.9f);
    case 11: return gammaRGB((gray(.125f)+V(.12f,.35f,.85f)*1.2f)*l,1.35f);
    case 12: return gray(smooth(.08f,.92f,y+.55f*clamp(c.y()+.5f*c.x()-1.5f*c.z())-.45f*clamp(c.z()-.5f*(c.x()+c.y()))));
    case 13: return clip({QVector3D::dotProduct(c,{.393f,.769f,.189f}),QVector3D::dotProduct(c,{.349f,.686f,.168f}),
                          QVector3D::dotProduct(c,{.272f,.534f,.131f})});
    case 14: return (V(42,16,80)+V(112,179,-52)*smooth(.05f,.95f,l))/255.f;
    default: return c;
    }
}

struct Cube {
    int n=0;
    std::vector<V> cells;
    V low{}, high{1,1,1};
    bool load(const QString &path) {
        QFile f(path);
        if (!path.endsWith(".cube",Qt::CaseInsensitive) || !QFileInfo(path).isFile()
            || f.size()>768*1024*1024 || !f.open(QIODevice::ReadOnly)) return false;
        while (!f.atEnd()) {
            const auto line=f.readLine(4096).split('#').first().simplified();
            if (line.isEmpty() || line.startsWith("TITLE")) continue;
            const auto parts=line.split(' ');
            if (parts.first()=="LUT_3D_SIZE") {
                if (n || parts.size()!=2) return false;
                n=parts.at(1).toInt();
                if (n<2 || n>256) return false;
                continue;
            }
            const bool min=parts.first()=="DOMAIN_MIN", max=parts.first()=="DOMAIN_MAX";
            const int offset=(min||max)?1:0;
            if (parts.size()!=3+offset) return false;
            V v;
            for (int k=0;k<3;++k) {
                bool ok=false;
                v[k]=parts.at(k+offset).toFloat(&ok);
                if (!ok || !std::isfinite(v[k])) return false;
            }
            if (min) low=v;
            else if (max) high=v;
            else {
                if (cells.size()>=size_t(n*n*n)) return false;
                cells.push_back(v);
            }
        }
        for (int k=0;k<3;++k) if (!(high[k]-low[k]>.000001f)) return false;
        return n>=2 && cells.size()==size_t(n*n*n);
    }
    V sample(V input) const {
        const V pos=clip((input-low)/(high-low))*float(n-1);
        const int x=std::min(n-2,int(pos.x())), y=std::min(n-2,int(pos.y())), z=std::min(n-2,int(pos.z()));
        const float fx=pos.x()-x,fy=pos.y()-y,fz=pos.z()-z;
        const V *base=&cells[(z*n+y)*n+x];
        auto plane=[&](const V *p){
            return (p[0]*(1-fx)+p[1]*fx)*(1-fy)+(p[n]*(1-fx)+p[n+1]*fx)*fy;
        };
        return plane(base)*(1-fz)+plane(base+n*n)*fz;
    }
};

const Cube *table(const QString &name) {
    thread_local QCache<QString,Cube> cache(210*1024);
    const auto idx=names().indexOf(name);
    QString key=name;
    if (idx<0) {
        if (!name.endsWith(".cube",Qt::CaseInsensitive)) return nullptr;
        const QFileInfo info(name);
        if (!info.isFile()) return nullptr;
        key+=':'+QString::number(info.lastModified().toMSecsSinceEpoch());
    }
    if (auto *found=cache.object(key)) return found->n ? found : nullptr;
    auto cube=std::make_unique<Cube>();
    if (idx>=0) {
        constexpr int dim=32;
        cube->n=dim;
        cube->cells.reserve(dim*dim*dim);
        for (int b=0;b<dim;++b)
            for (int g=0;g<dim;++g)
                for (int r=0;r<dim;++r)
                    cube->cells.push_back(recipe(int(idx),V(float(r),float(g),float(b))/float(dim-1)));
    } else if (!cube->load(name)) {
        cache.insert(key,new Cube);
        return nullptr;
    }
    const auto cost=int(cube->cells.size()*sizeof(V)/1024+1);
    cache.insert(key,cube.release(),cost);
    return cache.object(key);
}
}
bool available(const QString &name) { return name.isEmpty() || names().contains(name) || table(name); }
void apply(QImage &image,const QJsonObject &grade) {
    const auto name=grade.value("look").toString();
    const auto mix=float(std::clamp(grade.value("lookIntensity").toDouble(1),0.,1.));
    if (name.isEmpty() || !mix || grade.value("off").toBool()) return;
    const Cube *cube=table(name);
    if (!cube) return;
    image=image.convertToFormat(QImage::Format_ARGB32);
    for (int y=0;y<image.height();++y) {
        auto *row=reinterpret_cast<QRgb *>(image.scanLine(y));
        for (int x=0;x<image.width();++x) {
            const auto p=row[x];
            const V src=V(float(qRed(p)),float(qGreen(p)),float(qBlue(p)))/255.f;
            const auto out=clip(src*(1-mix)+cube->sample(src)*mix)*255.f;
            row[x]=qRgba(qRound(out.x()),qRound(out.y()),qRound(out.z()),qAlpha(p));
        }
    }
}
}
