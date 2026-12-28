// The @ mentions of a Magic request: the self-test cases of the Mac app, replicated one to one
// (App/SelfTest.swift: MARKER MENTIONS, MENTION FOLDER and the mentions block of the long local
// brief test, adapted to this port's model).
#include "mentions.h"

#include <QJsonArray>
#include <QJsonObject>
#include <QSet>
#include <QTest>
#include <QUuid>

#include <algorithm>
#include <cmath>

using namespace moga;
using namespace moga::mentions;

namespace {

Project projectWithTracks()
{
    Project p;
    for (int i = 0; i < 2; ++i) {
        Track video;
        video.kind = QStringLiteral("video");
        video.id = QStringLiteral("v%1").arg(i);
        p.videoTracks.append(video);
        Track audio;
        audio.kind = QStringLiteral("audio");
        audio.id = QStringLiteral("a%1").arg(i);
        p.audioTracks.append(audio);
    }
    return p;
}

MediaAsset asset(const QString &name, const QString &path = QString())
{
    MediaAsset a;
    a.id = QUuid::createUuid().toString(QUuid::WithoutBraces).toUpper();
    a.path = path.isEmpty() ? QStringLiteral("/tmp/") + name : path;
    a.name = name;
    a.kind = QStringLiteral("video");
    a.duration = 10;
    a.width = 1920;
    a.height = 1080;
    a.fps = 30;
    return a;
}

// The markers (or folders, or both) of the mention kind among the hits found.
bool hasKind(const QList<Hit> &hits, Mention kind)
{
    for (const Hit &hit : hits)
        if (hit.kind == kind)
            return true;
    return false;
}

QList<Hit> findIn(const QString &text, const Project &p)
{
    return moga::mentions::find(text, mediaAssets(p), clipLabels(p), markerLabels(p), folderLabels(p));
}

Project folderProject(MediaAsset &a, MediaAsset &b, MediaAsset &c, MediaAsset &d)
{
    Project p = projectWithTracks();
    a = asset(QStringLiteral("a.mov"), QStringLiteral("/tmp/er-shoot/Drone/a.mov"));
    a.resolvedPath = a.path;
    b = asset(QStringLiteral("b.mov"), QStringLiteral("/tmp/er-shoot/Drone/Day 2/b.mov"));
    b.resolvedPath = b.path;
    c = asset(QStringLiteral("c.mov"), QStringLiteral("/tmp/er-shoot/c.mov"));
    c.resolvedPath = c.path;
    d = asset(QStringLiteral("d.mov"), QStringLiteral("/tmp/er-other/Drone/d.mov"));
    d.resolvedPath = d.path;
    p.assets = QList<MediaAsset>{a, b, c, d};
    QJsonArray folders;
    folders.append(QJsonObject{{"id", QStringLiteral("s")}, {"path", QStringLiteral("/tmp/er-shoot")}});
    folders.append(QJsonObject{{"id", QStringLiteral("o")}, {"path", QStringLiteral("/tmp/er-other")}});
    p.raw.insert(QStringLiteral("folders"), folders);
    return p;
}

} // namespace

class TestMentions : public QObject {
    Q_OBJECT

private slots:
    // SelfTest test14 (MARKER MENTIONS): labels, name/colour/bare word forms, addresses, and the
    // markers written as their time, read back as a span; a title's time reads the same way.
    void markers()
    {
        Project p = projectWithTracks();
        Marker jump;
        jump.id = QStringLiteral("m-jump");
        jump.time = 12.4;
        jump.name = QStringLiteral("Jump");
        Marker green;
        green.id = QStringLiteral("m-green");
        green.time = 20;
        green.tint = QStringLiteral("green");
        Marker big;
        big.id = QStringLiteral("m-big");
        big.time = 25;
        big.name = QStringLiteral("Big drop");
        p.markers = QList<Marker>{jump, green, big};
        const QList<MarkerLabel> labels = markerLabels(p);
        QCOMPARE(labels.size(), 3);
        QCOMPARE(labels.at(0).name, QStringLiteral("Jump"));
        QCOMPARE(labels.at(1).name, QStringLiteral("Green marker"));
        QCOMPARE(labels.at(2).name, QStringLiteral("Big drop"));

        QVERIFY(hasKind(findIn(QStringLiteral("title at @Jump"), p), Mention::Marker));
        QVERIFY(hasKind(findIn(QStringLiteral("at @marker:Green marker"), p), Mention::Marker));
        QVERIFY(hasKind(findIn(QStringLiteral("from @big drop on"), p), Mention::Marker));
        QVERIFY(!hasKind(findIn(QStringLiteral("email me@Jump"), p), Mention::Marker));
        QVERIFY(!hasKind(findIn(QStringLiteral("nothing @else here"), p), Mention::Marker));

        QCOMPARE(markersAsTimes(QStringLiteral("slow-mo from @Jump to @marker:Green marker"), p),
                 QStringLiteral("slow-mo from 0:12.4 to 0:20"));
        QCOMPARE(markersAsTimes(QStringLiteral("add a title at @Big drop"), p), QStringLiteral("add a title at 0:25"));
        const std::optional<Span> span = spanOf(markersAsTimes(QStringLiteral("slow-mo from @Jump to @marker:Green marker"), p),
                                                p.fps);
        QVERIFY(span.has_value());
        QVERIFY(std::abs(span->start - 12.4) < 0.01);
        QVERIFY(std::abs(span->end - 20) < 0.01);
    }

