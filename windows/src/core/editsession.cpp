#include "editsession.h"
#include "editops.h"
#include "adjustments.h"
#include "fxcatalog.h"

#include "keyframes.h"
#include "motionmove.h"
#include "projectio.h"
#include "vectormodel.h"
#include "penpath.h"

#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QRegularExpression>
#include <QUuid>

#include <algorithm>
#include <numbers>
#include <cmath>
#include <cstring>
#include <limits>
#include <vector>

namespace moga {

// The editing primitives shared with media/localimprove.cpp (see editops.h) are defined further
// down, after the file-local helpers they build on.
namespace editops {
}

using namespace editops;

namespace {

constexpr double kMinClip = 1.0 / 60.0;
constexpr double kEps = 1e-6;
constexpr double kMaxTime = 1e7;
constexpr double kStillDuration = 5;

const QString kVideo = QStringLiteral("video");
const QString kAudio = QStringLiteral("audio");

bool isUuid(const QString &s)
{
    static const QRegularExpression re(QStringLiteral(
        "\\A[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\z"));
    return re.match(s).hasMatch();
}

bool validTime(double t) { return std::isfinite(t) && std::abs(t) <= kMaxTime; }

// ---------------------------------------------------------------------------------------------
// Equality, to leave no undo step behind an edit that changed nothing.

bool same(const Track &a, const Track &b)
{
    return a.id == b.id && a.kind == b.kind && a.hidden == b.hidden && a.muted == b.muted && a.solo == b.solo
        && a.locked == b.locked && a.gainDB == b.gainDB && a.duckUnder == b.duckUnder && a.duckDB == b.duckDB
        && a.raw == b.raw;
}

bool same(const Clip &a, const Clip &b)
{
    if (a.transitionIn.has_value() != b.transitionIn.has_value())
        return false;
    if (a.transitionIn
        && (a.transitionIn->kind != b.transitionIn->kind || a.transitionIn->duration != b.transitionIn->duration))
        return false;
    return a.id == b.id && a.trackId == b.trackId && a.kind == b.kind && a.assetId == b.assetId
        && a.start == b.start && a.duration == b.duration && a.sourceStart == b.sourceStart && a.speed == b.speed
        && a.fadeIn == b.fadeIn && a.fadeOut == b.fadeOut && a.gainDB == b.gainDB && a.linkId == b.linkId
        && a.precompId == b.precompId && a.raw == b.raw;
}

bool same(const Marker &a, const Marker &b)
{
    return a.id == b.id && a.time == b.time && a.name == b.name && a.tint == b.tint && a.raw == b.raw;
}

bool same(const MediaAsset &a, const MediaAsset &b) { return a.id == b.id && a.path == b.path && a.raw == b.raw; }

bool same(const Composition &a, const Composition &b);

template <typename T>
bool same(const QList<T> &a, const QList<T> &b)
{
    return a.size() == b.size()
        && std::equal(a.begin(), a.end(), b.begin(), [](const T &x, const T &y) { return same(x, y); });
}

template <typename T>
bool same(const std::optional<T> &a, const std::optional<T> &b)
{
    return a.has_value() == b.has_value() && (!a || same(*a, *b));
}

bool same(const Composition &a, const Composition &b)
{
    return a.id == b.id && a.name == b.name && a.width == b.width && a.height == b.height && a.fps == b.fps
        && same(a.videoTracks, b.videoTracks) && same(a.audioTracks, b.audioTracks) && same(a.clips, b.clips)
        && same(a.markers, b.markers) && a.raw == b.raw;
}

bool same(const Project &a, const Project &b)
{
    return a.width == b.width && a.height == b.height && a.fps == b.fps && a.hdr == b.hdr
        && a.settingsLocked == b.settingsLocked && same(a.videoTracks, b.videoTracks)
        && same(a.audioTracks, b.audioTracks) && same(a.clips, b.clips) && same(a.assets, b.assets)
        && same(a.markers, b.markers) && a.inPoint == b.inPoint && a.outPoint == b.outPoint
        && same(a.compositions, b.compositions) && a.activeCompId == b.activeCompId
        && same(a.mainCompSnapshot, b.mainCompSnapshot) && a.raw == b.raw;
}

// ---------------------------------------------------------------------------------------------
// The unmodeled parts of a clip, kept in its raw JSON.

QJsonObject colorJson(const Rgba &c)
{
    const auto unit = [](double v) { return std::isfinite(v) ? std::clamp(v, 0.0, 1.0) : 0.0; };
    return {{"r", unit(c.r)}, {"g", unit(c.g)}, {"b", unit(c.b)}, {"a", unit(c.a)}};
}

QJsonObject textJson(const QString &string)
{
    return {{"string", string}, {"fontName", "Helvetica"}, {"bold", true}, {"size", 110},
            {"color", colorJson({1, 1, 1, 1})}, {"x", 0.5}, {"y", 0.5}};
}

bool flag(const Clip &c, const char *key) { return c.raw.value(QLatin1String(key)).toBool(); }

// The speed ramp (SpeedRamp.swift): positions are in source seconds, the clip's speed in the middle.
struct Ramp {
    double inFrom, inTo, outFrom, outTo, startSpeed, endSpeed, mid;

    static double blend(double a, double b, double u)
    {
        const double e = u * u * (3 - 2 * u);
        return std::exp(std::log(a) + (std::log(b) - std::log(a)) * e);
    }

    double speed(double s) const
    {
        if (s < inTo)
            return s <= inFrom ? startSpeed : blend(startSpeed, mid, (s - inFrom) / (inTo - inFrom));
        if (s > outFrom)
            return s >= outTo ? endSpeed : blend(mid, endSpeed, (s - outFrom) / (outTo - outFrom));
        return mid;
    }

    double piece(double a, double b) const
    {
        if (!(b > a))
            return 0;
        const double va = speed(a), vb = speed(b), vm = speed((a + b) / 2);
        if (std::abs(va - vb) < 1e-12 && std::abs(va - vm) < 1e-12)
            return (b - a) / va;
        constexpr int n = 24;
        const double h = (b - a) / n;
        double sum = 1 / va + 1 / vb;
        for (int i = 1; i < n; ++i)
            sum += (i % 2 == 0 ? 2 : 4) / speed(a + i * h);
        return sum * h / 3;
    }

    // Timeline seconds that playing from s0 to s1 takes.
    double span(double s0, double s1) const
    {
        if (s1 < s0)
            return -span(s1, s0);
        double total = 0, a = s0;
        for (double m : {inFrom, inTo, outFrom, outTo, s1}) {
            if (!(m > a))
                continue;
            const double b = std::min(m, s1);
            total += piece(a, b);
            a = b;
            if (a >= s1)
                break;
        }
        return total;
    }

