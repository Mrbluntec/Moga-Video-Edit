// GPU parity: with a Direct3D 11 device alive, the shader paths (grade, box blur, colour effects)
// must give the same pixels as the CPU reference. GPU is switched off and on through gpu::setEnabled,
// so the two images come from the very same entry points the renderer uses.
#include "fxcatalog.h"
#include "fxkernels.h"
#include "fxstack.h"
#include "gpu.h"
#include "renderer.h"

#include <QColor>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonObject>
#include <QTest>

#include <algorithm>
#include <cmath>

using namespace moga;

namespace {

QImage sample()
{
    // Above the GPU size threshold (32k pixels) so the shaders actually run.
    QImage img(256, 160, QImage::Format_ARGB32_Premultiplied);
    for (int y = 0; y < img.height(); ++y)
        for (int x = 0; x < img.width(); ++x) {
            const int a = (x < 16 || y < 10 || x > 239 || y > 149) ? 0 : x < 64 ? 128 : 255;
            const QRgb p = qRgb((x * 7 + y) % 256, (x + y * 5) % 256, ((x / 7 + y / 9) % 2) * 245);
            img.setPixel(x, y, qPremultiply(qRgba(qRed(p), qGreen(p), qBlue(p), a)));
        }
    return img;
}

Clip effectClip(const QString &kind)
{
    Clip c;
    c.duration = 4;
    QJsonArray fx;
    fx.append(QJsonObject{{"kind", kind}, {"id", "TEST"}, {"on", true}, {"values", QJsonObject{{"amount", 80}}}});
    c.raw.insert("fx", fx);
    return c;
}

} // namespace

class GpuTest : public QObject {
    Q_OBJECT
private slots:
    // Without a card the comparisons skip; a card whose shaders do not build must fail, not skip.
    void pipelineBuildsWhenThereIsACard()
    {
        gpu::available();
        QVERIFY2(gpu::initError().isEmpty(), qPrintable(gpu::initError()));
    }

    void gradeMatchesCpu()
    {
        if (!gpu::available())
            QSKIP("no Direct3D 11 device");
        const QImage original = sample().convertToFormat(QImage::Format_ARGB32);
        const QJsonObject grade{{"exposure", 0.6}, {"contrast", 18}, {"saturation", 25},
                                {"temperature", 20}, {"tint", -12},
                                {"shadows", QJsonObject{{"x", 0.3}, {"y", -0.2}}},
                                {"highlights", QJsonObject{{"x", -0.2}, {"y", 0.25}}},
                                {"midtonesLevel", 15}};
        QImage cpu = original, gpu = original;
        gpu::setEnabled(false);
        applyColor(cpu, grade);
        gpu::setEnabled(true);
        applyColor(gpu, grade);
        QVERIFY(cpu != original);
        QCOMPARE(gpu, cpu);
    }

    void colorEffectsMatchCpu_data()
    {
        QTest::addColumn<QString>("kind");
        const QStringList kinds{"channelShuffle", "roundCorners", "bleachBypass", "blackWhite", "invert",
                                "channelMixer", "duoTone", "tint", "tritone", "threshold", "mosaic",
                                "posterize", "unmult", "fill", "gradientRamp", "linearWipe", "venetianBlinds"};
        for (const QString &kind : kinds)
            QTest::newRow(qPrintable(kind)) << kind;
    }

    void colorEffectsMatchCpu()
    {
        if (!gpu::available())
            QSKIP("no Direct3D 11 device");
        QFETCH(QString, kind);
        const QImage original = sample();
        const Clip clip = effectClip(kind);
        QImage cpu = original, gpu = original;
        gpu::setEnabled(false);
        fx::render(cpu, clip, 0.8, 0.8);
        gpu::setEnabled(true);
        fx::render(gpu, clip, 0.8, 0.8);
        if (cpu != original)
            QVERIFY2(gpu != original, qPrintable(kind));
        int diffs = 0, maxDelta = 0, dx = -1, dy = -1;
        for (int y = 0; y < cpu.height(); ++y)
            for (int x = 0; x < cpu.width(); ++x) {
                const QRgb a = cpu.pixel(x, y), b = gpu.pixel(x, y);
                const int d = std::max({std::abs(qRed(a) - qRed(b)), std::abs(qGreen(a) - qGreen(b)),
                                        std::abs(qBlue(a) - qBlue(b)), std::abs(qAlpha(a) - qAlpha(b))});
                if (d) {
                    if (!diffs) {
                        dx = x;
                        dy = y;
                    }
                    ++diffs;
                    maxDelta = std::max(maxDelta, d);
                }
            }
        // The shaders work in float32 where fxcolor.cpp uses double in a few products: a couple of
        // pixels can land one 1/255 level off at an exact rounding tie. Never a different kernel.
        QVERIFY2(maxDelta <= 1, qPrintable(QStringLiteral("%1: %2 pixels differ, max delta %3 at %4,%5")
                                              .arg(kind).arg(diffs).arg(maxDelta).arg(dx).arg(dy)));
    }

