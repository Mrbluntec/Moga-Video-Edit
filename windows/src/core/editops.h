#pragma once

// The editing primitives EditSession is built on, shared with the local Magic improver
// (media/localimprove.cpp). No Qt widgets dependency; every call mutates exactly what it says and
// nothing else, the way the Mac app's Project does (MogaVideoEdit/Model/Project.swift).

#include <QSet>
#include <QString>

#include <optional>

namespace moga {

struct Clip;
struct Project;
struct Track;

namespace editops {

QString newId();
bool playsSource(const Clip &clip);
double snapFrame(const Project &project, double t);
qsizetype indexOfClip(const Project &project, const QString &clipId);
const Clip *findClip(const Project &project, const QString &clipId);
const Track *findTrack(const Project &project, const QString &trackId);
bool isLocked(const Project &project, const QString &trackId);
// Where the footage the clip shows at timeline time `t` is in its file, and how much footage (file
// seconds) the clip covers. The clip's speed ramp, if any, is taken into account.
double sourceTime(const Clip &clip, double t);
double sourceLength(const Clip &clip);
// The end of the clip's file (asset duration), for video and sound that play from a file.
std::optional<double> sourceLimit(const Project &project, const Clip &clip);
void clampFades(Clip &clip);
void trimHead(Clip &clip, double to); // timeline seconds: keeps the footage after `to`
void trimTail(Clip &clip, double to);
// The clips named plus everything linked to them, and of those the ones on open tracks.
QSet<QString> linked(const Project &project, const QSet<QString> &ids);
QSet<QString> unlocked(const Project &project, const QSet<QString> &ids);
// Overwrite edit: the clips in `keep` win, anything underneath is trimmed, split or removed.
void resolveOverlaps(Project &project, const QSet<QString> &keep);

} // namespace editops

} // namespace moga
