// The viewer's scale and rotate handles: the maths the QML box calls (moga::viewer) is run for a drag, the
// result is written to the clip and the CPU renderer paints it. Pixels are checked against positions worked
// out by hand: a white layer with one off-centre square cut into it, so a wrong pivot, a wrong rotation
// direction or an ignored offset puts the square somewhere else.

#include "editsession.h"
#include "renderer.h"
#include "viewerxform.h"

#include <QJsonArray>
#include <QTest>

#include <cmath>

using namespace moga;

namespace {

const QSize kSize(192, 108);

bool lit(const QImage &image, double x, double y)
{
    const int px = int(std::lround(x)), py = int(std::lround(y));
    if (!QRect(QPoint(0, 0), image.size()).contains(px, py))
        return false;
    const QRgb c = image.pixel(px, py);
    return qRed(c) + qGreen(c) + qBlue(c) > 600;
}

QJsonObject vertex(double x, double y)
{
    return {{"x", x}, {"y", y}, {"inX", 0.0}, {"inY", 0.0}, {"outX", 0.0}, {"outY", 0.0}};
}

} // namespace

class ViewerHandlesTest : public QObject {
    Q_OBJECT

    // A white solid with a closed square mask: centre (0.3, 0.5), 0.2 of the width each way.
    struct Rig {
        EditSession s;
        QString clip;
        Rig()
        {
            s.newProject(1920, 1080, 30);
            clip = s.addSolid(0, {1, 1, 1, 1}, 5);
            const QJsonArray vs{vertex(0.2, 0.4), vertex(0.4, 0.4), vertex(0.4, 0.6), vertex(0.2, 0.6)};
            s.addFreeformMask(clip, QJsonObject{{"vertices", vs}, {"closed", true}});
        }
        QImage render() const
        {
            FrameRenderer r;
            return r.render(s.project(), QString(), 0.5, kSize);
        }
    };

    static QSizeF canvas() { return QSizeF(kSize); }
    static QPointF square() { return {0.3 * kSize.width(), 0.5 * kSize.height()}; } // the square's centre

private slots:
    void untouchedPlacement()
    {
        Rig r;
        const QImage img = r.render();
        QVERIFY(lit(img, square().x(), square().y()));
        QVERIFY(!lit(img, 0.7 * kSize.width(), square().y()));
        // placement() with the defaults is the identity.
        const QPointF p = viewer::placement({}, canvas()).map(square());
        QVERIFY(std::abs(p.x() - square().x()) < 1e-9 && std::abs(p.y() - square().y()) < 1e-9);
    }

    // Grabbing a corner and pulling it 1.5 times farther from the centre scales by 1.5 about the centre.
    void scaleDragAboutTheCentre()
    {
        Rig r;
        const viewer::Layer start;
        const QPointF pivot = viewer::pivot(start, canvas());
        const QPointF grab(kSize.width(), kSize.height()); // the bottom right corner
        const double sc = viewer::scaleByDrag(start, canvas(), grab, pivot + (grab - pivot) * 1.5);
        QVERIFY(std::abs(sc - 1.5) < 1e-3);
        QVERIFY(r.s.setClipProperty(r.clip, ClipProperty::Scale, sc));
        const QImage img = r.render();
        // Centre of the square: 38.4 px left of the pivot becomes 57.6 px left of it.
        QVERIFY(lit(img, 96 - 57.6, 54));
        QVERIFY(lit(img, 15, 54));   // inside only because it grew (the unscaled square starts at x = 38)
        QVERIFY(!lit(img, 96, 54));  // between the square and the centre line, outside both
        QVERIFY(!lit(img, 96 + 57.6, 54));
        // Shrinking too: half the distance gives half the size, the square moves in.
        const double half = viewer::scaleByDrag(start, canvas(), grab, pivot + (grab - pivot) * 0.5);
        QVERIFY(std::abs(half - 0.5) < 1e-3);
        QVERIFY(r.s.setClipProperty(r.clip, ClipProperty::Scale, half));
        const QImage small = r.render();
        QVERIFY(lit(small, 96 - 19.2, 54));
        QVERIFY(!lit(small, 40, 54)); // where the full-size square sat
    }

