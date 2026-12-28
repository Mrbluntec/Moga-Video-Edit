// The local Magic improve of an existing edit (Mac Magic/LocalImprover.swift): the contract cases of
// the Mac's selftest (App/SelfTest.swift test63), replicated 1:1 semantically: a plan with music, one
// following a recipe, a recipe longer than the edit is, named media only, and a sound effect guard.
// A plan's edits are applied to a copy of the project, like the Mac's `var q = p; for task ...`.
#include "editsession.h"
#include "editops.h"
#include "localimprove.h"

#include <QJsonObject>
#include <QSet>
#include <QTest>

#include <algorithm>
#include <cmath>

using namespace moga;

namespace {

constexpr double kEps = 1e-6;

// Sharp in the middle of each 10-second file, soft at the ends, as the Mac's fixture is. The Mac's
// synthetic samples dip under zero (log1p would be NaN there); Windows never measures a negative
// sharpness (it is a variance), so the fixture keeps the shape with the negative tail clamped at 0.
analyze::ClipAnalysis analysis()
{
    analyze::ClipAnalysis a;
    a.duration = 10;
    for (double t = 0; t <= 10 + kEps; t += 0.25) {
        analyze::Sample s;
        s.time = t;
        s.luma = 0.45;
        s.sharpness = std::max(0.0, 400.0 - 30.0 * (t - 5) * (t - 5));
        s.motion = 0.01;
        s.color = 0.3;
        a.samples << s;
    }
    return a;
}

analyze::MusicAnalysis musicAnalysis()
{
    analyze::MusicAnalysis m;
    m.duration = 60;
    m.bpm = 120; // a beat every half second; bars of four beats, phase 0
    for (int i = 0; i < 120; ++i) {
        m.beats << i / 2.0;
        m.energy << 0.5;
    }
    m.barPhase = 0;
    return m;
}

struct Fixture {
    Project project;
    MediaAsset a, b, songAsset;
    QString v1, v2, v3, a1;

    Fixture()
    {
        a.id = editops::newId();
        a.name = "A";
        a.kind = "video";
        a.duration = 10;
        a.width = 1920;
        a.height = 1080;
        a.fps = 30;
        b = a;
        b.id = editops::newId();
        b.name = "B";
        songAsset.id = editops::newId();
        songAsset.name = "Song";
        songAsset.kind = "audio";
        songAsset.duration = 60;
        songAsset.hasAudio = true;

        Track v0, up, top, t;
        v0.kind = up.kind = top.kind = "video";
        t.kind = "audio";
        v0.id = "video-main";
        up.id = "video-upper";
        top.id = "video-top";
        t.id = "audio-main";
        project.width = 1920;
        project.height = 1080;
        project.fps = 30;
        project.videoTracks << v0 << up << top;
        project.audioTracks << t;
        v2 = up.id;
        v3 = top.id;
        project.assets << a << b << songAsset;
        v1 = v0.id;
        a1 = t.id;
    }

    Clip shot(const MediaAsset &asset, double start, double length, double source) const
    {
        Clip c = EditSession::blankClip(QStringLiteral("video"), v1, start, length);
        c.assetId = asset.id;
        c.sourceStart = source;
        return c;
    }

    void buildTimeline()
    {
        Clip song = EditSession::blankClip(QStringLiteral("audio"), a1, 0, 30);
        song.assetId = songAsset.id;
        project.clips = QList<Clip>{shot(a, 0, 5, 0), shot(b, 5, 5, 0), shot(a, 10, 5, 0.5), shot(b, 15, 2, 6), song};
        for (const QString &track : {v2, v3}) {
            Clip text = EditSession::blankClip(QStringLiteral("text"), track, 0, 2);
            QJsonObject raw = text.raw;
            QJsonObject textJson = raw.value("text").toObject();
            textJson.insert("string", QStringLiteral("Hi"));
            raw.insert("text", textJson);
            text.raw = raw;
            project.clips << text;
        }
    }

    QList<Clip> mainClips(const Project &p) const
    {
        QList<Clip> out;
        for (const Clip &c : p.clips)
            if (c.trackId == v1)
                out << c;
        std::stable_sort(out.begin(), out.end(), [](const Clip &x, const Clip &y) { return x.start < y.start; });
        return out;
    }
};

bool onHalfBeats(const QList<Clip> &clips)
{
    for (const Clip &c : clips)
        if (std::abs(std::round(c.end() * 2) - c.end() * 2) > kEps)
            return false;
    return true;
}

bool gapless(const QList<Clip> &clips)
{
    if (clips.isEmpty() || std::abs(clips.first().start) > kEps)
        return false;
    for (qsizetype i = 0; i + 1 < clips.size(); ++i)
        if (std::abs(clips.at(i).end() - clips.at(i + 1).start) > kEps)
            return false;
    return true;
}

bool hasAsset(const Project &p, const QString &assetId)
{
    return std::any_of(p.clips.cbegin(), p.clips.cend(),
                       [&](const Clip &c) { return c.assetId && *c.assetId == assetId; });
}

bool hasText(const Project &p)
{
    return std::any_of(p.clips.cbegin(), p.clips.cend(), [](const Clip &c) { return c.kind == QLatin1String("text"); });
}

} // namespace

