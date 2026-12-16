// The Pen tool: real Bézier masks drawn with clicks and drags through PenTool (the code the viewer's QML
// overlay calls), one undo step per gesture, and the picture the CPU renderer then makes. Pixels are
// checked against curves worked out here by hand (De Casteljau), not against the renderer's own maths.

#include "editsession.h"
#include "penpath.h"
#include "pentool.h"
#include "renderer.h"

#include <QJsonArray>
#include <QTest>

#include <cmath>
#include <memory>

using namespace moga;

namespace {

const QSize kSize(192, 108);

bool lit(const QImage &image, double fx, double fy)
{
    const int x = int(std::lround(fx * image.width())), y = int(std::lround(fy * image.height()));
    if (!QRect(QPoint(0, 0), image.size()).contains(x, y))
        return false;
    const QRgb c = image.pixel(x, y);
    return qRed(c) + qGreen(c) + qBlue(c) > 600;
}

QImage render(const EditSession &s, QSize size = kSize)
{
    FrameRenderer r;
    return r.render(s.project(), QString(), 0.5, size);
}

int undoDepth(const EditSession &s)
{
    EditSession copy = s;
    int n = 0;
    while (copy.undo())
        ++n;
    return n;
}

PenTool::Metrics metrics() { return {}; } // 16:9, the Mac's grab radii

} // namespace

class PenToolTest : public QObject {
    Q_OBJECT

    struct Rig {
        EditSession session;
        PenTool pen{session};
        QString clip;
        Rig()
        {
            session.newProject(1920, 1080, 30);
            clip = session.addSolid(0, {1, 1, 1, 1}, 5);
            pen.setClip(clip);
        }
        QJsonObject path(int mask = 0) const { return pen.path(mask); }
        // One gesture: press, optional drag, release.
        void click(QPointF at, bool penOn = true)
        {
            pen.press(at, metrics(), penOn, 0);
            pen.release();
        }
        void stroke(QPointF from, QPointF to, bool penOn = true)
        {
            QVERIFY(pen.press(from, metrics(), penOn, 0));
            for (int i = 1; i <= 6; ++i)
                pen.drag(from + (to - from) * i / 6.0, metrics(), false);
            pen.release();
        }
    };

private slots:
    void pathMath()
    {
        QJsonObject p{{"vertices", QJsonArray()}, {"closed", false}};
        QCOMPARE(pen::append(p, 0.2, 0.5), 0);
        QCOMPARE(pen::append(p, 0.8, 0.5), 1);
        pen::setTangents(p, 1, 0.1, 0.3); // out (0.1, 0.3), in the opposite side
        QCOMPARE(pen::outHandle(p, 1), QPointF(0.9, 0.8));
        QCOMPARE(pen::inHandle(p, 1), QPointF(0.7, 0.2));
        // The cubic at t = 0.5 of (0.2,0.5) (0.2,0.5) (0.7,0.2) (0.8,0.5): worked out by hand.
        const QPointF mid = pen::eval(p, 0, 0.5);
        QVERIFY(std::abs(mid.x() - 0.4625) < 1e-9 && std::abs(mid.y() - 0.3875) < 1e-9);
        // Inserting a point does not bend the curve: both halves still pass through the same points.
        QJsonObject q = p;
        const int at = pen::insertPoint(q, 0, 0.5);
        QCOMPARE(at, 1);
        QCOMPARE(pen::count(q), 3);
        QVERIFY(std::abs(pen::vertexAt(q, 1).x() - mid.x()) < 1e-9 && std::abs(pen::vertexAt(q, 1).y() - mid.y()) < 1e-9);
        const QPointF a = pen::eval(p, 0, 0.25), b = pen::eval(q, 0, 0.5);
        QVERIFY(std::abs(a.x() - b.x()) < 1e-9 && std::abs(a.y() - b.y()) < 1e-9);
        // A handle moved without Alt keeps the other one opposite and as long as it was.
        pen::setHandle(q, 2, true, 0.0, 0.2, false);
        QVERIFY(std::abs(pen::inHandle(q, 2).x() - pen::vertexAt(q, 2).x()) < 1e-9);
        QVERIFY(pen::inHandle(q, 2).y() < pen::vertexAt(q, 2).y());
        // With Alt they part.
        pen::setHandle(q, 2, true, 0.2, 0.0, true);
        QVERIFY(std::abs(pen::inHandle(q, 2).x() - pen::vertexAt(q, 2).x()) < 1e-9);
        // Fewer than three points cannot stay closed.
        pen::setClosed(q, true);
        QVERIFY(pen::isClosed(q));
        pen::removeVertex(q, 0);
        QVERIFY(!pen::isClosed(q));
        QCOMPARE(pen::count(q), 2);
    }

