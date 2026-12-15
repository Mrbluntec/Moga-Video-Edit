#pragma once
#include <QImage>
#include <QString>

namespace moga::transitions {
// Additional incoming transitions beyond the compositor's native dissolves, wipe and push.
bool supports(const QString &kind);
void apply(QImage &layer, const QString &kind, double progress);
}