class LocalImprover : public QObject {
    Q_OBJECT

private slots:
    void nothingToImprove()
    {
        Fixture fx;
        QVERIFY(!localimprove::plan(fx.project, {}, {}, {}).has_value()); // no shots on the timeline
        fx.buildTimeline();
        fx.project.videoTracks.first().locked = true;
        QVERIFY(!localimprove::plan(fx.project, {}, {}, {}).has_value()); // the whole picture track locked
    }

    void theWholeContract()
    {
        Fixture fx;
        fx.buildTimeline();
        const QHash<QString, analyze::ClipAnalysis> analyses{{fx.a.id, analysis()}, {fx.b.id, analysis()}};
        const analyze::MusicAnalysis music = musicAnalysis();
        const auto outcome = localimprove::plan(fx.project, analyses, music, {});
        QVERIFY(outcome.has_value());
        QCOMPARE(outcome->message, QString());
        QVERIFY(outcome->notes.isEmpty());

        Project q = fx.project;
        localimprove::apply(q, outcome->plan);
        const QList<Clip> kept = fx.mainClips(q);
        int keptA = 0;
        bool trimmed = true;
        for (const Clip &c : kept) {
            keptA += c.assetId && *c.assetId == fx.a.id;
            trimmed = trimmed && c.duration <= 4.5 + kEps;
        }
        const Clip *song = nullptr;
        for (const Clip &c : q.clips)
            if (c.assetId && *c.assetId == fx.songAsset.id)
                song = &c;
        qsizetype texts = 0;
        for (const Clip &c : q.clips)
            texts += c.kind == QLatin1String("text");
        const double end = kept.last().end();
        const double onBar = std::round(end / 2) * 2;
        // Gaps closed, cuts on beats, the edit ending on a bar, one of the two A shots out, every shot
        // no longer than its best-60% trim, the song cut to fit and faded, one title left.
        QVERIFY(gapless(kept));
        QVERIFY(onHalfBeats(kept));
        QCOMPARE(onBar, end);
        QCOMPARE(keptA, 1);
        QVERIFY(trimmed);
        QVERIFY(song && std::abs(song->end() - end) < kEps && song->fadeOut > 0);
        QCOMPARE(texts, 1);
        // The same plan again: the planner has no state to forget.
        const auto again = localimprove::plan(fx.project, analyses, music, {});
        QVERIFY(again.has_value());
        QCOMPARE(again->plan.steps.size(), outcome->plan.steps.size());

        // 4 seconds, fast, Mono, no music, vertical.
        localimprove::Recipe recipe;
        recipe.seconds = 4;
        recipe.pace = localimprove::Pace::Fast;
        recipe.look = QStringLiteral("Mono");
        recipe.music = localimprove::Music::Off;
        recipe.frame = localimprove::Frame::Vertical;
        const auto fast = localimprove::plan(fx.project, analyses, {}, recipe);
        QVERIFY(fast.has_value());
        Project r = fx.project;
        localimprove::apply(r, fast->plan);
        const QList<Clip> keptFast = fx.mainClips(r);
        const double first = keptFast.first().start;
        const double lastEnd = keptFast.last().end();
        bool mono = true;
        for (const Clip &c : keptFast)
            mono = mono && c.raw.value("grade").toObject().value("look").toString() == QLatin1String("Mono");
        QVERIFY(std::abs(lastEnd - first - 4) <= 0.05);
        QVERIFY(mono);
        QCOMPARE(r.width, 1080);
        QCOMPARE(r.height, 1920);
        QVERIFY(r.settingsLocked);
        QVERIFY(!hasAsset(r, fx.songAsset.id)); // the music asked off, is off

        // Longer than the edit is now (after repeats come out): shots grow into their files, with no
        // gaps or overlaps, cuts on the beat, ending near the length asked for.
        localimprove::Recipe longer;
        longer.seconds = 25;
        const auto grown = localimprove::plan(fx.project, analyses, music, longer);
        QVERIFY(grown.has_value());
        Project g = fx.project;
        localimprove::apply(g, grown->plan);
        const QList<Clip> keptGrown = fx.mainClips(g);
        const double grownEnd = keptGrown.last().end();
        bool inFiles = true;
        for (const Clip &c : keptGrown)
            inFiles = inFiles && c.sourceStart >= -kEps && c.sourceStart + c.duration * c.speed <= 10 + kEps;
        QCOMPARE(keptGrown.size(), 3);
        QVERIFY(gapless(keptGrown));
        QVERIFY(inFiles);
        QVERIFY(std::abs(grownEnd - 25) <= 2);
        QVERIFY(grown->notes.isEmpty());

        // Named media ("only IMG_1607", "nothing else on the timeline"): those files' shots stay - both
        // copies, nothing else unasked - the gaps close, and titles and music go.
        localimprove::Recipe onlyA;
        onlyA.keepOnly = QSet<QString>{fx.a.id};
        onlyA.clearRest = true;
        const auto only = localimprove::plan(fx.project, analyses, music, onlyA);
        QVERIFY(only.has_value());
        Project o = fx.project;
        localimprove::apply(o, only->plan);
        const QList<Clip> keptOnly = fx.mainClips(o);
        QCOMPARE(keptOnly.size(), 2);
        for (const Clip &c : keptOnly)
            QVERIFY(c.assetId && *c.assetId == fx.a.id);
        QVERIFY(std::abs(keptOnly.first().start) < kEps);
        QVERIFY(std::abs(keptOnly.first().end() - keptOnly.last().start) < kEps);
        QVERIFY(std::abs(keptOnly.last().duration - 5) < kEps);
        QVERIFY(!hasText(o));
        QVERIFY(!hasAsset(o, fx.songAsset.id));
    }

