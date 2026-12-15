#pragma once

#include "model.h"

#include <functional>

namespace moga {

struct ExportOptions {
    // The extension picks the format: .mov ProRes + PCM, .mkv H.264 + AAC, .wav PCM, .m4a AAC,
    // .flac FLAC, anything else MP4 H.264 + AAC.
    QString path;
    int width = 0; // 0: the composition's size (rounded down to even)
    int height = 0;
    double fps = 0; // 0: the composition's rate
    int videoBitrate = 0; // bits per second, 0: chosen from size and rate (ignored by ProRes)
    bool audio = true;    // false leaves the sound out of a video file
    double start = 0;     // timeline seconds; end <= start means up to the end
    double end = 0;
    bool alpha = false;   // MOV only: ProRes 4444, straight alpha
};

struct ExportRange {
    double start;
    double end;
    bool valid() const { return end > start; }
};

// Missing boundaries use the corresponding composition edge.
ExportRange markedRange(const Project &project, double duration);

// Renders [start, end), rebasing audio and video timestamps to zero. Writes a temporary file next to the destination and renames it
// only once complete: a failure or a cancel leaves the destination as it was. `progress` receives
// 0...1 and returns false to cancel.
bool exportMovie(const Project &project, const QString &compId, const ExportOptions &options,
                 const std::function<bool(double)> &progress, QString *error);

} // namespace moga
