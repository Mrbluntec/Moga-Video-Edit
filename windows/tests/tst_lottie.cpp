// Basic Lottie import: layers become clips with their place, size, colour and keyframes; what the model
// cannot hold is reported.

#include "editsession.h"
#include "lottieexport.h"
#include "lottieimport.h"
#include "renderer.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSet>
#include <QTest>

using namespace moga;

namespace {

const char *kLottie = R"({
 "v":"5.7.0","fr":30,"ip":0,"op":60,"w":400,"h":400,"nm":"t","layers":[
  {"ty":4,"nm":"ball","ip":0,"op":60,"st":0,"ks":{
     "p":{"a":1,"k":[{"t":0,"s":[100,100,0],"h":0,"o":{"x":[0.5],"y":[0.5]},"i":{"x":[0.5],"y":[0.5]}},{"t":30,"s":[300,100,0]}]},
     "a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]},"r":{"a":0,"k":0},"o":{"a":0,"k":100}},
   "shapes":[{"ty":"gr","it":[{"ty":"el","p":{"a":0,"k":[0,0]},"s":{"a":0,"k":[80,80]}},
                              {"ty":"fl","c":{"a":0,"k":[0,0,1,1]},"o":{"a":0,"k":100}},
                              {"ty":"tr","p":{"a":0,"k":[0,0]},"a":{"a":0,"k":[0,0]}}]}]},
  {"ty":4,"nm":"squiggle","ip":0,"op":60,"ks":{},"shapes":[{"ty":"sh","ks":{}},{"ty":"st"}]},
  {"ty":1,"nm":"bg","ip":0,"op":60,"sw":200,"sh":200,"sc":"#ff0000","ks":{
     "p":{"a":0,"k":[200,300,0]},"a":{"a":0,"k":[100,100,0]},"s":{"a":0,"k":[100,100,100]},"o":{"a":0,"k":100}}},
  {"ty":5,"nm":"words","ip":0,"op":60,"ks":{"p":{"a":0,"k":[200,40,0]}},
   "t":{"d":{"k":[{"s":{"t":"Hello","s":40,"fc":[1,1,1]},"t":0}]},"a":[]}}
 ]})";

} // namespace

class LottieTest : public QObject {
    Q_OBJECT
private slots:
    void importsAndRenders()
    {
        const LottieImport l = parseLottie(kLottie);
        QVERIFY2(l.ok, qPrintable(l.error));
        QCOMPARE(l.width, 400);
        QCOMPARE(l.duration, 2.0);
        QCOMPARE(l.clips.size(), 3); // the squiggle (a Bézier path with a stroke) is left out
        QVERIFY(l.omitted.join('|').contains("Bézier"));
        QVERIFY(l.omitted.join('|').contains("strokes"));

        EditSession s;
        s.newProject(400, 400, 30);
        const qsizetype tracksBefore = s.project().videoTracks.size();
        const QStringList ids = s.addImportedClips(l.clips, 0, "Import Lottie");
        QCOMPARE(ids.size(), 3);
        QCOMPARE(s.project().videoTracks.size(), tracksBefore + 3);

        FrameRenderer r;
        const QSize size(400, 400);
        const QImage first = r.render(s.project(), QString(), 0.0, size);
        // The red 200x200 square: layer anchor (100,100) at (200,300) -> its centre is at (200,300).
        QCOMPARE(first.pixel(200, 300), qRgb(255, 0, 0));
        QCOMPARE(first.pixel(120, 300), qRgb(255, 0, 0));
        QCOMPARE(first.pixel(200, 190), qRgb(0, 0, 0)); // above the square
        // The blue ball (diameter 80) starts at (100,100) and is at (300,100) after a second.
        QCOMPARE(first.pixel(100, 100), qRgb(0, 0, 255));
        QCOMPARE(first.pixel(300, 100), qRgb(0, 0, 0));
        const QImage later = r.render(s.project(), QString(), 1.0, size);
        QCOMPARE(later.pixel(300, 100), qRgb(0, 0, 255));
        QCOMPARE(later.pixel(100, 100), qRgb(0, 0, 0));
        const QImage mid = r.render(s.project(), QString(), 0.5, size);
        QCOMPARE(mid.pixel(200, 100), qRgb(0, 0, 255)); // half way (the layer draws a title too: it is white up top)
        QVERIFY(s.undo());
        QVERIFY(s.project().clips.isEmpty());
    }

