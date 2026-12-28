#pragma once

#include "captiontrack.h"
#include "editsession.h"
#include "exporter.h"
#include "layer3d.h"
#include "maskboxtool.h"
#include "pentool.h"
#include "player.h"
#include "projectio.h"
#include "speech.h"
#include "viewerxform.h"

#include <QColor>
#include <QFileSystemWatcher>
#include <QHash>
#include <QThread>
#include <QThreadPool>
#include <QImage>
#include <QLockFile>
#include <QObject>
#include <QSet>
#include <QTimer>
#include <QtMath>
#include <QUrl>
#include <QVariantList>
#include <QVariantMap>

#include <atomic>
#include <functional>
#include <memory>
#include <optional>

class MagicAgent;

// Bridge between the editing session, the player and the QML panels.
class ProjectController : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList linkedFolders READ linkedFolders NOTIFY documentChanged)
    Q_PROPERTY(bool magicRunning READ magicRunning NOTIFY magicChanged)
    Q_PROPERTY(QVariantList cachedPreviewRanges READ cachedPreviewRanges NOTIFY cachedPreviewRangesChanged)
    Q_PROPERTY(QVariantList diskPreviewRanges READ diskPreviewRanges NOTIFY cachedPreviewRangesChanged)
    Q_PROPERTY(QString magicStatus READ magicStatus NOTIFY magicChanged)
    Q_PROPERTY(QUrl projectUrl READ projectUrl NOTIFY documentChanged)
    Q_PROPERTY(QStringList tabs READ tabs NOTIFY documentChanged)
    Q_PROPERTY(int activeTab READ activeTab NOTIFY documentChanged)
    Q_PROPERTY(QString fileName READ fileName NOTIFY documentChanged)
    Q_PROPERTY(bool hasPath READ hasPath NOTIFY documentChanged)
    Q_PROPERTY(QUrl folderUrl READ folderUrl NOTIFY documentChanged)
    Q_PROPERTY(bool dirty READ dirty NOTIFY documentChanged)
    Q_PROPERTY(bool canUndo READ canUndo NOTIFY documentChanged)
    Q_PROPERTY(bool canRedo READ canRedo NOTIFY documentChanged)
    Q_PROPERTY(QString undoName READ undoName NOTIFY documentChanged)
    Q_PROPERTY(QString redoName READ redoName NOTIFY documentChanged)
    Q_PROPERTY(QVariantList media READ media NOTIFY mediaChanged)
    Q_PROPERTY(QVariantList compositions READ compositions NOTIFY compositionsChanged)
    Q_PROPERTY(QString currentComposition READ currentComposition NOTIFY compositionChanged)
    Q_PROPERTY(QVariantMap composition READ composition NOTIFY compositionChanged)
    Q_PROPERTY(QVariantList rows READ rows NOTIFY compositionChanged)
    Q_PROPERTY(QVariantList markers READ markers NOTIFY compositionChanged)
    Q_PROPERTY(QStringList warnings READ warnings NOTIFY compositionChanged)
    Q_PROPERTY(QStringList selection READ selection NOTIFY selectionChanged)
    Q_PROPERTY(QVariantMap selected READ selected NOTIFY selectedChanged)
    Q_PROPERTY(bool tracking READ tracking NOTIFY trackingChanged)
    Q_PROPERTY(int trackingProgress READ trackingProgress NOTIFY trackingChanged)
    Q_PROPERTY(double playhead READ playhead WRITE setPlayhead NOTIFY playheadChanged)
    Q_PROPERTY(QString playheadTimecode READ currentTimecode NOTIFY playheadChanged)
    Q_PROPERTY(bool playing READ playing NOTIFY playingChanged)
    Q_PROPERTY(double rate READ rate NOTIFY playingChanged)
    Q_PROPERTY(QImage frame READ frame NOTIFY frameChanged)
    // Meters: [left, right] in dBFS by audio track id ("" = output) while playing; empty when stopped.
    Q_PROPERTY(QVariantMap levels READ levels NOTIFY levelsChanged)
    Q_PROPERTY(int previewDivisor READ previewDivisor WRITE setPreviewDivisor NOTIFY previewDivisorChanged)
    // The viewer's 3D inspection camera (preview only): active | orbit | front | top | left | right.
    Q_PROPERTY(QString view3D READ view3D NOTIFY view3DChanged)
    Q_PROPERTY(bool snapping READ snapping WRITE setSnapping NOTIFY snappingChanged)
    Q_PROPERTY(bool exporting READ exporting NOTIFY exportChanged)
    Q_PROPERTY(double exportProgress READ exportProgress NOTIFY exportChanged)
    Q_PROPERTY(QString status READ status NOTIFY statusChanged)
    Q_PROPERTY(bool statusIsError READ statusIsError NOTIFY statusChanged)
    Q_PROPERTY(QStringList fontFamilies READ fontFamilies CONSTANT)
    Q_PROPERTY(QVariantList tabDirty READ tabDirty NOTIFY documentChanged)
    Q_PROPERTY(QVariantMap shortfall READ shortfall NOTIFY shortfallChanged)
    Q_PROPERTY(bool proxiesBusy READ proxiesBusy NOTIFY proxiesChanged)
    Q_PROPERTY(double proxyProgress READ proxyProgress NOTIFY proxiesChanged)
    Q_PROPERTY(QStringList proxied READ proxied NOTIFY proxiesChanged)
    Q_PROPERTY(int prefsRevision READ prefsRevision NOTIFY prefsChanged)
    // Settings > Show time as: "timecode" (00:00:05:15) or "simple" (0:05.50). Bindings that call timecode() read this too,
    // so they are evaluated again when it changes.
    Q_PROPERTY(QString timeStyle READ timeStyle NOTIFY prefsChanged)
    // Clips that Copy / Cut left for Paste (shared by every open project, as on the Mac).
    Q_PROPERTY(int clipboardCount READ clipboardCount NOTIFY clipboardChanged)

    // Captions (the Mac's caption track) and the speech to text that feeds them.
    Q_PROPERTY(QVariantMap captionTrack READ captionTrack NOTIFY captionsChanged) // empty without a track
    Q_PROPERTY(QVariantList captionList READ captionList NOTIFY captionsChanged)
    Q_PROPERTY(QString speechProblem READ speechProblem NOTIFY speechChanged) // why nothing can be transcribed
    Q_PROPERTY(bool transcribing READ transcribing NOTIFY speechChanged)
    Q_PROPERTY(double transcribeProgress READ transcribeProgress NOTIFY speechChanged)
    Q_PROPERTY(QString transcribeName READ transcribeName NOTIFY speechChanged)

