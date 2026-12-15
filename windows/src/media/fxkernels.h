#pragma once
#include <QHash>
#include <QImage>
#include <QString>
namespace moga::fx {
using Values = QHash<QString,double>;
bool light(QImage &image,const QString &kind,const Values &values,double time);
bool warp(QImage &image,const QString &kind,const Values &values,double time);
bool color(QImage &image,const QString &kind,const Values &values,double time);
}
