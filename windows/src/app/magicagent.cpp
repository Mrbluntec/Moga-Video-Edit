#include "magicagent.h"
#include "projectcontroller.h"

#include "agentcli.h"
#include "mcpserver.h"
#include "mentions.h"

#include <QFileInfo>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QThreadPool>
#include <QUuid>

#include <algorithm>

// One-to-one port of Mac Magic/MagicAgent.swift for Windows: the CLI of an external agent runs the
// request over a hidden draft of the document (its own ProjectController, reached only through
// ?draft=<token> on the MCP server), reads the brief from its stdin or argument line and says what it
// is doing over one JSON object a line. When it finishes, what it left is applied on the main project
// as ONE undo step, inside the same revision/generation/gesture/export guards the local Magic keeps; a
// stop, a failure or a timeout throws the draft away and nothing is touched.

namespace {

QString hitKey(const moga::mentions::Hit &hit)
{
    return QStringLiteral("%1:%2:%3:%4")
        .arg(int(hit.kind))
        .arg(hit.only ? QStringLiteral("1") : QStringLiteral("0"))
        .arg(hit.id, hit.path);
}

int trackOrderFor(const moga::Project &p, const moga::Clip &clip)
{
    for (qsizetype i = 0; i < p.videoTracks.size(); ++i)
        if (p.videoTracks.at(i).id == clip.trackId)
            return int(p.videoTracks.size() - i);
    for (qsizetype i = 0; i < p.audioTracks.size(); ++i)
        if (p.audioTracks.at(i).id == clip.trackId)
            return int(p.videoTracks.size() + 1 + i);
    return 0;
}

// What one clip looks like in the brief ("Day one.mov on V1 5.00s-12.00s (id …)"), as the Mac writes it.
QString describeClip(const moga::Project &p, const moga::Clip &clip)
{
    QString track;
    for (qsizetype i = 0; i < p.videoTracks.size(); ++i)
        if (p.videoTracks.at(i).id == clip.trackId)
            track = QStringLiteral("V%1").arg(i + 1);
    if (track.isEmpty())
        for (qsizetype i = 0; i < p.audioTracks.size(); ++i)
            if (p.audioTracks.at(i).id == clip.trackId)
                track = QStringLiteral("A%1").arg(i + 1);
    return QObject::tr("\"%1\" on %2 %3s-%4s (id %5)")
        .arg(p.clipName(clip), track)
        .arg(clip.start, 0, 'f', 2)
        .arg(clip.end(), 0, 'f', 2)
        .arg(clip.id);
}

QList<moga::Clip> clipsSortedByTrack(const moga::Project &p, QList<moga::Clip> clips)
{
    std::stable_sort(clips.begin(), clips.end(), [&p](const moga::Clip &a, const moga::Clip &b) {
        return trackOrderFor(p, a) < trackOrderFor(p, b);
    });
    return clips;
}

// Where the person was in the editor and what each @ in the request means, said only when their words
// point at it (Mac MagicAgent.pointing, with this port's folder tree instead of MediaTree).
QString pointingText(const QString &request, const moga::Project &p, double playhead,
                     const QStringList &selected)
{
    using namespace moga::mentions;
    const QList<MediaName> media = mediaAssets(p);
    const QList<ClipLabel> labels = clipLabels(p);
    const QList<MarkerLabel> marks = markerLabels(p);
    const QList<FolderLabel> folders = folderLabels(p);
    const QList<Hit> mentions = find(request, media, labels, marks, folders);
    if (p.clips.isEmpty() && mentions.isEmpty())
        return QString();

    QStringList whereLines;
    if (!p.clips.isEmpty()) {
        QList<moga::Clip> under;
        for (const moga::Clip &c : p.clips)
            if (c.kind != QLatin1String("audio") && c.start <= playhead + 1e-6 && playhead < c.end() - 1e-6)
                under.append(c);
        under = clipsSortedByTrack(p, under);
        QStringList over;
        for (const moga::Clip &c : under)
            over << describeClip(p, c);
        whereLines << QStringLiteral("- Playhead: %1s").arg(playhead, 0, 'f', 2)
                + (over.isEmpty() ? QString() : QStringLiteral(", over ") + over.join(QStringLiteral("; ")));
        QStringList chosen;
        for (const QString &id : selected)
            for (const moga::Clip &c : p.clips)
                if (c.id == id) {
                    chosen << describeClip(p, c);
                    break;
                }
        whereLines << QStringLiteral("- Selected: ")
                + (chosen.isEmpty()
                       ? QStringLiteral("nothing")
                       : QStringLiteral("%1 clip%2: %3")
                             .arg(chosen.size())
                             .arg(chosen.size() == 1 ? QString() : QStringLiteral("s"))
                             .arg(chosen.join(QStringLiteral("; "))));
        const QString range = (p.inPoint && p.outPoint && *p.inPoint >= 0 && *p.outPoint >= 0)
            ? QStringLiteral("%1s to %2s").arg(*p.inPoint, 0, 'f', 2).arg(*p.outPoint, 0, 'f', 2)
            : QStringLiteral("none");
        whereLines << QStringLiteral("- In/out range: %1").arg(range);
    }
    QStringList meant;
    QStringList said;
    for (const Hit &hit : mentions) {
        const QString key = hitKey(hit);
        if (said.contains(key))
            continue;
        said << key;
        switch (hit.kind) {
        case Mention::Playhead:
            meant << QStringLiteral("@playhead means the playhead above.");
            break;
        case Mention::Selected:
            meant << (selected.isEmpty()
                          ? QStringLiteral("@selected: nothing was selected, so do the best you can from the rest of what they said.")
                          : QStringLiteral("@selected means exactly the selected clips above, no others."));
            break;
        case Mention::Range:
            meant << ((p.inPoint && p.outPoint && *p.inPoint >= 0 && *p.outPoint >= 0)
                          ? QStringLiteral("@in-out means the in/out range above.")
                          : QStringLiteral("@in-out: no in/out range was set, so do the best you can from the rest of what they said."));
            break;
        case Mention::MediaAsset:
            for (const moga::MediaAsset &a : p.assets)
                if (a.id == hit.id) {
                    meant << QStringLiteral("@%1 means the library file %1 (asset_id %2).").arg(a.name, a.id);
                    break;
                }
            break;
        case Mention::Clip:
            for (const moga::Clip &c : p.clips)
                if (c.id == hit.id) {
                    for (const ClipLabel &l : labels)
                        if (l.id == hit.id) {
                            meant << QStringLiteral("@clip:%1 means exactly one clip on the timeline: %2.")
                                      .arg(l.name, describeClip(p, c));
                            break;
                        }
                    break;
                }
            break;
        case Mention::Marker:
            for (const MarkerLabel &l : marks)
                if (l.id == hit.id) {
                    meant << QStringLiteral("@%1 (or @marker:%1) means the marker \"%1\" at %2s on the timeline.")
                              .arg(l.name)
                              .arg(l.time, 0, 'f', 2);
                    break;
                }
            break;
        case Mention::Folder:
            for (const FolderLabel &f : folders)
                if (f.path == hit.path) {
                    const QStringList chosenList = f.filesFor(request, hit.only);
                    QSet<QString> chosenSet;
                    for (const QString &id : chosenList)
                        chosenSet.insert(id);
                    const int skipped = f.files.size() - chosenSet.size();
                    if ((hit.only || onlyDirect(request)) && !f.direct.isEmpty()) {
                        // They asked for only what is directly in it: said outright, so "all" can't read as
                        // the sub-folders too (Mac's onlyDirect branch).
                        QStringList listed;
                        int shown = 0;
                        for (const moga::MediaAsset &a : p.assets) {
                            if (!chosenSet.contains(a.id) || shown >= 60)
                                continue;
                            listed << QStringLiteral("%1 (asset_id %2)").arg(a.name, a.id);
                            ++shown;
                        }
                        meant << QStringLiteral(
                            "@folder:%1%2 means ONLY the %3 library file%4 directly in the Media folder \"%5\": %6%7. "
                            "%8 the folders inside it, so don't use any of the %9 file%10 in its sub-folders. \"All\" "
                            "in their request means all of these files: every one goes in the edit, even if only briefly.")
                            .arg(f.label,
                                 hit.only ? QStringLiteral(":only") : QString(),
                                 QString::number(chosenList.size()),
                                 chosenList.size() == 1 ? QString() : QStringLiteral("s"),
                                 f.label,
                                 listed.join(QStringLiteral(", ")),
                                 shown < chosenList.size()
                                     ? QStringLiteral(", and %1 more (list_media gives each file's folder)")
                                           .arg(chosenList.size() - shown)
                                     : QString(),
                                 hit.only ? QStringLiteral("That leaves out")
                                          : QStringLiteral("They asked to leave out"),
                                 QString::number(skipped),
                                 skipped == 1 ? QString() : QStringLiteral("s"));
                    } else {
                        // Its files by where they sit: directly in it, then each folder inside it (Mac's
                        // MediaTree groups).
                        QHash<QString, QStringList> names;
                        QHash<QString, bool> directlyIn;
                        int shown = 0;
                        for (const moga::MediaAsset &a : p.assets) {
                            if (!chosenSet.contains(a.id) || shown >= 60)
                                continue;
                            const QFileInfo file(a.resolvedPath.isEmpty() ? a.path : a.resolvedPath);
                            const FolderLabel *place = nullptr;
                            for (const FolderLabel &l : folders)
                                if (l.direct.contains(a.id)) {
                                    place = &l;
                                    break;
                                }
                            const QString home = place && place->path != f.path ? place->label : f.label;
                            directlyIn[home] = place == nullptr || place->path == f.path;
                            names[home] << file.fileName();
                            ++shown;
                        }
                        QStringList groups;
                        for (auto it = names.constBegin(); it != names.constEnd(); ++it)
                            groups << QStringLiteral("%1 \"%2\": %3.")
                                .arg(directlyIn.value(it.key()) ? QStringLiteral("Directly in")
                                                                : QStringLiteral("In"),
                                     it.key(), it->join(QStringLiteral(", ")));
                        const QString note = f.files.size() > 60
                            ? QStringLiteral(" (list_media gives each file's folder)")
                            : QString();
                        meant << QStringLiteral(
                            "@folder:%1 means the %2 library file%3 in the Media folder \"%1\" and the folders "
                            "inside it%4. %5 Use all of them unless they ask otherwise: for example only the files "
                            "directly in the folder (not the folders inside it), or leaving a folder out. If they ask "
                            "for all of them, every one of those files goes in the edit, even if only briefly.")
                            .arg(f.label,
                                 QString::number(chosenList.size()),
                                 chosenList.size() == 1 ? QString() : QStringLiteral("s"),
                                 note,
                                 groups.join(QStringLiteral(" ")));
                    }
                    break;
                }
            break;
        }
    }
    QString out;
    if (!whereLines.isEmpty())
        out += QStringLiteral("Where they were in the editor when they asked:\n")
            + whereLines.join(QStringLiteral("\n")) + QLatin1Char('\n');
    if (!meant.isEmpty()) {
        QStringList sorted = meant;
        sorted.sort();
        out += QStringLiteral("They pointed with @: ") + sorted.join(QStringLiteral(" "))
            + QStringLiteral(" Act on exactly what they pointed at.\n");
    }
    // The times they typed, in timeline seconds, with what is there (the viewer's timecode ends in frames).
    QStringList timed;
    const QString marked = markersAsTimes(request, p);
    const std::optional<moga::mentions::Span> spanNow = spanOf(marked, p.fps);
    if (spanNow) {
        QList<moga::Clip> over;
        for (const moga::Clip &c : p.clips)
            if (c.kind != QLatin1String("audio") && c.start < spanNow->end - 1e-6
                && c.end() > spanNow->start + 1e-6)
                over.append(c);
        std::stable_sort(over.begin(), over.end(), [&p](const moga::Clip &a, const moga::Clip &b) {
            return std::make_pair(a.start, trackOrderFor(p, a)) < std::make_pair(b.start, trackOrderFor(p, b));
        });
        QStringList overText;
        for (const moga::Clip &c : over)
            overText << describeClip(p, c);
        timed << QStringLiteral("\"%1\" is %2s to %3s on the timeline")
                .arg(spanNow->text)
                .arg(spanNow->start, 0, 'f', 2)
                .arg(spanNow->end, 0, 'f', 2)
            + (overText.isEmpty() ? QString()
                                  : QStringLiteral(", over ") + overText.join(QStringLiteral("; ")))
            + QStringLiteral(".");
    }
    for (const moga::mentions::Typed &typed : times(marked, p.fps)) {
        if (typed.unitOnly)
            continue;
        if (spanNow && spanNow->text.contains(typed.text))
            continue;
        QList<moga::Clip> under;
        for (const moga::Clip &c : p.clips)
            if (c.kind != QLatin1String("audio") && c.start <= typed.seconds + 1e-6
                && typed.seconds < c.end() - 1e-6)
                under.append(c);
        QList<moga::Clip> underSorted = clipsSortedByTrack(p, under);
        QStringList underText;
        for (const moga::Clip &c : underSorted)
            underText << describeClip(p, c);
        timed << QStringLiteral("\"%1\" is %2s (if it's a place on the timeline")
                .arg(typed.text)
                .arg(typed.seconds, 0, 'f', 2)
            + (underText.isEmpty() ? QString()
                                   : QStringLiteral(", over ") + underText.join(QStringLiteral("; ")))
            + QStringLiteral("; it may be a length instead).");
    }
    if (!timed.isEmpty())
        out += QStringLiteral("Times in their request: ") + timed.join(QStringLiteral(" ")) + QLatin1Char('\n');
    if (!whereLines.isEmpty())
        out += QStringLiteral("Use the playhead, selection and range only when their words point at them "
                              "(\"here\", \"this clip\", \"these\", \"this spot\", \"from here on\", or an @). "
                              "Otherwise the request is about the whole edit, whatever happens to be selected.\n");
    return out.trimmed();
}

// The brief the agent reads instead of the bare request (Mac MagicAgent.brief).
QString buildBrief(const QString &request, const moga::Project &p, double playhead,
                   const QStringList &selected)
{
    const QString ask = request.trimmed();
    qint64 onTimeline = 0;
    for (const moga::Clip &c : p.clips)
        if (c.kind != QLatin1String("audio"))
            ++onTimeline;
    const bool hasEdit = onTimeline > 0;
    QStringList lines;
    lines << QStringLiteral(
        "You're the editor in MogaVideoEdit, the video editor open on this computer. Use only the "
        "mogavideoedit tools, and don't stop to ask anything: nobody can answer until you've finished. If "
        "what they wrote isn't about the video (a question, a chat), just answer it in a sentence or two: "
        "don't look at the media or change anything.");
    lines << (hasEdit
                  ? QStringLiteral("They didn't ask for anything in particular: make the edit on the timeline better, the way a skilled editor would.")
                  : QStringLiteral("They didn't ask for anything in particular: make the best short video you can from the library, the way a skilled editor would cut it to share."));
    if (!ask.isEmpty())
        lines << QStringLiteral("What they asked for: \"%1\"").arg(ask);
    if (const QString pointed = pointingText(request, p, playhead, selected); !pointed.isEmpty())
        lines << pointed;
    lines << (hasEdit
                  ? QStringLiteral("The timeline already has an edit (%1 clips, about %2 seconds). Work on that edit: change it to "
                                   "do what they asked, and keep what already works. Don't delete it and start again unless they "
                                   "asked for something new.")
                        .arg(onTimeline)
                        .arg(std::lround(p.view(QString()).duration()))
                  : QStringLiteral("The timeline is empty: build the video from the library."));
    lines << QStringLiteral(
        "Use what's in the library (list_media) and MogaVideoEdit's own titles, transitions, colour and "
        "sound levels. The one thing you can add is music or sound you find online, with download_media "
        "(see below). If what they asked for needs something else the library doesn't have (a logo, more "
        "footage), do the best you can without it, and say what was missing at the end.");

    lines << QStringLiteral(
        "Finding music or sound: only when they ask for it, or the edit clearly needs music and the "
        "library has none. Search the web for tracks that are royalty-free and need no attribution (for "
        "example CC0, or a site licence that says no credit is required), and read the licence to make "
        "sure. Choose one that suits the footage's mood and pace. Then download_media the direct link to "
        "the audio file (not the web page), with the page you found it on and what the licence says, and "
        "use it like any other music. Never take music from a place that doesn't clearly allow it. At the "
        "end, name the track, where it's from and its licence.");

    lines << QStringLiteral(
        "Your edits go into a draft that the person sees all at once, played onto their timeline, when you "
        "finish. So take the time to get it right; if a step goes wrong, history undoes it.");

    lines << QStringLiteral(
        "How to work:\n"
        "1. get_project and list_media.\n"
        "2. list_media says what each clip \"shows\" (seen on this computer): a quick guide to find shots "
        "by what's in them, and search_media finds shots by what they show or what's said in them, with "
        "times. Look at the footage with look_at_media to see what's in each shot, then save what you saw "
        "with note_media. A clip whose list_media \"notes\" already say what's in it needn't be looked at "
        "again unless you need an exact frame. If people talk in it (list_media says \"speech\"), "
        "get_transcript gives what's said with times: cut pauses, retakes and filler between sentences, "
        "keep sentences whole, and put other shots over the talking where it helps. For captions or "
        "subtitles, use set_captions, never add_title: it captions what's said, timed to the speech, and "
        "keeps up with every later edit; its edit option fixes a misheard word or takes a caption out. "
        "analyze_media finds a clip's best moments, or a song's tempo and bar starts.\n"
        "3. Choose. Leave out shots that are blurry, dark, shaky, accidental, near-duplicates of a better "
        "one, or screenshots. Find an order that tells something: an opening that sets the scene, a build, "
        "the best moments, and a shot that feels like an ending. Prefer moments where something happens, "
        "faces and expressions, and variety of framing.\n"
        "4. Cut. Shots on V1 back to back with no gaps, using source_start and duration (or trim_clip) to "
        "keep just the best part of each. With music: the song on A1 from 0, cut on bar starts or beats, "
        "shorter shots where the music is busy and longer where it's calm, end on a bar start, and turn "
        "the clips' own sound down to about -20 dB unless someone is talking and it matters. Without "
        "music: keep the clips' sound and cut where the action or sound makes a natural break. If most of "
        "the footage is vertical and the timeline is empty, set_sequence to 1080 by 1920 first.\n"
        "5. To make an edit shorter or keep people watching: open on the strongest moment, cut the slow "
        "starts and ends of shots, drop weak or repeated shots, and close every gap (delete_clips with "
        "ripple, or move clips).\n"
        "6. Speed: set_speed speeds a clip up (4 to 20 times for a timelapse) or slows it down. Turn a "
        "sped-up clip's own sound right down (set_audio gain_db -60) unless they asked to keep it. "
        "set_speed_ramp eases the speed within a clip: a slow-motion moment on the best part of an action "
        "(look at the frames to find it), fast-normal-fast on travel shots, or ramping up into a cut and "
        "down out of it on the next shot. Use ramps when asked, or sparingly where they make the moment. "
        "set_transform's zoom pushes in on a moment or follows the action in a screen recording (focus_x "
        "and focus_y say where to look): use it when asked, or sparingly. For a long video like a vlog, "
        "keep what people say whole, and use short titles to mark each part.\n"
        "7. Finish. Colour only when they asked for it, or when the footage clearly needs it (look at the "
        "frames): shots from different cameras or light that don't match, or shots too dark or washed "
        "out. Then one look from list_looks, or small set_grade fixes, on every shot so it feels like one "
        "film. Otherwise leave colour as it is, and on an existing edit don't change colour unless they "
        "asked. set_transform reframes a shot (to keep a subject in a vertical frame); set_title_style "
        "sets a title's font, size, colour and place. Markers (set_marker), the in/out range, freeze "
        "frames, reversing, detaching sound, track switches and solids only when they ask for them. "
        "Titles and text only when they asked for them, or the kind of video needs them (a vlog's parts); "
        "most videos don't. Fade music out over the last 2 seconds. A dissolve or dip to black only where "
        "it helps, never on every cut.\n"
        "8. Check a few moments with get_frame and fix what's wrong.\n"
        "\n"
        "When you're done, write one or two short sentences for the person: what you made or changed, and "
        "anything you couldn't do and why. Plain words, no lists, no ids.\n");
    return lines.join(QStringLiteral("\n\n"));
}

} // namespace

