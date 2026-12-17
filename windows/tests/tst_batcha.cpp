// Batch A of the Mac parity work: the clip clipboard, "Show time as", the marker panel and the Sequence
// settings, at the level of the editing session (no GUI).
#include "editsession.h"
#include "timeformat.h"

#include <QTest>

#include <algorithm>
#include <cmath>

using namespace moga;

namespace {

MediaAsset asset(const QString &name, const QString &kind, double duration, bool sound = false)
{
    MediaAsset a;
    a.path = QStringLiteral("/no/existe/") + name;
    a.name = name;
    a.kind = kind;
    a.duration = duration;
    a.width = kind == "audio" ? 0 : 1280;
    a.height = kind == "audio" ? 0 : 720;
    a.fps = kind == "video" ? 30 : 0;
    a.hasAudio = sound || kind == "audio";
    return a;
}

const Clip *clip(const EditSession &s, const QString &id)
{
    for (const Clip &c : s.project().clips)
        if (c.id == id)
            return &c;
    return nullptr;
}

QString v(const EditSession &s, int i) { return s.project().videoTracks.at(i).id; }
QString au(const EditSession &s, int i) { return s.project().audioTracks.at(i).id; }

bool noOverlaps(const QList<Clip> &clips)
{
    for (const Clip &a : clips)
        for (const Clip &b : clips)
            if (a.id != b.id && a.trackId == b.trackId && a.start < b.end() - 1e-6 && b.start < a.end() - 1e-6)
                return false;
    return true;
}

} // namespace

class BatchA : public QObject {
    Q_OBJECT

private slots:
    // ---- Show time as ---------------------------------------------------------------------------
    void timeStyles()
    {
        QCOMPARE(formatTime(5.5, 30, TimeStyle::Timecode), QString("00:00:05:15"));
        QCOMPARE(formatTime(5.5, 30, TimeStyle::Simple), QString("0:05.50"));
        QCOMPARE(formatTime(3725.25, 25, TimeStyle::Timecode), QString("01:02:05:06"));
        QCOMPARE(formatTime(3725.25, 25, TimeStyle::Simple), QString("1:02:05.25"));
        QCOMPARE(formatTime(-1, 30, TimeStyle::Simple), QString("0:00.00"));
        QCOMPARE(formatTime(std::nan(""), 30, TimeStyle::Timecode), QString("00:00:00:00"));
        QCOMPARE(formatTime(1, 0, TimeStyle::Timecode), QString("00:00:01:00")); // a bad rate falls back to 30
        QCOMPARE(timeStyleFromName("simple"), TimeStyle::Simple);
        QCOMPARE(timeStyleFromName("nada"), TimeStyle::Timecode);
        QCOMPARE(timeStyleName(TimeStyle::Simple), QString("simple"));
        QCOMPARE(formatTimeShort(65.4), QString("1:05"));
        QCOMPARE(formatTimeShort(3605), QString("1:00:05"));
        // The ruler: simple style drops the hundredths from one second up, as the Mac does.
        QCOMPARE(formatRulerLabel(5, 1, 30, TimeStyle::Simple), QString("0:05"));
        QCOMPARE(formatRulerLabel(5.5, 0.5, 30, TimeStyle::Simple), QString("0:05.50"));
        QCOMPARE(formatRulerLabel(5.5, 0.5, 30, TimeStyle::Timecode), QString("00:00:05:15"));
    }

    void timeParsing()
    {
        const auto timecode = [](const char *t) { return parseTime(QString::fromLatin1(t), 30, TimeStyle::Timecode); };
        const auto simple = [](const char *t) { return parseTime(QString::fromLatin1(t), 30, TimeStyle::Simple); };
        QCOMPARE(*timecode("00:00:05:15"), 5.5);
        QCOMPARE(*timecode("1:02:03"), 1863.0 / 30);        // frames 3, seconds 2, minutes 1, counted from the right
        QCOMPARE(*timecode("1000"), 10.0);                        // digits in pairs: 10 seconds
        QCOMPARE(*timecode("15"), 0.5);
        QVERIFY(!timecode("hola"));
        QVERIFY(!timecode(""));
        QVERIFY(!timecode("1:2:3:4:5"));
        QVERIFY(!timecode("123456789"));
        QCOMPARE(*simple("0:05.50"), 5.5);
        QCOMPARE(*simple("1:05"), 65.0);
        QCOMPARE(*simple("1:02:03"), 3723.0);
        // Whatever it shows can be typed back.
        for (const double t : {0.0, 5.5, 61.2, 3725.0}) {
            QCOMPARE(*parseTime(formatTime(t, 30, TimeStyle::Simple), 30, TimeStyle::Simple), std::round(t * 100) / 100);
            QVERIFY(std::abs(*parseTime(formatTime(t, 30, TimeStyle::Timecode), 30, TimeStyle::Timecode) - t) < 1.0 / 60);
        }
    }

