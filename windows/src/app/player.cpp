#include "player.h"

#include "mixer.h"
#include "renderer.h"

#include <QAudioDevice>
#include <QAudioFormat>
#include <QAudioSink>
#include <QColorSpace>
#include <QDir>
#include <QFile>
#include <QMediaDevices>
#include <QHashFunctions>
#include <QSaveFile>
#include <QStorageInfo>
#include <QTemporaryDir>

#include <algorithm>
#include <cmath>
#include <vector>

using namespace moga;

// ---------------------------------------------------------------------------------------------
// Preview

struct PreviewWorker::Impl {
    struct DiskFrame {
        QString path;
        QSize size;
        QImage::Format format;
        QColorSpace colorSpace;
        qsizetype bytes;
    };
    static constexpr qint64 diskLimit = qint64{1} << 30;
    static constexpr qint64 diskReserve = qint64{10} << 30;
    static constexpr qsizetype diskFrameLimit = 4096;

    std::unique_ptr<FrameRenderer> renderer;
    std::unique_ptr<QTemporaryDir> directory;
    QHash<double, DiskFrame> disk;
    QList<double> order;
    qint64 bytes = 0;
    quint64 generation = 0;
    quint64 fileNumber = 0;

    void useGeneration(quint64 next)
    {
        if (next == generation)
            return;
        generation = next;
        disk.clear();
        order.clear();
        bytes = 0;
        directory.reset();
    }

    bool remove(double time)
    {
        const auto entry = disk.find(time);
        if (entry == disk.end())
            return true;
        if (!QFile::remove(entry->path) && QFile::exists(entry->path))
            return false;
        bytes -= entry->bytes;
        disk.erase(entry);
        order.removeAll(time);
        return true;
    }

    QImage read(double time)
    {
        const auto it = disk.constFind(time);
        if (it == disk.cend())
            return {};
        const auto &entry = it.value();
        QFile file(entry.path);
        QImage image(entry.size, entry.format);
        if (image.isNull() || image.sizeInBytes() != entry.bytes || !file.open(QIODevice::ReadOnly)
            || file.size() != entry.bytes || file.read(reinterpret_cast<char *>(image.bits()), entry.bytes) != entry.bytes) {
            file.close();
            remove(time);
            return {};
        }
        image.setColorSpace(entry.colorSpace);
        order.removeAll(time);
        order.append(time);
        return image;
    }

    void store(double time, const QImage &frame)
    {
        const qsizetype size = frame.sizeInBytes();
        if (disk.contains(time) || size <= 0 || size > diskLimit)
            return;
        if (!directory)
            directory = std::make_unique<QTemporaryDir>(QDir::temp().filePath(QStringLiteral("moga-preview-XXXXXX")));
        if (!directory->isValid())
            return;
        while (!order.isEmpty() && (bytes + size > diskLimit || order.size() >= diskFrameLimit)) {
            if (!remove(order.first()))
                return;
        }
        const QStorageInfo storage(directory->path());
        if (!storage.isValid() || storage.bytesAvailable() < diskReserve + size)
            return;
        const QString path = directory->filePath(QString::number(++fileNumber) + QStringLiteral(".raw"));
        QSaveFile file(path);
        if (!file.open(QIODevice::WriteOnly) ||
            file.write(reinterpret_cast<const char *>(frame.constBits()), size) != size || !file.commit())
            return;
        disk.insert(time, {path, frame.size(), frame.format(), frame.colorSpace(), size});
        order.append(time);
        bytes += size;
    }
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
    if (!request || !request->project || request->generation != m_generation.load())
        return;
    d->useGeneration(request->generation);
    const auto previousCount = d->disk.size();
    QImage frame = d->read(request->time);
    const bool fromDisk = !frame.isNull();
    if (d->disk.size() != previousCount)
        emit diskFramesChanged(d->disk.keys(), request->generation);
    if (!fromDisk) {
        if (!d->renderer)
            d->renderer = std::make_unique<FrameRenderer>();
        frame = d->renderer->render(*request->project, request->compId, request->time, request->size, request->transparent,
                                    &request->inspect);
    }
    if (!frame.isNull() && request->generation == m_generation.load())
        emit rendered(frame, request->time, request->generation, request->serial, fromDisk, request->prefetch);
}

void PreviewWorker::invalidate(quint64 generation)
{
    const std::lock_guard lock(m_mutex);
    m_generation.store(generation);
    m_spill.reset();
}

void PreviewWorker::postSpill(double time, QImage frame, quint64 generation)
{
    const std::lock_guard lock(m_mutex);
    m_spill = Spill{time, std::move(frame), generation};
    if (m_spillScheduled)
        return;
    m_spillScheduled = true;
    QMetaObject::invokeMethod(this, [this] { spill(); }, Qt::QueuedConnection);
}