    // The pivot moves with the layer's offset: scaling a layer sitting 0.1 to the right keeps the pivot put.
    void scaleDragAboutTheMovedPivot()
    {
        Rig r;
        QVERIFY(r.s.setClipProperty(r.clip, ClipProperty::X, 0.1));
        viewer::Layer start;
        start.x = 0.1;
        const QPointF pivot = viewer::pivot(start, canvas());
        QVERIFY(std::abs(pivot.x() - (96 + 19.2)) < 1e-9 && std::abs(pivot.y() - 54) < 1e-9);
        const QPointF grab = viewer::center(start, canvas()) + QPointF(60, 30);
        const double sc = viewer::scaleByDrag(start, canvas(), grab, pivot + (grab - pivot) * 2.0);
        QVERIFY(std::abs(sc - 2.0) < 1e-3);
        QVERIFY(r.s.setClipProperty(r.clip, ClipProperty::Scale, sc));
        const QImage img = r.render();
        // p' = pivot + 2 * (p - centre of the frame): 115.2 + 2 * (57.6 - 96)
        QVERIFY(lit(img, 115.2 - 76.8, 54));
        QVERIFY(!lit(img, 115.2 - 76.8 + 48, 54));
        // The same point the placement transform reports.
        viewer::Layer end = start;
        end.scale = sc;
        const QPointF m = viewer::placement(end, canvas()).map(square());
        QVERIFY(std::abs(m.x() - 38.4) < 1e-6 && std::abs(m.y() - 54) < 1e-6);
    }

    // Grab the handle above the centre and swing it to the right: +90 degrees, clockwise. The square, left
    // of the centre, goes to the top. A counter-clockwise renderer would put it at the bottom.
    void rotateDragIsClockwise()
    {
        Rig r;
        const viewer::Layer start;
        const QPointF pivot = viewer::pivot(start, canvas());
        const QPointF grab = pivot + QPointF(0, -40);
        const double deg = viewer::rotateByDrag(start, canvas(), grab, pivot + QPointF(40, 0), false);
        QVERIFY(std::abs(deg - 90) < 0.11);
        QVERIFY(r.s.setClipProperty(r.clip, ClipProperty::Rotation, deg));
        const QImage img = r.render();
        QVERIFY(lit(img, 96, 54 - 38.4)); // up
        QVERIFY(!lit(img, 96, 54 + 38.4)); // not down
        QVERIFY(!lit(img, 57.6, 54));      // no longer on the left
        // The other way round is -90.
        const double back = viewer::rotateByDrag(start, canvas(), grab, pivot + QPointF(-40, 0), false);
        QVERIFY(std::abs(back + 90) < 0.11);
        QVERIFY(r.s.setClipProperty(r.clip, ClipProperty::Rotation, back));
        const QImage ccw = r.render();
        QVERIFY(lit(ccw, 96, 54 + 38.4));
        QVERIFY(!lit(ccw, 96, 54 - 38.4));
    }

    // Shift snaps to 15 degrees; a drag that crosses the 180 degree seam takes the short way.
    void rotateSnapAndSeam()
    {
        const viewer::Layer start;
        const QPointF pivot = viewer::pivot(start, canvas());
        const QPointF grab = pivot + QPointF(0, -40);
        const double a = 37 * M_PI / 180; // 37 degrees clockwise from straight up
        const QPointF to = pivot + QPointF(40 * std::sin(a), -40 * std::cos(a));
        QVERIFY(std::abs(viewer::rotateByDrag(start, canvas(), grab, to, true) - 30) < 1e-9);
        QVERIFY(std::abs(viewer::rotateByDrag(start, canvas(), grab, to, false) - 37) < 0.11);
        viewer::Layer turned;
        turned.rotation = 170;
        const QPointF g2 = pivot + QPointF(40 * std::sin(170 * M_PI / 180), -40 * std::cos(170 * M_PI / 180));
        const QPointF t2 = pivot + QPointF(40 * std::sin(-170 * M_PI / 180), -40 * std::cos(-170 * M_PI / 180));
        // From 170 to 190 degrees, not back through 0.
        QVERIFY(std::abs(viewer::rotateByDrag(turned, canvas(), g2, t2, false) - 190) < 0.11);
    }

    // Rotating a layer that sits off-centre turns it about its own pivot.
    void rotateAboutTheMovedPivot()
    {
        Rig r;
        QVERIFY(r.s.setClipProperty(r.clip, ClipProperty::Y, 0.2));
        viewer::Layer start;
        start.y = 0.2;
        const QPointF pivot = viewer::pivot(start, canvas());
        QVERIFY(std::abs(pivot.y() - (54 + 21.6)) < 1e-9);
        const QPointF grab = pivot + QPointF(0, -30);
        const double deg = viewer::rotateByDrag(start, canvas(), grab, pivot + QPointF(30, 0), false);
        QVERIFY(r.s.setClipProperty(r.clip, ClipProperty::Rotation, deg));
        // p' = pivot + R90 * (p - frame centre), R90 clockwise (x, y) -> (-y, x): (-38.4, 0) -> (0, -38.4)
        const QImage img = r.render();
        QVERIFY(lit(img, 96, 75.6 - 38.4));
        QVERIFY(!lit(img, 96, 75.6 + 30));
    }
};

QTEST_GUILESS_MAIN(ViewerHandlesTest)
#include "tst_viewer.moc"
