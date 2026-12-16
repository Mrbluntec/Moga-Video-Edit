// Rectangle and ellipse mask handles of the viewer: the gestures (MaskBoxTool, the code the QML overlay calls
// through the controller) draw, move and resize masks, one undo step each, and the CPU renderer paints them.
// Pixels are compared with the shape worked out here by hand (a point is inside or it is not), skipping only
// the pixels within two of an edge where anti-aliasing makes the colour a blend.

#include "editsession.h"
#include "maskbox.h"
#include "maskboxtool.h"
#include "penpath.h"
#include "renderer.h"
#include "viewerxform.h"

#include <QJsonArray>
#include <QTest>

#include <cmath>
#include <functional>

using namespace moga;
using maskbox::Handle;

namespace {

const QSize kSize(192, 108);
constexpr double kAspect = 16.0 / 9.0;

bool lit(const QImage &image, int x, int y)
{
    if (!QRect(QPoint(0, 0), image.size()).contains(x, y))
        return false;
    const QRgb c = image.pixel(x, y);
    return qRed(c) + qGreen(c) + qBlue(c) > 600;
}

using Inside = std::function<bool(double, double)>;

struct Compared {
    int bad = 0;      // pixels whose colour disagrees with `inside`
    int inside = 0;   // pixels checked that should be lit
    int outside = 0;  // pixels checked that should be dark
};

Compared compare(const QImage &img, const Inside &inside, double marginPx = 2.0)
{
    Compared out;
    const double mx = marginPx / img.width(), my = marginPx / img.height();
    for (int y = 0; y < img.height(); ++y)
        for (int x = 0; x < img.width(); ++x) {
            const double fx = (x + 0.5) / img.width(), fy = (y + 0.5) / img.height();
            const bool want = inside(fx, fy);
            bool edge = false;
            for (int dx = -1; dx <= 1 && !edge; ++dx)
                for (int dy = -1; dy <= 1; ++dy)
                    if (inside(fx + dx * mx, fy + dy * my) != want)
                        edge = true;
            if (edge)
                continue;
            (want ? out.inside : out.outside)++;
            if (lit(img, x, y) != want)
                ++out.bad;
        }
    return out;
}

bool inRect(double fx, double fy, double l, double t, double r, double b) { return fx >= l && fx <= r && fy >= t && fy <= b; }

bool inEllipse(double fx, double fy, double cx, double cy, double w, double h)
{
    const double u = (fx - cx) / (w / 2), v = (fy - cy) / (h / 2);
    return u * u + v * v <= 1;
}

bool same(double a, double b, double eps = 1e-6) { return std::abs(a - b) < eps; }

int undoDepth(const EditSession &s)
{
    EditSession copy = s;
    int n = 0;
    while (copy.undo())
        ++n;
    return n;
}

} // namespace

class MaskBoxTest : public QObject {
    Q_OBJECT

    struct Rig {
        EditSession session;
        MaskBoxTool tool{session};
        QString clip;
        MaskBoxTool::Metrics metrics;
        Rig()
        {
            session.newProject(1920, 1080, 30);
            clip = session.addSolid(0, {1, 1, 1, 1}, 5);
            tool.setClip(clip);
        }
        QImage render() const
        {
            FrameRenderer r;
            return r.render(session.project(), QString(), 0.5, kSize);
        }
        QJsonObject mask(int i = 0) const { return tool.mask(i); }
        int masks() const { return tool.maskCount(); }
        // One gesture: press, six steps, release. Returns what the press said.
        bool stroke(QPointF from, QPointF to, bool shift = false, bool alt = false)
        {
            const bool ok = tool.press(from, metrics);
            for (int i = 1; i <= 6; ++i)
                tool.drag(from + (to - from) * i / 6.0, metrics, shift, alt);
            tool.release();
            return ok;
        }
        // The mask's box as the renderer will read it.
        maskbox::Box box(int i = 0) const { return *tool.box(i); }
    };

