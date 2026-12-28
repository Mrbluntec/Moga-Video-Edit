#pragma once

#include "model.h"

#include <QJsonArray>
#include <QHash>
#include <QSet>
#include <QStringList>
#include <QVariant>
#include <QVariantMap>

#include <functional>

// Editing over a Document: the Windows counterpart of the editing half of the Mac app's EditorModel
// and of the mutations of Project (MogaVideoEdit/Model/Project.swift). No GUI dependency.
//
// Everything written stays readable by the Mac app's Codable: new objects carry every non-optional
// field, ids are UUIDs, enumerations only take the values Swift knows, and no number is ever NaN or
// infinite.
//
// Editing calls act on the composition that is open (the top-level tracks and clips of the project).
// A call that changes nothing returns false (or an empty result) and leaves no undo step.
//
// Gestures: between beginGesture() and commitGesture() every change joins one undo step.
// moveClips, trimStart, trimEnd, setTransition and the Speed property are drags: during a gesture
// each call starts again from the state at beginGesture(), so it takes the *total* movement since the
// gesture began. The other calls add up (a viewer drag may set X and Y one after the other).
namespace moga {

enum class ClipProperty {
    Opacity,  // double 0..1
    Scale,    // double 0.05..10, 1 = fitted to the frame
    X,        // double, offset from the frame centre as a fraction of its width
    Y,        // double, same for height; positive is down
    Rotation, // double, degrees
    FadeIn,   // double, seconds
    FadeOut,  // double, seconds
    GainDB,   // double -60..12
    Speed,    // double 0.05..100
    Text,     // QString (title clips)
    Color,    // QVariantList {r, g, b, a} in 0..1 (solids)
    AnchorX,  // double -2..2, pivot of Scale and Rotation from the centre as a fraction of the frame width
    AnchorY,  // double, same for height; positive is down
};

enum class TrackFlag { Hidden, Muted, Solo, Locked };

struct Rgba {
    double r = 0.16;
    double g = 0.16;
    double b = 0.2;
    double a = 1;
};

// What Copy leaves for Paste: clips with times measured from the earliest of them, where each came from
// (its track id and its place in the stack, V1 / A1 is 0) and the media they play.
struct ClipBoard {
    QList<Clip> clips;
    QStringList trackIds;
    QList<int> trackIndex;
    QList<MediaAsset> assets;
    bool isEmpty() const { return clips.isEmpty(); }
};

class EditSession {
public:
    EditSession(); // an empty, saved project

    // --- Document -------------------------------------------------------------------------------
    void newProject(int width = 1920, int height = 1080, double fps = 30);
    bool load(const QString &filePath, QString *error);
    void setDocument(Document document, const QString &filePath = {});
    bool save(const QString &filePath, QString *error); // atomic write, then markSaved()

    const Document &document() const { return m_document; }
    const Project &project() const { return m_document.project; }
    const QString &filePath() const { return m_filePath; }
    quint64 revision() const { return m_revision + m_libraryRevision; } // changes when the project does

    // --- Compositions ---------------------------------------------------------------------------
    QString activeCompositionId() const; // empty = Main Comp
    Composition activeComposition() const;
    bool setActiveComposition(const QString &compId);
    QString precompose(const QStringList &clipIds, const QString &name = {}); // id of the new composition
    // An empty composition of the sequence's size (two video tracks, one audio) that becomes the open one
    // (Clip > New Composition). Returns its id. One undo step.
    QString createComposition(const QString &name = {});
    bool renameComposition(const QString &compId, const QString &name);
    bool deleteComposition(const QString &compId);
    bool setSequence(int width, int height, double fps);

    // --- Media ----------------------------------------------------------------------------------
    // The caller fills the asset (no probing here); an empty id gets one. Like the Mac library,
    // importing is not an undo step. Returns the id, or empty if the asset is not acceptable.
    QString addAsset(MediaAsset asset);
    bool removeAsset(const QString &assetId); // and every clip that uses it, in all compositions
    bool removeAssets(const QStringList &assetIds); // the same for several, as one undo step
    // Points an existing asset at another file (or re-reads it). Like importing, not an undo step.
    bool updateAsset(const MediaAsset &asset);
    void setLinkedFolders(const QJsonArray &folders);

