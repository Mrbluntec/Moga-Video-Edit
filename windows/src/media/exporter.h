#pragma once

#include "model.h"

#include <QStringList>
#include <QVector>

#include <functional>
#include <memory>

namespace moga {

// What a loudness-normalised export did; filled in by exportMovie when ExportOptions::report is set.
struct ExportReport {
    double measuredLUFS = 0; // integrated loudness before the gain; -infinity for silence
    double gainDB = 0;       // gain applied
    double reachedLUFS = 0;  // expected loudness after it
    bool peakLimited = false; // the gain was held back to keep samples under -1 dBFS
};

// A video codec (or still/animation format) the sheet can offer. `formats` are the file extensions
// ("png_sequence" and "exr_sequence" are folders) that can hold it.
struct ExportCodec {
    const char *id;
    const char *label;
    QStringList formats;
    bool alpha;    // can carry a transparent background
    bool opaque;   // can also be written without one
    bool lossless; // no bit rate to choose
};

// The codecs whose encoder really opens on this machine (probed once, with a small frame).
const QVector<ExportCodec> &exportCodecs();
// Those that fit one format, the default one first.
QStringList codecsFor(const QString &format);
// Every format this build can write, audio-only ones included.
QStringList exportFormats();

struct ExportOptions {
    // The extension picks the format: .mov ProRes + PCM, .mkv H.264 + AAC, .webm VP9 + Opus, .gif, .apng,
    // .wav PCM, .m4a AAC, .mp3, .flac, anything else MP4 H.264 + AAC. `codec` picks another video codec
    // (see exportCodecs). With `sequence`, `path` is a folder that receives <name>_00001.png (codec "exr": .exr).
    QString path;
    QString codec;        // "" for the format's default, else an ExportCodec id
    bool sequence = false;
    double loudness = 0;  // integrated target in LUFS (e.g. -14, -16, -23); 0 leaves the levels
    bool captions = false; // also write the titles as <name>.srt beside the file
    bool overwriteCaptions = false; // replace an existing <name>.srt; otherwise the export is refused
    std::shared_ptr<ExportReport> report;
    int width = 0; // 0: the composition's size (rounded down to even)
    int height = 0;
    double fps = 0; // 0: the composition's rate
    bool crop = false; // width x height of another shape: cover it and crop, instead of stretching
    double reframeX = 0.5, reframeY = 0.5; // centre of the kept window, 0...1 across and down
    int videoBitrate = 0; // bits per second, 0: chosen from size and rate (ignored by ProRes)
    bool audio = true;    // false leaves the sound out of a video file
    double start = 0;     // timeline seconds; end <= start means up to the end
    double end = 0;
    bool alpha = false;   // straight alpha, with a codec whose ExportCodec::alpha is set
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
