#include "motiontools.h"

#include <QHash>
#include <QJsonArray>

#include <algorithm>
#include <cmath>
#include <random>

namespace moga::motion {
namespace {

constexpr double kSameTime = 1.0 / 120;
constexpr qsizetype kKeyLimit = 600; // the most keys one repeat may write into a property

struct Key {
    QJsonObject o;
    double t() const { return o.value("t").toDouble(); }
    double v() const { return o.value("v").toDouble(); }
};

// Sorted by time, one key per instant (the later one wins).
QJsonArray normalized(QList<Key> keys)
{
    std::stable_sort(keys.begin(), keys.end(), [](const Key &a, const Key &b) { return a.t() < b.t(); });
    QList<Key> out;
    for (const Key &k : std::as_const(keys)) {
        if (!out.isEmpty() && std::abs(out.last().t() - k.t()) < kSameTime)
            out.last() = k;
        else
            out << k;
    }
    QJsonArray array;
    for (const Key &k : std::as_const(out))
        array << k.o;
    return array;
}

// The new keys of one property, or empty when the action does not apply to it.
QList<Key> applyTo(const QList<Key> &source, const Clip &clip, const QString &action, std::optional<double> in,
                   std::optional<double> out, std::optional<double> at, double fps)
{
    static const QHash<QString, QString> curves{
        {"linear", "linear"},    {"hold", "hold"},  {"ease", "easeInOut"},  {"ease_in", "easeIn"},
        {"ease_out", "easeOut"}, {"back", "back"},  {"elastic", "elastic"}, {"bounce", "bounce"},
        {"bezier", "bezier"}};
    QList<Key> ks = source;
    if (curves.contains(action)) {
        for (Key &k : ks) {
            k.o.insert("ease", curves.value(action));
            if (action == "bezier") {
                if (out)
                    k.o.insert("outInf", std::clamp(*out, 1.0, 100.0));
                if (in)
                    k.o.insert("inInf", std::clamp(*in, 1.0, 100.0));
            }
        }
    } else if (action == "snap") {
        const double f = std::max(fps, 1.0);
        for (Key &k : ks)
            k.o.insert("t", std::round(k.t() * f) / f);
    } else if (action == "clone" || action == "clone_reverse") {
        const Key first = ks.first(), last = ks.last();
        if (last.t() <= first.t())
            return {};
        const double origin = at.value_or(clip.start) - clip.start;
        QList<Key> added;
        for (const Key &k : std::as_const(ks)) {
            Key n = k;
            const double t = origin + (action == "clone_reverse" ? last.t() - k.t() : k.t() - first.t());
            if (t < 0 || t > clip.duration + 1e-9)
                continue;
            n.o.insert("t", t);
            added << n;
        }
        ks.removeIf([&](const Key &k) {
            return std::any_of(added.cbegin(), added.cend(),
                               [&](const Key &a) { return std::abs(a.t() - k.t()) < kSameTime; });
        });
        ks += added;
    } else if (action == "cycle" || action == "pingpong" || action == "offset") {
        const Key first = ks.first(), last = ks.last();
        const double period = last.t() - first.t(), delta = last.v() - first.v();
        if (period <= 1e-6)
            return {};
        QList<Key> repeated = ks;
        for (int n = 1; last.t() + (n - 1) * period < clip.duration && repeated.size() < kKeyLimit; ++n) {
            const double origin = last.t() + (n - 1) * period;
            for (const Key &k : std::as_const(ks)) {
                Key c = k;
                const bool mirrored = action == "pingpong" && n % 2 == 1;
                c.o.insert("t", origin + (mirrored ? last.t() - k.t() : k.t() - first.t()));
                if (action == "offset")
                    c.o.insert("v", c.v() + n * delta);
                repeated << c;
            }
        }
        repeated.removeIf([&](const Key &k) { return k.t() > clip.duration + 1e-9; });
        return repeated;
    } else if (action == "continue") {
        if (ks.size() < 2)
            return {};
        const Key a = ks.at(ks.size() - 2), b = ks.last();
        if (b.t() <= a.t() || clip.duration <= b.t() + 1e-6)
            return {};
        const double slope = (b.v() - a.v()) / (b.t() - a.t());
        ks.last().o.insert("ease", "linear");
        Key end = ks.last();
        end.o.insert("t", clip.duration);
        end.o.insert("v", b.v() + slope * (clip.duration - b.t()));
        ks << end;
    }
    return ks;
}

} // namespace

QStringList sequenceActions() { return {"down", "up", "random", "chain"}; }

QStringList keyActions()
{
    return {"linear", "hold",  "ease",          "ease_in", "ease_out", "back",     "elastic", "bounce",
            "snap",   "clone", "clone_reverse", "bezier",  "cycle",    "pingpong", "offset",  "continue"};
}

bool sequence(Project &project, const QStringList &clipIds, const QString &action, int offsetFrames, int step)
{
    // Top layer first (a higher video track is above), then by start; sound goes after the picture.
    const auto rank = [&](const Clip &c) {
        for (qsizetype i = 0; i < project.videoTracks.size(); ++i)
            if (project.videoTracks.at(i).id == c.trackId)
                return int(i);
        for (qsizetype i = 0; i < project.audioTracks.size(); ++i)
            if (project.audioTracks.at(i).id == c.trackId)
                return int(-1 - i);
        return -1000;
    };
    QList<Clip> order;
    for (const Clip &c : std::as_const(project.clips))
        if (clipIds.contains(c.id))
            order << c;
    if (order.size() < 2)
        return true;
    std::stable_sort(order.begin(), order.end(), [&](const Clip &a, const Clip &b) {
        return rank(a) != rank(b) ? rank(a) > rank(b) : a.start < b.start;
    });
    if (action == "up") {
        std::reverse(order.begin(), order.end());
    } else if (action == "random") {
        std::mt19937 seeded(7);
        std::shuffle(order.begin(), order.end(), seeded);
    }
    double base = order.first().start;
    for (const Clip &c : std::as_const(order))
        base = std::min(base, c.start);
    const double gap = offsetFrames / std::max(project.fps, 1.0);
    QHash<QString, double> starts;
    double cursor = base;
    for (qsizetype i = 0; i < order.size(); ++i) {
        if (action == "chain") {
            starts.insert(order.at(i).id, cursor);
            cursor += order.at(i).duration + gap;
        } else {
            starts.insert(order.at(i).id, base + double(i / std::max(step, 1)) * gap);
        }
    }
    QList<Clip> moved = project.clips;
    for (Clip &c : moved)
        if (starts.contains(c.id))
            c.start = std::max(0.0, starts.value(c.id));
    for (const Clip &c : std::as_const(moved)) {
        if (!starts.contains(c.id))
            continue;
        for (const Clip &o : std::as_const(moved))
            if (o.id != c.id && o.trackId == c.trackId && o.start < c.end() - 1e-6 && c.start < o.end() - 1e-6)
                return false;
    }
    project.clips = moved;
    return true;
}

int keys(Project &project, const QStringList &clipIds, const QString &action, std::optional<double> influenceIn,
         std::optional<double> influenceOut, std::optional<double> at)
{
    int touched = 0;
    for (Clip &clip : project.clips) {
        if (!clipIds.contains(clip.id))
            continue;
        QJsonObject anim = clip.raw.value("anim").toObject();
        QJsonObject tracks = anim.value("tracks").toObject();
        bool changed = false;
        const QStringList names = tracks.keys();
        for (const QString &name : names) {
            QJsonObject track = tracks.value(name).toObject();
            QList<Key> source;
            const QJsonArray stored = track.value("keys").toArray();
            for (const QJsonValue &k : stored)
                source << Key{k.toObject()};
            if (source.isEmpty())
                continue;
            const QList<Key> result = applyTo(source, clip, action, influenceIn, influenceOut, at, project.fps);
            if (result.isEmpty())
                continue;
            track.insert("keys", normalized(result));
            tracks.insert(name, track);
            changed = true;
            ++touched;
        }
        if (changed) {
            anim.insert("tracks", tracks);
            clip.raw.insert("anim", anim);
        }
    }
    return touched;
}

} // namespace moga::motion