    // ---- Clipboard ------------------------------------------------------------------------------
    void copyPasteKeepsOffsetsAndTracks()
    {
        EditSession s;
        const QString film = s.addAsset(asset("film.mp4", "video", 10, true));
        const QString a = s.addClip(film, v(s, 0), 1);     // video + its audio, 1..11
        const QString b = s.addTitle("Hola", 4, 2, v(s, 1)); // 4..6 on V2
        QVERIFY(!a.isEmpty() && !b.isEmpty());
        const int before = s.project().clips.size();

        const ClipBoard board = s.copyClips({a, b});
        QCOMPARE(board.clips.size(), 3); // the audio partner comes along
        QCOMPARE(board.assets.size(), 1);
        double first = 1e9;
        for (const Clip &c : board.clips)
            first = std::min(first, c.start);
        QCOMPARE(first, 0.0); // measured from the earliest
        QVERIFY(!s.canUndo() || s.undoName() != "Paste");

        const QStringList made = s.pasteClips(board, 20);
        QCOMPARE(made.size(), 3);
        QCOMPARE(s.project().clips.size(), before + 3);
        QCOMPARE(s.undoName(), QString("Paste"));
        const Clip *videoCopy = nullptr, *titleCopy = nullptr, *audioCopy = nullptr;
        for (const QString &id : made) {
            const Clip *c = clip(s, id);
            QVERIFY(c);
            QVERIFY(c->id != a && c->id != b);
            if (c->kind == "video") videoCopy = c;
            if (c->kind == "text") titleCopy = c;
            if (c->kind == "audio") audioCopy = c;
        }
        QVERIFY(videoCopy && titleCopy && audioCopy);
        QCOMPARE(videoCopy->start, 20.0);        // the earliest lands on the playhead
        QCOMPARE(titleCopy->start, 23.0);        // 4 - 1 = 3 seconds later, as before
        QCOMPARE(videoCopy->trackId, v(s, 0));   // each on its own track
        QCOMPARE(titleCopy->trackId, v(s, 1));
        QCOMPARE(audioCopy->trackId, au(s, 0));
        QCOMPARE(videoCopy->linkId.has_value(), true);
        QCOMPARE(videoCopy->linkId, audioCopy->linkId); // the pair stays linked...
        QVERIFY(videoCopy->linkId != clip(s, a)->linkId); // ...to each other, not to the originals
        QCOMPARE(titleCopy->text(), QString("Hola"));
        QVERIFY(noOverlaps(s.project().clips));

        // One undo step takes all of it back; redo puts it again.
        QVERIFY(s.undo());
        QCOMPARE(s.project().clips.size(), before);
        QVERIFY(s.redo());
        QCOMPARE(s.project().clips.size(), before + 3);
    }

    void pasteOverwritesWhatIsThere()
    {
        EditSession s;
        const QString img = s.addAsset(asset("foto.png", "image", 0));
        const QString first = s.addClip(img, v(s, 0), 0); // 0..5
        const ClipBoard board = s.copyClips({first});
        const QStringList made = s.pasteClips(board, 2); // 2..7 over the original's tail
        QCOMPARE(made.size(), 1);
        QVERIFY(noOverlaps(s.project().clips));
        QCOMPARE(clip(s, first)->duration, 2.0); // trimmed where the paste begins
        QCOMPARE(clip(s, made.first())->start, 2.0);
    }

