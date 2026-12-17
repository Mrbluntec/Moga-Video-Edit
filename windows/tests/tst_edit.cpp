#include "editsession.h"
#include "projectio.h"
#include "timeline.h"

#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QTemporaryDir>
#include <QTest>
#include <QUuid>

#include <algorithm>
#include <cmath>

using namespace moga;

namespace {

QString dataPath(const QString &name) { return QString::fromUtf8(MOGA_TEST_DATA) + QLatin1Char('/') + name; }

MediaAsset asset(const QString &kind, double duration, bool sound = false)
{
    MediaAsset a;
    a.path = QStringLiteral("/no/existe/") + kind + (sound ? "_snd.mp4" : ".mp4");
    a.name = kind;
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

QList<Clip> onTrack(const EditSession &s, const QString &trackId)
{
    QList<Clip> out;
    for (const Clip &c : s.project().clips)
        if (c.trackId == trackId)
            out.append(c);
    std::sort(out.begin(), out.end(), [](const Clip &a, const Clip &b) { return a.start < b.start; });
    return out;
}

QString partner(const EditSession &s, const QString &id)
{
    const Clip *c = clip(s, id);
    for (const Clip &o : s.project().clips)
        if (c && c->linkId && o.id != id && o.linkId == c->linkId)
            return o.id;
    return {};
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

// The non-optional stored properties of each Swift type: without any of them the Mac app's
// synthesized Codable rejects the whole project.
QStringList missing(const QJsonObject &o, const QStringList &keys, const QString &where)
{
    QStringList out;
    for (const QString &k : keys)
        if (!o.contains(k) || o.value(k).isNull())
            out.append(where + "." + k);
    return out;
}

QStringList checkTracks(const QJsonObject &o, const QString &where)
{
    QStringList out;
    for (const char *list : {"videoTracks", "audioTracks"})
        for (const QJsonValue &t : o.value(list).toArray()) {
            out += missing(t.toObject(), {"id", "kind"}, where + ".track");
            if (QUuid::fromString(t.toObject().value("id").toString()).isNull())
                out.append(where + ".track.id no es UUID");
        }
    return out;
}

QStringList checkTimeline(const QJsonObject &o, const QString &where)
{
    QStringList out = checkTracks(o, where);
    for (const QJsonValue &value : o.value("clips").toArray()) {
        const QJsonObject c = value.toObject();
        const QString at = where + ".clip";
        out += missing(c, {"id", "trackID", "kind", "start", "duration", "sourceStart", "speed", "fadeIn",
                           "fadeOut", "gainDB", "color", "text"}, at);
        out += missing(c.value("color").toObject(), {"r", "g", "b", "a"}, at + ".color");
        out += missing(c.value("text").toObject(), {"string", "fontName", "bold", "size", "color", "x", "y"},
                       at + ".text");
        if (c.contains("transform"))
            out += missing(c.value("transform").toObject(), {"scale", "x", "y"}, at + ".transform");
        if (c.contains("transitionIn"))
            out += missing(c.value("transitionIn").toObject(), {"kind", "duration"}, at + ".transitionIn");
        for (const char *key : {"id", "trackID", "assetID", "linkID", "precompID"})
            if (c.contains(key) && QUuid::fromString(c.value(key).toString()).isNull())
                out.append(at + "." + key + " no es UUID");
        const QJsonObject tracks = c.value("anim").toObject().value("tracks").toObject();
        for (const QString &name : tracks.keys())
            for (const QJsonValue &k : tracks.value(name).toObject().value("keys").toArray())
                out += missing(k.toObject(), {"t", "v"}, at + ".anim." + name);
    }
    for (const QJsonValue &m : o.value("markers").toArray())
        out += missing(m.toObject(), {"id", "time", "name", "tint"}, where + ".marker");
    return out;
}

QStringList checkSchema(const EditSession &s)
{
    const QByteArray bytes = serializeDocument(s.document());
    const QJsonObject root = QJsonDocument::fromJson(bytes).object();
    const QJsonObject p = root.value("project").toObject();
    QStringList out = missing(p, {"width", "height", "fps", "settingsLocked", "videoTracks", "audioTracks",
                                  "clips", "assets"}, "project");
    out += checkTimeline(p, "project");
    for (const QJsonValue &a : p.value("assets").toArray())
        out += missing(a.toObject(), {"id", "path", "name", "kind", "duration", "width", "height", "fps",
                                      "hasAudio"}, "asset");
    QList<QJsonObject> comps;
    for (const QJsonValue &c : p.value("compositions").toArray())
        comps.append(c.toObject());
    if (p.contains("mainCompSnapshot"))
        comps.append(p.value("mainCompSnapshot").toObject());
    for (const QJsonObject &c : std::as_const(comps)) {
        out += missing(c, {"id", "name", "width", "height", "fps", "videoTracks", "audioTracks", "clips"}, "comp");
        out += checkTimeline(c, "comp");
    }
    QString error;
    if (!parseDocument(bytes, &error))
        out.append(error);
    return out;
}

#define CHECK_SCHEMA(s) QCOMPARE(checkSchema(s), QStringList())

struct Fixture {
    EditSession s;
    QString film, sound, image, silent;
    Fixture()
    {
        film = s.addAsset(asset("video", 10, true));
        silent = s.addAsset(asset("video", 10));
        sound = s.addAsset(asset("audio", 30));
        image = s.addAsset(asset("image", 0));
        s.markSaved();
    }
};

} // namespace

class EditTest : public QObject {
    Q_OBJECT

private slots:
    void emptyProject()
    {
        EditSession s;
        QCOMPARE(s.project().videoTracks.size(), 2);
        QCOMPARE(s.project().audioTracks.size(), 2);
        QVERIFY(!s.isDirty());
        QVERIFY(!s.canUndo());
        QVERIFY(!s.undo());
        QVERIFY(!s.redo());
        CHECK_SCHEMA(s);
    }

    void assets()
    {
        EditSession s;
        const QString id = s.addAsset(asset("video", 4));
        QVERIFY(!QUuid::fromString(id).isNull());
        QVERIFY(s.isDirty());
        QVERIFY(!s.canUndo()); // importing is not a step
        MediaAsset dup = asset("video", 4);
        dup.id = id;
        QVERIFY(s.addAsset(dup).isEmpty());
        dup.id = "no-uuid";
        QVERIFY(s.addAsset(dup).isEmpty());
        QVERIFY(s.addAsset(asset("pelicula", 4)).isEmpty());
        QVERIFY(s.addAsset(asset("video", std::nan(""))).isEmpty());
        QCOMPARE(s.project().assets.size(), 1);
    }

    void addLinkedClip()
    {
        Fixture f;
        const QString id = f.s.addClip(f.film, v(f.s, 0), 1);
        QVERIFY(!id.isEmpty());
        QCOMPARE(f.s.project().clips.size(), 2);
        const Clip *a = clip(f.s, partner(f.s, id));
        QVERIFY(a);
        QCOMPARE(a->kind, QString("audio"));
        QCOMPARE(a->trackId, au(f.s, 0));
        QCOMPARE(a->start, 1.0);
        QCOMPARE(a->duration, 10.0);
        QCOMPARE(f.s.undoName(), QString("Add Clip"));
        QVERIFY(f.s.isDirty());
        CHECK_SCHEMA(f.s);
        QVERIFY(f.s.undo());
        QVERIFY(f.s.project().clips.isEmpty());
        QVERIFY(!f.s.isDirty());
        QVERIFY(f.s.redo());
        QCOMPARE(f.s.project().clips.size(), 2);
    }

    void addClipRules()
    {
        Fixture f;
        QVERIFY(f.s.addClip("nada", v(f.s, 0), 0).isEmpty());
        QVERIFY(f.s.addClip(f.film, au(f.s, 0), 0).isEmpty()); // wrong kind
        QVERIFY(f.s.addClip(f.film, v(f.s, 0), INFINITY).isEmpty());
        QVERIFY(f.s.setTrackFlag(v(f.s, 0), TrackFlag::Locked, true));
        QVERIFY(f.s.addClip(f.film, v(f.s, 0), 0).isEmpty());
        const QString img = f.s.addClip(f.image, {}, 0); // skips the locked track
        QCOMPARE(clip(f.s, img)->trackId, v(f.s, 1));
        QCOMPARE(clip(f.s, img)->duration, 5.0);
        const QString more = f.s.addClip(f.image, {}, 0); // nothing free: new track
        QCOMPARE(f.s.project().videoTracks.size(), 3);
        QCOMPARE(clip(f.s, more)->trackId, v(f.s, 2));
    }

    void overwriteSplitsUnderneath()
    {
        Fixture f;
        const QString base = f.s.addClip(f.film, v(f.s, 0), 0);
        const QString top = f.s.addClip(f.image, v(f.s, 0), 2);
        QList<Clip> row = onTrack(f.s, v(f.s, 0));
        QCOMPARE(row.size(), 3);
        QCOMPARE(row[0].id, base);
        QCOMPARE(row[0].duration, 2.0);
        QCOMPARE(row[1].id, top);
        QCOMPARE(row[2].start, 7.0);
        QCOMPARE(row[2].sourceStart, 7.0);
        QCOMPARE(row[2].duration, 3.0);
        QVERIFY(noOverlaps(f.s.project().clips));
        CHECK_SCHEMA(f.s);
    }

    void solidsAndTitles()
    {
        EditSession s;
        const QString a = s.addSolid(0, {1, 0, 0, 1});
        const QString b = s.addTitle("Hola", 0);
        const QString c = s.addTitle("Otra", 0);
        QCOMPARE(clip(s, a)->trackId, v(s, 0));
        QCOMPARE(clip(s, b)->trackId, v(s, 1));
        QCOMPARE(clip(s, c)->trackId, v(s, 0)); // first gap after
        QCOMPARE(clip(s, c)->start, 5.0);
        QCOMPARE(clip(s, b)->text(), QString("Hola"));
        QCOMPARE(s.clipProperty(a, ClipProperty::Color).toList().at(0).toDouble(), 1.0);
        QVERIFY(s.addTitle("x", 0, -1).isEmpty());
        QVERIFY(s.addSolid(0, {}, 5, au(s, 0)).isEmpty());
        CHECK_SCHEMA(s);
    }

    void tracks()
    {
        Fixture f;
        const QString t = f.s.addTrack("video");
        QCOMPARE(f.s.project().videoTracks.size(), 3);
        QVERIFY(f.s.addTrack("texto").isEmpty());
        f.s.addClip(f.image, t, 0);
        QVERIFY(f.s.setTrackFlag(t, TrackFlag::Locked, true));
        QVERIFY(!f.s.setTrackFlag(t, TrackFlag::Locked, true)); // no change, no step
        QVERIFY(!f.s.removeTrack(t));
        QVERIFY(f.s.setTrackFlag(t, TrackFlag::Locked, false));
        QVERIFY(f.s.removeTrack(t));
        QVERIFY(f.s.project().clips.isEmpty());
        QVERIFY(f.s.removeTrack(au(f.s, 1)));
        QVERIFY(!f.s.removeTrack(au(f.s, 0))); // the last one stays
        QVERIFY(f.s.setTrackFlag(au(f.s, 0), TrackFlag::Muted, true));
        QVERIFY(f.s.setTrackFlag(au(f.s, 0), TrackFlag::Solo, true));
        QVERIFY(f.s.setTrackFlag(v(f.s, 0), TrackFlag::Hidden, true));
        QVERIFY(f.s.project().audioTracks[0].muted && f.s.project().audioTracks[0].solo);
        CHECK_SCHEMA(f.s);
    }

    void moveLinked()
    {
        Fixture f;
        const QString id = f.s.addClip(f.film, v(f.s, 0), 0);
        const QString snd = partner(f.s, id);
        QVERIFY(f.s.moveClips({id}, 3));
        QCOMPARE(clip(f.s, id)->start, 3.0);
        QCOMPARE(clip(f.s, snd)->start, 3.0);
        QVERIFY(f.s.moveClips({id}, -100)); // never before zero
        QCOMPARE(clip(f.s, snd)->start, 0.0);
        QVERIFY(!f.s.moveClips({id}, -1));
        QVERIFY(f.s.moveClips({id}, 0, 1));
        QCOMPARE(clip(f.s, id)->trackId, v(f.s, 1));
        QCOMPARE(clip(f.s, snd)->trackId, au(f.s, 0)); // the sound keeps its track
        QVERIFY(f.s.moveClips({id}, 0, 5)); // at most one new track
        QCOMPARE(f.s.project().videoTracks.size(), 3);
        QCOMPARE(clip(f.s, id)->trackId, v(f.s, 2));
        QVERIFY(f.s.undo());
        QCOMPARE(f.s.project().videoTracks.size(), 2);
    }

    void moveRespectsLocks()
    {
        Fixture f;
        const QString id = f.s.addClip(f.film, v(f.s, 0), 0);
        const QString snd = partner(f.s, id);
        QVERIFY(f.s.setTrackFlag(v(f.s, 1), TrackFlag::Locked, true));
        QVERIFY(!f.s.moveClips({id}, 0, 1)); // onto a locked track
        QVERIFY(f.s.setTrackFlag(au(f.s, 0), TrackFlag::Locked, true));
        QVERIFY(f.s.moveClips({id}, 2)); // the locked partner stays
        QCOMPARE(clip(f.s, id)->start, 2.0);
        QCOMPARE(clip(f.s, snd)->start, 0.0);
        QVERIFY(!f.s.moveClips({snd}, 2));
        QVERIFY(!f.s.deleteClips({snd}));
        QVERIFY(!f.s.trimEnd(snd, 4));
        QVERIFY(f.s.splitAt(5, {snd}).isEmpty());
        QVERIFY(!f.s.setClipProperty(snd, ClipProperty::GainDB, -6));
        QCOMPARE(clip(f.s, snd)->duration, 10.0);
    }

    void moveOverwrites()
    {
        Fixture f;
        const QString a = f.s.addClip(f.silent, v(f.s, 0), 0);
        const QString b = f.s.addClip(f.image, v(f.s, 0), 12);
        QVERIFY(f.s.moveClips({b}, -10));
        QCOMPARE(clip(f.s, b)->start, 2.0);
        QCOMPARE(onTrack(f.s, v(f.s, 0)).size(), 3);
        QCOMPARE(clip(f.s, a)->duration, 2.0);
        QVERIFY(noOverlaps(f.s.project().clips));
    }

    void trimRespectsMediaAndNeighbours()
    {
        Fixture f;
        const QString id = f.s.addClip(f.film, v(f.s, 0), 5);
        const QString snd = partner(f.s, id);
        QVERIFY(!f.s.trimStart(id, 0)); // no media before the in point
        QVERIFY(!f.s.trimEnd(id, 100));  // nor after the end
        QVERIFY(f.s.trimStart(id, 7));
        QCOMPARE(clip(f.s, id)->start, 7.0);
        QCOMPARE(clip(f.s, id)->sourceStart, 2.0);
        QCOMPARE(clip(f.s, id)->duration, 8.0);
        QCOMPARE(clip(f.s, snd)->sourceStart, 2.0);
        QVERIFY(f.s.trimStart(id, 0));
        QCOMPARE(clip(f.s, id)->start, 5.0);
        QVERIFY(f.s.trimEnd(id, 9));
        QCOMPARE(clip(f.s, snd)->duration, 4.0);
        const QString next = f.s.addClip(f.image, v(f.s, 0), 11);
        QVERIFY(f.s.trimEnd(id, 100));
        QCOMPARE(clip(f.s, id)->end(), 11.0);
        QVERIFY(clip(f.s, next));
        QVERIFY(f.s.trimEnd(id, -100));
        QCOMPARE(clip(f.s, id)->duration, 1.0 / 30);
        CHECK_SCHEMA(f.s);
    }

    void trimRespectsSpeed()
    {
        Fixture f;
        const QString id = f.s.addClip(f.silent, v(f.s, 0), 0);
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Speed, 2.0));
        QCOMPARE(clip(f.s, id)->duration, 5.0);
        QVERIFY(!f.s.trimEnd(id, 8)); // all ten source seconds are in use
        QVERIFY(f.s.trimStart(id, 2));
        QCOMPARE(clip(f.s, id)->sourceStart, 4.0);
        QCOMPARE(clip(f.s, id)->duration, 3.0);
        QVERIFY(f.s.trimEnd(id, 3));
        QVERIFY(f.s.trimEnd(id, 50));
        QCOMPARE(clip(f.s, id)->duration, 3.0);
    }