    // --- Clips ----------------------------------------------------------------------------------
    // An empty trackId picks a free track (creating one if needed). Returns the new clip's id; a
    // video with sound also gets a linked audio clip.
    // `sourceStart` and `duration` take part of the footage (the Source Monitor's In and Out).
    QString addClip(const QString &assetId, const QString &trackId, double start,
                    std::optional<double> sourceStart = std::nullopt,
                    std::optional<double> duration = std::nullopt);
    // Other visual kinds live on the same kind of clip: a shape (ShapeSpec) or an emitter of
    // particles (ParticleSpec, Particles.swift). The emitter's birth colour is the solid's.
    QString addShape(double start, const QString &preset);
    bool setShape(const QString &clipId, const QString &field, const QVariant &value);
    QString addParticles(double start, const QString &preset);
    bool setParticles(const QString &clipId, const QString &field, const QVariant &value);
    QString addSolid(double start, const Rgba &color = {}, double duration = 5, const QString &trackId = {});
    QString addTitle(const QString &text, double start = 0, double duration = 5, const QString &trackId = {});

    // deltaTrack moves the clips of the same kind (video/audio) as clipIds.first(); positive goes to a
    // higher track index. One new track is made when moving past the last one.
    bool moveClips(const QStringList &clipIds, double deltaTime, int deltaTrack = 0);
    bool trimStart(const QString &clipId, double newStart); // timeline seconds
    bool trimEnd(const QString &clipId, double newEnd);
    // Sticky Edges (Mac updateStickyTrim): the clip keeps its start (trimming its head takes footage off
    // the front) and what touches or gets run into by its end rides along, linked partners too. A head
    // edge with nothing against it trims freely. A drag, like trimStart and trimEnd.
    bool trimSticky(const QString &clipId, double to, bool left);
    // The stretch of the timeline the clip's incoming transition covers (Project.transitionSpan).
    std::optional<std::pair<double, double>> transitionSpan(const QString &clipId) const;
    // The picture clips that end where this one starts, and start where it ends, on its track; "" when none.
    QString touchingBefore(const QString &clipId) const;
    QString touchingAfter(const QString &clipId) const;
    QStringList splitAt(double time, const QStringList &clipIds = {}); // empty = all under `time`
    bool deleteClips(const QStringList &clipIds, bool ripple = false);
    // Takes these stretches out of the unlocked tracks named (splitting what crosses an edge) and closes each
    // gap on those tracks, as one undo step. Returns how many stretches were cut; `seconds` gets their length.
    int cutRanges(const QStringList &trackIds, const QList<QPair<double, double>> &ranges, double *seconds = nullptr);
    QStringList duplicate(const QStringList &clipIds);
    // Copy / Cut / Paste (EditorModel+Clipboard.swift). copyClips takes the clips named plus their linked
    // partners on unlocked tracks, with times measured from the earliest, and the media they play.
    // pasteClips puts fresh copies at `at` (timeline seconds), keeping their relative offsets, each on its own
    // track (a track of this project by id, one of another project by its place in the stack; a locked or
    // missing one sends it to the first open track of its kind), over whatever is there. One undo step.
    // Returns the new clip ids (empty: nothing pasted). A cut is copyClips followed by deleteClips.
    ClipBoard copyClips(const QStringList &clipIds) const;
    QStringList pasteClips(const ClipBoard &board, double at);

    // `atTime` (timeline seconds) places a keyframe when the property is animated; without it an
    // animation with several keys is left alone (returns false).
    bool changeEffect(const QString &clipId,const QString &id,const QString &action,double value=0);
    bool setLook(const QString &clipId,const QString &name);
    bool setAdjustment(const QString &clipId, const QString &path, double value);
    bool setClipProperty(const QString &clipId, ClipProperty property, const QVariant &value,
                         std::optional<double> atTime = std::nullopt);
    QVariant clipProperty(const QString &clipId, ClipProperty property,
                          std::optional<double> atTime = std::nullopt) const;

