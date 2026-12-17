#include "mixer.h"

#include "audiosource.h"
#include "pitchshift.h"
#include "timeline.h"

#include <QHash>

#include <algorithm>
#include <cmath>
#include <vector>

namespace moga {
namespace {

constexpr int kMaxSources = 32;
constexpr double kRate = AudioMixer::kSampleRate;

// First sample of the block at or after timeline time `t`, kept inside the block.
int sampleAt(double t, double start, int frames)
{
    return int(std::clamp(std::ceil((t - start) * kRate - 1e-6), 0.0, double(frames)));
}

} // namespace

struct AudioMixer::Impl {
    struct Source {
        std::shared_ptr<AudioSource> audio; // null when the file has no readable sound
        quint64 used = 0;
        QHash<qint64, float> peaks;
        // Pitch correction of a clip played at another speed (state follows the clip across blocks).
        GranularPitch pitch[2] = {GranularPitch(AudioMixer::kSampleRate), GranularPitch(AudioMixer::kSampleRate)};
        qint64 pitchNext = -1; // the absolute sample the next block must start at to continue
    };
    Source *lastSource = nullptr;
    QHash<QString, Source> sources;
    quint64 block = 0;

    // One decoder per clip and file: two clips of one file may sound at once.
    AudioSource *source(const QString &path, const QString &clipId)
    {
        const QString key = clipId + QLatin1Char('|') + path;
        auto it = sources.find(key);
        if (it == sources.end()) {
            if (sources.size() >= kMaxSources) {
                auto oldest = sources.begin();
                for (auto s = sources.begin(); s != sources.end(); ++s)
                    if (s->used < oldest->used)
                        oldest = s;
                sources.erase(oldest);
            }
            auto audio = std::make_shared<AudioSource>();
            if (!audio->open(path))
                audio.reset();
            it = sources.insert(key, {std::move(audio), 0, {}});
        }
        it->used = block;
        lastSource = &it.value();
        return it->audio.get();
    }

    void addClip(const Project &project, const Composition &comp, const Clip &clip, double trackGain,
                 double start, int frames, float *out)
    {
        const MediaAsset *asset = clip.assetId ? project.asset(*clip.assetId) : nullptr;
        if (!asset || asset->resolvedPath.isEmpty() || timeline::isFreeze(clip)
            || !(clip.speed >= 1.0 / 32 && clip.speed <= 32))
            return;
        const timeline::Crossfade cross = timeline::audioCrossfade(project, comp, clip);
        const int n0 = sampleAt(clip.start - cross.leadIn, start, frames);
        const int n1 = sampleAt(clip.end() + cross.tailOut, start, frames);
        const double gain = trackGain * timeline::dbToLinear(clip.gainDB);
        if (n1 <= n0 || gain <= 0)
            return;

        // Source positions, exact every 128 samples and linear between (a speed ramp is costly).
        const bool reversed = timeline::isReversed(clip);
        const auto position = [&](int n) {
            double s = timeline::sourceTime(clip, start + n / kRate);
            if (reversed)
                s = asset->duration - s;
            return s * kRate;
        };
        constexpr int kStep = 128;
        std::vector<double> positions(size_t(n1 - n0));
        for (int a = n0; a < n1; a += kStep) {
            const int b = std::min(a + kStep, n1);
            const double pa = position(a), pb = position(b);
            for (int n = a; n < b; ++n)
                positions[size_t(n - n0)] = pa + (pb - pa) * (n - a) / (b - a);
        }
        const auto [lo, hi] = std::minmax_element(positions.begin(), positions.end());
        const int64_t first = int64_t(std::floor(*lo));
        const int64_t count = int64_t(std::floor(*hi)) - first + 2;
        if (count <= 0 || count > int64_t(frames) * 64 + kRate)
            return;
        AudioSource *audio = source(asset->resolvedPath, clip.id);
        if (!audio)
            return;
        std::vector<float> input(size_t(count) * 2);
        audio->read(first, count, input.data());

        // A clip at another speed keeps its pitch: the retimed sound goes through the granular shifter
        // (rate = 1/speed, within one octave either way; further than that, pitch follows speed).
        const int span = n1 - n0;
        const double speed = span >= 2 ? std::fabs(positions[size_t(span - 1)] - positions[0]) / (span - 1) : 1.0;
        const bool shift = span >= 2 && std::fabs(speed - 1.0) > 0.002 && speed > 0;
        Source *entry = lastSource;
        std::vector<float> mixed;
        float *target = out + size_t(n0) * 2;
        if (shift)
            mixed.assign(size_t(span) * 2, 0.f), target = mixed.data();

        for (int n = n0; n < n1; ++n) {
            const double t = start + n / kRate;
            const double p = positions[size_t(n - n0)];
            const int64_t i = int64_t(std::floor(p));
            const float k = float(p - double(i));
            const size_t a = size_t(i - first) * 2;
            const double held = std::clamp(t, clip.start, clip.end());
            const float level = float(gain * timeline::fadeGain(clip, held) * cross.gain(t));
            for (size_t c = 0; c < 2; ++c)
                target[size_t(n - n0) * 2 + c] += level * (input[a + c] + (input[a + 2 + c] - input[a + c]) * k);
        }
        if (!shift)
            return;
        const qint64 abs = qint64(std::llround(start * kRate)) + n0;
        if (entry->pitchNext != abs)
            for (GranularPitch &g : entry->pitch)
                g.reset();
        entry->pitchNext = abs + span;
        const double rate = 1.0 / speed;
        for (int n = 0; n < span; ++n)
            for (size_t c = 0; c < 2; ++c)
                out[size_t(n0 + n) * 2 + c] += entry->pitch[c].process(mixed[size_t(n) * 2 + c], rate);
    }

