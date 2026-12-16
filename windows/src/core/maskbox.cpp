#include "maskbox.h"

#include <algorithm>
#include <array>
#include <cmath>

namespace moga::maskbox {
namespace {

bool west(Handle h) { return h == Handle::TopLeft || h == Handle::Left || h == Handle::BottomLeft; }
bool east(Handle h) { return h == Handle::TopRight || h == Handle::Right || h == Handle::BottomRight; }
bool north(Handle h) { return h == Handle::TopLeft || h == Handle::Top || h == Handle::TopRight; }
bool south(Handle h) { return h == Handle::BottomLeft || h == Handle::Bottom || h == Handle::BottomRight; }
bool isCorner(Handle h) { return (west(h) || east(h)) && (north(h) || south(h)); }

double distance(QPointF a, QPointF b, double aspect) { return std::hypot((a.x() - b.x()) * aspect, a.y() - b.y()); }

// One axis of a resize: [lo, hi] with the edge(s) the handle takes moved by `d`.
void moveEdges(double &lo, double &hi, bool takesLo, bool takesHi, double d, bool fromCenter)
{
    const double centre = (lo + hi) / 2;
    if (takesLo) {
        lo += d;
        if (fromCenter)
            hi -= d;
    } else if (takesHi) {
        hi += d;
        if (fromCenter)
            lo -= d;
    }
    if (hi - lo < kMinSize) { // the edge stops at the least size
        if (fromCenter) {
            lo = centre - kMinSize / 2;
            hi = centre + kMinSize / 2;
        } else if (takesLo) {
            lo = hi - kMinSize;
        } else {
            hi = lo + kMinSize;
        }
    }
}

} // namespace

Box clamped(Box b)
{
    b.w = std::clamp(b.w, kMinSize, kMaxSize);
    b.h = std::clamp(b.h, kMinSize, kMaxSize);
    b.x = std::clamp(b.x, -1.0, 2.0);
    b.y = std::clamp(b.y, -1.0, 2.0);
    b.corner = std::clamp(b.corner, 0.0, 1.0);
    return b;
}

bool hasRadius(const Box &b, double aspect)
{
    return b.w >= 4 * kRadiusInset && b.h >= 4 * kRadiusInset * aspect;
}

QPointF handlePoint(const Box &b, Handle h, double aspect)
{
    switch (h) {
    case Handle::TopLeft: return {b.left(), b.top()};
    case Handle::Top: return {b.x, b.top()};
    case Handle::TopRight: return {b.right(), b.top()};
    case Handle::Right: return {b.right(), b.y};
    case Handle::BottomRight: return {b.right(), b.bottom()};
    case Handle::Bottom: return {b.x, b.bottom()};
    case Handle::BottomLeft: return {b.left(), b.bottom()};
    case Handle::Left: return {b.left(), b.y};
    case Handle::Radius:
        return {b.left() + kRadiusInset + b.corner * std::min(b.w, b.h) / 2, b.top() + kRadiusInset * aspect};
    case Handle::Move:
    case Handle::None:
        break;
    }
    return {b.x, b.y};
}

Handle hit(const Box &b, QPointF at, double aspect, double tol, Allow allow)
{
    // Listed in the order they win a tie: the radius grip, then corners, edges, the centre.
    static constexpr std::array<Handle, 8> sides{Handle::TopLeft, Handle::TopRight, Handle::BottomRight,
                                                 Handle::BottomLeft, Handle::Top, Handle::Right,
                                                 Handle::Bottom, Handle::Left};
    Handle best = Handle::None;
    double bestDistance = tol;
    const auto consider = [&](Handle h) {
        const double d = distance(at, handlePoint(b, h, aspect), aspect);
        if (d <= bestDistance && (best == Handle::None || d < bestDistance)) {
            best = h;
            bestDistance = d;
        }
    };
    if (allow.radius && hasRadius(b, aspect))
        consider(Handle::Radius);
    if (allow.resize)
        for (const Handle h : sides)
            consider(h);
    if (allow.move)
        consider(Handle::Move);
    return best;
}

Box fromDrag(QPointF a, QPointF b, double aspect, bool square, bool fromCenter)
{
    double dx = b.x() - a.x(), dy = b.y() - a.y();
    if (square) { // equal on screen: dx * aspect == dy, in the direction dragged
        const double side = std::max(std::abs(dx) * aspect, std::abs(dy));
        dx = (dx < 0 ? -1 : 1) * side / aspect;
        dy = (dy < 0 ? -1 : 1) * side;
    }
    Box box;
    if (fromCenter) {
        box.x = a.x();
        box.y = a.y();
        box.w = 2 * std::abs(dx);
        box.h = 2 * std::abs(dy);
    } else {
        box.x = a.x() + dx / 2;
        box.y = a.y() + dy / 2;
        box.w = std::abs(dx);
        box.h = std::abs(dy);
    }
    return clamped(box);
}

Box dragHandle(const Box &start, Handle h, QPointF from, QPointF to, double aspect, bool keepRatio, bool fromCenter)
{
    const double dx = to.x() - from.x(), dy = to.y() - from.y();
    Box out = start;
    if (h == Handle::Move) {
        out.x += dx;
        out.y += dy;
        return clamped(out);
    }
    if (h == Handle::None || h == Handle::Radius)
        return start;
    double l = start.left(), r = start.right(), t = start.top(), b = start.bottom();
    moveEdges(l, r, west(h), east(h), dx, fromCenter);
    moveEdges(t, b, north(h), south(h), dy, fromCenter);
    if (keepRatio && isCorner(h)) {
        // The same shape on screen as when it was taken: the bigger of the two growths wins.
        const double k = std::max((r - l) / start.w, (b - t) / start.h);
        const double w = start.w * k, hh = start.h * k;
        if (fromCenter) {
            l = start.x - w / 2;
            r = start.x + w / 2;
            t = start.y - hh / 2;
            b = start.y + hh / 2;
        } else {
            if (west(h))
                l = r - w;
            else
                r = l + w;
            if (north(h))
                t = b - hh;
            else
                b = t + hh;
        }
    }
    (void)aspect; // fractions of both axes scale together, so the ratio on screen is the ratio of fractions
    out.x = (l + r) / 2;
    out.y = (t + b) / 2;
    out.w = r - l;
    out.h = b - t;
    return clamped(out);
}

double radiusFromDrag(const Box &start, QPointF to, double aspect)
{
    (void)aspect;
    const double half = std::min(start.w, start.h) / 2;
    if (half <= 0)
        return 0;
    const double r = std::clamp(to.x() - start.left() - kRadiusInset, 0.0, half);
    return r / half;
}

} // namespace moga::maskbox