    static const QStringList &blendModes();
    bool setBlendMode(const QString &clipId, const QString &mode);

    bool setTransition(const QString &clipId, const QString &kind, double duration);
    bool removeTransition(const QString &clipId);
    static bool isTransitionKind(const QString &kind);

    // --- Speed ramp (SpeedRamp.swift) ------------------------------------------------------------
    // The clip keeps the same footage and its length follows. Each position is a fraction of the
    // clip's footage (0..1); a segment with no length means that end plays at the clip's own speed.
    // Speeds are percentages of the file's rate (0.05..100). One undo step.
    bool setRamp(const QString &clipId, double inStart, double inEnd, double outStart, double outEnd,
                 double startSpeed, double midSpeed, double endSpeed);
    bool removeRamp(const QString &clipId);

    // --- Track matte (MatteMode) -----------------------------------------------------------------
    // Another visual clip's alpha or luminance (mode it: alpha, alphaInverted, luma, lumaInverted)
    // cuts this one, like the track matte of After Effects. The other clip must sit on an earlier
    // video track. An empty matteClipId takes the matte out. One undo step.
    bool setMatte(const QString &clipId, const QString &matteClipId, const QString &mode);

    // --- Parenting (ParentChain.swift) -----------------------------------------------------------
    // A layer inherits its parent's position, scale and rotation (`layer3D.parentID`; cameras and
    // lights use their own object). The parent has to be a visible-kind clip on a lower video
    // track, and never a descendant of the layer. An empty parentId lets go. One undo step.
    bool setParent(const QString &clipId, const QString &parentId);
    QStringList parentCandidates(const QString &clipId) const; // clip ids the Parent menu offers
    QString parentOf(const QString &clipId) const;

    // --- Timeline operations of the MCP tools (the Mac EditorModel's) --------------------------------
    // Cuts a video clip at `at` (default its middle), holds that frame for `seconds` (default 2) and
    // moves what follows on those tracks along. Returns the held clip's id. One undo step.
    QString freezeFrame(const QString &clipId, std::optional<double> at = std::nullopt, double seconds = 2);
    // Plays the clip (and its linked sound) backwards; again plays it forwards. Returns the clips changed.
    QStringList reverseClip(const QString &clipId);
    // Takes the link off a clip and its partners, so each moves on its own.
    bool detachAudio(const QString &clipId);
    // alignment: left, center_h, right, top, center_v, bottom, center_frame. Relative to the frame, or to
    // the 80% Title Safe box. `atTime` is where animated positions take their key.
    bool alignClips(const QStringList &clipIds, const QString &alignment, bool safeMargin, double atTime);
    // Spaces the centres of 3 or more clips evenly along an axis.
    bool distributeClips(const QStringList &clipIds, bool horizontal, double atTime);
    // Closes the empty stretches of the tracks (all when empty); with `at`, only the gap at that time
    // on the one track named.
    bool closeGaps(const QStringList &trackIds, std::optional<double> at = std::nullopt);
    // Why a clip's anchor can't be moved without the picture jumping, or empty when it can (Mac MotionTools).
    QString anchorBlocker(const QString &clipId) const;
    // Moves the pivot to (x, y) in layer units (-1 left/top edge, 0 centre, 1 right/bottom) and shifts the
    // position so the picture stays put. Blocked and locked clips are left alone. One undo step.
    bool moveAnchor(const QStringList &clipIds, double x, double y);
    // Removes the part of the clips under `time` before it (head) or after it, and closes the hole. The
    // tracks of `selected` (and their links) are cut, or every unlocked track when none is under the
    // time. Returns the seconds removed (0: nothing).
    double rippleTrim(double time, bool head, const QStringList &selected = {});
    // Paste Properties: transform, mask, fades, grade, level of one clip onto others (gradeOnly: the
    // colour alone: grade, hue/saturation, levels).
    bool copyProperties(const QString &fromId, const QStringList &toIds, bool gradeOnly);
    // Sets the clip gain (dB, -24..12) of several audio clips as one undo step.
    bool setGains(const QHash<QString, double> &gains);