    // SelfTest test14 (fileWins): a file named like a marker wins over it.
    void fileBeatsMarker()
    {
        Project p = projectWithTracks();
        Marker marker;
        marker.time = 5;
        marker.name = QStringLiteral("Jump");
        p.markers = QList<Marker>{marker};
        p.assets = QList<MediaAsset>{asset(QStringLiteral("Jump.mov"))};
        const QList<Hit> hits = findIn(QStringLiteral("use @Jump"), p);
        QCOMPARE(hits.size(), 1);
        QCOMPARE(hits.first().kind, Mention::MediaAsset);
        QCOMPARE(hits.first().id, p.assets.first().id);
    }

    // The mentions block of the long local brief test: the sentence in order, @media:, plain()
    // wording, and the typed times with their non-times.
    void sentenceMentions()
    {
        Project p = projectWithTracks();
        MediaAsset img = asset(QStringLiteral("IMG_1607.MOV"));
        img.kind = QStringLiteral("image");
        MediaAsset beach = asset(QStringLiteral("Beach day.mov"));
        p.assets = QList<MediaAsset>{img, beach};
        const QList<MediaName> media = mediaAssets(p);
        QCOMPARE(media.size(), 2); // one per library file; the bare forms match inside find()

        const QString text = QStringLiteral("Tighten @Selected, open on @img_1607 then @in-out and @Beach day.mov. me@x.com @nothing @playheads");
        const QList<Hit> hits = moga::mentions::find(text, media);
        QCOMPARE(hits.size(), 4);
        QCOMPARE(hits.at(0).kind, Mention::Selected);
        QCOMPARE(hits.at(1).kind, Mention::MediaAsset);
        QCOMPARE(hits.at(1).id, img.id);
        QCOMPARE(hits.at(2).kind, Mention::Range);
        QCOMPARE(hits.at(3).kind, Mention::MediaAsset);
        QCOMPARE(hits.at(3).id, beach.id);

        const QList<Hit> mediaHits = moga::mentions::find(QStringLiteral("open on @media:img_1607 now"), media);
        QCOMPARE(mediaHits.size(), 1);
        QCOMPARE(mediaHits.first().id, img.id);
        QCOMPARE(mediaHits.first().location, 8);
        QCOMPARE(mediaHits.first().length, 15);

        QCOMPARE(moga::mentions::plain(QStringLiteral("cut @selected at @playhead with @IMG_1607"), media),
                 QStringLiteral("cut the selected clips at the playhead with IMG_1607.MOV"));

        // The typed times (Mac MagicTimes), exactly as that test numbers them.
        const auto near = [](double a, double b) { return std::abs(a - b) < 1e-6; };
        const std::optional<Span> timecode =
            spanOf(QStringLiteral("between 00:00:05:15 and 00:00:06:00 find a better clip"), 30);
        QVERIFY(timecode.has_value());
        QVERIFY(near(timecode->start, 5.5) && near(timecode->end, 6.0));
        QVERIFY(spanOf(QStringLiteral("from 5s to 6.5 seconds"), 30).has_value());
        QCOMPARE(spanOf(QStringLiteral("from 5s to 6.5 seconds"), 30)->end, 6.5);
        QCOMPARE(spanOf(QStringLiteral("cut 0:05 to 0:06"), 30)->start, 5.0);
        QVERIFY(!spanOf(QStringLiteral("make it 0:30 long"), 30).has_value());
        QVERIFY(!spanOf(QStringLiteral("make it 30s, fast"), 30).has_value());
        const QList<Typed> moments = times(QStringLiteral("at 1:02:30"), 30);
        QCOMPARE(moments.size(), 1);
        QCOMPARE(moments.first().seconds, 3750.0);
        const QList<Typed> length = times(QStringLiteral("make it 0:30"), 30);
        QCOMPARE(length.size(), 1);
        QCOMPARE(length.first().seconds, 30.0);
        QCOMPARE(length.first().unitOnly, false);
        QCOMPARE(times(QStringLiteral("cut 5 secs here"), 30).first().unitOnly, true);
    }

