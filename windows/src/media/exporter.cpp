#include "exporter.h"

#include "ffutil.h"
#include "mixer.h"
#include "renderer.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QRandomGenerator>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <vector>

namespace moga {
namespace {

struct OutputDeleter {
    void operator()(AVFormatContext *p) const
    {
        if (p->pb)
            avio_closep(&p->pb);
        avformat_free_context(p);
    }
};
using OutputPtr = std::unique_ptr<AVFormatContext, OutputDeleter>;

struct TemporaryFile {
    QString path;
    ~TemporaryFile()
    {
        if (!path.isEmpty())
            QFile::remove(path);
    }
};

struct Settings {
    QString comp;
    int width, height, bitrate;
    AVRational rate;
    int64_t frames;
    double start;
    const char *muxer;
    AVCodecID sound; // AV_CODEC_ID_NONE: no audio stream
    bool video;
    bool alpha;
    bool prores;
};

enum class Result { Done, Cancelled, Failed, EncoderFailed };

// Sends a frame (null to flush) and writes every packet that comes out.
int encode(AVCodecContext *codec, const AVFrame *frame, AVStream *stream, AVFormatContext *output, AVPacket *packet)
{
    int rc = avcodec_send_frame(codec, frame);
    if (rc < 0)
        return rc;
    for (;;) {
        rc = avcodec_receive_packet(codec, packet);
        if (rc == AVERROR(EAGAIN) || rc == AVERROR_EOF)
            return 0;
        if (rc < 0)
            return rc;
        packet->stream_index = stream->index;
        av_packet_rescale_ts(packet, codec->time_base, stream->time_base);
        rc = av_interleaved_write_frame(output, packet);
        if (rc < 0)
            return rc;
    }
}

ff::CodecPtr openVideoEncoder(const char *name, const Settings &s, bool globalHeader)
{
    const AVCodec *codec = avcodec_find_encoder_by_name(name);
    if (!codec)
        return nullptr;
    const AVPixelFormat prores = s.alpha ? AV_PIX_FMT_YUVA444P10LE : AV_PIX_FMT_YUV422P10LE;
    const AVPixelFormat formats[] = {s.prores ? prores : AV_PIX_FMT_YUV420P, AV_PIX_FMT_NV12};
    for (int i = 0; i < (s.prores ? 1 : 2); ++i) {
        const AVPixelFormat format = formats[i];
        ff::CodecPtr context(avcodec_alloc_context3(codec));
        if (!context)
            return nullptr;
        context->width = s.width;
        context->height = s.height;
        context->pix_fmt = format;
        context->framerate = s.rate;
        context->time_base = av_inv_q(s.rate);
        context->gop_size = std::max(1, int(std::lround(av_q2d(s.rate) * 2)));
        context->color_primaries = AVCOL_PRI_BT709;
        context->color_trc = AVCOL_TRC_BT709;
        context->colorspace = AVCOL_SPC_BT709;
        context->color_range = AVCOL_RANGE_MPEG;
        if (s.prores) {
            context->profile = s.alpha ? 4 : 3; // 4444 or HQ
            if (s.alpha && (av_opt_set_int(context->priv_data, "profile", 4, 0) < 0
                            || av_opt_set_int(context->priv_data, "alpha_bits", 16, 0) < 0))
                return nullptr;
        } else {
            context->bit_rate = s.bitrate;
        }
        if (globalHeader)
            context->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
        if (avcodec_open2(context.get(), codec, nullptr) >= 0)
            return context;
    }
    return nullptr;
}

ff::CodecPtr openAudioEncoder(AVCodecID id, bool globalHeader)
{
    const AVCodec *codec = avcodec_find_encoder(id);
    const bool planarFloat = id == AV_CODEC_ID_AAC;
    if (!codec)
        return nullptr;
    ff::CodecPtr context(avcodec_alloc_context3(codec));
    if (!context)
        return nullptr;
    context->sample_fmt = planarFloat ? AV_SAMPLE_FMT_FLTP : AV_SAMPLE_FMT_S16;
    context->sample_rate = AudioMixer::kSampleRate;
    av_channel_layout_default(&context->ch_layout, 2);
    context->time_base = av_make_q(1, AudioMixer::kSampleRate);
    if (planarFloat)
        context->bit_rate = 192000;
    if (globalHeader)
        context->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    if (avcodec_open2(context.get(), codec, nullptr) < 0)
        return nullptr;
    return context;
}

Result writeMovie(const Project &project, const Settings &s, const char *encoder, const QString &path,
                  const std::function<bool(double)> &progress, QString *error)
{
    const auto fail = [error](const QString &what, int rc, Result result = Result::Failed) {
        if (error)
            *error = rc < 0 ? QStringLiteral("%1: %2").arg(what, ff::errorText(rc)) : what;
        return result;
    };
    const QByteArray file = path.toUtf8();

    AVFormatContext *raw = nullptr;
    int rc = avformat_alloc_output_context2(&raw, nullptr, s.muxer, file.constData());
    OutputPtr output(raw);
    if (rc < 0 || !output)
        return fail(QStringLiteral("Cannot prepare the output"), rc);
    const bool globalHeader = output->oformat->flags & AVFMT_GLOBALHEADER;
    const bool withSound = s.sound != AV_CODEC_ID_NONE;

    ff::CodecPtr video, audio;
    if (s.video) {
        video = openVideoEncoder(encoder, s, globalHeader);
        if (!video)
            return fail(QStringLiteral("Video encoder %1 is not available").arg(QLatin1String(encoder)), 0,
                        Result::EncoderFailed);
    }
    if (withSound) {
        audio = openAudioEncoder(s.sound, globalHeader);
        if (!audio)
            return fail(QStringLiteral("No audio encoder"), 0);
    }

    AVStream *videoStream = nullptr, *audioStream = nullptr;
    if (video) {
        videoStream = avformat_new_stream(output.get(), nullptr);
        if (!videoStream || avcodec_parameters_from_context(videoStream->codecpar, video.get()) < 0)
            return fail(QStringLiteral("Cannot create the streams"), 0);
        videoStream->time_base = video->time_base;
        videoStream->avg_frame_rate = s.rate;
    }
    if (audio) {
        audioStream = avformat_new_stream(output.get(), nullptr);
        if (!audioStream || avcodec_parameters_from_context(audioStream->codecpar, audio.get()) < 0)
            return fail(QStringLiteral("Cannot create the streams"), 0);
        audioStream->time_base = audio->time_base;
    }

    rc = avio_open(&output->pb, file.constData(), AVIO_FLAG_WRITE);
    if (rc < 0)
        return fail(QStringLiteral("Cannot write to the destination folder"), rc);
    AVDictionary *muxer = nullptr;
    if (qstrcmp(s.muxer, "mp4") == 0 || qstrcmp(s.muxer, "ipod") == 0)
        av_dict_set(&muxer, "movflags", "+faststart", 0);
    rc = avformat_write_header(output.get(), &muxer);
    av_dict_free(&muxer);
    if (rc < 0)
        return fail(QStringLiteral("Cannot start the file"), rc);

    ff::FramePtr picture(av_frame_alloc()), sound(av_frame_alloc()), composed(av_frame_alloc());
    ff::PacketPtr packet(av_packet_alloc());
    ff::SwsPtr sws;
    if (!picture || !sound || !composed || !packet)
        return fail(QStringLiteral("Out of memory"), 0);
    if (video) {
        sws.reset(sws_getContext(s.width, s.height, AV_PIX_FMT_BGRA, s.width, s.height, video->pix_fmt,
                                 SWS_BILINEAR | SWS_ACCURATE_RND, nullptr, nullptr, nullptr));
        if (!sws)
            return fail(QStringLiteral("Out of memory"), 0);
        sws_setColorspaceDetails(sws.get(), sws_getCoefficients(SWS_CS_DEFAULT), 1,
                                 sws_getCoefficients(SWS_CS_ITU709), 0, 0, 1 << 16, 1 << 16);
        picture->format = video->pix_fmt;
        picture->width = s.width;
        picture->height = s.height;
        composed->format = AV_PIX_FMT_BGRA; // the rendered frame, in rows aligned for swscale
        composed->width = s.width;
        composed->height = s.height;
        if (av_frame_get_buffer(picture.get(), 0) < 0 || av_frame_get_buffer(composed.get(), 0) < 0)
            return fail(QStringLiteral("Out of memory"), 0);
    }
    const int samples = audio && audio->frame_size > 0 ? audio->frame_size : 1024;
    if (audio) {
        sound->format = audio->sample_fmt;
        sound->sample_rate = audio->sample_rate;
        sound->nb_samples = samples;
        av_channel_layout_copy(&sound->ch_layout, &audio->ch_layout);
        if (av_frame_get_buffer(sound.get(), 0) < 0)
            return fail(QStringLiteral("Out of memory"), 0);
    }

    FrameRenderer renderer;
    AudioMixer mixer;
    std::vector<float> mixed(size_t(samples) * 2);
    const double fps = av_q2d(s.rate);
    const int64_t totalSamples = audio ? std::llround(double(s.frames) / fps * AudioMixer::kSampleRate) : 0;
    int64_t written = 0;

    const auto writeSound = [&](int64_t until) -> int {
        while (written < until) {
            const int count = int(std::min<int64_t>(samples, totalSamples - written));
            mixer.mix(project, s.comp, s.start + double(written) / AudioMixer::kSampleRate, count, mixed.data());
            if (const int r = av_frame_make_writable(sound.get()); r < 0)
                return r;
            sound->nb_samples = count;
            sound->pts = written;
            if (audio->sample_fmt == AV_SAMPLE_FMT_FLTP) {
                float *left = reinterpret_cast<float *>(sound->data[0]);
                float *right = reinterpret_cast<float *>(sound->data[1]);
                for (int i = 0; i < count; ++i) {
                    left[i] = mixed[size_t(i) * 2];
                    right[i] = mixed[size_t(i) * 2 + 1];
                }
            } else {
                int16_t *out = reinterpret_cast<int16_t *>(sound->data[0]);
                for (int i = 0; i < count * 2; ++i)
                    out[i] = int16_t(std::lround(std::clamp(mixed[size_t(i)], -1.f, 1.f) * 32767.f));
            }
            written += count;
            if (const int r = encode(audio.get(), sound.get(), audioStream, output.get(), packet.get()); r < 0)
                return r;
        }
        return 0;
    };

    for (int64_t n = 0; n < s.frames; ++n) {
        if (progress && !progress(double(n) / double(s.frames)))
            return fail(QStringLiteral("Export cancelled"), 0, Result::Cancelled);
        if (video) {
            // Unpremultiply before RGB to YUVA conversion to avoid dark fringes.
            const QImage image = renderer.render(project, s.comp, s.start + double(n) / fps,
                                                 QSize(s.width, s.height), s.alpha)
                                     .convertToFormat(QImage::Format_ARGB32);
            if (image.isNull())
                return fail(QStringLiteral("Cannot render a frame"), 0);
            rc = av_frame_make_writable(picture.get());
            if (rc < 0)
                return fail(QStringLiteral("Out of memory"), rc);
            for (int y = 0; y < s.height; ++y)
                std::memcpy(composed->data[0] + ptrdiff_t(y) * composed->linesize[0], image.constScanLine(y),
                            size_t(s.width) * 4);
            if (sws_scale(sws.get(), composed->data, composed->linesize, 0, s.height,
                          picture->data, picture->linesize) != s.height)
                return fail(QStringLiteral("Incomplete video color conversion"), 0);
            picture->pts = n;
            rc = encode(video.get(), picture.get(), videoStream, output.get(), packet.get());
            if (rc < 0)
                // A broken encoder shows in the first frames; later errors (a full disk) are final.
                return fail(QStringLiteral("Video encoding failed"), rc,
                            n < 30 ? Result::EncoderFailed : Result::Failed);
        }
        if (audio) {
            rc = writeSound(std::min(totalSamples, int64_t(std::llround(double(n + 1) / fps * AudioMixer::kSampleRate))));
            if (rc < 0)
                return fail(QStringLiteral("Audio encoding failed"), rc);
        }
    }
    if (video) {
        rc = encode(video.get(), nullptr, videoStream, output.get(), packet.get());
        if (rc < 0)
            return fail(QStringLiteral("Video encoding failed"), rc,
                        s.frames < 30 ? Result::EncoderFailed : Result::Failed);
    }
    rc = audio ? encode(audio.get(), nullptr, audioStream, output.get(), packet.get()) : 0;
    if (rc >= 0)
        rc = av_write_trailer(output.get());
    if (rc >= 0)
        rc = avio_closep(&output->pb);
    if (rc < 0)
        return fail(QStringLiteral("Cannot finish the file"), rc);
    if (progress && !progress(1.0))
        return fail(QStringLiteral("Export cancelled"), 0, Result::Cancelled);
    return Result::Done;
}

std::filesystem::path nativePath(const QString &path)
{
    return std::filesystem::path(path.toStdU16String());
}

} // namespace

ExportRange markedRange(const Project &project, double duration)
{
    return {std::clamp(project.inPoint.value_or(0), 0.0, duration),
            std::clamp(project.outPoint.value_or(duration), 0.0, duration)};
}

bool exportMovie(const Project &project, const QString &compId, const ExportOptions &options,
                 const std::function<bool(double)> &progress, QString *error)
{
    const auto fail = [error](const QString &what) {
        if (error)
            *error = what;
        return false;
    };
    if (error)
        error->clear();
    if (options.path.isEmpty())
        return fail(QStringLiteral("No destination file"));
    if (!compId.isEmpty() && compId != project.activeCompId.value_or(QString()) && !project.composition(compId))
        return fail(QStringLiteral("The composition does not exist"));
    const Composition comp = project.view(compId);
    const QFileInfo destination(options.path);
    if (destination.isDir())
        return fail(QStringLiteral("The destination is a folder"));
    const QString canonical = destination.canonicalFilePath();
    if (!canonical.isEmpty())
        for (const MediaAsset &asset : project.assets)
            if (!asset.resolvedPath.isEmpty() && QFileInfo(asset.resolvedPath).canonicalFilePath() == canonical)
                return fail(QStringLiteral("The destination is one of the project's source files"));

    Settings s;
    s.comp = compId;
    s.width = (options.width > 0 ? options.width : comp.width) & ~1;
    s.height = (options.height > 0 ? options.height : comp.height) & ~1;
    const double fps = options.fps > 0 ? options.fps : comp.fps;
    const QString suffix = destination.suffix().toLower();
    s.video = suffix != QLatin1String("wav") && suffix != QLatin1String("m4a") && suffix != QLatin1String("flac");
    s.prores = suffix == QLatin1String("mov");
    s.alpha = options.alpha;
    if (s.alpha && !s.prores)
        return fail(QStringLiteral("Alpha requires a ProRes 4444 MOV destination"));
    s.muxer = s.prores                          ? "mov"
              : suffix == QLatin1String("mkv")  ? "matroska"
              : suffix == QLatin1String("wav")  ? "wav"
              : suffix == QLatin1String("m4a")  ? "ipod"
              : suffix == QLatin1String("flac") ? "flac"
                                                : "mp4";
    s.sound = !options.audio && s.video ? AV_CODEC_ID_NONE
              : s.prores || suffix == QLatin1String("wav") ? AV_CODEC_ID_PCM_S16LE
              : suffix == QLatin1String("flac") ? AV_CODEC_ID_FLAC
                                                : AV_CODEC_ID_AAC;
    const double whole = comp.duration();
    if (!std::isfinite(options.start) || !std::isfinite(options.end))
        return fail(QStringLiteral("Invalid export range"));
    s.start = std::clamp(options.start, 0.0, whole);
    const double stop = options.end > options.start ? std::min(options.end, whole) : whole;
    const double duration = stop - s.start;
    if (s.width < 16 || s.height < 16 || s.width > 8192 || s.height > 8192 || !(fps > 0 && fps <= 240))
        return fail(QStringLiteral("Unsupported size or frame rate"));
    if (!(duration > 0))
        return fail(QStringLiteral("The timeline is empty"));
    s.rate = av_d2q(fps, 1001000);
    s.frames = std::max<int64_t>(1, int64_t(std::ceil(duration * av_q2d(s.rate) - 1e-3)));
    s.bitrate = options.videoBitrate > 0
        ? options.videoBitrate
        : int(std::clamp(double(s.width) * s.height * fps * 0.14, 1.0e6, 80.0e6));
    TemporaryFile temporary;
    temporary.path = destination.absoluteDir().filePath(
        QStringLiteral(".moga-export-%1.%2")
            .arg(QRandomGenerator::global()->generate64(), 16, 16, QLatin1Char('0'))
            .arg(suffix.isEmpty() ? QStringLiteral("mp4") : suffix));

    static const char *const h264[] = {"h264_videotoolbox", "h264_nvenc", "h264_mf", "libx264", "mpeg4"};
    static const char *const prores[] = {"prores_ks", "prores"};
    const char *const *encoders = s.prores ? prores : h264;
    size_t count = s.alpha ? 1 : (s.prores ? std::size(prores) : std::size(h264));

    // An encoder can be built in yet unusable on this machine: move on to the next one.
    // The caller sees progress that never goes back, also across a retry.
    double reached = 0;
    std::function<bool(double)> report;
    if (progress)
        report = [&](double value) {
            reached = std::max(reached, value);
            return progress(reached);
        };
    Result result = Result::EncoderFailed;
    if (!s.video) {
        result = writeMovie(project, s, nullptr, temporary.path, report, error);
        count = 0;
    }
    for (size_t i = 0; i < count && result == Result::EncoderFailed; ++i) {
        if (!avcodec_find_encoder_by_name(encoders[i]))
            continue;
        result = writeMovie(project, s, encoders[i], temporary.path, report, error);
    }
    if (result != Result::Done) {
        if (error && error->isEmpty())
            *error = QStringLiteral("No usable video encoder");
        return false;
    }

    std::error_code code;
    std::filesystem::rename(nativePath(temporary.path), nativePath(destination.absoluteFilePath()), code);
    if (code)
        return fail(QStringLiteral("Cannot replace the destination: %1").arg(QString::fromStdString(code.message())));
    temporary.path.clear();
    if (error)
        error->clear();
    return true;
}

} // namespace moga