void PreviewWorker::spill()
{
    std::optional<Spill> pending;
    {
        const std::lock_guard lock(m_mutex);
        pending.swap(m_spill);
        m_spillScheduled = false;
    }
    if (!pending || pending->generation != m_generation.load())
        return;
    d->useGeneration(pending->generation);
    const auto previous = d->disk.keys();
    d->store(pending->time, pending->frame);
    const auto times = d->disk.keys();
    if (times != previous && pending->generation == m_generation.load())
        emit diskFramesChanged(times, pending->generation);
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
    // Peaks of each mixed chunk, by the sample frame it ends at, until it has been heard.
    std::deque<std::pair<qint64, AudioLevels>> ahead;
    std::unique_ptr<QAudioSink> scrubSink; // kept open between bursts, so they start at once
    QIODevice *scrubIo = nullptr;
    QAudioDevice scrubDevice;
    bool scrubInt16 = false;
    std::unique_ptr<AudioMixer> scrubMixer;
};

AudioWorker::AudioWorker() : d(std::make_unique<Impl>()) {}
AudioWorker::~AudioWorker() = default;

void AudioWorker::start(const ProjectSnapshot &project, const QString &compId, double time, quint64 serial,
                        float volume)
{
    stop();
    d->scrubSink.reset();
    d->scrubIo = nullptr;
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
    d->ahead.clear();
    {
        const std::lock_guard lock(m_levelMutex);
        m_levels.clear();
    }
    m_clock = -1;
}

AudioLevels AudioWorker::takeLevels()
{
    const std::lock_guard lock(m_levelMutex);
    AudioLevels result;
    result.swap(m_levels);
    return result;
}

