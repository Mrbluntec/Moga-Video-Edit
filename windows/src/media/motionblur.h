#pragma once

#include <QJsonObject>
#include <QString>

#include <algorithm>
#include <optional>
#include <vector>

// Motion blur like After Effects (MotionBlur.swift): the composition's master switch and shutter,
// plus a per-clip switch (`Clip.motionBlur`). The shutter's samples are averaged over the layer's
// own movement only; the picture inside, fades, colour and effects stay at the frame's time.
namespace moga::mblur {

struct Settings {
    bool enabled = true;
    double shutterAngle = 180;  // degrees of a frame the shutter stays open (0..720)
    double shutterPhase = -90;  // when it opens relative to the frame, degrees (-360..360)
    int samples = 16;           // 2..64
};

// Nullopt when the composition has no settings, the master is off or the shutter does not open.
inline std::optional<Settings> parse(const QJsonObject &blur, bool present)
{
    if (!present)
        return std::nullopt;
    Settings s;
    s.enabled = blur.value(QLatin1String("enabled")).toBool(true);
    s.shutterAngle = std::clamp(blur.value(QLatin1String("shutterAngle")).toDouble(180), 0.0, 720.0);
    s.shutterPhase = std::clamp(blur.value(QLatin1String("shutterPhase")).toDouble(-90), -360.0, 360.0);
    s.samples = std::clamp(blur.value(QLatin1String("samples")).toInt(16), 2, 64);
    if (!s.enabled || s.shutterAngle <= 0)
        return std::nullopt;
    return s;
}

// The centre of each slice of the shutter that is averaged for the frame at `t`.
inline std::vector<double> times(const Settings &s, double t, double fps, int count)
{
    const int n = std::max(1, count);
    const double frame = 1.0 / fps;
    const double open = t + s.shutterPhase / 360 * frame;
    const double length = s.shutterAngle / 360 * frame;
    std::vector<double> out;
    out.reserve(size_t(n));
    for (int i = 0; i < n; ++i)
        out.push_back(open + (i + 0.5) / n * length);
    return out;
}

// Layers that have a picture of their own (sound, cameras and lights do not).
inline bool canBlur(const QString &kind)
{
    return kind == QLatin1String("video") || kind == QLatin1String("image") || kind == QLatin1String("solid")
        || kind == QLatin1String("text") || kind == QLatin1String("model3D");
}

} // namespace moga::mblur
