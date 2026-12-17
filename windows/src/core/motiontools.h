#pragma once

#include "model.h"

#include <optional>

// Deathcore Motion Tools (Mac Model/MotionTools.swift): pure edits over a project's clips.
namespace moga::motion {

QStringList sequenceActions(); // down up random chain
QStringList keyActions();      // linear hold ease ... cycle pingpong offset continue

// Spreads the clips in time: groups of `step` clips start `offsetFrames` apart; "chain" starts each where the
// previous ends. Returns false, changing nothing, if a moved clip would land on another clip of its track.
bool sequence(Project &project, const QStringList &clipIds, const QString &action, int offsetFrames, int step);

// One operation over every key of the clips. `at` is timeline seconds (clone, clone_reverse).
// Returns how many properties changed.
int keys(Project &project, const QStringList &clipIds, const QString &action, std::optional<double> influenceIn,
         std::optional<double> influenceOut, std::optional<double> at);

} // namespace moga::motion
