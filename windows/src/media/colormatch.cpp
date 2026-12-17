#include "colormatch.h"

#include "looks.h"
#include "renderer.h"

#include <QDir>
#include <QSaveFile>
#include <QUuid>

#include <algorithm>
#include <cmath>
#include <limits>
#include <numbers>

namespace moga::colormatch {
namespace {

constexpr int kSide = 72; // how many samples wide a frame is reduced to
constexpr int kCube = 33;
constexpr int kCurve = 64;

double luma(const Rgb &c) { return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]; }
double clamp01(double x) { return std::clamp(x, 0.0, 1.0); }
double round1(double v) { return std::round(v * 10) / 10; }

// A frame reduced to the few numbers that say how it looks.
struct Features {
    double p5 = 0, p50 = 0.5, p95 = 1; // luma percentiles
    double chroma = 0;                 // average distance from grey
    Rgb cast{};                        // average (channel - luma)
    std::array<Rgb, 3> band{};         // the same for shadows, midtones, highlights
    std::array<double, 3> gain{0.5, 0.5, 0.5};
};

Features features(const Samples &px)
{
    Features f;
    if (px.isEmpty())
        return f;
    std::vector<double> ls;
    ls.reserve(size_t(px.size()));
    for (const Rgb &c : px)
        ls.push_back(luma(c));
    std::sort(ls.begin(), ls.end());
    const auto pct = [&](double q) { return ls[size_t(std::lround(double(ls.size() - 1) * q))]; };
    f.p5 = pct(0.05);
    f.p50 = pct(0.5);
    f.p95 = pct(0.95);
    double chroma = 0;
    Rgb cast{};
    std::array<Rgb, 3> sum{};
    std::array<double, 3> w1{}, w2{};
    for (const Rgb &c : px) {
        const double l = luma(c);
        const Rgb d{c[0] - l, c[1] - l, c[2] - l};
        chroma += std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
        const double lc = clamp01(l);
        const double w[3] = {1 - lc, 4 * lc * (1 - lc), lc};
        for (int i = 0; i < 3; ++i)
            cast[i] += d[i];
        for (int k = 0; k < 3; ++k) {
            for (int i = 0; i < 3; ++i)
                sum[k][i] += d[i] * w[k];
            w1[k] += w[k];
            w2[k] += w[k] * w[k];
        }
    }
    const double n = double(px.size());
    f.chroma = chroma / n;
    for (int i = 0; i < 3; ++i)
        f.cast[i] = cast[i] / n;
    for (int k = 0; k < 3; ++k) {
        if (w1[k] <= 1e-6)
            continue;
        for (int i = 0; i < 3; ++i)
            f.band[k][i] = sum[k][i] / w1[k];
        f.gain[k] = std::max(0.15, w2[k] / w1[k]);
    }
    return f;
}

// 0 is the same look; not a unit, only a way to tell better from worse.
double distance(const Features &a, const Features &b)
{
    double d = 2 * std::abs(a.p50 - b.p50) + std::abs((a.p95 - a.p5) - (b.p95 - b.p5))
               + 0.5 * (std::abs(a.p5 - b.p5) + std::abs(a.p95 - b.p95)) + 3 * std::abs(a.chroma - b.chroma);
    for (int i = 0; i < 3; ++i) {
        d += 4 * std::abs(a.cast[i] - b.cast[i]);
        for (int k = 0; k < 3; ++k)
            d += 1.5 * std::abs(a.band[k][i] - b.band[k][i]);
    }
    return d;
}

// A wheel position that adds this RGB offset (a wheel only moves colour).
QJsonObject wheel(const Rgb &o)
{
    const double m = (o[0] + o[1] + o[2]) / 3;
    const double r = o[0] - m, g = o[1] - m, b = o[2] - m;
    double x = r / 0.22, y = ((g - b) / std::numbers::sqrt3) / 0.22;
    const double length = std::hypot(x, y);
    if (length > 1) {
        x /= length;
        y /= length;
    }
    return {{"x", std::round(x * 1000) / 1000}, {"y", std::round(y * 1000) / 1000}};
}

struct Sliders {
    double exposure = 0, contrast = 0, saturation = 0, temperature = 0, tint = 0;
    std::array<Rgb, 3> off{};
};

QJsonObject lookOf(const QJsonObject &base)
{
    QJsonObject g{{"off", false}, {"lookIntensity", base.value("lookIntensity").toDouble(1)}};
    if (!base.value("look").toString().isEmpty())
        g.insert("look", base.value("look"));
    return g;
}

QJsonObject gradeOf(const QJsonObject &base, const Sliders &s)
{
    QJsonObject g = lookOf(base);
    g.insert("exposure", s.exposure);
    g.insert("contrast", s.contrast);
    g.insert("saturation", s.saturation);
    g.insert("temperature", s.temperature);
    g.insert("tint", s.tint);
    g.insert("shadows", wheel(s.off[0]));
    g.insert("midtones", wheel(s.off[1]));
    g.insert("highlights", wheel(s.off[2]));
    for (const char *level : {"shadowsLevel", "midtonesLevel", "highlightsLevel"})
        g.insert(QLatin1String(level), 0);
    return g;
}

bool neutral(const QJsonObject &g)
{
    if (!g.value("look").toString().isEmpty())
        return false;
    for (const char *key : {"exposure", "contrast", "saturation", "temperature", "tint"})
        if (g.value(QLatin1String(key)).toDouble() != 0)
            return false;
    for (const char *key : {"shadows", "midtones", "highlights"}) {
        const QJsonObject w = g.value(QLatin1String(key)).toObject();
        if (w.value("x").toDouble() != 0 || w.value("y").toDouble() != 0)
            return false;
    }
    return true;
}

QImage toImage(const Samples &px)
{
    QImage image(int(px.size()), 1, QImage::Format_ARGB32);
    auto *row = reinterpret_cast<QRgb *>(image.scanLine(0));
    for (qsizetype i = 0; i < px.size(); ++i)
        row[i] = qRgb(int(std::lround(clamp01(px[i][0]) * 255)), int(std::lround(clamp01(px[i][1]) * 255)),
                      int(std::lround(clamp01(px[i][2]) * 255)));
    return image;
}

using Curves = std::array<std::vector<double>, 3>;

// How each channel is remapped so the clip's histogram becomes the reference's, smoothed and kept rising.
Curves curves(const Samples &source, const Samples &reference)
{
    Curves out;
    for (int k = 0; k < 3; ++k) {
        std::vector<double> ss, rs;
        for (const Rgb &c : source)
            ss.push_back(c[k]);
        for (const Rgb &c : reference)
            rs.push_back(c[k]);
        std::sort(ss.begin(), ss.end());
        std::sort(rs.begin(), rs.end());
        std::vector<double> c(kCurve + 1);
        for (int i = 0; i <= kCurve; ++i) {
            const double v = double(i) / kCurve;
            if (ss.empty() || rs.empty()) {
                c[i] = v;
                continue;
            }
            const double t = double(std::lower_bound(ss.begin(), ss.end(), v) - ss.begin()) / double(ss.size());
            const double x = clamp01(t) * double(rs.size() - 1);
            const size_t at = size_t(x);
            c[i] = at + 1 < rs.size() ? rs[at] + (rs[at + 1] - rs[at]) * (x - double(at)) : rs[at];
        }
        for (int pass = 0; pass < 3; ++pass) {
            const std::vector<double> prev = c;
            for (int i = 0; i <= kCurve; ++i)
                c[i] = (prev[std::max(0, i - 1)] + 2 * prev[i] + prev[std::min(kCurve, i + 1)]) / 4;
        }
        for (int i = 1; i <= kCurve; ++i)
            c[i] = std::max(c[i], c[i - 1]);
        out[k] = std::move(c);
    }
    return out;
}

Rgb through(const Curves &cs, const Rgb &c, double strength)
{
    Rgb out;
    for (int k = 0; k < 3; ++k) {
        const double x = clamp01(c[k]) * kCurve;
        const int i = std::min(kCurve - 1, int(x));
        const double v = cs[k][i] + (cs[k][i + 1] - cs[k][i]) * (x - i);
        out[k] = c[k] + (v - c[k]) * strength;
    }
    return out;
}

} // namespace

