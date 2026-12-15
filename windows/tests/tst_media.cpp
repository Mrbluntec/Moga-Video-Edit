#include "exporter.h"
#include "mixer.h"
#include "probe.h"
#include "projectio.h"
#include "renderer.h"
#include "thumbnail.h"
#include "vectormask.h"

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QJsonArray>
#include <QPainter>
#include <QTemporaryDir>
#include <QTest>

#include <cmath>
#include <vector>

using namespace moga;

namespace {

QString dataPath(const QString &name) { return QString::fromUtf8(MOGA_TEST_DATA) + QLatin1Char('/') + name; }

Track track(const QString &id, const QString &kind)
{
    Track t;
    t.id = id;
    t.kind = kind;
    return t;
}

// 320x180 at 30 fps with two video tracks and one audio track; the asset "a" is a test clip.
Project emptyProject()
{
    Project p;
    p.width = 320;
    p.height = 180;
    p.fps = 30;
    p.videoTracks = {track("V1", "video"), track("V2", "video")};
    p.audioTracks = {track("A1", "audio")};
    MediaAsset a;
    a.id = "a";
    a.kind = "video";
    a.name = "a_clip";
    a.duration = 5;
    a.hasAudio = true;
    a.resolvedPath = dataPath("a_clip.mp4");
    p.assets = {a};
    return p;
}

Clip clip(const QString &id, const QString &kind, const QString &trackId, double start, double duration)
{
    Clip c;
    c.id = id;
    c.kind = kind;
    c.trackId = trackId;
    c.start = start;
    c.duration = duration;
    if (kind == "video" || kind == "audio")
        c.assetId = "a";
    return c;
}

QJsonObject rgb(double r, double g, double b) { return {{"r", r}, {"g", g}, {"b", b}, {"a", 1.0}}; }

Clip solid(const QString &id, const QString &trackId, double start, double duration, const QJsonObject &color)
{
    Clip c = clip(id, "solid", trackId, start, duration);
    c.raw["color"] = color;
    return c;
}

QImage frame(const Project &p, double t, const QString &comp = {})
{
    FrameRenderer renderer;
    return renderer.render(p, comp, t, QSize(320, 180));
}

double brightness(const QImage &image)
{
    double sum = 0;
    for (int y = 0; y < image.height(); ++y)
        for (int x = 0; x < image.width(); ++x)
            sum += qGray(image.pixel(x, y));
    return sum / (double(image.width()) * image.height());
}

double difference(const QImage &a, const QImage &b)
{
    double sum = 0;
    for (int y = 0; y < a.height(); ++y)
        for (int x = 0; x < a.width(); ++x) {
            const QRgb p = a.pixel(x, y), q = b.pixel(x, y);
            sum += std::abs(qRed(p) - qRed(q)) + std::abs(qGreen(p) - qGreen(q)) + std::abs(qBlue(p) - qBlue(q));
        }
    return sum / (3.0 * a.width() * a.height());
}

std::vector<float> samples(const Project &p, double start, double seconds, const QString &comp = {})
{
    AudioMixer mixer;
    std::vector<float> out(size_t(seconds * AudioMixer::kSampleRate) * 2);
    mixer.mix(p, comp, start, int(out.size() / 2), out.data());
    return out;
}

double rms(const std::vector<float> &v)
{
    double sum = 0;
    for (float s : v)
        sum += double(s) * s;
    return v.empty() ? 0 : std::sqrt(sum / double(v.size()));
}

Project soundProject()
{
    Project p = emptyProject();
    p.clips = {clip("s", "audio", "A1", 0, 3)};
    return p;
}

// The same clip inside "sub", shown by a precomp layer on the main timeline.
Project precompProject()
{
    Project p = emptyProject();
    Composition sub;
    sub.id = "sub";
    sub.name = "Pre-comp 1";
    sub.width = p.width;
    sub.height = p.height;
    sub.fps = p.fps;
    sub.videoTracks = p.videoTracks;
    sub.audioTracks = p.audioTracks;
    sub.clips = {clip("v", "video", "V1", 0, 3), clip("s", "audio", "A1", 0, 3)};
    p.compositions = QList<Composition>{sub};
    Clip layer = clip("layer", "solid", "V1", 1, 2);
    layer.precompId = "sub";
    p.clips = {layer};
    return p;
}

} // namespace

class TestMedia : public QObject {
    Q_OBJECT

private slots:
    void probe()
    {
        QString error;
        const auto info = probeMedia(dataPath("a_clip.mp4"), &error);
        QVERIFY2(info, qPrintable(error));
        QCOMPARE(info->kind, QString("video"));
        QCOMPARE(info->width, 640);
        QCOMPARE(info->height, 360);
        QVERIFY(std::abs(info->fps - 30) < 0.1);
        QVERIFY(std::abs(info->duration - 5) < 0.1);
        QVERIFY(info->hasAudio);

        QTemporaryDir dir;
        QImage picture(40, 30, QImage::Format_RGB32);
        picture.fill(Qt::red);
        QVERIFY(picture.save(dir.filePath("p.png")));
        const auto still = probeMedia(dir.filePath("p.png"), &error);
        QVERIFY2(still, qPrintable(error));
        QCOMPARE(still->kind, QString("image"));
        QCOMPARE(still->width, 40);
        QCOMPARE(still->duration, 0.0);

        QVERIFY(!probeMedia(dir.filePath("missing.mp4"), &error));
        QVERIFY(!error.isEmpty());
    }

