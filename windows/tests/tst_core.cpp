#include "projectio.h"

#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QTest>

using namespace moga;

namespace {

QString dataPath(const QString &name) { return QString::fromUtf8(MOGA_TEST_DATA) + QLatin1Char('/') + name; }

QByteArray readFile(const QString &path)
{
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
}

bool writeFile(const QString &path, const QByteArray &bytes)
{
    QFile f(path);
    return f.open(QIODevice::WriteOnly) && f.write(bytes) == bytes.size();
}

QJsonDocument json(const QByteArray &bytes) { return QJsonDocument::fromJson(bytes); }

QJsonObject sample(const QString &name) { return json(readFile(dataPath(name))).object(); }

QByteArray bytesOf(const QJsonObject &o) { return QJsonDocument(o).toJson(); }

// Returns `root` with the value at `path` (object keys and array indexes) replaced; an undefined
// value removes the key.
QJsonValue with(const QJsonValue &root, const QStringList &path, const QJsonValue &value)
{
    if (path.isEmpty())
        return value;
    const QString head = path.first();
    if (root.isArray()) {
        QJsonArray a = root.toArray();
        a.replace(head.toInt(), with(a.at(head.toInt()), path.mid(1), value));
        return a;
    }
    QJsonObject o = root.toObject();
    const QJsonValue next = with(o.value(head), path.mid(1), value);
    if (next.isUndefined())
        o.remove(head);
    else
        o.insert(head, next);
    return o;
}

// The sample keeps the absolute paths of the machine that made it; point them nowhere so only
// relativePath can find the media.
QJsonObject withForeignPaths(QJsonObject document)
{
    QJsonValue v = document;
    const int count = document.value("project").toObject().value("assets").toArray().size();
    for (int i = 0; i < count; ++i) {
        const QString name = v.toObject().value("project").toObject().value("assets").toArray()
                                 .at(i).toObject().value("name").toString();
        v = with(v, {"project", "assets", QString::number(i), "path"},
                 QStringLiteral("/Users/nadie/no-existe/%1.mp4").arg(name));
    }
    return v.toObject();
}

bool copyMedia(const QString &dir)
{
    for (const char *name : {"a_clip.mp4", "c_clip.mp4", "e_clip.mp4"})
        if (!QFile::copy(dataPath(name), dir + "/" + name))
            return false;
    return true;
}

} // namespace

class CoreTest : public QObject {
    Q_OBJECT

private slots:
    void loadsBasicSample()
    {
        QString error;
        const auto doc = loadProject(dataPath("basico.mogaproj"), &error);
        QVERIFY2(doc, qPrintable(error));
        const Project &p = doc->project;
        QCOMPARE(doc->version, 1);
        QVERIFY(p.width > 0 && p.height > 0 && p.fps > 0);
        QCOMPARE(p.assets.size(), qsizetype(3));
        QVERIFY(!p.clips.isEmpty());
        for (const Clip &c : p.clips) {
            QVERIFY(c.duration > 0);
            if (c.assetId)
                QVERIFY(p.asset(*c.assetId));
        }
    }

    void loadsPrecompSample()
    {
        QString error;
        const auto doc = loadProject(dataPath("precomp.mogaproj"), &error);
        QVERIFY2(doc, qPrintable(error));
        const Project &p = doc->project;
        QVERIFY(p.compositions);
        QCOMPARE(p.compositions->size(), 1);
        const Composition &intro = p.compositions->first();
        QCOMPARE(intro.name, QStringLiteral("Intro"));
        QCOMPARE(intro.clips.size(), qsizetype(2));

        int precomps = 0, transitions = 0;
        for (const Clip &c : p.clips) {
            if (c.precompId) {
                ++precomps;
                QCOMPARE(p.clipName(c), QStringLiteral("Intro"));
            }
            if (c.transitionIn) {
                ++transitions;
                QCOMPARE(c.transitionIn->kind, QStringLiteral("dissolve"));
                QCOMPARE(c.transitionIn->duration, 1.0);
            }
        }
        QCOMPARE(precomps, 1);
        QCOMPARE(transitions, 1);

        QCOMPARE(p.view(QString()).clips.size(), p.clips.size());
        QCOMPARE(p.view(intro.id).clips.size(), qsizetype(2));
        QCOMPARE(p.view(intro.id).duration(), 2.0);
    }

    void openCompositionUsesLiveTimeline()
    {
        QString error;
        auto doc = loadProject(dataPath("precomp.mogaproj"), &error);
        QVERIFY2(doc, qPrintable(error));
        Project &p = doc->project;
        const QString intro = p.compositions->first().id;
        // As saved by the Mac app while "Intro" is open: live fields are Intro, Main is set aside.
        p.mainCompSnapshot = p.view(QString());
        p.mainCompSnapshot->id = QStringLiteral("11111111-1111-1111-1111-111111111111");
        const qsizetype mainClips = p.clips.size();
        p.clips = {p.compositions->first().clips.first()};
        p.activeCompId = intro;

        const auto reread = parseDocument(serializeDocument(*doc), &error);
        QVERIFY2(reread, qPrintable(error));
        QCOMPARE(reread->project.view(intro).clips.size(), qsizetype(1));
        QCOMPARE(reread->project.view(intro).name, QStringLiteral("Intro"));
        QCOMPARE(reread->project.view(QString()).clips.size(), mainClips);
    }

