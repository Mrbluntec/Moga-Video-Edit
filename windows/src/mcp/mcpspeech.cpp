// get_transcript, set_captions and search_media. Listening runs on the controller's worker thread; the reply
// waits for it, as on the Mac.
#include "mcpinternal.h"

#include "captiontrack.h"

#include <QJsonDocument>
#include <QSet>

#include <algorithm>
#include <memory>

namespace moga::mcp {

namespace {

double round3(double v) { return std::round(v * 1000) / 1000; }

QJsonObject textResult(const QString &text, bool isError = false)
{
    QJsonObject r{{"content", QJsonArray{QJsonObject{{"type", "text"}, {"text", text}}}}};
    if (isError)
        r.insert("isError", true);
    return r;
}
QJsonObject jsonResult(const QJsonObject &o)
{
    return textResult(QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact)));
}

bool hasSound(const MediaAsset &a) { return a.kind == QLatin1String("audio") || (a.kind == QLatin1String("video") && a.hasAudio); }

QJsonObject transcriptJson(const Transcript &t, const MediaAsset &a, bool words)
{
    QJsonObject d{{"asset_id", a.id}, {"name", a.name}, {"duration", round3(a.duration)}};
    if (t.words.isEmpty()) {
        d.insert("status", "no_speech");
        d.insert("note", "Nobody talks in it (or only music or noise).");
        return d;
    }
    d.insert("status", "ready");
    d.insert("language", t.language);
    d.insert("times", "Seconds in the file. A clip plays the file from its source_start. Word times are estimates.");
    QJsonArray sentences, pauses;
    for (const Transcript::Sentence &s : t.sentences())
        sentences.append(QJsonObject{{"start", round3(s.start)}, {"end", round3(s.end)}, {"text", s.text}});
    d.insert("sentences", sentences);
    double at = 0;
    const auto pause = [&pauses](double from, double to) {
        if (to - from >= 0.5)
            pauses.append(QJsonObject{{"start", round3(from)}, {"end", round3(to)}});
    };
    for (const Transcript::Word &w : t.words) {
        pause(at, w.start);
        at = std::max(at, w.end);
    }
    pause(at, a.duration);
    d.insert("pauses", pauses);
    if (words) {
        QJsonArray list;
        for (const Transcript::Word &w : t.words)
            list.append(QJsonArray{round3(w.start), round3(w.end), w.text});
        d.insert("words", list);
    }
    return d;
}

QJsonValue captionsJson(Context &ctx)
{
    const Project &p = ctx.s().project();
    if (!captions::hasTrack(p))
        return QJsonValue(QJsonValue::Null);
    const captions::Style s = captions::style(p);
    const auto blocks = ctx.c.captionBlocks();
    QJsonArray ids, list;
    for (const Clip &c : captions::captionedClips(p, ctx.view()))
        ids.append(c.id);
    for (qsizetype i = 0; i < std::min<qsizetype>(60, blocks.size()); ++i)
        list.append(QJsonObject{{"start", round3(blocks.at(i).start)}, {"end", round3(blocks.at(i).end)},
                                {"text", blocks.at(i).text()}});
    return QJsonObject{{"hidden", captions::hidden(p)}, {"size", s.size}, {"position", s.y}, {"highlight", s.highlight},
                       {"clip_ids", ids}, {"count", int(blocks.size())}, {"captions", list}};
}

