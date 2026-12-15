#include "player.h"

#include "mixer.h"
#include "renderer.h"

#include <QAudioDevice>
#include <QAudioFormat>
#include <QAudioSink>
#include <QMediaDevices>

#include <algorithm>
#include <cmath>
#include <vector>

using namespace moga;

// ---------------------------------------------------------------------------------------------
// Preview

struct PreviewWorker::Impl {
    std::unique_ptr<FrameRenderer> renderer;
};

PreviewWorker::PreviewWorker() : d(std::make_unique<Impl>()) {}
PreviewWorker::~PreviewWorker() = default;

void PreviewWorker::post(Request request)
{
    const std::lock_guard lock(m_mutex);
    m_pending = std::move(request);
    if (m_scheduled)
        return;
    m_scheduled = true;
    QMetaObject::invokeMethod(this, [this] { process(); }, Qt::QueuedConnection);
}

void PreviewWorker::process()
{
    std::optional<Request> request;
    {
        const std::lock_guard lock(m_mutex);
        request.swap(m_pending);
        m_scheduled = false;
    }
    if (!request || !request->project)
        return;
    if (!d->renderer)
        d->renderer = std::make_unique<FrameRenderer>();
    const QImage frame = d->renderer->render(*request->project, request->compId, request->time, request->size, request->transparent);
    if (!frame.isNull())
        emit rendered(frame, request->time);
}

// ---------------------------------------------------------------------------------------------
// Sound

namespace {
constexpr int kRate = AudioMixer::kSampleRate;
} // namespace

struct AudioWorker::Impl {
    std::unique_ptr<AudioMixer> mixer;
    std::unique_ptr<QAudioSink> sink;
    std::unique_ptr<QTimer> timer;
    QIODevice *io = nullptr;
    ProjectSnapshot project;
    QString compId;
    double origin = 0;
    qint64 written = 0; // sample frames handed to the sink
    int bytesPerFrame = 8;
    bool int16 = false;
    std::vector<float> mix;
    std::vector<qint16> pcm;
};

AudioWorker::AudioWorker() : d(std::make_unique<Impl>()) {}
AudioWorker::~AudioWorker() = default;

