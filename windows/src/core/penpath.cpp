#include "penpath.h"

#include <QJsonArray>

#include <algorithm>
#include <cmath>

namespace moga::pen {
namespace {

struct V {
    double x = 0, y = 0, inX = 0, inY = 0, outX = 0, outY = 0;
};

QJsonArray list(const QJsonObject &path) { return path.value(QLatin1String("vertices")).toArray(); }

V read(const QJsonArray &a, int i)
{
    const QJsonObject o = a.at(i).toObject();
    const auto n = [&](const char *k) { return o.value(QLatin1String(k)).toDouble(); };
    return {n("x"), n("y"), n("inX"), n("inY"), n("outX"), n("outY")};
}

QJsonObject write(const V &v)
{
    return {{"x", v.x}, {"y", v.y}, {"inX", v.inX}, {"inY", v.inY}, {"outX", v.outX}, {"outY", v.outY}};
}

void put(QJsonObject &path, int index, const V &v)
{
    QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return;
    a.replace(index, write(v));
    path.insert(QLatin1String("vertices"), a);
}

} // namespace

int count(const QJsonObject &path) { return int(list(path).size()); }

bool isClosed(const QJsonObject &path) { return path.value(QLatin1String("closed")).toBool(false); }

int segmentCount(const QJsonObject &path)
{
    const int n = count(path);
    if (n < 2)
        return 0;
    return isClosed(path) ? n : n - 1;
}

QPointF vertexAt(const QJsonObject &path, int index)
{
    const QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return {};
    const V v = read(a, index);
    return {v.x, v.y};
}

QPointF inHandle(const QJsonObject &path, int index)
{
    const QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return {};
    const V v = read(a, index);
    return {v.x + v.inX, v.y + v.inY};
}

QPointF outHandle(const QJsonObject &path, int index)
{
    const QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return {};
    const V v = read(a, index);
    return {v.x + v.outX, v.y + v.outY};
}

bool hasIn(const QJsonObject &path, int index)
{
    const QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return false;
    const V v = read(a, index);
    return std::abs(v.inX) > 1e-4 || std::abs(v.inY) > 1e-4;
}

bool hasOut(const QJsonObject &path, int index)
{
    const QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return false;
    const V v = read(a, index);
    return std::abs(v.outX) > 1e-4 || std::abs(v.outY) > 1e-4;
}

QPointF eval(const QJsonObject &path, int seg, double t)
{
    const QJsonArray a = list(path);
    const int n = int(a.size());
    if (seg < 0 || seg >= n || n < 2)
        return {};
    const V p = read(a, seg), q = read(a, (seg + 1) % n);
    const double u = 1 - t, u2 = u * u, t2 = t * t;
    const double x = u2 * u * p.x + 3 * u2 * t * (p.x + p.outX) + 3 * u * t2 * (q.x + q.inX) + t2 * t * q.x;
    const double y = u2 * u * p.y + 3 * u2 * t * (p.y + p.outY) + 3 * u * t2 * (q.y + q.inY) + t2 * t * q.y;
    return {x, y};
}

std::optional<Hit> closestPoint(const QJsonObject &path, double x, double y, double aspect)
{
    const int segments = segmentCount(path);
    if (segments <= 0)
        return std::nullopt;
    constexpr int steps = 28;
    std::optional<Hit> best;
    for (int seg = 0; seg < segments; ++seg) {
        for (int k = 1; k < steps; ++k) {
            const double t = double(k) / steps;
            const QPointF p = eval(path, seg, t);
            const double dx = (p.x() - x) * aspect, dy = p.y() - y;
            const double d = std::sqrt(dx * dx + dy * dy);
            if (!best || d < best->distance)
                best = Hit{seg, t, d};
        }
    }
    return best;
}

int insertPoint(QJsonObject &path, int seg, double t)
{
    QJsonArray a = list(path);
    const int n = int(a.size());
    if (seg < 0 || seg >= segmentCount(path))
        return 0;
    const int next = (seg + 1) % n;
    V p = read(a, seg), q = read(a, next);
    struct P { double x, y; };
    const P p0{p.x, p.y}, p1{p.x + p.outX, p.y + p.outY}, p2{q.x + q.inX, q.y + q.inY}, p3{q.x, q.y};
    const auto lerp = [t](P u, P v) { return P{u.x + (v.x - u.x) * t, u.y + (v.y - u.y) * t}; };
    const P q0 = lerp(p0, p1), q1 = lerp(p1, p2), q2 = lerp(p2, p3);
    const P r0 = lerp(q0, q1), r1 = lerp(q1, q2);
    const P m = lerp(r0, r1);
    p.outX = q0.x - p.x;
    p.outY = q0.y - p.y;
    q.inX = q2.x - q.x;
    q.inY = q2.y - q.y;
    a.replace(seg, write(p));
    a.replace(next, write(q));
    const V inserted{m.x, m.y, r0.x - m.x, r0.y - m.y, r1.x - m.x, r1.y - m.y};
    a.insert(seg + 1, write(inserted));
    path.insert(QLatin1String("vertices"), a);
    return seg + 1;
}

int append(QJsonObject &path, double x, double y)
{
    QJsonArray a = list(path);
    a.append(write({x, y, 0, 0, 0, 0}));
    path.insert(QLatin1String("vertices"), a);
    if (!path.contains(QLatin1String("closed")))
        path.insert(QLatin1String("closed"), false);
    return int(a.size()) - 1;
}

void setTangents(QJsonObject &path, int index, double dx, double dy)
{
    const QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return;
    V v = read(a, index);
    v.outX = dx;
    v.outY = dy;
    v.inX = -dx;
    v.inY = -dy;
    put(path, index, v);
}

void setHandle(QJsonObject &path, int index, bool isOut, double dx, double dy, bool broken)
{
    const QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return;
    V v = read(a, index);
    double &hx = isOut ? v.outX : v.inX, &hy = isOut ? v.outY : v.inY;
    double &ox = isOut ? v.inX : v.outX, &oy = isOut ? v.inY : v.outY;
    hx = dx;
    hy = dy;
    if (!broken) {
        const double len = std::hypot(dx, dy);
        const double opposite = std::hypot(ox, oy);
        if (len > 1e-6) {
            const double keep = opposite > 1e-6 ? opposite : len;
            ox = -dx / len * keep;
            oy = -dy / len * keep;
        } else {
            ox = oy = 0;
        }
    }
    put(path, index, v);
}

void moveVertex(QJsonObject &path, int index, double x, double y)
{
    const QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return;
    V v = read(a, index);
    v.x = x;
    v.y = y;
    put(path, index, v);
}

void toggleSmooth(QJsonObject &path, int index)
{
    const QJsonArray a = list(path);
    const int n = int(a.size());
    if (index < 0 || index >= n)
        return;
    V v = read(a, index);
    const bool handles = v.inX * v.inX + v.inY * v.inY + v.outX * v.outX + v.outY * v.outY > 1e-6;
    if (handles) {
        v.inX = v.inY = v.outX = v.outY = 0;
    } else if (n >= 3) {
        const V prev = read(a, (index - 1 + n) % n), next = read(a, (index + 1) % n);
        const double tx = (next.x - prev.x) * 0.2, ty = (next.y - prev.y) * 0.2;
        v.inX = -tx;
        v.inY = -ty;
        v.outX = tx;
        v.outY = ty;
    }
    put(path, index, v);
}

void removeVertex(QJsonObject &path, int index)
{
    QJsonArray a = list(path);
    if (index < 0 || index >= a.size())
        return;
    a.removeAt(index);
    path.insert(QLatin1String("vertices"), a);
    if (a.size() < 3)
        path.insert(QLatin1String("closed"), false);
}

void setClosed(QJsonObject &path, bool closed) { path.insert(QLatin1String("closed"), closed); }

std::optional<QRectF> bounds(const QJsonObject &path)
{
    const QJsonArray a = list(path);
    if (a.isEmpty())
        return std::nullopt;
    V f = read(a, 0);
    double x0 = f.x, y0 = f.y, x1 = f.x, y1 = f.y;
    for (int i = 1; i < a.size(); ++i) {
        const V v = read(a, i);
        x0 = std::min(x0, v.x);
        y0 = std::min(y0, v.y);
        x1 = std::max(x1, v.x);
        y1 = std::max(y1, v.y);
    }
    return QRectF(QPointF(x0, y0), QPointF(x1, y1));
}

} // namespace moga::pen