Samples samples(const QImage &image)
{
    Samples out;
    if (image.isNull())
        return out;
    const double aspect = double(image.width()) / std::max(1, image.height());
    const int w = aspect >= 1 ? kSide : std::max(8, int(kSide * aspect));
    const int h = aspect >= 1 ? std::max(8, int(kSide / aspect)) : kSide;
    const QImage small = image.scaled(w, h, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                             .convertToFormat(QImage::Format_ARGB32);
    for (int y = 0; y < small.height(); ++y) {
        const auto *row = reinterpret_cast<const QRgb *>(small.constScanLine(y));
        for (int x = 0; x < small.width(); ++x)
            if (qAlpha(row[x]) > 127)
                out.append({qRed(row[x]) / 255.0, qGreen(row[x]) / 255.0, qBlue(row[x]) / 255.0});
    }
    return out;
}

Samples graded(const Samples &source, const QJsonObject &grade)
{
    if (source.isEmpty() || grade.isEmpty() || grade.value("off").toBool())
        return source;
    QImage image = toImage(source);
    applyColor(image, grade);
    image = image.convertToFormat(QImage::Format_ARGB32);
    Samples out;
    out.reserve(source.size());
    const auto *row = reinterpret_cast<const QRgb *>(image.constScanLine(0));
    for (qsizetype i = 0; i < source.size(); ++i)
        out.append({qRed(row[i]) / 255.0, qGreen(row[i]) / 255.0, qBlue(row[i]) / 255.0});
    return out;
}

Result solve(const Samples &source, const Samples &reference, const QJsonObject &base, double strength)
{
    const Features target = features(reference);
    Sliders s, best;
    double bestScore = std::numeric_limits<double>::infinity(), first = -1;
    constexpr double damp = 0.8;
    for (int pass = 0; pass < 10; ++pass) {
        const Features f = features(graded(source, gradeOf(base, s)));
        const double score = distance(f, target);
        if (first < 0)
            first = score;
        if (score < bestScore) {
            best = s;
            bestScore = score;
        }
        if (score < 0.004)
            break;
        // Brightness: the medians meet.
        s.exposure = std::clamp(s.exposure + damp * std::log2(std::max(target.p50, 0.02) / std::max(f.p50, 0.02)), -2.0, 2.0);
        // Contrast: the spread between darks and brights meets.
        const double ratio = (target.p95 - target.p5) / std::max(f.p95 - f.p5, 0.05);
        const double k = (1 + s.contrast / 50 * 0.6) * (1 + (ratio - 1) * damp);
        s.contrast = std::clamp((k - 1) / 0.6 * 50, -50.0, 50.0);
        // Saturation: the average distance from grey meets.
        const double rs = target.chroma / std::max(f.chroma, 0.005);
        s.saturation = std::clamp(((1 + s.saturation / 100) * (1 + (rs - 1) * damp) - 1) * 100, -100.0, 100.0);
        // Whole-frame cast: temperature (red against blue) and tint (green against magenta).
        const Rgb dc{target.cast[0] - f.cast[0], target.cast[1] - f.cast[1], target.cast[2] - f.cast[2]};
        s.temperature = std::clamp(s.temperature + (dc[0] - dc[2]) / 2 * damp / 0.12 * 50, -50.0, 50.0);
        s.tint = std::clamp(s.tint + -dc[1] / 0.2848 * damp / 0.1 * 50, -50.0, 50.0);
        // What is left of the cast in each tonal range goes to its wheel.
        for (int b = 0; b < 3; ++b) {
            Rgb db;
            for (int i = 0; i < 3; ++i)
                db[i] = target.band[b][i] - f.band[b][i] - dc[i];
            const double m = (db[0] + db[1] + db[2]) / 3, step = damp / f.gain[b];
            Rgb &off = s.off[b];
            for (int i = 0; i < 3; ++i)
                off[i] += (db[i] - m) * step;
            const double size = std::max({std::abs(off[0]), std::abs(off[1]), std::abs(off[2])});
            if (size > 0.22)
                for (double &v : off)
                    v *= 0.22 / size;
        }
    }
    const double share = std::clamp(strength, 0.0, 1.0);
    best.exposure = std::round(best.exposure * share * 100) / 100;
    best.contrast = std::round(best.contrast * share);
    best.saturation = std::round(best.saturation * share);
    best.temperature = round1(best.temperature * share);
    best.tint = round1(best.tint * share);
    for (Rgb &off : best.off)
        for (double &v : off)
            v *= share;
    const QJsonObject grade = gradeOf(base, best);
    Result result;
    result.before = std::max(0.0, first);
    result.after = distance(features(graded(source, grade)), target);
    if (!neutral(grade))
        result.grade = grade;
    return result;
}

Result solveFull(const Samples &source, const Samples &reference, const QJsonObject &base, double strength,
                 const QString &folder)
{
    Result result;
    const QJsonObject look = lookOf(base);
    const Samples seen = graded(source, look.contains("look") ? look : QJsonObject());
    const Features target = features(reference);
    const Curves cs = curves(seen, reference);
    const double share = std::clamp(strength, 0.0, 1.0);
    Samples after;
    after.reserve(seen.size());
    for (const Rgb &c : seen) {
        const Rgb o = through(cs, c, share);
        after.append({clamp01(o[0]), clamp01(o[1]), clamp01(o[2])});
    }
    result.before = distance(features(seen), target);
    result.after = distance(features(after), target);

    Samples grid;
    grid.reserve(kCube * kCube * kCube);
    for (int b = 0; b < kCube; ++b)
        for (int g = 0; g < kCube; ++g)
            for (int r = 0; r < kCube; ++r)
                grid.append({double(r) / (kCube - 1), double(g) / (kCube - 1), double(b) / (kCube - 1)});
    if (look.contains("look"))
        grid = graded(grid, look);

    QByteArray text = "TITLE \"MogaVideoEdit AI Color Match\"\nLUT_3D_SIZE " + QByteArray::number(kCube) + "\n";
    text.reserve(kCube * kCube * kCube * 24);
    for (const Rgb &c : std::as_const(grid)) {
        const Rgb o = through(cs, c, share);
        text += QByteArray::number(clamp01(o[0]), 'f', 5) + ' ' + QByteArray::number(clamp01(o[1]), 'f', 5) + ' '
                + QByteArray::number(clamp01(o[2]), 'f', 5) + '\n';
    }
    const QString path = QDir(folder).filePath("match-" + QUuid::createUuid().toString(QUuid::WithoutBraces).left(8) + ".cube");
    QSaveFile file(path);
    if (!QDir().mkpath(folder) || !file.open(QIODevice::WriteOnly) || file.write(text) != text.size() || !file.commit()
        || !looks::available(path)) {
        result.error = QStringLiteral("Couldn't build the color table.");
        return result;
    }
    result.grade = QJsonObject{{"off", false}, {"look", path}, {"lookIntensity", 1}, {"exposure", 0}, {"contrast", 0},
                               {"saturation", 0}, {"temperature", 0}, {"tint", 0},
                               {"shadows", wheel({})}, {"midtones", wheel({})}, {"highlights", wheel({})},
                               {"shadowsLevel", 0}, {"midtonesLevel", 0}, {"highlightsLevel", 0}};
    return result;
}

} // namespace moga::colormatch