MagicAgent::MagicAgent(ProjectController &controller, QObject *parent)
    : QObject(parent), m_controller(controller)
{
    // The tools the Mac keeps out of a Magic draft, plus the ones this port refuses for the same
    // reason: anything that would touch the person's own project, their other work or their disk, and
    // anything that changes which part of the draft the run is editing. Mac MCPTools.notForDrafts and
    // its notInMagic() calls; `export` and `magic` ride with them (the agent must not export the
    // person's project or stop the very run keeping it busy).
    for (const char *name :
         {"add_camera_layer", "add_light_layer", "add_null_3d", "align_clips", "distribute_clips",
          "set_track_target", "track_point", "analyze_camera", "apply_camera_track", "make_proxies",
          "set_ui", "new_project", "open_project", "save_project", "save_project_as", "package_project",
          "close_project", "close_tab", "clear_recents", "set_settings", "rename_composition",
          "delete_composition", "switch_composition", "reveal_properties", "import_media", "auto_edit",
          "precompose", "export", "magic"}) {
        m_refused.insert(QLatin1String(name));
    }

    m_timeoutTimer.setInterval(1000);
    connect(&m_timeoutTimer, &QTimer::timeout, this, [this] {
        if (!running())
            return;
        const int timeout = int(m_controller.pref(QStringLiteral("magicAgentTimeout"), 1200).toDouble());
        if (timeout <= 0 || m_elapsed.elapsed() / 1000 < timeout)
            return;
        m_stopped = true;
        m_failure = tr("%1 ran out of time: %2 seconds.").arg(m_agentName).arg(timeout);
        note(m_failure);
        moga::agentcli::killJob(m_job); // the whole tree, not the shell alone
        m_job = 0;
        if (m_process)
            m_process->kill();
    });

    // Fill the CLIs cache off the interface thread (nothing probes from the UI: each candidate is
    // verified by really running --version): the Magic tabs read it through state().
    // Drafts (controllers with a parent, MagicAgent::openDraft) never prime: they are short-lived
    // copies and the probe would outlive them.
    if (!controller.parent()) {
        QPointer<MagicAgent> self(this);
        QThreadPool::globalInstance()->start([self] {
            moga::agentcli::find(moga::agentcli::Kind::Claude);
            moga::agentcli::find(moga::agentcli::Kind::Codex);
            moga::agentcli::find(moga::agentcli::Kind::Antigravity);
            if (self)
                QMetaObject::invokeMethod(self, [self] {
                    if (self)
                        emit self->stateChanged();
                }, Qt::QueuedConnection);
        });
    }
}

