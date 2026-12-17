// Portions derived from Deathcore Studio (AGPL-3.0).
#pragma once

// Point and planar tracking of a clip: measures how the picture moves and stores it in the clip's
// "track" object (the Mac app's TrackData). Pure measuring works on gray frames; the clip-level calls
// decode the footage with moga_media and write the result in ONE undo step of the EditSession.

#include "editsession.h"
#include "tracking/image_pyramid.h"

#include <QJsonObject>
#include <QString>

#include <functional>
#include <optional>
#include <vector>

namespace moga::tracking {

// Gray frame number `index` of the stretch being measured (any size, same size every time).
using FrameSource = std::function<GrayImage(int index)>;

struct Region {
    double x = 0.5;     // centre across the picture, 0..1
    double y = 0.5;     // centre down the picture, 0..1
    double size = 0.12; // box side as a fraction of the picture's height
};

struct Measurement {
    struct Sample {
        double t = 0, dx = 0, dy = 0, rot = 0, scl = 1; // t: seconds from the clip start; dx, dy: frame fractions
    };
    std::vector<Sample> samples;
    std::optional<double> lostAt; // seconds from the clip start
    bool ok() const { return samples.size() >= 2; }
    QJsonObject toJson(const Region &region, double anchor, bool planar) const;
};

// Follows the box of `region` from frame `anchor` to every other frame (forwards, then backwards).
// times[i] is the clip time of frame i.
Measurement measurePoint(const std::vector<double> &times, int anchor, const Region &region, const FrameSource &frames);
// Follows a grid of features from frame 0 and fits a homography each frame: offset, rotation and scale.
Measurement measurePlanar(const std::vector<double> &times, const FrameSource &frames);

// Measures a clip of a project copy without touching any session (safe on a worker thread): the point
// of the clip's own target, or the camera motion when `planar`. Returns the fields to store in the clip's
// "track" object; empty with `*error` set means it failed.
QJsonObject measureClip(const Project &project, const QString &clipId, bool planar, QString *note, QString *error,
                        const std::function<bool(int processed, int total)> &progress = {});

// Clip level. `from`/`to` are seconds from the clip start (to < 0 is the end). They decode the clip's
// footage, store the measurement and, when `region` is given, the new target, as one undo step.
// An empty note and `*error` set means it failed.
QString trackPoint(EditSession &session, const QString &clipId, const std::optional<Region> &region,
                   double from, double to, QString *error);
QString trackPlanar(EditSession &session, const QString &clipId, double from, double to, QString *error);

} // namespace moga::tracking