    // Places clips built elsewhere (the Lottie import) on new video tracks, first clip lowest, each
    // moved by `start` seconds. Returns their ids (empty when nothing could be placed). One undo step.
    QStringList addImportedClips(const QList<Clip> &clips, double start, const QString &undoName);

    // The 3D switch (Layer3D.is3D) of a layer.
    bool set3D(const QString &clipId, bool on);
    bool is3D(const QString &clipId) const;
    // --- 3D layers, cameras and lights (Layer3D, Camera3DData, Light3DData of Model/Transform3D.swift) ----
    // Layer fields: posZ, rotX, rotY, rotZ (degrees), anchorZ, acceptsLights, castsShadows. Turns the 3D
    // switch on when it is off. With keys on posZ/rotX/rotY the value becomes a key at `atTime`
    // (without `atTime`, a single key is edited; more is refused). One undo step.
    bool setLayer3D(const QString &clipId, const QString &field, const QVariant &value,
                    std::optional<double> atTime = std::nullopt);
    double layer3DValue(const QString &clipId, const QString &field, double atTime) const;
    // Camera layers (kind "camera"), light layers (kind "light") and the invisible Null 3D (a solid with
    // no colour, its 3D switch on). Return the new clip's id, empty on failure.
    QString addCameraLayer(double start, double duration, double lensMm = 50, bool twoNode = true);
    QString addLightLayer(double start, double duration, const QString &kind = QStringLiteral("point"),
                          const QString &colorHex = QString(), double intensityPercent = 100, bool castsShadows = false);
    QString addNull3D(double start, double duration);
    // Camera fields: enabled, twoNode, autoFocusPOI, posX/Y/Z, poiX/Y/Z, rotX/Y/Z, fov, lensMm, dofEnabled,
    // dofFocus, dofAperture, dofBlur. Light fields: enabled, kind, color (#hex), posX/Y/Z, targetX/Y/Z,
    // intensity (%), ambient (0..1), specular, shininess, coneAngle, coneFeather, falloff, falloffRadius,
    // falloffDistance, castsShadows, shadowDarkness. An empty clipId is the sequence's own camera / light.
    // With keys on cam.* / light.* tracks the value becomes a key (see setLayer3D). One undo step.
    bool setCamera(const QString &clipId, const QString &field, const QVariant &value,
                   std::optional<double> atTime = std::nullopt);
    bool setLight(const QString &clipId, const QString &field, const QVariant &value,
                  std::optional<double> atTime = std::nullopt);
    QJsonObject cameraData(const QString &clipId) const; // {} when there is none
    QJsonObject lightData(const QString &clipId) const;

    // --- Motion blur (MotionBlur.swift) ------------------------------------------------------------
    // The per-clip switch (video, image, solid, text, model 3D clips). The first time one is turned
    // on, the sequence gets its default shutter so the effect shows. One undo step.
    bool setMotionBlur(const QStringList &clipIds, bool on);
    // The sequence's master switch and shutter: enabled (bool), shutterAngle (0..720),
    // shutterPhase (-360..360), samples (2..64). One undo step.
    bool setSequenceMotionBlur(const QString &field, const QVariant &value);
    QJsonObject sequenceMotionBlur() const; // {} when the sequence never had one

    // --- Zoom and X/Y moves (ZoomMove.swift) -------------------------------------------------------
    // which: zoom, xMove or yMove. toggleMoves turns the move on for all the clips (each fitted to its own
    // length) or off when they all have it. setMove writes `move`, measured on a clip `length` long, to every clip
    // at the same points of its own length ({} removes it); `target` also sets the Scale, X or Y it moves to.
    bool toggleMoves(const QStringList &clipIds, const QString &which);
    bool setMove(const QStringList &clipIds, const QString &which, const QJsonObject &move, double length,
                 std::optional<double> target = std::nullopt);