    void speedRipplesTheTrack()
    {
        Fixture f;
        const QString a = f.s.addClip(f.film, v(f.s, 0), 0);
        const QString b = f.s.addClip(f.film, v(f.s, 0), 10);
        QVERIFY(f.s.setClipProperty(a, ClipProperty::Speed, 0.5));
        QCOMPARE(clip(f.s, a)->duration, 20.0);
        QCOMPARE(clip(f.s, partner(f.s, a))->duration, 20.0);
        QCOMPARE(clip(f.s, b)->start, 20.0);
        QCOMPARE(clip(f.s, partner(f.s, b))->start, 20.0);
        QVERIFY(noOverlaps(f.s.project().clips));
        const QString still = f.s.addClip(f.image, v(f.s, 1), 0);
        QVERIFY(!f.s.setClipProperty(still, ClipProperty::Speed, 2.0));
    }

    void speedRamp()
    {
        Fixture f;
        const QString a = f.s.addClip(f.film, v(f.s, 0), 0);
        const double footage =
            timeline::sourceTime(*clip(f.s, a), clip(f.s, a)->end()) - clip(f.s, a)->sourceStart;
        QVERIFY(footage > 0);
        QVERIFY(!f.s.setRamp(a, 1.0, 1.0, 1.0, 1.0, 1.0, 2.0, 2.0)); // no segment: refused
        // The default curve of a toggle: easing into half the rate over the middle of the footage.
        // The same footage stays in the clip and the timeline length follows the curve.
        QVERIFY(f.s.setRamp(a, 0.3, 0.6, 1.0, 1.0, 1.0, 0.5, 1.0));
        QJsonObject ramp = clip(f.s, a)->raw.value("ramp").toObject();
        QCOMPARE(ramp.value("inFrom").toDouble(), 0.3 * footage);
        QCOMPARE(ramp.value("inTo").toDouble(), 0.6 * footage);
        QCOMPARE(ramp.value("outFrom").toDouble(), footage);  // without an out segment it ends there
        QCOMPARE(ramp.value("startSpeed").toDouble(), 1.0);
        QCOMPARE(ramp.value("endSpeed").toDouble(), 0.5);     // the held-out end takes the middle rate
        QCOMPARE(clip(f.s, a)->speed, 0.5);                   // the middle dot drags the clip's speed
        const Clip *shown = clip(f.s, a);
        QVERIFY(std::abs(timeline::sourceTime(*shown, shown->end()) - clip(f.s, a)->sourceStart
                         - footage) < 1e-2);                  // footage kept
        QVERIFY(clip(f.s, a)->duration > footage);            // the slower rate stretches the clip
        // Taking the ramp out puts every second back at the clip's rate.
        QVERIFY(f.s.removeRamp(a));
        QVERIFY(clip(f.s, a)->raw.value("ramp").toObject().isEmpty());
        QCOMPARE(clip(f.s, a)->duration, footage / 0.5);
        QVERIFY(!f.s.removeRamp(a));
        // One undo takes the removal back: the ramp and its curve return.
        QVERIFY(f.s.undo());
        QVERIFY(clip(f.s, a)->raw.value("ramp").isObject());
        QVERIFY(clip(f.s, a)->duration > footage);
    }

