#pragma once

#include <QColor>
#include <QImage>
#include <QJsonObject>
#include <QSize>
#include <QStringList>

namespace moga::particles {

// The presets the Mac's panel offers (Particles.swift).
QStringList presets();
// The parameter rows of a preset editor, one id each (the inspector may show any subset).
bool isPreset(const QString &name);

// Draws the emitter's particles alive `u` seconds into the clip, on a transparent image of
// `canvas` size. Null when nothing is alive. The spec is the clip's "particles" object; the
// fill is the solid's colour. Stateless: the same inputs draw the same picture, so export
// can jump anywhere like the preview.
QImage image(const QJsonObject &spec, const QColor &birth, double u, const QSize &canvas);

} // namespace moga::particles
