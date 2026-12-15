#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QString>

// The JSON of a vector mask (VectorMask.swift): Bézier paths in fractions of the frame (y from the
// top); feather and expansion in points of a 1080-high frame. Rendering is in media/vectormask.h.
namespace moga::vmask {

// The path of a mask: the stored one, or the one its shape and measures regenerate.
QJsonObject pathOf(const QJsonObject &mask);

// A new mask object with every key the Mac app writes (shape: rectangle, ellipse, star, polygon).
QJsonObject make(const QString &shape);

// Rebuilds the path from the shape and its measures (a no-op for "freeform").
void regenerate(QJsonObject &mask);

// True when the mask uses something this port does not draw (strokes, paint styles).
bool hasUndrawn(const QJsonObject &mask);

} // namespace moga::vmask
