// Export formats, loudness normalisation and caption export (verified by reading the files back).
#include "captions.h"
#include "exporter.h"
#include "loudness.h"
#include "mixer.h"
#include "projectio.h"

#include <QDir>
#include <QFile>
#include <QImage>
#include <QTemporaryDir>
#include <QTest>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dict.h>
}

#include <cmath>
#include <vector>

using namespace moga;

namespace {

Track track(const QString &id, const QString &kind)
{
    Track t;
    t.id = id;
    t.kind = kind;
    return t;
}

Project baseProject()
{
    Project p;
    p.width = 160;
    p.height = 90;
    p.fps = 30;
    p.videoTracks = {track("V1", "video"), track("V2", "video")};
    p.audioTracks = {track("A1", "audio")};
    return p;
}

Clip clip(const QString &id, const QString &kind, const QString &trackId, double start, double duration)
{
    Clip c;
    c.id = id;
    c.kind = kind;
    c.trackId = trackId;
    c.start = start;
    c.duration = duration;
    return c;
}

// A red 1 s solid on V1 (half transparent background elsewhere) plus a sine on A1.
Project solidProject(const QString &wav = {})
{
    Project p = baseProject();
    Clip s = clip("s", "solid", "V1", 0, 1);
    s.raw["color"] = QJsonObject{{"r", 1.0}, {"g", 0.0}, {"b", 0.0}, {"a", 1.0}};
    p.clips << s;
    if (!wav.isEmpty()) {
        MediaAsset a;
        a.id = "w";
        a.kind = "audio";
        a.name = "tone";
        a.duration = 4;
        a.hasAudio = true;
        a.resolvedPath = wav;
        p.assets << a;
        Clip c = clip("a", "audio", "A1", 0, 1);
        c.assetId = "w";
        p.clips << c;
    }
    return p;
}

// 48 kHz stereo 16-bit sine, `seconds` long, at `dbfs` peak.
QString writeSine(const QString &path, double seconds, double dbfs, double spike = 0)
{
    const int n = int(seconds * 48000);
    const double amp = std::pow(10.0, dbfs / 20.0);
    QByteArray pcm(n * 4, 0);
    auto *out = reinterpret_cast<int16_t *>(pcm.data());
    for (int i = 0; i < n; ++i) {
        const auto v = int16_t(std::lround(amp * 32767.0 * std::sin(2 * M_PI * 1000 * i / 48000.0)));
        out[i * 2] = v;
        out[i * 2 + 1] = v;
    }
    if (spike > 0) // one loud click in the middle
        out[size_t(n / 2) * 2] = out[size_t(n / 2) * 2 + 1] = int16_t(spike * 32767);
    QByteArray h;
    const auto u32 = [&h](quint32 v) { for (int i = 0; i < 4; ++i) h.append(char((v >> (8 * i)) & 0xff)); };
    const auto u16 = [&h](quint16 v) { h.append(char(v & 0xff)); h.append(char(v >> 8)); };
    h += "RIFF"; u32(quint32(36 + pcm.size())); h += "WAVEfmt "; u32(16); u16(1); u16(2); u32(48000); u32(48000 * 4);
    u16(4); u16(16); h += "data"; u32(quint32(pcm.size()));
    QFile f(path);
    if (!f.open(QIODevice::WriteOnly))
        return {};
    f.write(h);
    f.write(pcm);
    return path;
}

// Integrated loudness of a 16-bit stereo WAV written by the exporter.
double wavLoudness(const QString &path, double *peak = nullptr, double *truePeak = nullptr, int *sampleFrames = nullptr)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly))
        return -1000;
    const QByteArray all = f.readAll();
    const qsizetype at = all.indexOf("data");
    if (at < 0)
        return -1000;
    const auto *pcm = reinterpret_cast<const int16_t *>(all.constData() + at + 8);
    const int frames = int((all.size() - at - 8) / 4);
    std::vector<float> v(size_t(frames) * 2);
    for (size_t i = 0; i < v.size(); ++i)
        v[i] = float(pcm[i]) / 32768.f;
    LoudnessMeter m;
    m.push(v.data(), frames);
    if (peak)
        *peak = m.samplePeak();
    if (truePeak)
        *truePeak = m.truePeak();
    if (sampleFrames)
        *sampleFrames = frames;
    return m.integrated();
}

