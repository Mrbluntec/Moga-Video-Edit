// The animated Zoom and X/Y moves, the Inspector's section copies and the Levels histogram.
#include "editsession.h"
#include "motionmove.h"
#include "renderer.h"
#include "thumbnail.h"
#include "timeline.h"

#include <QTest>

using namespace moga;

namespace {

const Clip *clip(const EditSession &s, const QString &id)
{
    for (const Clip &c : s.project().clips)
        if (c.id == id)
            return &c;
    return nullptr;
}

QJsonObject transform(const EditSession &s, const QString &id) { return clip(s, id)->raw.value("transform").toObject(); }

} // namespace

class TestMoves : public QObject {
    Q_OBJECT
private slots:
    void starters()
    {
        const QJsonObject in = moves::starter("in", 4), out = moves::starter("out", 4), both = moves::starter("inOut", 1);
        QCOMPARE(in.value("p2").toDouble(), 1.0); // a quarter of the clip
        QCOMPARE(in.value("p3").toDouble(), 4.0);
        QCOMPARE(out.value("p2").toDouble(), 0.0);
        QCOMPARE(out.value("p3").toDouble(), 3.0);
        QCOMPARE(both.value("p2").toDouble(), 0.5); // at least half a second, at most half the clip
        QCOMPARE(both.value("p3").toDouble(), 0.5);
        QCOMPARE(moves::starter("in", 60).value("p2").toDouble(), 2.0);
        QCOMPARE(moves::scaled(in, 4, 8).value("p2").toDouble(), 2.0);
    }

    void zoomTogglesAndDrives()
    {
        EditSession s;
        s.newProject(640, 360, 30);
        const QString id = s.addShape(0, "star");
        const double length = clip(s, id)->duration;
        QVERIFY(s.toggleMoves({id}, "zoom"));
        QCOMPARE(transform(s, id).value("scale").toDouble(), 2.0); // at 100 % it zooms to 200 %
        QCOMPARE(timeline::framing(*clip(s, id), 0).scale, 1.0);
        QCOMPARE(timeline::framing(*clip(s, id), length).scale, 2.0);
        FrameRenderer r;
        QVERIFY(r.render(s.project(), QString(), 0, QSize(320, 180))
                != r.render(s.project(), QString(), length - 0.1, QSize(320, 180)));

        // From 150 % to 300 %, linear, over the first half.
        QVERIFY(s.setMove({id}, "zoom", {{"mode", "in"}, {"from", 1.5}, {"p1", 0}, {"p2", length / 2}, {"p3", length},
                                         {"p4", length}, {"smooth", false}}, length, 3.0));
        QVERIFY(std::abs(timeline::framing(*clip(s, id), length / 4).scale - 2.25) < 1e-9);
        // From 100 % is the default and is left out, as the Mac writes it.
        QVERIFY(s.setMove({id}, "zoom", {{"mode", "in"}, {"from", 1.0}, {"p1", 0}, {"p2", 1}, {"p3", length}, {"p4", length}}, length));
        QVERIFY(!transform(s, id).value("zoom").toObject().contains("from"));

        QVERIFY(s.toggleMoves({id}, "zoom"));
        QVERIFY(!transform(s, id).contains("zoom"));
        QVERIFY(s.undo());
        QVERIFY(transform(s, id).value("zoom").isObject());
        QVERIFY(!s.setMove({id}, "zoom", {{"mode", "sideways"}}, length));
        QVERIFY(!s.toggleMoves({id}, "scale"));
    }

    void axisMovesFitEachClipAndTheirPicture()
    {
        EditSession s;
        s.newProject(640, 360, 30);
        const QString a = s.addShape(0, "star"), b = s.addShape(10, "star");
        QVERIFY(s.trimEnd(b, 12));
        const double la = clip(s, a)->duration, lb = clip(s, b)->duration;
        QVERIFY(la != lb);
        QVERIFY(s.toggleMoves({a, b}, "xMove"));
        QCOMPARE(transform(s, a).value("x").toDouble(), 0.25); // a centred clip gets a visible offset
        QVERIFY(s.setMove({a, b}, "xMove", {{"mode", "out"}, {"from", -0.4}, {"p1", 0}, {"p2", 0}, {"p3", la / 2}, {"p4", la}},
                          la, 0.1));
        QVERIFY(std::abs(transform(s, b).value("xMove").toObject().value("p3").toDouble() - lb / 2) < 1e-9);
        QVERIFY(std::abs(timeline::framing(*clip(s, b), 0).x - 0.1) < 1e-9);
        QVERIFY(std::abs(timeline::framing(*clip(s, b), lb).x + 0.4) < 1e-9);
        // Zoomed in, neither end shows past the picture's edge.
        QVERIFY(s.setClipProperty(a, ClipProperty::Scale, 1.2));
        QVERIFY(s.setMove({a}, "xMove", transform(s, a).value("xMove").toObject(), la, 3.0));
        QVERIFY(std::abs(transform(s, a).value("x").toDouble() - 0.1) < 1e-9);
        QVERIFY(std::abs(transform(s, a).value("xMove").toObject().value("from").toDouble() + 0.1) < 1e-9);
    }