    void split()
    {
        Fixture f;
        const QString id = f.s.addClip(f.film, v(f.s, 0), 0);
        QVERIFY(f.s.setClipProperty(id, ClipProperty::FadeIn, 1.0));
        QVERIFY(f.s.setClipProperty(id, ClipProperty::FadeOut, 1.0));
        const QStringList right = f.s.splitAt(4, {id});
        QCOMPARE(right.size(), 2);
        QCOMPARE(f.s.project().clips.size(), 4);
        const Clip *r = clip(f.s, right[0]);
        QCOMPARE(r->start, 4.0);
        QCOMPARE(r->sourceStart, 4.0);
        QCOMPARE(r->duration, 6.0);
        QCOMPARE(r->fadeIn, 0.0);
        QCOMPARE(r->fadeOut, 1.0);
        QCOMPARE(clip(f.s, id)->fadeOut, 0.0);
        QCOMPARE(partner(f.s, right[0]), right[1]); // the new halves are linked to each other
        QVERIFY(clip(f.s, right[0])->linkId != clip(f.s, id)->linkId);
        QVERIFY(f.s.splitAt(4).isEmpty()); // on a cut
        QVERIFY(f.s.splitAt(50).isEmpty());
        QCOMPARE(f.s.splitAt(2).size(), 2); // all under the time
        CHECK_SCHEMA(f.s);
    }

