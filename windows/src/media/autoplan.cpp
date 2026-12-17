#include "autoplan.h"

#include "adjustments.h"
#include "editsession.h"

#include <algorithm>
#include <cmath>
#include <limits>

namespace moga::autoplan {
namespace {

double percentile(QList<double> v, double p)
{
    if (v.isEmpty())
        return 0;
    std::sort(v.begin(), v.end());
    return v.at(std::min(v.size() - 1, qsizetype(double(v.size() - 1) * p)));
}

struct Candidate {
    Source clip;
    QList<double> scores;
    QList<std::pair<double, double>> picked;
};

// How good each frame sample is, with focus, motion and colour measured against all the footage considered.
void score(QList<Candidate> &sources)
{
    QList<double> sharp, motion, color;
    for (const Candidate &c : std::as_const(sources))
        for (const analyze::Sample &s : c.clip.analysis.samples) {
            sharp << std::log1p(s.sharpness);
            motion << s.motion;
            color << s.color;
        }
    const double s10 = percentile(sharp, 0.1), s90 = std::max(percentile(sharp, 0.9), s10 + 1e-6);
    const double m90 = std::max(percentile(motion, 0.9), 0.02);
    const double c90 = std::max(percentile(color, 0.9), 0.05);
    for (Candidate &c : sources) {
        for (const analyze::Sample &s : std::as_const(c.clip.analysis.samples)) {
            double q = 0.36 * std::clamp((std::log1p(s.sharpness) - s10) / (s90 - s10), 0.0, 1.0)
                       + 0.2 * (1 - std::min(1.0, std::abs(s.luma - 0.45) / 0.38)) + 0.14 * std::min(1.0, s.color / c90)
                       + 0.12;
            const double moving = s.motion / m90;
            if (moving > 1.1)
                q -= std::min(0.3, (moving - 1.1) * 0.3);
            c.scores << q;
        }
    }
}

struct Window {
    double start = 0;
    double score = 0;
};

// The best window of `length` in a source that doesn't overlap what has been taken from it.
std::optional<Window> bestWindow(const Candidate &c, double length, double apart)
{
    if (c.clip.asset.kind == "image")
        return c.picked.isEmpty() ? std::optional<Window>(Window{0, c.scores.value(0)}) : std::nullopt;
    const double limit = std::min(c.clip.analysis.duration, c.clip.asset.duration);
    if (limit < length + 0.1)
        return std::nullopt;
    std::optional<Window> best;
    for (double start = 0.05; start + length <= limit - 0.05; start += 0.25) {
        const double end = start + length;
        const bool clear = std::all_of(c.picked.cbegin(), c.picked.cend(), [&](const auto &p) {
            return end + apart <= p.first || start >= p.second + apart;
        });
        if (!clear)
            continue;
        double sum = 0, worst = std::numeric_limits<double>::infinity();
        int count = 0;
        for (qsizetype i = 0; i < c.scores.size(); ++i) {
            const double t = c.clip.analysis.samples.at(i).time;
            if (t < start || t > end)
                continue;
            sum += c.scores.at(i);
            worst = std::min(worst, c.scores.at(i));
            ++count;
        }
        if (!count)
            continue;
        // The average, held down by the worst moment in it.
        const double v = sum / count * 0.75 + worst * 0.25;
        if (!best || v > best->score)
            best = Window{start, v};
    }
    return best;
}

} // namespace

Decision decide(const QList<Source> &clips, const std::optional<Song> &song)
{
    Decision decision;
    QList<Candidate> sources;
    for (const Source &s : clips)
        if (!s.analysis.samples.isEmpty())
            sources.append({s, {}, {}});
    if (sources.isEmpty())
        return decision;
    // In the order things were filmed; undated files keep their library order, last.
    std::stable_sort(sources.begin(), sources.end(), [](const Candidate &a, const Candidate &b) {
        const QDateTime &x = a.clip.analysis.created, &y = b.clip.analysis.created;
        return x.isValid() && (!y.isValid() || x < y);
    });
    score(sources);
    QList<double> all;
    for (const Candidate &c : std::as_const(sources))
        all += c.scores;
    const double floor = percentile(all, 0.3);

    // Shot lengths: whole beats with music, a natural rhythm without.
    const std::optional<double> period =
        song && song->analysis.bpm > 0 ? std::optional<double>(song->analysis.period()) : std::nullopt;
    int longBeats = 4, shortBeats = 2;
    if (period) {
        longBeats = 16;
        for (const int n : {2, 4, 8, 16})
            if (n * *period >= 1.5) {
                longBeats = n;
                break;
            }
        shortBeats = longBeats / 2 * *period >= 0.8 ? longBeats / 2 : longBeats;
    }
    const auto beatsFor = [&](qsizetype k) {
        const bool isLong[6] = {true, false, false, true, true, false};
        return isLong[k % 6] ? longBeats : shortBeats;
    };
    const auto lengthFor = [&](qsizetype k) {
        constexpr double free[6] = {2.4, 1.8, 2.1, 2.8, 1.7, 2.2};
        return period ? beatsFor(k) * *period : free[k % 6];
    };

    // How long: about half the good footage, between 12 and 40 seconds, and no longer than the song allows.
    double good = 0;
    for (const Candidate &c : std::as_const(sources)) {
        const qsizetype n = c.clip.analysis.samples.size();
        const double step = n > 1 ? c.clip.analysis.duration / double(n) : 2.5;
        good += step * double(std::count_if(c.scores.cbegin(), c.scores.cend(), [&](double v) { return v >= floor; }));
    }
    double target = std::min(40.0, std::max(12.0, good * 0.5));
    if (song)
        target = std::min(target, song->analysis.duration - 2);

    QList<int> shotBeats;
    double total = 0;
    for (int round = 0; total < target; ++round) {
        int added = 0;
        for (qsizetype i = 0; i < sources.size() && total < target; ++i) {
            Candidate &c = sources[i];
            // A second shot from a clip only if it's long and the moment is well away from the first.
            if (round > 0 && std::min(c.clip.analysis.duration, c.clip.asset.duration) < 12)
                continue;
            const double apart = round > 0 ? 4.0 : 0.3;
            double length = lengthFor(decision.shots.size());
            int beats = beatsFor(decision.shots.size());
            auto found = bestWindow(c, length + 0.08, apart);
            if (!found && (beats != shortBeats || !period)) {
                beats = shortBeats;
                length = period ? shortBeats * *period : 1.6;
                found = bestWindow(c, length + 0.08, apart);
            }
            if (!found || found->score < (round == 0 || total < 18 ? percentile(all, 0.12) : floor))
                continue;
            // Not two shots from one clip in a row.
            if (sources.size() > 1 && !decision.shots.isEmpty() && decision.shots.last().asset.id == c.clip.asset.id)
                continue;
            c.picked.append({found->start, found->start + length});
            double luma = 0;
            int count = 0;
            for (const analyze::Sample &s : std::as_const(c.clip.analysis.samples))
                if (s.time >= found->start && s.time <= found->start + length) {
                    luma += s.luma;
                    ++count;
                }
            const double mean = count ? luma / count : 0.45;
            const double exposure = std::round(std::clamp(std::log2(0.45 / std::max(0.05, mean)) * 0.5, -0.5, 0.5) * 10) / 10;
            decision.shots.append({c.clip.asset, found->start, length, exposure, 0, false});
            shotBeats << beats;
            total += length;
            ++added;
        }
        if (!added)
            break;
    }

    // Short of the length: shots grow a beat (or a quarter second) at a time, in turn, as far as their clips allow.
    const double unit = period.value_or(0.25);
    for (bool grew = true; grew && total + unit <= target + 0.05;) {
        grew = false;
        for (qsizetype i = 0; i < decision.shots.size() && total + unit <= target + 0.05; ++i) {
            const Shot &s = decision.shots.at(i);
            if (s.asset.kind != "video")
                continue;
            double limit = s.asset.duration;
            for (const Candidate &c : std::as_const(sources))
                if (c.clip.asset.id == s.asset.id)
                    limit = std::min(limit, c.clip.analysis.duration);
            const double end = s.source + s.duration + unit;
            if (end > limit - 0.05)
                continue;
            bool clear = true;
            for (qsizetype j = 0; j < decision.shots.size(); ++j) {
                const Shot &o = decision.shots.at(j);
                if (j != i && o.asset.id == s.asset.id && end + 0.1 > o.source && o.source + o.duration > s.source)
                    clear = false;
            }
            if (!clear)
                continue;
            decision.shots[i].duration += unit;
            ++shotBeats[i];
            total += unit;
            grew = true;
        }
    }
    if (decision.shots.isEmpty())
        return decision;

    if (song && !song->analysis.beats.isEmpty()) {
        const analyze::MusicAnalysis &m = song->analysis;
        const QList<double> &grid = m.beats;
        constexpr int bar = 4;
        // End on a bar: lengthen the last shot to the bar line if its clip allows.
        int count = 0;
        for (const int b : std::as_const(shotBeats))
            count += b;
        if (const int extra = (bar - count % bar) % bar; extra > 0) {
            const qsizetype last = decision.shots.size() - 1;
            const Shot s = decision.shots.at(last);
            const double needed = s.duration + extra * m.period();
            const auto fits = [&](double start) {
                if (s.asset.kind != "video")
                    return true;
                if (start < 0 || start + needed > s.asset.duration - 0.05)
                    return false;
                for (qsizetype j = 0; j < last; ++j) {
                    const Shot &o = decision.shots.at(j);
                    if (o.asset.id == s.asset.id && start + needed + 0.1 > o.source && start < o.source + o.duration + 0.1)
                        return false;
                }
                return true;
            };
            const double earlier = s.source - (needed - s.duration);
            if (fits(s.source) || fits(earlier)) {
                decision.shots[last].source = fits(s.source) ? s.source : earlier;
                shotBeats[last] += extra;
            } else if (shotBeats[last] > bar - extra) {
                shotBeats[last] -= bar - extra;
            } else if (shotBeats[last] == bar - extra && last > 0) {
                shotBeats.removeLast();
                decision.shots.removeLast();
            }
        }
        int beats = 0;
        for (const int b : std::as_const(shotBeats))
            beats += b;
        // Drop shots from the end until the song is long enough.
        while (beats + 2 >= grid.size() && shotBeats.size() > 1) {
            beats -= shotBeats.takeLast();
            decision.shots.removeLast();
        }
        // Start the song on a bar where it's lively and lifting.
        const auto mean = [&m](qsizetype from, qsizetype to) {
            double sum = 0;
            for (qsizetype i = from; i < to; ++i)
                sum += m.energy.at(i);
            return sum / double(std::max<qsizetype>(1, to - from));
        };
        int b0 = m.barPhase;
        double bestScore = -std::numeric_limits<double>::infinity();
        constexpr int lookBeats = 8;
        for (int b = m.barPhase; b + beats + 1 < grid.size() && b + beats <= m.energy.size(); b += bar) {
            const double window = mean(b, b + beats);
            const double before = b >= lookBeats ? mean(b - lookBeats, b) : window;
            const double after = mean(b, std::min<qsizetype>(m.energy.size(), b + lookBeats));
            const double s = window + 0.5 * std::max(0.0, after - before) - (b == m.barPhase && b < bar ? 0.05 : 0);
            if (s > bestScore) {
                b0 = b;
                bestScore = s;
            }
        }
        // Cut exactly on the song's beats; a song too short for even one shot gets no beat cuts.
        if (b0 + beats < grid.size()) {
            int at = b0;
            for (qsizetype i = 0; i < decision.shots.size(); ++i) {
                const int next = at + shotBeats.at(i);
                decision.shots[i].duration = grid.at(next) - grid.at(at);
                decision.shots[i].dissolve = i > 0 && (at - b0) % 16 == 0;
                at = next;
            }
            const double length = grid.at(at) - grid.at(b0);
            const double tail = std::min(1.2, std::max(0.0, m.duration - grid.at(at)));
            decision.bpm = m.bpm;
            decision.song = song->asset;
            decision.songSource = grid.at(b0);
            decision.songDuration = length + tail;
            decision.songFadeOut = tail + 0.6;
            for (Shot &s : decision.shots)
                if (s.asset.hasAudio)
                    s.gainDB = -16;
        }
    } else {
        for (qsizetype i = 0; i < decision.shots.size(); ++i)
            decision.shots[i].dissolve = i > 0 && i % 4 == 0;
    }
    // Keep shots inside their files after any lengthening.
    for (Shot &s : decision.shots)
        if (s.asset.kind == "video")
            s.source = std::max(0.0, std::min(s.source, s.asset.duration - s.duration - 0.02));
    return decision;
}

void apply(Project &p, const Decision &d)
{
    p.clips.clear();
    p.inPoint.reset();
    p.outPoint.reset();
    while (p.videoTracks.size() < 2)
        EditSession::appendTrack(p, QStringLiteral("video"));
    while (p.audioTracks.size() < (d.song ? 3 : 2))
        EditSession::appendTrack(p, QStringLiteral("audio"));
    for (Track &t : p.videoTracks)
        t.locked = false;
    for (Track &t : p.audioTracks)
        t.locked = false;

    const double fps = std::max(p.fps, 1.0);
    const auto frames = [fps](double t) { return std::round(t * fps) / fps; };
    double at = 0;
    for (qsizetype i = 0; i < d.shots.size(); ++i) {
        const Shot &s = d.shots.at(i);
        const double start = frames(at), length = std::max(1 / fps, frames(at + s.duration) - start);
        at += s.duration;
        const bool image = s.asset.kind == "image";
        Clip video = EditSession::blankClip(image ? QStringLiteral("image") : QStringLiteral("video"),
                                            p.videoTracks.first().id, start, length);
        video.assetId = s.asset.id;
        video.sourceStart = image ? 0 : s.source;
        if (i > 0 && s.dissolve)
            video.transitionIn = Transition{QStringLiteral("dissolve"), 0.5, {}};
        if (i == d.shots.size() - 1)
            video.fadeOut = std::min(0.6, length);
        if (std::abs(s.exposure) >= 0.2)
            adjust::set(video.raw, QStringLiteral("grade.exposure"), s.exposure);
        if (!image && s.asset.hasAudio) {
            Clip sound = EditSession::blankClip(QStringLiteral("audio"), p.audioTracks.first().id, start, length);
            sound.assetId = s.asset.id;
            sound.sourceStart = video.sourceStart;
            sound.gainDB = s.gainDB;
            (i % 2 == 0 ? sound.fadeIn : sound.fadeOut) = std::min(i % 2 == 0 ? 0.2 : 0.25, length);
            video.linkId = sound.linkId = video.id;
            p.clips.append(video);
            p.clips.append(sound);
        } else {
            p.clips.append(video);
        }
    }
    if (d.song) {
        const double length = frames(d.songDuration);
        Clip music = EditSession::blankClip(QStringLiteral("audio"), p.audioTracks.at(2).id, 0, length);
        music.assetId = d.song->id;
        music.sourceStart = d.songSource;
        music.fadeIn = std::min(0.3, length);
        music.fadeOut = std::min(d.songFadeOut, length / 3);
        music.gainDB = -2;
        p.clips.append(music);
    }
}

} // namespace moga::autoplan
