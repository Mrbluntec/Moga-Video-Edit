#pragma once

#include "../media/thumbnail.h"

#include <QQuickImageProvider>
#include <QUrl>

// Only decode local files. A transparent fallback keeps the media type badge visible.
class ThumbnailProvider final : public QQuickImageProvider {
public:
    ThumbnailProvider() : QQuickImageProvider(Image, ForceAsynchronousImageLoading) {}

    QImage requestImage(const QString &id, QSize *size, const QSize &requested) override
    {
        QImage result;
        const auto fields = id.split(QLatin1Char('/'));
        if (fields.size() == 3) {
            const QUrl url(QUrl::fromPercentEncoding(QByteArray::fromBase64(fields.at(2).toLatin1().replace('_', '/'))));
            if (url.isLocalFile())
                result = moga::mediaThumbnail(url.toLocalFile(), fields.at(0), fields.at(1).toDouble());
        }
        if (result.isNull()) {
            result = QImage(1, 1, QImage::Format_ARGB32_Premultiplied);
            result.fill(Qt::transparent);
        } else if (requested.isValid()) {
            result = result.scaled(requested, Qt::KeepAspectRatioByExpanding, Qt::SmoothTransformation);
        }
        if (size)
            *size = result.size();
        return result;
    }
};

// Waveform strips for the timeline's audio clips: id is "<from>_<duration>/<encoded url>". The
// strip keeps its own detail (each column covers 1/40 s of the slice); the QML stretches it over
// the clip. Loading is asynchronous and QML caches one strip per clip state.
class WaveformProvider final : public QQuickImageProvider {
public:
    WaveformProvider() : QQuickImageProvider(Image, ForceAsynchronousImageLoading) {}

    QImage requestImage(const QString &id, QSize *size, const QSize &requested) override
    {
        Q_UNUSED(requested);
        QImage result;
        const auto fields = id.split(QLatin1Char('/'));
        if (fields.size() == 2) {
            const auto range = fields.at(0).split(QLatin1Char('_'));
            const QUrl url(QUrl::fromPercentEncoding(
                QByteArray::fromBase64(fields.at(1).toLatin1().replace('_', '/'))));
            bool fromOk = false, durationOk = false;
            const double from = range.value(0).toDouble(&fromOk);
            const double duration = range.value(1).toDouble(&durationOk);
            if (fromOk && durationOk && from >= 0 && duration > 0 && duration <= 6 * 3600
                && url.isLocalFile()) {
                const std::atomic<bool> cancel{false};
                result = moga::mediaWaveform(url.toLocalFile(), from, duration, cancel);
            }
        }
        if (result.isNull()) {
            result = QImage(1, 1, QImage::Format_ARGB32_Premultiplied);
            result.fill(Qt::transparent);
        }
        if (size)
            *size = result.size();
        return result;
    }
};

// Hover scrubbing in the Media panel: id is "<seconds>/<encoded url>". Each worker thread keeps the
// last file it opened, so moving the pointer over one clip seeks instead of reopening.
class SkimProvider final : public QQuickImageProvider {
public:
    SkimProvider() : QQuickImageProvider(Image, ForceAsynchronousImageLoading) {}

    QImage requestImage(const QString &id, QSize *size, const QSize &requested) override
    {
        Q_UNUSED(requested);
        QImage result;
        const auto fields = id.split(QLatin1Char('/'));
        if (fields.size() == 2) {
            const QUrl url(QUrl::fromPercentEncoding(
                QByteArray::fromBase64(fields.at(1).toLatin1().replace('_', '/'))));
            bool ok = false;
            const double seconds = fields.at(0).toDouble(&ok);
            if (ok && seconds >= 0 && url.isLocalFile()) {
                result = moga::mediaFrameAt(url.toLocalFile(), seconds, QSize(320, 180));
            }
        }
        if (result.isNull()) {
            result = QImage(1, 1, QImage::Format_ARGB32_Premultiplied);
            result.fill(Qt::transparent);
        }
        if (size)
            *size = result.size();
        return result;
    }
};
