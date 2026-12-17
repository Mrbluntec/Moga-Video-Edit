// Batch B of the Mac parity work (timeline gestures) at the level of the editing session: Sticky Edges
// and the stretch a transition covers. The pointer gestures themselves are checked by --selftest.
#include "editsession.h"

#include <QTest>

using namespace moga;

namespace {

MediaAsset video(double duration = 20)
{
    MediaAsset a;
    a.path = QStringLiteral("/no/existe/v.mp4");
    a.name = QStringLiteral("v.mp4");
    a.kind = QStringLiteral("video");
    a.duration = duration;
    a.width = 1280;
    a.height = 720;
    a.fps = 30;
    a.hasAudio = true;
    return a;
}

Clip clip(const EditSession &s, const QString &id)
{
    for (const Clip &c : s.project().clips)
        if (c.id == id)
            return c;
    return {};
}

Clip soundOf(const EditSession &s, const QString &id)
{
    const Clip v = clip(s, id);
    for (const Clip &c : s.project().clips)
        if (c.id != id && c.linkId == v.linkId)
            return c;
    return {};
}

} // namespace

class Gestures : public QObject {
    Q_OBJECT

    // Two touching clips of 4 s on V1 (with their sound), cut from the middle of the footage.
    struct Pair {
        EditSession s;
        QString a, b;
        Pair()
        {
            const QString asset = s.addAsset(video());
            const QString track = s.project().videoTracks.first().id;
            a = s.addClip(asset, track, 0, 5.0, 4.0);
            b = s.addClip(asset, track, 4, 5.0, 4.0);
        }
    };

private slots:
    void stickyEndCarriesWhatTouches()
    {
        Pair p;
        p.s.beginGesture("Trim");
        QVERIFY(p.s.trimSticky(p.a, 3, false));
        QVERIFY(p.s.trimSticky(p.a, 2, false)); // a drag: from the state at its start
        p.s.commitGesture();
        QCOMPARE(clip(p.s, p.a).end(), 2.0);
        QCOMPARE(clip(p.s, p.b).start, 2.0);
        QCOMPARE(soundOf(p.s, p.b).start, 2.0);
        QVERIFY(p.s.undo()); // one step
        QCOMPARE(clip(p.s, p.a).end(), 4.0);
        QCOMPARE(clip(p.s, p.b).start, 4.0);
        QVERIFY(p.s.trimSticky(p.a, 6, false)); // growing pushes the neighbour
        QCOMPARE(clip(p.s, p.b).start, 6.0);
        QCOMPARE(soundOf(p.s, p.b).start, 6.0);
    }

    void stickyHeadKeepsTheStart()
    {
        Pair p;
        QVERIFY(p.s.trimSticky(p.b, 5, true)); // b is attached to a: it keeps its start and gets shorter
        QCOMPARE(clip(p.s, p.b).start, 4.0);
        QCOMPARE(clip(p.s, p.b).duration, 3.0);
        QCOMPARE(clip(p.s, p.b).sourceStart, 6.0);
    }

    void stickyHeadWithNothingBeforeTrimsFreely()
    {
        EditSession s;
        const QString a = s.addClip(s.addAsset(video()), s.project().videoTracks.first().id, 2, 5.0, 4.0);
        QVERIFY(s.trimSticky(a, 3, true));
        QCOMPARE(clip(s, a).start, 3.0);
        QCOMPARE(clip(s, a).end(), 6.0);
        QVERIFY(!s.trimSticky(a, std::nan(""), true));
    }

    void transitionSpanFollowsTheFootage()
    {
        Pair p;
        QVERIFY(!p.s.transitionSpan(p.b));
        QVERIFY(p.s.setTransition(p.b, "dissolve", 1));
        const auto span = p.s.transitionSpan(p.b);
        QVERIFY(span);
        QCOMPARE(span->first, 3.0); // unused footage before b's In point: before the cut
        QCOMPARE(span->second, 4.0);
        QVERIFY(p.s.setTransition(p.b, "dipToBlack", 1));
        QCOMPARE(p.s.transitionSpan(p.b)->first, 3.5);
        QCOMPARE(p.s.transitionSpan(p.b)->second, 4.5);
    }
};

QTEST_GUILESS_MAIN(Gestures)
#include "tst_gestures.moc"
