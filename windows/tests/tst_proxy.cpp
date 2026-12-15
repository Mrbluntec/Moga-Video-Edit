#include "editsession.h"
#include "exporter.h"
#include "probe.h"
#include "proxy.h"

#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>
#include <QTest>

using namespace moga;

namespace {

QString dataPath(const QString &name) { return QString::fromUtf8(MOGA_TEST_DATA) + QLatin1Char('/') + name; }

MediaAsset probed(const QString &path, const QString &id)
{
    QString error;
    const auto info = probeMedia(path, &error);
    MediaAsset a;
    a.id = id;
    a.path = a.resolvedPath = path;
    a.name = QFileInfo(path).completeBaseName();
    if (info) {
        a.kind = info->kind;
        a.duration = info->duration;
        a.width = info->width;
        a.height = info->height;
        a.fps = info->fps;
        a.hasAudio = info->hasAudio;
    }
    return a;
}

} // namespace

class TestProxy : public QObject {
    Q_OBJECT
private slots:
    void proxiesAreFoundAgainAndUsedByDemand()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        setProxyFolder(dir.filePath("proxies"));

        // A 1280x720 video made from the small test clip.
        const QString big = dir.filePath("big.mp4");
        {
            EditSession scratch;
            scratch.newProject(1280, 720, 30);
            MediaAsset source = probed(dataPath("a_clip.mp4"), {});
            source.id.clear();
            const QString id = scratch.addAsset(source);
            QVERIFY(!scratch.addClip(id, {}, 0).isEmpty());
            ExportOptions options;
            options.path = big;
            QString error;
            QVERIFY2(exportMovie(scratch.project(), QString(), options, [](double) { return true; }, &error),
                     qPrintable(error));
        }
        MediaAsset asset = probed(big, "big");
        QCOMPARE(asset.kind, QString("video"));
        QVERIFY(asset.width >= 1280);
        QVERIFY(wantsProxy(asset));
        QVERIFY(existingProxy(big).isEmpty());
        QVERIFY(!proxyFingerprint(big).isEmpty());
        QCOMPARE(proxyFingerprint(big), proxyFingerprint(big));

        // The original has a demand; the small test clip is not worth a proxy.
        Project project;
        project.assets = {asset};
        Clip clip;
        clip.id = "c";
        clip.kind = "video";
        clip.trackId = "V1";
        clip.assetId = "big";
        clip.duration = asset.duration;
        project.clips = {clip};
        const double before = playbackDemand(project, QString());
        QVERIFY(before > 0);
        QVERIFY(!wantsProxy(probed(dataPath("a_clip.mp4"), "a")));

        double last = 0;
        QString error;
        QVERIFY2(makeProxy(asset, [&](double p) { last = p; return true; }, &error), qPrintable(error));
        QVERIFY(last > 0.5);
        const QString proxy = existingProxy(big);
        QVERIFY(!proxy.isEmpty());
        QVERIFY(QFileInfo(proxy).size() < QFileInfo(big).size() * 2);
        const auto info = probeMedia(proxy, &error);
        QVERIFY(info.has_value());
        QCOMPARE(info->width, 640);
        QCOMPARE(info->height, 360);
        QVERIFY(qAbs(info->duration - asset.duration) < 0.2);

        // With a proxy the preview asks the disk for nothing; the second request reuses it.
        QCOMPARE(playbackDemand(project, QString()), 0.0);
        QVERIFY(makeProxy(asset, [](double) { return true; }, &error));

        // Another file or another date is another fingerprint, so a stale proxy is never picked up.
        QFile touch(big);
        QVERIFY(touch.open(QIODevice::Append));
        touch.write("x");
        touch.close();
        QVERIFY(existingProxy(big).isEmpty());
    }

    void fingerprintIsCachedUntilTheFileChanges()
    {
        QTemporaryDir dir;
        const QString f = dir.filePath("f.bin");
        QFile file(f);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("abc");
        file.close();
        const int before = proxyFingerprintComputations();
        const QString first = proxyFingerprint(f);
        QVERIFY(!first.isEmpty());
        QCOMPARE(proxyFingerprintComputations(), before + 1);
        QCOMPARE(proxyFingerprint(f), first);
        QCOMPARE(proxyFingerprint(f), first);
        QCOMPARE(proxyFingerprintComputations(), before + 1); // served from the cache
        QVERIFY(file.open(QIODevice::Append));
        file.write("more");
        file.close();
        QVERIFY(proxyFingerprint(f) != first);
        QCOMPARE(proxyFingerprintComputations(), before + 2);
    }

    void fingerprintCacheIsBounded()
    {
        QTemporaryDir dir;
        int peak = 0;
        for (int i = 0; i < 4200; ++i) {
            QFile file(dir.filePath(QStringLiteral("f%1.bin").arg(i)));
            QVERIFY(file.open(QIODevice::WriteOnly));
            file.write("x");
            file.close();
            QVERIFY(!proxyFingerprint(file.fileName()).isEmpty());
            peak = qMax(peak, proxyFingerprintCacheSize());
        }
        QVERIFY(peak <= 4096);
        QVERIFY(proxyFingerprintCacheSize() <= 4096);
    }

    void cancelLeavesNothing()
    {
        QTemporaryDir dir;
        setProxyFolder(dir.filePath("proxies"));
        const QString big = dir.filePath("big.mp4");
        {
            EditSession scratch;
            scratch.newProject(1280, 720, 30);
            MediaAsset source = probed(dataPath("a_clip.mp4"), {});
            source.id.clear();
            const QString id = scratch.addAsset(source);
            scratch.addClip(id, {}, 0);
            ExportOptions options;
            options.path = big;
            QString error;
            QVERIFY(exportMovie(scratch.project(), QString(), options, [](double) { return true; }, &error));
        }
        const MediaAsset asset = probed(big, "big");
        QString error;
        QVERIFY(!makeProxy(asset, [](double) { return false; }, &error));
        QVERIFY(existingProxy(big).isEmpty());
    }

    void diskSpeedIsMeasured()
    {
        QVERIFY(measureReadMBps(dataPath("a_clip.mp4")) > 0);
        QCOMPARE(measureReadMBps(dataPath("missing.mp4")), 0.0);
        QVERIFY(!volumeName(dataPath("a_clip.mp4")).isEmpty());
    }
};

QTEST_MAIN(TestProxy)
#include "tst_proxy.moc"
