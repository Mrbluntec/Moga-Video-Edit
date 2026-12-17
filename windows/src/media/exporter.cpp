#include "exporter.h"

#include "captions.h"
#include "ffutil.h"
#include "loudness.h"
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
    bool folder = false;
    ~TemporaryFile()
    {
        if (path.isEmpty())
            return;
        if (folder)
            QDir(path).removeRecursively();
        else
            QFile::remove(path);
    }
};

// How each codec is opened: encoders in order of preference, pixel formats with and without alpha.
struct Recipe {
    const char *id;
    std::vector<const char *> encoders;
    std::vector<AVPixelFormat> opaque, alpha;
    const char *profile = nullptr; // the encoder's "profile" option
};

const std::vector<Recipe> &recipes()
{
    static const std::vector<Recipe> list{
        {"h264", {"h264_videotoolbox", "h264_nvenc", "h264_mf", "libopenh264", "libx264", "mpeg4"},
         {AV_PIX_FMT_YUV420P, AV_PIX_FMT_NV12}, {}},
        // libkvazaar is the software fallback; it only takes sizes that are multiples of 8.
        {"hevc", {"hevc_nvenc", "hevc_amf", "hevc_qsv", "hevc_mf", "libkvazaar"}, {AV_PIX_FMT_YUV420P, AV_PIX_FMT_NV12}, {}},
        {"av1", {"libsvtav1", "libaom-av1"}, {AV_PIX_FMT_YUV420P}, {}},
        {"vp9", {"libvpx-vp9"}, {AV_PIX_FMT_YUV420P}, {AV_PIX_FMT_YUVA420P}},
        {"ffv1", {"ffv1"}, {AV_PIX_FMT_BGR0}, {AV_PIX_FMT_BGRA}},
        {"prores422hq", {"prores_ks"}, {AV_PIX_FMT_YUV422P10LE}, {}, "hq"},
        {"prores422", {"prores_ks"}, {AV_PIX_FMT_YUV422P10LE}, {}, "standard"},
        {"prores422lt", {"prores_ks"}, {AV_PIX_FMT_YUV422P10LE}, {}, "lt"},
        {"prores422proxy", {"prores_ks"}, {AV_PIX_FMT_YUV422P10LE}, {}, "proxy"},
        {"prores4444", {"prores_ks"}, {AV_PIX_FMT_YUV444P10LE}, {AV_PIX_FMT_YUVA444P10LE}, "4444"},
        {"prores4444xq", {"prores_ks"}, {AV_PIX_FMT_YUV444P10LE}, {AV_PIX_FMT_YUVA444P10LE}, "4444xq"},
        {"dnxhr_hqx", {"dnxhd"}, {AV_PIX_FMT_YUV422P10LE}, {}, "dnxhr_hqx"},
        {"dnxhr_hq", {"dnxhd"}, {AV_PIX_FMT_YUV422P}, {}, "dnxhr_hq"},
        {"dnxhr_sq", {"dnxhd"}, {AV_PIX_FMT_YUV422P}, {}, "dnxhr_sq"},
        {"qtrle", {"qtrle"}, {AV_PIX_FMT_RGB24}, {AV_PIX_FMT_ARGB}},
        {"cineform", {"cfhd"}, {AV_PIX_FMT_YUV422P10LE}, {AV_PIX_FMT_GBRAP12LE}},
        {"utvideo", {"utvideo"}, {AV_PIX_FMT_GBRP}, {AV_PIX_FMT_GBRAP}},
        {"gif", {"gif"}, {AV_PIX_FMT_RGB8}, {}}, // fixed 3-3-2 palette, dithered by swscale
        {"apng", {"apng"}, {AV_PIX_FMT_RGB24}, {AV_PIX_FMT_RGBA}},
        {"png", {"png"}, {AV_PIX_FMT_RGB24}, {AV_PIX_FMT_RGBA}},
        {"exr", {"exr"}, {AV_PIX_FMT_GBRPF32LE}, {AV_PIX_FMT_GBRAPF32LE}},
    };
    return list;
}

const Recipe *recipe(const QString &id)
{
    for (const Recipe &r : recipes())
        if (id == QLatin1String(r.id))
            return &r;
    return nullptr;
}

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
    const Recipe *codec; // null for audio only
    bool crop;
    double reframeX, reframeY;
    float gain; // linear, applied to the mixed sound
    std::optional<double> limitDB;
};