    // The source position reached after playing dt timeline seconds from s0.
    double source(double s0, double dt) const
    {
        if (std::abs(dt) < 1e-12)
            return s0;
        const bool forward = dt > 0;
        double left = std::abs(dt), a = s0;
        QList<double> stops;
        for (double m : {inFrom, inTo, outFrom, outTo})
            if (forward ? m > s0 : m < s0)
                stops.append(m);
        std::sort(stops.begin(), stops.end());
        if (!forward)
            std::reverse(stops.begin(), stops.end());
        for (double m : std::as_const(stops)) {
            const double t = std::abs(span(a, m));
            if (t >= left) {
                double lo = 0, hi = 1;
                for (int i = 0; i < 40; ++i) {
                    const double k = (lo + hi) / 2;
                    if (std::abs(span(a, a + (m - a) * k)) < left)
                        lo = k;
                    else
                        hi = k;
                }
                return a + (m - a) * (lo + hi) / 2;
            }
            left -= t;
            a = m;
        }
        return a + (forward ? 1 : -1) * left * speed(forward ? a + 1e-9 : a - 1e-9);
    }
};

double safeSpeed(const Clip &c) { return c.speed > 0 ? c.speed : 1; }

std::optional<Ramp> rampOf(const Clip &c)
{
    const QJsonValue v = c.raw.value(QLatin1String("ramp"));
    if (!v.isObject() || !playsSource(c))
        return std::nullopt;
    const QJsonObject o = v.toObject();
    Ramp r{o.value("inFrom").toDouble(), o.value("inTo").toDouble(), o.value("outFrom").toDouble(),
           o.value("outTo").toDouble(), o.value("startSpeed").toDouble(), o.value("endSpeed").toDouble(),
           safeSpeed(c)};
    if (!(r.startSpeed > 0) || !(r.endSpeed > 0))
        return std::nullopt;
    return r;
}

double timelineSpan(const Clip &c, double s0, double s1)
{
    if (const auto r = rampOf(c))
        return r->span(s0, s1);
    return (s1 - s0) / safeSpeed(c);
}

// ---------------------------------------------------------------------------------------------
// Keyframes (Keyframes.swift) on the raw "anim" object.

double keyT(const QJsonArray &keys, qsizetype i) { return keys.at(i).toObject().value("t").toDouble(); }
double keyV(const QJsonArray &keys, qsizetype i) { return keys.at(i).toObject().value("v").toDouble(); }

QJsonObject keyframe(double t, double v, const QString &easing = QStringLiteral("easeInOut"))
{
    return {{"t", t}, {"v", v}, {"ease", easing}, {"outInf", kDefaultInfluence}, {"inInf", kDefaultInfluence}};
}

QJsonArray fitKeys(QJsonArray keys, double length)
{
    if (keys.isEmpty() || keyT(keys, keys.size() - 1) <= length)
        return keys;
    const auto edge = keysValue(keys, length);
    for (qsizetype i = keys.size() - 1; i >= 0; --i)
        if (keyT(keys, i) >= length - kSameKey / 2)
            keys.removeAt(i);
    if (edge)
        keys.append(keyframe(length, *edge, QStringLiteral("linear")));
    return keys;
}

QJsonArray shiftKeys(const QJsonArray &keys, double d, double length)
{
    if (d == 0 || keys.isEmpty())
        return keys;
    const auto atStart = keysValue(keys, d);
    QString carried = QStringLiteral("easeInOut");
    for (const QJsonValue &k : keys)
        if (k.toObject().value("t").toDouble() <= d)
            carried = k.toObject().value("ease").toString(carried);
    QJsonArray out;
    for (const QJsonValue &k : keys) {
        QJsonObject o = k.toObject();
        const double t = o.value("t").toDouble() - d;
        if (t > kSameKey / 2) {
            o.insert("t", t);
            out.append(o);
        }
    }
    if (atStart && d > 0)
        out.prepend(keyframe(0, *atStart, carried));
    return fitKeys(out, length);
}

QJsonArray animKeys(const Clip &c, const char *prop)
{
    return c.raw.value("anim").toObject().value("tracks").toObject().value(QLatin1String(prop)).toObject()
        .value("keys").toArray();
}

// Stores one property's keys, dropping empty tracks and an empty animation.
void setAnimKeys(Clip &c, const char *prop, const QJsonArray &keys)
{
    QJsonObject anim = c.raw.value("anim").toObject();
    QJsonObject tracks = anim.value("tracks").toObject();
    const QLatin1String key(prop);
    if (keys.isEmpty()) {
        tracks.remove(key);
    } else {
        QJsonObject track = tracks.value(key).toObject();
        track.insert("keys", keys);
        tracks.insert(key, track);
    }
    if (tracks.isEmpty()) {
        c.raw.remove("anim");
    } else {
        anim.insert("tracks", tracks);
        c.raw.insert("anim", anim);
    }
}

// Keeps a clip's zoom, X/Y moves and keyframes on the same pictures after its head moved by `shift`
// (0 for a change of length only), inside the new length.
void adjustMotion(Clip &c, double shift)
{
    const double length = c.duration;
    if (c.raw.value("transform").isObject()) {
        QJsonObject transform = c.raw.value("transform").toObject();
        bool changed = false;
        for (const char *name : {"zoom", "xMove", "yMove"}) {
            if (!transform.value(QLatin1String(name)).isObject())
                continue;
            QJsonObject move = transform.value(QLatin1String(name)).toObject();
            double p[4] = {move.value("p1").toDouble(), move.value("p2").toDouble(), move.value("p3").toDouble(),
                           move.value("p4").toDouble()};
            double previous = 0;
            for (double &v : p) {
                v = std::max(previous, std::clamp(v - shift, 0.0, std::max(0.0, length)));
                previous = v;
            }
            const char *keys[4] = {"p1", "p2", "p3", "p4"};
            for (int i = 0; i < 4; ++i) {
                if (move.value(QLatin1String(keys[i])).toDouble() != p[i]) {
                    move.insert(QLatin1String(keys[i]), p[i]);
                    changed = true;
                }
            }
            transform.insert(QLatin1String(name), move);
        }
        if (changed)
            c.raw.insert("transform", transform);
    }

    const QJsonObject tracks = c.raw.value("anim").toObject().value("tracks").toObject();
    for (const QString &prop : tracks.keys()) {
        const QByteArray name = prop.toUtf8();
        const QJsonArray keys = animKeys(c, name.constData());
        const QJsonArray next = shift != 0 ? shiftKeys(keys, shift, length) : fitKeys(keys, length);
        if (next != keys)
            setAnimKeys(c, name.constData(), next);
    }
}

// ---------------------------------------------------------------------------------------------
// Queries over the live timeline (Project's extension in Project.swift).

const QList<Track> &tracksOf(const Project &p, const QString &kind)
{
    return kind == kAudio ? p.audioTracks : p.videoTracks;
}

QString trackKindOf(const Clip &c) { return c.kind == kAudio ? kAudio : kVideo; }

qsizetype trackIndex(const QList<Track> &tracks, const QString &id)
{
    for (qsizetype i = 0; i < tracks.size(); ++i)
        if (tracks[i].id == id)
            return i;
    return -1;
}

// What an edit on `ids` reaches: as in the Mac app, a clip on a locked track cannot be picked at all
// (not even to reach its partner), and picked clips bring their unlocked linked partners along.
QSet<QString> editable(const Project &p, const QStringList &ids)
{
    return unlocked(p, linked(p, unlocked(p, QSet<QString>(ids.begin(), ids.end()))));
}

bool busy(const Project &p, const QString &trackId, double start, double duration)
{
    for (const Clip &c : p.clips)
        if (c.trackId == trackId && c.start < start + duration - kEps && c.end() > start + kEps)
            return true;
    return false;
}

QString freeTrack(const Project &p, const QString &kind, double start, double duration)
{
    for (const Track &t : tracksOf(p, kind))
        if (!t.locked && !busy(p, t.id, start, duration))
            return t.id;
    return {};
}

// The earliest place at or after `time` on an open video track, preferring lower tracks on a tie.
std::optional<std::pair<QString, double>> firstFreeVideoSpot(const Project &p, double time, double duration)
{
    std::optional<std::pair<QString, double>> best;
    for (const Track &t : p.videoTracks) {
        if (t.locked)
            continue;
        QList<double> candidates{time};
        for (const Clip &c : p.clips)
            if (c.trackId == t.id && c.end() > time)
                candidates.append(c.end());
        std::sort(candidates.begin(), candidates.end());
        for (double start : std::as_const(candidates)) {
            if (busy(p, t.id, start, duration))
                continue;
            if (!best || start < best->second - 1e-9)
                best = std::make_pair(t.id, start);
            break;
        }
    }
    return best;
}

QString addTrackTo(Project &p, const QString &kind)
{
    Track t;
    t.id = newId();
    t.kind = kind;
    (kind == kAudio ? p.audioTracks : p.videoTracks).append(t);
    return t.id;
}

// Allowed movement of a clip edge, ignoring the clips in `excluding`.
std::pair<double, double> trimLimits(const Project &p, const Clip &c, bool left, const QSet<QString> &excluding)
{
    const double minDur = std::max(kMinClip, 1 / p.fps);
    double prevEnd = 0, nextStart = std::numeric_limits<double>::infinity();
    for (const Clip &o : p.clips) {
        if (o.trackId != c.trackId || o.id == c.id || excluding.contains(o.id))
            continue;
        if (o.end() <= c.start + kEps)
            prevEnd = std::max(prevEnd, o.end());
        if (o.start >= c.end() - kEps)
            nextStart = std::min(nextStart, o.start);
    }
    if (left) {
        double lo = prevEnd - c.start;
        if (playsSource(c))
            lo = std::max(lo, -timelineSpan(c, 0, c.sourceStart));
        const double hi = c.duration - minDur;
        return {std::min(lo, hi), hi};
    }
    double hi = nextStart - c.end();
    if (const auto limit = sourceLimit(p, c))
        hi = std::min(hi, timelineSpan(c, c.sourceStart, *limit) - c.duration);
    const double lo = minDur - c.duration;
    return {lo, std::max(lo, hi)};
}

QStringList splitClips(Project &p, const QSet<QString> &ids, double t)
{
    const double minDur = 0.5 / p.fps;
    QStringList created;
    QHash<QString, QString> linkMap;
    const qsizetype count = p.clips.size();
    for (qsizetype i = 0; i < count; ++i) {
        const Clip c = p.clips.at(i);
        if (!ids.contains(c.id) || !(t > c.start + minDur) || !(t < c.end() - minDur))
            continue;
        Clip right = c;
        right.id = newId();
        right.fadeIn = 0;
        right.transitionIn.reset(); // the incoming transition stays with the piece that keeps the cut
        trimHead(right, t);
        if (c.linkId) {
            if (!linkMap.contains(*c.linkId))
                linkMap.insert(*c.linkId, newId());
            right.linkId = linkMap.value(*c.linkId);
        }
        p.clips[i].fadeOut = 0;
        trimTail(p.clips[i], t);
        p.clips.append(right);
        created.append(right.id);
    }
    return created;
}

// True when applying `changed` leaves nothing before zero and no two clips on a track overlapping.
bool fits(const Project &p, const QHash<QString, double> &starts)
{
    QHash<QString, QList<std::pair<Clip, bool>>> byTrack;
    for (Clip c : p.clips) {
        const bool moved = starts.contains(c.id);
        if (moved) {
            c.start = starts.value(c.id);
            if (c.start < -1e-9)
                return false;
        }
        byTrack[c.trackId].append({c, moved});
    }
    for (auto &group : byTrack) {
        std::sort(group.begin(), group.end(),
                  [](const auto &a, const auto &b) { return a.first.start < b.first.start; });
        for (qsizetype i = 0; i + 1 < group.size(); ++i)
            if ((group[i].second || group[i + 1].second) && group[i].first.end() > group[i + 1].first.start + kEps)
                return false;
    }
    return true;
}

// Pulls everything on a track from `time` onward left, linked clips too, as far as it fits.
void pullLeft(Project &p, const QString &trackId, double time, double amount)
{
    if (isLocked(p, trackId) || !(amount > 1e-9))
        return;
    QSet<QString> from;
    for (const Clip &c : std::as_const(p.clips))
        if (c.trackId == trackId && c.start >= time - kEps)
            from.insert(c.id);
    const QSet<QString> movers = unlocked(p, linked(p, from));
    if (movers.isEmpty())
        return;
    const auto moved = [&](double d) {
        QHash<QString, double> starts;
        for (const Clip &c : std::as_const(p.clips))
            if (movers.contains(c.id))
                starts.insert(c.id, c.start - d);
        return starts;
    };
    double d = amount;
    if (!fits(p, moved(d))) {
        double ok = 0, bad = d;
        for (int i = 0; i < 30; ++i) {
            const double mid = (ok + bad) / 2;
            if (fits(p, moved(mid)))
                ok = mid;
            else
                bad = mid;
        }
        d = snapFrame(p, ok) <= ok + 1e-9 ? snapFrame(p, ok) : ok;
        if (!fits(p, moved(d)))
            d = ok;
    }
    if (!(d > 1e-9))
        return;
    const QHash<QString, double> starts = moved(d);
    for (Clip &c : p.clips)
        if (starts.contains(c.id))
            c.start = starts.value(c.id);
}

// The picture clip that ends where `c` starts, on its track.
std::optional<Clip> previousTouching(const Project &p, const Clip &c)
{
    for (const Clip &o : p.clips)
        if (o.id != c.id && o.trackId == c.trackId && o.kind != kAudio && std::abs(o.end() - c.start) <= 0.5 / p.fps)
            return o;
    return std::nullopt;
}

// When there is too little unused footage around the cut for a dissolve, trims the incoming clip (and
// its sound) and closes the gap, so the transition uses real footage.
void makeRoomForTransition(Project &p, const QString &clipId)
{
    const double frame = 1 / p.fps;
    const Clip *found = findClip(p, clipId);
    if (!found)
        return;
    const Clip b = *found;
    if (!b.transitionIn || b.transitionIn->kind == QLatin1String("dipToBlack") || !playsSource(b) || rampOf(b)
        || isLocked(p, b.trackId))
        return;
    const auto a = previousTouching(p, b);
    if (!a || a->kind == kAudio)
        return;
    const double want = std::min({b.transitionIn->duration, a->duration, b.duration - frame});
    const double head = timelineSpan(b, 0, b.sourceStart);
    double tail = std::numeric_limits<double>::infinity();
    if (const auto limit = sourceLimit(p, *a))
        tail = std::max(0.0, timelineSpan(*a, a->sourceStart + sourceLength(*a), *limit));
    if (!(want > std::max(head, tail) + kEps))
        return;
    const double need = snapFrame(p, want - head);
    if (!(need > 1e-9) || !(b.duration - need >= frame))
        return;
    const QSet<QString> group = unlocked(p, linked(p, {b.id}));
    const double oldEnd = b.end();
    for (Clip &c : p.clips) {
        if (!group.contains(c.id) || !playsSource(c) || rampOf(c))
            continue;
        c.sourceStart += need * safeSpeed(c);
        c.duration -= need;
        clampFades(c);
    }
    pullLeft(p, b.trackId, oldEnd, need);
}

// Changes how clips play, each keeping its footage; later clips on the track stay butted together.
void retime(Project &p, const QSet<QString> &ids, double speed)
{
    const QList<Track> tracks = p.videoTracks + p.audioTracks;
    for (const Track &track : tracks) {
        QList<qsizetype> order;
        bool touched = false;
        for (qsizetype i = 0; i < p.clips.size(); ++i) {
            if (p.clips[i].trackId != track.id)
                continue;
            order.append(i);
            touched = touched || (ids.contains(p.clips[i].id) && playsSource(p.clips[i]));
        }
        if (!touched)
            continue;
        std::stable_sort(order.begin(), order.end(),
                         [&](qsizetype a, qsizetype b) { return p.clips[a].start < p.clips[b].start; });
        double shift = 0, prevEnd = 0;
        for (qsizetype i : std::as_const(order)) {
            Clip c = p.clips.at(i);
            if (ids.contains(c.id) && playsSource(c)) {
                const double before = c.duration;
                const double s0 = c.sourceStart, length = sourceLength(c);
                c.speed = speed;
                c.duration = std::max(snapFrame(p, timelineSpan(c, s0, s0 + length)), 1 / p.fps);
                clampFades(c);
                const auto limit = sourceLimit(p, c);
                if (limit && !rampOf(c) && c.sourceStart + sourceLength(c) > *limit + kEps)
                    c.duration = std::max(snapFrame(p, timelineSpan(c, c.sourceStart, *limit)), 1 / p.fps);
                c.start += shift;
                shift += c.duration - before;
            } else if (ids.contains(c.id)) {
                c.start += shift;
            }
            c.start = std::max(c.start, prevEnd);
            prevEnd = c.end();
            p.clips[i] = c;
        }
    }
}

bool anyCaptioned(const QList<Clip> &clips)
{
    return std::any_of(clips.begin(), clips.end(), [](const Clip &c) { return flag(c, "captioned"); });
}

void sanitize(Project &p)
{
    QSet<QString> tracks;
    for (const QList<Track> *list : {&p.videoTracks, &p.audioTracks})
        for (const Track &t : *list)
            tracks.insert(t.id);
    p.clips.removeIf([&](const Clip &c) { return !tracks.contains(c.trackId) || c.duration <= kEps; });
    for (Clip &c : p.clips) {
        c.start = std::max(0.0, c.start);
        clampFades(c);
        adjustMotion(c, 0);
    }
    // The caption track goes with the last captioned clip.
    if (!p.raw.value("captions").isObject() || anyCaptioned(p.clips))
        return;
    if (p.compositions)
        for (const Composition &comp : std::as_const(*p.compositions))
            if (p.activeCompId != comp.id && anyCaptioned(comp.clips))
                return;
    if (p.activeCompId && p.mainCompSnapshot && anyCaptioned(p.mainCompSnapshot->clips))
        return;
    p.raw.remove("captions");
    p.raw.remove("captionFixes");
}

// ---------------------------------------------------------------------------------------------
// Compositions

const char *const kCompExtras[] = {"camera3D", "light3D", "motionBlur"};

void copyKeys(const QJsonObject &from, QJsonObject &to)
{
    for (const char *key : kCompExtras) {
        const QJsonValue v = from.value(QLatin1String(key));
        if (v.isObject())
            to.insert(QLatin1String(key), v);
        else
            to.remove(QLatin1String(key));
    }
}

qsizetype indexOfComp(const Project &p, const QString &id)
{
    if (p.compositions)
        for (qsizetype i = 0; i < p.compositions->size(); ++i)
            if (p.compositions->at(i).id == id)
                return i;
    return -1;
}

// Writes the live timeline back into its stored composition (or into Main Comp's snapshot).
void syncActive(Project &p)
{
    Composition live;
    live.width = p.width;
    live.height = p.height;
    live.fps = p.fps;
    live.videoTracks = p.videoTracks;
    live.audioTracks = p.audioTracks;
    live.clips = p.clips;
    live.markers = p.markers;
    if (p.activeCompId) {
        const qsizetype i = indexOfComp(p, *p.activeCompId);
        if (i < 0)
            return;
        Composition &stored = (*p.compositions)[i];
        live.id = stored.id;
        live.name = stored.name;
        live.raw = stored.raw;
        copyKeys(p.raw, live.raw);
        stored = live;
    } else {
        live.id = p.mainCompSnapshot ? p.mainCompSnapshot->id : newId();
        live.name = QStringLiteral("Main Comp");
        if (p.mainCompSnapshot)
            live.raw = p.mainCompSnapshot->raw;
        copyKeys(p.raw, live.raw);
        p.mainCompSnapshot = live;
    }
}

void open(Project &p, const Composition &target)
{
    p.videoTracks = target.videoTracks;
    p.audioTracks = target.audioTracks;
    if (p.videoTracks.isEmpty())
        addTrackTo(p, kVideo);
    if (p.audioTracks.isEmpty())
        addTrackTo(p, kAudio);
    p.clips = target.clips;
    p.markers = target.markers;
    copyKeys(target.raw, p.raw);
}

bool switchComposition(Project &p, const std::optional<QString> &target)
{
    if (target == p.activeCompId)
        return false;
    if (target && indexOfComp(p, *target) < 0)
        return false;
    syncActive(p);
    if (target) {
        const Composition comp = p.compositions->at(indexOfComp(p, *target));
        open(p, comp);
    } else if (p.mainCompSnapshot) {
        const Composition main = *p.mainCompSnapshot;
        open(p, main);
    }
    p.activeCompId = target;
    return true;
}

QString freeCompositionName(const Project &p, const QString &prefix)
{
    QSet<QString> taken;
    if (p.compositions)
        for (const Composition &c : std::as_const(*p.compositions))
            taken.insert(c.name);
    qsizetype n = (p.compositions ? p.compositions->size() : 0) + 1;
    while (taken.contains(QStringLiteral("%1 %2").arg(prefix).arg(n)))
        ++n;
    return QStringLiteral("%1 %2").arg(prefix).arg(n);
}

// Removes clips matching `gone` from the live timeline, every composition and Main Comp.
template <typename Predicate>
void removeEverywhere(Project &p, Predicate gone)
{
    p.clips.removeIf(gone);
    if (p.compositions)
        for (Composition &c : *p.compositions)
            c.clips.removeIf(gone);
    if (p.mainCompSnapshot)
        p.mainCompSnapshot->clips.removeIf(gone);
}

// ---------------------------------------------------------------------------------------------
// Clip properties

Clip makeClip(const QString &kind, const QString &trackId, double start, double duration)
{
    Clip c;
    c.id = newId();
    c.trackId = trackId;
    c.kind = kind;
    c.start = start;
    c.duration = duration;
    c.raw.insert("color", colorJson({}));
    c.raw.insert("text", textJson(QStringLiteral("Text")));
    return c;
}

const char *animName(ClipProperty property)
{
    switch (property) {
    case ClipProperty::Opacity: return "opacity";
    case ClipProperty::Scale: return "scale";
    case ClipProperty::X: return "x";
    case ClipProperty::Y: return "y";
    case ClipProperty::Rotation: return "rotation";
    default: return nullptr;
    }
}

double staticValue(const Clip &c, ClipProperty property)
{
    const QJsonObject transform = c.raw.value("transform").toObject();
    const QJsonObject text = c.raw.value("text").toObject();
    const bool title = c.kind == QLatin1String("text");
    switch (property) {
    case ClipProperty::Opacity: return 1;
    case ClipProperty::Scale: return title ? 1 : transform.value("scale").toDouble(1);
    case ClipProperty::X: return title ? text.value("x").toDouble(0.5) - 0.5 : transform.value("x").toDouble();
    case ClipProperty::Y: return title ? text.value("y").toDouble(0.5) - 0.5 : transform.value("y").toDouble();
    case ClipProperty::Rotation: return c.raw.value("layer3D").toObject().value("rotZ").toDouble();
    case ClipProperty::AnchorX: return transform.value("anchorX").toDouble();
    case ClipProperty::AnchorY: return transform.value("anchorY").toDouble();
    default: return 0;
    }
}

void setTransformValue(Clip &c, const char *key, double value)
{
    QJsonObject t = c.raw.value("transform").toObject();
    for (const auto &[name, fallback] : {std::pair{"scale", 1.0}, std::pair{"x", 0.0}, std::pair{"y", 0.0}})
        if (!t.contains(QLatin1String(name)))
            t.insert(QLatin1String(name), fallback);
    t.insert(QLatin1String(key), value);
    // Fitted and centred with nothing else set is what "no transform" means.
    if (t.size() == 3 && t.value("scale").toDouble() == 1 && t.value("x").toDouble() == 0
        && t.value("y").toDouble() == 0)
        c.raw.remove("transform");
    else
        c.raw.insert("transform", t);
}

// The pivot is absent from the transform when centred, and a transform left neutral goes away.
bool setAnchorValue(Clip &c, const char *key, double value)
{
    QJsonObject t = c.raw.value("transform").toObject();
    if (t.value(QLatin1String(key)).toDouble() == value)
        return false;
    if (value == 0)
        t.remove(QLatin1String(key));
    else
        t.insert(QLatin1String(key), value);
    for (const auto &[name, fallback] : {std::pair{"scale", 1.0}, std::pair{"x", 0.0}, std::pair{"y", 0.0}})
        if (!t.contains(QLatin1String(name)))
            t.insert(QLatin1String(name), fallback);
    if (t.size() == 3 && t.value("scale").toDouble() == 1 && t.value("x").toDouble() == 0
        && t.value("y").toDouble() == 0)
        c.raw.remove("transform");
    else
        c.raw.insert("transform", t);
    return true;
}

// Scale, position, rotation and opacity, static or animated.
bool setVisual(Clip &c, ClipProperty property, double value, std::optional<double> atTime)
{
    const char *name = animName(property);
    QJsonArray keys = animKeys(c, name);
    const bool title = c.kind == QLatin1String("text");

    if (!keys.isEmpty()) {
        if (atTime) {
            const double local = std::clamp(*atTime - c.start, 0.0, c.duration);
            qsizetype i = 0;
            while (i < keys.size() && keyT(keys, i) < local - kSameKey)
                ++i;
            if (i < keys.size() && std::abs(keyT(keys, i) - local) < kSameKey) {
                QJsonObject k = keys.at(i).toObject();
                if (k.value("v").toDouble() == value)
                    return false;
                k.insert("v", value);
                keys.replace(i, k);
            } else {
                keys.insert(i, keyframe(local, value));
            }
        } else {
            if (keys.size() > 1)
                return false;
            QJsonObject k = keys.at(0).toObject();
            if (k.value("v").toDouble() == value)
                return false;
            const double neutral = property == ClipProperty::Opacity || property == ClipProperty::Scale ? 1 : 0;
            const bool onlyHereAsStatic = property == ClipProperty::Opacity || property == ClipProperty::Rotation
                || (property == ClipProperty::Scale && title);
            if (onlyHereAsStatic && value == neutral && k.value("t").toDouble() == 0) {
                keys.removeAt(0);
            } else {
                k.insert("v", value);
                keys.replace(0, k);
            }
        }
        setAnimKeys(c, name, keys);
        return true;
    }

    if (value == staticValue(c, property))
        return false;
    switch (property) {
    case ClipProperty::Scale:
        if (title)
            setAnimKeys(c, name, {keyframe(0, value)});
        else
            setTransformValue(c, "scale", value);
        break;
    case ClipProperty::X:
    case ClipProperty::Y: {
        const char *key = property == ClipProperty::X ? "x" : "y";
        if (title) {
            QJsonObject text = c.raw.contains("text") ? c.raw.value("text").toObject() : textJson(QStringLiteral("Text"));
            text.insert(QLatin1String(key), 0.5 + value);
            c.raw.insert("text", text);
        } else {
            setTransformValue(c, key, value);
        }
        break;
    }
    case ClipProperty::Rotation:
        if (QJsonObject layer = c.raw.value("layer3D").toObject(); layer.value("is3D").toBool()) {
            layer.insert("rotZ", value);
            c.raw.insert("layer3D", layer);
        } else {
            setAnimKeys(c, name, {keyframe(0, value)});
        }
        break;
    default: // Opacity has no static field: a single key holds it
        setAnimKeys(c, name, {keyframe(0, value)});
        break;
    }
    return true;
}

qsizetype keyIndex(const QJsonArray &keys, double u)
{
    for (qsizetype i = 0; i < keys.size(); ++i)
        if (std::abs(keyT(keys, i) - u) < kSameKey)
            return i;
    return -1;
}

void insertKey(QJsonArray &keys, const QJsonObject &key)
{
    qsizetype i = 0;
    while (i < keys.size() && keyT(keys, i) < key.value("t").toDouble())
        ++i;
    keys.insert(i, key);
}

// What a property shows at `atTime`. A title's keyed position is added to text.x / text.y by both
// renderers, so its unanimated base is a zero offset.
double shownValue(const Clip &c, const QString &track, double atTime)
{
    const double local = std::clamp(atTime - c.start, 0.0, c.duration);
    if (const auto v = keysValue(animKeys(c, track.toUtf8().constData()), local))
        return *v;
    if (track.startsWith("stylize.")) return c.raw.value("stylize").toObject().value(track.mid(8)).toDouble();
    if (track.startsWith("fx.")) return fx::baseValue(c.raw,track);
    if (adjust::tracks().contains(track))
        return c.raw.value("grade").toObject().value(adjust::tracks().value(track)).toDouble() / adjust::scale(track);
    if (c.kind == QLatin1String("text") && (track == QLatin1String("x") || track == QLatin1String("y")))
        return 0;
    if (track == QLatin1String("posZ") || track == QLatin1String("rotX") || track == QLatin1String("rotY"))
        return c.raw.value("layer3D").toObject().value(track).toDouble();
    if (track.startsWith("cam.")) {
        const QJsonObject cam = c.raw.value("camera3D").toObject();
        const QString field = track.mid(4);
        const double fallback = field == QLatin1String("fov") ? 50
                              : field == QLatin1String("dofFocus") ? 1000
                              : field == QLatin1String("dofAperture") ? 25
                              : field == QLatin1String("dofBlur") ? 100 : 0;
        return cam.value(field).toDouble(fallback);
    }
    if (track.startsWith("light.")) // a light that was never moved stands where the renderer puts it
        return c.raw.value("light3D").toObject().value(track.mid(6))
            .toDouble(track == "light.intensity" ? 1 : track == "light.posX" ? 400 : track == "light.posY" ? -400
                      : track == "light.posZ" ? -800 : 0);
    for (ClipProperty property : {ClipProperty::X, ClipProperty::Y, ClipProperty::Scale, ClipProperty::Rotation,
                                  ClipProperty::Opacity})
        if (track == QLatin1String(animName(property)))
            return staticValue(c, property);
    return 0;
}

// One entry of a title style patch; returns false when it changes nothing or is not valid.
bool applyStyle(QJsonObject &text, const QString &key, const QVariant &value)
{
    const auto set = [](QJsonObject &o, const char *name, const QJsonValue &v) {
        if (o.value(QLatin1String(name)) == v)
            return false;
        o.insert(QLatin1String(name), v);
        return true;
    };
    const auto number = [&](QJsonObject &o, const char *name, double lo, double hi) {
        bool ok = false;
        const double v = value.toDouble(&ok);
        return ok && std::isfinite(v) && set(o, name, std::clamp(v, lo, hi));
    };
    if (key.startsWith("anim.")) {
        QJsonObject anim = text.value("animation").toObject();
        const QString field = key.mid(5);
        if (field == "preset" && value.toString().isEmpty()) {
            if (!text.contains("animation"))
                return false;
            text.remove("animation");
            return true;
        }
        if (field == "preset" && QStringList{"fade","rise","drop","slide","pop","typewriter"}.contains(value.toString()))
            set(anim, "preset", value.toString());
        else if (field == "unit" && QStringList{"character","word","line"}.contains(value.toString()))
            set(anim, "unit", value.toString());
        else if (field == "duration")
            number(anim, "duration", .05, 3);
        else if (field == "stagger")
            number(anim, "stagger", 0, 1);
        else if (field == "distance")
            number(anim, "distance", 0, 300);
        else if (field == "animateOut")
            set(anim, "animateOut", value.toBool());
        else
            return false;
        return !anim.isEmpty() && set(text, "animation", anim);
    }
    const auto rgba = [&](QJsonObject &o) {
        const QVariantList list = value.toList();
        if (list.size() != 4)
            return false;
        double v[4];
        for (int i = 0; i < 4; ++i) {
            bool ok = false;
            v[i] = list.at(i).toDouble(&ok);
            if (!ok || !std::isfinite(v[i]))
                return false;
        }
        return set(o, "color", colorJson({v[0], v[1], v[2], v[3]}));
    };

    if (key == QLatin1String("fontName"))
        return set(text, "fontName", value.toString());
    if (key == QLatin1String("bold"))
        return set(text, "bold", value.toBool());
    if (key == QLatin1String("size"))
        return number(text, "size", 12, 600);
    if (key == QLatin1String("color"))
        return rgba(text);

    const bool outline = key.startsWith(QLatin1String("outline"));
    if (!outline && !key.startsWith(QLatin1String("shadow")))
        return false;
    const QLatin1String group(outline ? "outline" : "shadow");
    const QString field = key.mid(group.size());
    const bool exists = text.value(group).isObject();
    if (field == QLatin1String("On") && !exists && !value.toBool())
        return false;
    QJsonObject o = text.value(group).toObject();
    QJsonObject full = outline
        ? QJsonObject{{"on", true}, {"color", colorJson({0, 0, 0, 1})}, {"width", 6}}
        : QJsonObject{{"on", true}, {"color", colorJson({0, 0, 0, 1})}, {"opacity", 0.6}, {"blur", 14}, {"distance", 5}};
    for (auto it = o.constBegin(); it != o.constEnd(); ++it)
        full.insert(it.key(), it.value());

    bool changed = false;
    if (field == QLatin1String("On"))
        changed = set(full, "on", value.toBool()) || !exists;
    else if (field == QLatin1String("Color"))
        changed = rgba(full);
    else if (outline && field == QLatin1String("Width"))
        changed = number(full, "width", 1, 40);
    else if (!outline && field == QLatin1String("Opacity"))
        changed = number(full, "opacity", 0, 1);
    else if (!outline && field == QLatin1String("Blur"))
        changed = number(full, "blur", 0, 60);
    else if (!outline && field == QLatin1String("Distance"))
        changed = number(full, "distance", 0, 60);
    if (changed)
        text.insert(group, full);
    return changed;
}

} // namespace

// ---------------------------------------------------------------------------------------------
// The editing primitives that media/localimprove.cpp shares (editops.h).
namespace editops {

QString newId() { return QUuid::createUuid().toString(QUuid::WithoutBraces).toUpper(); }

bool playsSource(const Clip &c) { return (c.kind == kVideo || c.kind == kAudio) && !flag(c, "freeze"); }

double sourceTime(const Clip &c, double t)
{
    if (const auto r = rampOf(c))
        return r->source(c.sourceStart, t - c.start);
    return c.sourceStart + (t - c.start) * safeSpeed(c);
}

double sourceLength(const Clip &c)
{
    return rampOf(c) ? sourceTime(c, c.end()) - c.sourceStart : c.duration * safeSpeed(c);
}

void clampFades(Clip &c)
{
    c.fadeIn = std::min(std::max(0.0, c.fadeIn), c.duration);
    c.fadeOut = std::min(std::max(0.0, c.fadeOut), c.duration - c.fadeIn);
}

void trimHead(Clip &c, double t)
{
    const double d = t - c.start;
    const double newSource = sourceTime(c, t);
    c.start = t;
    c.duration -= d;
    if (playsSource(c))
        c.sourceStart = std::max(0.0, newSource);
    else if (c.precompId)
        c.sourceStart = std::max(0.0, c.sourceStart + d);
    clampFades(c);
    adjustMotion(c, d);
}

void trimTail(Clip &c, double t)
{
    c.duration = t - c.start;
    clampFades(c);
    adjustMotion(c, 0);
}

double snapFrame(const Project &p, double t) { return std::round(t * p.fps) / p.fps; }

qsizetype indexOfClip(const Project &p, const QString &id)
{
    for (qsizetype i = 0; i < p.clips.size(); ++i)
        if (p.clips[i].id == id)
            return i;
    return -1;
}

const Clip *findClip(const Project &p, const QString &id)
{
    const qsizetype i = indexOfClip(p, id);
    return i < 0 ? nullptr : &p.clips.at(i);
}

const Track *findTrack(const Project &p, const QString &id)
{
    for (const QList<Track> *list : {&p.videoTracks, &p.audioTracks})
        for (const Track &t : *list)
            if (t.id == id)
                return &t;
    return nullptr;
}

bool isLocked(const Project &p, const QString &trackId)
{
    const Track *t = findTrack(p, trackId);
    return t && t->locked;
}

// The clips named plus everything linked to them.
QSet<QString> linked(const Project &p, const QSet<QString> &ids)
{
    QSet<QString> links, out;
    for (const Clip &c : p.clips) {
        if (!ids.contains(c.id))
            continue;
        out.insert(c.id);
        if (c.linkId)
            links.insert(*c.linkId);
    }
    for (const Clip &c : p.clips)
        if (c.linkId && links.contains(*c.linkId))
            out.insert(c.id);
    return out;
}

QSet<QString> unlocked(const Project &p, const QSet<QString> &ids)
{
    QSet<QString> out;
    for (const Clip &c : p.clips)
        if (ids.contains(c.id) && !isLocked(p, c.trackId))
            out.insert(c.id);
    return out;
}

std::optional<double> sourceLimit(const Project &p, const Clip &c)
{
    if (!playsSource(c) || !c.assetId)
        return std::nullopt;
    const MediaAsset *a = p.asset(*c.assetId);
    return a ? std::optional<double>(a->duration) : std::nullopt;
}

// Overwrite edit: the clips in `keep` win, anything underneath is trimmed, split or removed.
void resolveOverlaps(Project &p, const QSet<QString> &keep)
{
    struct Piece {
        QString id, group;
    };
    QList<Piece> rights;
    QList<Clip> winners;
    for (const Clip &c : std::as_const(p.clips))
        if (keep.contains(c.id))
            winners.append(c);

    for (const Clip &m : std::as_const(winners)) {
        QList<Clip> result;
        result.reserve(p.clips.size() + 1);
        for (Clip c : std::as_const(p.clips)) {
            if (keep.contains(c.id) || c.trackId != m.trackId || c.end() <= m.start + kEps
                || c.start >= m.end() - kEps) {
                result.append(c);
                continue;
            }
            const bool head = c.start < m.start - kEps;
            const bool tail = c.end() > m.end() + kEps;
            if (head && tail) {
                Clip right = c;
                right.id = newId();
                right.linkId.reset();
                right.transitionIn.reset();
                if (c.linkId)
                    rights.append({right.id, QStringLiteral("%1|%2|%3")
                                                 .arg(*c.linkId)
                                                 .arg(std::llround(m.start * 1000))
                                                 .arg(std::llround(m.end() * 1000))});
                right.fadeIn = 0;
                trimHead(right, m.end());
                c.fadeOut = 0;
                trimTail(c, m.start);
                result.append(c);
                result.append(right);
            } else if (head) {
                trimTail(c, m.start);
                result.append(c);
            } else if (tail) {
                trimHead(c, m.end());
                result.append(c);
            }
        }
        p.clips = result;
    }

    // A linked pair split by the same drop: the two right-hand pieces are linked to each other.
    QHash<QString, QStringList> groups;
    for (const Piece &piece : std::as_const(rights))
        groups[piece.group].append(piece.id);
    for (const QStringList &ids : std::as_const(groups)) {
        QSet<QString> kinds;
        for (const QString &id : ids)
            if (const Clip *c = findClip(p, id))
                kinds.insert(trackKindOf(*c));
        if (ids.size() < 2 || kinds.size() < 2)
            continue;
        const QString link = newId();
        for (const QString &id : ids)
            if (const qsizetype i = indexOfClip(p, id); i >= 0)
                p.clips[i].linkId = link;
    }
}

} // namespace editops

// ---------------------------------------------------------------------------------------------
// Document and history

EditSession::EditSession() { newProject(); }

void EditSession::reset()
{
    m_undo.clear();
    m_redo.clear();
    m_gesture.reset();
    m_revision = m_savedRevision = ++m_counter;
    m_libraryRevision = m_savedLibraryRevision = ++m_counter;
}

void EditSession::newProject(int width, int height, double fps)
{
    Document document;
    Project &p = document.project;
    if (width >= 1 && width <= 16384)
        p.width = width;
    if (height >= 1 && height <= 16384)
        p.height = height;
    if (std::isfinite(fps) && fps >= 1 && fps <= 1000)
        p.fps = fps;
    for (int i = 0; i < 2; ++i) {
        addTrackTo(p, kVideo);
        addTrackTo(p, kAudio);
    }
    m_document = document;
    m_filePath.clear();
    reset();
}

bool EditSession::load(const QString &filePath, QString *error)
{
    std::optional<Document> document = loadProject(filePath, error);
    if (!document)
        return false;
    setDocument(std::move(*document), filePath);
    return true;
}

void EditSession::setDocument(Document document, const QString &filePath)
{
    m_document = std::move(document);
    m_filePath = filePath;
    reset();
}

bool EditSession::save(const QString &filePath, QString *error)
{
    commitGesture();
    const QString folder = QFileInfo(filePath).absolutePath();
    const QDir dir(folder);
    // Assets imported in this session have no relativePath yet; the Mac app relies on it after a move.
    for (MediaAsset &a : m_document.project.assets) {
        if (a.relativePath || !QDir::isAbsolutePath(a.path) || !QFileInfo::exists(a.path))
            continue;
        const QString relative = dir.relativeFilePath(a.path);
        if (!QDir::isAbsolutePath(relative))
            a.relativePath = relative;
    }
    const QString previous = m_filePath.isEmpty() ? QString() : QFileInfo(m_filePath).absolutePath();
    if (!saveProject(m_document, filePath, previous, error))
        return false;
    m_filePath = filePath;
    markSaved();
    return true;
}

void EditSession::markSaved()
{
    m_savedRevision = m_revision;
    m_savedLibraryRevision = m_libraryRevision;
}

// Runs one edit. The body changes a copy and returns false to abandon it.
template <typename Body>
bool EditSession::edit(const QString &name, bool drag, Body body)
{
    const bool replay = drag && m_gesture;
    if (replay) {
        restore(m_gesture->project);
        m_revision = m_gesture->revision;
    }
    Project p = m_document.project;
    if (!body(p))
        return false;
    sanitize(p);
    if (same(p, m_document.project))
        return false;
    if (!m_gesture)
        pushUndo(m_document.project, m_revision, name);
    m_redo.clear();
    m_document.project = std::move(p);
    m_revision = ++m_counter;
    return true;
}

Clip EditSession::blankClip(const QString &kind, const QString &trackId, double start, double duration)
{
    return makeClip(kind, trackId, start, duration);
}

bool EditSession::change(const QString &name, const std::function<bool(Project &)> &body)
{
    return edit(name, false, [&body](Project &p) { return body(p); });
}

void EditSession::recordMagicPrompt(const QString &text, const QString &tab)
{
    const QString t = text.trimmed();
    if (t.isEmpty())
        return;
    // MagicHistory of the Mac: the last 20, each once, the newest first; the date in the seconds of
    // the Swift reference date, so the Mac app reads the same file back.
    if (!m_document.project.magicHistory)
        m_document.project.magicHistory = QList<QJsonObject>();
    QList<QJsonObject> list = *m_document.project.magicHistory;
    list.erase(std::remove_if(list.begin(), list.end(),
                              [&](const QJsonObject &entry) {
                                  return entry.value("text").toString() == t;
                              }),
               list.end());
    QJsonObject entry;
    entry.insert("text", t);
    entry.insert("tab", tab);
    entry.insert("date", double(QDateTime::currentMSecsSinceEpoch() / 1000 - 978307200));
    list.prepend(entry);
    while (list.size() > 20)
        list.removeLast();
    m_document.project.magicHistory = list;
    ++m_revision; // unsaved work, but not an undo step (Mac EditorModel.addMagicPrompt)
}

void EditSession::pushUndo(Project before, quint64 revision, const QString &name)
{
    m_undo.append({std::move(before), revision, name, {}});
    if (m_undo.size() > kUndoLimit)
        m_undo.removeFirst();
}

// Puts an earlier timeline back. The library is not undone (as in the Mac app): assets keep their
// current form, only those a step deleted come back.
void EditSession::restore(Project project)
{
    const Project &now = m_document.project;
    if (now.raw.contains("folders"))
        project.raw.insert("folders", now.raw.value("folders"));
    QHash<QString, MediaAsset> current;
    QSet<QString> earlier;
    for (const MediaAsset &a : now.assets)
        current.insert(a.id, a);
    for (MediaAsset &a : project.assets) {
        earlier.insert(a.id);
        if (current.contains(a.id))
            a = current.value(a.id);
    }
    for (const MediaAsset &a : now.assets)
        if (!earlier.contains(a.id))
            project.assets.append(a);
    for (const char *key : {"folders", "hiddenMedia", "magicHistory"}) {
        const QJsonValue v = now.raw.value(QLatin1String(key));
        if (!v.isUndefined())
            project.raw.insert(QLatin1String(key), v);
    }
    m_document.project = std::move(project);
}

QString EditSession::undoName() const
{
    if (m_gesture && m_gesture->revision != m_revision)
        return m_gesture->name;
    return m_undo.isEmpty() ? QString() : m_undo.last().name;
}

QString EditSession::redoName() const { return m_redo.isEmpty() ? QString() : m_redo.last().name; }

bool EditSession::undo()
{
    commitGesture();
    if (m_undo.isEmpty())
        return false;
    Step step = m_undo.takeLast();
    QSet<QString> known;
    for (const MediaAsset &a : std::as_const(step.project.assets))
        known.insert(a.id);
    m_redo.append({m_document.project, m_revision, step.name, known});
    restore(std::move(step.project));
    m_revision = step.revision;
    return true;
}

bool EditSession::redo()
{
    commitGesture();
    if (m_redo.isEmpty())
        return false;
    Step step = m_redo.takeLast();
    // Assets the step deleted go again; everything else in the library stays as it is now.
    QSet<QString> deleted = step.knownAssets;
    for (const MediaAsset &a : std::as_const(step.project.assets))
        deleted.remove(a.id);
    QList<MediaAsset> library = m_document.project.assets;
    library.removeIf([&](const MediaAsset &a) { return deleted.contains(a.id); });
    pushUndo(m_document.project, m_revision, step.name);
    restore(std::move(step.project));
    m_document.project.assets = library;
    m_revision = step.revision;
    return true;
}

void EditSession::beginGesture(const QString &name)
{
    commitGesture();
    m_gesture = Gesture{m_document.project, m_revision, name};
}

void EditSession::commitGesture()
{
    if (!m_gesture)
        return;
    Gesture gesture = std::move(*m_gesture);
    m_gesture.reset();
    if (same(gesture.project, m_document.project)) {
        m_revision = gesture.revision;
        return;
    }
    pushUndo(std::move(gesture.project), gesture.revision, gesture.name);
    m_redo.clear();
}

void EditSession::cancelGesture()
{
    if (!m_gesture)
        return;
    Gesture gesture = std::move(*m_gesture);
    m_gesture.reset();
    restore(std::move(gesture.project));
    m_revision = gesture.revision;
}

// ---------------------------------------------------------------------------------------------
// Compositions

QString EditSession::activeCompositionId() const { return project().activeCompId.value_or(QString()); }

Composition EditSession::activeComposition() const { return project().view(activeCompositionId()); }

bool EditSession::setActiveComposition(const QString &compId)
{
    commitGesture();
    const std::optional<QString> target = compId.isEmpty() ? std::nullopt : std::optional<QString>(compId);
    return edit(compId.isEmpty() ? QStringLiteral("Main Comp") : QStringLiteral("Open Composition"), false,
                [&](Project &p) { return switchComposition(p, target); });
}

QString EditSession::precompose(const QStringList &clipIds, const QString &name)
{
    QString compId;
    const bool done = edit(QStringLiteral("Pre-compose"), false, [&](Project &p) {
        const QSet<QString> ids = editable(p, clipIds);
        QList<Clip> picked;
        for (const Clip &c : std::as_const(p.clips))
            if (ids.contains(c.id))
                picked.append(c);
        if (picked.isEmpty())
            return false;
        double minStart = picked.first().start, maxEnd = picked.first().end();
        QSet<QString> usedVideo, usedAudio;
        for (const Clip &c : std::as_const(picked)) {
            minStart = std::min(minStart, c.start);
            maxEnd = std::max(maxEnd, c.end());
            (c.kind == kAudio ? usedAudio : usedVideo).insert(c.trackId);
        }
        const double duration = std::max(kMinClip, maxEnd - minStart);

        Composition comp;
        comp.id = newId();
        comp.name = name.trimmed().isEmpty() ? freeCompositionName(p, QStringLiteral("Pre-comp")) : name.trimmed();
        comp.width = p.width;
        comp.height = p.height;
        comp.fps = p.fps;
        for (const Track &t : std::as_const(p.videoTracks))
            if (usedVideo.contains(t.id))
                comp.videoTracks.append(t);
        for (const Track &t : std::as_const(p.audioTracks))
            if (usedAudio.contains(t.id))
                comp.audioTracks.append(t);
        const QString original = comp.videoTracks.isEmpty() ? QString() : comp.videoTracks.first().id;
        const auto plainTrack = [](const QString &kind) {
            Track t;
            t.id = newId();
            t.kind = kind;
            return t;
        };
        if (comp.videoTracks.isEmpty())
            comp.videoTracks.append(plainTrack(kVideo));
        if (comp.audioTracks.isEmpty())
            comp.audioTracks.append(plainTrack(kAudio));
        for (Clip c : std::as_const(picked)) {
            c.start = std::max(0.0, c.start - minStart);
            comp.clips.append(c);
        }
        copyKeys(p.raw, comp.raw);
        if (!p.compositions)
            p.compositions = QList<Composition>();
        p.compositions->append(comp);

        p.clips.removeIf([&](const Clip &c) { return ids.contains(c.id); });
        QString target;
        if (!original.isEmpty() && !busy(p, original, minStart, duration))
            target = original;
        if (target.isEmpty())
            target = freeTrack(p, kVideo, minStart, duration);
        if (target.isEmpty())
            target = addTrackTo(p, kVideo);
        Clip layer = makeClip(QStringLiteral("solid"), target, minStart, duration);
        layer.raw.insert("color", colorJson({0, 0, 0, 0}));
        layer.precompId = comp.id;
        p.clips.append(layer);
        compId = comp.id;
        return true;
    });
    return done ? compId : QString();
}

QString EditSession::createComposition(const QString &name)
{
    commitGesture();
    QString compId;
    const bool done = edit(QStringLiteral("New Composition"), false, [&](Project &p) {
        Composition comp;
        comp.id = newId();
        comp.name = name.trimmed().isEmpty() ? freeCompositionName(p, QStringLiteral("Comp")) : name.trimmed();
        comp.width = p.width;
        comp.height = p.height;
        comp.fps = p.fps;
        const auto plainTrack = [](const QString &kind) {
            Track t;
            t.id = newId();
            t.kind = kind;
            return t;
        };
        comp.videoTracks.append(plainTrack(kVideo));
        comp.videoTracks.append(plainTrack(kVideo));
        comp.audioTracks.append(plainTrack(kAudio));
        copyKeys(p.raw, comp.raw);
        if (!p.compositions)
            p.compositions = QList<Composition>();
        p.compositions->append(comp);
        compId = comp.id;
        switchComposition(p, std::optional<QString>(comp.id));
        return true;
    });
    return done ? compId : QString();
}

bool EditSession::renameComposition(const QString &compId, const QString &name)
{
    return edit(QStringLiteral("Rename Composition"), false, [&](Project &p) {
        const qsizetype i = indexOfComp(p, compId);
        const QString title = name.trimmed();
        if (i < 0 || title.isEmpty())
            return false;
        (*p.compositions)[i].name = title;
        return true;
    });
}

bool EditSession::deleteComposition(const QString &compId)
{
    commitGesture();
    return edit(QStringLiteral("Delete Composition"), false, [&](Project &p) {
        if (indexOfComp(p, compId) < 0)
            return false;
        if (p.activeCompId == compId)
            switchComposition(p, std::nullopt);
        p.compositions->removeAt(indexOfComp(p, compId));
        if (p.compositions->isEmpty())
            p.compositions.reset();
        removeEverywhere(p, [&](const Clip &c) { return c.precompId == compId; });
        return true;
    });
}

bool EditSession::setSequence(int width, int height, double fps)
{
    if (width < 1 || height < 1 || width > 16384 || height > 16384 || !std::isfinite(fps) || fps < 1 || fps > 1000)
        return false;
    return edit(QStringLiteral("Sequence Settings"), false, [&](Project &p) {
        if (p.width == width && p.height == height && p.fps == fps)
            return false;
        p.width = width;
        p.height = height;
        p.fps = fps;
        p.settingsLocked = true;
        return true;
    });
}

// ---------------------------------------------------------------------------------------------
// Media

QString EditSession::addAsset(MediaAsset asset)
{
    if (asset.id.isEmpty())
        asset.id = newId();
    const bool knownKind = asset.kind == kVideo || asset.kind == kAudio || asset.kind == QLatin1String("image")
        || asset.kind == QLatin1String("model3D");
    if (!isUuid(asset.id) || project().asset(asset.id) || !knownKind || asset.path.isEmpty()
        || !validTime(asset.duration) || asset.duration < 0 || asset.width < 0 || asset.height < 0
        || asset.width > 1000000 || asset.height > 1000000 || !std::isfinite(asset.fps) || asset.fps < 0
        || asset.fps > 1e6)
        return {};
    if (asset.name.isEmpty())
        asset.name = QFileInfo(asset.path).completeBaseName();
    if (asset.resolvedPath.isEmpty()) {
        Project probe;
        probe.assets.append(asset);
        resolveMedia(probe, m_filePath.isEmpty() ? QString() : QFileInfo(m_filePath).absolutePath());
        asset.resolvedPath = probe.assets.first().resolvedPath;
    }
    m_document.project.assets.append(asset);
    m_libraryRevision = ++m_counter;
    return asset.id;
}

bool EditSession::removeAsset(const QString &assetId) { return removeAssets({assetId}); }

bool EditSession::removeAssets(const QStringList &assetIds)
{
    commitGesture();
    return edit(QStringLiteral("Delete Media"), false, [&](Project &p) {
        const qsizetype removed = p.assets.removeIf([&](const MediaAsset &a) { return assetIds.contains(a.id); });
        if (!removed)
            return false;
        removeEverywhere(p, [&](const Clip &c) { return c.assetId && assetIds.contains(*c.assetId); });
        return true;
    });
}

void EditSession::setLinkedFolders(const QJsonArray &folders)
{
    auto &raw = m_document.project.raw;
    if (raw.value("folders").toArray() == folders)
        return;
    raw.insert("folders", folders);
    m_libraryRevision = ++m_counter;
}

bool EditSession::updateAsset(const MediaAsset &asset)
{
    if (asset.path.isEmpty() || !validTime(asset.duration) || asset.duration < 0 || !std::isfinite(asset.fps))
        return false;
    for (MediaAsset &a : m_document.project.assets) {
        if (a.id != asset.id)
            continue;
        if (a.kind != asset.kind)
            return false; // its clips would no longer fit their tracks
        a = asset;
        m_libraryRevision = ++m_counter;
        return true;
    }
    return false;
}

// ---------------------------------------------------------------------------------------------
// Clips

QString EditSession::addClip(const QString &assetId, const QString &trackId, double start,
                             std::optional<double> sourceStart, std::optional<double> length)
{
    if (!validTime(start) || (sourceStart && (!validTime(*sourceStart) || *sourceStart < 0))
        || (length && (!validTime(*length) || *length <= 0)))
        return {};
    QString id;
    const bool done = edit(QStringLiteral("Add Clip"), false, [&](Project &p) {
        const MediaAsset *found = p.asset(assetId);
        if (!found)
            return false;
        const MediaAsset a = *found;
        const double at = std::max(0.0, snapFrame(p, start));
        const bool still = a.kind == QLatin1String("image") || a.kind == QLatin1String("model3D");
        const double from = still ? 0 : std::clamp(sourceStart.value_or(0), 0.0, std::max(0.0, a.duration - 1 / p.fps));
        double whole = a.kind == QLatin1String("image") ? kStillDuration : a.duration - from;
        if (length)
            whole = still ? *length : std::min(*length, a.duration - from);
        const double duration = std::max(1 / p.fps, std::floor(whole * p.fps + 1e-6) / p.fps);
        const QString kind = a.kind == kAudio ? kAudio : kVideo;

        QString target = trackId;
        if (!target.isEmpty()) {
            const Track *t = findTrack(p, target);
            if (!t || t->locked || t->kind != kind)
                return false;
        } else {
            target = freeTrack(p, kind, at, duration);
            if (target.isEmpty())
                target = addTrackTo(p, kind);
        }

        Clip clip = makeClip(a.kind, target, at, duration);
        clip.assetId = a.id;
        clip.sourceStart = from;
        if (a.kind == QLatin1String("model3D"))
            clip.raw.insert("layer3D", QJsonObject{{"is3D", true}});
        QSet<QString> added{clip.id};
        if (a.kind == kVideo && a.hasAudio) {
            QString sound = freeTrack(p, kAudio, at, duration);
            if (sound.isEmpty())
                sound = addTrackTo(p, kAudio);
            Clip audio = makeClip(kAudio, sound, at, duration);
            audio.assetId = a.id;
            audio.sourceStart = from;
            clip.linkId = newId();
            audio.linkId = clip.linkId;
            added.insert(audio.id);
            p.clips.append(clip);
            p.clips.append(audio);
        } else {
            p.clips.append(clip);
        }
        resolveOverlaps(p, added);
        id = clip.id;
        return true;
    });
    return done ? id : QString();
}

namespace {

// A solid or title: on the track asked for (overwriting), else in the first open space.
bool placeGenerated(Project &p, Clip &clip, const QString &trackId)
{
    if (!trackId.isEmpty()) {
        const Track *t = findTrack(p, trackId);
        if (!t || t->locked || t->kind != kVideo)
            return false;
        clip.trackId = trackId;
    } else if (const auto spot = firstFreeVideoSpot(p, clip.start, clip.duration)) {
        clip.trackId = spot->first;
        clip.start = spot->second;
    } else {
        clip.trackId = addTrackTo(p, kVideo);
    }
    p.clips.append(clip);
    resolveOverlaps(p, {clip.id});
    return true;
}

// Cameras, lights and null objects shape the scene at the playhead, so they never wait for a free moment
// later on: the topmost track free there, else a new one (Mac freeVideoTrackID).
bool placeRig(Project &p, Clip &clip)
{
    for (qsizetype i = p.videoTracks.size() - 1; i >= 0; --i)
        if (!p.videoTracks[i].locked && !busy(p, p.videoTracks[i].id, clip.start, clip.duration)) {
            clip.trackId = p.videoTracks[i].id;
            break;
        }
    if (clip.trackId.isEmpty())
        clip.trackId = addTrackTo(p, kVideo);
    p.clips.append(clip);
    return true;
}

} // namespace

namespace {
QJsonObject shapePreset(const QString &preset)
{
    const bool line = preset == "line", rounded = preset == "rounded";
    const bool rectangle = rounded || preset == "rectangle";
    if (!rectangle && !line && preset != "ellipse" && preset != "triangle" && preset != "polygon" && preset != "star")
        return {};
    return {{"kind", line || rounded ? QStringLiteral("rectangle") : preset},
            {"width", line ? .7 : rectangle ? .6 : .5},
            {"height", line ? .012 : rectangle ? .4 : .5},
            {"points", preset == "polygon" ? 6 : 5}, {"inner",45.}, {"corner",rounded ? 35. : 0.}};
}
}

QString EditSession::addShape(double start, const QString &preset)
{
    const QJsonObject spec = shapePreset(preset);
    if (!validTime(start) || spec.isEmpty())
        return {};
    QString id;
    const bool done = edit(QStringLiteral("Add Shape"), false, [&](Project &p) {
        Clip clip = makeClip(QStringLiteral("solid"), {}, std::max(0., snapFrame(p,start)), 5.);
        clip.raw.insert("color", colorJson({.64,.90,.21,1}));
        clip.raw.insert("shape", spec);
        id = clip.id;
        return placeGenerated(p, clip, {});
    });
    return done ? id : QString();
}

bool EditSession::setShape(const QString &clipId, const QString &field, const QVariant &value)
{
    return edit(QStringLiteral("Shape"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p,clipId);
        if (i<0 || isLocked(p,p.clips[i].trackId))
            return false;
        Clip &clip = p.clips[i];
        if (clip.kind != "solid" || clip.precompId || !clip.raw.value("shape").isObject())
            return false;
        QJsonObject spec = clip.raw.value("shape").toObject();
        if (field == "kind") {
            const auto preset = shapePreset(value.toString());
            if (preset.isEmpty())
                return false;
            spec.insert("kind",preset.value("kind"));
        } else if (field == "outlineColor") {
            const auto rgba = value.toList();
            if (rgba.size() != 4)
                return false;
            spec.insert(field,colorJson({rgba[0].toDouble(),rgba[1].toDouble(),rgba[2].toDouble(),1}));
        } else {
            bool ok=false;
            const double n=value.toDouble(&ok);
            if (!ok || !std::isfinite(n))
                return false;
            if (field=="points") spec.insert(field,qRound(std::clamp(n,3.,12.)));
            else if (field=="inner") spec.insert(field,std::clamp(n,10.,90.));
            else if (field=="corner" || field=="outline") spec.insert(field,std::clamp(n,0.,100.));
            else if (field=="width" || field=="height") spec.insert(field,std::clamp(n,.01,3.));
            else return false;
        }
        if (spec == clip.raw.value("shape").toObject())
            return false;
        clip.raw.insert("shape",spec);
        return true;
    });
}