    // Ad-hoc timing of the GPU pipeline against the CPU one at a real frame size (run with the
    // function name "performance" and -v1 to read the numbers; it never fails).
    void performance()
    {
        if (!gpu::available())
            QSKIP("no Direct3D 11 device");
        QImage frame(1920, 1080, QImage::Format_ARGB32);
        for (int y = 0; y < frame.height(); ++y)
            for (int x = 0; x < frame.width(); ++x)
                frame.setPixel(x, y, qRgb((x * 7 + y) % 256, (x + y * 5) % 256, ((x / 7 + y / 9) % 2) * 245));
        const QJsonObject grade{{"exposure", 0.6}, {"contrast", 18}, {"saturation", 25},
                                {"temperature", 20}, {"tint", -12}};
        QImage work = frame;
        QElapsedTimer timer;
        gpu::setEnabled(false);
        timer.start();
        for (int i = 0; i < 5; ++i)
            applyColor(work, grade);
        const double cpuGrade = timer.nsecsElapsed() / 5e6;
        gpu::setEnabled(true);
        timer.restart();
        for (int i = 0; i < 5; ++i)
            applyColor(work, grade);
        const double gpuGrade = timer.nsecsElapsed() / 5e6;
        const Clip clip = effectClip(QStringLiteral("gaussianBlur"));
        QImage a = frame;
        gpu::setEnabled(false);
        timer.restart();
        fx::render(a, clip, 0.8, 0.8);
        const double cpuBlur = timer.nsecsElapsed() / 1e6;
        QImage b = frame;
        gpu::setEnabled(true);
        timer.restart();
        fx::render(b, clip, 0.8, 0.8);
        const double gpuBlur = timer.nsecsElapsed() / 1e6;
        qInfo("GPU %s — grade 1080p: CPU %.1f ms, GPU %.1f ms (x%.1f) — gaussianBlur 1080p: CPU %.1f ms, GPU %.1f ms (x%.1f)",
              qPrintable(gpu::adapterName()), cpuGrade, gpuGrade, cpuGrade / gpuGrade, cpuBlur, gpuBlur, cpuBlur / gpuBlur);
    }

    void blurEffectsMatchCpu_data()
    {
        QTest::addColumn<QString>("kind");
        for (const QString &kind : {QStringLiteral("gaussianBlur"), QStringLiteral("glow"),
                                    QStringLiteral("deepGlow"), QStringLiteral("lightWrap"),
                                    QStringLiteral("dropShadow"), QStringLiteral("directionalBlur"),
                                    QStringLiteral("radialBlur"), QStringLiteral("lightRays"),
                                    QStringLiteral("dreamBlur"), QStringLiteral("lensBlur"),
                                    QStringLiteral("sharpen"), QStringLiteral("unsharpMask"),
                                    QStringLiteral("brushStrokes"), QStringLiteral("lightSweep"),
                                    QStringLiteral("lensFlare"), QStringLiteral("emboss"),
                                    QStringLiteral("edgeDetect"), QStringLiteral("neonOutline")})
            QTest::newRow(qPrintable(kind)) << kind;
    }

    void blurEffectsMatchCpu()
    {
        if (!gpu::available())
            QSKIP("no Direct3D 11 device");
        QFETCH(QString, kind);
        const QImage original = sample();
        const Clip clip = effectClip(kind);
        QImage cpu = original, gpu = original;
        gpu::setEnabled(false);
        fx::render(cpu, clip, 0.8, 0.8);
        gpu::setEnabled(true);
        fx::render(gpu, clip, 0.8, 0.8);
        int diffs = 0, maxDelta = 0, dx = -1, dy = -1;
        for (int y = 0; y < cpu.height(); ++y)
            for (int x = 0; x < cpu.width(); ++x) {
                const QRgb a = cpu.pixel(x, y), b = gpu.pixel(x, y);
                const int d = std::max({std::abs(qRed(a) - qRed(b)), std::abs(qGreen(a) - qGreen(b)),
                                        std::abs(qBlue(a) - qBlue(b)), std::abs(qAlpha(a) - qAlpha(b))});
                if (d) {
                    if (!diffs) {
                        dx = x;
                        dy = y;
                    }
                    ++diffs;
                    maxDelta = std::max(maxDelta, d);
                }
            }
        // fxlight.cpp works in double, the shaders in float32: a 1/255 rounding tie can flip.
        QVERIFY2(maxDelta <= 1, qPrintable(QStringLiteral("%1: %2 pixels differ, max delta %3 at %4,%5")
                                              .arg(kind).arg(diffs).arg(maxDelta).arg(dx).arg(dy)));
    }
};

QTEST_GUILESS_MAIN(GpuTest)
#include "tst_gpu.moc"
