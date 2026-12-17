#pragma once

// AI Color Match (Mac Engine/ColorMatch.swift): finds the Color settings that make one frame look like another.
// Computed on this machine against the renderer's own colour maths, with no network.

#include <QImage>
#include <QJsonObject>
#include <QList>
#include <QString>

#include <array>

namespace moga::colormatch {

using Rgb = std::array<double, 3>; // Rec.709-encoded 0...1
using Samples = QList<Rgb>;

struct Result {
    QJsonObject grade; // the clip's new "grade"; empty when it would change nothing
    double before = 0; // how far the frame was from the reference (0 = same), and how far the grade leaves it
    double after = 0;
    QString error; // empty on success
};

// The frame shrunk to a small grid, transparent pixels left out.
Samples samples(const QImage &image);

// Samples as they show with a clip's look, sliders and wheels.
Samples graded(const Samples &source, const QJsonObject &grade);

// Sliders and wheels only. `base` is the clip's current grade: its look stays.
Result solve(const Samples &source, const Samples &reference, const QJsonObject &base, double strength);

// Tone curves of red, green and blue baked into a .cube look written in `folder`.
Result solveFull(const Samples &source, const Samples &reference, const QJsonObject &base, double strength,
                 const QString &folder);

} // namespace moga::colormatch
