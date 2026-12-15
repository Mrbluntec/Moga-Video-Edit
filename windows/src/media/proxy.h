#pragma once

// Preview proxies (reference: Engine/PreviewLoad.swift and FFmpeg.rememberedProxy on the Mac).
// A proxy is a 640-pixel-wide copy of a big video, named after a fingerprint of the original, so it
// is found again after a restart without being saved in the project. Only the preview uses them:
// the export always reads the originals.

#include "model.h"

#include <QString>

#include <functional>

namespace moga {

// Where the proxies live. Defaults to <cache location>/Proxies; tests point it elsewhere.
void setProxyFolder(const QString &folder);
QString proxyFolder();

// Fingerprint of a file (path, size and modification time): the proxy's name.
QString proxyFingerprint(const QString &path);
int proxyFingerprintCacheSize(); // entries held (bounded; tests)
int proxyFingerprintComputations(); // how many were hashed rather than served from the cache (tests)
QString proxyDestination(const QString &originalPath); // the file a proxy would be written to
QString existingProxy(const QString &originalPath);    // the proxy file, or empty when there is none

// Worth a proxy: a video wider than the proxy itself.
bool wantsProxy(const MediaAsset &asset);

// Re-encodes `asset` at 640 pixels wide next to the others. `progress` gets 0...1 and returns false
// to cancel. Returns false (with `error`) on failure or cancel; an existing proxy counts as done.
bool makeProxy(const MediaAsset &asset, const std::function<bool(double)> &progress, QString *error);

// What the preview of one composition asks of the disk, in MB/s, counting only the originals that
// have no proxy (the footage of every video clip at its worst moment).
double playbackDemand(const Project &project, const QString &compId);

// What the volume of `path` delivers, in MB/s (reads a slice from the middle of the file).
double measureReadMBps(const QString &path);

// The drive or share the file lives on, for the warning's text.
QString volumeName(const QString &path);

} // namespace moga