MagicAgent::~MagicAgent()
{
    m_timeoutTimer.stop();
    moga::agentcli::killJob(m_job);
    m_job = 0;
    if (m_process && m_process->state() != QProcess::NotRunning) {
        m_process->kill();
        m_process->waitForFinished(3000);
    }
    discardDraft();
}

void MagicAgent::wireServer(moga::mcp::Server *server)
{
    m_server = server;
    if (!server)
        return;
    server->setDraftRouter([this](const QString &token, const QString &tool) -> moga::mcp::DraftRoute {
        moga::mcp::DraftRoute route;
        if (!m_draft || !m_draftTools || token != m_token)
            return route; // stopped, timed out or already applied
        route.tools = m_draftTools.get();
        if (!tool.isEmpty() && m_refused.contains(tool))
            route.blocked = true;
        return route;
    });
}

void MagicAgent::note(const QString &text)
{
    m_status = text;
    emit stateChanged();
}

QVariantMap MagicAgent::state() const
{
    QVariantMap s;
    const bool run = running();
    s.insert("running", run);
    s.insert("busy", run);
    if (!m_agentId.isEmpty()) {
        s.insert("agent", m_agentId);
        s.insert("agent_name", m_agentName);
        s.insert("stage", run ? QVariant(m_agentId) : QVariant());
        s.insert("seconds", double(run ? m_elapsed.elapsed() / 1000 : 0));
    }
    if (!m_model.isEmpty())
        s.insert("model", m_model);
    if (!m_effort.isEmpty())
        s.insert("effort", m_effort);
    if (!m_status.isEmpty())
        s.insert("status", m_status);
    QVariantMap installed;
    installed.insert("claude", moga::agentcli::available(moga::agentcli::Kind::Claude));
    installed.insert("codex", moga::agentcli::available(moga::agentcli::Kind::Codex));
    installed.insert("agy", moga::agentcli::available(moga::agentcli::Kind::Antigravity));
    s.insert("installed", installed);
    return s;
}