    static void drawn(Rig &r, MaskBoxTool::Shape shape, QPointF a, QPointF b, bool shift = false, bool alt = false)
    {
        r.tool.setShape(shape);
        r.stroke(a, b, shift, alt);
        r.tool.clearDrew();
        r.tool.setShape(MaskBoxTool::Shape::Off);
    }

private slots:
    void geometry()
    {
        using namespace maskbox;
        const Box b{0.4, 0.5, 0.4, 0.4, 0};
        QVERIFY(same(handlePoint(b, Handle::TopLeft, kAspect).x(), 0.2) && same(handlePoint(b, Handle::TopLeft, kAspect).y(), 0.3));
        QVERIFY(same(handlePoint(b, Handle::Right, kAspect).x(), 0.6) && same(handlePoint(b, Handle::Right, kAspect).y(), 0.5));
        QVERIFY(same(handlePoint(b, Handle::Move, kAspect).x(), 0.4));
        const Allow all{true, true, true};
        QCOMPARE(hit(b, {0.2, 0.3}, kAspect, 0.016, {true, true, false}), Handle::TopLeft);
        QCOMPARE(hit(b, {0.6, 0.7}, kAspect, 0.016, all), Handle::BottomRight);
        QCOMPARE(hit(b, {0.4, 0.3}, kAspect, 0.016, all), Handle::Top);
        QCOMPARE(hit(b, {0.4, 0.5}, kAspect, 0.016, all), Handle::Move);
        QCOMPARE(hit(b, {0.5, 0.4}, kAspect, 0.016, all), Handle::None);
        QCOMPARE(hit(b, {0.2, 0.3}, kAspect, 0.016, {false, true, false}), Handle::None);
        // The radius grip sits inside the corner, off the corner handle.
        const QPointF grip = handlePoint(b, Handle::Radius, kAspect);
        QVERIFY(same(grip.x(), 0.2 + kRadiusInset) && same(grip.y(), 0.3 + kRadiusInset * kAspect));
        QCOMPARE(hit(b, grip, kAspect, 0.016, all), Handle::Radius);
        QVERIFY(!hasRadius({0.5, 0.5, 0.05, 0.05, 0}, kAspect));
        // A corner dragged: the opposite corner stays.
        Box d = dragHandle(b, Handle::BottomRight, {0.6, 0.7}, {0.8, 0.9}, kAspect, false, false);
        QVERIFY(same(d.left(), 0.2) && same(d.top(), 0.3) && same(d.right(), 0.8) && same(d.bottom(), 0.9));
        // A side moves one axis only.
        d = dragHandle(b, Handle::Top, {0.4, 0.3}, {0.7, 0.1}, kAspect, false, false);
        QVERIFY(same(d.top(), 0.1) && same(d.bottom(), 0.7) && same(d.left(), 0.2) && same(d.right(), 0.6));
        // About the centre: both edges move.
        d = dragHandle(b, Handle::Right, {0.6, 0.5}, {0.7, 0.5}, kAspect, false, true);
        QVERIFY(same(d.left(), 0.1) && same(d.right(), 0.7) && same(d.top(), 0.3));
        // Dragged past the opposite edge: it stops at the least size instead of turning inside out.
        d = dragHandle(b, Handle::Left, {0.2, 0.5}, {0.9, 0.5}, kAspect, false, false);
        QVERIFY(same(d.w, kMinSize) && same(d.right(), 0.6));
        // Shift on a corner keeps the shape: the bigger growth wins, the far corner stays.
        d = dragHandle(b, Handle::BottomRight, {0.6, 0.7}, {0.8, 0.8}, kAspect, true, false);
        QVERIFY(same(d.w, 0.6) && same(d.h, 0.6) && same(d.left(), 0.2) && same(d.top(), 0.3));
        // Moving.
        d = dragHandle(b, Handle::Move, {0.4, 0.5}, {0.5, 0.4}, kAspect, false, false);
        QVERIFY(same(d.x, 0.5) && same(d.y, 0.4) && same(d.w, 0.4));
        // The radius: 0.1 along from the grip's rest place of a box whose half side is 0.2 is half the way.
        QVERIFY(same(radiusFromDrag(b, {0.2 + kRadiusInset + 0.1, 0.3}, kAspect), 0.5));
        QVERIFY(same(radiusFromDrag(b, {0.0, 0.3}, kAspect), 0.0));
        QVERIFY(same(radiusFromDrag(b, {0.9, 0.3}, kAspect), 1.0));
        // A drag out: corner to corner, square on screen, from the centre.
        d = fromDrag({0.2, 0.2}, {0.6, 0.5}, kAspect, false, false);
        QVERIFY(same(d.x, 0.4) && same(d.y, 0.35) && same(d.w, 0.4) && same(d.h, 0.3));
        d = fromDrag({0.2, 0.2}, {0.5, 0.3}, kAspect, true, false);
        QVERIFY(same(d.w * kAspect, d.h) && same(d.left(), 0.2) && same(d.top(), 0.2));
        d = fromDrag({0.5, 0.5}, {0.7, 0.8}, kAspect, false, true);
        QVERIFY(same(d.x, 0.5) && same(d.y, 0.5) && same(d.w, 0.4) && same(d.h, 0.6));
        d = fromDrag({0.6, 0.7}, {0.2, 0.3}, kAspect, false, false); // dragged up and left
        QVERIFY(same(d.left(), 0.2) && same(d.bottom(), 0.7));
    }

