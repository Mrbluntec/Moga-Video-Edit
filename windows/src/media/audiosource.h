#pragma once

#include "ffutil.h"

#include <cstdint>
#include <vector>

namespace moga {

// A file's sound as 48 kHz stereo float, read by sample position.
class AudioSource {
public:
    bool open(const QString &path);
    // Writes `count` stereo samples from position `first`; silence where the file has none.
    void read(int64_t first, int64_t count, float *interleaved);

private:
    bool decodeNext();
    void seek(int64_t position);

    ff::InputPtr m_input;
    ff::CodecPtr m_codec;
    ff::PacketPtr m_packet;
    ff::FramePtr m_frame;
    ff::SwrPtr m_swr;
    AVStream *m_stream = nullptr;
    double m_start = 0;
    std::vector<float> m_buffer;
    int64_t m_first = 0; // position of the first buffered sample
    int64_t m_lastRead = 0;
    bool m_positioned = false;
    bool m_fromStart = true; // the buffer reaches back to the start of the stream
    bool m_eof = false;
};

} // namespace moga