    // Three clicks and a click on the first point: a closed triangle, four gestures, four undo steps, and
    // the renderer cuts the white layer to it.
    void triangleFromClicks()
    {
        Rig r;
        const int before = undoDepth(r.session);
        r.click({0.3, 0.3});
        r.click({0.7, 0.3});
        r.click({0.5, 0.7});
        QCOMPARE(pen::count(r.path()), 3);
        QVERIFY(!pen::isClosed(r.path()));
        QCOMPARE(undoDepth(r.session), before + 3); // one step per click
        // Open: nothing cuts yet.
        QVERIFY(lit(render(r.session), 0.1, 0.9));
        // The first point closes it.
        r.click({0.3, 0.3});
        QVERIFY(pen::isClosed(r.path()));
        QCOMPARE(undoDepth(r.session), before + 4);
        const QImage img = render(r.session);
        QVERIFY(lit(img, 0.5, 0.4));
        QVERIFY(!lit(img, 0.1, 0.9));
        QVERIFY(!lit(img, 0.9, 0.1));
        QVERIFY(!lit(img, 0.5, 0.8));
        // Undo takes the points off one by one.
        QVERIFY(r.session.undo());
        QVERIFY(!pen::isClosed(r.path()));
        QVERIFY(r.session.undo());
        QCOMPARE(pen::count(r.path()), 2);
    }

    // Dragging while adding a point pulls its tangents; the rendered edge is the Bézier, not the chord.
    void dragMakesACurve()
    {
        Rig r;
        const int before = undoDepth(r.session);
        r.click({0.2, 0.5});
        r.stroke({0.8, 0.5}, {0.9, 0.8}); // out (0.1, 0.3), in (-0.1, -0.3)
        r.click({0.5, 0.9});
        r.click({0.2, 0.5}); // closes
        QCOMPARE(undoDepth(r.session), before + 4);
        const QJsonObject p = r.path();
        QVERIFY(pen::isClosed(p));
        QCOMPARE(pen::count(p), 3);
        QVERIFY(std::abs(pen::inHandle(p, 1).x() - 0.7) < 1e-3 && std::abs(pen::inHandle(p, 1).y() - 0.2) < 1e-3);
        const QImage img = render(r.session);
        // The edge between the first two points bulges up to y = 0.3875 at x = 0.4625.
        QVERIFY(lit(img, 0.4625, 0.43));  // above the chord (y = 0.5): lit only because it curves
        QVERIFY(!lit(img, 0.4625, 0.33)); // above the curve
        QVERIFY(lit(img, 0.5, 0.7));      // inside the lower part
        QVERIFY(!lit(img, 0.1, 0.9));
    }

    // Moving a point and a handle: one undo step each, and the picture follows.
    void editPointsAndHandles()
    {
        Rig r;
        r.click({0.2, 0.5});
        r.click({0.8, 0.5});
        r.click({0.5, 0.9});
        r.click({0.2, 0.5}); // closed triangle (0.2,0.5) (0.8,0.5) (0.5,0.9)
        QVERIFY(!lit(render(r.session), 0.5, 0.3));
        const int depth = undoDepth(r.session);
        // Drag the bottom point up to (0.5, 0.2): the triangle now sits above the line.
        r.stroke({0.5, 0.9}, {0.5, 0.2});
        QCOMPARE(undoDepth(r.session), depth + 1);
        QVERIFY(std::abs(pen::vertexAt(r.path(), 2).y() - 0.2) < 1e-6);
        QVERIFY(lit(render(r.session), 0.5, 0.35));
        QVERIFY(!lit(render(r.session), 0.5, 0.8));
        QVERIFY(r.session.undo());
        QVERIFY(std::abs(pen::vertexAt(r.path(), 2).y() - 0.9) < 1e-6);
        QVERIFY(r.session.redo());
        // Turn the corner smooth, then pull its out handle; the in handle stays opposite.
        QVERIFY(r.pen.toggleSmooth(0, 2));
        QVERIFY(pen::hasOut(r.path(), 2) && pen::hasIn(r.path(), 2));
        const QPointF out = pen::outHandle(r.path(), 2);
        r.pen.select(0, 2);
        r.stroke(out, out + QPointF(0.0, -0.1));
        const QPointF v = pen::vertexAt(r.path(), 2);
        const QPointF o = pen::outHandle(r.path(), 2) - v, i = pen::inHandle(r.path(), 2) - v;
        QVERIFY(std::abs(o.x() - (out.x() - v.x())) < 1e-6 && std::abs(o.y() + 0.1 - (out.y() - v.y())) < 1e-6 + 0.0);
        QVERIFY(std::abs(o.x() * i.y() - o.y() * i.x()) < 1e-9); // on one line
        QVERIFY(o.x() * i.x() + o.y() * i.y() < 0);             // on opposite sides
        // Delete the point: the path is left with two and no longer cuts anything.
        QVERIFY(r.pen.deleteVertex(0, 2));
        QCOMPARE(pen::count(r.path()), 2);
        QVERIFY(lit(render(r.session), 0.1, 0.9));
    }