    void videoFrames()
    {
        Project p = emptyProject();
        p.clips = {clip("v", "video", "V1", 0, 4)};
        const QImage first = frame(p, 0.5);
        QCOMPARE(first.size(), QSize(320, 180));
        QVERIFY(brightness(first) > 10);
        QCOMPARE(brightness(frame(p, 4.5)), 0.0);

        // Sequential reads must give the same picture as a cold seek.
        FrameRenderer renderer;
        QImage walked;
        for (int n = 0; n <= 75; ++n)
            walked = renderer.render(p, {}, n / 30.0, QSize(320, 180));
        QVERIFY(difference(walked, frame(p, 2.5)) < 0.5);
        QVERIFY(difference(walked, first) > 0.5);
        QVERIFY(difference(renderer.render(p, {}, 0.5, QSize(320, 180)), first) < 0.5);
    }

    void speedAndReverse()
    {
        Project p = emptyProject();
        p.clips = {clip("v", "video", "V1", 0, 5)};
        const QImage at3 = frame(p, 3.0);

        p.clips[0].speed = 2;
        p.clips[0].duration = 2.5;
        QVERIFY(difference(frame(p, 1.5), at3) < 0.5);

        p.clips[0].speed = 1;
        p.clips[0].duration = 5;
        p.clips[0].raw["reversed"] = true;
        // Reversed, timeline 2 s shows the frame that ends at file time 3 s.
        Project forward = emptyProject();
        forward.clips = {clip("v", "video", "V1", 0, 5)};
        QVERIFY(difference(frame(p, 2.0), frame(forward, 89 / 30.0)) < 0.5);

        FrameRenderer renderer;
        QImage walked;
        for (int n = 0; n <= 60; ++n)
            walked = renderer.render(p, {}, n / 30.0, QSize(320, 180));
        QVERIFY(difference(walked, frame(p, 2.0)) < 0.5);
    }

    void transformAndOpacity()
    {
        Project p = emptyProject();
        p.clips = {solid("s", "V1", 0, 2, rgb(1, 0, 0))};
        p.clips[0].raw["transform"] = QJsonObject{{"scale", 0.5}, {"x", 0.25}, {"y", 0.0}};
        QImage image = frame(p, 1);
        QCOMPARE(image.pixelColor(240, 90), QColor(Qt::red));
        QCOMPARE(image.pixelColor(20, 90), QColor(Qt::black));
        QCOMPARE(image.pixelColor(240, 10), QColor(Qt::black));

        const QJsonArray keys{QJsonObject{{"t", 0.0}, {"v", 0.0}, {"ease", "linear"}},
                              QJsonObject{{"t", 2.0}, {"v", 1.0}}};
        p.clips[0].raw["anim"] = QJsonObject{{"tracks", QJsonObject{{"opacity", QJsonObject{{"keys", keys}}}}}};
        QVERIFY(std::abs(frame(p, 1).pixelColor(240, 90).red() - 128) <= 2);

        p.clips = {solid("s", "V1", 0, 2, rgb(1, 1, 1))};
        p.clips[0].fadeIn = 1;
        QVERIFY(std::abs(frame(p, 0.5).pixelColor(160, 90).red() - 128) <= 2);
        QCOMPARE(frame(p, 1.5).pixelColor(160, 90), QColor(Qt::white));

        p.videoTracks[0].hidden = true;
        QCOMPARE(brightness(frame(p, 1.5)), 0.0);
    }

    void blendAndGrade()
    {
        Project p = emptyProject();
        p.clips = {solid("low", "V1", 0, 1, rgb(1, 1, 0)), solid("top", "V2", 0, 1, rgb(0, 1, 1))};
        p.clips[1].raw["blend"] = "multiply";
        QCOMPARE(frame(p, 0.5).pixelColor(160, 90), QColor(0, 255, 0));

        p = emptyProject();
        p.clips = {clip("v", "video", "V1", 0, 2)};
        p.clips[0].raw["grade"] = QJsonObject{{"saturation", -100.0}};
        const QImage grey = frame(p, 1);
        for (int x = 10; x < 320; x += 50) {
            const QColor c = grey.pixelColor(x, 90);
            QVERIFY(std::abs(c.red() - c.green()) <= 1 && std::abs(c.green() - c.blue()) <= 1);
        }
        p.clips[0].raw["grade"] = QJsonObject{{"exposure", -1.0}};
        const double darker = brightness(frame(p, 1));
        p.clips[0].raw.remove("grade");
        QVERIFY(darker < brightness(frame(p, 1)) * 0.7);
    }

