#pragma once

#include <vector>
#include <array>
#include <cstdint>

namespace moga {

// ITU-R BS.1770-4 / EBU R128 integrated loudness of 48 kHz stereo: K-weighting, 400 ms blocks
// with 75% overlap, absolute (-70 LUFS) and relative (-10 LU) gates. Feed interleaved L/R samples
// in -1...1 in any chunking.
class TruePeakDetector {
public:
    static constexpr int half = 8;
    float push(float left, float right);

private:
    std::array<std::array<float, 2>, 2 * half> history{};
    int head = 0;
};

class LoudnessMeter {
public:
    static constexpr int kSampleRate = 48000;
    void push(const float *interleavedStereo, int frames);
    // Integrated loudness in LUFS, -infinity when nothing passes the gates.
    double integrated() const;
    // Highest absolute sample seen (linear).
    double samplePeak() const { return m_peak; }
    // Includes reconstructed intersample peaks and the zero-padded tail (linear).
    double truePeak() const;

private:
    struct Biquad {
        double z1 = 0, z2 = 0;
        double run(double x, const double *b, const double *a)
        {
            const double y = b[0] * x + z1;
            z1 = b[1] * x - a[1] * y + z2;
            z2 = b[2] * x - a[2] * y;
            return y;
        }
    };
    Biquad m_shelf[2], m_high[2];
    double m_sum = 0;      // sum of squares of the current 100 ms step, both channels
    int m_inStep = 0;
    std::vector<double> m_steps; // mean-square (both channels summed) of each 100 ms step
    double m_peak = 0;
    TruePeakDetector m_truePeak;
    float m_truePeakMax = 0;
};

class PeakLimiter {
public:
    static constexpr int kLookahead = 240;
    static constexpr int kLatency = kLookahead + TruePeakDetector::half;

    explicit PeakLimiter(double ceilingDB);
    void process(float *interleavedStereo, int frames);

private:
    struct Limit { int64_t frame = 0; float gain = 1; };
    static constexpr int kWindowSize = kLookahead + 2;
    std::array<Limit, kWindowSize> m_window{};
    std::array<double, kLookahead> m_held{};
    std::array<std::array<float, 2>, kLatency> m_delay{};
    TruePeakDetector m_detector;
    double m_release;
    float m_ceiling;
    double m_sum = kLookahead;
    double m_gain = 1;
    int64_t m_frame = 0;
    int m_first = 0, m_count = 0, m_heldHead = 0, m_delayHead = 0;
};

} // namespace moga
