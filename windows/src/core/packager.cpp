#include "packager.h"

#include "projectio.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QSet>

namespace moga {

namespace {

void collect(const QList<Clip> &clips, QSet<QString> &ids)
{
    for (const Clip &c : clips) {
        if (c.assetId)
            ids.insert(*c.assetId);
        // A reversed clip keeps the footage it was made from (Mac: clip.reversedFrom.assetID).
        const QString from = c.raw.value(QLatin1String("reversedFrom")).toObject().value(QLatin1String("assetID")).toString();
        if (!from.isEmpty())
            ids.insert(from);
    }
}

} // namespace

PackageResult packageProject(const Document &document, const QString &folder)
{
    PackageResult result;
    if (folder.trimmed().isEmpty()) {
        result.error = QStringLiteral("There is no destination folder.");
        return result;
    }
    const QDir root(QFileInfo(folder).absoluteFilePath());
    const QString assetsDir = root.filePath(QStringLiteral("Assets"));
    if (!QDir().mkpath(assetsDir)) {
        result.error = QStringLiteral("Cannot create %1.").arg(assetsDir);
        return result;
    }

    Document packaged = document;
    Project &project = packaged.project;
    QSet<QString> used;
    collect(project.clips, used);
    if (project.compositions)
        for (const Composition &c : *project.compositions)
            collect(c.clips, used);
    if (project.mainCompSnapshot)
        collect(project.mainCompSnapshot->clips, used);

    QList<MediaAsset> assets;
    QHash<QString, QString> copiedBySource; // source file -> its copy
    QSet<QString> takenNames;
    for (MediaAsset asset : std::as_const(project.assets)) {
        if (!used.contains(asset.id))
            continue;
        // Mac keeps the bookmark and cache paths out of a package: they point at this machine.
        asset.raw.remove(QStringLiteral("bookmark"));
        asset.raw.remove(QStringLiteral("playablePath"));
        asset.raw.remove(QStringLiteral("proxyPath"));
        const QString source = asset.resolvedPath;
        if (source.isEmpty() || !QFileInfo(source).isFile()) {
            result.missing << asset.name;
            assets << asset;
            continue;
        }
        const QFileInfo info(source);
        const QString key = info.canonicalFilePath().isEmpty() ? info.absoluteFilePath() : info.canonicalFilePath();
        QString dest = copiedBySource.value(key);
        if (dest.isEmpty()) {
            const QString base = info.completeBaseName(), suffix = info.suffix();
            QString candidate = info.fileName();
            int n = 2;
            while (takenNames.contains(candidate.toLower()) || QFileInfo::exists(QDir(assetsDir).filePath(candidate))) {
                candidate = suffix.isEmpty() ? QStringLiteral("%1 %2").arg(base).arg(n)
                                             : QStringLiteral("%1 %2.%3").arg(base).arg(n).arg(suffix);
                ++n;
            }
            takenNames.insert(candidate.toLower());
            dest = QDir(assetsDir).filePath(candidate);
            if (!QFile::copy(source, dest)) {
                result.error = QStringLiteral("Cannot copy %1 to %2.").arg(source, dest);
                return result;
            }
            copiedBySource.insert(key, dest);
            ++result.copied;
        }
        asset.path = QFileInfo(dest).absoluteFilePath();
        asset.relativePath = QStringLiteral("Assets/") + QFileInfo(dest).fileName();
        asset.resolvedPath = QFileInfo(dest).absoluteFilePath();
        assets << asset;
    }
    project.assets = assets;
    project.raw.remove(QStringLiteral("folders"));
    project.raw.remove(QStringLiteral("hiddenMedia"));

    QString name = root.dirName();
    if (name.isEmpty())
        name = QStringLiteral("Project");
    result.projectPath = root.filePath(name + QStringLiteral(".mogaproj"));
    if (!saveProject(packaged, result.projectPath, QString(), &result.error))
        return result;
    result.ok = true;
    return result;
}

} // namespace moga
