#pragma once

#include "mixer.h"
#include "model.h"

#include <QElapsedTimer>
#include <QImage>
#include <QObject>
#include <QSize>
#include <QThread>
#include <QTimer>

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
    };

    PreviewWorker();
    ~PreviewWorker() override;

    void post(Request request); // any thread

signals:
    void rendered(const QImage &frame, double time);

private:
    void process(); // worker thread

    struct Impl;
    std::unique_ptr<Impl> d; // the renderer, created on the worker thread
    std::mutex m_mutex;
    std::optional<Request> m_pending;
    bool m_scheduled = false;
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
    explicit Player(QObject *parent = nullptr);
    ~Player() override;

    void setSource(ProjectSnapshot project, const QString &compId, double fps, double duration);
    void requestFrame(double time, QSize size);

    void play(double from, double rate); // sound only at rate 1
    void pause();
    void scrub(double time); // the latest position wins; ignored while playing
    int scrubCount() const { return m_audio->scrubCount(); }
    float scrubPeak() const { return m_audio->scrubPeak(); }
    bool isPlaying() const { return m_playing; }
    double rate() const { return m_rate; }
    bool audioDriven() const { return m_audioDriven; } // the sound card is the clock
    void setVolume(float volume) { m_volume = volume; }
    void setTransparent(bool on) { m_transparent = on; }

signals:
    void positionChanged(double time);
    void levelsMeasured(const moga::AudioLevels &levels); // while playing with sound
    void reachedEnd(double time);
    void frameReady(const QImage &frame, double time);

private:
    void tick();

    QThread m_videoThread;
    QThread m_audioThread;
    PreviewWorker *m_video = nullptr;
    AudioWorker *m_audio = nullptr;
    QTimer m_timer;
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
    bool m_scrubPending = false;
    bool m_playing = false;
    bool m_transparent = false;
    bool m_audioDriven = false;
};