struct StreamFacts {
    QString codec, muxer;
    int format = -1;
    bool alphaTag = false, hasAudio = false;
    int width = 0, height = 0;
    QString audioCodec;
};

StreamFacts facts(const QString &path)
{
    StreamFacts f;
    AVFormatContext *ctx = nullptr;
    const QByteArray name = path.toUtf8();
    if (avformat_open_input(&ctx, name.constData(), nullptr, nullptr) < 0)
        return f;
    avformat_find_stream_info(ctx, nullptr);
    f.muxer = QString::fromUtf8(ctx->iformat->name);
    for (unsigned i = 0; i < ctx->nb_streams; ++i) {
        const AVStream *st = ctx->streams[i];
        if (st->codecpar->codec_type == AVMEDIA_TYPE_VIDEO) {
            f.codec = QString::fromUtf8(avcodec_get_name(st->codecpar->codec_id));
            f.format = st->codecpar->format;
            f.width = st->codecpar->width;
            f.height = st->codecpar->height;
            const AVDictionaryEntry *e = av_dict_get(st->metadata, "alpha_mode", nullptr, 0);
            f.alphaTag = e && QByteArray(e->value) == "1";
        } else if (st->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) {
            f.hasAudio = true;
            f.audioCodec = QString::fromUtf8(avcodec_get_name(st->codecpar->codec_id));
        }
    }
    avformat_close_input(&ctx);
    return f;
}

} // namespace

