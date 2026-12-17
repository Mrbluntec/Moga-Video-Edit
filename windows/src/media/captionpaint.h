#pragma once

#include "model.h"

#include <QImage>

namespace moga::captions {

// Draws the caption heard at `time` over a finished frame, as the Mac burns it in.
void paint(const Project &project, const Composition &comp, double time, QImage &frame);

} // namespace moga::captions
