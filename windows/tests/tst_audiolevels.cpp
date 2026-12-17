// Batch F: the mixer's meter levels and the track level.
#include "editsession.h"
#include "mixer.h"

#include <QTest>

#include <cmath>
#include <vector>

using namespace moga;

class AudioLevelsTest : public QObject {
    Q_OBJECT
private slots:
    void trackLevel()
    {
        EditSession session;
        session.newProject();
        const QString track = session.addTrack("audio");
        const auto gain = [&] { return session.project().audioTracks.last().gainDB; };
        QVERIFY(session.setTrackGain(track, -9));
        QCOMPARE(gain(), -9.0);
        QVERIFY(session.setTrackGain(track, 99));
        QCOMPARE(gain(), 12.0);
        QVERIFY(!session.setTrackGain(track, std::nan("")));
        QVERIFY(!session.setTrackGain("nada", -3));
        QVERIFY(session.undo());
        QCOMPARE(gain(), -9.0);
        QVERIFY(session.undo());
        QCOMPARE(gain(), 0.0);
    }

    void peaks()
    {
        Project p;
        p.width = 320;
        p.height = 180;
        p.fps = 30;
        MediaAsset asset;
        asset.id = "a";
        asset.kind = "video";
        asset.hasAudio = true;
        asset.duration = 5;
        asset.resolvedPath = QString::fromUtf8(MOGA_TEST_DATA) + "/a_clip.mp4";
        p.assets.append(asset);
        Track t;
        t.id = "t";
        t.kind = "audio";
        p.audioTracks.append(t);
        Clip clip;
        clip.id = "c";
        clip.trackId = t.id;
        clip.kind = "audio";
        clip.assetId = asset.id;
        clip.duration = 3;
        p.clips.append(clip);

        AudioMixer mixer;
        const int frames = AudioMixer::kSampleRate / 2;
        std::vector<float> out(frames * 2), plain(frames * 2);
        const auto measure = [&] {
            AudioLevels levels;
            mixer.mix(p, {}, 0.5, frames, out.data(), &levels);
            return levels;
        };
        const AudioLevels full = measure();
        float peak = 0;
        for (int i = 0; i < frames; ++i)
            peak = std::max(peak, std::abs(out[i * 2]));
        QVERIFY(peak > 0.01f);
        QVERIFY(std::abs(full.value("t")[0] - peak) < 1e-5f);
        QVERIFY(std::abs(full.value(QString())[0] - peak) < 1e-5f);
        mixer.mix(p, {}, 0.5, frames, plain.data()); // metering does not change the sound
        QCOMPARE(plain, out);

        p.audioTracks[0].gainDB = -20;
        QVERIFY(std::abs(measure().value("t")[0] - peak / 10) < 1e-4f);
        p.audioTracks[0].muted = true;
        const AudioLevels silent = measure();
        QVERIFY(!silent.contains("t"));
        QCOMPARE(silent.value(QString())[0], 0.f);
    }
};

QTEST_GUILESS_MAIN(AudioLevelsTest)
#include "tst_audiolevels.moc"
