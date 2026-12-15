// File > Package Project: the project plus only the media it uses, into one portable folder.

#include "editsession.h"
#include "packager.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>
#include <QTest>

using namespace moga;

namespace {

QString dataPath(const char *name) { return QDir(QStringLiteral(MOGA_TEST_DATA)).filePath(QString::fromLatin1(name)); }

MediaAsset videoAsset(const QString &path, const QString &name)
{
    MediaAsset a;
    a.path = path;
    a.name = name;
    a.kind = QStringLiteral("video");
    a.duration = 5;
    a.width = 1280;
    a.height = 720;
    a.fps = 30;
    a.hasAudio = true;
    return a;
}

} // namespace

class PackageTest : public QObject {
    Q_OBJECT
private slots:
    void collectsOnlyUsedMediaAndRelinks()
    {
        QTemporaryDir work;
        QVERIFY(work.isValid());
        QVERIFY(QDir(work.path()).mkpath("media"));
        QVERIFY(QFile::copy(dataPath("a_clip.mp4"), work.filePath("media/a.mp4")));
        QVERIFY(QFile::copy(dataPath("c_clip.mp4"), work.filePath("media/unused.mp4")));

        EditSession s;
        const QString used = s.addAsset(videoAsset(work.filePath("media/a.mp4"), "a"));
        const QString idle = s.addAsset(videoAsset(work.filePath("media/unused.mp4"), "unused"));
        QVERIFY(!used.isEmpty() && !idle.isEmpty());
        QVERIFY(!s.addClip(used, {}, 0).isEmpty());
        QCOMPARE(s.project().assets.size(), 2);

        const QString dest = work.filePath("Packaged Show");
        const PackageResult r = packageProject(s.document(), dest);
        QVERIFY2(r.ok, qPrintable(r.error));
        QCOMPARE(r.copied, 1);
        QVERIFY(r.missing.isEmpty());
        QCOMPARE(QFileInfo(r.projectPath).fileName(), QString("Packaged Show.mogaproj"));
        QVERIFY(QFileInfo(dest + "/Assets/a.mp4").isFile());
        QVERIFY(!QFileInfo(dest + "/Assets/unused.mp4").exists()); // only what the timeline uses
        QCOMPARE(QFileInfo(dest + "/Assets/a.mp4").size(), QFileInfo(work.filePath("media/a.mp4")).size());
        QCOMPARE(s.project().assets.size(), 2); // the open project is not touched

        EditSession t;
        QString error;
        QVERIFY2(t.load(r.projectPath, &error), qPrintable(error));
        QCOMPARE(t.project().assets.size(), 1);
        QCOMPARE(t.project().clips.size(), s.project().clips.size());
        const MediaAsset &a = t.project().assets.first();
        QCOMPARE(a.relativePath.value_or(QString()), QString("Assets/a.mp4"));
        QVERIFY(!a.isOffline());
        QVERIFY(QFileInfo(a.path).absoluteFilePath().startsWith(QFileInfo(dest).absoluteFilePath()));

        // Moved somewhere else (the originals gone): the relative paths still find the media.
        QTemporaryDir elsewhere;
        QVERIFY(elsewhere.isValid());
        QVERIFY(QDir(elsewhere.path()).mkpath("Show/Assets"));
        QVERIFY(QFile::copy(r.projectPath, elsewhere.filePath("Show/Show.mogaproj")));
        QVERIFY(QFile::copy(dest + "/Assets/a.mp4", elsewhere.filePath("Show/Assets/a.mp4")));
        QVERIFY(QDir(dest).removeRecursively());
        EditSession moved;
        QVERIFY2(moved.load(elsewhere.filePath("Show/Show.mogaproj"), &error), qPrintable(error));
        QVERIFY(!moved.project().assets.first().isOffline());
    }

    void reportsMissingMediaAndRefusesBadFolders()
    {
        QTemporaryDir work;
        QVERIFY(work.isValid());
        QVERIFY(QDir(work.path()).mkpath("media"));
        QVERIFY(QFile::copy(dataPath("a_clip.mp4"), work.filePath("media/a.mp4")));
        EditSession s;
        const QString id = s.addAsset(videoAsset(work.filePath("media/a.mp4"), "a"));
        QVERIFY(!s.addClip(id, {}, 0).isEmpty());
        QVERIFY(QFile::remove(work.filePath("media/a.mp4")));
        // Offline now: reload so the asset is unresolved.
        QString error;
        QVERIFY2(s.save(work.filePath("p.mogaproj"), &error), qPrintable(error));
        EditSession t;
        QVERIFY2(t.load(work.filePath("p.mogaproj"), &error), qPrintable(error));
        QVERIFY(t.project().assets.first().isOffline());
        const PackageResult r = packageProject(t.document(), work.filePath("out"));
        QVERIFY2(r.ok, qPrintable(r.error));
        QCOMPARE(r.copied, 0);
        QCOMPARE(r.missing, QStringList{QString("a")});

        QVERIFY(!packageProject(t.document(), QString()).ok);
    }
};

QTEST_GUILESS_MAIN(PackageTest)
#include "tst_package.moc"