    void transitions()
    {
        Project p = emptyProject();
        p.clips = {solid("a", "V1", 0, 2, rgb(1, 0, 0)), solid("b", "V1", 2, 2, rgb(0, 0, 1))};
        p.clips[1].transitionIn = Transition{"dissolve", 1.0, {}};
        // Solids have unlimited footage, so the dissolve ends at the cut.
        const QColor half = frame(p, 1.5).pixelColor(160, 90);
        QVERIFY(std::abs(half.red() - 128) <= 3 && std::abs(half.blue() - 128) <= 3);
        QCOMPARE(frame(p, 0.5).pixelColor(160, 90), QColor(Qt::red));
        QCOMPARE(frame(p, 2.5).pixelColor(160, 90), QColor(Qt::blue));

        p.clips[1].transitionIn->kind = "wipe";
        QImage image = frame(p, 1.5);
        QCOMPARE(image.pixelColor(20, 90), QColor(Qt::blue));
        QCOMPARE(image.pixelColor(300, 90), QColor(Qt::red));

        p.clips[1].transitionIn->kind = "slide";
        image = frame(p, 1.5);
        QCOMPARE(image.pixelColor(20, 90), QColor(Qt::red));
        QCOMPARE(image.pixelColor(300, 90), QColor(Qt::blue));

        p.clips[1].transitionIn->kind = "dipToBlack";
        QVERIFY(brightness(frame(p, 2.0)) < 2);
        p.clips[1].transitionIn->kind = "dipToWhite";
        QVERIFY(brightness(frame(p, 1.999)) > 200);

        // Two pieces of the same file: the middle of the dissolve differs from both sides.
        Project v = emptyProject();
        v.clips = {clip("a", "video", "V1", 0, 1), clip("b", "video", "V1", 1, 1)};
        v.clips[1].sourceStart = 3;
        v.clips[1].transitionIn = Transition{"dissolve", 0.8, {}};
        Project left = v, right = v;
        left.clips.removeAt(1);
        left.clips[0].duration = 2;
        right.clips.removeAt(0);
        right.clips[0].start = 0;
        right.clips[0].duration = 2;
        right.clips[0].sourceStart = 2;
        right.clips[0].transitionIn.reset();
        const QImage mid = frame(v, 0.6);
        QVERIFY(difference(mid, frame(left, 0.6)) > 0.5);
        QVERIFY(difference(mid, frame(right, 0.6)) > 0.5);
    }

    void titles()
    {
        Project p = emptyProject();
        p.clips = {clip("t", "text", "V1", 0, 1)};
        const QJsonObject outline{{"on", true}, {"color", rgb(1, 0, 0)}, {"width", 8.0}};
        p.clips[0].raw["text"] = QJsonObject{{"string", "MOGA"}, {"size", 300.0}, {"color", rgb(1, 1, 1)},
                                             {"x", 0.5}, {"y", 0.5}, {"outline", outline},
                                             {"shadow", QJsonObject{{"on", true}}}};
        const QImage image = frame(p, 0.5);
        QVERIFY(brightness(image) > 3);
        QCOMPARE(image.pixelColor(2, 2), QColor(Qt::black));
    }

    void precomps()
    {
        const Project p = precompProject();
        QCOMPARE(brightness(frame(p, 0.5)), 0.0);
        const QImage through = frame(p, 1.5);
        QVERIFY(brightness(through) > 10);
        QVERIFY(difference(through, frame(p, 0.5, "sub")) < 1);

        QCOMPARE(rms(samples(p, 0, 0.5)), 0.0);
        QVERIFY(rms(samples(p, 1.5, 0.5)) > 0.001);
        QVERIFY(frame(p, 0, "nope").isNull());

        QString error;
        const auto sample = loadProject(dataPath("precomp.mogaproj"), &error);
        QVERIFY2(sample, qPrintable(error));
        QVERIFY(brightness(frame(sample->project, 0.5)) > 5);
    }

    void audio()
    {
        Project p = soundProject();
        const double full = rms(samples(p, 1, 0.5));
        QVERIFY(full > 0.001);
        QCOMPARE(rms(samples(p, 3.5, 0.5)), 0.0);

        // Consecutive blocks equal one long read: no seeks or gaps in between.
        AudioMixer mixer;
        const std::vector<float> whole = samples(p, 0, 1.0);
        std::vector<float> pieces(whole.size());
        for (int i = 0; i < 48000; i += 1000)
            mixer.mix(p, {}, i / 48000.0, 1000, pieces.data() + size_t(i) * 2);
        double worst = 0;
        for (size_t i = 0; i < whole.size(); ++i)
            worst = std::max(worst, std::abs(double(whole[i]) - pieces[i]));
        QVERIFY2(worst < 1e-4, qPrintable(QString::number(worst)));

        p.clips[0].fadeIn = 2;
        QVERIFY(rms(samples(p, 0, 0.25)) < full * 0.3);
        p.clips[0].fadeIn = 0;
        p.clips[0].fadeOut = 2;
        QVERIFY(rms(samples(p, 2.75, 0.25)) < full * 0.3);
        p.clips[0].fadeOut = 0;

        p.clips[0].gainDB = -20;
        QVERIFY(std::abs(rms(samples(p, 1, 0.5)) / full - 0.1) < 0.005);
        p.clips[0].gainDB = 0;
        p.audioTracks[0].muted = true;
        QCOMPARE(rms(samples(p, 1, 0.5)), 0.0);
        p.audioTracks[0].muted = false;
        p.audioTracks.append(track("A2", "audio"));
        p.audioTracks[1].solo = true;
        QCOMPARE(rms(samples(p, 1, 0.5)), 0.0);
        p.audioTracks.removeLast();

        p.clips[0].speed = 1.5;
        QVERIFY(rms(samples(p, 1, 0.5)) > 0.001);
        p.clips[0].speed = 1;
        p.clips[0].raw["reversed"] = true;
        AudioMixer back;
        std::vector<float> block(2000);
        double heard = 0;
        for (int i = 0; i < 96; ++i) {
            back.mix(p, {}, i * 1000 / 48000.0, 1000, block.data());
            heard = std::max(heard, rms(block));
        }
        QVERIFY(heard > 0.001);
    }

