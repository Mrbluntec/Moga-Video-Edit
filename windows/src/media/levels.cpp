#include "levels.h"

#include "audiosource.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace moga {

SoundLevel measureSoundLevel(const QString &path, double from, double length)
{
    SoundLevel out;
    AudioSource source;
    if (!source.open(path))
        return out;
    constexpr int rate = 48000, window = rate / 20;
    const int64_t first = int64_t(std::max(0.0, from) * rate);
    const int64_t windows = int64_t(std::min(std::max(0.0, length), 600.0) * 20);
    std::vector<float> buffer(size_t(window) * 2);
    double sum = 0, peak = 0;
    int n = 0;
    for (int64_t w = 0; w < windows; ++w) {
        source.read(first + w * window, window, buffer.data());
        float top = 0;
        for (float v : buffer)
            top = std::max(top, std::fabs(v));
        peak = std::max(peak, double(top));
        if (top > 0.003f) {
            sum += double(top) * top;
            ++n;
        }
    }
    if (n == 0 || !(peak > 0))
        return out;
    out.valid = true;
    out.typicalDb = 10 * std::log10(sum / n);
    out.peakDb = 20 * std::log10(peak);
    return out;
}

} // namespace moga