void AudioWorker::scrub(const ProjectSnapshot &project, const QString &compId, double time, float volume)
{
    constexpr int kBurst = kRate * 8 / 100; // 80 ms, as the Mac
    if (!project || d->sink)
        return;
    if (!d->scrubMixer)
        d->scrubMixer = std::make_unique<AudioMixer>();
    std::vector<float> mix(size_t(kBurst) * 2, 0.f);
    d->scrubMixer->mix(*project, compId, time, kBurst, mix.data());
    float peak = 0;
    for (int n = 0; n < kBurst; ++n) {
        const float ramp = std::min({1.f, n / 96.f, (kBurst - n) / 160.f}); // no clicks
        for (int c = 0; c < 2; ++c) {
            float &s = mix[size_t(n) * 2 + size_t(c)];
            s *= ramp;
            peak = std::max(peak, std::abs(s));
        }
    }
    m_scrubPeak = peak;
    ++m_scrubs;

    const QAudioDevice device = QMediaDevices::defaultAudioOutput();
    if (device.isNull())
        return;
    if (!d->scrubSink || d->scrubDevice != device) {
        QAudioFormat format;
        format.setSampleRate(kRate);
        format.setChannelCount(2);
        format.setSampleFormat(QAudioFormat::Float);
        d->scrubInt16 = !device.isFormatSupported(format);
        if (d->scrubInt16)
            format.setSampleFormat(QAudioFormat::Int16);
        d->scrubDevice = device;
        d->scrubSink = std::make_unique<QAudioSink>(device, format);
        d->scrubSink->setBufferSize(format.bytesForDuration(100'000));
        d->scrubIo = d->scrubSink->start();
    }
    if (!d->scrubIo)
        return;
    d->scrubSink->setVolume(volume);
    const int bytesPerFrame = d->scrubSink->format().bytesPerFrame();
    const qint64 frames = std::min<qint64>(d->scrubSink->bytesFree() / bytesPerFrame, kBurst);
    if (frames <= 0)
        return;
    if (d->scrubInt16) {
        std::vector<qint16> pcm(mix.size());
        for (std::size_t i = 0; i < mix.size(); ++i)
            pcm[i] = qint16(std::lround(std::clamp(mix[i], -1.f, 1.f) * 32767.f));
        d->scrubIo->write(reinterpret_cast<const char *>(pcm.data()), frames * bytesPerFrame);
    } else {
        d->scrubIo->write(reinterpret_cast<const char *>(mix.data()), frames * bytesPerFrame);
    }
}

void AudioWorker::feed()
{
    if (!d->sink || !d->io || !d->project)
        return;
    const qint64 frames = std::min<qint64>(d->sink->bytesFree() / d->bytesPerFrame, kRate / 5);
    if (frames > 0) {
        d->mix.assign(std::size_t(frames) * 2, 0.f);
        // In short chunks, so the meters follow the sound closely.
        for (qint64 at = 0; at < frames; at += 1024) {
            const int count = int(std::min<qint64>(1024, frames - at));
            AudioLevels levels;
            d->mixer->mix(*d->project, d->compId, d->origin + double(d->written + at) / kRate, count,
                          d->mix.data() + at * 2, &levels);
            d->ahead.emplace_back(d->written + at + count, std::move(levels));
        }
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
    const qint64 heard = std::max<qint64>(0, d->written - queued);
    m_clock = d->origin + double(heard) / kRate;
    const std::lock_guard lock(m_levelMutex);
    const auto merge = [this](const AudioLevels &levels) {
        for (auto it = levels.cbegin(); it != levels.cend(); ++it) {
            auto &peak = m_levels[it.key()];
            for (size_t c = 0; c < 2; ++c)
                peak[c] = std::max(peak[c], it.value()[c]);
        }
    };
    while (!d->ahead.empty() && d->ahead.front().first <= heard) {
        merge(d->ahead.front().second);
        d->ahead.pop_front();
    }
    if (!d->ahead.empty())
        merge(d->ahead.front().second);
}

double AudioWorker::clock(quint64 serial) const
{
    return m_serial == serial ? m_clock.load() : -1;
}

// ---------------------------------------------------------------------------------------------
// Transport

Player::Player(QObject *parent, qsizetype ramBytes) : QObject(parent), m_frames(ramBytes)
{
    m_video = new PreviewWorker;
    m_video->moveToThread(&m_videoThread);
    connect(&m_videoThread, &QThread::finished, m_video, &QObject::deleteLater);
    connect(m_video, &PreviewWorker::rendered, this,
            [this](const QImage &frame, double time, quint64 generation, quint64 serial, bool fromDisk, bool prefetch) {
        if (generation != m_previewGeneration)
            return;
        if (prefetch && (m_playing || serial != m_previewSerial))
            return;
        if (fromDisk)
            ++m_diskHits;
        m_previewFrameBytes = frame.sizeInBytes();
        if (prefetch && !m_frames.contains(time) && frame.sizeInBytes() > m_frames.maxCost() - m_frames.totalCost())
            return;
        if (frame.sizeInBytes() <= m_frames.maxCost() && !m_frames.contains(time)) {
            while (!m_frameOrder.isEmpty() && frame.sizeInBytes() > m_frames.maxCost() - m_frames.totalCost()) {
                const double oldest = m_frameOrder.takeFirst();
                const std::unique_ptr<QImage> evicted(m_frames.take(oldest));
                if (evicted && !m_diskTimes.contains(oldest))
                    m_video->postSpill(oldest, *evicted, generation);
            }
            m_frames.insert(time, new QImage(frame), frame.sizeInBytes());
            m_frameOrder.append(time);
            emit previewCacheChanged();
        } else if (frame.sizeInBytes() > m_frames.maxCost() && !fromDisk) {
            m_video->postSpill(time, frame, generation);
        }
        if (!prefetch && serial > m_presentedSerial) {
            m_presentedSerial = serial;
            emit frameReady(frame, time);
        }
        if (!m_playing && serial == m_previewSerial)
            m_prefetchTimer.start(prefetch ? 0 : 220);
    });
    connect(m_video, &PreviewWorker::diskFramesChanged, this, [this](const QList<double> &times, quint64 generation) {
        if (generation != m_previewGeneration)
            return;
        m_diskTimes = times;
        emit previewCacheChanged();
    });
    m_videoThread.start();

    m_audio = new AudioWorker;
    m_audio->moveToThread(&m_audioThread);
    connect(&m_audioThread, &QThread::finished, m_audio, &QObject::deleteLater);
    m_audioThread.start(QThread::HighPriority);

    m_timer.setTimerType(Qt::PreciseTimer);
    connect(&m_timer, &QTimer::timeout, this, &Player::tick);
    m_prefetchTimer.setSingleShot(true);
    connect(&m_prefetchTimer, &QTimer::timeout, this, &Player::prefetchFrame);
}

Player::~Player()
{
    m_timer.stop();
    m_prefetchTimer.stop();
    AudioWorker *audio = m_audio;
    QMetaObject::invokeMethod(audio, [audio] { audio->stop(); }, Qt::BlockingQueuedConnection);
    m_audioThread.quit();
    m_videoThread.quit();
    m_audioThread.wait();
    m_videoThread.wait();
}

void Player::setSource(ProjectSnapshot project, const QString &compId, double fps, double duration)
{
    if (m_project != project || m_compId != compId || m_fps != fps)
        invalidatePreview();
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
    if (!m_project || size.isEmpty() || !std::isfinite(time))
        return;
    if (m_previewSize != size) {
        m_previewSize = size;
        invalidatePreview();
    }
    const auto serial = ++m_previewSerial;
    m_prefetchTimer.stop();
    m_prefetchOrigin = time;
    m_prefetchOffset = 0;
    if (const auto *cached = m_frames.object(time)) {
        ++m_cacheHits;
        m_frameOrder.removeAll(time);
        m_frameOrder.append(time);
        m_presentedSerial = serial;
        const QImage frame = *cached;
        emit frameReady(frame, time);
        if (!m_playing && serial == m_previewSerial)
            m_prefetchTimer.start(220);
        return;
    }
    m_video->post({m_project, m_compId, time, size, m_transparent, m_previewGeneration, serial, false, m_inspect});
}

void Player::prefetchFrame()
{
    if (m_playing || !m_project || m_previewFrameBytes <= 0
        || m_previewFrameBytes > m_frames.maxCost() - m_frames.totalCost())
        return;
    const int limit = std::min(120, int(std::ceil(2 * m_fps)));
    const double firstFrame = std::round(m_prefetchOrigin * m_fps);
    while (m_prefetchOffset < limit) {
        const double time = (firstFrame + ++m_prefetchOffset) / m_fps;
        if (time >= m_duration)
            return;
        if (!m_frames.contains(time) && !m_diskTimes.contains(time)) {
            m_video->post({m_project, m_compId, time, m_previewSize, m_transparent,
                           m_previewGeneration, m_previewSerial, true, m_inspect});
            return;
        }
    }
}

void Player::invalidatePreview()
{
    m_prefetchTimer.stop();
    ++m_previewGeneration;
    m_video->invalidate(m_previewGeneration);
    const bool hadFrames = !m_frames.isEmpty() || !m_diskTimes.isEmpty();
    m_frames.clear();
    m_frameOrder.clear();
    m_diskTimes.clear();
    m_cacheHits = 0;
    m_diskHits = 0;
    m_previewFrameBytes = 0;
    if (hadFrames)
        emit previewCacheChanged();
}

QVariantList Player::cachedRanges() const
{
    return previewRanges(m_frames.keys());
}

QVariantList Player::diskCachedRanges() const
{
    auto times = m_diskTimes;
    times.removeIf([this](double time) { return m_frames.contains(time); });
    return previewRanges(std::move(times));
}

qsizetype Player::diskCachedFrames() const
{
    return std::count_if(m_diskTimes.cbegin(), m_diskTimes.cend(),
                         [this](double time) { return !m_frames.contains(time); });
}

QVariantList Player::previewRanges(QList<double> times) const
{
    std::sort(times.begin(), times.end());
    QVariantList ranges;
    const double frame = 1.0 / m_fps;
    for (qsizetype i = 0; i < times.size();) {
        const double start = times.at(i++);
        double end = start + frame;
        while (i < times.size() && times.at(i) <= end + 1e-7)
            end = times.at(i++) + frame;
        if (start < m_duration)
            ranges.append(QVariant::fromValue(QVariantList{start, std::min(end, m_duration)}));
    }
    return ranges;
}

void Player::setTransparent(bool on)
{
    if (m_transparent == on)
        return;
    m_transparent = on;
    invalidatePreview();
}

void Player::setInspection(const moga::l3d::InspectState &state)
{
    // The viewer's 3D inspection camera (preview only). A different view means the frames cached so
    // far were drawn through another camera: they are dropped and drawn again (Mac Viewport3DState
    // does the same by clearing the frame cache when the view changes).
    const auto same = [](const moga::l3d::InspectState &a, const moga::l3d::InspectState &b) {
        return a.view == b.view && a.yaw == b.yaw && a.pitch == b.pitch && a.distance == b.distance
            && a.panX == b.panX && a.panY == b.panY;
    };
    if (same(m_inspect, state))
        return;
    m_inspect = state;
    invalidatePreview();
}

void Player::play(double from, double rate)
{
    pause();
    if (!m_project || rate == 0 || m_duration <= 0)
        return;
    m_rate = rate;
    m_origin = m_position = from;
    m_playing = true;
    m_prefetchTimer.stop();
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

void Player::scrub(double time)
{
    if (m_playing || !m_project)
        return;
    m_scrubTime = time;
    if (m_scrubPending)
        return;
    m_scrubPending = true;
    // Once per turn of the event loop: a fast drag only sounds where it is now.
    QTimer::singleShot(0, this, [this] {
        m_scrubPending = false;
        if (m_playing || !m_project)
            return;
        AudioWorker *audio = m_audio;
        QMetaObject::invokeMethod(audio, [audio, p = m_project, c = m_compId, t = m_scrubTime, v = m_volume] {
            audio->scrub(p, c, t, v);
        });
    });
}

void Player::tick()
{
    if (m_rate == 1) {
        const AudioLevels levels = m_audio->takeLevels();
        if (!levels.isEmpty())
            emit levelsMeasured(levels);
    }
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
