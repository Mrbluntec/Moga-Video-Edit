#pragma once
#include <QJsonArray>
#include <QJsonObject>
#include <QStringList>
#include <algorithm>

namespace moga::fx {
struct Param {
    QString key, label;
    double low, high, initial;
};
struct Definition {
    QString kind, name, category;
    QList<Param> params;
};
const QList<Definition> &catalog();
const Definition *find(const QString &kind);
const Param *parameter(const QJsonObject &instance,const QString &key);
QStringList tracks(const QJsonObject &raw);
double baseValue(const QJsonObject &raw,const QString &track);
}
