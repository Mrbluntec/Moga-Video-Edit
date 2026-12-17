#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QList>
#include <QString>

#include <optional>

// Typed view of a Moga Video Edit project (reference: MogaVideoEdit/Model/Project.swift).
//
// Every type keeps the JSON object it was read from in `raw`. Writing starts from that object and
// overwrites only the modeled keys whose value changed, so fields this port does not know about yet
// (effects, keyframes, captions, bookmarks...) survive a round trip and the Mac app can reopen the file.
namespace moga {

struct Track {
    QString id;
    QString kind; // "video" | "audio"
    bool hidden = false;
    bool muted = false;
    bool solo = false;
    bool locked = false;
    double gainDB = 0;
    std::optional<QString> duckUnder;
    double duckDB = -12;
    QJsonObject raw;
};

struct Transition {
    QString kind = QStringLiteral("dissolve");
    double duration = 0.5;
    QJsonObject raw;
};

struct Clip {
    QString id;
    QString trackId;
    QString kind; // video, audio, image, solid, text, model3D, camera, light
    std::optional<QString> assetId;
    double start = 0;
    double duration = 0;
    double sourceStart = 0;
    double speed = 1;
    double fadeIn = 0;
    double fadeOut = 0;
    double gainDB = 0;
    std::optional<QString> linkId;
    std::optional<Transition> transitionIn;
    std::optional<QString> precompId;
    QJsonObject raw;

    double end() const { return start + duration; }
    QString text() const; // text.string, for title clips
};

struct Marker {
    QString id;
    double time = 0;
    QString name;
    QString tint = QStringLiteral("yellow");
    QJsonObject raw;
};

struct MediaAsset {
    QString id;
    QString path; // as written by the authoring machine (absolute; usually macOS)
    std::optional<QString> relativePath; // relative to the project's folder
    QString name;
    QString kind; // video, audio, image, model3D
    double duration = 0;
    int width = 0;
    int height = 0;
    double fps = 0;
    bool hasAudio = false;
    QJsonObject raw;

    QString resolvedPath; // runtime only; empty when the file is offline
    bool isOffline() const { return resolvedPath.isEmpty(); }
};

struct Composition {
    QString id;
    QString name;
    int width = 1920;
    int height = 1080;
    double fps = 30;
    QList<Track> videoTracks; // index 0 is the bottom-most track (V1)
    QList<Track> audioTracks; // index 0 is the top-most track (A1)
    QList<Clip> clips;
    std::optional<QList<Marker>> markers;
    QJsonObject raw;

    double duration() const;
};

struct Project {
    int width = 1920;
    int height = 1080;
    double fps = 30;
    std::optional<bool> hdr;
    bool settingsLocked = false;
    QList<Track> videoTracks;
    QList<Track> audioTracks;
    QList<Clip> clips;
    QList<MediaAsset> assets;
    std::optional<QList<Marker>> markers;
    std::optional<double> inPoint;
    std::optional<double> outPoint;
    std::optional<QList<Composition>> compositions;
    std::optional<QString> activeCompId;
    std::optional<Composition> mainCompSnapshot;
    // The prompts just sent with Magic, last 20, each once, newest first (Mac MagicHistory): the raw
    // entries {text, tab, date}, `date` in the seconds of Swift's reference date (the Mac reads them).
    std::optional<QList<QJsonObject>> magicHistory;
    QJsonObject raw;

    const MediaAsset *asset(const QString &id) const;
    const Composition *composition(const QString &id) const;

    // The timeline of one composition; an empty id is Main Comp. The top-level tracks and clips are
    // the live copy of whichever composition was open when the file was saved, so they win over the
    // stored entry for that composition.
    Composition view(const QString &compId) const;

    QString clipName(const Clip &clip) const;
};

struct Document {
    int version = 1;
    Project project;
    QJsonObject raw;
};

} // namespace moga
