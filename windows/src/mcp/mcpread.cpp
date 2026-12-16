#include "mcpinternal.h"

#include "fxcatalog.h"
#include "looks.h"
#include "particles.h"
#include "renderer.h"

#include <QBuffer>
#include <QDir>
#include <QFileInfo>
#include <QImage>

#include <algorithm>

namespace moga::mcp {

namespace {

QJsonObject assetJson(const MediaAsset &a)
{
    QJsonObject o{{"id", a.id},          {"name", a.name},   {"kind", a.kind},     {"path", a.isOffline() ? a.path : a.resolvedPath},
                  {"duration", a.duration}, {"width", a.width}, {"height", a.height}, {"fps", a.fps},
                  {"has_audio", a.hasAudio}, {"offline", a.isOffline()}};
    return o;
}

QJsonObject markerJson(const Marker &m)
{
    return {{"id", m.id}, {"time", m.time}, {"name", m.name}, {"color", m.tint}};
}

QJsonArray compositionsJson(Context &ctx)
{
    QJsonArray out;
    out.append(QJsonObject{{"id", ""}, {"name", "Main Comp"}, {"active", ctx.s().activeCompositionId().isEmpty()}});
    for (const QVariant &v : ctx.c.compositions()) {
        const QVariantMap m = v.toMap();
        if (m.value("id").toString().isEmpty())
            continue;
        out.append(QJsonObject{{"id", m.value("id").toString()},
                               {"name", m.value("name").toString()},
                               {"active", m.value("id").toString() == ctx.s().activeCompositionId()}});
    }
    return out;
}

const QStringList &transitionKinds()
{
    static const QStringList kinds = QStringLiteral(
        "dissolve dipToBlack wipe linearWipe blinds flash blur slide push drop color_push zoom cross_zoom "
        "vertigo whip_pan spin page_peel curtain kaleidoscope heart mosaic star roll neon shatter wave_curtain "
        "glitch iris burn pixel_dissolve pinwheel diamond blinds_h checker spiral clock stripes bricks aperture "
        "box zigzag noise").split(QLatin1Char(' '));
    return kinds;
}

QString labelOf(QString kind)
{
    kind.replace(QLatin1Char('_'), QLatin1Char(' '));
    QString out;
    for (int i = 0; i < kind.size(); ++i) {
        if (i > 0 && kind.at(i).isUpper() && kind.at(i - 1).isLower())
            out += QLatin1Char(' ');
        out += kind.at(i);
    }
    return out.left(1).toUpper() + out.mid(1);
}

} // namespace

void registerRead(Registry &r, Context &ctx)
{
    Context *x = &ctx;

    r.sync.insert("get_project", [x](const QJsonObject &) -> QJsonValue {
        const EditSession &s = x->s();
        const Composition comp = x->view();
        QJsonArray videoTracks, audioTracks;
        const auto trackJson = [&](const Track &t) {
            QJsonObject o{{"id", t.id}, {"label", trackLabel(comp, t.id)}, {"kind", t.kind}, {"hidden", t.hidden},
                          {"muted", t.muted}, {"solo", t.solo}, {"locked", t.locked}, {"gain_db", t.gainDB}};
            if (t.duckUnder)
                o.insert("duck_under", trackLabel(comp, *t.duckUnder)), o.insert("duck_db", t.duckDB);
            return o;
        };
        for (qsizetype i = comp.videoTracks.size() - 1; i >= 0; --i)
            videoTracks.append(trackJson(comp.videoTracks.at(i)));
        for (const Track &t : comp.audioTracks)
            audioTracks.append(trackJson(t));
        QJsonArray clips;
        QList<Clip> sorted = comp.clips;
        std::stable_sort(sorted.begin(), sorted.end(), [](const Clip &a, const Clip &b) { return a.start < b.start; });
        for (const Clip &c : sorted)
            clips.append(clipJson(*x, comp, c));
        QJsonArray markers;
        for (const Marker &m : comp.markers.value_or(QList<Marker>()))
            markers.append(markerJson(m));
        QJsonObject sequence{{"width", comp.width}, {"height", comp.height}, {"fps", comp.fps}, {"duration", comp.duration()}};
        if (s.project().inPoint)
            sequence.insert("in", *s.project().inPoint);
        if (s.project().outPoint)
            sequence.insert("out", *s.project().outPoint);
        QJsonObject out{{"name", x->c.fileName()},
                        {"path", s.filePath()},
                        {"saved", !x->c.dirty()},
                        {"sequence", sequence},
                        {"playhead", x->c.playhead()},
                        {"selection", QJsonArray::fromStringList(x->c.selection())},
                        {"tracks", QJsonObject{{"video", videoTracks}, {"audio", audioTracks}}},
                        {"clips", clips},
                        {"markers", markers},
                        {"compositions", compositionsJson(*x)},
                        {"can_undo", s.canUndo()},
                        {"can_redo", s.canRedo()}};
        if (s.canUndo())
            out.insert("undo", s.undoName());
        if (s.canRedo())
            out.insert("redo", s.redoName());
        const QStringList warnings = x->c.warnings();
        if (!warnings.isEmpty())
            out.insert("warnings", QJsonArray::fromStringList(warnings));
        return out;
    });

    r.sync.insert("list_media", [x](const QJsonObject &) -> QJsonValue {
        QJsonArray media;
        for (const MediaAsset &a : x->s().project().assets) {
            QJsonObject o = assetJson(a);
            if (const QString note = mediaNote(a); !note.isEmpty())
                o.insert("notes", note);
            media.append(o);
        }
        return QJsonObject{{"media", media}};
    });

    r.sync.insert("get_frame", [x](const QJsonObject &a) -> QJsonValue {
        const Composition comp = x->view();
        const double t = std::clamp(number(a, "time", x->c.playhead(), 0, 1.0e6), 0.0, std::max(0.0, comp.duration()));
        const double longSide = 640;
        const double k = longSide / std::max(comp.width, comp.height);
        const QSize size(std::max(2, int(std::lround(comp.width * k))) & ~1, std::max(2, int(std::lround(comp.height * k))) & ~1);
        const QImage frame = x->renderer.render(x->s().project(), x->s().activeCompositionId(), t, size);
        if (frame.isNull())
            throw ToolError{QStringLiteral("The frame could not be rendered.")};
        QByteArray png;
        QBuffer buffer(&png);
        buffer.open(QIODevice::WriteOnly);
        frame.save(&buffer, "PNG");
        return QJsonObject{{"__image", QString::fromLatin1(png.toBase64())},
                           {"__text", QJsonObject{{"time", t}, {"width", size.width()}, {"height", size.height()}}}};
    });

    r.sync.insert("list_looks", [](const QJsonObject &) -> QJsonValue {
        QJsonArray looks;
        for (const QString &n : looks::names())
            looks.append(QJsonObject{{"name", n}});
        return QJsonObject{{"looks", looks}};
    });

    r.sync.insert("list_effects", [](const QJsonObject &) -> QJsonValue {
        QJsonArray effects;
        for (const auto &d : fx::catalog()) {
            QJsonArray params;
            for (const auto &p : d.params)
                params.append(QJsonObject{{"key", p.key}, {"label", p.label}, {"default", p.initial}, {"min", p.low}, {"max", p.high}});
            effects.append(QJsonObject{{"kind", d.kind}, {"name", d.name}, {"category", d.category}, {"params", params}});
        }
        return QJsonObject{{"effects", effects}};
    });

    r.sync.insert("list_shapes", [](const QJsonObject &) -> QJsonValue {
        QJsonArray shapes;
        for (const QString &n : {"rectangle", "rounded", "line", "ellipse", "triangle", "polygon", "star"})
            shapes.append(QJsonObject{{"name", n}, {"kind", n == "rounded" || n == "line" ? QStringLiteral("rectangle") : n}});
        return QJsonObject{{"shapes", shapes}};
    });

    r.sync.insert("list_text_presets", [](const QJsonObject &) -> QJsonValue {
        QJsonArray presets;
        for (const QString &n : {"fade", "rise", "drop", "slide", "pop", "typewriter"})
            presets.append(QJsonObject{{"preset", n}, {"label", labelOf(n)}});
        return QJsonObject{{"presets", presets}};
    });

    r.sync.insert("list_particles", [](const QJsonObject &) -> QJsonValue {
        QJsonArray list;
        for (const QString &n : particles::presets())
            list.append(QJsonObject{{"name", n}});
        return QJsonObject{{"particles", list}};
    });

    r.sync.insert("list_transitions", [](const QJsonObject &) -> QJsonValue {
        QJsonArray list;
        for (const QString &k : transitionKinds())
            list.append(QJsonObject{{"kind", k}, {"label", labelOf(k)}});
        return QJsonObject{{"transitions", list}};
    });

    r.sync.insert("list_stylize", [](const QJsonObject &) -> QJsonValue {
        QJsonArray styles;
        const auto add = [&](const char *name, const char *key, double value, const char *blurb) {
            styles.append(QJsonObject{{"name", name}, {"kind", "style"}, {"blurb", blurb}, {"values", QJsonObject{{key, value}}}});
        };
        add("Vignette", "vignette", 55, "Darkens the edges.");
        add("Film Grain", "grain", 45, "Moving film grain.");
        add("Chromatic Aberration", "chromatic_aberration", 50, "Splits red and blue like a cheap lens.");
        add("Pixelate", "pixelate", 35, "Big square pixels.");
        add("Glitch", "glitch", 55, "Bands that jump sideways.");
        styles.append(QJsonObject{{"name", "Mirror"}, {"kind", "style"}, {"blurb", "Reflects one half over the other."},
                                  {"values", QJsonObject{{"mirror", "left"}}}});
        return QJsonObject{{"styles", styles}};
    });

    r.sync.insert("list_blend_modes", [](const QJsonObject &) -> QJsonValue {
        QJsonArray modes;
        for (const QString &m : EditSession::blendModes())
            modes.append(QJsonObject{{"kind", m}, {"label", labelOf(m)}});
        return QJsonObject{{"modes", modes}};
    });

    r.sync.insert("list_export_formats", [](const QJsonObject &) -> QJsonValue {
        // Only what the bundled LGPL FFmpeg can encode. Loudness normalisation (EBU R128 / BS.1770 measurement, then a
        // gain held under -1 dBFS) applies to every format that carries sound.
        const auto fmt = [](const char *name, const char *ext, bool video, bool alpha, QJsonArray codecs, bool sequence = false,
                            bool sound = true) {
            return QJsonObject{{"name", name}, {"extension", ext}, {"is_video", video}, {"is_sequence", sequence},
                               {"is_audio_only", !video}, {"supports_alpha", alpha}, {"supports_loudness", sound},
                               {"supports_captions", video}, {"codecs", codecs}};
        };
        const auto codec = [](const char *n, bool alpha, bool quality = true) {
            return QJsonObject{{"name", n}, {"supports_alpha", alpha}, {"uses_quality", quality}};
        };
        QJsonArray formats{fmt("mp4", "mp4", true, false, {codec("h264", false)}),
                           fmt("mov", "mov", true, true, {codec("prores4444", true, false), codec("prores422hq", false, false)}),
                           fmt("mkv", "mkv", true, true, {codec("h264", false), codec("ffv1", true, false)}),
                           fmt("webm", "webm", true, true, {codec("vp9", true)}),
                           fmt("gif", "gif", true, false, {}, false, false),
                           fmt("apng", "apng", true, true, {}, false, false),
                           fmt("png_sequence", "png", true, true, {}, true, false),
                           fmt("wav", "wav", false, false, {}),
                           fmt("m4a", "m4a", false, false, {}),
                           fmt("flac", "flac", false, false, {})};
        return QJsonObject{{"formats", formats},
                           {"unsupported_on_windows",
                            QJsonArray{"exr_sequence", "mp3", "fcpxml", "hevc", "hevc_alpha", "prores4444xq",
                                       "prores422", "prores422lt", "prores422proxy", "dnxhr_hqx", "dnxhr_hq", "dnxhr_sq", "qtrle",
                                       "cineform", "utvideo", "av1"}}};
    });

    r.sync.insert("list_compositions", [x](const QJsonObject &) -> QJsonValue {
        return QJsonObject{{"compositions", compositionsJson(*x)}};
    });

    r.sync.insert("list_projects", [x](const QJsonObject &) -> QJsonValue {
        QJsonArray tabs;
        const QStringList names = x->c.tabs();
        for (qsizetype i = 0; i < names.size(); ++i)
            tabs.append(QJsonObject{{"index", i}, {"name", names.at(i)}, {"active", i == x->c.activeTab()}});
        return QJsonObject{{"open", tabs}};
    });

    r.sync.insert("get_ui", [x](const QJsonObject &) -> QJsonValue {
        return QJsonObject{{"playhead", x->c.playhead()},
                           {"playing", x->c.playing()},
                           {"snapping", x->c.snapping()},
                           {"preview_resolution", QStringList{"full", "half", "third", "quarter"}.value(std::clamp(x->c.previewDivisor(), 1, 4) - 1)},
                           {"selection", QJsonArray::fromStringList(x->c.selection())},
                           {"active_tab", x->c.activeTab()},
                           {"composition", x->s().activeCompositionId()},
                           {"exporting", x->c.exporting()},
                           {"status", x->c.status()}};
    });

    r.sync.insert("get_settings", [x](const QJsonObject &) -> QJsonValue {
        return QJsonObject{{"snapping", x->c.snapping()},
                           {"preview_divisor", x->c.previewDivisor()},
                           {"autosave", x->c.pref(QStringLiteral("autosave"), true).toBool()},
                           {"play_from_skimmer", x->c.pref(QStringLiteral("skimmer"), false).toBool()},
                           {"media_layout", x->c.pref(QStringLiteral("mediaView"), QStringLiteral("grid")).toString() == QLatin1String("list")
                                                ? "list" : "thumbnails"},
                           {"speech_language", x->c.pref(QStringLiteral("speechLanguage"), QString()).toString()},
                           {"platform", "windows"}};
    });

    r.sync.insert("export_status", [x](const QJsonObject &) -> QJsonValue {
        QJsonObject o{{"exporting", x->c.exporting()}, {"progress", x->c.exportProgress()}};
        if (x->lastExport.has)
            o.insert("last", QJsonObject{{"ok", x->lastExport.ok}, {"path", x->lastExport.path}});
        if (x->c.exporting())
            o.insert("path", x->exportPath);
        return o;
    });
}

} // namespace moga::mcp
