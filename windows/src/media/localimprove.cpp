#include "localimprove.h"

// Port of MogaVideoEdit/Magic/LocalImprover.swift (the "improve" branch of local Magic), measured
// against the Mac's behaviour: repeats and the weakest shots out, long shots trimmed to their best
// moment, every cut on a beat with a song, the gaps closed, one look, exposure evened out, and the
// sound (music faded to fit, the clips' own sound under it, and short sound effects on the cuts).
// Faces and Apple's aesthetics score have no equivalent here and are not measured; the scorer keeps
// the shapes of a sample that AutoPlanner.scorer has without them, as the rest of this engine already
// does (media/autoplan.cpp). The Mac speed and audio-levelling recipe branches are not ported: they
// come from a request reading that the local flow here has no reader for.

#include "adjustments.h"
#include "editops.h"
#include "editsession.h"

#include <QSet>
#include <algorithm>
#include <cmath>
#include <iterator>
#include <limits>

namespace moga::localimprove {

namespace {

using editops::clampFades;
using editops::indexOfClip;
using editops::isLocked;
using editops::linked;
using editops::newId;
using editops::resolveOverlaps;
using editops::snapFrame;
using editops::sourceLength;
using editops::sourceLimit;
using editops::trimHead;
using editops::trimTail;
using editops::unlocked;

constexpr double kEps = 1e-6;

QString plural(qsizetype n, QString one, QString many) { return n == 1 ? one : many; }

double percentile(QList<double> values, double p)
{
    if (values.isEmpty())
        return 0;
    std::sort(values.begin(), values.end());
    return values.at(qsizetype(std::min<qsizetype>(values.size() - 1, qsizetype(double(values.size() - 1) * p))));
}

// Video and photo clips that make up the cut (not titles, solids or 3D cameras).
bool isShot(const Clip &c)
{
    return (c.kind == QLatin1String("video") || c.kind == QLatin1String("image"))
        && c.assetId && !c.assetId->isEmpty();
}

std::pair<double, double> sourceRange(const Clip &c) { return {c.sourceStart, c.sourceStart + sourceLength(c)}; }

// How good a frame sample is, measured against all the footage the improve considers.
struct Score {
    bool plain = true; // nothing measurable: every sample is worth 0.5 (an unanalysed file)

    double operator()(const analyze::Sample &s) const
    {
        if (plain)
            return 0.5;
        const double sharp =
            std::clamp((std::log1p(std::max(0.0, s.sharpness)) - s10) / std::max(s90 - s10, 1e-12), 0.0, 1.0);
        const double exposure = 1 - std::min(1.0, std::abs(s.luma - 0.45) / 0.38);
        const double color = std::min(1.0, s.color / c90);
        double q = 0.36 * sharp + 0.2 * exposure + 0.14 * color + 0.12;
        const double moving = s.motion / m90;
        if (moving > 1.1)
            q -= std::min(0.3, (moving - 1.1) * 0.3);
        return q;
    }

    double s10 = 0, s90 = 0, m90 = 0, c90 = 0;
};

Score makeScorer(const QHash<QString, analyze::ClipAnalysis> &analyses, const QList<Clip> &shots)
{
    QList<double> sharp, motion, color;
    for (const Clip &c : shots) {
        if (!c.assetId)
            continue;
        const auto it = analyses.constFind(*c.assetId);
        if (it == analyses.cend())
            continue;
        for (const analyze::Sample &s : std::as_const(it->samples)) {
            sharp << std::log1p(std::max(0.0, s.sharpness));
            motion << s.motion;
            color << s.color;
        }
    }
    Score score;
    if (sharp.isEmpty())
        return score;
    score.plain = false;
    score.s10 = percentile(sharp, 0.1);
    score.s90 = std::max(percentile(sharp, 0.9), score.s10 + 1e-6);
    score.m90 = std::max(percentile(motion, 0.9), 0.02);
    score.c90 = std::max(percentile(color, 0.9), 0.05);
    return score;
}

// The project and the measurements the planner consults (Mac plan(project:analyses:...) context).
struct Context {
    const Project &project;
    const QHash<QString, analyze::ClipAnalysis> &analyses;
    const Score &score;

    double shotScore(const Clip &c) const
    {
        if (!c.assetId)
            return 0.5;
        const auto it = analyses.constFind(*c.assetId);
        if (it == analyses.cend())
            return 0.5;
        const auto [from, to] = sourceRange(c);
        double sum = 0;
        int count = 0;
        for (const analyze::Sample &s : std::as_const(it->samples))
            // A photo is judged by all of it; a video by the part it plays.
            if (c.kind == QLatin1String("image") || (s.time >= from - kEps && s.time <= to + kEps)) {
                sum += score(s);
                ++count;
            }
        return count ? sum / double(count) : 0.5;
    }

    // The best window of `length` (timeline seconds) inside a shot's current part of its file.
    // nullopt: nothing measurable, so the shot is not re-timed, only re-placed when it must be.
    std::optional<std::pair<double, double>> best(const Clip &c, double length) const
    {
        if (c.kind != QLatin1String("video") || !c.assetId)
            return std::nullopt;
        const auto it = analyses.constFind(*c.assetId);
        if (it == analyses.cend() || it->samples.isEmpty())
            return std::nullopt;
        const auto [from, to] = sourceRange(c);
        const double span = length * c.speed;
        double bestStart = c.sourceStart;
        double bestScore = -std::numeric_limits<double>::infinity();
        for (double s = from; s + span <= to + kEps; s += 0.1) {
            double sum = 0, worst = std::numeric_limits<double>::infinity();
            int count = 0;
            for (const analyze::Sample &sample : std::as_const(it->samples))
                if (sample.time >= s && sample.time <= s + span) {
                    sum += score(sample);
                    worst = std::min(worst, score(sample));
                    ++count;
                }
            if (!count)
                continue;
            // The average, held down by the worst moment in it.
            const double v = sum / double(count) * 0.75 + worst * 0.25;
            if (v > bestScore) {
                bestScore = v;
                bestStart = s;
            }
        }
        if (!std::isfinite(bestScore))
            return std::nullopt;
        return std::make_pair(bestStart, bestScore);
    }

