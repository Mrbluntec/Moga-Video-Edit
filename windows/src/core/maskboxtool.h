#pragma once

#include "editsession.h"
#include "maskbox.h"

#include <QJsonObject>
#include <QPointF>
#include <QString>
#include <QVector>

#include <optional>

// Rectangle and ellipse masks drawn and edited with the mouse in the viewer, without the window: the points
// it takes are fractions of the clip's own picture (the space the masks live in, y from the top), so the same
// calls serve the QML overlay and the tests. The gesture maths is in maskbox.h.
//
//   press -> drag... -> release   is ONE undo step (an EditSession gesture)
//
// With a shape chosen (rectangle / ellipse) a press-and-drag draws a new mask of it (a plain click draws
// nothing and leaves no undo step; the mask is made once the pointer has moved a few pixels). Without one, the
// picked mask's eight handles resize it, its centre grip or any other rectangle / ellipse mask's moves it
// (and picks it), and a rectangle's round grip sets its corner radius. A mask's own offsetX / offsetY is taken
// into account: the box is where the renderer paints it.
namespace moga {

class MaskBoxTool {
public:
    explicit MaskBoxTool(EditSession &session) : m_session(session) {}

    struct Metrics {
        double aspect = 16.0 / 9.0; // frame width / height
        double grip = 0.016;        // how near, in fractions of the height, a press is "on" a handle
        double dragTol = 0.004;     // a drag shorter than this draws nothing
    };

    enum class Shape { Off, Rectangle, Ellipse };

    // The clip the tool works on; the picked mask is forgotten when it changes.
    void setClip(const QString &clipId);
    const QString &clip() const { return m_clip; }
    void setShape(Shape shape) { m_shape = shape; }
    Shape shape() const { return m_shape; }
    QString shapeName() const;

    int picked() const { return m_picked; }
    // Picks a mask (-1 or one that is not a rectangle / ellipse: none).
    void pick(int mask);
    int maskCount() const;
    QJsonObject mask(int index) const;
    static bool parametric(const QJsonObject &mask);
    // The mask's box and its own offset; nullopt when it is not a rectangle / ellipse.
    std::optional<maskbox::Box> box(int mask) const;
    QPointF offset(int mask) const;

    // The handles to show, as (mask, handle, position in the picture's fractions with the mask's offset): the
    // picked mask's eight, its round grip, and the centre grip of every rectangle / ellipse mask.
    struct Grip {
        int mask = -1;
        maskbox::Handle handle = maskbox::Handle::None;
        QPointF at;
    };
    QVector<Grip> grips(double aspect) const;

    // Gestures. A press that grabbed nothing (and, with a shape, never starts one) returns false and leaves no
    // gesture open.
    bool press(QPointF at, const Metrics &m);
    void drag(QPointF at, const Metrics &m, bool shift, bool alt);
    void release();
    bool dragging() const { return m_drag != Drag::None; }
    // True once the last gesture made a mask (the shape tool is one-shot: the caller turns it off).
    bool drew() const { return m_drew; }
    void clearDrew() { m_drew = false; }

private:
    enum class Drag { None, Drawing, Handle };
    void openGesture(const QString &name);

    EditSession &m_session;
    QString m_clip;
    Shape m_shape = Shape::Off;
    int m_picked = -1;
    Drag m_drag = Drag::None;
    bool m_gesture = false; // a session gesture is open
    bool m_drew = false;
    int m_mask = -1;                // the mask in hand
    maskbox::Handle m_handle = maskbox::Handle::None;
    maskbox::Box m_start;           // its box when taken
    QPointF m_press;                // where the pointer went down (mask space)
};

} // namespace moga
