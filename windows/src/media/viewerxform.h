#pragma once

#include "model.h"

#include <QPointF>
#include <QSizeF>
#include <QTransform>

// How a layer sits in the frame, for the handles of the viewer (ViewerLayerControls.qml). It is the same
// placement the CPU renderer paints with: the layer's picture is moved to the centre of the frame, turned
// and scaled about its pivot (the centre of the frame moved by x/y and the anchor), clockwise for a
// positive rotation, y down. The gestures work out the new Scale / Rotation from the pointer, exactly as
// the QML handles do, so the tests can run them without a window.
namespace moga::viewer {

struct Layer {
    double x = 0, y = 0;             // fractions of the frame, positive y is down
    double anchorX = 0, anchorY = 0; // same
    double scale = 1;
    double rotation = 0; // degrees, clockwise
};

// The framing the renderer uses for the clip `u` seconds in (offsets clamped when zoomed in, keys applied).
Layer layerAt(const Clip &clip, double u);

// A point of the layer's own picture (canvas pixels) to where it lands in the frame (canvas pixels).
QTransform placement(const Layer &layer, QSizeF canvas);

// The point that stays put when the layer is scaled or turned, in canvas pixels.
QPointF pivot(const Layer &layer, QSizeF canvas);

// Where the middle of the layer's picture lands, in canvas pixels (the centre of its box).
QPointF center(const Layer &layer, QSizeF canvas);

// Dragging a corner handle: the scale that keeps the grabbed point under the pointer, from the ratio of
// their distances to the pivot. Both points are in canvas pixels. Clamped to 0.05..10, to 0.001.
double scaleByDrag(const Layer &start, QSizeF canvas, QPointF grab, QPointF pointer);

// Dragging the round handle: the rotation (degrees, clockwise) that keeps the grabbed point in line with
// the pointer about the pivot. `snap` (Shift) rounds to 15 degrees; the result is to 0.1.
double rotateByDrag(const Layer &start, QSizeF canvas, QPointF grab, QPointF pointer, bool snap);

} // namespace moga::viewer
