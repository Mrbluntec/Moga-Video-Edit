#pragma once

// Small pictures of media files for the library and the timeline. Both calls decode, so they belong
// on a worker thread; `cancel` (checked while reading) abandons the work and returns a null image.

#include <QImage>
#include <QString>

#include <atomic>

namespace moga {

// A frame near the start of a video (or the still itself), at most 320x180.
QImage mediaThumbnail(const QString &path, const QString &kind, double duration);

// The peaks of the whole sound as a transparent picture, one column per 1/40 s (200..4000 wide).
QImage mediaWaveform(const QString &path, double duration, const std::atomic<bool> &cancel);

} // namespace moga
