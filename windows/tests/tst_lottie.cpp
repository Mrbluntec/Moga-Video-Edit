// Basic Lottie import: layers become clips with their place, size, colour and keyframes; what the model
// cannot hold is reported.

#include "editsession.h"
#include "lottieimport.h"
#include "renderer.h"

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

    void rejectsOtherJson()
    {
        QVERIFY(!parseLottie("{}").ok);
        QVERIFY(!parseLottie("not json").ok);
    }
};

QTEST_GUILESS_MAIN(LottieTest)
#include "tst_lottie.moc"