    void crossfade()
    {
        Project p = emptyProject();
        p.clips = {clip("v1", "video", "V1", 0, 1), clip("v2", "video", "V1", 1, 1),
                   clip("a1", "audio", "A1", 0, 1), clip("a2", "audio", "A1", 1, 1)};
        p.clips[0].linkId = p.clips[2].linkId = QStringLiteral("x");
        p.clips[1].linkId = p.clips[3].linkId = QStringLiteral("y");
        p.clips[1].sourceStart = p.clips[3].sourceStart = 2;
        const std::vector<float> cut = samples(p, 0.5, 0.5);
        p.clips[1].transitionIn = Transition{"dissolve", 0.5, {}};
        const std::vector<float> crossed = samples(p, 0.5, 0.5);
        QVERIFY(cut != crossed);
        QVERIFY(rms(crossed) > 0.001);
    }

    void unsupported()
    {
        Project p = emptyProject();
        QVERIFY(unsupportedFeatures(p).isEmpty());
        p.clips = {clip("v", "video", "V1", 0, 1), clip("w", "video", "V1", 1, 1)};
        p.clips[0].raw["greenScreen"] = QJsonObject{{"on", true}};
        p.clips[1].raw["greenScreen"] = QJsonObject{{"on", true}};
        p.clips[1].transitionIn = Transition{"spin", 0.5, {}};
        p.clips[0].raw["blend"] = "hue";
        QVERIFY(unsupportedFeatures(p).isEmpty());
        p.clips[0].raw["blend"] = "unrecognizedBlend";
        p.clips[1].transitionIn = Transition{"unrecognizedTransition", 0.5, {}};
        QCOMPARE(unsupportedFeatures(p).size(), 2);
    }

    void waveform()
    {
        std::atomic<bool> cancel{false};
        const QString file = dataPath("a_clip.mp4");
        QVERIFY(mediaWaveform(file, 0, 0, cancel).isNull()); // an empty slice stays empty
        QVERIFY(mediaWaveform(file, -1, 1, cancel).isNull()); // before the start stays empty
        const QImage strip = mediaWaveform(file, 0.5, 0.5, cancel);
        QVERIFY(!strip.isNull());
        QCOMPARE(strip.width(), 80); // at least 80 columns (2 seconds of detail)
        QCOMPARE(strip.height(), 40);
        int inked = 0;
        for (int x = 0; x < strip.width(); ++x)
            if (qAlpha(strip.pixel(x, strip.height() / 2)))
                ++inked;
        QVERIFY2(inked > strip.width() / 3, "a steady tone peaks on most columns");
    }

    void trackMatte()
    {
        // A shape on the top track, the footage below cut by its alpha.
        Project p = emptyProject();
        Clip shape = clip("shape", "solid", "V2", 0, 2);
        shape.raw["color"] = QJsonObject{{"r", 0.5}, {"g", 0.5}, {"b", 0.5}, {"a", 1.0}};
        shape.raw["shape"] = QJsonObject{{"kind", "rectangle"}, {"width", 0.5}, {"height", 0.5}};
        p.clips << shape;
        Clip cut = clip("cut", "video", "V1", 0, 2);
        cut.assetId = "a";
        cut.sourceStart = 0;
        cut.raw["matteClipID"] = "shape";
        cut.raw["matteMode"] = "alpha";
        p.clips << cut;
        // A copy went into the project: from here on the mode flips go through the project's clip.
        const auto setMode = [&](const char *mode) {
            for (Clip &c : p.clips)
                if (c.id == "cut")
                    c.raw["matteMode"] = mode;
        };
        // The box reaches 0.5 of the short side (90) around (160, 90): in at (160, 90),
        // out at (2, 2).
        FrameRenderer renderer;
        const QImage cutOut = renderer.render(p, {}, 0.5, QSize(320, 180), true);
        QVERIFY(cutOut.pixelColor(160, 90).alpha() > 200); // the footage shows through
        QCOMPARE(cutOut.pixelColor(2, 2).alpha(), 0);      // outside the matte it is empty — and
                                                           // the matte source is out of the mix
        // Inverted, the same pixels swap: the corners show, the box goes away.
        setMode("alphaInverted");
        const QImage inverted = renderer.render(p, {}, 0.5, QSize(320, 180), true);
        QVERIFY(inverted.pixelColor(2, 2).alpha() > 200);
        QVERIFY(inverted.pixelColor(160, 90).alpha() < 30);
        // The luminance of a grey shape halves the coverage.
        setMode("luma");
        const QImage lumaCut = renderer.render(p, {}, 0.5, QSize(320, 180), true);
        QVERIFY(lumaCut.pixelColor(160, 90).alpha() > 60 && lumaCut.pixelColor(160, 90).alpha() < 180);
    }

