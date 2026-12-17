#pragma once

// download_media: one audio file from the web into a "Downloaded Music" folder, with the limits of the Mac's
// MediaDownload (https only, 200 MB, audio only, source and licence noted beside the file).

#include <QString>
#include <QUrl>

#include <functional>

class QObject;

namespace moga::mcp {

struct DownloadLimits {
    qint64 maxBytes = 200LL * 1024 * 1024;
    // For tests only (the Mac's allowFiles): plain http to this computer, so no test needs the internet.
    bool allowLoopbackHttp = false;
};
DownloadLimits &downloadLimits();

struct DownloadRequest {
    QUrl url;
    QString name;
    QString sourcePage;
    QString licence;
    QString folder;
};

// Calls `done` once with the saved file's path, or with an empty path and the reason. `parent` owns the transfer.
void downloadAudio(const DownloadRequest &request, QObject *parent,
                   const std::function<void(const QString &path, const QString &error)> &done);

} // namespace moga::mcp
