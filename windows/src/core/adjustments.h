#pragma once
#include <QJsonObject>
#include <QHash>
#include <QStringList>
#include <algorithm>
#include <cmath>

namespace moga::adjust {
struct Field { double initial, low, high; bool toggle = false; };
using Group = QHash<QString, Field>;

// These defaults include all non-optional Swift Codable fields.
inline const QHash<QString, Group> &schema()
{
    static const auto groups = [] {
        const Field flag{1,0,1,true}, off{0,0,1,true}, percent{0,-100,100};
        Group grade{{"off",off},{"lookIntensity",{1,0,1}},{"exposure",{0,-2,2}},
                    {"contrast",{0,-50,50}},{"saturation",percent},{"temperature",{0,-50,50}},{"tint",{0,-50,50}}};
        for (const QString &wheel : {"shadows","midtones","highlights"}) {
            grade.insert(wheel + "Level",percent);
            for (const QString &axis : {"x","y"}) grade.insert(wheel+"."+axis, {0,-1,1});
        }
        Group hue{{"on",flag}};
        for (const QString &range : {"master","reds","yellows","greens","cyans","blues","magentas"}) {
            const auto prefix = "shifts." + range + ".";
            hue.insert(prefix+"hue",{0,-180,180});
            hue.insert(prefix+"saturation",percent);
            hue.insert(prefix+"lightness",percent);
        }
        return QHash<QString,Group>{
            {"stylize",{{"on",flag},{"vignette",{0,0,100}},{"grain",{0,0,100}},
                        {"aberration",{0,0,100}},{"pixelate",{0,0,100}},{"glitch",{0,0,100}},{"mirror",{0,0,2}}}},
            {"grade",grade},{"hueSaturation",hue},
            {"levels",{{"on",flag},{"black",{0,0,254}},{"white",{255,1,255}},{"midtones",{1,.01,9.99}}}},
            {"greenScreen",{{"on",flag},{"blue",off},{"threshold",{40,0,100}},{"feather",{10,0,100}}}},
            {"mask",{{"on",flag},{"x",{.5,-1,2}},{"y",{.5,-1,2}},{"width",{.6,.001,4}},{"height",{.6,.001,4}},
                     {"rotation",{0,-720,720}},{"feather",{0,0,300}},{"corners",{0,0,100}},{"keepOutside",off},{"shadow",{0,0,100}}}},
            {"dropShadow",{{"on",flag},{"opacity",{.6,0,1}},{"blur",{14,0,300}},{"distance",{5,-500,500}},
                           {"color.r",{0,0,1}},{"color.g",{0,0,1}},{"color.b",{0,0,1}},{"color.a",{1,0,1}}}}
        };
    }();
    return groups;
}

inline const QHash<QString,QString> &tracks()
{
    static const QHash<QString,QString> keys{{"exposure","exposure"},{"contrast","contrast"},
        {"saturation","saturation"},{"color.temp","temperature"},{"color.tint","tint"}};
    return keys;
}
inline double scale(const QString &track)
{
    return track == "contrast" ? 50 : track == "saturation" ? 100 : 1;
}

inline void put(QJsonObject &obj, const QString &key, QJsonValue value, bool onlyMissing = false)
{
    const auto dot = key.indexOf('.');
    if (dot < 0) {
        if (!onlyMissing || !obj.contains(key)) obj.insert(key,value);
        return;
    }
    const auto name = key.left(dot);
    auto child = obj.value(name).toObject();
    put(child,key.mid(dot+1),value,onlyMissing);
    obj.insert(name,child);
}

inline bool set(QJsonObject &raw, const QString &path, double number)
{
    const auto group = path.section('.',0,0), key = path.section('.',1);
    const auto fields = schema().value(group);
    if (fields.isEmpty() || !std::isfinite(number)) return false;
    if (key == "reset") return raw.take(group).isObject();
    if (!fields.contains(key)) return false;
    const auto field = fields.value(key);
    auto obj = raw.value(group).toObject();
    for (auto it = fields.begin(); it != fields.end(); ++it) {
        const auto &f = it.value();
        put(obj,it.key(),f.toggle ? QJsonValue(bool(f.initial)) : QJsonValue(f.initial),true);
    }
    if (group == "levels") {
        if (key == "black") number = std::min(number,obj.value("white").toDouble()-1);
        if (key == "white") number = std::max(number,obj.value("black").toDouble()+1);
    }
    if (group == "grade") obj.insert("off",false);
    else obj.insert("on",true);
    put(obj,key,field.toggle ? QJsonValue(number != 0) : QJsonValue(std::clamp(number,field.low,field.high)));
    if (group=="stylize") {
        if (key=="mirror") obj.insert("mirror",QStringList{"none","left","top"}.at(int(std::clamp(number,0.,2.))));
        else if (!obj.value("mirror").isString()) obj.insert("mirror","none");
    }
    if (raw.value(group) == obj) return false;
    raw.insert(group,obj);
    return true;
}
}
