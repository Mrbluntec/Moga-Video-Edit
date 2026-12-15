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