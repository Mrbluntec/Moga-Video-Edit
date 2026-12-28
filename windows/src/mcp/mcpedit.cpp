#include <QDir>
#include "motiontools.h"
#include "exporter.h"
#include "mcpinternal.h"
#include "motionmove.h"

#include "adjustments.h"
#include "editsession.h"
#include "fxcatalog.h"
#include "looks.h"
#include "trackrun.h"
#include "particles.h"
#include "levels.h"

#include <QFile>
#include <QJsonDocument>
#include <QFileInfo>
#include <QStandardPaths>
#include <QUrl>

#include <algorithm>

namespace moga::mcp {

namespace {

// The editor owns the session; the controller only hands out a const view of it. The tools drive the
// session with ids (the controller's own calls act on its selection), and endEdit() — a commit with
// nothing open — is the controller's public way to refresh its panels afterwards.
EditSession &mut(Context &x) { return const_cast<EditSession &>(x.c.session()); }
void refresh(Context &x) { x.c.endEdit(); }

QStringList withLinked(const Composition &comp, const QString &id)
{
    QStringList ids{id};
    const Clip *c = findClip(comp, id);
    if (c && c->linkId)
        for (const Clip &o : comp.clips)
            if (o.linkId == c->linkId && !ids.contains(o.id))
                ids << o.id;
    return ids;
}

// set_transform's animated framing: the zoom, a point to frame (focus_x / focus_y) and the X / Y moves, with the
// Mac tool's defaults (MCPTools.swift, "set_transform").
void setMoves(Context &x, const QString &id, const QJsonObject &a, QJsonArray &notApplied)
{
    EditSession &m = mut(x);
    const double length = findClip(x.view(), id)->duration;
    const auto transform = [&] { return findClip(x.view(), id)->raw.value("transform").toObject(); };
    const auto put = [&](const char *key, const QString &which, const QJsonObject &move) {
        if (!m.setMove({id}, which, move, length) && transform().value(which).toObject() != move)
            notApplied.append(QStringLiteral("%1: not changed (this clip has no picture to move, or its track is locked)")
                                  .arg(QLatin1String(key)));
    };
    const auto modeOf = [](const char *key, const QString &word) {
        if (word == QLatin1String("in") || word == QLatin1String("out") || word == QLatin1String("off"))
            return word;
        if (word == QLatin1String("in_out"))
            return QStringLiteral("inOut");
        throw ToolError{QStringLiteral("%1 is in, in_out, out or off.").arg(QLatin1String(key))};
    };
    // Where a move of `span` seconds sits in the clip; `start` is where it starts moving.
    const auto place = [length](QJsonObject move, double span, std::optional<double> start) {
        const QString mode = move.value("mode").toString();
        const bool out = mode == QLatin1String("out"), both = mode == QLatin1String("inOut");
        const double p1 = out ? 0 : start.value_or(0), p2 = out ? 0 : p1 + span;
        const double p3 = out ? start.value_or(length - span) : both ? std::max(p2, length - span) : length;
        move.insert("p1", p1);
        move.insert("p2", p2);
        move.insert("p3", p3);
        move.insert("p4", out ? p3 + span : length);
        return moves::fit(move, length);
    };
    const auto spanOf = [](const QJsonObject &move) {
        return move.value("mode").toString() == QLatin1String("out")
            ? move.value("p4").toDouble() - move.value("p3").toDouble()
            : move.value("p2").toDouble() - move.value("p1").toDouble();
    };
    const auto seconds = [&](const char *key, const QString &mode) -> std::optional<double> {
        if (const auto v = optNumber(a, key))
            return std::min(std::max(*v, 0.05), mode == QLatin1String("inOut") ? length / 2 : length);
        return std::nullopt;
    };

    const auto zoomFrom = optNumber(a, "zoom_from");
    const auto zoomSmooth = optBool(a, "zoom_smooth");
    if (const auto word = optString(a, "zoom")) {
        const QString mode = modeOf("zoom", *word);
        if (mode == QLatin1String("off")) {
            put("zoom", QStringLiteral("zoom"), {});
        } else {
            if (!a.contains(QLatin1String("scale")) && moves::scaleOf(transform()) <= 1.01)
                m.setClipProperty(id, ClipProperty::Scale, 2.0);
            QJsonObject move = moves::starter(mode, length);
            move = place(move, seconds("zoom_seconds", mode).value_or(spanOf(move)), optNumber(a, "zoom_start"));
            move.insert("smooth", zoomSmooth.value_or(true));
            if (zoomFrom && std::abs(*zoomFrom - 1) >= 1e-4)
                move.insert("from", std::clamp(*zoomFrom, 0.05, 10.0));
            put("zoom", QStringLiteral("zoom"), move);
        }
    } else if (QJsonObject move = transform().value("zoom").toObject(); !move.isEmpty() && (zoomFrom || zoomSmooth)) {
        if (zoomSmooth)
            move.insert("smooth", *zoomSmooth);
        if (zoomFrom && std::abs(*zoomFrom - 1) < 1e-4)
            move.remove("from");
        else if (zoomFrom)
            move.insert("from", std::clamp(*zoomFrom, 0.05, 10.0));
        put("zoom", QStringLiteral("zoom"), move);
    }

    // The offset that centres a point of the picture (0...1 across or down it).
    const auto focused = [&](double f) {
        return std::clamp(-(std::clamp(f, 0.0, 1.0) - 0.5) * moves::scaleOf(transform()), -5.0, 5.0);
    };
    for (const auto &[key, property] : {std::pair{"focus_x", ClipProperty::X}, {"focus_y", ClipProperty::Y}})
        if (const auto f = optNumber(a, key))
            if (!m.setClipProperty(id, property, focused(*f)) && m.clipProperty(id, property).toDouble() != focused(*f))
                notApplied.append(QStringLiteral("%1: not changed (animated: use set_keyframes)").arg(QLatin1String(key)));

    for (const QString &axis : {QStringLiteral("x"), QStringLiteral("y")}) {
        const QByteArray moveKey = axis.toLatin1() + "_move", fromKey = axis.toLatin1() + "_from",
                         focusKey = "from_focus_" + axis.toLatin1(), secondsKey = axis.toLatin1() + "_seconds",
                         startKey = axis.toLatin1() + "_start", smoothKey = axis.toLatin1() + "_smooth";
        const QString which = axis + QStringLiteral("Move");
        const QJsonObject existing = transform().value(which).toObject();
        std::optional<double> from = optNumber(a, fromKey.constData());
        if (const auto f = optNumber(a, focusKey.constData()))
            from = focused(*f);
        if (from)
            from = std::clamp(*from, -5.0, 5.0);
        const auto word = optString(a, moveKey.constData());
        const auto smooth = optBool(a, smoothKey.constData());
        const auto start = optNumber(a, startKey.constData());
        if (word || (from && existing.isEmpty())) {
            const QString mode = word ? modeOf(moveKey.constData(), *word) : QStringLiteral("in");
            if (mode == QLatin1String("off")) {
                put(moveKey.constData(), which, {});
                continue;
            }
            QJsonObject move = moves::starter(mode, length);
            // A starting offset on its own is a pan over the whole clip.
            move = place(move, seconds(secondsKey.constData(), mode).value_or(word ? spanOf(move) : length), start);
            move.insert("from", from.value_or(existing.value("from").toDouble()));
            move.insert("smooth", smooth.value_or(existing.value("smooth").toBool(true)));
            put(moveKey.constData(), which, move);
            continue;
        }
        const auto span = seconds(secondsKey.constData(), existing.value("mode").toString());
        if (existing.isEmpty() || !(from || smooth || start || span))
            continue;
        QJsonObject move = existing;
        if (span || start) {
            const bool out = move.value("mode").toString() == QLatin1String("out");
            move = place(move, span.value_or(spanOf(move)),
                         start || out ? start : std::optional<double>(move.value("p1").toDouble()));
        }
        if (from)
            move.insert("from", *from);
        if (smooth)
            move.insert("smooth", *smooth);
        put(moveKey.constData(), which, move);
    }
}

QStringList requireClips(Context &x, const QStringList &ids, const char *what = "clip_ids")
{
    const Composition comp = x.view();
    if (ids.isEmpty())
        throw ToolError{QStringLiteral("%1 is needed.").arg(QLatin1String(what))};
    for (const QString &id : ids)
        if (!findClip(comp, id))
            throw ToolError{QStringLiteral("%1 is not a clip of the open composition.").arg(id)};
    return ids;
}

QJsonObject clipsResult(Context &x, const QStringList &ids, QJsonArray notApplied = {})
{
    const Composition comp = x.view();
    QJsonArray clips;
    for (const QString &id : ids)
        if (const Clip *c = findClip(comp, id))
            clips.append(clipJson(x, comp, *c));
    QJsonObject o{{"clips", clips}};
    if (!notApplied.isEmpty())
        o.insert("not_applied", notApplied);
    return ok(o);
}

QVariantList rgba(const QColor &c) { return {c.redF(), c.greenF(), c.blueF(), c.alphaF()}; }

QStringList kindTracks(const Composition &comp, bool video)
{
    QStringList out;
    for (const Track &t : video ? comp.videoTracks : comp.audioTracks)
        out << t.id;
    return out;
}

double trackEnd(const Composition &comp, const QString &trackId)
{
    double end = 0;
    for (const Clip &c : comp.clips)
        if (c.trackId == trackId)
            end = std::max(end, c.end());
    return end;
}

// The instance of effect `kind` on a clip (the id the session wants is upper case), or empty.
QString effectInstance(const Clip &clip, const QString &kind)
{
    QString found;
    for (const QJsonValue &v : clip.raw.value("fx").toArray())
        if (v.toObject().value("kind").toString() == kind)
            found = v.toObject().value("id").toString().toUpper();
    return found;
}

// A keyframe track of the session: x, y, scale, rotation, opacity, exposure ... or an effect control
// written as fx.<kind>.<control> (the id of the instance is looked up).
QString resolveTrackName(const Clip &clip, const QString &property)
{
    if (property.startsWith(QLatin1String("fx:")) || property.startsWith(QLatin1String("fx."))) {
        const QString rest = property.mid(3);
        const QString kind = rest.section('.', 0, 0), control = rest.section('.', 1);
        const QString instance = effectInstance(clip, kind);
        if (!instance.isEmpty() && !control.isEmpty())
            return QStringLiteral("fx.%1.%2").arg(instance, control);
        return property.startsWith(QLatin1String("fx.")) ? property : QString();
    }
    return property;
}

// One entry of a keyframes list. `percent`: the units of set_effects (x, y, scale, opacity in percent).
QJsonObject applyKeyframe(Context &x, const QString &clipId, const QJsonObject &item, bool percent)
{
    QJsonObject result{{"property", item.value("property")}};
    try {
        const Composition comp = x.view();
        const Clip *clip = findClip(comp, clipId);
        const QString property = item.value("property").toString();
        if (property.isEmpty())
            throw ToolError{QStringLiteral("property is needed.")};
        const QString track = resolveTrackName(*clip, property);
        if (track.isEmpty())
            throw ToolError{QStringLiteral("%1 is not an effect added to this clip.").arg(property)};
        // posZ / rotX / rotY and the camera and light tracks (cam.*, light.*) are keyframed and
        // rendered: only anchorZ and the 3D material tracks (3d.*) stay out.
        static const QStringList unsupported3d{"anchorZ"};
        if (unsupported3d.contains(property) || property.startsWith(QLatin1String("3d."))
            || property.startsWith(QLatin1String("camera")))
            throw ToolError{QStringLiteral("not supported on Windows yet: 3D properties")};
        if (!EditSession::isAnimatable(track) && !track.startsWith(QLatin1String("fx.")) && !track.startsWith(QLatin1String("stylize."))
            && !moga::adjust::tracks().contains(track))
            throw ToolError{QStringLiteral("%1 can't be keyframed on Windows yet.").arg(property)};
        EditSession &m = mut(x);
        if (item.value("clear").toBool()) {
            for (const QJsonValue &k : m.keyframes(clipId, track))
                m.removeKeyframe(clipId, track, clip->start + k.toObject().value("t").toDouble());
            result.insert("ok", true);
            return result;
        }
        const auto time = optNumber(item, "time", -1.0e6, 1.0e6);
        if (!time)
            throw ToolError{QStringLiteral("time is needed.")};
        const double at = *time;
        if (item.value("remove").toBool()) {
            result.insert("ok", m.removeKeyframe(clipId, track, at));
            return result;
        }
        double value = number(item, "value", 0, -1.0e6, 1.0e6);
        if (!item.contains("value"))
            throw ToolError{QStringLiteral("value is needed.")};
        if (percent && (property == "x" || property == "y" || property == "scale" || property == "opacity"))
            value /= 100;
        bool done = m.setKeyframe(clipId, track, at, value);
        const QString ease = item.value("ease").toString();
        if (done && !ease.isEmpty())
            done = m.setKeyframeEase(clipId, track, at, ease) || done;
        result.insert("ok", done);
        if (!done)
            result.insert("error", QStringLiteral("The key was not set (value out of range or clip locked)."));
    } catch (const ToolError &e) {
        result.insert("ok", false);
        result.insert("error", e.message);
    }
    return result;
}

QJsonArray applyKeyframes(Context &x, const QString &clipId, const QJsonArray &items, bool percent)
{
    QJsonArray results;
    for (const QJsonValue &v : items.size() > 2000 ? QJsonArray() : items)
        results.append(applyKeyframe(x, clipId, v.toObject(), percent));
    if (items.size() > 2000)
        throw ToolError{QStringLiteral("Too many keyframes in one call (max 2000).")};
    refresh(x);
    return results;
}

const QStringList &matteModes()
{
    static const QStringList modes{"alpha", "alphaInverted", "luma", "lumaInverted"};
    return modes;
}

} // namespace

void registerEdit(Registry &r, Context &ctx)
{
    Context *x = &ctx;

    // --- Media ---------------------------------------------------------------------------------------
    r.sync.insert("import_media", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList paths = stringList(a, "paths", 1000);
        if (paths.isEmpty())
            throw ToolError{QStringLiteral("paths is needed.")};
        QList<QUrl> urls;
        QJsonArray missing;
        QStringList before;
        for (const MediaAsset &asset : x->s().project().assets)
            before << asset.id;
        for (const QString &path : paths) {
            const QFileInfo item(path);
            if (item.isDir()) {
                if (!x->c.linkFolder(QUrl::fromLocalFile(item.absoluteFilePath())))
                    missing.append(path);
            } else if (item.isFile()) {
                urls.append(QUrl::fromLocalFile(item.absoluteFilePath()));
            } else {
                missing.append(path);
            }
        }
        if (!urls.isEmpty())
            x->c.importUrls(urls);
        QJsonArray imported;
        for (const MediaAsset &asset : x->s().project().assets)
            if (!before.contains(asset.id))
                imported.append(QJsonObject{{"id", asset.id}, {"name", asset.name}, {"kind", asset.kind}, {"duration", asset.duration}});
        QJsonObject o{{"imported", imported}, {"status", x->c.status()}};
        if (!missing.isEmpty())
            o.insert("not_found", missing);
        return ok(o);
    });