QString EditSession::addParticles(double start, const QString &preset)
{
    // The Mac panel's presets (Particles.swift), each with its end colour; the solid's own
    // colour is the birth one.
    static const QHash<QString, QJsonObject> table{
        {"sparks", {{"sprite", "spark"}, {"rate", 60.}, {"life", 1.2}, {"speed", .55}, {"angle", 0.},
                    {"spread", 50.}, {"gravity", .6}, {"size", .022}, {"sizeEnd", .2}, {"x", .5}, {"y", .85},
                    {"endColor", QJsonObject{{"r", 1.}, {"g", .25}, {"b", .05}, {"a", 1.}}}}},
        {"snow", {{"sprite", "soft"}, {"rate", 45.}, {"life", 6.}, {"speed", .06}, {"angle", 180.},
                  {"spread", 40.}, {"gravity", .02}, {"size", .018}, {"sizeEnd", 1.}, {"x", .5}, {"y", -.05},
                  {"width", 1.1}, {"endColor", QJsonObject{{"r", 1.}, {"g", 1.}, {"b", 1.}, {"a", 1.}}},
                  {"fadeColor", false}, {"prewarm", true}}},
        {"embers", {{"sprite", "soft"}, {"rate", 35.}, {"life", 3.}, {"speed", .16}, {"angle", 0.},
                    {"spread", 60.}, {"gravity", -.05}, {"size", .02}, {"sizeEnd", .1}, {"x", .5}, {"y", 1.02},
                    {"width", .9}, {"endColor", QJsonObject{{"r", .9}, {"g", .1}, {"b", .02}, {"a", 1.}}},
                    {"prewarm", true}}},
        {"fireflies", {{"sprite", "soft"}, {"rate", 14.}, {"life", 5.}, {"speed", .05}, {"angle", 0.},
                       {"spread", 360.}, {"gravity", 0.}, {"size", .03}, {"sizeEnd", 1.}, {"x", .5}, {"y", .5},
                       {"width", .9}, {"endColor", QJsonObject{{"r", .7}, {"g", 1.}, {"b", .3}, {"a", 1.}}},
                       {"prewarm", true}}},
        {"stars", {{"sprite", "spark"}, {"rate", 25.}, {"life", 2.2}, {"speed", .22}, {"angle", 0.},
                   {"spread", 360.}, {"gravity", 0.}, {"size", .03}, {"sizeEnd", .1}, {"x", .5}, {"y", .5},
                   {"endColor", QJsonObject{{"r", 1.}, {"g", 1.}, {"b", 1.}, {"a", 1.}}}, {"fadeColor", false}}},
        {"confetti", {{"sprite", "square"}, {"rate", 70.}, {"life", 3.5}, {"speed", .35}, {"angle", 0.},
                      {"spread", 70.}, {"gravity", .55}, {"size", .016}, {"sizeEnd", 1.}, {"x", .5}, {"y", .1},
                      {"width", .2}, {"endColor", QJsonObject{{"r", .2}, {"g", .6}, {"b", 1.}, {"a", 1.}}}}},
    };
    const auto it = table.find(preset);
    if (!validTime(start) || it == table.constEnd())
        return {};
    static const QHash<QString, Rgba> births{
        {"sparks", {1., .85, .3}}, {"snow", {1., 1., 1.}},   {"embers", {1., .75, .3}},
        {"fireflies", {.95, 1., .6}}, {"stars", {1., 1., 1.}}, {"confetti", {1., .95, .5}},
    };
    QString id;
    const bool done = edit(QStringLiteral("Add Particles"), false, [&](Project &p) {
        Clip clip = makeClip(QStringLiteral("solid"), {}, std::max(0.0, snapFrame(p, start)), 5.0);
        clip.raw.insert("color", colorJson(births.value(preset, Rgba{1., 1., .6, 1.})));
        clip.raw.insert("particles", it.value());
        id = clip.id;
        return placeGenerated(p, clip, {});
    });
    return done ? id : QString();
}

