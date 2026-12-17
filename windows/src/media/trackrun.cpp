// Portions derived from Deathcore Studio (AGPL-3.0).
#include "trackrun.h"

#include "timeline.h"
#include "tracking/planar_tracker.h"
#include "tracking/point_tracker.h"
#include "videosource.h"

#include <QImage>
#include <QJsonArray>

#include <algorithm>
#include <cmath>

namespace moga::tracking {

namespace {

constexpr QSize kBox(480, 270);
constexpr int kMaxFrames = 900;

double round6(double v) { return std::round(v * 1e6) / 1e6; }

GrayImage toGray(const QImage &image)
{
    const QImage g = image.convertToFormat(QImage::Format_Grayscale8);
    GrayImage out(g.width(), g.height());
    for (int y = 0; y < g.height(); ++y) {
        const uchar *line = g.constScanLine(y);
        for (int x = 0; x < g.width(); ++x)
            out.pixel(x, y) = float(line[x]);
    }
    return out;
}

double variance(const GrayImage &image, int x0, int y0, int side)
{
    double sum = 0, sq = 0;
    const int n = side * side;
    for (int y = y0; y < y0 + side; ++y)
        for (int x = x0; x < x0 + side; ++x) {
            const double v = image.at(x, y);
            sum += v, sq += v * v;
        }
    const double mean = sum / n;
    return sq / n - mean * mean;
}

} // namespace

QJsonObject Measurement::toJson(const Region &region, double anchor, bool planar) const
{
    QJsonArray array;
    for (const Sample &s : samples)
        array.append(QJsonObject{{"t", round6(s.t)}, {"dx", round6(s.dx)}, {"dy", round6(s.dy)},
                                 {"rot", round6(s.rot)}, {"scl", round6(s.scl)}});
    QJsonObject o{{"x", region.x}, {"y", region.y}, {"size", region.size}, {"anchor", anchor},
                  {"samples", array}, {"planar", planar}};
    if (lostAt)
        o.insert("lostAt", round6(*lostAt));
    return o;
}

Measurement measurePoint(const std::vector<double> &times, int anchor, const Region &region, const FrameSource &frames)
{
    Measurement m;
    const int n = int(times.size());
    if (n < 2 || anchor < 0 || anchor >= n)
        return m;
    const GrayImage first = frames(anchor);
    if (first.empty())
        return m;
    const int w = first.width, h = first.height;
    const int side = std::clamp(int(std::lround(region.size * h)), 8, std::min(w, h));
    const int x0 = std::clamp(int(std::lround(region.x * w - side / 2.0)), 0, w - side);
    const int y0 = std::clamp(int(std::lround(region.y * h - side / 2.0)), 0, h - side);

    m.samples.push_back({times[size_t(anchor)], 0, 0, 0, 1});
    for (int dir : {1, -1}) {
        PointTracker tracker;
        tracker.setTemplate(first, x0, y0, side, side);
        GrayImage previous = first;
        for (int i = anchor + dir; i >= 0 && i < n; i += dir) {
            const GrayImage current = frames(i);
            const TrackResult r = tracker.follow(previous, current);
            if (!r.tracked) {
                const double lost = times[size_t(i)];
                if (!m.lostAt)
                    m.lostAt = lost;
                break;
            }
            m.samples.push_back({times[size_t(i)], (tracker.positionX() - x0) / w, (tracker.positionY() - y0) / h, 0, 1});
            previous = current;
        }
    }
    std::sort(m.samples.begin(), m.samples.end(), [](const auto &a, const auto &b) { return a.t < b.t; });
    return m;
}

Measurement measurePlanar(const std::vector<double> &times, const FrameSource &frames)
{
    Measurement m;
    const int n = int(times.size());
    if (n < 2)
        return m;
    GrayImage previous = frames(0);
    if (previous.empty())
        return m;
    const int w = previous.width, h = previous.height;
    const int side = std::clamp(int(std::lround(h * 0.12)), 12, std::min(w, h) / 2);

    // A grid of boxes inside the picture; the ones with texture are followed.
    struct Feature {
        PointTracker tracker;
        double startX = 0, startY = 0; // box centre at frame 0
        bool alive = true;
    };
    struct Candidate {
        double score;
        int x, y;
    };
    std::vector<Candidate> candidates;
    for (int gy = 0; gy < 5; ++gy)
        for (int gx = 0; gx < 7; ++gx) {
            const int x = std::clamp(int(w * (0.12 + 0.76 * gx / 6.0)) - side / 2, 0, w - side);
            const int y = std::clamp(int(h * (0.12 + 0.76 * gy / 4.0)) - side / 2, 0, h - side);
            candidates.push_back({variance(previous, x, y, side), x, y});
        }
    std::sort(candidates.begin(), candidates.end(), [](const auto &a, const auto &b) { return a.score > b.score; });
    std::vector<Feature> features;
    for (const Candidate &c : candidates) {
        if (features.size() >= 20 || c.score < 25)
            break;
        Feature f;
        f.tracker.setTemplate(previous, c.x, c.y, side, side);
        f.startX = c.x + side / 2.0;
        f.startY = c.y + side / 2.0;
        features.push_back(std::move(f));
    }
    m.samples.push_back({times[0], 0, 0, 0, 1});
    if (features.size() < 4) {
        m.lostAt = times[1];
        return m;
    }
    const double cx = w / 2.0, cy = h / 2.0;
    for (int i = 1; i < n; ++i) {
        const GrayImage current = frames(i);
        std::vector<PointPair> pairs;
        for (Feature &f : features) {
            if (!f.alive)
                continue;
            if (!f.tracker.follow(previous, current).tracked) {
                f.alive = false;
                continue;
            }
            pairs.push_back({f.startX, f.startY, f.tracker.positionX() + side / 2.0, f.tracker.positionY() + side / 2.0});
        }
        PlanarSettings settings;
        settings.minPoints = 4;
        const PlanarResult r = PlanarTracker().estimate(pairs, settings);
        if (!r.tracked) {
            m.lostAt = times[size_t(i)];
            break;
        }
        double px = 0, py = 0, ax = 0, ay = 0;
        if (!r.transform.apply(cx, cy, px, py) || !r.transform.apply(cx + 1, cy, ax, ay))
            break;
        const double vx = ax - px, vy = ay - py;
        m.samples.push_back({times[size_t(i)], (px - cx) / w, (py - cy) / h,
                             std::atan2(vy, vx) * 180.0 / 3.14159265358979, std::hypot(vx, vy)});
        previous = current;
    }
    return m;
}

namespace {

struct Plan {
    const Clip *clip = nullptr;
    QString path;
    std::vector<double> local;  // seconds from the clip start
    std::vector<double> source; // footage time of each
};

std::optional<Plan> plan(const Project &p, const QString &clipId, double from, double to, QString *error)
{
    const auto fail = [&](const QString &why) -> std::optional<Plan> {
        if (error) *error = why;
        return std::nullopt;
    };
    const Clip *clip = nullptr;
    for (const Clip &c : p.clips)
        if (c.id == clipId) clip = &c;
    if (!clip || clip->kind != QLatin1String("video"))
        return fail(QStringLiteral("Only a video clip can be tracked."));
    if (timeline::isReversed(*clip) || timeline::isFreeze(*clip))
        return fail(QStringLiteral("Tracking doesn't work on a reversed or frozen clip."));
    const MediaAsset *asset = clip->assetId ? p.asset(*clip->assetId) : nullptr;
    if (!asset || asset->resolvedPath.isEmpty())
        return fail(QStringLiteral("The clip's media is offline."));
    const double end = to < 0 ? clip->duration : std::min(to, clip->duration);
    from = std::clamp(from, 0.0, clip->duration);
    if (!(end - from > 0.05))
        return fail(QStringLiteral("The range to track is empty."));
    double step = 1 / std::clamp(asset->fps > 0 ? asset->fps : 30.0, 10.0, 30.0);
    step = std::max(step, (end - from) / kMaxFrames);
    Plan out;
    out.clip = clip;
    out.path = asset->resolvedPath;
    const int frames = std::max(int(std::ceil((end - from) / step - 1e-9)), 1);
    for (int i = 0; i <= frames; ++i) {
        const double l = std::min(from + i * step, end);
        out.local.push_back(l);
        out.source.push_back(timeline::sourceTime(*clip, clip->start + l));
    }
    return out;
}

// The measured frame closest to the clip-local second the target was placed at.
int frameAt(const Plan &plan, double local)
{
    int best = 0;
    for (int i = 1; i < int(plan.local.size()); ++i)
        if (std::abs(plan.local[size_t(i)] - local) < std::abs(plan.local[size_t(best)] - local))
            best = i;
    return best;
}

FrameSource decoder(const Plan &plan, VideoSource &video)
{
    return [&plan, &video](int i) {
        const QImage image = video.frameAt(plan.source[size_t(i)], kBox);
        return image.isNull() ? GrayImage() : toGray(image);
    };
}

QString finish(EditSession &session, const QString &clipId, const Measurement &m, const std::optional<Region> &region,
               const Region &used, double anchor, bool planar, const QString &what, QString *error)
{
    if (!m.ok()) {
        if (error) *error = QStringLiteral("The target is outside the picture, or it was lost at once.");
        return {};
    }
    session.beginGesture(QStringLiteral("Track"));
    bool good = true;
    if (region)
        good = session.setTrackTarget(clipId, used.x, used.y, used.size) || !session.trackData(clipId).isEmpty();
    QJsonObject json = m.toJson(used, anchor, planar);
    if (planar) // a camera analysis leaves the point target where it was
        for (const char *key : {"x", "y", "size"})
            json.remove(QLatin1String(key));
    good = good && session.setTrackData(clipId, json);
    if (!good) {
        session.cancelGesture();
        if (error) *error = QStringLiteral("The clip can't take a track (is its track locked?).");
        return {};
    }
    session.commitGesture();
    const double span = m.samples.back().t - m.samples.front().t;
    if (m.lostAt)
        return QStringLiteral("%1 %2 s; lost the target at %3 s.").arg(what).arg(span, 0, 'f', 1).arg(*m.lostAt, 0, 'f', 1);
    return QStringLiteral("%1 %2 s.").arg(what).arg(span, 0, 'f', 1);
}

} // namespace

QJsonObject measureClip(const Project &project, const QString &clipId, bool planar, QString *note, QString *error,
                        const std::function<bool(int, int)> &progress)
{
    QJsonObject existing;
    for (const Clip &c : project.clips)
        if (c.id == clipId)
            existing = c.raw.value(QLatin1String("track")).toObject();
    if (!planar && existing.isEmpty()) {
        if (error) *error = QStringLiteral("Set a target on the clip first.");
        return {};
    }
    const auto p = plan(project, clipId, 0, -1, error);
    if (!p)
        return {};
    VideoSource video;
    if (!video.open(p->path)) {
        if (error) *error = QStringLiteral("The clip's media could not be opened.");
        return {};
    }
    Region used;
    used.x = existing.value("x").toDouble(0.5);
    used.y = existing.value("y").toDouble(0.5);
    used.size = std::clamp(existing.value("size").toDouble(0.12), 0.03, 0.5);
    const int anchor = planar ? 0 : frameAt(*p, existing.value("anchor").toDouble());
    const auto decode = decoder(*p, video);
    int processed = 0;
    const int total = int(p->local.size());
    bool cancelled = false;
    const FrameSource frames = [&](int index) -> GrayImage {
        if (cancelled || (progress && !progress(processed, total))) {
            cancelled = true;
            return {};
        }
        ++processed;
        return decode(index);
    };
    const Measurement m = planar ? measurePlanar(p->local, frames)
                                 : measurePoint(p->local, anchor, used, frames);
    if (cancelled || (progress && !progress(processed, total))) {
        if (error) *error = QStringLiteral("Tracking cancelled.");
        return {};
    }
    if (!m.ok()) {
        if (error) *error = QStringLiteral("The target is outside the picture, or it was lost at once.");
        return {};
    }
    QJsonObject json = m.toJson(used, p->local[size_t(anchor)], planar);
    if (planar) // a camera analysis leaves the point target where it was
        for (const char *key : {"x", "y", "size"})
            json.remove(QLatin1String(key));
    if (note) {
        const double span = m.samples.back().t - m.samples.front().t;
        *note = QStringLiteral("%1 %2 s.").arg(planar ? QStringLiteral("Analysed") : QStringLiteral("Tracked")).arg(span, 0, 'f', 1);
        if (m.lostAt)
            *note += QStringLiteral(" Lost the target at %1 s.").arg(*m.lostAt, 0, 'f', 1);
    }
    return json;
}

QString trackPoint(EditSession &session, const QString &clipId, const std::optional<Region> &region,
                   double from, double to, QString *error)
{
    const QJsonObject existing = session.trackData(clipId);
    if (!region && existing.isEmpty()) {
        if (error) *error = QStringLiteral("Put a target on the clip first (set_track_target).");
        return {};
    }
    Region used;
    if (region) {
        used = *region;
    } else {
        used.x = existing.value("x").toDouble(0.5);
        used.y = existing.value("y").toDouble(0.5);
        used.size = existing.value("size").toDouble(0.12);
    }
    used.size = std::clamp(used.size, 0.03, 0.5);
    const auto p = plan(session.project(), clipId, from, to, error);
    if (!p)
        return {};
    VideoSource video;
    if (!video.open(p->path)) {
        if (error) *error = QStringLiteral("The clip's media could not be opened.");
        return {};
    }
    const int anchor = region ? 0 : frameAt(*p, existing.value("anchor").toDouble());
    const Measurement m = measurePoint(p->local, anchor, used, decoder(*p, video));
    return finish(session, clipId, m, region, used, p->local[size_t(anchor)], false, QStringLiteral("Tracked"), error);
}

QString trackPlanar(EditSession &session, const QString &clipId, double from, double to, QString *error)
{
    const auto p = plan(session.project(), clipId, from, to, error);
    if (!p)
        return {};
    VideoSource video;
    if (!video.open(p->path)) {
        if (error) *error = QStringLiteral("The clip's media could not be opened.");
        return {};
    }
    const Measurement m = measurePlanar(p->local, decoder(*p, video));
    Region used;
    return finish(session, clipId, m, std::nullopt, used, p->local.front(), true, QStringLiteral("Analysed"), error);
}

} // namespace moga::tracking