    // --- Inspector sections (SectionMenu) ----------------------------------------------------------
    // Gives the clips one section's values copied from another clip; {} puts the section back to how it starts.
    // section: transform, layer3D, grade, hueSaturation, levels, greenScreen, mask, stylize or dropShadow.
    static const QStringList &sections();
    static QJsonObject sectionValues(const Clip &clip, const QString &section); // what Copy takes
    bool pasteSection(const QStringList &clipIds, const QString &section, const QJsonObject &values);

    // --- Vector masks (VectorMask.swift) -----------------------------------------------------------
    // shape: rectangle, ellipse, star, polygon. Returns the new mask's index, or -1.
    int addVectorMask(const QString &clipId, const QString &shape);
    // Fields: shape, mode (add|subtract|intersect|difference), x, y, width, height, corner, points,
    // inner, feather, expansion, opacity, offsetX, offsetY, inverted, fillEnabled. Changing the
    // shape or its measures redraws the path (except for freeform masks).
    bool setVectorMask(const QString &clipId, int index, const QString &field, const QVariant &value);
    bool removeVectorMask(const QString &clipId, int index);
    // The viewer's rectangle / ellipse handles (Windows addition; the Mac sets these in the Inspector): a new
    // mask of `shape` (rectangle or ellipse) with this centre and size (fractions of the picture, the same
    // limits as setVectorMask). Returns its index or -1.
    int addVectorMaskBox(const QString &clipId, const QString &shape, double x, double y, double width, double height);
    // Sets centre, size and (`corner` >= 0, rectangles) the corner radius of a rectangle or ellipse mask in one
    // edit. False for any other shape: a path edited by hand is the Pen's.
    bool setVectorMaskBox(const QString &clipId, int index, double x, double y, double width, double height,
                          double corner = -1);
    // The Pen tool (PreviewView.swift VectorMaskHandles): a new freeform mask that starts with `path` (an
    // open path with no points when empty). Returns its index, or -1. One undo step.
    int addFreeformMask(const QString &clipId, const QJsonObject &path = {});
    // Replaces the Bézier path of a mask: it becomes freeform and its x/y/width/height follow the points
    // (VectorMask.syncBounds). The path must have finite numbers. One undo step.
    bool setVectorMaskPath(const QString &clipId, int index, const QJsonObject &path);
    // A solid with a freeform line on it (Pen with no layer picked: a Shape Layer, stroke 8) starting at `start`,
    // with `path` as its first mask. Returns the clip id. One undo step.
    QString addPenLayer(double start, const QJsonObject &path);

    // --- Keyframes ------------------------------------------------------------------------------
    // Tracks: "x", "y", "scale", "rotation", "opacity". `atTime` is in timeline seconds.
    static bool isAnimatable(const QString &track);
    QJsonArray keyframes(const QString &clipId, const QString &track) const;
    double trackValue(const QString &clipId, const QString &track, double atTime) const;
    bool setKeyframe(const QString &clipId, const QString &track, double atTime, double value);
    bool removeKeyframe(const QString &clipId, const QString &track, double atTime);
    bool toggleKeyframe(const QString &clipId, const QString &track, double atTime);
    bool moveKeyframe(const QString &clipId, const QString &track, double fromTime, double toTime);
    bool setKeyframeEase(const QString &clipId, const QString &track, double atTime, const QString &ease);

    // --- Tracking (Model/Track.swift TrackData, stored in the clip's "track" object) ---------------
    // The target of the point tracker on the clip's picture: x, y (0..1, y down) and size (0.03..0.5,
    // a fraction of the picture's height). Changing it forgets what was measured. One undo step.
    // `anchor`: the clip-local second whose frame shows the target (where a measurement starts).
    bool setTrackTarget(const QString &clipId, double x, double y, double size = 0.12, double anchor = 0);
    // What a measurement left on the clip (empty when none): x, y, size, anchor, samples [{t,dx,dy,rot,scl}],
    // planar, cuts, lostAt. Offsets are fractions of the frame, rotation in degrees.
    QJsonObject trackData(const QString &clipId) const;
    // Stores a measurement (an object like trackData's). One undo step.
    bool setTrackData(const QString &clipId, const QJsonObject &track);
    // Throws away the clip's measurement and target (the keys already written stay). One undo step.
    bool removeTrackData(const QString &clipId);
    // Writes x/y (and, for a planar measurement, rotation and scale) keyframes as ONE undo step: with
    // `stabilize` the motion of `sourceId` is cancelled on itself; otherwise it is copied onto `targets`.
    // Returns how many clips got keys.
    int applyTrack(const QString &sourceId, const QStringList &targets, bool stabilize);