    void roundTripIsSemanticallyEqual_data()
    {
        QTest::addColumn<QString>("file");
        QTest::newRow("basico") << QStringLiteral("basico.mogaproj");
        QTest::newRow("precomp") << QStringLiteral("precomp.mogaproj");
    }

    void roundTripIsSemanticallyEqual()
    {
        QFETCH(QString, file);
        QString error;
        auto doc = loadProject(dataPath(file), &error);
        QVERIFY2(doc, qPrintable(error));
        QCOMPARE(json(serializeDocument(*doc)), json(readFile(dataPath(file))));

        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QVERIFY(copyMedia(dir.path()));
        const QString room = dir.filePath("copia.room");
        QVERIFY(writeFile(room, readFile(dataPath(file))));
        auto copy = loadProject(room, &error);
        QVERIFY2(copy, qPrintable(error));
        QVERIFY2(saveProject(*copy, room, dir.path(), &error), qPrintable(error));
        QCOMPARE(json(readFile(room)), json(readFile(dataPath(file))));
    }

    void keepsFieldsThatAreNotModeled()
    {
        QJsonValue v = sample("precomp.mogaproj");
        const QJsonArray fixes{"EB15EC17-8925-469E-B3F0-EBD0702F1B9E",
                               QJsonArray{QJsonObject{{"start", 1.5}, {"text", "Hola ñandú"}}}};
        v = with(v, {"futuro"}, QJsonObject{{"a", 1}});
        v = with(v, {"project", "captionFixes"}, fixes);
        v = with(v, {"project", "videoTracks", "0", "color"}, "morado");
        v = with(v, {"project", "clips", "0", "fx"}, QJsonArray{QJsonObject{{"id", "blur"}, {"v", 0.1}}});
        v = with(v, {"project", "clips", "2", "transitionIn", "bias"}, 0.25);
        v = with(v, {"project", "compositions", "0", "camera3D"}, QJsonObject{{"fov", 40}});
        v = with(v, {"project", "compositions", "0", "clips", "0", "anim"}, QJsonObject{{"x", 1}});
        v = with(v, {"project", "assets", "0", "proxyPath"}, "/x/proxy.mp4");
        v = with(v, {"project", "markers"}, QJsonValue(QJsonValue::Null));
        const QByteArray original = bytesOf(v.toObject());

        QString error;
        const auto doc = parseDocument(original, &error);
        QVERIFY2(doc, qPrintable(error));
        QCOMPARE(json(serializeDocument(*doc)), json(original));
    }

    void editingChangesOnlyThatField()
    {
        QString error;
        auto doc = parseDocument(readFile(dataPath("precomp.mogaproj")), &error);
        QVERIFY2(doc, qPrintable(error));
        doc->project.clips[0].start = 0.5;
        const QJsonValue expected = with(sample("precomp.mogaproj"), {"project", "clips", "0", "start"}, 0.5);
        QCOMPARE(json(serializeDocument(*doc)).object(), expected.toObject());
    }

    void findsMediaByRelativePath()
    {
        QTemporaryDir dir;
        QVERIFY(copyMedia(dir.path()));
        const QString file = dir.filePath("movido.mogaproj");
        QVERIFY(writeFile(file, bytesOf(withForeignPaths(sample("basico.mogaproj")))));

        QString error;
        const auto doc = loadProject(file, &error);
        QVERIFY2(doc, qPrintable(error));
        for (const MediaAsset &a : doc->project.assets) {
            QVERIFY(!a.isOffline());
            QCOMPARE(QFileInfo(a.resolvedPath).canonicalPath(), QFileInfo(dir.path()).canonicalFilePath());
            QVERIFY(a.path.startsWith("/Users/nadie/")); // the authored path is preserved
        }
    }

    void reportsOfflineMedia()
    {
        QTemporaryDir dir;
        const QString file = dir.filePath("solo.mogaproj");
        QVERIFY(writeFile(file, bytesOf(withForeignPaths(sample("basico.mogaproj")))));
        QString error;
        const auto doc = loadProject(file, &error);
        QVERIFY2(doc, qPrintable(error));
        for (const MediaAsset &a : doc->project.assets)
            QVERIFY(a.isOffline());
    }

