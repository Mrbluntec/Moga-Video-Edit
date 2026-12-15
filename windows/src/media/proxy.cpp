#include "proxy.h"

#include "editsession.h"
#include "exporter.h"

#include <QCryptographicHash>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QMutex>
#include <QStandardPaths>
#include <QStorageInfo>

#include <algorithm>

namespace moga {

namespace {

QString &folderOverride()
{
    static QString folder;
    return folder;
}

constexpr int kProxyWidth = 640;

// Fingerprints already worked out, by the path as asked + size + modification time, so a refresh
// of a big project does not canonicalise and hash every file again.
struct CachedPrint {
    qint64 size = -1, modified = 0;
    QString print;
};
QMutex &cacheLock() { static QMutex m; return m; }
QHash<QString, CachedPrint> &cache() { static QHash<QString, CachedPrint> c; return c; }
int g_computed = 0;
constexpr int kMaxCachedPrints = 4096;

} // namespace

void setProxyFolder(const QString &folder)
{
    folderOverride() = folder;
}

QString proxyFolder()
{
    if (!folderOverride().isEmpty())
        return folderOverride();
    return QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + QStringLiteral("/Proxies");
}

QString proxyFingerprint(const QString &path)
{
    const QFileInfo info(path);
    if (!info.isFile())
        return {};
    const qint64 modified = info.lastModified().toMSecsSinceEpoch();
    {
        QMutexLocker lock(&cacheLock());
        const auto it = cache().constFind(path);
        if (it != cache().cend() && it->size == info.size() && it->modified == modified)
            return it->print;
    }
    QCryptographicHash hash(QCryptographicHash::Sha1);
    hash.addData(info.canonicalFilePath().toLower().toUtf8());
    hash.addData(QByteArray::number(info.size()));
    hash.addData(QByteArray::number(modified));
    const QString print = QString::fromLatin1(hash.result().toHex().left(16));
    QMutexLocker lock(&cacheLock());
    ++g_computed;
    if (cache().size() >= kMaxCachedPrints)
        cache().clear(); // bounded: start over rather than grow without limit
    cache().insert(path, {info.size(), modified, print});
    return print;
}

int proxyFingerprintCacheSize()
{
    QMutexLocker lock(&cacheLock());
    return int(cache().size());
}

int proxyFingerprintComputations()
{
    QMutexLocker lock(&cacheLock());
    return g_computed;
}

QString proxyDestination(const QString &originalPath)
{
    const QString fingerprint = proxyFingerprint(originalPath);
    return fingerprint.isEmpty() ? QString() : proxyFolder() + QLatin1Char('/') + fingerprint + QStringLiteral(".mp4");
}

QString existingProxy(const QString &originalPath)
{
    const QString destination = proxyDestination(originalPath);
    return !destination.isEmpty() && QFileInfo(destination).size() > 0 ? destination : QString();
}

bool wantsProxy(const MediaAsset &asset)
{
    return asset.kind == QLatin1String("video") && !asset.isOffline() && asset.width > kProxyWidth;
}

bool makeProxy(const MediaAsset &asset, const std::function<bool(double)> &progress, QString *error)
{
    if (!wantsProxy(asset)) {
        if (error)
            *error = QStringLiteral("Not a video wider than %1 pixels.").arg(kProxyWidth);
        return false;
    }
    if (!existingProxy(asset.resolvedPath).isEmpty())
        return true;
    const QString destination = proxyDestination(asset.resolvedPath);
    if (!QDir().mkpath(proxyFolder())) {
        if (error)
            *error = QStringLiteral("Could not create the proxy folder.");
        return false;
    }
    const int height = std::max(2, (int(std::lround(double(kProxyWidth) * asset.height / asset.width)) / 2) * 2);
    const double fps = asset.fps > 0 ? std::min(asset.fps, 60.0) : 30.0;

    // The proxy is made by the exporter itself: one clip of the footage on a small sequence.
    EditSession scratch;
    scratch.newProject(kProxyWidth, height, fps);
    MediaAsset copy = asset;
    copy.id.clear();
    const QString id = scratch.addAsset(copy);
    if (id.isEmpty() || scratch.addClip(id, {}, 0).isEmpty()) {
        if (error)
            *error = QStringLiteral("Could not read the footage.");
        return false;
    }
    ExportOptions options;
    options.path = destination;
    options.width = kProxyWidth;
    options.height = height;
    options.fps = fps;
    options.videoBitrate = 3'000'000;
    options.audio = true;
    return exportMovie(scratch.project(), QString(), options, progress, error);
}

double playbackDemand(const Project &project, const QString &compId)
{
    struct Edge {
        double time;
        double rate; // + at the start, - at the end
    };
    QList<Edge> edges;
    const Composition view = project.view(compId);
    for (const Clip &clip : view.clips) {
        if (clip.kind != QLatin1String("video") || !clip.assetId || clip.duration <= 0)
            continue;
        const MediaAsset *asset = project.asset(*clip.assetId);
        if (!asset || asset->isOffline() || asset->duration <= 0 || !existingProxy(asset->resolvedPath).isEmpty())
            continue;
        const double rate = double(QFileInfo(asset->resolvedPath).size()) / asset->duration / 1e6;
        edges << Edge{clip.start, rate} << Edge{clip.end(), -rate};
    }
    std::sort(edges.begin(), edges.end(), [](const Edge &a, const Edge &b) {
        return a.time < b.time || (a.time == b.time && a.rate < b.rate); // ends before starts
    });
    double now = 0, worst = 0;
    for (const Edge &edge : edges) {
        now += edge.rate;
        worst = std::max(worst, now);
    }
    return worst;
}

double measureReadMBps(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return 0;
    constexpr qint64 slice = 16 * 1024 * 1024;
    if (file.size() > 2 * slice)
        file.seek(file.size() / 2);
    QElapsedTimer timer;
    timer.start();
    const qint64 read = file.read(slice).size();
    const double seconds = std::max(1e-4, timer.nsecsElapsed() / 1e9);
    return read > 0 ? double(read) / 1e6 / seconds : 0;
}

QString volumeName(const QString &path)
{
    const QStorageInfo volume(QFileInfo(path).absolutePath());
    const QString name = volume.displayName();
    return name.isEmpty() ? QDir::toNativeSeparators(volume.rootPath()) : name;
}

} // namespace moga
