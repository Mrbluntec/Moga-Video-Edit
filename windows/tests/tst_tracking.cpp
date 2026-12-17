// Portions derived from Deathcore Studio (AGPL-3.0).
// Point and planar tracking on synthetic frames, the track written to the model, pitch shifting.
#include "editsession.h"
#include "loudness.h"
#include "pitchshift.h"
#include "tracking/planar_tracker.h"
#include "tracking/point_tracker.h"
#include "trackrun.h"

#include <QTest>

#include <cmath>

using namespace moga;
using namespace moga::tracking;

namespace {

constexpr int kW = 192, kH = 128;
constexpr double kPi = 3.14159265358979;

// A smooth, non-repeating texture: a sum of sines with irrational frequencies, defined everywhere.
float texture(double x, double y)
{
    return float(128 + 40 * std::sin(x * 0.21 + y * 0.13) + 35 * std::sin(x * 0.07 - y * 0.29 + 1.0)
                 + 30 * std::sin(x * 0.37 + y * 0.41 + 2.0) + 20 * std::sin(x * 0.53 - y * 0.17 + 3.0));
}

GrayImage shifted(double dx, double dy)
{
    GrayImage image(kW, kH);
    for (int y = 0; y < kH; ++y)
        for (int x = 0; x < kW; ++x)
            image.pixel(x, y) = texture(x - dx, y - dy);
    return image;
}

// Frame whose content went through `h` (a point p of the texture is at h(p)).
GrayImage through(const Homography &h)
{
    Homography inverse;
    if (!h.invert(inverse))
        return GrayImage(kW, kH);
    GrayImage image(kW, kH);
    for (int y = 0; y < kH; ++y)
        for (int x = 0; x < kW; ++x) {
            double sx = x, sy = y;
            inverse.apply(x, y, sx, sy);
            image.pixel(x, y) = texture(sx, sy);
        }
    return image;
}

MediaAsset videoAsset()
{
    MediaAsset a;
    a.path = QStringLiteral("/no/existe/v.mp4");
    a.name = "v";
    a.kind = "video";
    a.duration = 10;
    a.width = 1280;
    a.height = 720;
    a.fps = 30;
    return a;
}

// Dominant frequency of a mono signal (1 Hz scan of the Goertzel power around `guess`).
double frequency(const std::vector<float> &s, int from, int rate, double guess)
{
    double best = 0, bestPower = -1;
    for (double f = guess * 0.8; f <= guess * 1.25; f += 1.0) {
        double re = 0, im = 0;
        for (size_t i = size_t(from); i < s.size(); ++i) {
            const double a = 2 * kPi * f * double(i) / rate;
            re += s[i] * std::cos(a), im += s[i] * std::sin(a);
        }
        const double power = re * re + im * im;
        if (power > bestPower)
            bestPower = power, best = f;
    }
    return best;
}

} // namespace

class TstTracking : public QObject {
    Q_OBJECT
private slots:
    void pointTrackerRecoversShift()
    {
        const std::vector<double> times{0, 0.1, 0.2, 0.3, 0.4, 0.5};
        const FrameSource frames = [](int i) { return shifted(3.0 * i, -2.0 * i); };
        const Measurement m = measurePoint(times, 0, Region{0.5, 0.5, 0.3}, frames);
        QVERIFY(m.ok());
        QCOMPARE(m.samples.size(), size_t(6));
        QVERIFY(!m.lostAt);
        for (size_t i = 0; i < m.samples.size(); ++i) {
            QVERIFY2(std::abs(m.samples[i].dx * kW - 3.0 * double(i)) < 0.35, qPrintable(QString::number(i)));
            QVERIFY2(std::abs(m.samples[i].dy * kH + 2.0 * double(i)) < 0.35, qPrintable(QString::number(i)));
        }
    }

