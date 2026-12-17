#pragma once

// The local auto edit (Mac Magic/AutoPlanner.swift and the plain cut of its Choreographer): the best moments of each
// clip, cut to the beat of a song when there is one. Computed on this machine; no model, no network.

#include "analyze.h"
#include "model.h"

namespace moga::autoplan {

struct Source {
    MediaAsset asset;
    analyze::ClipAnalysis analysis;
};

struct Song {
    MediaAsset asset;
    analyze::MusicAnalysis analysis;
};

struct Shot {
    MediaAsset asset;
    double source = 0; // where it starts in its file
    double duration = 0;
    double exposure = 0;
    double gainDB = 0; // level of the shot's own sound
    bool dissolve = false;
};

struct Decision {
    QList<Shot> shots; // empty: nothing to make a cut from
    std::optional<MediaAsset> song;
    double songSource = 0;
    double songDuration = 0;
    double songFadeOut = 0;
    double bpm = 0;
};

Decision decide(const QList<Source> &clips, const std::optional<Song> &song);

// Replaces the clips of the open timeline with the cut (V1, its sound on A1, the song on A3).
void apply(Project &project, const Decision &decision);

} // namespace moga::autoplan
