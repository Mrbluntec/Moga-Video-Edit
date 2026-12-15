// Robustness: Unicode and spaced paths, damaged or missing media, export cancellation and export errors.
#include "editsession.h"
#include "exporter.h"
#include "mixer.h"
#include "probe.h"
#include "renderer.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>
#include <QTest>

using namespace moga;

namespace {

Track track(const QString &id, const QString &kind)
{
    Track t;
    t.id = id;
    t.kind = kind;
    return t;
}

Project solidProject(double seconds)
{
    Project p;
    p.width = 160;
    p.height = 90;
    p.fps = 30;
    p.videoTracks = {track("V1", "video")};
    p.audioTracks = {track("A1", "audio")};
    Clip c;
    c.id = "s";
    c.kind = "solid";
    c.trackId = "V1";
    c.start = 0;
    c.duration = seconds;
    c.raw["color"] = QJsonObject{{"r", 0.2}, {"g", 0.4}, {"b", 0.8}, {"a", 1.0}};
    p.clips << c;
    return p;
}

QStringList leftovers(const QString &dir)
{
    QStringList found;
    for (const QFileInfo &f : QDir(dir).entryInfoList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden))
        if (f.fileName().startsWith(QLatin1String(".moga-")))
            found << f.fileName();
    return found;
}

QString sample()
{
    return QDir(QStringLiteral(MOGA_TEST_DATA)).filePath("a_clip.mp4");
}

MediaAsset videoAsset(const QString &id, const QString &path, double duration = 2)
{
    MediaAsset a;
    a.id = id;
    a.kind = "video";
    a.name = id;
    a.path = path;
    a.resolvedPath = path;
    a.duration = duration;
    a.width = 320;
    a.height = 180;
    a.fps = 30;
    a.hasAudio = true;
    return a;
}

} // namespace

class RobustTest : public QObject {
    Q_OBJECT
private slots:
    void unicodeAndSpacedPaths();
    void damagedMediaDoesNotImport();
    void damagedMediaRendersWithoutCrashing();
    void damagedMediaExportLeavesNothingBehind();
    void cancelLeavesNoPartialFile();
    void cancelKeepsThePreviousFile();
    void unusableDestinationsReportAnError();
    void readOnlyDestinationKeepsTheOriginal();
};

void RobustTest::unicodeAndSpacedPaths()
{
    QVERIFY(QFileInfo::exists(sample()));
    QTemporaryDir tmp;
    QVERIFY(tmp.isValid());
    const QString folder = QDir(tmp.path()).filePath(QString::fromUtf8("Mi carpeta ñandú café 日本語"));
    QVERIFY(QDir().mkpath(folder));
    const QString clipPath = QDir(folder).filePath(QString::fromUtf8("clip ñ é 日本.mp4"));
    QVERIFY(QFile::copy(sample(), clipPath));

    QString error;
    const auto info = probeMedia(clipPath, &error);
    QVERIFY2(info.has_value(), qPrintable(error));
    QCOMPARE(info->kind, QStringLiteral("video"));

    EditSession session;
    session.newProject(320, 180, 30);
    MediaAsset asset = videoAsset(QString(), clipPath, info->duration); // an empty id gets a UUID
    asset.width = info->width;
    asset.height = info->height;
    asset.fps = info->fps;
    const QString assetId = session.addAsset(asset);
    QVERIFY(!assetId.isEmpty());
    QVERIFY(!session.addClip(assetId, {}, 0).isEmpty());

    const QString projectPath = QDir(folder).filePath(QString::fromUtf8("proyecto ñ 日本.mogaproj"));
    QVERIFY2(session.save(projectPath, &error), qPrintable(error));
    QVERIFY(QFileInfo::exists(projectPath));

    EditSession loaded;
    QVERIFY2(loaded.load(projectPath, &error), qPrintable(error));
    QCOMPARE(loaded.project().assets.size(), 1);
    QVERIFY(!loaded.project().assets.first().isOffline());
    QCOMPARE(QFileInfo(loaded.project().assets.first().resolvedPath), QFileInfo(clipPath));

    // The whole folder moves: the saved relative path must still find the clip.
    const QString moved = QDir(tmp.path()).filePath(QString::fromUtf8("movida ñ 日本"));
    QVERIFY(QDir().rename(folder, moved));
    EditSession relocated;
    QVERIFY2(relocated.load(QDir(moved).filePath(QString::fromUtf8("proyecto ñ 日本.mogaproj")), &error), qPrintable(error));
    QVERIFY(!relocated.project().assets.first().isOffline());

    ExportOptions options;
    options.path = QDir(moved).filePath(QString::fromUtf8("salida ñ é 日本.mp4"));
    options.end = 0.5;
    QVERIFY2(exportMovie(relocated.project(), {}, options, nullptr, &error), qPrintable(error));
    const auto out = probeMedia(options.path, &error);
    QVERIFY2(out.has_value(), qPrintable(error));
    QVERIFY(out->duration > 0.3);
    QVERIFY(leftovers(moved).isEmpty());
}