    void sectionsPasteAndReset()
    {
        EditSession s;
        s.newProject(640, 360, 30);
        const QString a = s.addShape(0, "star"), b = s.addShape(0, "rectangle"), c = s.addShape(0, "ellipse");
        QVERIFY(s.setClipProperty(a, ClipProperty::Scale, 1.5));
        QVERIFY(s.pasteSection({b, c}, "transform", transform(s, a)));
        QCOMPARE(transform(s, b).value("scale").toDouble(), 1.5);
        QCOMPARE(transform(s, c).value("scale").toDouble(), 1.5);
        QVERIFY(s.undo()); // one step for both
        QVERIFY(transform(s, b).isEmpty() && transform(s, c).isEmpty());

        // A 3D paste never carries, nor loses, a parent.
        QString child, parent;
        for (const QString &id : {a, b, c})
            if (!s.parentCandidates(id).isEmpty()) {
                child = id;
                parent = s.parentCandidates(id).first();
            }
        QVERIFY(!parent.isEmpty() && s.setParent(child, parent));
        QVERIFY(s.pasteSection({child}, "layer3D", {{"is3D", true}, {"posZ", 50}, {"parentID", child}}));
        QCOMPARE(s.parentOf(child), parent);
        QCOMPARE(clip(s, child)->raw.value("layer3D").toObject().value("posZ").toDouble(), 50.0);
        QVERIFY(s.pasteSection({child}, "layer3D", {}));
        QCOMPARE(s.parentOf(child), parent);

        // A title's sections touch their own fields and nothing else of the style.
        const QString one = s.addTitle("One", 0, 2, QString()), two = s.addTitle("Two", 2, 2, QString());
        const auto style = [&](const QString &id) { return clip(s, id)->raw.value("text").toObject(); };
        s.change("Style", [&](Project &p) {
            for (Clip &c : p.clips)
                if (c.id == one) {
                    QJsonObject t = c.raw.value("text").toObject();
                    t.insert("size", 222);
                    t.insert("bold", true);
                    t.insert("x", 0.2);
                    t.insert("outline", QJsonObject{{"on", true}, {"width", 9}});
                    t.insert("animation", QJsonObject{{"preset", "pop"}});
                    c.raw.insert("text", t);
                }
            return true;
        });
        const auto copied = [&](const char *section) { return EditSession::sectionValues(*clip(s, one), section); };
        const QJsonObject was = style(two);
        QVERIFY(s.pasteSection({two, a}, "titleText", copied("titleText")));
        QCOMPARE(style(two).value("size").toDouble(), 222.0);
        QCOMPARE(style(two).value("string"), was.value("string"));
        QCOMPARE(style(two).value("x"), was.value("x"));
        QVERIFY(!style(two).value("outline").toObject().value("on").toBool());
        QVERIFY(s.pasteSection({two}, "titleOutline", copied("titleOutline")));
        QCOMPARE(style(two).value("outline").toObject().value("width").toDouble(), 9.0);
        QVERIFY(s.pasteSection({two}, "titleAnimation", copied("titleAnimation")));
        QCOMPARE(style(two).value("animation").toObject().value("preset").toString(), QString("pop"));
        QVERIFY(s.pasteSection({two}, "titleAnimation", {}));
        QVERIFY(!style(two).contains("animation"));
        QVERIFY(s.pasteSection({two}, "titlePosition", copied("titlePosition")));
        QCOMPARE(style(two).value("x").toDouble(), 0.2);
        QVERIFY(s.pasteSection({two}, "titlePosition", {}));
        QCOMPARE(style(two).value("x").toDouble(), 0.5);
        QVERIFY(!s.pasteSection({two}, "titleText", {}));
        QVERIFY(!s.pasteSection({a}, "titleShadow", {{"shadow", 1}})); // titles only

        // Vector masks travel as a list.
        s.change("Mask", [&](Project &p) {
            for (Clip &c : p.clips)
                if (c.id == a)
                    c.raw.insert("vectorMasks", QJsonArray{QJsonObject{{"feather", 4}}});
            return true;
        });
        QVERIFY(s.pasteSection({b}, "vectorMasks", EditSession::sectionValues(*clip(s, a), "vectorMasks")));
        QCOMPARE(clip(s, b)->raw.value("vectorMasks").toArray().size(), 1);
        QVERIFY(s.pasteSection({b}, "vectorMasks", {}));
        QVERIFY(!clip(s, b)->raw.contains("vectorMasks"));

        QVERIFY(!s.pasteSection({a}, "levels", {{"black", 20}})); // footage only
        QVERIFY(!s.pasteSection({a}, "trackId", {{"x", 1}}));     // not a section
    }

    void histogram()
    {
        QImage half(200, 100, QImage::Format_RGB32);
        half.fill(Qt::black);
        for (int y = 0; y < 100; ++y)
            for (int x = 100; x < 200; ++x)
                half.setPixelColor(x, y, Qt::white);
        const QList<double> bins = lumaHistogram(half);
        QCOMPARE(bins.size(), 64);
        QVERIFY(std::abs(bins.first() - bins.last()) <= 96);
        QVERIFY(bins.first() > 1500 && bins.at(32) < 100);
        const QImage drawn = histogramImage(bins, QSize(128, 64), Qt::white);
        QVERIFY(qAlpha(drawn.pixel(0, 32)) > 0);
        QCOMPARE(qAlpha(drawn.pixel(64, 20)), 0);
        QVERIFY(lumaHistogram({}).isEmpty());
    }
};

QTEST_GUILESS_MAIN(TestMoves)
#include "tst_moves.moc"
