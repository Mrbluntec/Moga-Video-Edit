// The caption track (layout, fixes, undo, burn-in, SRT) and, when a model and a speech sample are given in
// MOGA_WHISPER_MODEL and MOGA_SPEECH_ES / MOGA_SPEECH_EN, real speech recognition.
#include "captions.h"
#include "captiontrack.h"
#include "editsession.h"
#include "renderer.h"
#include "speech.h"

#include <QElapsedTimer>
#include <QFile>
#include <QtEndian>
#include <QRegularExpression>
#include <QTemporaryDir>
#include <QtTest>

using namespace moga;

namespace {

Transcript script(const QStringList &words, double step = 0.4)
{
    Transcript t;
    t.language = "en";
    for (int i = 0; i < words.size(); ++i)
        t.words << Transcript::Word{i * step, i * step + 0.3, words.at(i)};
    return t;
}

Project project(const QString &path)
{
    Project p;
    p.width = 640;
    p.height = 360;
    p.videoTracks = {Track{}};
    p.videoTracks[0].id = "V1";
    p.videoTracks[0].kind = "video";
    p.audioTracks = {Track{}};
    p.audioTracks[0].id = "A1";
    p.audioTracks[0].kind = "audio";
    MediaAsset a;
    a.id = "ASSET";
    a.name = "talk";
    a.kind = "video";
    a.hasAudio = true;
    a.duration = 10;
    a.path = a.resolvedPath = path;
    p.assets << a;
    Clip c;
    c.id = "clip";
    c.trackId = "A1";
    c.kind = "audio";
    c.assetId = "ASSET";
    c.duration = 10;
    p.clips << c;
    return p;
}

// Share of the reference's words found in order (longest common subsequence).
double accuracy(const QString &reference, const QString &heard)
{
    const auto words = [](const QString &s) {
        static const QRegularExpression split(QStringLiteral("[^\\p{L}\\p{N}]+"),
                                              QRegularExpression::UseUnicodePropertiesOption);
        return s.toLower().split(split, Qt::SkipEmptyParts);
    };
    const QStringList a = words(reference), b = words(heard);
    std::vector<int> row(size_t(b.size() + 1), 0);
    for (const QString &x : a) {
        int diagonal = 0;
        for (int j = 1; j <= b.size(); ++j) {
            const int above = row[size_t(j)];
            row[size_t(j)] = x == b.at(j - 1) ? diagonal + 1 : std::max(above, row[size_t(j - 1)]);
            diagonal = above;
        }
    }
    return double(row[size_t(b.size())]) / double(std::max<qsizetype>(1, a.size()));
}

} // namespace

class TestCaptions : public QObject {
    Q_OBJECT
    QTemporaryDir dir;
    QString media;

private slots:
    void initTestCase()
    {
        qputenv("MOGA_TRANSCRIPTS_DIR", dir.filePath("t").toUtf8());
        media = dir.filePath("talk.mp4");
        QFile f(media);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("not really a movie");
        f.close();
        QVERIFY(transcripts::put(media, script({"Hello", "there.", "This", "is", "a", "rather", "long", "sentence",
                                                "about", "captions"})));
    }

    void layoutFollowsTrimsAndSpeed()
    {
        Project p = project(media);
        captions::add(p, {"clip"});
        QVERIFY(captions::hasTrack(p));
        auto blocks = captions::blocks(p, p.view({}));
        QCOMPARE(blocks.first().text(), QString("Hello there.")); // a sentence end breaks the caption
        for (const auto &b : blocks) {
            QVERIFY(b.text().size() <= 30);
            QVERIFY(b.end > b.start);
        }
        p.clips[0].sourceStart = 0.8;
        p.clips[0].start = 5;
        p.clips[0].speed = 2;
        p.clips[0].duration = 4;
        blocks = captions::blocks(p, p.view({}));
        QVERIFY(blocks.first().text().startsWith("This"));
        QCOMPARE(blocks.first().start, 5.0);
    }

    void fixesRoundTripAndUndo()
    {
        EditSession s;
        Document doc;
        doc.project = project(media);
        s.setDocument(doc);
        QVERIFY(s.change("Captions", [](Project &p) { captions::add(p, {"clip"}); return true; }));
        const auto block = captions::blocks(s.project(), s.project().view({})).first();
        QVERIFY(s.change("Edit", [&](Project &p) { captions::setText(p, block, "Howdy"); return true; }));
        // The full stop went with the edit, so the next sentence may now share the caption (as on the Mac).
        QVERIFY(captions::blocks(s.project(), s.project().view({})).first().text().startsWith("Howdy This"));
        // Swift's [UUID: [CaptionFix]]: id and list alternate.
        const QJsonArray fixes = s.project().raw.value("captionFixes").toArray();
        QCOMPARE(fixes.size(), 2);
        QCOMPARE(fixes.at(0).toString(), QString("ASSET"));
        QCOMPARE(fixes.at(1).toArray().size(), 2);
        QVERIFY(s.undo());
        QCOMPARE(captions::blocks(s.project(), s.project().view({})).first().text(), QString("Hello there."));
        QVERIFY(s.change("Remove", [](Project &p) { captions::remove(p, {"clip"}); return true; }));
        QVERIFY(!captions::hasTrack(s.project()) && !s.project().raw.contains("captionFixes"));
        QVERIFY(s.undo());
        QVERIFY(captions::hasTrack(s.project()));
    }