    void pointTrackerWorksBackwardsFromAMiddleAnchor()
    {
        const std::vector<double> times{0, 0.1, 0.2, 0.3, 0.4};
        const FrameSource frames = [](int i) { return shifted(2.0 * i, 1.0 * i); };
        const Measurement m = measurePoint(times, 2, Region{0.5, 0.5, 0.3}, frames);
        QCOMPARE(m.samples.size(), size_t(5));
        QVERIFY(std::abs(m.samples[0].dx * kW + 4.0) < 0.4); // frame 0 is 4 px left of the anchor
        QVERIFY(std::abs(m.samples[4].dx * kW - 4.0) < 0.4);
        QVERIFY(std::abs(m.samples[2].dx) < 1e-9);
    }

    void pointTrackerLosesAFeatureThatLeaves()
    {
        const std::vector<double> times{0, 0.1, 0.2};
        const FrameSource frames = [](int i) { return i == 0 ? shifted(0, 0) : GrayImage(kW, kH, 90.f); };
        const Measurement m = measurePoint(times, 0, Region{0.5, 0.5, 0.3}, frames);
        QVERIFY(m.lostAt.has_value());
    }

    void planarFitsAKnownHomography()
    {
        const Homography h = Homography::similarity(1.1, 20.0, 15.0, -9.0);
        std::vector<PointPair> pairs;
        for (double x : {10.0, 90.0, 170.0})
            for (double y : {8.0, 60.0, 120.0}) {
                PointPair p{x, y, 0, 0};
                h.apply(x, y, p.toX, p.toY);
                pairs.push_back(p);
            }
        const PlanarResult r = PlanarTracker().estimate(pairs, PlanarSettings());
        QVERIFY(r.tracked);
        for (const PointPair &p : pairs) {
            double x = 0, y = 0;
            r.transform.apply(p.fromX, p.fromY, x, y);
            QVERIFY(std::hypot(x - p.toX, y - p.toY) < 1e-3);
        }
    }

    void planarMeasurementRecoversMotion()
    {
        const std::vector<double> times{0, 0.1, 0.2, 0.3};
        std::vector<Homography> motion;
        for (int i = 0; i < 4; ++i)
            motion.push_back(Homography::similarity(1.0 + 0.01 * i, 1.5 * i, 2.0 * i, -1.0 * i));
        const FrameSource frames = [&](int i) { return through(motion[size_t(i)]); };
        const Measurement m = measurePlanar(times, frames);
        QVERIFY(m.ok());
        QCOMPARE(m.samples.size(), size_t(4));
        for (size_t i = 0; i < 4; ++i) {
            double px = 0, py = 0, ax = 0, ay = 0;
            motion[i].apply(kW / 2.0, kH / 2.0, px, py);
            motion[i].apply(kW / 2.0 + 1, kH / 2.0, ax, ay);
            const auto &s = m.samples[i];
            QVERIFY2(std::abs(s.dx * kW - (px - kW / 2.0)) < 0.6, qPrintable(QString::number(i)));
            QVERIFY2(std::abs(s.dy * kH - (py - kH / 2.0)) < 0.6, qPrintable(QString::number(i)));
            QVERIFY2(std::abs(s.rot - std::atan2(ay - py, ax - px) * 180 / kPi) < 0.6, qPrintable(QString::number(i)));
            QVERIFY2(std::abs(s.scl - std::hypot(ax - px, ay - py)) < 0.02, qPrintable(QString::number(i)));
        }
    }

