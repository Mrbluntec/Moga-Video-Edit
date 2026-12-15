#include "mcpinternal.h"

#include "lottieexport.h"
#include "packager.h"

#include <QDir>
#include <QFileInfo>
#include <QStandardPaths>

namespace moga::mcp {

namespace {

// "name.json", or "name 2.json"... when taken: the export never overwrites.
QString freeName(const QString &path)
{
    if (!QFileInfo::exists(path))
        return path;
    const QFileInfo info(path);
    for (int n = 2; n < 10000; ++n) {
        const QString candidate = info.dir().filePath(QStringLiteral("%1 %2.%3").arg(info.completeBaseName()).arg(n).arg(info.suffix()));
        if (!QFileInfo::exists(candidate))
            return candidate;
    }
    throw ToolError{QStringLiteral("No free file name next to %1.").arg(path)};
}

} // namespace

void registerFiles(Registry &r, Context &ctx)
{
    Context *x = &ctx;

    r.sync.insert("export_lottie", [x](const QJsonObject &a) -> QJsonValue {
        QString path = optString(a, "path").value_or(QString());
        if (path.isEmpty()) {
            QString base = QFileInfo(x->c.fileName()).completeBaseName();
            if (base.isEmpty())
                base = QStringLiteral("Moga Video Edit");
            QString dir = QStandardPaths::writableLocation(QStandardPaths::MoviesLocation);
            if (dir.isEmpty())
                dir = QDir::homePath();
            path = QDir(dir).filePath(base + QStringLiteral(".json"));
        }
        if (QFileInfo(path).suffix().compare(QLatin1String("json"), Qt::CaseInsensitive) != 0)
            throw ToolError{QStringLiteral("path must end in .json.")};
        if (!QFileInfo(path).dir().exists())
            throw ToolError{QStringLiteral("The folder %1 does not exist.").arg(QFileInfo(path).absolutePath())};
        path = freeName(QFileInfo(path).absoluteFilePath());
        QString error;
        QStringList warnings;
        int layers = 0;
        if (!moga::exportLottieFile(x->c.session().project(), x->c.session().activeCompositionId(), path, &error,
                                    &warnings, &layers))
            throw ToolError{error};
        return QJsonObject{{"ok", true}, {"path", path}, {"layers", layers},
                           {"warnings", QJsonArray::fromStringList(warnings)}};
    });

    r.sync.insert("package_project", [x](const QJsonObject &a) -> QJsonValue {
        const QString folder = requiredString(a, "folder");
        const moga::PackageResult p = moga::packageProject(x->c.session().document(), folder);
        if (!p.ok)
            throw ToolError{QStringLiteral("Could not package the project: %1").arg(p.error)};
        return QJsonObject{{"ok", true}, {"project", p.projectPath}, {"copied", p.copied},
                           {"missing", QJsonArray::fromStringList(p.missing)}};
    });
}

} // namespace moga::mcp
