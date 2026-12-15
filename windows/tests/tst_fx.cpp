#include "fxstack.h"
#include "fxcatalog.h"
#include "editsession.h"
#include "projectio.h"
#include <QTest>
using namespace moga;

class FxTest : public QObject {
    Q_OBJECT
private slots:
    void authoring() {
        EditSession s;
        const auto id=s.addSolid(0);
        QVERIFY(!s.changeEffect(id,"unknown","add"));
        QVERIFY(s.changeEffect(id,"deepGlow","add"));
        auto stack=[&]{return s.project().clips.first().raw.value("fx").toArray();};
        const auto first=stack().first().toObject().value("id").toString();
        QVERIFY(s.changeEffect(id,"invert","add"));
        QVERIFY(s.changeEffect(id,first,"down"));
        QCOMPARE(stack().first().toObject().value("kind").toString(),QString("invert"));
        QVERIFY(s.changeEffect(id,first,"amount",35));
        const auto track="fx."+first+".amount";
        QCOMPARE(s.trackValue(id,track,0),35.);
        QVERIFY(s.toggleKeyframe(id,track,0));
        QVERIFY(s.setKeyframe(id,track,1,75));
        QVERIFY(s.changeEffect(id,first,"remove"));
        QVERIFY(s.keyframes(id,track).isEmpty());
        QVERIFY(s.undo());
        QCOMPARE(s.trackValue(id,track,1),75.);
        QString error;
        const auto doc=parseDocument(serializeDocument(s.document()),&error);
        QVERIFY2(doc,qPrintable(error));
        QCOMPARE(doc->project.clips.first().raw.value("fx").toArray(),stack());
    }
    void effects_data() {
        QTest::addColumn<QString>("kind");
        QCOMPARE(fx::catalog().size(),59);
        QSet<QString> seen;
        for (const auto &item:fx::catalog()) {
            QVERIFY(!seen.contains(item.kind));
            seen.insert(item.kind);
            QTest::newRow(qPrintable(item.kind)) << item.kind;
        }
    }
    void effects() {
        QFETCH(QString,kind);
        QImage original(256,144,QImage::Format_ARGB32_Premultiplied);
        for (int y=0;y<original.height();++y)
            for (int x=0;x<original.width();++x) {
                const int a=(x<15 || y<10 || x>234 || y>129) ? 0 : x<50 ? 128 : 255;
                const auto p=(x>90&&x<130&&y>45&&y<80) ? qRgb(255,255,255)
                    : qRgb((x*7+y)%256,(x+y*5)%256,((x/7+y/9)%2)*245);
                original.setPixel(x,y,qPremultiply(qRgba(qRed(p),qGreen(p),qBlue(p),a)));
            }
        Clip c;
        c.duration=4;
        auto run=[&](double amount) {
            QJsonObject params{{"amount",amount}};
            // Neutral identity matrices and corners already outside the test picture do not exercise the kernel.
            if (kind=="channelMixer") params["rg"]=65;
            if (kind=="roundCorners") params["radius"]=50;
            c.raw["fx"]=QJsonArray{QJsonObject{{"kind",kind},{"id","TEST"},{"on",true},
                 {"values",params}}};
            auto out=original;
            fx::render(out,c,.8,.8);
            return out;
        };
        const auto out=run(80);
        QCOMPARE(out.size(),original.size());
        QCOMPARE(out.format(),original.format());
        QVERIFY2(out!=original,qPrintable(kind));
        QVERIFY(run(0)==original);
        for (int y=0;y<out.height();++y)
            for (int x=0;x<out.width();++x) {
                const auto p=out.pixel(x,y);
                if (std::max({qRed(p),qGreen(p),qBlue(p)})>qAlpha(p))
                    QFAIL("invalid premultiplied pixel");
            }
    }
};
QTEST_GUILESS_MAIN(FxTest)
#include "tst_fx.moc"
