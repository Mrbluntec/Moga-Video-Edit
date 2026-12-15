// Portions derived from Deathcore Studio (AGPL-3.0): core/audio/audio_fx.h, GranularPitchState.
#pragma once

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <vector>

namespace moga {

// Granular pitch shifter (delay-line "Dattorro" form): one channel per instance. Two read heads
// half a window apart sweep a delay line and are mixed by overlapping Hann windows (they sum to 1),
// so the length of the sound never changes. A rate of 2 raises it an octave, 0.5 lowers it one.
// Used by the mixer to keep the pitch of a clip that plays at another speed (retiming).
class GranularPitch {
public:
    static constexpr double kMinRate = 0.5;
    static constexpr double kMaxRate = 2.0;

    explicit GranularPitch(int sampleRate = 48000)
        : m_grain(std::max<size_t>(64, size_t(sampleRate * 0.03))) // ~30 ms grains
    {
        m_ring.assign(m_grain * 8, 0.f);
    }

    void reset()
    {
        std::fill(m_ring.begin(), m_ring.end(), 0.f);
        m_write = 0;
        m_phase[0] = 0.f;
        m_phase[1] = 0.5f;
    }

    // Pitch ratio for an audio stretch of `semitones`.
    static double rateFor(double semitones) { return std::exp2(semitones / 12.0); }

    // One sample in, one out. `rate` is clamped to kMinRate..kMaxRate.
    float process(float in, double rate)
    {
        rate = std::clamp(rate, kMinRate, kMaxRate);
        const size_t size = m_ring.size();
        m_ring[m_write] = in;
        const size_t now = m_write;
        m_write = (m_write + 1) % size;

        const double delta = rate - 1.0;
        const double sweep = std::fabs(delta) * double(m_grain); // delay travelled in one window
        float out = 0.f;
        for (int j = 0; j < 2; ++j) {
            const float p = m_phase[j];
            const float win = 0.5f - 0.5f * std::cos(2.f * 3.14159265358979f * p);
            const double d = delta >= 0 ? sweep * (1.0 - p) : sweep * p; // delay falls (pitch up) or rises (down)
            double rp = double(now) - d;
            while (rp < 0) rp += double(size);
            const size_t i0 = size_t(rp) % size;
            const size_t i1 = (i0 + 1) % size;
            const float f = float(rp - std::floor(rp));
            out += (m_ring[i0] * (1.f - f) + m_ring[i1] * f) * win;
            m_phase[j] += 1.f / float(m_grain);
            if (m_phase[j] >= 1.f) m_phase[j] -= 1.f;
        }
        return out;
    }

private:
    std::vector<float> m_ring;
    size_t m_grain;
    size_t m_write = 0;
    float m_phase[2] = {0.f, 0.5f};
};

} // namespace moga