    void pasteIntoAnotherProject()
    {
        EditSession from;
        const QString film = from.addAsset(asset("film.mp4", "video", 10));
        const QString clipId = from.addClip(film, v(from, 0), 3);
        const ClipBoard board = from.copyClips({clipId});

        EditSession to; // does not know the media
        QVERIFY(to.project().assets.isEmpty());
        const QStringList made = to.pasteClips(board, 0);
        QCOMPARE(made.size(), 1);
        QCOMPARE(to.project().assets.size(), 1);     // the media came along
        QCOMPARE(clip(to, made.first())->assetId, std::optional<QString>(film));
        QCOMPARE(clip(to, made.first())->trackId, v(to, 0)); // same place in the stack

        // Pasting again does not duplicate the media.
        QCOMPARE(to.pasteClips(board, 20).size(), 1);
        QCOMPARE(to.project().assets.size(), 1);

        // A project that has the same file under another id uses its own.
        EditSession other;
        MediaAsset mine = asset("film.mp4", "video", 10);
        const QString mineId = other.addAsset(mine);
        QVERIFY(mineId != film);
        const QStringList viaPath = other.pasteClips(board, 0);
        QCOMPARE(viaPath.size(), 1);
        QCOMPARE(other.project().assets.size(), 1);
        QCOMPARE(clip(other, viaPath.first())->assetId, std::optional<QString>(mineId));
    }

    void lockedTracksAreNotCopiedOrPastedOnto()
    {
        EditSession s;
        const QString img = s.addAsset(asset("foto.png", "image", 0));
        const QString on0 = s.addClip(img, v(s, 0), 0);
        const ClipBoard board = s.copyClips({on0});
        QVERIFY(s.setTrackFlag(v(s, 0), TrackFlag::Locked, true));
        QVERIFY(s.copyClips({on0}).isEmpty()); // a clip on a locked track cannot be copied
        // The track the clip came from is locked now: the paste goes to the next open track.
        const QStringList made = s.pasteClips(board, 10);
        QCOMPARE(made.size(), 1);
        QCOMPARE(clip(s, made.first())->trackId, v(s, 1));
        QVERIFY(s.setTrackFlag(v(s, 1), TrackFlag::Locked, true));
        const QStringList more = s.pasteClips(board, 30); // nothing open: a new track
        QCOMPARE(more.size(), 1);
        QCOMPARE(s.project().videoTracks.size(), 3);
        QCOMPARE(clip(s, more.first())->trackId, v(s, 2));
        // Nothing to paste, bad times.
        QVERIFY(s.pasteClips(ClipBoard{}, 0).isEmpty());
        QVERIFY(s.pasteClips(board, std::nan("")).isEmpty());
        QVERIFY(s.pasteClips(board, -1).isEmpty());
    }

    void cutIsCopyThenDelete()
    {
        EditSession s;
        const QString img = s.addAsset(asset("foto.png", "image", 0));
        const QString a = s.addClip(img, v(s, 0), 0);
        const ClipBoard board = s.copyClips({a});
        QVERIFY(s.deleteClips({a}, false));
        QVERIFY(s.project().clips.isEmpty());
        QCOMPARE(s.pasteClips(board, 4).size(), 1);
        QCOMPARE(s.project().clips.size(), 1);
        QCOMPARE(s.project().clips.first().start, 4.0);
    }

    void pastedMattesFollowTheCopies()
    {
        EditSession s;
        const QString solid = s.addSolid(0, {1, 0, 0, 1}, 5, v(s, 0));
        const QString above = s.addTitle("m", 0, 5, v(s, 1));
        QVERIFY(s.setMatte(above, solid, "alpha"));
        const ClipBoard board = s.copyClips({solid, above});
        const QStringList made = s.pasteClips(board, 20);
        QCOMPARE(made.size(), 2);
        QString copiedSolid, copiedTitle;
        for (const QString &id : made)
            (clip(s, id)->kind == "solid" ? copiedSolid : copiedTitle) = id;
        QCOMPARE(clip(s, copiedTitle)->raw.value("matteClipID").toString(), copiedSolid);
    }

