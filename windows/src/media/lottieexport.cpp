#include "lottieexport.h"

#include "timeline.h"

#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <QSet>

#include <algorithm>
#include <cmath>
#include <functional>
#include <numbers>

namespace moga {

namespace {

double r3(double x) { return std::round(x * 1000.0) / 1000.0; }

double number(const QJsonObject &o, const char *key, double fallback = 0)
{
    const QJsonValue v = o.value(QLatin1String(key));
    return v.isDouble() ? v.toDouble() : fallback;
}

QJsonArray array(const QList<double> &v)
{
    QJsonArray a;
    for (const double d : v)
        a.append(r3(d));
    return a;
}

// A Lottie property from `fn` sampled on `frames` (absolute frames): static when every sample is the same,
// else linear keyframes. `scalar` properties (opacity, rotation) store a number, the others an array.
QJsonObject property(const QList<double> &frames, const std::function<QList<double>(double)> &fn, bool scalar)
{
    QList<QList<double>> values;
    for (const double f : frames)
        values.append(fn(f));
    bool constant = true;
    for (const QList<double> &v : values)
        for (qsizetype i = 0; i < v.size(); ++i)
            if (std::abs(v.at(i) - values.first().at(i)) > 1e-6)
                constant = false;
    if (constant || frames.size() < 2) {
        const QList<double> &v = values.first();
        return {{"a", 0}, {"k", scalar ? QJsonValue(r3(v.first())) : QJsonValue(array(v))}};
    }
    QJsonArray keys;
    for (qsizetype i = 0; i < frames.size(); ++i) {
        QJsonObject k{{"t", r3(frames.at(i))}, {"s", array(values.at(i))}};
        if (i + 1 < frames.size()) {
            k.insert("i", QJsonObject{{"x", QJsonArray{1}}, {"y", QJsonArray{1}}});
            k.insert("o", QJsonObject{{"x", QJsonArray{0}}, {"y", QJsonArray{0}}});
        }
        keys.append(k);
    }
    return {{"a", 1}, {"k", keys}};
}

// Frames where a continuous animation is sampled (capped so the file stays small), plus `extra` ones.
QList<double> sampleFrames(double ip, double op, const QList<double> &extra)
{
    const double span = std::max(1.0, op - ip);
    const double step = std::max(1.0, std::ceil(span / 150.0));
    QList<double> out;
    for (double f = ip; f < op; f += step)
        out.append(f);
    out.append(op);
    for (const double e : extra)
        if (e > ip && e < op)
            out.append(e);
    std::sort(out.begin(), out.end());
    out.erase(std::unique(out.begin(), out.end(), [](double a, double b) { return std::abs(a - b) < 1e-6; }), out.end());
    return out;
}

QString hex(const QJsonObject &c, const QString &fallback)
{
    if (c.isEmpty())
        return fallback;
    const auto b = [&c](const char *k) { return int(std::lround(std::clamp(number(c, k, 0), 0.0, 1.0) * 255)); };
    return QStringLiteral("#%1%2%3")
        .arg(b("r"), 2, 16, QLatin1Char('0'))
        .arg(b("g"), 2, 16, QLatin1Char('0'))
        .arg(b("b"), 2, 16, QLatin1Char('0'));
}

QJsonArray rgb(const QJsonObject &c, double fr, double fg, double fb)
{
    return QJsonArray{r3(std::clamp(number(c, "r", fr), 0.0, 1.0)), r3(std::clamp(number(c, "g", fg), 0.0, 1.0)),
                      r3(std::clamp(number(c, "b", fb), 0.0, 1.0)), 1};
}

bool meaningful(const QJsonValue &v)
{
    if (v.isNull() || v.isUndefined())
        return false;
    if (v.isBool())
        return v.toBool();
    if (v.isString())
        return !v.toString().isEmpty();
    if (v.isArray())
        return !v.toArray().isEmpty();
    if (v.isObject())
        return !v.toObject().isEmpty();
    return true;
}

// Raw clip keys the export reads or that carry no look of their own.
const QSet<QString> &handledKeys()
{
    static const QSet<QString> keys{"id", "trackID", "kind", "assetID", "start", "duration", "sourceStart", "speed",
                                    "fadeIn", "fadeOut", "gainDB", "linkID", "precompID", "color", "shape", "text",
                                    "transform", "anim", "name", "label", "fadeInCurve", "fadeOutCurve", "volume",
                                    "muted", "transitionIn"};
    return keys;
}

// Names of what the clip carries that the export leaves out.
QStringList ignoredLooks(const Clip &clip)
{
    QStringList out;
    for (auto it = clip.raw.constBegin(); it != clip.raw.constEnd(); ++it)
        if (!handledKeys().contains(it.key()) && meaningful(it.value()))
            out << it.key();
    const QJsonObject tracks = clip.raw.value("anim").toObject().value("tracks").toObject();
    for (auto it = tracks.constBegin(); it != tracks.constEnd(); ++it)
        if (!QSet<QString>{"x", "y", "scale", "rotation", "opacity"}.contains(it.key()) && meaningful(it.value()))
            out << QStringLiteral("animated %1").arg(it.key());
    out.sort();
    return out;
}

} // namespace

LottieExport exportLottie(const Project &project, const QString &compId, const QString &name)
{
    LottieExport result;
    const Composition comp = project.view(compId);
    const double fps = std::max(1.0, comp.fps);
    const double W = comp.width, H = comp.height;
    if (W < 1 || H < 1) {
        result.error = QStringLiteral("The composition has no size.");
        return result;
    }

    QSet<QString> visible;
    QHash<QString, qsizetype> order;
    for (qsizetype i = 0; i < comp.videoTracks.size(); ++i) {
        order.insert(comp.videoTracks.at(i).id, i);
        if (!comp.videoTracks.at(i).hidden)
            visible.insert(comp.videoTracks.at(i).id);
    }
    QList<const Clip *> clips;
    int audio = 0, video = 0, images = 0, precomps = 0, particles = 0, other = 0, transitions = 0, styledText = 0,
        animatedText = 0, polygonsStretched = 0;
    QSet<QString> ignored;
    for (const Clip &c : comp.clips) {
        if (c.kind == QLatin1String("audio")) {
            ++audio;
            continue;
        }
        if (!visible.contains(c.trackId) || c.duration <= 0)
            continue;
        if (c.kind == QLatin1String("video"))
            ++video;
        else if (c.kind == QLatin1String("image"))
            ++images;
        else if (c.kind == QLatin1String("solid") && c.precompId)
            ++precomps;
        else if (c.kind == QLatin1String("solid") && c.raw.value("particles").isObject())
            ++particles;
        else if (c.kind == QLatin1String("solid") || c.kind == QLatin1String("text"))
            clips.append(&c);
        else
            ++other; // camera, light, model3D
    }
    std::stable_sort(clips.begin(), clips.end(), [&order](const Clip *a, const Clip *b) {
        const qsizetype ta = order.value(a->trackId), tb = order.value(b->trackId);
        return ta != tb ? ta > tb : a->start > b->start; // the top layer first, as Lottie lists them
    });

    QJsonArray layers, fontList;
    QSet<QString> fonts;
    double endFrame = 0;
    for (const Clip *clipPtr : clips) {
        const Clip &clip = *clipPtr;
        const bool isText = clip.kind == QLatin1String("text");
        const double ip = r3(clip.start * fps), op = r3(clip.end() * fps);
        if (op <= ip)
            continue;
        for (const QString &k : ignoredLooks(clip))
            ignored.insert(k);
        if (clip.transitionIn)
            ++transitions;

        const QList<double> extra{ip + clip.fadeIn * fps, op - clip.fadeOut * fps};
        const QList<double> frames = sampleFrames(ip, op, extra);
        const auto uOf = [&](double f) { return std::clamp((f - ip) / fps, 0.0, clip.duration); };

        const QJsonObject style = clip.raw.value("text").toObject();
        const QJsonObject colorObj = clip.raw.value("color").toObject();
        const QJsonObject shape = clip.raw.value("shape").toObject();
        const bool drawsShape = !isText && !shape.isEmpty()
            && QSet<QString>{"rectangle", "ellipse", "triangle", "polygon", "star"}.contains(shape.value("kind").toString("rectangle"));
        const double colorAlpha = std::clamp(number(colorObj, "a", 1), 0.0, 1.0);
        const double size = isText ? std::max(1.0, number(style, "size", 110)) * H / 1080.0 : 0;

        // Opacity: fades, the opacity track and (except for shapes, which keep it in the fill) the colour's alpha.
        const double layerAlpha = isText || !drawsShape ? (isText ? 1.0 : colorAlpha) : 1.0;
        const auto opacityAt = [&](double f) -> QList<double> {
            const double u = uOf(f);
            double o = timeline::fadeGain(clip, clip.start + u) * layerAlpha;
            if (const auto k = timeline::animValue(clip, QStringLiteral("opacity"), u))
                o *= std::clamp(*k, 0.0, 1.0);
            return {std::clamp(o, 0.0, 1.0) * 100};
        };

        const timeline::Framing f0 = timeline::framing(clip, 0);
        const double ax = f0.anchorX, ay = f0.anchorY;
        QJsonObject ks{{"o", property(frames, opacityAt, true)}};
        const auto rotationAt = [&](double f) -> QList<double> { return {timeline::framing(clip, uOf(f)).rotation}; };
        const auto scaleAt = [&](double f) -> QList<double> {
            const double s = timeline::framing(clip, uOf(f)).scale * 100;
            return {s, s, 100};
        };
        ks.insert("r", property(frames, rotationAt, true));
        ks.insert("s", property(frames, scaleAt, false));
        if (isText) {
            // The title's centre is the point the layer is placed by; Lottie's text origin is the baseline, so
            // the anchor sits 0.35 of the size above it (what the Mac exporter adds to the position).
            const double cx = number(style, "x", 0.5) * W, cy = number(style, "y", 0.5) * H;
            ks.insert("a", QJsonObject{{"a", 0}, {"k", array({0, -size * 0.35, 0})}});
            ks.insert("p", property(frames, [&](double f) -> QList<double> {
                const timeline::Framing g = timeline::framing(clip, uOf(f));
                const double dx = (cx - W / 2 - ax * W) * g.scale, dy = (cy - H / 2 - ay * H) * g.scale;
                const double th = g.rotation * std::numbers::pi / 180.0, c = std::cos(th), s = std::sin(th);
                return {W / 2 + (g.x + ax) * W + dx * c - dy * s, H / 2 + (g.y + ay) * H + dx * s + dy * c, 0};
            }, false));
        } else {
            ks.insert("a", QJsonObject{{"a", 0}, {"k", array({W / 2 + ax * W, H / 2 + ay * H, 0})}});
            ks.insert("p", property(frames, [&](double f) -> QList<double> {
                const timeline::Framing g = timeline::framing(clip, uOf(f));
                return {W / 2 + (g.x + ax) * W, H / 2 + (g.y + ay) * H, 0};
            }, false));
        }

        QJsonObject layer{{"ddd", 0}, {"ind", int(layers.size()) + 1}, {"sr", 1}, {"ao", 0}, {"st", 0}, {"bm", 0},
                          {"ip", ip}, {"op", op}, {"ks", ks}};
        if (isText) {
            if ((meaningful(style.value("outline")) && style.value("outline").toObject().value("on").toBool(true))
                || (meaningful(style.value("shadow")) && style.value("shadow").toObject().value("on").toBool(true)))
                ++styledText;
            if (style.value("animation").isObject())
                ++animatedText;
            const QString family = style.value("fontName").toString().isEmpty() ? QStringLiteral("Helvetica")
                                                                                 : style.value("fontName").toString();
            const bool bold = style.value("bold").toBool(true);
            const QString fName = bold ? family + QStringLiteral("-Bold") : family;
            if (!fonts.contains(fName)) {
                fonts.insert(fName);
                fontList.append(QJsonObject{{"fName", fName}, {"fFamily", family},
                                            {"fStyle", bold ? QStringLiteral("Bold") : QStringLiteral("Regular")},
                                            {"ascent", 75}});
            }
            QString text = style.value("string").toString();
            const QString title = text.left(40).replace('\n', ' ');
            text.replace('\n', '\r');
            const QJsonObject tc = style.value("color").toObject();
            layer.insert("ty", 5);
            layer.insert("nm", title.isEmpty() ? QStringLiteral("Text") : title);
            layer.insert("t", QJsonObject{
                {"d", QJsonObject{{"k", QJsonArray{QJsonObject{
                    {"s", QJsonObject{{"s", r3(size)}, {"f", fName}, {"t", text}, {"j", 2}, {"tr", 0},
                                      {"lh", r3(size * 1.2)}, {"ls", 0},
                                      {"fc", QJsonArray{r3(std::clamp(number(tc, "r", 1), 0.0, 1.0)),
                                                        r3(std::clamp(number(tc, "g", 1), 0.0, 1.0)),
                                                        r3(std::clamp(number(tc, "b", 1), 0.0, 1.0))}}}},
                    {"t", 0}}}}}},
                {"p", QJsonObject()},
                {"m", QJsonObject{{"g", 1}, {"a", QJsonObject{{"a", 0}, {"k", QJsonArray{0, 0}}}}}},
                {"a", QJsonArray()}});
        } else if (drawsShape) {
            const QString kind = shape.value("kind").toString("rectangle");
            const double shortSide = std::min(W, H);
            const double w = std::max(1.0, number(shape, "width", 0.5) * shortSide),
                         h = std::max(1.0, number(shape, "height", 0.5) * shortSide);
            const QJsonObject centre{{"a", 0}, {"k", array({W / 2, H / 2})}};
            QJsonObject geometry;
            if (kind == QLatin1String("rectangle")) {
                const double radius = std::min(w, h) / 2 * std::clamp(number(shape, "corner", 0), 0.0, 100.0) / 100.0;
                geometry = {{"ty", "rc"}, {"d", 1}, {"nm", "Rectangle"}, {"p", centre},
                            {"s", QJsonObject{{"a", 0}, {"k", array({w, h})}}},
                            {"r", QJsonObject{{"a", 0}, {"k", r3(radius)}}}};
            } else if (kind == QLatin1String("ellipse")) {
                geometry = {{"ty", "el"}, {"d", 1}, {"nm", "Ellipse"}, {"p", centre},
                            {"s", QJsonObject{{"a", 0}, {"k", array({w, h})}}}};
            } else {
                // Lottie's star is regular: a box that is not square is not stretched.
                if (std::abs(w - h) > 0.5)
                    ++polygonsStretched;
                const double outer = std::min(w, h) / 2;
                const bool star = kind == QLatin1String("star");
                const int points = kind == QLatin1String("triangle") ? 3 : std::clamp(int(number(shape, "points", 5)), 3, 12);
                const double inner = std::clamp(number(shape, "inner", 45), 10.0, 90.0) / 100.0;
                geometry = {{"ty", "sr"}, {"d", 1}, {"nm", star ? "Star" : "Polygon"}, {"sy", star ? 1 : 2},
                            {"p", centre}, {"r", QJsonObject{{"a", 0}, {"k", 0}}},
                            {"pt", QJsonObject{{"a", 0}, {"k", points}}},
                            {"or", QJsonObject{{"a", 0}, {"k", r3(outer)}}},
                            {"os", QJsonObject{{"a", 0}, {"k", 0}}}};
                if (star) {
                    geometry.insert("ir", QJsonObject{{"a", 0}, {"k", r3(outer * inner)}});
                    geometry.insert("is", QJsonObject{{"a", 0}, {"k", 0}});
                }
            }
            QJsonArray items{geometry};
            const double outline = number(shape, "outline", 0);
            if (outline > 0.01)
                items.append(QJsonObject{{"ty", "st"}, {"nm", "Stroke"}, {"lc", 1}, {"lj", 1}, {"ml", 4},
                                         {"c", QJsonObject{{"a", 0}, {"k", rgb(shape.value("outlineColor").toObject(), 1, 1, 1)}}},
                                         {"o", QJsonObject{{"a", 0}, {"k", 100}}},
                                         {"w", QJsonObject{{"a", 0}, {"k", r3(std::max(1.0, outline * H / 1080.0))}}}});
            items.append(QJsonObject{{"ty", "fl"}, {"nm", "Fill"}, {"r", 1},
                                     {"c", QJsonObject{{"a", 0}, {"k", rgb(colorObj, 0.16, 0.16, 0.2)}}},
                                     {"o", QJsonObject{{"a", 0}, {"k", r3(colorAlpha * 100)}}}});
            items.append(QJsonObject{{"ty", "tr"}, {"p", QJsonObject{{"a", 0}, {"k", array({0, 0})}}},
                                     {"a", QJsonObject{{"a", 0}, {"k", array({0, 0})}}},
                                     {"s", QJsonObject{{"a", 0}, {"k", array({100, 100})}}},
                                     {"r", QJsonObject{{"a", 0}, {"k", 0}}}, {"o", QJsonObject{{"a", 0}, {"k", 100}}},
                                     {"sk", QJsonObject{{"a", 0}, {"k", 0}}}, {"sa", QJsonObject{{"a", 0}, {"k", 0}}}});
            layer.insert("ty", 4);
            layer.insert("nm", kind.left(1).toUpper() + kind.mid(1));
            layer.insert("shapes", QJsonArray{QJsonObject{{"ty", "gr"}, {"nm", "Shape"}, {"it", items}}});
        } else {
            layer.insert("ty", 1);
            layer.insert("nm", QStringLiteral("Solid %1").arg(layers.size() + 1));
            layer.insert("sw", int(W));
            layer.insert("sh", int(H));
            layer.insert("sc", hex(colorObj, QStringLiteral("#292933")));
        }
        layers.append(layer);
        endFrame = std::max(endFrame, op);
    }

    if (layers.isEmpty()) {
        result.error = QStringLiteral("Nothing Lottie can express: only solids, shapes and titles are exported "
                                      "(video, audio and images do not fit).");
        return result;
    }

    const auto plural = [](int n, const char *one, const char *many) { return n == 1 ? QString::fromLatin1(one) : QString::fromLatin1(many); };
    if (video > 0)
        result.warnings << QStringLiteral("%1 video %2 left out: Lottie cannot hold video.").arg(video).arg(plural(video, "clip", "clips"));
    if (audio > 0)
        result.warnings << QStringLiteral("%1 audio %2 left out: Lottie has no audio.").arg(audio).arg(plural(audio, "clip", "clips"));
    if (images > 0)
        result.warnings << QStringLiteral("%1 image %2 left out: images are not exported from Windows yet.").arg(images).arg(plural(images, "clip", "clips"));
    if (precomps > 0)
        result.warnings << QStringLiteral("%1 pre-composition %2 left out.").arg(precomps).arg(plural(precomps, "layer", "layers"));
    if (particles > 0)
        result.warnings << QStringLiteral("%1 particle %2 left out.").arg(particles).arg(plural(particles, "layer", "layers"));
    if (other > 0)
        result.warnings << QStringLiteral("%1 camera, light or 3D model %2 left out.").arg(other).arg(plural(other, "layer", "layers"));
    if (transitions > 0)
        result.warnings << QStringLiteral("%1 %2 not exported.").arg(transitions).arg(plural(transitions, "transition", "transitions"));
    if (styledText > 0)
        result.warnings << QStringLiteral("%1 %2 with outline or shadow exported without them.").arg(styledText).arg(plural(styledText, "title", "titles"));
    if (animatedText > 0)
        result.warnings << QStringLiteral("%1 %2 with a text animation exported static.").arg(animatedText).arg(plural(animatedText, "title", "titles"));
    if (polygonsStretched > 0)
        result.warnings << QStringLiteral("%1 star or polygon %2 exported regular (a stretched box cannot be expressed).").arg(polygonsStretched).arg(plural(polygonsStretched, "shape", "shapes"));
    if (!ignored.isEmpty()) {
        QStringList names(ignored.begin(), ignored.end());
        names.sort();
        result.warnings << QStringLiteral("Exported without: %1.").arg(names.join(QStringLiteral(", ")));
    }
    if (!fonts.isEmpty())
        result.warnings << QStringLiteral("Titles use system fonts by name: the player must have them installed.");
    if (project.raw.contains("captions") && meaningful(project.raw.value("captions")))
        result.warnings << QStringLiteral("Captions are not exported.");

    QJsonObject doc{{"v", "5.7.0"}, {"fr", r3(fps)}, {"ip", 0}, {"op", r3(endFrame)}, {"w", comp.width},
                    {"h", comp.height}, {"nm", name}, {"ddd", 0}, {"assets", QJsonArray()}, {"layers", layers}};
    if (!fontList.isEmpty())
        doc.insert("fonts", QJsonObject{{"list", fontList}});
    result.json = QJsonDocument(doc).toJson(QJsonDocument::Compact);
    result.layers = int(layers.size());
    result.ok = true;
    return result;
}

bool exportLottieFile(const Project &project, const QString &compId, const QString &path, QString *error,
                      QStringList *warnings, int *layers)
{
    const LottieExport e = exportLottie(project, compId);
    if (!e.ok) {
        if (error)
            *error = e.error;
        return false;
    }
    if (warnings)
        *warnings = e.warnings;
    if (layers)
        *layers = e.layers;
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly) || file.write(e.json) != e.json.size() || !file.commit()) {
        if (error)
            *error = QStringLiteral("Could not write %1: %2").arg(path, file.errorString());
        return false;
    }
    return true;
}

} // namespace moga
