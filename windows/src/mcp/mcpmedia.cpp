// look_at_media, note_media, analyze_media and download_media. The slow ones run off the GUI thread.
#include "mcpinternal.h"

#include "analyze.h"
#include "autoplan.h"
#include "mcpdownload.h"

#include <QFileInfo>
#include <QJsonDocument>
#include <QStandardPaths>
#include <QUrl>

namespace moga::mcp {

namespace {

double round3(double v) { return std::round(v * 1000) / 1000; }

QJsonObject textItem(const QString &text) { return {{"type", "text"}, {"text", text}}; }
QJsonObject textResult(const QString &text) { return {{"content", QJsonArray{textItem(text)}}}; }
QJsonObject jsonResult(const QJsonObject &o)
{
    return textResult(QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact)));
}
QJsonObject failed(const QString &message)
{
    QJsonObject r = textResult(message);
    r.insert("isError", true);
    return r;
}

// The library item named by asset_id (its id or its name), with its file present.
MediaAsset assetArg(Context &ctx, const QJsonObject &a)
{
    const QString wanted = requiredString(a, "asset_id");
    for (const MediaAsset &asset : ctx.s().project().assets) {
        if (asset.id.compare(wanted, Qt::CaseInsensitive) != 0 && asset.name != wanted)
            continue;
        if (asset.isOffline())
            throw ToolError{QStringLiteral("%1 is offline: its file can't be found.").arg(asset.name)};
        return asset;
    }
    throw ToolError{QStringLiteral("No library item with id %1. list_media has them.").arg(wanted)};
}

void inBackground(Context &ctx, std::function<QJsonObject()> work, const Tools::Reply &reply)
{
    QObject *target = &ctx.jobs;
    ctx.pool.start([target, work = std::move(work), reply] {
        const QJsonObject result = work();
        QMetaObject::invokeMethod(target, [reply, result] { reply(result); }, Qt::QueuedConnection);
    });
}

} // namespace

QString mediaNote(const MediaAsset &a)
{
    const QJsonObject note = a.raw.value("mogaNote").toObject();
    const QFileInfo file(a.resolvedPath);
    // A changed file is new footage, so its old note is not handed back.
    if (note.isEmpty() || a.isOffline() || qint64(note.value("size").toDouble()) != file.size())
        return {};
    return note.value("text").toString();
}

