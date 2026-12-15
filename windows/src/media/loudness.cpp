#include "loudness.h"

#include <algorithm>
#include <cmath>
#include <limits>

namespace moga {
namespace {
// BS.1770 K-weighting at 48 kHz: high shelf, then high pass.
constexpr double kShelfB[3] = {1.53512485958697, -2.69169618940638, 1.19839281085285};
constexpr double kShelfA[3] = {1.0, -1.69065929318241, 0.73248077421585};
constexpr double kHighB[3] = {1.0, -2.0, 1.0};
constexpr double kHighA[3] = {1.0, -1.99004745483398, 0.99007225036621};
constexpr int kStep = LoudnessMeter::kSampleRate / 10;
} // namespace

void LoudnessMeter::push(const float *in, int frames)
{
    for (int i = 0; i < frames; ++i) {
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