    // ---- Marker panel ---------------------------------------------------------------------------
    void markerPanel()
    {
        EditSession s;
        const QString a = s.addMarker(2);
        const QString b = s.addMarker(6, "Corte", "red");
        QVERIFY(s.renameMarker(a, "  Intro  "));
        QCOMPARE(s.project().markers->at(0).name, QString("Intro"));
        QCOMPARE(s.undoName(), QString("Rename Marker"));
        QVERIFY(!s.renameMarker(a, "Intro"));  // no change, no step
        QVERIFY(!s.renameMarker(a, "   "));    // a marker always has a name
        QVERIFY(!s.renameMarker("nada", "x"));

        QVERIFY(s.setMarkerTint(a, "blue"));
        QCOMPARE(s.project().markers->at(0).tint, QString("blue"));
        QVERIFY(!s.setMarkerTint(a, "blue"));
        QVERIFY(!s.setMarkerTint(a, "rosa"));  // only the Mac's six colours
        QVERIFY(!s.setMarkerTint("nada", "red"));

        QVERIFY(s.moveMarker(a, 3));
        QCOMPARE(s.project().markers->at(0).time, 3.0);
        QVERIFY(!s.moveMarker(a, 6));          // one marker per frame
        QVERIFY(s.moveMarker(a, -5));          // never before zero
        QCOMPARE(s.project().markers->at(0).time, 0.0);
        QVERIFY(!s.moveMarker(a, std::nan("")));

        // Everything is undoable.
        QVERIFY(s.undo()); // move to 0
        QCOMPARE(s.project().markers->at(0).time, 3.0);
        QVERIFY(s.undo()); // move to 3
        QCOMPARE(s.project().markers->at(0).time, 2.0);
        QVERIFY(s.undo()); // tint
        QCOMPARE(s.project().markers->at(0).tint, QString("yellow"));
        QVERIFY(s.undo()); // rename
        QCOMPARE(s.project().markers->at(0).name, QString("Marker 1"));
        QVERIFY(s.removeMarker(b));
        QVERIFY(s.undo());
        QCOMPARE(s.project().markers->size(), 2);
    }

    void markerDragIsOneStep()
    {
        EditSession s;
        const QString a = s.addMarker(2);
        s.beginGesture("Move Marker");
        QVERIFY(s.moveMarker(a, 3));
        QVERIFY(s.moveMarker(a, 4)); // the total movement, not on top of the last call
        QVERIFY(s.moveMarker(a, 5));
        s.commitGesture();
        QCOMPARE(s.project().markers->at(0).time, 5.0);
        QVERIFY(s.undo());
        QCOMPARE(s.project().markers->at(0).time, 2.0); // one step for the whole drag
    }

    // ---- Sequence -------------------------------------------------------------------------------
    void sequenceSettingsAreUndoable()
    {
        EditSession s;
        const double fps = s.project().fps;
        QVERIFY(s.setSequence(3840, 2160, fps));
        QCOMPARE(s.project().width, 3840);
        QVERIFY(s.setSequence(3840, 2160, 23.976));
        QCOMPARE(s.project().fps, 23.976);
        QCOMPARE(s.project().width, 3840); // changing the rate leaves the size
        QCOMPARE(s.activeComposition().fps, 23.976); // the open timeline follows
        QVERIFY(s.undo());
        QCOMPARE(s.project().fps, fps);
        QVERIFY(s.undo());
        QCOMPARE(s.project().width, 1920);
        QVERIFY(!s.setSequence(1920, 1080, 5000)); // refused, no step
        QVERIFY(!s.setSequence(99999, 1080, 30));
    }

    void sequenceCameraAndLightSwitches()
    {
        EditSession s;
        QVERIFY(!s.cameraData({}).value("enabled").toBool());
        QVERIFY(s.setCamera({}, "enabled", true));
        QVERIFY(s.cameraData({}).value("enabled").toBool());
        QVERIFY(s.activeComposition().raw.value("camera3D").toObject().value("enabled").toBool()); // what the renderer reads
        QVERIFY(!s.setCamera({}, "enabled", true)); // no change, no step
        QVERIFY(s.setLight({}, "enabled", true));
        QVERIFY(s.activeComposition().raw.value("light3D").toObject().value("enabled").toBool());
        QVERIFY(s.undo()); // light
        QVERIFY(!s.lightData({}).value("enabled").toBool());
        QVERIFY(s.undo()); // camera
        QVERIFY(!s.cameraData({}).value("enabled").toBool());
    }
};

QTEST_GUILESS_MAIN(BatchA)
#include "tst_batcha.moc"