bool EditSession::setParticles(const QString &clipId, const QString &field, const QVariant &value)
{
    return edit(QStringLiteral("Particles"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (c.precompId || c.kind != "solid" || !c.raw.value("particles").isObject())
            return false;
        if (field == "remove") {
            // The Mac's particles.remove: the solid stays, as a plain card.
            c.raw.remove(QStringLiteral("particles"));
            return true;
        }
        QJsonObject spec = c.raw.value("particles").toObject();
        if (field == "fadeColor" || field == "prewarm") {
            spec.insert(field, value.toBool());
        } else if (field == "sprite") {
            const QString sprite = value.toString();
            if (sprite != "soft" && sprite != "dot" && sprite != "spark" && sprite != "square")
                return false;
            spec.insert("sprite", sprite);
        } else if (field == "endColor") {
            const auto rgba = value.toList();
            if (rgba.size() != 4)
                return false;
            bool ok = true;
            double v[4];
            for (int k = 0; k < 4; ++k) {
                v[k] = rgba.at(k).toDouble(&ok);
                if (!ok || !std::isfinite(v[k]))
                    return false;
            }
            spec.insert("endColor", colorJson({v[0], v[1], v[2], std::clamp(v[3], 0., 1.)}));
        } else {
            bool ok = false;
            const double n = value.toDouble(&ok);
            if (!ok || !std::isfinite(n))
                return false;
            if (field == "rate") spec.insert(field, std::clamp(n, 1., 300.));
            else if (field == "life") spec.insert(field, std::clamp(n, .2, 8.));
            else if (field == "speed") spec.insert(field, std::clamp(n, 0., 10.));
            else if (field == "angle") spec.insert(field, std::clamp(n, -360., 360.));
            else if (field == "spread") spec.insert(field, std::clamp(n, 0., 360.));
            else if (field == "gravity") spec.insert(field, std::clamp(n, -5., 5.));
            else if (field == "size") spec.insert(field, std::clamp(n, .001, 1.));
            else if (field == "sizeEnd") spec.insert(field, std::clamp(n, 0., 3.));
            else if (field == "x" || field == "y") spec.insert(field, std::clamp(n, -1., 2.));
            else if (field == "width") spec.insert(field, std::clamp(n, 0., 2.));
            else if (field == "seed") spec.insert(field, qRound(std::clamp(n, 0., 1e6)));
            else return false;
        }
        if (spec == c.raw.value("particles").toObject())
            return false;
        c.raw.insert("particles", spec);
        return true;
    });
}

QString EditSession::addSolid(double start, const Rgba &color, double duration, const QString &trackId)
{
    if (!validTime(start) || !validTime(duration) || duration <= 0)
        return {};
    QString id;
    const bool done = edit(QStringLiteral("Add Solid"), false, [&](Project &p) {
        Clip clip = makeClip(QStringLiteral("solid"), {}, std::max(0.0, snapFrame(p, start)),
                             std::max(1 / p.fps, snapFrame(p, duration)));
        clip.raw.insert("color", colorJson(color));
        id = clip.id;
        return placeGenerated(p, clip, trackId);
    });
    return done ? id : QString();
}

QString EditSession::addTitle(const QString &text, double start, double duration, const QString &trackId){
    if (!validTime(start) || !validTime(duration) || duration <= 0)
        return {};
    QString id;
    const bool done = edit(QStringLiteral("Add Title"), false, [&](Project &p) {
        Clip clip = makeClip(QStringLiteral("text"), {}, std::max(0.0, snapFrame(p, start)),
                             std::max(1 / p.fps, snapFrame(p, duration)));
        clip.raw.insert("text", textJson(text));
        id = clip.id;
        return placeGenerated(p, clip, trackId);
    });
    return done ? id : QString();
}

bool EditSession::moveClips(const QStringList &clipIds, double deltaTime, int deltaTrack)
{
    if (clipIds.isEmpty() || !validTime(deltaTime))
        return false;
    return edit(QStringLiteral("Move"), true, [&](Project &p) {
        const QSet<QString> ids = editable(p, clipIds);
        if (ids.isEmpty())
            return false;
        const Clip *grabbed = findClip(p, clipIds.first());
        if (!grabbed || !ids.contains(grabbed->id))
            return false;
        const QString kind = trackKindOf(*grabbed);

        double delta = snapFrame(p, grabbed->start + deltaTime) - grabbed->start;
        if (deltaTime == 0)
            delta = 0;
        double earliest = std::numeric_limits<double>::infinity();
        qsizetype lowest = std::numeric_limits<qsizetype>::max(), highest = -1;
        for (const Clip &c : std::as_const(p.clips)) {
            if (!ids.contains(c.id))
                continue;
            earliest = std::min(earliest, c.start);
            if (trackKindOf(c) != kind)
                continue;
            const qsizetype i = trackIndex(tracksOf(p, kind), c.trackId);
            if (i < 0)
                return false;
            lowest = std::min(lowest, i);
            highest = std::max(highest, i);
        }
        delta = std::max(delta, -earliest);

        const qsizetype count = tracksOf(p, kind).size();
        const qsizetype shift = std::clamp<qsizetype>(deltaTrack, -lowest, count - highest);
        if (delta == 0 && shift == 0)
            return false;
        if (highest + shift >= count)
            addTrackTo(p, kind);
        const QList<Track> tracks = tracksOf(p, kind);
        for (Clip &c : p.clips) {
            if (!ids.contains(c.id))
                continue;
            c.start += delta;
            if (shift != 0 && trackKindOf(c) == kind) {
                const Track &target = tracks.at(trackIndex(tracks, c.trackId) + shift);
                if (target.locked)
                    return false;
                c.trackId = target.id;
            }
        }
        resolveOverlaps(p, ids);
        return true;
    });
}

namespace {

// Trims one edge of a clip and of the linked clips whose same edge is lined up with it.
bool trimEdge(Project &p, const QString &clipId, double to, bool left)
{
    const Clip *found = findClip(p, clipId);
    if (!found || isLocked(p, found->trackId))
        return false;
    const Clip c = *found;
    const auto edgeOf = [left](const Clip &x) { return left ? x.start : x.end(); };
    QSet<QString> group{c.id};
    for (const QString &id : unlocked(p, linked(p, {c.id}))) {
        const Clip *other = findClip(p, id);
        if (other && std::abs(edgeOf(*other) - edgeOf(c)) <= 0.5 / p.fps)
            group.insert(id);
    }
    double lo = -std::numeric_limits<double>::infinity(), hi = std::numeric_limits<double>::infinity();
    for (const Clip &x : std::as_const(p.clips)) {
        if (!group.contains(x.id))
            continue;
        const auto limits = trimLimits(p, x, left, group);
        lo = std::max(lo, limits.first);
        hi = std::min(hi, limits.second);
    }
    if (lo > hi)
        return false;
    const double delta = std::clamp(snapFrame(p, to) - edgeOf(c), lo, hi);
    if (!std::isfinite(delta) || std::abs(delta) < 1e-9)
        return false;
    for (Clip &x : p.clips) {
        if (!group.contains(x.id))
            continue;
        if (left)
            trimHead(x, x.start + delta);
        else
            trimTail(x, x.end() + delta);
    }
    return true;
}

} // namespace

bool EditSession::trimStart(const QString &clipId, double newStart)
{
    if (!validTime(newStart))
        return false;
    return edit(QStringLiteral("Trim Start"), true,
                [&](Project &p) { return trimEdge(p, clipId, newStart, true); });
}

bool EditSession::trimEnd(const QString &clipId, double newEnd)
{
    if (!validTime(newEnd))
        return false;
    return edit(QStringLiteral("Trim End"), true,
                [&](Project &p) { return trimEdge(p, clipId, newEnd, false); });
}

bool EditSession::trimSticky(const QString &clipId, double to, bool left)
{
    if (!validTime(to))
        return false;
    return edit(left ? QStringLiteral("Trim Start") : QStringLiteral("Trim End"), true, [&](Project &p) {
        const Clip *found = findClip(p, clipId);
        if (!found || isLocked(p, found->trackId))
            return false;
        const Clip c = *found;
        const auto edgeOf = [left](const Clip &x) { return left ? x.start : x.end(); };
        QSet<QString> group{c.id};
        for (const QString &id : unlocked(p, linked(p, {c.id}))) {
            const Clip *other = findClip(p, id);
            if (other && std::abs(edgeOf(*other) - edgeOf(c)) <= 0.5 / p.fps)
                group.insert(id);
        }
        if (left) {
            const double tolerance = 0.5 / p.fps;
            bool attached = false;
            for (const Clip &x : std::as_const(p.clips)) {
                if (!group.contains(x.id))
                    continue;
                attached = attached || x.start <= tolerance;
                for (const Clip &o : std::as_const(p.clips))
                    attached = attached || (!group.contains(o.id) && o.trackId == x.trackId
                                            && std::abs(o.end() - x.start) <= tolerance);
            }
            if (!attached)
                return trimEdge(p, clipId, to, true);
        }
        // Only the clips' own length and footage limit the edge; neighbours move out of the way.
        const double minDur = std::max(kMinClip, 1 / p.fps);
        double lo = -std::numeric_limits<double>::infinity(), hi = std::numeric_limits<double>::infinity();
        for (const Clip &x : std::as_const(p.clips)) {
            if (!group.contains(x.id))
                continue;
            if (left) {
                if (playsSource(x))
                    lo = std::max(lo, -timelineSpan(x, 0, x.sourceStart));
                hi = std::min(hi, x.duration - minDur);
            } else {
                lo = std::max(lo, minDur - x.duration);
                if (const auto limit = sourceLimit(p, x))
                    hi = std::min(hi, timelineSpan(x, x.sourceStart, *limit) - x.duration);
            }
        }
        if (lo > hi)
            return false;
        const auto changes = [&](double d) {
            QHash<QString, Clip> out;
            for (const Clip &x : std::as_const(p.clips)) {
                if (!group.contains(x.id))
                    continue;
                Clip y = x;
                if (left) {
                    trimHead(y, y.start + d);
                    y.start = x.start;
                } else {
                    trimTail(y, y.end() + d);
                }
                out.insert(y.id, y);
            }
            // Carry along whatever touches an end that moved, and what touches that in turn.
            struct Move { QString track; double oldEnd, newEnd; };
            QList<Move> queue;
            for (const Clip &x : std::as_const(p.clips))
                if (out.contains(x.id))
                    queue.append({x.trackId, x.end(), out.value(x.id).end()});
            QHash<QString, Clip> carried;
            const double touch = 0.5 / p.fps;
            for (qsizetype next = 0; next < queue.size() && next < 100000; ++next) {
                const Move move = queue.at(next);
                const double shift = move.newEnd - move.oldEnd;
                if (std::abs(shift) <= 1e-9 || isLocked(p, move.track))
                    continue;
                double nearest = std::numeric_limits<double>::infinity();
                for (const Clip &x : std::as_const(p.clips))
                    if (x.trackId == move.track && x.start >= move.oldEnd - touch)
                        nearest = std::min(nearest, x.start);
                bool reached = false;
                for (const Clip &x : std::as_const(p.clips))
                    reached = reached || (x.trackId == move.track && out.contains(x.id)
                                          && x.start >= move.oldEnd - touch && x.start <= nearest + 1e-9);
                if (reached)
                    continue;
                for (const Clip &x : std::as_const(p.clips)) {
                    if (x.trackId != move.track || out.contains(x.id) || x.start < move.oldEnd - touch
                        || x.start > nearest + 1e-9)
                        continue;
                    const bool touching = std::abs(x.start - move.oldEnd) <= touch;
                    const bool runInto = shift > 0 && x.start < move.newEnd - 1e-9;
                    if (!touching && !runInto)
                        continue;
                    const double s = move.newEnd - x.start;
                    for (const QString &id : linked(p, {x.id})) {
                        const Clip *m = findClip(p, id);
                        if (!m || out.contains(id))
                            continue;
                        const auto already = carried.constFind(id);
                        if (already != carried.constEnd() && already->start >= m->start + s - 1e-9)
                            continue;
                        Clip moved = *m;
                        moved.start += s;
                        queue.append({m->trackId, m->end(), moved.end()});
                        carried.insert(id, moved);
                    }
                }
            }
            out.insert(carried);
            return out;
        };
        // Nothing before zero, and no two clips of a track on top of each other.
        const auto fits = [&](const QHash<QString, Clip> &changed) {
            QList<Clip> all = p.clips;
            for (Clip &x : all)
                if (changed.contains(x.id))
                    x = changed.value(x.id);
            for (const Clip &a : std::as_const(all)) {
                if (!changed.contains(a.id))
                    continue;
                if (a.start < -1e-9)
                    return false;
                for (const Clip &b : std::as_const(all))
                    if (a.id != b.id && a.trackId == b.trackId && a.start < b.end() - 1e-6
                        && b.start < a.end() - 1e-6)
                        return false;
            }
            return true;
        };
        double d = std::clamp(snapFrame(p, to) - edgeOf(c), lo, hi);
        if (!std::isfinite(d))
            return false;
        QHash<QString, Clip> out = changes(d);
        if (!fits(out)) {
            // Something carried along would hit a clip that is not moving: go as far as fits.
            double ok = 0, bad = d;
            for (int i = 0; i < 40; ++i) {
                const double mid = (ok + bad) / 2;
                (fits(changes(mid)) ? ok : bad) = mid;
            }
            d = std::trunc(ok * p.fps) / p.fps;
            out = changes(d);
            if (!fits(out))
                return false;
        }
        if (std::abs(d) < 1e-9)
            return false;
        for (Clip &x : p.clips)
            if (out.contains(x.id))
                x = out.value(x.id);
        return true;
    });
}

QString EditSession::touchingBefore(const QString &clipId) const
{
    const Clip *c = findClip(project(), clipId);
    const auto before = c && c->kind != kAudio ? previousTouching(project(), *c) : std::nullopt;
    return before ? before->id : QString();
}

QString EditSession::touchingAfter(const QString &clipId) const
{
    const Clip *c = findClip(project(), clipId);
    if (!c || c->kind == kAudio)
        return {};
    for (const Clip &o : project().clips)
        if (o.id != c->id && o.trackId == c->trackId && o.kind != kAudio && std::abs(o.start - c->end()) <= 0.5 / project().fps)
            return o.id;
    return {};
}

std::optional<std::pair<double, double>> EditSession::transitionSpan(const QString &clipId) const
{
    const Project &p = project();
    const Clip *b = findClip(p, clipId);
    if (!b || !b->transitionIn || b->kind == kAudio)
        return std::nullopt;
    const auto a = previousTouching(p, *b);
    if (!a)
        return std::nullopt;
    const double cut = b->start, frame = 1 / p.fps;
    if (b->transitionIn->kind == QLatin1String("dipToBlack")) {
        const double d = std::min({b->transitionIn->duration, 2 * a->duration, 2 * b->duration});
        if (d < frame)
            return std::nullopt;
        return std::make_pair(cut - d / 2, cut + d / 2);
    }
    const double want = std::min({b->transitionIn->duration, a->duration, b->duration});
    double head = std::numeric_limits<double>::infinity(), tail = head;
    if (playsSource(*b))
        head = timelineSpan(*b, 0, b->sourceStart);
    if (const auto limit = sourceLimit(p, *a))
        tail = std::max(0.0, timelineSpan(*a, a->sourceStart + sourceLength(*a), *limit));
    if (head >= want)
        return std::make_pair(cut - want, cut);
    if (tail >= want)
        return std::make_pair(cut, cut + want);
    const double d = std::max(head, tail);
    if (d < frame)
        return std::nullopt;
    return head >= tail ? std::make_pair(cut - d, cut) : std::make_pair(cut, cut + d);
}

QStringList EditSession::splitAt(double time, const QStringList &clipIds)
{
    if (!validTime(time))
        return {};
    QStringList created;
    const bool done = edit(QStringLiteral("Split"), false, [&](Project &p) {
        const double t = snapFrame(p, time);
        const QSet<QString> wanted(clipIds.begin(), clipIds.end());
        QStringList targets;
        for (const Clip &c : std::as_const(p.clips))
            if (c.start < t && c.end() > t && (wanted.isEmpty() || wanted.contains(c.id)))
                targets.append(c.id);
        created = splitClips(p, editable(p, targets), t);
        return !created.isEmpty();
    });
    return done ? created : QStringList();
}

bool EditSession::deleteClips(const QStringList &clipIds, bool ripple)
{
    commitGesture();
    return edit(ripple ? QStringLiteral("Ripple Delete") : QStringLiteral("Delete"), false,
                [&](Project &p) {
                    const QSet<QString> ids = editable(p, clipIds);
                    if (ids.isEmpty())
                        return false;
                    QList<Clip> removed;
                    for (const Clip &c : std::as_const(p.clips))
                        if (ids.contains(c.id))
                            removed.append(c);
                    p.clips.removeIf([&](const Clip &c) { return ids.contains(c.id); });
                    if (!ripple)
                        return true;
                    std::sort(removed.begin(), removed.end(),
                              [](const Clip &a, const Clip &b) { return a.start > b.start; });
                    for (const Clip &r : std::as_const(removed))
                        for (Clip &c : p.clips)
                            if (c.trackId == r.trackId && c.start >= r.end() - kEps)
                                c.start = std::max(0.0, c.start - r.duration);
                    return true;
                });
}

int EditSession::cutRanges(const QStringList &trackIds, const QList<QPair<double, double>> &ranges, double *seconds)
{
    commitGesture();
    int count = 0;
    double total = 0;
    const bool done = edit(QStringLiteral("Cut Silences"), false, [&](Project &p) {
        QSet<QString> tracks(trackIds.begin(), trackIds.end());
        for (const QList<Track> *list : {&p.videoTracks, &p.audioTracks})
            for (const Track &t : *list)
                if (t.locked)
                    tracks.remove(t.id);
        QList<QPair<double, double>> ordered = ranges;
        std::sort(ordered.begin(), ordered.end(), [](const auto &a, const auto &b) { return a.first > b.first; });
        const auto splitAll = [&](double t) {
            QSet<QString> ids;
            for (const Clip &c : std::as_const(p.clips))
                if (tracks.contains(c.trackId) && c.start < t - kEps && c.end() > t + kEps)
                    ids.insert(c.id);
            splitClips(p, ids, t);
        };
        double limit = std::numeric_limits<double>::max(); // ranges never overlap the one already cut
        for (const auto &range : std::as_const(ordered)) {
            const double a = snapFrame(p, range.first), b = std::min(limit, snapFrame(p, range.second));
            if (tracks.isEmpty() || !(b - a > kEps))
                continue;
            splitAll(a);
            splitAll(b);
            p.clips.removeIf([&](const Clip &c) {
                return tracks.contains(c.trackId) && c.start >= a - kEps && c.end() <= b + kEps;
            });
            for (Clip &c : p.clips)
                if (tracks.contains(c.trackId) && c.start >= b - kEps)
                    c.start = std::max(0.0, c.start - (b - a));
            limit = a;
            total += b - a;
            ++count;
        }
        return count > 0;
    });
    if (seconds)
        *seconds = done ? total : 0;
    return done ? count : 0;
}

QStringList EditSession::duplicate(const QStringList &clipIds)
{
    QStringList created;
    const bool done = edit(QStringLiteral("Duplicate"), false, [&](Project &p) {
        const QSet<QString> ids = editable(p, clipIds);
        QList<Clip> picked;
        for (const Clip &c : std::as_const(p.clips))
            if (ids.contains(c.id))
                picked.append(c);
        if (picked.isEmpty())
            return false;
        double first = picked.first().start, last = picked.first().end();
        QHash<QString, QString> newIds, links;
        for (const Clip &c : std::as_const(picked)) {
            first = std::min(first, c.start);
            last = std::max(last, c.end());
            newIds.insert(c.id, newId());
        }
        QSet<QString> added;
        for (Clip c : std::as_const(picked)) {
            c.id = newIds.value(c.id);
            // References between copied clips follow the copies.
            const auto remap = [&](QJsonObject &o, const char *key) {
                const QString old = o.value(QLatin1String(key)).toString();
                if (newIds.contains(old))
                    o.insert(QLatin1String(key), newIds.value(old));
            };
            remap(c.raw, "matteClipID");
            for (const char *layer : {"layer3D", "camera3D", "light3D"}) {
                if (!c.raw.value(QLatin1String(layer)).isObject())
                    continue;
                QJsonObject o = c.raw.value(QLatin1String(layer)).toObject();
                remap(o, "parentID");
                c.raw.insert(QLatin1String(layer), o);
            }
            if (c.linkId) {
                if (!links.contains(*c.linkId))
                    links.insert(*c.linkId, newId());
                c.linkId = links.value(*c.linkId);
            }
            c.start = c.start - first + last;
            added.insert(c.id);
            created.append(c.id);
            p.clips.append(c);
        }
        resolveOverlaps(p, added);
        return true;
    });
    return done ? created : QStringList();
}

// ---------------------------------------------------------------------------------------------
// Clipboard (EditorModel+Clipboard.swift: copySelection / paste)

ClipBoard EditSession::copyClips(const QStringList &clipIds) const
{
    const Project &p = m_document.project;
    const QSet<QString> picked = editable(p, clipIds);
    ClipBoard board;
    double first = std::numeric_limits<double>::infinity();
    for (const Clip &c : p.clips)
        if (picked.contains(c.id))
            first = std::min(first, c.start);
    if (!std::isfinite(first))
        return board;
    QSet<QString> used;
    for (const Clip &c : p.clips) {
        if (!picked.contains(c.id))
            continue;
        Clip copy = c;
        copy.start = c.start - first;
        board.clips.append(copy);
        board.trackIds.append(c.trackId);
        board.trackIndex.append(int(trackIndex(tracksOf(p, trackKindOf(c)), c.trackId)));
        if (c.assetId)
            used.insert(*c.assetId);
        const QString from = c.raw.value(QLatin1String("reversedFrom")).toObject().value(QLatin1String("assetID")).toString();
        if (!from.isEmpty())
            used.insert(from);
    }
    for (const MediaAsset &a : p.assets)
        if (used.contains(a.id))
            board.assets.append(a);
    return board;
}

QStringList EditSession::pasteClips(const ClipBoard &board, double at)
{
    if (board.clips.isEmpty() || !validTime(at) || at < 0)
        return {};
    QStringList created;
    const bool done = edit(QStringLiteral("Paste"), false, [&](Project &p) {
        // The media the clips play: found here by id or by file, or added to Media (like importing, the
        // library is not an undo step).
        QHash<QString, QString> mapped;
        for (const MediaAsset &a : board.assets) {
            const MediaAsset *here = p.asset(a.id);
            if (!here)
                for (const MediaAsset &other : std::as_const(p.assets))
                    if (other.path == a.path) {
                        here = &other;
                        break;
                    }
            if (here) {
                mapped.insert(a.id, here->id);
            } else {
                p.assets.append(a);
                mapped.insert(a.id, a.id);
            }
        }
        QHash<QString, QString> newIds, links;
        for (const Clip &c : board.clips)
            newIds.insert(c.id, newId());
        QSet<QString> added;
        const QString active = p.activeCompId.value_or(QString());
        for (qsizetype i = 0; i < board.clips.size(); ++i) {
            Clip c = board.clips.at(i);
            // A layer that plays another composition needs it to exist here, and never itself.
            if (c.precompId && (*c.precompId == active || !p.composition(*c.precompId)))
                continue;
            if (c.assetId) {
                const QString m = mapped.value(*c.assetId);
                if (m.isEmpty() || !p.asset(m))
                    continue;
                c.assetId = m;
            }
            if (c.raw.value(QLatin1String("reversedFrom")).isObject()) {
                QJsonObject r = c.raw.value(QLatin1String("reversedFrom")).toObject();
                const QString m = mapped.value(r.value(QLatin1String("assetID")).toString());
                if (!m.isEmpty()) {
                    r.insert(QLatin1String("assetID"), m);
                    c.raw.insert(QLatin1String("reversedFrom"), r);
                }
            }
            // References between the pasted clips follow the copies; those to other clips stay.
            const auto remap = [&](QJsonObject &o, const char *key) {
                const QString old = o.value(QLatin1String(key)).toString();
                if (newIds.contains(old))
                    o.insert(QLatin1String(key), newIds.value(old));
            };
            c.id = newIds.value(c.id);
            remap(c.raw, "matteClipID");
            for (const char *layer : {"layer3D", "camera3D", "light3D"}) {
                if (!c.raw.value(QLatin1String(layer)).isObject())
                    continue;
                QJsonObject o = c.raw.value(QLatin1String(layer)).toObject();
                remap(o, "parentID");
                c.raw.insert(QLatin1String(layer), o);
            }
            if (c.linkId) {
                if (!links.contains(*c.linkId))
                    links.insert(*c.linkId, newId());
                c.linkId = links.value(*c.linkId);
            }
            c.start = std::max(0.0, c.start + at);
            // Back on its own track; one that is gone or locked sends it to the first open track of its
            // kind, then to a new one.
            const QString kind = trackKindOf(c);
            const QList<Track> &tracks = tracksOf(p, kind);
            const auto open = [&](qsizetype index) { return index >= 0 && index < tracks.size() && !tracks.at(index).locked; };
            // A track of this project is matched by id; one from another project by its place in the stack.
            qsizetype index = trackIndex(tracks, board.trackIds.value(i));
            if (index < 0)
                index = board.trackIndex.value(i, -1);
            if (!open(index)) {
                index = -1;
                for (qsizetype t = 0; t < tracks.size(); ++t)
                    if (!tracks.at(t).locked) {
                        index = t;
                        break;
                    }
            }
            c.trackId = open(index) ? tracks.at(index).id : addTrackTo(p, kind);
            added.insert(c.id);
            created.append(c.id);
            p.clips.append(c);
        }
        if (added.isEmpty())
            return false;
        resolveOverlaps(p, added);
        return true;
    });
    return done ? created : QStringList();
}

