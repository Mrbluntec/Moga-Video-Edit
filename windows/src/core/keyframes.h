#pragma once

// Keyframe easing and evaluation on the raw "anim" JSON (MogaVideoEdit/Model/Keyframes.swift).
// The single implementation shared by editing and rendering.

#include <QJsonArray>
#include <QString>
#include <QStringList>

#include <optional>

namespace moga {

inline constexpr double kSameKey = 1.0 / 120.0; // keyframes closer than this are one (KeyTrack.sameTime)
inline constexpr double kDefaultInfluence = 33.333;

// The raw values of KeyEase.
const QStringList &easeNames();

// Progress of the segment that leaves a key with `ease`; `inInf` belongs to the destination key.
double keyEase(const QString &ease, double u, double outInf, double inInf);

// Value of sorted keys `u` seconds into the clip; empty when there are none.
std::optional<double> keysValue(const QJsonArray &keys, double u);

} // namespace moga
