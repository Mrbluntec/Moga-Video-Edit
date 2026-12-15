#pragma once

#include <QStringList>

// Whether the window starts on the Home screen. It always does, even when the last session's tabs come
// back (recovery), so restored work waits behind Home (tab bar or Home button). The exceptions are the
// test and capture launches and a project given on the command line (double click in Explorer, a path
// argument), which open straight into the editor. A project that failed to open falls back to Home.
inline bool startsOnHome(bool testing, bool capture, const QStringList &files, bool opened)
{
    return !testing && !capture && (files.isEmpty() || !opened);
}
