// Portions derived from Deathcore Studio (AGPL-3.0).
#include "lottieimport.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointF>
#include <QSet>
#include <QUuid>

#include <algorithm>
#include <functional>
#include <cmath>

namespace moga {

namespace {

struct Key {
    double frame = 0;
    QList<double> value;
    bool hold = false;
    bool linear = false;
};

// A Lottie animatable value ({"a":0,"k":...} or {"a":1,"k":[keyframes]}) as a list of keys; a static one
// has one key. Values are lists of numbers (a scalar is a list of one).
QList<Key> readKeys(const QJsonValue &prop)
{
    QList<Key> out;
    const QJsonObject o = prop.toObject();
    const QJsonValue k = o.value("k");
    const auto numbers = [](const QJsonValue &v) {
        QList<double> l;
        if (v.isArray())
            for (const QJsonValue &n : v.toArray())
                l << n.toDouble();
        else if (v.isDouble())
            l << v.toDouble();
        return l;
    };
    const bool animated = o.value("a").toInt() == 1 && k.isArray() && !k.toArray().isEmpty()
        && k.toArray().first().isObject();
    if (!animated) {
        Key key;
        key.value = numbers(k);
        if (!key.value.isEmpty())
            out << key;
        return out;
    }
    const QJsonArray frames = k.toArray();
    for (qsizetype i = 0; i < frames.size(); ++i) {
        const QJsonObject f = frames.at(i).toObject();
        Key key;
        key.frame = f.value("t").toDouble();
        key.value = numbers(f.contains("s") ? f.value("s") : QJsonValue());
        if (key.value.isEmpty() && i > 0)
            key.value = out.last().value;
        key.hold = f.value("h").toInt() == 1;
        const QJsonObject oo = f.value("o").toObject(), ii = f.value("i").toObject();
        const auto first = [](const QJsonValue &v) { return v.isArray() ? v.toArray().first().toDouble() : v.toDouble(); };
        key.linear = !key.hold && std::abs(first(oo.value("x")) - first(oo.value("y"))) < 0.02
            && std::abs(first(ii.value("x")) - first(ii.value("y"))) < 0.02 && oo.contains("x");
        if (!key.value.isEmpty())
            out << key;
    }
    // The last keyframe of an older file only carries its start value in the previous key's "e".
    if (!frames.isEmpty() && !frames.last().toObject().contains("s") && frames.size() > 1) {
        const QJsonObject prev = frames.at(frames.size() - 2).toObject();
        if (prev.contains("e") && !out.isEmpty())
            out.last().value = numbers(prev.value("e"));
    }
    return out;
}

bool animated(const QList<Key> &keys) { return keys.size() > 1; }

double at(const QList<double> &v, int i, double fallback = 0) { return i < v.size() ? v.at(i) : fallback; }

QJsonObject moKey(double t, double v, const Key &k)
{
    return {{"t", t}, {"v", v}, {"ease", k.hold ? QStringLiteral("hold") : k.linear ? QStringLiteral("linear") : QStringLiteral("easeInOut")},
            {"outInf", 33.0}, {"inInf", 33.0}};
}

// A track from keys: `value` turns one key into the number to store; times are seconds into the clip.
template <typename F>
void setTrack(Clip &c, const QString &track, const QList<Key> &keys, double fps, double layerStart, F value)
{
    QJsonArray out;
    for (const Key &k : keys)
        out.append(moKey(std::max(0.0, (k.frame - layerStart) / fps), value(k), k));
    if (out.isEmpty())
        return;
    QJsonObject anim = c.raw.value("anim").toObject();
    QJsonObject tracks = anim.value("tracks").toObject();
    tracks.insert(track, QJsonObject{{"keys", out}});
    anim.insert("tracks", tracks);
    c.raw.insert("anim", anim);
}

QJsonObject colorOf(const QList<double> &v, double alpha = 1)
{
    return {{"r", std::clamp(at(v, 0, 1), 0.0, 1.0)}, {"g", std::clamp(at(v, 1, 1), 0.0, 1.0)},
            {"b", std::clamp(at(v, 2, 1), 0.0, 1.0)}, {"a", alpha}};
}

} // namespace

LottieImport parseLottie(const QByteArray &json)
{
    LottieImport result;
    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(json, &parseError);
    if (!doc.isObject()) {
        result.error = QStringLiteral("Not a Lottie file: %1").arg(parseError.errorString());
        return result;
    }
    const QJsonObject root = doc.object();
    result.width = root.value("w").toInt();
    result.height = root.value("h").toInt();
    result.fps = root.value("fr").toDouble(30);
    const double inPoint = root.value("ip").toDouble(0), outPoint = root.value("op").toDouble(0);
    if (result.width < 1 || result.height < 1 || result.fps < 1 || result.fps > 480 || outPoint <= inPoint
        || !root.value("layers").isArray()) {
        result.error = QStringLiteral("Not a Lottie file: it needs w, h, fr, ip, op and layers.");
        return result;
    }
    result.duration = (outPoint - inPoint) / result.fps;
    const double W = result.width, H = result.height, shortSide = std::min(W, H), fps = result.fps;

    QSet<QString> omitted;
    const auto omit = [&omitted](const QString &what) { omitted.insert(what); };

    // Lottie lists the top layer first; Moga's tracks go bottom first.
    const QJsonArray layers = root.value("layers").toArray();
    for (qsizetype li = layers.size() - 1; li >= 0; --li) {
        const QJsonObject layer = layers.at(li).toObject();
        const int ty = layer.value("ty").toInt(-1);
        if (layer.value("hd").toBool())
            continue;
        const QString name = layer.value("nm").toString(QStringLiteral("Layer"));
        const double ip = layer.value("ip").toDouble(inPoint), op = layer.value("op").toDouble(outPoint);
        if (op <= ip)
            continue;
        if (layer.contains("parent"))
            omit(QStringLiteral("parenting (%1 is imported unparented)").arg(name));
        if (layer.value("tt").toInt() != 0 || layer.value("hasMask").toBool() || layer.contains("masksProperties"))
            omit(QStringLiteral("masks and mattes (%1)").arg(name));
        if (layer.contains("ef"))
            omit(QStringLiteral("layer effects (%1)").arg(name));

        Clip clip;
        clip.id = QUuid::createUuid().toString(QUuid::WithoutBraces).toUpper();
        clip.start = std::max(0.0, (ip - inPoint) / fps);
        clip.duration = std::max(1 / fps, (std::min(op, outPoint) - ip) / fps);

        const QJsonObject ks = layer.value("ks").toObject();
        const double base = ip; // key frames are absolute; clip time starts at ip
        // Content box centre and size in layer space, and the fill.
        double cx = 0, cy = 0;
        QJsonObject shape;
        QJsonObject color{{"r", 0.16}, {"g", 0.16}, {"b", 0.2}, {"a", 1.0}};
        double fillOpacity = 1;

        if (ty == 1) { // solid
            const double sw = layer.value("sw").toDouble(W), sh = layer.value("sh").toDouble(H);
            clip.kind = QStringLiteral("solid");
            shape = {{"kind", "rectangle"}, {"width", sw / shortSide}, {"height", sh / shortSide}, {"points", 5}, {"inner", 45.0}, {"corner", 0.0}};
            QString sc = layer.value("sc").toString();
            if (sc.startsWith('#') && sc.size() == 7) {
                const uint v = sc.mid(1).toUInt(nullptr, 16);
                color = {{"r", ((v >> 16) & 255) / 255.0}, {"g", ((v >> 8) & 255) / 255.0}, {"b", (v & 255) / 255.0}, {"a", 1.0}};
            }
            cx = sw / 2;
            cy = sh / 2;
        } else if (ty == 3) { // null: an invisible solid that keeps the layer's place
            clip.kind = QStringLiteral("solid");
            color = {{"r", 0.0}, {"g", 0.0}, {"b", 0.0}, {"a", 0.0}};
        } else if (ty == 4) { // shape layer
            clip.kind = QStringLiteral("solid");
            bool found = false;
            const std::function<void(const QJsonArray &, QPointF)> scan = [&](const QJsonArray &items, QPointF offset) {
                // A group's own transform: its position minus its anchor moves what is inside it.
                for (qsizetype i = 0; i < items.size(); ++i) {
                    const QJsonObject it = items.at(i).toObject();
                    if (it.value("ty").toString() == "tr")
                        offset += QPointF(at(readKeys(it.value("p")).value(0).value, 0) - at(readKeys(it.value("a")).value(0).value, 0),
                                          at(readKeys(it.value("p")).value(0).value, 1) - at(readKeys(it.value("a")).value(0).value, 1));
                }
                for (qsizetype i = 0; i < items.size(); ++i) {
                    const QJsonObject it = items.at(i).toObject();
                    const QString t = it.value("ty").toString();
                    if (it.value("hd").toBool())
                        continue;
                    if (t == "gr") {
                        scan(it.value("it").toArray(), offset);
                    } else if (t == "rc" || t == "el" || t == "sr") {
                        if (found) {
                            omit(QStringLiteral("more than one shape in a layer (%1: only the first is kept)").arg(name));
                            continue;
                        }
                        const QList<double> p = readKeys(it.value("p")).value(0).value;
                        const QList<double> s = readKeys(it.value("s")).value(0).value;
                        cx = at(p, 0) + offset.x();
                        cy = at(p, 1) + offset.y();
                        if (t == "rc") {
                            const double w = at(s, 0, 100), h = at(s, 1, 100);
                            const double r = at(readKeys(it.value("r")).value(0).value, 0);
                            shape = {{"kind", "rectangle"}, {"width", w / shortSide}, {"height", h / shortSide}, {"points", 5},
                                     {"inner", 45.0}, {"corner", std::clamp(r / std::max(1.0, std::min(w, h) / 2) * 100, 0.0, 100.0)}};
                        } else if (t == "el") {
                            shape = {{"kind", "ellipse"}, {"width", at(s, 0, 100) / shortSide}, {"height", at(s, 1, 100) / shortSide},
                                     {"points", 5}, {"inner", 45.0}, {"corner", 0.0}};
                        } else {
                            const double outer = at(readKeys(it.value("or")).value(0).value, 0, 50);
                            const double inner = at(readKeys(it.value("ir")).value(0).value, 0, outer / 2);
                            const bool star = it.value("sy").toInt(1) == 1;
                            shape = {{"kind", star ? "star" : "polygon"}, {"width", 2 * outer / shortSide}, {"height", 2 * outer / shortSide},
                                     {"points", int(at(readKeys(it.value("pt")).value(0).value, 0, 5))},
                                     {"inner", std::clamp(inner / std::max(1.0, outer) * 100, 1.0, 99.0)}, {"corner", 0.0}};
                        }
                        found = true;
                    } else if (t == "fl") {
                        color = colorOf(readKeys(it.value("c")).value(0).value);
                        fillOpacity = at(readKeys(it.value("o")).value(0).value, 0, 100) / 100;
                    } else if (t == "sh") {
                        omit(QStringLiteral("Bézier paths (%1)").arg(name));
                    } else if (t == "st" || t == "gf" || t == "gs") {
                        omit(QStringLiteral("strokes and gradients (%1)").arg(name));
                    } else if (t == "tm" || t == "rp" || t == "mm" || t == "rd" || t == "tw" || t == "zz" || t == "pb" || t == "op") {
                        omit(QStringLiteral("shape modifiers: trim, repeater, merge, round corners... (%1)").arg(name));
                    }
                }
            };
            scan(layer.value("shapes").toArray(), QPointF());
            if (!found) {
                omit(QStringLiteral("shape layer with nothing drawable (%1)").arg(name));
                continue;
            }
        } else if (ty == 5) { // text
            clip.kind = QStringLiteral("text");
            const QJsonArray docKeys = layer.value("t").toObject().value("d").toObject().value("k").toArray();
            const QJsonObject d = docKeys.isEmpty() ? QJsonObject() : docKeys.first().toObject().value("s").toObject();
            QJsonObject text{{"string", d.value("t").toString(QStringLiteral("Text")).replace('\r', '\n')},
                             {"fontName", "Helvetica"}, {"bold", true},
                             {"size", d.value("s").toDouble(60) * 1080.0 / H}, {"x", 0.5}, {"y", 0.5}};
            QList<double> fc;
            for (const QJsonValue &v : d.value("fc").toArray())
                fc << v.toDouble();
            text.insert("color", colorOf(fc));
            clip.raw.insert("text", text);
            if (docKeys.size() > 1)
                omit(QStringLiteral("text keyframes and animators (%1)").arg(name));
            if (layer.value("t").toObject().value("a").toArray().size() > 0)
                omit(QStringLiteral("text animators (%1)").arg(name));
        } else if (ty == 2) {
            omit(QStringLiteral("image layers (%1)").arg(name));
            continue;
        } else if (ty == 0) {
            omit(QStringLiteral("precompositions (%1)").arg(name));
            continue;
        } else {
            omit(QStringLiteral("layer type %1 (%2)").arg(ty).arg(name));
            continue;
        }

        if (clip.kind == QLatin1String("solid")) {
            clip.raw.insert("color", color);
            if (!shape.isEmpty())
                clip.raw.insert("shape", shape);
        }

        // Transform: position, anchor, scale, rotation and opacity.
        QList<Key> pos = readKeys(ks.value("p"));
        const QJsonObject pObj = ks.value("p").toObject();
        if (pObj.value("s").toBool()) { // split position
            const QList<Key> kx = readKeys(pObj.value("x")), ky = readKeys(pObj.value("y"));
            pos.clear();
            for (const Key &k : kx) {
                Key m = k;
                m.value = {at(k.value, 0), at(ky.value(0).value, 0)};
                pos << m;
            }
            if (animated(ky))
                omit(QStringLiteral("a separately animated Y position (%1)").arg(name));
        }
        const QList<double> anchor = readKeys(ks.value("a")).value(0).value;
        if (animated(readKeys(ks.value("a"))))
            omit(QStringLiteral("an animated anchor point (%1)").arg(name));
        const QList<Key> scale = readKeys(ks.value("s")), rotation = readKeys(ks.value("r")),
                         opacity = readKeys(ks.value("o"));
        const double ax = at(anchor, 0), ay = at(anchor, 1);
        const double offX = ax - cx, offY = ay - cy; // pivot relative to the content centre
        const auto ofPos = [&](const Key &k, int axis) {
            const double P = at(k.value, axis);
            return axis == 0 ? (P - W / 2 - offX) / W : (P - H / 2 - offY) / H;
        };
        if (clip.kind == QLatin1String("text")) {
            // A title is placed by the point P itself (its centre), not by an anchor.
            QJsonObject t;
            const Key p0 = pos.value(0);
            if (!animated(pos) && !pos.isEmpty()) {
                QJsonObject text = clip.raw.value("text").toObject();
                text.insert("x", at(p0.value, 0) / W);
                text.insert("y", at(p0.value, 1) / H);
                clip.raw.insert("text", text);
            } else if (animated(pos)) {
                setTrack(clip, QStringLiteral("x"), pos, fps, base, [&](const Key &k) { return at(k.value, 0) / W - 0.5; });
                setTrack(clip, QStringLiteral("y"), pos, fps, base, [&](const Key &k) { return at(k.value, 1) / H - 0.5; });
            }
        } else if (!pos.isEmpty()) {
            if (animated(pos)) {
                setTrack(clip, QStringLiteral("x"), pos, fps, base, [&](const Key &k) { return ofPos(k, 0); });
                setTrack(clip, QStringLiteral("y"), pos, fps, base, [&](const Key &k) { return ofPos(k, 1); });
            }
            QJsonObject transform{{"scale", 1.0}, {"x", ofPos(pos.first(), 0)}, {"y", ofPos(pos.first(), 1)},
                                  {"anchorX", offX / W}, {"anchorY", offY / H}};
            clip.raw.insert("transform", transform);
        }
        if (!scale.isEmpty()) {
            const auto uni = [](const Key &k) { return at(k.value, 0, 100) / 100; };
            for (const Key &k : scale)
                if (std::abs(at(k.value, 0, 100) - at(k.value, 1, 100)) > 0.5)
                    omit(QStringLiteral("non-uniform scale (%1: X is used)").arg(name));
            if (animated(scale) || clip.kind == QLatin1String("text")) {
                setTrack(clip, QStringLiteral("scale"), scale, fps, base, uni);
            } else {
                QJsonObject transform = clip.raw.value("transform").toObject();
                if (transform.isEmpty())
                    transform = {{"scale", 1.0}, {"x", 0.0}, {"y", 0.0}};
                transform.insert("scale", std::clamp(uni(scale.first()), 0.05, 10.0));
                clip.raw.insert("transform", transform);
            }
        }
        if (!rotation.isEmpty() && (animated(rotation) || at(rotation.first().value, 0) != 0))
            setTrack(clip, QStringLiteral("rotation"), rotation, fps, base, [](const Key &k) { return at(k.value, 0); });
        if (!opacity.isEmpty() || fillOpacity < 1) {
            if (animated(opacity))
                setTrack(clip, QStringLiteral("opacity"), opacity, fps, base,
                         [&](const Key &k) { return std::clamp(at(k.value, 0, 100) / 100 * fillOpacity, 0.0, 1.0); });
            else {
                const double o = std::clamp((opacity.isEmpty() ? 1.0 : at(opacity.first().value, 0, 100) / 100) * fillOpacity, 0.0, 1.0);
                if (o < 0.999)
                    setTrack(clip, QStringLiteral("opacity"), {Key{base, {o * 100}, false, false}}, fps, base,
                             [](const Key &k) { return k.value.first() / 100; });
            }
        }
        result.clips << clip;
    }
    result.omitted = QStringList(omitted.begin(), omitted.end());
    result.omitted.sort();
    result.ok = true;
    return result;
}

} // namespace moga