    // Detector reads a separate decoder so lookahead never seeks the live playback stream.
    // Cache source peaks, not envelopes: retiming and gain changes take effect immediately.
    using Span = std::pair<double, double>;
    std::vector<Span> activity(const Project &project, const Composition &comp, const QString &voice,
                               double begin, double end)
    {
        constexpr double step = 0.05;
        constexpr int bucket = AudioMixer::kSampleRate / 20;
        std::vector<Span> spans;
        for (const Clip &c : comp.clips) {
            if (c.trackId != voice || c.kind != "audio" || !c.assetId || c.start >= end || c.end() <= begin
                || timeline::isFreeze(c) || c.speed < 1.0/32 || c.speed > 32)
                continue;
            const auto *asset = project.asset(*c.assetId);
            if (!asset || asset->resolvedPath.isEmpty()) continue;
            const QString id = QStringLiteral("detector:") + c.id;
            auto *audio = source(asset->resolvedPath, id);
            if (!audio) continue;
            auto &peaks = sources[id + QLatin1Char('|') + asset->resolvedPath].peaks;
            const auto offset = [&](double t) {
                const double s = timeline::sourceTime(c, t);
                return timeline::isReversed(c) ? asset->duration - s : s;
            };
            const double gain = timeline::dbToLinear(c.gainDB);
            const auto first = qint64(std::floor(std::max(0.0, begin - c.start) / step));
            for (qint64 n = first; ; ++n) {
                const double t = c.start + double(n) * step;
                if (t >= std::min(end, c.end())) break;
                const double until = std::min(c.end(), t + step);
                const double a = offset(t), b = offset(until);
                const qint64 lo = qint64(std::floor(std::max(0.0, std::min(a,b)) / step));
                const qint64 hi = qint64(std::ceil(std::max(a,b) / step - 1e-8));
                float peak = 0;
                for (qint64 k = lo; k < std::min(hi, lo + 64); ++k) {
                    auto it = peaks.constFind(k);
                    if (it == peaks.cend()) {
                        float blockSamples[bucket * 2];
                        audio->read(k * bucket, bucket, blockSamples);
                        float value = 0;
                        for (float sample : blockSamples) value = std::max(value, std::abs(sample));
                        if (peaks.size() >= 4096) peaks.clear();
                        it = peaks.insert(k, value);
                    }
                    peak = std::max(peak, it.value());
                }
                if (peak * gain * timeline::fadeGain(c, t) > 0.03)
                    spans.emplace_back(t, until);
            }
        }
        std::sort(spans.begin(), spans.end());
        std::vector<Span> merged;
        for (const auto &span : spans) {
            if (!merged.empty() && span.first - merged.back().second < 0.35 - 1e-8)
                merged.back().second = std::max(merged.back().second, span.second);
            else
                merged.push_back(span);
        }
        return merged;
    }

