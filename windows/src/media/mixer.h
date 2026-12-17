#pragma once

#include "model.h"

#include <QHash>

#include <array>
#include <memory>

namespace moga {

// Linear left/right peaks of a mixed block, by audio track id; the empty id is the output (before
// clipping, so above 1 means it clips).
using AudioLevels = QHash<QString, std::array<float, 2>>;

// Mixes a composition's sound. Not thread-safe: use one instance per thread.
class AudioMixer {
public:
    static constexpr int kSampleRate = 48000;

    AudioMixer();
    ~AudioMixer();
    AudioMixer(const AudioMixer &) = delete;
    AudioMixer &operator=(const AudioMixer &) = delete;

    // Writes `frames` stereo samples starting `startTime` seconds into the composition, in -1...1.
    void mix(const Project &project, const QString &compId, double startTime, int frames, float *interleavedStereo,
             AudioLevels *levels = nullptr);

private:
    struct Impl;
    std::unique_ptr<Impl> d;
};

} // namespace moga
