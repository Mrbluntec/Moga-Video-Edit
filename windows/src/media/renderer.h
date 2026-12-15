#pragma once

#include "model.h"

#include <QImage>
#include <QSize>
#include <QStringList>

#include <memory>

namespace moga {

// Composes one frame of a composition. Not thread-safe: use one instance per thread. Titles need a
// QGuiApplication (for fonts); without one they are left out.
class FrameRenderer {
public:
    FrameRenderer();
    ~FrameRenderer();
    FrameRenderer(const FrameRenderer &) = delete;
    FrameRenderer &operator=(const FrameRenderer &) = delete;

    // A picture (opaque by default) of exactly `size`; the composition is letterboxed when the shapes differ.
    // Null when `size` is empty or `compId` names no composition.
    QImage render(const Project &project, const QString &compId, double time, QSize size, bool transparent = false);
    void clearCache();

private:
    struct Impl;
    std::unique_ptr<Impl> d;
};

// What the project uses that this port does not reproduce, one line each, without repeats.
QStringList unsupportedFeatures(const Project &project);

} // namespace moga
