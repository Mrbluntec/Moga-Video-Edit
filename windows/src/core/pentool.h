#pragma once

#include "editsession.h"

#include <QJsonObject>
#include <QPointF>
#include <QString>

// The Pen tool of the viewer (VectorMaskHandles / handlePenDrag in UI/PreviewView.swift), without the
// window: the points it takes are fractions of the clip's own picture (the space the masks live in, y
// from the top), so the same calls serve the QML overlay and the tests.
//
//   press -> drag... -> release   is ONE undo step (an EditSession gesture)
//
// With the Pen on, a press on a point or handle of a mask picks it; on a mask's outline it adds a point
// there; on the open mask it adds a point at the end (dragging pulls the curve out of it); anywhere else it
// starts a new freeform mask (a new Shape Layer when no clip is picked). A press on the first point of an
// open path of three or more points closes it. With the Pen off, only points and handles react.
namespace moga {

class PenTool {
public:
    explicit PenTool(EditSession &session) : m_session(session) {}

    // How far, in fractions of the picture's HEIGHT, a press still counts as "on" something.
    struct Metrics {
        double aspect = 16.0 / 9.0; // width / height of the picture, so distances are the same both ways
        double vertexTol = 0.012;   // points and handles
        double edgeTol = 0.025;     // the outline (Mac: 0.025)
        double dragTol = 0.004;     // a drag shorter than this stays a click (no tangents)
    };

    // The clip the tool works on (empty: a press makes a new Shape Layer) and its active mask.
    void setClip(const QString &clipId);
    const QString &clip() const { return m_clip; }
    int mask() const { return m_mask; }
    int selected() const { return m_vertex; }
    void setMask(int index) { m_mask = index; m_vertex = -1; }
    void select(int mask, int vertex) { m_mask = mask; m_vertex = vertex; }
    // The path of a mask of the clip ({} when there is none).
    QJsonObject path(int mask) const;
    int maskCount() const;
    // The mask's own offsetX / offsetY: its points are painted that far from where they are stored, so a
    // press is compared with them after taking it off.
    QPointF offset(int mask) const;

    enum class Target { None, Vertex, InHandle, OutHandle };
    struct Pick {
        Target target = Target::None;
        int mask = -1;
        int vertex = -1;
    };
    Pick pick(QPointF at, const Metrics &m, bool penOn) const;

    // Gestures. `time` is where a Shape Layer made by a press starts. A press that changed nothing and
    // picked nothing returns false and leaves no gesture open.
    bool press(QPointF at, const Metrics &m, bool penOn, double time);
    void drag(QPointF at, const Metrics &m, bool broken);
    void release();
    bool dragging() const { return m_drag != Drag::None; }

    // One-shot edits (each its own undo step): the buttons and keys of the Pen's bar.
    bool closePath(int mask);
    bool toggleClosed(int mask);
    bool toggleSmooth(int mask, int vertex);
    bool deleteVertex(int mask, int vertex);
    // Next press starts a new mask ("New Path").
    void newPath() { m_mask = -1; m_vertex = -1; }
    // A stroke on or off, and the fill: the toggles of the Pen's bar.
    bool toggleStroke(int mask);
    bool toggleFill(int mask);

private:
    enum class Drag { None, Tangents, Vertex, InHandle, OutHandle };
    bool store(int mask, const QJsonObject &path);
    bool open(int mask) const;

    EditSession &m_session;
    QString m_clip;
    int m_mask = -1;
    int m_vertex = -1;
    Drag m_drag = Drag::None;
    QPointF m_press;       // where the pointer went down
    QPointF m_vertexStart; // the vertex then
    int m_dragVertex = -1;
    int m_dragMask = -1;
};

} // namespace moga