    void saveAsElsewhereKeepsMediaLinked()
    {
        QTemporaryDir dir;
        QVERIFY(copyMedia(dir.path()));
        QVERIFY(QDir(dir.path()).mkpath("sub/deep"));
        const QString file = dir.filePath("p.mogaproj");
        QJsonValue source = withForeignPaths(sample("basico.mogaproj"));
        source = with(source, {"project", "folders"},
                      QJsonArray{QJsonObject{{"id", "F"}, {"path", "/Users/nadie/media"}, {"relativePath", "media"}}});
        QVERIFY(writeFile(file, bytesOf(source.toObject())));

        QString error;
        auto doc = loadProject(file, &error);
        QVERIFY2(doc, qPrintable(error));
        const QString moved = dir.filePath("sub/deep/p.mogaproj");
        QVERIFY2(saveProject(*doc, moved, dir.path(), &error), qPrintable(error));

        const auto again = loadProject(moved, &error);
        QVERIFY2(again, qPrintable(error));
        for (const MediaAsset &a : again->project.assets) {
            QVERIFY(a.relativePath && a.relativePath->startsWith("../../"));
            QVERIFY(!a.isOffline());
        }
        QCOMPARE(again->project.raw.value("folders").toArray().at(0).toObject().value("relativePath").toString(),
                 QStringLiteral("../../media"));
    }

    void rejectsBrokenFiles_data()
    {
        QTest::addColumn<QByteArray>("bytes");
        const QJsonObject good = sample("precomp.mogaproj");
        const auto mutate = [&](const QStringList &path, const QJsonValue &value) {
            return bytesOf(with(good, path, value).toObject());
        };
        const QByteArray text = readFile(dataPath("precomp.mogaproj"));
        QByteArray huge = QJsonDocument(good).toJson(QJsonDocument::Compact);
        QVERIFY(huge.contains("\"width\":1280"));
        huge.replace("\"width\":1280", "\"width\":1e999");

        QTest::newRow("empty") << QByteArray();
        QTest::newRow("garbage") << QByteArray("\x00\xff\x13 not json", 12);
        QTest::newRow("truncated") << text.left(text.size() / 2);
        QTest::newRow("array root") << QByteArray("[1,2,3]");
        QTest::newRow("empty object") << QByteArray("{}");
        QTest::newRow("deep nesting") << QByteArray(200000, '[');
        QTest::newRow("1e999") << huge;
        QTest::newRow("newer version") << mutate({"version"}, 2);
        QTest::newRow("no project") << mutate({"project"}, QJsonValue(QJsonValue::Undefined));
        QTest::newRow("zero fps") << mutate({"project", "fps"}, 0);
        QTest::newRow("giant width") << mutate({"project", "width"}, 1e12);
        QTest::newRow("fractional height") << mutate({"project", "height"}, 720.5);
        QTest::newRow("negative duration") << mutate({"project", "clips", "0", "duration"}, -1);
        QTest::newRow("absurd start") << mutate({"project", "clips", "0", "start"}, 1e300);
        QTest::newRow("string as number") << mutate({"project", "clips", "0", "speed"}, "fast");
        QTest::newRow("clips not a list") << mutate({"project", "clips"}, 7);
        QTest::newRow("clip not an object") << mutate({"project", "clips", "0"}, 7);
        QTest::newRow("asset without path") << mutate({"project", "assets", "0", "path"}, QJsonValue(QJsonValue::Undefined));
        QTest::newRow("bad track kind") << mutate({"project", "videoTracks", "0", "kind"}, "smell");
        QTest::newRow("broken composition") << mutate({"project", "compositions", "0", "width"}, -5);
    }

    void rejectsBrokenFiles()
    {
        QFETCH(QByteArray, bytes);
        QString error;
        QVERIFY(!parseDocument(bytes, &error));
        QVERIFY(!error.isEmpty());
    }

    void survivesTruncationAnywhere()
    {
        const QByteArray text = readFile(dataPath("precomp.mogaproj")).trimmed();
        for (qsizetype n = 0; n < text.size(); n += 97) {
            QString error;
            QVERIFY(!parseDocument(text.left(n), &error));
        }
    }

    void reportsUnreadableFiles()
    {
        QString error;
        QVERIFY(!loadProject(dataPath("no-existe.mogaproj"), &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(isProjectFile("a.MOGAPROJ") && isProjectFile("b.room") && !isProjectFile("c.json"));
    }

    void failedSaveLeavesDocumentUntouched()
    {
        QString error;
        auto doc = loadProject(dataPath("basico.mogaproj"), &error);
        QVERIFY2(doc, qPrintable(error));
        const QByteArray before = serializeDocument(*doc);
        QTemporaryDir dir;
        QVERIFY(!saveProject(*doc, dir.filePath("no/such/dir/p.mogaproj"), MOGA_TEST_DATA, &error));
        QVERIFY(!error.isEmpty());
        QCOMPARE(serializeDocument(*doc), before);
    }
};

QTEST_GUILESS_MAIN(CoreTest)
#include "tst_core.moc"