// The style, visibility and word fixes of set_captions, inside the caller's undo step.
void applyCaptionArgs(Context &ctx, const QJsonObject &a, const QList<QPair<double, QString>> &edits)
{
    if (const auto v = optNumber(a, "size"))
        ctx.c.setCaptionStyle(QStringLiteral("size"), std::clamp(*v, 28.0, 140.0));
    if (const auto v = optNumber(a, "position"))
        ctx.c.setCaptionStyle(QStringLiteral("position"), std::clamp(*v, 0.1, 0.95));
    if (const auto v = optBool(a, "highlight"))
        ctx.c.setCaptionStyle(QStringLiteral("highlight"), *v);
    if (const auto v = optBool(a, "hidden"))
        ctx.c.setCaptionStyle(QStringLiteral("hidden"), *v);
    // Each edit finds its caption as the captions were before any of them.
    const auto shown = ctx.c.captionBlocks();
    QList<QPair<QString, QString>> fixes;
    for (const auto &[at, text] : edits) {
        const captions::Block *near = nullptr;
        for (const captions::Block &b : shown)
            if (at >= b.start && at < b.end) {
                near = &b;
                break;
            }
        if (!near)
            for (const captions::Block &b : shown)
                if (at >= b.start - 0.5 && at < b.end + 0.5) {
                    near = &b;
                    break;
                }
        if (!near)
            throw ToolError{QStringLiteral("No caption at %1s.").arg(at, 0, 'f', 2)};
        fixes << qMakePair(near->id, text);
    }
    for (const auto &[id, text] : std::as_const(fixes))
        ctx.c.setCaptionText(id, text);
}

} // namespace