public:
    using SpeechDone = std::function<void(const QString &error)>; // empty: the transcript is there

    QVariantMap captionTrack() const { return m_captionTrack; }
    QVariantList captionList() const { return m_captionList; }
    QString speechProblem() const;
    QString speechLanguage() const; // "auto", "es" or "en"
    QString speechModel() const;
    bool transcribing() const { return !m_speechJobs.isEmpty(); }
    double transcribeProgress() const { return m_speechProgress; }
    QString transcribeName() const { return m_speechJobs.isEmpty() ? QString() : m_speechJobs.first().name; }
    std::optional<moga::Transcript> transcriptOf(const QString &assetId) const;
    // Queues a file; `done` is called (perhaps at once) when its transcript is ready or cannot be made.
    void transcribe(const QString &assetId, const SpeechDone &done = {});
    Q_INVOKABLE void cancelTranscription();
    Q_INVOKABLE bool addCaptions();    // the picked clips' speech, or everyone talking
    bool captionClips(const QSet<QString> &ids);
    Q_INVOKABLE void removeCaptions(); // from the picked clips
    Q_INVOKABLE void removeCaptionTrack();
    Q_INVOKABLE QString localPath(const QUrl &url) const { return url.toLocalFile(); }
    Q_INVOKABLE bool setCaptionText(const QString &blockId, const QString &text); // "" leaves the words out
    // size, position, highlight, outline, textColor, highlightColor, outlineColor or hidden. A drag is
    // beginEdit, any number of these, endEdit.
    Q_INVOKABLE void setCaptionStyle(const QString &key, const QVariant &value);
    QList<moga::captions::Block> captionBlocks() const;

    explicit ProjectController(QObject *parent = nullptr);
    ~ProjectController() override;

    QString fileName() const;
    QUrl projectUrl() const { return QUrl::fromLocalFile(m_session.filePath()); }
    QStringList tabs() const;
    int activeTab() const { return m_active; }
    QVariantList tabDirty() const; // one flag per tab: unsaved work, drawn as a dot
    Q_INVOKABLE void activateTab(int index);
    Q_INVOKABLE void activateNextTab(int direction); // wraps around
    Q_INVOKABLE void closeOtherTabs(); // keeps the active one; asks nothing, so the caller guards
    Q_INVOKABLE bool activateDirtyTab();
    Q_INVOKABLE void closeTab();
    bool hasPath() const { return !m_session.filePath().isEmpty(); }
    QUrl folderUrl() const;
    bool dirty() const { return m_session.isDirty() || m_recovered; }
    bool canUndo() const { return m_session.canUndo(); }
    bool canRedo() const { return m_session.canRedo(); }
    QString undoName() const { return m_session.undoName(); }
    QString redoName() const { return m_session.redoName(); }
    QVariantList media() const { return m_media; }
    QVariantList compositions() const { return m_compositions; }
    QString currentComposition() const { return m_session.activeCompositionId(); }
    QVariantMap composition() const;
    QVariantList rows() const;
    QVariantList markers() const;
    QStringList warnings() const { return m_warnings; }
    QStringList selection() const { return m_selection; }
    QVariantMap selected() const; // the primary selected clip, empty when nothing is
    double playhead() const { return m_playhead; }
    QString currentTimecode() const { return timecode(m_playhead); }
    bool playing() const { return m_player.isPlaying(); }
    double rate() const { return m_player.isPlaying() ? m_player.rate() : 0; }
    QImage frame() const { return m_frame; }
    int previewDivisor() const { return m_divisor; }
    bool snapping() const { return m_snapping; }
    bool exporting() const { return m_exportThread != nullptr; }
    double exportProgress() const { return m_exportProgress; }
    QString status() const { return m_status; }
    bool statusIsError() const { return m_statusIsError; }

    void setPlayhead(double seconds);
    QStringList fontFamilies() const;
    void setPreviewDivisor(int divisor);
    void setSnapping(bool on);

    // The viewer's 3D inspection camera (Mac Viewport3DView + Viewport3DState): it draws the preview
    // through an outside camera; the export never uses it. orbit/pan/dolly only act on the inspection
    // views, and follow the Mac's steps (0.45 deg per pixel, pan scaled by distance/900, dolly 0.8 %).
    QString view3D() const;
    Q_INVOKABLE void setView3D(const QString &view);
    Q_INVOKABLE void orbit3D(double dx, double dy);
    Q_INVOKABLE void pan3D(double dx, double dy);
    Q_INVOKABLE void dolly3D(double delta);
    Q_INVOKABLE void resetOrbit3D();

    bool openFile(const QString &path);
    bool saveFile(const QString &path);
    // Loads a document already in memory, like openFile without disk. The one thing that puts another
    // copy of the project in an (isolated) editor: the draft of an external Magic agent.
    void replaceSession(const moga::Document &document, const QString &filePath = {});
    // Magic: the local cut runs itself (startMagic); with it, or instead, an external agent (Magic in
    // the tab of Claude, ChatGPT or Antigravity, part B) runs the request over a hidden draft.
    bool magicRunning() const;
    QString magicStatus() const;
    MagicAgent *magic() const;
    Q_INVOKABLE void startMagic();
    Q_INVOKABLE void stopMagic(); // stops the local cut and, when one runs, the agent
    Q_INVOKABLE bool magicAgentStart(const QString &agentId, const QString &request,
                                     const QString &model = {}, const QString &effort = {});
    Q_INVOKABLE void magicAgentStop();
    // What the `magic` tool reports: the local state, or the agent's (its state, model, effort and
    // seconds), as the Mac says it.
    Q_INVOKABLE QVariantMap magicState() const;
    using MagicReply = std::function<void(const QVariantMap &, const QString &)>;
    void autoEdit(MagicReply reply);

    moga::EditSession &session() { return m_session; } // mutable: MagicAgent's draft apply (one undo)
    const moga::EditSession &session() const { return m_session; }
    QVariantMap previewCache() const {
        return {{"frames", m_player.cachedFrames()}, {"bytes", m_player.cachedBytes()},
                {"hits", m_player.previewCacheHits()}, {"ranges", cachedPreviewRanges()},
                {"total_frames", qCeil(m_view.duration() * m_view.fps)},
                {"disk_frames", m_player.diskCachedFrames()}, {"disk_ranges", diskPreviewRanges()},
                {"disk_hits", m_player.diskCacheHits()}};
    }
    QVariantList cachedPreviewRanges() const { return m_player.cachedRanges(); }
    QVariantList diskPreviewRanges() const { return m_player.diskCachedRanges(); }
    Player &player() { return m_player; }
    double frameTime() const { return m_frameTime; }

    // Autosave and recovery. Off unless enabled (the screenshot and self-test modes leave it off).
    void enableRecovery(const QString &folder);
    void writeRecovery(); // also runs on a timer
    quint64 recoveryStamp() const; // changes when any tab's unsaved work does

    // Preferences (Settings window). Kept in memory only until enablePrefs() loads and persists them.
    void enablePrefs();
    int prefsRevision() const { return m_prefsRevision; }
    // Keyboard shortcuts (app/shortcuts.h), kept as preferences. A list of {id, group, title, keys, changed}.
    Q_INVOKABLE QVariantList shortcutList() const;
    Q_INVOKABLE QStringList shortcutKeys(const QString &id) const;
    Q_INVOKABLE QString shortcutDefault(const QString &id) const; // the key the menus are written with
    // Gives the key to the action, taking it from whoever had it; "" clears. Returns the id it was taken
    // from, or ""; `ok` is false for an unknown action or a key that cannot be bound.
    Q_INVOKABLE QVariantMap setShortcut(const QString &id, const QString &key);
    Q_INVOKABLE QVariantMap setShortcutKey(const QString &id, int key, int modifiers); // from a key press
    Q_INVOKABLE void resetShortcut(const QString &id);
    Q_INVOKABLE void resetShortcuts();
    // What the window's handler should treat a press as: {key, modifiers}, key 0 for a freed default.
    Q_INVOKABLE QVariantMap translateKey(int key, int modifiers) const;
    Q_INVOKABLE QVariant pref(const QString &key, const QVariant &fallback = {}) const;
    Q_INVOKABLE void setPref(const QString &key, const QVariant &value);

    // Preview proxies: 640-pixel copies made on request, found again by fingerprint, used by the
    // preview only (exports read the originals).
    QVariantMap shortfall() const { return m_shortfall; } // slow, required, available (MB/s), volume
    bool proxiesBusy() const { return m_proxyThread != nullptr; }
    double proxyProgress() const { return m_proxyProgress; }
    QStringList proxied() const { return m_proxies.keys(); } // asset ids that have a proxy
    Q_INVOKABLE void makeProxies(const QStringList &assetIds); // empty: every video that lacks one
    Q_INVOKABLE void cancelProxies();
    Q_INVOKABLE void forgetDiskSpeeds() { m_diskSpeed.clear(); m_shortfallStamp = 0; }
    Q_INVOKABLE bool hasProxy(const QString &assetId) const { return m_proxies.contains(assetId); }
    Q_INVOKABLE void reloadAsset(const QString &assetId); // read the file again (size, length, offline)
    Q_INVOKABLE void reloadAssets(const QStringList &assetIds);

    // --- Document ---
    Q_INVOKABLE void newProject(int width, int height, double fps);
    Q_INVOKABLE void open(const QUrl &url);
    Q_INVOKABLE bool save(); // false when it needs a destination or failed
    Q_INVOKABLE bool saveAs(const QUrl &url);
    Q_INVOKABLE void discardChanges(); // the person chose to lose them
    Q_INVOKABLE bool hasRecovery() const;
    Q_INVOKABLE void recover();
    Q_INVOKABLE void discardRecovery();
    Q_INVOKABLE QString timecode(double seconds) const; // in the style chosen in Settings > Show time as
    Q_INVOKABLE QString rulerLabel(double seconds, double step) const; // `step`: seconds between ruler ticks
    Q_INVOKABLE double parseTime(const QString &text) const; // seconds; -1 when the text is not a time
    QString timeStyle() const;
    int clipboardCount() const;

    // --- Media and clips ---
    QVariantList linkedFolders() const;
    QString mediaFolderFor(const moga::MediaAsset &asset) const;
    QString mediaSubfolderFor(const moga::MediaAsset &asset) const; // folder inside its linked root, "" at the root
    // The subfolders of one linked folder as a flat, ordered tree: {rel, name, depth, count} (Mac MediaTree).
    Q_INVOKABLE QVariantList mediaSubfolders(const QString &rootPath) const;
    Q_INVOKABLE bool linkFolder(const QUrl &folder);
    Q_INVOKABLE bool reloadFolder(const QString &path);
    Q_INVOKABLE bool relinkFolder(const QString &path, const QUrl &destination);
    Q_INVOKABLE bool removeFolder(const QString &path);
    Q_INVOKABLE void importUrls(const QList<QUrl> &urls);
    bool setAssetNote(const QString &assetId, const QJsonObject &note); // note_media; saved in the project
    // Clip > Cut Silences: takes the quiet stretches out of the main video track's shots (the selected ones,
    // else all), with their linked sound, as one undo step. Returns how many were cut.
    Q_INVOKABLE int cutSilences();
    Q_INVOKABLE void removeAsset(const QString &assetId);
    Q_INVOKABLE void removeAssets(const QStringList &assetIds); // one undo step
    Q_INVOKABLE int clipsUsing(const QStringList &assetIds) const; // in every composition
    Q_INVOKABLE bool relinkAsset(const QString &assetId, const QUrl &url); // "Locate…"
    Q_INVOKABLE void revealAsset(const QString &assetId);
    Q_INVOKABLE void matchSequenceTo(const QString &assetId);
    // The Source Monitor's range (seconds into the footage; a negative one is unset) at the playhead.
    Q_INVOKABLE bool insertAssetRange(const QString &assetId, double from, double to);
    Q_INVOKABLE bool addAssetToTimeline(const QString &assetId, double time, const QString &trackId = {});
    Q_INVOKABLE void addTitle();
    Q_INVOKABLE void addShape(const QString &preset);
    Q_INVOKABLE void setShape(const QString &field, const QVariant &value);
    Q_INVOKABLE void addParticles(const QString &preset);
    Q_INVOKABLE void setParticles(const QString &field, const QVariant &value);
    Q_INVOKABLE void addSolid();

    // Inspector > Track, on the primary clip. The measurement runs on a worker thread; its result, the
    // keys of stabilize / attach and the removal are one undo step each. targetClipId empty = stabilize.
    bool tracking() const { return m_trackThread != nullptr; }
    int trackingProgress() const { return m_trackProgress; }
    Q_INVOKABLE void cancelTracking();
    Q_INVOKABLE void runTracking(bool planar);
    Q_INVOKABLE void applyTracking(const QString &targetClipId);
    Q_INVOKABLE void removeTracking();

    Q_INVOKABLE void select(const QString &clipId, bool additive);
    Q_INVOKABLE void clearSelection();
    Q_INVOKABLE void selectAll();

    // Mouse drags on the timeline. mode: "move", "trimStart", "trimEnd". delta is the total movement
    // since beginDrag; rowDelta counts timeline rows, positive downwards.
    Q_INVOKABLE void beginDrag(const QString &mode, const QString &clipId);
    Q_INVOKABLE void drag(double delta, int rowDelta, double snapThreshold);
    Q_INVOKABLE void endDrag();
    // The value of a "gain" (dB) or "transition" (seconds) drag, begun with beginDrag.
    Q_INVOKABLE void dragValue(double value);
    // The marquee: these clips and their linked partners, leaving locked tracks out.
    Q_INVOKABLE void selectClips(const QStringList &clipIds);

    Q_INVOKABLE void splitAtPlayhead();
    Q_INVOKABLE void splitClipAt(const QString &clipId, double time); // the cut tool
    Q_INVOKABLE void deleteSelection(bool ripple);
    Q_INVOKABLE void duplicateSelection();
    // Edit > Copy / Cut / Paste (Ctrl+C / X / V): the selected clips (and their linked partners) on unlocked
    // tracks. Paste puts them at the playhead on their own tracks, keeping their offsets, over whatever is
    // there, as one undo step, selects them and moves the playhead to their end.
    Q_INVOKABLE void copySelection();
    Q_INVOKABLE void cutSelection();
    Q_INVOKABLE void pasteClips();
    Q_INVOKABLE void precomposeSelection();

    // Clip menu (Mac Clip menu), acting on the selection. Each is one undo step and reports in the status line.
    Q_INVOKABLE void detachAudio();
    Q_INVOKABLE void freezeFrame();
    Q_INVOKABLE void reverseSelection();
    Q_INVOKABLE void copyProperties(bool gradeOnly);
    Q_INVOKABLE void pasteProperties(bool gradeOnly);
    Q_INVOKABLE bool canPaste(bool gradeOnly) const { return !(gradeOnly ? m_copiedGrade : m_copiedProps).isEmpty(); }
    // alignment: left, center_h, right, top, center_v, bottom, center_frame
    Q_INVOKABLE void alignSelection(const QString &alignment, bool safeMargin);
    Q_INVOKABLE void distributeSelection(bool horizontal);
    Q_INVOKABLE void closeAllGaps();
    // Lane menu: the gap under `time` on one track, and every gap of one track.
    Q_INVOKABLE bool hasGapAt(const QString &trackId, double time) const;
    Q_INVOKABLE void deleteGap(const QString &trackId, double time);
    Q_INVOKABLE void closeTrackGaps(const QString &trackId);
    QJsonObject applyColorMatch(const QStringList &ids, const std::optional<QString> &referenceClipId,
                                const std::optional<QString> &referenceAssetId, const std::optional<QString> &referencePath,
                                std::optional<double> referenceTime, double strength, bool sliders, QString &error);
    Q_INVOKABLE void matchColor(const QStringList &ids, const QString &clipId, const QUrl &picture);
    Q_INVOKABLE QString documentContext() const { return QString::number(m_documentGeneration); }
    Q_INVOKABLE void notify(const QString &message) { setStatus(message, false); } // a line in the status bar
    Q_INVOKABLE void evenOutLevels();
    Q_INVOKABLE void createComposition(); // Clip > New Composition: empty, sequence-sized, opened
    Q_INVOKABLE void addCamera3D(double lensMm);
    Q_INVOKABLE void addLight3D(const QString &kind);
    Q_INVOKABLE void addNull3D();
    Q_INVOKABLE void toggle3DSelection();
    Q_INVOKABLE void revealSelectedInMedia();
    Q_INVOKABLE void matchSequenceToSelection();
    // Left dock panels (Effects, Text & Shapes, Color): what a double-click does to the selected clips.
    // Each returns the sentence the panel's footer shows.
    Q_INVOKABLE QString applyEffect(const QString &kind);
    Q_INVOKABLE QString applyLook(const QString &name);
    Q_INVOKABLE QString applyTransition(const QString &kind);
    Q_INVOKABLE QString applyTextAnimation(const QString &preset);
    // The panel's Adjust group (Color, Hue/Saturation, Levels, Mask, Green Screen, Vector Masks,
    // Drop Shadow): switches that section on for the selected clips, one undo step.
    Q_INVOKABLE QString applyAdjust(const QString &name);
    // Track level (dB); a drag is beginEdit, any number of these, endEdit.
    Q_INVOKABLE void setTrackGain(const QString &trackId, double db);
    QVariantMap levels() const { return m_levels; }
    int scrubCount() const { return m_player.scrubCount(); } // tests
    double scrubPeak() const { return m_player.scrubPeak(); }
    // Dragging an item from the panel: whether the clip takes it (type: fx, transition, look, adjust,
    // text), and the drop itself, which picks the clip and applies it like a double-click.
    Q_INVOKABLE bool effectAccepts(const QString &type, const QString &clipId) const;
    Q_INVOKABLE QString dropEffect(const QString &type, const QString &id, const QString &clipId);

    // Inspector. A drag is beginEdit, any number of setClipValue, endEdit: one undo step.
    Q_INVOKABLE void beginEdit(const QString &name);
    Q_INVOKABLE void beginEditOnce(); // text typing: opens a step only if none is open
    Q_PROPERTY(QVariantList effectCatalog READ effectCatalog CONSTANT)
    QVariantList effectCatalog() const;
    Q_INVOKABLE void changeEffect(const QString &id,const QString &action);
    Q_PROPERTY(QStringList colorLooks READ colorLooks CONSTANT)
    QStringList colorLooks() const;
    Q_INVOKABLE void setLook(const QString &name);
    Q_INVOKABLE void loadCube(const QUrl &url);
    Q_INVOKABLE void setClipValue(const QString &key, const QVariant &value);
    Q_INVOKABLE void setSolidColor(const QColor &color);
    Q_INVOKABLE void endEdit();
    // For code that edits behind the Inspector's back (MCP): closes an open Inspector gesture as its own undo
    // step and returns its name (nullopt when none is open or a timeline drag owns it); resumeGesture reopens it.
    std::optional<QString> parkGesture();
    void resumeGesture(const QString &name);
    Q_INVOKABLE void setTransitionKind(const QString &kind); // "" removes it
    // The cuts at both ends of the picked clip, {in|out: {clip, kind}}: a transition belongs to the clip it leads into.
    Q_INVOKABLE QVariantMap transitionEnds() const;
    Q_INVOKABLE void setTransitionInto(const QString &clipId, const QString &kind);
    Q_INVOKABLE void setTransitionDuration(double seconds);

    // Title style of the selected title; see EditSession::setTitleStyle. Colours may be a QColor.
    Q_INVOKABLE void setTextStyle(const QString &key, const QVariant &value);

    // Speed ramp of the selected clip (SpeedRamp.swift). Each position is a fraction of the clip's
    // footage; a segment whose marks touch leaves that end at the clip's own speed. toggleRamp
    // offers the Mac's default curve and removeRamp takes the ramp out. One undo step each.
    Q_INVOKABLE void setRamp(double inStart, double inEnd, double outStart, double outEnd,
                             double startSpeed, double midSpeed, double endSpeed);
    Q_INVOKABLE void toggleRamp();
    Q_INVOKABLE void removeRamp();

    // The animated Zoom and X/Y moves (Mac ZoomMove.swift) of the selected clips; which: zoom, xMove or yMove.
    // toggleMove puts it on or takes it off; setMove gives the first clip's move (measured on its length) and,
    // when `target` is a number, the Scale / X / Y it goes to. showMoveTarget puts the playhead where the move
    // is all the way in, so what's being set is what's seen.
    Q_INVOKABLE void toggleMove(const QString &which);
    Q_INVOKABLE void setMove(const QString &which, const QVariantMap &move, const QVariant &target = {});
    Q_INVOKABLE void showMoveTarget(const QString &which);

    // A section's ⋯ menu (Mac SectionMenu), over the selected clips; section is one of
    // EditSession::sections() or "playback" (speed and volume).
    Q_PROPERTY(QStringList copiedSections READ copiedSections NOTIFY selectedChanged) // what can be pasted
    QStringList copiedSections() const { return m_sectionCopies.keys(); }
    Q_INVOKABLE void copySection(const QString &section);
    Q_INVOKABLE void pasteSection(const QString &section);
    Q_INVOKABLE void resetSection(const QString &section);

    // The Mac's one-click Stylize looks (Stylize.presets); stylizePreset is the one the clip matches, or "".
    Q_PROPERTY(QStringList stylizePresets READ stylizePresets CONSTANT)
    QStringList stylizePresets() const;
    Q_INVOKABLE void setStylizePreset(const QString &name);

    // Track matte of the selected clip: the other clip (id) cuts it; empty id takes it out.
    Q_INVOKABLE void setMatte(const QString &matteClipId, const QString &mode);
    Q_INVOKABLE void setMatteMode(const QString &mode);
    // Parenting, motion blur and vector masks (media/renderer; EditSession::setParent & co).
    Q_INVOKABLE void setParent(const QString &clipId, const QString &parentId);
    Q_INVOKABLE void setClipMotionBlur(const QString &clipId, bool on);
    Q_INVOKABLE void setSequenceMotionBlur(const QString &field, const QVariant &value);
    Q_INVOKABLE void setLayer3D(const QString &clipId, bool on);
    // Imports a Lottie animation (.json) as layers on new tracks at the playhead; what the model cannot
    // hold is listed in the status line. Returns the ids of the clips made.
    Q_INVOKABLE QStringList importLottie(const QString &path);
    Q_INVOKABLE QStringList lottieNotes() const { return m_lottieNotes; } // what the last import left out
    // File > Export Lottie: the open composition as a Lottie .json (url or path). Returns true when written;
    // lottieExportNotes() then lists what Lottie could not express.
    Q_INVOKABLE bool exportLottie(const QString &path);
    Q_INVOKABLE QStringList lottieExportNotes() const { return m_lottieExportNotes; }
    // File > Package Project: the project and the media it uses, into `folder` (url or path).
    Q_INVOKABLE bool packageProject(const QString &folder);
    Q_INVOKABLE QStringList packageNotes() const { return m_packageNotes; } // files that could not be found
    Q_INVOKABLE void setBlendFor(const QString &clipId, const QString &mode);
    Q_INVOKABLE void addVectorMask(const QString &shape);
    Q_INVOKABLE void setVectorMask(int index, const QString &field, const QVariant &value);
    Q_INVOKABLE void removeVectorMask(int index);

    // --- Pen tool (G): real Bézier masks drawn in the viewer ---
    // Every point is a fraction of the frame as the viewer shows it (y from the top); `pictureHeight` is the
    // viewer's picture height in pixels, so grab radii stay the same size on screen. A press .. release is
    // one undo step. The path being edited is selected().vectorMasks[penMask].
    Q_PROPERTY(bool penOn READ penOn WRITE setPenOn NOTIFY penChanged)
    Q_PROPERTY(int penMask READ penMask NOTIFY penChanged)
    Q_PROPERTY(int penVertex READ penVertex NOTIFY penChanged)
    bool penOn() const { return m_penOn; }
    void setPenOn(bool on);
    int penMask() const { return m_pen.mask(); }
    int penVertex() const { return m_pen.selected(); }
    Q_INVOKABLE bool penPress(double x, double y, double pictureHeight);
    Q_INVOKABLE void penDrag(double x, double y, double pictureHeight, bool alt);
    Q_INVOKABLE void penRelease();
    Q_INVOKABLE void penSelect(int mask, int vertex);
    Q_INVOKABLE void penClosePath();
    Q_INVOKABLE void penToggleClosed(int mask);
    Q_INVOKABLE void penToggleSmooth(int mask, int vertex);
    Q_INVOKABLE void penDeleteVertex(int mask, int vertex);
    Q_INVOKABLE void penNewPath();
    Q_INVOKABLE void penToggleStroke();
    Q_INVOKABLE void penToggleFill();
    // "Finish Open": keeps the open line with a stroke and leaves the Pen.
    Q_INVOKABLE void penFinishOpen();
    // Where a point of the clip's own picture (0..1) lands in the frame: [a, b, c, d, dx, dy] with
    // x' = a x + c y + dx and y' = b x + d y + dy, all fractions of the frame (empty with no clip picked).
    Q_INVOKABLE QVariantList pictureToFrame() const;

    // --- Rectangle / ellipse mask handles (MaskBoxOverlay.qml; Windows addition, the Mac uses the Inspector) ---
    // maskTool: "" (off: the handles edit), "rectangle" or "ellipse" (a drag in the viewer draws one; the tool
    // turns itself off after one shape, leaving it picked). Turning it on turns the Pen off. Points and
    // `pictureHeight` are as for the Pen; a press .. release is one undo step.
    Q_PROPERTY(QString maskTool READ maskTool WRITE setMaskTool NOTIFY maskToolChanged)
    Q_PROPERTY(int maskPicked READ maskPicked NOTIFY maskToolChanged)
    QString maskTool() const;
    void setMaskTool(const QString &shape);
    int maskPicked() const;
    Q_INVOKABLE bool maskPress(double x, double y, double pictureHeight);
    Q_INVOKABLE void maskDrag(double x, double y, double pictureHeight, bool shift, bool alt);
    Q_INVOKABLE void maskRelease();
    // The grips to show now, in the frame's fractions as the viewer shows them (the clip's placement and the
    // masks' offsets included): [{mask, handle, x, y}], handle one of "topLeft", "top", ..., "move", "radius".
    Q_INVOKABLE QVariantList maskGrips();

    // --- Handles of the picked layer in the viewer (ViewerLayerControls.qml) ---
    // viewerGrab notes where the pointer took a handle (fractions of the frame); viewerScale and
    // viewerRotation give the Scale / Rotation (degrees, clockwise) that follow the pointer from there.
    Q_INVOKABLE void viewerGrab(double x, double y);
    // Puts the tracking target under a viewer point (fractions of the frame), measured from the playhead's frame.
    Q_INVOKABLE void dragTrackTarget(double x, double y);
    Q_INVOKABLE double viewerScale(double x, double y) const;
    Q_INVOKABLE double viewerRotation(double x, double y, bool snap) const;

    // Keyframes of the selected clip at the playhead. track: x, y, scale, rotation, opacity.
    // Property rows under video tracks (After Effects' U P S R T). View state, not part of the project.
    // Modes: all, keyframed, position, scale, rotation, opacity. Toggle acts on the selected clips' tracks
    // (keyframed with nothing selected: every video track).
    // File > Export FCPXML (Final Cut Pro, DaVinci Resolve): the open composition's timeline.
    Q_INVOKABLE bool exportFcpxml(const QUrl &url);
    // MCP: into `folder` under `name` (the project's when empty), never over a file. Returns the path, or empty.
    QString exportFcpxmlTo(const QString &folder, const QString &name);
    Q_INVOKABLE void toggleReveal(const QString &mode);
    Q_INVOKABLE void toggleTrackReveal(const QString &trackId); // the header's chevron: all, or folded
    // An empty mode folds. Returns the tracks left showing rows.
    QStringList setReveal(const QString &mode, const QStringList &trackIds);
    // One property of a track's clip under the playhead: {clip, value, onKey, keyed}; empty with no clip there.
    Q_INVOKABLE QVariantMap propAt(const QString &trackId, const QString &key) const;
    Q_INVOKABLE void setPropValue(const QString &clipId, const QString &key, double value);
    Q_INVOKABLE void togglePropKey(const QString &clipId, const QString &key);
    Q_INVOKABLE void movePropKey(const QString &clipId, const QString &key, double fromLocal, double toLocal);
    Q_INVOKABLE void toggleKey(const QString &track);    Q_INVOKABLE void stepKey(const QString &track, int direction); // previous (-1) or next (1) key
    // Previous/next key of one property, on the clip the timeline row holds (not the selected one).
    Q_INVOKABLE void stepPropKey(const QString &clipId, const QString &track, int direction);
    Q_INVOKABLE void setKeyEase(const QString &track, const QString &ease);
    // Retimes every key of a clip at `fromLocal` seconds after its start; one undo step.
    Q_INVOKABLE void moveClipKeys(const QString &clipId, double fromLocal, double toLocal);

    // --- Compositions, tracks, markers ---
    Q_INVOKABLE void openComposition(const QString &compId);
    Q_INVOKABLE void renameComposition(const QString &compId, const QString &name);
    Q_INVOKABLE void deleteComposition(const QString &compId);
    Q_INVOKABLE void addTrack(const QString &kind);
    Q_INVOKABLE void removeTrack(const QString &trackId);
    Q_INVOKABLE void setDucking(const QString &trackId, const QString &voiceId, double db);
    Q_INVOKABLE void toggleTrackFlag(const QString &trackId, const QString &flag);
    Q_INVOKABLE void setRangePoint(bool isIn);
    Q_INVOKABLE void clearRange();
    Q_INVOKABLE void clearRangePoint(bool isIn); // Alt+I / Alt+O
    // Q / W: cut the clips under the playhead there and ripple away the part before (Q) or after (W).
    Q_INVOKABLE void rippleTrim(bool toEnd);
    Q_INVOKABLE void addMarker();
    Q_INVOKABLE void removeMarker(const QString &markerId);
    // The marker panel: name, colour (white yellow green blue purple red), jumping, and dragging a flag
    // (beginMarkerDrag .. dragMarker .. endMarkerDrag is one undo step).
    Q_INVOKABLE void renameMarker(const QString &markerId, const QString &name);
    Q_INVOKABLE void setMarkerTint(const QString &markerId, const QString &tint);
    Q_INVOKABLE void jumpToMarker(const QString &markerId);
    Q_INVOKABLE void beginMarkerDrag();
    Q_INVOKABLE void dragMarker(const QString &markerId, double time);
    Q_INVOKABLE void endMarkerDrag();

    // --- Sequence (Inspector with nothing picked): frame size and rate, the sequence's own 3D camera and light.
    // Each is one undo step; the preview and the export follow. Dynamic range (HDR) is not offered: the
    // renderer works in SDR only.
    Q_INVOKABLE void setSequenceSize(int width, int height);
    Q_INVOKABLE void setSequenceFps(double fps);
    Q_INVOKABLE void setSequenceCamera(const QString &field, const QVariant &value);
    Q_INVOKABLE void setSequenceLight(const QString &field, const QVariant &value);
    Q_INVOKABLE void dragSequence(const QString &of, const QString &field, double value); // camera or light

    Q_INVOKABLE void undo();
    Q_INVOKABLE void redo();

    // --- Transport ---
    Q_INVOKABLE void togglePlay();
    Q_INVOKABLE void pause();
    Q_INVOKABLE void stop(); // pause and go back to where playback started
    Q_INVOKABLE void step(int frames);
    Q_INVOKABLE void shuttle(int direction); // J (-1), K (0), L (1)

    // --- Export --- resolution: 0 as the composition, -2 half, otherwise the short side in pixels
    Q_INVOKABLE bool exportTo(const QUrl &url, bool prores, int resolution, bool useRange = false,
                              bool alpha = false);
    // settings: folder (url), name, format (mp4 mov mkv wav m4a flac), alpha (mov), resolution, range,
    // quality ("high" or "web"), audio, overwrite.
    Q_INVOKABLE bool exportWith(const QVariantMap &settings);
    // Writes the titles as SubRip (.srt) to `url`; false (with a status message) when there are none.
    Q_INVOKABLE bool exportCaptions(const QUrl &url, bool useRange = false, bool overwrite = false);
    Q_INVOKABLE bool captionsFileExists(const QUrl &url) const;
    Q_INVOKABLE QString exportPath(const QVariantMap &settings) const; // "" when the name is unusable
    // What this computer can write: {"formats": [ids], "codecs": [{id, label, formats, alpha, opaque, lossless}]}.
    Q_INVOKABLE QVariantMap exportCatalog() const;
    Q_INVOKABLE bool fileExists(const QString &path) const;
    Q_INVOKABLE QUrl defaultExportFolder() const;
    // THIRD-PARTY-NOTICES.txt beside the program (installer and portable package); empty when it is missing.
    Q_INVOKABLE QUrl noticesUrl() const;
    Q_INVOKABLE void cancelExport();

