#include "blend.h"
#include "editsession.h"
#include "renderer.h"

#include <QTest>

using namespace moga;

class BlendTest : public QObject {
    Q_OBJECT

private slots:
    void modes()
    {
        EditSession session;
        session.newProject(320, 180, 30);
        const QString id = session.addSolid(0);
        QVERIFY(!id.isEmpty());
        QVERIFY(!session.setBlendMode(id, "unknown"));
        QVERIFY(session.setBlendMode(id, "hue"));
        QVERIFY(!session.setBlendMode(id, "hue"));
        QVERIFY(session.undo());
        QVERIFY(!session.project().clips.first().raw.contains("blend"));
        QVERIFY(session.redo());
        QCOMPARE(session.project().clips.first().raw.value("blend").toString(), QString("hue"));
        QVERIFY(session.setBlendMode(id, "normal"));
        QVERIFY(!session.project().clips.first().raw.contains("blend"));
    }

    void pixels()
    {
        Project p;
        p.width = 32;
        p.height = 32;
        p.fps = 30;
        const auto solid = [&](QString id, QColor color) {
            Track t;
            t.id = id;
            t.kind = "video";
            p.videoTracks.append(t);
            Clip c;
            c.id = "clip-" + id;
            c.kind = "solid";
            c.trackId = id;
            c.start = 0;
            c.duration = 1;
            c.raw["color"] = QJsonObject{{"r", color.redF()}, {"g", color.greenF()},
                                         {"b", color.blueF()}, {"a", 1}};
            p.clips.append(c);
        };
        solid("V1", QColor(80, 120, 160));
        solid("V2", QColor(194, 110, 68));

        // Analytical results in BlendMode.swift order. Allow Qt raster rounding.
        const QList<QColor> expected{
            {194,110,68}, {80,110,68}, {61,52,43}, {25,0,0}, {194,120,160}, {213,178,185},
            {255,211,218}, {255,230,228}, {122,104,116}, {113,111,132}, {171,104,85},
            {114,10,92}, {152,126,143}, {153,99,73}, {61,124,187}, {176,92,50}, {98,138,178}
        };
        FrameRenderer renderer;
        const auto &modes = EditSession::blendModes();
        QCOMPARE(modes.size(), expected.size());
        for (qsizetype i = 0; i < modes.size(); ++i) {
            p.clips.last().raw["blend"] = modes[i];
            QVERIFY2(unsupportedFeatures(p).isEmpty(), qPrintable(modes[i]));
            const QColor got = renderer.render(p, {}, 0.5, QSize(32,32)).pixelColor(16,16);
            const QColor want = expected[i];
            QVERIFY2(qAbs(got.red()-want.red()) <= 2 && qAbs(got.green()-want.green()) <= 2
                     && qAbs(got.blue()-want.blue()) <= 2 && got.alpha() == 255,
                     qPrintable(modes[i] + ": " + got.name() + " expected " + want.name()));
        }
    }

    void transparentPrecomp()
    {
        QImage dst(1, 1, QImage::Format_ARGB32_Premultiplied);
        QImage src(1, 1, QImage::Format_ARGB32_Premultiplied);
        dst.fill(Qt::transparent);
        src.fill(QColor(255, 0, 0, 128));
        blend::composite(dst, src, blend::Mode::Hue, 0.5);
        QCOMPARE(dst.pixel(0, 0), qRgba(64, 0, 0, 64));
        src.fill(Qt::transparent);
        blend::composite(dst, src, blend::Mode::Color, 1);
        QCOMPARE(dst.pixel(0, 0), qRgba(64, 0, 0, 64));
    }
};

QTEST_GUILESS_MAIN(BlendTest)
#include "tst_blend.moc"
