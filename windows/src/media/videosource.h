#pragma once

#include "ffutil.h"

#include <QImage>
#include <QSize>

#include <deque>

namespace moga {

// One open video decoder. Sequential requests decode forward without seeking; backward playback is
// served from a window of recently decoded frames.
class VideoSource {
public:
    bool open(const QString &path);
    // Picture showing `seconds` into the file, upright, scaled down towards `maxSize` (never up).
    QImage frameAt(double seconds, QSize maxSize);
    // Distance forward from the decoder's position; negative when it would have to seek.
    double reach(double seconds) const;

private:
    struct Decoded {
        double time;
        ff::FramePtr frame;
    };

    int locate(double seconds) const;
    bool decodeNext();
    void seek(double seconds);
    QImage convert(const Decoded &decoded, QSize maxSize);

    ff::InputPtr m_input;
    ff::CodecPtr m_codec;
    ff::PacketPtr m_packet;
    ff::SwsPtr m_sws;
    std::deque<Decoded> m_window;
    AVStream *m_stream = nullptr;
    double m_start = 0;
    double m_lastRequest = 0;
    int m_rotation = 0;
    bool m_backwards = false;
    bool m_eof = false;
    bool m_fromStart = true;
    QImage m_image;
    double m_imageTime = -1e18;
    QSize m_imageBox;
};

} // namespace moga