void MagicAgent::recordPrompt(const QString &text, const QString &tab)
{
    // In the project file, like the Mac (magicHistory, last 20, each once); not an undoable edit.
    m_controller.session().recordMagicPrompt(text, tab);
}

bool MagicAgent::openDraft()
{
    if (m_draft || running())
        return false;
    if (m_controller.exporting() || m_controller.session().inGesture())
        return false;
    const quint64 revision = m_controller.session().revision();
    const quint64 generation = m_controller.documentContext().toULongLong();
    auto draft = std::make_unique<ProjectController>(&m_controller);
    // The copy is the draft's whole world: the document with media resolved, nothing of the app.
    draft->replaceSession(m_controller.session().document(), m_controller.session().filePath());
    if (revision != m_controller.session().revision()) // nothing moved while copying
        return false;
    m_draft = std::move(draft);
    m_draftTools = std::make_unique<moga::mcp::Tools>(m_draft.get(), m_draftHistory, this);
    m_revision = revision;
    m_generation = generation;
    m_composition = m_controller.session().activeCompositionId();
    m_token = QUuid::createUuid().toString(QUuid::WithoutBraces).remove(QLatin1Char('-')).toLower();
    m_selected = m_controller.selection();
    return true;
}

void MagicAgent::discardDraft()
{
    m_draftTools.reset();
    m_draft.reset();
    m_token.clear();
    m_folder.reset();
}

