#include "timeline.h"

#include "keyframes.h"

#include <algorithm>
#include <cmath>
#include <limits>
#include <numbers>

namespace moga::timeline {
namespace {

constexpr double kPi = std::numbers::pi;

double number(const QJsonObject &o, const char *key, double fallback = 0)
{
    return o.value(QLatin1String(key)).toDouble(fallback);
}

struct Ramp {
    double inFrom, inTo, outFrom, outTo, startSpeed, endSpeed;
    double mid;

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
        if (b <= a)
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

    double span(double s0, double s1) const
    {
        if (s1 < s0)
            return -span(s1, s0);
        double total = 0, a = s0;
        for (double m : {inFrom, inTo, outFrom, outTo, s1}) {
            if (m <= a)
                continue;
            const double b = std::min(m, s1);
            total += piece(a, b);
            a = b;
            if (a >= s1)
                break;
        }
        return total;
    }

    double source(double s0, double dt) const
    {
        if (std::abs(dt) < 1e-12)
            return s0;
        const bool forward = dt > 0;
        double left = std::abs(dt), a = s0;
        double stops[4] = {inFrom, inTo, outFrom, outTo};
        std::sort(std::begin(stops), std::end(stops));
        if (!forward)
            std::reverse(std::begin(stops), std::end(stops));
        for (double m : stops) {
            if (forward ? m <= s0 : m >= s0)
                continue;
            const double t = std::abs(span(a, m));
            if (t >= left) {
                double lo = 0, hi = 1;
                for (int i = 0; i < 32; ++i) {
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

std::optional<Ramp> rampOf(const Clip &clip)
{
    const QJsonObject o = clip.raw.value(QLatin1String("ramp")).toObject();
    if (o.isEmpty() || !playsSource(clip))
        return std::nullopt;
    const Ramp r{number(o, "inFrom"), number(o, "inTo"), number(o, "outFrom"), number(o, "outTo"),
                 number(o, "startSpeed", 1), number(o, "endSpeed", 1), clip.speed};
    if (!(r.startSpeed > 0) || !(r.endSpeed > 0) || !(r.mid > 0))
        return std::nullopt;
    return r;
}

double curve(const QString &name, double x)
{
    x = std::clamp(x, 0.0, 1.0);
    if (name == QLatin1String("easeIn"))
        return x * x * x;
    if (name == QLatin1String("easeOut"))
        return 1 - std::pow(1 - x, 3);
    if (name == QLatin1String("smooth"))
        return x * x * (3 - 2 * x);
    return x;
}

// Progress 0...1 of a zoom or axis move (ZoomMove.amount).
double moveAmount(const QJsonObject &move, double u)
{
    const bool smooth = move.value(QLatin1String("smooth")).toBool(true);
    const auto ramp = [&](double a, double b) {
        if (b - a <= 1e-6)
            return u >= a ? 1.0 : 0.0;
        const double k = std::clamp((u - a) / (b - a), 0.0, 1.0);
        return smooth ? k * k * (3 - 2 * k) : k;
    };
    const QString mode = move.value(QLatin1String("mode")).toString();
    const double p1 = number(move, "p1"), p2 = number(move, "p2"), p3 = number(move, "p3"), p4 = number(move, "p4");
    if (mode == QLatin1String("out"))
        return 1 - ramp(p3, p4);
    if (mode == QLatin1String("inOut"))
        return u < p3 ? ramp(p1, p2) : 1 - ramp(p3, p4);
    return ramp(p1, p2);
}

bool isDip(const QString &kind) { return kind == QLatin1String("dipToBlack") || kind == QLatin1String("dipToWhite"); }

struct Span {
    double start, end;
    bool fromHead;
};

double sourceLength(const Clip &c)
{
    return rampOf(c) ? sourceTime(c, c.end()) - c.sourceStart : c.duration * c.speed;
}

double headRoom(const Clip &c)
{
    return playsSource(c) ? timelineSpan(c, 0, c.sourceStart) : std::numeric_limits<double>::infinity();
}

double tailRoom(const Project &project, const Clip &c)
{
    const MediaAsset *asset = c.assetId ? project.asset(*c.assetId) : nullptr;
    if (!playsSource(c) || !asset)
        return std::numeric_limits<double>::infinity();
    return std::max(0.0, timelineSpan(c, c.sourceStart + sourceLength(c), asset->duration));
}

std::optional<Span> transitionSpan(const Project &project, double fps, const Clip &a, const Clip &b)
{
    if (!b.transitionIn || b.kind == QLatin1String("audio") || a.kind == QLatin1String("audio"))
        return std::nullopt;
    const double cut = b.start, frame = 1 / fps;
    if (isDip(b.transitionIn->kind)) {
        const double d = std::min({b.transitionIn->duration, 2 * a.duration, 2 * b.duration});
        if (d < frame)
            return std::nullopt;
        return Span{cut - d / 2, cut + d / 2, false};
    }
    const double want = std::min({b.transitionIn->duration, a.duration, b.duration});
    const double head = headRoom(b), tail = tailRoom(project, a);
    if (head >= want)
        return Span{cut - want, cut, true};
    if (tail >= want)
        return Span{cut, cut + want, false};
    const double d = std::max(head, tail);
    if (d < frame)
        return std::nullopt;
    return head >= tail ? Span{cut - d, cut, true} : Span{cut, cut + d, false};
}

} // namespace

double dbToLinear(double db) { return db <= -59.5 ? 0 : std::pow(10, db / 20); }

bool isFreeze(const Clip &clip) { return clip.raw.value(QLatin1String("freeze")).toBool(); }

bool isReversed(const Clip &clip) { return clip.raw.value(QLatin1String("reversed")).toBool(); }

bool playsSource(const Clip &clip)
{
    return (clip.kind == QLatin1String("video") || clip.kind == QLatin1String("audio")) && !isFreeze(clip);
}

double sourceTime(const Clip &clip, double t)
{
    if (isFreeze(clip))
        return clip.sourceStart;
    if (const auto ramp = rampOf(clip))
        return ramp->source(clip.sourceStart, t - clip.start);
    return clip.sourceStart + (t - clip.start) * clip.speed;
}

double timelineSpan(const Clip &clip, double s0, double s1)
{
    if (const auto ramp = rampOf(clip))
        return ramp->span(s0, s1);
    return clip.speed > 0 ? (s1 - s0) / clip.speed : 0;
}

double fadeGain(const Clip &clip, double t)
{
    double g = 1;
    if (clip.fadeIn > 0)
        g = std::min(g, curve(clip.raw.value(QLatin1String("fadeInCurve")).toString(), (t - clip.start) / clip.fadeIn));
    if (clip.fadeOut > 0)
        g = std::min(g, curve(clip.raw.value(QLatin1String("fadeOutCurve")).toString(), (clip.end() - t) / clip.fadeOut));
    return std::clamp(g, 0.0, 1.0);
}

std::optional<double> animValue(const Clip &clip, const QString &track, double u)
{
    return keysValue(clip.raw.value(QLatin1String("anim")).toObject()
                         .value(QLatin1String("tracks")).toObject()
                         .value(track).toObject()
                         .value(QLatin1String("keys")).toArray(),
                     u);
}

Framing framing(const Clip &clip, double u)
{
    const QJsonObject t = clip.raw.value(QLatin1String("transform")).toObject();
    const double scale = number(t, "scale", 1), x = number(t, "x"), y = number(t, "y");
    Framing f;
    f.anchorX = number(t, "anchorX");
    f.anchorY = number(t, "anchorY");

    // Zoomed past the frame, the offset never shows past the picture's edges.
    const bool fills = scale > 1.001;
    const double reach = (scale - 1) / 2;
    const double ox = fills ? std::clamp(x, -reach, reach) : x;
    const double oy = fills ? std::clamp(y, -reach, reach) : y;

    const QJsonObject zoom = t.value(QLatin1String("zoom")).toObject();
    const QJsonObject xMove = t.value(QLatin1String("xMove")).toObject();
    const QJsonObject yMove = t.value(QLatin1String("yMove")).toObject();
    if (zoom.isEmpty() && xMove.isEmpty() && yMove.isEmpty()) {
        f.scale = scale;
        f.x = ox;
        f.y = oy;
    } else {
        const double kz = zoom.isEmpty() ? 1 : moveAmount(zoom, u);
        const double from = number(zoom, "from", 1);
        f.scale = zoom.isEmpty() ? scale : from + (scale - from) * kz;
        double factor = 1;
        if (!zoom.isEmpty())
            factor = from > 1.001 && scale > 1.001 ? (f.scale - 1) / (scale - 1) : kz;
        const auto axis = [u, factor](const QJsonObject &move, double target) {
            if (move.isEmpty())
                return target * factor;
            const double start = number(move, "from");
            return start + (target - start) * moveAmount(move, u);
        };
        f.x = axis(xMove, ox);
        f.y = axis(yMove, oy);
        if (f.scale > 1.001) {
            const double m = (f.scale - 1) / 2;
            f.x = std::clamp(f.x, -m, m);
            f.y = std::clamp(f.y, -m, m);
        }
    }
    if (const auto v = animValue(clip, QStringLiteral("scale"), u))
        f.scale = *v;
    if (const auto v = animValue(clip, QStringLiteral("x"), u))
        f.x = *v;
    if (const auto v = animValue(clip, QStringLiteral("y"), u))
        f.y = *v;
    f.rotation = animValue(clip, QStringLiteral("rotation"), u).value_or(0);
    return f;
}

double Edge::progress(double t) const { return std::clamp((t - start) / std::max(1e-6, end - start), 0.0, 1.0); }

QList<const Clip *> trackClips(const Composition &comp, const QString &trackId)
{
    QList<const Clip *> out;
    for (const Clip &c : comp.clips)
        if (c.trackId == trackId)
            out.append(&c);
    std::stable_sort(out.begin(), out.end(), [](const Clip *a, const Clip *b) { return a->start < b->start; });
    return out;
}

Plan transitionPlan(const Project &project, double fps, const QList<const Clip *> &clips, qsizetype index)
{
    Plan plan;
    const Clip &c = *clips.at(index);
    if (c.kind == QLatin1String("audio") || fps <= 0)
        return plan;
    const double tolerance = 0.5 / fps;
    if (index > 0 && std::abs(clips.at(index - 1)->end() - c.start) <= tolerance) {
        if (const auto span = transitionSpan(project, fps, *clips.at(index - 1), c)) {
            const QString kind = c.transitionIn->kind;
            if (isDip(kind)) {
                plan.reveal = Edge{c.start, span->end, kind};
            } else {
                plan.reveal = Edge{span->start, span->end, kind};
                if (span->fromHead)
                    plan.leadIn = c.start - span->start;
            }
        }
    }
    if (index + 1 < clips.size() && std::abs(clips.at(index + 1)->start - c.end()) <= tolerance) {
        const Clip &next = *clips.at(index + 1);
        if (const auto span = transitionSpan(project, fps, c, next)) {
            const QString kind = next.transitionIn->kind;
            if (isDip(kind))
                plan.conceal = Edge{span->start, c.end(), kind};
            else if (!span->fromHead)
                plan.tailOut = span->end - c.end();
        }
    }
    return plan;
}

double Crossfade::gain(double t) const
{
    double g = 1;
    if (fadeIn && fadeIn->end - fadeIn->start > 1e-6) {
        const double k = std::clamp((t - fadeIn->start) / (fadeIn->end - fadeIn->start), 0.0, 1.0);
        g = std::min(g, fadeIn->power ? std::sin(k * kPi / 2) : k);
    }
    if (fadeOut && fadeOut->end - fadeOut->start > 1e-6) {
        const double k = std::clamp((fadeOut->end - t) / (fadeOut->end - fadeOut->start), 0.0, 1.0);
        g = std::min(g, fadeOut->power ? std::sin(k * kPi / 2) : k);
    }
    return g;
}

Crossfade audioCrossfade(const Project &project, const Composition &comp, const Clip &c)
{
    Crossfade x;
    if (c.kind != QLatin1String("audio") || !c.linkId || rampOf(c) || isReversed(c) || !playsSource(c) || comp.fps <= 0)
        return x;
    const double tolerance = 0.5 / comp.fps;

    const Clip *v = nullptr;
    for (const Clip &o : comp.clips)
        if (o.kind == QLatin1String("video") && o.linkId == c.linkId) {
            v = &o;
            break;
        }
    if (!v)
        return x;

    const auto soundOf = [&](const Clip &picture) -> const Clip * {
        for (const Clip &o : comp.clips)
            if (o.kind == QLatin1String("audio") && o.linkId && o.linkId == picture.linkId && o.trackId == c.trackId)
                return &o;
        return nullptr;
    };
    const Clip *previous = nullptr, *next = nullptr;
    for (const Clip &o : comp.clips) {
        if (o.id == v->id || o.trackId != v->trackId || o.kind == QLatin1String("audio"))
            continue;
        if (!previous && std::abs(o.end() - v->start) <= tolerance)
            previous = &o;
        if (!next && std::abs(o.start - v->end()) <= tolerance)
            next = &o;
    }

    if (previous && std::abs(v->start - c.start) <= tolerance) {
        const Clip *other = soundOf(*previous);
        const auto span = transitionSpan(project, comp.fps, *previous, *v);
        if (other && span && std::abs(other->end() - c.start) <= tolerance && !rampOf(*other)) {
            if (isDip(v->transitionIn->kind)) {
                x.fadeIn = {c.start, std::min(span->end, c.end()), false};
            } else {
                x.leadIn = std::max(0.0, span->fromHead ? std::min(v->start - span->start, headRoom(c)) : 0);
                x.fadeIn = {c.start - x.leadIn, std::min(span->end, c.end()), true};
            }
        }
    }
    if (next && std::abs(v->end() - c.end()) <= tolerance) {
        const Clip *other = soundOf(*next);
        const auto span = transitionSpan(project, comp.fps, *v, *next);
        if (other && span && std::abs(other->start - c.end()) <= tolerance && !rampOf(*other)) {
            if (isDip(next->transitionIn->kind)) {
                x.fadeOut = {std::max(span->start, c.start), c.end(), false};
            } else {
                x.tailOut = std::max(0.0, span->fromHead ? 0 : std::min(span->end - v->end(), tailRoom(project, c)));
                x.fadeOut = {std::max(span->start, c.start), c.end() + x.tailOut, true};
            }
        }
    }
    return x;
}

} // namespace moga::timeline