    // A small solid block (10% of the frame) at the centre of a black canvas.
    static Project blockProject(double x0, double x1, bool keyed)
    {
        Project p = emptyProject();
        Clip block = solid("block", "V1", 0, 2, rgb(1, 1, 1));
        block.raw["transform"] = QJsonObject{{"scale", 0.2}, {"x", x0}, {"y", 0.0}};
        if (keyed)
            block.raw["anim"] = QJsonObject{{"tracks", QJsonObject{{"x", QJsonObject{{"keys", QJsonArray{
                QJsonObject{{"t", 0.0}, {"v", x0}, {"ease", "linear"}},
                QJsonObject{{"t", 2.0}, {"v", x1}, {"ease", "linear"}}}}}}}}};
        p.clips << block;
        return p;
    }

    void parentingMovesChildren()
    {
        // The parent (V1) is a block that slides right 0.25 of the frame; the child (V2) is a block
        // of its own that does not move, yet it follows.
        Project p = emptyProject();
        Clip parent = solid("parent", "V1", 0, 2, rgb(0, 0, 0));
        parent.raw["color"] = QJsonObject{{"r", 0}, {"g", 0}, {"b", 0}, {"a", 0}}; // nothing to see
        parent.raw["transform"] = QJsonObject{{"scale", 1.0}, {"x", 0.25}, {"y", 0.0}};
        p.clips << parent;
        Clip child = solid("child", "V2", 0, 2, rgb(1, 1, 1));
        child.raw["transform"] = QJsonObject{{"scale", 0.2}, {"x", 0.0}, {"y", 0.0}};
        p.clips << child;
        FrameRenderer renderer;
        QImage before = renderer.render(p, {}, 0.5, QSize(320, 180));
        QVERIFY(before.pixelColor(160, 90).red() > 200);  // centred
        QVERIFY(before.pixelColor(240, 90).red() < 30);
        for (Clip &c : p.clips)
            if (c.id == "child")
                c.raw["layer3D"] = QJsonObject{{"is3D", true}, {"parentID", "parent"}};
        QImage after = renderer.render(p, {}, 0.5, QSize(320, 180));
        QVERIFY(after.pixelColor(160, 90).red() < 30);    // the block moved with its parent: 0.25 * 320 = 80 px
        QVERIFY(after.pixelColor(240, 90).red() > 200);
        // A scaled parent scales the child's offset: parent scale 2 around the centre.
        for (Clip &c : p.clips) {
            if (c.id == "parent")
                c.raw["transform"] = QJsonObject{{"scale", 2.0}, {"x", 0.0}, {"y", 0.0}};
            if (c.id == "child")
                c.raw["transform"] = QJsonObject{{"scale", 0.2}, {"x", 0.1}, {"y", 0.0}};
        }
        QImage scaled = renderer.render(p, {}, 0.5, QSize(320, 180));
        QVERIFY(scaled.pixelColor(160 + 64, 90).red() > 200); // 0.1 * 320 * 2 = 64 px, the block is 2x bigger
        // A loop of parents is cut instead of hanging: both layers just draw.
        for (Clip &c : p.clips)
            if (c.id == "parent")
                c.raw["layer3D"] = QJsonObject{{"is3D", true}, {"parentID", "child"}};
        QVERIFY(!renderer.render(p, {}, 0.5, QSize(320, 180)).isNull());
    }

    void motionBlurSmears()
    {
        // A block moving 0.3 of the frame per second: at 30 fps it covers 3.2 px a frame, so a
        // half-frame shutter smears its edges by about 1.6 px on each side.
        const auto columnAlpha = [](const QImage &img, int x) { return img.pixelColor(x, 90).red(); };
        Project plain = blockProject(0.0, 0.6, true);
        FrameRenderer renderer;
        const QImage sharp = renderer.render(plain, {}, 1.0, QSize(320, 180));
        // The block is 64 px wide centred at 160 + 0.3 * 320 = 256: edges at 224 and 288.
        int soft = 0;
        for (int x = 220; x < 230; ++x)
            if (columnAlpha(sharp, x) > 8 && columnAlpha(sharp, x) < 247)
                ++soft;
        QVERIFY2(soft <= 1, "no blur: the edge is one pixel wide");

        Project blurred = blockProject(0.0, 0.6, true);
        blurred.raw["motionBlur"] = QJsonObject{{"enabled", true}, {"shutterAngle", 720.0}, {"shutterPhase", -360.0},
                                                {"samples", 16}};
        for (Clip &c : blurred.clips)
            c.raw["motionBlur"] = true;
        const QImage smeared = renderer.render(blurred, {}, 1.0, QSize(320, 180));
        int ramp = 0;
        for (int x = 210; x < 240; ++x)
            if (columnAlpha(smeared, x) > 8 && columnAlpha(smeared, x) < 247)
                ++ramp;
        QVERIFY2(ramp >= 3, "with the shutter open the edge becomes a ramp");
        // The centre stays solid and the energy is kept (the mean, not a sum).
        QVERIFY(columnAlpha(smeared, 256) > 247);

        // The master switch off, or the layer switch off, brings back the sharp edge.
        Project off = blurred;
        off.raw["motionBlur"] = QJsonObject{{"enabled", false}};
        QCOMPARE(renderer.render(off, {}, 1.0, QSize(320, 180)), sharp);
        Project unswitched = blurred;
        for (Clip &c : unswitched.clips)
            c.raw.remove("motionBlur");
        QCOMPARE(renderer.render(unswitched, {}, 1.0, QSize(320, 180)), sharp);
        // A layer that does not move is not touched.
        Project still = blockProject(0.0, 0.0, false);
        still.raw["motionBlur"] = blurred.raw.value("motionBlur");
        const QImage a = renderer.render(still, {}, 1.0, QSize(320, 180));
        for (Clip &c : still.clips)
            c.raw["motionBlur"] = true;
        QCOMPARE(renderer.render(still, {}, 1.0, QSize(320, 180)), a);
    }

