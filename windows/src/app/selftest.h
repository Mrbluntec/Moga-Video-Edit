#pragma once

#include <QStringList>

class ProjectController;
class QQuickWindow;

// Drives the loaded window end to end, without a person: import, edit (with synthetic mouse and key
// events), save, reopen, export, recover. Writes into `outDir`. Returns the number of failed checks.
int runSelfTest(ProjectController &controller, QQuickWindow *window, const QString &outDir, const QString &mediaDir,
                const QStringList &warnings);
