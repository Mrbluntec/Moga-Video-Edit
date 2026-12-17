#pragma once

// What is said in a file, kept on disk by file (path, size and date) so each is heard once. Thread safe:
// the preview, the export and the MCP tools all read it.

#include "model.h"

#include <QList>
#include <QString>

#include <optional>

namespace moga {

struct Transcript {
    struct Word {
        double start = 0; // seconds in the file
        double end = 0;
        QString text;
    };
    struct Sentence {
        double start = 0;
        double end = 0;
        QString text;
    };
    QList<Word> words;
    QString language; // the one asked for: "auto", "es", "en"

    QString text() const;
    QList<Sentence> sentences(double gap = 0.8) const;
    // Every place these words are said, in order (case and punctuation aside), with a few words around.
    QList<Sentence> occurrences(const QString &phrase) const;
};

namespace transcripts {

// The file of an asset as it was imported: a preview proxy standing in for it does not count.
QString sourcePath(const MediaAsset &asset);
std::optional<Transcript> find(const MediaAsset &asset);
bool put(const QString &path, const Transcript &transcript); // false when it couldn't be written

} // namespace transcripts
} // namespace moga