    void trackMatte()
    {
        Fixture f;
        const QString up = f.s.addClip(f.film, v(f.s, 0), 0);    // the matte lives higher
        const QString down = f.s.addClip(f.film, v(f.s, 1), 0);  // the clip cut lower
        QVERIFY(f.s.setMatte(down, up, "luma"));
        QCOMPARE(clip(f.s, down)->raw.value("matteClipID").toString(), up);
        QCOMPARE(clip(f.s, down)->raw.value("matteMode").toString(), "luma");
        QVERIFY(f.s.setMatte(down, {}, {})); // an empty id takes it out
        QCOMPARE(clip(f.s, down)->raw.value("matteClipID").toString(), "");
        QVERIFY(f.s.setMatte(down, up, {})); // nothing said: the plain alpha matte
        QCOMPARE(clip(f.s, down)->raw.value("matteMode").toString(), "alpha");
        QVERIFY(!f.s.setMatte(up, down, {})); // the matte may only look upwards
        QVERIFY(!f.s.setMatte(down, QStringLiteral("no-such"), {}));
        const QString sound = f.s.addClip(f.sound, au(f.s, 0), 0);
        QVERIFY(!f.s.setMatte(sound, up, {})); // sound has nothing the matte would cut
    }

    void particles()
    {
        Fixture f;
        const QString id = f.s.addParticles(0, "sparks");
        QVERIFY(!id.isEmpty());
        const QJsonObject spec = clip(f.s, id)->raw.value("particles").toObject();
        QCOMPARE(spec.value("sprite").toString(), "spark");
        QCOMPARE(spec.value("rate").toDouble(), 60.0);
        QCOMPARE(clip(f.s, id)->duration, 5.0);
        QVERIFY(f.s.setParticles(id, "rate", 30.0));
        QCOMPARE(clip(f.s, id)->raw.value("particles").toObject().value("rate").toDouble(), 30.0);
        QVERIFY(f.s.setParticles(id, "rate", 9000.0)); // clamped, not rejected
        QCOMPARE(clip(f.s, id)->raw.value("particles").toObject().value("rate").toDouble(), 300.0);
        QVERIFY(!f.s.setParticles(id, "sprite", "hexagon")); // no such sprite
        QVERIFY(f.s.addParticles(2, "wtf") == QString()); // no such preset
        QVERIFY(f.s.setParticles(id, "sprite", "dot"));
        QCOMPARE(clip(f.s, id)->raw.value("particles").toObject().value("sprite").toString(), "dot");
        // particles.remove (the Mac's {remove: true}): the solid stays, as a plain card.
        QVERIFY(f.s.setParticles(id, "remove", true));
        QVERIFY(!clip(f.s, id)->raw.contains("particles"));
        QVERIFY(!f.s.setParticles(id, "remove", true)); // nothing left to remove
    }

    void parenting()
    {
        EditSession s;
        const QString low = s.addSolid(0, {}, 4, v(s, 0));
        const QString high = s.addSolid(0, {}, 4, v(s, 1));
        QVERIFY(!s.setParent(low, high));  // a parent sits on a lower track
        QVERIFY(!s.setParent(low, low));   // never itself
        QVERIFY(s.setParent(high, low));
        QCOMPARE(s.parentOf(high), low);
        QCOMPARE(clip(s, high)->raw.value("layer3D").toObject().value("parentID").toString(), low);
        QVERIFY(clip(s, high)->raw.value("layer3D").toObject().value("is3D").toBool()); // like the Mac menu
        QCOMPARE(s.parentCandidates(high), QStringList{low});
        QVERIFY(s.parentCandidates(low).isEmpty());
        QVERIFY(!s.setParent(high, low)); // nothing changes
        QVERIFY(s.undo());
        QVERIFY(s.parentOf(high).isEmpty());
        QVERIFY(s.redo());
        QVERIFY(s.setParent(high, QString()));
        QVERIFY(s.parentOf(high).isEmpty());
        // A cycle is refused: a three-layer chain cannot loop back.
        s.addTrack("video");
        const QString top = s.addSolid(0, {}, 4, v(s, 2));
        QVERIFY(s.setParent(top, high));
        QVERIFY(s.setParent(high, low));
        QVERIFY(!s.setParent(low, top)); // low is on the bottom track: no candidate, and top descends from it
    }

    void motionBlurSwitches()
    {
        EditSession s;
        const QString id = s.addSolid(0, {}, 4, v(s, 0));
        QVERIFY(s.sequenceMotionBlur().isEmpty());
        QVERIFY(s.setMotionBlur({id}, true));
        QVERIFY(clip(s, id)->raw.value("motionBlur").toBool());
        QCOMPARE(s.sequenceMotionBlur().value("shutterAngle").toDouble(), 180.0); // the master came on too
        QVERIFY(s.setSequenceMotionBlur("shutterAngle", 9999));
        QCOMPARE(s.sequenceMotionBlur().value("shutterAngle").toDouble(), 720.0);
        QVERIFY(s.setSequenceMotionBlur("samples", 1));
        QCOMPARE(s.sequenceMotionBlur().value("samples").toInt(), 2);
        QVERIFY(s.setSequenceMotionBlur("enabled", false));
        QVERIFY(!s.sequenceMotionBlur().value("enabled").toBool());
        QVERIFY(!s.setSequenceMotionBlur("wobble", 1));
        QVERIFY(s.setMotionBlur({id}, false));
        QVERIFY(!clip(s, id)->raw.contains("motionBlur"));
    }

