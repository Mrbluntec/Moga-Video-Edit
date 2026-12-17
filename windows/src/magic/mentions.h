#pragma once

#include "model.h"

#include <QList>
#include <QString>
#include <QStringList>

#include <optional>

// The @ mentions typed in a Magic request (Mac Magic/MagicMentions.swift). `@playhead`, `@selected`,
// `@in-out`, `@` + the name of a library file (with or without its extension), `@clip:` + one clip of
// the timeline (a title's words, a Solid, or another use of the same file, numbered ·2, ·3…),
// `@marker:` + a marker (or a marker's name alone) and `@folder:` + a folder of Media, with `:only`
// when only its own files are wanted (not the folders inside it).
//
// The labels are built from the top level of a Project (the composition that is open), always without
// GUI. The times typed in a request (MagicTimes of the Mac: "0:05", "00:00:05:15", "5s"… and a span
// "between A and B") live here too.
namespace moga::mentions {

enum class Mention { Playhead, Selected, Range, MediaAsset, Clip, Marker, Folder };

struct Hit {
    int location = -1; // first UTF-16 code unit of the whole "@…" token
    int length = 0;    // of the whole token, "@marker:name" included
    Mention kind = Mention::Playhead;
    QString id;   // the asset, clip or marker named (empty for a folder)
    QString path; // the folder named (empty otherwise)
    bool only = false; // @folder:…:only
};

// A library file, to match "@name" with it: its name, and the name without the extension.
struct MediaName {
    QString id;
    QString name;
};

// A clip of the timeline as `@clip:` names it: its display name (the file's, a title cut short)
// numbered ·2, ·3… in time order on repeats; the sound linked to a shown clip isn't listed.
struct ClipLabel {
    QString id;
    QString name;
    QString kind;  // video, audio, image, solid, text…
    QString track; // V1, V2, A1…
    double start = 0;
};

// A marker as `@marker:` names it: its name, or its colour ("Yellow marker") when it has none;
// repeats are numbered ·2, ·3… in time order.
struct MarkerLabel {
    QString id;
    QString name;
    double time = 0;
    QString tint;
};

// A folder of Media as `@folder:` names it: its own name, or its path inside Media
// ("B-roll / Drone") when another folder has the same name. `files` are the ones inside it and in
// the folders inside it; `direct`, only the ones directly inside it.
struct FolderLabel {
    QString path;   // the folder's real path
    QString rel;    // inside its root, with '/' ("Drone/Day 2"); empty for the root itself
    QString name;   // its leaf name (the label when it repeats)
    QString label;  // "B-roll / Drone": its place inside Media
    QStringList files;  // the library ids of everything inside it (the folders inside too)
    QStringList direct; // only the ones directly inside it

    bool hasSubfolders() const { return !direct.isEmpty() && direct.size() < files.size(); }
    // What the request means: everything, or only what is directly inside it (`:only`, or the words
    // of the request). Mac MagicMention.FolderLabel.files(for:).
    QStringList filesFor(const QString &request, bool only = false) const;
};

// --- Labels from the project (the top level: the composition that is open) ---------------------------

QStringList mediaNames(const Project &p);   // "name", bare: the pairs to match names by
QStringList mediaNameIds(const Project &p); // the id of each name above, same order
QList<MediaName> mediaAssets(const Project &p);    // id + name of every file in the library
QList<ClipLabel> clipLabels(const Project &p);
QList<MarkerLabel> markerLabels(const Project &p);
QList<FolderLabel> folderLabels(const Project &p); // from the linked folders of the project

// --- Finding the mentions ----------------------------------------------------------------------------

// The words of the request that only ask for what was pointed at in the editor ("only this folder").
bool onlyDirect(const QString &request);

// Every mention of the text, in order, as a range of UTF-16 code units. A file is counted with and
// without its extension, whatever the case, and not in the middle of an address ("me@example.com");
// the longest name that fits wins.
QList<Hit> find(const QString &text, const QList<MediaName> &media, const QList<ClipLabel> &clips = {},
                const QList<MarkerLabel> &markers = {}, const QList<FolderLabel> &folders = {});

// The request in plain words, for a reader that doesn't know about mentions: "@selected" reads "the
// selected clips", "@beach.mov" reads "beach.mov".
QString plain(const QString &text, const QList<MediaName> &media, const QList<ClipLabel> &clips = {},
              const QList<MarkerLabel> &markers = {}, const QList<FolderLabel> &folders = {});

// A time as a clock ("0:12.4", "1:02:30") that `times` reads back as the same place.
QString clock(double seconds);

// The request with each marker it names written as the marker's time, so everything that reads typed
// times reads markers too.
QString markersAsTimes(const QString &text, const Project &p);

// --- The times typed in the request (Mac MagicTimes) --------------------------------------------------

struct Typed {
    int location = -1;
    int length = 0;
    QString text;
    double seconds = 0;
    bool unitOnly = false; // "5s": only a time when it's part of a span
};

QList<Typed> times(const QString &text, double fps);

struct Span {
    double start = 0;
    double end = 0;
    QString text;
};
std::optional<Span> spanOf(const QString &text, double fps);

} // namespace moga::mentions