    // How long a shot could run from its start to the end of its file, at the clip's speed.
    double fileLength(const Clip &c) const
    {
        if (c.kind == QLatin1String("image"))
            return 30;
        const MediaAsset *a = c.assetId ? project.asset(*c.assetId) : nullptr;
        return std::max(c.duration, (a ? a->duration : c.duration) / std::max(0.01, c.speed));
    }

    double sourceRoom(const Clip &c) const
    {
        const auto limit = sourceLimit(project, c);
        if (!limit)
            return c.duration;
        return std::max(c.duration, (*limit - c.sourceStart) / std::max(0.01, c.speed));
    }
};

double paced(const Clip &c, Recipe::Pace pace, bool focused)
{
    switch (pace) {
    case Recipe::Pace::Calm:
        return c.duration > 6 ? std::max(4.0, c.duration * 0.8) : c.duration;
    case Recipe::Pace::Fast:
        return c.duration > 2 ? std::max(1.2, std::min(2.5, c.duration * 0.5)) : c.duration;
    case Recipe::Pace::Unchanged:
        if (focused)
            return c.duration;
        return c.duration > 3.5
            ? std::min(c.duration, std::max(2.5, std::min(4.5, c.duration * 0.6)))
            : c.duration;
    }
    return c.duration;
}

bool gradeNeutral(const QJsonObject &grade)
{
    static const QStringList wheels{"shadowsLevel", "midtonesLevel", "highlightsLevel"};
    for (auto it = grade.begin(); it != grade.end(); ++it) {
        const QString &key = it.key();
        if (key == QLatin1String("off")) {
            if (it.value().toBool())
                return false;
        } else if (key == QLatin1String("lookIntensity")) {
            if (it.value().toDouble() != 1)
                return false;
        } else if (key == QLatin1String("exposure") || key == QLatin1String("contrast")
                   || key == QLatin1String("saturation") || key == QLatin1String("temperature")
                   || key == QLatin1String("tint") || wheels.contains(key) || key.endsWith(QLatin1String(".x"))
                   || key.endsWith(QLatin1String(".y"))) {
            if (it.value().toDouble() != 0)
                return false;
        } else {
            return false; // a key this simple check does not know means the grade is doing something
        }
    }
    return true;
}

// Sound effects are library sound files under 10 seconds (LocalBrain.soundEffects).
QList<MediaAsset> soundEffectsIn(const Project &p)
{
    QList<MediaAsset> out;
    for (const MediaAsset &a : p.assets)
        if (a.kind == QLatin1String("audio") && a.duration > 0.05 && a.duration < 10)
            out << a;
    return out;
}

// Library names of the assets a recipe named, in the order the summary reads.
QStringList assetNames(const Project &p, const QSet<QString> &ids)
{
    QStringList out;
    for (const QString &id : ids)
        if (const MediaAsset *a = p.asset(id); a)
            out << a->name;
    return out;
}

} // namespace

std::optional<Outcome> plan(const Project &p, const QHash<QString, analyze::ClipAnalysis> &analyses,
                            const std::optional<analyze::MusicAnalysis> &music, const Recipe &recipe)
{
    // The main picture track: the lowest video track with shots on it.
    QString trackId;
    for (const Track &t : p.videoTracks)
        if (std::any_of(p.clips.cbegin(), p.clips.cend(),
                        [&](const Clip &c) { return c.trackId == t.id && isShot(c); })) {
            trackId = t.id;
            break;
        }
    if (trackId.isEmpty() || isLocked(p, trackId))
        return std::nullopt;
    QList<Clip> shots;
    for (const Clip &c : p.clips)
        if (c.trackId == trackId && isShot(c))
            shots << c;
    if (shots.isEmpty())
        return std::nullopt;
    std::stable_sort(shots.begin(), shots.end(), [](const Clip &a, const Clip &b) { return a.start < b.start; });

    const Score score = makeScorer(analyses, shots);
    const Context ctx{p, analyses, score};
    const double fps = std::max(p.fps, 1.0);
    const auto frames = [&](double t) { return snapFrame(p, t); };
    const bool focused = recipe.focused();
    const auto shotIds = [&](const Clip &c) {
        const QSet<QString> group = unlocked(p, linked(p, QSet<QString>{c.id}));
        return QStringList{group.cbegin(), group.cend()};
    };

    Outcome outcome;
    outcome.focused = focused;
    outcome.plan.steps.reserve(shots.size() * 2 + 12);
    const auto add = [&](Step::Kind kind) {
        Step step;
        step.kind = kind;
        outcome.plan.steps << step;
        return &outcome.plan.steps.last();
    };

    // 0. Media they named: only those, or not those. Such a request is done on its own: nothing else
    // unasked (no repeats or weak shots out, no trimming, no look), just the gaps closed.
    QList<Clip> keep = shots;
    QList<Clip> dropped;
    int named = 0;
    if (!recipe.keepOnly.isEmpty()) {
        for (qsizetype i = keep.size() - 1; i >= 0; --i)
            if (!keep.at(i).assetId || !recipe.keepOnly.contains(*keep.at(i).assetId)) {
                dropped << keep.takeAt(i);
                ++named;
            }
    }
    if (!recipe.takeOut.isEmpty()) {
        for (qsizetype i = keep.size() - 1; i >= 0; --i)
            if (keep.at(i).assetId && recipe.takeOut.contains(*keep.at(i).assetId)) {
                dropped << keep.takeAt(i);
                ++named;
            }
    }
    if (keep.isEmpty())
        return std::nullopt;

    // 1. Repeats: the same file, mostly the same part. Keep the better-scoring one.
    if (!focused) {
        qsizetype i = 0;
        while (i < keep.size()) {
            qsizetype j = i + 1;
            while (j < keep.size()) {
                const Clip &a = keep.at(i);
                const Clip &b = keep.at(j);
                if (a.assetId && a.assetId == b.assetId && a.kind == b.kind) {
                    const auto [aFrom, aTo] = sourceRange(a);
                    const auto [bFrom, bTo] = sourceRange(b);
                    const double overlap = std::max(0.0, std::min(aTo, bTo) - std::max(aFrom, bFrom));
                    const double shorter = std::max(0.01, std::min(aTo - aFrom, bTo - bFrom));
                    if (a.kind == QLatin1String("image") || overlap / shorter > 0.5) {
                        if (ctx.shotScore(b) > ctx.shotScore(a)) {
                            dropped << a;
                            keep[i] = b;
                            keep.removeAt(j);
                            continue;
                        }
                        dropped << b;
                        keep.removeAt(j);
                        continue;
                    }
                }
                ++j;
            }
            ++i;
        }
    }
    const int repeats = int(dropped.size()) - named;

    // 2. The weakest shots, when there are enough to spare: at most a quarter, never below four.
    if (keep.size() > 4 && !focused) {
        QList<double> scores;
        for (const Clip &c : std::as_const(keep))
            scores << ctx.shotScore(c);
        const double floor = percentile(scores, 0.15) - 0.05;
        QList<qsizetype> weak;
        for (qsizetype i = 0; i < keep.size(); ++i)
            if (scores.at(i) < floor)
                weak << i;
        std::stable_sort(weak.begin(), weak.end(),
                         [&](qsizetype a, qsizetype b) { return scores.at(a) < scores.at(b); });
        const qsizetype canDrop =
            std::min<qsizetype>(weak.size(), std::min<qsizetype>(keep.size() / 4, keep.size() - 4));
        QSet<QString> gone;
        for (qsizetype i = 0; i < canDrop; ++i)
            gone.insert(keep.at(weak.at(i)).id);
        QList<Clip> survivors;
        for (const Clip &c : std::as_const(keep)) {
            if (gone.contains(c.id))
                dropped << c;
            else
                survivors << c;
        }
        keep = survivors;
    }
    // Back in timeline order (keeping the better of a repeat can swap which one stays).
    std::stable_sort(keep.begin(), keep.end(), [](const Clip &a, const Clip &b) { return a.start < b.start; });

    // 3. How long each shot plays, never longer than now: long ones come down to about their best 60%
    // (calm keeps more, fast keeps less).
    QHash<QString, double> planned;
    for (const Clip &c : std::as_const(keep))
        planned.insert(c.id, paced(c, recipe.pace, focused));
    const auto wanted = [&](const Clip &c) { return planned.value(c.id, paced(c, recipe.pace, focused)); };
    bool growing = false;
    if (recipe.seconds.has_value()) {
        const double target = *recipe.seconds;
        double pacedTotal = 0;
        for (const Clip &c : std::as_const(keep))
            pacedTotal += planned.value(c.id);
        while (pacedTotal * 0.6 > target && keep.size() > 2) {
            qsizetype weakest = 0;
            for (qsizetype i = 1; i < keep.size(); ++i)
                if (ctx.shotScore(keep.at(i)) < ctx.shotScore(keep.at(weakest)))
                    weakest = i;
            pacedTotal -= planned.value(keep.at(weakest).id);
            dropped << keep.takeAt(weakest);
        }
        double nowTotal = 0;
        for (const Clip &c : std::as_const(keep))
            nowTotal += c.duration;
        if (target <= pacedTotal) {
            for (const Clip &c : std::as_const(keep))
                planned[c.id] = std::max(0.8, planned.value(c.id) * target / std::max(0.01, pacedTotal));
        } else if (target <= nowTotal) {
            // Between the trimmed and the current lengths.
            const double f = (target - pacedTotal) / std::max(0.01, nowTotal - pacedTotal);
            for (const Clip &c : std::as_const(keep))
                planned[c.id] = planned.value(c.id) + (c.duration - planned.value(c.id)) * f;
        } else {
            growing = true;
            QHash<QString, double> lengths;
            for (const Clip &c : std::as_const(keep))
                lengths.insert(c.id, c.duration);
            double need = target - nowTotal;
            for (int round = 0; round < 6 && need > 0.05; ++round) {
                QList<const Clip *> open;
                for (const Clip &c : std::as_const(keep))
                    if (ctx.fileLength(c) - lengths.value(c.id) > 0.05)
                        open << &c;
                if (open.isEmpty())
                    break;
                const double share = need / double(open.size());
                for (const Clip *c : open) {
                    const double gain = std::min(share, ctx.fileLength(*c) - lengths.value(c->id));
                    lengths[c->id] += gain;
                    need -= gain;
                }
            }
            planned = lengths;
            if (need > 0.5)
                outcome.notes << QStringLiteral("it can't be %1 seconds long: all the footage in your shots only adds up to about %2")
                                     .arg(int(target))
                                     .arg(int(std::llround(target - need)));
        }
    }

    // The song: the longest sound-only clip from a music file; none if they asked for no music.
    std::optional<Clip> songOnTimeline;
    for (const Clip &c : p.clips) {
        if (c.kind != QLatin1String("audio") || c.linkId || !c.assetId)
            continue;
        const MediaAsset *a = p.asset(*c.assetId);
        const MediaAsset *held = songOnTimeline ? p.asset(*songOnTimeline->assetId) : nullptr;
        if (a && a->kind == QLatin1String("audio") && a->duration >= 8
            && (!held || a->duration > held->duration))
            songOnTimeline = c;
    }
    const std::optional<Clip> song = recipe.music == Recipe::Music::Off ? std::nullopt : songOnTimeline;

    const double firstStart = shots.first().start; // where the edit starts, even if its first shot is gone
    QList<double> cuts{firstStart};                // where each kept shot starts, then where the last one ends
    QList<double> lengths;
    // Cut to the beat, unless it's a focused request that didn't ask for a length or pace.
    const bool snap = !focused || recipe.seconds.has_value() || recipe.pace != Recipe::Pace::Unchanged;
    if (snap && song && music && music->beats.size() > 8) {
        // Beats on the timeline, each carrying its own index in the song's list (bar starts need it).
        QList<std::pair<int, double>> beats;
        for (int i = 0; i < music->beats.size(); ++i) {
            const double t =
                song->start + (music->beats.at(i) - song->sourceStart) / std::max(0.01, song->speed);
            if (t > firstStart + 0.2)
                beats << std::make_pair(i, t);
        }
        const double minLen = std::max(0.8, 2 * music->period());
        for (qsizetype k = 0; k < keep.size(); ++k) {
            const bool last = k == keep.size() - 1;
            const Clip &c = keep.at(k);
            const double from = cuts.last();
            const double target = from + wanted(c);
            // A beat near where it wants to end, no later than the shot can go (the last shot may
            // stretch to reach a bar, as far as its file allows).
            const double room = growing ? ctx.fileLength(c)
                : last                  ? (c.kind == QLatin1String("image") ? 3600 : ctx.sourceRoom(c))
                :                       c.duration;
            QList<std::pair<int, double>> options;
            for (const auto &beat : std::as_const(beats))
                if (beat.second >= from + minLen - kEps && beat.second <= from + room + kEps)
                    options << beat;
            const auto nearest = [&](const QList<std::pair<int, double>> &list) {
                std::optional<double> best;
                double bestDistance = std::numeric_limits<double>::infinity();
                for (const auto &o : list)
                    if (std::abs(o.second - target) < bestDistance) {
                        bestDistance = std::abs(o.second - target);
                        best = o.second;
                    }
                return best;
            };
            double pick;
            if (last) {
                // End on a bar: the bar start nearest the target that it can reach.
                QList<std::pair<int, double>> bars;
                for (const auto &o : std::as_const(options))
                    if (music->isBarStart(o.first))
                        bars << o;
                const auto bar = nearest(bars);
                const auto any = nearest(options);
                if (bar)
                    pick = *bar;
                else if (any)
                    pick = *any;
                else
                    pick = from + std::min(wanted(c), room);
            } else {
                pick = nearest(options).value_or(from + wanted(c));
            }
            lengths << frames(pick - from);
            cuts << from + lengths.last();
        }
    } else {
        for (const Clip &c : std::as_const(keep)) {
            lengths << frames(wanted(c));
            cuts << cuts.last() + lengths.last();
        }
    }
    const double newEnd = cuts.last();
    double oldEnd = 0;
    for (const Clip &c : std::as_const(shots))
        oldEnd = std::max(oldEnd, c.end());

    // 4. The edits, in an order that's always safe: the frame shape first; repeats and weak shots out;
    // then each shot trimmed to its moment and slid left into place, left to right.
    if (recipe.frame != Recipe::Frame::Unchanged) {
        const std::pair<int, int> sizes =
            recipe.frame == Recipe::Frame::Vertical ? std::pair<int, int>{1080, 1920}
            : recipe.frame == Recipe::Frame::Horizontal ? std::pair<int, int>{1920, 1080}
                                                        : std::pair<int, int>{1080, 1080};
        if (p.width != sizes.first || p.height != sizes.second) {
            Step *step = add(Step::Kind::SetSize);
            step->width = sizes.first;
            step->height = sizes.second;
        }
    }
    for (const Clip &c : std::as_const(dropped)) {
        Step *step = add(Step::Kind::RemoveClips);
        step->ids = shotIds(c);
    }
    qsizetype trimmed = 0;
    if (growing) {
        // Longer shots can't slide into place without landing on each other, so they're lifted off
        // and laid back down at their new lengths, each the best part of its file that long.
        for (const Clip &c : std::as_const(keep)) {
            Step *step = add(Step::Kind::RemoveClips);
            step->ids = shotIds(c);
        }
        for (qsizetype k = 0; k < keep.size(); ++k) {
            const Clip &c = keep.at(k);
            const double length = lengths.at(k);
            double from = c.sourceStart;
            if (c.kind == QLatin1String("video") && c.assetId) {
                const auto it = analyses.constFind(*c.assetId);
                const MediaAsset *asset = p.asset(*c.assetId);
                if (it != analyses.cend() && asset) {
                    const double span = length * c.speed;
                    double bestScore = -std::numeric_limits<double>::infinity();
                    double bestStart = 0;
                    for (double s0 = 0; s0 + span <= asset->duration + kEps; s0 += 0.1) {
                        double sum = 0, worst = std::numeric_limits<double>::infinity();
                        int count = 0;
                        for (const analyze::Sample &sample : std::as_const(it->samples))
                            if (sample.time >= s0 && sample.time <= s0 + span) {
                                sum += score(sample);
                                worst = std::min(worst, score(sample));
                                ++count;
                            }
                        if (!count)
                            continue;
                        // The best, nudged towards where the shot already was.
                        const double v =
                            sum / double(count) * 0.75 + worst * 0.25 - std::abs(s0 - c.sourceStart) * 0.01;
                        if (v > bestScore) {
                            bestScore = v;
                            bestStart = s0;
                        }
                    }
                    from = std::isfinite(bestScore) ? bestStart
                                                    : std::min(c.sourceStart, std::max(0.0, asset->duration - span));
                }
            }
            QList<Clip> group;
            for (const Clip &g : p.clips)
                if (g.id == c.id || (c.linkId && g.linkId == c.linkId)) {
                    Clip n = g;
                    n.start = frames(cuts.at(k));
                    n.duration = frames(length);
                    if (n.kind != QLatin1String("image"))
                        n.sourceStart = from;
                    clampFades(n);
                    group << n;
                }
            Step *step = add(Step::Kind::PlaceClips);
            step->clips = group;
            ++trimmed;
        }
    } else {
        for (qsizetype k = 0; k < keep.size(); ++k) {
            const Clip &c = keep.at(k);
            const double length = lengths.at(k);
            double head = c.start;
            if (c.kind == QLatin1String("video") && length < c.duration - 0.5 / fps) {
                const auto window = ctx.best(c, length);
                if (window) {
                    head = frames(c.start + (window->first - c.sourceStart) / std::max(0.01, c.speed));
                    if (std::abs(head - c.start) > 0.5 / fps) {
                        Step *step = add(Step::Kind::TrimHead);
                        step->ids = shotIds(c);
                        step->from = c.start;
                        step->to = head;
                    }
                }
            }
            const double tail = frames(head + length);
            const double oldTail = c.end();
            if (std::abs(tail - oldTail) > 0.5 / fps) {
                Step *step = add(Step::Kind::TrimTail);
                step->ids = shotIds(c);
                step->from = oldTail;
                step->to = tail;
                ++trimmed;
            }
            const double target = frames(cuts.at(k));
            if (std::abs(target - head) > 0.5 / fps) {
                Step *step = add(Step::Kind::MoveClips);
                step->ids = shotIds(c);
                step->from = head;
                step->to = target;
            }
        }
    }

    // 5. Titles and overlays above: the same title twice at the same time goes (the lower one stays),
    // and anything past the new end is shortened or goes.
    QHash<QString, qsizetype> order;
    for (qsizetype i = 0; i < p.videoTracks.size(); ++i)
        order.insert(p.videoTracks.at(i).id, i);
    QList<Clip> titles;
    for (const Clip &c : p.clips)
        if (c.kind == QLatin1String("text"))
            titles << c;
    std::stable_sort(titles.begin(), titles.end(), [&](const Clip &a, const Clip &b) {
        return order.value(a.trackId, 0) < order.value(b.trackId, 0);
    });
    QSet<QString> doubled;
    if (recipe.clearRest) {
        // "Nothing else on the timeline": titles and overlays go.
        for (const Clip &c : p.clips) {
            const bool above = c.trackId != trackId
                && std::any_of(p.videoTracks.cbegin(), p.videoTracks.cend(),
                               [&](const Track &t) { return t.id == c.trackId; });
            if (!above || isLocked(p, c.trackId) || (c.assetId && recipe.keepOnly.contains(*c.assetId)))
                continue;
            doubled.insert(c.id);
            Step *step = add(Step::Kind::RemoveClips);
            step->ids << c.id;
        }
    }
    for (qsizetype k = 0; k < titles.size(); ++k) {
        if (focused || doubled.contains(titles.at(k).id))
            continue;
        const Clip &t = titles.at(k);
        for (qsizetype u = k + 1; u < titles.size(); ++u) {
            const Clip &other = titles.at(u);
            if (doubled.contains(other.id) || other.text() != t.text()
                || isLocked(p, other.trackId) || !(other.start < t.end() && other.end() > t.start))
                continue;
            doubled.insert(other.id);
            Step *step = add(Step::Kind::RemoveClips);
            step->ids << other.id;
        }
    }
    for (const Clip &c : p.clips) {
        if (c.trackId == trackId || doubled.contains(c.id) || isLocked(p, c.trackId))
            continue;
        bool above = false;
        for (const Track &t : p.videoTracks)
            if (t.id == c.trackId)
                above = true;
        if (!above)
            continue;
        if (c.start >= newEnd - 0.2) {
            Step *step = add(Step::Kind::RemoveClips);
            step->ids << c.id;
        } else if (c.end() > newEnd) {
            Step *step = add(Step::Kind::TrimTail);
            step->ids << c.id;
            step->from = c.end();
            step->to = newEnd;
        }
    }

    // 6. Sound: the song trimmed to the new end and faded out (or taken out); the clips' own sound
    // under it.
    QSet<QString> keptIDs;
    for (const Clip &c : std::as_const(keep))
        keptIDs.insert(c.id);
    QList<Clip> keptAudio;
    for (const Clip &a : p.clips) {
        if (a.kind != QLatin1String("audio") || !a.linkId)
            continue;
        for (const Clip &k : std::as_const(keep))
            if (k.linkId && *k.linkId == *a.linkId) {
                keptAudio << a;
                break;
            }
    }
    const auto musicGoes = recipe.music == Recipe::Music::Off
        || (recipe.clearRest
            && !(songOnTimeline && songOnTimeline->assetId && recipe.keepOnly.contains(*songOnTimeline->assetId)));
    if (musicGoes && songOnTimeline && !isLocked(p, songOnTimeline->trackId)) {
        Step *step = add(Step::Kind::RemoveClips);
        step->ids << songOnTimeline->id;
    }
    if (song && !musicGoes && !isLocked(p, song->trackId)) {
        if (song->end() > newEnd + 1e-3) {
            Step *step = add(Step::Kind::TrimTail);
            step->ids << song->id;
            step->from = song->end();
            step->to = newEnd;
        }
        if (song->fadeOut < 1.5) {
            Step *step = add(Step::Kind::SetFadeOut);
            step->id = song->id;
            step->value = std::min(2.0, std::max(0.5, (std::min(song->end(), newEnd) - song->start) * 0.15));
        }
        for (const Clip &a : std::as_const(keptAudio))
            if (a.gainDB > -10) {
                Step *step = add(Step::Kind::SetGain);
                step->id = a.id;
                step->value = -16;
            }
    } else if (!focused && !keptAudio.isEmpty()) {
        qsizetype first = 0, last = 0;
        for (qsizetype i = 1; i < keptAudio.size(); ++i) {
            if (keptAudio.at(i).start < keptAudio.at(first).start)
                first = i;
            if (keptAudio.at(i).start > keptAudio.at(last).start)
                last = i;
        }
        if (keptAudio.at(first).fadeIn < 0.2) {
            Step *step = add(Step::Kind::SetFadeIn);
            step->id = keptAudio.at(first).id;
            step->value = 0.3;
        }
        if (keptAudio.at(last).fadeOut < 0.3) {
            Step *step = add(Step::Kind::SetFadeOut);
            step->id = keptAudio.at(last).id;
            step->value = 0.6;
        }
    }

    // 7. One look: the one they asked for, or the one most of the shots have, on all of them (or looks
    // off, if they asked); and exposure evened out.
    QHash<QString, int> lookCounts;
    for (const Clip &c : std::as_const(keep)) {
        const QString look = c.raw.value(QLatin1String("grade")).toObject().value(QLatin1String("look")).toString();
        if (!look.isEmpty())
            lookCounts[look] += 1;
    }
    QString common;
    if (recipe.look) {
        common = *recipe.look;
    } else if (!focused) {
        int most = 0;
        for (auto it = lookCounts.cbegin(); it != lookCounts.cend(); ++it)
            if (it.value() > most) {
                most = it.value();
                common = it.key();
            }
        if (most <= 0)
            common.clear();
    }
    qsizetype graded = 0;
    for (const Clip &c : std::as_const(keep)) {
        if (!keptIDs.contains(c.id) || c.kind == QLatin1String("audio"))
            continue;
        const QString look = c.raw.value(QLatin1String("grade")).toObject().value(QLatin1String("look")).toString();
        if (common == QLatin1String("none")) {
            if (!look.isEmpty()) {
                Step *step = add(Step::Kind::RemoveLook);
                step->id = c.id;
                ++graded;
            }
        } else if (!common.isEmpty() && look != common) {
            Step *step = add(Step::Kind::SetLook);
            step->id = c.id;
            step->name = common;
            ++graded;
        }
        if (!focused && c.assetId) {
            const auto it = analyses.constFind(*c.assetId);
            const double soFar =
                c.raw.value(QLatin1String("grade")).toObject().value(QLatin1String("exposure")).toDouble(0);
            if (it != analyses.cend() && soFar == 0) {
                const auto [from, to] = sourceRange(c);
                double sum = 0;
                int count = 0;
                for (const analyze::Sample &sample : std::as_const(it->samples))
                    if (c.kind == QLatin1String("image") || (sample.time >= from - kEps && sample.time <= to + kEps)) {
                        sum += sample.luma;
                        ++count;
                    }
                if (count) {
                    const double mean = sum / double(count);
                    const double exposure =
                        std::round(std::clamp(std::log2(0.45 / std::max(0.05, mean)) * 0.5, -0.5, 0.5) * 10) / 10;
                    if (std::abs(exposure) >= 0.2) {
                        Step *step = add(Step::Kind::SetExposure);
                        step->id = c.id;
                        step->value = exposure;
                    }
                }
            }
        }
    }

    // 8. Sound effects they asked for: the short sound files in their Media, on the cuts. Whooshes and
    // swishes lead into a cut; hits and impacts land on the first frame; anything else starts on a cut.
    // (The Mac's "should I?" judgement path — strong moments only — belongs to its request reading and
    // is not ported.)
    qsizetype effectsPlaced = 0;
    if (recipe.soundEffects) {
        const QList<MediaAsset> effects = soundEffectsIn(p);
        if (effects.isEmpty()) {
            outcome.notes << QStringLiteral("there are no sound effects in your Media (sound files under 10 seconds)");
        } else {
            const auto named = [&](const MediaAsset &a, const char *const *words, qsizetype count) {
                const QString lower = a.name.toLower();
                for (qsizetype i = 0; i < count; ++i)
                    if (lower.contains(QLatin1String(words[i])))
                        return true;
                return false;
            };
            static constexpr const char *swooshWords[] = {"whoosh", "swoosh", "swish", "woosh", "transition", "riser", "sweep"};
            static constexpr const char *hitWords[] = {"hit", "impact", "boom", "thud", "punch", "slam", "bass drop", "drop"};
            const auto isSwoosh = [&](const MediaAsset &a) {
                return named(a, swooshWords, std::size(swooshWords));
            };
            const auto isHit = [&](const MediaAsset &a) { return named(a, hitWords, std::size(hitWords)); };
            QList<MediaAsset> swooshes, hits, others;
            for (const MediaAsset &a : std::as_const(effects)) {
                if (isSwoosh(a))
                    swooshes << a;
                else if (isHit(a))
                    hits << a;
                else
                    others << a;
            }
            const QList<MediaAsset> pool = swooshes.isEmpty() ? (others.isEmpty() ? hits : others) : swooshes;
            struct Spot {
                double time;
                MediaAsset effect;
                bool lead;
            };
            QList<Spot> spots;
            if (!hits.isEmpty())
                spots << Spot{firstStart, hits.first(), false};
            QList<double> cutTimes = cuts;
            if (!cutTimes.isEmpty())
                cutTimes.removeFirst();
            if (!cutTimes.isEmpty())
                cutTimes.removeLast();
            for (qsizetype k = 0; !pool.isEmpty() && k < cutTimes.size() && spots.size() < 8; ++k) {
                const MediaAsset &e = pool.at(k % pool.size());
                spots << Spot{cutTimes.at(k), e, isSwoosh(e)};
            }
            if (cutTimes.isEmpty() && spots.isEmpty() && !pool.isEmpty())
                spots << Spot{firstStart, pool.first(), false};
            if (!spots.isEmpty()) {
                QList<std::pair<double, double>> spans; // where each effect plays
                for (const Spot &s : std::as_const(spots)) {
                    const double start = std::max(firstStart,
                        s.lead ? s.time - std::min(0.5, s.effect.duration * 0.6) : s.time - 0.03);
                    spans << std::make_pair(start, std::min(newEnd, start + s.effect.duration));
                }
                double lo = std::numeric_limits<double>::infinity(), hi = -std::numeric_limits<double>::infinity();
                for (const auto &span : std::as_const(spans)) {
                    lo = std::min(lo, span.first);
                    hi = std::max(hi, span.second);
                }
                QString effectTrackId;
                for (const Track &t : p.audioTracks) {
                    if (t.locked || (songOnTimeline && t.id == songOnTimeline->trackId))
                        continue;
                    const bool busy = std::any_of(p.clips.cbegin(), p.clips.cend(),
                        [&](const Clip &c) { return c.trackId == t.id && c.start < hi && c.end() > lo; });
                    if (!busy) {
                        effectTrackId = t.id;
                        break;
                    }
                }
                if (effectTrackId.isEmpty()) {
                    effectTrackId = newId();
                    Step *step = add(Step::Kind::AddAudioTrack);
                    step->id = effectTrackId;
                }
                QSet<QString> effectIDs;
                for (const MediaAsset &a : std::as_const(effects))
                    effectIDs.insert(a.id);
                double lastEnd = -std::numeric_limits<double>::infinity();
                for (qsizetype k = 0; k < spots.size(); ++k) {
                    double start = spans.at(k).first;
                    const double end = spans.at(k).second;
                    // A sound effect is already there: leave it.
                    const bool covered = std::any_of(p.clips.cbegin(), p.clips.cend(), [&](const Clip &c) {
                        return c.assetId && effectIDs.contains(*c.assetId) && c.start < end && c.end() > start;
                    });
                    if (covered)
                        continue;
                    start = std::max(start, lastEnd);
                    if (!(end - start > 0.1))
                        continue;
                    const double duration = frames(end - start);
                    Clip a = EditSession::blankClip(QStringLiteral("audio"), effectTrackId, frames(start), duration);
                    a.assetId = spots.at(k).effect.id;
                    a.gainDB = -6;
                    a.fadeOut = std::min(0.15, duration / 3);
                    clampFades(a);
                    Step *step = add(Step::Kind::PlaceClips);
                    step->clips << a;
                    lastEnd = end;
                    ++effectsPlaced;
                }
            }
        }
    }

    if (effectsPlaced == 0 && recipe.soundEffects && outcome.notes.isEmpty() && focused)
        outcome.notes << QStringLiteral("every cut already has a sound effect, so there was nowhere new to put one");

    if (outcome.plan.isEmpty() && !outcome.notes.isEmpty()) {
        QString text;
        for (const QString &note : outcome.notes) {
            if (!text.isEmpty())
                text.append(QStringLiteral(". "));
            text.append(note.left(1).toUpper() + note.mid(1));
        }
        outcome.message = text.isEmpty() ? QStringLiteral("Your edit already looks good; nothing to change.")
                                         : text + QStringLiteral(".");
        return outcome;
    }
    if (outcome.plan.isEmpty())
        return std::nullopt;

    // What it did, in a sentence, the way the Mac says it. The length only when it was part of the
    // job: a focused request ("only IMG_1607") just names what it did.
    const int weakOut = int(dropped.size()) - named - repeats;
    QStringList parts;
    if (!(focused && !recipe.seconds.has_value()))
        parts << QStringLiteral("%1s to %2s")
                     .arg(QString::number(oldEnd - firstStart, 'f', 1), QString::number(newEnd - firstStart, 'f', 1));
    if (effectsPlaced > 0)
        parts << QStringLiteral("added %1 sound effect%2 on the cuts")
                     .arg(QString::number(effectsPlaced), plural(effectsPlaced, QString(), QStringLiteral("s")));
    if (!recipe.keepOnly.isEmpty())
        parts << QStringLiteral("kept only %1 (%2 shot%3 out)")
                     .arg(assetNames(p, recipe.keepOnly).join(QStringLiteral(", ")), QString::number(named),
                          plural(named, QString(), QStringLiteral("s")));
    if (!recipe.takeOut.isEmpty())
        parts << QStringLiteral("took out %1 (%2 shot%3)")
                     .arg(assetNames(p, recipe.takeOut).join(QStringLiteral(", ")), QString::number(named),
                          plural(named, QString(), QStringLiteral("s")));
    if (recipe.clearRest)
        parts << QStringLiteral("cleared everything else off the timeline");
    if (repeats > 0)
        parts << QStringLiteral("%1 repeat%2 out")
                     .arg(QString::number(repeats), plural(repeats, QString(), QStringLiteral("s")));
    if (!doubled.isEmpty() && !recipe.clearRest)
        parts << QStringLiteral("%1 doubled title%2 out")
                     .arg(QString::number(doubled.size()), plural(doubled.size(), QString(), QStringLiteral("s")));
    if (weakOut > 0)
        parts << QStringLiteral("%1 weak shot%2 out")
                     .arg(QString::number(weakOut), plural(weakOut, QString(), QStringLiteral("s")));
    if (trimmed > 0)
        parts << QStringLiteral("%1 shot%2 %3")
                     .arg(QString::number(trimmed), plural(trimmed, QString(), QStringLiteral("s")),
                          growing ? QStringLiteral("lengthened") : QStringLiteral("trimmed"));
    if (songOnTimeline && recipe.music == Recipe::Music::Off)
        parts << QStringLiteral("music out");
    if (snap && !musicGoes && song && music)
        parts << QStringLiteral("cut to the beat");
    if (graded > 0)
        parts << (common == QLatin1String("none") ? QStringLiteral("looks off")
                                                  : QStringLiteral("one look (%1)").arg(common));
    if (recipe.frame != Recipe::Frame::Unchanged)
        parts << (recipe.frame == Recipe::Frame::Vertical ? QStringLiteral("vertical")
                                    : recipe.frame == Recipe::Frame::Horizontal ? QStringLiteral("horizontal")
                                                                                : QStringLiteral("square"));
    outcome.summary = parts.join(QStringLiteral(", "));
    return outcome;
}

void apply(Project &project, const Plan &plan)
{
    for (const Step &step : plan.steps) {
        switch (step.kind) {
        case Step::Kind::SetSize:
            project.width = int(step.width);
            project.height = int(step.height);
            project.settingsLocked = true;
            break;
        case Step::Kind::AddAudioTrack: {
            Track t;
            t.id = step.id;
            t.kind = QStringLiteral("audio");
            project.audioTracks.append(t);
            break;
        }
        case Step::Kind::RemoveClips: {
            QList<Clip> remaining;
            remaining.reserve(std::max<qsizetype>(0, project.clips.size() - step.ids.size()));
            for (const Clip &c : std::as_const(project.clips))
                if (!step.ids.contains(c.id))
                    remaining.append(c);
            project.clips = remaining;
            break;
        }
        case Step::Kind::PlaceClips: {
            QSet<QString> keep;
            for (const Clip &c : step.clips) {
                project.clips.append(c);
                keep.insert(c.id);
            }
            if (!keep.isEmpty())
                resolveOverlaps(project, keep);
            break;
        }
        case Step::Kind::TrimHead:
        case Step::Kind::TrimTail: {
            for (const QString &id : step.ids) {
                const qsizetype i = indexOfClip(project, id);
                if (i < 0)
                    continue;
                if (step.kind == Step::Kind::TrimHead)
                    trimHead(project.clips[i], step.to);
                else
                    trimTail(project.clips[i], step.to);
            }
            resolveOverlaps(project, QSet<QString>(step.ids.cbegin(), step.ids.cend()));
            break;
        }
        case Step::Kind::MoveClips: {
            const double delta = step.to - step.from;
            for (const QString &id : step.ids) {
                const qsizetype i = indexOfClip(project, id);
                if (i >= 0)
                    project.clips[i].start += delta;
            }
            resolveOverlaps(project, QSet<QString>(step.ids.cbegin(), step.ids.cend()));
            break;
        }
        case Step::Kind::SetGain: {
            if (const qsizetype i = indexOfClip(project, step.id); i >= 0)
                project.clips[i].gainDB = step.value;
            break;
        }
        case Step::Kind::SetFadeIn:
        case Step::Kind::SetFadeOut: {
            if (const qsizetype i = indexOfClip(project, step.id); i >= 0) {
                if (step.kind == Step::Kind::SetFadeIn)
                    project.clips[i].fadeIn = step.value;
                else
                    project.clips[i].fadeOut = step.value;
                clampFades(project.clips[i]);
            }
            break;
        }
        case Step::Kind::SetLook: {
            if (const qsizetype i = indexOfClip(project, step.id); i >= 0) {
                QJsonObject grade = project.clips[i].raw.value(QLatin1String("grade")).toObject();
                grade.insert(QLatin1String("look"), step.name);
                project.clips[i].raw.insert(QLatin1String("grade"), grade);
            }
            break;
        }
        case Step::Kind::RemoveLook: {
            if (const qsizetype i = indexOfClip(project, step.id); i >= 0) {
                QJsonObject grade = project.clips[i].raw.value(QLatin1String("grade")).toObject();
                grade.remove(QLatin1String("look"));
                if (grade.isEmpty() || gradeNeutral(grade))
                    project.clips[i].raw.remove(QLatin1String("grade"));
                else
                    project.clips[i].raw.insert(QLatin1String("grade"), grade);
            }
            break;
        }
        case Step::Kind::SetExposure: {
            if (const qsizetype i = indexOfClip(project, step.id); i >= 0)
                adjust::set(project.clips[i].raw, QStringLiteral("grade.exposure"), step.value);
            break;
        }
        }
    }
}

} // namespace moga::localimprove