    void exportRoundTrip()
    {
        EditSession s;
        s.newProject(400, 400, 30);
        const QString bg = s.addSolid(0, {0.0, 0.0, 1.0, 1.0}, 2);
        QVERIFY(!bg.isEmpty());
        const QString ball = s.addShape(0, "ellipse"); // green, 0.5 of the short side: 200 px across
        QVERIFY(!ball.isEmpty());
        QVERIFY(s.setKeyframe(ball, "x", 0.0, -0.25));
        QVERIFY(s.setKeyframe(ball, "x", 1.0, 0.25));
        QVERIFY(s.setKeyframe(ball, "opacity", 0.0, 1.0));
        QVERIFY(s.setKeyframe(ball, "opacity", 2.0, 0.5));
        const QString words = s.addTitle("Hello", 0, 2);
        QVERIFY(!words.isEmpty());
        // Things Lottie cannot hold must be reported, not dropped silently.
        const QString clip = s.addShape(0, "star");
        QVERIFY(!clip.isEmpty());
        QVERIFY(s.setShape(clip, "outline", 6.0));

        const LottieExport e = exportLottie(s.project(), QString());
        QVERIFY2(e.ok, qPrintable(e.error));
        QCOMPARE(e.layers, 4);

        // It is JSON of the structure the importer reads.
        QJsonParseError parseError;
        const QJsonDocument doc = QJsonDocument::fromJson(e.json, &parseError);
        QVERIFY2(doc.isObject(), qPrintable(parseError.errorString()));
        const QJsonObject root = doc.object();
        QCOMPARE(root.value("w").toInt(), 400);
        QCOMPARE(root.value("h").toInt(), 400);
        QCOMPARE(root.value("fr").toDouble(), 30.0);
        double end = 0; // the animation lasts until the last clip ends
        for (const Clip &c : s.project().clips)
            end = std::max(end, c.start + c.duration);
        QCOMPARE(root.value("op").toDouble(), std::round(end * 30.0));
        const QJsonArray layers = root.value("layers").toArray();
        QCOMPARE(layers.size(), 4);
        QSet<int> types;
        for (const QJsonValue &v : layers) {
            const QJsonObject l = v.toObject();
            types.insert(l.value("ty").toInt());
            QVERIFY(l.value("ks").toObject().contains("p") && l.value("ks").toObject().contains("o"));
            QVERIFY(l.value("op").toDouble() > l.value("ip").toDouble());
        }
        QCOMPARE(types, (QSet<int>{1, 4, 5}));
        // The ball's x moves, so its position is animated with keyframes.
        bool animatedPosition = false;
        for (const QJsonValue &v : layers) {
            const QJsonObject p = v.toObject().value("ks").toObject().value("p").toObject();
            animatedPosition = animatedPosition || p.value("a").toInt() == 1;
        }
        QVERIFY(animatedPosition);

        // The importer reads the file back, and the picture it makes matches the project's.
        const LottieImport back = parseLottie(e.json);
        QVERIFY2(back.ok, qPrintable(back.error));
        QCOMPARE(back.clips.size(), 4);
        QCOMPARE(back.width, 400);
        QVERIFY(back.omitted.join('|').contains("strokes")); // the star's outline: Lottie import has no strokes
        EditSession t;
        t.newProject(400, 400, 30);
        QCOMPARE(t.addImportedClips(back.clips, 0, "Import Lottie").size(), 4);
        FrameRenderer r;
        const QSize size(400, 400);
        for (const double time : {0.0, 0.5, 1.0, 1.5}) {
            const QImage a = r.render(s.project(), QString(), time, size);
            const QImage b = r.render(t.project(), QString(), time, size);
            int differing = 0;
            for (int y = 0; y < size.height(); y += 2)
                for (int x = 0; x < size.width(); x += 2) {
                    const QRgb pa = a.pixel(x, y), pb = b.pixel(x, y);
                    if (std::abs(qRed(pa) - qRed(pb)) > 24 || std::abs(qGreen(pa) - qGreen(pb)) > 24
                        || std::abs(qBlue(pa) - qBlue(pb)) > 24)
                        ++differing;
                }
            // The star's outline is the only thing the import loses (a thin ring): well under 2 % of the samples.
            QVERIFY2(differing < 200 * 200 / 50, qPrintable(QStringLiteral("t=%1: %2 samples differ").arg(time).arg(differing)));
        }
        // And the ball really moved: green at the left at 0 s, at the right after a second.
        const QImage first = r.render(t.project(), QString(), 0.0, size);
        const QImage later = r.render(t.project(), QString(), 1.0, size);
        // (it also fades to 75 % by then, over a blue background, so compare against the same pixel before it arrives)
        QVERIFY(qGreen(first.pixel(100, 200)) > qGreen(later.pixel(100, 200)) + 40);
        QVERIFY(qGreen(later.pixel(300, 200)) > qGreen(first.pixel(300, 200)) + 40);
        // Warnings: the outline is not a warning (it is exported), but the title font is.
        QVERIFY(e.warnings.join('|').contains("fonts"));
    }

    void exportWarnsAboutWhatItLeavesOut()
    {
        EditSession s;
        s.newProject(400, 400, 30);
        const QString ball = s.addShape(0, "ellipse");
        QVERIFY(!ball.isEmpty());
        QVERIFY(s.addCameraLayer(0, 2, 50, false).size() > 0);
        const LottieExport e = exportLottie(s.project(), QString());
        QVERIFY2(e.ok, qPrintable(e.error));
        QCOMPARE(e.layers, 1);
        QVERIFY(e.warnings.join('|').contains("camera"));

        EditSession empty;
        empty.newProject(400, 400, 30);
        const LottieExport none = exportLottie(empty.project(), QString());
        QVERIFY(!none.ok);
        QVERIFY(!none.error.isEmpty());
    }

    void rejectsOtherJson()
    {
        QVERIFY(!parseLottie("{}").ok);
        QVERIFY(!parseLottie("not json").ok);
    }
};

QTEST_GUILESS_MAIN(LottieTest)
#include "tst_lottie.moc"
