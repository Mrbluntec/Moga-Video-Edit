#pragma once

#include <QString>

#include <optional>

namespace moga {

struct MediaInfo {
    QString kind; // "video" | "audio" | "image"
    double duration = 0; // seconds; 0 for stills
    int width = 0; // display size, rotation and pixel aspect applied
    int height = 0;
    double fps = 0;
    bool hasAudio = false;
};

std::optional<MediaInfo> probeMedia(const QString &path, QString *error);

} // namespace moga
