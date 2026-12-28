#pragma once

// The local Magic improve of a timeline that already has an edit (Mac Magic/LocalImprover.swift): it makes
// that edit better instead of starting over, with no AI. The person's shots, order and music stay, and the
// planner only decides which edits to make on top. Computed on this machine; no model, no network.
//
// A plan is a list of ordered edits ("steps") that is applied to a Project as it is, inside ONE undo
// step of the caller (the exact order of the Mac's MagicEdit list). Only the parts of the Mac's LocalRecipe
// that Windows can read are here: the local flow always runs it plain (the MCP `auto_edit` takes no
// arguments, like on the Mac), and the tests drive the recipe fields directly.

#include "analyze.h"
#include "model.h"

#include <QHash>
#include <QList>
#include <QSet>
#include <QString>

#include <optional>

namespace moga::localimprove {

enum class Pace { Unchanged, Calm, Fast };
enum class Music { Unchanged, Off };
enum class Frame { Unchanged, Vertical, Horizontal, Square };

struct Recipe {
    std::optional<double> seconds; // how long the whole edit should be, when asked
    Pace pace = Pace::Unchanged;
    std::optional<QString> look;   // a built-in look's name on every shot; "none" takes looks off
    Music music = Music::Unchanged;
    Frame frame = Frame::Unchanged;
    QSet<QString> keepOnly;        // library ids named: only those
    QSet<QString> takeOut;         // library ids named: not those
    bool onlyAsked = false;        // a specific request: do just that, not the general clean-up too
    bool soundEffects = false;     // library sound files under 10 seconds, on the cuts
    bool clearRest = false;        // "nothing else on the timeline": titles and overlays above go too

    bool focused() const { return !keepOnly.isEmpty() || !takeOut.isEmpty() || onlyAsked; }
};

struct Step {
    enum class Kind {
        SetSize,     // width, height
        RemoveClips, // ids
        PlaceClips,  // clips (over everything underneath them)
        TrimHead,    // ids, to
        TrimTail,    // ids, to
        MoveClips,   // ids, to (from is where the first of them was)
        AddAudioTrack, // id (the placed clip on it was built at plan time)
        SetGain,     // id, value (dB)
        SetFadeIn,   // id, value (seconds)
        SetFadeOut,  // id, value (seconds)
        SetLook,     // id, name
        RemoveLook,  // id
        SetExposure, // id, value (grade exposure)
    };

    Kind kind = Kind::RemoveClips;
    QString id;              // AddAudioTrack's new track / look, gain and fade clips
    QStringList ids;         // the clips a trim, move or remove acts on
    QList<Clip> clips;       // PlaceClips
    QString name;            // SetLook
    double width = 0, height = 0;
    double value = 0;        // gain (dB), fade (seconds), exposure
    double from = 0;         // where a trim or move starts (timeline seconds)
    double to = 0;           // trim and move destination, timeline seconds
};

struct Plan {
    QList<Step> steps;

    bool isEmpty() const { return steps.isEmpty(); }
};

struct Outcome {
    Plan plan;
    QString summary;    // what it did, in a sentence, for the log and the status line
    QStringList notes;  // what it couldn't do of what was asked
    bool focused = false;
    QString message;    // the whole reply, when there's nothing to summarise
};

// The improve plan for an edit made of `analyses` (by asset id), with the song's beats when the edit
// has a song. `nullopt`: nothing to change that it can see (no shots, a locked track...).
std::optional<Outcome> plan(const Project &project,
                            const QHash<QString, analyze::ClipAnalysis> &analyses,
                            const std::optional<analyze::MusicAnalysis> &music,
                            const Recipe &recipe);

// Plays the plan on the project, in order, as one undo step of the caller.
void apply(Project &project, const Plan &plan);

} // namespace moga::localimprove