bool MagicAgent::applyDraft(const QString &undoName)
{
    if (!m_draft)
        return false;
    // The same guards the local Magic keeps (ProjectController::autoEdit): the document, the
    // composition and the state of the editor are the ones the run started with.
    if (m_controller.exporting() || m_controller.session().inGesture())
        return false;
    if (m_revision != m_controller.session().revision()
        || m_generation != m_controller.documentContext().toULongLong()
        || m_composition != m_controller.session().activeCompositionId())
        return false;
    const moga::Project final = m_draft->session().project();
    const bool changed = m_controller.session().change(undoName, [&final](moga::Project &p) {
        // The run's whole Main Comp: sequence, tracks, clips, markers, in/out, and the library as the
        // agent left it (its downloaded music rides with the assets). One undo step of the caller.
        p.width = final.width;
        p.height = final.height;
        p.fps = final.fps;
        p.hdr = final.hdr;
        p.settingsLocked = final.settingsLocked;
        p.inPoint = final.inPoint;
        p.outPoint = final.outPoint;
        p.videoTracks = final.videoTracks;
        p.audioTracks = final.audioTracks;
        p.clips = final.clips;
        p.markers = final.markers;
        for (const moga::MediaAsset &asset : final.assets)
            if (!p.asset(asset.id))
                p.assets.append(asset);
        return true;
    });
    return changed;
}