    // --- Title style ----------------------------------------------------------------------------
    // Keys: fontName, bold, size, color {r,g,b,a}, outlineOn, outlineColor, outlineWidth, shadowOn,
    // shadowColor, shadowOpacity, shadowBlur, shadowDistance.
    bool setTitleStyle(const QString &clipId, const QVariantMap &patch);

    // --- Tracks and markers ---------------------------------------------------------------------
    QString addTrack(const QString &kind); // "video" | "audio"
    bool removeTrack(const QString &trackId);
    bool setDucking(const QString &trackId, const QString &voiceId, double db);
    bool setTrackGain(const QString &trackId, double db); // audio track level, -60..+12 dB
    bool setTrackFlag(const QString &trackId, TrackFlag flag, bool on);
    QString addMarker(double time, const QString &name = {}, const QString &tint = QStringLiteral("yellow"));
    enum class RangeAction { SetIn, SetOut, Clear };
    bool markRange(RangeAction action, double time = 0);
    bool removeMarker(const QString &markerId);
    // The marker panel (TimelineCanvas.swift MarkerPanel): name, colour (white yellow green blue purple red)
    // and place. One undo step each; a call that changes nothing returns false.
    bool renameMarker(const QString &markerId, const QString &name);
    // One undoable change to the project made by a layer above (captions). `body` returns false to drop it.
    bool change(const QString &name, const std::function<bool(Project &)> &body);
    // For bodies of change() that build a timeline: a clip with the defaults every clip carries, and a new track.
    static Clip blankClip(const QString &kind, const QString &trackId, double start, double duration);
    static QString appendTrack(Project &project, const QString &kind);
    // Keeps a prompt just sent with Magic in the project, the last 20 each once, newest first
    // (projectio writes the key the Mac reads: magicHistory). Not an undoable edit.
    void recordMagicPrompt(const QString &text, const QString &tab);
    bool setMarkerTint(const QString &markerId, const QString &tint);
    bool moveMarker(const QString &markerId, double time);

    // --- History --------------------------------------------------------------------------------
    static constexpr int kUndoLimit = 200;
    bool canUndo() const { return !m_undo.isEmpty() || (m_gesture && m_gesture->revision != m_revision); }
    bool canRedo() const { return !m_redo.isEmpty(); }
    QString undoName() const;
    QString redoName() const;
    bool undo();
    bool redo();

    void beginGesture(const QString &name);
    void commitGesture();
    void cancelGesture();
    bool inGesture() const { return m_gesture.has_value(); }
    QString gestureName() const { return m_gesture ? m_gesture->name : QString(); }

    bool isDirty() const { return m_revision != m_savedRevision || m_libraryRevision != m_savedLibraryRevision; }
    void markSaved();

private:
    struct Step {
        Project project;
        quint64 revision = 0;
        QString name;
        QSet<QString> knownAssets; // redo only: the assets there were before the undo
    };
    struct Gesture {
        Project project;
        quint64 revision = 0;
        QString name;
    };

    template <typename Body>
    bool edit(const QString &name, bool drag, Body body);
    template <typename Body>
    bool editKeys(const QString &name, const QString &clipId, const QString &track, Body body);
    void pushUndo(Project before, quint64 revision, const QString &name);
    void restore(Project project);
    void reset();

    Document m_document;
    QString m_filePath;
    QList<Step> m_undo;
    QList<Step> m_redo;
    std::optional<Gesture> m_gesture;
    quint64 m_counter = 0; // source of unique revision numbers
    quint64 m_revision = 0;
    quint64 m_savedRevision = 0;
    quint64 m_libraryRevision = 0;
    quint64 m_savedLibraryRevision = 0;
};

} // namespace moga
