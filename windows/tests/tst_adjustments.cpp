#include "editsession.h"
#include "projectio.h"
#include "renderer.h"
#include "clipfx.h"
#include "looks.h"
#include <QTemporaryDir>
#include <QFile>
#include <QTest>
using namespace moga;

class AdjustmentsTest : public QObject {
    Q_OBJECT
private slots:
    void roundTrip() {
        EditSession s;
        const auto id = s.addSolid(0,{},5);
        QVERIFY(s.setAdjustment(id,"grade.contrast",25));
        QCOMPARE(s.trackValue(id,"contrast",0),.5);
        QVERIFY(s.toggleKeyframe(id,"contrast",0));
        QVERIFY(s.setKeyframe(id,"contrast",2,1));
        QCOMPARE(s.trackValue(id,"contrast",2),1.);
        for (const char *track : {"exposure","saturation","color.temp","color.tint"}) {
            QVERIFY(s.toggleKeyframe(id,track,0));
            QVERIFY(s.setKeyframe(id,track,2,.5));
        }
        QVERIFY(s.setAdjustment(id,"hueSaturation.shifts.blues.hue",42));
        QVERIFY(s.setAdjustment(id,"levels.white",120));
        QVERIFY(s.setAdjustment(id,"levels.black",230));
        QVERIFY(!s.setAdjustment(id,"levels.unknown",12));
        QVERIFY(s.setAdjustment(id,"fadeInCurve",3));
        QVERIFY(s.undo());
        QVERIFY(s.redo());
        QString error;
        auto result = parseDocument(serializeDocument(s.document()),&error);
        QVERIFY2(result,qPrintable(error));
        const auto raw=result->project.clips.first().raw;
        QCOMPARE(raw["levels"]["black"].toInt(),119);
        QCOMPARE(raw["fadeInCurve"].toString(),QString("smooth"));
        QCOMPARE(raw["hueSaturation"]["shifts"]["blues"]["hue"].toDouble(),42.);
        QCOMPARE(raw["grade"]["shadows"]["x"].toDouble(-1),0.);
    }
    void pixels() {
        QImage image(3,1,QImage::Format_ARGB32);
        image.setPixel(0,0,qRgba(255,0,0,128));
        image.setPixel(1,0,qRgb(0,255,0));
        image.setPixel(2,0,qRgb(0,0,255));
        clipfx::adjustPixels(image,{{"greenScreen",QJsonObject{{"on",true}}}});
        QCOMPARE(qAlpha(image.pixel(1,0)),0);
        QCOMPARE(qBlue(image.pixel(2,0)),255);
        QJsonObject shifts{{"reds",QJsonObject{{"hue",120}}}};
        clipfx::adjustPixels(image,{{"hueSaturation",QJsonObject{{"on",true},{"shifts",shifts}}}});
        QCOMPARE(image.pixel(0,0),qRgba(0,255,0,128));
        QCOMPARE(qBlue(image.pixel(2,0)),255);
        image.fill(qRgb(64,128,192));
        clipfx::adjustPixels(image,{{"levels",QJsonObject{{"on",true},{"black",64},{"white",192}}}});
        QCOMPARE(image.pixel(0,0),qRgb(0,128,255));
    }
    void looksAndCubes() {
        QImage src(1,1,QImage::Format_ARGB32);
        src.fill(qRgba(42,120,207,123));
        QCOMPARE(looks::names().size(),15);
        for (const auto &name:looks::names()) {
            auto out=src;
            looks::apply(out,{{"look",name}});
            QVERIFY2(out!=src,qPrintable(name));
            QCOMPARE(qAlpha(out.pixel(0,0)),123);
        }
        QTemporaryDir dir;
        QFile f(dir.filePath("invert.cube"));
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("LUT_3D_SIZE 2\n1 1 1\n0 1 1\n1 0 1\n0 0 1\n1 1 0\n0 1 0\n1 0 0\n0 0 0\n");
        f.close();
        QVERIFY(looks::available(f.fileName()));
        looks::apply(src,{{"look",f.fileName()}});
        QCOMPARE(src.pixel(0,0),qRgba(213,135,48,123));
        QVERIFY(!looks::available(dir.filePath("missing.cube")));
    }
    void mask() {
        EditSession s;
        s.newProject(320,180,30);
        auto id=s.addSolid(0,{1,0,0,1});
        QVERIFY(s.setAdjustment(id,"mask.on",1));
        FrameRenderer renderer;
        auto frame=[&]{return renderer.render(s.project(),{},0,{320,180});};
        auto pic=frame();
        QCOMPARE(qRed(pic.pixel(160,90)),255);
        QCOMPARE(qRed(pic.pixel(0,0)),0);
        QVERIFY(s.setAdjustment(id,"mask.keepOutside",1));
        QCOMPARE(qRed(frame().pixel(160,90)),0);
        QVERIFY(s.setAdjustment(id,"mask.keepOutside",0));
        QVERIFY(s.setAdjustment(id,"dropShadow.color.b",1));
        QVERIFY(s.setAdjustment(id,"dropShadow.distance",90));
        QVERIFY(qBlue(frame().pixel(160,151))>60);
    }
};
QTEST_GUILESS_MAIN(AdjustmentsTest)
#include "tst_adjustments.moc"
