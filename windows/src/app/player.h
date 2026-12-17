#pragma once

#include "layer3d.h"
#include "mixer.h"
#include "model.h"

#include <QElapsedTimer>
#include <QCache>
#include <QImage>
#include <QObject>
#include <QSize>
#include <QThread>
#include <QTimer>
#include <QVariantList>

#include <atomic>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>

using ProjectSnapshot = std::shared_ptr<const moga::Project>;

// Composes preview frames on its own thread. Only the latest request is kept, so a slow render
// drops the frames that went stale meanwhile.
class PreviewWorker : public QObject {
    Q_OBJECT

public:
    struct Request {
        ProjectSnapshot project;
        QString compId;
        double time = 0;
        QSize size;
        bool transparent = false; // leave the canvas clear (the viewer draws its checkerboard behind)
        quint64 generation = 0;
        quint64 serial = 0;
        bool prefetch = false;
        moga::l3d::InspectState inspect{}; // the viewer's 3D inspection camera (preview only)
    };

    PreviewWorker();
    ~PreviewWorker() override;

    void post(Request request); // any thread
    void postSpill(double time, QImage frame, quint64 generation); // latest spill wins
    void invalidate(quint64 generation);

signals:
    void rendered(const QImage &frame, double time, quint64 generation, quint64 serial, bool fromDisk, bool prefetch);
    void diskFramesChanged(const QList<double> &times, quint64 generation);

private:
    void process(); // worker thread
    void spill();

    struct Impl;
    struct Spill {
        double time;
        QImage frame;
        quint64 generation;
    };
    std::unique_ptr<Impl> d; // the renderer, created on the worker thread
    std::mutex m_mutex;
    std::optional<Request> m_pending;
    std::optional<Spill> m_spill;
    bool m_scheduled = false;
    bool m_spillScheduled = false;
    std::atomic<quint64> m_generation{0};
};

// Mixes and plays the sound on its own thread. While it runs, clock() is the timeline position
// actually heard.
class AudioWorker : public QObject {
    Q_OBJECT

public:
    AudioWorker();
    ~AudioWorker() override;

    // All three run on the audio thread.
    void start(const ProjectSnapshot &project, const QString &compId, double time, quint64 serial, float volume);
    void update(const ProjectSnapshot &project, const QString &compId);
    void stop();
    // Audio scrubbing: a short burst of the mix at `time`, while nothing plays.
    void scrub(const ProjectSnapshot &project, const QString &compId, double time, float volume);

    // Any thread: the peaks heard since the last call (empty when nothing new was mixed).
    moga::AudioLevels takeLevels();
    // Any thread: how many bursts have been mixed and the last one's peak (the tests read these).
    int scrubCount() const { return m_scrubs; }
    float scrubPeak() const { return m_scrubPeak; }

    // Any thread. Negative until the sink of playback `serial` is running.
    double clock(quint64 serial) const;

private:
    void feed();

    struct Impl;
    std::unique_ptr<Impl> d;
    std::atomic<double> m_clock{-1};
    std::atomic<quint64> m_serial{0};
    std::mutex m_levelMutex;
    moga::AudioLevels m_levels;
    std::atomic<int> m_scrubs{0};
    std::atomic<float> m_scrubPeak{0};
};

// The transport: owns both threads and says what time it is while playing.
class Player : public QObject {
    Q_OBJECT

public:
    explicit Player(QObject *parent = nullptr, qsizetype ramBytes = 128 * 1024 * 1024);
    ~Player() override;

    void setSource(ProjectSnapshot project, const QString &compId, double fps, double duration);
    void requestFrame(double time, QSize size);
    qsizetype cachedFrames() const { return m_frames.size(); }
    qsizetype cachedBytes() const { return m_frames.totalCost(); }
    quint64 previewCacheHits() const { return m_cacheHits; }
    QVariantList cachedRanges() const;
    QVariantList diskCachedRanges() const;
    qsizetype diskCachedFrames() const;
    quint64 diskCacheHits() const { return m_diskHits; }

    void play(double from, double rate); // sound only at rate 1
    void pause();
    void scrub(double time); // the latest position wins; ignored while playing
    int scrubCount() const { return m_audio->scrubCount(); }
    float scrubPeak() const { return m_audio->scrubPeak(); }
    bool isPlaying() const { return m_playing; }
    double rate() const { return m_rate; }
    bool audioDriven() const { return m_audioDriven; } // the sound card is the clock
    void setVolume(float volume) { m_volume = volume; }
    void setTransparent(bool on);
    void setInspection(const moga::l3d::InspectState &state); // another camera: the preview cache is dropped

signals:
    void positionChanged(double time);
    void levelsMeasured(const moga::AudioLevels &levels); // while playing with sound
    void reachedEnd(double time);
    void frameReady(const QImage &frame, double time);
    void previewCacheChanged();

private:
    void tick();
    void invalidatePreview();
    void prefetchFrame();
    QVariantList previewRanges(QList<double> times) const;

    QThread m_videoThread;
    QThread m_audioThread;
    PreviewWorker *m_video = nullptr;
    AudioWorker *m_audio = nullptr;
    QTimer m_timer;
    QTimer m_prefetchTimer;
    QElapsedTimer m_wall;
    QElapsedTimer m_stall;
    ProjectSnapshot m_project;
    QString m_compId;
    double m_fps = 30;
    double m_duration = 0;
    double m_origin = 0;
    double m_position = 0;
    double m_rate = 1;
    float m_volume = 1;
    quint64 m_serial = 0;
    double m_scrubTime = 0;
    moga::l3d::InspectState m_inspect{};
    double m_prefetchOrigin = 0;
    int m_prefetchOffset = 0;
    qsizetype m_previewFrameBytes = 0;
    QCache<double, QImage> m_frames;
    QList<double> m_frameOrder;
    QList<double> m_diskTimes;
    QSize m_previewSize;
    quint64 m_previewGeneration = 0;
    quint64 m_previewSerial = 0;
    quint64 m_presentedSerial = 0;
    quint64 m_cacheHits = 0;
    quint64 m_diskHits = 0;
    bool m_scrubPending = false;
    bool m_playing = false;
    bool m_transparent = false;
    bool m_audioDriven = false;
};