void registerMedia(Registry &r, Context &ctx)
{
    Context *x = &ctx;

    r.sync.insert("note_media", [x](const QJsonObject &a) -> QJsonValue {
        const MediaAsset asset = assetArg(*x, a);
        const QString text = requiredString(a, "notes").trimmed().left(800);
        if (text.isEmpty())
            throw ToolError{QStringLiteral("Give notes: what's in it, with times.")};
        const QJsonObject note{{"text", text},
                               {"date", QDateTime::currentDateTimeUtc().toString(Qt::ISODate)},
                               {"size", double(QFileInfo(asset.resolvedPath).size())}};
        if (!x->c.setAssetNote(asset.id, note))
            throw ToolError{QStringLiteral("The note couldn't be saved.")};
        return QJsonObject{{"saved", true},
                           {"note", QStringLiteral("Saved in the project. list_media will show it with %1.").arg(asset.name)}};
    });

    r.async.insert("look_at_media", [x](const QJsonObject &a, const Tools::Reply &reply) {
        const MediaAsset asset = assetArg(*x, a);
        if (asset.kind == QLatin1String("audio"))
            throw ToolError{QStringLiteral("%1 is sound only; analyze_media finds its beats.").arg(asset.name)};
        const int frames = int(number(a, "frames", 6, 0, 1000));
        QList<double> times;
        const QJsonArray wanted = a.value("times").toArray();
        for (const QJsonValue &v : wanted)
            if (v.isDouble())
                times << v.toDouble();
        const QString note = mediaNote(asset);
        inBackground(*x, [asset, frames, times, note] {
            const auto sheet = analyze::contactSheet(asset.resolvedPath, asset.kind, asset.duration, frames, times);
            if (!sheet)
                return failed(QStringLiteral("Couldn't look at %1.").arg(asset.name));
            QString text = QStringLiteral("%1, a photo.").arg(asset.name);
            if (asset.kind != QLatin1String("image")) {
                QStringList marks;
                for (const double t : sheet->times)
                    marks << QStringLiteral("%1s").arg(t, 0, 'f', 1);
                text = QStringLiteral("%1, %2s long. Frames at %3, left to right, top to bottom.")
                           .arg(asset.name)
                           .arg(round3(asset.duration))
                           .arg(marks.join(QStringLiteral(", ")));
            }
            text += note.isEmpty() ? QStringLiteral(" Save what you see with note_media.")
                                   : QStringLiteral(" Its saved notes: %1 Update them with note_media if you see more.").arg(note);
            return QJsonObject{{"content",
                                QJsonArray{QJsonObject{{"type", "image"},
                                                       {"data", QString::fromLatin1(sheet->jpeg.toBase64())},
                                                       {"mimeType", "image/jpeg"}},
                                           textItem(text)}}};
        }, reply);
    });

    r.async.insert("auto_edit", [x](const QJsonObject &, const Tools::Reply &reply) {
        const Project &p = x->c.session().project();
        QList<MediaAsset> visuals;
        std::optional<MediaAsset> song;
        for (const MediaAsset &a : p.assets) {
            if (a.isOffline())
                continue;
            if (a.kind == "image" || (a.kind == "video" && a.duration >= 1))
                visuals << a;
            else if (a.kind == "audio" && a.duration >= 8 && (!song || a.duration > song->duration))
                song = a; // the song, not a sound effect: the longest of eight seconds or more
        }
        if (visuals.isEmpty())
            throw ToolError{QStringLiteral("There is no video or photo in the library to make a cut from.")};
        QObject *target = &x->jobs;
        x->pool.start([x, target, visuals, song, reply] {
            QList<autoplan::Source> sources;
            for (const MediaAsset &a : visuals)
                if (const auto analysis = analyze::analyzeClip(a.resolvedPath, a.kind))
                    sources.append({a, *analysis});
            std::optional<autoplan::Song> music;
            if (song)
                if (const auto analysis = analyze::analyzeMusic(song->resolvedPath))
                    music = autoplan::Song{*song, *analysis};
            const autoplan::Decision decision = autoplan::decide(sources, music);
            QMetaObject::invokeMethod(target, [x, decision, reply] {
                if (decision.shots.isEmpty())
                    return reply(failed(QStringLiteral("Couldn't find anything to make a cut from.")));
                const bool done = const_cast<EditSession &>(x->c.session()).change(QStringLiteral("Auto Edit"), [&decision](Project &project) {
                    // The library may have changed while the files were being studied.
                    for (const autoplan::Shot &s : decision.shots)
                        if (!project.asset(s.asset.id))
                            return false;
                    if (decision.song && !project.asset(decision.song->id))
                        return false;
                    autoplan::apply(project, decision);
                    return true;
                });
                if (!done)
                    return reply(failed(QStringLiteral("The library changed while the clips were being studied; run it again.")));
                x->c.endEdit();
                double length = 0;
                for (const autoplan::Shot &s : decision.shots)
                    length += s.duration;
                reply(jsonResult({{"shots", decision.shots.size()}, {"duration", round3(length)},
                                  {"music", decision.song ? decision.song->name : QStringLiteral("none")},
                                  {"bpm", round3(decision.bpm)}}));
            }, Qt::QueuedConnection);
        });
    });

    r.async.insert("analyze_media", [x](const QJsonObject &a, const Tools::Reply &reply) {
        const MediaAsset asset = assetArg(*x, a);
        const double length = number(a, "moment_length", 2, 0.1, 600);
        inBackground(*x, [asset, length] {
            if (asset.kind == QLatin1String("audio")) {
                const auto m = analyze::analyzeMusic(asset.resolvedPath);
                if (!m)
                    return failed(QStringLiteral("Couldn't find a beat in %1 (it needs at least six seconds of sound).").arg(asset.name));
                QJsonArray bars;
                for (int i = 0; i < m->beats.size() && bars.size() < 80; ++i)
                    if (m->isBarStart(i))
                        bars.append(round3(m->beats.at(i)));
                return jsonResult({{"bpm", round3(m->bpm)}, {"beat_length", round3(m->period())}, {"beat_count", m->beats.size()},
                                   {"first_beat", round3(m->beats.value(0))}, {"bar_starts", bars}});
            }
            const auto clip = analyze::analyzeClip(asset.resolvedPath, asset.kind);
            if (!clip)
                return failed(QStringLiteral("Couldn't look at %1.").arg(asset.name));
            const bool photo = asset.kind == QLatin1String("image");
            const double limit = photo ? clip->duration : asset.duration;
            QJsonArray moments;
            const QList<analyze::Moment> best = analyze::bestMoments(*clip, limit, length);
            for (const analyze::Moment &m : best)
                moments.append(QJsonObject{{"start", round3(m.start)}, {"end", round3(m.end)}, {"score", round3(m.score)}});
            double luma = 0;
            for (const analyze::Sample &s : clip->samples)
                luma += s.luma;
            QJsonObject out{{"duration", round3(std::min(clip->duration, limit))},
                            {"best_moments", moments},
                            {"average_brightness", round3(luma / double(clip->samples.size()))},
                            {"not_measured", QStringLiteral("faces and aesthetics (not available on Windows)")}};
            if (clip->created.isValid())
                out.insert("filmed", clip->created.toUTC().toString(Qt::ISODate));
            return jsonResult(out);
        }, reply);
    });

    r.async.insert("download_media", [x](const QJsonObject &a, const Tools::Reply &reply) {
        DownloadRequest request;
        request.url = QUrl(requiredString(a, "url").trimmed(), QUrl::StrictMode);
        request.name = optString(a, "name").value_or(QString());
        request.sourcePage = optString(a, "source_page").value_or(QString());
        request.licence = optString(a, "licence").value_or(QString());
        const QString project = x->s().filePath();
        request.folder = (project.isEmpty() ? QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
                                                  + QStringLiteral("/MogaVideoEdit")
                                            : QFileInfo(project).absolutePath())
            + QStringLiteral("/Downloaded Music");
        downloadAudio(request, &x->jobs, [x, reply](const QString &path, const QString &error) {
            if (path.isEmpty())
                return reply(failed(error));
            x->c.importUrls({QUrl::fromLocalFile(path)});
            for (const MediaAsset &m : x->s().project().assets)
                if (!m.isOffline() && QFileInfo(m.resolvedPath) == QFileInfo(path))
                    return reply(jsonResult({{"added", QJsonObject{{"id", m.id}, {"name", m.name}, {"kind", m.kind},
                                                                   {"duration", round3(m.duration)}, {"path", path},
                                                                   {"saved_to", path}}},
                                             {"note", "In the library now; add it with add_clip."}}));
            reply(failed(QStringLiteral("Downloaded it, but couldn't add it to the library.")));
        });
    });
}

} // namespace moga::mcp