    // SelfTest test46 (MENTION FOLDER): the folder tree of this port, labels, :only and the phrases.
    void folders()
    {
        MediaAsset a, b, c, d;
        const Project p = folderProject(a, b, c, d);
        const QList<FolderLabel> labels = folderLabels(p);
        QSet<QString> names;
        for (const FolderLabel &f : labels)
            names.insert(f.name);
        const QSet<QString> expectedNames{QStringLiteral("er-shoot"), QStringLiteral("er-shoot / Drone"),
                                          QStringLiteral("Day 2"), QStringLiteral("er-other"),
                                          QStringLiteral("er-other / Drone")};
        QCOMPARE(names, expectedNames);

        const FolderLabel *drone = nullptr, *root = nullptr;
        for (const FolderLabel &f : labels) {
            if (f.path == QLatin1String("/tmp/er-shoot/Drone"))
                drone = &f;
            if (f.path == QLatin1String("/tmp/er-shoot"))
                root = &f;
        }
        QVERIFY(drone && root);
        QVERIFY(drone->files.contains(a.id) && drone->files.contains(b.id));
        QVERIFY(root->files.contains(a.id) && root->files.contains(b.id) && root->files.contains(c.id));
        QCOMPARE(root->direct, QStringList{c.id});
        QVERIFY(root->hasSubfolders());
        QVERIFY(drone->hasSubfolders()); // a sits in Drone itself, b in Day 2 under it

        const QList<Hit> found = findIn(QStringLiteral("cut a promo from @folder:er-shoot / Drone please"), p);
        QCOMPARE(found.size(), 1);
        QCOMPARE(found.first().kind, Mention::Folder);
        QCOMPARE(found.first().path, drone->path);
        QVERIFY(!found.first().only);

        const QList<Hit> caseHit = findIn(QStringLiteral("use @folder:day 2"), p);
        QCOMPARE(caseHit.first().path, QLatin1String("/tmp/er-shoot/Drone/Day 2"));

        QCOMPARE(moga::mentions::plain(QStringLiteral("use @folder:Day 2 now"), mediaAssets(p),
                                       clipLabels(p), markerLabels(p), labels),
                 QStringLiteral("use the files in the folder er-shoot / Drone / Day 2 (b.mov) now"));
        QCOMPARE(moga::mentions::plain(QStringLiteral("use @folder:er-shoot:only"), mediaAssets(p),
                                       clipLabels(p), markerLabels(p), labels),
                 QStringLiteral("use the files directly in the folder er-shoot (c.mov)"));

        //"@folder:…:only" offered where folders sit inside, with the whole token counted.
        const QList<Hit> onlyFind = findIn(QStringLiteral("cut from @folder:er-shoot:only now"), p);
        QCOMPARE(onlyFind.first().kind, Mention::Folder);
        QVERIFY(onlyFind.first().only);
        QCOMPARE(onlyFind.first().location, 9);
        QCOMPARE(onlyFind.first().length, 21);

        // What the request means for the files of the folder: its own, or everything inside it.
        QCOMPARE(root->filesFor(QStringLiteral("use @folder:er-shoot only, no subfolders")), QStringList{c.id});
        QSet<QString> all;
        for (const QString &id : root->filesFor(QStringLiteral("make a promo from @folder:er-shoot")))
            all.insert(id);
        QCOMPARE(all, (QSet<QString>{a.id, b.id, c.id}));

        // The phrases of the request that say "only what is directly in this folder" (test46 asks).
        for (const char *ask : {"directly in", "top level", "only this folder", "no subfolder",
                                "not the folders inside", "not nested"})
            QVERIFY(onlyDirect(QLatin1String(ask)));
        QVERIFY(!onlyDirect(QStringLiteral("make a promo from @folder:footage")));
    }
};

#include "tst_mentions.moc"
QTEST_GUILESS_MAIN(TestMentions)