    void vectorMaskCuts()
    {
        Project p = emptyProject();
        Clip s = solid("s", "V1", 0, 2, rgb(1, 1, 1));
        p.clips << s;
        const auto mask = [](const QString &shape) { return vmask::make(shape); };
        const auto setMasks = [&](QJsonArray masks) {
            for (Clip &c : p.clips)
                c.raw["vectorMasks"] = masks;
        };
        FrameRenderer renderer;
        // An ellipse of half the frame: in at the centre, out in the corner.
        setMasks({mask("ellipse")});
        QImage one = renderer.render(p, {}, 0.5, QSize(320, 180), true);
        QVERIFY(one.pixelColor(160, 90).alpha() > 250);
        QCOMPARE(one.pixelColor(4, 4).alpha(), 0);
        // Inverted, they swap.
        QJsonObject inverted = mask("ellipse");
        inverted["inverted"] = true;
        setMasks({inverted});
        QImage swapped = renderer.render(p, {}, 0.5, QSize(320, 180), true);
        QCOMPARE(swapped.pixelColor(160, 90).alpha(), 0);
        QVERIFY(swapped.pixelColor(4, 4).alpha() > 250);
        // Subtract: a small rectangle taken out of a big one leaves a hole.
        QJsonObject big = mask("rectangle");
        big["width"] = 0.9; big["height"] = 0.9;
        vmask::regenerate(big);
        QJsonObject hole = mask("rectangle");
        hole["width"] = 0.2; hole["height"] = 0.2; hole["mode"] = "subtract";
        vmask::regenerate(hole);
        setMasks({big, hole});
        QImage holed = renderer.render(p, {}, 0.5, QSize(320, 180), true);
        QCOMPARE(holed.pixelColor(160, 90).alpha(), 0);
        QVERIFY(holed.pixelColor(100, 90).alpha() > 250);
        // Opacity halves the coverage; feather turns the edge into a ramp.
        QJsonObject half = mask("rectangle");
        half["opacity"] = 0.5;
        setMasks({half});
        const int centre = renderer.render(p, {}, 0.5, QSize(320, 180), true).pixelColor(160, 90).alpha();
        QVERIFY(centre > 120 && centre < 136);
        QJsonObject soft = mask("rectangle");
        soft["feather"] = 120.0; // points of a 1080-high frame: ~20 px here
        setMasks({soft});
        const QImage feathered = renderer.render(p, {}, 0.5, QSize(320, 180), true);
        int graded = 0;
        for (int x = 60; x < 120; ++x) { // the left edge sits at x = 80
            const int a = feathered.pixelColor(x, 90).alpha();
            if (a > 10 && a < 245)
                ++graded;
        }
        QVERIFY2(graded >= 8, "the edge is a ramp");
        // Expansion grows the shape.
        QJsonObject grown = mask("rectangle");
        grown["expansion"] = 120.0; // 20 px here
        setMasks({mask("rectangle")});
        const int plainEdge = renderer.render(p, {}, 0.5, QSize(320, 180), true).pixelColor(70, 90).alpha();
        setMasks({grown});
        const int grownEdge = renderer.render(p, {}, 0.5, QSize(320, 180), true).pixelColor(70, 90).alpha();
        QCOMPARE(plainEdge, 0);
        QVERIFY(grownEdge > 250);
        // The mask moves with the layer's transform.
        setMasks({mask("rectangle")});
        for (Clip &c : p.clips)
            c.raw["transform"] = QJsonObject{{"scale", 1.0}, {"x", 0.25}, {"y", 0.0}};
        const QImage moved = renderer.render(p, {}, 0.5, QSize(320, 180), true);
        QVERIFY(moved.pixelColor(160 + 70, 90).alpha() > 250);
        QCOMPARE(moved.pixelColor(100, 90).alpha(), 0);
    }