    void vectorMasks()
    {
        EditSession s;
        const QString id = s.addSolid(0, {}, 4, v(s, 0));
        QCOMPARE(s.addVectorMask(id, "wobble"), -1);
        QCOMPARE(s.addVectorMask(id, "ellipse"), 0);
        QCOMPARE(s.addVectorMask(id, "star"), 1);
        QJsonArray masks = clip(s, id)->raw.value("vectorMasks").toArray();
        QCOMPARE(masks.size(), 2);
        QCOMPARE(masks.at(0).toObject().value("path").toObject().value("vertices").toArray().size(), 4);
        QCOMPARE(masks.at(1).toObject().value("path").toObject().value("vertices").toArray().size(), 10);
        QVERIFY(s.setVectorMask(id, 0, "feather", 12));
        QVERIFY(s.setVectorMask(id, 0, "mode", "subtract"));
        QVERIFY(!s.setVectorMask(id, 0, "mode", "xor"));
        QVERIFY(s.setVectorMask(id, 0, "shape", "rectangle"));
        QCOMPARE(clip(s, id)->raw.value("vectorMasks").toArray().at(0).toObject().value("path").toObject()
                     .value("vertices").toArray().size(), 4);
        QVERIFY(s.setVectorMask(id, 1, "points", 7));
        QCOMPARE(clip(s, id)->raw.value("vectorMasks").toArray().at(1).toObject().value("path").toObject()
                     .value("vertices").toArray().size(), 14);
        QVERIFY(s.removeVectorMask(id, 0));
        QVERIFY(s.removeVectorMask(id, 0));
        QVERIFY(!clip(s, id)->raw.contains("vectorMasks"));
        QVERIFY(s.undo());
        QCOMPARE(clip(s, id)->raw.value("vectorMasks").toArray().size(), 1);
    }

    void vectorMaskStrokes()
    {
        EditSession s;
        const QString id = s.addSolid(0, {}, 4, v(s, 0));
        QCOMPARE(s.addVectorMask(id, "rectangle"), 0);
        const auto mask = [&] { return clip(s, id)->raw.value("vectorMasks").toArray().at(0).toObject(); };
        QVERIFY(s.setVectorMask(id, 0, "strokeWidth", 12));
        QVERIFY(s.setVectorMask(id, 0, "trimEnd", 60));
        QVERIFY(s.setVectorMask(id, 0, "trimEnd", 250)); // clamped
        QCOMPARE(mask().value("trimEnd").toDouble(), 100.0);
        QVERIFY(s.setVectorMask(id, 0, "trimStart", 20));
        QVERIFY(s.setVectorMask(id, 0, "dashLength", 8));
        QVERIFY(s.setVectorMask(id, 0, "taperEndLength", 40));
        QVERIFY(s.setVectorMask(id, 0, "brushHardness", 60));
        QVERIFY(s.setVectorMask(id, 0, "strokeCap", "square"));
        QVERIFY(!s.setVectorMask(id, 0, "strokeCap", "pointy"));
        QVERIFY(s.setVectorMask(id, 0, "paintStyle", "onOriginal"));
        QVERIFY(!s.setVectorMask(id, 0, "paintStyle", "wild"));
        QVERIFY(!s.setVectorMask(id, 0, "strokeColor", "not a colour"));
        QVERIFY(s.setVectorMask(id, 0, "strokeColor", "#ff0000"));
        QCOMPARE(mask().value("strokeColor").toObject().value("r").toDouble(), 1.0);
        QCOMPARE(mask().value("strokeColor").toObject().value("g").toDouble(), 0.0);
        QCOMPARE(mask().value("strokeWidth").toDouble(), 12.0);
        QCOMPARE(mask().value("paintStyle").toString(), QString("onOriginal"));
        QVERIFY(s.setVectorMask(id, 0, "strokeOpacity", 0.5));
        QVERIFY(s.setVectorMask(id, 0, "strokeColor", QString()));
        QVERIFY(!mask().contains("strokeColor"));
        QVERIFY(s.undo());
        QVERIFY(s.undo());
        QVERIFY(mask().contains("strokeColor"));
        QCOMPARE(mask().value("strokeOpacity").toDouble(), 1.0);
    }

    void keyframeAuthoring()
    {
        EditSession s;
        const QString id = s.addSolid(2, {}, 10);
        QVERIFY(!s.toggleKeyframe(id, "unknownChannel", 3)); // not an authorable track
        QVERIFY(s.toggleKeyframe(id, "scale", 3));
        QCOMPARE(s.keyframes(id, "scale").size(), 1);
        QCOMPARE(s.keyframes(id, "scale").at(0).toObject().value("t").toDouble(), 1.0);
        QCOMPARE(s.keyframes(id, "scale").at(0).toObject().value("v").toDouble(), 1.0);
        QVERIFY(s.setKeyframe(id, "scale", 7, 2.0));
        QVERIFY(s.setKeyframeEase(id, "scale", 3, "linear"));
        QVERIFY(!s.setKeyframeEase(id, "scale", 3, "wobble"));
        QCOMPARE(s.trackValue(id, "scale", 5), 1.5);
        QVERIFY(s.moveKeyframe(id, "scale", 7, 11));
        QCOMPARE(s.trackValue(id, "scale", 7), 1.5);
        QVERIFY(s.moveKeyframe(id, "scale", 11, 3)); // lands on the other key and replaces it
        QCOMPARE(s.keyframes(id, "scale").size(), 1);
        QVERIFY(s.undo());
        QCOMPARE(s.keyframes(id, "scale").size(), 2);
        CHECK_SCHEMA(s);
        QVERIFY(s.toggleKeyframe(id, "scale", 3));
        QVERIFY(s.removeKeyframe(id, "scale", 11));
        QVERIFY(s.keyframes(id, "scale").isEmpty());
        QVERIFY(!clip(s, id)->raw.contains("anim"));
    }