class TestExport : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() { av_log_set_level(AV_LOG_ERROR); }

    void meterMatchesTheEbuReference()
    {
        // EBU Tech 3341: a 1 kHz stereo sine at -23 dBFS reads -23.0 LUFS.
        const int n = 48000 * 10;
        std::vector<float> v(size_t(n) * 2);
        for (int i = 0; i < n; ++i)
            v[size_t(i) * 2] = v[size_t(i) * 2 + 1] = float(std::pow(10.0, -23.0 / 20) * std::sin(2 * M_PI * 1000 * i / 48000.0));
        LoudnessMeter m;
        for (int at = 0; at < n; at += 1000)
            m.push(v.data() + size_t(at) * 2, std::min(1000, n - at));
        QVERIFY2(std::abs(m.integrated() + 23.0) < 0.1, qPrintable(QString::number(m.integrated())));
    }

    void losslessAndAlphaFormats()
    {
        QTemporaryDir dir;
        const QString wav = writeSine(dir.filePath("tone.wav"), 2, -20);
        const Project p = solidProject(wav);
        QString error;

        struct Case { const char *file; const char *codec; bool alpha; const char *expectCodec; };
        const Case cases[] = {{"a.mkv", "ffv1", true, "ffv1"}, {"b.mkv", "ffv1", false, "ffv1"}, {"c.webm", "vp9", true, "vp9"},
                              {"d.webm", "", false, "vp9"}, {"e.apng", "", true, "apng"}, {"f.gif", "", false, "gif"}};
        for (const Case &c : cases) {
            ExportOptions o;
            o.path = dir.filePath(c.file);
            o.codec = QString::fromLatin1(c.codec);
            o.alpha = c.alpha;
            QVERIFY2(exportMovie(p, {}, o, {}, &error), qPrintable(QString("%1: %2").arg(c.file, error)));
            const StreamFacts f = facts(o.path);
            QCOMPARE(f.codec, QString::fromLatin1(c.expectCodec));
            QCOMPARE(f.width, 160);
            QCOMPARE(f.height, 90);
            const QString ext = QFileInfo(o.path).suffix();
            if (ext == "mkv" || ext == "webm")
                QVERIFY2(f.hasAudio, c.file);
            else
                QVERIFY2(!f.hasAudio, c.file);
            if (ext == "mkv")
                QCOMPARE(f.audioCodec, QString("pcm_s16le"));
            if (ext == "webm")
                QCOMPARE(f.audioCodec, QString("opus"));
            if (c.alpha && QByteArray(c.codec) == "ffv1")
                QCOMPARE(f.format, int(AV_PIX_FMT_BGRA));
            if (!c.alpha && QByteArray(c.codec) == "ffv1")
                QVERIFY(f.format != AV_PIX_FMT_BGRA);
            if (ext == "webm")
                QCOMPARE(f.alphaTag, c.alpha);
            if (ext == "apng")
                QCOMPARE(f.format, int(AV_PIX_FMT_RGBA));
        }
        // APNG and GIF animate.
        QFile apng(dir.filePath("e.apng"));
        QVERIFY(apng.open(QIODevice::ReadOnly));
        QVERIFY(apng.readAll().contains("acTL"));
        QFile gif(dir.filePath("f.gif"));
        QVERIFY(gif.open(QIODevice::ReadOnly));
        const QByteArray g = gif.readAll();
        QVERIFY(g.startsWith("GIF89a"));
        QVERIFY(g.count(QByteArray("\x21\xf9", 2)) >= 25); // ~30 frames, each with a graphic control block
        QCOMPARE(QDir(dir.path()).entryList(QDir::Files | QDir::Hidden).size(), 7); // no leftovers
    }

    void alphaIsTransparentInTheFiles()
    {
        // A small red square on a transparent canvas: the PNG sequence keeps the transparent corners.
        Project p = baseProject();
        Clip s = clip("s", "solid", "V1", 0, 0.2);
        s.raw["color"] = QJsonObject{{"r", 1.0}, {"g", 0.0}, {"b", 0.0}, {"a", 1.0}};
        s.raw["transform"] = QJsonObject{{"scale", 0.25}, {"x", 0.0}, {"y", 0.0}};
        p.clips << s;
        QTemporaryDir dir;
        ExportOptions o;
        o.path = dir.filePath("seq");
        o.sequence = true;
        o.alpha = true;
        QString error;
        QVERIFY2(exportMovie(p, {}, o, {}, &error), qPrintable(error));
        const QStringList files = QDir(o.path).entryList(QDir::Files, QDir::Name);
        QCOMPARE(files.first(), QString("seq_00001.png"));
        QVERIFY(files.size() >= 5);
        QImage img(QDir(o.path).filePath(files.first()));
        QVERIFY(!img.isNull());
        QVERIFY(img.hasAlphaChannel());
        QCOMPARE(img.size(), QSize(160, 90));
        qInfo() << "corner alpha" << qAlpha(img.pixel(0, 0)) << "centre" << QColor::fromRgba(img.pixel(80, 45));
        QCOMPARE(qAlpha(img.pixel(0, 0)), 0);
        QVERIFY(qAlpha(img.pixel(80, 45)) > 200);
        // Re-exporting replaces the earlier sequence; foreign files in the folder stop it.
        QVERIFY2(exportMovie(p, {}, o, {}, &error), qPrintable(error));
        // The old folder was set aside and removed once the new one was in place: nothing is left over.
        QCOMPARE(QDir(dir.path()).entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden).size(), 1);
        QVERIFY(QDir(o.path).entryList(QDir::Files).size() >= 5);
        QVERIFY(QFile(QDir(o.path).filePath("note.txt")).open(QIODevice::WriteOnly));
        QVERIFY(!exportMovie(p, {}, o, {}, &error));
        QVERIFY(QFile::exists(QDir(o.path).filePath("note.txt")));
        QCOMPARE(QDir(dir.path()).entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden).size(), 1);
    }

    void refusesWhatCannotBeDone()
    {
        QTemporaryDir dir;
        const Project p = solidProject();
        QString error;
        ExportOptions o;
        o.path = dir.filePath("x.mp4");
        o.alpha = true;
        QVERIFY(!exportMovie(p, {}, o, {}, &error) && error.contains("Alpha"));
        o.alpha = false;
        o.codec = "ffv1";
        QVERIFY(!exportMovie(p, {}, o, {}, &error) && error.contains("ffv1"));
        o.codec = "theora";
        QVERIFY(!exportMovie(p, {}, o, {}, &error) && error.contains("theora"));
        o.codec.clear();
        o.loudness = -3;
        QVERIFY(!exportMovie(p, {}, o, {}, &error) && error.contains("LUFS"));
        QVERIFY(QDir(dir.path()).entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden).isEmpty());
    }

    // Every codec the sheet offers, in every format it offers it in: export, then read the file back.
    void everyOfferedCodecWrites()
    {
        QTemporaryDir dir;
        Project p = solidProject(writeSine(dir.filePath("tone.wav"), 1, -12));
        p.clips[0].start = 0.2; // the first frames are empty, so transparency shows
        p.clips[0].duration = 0.8;
        const QMap<QString, QString> expected{
            {"h264", "h264"}, {"hevc", "hevc"}, {"av1", "av1"}, {"vp9", "vp9"}, {"ffv1", "ffv1"},
            {"prores422hq", "prores"}, {"prores422", "prores"}, {"prores422lt", "prores"}, {"prores422proxy", "prores"},
            {"prores4444", "prores"}, {"prores4444xq", "prores"}, {"dnxhr_hqx", "dnxhd"}, {"dnxhr_hq", "dnxhd"},
            {"dnxhr_sq", "dnxhd"}, {"qtrle", "qtrle"}, {"cineform", "cfhd"}, {"utvideo", "utvideo"},
            {"gif", "gif"}, {"apng", "apng"}, {"png", "png"}, {"exr", "exr"}};
        for (const char *id : {"h264", "hevc", "av1", "vp9", "ffv1", "prores422hq", "prores422", "prores422lt",
                               "prores422proxy", "prores4444", "prores4444xq", "dnxhr_hqx", "dnxhr_hq", "dnxhr_sq",
                               "qtrle", "cineform", "utvideo", "gif", "apng", "png", "exr"})
            QVERIFY2(std::any_of(exportCodecs().cbegin(), exportCodecs().cend(),
                                 [id](const ExportCodec &c) { return qstrcmp(c.id, id) == 0; }), id);
        int written = 0;
        for (const ExportCodec &codec : exportCodecs())
            for (const QString &format : codec.formats)
                for (const bool alpha : {false, true}) {
                    if (alpha && !codec.alpha)
                        continue;
                    const bool sequence = format.endsWith("_sequence");
                    const QString what = QStringLiteral("%1 in %2%3").arg(codec.id, format, alpha ? " +alpha" : "");
                    ExportOptions o;
                    o.sequence = sequence;
                    o.path = dir.filePath(QStringLiteral("%1-%2-%3").arg(codec.id, format).arg(int(alpha))
                                          + (sequence ? QString() : "." + format));
                    o.codec = codec.id;
                    o.alpha = alpha;
                    o.width = 320;
                    o.height = 184; // multiples of 8, DNxHR's minimum
                    QString error;
                    QVERIFY2(exportMovie(p, {}, o, {}, &error), qPrintable(what + ": " + error));
                    QString file = o.path;
                    if (sequence)
                        file = QDir(o.path).entryInfoList(QDir::Files, QDir::Name).value(0).absoluteFilePath();
                    AVFormatContext *in = nullptr;
                    QVERIFY2(avformat_open_input(&in, file.toUtf8().constData(), nullptr, nullptr) == 0, qPrintable(what));
                    QVERIFY2(avformat_find_stream_info(in, nullptr) >= 0, qPrintable(what));
                    const int v = av_find_best_stream(in, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
                    QVERIFY2(v >= 0, qPrintable(what));
                    const AVCodecParameters *par = in->streams[v]->codecpar;
                    QCOMPARE(QString(avcodec_get_name(par->codec_id)), expected.value(codec.id));
                    QCOMPARE(par->width, 320);
                    QCOMPARE(par->height, 184);
                    const bool sound = !sequence && format != "gif" && format != "apng";
                    QVERIFY2((av_find_best_stream(in, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0) >= 0) == sound, qPrintable(what));
                    avformat_close_input(&in);
                    ++written;
                }
        qInfo("codec files written and probed: %d", written);
    }

    void audioFormatsAndReframe()
    {
        QTemporaryDir dir;
        Project p = solidProject(writeSine(dir.filePath("tone.wav"), 1, -12));
        QString error;
        QVERIFY(exportFormats().contains("mp3"));
        for (const auto &[ext, name] : {std::pair{"mp3", "mp3"}, {"wav", "pcm_s16le"}, {"m4a", "aac"}, {"flac", "flac"}}) {
            ExportOptions o;
            o.path = dir.filePath(QStringLiteral("a.") + ext);
            QVERIFY2(exportMovie(p, {}, o, {}, &error), qPrintable(error));
            AVFormatContext *in = nullptr;
            QVERIFY(avformat_open_input(&in, o.path.toUtf8().constData(), nullptr, nullptr) == 0);
            QVERIFY(avformat_find_stream_info(in, nullptr) >= 0);
            QCOMPARE(in->nb_streams, 1u);
            QCOMPARE(QString(avcodec_get_name(in->streams[0]->codecpar->codec_id)), QString(name));
            QVERIFY(std::abs(double(in->duration) / AV_TIME_BASE - 1.0) < 0.15);
            avformat_close_input(&in);
        }
        // Reframe: a 9:16 window of a 160 x 90 picture whose left half only is red.
        Project half = solidProject();
        half.clips[0].raw["transform"] = QJsonObject{{"scale", 0.5}, {"x", -0.25}, {"y", 0.0}};
        const auto first = [&](double x) {
            ExportOptions o;
            o.sequence = true;
            o.path = dir.filePath(QStringLiteral("crop%1").arg(int(x * 10)));
            o.width = 90;
            o.height = 160;
            o.crop = true;
            o.reframeX = x;
            if (!exportMovie(half, {}, o, {}, &error))
                return QImage();
            return QImage(QDir(o.path).entryInfoList(QDir::Files, QDir::Name).value(0).absoluteFilePath());
        };
        const auto redPixels = [](const QImage &image) {
            int n = 0;
            for (int y = 0; y < image.height(); ++y)
                for (int x = 0; x < image.width(); ++x)
                    n += qRed(image.pixel(x, y)) > 200;
            return n;
        };
        const QImage left = first(0.0), right = first(1.0);
        QVERIFY2(!left.isNull() && !right.isNull(), qPrintable(error));
        QCOMPARE(left.size(), QSize(90, 160));
        QVERIFY2(redPixels(left) > redPixels(right) + 500,
                 qPrintable(QStringLiteral("%1 vs %2").arg(redPixels(left)).arg(redPixels(right))));
    }

    void loudnessTargets()
    {
        QTemporaryDir dir;
        const QString tone = writeSine(dir.filePath("tone.wav"), 4, -30);
        Project p = solidProject(tone);
        p.clips.last().duration = 4;
        p.clips.first().duration = 4;
        QString error;
        for (const double target : {-14.0, -16.0, -23.0}) {
            ExportOptions o;
            o.path = dir.filePath(QString("n%1.wav").arg(-int(target)));
            o.loudness = target;
            o.report = std::make_shared<ExportReport>();
            QVERIFY2(exportMovie(p, {}, o, {}, &error), qPrintable(error));
            QVERIFY2(std::abs(o.report->measuredLUFS + 30.0) < 0.2, qPrintable(QString::number(o.report->measuredLUFS)));
            QVERIFY(!o.report->peakLimited);
            double peak = 0;
            const double got = wavLoudness(o.path, &peak);
            qInfo() << "target" << target << "measured in the file" << got << "peak" << peak;
            QVERIFY2(std::abs(got - target) <= 1.0, qPrintable(QString::number(got)));
        }
        // Without a target the levels are untouched; also in a video file (MP4 with AAC).
        ExportOptions plain;
        plain.path = dir.filePath("plain.wav");
        QVERIFY2(exportMovie(p, {}, plain, {}, &error), qPrintable(error));
        QVERIFY(std::abs(wavLoudness(plain.path) + 30.0) < 0.5);
        ExportOptions video;
        video.path = dir.filePath("v.mp4");
        video.loudness = -16;
        video.report = std::make_shared<ExportReport>();
        QVERIFY2(exportMovie(p, {}, video, {}, &error), qPrintable(error));
        QVERIFY(std::abs(video.report->reachedLUFS + 16.0) < 0.1);
        QVERIFY(facts(video.path).hasAudio);

        // A peaky source needs lookahead limiting to get near the loudness target without clipping.
        const QString hot = writeSine(dir.filePath("hot.wav"), 4, -30, 0.9);
        Project q = solidProject(hot);
        q.clips.last().duration = 4;
        q.clips.first().duration = 4;
        ExportOptions o;
        o.path = dir.filePath("hot-out.wav");
        o.loudness = -14;
        o.report = std::make_shared<ExportReport>();
        QVERIFY2(exportMovie(q, {}, o, {}, &error), qPrintable(error));
        QVERIFY(o.report->peakLimited);
        double truePeak = 0;
        int frames = 0;
        const double reached = wavLoudness(o.path, nullptr, &truePeak, &frames);
        QVERIFY2(truePeak <= std::pow(10.0, -0.9 / 20), qPrintable(QString::number(truePeak)));
        QVERIFY(std::abs(reached - o.report->reachedLUFS) < 0.1);
        QCOMPARE(frames, 4 * LoudnessMeter::kSampleRate);
    }

    void captionsAsSrt()
    {
        Project p = baseProject();
        Clip t = clip("t1", "text", "V2", 1.5, 2);
        t.raw["text"] = QJsonObject{{"string", "Hola, señor\n\nsegunda línea"}};
        Clip u = clip("t2", "text", "V2", 0, 1);
        u.raw["text"] = QJsonObject{{"string", "Primero"}};
        Clip hiddenClip = clip("t3", "text", "V1", 0.5, 1);
        hiddenClip.raw["text"] = QJsonObject{{"string", "oculto"}};
        p.videoTracks[0].hidden = true;
        p.clips << t << u << hiddenClip << clip("v", "solid", "V1", 0, 4);
        QCOMPARE(captionsSrt(p, {}),
                 QString("1\n00:00:00,000 --> 00:00:01,000\nPrimero\n\n"
                         "2\n00:00:01,500 --> 00:00:03,500\nHola, señor\nsegunda línea\n\n"));
        // A range rebases times and trims the cues.
        QCOMPARE(captionsSrt(p, {}, 1.0, 2.0), QString("1\n00:00:00,500 --> 00:00:01,000\nHola, señor\nsegunda línea\n\n"));

        QTemporaryDir dir;
        QString error;
        QVERIFY2(exportCaptions(p, {}, dir.filePath("c.srt"), 0, 0, &error), qPrintable(error));
        QFile f(dir.filePath("c.srt"));
        QVERIFY(f.open(QIODevice::ReadOnly));
        QVERIFY(QString::fromUtf8(f.readAll()).contains("señor"));
        f.close(); // an open handle would stop Windows from replacing the file below
        QVERIFY(!exportCaptions(baseProject(), {}, dir.filePath("none.srt"), 0, 0, &error) && !error.isEmpty());
        QVERIFY(!QFile::exists(dir.filePath("none.srt")));

        // The sheet's option: the .srt appears beside the movie.
        ExportOptions o;
        o.path = dir.filePath("movie.mp4");
        o.captions = true;
        QVERIFY2(exportMovie(p, {}, o, {}, &error), qPrintable(error));
        QVERIFY(QFile::exists(dir.filePath("movie.srt")));

        // An existing .srt is never replaced silently: the API needs overwrite, the export refuses early.
        QFile mark(dir.filePath("c.srt"));
        QVERIFY(mark.open(QIODevice::WriteOnly | QIODevice::Truncate));
        mark.write("keep");
        mark.close();
        QVERIFY(!exportCaptions(p, {}, dir.filePath("c.srt"), 0, 0, &error) && error.contains("already exists"));
        QVERIFY(mark.open(QIODevice::ReadOnly));
        QCOMPARE(mark.readAll(), QByteArray("keep"));
        mark.close();
        QVERIFY2(exportCaptions(p, {}, dir.filePath("c.srt"), 0, 0, &error, true), qPrintable(error));
        ExportOptions again;
        again.path = dir.filePath("movie2.mp4");
        again.captions = true;
        QVERIFY(QFile::copy(dir.filePath("c.srt"), dir.filePath("movie2.srt")));
        QVERIFY(!exportMovie(p, {}, again, {}, &error) && error.contains("already exists"));
        QVERIFY(!QFile::exists(dir.filePath("movie2.mp4")));
        again.overwriteCaptions = true;
        QVERIFY2(exportMovie(p, {}, again, {}, &error), qPrintable(error));
    }
};

QTEST_MAIN(TestExport)

#include "tst_export.moc"
