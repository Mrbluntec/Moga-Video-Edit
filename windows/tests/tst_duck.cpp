#include "editsession.h"
#include "mixer.h"
#include <QTest>
#include <cmath>
#include <vector>

using namespace moga;

class DuckTest : public QObject {
    Q_OBJECT
private slots:
    void controls()
    {
        EditSession session;
        session.newProject();
        const QString a = session.addTrack("audio");
        const QString b = session.addTrack("audio");
        QVERIFY(!session.setDucking(a,a,-12));
        QVERIFY(!session.setDucking(a,b,-61));
        QVERIFY(session.setDucking(b,a,-18));
        QCOMPARE(session.project().audioTracks.last().duckDB, -18.0);
        QVERIFY(session.undo());
        QVERIFY(!session.project().audioTracks.last().duckUnder);
        QVERIFY(session.redo());
        QVERIFY(session.removeTrack(a));
        QVERIFY(!session.project().audioTracks.last().duckUnder);
    }

    void envelope()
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
        for (int n = 0; n < 2; ++n) {
            Track t;
            t.id = QString::number(n);
            t.kind = "audio";
            p.audioTracks.append(t);
            Clip clip;
            clip.id = "clip" + t.id;
            clip.trackId = t.id;
            clip.kind = "audio";
            clip.assetId = asset.id;
            clip.duration = n ? 1 : 3;
            clip.start = n ? 1 : 0;
            clip.gainDB = n ? 12 : -6;
            p.clips.append(clip);
        }
        // Subtract the voice bus to isolate attenuation of the music.
        AudioMixer mixer;
        auto mix = [&]() {
            std::vector<float> data(3 * AudioMixer::kSampleRate * 2);
            mixer.mix(p, {}, 0, 3 * AudioMixer::kSampleRate, data.data());
            return data;
        };
        p.audioTracks[1].gainDB = -36;
        p.audioTracks[1].muted = true;
        const auto music = mix();
        p.audioTracks[0].duckUnder = "1";
        p.audioTracks[0].duckDB = -12;
        QVERIFY(mix() == music);
        p.audioTracks[1].muted = false;
        const auto both = mix();
        p.audioTracks[0].muted = true;
        const auto voice = mix();
        auto ratio = [&](double at) {
            double a = 0, b = 0;
            for (int n = int(at * 96000); n < int(at * 96000) + 960; ++n) {
                a += std::abs(both[n] - voice[n]);
                b += std::abs(music[n]);
            }
            return a / b;
        };
        QVERIFY(ratio(0.5) > 0.99);
        QVERIFY(ratio(0.92) < 0.85 && ratio(0.92) > 0.4);
        QVERIFY(std::abs(ratio(1.45) - 0.2512) < 0.01);
        QVERIFY(ratio(2.25) > 0.5 && ratio(2.25) < 0.8);
        QVERIFY(ratio(2.7) > 0.99);
    }
};
QTEST_GUILESS_MAIN(DuckTest)
#include "tst_duck.moc"