bool MagicAgent::start(const QString &agentId, const QString &request, const QString &model,
                       const QString &effort)
{
    const std::optional<moga::agentcli::Kind> kind = moga::agentcli::kindOf(agentId);
    if (!kind) {
        note(tr("Unknown agent: %1.").arg(agentId));
        return false;
    }
    if (running()) {
        note(tr("Magic is already running."));
        return false;
    }
    if (m_controller.exporting() || m_controller.session().inGesture()) {
        note(tr("Finish the current edit or export before starting Magic."));
        return false;
    }
    if (!m_controller.session().activeCompositionId().isEmpty()) {
        note(tr("Open Main Comp to run Magic."));
        return false;
    }
    if (!m_server || !m_server->isListening()) {
        note(tr("Magic needs MogaVideoEdit's server on this computer."));
        return false;
    }
    // The CLI search walks PATH and the known routes and verifies each candidate with its own
    // --version; results are cached for the run of the computer. A miss is "not installed", not an
    // error.
    const auto found = moga::agentcli::find(*kind);
    if (!found) {
        // The copy is not needed for a run that cannot happen: the token dies here too.
        discardDraft();
        m_status = tr("%1 is not installed on this computer.").arg(moga::agentcli::displayName(*kind));
        emit stateChanged();
        return false;
    }
    if (m_draft && (m_revision != m_controller.session().revision()
                    || m_generation != m_controller.documentContext().toULongLong()
                    || m_composition != m_controller.session().activeCompositionId())) {
        // A draft kept from an unfinished start of a previous ask cannot apply to a changed project.
        discardDraft();
    }
    if (!m_draft && !openDraft()) {
        note(tr("Magic cannot start while the project is being edited."));
        return false;
    }
    m_agentId = moga::agentcli::kindId(*kind);
    m_agentName = moga::agentcli::displayName(*kind);
    m_model = model;
    m_effort = effort;
    m_request = request.trimmed();
    m_lastMessage.clear();
    m_failure.clear();
    m_errorText.clear();
    m_pending.clear();
    m_stopped = false;
    m_elapsed.start();
    m_brief = buildBrief(m_request, m_controller.session().project(), m_controller.playhead(),
                         m_selected);

    m_folder = std::make_unique<QTemporaryDir>();
    if (!m_folder->isValid()) {
        m_folder.reset();
        note(tr("Magic couldn't make an empty folder for %1.").arg(m_agentName));
        m_stopped = true;
        return false;
    }
    const QString url = QStringLiteral("http://127.0.0.1:%1/mcp?draft=%2").arg(m_server->port()).arg(m_token);
    // The connection never rides a proxy: the loopback sits behind NO_PROXY for this run only.
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    QString noProxy = environment.value(QStringLiteral("NO_PROXY"));
    if (noProxy.isEmpty())
        noProxy = environment.value(QStringLiteral("no_proxy"));
    noProxy = noProxy.isEmpty() ? QStringLiteral("127.0.0.1,localhost")
                                : noProxy + QStringLiteral(",127.0.0.1,localhost");
    environment.insert(QStringLiteral("NO_PROXY"), noProxy);
    environment.insert(QStringLiteral("no_proxy"), noProxy);

    auto process = std::make_unique<QProcess>(this);
    process->setWorkingDirectory(m_folder->path());
    process->setProcessEnvironment(environment);
    process->setProcessChannelMode(QProcess::SeparateChannels);
    switch (*kind) {
    case moga::agentcli::Kind::Claude: {
        const QString config = QStringLiteral(
            "{\"mcpServers\":{\"mogavideoedit\":{\"type\":\"http\",\"url\":\"%1\"}}}")
            .arg(url);
        process->setProgram(found->path);
        process->setArguments(moga::agentcli::claudeArgs(config, m_model, m_effort));
        break;
    }
    case moga::agentcli::Kind::Codex:
        process->setProgram(found->path);
        process->setArguments(moga::agentcli::codexArgs(url, m_folder->path(), m_model, m_effort));
        break;
    case moga::agentcli::Kind::Antigravity:
        // The endpoint the agent had goes back in after the run; the run point mogavideoedit at this
        // draft now (Mac MagicAgent.launch).
        m_agyPath = found->path;
        m_agySavedUrl = QStringLiteral("http://127.0.0.1:%1/mcp").arg(m_server->port());
        moga::agentcli::runSync(found->path, {QStringLiteral("mcp"), QStringLiteral("add"),
                                        QStringLiteral("--type"), QStringLiteral("http"),
                                        QStringLiteral("mogavideoedit"), url});
        process->setProgram(found->path);
        process->setArguments(moga::agentcli::agyArgs(m_model, m_brief));
        break;
    }
    connect(process.get(), &QProcess::readyReadStandardOutput, this, &MagicAgent::readStream);
    connect(process.get(), &QProcess::readyReadStandardError, this, &MagicAgent::readError);
    // The 150 ms wait lets the last lines of output land first, as the Mac does.
    connect(process.get(), &QProcess::finished, this, [this](int code) {
        QTimer::singleShot(150, this, [this, code] { finish(code); });
    });
    m_process = std::move(process);
    m_process->start();
    if (m_process->state() == QProcess::NotRunning) {
        m_failure = tr("Couldn't start %1: %2.").arg(m_agentName, m_process->errorString());
        note(m_failure);
        m_stopped = true;
        cleanup();
        return false;
    }
    m_job = moga::agentcli::assignJob(*m_process);
    if (m_job == 0)
        note(tr("%1 is starting (its stop will be to the program only).").arg(m_agentName));
    m_timeoutTimer.start();
    // The brief rides in stdin for Claude and Codex, inside the argument line for Antigravity.
    if (*kind != moga::agentcli::Kind::Antigravity) {
        m_process->write(m_brief.toUtf8());
        m_process->closeWriteChannel();
    }
    recordPrompt(m_request, m_agentId);
    note(tr("%1 is thinking").arg(m_agentName));
    emit stateChanged();
    return true;
}

