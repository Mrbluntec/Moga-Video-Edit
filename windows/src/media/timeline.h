#pragma once

// Timeline rules shared by the picture and the sound, ported from the behaviour of the Mac app
// (Model/Project.swift, Keyframes.swift, SpeedRamp.swift, ZoomMove.swift).

#include "model.h"

#include <QHash>

#include <optional>

namespace moga::timeline {

inline constexpr int kMaxPrecompDepth = 4;

double dbToLinear(double db);

bool playsSource(const Clip &clip); // video or audio that is not a freeze frame
bool isFreeze(const Clip &clip);
bool isReversed(const Clip &clip);

// Footage time shown at timeline time `t`, speed ramp included.
double sourceTime(const Clip &clip, double t);
// Timeline seconds needed to play footage from `s0` to `s1`.
double timelineSpan(const Clip &clip, double s0, double s1);

// Opacity or level given by the clip's own fades, 0...1.
double fadeGain(const Clip &clip, double t);

// Value of a keyframe track `u` seconds into the clip.
std::optional<double> animValue(const Clip &clip, const QString &track, double u);

struct Framing {
    double scale = 1;
    double x = 0; // fractions of the frame, positive y is down
    double y = 0;
    double anchorX = 0;
    double anchorY = 0;
    double rotation = 0; // degrees, clockwise
};
Framing framing(const Clip &clip, double u);

struct Edge {
    double start = 0;
    double end = 0;
    QString kind;
    double progress(double t) const;
};

struct Plan {
    double leadIn = 0;
    double tailOut = 0;
    std::optional<Edge> reveal;
    std::optional<Edge> conceal;
};

// Clips of one track, ordered by start.
QList<const Clip *> trackClips(const Composition &comp, const QString &trackId);

// How the transitions around `clips[index]` change the way it is shown.
Plan transitionPlan(const Project &project, double fps, const QList<const Clip *> &clips, qsizetype index);

struct Crossfade {
    struct Ramp {
        double start = 0;
        double end = 0;
        bool power = false;
    };
    double leadIn = 0;
    double tailOut = 0;
    std::optional<Ramp> fadeIn;
    std::optional<Ramp> fadeOut;
    double gain(double t) const;
};
Crossfade audioCrossfade(const Project &project, const Composition &comp, const Clip &clip);

} // namespace moga::timeline