void RobustTest::damagedMediaDoesNotImport()
{
    QTemporaryDir tmp;
    QVERIFY(tmp.isValid());
    const QString zero = QDir(tmp.path()).filePath("zero.mp4");
    QVERIFY(QFile(zero).open(QIODevice::WriteOnly));
    QCOMPARE(QFileInfo(zero).size(), 0);
    const QString garbage = QDir(tmp.path()).filePath("garbage.mp4");
    {
        QFile f(garbage);
        QVERIFY(f.open(QIODevice::WriteOnly));
        QByteArray bytes(8192, 0);
        for (int i = 0; i < bytes.size(); ++i)
            bytes[i] = char((i * 131 + 7) & 0xff);
        f.write(bytes);
    }
    const QString missing = QDir(tmp.path()).filePath("missing.mp4");
    const QString directory = QDir(tmp.path()).filePath("folder.mp4");
    QVERIFY(QDir().mkpath(directory));
    for (const QString &path : {zero, garbage, missing, directory}) {
        QString error;
        QVERIFY2(!probeMedia(path, &error).has_value(), qPrintable(path));
        QVERIFY2(!error.isEmpty(), qPrintable(path));
    }
}

void RobustTest::damagedMediaRendersWithoutCrashing()
{
    QTemporaryDir tmp;
    QVERIFY(tmp.isValid());
    const QString zero = QDir(tmp.path()).filePath("zero.mp4");
    QVERIFY(QFile(zero).open(QIODevice::WriteOnly));
    const QString cut = QDir(tmp.path()).filePath("cut.mp4"); // the first bytes of a real clip
    {
        QFile source(sample());
        QVERIFY(source.open(QIODevice::ReadOnly));
        QFile f(cut);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(source.read(4096));
    }
    Project p = solidProject(2);
    p.assets << videoAsset("z", zero) << videoAsset("c", cut) << videoAsset("gone", QString()); // "gone" is offline
    p.assets.last().path = QStringLiteral("Z:/no/existe/gone.mp4");
    int n = 0;
    for (const QString &id : {QStringLiteral("z"), QStringLiteral("c"), QStringLiteral("gone")}) {
        Clip c;
        c.id = QStringLiteral("v%1").arg(n);
        c.kind = "video";
        c.trackId = "V1";
        c.start = 0;
        c.duration = 2;
        c.assetId = id;
        p.clips << c;
        Clip a = c;
        a.id = QStringLiteral("a%1").arg(n++);
        a.kind = "audio";
        a.trackId = "A1";
        p.clips << a;
    }
    QVERIFY(p.assets.last().isOffline());
    FrameRenderer renderer;
    for (const double t : {0.0, 0.5, 1.9}) {
        const QImage frame = renderer.render(p, {}, t, QSize(160, 90));
        QVERIFY(!frame.isNull());
        QCOMPARE(frame.size(), QSize(160, 90));
    }
    AudioMixer mixer;
    std::vector<float> block(1024 * 2, 1.f);
    mixer.mix(p, {}, 0.5, 1024, block.data());
    for (const float v : block)
        QVERIFY(std::isfinite(v));
}

void RobustTest::damagedMediaExportLeavesNothingBehind()
{
    QTemporaryDir tmp;
    QVERIFY(tmp.isValid());
    const QString zero = QDir(tmp.path()).filePath("zero.mp4");
    QVERIFY(QFile(zero).open(QIODevice::WriteOnly));
    Project p = solidProject(1);
    p.assets << videoAsset("z", zero);
    Clip c;
    c.id = "v";
    c.kind = "video";
    c.trackId = "V1";
    c.start = 0;
    c.duration = 1;
    c.assetId = "z";
    p.clips << c;
    ExportOptions options;
    options.path = QDir(tmp.path()).filePath("out.mp4");
    QString error;
    const bool ok = exportMovie(p, {}, options, nullptr, &error); // may succeed (black) or fail: never crash
    QVERIFY(leftovers(tmp.path()).isEmpty());
    QCOMPARE(QFileInfo::exists(options.path), ok);
    if (!ok)
        QVERIFY(!error.isEmpty());
}