// Used for both loudness analysis and encoding. Prime the limiter with real input before emitting
// any samples, then feed its zero-padded tail so frame count and output timestamps stay unchanged.
class ExportAudio {
public:
    ExportAudio(const Project &project, const Settings &settings, int64_t total)
        : m_project(project), m_settings(settings), m_total(total)
    {
        if (settings.limitDB)
            m_limiter.emplace(*settings.limitDB);
    }

    void read(float *stereo, int count)
    {
        if (m_limiter && m_read == 0) {
            std::array<float, PeakLimiter::kLatency * 2> preroll{};
            fill(preroll.data(), PeakLimiter::kLatency);
        }
        fill(stereo, count);
    }

private:
    void fill(float *stereo, int count)
    {
        const int real = int(std::clamp<int64_t>(m_total - m_read, 0, count));
        if (real) {
            m_mixer.mix(m_project, m_settings.comp, m_settings.start + double(m_read) / AudioMixer::kSampleRate, real, stereo);
            if (m_settings.gain != 1.f)
                for (int i = 0; i < real * 2; ++i)
                    stereo[i] *= m_settings.gain;
        }
        std::fill(stereo + real * 2, stereo + count * 2, 0.f);
        m_read += count;
        if (m_limiter)
            m_limiter->process(stereo, count);
    }

    const Project &m_project;
    const Settings &m_settings;
    int64_t m_total;
    int64_t m_read = 0;
    AudioMixer m_mixer;
    std::optional<PeakLimiter> m_limiter;
};

enum class Result { Done, Cancelled, Failed, EncoderFailed };

// Sends a frame (null to flush) and writes every packet that comes out.
int encode(AVCodecContext *codec, const AVFrame *frame, AVStream *stream, AVFormatContext *output, AVPacket *packet,
           bool video = false)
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
        if (video && packet->duration <= 0)
            packet->duration = 1; // one frame: GIF and APNG need it for the last delay
        av_packet_rescale_ts(packet, codec->time_base, stream->time_base);
        rc = av_interleaved_write_frame(output, packet);
        if (rc < 0)
            return rc;
    }
}

bool isRgb(AVPixelFormat format)
{
    const AVPixFmtDescriptor *d = av_pix_fmt_desc_get(format);
    return d && (d->flags & AV_PIX_FMT_FLAG_RGB);
}