bool EditSession::setRamp(const QString &clipId, double inStart, double inEnd, double outStart,
                          double outEnd, double startSpeed, double midSpeed, double endSpeed)
{
    return edit(QStringLiteral("Speed Ramp"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (!playsSource(c))
            return false;
        // An end only takes part when its two marks have room, and its speed must be sane.
        const bool hasIn = inEnd - inStart > 0.001 && (std::isfinite(startSpeed) && startSpeed > 0);
        const bool hasOut = outEnd - outStart > 0.001 && (std::isfinite(endSpeed) && endSpeed > 0);
        if (!hasIn && !hasOut)
            return false;
        // The middle of the curve is the clip's own speed: the graph's middle dots drag it, and
        // the clip keeps the same footage, so its length follows (Project.swift's setRamp).
        const double mid = std::isfinite(midSpeed) && midSpeed > 0
            ? std::clamp(midSpeed, 0.05, 100.0) : safeSpeed(c);
        const double s0 = c.sourceStart, footage = std::max(kEps, sourceLength(c));
        const auto at = [&](double v) {
            return s0 + footage * (std::isfinite(v) ? std::clamp(v, 0.0, 1.0) : 0.0);
        };
        const double inFrom = hasIn ? at(inStart) : s0;
        const double inTo = hasIn ? at(inEnd) : s0;
        const double outFrom = hasOut ? std::max(inTo, at(outStart)) : s0 + footage;
        const double outTo = hasOut ? std::max(inTo, at(outEnd)) : s0 + footage;
        c.speed = mid;
        c.raw.insert("ramp", QJsonObject{{"inFrom", inFrom},
                                         {"inTo", inTo},
                                         {"outFrom", outFrom},
                                         {"outTo", outTo},
                                         {"startSpeed", hasIn ? std::clamp(startSpeed, 0.05, 100.0) : mid},
                                         {"endSpeed", hasOut ? std::clamp(endSpeed, 0.05, 100.0) : mid}});
        c.duration = std::max(snapFrame(p, timelineSpan(c, s0, s0 + footage)), 1 / p.fps);
        resolveOverlaps(p, {c.id});
        return true;
    });
}

bool EditSession::removeRamp(const QString &clipId)
{
    return edit(QStringLiteral("Remove Speed Ramp"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (!c.raw.value(QLatin1String("ramp")).isObject() || !playsSource(c))
            return false;
        const double footage = std::max(kEps, sourceLength(c));
        c.raw.remove(QLatin1String("ramp"));
        c.duration = std::max(snapFrame(p, footage / safeSpeed(c)), 1 / p.fps);
        resolveOverlaps(p, {c.id});
        return true;
    });
}

bool EditSession::setMatte(const QString &clipId, const QString &matteClipId, const QString &mode)
{
    return edit(QStringLiteral("Track Matte"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (c.precompId || c.kind == kAudio || c.kind == QLatin1String("camera")
            || c.kind == QLatin1String("light") || c.kind == QLatin1String("model3D"))
            return false;
        if (matteClipId.isEmpty()) {
            if (c.raw.value(QLatin1String("matteClipID")).toString().isEmpty())
                return false; // taking an absent matte out changes nothing
            c.raw.remove(QLatin1String("matteClipID"));
            c.raw.remove(QLatin1String("matteMode"));
            return true;
        }
        // The other clip has to sit on an earlier video track, like the Mac's candidates.
        const qsizetype source = indexOfClip(p, matteClipId);
        if (source < 0)
            return false;
        const Clip &other = p.clips[source];
        if (other.kind == kAudio || other.kind == QLatin1String("text")
            || other.kind == QLatin1String("camera") || other.kind == QLatin1String("light"))
            return false;
        const QList<Track> videoTracks = p.videoTracks;
        const int mine = std::distance(videoTracks.cbegin(),
                                       std::find_if(videoTracks.cbegin(), videoTracks.cend(),
                                                    [&](const Track &t) { return t.id == c.trackId; }));
        const int their = std::distance(videoTracks.cbegin(),
                                        std::find_if(videoTracks.cbegin(), videoTracks.cend(),
                                                     [&](const Track &t) { return t.id == other.trackId; }));
        if (mine <= 0 || their < 0 || their >= mine)
            return false;
        const QString how = mode == QLatin1String("alphaInverted") || mode == QLatin1String("luma")
                || mode == QLatin1String("lumaInverted")
            ? mode
            : QStringLiteral("alpha");
        c.raw.insert(QLatin1String("matteClipID"), matteClipId);
        c.raw.insert(QLatin1String("matteMode"), how);
        return true;
    });
}

namespace {

int videoIndex(const Project &p, const QString &trackId)
{
    for (int i = 0; i < p.videoTracks.size(); ++i)
        if (p.videoTracks.at(i).id == trackId)
            return i;
    return -1;
}

const char *parentKey(const Clip &c)
{
    return c.kind == QLatin1String("camera") ? "camera3D" : c.kind == QLatin1String("light") ? "light3D" : "layer3D";
}

QString parentIdOf(const Clip &c)
{
    return c.raw.value(QLatin1String(parentKey(c))).toObject().value(QLatin1String("parentID")).toString();
}

bool offersParent(const Project &p, const Clip &c, const Clip &other)
{
    if (other.id == c.id || other.kind == kAudio || other.kind == QLatin1String("camera")
        || other.kind == QLatin1String("light") || c.kind == kAudio)
        return false;
    if (c.kind == QLatin1String("camera") || c.kind == QLatin1String("light"))
        return true;
    const int mine = videoIndex(p, c.trackId), theirs = videoIndex(p, other.trackId);
    return mine >= 0 && theirs >= 0 && theirs < mine;
}

} // namespace

QStringList EditSession::parentCandidates(const QString &clipId) const
{
    QStringList out;
    const Project &p = m_document.project;
    const Clip *c = findClip(p, clipId);
    if (!c)
        return out;
    // Lower tracks first, as the Mac menu lists them.
    for (int t = 0; t < p.videoTracks.size(); ++t)
        for (const Clip &other : p.clips)
            if (other.trackId == p.videoTracks.at(t).id && offersParent(p, *c, other)
                && other.id != clipId)
                out << other.id;
    return out;
}

QString EditSession::parentOf(const QString &clipId) const
{
    const Clip *c = findClip(m_document.project, clipId);
    return c ? parentIdOf(*c) : QString();
}

bool EditSession::setParent(const QString &clipId, const QString &parentId)
{
    return edit(QStringLiteral("Parent"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        const char *key = parentKey(c);
        QJsonObject object = c.raw.value(QLatin1String(key)).toObject();
        if (parentId.isEmpty()) {
            if (!object.contains(QLatin1String("parentID")))
                return false;
            object.remove(QLatin1String("parentID"));
        } else {
            const qsizetype j = indexOfClip(p, parentId);
            if (j < 0 || !offersParent(p, c, p.clips[j]))
                return false;
            // Nobody is their own ancestor: walk up from the new parent.
            QSet<QString> seen;
            for (QString up = parentId; !up.isEmpty() && !seen.contains(up);) {
                if (up == clipId)
                    return false;
                seen.insert(up);
                const Clip *above = findClip(p, up);
                up = above ? parentIdOf(*above) : QString();
            }
            if (object.isEmpty() && std::strcmp(key, "layer3D") == 0)
                object.insert(QLatin1String("is3D"), true); // like the Mac's Parent menu
            object.insert(QLatin1String("parentID"), parentId);
        }
        c.raw.insert(QLatin1String(key), object);
        return true;
    });
}

namespace {

QJsonObject defaultShutter()
{
    return {{"enabled", true}, {"shutterAngle", 180.0}, {"shutterPhase", -90.0}, {"samples", 16}};
}

bool blurrable(const Clip &c)
{
    return c.kind == QLatin1String("video") || c.kind == QLatin1String("image") || c.kind == QLatin1String("solid")
        || c.kind == QLatin1String("text") || c.kind == QLatin1String("model3D");
}

} // namespace

bool EditSession::is3D(const QString &clipId) const
{
    const Clip *c = findClip(m_document.project, clipId);
    return c && c->raw.value(QLatin1String("layer3D")).toObject().value(QLatin1String("is3D")).toBool();
}

bool EditSession::set3D(const QString &clipId, bool on)
{
    return edit(QStringLiteral("3D Layer"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (c.kind == kAudio)
            return false;
        QJsonObject object = c.raw.value(QLatin1String("layer3D")).toObject();
        if (object.value(QLatin1String("is3D")).toBool() == on)
            return false;
        object.insert(QLatin1String("is3D"), on);
        if (!on && object.size() == 1)
            c.raw.remove(QLatin1String("layer3D"));
        else
            c.raw.insert(QLatin1String("layer3D"), object);
        return true;
    });
}

namespace {

const QStringList kLayer3DNumbers{"posZ", "rotX", "rotY", "rotZ", "anchorZ", "extrusionDepth",
                                  "matAmbient", "matDiffuse", "matSpecular", "matShininess", "matMetal", "matRough"};
const QStringList kAnimated3D{"posZ", "rotX", "rotY"};

// Stores `value` in `object[field]`, or as a key of `track` when that track is animated. False: nothing changed.
bool putNumber(Clip &c, QJsonObject &object, const QString &field, const QString &track, double value,
               std::optional<double> atTime)
{
    const QByteArray name = track.toUtf8();
    QJsonArray keys = animKeys(c, name.constData());
    if (keys.isEmpty()) {
        if (object.contains(field) && object.value(field).toDouble() == value)
            return false;
        object.insert(field, value);
        return true;
    }
    if (atTime) {
        const double local = std::clamp(*atTime - c.start, 0.0, c.duration);
        const qsizetype at = keyIndex(keys, local);
        if (at >= 0) {
            QJsonObject k = keys.at(at).toObject();
            if (k.value("v").toDouble() == value)
                return false;
            k.insert("v", value);
            keys.replace(at, k);
        } else {
            insertKey(keys, keyframe(local, value));
        }
    } else {
        if (keys.size() > 1)
            return false;
        QJsonObject k = keys.at(0).toObject();
        if (k.value("v").toDouble() == value)
            return false;
        k.insert("v", value);
        keys.replace(0, k);
    }
    setAnimKeys(c, name.constData(), keys);
    return true;
}

QJsonObject rgbaFromHex(const QString &hex)
{
    QString h = hex.trimmed();
    if (h.startsWith('#'))
        h.remove(0, 1);
    bool ok = false;
    const uint v = h.size() == 6 ? h.toUInt(&ok, 16) : 0;
    if (!ok)
        return QJsonObject{{"r", 1.0}, {"g", 1.0}, {"b", 1.0}, {"a", 1.0}};
    return QJsonObject{{"r", ((v >> 16) & 255) / 255.0}, {"g", ((v >> 8) & 255) / 255.0}, {"b", (v & 255) / 255.0}, {"a", 1.0}};
}

// The vertical field of view of a lens (36 mm sensor, 1920x1080 frame), as the Mac derives it.
double fovFromLens(double mm)
{
    const double zoom = std::max(1.0, 1920.0 * (std::max(5.0, mm) / 36.0));
    return 2.0 * std::atan(540.0 / zoom) * 180.0 / 3.14159265358979323846;
}

bool rigClip(const Clip &c, const char *kind) { return c.kind == QLatin1String(kind); }

} // namespace

double EditSession::layer3DValue(const QString &clipId, const QString &field, double atTime) const
{
    const Clip *c = findClip(m_document.project, clipId);
    if (!c || !kLayer3DNumbers.contains(field))
        return 0;
    if (kAnimated3D.contains(field))
        return shownValue(*c, field, atTime);
    return c->raw.value("layer3D").toObject().value(field).toDouble();
}

bool EditSession::setLayer3D(const QString &clipId, const QString &field, const QVariant &value, std::optional<double> atTime)
{
    const bool number = kLayer3DNumbers.contains(field);
    if (!number && field != QLatin1String("acceptsLights") && field != QLatin1String("castsShadows"))
        return false;
    bool ok = false;
    const double v = number ? value.toDouble(&ok) : 0;
    if (number && (!ok || !std::isfinite(v) || std::abs(v) > 1.0e6))
        return false;
    if (atTime && !validTime(*atTime))
        return false;
    return edit(QStringLiteral("3D Layer"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (c.kind == kAudio || c.kind == QLatin1String("camera") || c.kind == QLatin1String("light"))
            return false;
        QJsonObject object = c.raw.value("layer3D").toObject();
        bool changed = !object.value("is3D").toBool();
        object.insert("is3D", true);
        if (number) {
            changed |= putNumber(c, object, field, kAnimated3D.contains(field) ? field : QString(), v, atTime);
        } else {
            changed |= object.value(field).toBool(true) != value.toBool() || !object.contains(field);
            object.insert(field, value.toBool());
        }
        if (!changed)
            return false;
        c.raw.insert("layer3D", object);
        return true;
    });
}

QStringList EditSession::addImportedClips(const QList<Clip> &clips, double start, const QString &undoName)
{
    QStringList ids;
    if (clips.isEmpty() || clips.size() > 500 || !validTime(start))
        return ids;
    edit(undoName, false, [&](Project &p) {
        for (Clip clip : clips) {
            if (clip.duration <= 0 || !validTime(clip.start))
                continue;
            clip.id = newId();
            clip.start = std::max(0.0, clip.start + start);
            clip.trackId = addTrackTo(p, kVideo);
            ids << clip.id;
            p.clips.append(clip);
        }
        return !ids.isEmpty();
    });
    return ids;
}

QString EditSession::addCameraLayer(double start, double duration, double lensMm, bool twoNode)
{
    if (!validTime(start) || !validTime(duration) || duration <= 0 || !std::isfinite(lensMm))
        return {};
    QString id;
    const bool done = edit(QStringLiteral("Add Camera"), false, [&](Project &p) {
        Clip clip = makeClip(QStringLiteral("camera"), {}, std::max(0.0, snapFrame(p, start)),
                             std::max(1 / p.fps, snapFrame(p, duration)));
        clip.raw.remove("color");
        clip.raw.remove("text");
        clip.raw.insert("camera3D", QJsonObject{{"enabled", true}, {"twoNode", twoNode},
                                                {"fov", fovFromLens(std::clamp(lensMm, 5.0, 1000.0))},
                                                {"posX", 0.0}, {"posY", 0.0}, {"posZ", -1000.0}});
        id = clip.id;
        return placeRig(p, clip);
    });
    return done ? id : QString();
}

QString EditSession::addLightLayer(double start, double duration, const QString &kind, const QString &colorHex,
                                   double intensityPercent, bool castsShadows)
{
    if (!validTime(start) || !validTime(duration) || duration <= 0 || !std::isfinite(intensityPercent)
        || !QStringList{"point", "spot", "directional", "ambient"}.contains(kind))
        return {};
    QString id;
    const bool done = edit(QStringLiteral("Add Light"), false, [&](Project &p) {
        Clip clip = makeClip(QStringLiteral("light"), {}, std::max(0.0, snapFrame(p, start)),
                             std::max(1 / p.fps, snapFrame(p, duration)));
        clip.raw.remove("color");
        clip.raw.remove("text");
        QJsonObject light{{"enabled", true}, {"kind", kind}, {"color", rgbaFromHex(colorHex.isEmpty() ? QStringLiteral("#FFFFFF") : colorHex)},
                          {"intensity", std::clamp(intensityPercent, 0.0, 500.0) / 100}};
        if (kind == QLatin1String("spot")) {
            light.insert("coneAngle", 55.0);
            light.insert("targetX", 0.0);
            light.insert("targetY", 0.0);
            light.insert("targetZ", 0.0);
        }
        if (castsShadows)
            light.insert("castsShadows", true);
        clip.raw.insert("light3D", light);
        id = clip.id;
        return placeRig(p, clip);
    });
    return done ? id : QString();
}

QString EditSession::addNull3D(double start, double duration)
{
    if (!validTime(start) || !validTime(duration) || duration <= 0)
        return {};
    QString id;
    const bool done = edit(QStringLiteral("Add Null 3D"), false, [&](Project &p) {
        Clip clip = makeClip(QStringLiteral("solid"), {}, std::max(0.0, snapFrame(p, start)),
                             std::max(1 / p.fps, snapFrame(p, duration)));
        clip.raw.insert("color", colorJson({0, 0, 0, 0}));
        clip.raw.insert("layer3D", QJsonObject{{"is3D", true}});
        id = clip.id;
        return placeRig(p, clip);
    });
    return done ? id : QString();
}

QJsonObject EditSession::cameraData(const QString &clipId) const
{
    if (clipId.isEmpty())
        return m_document.project.raw.value("camera3D").toObject();
    const Clip *c = findClip(m_document.project, clipId);
    return c && rigClip(*c, "camera") ? c->raw.value("camera3D").toObject() : QJsonObject();
}

QJsonObject EditSession::lightData(const QString &clipId) const
{
    if (clipId.isEmpty())
        return m_document.project.raw.value("light3D").toObject();
    const Clip *c = findClip(m_document.project, clipId);
    return c && rigClip(*c, "light") ? c->raw.value("light3D").toObject() : QJsonObject();
}

bool EditSession::setCamera(const QString &clipId, const QString &fieldName, const QVariant &value, std::optional<double> atTime)
{
    static const QStringList numbers{"posX", "posY", "posZ", "poiX", "poiY", "poiZ", "rotX", "rotY", "rotZ", "fov",
                                     "dofFocus", "dofAperture", "dofBlur", "bloom", "bloomThreshold",
                                     "ambientOcclusion"};
    static const QStringList bools{"enabled", "twoNode", "autoFocusPOI", "dofEnabled"};
    QString field = fieldName;
    QVariant val = value;
    if (field == QLatin1String("lensMm")) {
        bool ok = false;
        const double mm = value.toDouble(&ok);
        if (!ok || !std::isfinite(mm))
            return false;
        field = QStringLiteral("fov");
        val = fovFromLens(std::clamp(mm, 5.0, 1000.0));
    }
    const bool number = numbers.contains(field);
    if (!number && !bools.contains(field))
        return false;
    bool ok = false;
    double v = number ? val.toDouble(&ok) : 0;
    if (number && (!ok || !std::isfinite(v) || std::abs(v) > 1.0e7))
        return false;
    if (field == QLatin1String("fov"))
        v = std::clamp(v, 5.0, 160.0);
    if (atTime && !validTime(*atTime))
        return false;
    return edit(QStringLiteral("Camera"), false, [&](Project &p) {
        if (clipId.isEmpty()) {
            QJsonObject object = p.raw.value("camera3D").toObject();
            const QJsonObject before = object;
            object.insert(field, number ? QJsonValue(v) : QJsonValue(val.toBool()));
            if (object == before)
                return false;
            p.raw.insert("camera3D", object);
            return true;
        }
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId) || !rigClip(p.clips[i], "camera"))
            return false;
        Clip &c = p.clips[i];
        QJsonObject object = c.raw.value("camera3D").toObject();
        const QJsonObject before = object;
        bool changed = false;
        if (number)
            changed = putNumber(c, object, field, field == "fov" || field.startsWith("pos") || field.startsWith("poi") || field.startsWith("rot")
                                                       ? QStringLiteral("cam.") + field : QString(), v, atTime);
        else if (!object.contains(field) || object.value(field).toBool() != val.toBool()) {
            object.insert(field, val.toBool());
            changed = true;
        }
        if (!changed)
            return false;
        if (object != before)
            c.raw.insert("camera3D", object);
        return true;
    });
}

bool EditSession::setLight(const QString &clipId, const QString &field, const QVariant &value, std::optional<double> atTime)
{
    static const QStringList numbers{"posX", "posY", "posZ", "targetX", "targetY", "targetZ", "intensity", "ambient", "specular",
                                     "shininess", "coneAngle", "coneFeather", "falloffRadius", "falloffDistance", "shadowDarkness"};
    static const QStringList bools{"enabled", "castsShadows"};
    const bool number = numbers.contains(field);
    QJsonValue stored;
    bool ok = false;
    if (number) {
        double v = value.toDouble(&ok);
        if (!ok || !std::isfinite(v) || std::abs(v) > 1.0e7)
            return false;
        if (field == QLatin1String("intensity"))
            v = std::clamp(v, 0.0, 5.0); // stored 0..5 (the tools take percent)
        stored = v;
    } else if (bools.contains(field)) {
        stored = value.toBool();
    } else if (field == QLatin1String("kind")) {
        if (!QStringList{"point", "spot", "directional", "ambient"}.contains(value.toString()))
            return false;
        stored = value.toString();
    } else if (field == QLatin1String("falloff")) {
        if (!QStringList{"none", "smooth", "inverseSquareClamped"}.contains(value.toString()))
            return false;
        stored = value.toString();
    } else if (field == QLatin1String("color")) {
        stored = rgbaFromHex(value.toString());
    } else {
        return false;
    }
    if (atTime && !validTime(*atTime))
        return false;
    return edit(QStringLiteral("Light"), false, [&](Project &p) {
        if (clipId.isEmpty()) {
            QJsonObject object = p.raw.value("light3D").toObject();
            if (object.value(field) == stored)
                return false;
            object.insert(field, stored);
            p.raw.insert("light3D", object);
            return true;
        }
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId) || !rigClip(p.clips[i], "light"))
            return false;
        Clip &c = p.clips[i];
        QJsonObject object = c.raw.value("light3D").toObject();
        if (number && (field.startsWith("pos") || field == QLatin1String("intensity"))) {
            if (!putNumber(c, object, field, QStringLiteral("light.") + field, stored.toDouble(), atTime))
                return false;
        } else {
            if (object.value(field) == stored)
                return false;
            object.insert(field, stored);
        }
        c.raw.insert("light3D", object);
        return true;
    });
}

QJsonObject EditSession::sequenceMotionBlur() const
{
    return m_document.project.raw.value(QLatin1String("motionBlur")).toObject();
}

bool EditSession::setMotionBlur(const QStringList &clipIds, bool on)
{
    return edit(QStringLiteral("Motion Blur"), false, [&](Project &p) {
        bool any = false;
        for (Clip &c : p.clips) {
            if (!clipIds.contains(c.id) || !blurrable(c) || isLocked(p, c.trackId))
                continue;
            if (on)
                c.raw.insert(QLatin1String("motionBlur"), true);
            else
                c.raw.remove(QLatin1String("motionBlur"));
            any = true;
        }
        if (any && on && !p.raw.value(QLatin1String("motionBlur")).isObject())
            p.raw.insert(QLatin1String("motionBlur"), defaultShutter());
        return any;
    });
}