    // Drag out a rectangle: one mask, one undo step, and the layer is cut to exactly that box.
    void drawRectangle()
    {
        Rig r;
        const int before = undoDepth(r.session);
        r.tool.setShape(MaskBoxTool::Shape::Rectangle);
        QVERIFY(r.stroke({0.2, 0.3}, {0.6, 0.7}));
        QVERIFY(r.tool.drew());
        QCOMPARE(r.masks(), 1);
        QCOMPARE(r.mask().value("shape").toString(), QStringLiteral("rectangle"));
        const maskbox::Box b = r.box();
        QVERIFY(same(b.x, 0.4) && same(b.y, 0.5) && same(b.w, 0.4) && same(b.h, 0.4));
        QCOMPARE(undoDepth(r.session), before + 1);
        QCOMPARE(r.tool.picked(), 0);
        const Compared c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.2, 0.3, 0.6, 0.7); });
        QVERIFY(c.inside > 1500 && c.outside > 10000);
        QCOMPARE(c.bad, 0);
        QVERIFY(r.session.undo());
        QCOMPARE(r.masks(), 0);
        QVERIFY(r.session.redo());
        QCOMPARE(r.masks(), 1);
    }

    // From the centre with Alt, as an ellipse: its outline is the curve, not a box.
    void drawEllipseFromTheCentre()
    {
        Rig r;
        const int before = undoDepth(r.session);
        r.tool.setShape(MaskBoxTool::Shape::Ellipse);
        QVERIFY(r.stroke({0.5, 0.5}, {0.7, 0.8}, false, true));
        QCOMPARE(r.mask().value("shape").toString(), QStringLiteral("ellipse"));
        const maskbox::Box b = r.box();
        QVERIFY(same(b.x, 0.5) && same(b.y, 0.5) && same(b.w, 0.4) && same(b.h, 0.6));
        QCOMPARE(undoDepth(r.session), before + 1);
        const Compared c = compare(r.render(), [](double x, double y) { return inEllipse(x, y, 0.5, 0.5, 0.4, 0.6); });
        QVERIFY(c.inside > 2000 && c.outside > 8000);
        QCOMPARE(c.bad, 0);
        // The corner of its box is outside it: a rectangle there would have lit it.
        QVERIFY(!lit(r.render(), int(0.31 * 192), int(0.21 * 108)));
    }

    // Shift: square on screen, whichever way the pointer went.
    void shiftDrawsASquare()
    {
        Rig r;
        r.tool.setShape(MaskBoxTool::Shape::Rectangle);
        QVERIFY(r.stroke({0.5, 0.3}, {0.2, 0.35}, true, false)); // wide drag to the left, a little down
        const maskbox::Box b = r.box();
        QVERIFY(same(b.w * kAspect, b.h));
        QVERIFY(same(b.right(), 0.5) && same(b.top(), 0.3) && same(b.w, 0.3));
    }

    // A click draws nothing and leaves no undo step; neither does a twitch.
    void clickDrawsNothing()
    {
        Rig r;
        const int before = undoDepth(r.session);
        r.tool.setShape(MaskBoxTool::Shape::Rectangle);
        r.tool.press({0.3, 0.3}, r.metrics);
        r.tool.release();
        r.stroke({0.3, 0.3}, {0.3005, 0.3005});
        QCOMPARE(r.masks(), 0);
        QVERIFY(!r.tool.drew());
        QCOMPARE(undoDepth(r.session), before);
        // And with no clip there is nothing to draw on.
        EditSession empty;
        empty.newProject(1920, 1080, 30);
        MaskBoxTool none(empty);
        none.setShape(MaskBoxTool::Shape::Rectangle);
        QVERIFY(!none.press({0.3, 0.3}, r.metrics));
    }

    // The centre grip carries the mask; one undo step, the picture follows, undo brings it back exactly.
    void moveByTheCentre()
    {
        Rig r;
        drawn(r, MaskBoxTool::Shape::Rectangle, {0.2, 0.3}, {0.6, 0.7});
        const int depth = undoDepth(r.session);
        QVERIFY(r.stroke({0.4, 0.5}, {0.5, 0.4}));
        QCOMPARE(undoDepth(r.session), depth + 1);
        const maskbox::Box b = r.box();
        QVERIFY(same(b.x, 0.5) && same(b.y, 0.4) && same(b.w, 0.4) && same(b.h, 0.4));
        const Compared c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.3, 0.2, 0.7, 0.6); });
        QVERIFY(c.inside > 1500);
        QCOMPARE(c.bad, 0);
        QVERIFY(r.session.undo());
        QVERIFY(same(r.box().x, 0.4) && same(r.box().y, 0.5));
        QVERIFY(r.session.redo());
        QVERIFY(same(r.box().x, 0.5));
        // A press on empty picture grabs nothing and leaves no step.
        const int steps = undoDepth(r.session);
        QVERIFY(!r.tool.press({0.9, 0.9}, r.metrics));
        QCOMPARE(undoDepth(r.session), steps);
    }

    // The eight handles: each gesture is one undo step and the cut follows the edges.
    void resizeWithTheHandles()
    {
        Rig r;
        drawn(r, MaskBoxTool::Shape::Rectangle, {0.2, 0.3}, {0.6, 0.7});
        int depth = undoDepth(r.session);
        // Bottom right corner out.
        QVERIFY(r.stroke({0.6, 0.7}, {0.8, 0.9}));
        QCOMPARE(undoDepth(r.session), ++depth);
        Compared c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.2, 0.3, 0.8, 0.9); });
        QVERIFY(c.inside > 4000);
        QCOMPARE(c.bad, 0);
        // The left side in: only its edge moves.
        QVERIFY(r.stroke({0.2, 0.6}, {0.4, 0.2}));
        QCOMPARE(undoDepth(r.session), ++depth);
        c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.4, 0.3, 0.8, 0.9); });
        QCOMPARE(c.bad, 0);
        // The top handle with Alt: both edges, about the centre (y 0.6): top 0.3 -> 0.4 puts the bottom at 0.8.
        QVERIFY(r.stroke({0.6, 0.3}, {0.6, 0.4}, false, true));
        QCOMPARE(undoDepth(r.session), ++depth);
        c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.4, 0.4, 0.8, 0.8); });
        QCOMPARE(c.bad, 0);
        // Top left corner with Shift keeps the shape (0.4 x 0.4 on this 16:9 frame): the far corner stays at (0.8, 0.8).
        QVERIFY(r.stroke({0.4, 0.4}, {0.2, 0.3}, true, false));
        QCOMPARE(undoDepth(r.session), ++depth);
        const maskbox::Box b = r.box();
        QVERIFY(same(b.right(), 0.8) && same(b.bottom(), 0.8) && same(b.w, b.h) && same(b.w, 0.6));
        c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.2, 0.2, 0.8, 0.8); });
        QCOMPARE(c.bad, 0);
        // Undo walks back through the same boxes.
        QVERIFY(r.session.undo());
        QVERIFY(same(r.box().left(), 0.4) && same(r.box().top(), 0.4));
        // A corner dragged past the far one stops at the least size and the box is never inside out.
        QVERIFY(r.stroke({0.4, 0.4}, {0.95, 0.95}));
        QVERIFY(r.box().w >= maskbox::kMinSize && r.box().h >= maskbox::kMinSize);
        QVERIFY(same(r.box().right(), 0.8) && same(r.box().bottom(), 0.8));
    }

    // A rectangle's round grip sets its corner radius; an ellipse has none.
    void cornerRadius()
    {
        Rig r;
        drawn(r, MaskBoxTool::Shape::Rectangle, {0.2, 0.3}, {0.6, 0.7});
        const int depth = undoDepth(r.session);
        QVERIFY(lit(r.render(), int(0.21 * 192), int(0.31 * 108))); // square corner
        const QPointF grip = maskbox::handlePoint(r.box(), Handle::Radius, kAspect);
        QVERIFY(r.stroke(grip, grip + QPointF(0.1, 0)));
        QCOMPARE(undoDepth(r.session), depth + 1);
        QVERIFY(same(r.box().corner, 0.5));
        QVERIFY(same(r.mask().value("corner").toDouble(), 0.5));
        const QImage img = r.render();
        QVERIFY(!lit(img, int(0.21 * 192), int(0.31 * 108))); // rounded away
        QVERIFY(lit(img, int(0.4 * 192), int(0.5 * 108)));
        QVERIFY(lit(img, int(0.3 * 192), int(0.31 * 108)));   // the straight part of the top edge is still there
        // Box and path agree: radius 0.1 each way, arc centre at (0.3, 0.4). Compare with that shape.
        const auto rounded = [](double x, double y) {
            if (!inRect(x, y, 0.2, 0.3, 0.6, 0.7))
                return false;
            const double cx = x < 0.3 ? 0.3 : x > 0.5 ? 0.5 : x, cy = y < 0.4 ? 0.4 : y > 0.6 ? 0.6 : y;
            const double u = (x - cx) / 0.1, v = (y - cy) / 0.1;
            return u * u + v * v <= 1;
        };
        const Compared c = compare(img, rounded);
        QCOMPARE(c.bad, 0);
        // The grip has moved with the radius, and resizing keeps it.
        QVERIFY(same(maskbox::handlePoint(r.box(), Handle::Radius, kAspect).x(), 0.2 + maskbox::kRadiusInset + 0.1));
        // On an ellipse the same press finds no radius grip.
        Rig e;
        drawn(e, MaskBoxTool::Shape::Ellipse, {0.2, 0.3}, {0.6, 0.7});
        const QPointF none = maskbox::handlePoint(e.box(), Handle::Radius, kAspect);
        const int steps = undoDepth(e.session);
        QVERIFY(!e.tool.press(none, e.metrics));
        QCOMPARE(undoDepth(e.session), steps);
    }

    // The mask's own offset: the box is where it is painted, the grips are there, and a drag edits the stored box.
    void followsTheMaskOffset()
    {
        Rig r;
        drawn(r, MaskBoxTool::Shape::Rectangle, {0.2, 0.3}, {0.6, 0.7});
        QVERIFY(r.session.setVectorMask(r.clip, 0, "offsetX", 0.1));
        QVERIFY(r.session.setVectorMask(r.clip, 0, "offsetY", -0.1));
        // Painted at x 0.3..0.7, y 0.2..0.6.
        Compared c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.3, 0.2, 0.7, 0.6); });
        QCOMPARE(c.bad, 0);
        // The grips are reported where it is painted.
        bool sawCentre = false, sawCorner = false;
        for (const MaskBoxTool::Grip &g : r.tool.grips(kAspect)) {
            if (g.handle == Handle::Move)
                sawCentre = same(g.at.x(), 0.5) && same(g.at.y(), 0.4);
            if (g.handle == Handle::BottomRight)
                sawCorner = same(g.at.x(), 0.7) && same(g.at.y(), 0.6);
        }
        QVERIFY(sawCentre && sawCorner);
        // The stored place is not a handle any more.
        QVERIFY(!r.tool.press({0.6, 0.7}, r.metrics));
        // Resize at the painted corner.
        QVERIFY(r.stroke({0.7, 0.6}, {0.9, 0.8}));
        QVERIFY(same(r.box().right(), 0.8) && same(r.box().bottom(), 0.9)); // stored: 0.1 / -0.1 taken off
        c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.3, 0.2, 0.9, 0.8); });
        QCOMPARE(c.bad, 0);
        // Move by the painted centre.
        QVERIFY(r.stroke({0.6, 0.5}, {0.5, 0.6}));
        c = compare(r.render(), [](double x, double y) { return inRect(x, y, 0.2, 0.3, 0.8, 0.9); });
        QCOMPARE(c.bad, 0);
        QVERIFY(same(r.mask().value("offsetX").toDouble(), 0.1)); // untouched
    }

    // Two masks: the centre grip of the other one picks it and carries it; the first stays where it was.
    void pickingAnotherMask()
    {
        Rig r;
        drawn(r, MaskBoxTool::Shape::Rectangle, {0.1, 0.1}, {0.3, 0.3});
        drawn(r, MaskBoxTool::Shape::Ellipse, {0.6, 0.5}, {0.9, 0.9});
        QCOMPARE(r.masks(), 2);
        QCOMPARE(r.tool.picked(), 1);
        QVERIFY(r.stroke({0.2, 0.2}, {0.2, 0.4}));
        QCOMPARE(r.tool.picked(), 0);
        QVERIFY(same(r.box(0).y, 0.4));
        QVERIFY(same(r.box(1).y, 0.7) && same(r.box(1).x, 0.75)); // the ellipse did not move
        const Compared c = compare(r.render(), [](double x, double y) {
            return inRect(x, y, 0.1, 0.3, 0.3, 0.5) || inEllipse(x, y, 0.75, 0.7, 0.3, 0.4);
        });
        QCOMPARE(c.bad, 0);
        // Masks drawn by hand with the Pen are not rectangles and have no box.
        QVERIFY(r.session.addFreeformMask(r.clip, QJsonObject{{"vertices", QJsonArray{
            QJsonObject{{"x", 0.1}, {"y", 0.1}}, QJsonObject{{"x", 0.2}, {"y", 0.1}}, QJsonObject{{"x", 0.2}, {"y", 0.2}}}},
            {"closed", true}}) >= 0);
        QVERIFY(!r.tool.box(2).has_value());
        r.tool.pick(2);
        QCOMPARE(r.tool.picked(), -1);
    }

    // The clip's own transform (scale, offset, turn): the pointer is taken into the picture's space as the
    // controller does (inverse of viewer::placement), the box is drawn, moved and resized there, and the frame
    // shows the same shape the transform would put it in.
    void followsTheClipTransform()
    {
        Rig r;
        QVERIFY(r.session.setClipProperty(r.clip, ClipProperty::Scale, 0.6));
        QVERIFY(r.session.setClipProperty(r.clip, ClipProperty::X, 0.1));
        QVERIFY(r.session.setClipProperty(r.clip, ClipProperty::Y, -0.05));
        QVERIFY(r.session.setClipProperty(r.clip, ClipProperty::Rotation, 20.0));
        const Clip &clip = r.session.project().clips.first();
        const QSizeF canvas(1920, 1080);
        const QTransform t = viewer::placement(viewer::layerAt(clip, 0.5), canvas);
        const QTransform inv = t.inverted();
        const auto toPicture = [&](QPointF f) {
            const QPointF p = inv.map(QPointF(f.x() * canvas.width(), f.y() * canvas.height()));
            return QPointF(p.x() / canvas.width(), p.y() / canvas.height());
        };
        const auto toFrame = [&](QPointF p) {
            const QPointF f = t.map(QPointF(p.x() * canvas.width(), p.y() * canvas.height()));
            return QPointF(f.x() / canvas.width(), f.y() / canvas.height());
        };
        // Metrics as the controller makes them: a viewer 540 px high, the layer at 0.6.
        r.metrics.grip = 12.0 / (540 * 0.6);
        r.metrics.dragTol = 3.0 / (540 * 0.6);
        const auto drag = [&](QPointF a, QPointF b, bool shift = false, bool alt = false) {
            const bool ok = r.tool.press(toPicture(a), r.metrics);
            for (int i = 1; i <= 6; ++i)
                r.tool.drag(toPicture(a + (b - a) * i / 6.0), r.metrics, shift, alt);
            r.tool.release();
            return ok;
        };
        const auto shown = [&](double l, double tp, double rt, double bt) {
            return [=](double fx, double fy) {
                const QPointF p = toPicture({fx, fy});
                return inRect(p.x(), p.y(), l, tp, rt, bt);
            };
        };
        // Draw on screen from where the picture's (0.35, 0.35) lands to where its (0.65, 0.6) lands (a drag along the
        // turned axes): the box is axis-aligned in the picture, whatever the turn.
        const QPointF s1 = toFrame({0.35, 0.35}), s2 = toFrame({0.65, 0.6});
        r.tool.setShape(MaskBoxTool::Shape::Rectangle);
        QVERIFY(drag(s1, s2));
        r.tool.clearDrew();
        r.tool.setShape(MaskBoxTool::Shape::Off);
        const QPointF a = toPicture(s1), b = toPicture(s2);
        QVERIFY(same(a.x(), 0.35, 1e-6) && same(b.y(), 0.6, 1e-6));
        maskbox::Box got = r.box();
        QVERIFY(same(got.left(), std::min(a.x(), b.x())) && same(got.right(), std::max(a.x(), b.x())));
        QVERIFY(same(got.top(), std::min(a.y(), b.y())) && same(got.bottom(), std::max(a.y(), b.y())));
        Compared c = compare(r.render(), shown(got.left(), got.top(), got.right(), got.bottom()));
        QVERIFY2(c.inside > 300 && c.outside > 5000, // the box 0.3 x 0.25 of the picture, shown at 0.6, minus the skipped edge band
                 qPrintable(QStringLiteral("inside %1 outside %2 bad %3").arg(c.inside).arg(c.outside).arg(c.bad)));
        QCOMPARE(c.bad, 0);
        // The picture's picked box has its grips in the frame where the transform puts them: grab the bottom right
        // one there and pull it, and the picture-space corner follows the pointer exactly.
        QPointF corner;
        for (const MaskBoxTool::Grip &g : r.tool.grips(kAspect))
            if (g.handle == Handle::BottomRight)
                corner = toFrame(g.at);
        const QPointF target = corner + QPointF(0.04, 0.05);
        QVERIFY(drag(corner, target));
        got = r.box();
        const QPointF want = toPicture(target);
        QVERIFY(same(got.right(), want.x(), 1e-6) && same(got.bottom(), want.y(), 1e-6));
        c = compare(r.render(), shown(got.left(), got.top(), got.right(), got.bottom()));
        QCOMPARE(c.bad, 0);
        // And the centre grip carries it.
        const QPointF centre = toFrame({got.x, got.y});
        QVERIFY(drag(centre, centre + QPointF(-0.05, 0.03)));
        const QPointF moved = toPicture(centre + QPointF(-0.05, 0.03));
        QVERIFY(same(r.box().x, moved.x(), 1e-6) && same(r.box().y, moved.y(), 1e-6));
        c = compare(r.render(), shown(r.box().left(), r.box().top(), r.box().right(), r.box().bottom()));
        QCOMPARE(c.bad, 0);
    }
};

QTEST_GUILESS_MAIN(MaskBoxTest)
#include "tst_maskbox.moc"
