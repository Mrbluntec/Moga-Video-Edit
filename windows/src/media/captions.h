#pragma once

#include "model.h"

namespace moga {

// The project's titles (text clips of the composition, hidden tracks left out) as SubRip text, in
// timeline order, rebased to `start`. end <= start means up to the end. Empty when there are none.
QString captionsSrt(const Project &project, const QString &compId, double start = 0, double end = 0);

// Writes captionsSrt as UTF-8, replaced atomically. False with `error` when the
// range holds no titles, the file cannot be written, or it exists and `overwrite` is false.
bool exportCaptions(const Project &project, const QString &compId, const QString &path, double start, double end,
                    QString *error, bool overwrite = false);

} // namespace moga
