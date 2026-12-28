#pragma once

// Small pictures of media files for the library and the timeline. Both calls decode, so they belong
// on a worker thread; `cancel` (checked while reading) abandons the work and returns a null image.

#include <QColor>
#include <QImage>
#include <QList>
#include <QSize>
#include <QString>

#include <atomic>

namespace moga {

// A frame near the start of a video (or the still itself), at most 320x180.
QImage mediaThumbnail(const QString &path, const QString &kind, double duration);

// A frame of a video at `seconds`, at most `box` big (hover scrubbing, filmstrips). The last file opened
// is kept, so moving across one clip seeks instead of reopening it.
QImage mediaFrameAt(const QString &path, double seconds, QSize box);

// Levels' histogram (Mac LevelsHistogram): 64 bins of brightness, Rec. 709 weights, from a small copy of the
// picture; empty for no picture. histogramImage draws them (square-rooted, so quiet tones show beside a tall
// peak) as a filled curve of `ink` on transparent.
QList<double> lumaHistogram(const QImage &image);
QImage histogramImage(const QList<double> &bins, QSize size, const QColor &ink);

// The peaks of a slice of the sound (from `from` seconds, `duration` long) as a transparent
// picture, one column per 1/40 s of the slice (80..4000 wide, 40 tall).
QImage mediaWaveform(const QString &path, double from, double duration, const std::atomic<bool> &cancel);

} // namespace moga