    r.sync.insert("remove_media", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList folders = stringList(a, "folders");
        QStringList ids = stringList(a, "asset_ids");
        if (ids.isEmpty() && folders.isEmpty())
            throw ToolError{QStringLiteral("Supply asset_ids or linked folders.")};
        const auto linked = x->c.linkedFolders();
        for (const auto &folder : folders) {
            if (std::none_of(linked.cbegin(), linked.cend(), [&folder](const QVariant &entry) {
                    return QDir::cleanPath(QDir::fromNativeSeparators(folder)).compare(
                        entry.toMap().value("path").toString(), Qt::CaseInsensitive) == 0;
                }))
                throw ToolError{QStringLiteral("No linked folder at %1.").arg(folder)};
        }
        for (const auto &asset : x->s().project().assets) {
            const auto root = x->c.mediaFolderFor(asset);
            if (std::any_of(folders.cbegin(), folders.cend(), [&root](const QString &folder) {
                    return root.compare(QDir::cleanPath(QDir::fromNativeSeparators(folder)), Qt::CaseInsensitive) == 0;
                }))
                ids.append(asset.id);
        }
        ids.removeDuplicates();
        for (const QString &id : ids)
            if (!x->s().project().asset(id))
                throw ToolError{QStringLiteral("%1 is not a library item.").arg(id)};
        const int used = x->c.clipsUsing(ids);
        if (used > 0 && !a.value("remove_clips").toBool())
            throw ToolError{QStringLiteral("%1 clip(s) use these items: pass remove_clips: true to delete them too.").arg(used)};
        for (const QString &folder : folders)
            x->c.removeFolder(folder);
        if (!ids.isEmpty())
            x->c.removeAssets(ids);
        return ok({{"removed", ids.size()}, {"clips_removed", used}, {"folders_removed", folders.size()}});
    });

    r.sync.insert("relink_media", [x](const QJsonObject &a) -> QJsonValue {
        if (const auto folder = optString(a, "folder")) {
            if (!x->c.relinkFolder(*folder, QUrl::fromLocalFile(requiredString(a, "path"))))
                throw ToolError{x->c.status()};
            return ok();
        }
        const QString id = requiredString(a, "asset_id"), path = requiredString(a, "path");
        if (!x->s().project().asset(id))
            throw ToolError{QStringLiteral("%1 is not a library item.").arg(id)};
        if (!QFileInfo::exists(path))
            throw ToolError{QStringLiteral("%1 doesn't exist.").arg(path)};
        if (!x->c.relinkAsset(id, QUrl::fromLocalFile(path)))
            throw ToolError{x->c.status()};
        return ok();
    });

    // --- Clips ---------------------------------------------------------------------------------------
    r.sync.insert("add_clip", [x](const QJsonObject &a) -> QJsonValue {
        const QString assetId = requiredString(a, "asset_id");
        const MediaAsset *asset = x->s().project().asset(assetId);
        if (!asset)
            throw ToolError{QStringLiteral("%1 is not a library item.").arg(assetId)};
        const Composition comp = x->view();
        QString trackId;
        if (const auto label = optString(a, "track")) {
            trackId = resolveTrack(comp, *label);
            if (trackId.isEmpty())
                throw ToolError{QStringLiteral("%1 is not a track.").arg(*label)};
        }
        const bool audio = asset->kind == QLatin1String("audio");
        const QString defaultTrack = !trackId.isEmpty() ? trackId
            : (audio ? (comp.audioTracks.isEmpty() ? QString() : comp.audioTracks.first().id)
                     : (comp.videoTracks.isEmpty() ? QString() : comp.videoTracks.first().id));
        const double start = number(a, "start", defaultTrack.isEmpty() ? 0 : trackEnd(comp, defaultTrack), 0, 1.0e6);
        const auto sourceStart = optNumber(a, "source_start", 0, 1.0e6);
        const auto duration = optNumber(a, "duration", 0.01, 1.0e6);
        const QStringList before = clipIds(comp);
        const QString id = mut(*x).addClip(assetId, trackId, start, sourceStart, duration);
        if (id.isEmpty())
            throw ToolError{QStringLiteral("The clip could not be added (locked or wrong kind of track, or media offline).")};
        refresh(*x);
        return clipsResult(*x, newClipIds(before, x->view()));
    });

    // A real 3D solid in the library and, by default, on the timeline as a 3D layer (Mac MCPExtras
    // add_primitive): the .moga3d file names the shape and the colour; the CPU renderer draws it.
    r.sync.insert("add_primitive", [x](const QJsonObject &a) -> QJsonValue {
        const QString shape = optString(a, "shape").value_or(QString()).trimmed().toLower();
        static const QStringList shapes{"cube", "sphere", "cylinder", "cone", "torus", "capsule", "pyramid"};
        if (!shapes.contains(shape))
            throw ToolError{QStringLiteral("shape is one of: cube, sphere, cylinder, cone, torus, capsule, pyramid.")};
        QString hex = optString(a, "color").value_or(QStringLiteral("CCCCCC")).trimmed();
        if (hex.startsWith(QLatin1Char('#')))
            hex.remove(0, 1);
        hex = hex.toUpper();
        bool hexOk = hex.size() == 6;
        for (const QChar c : hex)
            hexOk = hexOk && (c.isDigit() || (c >= QLatin1Char('A') && c <= QLatin1Char('F')));
        if (!hexOk)
            throw ToolError{QStringLiteral("color is a 6-digit hex like D63A2F.")};
        const QString folder = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation)
            + QStringLiteral("/Primitives");
        if (!QDir().mkpath(folder))
            throw ToolError{QStringLiteral("Couldn't make the Primitives folder.")};
        const QString path = folder + QLatin1Char('/') + shape + QLatin1Char('-') + hex + QStringLiteral(".moga3d");
        QFile file(path);
        if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate))
            throw ToolError{QStringLiteral("Couldn't write %1.").arg(path)};
        file.write(QJsonDocument(QJsonObject{{"shape", shape}, {"color", hex}}).toJson(QJsonDocument::Compact));
        file.close();
        QStringList before;
        for (const MediaAsset &asset : x->s().project().assets)
            before << asset.id;
        x->c.importUrls({QUrl::fromLocalFile(path)});
        QString assetId;
        for (const MediaAsset &asset : x->s().project().assets)
            if (!before.contains(asset.id)) {
                assetId = asset.id;
                break;
            }
        if (assetId.isEmpty())
            throw ToolError{QStringLiteral("Couldn't add the primitive to the library.")};
        if (!a.value("add_to_timeline").toBool(true))
            return ok({{"asset_id", assetId}});
        const Composition comp = x->view();
        QString trackId;
        if (const auto label = optString(a, "track")) {
            trackId = resolveTrack(comp, *label);
            if (trackId.isEmpty())
                throw ToolError{QStringLiteral("%1 is not a track.").arg(*label)};
        }
        const QString defaultTrack = !trackId.isEmpty() ? trackId
            : (comp.videoTracks.isEmpty() ? QString() : comp.videoTracks.first().id);
        const double start = number(a, "start", defaultTrack.isEmpty() ? 0 : trackEnd(comp, defaultTrack), 0, 1.0e6);
        const double duration = number(a, "duration", 5, 0.01, 1.0e6);
        const QString id = mut(*x).addClip(assetId, trackId, start, std::nullopt, duration);
        if (id.isEmpty())
            throw ToolError{QStringLiteral("The primitive could not be added to the timeline.")};
        mut(*x).set3D(id, true);
        refresh(*x);
        return ok({{"asset_id", assetId}, {"clip_id", id}});
    });

    r.sync.insert("add_title", [x](const QJsonObject &a) -> QJsonValue {
        const QString text = requiredString(a, "text");
        const Composition comp = x->view();
        QString trackId;
        if (const auto label = optString(a, "track")) {
            trackId = resolveTrack(comp, *label);
            if (trackId.isEmpty())
                throw ToolError{QStringLiteral("%1 is not a track.").arg(*label)};
        }
        const QString id = mut(*x).addTitle(text, number(a, "start", 0, 0, 1.0e6), number(a, "duration", 3, 0.01, 1.0e6), trackId);
        if (id.isEmpty())
            throw ToolError{QStringLiteral("The title could not be added.")};
        refresh(*x);
        return clipsResult(*x, {id});
    });

    r.sync.insert("add_solid", [x](const QJsonObject &a) -> QJsonValue {
        const QColor color = hexColor(optString(a, "color").value_or(QStringLiteral("#000000")));
        const double start = number(a, "start", 0, 0, 1.0e6), duration = number(a, "duration", 3, 0.01, 1.0e6);
        const Composition comp = x->view();
        QString trackId;
        if (const auto label = optString(a, "track")) {
            trackId = resolveTrack(comp, *label);
            if (trackId.isEmpty())
                throw ToolError{QStringLiteral("%1 is not a track.").arg(*label)};
        }
        EditSession &m = mut(*x);
        QString id;
        QJsonArray notApplied;
        if (a.contains("particles")) {
            const QJsonObject p = object(a, "particles");
            const QString preset = p.value("preset").toString(QStringLiteral("sparks"));
            if (!particles::isPreset(preset))
                throw ToolError{QStringLiteral("preset is one of: %1.").arg(particles::presets().join(", "))};
            id = m.addParticles(start, preset);
        } else if (a.contains("shape")) {
            id = m.addShape(start, object(a, "shape").value("kind").toString(QStringLiteral("rectangle")));
        } else {
            id = m.addSolid(start, Rgba{color.redF(), color.greenF(), color.blueF(), 1}, duration, trackId);
        }
        if (id.isEmpty())
            throw ToolError{QStringLiteral("The solid could not be added.")};
        if (a.contains("particles") || a.contains("shape")) {
            m.setClipProperty(id, ClipProperty::Color, rgba(color));
            setClipEnd(*x, id, start + duration);
            if (!trackId.isEmpty())
                placeClip(*x, id, std::nullopt, trackId);
        }
        refresh(*x);
        return clipsResult(*x, {id}, notApplied);
    });

    r.sync.insert("set_solid_color", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        if (!mut(*x).setClipProperty(id, ClipProperty::Color, rgba(hexColor(requiredString(a, "color")))))
            throw ToolError{QStringLiteral("That clip has no colour of its own (only solids do).")};
        refresh(*x);
        return clipsResult(*x, {id});
    });

    r.sync.insert("move_clip", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const double start = number(a, "start", 0, 0, 1.0e6);
        const Composition comp = x->view();
        const Clip *clip = findClip(comp, id);
        int deltaTrack = 0;
        if (const auto label = optString(a, "track")) {
            const QString target = resolveTrack(comp, *label);
            if (target.isEmpty())
                throw ToolError{QStringLiteral("%1 is not a track.").arg(*label)};
            const bool video = clip->kind != QLatin1String("audio");
            const QStringList list = kindTracks(comp, video);
            if (!list.contains(target))
                throw ToolError{QStringLiteral("A clip can only move to a track of its own kind.")};
            deltaTrack = int(list.indexOf(target) - list.indexOf(clip->trackId));
        }
        if (!mut(*x).moveClips(withLinked(comp, id), start - clip->start, deltaTrack))
            throw ToolError{QStringLiteral("The clip could not move there (locked track).")};
        refresh(*x);
        return clipsResult(*x, withLinked(x->view(), id));
    });

    r.sync.insert("trim_clip", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const auto start = optNumber(a, "start", 0, 1.0e6), end = optNumber(a, "end", 0, 1.0e6);
        if (!start && !end)
            throw ToolError{QStringLiteral("Give start and/or end.")};
        EditSession &m = mut(*x);
        if (start && !m.trimStart(id, *start))
            throw ToolError{QStringLiteral("The start edge could not move there.")};
        if (end && !m.trimEnd(id, *end))
            throw ToolError{QStringLiteral("The end edge could not move there.")};
        refresh(*x);
        return clipsResult(*x, withLinked(x->view(), id));
    });

    r.sync.insert("split_clip", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const double at = number(a, "at", 0, 0, 1.0e6);
        const Composition comp = x->view();
        const Clip *c = findClip(comp, id);
        if (at <= c->start || at >= c->end())
            throw ToolError{QStringLiteral("at must be inside the clip (%1 ... %2).").arg(c->start).arg(c->end())};
        const QStringList created = mut(*x).splitAt(at, withLinked(comp, id));
        if (created.isEmpty())
            throw ToolError{QStringLiteral("The clip could not be split.")};
        refresh(*x);
        return clipsResult(*x, created);
    });

    r.sync.insert("delete_clips", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = requireClips(*x, stringList(a, "clip_ids"));
        const Composition comp = x->view();
        QStringList all;
        for (const QString &id : ids)
            for (const QString &l : withLinked(comp, id))
                if (!all.contains(l))
                    all << l;
        x->c.clearSelection();
        if (!mut(*x).deleteClips(all, a.value("ripple").toBool()))
            throw ToolError{QStringLiteral("Nothing was deleted (locked track).")};
        refresh(*x);
        return ok({{"deleted", all.size()}});
    });

    r.sync.insert("duplicate_clip", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const Composition comp = x->view();
        const Clip *c = findClip(comp, id);
        const double start = number(a, "start", c->end(), 0, 1.0e6);
        const double offset = start - c->start;
        EditSession &m = mut(*x);
        const QStringList copies = m.duplicate(withLinked(comp, id));
        if (copies.isEmpty())
            throw ToolError{QStringLiteral("The clip could not be duplicated.")};
        // The session puts the copy after the original; move it where it was asked.
        const Composition now = x->view();
        const Clip *first = findClip(now, copies.first());
        if (first && std::fabs(first->start - (c->start + offset)) > 1e-6)
            m.moveClips(copies, c->start + offset - first->start, 0);
        refresh(*x);
        return clipsResult(*x, copies);
    });

    r.sync.insert("set_speed", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const double speed = number(a, "speed", 1, 0.05, 100);
        if (!mut(*x).setClipProperty(id, ClipProperty::Speed, speed))
            throw ToolError{QStringLiteral("The speed was not changed (locked, or the clip is a title or solid).")};
        refresh(*x);
        return clipsResult(*x, withLinked(x->view(), id));
    });

    r.sync.insert("set_speed_ramp", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        EditSession &m = mut(*x);
        if (a.value("remove").toBool()) {
            if (!m.removeRamp(id))
                throw ToolError{QStringLiteral("That clip has no ramp.")};
            refresh(*x);
            return clipsResult(*x, withLinked(x->view(), id));
        }
        const Composition comp = x->view();
        const Clip *c = findClip(comp, id);
        const double footage = c->duration * c->speed; // seconds of the file the clip plays
        const double around = number(a, "around", 1, 0.05, 100), speed = number(a, "speed", 1, 0.05, 100);
        const double ease = number(a, "ease", 0.4, 0, 1000);
        const auto frac = [&](double t) { return std::clamp((t - c->sourceStart) / footage, 0.0, 1.0); };
        const double from = number(a, "from", c->sourceStart, 0, 1.0e6), to = number(a, "to", c->sourceStart + footage, 0, 1.0e6);
        if (to <= from)
            throw ToolError{QStringLiteral("to must come after from.")};
        const double inEnd = frac(from), inStart = from <= c->sourceStart ? inEnd : frac(from - ease);
        const double outStart = frac(to), outEnd = to >= c->sourceStart + footage ? outStart : frac(to + ease);
        if (!m.setRamp(id, inStart, inEnd, outStart, outEnd, around * 100, speed * 100, around * 100))
            throw ToolError{QStringLiteral("The ramp could not be set (locked, or the clip is not footage).")};
        refresh(*x);
        return clipsResult(*x, withLinked(x->view(), id));
    });

    r.sync.insert("set_transition", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const QString kind = requiredString(a, "kind");
        EditSession &m = mut(*x);
        if (kind == QLatin1String("none")) {
            m.removeTransition(id);
        } else {
            if (!EditSession::isTransitionKind(kind))
                throw ToolError{QStringLiteral("%1 is not a transition: see list_transitions (or use none).").arg(kind)};
            if (!m.setTransition(id, kind, number(a, "duration", 0.5, 0.05, 30)))
                throw ToolError{QStringLiteral("The transition could not be set.")};
        }
        refresh(*x);
        return clipsResult(*x, {id});
    });

    r.sync.insert("set_matte", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const QString matte = optString(a, "matte_clip_id").value_or(QString());
        const QString mode = optString(a, "mode").value_or(QStringLiteral("alpha"));
        if (!matteModes().contains(mode))
            throw ToolError{QStringLiteral("mode is one of: %1.").arg(matteModes().join(", "))};
        if (!matte.isEmpty())
            requireClips(*x, {matte}, "matte_clip_id");
        if (!mut(*x).setMatte(id, matte, mode))
            throw ToolError{QStringLiteral("The matte could not be set: it must be a visual clip on a track behind this one.")};
        refresh(*x);
        return clipsResult(*x, {id});
    });

    // --- Timeline operations (EditorModel's freeze, reverse, align, gaps, paste properties...) --------------
    r.sync.insert("set_parent", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const QString parent = optString(a, "parent_id").value_or(QString()).trimmed();
        if (!parent.isEmpty()) {
            if (parent == id)
                throw ToolError{QStringLiteral("A clip cannot be its own parent.")};
            requireClips(*x, {parent}, "parent_id");
            // A parent is never a descendant of its child: that would be a loop.
            QSet<QString> seen;
            for (QString up = parent; !up.isEmpty() && !seen.contains(up); up = mut(*x).parentOf(up)) {
                if (up == id)
                    throw ToolError{QStringLiteral("%1 is already an ancestor of %2; that would be a loop.").arg(id, parent)};
                seen.insert(up);
            }
        }
        const EditSession &m = x->s();
        if (m.parentOf(id) == parent)
            return clipsResult(*x, {id}); // nothing to change
        if (!mut(*x).setParent(id, parent))
            throw ToolError{QStringLiteral("The parent could not be set: it must be a visual clip on a lower video track, and the clip's track unlocked.")};
        refresh(*x);
        return clipsResult(*x, {id});
    });

    r.sync.insert("freeze_frame", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const Composition comp = x->view();
        const Clip *c = findClip(comp, id);
        if (c->kind != QLatin1String("video") || c->raw.value("freeze").toBool())
            throw ToolError{QStringLiteral("Freeze frames are made from a video clip.")};
        const auto at = optNumber(a, "at", 0, 1.0e6);
        if (at && !(*at > c->start && *at < c->end()))
            throw ToolError{QStringLiteral("at has to be inside the clip (%1…%2).").arg(c->start).arg(c->end())};
        const double hold = number(a, "seconds", 2, 0, 3600);
        const QString made = mut(*x).freezeFrame(id, at, hold);
        if (made.isEmpty())
            throw ToolError{QStringLiteral("The frame could not be frozen there (locked track, or at is not inside the clip).")};
        refresh(*x);
        return clipsResult(*x, {made});
    });

    r.sync.insert("reverse_clip", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const QStringList changed = mut(*x).reverseClip(id);
        if (changed.isEmpty())
            throw ToolError{QStringLiteral("Only video and sound from a file can be reversed (not on a locked track).")};
        refresh(*x);
        return clipsResult(*x, changed);
    });

    r.sync.insert("detach_audio", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const QStringList group = withLinked(x->view(), id);
        if (!mut(*x).detachAudio(id))
            throw ToolError{QStringLiteral("That clip isn't linked to anything.")};
        refresh(*x);
        return clipsResult(*x, group);
    });

    r.sync.insert("align_clips", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = requireClips(*x, stringList(a, "clip_ids"));
        QString alignment = requiredString(a, "alignment").toLower();
        if (alignment == "centerh") alignment = "center_h";
        else if (alignment == "centerv") alignment = "center_v";
        else if (alignment == "center" || alignment == "centerboth") alignment = "center_frame";
        static const QStringList known{"left", "center_h", "right", "top", "center_v", "bottom", "center_frame"};
        if (!known.contains(alignment))
            throw ToolError{QStringLiteral("alignment is left, center_h, right, top, center_v, bottom or center_frame.")};
        mut(*x).alignClips(ids, alignment, optBool(a, "to_safe_margin").value_or(false), x->c.playhead());
        refresh(*x);
        return clipsResult(*x, ids);
    });

    r.sync.insert("distribute_clips", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = stringList(a, "clip_ids");
        if (ids.size() < 3)
            throw ToolError{QStringLiteral("distribute_clips needs at least 3 clip_ids.")};
        requireClips(*x, ids);
        const QString axis = requiredString(a, "axis").toLower();
        if (axis != "horizontal" && axis != "h" && axis != "x" && axis != "vertical" && axis != "v" && axis != "y")
            throw ToolError{QStringLiteral("axis is horizontal or vertical.")};
        mut(*x).distributeClips(ids, axis == "horizontal" || axis == "h" || axis == "x", x->c.playhead());
        refresh(*x);
        return clipsResult(*x, ids);
    });

    r.sync.insert("close_gaps", [x](const QJsonObject &a) -> QJsonValue {
        const Composition comp = x->view();
        QStringList tracks;
        for (const QString &label : stringList(a, "tracks")) {
            const QString id = resolveTrack(comp, label);
            if (id.isEmpty())
                throw ToolError{QStringLiteral("%1 is not a track (V1, A1…).").arg(label)};
            tracks << id;
        }
        const auto at = optNumber(a, "at", 0, 1.0e6);
        if (at && tracks.size() != 1)
            throw ToolError{QStringLiteral("Give one track with a gap at that time.")};
        QStringList trackIds = tracks;
        if (trackIds.isEmpty())
            for (const QList<Track> *list : {&comp.videoTracks, &comp.audioTracks})
                for (const Track &t : *list)
                    trackIds << t.id;
        QList<std::pair<QString, double>> before;
        for (const Clip &c : comp.clips)
            before.append({c.id, c.start});
        if (!mut(*x).closeGaps(tracks, at) && at)
            throw ToolError{QStringLiteral("Give one track with a gap at that time.")};
        refresh(*x);
        bool changed = false;
        const Composition now = x->view();
        for (const auto &[id, start] : before)
            if (const Clip *c = findClip(now, id); c && std::fabs(c->start - start) > 1e-9)
                changed = true;
        return ok({{"changed", changed}, {"duration", now.duration()}});
    });

    r.sync.insert("ripple_trim", [x](const QJsonObject &a) -> QJsonValue {
        const QString side = requiredString(a, "side");
        if (side != "start" && side != "end")
            throw ToolError{QStringLiteral("side is start or end.")};
        x->c.pause();
        if (const auto t = optNumber(a, "time", 0, 1.0e6))
            x->c.setPlayhead(*t);
        const double time = x->c.playhead();
        const double before = x->view().duration();
        const double removed = mut(*x).rippleTrim(time, side == "start", x->c.selection());
        if (!(removed > 0))
            throw ToolError{QStringLiteral("Nothing to trim there.")};
        refresh(*x);
        if (side == "start")
            x->c.setPlayhead(time - removed);
        return ok({{"duration", x->view().duration()}, {"removed_seconds", before - x->view().duration()},
                   {"playhead", x->c.playhead()}});
    });

    r.sync.insert("copy_properties", [x](const QJsonObject &a) -> QJsonValue {
        const QString from = requireClips(*x, {requiredString(a, "from_clip_id")}, "from_clip_id").first();
        const QStringList to = requireClips(*x, stringList(a, "to_clip_ids"), "to_clip_ids");
        const QString only = optString(a, "only").value_or(QStringLiteral("all"));
        if (only != "all" && only != "grade")
            throw ToolError{QStringLiteral("only is all or grade.")};
        const Clip *source = findClip(x->view(), from);
        if (only == "grade" && source->kind != QLatin1String("video") && source->kind != QLatin1String("image"))
            throw ToolError{QStringLiteral("Only video and photos have a colour grade.")};
        mut(*x).copyProperties(from, to, only == "grade");
        refresh(*x);
        return ok({{"pasted_to", QJsonArray::fromStringList(to)}});
    });

    r.sync.insert("even_out_levels", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList wanted = stringList(a, "clip_ids");
        if (!wanted.isEmpty())
            requireClips(*x, wanted);
        const bool matchOutput = optBool(a, "match_output").value_or(false);
        const Composition comp = x->view();
        struct Measured {
            QString id;
            double level, peak, track;
        };
        QList<Measured> measured;
        for (const Clip &c : comp.clips) {
            if (c.kind != QLatin1String("audio") || (!wanted.isEmpty() && !wanted.contains(c.id)) || !c.assetId)
                continue;
            const Track *track = nullptr;
            for (const Track &t : comp.audioTracks)
                if (t.id == c.trackId)
                    track = &t;
            if (!track || track->locked)
                continue;
            const MediaAsset *asset = x->s().project().asset(*c.assetId);
            if (!asset || asset->isOffline())
                continue;
            // A reversed clip's start is measured from the end of the file: the stretch it plays is mirrored back.
            const double length = c.duration * (c.speed > 0 ? c.speed : 1);
            const double fileFrom = c.raw.value("reversed").toBool() ? asset->duration - c.sourceStart - length : c.sourceStart;
            const SoundLevel level = measureSoundLevel(asset->resolvedPath, fileFrom, length);
            if (!level.valid)
                continue;
            measured.append({c.id, level.typicalDb, level.peakDb, matchOutput ? track->gainDB : 0.0});
        }
        if (measured.isEmpty())
            throw ToolError{QStringLiteral("No audio with a measurable level.")};
        double target = -20;
        if (matchOutput) {
            QList<double> outputs;
            for (const Measured &m : measured) {
                const Clip *c = findClip(comp, m.id);
                outputs << m.level + c->gainDB + m.track;
            }
            std::sort(outputs.begin(), outputs.end());
            const qsizetype n = outputs.size();
            target = n % 2 == 1 ? outputs[n / 2] : (outputs[n / 2 - 1] + outputs[n / 2]) / 2;
        }
        QHash<QString, double> gains;
        QJsonObject report;
        for (const Measured &m : measured) {
            double g = target - m.level - m.track;
            if (matchOutput)
                g = std::min(g, -1 - m.peak - m.track);
            g = std::clamp(std::round(g * 10) / 10, -24.0, 12.0);
            gains.insert(m.id, g);
            report.insert(m.id, g);
        }
        mut(*x).setGains(gains);
        refresh(*x);
        return ok({{"gain_db", report}});
    });

    r.sync.insert("make_proxies", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = stringList(a, "asset_ids");
        for (const QString &id : ids)
            if (!x->s().project().asset(id))
                throw ToolError{QStringLiteral("%1 is not a library item.").arg(id)};
        if (x->c.proxiesBusy())
            return ok({{"started", false}, {"status", QStringLiteral("Proxies are already being made.")}});
        int wanted = 0;
        for (const MediaAsset &asset : x->s().project().assets)
            if (asset.kind == QLatin1String("video") && (ids.isEmpty() || ids.contains(asset.id)) && !x->c.hasProxy(asset.id))
                ++wanted;
        x->c.makeProxies(ids);
        return ok({{"started", x->c.proxiesBusy()}, {"videos_without_proxy", wanted},
                   {"note", QStringLiteral("Made in the background at 640 px (width is fixed on Windows); read the proxies from the progress in the app.")},
                   {"status", x->c.status()}});
    });

    // --- Tracking (point target, camera analysis, stabilize / attach) -----------------------------------
    const auto videoClip = [](Context &c, const QJsonObject &a, const QString &what) {
        const QString id = requireClips(c, {requiredString(a, "clip_id")}, "clip_id").first();
        const Clip *clip = findClip(c.view(), id);
        if (!clip || clip->kind != QLatin1String("video"))
            throw ToolError{what};
        return id;
    };
    r.sync.insert("set_track_target", [x, videoClip](const QJsonObject &a) -> QJsonValue {
        const QString id = videoClip(*x, a, QStringLiteral("Only a video clip can be tracked."));
        if (!a.contains("x") || !a.contains("y"))
            throw ToolError{QStringLiteral("x and y are needed.")};
        const double tx = number(a, "x", 0.5), ty = number(a, "y", 0.5), size = number(a, "size", 0.12);
        mut(*x).setTrackTarget(id, tx, ty, size);
        refresh(*x);
        const QJsonObject t = x->s().trackData(id);
        if (t.isEmpty())
            throw ToolError{QStringLiteral("The target could not be set: the clip's track is locked.")};
        const auto r3 = [](double v) { return std::round(v * 1000) / 1000; };
        return QJsonObject{{"target", QJsonObject{{"x", r3(t.value("x").toDouble())}, {"y", r3(t.value("y").toDouble())},
                                                  {"size", r3(t.value("size").toDouble())}}}};
    });
    r.sync.insert("track_point", [x, videoClip](const QJsonObject &a) -> QJsonValue {
        const QString id = videoClip(*x, a, QStringLiteral("Only a video clip can be tracked."));
        QString error;
        const QString note = tracking::trackPoint(mut(*x), id, std::nullopt, 0, -1, &error);
        refresh(*x);
        if (note.isEmpty())
            throw ToolError{error};
        return note;
    });
    r.sync.insert("analyze_camera", [x, videoClip](const QJsonObject &a) -> QJsonValue {
        const QString id = videoClip(*x, a, QStringLiteral("Only a video clip has a camera to measure."));
        QString error;
        const QString note = tracking::trackPlanar(mut(*x), id, 0, -1, &error);
        refresh(*x);
        if (note.isEmpty())
            throw ToolError{error};
        return note;
    });
    r.sync.insert("apply_camera_track", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const QJsonObject t = x->s().trackData(id);
        if (t.value("samples").toArray().size() < 2)
            throw ToolError{QStringLiteral("That clip isn't analysed yet: run analyze_camera on it first.")};
        const bool stabilize = optBool(a, "stabilize").value_or(true);
        const QStringList targets = stringList(a, "clip_ids");
        if (!stabilize && targets.isEmpty())
            throw ToolError{QStringLiteral("Give the clips to attach the movement to, or stabilize the analysed clip.")};
        for (const QString &c : targets)
            requireClips(*x, {c}, "clip_ids");
        const int done = mut(*x).applyTrack(id, targets, stabilize);
        refresh(*x);
        if (done == 0)
            throw ToolError{QStringLiteral("Nothing to key: the clips don't overlap the tracked stretch, or they are locked.")};
        const bool planar = t.value("planar").toBool();
        const QString what = planar ? QStringLiteral("Position, rotation and scale keys") : QStringLiteral("Position keys");
        return stabilize ? QStringLiteral("Stabilized: %1 cancel the motion.").arg(what)
                         : QStringLiteral("Attached to %1 clip%2: %3 follow the target.").arg(done).arg(done == 1 ? "" : "s").arg(what);
    });
    r.sync.insert("remove_camera_track", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        mut(*x).removeTrackData(id);
        refresh(*x);
        return ok({{"removed", true}});
    });

    r.sync.insert("reload_media", [x](const QJsonObject &a) -> QJsonValue {
        const auto folders = stringList(a, "folders");
        QStringList ids = stringList(a, "asset_ids");
        for (const QString &id : ids)
            if (!x->s().project().asset(id))
                throw ToolError{QStringLiteral("%1 is not a library item.").arg(id)};
        for (const QString &folder : folders)
            if (!x->c.reloadFolder(folder))
                throw ToolError{x->c.status()};
        if (ids.isEmpty() && folders.isEmpty())
            for (const MediaAsset &asset : x->s().project().assets)
                ids << asset.id;
        x->c.reloadAssets(ids);
        return ok({{"reloaded", true}, {"status", x->c.status()}});
    });

    r.sync.insert("set_settings", [x](const QJsonObject &a) -> QJsonValue {
        QJsonArray notApplied;
        for (auto it = a.begin(); it != a.end(); ++it) {
            const QString k = it.key();
            if (k == "autosave") {
                x->c.setPref(QStringLiteral("autosave"), optBool(a, "autosave").value_or(true));
            } else if (k == "play_from_skimmer") {
                x->c.setPref(QStringLiteral("skimmer"), optBool(a, "play_from_skimmer").value_or(false));
            } else if (k == "media_layout") {
                const QString v = optString(a, "media_layout").value_or(QString());
                if (v != "thumbnails" && v != "list")
                    throw ToolError{QStringLiteral("media_layout is thumbnails or list.")};
                x->c.setPref(QStringLiteral("mediaView"), v == "list" ? QStringLiteral("list") : QStringLiteral("grid"));
            } else if (k == "speech_language") {
                x->c.setPref(QStringLiteral("speechLanguage"), optString(a, "speech_language").value_or(QString()));
            } else {
                notApplied.append(QStringLiteral("%1: not supported on Windows yet").arg(k));
            }
        }
        QJsonObject o{{"autosave", x->c.pref(QStringLiteral("autosave"), true).toBool()},
                      {"play_from_skimmer", x->c.pref(QStringLiteral("skimmer"), false).toBool()},
                      {"media_layout", x->c.pref(QStringLiteral("mediaView"), QStringLiteral("grid")).toString() == QLatin1String("list") ? "list" : "thumbnails"},
                      {"speech_language", x->c.pref(QStringLiteral("speechLanguage"), QString()).toString()}};
        if (!notApplied.isEmpty())
            o.insert("not_applied", notApplied);
        return ok(o);
    });

    // --- Looks of a clip -----------------------------------------------------------------------------
    r.sync.insert("set_grade", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = requireClips(*x, stringList(a, "clip_ids"));
        EditSession &m = mut(*x);
        const Composition comp = x->view();
        for (const QString &id : ids)
            if (findClip(comp, id)->kind == QLatin1String("audio") || findClip(comp, id)->kind == QLatin1String("text")
                || findClip(comp, id)->kind == QLatin1String("solid"))
                throw ToolError{QStringLiteral("%1 is not a video or photo clip.").arg(id)};
        const struct { const char *key; const char *path; double lo, hi; } fields[] = {
            {"look_intensity", "grade.lookIntensity", 0, 1}, {"exposure", "grade.exposure", -2, 2},
            {"contrast", "grade.contrast", -50, 50},         {"saturation", "grade.saturation", -100, 100},
            {"temperature", "grade.temperature", -50, 50},   {"tint", "grade.tint", -50, 50},
            {"shadows_level", "grade.shadowsLevel", -100, 100}, {"midtones_level", "grade.midtonesLevel", -100, 100},
            {"highlights_level", "grade.highlightsLevel", -100, 100}};
        const auto look = optString(a, "look");
        if (look && *look != QLatin1String("none") && !looks::available(*look))
            throw ToolError{QStringLiteral("%1 is not a look (see list_looks) or a readable .cube file.").arg(*look)};
        QJsonArray notApplied;
        for (const QString &id : ids) {
            if (look)
                m.setLook(id, *look == QLatin1String("none") ? QString() : *look);
            for (const auto &f : fields)
                if (const auto v = optNumber(a, f.key, f.lo, f.hi))
                    m.setAdjustment(id, QLatin1String(f.path), *v);
            if (const auto enabled = optBool(a, "enabled"))
                m.setAdjustment(id, QStringLiteral("grade.off"), *enabled ? 0 : 1);
        }
        refresh(*x);
        return clipsResult(*x, ids, notApplied);
    });

    r.sync.insert("set_audio", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        EditSession &m = mut(*x);
        const Composition comp = x->view();
        const Clip *c = findClip(comp, id);
        QJsonArray notApplied;
        if (const auto gain = optNumber(a, "gain_db", -60, 12)) {
            QString target = id; // a video's sound lives in its linked audio clip
            if (c->kind != QLatin1String("audio"))
                for (const QString &l : withLinked(comp, id))
                    if (findClip(comp, l)->kind == QLatin1String("audio"))
                        target = l;
            m.setClipProperty(target, ClipProperty::GainDB, *gain);
        }
        if (const auto v = optNumber(a, "fade_in", 0, 1000))
            m.setClipProperty(id, ClipProperty::FadeIn, *v);
        if (const auto v = optNumber(a, "fade_out", 0, 1000))
            m.setClipProperty(id, ClipProperty::FadeOut, *v);
        for (const char *curve : {"fade_in_curve", "fade_out_curve"})
            if (a.contains(QLatin1String(curve)))
                notApplied.append(QStringLiteral("%1: fade curves are fixed on Windows").arg(QLatin1String(curve)));
        refresh(*x);
        return clipsResult(*x, withLinked(x->view(), id), notApplied);
    });

    r.sync.insert("set_transform", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const Composition comp = x->view();
        const Clip *c = findClip(comp, id);
        if (c->kind == QLatin1String("audio"))
            throw ToolError{QStringLiteral("Audio clips have no transform.")};
        EditSession &m = mut(*x);
        QJsonArray notApplied;
        const auto put = [&](const char *key, ClipProperty p, double lo, double hi) {
            if (const auto v = optNumber(a, key, lo, hi))
                if (!m.setClipProperty(id, p, *v))
                    notApplied.append(QStringLiteral("%1: not changed (animated: use set_keyframes)").arg(QLatin1String(key)));
        };
        if (a.value("reset").toBool()) {
            for (const auto &[p, v] : {std::pair{ClipProperty::Scale, 1.0}, {ClipProperty::X, 0.0}, {ClipProperty::Y, 0.0}, {ClipProperty::Rotation, 0.0},
                                      {ClipProperty::AnchorX, 0.0}, {ClipProperty::AnchorY, 0.0}})
                m.setClipProperty(id, p, v);
            for (const char *which : {"zoom", "xMove", "yMove"})
                m.setMove({id}, QLatin1String(which), {}, 1);
        }
        put("scale", ClipProperty::Scale, 0.05, 10);
        put("x", ClipProperty::X, -10, 10);
        put("y", ClipProperty::Y, -10, 10);
        for (const auto &[key, p] : {std::pair{"anchor_x", ClipProperty::AnchorX}, {"anchor_y", ClipProperty::AnchorY}})
            if (const auto v = optNumber(a, key, -2, 2))
                if (!m.setClipProperty(id, p, *v) && m.clipProperty(id, p).toDouble() != *v)
                    notApplied.append(QStringLiteral("%1: not changed (this clip has no picture, or its track is locked)").arg(QLatin1String(key)));
        // 3D (Layer3D): the layer's depth, orientation and the light it takes. Setting any turns the 3D switch on.
        if (const auto on = optBool(a, "is_3d"))
            m.set3D(id, *on);
        const double now = x->c.playhead();
        for (const auto &[key, field, lo, hi] : {std::tuple{"pos_z", "posZ", -1.0e6, 1.0e6}, {"rot_x", "rotX", -3600.0, 3600.0},
                                                  {"rot_y", "rotY", -3600.0, 3600.0}, {"anchor_z", "anchorZ", -1.0e6, 1.0e6}})
            if (const auto v = optNumber(a, key, lo, hi))
                if (!m.setLayer3D(id, QLatin1String(field), *v, now) && m.layer3DValue(id, QLatin1String(field), now) != *v)
                    notApplied.append(QStringLiteral("%1: not changed (animated: use set_keyframes)").arg(QLatin1String(key)));
        for (const auto &[key, field] : {std::pair{"accepts_lights", "acceptsLights"}, {"casts_shadows", "castsShadows"}})
            if (const auto v = optBool(a, key))
                m.setLayer3D(id, QLatin1String(field), *v);
        // 3D Extrude of image layers and the material numbers (Mac Layer3D.extrusionDepth, mat*): kept
        // in layer3D. Extrusion renders its sides; the mat numbers are stored for round-trip (PBR
        // shading of them is still pending on the CPU renderer).
        for (const auto &[key, field, lo, hi] : {std::tuple{"extrusion_depth", "extrusionDepth", 0.0, 5000.0},
                                                  {"mat_ambient", "matAmbient", 0.0, 10.0},
                                                  {"mat_diffuse", "matDiffuse", 0.0, 10.0},
                                                  {"mat_specular", "matSpecular", 0.0, 10.0},
                                                  {"mat_shininess", "matShininess", 1.0, 256.0},
                                                  {"mat_metal", "matMetal", 0.0, 1.0},
                                                  {"mat_rough", "matRough", 0.0, 1.0}})
            if (const auto v = optNumber(a, key, lo, hi))
                if (!m.setLayer3D(id, QLatin1String(field), *v))
                    notApplied.append(QStringLiteral("%1: not changed").arg(QLatin1String(key)));
        setMoves(*x, id, a, notApplied);
        if (const auto blur = optBool(a, "motion_blur"))
            if (!m.setMotionBlur({id}, *blur) && findClip(x->view(), id)->raw.value("motionBlur").toBool() != *blur)
                notApplied.append(QStringLiteral("motion_blur: not changed (this layer can't blur, or its track is locked)"));
        refresh(*x);
        return clipsResult(*x, {id}, notApplied);
    });

    r.sync.insert("motion_anchor", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = requireClips(*x, stringList(a, "clip_ids"));
        const auto ax = optNumber(a, "x", -1.0e6, 1.0e6), ay = optNumber(a, "y", -1.0e6, 1.0e6);
        if (!ax || !ay)
            throw ToolError{QStringLiteral("x and y are needed (-1...1).")};
        EditSession &m = mut(*x);
        for (const QString &id : ids)
            if (const QString why = m.anchorBlocker(id); !why.isEmpty())
                throw ToolError{QStringLiteral("%1 %2.").arg(id, why)};
        m.moveAnchor(ids, *ax, *ay);
        refresh(*x);
        QJsonArray clips;
        for (const QString &id : ids) {
            const auto read = [&](ClipProperty p) { return std::round(m.clipProperty(id, p).toDouble() * 1000) / 1000; };
            clips.append(QJsonObject{{"clip_id", id},
                                     {"anchor_x", read(ClipProperty::AnchorX) * 2},
                                     {"anchor_y", read(ClipProperty::AnchorY) * 2},
                                     {"x", read(ClipProperty::X)},
                                     {"y", read(ClipProperty::Y)}});
        }
        return QJsonObject{{"clips", clips}};
    });

    r.sync.insert("reveal_properties", [x](const QJsonObject &a) -> QJsonValue {
        const QString mode = requiredString(a, "mode");
        static const QStringList modes{"all", "keyframed", "position", "scale", "rotation", "opacity", "none"};
        if (!modes.contains(mode))
            throw ToolError{QStringLiteral("mode must be one of: %1.").arg(modes.join(", "))};
        QStringList ids = stringList(a, "clip_ids");
        const Composition comp = x->view();
        QStringList tracks;
        if (ids.isEmpty())
            ids = x->c.selection();
        else
            ids = requireClips(*x, ids);
        for (const QString &id : std::as_const(ids))
            if (const Clip *c = findClip(comp, id))
                tracks << c->trackId;
        if (ids.isEmpty())
            for (const Track &t : comp.videoTracks)
                tracks << t.id;
        refresh(*x);
        QJsonArray shown;
        for (const QString &id : x->c.setReveal(mode == QLatin1String("none") ? QString() : mode, tracks))
            shown.append(id);
        return QJsonObject{{"tracks_showing_rows", shown}};
    });

    // --- 3D: cameras, lights, nulls (Camera3DData, Light3DData) ----------------------------------------
    const auto layerSpan = [x](const QJsonObject &a) {
        const double start = number(a, "start", x->c.playhead(), 0, 1.0e6);
        const double total = x->view().duration();
        return std::pair{start, number(a, "duration", total > start + 0.5 ? std::max(5.0, total - start) : 8.0, 0.01, 1.0e6)};
    };
    r.sync.insert("add_camera_layer", [x, layerSpan](const QJsonObject &a) -> QJsonValue {
        const auto [start, duration] = layerSpan(a);
        const QString id = mut(*x).addCameraLayer(start, duration, number(a, "lens_mm", 50, 5, 1000), optBool(a, "two_node").value_or(true));
        if (id.isEmpty())
            throw ToolError{QStringLiteral("The camera layer could not be added.")};
        refresh(*x);
        return clipsResult(*x, {id});
    });
    r.sync.insert("add_light_layer", [x, layerSpan](const QJsonObject &a) -> QJsonValue {
        const auto [start, duration] = layerSpan(a);
        const QString kind = optString(a, "light_type").value_or(QStringLiteral("point"));
        const QColor color = hexColor(optString(a, "color").value_or(QStringLiteral("#FFFFFF")));
        const QString id = mut(*x).addLightLayer(start, duration, kind, color.name(), number(a, "intensity", 100, 0, 500),
                                                 optBool(a, "casts_shadows").value_or(false));
        if (id.isEmpty())
            throw ToolError{QStringLiteral("light_type is point, spot, directional or ambient.")};
        refresh(*x);
        return clipsResult(*x, {id});
    });
    r.sync.insert("add_null_3d", [x, layerSpan](const QJsonObject &a) -> QJsonValue {
        const auto [start, duration] = layerSpan(a);
        const QString id = mut(*x).addNull3D(start, duration);
        if (id.isEmpty())
            throw ToolError{QStringLiteral("The null layer could not be added.")};
        refresh(*x);
        return clipsResult(*x, {id});
    });
    // A clip id of the camera or light layer the tool edits; empty: the sequence's own.
    const auto rigId = [x](const QJsonObject &a, const char *kind) {
        const QString id = optString(a, "clip_id").value_or(QString()).trimmed();
        if (id.isEmpty())
            return id;
        requireClips(*x, {id}, "clip_id");
        if (findClip(x->view(), id)->kind != QLatin1String(kind))
            throw ToolError{QStringLiteral("%1 is not a %2 layer.").arg(id, QLatin1String(kind))};
        return id;
    };
    r.sync.insert("set_camera", [x, rigId](const QJsonObject &a) -> QJsonValue {
        const QString id = rigId(a, "camera");
        EditSession &m = mut(*x);
        QJsonArray notApplied;
        const double now = x->c.playhead();
        if (const auto v = optBool(a, "enabled"))
            m.setCamera(id, QStringLiteral("enabled"), *v);
        if (const auto v = optBool(a, "two_node"))
            m.setCamera(id, QStringLiteral("twoNode"), *v);
        if (const auto v = optBool(a, "auto_focus_poi"))
            m.setCamera(id, QStringLiteral("autoFocusPOI"), *v);
        if (const auto v = optBool(a, "dof_enabled"))
            m.setCamera(id, QStringLiteral("dofEnabled"), *v);
        if (const auto v = optNumber(a, "lens_mm", 5, 1000))
            m.setCamera(id, QStringLiteral("lensMm"), *v);
        for (const auto &[key, field] : {std::pair{"pos_x", "posX"}, {"pos_y", "posY"}, {"pos_z", "posZ"}, {"poi_x", "poiX"},
                                         {"poi_y", "poiY"}, {"poi_z", "poiZ"}, {"rot_x", "rotX"}, {"rot_y", "rotY"},
                                         {"rot_z", "rotZ"}, {"fov", "fov"}, {"dof_focus", "dofFocus"},
                                         {"dof_aperture", "dofAperture"}, {"dof_blur", "dofBlur"},
                                         {"bloom", "bloom"}, {"bloom_threshold", "bloomThreshold"},
                                         {"ambient_occlusion", "ambientOcclusion"}})
            if (const auto v = optNumber(a, key))
                m.setCamera(id, QLatin1String(field), *v, now);
        if (a.contains("parent_id")) {
            if (id.isEmpty())
                notApplied.append(QStringLiteral("parent_id: only a camera layer can have a parent"));
            else if (!m.setParent(id, optString(a, "parent_id").value_or(QString()).trimmed()))
                notApplied.append(QStringLiteral("parent_id: could not be set"));
        }
        for (const char *k : {"iris_sides", "iris_rotation"})
            if (a.contains(QLatin1String(k)))
                notApplied.append(QStringLiteral("%1: not supported on Windows yet").arg(QLatin1String(k)));
        refresh(*x);
        return ok({{"camera", m.cameraData(id)}, {"notApplied", notApplied}});
    });
    r.sync.insert("set_light", [x, rigId](const QJsonObject &a) -> QJsonValue {
        const QString id = rigId(a, "light");
        EditSession &m = mut(*x);
        QJsonArray notApplied;
        const double now = x->c.playhead();
        if (const auto v = optBool(a, "enabled"))
            m.setLight(id, QStringLiteral("enabled"), *v);
        if (const auto v = optBool(a, "casts_shadows"))
            m.setLight(id, QStringLiteral("castsShadows"), *v);
        if (const auto v = optString(a, "light_type"))
            if (!m.setLight(id, QStringLiteral("kind"), *v) && !QStringList{"point", "spot", "directional", "ambient"}.contains(*v))
                throw ToolError{QStringLiteral("light_type is point, spot, directional or ambient.")};
        if (const auto v = optString(a, "falloff"))
            if (!m.setLight(id, QStringLiteral("falloff"), *v) && !QStringList{"none", "smooth", "inverseSquareClamped"}.contains(*v))
                throw ToolError{QStringLiteral("falloff is none, smooth or inverseSquareClamped.")};
        if (const auto v = optString(a, "color"))
            m.setLight(id, QStringLiteral("color"), hexColor(*v).name());
        // Percent in the tools, fractions in the model (intensity 100 % = 1, ambient 0..100 = 0..1, specular 0..200 = 0..2).
        for (const auto &[key, field, scale] : {std::tuple{"intensity", "intensity", 0.01}, {"ambient", "ambient", 0.01},
                                                 {"specular", "specular", 0.01}, {"shadow_darkness", "shadowDarkness", 1.0},
                                                 {"pos_x", "posX", 1.0}, {"pos_y", "posY", 1.0}, {"pos_z", "posZ", 1.0},
                                                 {"target_x", "targetX", 1.0}, {"target_y", "targetY", 1.0},
                                                 {"target_z", "targetZ", 1.0}, {"shininess", "shininess", 1.0},
                                                 {"cone_angle", "coneAngle", 1.0}, {"cone_feather", "coneFeather", 1.0},
                                                 {"falloff_radius", "falloffRadius", 1.0}, {"falloff_distance", "falloffDistance", 1.0}})
            if (const auto v = optNumber(a, key))
                m.setLight(id, QLatin1String(field), *v * scale, now);
        if (a.contains("parent_id")) {
            if (id.isEmpty())
                notApplied.append(QStringLiteral("parent_id: only a light layer can have a parent"));
            else if (!m.setParent(id, optString(a, "parent_id").value_or(QString()).trimmed()))
                notApplied.append(QStringLiteral("parent_id: could not be set"));
        }
        refresh(*x);
        return ok({{"light", m.lightData(id)}, {"notApplied", notApplied}});
    });
    r.sync.insert("motion_sequence", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = requireClips(*x, stringList(a, "clip_ids"), "clip_ids");
        const QString action = requiredString(a, "action");
        if (!motion::sequenceActions().contains(action))
            throw ToolError{QStringLiteral("action is one of: %1.").arg(motion::sequenceActions().join(", "))};
        if (ids.size() < 2)
            throw ToolError{QStringLiteral("Give at least two clips.")};
        const int offset = int(std::lround(number(a, "offset", 5, -1.0e5, 1.0e5)));
        const int step = int(std::lround(number(a, "step", 1, 1, 5000)));
        EditSession &m = mut(*x);
        bool fits = true;
        m.change(QStringLiteral("Sequence Layers"), [&](Project &p) {
            fits = motion::sequence(p, ids, action, offset, step);
            return fits;
        });
        if (!fits)
            throw ToolError{QStringLiteral("Spreading them would put a clip on top of another one of its track.")};
        refresh(*x);
        return clipsResult(*x, ids);
    });
    r.sync.insert("motion_keys", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = requireClips(*x, stringList(a, "clip_ids"), "clip_ids");
        const QString action = requiredString(a, "action");
        if (!motion::keyActions().contains(action))
            throw ToolError{QStringLiteral("action is one of: %1.").arg(motion::keyActions().join(", "))};
        const auto in = optNumber(a, "in", 1, 100), out = optNumber(a, "out", 1, 100);
        const auto at = optNumber(a, "at", 0, 1.0e6);
        EditSession &m = mut(*x);
        int touched = 0;
        m.change(QStringLiteral("Keyframes"), [&](Project &p) {
            touched = motion::keys(p, ids, action, in, out, at);
            return touched > 0;
        });
        if (!touched)
            throw ToolError{QStringLiteral("None of those clips has keyframes to change.")};
        refresh(*x);
        return QJsonObject{{"properties_changed", touched}};
    });

    r.sync.insert("color_match", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = requireClips(*x, stringList(a, "clip_ids"), "clip_ids");
        if (ids.isEmpty())
            throw ToolError{QStringLiteral("clip_ids is needed.")};
        QString error;
        const QJsonObject result = x->c.applyColorMatch(ids, optString(a, "reference_clip_id"),
            optString(a, "reference_asset_id"), optString(a, "reference_path"),
            optNumber(a, "reference_time", 0, 1.0e6), number(a, "strength", 1, 0, 1),
            a.value("sliders").toBool(), error);
        if (!error.isEmpty())
            throw ToolError{error};
        return result;
    });

    r.sync.insert("motion_depth", [x](const QJsonObject &a) -> QJsonValue {
        const QStringList ids = requireClips(*x, stringList(a, "clip_ids"), "clip_ids");
        const QString action = requiredString(a, "action");
        EditSession &m = mut(*x);
        const Composition comp = x->view();
        if (action == QLatin1String("distribute")) {
            // The topmost layer stays at 0; each one under it sits `step` further back.
            const double step = number(a, "step", 200, -1.0e5, 1.0e5);
            QList<QPair<qsizetype, QString>> order;
            for (const QString &id : ids) {
                qsizetype track = 0;
                for (qsizetype i = 0; i < comp.videoTracks.size(); ++i)
                    if (comp.videoTracks.at(i).id == findClip(comp, id)->trackId)
                        track = i;
                order.append({track, id});
            }
            std::stable_sort(order.begin(), order.end(), [](const auto &l, const auto &r) { return l.first > r.first; });
            m.beginGesture(QStringLiteral("Distribute in Depth"));
            for (qsizetype i = 0; i < order.size(); ++i)
                m.setLayer3D(order.at(i).second, QStringLiteral("posZ"), i * step, x->c.playhead());
            m.commitGesture();
        } else if (action == QLatin1String("toggle_3d")) {
            m.beginGesture(QStringLiteral("Toggle 3D"));
            for (const QString &id : ids)
                m.set3D(id, !m.is3D(id));
            m.commitGesture();
        } else if (action == QLatin1String("reset_rotation")) {
            m.beginGesture(QStringLiteral("Reset Rotation"));
            for (const QString &id : ids) {
                if (m.is3D(id))
                    for (const char *f : {"rotX", "rotY", "rotZ"})
                        m.setLayer3D(id, QLatin1String(f), 0.0, x->c.playhead());
                else
                    m.setClipProperty(id, ClipProperty::Rotation, 0.0);
            }
            m.commitGesture();
        } else {
            throw ToolError{QStringLiteral("action is distribute, toggle_3d or reset_rotation.")};
        }
        refresh(*x);
        return clipsResult(*x, ids);
    });

    r.sync.insert("set_title_style", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        if (findClip(x->view(), id)->kind != QLatin1String("text"))
            throw ToolError{QStringLiteral("%1 is not a title.").arg(id)};
        EditSession &m = mut(*x);
        QVariantMap patch;
        QJsonArray notApplied;
        if (const auto text = optString(a, "text"))
            m.setClipProperty(id, ClipProperty::Text, *text);
        if (const auto v = optString(a, "font"))
            patch.insert("fontName", *v);
        if (const auto v = optNumber(a, "size", 12, 600))
            patch.insert("size", *v);
        if (const auto v = optBool(a, "bold"))
            patch.insert("bold", *v);
        if (const auto v = optString(a, "color"))
            patch.insert("color", rgba(hexColor(*v)));
        if (const auto v = optBool(a, "outline"))
            patch.insert("outlineOn", *v);
        if (const auto v = optString(a, "outline_color"))
            patch.insert("outlineColor", rgba(hexColor(*v)));
        if (const auto v = optNumber(a, "outline_width", 1, 40))
            patch.insert("outlineWidth", *v);
        if (const auto v = optBool(a, "shadow"))
            patch.insert("shadowOn", *v);
        if (const auto v = optString(a, "shadow_color"))
            patch.insert("shadowColor", rgba(hexColor(*v)));
        if (const auto v = optNumber(a, "shadow_opacity", 0, 1))
            patch.insert("shadowOpacity", *v);
        if (const auto v = optNumber(a, "shadow_blur", 0, 60))
            patch.insert("shadowBlur", *v);
        if (const auto v = optNumber(a, "shadow_distance", 0, 60))
            patch.insert("shadowDistance", *v);
        if (a.contains("animation")) {
            const QJsonObject an = object(a, "animation");
            const QString preset = an.value("preset").toString();
            if (preset == QLatin1String("none"))
                patch.insert("anim.preset", QString());
            else if (!preset.isEmpty())
                patch.insert("anim.preset", preset);
            if (an.contains("by"))
                patch.insert("anim.unit", an.value("by").toString());
            if (an.contains("duration"))
                patch.insert("anim.duration", an.value("duration").toDouble());
            if (an.contains("delay"))
                patch.insert("anim.stagger", an.value("delay").toDouble());
            if (an.contains("distance"))
                patch.insert("anim.distance", an.value("distance").toDouble());
            if (an.contains("out"))
                patch.insert("anim.animateOut", an.value("out").toBool());
        }
        for (const char *k : {"x", "y"})
            if (a.contains(QLatin1String(k)))
                notApplied.append(QStringLiteral("%1: a title's position is not editable on Windows yet").arg(QLatin1String(k)));
        if (!patch.isEmpty())
            m.setTitleStyle(id, patch);
        refresh(*x);
        return clipsResult(*x, {id}, notApplied);
    });

    r.sync.insert("set_keyframes", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        const QJsonArray results = applyKeyframes(*x, id, a.value("keyframes").toArray(), false);
        return ok({{"results", results}});
    });

    r.sync.insert("set_effects", [x](const QJsonObject &a) -> QJsonValue {
        const QString id = requireClips(*x, {requiredString(a, "clip_id")}, "clip_id").first();
        EditSession &m = mut(*x);
        QJsonArray notApplied;
        QJsonObject extra;
        const auto group = [&](const char *name, const QString &prefix, const std::function<void(const QJsonObject &)> &body) {
            if (!a.contains(QLatin1String(name)))
                return;
            const QJsonObject o = object(a, name);
            if (o.value("remove").toBool()) {
                m.setAdjustment(id, prefix + QStringLiteral(".reset"), 0);
                return;
            }
            if (o.contains("on"))
                m.setAdjustment(id, prefix + QStringLiteral(".on"), o.value("on").toBool() ? 1 : 0);
            body(o);
        };
        const auto adj = [&](const QString &path, const QJsonObject &o, const char *key, double lo, double hi, double scale = 1) {
            if (const auto v = optNumber(o, key, lo, hi))
                m.setAdjustment(id, path, *v * scale);
        };
        group("hue_saturation", "hueSaturation", [&](const QJsonObject &o) {
            const QString range = o.value("range").toString(QStringLiteral("master"));
            if (!QStringList{"master", "reds", "yellows", "greens", "cyans", "blues", "magentas"}.contains(range))
                throw ToolError{QStringLiteral("range is master, reds, yellows, greens, cyans, blues or magentas.")};
            const QString p = QStringLiteral("hueSaturation.shifts.%1.").arg(range);
            adj(p + "hue", o, "hue", -180, 180);
            adj(p + "saturation", o, "saturation", -100, 100);
            adj(p + "lightness", o, "lightness", -100, 100);
        });
        group("levels", "levels", [&](const QJsonObject &o) {
            adj("levels.black", o, "black", 0, 254);
            adj("levels.white", o, "white", 1, 255);
            if (const auto mid = optNumber(o, "midtones", 0, 255)) {
                const Clip *c = findClip(x->view(), id);
                const double black = c->raw.value("levels").toObject().value("black").toDouble(0);
                const double white = c->raw.value("levels").toObject().value("white").toDouble(255);
                const double p = std::clamp((*mid - black) / std::max(1.0, white - black), 0.01, 0.99);
                m.setAdjustment(id, QStringLiteral("levels.midtones"), std::clamp(std::log(0.5) / std::log(p), 0.01, 9.99));
            }
        });
        group("mask", "mask", [&](const QJsonObject &o) {
            adj("mask.x", o, "x", -1, 2);
            adj("mask.y", o, "y", -1, 2);
            adj("mask.width", o, "width", 0.001, 4);
            adj("mask.height", o, "height", 0.001, 4);
            adj("mask.corners", o, "corners", 0, 100);
            adj("mask.feather", o, "feather", 0, 300);
            adj("mask.shadow", o, "shadow", 0, 100);
        });
        group("green_screen", "greenScreen", [&](const QJsonObject &o) {
            if (o.contains("screen"))
                m.setAdjustment(id, QStringLiteral("greenScreen.blue"), o.value("screen").toString() == QLatin1String("blue") ? 1 : 0);
            adj("greenScreen.threshold", o, "threshold", 0, 100);
            adj("greenScreen.feather", o, "feather", 0, 100);
        });
        group("stylize", "stylize", [&](const QJsonObject &o) {
            adj("stylize.vignette", o, "vignette", 0, 100);
            adj("stylize.grain", o, "grain", 0, 100);
            adj("stylize.aberration", o, "chroma", 0, 100);
            adj("stylize.pixelate", o, "pixelate", 0, 100);
            adj("stylize.glitch", o, "glitch", 0, 100);
            if (o.contains("mirror")) {
                const int i = QStringList{"none", "left", "top"}.indexOf(o.value("mirror").toString());
                if (i < 0)
                    throw ToolError{QStringLiteral("mirror is none, left or top.")};
                m.setAdjustment(id, QStringLiteral("stylize.mirror"), i);
            }
        });
        group("drop_shadow", "dropShadow", [&](const QJsonObject &o) {
            if (o.contains("color")) {
                const QColor c = hexColor(o.value("color").toString());
                m.setAdjustment(id, QStringLiteral("dropShadow.color.r"), c.redF());
                m.setAdjustment(id, QStringLiteral("dropShadow.color.g"), c.greenF());
                m.setAdjustment(id, QStringLiteral("dropShadow.color.b"), c.blueF());
            }
            adj("dropShadow.opacity", o, "opacity", 0, 1);
            adj("dropShadow.blur", o, "blur", 0, 300);
            adj("dropShadow.distance", o, "distance", -500, 500);
        });
        if (const auto blend = optString(a, "blend"))
            if (!m.setBlendMode(id, *blend) && findClip(x->view(), id)->raw.value("blend").toString() != *blend)
                throw ToolError{QStringLiteral("%1 is not a blend mode (see list_blend_modes).").arg(*blend)};
        if (a.contains("fx")) {
            const QJsonObject fxObject = object(a, "fx");
            for (const QString &kind : fxObject.keys()) {
                const QJsonObject o = fxObject.value(kind).toObject();
                if (!fx::find(kind))
                    throw ToolError{QStringLiteral("%1 is not an effect (see list_effects).").arg(kind)};
                QString instance = effectInstance(*findClip(x->view(), id), kind);
                if (o.value("remove").toBool()) {
                    if (!instance.isEmpty())
                        m.changeEffect(id, instance, QStringLiteral("remove"));
                    continue;
                }
                if (instance.isEmpty()) {
                    if (!m.changeEffect(id, kind, QStringLiteral("add")))
                        throw ToolError{QStringLiteral("%1 can't be added to that clip.").arg(kind)};
                    instance = effectInstance(*findClip(x->view(), id), kind);
                }
                if (o.contains("on")) {
                    const Clip *c = findClip(x->view(), id);
                    bool current = true;
                    for (const QJsonValue &v : c->raw.value("fx").toArray())
                        if (v.toObject().value("id").toString().toUpper() == instance)
                            current = v.toObject().value("on").toBool(true);
                    if (current != o.value("on").toBool())
                        m.changeEffect(id, instance, QStringLiteral("toggle"));
                }
                for (const QString &key : o.keys()) {
                    if (key == QLatin1String("remove") || key == QLatin1String("on"))
                        continue;
                    const double v = o.value(key).toDouble(std::nan(""));
                    if (!std::isfinite(v) || std::fabs(v) > kHuge)
                        throw ToolError{QStringLiteral("fx.%1.%2 must be a number.").arg(kind, key)};
                    if (!m.changeEffect(id, instance, key, v) && !fx::find(kind)->params.isEmpty()) {
                        bool known = false;
                        for (const auto &p : fx::find(kind)->params)
                            known |= p.key == key;
                        if (!known)
                            notApplied.append(QStringLiteral("fx.%1.%2: not a control of this effect").arg(kind, key));
                    }
                }
            }
        }
        if (a.contains("shape")) {
            const QJsonObject o = object(a, "shape");
            const auto set = [&](const char *field, const QVariant &v) {
                if (!m.setShape(id, QLatin1String(field), v))
                    notApplied.append(QStringLiteral("shape.%1: not changed (the clip must be a shape: add_solid with shape)").arg(QLatin1String(field)));
            };
            if (o.contains("kind"))
                set("kind", o.value("kind").toString());
            for (const char *f : {"width", "height"})
                if (const auto v = optNumber(o, f, 2, 300))
                    set(f, *v / 100);
            for (const char *f : {"corner", "points", "inner", "outline"})
                if (const auto v = optNumber(o, f, 0, 100))
                    set(f, *v);
            if (o.contains("outline_color"))
                set("outlineColor", rgba(hexColor(o.value("outline_color").toString())));
        }
        if (a.contains("particles")) {
            const QJsonObject o = object(a, "particles");
            const auto set = [&](const char *field, const QVariant &v) {
                if (!m.setParticles(id, QLatin1String(field), v))
                    notApplied.append(QStringLiteral("particles.%1: not changed (the clip must be an emitter: add_solid with particles)").arg(QLatin1String(field)));
            };
            if (o.value("remove").toBool())
                set("remove", true);
            if (o.contains("sprite"))
                set("sprite", o.value("sprite").toString());
            for (const char *f : {"rate", "life", "angle", "spread", "seed"})
                if (const auto v = optNumber(o, f, -1.0e4, 1.0e4))
                    set(f, *v);
            for (const char *f : {"speed", "gravity", "size", "x", "y", "width"})
                if (const auto v = optNumber(o, f, -1.0e4, 1.0e4))
                    set(f, *v / 100);
            if (const auto v = optNumber(o, "size_end", 0, 1.0e4))
                set("sizeEnd", *v / 100);
            if (o.contains("end_color"))
                set("endColor", rgba(hexColor(o.value("end_color").toString())));
        }
        if (a.contains("keyframes"))
            extra.insert("keyframes", applyKeyframes(*x, id, a.value("keyframes").toArray(), true));
        for (const char *k : {"vector_masks", "voice_isolation"})
            if (a.contains(QLatin1String(k)))
                notApplied.append(QStringLiteral("%1: not supported on Windows yet").arg(QLatin1String(k)));
        refresh(*x);
        QJsonObject result = clipsResult(*x, {id}, notApplied);
        for (const QString &k : extra.keys())
            result.insert(k, extra.value(k));
        return result;
    });

    // --- Tracks, markers, range ------------------------------------------------------------------------
    r.sync.insert("add_track", [x](const QJsonObject &a) -> QJsonValue {
        const QString kind = requiredString(a, "kind");
        const QString id = mut(*x).addTrack(kind);
        if (id.isEmpty())
            throw ToolError{QStringLiteral("kind is video or audio.")};
        refresh(*x);
        return ok({{"track", trackLabel(x->view(), id)}, {"id", id}});
    });

    r.sync.insert("remove_track", [x](const QJsonObject &a) -> QJsonValue {
        const Composition comp = x->view();
        const QString id = resolveTrack(comp, requiredString(a, "track"));
        if (id.isEmpty())
            throw ToolError{QStringLiteral("That is not a track (V1, V2… or A1, A2…).")};
        if (!mut(*x).removeTrack(id))
            throw ToolError{QStringLiteral("The track was not removed (it must be empty and not the last of its kind).")};
        refresh(*x);
        return ok();
    });

    r.sync.insert("set_track", [x](const QJsonObject &a) -> QJsonValue {
        const Composition comp = x->view();
        const QString id = resolveTrack(comp, requiredString(a, "track"));
        if (id.isEmpty())
            throw ToolError{QStringLiteral("That is not a track (V1, V2… or A1, A2…).")};
        EditSession &m = mut(*x);
        QJsonArray notApplied;
        const Track *track = nullptr;
        for (const auto *list : {&comp.videoTracks, &comp.audioTracks})
            for (const Track &t : *list)
                if (t.id == id)
                    track = &t;
        const struct { const char *key; TrackFlag flag; bool current; } flags[] = {
            {"hidden", TrackFlag::Hidden, track->hidden}, {"muted", TrackFlag::Muted, track->muted},
            {"solo", TrackFlag::Solo, track->solo},       {"locked", TrackFlag::Locked, track->locked}};
        for (const auto &f : flags)
            if (const auto v = optBool(a, f.key))
                if (*v != f.current)
                    m.setTrackFlag(id, f.flag, *v);
        if (const auto gain = optNumber(a, "gain_db", -60, 12)) {
            if (track->kind != QLatin1String("audio"))
                notApplied.append(QStringLiteral("gain_db: choose an audio track"));
            else if (*gain != track->gainDB)
                m.setTrackGain(id, *gain);
        }
        if (a.contains("duck_under") || a.contains("duck_db")) {
            QString voice;
            if (const auto label = optString(a, "duck_under"); label && !label->isEmpty()) {
                voice = resolveTrack(comp, *label);
                if (voice.isEmpty())
                    throw ToolError{QStringLiteral("duck_under is not an audio track.")};
            }
            if (!m.setDucking(id, voice, number(a, "duck_db", track->duckDB, -60, 0)) && !a.contains("duck_db"))
                notApplied.append(QStringLiteral("duck_under: not changed"));
        }
        refresh(*x);
        QJsonObject o = ok({{"track", trackLabel(x->view(), id)}});
        if (!notApplied.isEmpty())
            o.insert("not_applied", notApplied);
        return o;
    });

    r.sync.insert("set_marker", [x](const QJsonObject &a) -> QJsonValue {
        const auto time = optNumber(a, "time", 0, 1.0e6);
        const auto color = optString(a, "color");
        const auto name = optString(a, "name");
        if (const auto id = optString(a, "marker_id")) {
            auto &session = mut(*x);
            const auto &project = session.project();
            const auto &markers = project.markers;
            const auto matches = [&id](const Marker &marker) { return marker.id == *id; };
            if (!markers)
                throw ToolError{QStringLiteral("No marker %1 in the active composition.").arg(*id)};
            const auto found = std::find_if(markers->cbegin(), markers->cend(), matches);
            if (found == markers->cend())
                throw ToolError{QStringLiteral("No marker %1 in the active composition.").arg(*id)};

            Marker updated = *found;
            if (time) {
                const double snapped = std::round(*time * project.fps) / project.fps;
                for (const Marker &other : *markers)
                    if (other.id != *id && std::abs(other.time - snapped) < 0.5 / project.fps)
                        throw ToolError{QStringLiteral("That frame already has a marker.")};
                updated.time = snapped;
            }
            if (name) {
                updated.name = name->trimmed();
                if (updated.name.isEmpty() || updated.name.size() > 200)
                    throw ToolError{QStringLiteral("The marker name must have 1 to 200 characters.")};
            }
            if (color) {
                static const QStringList colors{"white", "yellow", "green", "blue", "purple", "red"};
                if (!colors.contains(*color))
                    throw ToolError{QStringLiteral("Color must be white, yellow, green, blue, purple or red.")};
                updated.tint = *color;
            }
            session.change(QStringLiteral("Edit Marker"), [&](Project &p) {
                *std::find_if(p.markers->begin(), p.markers->end(), matches) = updated;
                return true;
            });
            refresh(*x);
            return ok({{"marker", QJsonObject{{"id", updated.id}, {"time", updated.time},
                                              {"name", updated.name}, {"color", updated.tint}}}});
        }
        if (!time)
            throw ToolError{QStringLiteral("time is needed for a new marker.")};
        const QString id = mut(*x).addMarker(*time, name.value_or(QString()), color.value_or(QStringLiteral("yellow")));
        if (id.isEmpty())
            throw ToolError{QStringLiteral("The marker could not be added (color is white, yellow, green, blue, purple or red).")};
        refresh(*x);
        return ok({{"marker", QJsonObject{{"id", id}, {"time", *time}}}});
    });

    r.sync.insert("delete_markers", [x](const QJsonObject &a) -> QJsonValue {
        const Composition comp = x->view();
        QStringList ids = stringList(a, "marker_ids");
        if (a.value("all").toBool())
            for (const Marker &m : comp.markers.value_or(QList<Marker>()))
                ids << m.id;
        if (ids.isEmpty())
            throw ToolError{QStringLiteral("Give marker_ids or all: true.")};
        int removed = 0;
        for (const QString &id : ids)
            removed += mut(*x).removeMarker(id) ? 1 : 0;
        refresh(*x);
        return ok({{"removed", removed}});
    });

    r.sync.insert("set_in_out", [x](const QJsonObject &a) -> QJsonValue {
        EditSession &m = mut(*x);
        if (a.value("clear").toBool())
            m.markRange(EditSession::RangeAction::Clear);
        if (const auto v = optNumber(a, "in", 0, 1.0e6))
            m.markRange(EditSession::RangeAction::SetIn, *v);
        if (const auto v = optNumber(a, "out", 0, 1.0e6))
            m.markRange(EditSession::RangeAction::SetOut, *v);
        refresh(*x);
        QJsonObject o = ok();
        if (m.project().inPoint)
            o.insert("in", *m.project().inPoint);
        if (m.project().outPoint)
            o.insert("out", *m.project().outPoint);
        return o;
    });

    r.sync.insert("set_sequence", [x](const QJsonObject &a) -> QJsonValue {
        EditSession &m = mut(*x);
        const Project &p = m.project();
        QJsonArray notApplied;
        if (a.contains("width") || a.contains("height") || a.contains("fps"))
            if (!m.setSequence(int(number(a, "width", p.width, 16, 16384)), int(number(a, "height", p.height, 16, 16384)),
                               number(a, "fps", p.fps, 1, 240)) && (a.contains("width") && int(a.value("width").toDouble()) != p.width))
                throw ToolError{QStringLiteral("The sequence was not changed.")};
        const struct { const char *key; const char *field; } blur[] = {{"shutter_angle", "shutterAngle"}, {"shutter_phase", "shutterPhase"},
                                                                       {"motion_blur_samples", "samples"}, {"motion_blur", "enabled"}};
        for (const auto &b : blur)
            if (a.contains(QLatin1String(b.key)))
                if (!m.setSequenceMotionBlur(QLatin1String(b.field), a.value(QLatin1String(b.key)).toVariant()))
                    notApplied.append(QStringLiteral("%1: not changed").arg(QLatin1String(b.key)));
        if (a.contains("hdr"))
            notApplied.append(QStringLiteral("hdr: not supported on Windows yet"));
        refresh(*x);
        QJsonObject o = ok({{"width", m.project().width}, {"height", m.project().height}, {"fps", m.project().fps}});
        if (!notApplied.isEmpty())
            o.insert("not_applied", notApplied);
        return o;
    });

    // --- Compositions --------------------------------------------------------------------------------
    r.sync.insert("precompose", [x](const QJsonObject &a) -> QJsonValue {
        QStringList ids = stringList(a, "clip_ids");
        if (ids.isEmpty())
            ids = x->c.selection();
        requireClips(*x, ids);
        const QString comp = mut(*x).precompose(ids, optString(a, "name").value_or(QString()));
        if (comp.isEmpty())
            throw ToolError{QStringLiteral("The clips could not be pre-composed.")};
        x->c.clearSelection();
        refresh(*x);
        return ok({{"composition", comp}});
    });

    const auto findComposition = [x](const QString &target) -> QString {
        if (target == QLatin1String("main"))
            return QString();
        for (const QVariant &v : x->c.compositions()) {
            const QVariantMap m = v.toMap();
            if (m.value("id").toString() == target || m.value("name").toString() == target)
                return m.value("id").toString();
        }
        throw ToolError{QStringLiteral("%1 is not a composition (see list_compositions).").arg(target)};
    };

    r.sync.insert("switch_composition", [x, findComposition](const QJsonObject &a) -> QJsonValue {
        if (a.value("create").toBool())
            throw ToolError{QStringLiteral("not supported on Windows yet: creating an empty composition (use precompose)")};
        const QString id = findComposition(requiredString(a, "target"));
        x->c.openComposition(id);
        return ok({{"composition", x->s().activeCompositionId()}});
    });

    r.sync.insert("rename_composition", [x, findComposition](const QJsonObject &a) -> QJsonValue {
        const QString id = findComposition(requiredString(a, "target"));
        if (id.isEmpty())
            throw ToolError{QStringLiteral("Main Comp can't be renamed.")};
        x->c.renameComposition(id, requiredString(a, "name"));
        return ok();
    });

    r.sync.insert("delete_composition", [x, findComposition](const QJsonObject &a) -> QJsonValue {
        const QString id = findComposition(requiredString(a, "target"));
        if (id.isEmpty())
            throw ToolError{QStringLiteral("Main Comp can't be deleted.")};
        x->c.deleteComposition(id);
        return ok();
    });

    // --- Transport, history, UI ------------------------------------------------------------------------
    r.sync.insert("playback", [x](const QJsonObject &a) -> QJsonValue {
        const QString action = requiredString(a, "action");
        if (action == QLatin1String("play")) {
            if (!x->c.playing())
                x->c.togglePlay();
        } else if (action == QLatin1String("pause")) {
            x->c.pause();
        } else {
            const auto t = optNumber(a, "time", 0, 1.0e6);
            if (!t)
                throw ToolError{QStringLiteral("time is needed to seek.")};
            x->c.setPlayhead(*t);
        }
        return ok({{"playhead", x->c.playhead()}, {"playing", x->c.playing()}});
    });

    r.sync.insert("history", [x](const QJsonObject &a) -> QJsonValue {
        const QString action = requiredString(a, "action");
        if (action == QLatin1String("undo")) {
            if (!x->c.canUndo())
                throw ToolError{QStringLiteral("Nothing to undo.")};
            const QString name = x->s().undoName();
            x->c.undo();
            return ok({{"undone", name}});
        }
        if (!x->c.canRedo())
            throw ToolError{QStringLiteral("Nothing to redo.")};
        const QString name = x->s().redoName();
        x->c.redo();
        return ok({{"redone", name}});
    });

    r.sync.insert("set_ui", [x](const QJsonObject &a) -> QJsonValue {
        QJsonArray notApplied;
        if (const auto v = optBool(a, "snapping"))
            x->c.setSnapping(*v);
        if (const auto v = optString(a, "preview_resolution")) {
            const int i = QStringList{"full", "half", "third", "quarter"}.indexOf(*v);
            if (i < 0)
                throw ToolError{QStringLiteral("preview_resolution is full, half, third or quarter.")};
            x->c.setPreviewDivisor(i + 1);
        }
        if (a.contains("select"))
            selectOnly(*x, requireClips(*x, stringList(a, "select")));
        if (a.value("cancel_tracking").toBool())
            x->c.cancelTracking();
        // The viewer's 3D inspection camera (the Mac's set_ui viewport_3d_view / reset_3d_viewport).
        if (const auto v = optString(a, "viewport_3d_view")) {
            const QString want = v->trimmed().toLower();
            const QStringList known{"active", "active camera", "activecam", "orbit", "customorbit",
                                    "custom view (orbit)", "3d orbit", "front", "top", "left", "right"};
            if (!known.contains(want))
                throw ToolError{QStringLiteral("viewport_3d_view is one of: active, customOrbit, front, top, left, right.")};
            x->c.setView3D(want);
        }
        if (a.value("reset_3d_viewport").toBool())
            x->c.resetOrbit3D();
        for (const QString &k : a.keys())
            if (!QStringList{"snapping", "preview_resolution", "select", "cancel_tracking", "viewport_3d_view",
                             "reset_3d_viewport"}.contains(k))
                notApplied.append(QStringLiteral("%1: this window setting is not driven by MCP on Windows yet").arg(k));
        QJsonObject o = ok();
        if (!notApplied.isEmpty())
            o.insert("not_applied", notApplied);
        return o;
    });

    // --- Projects ------------------------------------------------------------------------------------
    r.sync.insert("new_project", [x](const QJsonObject &a) -> QJsonValue {
        x->c.newProject(int(number(a, "width", 1920, 16, 16384)), int(number(a, "height", 1080, 16, 16384)), number(a, "fps", 30, 1, 240));
        return ok({{"tabs", x->c.tabs().size()}});
    });

    r.sync.insert("open_project", [x](const QJsonObject &a) -> QJsonValue {
        const QString path = requiredString(a, "path");
        if (!QFileInfo::exists(path))
            throw ToolError{QStringLiteral("%1 doesn't exist.").arg(path)};
        if (!x->c.openFile(path))
            throw ToolError{x->c.status()};
        return ok({{"name", x->c.fileName()}});
    });

    r.sync.insert("save_project", [x](const QJsonObject &) -> QJsonValue {
        if (!x->c.hasPath())
            throw ToolError{QStringLiteral("This project has never been saved: use save_project_as.")};
        if (!x->c.save())
            throw ToolError{x->c.status()};
        return ok({{"path", x->s().filePath()}});
    });

    r.sync.insert("save_project_as", [x](const QJsonObject &a) -> QJsonValue {
        QString path = requiredString(a, "path");
        if (!path.endsWith(QLatin1String(".mogaproj"), Qt::CaseInsensitive) && !path.endsWith(QLatin1String(".room"), Qt::CaseInsensitive))
            path += QLatin1String(".mogaproj");
        if (QFileInfo::exists(path) && !a.value("overwrite").toBool()
            && QFileInfo(path).canonicalFilePath() != QFileInfo(x->s().filePath()).canonicalFilePath())
            throw ToolError{QStringLiteral("%1 already exists: save_project_as never overwrites unless you pass overwrite: true.").arg(path)};
        if (!x->c.saveAs(QUrl::fromLocalFile(path)))
            throw ToolError{x->c.status()};
        return ok({{"path", x->s().filePath()}});
    });

    const auto closeActive = [x](bool discard) {
        if (x->c.dirty() && !discard)
            throw ToolError{QStringLiteral("That tab has unsaved changes: save_project_as, or pass discard: true.")};
        if (discard)
            x->c.discardChanges();
        x->c.closeTab();
    };
    r.sync.insert("close_project", [x, closeActive](const QJsonObject &a) -> QJsonValue {
        closeActive(a.value("discard").toBool());
        return ok({{"tabs", x->c.tabs().size()}});
    });
    r.sync.insert("close_tab", [x, closeActive](const QJsonObject &a) -> QJsonValue {
        if (const auto i = optNumber(a, "index", 0, 1000)) {
            if (int(*i) >= x->c.tabs().size())
                throw ToolError{QStringLiteral("There is no tab %1 (see list_projects).").arg(int(*i))};
            x->c.activateTab(int(*i));
        }
        closeActive(a.value("discard").toBool());
        return ok({{"tabs", x->c.tabs().size()}});
    });

    // --- Export ----------------------------------------------------------------------------------------
    r.async.insert("export", [x](const QJsonObject &a, const Tools::Reply &reply) {
        QString format = optString(a, "format").value_or(QStringLiteral("mp4"));
        if (format == QLatin1String("video"))
            format = QStringLiteral("mp4");
        else if (format == QLatin1String("audio"))
            format = QStringLiteral("wav");
        if (format == QLatin1String("fcpxml")) {
            const QString path = x->c.exportFcpxmlTo(x->c.defaultExportFolder().toLocalFile(), optString(a, "name").value_or(QString()));
            if (path.isEmpty())
                throw ToolError{x->c.status()};
            reply(QJsonObject{{"content", QJsonArray{QJsonObject{{"type", "text"}, {"text", QString::fromUtf8(QJsonDocument(ok({{"path", path}, {"format", "fcpxml"}})).toJson(QJsonDocument::Compact))}}}}});
            return;
        }
        if (!exportFormats().contains(format))
            throw ToolError{QStringLiteral("not supported on Windows yet: the %1 format (see list_export_formats)").arg(format)};
        const bool alpha = a.value("alpha").toBool();
        QString codecName;
        if (const auto codec = optString(a, "codec")) {
            if (!codecsFor(format).contains(*codec))
                throw ToolError{QStringLiteral("not supported on Windows yet: codec %1 in %2 (see list_export_formats)").arg(*codec, format)};
            codecName = *codec;
        }
        if (alpha) {
            const auto carries = [&format](const QString &id) {
                for (const ExportCodec &c : exportCodecs())
                    if (id == QLatin1String(c.id))
                        return c.alpha && c.formats.contains(format);
                return false;
            };
            if (codecName.isEmpty())
                for (const QString &id : codecsFor(format))
                    if (carries(id)) {
                        // mkv's default is H.264, which has no alpha: the person has to say ffv1 or vp9.
                        if (format != QLatin1String("mkv"))
                            codecName = id;
                        break;
                    }
            if (!carries(codecName))
                throw ToolError{QStringLiteral("alpha isn't available in %1 %2: use mov (prores4444), mkv (ffv1), webm (vp9), "
                                               "apng or an image sequence").arg(format, codecName)};
        }
        if (const auto lufs = optNumber(a, "loudness", -70, -5);
            lufs && (format.endsWith(QLatin1String("_sequence")) || format == QLatin1String("gif") || format == QLatin1String("apng")))
            throw ToolError{QStringLiteral("loudness needs a format with sound (not %1)").arg(format)};
        const QString shape = optString(a, "shape").value_or(QStringLiteral("original"));
        if (!QStringList{"original", "vertical", "square", "portrait"}.contains(shape))
            throw ToolError{QStringLiteral("shape is original, vertical, square or portrait")};
        QString name = optString(a, "name").value_or(QString());
        if (name.isEmpty())
            name = QFileInfo(x->c.fileName()).completeBaseName();
        if (name.isEmpty())
            name = QStringLiteral("Untitled");
        QVariantMap settings{{"folder", x->c.defaultExportFolder()}, {"name", name}, {"format", format},
                             {"alpha", a.value("alpha").toBool()}, {"range", a.value("range_only").toBool()},
                             {"quality", optString(a, "quality").value_or(QStringLiteral("high"))},
                             {"audio", optBool(a, "include_audio").value_or(true)}, {"overwrite", false},
                             {"codec", codecName}, {"captions", a.value("captions").toBool()}, {"shape", shape}};
        if (const auto at = optNumber(a, "reframe_x", 0, 1))
            settings.insert("reframeX", *at);
        if (const auto at = optNumber(a, "reframe_y", 0, 1))
            settings.insert("reframeY", *at);
        if (const auto lufs = optNumber(a, "loudness", -70, -5))
            settings.insert("loudness", *lufs);
        if (const auto h = optNumber(a, "height", 16, 16384))
            settings.insert("resolution", int(*h));
        const QString path = x->c.exportPath(settings);
        if (path.isEmpty())
            throw ToolError{QStringLiteral("The name can't contain \\ / : * ? \" < > |.")};
        if (x->c.fileExists(path))
            throw ToolError{QStringLiteral("%1 already exists: export never overwrites, choose another name.").arg(path)};
        if (!x->c.exportWith(settings))
            throw ToolError{x->c.status()};
        x->exportPath = path;
        x->lastExport.has = false;
        QJsonObject started{{"started", true}, {"path", path}};
        const auto text = [](const QJsonObject &o) {
            return QJsonObject{{"content", QJsonArray{QJsonObject{{"type", "text"},
                                                                  {"text", QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact))}}}}};
        };
        if (!a.value("wait").toBool()) {
            reply(text(ok(started)));
            return;
        }
        QObject::connect(&x->c, &ProjectController::exportFinished, &x->c,
                         [x, reply, path, text](bool done) {
                             QJsonObject o{{"ok", done}, {"path", path}};
                             QJsonObject result = text(o);
                             if (!done)
                                 result.insert("isError", true);
                             reply(result);
                         },
                         Qt::SingleShotConnection);
    });
}

} // namespace moga::mcp