signals:
    void magicChanged();
    void view3DChanged();
    void cachedPreviewRangesChanged();
    void trackingChanged();
    void documentChanged();
    void projectActivated();
    void mediaChanged();
    void compositionsChanged();
    void compositionChanged();
    void selectionChanged();
    void selectedChanged();
    void playheadChanged();
    void playingChanged();
    void levelsChanged();
    void frameChanged();
    void previewDivisorChanged();
    void snappingChanged();
    void exportChanged();
    void exportFinished(bool ok);
    void statusChanged();
    void shortfallChanged();
    void proxiesChanged();
    void prefsChanged();
    void clipboardChanged();
    void penChanged();
    void maskToolChanged();
    void captionsChanged();
    void speechChanged();

private:
    void setStatus(const QString &message, bool isError);
    void refresh(); // after anything that may have changed the project
    void documentReplaced(); // after new, open or recover
    void requestFrame();
    void applyInspect(); // hands the inspection camera to the Player and redraws the playhead
    void updateFolderWatch(); // refreshes the polled signatures of every linked folder
    void pollFolderWatch();   // compares the linked folders on disk with their last signature
    QSize previewSize() const;
    const moga::Clip *clip(const QString &id) const;
    void jumpTo(double seconds); // the playhead at an exact time, without frame rounding
    QString primary() const { return m_selection.isEmpty() ? QString() : m_selection.first(); }
    QStringList withLinked(const QString &id) const;
    void selectOnly(const QStringList &ids);
    double snapped(double delta, const QList<double> &edges, double threshold) const;
    void removeRecovery();
    const moga::MediaAsset *asset(const QString &id) const;
    bool startExport(const moga::ExportOptions &options);
    struct SpeechJob {
        QString assetId, path, name;
        double duration = 0;
        QString language, model;
        QList<SpeechDone> waiting;
    };
    void startSpeech();
    void finishSpeech(const moga::speech::Result &result);
    void shutdownSpeech();
    void hearCaptioned();
    void refreshCaptions();
    QList<SpeechJob> m_speechJobs; // the first one is running
    QThread *m_speechThread = nullptr;
    std::shared_ptr<std::atomic<bool>> m_cancelSpeech;
    double m_speechProgress = 0;
    QSet<QString> m_speechTried; // assets already queued for their captions
    QVariantMap m_captionTrack;
    QVariantList m_captionList;

    QThreadPool m_magicPool;
    std::shared_ptr<std::atomic_bool> m_magicCancel;
    bool m_magicRunning = false;
    QString m_magicStatus;
    std::unique_ptr<MagicAgent> m_agent; // the external agents of Magic (Claude, ChatGPT, Antigravity)
    quint64 m_documentGeneration = 0;

    struct Tab {
        moga::EditSession session;
        QStringList selection;
        double time = 0;
        bool recovered = false;
    };
    QList<Tab> m_tabs{Tab{}};
    int m_active = 0;
    bool m_started = false;
    void parkTab();
    void restoreTab(int index);
    void appendTab();
    moga::EditSession m_session;
    moga::PenTool m_pen{m_session};
    bool m_penOn = false;
    QString m_penPicked; // the clip the Pen was last pointed at
    QSizeF fitSize(const moga::Clip &clip) const; // the layer at scale 1, as fractions of the frame
    moga::viewer::Layer m_grabLayer; // the picked layer when a viewer handle was taken
    QPointF m_grabAt;                // and where the pointer took it, in frame pixels
    void syncPen();
    moga::MaskBoxTool m_maskBox{m_session};
    void syncMaskBox();
    // The point of the frame (fractions) as a point of the mask tool's clip's own picture, at the playhead; the
    // metrics are the grab radii for a viewer `pictureHeight` pixels high.
    QPointF frameToPicture(double x, double y, moga::viewer::Layer *layer = nullptr) const;
    moga::MaskBoxTool::Metrics maskMetrics(double pictureHeight, const moga::viewer::Layer &layer) const;
    moga::Composition m_view; // timeline of the composition shown
    QVariantMap m_levels;
    ProjectSnapshot m_snapshot;  // what the preview and the sound read: proxies where there are any
    ProjectSnapshot m_original;  // what an export reads: always the originals
    Player m_player;

    QVariantList m_media;
    QVariantList m_compositions;
    QStringList m_warnings;
    QStringList m_selection; // primary first
    QMap<QString, QJsonObject> m_sectionCopies; // an Inspector section's values, copied from a clip
    void applyPlayback(double speed, double gainDB);
    QHash<QString, QString> m_reveal; // video track id -> reveal mode
    QVariantList propRows(const moga::Track &track, const QString &mode) const;
    double m_playhead = 0;
    double m_playStart = 0;
    moga::l3d::InspectState m_inspect{};
    // Linked folders are followed on disk (Mac syncFolders): a change reloads the folder, debounced.
    // Polled signatures instead of QFileSystemWatcher: on Windows the watcher keeps directory handles
    // open and blocks renaming or moving a linked folder (Explorer rename fails with access denied).
    QTimer m_folderDebounce;
    QTimer m_folderPoll;
    QSet<QString> m_folderDirty;
    QHash<QString, QString> m_folderSig; // original folder path -> last on-disk signature
    QImage m_frame;
    double m_frameTime = -1;
    int m_divisor = 2;
    bool m_snapping = true;

    struct Drag {
        QString mode;
        QString clipId;
        moga::Composition origin;
        QStringList moving;
    };
    std::optional<Drag> m_drag;

    QThread *m_exportThread = nullptr;
    QThread *m_trackThread = nullptr;
    std::shared_ptr<std::atomic_bool> m_trackCancel;
    int m_trackProgress = 0;
    std::shared_ptr<std::atomic<bool>> m_cancelExport;
    double m_exportProgress = 0;

    QString m_recoveryDir;
    std::unique_ptr<QLockFile> m_recoveryLock;
    QTimer m_autosave;
    quint64 m_recoveryRevision = 0;
    bool m_recovered = false;

    QString m_status;
    bool m_statusIsError = false;

    QStringList m_lottieNotes;
    QStringList m_lottieExportNotes;
    QStringList m_packageNotes;
    QString m_copiedProps; // Copy Properties / Copy Grade: the clip they came from
    QString m_copiedGrade;
    void scanProxies();
    void scheduleShortfall();
    void checkShortfall();
    QVariantMap m_prefs;
    bool m_prefsPersist = false;
    int m_prefsRevision = 0;
    QHash<QString, QString> m_proxies; // asset id -> proxy file
    QThread *m_proxyThread = nullptr;
    std::shared_ptr<std::atomic<bool>> m_cancelProxies;
    double m_proxyProgress = 0;
    QVariantMap m_shortfall;
    QTimer m_shortfallTimer;
    QHash<QString, double> m_diskSpeed; // volume root -> MB/s, measured once
    quint64 m_shortfallStamp = 0;
    int m_shortfallSerial = 0;
};
