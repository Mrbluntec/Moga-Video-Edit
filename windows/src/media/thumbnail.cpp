#include "thumbnail.h"

#include "audiosource.h"
#include "videosource.h"

#include <QImageReader>
#include <QMutex>
#include <QPainter>
#include <QPainterPath>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <vector>

namespace moga {

QList<double> lumaHistogram(const QImage &image)
{
    if (image.isNull())
        return {};
    const int w = 96, h = std::max(1, int(double(w) * image.height() / std::max(1, image.width())));
    const QImage small = image.scaled(w, h, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                             .convertToFormat(QImage::Format_RGB32);
    QList<double> bins(64, 0.0);
    for (int y = 0; y < small.height(); ++y) {
        const QRgb *row = reinterpret_cast<const QRgb *>(small.constScanLine(y));
        for (int x = 0; x < small.width(); ++x)
            bins[std::min(63, int((0.2126 * qRed(row[x]) + 0.7152 * qGreen(row[x]) + 0.0722 * qBlue(row[x])) / 4))] += 1;
    }
    return bins;
}

QImage histogramImage(const QList<double> &bins, QSize size, const QColor &ink)
{
    QImage out(size, QImage::Format_ARGB32_Premultiplied);
    out.fill(Qt::transparent);
    const double top = bins.isEmpty() ? 0 : *std::max_element(bins.cbegin(), bins.cend());
    if (!(top > 0) || bins.size() < 2)
        return out;
    const double w = size.width(), h = size.height();
    QPainterPath path(QPointF(0, h));
    for (qsizetype i = 0; i < bins.size(); ++i)
        path.lineTo(w * double(i) / double(bins.size() - 1), h - h * 0.92 * std::sqrt(bins[i] / top));
    path.lineTo(w, h);
    path.closeSubpath();
    QPainter p(&out);
    p.setRenderHint(QPainter::Antialiasing);
    p.fillPath(path, ink);
    return out;
}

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