    void vectorMaskStrokes()
    {
        Project p = emptyProject();
        p.clips << solid("s", "V1", 0, 2, rgb(1, 1, 1));
        const auto vertex = [](double x, double y) { return QJsonObject{{"x", x}, {"y", y}}; };
        // An open horizontal line across the middle of a 320x180 frame: x 64..256 at y 90.
        const auto line = [&](QJsonObject extra) {
            QJsonObject m = vmask::make("freeform");
            m["path"] = QJsonObject{{"vertices", QJsonArray{vertex(0.2, 0.5), vertex(0.8, 0.5)}}, {"closed", false}};
            m["strokeWidth"] = 60.0; // 10 px here
            m["strokeCap"] = "butt";
            m["paintStyle"] = "onTransparent";
            m["strokeColor"] = QJsonObject{{"r", 1.0}, {"g", 0.0}, {"b", 0.0}, {"a", 1.0}};
            for (auto it = extra.begin(); it != extra.end(); ++it)
                m[it.key()] = it.value();
            return m;
        };
        FrameRenderer renderer;
        const auto draw = [&](const QJsonObject &m) {
            for (Clip &c : p.clips)
                c.raw["vectorMasks"] = QJsonArray{m};
            return renderer.render(p, {}, 0.5, QSize(320, 180), true);
        };
        // Coloured stroke on transparent: only the red line remains.
        QImage img = draw(line({}));
        QCOMPARE(img.pixelColor(160, 90).red(), 255);
        QCOMPARE(img.pixelColor(160, 90).green(), 0);
        QVERIFY(img.pixelColor(160, 90).alpha() > 250);
        QCOMPARE(img.pixelColor(160, 70).alpha(), 0);
        QCOMPARE(img.pixelColor(40, 90).alpha(), 0);
        // Width and opacity.
        img = draw(line({{"strokeWidth", 120.0}}));
        QVERIFY(img.pixelColor(160, 82).alpha() > 250);
        img = draw(line({{"strokeOpacity", 0.5}}));
        const int half = img.pixelColor(160, 90).alpha();
        QVERIFY(half > 120 && half < 136);
        // Trim end 50%: the left half only.
        img = draw(line({{"trimEnd", 50.0}}));
        QVERIFY(img.pixelColor(100, 90).alpha() > 250);
        QCOMPARE(img.pixelColor(220, 90).alpha(), 0);
        // Trim offset slides the window (open paths wrap): start 0..50 shifted by 90 degrees = 25%.
        img = draw(line({{"trimEnd", 50.0}, {"trimOffset", 90.0}}));
        QCOMPARE(img.pixelColor(70, 90).alpha(), 0);
        QVERIFY(img.pixelColor(130, 90).alpha() > 250);
        // Dashes: 10 px on, 10 px off.
        img = draw(line({{"dashLength", 60.0}, {"dashGap", 60.0}}));
        int on = 0, off = 0;
        for (int x = 70; x < 250; ++x)
            (img.pixelColor(x, 90).alpha() > 250 ? on : off) += 1;
        QVERIFY2(on > 60 && off > 60, "dashes alternate");
        // Taper at the end narrows it to a point; the start stays full.
        img = draw(line({{"taperEndLength", 100.0}, {"taperEndWidth", 0.0}, {"strokeWidth", 120.0}}));
        QVERIFY(img.pixelColor(70, 85).alpha() > 250);
        QCOMPARE(img.pixelColor(250, 86).alpha(), 0);
        // Hardness below 100 softens the edge into a ramp.
        img = draw(line({{"brushHardness", 0.0}, {"strokeWidth", 240.0}}));
        int graded = 0;
        for (int y = 60; y < 120; ++y) {
            const int a = img.pixelColor(160, y).alpha();
            if (a > 10 && a < 245)
                ++graded;
        }
        QVERIFY2(graded >= 4, "soft brush");
        // A stroke without a colour of its own is part of the cut: the layer survives only under the line.
        QJsonObject cut = line({});
        cut.remove("strokeColor");
        cut["paintStyle"] = "reveal";
        img = draw(cut);
        QVERIFY(img.pixelColor(160, 90).alpha() > 250);
        QCOMPARE(img.pixelColor(160, 70).alpha(), 0);
        QCOMPARE(img.pixelColor(160, 90).red(), 255);
        QCOMPARE(img.pixelColor(160, 90).green(), 255);
        // A loaded width is held to 0..2000 pt: an absurd one draws exactly like the limit, a negative one nothing.
        const QImage limit = draw(line({{"strokeWidth", 2000.0}, {"brushHardness", 0.0}}));
        QVERIFY(draw(line({{"strokeWidth", 1e9}, {"brushHardness", 0.0}})) == limit);
        QVERIFY(draw(line({{"strokeWidth", -50.0}})) == draw(line({{"strokeWidth", 0.0}})));
        // Nothing is reported as unsupported any more.
        for (Clip &c : p.clips)
            c.raw["vectorMasks"] = QJsonArray{line({})};
        for (const QString &f : unsupportedFeatures(p))
            QVERIFY2(!f.contains("Mask strokes"), qPrintable(f));
    }

