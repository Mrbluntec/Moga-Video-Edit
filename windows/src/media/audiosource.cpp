#include "audiosource.h"

#include "mixer.h"

#include <algorithm>
#include <cmath>

namespace moga {
namespace {

constexpr int64_t kRate = AudioMixer::kSampleRate;

} // namespace

bool AudioSource::open(const QString &path)
{
    m_input = ff::openInput(path, nullptr);
    if (!m_input)
        return false;
    const int index = ff::findStream(m_input.get(), AVMEDIA_TYPE_AUDIO);
    if (index < 0)
        return false;
    for (unsigned i = 0; i < m_input->nb_streams; ++i)
        if (int(i) != index)
            m_input->streams[i]->discard = AVDISCARD_ALL;
    m_stream = m_input->streams[index];
    m_codec = ff::openDecoder(m_stream);
    m_packet.reset(av_packet_alloc());
    m_frame.reset(av_frame_alloc());
    m_start = ff::fileStart(m_input.get());
    return m_codec && m_packet && m_frame;
}

void AudioSource::seek(int64_t position)
{
    const double seconds = std::max<int64_t>(0, position) / double(kRate) + m_start;
    const int64_t target = int64_t(std::floor(seconds / av_q2d(m_stream->time_base)));
    if (av_seek_frame(m_input.get(), m_stream->index, target, AVSEEK_FLAG_BACKWARD) < 0)
        av_seek_frame(m_input.get(), -1, 0, AVSEEK_FLAG_BACKWARD);
    avcodec_flush_buffers(m_codec.get());
    m_swr.reset();
    m_buffer.clear();
    m_first = std::max<int64_t>(0, position);
    m_fromStart = position <= 0;
    m_positioned = false;
    m_eof = false;
}

bool AudioSource::decodeNext()
{
    bool draining = false;
    for (;;) {
        const int rc = avcodec_receive_frame(m_codec.get(), m_frame.get());
        if (rc == 0)
            break;
        if (rc != AVERROR(EAGAIN) || draining)
            return false;
        if (av_read_frame(m_input.get(), m_packet.get()) < 0) {
            draining = true;
            avcodec_send_packet(m_codec.get(), nullptr);
            continue;
        }
        if (m_packet->stream_index == m_stream->index)
            avcodec_send_packet(m_codec.get(), m_packet.get());
        av_packet_unref(m_packet.get());
    }

    if (!m_swr) {
        AVChannelLayout stereo{}, input{};
        av_channel_layout_default(&stereo, 2);
        if (m_frame->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC)
            av_channel_layout_default(&input, m_frame->ch_layout.nb_channels);
        else
            av_channel_layout_copy(&input, &m_frame->ch_layout);
        SwrContext *raw = nullptr;
        const int rc = swr_alloc_set_opts2(&raw, &stereo, AV_SAMPLE_FMT_FLT, int(kRate), &input,
                                           AVSampleFormat(m_frame->format), m_frame->sample_rate, 0, nullptr);
        av_channel_layout_uninit(&input);
        m_swr.reset(raw);
        if (rc < 0 || swr_init(m_swr.get()) < 0) {
            m_swr.reset();
            return false;
        }
    }

    const int64_t pts = m_frame->best_effort_timestamp;
    int64_t position = m_first + int64_t(m_buffer.size() / 2);
    if (pts != AV_NOPTS_VALUE) {
        const double seconds = double(pts) * av_q2d(m_stream->time_base) - m_start;
        position = std::llround(seconds * kRate) - swr_get_delay(m_swr.get(), kRate);
    }
    if (!m_positioned) {
        m_first = position;
        m_positioned = true;
    } else {
        // Keep real gaps in the file; ignore timestamp jitter.
        const int64_t gap = position - (m_first + int64_t(m_buffer.size() / 2));
        if (gap > kRate / 20 && gap < kRate * 30)
            m_buffer.resize(m_buffer.size() + size_t(gap) * 2, 0.f);
    }

    const int capacity = swr_get_out_samples(m_swr.get(), m_frame->nb_samples);
    if (capacity > 0) {
        const size_t old = m_buffer.size();
        m_buffer.resize(old + size_t(capacity) * 2);
        uint8_t *out = reinterpret_cast<uint8_t *>(m_buffer.data() + old);
        const int got = swr_convert(m_swr.get(), &out, capacity,
                                    const_cast<const uint8_t **>(m_frame->extended_data), m_frame->nb_samples);
        m_buffer.resize(old + size_t(std::max(0, got)) * 2);
    }
    av_frame_unref(m_frame.get());
    return true;
}

void AudioSource::read(int64_t first, int64_t count, float *interleaved)
{
    std::fill(interleaved, interleaved + count * 2, 0.f);
    const int64_t end = first + count;
    if (end <= 0 || count <= 0)
        return;
    const bool backwards = first < m_lastRead;
    m_lastRead = first;

    const int64_t buffered = m_first + int64_t(m_buffer.size() / 2);
    const bool behind = !m_fromStart && std::max<int64_t>(0, first) < m_first;
    const bool farAhead = first > buffered + kRate * 2;
    if ((!m_positioned && m_buffer.empty() && first > kRate / 2) || behind || farAhead) {
        // Playing backwards, start well before so the next blocks are already decoded.
        seek(first - (backwards ? kRate * 4 : kRate / 10));
        if (decodeNext() && m_first > std::max<int64_t>(0, first) && m_first > kRate / 10) {
            seek(0); // the container landed past the target
        }
    }
    while (!m_eof && m_first + int64_t(m_buffer.size() / 2) < end) {
        if (!decodeNext())
            m_eof = true;
        // Drop what is well behind while catching up, so a long skip does not pile up.
        const int64_t stale = first - kRate * 6 - m_first;
        if (stale > kRate && int64_t(m_buffer.size() / 2) > stale) {
            m_buffer.erase(m_buffer.begin(), m_buffer.begin() + stale * 2);
            m_first += stale;
            m_fromStart = false;
        }
    }

    const int64_t from = std::max(first, m_first);
    const int64_t to = std::min(end, m_first + int64_t(m_buffer.size() / 2));
    if (to > from)
        std::copy_n(m_buffer.begin() + (from - m_first) * 2, (to - from) * 2, interleaved + (from - first) * 2);
}

} // namespace moga
