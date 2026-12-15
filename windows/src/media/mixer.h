#pragma once

#include "model.h"

#include <memory>

namespace moga {

// Mixes a composition's sound. Not thread-safe: use one instance per thread.
class AudioMixer {
public:
    static constexpr int kSampleRate = 48000;

    AudioMixer();
    ~AudioMixer();
    AudioMixer(const AudioMixer &) = delete;
    AudioMixer &operator=(const AudioMixer &) = delete;

    // Writes `frames` stereo samples starting `startTime` seconds into the composition, in -1...1.
    void mix(const Project &project, const QString &compId, double startTime, int frames, float *interleavedStereo);

private:
    struct Impl;
    std::unique_ptr<Impl> d;
};

} // namespace moga