bool EditSession::setSequenceMotionBlur(const QString &field, const QVariant &value)
{
    return edit(QStringLiteral("Motion Blur Settings"), false, [&](Project &p) {
        QJsonObject blur = p.raw.value(QLatin1String("motionBlur")).isObject()
            ? p.raw.value(QLatin1String("motionBlur")).toObject()
            : defaultShutter();
        if (field == QLatin1String("enabled")) {
            blur.insert(QLatin1String("enabled"), value.toBool());
        } else {
            bool ok = false;
            const double n = value.toDouble(&ok);
            if (!ok || !std::isfinite(n))
                return false;
            if (field == QLatin1String("shutterAngle"))
                blur.insert(field, std::clamp(n, 0.0, 720.0));
            else if (field == QLatin1String("shutterPhase"))
                blur.insert(field, std::clamp(n, -360.0, 360.0));
            else if (field == QLatin1String("samples"))
                blur.insert(field, std::clamp(int(std::lround(n)), 2, 64));
            else
                return false;
        }
        p.raw.insert(QLatin1String("motionBlur"), blur);
        return true;
    });
}

int EditSession::addVectorMask(const QString &clipId, const QString &shape)
{
    static const QStringList shapes{"rectangle", "ellipse", "star", "polygon"};
    if (!shapes.contains(shape))
        return -1;
    int index = -1;
    edit(QStringLiteral("Add Mask"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (c.kind == kAudio || c.kind == QLatin1String("camera") || c.kind == QLatin1String("light"))
            return false;
        QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        QJsonObject mask = vmask::make(shape);
        if (!masks.isEmpty()) { // a second mask starts smaller, so it shows
            mask.insert("width", 0.3);
            mask.insert("height", 0.3);
            vmask::regenerate(mask);
        }
        index = int(masks.size());
        masks.append(mask);
        c.raw.insert(QLatin1String("vectorMasks"), masks);
        return true;
    });
    return index;
}

bool EditSession::setVectorMask(const QString &clipId, int index, const QString &field, const QVariant &value)
{
    return edit(QStringLiteral("Edit Mask"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        if (index < 0 || index >= masks.size())
            return false;
        QJsonObject mask = masks.at(index).toObject();
        bool shapeChanged = false;
        if (field == QLatin1String("mode")) {
            const QString mode = value.toString();
            if (mode != "add" && mode != "subtract" && mode != "intersect" && mode != "difference")
                return false;
            mask.insert(field, mode);
        } else if (field == QLatin1String("shape")) {
            const QString shape = value.toString();
            if (shape != "rectangle" && shape != "ellipse" && shape != "star" && shape != "polygon")
                return false;
            mask.insert(field, shape);
            shapeChanged = true;
        } else if (field == QLatin1String("inverted") || field == QLatin1String("fillEnabled")) {
            mask.insert(field, value.toBool());
        } else if (field == QLatin1String("strokeCap") || field == QLatin1String("strokeJoin")
                   || field == QLatin1String("paintStyle")) {
            const QString v = value.toString();
            const QStringList allowed = field == QLatin1String("strokeCap") ? QStringList{"butt", "round", "square"}
                                      : field == QLatin1String("strokeJoin") ? QStringList{"miter", "round", "bevel"}
                                      : QStringList{"reveal", "onOriginal", "onTransparent"};
            if (!allowed.contains(v))
                return false;
            mask.insert(field, v);
        } else if (field == QLatin1String("strokeColor")) {
            if (value.isNull() || (value.metaType().id() == QMetaType::QString && value.toString().isEmpty())) {
                mask.remove(field); // back to the clip's own cut
            } else {
                const QString hex = value.toString();
                bool ok = hex.size() == 7 && hex.startsWith('#');
                const uint rgb = ok ? hex.mid(1).toUInt(&ok, 16) : 0;
                if (!ok)
                    return false;
                mask.insert(field, QJsonObject{{"r", ((rgb >> 16) & 255) / 255.0}, {"g", ((rgb >> 8) & 255) / 255.0},
                                               {"b", (rgb & 255) / 255.0}, {"a", 1.0}});
            }
        } else {
            struct Range { const char *name; double lo, hi; bool geometry; };
            static const Range ranges[] = {
                {"x", -1, 2, true}, {"y", -1, 2, true}, {"width", 0.01, 4, true}, {"height", 0.01, 4, true},
                {"corner", 0, 1, true}, {"points", 3, 24, true}, {"inner", 0.05, 1, true},
                {"feather", 0, 1000, false}, {"expansion", -500, 500, false}, {"opacity", 0, 1, false},
                {"offsetX", -2, 2, false}, {"offsetY", -2, 2, false},
                {"strokeWidth", 0, 500, false}, {"strokeOpacity", 0, 1, false}, {"miterLimit", 1, 20, false},
                {"dashLength", 0, 1000, false}, {"dashGap", 0, 1000, false}, {"dashOffset", -2000, 2000, false},
                {"trimStart", 0, 100, false}, {"trimEnd", 0, 100, false}, {"trimOffset", -3600, 3600, false},
                {"taperStartLength", 0, 100, false}, {"taperEndLength", 0, 100, false},
                {"taperStartWidth", 0, 100, false}, {"taperEndWidth", 0, 100, false},
                {"waveAmount", 0, 100, false}, {"waveLength", 4, 1000, false}, {"wavePhase", -3600, 3600, false},
                {"brushHardness", 0, 100, false}};
            const Range *range = nullptr;
            for (const Range &r : ranges)
                if (field == QLatin1String(r.name))
                    range = &r;
            bool ok = false;
            const double n = value.toDouble(&ok);
            if (!range || !ok || !std::isfinite(n))
                return false;
            const double v = std::clamp(n, range->lo, range->hi);
            if (field == QLatin1String("points"))
                mask.insert(field, int(std::lround(v)));
            else
                mask.insert(field, v);
            shapeChanged = range->geometry;
        }
        if (shapeChanged)
            vmask::regenerate(mask);
        masks.replace(index, mask);
        c.raw.insert(QLatin1String("vectorMasks"), masks);
        return true;
    });
}

bool EditSession::removeVectorMask(const QString &clipId, int index)
{
    return edit(QStringLiteral("Delete Mask"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        if (index < 0 || index >= masks.size())
            return false;
        masks.removeAt(index);
        if (masks.isEmpty())
            c.raw.remove(QLatin1String("vectorMasks"));
        else
            c.raw.insert(QLatin1String("vectorMasks"), masks);
        return true;
    });
}

int EditSession::addVectorMaskBox(const QString &clipId, const QString &shape, double x, double y, double width,
                                  double height)
{
    if ((shape != QLatin1String("rectangle") && shape != QLatin1String("ellipse")) || !std::isfinite(x)
        || !std::isfinite(y) || !std::isfinite(width) || !std::isfinite(height))
        return -1;
    int index = -1;
    edit(QStringLiteral("Draw Mask"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (c.kind == kAudio || c.kind == QLatin1String("camera") || c.kind == QLatin1String("light"))
            return false;
        QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        QJsonObject mask = vmask::make(shape);
        mask.insert("x", std::clamp(x, -1.0, 2.0));
        mask.insert("y", std::clamp(y, -1.0, 2.0));
        mask.insert("width", std::clamp(width, 0.01, 4.0));
        mask.insert("height", std::clamp(height, 0.01, 4.0));
        vmask::regenerate(mask);
        index = int(masks.size());
        masks.append(mask);
        c.raw.insert(QLatin1String("vectorMasks"), masks);
        return true;
    });
    return index;
}

bool EditSession::setVectorMaskBox(const QString &clipId, int index, double x, double y, double width, double height,
                                   double corner)
{
    if (!std::isfinite(x) || !std::isfinite(y) || !std::isfinite(width) || !std::isfinite(height)
        || !std::isfinite(corner))
        return false;
    return edit(QStringLiteral("Edit Mask"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        if (index < 0 || index >= masks.size())
            return false;
        QJsonObject mask = masks.at(index).toObject();
        const QString shape = mask.value(QLatin1String("shape")).toString(QStringLiteral("rectangle"));
        if (shape != QLatin1String("rectangle") && shape != QLatin1String("ellipse"))
            return false;
        mask.insert("x", std::clamp(x, -1.0, 2.0));
        mask.insert("y", std::clamp(y, -1.0, 2.0));
        mask.insert("width", std::clamp(width, 0.01, 4.0));
        mask.insert("height", std::clamp(height, 0.01, 4.0));
        if (corner >= 0 && shape == QLatin1String("rectangle"))
            mask.insert("corner", std::clamp(corner, 0.0, 1.0));
        vmask::regenerate(mask);
        masks.replace(index, mask);
        c.raw.insert(QLatin1String("vectorMasks"), masks);
        return true;
    });
}

namespace {

// A path the Pen tool may store: vertices with finite numbers; `closed` needs three of them.
bool cleanPath(const QJsonObject &path, QJsonObject *clean)
{
    QJsonArray vertices;
    for (const QJsonValue &value : path.value(QLatin1String("vertices")).toArray()) {
        const QJsonObject v = value.toObject();
        QJsonObject out;
        for (const char *key : {"x", "y", "inX", "inY", "outX", "outY"}) {
            const double n = v.value(QLatin1String(key)).toDouble(0);
            if (!std::isfinite(n))
                return false;
            out.insert(QLatin1String(key), n);
        }
        vertices.append(out);
    }
    const bool closed = path.value(QLatin1String("closed")).toBool(false) && vertices.size() >= 3;
    *clean = QJsonObject{{"vertices", vertices}, {"closed", closed}};
    return true;
}

// The mask's x/y/width/height follow its points, as VectorMask.syncBounds.
void syncMaskBounds(QJsonObject &mask)
{
    if (const auto box = pen::bounds(mask.value(QLatin1String("path")).toObject())) {
        mask.insert("x", (box->left() + box->right()) / 2);
        mask.insert("y", (box->top() + box->bottom()) / 2);
        mask.insert("width", std::max(0.001, box->width()));
        mask.insert("height", std::max(0.001, box->height()));
    }
}

} // namespace

int EditSession::addFreeformMask(const QString &clipId, const QJsonObject &path)
{
    QJsonObject clean;
    if (!cleanPath(path, &clean))
        return -1;
    int index = -1;
    edit(QStringLiteral("Pen Mask"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        if (c.kind == kAudio || c.kind == QLatin1String("camera") || c.kind == QLatin1String("light"))
            return false;
        QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        QJsonObject mask = vmask::make(QStringLiteral("freeform"));
        mask.insert("path", clean);
        syncMaskBounds(mask);
        index = int(masks.size());
        masks.append(mask);
        c.raw.insert(QLatin1String("vectorMasks"), masks);
        return true;
    });
    return index;
}

bool EditSession::setVectorMaskPath(const QString &clipId, int index, const QJsonObject &path)
{
    QJsonObject clean;
    if (!cleanPath(path, &clean))
        return false;
    return edit(QStringLiteral("Edit Mask Path"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        if (index < 0 || index >= masks.size())
            return false;
        QJsonObject mask = masks.at(index).toObject();
        mask.insert("shape", QStringLiteral("freeform"));
        mask.insert("path", clean);
        syncMaskBounds(mask);
        masks.replace(index, mask);
        c.raw.insert(QLatin1String("vectorMasks"), masks);
        return true;
    });
}

QString EditSession::addPenLayer(double start, const QJsonObject &path)
{
    QJsonObject clean;
    if (!validTime(start) || !cleanPath(path, &clean))
        return {};
    QString id;
    edit(QStringLiteral("Pen Shape Layer"), false, [&](Project &p) {
        Clip clip = makeClip(QStringLiteral("solid"), {}, std::max(0.0, snapFrame(p, start)),
                             std::max(1 / p.fps, snapFrame(p, 5.0)));
        clip.raw.insert("color", colorJson(Rgba{0.96, 0.96, 0.98, 1}));
        QJsonObject mask = vmask::make(QStringLiteral("freeform"));
        mask.insert("path", clean);
        mask.insert("strokeWidth", 8.0);
        syncMaskBounds(mask);
        clip.raw.insert(QLatin1String("vectorMasks"), QJsonArray{mask});
        id = clip.id;
        return placeGenerated(p, clip, QString());
    });
    return id;
}

namespace {

bool movable(const Clip &c)
{
    return c.kind == kVideo || c.kind == QLatin1String("image") || c.kind == QLatin1String("solid")
        || c.kind == QLatin1String("model3D");
}

// Writes the transform back; fitted and centred with nothing else set is what "no transform" means.
void putTransform(Clip &c, QJsonObject t)
{
    for (const auto &[name, fallback] : {std::pair{"scale", 1.0}, std::pair{"x", 0.0}, std::pair{"y", 0.0}})
        if (!t.contains(QLatin1String(name)))
            t.insert(QLatin1String(name), fallback);
    if (t.size() == 3 && t.value("scale").toDouble() == 1 && t.value("x").toDouble() == 0
        && t.value("y").toDouble() == 0)
        c.raw.remove("transform");
    else
        c.raw.insert("transform", t);
}

QString moveName(const QString &which)
{
    return which == QLatin1String("zoom") ? QStringLiteral("Zoom")
        : which == QLatin1String("xMove") ? QStringLiteral("X Move") : QStringLiteral("Y Move");
}

} // namespace

bool EditSession::toggleMoves(const QStringList &clipIds, const QString &which)
{
    if (!moves::isKind(which))
        return false;
    return edit(moveName(which), false, [&](Project &p) {
        QList<Clip *> clips;
        for (Clip &c : p.clips)
            if (clipIds.contains(c.id) && movable(c) && !isLocked(p, c.trackId))
                clips << &c;
        const auto has = [&](const Clip *c) {
            return c->raw.value("transform").toObject().value(which).isObject();
        };
        const bool allOn = std::all_of(clips.cbegin(), clips.cend(), has);
        for (Clip *c : std::as_const(clips)) {
            QJsonObject t = c->raw.value("transform").toObject();
            if (allOn) {
                t.remove(which);
            } else if (!has(c)) {
                QJsonObject move = moves::starter(QStringLiteral("in"), c->duration);
                const double scale = moves::scaleOf(t);
                if (which == QLatin1String("zoom")) {
                    if (scale <= 1.01)
                        t.insert("scale", 2.0);
                } else {
                    // A centred clip gets a modest offset, so the curve shows a move at once.
                    const QString axis = which.left(1);
                    const double reach = moves::axisReach(scale);
                    if (std::abs(t.value(axis).toDouble()) < 1e-4 && reach > 1e-4) {
                        const double nudge = std::min(0.25, reach * 0.5);
                        t.insert(axis, moves::fills(scale) ? -nudge : nudge);
                    }
                    move.insert("from", 0.0);
                }
                t.insert(which, move);
            }
            putTransform(*c, t);
        }
        return !clips.isEmpty();
    });
}

bool EditSession::setMove(const QStringList &clipIds, const QString &which, const QJsonObject &move, double length,
                          std::optional<double> target)
{
    const bool zoom = which == QLatin1String("zoom");
    QJsonObject clean;
    if (!moves::isKind(which) || (target && !std::isfinite(*target)))
        return false;
    if (!move.isEmpty()) {
        const QString mode = move.value("mode").toString();
        const double from = move.value("from").toDouble(zoom ? 1 : 0);
        if (!moves::isMode(mode) || !(length > 0) || !std::isfinite(length) || !std::isfinite(from))
            return false;
        clean = moves::fit({{"mode", mode},
                            {"p1", move.value("p1")},
                            {"p2", move.value("p2")},
                            {"p3", move.value("p3")},
                            {"p4", move.value("p4")},
                            {"smooth", move.value("smooth").toBool(true)}}, length);
        if (!zoom)
            clean.insert("from", std::clamp(from, -5.0, 5.0));
        else if (std::abs(from - 1) >= 1e-4) // from the full frame is the default, left out as on the Mac
            clean.insert("from", std::clamp(from, 0.05, 10.0));
    }
    return edit(moveName(which), false, [&](Project &p) {
        bool any = false;
        for (Clip &c : p.clips) {
            if (!clipIds.contains(c.id) || !movable(c) || isLocked(p, c.trackId))
                continue;
            QJsonObject t = c.raw.value("transform").toObject();
            if (clean.isEmpty())
                t.remove(which);
            else
                t.insert(which, moves::scaled(clean, length, c.duration));
            if (target)
                t.insert(zoom ? QStringLiteral("scale") : which.left(1),
                         zoom ? std::clamp(*target, 0.05, 10.0) : std::clamp(*target, -10.0, 10.0));
            moves::clampOffsets(t);
            putTransform(c, t);
            any = true;
        }
        return any;
    });
}

const QStringList &EditSession::sections()
{
    static const QStringList names{"transform", "layer3D", "grade", "hueSaturation", "levels",
                                   "greenScreen", "mask", "stylize", "dropShadow", "vectorMasks",
                                   "titleText", "titleOutline", "titleAnimation", "titleShadow", "titlePosition"};
    return names;
}

namespace {
// The fields of a title's style that each of its sections holds (Mac InspectorView+Effects); empty for
// the sections that are a whole value of the clip.
QStringList titleFields(const QString &section)
{
    if (section == QLatin1String("titleText")) return {"fontName", "bold", "size", "color"};
    if (section == QLatin1String("titleOutline")) return {"outline"};
    if (section == QLatin1String("titleAnimation")) return {"animation"};
    if (section == QLatin1String("titleShadow")) return {"shadow"};
    if (section == QLatin1String("titlePosition")) return {"x", "y"};
    return {};
}
} // namespace

QJsonObject EditSession::sectionValues(const Clip &clip, const QString &section)
{
    if (section == QLatin1String("vectorMasks")) {
        const QJsonArray masks = clip.raw.value(section).toArray();
        return masks.isEmpty() ? QJsonObject{} : QJsonObject{{"masks", masks}};
    }
    const QStringList fields = titleFields(section);
    if (fields.isEmpty())
        return clip.raw.value(section).toObject();
    const QJsonObject style = clip.raw.value("text").toObject();
    QJsonObject out;
    for (const QString &field : fields)
        if (style.contains(field))
            out.insert(field, style.value(field));
    return out;
}

bool EditSession::pasteSection(const QStringList &clipIds, const QString &section, const QJsonObject &values)
{
    if (!sections().contains(section) || (values.isEmpty() && section == QLatin1String("titleText")))
        return false; // a title always has a font, a size and a colour
    const QStringList fields = titleFields(section);
    return edit(values.isEmpty() ? QStringLiteral("Reset Section") : QStringLiteral("Paste Section"), false,
                [&](Project &p) {
        bool any = false;
        for (Clip &c : p.clips) {
            if (!clipIds.contains(c.id) || isLocked(p, c.trackId))
                continue;
            if (!fields.isEmpty()) {
                if (c.kind != QLatin1String("text"))
                    continue;
                QJsonObject style = c.raw.value("text").toObject();
                for (const QString &field : fields) {
                    if (values.contains(field))
                        style.insert(field, values.value(field));
                    else if (section == QLatin1String("titlePosition"))
                        style.insert(field, 0.5); // the middle of the frame
                    else
                        style.remove(field);
                }
                c.raw.insert("text", style);
                any = true;
                continue;
            }
            const bool picture = c.kind == kVideo || c.kind == QLatin1String("image") || c.precompId.has_value();
            const bool visual = movable(c) || c.kind == QLatin1String("text");
            const bool footageOnly = section == QLatin1String("hueSaturation") || section == QLatin1String("levels")
                || section == QLatin1String("greenScreen");
            if (footageOnly ? !picture : section == QLatin1String("transform") ? !movable(c) : !visual)
                continue;
            if (section == QLatin1String("vectorMasks")) {
                const QJsonArray masks = values.value("masks").toArray();
                if (masks.isEmpty())
                    c.raw.remove(section);
                else
                    c.raw.insert(section, masks);
                any = true;
                continue;
            }
            QJsonObject next = values;
            if (section == QLatin1String("layer3D")) {
                // The parent is a link between layers, not a value: each clip keeps its own (a pasted one
                // could also close a loop).
                const QJsonValue parent = c.raw.value(section).toObject().value("parentID");
                next.remove("parentID");
                if (parent.isString())
                    next.insert("parentID", parent);
            }
            if (next.isEmpty())
                c.raw.remove(section);
            else
                c.raw.insert(section, next);
            any = true;
        }
        return any;
    });
}

QString EditSession::anchorBlocker(const QString &clipId) const
{
    const Clip *c = findClip(project(), clipId);
    if (!c || !(c->kind == kVideo || c->kind == QLatin1String("image") || c->kind == QLatin1String("solid")
                || c->kind == QLatin1String("model3D")))
        return QStringLiteral("has no picture to pivot");
    const QJsonObject t = c->raw.value("transform").toObject();
    for (const char *move : {"zoom", "xMove", "yMove"})
        if (t.contains(QLatin1String(move)) && !t.value(QLatin1String(move)).isNull())
            return QStringLiteral("has an animated zoom or X/Y move: remove it first");
    for (const char *track : {"x", "y", "scale", "rotation"})
        if (!animKeys(*c, track).isEmpty())
            return QStringLiteral("has keyframes on position, scale or rotation: the pivot can't be moved without the picture jumping");
    return {};
}

bool EditSession::moveAnchor(const QStringList &clipIds, double x, double y)
{
    if (!std::isfinite(x) || !std::isfinite(y))
        return false;
    x = std::clamp(x, -1.0, 1.0);
    y = std::clamp(y, -1.0, 1.0);
    QStringList free;
    for (const QString &id : clipIds)
        if (anchorBlocker(id).isEmpty())
            free << id;
    return edit(QStringLiteral("Anchor Point"), false, [&](Project &p) {
        bool changed = false;
        for (const QString &id : std::as_const(free)) {
            const qsizetype i = indexOfClip(p, id);
            if (i < 0 || isLocked(p, p.clips[i].trackId))
                continue;
            Clip &c = p.clips[i];
            const QJsonObject t = c.raw.value("transform").toObject();
            const QJsonObject layer = c.raw.value("layer3D").toObject();
            const double w = p.width, h = p.height;
            const double dx = (x * 0.5 - t.value("anchorX").toDouble()) * w;
            const double dy = (y * 0.5 - t.value("anchorY").toDouble()) * h;
            if (dx == 0 && dy == 0)
                continue;
            const double turn = (layer.value("is3D").toBool() ? layer.value("rotZ").toDouble() : 0) * std::numbers::pi / 180;
            const double s = t.value("scale").toDouble(1);
            // centre = position + a - sR a, so keeping it: position -= (I - sR) d
            const double px = t.value("x").toDouble() - (dx - s * (std::cos(turn) * dx - std::sin(turn) * dy)) / w;
            const double py = t.value("y").toDouble() - (dy - s * (std::sin(turn) * dx + std::cos(turn) * dy)) / h;
            setTransformValue(c, "x", px);
            setTransformValue(c, "y", py);
            setAnchorValue(c, "anchorX", x * 0.5);
            setAnchorValue(c, "anchorY", y * 0.5);
            changed = true;
        }
        return changed;
    });
}

