#include "transitions.h"
#include <QtTest>

class TransitionTest : public QObject {
    Q_OBJECT
private slots:
    void render_data()
    {
        QTest::addColumn<QString>("name");
        for (const auto &name : QStringLiteral(
            "linearWipe blinds flash blur slide drop color_push zoom cross_zoom vertigo whip_pan "
            "spin page_peel curtain kaleidoscope heart mosaic star roll neon shatter wave_curtain "
            "glitch iris burn pixel_dissolve pinwheel diamond blinds_h checker spiral clock "
            "stripes bricks aperture box zigzag noise").split(QLatin1Char(' ')))
            QTest::newRow(qPrintable(name)) << name;
    }
    void render()
    {
        QFETCH(QString, name);
        QVERIFY(moga::transitions::supports(name));
        QImage source(127, 73, QImage::Format_ARGB32_Premultiplied);
        for (int y=0; y<source.height(); ++y)
            for (int x=0; x<source.width(); ++x)
                source.setPixel(x,y,qPremultiply(qRgba(x*2,y*3,(x+y)%256,70+x)));
        auto renderAt = [&](double t) {
            QImage frame = source;
            moga::transitions::apply(frame,name,t);
            return frame;
        };
        QImage empty(source.size(),source.format());
        empty.fill(Qt::transparent);
        QCOMPARE(renderAt(0),empty);
        QCOMPARE(renderAt(1),source);
        const QImage mid = renderAt(.47);
        QVERIFY(mid != empty && mid != source);
        QCOMPARE(mid,renderAt(.47));
        for (int y=0; y<mid.height(); ++y)
            for (int x=0; x<mid.width(); ++x) {
                const QRgb p = mid.pixel(x,y);
                QVERIFY(qRed(p)<=qAlpha(p) && qGreen(p)<=qAlpha(p) && qBlue(p)<=qAlpha(p));
            }
    }
};
QTEST_APPLESS_MAIN(TransitionTest)
#include "tst_transitions.moc"