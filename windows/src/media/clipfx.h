#pragma once
#include <QImage>
#include <QJsonObject>
namespace moga::clipfx {
void adjustPixels(QImage &image, const QJsonObject &raw);
inline bool enabled(const QJsonObject &raw,const QString &key) {
    return raw.value(key).toObject().value("on").toBool();
}
}