bool EditSession::setClipProperty(const QString &clipId, ClipProperty property, const QVariant &value,
                                  std::optional<double> atTime)
{
    if (atTime && !validTime(*atTime))
        return false;
    bool numberOk = false;
    double number = value.toDouble(&numberOk);
    const bool numeric = property != ClipProperty::Text && property != ClipProperty::Color;
    if (numeric && (!numberOk || !std::isfinite(number)))
        return false;

    static const char *const names[] = {"Opacity", "Scale", "Position X", "Position Y", "Rotation",
                                        "Fade In", "Fade Out", "Volume", "Speed",
                                        "Text", "Color", "Anchor X", "Anchor Y"};
    return edit(QString::fromUtf8(names[static_cast<int>(property)]), property == ClipProperty::Speed,
                [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        const bool visual = c.kind != kAudio && c.kind != QLatin1String("camera") && c.kind != QLatin1String("light");

        switch (property) {
        case ClipProperty::Opacity:
            return visual && setVisual(c, property, std::clamp(number, 0.0, 1.0), atTime);
        case ClipProperty::Scale:
            return visual && setVisual(c, property, std::clamp(number, 0.05, 10.0), atTime);
        case ClipProperty::X:
        case ClipProperty::Y:
            return visual && setVisual(c, property, std::clamp(number, -10.0, 10.0), atTime);
        case ClipProperty::Rotation:
            return visual && setVisual(c, property, std::clamp(number, -720.0, 720.0), atTime);
        case ClipProperty::AnchorX:
        case ClipProperty::AnchorY:
            return (c.kind == kVideo || c.kind == QLatin1String("image") || c.kind == QLatin1String("solid")
                    || c.kind == QLatin1String("model3D"))
                && setAnchorValue(c, property == ClipProperty::AnchorX ? "anchorX" : "anchorY",
                                  std::clamp(number, -2.0, 2.0));
        case ClipProperty::FadeIn:
            c.fadeIn = number;
            clampFades(c);
            return true;
        case ClipProperty::FadeOut:
            c.fadeOut = std::clamp(number, 0.0, c.duration - c.fadeIn);
            return true;
        case ClipProperty::GainDB:
            c.gainDB = std::clamp(number, -60.0, 12.0);
            return true;
        case ClipProperty::Speed: {
            QSet<QString> ids = unlocked(p, linked(p, {c.id}));
            const double speed = std::clamp(number, 0.05, 100.0);
            if (!playsSource(c) || c.speed == speed)
                return false;
            retime(p, ids, speed);
            return true;
        }
        case ClipProperty::Text: {
            if (c.kind != QLatin1String("text"))
                return false;
            QJsonObject text = c.raw.contains("text") ? c.raw.value("text").toObject() : textJson({});
            text.insert("string", value.toString());
            c.raw.insert("text", text);
            return true;
        }
        case ClipProperty::Color: {
            const QVariantList list = value.toList();
            if (c.kind != QLatin1String("solid") || c.precompId || list.size() != 4)
                return false;
            double v[4];
            for (int k = 0; k < 4; ++k) {
                bool ok = false;
                v[k] = list.at(k).toDouble(&ok);
                if (!ok || !std::isfinite(v[k]))
                    return false;
            }
            c.raw.insert("color", colorJson({v[0], v[1], v[2], v[3]}));
            return true;
        }
        }
        return false;
    });
}

QVariant EditSession::clipProperty(const QString &clipId, ClipProperty property, std::optional<double> atTime) const
{
    const Clip *c = findClip(project(), clipId);
    if (!c)
        return {};
    switch (property) {
    case ClipProperty::FadeIn: return c->fadeIn;
    case ClipProperty::FadeOut: return c->fadeOut;
    case ClipProperty::GainDB: return c->gainDB;
    case ClipProperty::Speed: return c->speed;
    case ClipProperty::AnchorX:
    case ClipProperty::AnchorY: return staticValue(*c, property);
    case ClipProperty::Text: return c->text();
    case ClipProperty::Color: {
        const QJsonObject o = c->raw.value("color").toObject();
        return QVariantList{o.value("r").toDouble(), o.value("g").toDouble(), o.value("b").toDouble(),
                            o.value("a").toDouble()};
    }
    default: break;
    }
    const double local = atTime ? std::clamp(*atTime - c->start, 0.0, c->duration) : 0.0;
    if (const auto v = keysValue(animKeys(*c, animName(property)), local))
        return *v;
    return staticValue(*c, property);
}

bool EditSession::isTransitionKind(const QString &kind)
{
    // The raw values of TransitionKind.swift.
    static const QStringList kinds = QStringLiteral(
        "dissolve dipToBlack wipe linearWipe blinds flash blur slide push drop color_push zoom cross_zoom "
        "vertigo whip_pan spin page_peel curtain kaleidoscope heart mosaic star roll neon shatter wave_curtain "
        "glitch iris burn pixel_dissolve pinwheel diamond blinds_h checker spiral clock stripes bricks aperture "
        "box zigzag noise").split(QLatin1Char(' '));
    return kinds.contains(kind);
}

const QStringList &EditSession::blendModes()
{
    static const QStringList modes{
        "normal", "darken", "multiply", "colorBurn", "lighten", "screen", "colorDodge", "add",
        "overlay", "softLight", "hardLight", "difference", "exclusion", "hue", "saturation", "color", "luminosity"
    };
    return modes;
}

bool EditSession::setBlendMode(const QString &clipId, const QString &mode)
{
    if (!blendModes().contains(mode))
        return false;
    return edit(QStringLiteral("Blend Mode"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || p.clips[i].kind == kAudio || isLocked(p, p.clips[i].trackId))
            return false;
        auto &raw = p.clips[i].raw;
        if (raw.value("blend").toString("normal") == mode)
            return false;
        if (mode == "normal")
            raw.remove("blend");
        else
            raw.insert("blend", mode);
        return true;
    });
}

bool EditSession::setTransition(const QString &clipId, const QString &kind, double duration)
{
    if (!isTransitionKind(kind) || !validTime(duration) || duration <= 0)
        return false;
    return edit(QStringLiteral("Transition"), true, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || p.clips[i].kind == kAudio || isLocked(p, p.clips[i].trackId))
            return false;
        Transition t = p.clips[i].transitionIn.value_or(Transition());
        t.kind = kind;
        t.duration = duration;
        p.clips[i].transitionIn = t;
        makeRoomForTransition(p, clipId);
        return true;
    });
}

bool EditSession::removeTransition(const QString &clipId)
{
    return edit(QStringLiteral("Remove Transition"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || !p.clips[i].transitionIn || isLocked(p, p.clips[i].trackId))
            return false;
        p.clips[i].transitionIn.reset();
        return true;
    });
}

// ---------------------------------------------------------------------------------------------
// Tracks and markers

QString EditSession::appendTrack(Project &project, const QString &kind)
{
    return addTrackTo(project, kind);
}

QString EditSession::addTrack(const QString &kind)
{
    if (kind != kVideo && kind != kAudio)
        return {};
    QString id;
    const bool done = edit(QStringLiteral("Add Track"), false, [&](Project &p) {
        id = addTrackTo(p, kind);
        return true;
    });
    return done ? id : QString();
}

bool EditSession::removeTrack(const QString &trackId)
{
    commitGesture();
    return edit(QStringLiteral("Delete Track"), false, [&](Project &p) {
        const Track *t = findTrack(p, trackId);
        if (!t || t->locked)
            return false;
        QList<Track> &list = t->kind == kAudio ? p.audioTracks : p.videoTracks;
        if (list.size() <= 1)
            return false;
        list.removeAt(trackIndex(list, trackId));
        for (Track &track : p.audioTracks)
            if (track.duckUnder == trackId) track.duckUnder.reset();
        p.clips.removeIf([&](const Clip &c) { return c.trackId == trackId; });
        return true;
    });
}

bool EditSession::setDucking(const QString &trackId, const QString &voiceId, double db)
{
    if (trackId == voiceId || !std::isfinite(db) || db < -60 || db > 0) return false;
    return edit(QStringLiteral("Audio Ducking"), false, [&](Project &p) {
        const qsizetype i = trackIndex(p.audioTracks, trackId);
        if (i < 0 || p.audioTracks.at(i).locked || (!voiceId.isEmpty() && trackIndex(p.audioTracks, voiceId) < 0))
            return false;
        auto &track = p.audioTracks[i];
        if (track.duckUnder.value_or(QString()) == voiceId && db == track.duckDB) return false;
        if (voiceId.isEmpty()) track.duckUnder.reset();
        else track.duckUnder = voiceId;
        track.duckDB = db;
        return true;
    });
}

bool EditSession::setTrackGain(const QString &trackId, double db)
{
    if (!std::isfinite(db))
        return false;
    return edit(QStringLiteral("Track Level"), false, [&](Project &p) {
        for (Track &t : p.audioTracks) {
            if (t.id != trackId)
                continue;
            t.gainDB = std::clamp(db, -60.0, 12.0);
            return true;
        }
        return false;
    });
}

bool EditSession::setTrackFlag(const QString &trackId, TrackFlag which, bool on)
{
    static const char *const names[] = {"Ocultar pista", "Silenciar pista", "Solo", "Bloquear pista"};
    return edit(QString::fromUtf8(names[static_cast<int>(which)]), false, [&](Project &p) {
        for (QList<Track> *list : {&p.videoTracks, &p.audioTracks}) {
            for (Track &t : *list) {
                if (t.id != trackId)
                    continue;
                bool &value = which == TrackFlag::Hidden ? t.hidden
                    : which == TrackFlag::Muted          ? t.muted
                    : which == TrackFlag::Solo           ? t.solo
                                                         : t.locked;
                if (value == on)
                    return false;
                value = on;
                return true;
            }
        }
        return false;
    });
}

QString EditSession::addMarker(double time, const QString &name, const QString &tint)
{
    static const QStringList tints = QStringLiteral("white yellow green blue purple red").split(QLatin1Char(' '));
    if (!validTime(time) || !tints.contains(tint))
        return {};
    const double t = std::max(0.0, snapFrame(project(), time));
    if (project().markers)
        for (const Marker &m : std::as_const(*project().markers))
            if (std::abs(m.time - t) < 0.5 / project().fps)
                return m.id;
    Marker marker;
    marker.id = newId();
    marker.time = t;
    marker.tint = tint;
    marker.name = !name.isEmpty()
        ? name
        : QStringLiteral("Marker %1").arg((project().markers ? project().markers->size() : 0) + 1);
    const bool done = edit(QStringLiteral("Add Marker"), false, [&](Project &p) {
        if (!p.markers)
            p.markers = QList<Marker>();
        p.markers->append(marker);
        return true;
    });
    return done ? marker.id : QString();
}

bool EditSession::markRange(RangeAction action, double time)
{
    if (!std::isfinite(time) || time < 0 || time > activeComposition().duration())
        return false;
    return edit(QStringLiteral("Change In and Out"), false, [&](Project &p) {
        const double at = snapFrame(p, time);
        switch (action) {
        case RangeAction::SetIn:
            p.inPoint = at;
            if (p.outPoint && *p.outPoint <= at)
                p.outPoint.reset();
            break;
        case RangeAction::SetOut:
            p.outPoint = at;
            if (p.inPoint && *p.inPoint >= at)
                p.inPoint.reset();
            break;
        case RangeAction::Clear:
            p.inPoint.reset();
            p.outPoint.reset();
            break;
        }
        return true;
    });
}

bool EditSession::renameMarker(const QString &markerId, const QString &name)
{
    const QString trimmed = name.trimmed();
    if (trimmed.isEmpty() || trimmed.size() > 200)
        return false;
    return edit(QStringLiteral("Rename Marker"), false, [&](Project &p) {
        if (!p.markers)
            return false;
        for (Marker &m : *p.markers)
            if (m.id == markerId) {
                if (m.name == trimmed)
                    return false;
                m.name = trimmed;
                return true;
            }
        return false;
    });
}

bool EditSession::setMarkerTint(const QString &markerId, const QString &tint)
{
    static const QStringList tints = QStringLiteral("white yellow green blue purple red").split(QLatin1Char(' '));
    if (!tints.contains(tint))
        return false;
    return edit(QStringLiteral("Marker Color"), false, [&](Project &p) {
        if (!p.markers)
            return false;
        for (Marker &m : *p.markers)
            if (m.id == markerId) {
                if (m.tint == tint)
                    return false;
                m.tint = tint;
                return true;
            }
        return false;
    });
}

bool EditSession::moveMarker(const QString &markerId, double time)
{
    if (!validTime(time))
        return false;
    return edit(QStringLiteral("Move Marker"), true, [&](Project &p) { // a drag: each call is the total movement
        if (!p.markers)
            return false;
        const double t = std::max(0.0, snapFrame(p, time));
        for (const Marker &other : std::as_const(*p.markers))
            if (other.id != markerId && std::abs(other.time - t) < 0.5 / p.fps)
                return false; // one marker per frame, as addMarker keeps it
        for (Marker &m : *p.markers)
            if (m.id == markerId) {
                if (std::abs(m.time - t) < 1e-9)
                    return false;
                m.time = t;
                return true;
            }
        return false;
    });
}

bool EditSession::removeMarker(const QString &markerId)
{
    return edit(QStringLiteral("Delete Marker"), false, [&](Project &p) {
        if (!p.markers || !p.markers->removeIf([&](const Marker &m) { return m.id == markerId; }))
            return false;
        if (p.markers->isEmpty())
            p.markers.reset();
        return true;
    });
}

// ---------------------------------------------------------------------------------------------
// Keyframe authoring (ClipAnimation.swift). Times are timeline seconds.

bool EditSession::changeEffect(const QString &clipId,const QString &id,const QString &action,double value)
{
    return edit("Effects",false,[&](Project &p) {
        const auto i=indexOfClip(p,clipId);
        if (i<0 || isLocked(p,p.clips.at(i).trackId) || !std::isfinite(value)) return false;
        auto &c=p.clips[i];
        if (c.kind==kAudio || c.kind=="camera" || c.kind=="light") return false;
        auto list=c.raw.value("fx").toArray();
        if (action=="add") {
            if (!fx::find(id)) return false;
            list.append(QJsonObject{{"id",newId()},{"on",true},{"kind",id},{"values",QJsonObject{}}});
        } else {
            qsizetype slot=0;
            while (slot<list.size() && list.at(slot).toObject().value("id").toString().toUpper()!=id) ++slot;
            if (slot==list.size()) return false;
            auto obj=list.at(slot).toObject();
            if (action=="remove") {
                list.removeAt(slot);
                const auto tracks=c.raw.value("anim").toObject().value("tracks").toObject();
                for (const auto &key:tracks.keys())
                    if (key.startsWith("fx."+id+".")) setAnimKeys(c,key.toUtf8().constData(),{});
            } else if (action=="up" || action=="down") {
                const auto dest=slot+(action=="up"?-1:1);
                if (dest<0 || dest>=list.size()) return false;
                list.removeAt(slot);
                list.insert(dest,obj);
            } else {
                if (action=="toggle") obj.insert("on",!obj.value("on").toBool(true));
                else if (const auto *param=fx::parameter(obj,action)) {
                    auto values=obj.value("values").toObject();
                    values.insert(action,std::clamp(value,param->low,param->high));
                    obj.insert("values",values);
                } else return false;
                if (list.at(slot)==obj) return false;
                list.replace(slot,obj);
            }
        }
        if (list.isEmpty()) c.raw.remove("fx");
        else c.raw.insert("fx",list);
        return true;
    });
}

bool EditSession::setLook(const QString &clipId,const QString &name)
{
    return edit("Color look",false,[&](Project &p){
        const auto i=indexOfClip(p,clipId);
        if (i<0 || isLocked(p,p.clips.at(i).trackId)) return false;
        auto &c=p.clips[i];
        if (c.kind==kAudio || c.raw.value("grade").toObject().value("look").toString()==name) return false;
        adjust::set(c.raw,"grade.off",0);
        auto grade=c.raw.value("grade").toObject();
        if (name.isEmpty()) grade.remove("look");
        else grade.insert("look",name);
        c.raw.insert("grade",grade);
        return true;
    });
}

bool EditSession::setAdjustment(const QString &clipId,const QString &path,double value)
{
    return edit(path, false, [&](Project &p) {
        const auto i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p,p.clips.at(i).trackId)) return false;
        auto &c = p.clips[i];
        if (path == "fadeInCurve" || path == "fadeOutCurve") {
            static const QStringList curves{"linear","easeIn","easeOut","smooth"};
            if (!(value >= 0 && value < curves.size()) || value != int(value)) return false;
            if (c.raw.value(path).toString("linear") == curves.at(int(value))) return false;
            c.raw.insert(path,curves.at(int(value)));
            return true;
        }
        return c.kind != kAudio && adjust::set(c.raw,path,value);
    });
}

bool EditSession::isAnimatable(const QString &track)
{
    if (track.startsWith("stylize.") && track!="stylize.mirror" && track!="stylize.on")
        return adjust::schema().value("stylize").contains(track.mid(8));
    if (track.startsWith("fx.") && track.count('.')==2) return true;
    if (adjust::tracks().contains(track)) return true;
    static const QStringList tracks{QStringLiteral("x"), QStringLiteral("y"), QStringLiteral("scale"),
                                    QStringLiteral("rotation"), QStringLiteral("opacity"), QStringLiteral("posZ"),
                                    QStringLiteral("rotX"), QStringLiteral("rotY")};
    static const QStringList cameraTracks{"cam.posX", "cam.posY", "cam.posZ", "cam.poiX", "cam.poiY", "cam.poiZ",
                                          "cam.rotX", "cam.rotY", "cam.rotZ", "cam.fov", "cam.dofFocus", "cam.dofAperture",
                                          "light.posX", "light.posY", "light.posZ", "light.intensity"};
    return tracks.contains(track) || cameraTracks.contains(track);
}

QJsonArray EditSession::keyframes(const QString &clipId, const QString &track) const
{
    const Clip *c = findClip(project(), clipId);
    return c ? animKeys(*c, track.toUtf8().constData()) : QJsonArray();
}

double EditSession::trackValue(const QString &clipId, const QString &track, double atTime) const
{
    const Clip *c = findClip(project(), clipId);
    return c && isAnimatable(track) && validTime(atTime) ? shownValue(*c, track, atTime) : 0;
}

template <typename Body>
bool EditSession::editKeys(const QString &name, const QString &clipId, const QString &track, Body body)
{
    if (!isAnimatable(track))
        return false;
    return edit(name, false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId))
            return false;
        Clip &c = p.clips[i];
        const bool rig = track.startsWith("cam.") || track.startsWith("light.");
        if (c.kind == kAudio || (!rig && (c.kind == QLatin1String("camera") || c.kind == QLatin1String("light"))))
            return false;
        if (rig && c.kind != (track.startsWith("cam.") ? QLatin1String("camera") : QLatin1String("light")))
            return false;
        if (track.startsWith("fx.") && !fx::tracks(c.raw).contains(track)) return false;
        const QByteArray key = track.toUtf8();
        QJsonArray keys = animKeys(c, key.constData());
        if (!body(c, keys))
            return false;
        setAnimKeys(c, key.constData(), keys);
        return true;
    });
}

bool EditSession::setKeyframe(const QString &clipId, const QString &track, double atTime, double value)
{
    if (!validTime(atTime) || !std::isfinite(value))
        return false;
    return editKeys(QStringLiteral("Keyframe"), clipId, track, [&](Clip &c, QJsonArray &keys) {
        const double local = std::clamp(atTime - c.start, 0.0, c.duration);
        const qsizetype at = keyIndex(keys, local);
        if (at >= 0) {
            QJsonObject k = keys.at(at).toObject();
            k.insert("v", value);
            keys.replace(at, k);
        } else {
            insertKey(keys, keyframe(local, value));
        }
        return true;
    });
}

bool EditSession::removeKeyframe(const QString &clipId, const QString &track, double atTime)
{
    if (!validTime(atTime))
        return false;
    return editKeys(QStringLiteral("Remove Keyframe"), clipId, track, [&](Clip &c, QJsonArray &keys) {
        const qsizetype at = keyIndex(keys, std::clamp(atTime - c.start, 0.0, c.duration));
        if (at < 0)
            return false;
        keys.removeAt(at);
        return true;
    });
}

bool EditSession::toggleKeyframe(const QString &clipId, const QString &track, double atTime)
{
    const Clip *c = findClip(project(), clipId);
    if (!c || !validTime(atTime))
        return false;
    const double local = std::clamp(atTime - c->start, 0.0, c->duration);
    if (keyIndex(animKeys(*c, track.toUtf8().constData()), local) >= 0)
        return removeKeyframe(clipId, track, atTime);
    return setKeyframe(clipId, track, atTime, shownValue(*c, track, atTime));
}

bool EditSession::moveKeyframe(const QString &clipId, const QString &track, double fromTime, double toTime)
{
    if (!validTime(fromTime) || !validTime(toTime))
        return false;
    return editKeys(QStringLiteral("Move Keyframe"), clipId, track, [&](Clip &c, QJsonArray &keys) {
        const qsizetype at = keyIndex(keys, std::clamp(fromTime - c.start, 0.0, c.duration));
        if (at < 0)
            return false;
        QJsonObject k = keys.at(at).toObject();
        const double to = std::clamp(toTime - c.start, 0.0, c.duration);
        if (std::abs(k.value("t").toDouble() - to) < 1e-9)
            return false;
        keys.removeAt(at);
        const qsizetype under = keyIndex(keys, to);
        if (under >= 0)
            keys.removeAt(under);
        k.insert("t", to);
        insertKey(keys, k);
        return true;
    });
}

bool EditSession::setKeyframeEase(const QString &clipId, const QString &track, double atTime, const QString &ease)
{
    if (!validTime(atTime) || !easeNames().contains(ease))
        return false;
    return editKeys(QStringLiteral("Keyframe Easing"), clipId, track, [&](Clip &c, QJsonArray &keys) {
        const qsizetype at = keyIndex(keys, std::clamp(atTime - c.start, 0.0, c.duration));
        if (at < 0)
            return false;
        QJsonObject k = keys.at(at).toObject();
        k.insert("ease", ease);
        keys.replace(at, k);
        return true;
    });
}

// ---------------------------------------------------------------------------------------------
// Title style (TextStyle in Project.swift). Outline and shadow are always written complete.

bool EditSession::setTitleStyle(const QString &clipId, const QVariantMap &patch)
{
    return edit(QStringLiteral("Text Style"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId) || p.clips[i].kind != QLatin1String("text"))
            return false;
        Clip &c = p.clips[i];
        QJsonObject text = c.raw.contains("text") ? c.raw.value("text").toObject() : textJson(QStringLiteral("Text"));
        bool changed = false;
        for (auto it = patch.cbegin(); it != patch.cend(); ++it)
            changed |= applyStyle(text, it.key(), it.value());
        if (!changed)
            return false;
        c.raw.insert("text", text);
        return true;
    });
}

// ---------------------------------------------------------------------------------------------
// Timeline operations driven by the MCP tools (EditorModel.swift: freezeFrame, reverseSelection,
// detachAudio, alignClips, distributeClips, closeAllGaps, rippleTrim, pasteProperties, evenOutLevels).