    void titleKeyedPositionIsAnOffset()
    {
        EditSession s;
        const QString id = s.addTitle("A", 0, 5);
        QVERIFY(s.setClipProperty(id, ClipProperty::X, 0.2));
        QVERIFY(s.toggleKeyframe(id, "x", 1));
        QCOMPARE(s.keyframes(id, "x").at(0).toObject().value("v").toDouble(), 0.0); // renderers add it to text.x
        CHECK_SCHEMA(s);
    }

    void titleStyle()
    {
        EditSession s;
        const QString id = s.addTitle("A", 0, 5);
        QVERIFY(!s.setTitleStyle(id, {{"outlineOn", false}})); // nothing to turn off
        QVERIFY(s.setTitleStyle(id, {{"outlineWidth", 100.0}}));
        QJsonObject text = clip(s, id)->raw.value("text").toObject();
        const QJsonObject outline = text.value("outline").toObject();
        QCOMPARE(outline.value("width").toDouble(), 40.0);
        QVERIFY(outline.value("on").toBool() && outline.value("color").isObject());
        QVERIFY(s.setTitleStyle(id, {{"shadowOn", true}}));
        const QJsonObject shadow = clip(s, id)->raw.value("text").toObject().value("shadow").toObject();
        for (const char *key : {"on", "color", "opacity", "blur", "distance"})
            QVERIFY(shadow.contains(QLatin1String(key)));
        QVERIFY(s.setTitleStyle(id, {{"fontName", ""}, {"bold", false}, {"size", 5000.0},
                                     {"color", QVariantList{1.0, 0.0, 0.0, 1.0}}}));
        text = clip(s, id)->raw.value("text").toObject();
        QCOMPARE(text.value("size").toDouble(), 600.0);
        QCOMPARE(text.value("color").toObject().value("g").toDouble(), 0.0);
        QVERIFY(!s.setTitleStyle(id, {{"size", "big"}}));
        QVERIFY(!s.setTitleStyle(s.addSolid(6), {{"bold", true}}));
        CHECK_SCHEMA(s);
    }

    void splitKeepsAnimationInPlace()
    {
        EditSession s;
        const QString id = s.addSolid(0, {}, 10);
        QVERIFY(s.setClipProperty(id, ClipProperty::Opacity, 0.0));
        QVERIFY(s.setClipProperty(id, ClipProperty::Opacity, 1.0, 8.0));
        const double before = s.clipProperty(id, ClipProperty::Opacity, 4.0).toDouble();
        const QStringList right = s.splitAt(4);
        QCOMPARE(right.size(), 1);
        QCOMPARE(s.clipProperty(right[0], ClipProperty::Opacity, 4.0).toDouble(), before);
        QCOMPARE(s.clipProperty(id, ClipProperty::Opacity, 4.0).toDouble(), before);
        QCOMPARE(s.clipProperty(right[0], ClipProperty::Opacity, 8.0).toDouble(), 1.0);
        CHECK_SCHEMA(s);
    }

    void remove()
    {
        Fixture f;
        const QString a = f.s.addClip(f.film, v(f.s, 0), 0);
        const QString b = f.s.addClip(f.film, v(f.s, 0), 10);
        QVERIFY(f.s.deleteClips({a}));
        QCOMPARE(f.s.project().clips.size(), 2);
        QCOMPARE(clip(f.s, b)->start, 10.0);
        QVERIFY(f.s.undo());
        QVERIFY(f.s.deleteClips({a}, true));
        QCOMPARE(clip(f.s, b)->start, 0.0);
        QCOMPARE(clip(f.s, partner(f.s, b))->start, 0.0);
        QVERIFY(!f.s.deleteClips({"nada"}));
    }

    void duplicate()
    {
        Fixture f;
        const QString a = f.s.addClip(f.film, v(f.s, 0), 0);
        const QStringList copies = f.s.duplicate({a});
        QCOMPARE(copies.size(), 2);
        QCOMPARE(clip(f.s, copies[0])->start, 10.0);
        QCOMPARE(partner(f.s, copies[0]), copies[1]);
        QVERIFY(clip(f.s, copies[0])->linkId != clip(f.s, a)->linkId);
        QVERIFY(noOverlaps(f.s.project().clips));
        CHECK_SCHEMA(f.s);
    }

