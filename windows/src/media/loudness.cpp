#include "loudness.h"

#include <algorithm>
#include <cmath>
#include <limits>
#include <numbers>

namespace moga {
namespace {
// BS.1770 K-weighting at 48 kHz: high shelf, then high pass.
constexpr double kShelfB[3] = {1.53512485958697, -2.69169618940638, 1.19839281085285};
constexpr double kShelfA[3] = {1.0, -1.69065929318241, 0.73248077421585};
constexpr double kHighB[3] = {1.0, -2.0, 1.0};
constexpr double kHighA[3] = {1.0, -1.99004745483398, 0.99007225036621};
constexpr int kStep = LoudnessMeter::kSampleRate / 10;
} // namespace

float TruePeakDetector::push(float left, float right)
{
    constexpr int taps = half * 2;
    static const auto phases = [] {
        std::array<std::array<float, taps>, 3> result{};
        for (int phase = 0; phase < 3; ++phase) {
            std::array<double, taps> coefficients{};
            double sum = 0;
            for (int j = 0; j < taps; ++j) {
                const double x = (phase + 1) * 0.25 - (j - half + 1);
                const double radians = std::numbers::pi * x;
                coefficients[j] = std::sin(radians) / radians * (0.5 + 0.5 * std::cos(radians / (half + 0.5)));
                sum += coefficients[j];
            }
            for (int j = 0; j < taps; ++j)
                result[phase][j] = float(coefficients[j] / sum);
        }
        return result;
    }();
    history[head] = {left, right};
    head = (head + 1) % taps;
    const auto &sample = history[(head + half - 1) % taps];
    float peak = std::max(std::abs(sample[0]), std::abs(sample[1]));
    for (const auto &phase : phases) {
        float l = 0, r = 0;
        for (int j = 0; j < taps; ++j) {
            const auto &frame = history[(head + j) % taps];
            l += phase[j] * frame[0];
            r += phase[j] * frame[1];
        }
        peak = std::max({peak, std::abs(l), std::abs(r)});
    }
    return peak;
}

double LoudnessMeter::truePeak() const
{
    auto detector = m_truePeak;
    double peak = std::max(m_peak, double(m_truePeakMax));
    for (int i = 0; i < TruePeakDetector::half; ++i)
        peak = std::max(peak, double(detector.push(0, 0)));
    return peak;
}

void LoudnessMeter::push(const float *in, int frames)
{
    for (int i = 0; i < frames; ++i) {
        m_truePeakMax = std::max(m_truePeakMax, m_truePeak.push(in[size_t(i) * 2], in[size_t(i) * 2 + 1]));
        for (int c = 0; c < 2; ++c) {
            const double x = in[size_t(i) * 2 + size_t(c)];
            m_peak = std::max(m_peak, std::abs(x));
            const double y = m_high[c].run(m_shelf[c].run(x, kShelfB, kShelfA), kHighB, kHighA);
            m_sum += y * y;
        }
        if (++m_inStep == kStep) {
            m_steps.push_back(m_sum / kStep);
            m_sum = 0;
            m_inStep = 0;
        }
    }
}

PeakLimiter::PeakLimiter(double ceilingDB)
    : m_release(std::exp(-1.0 / (0.08 * LoudnessMeter::kSampleRate))), m_ceiling(float(std::pow(10.0, ceilingDB / 20.0)))
{
    m_held.fill(1);
}

void PeakLimiter::process(float *stereo, int frames)
{
    for (int i = 0; i < frames; ++i, stereo += 2) {
        const float peak = m_detector.push(stereo[0], stereo[1]);
        const float allowed = peak > m_ceiling ? m_ceiling / peak : 1.f;
        // Maintain the minimum allowed gain over the lookahead in a monotonic ring.
        while (m_count > 0 && m_window[(m_first + m_count - 1) % kWindowSize].gain >= allowed)
            --m_count;
        m_window[(m_first + m_count++) % kWindowSize] = {m_frame, allowed};
        if (m_window[m_first].frame < m_frame++ - kLookahead) {
            m_first = (m_first + 1) % kWindowSize;
            --m_count;
        }
        const double low = m_window[m_first].gain;
        m_sum += low - m_held[m_heldHead];
        m_held[m_heldHead] = low;
        m_heldHead = (m_heldHead + 1) % kLookahead;
        const double target = std::min(1.0, m_sum / kLookahead);
        m_gain = target < m_gain ? target : target - (target - m_gain) * m_release;
        const auto delayed = m_delay[m_delayHead];
        m_delay[m_delayHead] = {stereo[0], stereo[1]};
        m_delayHead = (m_delayHead + 1) % kLatency;
        for (int channel = 0; channel < 2; ++channel)
            stereo[channel] = std::clamp(delayed[channel] * float(m_gain), -m_ceiling, m_ceiling);
    }
}

double LoudnessMeter::integrated() const
{
    const double none = -std::numeric_limits<double>::infinity();
    if (m_steps.size() < 4)
        return none;
    const auto lufs = [](double energy) { return -0.691 + 10 * std::log10(energy); };
    std::vector<double> blocks;
    for (size_t i = 0; i + 4 <= m_steps.size(); ++i)
        blocks.push_back((m_steps[i] + m_steps[i + 1] + m_steps[i + 2] + m_steps[i + 3]) / 4);
    double sum = 0;
    size_t n = 0;
    for (double b : blocks)
        if (b > 0 && lufs(b) > -70) {
            sum += b;
            ++n;
        }
    if (n == 0)
        return none;
    const double gate = lufs(sum / double(n)) - 10;
    sum = 0;
    n = 0;
    for (double b : blocks)
        if (b > 0 && lufs(b) > -70 && lufs(b) > gate) {
            sum += b;
            ++n;
        }
    return n ? lufs(sum / double(n)) : none;
}

} // namespace moga