void AudioWorker::start(const ProjectSnapshot &project, const QString &compId, double time, quint64 serial,
                        float volume)
{
    stop();
    const QAudioDevice device = QMediaDevices::defaultAudioOutput();
    if (device.isNull())
        return;
    QAudioFormat format;
    format.setSampleRate(kRate);
    format.setChannelCount(2);
    format.setSampleFormat(QAudioFormat::Float);
    d->int16 = !device.isFormatSupported(format);
    if (d->int16)
        format.setSampleFormat(QAudioFormat::Int16);
    d->bytesPerFrame = format.bytesPerFrame();
    d->sink = std::make_unique<QAudioSink>(device, format);
    d->sink->setBufferSize(format.bytesForDuration(120'000));
    d->sink->setVolume(volume);
    d->io = d->sink->start();
    if (!d->io) {
        d->sink.reset();
        return;
    }
    if (!d->mixer)
        d->mixer = std::make_unique<AudioMixer>();
    d->project = project;
    d->compId = compId;
    d->origin = time;
    d->written = 0;
    m_clock = -1;
    m_serial = serial;
    if (!d->timer) {
        d->timer = std::make_unique<QTimer>();
        d->timer->setTimerType(Qt::PreciseTimer);
        connect(d->timer.get(), &QTimer::timeout, this, &AudioWorker::feed);
    }
    feed();
    d->timer->start(5);
}

void AudioWorker::update(const ProjectSnapshot &project, const QString &compId)
{
    d->project = project;
    d->compId = compId;
}

void AudioWorker::stop()
{
    if (d->timer)
        d->timer->stop();
    if (d->sink) {
        d->sink->stop();
        d->sink.reset();
    }
    d->io = nullptr;
    d->project.reset();
    m_clock = -1;
}

void AudioWorker::feed()
{
    if (!d->sink || !d->io || !d->project)
        return;
    const qint64 frames = std::min<qint64>(d->sink->bytesFree() / d->bytesPerFrame, kRate / 5);
    if (frames > 0) {
        d->mix.assign(std::size_t(frames) * 2, 0.f);
        d->mixer->mix(*d->project, d->compId, d->origin + double(d->written) / kRate, int(frames), d->mix.data());
        const char *bytes = reinterpret_cast<const char *>(d->mix.data());
        if (d->int16) {
            d->pcm.resize(d->mix.size());
            for (std::size_t i = 0; i < d->mix.size(); ++i)
                d->pcm[i] = qint16(std::lround(std::clamp(d->mix[i], -1.f, 1.f) * 32767.f));
            bytes = reinterpret_cast<const char *>(d->pcm.data());
        }
        const qint64 sent = d->io->write(bytes, frames * d->bytesPerFrame);
        if (sent > 0)
            d->written += sent / d->bytesPerFrame;
    }
    const qint64 queued = std::max<qint64>(0, d->sink->bufferSize() - d->sink->bytesFree()) / d->bytesPerFrame;
    m_clock = d->origin + double(std::max<qint64>(0, d->written - queued)) / kRate;
}

double AudioWorker::clock(quint64 serial) const
{
    return m_serial == serial ? m_clock.load() : -1;
}

// ---------------------------------------------------------------------------------------------
// Transport

Player::Player(QObject *parent) : QObject(parent)
{
    m_video = new PreviewWorker;
    m_video->moveToThread(&m_videoThread);
    connect(&m_videoThread, &QThread::finished, m_video, &QObject::deleteLater);
    connect(m_video, &PreviewWorker::rendered, this, &Player::frameReady);
    m_videoThread.start();

    m_audio = new AudioWorker;
    m_audio->moveToThread(&m_audioThread);
    connect(&m_audioThread, &QThread::finished, m_audio, &QObject::deleteLater);
    m_audioThread.start(QThread::HighPriority);

    m_timer.setTimerType(Qt::PreciseTimer);
    connect(&m_timer, &QTimer::timeout, this, &Player::tick);
}

Player::~Player()
{
    m_timer.stop();
    AudioWorker *audio = m_audio;
    QMetaObject::invokeMethod(audio, [audio] { audio->stop(); }, Qt::BlockingQueuedConnection);
    m_audioThread.quit();
    m_videoThread.quit();
    m_audioThread.wait();
    m_videoThread.wait();
}

void Player::setSource(ProjectSnapshot project, const QString &compId, double fps, double duration)
{
    m_project = std::move(project);
    m_compId = compId;
    m_fps = fps > 0 ? fps : 30;
    m_duration = duration;
    if (!m_playing)
        return;
    AudioWorker *audio = m_audio;
    QMetaObject::invokeMethod(audio, [audio, p = m_project, c = m_compId] { audio->update(p, c); });
}

void Player::requestFrame(double time, QSize size)
{
    if (m_project && !size.isEmpty())
        m_video->post({m_project, m_compId, time, size, m_transparent});
}

void Player::play(double from, double rate)
{
    pause();
    if (!m_project || rate == 0 || m_duration <= 0)
        return;
    m_rate = rate;
    m_origin = m_position = from;
    m_playing = true;
    ++m_serial;
    m_audioDriven = false;
    if (rate == 1) {
        AudioWorker *audio = m_audio;
        QMetaObject::invokeMethod(audio, [audio, p = m_project, c = m_compId, from, serial = m_serial,
                                          volume = m_volume] { audio->start(p, c, from, serial, volume); });
    }
    m_wall.start();
    m_stall.start();
    m_timer.start(std::max(4, int(500 / m_fps)));
}

void Player::pause()
{
    if (!m_playing)
        return;
    m_playing = false;
    m_timer.stop();
    AudioWorker *audio = m_audio;
    QMetaObject::invokeMethod(audio, [audio] { audio->stop(); });
}

void Player::tick()
{
    const double wall = m_origin + m_rate * double(m_wall.elapsed()) / 1000.0;
    double time = wall;
    if (m_rate == 1) {
        const double heard = m_audio->clock(m_serial);
        if (heard > m_position) {
            time = heard;
            m_audioDriven = true;
            m_stall.restart();
        } else if (m_stall.elapsed() < 500) {
            return; // waiting for the device: the sound leads
        } else {
            // No device, or it stopped consuming: carry on by the system clock from here.
            if (m_audioDriven) {
                m_origin = m_position - double(m_wall.elapsed()) / 1000.0;
                m_audioDriven = false;
            }
            time = std::max(m_position, m_origin + double(m_wall.elapsed()) / 1000.0);
        }
    }
    const bool ended = m_rate > 0 ? time >= m_duration : time <= 0;
    m_position = std::clamp(time, 0.0, m_duration);
    if (ended) {
        const double at = m_position;
        pause();
        emit reachedEnd(at);
    } else {
        emit positionChanged(m_position);
    }
}