    void soundEffectsLeadIntoEveryCut()
    {
        Fixture fx;
        fx.buildTimeline();
        MediaAsset whoosh = fx.a;
        whoosh.id = editops::newId();
        whoosh.name = "Whoosh 1";
        whoosh.kind = "audio";
        whoosh.duration = 1;
        whoosh.hasAudio = true;
        fx.project.assets << whoosh;
        const QHash<QString, analyze::ClipAnalysis> analyses{{fx.a.id, analysis()}, {fx.b.id, analysis()}};
        localimprove::Recipe recipe;
        recipe.soundEffects = true;
        recipe.onlyAsked = true;
        const auto outcome = localimprove::plan(fx.project, analyses, musicAnalysis(), recipe);
        QVERIFY(outcome.has_value());
        Project q = fx.project;
        localimprove::apply(q, outcome->plan);
        QList<Clip> placed;
        for (const Clip &c : q.clips)
            if (c.assetId && *c.assetId == whoosh.id)
                placed << c;
        std::stable_sort(placed.begin(), placed.end(), [](const Clip &x, const Clip &y) { return x.start < y.start; });
        QList<double> cutsNow;
        for (const Clip &c : fx.mainClips(q))
            cutsNow << c.end();
        if (!cutsNow.isEmpty())
            cutsNow.removeLast(); // the internal cuts, not the end of the edit
        QVERIFY(!placed.isEmpty() && placed.size() == cutsNow.size());
        // A whoosh leads into its cut: it finishes at or over the cut, and it started before it.
        for (qsizetype i = 0; i < placed.size(); ++i) {
            QVERIFY(placed.at(i).start < cutsNow.at(i));
            QVERIFY(placed.at(i).end() >= cutsNow.at(i) - kEps);
        }
        // One track for them all, and nothing else on it.
        QSet<QString> tracks;
        QSet<QString> placedIds;
        for (const Clip &c : placed) {
            tracks.insert(c.trackId);
            placedIds.insert(c.id);
        }
        QCOMPARE(tracks.size(), 1);
        for (const Clip &c : q.clips) {
            if (placedIds.contains(c.id))
                continue;
            QVERIFY2(c.trackId != placed.first().trackId, "nothing else on the sound effects' track");
        }
    }

    void oneUndoStepThroughTheSession()
    {
        Fixture fx;
        fx.buildTimeline();
        EditSession s;
        Document document;
        document.project = fx.project;
        s.setDocument(document, QString());
        const qsizetype before = s.project().clips.size();
        const QHash<QString, analyze::ClipAnalysis> analyses{{fx.a.id, analysis()}, {fx.b.id, analysis()}};
        const auto outcome = localimprove::plan(s.project(), analyses, musicAnalysis(), {});
        QVERIFY(outcome.has_value());
        QCOMPARE(s.change(QStringLiteral("Magic — Improve the Edit"), [&](Project &p) {
            localimprove::apply(p, outcome->plan);
            return true;
        }), true);
        QCOMPARE(s.project().clips.size(), before - 2); // a repeated shot and a doubled title out
        QCOMPARE(s.undoName(), QStringLiteral("Magic — Improve the Edit"));
        QVERIFY(s.undo());
        QCOMPARE(s.project().clips.size(), before);
        QVERIFY(s.redo());
        QCOMPARE(s.project().clips.size(), before - 2);
    }
};

QTEST_GUILESS_MAIN(LocalImprover)
#include "tst_localimprover.moc"