void RobustTest::cancelLeavesNoPartialFile()
{
    QTemporaryDir tmp;
    QVERIFY(tmp.isValid());
    const Project p = solidProject(6);
    ExportOptions options;
    options.path = QDir(tmp.path()).filePath(QString::fromUtf8("cancelada ñ.mp4"));
    QString error;
    int calls = 0;
    const bool ok = exportMovie(p, {}, options, [&](double v) { ++calls; return v < 0.3; }, &error);
    QVERIFY(!ok);
    QVERIFY(calls > 1);
    QVERIFY(!error.isEmpty());
    QVERIFY(!QFileInfo::exists(options.path));
    QVERIFY(leftovers(tmp.path()).isEmpty());
    QCOMPARE(QDir(tmp.path()).entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden).size(), 0);

    // The same for a PNG sequence: the folder it was to fill must not appear.
    ExportOptions sequence;
    sequence.path = QDir(tmp.path()).filePath("frames");
    sequence.sequence = true;
    QVERIFY(!exportMovie(p, {}, sequence, [](double v) { return v < 0.3; }, &error));
    QVERIFY(!QFileInfo::exists(sequence.path));
    QVERIFY(leftovers(tmp.path()).isEmpty());
}

void RobustTest::cancelKeepsThePreviousFile()
{
    QTemporaryDir tmp;
    QVERIFY(tmp.isValid());
    const QString target = QDir(tmp.path()).filePath("keep.mp4");
    {
        QFile f(target);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("previous export");
    }
    ExportOptions options;
    options.path = target;
    QString error;
    QVERIFY(!exportMovie(solidProject(6), {}, options, [](double v) { return v < 0.3; }, &error));
    QFile f(target);
    QVERIFY(f.open(QIODevice::ReadOnly));
    QCOMPARE(f.readAll(), QByteArray("previous export"));
    QVERIFY(leftovers(tmp.path()).isEmpty());
}

void RobustTest::unusableDestinationsReportAnError()
{
    QTemporaryDir tmp;
    QVERIFY(tmp.isValid());
    const Project p = solidProject(1);
    QString error;
    ExportOptions options;

    options.path = QDir(tmp.path()).filePath("no/existe/out.mp4"); // folder missing
    QVERIFY(!exportMovie(p, {}, options, nullptr, &error));
    QVERIFY(!error.isEmpty());
    QVERIFY(!QFileInfo::exists(QDir(tmp.path()).filePath("no")));

    const QString file = QDir(tmp.path()).filePath("plain.txt"); // a file where a folder should be
    QVERIFY(QFile(file).open(QIODevice::WriteOnly));
    options.path = file + "/out.mp4";
    error.clear();
    QVERIFY(!exportMovie(p, {}, options, nullptr, &error));
    QVERIFY(!error.isEmpty());

    options.path = tmp.path(); // a folder as the destination
    error.clear();
    QVERIFY(!exportMovie(p, {}, options, nullptr, &error));
    QVERIFY(!error.isEmpty());

    options.path.clear();
    error.clear();
    QVERIFY(!exportMovie(p, {}, options, nullptr, &error));
    QVERIFY(!error.isEmpty());
    QVERIFY(leftovers(tmp.path()).isEmpty());
}

void RobustTest::readOnlyDestinationKeepsTheOriginal()
{
    QTemporaryDir tmp;
    QVERIFY(tmp.isValid());
    const QString target = QDir(tmp.path()).filePath("locked.mp4");
    {
        QFile f(target);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("locked");
    }
    QVERIFY(QFile::setPermissions(target, QFileDevice::ReadOwner));
    ExportOptions options;
    options.path = target;
    QString error;
    const bool ok = exportMovie(solidProject(1), {}, options, nullptr, &error);
    QVERIFY(QFile::setPermissions(target, QFileDevice::ReadOwner | QFileDevice::WriteOwner));
    if (!ok) { // expected on Windows: a read-only file is not replaced
        QVERIFY(!error.isEmpty());
        QFile f(target);
        QVERIFY(f.open(QIODevice::ReadOnly));
        QCOMPARE(f.readAll(), QByteArray("locked"));
    }
    QVERIFY(leftovers(tmp.path()).isEmpty());
    qInfo("read-only destination: export %s", ok ? "replaced it" : "refused it");
}

QTEST_MAIN(RobustTest)
#include "tst_robust.moc"
