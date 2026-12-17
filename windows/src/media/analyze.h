#pragma once

// What a media file looks and sounds like, measured here: no network, no model, no key. Ports of the Mac's
// MediaAnalyzer (FrameMeasure and beats), AutoPlanner's moment scoring, LocalSpeech's pause plan (on sound
// energy instead of a transcript) and ContactSheet. Everything decodes, so call it off the GUI thread when the
// file may be long. Faces and Apple's aesthetics score have no equivalent here and are not measured.

#include <QByteArray>
#include <QDateTime>
#include <QImage>
#include <QList>
#include <QString>

#include <optional>
#include <vector>

namespace moga::analyze {

struct Sample {
    double time = 0;
    double luma = 0;      // 0..1
    double sharpness = 0; // variance of the Laplacian
    double motion = 0;    // change since the previous sample, 0..1
    double color = 0;     // Hasler-Suesstrunk, 0..1.5
};

// Brightness, detail, colour and change of one small frame after another.
class FrameMeasure {
public:
    Sample sample(const QImage &image, double time);

private:
    std::vector<uchar> m_previous;
};

struct ClipAnalysis {
    double duration = 0;
    QDateTime created; // invalid when unknown
    QList<Sample> samples;
};

// `kind` is "video" or "image". Cached on disk by path, size and date.
std::optional<ClipAnalysis> analyzeClip(const QString &path, const QString &kind);

struct Moment {
    double start = 0;
    double end = 0;
    double score = 0;
};

// The best stretches of about `length` seconds within the first `limit` seconds, best first, not overlapping.
QList<Moment> bestMoments(const ClipAnalysis &analysis, double limit, double length = 2, int count = 5);

struct MusicAnalysis {
    double duration = 0;
    double bpm = 0;
    QList<double> beats;
    int barPhase = 0; // index into beats of the first beat of a bar (bars are four beats)
    QList<double> energy; // loudness of each beat, 0..1

    double period() const { return bpm > 0 ? 60 / bpm : 0; }
    bool isBarStart(int beat) const { return (beat - barPhase) % 4 == 0; }
};

// Tempo and beats of mono samples at `rate`; nothing for under six seconds of sound.
std::optional<MusicAnalysis> findBeats(const std::vector<float> &samples, double rate);
std::optional<MusicAnalysis> analyzeMusic(const QString &path); // cached like analyzeClip

struct Span {
    double start = 0;
    double end = 0;
};

// The stretches of `path`, in file seconds within [from, from + length], that are clearly louder than the
// file's own background: 20 ms windows against an adaptive threshold, gaps under `join` run together.
// Nothing when the file has no sound that can be opened. Music counts as sound: this hears level, not words.
std::optional<QList<Span>> soundSpans(const QString &path, double from, double length, double join = 0.45);

// LocalSpeech.plan's keep-and-cut rule for one shot playing [from, to] of its file: a little air is kept
// around each stretch of `talk`, and what is left over is cut when it is at least 0.3 s long.
QList<Span> pausesToCut(const QList<Span> &talk, double from, double to);

// Times where one shot gives way to another: the picture's histogram changes abruptly between samples.
QList<double> sceneCuts(const QList<QImage> &frames, const QList<double> &times);
QList<double> sceneCuts(const QString &videoPath);

struct Sheet {
    QByteArray jpeg;
    QList<double> times; // file times of the frames, in reading order; empty for a photo
};

// A photo as it is (at most 768 px), or frames of a video in a grid, each marked with its time.
std::optional<Sheet> contactSheet(const QString &path, const QString &kind, double duration, int frames,
                                  const QList<double> &times = {});

} // namespace moga::analyze
