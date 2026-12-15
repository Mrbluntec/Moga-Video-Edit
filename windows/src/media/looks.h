#pragma once
#include <QImage>
#include <QJsonObject>
#include <QStringList>
namespace moga::looks {
const QStringList &names();
bool available(const QString &name);
void apply(QImage &image,const QJsonObject &grade);
}