    void sessionStoresTheTrackInOneUndoStep()
    {
        EditSession s;
        const QString asset = s.addAsset(videoAsset());
        const QString id = s.addClip(asset, {}, 0);
        QVERIFY(!id.isEmpty());
        QVERIFY(s.setTrackTarget(id, 0.4, 0.6, 0.2));
        QCOMPARE(s.trackData(id).value("x").toDouble(), 0.4);

        s.beginGesture("Track");
        QJsonArray samples;
        for (int i = 0; i <= 10; ++i)
            samples.append(QJsonObject{{"t", i * 0.1}, {"dx", 0.01 * i}, {"dy", -0.02 * i}, {"rot", 0.0}, {"scl", 1.0}});
        QVERIFY(s.setTrackData(id, QJsonObject{{"samples", samples}, {"anchor", 0.0}}));
        s.commitGesture();
        QCOMPARE(s.trackData(id).value("samples").toArray().size(), 11);
        QCOMPARE(s.trackData(id).value("x").toDouble(), 0.4); // the target stayed

        // Stabilize: the motion is cancelled with x/y keys, in one undo step.
        const int steps = int(s.undoName().size());
        Q_UNUSED(steps)
        QCOMPARE(s.applyTrack(id, {}, true), 1);
        const QJsonArray kx = s.keyframes(id, "x"), ky = s.keyframes(id, "y");
        QVERIFY(kx.size() >= 2);
        QCOMPARE(kx.size(), ky.size());
        QVERIFY(std::abs(kx.last().toObject().value("v").toDouble() + 0.1) < 0.02); // ~ -0.01 * 10 (smoothed ends)
        QVERIFY(std::abs(ky.last().toObject().value("v").toDouble() - 0.2) < 0.04);
        QVERIFY(s.undo());
        QVERIFY(s.keyframes(id, "x").isEmpty() && s.keyframes(id, "y").isEmpty());
        QVERIFY(s.redo());
        QVERIFY(!s.keyframes(id, "x").isEmpty());

        // Attach to another clip: it follows the target (+ sign).
        const QString other = s.addClip(asset, {}, 0);
        QCOMPARE(s.applyTrack(id, {other}, false), 1);
        QVERIFY(s.keyframes(other, "x").last().toObject().value("v").toDouble() > 0.05);

        QVERIFY(s.removeTrackData(id));
        QVERIFY(s.trackData(id).isEmpty());
        QVERIFY(!s.setTrackTarget("nada", 0.5, 0.5));
    }

    void trackPointNeedsATargetAndFootage()
    {
        EditSession s;
        const QString id = s.addClip(s.addAsset(videoAsset()), {}, 0);
        QString error;
        QVERIFY(trackPoint(s, id, std::nullopt, 0, -1, &error).isEmpty());
        QVERIFY(error.contains("target"));
        error.clear();
        QVERIFY(trackPoint(s, id, Region{}, 0, -1, &error).isEmpty()); // media is offline
        QVERIFY(error.contains("offline"));
        QVERIFY(!s.canUndo() || s.undoName() != QLatin1String("Track")); // a failed track leaves no step
    }

    void trackPointOnRealFootage()
    {
        EditSession s;
        MediaAsset a = videoAsset();
        a.resolvedPath = QString::fromUtf8(MOGA_TEST_DATA) + "/a_clip.mp4";
        const QString id = s.addClip(s.addAsset(a), {}, 0, std::nullopt, 1.0);
        QVERIFY(!id.isEmpty());
        s.markSaved();
        QString error;
        const QString note = trackPoint(s, id, Region{0.5, 0.5, 0.2}, 0, -1, &error);
        QVERIFY2(!note.isEmpty(), qPrintable(error));
        QVERIFY(s.trackData(id).value("samples").toArray().size() >= 2);
        QVERIFY(s.undo()); // the target and the measurement were ONE step
        QVERIFY(s.trackData(id).isEmpty());
    }

