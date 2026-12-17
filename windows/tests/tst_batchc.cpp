// Batch C of the Mac parity work: the shape and particle editors, the Track section's engine calls and
// the grade wheels, at the level of the editing session and the renderer (no GUI).
#include "editsession.h"
#include "renderer.h"
#include "trackrun.h"

#include <QTest>

using namespace moga;

namespace {

constexpr QSize kSize(320, 180);

QImage render(const EditSession &s)
{
    FrameRenderer r;
    return r.render(s.project(), QString(), 1.0, kSize);
}

const Clip *clip(const EditSession &s, const QString &id)
{
    for (const Clip &c : s.project().clips)
        if (c.id == id)
            return &c;
    return nullptr;
}

QJsonObject spec(const EditSession &s, const QString &id, const char *key)
{
    return clip(s, id)->raw.value(QLatin1String(key)).toObject();
}

} // namespace

class BatchC : public QObject {
    Q_OBJECT

private slots:
    void everyShapeFieldChangesThePictureAndUndoes()
    {
        EditSession s;
        s.newProject(640, 360, 30);
        const QString id = s.addShape(0, "rectangle");
        const auto edits = [&](const char *field, const QVariant &value) {
            const QImage before = render(s);
            const QJsonObject old = spec(s, id, "shape");
            QVERIFY2(s.setShape(id, field, value), field);
            QVERIFY2(render(s) != before, field);
            QVERIFY(s.undo());
            QCOMPARE(spec(s, id, "shape"), old);
            QVERIFY(s.redo());
        };
        edits("width", 1.2);
        edits("height", 0.8);
        edits("corner", 60);
        edits("outline", 20);
        edits("outlineColor", QVariantList{1, 0, 0, 1});
        edits("kind", "star");
        edits("points", 8);
        edits("inner", 70);
    }

    void everyParticleFieldIsStoredAndUndoes()
    {
        EditSession s;
        s.newProject(640, 360, 30);
        const QString id = s.addParticles(0, "sparks");
        const QList<std::pair<const char *, QVariant>> edits{
            {"sprite", "square"}, {"rate", 120}, {"life", 3}, {"speed", 0.9}, {"angle", 45}, {"spread", 200},
            {"gravity", -0.4}, {"size", 0.08}, {"sizeEnd", 1.5}, {"x", 0.2}, {"y", 0.4}, {"width", 0.6},
            {"seed", 33}, {"fadeColor", false}, {"prewarm", true}, {"endColor", QVariantList{0, 0, 1, 1}}};
        for (const auto &[field, value] : edits) {
            const QJsonObject old = spec(s, id, "particles");
            QVERIFY2(s.setParticles(id, field, value), field);
            QVERIFY2(spec(s, id, "particles") != old, field);
            QVERIFY(s.undo());
            QCOMPARE(spec(s, id, "particles"), old);
            QVERIFY(s.redo());
        }
        const QImage before = render(s);
        QVERIFY(s.setParticles(id, "size", 0.2));
        QVERIFY(render(s) != before);
    }

    void measuringOnACopyStoresNothingUntilAsked()
    {
        EditSession s;
        MediaAsset a;
        a.name = "a_clip";
        a.kind = "video";
        a.duration = 2;
        a.width = 320;
        a.height = 180;
        a.fps = 30;
        a.path = a.resolvedPath = QString::fromUtf8(MOGA_TEST_DATA) + "/a_clip.mp4";
        const QString id = s.addClip(s.addAsset(a), {}, 0, std::nullopt, 1.0);
        QString note, error;
        QVERIFY(tracking::measureClip(s.project(), id, false, &note, &error).isEmpty()); // no target yet
        QVERIFY(error.contains("target"));
        QVERIFY(s.setTrackTarget(id, 0.5, 0.5, 0.2));
        for (const bool planar : {false, true}) {
            int last = -1;
            const auto stopAfterFirst = [&](int processed, int total) {
                if (total > 1)
                    last = processed;
                return processed < 1;
            };
            QVERIFY(tracking::measureClip(s.project(), id, planar, &note, &error, stopAfterFirst).isEmpty());
            QCOMPARE(last, 1);
            QCOMPARE(error, QStringLiteral("Tracking cancelled."));
        }
        const QJsonObject point = tracking::measureClip(s.project(), id, false, &note, &error);
        QVERIFY2(point.value("samples").toArray().size() >= 2, qPrintable(error));
        QVERIFY(!note.isEmpty());
        QVERIFY(s.trackData(id).value("samples").toArray().isEmpty());
        const QJsonObject camera = tracking::measureClip(s.project(), id, true, &note, &error);
        QVERIFY2(camera.value("planar").toBool(), qPrintable(error));
        QVERIFY(!camera.contains("x"));
        QVERIFY(s.setTrackData(id, point));
        QVERIFY(!unsupportedFeatures(s.project()).contains("Motion tracking"));
        QVERIFY(s.undo());
        QVERIFY(s.trackData(id).value("samples").toArray().isEmpty());
    }

    void theGradeWheelsTintTheirRange()
    {
        EditSession s;
        s.newProject(640, 360, 30);
        MediaAsset a;
        a.name = "a_clip";
        a.kind = "video";
        a.duration = 2;
        a.width = 320;
        a.height = 180;
        a.fps = 30;
        a.path = a.resolvedPath = QString::fromUtf8(MOGA_TEST_DATA) + "/a_clip.mp4";
        const QString id = s.addClip(s.addAsset(a), {}, 0);
        // Red minus blue over the whole frame.
        const auto warmth = [](const QImage &image) {
            double sum = 0;
            for (int y = 0; y < image.height(); ++y)
                for (int x = 0; x < image.width(); ++x)
                    sum += qRed(image.pixel(x, y)) - qBlue(image.pixel(x, y));
            return sum / (image.width() * image.height());
        };
        const QImage grey = render(s);
        QVERIFY(s.setAdjustment(id, "grade.midtones.x", 1.0)); // the puck to the right: red
        QVERIFY(warmth(render(s)) > warmth(grey) + 10);
        QVERIFY(s.undo());
        QCOMPARE(render(s), grey);
    }
};

QTEST_GUILESS_MAIN(BatchC)
#include "tst_batchc.moc"
