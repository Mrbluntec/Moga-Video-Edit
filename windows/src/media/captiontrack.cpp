#include "captiontrack.h"

#include "timeline.h"

#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QRegularExpression>

#include <algorithm>
#include <cmath>
#include <limits>

namespace moga::captions {
namespace {

constexpr int kMaxChars = 26;
constexpr double kMaxSeconds = 2.6;
constexpr double kPause = 0.5;

const QString kTrack = QStringLiteral("captions");
const QString kFixes = QStringLiteral("captionFixes");
const QString kFlag = QStringLiteral("captioned");

QColor colorFrom(const QJsonValue &v, const QColor &fallback)
{
    if (!v.isObject())
        return fallback;
    const QJsonObject o = v.toObject();
    const auto c = [&o](const char *k) { return float(std::clamp(o.value(QLatin1String(k)).toDouble(1), 0.0, 1.0)); };
    return QColor::fromRgbF(c("r"), c("g"), c("b"), c("a"));
}

QJsonObject colorTo(const QColor &c)
{
    return {{"r", c.redF()}, {"g", c.greenF()}, {"b", c.blueF()}, {"a", c.alphaF()}};
}

QHash<QString, QList<Fix>> fixes(const Project &p)
{
    QHash<QString, QList<Fix>> out;
    const QJsonArray all = p.raw.value(kFixes).toArray();
    for (qsizetype i = 0; i + 1 < all.size(); i += 2) {
        QList<Fix> list;
        for (const QJsonValue &v : all.at(i + 1).toArray()) {
            const QJsonObject o = v.toObject();
            list << Fix{o.value("start").toDouble(), o.value("text").toString(), o.value("merged").toBool()};
        }
        out.insert(all.at(i).toString().toUpper(), list);
    }
    return out;
}

void writeFixes(Project &p, const QHash<QString, QList<Fix>> &all)
{
    QStringList ids = all.keys();
    ids.sort();
    QJsonArray out;
    for (const QString &id : std::as_const(ids)) {
        QJsonArray list;
        for (const Fix &f : all.value(id)) {
            QJsonObject o{{"start", f.start}, {"text", f.text}};
            if (f.merged)
                o.insert("merged", true);
            list.append(o);
        }
        if (list.isEmpty())
            continue;
        out.append(id);
        out.append(list);
    }
    if (out.isEmpty())
        p.raw.remove(kFixes);
    else
        p.raw.insert(kFixes, out);
}

bool isCaptioned(const Clip &c) { return c.raw.value(kFlag).toBool(); }

bool soundClip(const Clip &c) { return c.kind == QLatin1String("audio") && timeline::playsSource(c); }

// A clip and what is linked to it.
QSet<QString> linkedIds(const Composition &comp, const QSet<QString> &ids)
{
    QSet<QString> links, out = ids;
    for (const Clip &c : comp.clips)
        if (ids.contains(c.id) && c.linkId)
            links.insert(*c.linkId);
    for (const Clip &c : comp.clips)
        if (c.linkId && links.contains(*c.linkId))
            out.insert(c.id);
    return out;
}

// A run of talking cut into as few even phrases as keep each short.
QList<QList<Word>> phrases(const QList<Word> &run)
{
    QList<int> ends;
    int total = 0;
    for (qsizetype i = 0; i < run.size(); ++i) {
        total += int(run.at(i).text.size()) + (i > 0 ? 1 : 0);
        ends << total;
    }
    const int byChars = int(std::ceil(double(total) / kMaxChars));
    const int byTime = int(std::ceil((run.last().end - run.first().start) / kMaxSeconds));
    const int count = int(run.size());
    const int n = std::min(count, std::max({1, byChars, byTime}));
    if (n <= 1)
        return {run};
    QList<int> cuts;
    int from = 0;
    for (int k = 1; k < n; ++k) {
        const double target = double(total) * k / n;
        int best = -1;
        double bestScore = std::numeric_limits<double>::infinity();
        for (int i = from; i <= count - (n - k) - 1; ++i) {
            if (run.at(i).source == run.at(i + 1).source)
                continue; // never inside one retyped word's new words
            double score = std::abs(ends.at(i) - target);
            if (run.at(i).text.endsWith(QLatin1Char(',')))
                score -= 6;
            if (score < bestScore) {
                bestScore = score;
                best = i;
            }
        }
        if (best < 0)
            break;
        cuts << best;
        from = best + 1;
        if (from > count - 1)
            break;
    }
    cuts << count - 1;
    QList<QList<Word>> out;
    int start = 0;
    for (const int c : std::as_const(cuts)) {
        out << run.mid(start, c - start + 1);
        start = c + 1;
    }
    return out;
}

QList<Block> clipBlocks(const Clip &clip, const QString &assetId, const QList<Transcript::Word> &words,
                        const QList<Fix> &fixList)
{
    const double s0 = clip.sourceStart;
    const double s1 = clip.raw.value("ramp").isObject() ? timeline::sourceTime(clip, clip.end())
                                                        : s0 + clip.duration * clip.speed;
    const auto at = [&](double s) {
        return std::min(clip.end(), std::max(clip.start, clip.start + timeline::timelineSpan(clip, s0, s)));
    };

    // The words heard in the clip (most of the word inside it), on the timeline, with any fixes.
    QList<Word> entries;
    std::optional<double> previous;
    for (const Transcript::Word &w : words) {
        const double mid = (w.start + w.end) / 2;
        if (mid < s0 || mid >= s1)
            continue;
        const std::optional<double> before = previous;
        previous = w.start;
        const Fix *fix = nullptr;
        for (const Fix &f : fixList)
            if (std::abs(f.start - w.start) < 0.0005)
                fix = &f;
        const double a = at(std::max(w.start, s0)), b = at(std::min(w.end, s1));
        if (fix && fix->merged) {
            if (before && !entries.isEmpty() && entries.last().covers.last() == *before) {
                entries.last().end = std::max(entries.last().end, b);
                entries.last().covers << w.start;
            }
            continue;
        }
        const QString text = fix ? fix->text : w.text;
        if (text.trimmed().isEmpty() || b <= a)
            continue;
        entries << Word{a, b, text, w.start, {w.start}};
    }
    // A retyped word with several words in it: they share its time, by length.
    static const QRegularExpression spaces(QStringLiteral("\\s+"));
    QList<Word> heard;
    for (const Word &e : std::as_const(entries)) {
        const QStringList parts = e.text.split(spaces, Qt::SkipEmptyParts);
        if (parts.size() <= 1) {
            heard << e;
            continue;
        }
        double total = 0;
        for (const QString &part : parts)
            total += double(part.size() + 1);
        double t = e.start;
        for (const QString &part : parts) {
            const double d = (e.end - e.start) * double(part.size() + 1) / total;
            heard << Word{t, t + d, part, e.source, e.covers};
            t += d;
        }
    }
    QList<QList<Word>> runs;
    for (const Word &w : std::as_const(heard)) {
        bool joins = false;
        if (!runs.isEmpty()) {
            const Word &last = runs.last().last();
            joins = w.start - last.end < kPause
                && !(last.text.endsWith('.') || last.text.endsWith('?') || last.text.endsWith('!'));
        }
        if (joins)
            runs.last() << w;
        else
            runs << QList<Word>{w};
    }
    QList<QList<Word>> groups;
    for (const QList<Word> &run : std::as_const(runs))
        groups << phrases(run);

    QList<Block> out;
    for (qsizetype i = 0; i < groups.size(); ++i) {
        const Word &first = groups.at(i).first();
        const Word &last = groups.at(i).last();
        // Held a moment after the last word, never into the next caption or past the clip.
        const double next = i + 1 < groups.size() ? groups.at(i + 1).first().start : clip.end();
        const double end = std::min({next, clip.end(), std::max(last.end + 0.25, first.start + 0.6)});
        out << Block{QStringLiteral("%1@%2").arg(clip.id).arg(qint64(first.source * 1000)), clip.id, assetId,
                     first.start, std::max(end, last.end), groups.at(i)};
    }
    return out;
}

} // namespace

QString Block::text() const
{
    QStringList out;
    for (const Word &w : words)
        out << w.text;
    return out.join(QLatin1Char(' '));
}

QList<double> Block::covered() const
{
    QList<double> out;
    for (const Word &w : words)
        for (const double c : w.covers)
            if (!out.contains(c))
                out << c;
    return out;
}

bool hasTrack(const Project &p) { return p.raw.value(kTrack).isObject(); }
bool hidden(const Project &p) { return p.raw.value(kTrack).toObject().value("hidden").toBool(); }

Style style(const Project &p)
{
    const QJsonObject o = p.raw.value(kTrack).toObject().value("style").toObject();
    Style s;
    s.size = std::clamp(o.value("size").toDouble(s.size), 28.0, 140.0);
    s.y = std::clamp(o.value("y").toDouble(s.y), 0.0, 1.0);
    s.highlight = o.value("highlight").toBool(s.highlight);
    s.textColor = colorFrom(o.value("textColor"), s.textColor);
    s.highlightColor = colorFrom(o.value("highlightColor"), s.highlightColor);
    s.outline = o.value("outline").toBool(s.outline);
    s.outlineColor = colorFrom(o.value("outlineColor"), s.outlineColor);
    return s;
}

void setStyle(Project &p, const Style &s)
{
    if (!hasTrack(p))
        return;
    QJsonObject track = p.raw.value(kTrack).toObject();
    QJsonObject o = track.value("style").toObject();
    o.insert("size", std::clamp(s.size, 28.0, 140.0));
    o.insert("y", std::clamp(s.y, 0.0, 1.0));
    o.insert("highlight", s.highlight);
    o.insert("textColor", colorTo(s.textColor));
    o.insert("highlightColor", colorTo(s.highlightColor));
    o.insert("outline", s.outline);
    o.insert("outlineColor", colorTo(s.outlineColor));
    track.insert("style", o);
    p.raw.insert(kTrack, track);
}

void setHidden(Project &p, bool value)
{
    if (!hasTrack(p))
        return;
    QJsonObject track = p.raw.value(kTrack).toObject();
    track.insert("hidden", value);
    p.raw.insert(kTrack, track);
}

QList<Clip> captionedClips(const Project &p, const Composition &comp)
{
    QList<Clip> out;
    if (!hasTrack(p))
        return out;
    for (const Clip &c : comp.clips)
        if (isCaptioned(c) && soundClip(c) && !timeline::isReversed(c))
            out << c;
    return out;
}

QSet<QString> targets(const Composition &comp, const QSet<QString> &picked)
{
    const QSet<QString> group = linkedIds(comp, picked);
    QSet<QString> out;
    for (const Clip &c : comp.clips)
        if (group.contains(c.id) && soundClip(c))
            out.insert(c.id);
    return out;
}

QSet<QString> defaultTargets(const Project &p, const Composition &comp)
{
    QSet<QString> voices;
    for (const Track &t : comp.audioTracks)
        if (t.duckUnder)
            voices.insert(*t.duckUnder);
    QSet<QString> out;
    for (const Clip &c : comp.clips) {
        const MediaAsset *a = c.assetId ? p.asset(*c.assetId) : nullptr;
        if (soundClip(c) && a && (a->kind == QLatin1String("video") || voices.contains(c.trackId)))
            out.insert(c.id);
    }
    return out;
}

void add(Project &p, const QSet<QString> &ids)
{
    bool any = false;
    for (Clip &c : p.clips)
        if (ids.contains(c.id) && soundClip(c)) {
            c.raw.insert(kFlag, true);
            any = true;
        }
    if (any && !hasTrack(p)) {
        p.raw.insert(kTrack, QJsonObject{{"hidden", false}});
        setStyle(p, Style{});
    }
}

void removeTrack(Project &p)
{
    p.raw.remove(kTrack);
    p.raw.remove(kFixes);
    const auto clear = [](QList<Clip> &clips) {
        for (Clip &c : clips)
            c.raw.remove(kFlag);
    };
    clear(p.clips);
    if (p.compositions)
        for (Composition &c : *p.compositions)
            clear(c.clips);
    if (p.mainCompSnapshot)
        clear(p.mainCompSnapshot->clips);
}

void remove(Project &p, const QSet<QString> &ids)
{
    for (Clip &c : p.clips)
        if (ids.contains(c.id))
            c.raw.remove(kFlag);
    QSet<QString> still;
    const auto scan = [&still](const QList<Clip> &clips) {
        for (const Clip &c : clips)
            if (isCaptioned(c) && c.assetId)
                still.insert(c.assetId->toUpper());
    };
    scan(p.clips);
    if (p.compositions)
        for (const Composition &c : std::as_const(*p.compositions))
            if (p.activeCompId != c.id)
                scan(c.clips);
    if (p.activeCompId && p.mainCompSnapshot)
        scan(p.mainCompSnapshot->clips);
    if (still.isEmpty())
        return removeTrack(p);
    QHash<QString, QList<Fix>> all = fixes(p);
    for (const QString &id : all.keys())
        if (!still.contains(id))
            all.remove(id);
    writeFixes(p, all);
}

void setText(Project &p, const Block &block, const QString &text)
{
    static const QRegularExpression spaces(QStringLiteral("\\s+"));
    const QStringList words = text.split(spaces, Qt::SkipEmptyParts);
    const QList<double> said = block.covered();
    QHash<QString, QList<Fix>> all = fixes(p);
    QList<Fix> list = all.value(block.assetId.toUpper());
    const auto set = [&list](double source, const QString &t, bool merged = false) {
        list.removeIf([&](const Fix &f) { return std::abs(f.start - source) < 0.0005; });
        list << Fix{source, t, merged};
    };
    if (words.isEmpty()) {
        for (const double source : said)
            set(source, {});
    } else if (words.size() == said.size()) {
        for (qsizetype i = 0; i < said.size(); ++i)
            set(said.at(i), words.at(i));
    } else {
        for (qsizetype i = 0; i < said.size(); ++i)
            set(said.at(i), i == 0 ? words.join(QLatin1Char(' ')) : QString(), i > 0);
    }
    std::sort(list.begin(), list.end(), [](const Fix &a, const Fix &b) { return a.start < b.start; });
    all.insert(block.assetId.toUpper(), list);
    writeFixes(p, all);
}

QList<Block> blocks(const Project &p, const Composition &comp, const Lookup &lookup)
{
    QList<Block> out;
    const QList<Clip> clips = captionedClips(p, comp);
    if (clips.isEmpty())
        return out;
    const QHash<QString, QList<Fix>> all = fixes(p);
    for (const Clip &clip : clips) {
        const MediaAsset *asset = clip.assetId ? p.asset(*clip.assetId) : nullptr;
        if (!asset)
            continue;
        const auto script = lookup(*asset);
        if (!script || script->words.isEmpty())
            continue;
        out << clipBlocks(clip, asset->id, script->words, all.value(asset->id.toUpper()));
    }
    std::stable_sort(out.begin(), out.end(), [](const Block &a, const Block &b) { return a.start < b.start; });
    // Overlapping speech: each caption gives way to the next.
    for (qsizetype i = 0; i + 1 < out.size(); ++i)
        if (out.at(i).end > out.at(i + 1).start)
            out[i].end = std::max(out.at(i).start + 0.05, out.at(i + 1).start);
    return out;
}

QList<Block> blocks(const Project &p, const Composition &comp)
{
    return blocks(p, comp, [](const MediaAsset &a) { return transcripts::find(a); });
}

} // namespace moga::captions
