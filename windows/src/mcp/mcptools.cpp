#include "mcpinternal.h"
#include "recentprojects.h"

#include <QFile>
#include <QJsonDocument>
#include <QMap>
#include <QPointer>
#include <QSet>

#include <cmath>

namespace moga::mcp {

namespace {

// Tools of the Mac catalogue that this port cannot do yet, and why. They stay in tools/list.
const QMap<QString, QString> &unsupported()
{
    // Every tool of the Mac catalogue is real on Windows now: add_primitive arrived with the CPU
    // primitive renderer (2026-12-19). The table stays for whatever the next gap turns out to be.
    static const QMap<QString, QString> table;
    return table;
}

// Checks one value against a property schema of tools.json.
QString checkValue(const QString &name, const QJsonObject &schema, const QJsonValue &value)
{
    const QString type = schema.value("type").toString();
    if (value.isNull())
        return {};
    if (type == "number" || type == "integer") {
        if (!value.isDouble() || !std::isfinite(value.toDouble()))
            return QStringLiteral("%1 must be a number.").arg(name);
        if (std::fabs(value.toDouble()) > kHuge)
            return QStringLiteral("%1 is out of range (limit %2).").arg(name).arg(kHuge);
        if (type == "integer" && value.toDouble() != std::floor(value.toDouble()))
            return QStringLiteral("%1 must be a whole number.").arg(name);
    } else if (type == "string") {
        if (!value.isString())
            return QStringLiteral("%1 must be a string.").arg(name);
        if (value.toString().size() > 100000)
            return QStringLiteral("%1 is too long.").arg(name);
        const QJsonArray allowed = schema.value("enum").toArray();
        if (!allowed.isEmpty() && !allowed.contains(value))
            return QStringLiteral("%1 must be one of: %2.").arg(name, [&] {
                QStringList l;
                for (const QJsonValue &v : allowed)
                    l << v.toString();
                return l.join(", ");
            }());
    } else if (type == "boolean") {
        if (!value.isBool())
            return QStringLiteral("%1 must be true or false.").arg(name);
    } else if (type == "array") {
        if (!value.isArray())
            return QStringLiteral("%1 must be a list.").arg(name);
        if (value.toArray().size() > 20000)
            return QStringLiteral("%1 has too many entries.").arg(name);
    } else if (type == "object") {
        if (!value.isObject())
            return QStringLiteral("%1 must be an object.").arg(name);
    }
    return {};
}

QString validate(const QJsonObject &definition, const QJsonObject &args)
{
    const QJsonObject schema = definition.value("inputSchema").toObject();
    const QJsonObject props = schema.value("properties").toObject();
    for (const QJsonValue &req : schema.value("required").toArray())
        if (args.value(req.toString()).isUndefined() || args.value(req.toString()).isNull())
            return QStringLiteral("%1 is needed.").arg(req.toString());
    for (auto it = args.begin(); it != args.end(); ++it) {
        if (!props.contains(it.key()))
            return QStringLiteral("Unknown parameter %1. This tool takes: %2.")
                .arg(it.key(), props.keys().join(", "));
        const QString problem = checkValue(it.key(), props.value(it.key()).toObject(), it.value());
        if (!problem.isEmpty())
            return problem;
    }
    return {};
}

QJsonObject failure(const QString &message)
{
    return {{"content", QJsonArray{QJsonObject{{"type", "text"}, {"text", message}}}}, {"isError", true}};
}

QJsonObject success(const QJsonValue &payload)
{
    // A handler may hand back an image next to its text: {"__image": base64png, "__text": {...}}.
    if (payload.isObject() && payload.toObject().contains("__image")) {
        const QJsonObject o = payload.toObject();
        return {{"content",
                 QJsonArray{QJsonObject{{"type", "image"}, {"data", o.value("__image")}, {"mimeType", "image/png"}},
                            QJsonObject{{"type", "text"},
                                        {"text", QString::fromUtf8(QJsonDocument(o.value("__text").toObject())
                                                                       .toJson(QJsonDocument::Compact))}}}}};
    }
    const QJsonDocument doc = payload.isArray() ? QJsonDocument(payload.toArray())
                                                  : QJsonDocument(payload.toObject());
    return {{"content", QJsonArray{QJsonObject{{"type", "text"},
                                               {"text", QString::fromUtf8(doc.toJson(QJsonDocument::Compact))}}}}};
}

} // namespace

struct Tools::Impl {
    explicit Impl(ProjectController &controller) : ctx(controller) {}
    Context ctx;
    Registry registry;
    QHash<QString, QJsonObject> definitions;
};

Tools::Tools(ProjectController *controller, RecentProjects &history, QObject *parent)
    : QObject(parent), d(std::make_unique<Impl>(*controller))
{
    QFile file(QStringLiteral(":/mcp/tools.json"));
    if (file.open(QIODevice::ReadOnly)) {
        const QJsonArray all = QJsonDocument::fromJson(file.readAll()).array();
        for (const QJsonValue &v : all) {
            QJsonObject def = v.toObject();
            const QString name = def.value("name").toString();
            const auto reason = unsupported().constFind(name);
            if (reason != unsupported().constEnd()) {
                def.insert("description",
                           QStringLiteral("[Not supported on Windows yet: %1] ").arg(*reason)
                               + def.value("description").toString());
                QJsonObject annotations = def.value("annotations").toObject();
                annotations.insert("x-moga-supported", false);
                def.insert("annotations", annotations);
            }
            // Supported, but with less than the Mac: said in the description an agent reads.
            static const QMap<QString, QString> partial{
                {"list_media", "On Windows: linked folders refresh on request. Picture tags are unavailable."},
                {"search_media", "On Windows there is no picture tagging: shows matches only file names and saved notes; said searches the transcripts."},
                {"get_transcript", "On Windows it is heard with a local whisper.cpp model; not transcribed on import, but the first time you ask."},
                {"analyze_media", "On Windows faces and aesthetics are not measured."},
                {"note_media", "On Windows the note is saved in the project file."},
            };
            if (const auto note = partial.constFind(name); note != partial.constEnd())
                def.insert("description", def.value("description").toString() + QLatin1Char(' ') + *note);
            if (name == QLatin1String("set_ui")) {
                auto schema = def.value("inputSchema").toObject();
                auto properties = schema.value("properties").toObject();
                properties.insert("cancel_tracking", QJsonObject{{"type", "boolean"},
                    {"description", "Cancel tracking started in the Windows Inspector."}});
                schema.insert("properties", properties);
                def.insert("inputSchema", schema);
            }
            d->definitions.insert(name, def);
            m_definitions.append(def);
        }
    }
    registerRead(d->registry, d->ctx);
    registerEdit(d->registry, d->ctx);
    registerFiles(d->registry, d->ctx);
    d->registry.sync.insert("clear_recents", [&history](const QJsonObject &) {
        history.clear();
        return QJsonObject{{"ok", true}};
    });
    registerMedia(d->registry, d->ctx);
    registerSpeech(d->registry, d->ctx);
    QObject::connect(controller, &ProjectController::exportFinished, this, [this](bool okay) {
        d->ctx.lastExport.has = true;
        d->ctx.lastExport.ok = okay;
        d->ctx.lastExport.path = d->ctx.exportPath;
    });
}

Tools::~Tools() = default;

QStringList Tools::names() const
{
    QStringList out;
    for (const QJsonValue &v : m_definitions)
        out << v.toObject().value("name").toString();
    return out;
}

QStringList Tools::unsupportedNames() const
{
    QStringList out;
    for (const QString &n : names())
        if (unsupported().contains(n) || (!d->registry.sync.contains(n) && !d->registry.async.contains(n)))
            out << n;
    return out;
}

QStringList Tools::supportedNames() const
{
    QStringList out;
    const QStringList no = unsupportedNames();
    for (const QString &n : names())
        if (!no.contains(n))
            out << n;
    return out;
}

QString Tools::unsupportedReason(const QString &name) const
{
    const auto it = unsupported().constFind(name);
    if (it != unsupported().constEnd())
        return *it;
    if (d->definitions.contains(name) && !d->registry.sync.contains(name) && !d->registry.async.contains(name))
        return QStringLiteral("no Windows implementation yet");
    return {};
}

void Tools::call(const QString &name, const QJsonObject &arguments, const Reply &reply)
{
    const auto def = d->definitions.constFind(name);
    if (def == d->definitions.constEnd()) {
        reply(failure(QStringLiteral("Unknown tool %1.").arg(name)));
        return;
    }
    const QString reason = unsupportedReason(name);
    if (!reason.isEmpty()) {
        reply(failure(QStringLiteral("not supported on Windows yet: %1").arg(reason)));
        return;
    }
    const QString problem = validate(*def, arguments);
    if (!problem.isEmpty()) {
        reply(failure(problem));
        return;
    }
    try {
        if (const auto handler = d->registry.sync.constFind(name); handler != d->registry.sync.constEnd()) {
            // A gesture the person has open in the Inspector is closed as its own undo step while the tool runs
            // (never merged with it) and reopened afterwards, so their drag goes on.
            struct Park {
                ProjectController &c;
                std::optional<QString> name;
                explicit Park(ProjectController &controller) : c(controller), name(controller.parkGesture()) {}
                ~Park() { if (name) c.resumeGesture(*name); }
            } park(d->ctx.c);
            reply(success((*handler)(arguments)));
            return;
        }
        const auto handler = d->registry.async.constFind(name);
        (*handler)(arguments, [reply](const QJsonObject &result) { reply(result); });
    } catch (const ToolError &e) {
        reply(failure(e.message));
    }
}

// ---------------------------------------------------------------------------------------------------
// Shared helpers

QString trackLabel(const Composition &comp, const QString &trackId)
{
    for (qsizetype i = 0; i < comp.videoTracks.size(); ++i)
        if (comp.videoTracks.at(i).id == trackId)
            return QStringLiteral("V%1").arg(i + 1);
    for (qsizetype i = 0; i < comp.audioTracks.size(); ++i)
        if (comp.audioTracks.at(i).id == trackId)
            return QStringLiteral("A%1").arg(i + 1);
    return {};
}

QString resolveTrack(const Composition &comp, const QString &label)
{
    const QString t = label.trimmed();
    if (t.size() >= 2 && (t.at(0) == QLatin1Char('V') || t.at(0) == QLatin1Char('v') || t.at(0) == QLatin1Char('A')
                          || t.at(0) == QLatin1Char('a'))) {
        bool okay = false;
        const int n = t.mid(1).toInt(&okay);
        if (okay && n >= 1) {
            const bool video = t.at(0).toUpper() == QLatin1Char('V');
            const auto &list = video ? comp.videoTracks : comp.audioTracks;
            if (n <= list.size())
                return list.at(n - 1).id;
        }
    }
    for (const auto *list : {&comp.videoTracks, &comp.audioTracks})
        for (const Track &track : *list)
            if (track.id == t)
                return track.id;
    return {};
}

const Clip *findClip(const Composition &comp, const QString &id)
{
    for (const Clip &c : comp.clips)
        if (c.id == id)
            return &c;
    return nullptr;
}

Clip requireClip(Context &ctx, const QString &id)
{
    const Composition comp = ctx.view();
    if (const Clip *c = findClip(comp, id))
        return *c;
    throw ToolError{QStringLiteral("%1 is not a clip of the open composition.").arg(id)};
}

QJsonObject ok(QJsonObject extra)
{
    extra.insert("ok", true);
    return extra;
}

QJsonValue colorJson(const QJsonValue &rgba)
{
    if (!rgba.isObject())
        return rgba;
    const QJsonObject o = rgba.toObject();
    const auto b = [&](const char *k) { return int(std::lround(std::clamp(o.value(QLatin1String(k)).toDouble(), 0., 1.) * 255)); };
    return QStringLiteral("#%1%2%3")
        .arg(b("r"), 2, 16, QLatin1Char('0'))
        .arg(b("g"), 2, 16, QLatin1Char('0'))
        .arg(b("b"), 2, 16, QLatin1Char('0'))
        .toUpper();
}

QJsonObject clipJson(Context &ctx, const Composition &comp, const Clip &clip)
{
    const EditSession &s = ctx.s();
    QJsonObject o{{"id", clip.id},
                  {"track", trackLabel(comp, clip.trackId)},
                  {"kind", clip.kind},
                  {"name", s.project().clipName(clip)},
                  {"start", clip.start},
                  {"duration", clip.duration},
                  {"end", clip.end()},
                  {"source_start", clip.sourceStart},
                  {"speed", clip.speed},
                  {"fade_in", clip.fadeIn},
                  {"fade_out", clip.fadeOut},
                  {"gain_db", clip.gainDB}};
    if (clip.assetId)
        o.insert("asset_id", *clip.assetId);
    if (clip.linkId)
        o.insert("linked_id", *clip.linkId);
    if (clip.precompId)
        o.insert("composition_id", *clip.precompId);
    if (clip.kind == QLatin1String("text"))
        o.insert("text", clip.text());
    if (clip.transitionIn)
        o.insert("transition", QJsonObject{{"kind", clip.transitionIn->kind}, {"duration", clip.transitionIn->duration}});
    if (clip.kind != QLatin1String("audio")) {
        for (const auto &[key, property] : {std::pair{"opacity", ClipProperty::Opacity}, {"scale", ClipProperty::Scale},
                                            {"x", ClipProperty::X}, {"y", ClipProperty::Y},
                                            {"rotation", ClipProperty::Rotation}}) {
            const QVariant v = s.clipProperty(clip.id, property);
            if (v.isValid())
                o.insert(key, v.toDouble());
        }
        for (const auto &[key, property] : {std::pair{"anchor_x", ClipProperty::AnchorX}, {"anchor_y", ClipProperty::AnchorY}})
            if (const double v = s.clipProperty(clip.id, property).toDouble(); v != 0)
                o.insert(key, v);
        const QJsonObject transform = clip.raw.value("transform").toObject();
        for (const auto &[key, which] : {std::pair{"zoom", "zoom"}, {"x_move", "xMove"}, {"y_move", "yMove"}}) {
            const QJsonObject move = transform.value(QLatin1String(which)).toObject();
            if (move.isEmpty())
                continue;
            const auto at = [&move](const char *p) { return std::round(move.value(QLatin1String(p)).toDouble() * 1000) / 1000; };
            const QString mode = move.value("mode").toString();
            QJsonObject told{{"mode", mode == QLatin1String("inOut") ? QStringLiteral("in_out") : mode},
                             {"from", move.value("from").toDouble(QLatin1String(which) == QLatin1String("zoom") ? 1 : 0)},
                             {"smooth", move.value("smooth").toBool(true)}};
            if (mode != QLatin1String("out"))
                told.insert("in", QJsonArray{at("p1"), at("p2")});
            if (mode != QLatin1String("in"))
                told.insert("out", QJsonArray{at("p3"), at("p4")});
            o.insert(key, told);
        }
        if (clip.raw.value("motionBlur").toBool())
            o.insert("motion_blur", true);
        const QString blend = clip.raw.value("blend").toString();
        if (!blend.isEmpty())
            o.insert("blend", blend);
        const QJsonArray fx = clip.raw.value("fx").toArray();
        if (!fx.isEmpty()) {
            QJsonArray list;
            for (const QJsonValue &v : fx)
                list.append(QJsonObject{{"id", v.toObject().value("id")}, {"kind", v.toObject().value("kind")},
                                        {"on", v.toObject().value("on")}, {"values", v.toObject().value("values")}});
            o.insert("fx", list);
        }
        if (clip.raw.contains("ramp"))
            o.insert("ramp", clip.raw.value("ramp"));
        if (clip.raw.contains("matte"))
            o.insert("matte", clip.raw.value("matte"));
        if (clip.raw.contains("anim"))
            o.insert("animated", QJsonArray::fromStringList(clip.raw.value("anim").toObject().value("tracks").toObject().keys()));
    }
    return o;
}

void selectOnly(Context &ctx, const QStringList &ids)
{
    if (ids.isEmpty()) {
        ctx.c.clearSelection();
        return;
    }
    ctx.c.select(ids.first(), false);
    for (const QString &id : ids.mid(1))
        if (!ctx.c.selection().contains(id))
            ctx.c.select(id, true);
}

QStringList clipIds(const Composition &comp)
{
    QStringList out;
    for (const Clip &c : comp.clips)
        out << c.id;
    return out;
}

QStringList newClipIds(const QStringList &before, const Composition &after)
{
    QStringList out;
    for (const Clip &c : after.clips)
        if (!before.contains(c.id))
            out << c.id;
    return out;
}

void placeClip(Context &ctx, const QString &clipId, std::optional<double> start, const QString &track)
{
    const Composition comp = ctx.view();
    const Clip *clip = findClip(comp, clipId);
    if (!clip)
        throw ToolError{QStringLiteral("%1 is not a clip.").arg(clipId)};
    int rowDelta = 0;
    if (!track.isEmpty()) {
        const QString target = resolveTrack(comp, track);
        if (target.isEmpty())
            throw ToolError{QStringLiteral("%1 is not a track.").arg(track)};
        if (target != clip->trackId) {
            // Rows as the timeline shows them: the highest video track first, then A1 downwards.
            QStringList order;
            for (qsizetype i = comp.videoTracks.size() - 1; i >= 0; --i)
                order << comp.videoTracks.at(i).id;
            for (const Track &t : comp.audioTracks)
                order << t.id;
            const qsizetype from = order.indexOf(clip->trackId), to = order.indexOf(target);
            const bool sameKind = (from < comp.videoTracks.size()) == (to < comp.videoTracks.size());
            if (!sameKind)
                throw ToolError{QStringLiteral("A clip can only move to a track of its own kind.")};
            rowDelta = int(to - from);
        }
    }
    const double delta = start ? *start - clip->start : 0;
    if (delta == 0 && rowDelta == 0)
        return;
    ctx.c.beginDrag(QStringLiteral("move"), clipId);
    ctx.c.drag(delta, rowDelta, 0);
    ctx.c.endDrag();
}

void setClipEnd(Context &ctx, const QString &clipId, double end)
{
    const Composition comp = ctx.view();
    const Clip *clip = findClip(comp, clipId);
    if (!clip || end <= clip->start)
        throw ToolError{QStringLiteral("The end must come after the clip's start.")};
    if (std::fabs(end - clip->end()) < 1e-9)
        return;
    ctx.c.beginDrag(QStringLiteral("trimEnd"), clipId);
    ctx.c.drag(end - clip->end(), 0, 0);
    ctx.c.endDrag();
}

} // namespace moga::mcp
