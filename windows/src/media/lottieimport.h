#pragma once

// Portions derived from Deathcore Studio (AGPL-3.0): core/interchange/lottie_import.* (the reading of
// Lottie's transforms and keyframes), reworked for Moga's clip model.
//
// A basic Lottie import. Solid layers and rectangle / ellipse / star fills become shape clips (solids with a
// "shape"), null layers become invisible solids, text layers become titles; position, rotation, scale and
// opacity keep their keyframes. What the model cannot hold (Bézier paths, strokes, trims, repeaters,
// masks, mattes, effects, images, parenting, non-uniform scale) is listed in `omitted`, never dropped
// silently.

#include "model.h"

#include <QByteArray>
#include <QList>
#include <QStringList>

namespace moga {

struct LottieImport {
    bool ok = false;
    QString error;
    int width = 0, height = 0;
    double fps = 30;
    double duration = 0;
    // Bottom layer first, each on its own track (trackId is empty: the caller places them). Times start at 0.
    QList<Clip> clips;
    QStringList omitted;
};

LottieImport parseLottie(const QByteArray &json);

} // namespace moga
