#include "thumbnail.h"

#include "audiosource.h"
#include "videosource.h"

#include <QImageReader>
#include <QMutex>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <vector>

namespace moga {

QImage mediaThumbnail(const QString &path, const QString &kind, double duration)
{
    const QSize box(320, 180);
    if (kind == QLatin1String("image")) {
        QImageReader reader(path);
        reader.setAutoTransform(true);
        const QSize size = reader.size();
        if (size.isValid() && (size.width() > box.width() || size.height() > box.height()))
            reader.setScaledSize(size.scaled(box, Qt::KeepAspectRatio));
        return reader.read();
    }
    if (kind != QLatin1String("video"))
        return {};
    VideoSource source;
    if (!source.open(path))
        return {};
    return source.frameAt(std::min(1.0, std::max(0.0, duration) * 0.1), box).copy();
}

QImage mediaFrameAt(const QString &path, double seconds, QSize box)
{
    // One decoder for all callers, never destroyed: a thread_local one was torn down as its thread ended,
    // under the Windows loader lock, where joining the decoder's own threads hangs the program on quit.
    struct Cache {
        QMutex mutex;
        std::unique_ptr<VideoSource> source;
        QString opened;
    };
    static Cache *const cache = new Cache;
    const QMutexLocker lock(&cache->mutex);
    if (!cache->source || cache->opened != path) {
        cache->source = std::make_unique<VideoSource>();
        cache->opened = cache->source->open(path) ? path : QString();
    }
    return cache->opened.isEmpty() ? QImage() : cache->source->frameAt(std::max(0.0, seconds), box).copy();
}

QImage mediaWaveform(const QString &path, double from, double duration, const std::atomic<bool> &cancel)
{
    constexpr int kRate = 48000, kHeight = 40;
    if (!(duration > 0) || duration > 6 * 3600 || !(from >= 0))
        return {};
    AudioSource source;
    if (!source.open(path))
        return {};
    const int width = std::clamp(int(std::lround(duration * 40)), 80, 4000);
    const int64_t begin = int64_t(std::llround(from * kRate));
    const int64_t total = std::llround(duration * kRate);
    std::vector<float> peaks(size_t(width), 0.f);
    std::vector<float> block(size_t(kRate) * 2);
    for (int64_t offset = 0; offset < total; offset += kRate) {
        if (cancel.load())
            return {};
        const int64_t count = std::min<int64_t>(kRate, total - offset);
        source.read(begin + offset, count, block.data());
        for (int64_t i = 0; i < count; ++i) {
            float &peak = peaks[size_t((offset + i) * width / total)];
            peak = std::max({peak, std::abs(block[size_t(i) * 2]), std::abs(block[size_t(i) * 2 + 1])});
        }
    }
    QImage image(width, kHeight, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    // The average sound sits well under its peaks, so the strip is lifted to fill the lane with
    // some headroom (like the Mac's timeline does); quiet audio still shows its shape.
    const float peakMax = *std::max_element(peaks.cbegin(), peaks.cend());
    const float lift = peakMax > 0.02f ? std::min(1.f / peakMax, 4.f) : 1.f;
    const QRgb ink = qPremultiply(qRgba(245, 243, 250, 170));
    for (int x = 0; x < width; ++x) {
        const int half = std::clamp(int(std::lround(peaks[size_t(x)] * lift * (kHeight / 2))), 0, kHeight / 2);
        for (int y = kHeight / 2 - half; y < kHeight / 2 + std::max(1, half); ++y)
            image.setPixel(x, std::min(y, kHeight - 1), ink);
    }
    return image;
}

} // namespace moga