void MagicAgent::stop()
{
    if (!running() && !m_draft)
        return;
    m_stopped = true;
    note(tr("Stopping…"));
    if (m_process) {
        moga::agentcli::killJob(m_job); // the whole tree dies; the Job also ends on close
        m_job = 0;
        m_process->terminate();
        return;
    }
    // Nothing running yet: the draft goes now, nothing touched.
    discardDraft();
    note(tr("Magic stopped."));
}

void MagicAgent::readStream()
{
    if (!m_process)
        return;
    m_pending.append(m_process->readAllStandardOutput());
    while (true) {
        const qsizetype newline = m_pending.indexOf(QByteArrayLiteral("\n"));
        if (newline < 0)
            break;
        const QByteArray line = m_pending.left(newline);
        m_pending.remove(0, newline + 1);
        if (line.trimmed().isEmpty())
            continue;
        const QJsonDocument document = QJsonDocument::fromJson(line);
        if (!document.isObject())
            continue;
        const QJsonObject json = document.object();
        if (m_agentId == QLatin1String("claude"))
            readClaude(json);
        else if (m_agentId == QLatin1String("codex"))
            readCodex(json);
        else if (m_agentId == QLatin1String("agy"))
            readAntigravity(json);
    }
}

void MagicAgent::toolCalled(const QString &tool)
{
    note(QStringLiteral("%1 is %2").arg(m_agentName, moga::agentcli::doingWord(tool)));
}

void MagicAgent::readClaude(const QJsonObject &json)
{
    const QString type = json.value("type").toString();
    if (type == QLatin1String("result")) {
        const QString result = json.value("result").toString();
        if (!result.isEmpty())
            m_lastMessage = result;
        const bool isError = json.value("is_error").toBool();
        if (isError || json.value("subtype").toString() != QLatin1String("success")) {
            const QString subtype = json.value("subtype").toString();
            if (m_lastMessage.isEmpty())
                m_failure = QStringLiteral("%1 stopped (%2).")
                                .arg(m_agentName,
                                     subtype.isEmpty() ? QStringLiteral("error") : subtype);
            else
                m_failure = m_lastMessage;
        }
        return;
    }
    if (type != QLatin1String("assistant"))
        return;
    const QJsonArray content = json.value("message").toObject().value("content").toArray();
    for (int i = content.size() - 1; i >= 0; --i) {
        const QJsonObject block = content.at(i).toObject();
        if (block.value("type").toString() == QLatin1String("tool_use")) {
            toolCalled(block.value("name").toString().remove(QStringLiteral("mcp__mogavideoedit__")));
            break;
        }
    }
    for (int i = content.size() - 1; i >= 0; --i) {
        const QJsonObject block = content.at(i).toObject();
        if (block.value("type").toString() == QLatin1String("text")) {
            const QString text = block.value("text").toString();
            if (!text.isEmpty())
                m_lastMessage = text;
            break;
        }
    }
}

void MagicAgent::readCodex(const QJsonObject &json)
{
    const QString type = json.value("type").toString();
    if (type == QLatin1String("item.started")
        && json.value("item").toObject().value("type") == QLatin1String("mcp_tool_call")) {
        toolCalled(json.value("item").toObject().value("tool").toString());
        return;
    }
    if (type == QLatin1String("item.completed")
        && json.value("item").toObject().value("type") == QLatin1String("agent_message")) {
        const QString text = json.value("item").toObject().value("text").toString();
        if (!text.isEmpty())
            m_lastMessage = text;
        return;
    }
    if (type == QLatin1String("turn.failed")) {
        m_failure = json.value("error").toObject().value("message").toString();
        if (m_failure.isEmpty())
            m_failure = QStringLiteral("%1 stopped.").arg(m_agentName);
        return;
    }
    if (type == QLatin1String("error")) {
        const QString message = json.value("message").toString();
        if (!message.isEmpty())
            m_failure = message;
    }
}

