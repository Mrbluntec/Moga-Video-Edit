// Batch D of the Mac parity work: direct manipulation in the viewer, at the level of the editing session and
// the renderer (the drags themselves are in the app's --selftest).
#include "editsession.h"
#include "renderer.h"
#include "trackrun.h"

#include <QTest>

using namespace moga;

namespace {

std::optional<AxisGizmo> gizmo(const EditSession &s, const QString &id)
{
    return FrameRenderer::gizmo(s.activeComposition(), id, 1.0);
}

bool nearly(QPointF a, double x, double y) { return std::abs(a.x() - x) < 1e-6 && std::abs(a.y() - y) < 1e-6; }

} // namespace

class BatchD : public QObject {
    Q_OBJECT

private slots:
    void theGizmoSitsOnTheLayerAndItsAxesRunRightAndDown()
    {
        EditSession s;
        s.newProject(640, 360, 30);
        const QString shape = s.addShape(0, "rectangle");
        QVERIFY(s.setClipProperty(shape, ClipProperty::X, 0.25));
        auto g = gizmo(s, shape);
        QVERIFY(g && !g->threeD);
        QVERIFY(nearly(g->origin, 0.75, 0.5));
        QVERIFY(g->x.x() > g->origin.x() && std::abs(g->x.y() - g->origin.y()) < 1e-6);
        QVERIFY(g->y.y() > g->origin.y() && std::abs(g->y.x() - g->origin.x()) < 1e-6);

        const QString title = s.addTitle("Hello", 0, 5);
        QVERIFY(s.setClipProperty(title, ClipProperty::X, -0.2)); // text.x = 0.3
        QVERIFY(s.setClipProperty(title, ClipProperty::Y, 0.3));  // text.y = 0.8
        g = gizmo(s, title);
        QVERIFY(g && nearly(g->origin, 0.3, 0.8));
        QVERIFY(!FrameRenderer::gizmo(s.activeComposition(), "nobody", 1.0));
    }

    void aLayerInDepthIsSeenThroughTheCameraAndHasAZArrow()
    {
        EditSession s;
        s.newProject(640, 360, 30);
        const QString shape = s.addShape(0, "rectangle");
        QVERIFY(s.setClipProperty(shape, ClipProperty::X, 0.25));
        QVERIFY(s.setLayer3D(shape, "posZ", 400, 1.0));
        const auto g = gizmo(s, shape);
        QVERIFY(g && g->threeD);
        QVERIFY(g->origin.x() > 0.5 && g->origin.x() < 0.75); // farther away, so closer to the middle
        QVERIFY(g->z.x() < g->origin.x()); // Z runs away from the viewer, towards the vanishing point

        const QString light = s.addLightLayer(0, 5);
        QVERIFY(s.setLight(light, "posX", 0, std::nullopt));
        QVERIFY(s.setLight(light, "posY", 0, std::nullopt));
        QVERIFY(s.setLight(light, "posZ", 0, std::nullopt));
        const auto l = gizmo(s, light);
        QVERIFY(l && l->threeD && nearly(l->origin, 0.5, 0.5));
        const QString camera = s.addCameraLayer(0, 5);
        QVERIFY(!gizmo(s, camera));
    }

    void theTargetKeepsItsFrameAndTrackingStartsThere()
    {
        EditSession s;
        s.newProject(320, 180, 30);
        MediaAsset a;
        a.path = "/no/such/v.mp4";
        a.kind = "video";
        a.name = "a_clip.mp4";
        a.resolvedPath = QString::fromUtf8(MOGA_TEST_DATA) + "/a_clip.mp4";
        a.duration = 2;
        a.width = 320;
        a.height = 180;
        a.fps = 30;
        const QString id = s.addClip(s.addAsset(a), {}, 0, std::nullopt, 1.0);
        QVERIFY(!id.isEmpty());
        QVERIFY(s.setTrackTarget(id, 0.5, 0.5, 0.3, 0.5));
        QCOMPARE(s.trackData(id).value("anchor").toDouble(), 0.5);
        QVERIFY(s.setTrackTarget(id, 0.5, 0.5, 0.3, 99)); // past the end of the clip
        QCOMPARE(s.trackData(id).value("anchor").toDouble(), 1.0);
        QVERIFY(s.undo());
        QCOMPARE(s.trackData(id).value("anchor").toDouble(), 0.5);

        QString error;
        const QJsonObject measured = tracking::measureClip(s.project(), id, false, nullptr, &error);
        QVERIFY2(!measured.isEmpty(), qPrintable(error));
        QVERIFY(std::abs(measured.value("anchor").toDouble() - 0.5) < 0.02);
        // The frame the target was placed at is the one that has not moved.
        bool found = false;
        for (const QJsonValue &v : measured.value("samples").toArray()) {
            const QJsonObject o = v.toObject();
            if (std::abs(o.value("t").toDouble() - 0.5) < 0.02) {
                found = true;
                QCOMPARE(o.value("dx").toDouble(), 0.0);
                QCOMPARE(o.value("dy").toDouble(), 0.0);
            }
        }
        QVERIFY(found);
    }
};

QTEST_MAIN(BatchD)
#include "tst_batchd.moc"