namespace {

bool isFootage(const Clip &c) { return c.kind == kVideo || c.kind == QLatin1String("image"); }

bool isTransformable(const Clip &c)
{
    return c.kind == kVideo || c.kind == QLatin1String("image") || c.kind == QLatin1String("solid")
        || c.kind == QLatin1String("model3D");
}

// Copies `key` from one clip's raw JSON to another's, or takes it off when the source has none.
void copyKeyOrRemove(const QJsonObject &from, QJsonObject &to, const char *key)
{
    const QLatin1String k(key);
    if (from.contains(k))
        to.insert(k, from.value(k));
    else
        to.remove(k);
}

// The same curve measured from the other end of a file `length` long (SpeedRamp.mirrored).
QJsonObject mirroredRamp(const QJsonObject &r, double length)
{
    QJsonObject o = r;
    o.insert("inFrom", length - r.value("outTo").toDouble());
    o.insert("inTo", length - r.value("outFrom").toDouble());
    o.insert("outFrom", length - r.value("inTo").toDouble());
    o.insert("outTo", length - r.value("inFrom").toDouble());
    o.insert("startSpeed", r.value("endSpeed").toDouble());
    o.insert("endSpeed", r.value("startSpeed").toDouble());
    return o;
}

// Half the visible width and height of a clip as a fraction of the frame (visualHalfSize).
std::pair<double, double> halfSize(const Project &p, const Clip &c, double scale)
{
    const double cw = std::max(1.0, double(p.width)), ch = std::max(1.0, double(p.height));
    const QJsonObject shape = c.raw.value("shape").toObject();
    if (!shape.isEmpty()) {
        const double side = std::min(cw, ch);
        return {0.5 * (shape.value("width").toDouble(0.5) * side) / cw * scale,
                0.5 * (shape.value("height").toDouble(0.5) * side) / ch * scale};
    }
    if (c.assetId) {
        if (const MediaAsset *a = p.asset(*c.assetId); a && a->width > 0 && a->height > 0) {
            const double fit = std::min(cw / a->width, ch / a->height);
            return {0.5 * (a->width * fit) / cw * scale, 0.5 * (a->height * fit) / ch * scale};
        }
    }
    return {0.5 * scale, 0.5 * scale};
}

double clampedAxis(const Clip &c, double v)
{
    const double scale = c.raw.value("transform").toObject().value("scale").toDouble(1);
    if (!(scale > 1.001))
        return v;
    const double m = (scale - 1) / 2;
    return std::min(std::max(v, -m), m);
}

// Sets a clip's X (horizontal) or Y offset: the static value, and the key at `atTime` when it is animated.
void placeAxis(Clip &c, bool horizontal, double value, double atTime)
{
    const char *name = horizontal ? "x" : "y";
    if (c.kind == QLatin1String("text")) {
        QJsonObject text = c.raw.contains("text") ? c.raw.value("text").toObject() : textJson(QStringLiteral("Text"));
        text.insert(QLatin1String(name), std::min(std::max(0.5 + value, 0.0), 1.0));
        c.raw.insert("text", text);
    } else {
        setTransformValue(c, name, value);
    }
    if (!animKeys(c, name).isEmpty())
        setVisual(c, horizontal ? ClipProperty::X : ClipProperty::Y, value, atTime);
}

// The gap on a track around time `t`: {start, end}, or nothing when a clip is there or the track has no gap.
std::optional<std::pair<double, double>> gapOn(const Project &p, const QString &trackId, double t)
{
    double before = 0, after = std::numeric_limits<double>::infinity();
    for (const Clip &c : p.clips) {
        if (c.trackId != trackId)
            continue;
        if (t >= c.start && t < c.end())
            return std::nullopt;
        if (c.end() <= t + 1e-9)
            before = std::max(before, c.end());
        if (c.start >= t - 1e-9)
            after = std::min(after, c.start);
    }
    if (!std::isfinite(after) || after - before <= kEps)
        return std::nullopt;
    return std::pair{before, after};
}

void closeAllGapsOn(Project &p, const QString &trackId)
{
    for (int round = 0; round < 500; ++round) {
        QList<std::pair<double, double>> spans; // start, end of the clips here
        for (const Clip &c : std::as_const(p.clips))
            if (c.trackId == trackId)
                spans.append({c.start, c.end()});
        std::sort(spans.begin(), spans.end());
        double nextStart = -1, shift = 0;
        for (qsizetype i = 0; i + 1 < spans.size(); ++i)
            if (spans[i + 1].first - spans[i].second > kEps) {
                nextStart = spans[i + 1].first;
                shift = nextStart - spans[i].second;
                break;
            }
        if (nextStart < 0)
            return;
        const QList<Clip> before = p.clips;
        pullLeft(p, trackId, nextStart, shift);
        bool moved = false;
        for (qsizetype i = 0; i < before.size() && !moved; ++i)
            moved = before[i].start != p.clips[i].start;
        if (!moved)
            return;
    }
}

// Cuts [a, b] out of the given tracks and closes the hole (Project.rippleRemove).
bool rippleRemoveRange(Project &p, double a, double b, const QSet<QString> &wanted)
{
    QSet<QString> tracks;
    for (const QString &t : wanted)
        if (!isLocked(p, t))
            tracks.insert(t);
    const double gap = b - a;
    if (!(gap > 1e-9) || tracks.isEmpty())
        return false;
    for (double at : {a, b}) {
        QSet<QString> ids;
        for (const Clip &c : std::as_const(p.clips))
            if (tracks.contains(c.trackId) && c.start < at && c.end() > at)
                ids.insert(c.id);
        splitClips(p, ids, at);
    }
    const double eps = 0.5 / p.fps;
    p.clips.removeIf([&](const Clip &c) { return tracks.contains(c.trackId) && c.start >= a - eps && c.end() <= b + eps; });
    for (Clip &c : p.clips)
        if (tracks.contains(c.trackId) && c.start >= b - eps)
            c.start = std::max(0.0, c.start - gap);
    return true;
}

} // namespace

QString EditSession::freezeFrame(const QString &clipId, std::optional<double> at, double seconds)
{
    if ((at && !validTime(*at)) || !validTime(seconds))
        return {};
    QString made;
    edit(QStringLiteral("Freeze"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0)
            return false;
        const Clip c = p.clips[i];
        if (c.kind != kVideo || flag(c, "freeze") || isLocked(p, c.trackId))
            return false;
        const double t = snapFrame(p, at.value_or(c.start + c.duration / 2));
        if (!(t > c.start) || !(t < c.end()))
            return false;
        const double hold = std::max(1 / p.fps, seconds);
        double source = sourceTime(c, t);
        if (flag(c, "reversed"))
            if (const MediaAsset *a = c.assetId ? p.asset(*c.assetId) : nullptr)
                source = std::max(0.0, a->duration - source - 0.001);
        const QSet<QString> group = linked(p, {c.id});
        splitClips(p, group, t);
        QSet<QString> tracks;
        for (const Clip &m : std::as_const(p.clips))
            if (group.contains(m.id))
                tracks.insert(m.trackId);
        QSet<QString> shifting;
        for (const Clip &m : std::as_const(p.clips))
            if (tracks.contains(m.trackId) && m.start >= t - kEps)
                shifting.insert(m.id);
        shifting = unlocked(p, linked(p, shifting));
        for (Clip &m : p.clips)
            if (shifting.contains(m.id))
                m.start += hold;
        Clip f = makeClip(kVideo, c.trackId, t, hold);
        f.assetId = c.assetId;
        f.sourceStart = source;
        f.raw.insert("freeze", true);
        for (const char *key : {"grade", "transform"})
            if (c.raw.contains(QLatin1String(key)))
                f.raw.insert(QLatin1String(key), c.raw.value(QLatin1String(key)));
        made = f.id;
        p.clips.append(f);
        shifting.insert(f.id);
        resolveOverlaps(p, shifting);
        return true;
    });
    return made;
}

QStringList EditSession::reverseClip(const QString &clipId)
{
    QStringList group;
    bool backwards = true;
    edit(QStringLiteral("Reverse"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0)
            return false;
        const Clip c = p.clips[i];
        if (!playsSource(c) || c.raw.contains("reversedFrom") || isLocked(p, c.trackId))
            return false;
        backwards = !flag(c, "reversed");
        const QSet<QString> ids = unlocked(p, linked(p, {c.id}));
        for (Clip &m : p.clips) {
            if (!ids.contains(m.id) || !playsSource(m) || m.raw.contains("reversedFrom"))
                continue;
            const MediaAsset *a = m.assetId ? p.asset(*m.assetId) : nullptr;
            if (!a || !(a->duration > 0))
                continue;
            m.sourceStart = std::max(0.0, a->duration - (m.sourceStart + sourceLength(m)));
            if (m.raw.value("ramp").isObject())
                m.raw.insert("ramp", mirroredRamp(m.raw.value("ramp").toObject(), a->duration));
            if (backwards)
                m.raw.insert("reversed", true);
            else
                m.raw.remove("reversed");
            group.append(m.id);
        }
        return !group.isEmpty();
    });
    return group;
}

bool EditSession::detachAudio(const QString &clipId)
{
    return edit(QStringLiteral("Detach"), false, [&](Project &p) {
        const Clip *c = findClip(p, clipId);
        if (!c || !c->linkId)
            return false;
        const QSet<QString> group = linked(p, {clipId});
        for (Clip &m : p.clips)
            if (group.contains(m.id))
                m.linkId.reset();
        return true;
    });
}

bool EditSession::alignClips(const QStringList &clipIds, const QString &alignment, bool safeMargin, double atTime)
{
    static const QStringList known{"left", "center_h", "right", "top", "center_v", "bottom", "center_frame"};
    if (!known.contains(alignment) || !validTime(atTime))
        return false;
    return edit(QStringLiteral("Align"), false, [&](Project &p) {
        const double limit = safeMargin ? 0.40 : 0.50;
        const double insetX = safeMargin ? 0.10 : 0.05, insetY = safeMargin ? 0.10 : 0.08;
        const bool left = alignment == "left", right = alignment == "right", top = alignment == "top",
                   bottom = alignment == "bottom", centerH = alignment == "center_h",
                   centerV = alignment == "center_v", both = alignment == "center_frame";
        bool any = false;
        for (Clip &c : p.clips) {
            if (!clipIds.contains(c.id) || isLocked(p, c.trackId))
                continue;
            if (c.kind == QLatin1String("text")) {
                const QJsonObject text = c.raw.value("text").toObject();
                double tx = text.value("x").toDouble(0.5), ty = text.value("y").toDouble(0.5);
                if (left) tx = insetX;
                else if (centerH || both) tx = 0.5;
                else if (right) tx = 1 - insetX;
                if (top) ty = insetY;
                else if (centerV || both) ty = 0.5;
                else if (bottom) ty = 1 - insetY;
                if (left || centerH || right || both)
                    placeAxis(c, true, tx - 0.5, atTime);
                if (top || centerV || bottom || both)
                    placeAxis(c, false, ty - 0.5, atTime);
                any = true;
            } else if (isTransformable(c)) {
                const double scale = shownValue(c, QStringLiteral("scale"), atTime);
                const auto [hw, hh] = halfSize(p, c, scale);
                if (left || centerH || right || both)
                    placeAxis(c, true, left ? clampedAxis(c, -limit + hw) : right ? clampedAxis(c, limit - hw) : 0.0, atTime);
                if (top || centerV || bottom || both)
                    placeAxis(c, false, top ? clampedAxis(c, -limit + hh) : bottom ? clampedAxis(c, limit - hh) : 0.0, atTime);
                any = true;
            }
        }
        return any;
    });
}

bool EditSession::distributeClips(const QStringList &clipIds, bool horizontal, double atTime)
{
    if (!validTime(atTime))
        return false;
    return edit(QStringLiteral("Distribute"), false, [&](Project &p) {
        QList<std::pair<double, QString>> eligible;
        for (const Clip &c : std::as_const(p.clips)) {
            if (!clipIds.contains(c.id) || isLocked(p, c.trackId))
                continue;
            const bool title = c.kind == QLatin1String("text");
            if (!title && !isTransformable(c))
                continue;
            const double now = title ? c.raw.value("text").toObject().value(horizontal ? "x" : "y").toDouble(0.5) - 0.5
                                     : shownValue(c, horizontal ? QStringLiteral("x") : QStringLiteral("y"), atTime);
            eligible.append({now, c.id});
        }
        if (eligible.size() < 3)
            return false;
        std::stable_sort(eligible.begin(), eligible.end(),
                         [](const auto &a, const auto &b) { return a.first < b.first; });
        const double lo = eligible.first().first, span = eligible.last().first - lo;
        const double steps = double(eligible.size() - 1);
        for (qsizetype n = 0; n < eligible.size(); ++n) {
            const qsizetype i = indexOfClip(p, eligible[n].second);
            Clip &c = p.clips[i];
            double value = lo + span * (double(n) / steps);
            if (c.kind != QLatin1String("text"))
                value = clampedAxis(c, value);
            placeAxis(c, horizontal, value, atTime);
        }
        return true;
    });
}

bool EditSession::closeGaps(const QStringList &trackIds, std::optional<double> at)
{
    if (at && !validTime(*at))
        return false;
    return edit(QStringLiteral("Close Gaps"), false, [&](Project &p) {
        QStringList tracks = trackIds;
        if (tracks.isEmpty())
            for (const QList<Track> *list : {&p.videoTracks, &p.audioTracks})
                for (const Track &t : *list)
                    tracks << t.id;
        if (at) {
            if (tracks.size() != 1)
                return false;
            const auto gap = gapOn(p, tracks.first(), *at);
            if (!gap)
                return false;
            pullLeft(p, tracks.first(), gap->second, gap->second - gap->first);
            return true;
        }
        for (const QString &t : std::as_const(tracks))
            closeAllGapsOn(p, t);
        return true;
    });
}

double EditSession::rippleTrim(double time, bool head, const QStringList &selected)
{
    if (!validTime(time))
        return 0;
    double removed = 0;
    edit(QStringLiteral("Ripple Trim"), false, [&](Project &p) {
        QList<Clip> under;
        for (const Clip &c : std::as_const(p.clips))
            if (c.start < time && c.end() > time && !isLocked(p, c.trackId))
                under.append(c);
        QSet<QString> picked;
        for (const Clip &c : std::as_const(under))
            if (selected.contains(c.id))
                picked.insert(c.id);
        QSet<QString> onTracks;
        if (picked.isEmpty()) {
            for (const QList<Track> *list : {&p.videoTracks, &p.audioTracks})
                for (const Track &t : *list)
                    onTracks.insert(t.id);
        } else {
            for (const Clip &c : std::as_const(p.clips))
                if (linked(p, picked).contains(c.id))
                    onTracks.insert(c.trackId);
        }
        double lo = -1, hi = std::numeric_limits<double>::infinity();
        bool edge = false;
        for (const Clip &c : std::as_const(under))
            if (onTracks.contains(c.trackId)) {
                edge = true;
                lo = std::max(lo, c.start);
                hi = std::min(hi, c.end());
            }
        if (!edge)
            return false;
        const double a = head ? lo : time, b = head ? time : hi;
        if (b - a < 0.5 / p.fps)
            return false;
        if (!rippleRemoveRange(p, a, b, onTracks))
            return false;
        removed = b - a;
        return true;
    });
    return removed;
}

bool EditSession::copyProperties(const QString &fromId, const QStringList &toIds, bool gradeOnly)
{
    return edit(gradeOnly ? QStringLiteral("Paste Grade") : QStringLiteral("Paste Properties"), false,
                [&](Project &p) {
        const Clip *from = findClip(p, fromId);
        if (!from)
            return false;
        if (gradeOnly) {
            if (!isFootage(*from))
                return false;
            const Clip s = *from;
            bool any = false;
            for (Clip &c : p.clips) {
                if (!toIds.contains(c.id) || !isFootage(c) || isLocked(p, c.trackId))
                    continue;
                for (const char *key : {"grade", "hueSaturation", "levels"})
                    copyKeyOrRemove(s.raw, c.raw, key);
                any = true;
            }
            return any;
        }
        std::optional<Clip> picture, sound;
        for (const Clip &c : std::as_const(p.clips))
            if (linked(p, {fromId}).contains(c.id)) {
                if (c.kind != kAudio && !picture)
                    picture = c;
                else if (c.kind == kAudio && !sound)
                    sound = c;
            }
        const QSet<QString> targets = unlocked(p, linked(p, QSet<QString>(toIds.begin(), toIds.end())));
        bool any = false;
        for (Clip &c : p.clips) {
            if (!targets.contains(c.id))
                continue;
            if (c.kind == kAudio) {
                if (!sound)
                    continue;
                c.gainDB = sound->gainDB;
                c.fadeIn = std::min(sound->fadeIn, c.duration);
                c.fadeOut = std::min(sound->fadeOut, c.duration);
                for (const char *key : {"fadeInCurve", "fadeOutCurve", "voiceIsolation"})
                    copyKeyOrRemove(sound->raw, c.raw, key);
            } else if (picture) {
                const Clip &s = *picture;
                c.fadeIn = std::min(s.fadeIn, c.duration);
                c.fadeOut = std::min(s.fadeOut, c.duration);
                for (const char *key : {"fadeInCurve", "fadeOutCurve"})
                    copyKeyOrRemove(s.raw, c.raw, key);
                if (isTransformable(c) && isTransformable(s))
                    for (const char *key : {"transform", "mask"})
                        copyKeyOrRemove(s.raw, c.raw, key);
                if (isFootage(c) && isFootage(s))
                    for (const char *key : {"grade", "hueSaturation", "levels", "greenScreen"})
                        copyKeyOrRemove(s.raw, c.raw, key);
            } else {
                continue;
            }
            any = true;
        }
        return any;
    });
}

bool EditSession::setGains(const QHash<QString, double> &gains)
{
    return edit(QStringLiteral("Even Out Levels"), false, [&](Project &p) {
        bool any = false;
        for (Clip &c : p.clips) {
            const auto it = gains.constFind(c.id);
            if (it == gains.constEnd() || c.kind != kAudio || isLocked(p, c.trackId) || !std::isfinite(*it))
                continue;
            c.gainDB = std::clamp(*it, -24.0, 12.0);
            any = true;
        }
        return any;
    });
}

// --- Tracking ---------------------------------------------------------------------------------------

namespace {

struct TrackSampleView {
    double t = 0, dx = 0, dy = 0, rot = 0, scl = 1;
};

std::vector<TrackSampleView> trackSamples(const QJsonObject &track)
{
    std::vector<TrackSampleView> out;
    for (const QJsonValue &v : track.value("samples").toArray()) {
        const QJsonObject o = v.toObject();
        out.push_back({o.value("t").toDouble(), o.value("dx").toDouble(), o.value("dy").toDouble(),
                       o.value("rot").toDouble(), o.value("scl").toDouble(1)});
    }
    return out;
}

// Moving average of `radius` samples each side (TrackData.smoothed).
std::vector<TrackSampleView> smoothedSamples(const std::vector<TrackSampleView> &s, int radius)
{
    if (radius <= 0 || s.size() <= 2)
        return s;
    std::vector<TrackSampleView> out = s;
    const int n = int(s.size());
    for (int i = 0; i < n; ++i) {
        const int r = std::min({radius, i, n - 1 - i});
        TrackSampleView m;
        m.t = s[size_t(i)].t;
        m.scl = 0;
        for (int j = i - r; j <= i + r; ++j) {
            m.dx += s[size_t(j)].dx;
            m.dy += s[size_t(j)].dy;
            m.rot += s[size_t(j)].rot;
            m.scl += s[size_t(j)].scl;
        }
        const double c = 2 * r + 1;
        m.dx /= c, m.dy /= c, m.rot /= c, m.scl /= c;
        out[size_t(i)] = m;
    }
    return out;
}

TrackSampleView sampleAtTime(const std::vector<TrackSampleView> &s, double u)
{
    if (u <= s.front().t)
        return s.front();
    if (u >= s.back().t)
        return s.back();
    size_t lo = 0, hi = s.size() - 1;
    while (hi - lo > 1) {
        const size_t m = (lo + hi) / 2;
        (s[m].t <= u ? lo : hi) = m;
    }
    const double f = (u - s[lo].t) / std::max(s[hi].t - s[lo].t, 1e-9);
    return {u, s[lo].dx + (s[hi].dx - s[lo].dx) * f, s[lo].dy + (s[hi].dy - s[lo].dy) * f,
            s[lo].rot + (s[hi].rot - s[lo].rot) * f, s[lo].scl + (s[hi].scl - s[lo].scl) * f};
}

} // namespace

bool EditSession::setTrackTarget(const QString &clipId, double x, double y, double size, double anchor)
{
    if (!std::isfinite(x) || !std::isfinite(y) || !std::isfinite(size) || !std::isfinite(anchor))
        return false;
    return edit(QStringLiteral("Track Target"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId) || p.clips[i].kind != QLatin1String("video"))
            return false;
        QJsonObject track = p.clips[i].raw.value("track").toObject();
        track.insert("x", std::clamp(x, 0.0, 1.0));
        track.insert("y", std::clamp(y, 0.0, 1.0));
        track.insert("size", std::clamp(size, 0.03, 0.5));
        track.insert("anchor", std::clamp(anchor, 0.0, p.clips[i].duration));
        track.insert("samples", QJsonArray());
        track.insert("planar", false);
        track.remove("lostAt");
        track.remove("cuts");
        p.clips[i].raw.insert("track", track);
        return true;
    });
}

QJsonObject EditSession::trackData(const QString &clipId) const
{
    const Clip *c = findClip(project(), clipId);
    return c ? c->raw.value("track").toObject() : QJsonObject();
}

bool EditSession::setTrackData(const QString &clipId, const QJsonObject &track)
{
    return edit(QStringLiteral("Track"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId) || p.clips[i].kind != QLatin1String("video"))
            return false;
        QJsonObject merged = p.clips[i].raw.value("track").toObject();
        for (auto it = track.begin(); it != track.end(); ++it)
            merged.insert(it.key(), it.value());
        if (!merged.contains("x")) merged.insert("x", 0.5);
        if (!merged.contains("y")) merged.insert("y", 0.5);
        if (!merged.contains("size")) merged.insert("size", 0.12);
        if (!merged.contains("anchor")) merged.insert("anchor", 0.0);
        p.clips[i].raw.insert("track", merged);
        return true;
    });
}

bool EditSession::removeTrackData(const QString &clipId)
{
    return edit(QStringLiteral("Remove Track"), false, [&](Project &p) {
        const qsizetype i = indexOfClip(p, clipId);
        if (i < 0 || isLocked(p, p.clips[i].trackId) || !p.clips[i].raw.contains("track"))
            return false;
        p.clips[i].raw.remove("track");
        return true;
    });
}

int EditSession::applyTrack(const QString &sourceId, const QStringList &targets, bool stabilize)
{
    const Clip *srcPtr = findClip(project(), sourceId);
    if (!srcPtr)
        return 0;
    const QJsonObject track = srcPtr->raw.value("track").toObject();
    const std::vector<TrackSampleView> raw = trackSamples(track);
    if (raw.size() < 2)
        return 0;
    const bool planar = track.value("planar").toBool();
    const std::vector<TrackSampleView> smooth = smoothedSamples(raw, 1);
    const double sourceStart = srcPtr->start;
    const double sign = stabilize ? -1 : 1;
    QStringList ids;
    if (stabilize)
        ids << sourceId;
    else
        for (const QString &t : targets)
            if (t != sourceId && !ids.contains(t))
                ids << t;
    int done = 0;
    const bool changed = edit(stabilize ? QStringLiteral("Stabilize") : QStringLiteral("Attach Track"), false, [&](Project &p) {
        for (const QString &id : ids) {
            const qsizetype i = indexOfClip(p, id);
            if (i < 0 || isLocked(p, p.clips[i].trackId) || p.clips[i].kind == kAudio
                || p.clips[i].kind == QLatin1String("camera") || p.clips[i].kind == QLatin1String("light"))
                continue;
            Clip &c = p.clips[i];
            const double lo = std::max(0.0, sourceStart + raw.front().t - c.start);
            const double hi = std::min(c.duration, sourceStart + raw.back().t - c.start);
            if (!(hi > lo))
                continue;
            std::vector<double> times;
            for (double t = lo; t < hi - 1e-6; t += 0.1)
                times.push_back(t);
            times.push_back(hi);
            const bool isText = c.kind == QLatin1String("text");
            const double baseX = isText ? 0 : staticValue(c, ClipProperty::X);
            const double baseY = isText ? 0 : staticValue(c, ClipProperty::Y);
            const double baseScale = staticValue(c, ClipProperty::Scale);
            QJsonArray kx, ky, kr, ks;
            for (double l : times) {
                const TrackSampleView s = sampleAtTime(smooth, c.start + l - sourceStart);
                const auto key = [&](double v) { return keyframe(l, v, QStringLiteral("linear")); };
                kx.append(key(baseX + sign * s.dx));
                ky.append(key(baseY + sign * s.dy));
                if (planar) {
                    kr.append(key(sign * s.rot));
                    ks.append(key(baseScale * (stabilize ? 1 / std::max(s.scl, 0.01) : s.scl)));
                }
            }
            setAnimKeys(c, "x", kx);
            setAnimKeys(c, "y", ky);
            if (planar) {
                setAnimKeys(c, "rotation", kr);
                setAnimKeys(c, "scale", ks);
            }
            ++done;
        }
        return done > 0;
    });
    return changed ? done : 0;
}

} // namespace moga
