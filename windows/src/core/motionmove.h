#pragma once

// The animated Zoom and X/Y moves of a clip's transform (Mac ZoomMove.swift), as the JSON the project keeps:
// {"mode": "in" | "inOut" | "out", "from"?, "p1", "p2", "p3", "p4", "smooth"}. Times are seconds from the clip's
// start: the move in runs p1...p2, the move out p3...p4. The renderer reads them in timeline.cpp (framing).

#include <QJsonObject>
#include <QString>

#include <algorithm>
#include <cmath>

namespace moga::moves {

inline bool isKind(const QString &which)
{
    return which == QLatin1String("zoom") || which == QLatin1String("xMove") || which == QLatin1String("yMove");
}

inline bool isMode(const QString &mode)
{
    return mode == QLatin1String("in") || mode == QLatin1String("inOut") || mode == QLatin1String("out");
}

// Kept within a clip `length` long and in order.
inline QJsonObject fit(QJsonObject move, double length)
{
    double previous = 0;
    for (const char *key : {"p1", "p2", "p3", "p4"}) {
        const double p = move.value(QLatin1String(key)).toDouble();
        previous = std::max(previous, std::clamp(std::isfinite(p) ? p : 0.0, 0.0, std::max(0.0, length)));
        move.insert(QLatin1String(key), previous);
    }
    return move;
}

// A new move for a clip `length` long: a quarter of the clip, between half a second and two, never more than
// half a short clip.
inline QJsonObject starter(const QString &mode, double length)
{
    const double m = std::min({std::max(length * 0.25, 0.5), 2.0, length / 2});
    const bool in = mode != QLatin1String("out"), out = mode != QLatin1String("in");
    return {{"mode", mode}, {"p1", 0.0}, {"p2", in ? m : 0.0}, {"p3", out ? length - m : length}, {"p4", length},
            {"smooth", true}};
}

// The same move on a clip of another length: its points at the same fractions of the clip.
inline QJsonObject scaled(QJsonObject move, double length, double other)
{
    if (!(length > 0) || std::abs(length - other) <= 1e-9)
        return move;
    for (const char *key : {"p1", "p2", "p3", "p4"})
        move.insert(QLatin1String(key), move.value(QLatin1String(key)).toDouble() * other / length);
    return fit(move, other);
}

// Where the move is all the way at its target, for showing the framing being set.
inline double targetTime(const QJsonObject &move, double length)
{
    const double last = std::max(0.0, length - 1e-3);
    if (move.value("mode").toString() == QLatin1String("out"))
        return std::min(std::max(0.0, move.value("p3").toDouble() - 1e-3), last);
    return std::clamp(move.value("p2").toDouble(), 0.0, last);
}

inline double scaleOf(const QJsonObject &transform) { return transform.value("scale").toDouble(1); }

inline bool fills(double scale) { return scale > 1.001; } // bigger than the frame: never past its edges

// The most X or Y may move at this scale.
inline double axisReach(double scale) { return fills(scale) ? std::max(0.0, (scale - 1) / 2) : (1 + scale) / 2; }

inline double clampedAxis(double scale, double v)
{
    const double m = (scale - 1) / 2;
    return fills(scale) ? std::clamp(v, -m, m) : v;
}

// Keeps the target and starting offsets inside the picture after its scale changed.
inline void clampOffsets(QJsonObject &transform)
{
    const double scale = scaleOf(transform);
    if (!fills(scale))
        return;
    for (const char *axis : {"x", "y"})
        transform.insert(QLatin1String(axis), clampedAxis(scale, transform.value(QLatin1String(axis)).toDouble()));
    for (const char *name : {"xMove", "yMove"}) {
        QJsonObject move = transform.value(QLatin1String(name)).toObject();
        if (move.isEmpty())
            continue;
        move.insert("from", clampedAxis(scale, move.value("from").toDouble()));
        transform.insert(QLatin1String(name), move);
    }
}

} // namespace moga::moves
