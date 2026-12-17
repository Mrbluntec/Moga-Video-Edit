#pragma once

// The Mac's caption track (Model/Captions.swift): captions are not stored, they are laid out from the
// transcript of each captioned clip's file, so they follow every trim, cut and move. The project keeps only
// the track (project.raw "captions"), the per-clip "captioned" flag and the words fixed by hand
// ("captionFixes", encoded as Swift encodes a [UUID: [CaptionFix]]: [id, [fix...], id, [fix...]]).

#include "model.h"
#include "transcripts.h"

#include <QColor>
#include <QSet>

#include <functional>

namespace moga::captions {

struct Style {
    double size = 64; // relative to a 1080px shorter side, 28...140
    double y = 0.78;  // middle of the caption, fraction down the frame
    bool highlight = true;
    QColor textColor = Qt::white;
    QColor highlightColor = QColor::fromRgbF(1.f, 0.84f, 0.25f);
    bool outline = true;
    QColor outlineColor = Qt::black;
};

struct Fix {
    double start = 0; // the word's start in its file
    QString text;     // empty: left out
    bool merged = false;
};

struct Word {
    double start = 0; // timeline
    double end = 0;
    QString text;
    double source = 0;
    QList<double> covers;
};

struct Block {
    QString id; // <clip id>@<ms of the first word in the file>
    QString clipId;
    QString assetId;
    double start = 0;
    double end = 0;
    QList<Word> words;
    QString text() const;
    QList<double> covered() const;
};

using Lookup = std::function<std::optional<Transcript>(const MediaAsset &)>;

bool hasTrack(const Project &p);
bool hidden(const Project &p);
Style style(const Project &p);
void setStyle(Project &p, const Style &s);
void setHidden(Project &p, bool hidden);

// The sound clips of `comp` whose speech is captioned.
QList<Clip> captionedClips(const Project &p, const Composition &comp);
// Every picked clip's own or linked sound.
QSet<QString> targets(const Composition &comp, const QSet<QString> &picked);
// With nothing picked: sound from video files and from ducked-under (voiceover) tracks.
QSet<QString> defaultTargets(const Project &p, const Composition &comp);
// These act on the project's live (open) timeline.
void add(Project &p, const QSet<QString> &ids);
void remove(Project &p, const QSet<QString> &ids);
void removeTrack(Project &p);
void setText(Project &p, const Block &block, const QString &text);

QList<Block> blocks(const Project &p, const Composition &comp, const Lookup &lookup);
QList<Block> blocks(const Project &p, const Composition &comp); // from the transcript store

} // namespace moga::captions
