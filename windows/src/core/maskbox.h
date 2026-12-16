#pragma once

#include <QPointF>

// The box of a rectangle or ellipse mask in the viewer, without a window: the mask's x / y / width / height
// (VectorMask.swift: centre and size in fractions of the clip's own picture, y from the top) and, for the
// rectangle, its `corner` (0..1 of half the shorter side). The Mac app edits these in the Inspector only; the
// handles here are a Windows addition, so the gestures work them out from the pointer exactly as the QML
// overlay does and the tests can drive them without a window.
//
// Points are in the mask's own space (picture fractions, mask offset already taken off). `aspect` is
// frame width / height, so "the same distance in every direction" can be asked of fractions of both.
namespace moga::maskbox {

constexpr double kMinSize = 0.01; // the same limits as EditSession::setVectorMask
constexpr double kMaxSize = 4.0;
constexpr double kRadiusInset = 0.03; // the corner-radius grip sits this far (of the width) in from the corner

struct Box {
    double x = 0.5, y = 0.5; // centre
    double w = 0.5, h = 0.5;
    double corner = 0; // rectangle only

    double left() const { return x - w / 2; }
    double right() const { return x + w / 2; }
    double top() const { return y - h / 2; }
    double bottom() const { return y + h / 2; }
};

enum class Handle { None, TopLeft, Top, TopRight, Right, BottomRight, Bottom, BottomLeft, Left, Move, Radius };

// Sizes and centre brought inside what a mask may hold.
Box clamped(Box box);

// Where a handle sits. Move is the centre; Radius is inside the top left corner, `corner` of the way along.
QPointF handlePoint(const Box &box, Handle handle, double aspect);
// The corner-radius grip needs room: no grip on a box too small to tell it from the corner ones.
bool hasRadius(const Box &box, double aspect);

struct Allow {
    bool resize = true; // the eight handles
    bool move = true;   // the centre
    bool radius = false; // the corner-radius grip (rectangles)
};
// The handle under `at` (None when there is none): the nearest within `tol`, a fraction of the height.
Handle hit(const Box &box, QPointF at, double aspect, double tol, Allow allow);

// A new shape dragged out from `a` to `b`. `square` makes it square on screen, `fromCenter` makes `a` its centre.
Box fromDrag(QPointF a, QPointF b, double aspect, bool square, bool fromCenter);

// The box after dragging `handle` from `from` to `to`. Moving shifts the whole box; the others move their edges
// (the opposite ones stay put, or mirror with `fromCenter`); `keepRatio` keeps the shape on screen (corners).
// A box never gets smaller than kMinSize: the edge stops there. The corner radius is left alone.
Box dragHandle(const Box &start, Handle handle, QPointF from, QPointF to, double aspect, bool keepRatio,
               bool fromCenter);

// The `corner` (0..1) that puts the radius grip under `to`.
double radiusFromDrag(const Box &start, QPointF to, double aspect);

} // namespace moga::maskbox