void registerSpeech(Registry &r, Context &ctx)
{
    Context *x = &ctx;

    r.async.insert("get_transcript", [x](const QJsonObject &a, const Tools::Reply &reply) {
        const QString wanted = requiredString(a, "asset_id");
        const bool words = optBool(a, "words").value_or(false);
        const MediaAsset *found = nullptr;
        for (const MediaAsset &m : x->s().project().assets)
            if (m.id.compare(wanted, Qt::CaseInsensitive) == 0 || m.name == wanted)
                found = &m;
        if (!found)
            throw ToolError{QStringLiteral("No library item with id %1. list_media has them.").arg(wanted)};
        const MediaAsset asset = *found;
        if (asset.isOffline())
            throw ToolError{QStringLiteral("%1 is offline: its file can't be found.").arg(asset.name)};
        if (!hasSound(asset))
            return reply(jsonResult({{"asset_id", asset.id}, {"status", "no_sound"},
                                     {"note", QStringLiteral("%1 has no sound.").arg(asset.name)}}));
        const auto answer = [x, asset, words, reply](const QString &error) {
            const auto t = x->c.transcriptOf(asset.id);
            if (t)
                return reply(jsonResult(transcriptJson(*t, asset, words)));
            reply(jsonResult({{"asset_id", asset.id},
                              {"status", x->c.speechProblem().isEmpty() ? "failed" : "unavailable"},
                              {"note", error}}));
        };
        x->c.transcribe(asset.id, answer);
    });

    r.async.insert("set_captions", [x](const QJsonObject &a, const Tools::Reply &reply) {
        const QStringList given = stringList(a, "clip_ids");
        QSet<QString> picked;
        for (const QString &id : given) {
            const Composition view = x->view();
            const Clip *c = findClip(view, id);
            if (!c)
                throw ToolError{QStringLiteral("No clip %1. get_project lists them.").arg(id)};
            picked.insert(c->id);
        }
        const Project &p = x->s().project();
        if (optBool(a, "remove").value_or(false)) {
            if (picked.isEmpty()) {
                if (!captions::hasTrack(p))
                    throw ToolError{QStringLiteral("There are no captions to remove.")};
                x->c.removeCaptionTrack();
            } else {
                selectOnly(*x, picked.values());
                x->c.removeCaptions();
            }
            return reply(jsonResult({{"captions", captionsJson(*x)}}));
        }
        const Composition view = x->view();
        QSet<QString> targets = picked.isEmpty()
            ? (captions::hasTrack(p) ? QSet<QString>() : captions::defaultTargets(p, view))
            : captions::targets(view, picked);
        for (const Clip &c : view.clips)
            for (const Track &t : view.audioTracks)
                if (t.id == c.trackId && t.locked)
                    targets.remove(c.id);
        if (!picked.isEmpty() && targets.isEmpty())
            throw ToolError{QStringLiteral("Those clips have no sound to caption.")};
        if (!captions::hasTrack(p) && targets.isEmpty())
            throw ToolError{QStringLiteral("There's no one talking to caption: give clip_ids of clips with speech.")};

        QList<QPair<double, QString>> edits;
        for (const QJsonValue &v : a.value("edit").toArray()) {
            const QJsonObject e = v.toObject();
            if (!e.value("at").isDouble() || !e.value("text").isString())
                throw ToolError{QStringLiteral("Each edit needs at (timeline seconds) and text.")};
            edits << qMakePair(e.value("at").toDouble(), e.value("text").toString());
        }

        // What's said in them is heard first, so the captions are there when this returns.
        QStringList assets;
        for (const Clip &c : view.clips)
            if (targets.contains(c.id) && c.assetId && !assets.contains(*c.assetId) && !x->c.transcriptOf(*c.assetId))
                assets << *c.assetId;
        if (!assets.isEmpty() && !x->c.speechProblem().isEmpty())
            throw ToolError{x->c.speechProblem()};
        const QString comp = x->s().activeCompositionId();
        const auto finish = [x, a, targets, edits, comp, reply](const QString &error) {
            if (!error.isEmpty())
                return reply(textResult(error, true));
            if (x->s().activeCompositionId() != comp)
                return reply(textResult(QStringLiteral("Another composition was opened while listening; nothing changed."), true));
            try {
                EditScope undo(*x, QStringLiteral("Captions"));
                if (!targets.isEmpty())
                    x->c.captionClips(targets);
                applyCaptionArgs(*x, a, edits);
            } catch (const ToolError &e) {
                return reply(textResult(e.message, true));
            }
            reply(jsonResult({{"captions", captionsJson(*x)}}));
        };
        if (assets.isEmpty())
            return finish({});
        auto left = std::make_shared<int>(int(assets.size()));
        auto failure = std::make_shared<QString>();
        for (const QString &id : std::as_const(assets))
            x->c.transcribe(id, [left, failure, finish](const QString &error) {
                if (!error.isEmpty())
                    *failure = error;
                if (--*left == 0)
                    finish(*failure);
            });
    });

    r.sync.insert("search_media", [x](const QJsonObject &a) -> QJsonValue {
        const QString shows = optString(a, "shows").value_or(QString()).trimmed().toLower();
        const QString said = optString(a, "said").value_or(QString()).trimmed();
        if (shows.isEmpty() && said.isEmpty())
            throw ToolError{QStringLiteral("Give shows and/or said.")};
        static const QStringList filler{"a", "an", "the", "of", "in", "on", "at", "with"};
        QStringList words = shows.split(QLatin1Char(' '), Qt::SkipEmptyParts);
        words.removeIf([](const QString &w) { return filler.contains(w); });
        QJsonArray found;
        int unheard = 0;
        for (const MediaAsset &m : x->s().project().assets) {
            QJsonObject hit{{"asset_id", m.id}, {"name", m.name}};
            if (!words.isEmpty()) {
                const QString text = (m.name + QLatin1Char(' ') + mediaNote(m)).toLower();
                if (!std::all_of(words.cbegin(), words.cend(), [&text](const QString &w) { return text.contains(w); }))
                    continue;
            }
            if (!said.isEmpty()) {
                if (!hasSound(m))
                    continue;
                const auto t = x->c.transcriptOf(m.id);
                if (!t) {
                    ++unheard;
                    continue;
                }
                const auto places = t->occurrences(said);
                if (places.isEmpty())
                    continue;
                QJsonArray list;
                for (qsizetype i = 0; i < std::min<qsizetype>(10, places.size()); ++i)
                    list.append(QJsonObject{{"start", round3(places.at(i).start)}, {"end", round3(places.at(i).end)},
                                            {"words", places.at(i).text}});
                hit.insert("said", list);
            }
            found.append(hit);
        }
        QJsonObject out{{"found", found}, {"times", "Seconds in each file, like source_start."}};
        QStringList notes;
        if (!words.isEmpty())
            notes << QStringLiteral("shows was matched against file names and note_media notes only (no picture tagging on Windows)");
        if (unheard > 0)
            notes << QStringLiteral("%1 haven't been heard yet (get_transcript hears one now)").arg(unheard);
        if (!notes.isEmpty())
            out.insert("note", notes.join(QStringLiteral("; ")) + QLatin1Char('.'));
        return out;
    });
}

} // namespace moga::mcp
