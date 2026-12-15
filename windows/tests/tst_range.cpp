#include "editsession.h"
#include "exporter.h"
#include "mixer.h"
#include "probe.h"
#include "projectio.h"
#include "renderer.h"

#include <QFileInfo>
#include <QTemporaryDir>
#include <QTest>
#include <cmath>
#include <vector>

using namespace moga;

class TestRange : public QObject {
    Q_OBJECT
    using Action = EditSession::RangeAction;

private slots:
    void editAndPersist()
    {
        EditSession s;
        s.newProject(320, 180, 30);
        QVERIFY(!s.addSolid(0).isEmpty());
        QVERIFY(!s.markRange(Action::SetIn, -1));
        QVERIFY(s.markRange(Action::SetIn, 1.01));
        QCOMPARE(s.project().inPoint.value_or(-1), 1.0);
        QVERIFY(!s.markRange(Action::SetIn, 1));
        QVERIFY(s.markRange(Action::SetOut, 2));
        QVERIFY(s.markRange(Action::SetIn, 2));
        QVERIFY(!s.project().outPoint);
        QVERIFY(s.undo());
        QString error;
        const auto doc = parseDocument(serializeDocument(s.document()), &error);
        QVERIFY2(doc.has_value(), qPrintable(error));
        const auto range = markedRange(doc->project, 5);
        QCOMPARE(range.start, 1.0);
        QCOMPARE(range.end, 2.0);
        QVERIFY(!markedRange(doc->project, 0.5).valid());
        QVERIFY(s.markRange(Action::SetOut, 0.5));
        QVERIFY(!s.project().inPoint);
        QVERIFY(s.markRange(Action::Clear));
        QVERIFY(!s.project().inPoint && !s.project().outPoint);
        QVERIFY(s.undo());
        QVERIFY(s.redo());
    }

    void transparentProRes()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        EditSession session;
        session.newProject(320, 180, 30);
        QVERIFY(!session.addSolid(0.2, {1, 0, 0, 0.5}, 0.2).isEmpty());
        QVERIFY(!session.addSolid(0.4, {0, 1, 0, 1}, 0.2).isEmpty());
        Project p = session.project();
        ExportOptions options;
        options.alpha = true;
        options.path = dir.filePath("invalid.mp4");
        QString error;
        QVERIFY(!exportMovie(p, {}, options, {}, &error));
        QVERIFY(!QFileInfo::exists(options.path));
        options.path = dir.filePath("alpha.mov");
        QVERIFY2(exportMovie(p, {}, options, {}, &error), qPrintable(error));

        MediaAsset asset;
        asset.id = "alpha";
        asset.kind = "video";
        asset.duration = 0.6;
        asset.resolvedPath = options.path;
        p.assets = {asset};
        Clip video;
        video.id = "overlay";
        video.kind = "video";
        video.trackId = p.videoTracks.first().id;
        video.assetId = asset.id;
        video.duration = asset.duration;
        p.clips = {video};
        FrameRenderer renderer;
        auto pixel = [&](double time) {
            return renderer.render(p, {}, time, QSize(320, 180), true).pixelColor(160, 90);
        };
        QVERIFY(pixel(0.1).alpha() < 4);
        const auto middle = pixel(0.3);
        QVERIFY(std::abs(middle.alpha() - 128) < 5);
        QVERIFY(middle.red() > 220);
        QVERIFY(pixel(0.5).alpha() > 250);
    }

    void exportInterval()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        EditSession session;
        session.newProject(320, 180, 30);
        QVERIFY(!session.addSolid(0, {1, 0, 0, 1}, 1).isEmpty());
        QVERIFY(!session.addSolid(1, {0, 1, 0, 1}, 1).isEmpty());
        QVERIFY(session.markRange(Action::SetIn, 1));
        QVERIFY(session.markRange(Action::SetOut, 1.5));
        Project p = session.project();
        MediaAsset asset;
        asset.id = "tone";
        asset.kind = "video";
        asset.hasAudio = true;
        asset.duration = 5;
        asset.resolvedPath = QString::fromUtf8(MOGA_TEST_DATA) + "/a_clip.mp4";
        p.assets = {asset};
        Track track;
        track.id = "A1";
        track.kind = "audio";
        p.audioTracks = {track};
        Clip audio;
        audio.id = "sound";
        audio.kind = "audio";
        audio.trackId = track.id;
        audio.assetId = asset.id;
        audio.start = 1;
        audio.duration = 1;
        p.clips.append(audio);
        const auto range = markedRange(p, 2);
        ExportOptions options;
        options.path = dir.filePath("range.mov");
        options.start = range.start;
        options.end = range.end;
        QString error;
        QVERIFY2(exportMovie(p, {}, options, {}, &error), qPrintable(error));
        const auto info = probeMedia(options.path, &error);
        QVERIFY2(info.has_value(), qPrintable(error));
        QVERIFY(info->hasAudio);
        QVERIFY(std::abs(info->duration - 0.5) < 0.005);

        p.assets[0].resolvedPath = options.path;
        p.assets[0].duration = info->duration;
        audio.start = 0;
        audio.duration = info->duration;
        Clip video = audio;
        video.id = "picture";
        video.kind = "video";
        video.trackId = p.videoTracks.first().id;
        p.clips = {video, audio};
        FrameRenderer renderer;
        const auto frame = renderer.render(p, {}, 0.1, QSize(320, 180));
        QVERIFY(!frame.isNull());
        QVERIFY(frame.pixelColor(160, 90).green() > 180);
        AudioMixer mixer;
        std::vector<float> samples(9600);
        mixer.mix(p, {}, 0.1, 4800, samples.data());
        double energy = 0;
        for (float v : samples)
            energy += v * v;
        QVERIFY(energy > 0.001);
    }
};

QTEST_MAIN(TestRange)
#include "tst_range.moc"
