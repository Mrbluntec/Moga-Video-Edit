#pragma once
#include "model.h"
#include <QImage>
namespace moga::fx {
void render(QImage &image,const Clip &clip,double u,double time);
}