    void visualProperties()
    {
        Fixture f;
        const QString id = f.s.addClip(f.silent, v(f.s, 0), 0);
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Scale, 2.0));
        QCOMPARE(clip(f.s, id)->raw.value("transform").toObject().value("scale").toDouble(), 2.0);
        QVERIFY(f.s.setClipProperty(id, ClipProperty::X, 0.25));
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Y, -0.25));
        QCOMPARE(f.s.clipProperty(id, ClipProperty::X).toDouble(), 0.25);
        CHECK_SCHEMA(f.s);
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Scale, 1.0));
        QVERIFY(f.s.setClipProperty(id, ClipProperty::X, 0.0));
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Y, 0.0));
        QVERIFY(!clip(f.s, id)->raw.contains("transform"));
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Rotation, 45.0));
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Opacity, 0.5));
        QCOMPARE(f.s.clipProperty(id, ClipProperty::Rotation).toDouble(), 45.0);
        QCOMPARE(f.s.clipProperty(id, ClipProperty::Opacity).toDouble(), 0.5);
        CHECK_SCHEMA(f.s);
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Rotation, 0.0));
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Opacity, 1.0));
        QVERIFY(!clip(f.s, id)->raw.contains("anim"));
        QVERIFY(!f.s.setClipProperty(id, ClipProperty::Opacity, 1.0));
        // Animated: a plain set refuses, one with a time adds a key.
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Opacity, 0.0));
        QVERIFY(f.s.setClipProperty(id, ClipProperty::Opacity, 1.0, 2.0));
        QVERIFY(!f.s.setClipProperty(id, ClipProperty::Opacity, 0.3));
        QCOMPARE(f.s.clipProperty(id, ClipProperty::Opacity, 1.0).toDouble(), 0.5);
        QVERIFY(!f.s.setClipProperty(id, ClipProperty::Scale, std::nan("")));
        QVERIFY(!f.s.setClipProperty(id, ClipProperty::Scale, QString("grande")));
        QVERIFY(!f.s.setClipProperty(id, ClipProperty::Text, "no es título"));
        CHECK_SCHEMA(f.s);
    }

    void otherProperties()
    {
        EditSession s;
        const QString t = s.addTitle("a");
        const QString solid = s.addSolid(10);
        QVERIFY(s.setClipProperty(t, ClipProperty::Text, "Nuevo\ntexto"));
        QCOMPARE(s.project().clipName(*clip(s, t)), QString("Nuevo texto"));
        QVERIFY(s.setClipProperty(t, ClipProperty::X, 0.2));
        QCOMPARE(clip(s, t)->raw.value("text").toObject().value("x").toDouble(), 0.7);
        QVERIFY(s.setClipProperty(t, ClipProperty::Scale, 1.5));
        QCOMPARE(s.clipProperty(t, ClipProperty::Scale).toDouble(), 1.5);
        QVERIFY(s.setClipProperty(solid, ClipProperty::Color, QVariantList{0, 1, 0, 1}));
        QVERIFY(!s.setClipProperty(solid, ClipProperty::Color, QVariantList{0, 1}));
        QVERIFY(s.setClipProperty(solid, ClipProperty::FadeIn, 100));
        QCOMPARE(clip(s, solid)->fadeIn, 5.0);
        QVERIFY(!s.setClipProperty(solid, ClipProperty::FadeOut, 3));
        QVERIFY(s.setClipProperty(solid, ClipProperty::GainDB, 99));
        QCOMPARE(clip(s, solid)->gainDB, 12.0);
        CHECK_SCHEMA(s);
    }

    void transitions()
    {
        Fixture f;
        const QString a = f.s.addClip(f.film, v(f.s, 0), 0);
        const QString b = f.s.addClip(f.film, v(f.s, 0), 10);
        QVERIFY(!f.s.setTransition(b, "inventada", 1));
        QVERIFY(!f.s.setTransition(partner(f.s, b), "dissolve", 1));
        QVERIFY(!f.s.setTransition(b, "dissolve", 0));
        // Both files are used whole, so room is made by trimming the incoming clip.
        QVERIFY(f.s.setTransition(b, "dissolve", 1));
        QCOMPARE(clip(f.s, b)->transitionIn->kind, QString("dissolve"));
        QCOMPARE(clip(f.s, b)->sourceStart, 1.0);
        QCOMPARE(clip(f.s, b)->duration, 9.0);
        QCOMPARE(clip(f.s, b)->start, clip(f.s, a)->end());
        QCOMPARE(clip(f.s, partner(f.s, b))->duration, 9.0);
        CHECK_SCHEMA(f.s);
        QVERIFY(f.s.removeTransition(b));
        QVERIFY(!clip(f.s, b)->transitionIn);
        QVERIFY(!f.s.removeTransition(b));
        QVERIFY(f.s.setTransition(b, "dipToBlack", 2));
        CHECK_SCHEMA(f.s);
    }

    void markers()
    {
        EditSession s;
        const QString a = s.addMarker(2);
        QVERIFY(!a.isEmpty());
        QCOMPARE(s.addMarker(2.001), a);
        QVERIFY(s.addMarker(3, "x", "rosa").isEmpty());
        QVERIFY(!s.addMarker(3, "Corte", "red").isEmpty());
        QCOMPARE(s.project().markers->at(0).name, QString("Marker 1"));
        CHECK_SCHEMA(s);
        QVERIFY(s.removeMarker(a));
        QCOMPARE(s.project().markers->size(), 1);
        QVERIFY(!s.removeMarker(a));
    }

    void compositions()
    {
        Fixture f;
        const QString a = f.s.addClip(f.film, v(f.s, 0), 2);
        const QString title = f.s.addTitle("fuera", 20);
        const QString comp = f.s.precompose({a}, "Intro");
        QVERIFY(!comp.isEmpty());
        QCOMPARE(f.s.project().compositions->size(), 1);
        QCOMPARE(f.s.project().clips.size(), 2);
        const Clip layer = *std::find_if(f.s.project().clips.begin(), f.s.project().clips.end(),
                                         [&](const Clip &c) { return c.precompId == comp; });
        QCOMPARE(layer.start, 2.0);
        QCOMPARE(layer.duration, 10.0);
        QCOMPARE(layer.trackId, v(f.s, 0));
        QCOMPARE(f.s.project().clipName(layer), QString("Intro"));
        CHECK_SCHEMA(f.s);

        QVERIFY(!f.s.setActiveComposition("nada"));
        QVERIFY(f.s.setActiveComposition(comp));
        QCOMPARE(f.s.activeCompositionId(), comp);
        QCOMPARE(f.s.project().clips.size(), 2);
        QCOMPARE(f.s.project().clips.first().start, 0.0);
        QCOMPARE(f.s.project().mainCompSnapshot->clips.size(), 2);
        const QString inner = f.s.addTitle("dentro", 0);
        QCOMPARE(f.s.activeComposition().clips.size(), 3);
        CHECK_SCHEMA(f.s);

        QVERIFY(f.s.setActiveComposition({}));
        QCOMPARE(f.s.project().clips.size(), 2);
        QCOMPARE(f.s.project().composition(comp)->clips.size(), 3);
        QVERIFY(clip(f.s, title));
        QVERIFY(!clip(f.s, inner));
        CHECK_SCHEMA(f.s);

        QVERIFY(f.s.renameComposition(comp, "  Cabecera "));
        QCOMPARE(f.s.project().composition(comp)->name, QString("Cabecera"));
        QVERIFY(!f.s.renameComposition(comp, "  "));
        QVERIFY(f.s.setActiveComposition(comp));
        QVERIFY(f.s.deleteComposition(comp)); // while open: back to Main first
        QVERIFY(f.s.activeCompositionId().isEmpty());
        QVERIFY(!f.s.project().compositions);
        QCOMPARE(f.s.project().clips.size(), 1);
        CHECK_SCHEMA(f.s);
        QVERIFY(f.s.undo());
        QCOMPARE(f.s.activeCompositionId(), comp);
        QCOMPARE(f.s.project().clips.size(), 3);
    }

    void removeAssetEverywhere()
    {
        Fixture f;
        const QString a = f.s.addClip(f.film, v(f.s, 0), 0);
        f.s.precompose({a});
        f.s.addClip(f.film, v(f.s, 1), 0);
        QVERIFY(f.s.removeAsset(f.film));
        QCOMPARE(f.s.project().clips.size(), 1); // the precomp layer
        QVERIFY(f.s.project().compositions->first().clips.isEmpty());
        QVERIFY(!f.s.project().asset(f.film));
        const QString late = f.s.addAsset(asset("image", 0));
        QVERIFY(f.s.undo());
        QVERIFY(f.s.project().asset(f.film));
        QVERIFY(f.s.project().asset(late)); // the library is not undone
        QVERIFY(f.s.redo());
        QVERIFY(!f.s.project().asset(f.film));
        QVERIFY(f.s.project().asset(late));
    }

    void sequence()
    {
        EditSession s;
        QVERIFY(s.setSequence(1080, 1920, 60));
        QVERIFY(s.project().settingsLocked);
        QCOMPARE(s.project().fps, 60.0);
        QVERIFY(!s.setSequence(1080, 1920, 60));
        QVERIFY(!s.setSequence(0, 10, 30));
        QVERIFY(!s.setSequence(10, 10, std::nan("")));
        CHECK_SCHEMA(s);
    }

    void gestures()
    {
        Fixture f;
        const QString a = f.s.addClip(f.silent, v(f.s, 0), 0);
        const QString b = f.s.addClip(f.image, v(f.s, 0), 20);
        f.s.markSaved();
        // Dragging across another clip and back must leave it whole.
        f.s.beginGesture("Arrastrar");
        QVERIFY(f.s.moveClips({b}, -18));
        QCOMPARE(clip(f.s, a)->duration, 2.0);
        QVERIFY(f.s.moveClips({b}, -5));
        QCOMPARE(clip(f.s, a)->duration, 10.0);
        QCOMPARE(clip(f.s, b)->start, 15.0);
        QCOMPARE(f.s.project().clips.size(), 2);
        f.s.commitGesture();
        QCOMPARE(f.s.undoName(), QString("Arrastrar"));
        QVERIFY(f.s.undo());
        QCOMPARE(clip(f.s, b)->start, 20.0);
        QVERIFY(!f.s.isDirty());

        // Two properties in one drag add up.
        f.s.beginGesture("Visor");
        QVERIFY(f.s.setClipProperty(a, ClipProperty::X, 0.1));
        QVERIFY(f.s.setClipProperty(a, ClipProperty::Y, 0.2));
        QCOMPARE(f.s.clipProperty(a, ClipProperty::X).toDouble(), 0.1);
        f.s.cancelGesture();
        QCOMPARE(f.s.clipProperty(a, ClipProperty::X).toDouble(), 0.0);
        QVERIFY(!f.s.isDirty());

        // Back where it started: no step.
        const QString last = f.s.undoName();
        f.s.beginGesture("Nada");
        QVERIFY(f.s.moveClips({b}, 3));
        QVERIFY(!f.s.moveClips({b}, 0));
        f.s.commitGesture();
        QCOMPARE(f.s.undoName(), last);
        QVERIFY(!f.s.isDirty());

        f.s.beginGesture("Recorte");
        QVERIFY(f.s.trimEnd(a, 3));
        QVERIFY(f.s.trimEnd(a, 6));
        QCOMPARE(clip(f.s, a)->duration, 6.0);
        QVERIFY(f.s.undo()); // commits, then undoes
        QCOMPARE(clip(f.s, a)->duration, 10.0);
        QVERIFY(!f.s.inGesture());
    }

    void historyLimitAndDirty()
    {
        EditSession s;
        for (int i = 0; i < 230; ++i)
            QVERIFY(!s.addTrack("video").isEmpty());
        int steps = 0;
        while (s.undo())
            ++steps;
        QCOMPARE(steps, EditSession::kUndoLimit);
        QCOMPARE(s.project().videoTracks.size(), 2 + 30);
        QVERIFY(s.isDirty());
        QVERIFY(s.redo());
        QVERIFY(!s.addTrack("audio").isEmpty());
        QVERIFY(!s.canRedo());
    }

    void editsAMacProject()
    {
        for (const char *name : {"basico.mogaproj", "precomp.mogaproj"}) {
            EditSession s;
            QString error;
            QVERIFY2(s.load(dataPath(name), &error), qPrintable(error));
            QVERIFY(!s.isDirty());
            CHECK_SCHEMA(s);
            const QJsonObject before = s.project().clips.first().raw;
            const QString first = s.project().clips.first().id;
            QVERIFY(!s.duplicate({first}).isEmpty());
            QVERIFY(!s.addTitle("Windows", 1).isEmpty());
            QCOMPARE(clip(s, first)->raw.value("color"), before.value("color"));
            CHECK_SCHEMA(s);
            QVERIFY(s.isDirty());
            QVERIFY(s.undo());
            QVERIFY(s.undo());
            QVERIFY(!s.isDirty());
        }
    }

    void saveAndReload()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QVERIFY(QDir(dir.path()).mkpath("media"));
        QVERIFY(QFile::copy(dataPath("a_clip.mp4"), dir.filePath("media/a.mp4")));
        EditSession s;
        MediaAsset a = asset("video", 5, true);
        a.path = dir.filePath("media/a.mp4");
        const QString id = s.addAsset(a);
        QVERIFY(!s.project().asset(id)->isOffline());
        s.addClip(id, {}, 0);
        QString error;
        const QString file = dir.filePath("nuevo.mogaproj");
        QVERIFY2(s.save(file, &error), qPrintable(error));
        QVERIFY(!s.isDirty());
        QCOMPARE(s.filePath(), file);
        QCOMPARE(*s.project().asset(id)->relativePath, QString("media/a.mp4"));
        EditSession t;
        QVERIFY2(t.load(file, &error), qPrintable(error));
        QCOMPARE(t.project().clips.size(), 2);
        QVERIFY(!s.save(dir.filePath("no/existe.mogaproj"), &error));
        QVERIFY(!error.isEmpty());
        // Lets the output be checked against the Mac app's own decoder.
        const QString out = qEnvironmentVariable("MOGA_EDIT_DUMP");
        if (out.isEmpty())
            return;
        Fixture f;
        const QString c = f.s.addClip(f.film, v(f.s, 0), 0);
        const QString d = f.s.addClip(f.film, v(f.s, 0), 10);
        f.s.setTransition(d, "cross_zoom", 1);
        f.s.setClipProperty(c, ClipProperty::Opacity, 0.5);
        f.s.setClipProperty(c, ClipProperty::Rotation, 15);
        f.s.setClipProperty(c, ClipProperty::Scale, 1.5);
        f.s.splitAt(4);
        f.s.addSolid(0);
        f.s.addTitle("Mac", 2);
        f.s.addClip(f.image, {}, 30);
        f.s.addMarker(1, {}, "purple");
        const QString comp = f.s.precompose({c}, "Intro");
        f.s.setActiveComposition(comp);
        f.s.addTitle("dentro");
        f.s.setTrackFlag(au(f.s, 0), TrackFlag::Muted, true);
        QVERIFY2(f.s.save(out, &error), qPrintable(error));
    }
};

QTEST_GUILESS_MAIN(EditTest)
#include "tst_edit.moc"
