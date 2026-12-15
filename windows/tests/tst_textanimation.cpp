#include "editsession.h"
#include "projectio.h"
#include "renderer.h"
#include "textanimation.h"
#include <QTest>

using namespace moga;

class TestTextAnimation : public QObject {
    Q_OBJECT
private slots:
    void timing()
    {
        TextAnimation anim(QJsonObject{{"animateOut",true},{"stagger",.25}});
        QCOMPARE(anim.amount(0,3,.25,4),.5);
        QCOMPARE(anim.amount(1,3,.25,4),0.);
        QCOMPARE(anim.amount(0,3,3.5,4),0.);
        QCOMPARE(anim.amount(2,3,3.5,4),1.);
    }
    void render_data()
    {
        QTest::addColumn<QString>("preset");
        QTest::addColumn<QString>("unit");
        for (const QString &preset : QStringList{"rise","drop","slide","fade","typewriter","pop"})
            for (const QString &unit : QStringList{"character","word","line"})
                QTest::newRow(qPrintable(preset+unit)) << preset << unit;
    }
    void render()
    {
        QFETCH(QString,preset);
        QFETCH(QString,unit);
        EditSession s;
        s.newProject(640,360,30);
        const QString id = s.addTitle("Hola mundo\nMoga",0,5);
        QVERIFY(!s.setTitleStyle(id,{{"anim.preset","unknown"}}));
        QVERIFY(s.setTitleStyle(id,{{"anim.preset",preset},{"anim.unit",unit},{"anim.stagger",.12},{"anim.animateOut",true}}));
        QString error;
        const auto doc = parseDocument(serializeDocument(s.document()), &error);
        QVERIFY2(doc.has_value(),qPrintable(error));
        FrameRenderer renderer;
        auto frame = [&](double t) { return renderer.render(doc->project,{},t,QSize(640,360)); };
        const auto start = frame(0), first = frame(.1), full = frame(2.5);
        QVERIFY(!start.isNull());
        QVERIFY(start != first);
        QVERIFY(first != full);
        QVERIFY(full != frame(4.95));
        QVERIFY(s.setTitleStyle(id,{{"anim.preset",""}}));
        QVERIFY(s.undo());
        QCOMPARE(renderer.render(s.project(),{},.1,QSize(640,360)),first);
    }
};
QTEST_MAIN(TestTextAnimation)
#include "tst_textanimation.moc"