    void burnedInAndInTheSrt()
    {
        Project p = project(media);
        FrameRenderer renderer;
        const QImage bare = renderer.render(p, {}, 0.1, QSize(640, 360));
        captions::add(p, {"clip"});
        const QImage burned = renderer.render(p, {}, 0.1, QSize(640, 360));
        QVERIFY(burned != bare);
        // Around 78% down, with the word being said in the highlight colour.
        int highlighted = 0, above = 0;
        for (int y = 0; y < 360; ++y)
            for (int x = 0; x < 640; ++x) {
                const QColor c = burned.pixelColor(x, y);
                const bool lit = c.red() > 230 && c.green() > 190 && c.green() < 235 && c.blue() < 100;
                highlighted += lit && y > 240;
                above += c != bare.pixelColor(x, y) && y < 200;
            }
        QVERIFY(highlighted > 20);
        QCOMPARE(above, 0);
        QVERIFY(captionsSrt(p, {}).startsWith("1\n00:00:00,000 --> "));
        QVERIFY(captionsSrt(p, {}).contains("Hello there."));
        captions::setHidden(p, true);
        QCOMPARE(renderer.render(p, {}, 0.1, QSize(640, 360)), bare);
        QVERIFY(captionsSrt(p, {}).isEmpty());
        QVERIFY(!unsupportedFeatures(p).contains("Captions"));
    }

    void realSpeech_data()
    {
        QTest::addColumn<QString>("language");
        QTest::addColumn<QString>("variable");
        QTest::addColumn<QString>("said");
        QTest::newRow("es") << "es" << "MOGA_SPEECH_ES"
            << "Hola a todos y bienvenidos al canal. Hoy vamos a editar un vídeo en la computadora. Primero importamos "
               "los clips, después cortamos las pausas y al final agregamos subtítulos.";
        QTest::newRow("en-auto") << "auto" << "MOGA_SPEECH_EN"
            << "Hello everyone and welcome to the channel. Today we are going to edit a video on the computer. First "
               "we import the clips, then we cut the pauses, and at the end we add captions.";
    }

    void realSpeech()
    {
        QFETCH(QString, language);
        QFETCH(QString, variable);
        QFETCH(QString, said);
        const QString model = qEnvironmentVariable("MOGA_WHISPER_MODEL");
        const QString wav = qEnvironmentVariable(variable.toLatin1().constData());
        if (!speech::available() || model.isEmpty() || wav.isEmpty())
            QSKIP("set MOGA_WHISPER_MODEL and the speech sample to run real recognition");

        QFile header(wav); // canonical PCM WAV, as SAPI writes it: the byte rate is at offset 28
        QVERIFY(header.open(QIODevice::ReadOnly));
        const QByteArray head = header.read(46);
        const double seconds = double(header.size() - 46) / qFromLittleEndian<quint32>(head.constData() + 28);
        std::atomic<bool> cancel{false};
        double last = 0;
        QElapsedTimer clock;
        clock.start();
        const auto r = speech::transcribe(wav, seconds, model, language, cancel, [&last](double p) { last = p; });
        const double took = clock.elapsed() / 1000.0;
        QVERIFY2(r.ok, qPrintable(r.error));
        const double score = accuracy(said, r.transcript.text());
        qInfo("%s: %.1fs of speech in %.1fs (%.2fx real time, model load included), words %.0f%%: %s",
              QTest::currentDataTag(), seconds, took, seconds / took, score * 100, qPrintable(r.transcript.text()));
        QVERIFY(score > 0.8);
        QVERIFY(last > 0);
        double at = 0;
        for (const auto &w : r.transcript.words) {
            QVERIFY(w.start >= at - 0.5 && w.end >= w.start && w.end <= seconds + 0.1);
            at = w.start;
        }
        std::atomic<bool> stop{true};
        QVERIFY(speech::transcribe(wav, seconds, model, language, stop).cancelled);
    }

    void withoutAModelItSaysSo()
    {
        std::atomic<bool> cancel{false};
        const auto r = speech::transcribe(media, 1, dir.filePath("none.bin"), "auto", cancel);
        QVERIFY(!r.ok && !r.error.isEmpty());
        QVERIFY(speech::findModel(dir.filePath("none.bin")).isEmpty());
        QCOMPARE(speech::languageCode("es-EC"), QString("es"));
        QCOMPARE(speech::languageCode(""), QString("auto"));
    }
};

QTEST_MAIN(TestCaptions)
#include "tst_captions.moc"
