#include "selftest.h"
#include "transcripts.h"

#include "probe.h"
#include "proxy.h"
#include "thumbnail.h"
#include "projectcontroller.h"
#include "startup.h"
#include "thumbnailprovider.h"

#include <QDeadlineTimer>
#include <QDir>
#include <cstdio>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonObject>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTemporaryDir>

#include <cmath>
#include <cstdio>
#include <functional>

using namespace moga;

namespace {

int failures = 0;

bool check(bool ok, const char *what)
{
    std::printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    std::fflush(stdout);
    failures += ok ? 0 : 1;
    return ok;
}

bool near(double a, double b, double tolerance = 0.05) { return std::abs(a - b) <= tolerance; }

void spin(int ms)
{
    const QDeadlineTimer deadline(ms);
    while (!deadline.hasExpired())
        QCoreApplication::processEvents(QEventLoop::AllEvents | QEventLoop::WaitForMoreEvents, 10);
}

bool waitFor(const std::function<bool()> &done, int ms)
{
    const QDeadlineTimer deadline(ms);
    while (!done() && !deadline.hasExpired())
        spin(10);
    return done();
}

// Every item of that name under `item`, walking the visual tree (Repeater delegates are not QObject children).
void findAll(QQuickItem *item, const QString &name, QList<QQuickItem *> &out)
{
    if (item->objectName() == name)
        out.push_back(item);
    for (QQuickItem *child : item->childItems())
        findAll(child, name, out);
}

QQuickItem *find(QQuickItem *item, const QString &name)
{
    if (item->objectName() == name)
        return item;
    for (QQuickItem *child : item->childItems())
        if (QQuickItem *found = find(child, name))
            return found;
    return nullptr;
}

struct Input {
    QQuickWindow *window;
    quint64 time = 0;

