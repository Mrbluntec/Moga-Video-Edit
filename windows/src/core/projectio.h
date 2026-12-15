#pragma once

#include "model.h"

#include <QByteArray>

namespace moga {

// Largest project file accepted; real projects are a few hundred kilobytes.
inline constexpr qint64 kMaxProjectBytes = 256 * 1024 * 1024;

bool isProjectFile(const QString &path); // .mogaproj, .room, .cutplay

// Parses and validates a project. On failure returns nullopt and describes the problem in `error`.
std::optional<Document> parseDocument(const QByteArray &json, QString *error);
QByteArray serializeDocument(const Document &document);

// Points each asset at an existing file: its saved path, else the same file relative to the
// project's folder. Never changes what gets written. Returns how many assets remain offline.
int resolveMedia(Project &project, const QString &projectDir);

// Reads a project file and resolves its media.
std::optional<Document> loadProject(const QString &filePath, QString *error);

// Writes atomically. When the destination folder differs from `previousDir`, relativePath entries
// are recomputed for the new folder (in `document` too, once the write has succeeded).
bool saveProject(Document &document, const QString &filePath, const QString &previousDir, QString *error);

} // namespace moga
