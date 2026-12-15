#include "vectormodel.h"

#include <algorithm>
#include <cmath>
#include <numbers>

namespace moga::vmask {
namespace {

double num(const QJsonObject &o, const char *key, double fallback)
{
    return o.value(QLatin1String(key)).toDouble(fallback);
}

QJsonObject vertex(double x, double y, double inX = 0, double inY = 0, double outX = 0, double outY = 0)
{
    return {{"x", x}, {"y", y}, {"inX", inX}, {"inY", inY}, {"outX", outX}, {"outY", outY}};
}

QJsonObject closedPath(const QJsonArray &vertices)
{
    return {{"vertices", vertices}, {"closed", true}};
}

QJsonObject rectanglePath(double cx, double cy, double w, double h, double radius)
{
    const double x0 = cx - w / 2, y0 = cy - h / 2, x1 = cx + w / 2, y1 = cy + h / 2;
    const double r = std::clamp(radius, 0.0, std::min(w, h) / 2);
    if (r <= 0.001)
        return closedPath({vertex(x0, y0), vertex(x1, y0), vertex(x1, y1), vertex(x0, y1)});
    const double k = r * 0.5523;
    return closedPath({vertex(x0 + r, y0, -k, 0, 0, 0), vertex(x1 - r, y0, 0, 0, k, 0),
                       vertex(x1, y0 + r, 0, -k, 0, 0), vertex(x1, y1 - r, 0, 0, 0, k),
                       vertex(x1 - r, y1, k, 0, 0, 0), vertex(x0 + r, y1, 0, 0, -k, 0),
                       vertex(x0, y1 - r, 0, k, 0, 0), vertex(x0, y0 + r, 0, 0, 0, -k)});
}

QJsonObject ellipsePath(double cx, double cy, double w, double h)
{
    const double rx = w / 2, ry = h / 2, kx = rx * 0.5522847498, ky = ry * 0.5522847498;
    return closedPath({vertex(cx, cy - ry, -kx, 0, kx, 0), vertex(cx + rx, cy, 0, -ky, 0, ky),
                       vertex(cx, cy + ry, kx, 0, -kx, 0), vertex(cx - rx, cy, 0, ky, 0, -ky)});
}

QJsonObject starPath(double cx, double cy, double w, double h, int points, double inner)
{
    const int n = std::max(3, points);
    const bool star = inner < 0.999;
    const int total = star ? n * 2 : n;
    QJsonArray vertices;
    for (int i = 0; i < total; ++i) {
        const double a = -std::numbers::pi / 2 + 2 * std::numbers::pi * i / total;
        const double r = star && i % 2 == 1 ? inner : 1.0;
        vertices.append(vertex(cx + std::cos(a) * w / 2 * r, cy + std::sin(a) * h / 2 * r));
    }
    return closedPath(vertices);
}

QJsonObject generated(const QJsonObject &m)
{
    const QString shape = m.value("shape").toString("rectangle");
    const double x = num(m, "x", 0.5), y = num(m, "y", 0.5), w = num(m, "width", 0.5), h = num(m, "height", 0.5);
    if (shape == QLatin1String("ellipse"))
        return ellipsePath(x, y, w, h);
    if (shape == QLatin1String("star"))
        return starPath(x, y, w, h, int(num(m, "points", 5)), num(m, "inner", 0.45));
    if (shape == QLatin1String("polygon"))
        return starPath(x, y, w, h, int(num(m, "points", 5)), 1);
    if (shape == QLatin1String("freeform"))
        return {{"vertices", QJsonArray()}, {"closed", false}};
    return rectanglePath(x, y, w, h, num(m, "corner", 0) * std::min(w, h) / 2);
}

} // namespace

QJsonObject pathOf(const QJsonObject &mask)
{
    const QJsonObject path = mask.value("path").toObject();
    return path.value("vertices").toArray().size() >= 2 ? path : generated(mask);
}

QJsonObject make(const QString &shape)
{
    QJsonObject m{{"shape", shape}, {"x", 0.5}, {"y", 0.5}, {"width", 0.5}, {"height", 0.5},
                  {"corner", 0.0}, {"points", 5}, {"inner", 0.45}, {"mode", "add"}, {"feather", 0.0},
                  {"expansion", 0.0}, {"opacity", 1.0}, {"inverted", false}, {"offsetX", 0.0},
                  {"offsetY", 0.0}, {"followsTrack", false}, {"strokeWidth", 0.0}, {"strokeOpacity", 1.0},
                  {"fillEnabled", true}, {"strokeCap", "round"}, {"strokeJoin", "round"},
                  {"miterLimit", 4.0}, {"dashLength", 0.0}, {"dashGap", 0.0}, {"dashOffset", 0.0},
                  {"trimStart", 0.0}, {"trimEnd", 100.0}, {"trimOffset", 0.0}, {"taperStartLength", 0.0},
                  {"taperEndLength", 0.0}, {"taperStartWidth", 0.0}, {"taperEndWidth", 0.0},
                  {"waveAmount", 0.0}, {"waveLength", 40.0}, {"wavePhase", 0.0}, {"brushHardness", 100.0},
                  {"paintStyle", "reveal"}};
    m.insert("path", generated(m));
    return m;
}

void regenerate(QJsonObject &mask)
{
    if (mask.value("shape").toString() != QLatin1String("freeform"))
        mask.insert("path", generated(mask));
}

bool hasUndrawn(const QJsonObject &mask)
{
    return num(mask, "strokeWidth", 0) > 0 || mask.value("paintStyle").toString("reveal").toLower() != QLatin1String("reveal");
}

} // namespace moga::vmask
