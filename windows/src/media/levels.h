#pragma once

#include <QString>

namespace moga {

// A stretch of a file's sound as the editor's Even Out Levels reads it (Loudness.swift envelopeDB and
// peakDB): peaks of 50 ms windows, near-silence (peak <= 0.003) ignored in the typical level.
struct SoundLevel {
    bool valid = false;
    double typicalDb = 0; // 10 log10 of the mean square of the window peaks
    double peakDb = 0;    // the loudest sample
};

// `from` and `length` are in seconds of the file; at most 600 s are read.
SoundLevel measureSoundLevel(const QString &path, double from, double length);

} // namespace moga
