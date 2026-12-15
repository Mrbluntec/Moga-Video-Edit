#include "keyframes.h"

#include <QJsonObject>

#include <algorithm>
#include <cmath>
#include <numbers>

namespace moga {

const QStringList &easeNames()
{
    static const QStringList names =
        QStringLiteral("linear easeIn easeOut easeInOut hold back elastic bounce bezier").split(QLatin1Char(' '));
    return names;
}

double keyEase(const QString &ease, double u, double outInf, double inInf)
{
    const double k = std::clamp(u, 0.0, 1.0);
    if (ease == QLatin1String("linear"))
        return k;
    if (ease == QLatin1String("easeIn"))
        return k * k * k;
    if (ease == QLatin1String("easeOut"))
        return 1 - (1 - k) * (1 - k) * (1 - k);
    if (ease == QLatin1String("hold"))
        return 0;
    if (ease == QLatin1String("back")) {
        constexpr double c1 = 1.70158, c3 = c1 + 1;
        return 1 + c3 * std::pow(k - 1, 3) + c1 * std::pow(k - 1, 2);
    }
    if (ease == QLatin1String("elastic")) {
        if (k == 0 || k == 1)
            return k;
        return std::pow(2, -10 * k) * std::sin((k * 10 - 0.75) * (2 * std::numbers::pi / 3)) + 1;
    }
    if (ease == QLatin1String("bounce")) {
        constexpr double n = 7.5625, d = 2.75;
        if (k < 1 / d)
            return n * k * k;
        if (k < 2 / d) {
            const double x = k - 1.5 / d;
            return n * x * x + 0.75;
        }
        if (k < 2.5 / d) {
            const double x = k - 2.25 / d;
            return n * x * x + 0.9375;
        }
        const double x = k - 2.625 / d;
        return n * x * x + 0.984375;
    }
    if (ease == QLatin1String("bezier")) {
        const double x1 = std::clamp(outInf, 1.0, 100.0) / 100, x2 = 1 - std::clamp(inInf, 1.0, 100.0) / 100;
        double lo = 0, hi = 1;
        for (int i = 0; i < 40; ++i) {
            const double m = (lo + hi) / 2;
            if (3 * (1 - m) * (1 - m) * m * x1 + 3 * (1 - m) * m * m * x2 + m * m * m < k)
                lo = m;
            else
                hi = m;
        }
        const double t = (lo + hi) / 2;
        return 3 * (1 - t) * t * t + t * t * t;
    }
    return k * k * (3 - 2 * k); // easeInOut, the default
}

std::optional<double> keysValue(const QJsonArray &keys, double u)
{
    if (keys.isEmpty())
        return std::nullopt;
    const QJsonObject first = keys.first().toObject(), last = keys.last().toObject();
    if (u <= first.value(QLatin1String("t")).toDouble())
        return first.value(QLatin1String("v")).toDouble();
    if (u >= last.value(QLatin1String("t")).toDouble())
        return last.value(QLatin1String("v")).toDouble();
    qsizetype i = 0;
    while (i + 1 < keys.size() && keys.at(i + 1).toObject().value(QLatin1String("t")).toDouble() <= u)
        ++i;
    const QJsonObject a = keys.at(i).toObject(), b = keys.at(i + 1).toObject();
    const double ta = a.value(QLatin1String("t")).toDouble(), tb = b.value(QLatin1String("t")).toDouble();
    const double va = a.value(QLatin1String("v")).toDouble(), vb = b.value(QLatin1String("v")).toDouble();
    if (!(tb - ta > 1e-9))
        return vb;
    return va
        + (vb - va)
        * keyEase(a.value(QLatin1String("ease")).toString(), (u - ta) / (tb - ta),
                  a.value(QLatin1String("outInf")).toDouble(kDefaultInfluence),
                  b.value(QLatin1String("inInf")).toDouble(kDefaultInfluence));
}

} // namespace moga
