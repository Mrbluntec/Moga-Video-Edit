#pragma once

#include "vectormodel.h"

#include <QImage>
#include <QJsonArray>
#include <QJsonObject>

// Vector masks (VectorMask.swift + VectorMaskRenderer.swift): Bézier paths over the clip's own
// picture, combined with the After Effects modes, with feather, expansion, opacity and invert.
// Paths are fractions of the frame (y from the top); feather and expansion are points of a
// 1080-high frame. Strokes (strokeWidth, trim, dash, taper, wave) are not drawn.
namespace moga::vmask {

// Coverage of all masks, one byte per pixel (255 inside), `size` pixels.
QByteArray coverage(const QJsonArray &masks, QSize size);

// Multiplies a premultiplied layer by the coverage of the masks.
void apply(QImage &layer, const QJsonArray &masks);

} // namespace moga::vmask
