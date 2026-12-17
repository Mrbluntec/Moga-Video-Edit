#include "captions.h"

#include "captiontrack.h"

#include <QFileInfo>
#include <QSaveFile>

#include <algorithm>
#include <cmath>

namespace moga {
namespace {

QString stamp(double seconds)
{
    const qint64 ms = std::llround(std::max(0.0, seconds) * 1000);
    return QStringLiteral("%1:%2:%3,%4")
        .arg(ms / 3600000, 2, 10, QLatin1Char('0'))
        .arg(ms / 60000 % 60, 2, 10, QLatin1Char('0'))
        .arg(ms / 1000 % 60, 2, 10, QLatin1Char('0'))
        .arg(ms % 1000, 3, 10, QLatin1Char('0'));
}

} // namespace

QString captionsSrt(const Project &project, const QString &compId, double start, double end)
{
    const Composition comp = project.view(compId);
    const double stop = end > start ? end : comp.duration();
    QList<const Clip *> titles;
    for (const Clip &c : comp.clips) {
        if (c.kind != QLatin1String("text") || c.duration <= 0 || c.text().trimmed().isEmpty())
            continue;
        bool hidden = false;
        for (const Track &t : comp.videoTracks)
            if (t.id == c.trackId && t.hidden)
                hidden = true;
        if (!hidden && c.end() > start && c.start < stop)
            titles << &c;
    }
    std::stable_sort(titles.begin(), titles.end(), [](const Clip *a, const Clip *b) { return a->start < b->start; });
    // Titles and, unless the caption track is hidden, the captions of what is said; in time order.
    struct Cue {
        double start = 0;
        double end = 0;
        QString text;
    };
    QList<Cue> cues;
    for (const Clip *c : std::as_const(titles))
        cues << Cue{c->start, c->end(), c->text()};
    if (!captions::hidden(project))
        for (const captions::Block &b : captions::blocks(project, comp))
            if (b.end > start && b.start < stop)
                cues << Cue{b.start, b.end, b.text()};
    std::stable_sort(cues.begin(), cues.end(), [](const Cue &a, const Cue &b) { return a.start < b.start; });
    QString out;
    int index = 0;
    for (const Cue &c : std::as_const(cues)) {
        QString text = c.text;
        text.replace(QStringLiteral("\r\n"), QStringLiteral("\n")).replace(QLatin1Char('\r'), QLatin1Char('\n'));
        QStringList lines;
        for (const QString &line : text.split(QLatin1Char('\n')))
            if (!line.trimmed().isEmpty()) // a blank line would end the cue
                lines << line;
        out += QStringLiteral("%1\n%2 --> %3\n%4\n\n")
                   .arg(++index)
                   .arg(stamp(std::max(c.start, start) - start), stamp(std::min(c.end, stop) - start), lines.join(QLatin1Char('\n')));
    }
    return out;
}

bool exportCaptions(const Project &project, const QString &compId, const QString &path, double start, double end,
                    QString *error, bool overwrite)
{
    const QString srt = captionsSrt(project, compId, start, end);
    const auto fail = [error](const QString &what) {
        if (error)
            *error = what;
        return false;
    };
    if (srt.isEmpty())
        return fail(QStringLiteral("There are no titles or captions to export."));
    if (!overwrite && QFileInfo::exists(path))
        return fail(QStringLiteral("%1 already exists.").arg(QFileInfo(path).fileName()));
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return fail(QStringLiteral("Cannot write %1").arg(path));
    file.write(srt.toUtf8());
    if (!file.commit())
        return fail(QStringLiteral("Cannot write %1").arg(path));
    if (error)
        error->clear();
    return true;
}

} // namespace moga
