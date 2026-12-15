#pragma once

// Private FFmpeg helpers of moga_media: owning pointers and error text.

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/channel_layout.h>
#include <libavutil/display.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

#include <QString>

#include <memory>

namespace moga::ff {

struct InputDeleter {
    void operator()(AVFormatContext *p) const { avformat_close_input(&p); }
};
struct CodecDeleter {
    void operator()(AVCodecContext *p) const { avcodec_free_context(&p); }
};
struct FrameDeleter {
    void operator()(AVFrame *p) const { av_frame_free(&p); }
};
struct PacketDeleter {
    void operator()(AVPacket *p) const { av_packet_free(&p); }
};
struct SwsDeleter {
    void operator()(SwsContext *p) const { sws_freeContext(p); }
};
struct SwrDeleter {
    void operator()(SwrContext *p) const { swr_free(&p); }
};

using InputPtr = std::unique_ptr<AVFormatContext, InputDeleter>;
using CodecPtr = std::unique_ptr<AVCodecContext, CodecDeleter>;
using FramePtr = std::unique_ptr<AVFrame, FrameDeleter>;
using PacketPtr = std::unique_ptr<AVPacket, PacketDeleter>;
using SwsPtr = std::unique_ptr<SwsContext, SwsDeleter>;
using SwrPtr = std::unique_ptr<SwrContext, SwrDeleter>;

inline QString errorText(int code)
{
    char buffer[AV_ERROR_MAX_STRING_SIZE] = {};
    av_strerror(code, buffer, sizeof buffer);
    return QString::fromUtf8(buffer);
}

inline InputPtr openInput(const QString &path, QString *error)
{
    AVFormatContext *raw = nullptr;
    int rc = avformat_open_input(&raw, path.toUtf8().constData(), nullptr, nullptr);
    InputPtr input(raw);
    if (rc >= 0)
        rc = avformat_find_stream_info(input.get(), nullptr);
    if (rc < 0) {
        if (error)
            *error = QStringLiteral("Cannot open %1: %2").arg(path, errorText(rc));
        return nullptr;
    }
    return input;
}

// Best stream of a type, ignoring cover art; -1 when there is none.
inline int findStream(AVFormatContext *input, AVMediaType type)
{
    const int i = av_find_best_stream(input, type, -1, -1, nullptr, 0);
    if (i < 0 || (input->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC))
        return -1;
    return i;
}

inline CodecPtr openDecoder(const AVStream *stream)
{
    const AVCodec *codec = avcodec_find_decoder(stream->codecpar->codec_id);
    // FFmpeg's own VP8/VP9 decoders drop the alpha plane; libvpx keeps it.
    if (const AVDictionaryEntry *alpha = av_dict_get(stream->metadata, "alpha_mode", nullptr, 0); alpha && alpha->value[0] == '1') {
        const char *name = stream->codecpar->codec_id == AV_CODEC_ID_VP9 ? "libvpx-vp9" : "libvpx";
        if (const AVCodec *vpx = avcodec_find_decoder_by_name(name))
            codec = vpx;
    }
    if (!codec)
        return nullptr;
    CodecPtr context(avcodec_alloc_context3(codec));
    if (!context || avcodec_parameters_to_context(context.get(), stream->codecpar) < 0)
        return nullptr;
    context->pkt_timebase = stream->time_base;
    context->thread_count = 0;
    if (avcodec_open2(context.get(), codec, nullptr) < 0)
        return nullptr;
    return context;
}

// Time zero of a file, shared by its video and audio so they stay in step.
inline double fileStart(const AVFormatContext *input)
{
    return input->start_time == AV_NOPTS_VALUE ? 0.0 : double(input->start_time) / AV_TIME_BASE;
}

// Clockwise quarter turns (in degrees) the picture needs to be shown upright.
inline int displayRotation(const AVStream *stream)
{
    const AVPacketSideData *side = av_packet_side_data_get(stream->codecpar->coded_side_data,
                                                           stream->codecpar->nb_coded_side_data,
                                                           AV_PKT_DATA_DISPLAYMATRIX);
    if (!side || side->size < 9 * sizeof(int32_t))
        return 0;
    const double angle = -av_display_rotation_get(reinterpret_cast<const int32_t *>(side->data));
    if (angle != angle)
        return 0;
    const int quarters = static_cast<int>((angle / 90.0) + (angle < 0 ? -0.5 : 0.5));
    return ((quarters % 4) + 4) % 4 * 90;
}

} // namespace moga::ff
