#pragma once

// Lottie export (bodymovin 5.7), the counterpart of lottieimport.* and of the Mac app's LottieExporter
// (MogaVideoEdit/Engine/LottieExporter.swift).
//
// Exported: solids (a Lottie solid layer), vector shapes (rectangle, ellipse, star, polygon, triangle, with
// fill and outline), and titles (text layer: string, font, size, colour, centred), each with its position,
// anchor, scale, rotation and opacity as keyframes (sampled from the clip's keyframe tracks, zoom/move
// presets and fades) on the clip's own in/out frames. Everything Lottie cannot express (video, audio, images,
// pre-compositions, particles, cameras, lights, effects, masks, transitions, text outline/shadow/animation,
// 3D, blend modes...) is never dropped silently: it is listed in `warnings`.

#include "model.h"

#include <QByteArray>
#include <QString>
#include <QStringList>

namespace moga {

struct LottieExport {
    bool ok = false;
    QString error;
    QByteArray json;
    QStringList warnings;
    int layers = 0;
};

// `compId` empty = Main Comp.
LottieExport exportLottie(const Project &project, const QString &compId = {},
                          const QString &name = QStringLiteral("Moga Video Edit"));

// Writes the export to `path` (atomically). On failure `error` says why; `warnings` and `layers` are filled
// whenever the export itself worked.
bool exportLottieFile(const Project &project, const QString &compId, const QString &path, QString *error,
                      QStringList *warnings = nullptr, int *layers = nullptr);

} // namespace moga
