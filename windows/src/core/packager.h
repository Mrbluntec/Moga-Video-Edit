#pragma once

// File > Package Project (Mac: EditorModel.packageProject): the project file and only the media its clips
// use, collected into one portable folder. Media goes to <folder>/Assets/, the project is written as
// <folder>/<folder name>.mogaproj with every asset's path pointing at its copy and relativePath
// "Assets/<file>". The open project is not changed.

#include "model.h"

#include <QString>
#include <QStringList>

namespace moga {

struct PackageResult {
    bool ok = false;
    QString error;
    QString projectPath;
    int copied = 0;        // files copied into Assets/
    QStringList missing;   // used assets whose file could not be found (kept in the project, unlinked)
};

PackageResult packageProject(const Document &document, const QString &folder);

} // namespace moga