    // A press on an outline adds a point there without changing the shape.
    void edgeInsertsAPoint()
    {
        Rig r;
        r.click({0.2, 0.3});
        r.click({0.8, 0.3});
        r.click({0.5, 0.8});
        r.click({0.2, 0.3});
        const QImage before = render(r.session);
        const int depth = undoDepth(r.session);
        r.click({0.5, 0.3}); // on the top edge
        QCOMPARE(pen::count(r.path()), 4);
        QCOMPARE(undoDepth(r.session), depth + 1);
        QVERIFY(std::abs(pen::vertexAt(r.path(), 1).x() - 0.5) < 0.02);
        const QImage after = render(r.session);
        for (const QPointF &p : {QPointF(0.5, 0.5), QPointF(0.3, 0.4), QPointF(0.5, 0.2), QPointF(0.1, 0.9)})
            QCOMPARE(lit(after, p.x(), p.y()), lit(before, p.x(), p.y()));
    }

    // No clip picked: the first press makes a Shape Layer (a solid with a stroked line), as one undo step.
    void noClipMakesAShapeLayer()
    {
        EditSession s;
        s.newProject(1920, 1080, 30);
        PenTool pen(s);
        pen.setClip({});
        const int before = undoDepth(s);
        QVERIFY(pen.press({0.2, 0.5}, metrics(), true, 0));
        pen.drag({0.2, 0.5}, metrics(), false);
        pen.release();
        QCOMPARE(s.project().clips.size(), 1);
        QVERIFY(!pen.clip().isEmpty());
        QCOMPARE(undoDepth(s), before + 1);
        PenTool again(s);
        again.setClip(pen.clip());
        QVERIFY(pen.press({0.8, 0.5}, metrics(), true, 0));
        pen.release();
        QCOMPARE(pen::count(pen.path(0)), 2);
        // The open line is stroked (8 points), so it shows even though it is not closed.
        // (the stroke is 8 px of a 1080-line frame, so look at it on a bigger render)
        const QImage img = render(s, QSize(960, 540));
        QVERIFY(lit(img, 0.5, 0.5));
        QVERIFY(!lit(img, 0.5, 0.2));
        QVERIFY(s.undo());
        QVERIFY(s.undo());
        QVERIFY(s.project().clips.isEmpty());
    }

    // A mask's offsetX / offsetY moves where its points are painted: presses are compared with them there, and
    // what a drag stores is taken back by the offset (they used to be compared with the stored place).
    void followsTheMaskOffset()
    {
        Rig r;
        r.click({0.3, 0.3});
        r.click({0.7, 0.3});
        r.click({0.5, 0.7});
        r.click({0.3, 0.3}); // closed: (0.3,0.3) (0.7,0.3) (0.5,0.7)
        QVERIFY(r.session.setVectorMask(r.clip, 0, "offsetX", 0.1));
        QVERIFY(r.session.setVectorMask(r.clip, 0, "offsetY", 0.05));
        // Painted at (0.4,0.35) (0.8,0.35) (0.6,0.75). The stored place of a point is no longer on it.
        QVERIFY(!r.pen.press({0.7, 0.3}, metrics(), false, 0));
        const int depth = undoDepth(r.session);
        r.stroke({0.8, 0.35}, {0.9, 0.45}, false);
        QCOMPARE(undoDepth(r.session), depth + 1);
        const QPointF v = pen::vertexAt(r.path(), 1);
        QVERIFY(std::abs(v.x() - 0.8) < 1e-6 && std::abs(v.y() - 0.4) < 1e-6); // painted (0.9,0.45) minus the offset
        const QImage img = render(r.session);
        QVERIFY(lit(img, 0.63, 0.5));   // inside the painted triangle (0.4,0.35) (0.9,0.45) (0.6,0.75)
        QVERIFY(!lit(img, 0.3, 0.3));
        QVERIFY(!lit(img, 0.85, 0.7));
        // The Pen on: a press on the painted edge puts a point there, in stored space.
        QVERIFY(r.pen.press({0.65, 0.4}, metrics(), true, 0));
        r.pen.release();
        QCOMPARE(pen::count(r.path()), 4);
        const QPointF added = pen::vertexAt(r.path(), 1);
        QVERIFY(std::abs(added.x() - 0.55) < 0.03 && std::abs(added.y() - 0.35) < 0.03);
        // A new point at the end of an open path is stored the same way.
        r.pen.newPath();
        r.click({0.2, 0.8});
        r.click({0.4, 0.8});
        QVERIFY(std::abs(pen::vertexAt(r.path(1), 1).x() - 0.4) < 1e-6); // a new mask has no offset
    }

    // With the Pen off a press far from any point does nothing and leaves no undo step.
    void penOffOnlyGrabsPoints()
    {
        Rig r;
        r.click({0.3, 0.3});
        r.click({0.7, 0.3});
        r.click({0.5, 0.7});
        const int depth = undoDepth(r.session);
        QVERIFY(!r.pen.press({0.9, 0.9}, metrics(), false, 0));
        QCOMPARE(undoDepth(r.session), depth);
        r.stroke({0.7, 0.3}, {0.8, 0.4}, false);
        QCOMPARE(undoDepth(r.session), depth + 1);
        QVERIFY(std::abs(pen::vertexAt(r.path(), 1).x() - 0.8) < 1e-6);
    }
};

QTEST_GUILESS_MAIN(PenToolTest)
#include "tst_pen.moc"