    // Adds a composition's sound to `out`.
    void addComposition(const Project &project, const Composition &comp, double start, int frames,
                        float *out, int depth, AudioLevels *levels = nullptr)
    {
        const bool solo = std::any_of(comp.audioTracks.begin(), comp.audioTracks.end(),
                                      [](const Track &t) { return t.solo; });
        for (const Track &track : comp.audioTracks) {
            if (track.muted || (solo && !track.solo))
                continue;
            std::vector<Span> spans;
            if (track.duckUnder && *track.duckUnder != track.id && track.duckDB < 0) {
                for (const Track &voice : comp.audioTracks) {
                    if (voice.id == *track.duckUnder && !voice.muted && (!solo || voice.solo)) {
                        spans = activity(project, comp, voice.id, start - 0.5, start + frames / kRate + 0.35);
                        break;
                    }
                }
            }
            std::vector<float> bus;
            if (!spans.empty() || levels) bus.resize(size_t(frames) * 2);
            for (const Clip &clip : comp.clips)
                if (clip.trackId == track.id && clip.kind == QLatin1String("audio"))
                    addClip(project, comp, clip, timeline::dbToLinear(track.gainDB), start, frames,
                            bus.empty() ? out : bus.data());
            if (bus.empty()) continue;
            const double low = timeline::dbToLinear(std::max(-60.0, track.duckDB));
            auto first = spans.begin();
            std::array<float, 2> peak{0.f, 0.f};
            for (int n = 0; n < frames; ++n) {
                const double t = start + n / kRate;
                while (first != spans.end() && first->second + 0.5 < t) ++first;
                double gain = 1;
                for (auto it = first; it != spans.end() && it->first <= t + 0.15; ++it) {
                    const double f = std::max({0.0, (it->first - t) / 0.15, (t - it->second) / 0.5});
                    gain = std::min(gain, low + (1 - low) * f);
                }
                for (size_t ch = 0; ch < 2; ++ch) {
                    const size_t i = size_t(n) * 2 + ch;
                    const float sample = bus[i] * float(gain);
                    out[i] += sample;
                    peak[ch] = std::max(peak[ch], std::abs(sample));
                }
            }
            if (levels)
                levels->insert(track.id, peak);
        }
        // Precomp layers live on video tracks; a soloed audio track silences them.
        if (solo || depth >= timeline::kMaxPrecompDepth)
            return;
        for (const Track &track : comp.videoTracks) {
            for (const Clip &clip : comp.clips) {
                if (clip.trackId != track.id || !clip.precompId || !project.composition(*clip.precompId))
                    continue;
                const int n0 = sampleAt(clip.start, start, frames);
                const int n1 = sampleAt(clip.end(), start, frames);
                if (n1 <= n0)
                    continue;
                std::vector<float> inner(size_t(n1 - n0) * 2, 0.f);
                const Composition sub = project.view(*clip.precompId);
                addComposition(project, sub, start + n0 / kRate - clip.start + clip.sourceStart, n1 - n0,
                               inner.data(), depth + 1);
                const double gain = timeline::dbToLinear(clip.gainDB);
                for (int n = n0; n < n1; ++n) {
                    const float level = float(gain * timeline::fadeGain(clip, start + n / kRate));
                    out[n * 2] += level * inner[size_t(n - n0) * 2];
                    out[n * 2 + 1] += level * inner[size_t(n - n0) * 2 + 1];
                }
            }
        }
    }
};

AudioMixer::AudioMixer() : d(std::make_unique<Impl>()) {}

AudioMixer::~AudioMixer() = default;

void AudioMixer::mix(const Project &project, const QString &compId, double startTime, int frames,
                     float *interleavedStereo, AudioLevels *levels)
{
    if (frames <= 0 || !interleavedStereo)
        return;
    std::fill(interleavedStereo, interleavedStereo + size_t(frames) * 2, 0.f);
    if (!compId.isEmpty() && compId != project.activeCompId.value_or(QString()) && !project.composition(compId))
        return;
    ++d->block;
    const Composition comp = project.view(compId);
    if (levels)
        levels->clear();
    d->addComposition(project, comp, startTime, frames, interleavedStereo, 0, levels);
    if (levels) {
        std::array<float, 2> peak{0.f, 0.f};
        for (size_t i = 0; i < size_t(frames) * 2; ++i)
            peak[i % 2] = std::max(peak[i % 2], std::abs(interleavedStereo[i]));
        levels->insert(QString(), peak);
    }
    for (size_t i = 0; i < size_t(frames) * 2; ++i)
        interleavedStereo[i] = std::clamp(interleavedStereo[i], -1.f, 1.f);
}

} // namespace moga
