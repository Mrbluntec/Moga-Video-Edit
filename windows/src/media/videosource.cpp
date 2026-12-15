#include "videosource.h"

#include <QTransform>

#include <algorithm>
#include <cmath>

namespace moga {
namespace {

constexpr double kEpsilon = 1e-3;
constexpr double kMaxForward = 2.0; // further ahead than this, seeking is cheaper than decoding
constexpr qint64 kBackwardBytes = 160 * 1024 * 1024;

} // namespace

bool VideoSource::open(const QString &path)
{
    m_input = ff::openInput(path, nullptr);
    if (!m_input)
        return false;
    const int index = ff::findStream(m_input.get(), AVMEDIA_TYPE_VIDEO);
    if (index < 0)
        return false;
    for (unsigned i = 0; i < m_input->nb_streams; ++i)
        if (int(i) != index)
            m_input->streams[i]->discard = AVDISCARD_ALL;
    m_stream = m_input->streams[index];
    m_codec = ff::openDecoder(m_stream);
    m_packet.reset(av_packet_alloc());
    m_start = ff::fileStart(m_input.get());
    m_rotation = ff::displayRotation(m_stream);
    return m_codec && m_packet;
}

double VideoSource::reach(double seconds) const
{
    if (m_window.empty())
        return seconds < kMaxForward ? seconds : -1;
    const double ahead = seconds - m_window.front().time;
    return seconds - m_window.back().time > kMaxForward ? -1 : ahead;
}

// Index in the window of the frame showing at `seconds`, or -1 when the window cannot tell.
int VideoSource::locate(double seconds) const
{
    if (m_window.empty())
        return -1;
    const double t = seconds + kEpsilon;
    if (t < m_window.front().time)
        return m_fromStart ? 0 : -1;
    for (int i = int(m_window.size()) - 1; i >= 0; --i)
        if (m_window[size_t(i)].time <= t)
            return i + 1 < int(m_window.size()) || m_eof ? i : -1;
    return -1;
}

bool VideoSource::decodeNext()
{
    ff::FramePtr frame(av_frame_alloc());
    bool draining = false;
    while (frame) {
        const int rc = avcodec_receive_frame(m_codec.get(), frame.get());
        if (rc == 0) {
            const int64_t pts = frame->best_effort_timestamp;
            const double time = pts == AV_NOPTS_VALUE
                ? (m_window.empty() ? 0 : m_window.back().time + 1.0 / 30)
                : double(pts) * av_q2d(m_stream->time_base) - m_start;
            const int bytes = std::max(1, av_image_get_buffer_size(AVPixelFormat(frame->format),
                                                                   frame->width, frame->height, 1));
            const size_t keep = m_backwards ? size_t(std::clamp<qint64>(kBackwardBytes / bytes, 4, 180)) : 3;
            m_window.push_back({time, std::move(frame)});
            while (m_window.size() > keep) {
                m_window.pop_front();
                m_fromStart = false;
            }
            return true;
        }
        if (rc != AVERROR(EAGAIN) || draining)
            return false;
        const int read = av_read_frame(m_input.get(), m_packet.get());
        if (read < 0) {
            draining = true;
            avcodec_send_packet(m_codec.get(), nullptr);
            continue;
        }
        if (m_packet->stream_index == m_stream->index)
            avcodec_send_packet(m_codec.get(), m_packet.get()); // a damaged packet is skipped
        av_packet_unref(m_packet.get());
    }
    return false;
}

void VideoSource::seek(double seconds)
{
    const int64_t target = int64_t(std::floor((std::max(0.0, seconds) + m_start) / av_q2d(m_stream->time_base)));
    if (av_seek_frame(m_input.get(), m_stream->index, target, AVSEEK_FLAG_BACKWARD) < 0)
        av_seek_frame(m_input.get(), -1, 0, AVSEEK_FLAG_BACKWARD);
    avcodec_flush_buffers(m_codec.get());
    m_window.clear();
    m_eof = false;
    m_fromStart = seconds <= kEpsilon;
}

QImage VideoSource::frameAt(double seconds, QSize maxSize)
{
    seconds = std::max(0.0, seconds);
    if (seconds < m_lastRequest - kEpsilon)
        m_backwards = true;
    else if (seconds > m_lastRequest + kEpsilon)
        m_backwards = false;
    m_lastRequest = seconds;

    int index = locate(seconds);
    if (index < 0) {
        const bool behind = !m_window.empty() && seconds + kEpsilon < m_window.front().time;
        const bool farAhead = seconds - (m_window.empty() ? 0 : m_window.back().time) > kMaxForward;
        if (behind || farAhead || m_eof)
            seek(seconds);
        const auto overshot = [&] {
            return !m_window.empty() && !m_fromStart && seconds + kEpsilon < m_window.front().time;
        };
        const auto advance = [&] {
            while ((index = locate(seconds)) < 0 && !overshot()) {
                if (!decodeNext()) {
                    m_eof = true;
                    index = locate(seconds);
                    break;
                }
            }
        };
        advance();
        // Some containers land past the target; start over from the beginning once.
        if (index < 0 && overshot()) {
            seek(0);
            advance();
        }
        if (index < 0 && !m_window.empty())
            index = 0;
    }
    if (index < 0)
        return {};

    const Decoded &decoded = m_window[size_t(index)];
    if (decoded.time != m_imageTime || maxSize != m_imageBox || m_image.isNull()) {
        m_image = convert(decoded, maxSize);
        m_imageTime = decoded.time;
        m_imageBox = maxSize;
    }
    return m_image;
}

QImage VideoSource::convert(const Decoded &decoded, QSize maxSize)
{
    const AVFrame *frame = decoded.frame.get();
    const AVRational sar = av_guess_sample_aspect_ratio(m_input.get(), m_stream, decoded.frame.get());
    double width = frame->width, height = frame->height;
    if (sar.num > 0 && sar.den > 0)
        width *= av_q2d(sar);
    const QSizeF box = m_rotation % 180 ? QSizeF(maxSize.height(), maxSize.width()) : QSizeF(maxSize);
    const double shrink = std::min({1.0, box.width() / width, box.height() / height});
    const int w = std::max(2, int(std::lround(width * shrink)));
    const int h = std::max(2, int(std::lround(height * shrink)));

    const AVPixFmtDescriptor *descriptor = av_pix_fmt_desc_get(AVPixelFormat(frame->format));
    const bool alpha = descriptor && (descriptor->flags & AV_PIX_FMT_FLAG_ALPHA);
    const int stride = (w * 4 + 63) & ~63;
    uchar *pixels = static_cast<uchar *>(av_malloc(size_t(stride) * size_t(h) + 64));
    if (!pixels)
        return {};
    QImage image(pixels, w, h, stride, alpha ? QImage::Format_ARGB32 : QImage::Format_RGB32, av_free, pixels);

    m_sws.reset(sws_getCachedContext(m_sws.release(), frame->width, frame->height, AVPixelFormat(frame->format),
                                     w, h, AV_PIX_FMT_BGRA, SWS_BILINEAR, nullptr, nullptr, nullptr));
    if (!m_sws)
        return {};
    int matrix = frame->height >= 720 ? SWS_CS_ITU709 : SWS_CS_ITU601;
    if (frame->colorspace == AVCOL_SPC_BT709)
        matrix = SWS_CS_ITU709;
    else if (frame->colorspace == AVCOL_SPC_BT470BG || frame->colorspace == AVCOL_SPC_SMPTE170M)
        matrix = SWS_CS_ITU601;
    else if (frame->colorspace == AVCOL_SPC_BT2020_NCL || frame->colorspace == AVCOL_SPC_BT2020_CL)
        matrix = SWS_CS_BT2020;
    sws_setColorspaceDetails(m_sws.get(), sws_getCoefficients(matrix), frame->color_range == AVCOL_RANGE_JPEG,
                             sws_getCoefficients(SWS_CS_DEFAULT), 1, 0, 1 << 16, 1 << 16);

    uint8_t *planes[4] = {pixels, nullptr, nullptr, nullptr};
    const int strides[4] = {stride, 0, 0, 0};
    sws_scale(m_sws.get(), frame->data, frame->linesize, 0, frame->height, planes, strides);

    if (alpha)
        image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
    if (m_rotation)
        image = image.transformed(QTransform().rotate(m_rotation));
    return image;
}

} // namespace moga