ff::CodecPtr openVideoEncoder(const char *name, const Settings &s, bool globalHeader)
{
    const AVCodec *codec = avcodec_find_encoder_by_name(name);
    if (!codec)
        return nullptr;
    const QLatin1String id(s.codec->id);
    for (const AVPixelFormat format : s.alpha ? s.codec->alpha : s.codec->opaque) {
        ff::CodecPtr context(avcodec_alloc_context3(codec));
        if (!context)
            return nullptr;
        context->width = s.width;
        context->height = s.height;
        context->pix_fmt = format;
        context->framerate = s.rate;
        context->time_base = av_inv_q(s.rate);
        context->gop_size = std::max(1, int(std::lround(av_q2d(s.rate) * 2)));
        if (!isRgb(format)) {
            context->color_primaries = AVCOL_PRI_BT709;
            context->color_trc = AVCOL_TRC_BT709;
            context->colorspace = AVCOL_SPC_BT709;
            context->color_range = AVCOL_RANGE_MPEG;
        }
        if (s.codec->profile && av_opt_set(context->priv_data, "profile", s.codec->profile, 0) < 0)
            return nullptr;
        if (id.startsWith(QLatin1String("prores4444")) && s.alpha
            && av_opt_set_int(context->priv_data, "alpha_bits", 16, 0) < 0)
            return nullptr;
        if (id == QLatin1String("h264") || id == QLatin1String("hevc") || id == QLatin1String("av1")
            || id == QLatin1String("vp9"))
            context->bit_rate = s.bitrate;
        if (id == QLatin1String("vp9")) {
            av_opt_set(context->priv_data, "deadline", "good", 0);
            av_opt_set_int(context->priv_data, "cpu-used", 4, 0);
            av_opt_set_int(context->priv_data, "row-mt", 1, 0);
            if (s.alpha)
                av_opt_set_int(context->priv_data, "auto-alt-ref", 0, 0); // required with an alpha plane
        }
        if (qstrcmp(name, "libsvtav1") == 0)
            av_opt_set_int(context->priv_data, "preset", 8, 0);
        if (qstrcmp(name, "libaom-av1") == 0) {
            av_opt_set_int(context->priv_data, "cpu-used", 6, 0);
            av_opt_set_int(context->priv_data, "row-mt", 1, 0);
        }
        if (id == QLatin1String("ffv1")) {
            context->gop_size = 1;
            av_opt_set_int(context->priv_data, "level", 3, 0);
            av_opt_set_int(context->priv_data, "slicecrc", 1, 0);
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
    const bool planarFloat = id == AV_CODEC_ID_AAC || id == AV_CODEC_ID_MP3;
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
    else if (id == AV_CODEC_ID_OPUS)
        context->bit_rate = 160000;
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
        if (video->codec_id == AV_CODEC_ID_HEVC && (qstrcmp(s.muxer, "mp4") == 0 || qstrcmp(s.muxer, "mov") == 0))
            videoStream->codecpar->codec_tag = MKTAG('h', 'v', 'c', '1'); // what QuickTime and Apple players expect
        videoStream->time_base = video->time_base;
        videoStream->avg_frame_rate = s.rate;
    }
    if (audio) {
        audioStream = avformat_new_stream(output.get(), nullptr);
        if (!audioStream || avcodec_parameters_from_context(audioStream->codecpar, audio.get()) < 0)
            return fail(QStringLiteral("Cannot create the streams"), 0);
        audioStream->time_base = audio->time_base;
    }

    if (!(output->oformat->flags & AVFMT_NOFILE)) {
        rc = avio_open(&output->pb, file.constData(), AVIO_FLAG_WRITE);
        if (rc < 0)
            return fail(QStringLiteral("Cannot write to the destination folder"), rc);
    }
    AVDictionary *muxer = nullptr;
    if (qstrcmp(s.muxer, "mp4") == 0 || qstrcmp(s.muxer, "ipod") == 0)
        av_dict_set(&muxer, "movflags", "+faststart", 0);
    if (s.codec && qstrcmp(s.codec->id, "apng") == 0)
        av_dict_set(&muxer, "plays", "0", 0); // loop forever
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
        sws.reset(sws_alloc_context());
        if (!sws)
            return fail(QStringLiteral("Out of memory"), 0);
        av_opt_set_int(sws.get(), "srcw", s.width, 0);
        av_opt_set_int(sws.get(), "srch", s.height, 0);
        av_opt_set_int(sws.get(), "src_format", AV_PIX_FMT_BGRA, 0);
        av_opt_set_int(sws.get(), "dstw", s.width, 0);
        av_opt_set_int(sws.get(), "dsth", s.height, 0);
        av_opt_set_int(sws.get(), "dst_format", video->pix_fmt, 0);
        av_opt_set_int(sws.get(), "sws_flags", SWS_BILINEAR | SWS_ACCURATE_RND, 0);
        if (video->pix_fmt == AV_PIX_FMT_RGB8)
            av_opt_set(sws.get(), "sws_dither", "ed", 0); // error diffusion over the fixed palette
        if (sws_init_context(sws.get(), nullptr, nullptr) < 0)
            return fail(QStringLiteral("Cannot convert the picture format"), 0);
        if (!isRgb(video->pix_fmt))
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
    std::vector<float> mixed(size_t(samples) * 2);
    const double fps = av_q2d(s.rate);
    const int64_t totalSamples = audio ? std::llround(double(s.frames) / fps * AudioMixer::kSampleRate) : 0;
    ExportAudio mix(project, s, totalSamples);
    int64_t written = 0;

    const auto writeSound = [&](int64_t until) -> int {
        while (written < until) {
            const int count = int(std::min<int64_t>(samples, totalSamples - written));
            mix.read(mixed.data(), count);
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
            QSize size(s.width, s.height);
            if (s.crop) { // render the whole picture big enough to cover the output, then keep a window of it
                const Composition comp = project.view(s.comp);
                const double scale = std::max(double(s.width) / comp.width, double(s.height) / comp.height);
                size = QSize(std::max(s.width, int(std::lround(comp.width * scale))),
                             std::max(s.height, int(std::lround(comp.height * scale))));
            }
            QImage image = renderer.render(project, s.comp, s.start + double(n) / fps, size, s.alpha)
                               .convertToFormat(QImage::Format_ARGB32);
            if (s.crop && !image.isNull()) {
                const int x = std::clamp(int(std::lround(s.reframeX * size.width() - s.width / 2.0)), 0, size.width() - s.width);
                const int y = std::clamp(int(std::lround(s.reframeY * size.height() - s.height / 2.0)), 0, size.height() - s.height);
                image = image.copy(x, y, s.width, s.height);
            }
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
            rc = encode(video.get(), picture.get(), videoStream, output.get(), packet.get(), true);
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
        rc = encode(video.get(), nullptr, videoStream, output.get(), packet.get(), true);
        if (rc < 0)
            return fail(QStringLiteral("Video encoding failed"), rc,
                        s.frames < 30 ? Result::EncoderFailed : Result::Failed);
    }
    rc = audio ? encode(audio.get(), nullptr, audioStream, output.get(), packet.get()) : 0;
    if (rc >= 0)
        rc = av_write_trailer(output.get());
    if (rc >= 0 && output->pb)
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

// The container named by a file suffix or a sequence "format".
const char *muxerFor(const QString &format)
{
    if (format.endsWith(QLatin1String("_sequence")))
        return "image2";
    if (format == QLatin1String("mkv"))
        return "matroska";
    if (format == QLatin1String("m4a"))
        return "ipod";
    for (const char *name : {"mov", "webm", "gif", "apng", "wav", "flac", "mp3"})
        if (format == QLatin1String(name))
            return name;
    return "mp4";
}

bool isAudioFormat(const QString &f)
{
    return f == QLatin1String("wav") || f == QLatin1String("m4a") || f == QLatin1String("flac") || f == QLatin1String("mp3");
}

AVCodecID soundFor(const QString &format, const QString &codec)
{
    if (format == QLatin1String("mp3"))
        return AV_CODEC_ID_MP3;
    if (format == QLatin1String("flac"))
        return AV_CODEC_ID_FLAC;
    if (format == QLatin1String("wav"))
        return AV_CODEC_ID_PCM_S16LE;
    if (format == QLatin1String("webm") || (format == QLatin1String("mkv") && codec == QLatin1String("vp9")))
        return AV_CODEC_ID_OPUS;
    if (format == QLatin1String("mov") || format == QLatin1String("mkv"))
        return codec == QLatin1String("h264") || codec == QLatin1String("hevc") || codec == QLatin1String("av1")
            ? AV_CODEC_ID_AAC : AV_CODEC_ID_PCM_S16LE;
    return AV_CODEC_ID_AAC;
}

} // namespace

const QVector<ExportCodec> &exportCodecs()
{
    static const QVector<ExportCodec> available = [] {
        const QStringList mov{"mov"};
        const QVector<ExportCodec> all{
            {"h264", "H.264", {"mp4", "mov", "mkv"}, false, true, false},
            {"hevc", "HEVC (H.265)", {"mp4", "mov", "mkv"}, false, true, false},
            {"vp9", "VP9", {"webm", "mkv"}, true, true, false},
            {"av1", "AV1", {"mp4", "mkv", "webm"}, false, true, false},
            {"prores422hq", "ProRes 422 HQ", mov, false, true, true},
            {"prores4444", "ProRes 4444", mov, true, true, true},
            {"prores4444xq", "ProRes 4444 XQ", mov, true, true, true},
            {"prores422", "ProRes 422", mov, false, true, true},
            {"prores422lt", "ProRes 422 LT", mov, false, true, true},
            {"prores422proxy", "ProRes 422 Proxy", mov, false, true, true},
            {"dnxhr_hqx", "Avid DNxHR HQX (10-bit)", mov, false, true, true},
            {"dnxhr_hq", "Avid DNxHR HQ", mov, false, true, true},
            {"dnxhr_sq", "Avid DNxHR SQ", mov, false, true, true},
            {"qtrle", "QuickTime Animation (RLE)", mov, true, true, true},
            {"cineform", "GoPro CineForm HD", mov, true, true, true},
            {"utvideo", "Ut Video (lossless)", mov, true, true, true},
            {"ffv1", "FFV1 (lossless)", {"mkv", "mov"}, true, true, true},
            {"gif", "GIF, 256 colors", {"gif"}, false, true, true},
            {"apng", "Animated PNG", {"apng"}, true, true, true},
            {"png", "PNG", {"png_sequence"}, true, true, true},
            {"exr", "OpenEXR", {"exr_sequence"}, true, true, true},
        };
        QVector<ExportCodec> usable;
        for (const ExportCodec &codec : all) {
            Settings s{};
            s.width = 640;
            s.height = 360;
            s.rate = {30, 1};
            s.bitrate = 2000000;
            s.codec = recipe(QLatin1String(codec.id));
            for (const char *name : s.codec->encoders)
                if (openVideoEncoder(name, s, false)) {
                    usable << codec;
                    break;
                }
        }
        return usable;
    }();
    return available;
}

QStringList codecsFor(const QString &format)
{
    QStringList ids;
    for (const ExportCodec &c : exportCodecs())
        if (c.formats.contains(format))
            ids << QLatin1String(c.id);
    return ids;
}

QStringList exportFormats()
{
    QStringList list;
    for (const char *f : {"mp4", "mov", "mkv", "webm", "gif", "apng", "png_sequence", "exr_sequence"})
        if (!codecsFor(QLatin1String(f)).isEmpty())
            list << QLatin1String(f);
    list << QStringLiteral("wav") << QStringLiteral("m4a");
    if (avcodec_find_encoder(AV_CODEC_ID_MP3))
        list << QStringLiteral("mp3");
    list << QStringLiteral("flac");
    return list;
}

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
    if (destination.isDir() && !options.sequence)
        return fail(QStringLiteral("The destination is a folder"));
    const QString canonical = destination.canonicalFilePath();
    if (!canonical.isEmpty())
        for (const MediaAsset &asset : project.assets)
            if (!asset.resolvedPath.isEmpty() && QFileInfo(asset.resolvedPath).canonicalFilePath() == canonical)
                return fail(QStringLiteral("The destination is one of the project's source files"));

    const QString srt = options.sequence ? destination.absoluteFilePath() + QStringLiteral(".srt")
                                         : destination.absoluteDir().filePath(destination.completeBaseName() + QStringLiteral(".srt"));
    if (options.captions && !options.overwriteCaptions && QFileInfo::exists(srt))
        return fail(QStringLiteral("%1 already exists: captions would replace it").arg(QFileInfo(srt).fileName()));

    Settings s{};
    s.comp = compId;
    s.width = (options.width > 0 ? options.width : comp.width) & ~1;
    s.height = (options.height > 0 ? options.height : comp.height) & ~1;
    const double fps = options.fps > 0 ? options.fps : comp.fps;
    QString codec = options.codec.toLower();
    const QString suffix = destination.suffix().toLower();
    QString format = options.sequence ? (codec == QLatin1String("exr") ? QStringLiteral("exr_sequence")
                                                                       : QStringLiteral("png_sequence"))
                                      : suffix;
    const bool audioOnly = isAudioFormat(format);
    s.video = !audioOnly;
    s.alpha = options.alpha;
    s.gain = 1.f;
    s.crop = options.crop;
    s.reframeX = std::clamp(options.reframeX, 0.0, 1.0);
    s.reframeY = std::clamp(options.reframeY, 0.0, 1.0);
    if (!options.sequence && !audioOnly
        && !QStringList{"mov", "mkv", "webm", "gif", "apng"}.contains(format))
        format = QStringLiteral("mp4");
    if (s.video) {
        const QStringList fit = codecsFor(format);
        if (codec.isEmpty()) {
            // MOV defaults to ProRes: 4444 when it has to carry alpha, else 422 HQ.
            codec = format == QLatin1String("mov") && s.alpha ? QStringLiteral("prores4444") : fit.value(0);
        } else if (!fit.contains(codec)) {
            return fail(QStringLiteral("The %1 codec does not fit a .%2 file (or this computer cannot encode it).")
                            .arg(codec, suffix));
        }
        s.codec = recipe(codec);
        if (!s.codec)
            return fail(QStringLiteral("No usable video encoder"));
    }
    if (s.alpha && (!s.video || s.codec->alpha.empty()))
        return fail(QStringLiteral("Alpha needs ProRes 4444, QuickTime Animation, CineForm or Ut Video (MOV), "
                                   "FFV1 (MKV, MOV), VP9 (WebM), APNG or an image sequence."));
    s.muxer = muxerFor(format);
    const bool silent = options.sequence || format == QLatin1String("gif") || format == QLatin1String("apng");
    s.sound = silent || (!options.audio && s.video) ? AV_CODEC_ID_NONE : soundFor(format, codec);
    if (options.loudness != 0 && !(options.loudness >= -70 && options.loudness <= -5))
        return fail(QStringLiteral("The loudness target must be between -70 and -5 LUFS."));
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
    if (codec.startsWith(QLatin1String("dnxhr")) && (s.width < 256 || s.height < 120))
        return fail(QStringLiteral("DNxHR needs at least 256 x 120 pixels."));
    s.rate = av_d2q(fps, 1001000);
    s.frames = std::max<int64_t>(1, int64_t(std::ceil(duration * av_q2d(s.rate) - 1e-3)));
    s.bitrate = options.videoBitrate > 0
        ? options.videoBitrate
        : int(std::clamp(double(s.width) * s.height * fps * 0.14, 1.0e6, 80.0e6));
    if (codec == QLatin1String("hevc") || codec == QLatin1String("av1"))
        s.bitrate = int(s.bitrate * 0.62); // the same picture in fewer bits, as the Mac counts it
    TemporaryFile temporary;
    const QString hidden = QStringLiteral(".moga-export-%1")
                               .arg(QRandomGenerator::global()->generate64(), 16, 16, QLatin1Char('0'));
    QString outFile; // what the muxer is given
    if (options.sequence) {
        if (!QDir().mkpath(destination.absolutePath()))
            return fail(QStringLiteral("Cannot create the destination folder"));
        temporary.path = destination.absoluteDir().filePath(hidden);
        temporary.folder = true;
        if (!QDir().mkdir(temporary.path))
            return fail(QStringLiteral("Cannot write to the destination folder"));
        // image2 reads '%' as a pattern: a literal one in the name must be doubled.
        QString name = destination.fileName();
        name.replace(QLatin1Char('%'), QStringLiteral("%%"));
        outFile = QDir(temporary.path).filePath(name + QStringLiteral("_%05d.") + codec);
    } else {
        temporary.path = destination.absoluteDir().filePath(hidden + QLatin1Char('.') + (suffix.isEmpty() ? QStringLiteral("mp4") : suffix));
        outFile = temporary.path;
    }

    // An encoder can be built in yet unusable on this machine: move on to the next one.
    // The caller sees progress that never goes back, also across a retry.
    double reached = 0;
    std::function<bool(double)> report;
    if (progress)
        report = [&](double value) {
            reached = std::max(reached, value);
            return progress(reached);
        };
    // Loudness: measure the whole mix first (the first tenth of the progress), then export with the gain.
    double base = 0;
    if (options.loudness < 0 && s.sound != AV_CODEC_ID_NONE) {
        base = 0.1;
        const int64_t total = std::llround(double(s.frames) / av_q2d(s.rate) * AudioMixer::kSampleRate);
        std::vector<float> block(size_t(4800) * 2);
        const auto measure = [&](int pass) -> std::optional<LoudnessMeter> {
            ExportAudio mix(project, s, total);
            LoudnessMeter meter;
            for (int64_t at = 0; at < total;) {
                if (report && !report(0.02 * (pass + double(at) / double(total))))
                    return std::nullopt;
                const int n = int(std::min<int64_t>(4800, total - at));
                mix.read(block.data(), n);
                meter.push(block.data(), n);
                at += n;
            }
            return meter;
        };
        const auto first = measure(0);
        if (!first)
            return fail(QStringLiteral("Export cancelled"));
        const double measured = first->integrated();
        double normalized = measured;
        double gainDB = 0;
        if (std::isfinite(measured)) {
            gainDB = std::min(options.loudness - measured, 40.0);
            s.gain = float(std::pow(10.0, gainDB / 20.0));
            normalized = measured + gainDB;
            constexpr double ceiling = -1.0;
            if (s.gain * first->truePeak() > std::pow(10.0, ceiling / 20.0)) {
                s.limitDB = ceiling;
                for (int pass = 1; pass <= 4; ++pass) {
                    const auto limited = measure(pass);
                    if (!limited)
                        return fail(QStringLiteral("Export cancelled"));
                    normalized = limited->integrated();
                    const double shortfall = options.loudness - normalized;
                    const double nextGain = std::min(gainDB + shortfall, 40.0);
                    if (pass == 4 || !std::isfinite(normalized) || std::abs(shortfall) < 0.1 || gainDB == nextGain)
                        break;
                    gainDB = nextGain;
                    s.gain = float(std::pow(10.0, gainDB / 20.0));
                }
            }
        }
        if (options.report)
            *options.report = {measured, gainDB, normalized, s.limitDB.has_value()};
    }
    const std::function<bool(double)> scaled = report ? std::function<bool(double)>([&](double v) {
        return report(base + (1 - base) * v);
    }) : nullptr;

    Result result = Result::EncoderFailed;
    if (!s.video) {
        result = writeMovie(project, s, nullptr, outFile, scaled, error);
    } else {
        for (const char *encoder : s.codec->encoders) {
            if (!avcodec_find_encoder_by_name(encoder))
                continue;
            result = writeMovie(project, s, encoder, outFile, scaled, error);
            if (result != Result::EncoderFailed)
                break;
        }
    }
    if (result != Result::Done) {
        if (error && error->isEmpty())
            *error = QStringLiteral("No usable video encoder");
        return false;
    }

    std::error_code code;
    QString aside;
    if (options.sequence) {
        // Replace only an earlier sequence of the same name; anything else in the folder is not ours.
        const QDir old(destination.absoluteFilePath());
        if (old.exists()) {
            const QString prefix = destination.fileName() + QLatin1Char('_');
            for (const QFileInfo &f : old.entryInfoList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden)) {
                const QString n = f.fileName();
                // Only <name>_<digits>.<png|exr>, the files an earlier export of this sequence wrote.
                const QStringView number = n.size() > prefix.size() + 4
                    ? QStringView(n).mid(prefix.size(), n.size() - prefix.size() - 4) : QStringView();
                const bool digits = !number.isEmpty()
                    && std::all_of(number.begin(), number.end(), [](QChar c) { return c.isDigit(); });
                if (!f.isFile() || !n.startsWith(prefix) || !n.endsWith(QLatin1Char('.') + codec) || !digits)
                    return fail(QStringLiteral("The destination folder already has other files in it"));
            }
            // Set the old sequence aside instead of deleting it: it is removed only once the new one is in place.
            aside = destination.absoluteFilePath() + QStringLiteral(".moga-old");
            QDir(aside).removeRecursively();
            std::filesystem::rename(nativePath(destination.absoluteFilePath()), nativePath(aside), code);
            if (code) {
                aside.clear();
                return fail(QStringLiteral("Cannot replace the destination: %1").arg(QString::fromStdString(code.message())));
            }
        }
    }
    std::filesystem::rename(nativePath(temporary.path), nativePath(destination.absoluteFilePath()), code);
    if (code) {
        const std::string why = code.message();
        if (!aside.isEmpty())
            std::filesystem::rename(nativePath(aside), nativePath(destination.absoluteFilePath()), code);
        return fail(QStringLiteral("Cannot replace the destination: %1").arg(QString::fromStdString(why)));
    }
    temporary.path.clear();
    if (!aside.isEmpty())
        QDir(aside).removeRecursively();
    if (options.captions) {
        if (QString::compare(srt, destination.absoluteFilePath(), Qt::CaseInsensitive) == 0)
            return fail(QStringLiteral("The file was exported but its captions would overwrite it: name it other than .srt"));
        QString why;
        if (!captionsSrt(project, compId, s.start, s.start + duration).isEmpty()
            && !exportCaptions(project, compId, srt, s.start, s.start + duration, &why, true))
            return fail(QStringLiteral("The file was exported but its captions were not: %1").arg(why));
    }
    if (error)
        error->clear();
    return true;
}

} // namespace moga