    void pitchShiftMovesTheTone()
    {
        constexpr int rate = 48000;
        for (const double semitones : {12.0, -12.0, 7.0}) {
            GranularPitch shifter(rate);
            std::vector<float> out;
            for (int i = 0; i < rate; ++i)
                out.push_back(shifter.process(float(0.5 * std::sin(2 * kPi * 440.0 * i / rate)),
                                              GranularPitch::rateFor(semitones)));
            const double want = 440.0 * std::exp2(semitones / 12.0);
            const double f = frequency(out, rate / 4, rate, want);
            // Granular shifting smears the tone a little (sidebands at the grain rate): within 1.6 semitones, in the right direction.
            QVERIFY2((f > 440.0) == (semitones > 0), "wrong direction");
            QVERIFY2(std::abs(12 * std::log2(f / want)) < 1.6, qPrintable(QString("%1 st: %2 Hz, wanted %3").arg(semitones).arg(f).arg(want)));
        }
    }

    void pitchShiftKeepsTheLevelAndIsNeutralAtRateOne()
    {
        constexpr int rate = 48000;
        GranularPitch shifter(rate);
        double peak = 0;
        for (int i = 0; i < rate / 2; ++i) {
            const float in = float(0.5 * std::sin(2 * kPi * 220.0 * i / rate));
            const float out = shifter.process(in, 1.0);
            if (i > rate / 4)
                peak = std::max(peak, double(std::abs(out)));
        }
        QVERIFY(std::abs(peak - 0.5) < 0.02);
    }

    // The existing integrated loudness already meets BS.1770: 1 kHz at -20 dBFS (both channels) is -20 LUFS.
    void loudnessReferenceTone()
    {
        LoudnessMeter meter;
        std::vector<float> block(48000 * 2);
        for (int second = 0; second < 5; ++second) {
            for (int i = 0; i < 48000; ++i)
                block[size_t(i) * 2] = block[size_t(i) * 2 + 1] = float(0.1 * std::sin(2 * kPi * 1000.0 * i / 48000.0));
            meter.push(block.data(), 48000);
        }
        QVERIFY(std::abs(meter.integrated() + 20.0) < 0.2);
    }

    void loudnessDetectsPeaksBetweenSamplesAcrossChunks()
    {
        std::vector<float> stereo(4800 * 2, 0);
        for (int i = 0; i < 4800; ++i) {
            const double window = 0.5 - 0.5 * std::cos(2 * kPi * i / 4799);
            stereo[size_t(i) * 2 + 1] = float(window * std::sin(kPi * (0.5 * i + 0.25)));
        }
        LoudnessMeter whole, split;
        whole.push(stereo.data(), 4800);
        split.push(stereo.data(), 4797);
        split.push(stereo.data() + 4797 * 2, 3);
        QVERIFY(std::abs(whole.samplePeak() - std::sqrt(0.5)) < 0.001);
        QVERIFY(std::abs(whole.truePeak() - 1.0) < 0.005);
        QCOMPARE(split.truePeak(), whole.truePeak());
    }

    void limiterDelaysAndPreservesQuietSamplesAroundAHotBurst()
    {
        constexpr int count = 19200;
        constexpr int burst = 4800;
        constexpr int end = 9600;
        std::vector<float> data((count + PeakLimiter::kLatency) * 2, 0);
        for (int i = 0; i < count; ++i) {
            data[size_t(i) * 2] = i >= burst && i < end
                ? float(1.2 * std::sin(kPi * (0.5 * i + 0.25)))
                : 0.2f;
        }
        PeakLimiter limiter(-1);
        limiter.process(data.data(), 5013);
        limiter.process(data.data() + 5013 * 2, count + PeakLimiter::kLatency - 5013);
        for (int i = 0; i < PeakLimiter::kLatency; ++i)
            QCOMPARE(data[size_t(i) * 2], 0.f);
        const float *output = data.data() + PeakLimiter::kLatency * 2;
        QCOMPARE(output[0], 0.2f);
        QVERIFY(output[(count - 1) * 2] > 0.19f);
        LoudnessMeter meter;
        meter.push(output, count);
        QVERIFY(meter.truePeak() < std::pow(10.0, -0.9 / 20.0));
    }
};

QTEST_GUILESS_MAIN(TstTracking)
#include "tst_tracking.moc"
