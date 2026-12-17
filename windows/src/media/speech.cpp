#include "speech.h"

#include "audiosource.h"
#include "mixer.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>

#include <algorithm>
#include <cmath>
#include <memory>
#include <thread>
#include <vector>

#ifdef MOGA_HAS_WHISPER
#include <whisper.h>
#endif

namespace moga::speech {

bool available()
{
#ifdef MOGA_HAS_WHISPER
    return true;
#else
    return false;
#endif
}

QString findModel(const QString &chosen)
{
    // A chosen file that is gone is not silently replaced by another.
    if (!chosen.isEmpty())
        return QFileInfo(chosen).isFile() ? chosen : QString();
    QStringList folders{QCoreApplication::applicationDirPath() + "/models"};
    if (const QString appData = qEnvironmentVariable("APPDATA"); !appData.isEmpty())
        folders << QDir::fromNativeSeparators(appData) + "/MogaVideoEdit/models";
    for (const QString &folder : std::as_const(folders)) {
        const QDir dir(folder);
        if (dir.exists("ggml-small.bin"))
            return dir.filePath("ggml-small.bin");
        const QStringList found = dir.entryList({"ggml-*.bin"}, QDir::Files, QDir::Name);
        if (!found.isEmpty())
            return dir.filePath(found.first());
    }
    return {};
}

QString languageCode(const QString &locale)
{
    const QString two = locale.left(2).toLower();
    return two == "es" || two == "en" ? two : QStringLiteral("auto");
}

#ifndef MOGA_HAS_WHISPER

Result transcribe(const QString &, double, const QString &, const QString &, const std::atomic<bool> &,
                  const std::function<void(double)> &)
{
    Result r;
    r.error = QStringLiteral("This build has no speech recognition (built without whisper.cpp).");
    return r;
}

#else

namespace {

// 16 kHz mono from the 48 kHz stereo the editor decodes: a windowed-sinc low pass, then every third sample.
bool decodeSpeech(const QString &path, double duration, std::vector<float> &out, const std::atomic<bool> &cancel)
{
    AudioSource source;
    if (!source.open(path))
        return false;
    constexpr int kHalf = 24;
    float taps[2 * kHalf + 1];
    double sum = 0;
    for (int i = -kHalf; i <= kHalf; ++i) {
        const double x = i * 3.14159265358979 / 3.0 * 0.92;
        const double w = 0.54 + 0.46 * std::cos(3.14159265358979 * i / (kHalf + 1));
        taps[i + kHalf] = float((i == 0 ? 1.0 : std::sin(x) / x) * w);
        sum += taps[i + kHalf];
    }
    for (float &t : taps)
        t = float(t / sum);

    const int64_t total = std::llround(duration * AudioMixer::kSampleRate);
    constexpr int64_t kChunk = 48000;
    std::vector<float> stereo(kChunk * 2), mono(kHalf, 0.f);
    out.reserve(size_t(total / 3 + 1));
    size_t next = 0; // the first sample of `mono` for the next output
    for (int64_t at = 0; at < total && !cancel; at += kChunk) {
        const int64_t count = std::min(kChunk, total - at);
        source.read(at, count, stereo.data());
        for (int64_t i = 0; i < count; ++i)
            mono.push_back((stereo[size_t(i) * 2] + stereo[size_t(i) * 2 + 1]) * 0.5f);
        if (at + count >= total)
            mono.insert(mono.end(), kHalf, 0.f);
        for (; next + 2 * kHalf < mono.size(); next += 3) {
            float v = 0;
            for (int t = 0; t <= 2 * kHalf; ++t)
                v += taps[t] * mono[next + size_t(t)];
            out.push_back(v);
        }
        const size_t done = std::min(next, mono.size());
        mono.erase(mono.begin(), mono.begin() + ptrdiff_t(done));
        next -= done;
    }
    return true;
}

struct Hooks {
    const std::atomic<bool> *cancel;
    const std::function<void(double)> *progress;
};

} // namespace

Result transcribe(const QString &mediaPath, double duration, const QString &modelPath, const QString &language,
                  const std::atomic<bool> &cancel, const std::function<void(double)> &progress)
{
    Result r;
    const auto cancelled = [&r] {
        r.cancelled = true;
        r.error = QStringLiteral("Transcription cancelled.");
        return r;
    };
    if (!QFileInfo(modelPath).isFile()) {
        r.error = QStringLiteral("No speech model. Put ggml-small.bin in a models folder beside the program, "
                                 "or choose it in Settings.");
        return r;
    }
    if (duration <= 0 || duration > 4 * 3600) {
        r.error = QStringLiteral("Only files up to four hours can be transcribed.");
        return r;
    }
    std::vector<float> pcm;
    if (!decodeSpeech(mediaPath, duration, pcm, cancel)) {
        r.error = QStringLiteral("Couldn't read the sound of %1.").arg(QFileInfo(mediaPath).fileName());
        return r;
    }
    if (cancel)
        return cancelled();
    r.transcript.language = language;
    float peak = 0;
    for (const float v : pcm)
        peak = std::max(peak, std::abs(v));
    if (peak < 0.003f) { // silence: whisper would invent words
        r.ok = true;
        return r;
    }

    static const bool quiet = [] {
        whisper_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
        return true;
    }();
    Q_UNUSED(quiet);

    // Read through QFile, so a model in a folder with any name opens.
    QFile file(modelPath);
    if (!file.open(QIODevice::ReadOnly)) {
        r.error = QStringLiteral("Couldn't open the speech model.");
        return r;
    }
    whisper_model_loader loader{};
    loader.context = &file;
    loader.read = [](void *c, void *buffer, size_t size) -> size_t {
        const qint64 n = static_cast<QFile *>(c)->read(static_cast<char *>(buffer), qint64(size));
        return n < 0 ? 0 : size_t(n);
    };
    loader.eof = [](void *c) { return static_cast<QFile *>(c)->atEnd(); };
    loader.close = [](void *c) { static_cast<QFile *>(c)->close(); };
    whisper_context_params cp = whisper_context_default_params();
    cp.use_gpu = false;
    const std::unique_ptr<whisper_context, decltype(&whisper_free)> ctx(whisper_init_with_params(&loader, cp),
                                                                        &whisper_free);
    if (!ctx) {
        r.error = QStringLiteral("%1 is not a usable whisper model.").arg(QFileInfo(modelPath).fileName());
        return r;
    }

    Hooks hooks{&cancel, &progress};
    whisper_full_params p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.n_threads = int(std::clamp(std::thread::hardware_concurrency() / 2, 1u, 8u));
    const QByteArray lang = language.toLatin1();
    p.language = lang.constData();
    p.token_timestamps = true;
    p.no_context = true; // keeps a repeated phrase from looping
    p.suppress_nst = true;
    p.print_progress = false;
    p.print_realtime = false;
    p.print_timestamps = false;
    p.print_special = false;
    p.abort_callback = [](void *u) { return static_cast<Hooks *>(u)->cancel->load(); };
    p.abort_callback_user_data = &hooks;
    p.progress_callback = [](whisper_context *, whisper_state *, int percent, void *u) {
        const auto &report = *static_cast<Hooks *>(u)->progress;
        if (report)
            report(percent / 100.0);
    };
    p.progress_callback_user_data = &hooks;
    const int rc = whisper_full(ctx.get(), p, pcm.data(), int(pcm.size()));
    if (cancel)
        return cancelled();
    if (rc != 0) {
        r.error = QStringLiteral("Speech recognition failed (%1).").arg(rc);
        return r;
    }

    // Tokens to words: a token starting with a space starts a word; punctuation stays on its word.
    const double length = double(pcm.size()) / 16000.0;
    const whisper_token eot = whisper_token_eot(ctx.get());
    for (int s = 0; s < whisper_full_n_segments(ctx.get()); ++s) {
        if (whisper_full_get_segment_no_speech_prob(ctx.get(), s) > 0.85f)
            continue;
        QByteArray bytes;
        double from = 0, to = 0;
        const auto flush = [&] {
            const QString text = QString::fromUtf8(bytes).trimmed();
            bytes.clear();
            if (text.isEmpty() || text.startsWith('['))
                return;
            const double start = std::clamp(from, 0.0, length);
            const double end = std::clamp(std::max(to, start + 0.05), 0.0, length);
            if (end > start)
                r.transcript.words << Transcript::Word{start, end, text};
        };
        for (int i = 0; i < whisper_full_n_tokens(ctx.get(), s); ++i) {
            const whisper_token_data d = whisper_full_get_token_data(ctx.get(), s, i);
            if (d.id >= eot)
                continue;
            const QByteArray piece = whisper_full_get_token_text(ctx.get(), s, i);
            if (piece.startsWith(' ') && !bytes.isEmpty())
                flush();
            if (bytes.isEmpty())
                from = double(d.t0) / 100.0;
            bytes += piece;
            to = double(d.t1) / 100.0;
        }
        flush();
    }
    r.ok = true;
    return r;
}

#endif

} // namespace moga::speech
