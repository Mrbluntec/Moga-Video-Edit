#include "probe.h"

#include "ffutil.h"

#include <cmath>
#include <cstring>

namespace moga {

std::optional<MediaInfo> probeMedia(const QString &path, QString *error)
{
    ff::InputPtr input = ff::openInput(path, error);
    if (!input)
        return std::nullopt;
    const int video = ff::findStream(input.get(), AVMEDIA_TYPE_VIDEO);
    const int audio = ff::findStream(input.get(), AVMEDIA_TYPE_AUDIO);

    MediaInfo info;
    info.hasAudio = audio >= 0;
    if (input->duration != AV_NOPTS_VALUE)
        info.duration = double(input->duration) / AV_TIME_BASE;

    if (video >= 0) {
        AVStream *stream = input->streams[video];
        info.width = stream->codecpar->width;
        info.height = stream->codecpar->height;
        const AVRational sar = av_guess_sample_aspect_ratio(input.get(), stream, nullptr);
        if (sar.num > 0 && sar.den > 0)
            info.width = int(std::lround(info.width * av_q2d(sar)));
        if (ff::displayRotation(stream) % 180 != 0)
            std::swap(info.width, info.height);
        const AVRational rate = av_guess_frame_rate(input.get(), stream, nullptr);
        if (rate.num > 0 && rate.den > 0)
            info.fps = av_q2d(rate);

        const char *format = input->iformat->name;
        const size_t length = std::strlen(format);
        const bool still = std::strcmp(format, "image2") == 0
            || (length > 5 && std::strcmp(format + length - 5, "_pipe") == 0);
        if (info.width <= 0 || info.height <= 0) {
            if (error)
                *error = QStringLiteral("%1 has no usable picture").arg(path);
            return std::nullopt;
        }
        info.kind = still ? QStringLiteral("image") : QStringLiteral("video");
        if (still) {
            info.duration = 0;
            info.fps = 0;
            info.hasAudio = false;
        }
        return info;
    }
    if (audio >= 0) {
        info.kind = QStringLiteral("audio");
        return info;
    }
    if (error)
        *error = QStringLiteral("%1 has neither picture nor sound").arg(path);
    return std::nullopt;
}

} // namespace moga