    void particleRender()
    {
        Project p = emptyProject();
        Clip emitter = clip("emit", "solid", "V1", 0, 2);
        emitter.raw["color"] = QJsonObject{{"r", 1.0}, {"g", 0.9}, {"b", 0.4}, {"a", 1.0}};
        // The toggle default uses no prewarm: nothing alive at t = 0.
        emitter.raw["particles"] = QJsonObject{{"sprite", "dot"}, {"rate", 40.0}, {"life", 1.0},
                                               {"speed", 0.2}, {"angle", 180.0}, {"seed", 7},
                                               {"size", 0.03}, {"opacity", 1.0}};
        p.clips << emitter;
        FrameRenderer renderer;
        const QImage start = renderer.render(p, {}, 0.0, QSize(320, 180), true);
        QCOMPARE(start.pixelColor(160, 90).alpha(), 0); // the emitter's block stays hidden, and
                                                       // without prewarm nothing has been born yet
        const QImage at = renderer.render(p, {}, 1.0, QSize(320, 180), true);
        bool ink = false;
        int painted = 0;
        for (int y = 0; y < at.height(); ++y)
            for (int x = 0; x < at.width(); ++x)
                if (at.pixelColor(x, y).alpha())
                    ++painted;
        ink = painted > 12;
        QVERIFY2(ink, "particles are drawn");
        // Stateless: the same instant draws the same picture.
        const QImage again = renderer.render(p, {}, 1.0, QSize(320, 180), true);
        QCOMPARE(again, at);
    }

    void exportMp4AndMov()
    {
        QString error;
        const auto sample = loadProject(dataPath("precomp.mogaproj"), &error);
        QVERIFY2(sample, qPrintable(error));
        const Composition comp = sample->project.view({});
        QTemporaryDir dir;

        for (const QString &name : {QStringLiteral("salida ñ.mp4"), QStringLiteral("salida.mov")}) {
            ExportOptions options;
            options.path = dir.filePath(name);
            double last = -1;
            bool ordered = true;
            QElapsedTimer timer;
            timer.start();
            const bool ok = exportMovie(sample->project, {}, options, [&](double v) {
                ordered = ordered && v >= last;
                last = v;
                return true;
            }, &error);
            QVERIFY2(ok, qPrintable(error));
            qInfo() << name << comp.width << "x" << comp.height << comp.duration() << "s exported in"
                    << timer.elapsed() << "ms," << QFileInfo(options.path).size() << "bytes";
            QVERIFY(ordered);
            QCOMPARE(last, 1.0);

            const auto info = probeMedia(options.path, &error);
            QVERIFY2(info, qPrintable(error));
            QCOMPARE(info->width, comp.width);
            QCOMPARE(info->height, comp.height);
            QVERIFY(info->hasAudio);
            QVERIFY(std::abs(info->duration - comp.duration()) < 0.15);
            QVERIFY(std::abs(info->fps - comp.fps) < 0.1);

            // Reopened as media: same picture and sound as composed.
            Project back = emptyProject();
            back.assets[0].resolvedPath = options.path;
            back.assets[0].duration = info->duration;
            back.clips = {clip("v", "video", "V1", 0, info->duration), clip("s", "audio", "A1", 0, info->duration)};
            FrameRenderer renderer;
            const double diff = difference(renderer.render(back, {}, 0.5, QSize(320, 180)),
                                           renderer.render(sample->project, {}, 0.5, QSize(320, 180)));
            qInfo() << "mean pixel difference" << diff;
            QVERIFY(diff < 8);
            QVERIFY(std::abs(rms(samples(back, 0.5, 0.5)) - rms(samples(sample->project, 0.5, 0.5))) < 0.02);
        }
        QCOMPARE(QDir(dir.path()).entryList(QDir::Files | QDir::Hidden).size(), 2);
    }

    void exportCancelAndFailure()
    {
        Project p = emptyProject();
        p.clips = {clip("v", "video", "V1", 0, 2)};
        QTemporaryDir dir;
        ExportOptions options;
        options.path = dir.filePath("out.mp4");
        QString error;
        QVERIFY(!exportMovie(p, {}, options, [](double v) { return v < 0.3; }, &error));
        QVERIFY(!error.isEmpty());
        QVERIFY(QDir(dir.path()).entryList(QDir::Files | QDir::Hidden).isEmpty());

        QFile previous(options.path);
        QVERIFY(previous.open(QIODevice::WriteOnly));
        previous.write("keep");
        previous.close();
        QVERIFY(!exportMovie(p, {}, options, [](double v) { return v < 0.3; }, &error));
        QVERIFY(previous.open(QIODevice::ReadOnly));
        QCOMPARE(previous.readAll(), QByteArray("keep"));
        previous.close();
        QCOMPARE(QDir(dir.path()).entryList(QDir::Files | QDir::Hidden).size(), 1);

        // A finished export replaces the old file.
        QVERIFY2(exportMovie(p, {}, options, {}, &error), qPrintable(error));
        QVERIFY(QFileInfo(options.path).size() > 1000);

        options.path = dir.filePath("no/such/folder/out.mp4");
        QVERIFY(!exportMovie(p, {}, options, {}, &error));
        options.path = dataPath("a_clip.mp4");
        QVERIFY(!exportMovie(p, {}, options, {}, &error));
        options.path = dir.filePath("empty.mp4");
        QVERIFY(!exportMovie(emptyProject(), {}, options, {}, &error));
        QVERIFY(!QFile::exists(options.path));
    }
};

QTEST_MAIN(TestMedia)

#include "tst_media.moc"
