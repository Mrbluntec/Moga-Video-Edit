#pragma once

#include "layer3d.h"
#include "model.h"

#include <QImage>
#include <QPointF>
#include <QSize>
#include <QStringList>

#include <memory>
#include <optional>

namespace moga {

// The X/Y/Z arrows of a layer or light in the viewer: points as fractions of the frame, seen through the
// camera the picture is drawn with. `position` is a light's own position (pixels).
struct AxisGizmo {
    QPointF origin, x, y, z;
    bool threeD = false;
    double position[3] = {0, 0, 0};
};

// Composes one frame of a composition. Not thread-safe: use one instance per thread. Titles need a
// QGuiApplication (for fonts); without one they are left out.
class FrameRenderer {
public:
    FrameRenderer();
    ~FrameRenderer();
    FrameRenderer(const FrameRenderer &) = delete;
    FrameRenderer &operator=(const FrameRenderer &) = delete;

    // A picture (opaque by default) of exactly `size`; the composition is letterboxed when the shapes differ.
    // Null when `size` is empty or `compId` names no composition. `inspect` is the viewer's 3D
    // inspection camera (null or Active: the composition's own camera).
    QImage render(const Project &project, const QString &compId, double time, QSize size, bool transparent = false,
                  const l3d::InspectState *inspect = nullptr);
    void clearCache();
    // Empty for sound, cameras, or an origin behind the camera.
    static std::optional<AxisGizmo> gizmo(const Composition &comp, const QString &clipId, double time,
                                          const l3d::InspectState *inspect = nullptr);

private:
    struct Impl;
    std::unique_ptr<Impl> d;
};

// A clip's static look, sliders and wheels applied to a picture, exactly as the renderer grades a layer.
void applyColor(QImage &image, const QJsonObject &grade);

// What the project uses that this port does not reproduce, one line each, without repeats.
QStringList unsupportedFeatures(const Project &project);

} // namespace moga
