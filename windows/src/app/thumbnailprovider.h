#pragma once

#include "../media/fxstack.h"
#include "../media/looks.h"
#include "../media/thumbnail.h"

#include <QJsonArray>
#include <QPainter>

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

// Hover scrubbing in the Media panel and the timeline's filmstrips: id is "<seconds>/<encoded url>".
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

// Levels' histogram of the clip's own picture: id is "<seconds>/<encoded url>/<ink rrggbb>", with a negative
// time for a photo.
class HistogramProvider final : public QQuickImageProvider {
public:
    HistogramProvider() : QQuickImageProvider(Image, ForceAsynchronousImageLoading) {}

    QImage requestImage(const QString &id, QSize *size, const QSize &requested) override
    {
        Q_UNUSED(requested);
        QImage frame;
        const auto fields = id.split(QLatin1Char('/'));
        if (fields.size() == 3) {
            const QUrl url(QUrl::fromPercentEncoding(
                QByteArray::fromBase64(fields.at(1).toLatin1().replace('_', '/'))));
            bool ok = false;
            const double seconds = fields.at(0).toDouble(&ok);
            if (ok && url.isLocalFile())
                frame = seconds < 0 ? moga::mediaThumbnail(url.toLocalFile(), QStringLiteral("image"), 0)
                                    : moga::mediaFrameAt(url.toLocalFile(), seconds, QSize(320, 180));
        }
        const QImage result = moga::histogramImage(moga::lumaHistogram(frame), QSize(512, 128),
                                                   QColor(QLatin1Char('#') + fields.last()));
        if (size)
            *size = result.size();
        return result;
    }
};

// Effect and look thumbnails of the Effects panel: the real effect on a small sample picture.
// id is "fx/<kind>" or "look/<encoded name>".
class EffectThumbProvider final : public QQuickImageProvider {
public:
    EffectThumbProvider() : QQuickImageProvider(Image, ForceAsynchronousImageLoading) {}

    static QImage sample()
    {
        QImage image(96, 60, QImage::Format_ARGB32_Premultiplied);
        QPainter p(&image);
        QLinearGradient sky(0, 0, 96, 60);
        sky.setColorAt(0, QColor(40, 70, 160));
        sky.setColorAt(1, QColor(230, 140, 80));
        p.fillRect(image.rect(), sky);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(Qt::NoPen);
        p.setBrush(QColor(250, 235, 180));
        p.drawEllipse(QPointF(68, 18), 10, 10);
        p.setBrush(QColor(30, 110, 70));
        p.drawPolygon(QPolygonF{{0, 60}, {30, 24}, {58, 60}});
        p.setBrush(Qt::white);
        p.drawRect(QRectF(60, 36, 22, 14));
        return image;
    }
    static QImage render(const QString &id)
    {
        const QString type = id.section(QLatin1Char('/'), 0, 0);
        const QString name = QUrl::fromPercentEncoding(id.section(QLatin1Char('/'), 1).toUtf8());
        QImage image = sample();
        if (type == QLatin1String("look")) {
            moga::looks::apply(image, {{QStringLiteral("look"), name}});
        } else {
            moga::Clip clip;
            clip.raw.insert(QStringLiteral("fx"), QJsonArray{QJsonObject{
                {QStringLiteral("id"), QStringLiteral("THUMB")}, {QStringLiteral("kind"), name}}});
            moga::fx::render(image, clip, 0.5, 1.3);
        }
        return image;
    }
    QImage requestImage(const QString &id, QSize *size, const QSize &) override
    {
        const QImage result = render(id);
        if (size)
            *size = result.size();
        return result;
    }
};
