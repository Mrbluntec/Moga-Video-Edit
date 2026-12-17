#include "analyze.h"

#include "audiosource.h"
#include "ffutil.h"
#include "probe.h"
#include "videosource.h"

#include <QBuffer>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QImageReader>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPainter>
#include <QSaveFile>
#include <QStandardPaths>

#include <algorithm>
#include <cmath>
#include <complex>
#include <numbers>

namespace moga::analyze {
namespace {

constexpr int kVersion = 1;
constexpr double kPi = std::numbers::pi;

// A cache file named for the source file's path, size and date, so an edited file is looked at again.
QString cachePath(const QString &source, const char *kind)
{
    const QFileInfo info(source);
    const QByteArray stamp = (info.absoluteFilePath() + QLatin1Char('|') + QString::number(info.size())
                              + QLatin1Char('|') + QString::number(info.lastModified().toMSecsSinceEpoch()))
                                 .toUtf8();
    quint64 hash = 0xcbf29ce484222325ULL;
    for (const char byte : stamp)
        hash = (hash ^ uchar(byte)) * 0x100000001b3ULL;
    const QString folder = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
        + QStringLiteral("/MogaVideoEdit/Analysis");
    QDir().mkpath(folder);
    return QStringLiteral("%1/%2-%3-%4-v%5.json")
        .arg(folder, info.completeBaseName(), QString::number(hash, 36), QLatin1String(kind))
        .arg(kVersion);
}

QJsonObject readCache(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    return QJsonDocument::fromJson(file.readAll()).object();
}

void writeCache(const QString &path, const QJsonObject &value)
{
    QSaveFile file(path);
    if (file.open(QIODevice::WriteOnly)) {
        file.write(QJsonDocument(value).toJson(QJsonDocument::Compact));
        file.commit();
    }
}

QList<double> numbers(const QJsonValue &v)
{
    QList<double> out;
    const QJsonArray a = v.toArray();
    for (const QJsonValue &n : a)
        out << n.toDouble();
    return out;
}

QJsonArray array(const QList<double> &values)
{
    QJsonArray out;
    for (const double v : values)
        out.append(v);
    return out;
}

QImage readPhoto(const QString &path, int longSide)
{
    QImageReader reader(path);
    reader.setAutoTransform(true);
    const QSize size = reader.size();
    if (size.isValid() && std::max(size.width(), size.height()) > longSide)
        reader.setScaledSize(size.scaled(longSide, longSide, Qt::KeepAspectRatio));
    return reader.read();
}

QDateTime creationTime(const QString &path)
{
    if (const ff::InputPtr input = ff::openInput(path, nullptr)) {
        if (const AVDictionaryEntry *e = av_dict_get(input->metadata, "creation_time", nullptr, 0)) {
            const QDateTime t = QDateTime::fromString(QString::fromUtf8(e->value), Qt::ISODateWithMs);
            if (t.isValid())
                return t;
        }
    }
    return QFileInfo(path).birthTime();
}

double percentile(QList<double> values, double p)
{
    if (values.isEmpty())
        return 0;
    std::sort(values.begin(), values.end());
    return values.at(std::clamp(int(std::lround(p * double(values.size() - 1))), 0, int(values.size()) - 1));
}

// In-place radix-2 FFT; the size is a power of two.
void fft(std::vector<std::complex<float>> &a)
{
    const size_t n = a.size();
    for (size_t i = 1, j = 0; i < n; ++i) {
        size_t bit = n >> 1;
        for (; j & bit; bit >>= 1)
            j ^= bit;
        j |= bit;
        if (i < j)
            std::swap(a[i], a[j]);
    }
    for (size_t length = 2; length <= n; length <<= 1) {
        const float angle = float(-2 * kPi / double(length));
        const std::complex<float> step(std::cos(angle), std::sin(angle));
        for (size_t i = 0; i < n; i += length) {
            std::complex<float> w(1, 0);
            for (size_t k = 0; k < length / 2; ++k) {
                const std::complex<float> u = a[i + k], v = a[i + k + length / 2] * w;
                a[i + k] = u + v;
                a[i + k + length / 2] = u - v;
                w *= step;
            }
        }
    }
}

// Mean of the two channels, `decimate` samples of 48 kHz averaged into one.
std::optional<std::vector<float>> readMono(const QString &path, int decimate, double maxSeconds)
{
    QString error;
    const std::optional<MediaInfo> info = probeMedia(path, &error);
    AudioSource source;
    if (!info || !info->hasAudio || !(info->duration > 0) || !source.open(path))
        return std::nullopt;
    constexpr int kRate = 48000;
    const int64_t total = int64_t(std::min(info->duration, maxSeconds) * kRate);
    std::vector<float> mono;
    mono.reserve(size_t(total / decimate) + 1);
    std::vector<float> block(size_t(kRate) * 2);
    for (int64_t offset = 0; offset < total; offset += kRate) {
        const int64_t count = std::min<int64_t>(kRate, total - offset);
        source.read(offset, count, block.data());
        for (int64_t i = 0; i + decimate <= count; i += decimate) {
            float sum = 0;
            for (int k = 0; k < decimate; ++k)
                sum += block[size_t(i + k) * 2] + block[size_t(i + k) * 2 + 1];
            mono.push_back(sum / float(2 * decimate));
        }
    }
    return mono;
}

std::vector<float> histogram(const QImage &image)
{
    const QImage small = image.scaled(64, 36, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                             .convertToFormat(QImage::Format_RGB32);
    std::vector<float> bins(48, 0.f); // 16 per channel
    for (int y = 0; y < small.height(); ++y) {
        const QRgb *row = reinterpret_cast<const QRgb *>(small.constScanLine(y));
        for (int x = 0; x < small.width(); ++x) {
            ++bins[size_t(qRed(row[x]) >> 4)];
            ++bins[size_t(16 + (qGreen(row[x]) >> 4))];
            ++bins[size_t(32 + (qBlue(row[x]) >> 4))];
        }
    }
    const float total = float(3 * small.width() * small.height());
    for (float &b : bins)
        b /= total;
    return bins;
}

} // namespace

Sample FrameMeasure::sample(const QImage &image, double time)
{
    constexpr int w = 160, h = 90;
    const QImage small = image.scaled(w, h, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                             .convertToFormat(QImage::Format_RGB32);
    std::vector<uchar> gray(size_t(w) * h);
    double sum = 0;
    for (int y = 0; y < h; ++y) {
        const QRgb *row = reinterpret_cast<const QRgb *>(small.constScanLine(y));
        for (int x = 0; x < w; ++x) {
            const int v = (qRed(row[x]) * 54 + qGreen(row[x]) * 183 + qBlue(row[x]) * 19) >> 8;
            gray[size_t(y * w + x)] = uchar(v);
            sum += v;
        }
    }

    Sample s;
    s.time = time;
    s.luma = sum / (w * h) / 255;

    // Laplacian variance: a standard measure of focus.
    double total = 0, squares = 0;
    for (int y = 1; y < h - 1; ++y) {
        for (int x = 1; x < w - 1; ++x) {
            const int i = y * w + x;
            const double v = gray[i - 1] + gray[i + 1] + gray[i - w] + gray[i + w] - 4.0 * gray[i];
            total += v;
            squares += v * v;
        }
    }
    const double count = double((w - 2) * (h - 2));
    s.sharpness = std::max(0.0, squares / count - (total / count) * (total / count));

    if (m_previous.size() == gray.size()) {
        double d = 0;
        for (size_t i = 0; i < gray.size(); ++i)
            d += std::abs(int(gray[i]) - int(m_previous[i]));
        s.motion = d / (w * h) / 255;
    }
    m_previous = std::move(gray);

    // Colourfulness (Hasler and Suesstrunk).
    const QImage tiny = image.scaled(48, 27, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                            .convertToFormat(QImage::Format_RGB32);
    double rg = 0, rg2 = 0, yb = 0, yb2 = 0;
    for (int y = 0; y < tiny.height(); ++y) {
        const QRgb *row = reinterpret_cast<const QRgb *>(tiny.constScanLine(y));
        for (int x = 0; x < tiny.width(); ++x) {
            const double a = qRed(row[x]) - qGreen(row[x]);
            const double b = 0.5 * (qRed(row[x]) + qGreen(row[x])) - qBlue(row[x]);
            rg += a, rg2 += a * a, yb += b, yb2 += b * b;
        }
    }
    const double n = tiny.width() * tiny.height();
    const double mrg = rg / n, myb = yb / n;
    const double vrg = std::max(0.0, rg2 / n - mrg * mrg), vyb = std::max(0.0, yb2 / n - myb * myb);
    s.color = std::min(1.5, (std::sqrt(vrg + vyb) + 0.3 * std::sqrt(mrg * mrg + myb * myb)) / 110);
    return s;
}

std::optional<ClipAnalysis> analyzeClip(const QString &path, const QString &kind)
{
    if (!QFileInfo(path).isFile())
        return std::nullopt;
    const QString cache = cachePath(path, "clip");
    if (const QJsonObject hit = readCache(cache); !hit.isEmpty()) {
        ClipAnalysis a;
        a.duration = hit.value("duration").toDouble();
        a.created = QDateTime::fromString(hit.value("created").toString(), Qt::ISODateWithMs);
        const QJsonArray samples = hit.value("samples").toArray();
        for (const QJsonValue &v : samples) {
            const QList<double> n = numbers(v);
            if (n.size() == 5)
                a.samples << Sample{n[0], n[1], n[2], n[3], n[4]};
        }
        return a;
    }

    ClipAnalysis a;
    FrameMeasure measure;
    if (kind == QLatin1String("image")) {
        const QImage image = readPhoto(path, 320);
        if (image.isNull())
            return std::nullopt;
        a.duration = 5;
        a.created = QFileInfo(path).birthTime();
        a.samples << measure.sample(image, 0);
    } else if (kind == QLatin1String("video")) {
        QString error;
        const std::optional<MediaInfo> info = probeMedia(path, &error);
        VideoSource source;
        if (!info || !(info->duration > 0.2) || !source.open(path))
            return std::nullopt;
        a.duration = info->duration;
        a.created = creationTime(path);
        const double step = std::max(0.25, a.duration / 60);
        for (int i = 0;; ++i) {
            const double t = step / 2 + i * step;
            if (t >= a.duration - 0.04)
                break;
            const QImage frame = source.frameAt(t, QSize(320, 320));
            if (!frame.isNull())
                a.samples << measure.sample(frame, t);
        }
    }
    if (a.samples.isEmpty())
        return std::nullopt;

    QJsonArray samples;
    for (const Sample &s : std::as_const(a.samples))
        samples.append(QJsonArray{s.time, s.luma, s.sharpness, s.motion, s.color});
    writeCache(cache, {{"duration", a.duration}, {"created", a.created.toString(Qt::ISODateWithMs)}, {"samples", samples}});
    return a;
}

QList<Moment> bestMoments(const ClipAnalysis &a, double limit, double length, int count)
{
    QList<double> sharp, motion, color;
    for (const Sample &s : a.samples) {
        sharp << std::log1p(s.sharpness);
        motion << s.motion;
        color << s.color;
    }
    const double s10 = percentile(sharp, 0.1), s90 = std::max(percentile(sharp, 0.9), s10 + 1e-6);
    const double m90 = std::max(percentile(motion, 0.9), 0.02), c90 = std::max(percentile(color, 0.9), 0.05);
    // AutoPlanner.scorer without its face and aesthetics terms (0.12 is its stand-in for no aesthetics).
    const auto score = [&](const Sample &s) {
        const double focus = std::clamp((std::log1p(s.sharpness) - s10) / (s90 - s10), 0.0, 1.0);
        const double exposure = 1 - std::min(1.0, std::abs(s.luma - 0.45) / 0.38);
        double q = 0.36 * focus + 0.2 * exposure + 0.14 * std::min(1.0, s.color / c90) + 0.12;
        const double m = s.motion / m90;
        if (m > 1.1)
            q -= std::min(0.3, (m - 1.1) * 0.3);
        return q;
    };

    QList<Moment> windows;
    const double end = std::min(a.duration, limit);
    const double len = std::min(length, end);
    if (!(len > 0))
        return {};
    for (double start = 0; start + len <= end + 1e-6 && windows.size() < 100000; start += 0.25) {
        double sum = 0, lowest = 1e9;
        int inside = 0;
        for (const Sample &s : a.samples) {
            if (s.time < start || s.time > start + len)
                continue;
            const double v = score(s);
            sum += v;
            lowest = std::min(lowest, v);
            ++inside;
        }
        if (inside)
            windows << Moment{start, start + len, sum / inside * 0.75 + lowest * 0.25};
    }
    std::stable_sort(windows.begin(), windows.end(), [](const Moment &x, const Moment &y) { return x.score > y.score; });
    QList<Moment> picked;
    for (const Moment &w : std::as_const(windows)) {
        if (picked.size() >= count)
            break;
        if (std::all_of(picked.cbegin(), picked.cend(),
                        [&](const Moment &p) { return w.start + len <= p.start || w.start >= p.end; }))
            picked << w;
    }
    return picked;
}

std::optional<MusicAnalysis> findBeats(const std::vector<float> &x, double rate)
{
    constexpr int n = 1024, hop = 512, half = n / 2;
    if (!(rate > 0) || x.size() <= size_t(n * 8) || double(x.size()) <= rate * 6)
        return std::nullopt;
    std::vector<float> window(n);
    for (int i = 0; i < n; ++i) // Hann, scaled to unit mean square (vDSP's normalised window)
        window[i] = float(std::sqrt(8.0 / 3.0) * 0.5 * (1 - std::cos(2 * kPi * i / n)));
    const int frames = int((x.size() - n) / hop);
    const int lowBins = std::max(2, int(150 / (rate / n)));
    std::vector<float> previous(half, 0.f), flux(frames, 0.f), low(frames, 0.f), rms(frames, 0.f);
    std::vector<std::complex<float>> spectrum(n);
    for (int f = 0; f < frames; ++f) {
        float square = 0;
        for (int i = 0; i < n; ++i) {
            const float v = x[size_t(f) * hop + i] * window[i];
            spectrum[i] = v;
            square += v * v;
        }
        rms[f] = std::sqrt(square / n);
        fft(spectrum);
        for (int k = 1; k < half; ++k) {
            const float v = std::log1p(100 * 2 * std::abs(spectrum[k]));
            const float d = v - previous[k];
            if (d > 0) {
                flux[f] += d;
                if (k < lowBins)
                    low[f] += d;
            }
            previous[k] = v;
        }
    }

    // Onset strength above its local average.
    const double fps = rate / hop;
    const auto detrend = [&](const std::vector<float> &a) {
        const int size = int(a.size()), r = std::max(1, int(fps * 0.25));
        std::vector<double> prefix(size + 1, 0);
        for (int i = 0; i < size; ++i)
            prefix[i + 1] = prefix[i] + a[i];
        std::vector<float> out(size, 0.f);
        for (int i = 0; i < size; ++i) {
            const int lo = std::max(0, i - r), hi = std::min(size, i + r + 1);
            out[i] = std::max(0.f, a[i] - float((prefix[hi] - prefix[lo]) / (hi - lo)));
        }
        return out;
    };
    const std::vector<float> env = detrend(flux), bassEnv = detrend(low);

    // Tempo: autocorrelation, weighted toward 120 BPM over about an octave.
    double bestBpm = 120, bestScore = -1e300;
    for (int tenths = 700; tenths <= 1800; tenths += 2) {
        const double bpm = tenths / 10.0, lag = 60 / bpm * fps;
        const int l0 = int(lag);
        const float frac = float(lag - l0);
        double sum = 0;
        int count = 0;
        for (int i = 0; i < int(env.size()) - l0 - 1; ++i) {
            sum += env[i] * (env[i + l0] * (1 - frac) + env[i + l0 + 1] * frac);
            ++count;
        }
        const double octave = std::log2(bpm / 120);
        const double weighted = sum / std::max(1, count) * std::exp(-0.5 * octave * octave / (0.9 * 0.9));
        if (weighted > bestScore)
            bestScore = weighted, bestBpm = bpm;
    }
    const double period = 60 / bestBpm * fps;

    // Beat grid phase that lines up with the most onset strength, the bass counting as much as the rest.
    const float envTop = std::max(*std::max_element(env.cbegin(), env.cend()), 1e-6f);
    const float bassTop = std::max(*std::max_element(bassEnv.cbegin(), bassEnv.cend()), 1e-6f);
    std::vector<float> pulse(env.size());
    for (size_t i = 0; i < env.size(); ++i)
        pulse[i] = env[i] / envTop + bassEnv[i] / bassTop;
    const int size = int(pulse.size());
    double phase = 0;
    float phaseScore = -1;
    for (double p = 0; p < period; p += 0.5) {
        float sum = 0;
        for (double t = p; int(t) < size; t += period)
            sum += pulse[int(t)];
        if (sum > phaseScore)
            phaseScore = sum, phase = p;
    }
    // Follow the music: each beat may move a little toward the strongest onset near where it is expected.
    std::vector<double> grid{phase};
    for (double t = phase;;) {
        const double predicted = t + period;
        if (int(predicted) >= size - 1)
            break;
        const int lo = std::max(0, int(predicted - period * 0.08)), hi = std::min(size - 1, int(predicted + period * 0.08));
        double at = predicted;
        float top = 0;
        for (int i = lo; i <= hi; ++i)
            if (pulse[i] > top)
                top = pulse[i], at = i;
        t = top > 0 ? predicted + (at - predicted) * 0.5 : predicted;
        grid.push_back(t);
    }
    // Most songs keep strict time: fit one straight grid; where a song drifts keep the tracked beats, smoothed.
    if (grid.size() > 8) {
        const double k = double(grid.size()), meanI = (k - 1) / 2;
        double meanT = 0;
        for (const double b : grid)
            meanT += b;
        meanT /= k;
        double num = 0, den = 0;
        for (size_t i = 0; i < grid.size(); ++i) {
            num += (double(i) - meanI) * (grid[i] - meanT);
            den += (double(i) - meanI) * (double(i) - meanI);
        }
        const double slope = num / den, intercept = meanT - slope * meanI;
        double residual = 0;
        for (size_t i = 0; i < grid.size(); ++i)
            residual += std::pow(grid[i] - (intercept + slope * double(i)), 2);
        residual = std::sqrt(residual / k) / fps;
        std::vector<double> out;
        if (residual < 0.03) {
            for (size_t i = 0; i < grid.size(); ++i)
                if (intercept + slope * double(i) >= 0)
                    out.push_back(intercept + slope * double(i));
        } else {
            for (size_t i = 0; i < grid.size(); ++i) {
                const size_t lo = i ? i - 1 : 0, hi = std::min(grid.size() - 1, i + 1);
                double sum = 0;
                for (size_t j = lo; j <= hi; ++j)
                    sum += grid[j];
                out.push_back(sum / double(hi - lo + 1));
            }
        }
        grid = std::move(out);
    }

    MusicAnalysis result;
    result.duration = double(x.size()) / rate;
    result.bpm = 60 / (grid.size() > 1 ? (grid.back() - grid.front()) / double(grid.size() - 1) / fps : 60 / bestBpm);

    // Bars start where the bass lands hardest.
    float barScore = -1;
    for (int m = 0; m < 4; ++m) {
        float sum = 0;
        for (size_t i = size_t(m); i < grid.size(); i += 4) {
            const int k = std::clamp(int(std::lround(grid[i])), 0, size - 1);
            sum += bassEnv[k] + 0.25f * env[k];
        }
        if (sum > barScore)
            barScore = sum, result.barPhase = m;
    }
    for (size_t i = 0; i < grid.size(); ++i) {
        const int lo = std::max(0, int(grid[i]));
        const int hi = std::min(int(rms.size()), int(i + 1 < grid.size() ? grid[i + 1] : grid[i] + period));
        double sum = 0;
        for (int j = lo; j < hi; ++j)
            sum += rms[j];
        result.energy << (hi > lo ? sum / (hi - lo) : 0);
        result.beats << grid[i] / fps + double(half) / rate; // the middle of the analysis window
    }
    const double top = result.energy.isEmpty() ? 0 : *std::max_element(result.energy.cbegin(), result.energy.cend());
    if (top > 0)
        for (double &e : result.energy)
            e /= top;
    return result;
}

std::optional<MusicAnalysis> analyzeMusic(const QString &path)
{
    if (!QFileInfo(path).isFile())
        return std::nullopt;
    const QString cache = cachePath(path, "beat");
    if (const QJsonObject hit = readCache(cache); !hit.isEmpty()) {
        MusicAnalysis m;
        m.duration = hit.value("duration").toDouble();
        m.bpm = hit.value("bpm").toDouble();
        m.barPhase = hit.value("barPhase").toInt();
        m.beats = numbers(hit.value("beats"));
        m.energy = numbers(hit.value("energy"));
        return m;
    }
    const auto mono = readMono(path, 2, 3600); // 24 kHz
    if (!mono)
        return std::nullopt;
    const std::optional<MusicAnalysis> m = findBeats(*mono, 24000);
    if (m)
        writeCache(cache, {{"duration", m->duration}, {"bpm", m->bpm}, {"barPhase", m->barPhase},
                           {"beats", array(m->beats)}, {"energy", array(m->energy)}});
    return m;
}

std::optional<QList<Span>> soundSpans(const QString &path, double from, double length, double join)
{
    constexpr int kRate = 48000, kWindow = kRate / 50;
    AudioSource source;
    if (!(from >= 0) || !(length > 0) || !source.open(path))
        return std::nullopt;
    const int64_t begin = std::llround(from * kRate);
    const int64_t windows = int64_t(std::min(length, 4 * 3600.0) * kRate) / kWindow;
    std::vector<float> levels;
    levels.reserve(size_t(windows));
    std::vector<float> block(size_t(kWindow) * 2);
    for (int64_t i = 0; i < windows; ++i) {
        source.read(begin + i * kWindow, kWindow, block.data());
        double sum = 0;
        for (const float v : block)
            sum += double(v) * v;
        levels.push_back(float(10 * std::log10(sum / double(block.size()) + 1e-10)));
    }
    if (levels.empty())
        return QList<Span>();

    // The background is the quiet tenth, the voice the loud twentieth. Where the two are close the level
    // hardly moves, and anything audible counts.
    std::vector<float> sorted = levels;
    std::sort(sorted.begin(), sorted.end());
    const double floor = sorted[size_t(0.1 * double(sorted.size() - 1))];
    const double top = sorted[size_t(0.95 * double(sorted.size() - 1))];
    const double threshold = top - floor < 12 ? -50 : std::max({-50.0, floor + 8, top - 30});

    const double step = double(kWindow) / kRate;
    QList<Span> raw;
    for (size_t i = 0; i < levels.size(); ++i) {
        if (levels[i] <= threshold)
            continue;
        const double a = from + double(i) * step, b = a + step;
        if (!raw.isEmpty() && a - raw.last().end < 1e-6)
            raw.last().end = b;
        else
            raw << Span{a, b};
    }
    QList<Span> spans;
    for (const Span &s : std::as_const(raw)) {
        if (s.end - s.start < 0.06 - 1e-9)
            continue; // a click
        if (!spans.isEmpty() && s.start - spans.last().end < join)
            spans.last().end = s.end;
        else
            spans << s;
    }
    return spans;
}

QList<Span> pausesToCut(const QList<Span> &talk, double from, double to)
{
    constexpr double keepBefore = 0.12, keepAfter = 0.2, shortest = 0.3;
    QList<Span> keep, cuts;
    for (const Span &s : talk) {
        if (s.end <= from || s.start >= to)
            continue;
        const double a = std::max(from, s.start - keepBefore), b = std::min(to, s.end + keepAfter);
        if (!keep.isEmpty() && a <= keep.last().end)
            keep.last().end = std::max(keep.last().end, b);
        else
            keep << Span{a, b};
    }
    if (keep.isEmpty())
        return {}; // nothing heard: the shot is left alone
    double at = from;
    for (const Span &k : std::as_const(keep)) {
        if (k.start - at >= shortest)
            cuts << Span{at, k.start};
        at = k.end;
    }
    if (to - at >= shortest)
        cuts << Span{at, to};
    return cuts;
}

QList<double> sceneCuts(const QList<QImage> &frames, const QList<double> &times)
{
    const int n = int(std::min(frames.size(), times.size()));
    QList<double> change; // change[i]: between frame i and i + 1, 0..1
    std::vector<float> previous;
    for (int i = 0; i < n; ++i) {
        std::vector<float> bins = histogram(frames.at(i));
        if (i) {
            double d = 0;
            for (size_t k = 0; k < bins.size(); ++k)
                d += std::abs(bins[k] - previous[k]);
            change << d / 2;
        }
        previous = std::move(bins);
    }
    // A cut is a change that is large in itself and well above how much this footage usually changes.
    const double usual = percentile(change, 0.5);
    QList<double> cuts;
    for (int i = 0; i < change.size(); ++i)
        if (change.at(i) > std::max(0.35, usual * 4))
            cuts << (times.at(i) + times.at(i + 1)) / 2;
    return cuts;
}

QList<double> sceneCuts(const QString &videoPath)
{
    QString error;
    const std::optional<MediaInfo> info = probeMedia(videoPath, &error);
    VideoSource source;
    if (!info || info->kind != QLatin1String("video") || !source.open(videoPath))
        return {};
    const double step = std::max(0.2, info->duration / 3000);
    QList<QImage> frames;
    QList<double> times;
    for (int i = 0;; ++i) {
        const double t = i * step;
        if (t >= info->duration - 0.04)
            break;
        const QImage frame = source.frameAt(t, QSize(96, 96));
        if (!frame.isNull()) {
            frames << frame.copy();
            times << t;
        }
    }
    return sceneCuts(frames, times);
}

std::optional<Sheet> contactSheet(const QString &path, const QString &kind, double duration, int frames,
                                  const QList<double> &times)
{
    const auto jpeg = [](const QImage &image) {
        QByteArray bytes;
        QBuffer buffer(&bytes);
        buffer.open(QIODevice::WriteOnly);
        image.save(&buffer, "JPEG", 80);
        return bytes;
    };
    if (kind == QLatin1String("image")) {
        const QImage image = readPhoto(path, 768);
        if (image.isNull())
            return std::nullopt;
        const QByteArray bytes = jpeg(image);
        return bytes.isEmpty() ? std::nullopt : std::optional<Sheet>({bytes, {}});
    }
    VideoSource source;
    if (kind != QLatin1String("video") || !(duration > 0) || !source.open(path))
        return std::nullopt;
    QList<double> wanted;
    if (!times.isEmpty()) {
        for (const double t : times.mid(0, 12))
            wanted << std::min(std::max(0.0, t), std::max(0.0, duration - 0.05));
    } else {
        const int n = std::clamp(frames, 1, 12);
        for (int i = 0; i < n; ++i)
            wanted << (i + 0.5) * duration / n;
    }
    QList<QImage> got;
    QList<double> at;
    for (const double t : std::as_const(wanted)) {
        const QImage frame = source.frameAt(t, QSize(360, 360));
        if (!frame.isNull()) {
            got << frame.copy();
            at << t;
        }
    }
    if (got.isEmpty())
        return std::nullopt;

    // A grid of up to four across, each cell the first frame's shape, with its time in the corner.
    const int count = int(got.size());
    const int columns = std::min(4, count <= 4 ? count : count <= 6 ? 3 : 4);
    const int rows = (count + columns - 1) / columns;
    const QSize cell = got.first().size();
    constexpr int gap = 4;
    QImage sheet(columns * cell.width() + (columns - 1) * gap, rows * cell.height() + (rows - 1) * gap, QImage::Format_RGB32);
    sheet.fill(QColor(26, 26, 26));
    QPainter p(&sheet);
    QFont font = p.font();
    font.setPixelSize(15);
    font.setWeight(QFont::DemiBold);
    p.setFont(font);
    const QFontMetrics metrics(font);
    for (int i = 0; i < count; ++i) {
        const QRect box(i % columns * (cell.width() + gap), i / columns * (cell.height() + gap), cell.width(), cell.height());
        const QSize fit = got.at(i).size().scaled(cell, Qt::KeepAspectRatio);
        p.drawImage(QRect(box.center() - QPoint(fit.width() / 2, fit.height() / 2), fit), got.at(i));
        const QString label = QStringLiteral("%1s").arg(at.at(i), 0, 'f', 1);
        const QRect tag(box.left() + 4, box.top() + 4, metrics.horizontalAdvance(label) + 8, metrics.height() + 4);
        p.fillRect(tag, QColor(0, 0, 0, 153));
        p.setPen(Qt::white);
        p.drawText(tag, Qt::AlignCenter, label);
    }
    p.end();
    const QByteArray bytes = jpeg(sheet);
    return bytes.isEmpty() ? std::nullopt : std::optional<Sheet>({bytes, at});
}

} // namespace moga::analyze