void MagicAgent::readAntigravity(const QJsonObject &json)
{
    const QString event = json.value("event").toString();
    if (event == QLatin1String("step_update")) {
        const QJsonObject step = json.value("step_update").toObject();
        const QString stepType = step.value("step_type").toString();
        if (stepType == QLatin1String("mcp_tool_call") || stepType == QLatin1String("tool_call")) {
            QString tool = step.value("tool_name").toString();
            if (tool.isEmpty())
                tool = step.value("name").toString();
            if (!tool.isEmpty())
                toolCalled(tool);
        } else if (stepType == QLatin1String("agent_response")) {
            m_lastMessage += step.value("text_delta").toString();
        }
        return;
    }
    if (event == QLatin1String("result")) {
        const QJsonObject result = json.value("result").toObject();
        const QString message = result.value("response").toString().trimmed();
        if (!message.isEmpty())
            m_lastMessage = message;
        const QString status = result.value("status").toString().toUpper();
        if (!status.isEmpty() && status != QLatin1String("SUCCESS")) {
            if (m_lastMessage.isEmpty())
                m_failure = QStringLiteral("%1 stopped (%2).").arg(m_agentName, status);
            else
                m_failure = m_lastMessage;
        }
        return;
    }
    if (event == QLatin1String("error")) {
        QString message = json.value("message").toString();
        if (message.isEmpty())
            message = json.value("error").toObject().value("message").toString();
        if (!message.isEmpty())
            m_failure = message;
    }
}

void MagicAgent::readError()
{
    if (!m_process)
        return;
    constexpr qsizetype cap = 20'000;
    if (m_errorText.size() >= cap)
        return;
    m_errorText.append(m_process->readAllStandardError().left(cap - m_errorText.size()));
}

// The program's sign-in has run out or been turned down (401, OAuth, "Please run /login"…), issue #25
// of the Mac app said so with the same strings.
bool MagicAgent::signInExpired(const QString &text)
{
    const QString lower = text.toLower();
    return lower.contains(QLatin1String("401")) || lower.contains(QLatin1String("oauth"))
        || lower.contains(QLatin1String("authenticat")) || lower.contains(QLatin1String("/login"))
        || lower.contains(QLatin1String("not logged in")) || lower.contains(QLatin1String("unauthorized"))
        || lower.contains(QLatin1String("token has expired"))
        || lower.contains(QLatin1String("refresh token"));
}

void MagicAgent::cleanup()
{
    m_timeoutTimer.stop();
    if (m_process && m_process->state() != QProcess::NotRunning && !m_stopped)
        m_process->kill(); // a finished run leaves nothing behind (the Job already covers it)
    m_process.reset();
    m_job = 0;
    discardDraft(); // the token dies here: the draft endpoint answers nothing from now on
    if (m_agentId == QLatin1String("agy") && !m_agyPath.isEmpty()) {
        const QString path = m_agyPath;
        const QString url = m_agySavedUrl;
        m_agyPath.clear();
        m_agySavedUrl.clear();
        if (!url.isEmpty()) {
            QThreadPool::globalInstance()->start([path, url] {
                moga::agentcli::runSync(path, {QStringLiteral("mcp"), QStringLiteral("add"),
                                         QStringLiteral("--type"), QStringLiteral("http"),
                                         QStringLiteral("mogavideoedit"), url});
            });
        }
    }
}

void MagicAgent::finish(int code)
{
    if (!m_process && !m_draft)
        return;
    if (m_stopped) {
        // The timeout wrote its reason into m_failure; a plain stop says so instead.
        cleanup();
        note(m_failure.isEmpty() ? tr("Magic stopped.") : m_failure);
        emit stateChanged();
        return;
    }
    const QString errText = QString::fromUtf8(m_errorText).trimmed();
    const QString trouble = m_failure.isEmpty() ? errText : m_failure;
    if (code != 0 || !trouble.isEmpty()) {
        if (signInExpired(trouble)) {
            note(tr("%1 signed out of its account. Run \"%2\", sign in, and ask Magic again.")
                     .arg(m_agentName,
                          m_agentId == QLatin1String("claude") ? QStringLiteral("claude auth login")
                                                               : QStringLiteral("codex login")));
        } else if (!trouble.isEmpty()) {
            note(tr("%1 couldn't make the edit: %2")
                     .arg(m_agentName, trouble.left(600)));
        } else {
            note(tr("%1 couldn't make the edit (code %2).").arg(m_agentName).arg(code));
        }
        cleanup();
        emit stateChanged();
        return;
    }
    // The apply first (it needs its draft alive), the throw-away after it.
    const QString undoName = QStringLiteral("Magic — %1").arg(m_agentName);
    const bool applied = applyDraft(undoName);
    const bool guarded = m_draft && !m_controller.exporting() && !m_controller.session().inGesture()
        && m_revision == m_controller.session().revision()
        && m_generation == m_controller.documentContext().toULongLong()
        && m_composition == m_controller.session().activeCompositionId();
    cleanup();
    if (!applied) {
        note(guarded ? tr("%1 didn't change anything.").arg(m_agentName)
                     : tr("The project changed while %1 was thinking; the edit was not applied.")
                           .arg(m_agentName));
        emit stateChanged();
        return;
    }
    const QString said = m_lastMessage.trimmed();
    if (said.isEmpty())
        note(tr("%1 didn't change anything.").arg(m_agentName));
    else
        note(said);
    emit stateChanged();
}