    Qt::KeyboardModifiers held_ = Qt::NoModifier; // for Shift/Ctrl clicks
    void mouse(QEvent::Type type, QPointF at, Qt::MouseButton button, Qt::MouseButtons held)
    {
        QMouseEvent event(type, at, at, window->mapToGlobal(at), button, held, held_);
        event.setTimestamp(time += 20);
        QCoreApplication::sendEvent(window, &event);
        QCoreApplication::processEvents();
    }
    void drag(QPointF from, QPointF to)
    {
        time += 2000; // never a double click
        mouse(QEvent::MouseButtonPress, from, Qt::LeftButton, Qt::LeftButton);
        for (int i = 1; i <= 8; ++i)
            mouse(QEvent::MouseMove, from + (to - from) * i / 8.0, Qt::NoButton, Qt::LeftButton);
        mouse(QEvent::MouseButtonRelease, to, Qt::LeftButton, Qt::NoButton);
        spin(30);
    }
    void click(QPointF at)
    {
        time += 2000;
        mouse(QEvent::MouseButtonPress, at, Qt::LeftButton, Qt::LeftButton);
        mouse(QEvent::MouseButtonRelease, at, Qt::LeftButton, Qt::NoButton);
        spin(30);
    }
    void key(int key, Qt::KeyboardModifiers modifiers = Qt::NoModifier)
    {
        for (const QEvent::Type type : {QEvent::KeyPress, QEvent::KeyRelease}) {
            QKeyEvent event(type, key, modifiers);
            QCoreApplication::sendEvent(window, &event);
        }
        spin(30);
    }
};

QList<Clip> clips(const ProjectController &c) { return c.session().activeComposition().clips; }

std::optional<Clip> clipById(const ProjectController &c, const QString &id)
{
    for (const Clip &clip : clips(c))
        if (clip.id == id)
            return clip;
    return std::nullopt;
}

std::optional<Clip> clipAt(const ProjectController &c, const QString &kind, double start)
{
    for (const Clip &clip : clips(c))
        if (clip.kind == kind && near(clip.start, start))
            return clip;
    return std::nullopt;
}

double brightness(const QImage &image)
{
    if (image.isNull())
        return 0;
    double sum = 0;
    int count = 0;
    for (int y = 0; y < image.height(); y += 8)
        for (int x = 0; x < image.width(); x += 8, ++count)
            sum += qGray(image.pixel(x, y));
    return count ? sum / count : 0;
}

// Window coordinates of a point of a clip on the timeline: `fraction` of its width.
QPointF clipPoint(const ProjectController &c, QQuickWindow *window, const QString &clipId, double fraction,
                  double offsetPixels = 0)
{
    QQuickItem *timeline = find(window->contentItem(), QStringLiteral("timeline"));
    QQuickItem *lanes = find(window->contentItem(), QStringLiteral("lanes"));
    const double pps = timeline->property("pps").toDouble();
    const double rowHeight = timeline->property("rowHeight").toDouble();
    const QVariantList rows = c.rows();
    for (int row = 0; row < rows.size(); ++row) {
        for (const QVariant &item : rows.at(row).toMap().value("clips").toList()) {
            const QVariantMap clip = item.toMap();
            if (clip.value("id").toString() != clipId)
                continue;
            const double x = (clip.value("start").toDouble() + clip.value("duration").toDouble() * fraction) * pps
                - timeline->property("scrollX").toDouble() + offsetPixels;
            const double y = (row + 0.5) * rowHeight - timeline->property("scrollY").toDouble();
            return lanes->mapToScene(QPointF(x, y));
        }
    }
    return {};
}

// Back to "everything fits", so that the points to click are inside the window.
void fitTimeline(QQuickWindow *window)
{
    QQuickItem *timeline = find(window->contentItem(), QStringLiteral("timeline"));
    QMetaObject::invokeMethod(timeline, "fit");
    spin(30);
}

double timelinePps(QQuickWindow *window)
{
    return find(window->contentItem(), QStringLiteral("timeline"))->property("pps").toDouble();
}

bool exportWithAndWait(ProjectController &c, const QVariantMap &settings)
{
    bool finished = false, ok = false;
    const auto connection = QObject::connect(&c, &ProjectController::exportFinished, [&](bool result) {
        finished = true;
        ok = result;
    });
    if (c.exportWith(settings))
        waitFor([&] { return finished; }, 120'000);
    QObject::disconnect(connection);
    return finished && ok;
}

bool exportAndWait(ProjectController &c, const QString &path, bool prores, int resolution, bool cancel)
{
    bool finished = false, ok = false;
    const auto connection = QObject::connect(&c, &ProjectController::exportFinished, [&](bool result) {
        finished = true;
        ok = result;
    });
    if (c.exportTo(QUrl::fromLocalFile(path), prores, resolution)) {
        if (cancel)
            c.cancelExport();
        waitFor([&] { return finished; }, 120'000);
    }
    QObject::disconnect(connection);
    return finished && ok;
}

} // namespace

// The timeline's pointer gestures (batch B), on a fresh project: two touching clips with their sound.
void gestureChecks(ProjectController &c, QQuickWindow *window, Input &input, const QUrl &media)
{
    window->setProperty("showHome", false);
    c.newProject(1920, 1080, 30);
    c.setPref(QStringLiteral("timeline.sticky"), false);
    c.importUrls({media});
    spin(200);
    if (!check(!c.media().isEmpty(), "gestures: import"))
        return;
    const QString asset = c.media().first().toMap().value("id").toString();
    c.addAssetToTimeline(asset, 0);
    const double length = clips(c).isEmpty() ? 0 : clips(c).first().duration;
    c.addAssetToTimeline(asset, length);
    QString v1, v2, a1;
    for (const Clip &clip : clips(c)) {
        if (clip.kind == "video")
            (near(clip.start, 0, 0.01) ? v1 : v2) = clip.id;
        else if (near(clip.start, 0, 0.01))
            a1 = clip.id;
    }
    if (!check(clips(c).size() == 4 && !v1.isEmpty() && !v2.isEmpty() && !a1.isEmpty(), "gestures: two clips with sound"))
        return;
    QQuickItem *timeline = find(window->contentItem(), QStringLiteral("timeline"));
    QQuickItem *lanes = find(window->contentItem(), QStringLiteral("lanes"));
    const double pps = lanes->width() / (length * 3);
    timeline->setProperty("zoom", pps);
    timeline->setProperty("scrollX", 0);
    spin(100);

    // Marquee and Shift/Ctrl click.
    c.clearSelection();
    input.drag(clipPoint(c, window, v2, 1.0, 40), clipPoint(c, window, a1, 0.5));
    check(c.selection().size() == 4, "marquee picks the clips it touches and their linked sound");
    input.held_ = Qt::ShiftModifier;
    input.click(clipPoint(c, window, v2, 0.5));
    check(c.selection().size() == 2 && !c.selection().contains(v2), "Shift-click takes a clip and its sound out");
    input.held_ = Qt::ControlModifier;
    input.click(clipPoint(c, window, v2, 0.5));
    check(c.selection().size() == 4, "Ctrl-click adds it back");
    input.held_ = Qt::NoModifier;
    c.clearSelection();

    // Fade dots: only set fades have one; dragging it is one undo step.
    c.select(v1, false);
    c.setClipValue("fadeIn", 1.0);
    c.setClipValue("fadeOut", 0.5);
    spin(100);
    const QPointF up(0, -12);
    QPointF dot = clipPoint(c, window, v1, 0, pps) + up;
    input.drag(dot, dot + QPointF(0.5 * pps, 0));
    check(near(clipById(c, v1)->fadeIn, 1.5, 0.1), "fade-in dot drags the fade");
    c.undo();
    check(near(clipById(c, v1)->fadeIn, 1.0, 0.01), "fade drag is one undo step");
    dot = clipPoint(c, window, v1, 1.0, -0.5 * pps) + up;
    input.drag(dot, dot - QPointF(0.5 * pps, 0));
    check(near(clipById(c, v1)->fadeOut, 1.0, 0.1), "fade-out dot drags the fade");
    c.undo();
    check(near(clipById(c, v1)->fadeOut, 0.5, 0.01), "fade-out drag is one undo step");

    // Gain line of the audio clip: 0 dB sits at 0.3 of the clip's height.
    const QPointF line = clipPoint(c, window, a1, 0.5) + QPointF(0, -7);
    input.drag(line, line + QPointF(0, 10));
    const double lowered = clipById(c, a1)->gainDB;
    check(lowered < -5, "dragging the gain line down lowers the volume");
    c.undo();
    check(near(clipById(c, a1)->gainDB, 0, 0.01), "gain drag is one undo step");
    c.redo();
    spin(50);
    const QPointF moved = line + QPointF(0, 10);
    input.time += 2000;
    for (int i = 0; i < 2; ++i) {
        input.mouse(QEvent::MouseButtonPress, moved, Qt::LeftButton, Qt::LeftButton);
        if (i == 1) // the platform sends this after the second press; the window does not make it up
            input.mouse(QEvent::MouseButtonDblClick, moved, Qt::LeftButton, Qt::LeftButton);
        input.mouse(QEvent::MouseButtonRelease, moved, Qt::LeftButton, Qt::NoButton);
    }
    spin(100);
    check(near(clipById(c, a1)->gainDB, 0, 0.01), "double-click on the gain line is 0 dB again");

    // Transition edge.
    c.select(v2, false);
    c.setTransitionKind("dissolve");
    spin(100);
    QVariantMap row;
    for (const QVariant &track : c.rows())
        for (const QVariant &item : track.toMap().value("clips").toList())
            if (item.toMap().value("id").toString() == v2)
                row = item.toMap();
    if (check(row.contains("spanFrom"), "the dissolve has a mark")) {
        const double cut = clipById(c, v2)->start;
        const bool before = row.value("spanFrom").toDouble() < cut - 0.01;
        const double edge = row.value(before ? "spanFrom" : "spanTo").toDouble();
        const QPointF at = clipPoint(c, window, v2, 0, (edge - cut) * pps);
        input.drag(at, at + QPointF((before ? -0.5 : 0.5) * pps, 0));
        check(clipById(c, v2)->transitionIn && near(clipById(c, v2)->transitionIn->duration, 1.0, 0.1),
              "dragging the transition's edge changes its length");
        c.undo();
        check(clipById(c, v2)->transitionIn && near(clipById(c, v2)->transitionIn->duration, 0.5, 0.01),
              "transition drag is one undo step");
        c.undo();
    }

    // Sticky edges: the neighbour follows the trimmed end.
    c.clearSelection();
    input.key(Qt::Key_R, Qt::ShiftModifier);
    const double end = clipById(c, v1)->end();
    const QPointF tail = clipPoint(c, window, v1, 1.0, -2);
    input.drag(tail, tail - QPointF(pps, 0));
    check(clipById(c, v1)->end() < end - 0.5 && near(clipById(c, v2)->start, clipById(c, v1)->end(), 0.01),
          "with Sticky Edges the next clip follows the trim");
    c.undo();
    check(near(clipById(c, v2)->start, end, 0.01) && near(clipById(c, v1)->end(), end, 0.01),
          "sticky trim is one undo step");
    input.key(Qt::Key_R, Qt::ShiftModifier);

    // Delete Gap: taking the first clip out leaves a gap on its track.
    const QString videoTrack = clipById(c, v2)->trackId;
    check(!c.hasGapAt(videoTrack, end * 0.5), "no gap under a clip");
    c.select(v1, false);
    c.deleteSelection(false);
    check(c.hasGapAt(videoTrack, end * 0.5) && !c.hasGapAt(videoTrack, end + 1), "a gap is found only between start and the next clip");
    c.deleteGap(videoTrack, end * 0.5);
    check(near(clipById(c, v2)->start, 0, 0.01), "Delete Gap pulls the next clip back");
    check(!c.undoName().isEmpty(), "the undo step has a name");
    c.undo();
    check(!c.redoName().isEmpty() && near(clipById(c, v2)->start, end, 0.01), "Delete Gap is one undo step");
    c.undo();

    // Property rows (U P S R T).
    const QString track = clipById(c, v1)->trackId;
    const auto propsOf = [&] {
        for (const QVariant &row : c.rows())
            if (row.toMap().value("id").toString() == track)
                return row.toMap().value("props").toList();
        return QVariantList();
    };
    c.select(v1, false);
    input.key(Qt::Key_S);
    spin(100);
    check(propsOf().size() == 1, "S reveals the Scale row");
    input.key(Qt::Key_S);
    spin(100);
    check(propsOf().isEmpty(), "S again folds it");
    input.key(Qt::Key_P);
    spin(100);
    check(propsOf().size() == 2, "P reveals both Position rows");
    c.playhead();
    c.setProperty("playhead", 0.5);
    c.togglePropKey(v1, QStringLiteral("x"));
    check(c.propAt(track, QStringLiteral("x")).value("onKey").toBool(), "the row diamond adds a key at the playhead");
    c.movePropKey(v1, QStringLiteral("x"), 0.5, 1.0);
    check(propsOf().value(0).toMap().value("keys").toList().value(0).toMap().value("local").toDouble() > 0.9, "a key can be retimed");
    c.undo();
    c.undo();
    input.key(Qt::Key_U);
    spin(100);
    check(propsOf().isEmpty(), "U shows nothing on a clip without keys");
    c.toggleTrackReveal(track);
    spin(100);
    check(propsOf().size() == 5 && find(window->contentItem(), QStringLiteral("propValue_scale")) != nullptr, "the chevron shows every property");
    c.toggleTrackReveal(track);
    spin(100);

    // Filmstrips.
    check(waitFor([&] { return find(window->contentItem(), QStringLiteral("filmFrame")) != nullptr; }, 3000),
          "video clips show a filmstrip");
    c.setPref(QStringLiteral("timeline.filmstrips"), false);
    spin(100);
    check(find(window->contentItem(), QStringLiteral("filmFrame")) == nullptr, "Strip off removes it");
    c.setPref(QStringLiteral("timeline.filmstrips"), true);
}

// Batch E: panel items dragged onto clips and the Inspector, the Adjust group and the thumbnails.
void effectChecks(ProjectController &c, QQuickWindow *window, Input &input, const QUrl &media)
{
    window->setProperty("showHome", false);
    c.newProject(1920, 1080, 30);
    c.importUrls({media});
    spin(200);
    if (!check(!c.media().isEmpty(), "effects: import"))
        return;
    c.addAssetToTimeline(c.media().first().toMap().value("id").toString(), 0);
    QString video, audio;
    for (const Clip &clip : clips(c))
        (clip.kind == "video" ? video : audio) = clip.id;
    QObject *shell = window->findChild<QObject *>("editingWorkspace");
    if (shell)
        QMetaObject::invokeMethod(shell, "applyPreset", Q_ARG(QVariant, QVariant(QStringLiteral("editing"))));
    if (shell)
        QMetaObject::invokeMethod(shell, "showPanel", Q_ARG(QVariant, QVariant(QStringLiteral("effects"))));
    spin(300);
    fitTimeline(window);
    c.clearSelection();

    QImage plain = EffectThumbProvider::sample();
    check(EffectThumbProvider::render("fx/gaussianBlur") != plain, "an effect thumbnail shows the effect");
    check(!c.colorLooks().isEmpty()
              && EffectThumbProvider::render("look/" + QString::fromUtf8(QUrl::toPercentEncoding(c.colorLooks().first())))
                     != plain,
          "a look thumbnail shows the look");

    QQuickItem *row = nullptr;
    for (const QVariant &d : c.effectCatalog()) {
        if (d.toMap().value("category").toString() != "blur")
            continue;
        row = find(window->contentItem(), "tool_fx_" + d.toMap().value("kind").toString());
        break;
    }
    if (!check(row, "effects: the first blur row is on screen"))
        return;
    const QPointF from = row->mapToScene(QPointF(row->width() / 2, row->height() / 2));
    const auto fxCount = [&] { return clipById(c, video)->raw.value("fx").toArray().size(); };
    input.drag(from, clipPoint(c, window, audio, 0.5));
    check(fxCount() == 0 && !clipById(c, audio)->raw.contains("fx"), "an effect does not land on audio");
    input.drag(from, clipPoint(c, window, video, 0.5));
    check(waitFor([&] { return fxCount() == 1; }, 1000) && c.selection().contains(video),
          "dragging an effect onto a clip applies it and picks the clip");
    c.undo();
    check(fxCount() == 0, "the effect drop is one undo step");

    QQuickItem *inspector = find(window->contentItem(), QStringLiteral("inspectorDrop"));
    if (check(inspector && inspector->isVisible(), "effects: the Inspector takes drops")) {
        spin(100);
        input.drag(from, inspector->mapToScene(QPointF(inspector->width() / 2, inspector->height() / 2)));
        check(waitFor([&] { return fxCount() == 1; }, 1000), "dropping on the Inspector applies to the picked clip");
        c.undo();
    }

    c.select(video, false);
    for (const char *name : {"Color", "Hue/Saturation", "Levels", "Mask", "Green Screen", "Vector Masks", "Drop Shadow"}) {
        const QJsonObject before = clipById(c, video)->raw;
        c.applyAdjust(QLatin1String(name));
        check(clipById(c, video)->raw != before, name);
        c.undo();
        check(clipById(c, video)->raw == before, "the adjustment is one undo step");
    }
    check(c.dropEffect("look", c.colorLooks().value(0), video).contains("applied")
              && c.dropEffect("transition", "dissolve", video).contains("added")
              && clipById(c, video)->transitionIn,
          "looks and transitions drop onto a clip");
    for (const QVariant &track : c.rows())
        for (const QVariant &item : track.toMap().value("clips").toList())
            if (item.toMap().value("id").toString() == video) {
                c.toggleTrackFlag(track.toMap().value("id").toString(), "locked");
                break;
            }
    check(!c.effectAccepts("fx", video), "a locked track takes no drop");
}

// Batch F: track level, level meters and audio scrubbing.
void audioChecks(ProjectController &c, QQuickWindow *window, Input &input, const QUrl &media)
{
    c.newProject(1920, 1080, 30);
    c.setPref(QStringLiteral("timeline.audioScrub"), false);
    c.importUrls({media});
    spin(200);
    if (!check(!c.media().isEmpty(), "audio: import"))
        return;
    c.addAssetToTimeline(c.media().first().toMap().value("id").toString(), 0);
    const auto gain = [&] { return c.session().activeComposition().audioTracks.first().gainDB; };
    const QString track = c.session().activeComposition().audioTracks.first().id;
    spin(150);
    QQuickItem *pill = find(window->contentItem(), QStringLiteral("trackGain_A1"));
    if (check(pill, "audio: the track header has its level")) {
        const QPointF at = pill->mapToScene(QPointF(pill->width() / 2, pill->height() / 2));
        input.drag(at, at - QPointF(40, 0));
        check(gain() < -4, "dragging the track level lowers it");
        c.undo();
        check(near(gain(), 0, 0.01), "the track level drag is one undo step");
    }
    c.setTrackGain(track, 40);
    check(near(gain(), 12, 0.01), "the track level stops at +12 dB");
    c.undo();

    const int before = c.scrubCount();
    c.setPlayhead(1.0);
    spin(100);
    check(c.scrubCount() == before, "no sound on scrubbing while it is off");
    input.key(Qt::Key_S, Qt::ShiftModifier);
    check(c.pref("timeline.audioScrub").toBool(), "Shift+S turns Audio Scrubbing on");
    c.setPlayhead(0.5);
    check(waitFor([&] { return c.scrubCount() > before; }, 3000) && c.scrubPeak() > 0.01,
          "moving the playhead sounds the mix there");
    input.key(Qt::Key_S, Qt::ShiftModifier);
    check(!c.pref("timeline.audioScrub").toBool(), "Shift+S turns it off again");

    c.setPlayhead(0);
    check(c.levels().isEmpty(), "stopped meters are empty");
    c.togglePlay();
    const auto level = [&](const QString &id) { return c.levels().value(id).toList().value(0, -60).toDouble(); };
    QQuickItem *meter = find(window->contentItem(), QStringLiteral("trackMeter_A1"));
    const bool heard = waitFor([&] { return level(track) > -50 && level(QString()) > -50; }, 3000);
    check(heard, "playing lights the track and output meters");
    check(meter && meter->property("level").toDouble() > -50, "the header meter shows it");
    c.togglePlay();
    spin(50);
    check(c.levels().isEmpty() && (!(meter = find(window->contentItem(), QStringLiteral("trackMeter_A1")))
                                   || meter->property("level").toDouble() <= -60),
          "stopping empties them");
}

// The caption track in the window, from a transcript put on disk (no speech model needed).
void captionChecks(ProjectController &c, QQuickWindow *window, Input &input, const QUrl &media, const QString &folder)
{
    qputenv("MOGA_TRANSCRIPTS_DIR", folder.toUtf8());
    window->setProperty("showHome", false);
    c.newProject(1920, 1080, 30);
    c.importUrls({media});
    spin(200);
    if (!check(!c.media().isEmpty(), "captions: import"))
        return;
    const QString asset = c.media().first().toMap().value("id").toString();
    c.addAssetToTimeline(asset, 0);
    Transcript t;
    t.language = QStringLiteral("auto");
    t.words = {{0.1, 0.4, QStringLiteral("Hello")}, {0.45, 0.8, QStringLiteral("captions.")}};
    check(transcripts::put(c.session().project().asset(asset)->resolvedPath, t), "captions: transcript saved");
    c.clearSelection();
    check(c.addCaptions() && !c.captionList().isEmpty(), "Add Captions lays the words on the caption track");
    spin(200);
    QQuickItem *lane = find(window->contentItem(), QStringLiteral("captionLane"));
    check(lane && lane->isVisible(), "the timeline shows the caption lane");
    QQuickItem *field = nullptr;
    check(waitFor([&] { return (field = find(window->contentItem(), QStringLiteral("captionText"))) != nullptr; }, 3000)
              && field->property("text").toString() == QLatin1String("Hello captions."),
          "the inspector lists the captions");
    if (field) {
        QMetaObject::invokeMethod(field, "forceActiveFocus");
        field->setProperty("text", QStringLiteral("Howdy captions."));
        lane->forceActiveFocus(); // leaving the field commits it
        spin(100);
        check(c.captionList().first().toMap().value("text").toString() == QLatin1String("Howdy captions."),
              "typing in a caption changes it");
        c.undo();
        check(c.captionList().first().toMap().value("text").toString() == QLatin1String("Hello captions."),
              "and undoes in one step");
    }
    Q_UNUSED(input);
    c.removeCaptionTrack();
    spin(50);
    check(!lane || !lane->isVisible(), "removing the captions hides the lane");
    qunsetenv("MOGA_TRANSCRIPTS_DIR");
}

int runSelfTest(ProjectController &c, QQuickWindow *window, const QString &outDir, const QString &mediaDir,
                const QStringList &warnings)
{
    failures = 0;
    QDir().mkpath(outDir);
    const QDir out(outDir), media(mediaDir);
    Input input{window};
    window->requestActivate();
    spin(500);

    c.newProject(1920, 1080, 30);
    check(clips(c).isEmpty() && !c.dirty(), "new project is empty and clean");

    c.importUrls({QUrl::fromLocalFile(media.filePath("a_clip.mp4")), QUrl::fromLocalFile(media.filePath("c_clip.mp4"))});
    if (!check(c.media().size() == 2, "import two files"))
        return failures;
    const QString assetA = c.media().at(0).toMap().value("id").toString();
    const QString assetC = c.media().at(1).toMap().value("id").toString();
    spin(200);

    check(c.addAssetToTimeline(assetA, 0), "add first clip (double-click path)");
    check(clips(c).size() == 2, "video brings its linked audio");

    // Drag the second medium from the Project panel onto the timeline with the mouse.
    QQuickItem *mediaRow = find(window->contentItem(), QStringLiteral("media_1"));
    QQuickItem *lanes = find(window->contentItem(), QStringLiteral("lanes"));
    if (!check(mediaRow && lanes, "project rows and timeline lanes exist"))
        return failures;
    const double dropX = 6.0 * timelinePps(window);
    input.drag(mediaRow->mapToScene(QPointF(40, 20)), lanes->mapToScene(QPointF(dropX, 45)));
    std::optional<Clip> second;
    for (const Clip &clip : clips(c))
        if (clip.kind == "video" && clip.assetId == assetC)
            second = clip;
    check(second && near(second->start, 6.0, 0.2), "drag from Project to timeline (mouse)");
    if (!second)
        return failures;

    // Preview.
    c.setPlayhead(1.0);
    check(waitFor([&] { return near(c.frameTime(), 1.0, 0.02) && brightness(c.frame()) > 5; }, 10'000),
          "preview shows a video frame");
    check(c.frame().size() == QSize(960, 540), "half resolution preview");

    // Playback with the space bar.
    input.key(Qt::Key_Space);
    check(c.playing(), "Space starts playback");
    check(waitFor([&] { return c.playhead() > 1.8; }, 5000), "playhead advances while playing");
    std::printf("     clock: %s\n", c.player().audioDriven() ? "audio device" : "system (no audio device)");
    check(waitFor([&] { return c.frameTime() > 1.4; }, 3000), "frames follow playback");
    input.key(Qt::Key_Space);
    const double paused = c.playhead();
    spin(300);
    check(!c.playing() && c.playhead() == paused, "Space pauses");
    input.key(Qt::Key_Right);
    check(near(c.playhead(), paused + 1.0 / 30, 0.001), "arrow steps one frame");
    // K is Skimming, as on the Mac (there is no J/K/L shuttle); L stays Loop.
    {
        QObject *timeline = window->findChild<QObject *>("timeline");
        check(timeline && !timeline->property("skimming").toBool(), "skimming starts off");
        input.key(Qt::Key_K);
        check(timeline && timeline->property("skimming").toBool() && !c.playing(), "K turns skimming on");
        input.key(Qt::Key_K);
        check(timeline && !timeline->property("skimming").toBool(), "K turns skimming off");
    }
    // Viewer guides, Pen state, the new switches and shortcuts of the Mac (Clip/View menus).
    {
        const auto flag = [&](const char *key) { return c.pref(QString::fromLatin1(key), false).toBool(); };
        input.key(Qt::Key_Apostrophe);
        QQuickItem *guides = find(window->contentItem(), QStringLiteral("guides"));
        check(flag("viewer.safeMargins") && guides && guides->isVisible() && guides->width() > 100,
              "' shows the safe margins over the picture");
        input.key(Qt::Key_Apostrophe);
        check(!flag("viewer.safeMargins") && guides && !guides->isVisible(), "' hides them again");

        input.key(Qt::Key_G);
        check(window->property("penTool").toBool(), "G turns the Pen tool on");
        input.key(Qt::Key_Escape);
        check(!window->property("penTool").toBool(), "Escape turns the Pen tool off");

        // A rebound shortcut reaches the window: P now does what G did, and G does nothing.
        c.setShortcut(QStringLiteral("penTool"), QStringLiteral("P"));
        input.key(Qt::Key_G);
        check(!window->property("penTool").toBool(), "the freed default does nothing");
        input.key(Qt::Key_P);
        check(window->property("penTool").toBool(), "the rebound key runs the action");
        input.key(Qt::Key_Escape);
        c.resetShortcuts();
        input.key(Qt::Key_G);
        check(window->property("penTool").toBool(), "Restore Defaults brings G back");
        input.key(Qt::Key_Escape);

        // Strip, Sticky and Audio Scrubbing are real switches.
        check(find(window->contentItem(), QStringLiteral("stripChip")) != nullptr
                  && find(window->contentItem(), QStringLiteral("stickyChip")) != nullptr
                  && find(window->contentItem(), QStringLiteral("audioChip")) != nullptr,
              "Strip, Sticky and Audio chips");
        input.key(Qt::Key_R, Qt::ShiftModifier);
        check(flag("timeline.sticky"), "Shift+R turns Sticky Edges on");
        input.key(Qt::Key_R, Qt::ShiftModifier);
        input.key(Qt::Key_S, Qt::ShiftModifier);
        check(!flag("timeline.sticky") && flag("timeline.audioScrub"), "Shift+R off; Shift+S turns scrubbing on");
        input.key(Qt::Key_S, Qt::ShiftModifier);

        QQuickItem *tl = find(window->contentItem(), QStringLiteral("timeline"));
        const double before = tl->property("pps").toDouble();
        input.key(Qt::Key_Equal, Qt::ControlModifier);
        check(near(tl->property("pps").toDouble() / before, 1.4, 0.01), "timeline zoom steps by 1.4");
        QMetaObject::invokeMethod(tl, "fit");
        spin(30);
        check(find(window->contentItem(), QStringLiteral("rotateHandle")) != nullptr, "layer controls exist in the viewer");

        c.setPref(QStringLiteral("viewer.transparencyGrid"), true);
        spin(200);
        QQuickItem *view = find(window->contentItem(), QStringLiteral("videoView"));
        check(view && view->property("checker").toBool(), "transparency grid is drawn behind the picture");
        c.setPref(QStringLiteral("viewer.transparencyGrid"), false);
        spin(100);

        c.clearSelection();
        c.evenOutLevels();
        if (c.status().contains(QLatin1String("evened"))) {
            check(c.canUndo(), "Even Out Audio Levels is one undo step");
            c.undo();
        } else {
            check(c.status().contains(QLatin1String("measurable")), "Even Out Audio Levels reports when there is nothing to measure");
        }
        c.createComposition();
        check(!c.currentComposition().isEmpty() && c.compositions().size() == 2, "New Composition opens an empty composition");
        c.undo();
        check(c.currentComposition().isEmpty() && c.compositions().size() == 1, "undo goes back to Main Comp");
        const std::optional<Clip> picked = clipAt(c, "video", 0);
        if (check(picked.has_value(), "a clip to pick in the viewer")) {
            c.select(picked->id, false);
            spin(100);
            QQuickItem *layer = find(window->contentItem(), QStringLiteral("layerControls"));
            if (check(layer && layer->isVisible() && layer->width() > 100, "the picked clip has a box in the viewer")) {
                const QPointF from = layer->mapToScene(QPointF(layer->width() / 2, layer->height() / 2));
                input.drag(from, from + QPointF(40, 0));
                check(c.selected().value("x").toDouble() > 0.01, "dragging the viewer moves the clip");
                input.key(Qt::Key_Z, Qt::ControlModifier);
                check(near(c.selected().value("x").toDouble(), 0, 1e-6), "one undo reverts the whole move");

                // Corner and round handles, dragged with the mouse: the layer is scaled / turned about its centre.
                const QPointF centre = layer->mapToScene(QPointF(layer->width() / 2, layer->height() / 2));
                if (QQuickItem *grip = find(window->contentItem(), QStringLiteral("scaleHandle"))) {
                    const QPointF g = grip->mapToScene(QPointF(grip->width() / 2, grip->height() / 2));
                    const QPointF out = g - centre;
                    const double len = std::hypot(out.x(), out.y());
                    input.drag(g, centre + out * (1.5 + 0.0 * len));
                    check(near(c.selected().value("viewScale").toDouble(), 1.5, 0.05), "dragging a corner handle scales by the pointer's distance ratio");
                    input.key(Qt::Key_Z, Qt::ControlModifier);
                    check(near(c.selected().value("viewScale").toDouble(), 1.0, 1e-6), "one undo reverts the scale drag");
                }
                // At scale 1 the round handle sits above the picture, so shrink the layer first (one more undo step).
                c.beginEdit(QStringLiteral("Scale Layer"));
                c.setClipValue(QStringLiteral("scale"), 0.6);
                c.endEdit();
                spin(150);
                if (QQuickItem *grip = find(window->contentItem(), QStringLiteral("rotateHandle"))) {
                    const QPointF g = grip->mapToScene(QPointF(grip->width() / 2, grip->height() / 2));
                    const QPointF v = g - centre;
                    const double r = std::hypot(v.x(), v.y());
                    const double a0 = std::atan2(v.y(), v.x());
                    const double a1 = a0 + 40.0 * 3.14159265358979323846 / 180; // 40 degrees clockwise on screen (y is down)
                    input.drag(g, centre + QPointF(std::cos(a1) * r, std::sin(a1) * r));
                    check(near(c.selected().value("viewRotation").toDouble(), 40.0, 1.5), "dragging the round handle turns the clip clockwise");
                    input.key(Qt::Key_Z, Qt::ControlModifier);
                    check(near(c.selected().value("viewRotation").toDouble(), 0.0, 1e-6), "one undo reverts the rotation drag");
                }
                input.key(Qt::Key_Z, Qt::ControlModifier);
                check(near(c.selected().value("viewScale").toDouble(), 1.0, 1e-6), "and one more undo takes the shrink back");

                // Batch D: tracking target, gizmo arrows and titles, dragged with the mouse.
                const auto centreOf = [&](const char *name) {
                    QQuickItem *item = find(window->contentItem(), QString::fromLatin1(name));
                    return item && item->isVisible() ? std::optional<QPointF>(item->mapToScene(
                                                           QPointF(item->width() / 2, item->height() / 2)))
                                                     : std::nullopt;
                };
                const auto number = [&](const char *key) { return c.selected().value(QString::fromLatin1(key)).toDouble(); };
                const auto trackValue = [&](const char *key) {
                    return c.selected().value("track").toMap().value(QString::fromLatin1(key)).toDouble();
                };
                c.setPlayhead(0.5);
                c.beginEdit(QStringLiteral("Track Target"));
                c.setClipValue(QStringLiteral("track.size"), 0.2);
                c.endEdit();
                c.setPlayhead(1.0);
                spin(150);
                if (const auto at = centreOf("trackTarget"); check(at.has_value(), "the tracking target shows in the viewer")) {
                    input.drag(*at, *at + QPointF(30, 20));
                    check(trackValue("x") > 0.51 && trackValue("y") > 0.51, "dragging the target moves it");
                    check(near(trackValue("anchor"), 1.0 - picked->start, 1e-6), "the target is placed at the playhead frame");
                    check(near(number("x"), 0, 1e-6), "and leaves the picture where it was");
                    input.key(Qt::Key_Z, Qt::ControlModifier);
                    check(near(trackValue("x"), 0.5, 1e-6) && near(trackValue("anchor"), 0.5 - picked->start, 1e-6),
                          "one undo reverts the whole target drag");
                }
                input.key(Qt::Key_Z, Qt::ControlModifier); // the target itself
                spin(100);
                if (const auto at = centreOf("gizmoX"); check(at.has_value(), "the picked layer has an X arrow")) {
                    input.drag(*at, *at + QPointF(40, 25));
                    check(number("x") > 0.01 && near(number("y"), 0, 1e-6), "the X arrow moves along X only");
                    input.key(Qt::Key_Z, Qt::ControlModifier);
                    check(near(number("x"), 0, 1e-6), "one undo reverts the X drag");
                }
                check(!centreOf("gizmoZ"), "a flat layer has no Z arrow");
                c.beginEdit(QStringLiteral("3D Layer"));
                c.setClipValue(QStringLiteral("posZ"), 1);
                c.endEdit();
                spin(150);
                if (const auto at = centreOf("gizmoZ"); check(at.has_value(), "a 3D layer has a Z arrow")) {
                    const double z = number("posZ");
                    input.drag(*at, *at + QPointF(-30, 30));
                    check(number("posZ") > z + 10, "the Z arrow moves the layer in depth");
                    input.key(Qt::Key_Z, Qt::ControlModifier);
                    check(near(number("posZ"), z, 1e-6), "one undo reverts the Z drag");
                }
                input.key(Qt::Key_Z, Qt::ControlModifier); // back to a flat layer
                spin(100);
                c.addTitle();
                spin(200);
                if (QQuickItem *box = find(window->contentItem(), QStringLiteral("layerControls"));
                    check(c.selected().value("kind").toString() == QLatin1String("text") && box, "a title is picked")) {
                    const double x = number("x"), y = number("y");
                    const QPointF from = box->mapToScene(QPointF(box->width() * 0.2, box->height() * 0.2));
                    input.drag(from, from + QPointF(40, 30));
                    check(number("x") > x + 0.01 && number("y") > y + 0.01, "dragging the viewer moves the title");
                    input.key(Qt::Key_Z, Qt::ControlModifier);
                    check(near(number("x"), x, 1e-6) && near(number("y"), y, 1e-6), "one undo reverts the title drag");
                }
                input.key(Qt::Key_Z, Qt::ControlModifier); // the title
                c.select(picked->id, false);
                spin(100);

                // Pen tool: G, then clicks in the viewer draw a real closed Bezier mask, one undo step per click.
                c.setPlayhead(0.5);
                spin(100);
                const auto maskCount = [&] {
                    const std::optional<Clip> now = clipAt(c, "video", 0);
                    return now ? now->raw.value("vectorMasks").toArray().size() : -1;
                };
                const auto maskPoints = [&] {
                    const std::optional<Clip> now = clipAt(c, "video", 0);
                    const QJsonArray ms = now ? now->raw.value("vectorMasks").toArray() : QJsonArray();
                    return ms.isEmpty() ? -1 : int(ms.last().toObject().value("path").toObject().value("vertices").toArray().size());
                };
                const int masksBefore = maskCount();
                input.key(Qt::Key_G);
                QQuickItem *capture = find(window->contentItem(), QStringLiteral("penCapture"));
                if (check(capture && capture->isVisible() && capture->width() > 100, "the Pen tool covers the picture with a capture area")) {
                    const auto at = [&](double fx, double fy) {
                        return capture->mapToScene(QPointF(capture->width() * fx, capture->height() * fy));
                    };
                    input.click(at(0.3, 0.3));
                    input.click(at(0.7, 0.3));
                    input.click(at(0.5, 0.7));
                    check(maskCount() == masksBefore + 1 && maskPoints() == 3, "three clicks make a mask with three points");
                    check(c.penMask() >= 0, "the new path is the active one");
                    input.click(at(0.3, 0.3));
                    {
                        const std::optional<Clip> now = clipAt(c, "video", 0);
                        const QJsonObject path = now->raw.value("vectorMasks").toArray().last().toObject().value("path").toObject();
                        check(path.value("closed").toBool() && maskPoints() == 3, "clicking the first point closes the path");
                    }
                    // A drag while adding a point pulls its handles out.
                    c.penNewPath();
                    input.click(at(0.2, 0.8));
                    input.drag(at(0.4, 0.8), at(0.5, 0.9));
                    {
                        const std::optional<Clip> now = clipAt(c, "video", 0);
                        const QJsonArray vs = now->raw.value("vectorMasks").toArray().last().toObject().value("path").toObject().value("vertices").toArray();
                        check(vs.size() == 2 && std::abs(vs.at(1).toObject().value("outX").toDouble()) > 0.01,
                              "dragging while adding a point pulls its tangent");
                    }
                    // Each gesture is one undo step: undo twice and the second path is gone.
                    c.undo();
                    c.undo();
                    check(maskCount() == masksBefore + 1, "undo takes the new path back, one gesture at a time");
                    while (maskCount() > masksBefore && c.canUndo())
                        c.undo();
                    check(maskCount() == masksBefore, "undo removes the first mask too");
                }
                // Rectangle mask tool: a drag in the viewer draws one mask (one undo step), then its handles resize / move it.
                {
                    const int before = maskCount(); // (an inner scope: it hides the timeline zoom's `before`, which is not used here)
                    const auto lastMask = [&] {
                        const std::optional<Clip> now = clipAt(c, "video", 0);
                        const QJsonArray ms = now ? now->raw.value("vectorMasks").toArray() : QJsonArray();
                        return ms.isEmpty() ? QJsonObject() : ms.last().toObject();
                    };
                    const auto handle = [&](const char *name) -> QQuickItem * {
                        QList<QQuickItem *> items;
                        findAll(window->contentItem(), QStringLiteral("maskHandle"), items);
                        for (QQuickItem *item : items)
                            if (item->isVisible() && item->property("handle").toString() == QLatin1String(name))
                                return item;
                        return nullptr;
                    };
                    const auto centreOf = [](QQuickItem *item) { return item->mapToScene(QPointF(item->width() / 2, item->height() / 2)); };
                    c.setMaskTool(QStringLiteral("rectangle"));
                    spin(100);
                    QQuickItem *area = find(window->contentItem(), QStringLiteral("maskCapture"));
                    if (check(area && area->isVisible() && area->width() > 100 && c.maskTool() == "rectangle",
                              "the rectangle mask tool covers the picture with a capture area")) {
                        const auto at = [&](double fx, double fy) {
                            return area->mapToScene(QPointF(area->width() * fx, area->height() * fy));
                        };
                        input.click(at(0.5, 0.5));
                        check(maskCount() == before, "a click with the mask tool draws nothing");
                        input.drag(at(0.3, 0.3), at(0.6, 0.6));
                        check(maskCount() == before + 1 && lastMask().value("shape").toString() == "rectangle",
                              "dragging with the mask tool draws a rectangle mask");
                        check(near(lastMask().value("width").toDouble(), 0.3, 0.02) && near(lastMask().value("height").toDouble(), 0.3, 0.02),
                              "its size is the dragged one");
                        check(c.maskTool().isEmpty() && c.maskPicked() == before, "the tool ends after one shape and leaves it picked");
                        c.undo();
                        check(maskCount() == before, "one undo takes the whole drawn mask back");
                        c.redo();
                        spin(100);
                        check(maskCount() == before + 1, "redo brings it back");
                        // Undo drops the pick; the mask's centre grip is still there and picks it again.
                        if (QQuickItem *pickGrip = handle("move")) {
                            input.click(centreOf(pickGrip));
                            spin(100);
                        }
                        check(c.maskPicked() == before, "a click on the centre grip picks the mask again");
                        // The eight handles and the round grip are in the viewer now.
                        QQuickItem *br = handle("bottomRight");
                        QQuickItem *radius = handle("radius");
                        QQuickItem *move = handle("move");
                        if (check(br && radius && move, "the picked mask shows its handles")) {
                            const double w0 = lastMask().value("width").toDouble();
                            const QPointF g = centreOf(br);
                            input.drag(g, g + QPointF(40, 30));
                            check(lastMask().value("width").toDouble() > w0 + 0.01, "dragging a corner handle resizes the mask");
                            c.undo();
                            check(near(lastMask().value("width").toDouble(), w0, 1e-6), "one undo reverts the resize");
                            spin(100);
                            const double x0 = lastMask().value("x").toDouble();
                            const QPointF m = centreOf(handle("move"));
                            input.drag(m, m + QPointF(40, 0));
                            check(lastMask().value("x").toDouble() > x0 + 0.01, "dragging the centre grip moves the mask");
                            c.undo();
                            check(near(lastMask().value("x").toDouble(), x0, 1e-6), "one undo reverts the move");
                            spin(100);
                            const QPointF rg = centreOf(handle("radius"));
                            input.drag(rg, rg + QPointF(20, 0));
                            check(lastMask().value("corner").toDouble() > 0.05, "dragging the round grip sets the corner radius");
                            c.undo();
                            spin(100);
                        }
                        // A press away from every grip still moves the layer (it passes through the overlay).
                        const QPointF far = layer->mapToScene(QPointF(layer->width() * 0.93, layer->height() * 0.93));
                        input.drag(far, far + QPointF(-30, 0));
                        check(std::abs(c.selected().value("x").toDouble()) > 0.01, "a drag away from the grips still moves the layer");
                        c.undo();
                    }
                    c.setMaskTool(QStringLiteral("ellipse"));
                    input.key(Qt::Key_Escape);
                    check(c.maskTool().isEmpty(), "Escape cancels the mask tool");
                    while (maskCount() > before && c.canUndo())
                        c.undo();
                    check(maskCount() == before, "undo removes the drawn mask");
                }
                input.key(Qt::Key_Escape);
                check(!window->property("penTool").toBool(), "Escape ends the Pen tool");
            }
            c.clearSelection();
        }
    }
    input.key(Qt::Key_End);
    check(near(c.playhead(), c.composition().value("duration").toDouble()), "End key");
    input.key(Qt::Key_Home);
    check(c.playhead() == 0, "Home key");

    // Cut: C picks the cut tool, a click splits there, V goes back to selecting.
    c.clearSelection();
    c.setPlayhead(0);
    fitTimeline(window);
    const QQuickItem *timelineItem = find(window->contentItem(), QStringLiteral("timeline"));
    input.key(Qt::Key_C);
    check(timelineItem->property("tool").toString() == "cut", "C picks the cut tool");
    if (const auto first = clipAt(c, "video", 0); check(first.has_value(), "first clip starts at zero"))
        input.click(clipPoint(c, window, first->id, 2.0 / first->duration));
    check(clips(c).size() == 6 && clipAt(c, "video", 2.0), "cut tool splits video and audio where clicked");
    input.key(Qt::Key_V);
    check(timelineItem->property("tool").toString() == "select", "V picks the selection tool");

    fitTimeline(window);
    // Move by mouse.
    c.setPlayhead(0);
    double pps = timelinePps(window);
    QPointF at = clipPoint(c, window, second->id, 0.5);
    input.drag(at, at + QPointF(2.0 * pps, 0));
    check(clipById(c, second->id) && near(clipById(c, second->id)->start, second->start + 2.0, 0.1), "drag moves a clip");
    input.key(Qt::Key_Z, Qt::ControlModifier);
    check(near(clipById(c, second->id)->start, second->start, 0.001), "one undo reverts the whole drag");
    input.key(Qt::Key_Z, Qt::ControlModifier | Qt::ShiftModifier);
    check(near(clipById(c, second->id)->start, second->start + 2.0, 0.1), "redo");

    fitTimeline(window);
    // Trim by mouse.
    const double duration = clipById(c, second->id)->duration;
    pps = timelinePps(window);
    at = clipPoint(c, window, second->id, 1.0, -3);
    input.drag(at, at - QPointF(1.0 * pps, 0));
    check(near(clipById(c, second->id)->duration, duration - 1.0, 0.1), "drag on the edge trims");
    input.key(Qt::Key_Z, Qt::ControlModifier);
    check(near(clipById(c, second->id)->duration, duration, 0.001), "one undo reverts the trim");

    fitTimeline(window);
    // Snapping: dropped close to the end of the first piece, it sticks to it.
    pps = timelinePps(window);
    const double firstEnd = 5.0;
    at = clipPoint(c, window, second->id, 0.5);
    input.drag(at, at + QPointF((firstEnd - clipById(c, second->id)->start) * pps + 5, 0));
    check(near(clipById(c, second->id)->start, firstEnd, 0.001), "snapping sticks to a neighbour edge");

    fitTimeline(window);
    // Inspector: drag the scale value.
    input.click(clipPoint(c, window, second->id, 0.5));
    check(c.selection().value(0) == second->id && c.selection().size() == 2, "click selects clip and linked audio");
    spin(100);
    QQuickItem *scrub = find(window->contentItem(), QStringLiteral("scrub_scale"));
    if (check(scrub && scrub->isVisible(), "inspector shows scale")) {
        const QPointF p = scrub->mapToScene(QPointF(20, scrub->height() / 2));
        input.drag(p, p + QPointF(40, 0));
        check(near(c.selected().value("scale").toDouble(), 1.2, 0.02), "drag on inspector value scales");
        input.key(Qt::Key_Z, Qt::ControlModifier);
        check(near(c.selected().value("scale").toDouble(), 1.0, 0.001), "one undo reverts the scrub");
    }

    c.beginEdit("Volume");
    c.setClipValue("gain", -6);
    c.endEdit();
    check(near(c.selected().value("gain").toDouble(), -6), "gain goes to the linked audio");
    c.setClipValue("speed", 2.0);
    check(near(clipById(c, second->id)->duration, duration / 2, 0.1), "speed retimes");
    c.undo();

    // Transition.
    {
        const QVariantMap ends = c.transitionEnds();
        check(ends.contains("in") || ends.contains("out"), "a clip knows the cuts it touches");
        const QVariantMap end = ends.value(ends.contains("out") ? "out" : "in").toMap();
        const QString into = end.value("clip").toString(), was = end.value("kind").toString();
        c.setTransitionInto(into, "iris");
        check(clipById(c, into) && clipById(c, into)->transitionIn && clipById(c, into)->transitionIn->kind == "iris",
              "Transition Out sets the next clip's transition");
        c.setTransitionInto(into, was);
        QObject *menu = window->findChild<QObject *>("clipMenu");
        if (check(menu, "clip menu")) {
            menu->setProperty("ends", ends);
            QMetaObject::invokeMethod(menu, "open");
            spin(150);
            QObject *out = window->findChild<QObject *>("transitionOutMenu");
            check(out && out->property("count").toInt() == 43 && out->property("enabled").toBool() == ends.contains("out"),
                  "Transition Out lists every transition");
            QMetaObject::invokeMethod(menu, "close");
            spin(200);
        }
    }
    c.setTransitionKind("wipe");
    c.setTransitionDuration(1.0);
    check(clipById(c, second->id)->transitionIn && clipById(c, second->id)->transitionIn->kind == "wipe"
              && near(clipById(c, second->id)->transitionIn->duration, 1.0),
          "wipe transition with duration");

    // Title.
    c.setPlayhead(0.5);
    c.addTitle();
    const QString title = c.selection().value(0);
    check(clipById(c, title) && clipById(c, title)->kind == "text", "add title");
    spin(100);
    if (QQuickItem *text = find(window->contentItem(), QStringLiteral("titleText")); check(text, "title field")) {
        input.click(text->mapToScene(QPointF(30, 12)));
        input.key(Qt::Key_End);
        QKeyEvent typed(QEvent::KeyPress, Qt::Key_C, Qt::NoModifier, QStringLiteral("c"));
        const qsizetype before = clips(c).size();
        QCoreApplication::sendEvent(window, &typed);
        spin(50);
        check(clips(c).size() == before && c.selected().value("text").toString().contains('c'),
              "typing in the title does not trigger shortcuts");
        input.key(Qt::Key_Escape);
    }
    c.beginEdit("Text");
    c.setClipValue("text", "Moga selftest");
    c.endEdit();

    // Title style and keyframes.
    c.setTextStyle("size", 140);
    c.setTextStyle("outlineOn", true);
    c.setTextStyle("color", QColor("#a3e635"));
    check(c.selected().value("textSize").toDouble() == 140 && c.selected().value("outlineOn").toBool()
              && c.selected().value("textColor").value<QColor>().name() == "#a3e635",
          "title style from the inspector");
    spin(100);
    for (const char *key : {"titleText", "titleAnimation", "titleOutline", "titleShadow", "titlePosition"}) {
        QQuickItem *more = find(window->contentItem(), QStringLiteral("sectionMenu_") + QLatin1String(key));
        check(more && more->isVisible(), qPrintable(QStringLiteral("a title has a menu for %1").arg(QLatin1String(key))));
    }
    c.copySection("titleOutline");
    c.resetSection("titleOutline");
    check(!c.selected().value("outlineOn").toBool() && c.selected().value("textSize").toDouble() == 140,
          "resetting a title's outline leaves the rest of its style");
    c.pasteSection("titleOutline");
    check(c.selected().value("outlineOn").toBool(), "a title's outline pastes back");
    window->grabWindow().save(out.filePath("title-sections.png"));
    {
        const QStringList chosen = c.selection();
        c.addLight3D("spot");
        const QString lamp = c.selection().value(0);
        check(clipById(c, lamp) && std::abs(clipById(c, lamp)->start - c.playhead()) < 0.05, "a light lands at the playhead");
        check(near(c.selected().value("light.posX").toDouble(), 400, 1e-6) && near(c.selected().value("light.posZ").toDouble(), -800, 1e-6),
              "a new light shows where it stands");
        c.setClipValue("light.castsShadows", true);
        c.setClipValue("light.shadowDarkness", 40);
        spin(80);
        check(near(c.session().lightData(lamp).value("shadowDarkness").toDouble(), 40, 1e-6)
                  && c.session().lightData(lamp).value("castsShadows").toBool(), "a light's shadows from the inspector");
        window->grabWindow().save(out.filePath("light-shadows.png"));
        for (int i = 0; i < 3; ++i)
            c.undo();
        check(!clipById(c, lamp), "undo takes the light away");
        c.selectClips(chosen);
        spin(50);
    }
    const auto scaleState = [&] { return c.selected().value("animation").toMap().value("scale").toMap(); };
    c.toggleKey("scale");
    check(scaleState().value("onKey").toBool(), "keyframe added at the playhead");
    const double keyedAt = c.playhead();
    c.setPlayhead(keyedAt + 1.0);
    c.setClipValue("scale", 1.5);
    check(scaleState().value("onKey").toBool() && scaleState().value("hasPrevious").toBool(),
          "editing an animated value adds a keyframe");
    c.setKeyEase("scale", "linear");
    c.stepKey("scale", -1);
    check(near(c.playhead(), keyedAt, 0.001), "previous keyframe");
    c.moveClipKeys(title, keyedAt - clipById(c, title)->start, keyedAt - clipById(c, title)->start + 0.5);
    check(!scaleState().value("onKey").toBool() && scaleState().value("hasNext").toBool(), "keyframes move");
    c.undo();
    check(scaleState().value("onKey").toBool(), "one undo restores moved keyframes");

    // Solid, duplicate, ripple delete.
    c.setPlayhead(c.composition().value("duration").toDouble());
    c.addSolid();
    const QString solid = c.selection().value(0);
    check(clipById(c, solid) && clipById(c, solid)->kind == "solid", "add solid");
    c.setSolidColor(QColor("#4e2178"));
    check(c.selected().value("color").value<QColor>().name() == "#4e2178", "solid color");
    const qsizetype beforeCopy = clips(c).size();
    input.key(Qt::Key_D, Qt::ControlModifier | Qt::ShiftModifier);
    check(clips(c).size() == beforeCopy + 1, "Ctrl+Shift+D duplicates");
    input.key(Qt::Key_Delete, Qt::ShiftModifier);
    check(clips(c).size() == beforeCopy, "Shift+Delete ripple deletes");
    c.select(solid, false);
    input.key(Qt::Key_Delete);
    check(!clipById(c, solid), "Delete removes");

    // Clip clipboard with the real keys (Ctrl+C / Ctrl+X / Ctrl+V), Edit menu entries, Show time as.
    {
        c.setPlayhead(1);
        c.addSolid();
        const QString src = c.selection().value(0);
        const qsizetype base = clips(c).size();
        input.key(Qt::Key_C, Qt::ControlModifier);
        check(c.clipboardCount() == 1, "Ctrl+C copies the selection");
        check(clips(c).size() == base, "Ctrl+C leaves the clip");
        const double at = c.composition().value("duration").toDouble(); // the playhead stops at the end
        c.setPlayhead(at);
        input.key(Qt::Key_V, Qt::ControlModifier);
        check(clips(c).size() == base + 1, "Ctrl+V pastes");
        const QString pasted = c.selection().value(0);
        check(pasted != src && clipById(c, pasted) && near(clipById(c, pasted)->start, at, 0.04), "paste lands on the playhead");
        check(near(c.playhead(), clipById(c, pasted)->end(), 0.04), "the playhead moves to the end of the paste");
        input.key(Qt::Key_Z, Qt::ControlModifier);
        check(clips(c).size() == base && !clipById(c, pasted), "one undo takes the paste back");
        c.select(src, false);
        input.key(Qt::Key_X, Qt::ControlModifier);
        check(!clipById(c, src), "Ctrl+X cuts");
        c.setPlayhead(5);
        input.key(Qt::Key_V, Qt::ControlModifier);
        check(clips(c).size() == base && near(clipById(c, c.selection().value(0))->start, 5, 0.04), "cut then paste moves the clip");
        input.key(Qt::Key_Z, Qt::ControlModifier);
        input.key(Qt::Key_Z, Qt::ControlModifier);
        check(clipById(c, src).has_value(), "undo twice brings the cut clip back");
        c.select(src, false);
        input.key(Qt::Key_Delete);
        check(!clipById(c, src), "removed again");

        QObject *copyItem = window->findChild<QObject *>("editCopy");
        QObject *pasteItem = window->findChild<QObject *>("editPaste");
        QObject *cutItem = window->findChild<QObject *>("editCut");
        check(copyItem && pasteItem && cutItem && window->findChild<QObject *>("editDelete") && window->findChild<QObject *>("editDuplicate"),
              "the Edit menu has Cut, Copy, Paste, Duplicate and Delete");
        if (pasteItem)
            check(pasteItem->property("enabled").toBool() == (c.clipboardCount() > 0), "Paste is enabled when there is something to paste");

        c.setPref("timeStyle", "simple");
        check(c.timecode(65.5) == "1:05.50" && c.property("playheadTimecode").toString().contains('.'), "Show time as: simple");
        c.setPref("timeStyle", "timecode");
        check(c.timecode(65.5).count(':') == 3, "Show time as: timecode");
    }

    // Sequence settings: size, rate, camera and light switches (undoable, and the frame follows).
    {
        const int wasWidth = c.composition().value("width").toInt();
        const double wasFps = c.composition().value("fps").toDouble();
        c.setSequenceSize(1280, 720);
        check(c.composition().value("width").toInt() == 1280 && c.composition().value("height").toInt() == 720, "sequence size");
        c.setSequenceFps(24);
        check(near(c.composition().value("fps").toDouble(), 24, 0.001), "sequence rate");
        c.setSequenceCamera("enabled", true);
        check(c.composition().value("cameraOn").toBool(), "sequence camera on");
        spin(60);
        if (QQuickItem *field = find(window->contentItem(), QStringLiteral("scrub_sequence_camera_posX")); check(field && field->isVisible(), "the sequence camera shows its numbers")) {
            c.beginEdit("Camera");
            for (const double x : {40.0, 80.0, 120.0})
                c.dragSequence("camera", "posX", x);
            c.endEdit();
            spin(60);
            check(near(field->property("value").toDouble(), 120, 1e-6), "the sequence camera moves");
            window->grabWindow().save(out.filePath("sequence-camera.png"));
            c.undo();
            check(c.composition().value("cameraOn").toBool() && !c.composition().value("camera").toMap().contains("posX"),
                  "a drag of the sequence camera is one undo step");
        }
        c.undo();
        c.undo();
        c.undo();
        check(c.composition().value("width").toInt() == wasWidth && near(c.composition().value("fps").toDouble(), wasFps, 0.001),
              "sequence changes undo");
        check(!c.composition().value("cameraOn").toBool(), "camera switch undone");
    }

    // Markers, tracks.
    c.setPlayhead(3);
    input.key(Qt::Key_M);
    check(c.markers().size() == 1, "M adds a marker");
    {
        const QString mid = c.markers().at(0).toMap().value("id").toString();
        c.renameMarker(mid, "Corte");
        c.setMarkerTint(mid, "green");
        check(c.markers().at(0).toMap().value("name").toString() == "Corte" && c.markers().at(0).toMap().value("tint").toString() == "green",
              "marker rename and colour");
        c.setPlayhead(0);
        c.jumpToMarker(mid);
        check(near(c.playhead(), 3, 0.04), "jump to a marker");
        c.setPlayhead(3);
    }
    const qsizetype tracks = c.rows().size();
    c.addTrack("video");
    check(c.rows().size() == tracks + 1, "add a track");
    const QString top = c.rows().at(0).toMap().value("id").toString();
    c.toggleTrackFlag(top, "hidden");
    check(c.rows().at(0).toMap().value("hidden").toBool(), "hide a track");
    c.toggleTrackFlag(top, "locked");
    check(c.rows().at(0).toMap().value("locked").toBool(), "lock a track");

    // Compositions.
    c.addSolid();
    const qsizetype inMain = clips(c).size();
    c.precomposeSelection();
    check(c.compositions().size() == 2 && clips(c).size() == inMain, "precompose");
    const QString comp = c.compositions().value(1).toMap().value("id").toString();
    c.renameComposition(comp, "Interior");
    check(c.compositions().value(1).toMap().value("name").toString() == "Interior", "rename composition");
    c.openComposition(comp);
    check(c.currentComposition() == comp && clips(c).size() == 1, "open composition");
    c.openComposition({});
    c.deleteComposition(comp);
    check(c.compositions().size() == 1, "delete composition");

    // Save and reopen.
    const QString saved = out.filePath("selftest.mogaproj");
    QFile::remove(saved);
    check(c.dirty(), "dirty after editing");
    check(!c.save(), "save without a destination asks for one");
    check(c.saveAs(QUrl::fromLocalFile(saved)) && !c.dirty(), "save as");
    const qsizetype count = clips(c).size();
    c.newProject(1080, 1920, 30);
    check(clips(c).isEmpty() && c.composition().value("height").toInt() == 1920, "9:16 preset");
    check(c.openFile(saved) && clips(c).size() == count, "reopen keeps the clips");
    bool titleKept = false, wipeKept = false;
    for (const Clip &clip : clips(c)) {
        titleKept |= clip.kind == "text" && clip.text() == "Moga selftest";
        wipeKept |= clip.transitionIn && clip.transitionIn->kind == "wipe";
    }
    check(titleKept && wipeKept, "reopen keeps title and transition");

    // Export.
    const QString mp4 = out.filePath("selftest.mp4");
    QFile::remove(mp4);
    check(exportAndWait(c, mp4, false, 360, false), "export MP4");
    QString error;
    const auto info = probeMedia(mp4, &error);
    check(info && info->width == 640 && info->height == 360 && info->hasAudio
              && near(info->duration, c.composition().value("duration").toDouble(), 0.2),
          "exported MP4 has the expected size, sound and length");
    const QString mov = out.filePath("selftest.mov");
    QFile::remove(mov);
    check(exportAndWait(c, mov, true, 360, false) && QFileInfo(mov).size() > 0, "export ProRes MOV");
    const QString cancelled = out.filePath("cancelled.mp4");
    QFile::remove(cancelled);
    check(!exportAndWait(c, cancelled, false, 0, true) && !QFileInfo::exists(cancelled) && !c.exporting(),
          "cancel leaves no file");
    check(!c.exportTo(QUrl::fromLocalFile(media.filePath("a_clip.mp4")), false, 0), "never export over source media");

    // The export sheet's own route: file name and folder, formats, sound only, overwrite.
    QVariantMap sheet{{"folder", QUrl::fromLocalFile(out.absolutePath())}, {"name", "sheet"}, {"format", "wav"},
                      {"resolution", 0}, {"audio", true}, {"overwrite", false}};
    check(c.exportPath(sheet) == out.filePath("sheet.wav") && c.exportPath({{"folder", sheet.value("folder")},
              {"name", "a/b"}, {"format", "wav"}}).isEmpty(), "export path from name, folder and format");
    QFile::remove(out.filePath("sheet.wav"));
    check(exportWithAndWait(c, sheet) && QFileInfo(out.filePath("sheet.wav")).size() > 0, "export sound only (WAV)");
    const auto wav = probeMedia(out.filePath("sheet.wav"), &error);
    check(wav && wav->kind == "audio" && near(wav->duration, c.composition().value("duration").toDouble(), 0.2),
          "WAV has the length of the composition");
    check(!c.exportWith(sheet), "export refuses to overwrite unless told");
    sheet.insert("overwrite", true);
    check(exportWithAndWait(c, sheet), "export overwrites when told");
    sheet.insert("format", "mkv");
    sheet.insert("resolution", 360);
    sheet.insert("quality", "web");
    sheet.insert("audio", false);
    QFile::remove(out.filePath("sheet.mkv"));
    check(exportWithAndWait(c, sheet), "export MKV without sound");
    const auto mkv = probeMedia(out.filePath("sheet.mkv"), &error);
    check(mkv && mkv->kind == "video" && mkv->height == 360 && !mkv->hasAudio, "MKV has the picture only");

    // Source Monitor insert of a range, and media removal that asks when clips use it.
    c.setPlayhead(0);
    const qsizetype beforeRange = clips(c).size();
    check(c.insertAssetRange(assetA, 1.0, 2.0) && clips(c).size() > beforeRange, "insert a range from the Source Monitor");
    std::optional<Clip> ranged;
    for (const Clip &clip : clips(c))
        if (clip.assetId == assetA && near(clip.sourceStart, 1.0, 0.04) && near(clip.duration, 1.0, 0.04))
            ranged = clip;
    check(ranged.has_value(), "the inserted clip is the marked second");
    check(c.clipsUsing({assetA}) > 0, "media in use is counted");
    c.undo();
    c.removeAssets({assetA, assetC});
    check(c.media().isEmpty() && c.clipsUsing({assetA}) == 0, "delete several media in one step");
    c.undo();
    check(c.media().size() == 2, "undo brings the media back");

    // A shape draws its figure with the solid's colour: fill pixels exist and the figure does
    // not cover the frame (the corners stay empty).
    c.newProject(640, 360, 30);
    c.addShape("star");
    c.setSolidColor(QColor("#a3e635"));
    c.setPlayhead(0.2);
    check(waitFor([&] { return near(c.frameTime(), 0.2, 0.05) && !c.frame().isNull(); }, 10'000),
          "shape frame arrives");
    int fill = 0;
    const QColor corner = c.frame().pixelColor(2, 2);
    for (int y = 0; y < c.frame().height(); ++y)
        for (int x = 0; x < c.frame().width(); ++x) {
            const QColor px = c.frame().pixelColor(x, y);
            if (std::abs(px.red() - 163) < 25 && std::abs(px.green() - 230) < 25
                && std::abs(px.blue() - 53) < 25)
                ++fill;
        }
    check(fill > 500, "shape draws with its fill colour");
    check(corner.alpha() == 0 || qGray(corner.rgb()) < 40, "shape leaves the corners empty");
    c.discardChanges();

    // The speed ramp: the toggle's default curve retimes the clip without losing footage.
    c.importUrls({QUrl::fromLocalFile(media.filePath("a_clip.mp4"))});
    QString footageId;
    for (const QVariant &item : c.media()) {
        const QVariantMap asset = item.toMap();
        if (asset.value("name").toString() == QLatin1String("a_clip"))
            footageId = asset.value("id").toString();
    }
    check(c.addAssetToTimeline(footageId, 0), "sound clip on the timeline for the ramp");
    check(!c.selection().isEmpty(), "selection for the ramp");
    check(c.selected().value("retimable").toBool() && c.selected().value("hasSound").toBool(),
          "a retimable clip with sound is selected");
    c.toggleRamp();
    check(c.selected().value("ramped").toBool(), "ramp default curve offered");
    const QVariantMap rampShape = c.selected().value("ramp").toMap();
    check(near(rampShape.value("p1").toDouble(), 0.3, 0.01) && near(rampShape.value("p2").toDouble(), 0.6, 0.01)
              && near(rampShape.value("startSpeed").toDouble(), 1.0, 0.01),
          "ramp shape as fractions of the footage");
    c.setRamp(0.0, 0.02, 0.5, 0.8, 4.0, 1.0, 0.25);
    const QVariantMap redrawn = c.selected().value("ramp").toMap();
    check(near(redrawn.value("startSpeed").toDouble(), 4.0, 0.01)
              && near(redrawn.value("endSpeed").toDouble(), 0.25, 0.01)
              && near(redrawn.value("p4").toDouble(), 0.8, 0.01),
          "the graph's drops redraw the curve");
    c.removeRamp();
    check(!c.selected().value("ramped").toBool(), "ramp removed");
    c.undo(); // one undo takes the removal back
    check(c.selected().value("ramped").toBool(), "removing a ramp undoes itself");
    c.setRamp(0.3, 0.6, 0.75, 1.0, 1.0, 1.0, 4.0); // a curve worth looking at
    window->grabWindow().save(out.filePath("ramp.png"));

    // Recovery: one instance leaves unsaved work behind, the next one gets it back.
    const QString recovery = out.filePath("recovery");
    QDir(recovery).removeRecursively();
    qsizetype unsaved = 0;
    {
        ProjectController first;
        first.enableRecovery(recovery);
        first.openFile(saved);
        first.addSolid();
        unsaved = clips(first).size();
        first.writeRecovery();
    }
    {
        ProjectController next;
        next.enableRecovery(recovery);
        check(next.hasRecovery(), "recovery copy is offered");
        next.recover();
        check(clips(next).size() == unsaved && next.dirty() && next.session().filePath() == saved, "recover");
        check(next.save() && !QFileInfo::exists(QDir(recovery).filePath("recovery.mogaproj")),
              "saving removes the copy");
    }

    // Every tab's unsaved work recovers, not only the tab that was on screen.
    qsizetype firstTabClips = 0;
    qsizetype secondTabClips = 0;
    {
        ProjectController several;
        several.enableRecovery(recovery);
        several.openFile(saved);
        several.addTitle(); // unsaved work on the first tab
        firstTabClips = clips(several).size();
        several.newProject(640, 360, 30); // the editor moves to a fresh second tab
        several.addTitle();               // unsaved work there too
        secondTabClips = clips(several).size();
        several.writeRecovery();
    }
    {
        ProjectController next;
        next.enableRecovery(recovery);
        check(next.hasRecovery(), "multi-tab recovery copy is offered");
        next.recover();
        check(next.tabs().size() == 2, "recovery restores every tab");
        bool secondKept = false;
        for (const Clip &clip : clips(next))
            secondKept |= clip.kind == "text";
        check(clips(next).size() == secondTabClips && secondKept, "the tab on screen recovers");
        next.activateTab(1);
        bool firstKept = false;
        for (const Clip &clip : clips(next))
            firstKept |= clip.kind == "text";
        check(clips(next).size() == firstTabClips && firstKept && next.fileName() == QFileInfo(saved).fileName(),
              "parked tab recovers too");
        next.activateTab(0);
        next.discardRecovery();
    }

    // Dialogs load and lay out; closing with unsaved work asks first.
    for (const char *name : {"exportDialog", "shortcutsDialog", "recoveryDialog", "renameDialog", "progressDialog"}) {
        QObject *dialog = window->findChild<QObject *>(QLatin1String(name));
        if (!check(dialog, name))
            continue;
        QMetaObject::invokeMethod(dialog, "open");
        spin(250);
        check(dialog->property("visible").toBool(), "dialog opens");
        if (qstrcmp(name, "exportDialog") == 0)
            window->grabWindow().save(out.filePath("export-dialog.png"));
        QMetaObject::invokeMethod(dialog, "close");
        spin(250);
    }
    c.openFile(saved);
    c.addSolid();
    QObject *unsavedDialog = window->findChild<QObject *>(QStringLiteral("unsaved"));
    window->close();
    spin(250);
    check(window->isVisible() && unsavedDialog && unsavedDialog->property("visible").toBool(),
          "closing with unsaved changes asks first");
    if (unsavedDialog)
        QMetaObject::invokeMethod(unsavedDialog, "close");
    spin(250);

    // Typing an inspector value, then the shortcuts still answer.
    fitTimeline(window);
    c.select(c.selection().value(0), false);
    c.openFile(saved);
    c.addSolid();
    spin(150);
    if (QQuickItem *field = find(window->contentItem(), QStringLiteral("scrub_scale")); check(field, "value field")) {
        const QPointF p = field->mapToScene(QPointF(20, field->height() / 2));
        input.click(p);
        input.time -= 2000;
        input.mouse(QEvent::MouseButtonPress, p, Qt::LeftButton, Qt::LeftButton);
        input.mouse(QEvent::MouseButtonDblClick, p, Qt::LeftButton, Qt::LeftButton);
        input.mouse(QEvent::MouseButtonRelease, p, Qt::LeftButton, Qt::NoButton);
        spin(100);
        for (const QChar ch : QStringLiteral("50")) {
            QKeyEvent typed(QEvent::KeyPress, ch.unicode(), Qt::NoModifier, QString(ch));
            QCoreApplication::sendEvent(window, &typed);
        }
        input.key(Qt::Key_Return);
        check(near(c.selected().value("scale").toDouble(), 0.5, 0.001), "typed inspector value");
        const qsizetype markers = c.markers().size();
        c.setPlayhead(1.5);
        input.key(Qt::Key_M);
        check(c.markers().size() == markers + 1, "shortcuts work after typing");
    }

    // Inspector panels: Shape, Particles, Color wheels and Track exist where they apply and edit with one
    // undo step per gesture.
    {
        const auto item = [&](const char *name) { return find(window->contentItem(), QLatin1String(name)); };
        const auto shown = [&](const char *name) {
            QQuickItem *found = item(name);
            return found && found->isVisible();
        };
        c.newProject(640, 360, 30);
        c.addShape("star");
        spin(150);
        check(shown("shapeKind") && shown("scrub_shape.points") && !shown("particleSprite"), "inspector edits a shape");
        const auto inner = [&] { return c.selected().value("shape").toMap().value("inner").toDouble(); };
        c.beginEdit("Inner");
        c.setClipValue("shape.inner", 60);
        c.setClipValue("shape.inner", 75);
        c.endEdit();
        check(near(inner(), 75), "a shape value from the inspector");
        c.undo();
        check(near(inner(), 45), "one undo reverts the shape drag");

        c.addParticles("snow");
        spin(150);
        check(shown("particleSprite") && shown("scrub_particles.rate") && !shown("shapeKind"), "inspector edits particles");
        c.setClipValue("particles.rate", 90);
        c.setParticles("endColor", QColor("#0000ff"));
        check(near(c.selected().value("particles").toMap().value("rate").toDouble(), 90)
                  && c.selected().value("particleEndColor").value<QColor>() == QColor("#0000ff"),
              "particle values from the inspector");

        c.newProject(640, 360, 30);
        c.importUrls({QUrl::fromLocalFile(media.filePath("a_clip.mp4"))});
        QString footage;
        for (const QVariant &entry : c.media())
            if (entry.toMap().value("name").toString() == QLatin1String("a_clip"))
                footage = entry.toMap().value("id").toString();
        c.addAssetToTimeline(footage, 0);
        spin(150);
        check(shown("trackCamera"), "inspector offers tracking on video");
        check(item("matchColorButton"), "inspector offers AI Color Match on video");
        QImage warmReference(96, 64, QImage::Format_RGB32);
        for (int y = 0; y < warmReference.height(); ++y)
            for (int x = 0; x < warmReference.width(); ++x)
                warmReference.setPixel(x, y, qRgb(80 + x, 40 + x / 2, 20 + y / 3));
        const QString warmReferencePath = out.filePath("color-match-reference.png");
        if (check(warmReference.save(warmReferencePath), "save the color reference")) {
            c.matchColor(c.selection(), QString(), QUrl::fromLocalFile(warmReferencePath));
            const QString bakedLook = c.selected().value("grade").toMap().value("look").toString();
            if (check(!c.statusIsError() && bakedLook.endsWith(".cube") && QFileInfo::exists(bakedLook),
                      "inspector reference applies a baked look")) {
                check(c.undoName() == QStringLiteral("Color Match"), "color match has one named undo step");
                c.undo();
                check(c.selected().value("grade").toMap().value("look").toString().isEmpty(),
                      "one undo restores the color grade");
            }
        }

        // The midtones wheel, dragged with the mouse: find it, open only the Color section and scroll to it.
        if (QQuickItem *wheel = item("wheel_midtones"); check(wheel, "color wheel")) {
            QQuickItem *flick = nullptr, *panel = wheel;
            for (; panel && !panel->property("collapsed").isValid(); panel = panel->parentItem())
                if (!flick && panel->property("contentY").isValid())
                    flick = panel;
            if (flick && flick->parentItem() && panel) {
                QVariantMap closed;
                for (const char *title : {"Fill", "Playback", "Transform", "3D Layer", "Matte", "Parent", "Track",
                                          "Motion Blur", "Masks", "Effects", "Stylize"})
                    closed.insert(QLatin1String(title), true);
                panel->setProperty("collapsed", closed);
                spin(100);
                QQuickItem *body = wheel;
                while (body && body->parentItem() != flick && body != flick)
                    body = body->parentItem();
                const double y = wheel->mapToItem(flick, QPointF()).y() + flick->property("contentY").toDouble();
                flick->setProperty("contentY", std::max(0.0, y - 40));
                spin(100);
                const QPointF centre = wheel->mapToScene(QPointF(wheel->width() / 2, wheel->height() / 2));
                const auto puck = [&] {
                    return c.selected().value("grade").toMap().value("midtones").toMap().value("x").toDouble();
                };
                input.drag(centre, centre + QPointF(20, 0));
                check(puck() > 0.3, "dragging the wheel tints");
                c.undo();
                check(near(puck(), 0, 0.001), "one undo recentres the wheel");
                panel->setProperty("collapsed", QVariantMap());
                flick->setProperty("contentY", 0.0);
            } else {
                check(false, "inspector scroller");
            }
        }

        // Zoom on Scale, its graph dragged with the mouse, the Levels histogram and a section's copy and paste.
        if (QQuickItem *button = item("move_scale"); check(button && button->isVisible(), "scale offers a zoom")) {
            QQuickItem *flick = nullptr, *panel = button;
            for (; panel && !panel->property("collapsed").isValid(); panel = panel->parentItem())
                if (!flick && panel->property("contentY").isValid())
                    flick = panel;
            const auto reveal = [&](QQuickItem *what) {
                const double y = what->mapToItem(flick, QPointF()).y() + flick->property("contentY").toDouble();
                flick->setProperty("contentY", std::max(0.0, y - 60));
                spin(80);
            };
            if (check(flick && panel, "inspector scroller for the zoom")) {
                QVariantMap closed;
                for (const char *title : {"Fill", "Playback", "3D Layer", "Matte", "Parent", "Track", "Motion Blur",
                                          "Masks", "Effects", "Stylize", "Color", "Hue / Saturation"})
                    closed.insert(QLatin1String(title), true);
                panel->setProperty("collapsed", closed);
                spin(100);
                reveal(button);
                const auto zoom = [&] { return c.selected().value("zoom").toMap(); };
                input.click(button->mapToScene(QPointF(button->width() / 2, button->height() / 2)));
                check(zoom().value("mode").toString() == QLatin1String("in") && near(c.selected().value("scale").toDouble(), 2),
                      "the zoom button zooms to 200%");
                QQuickItem *graph = item("moveGraph_zoom");
                if (check(graph && graph->isVisible() && !item("moveGraph_xMove")->isVisible(), "the zoom shows its graph")) {
                    const double wide = graph->width() - 16, length = c.selected().value("length").toDouble();
                    const double p2 = zoom().value("p2").toDouble(), before = c.playhead();
                    // 200% in a graph from 100% to 300%, log scale.
                    const double y = 8 + 6 + 64 * (1 - std::log(2.0) / std::log(3.0));
                    const QPointF dot = graph->mapToScene(QPointF(8 + p2 / length * wide, y));
                    input.drag(dot, dot + QPointF(wide * 0.3, 0));
                    check(near(zoom().value("p2").toDouble(), p2 + length * 0.3, 0.1), "dragging the dot retimes the zoom");
                    check(near(c.selected().value("scale").toDouble(), 2), "a sideways drag keeps the scale");
                    check(near(c.playhead(), before, 0.001), "the playhead comes back after the drag");
                    window->grabWindow().save(out.filePath("zoom-graph.png"));
                    QQuickItem *lastMode = item("moveMode_zoom_out"), *from = item("moveFrom_zoom");
                    check(lastMode && from && lastMode->mapToScene(QPointF(lastMode->width(), 0)).x() < from->mapToScene(QPointF()).x(),
                          "the graph's controls fit a narrow Inspector");
                    c.undo();
                    check(near(zoom().value("p2").toDouble(), p2, 0.001), "one undo reverts the graph drag");
                    if (QQuickItem *both = item("moveMode_zoom_inOut"); check(both, "zoom modes")) {
                        input.click(both->mapToScene(QPointF(8, 9)));
                        check(zoom().value("mode").toString() == QLatin1String("inOut"), "In/Out picks its mode");
                    }
                }
                c.toggleMove("yMove");
                spin(80);
                check(item("moveGraph_yMove")->isVisible(), "the Y move shows its graph");
                c.copySection("transform");
                c.resetSection("transform");
                check(zoom().isEmpty() && near(c.selected().value("scale").toDouble(), 1), "a section resets");
                c.pasteSection("transform");
                check(zoom().value("mode").toString() == QLatin1String("inOut"), "a section pastes what was copied");
                if (QQuickItem *more = item("sectionMenu_levels"); check(more, "sections have a menu")) {
                    reveal(more);
                    input.click(more->mapToScene(QPointF(12, 10)));
                    QObject *menu = window->findChild<QObject *>("sectionMenu");
                    check(menu && menu->property("visible").toBool() && menu->property("key").toString() == QLatin1String("levels"),
                          "the section menu opens");
                    if (menu)
                        QMetaObject::invokeMethod(menu, "close");
                    spin(200);
                }
                QQuickItem *histogram = item("levelsHistogram"), *picture = item("levelsHistogramPicture");
                if (check(histogram && picture, "levels histogram")) {
                    check(waitFor([&] { return picture->property("status").toInt() == 1 && picture->implicitWidth() > 100; }, 5000),
                          "the histogram of the frame arrives");
                    const QPointF line = histogram->mapToScene(QPointF(histogram->width() / 2, 30));
                    input.drag(line, line - QPointF(histogram->width() * 0.2, 0));
                    check(near(c.selected().value("levelsMid").toDouble(), 127.5 - 51, 3), "dragging the middle line moves the midtones");
                    const QPointF dark = histogram->mapToScene(QPointF(1, 30));
                    input.drag(dark, dark + QPointF(histogram->width() * 0.1, 0));
                    check(near(c.selected().value("levels").toMap().value("black").toDouble(), 25.5, 3), "dragging the black line sets Black");
                    window->grabWindow().save(out.filePath("levels-histogram.png"));
                }
                c.setStylizePreset("Glitch");
                check(c.selected().value("stylizePreset").toString() == QLatin1String("Glitch")
                          && near(c.selected().value("stylize").toMap().value("glitch").toDouble(), 70), "a Stylize preset applies");
                for (const char *section : {"stylize", "levels", "transform"})
                    c.resetSection(section);
                panel->setProperty("collapsed", QVariantMap());
                flick->setProperty("contentY", 0.0);
                spin(100);
            }
        }

        c.setClipValue("track.size", 0.2);
        check(near(c.selected().value("track").toMap().value("size").toDouble(), 0.2), "track target set");
        const auto beforeTracking = c.session().revision();
        c.runTracking(false);
        check(c.tracking() && shown("trackCancel") && shown("trackProgress"), "tracking offers cancel and progress");
        c.cancelTracking();
        check(waitFor([&] { return !c.tracking(); }, 60'000) && c.session().revision() == beforeTracking,
              "cancelling tracking preserves the edit");
        c.runTracking(false);
        check(c.tracking() && waitFor([&] { return !c.tracking(); }, 60'000), "point tracking finishes");
        const auto samples = [&] { return c.selected().value("track").toMap().value("samples").toInt(); };
        check(samples() >= 2, "point tracking stores samples");
        c.undo();
        check(samples() == 0 && c.selected().value("track").toMap().contains("size"), "one undo drops the measurement");
        c.redo();
        const auto keys = [&] { return c.session().keyframes(c.selection().value(0), "x").size(); };
        c.applyTracking({});
        check(keys() >= 2, "stabilize writes keys");
        c.undo();
        check(keys() == 0, "one undo removes the keys");
        c.removeTracking();
        check(!c.selected().contains("track"), "remove track");
        c.discardChanges();
    }

    // A picture of the editor at work.
    c.openFile(saved);
    c.setPlayhead(0.7);
    for (const Clip &clip : clips(c))
        if (clip.kind == "video" && clip.start < 0.1) {
            c.select(clip.id, false);
            break;
        }
    waitFor([&] { return near(c.frameTime(), 0.7, 0.02); }, 10'000);
    spin(600);
    const QImage picture = window->grabWindow();
    check(!picture.isNull() && picture.save(out.filePath("selftest.png")), "screenshot");

    c.changeEffect("invert","add");
    spin(160);
    const auto effects=c.selected().value("effects").toList();
    check(effects.size()==1 && c.effectCatalog().size()==59,"effect catalog and stack");
    if (!effects.isEmpty()) {
        const auto uid=effects.first().toMap().value("uid").toString();
        const auto key="fx."+uid+".amount";
        c.setClipValue(key,65);
        c.toggleKey(key);
        spin(250);
        check(c.selected().value(key).toDouble()==65,"effect intensity and keyframe");
        check(window->grabWindow().save(out.filePath("effects.png")),"effects screenshot");
        c.changeEffect(uid,"remove");
    }
    const auto originalTab = c.activeTab();
    const auto originalSelection = c.selection();
    const auto originalTime = c.playhead();
    c.newProject(1280, 720, 30);
    check(c.activeTab() != originalTab && clips(c).isEmpty(), "new tab is independent");
    c.closeTab();
    check(c.activeTab() == originalTab && c.selection() == originalSelection
          && near(c.playhead(), originalTime, 0.001), "closing a tab restores selection and playhead");
    window->setProperty("showHome", true);
    spin(250);
    check(window->grabWindow().save(out.filePath("home.png")), "home screenshot");
    window->setProperty("showHome", false);
    QObject *workspace = window->findChild<QObject *>("editingWorkspace");
    auto *magicButton = window->findChild<QQuickItem *>("magicButton");
    QObject *magicPopup = window->findChild<QObject *>("magicPopup");
    if (check(magicButton && magicPopup, "Magic button and popup exist")) {
        spin(50);
        input.click(magicButton->mapToScene(QPointF(magicButton->width() / 2, magicButton->height() / 2)));
        spin(100);
        check(magicPopup->property("visible").toBool(), "Magic opens from the toolbar");
        QMetaObject::invokeMethod(magicPopup, "close");
    }
    for (const QString &preset : {QStringLiteral("premiere"), QStringLiteral("audio"), QStringLiteral("editing")}) {
        const bool applied = workspace && QMetaObject::invokeMethod(workspace, "applyPreset", Q_ARG(QVariant, QVariant(preset)));
        spin(150);
        check(applied && workspace->property("dual").toBool() == (preset == "premiere")
              && window->property("mediaShown").toBool() && window->property("inspectorShown").toBool()
              && workspace->property("current").toString() == preset, "workspace layout");
        check(window->grabWindow().save(out.filePath(preset + ".png")), "workspace screenshot");
    }

    // ---- Shell: preferences, tabs, ranges, proxies, settings and workspaces ----
    {
        const int revision = c.prefsRevision();
        c.setPref("selftest", 7);
        check(c.pref("selftest").toInt() == 7 && c.prefsRevision() > revision, "preference stored");
        c.setPref("snapping", false);
        check(!c.snapping(), "snapping preference applies");
        c.setPref("snapping", true);
        check(c.snapping(), "snapping preference applies back");

        c.newProject(1920, 1080, 30);
        c.importUrls({QUrl::fromLocalFile(media.filePath("a_clip.mp4"))});
        const QString shellAsset = c.media().value(0).toMap().value("id").toString();
        check(c.addAssetToTimeline(shellAsset, 0), "shell: clip on the timeline");
        c.setPreviewDivisor(3);
        c.setPlayhead(1.0);
        check(c.previewDivisor() == 3 && waitFor([&] { return c.frame().size() == QSize(640, 360); }, 10'000),
              "third resolution preview");
        c.setPreviewDivisor(2);

        // Ripple trim: Q drops what is before the playhead, W what is after.
        const auto videoClip = [&]() -> std::optional<Clip> {
            for (const Clip &clip : clips(c))
                if (clip.kind == "video")
                    return clip;
            return std::nullopt;
        };
        c.clearSelection();
        c.setPlayhead(2.0);
        c.rippleTrim(false);
        auto trimmed = videoClip();
        check(trimmed && near(trimmed->start, 0, 0.05) && near(trimmed->duration, 3, 0.1) && clips(c).size() == 2,
              "ripple trim previous (Q) closes the gap");
        for (int i = 0; i < 3 && videoClip() && !near(videoClip()->duration, 5, 0.05); ++i)
            c.undo();
        check(videoClip() && near(videoClip()->duration, 5, 0.05), "ripple trim undoes");
        c.setPlayhead(2.0);
        input.key(Qt::Key_W);
        trimmed = videoClip();
        check(trimmed && near(trimmed->start, 0, 0.05) && near(trimmed->duration, 2, 0.1),
              "W key trims the next edit to the playhead");

        // In and Out: I, O, then Alt+I clears only the In.
        c.setPlayhead(0.5);
        input.key(Qt::Key_I);
        c.setPlayhead(1.5);
        input.key(Qt::Key_O);
        check(c.composition().value("hasIn").toBool() && c.composition().value("hasOut").toBool(), "I and O mark a range");
        input.key(Qt::Key_I, Qt::AltModifier);
        check(!c.composition().value("hasIn").toBool() && c.composition().value("hasOut").toBool(),
              "Alt+I clears the In alone");
        input.key(Qt::Key_X, Qt::ShiftModifier);
        check(!c.composition().value("hasOut").toBool(), "Shift+X clears the range");
        if (QQuickItem *markIn = find(window->contentItem(), QStringLiteral("markIn"))) {
            c.setPlayhead(1.0);
            QMetaObject::invokeMethod(markIn, "clicked");
            check(c.composition().value("hasIn").toBool(), "transport In button");
            c.clearRange();
        } else {
            check(false, "transport In button exists");
        }

        // Tabs: the dot, Ctrl+Tab, Close Other Projects, Ctrl+Shift+H.
        c.newProject(1280, 720, 30);
        c.addSolid();
        spin(150);
        const auto flags = c.tabDirty();
        check(flags.size() == c.tabs().size() && flags.value(c.activeTab()).toBool(), "unsaved tab is flagged");
        QQuickItem *dot = find(window->contentItem(), "tabDot_" + QString::number(c.activeTab()));
        check(dot && dot->isVisible(), "unsaved dot is drawn on the tab");
        const int thisTab = c.activeTab();
        input.key(Qt::Key_Tab, Qt::ControlModifier);
        check(c.activeTab() != thisTab, "Ctrl+Tab switches project");
        input.key(Qt::Key_Backtab, Qt::ControlModifier | Qt::ShiftModifier);
        check(c.activeTab() == thisTab, "Ctrl+Shift+Tab goes back");
        c.closeOtherTabs();
        check(c.tabs().size() == 1 && c.activeTab() == 0 && c.dirty(), "Close Other Projects keeps the active one");
        input.key(Qt::Key_H, Qt::ControlModifier | Qt::ShiftModifier);
        check(window->property("showHome").toBool(), "Ctrl+Shift+H opens Home");
        window->setProperty("showHome", false);
        spin(150);

        // Hover scrubbing and reload.
        const QImage early = moga::mediaFrameAt(media.filePath("a_clip.mp4"), 0.2, QSize(320, 180));
        const QImage late = moga::mediaFrameAt(media.filePath("a_clip.mp4"), 4.0, QSize(320, 180));
        check(!early.isNull() && !late.isNull() && early != late, "hover scrub decodes different frames");
        c.importUrls({QUrl::fromLocalFile(media.filePath("e_clip.mp4"))});
        const QString reloadId = c.media().value(0).toMap().value("id").toString();
        c.reloadAsset(reloadId);
        check(c.status().startsWith("Reloaded") && !c.statusIsError(), "reload from disk");

        // Proxies. A 1280x720 video is made from the test clip, then proxied.
        const QString big = out.filePath("big.mp4");
        {
            EditSession scratch;
            scratch.newProject(1280, 720, 30);
            MediaAsset source;
            if (const auto clipInfo = probeMedia(media.filePath("a_clip.mp4"), &error)) {
                source.path = source.resolvedPath = media.filePath("a_clip.mp4");
                source.name = "a_clip";
                source.kind = clipInfo->kind;
                source.duration = clipInfo->duration;
                source.width = clipInfo->width;
                source.height = clipInfo->height;
                source.fps = clipInfo->fps;
                source.hasAudio = clipInfo->hasAudio;
            }
            const QString id = scratch.addAsset(source);
            scratch.addClip(id, {}, 0);
            ExportOptions options;
            options.path = big;
            QFile::remove(big);
            check(exportMovie(scratch.project(), QString(), options, [](double) { return true; }, &error),
                  "make a 1280x720 test video");
        }
        moga::setProxyFolder(out.filePath("proxies"));
        QDir(out.filePath("proxies")).removeRecursively();
        c.newProject(1280, 720, 30);
        c.importUrls({QUrl::fromLocalFile(big)});
        const QString bigId = c.media().value(0).toMap().value("id").toString();
        c.addAssetToTimeline(bigId, 0);
        c.setPlayhead(1.0);
        waitFor([&] { return near(c.frameTime(), 1.0, 0.02) && brightness(c.frame()) > 5; }, 10'000);
        const double original = brightness(c.frame());
        c.makeProxies({});
        check(c.proxiesBusy(), "making proxies runs in the background");
        check(waitFor([&] { return !c.proxiesBusy() && c.proxied().contains(bigId); }, 90'000), "proxy is made and attached");
        spin(1200);
        waitFor([&] { return near(c.frameTime(), 1.0, 0.02); }, 10'000);
        check(std::abs(brightness(c.frame()) - original) < 8 && !c.frame().isNull(), "preview through the proxy matches the original");
        check(QFileInfo::exists(moga::existingProxy(big)), "proxy file is found again by fingerprint");
        c.makeProxies({});
        check(c.status().startsWith("Nothing needs a proxy"), "a second request finds nothing to do");

        // The disk warning: a slow volume (faked) with the original and no proxy.
        const QString big2 = out.filePath("big2.mp4");
        QFile::remove(big2);
        QFile::copy(big, big2);
        qputenv("MOGA_FAKE_DISK_MBPS", "0.001");
        c.forgetDiskSpeeds();
        c.newProject(1280, 720, 30);
        c.importUrls({QUrl::fromLocalFile(big2)});
        c.addAssetToTimeline(c.media().value(0).toMap().value("id").toString(), 0);
        check(waitFor([&] { return c.shortfall().value("slow").toBool(); }, 15'000), "slow disk is detected");
        check(!c.shortfall().value("volume").toString().isEmpty(), "the warning names the volume");
        spin(300);
        window->grabWindow().save(out.filePath("shortfall.png"));
        c.makeProxies({});
        check(waitFor([&] { return !c.proxiesBusy() && c.shortfall().isEmpty(); }, 90'000), "proxies clear the warning");
        qunsetenv("MOGA_FAKE_DISK_MBPS");
        c.forgetDiskSpeeds();

        // Settings, About and Keyboard Shortcuts open; a setting changed in the window reaches the controller.
        for (const char *name : {"settingsDialog", "shortcutsDialog", "aboutDialog", "closeOthersDialog"}) {
            QObject *dialog = window->findChild<QObject *>(QLatin1String(name));
            if (!check(dialog, name))
                continue;
            QMetaObject::invokeMethod(dialog, "open");
            spin(250);
            check(dialog->property("visible").toBool(), "dialog opens");
            if (qstrcmp(name, "settingsDialog") == 0) {
                if (QQuickItem *combo = find(window->contentItem(), QStringLiteral("prefMediaView"))) {
                    QMetaObject::invokeMethod(combo, "activated", Q_ARG(int, 1));
                    check(c.pref("mediaView").toString() == "list", "media view setting reaches the controller");
                    QMetaObject::invokeMethod(combo, "activated", Q_ARG(int, 0));
                } else {
                    check(false, "media view setting exists");
                }
            }
            window->grabWindow().save(out.filePath(QString::fromLatin1(name) + ".png"));
            QMetaObject::invokeMethod(dialog, "close");
            spin(250);
        }

        // The extra workspaces, and that the last one is remembered.
        QObject *shell = window->findChild<QObject *>("editingWorkspace");
        for (const QString &preset : {QStringLiteral("premiere"), QStringLiteral("motion"), QStringLiteral("color"),
                                       QStringLiteral("audio")}) {
            const bool applied = shell && QMetaObject::invokeMethod(shell, "applyPreset", Q_ARG(QVariant, QVariant(preset)));
            spin(200);
            check(applied && shell->property("current").toString() == preset
                      && c.pref("workspace").toString().contains("\"key\":\"" + preset + "\""),
                  "workspace preset applies and is saved");
            window->grabWindow().save(out.filePath(preset + ".png"));
        }
        if (shell)
            QMetaObject::invokeMethod(shell, "applyPreset", Q_ARG(QVariant, QVariant(QStringLiteral("editing"))));
        spin(150);

        // Launch: the window always starts on Home, even with the last session's tabs restored; a project
        // given on the command line (Explorer double click, path argument) and the test modes skip it.
        check(startsOnHome(false, false, {}, true), "a plain launch starts on Home");
        check(!startsOnHome(false, false, {saved}, true), "a project given on the command line opens directly");
        check(startsOnHome(false, false, {saved}, false), "a project that failed to open falls back to Home");
        check(!startsOnHome(true, false, {}, true) && !startsOnHome(false, true, {saved}, true),
              "--selftest and --screenshot skip Home");
        const QString launch = out.filePath("recovery-launch");
        QDir(launch).removeRecursively();
        {
            ProjectController before;
            before.enableRecovery(launch);
            before.openFile(saved);
            before.addTitle(); // unsaved work, left behind
            before.writeRecovery();
        }
        c.enableRecovery(launch);
        check(c.hasRecovery(), "the last session's work is offered");
        window->setProperty("launchedHome", true);
        window->setProperty("showHome", true);
        const int tabsBeforeRecover = int(c.tabs().size());
        const bool recovered = QMetaObject::invokeMethod(window, "recoverAtLaunch");
        spin(150);
        check(recovered && c.dirty() && c.tabs().size() >= tabsBeforeRecover && window->property("showHome").toBool(),
              "restored work stays behind Home");
        window->setProperty("launchedHome", false); // opened from Explorer: no Home to return to
        window->setProperty("showHome", true);
        check(c.openFile(saved) && !window->property("showHome").toBool(), "opening a file directly skips Home");
        c.discardRecovery();
    }
    gestureChecks(c, window, input, QUrl::fromLocalFile(media.filePath("a_clip.mp4")));
    effectChecks(c, window, input, QUrl::fromLocalFile(media.filePath("a_clip.mp4")));
    audioChecks(c, window, input, QUrl::fromLocalFile(media.filePath("a_clip.mp4")));
    captionChecks(c, window, input, QUrl::fromLocalFile(media.filePath("a_clip.mp4")), out.filePath("transcripts"));

    QTemporaryDir folder;
    if (check(folder.isValid(), "linked media test folder exists")) {
        const QString file = QDir(folder.path()).filePath(QStringLiteral("linked-clip.mp4"));
        if (check(QFile::copy(media.filePath("a_clip.mp4"), file), "linked media fixture copied")) {
            c.newProject(640, 360, 30);
            window->setProperty("showHome", false);
            auto *workspace = window->findChild<QObject *>("editingWorkspace");
            if (workspace)
                QMetaObject::invokeMethod(workspace, "applyPreset", Q_ARG(QVariant, QVariant(QStringLiteral("editing"))));
            check(c.linkFolder(QUrl::fromLocalFile(folder.path())), "link folder in the editor");
            spin(120);
            QQuickItem *picker = find(window->contentItem(), QStringLiteral("linkedFolderPicker"));
            check(picker && picker->isVisible() && c.media().size() == 1, "Media panel shows linked folders and contents");

            const QSize original = window->size();
            const QSize minSize = window->minimumSize();
            window->setMinimumSize(QSize(1, 1));
            window->resize(760, 440);
            spin(200);
            for (const QString &name : {QStringLiteral("mediaDock"), QStringLiteral("programDock"),
                                        QStringLiteral("inspectorDock"), QStringLiteral("timeline")}) {
                const QQuickItem *pane = find(window->contentItem(), name);
                const auto bounds = pane ? pane->mapRectToScene(QRectF(0, 0, pane->width(), pane->height())) : QRectF();
                check(pane && pane->isVisible() && bounds.width() > 0 && bounds.height() > 0
                      && bounds.left() >= -1 && bounds.right() <= window->width() + 1
                      && bounds.top() >= -1 && bounds.bottom() <= window->height() + 1,
                      qPrintable(QStringLiteral("compact workspace fits %1").arg(name)));
            }
            const auto controlsFit = [window](const QString &leftName, const QString &rightName) {
                const auto *left = find(window->contentItem(), leftName);
                const auto *right = find(window->contentItem(), rightName);
                return left && right && left->mapToScene(QPointF(left->width(), 0)).x()
                    < right->mapToScene(QPointF()).x();
            };
            check(controlsFit("timelineEditTools", "timelineViewTools"), "compact timeline controls do not overlap");
            check(controlsFit("viewerTimeControls", "viewerOptions"), "compact timecode and viewer options do not overlap");
            const auto *stage = find(window->contentItem(), QStringLiteral("previewStage"));
            const auto *importButton = find(window->contentItem(), QStringLiteral("viewerImport"));
            check(stage && importButton && importButton->isVisible()
                  && stage->mapRectToScene(QRectF(0, 0, stage->width(), stage->height()))
                         .contains(importButton->mapRectToScene(QRectF(0, 0, importButton->width(), importButton->height()))),
                  "compact viewer keeps its import action inside the preview");
            check(window->grabWindow().save(out.filePath("compact-workspace.png")), "compact workspace screenshot");
            window->setMinimumSize(minSize);
            window->resize(original);
        }
    }
    for (const QString &warning : warnings)
        std::printf("     %s\n", qPrintable(warning));
    check(warnings.isEmpty(), "no QML warnings");
    std::printf("%d failure(s)\n", failures);
    std::fflush(stdout);
    return failures;
}

