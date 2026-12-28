#include "mentions.h"

#include <QDir>
#include <QFileInfo>
#include <QHash>
#include <QJsonArray>
#include <QRegularExpression>
#include <QSet>

#include <algorithm>
#include <cmath>

// One-to-one replica of Mac Magic/MagicMentions.swift and the parts of MagicTimes the request
// grammar shares with it. Every rule of the Mac list keeps its same wording, so a request sent on
// both platforms is read the same way.
namespace moga::mentions {

namespace {

// "V1"… / "A1"…, as the tool catalogue names them (the mcp trackLabel, without the dependency).
QString trackLabelOf(const Project &p, const QString &trackId)
{
    for (qsizetype i = 0; i < p.videoTracks.size(); ++i)
        if (p.videoTracks.at(i).id == trackId)
            return QStringLiteral("V%1").arg(i + 1);
    for (qsizetype i = 0; i < p.audioTracks.size(); ++i)
        if (p.audioTracks.at(i).id == trackId)
            return QStringLiteral("A%1").arg(i + 1);
    return {};
}

// Where a track sits for sorting: the video tracks top to bottom, then the audio ones.
int trackOrderOf(const Project &p, const QString &trackId)
{
    for (qsizetype i = 0; i < p.videoTracks.size(); ++i)
        if (p.videoTracks.at(i).id == trackId)
            return int(p.videoTracks.size() - i);
    for (qsizetype i = 0; i < p.audioTracks.size(); ++i)
        if (p.audioTracks.at(i).id == trackId)
            return int(p.videoTracks.size() + 1 + i);
    return 0;
}

// A clip's label as `@clip:` names it: its trimmed display name; a title cut short when too long
// (Mac MagicMention.clipLabels base()).
QString clipBaseName(const Project &p, const Clip &clip)
{
    const QString name = p.clipName(clip).trimmed();
    if (!name.isEmpty())
        return name;
    return QStringLiteral("Missing");
}

QList<Typed> typedTimesSorted(const QString &text, double fps)
{
    struct Pattern {
        QRegularExpression re;
        bool unitOnly = false;
    };
    static const QList<Pattern> patterns = [] {
        QRegularExpression::PatternOptions options = QRegularExpression::CaseInsensitiveOption;
        QList<Pattern> list;
        // hh:mm:ss:ff, as the viewer shows it (the last two digits are frames).
        list.append({QRegularExpression(QStringLiteral("(?<![\\d:.])(\\d{1,2}):(\\d{2}):(\\d{2})[;:](\\d{2})(?![\\d:])"),
                                        options), false});
        // h:mm:ss
        list.append({QRegularExpression(QStringLiteral("(?<![\\d:.])(\\d{1,2}):(\\d{2}):(\\d{2}(?:\\.\\d+)?)(?![\\d:])"),
                                        options), false});
        // m:ss
        list.append({QRegularExpression(QStringLiteral("(?<![\\d:.])(\\d{1,3}):(\\d{2}(?:\\.\\d+)?)(?![\\d:])"),
                                        options), false});
        // 5s, 5 sec, 5 seconds
        list.append({QRegularExpression(QStringLiteral("(?<![\\d:.])(\\d+(?:\\.\\d+)?)\\s*(?:s|secs?|seconds?)\\b"),
                                        options), true});
        return list;
    }();
    const double rate = std::max(1.0, fps);
    QList<Typed> out;
    for (int index = 0; index < patterns.size(); ++index) {
        QRegularExpressionMatchIterator it = patterns.at(index).re.globalMatch(text);
        while (it.hasNext()) {
            const QRegularExpressionMatch match = it.next();
            const qsizetype start = match.capturedStart(0);
            bool clash = false;
            for (const Typed &t : out)
                if (start < t.location + t.length && t.location < start + match.capturedLength(0))
                    clash = true; // the first, longest pattern that matched there wins
            if (clash)
                continue;
            QList<double> parts;
            parts.reserve(match.lastCapturedIndex());
            for (int g = 1; g <= match.lastCapturedIndex(); ++g)
                parts.append(match.captured(g).toDouble());
            Typed t;
            t.location = int(start);
            t.length = int(match.capturedLength(0));
            t.text = match.captured(0);
            t.unitOnly = patterns.at(index).unitOnly;
            switch (index) {
            case 0: t.seconds = parts.value(0) * 3600 + parts.value(1) * 60 + parts.value(2) + parts.value(3) / rate; break;
            case 1: t.seconds = parts.value(0) * 3600 + parts.value(1) * 60 + parts.value(2); break;
            case 2: t.seconds = parts.value(0) * 60 + parts.value(1); break;
            default: t.seconds = parts.value(0); break;
            }
            out.append(t);
        }
    }
    std::stable_sort(out.begin(), out.end(), [](const Typed &a, const Typed &b) { return a.location < b.location; });
    return out;
}

bool isConnector(const QString &gap)
{
    static const QStringList words = QStringLiteral("and,to,-,–,—,through,until,till").split(QLatin1Char(','));
    return words.contains(gap);
}

QString gapText(const QString &text, qsizetype from, qsizetype to)
{
    return text.mid(from, to - from).toLower().trimmed();
}

} // namespace

QStringList FolderLabel::filesFor(const QString &request, bool only) const
{
    return (only || onlyDirect(request)) && !direct.isEmpty() ? direct : files;
}

QStringList mediaNames(const Project &p)
{
    QStringList out;
    for (const MediaAsset &asset : p.assets) {
        if (asset.name.isEmpty())
            continue;
        out << asset.name;
        const QString bare = QFileInfo(asset.name).completeBaseName();
        if (!bare.isEmpty() && bare != asset.name)
            out << bare;
    }
    return out;
}

QStringList mediaNameIds(const Project &p)
{
    const QStringList names = mediaNames(p);
    QStringList out;
    out.reserve(names.size());
    for (const QString &name : names) {
        for (const MediaAsset &asset : p.assets)
            if (asset.name == name || QFileInfo(asset.name).completeBaseName() == name) {
                out << asset.id;
                break;
            }
    }
    Q_ASSERT(out.size() == names.size());
    return out;
}

QList<MediaName> mediaAssets(const Project &p)
{
    QList<MediaName> out;
    for (const MediaAsset &asset : p.assets)
        if (!asset.name.isEmpty())
            out.append({asset.id, asset.name});
    return out;
}

QList<ClipLabel> clipLabels(const Project &p)
{
    // A video's own sound isn't listed apart from it (Mac clipLabels videoLinks).
    QSet<QString> videoLinks;
    for (const Clip &c : p.clips)
        if (c.kind != QLatin1String("audio") && c.linkId)
            videoLinks.insert(*c.linkId);
    QList<Clip> clips;
    for (const Clip &c : p.clips)
        if (!(c.kind == QLatin1String("audio") && c.linkId && videoLinks.contains(*c.linkId)))
            clips.append(c);
    std::stable_sort(clips.begin(), clips.end(), [&p](const Clip &a, const Clip &b) {
        return std::make_pair(a.start, trackOrderOf(p, a.trackId))
            < std::make_pair(b.start, trackOrderOf(p, b.trackId));
    });
    QHash<QString, int> seen;
    QList<ClipLabel> out;
    for (const Clip &c : clips) {
        QString base = clipBaseName(p, c);
        if (c.kind == QLatin1String("text") && base.size() > 24)
            base = base.left(22).trimmed() + QStringLiteral("…"); // a title's words, cut short
        const int n = seen.value(base.toLower(), 0) + 1;
        seen.insert(base.toLower(), n);
        ClipLabel label;
        label.id = c.id;
        label.name = n == 1 ? base : QStringLiteral("%1·%2").arg(base).arg(n);
        label.kind = c.kind;
        label.track = trackLabelOf(p, c.trackId);
        label.start = c.start;
        out.append(label);
    }
    return out;
}

QList<MarkerLabel> markerLabels(const Project &p)
{
    QList<MarkerLabel> out;
    QHash<QString, int> seen;
    for (const Marker &m : p.markers.value_or(QList<Marker>())) {
        const QString own = m.name.trimmed();
        const QString base = !own.isEmpty() ? own
                                            : (m.tint.isEmpty() ? QStringLiteral("Marker")
                                                                : m.tint.left(1).toUpper()
                                                                      + m.tint.mid(1) + QStringLiteral(" marker"));
        const int n = seen.value(base.toLower(), 0) + 1;
        seen.insert(base.toLower(), n);
        MarkerLabel label;
        label.id = m.id;
        label.name = n == 1 ? base : QStringLiteral("%1·%2").arg(base).arg(n);
        label.time = m.time;
        label.tint = m.tint;
        out.append(label);
    }
    return out;
}

// The directory of a file inside `root` ("Drone/Day 2"), empty when it is directly inside or not
// under the root at all (resolved file first; the saved path carries the file when offline).
QString dirUnderRoot(const QString &root, const MediaAsset &asset)
{
    const QString file = QDir::fromNativeSeparators(asset.resolvedPath.isEmpty() ? asset.path : asset.resolvedPath);
    const QString base = QDir::fromNativeSeparators(root);
    const QString prefix = base.endsWith(QLatin1Char('/')) ? base : base + QLatin1Char('/');
    if (file.isEmpty() || !file.startsWith(prefix, Qt::CaseInsensitive))
        return QString();
    const QString rel = file.mid(prefix.size());
    const qsizetype slash = rel.lastIndexOf(QLatin1Char('/'));
    return slash < 0 ? QString() : rel.left(slash);
}

QList<FolderLabel> folderLabels(const Project &p)
{
    // The linked folders of this port: their own roots (raw "folders") and, inside each one, the
    // subfolders the files actually sit in, walking up to the root (Mac folderLabels walks the tree).
    const QJsonArray defs = p.raw.value(QStringLiteral("folders")).toArray();
    if (defs.isEmpty())
        return {};
    struct Node {
        QString root;
        QString rel; // empty for the root itself
    };
    QList<Node> nodes;
    for (const QJsonValue &value : defs) {
        const QString root = QDir::cleanPath(value.toObject().value(QStringLiteral("path")).toString());
        if (root.isEmpty())
            continue;
        // Every folder holding a file and the folders above it, plus the root itself.
        QSet<QString> rels{QString()};
        for (const MediaAsset &asset : p.assets) {
            QString dir = dirUnderRoot(root, asset);
            if (dir.isEmpty())
                continue; // directly inside the root, or not under it
            QStringList chain;
            while (!dir.isEmpty()) {
                chain.prepend(dir);
                const qsizetype slash = dir.lastIndexOf(QLatin1Char('/'));
                if (slash < 0)
                    break;
                dir = dir.left(slash);
            }
            for (const QString &step : chain)
                rels.insert(step);
        }
        for (const QString &rel : rels)
            nodes.append({root, rel});
    }
    struct Formed {
        FolderLabel label;
        QString leaf;
    };
    QList<Formed> formed;
    for (const Node &node : nodes) {
        const QFileInfo info(node.root);
        const QString rootName = info.fileName().isEmpty() ? node.root : info.fileName();
        Formed f;
        f.leaf = node.rel.isEmpty() ? rootName : node.rel.section(QLatin1Char('/'), -1);
        f.label.rel = node.rel;
        f.label.path = node.rel.isEmpty() ? node.root : node.root + QLatin1Char('/') + node.rel;
        f.label.label = rootName;
        if (!node.rel.isEmpty())
            for (const QString &step : node.rel.split(QLatin1Char('/')))
                f.label.label += QStringLiteral(" / ") + step;
        for (const MediaAsset &asset : p.assets) {
            // dirUnderRoot returns empty both for a file directly inside the root and for one
            // outside it; tell them apart by the file's own path.
            const QString file = QDir::fromNativeSeparators(
                asset.resolvedPath.isEmpty() ? asset.path : asset.resolvedPath);
            const QString base = QDir::fromNativeSeparators(node.root);
            const QString prefix = base.endsWith(QLatin1Char('/')) ? base : base + QLatin1Char('/');
            if (file.isEmpty() || !file.startsWith(prefix, Qt::CaseInsensitive))
                continue;
            const QString dir = dirUnderRoot(node.root, asset);
            const bool under = node.rel.isEmpty()
                || dir.compare(node.rel, Qt::CaseInsensitive) == 0
                || dir.startsWith(node.rel + QLatin1Char('/'), Qt::CaseInsensitive);
            if (dir.isEmpty() ? !node.rel.isEmpty() : !under)
                continue;
            f.label.files.append(asset.id);
            if (dir.compare(node.rel, Qt::CaseInsensitive) == 0)
                f.label.direct.append(asset.id);
        }
        formed.append(f);
    }
    // Folders with nothing in them aren't offered; repeated names across the set keep the full form.
    QHash<QString, int> counts;
    for (const Formed &f : formed)
        if (!f.label.files.isEmpty())
            counts.insert(f.leaf.toLower(), counts.value(f.leaf.toLower(), 0) + 1);
    QList<FolderLabel> out;
    for (const Formed &f : formed) {
        if (f.label.files.isEmpty())
            continue;
        FolderLabel label = f.label;
        label.name = counts.value(f.leaf.toLower(), 0) > 1 ? label.label : f.leaf;
        out.append(label);
    }
    return out;
}

bool onlyDirect(const QString &request)
{
    QString t = request.toLower();
    t.replace(QLatin1Char('-'), QLatin1Char(' '));
    t.replace(QStringLiteral("sub folder"), QStringLiteral("subfolder"));
    static const QStringList phrases = QStringLiteral(
        "directly in,top level,only this folder,only the folder,only in this folder,only in the folder,"
        "just this folder,just the folder,just in this folder,only what's in,only whats in,"
        "not the subfolder,no subfolder,without subfolder,without the subfolder,exclude subfolder,"
        "excluding subfolder,excluding the subfolder,skip the subfolder,skip subfolder,ignore the subfolder,"
        "ignore subfolder,not subfolder,not in subfolder,not in the subfolder,"
        "not the folders inside,not in the folders inside,not the folders in,not from the folders inside,"
        "without the folders inside,ignore the folders inside,skip the folders inside,leave out the folders inside,"
        "not the nested,no nested,not nested").split(QLatin1Char(','));
    for (const QString &phrase : phrases)
        if (t.contains(phrase))
            return true;
    return false;
}

QList<Hit> find(const QString &text, const QList<MediaName> &media, const QList<ClipLabel> &clips,
                const QList<MarkerLabel> &markers, const QList<FolderLabel> &folders)
{
    if (!text.contains(QLatin1Char('@')))
        return {};
    struct Entry {
        QString name;
        Mention kind;
        QString id;
        QString path;
        bool only = false;
    };
    const auto byLength = [](const Entry &a, const Entry &b) { return a.name.size() > b.name.size(); };
    QList<Entry> names{
        {QStringLiteral("playhead"), Mention::Playhead, {}, {}, false},
        {QStringLiteral("selected"), Mention::Selected, {}, {}, false},
        {QStringLiteral("in-out"), Mention::Range, {}, {}, false},
    };
    for (const MediaName &m : media) {
        if (m.name.isEmpty())
            continue;
        names.append({m.name, Mention::MediaAsset, m.id, {}, false});
        const QString bare = QFileInfo(m.name).completeBaseName();
        if (!bare.isEmpty() && bare != m.name) // with and without its extension
            names.append({bare, Mention::MediaAsset, m.id, {}, false});
    }
    std::stable_sort(names.begin(), names.end(), byLength); // the longest name first
    QList<Entry> withMarkers = names;
    QList<Entry> allMarkers;
    for (const MarkerLabel &m : markers)
        if (!m.name.isEmpty())
            allMarkers.append({m.name, Mention::Marker, m.id, {}, false});
    // The markers after the other names, but a file of the same name wins: their order is what this
    // list says, files ahead of markers of the same length (Mac names + markerNames, re-sorted).
    QList<Entry> markerPool = allMarkers;
    std::stable_sort(markerPool.begin(), markerPool.end(), byLength);
    withMarkers += markerPool;
    std::stable_sort(withMarkers.begin(), withMarkers.end(), byLength);
    QList<Entry> mediaPool;
    std::copy_if(names.begin(), names.end(), std::back_inserter(mediaPool),
                 [](const Entry &e) { return e.kind == Mention::MediaAsset; });
    QList<Entry> clipPool;
    for (const ClipLabel &c : clips)
        if (!c.name.isEmpty())
            clipPool.append({c.name, Mention::Clip, c.id, {}, false});
    std::stable_sort(clipPool.begin(), clipPool.end(), byLength);
    QList<Entry> folderPool;
    for (const FolderLabel &f : folders) {
        if (f.name.isEmpty())
            continue;
        folderPool.append({f.name, Mention::Folder, {}, f.path, false});
        if (f.hasSubfolders())
            folderPool.append({f.name + QStringLiteral(":only"), Mention::Folder, {}, f.path, true});
    }
    std::stable_sort(folderPool.begin(), folderPool.end(), byLength);

    const qsizetype length = text.size();
    const auto wordChar = [](QChar c) { return c.isLetterOrNumber() || c == QLatin1Char('_'); };
    const auto begins = [&text](qsizetype at, const QString &word) {
        return at + word.size() <= text.size()
            && QStringView(text).sliced(at, word.size()).compare(QStringView(word), Qt::CaseInsensitive) == 0;
    };
    QList<Hit> out;
    qsizetype i = 0;
    while (true) {
        const qsizetype at = text.indexOf(QLatin1Char('@'), i);
        if (at < 0)
            break;
        i = at + 1;
        // Not the middle of an address ("me@example.com").
        if (at > 0 && wordChar(text.at(at - 1)))
            continue;
        // "@media:name" is "@name" written like the list browses to it; the prefixes say the kind.
        QList<Entry> pool = withMarkers;
        qsizetype from = i;
        if (begins(from, QStringLiteral("marker:"))) {
            from += 7;
            pool = markerPool;
        } else if (begins(from, QStringLiteral("media:"))) {
            from += 6;
            pool = mediaPool;
        } else if (begins(from, QStringLiteral("clip:"))) {
            from += 5;
            pool = clipPool;
        } else if (begins(from, QStringLiteral("folder:"))) {
            from += 7;
            pool = folderPool;
        }
        for (const Entry &e : pool) {
            if (from + e.name.size() > length || !begins(from, e.name))
                continue;
            // The whole name: "@intro" isn't "@introduction".
            if (from + e.name.size() < length && wordChar(text.at(from + e.name.size())))
                continue;
            Hit hit;
            hit.location = int(at);
            hit.length = int(from + e.name.size() - at);
            hit.kind = e.kind;
            hit.id = e.id;
            hit.path = e.path;
            hit.only = e.only;
            out.append(hit);
            i = from + e.name.size();
            break;
        }
    }
    return out;
}

QString plain(const QString &text, const QList<MediaName> &media, const QList<ClipLabel> &clips,
              const QList<MarkerLabel> &markers, const QList<FolderLabel> &folders)
{
    QList<Hit> hits = find(text, media, clips, markers, folders);
    if (hits.isEmpty())
        return text;
    // Replaced from the end, so the offsets of the earlier ones stay.
    QString out;
    qsizetype cut = text.size();
    for (auto it = hits.rbegin(); it != hits.rend(); ++it) {
        const Hit &hit = *it;
        QString words;
        switch (hit.kind) {
        case Mention::Playhead: words = QStringLiteral("the playhead"); break;
        case Mention::Selected: words = QStringLiteral("the selected clips"); break;
        case Mention::Range: words = QStringLiteral("the marked range"); break;
        case Mention::MediaAsset: {
            for (const MediaName &m : media)
                if (m.id == hit.id) {
                    words = m.name;
                    break;
                }
            if (words.isEmpty())
                words = text.mid(hit.location, hit.length);
            break;
        }
        case Mention::Clip:
            words = QStringLiteral("the clip ");
            for (const ClipLabel &c : clips)
                if (c.id == hit.id) {
                    words += c.name;
                    break;
                }
            break;
        case Mention::Marker:
            for (const MarkerLabel &m : markers)
                if (m.id == hit.id) {
                    words = clock(m.time);
                    break;
                }
            if (words.isEmpty())
                words = text.mid(hit.location, hit.length);
            break;
        case Mention::Folder: {
            for (const FolderLabel &f : folders)
                if (f.path == hit.path) {
                    const QStringList list = f.filesFor(text, hit.only);
                    QStringList names;
                    for (const QString &id : list) {
                        for (const MediaName &m : media)
                            if (m.id == id) {
                                names << m.name;
                                break;
                            }
                    }
                    words = QStringLiteral("the files %1in the folder %2 (%3%4)")
                                .arg(hit.only ? QStringLiteral("directly ") : QString())
                                .arg(f.label)
                                .arg(names.mid(0, 20).join(QStringLiteral(", ")))
                                .arg(names.size() > 20
                                         ? QStringLiteral(", and %1 more").arg(names.size() - 20)
                                         : QString());
                    break;
                }
            if (words.isEmpty())
                words = text.mid(hit.location, hit.length);
            break;
        }
        }
        out.prepend(text.mid(hit.location + hit.length, cut - hit.location - hit.length));
        out.replace(0, 0, words);
        cut = hit.location;
    }
    out.prepend(text.left(cut));
    return out;
}

QString clock(double seconds)
{
    const double t = std::max(0.0, std::round(seconds * 100.0) / 100.0);
    const int hours = int(t) / 3600;
    const int minutes = int(t) % 3600 / 60;
    QString secondsText = QString::number(std::fmod(t, 60.0), 'f', 2).rightJustified(5, QLatin1Char('0'));
    while (secondsText.endsWith(QLatin1Char('0')))
        secondsText.chop(1);
    if (secondsText.endsWith(QLatin1Char('.')))
        secondsText.chop(1);
    return hours > 0 ? QStringLiteral("%1:%2:%3").arg(hours).arg(minutes, 2, 10, QLatin1Char('0')).arg(secondsText)
                     : QStringLiteral("%1:%2").arg(minutes).arg(secondsText);
}

QString markersAsTimes(const QString &text, const Project &p)
{
    const QList<MarkerLabel> marks = markerLabels(p);
    if (marks.isEmpty())
        return text;
    const QList<Hit> hits = find(text, mediaAssets(p), {}, marks);
    if (hits.isEmpty())
        return text;
    QString out;
    qsizetype cut = text.size();
    for (auto it = hits.rbegin(); it != hits.rend(); ++it) {
        if (it->kind != Mention::Marker)
            continue;
        for (const MarkerLabel &m : marks)
            if (m.id == it->id) {
                out.prepend(text.mid(it->location + it->length, cut - it->location - it->length));
                out.prepend(clock(m.time));
                cut = it->location;
                break;
            }
    }
    out.prepend(text.left(cut));
    return out;
}

QList<Typed> times(const QString &text, double fps)
{
    return typedTimesSorted(text, fps);
}

std::optional<Span> spanOf(const QString &text, double fps)
{
    const QList<Typed> found = typedTimesSorted(text, fps);
    for (qsizetype i = 0; i + 1 < found.size(); ++i) {
        const Typed &a = found.at(i);
        const Typed &b = found.at(i + 1);
        const qsizetype gapStart = a.location + a.length;
        const QString gap = gapText(text, gapStart, b.location);
        if (!isConnector(gap))
            continue;
        const QString before = gapText(text, std::max<qsizetype>(0, a.location - 12), a.location);
        const bool between = before.endsWith(QStringLiteral("between"));
        const bool introduced = between || before.endsWith(QStringLiteral("from"));
        // Without "between" or "from", only two clock times ("0:05 to 0:06") make a span.
        if (!(introduced || (!a.unitOnly && !b.unitOnly)) || !(b.seconds > a.seconds))
            continue;
        const qsizetype head = introduced ? (between ? qsizetype(7) : qsizetype(4)) : qsizetype(0);
        const qsizetype from = std::max<qsizetype>(0, a.location - head);
        Span span;
        span.start = a.seconds;
        span.end = b.seconds;
        span.text = text.mid(from, b.location + b.length - from);
        return span;
    }
    return std::nullopt;
}

} // namespace moga::mentions
