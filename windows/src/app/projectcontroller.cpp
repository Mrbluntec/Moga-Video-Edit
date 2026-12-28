#include "analyze.h"
#include "autoplan.h"
#include "localimprove.h"
#include "magicagent.h"
#include "projectcontroller.h"
#include "colormatch.h"
#include "thumbnail.h"
#include "trackrun.h"
#include "lottieexport.h"
#include "lottieimport.h"
#include "packager.h"

#include "captions.h"
#include "adjustments.h"
#include "motionmove.h"
#include "looks.h"
#include "fxcatalog.h"

#include "exporter.h"
#include "levels.h"
#include "probe.h"
#include "proxy.h"
#include "renderer.h"
#include "timeformat.h"
#include "timeline.h"

#include <QCoreApplication>
#include <QDir>
#include <QDirIterator>
#include <QUuid>
#include <QFile>
#include <QUrl>
#include <QFileInfo>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QProcess>
#include <QStandardPaths>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QImageReader>
#include <QSaveFile>
#include <QSettings>
#include "shortcuts.h"
#include "fcpxml.h"
#include <QStorageInfo>

#include <algorithm>
#include <cmath>

using namespace moga;

namespace {

constexpr auto kRecoveryFile = "recovery.mogaproj";
constexpr auto kRecoveryPathFile = "recovery.path";

bool isVisual(const Clip &c)
{
    return c.kind != QLatin1String("audio") && c.kind != QLatin1String("camera") && c.kind != QLatin1String("light");
}

bool sameFile(const QString &a, const QString &b)
{
    const QFileInfo x(a), y(b);
    if (x.exists() && y.exists())
        return x == y;
    return x.absoluteFilePath() == y.absoluteFilePath();
}

} // namespace

ProjectController::ProjectController(QObject *parent) : QObject(parent)
{
    connect(this, &ProjectController::documentChanged, this, [this] { ++m_documentGeneration; });
    m_magicPool.setMaxThreadCount(1);
    m_agent = std::make_unique<MagicAgent>(*this);
    connect(m_agent.get(), &MagicAgent::stateChanged, this, &ProjectController::magicChanged);
    // Linked folders are followed on disk: a change in one of them (a new file, a renamed
    // subfolder) reloads it after a short pause (Mac syncFolders). Polled signatures instead of
    // QFileSystemWatcher: the Windows watcher holds directory handles open and blocks renaming or
    // moving the linked folder (Explorer reports access denied).
    m_folderDebounce.setSingleShot(true);
    m_folderDebounce.setInterval(300);
    m_folderPoll.setInterval(800);
    connect(&m_folderPoll, &QTimer::timeout, this, &ProjectController::pollFolderWatch);
    m_folderPoll.start();
    connect(&m_folderDebounce, &QTimer::timeout, this, [this] {
        const QList<QString> roots(m_folderDirty.cbegin(), m_folderDirty.cend());
        m_folderDirty.clear();
        for (const QString &root : roots)
            reloadFolder(root);
    });
    connect(&m_player, &Player::previewCacheChanged, this, &ProjectController::cachedPreviewRangesChanged);
    connect(&m_player, &Player::frameReady, this, [this](const QImage &frame, double time) {
        m_frame = frame;
        m_frameTime = time;
        emit frameChanged();
    });
    const auto follow = [this](double time) {
        const double fps = m_view.fps > 0 ? m_view.fps : 30;
        const double quantized = std::floor(time * fps + 1e-6) / fps;
        if (quantized == m_playhead)
            return;
        m_playhead = quantized;
        emit playheadChanged();
        emit selectedChanged();
        requestFrame();
    };
    connect(&m_player, &Player::positionChanged, this, follow);
    connect(&m_player, &Player::levelsMeasured, this, [this](const AudioLevels &levels) {
        const auto db = [](float peak) { return peak > 0.001f ? 20 * std::log10(double(peak)) : -60.0; };
        m_levels.clear();
        for (auto it = levels.cbegin(); it != levels.cend(); ++it)
            m_levels.insert(it.key(), QVariantList{db(it.value()[0]), db(it.value()[1])});
        emit levelsChanged();
    });
    connect(this, &ProjectController::playingChanged, this, [this] {
        if (!m_player.isPlaying() && !m_levels.isEmpty()) { // the meters empty the moment it stops
            m_levels.clear();
            emit levelsChanged();
        }
    });
    connect(&m_player, &Player::reachedEnd, this, [this, follow](double time) {
        follow(time);
        emit playingChanged();
        requestFrame();
    });
    m_autosave.setInterval(15'000);
    connect(&m_autosave, &QTimer::timeout, this, &ProjectController::writeRecovery);
    m_shortfallTimer.setSingleShot(true);
    m_shortfallTimer.setInterval(1500);
    connect(&m_shortfallTimer, &QTimer::timeout, this, &ProjectController::checkShortfall);
    refresh();
}

ProjectController::~ProjectController()
{
    if (m_magicCancel)
        *m_magicCancel = true;
    m_magicPool.waitForDone();
    shutdownSpeech();
    if (m_proxyThread) {
        *m_cancelProxies = true;
        m_proxyThread->wait();
        delete m_proxyThread;
    }
    if (m_exportThread) {
        *m_cancelExport = true;
        m_exportThread->wait();
        delete m_exportThread;
    }
    if (m_trackThread) {
        m_trackCancel->store(true);
        m_trackThread->wait();
        delete m_trackThread;
    }
}

void ProjectController::setStatus(const QString &message, bool isError)
{
    m_status = message;
    m_statusIsError = isError;
    emit statusChanged();
}

const Clip *ProjectController::clip(const QString &id) const
{
    for (const Clip &c : m_view.clips)
        if (c.id == id)
            return &c;
    return nullptr;
}

void ProjectController::refresh()
{
    const Project &project = m_session.project();
    m_view = m_session.activeComposition();
    m_original = std::make_shared<const Project>(project);
    scanProxies();
    if (!m_proxies.isEmpty() && pref(QStringLiteral("useProxies"), true).toBool()) {
        Project preview = project;
        for (MediaAsset &a : preview.assets)
            if (const auto it = m_proxies.constFind(a.id); it != m_proxies.constEnd()) {
                a.raw.insert(QStringLiteral("mogaOriginalPath"), a.resolvedPath); // transcripts are of the original
                a.resolvedPath = it.value();
            }
        m_snapshot = std::make_shared<const Project>(std::move(preview));
    } else {
        m_snapshot = m_original;
    }
    if (m_session.revision() != m_shortfallStamp)
        scheduleShortfall();
    m_selection.removeIf([this](const QString &id) { return !clip(id); });
    m_playhead = std::clamp(m_playhead, 0.0, m_view.duration());
    m_warnings = unsupportedFeatures(project);
    for (const Clip &clip : moga::captions::captionedClips(project, m_view))
        if (clip.assetId && !transcriptOf(*clip.assetId)) {
            m_warnings << QStringLiteral("Captions not transcribed yet");
            break;
        }
    refreshCaptions();

    QVariantList media;
    for (const MediaAsset &a : project.assets) {
        QStringList detail;
        if (a.width > 0 && a.height > 0)
            detail << QStringLiteral("%1×%2").arg(a.width).arg(a.height);
        if (a.kind == QLatin1String("video") && a.fps > 0)
            detail << QStringLiteral("%1 fps").arg(a.fps, 0, 'g', 4);
        if (a.kind != QLatin1String("image"))
            detail << QStringLiteral("%1 s").arg(a.duration, 0, 'f', 2);
        media << QVariantMap{{"id", a.id},
                             {"name", a.name},
                             {"url", QUrl::fromLocalFile(a.resolvedPath)},
                             {"duration", a.duration},
                             {"kind", a.kind},
                             {"detail", detail.join(QStringLiteral(" · "))},
                             {"width", a.width},
                             {"height", a.height},
                             {"fps", a.kind == QLatin1String("video") ? a.fps : 0.0},
                             {"offline", a.isOffline()}, {"folder", mediaFolderFor(a)},
                             {"subfolder", mediaSubfolderFor(a)}};
    }
    QVariantList compositions{QVariantMap{{"id", QString()}, {"name", QStringLiteral("Main Comp")}}};
    if (project.compositions)
        for (const Composition &c : *project.compositions)
            compositions << QVariantMap{{"id", c.id}, {"name", c.name}};

    // Lists that drive views are only re-announced when they change, so those views keep their state.
    if (media != m_media) {
        m_media = media;
        emit mediaChanged();
    }
    if (compositions != m_compositions) {
        m_compositions = compositions;
        emit compositionsChanged();
    }

    m_player.setSource(m_snapshot, m_session.activeCompositionId(), m_view.fps, m_view.duration());
    emit documentChanged();
    emit compositionChanged();
    emit selectionChanged();
    emit selectedChanged();
    emit playheadChanged();
    updateFolderWatch();
    requestFrame();
}

QSize ProjectController::previewSize() const
{
    return QSize(std::max(2, m_view.width / m_divisor), std::max(2, m_view.height / m_divisor));
}

void ProjectController::requestFrame()
{
    // At the very end the last frame stays on screen instead of the black past it.
    const double last = std::max(0.0, m_view.duration() - 1.0 / std::max(1.0, m_view.fps));
    m_player.requestFrame(std::min(m_playhead, last), previewSize());
}

// ---------------------------------------------------------------------------------------------
// The viewer's 3D inspection camera (preview only; the export uses the composition's camera)

QString ProjectController::view3D() const
{
    switch (m_inspect.view) {
    case moga::l3d::Inspect::Active: return QStringLiteral("active");
    case moga::l3d::Inspect::Orbit: return QStringLiteral("orbit");
    case moga::l3d::Inspect::Front: return QStringLiteral("front");
    case moga::l3d::Inspect::Top: return QStringLiteral("top");
    case moga::l3d::Inspect::Left: return QStringLiteral("left");
    case moga::l3d::Inspect::Right: return QStringLiteral("right");
    }
    return QStringLiteral("active");
}

void ProjectController::applyInspect()
{
    // The Player drops the frames it cached (drawn through another camera) and the playhead is
    // drawn again through the inspection camera.
    m_player.setInspection(m_inspect);
    requestFrame();
    emit view3DChanged();
}

void ProjectController::setView3D(const QString &view)
{
    const QString v = view.trimmed().toLower();
    moga::l3d::Inspect target = m_inspect.view;
    if (v == QLatin1String("active") || v == QLatin1String("active camera") || v == QLatin1String("activecam"))
        target = moga::l3d::Inspect::Active;
    else if (v == QLatin1String("orbit") || v == QLatin1String("customorbit") || v == QLatin1String("3d orbit")
             || v == QLatin1String("custom view (orbit)"))
        target = moga::l3d::Inspect::Orbit;
    else if (v == QLatin1String("front"))
        target = moga::l3d::Inspect::Front;
    else if (v == QLatin1String("top"))
        target = moga::l3d::Inspect::Top;
    else if (v == QLatin1String("left"))
        target = moga::l3d::Inspect::Left;
    else if (v == QLatin1String("right"))
        target = moga::l3d::Inspect::Right;
    else
        return;
    if (target == m_inspect.view)
        return;
    m_inspect.view = target;
    applyInspect();
}

void ProjectController::orbit3D(double dx, double dy)
{
    if (m_inspect.view != moga::l3d::Inspect::Orbit || !std::isfinite(dx) || !std::isfinite(dy))
        return;
    m_inspect.yaw += dx * 0.45;
    m_inspect.pitch = std::clamp(m_inspect.pitch + dy * 0.45, -85.0, 85.0);
    applyInspect();
}

void ProjectController::pan3D(double dx, double dy)
{
    if (m_inspect.view == moga::l3d::Inspect::Active || !std::isfinite(dx) || !std::isfinite(dy))
        return;
    const double k = m_inspect.distance / 900.0;
    m_inspect.panX -= dx * k;
    m_inspect.panY -= dy * k;
    applyInspect();
}

void ProjectController::dolly3D(double delta)
{
    if (m_inspect.view == moga::l3d::Inspect::Active || !std::isfinite(delta))
        return;
    m_inspect.distance = std::clamp(m_inspect.distance * (1.0 - delta * 0.008), 120.0, 8000.0);
    applyInspect();
}

void ProjectController::resetOrbit3D()
{
    m_inspect.yaw = -28;
    m_inspect.pitch = 18;
    m_inspect.distance = 1400;
    m_inspect.panX = 0;
    m_inspect.panY = 0;
    applyInspect();
}

// ---------------------------------------------------------------------------------------------
// Document

void ProjectController::documentReplaced()
{
    pause();
    m_drag.reset();
    m_selection.clear();
    m_playhead = 0;
    m_recovered = false;
    // Our own copy belongs to the document being left; one not yet offered to the person stays.
    if (m_recoveryRevision)
        removeRecovery();
    refresh();
    emit projectActivated();
}

void ProjectController::newProject(int width, int height, double fps)
{
    pause();
    appendTab();
    m_session.newProject(width, height, fps);
    documentReplaced();
    setStatus(QStringLiteral("New project %1×%2 at %3 fps").arg(width).arg(height).arg(fps), false);
}

bool ProjectController::openFile(const QString &path)
{
    if (!isProjectFile(path)) {
        setStatus(QStringLiteral("Not a .mogaproj or .room project: %1").arg(QFileInfo(path).fileName()), true);
        return false;
    }
    QString error;
    pause();
    moga::EditSession loaded;
    if (!loaded.load(QFileInfo(path).absoluteFilePath(), &error)) {
        // The project already open stays as it was.
        setStatus(QStringLiteral("Could not open %1. %2").arg(QFileInfo(path).fileName(), error), true);
        return false;
    }
    appendTab();
    m_session = std::move(loaded);
    documentReplaced();
    const auto &assets = m_session.project().assets;
    const auto offline = std::count_if(assets.cbegin(), assets.cend(), [](const MediaAsset &a) { return a.isOffline(); });
    setStatus(offline ? QStringLiteral("Opened. Missing media: %1").arg(offline)
                      : QStringLiteral("Opened: %1").arg(QDir::toNativeSeparators(m_session.filePath())),
              offline > 0);
    return true;
}

bool ProjectController::saveFile(const QString &path)
{
    m_drag.reset();
    QString error;
    for (int i = 0; i < m_tabs.size(); ++i) {
        const auto &other = m_tabs.at(i).session.filePath();
        if (i != m_active && !other.isEmpty() && sameFile(other, path)) {
            setStatus(QStringLiteral("That project is open in another tab."), true);
            return false;
        }
    }
    if (!m_session.save(QFileInfo(path).absoluteFilePath(), &error)) {
        setStatus(error, true);
        return false;
    }
    m_recovered = false;
    removeRecovery();
    setStatus(QStringLiteral("Saved: %1").arg(QDir::toNativeSeparators(m_session.filePath())), false);
    refresh();
    return true;
}

void ProjectController::open(const QUrl &url)
{
    if (url.isLocalFile()) {
        const QFileInfo requested(url.toLocalFile());
        for (int i = 0; i < m_tabs.size(); ++i) {
            const auto &session = i == m_active ? m_session : m_tabs.at(i).session;
            if (!session.filePath().isEmpty() && QFileInfo(session.filePath()) == requested) {
                if (i == m_active) emit projectActivated();
                else activateTab(i);
                return;
            }
        }
        openFile(url.toLocalFile());
    }
    else
        setStatus(QStringLiteral("Only local files can be opened."), true);
}

bool ProjectController::save() { return hasPath() && saveFile(m_session.filePath()); }

bool ProjectController::saveAs(const QUrl &url)
{
    if (!url.isLocalFile()) {
        setStatus(QStringLiteral("Only local files can be saved."), true);
        return false;
    }
    QString path = url.toLocalFile();
    if (!isProjectFile(path))
        path += QStringLiteral(".mogaproj");
    return saveFile(path);
}

QString ProjectController::fileName() const
{
    return hasPath() ? QFileInfo(m_session.filePath()).fileName() : QStringLiteral("Untitled");
}

QUrl ProjectController::folderUrl() const
{
    return hasPath() ? QUrl::fromLocalFile(QFileInfo(m_session.filePath()).absolutePath()) : QUrl();
}

// ---------------------------------------------------------------------------------------------
// Recovery

void ProjectController::enableRecovery(const QString &folder)
{
    if (!QDir().mkpath(folder))
        return;
    // Only one running copy autosaves: a second one would overwrite the first one's work.
    auto lock = std::make_unique<QLockFile>(QDir(folder).filePath(QStringLiteral("recovery.lock")));
    lock->setStaleLockTime(0);
    if (!lock->tryLock(100))
        return;
    m_recoveryLock = std::move(lock);
    m_recoveryDir = folder;
    if (m_prefs.value(QStringLiteral("autosave"), true).toBool())
        m_autosave.start();
}

void ProjectController::writeRecovery()
{
    if (!m_recoveryLock || m_session.inGesture())
        return;
    // Every tab's unsaved work recovers, parked or on screen. Tabs kept clean stay out: recovery
    // holds work the person has not saved anywhere, never projects they can reopen from recents.
    QList<int> parked;
    bool anyWorth = dirty();
    for (int i = 0; i < m_tabs.size(); ++i) {
        if (i == m_active)
            continue;
        const auto &tab = m_tabs.at(i);
        if (tab.recovered || tab.session.isDirty()) {
            parked << i;
            anyWorth = true;
        }
    }
    if (!anyWorth) {
        if (m_recoveryRevision)
            removeRecovery();
        return;
    }
    const quint64 stamp = recoveryStamp();
    if (stamp == m_recoveryRevision)
        return;

    const QDir dir(m_recoveryDir);
    // v2 lists the tabs, active first. v1 kept the one document on screen and recover() still
    // reads that format back, so a copy written by an older build is not lost.
    QJsonArray entries;
    QJsonObject activeEntry;
    activeEntry.insert("path", m_session.filePath());
    activeEntry.insert("document",
                       QJsonDocument::fromJson(serializeDocument(m_session.document())).object());
    entries.append(activeEntry);
    for (const int i : parked) {
        const auto &tab = m_tabs.at(i);
        QJsonObject entry;
        entry.insert("path", tab.session.filePath());
        entry.insert("document",
                     QJsonDocument::fromJson(serializeDocument(tab.session.document())).object());
        entries.append(entry);
    }
    QJsonObject root;
    root.insert("version", 2);
    root.insert("tabs", entries);

    const QByteArray json = QJsonDocument(root).toJson(QJsonDocument::Compact);
    const QByteArray pathBytes = m_session.filePath().toUtf8();
    QSaveFile path(dir.filePath(QLatin1String(kRecoveryPathFile)));
    QSaveFile data(dir.filePath(QLatin1String(kRecoveryFile)));
    if (path.open(QIODevice::WriteOnly) && path.write(pathBytes) >= 0 && path.commit()
        && data.open(QIODevice::WriteOnly) && data.write(json) == json.size() && data.commit())
        m_recoveryRevision = stamp;
    else
        setStatus(QStringLiteral("Could not write the recovery copy."), true);
}

quint64 ProjectController::recoveryStamp() const
{
    quint64 stamp = m_session.revision();
    for (int i = 0; i < m_tabs.size(); ++i)
        if (i != m_active)
            stamp += m_tabs.at(i).session.revision();
    return stamp;
}

void ProjectController::removeRecovery()
{
    if (!m_recoveryLock)
        return;
    const QDir dir(m_recoveryDir);
    QFile::remove(dir.filePath(QLatin1String(kRecoveryFile)));
    QFile::remove(dir.filePath(QLatin1String(kRecoveryPathFile)));
    m_recoveryRevision = 0;
}

bool ProjectController::hasRecovery() const
{
    return m_recoveryLock && !m_recoveryRevision
        && QFileInfo::exists(QDir(m_recoveryDir).filePath(QLatin1String(kRecoveryFile)));
}

void ProjectController::recover()
{
    if (!hasRecovery())
        return;
    const QDir dir(m_recoveryDir);
    QFile data(dir.filePath(QLatin1String(kRecoveryFile)));
    QString original;
    if (QFile path(dir.filePath(QLatin1String(kRecoveryPathFile))); path.open(QIODevice::ReadOnly))
        original = QString::fromUtf8(path.readAll());
    if (!data.open(QIODevice::ReadOnly)) {
        setStatus(QStringLiteral("The recovery copy is damaged. It stays under recovery.damaged."), true);
        return;
    }
    const QByteArray bytes = data.readAll();
    const QJsonObject root = QJsonDocument::fromJson(bytes).object();
    // v2 keeps every tab; v1 (an older build) kept only the document on screen.
    struct RecoveredTab { QString path; std::optional<Document> document; };
    QList<RecoveredTab> recoveredTabs;
    QString activePath = original;
    if (root.contains("tabs") && root.value("tabs").isArray()) {
        const QJsonArray items = root.value("tabs").toArray();
        QString error;
        for (const auto &value : items) {
            const QJsonObject entry = value.toObject();
            const QByteArray json =
                QJsonDocument(entry.value("document").toObject()).toJson(QJsonDocument::Compact);
            RecoveredTab tab;
            tab.path = entry.value("path").toString();
            tab.document = parseDocument(json, &error);
            if (!tab.document) {
                recoveredTabs.clear();
                break;
            }
            recoveredTabs << std::move(tab);
        }
        if (recoveredTabs.isEmpty()) {
            // Left on disk under another name, so nothing is lost and it is not offered again.
            QFile::remove(dir.filePath(QStringLiteral("recovery.damaged")));
            QFile::rename(data.fileName(), dir.filePath(QStringLiteral("recovery.damaged")));
            setStatus(QStringLiteral("The recovery copy is damaged. %1").arg(error), true);
            return;
        }
    }
    QString error;
    if (recoveredTabs.isEmpty()) {
        std::optional<Document> document = parseDocument(bytes, &error);
        if (!document) {
            // Left on disk under another name, so nothing is lost and it is not offered again.
            QFile::remove(dir.filePath(QStringLiteral("recovery.damaged")));
            QFile::rename(data.fileName(), dir.filePath(QStringLiteral("recovery.damaged")));
            setStatus(QStringLiteral("The recovery copy is damaged. %1").arg(error), true);
            return;
        }
        resolveMedia(document->project,
                     activePath.isEmpty() ? QString() : QFileInfo(activePath).absolutePath());
        recoveredTabs << RecoveredTab{activePath, std::move(document)};
    }
    pause();
    auto first = recoveredTabs.takeFirst();
    resolveMedia(first.document->project,
                 first.path.isEmpty() ? QString() : QFileInfo(first.path).absolutePath());
    m_session.setDocument(std::move(*first.document), first.path);
    for (auto &tab : recoveredTabs) {
        moga::EditSession session;
        session.setDocument(std::move(*tab.document), tab.path);
        m_tabs.append(Tab{std::move(session), {}, 0, true});
    }
    documentReplaced();
    m_recovered = true;
    m_recoveryRevision = recoveryStamp();
    emit documentChanged();
    setStatus(QStringLiteral("Work recovered. Save it to keep it."), false);
}

void ProjectController::discardRecovery() { removeRecovery(); }

void ProjectController::discardChanges()
{
    m_recovered = false;
    removeRecovery();
}

// ---------------------------------------------------------------------------------------------
// View data

QString ProjectController::timeStyle() const
{
    return moga::timeStyleName(moga::timeStyleFromName(m_prefs.value(QStringLiteral("timeStyle")).toString()));
}

QString ProjectController::timecode(double seconds) const
{
    const double fps = m_view.fps > 0 ? m_view.fps : 30;
    return moga::formatTime(seconds, fps, moga::timeStyleFromName(timeStyle()));
}

QString ProjectController::rulerLabel(double seconds, double step) const
{
    const double fps = m_view.fps > 0 ? m_view.fps : 30;
    return moga::formatRulerLabel(seconds, step, fps, moga::timeStyleFromName(timeStyle()));
}

double ProjectController::parseTime(const QString &text) const
{
    const double fps = m_view.fps > 0 ? m_view.fps : 30;
    const auto seconds = moga::parseTime(text, fps, moga::timeStyleFromName(timeStyle()));
    return seconds ? *seconds : -1;
}

QVariantMap ProjectController::composition() const
{
    const auto &project = m_session.project();
    const auto range = markedRange(project, m_view.duration());
    return {{"width", m_view.width},
            {"height", m_view.height},
            {"fps", m_view.fps},
            {"hasIn", project.inPoint.has_value()},
            {"hasOut", project.outPoint.has_value()},
            {"rangeStart", range.start},
            {"rangeEnd", range.end},
            {"duration", m_view.duration()},
            {"motionBlur", m_session.sequenceMotionBlur().toVariantMap()},
            {"cameraOn", m_session.cameraData({}).value("enabled").toBool()},
            {"lightOn", m_session.lightData({}).value("enabled").toBool()},
            {"camera", m_session.cameraData({}).toVariantMap()},
            {"light", m_session.lightData({}).toVariantMap()},
            {"hdr", project.hdr.value_or(false)},
            {"blendModes", moga::EditSession::blendModes()},
            {"name", m_view.name}};
}

namespace {

QStringList animatableTracks(const Clip &clip)
{
    if (clip.kind == QLatin1String("camera"))
        return {"cam.posX", "cam.posY", "cam.posZ", "cam.poiX", "cam.poiY", "cam.poiZ", "cam.rotX", "cam.rotY", "cam.rotZ", "cam.fov", "cam.dofFocus", "cam.dofAperture"};
    if (clip.kind == QLatin1String("light"))
        return {"light.posX", "light.posY", "light.posZ", "light.intensity"};
    static const QStringList tracks{"posZ", "rotX", "rotY", "x", "y", "scale", "rotation", "opacity", "exposure", "contrast", "saturation", "color.temp", "color.tint", "stylize.vignette", "stylize.grain", "stylize.aberration", "stylize.pixelate", "stylize.glitch"};
    return tracks + fx::tracks(clip.raw);
}

// Times (seconds into the clip) that hold a key in any animatable property, sorted.
QVariantList keyTimes(const Clip &c)
{
    const QJsonObject tracks = c.raw.value("anim").toObject().value("tracks").toObject();
    QList<double> times;
    for (const QString &track : animatableTracks(c))
        for (const QJsonValue &k : tracks.value(track).toObject().value("keys").toArray())
            times << k.toObject().value("t").toDouble();
    std::sort(times.begin(), times.end());
    QVariantList out;
    double last = -1;
    for (double t : std::as_const(times))
        if (out.isEmpty() || t - last >= 1.0 / 120) {
            out << t;
            last = t;
        }
    return out;
}

QColor jsonColor(const QJsonValue &value, const QColor &fallback)
{
    const QJsonObject o = value.toObject();
    if (o.isEmpty())
        return fallback;
    const auto unit = [&o](const char *name) {
        return float(std::clamp(o.value(QLatin1String(name)).toDouble(1), 0.0, 1.0));
    };
    return QColor::fromRgbF(unit("r"), unit("g"), unit("b"), unit("a"));
}

struct PropSpec {
    const char *key;
    const char *label;
    double factor, step, from, to; // shown value = stored * factor
    const char *unit;
};

} // namespace

// The Mac's TimelineLayout.propSpecs, narrowed to what a reveal mode shows.
QVariantList ProjectController::propRows(const Track &track, const QString &mode) const
{
    bool camera = false, light = false, three = false;
    QList<const Clip *> clips;
    for (const Clip &c : m_view.clips) {
        if (c.trackId != track.id)
            continue;
        clips << &c;
        camera |= c.kind == QLatin1String("camera");
        light |= c.kind == QLatin1String("light");
        three |= c.kind == QLatin1String("model3D") || m_session.is3D(c.id);
    }
    static const QList<PropSpec> cameraSpecs{
        {"cam.posX", "Position X", 1, 2, -4000, 4000, " px"}, {"cam.posY", "Position Y", 1, 2, -4000, 4000, " px"},
        {"cam.posZ", "Position Z", 1, 4, -6000, 6000, " px"}, {"cam.fov", "Zoom / FOV", 1, .5, 10, 120, "°"},
        {"cam.rotX", "Rotation X", 1, .5, -360, 360, "°"}, {"cam.rotY", "Rotation Y", 1, .5, -360, 360, "°"},
        {"cam.rotZ", "Rotation Z", 1, .5, -360, 360, "°"}};
    static const QList<PropSpec> lightSpecs{
        {"light.posX", "Position X", 1, 2, -4000, 4000, " px"}, {"light.posY", "Position Y", 1, 2, -4000, 4000, " px"},
        {"light.posZ", "Position Z", 1, 4, -6000, 6000, " px"}, {"light.intensity", "Intensity", 1, 1, 0, 500, " %"}};
    static const QList<PropSpec> flat{
        {"x", "Position X", 100, .005, -2, 2, " %"}, {"y", "Position Y", 100, .005, -2, 2, " %"},
        {"scale", "Scale", 100, .01, .05, 8, " %"}, {"rotation", "Rotation", 1, .5, -720, 720, "°"},
        {"opacity", "Opacity", 100, .01, 0, 1, " %"}};
    static const QList<PropSpec> deep{
        {"x", "Position X", 100, .005, -2, 2, " %"}, {"y", "Position Y", 100, .005, -2, 2, " %"},
        {"posZ", "Position Z", 1, 3, -3000, 3000, " px"}, {"scale", "Scale", 100, .01, .05, 8, " %"},
        {"rotX", "Orientation X", 1, .5, -720, 720, "°"}, {"rotY", "Orientation Y", 1, .5, -720, 720, "°"},
        {"rotation", "Rotation Z", 1, .5, -720, 720, "°"}, {"opacity", "Opacity", 100, .01, 0, 1, " %"}};

    QVariantList out;
    for (const PropSpec &spec : camera ? cameraSpecs : light ? lightSpecs : three ? deep : flat) {
        const QString key = QLatin1String(spec.key);
        const bool position = key == "x" || key == "y" || key == "posZ" || key.contains(".pos");
        const bool rotation = key == "rotation" || key.startsWith("rot") || key.startsWith("cam.rot");
        if ((mode == "position" && !position) || (mode == "rotation" && !rotation)
            || (mode == "scale" && key != "scale") || (mode == "opacity" && key != "opacity"))
            continue;
        QVariantList keys;
        for (const Clip *clip : std::as_const(clips))
            for (const QJsonValue &k : m_session.keyframes(clip->id, key)) {
                const double local = k.toObject().value("t").toDouble();
                keys << QVariantMap{{"clip", clip->id}, {"local", local}, {"time", clip->start + local}};
            }
        if (mode == "keyframed" && keys.isEmpty())
            continue;
        out << QVariantMap{{"key", key}, {"label", QLatin1String(spec.label)}, {"factor", spec.factor},
                           {"step", spec.step}, {"from", spec.from}, {"to", spec.to},
                           {"unit", QString::fromUtf8(spec.unit)}, {"keys", keys}};
    }
    return out;
}

QStringList ProjectController::setReveal(const QString &mode, const QStringList &trackIds)
{
    QStringList shown;
    for (const Track &track : std::as_const(m_view.videoTracks)) {
        if (!trackIds.contains(track.id))
            continue;
        if (!mode.isEmpty() && !propRows(track, mode).isEmpty()) {
            m_reveal.insert(track.id, mode);
            shown << track.id;
        } else {
            m_reveal.remove(track.id);
        }
    }
    emit compositionChanged();
    return shown;
}

void ProjectController::toggleReveal(const QString &mode)
{
    QStringList ids, all;
    for (const Clip &c : std::as_const(m_view.clips))
        if (m_selection.contains(c.id))
            ids << c.trackId;
    for (const Track &track : std::as_const(m_view.videoTracks))
        all << track.id;
    ids.removeIf([&](const QString &id) { return !all.contains(id); });
    if (ids.isEmpty() && mode == QLatin1String("keyframed") && m_selection.isEmpty())
        ids = all;
    if (ids.isEmpty())
        return;
    bool any = false, same = true;
    for (const Track &track : std::as_const(m_view.videoTracks))
        if (ids.contains(track.id) && !propRows(track, mode).isEmpty()) {
            any = true;
            same &= m_reveal.value(track.id) == mode;
        }
    setReveal(any && same ? QString() : mode, ids);
}

void ProjectController::toggleTrackReveal(const QString &trackId)
{
    setReveal(m_reveal.contains(trackId) ? QString() : QStringLiteral("all"), {trackId});
}

QVariantMap ProjectController::propAt(const QString &trackId, const QString &key) const
{
    for (const Clip &c : m_view.clips) {
        if (c.trackId != trackId || m_playhead < c.start || m_playhead >= c.end())
            continue;
        const QJsonArray keys = m_session.keyframes(c.id, key);
        bool onKey = false, hasPrevious = false, hasNext = false;
        const double local = m_playhead - c.start;
        for (const QJsonValue &k : keys) {
            const double t = k.toObject().value("t").toDouble();
            if (std::abs(t - local) < 1.0 / 120)
                onKey = true;
            else if (t < local)
                hasPrevious = true;
            else
                hasNext = true;
        }
        return {{"clip", c.id}, {"value", m_session.trackValue(c.id, key, m_playhead)},
                {"onKey", onKey}, {"keyed", !keys.isEmpty()},
                {"hasPrevious", hasPrevious}, {"hasNext", hasNext}};
    }
    return {};
}

void ProjectController::setPropValue(const QString &clipId, const QString &key, double value)
{
    if (primary() != clipId)
        select(clipId, false);
    setClipValue(key, value);
}

void ProjectController::togglePropKey(const QString &clipId, const QString &key)
{
    if (primary() != clipId)
        select(clipId, false);
    toggleKey(key);
}

void ProjectController::movePropKey(const QString &clipId, const QString &key, double fromLocal, double toLocal)
{
    const Clip *c = clip(clipId);
    if (!c || !std::isfinite(fromLocal) || !std::isfinite(toLocal))
        return;
    const double start = c->start;
    m_drag.reset();
    m_session.commitGesture();
    m_session.moveKeyframe(clipId, key, start + fromLocal, start + std::clamp(toLocal, 0.0, c->duration));
    refresh();
}

QStringList ProjectController::fontFamilies() const
{
    static const QStringList families = qobject_cast<QGuiApplication *>(QCoreApplication::instance())
        ? QFontDatabase::families()
        : QStringList();
    return families;
}

QJsonObject ProjectController::applyColorMatch(const QStringList &ids,
    const std::optional<QString> &referenceClipId, const std::optional<QString> &referenceAssetId,
    const std::optional<QString> &referencePath, std::optional<double> at, double strength, bool sliders, QString &error)
{
    error.clear();
    const auto fail = [&error](const QString &message) {
        error = message;
        return QJsonObject{};
    };
    const Project &p = m_session.project();
    const auto clipOf = [&p](const QString &id) -> const Clip * {
        for (const Clip &c : p.clips)
            if (c.id == id)
                return &c;
        return nullptr;
    };
    const auto pictured = [](const Clip &c) { return c.kind == "video" || c.kind == "image"; };
    const auto frameOf = [](const MediaAsset &asset, double seconds) {
        if (asset.isOffline())
            return QImage();
        if (asset.kind == "image") {
            QImageReader reader(asset.resolvedPath);
            reader.setAutoTransform(true);
            return reader.read();
        }
        if (asset.kind != "video")
            return QImage();
        return mediaFrameAt(asset.resolvedPath, std::clamp(seconds, 0.0, std::max(0.0, asset.duration - 0.05)),
                            QSize(256, 256));
    };
    // The frame a clip shows at a timeline time (its middle by default).
    const auto clipSamples = [&](const Clip &c, std::optional<double> time) {
        const MediaAsset *asset = c.assetId ? p.asset(*c.assetId) : nullptr;
        if (!asset)
            return colormatch::Samples();
        const double t = std::clamp(time.value_or(c.start + c.duration / 2), c.start, c.end());
        const double file = c.raw.value("freeze").toBool() ? c.sourceStart : c.sourceStart + (t - c.start) * c.speed;
        return colormatch::samples(frameOf(*asset, file));
    };

    colormatch::Samples reference;
    QString referenceClip;
    if (const auto id = referenceClipId) {
        const Clip *c = clipOf(*id);
        if (!c)
            return fail(QStringLiteral("No clip with id %1.").arg(*id));
        if (!pictured(*c))
            return fail(QStringLiteral("%1 has no picture to match.").arg(p.clipName(*c)));
        referenceClip = *id;
        reference = colormatch::graded(clipSamples(*c, at), c->raw.value("grade").toObject());
    } else if (const auto id = referenceAssetId) {
        const MediaAsset *asset = p.asset(*id);
        if (!asset)
            return fail(QStringLiteral("No library item with id %1.").arg(*id));
        reference = colormatch::samples(frameOf(*asset, at.value_or(asset->duration / 2)));
    } else if (const auto path = referencePath) {
        if (!QFileInfo(*path).isFile())
            return fail(QStringLiteral("No file at %1.").arg(*path));
        QImageReader reader(*path);
        reader.setAutoTransform(true);
        reference = colormatch::samples(reader.read());
    } else {
        return fail(QStringLiteral("Give reference_clip_id, reference_asset_id or reference_path."));
    }
    if (reference.isEmpty())
        return fail(QStringLiteral("Couldn't read a frame of the reference."));

    const QString folder = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) + "/ColorMatch";
    const auto locked = [&p](const QString &trackId) {
        for (const Track &t : p.videoTracks)
            if (t.id == trackId)
                return t.locked;
        return false;
    };
    QHash<QString, QJsonObject> grades;
    QJsonArray matched;
    const auto round3 = [](double v) { return std::round(v * 1000) / 1000; };
    for (const QString &id : ids) {
        const Clip *c = clipOf(id);
        if (!c || !pictured(*c) || id == referenceClip || locked(c->trackId))
            continue;
        const colormatch::Samples source = clipSamples(*c, std::nullopt);
        if (source.isEmpty())
            continue;
        const QJsonObject base = c->raw.value("grade").toObject();
        const colormatch::Result result =
            sliders ? colormatch::solve(source, reference, base, strength)
                    : colormatch::solveFull(source, reference, base, strength, folder);
        if (!result.error.isEmpty())
            return fail(result.error);
        grades.insert(id, result.grade);
        QJsonObject row{{"clip_id", id},
                        {"look", result.grade.value("look").toString(QStringLiteral("none"))},
                        {"difference_before", round3(result.before)},
                        {"difference_after", round3(result.after)}};
        for (const char *key : {"exposure", "contrast", "saturation", "temperature", "tint"})
            row.insert(QLatin1String(key), round3(result.grade.value(QLatin1String(key)).toDouble()));
        for (const char *key : {"shadows", "midtones", "highlights"}) {
            const QJsonObject w = result.grade.value(QLatin1String(key)).toObject();
            row.insert(QLatin1String(key), QJsonArray{w.value("x").toDouble(), w.value("y").toDouble()});
        }
        matched.append(row);
    }
    if (grades.isEmpty())
        return fail(QStringLiteral("No video or photo clip to match (titles, solids and sound have no color, "
                                       "and locked tracks can't change)."));
    m_session.change(QStringLiteral("Color Match"), [&grades](Project &project) {
        bool changed = false;
        for (Clip &c : project.clips) {
            if (!grades.contains(c.id) || c.raw.value("grade").toObject() == grades.value(c.id))
                continue;
            if (grades.value(c.id).isEmpty())
                c.raw.remove("grade");
            else
                c.raw.insert("grade", grades.value(c.id));
            changed = true;
        }
        return changed;
    });
    endEdit();
    return QJsonObject{{"matched", matched}};
}

void ProjectController::matchColor(const QStringList &ids, const QString &clipId, const QUrl &picture)
{
    if (ids.isEmpty() || (clipId.isEmpty() && !picture.isLocalFile())) {
        setStatus(tr("Select footage and a reference picture or clip."), true);
        return;
    }
    if (m_session.inGesture())
        endEdit();
    QString error;
    applyColorMatch(ids, clipId.isEmpty() ? std::nullopt : std::optional<QString>(clipId), std::nullopt,
                    picture.isLocalFile() ? std::optional<QString>(picture.toLocalFile()) : std::nullopt,
                    std::nullopt, 1, false, error);
    setStatus(error.isEmpty() ? tr("Color match applied") : error, !error.isEmpty());
}

QVariantList ProjectController::rows() const
{
    const Project &project = m_session.project();
    QVariantList out;
    const auto row = [&](const Track &track, const QString &label) {
        const QString mode = m_reveal.value(track.id);
        const QVariantList props = mode.isEmpty() ? QVariantList() : propRows(track, mode);
        QVariantList items;
        for (const Clip &c : m_view.clips) {
            if (c.trackId != track.id)
                continue;
            const bool title = c.kind == QLatin1String("text") || c.kind == QLatin1String("solid") || c.precompId;
            items << QVariantMap{
                {"id", c.id},
                {"name", project.clipName(c)},
                {"start", c.start},
                {"duration", c.duration},
                {"precompId", c.precompId.value_or(QString())},
                {"assetId", c.assetId.value_or(QString())}, {"sourceStart", c.sourceStart}, {"reversed", moga::timeline::isReversed(c)}, {"speed", c.speed},
                {"keys", keyTimes(c)},
                {"blend", c.raw.value("blend").toString("normal")},
                {"motionBlur", c.raw.value("motionBlur").toBool()},
                {"canMotionBlur", c.kind == QLatin1String("video") || c.kind == QLatin1String("image")
                                      || c.kind == QLatin1String("solid") || c.kind == QLatin1String("text")},
                {"is3D", m_session.is3D(c.id)},
                {"parentId", m_session.parentOf(c.id)},
                {"parentName", [&] { const QString pid = m_session.parentOf(c.id);
                                     for (const Clip &o : m_view.clips) if (o.id == pid) return project.clipName(o);
                                     return QString(); }()},
                {"parentCandidates", [&] { QVariantList l; for (const QString &id : m_session.parentCandidates(c.id))
                                               for (const Clip &o : m_view.clips) if (o.id == id)
                                                   l << QVariantMap{{"id", id}, {"name", project.clipName(o)}};
                                           return l; }()},
                {"visual", c.kind != QLatin1String("audio") && c.kind != QLatin1String("camera") && c.kind != QLatin1String("light")},
                {"kind", c.kind == QLatin1String("audio") ? QStringLiteral("audio")
                         : title                          ? QStringLiteral("title")
                                                          : QStringLiteral("video")},
                {"transition", c.transitionIn ? std::min(c.transitionIn->duration, c.duration) : 0.0},
                {"fadeIn", c.fadeIn},
                {"fadeOut", c.fadeOut},
                {"gain", c.gainDB},
                {"dip", c.transitionIn && c.transitionIn->kind == QLatin1String("dipToBlack")}};
            if (c.transitionIn) {
                if (const auto span = m_session.transitionSpan(c.id)) {
                    QVariantMap item = items.last().toMap();
                    item.insert("spanFrom", span->first);
                    item.insert("spanTo", span->second);
                    items.last() = item;
                }
            }
        }
        out << QVariantMap{{"props", props}, {"id", track.id},
                           {"kind", track.kind},
                           {"label", label},
                           {"hidden", track.hidden},
                           {"duckUnder", track.duckUnder.value_or(QString())},
                           {"duckDB", track.duckDB},
                           {"muted", track.muted},
                           {"gainDB", track.gainDB},
                           {"solo", track.solo},
                           {"locked", track.locked},
                           {"clips", items}};
    };
    // Top of the stack first: the highest video track, then A1 downwards.
    for (qsizetype i = m_view.videoTracks.size() - 1; i >= 0; --i)
        row(m_view.videoTracks.at(i), QStringLiteral("V%1").arg(i + 1));
    for (qsizetype i = 0; i < m_view.audioTracks.size(); ++i)
        row(m_view.audioTracks.at(i), QStringLiteral("A%1").arg(i + 1));
    return out;
}

QVariantList ProjectController::markers() const
{
    QVariantList out;
    if (m_view.markers)
        for (const Marker &m : *m_view.markers)
            out << QVariantMap{{"id", m.id}, {"time", m.time}, {"name", m.name}, {"tint", m.tint}};
    return out;
}

QSizeF ProjectController::fitSize(const Clip &c) const
{
    const MediaAsset *footage = c.assetId ? asset(*c.assetId) : nullptr;
    if (!footage || footage->width <= 0 || footage->height <= 0 || m_view.width <= 0 || m_view.height <= 0)
        return {1, 1};
    const double own = double(footage->width) / footage->height, frame = double(m_view.width) / m_view.height;
    return own > frame ? QSizeF(1, frame / own) : QSizeF(own / frame, 1);
}

namespace {

// Stylize.presets of the Mac: vignette, grain, aberration, pixelate, glitch, mirror.
struct StylizePreset {
    const char *name;
    double values[5];
    const char *mirror;
};
constexpr StylizePreset kStylizePresets[] = {
    {"VHS", {20, 35, 35, 0, 15}, "none"},       {"Old film", {55, 60, 0, 0, 0}, "none"},
    {"Camcorder", {35, 25, 20, 0, 0}, "none"},  {"Glitch", {0, 0, 50, 0, 70}, "none"},
    {"Retro pixels", {25, 0, 0, 40, 0}, "none"}, {"Mirror", {20, 0, 0, 0, 0}, "left"},
};
constexpr const char *kStylizeFields[] = {"vignette", "grain", "aberration", "pixelate", "glitch"};

QString presetOf(const QJsonObject &stylize)
{
    for (const StylizePreset &preset : kStylizePresets) {
        bool same = !stylize.isEmpty()
            && stylize.value("mirror").toString(QStringLiteral("none")) == QLatin1String(preset.mirror);
        for (int i = 0; same && i < 5; ++i)
            same = stylize.value(QLatin1String(kStylizeFields[i])).toDouble() == preset.values[i];
        if (same)
            return QString::fromLatin1(preset.name);
    }
    return {};
}

} // namespace

QVariantMap ProjectController::selected() const
{
    const Clip *c = clip(primary());
    if (!c)
        return {};
    const auto value = [&](ClipProperty property) {
        return m_session.clipProperty(c->id, property, m_playhead);
    };
    const Clip *sound = c;
    if (c->kind != QLatin1String("audio") && c->linkId)
        for (const Clip &other : m_view.clips)
            if (other.linkId == c->linkId && other.kind == QLatin1String("audio"))
                sound = &other;

    QVariantMap map{{"id", c->id},
                    {"name", m_session.project().clipName(*c)},
                    {"kind", c->precompId ? QStringLiteral("precomp") : c->kind},
                    {"precompId", c->precompId.value_or(QString())},
                    {"start", timecode(c->start)},
                    {"duration", timecode(c->duration)},
                    {"visual", isVisual(*c)},
                    {"hasSound", sound->kind == QLatin1String("audio")},
                    {"soundId", sound->id},
                    {"retimable", timeline::playsSource(*c)},
                    {"isText", c->kind == QLatin1String("text")},
                    {"isSolid", c->kind == QLatin1String("solid") && !c->precompId},
                    {"fadeInCurve", c->raw.value("fadeInCurve").toString("linear")},
                    {"fadeOutCurve", c->raw.value("fadeOutCurve").toString("linear")},
                    {"fadeIn", c->fadeIn},
                    {"fadeOut", c->fadeOut},
                    {"gain", sound->gainDB},
                    {"speed", c->speed},
                    {"text", c->text()},
                    {"transitionKind", c->transitionIn ? c->transitionIn->kind : QString()},
                    {"transitionDuration", c->transitionIn ? c->transitionIn->duration : 0.5}};
    // The speed ramp as fractions of the clip's footage, ready for the inspector's graph.
    if (timeline::playsSource(*c)) {
        const QJsonObject shape = c->raw.value(QLatin1String("ramp")).toObject();
        map.insert("ramped", !shape.isEmpty());
        if (!shape.isEmpty()) {
            const double s0 = c->sourceStart;
            const double footage = std::max(1e-9, timeline::sourceTime(*c, c->end()) - s0);
            map.insert("ramp", QVariantMap{{"p1", std::clamp((shape.value("inFrom").toDouble() - s0) / footage, 0.0, 1.0)},
                                           {"p2", std::clamp((shape.value("inTo").toDouble() - s0) / footage, 0.0, 1.0)},
                                           {"p3", std::clamp((shape.value("outFrom").toDouble() - s0) / footage, 0.0, 1.0)},
                                           {"p4", std::clamp((shape.value("outTo").toDouble() - s0) / footage, 0.0, 1.0)},
                                           {"startSpeed", shape.value("startSpeed").toDouble()},
                                           {"endSpeed", shape.value("endSpeed").toDouble()},
                                           {"mid", c->speed}});
        }
    }
    if (c->kind == QLatin1String("video") || c->kind == QLatin1String("image")) {
        // The frame Levels' histogram is of: the clip's file at the playhead, or its middle.
        const moga::MediaAsset *asset = c->assetId ? m_session.project().asset(*c->assetId) : nullptr;
        if (asset && !asset->resolvedPath.isEmpty()) {
            const double at = m_playhead >= c->start && m_playhead < c->end() ? m_playhead : (c->start + c->end()) / 2;
            map.insert("histogramUrl", QUrl::fromLocalFile(asset->resolvedPath));
            map.insert("histogramTime", c->kind == QLatin1String("image") ? -1.0 : std::max(0.0, timeline::sourceTime(*c, at)));
        }
    }
    // The track matte, with the clips earlier video tracks offer to cut with.
    if (isVisual(*c)) {
        if (c->raw.value(QLatin1String("particles")).isObject())
            map.insert("particles", c->raw.value(QLatin1String("particles")).toObject().toVariantMap());
        QVariantList candidates;
        const qsizetype mine = [this, &c] {
            for (qsizetype i = 0; i < m_view.videoTracks.size(); ++i)
                if (m_view.videoTracks.at(i).id == c->trackId)
                    return i;
            return qsizetype(-1);
        }();
        for (qsizetype i = 0; i < m_view.videoTracks.size() && i < mine; ++i)
            for (const Clip &other : m_view.clips)
                if (other.trackId == m_view.videoTracks.at(i).id && other.kind != QLatin1String("audio")
                    && other.kind != QLatin1String("text"))
                    candidates << QVariantMap{{"id", other.id},
                                              {"name", m_session.project().clipName(other)}};
        map.insert("matteCandidates", candidates);
        const QString matteRef = c->raw.value(QLatin1String("matteClipID")).toString();
        if (!matteRef.isEmpty()) {
            const Clip *other = nullptr;
            for (const Clip &seek : m_view.clips)
                if (seek.id == matteRef)
                    other = &seek;
            map.insert("matte", QVariantMap{{"id", matteRef},
                                            {"name", other ? m_session.project().clipName(*other) : QString()},
                                            {"mode", c->raw.value(QLatin1String("matteMode")).toString(QStringLiteral("alpha"))}});
        }
    }
    if (isVisual(*c)) {
        map.insert("footage", c->kind == "video" || c->kind == "image" || c->precompId.has_value());
        for (auto it = moga::adjust::schema().begin(); it != moga::adjust::schema().end(); ++it)
            map.insert(it.key(), c->raw.value(it.key()).toObject().toVariantMap());
        for (const auto &track : moga::adjust::tracks().keys())
            map.insert(track,m_session.trackValue(c->id,track,m_playhead));
        {
            // Zoom and X/Y moves, with the plain (not keyframed) Scale, X and Y they go to.
            const QJsonObject t = c->raw.value("transform").toObject();
            const double scale = moga::moves::scaleOf(t);
            for (const char *which : {"zoom", "xMove", "yMove"})
                if (t.value(QLatin1String(which)).isObject())
                    map.insert(QLatin1String(which), t.value(QLatin1String(which)).toObject().toVariantMap());
            map.insert("moveScale", scale);
            map.insert("moveX", moga::moves::clampedAxis(scale, t.value("x").toDouble()));
            map.insert("moveY", moga::moves::clampedAxis(scale, t.value("y").toDouble()));
            map.insert("moveReach", moga::moves::axisReach(scale));
            map.insert("startTime", c->start);
            map.insert("length", c->duration);
            const QJsonObject levels = c->raw.value("levels").toObject();
            const double black = levels.value("black").toDouble(0), white = levels.value("white").toDouble(255);
            map.insert("levelsMid", black + (white - black) * std::pow(0.5, levels.value("midtones").toDouble(1)));
            map.insert("stylizePreset", presetOf(c->raw.value("stylize").toObject()));
        }
        map.insert("blend", c->raw.value("blend").toString("normal"));
        map.insert("blendModes", moga::EditSession::blendModes());
        map.insert("motionBlur", c->raw.value("motionBlur").toBool());
        map.insert("canMotionBlur", c->kind == QLatin1String("video") || c->kind == QLatin1String("image")
                                        || c->kind == QLatin1String("solid") || c->kind == QLatin1String("text"));
        map.insert("vectorMasks", c->raw.value("vectorMasks").toArray().toVariantList());
        map.insert("opacity", value(ClipProperty::Opacity));
        map.insert("scale", value(ClipProperty::Scale));
        map.insert("x", value(ClipProperty::X));
        map.insert("y", value(ClipProperty::Y));
        map.insert("rotation", value(ClipProperty::Rotation));
        map.insert("anchorX", value(ClipProperty::AnchorX));
        map.insert("anchorY", value(ClipProperty::AnchorY));
        map.insert("canAnchor", c->kind == QLatin1String("video") || c->kind == QLatin1String("image")
                                    || c->kind == QLatin1String("solid") || c->kind == QLatin1String("model3D"));
        map.insert("frameW", m_view.width);
        map.insert("frameH", m_view.height);
        // The layer at scale 1, as fractions of the frame: footage is fitted inside it, the rest fills it.
        const QSizeF fit = fitSize(*c);
        map.insert("fitW", fit.width());
        map.insert("fitH", fit.height());
        // Where the renderer really puts the layer (offsets clamped when zoomed in, anchor, keys): the viewer's
        // box is drawn from these, so it sits on the picture whatever the clip's anchor.
        const viewer::Layer placed = viewer::layerAt(*c, std::clamp(m_playhead - c->start, 0.0, c->duration));
        const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
        const QPointF mid = viewer::center(placed, canvas);
        map.insert("viewScale", placed.scale);
        map.insert("viewRotation", placed.rotation);
        map.insert("boxCx", mid.x() / canvas.width());
        map.insert("boxCy", mid.y() / canvas.height());
        map.insert("is3D", m_session.is3D(c->id));
        for (const char *field : {"posZ", "rotX", "rotY", "anchorZ", "extrusionDepth"})
            map.insert(QLatin1String(field), m_session.layer3DValue(c->id, QLatin1String(field), m_playhead));
        map.insert("acceptsLights", c->raw.value("layer3D").toObject().value("acceptsLights").toBool(true));
    }
    if (c->kind == QLatin1String("camera") || c->kind == QLatin1String("light")) {
        const bool camera = c->kind == QLatin1String("camera");
        map.insert("rig", c->kind);
        const QJsonObject rig = c->raw.value(camera ? "camera3D" : "light3D").toObject();
        map.insert("rigData", rig.toVariantMap());
        for (const QString &track : animatableTracks(*c))
            map.insert(track, m_session.trackValue(c->id, track, m_playhead));
        if (camera)
            map.insert("lensMm", 540.0 / std::tan(std::clamp(rig.value("fov").toDouble(50), 5.0, 160.0) * 0.5
                                                    * 3.14159265358979323846 / 180) * 36.0 / 1920.0);
    }
    if (isVisual(*c) || c->kind == QLatin1String("camera") || c->kind == QLatin1String("light")) {
        const double local = std::clamp(m_playhead - c->start, 0.0, c->duration);
        QVariantMap animation;
        for (const QString &track : animatableTracks(*c)) {
            const QJsonArray keys = m_session.keyframes(c->id, track);
            bool onKey = false, hasPrevious = false, hasNext = false;
            QString ease;
            for (const QJsonValue &k : keys) {
                const double t = k.toObject().value("t").toDouble();
                if (std::abs(t - local) < 1.0 / 120) {
                    onKey = true;
                    ease = k.toObject().value("ease").toString(QStringLiteral("easeInOut"));
                } else if (t < local) {
                    hasPrevious = true;
                } else {
                    hasNext = true;
                }
            }
            animation.insert(track, QVariantMap{{"animated", !keys.isEmpty()},
                                                {"onKey", onKey},
                                                {"ease", ease},
                                                {"hasPrevious", hasPrevious},
                                                {"hasNext", hasNext}});
        }
        map.insert("animation", animation);
        QVariantList stack;
        for (const auto &item:c->raw.value("fx").toArray()) {
            const auto obj=item.toObject();
            const auto id=obj.value("id").toString().toUpper(),kind=obj.value("kind").toString();
            const auto *def=fx::find(kind);
            QVariantList params;
            if (def) for (const auto &p:def->params) {
                const auto key="fx."+id+"."+p.key;
                params.append(QVariantMap{{"key",key},{"label",p.label},{"low",p.low},{"high",p.high}});
                map.insert(key,m_session.trackValue(c->id,key,m_playhead));
            }
            stack.append(QVariantMap{{"uid",id},{"label",def ? def->name : kind},
                {"enabled",obj.value("on").toBool(true)},{"params",params}});
        }
        for (const auto &key:animatableTracks(*c))
            if (key.startsWith("stylize.")) map.insert(key,m_session.trackValue(c->id,key,m_playhead));
        map.insert("effects",stack);
    }
    if (c->kind == QLatin1String("text")) {
        const QJsonObject style = c->raw.value("text").toObject();
        const QJsonObject outline = style.value("outline").toObject();
        const QJsonObject shadow = style.value("shadow").toObject();
        if (style.value("animation").isObject())
            map.insert("titleAnimation", style.value("animation").toObject().toVariantMap());
        map.insert("fontName", style.value("fontName").toString());
        map.insert("bold", style.value("bold").toBool(true));
        map.insert("textSize", style.value("size").toDouble(110));
        map.insert("textColor", jsonColor(style.value("color"), Qt::white));
        map.insert("outlineOn", !outline.isEmpty() && outline.value("on").toBool(true));
        map.insert("outlineColor", jsonColor(outline.value("color"), Qt::black));
        map.insert("outlineWidth", outline.value("width").toDouble(6));
        map.insert("shadowOn", !shadow.isEmpty() && shadow.value("on").toBool(true));
        map.insert("shadowColor", jsonColor(shadow.value("color"), Qt::black));
        map.insert("shadowOpacity", shadow.value("opacity").toDouble(0.6));
        map.insert("shadowBlur", shadow.value("blur").toDouble(14));
        map.insert("shadowDistance", shadow.value("distance").toDouble(5));
    }
    if (c->raw.value("particles").isObject())
        map.insert("particleEndColor", jsonColor(c->raw.value("particles").toObject().value("endColor"), Qt::white));
    if (c->kind == QLatin1String("video") && !c->precompId) {
        map.insert("trackable", true);
        const QJsonObject t = c->raw.value("track").toObject();
        if (!t.isEmpty())
            map.insert("track", QVariantMap{{"x", t.value("x").toDouble(.5)},
                                            {"y", t.value("y").toDouble(.5)},
                                            {"size", t.value("size").toDouble(.12)},
                                            {"planar", t.value("planar").toBool()},
                                            {"samples", int(t.value("samples").toArray().size())},
                                            {"anchor", t.value("anchor").toDouble()}});
        if (!t.isEmpty()) {
            // Where the target shows in the viewer: on what was tracked at the playhead, until the clip's own
            // Position carries that movement (Stabilize).
            const double u = std::clamp(m_playhead - c->start, 0.0, c->duration);
            double tx = t.value("x").toDouble(.5), ty = t.value("y").toDouble(.5);
            const QJsonArray samples = t.value("samples").toArray();
            if (samples.size() >= 2 && m_session.keyframes(c->id, "x").isEmpty()
                && m_session.keyframes(c->id, "y").isEmpty()) {
                QJsonObject a = samples.first().toObject(), b = a;
                for (const QJsonValue &v : samples) {
                    b = v.toObject();
                    if (b.value("t").toDouble() >= u)
                        break;
                    a = b;
                }
                const double span = b.value("t").toDouble() - a.value("t").toDouble();
                const double f = span > 1e-9 ? std::clamp((u - a.value("t").toDouble()) / span, 0.0, 1.0) : 1.0;
                tx += a.value("dx").toDouble() * (1 - f) + b.value("dx").toDouble() * f;
                ty += a.value("dy").toDouble() * (1 - f) + b.value("dy").toDouble() * f;
            }
            const QSizeF fit = fitSize(*c), canvas(std::max(1, m_view.width), std::max(1, m_view.height));
            const viewer::Layer placed = viewer::layerAt(*c, u);
            const QPointF at = viewer::placement(placed, canvas)
                                   .map(QPointF((0.5 + (tx - 0.5) * fit.width()) * canvas.width(),
                                                (0.5 + (ty - 0.5) * fit.height()) * canvas.height()));
            map.insert("trackView", QVariantMap{{"x", at.x() / canvas.width()},
                                                {"y", at.y() / canvas.height()},
                                                {"side", t.value("size").toDouble(.12) * fit.height() * placed.scale}});
        }
        QVariantList targets;
        for (const Clip &other : m_view.clips)
            if (other.id != c->id && other.kind != QLatin1String("audio") && other.kind != QLatin1String("camera")
                && other.kind != QLatin1String("light") && other.start < c->end() && other.end() > c->start)
                targets << QVariantMap{{"id", other.id}, {"name", m_session.project().clipName(other)}};
        map.insert("trackTargets", targets);
    }
    if (c->raw.value("shape").isObject()) {
        const auto spec = c->raw.value("shape").toObject();
        map.insert("shape",spec.toVariantMap());
        map.insert("shapeStroke",jsonColor(spec.value("outlineColor"),Qt::white));
    }
    if (const auto g = FrameRenderer::gizmo(m_view, c->id, m_playhead, &m_inspect)) {
        const auto point = [](QPointF p) { return QVariantList{p.x(), p.y()}; };
        QVariantMap gizmo{{"o", point(g->origin)}, {"x", point(g->x)}, {"y", point(g->y)}, {"threeD", g->threeD}};
        if (g->threeD)
            gizmo.insert("z", point(g->z));
        if (c->kind == QLatin1String("light"))
            gizmo.insert("light", QVariantList{g->position[0], g->position[1], g->position[2]});
        map.insert("gizmo", gizmo);
    }
    const QVariantList rgba = value(ClipProperty::Color).toList();
    if (rgba.size() == 4)
        map.insert("color", QColor::fromRgbF(float(std::clamp(rgba[0].toDouble(), 0.0, 1.0)),
                                             float(std::clamp(rgba[1].toDouble(), 0.0, 1.0)),
                                             float(std::clamp(rgba[2].toDouble(), 0.0, 1.0)),
                                             float(std::clamp(rgba[3].toDouble(), 0.0, 1.0))));
    return map;
}

void ProjectController::setPlayhead(double seconds)
{
    if (!std::isfinite(seconds))
        return;
    const double frame = std::round(std::clamp(seconds, 0.0, m_view.duration()) * m_view.fps) / m_view.fps;
    if (frame == m_playhead)
        return;
    m_playhead = frame;
    if (m_player.isPlaying())
        m_player.play(m_playhead, m_player.rate());
    else if (pref(QStringLiteral("timeline.audioScrub"), false).toBool())
        m_player.scrub(m_playhead);
    emit playheadChanged();
    emit selectedChanged();
    requestFrame();
}

void ProjectController::setPreviewDivisor(int divisor)
{
    if ((divisor != 1 && divisor != 2 && divisor != 3 && divisor != 4) || divisor == m_divisor)
        return;
    m_divisor = divisor;
    if (m_prefsPersist)
        QSettings().setValue(QStringLiteral("prefs/previewDivisor"), divisor);
    emit previewDivisorChanged();
    requestFrame();
}

void ProjectController::setSnapping(bool on)
{
    if (on == m_snapping)
        return;
    m_snapping = on;
    if (m_prefsPersist)
        QSettings().setValue(QStringLiteral("prefs/snapping"), on);
    emit snappingChanged();
}

// ---------------------------------------------------------------------------------------------
// Media and clips

namespace {
std::optional<MediaAsset> mediaAtPath(MediaAsset asset, const QString &path)
{
    const auto info = probeMedia(path, nullptr);
    if (!info || info->kind != asset.kind)
        return std::nullopt;
    if (path != asset.path)
        asset.relativePath.reset();
    asset.path = path;
    asset.resolvedPath = path;
    asset.duration = info->duration;
    asset.width = info->width;
    asset.height = info->height;
    asset.fps = info->fps;
    asset.hasAudio = info->hasAudio;
    return asset;
}

QString folderPath(const QString &path)
{
    return QDir::cleanPath(QDir::fromNativeSeparators(path));
}

bool folderMatches(const QString &a, const QString &b)
{
    return folderPath(a).compare(folderPath(b), Qt::CaseInsensitive) == 0;
}

bool folderContains(const QString &folder, const QString &path)
{
    if (folder.isEmpty() || path.isEmpty())
        return false;
    QString root = folderPath(folder);
    if (!root.endsWith('/'))
        root += '/';
    return folderPath(path).startsWith(root, Qt::CaseInsensitive);
}

QString linkedFolderPath(const QJsonObject &folder, const QString &projectFile)
{
    const auto saved = folder.value("path").toString();
    const auto relative = folder.value("relativePath").toString();
    if (!projectFile.isEmpty() && !relative.isEmpty()) {
        const QString candidate = QFileInfo(projectFile).absoluteDir().absoluteFilePath(relative);
        if (QFileInfo(candidate).isDir() || !QFileInfo(saved).isDir())
            return folderPath(candidate);
    }
    return folderPath(saved);
}
} // namespace

QVariantList ProjectController::linkedFolders() const
{
    QVariantList result;
    for (const auto &value : m_session.project().raw.value("folders").toArray()) {
        const auto folder = value.toObject();
        if (folder.value("path").toString().isEmpty())
            continue;
        const auto path = linkedFolderPath(folder, m_session.filePath());
        const QFileInfo file(path);
        result.append(QVariantMap{{"id", folder.value("id").toString()}, {"path", path},
                                  {"name", file.fileName().isEmpty() ? path : file.fileName()},
                                  {"missing", !file.isDir()}});
    }
    return result;
}

QString ProjectController::mediaFolderFor(const MediaAsset &asset) const
{
    QString result;
    for (const auto &value : m_session.project().raw.value("folders").toArray()) {
        const auto folder = value.toObject();
        const QString saved = folder.value("path").toString();
        if (saved.isEmpty())
            continue;
        const QString path = linkedFolderPath(folder, m_session.filePath());
        if (path.size() > result.size() &&
            (folderContains(path, asset.resolvedPath) || folderContains(saved, asset.path)))
            result = path;
    }
    return result;
}

QString ProjectController::mediaSubfolderFor(const MediaAsset &asset) const
{
    const QString root = mediaFolderFor(asset);
    if (root.isEmpty())
        return QString();
    QString prefix = folderPath(root);
    if (!prefix.endsWith('/'))
        prefix += '/';
    const QString file = folderPath(!asset.resolvedPath.isEmpty() ? asset.resolvedPath : asset.path);
    if (!file.startsWith(prefix, Qt::CaseInsensitive))
        return QString();
    const QString relative = file.mid(prefix.size());
    const qsizetype slash = relative.lastIndexOf('/');
    return slash < 0 ? QString() : relative.left(slash);
}

QVariantList ProjectController::mediaSubfolders(const QString &rootPath) const
{
    const QString root = folderPath(rootPath);
    QHash<QString, int> counts; // relative directory -> files in it and in the folders inside it
    for (const MediaAsset &asset : m_session.project().assets) {
        if (!folderMatches(root, mediaFolderFor(asset)))
            continue;
        const QString rel = mediaSubfolderFor(asset);
        if (rel.isEmpty())
            continue;
        const QStringList parts = rel.split('/');
        for (int i = 1; i <= parts.size(); ++i)
            counts[parts.mid(0, i).join('/')]++;
    }
    QStringList keys = counts.keys();
    std::sort(keys.begin(), keys.end(), [](const QString &a, const QString &b) {
        return a.compare(b, Qt::CaseInsensitive) < 0;
    });
    QVariantList out;
    for (const QString &rel : keys)
        out.append(QVariantMap{{"rel", rel}, {"name", rel.section('/', -1)},
                               {"depth", int(rel.count('/'))}, {"count", counts.value(rel)}});
    return out;
}

namespace {

// A cheap signature of a folder and its subfolders (names, sizes, mtimes; up to 512 folders), enough
// to notice a new, renamed or removed file without keeping any handle open on Windows.
QString folderSignature(const QString &root)
{
    QStringList parts;
    const QFileInfo rootInfo(root);
    if (!rootInfo.exists() || !rootInfo.isDir()) {
        parts << QStringLiteral("missing");
        return parts.join(QLatin1Char('\n'));
    }
    QList<QString> stack{root};
    int budget = 512;
    while (!stack.isEmpty() && budget-- > 0) {
        const QString dir = stack.takeLast();
        parts << dir;
        const QFileInfoList entries = QDir(dir).entryInfoList(
            QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden | QDir::System, QDir::Name);
        for (const QFileInfo &e : entries) {
            parts << QStringLiteral("%1|%2|%3|%4")
                         .arg(e.fileName())
                         .arg(e.size())
                         .arg(e.lastModified().toMSecsSinceEpoch())
                         .arg(e.isDir() ? QLatin1String("d") : QLatin1String("f"));
            if (e.isDir() && !e.isSymLink())
                stack << e.absoluteFilePath();
        }
    }
    return parts.join(QLatin1Char('\n'));
}

} // namespace

void ProjectController::updateFolderWatch()
{
    // After a reload (or any refresh) the current linked folders are the new baseline.
    QHash<QString, QString> fresh;
    for (const QVariant &entry : linkedFolders()) {
        const QVariantMap folder = entry.toMap();
        if (folder.value("missing").toBool())
            continue;
        const QString original = folder.value("path").toString();
        if (!original.isEmpty())
            fresh.insert(original, folderSignature(original));
    }
    m_folderSig = fresh;
}

void ProjectController::pollFolderWatch()
{
    if (exporting())
        return;
    bool changed = false;
    QSet<QString> alive;
    for (const QVariant &entry : linkedFolders()) {
        const QVariantMap folder = entry.toMap();
        if (folder.value("missing").toBool())
            continue;
        const QString original = folder.value("path").toString();
        if (original.isEmpty())
            continue;
        alive.insert(original);
        const QString sig = folderSignature(original);
        const auto it = m_folderSig.constFind(original);
        if (it == m_folderSig.constEnd()) {
            // A linked folder the baseline did not know (e.g. a subfolder appeared in the menu): keep it.
            m_folderSig.insert(original, sig);
        } else if (it.value() != sig) {
            m_folderSig.insert(original, sig);
            m_folderDirty.insert(original);
            changed = true;
        }
    }
    // Forget folders that are no longer linked.
    for (auto it = m_folderSig.begin(); it != m_folderSig.end();) {
        if (!alive.contains(it.key()))
            it = m_folderSig.erase(it);
        else
            ++it;
    }
    if (changed)
        m_folderDebounce.start();
}

bool ProjectController::linkFolder(const QUrl &folder)
{
    const QFileInfo file(folder.toLocalFile());
    if (!folder.isLocalFile() || !file.isDir()) {
        setStatus(tr("Choose an existing folder to link."), true);
        return false;
    }
    const auto path = folderPath(file.absoluteFilePath());
    for (const auto &entry : linkedFolders())
        if (folderMatches(entry.toMap().value("path").toString(), path))
            return reloadFolder(path);
    auto folders = m_session.project().raw.value("folders").toArray();
    folders.append(QJsonObject{{"id", QUuid::createUuid().toString(QUuid::WithoutBraces).toUpper()},
                               {"path", path}});
    m_session.setLinkedFolders(folders);
    return reloadFolder(path);
}

bool ProjectController::reloadFolder(const QString &path)
{
    for (const auto &entry : linkedFolders()) {
        const auto folder = entry.toMap();
        const auto root = folder.value("path").toString();
        if (!folderMatches(root, path))
            continue;
        if (folder.value("missing").toBool()) {
            const auto assets = m_session.project().assets;
            for (auto asset : assets) {
                if (!asset.isOffline() && folderMatches(mediaFolderFor(asset), root)) {
                    asset.resolvedPath.clear();
                    m_session.updateAsset(asset);
                }
            }
            refresh();
            setStatus(tr("The linked folder is offline. Relink it to find its media."), true);
            return false;
        }
        static const QStringList extensions{
            "*.mp4", "*.mov", "*.mkv", "*.avi", "*.webm", "*.m4v", "*.mts", "*.mxf", "*.mpg", "*.mpeg",
            "*.wav", "*.mp3", "*.m4a", "*.aac", "*.flac", "*.ogg", "*.aif", "*.aiff", "*.opus",
            "*.png", "*.jpg", "*.jpeg", "*.webp", "*.tif", "*.tiff", "*.bmp", "*.heic", "*.gif", "*.exr"};
        QList<QUrl> files;
        QDirIterator it(root, extensions, QDir::Files | QDir::NoSymLinks, QDirIterator::Subdirectories);
        while (it.hasNext() && files.size() < 5000)
            files.append(QUrl::fromLocalFile(it.next()));
        const auto assets = m_session.project().assets;
        for (auto asset : assets) {
            if (!folderMatches(mediaFolderFor(asset), root))
                continue;
            const QString candidate = asset.resolvedPath.isEmpty() ? asset.path : asset.resolvedPath;
            if (!QFileInfo(candidate).isFile()) {
                if (!asset.isOffline()) {
                    asset.resolvedPath.clear();
                    m_session.updateAsset(asset);
                }
            } else if (const auto loaded = mediaAtPath(asset, candidate)) {
                m_session.updateAsset(*loaded);
            }
        }
        importUrls(files);
        if (it.hasNext())
            setStatus(tr("Folder scan stopped after 5000 media files."), true);
        return true;
    }
    setStatus(tr("The linked folder could not be found."), true);
    return false;
}

bool ProjectController::removeFolder(const QString &path)
{
    auto folders = m_session.project().raw.value("folders").toArray();
    for (qsizetype i = 0; i < folders.size(); ++i) {
        if (!folderMatches(linkedFolderPath(folders.at(i).toObject(), m_session.filePath()), path))
            continue;
        folders.removeAt(i);
        m_session.setLinkedFolders(folders);
        refresh();
        return true;
    }
    setStatus(tr("The linked folder could not be found."), true);
    return false;
}

bool ProjectController::relinkFolder(const QString &path, const QUrl &destination)
{
    const QFileInfo file(destination.toLocalFile());
    if (!destination.isLocalFile() || !file.isDir()) {
        setStatus(tr("Choose an existing replacement folder."), true);
        return false;
    }
    const QString replacement = folderPath(file.absoluteFilePath());
    for (const auto &entry : linkedFolders())
        if (folderMatches(entry.toMap().value("path").toString(), replacement) && !folderMatches(path, replacement)) {
            setStatus(tr("The replacement folder is already linked."), true);
            return false;
        }
    auto folders = m_session.project().raw.value("folders").toArray();
    for (qsizetype i = 0; i < folders.size(); ++i) {
        auto folder = folders.at(i).toObject();
        if (!folderMatches(linkedFolderPath(folder, m_session.filePath()), path))
            continue;
        const QString saved = folder.value("path").toString();
        const auto assets = m_session.project().assets;
        for (auto asset : assets) {
            if (!folderMatches(mediaFolderFor(asset), path))
                continue;
            const auto source = folderContains(saved, asset.path) ? asset.path : asset.resolvedPath;
            const auto root = folderContains(saved, asset.path) ? saved : path;
            if (!folderContains(root, source))
                continue;
            const auto suffix = folderPath(source).mid(folderPath(root).size()).split('/', Qt::SkipEmptyParts).join('/');
            const QString newFile = QDir(replacement).filePath(suffix);
            if (QFileInfo(newFile).isFile()) {
                if (const auto loaded = mediaAtPath(asset, newFile)) {
                    m_session.updateAsset(*loaded);
                    continue;
                }
            }
            asset.path = newFile;
            asset.relativePath.reset();
            asset.resolvedPath.clear();
            m_session.updateAsset(asset);
        }
        folder["path"] = replacement;
        folder.remove("relativePath");
        folders.replace(i, folder);
        m_session.setLinkedFolders(folders);
        return reloadFolder(replacement);
    }
    setStatus(tr("The linked folder could not be found."), true);
    return false;
}

void ProjectController::importUrls(const QList<QUrl> &urls)
{
    int added = 0;
    int folders = 0;
    QStringList failed;
    for (const QUrl &url : urls) {
        if (!url.isLocalFile())
            continue;
        const QFileInfo file(url.toLocalFile());
        const QString path = file.absoluteFilePath();
        if (file.isDir()) {
            const auto before = m_session.project().assets.size();
            if (linkFolder(url)) {
                ++folders;
                added += int(m_session.project().assets.size() - before);
                if (statusIsError())
                    failed << status();
            } else {
                failed << path;
            }
            continue;
        }
        const auto &assets = m_session.project().assets;
        const auto existing = std::find_if(assets.cbegin(), assets.cend(), [&](const MediaAsset &a) {
            return a.isOffline() ? folderMatches(a.path, path) : sameFile(a.resolvedPath, path);
        });
        if (existing != assets.cend()) {
            if (existing->isOffline()) {
                const QString id = existing->id;
                if (!relinkAsset(id, url))
                    failed << file.fileName();
            }
            continue;
        }
        QString error;
        // 3D model files are not media FFmpeg can probe: they enter the library as 3D model items
        // (.moga3d primitives and .obj/.stl/.glb/.gltf/.dae/.usdz models are drawn).
        static const QStringList modelSuffixes{"moga3d", "obj", "stl", "glb", "gltf", "usdz", "dae"};
        std::optional<MediaInfo> info;
        if (modelSuffixes.contains(file.suffix().toLower())) {
            MediaInfo model;
            model.kind = QStringLiteral("model3D");
            info = model;
        } else {
            info = probeMedia(path, &error);
        }
        MediaAsset asset;
        if (info) {
            asset.path = path;
            asset.resolvedPath = path;
            asset.name = file.completeBaseName();
            asset.kind = info->kind;
            asset.duration = info->duration;
            asset.width = info->width;
            asset.height = info->height;
            asset.fps = info->fps;
            asset.hasAudio = info->hasAudio;
        }
        if (info && !m_session.addAsset(asset).isEmpty())
            ++added;
        else
            failed << file.fileName();
    }
    refresh();
    if (!failed.isEmpty())
        setStatus(QStringLiteral("Could not import: %1").arg(failed.join(QStringLiteral(", "))), true);
    else if (folders > 0)
        setStatus(tr("%1 linked folder(s), %2 media item(s) imported.").arg(folders).arg(added), false);
    else
        setStatus(QStringLiteral("Media imported: %1").arg(added), false);
}

void ProjectController::removeAsset(const QString &assetId) { removeAssets({assetId}); }

bool ProjectController::setAssetNote(const QString &assetId, const QJsonObject &note)
{
    const MediaAsset *found = asset(assetId);
    if (!found)
        return false;
    MediaAsset changed = *found;
    changed.raw.insert(QStringLiteral("mogaNote"), note);
    const bool done = m_session.updateAsset(changed);
    refresh();
    return done;
}

int ProjectController::cutSilences()
{
    m_drag.reset();
    m_session.commitGesture();
    QString trackId;
    bool locked = false;
    for (const Track &t : std::as_const(m_view.videoTracks)) {
        if (std::any_of(m_view.clips.cbegin(), m_view.clips.cend(),
                        [&](const Clip &c) { return c.trackId == t.id && c.kind == QLatin1String("video"); })) {
            trackId = t.id;
            locked = t.locked;
            break;
        }
    }
    if (trackId.isEmpty() || locked) {
        setStatus(locked ? QStringLiteral("The main video track is locked, so nothing was changed.")
                         : QStringLiteral("There are no video shots on the timeline."), false);
        return 0;
    }
    QList<Clip> shots, picked;
    for (const Clip &c : std::as_const(m_view.clips)) {
        if (c.trackId != trackId || c.kind != QLatin1String("video"))
            continue;
        shots << c;
        if (m_selection.contains(c.id))
            picked << c;
    }
    if (!picked.isEmpty())
        shots = picked;

    QList<QPair<double, double>> cuts; // timeline seconds
    int heard = 0, cutShots = 0;
    QHash<QString, std::optional<QList<analyze::Span>>> listened; // each file is decoded once
    for (const Clip &c : std::as_const(shots)) {
        const MediaAsset *a = c.assetId ? asset(*c.assetId) : nullptr;
        if (!a || a->isOffline() || !a->hasAudio || std::abs(c.speed - 1) > 1e-3 || c.raw.value("reversed").toBool()
            || c.raw.contains("ramp"))
            continue;
        const double from = c.sourceStart, to = c.sourceStart + c.duration;
        // The whole file's background level sets the threshold, not just this shot's part.
        if (!listened.contains(a->id))
            listened.insert(a->id, analyze::soundSpans(a->resolvedPath, 0, a->duration));
        const auto &talk = listened[a->id];
        if (!talk)
            continue;
        ++heard;
        const QList<analyze::Span> pauses = analyze::pausesToCut(*talk, from, to);
        cutShots += !pauses.isEmpty();
        for (const analyze::Span &p : pauses)
            cuts << qMakePair(c.start + (p.start - from), c.start + (p.end - from));
    }
    if (cuts.isEmpty()) {
        setStatus(heard ? QStringLiteral("No silences long enough to cut.")
                        : QStringLiteral("No shot at normal speed with sound to listen to."), false);
        return 0;
    }
    // The picture track and the tracks its shots' own sound is on are cut and moved together.
    QStringList links, tracks{trackId};
    for (const Clip &c : std::as_const(m_view.clips))
        if (c.trackId == trackId && c.linkId)
            links << *c.linkId;
    for (const Clip &c : std::as_const(m_view.clips))
        if (c.linkId && links.contains(*c.linkId) && !tracks.contains(c.trackId))
            tracks << c.trackId;
    double seconds = 0;
    const int count = m_session.cutRanges(tracks, cuts, &seconds);
    refresh();
    setStatus(count ? QStringLiteral("Cut %1 silences (%2 seconds) from %3 shots.").arg(count).arg(seconds, 0, 'f', 1).arg(cutShots)
                    : QStringLiteral("No silences long enough to cut."), false);
    return count;
}

void ProjectController::removeAssets(const QStringList &assetIds)
{
    m_drag.reset();
    m_session.removeAssets(assetIds);
    refresh();
}

const MediaAsset *ProjectController::asset(const QString &id) const { return m_session.project().asset(id); }

int ProjectController::clipsUsing(const QStringList &assetIds) const
{
    const Project &project = m_session.project();
    int used = 0;
    const auto scan = [&](const QList<Clip> &clips) {
        for (const Clip &c : clips)
            used += c.assetId && assetIds.contains(*c.assetId);
    };
    scan(m_view.clips);
    if (project.compositions)
        for (const Composition &comp : *project.compositions)
            if (comp.id != m_view.id)
                scan(comp.clips);
    if (project.mainCompSnapshot && m_view.id != project.mainCompSnapshot->id)
        scan(project.mainCompSnapshot->clips);
    return used;
}

bool ProjectController::relinkAsset(const QString &assetId, const QUrl &url)
{
    const MediaAsset *found = asset(assetId);
    if (!found || !url.isLocalFile())
        return false;
    const QString path = QFileInfo(url.toLocalFile()).absoluteFilePath();
    const auto next = mediaAtPath(*found, path);
    if (!next) {
        setStatus(QStringLiteral("%1 is not a usable %2 file.").arg(QFileInfo(path).fileName(), found->kind), true);
        return false;
    }
    if (!m_session.updateAsset(*next))
        return false;
    refresh();
    setStatus(QStringLiteral("Located: %1").arg(QDir::toNativeSeparators(path)), false);
    return true;
}

void ProjectController::revealAsset(const QString &assetId)
{
    const MediaAsset *found = asset(assetId);
    if (!found || found->isOffline())
        return;
#ifdef Q_OS_WIN
    QProcess explorer;
    explorer.setProgram(QStringLiteral("explorer.exe"));
    explorer.setNativeArguments(QStringLiteral("/select,\"%1\"").arg(QDir::toNativeSeparators(found->resolvedPath)));
    explorer.startDetached();
#endif
}

void ProjectController::matchSequenceTo(const QString &assetId)
{
    const MediaAsset *found = asset(assetId);
    if (!found || found->width < 1 || found->height < 1)
        return;
    const double fps = found->kind == QLatin1String("video") && found->fps >= 1 ? found->fps : m_session.project().fps;
    m_drag.reset();
    m_session.commitGesture();
    if (m_session.setSequence(found->width, found->height, fps))
        refresh();
}

bool ProjectController::insertAssetRange(const QString &assetId, double from, double to)
{
    const MediaAsset *found = asset(assetId);
    if (!found)
        return false;
    std::optional<double> start, length;
    if (found->kind != QLatin1String("image") && (from >= 0 || to >= 0)) {
        start = std::max(0.0, from);
        length = (to >= 0 ? to : found->duration) - *start;
        if (*length <= 0)
            return false;
    }
    pause();
    m_drag.reset();
    m_session.commitGesture();
    const QString id = m_session.addClip(assetId, {}, m_playhead, start, length);
    if (id.isEmpty()) {
        setStatus(QStringLiteral("Could not add the media to the timeline."), true);
        return false;
    }
    refresh();
    selectOnly(withLinked(id));
    if (const Clip *added = clip(id))
        jumpTo(added->end());
    return true;
}

QStringList ProjectController::withLinked(const QString &id) const
{
    QStringList ids{id};
    if (const Clip *c = clip(id); c && c->linkId)
        for (const Clip &other : m_view.clips)
            if (other.linkId == c->linkId && other.id != id)
                ids << other.id;
    return ids;
}

void ProjectController::selectOnly(const QStringList &ids)
{
    m_selection = ids;
    emit selectionChanged();
    emit selectedChanged();
}

bool ProjectController::addAssetToTimeline(const QString &assetId, double time, const QString &trackId)
{
    m_drag.reset();
    m_session.commitGesture();
    QString id = m_session.addClip(assetId, trackId, time);
    // A track of the wrong kind or a locked one: place it on a free track instead.
    if (id.isEmpty() && !trackId.isEmpty())
        id = m_session.addClip(assetId, {}, time);
    if (id.isEmpty()) {
        setStatus(QStringLiteral("Could not add the media to the timeline."), true);
        return false;
    }
    refresh();
    selectOnly(withLinked(id));
    return true;
}

void ProjectController::addTitle()
{
    m_drag.reset();
    m_session.commitGesture();
    const QString id = m_session.addTitle(QStringLiteral("Title"), m_playhead);
    refresh();
    if (!id.isEmpty())
        selectOnly({id});
}

void ProjectController::addShape(const QString &preset)
{
    m_drag.reset();
    m_session.commitGesture();
    const QString id = m_session.addShape(m_playhead, preset);
    refresh();
    if (!id.isEmpty())
        selectOnly({id});
}

void ProjectController::setShape(const QString &field, const QVariant &value)
{
    QVariant stored = value;
    if (field == "outlineColor") {
        const QColor color = value.value<QColor>();
        if (!color.isValid())
            return;
        stored = QVariantList{color.redF(), color.greenF(), color.blueF(), 1.};
    }
    if (m_session.setShape(primary(),field,stored))
        refresh();
}

void ProjectController::runTracking(bool planar)
{
    const QString id = primary();
    if (m_trackThread || id.isEmpty() || !m_original || m_session.inGesture())
        return;
    struct Result {
        QJsonObject track;
        QString note, error;
    };
    auto result = std::make_shared<Result>();
    auto cancelled = std::make_shared<std::atomic_bool>(false);
    m_trackCancel = cancelled;
    m_trackProgress = 0;
    const auto generation = m_documentGeneration;
    const auto revision = m_session.revision();
    m_trackThread = QThread::create([this, result, cancelled, project = m_original, id, planar] {
        int last = 0;
        auto progress = [&](int processed, int total) {
            if (cancelled->load())
                return false;
            const int percent = std::min(99, int(100.0 * processed / std::max(1, total)));
            if (percent != last) {
                last = percent;
                QMetaObject::invokeMethod(this, [this, cancelled, percent] {
                    if (m_trackCancel == cancelled && !cancelled->load()) {
                        m_trackProgress = percent;
                        emit trackingChanged();
                    }
                }, Qt::QueuedConnection);
            }
            return true;
        };
        result->track = moga::tracking::measureClip(*project, id, planar, &result->note, &result->error, progress);
    });
    connect(m_trackThread, &QThread::finished, this, [this, result, id, cancelled, generation, revision] {
        m_trackThread->wait();
        m_trackThread->deleteLater();
        m_trackThread = nullptr;
        m_trackCancel.reset();
        m_trackProgress = 0;
        emit trackingChanged();
        if (cancelled->load()) {
            setStatus(tr("Tracking cancelled."), false);
            return;
        }
        if (generation != m_documentGeneration || revision != m_session.revision() || m_session.inGesture()) {
            setStatus(tr("Tracking discarded because the project changed."), false);
            return;
        }
        if (result->track.isEmpty()) {
            setStatus(result->error, true);
            return;
        }
        m_drag.reset();
        m_session.commitGesture();
        QJsonObject merged = m_session.trackData(id);
        merged.remove(QStringLiteral("lostAt"));
        merged.remove(QStringLiteral("cuts"));
        for (auto it = result->track.constBegin(); it != result->track.constEnd(); ++it)
            merged.insert(it.key(), it.value());
        m_session.beginGesture(QStringLiteral("Track"));
        m_session.removeTrackData(id);
        const bool stored = m_session.setTrackData(id, merged);
        if (stored)
            m_session.commitGesture();
        else
            m_session.cancelGesture();
        refresh();
        setStatus(stored ? result->note : QStringLiteral("The tracked clip is gone or its track is locked."), !stored);
    });
    emit trackingChanged();
    setStatus(planar ? QStringLiteral("Analyzing the camera...") : QStringLiteral("Tracking..."), false);
    m_trackThread->start();
}

void ProjectController::cancelTracking()
{
    if (m_trackCancel)
        m_trackCancel->store(true);
}

void ProjectController::applyTracking(const QString &targetClipId)
{
    const bool stabilize = targetClipId.isEmpty();
    const int done = m_session.applyTrack(primary(), stabilize ? QStringList() : QStringList{targetClipId}, stabilize);
    refresh();
    setStatus(done ? (stabilize ? QStringLiteral("Stabilized.") : QStringLiteral("Attached to the clip."))
                   : QStringLiteral("Nothing to key: no overlap with the tracked stretch, or the clip is locked."),
              done == 0);
}

void ProjectController::removeTracking()
{
    if (m_session.removeTrackData(primary()))
        refresh();
}

void ProjectController::addSolid()
{
    m_drag.reset();
    m_session.commitGesture();
    const QString id = m_session.addSolid(m_playhead);
    refresh();
    if (!id.isEmpty())
        selectOnly({id});
}

void ProjectController::select(const QString &clipId, bool additive)
{
    if (!clip(clipId))
        return;
    const QStringList group = withLinked(clipId);
    QStringList next = additive ? m_selection : QStringList();
    if (additive && m_selection.contains(clipId)) {
        for (const QString &id : group)
            next.removeAll(id);
    } else {
        for (const QString &id : group)
            next.removeAll(id);
        next = group + next;
    }
    m_pen.select(m_pen.mask(), -1); // a mask point stays picked only until the clips are picked again
    selectOnly(next);
    emit penChanged();
}

void ProjectController::clearSelection()
{
    m_pen.select(m_pen.mask(), -1);
    selectOnly({});
    emit penChanged();
}

void ProjectController::selectAll()
{
    QStringList ids;
    for (const Clip &c : m_view.clips)
        ids << c.id;
    selectOnly(ids);
}

void ProjectController::beginDrag(const QString &mode, const QString &clipId)
{
    if (!clip(clipId))
        return;
    m_session.commitGesture();
    if (!m_selection.contains(clipId))
        select(clipId, false);
    Drag drag{mode, clipId, m_view, {clipId}};
    if (mode == QLatin1String("move")) {
        for (const QString &id : std::as_const(m_selection))
            for (const QString &each : withLinked(id))
                if (!drag.moving.contains(each))
                    drag.moving << each;
    } else {
        drag.moving = withLinked(clipId);
    }
    static const QHash<QString, QString> names{{"move", "Move"}, {"fadeIn", "Fade In"}, {"fadeOut", "Fade Out"},
                                               {"gain", "Volume"}, {"transition", "Transition"}};
    m_session.beginGesture(names.value(mode, QStringLiteral("Trim")));
    m_drag = std::move(drag);
}

double ProjectController::snapped(double delta, const QList<double> &edges, double threshold) const
{
    if (!m_snapping || !m_drag)
        return delta;
    QList<double> targets{0, m_playhead};
    for (const Clip &c : m_drag->origin.clips)
        if (!m_drag->moving.contains(c.id))
            targets << c.start << c.end();
    if (m_drag->origin.markers)
        for (const Marker &m : *m_drag->origin.markers)
            targets << m.time;
    double best = threshold, result = delta;
    for (const double edge : edges) {
        for (const double target : std::as_const(targets)) {
            const double distance = std::abs(edge + delta - target);
            if (distance <= best) {
                best = distance;
                result = target - edge;
            }
        }
    }
    return result;
}

void ProjectController::drag(double delta, int rowDelta, double snapThreshold)
{
    if (!m_drag || !std::isfinite(delta))
        return;
    const Clip *grabbed = nullptr;
    QList<double> edges;
    for (const Clip &c : std::as_const(m_drag->origin.clips)) {
        if (c.id == m_drag->clipId)
            grabbed = &c;
        if (m_drag->mode == QLatin1String("move") && m_drag->moving.contains(c.id))
            edges << c.start << c.end();
    }
    if (!grabbed)
        return;
    if (m_drag->mode == QLatin1String("move")) {
        const int tracks = grabbed->kind == QLatin1String("audio") ? rowDelta : -rowDelta;
        m_session.moveClips(m_drag->moving, snapped(delta, edges, snapThreshold), tracks);
    } else if (m_drag->mode == QLatin1String("trimStart") || m_drag->mode == QLatin1String("trimEnd")) {
        const bool left = m_drag->mode == QLatin1String("trimStart");
        const double edge = left ? grabbed->start : grabbed->end();
        const double to = edge + snapped(delta, {edge}, snapThreshold);
        if (pref(QStringLiteral("timeline.sticky"), false).toBool())
            m_session.trimSticky(m_drag->clipId, to, left);
        else if (left)
            m_session.trimStart(m_drag->clipId, to);
        else
            m_session.trimEnd(m_drag->clipId, to);
    } else if (m_drag->mode == QLatin1String("fadeIn") || m_drag->mode == QLatin1String("fadeOut")) {
        const bool in = m_drag->mode == QLatin1String("fadeIn");
        const double fps = m_session.project().fps;
        const double other = in ? grabbed->fadeOut : grabbed->fadeIn;
        const double wanted = std::round(((in ? grabbed->fadeIn + delta : grabbed->fadeOut - delta)) * fps) / fps;
        m_session.setClipProperty(m_drag->clipId, in ? ClipProperty::FadeIn : ClipProperty::FadeOut,
                                  std::clamp(wanted, 0.0, std::max(0.0, grabbed->duration - other)));
    } else {
        return;
    }
    refresh();
}

void ProjectController::dragValue(double value)
{
    if (!m_drag || !std::isfinite(value))
        return;
    if (m_drag->mode == QLatin1String("gain")) {
        m_session.setClipProperty(m_drag->clipId, ClipProperty::GainDB, value);
    } else if (m_drag->mode == QLatin1String("transition")) {
        for (const Clip &c : std::as_const(m_drag->origin.clips))
            if (c.id == m_drag->clipId && c.transitionIn)
                m_session.setTransition(c.id, c.transitionIn->kind, std::clamp(value, 0.1, 5.0));
    } else {
        return;
    }
    refresh();
}

void ProjectController::selectClips(const QStringList &clipIds)
{
    QSet<QString> locked;
    for (const QList<Track> *list : {&m_session.project().videoTracks, &m_session.project().audioTracks})
        for (const Track &t : *list)
            if (t.locked)
                locked.insert(t.id);
    QStringList next;
    for (const QString &id : clipIds)
        for (const QString &each : withLinked(id))
            if (const Clip *c = clip(each); c && !locked.contains(c->trackId) && !next.contains(each))
                next << each;
    if (next == m_selection)
        return;
    m_pen.select(m_pen.mask(), -1);
    selectOnly(next);
    emit penChanged();
}

void ProjectController::endDrag()
{
    if (!m_drag)
        return;
    m_drag.reset();
    m_session.commitGesture();
    refresh();
}

void ProjectController::splitAtPlayhead()
{
    m_drag.reset();
    m_session.commitGesture();
    QStringList under;
    for (const QString &id : std::as_const(m_selection))
        if (const Clip *c = clip(id); c && c->start < m_playhead && c->end() > m_playhead)
            under << id;
    if (m_session.splitAt(m_playhead, under).isEmpty())
        setStatus(QStringLiteral("Nothing to split at the playhead."), false);
    refresh();
}

void ProjectController::splitClipAt(const QString &clipId, double time)
{
    if (!clip(clipId) || !std::isfinite(time))
        return;
    m_drag.reset();
    m_session.commitGesture();
    const double frame = std::round(std::max(0.0, time) * m_view.fps) / m_view.fps;
    m_session.splitAt(frame, withLinked(clipId));
    refresh();
}

void ProjectController::deleteSelection(bool ripple)
{
    if (m_selection.isEmpty())
        return;
    m_drag.reset();
    m_session.deleteClips(m_selection, ripple);
    refresh();
}

namespace {
moga::ClipBoard board; // shared by every open project, like the Mac's EditorModel.clipboard
}

int ProjectController::clipboardCount() const { return int(board.clips.size()); }

void ProjectController::copySelection()
{
    moga::ClipBoard taken = m_session.copyClips(m_selection);
    if (taken.isEmpty()) {
        setStatus(m_selection.isEmpty() ? QStringLiteral("Select clips to copy.")
                                        : QStringLiteral("Those clips are on a locked track."), false);
        return;
    }
    board = std::move(taken);
    emit clipboardChanged();
    setStatus(board.clips.size() == 1 ? QStringLiteral("Copied 1 clip.")
                                      : QStringLiteral("Copied %1 clips.").arg(board.clips.size()), false);
}

void ProjectController::cutSelection()
{
    if (m_session.copyClips(m_selection).isEmpty()) {
        copySelection(); // says why nothing was taken
        return;
    }
    copySelection();
    // What was copied goes; deleteClips skips the same locked tracks that Copy skipped.
    m_drag.reset();
    m_session.deleteClips(m_selection, false);
    refresh();
}

void ProjectController::pasteClips()
{
    if (board.isEmpty()) {
        setStatus(QStringLiteral("Nothing to paste: copy or cut clips first."), false);
        return;
    }
    m_drag.reset();
    m_session.commitGesture();
    const QStringList made = m_session.pasteClips(board, m_playhead);
    refresh();
    if (made.isEmpty()) {
        setStatus(QStringLiteral("Could not paste those clips here."), true);
        return;
    }
    selectOnly(made);
    double end = m_playhead;
    for (const Clip &c : std::as_const(m_view.clips))
        if (made.contains(c.id))
            end = std::max(end, c.end());
    jumpTo(end);
    setStatus(made.size() == 1 ? QStringLiteral("Pasted 1 clip.") : QStringLiteral("Pasted %1 clips.").arg(made.size()), false);
}

void ProjectController::duplicateSelection()
{
    if (m_selection.isEmpty())
        return;
    m_drag.reset();
    m_session.commitGesture();
    const QStringList copies = m_session.duplicate(m_selection);
    refresh();
    if (!copies.isEmpty())
        selectOnly(copies);
}

void ProjectController::precomposeSelection()
{
    if (m_selection.isEmpty())
        return;
    m_drag.reset();
    m_session.commitGesture();
    const QString compId = m_session.precompose(m_selection);
    refresh();
    if (compId.isEmpty())
        return;
    for (const Clip &c : std::as_const(m_view.clips))
        if (c.precompId == compId) {
            selectOnly({c.id});
            break;
        }
}

// ---------------------------------------------------------------------------------------------
// Clip menu and the left dock panels

void ProjectController::detachAudio()
{
    bool any = false;
    m_drag.reset();
    m_session.commitGesture();
    for (const QString &id : m_selection) {
        const Clip *c = clip(id);
        if (c && c->linkId && m_session.detachAudio(id))
            any = true;
    }
    refresh();
    if (!any)
        setStatus(QStringLiteral("Select a clip with linked audio."), false);
}

void ProjectController::freezeFrame()
{
    const Clip *c = clip(primary());
    if (!c || (c->kind != QLatin1String("video") && c->kind != QLatin1String("image"))) {
        setStatus(QStringLiteral("Select a video clip to freeze."), false);
        return;
    }
    m_drag.reset();
    m_session.commitGesture();
    std::optional<double> at;
    if (m_playhead > c->start && m_playhead < c->end())
        at = m_playhead;
    const QString made = m_session.freezeFrame(c->id, at);
    refresh();
    if (made.isEmpty())
        setStatus(QStringLiteral("Could not freeze that frame."), true);
    else
        selectOnly({made});
}

void ProjectController::reverseSelection()
{
    if (m_selection.isEmpty()) {
        setStatus(QStringLiteral("Select a clip to reverse."), false);
        return;
    }
    m_drag.reset();
    m_session.commitGesture();
    QStringList changed;
    for (const QString &id : m_selection)
        if (!changed.contains(id))
            changed << m_session.reverseClip(id);
    refresh();
    if (changed.isEmpty())
        setStatus(QStringLiteral("Could not reverse the selection."), true);
}

void ProjectController::copyProperties(bool gradeOnly)
{
    if (primary().isEmpty()) {
        setStatus(QStringLiteral("Select a clip to copy from."), false);
        return;
    }
    (gradeOnly ? m_copiedGrade : m_copiedProps) = primary();
    setStatus(gradeOnly ? QStringLiteral("Grade copied.") : QStringLiteral("Properties copied."), false);
}

void ProjectController::pasteProperties(bool gradeOnly)
{
    const QString from = gradeOnly ? m_copiedGrade : m_copiedProps;
    QStringList to;
    for (const QString &id : m_selection)
        if (id != from)
            to << id;
    if (from.isEmpty() || !clip(from) || to.isEmpty()) {
        setStatus(QStringLiteral("Copy from one clip, then select others to paste onto."), false);
        return;
    }
    m_drag.reset();
    m_session.commitGesture();
    m_session.copyProperties(from, to, gradeOnly);
    refresh();
}

void ProjectController::alignSelection(const QString &alignment, bool safeMargin)
{
    if (m_selection.isEmpty())
        return;
    m_drag.reset();
    m_session.commitGesture();
    m_session.alignClips(m_selection, alignment, safeMargin, m_playhead);
    refresh();
}

void ProjectController::distributeSelection(bool horizontal)
{
    if (m_selection.size() < 3) {
        setStatus(QStringLiteral("Distribute needs 3 or more clips."), false);
        return;
    }
    m_drag.reset();
    m_session.commitGesture();
    m_session.distributeClips(m_selection, horizontal, m_playhead);
    refresh();
}

// Even Out Audio Levels: the selected audio clips (all of them when none is), each brought to -20 dB.
void ProjectController::evenOutLevels()
{
    m_drag.reset();
    m_session.commitGesture();
    QStringList wanted;
    for (const QString &id : m_selection)
        if (const Clip *c = clip(id); c && c->kind == QLatin1String("audio"))
            wanted << id;
    QHash<QString, double> gains;
    for (const Clip &c : std::as_const(m_view.clips)) {
        if (c.kind != QLatin1String("audio") || !c.assetId || (!wanted.isEmpty() && !wanted.contains(c.id)))
            continue;
        bool locked = false;
        for (const Track &t : std::as_const(m_view.audioTracks))
            if (t.id == c.trackId)
                locked = t.locked;
        const MediaAsset *a = asset(*c.assetId);
        if (locked || !a || a->isOffline())
            continue;
        const double length = c.duration * (c.speed > 0 ? c.speed : 1);
        const double from = c.raw.value("reversed").toBool() ? a->duration - c.sourceStart - length : c.sourceStart;
        const SoundLevel level = measureSoundLevel(a->resolvedPath, from, length);
        if (level.valid)
            gains.insert(c.id, std::clamp(std::round((-20 - level.typicalDb) * 10) / 10, -24.0, 12.0));
    }
    if (gains.isEmpty()) {
        setStatus(QStringLiteral("No audio with a measurable level."), false);
        return;
    }
    m_session.setGains(gains);
    refresh();
    setStatus(QStringLiteral("Levels evened out on %1 audio clip%2.").arg(gains.size()).arg(gains.size() == 1 ? "" : "s"), false);
}

void ProjectController::createComposition()
{
    pause();
    m_drag.reset();
    m_session.commitGesture();
    if (m_session.createComposition().isEmpty())
        return;
    m_selection.clear();
    m_playhead = 0;
    refresh();
}

void ProjectController::closeAllGaps()
{
    m_drag.reset();
    m_session.commitGesture();
    if (!m_session.closeGaps({}))
        setStatus(QStringLiteral("There are no gaps to close."), false);
    refresh();
}

bool ProjectController::hasGapAt(const QString &trackId, double time) const
{
    if (time < 0)
        return false;
    double before = 0, after = -1;
    for (const Clip &clip : m_session.project().clips) {
        if (clip.trackId != trackId)
            continue;
        if (time >= clip.start && time < clip.end())
            return false;
        if (clip.end() <= time)
            before = std::max(before, clip.end());
        else if (after < 0 || clip.start < after)
            after = clip.start;
    }
    return after - before > 1e-6;
}

void ProjectController::deleteGap(const QString &trackId, double time)
{
    m_drag.reset();
    m_session.commitGesture();
    if (trackId.isEmpty() || !m_session.closeGaps({trackId}, time))
        setStatus(QStringLiteral("There is no gap here."), false);
    refresh();
}

void ProjectController::closeTrackGaps(const QString &trackId)
{
    // An empty list means every track to closeGaps.
    if (trackId.isEmpty())
        return;
    m_drag.reset();
    m_session.commitGesture();
    if (!m_session.closeGaps({trackId}))
        setStatus(QStringLiteral("There are no gaps to close."), false);
    refresh();
}

void ProjectController::addCamera3D(double lensMm)
{
    m_drag.reset();
    m_session.commitGesture();
    const QString id = m_session.addCameraLayer(m_playhead, 5, lensMm);
    refresh();
    if (!id.isEmpty())
        selectOnly({id});
}

void ProjectController::addLight3D(const QString &kind)
{
    m_drag.reset();
    m_session.commitGesture();
    const QString id = m_session.addLightLayer(m_playhead, 5, kind);
    refresh();
    if (!id.isEmpty())
        selectOnly({id});
}

void ProjectController::addNull3D()
{
    m_drag.reset();
    m_session.commitGesture();
    const QString id = m_session.addNull3D(m_playhead, 5);
    refresh();
    if (!id.isEmpty())
        selectOnly({id});
}

void ProjectController::toggle3DSelection()
{
    const Clip *c = clip(primary());
    if (!c)
        return;
    setLayer3D(c->id, !m_session.is3D(c->id));
}

void ProjectController::revealSelectedInMedia()
{
    const Clip *c = clip(primary());
    if (c && c->assetId)
        revealAsset(*c->assetId);
}

void ProjectController::matchSequenceToSelection()
{
    const Clip *c = clip(primary());
    if (c && c->assetId)
        matchSequenceTo(*c->assetId);
}

namespace {
QString appliedTo(int count, const QString &what)
{
    return QStringLiteral("%1 applied to %2 clip%3.").arg(what).arg(count).arg(count == 1 ? "" : "s");
}
}

bool ProjectController::effectAccepts(const QString &type, const QString &clipId) const
{
    const Clip *c = clip(clipId);
    if (!c)
        return false;
    for (const QList<Track> *list : {&m_view.videoTracks, &m_view.audioTracks})
        for (const Track &t : *list)
            if (t.id == c->trackId && t.locked)
                return false;
    if (type == QLatin1String("text"))
        return c->kind == QLatin1String("text");
    if (type == QLatin1String("look"))
        return c->kind == QLatin1String("video") || c->kind == QLatin1String("image");
    if (type == QLatin1String("fx"))
        return isVisual(*c) && c->kind != QLatin1String("text");
    return (type == QLatin1String("transition") || type == QLatin1String("adjust")) && isVisual(*c);
}

void ProjectController::setTrackGain(const QString &trackId, double db)
{
    if (m_session.setTrackGain(trackId, db))
        refresh();
}

QString ProjectController::applyAdjust(const QString &name)
{
    // Section switched on; empty for the vector mask, which is added. The graded ones need footage.
    static const QHash<QString, std::pair<QString, bool>> sections{
        {"Color", {"grade.off", true}},          {"Hue/Saturation", {"hueSaturation.on", true}},
        {"Levels", {"levels.on", true}},         {"Mask", {"mask.on", false}},
        {"Green Screen", {"greenScreen.on", false}}, {"Vector Masks", {QString(), false}},
        {"Drop Shadow", {"dropShadow.on", false}}};
    const auto it = sections.constFind(name);
    if (it == sections.constEnd())
        return QStringLiteral("Unknown adjustment.");
    const auto [path, footageOnly] = *it;
    m_drag.reset();
    m_session.commitGesture();
    m_session.beginGesture(name);
    int n = 0;
    for (const QString &id : std::as_const(m_selection)) {
        if (!effectAccepts(footageOnly ? QStringLiteral("look") : QStringLiteral("adjust"), id))
            continue;
        bool changed = false;
        if (path.isEmpty())
            changed = !clip(id)->raw.value(QLatin1String("vectorMasks")).toArray().isEmpty() ? false
                      : m_session.addVectorMask(id, QStringLiteral("rectangle")) >= 0;
        else
            changed = m_session.setAdjustment(id, path, path == QLatin1String("grade.off") ? 0 : 1);
        n += changed;
    }
    m_session.commitGesture();
    refresh();
    return n == 0 ? QStringLiteral("Nothing to add: select a %1 that does not have it yet.")
                        .arg(footageOnly ? "video or photo" : "picture clip")
                  : appliedTo(n, name);
}

QString ProjectController::dropEffect(const QString &type, const QString &id, const QString &clipId)
{
    if (!effectAccepts(type, clipId))
        return QStringLiteral("That clip does not take this.");
    select(clipId, false);
    if (type == QLatin1String("fx"))
        return applyEffect(id);
    if (type == QLatin1String("transition"))
        return applyTransition(id);
    if (type == QLatin1String("look"))
        return applyLook(id);
    if (type == QLatin1String("text"))
        return applyTextAnimation(id);
    return applyAdjust(id);
}

QString ProjectController::applyEffect(const QString &kind)
{
    const auto *def = moga::fx::find(kind);
    if (!def)
        return QStringLiteral("Unknown effect.");
    m_drag.reset();
    m_session.commitGesture();
    int n = 0;
    for (const QString &id : m_selection) {
        const Clip *c = clip(id);
        if (c && c->kind != QLatin1String("audio") && c->kind != QLatin1String("text")
            && c->kind != QLatin1String("camera") && c->kind != QLatin1String("light") && m_session.changeEffect(id, kind, QStringLiteral("add")))
            ++n;
    }
    refresh();
    return n == 0 ? QStringLiteral("Select a video, photo or solid first.") : appliedTo(n, def->name);
}

QString ProjectController::applyLook(const QString &name)
{
    if (!moga::looks::available(name))
        return QStringLiteral("That look is not available.");
    m_drag.reset();
    m_session.commitGesture();
    int n = 0;
    for (const QString &id : m_selection) {
        const Clip *c = clip(id);
        if (c && (c->kind == QLatin1String("video") || c->kind == QLatin1String("image")) && m_session.setLook(id, name))
            ++n;
    }
    refresh();
    return n == 0 ? QStringLiteral("Select a video or photo first.") : appliedTo(n, name);
}

QString ProjectController::applyTransition(const QString &kind)
{
    m_drag.reset();
    m_session.commitGesture();
    int n = 0;
    for (const QString &id : m_selection) {
        const Clip *c = clip(id);
        if (c && c->kind != QLatin1String("audio") && m_session.setTransition(id, kind, 0.5))
            ++n;
    }
    refresh();
    return n == 0 ? QStringLiteral("Select a clip that follows another one on its track.")
                  : QStringLiteral("Transition added at the start of %1 clip%2.").arg(n).arg(n == 1 ? "" : "s");
}

QString ProjectController::applyTextAnimation(const QString &preset)
{
    const QString first = primary();
    const Clip *c = clip(first);
    if (!c || c->kind != QLatin1String("text"))
        return QStringLiteral("Select a title first.");
    setTextStyle(QStringLiteral("anim.preset"), preset);
    return QStringLiteral("Animation added to the title.");
}

// ---------------------------------------------------------------------------------------------
// Inspector

void ProjectController::beginEdit(const QString &name)
{
    m_drag.reset();
    m_session.beginGesture(name);
}

void ProjectController::beginEditOnce()
{
    if (!m_session.inGesture())
        beginEdit(QStringLiteral("Text"));
}

QVariantList ProjectController::effectCatalog() const {
    QVariantList result;
    for (const auto &d:fx::catalog())
        result.append(QVariantMap{{"kind",d.kind},{"name",d.name},{"category",d.category}});
    return result;
}
void ProjectController::changeEffect(const QString &id,const QString &action) {
    if (m_session.changeEffect(primary(),id,action)) refresh();
}
QStringList ProjectController::colorLooks() const { return moga::looks::names(); }
void ProjectController::loadCube(const QUrl &url)
{
    if (url.isLocalFile()) setLook(url.toLocalFile());
}
void ProjectController::setLook(const QString &name)
{
    if (!moga::looks::available(name)) {
        setStatus(QStringLiteral("Invalid or unavailable 3D LUT: %1").arg(name),true);
        return;
    }
    if (m_session.setLook(primary(),name)) refresh();
}

void ProjectController::setClipValue(const QString &key, const QVariant &value)
{
    const Clip *c = clip(primary());
    if (!c)
        return;
    // Inspector > Shape / Particles / Track fields, so their scrub values share the drag gestures.
    if (key.startsWith("shape.")) {
        setShape(key.mid(6), value);
        return;
    }
    if (key.startsWith("particles.")) {
        setParticles(key.mid(10), value);
        return;
    }
    if (key.startsWith("track.")) {
        const QJsonObject t = m_session.trackData(c->id);
        const auto pick = [&](const char *name, double fallback) {
            return key.mid(6) == QLatin1String(name) ? value.toDouble() : t.value(QLatin1String(name)).toDouble(fallback);
        };
        // Typed values keep the frame the target was placed at; a new target takes the playhead's.
        const double anchor = t.isEmpty() ? m_playhead - c->start : t.value("anchor").toDouble();
        if (m_session.setTrackTarget(c->id, pick("x", .5), pick("y", .5), pick("size", .12), anchor))
            refresh();
        return;
    }
    if (key == "blend") {
        if (m_session.setBlendMode(c->id, value.toString()))
            refresh();
        return;
    }
    // 3D: layer fields (posZ, rotX, rotY, l3d.<field>), camera (cam.<field>) and light (light.<field>) layers.
    if (key == "posZ" || key == "rotX" || key == "rotY" || key.startsWith("l3d.")) {
        m_session.setLayer3D(c->id, key.startsWith("l3d.") ? key.mid(4) : key, value, m_playhead);
        refresh();
        return;
    }
    if (key.startsWith("cam.") || key.startsWith("light.")) {
        if (key.startsWith("cam."))
            m_session.setCamera(c->id, key.mid(4), value, m_playhead);
        else
            m_session.setLight(c->id, key.mid(6), value, m_playhead);
        refresh();
        return;
    }
    static const QHash<QString, ClipProperty> properties{
        {"opacity", ClipProperty::Opacity}, {"scale", ClipProperty::Scale},     {"x", ClipProperty::X},
        {"y", ClipProperty::Y},             {"rotation", ClipProperty::Rotation}, {"fadeIn", ClipProperty::FadeIn},
        {"fadeOut", ClipProperty::FadeOut}, {"gain", ClipProperty::GainDB},     {"speed", ClipProperty::Speed},
        {"text", ClipProperty::Text},       {"anchorX", ClipProperty::AnchorX}, {"anchorY", ClipProperty::AnchorY}};
    if (key == "levels.mid") {
        // The middle line on Black and White's own 0...255 scale (Levels.midtones(at:)), kept inside both.
        bool ok = false;
        const double typed = value.toDouble(&ok);
        if (!ok || !std::isfinite(typed))
            return;
        const QJsonObject levels = c->raw.value("levels").toObject();
        const double black = levels.value("black").toDouble(0), white = levels.value("white").toDouble(255);
        const double gap = std::min(2.0, (white - black) / 4), x = std::clamp(typed, black + gap, white - gap);
        const double gamma = std::abs(x - (black + white) / 2) <= 0.5
            ? 1.0 : std::log((x - black) / std::max(white - black, 1e-6)) / std::log(0.5);
        m_session.setAdjustment(c->id, QStringLiteral("levels.midtones"), std::clamp(gamma, 0.01, 9.99));
        refresh();
        return;
    }
    const auto &tracks = moga::adjust::tracks();
    if (tracks.contains(key) || key.contains('.') || key.endsWith("Curve")) {
        bool ok = false;
        const double n = value.toDouble(&ok);
        if (!ok || !std::isfinite(n)) return;
        if ((tracks.contains(key) || key.startsWith("fx.") || key.startsWith("stylize."))
            && !m_session.keyframes(c->id,key).isEmpty())
            m_session.setKeyframe(c->id,key,m_playhead,n);
        else if (key.startsWith("fx."))
            m_session.changeEffect(c->id,key.section('.',1,1),key.section('.',2),n);
        else if (tracks.contains(key))
            m_session.setAdjustment(c->id,"grade."+tracks.value(key),n*moga::adjust::scale(key));
        else
            m_session.setAdjustment(c->id,key,n);
        refresh();
        return;
    }
    const auto property = properties.constFind(key);
    if (property == properties.constEnd())
        return;
    // A video's sound lives in its linked audio clip.
    const QString target = *property == ClipProperty::GainDB ? selected().value("soundId").toString() : c->id;
    m_session.setClipProperty(target, *property, value, m_playhead);
    refresh();
}

void ProjectController::setSolidColor(const QColor &color)
{
    if (!color.isValid() || primary().isEmpty())
        return;
    m_session.setClipProperty(primary(), ClipProperty::Color,
                              QVariantList{color.redF(), color.greenF(), color.blueF(), color.alphaF()});
    refresh();
}

bool ProjectController::magicRunning() const
{
    return m_magicRunning || (m_agent && m_agent->running());
}

QString ProjectController::magicStatus() const
{
    return !m_magicStatus.isEmpty() ? m_magicStatus : (m_agent ? m_agent->status() : QString());
}

MagicAgent *ProjectController::magic() const
{
    return m_agent.get();
}

void ProjectController::startMagic()
{
    if (m_magicRunning)
        return;
    autoEdit([](const QVariantMap &, const QString &) {});
}

void ProjectController::stopMagic()
{
    // The local cut first (its pool asks to stop), then a run of an external agent, whose Job dies
    // whole-tree. Nothing else is touched; the result of the run is thrown away with it.
    if (m_magicRunning) {
        *m_magicCancel = true;
        m_magicStatus = tr("Stopping…");
    }
    if (m_agent)
        m_agent->stop();
    emit magicChanged();
}

bool ProjectController::magicAgentStart(const QString &agentId, const QString &request, const QString &model,
                                        const QString &effort)
{
    if (!m_agent || !m_agent->start(agentId, request, model, effort)) {
        emit magicChanged();
        return false;
    }
    return true;
}

void ProjectController::magicAgentStop()
{
    if (m_agent)
        m_agent->stop();
    emit magicChanged();
}

QVariantMap ProjectController::magicState() const
{
    // An agent above this local Magic: its state rides on top, the local keys stay the same.
    if (m_agent && m_agent->running()) {
        QVariantMap state = m_agent->state();
        state.insert("local", false);
        return state;
    }
    QVariantMap state;
    state.insert("running", m_magicRunning);
    state.insert("busy", m_magicRunning);
    state.insert("stage", m_magicRunning ? QVariant(QStringLiteral("local")) : QVariant());
    state.insert("status", m_magicStatus.isEmpty() ? QVariant() : QVariant(m_magicStatus));
    if (m_agent) {
        const QVariantMap agent = m_agent->state();
        if (agent.contains("agent"))
            state.insert("agent", agent.value("agent"));
        if (agent.contains("agent_name"))
            state.insert("agent_name", agent.value("agent_name"));
        state.insert("installed", agent.value("installed"));
        if (!m_magicStatus.isEmpty())
            state.insert("status", m_magicStatus);
    }
    return state;
}

void ProjectController::replaceSession(const moga::Document &document, const QString &filePath)
{
    // Like openFile without disk: the document is already loaded (the draft of a Magic agent).
    pause();
    m_session.setDocument(moga::Document(document), filePath);
    documentReplaced();
}

void ProjectController::autoEdit(MagicReply reply)
{
    if (m_magicRunning) {
        reply({}, tr("Magic is already running."));
        return;
    }
    auto finish = [this, reply = std::move(reply)](const QVariantMap &result, const QString &error,
                                                   const QString &ready) {
        m_magicRunning = false;
        m_magicCancel.reset();
        m_magicStatus = error.isEmpty() ? ready : error;
        emit magicChanged();
        reply(result, error);
    };
    if (exporting() || m_session.inGesture()) {
        finish({}, tr("Finish the current edit or export before starting Magic."), {});
        return;
    }
    if (!m_session.activeCompositionId().isEmpty()) {
        finish({}, tr("Open Main Comp to make a cut."), {});
        return;
    }

    const Project &project = m_session.project();
    const Composition live = m_session.activeComposition();
    // With an edit on the timeline, Magic improves that edit (its shots, its song) rather than
    // starting over from the whole library (Mac MagicShow.start).
    QSet<QString> onTimeline;
    for (const Clip &c : live.clips)
        if ((c.kind == QLatin1String("video") || c.kind == QLatin1String("image")) && c.assetId)
            onTimeline.insert(*c.assetId);
    const bool improving = !onTimeline.isEmpty();

    QList<MediaAsset> visuals;
    std::optional<MediaAsset> song;
    for (const MediaAsset &asset : project.assets) {
        if (asset.isOffline())
            continue;
        const bool visual = asset.kind == "image" || (asset.kind == "video" && asset.duration >= 1);
        // Improving uses only the files the edit is made of.
        if (visual && (!improving || onTimeline.contains(asset.id)))
            visuals.append(asset);
        else if (!visual && asset.kind == "audio" && asset.duration >= 8
                 && (!song || asset.duration > song->duration))
            song = asset;
    }
    if (improving) {
        // The song the edit already has (the longest sound-only clip from a music file), none other.
        song.reset();
        for (const Clip &c : live.clips) {
            if (c.kind != QLatin1String("audio") || c.linkId || !c.assetId)
                continue;
            const MediaAsset *a = project.asset(*c.assetId);
            if (a && !a->isOffline() && a->kind == QLatin1String("audio") && a->duration >= 8
                && (!song || a->duration > song->duration))
                song = *a;
        }
    }
    if (visuals.isEmpty()) {
        finish({}, tr("Import a video or photo to make a cut."), {});
        return;
    }

    const auto revision = m_session.revision();
    const auto document = m_documentGeneration;
    const auto composition = m_session.activeCompositionId();
    const auto canceled = std::make_shared<std::atomic_bool>(false);
    m_magicCancel = canceled;
    m_magicRunning = true;
    m_magicStatus = improving ? tr("Analyzing the edit…") : tr("Analyzing the media library…");
    emit magicChanged();
    m_magicPool.start([this, visuals, song, improving, revision, document, composition, canceled, finish] {
        // Every file's measurements (analyzeClip caches on disk), and the song's beats.
        QHash<QString, analyze::ClipAnalysis> analyses;
        for (const auto &asset : visuals) {
            if (*canceled)
                break;
            if (const auto analysis = analyze::analyzeClip(asset.resolvedPath, asset.kind))
                analyses.insert(asset.id, *analysis);
        }
        std::optional<analyze::MusicAnalysis> music;
        if (song && !*canceled)
            music = analyze::analyzeMusic(song->resolvedPath);
        QMetaObject::invokeMethod(this, [this, visuals, song, analyses, music, improving, revision, document,
                                         composition, canceled, finish] {
            if (*canceled)
                return finish({}, tr("Magic stopped."), {});
            if (revision != m_session.revision() || document != m_documentGeneration ||
                composition != m_session.activeCompositionId() || m_session.inGesture() || exporting())
                return finish({}, tr("The project changed while Magic was analyzing it. Run Magic again."), {});
            if (improving) {
                // The recipe is the plain one: the MCP `auto_edit` takes no arguments, like on the Mac.
                const auto outcome = localimprove::plan(m_session.project(), analyses, music, localimprove::Recipe{});
                if (!outcome)
                    return finish({}, QStringLiteral("Your edit already looks good; nothing to change."), {});
                if (outcome->plan.isEmpty()) {
                    QString message = outcome->message;
                    if (message.isEmpty()) {
                        for (const QString &note : outcome->notes)
                            message.append(message.isEmpty() ? note : QStringLiteral(". ") + note);
                        if (!message.isEmpty())
                            message.append(QStringLiteral("."));
                    }
                    if (message.isEmpty())
                        message = QStringLiteral("Your edit already looks good; nothing to change.");
                    return finish({{"mode", "improve"}, {"applied", false}, {"detail", message}}, {}, message);
                }
                const QString summary = outcome->summary;
                QString said = outcome->focused
                    ? summary.left(1).toUpper() + summary.mid(1) + QStringLiteral(".")
                    : tr("Improved your edit: %1.").arg(summary);
                if (!outcome->notes.isEmpty()) {
                    said += QStringLiteral(" ");
                    said += tr("It couldn't do everything you asked: %1.").arg(outcome->notes.join(QStringLiteral("; ")));
                }
                if (!m_session.change(QStringLiteral("Magic — Improve the Edit"),
                        [plan = outcome->plan](Project &project) {
                            localimprove::apply(project, plan);
                            return true;
                        }))
                    return finish({}, tr("Could not improve the edit."), {});
                refresh();
                double length = 0;
                for (const Clip &c : m_session.activeComposition().clips)
                    if (c.kind == QLatin1String("video") || c.kind == QLatin1String("image"))
                        length = std::max(length, c.end());
                QVariantMap result{{"mode", "improve"},
                                   {"applied", true},
                                   {"edits", outcome->plan.steps.size()},
                                   {"summary", said},
                                   {"length_after", std::round(length * 1000) / 1000}};
                finish(result, {}, said);
                return;
            }
            QList<autoplan::Source> sources;
            for (const auto &asset : visuals) {
                if (auto it = analyses.constFind(asset.id); it != analyses.constEnd())
                    sources.append({asset, *it});
            }
            std::optional<autoplan::Song> target;
            if (song && music)
                target = *canceled ? std::nullopt : std::optional<autoplan::Song>(autoplan::Song{*song, *music});
            const auto decision = *canceled ? autoplan::Decision{} : autoplan::decide(sources, target);
            if (decision.shots.isEmpty())
                return finish({}, tr("Could not find usable media for a cut."), {});

            if (!m_session.change(QStringLiteral("Auto Edit"), [&decision](Project &project) {
                    autoplan::apply(project, decision);
                    return true;
                }))
                return finish({}, tr("Could not apply the cut."), {});
            refresh();
            double duration = 0;
            for (const auto &shot : decision.shots)
                duration += shot.duration;
            finish({{"shots", decision.shots.size()}, {"duration", std::round(duration * 1000) / 1000},
                    {"music", decision.song ? decision.song->name : QStringLiteral("none")},
                    {"bpm", std::round(decision.bpm * 1000) / 1000}},
                   {}, tr("Cut ready. Undo to restore the previous edit."));
        }, Qt::QueuedConnection);
    });
}

void ProjectController::endEdit()
{
    m_session.commitGesture();
    refresh();
}

std::optional<QString> ProjectController::parkGesture()
{
    if (!m_session.inGesture() || m_drag)
        return std::nullopt;
    const QString name = m_session.gestureName();
    m_session.commitGesture();
    return name;
}

void ProjectController::resumeGesture(const QString &name)
{
    if (!m_session.inGesture())
        m_session.beginGesture(name);
}

void ProjectController::setTransitionKind(const QString &kind)
{
    const Clip *c = clip(primary());
    if (!c)
        return;
    if (kind.isEmpty())
        m_session.removeTransition(c->id);
    else if (kind != QLatin1String("dipToWhite")) // the Mac app cannot reopen it
        m_session.setTransition(c->id, kind, c->transitionIn ? c->transitionIn->duration : 0.5);
    refresh();
}

QVariantMap ProjectController::transitionEnds() const
{
    QVariantMap out;
    const Clip *c = clip(primary());
    if (!c)
        return out;
    const auto end = [&](const char *name, const Clip *into) {
        if (into)
            out.insert(QLatin1String(name), QVariantMap{{"clip", into->id}, {"kind", into->transitionIn ? into->transitionIn->kind : QString()}});
    };
    if (!m_session.touchingBefore(c->id).isEmpty())
        end("in", c);
    end("out", clip(m_session.touchingAfter(c->id)));
    return out;
}

void ProjectController::setTransitionInto(const QString &clipId, const QString &kind)
{
    const Clip *c = clip(clipId);
    if (!c)
        return;
    if (kind.isEmpty())
        m_session.removeTransition(c->id);
    else
        m_session.setTransition(c->id, kind, c->transitionIn ? c->transitionIn->duration : 0.5);
    refresh();
}

void ProjectController::setTransitionDuration(double seconds)
{
    const Clip *c = clip(primary());
    if (!c || !c->transitionIn)
        return;
    m_session.setTransition(c->id, c->transitionIn->kind, std::clamp(seconds, 0.05, 10.0));
    refresh();
}

void ProjectController::setTextStyle(const QString &key, const QVariant &value)
{
    if (primary().isEmpty())
        return;
    QVariant stored = value;
    if (value.metaType() == QMetaType::fromType<QColor>()) {
        const QColor c = value.value<QColor>();
        stored = QVariantList{c.redF(), c.greenF(), c.blueF(), c.alphaF()};
    }
    m_session.setTitleStyle(primary(), {{key, stored}});
    refresh();
}

// ---------------------------------------------------------------------------------------------
// Zoom and X/Y moves, section menus, Stylize presets

void ProjectController::toggleMove(const QString &which)
{
    if (!m_session.toggleMoves(m_selection, which))
        return;
    refresh();
    showMoveTarget(which);
}

void ProjectController::setMove(const QString &which, const QVariantMap &move, const QVariant &target)
{
    const Clip *first = clip(primary());
    if (!first)
        return;
    QStringList ids;
    for (const QString &id : std::as_const(m_selection))
        if (const Clip *c = clip(id); c && c->raw.value("transform").toObject().value(which).isObject())
            ids << id;
    bool ok = false;
    const double to = target.toDouble(&ok);
    if (m_session.setMove(ids, which, QJsonObject::fromVariantMap(move), first->duration,
                          ok ? std::optional<double>(to) : std::nullopt))
        refresh();
}

void ProjectController::showMoveTarget(const QString &which)
{
    const Clip *c = clip(primary());
    if (!c || playing())
        return;
    const QJsonObject move = c->raw.value("transform").toObject().value(which).toObject();
    if (!move.isEmpty())
        setPlayhead(c->start + moga::moves::targetTime(move, c->duration));
}

void ProjectController::copySection(const QString &section)
{
    const Clip *c = clip(primary());
    if (!c)
        return;
    if (section == QLatin1String("playback")) {
        const QVariantMap now = selected();
        m_sectionCopies.insert(section, {{"speed", now.value("speed").toDouble()}, {"gain", now.value("gain").toDouble()}});
    } else if (moga::EditSession::sections().contains(section)) {
        m_sectionCopies.insert(section, moga::EditSession::sectionValues(*c, section));
    }
    emit selectedChanged();
}

void ProjectController::pasteSection(const QString &section)
{
    const auto copy = m_sectionCopies.constFind(section);
    if (copy == m_sectionCopies.constEnd())
        return;
    if (section == QLatin1String("playback"))
        applyPlayback(copy->value("speed").toDouble(1), copy->value("gain").toDouble());
    else if (m_session.pasteSection(m_selection, section, *copy))
        refresh();
}

void ProjectController::resetSection(const QString &section)
{
    if (section == QLatin1String("playback"))
        applyPlayback(1, 0);
    else if (m_session.pasteSection(m_selection, section, {}))
        refresh();
}

// A speed ramp belongs to its own clip's footage, so the speed goes on as a steady one.
void ProjectController::applyPlayback(double speed, double gainDB)
{
    QStringList ids;
    for (const QString &id : std::as_const(m_selection))
        for (const QString &one : withLinked(id))
            if (!ids.contains(one))
                ids << one;
    beginEdit(QStringLiteral("Playback"));
    for (const QString &id : std::as_const(ids)) {
        const Clip *c = clip(id);
        const bool sound = c && c->kind == QLatin1String("audio");
        m_session.removeRamp(id);
        m_session.setClipProperty(id, ClipProperty::Speed, speed);
        if (sound)
            m_session.setClipProperty(id, ClipProperty::GainDB, gainDB);
    }
    endEdit();
}

QStringList ProjectController::stylizePresets() const
{
    QStringList names;
    for (const StylizePreset &preset : kStylizePresets)
        names << QString::fromLatin1(preset.name);
    return names;
}

void ProjectController::setStylizePreset(const QString &name)
{
    for (const StylizePreset &preset : kStylizePresets) {
        if (name != QLatin1String(preset.name))
            continue;
        QJsonObject look{{"on", true}, {"mirror", QLatin1String(preset.mirror)}};
        for (int i = 0; i < 5; ++i)
            look.insert(QLatin1String(kStylizeFields[i]), preset.values[i]);
        if (m_session.pasteSection(m_selection, QStringLiteral("stylize"), look))
            refresh();
        return;
    }
}

// ---------------------------------------------------------------------------------------------
// Speed ramp

void ProjectController::setRamp(double inStart, double inEnd, double outStart, double outEnd,
                                double startSpeed, double midSpeed, double endSpeed)
{
    const QStringList ids = withLinked(primary());
    if (ids.isEmpty())
        return;
    beginEdit(QStringLiteral("Speed Ramp"));
    for (const QString &id : ids)
        m_session.setRamp(id, inStart, inEnd, outStart, outEnd, startSpeed, midSpeed, endSpeed);
    endEdit();
    refresh();
}

void ProjectController::toggleRamp()
{
    const QStringList ids = withLinked(primary());
    if (ids.isEmpty())
        return;
    const double mid = m_session.clipProperty(primary(), moga::ClipProperty::Speed).toDouble();
    const bool anyRamped = std::any_of(ids.cbegin(), ids.cend(), [&](const QString &id) {
        const moga::Clip *c = clip(id);
        return c && c->raw.value(QLatin1String("ramp")).isObject();
    });
    beginEdit(anyRamped ? QStringLiteral("Remove Speed Ramp") : QStringLiteral("Speed Ramp"));
    for (const QString &id : ids) {
        if (anyRamped)
            m_session.removeRamp(id);
        else {
            // A new ramp always starts easing into its speed over the middle third, like on the
            // Mac, so going from 100% to 50% reads as gentle in.
            const double speed = std::abs(mid - 1) < 0.001 ? 0.5 : mid;
            m_session.setRamp(id, 0.3, 0.6, 1.0, 1.0, 1.0, speed, 1.0);
        }
    }
    endEdit();
    refresh();
}

void ProjectController::removeRamp()
{
    const QStringList ids = withLinked(primary());
    if (ids.isEmpty())
        return;
    beginEdit(QStringLiteral("Remove Speed Ramp"));
    for (const QString &id : ids)
        m_session.removeRamp(id);
    endEdit();
    refresh();
}

void ProjectController::setMatte(const QString &matteClipId, const QString &mode)
{
    if (primary().isEmpty())
        return;
    m_session.commitGesture();
    m_session.setMatte(primary(), matteClipId, mode);
    refresh();
}

void ProjectController::setParent(const QString &clipId, const QString &parentId)
{
    m_session.commitGesture();
    if (m_session.setParent(clipId, parentId))
        refresh();
}

void ProjectController::setClipMotionBlur(const QString &clipId, bool on)
{
    m_session.commitGesture();
    // The whole selection follows the clip that was clicked, like the Mac's switch.
    QStringList ids = m_selection.contains(clipId) ? m_selection : QStringList{clipId};
    if (m_session.setMotionBlur(ids, on))
        refresh();
}

void ProjectController::setSequenceMotionBlur(const QString &field, const QVariant &value)
{
    if (m_session.setSequenceMotionBlur(field, value))
        refresh();
}

void ProjectController::setLayer3D(const QString &clipId, bool on)
{
    m_session.commitGesture();
    if (m_session.set3D(clipId, on))
        refresh();
}

QStringList ProjectController::importLottie(const QString &path)
{
    m_lottieNotes.clear();
    QString local = path;
    if (local.startsWith(QLatin1String("file:")))
        local = QUrl(local).toLocalFile();
    QFile file(local);
    if (!file.open(QIODevice::ReadOnly) || file.size() > 64 * 1024 * 1024) {
        setStatus(QStringLiteral("Cannot read %1.").arg(QFileInfo(local).fileName()), true);
        return {};
    }
    const moga::LottieImport lottie = moga::parseLottie(file.readAll());
    if (!lottie.ok) {
        setStatus(lottie.error, true);
        return {};
    }
    m_session.commitGesture();
    const QStringList ids = m_session.addImportedClips(lottie.clips, m_playhead, QStringLiteral("Import Lottie"));
    if (ids.isEmpty()) {
        setStatus(QStringLiteral("Nothing in %1 could be imported.").arg(QFileInfo(local).fileName()), true);
        return {};
    }
    m_lottieNotes = lottie.omitted;
    refresh();
    setStatus(lottie.omitted.isEmpty()
                  ? QStringLiteral("Imported %1 Lottie layers.").arg(ids.size())
                  : QStringLiteral("Imported %1 Lottie layers; left out: %2.").arg(ids.size()).arg(lottie.omitted.join(QStringLiteral("; "))),
              false);
    return ids;
}

bool ProjectController::exportLottie(const QString &path)
{
    m_lottieExportNotes.clear();
    QString local = path;
    if (local.startsWith(QLatin1String("file:")))
        local = QUrl(local).toLocalFile();
    if (local.isEmpty()) {
        setStatus(QStringLiteral("Choose a file to export the Lottie to."), true);
        return false;
    }
    m_session.commitGesture();
    QString error;
    int layers = 0;
    if (!moga::exportLottieFile(m_session.project(), m_session.activeCompositionId(), local, &error,
                                &m_lottieExportNotes, &layers)) {
        setStatus(error, true);
        return false;
    }
    setStatus(m_lottieExportNotes.isEmpty()
                  ? QStringLiteral("Exported %1 Lottie layers to %2.").arg(layers).arg(QFileInfo(local).fileName())
                  : QStringLiteral("Exported %1 Lottie layers to %2; left out: %3").arg(layers).arg(QFileInfo(local).fileName(),
                                                                                         m_lottieExportNotes.join(QStringLiteral(" "))),
              false);
    return true;
}

bool ProjectController::packageProject(const QString &folder)
{
    m_packageNotes.clear();
    QString local = folder;
    if (local.startsWith(QLatin1String("file:")))
        local = QUrl(local).toLocalFile();
    m_session.commitGesture();
    const moga::PackageResult r = moga::packageProject(m_session.document(), local);
    if (!r.ok) {
        setStatus(QStringLiteral("Could not package the project: %1").arg(r.error), true);
        return false;
    }
    m_packageNotes = r.missing;
    setStatus(r.missing.isEmpty()
                  ? QStringLiteral("Packaged %1 into %2 (%3 media file%4 copied).")
                        .arg(QFileInfo(r.projectPath).fileName(), QFileInfo(local).fileName()).arg(r.copied).arg(r.copied == 1 ? "" : "s")
                  : QStringLiteral("Packaged %1 (%2 copied); files not found: %3.")
                        .arg(QFileInfo(r.projectPath).fileName()).arg(r.copied).arg(r.missing.join(QStringLiteral(", "))),
              !r.missing.isEmpty());
    return true;
}

void ProjectController::setBlendFor(const QString &clipId, const QString &mode)
{
    m_session.commitGesture();
    if (m_session.setBlendMode(clipId, mode))
        refresh();
}

void ProjectController::addVectorMask(const QString &shape)
{
    if (primary().isEmpty())
        return;
    m_session.commitGesture();
    if (m_session.addVectorMask(primary(), shape) >= 0)
        refresh();
}

void ProjectController::setVectorMask(int index, const QString &field, const QVariant &value)
{
    if (primary().isEmpty())
        return;
    if (m_session.setVectorMask(primary(), index, field, value))
        refresh();
}

void ProjectController::removeVectorMask(int index)
{
    if (primary().isEmpty())
        return;
    m_session.commitGesture();
    if (m_session.removeVectorMask(primary(), index))
        refresh();
}

// ---------------------------------------------------------------------------------------------
// Pen tool and the layer handles of the viewer

namespace {

bool maskable(const Clip &c) { return isVisual(c) && c.kind != QLatin1String("text"); }

} // namespace

void ProjectController::syncPen()
{
    const Clip *c = clip(primary());
    const QString want = c && maskable(*c) ? c->id : QString();
    if (want != m_penPicked) {
        m_penPicked = want;
        m_pen.setClip(want);
    }
}

void ProjectController::setPenOn(bool on)
{
    if (on == m_penOn)
        return;
    m_pen.release();
    m_penOn = on;
    if (on) {
        setMaskTool(QString()); // one tool at a time
        pause();
        m_penPicked = QStringLiteral("?"); // read the picked clip again
        syncPen();
    }
    emit penChanged();
}

QVariantList ProjectController::pictureToFrame() const
{
    const Clip *c = clip(primary());
    const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
    viewer::Layer layer;
    if (c && maskable(*c))
        layer = viewer::layerAt(*c, std::clamp(m_playhead - c->start, 0.0, c->duration));
    const QTransform t = viewer::placement(layer, canvas);
    const auto at = [&](double x, double y) {
        const QPointF p = t.map(QPointF(x * canvas.width(), y * canvas.height()));
        return QPointF(p.x() / canvas.width(), p.y() / canvas.height());
    };
    const QPointF o = at(0, 0), ex = at(1, 0), ey = at(0, 1);
    return {ex.x() - o.x(), ex.y() - o.y(), ey.x() - o.x(), ey.y() - o.y(), o.x(), o.y()};
}

bool ProjectController::penPress(double x, double y, double pictureHeight)
{
    syncPen();
    const Clip *c = clip(m_pen.clip());
    const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
    viewer::Layer layer;
    if (c)
        layer = viewer::layerAt(*c, std::clamp(m_playhead - c->start, 0.0, c->duration));
    const QTransform inverse = viewer::placement(layer, canvas).inverted();
    QPointF at = inverse.map(QPointF(x * canvas.width(), y * canvas.height()));
    at = QPointF(at.x() / canvas.width(), at.y() / canvas.height());
    PenTool::Metrics metrics;
    metrics.aspect = canvas.width() / canvas.height();
    const double pixels = std::max(1.0, pictureHeight) * std::max(0.05, layer.scale);
    metrics.vertexTol = 10.0 / pixels;
    metrics.dragTol = 3.0 / pixels;
    const bool ok = m_pen.press(at, metrics, m_penOn, m_playhead);
    refresh();
    if (ok && m_pen.clip() != m_penPicked) { // a press made a Shape Layer: it is the picked clip now
        m_penPicked = m_pen.clip();
        selectOnly({m_penPicked});
    }
    emit selectedChanged();
    emit penChanged();
    return ok;
}

void ProjectController::penDrag(double x, double y, double pictureHeight, bool alt)
{
    if (!m_pen.dragging())
        return;
    const Clip *c = clip(m_pen.clip());
    const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
    viewer::Layer layer;
    if (c)
        layer = viewer::layerAt(*c, std::clamp(m_playhead - c->start, 0.0, c->duration));
    QPointF at = viewer::placement(layer, canvas).inverted().map(QPointF(x * canvas.width(), y * canvas.height()));
    at = QPointF(at.x() / canvas.width(), at.y() / canvas.height());
    PenTool::Metrics metrics;
    metrics.aspect = canvas.width() / canvas.height();
    metrics.dragTol = 3.0 / (std::max(1.0, pictureHeight) * std::max(0.05, layer.scale));
    m_pen.drag(at, metrics, alt);
    refresh();
    emit selectedChanged();
}

void ProjectController::penRelease()
{
    m_pen.release();
    refresh();
    emit selectedChanged();
    emit penChanged();
}

void ProjectController::penSelect(int mask, int vertex)
{
    m_pen.select(mask, vertex);
    emit penChanged();
}

void ProjectController::penClosePath()
{
    syncPen();
    m_session.commitGesture();
    if (m_pen.closePath(m_pen.mask()))
        refresh();
    emit selectedChanged();
    emit penChanged();
}

void ProjectController::penToggleClosed(int mask)
{
    syncPen();
    m_session.commitGesture();
    if (m_pen.toggleClosed(mask))
        refresh();
    emit selectedChanged();
    emit penChanged();
}

void ProjectController::penToggleSmooth(int mask, int vertex)
{
    syncPen();
    m_session.commitGesture();
    if (m_pen.toggleSmooth(mask, vertex))
        refresh();
    emit selectedChanged();
}

void ProjectController::penDeleteVertex(int mask, int vertex)
{
    syncPen();
    m_session.commitGesture();
    if (m_pen.deleteVertex(mask, vertex))
        refresh();
    emit selectedChanged();
    emit penChanged();
}

void ProjectController::penNewPath()
{
    m_pen.release();
    m_pen.newPath();
    emit penChanged();
}

void ProjectController::penToggleStroke()
{
    syncPen();
    m_session.commitGesture();
    if (m_pen.toggleStroke(m_pen.mask()))
        refresh();
    emit selectedChanged();
}

void ProjectController::penToggleFill()
{
    syncPen();
    m_session.commitGesture();
    if (m_pen.toggleFill(m_pen.mask()))
        refresh();
    emit selectedChanged();
}

void ProjectController::penFinishOpen()
{
    syncPen();
    m_session.commitGesture();
    const int mask = m_pen.mask();
    const QJsonObject path = m_pen.path(mask);
    bool stroked = false;
    if (const Clip *c = clip(m_pen.clip()); c && mask >= 0)
        stroked = c->raw.value(QLatin1String("vectorMasks")).toArray().at(mask).toObject().value("strokeWidth").toDouble() > 0;
    if (mask >= 0 && !path.value("closed").toBool() && path.value("vertices").toArray().size() >= 2 && !stroked) {
        m_pen.toggleStroke(mask);
        refresh();
    }
    emit selectedChanged();
    setPenOn(false);
}

// ---------------------------------------------------------------------------------------------
// Rectangle / ellipse mask handles

void ProjectController::syncMaskBox()
{
    const Clip *c = clip(primary());
    m_maskBox.setClip(c && maskable(*c) ? c->id : QString());
}

QString ProjectController::maskTool() const
{
    switch (m_maskBox.shape()) {
    case moga::MaskBoxTool::Shape::Rectangle: return QStringLiteral("rectangle");
    case moga::MaskBoxTool::Shape::Ellipse: return QStringLiteral("ellipse");
    case moga::MaskBoxTool::Shape::Off: break;
    }
    return {};
}

void ProjectController::setMaskTool(const QString &shape)
{
    using Shape = moga::MaskBoxTool::Shape;
    const Shape next = shape == QLatin1String("rectangle") ? Shape::Rectangle
                     : shape == QLatin1String("ellipse") ? Shape::Ellipse : Shape::Off;
    if (next == m_maskBox.shape())
        return;
    m_maskBox.release();
    m_maskBox.setShape(next);
    if (next != Shape::Off) {
        if (m_penOn)
            setPenOn(false);
        pause();
        syncMaskBox();
    }
    emit maskToolChanged();
}

int ProjectController::maskPicked() const
{
    const Clip *c = clip(primary());
    return c && c->id == m_maskBox.clip() ? m_maskBox.picked() : -1;
}

QPointF ProjectController::frameToPicture(double x, double y, moga::viewer::Layer *out) const
{
    const Clip *c = clip(m_maskBox.clip());
    const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
    viewer::Layer layer;
    if (c)
        layer = viewer::layerAt(*c, std::clamp(m_playhead - c->start, 0.0, c->duration));
    if (out)
        *out = layer;
    const QPointF p = viewer::placement(layer, canvas).inverted().map(QPointF(x * canvas.width(), y * canvas.height()));
    return {p.x() / canvas.width(), p.y() / canvas.height()};
}

moga::MaskBoxTool::Metrics ProjectController::maskMetrics(double pictureHeight, const moga::viewer::Layer &layer) const
{
    moga::MaskBoxTool::Metrics metrics;
    metrics.aspect = double(std::max(1, m_view.width)) / std::max(1, m_view.height);
    const double pixels = std::max(1.0, pictureHeight) * std::max(0.05, layer.scale);
    metrics.grip = 12.0 / pixels;
    metrics.dragTol = 3.0 / pixels;
    return metrics;
}

bool ProjectController::maskPress(double x, double y, double pictureHeight)
{
    syncMaskBox();
    if (m_maskBox.clip().isEmpty())
        return false;
    viewer::Layer layer;
    const QPointF at = frameToPicture(x, y, &layer);
    const bool ok = m_maskBox.press(at, maskMetrics(pictureHeight, layer));
    refresh();
    emit selectedChanged();
    emit maskToolChanged();
    return ok;
}

void ProjectController::maskDrag(double x, double y, double pictureHeight, bool shift, bool alt)
{
    if (!m_maskBox.dragging())
        return;
    viewer::Layer layer;
    const QPointF at = frameToPicture(x, y, &layer);
    m_maskBox.drag(at, maskMetrics(pictureHeight, layer), shift, alt);
    refresh();
    emit selectedChanged();
}

void ProjectController::maskRelease()
{
    m_maskBox.release();
    if (m_maskBox.drew()) { // one shape per activation: the handles take over
        m_maskBox.clearDrew();
        m_maskBox.setShape(moga::MaskBoxTool::Shape::Off);
    }
    refresh();
    emit selectedChanged();
    emit maskToolChanged();
}

QVariantList ProjectController::maskGrips()
{
    using moga::maskbox::Handle;
    syncMaskBox();
    QVariantList out;
    const Clip *c = clip(m_maskBox.clip());
    if (!c)
        return out;
    const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
    const viewer::Layer layer = viewer::layerAt(*c, std::clamp(m_playhead - c->start, 0.0, c->duration));
    const QTransform t = viewer::placement(layer, canvas);
    static const QHash<int, QString> names{
        {int(Handle::TopLeft), "topLeft"}, {int(Handle::Top), "top"}, {int(Handle::TopRight), "topRight"},
        {int(Handle::Right), "right"}, {int(Handle::BottomRight), "bottomRight"}, {int(Handle::Bottom), "bottom"},
        {int(Handle::BottomLeft), "bottomLeft"}, {int(Handle::Left), "left"}, {int(Handle::Move), "move"},
        {int(Handle::Radius), "radius"}};
    for (const moga::MaskBoxTool::Grip &g : m_maskBox.grips(canvas.width() / canvas.height())) {
        const QPointF p = t.map(QPointF(g.at.x() * canvas.width(), g.at.y() * canvas.height()));
        out.push_back(QVariantMap{{"mask", g.mask}, {"handle", names.value(int(g.handle))},
                                  {"x", p.x() / canvas.width()}, {"y", p.y() / canvas.height()}});
    }
    return out;
}

void ProjectController::viewerGrab(double x, double y)
{
    const Clip *c = clip(primary());
    m_grabLayer = {};
    if (c)
        m_grabLayer = viewer::layerAt(*c, std::clamp(m_playhead - c->start, 0.0, c->duration));
    m_grabAt = QPointF(x * std::max(1, m_view.width), y * std::max(1, m_view.height));
}

void ProjectController::dragTrackTarget(double x, double y)
{
    const Clip *c = clip(primary());
    if (!c || c->kind != QLatin1String("video") || !std::isfinite(x) || !std::isfinite(y))
        return;
    // Back through the layer's placement and fit: the target is a point of the clip's own picture.
    const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
    const double u = std::clamp(m_playhead - c->start, 0.0, c->duration);
    const QSizeF fit = fitSize(*c);
    const QPointF local = viewer::placement(viewer::layerAt(*c, u), canvas)
                              .inverted()
                              .map(QPointF(x * canvas.width(), y * canvas.height()));
    const double size = m_session.trackData(c->id).value("size").toDouble(.12);
    if (m_session.setTrackTarget(c->id, (local.x() / canvas.width() - 0.5) / fit.width() + 0.5,
                                 (local.y() / canvas.height() - 0.5) / fit.height() + 0.5, size, u))
        refresh();
}

double ProjectController::viewerScale(double x, double y) const
{
    const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
    return viewer::scaleByDrag(m_grabLayer, canvas, m_grabAt, QPointF(x * canvas.width(), y * canvas.height()));
}

double ProjectController::viewerRotation(double x, double y, bool snap) const
{
    const QSizeF canvas(std::max(1, m_view.width), std::max(1, m_view.height));
    return viewer::rotateByDrag(m_grabLayer, canvas, m_grabAt, QPointF(x * canvas.width(), y * canvas.height()), snap);
}

void ProjectController::setMatteMode(const QString &mode)
{
    const moga::Clip *c = clip(primary());
    if (!c)
        return;
    const QString set = c->raw.value(QLatin1String("matteClipID")).toString();
    if (set.isEmpty())
        return;
    m_session.commitGesture();
    m_session.setMatte(primary(), set, mode);
    refresh();
}

// ---------------------------------------------------------------------------------------------
// Keyframes

void ProjectController::jumpTo(double seconds)
{
    const double time = std::clamp(seconds, 0.0, m_view.duration());
    if (time == m_playhead)
        return;
    m_playhead = time;
    if (m_player.isPlaying())
        m_player.play(m_playhead, m_player.rate());
    emit playheadChanged();
    emit selectedChanged();
    requestFrame();
}

void ProjectController::toggleKey(const QString &track)
{
    if (primary().isEmpty())
        return;
    m_drag.reset();
    m_session.commitGesture();
    m_session.toggleKeyframe(primary(), track, m_playhead);
    refresh();
}

void ProjectController::stepKey(const QString &track, int direction)
{
    const Clip *c = clip(primary());
    if (!c)
        return;
    const double local = m_playhead - c->start;
    const QJsonArray keys = m_session.keyframes(c->id, track);
    std::optional<double> target;
    for (const QJsonValue &k : keys) {
        const double t = k.toObject().value("t").toDouble();
        if (direction < 0 && t < local - 1.0 / 120)
            target = t; // the last one before
        else if (direction > 0 && t > local + 1.0 / 120) {
            target = t;
            break;
        }
    }
    if (target)
        jumpTo(c->start + *target);
}

void ProjectController::stepPropKey(const QString &clipId, const QString &track, int direction)
{
    // The Mac's TrackPropRowHeader chevrons: the key of this property on this clip, before or after
    // the playhead (the row may hold a clip that is not the selected one).
    const Clip *c = clip(clipId);
    if (!c)
        return;
    const double local = m_playhead - c->start;
    const QJsonArray keys = m_session.keyframes(c->id, track);
    std::optional<double> target;
    for (const QJsonValue &k : keys) {
        const double t = k.toObject().value("t").toDouble();
        if (direction < 0 && t < local - 1.0 / 120)
            target = t; // the last one before
        else if (direction > 0 && t > local + 1.0 / 120) {
            target = t;
            break;
        }
    }
    if (target)
        jumpTo(c->start + *target);
}

void ProjectController::setKeyEase(const QString &track, const QString &ease)
{
    if (primary().isEmpty())
        return;
    m_session.setKeyframeEase(primary(), track, m_playhead, ease);
    refresh();
}

void ProjectController::moveClipKeys(const QString &clipId, double fromLocal, double toLocal)
{
    const Clip *c = clip(clipId);
    if (!c || !std::isfinite(fromLocal) || !std::isfinite(toLocal))
        return;
    const double start = c->start;
    m_drag.reset();
    m_session.commitGesture();
    m_session.beginGesture(QStringLiteral("Move Keyframe"));
    for (const QString &track : animatableTracks(*c))
        m_session.moveKeyframe(clipId, track, start + fromLocal, start + toLocal);
    m_session.commitGesture();
    refresh();
}

// ---------------------------------------------------------------------------------------------
// Compositions, tracks, markers, history

void ProjectController::openComposition(const QString &compId)
{
    if (compId == m_session.activeCompositionId())
        return;
    pause();
    m_drag.reset();
    if (!m_session.setActiveComposition(compId))
        return;
    m_selection.clear();
    m_playhead = 0;
    refresh();
}

void ProjectController::renameComposition(const QString &compId, const QString &name)
{
    m_drag.reset();
    m_session.commitGesture();
    m_session.renameComposition(compId, name);
    refresh();
}

void ProjectController::deleteComposition(const QString &compId)
{
    pause();
    m_drag.reset();
    m_session.commitGesture();
    if (!m_session.deleteComposition(compId))
        setStatus(QStringLiteral("Could not delete the composition."), true);
    refresh();
}

void ProjectController::addTrack(const QString &kind)
{
    m_drag.reset();
    m_session.commitGesture();
    m_session.addTrack(kind);
    refresh();
}

void ProjectController::removeTrack(const QString &trackId)
{
    m_drag.reset();
    m_session.commitGesture();
    m_session.removeTrack(trackId);
    refresh();
}

void ProjectController::setDucking(const QString &trackId, const QString &voiceId, double db)
{
    m_drag.reset();
    m_session.commitGesture();
    if (m_session.setDucking(trackId, voiceId, db)) refresh();
}

void ProjectController::toggleTrackFlag(const QString &trackId, const QString &flag)
{
    for (const QList<Track> *list : {&std::as_const(m_view).videoTracks, &std::as_const(m_view).audioTracks}) {
        for (const Track &t : *list) {
            if (t.id != trackId)
                continue;
            const bool on = flag == QLatin1String("hidden")  ? t.hidden
                            : flag == QLatin1String("muted") ? t.muted
                            : flag == QLatin1String("solo")  ? t.solo
                                                             : t.locked;
            const TrackFlag which = flag == QLatin1String("hidden")  ? TrackFlag::Hidden
                                    : flag == QLatin1String("muted") ? TrackFlag::Muted
                                    : flag == QLatin1String("solo")  ? TrackFlag::Solo
                                                                     : TrackFlag::Locked;
            m_drag.reset();
            m_session.commitGesture();
            m_session.setTrackFlag(trackId, which, !on);
            refresh();
            return;
        }
    }
}

void ProjectController::setRangePoint(bool isIn)
{
    m_session.commitGesture();
    using Action = moga::EditSession::RangeAction;
    if (m_session.markRange(isIn ? Action::SetIn : Action::SetOut, m_playhead))
        refresh();
}

void ProjectController::clearRange()
{
    m_session.commitGesture();
    if (m_session.markRange(moga::EditSession::RangeAction::Clear))
        refresh();
}

void ProjectController::clearRangePoint(bool isIn)
{
    m_session.commitGesture();
    using Action = moga::EditSession::RangeAction;
    const Project &project = m_session.project();
    const std::optional<double> keep = isIn ? project.outPoint : project.inPoint;
    if (!(isIn ? project.inPoint : project.outPoint).has_value())
        return;
    m_session.markRange(Action::Clear);
    if (keep) {
        m_session.markRange(isIn ? Action::SetOut : Action::SetIn, *keep);
        m_session.commitGesture();
    }
    refresh();
}

void ProjectController::rippleTrim(bool toEnd)
{
    m_drag.reset();
    m_session.commitGesture();
    const double t = m_playhead;
    const double eps = 0.5 / std::max(1.0, m_view.fps);
    QStringList targets;
    QStringList chosen;
    for (const QString &id : std::as_const(m_selection))
        chosen << withLinked(id);
    for (const Clip &c : m_view.clips) {
        const bool picked = chosen.isEmpty() || chosen.contains(c.id);
        if (picked && c.start < t - eps && c.end() > t + eps)
            targets << c.id;
    }
    if (targets.isEmpty()) {
        setStatus(QStringLiteral("Nothing to trim at the playhead."), false);
        return;
    }
    QSet<QString> tracks;
    for (const Clip &c : m_view.clips)
        if (targets.contains(c.id))
            tracks.insert(c.trackId);
    if (m_session.splitAt(t, targets).isEmpty())
        return;
    // The part to go: what now ends at the playhead (Q) or starts there (W), on those tracks.
    QStringList drop;
    for (const Clip &c : m_session.activeComposition().clips) {
        if (!tracks.contains(c.trackId))
            continue;
        if (toEnd ? std::abs(c.start - t) < eps : std::abs(c.end() - t) < eps)
            drop << c.id;
    }
    m_session.deleteClips(drop, true);
    m_selection.clear();
    refresh();
}

void ProjectController::addMarker()
{
    m_drag.reset();
    m_session.commitGesture();
    m_session.addMarker(m_playhead);
    refresh();
}

void ProjectController::removeMarker(const QString &markerId)
{
    m_drag.reset();
    m_session.commitGesture();
    m_session.removeMarker(markerId);
    refresh();
}

void ProjectController::renameMarker(const QString &markerId, const QString &name)
{
    m_drag.reset();
    m_session.commitGesture();
    if (m_session.renameMarker(markerId, name))
        refresh();
}

void ProjectController::setMarkerTint(const QString &markerId, const QString &tint)
{
    m_drag.reset();
    m_session.commitGesture();
    if (m_session.setMarkerTint(markerId, tint))
        refresh();
}

void ProjectController::jumpToMarker(const QString &markerId)
{
    if (m_view.markers)
        for (const Marker &m : *m_view.markers)
            if (m.id == markerId) {
                setPlayhead(m.time);
                return;
            }
}

void ProjectController::beginMarkerDrag()
{
    m_drag.reset();
    m_session.commitGesture();
    m_session.beginGesture(QStringLiteral("Move Marker"));
}

void ProjectController::dragMarker(const QString &markerId, double time)
{
    if (!m_session.inGesture() || m_session.gestureName() != QLatin1String("Move Marker"))
        return;
    m_session.moveMarker(markerId, time);
    refresh();
}

void ProjectController::endMarkerDrag()
{
    if (!m_session.inGesture() || m_session.gestureName() != QLatin1String("Move Marker"))
        return;
    m_session.commitGesture();
    refresh();
}

// ---------------------------------------------------------------------------------------------
// Sequence

void ProjectController::setSequenceSize(int width, int height)
{
    m_drag.reset();
    m_session.commitGesture();
    if (width < 1 || height < 1 || width > 16384 || height > 16384) {
        setStatus(QStringLiteral("The frame size has to be between 1 and 16384 pixels."), true);
        return;
    }
    if (m_session.setSequence(width, height, m_session.project().fps))
        refresh();
}

void ProjectController::setSequenceFps(double fps)
{
    m_drag.reset();
    m_session.commitGesture();
    if (!std::isfinite(fps) || fps < 1 || fps > 1000) {
        setStatus(QStringLiteral("The frame rate has to be between 1 and 1000 fps."), true);
        return;
    }
    if (m_session.setSequence(m_session.project().width, m_session.project().height, fps))
        refresh();
}

void ProjectController::setSequenceCamera(const QString &field, const QVariant &value)
{
    m_drag.reset();
    m_session.commitGesture();
    if (m_session.setCamera({}, field, value))
        refresh();
}

void ProjectController::setSequenceLight(const QString &field, const QVariant &value)
{
    m_drag.reset();
    m_session.commitGesture();
    if (m_session.setLight({}, field, value))
        refresh();
}

// While its number is dragged: part of the gesture beginEdit opened, one undo step in all.
void ProjectController::dragSequence(const QString &of, const QString &field, double value)
{
    if (of == QLatin1String("camera") ? m_session.setCamera({}, field, value) : m_session.setLight({}, field, value))
        refresh();
}

void ProjectController::undo()
{
    m_drag.reset();
    if (m_session.undo())
        refresh();
}

void ProjectController::redo()
{
    m_drag.reset();
    if (m_session.redo())
        refresh();
}

void ProjectController::addParticles(const QString &preset)
{
    m_drag.reset();
    m_session.commitGesture();
    const QString id = m_session.addParticles(m_playhead, preset);
    refresh();
    if (!id.isEmpty())
        selectOnly({id});
}

void ProjectController::setParticles(const QString &field, const QVariant &value)
{
    QVariant stored = value;
    if (field == "endColor") {
        const QColor color = value.value<QColor>();
        if (color.isValid())
            stored = QVariantList{color.redF(), color.greenF(), color.blueF(), color.alphaF()};
    }
    if (m_session.setParticles(primary(), field, stored))
        refresh();
}

// ---------------------------------------------------------------------------------------------
// Transport

void ProjectController::togglePlay()
{
    if (m_player.isPlaying()) {
        pause();
        return;
    }
    if (m_view.duration() <= 0)
        return;
    if (m_playhead >= m_view.duration() - 0.5 / m_view.fps)
        setPlayhead(0);
    m_playStart = m_playhead;
    m_player.play(m_playhead, 1);
    emit playingChanged();
}

void ProjectController::pause()
{
    if (!m_player.isPlaying())
        return;
    m_player.pause();
    emit playingChanged();
}

void ProjectController::stop()
{
    if (!m_player.isPlaying())
        return;
    pause();
    setPlayhead(m_playStart);
}

void ProjectController::step(int frames)
{
    pause();
    setPlayhead(m_playhead + frames / std::max(1.0, m_view.fps));
}

void ProjectController::shuttle(int direction)
{
    if (direction == 0) {
        pause();
        return;
    }
    const double current = rate();
    const double next = current * direction > 0 ? direction * std::min(8.0, std::abs(current) * 2) : direction;
    if (!m_player.isPlaying())
        m_playStart = m_playhead;
    m_player.play(m_playhead, next);
    emit playingChanged();
}

// ---------------------------------------------------------------------------------------------
// Export

bool ProjectController::exportTo(const QUrl &url, bool prores, int resolution, bool useRange, bool alpha)
{
    if (m_exportThread || !url.isLocalFile())
        return false;
    pause();
    m_drag.reset();
    m_session.commitGesture();
    if (m_view.duration() <= 0) {
        setStatus(QStringLiteral("The composition is empty: there is nothing to export."), true);
        return false;
    }

    const auto range = markedRange(m_session.project(), m_view.duration());
    if (useRange && !range.valid()) {
        setStatus(QStringLiteral("Set Out after In before exporting."), true);
        return false;
    }

    ExportOptions options;
    if (useRange) {
        options.start = range.start;
        options.end = range.end;
    }
    if (alpha && !prores) {
        setStatus(QStringLiteral("Alpha requires ProRes 4444."), true);
        return false;
    }
    options.alpha = alpha;
    options.path = url.toLocalFile();
    const QString suffix = prores ? QStringLiteral(".mov") : QStringLiteral(".mp4");
    if (!options.path.endsWith(suffix, Qt::CaseInsensitive)) {
        options.path += suffix;
        // The dialog asked about replacing the name as typed, not this one.
        if (QFileInfo::exists(options.path)) {
            setStatus(QStringLiteral("%1 already exists: choose another name.").arg(QFileInfo(options.path).fileName()), true);
            return false;
        }
    }
    for (const MediaAsset &a : m_session.project().assets)
        if (!a.isOffline() && sameFile(a.resolvedPath, options.path)) {
            setStatus(QStringLiteral("Cannot export over one of the project's media files."), true);
            return false;
        }

    double scale = 1;
    if (resolution == -2)
        scale = 0.5;
    else if (resolution > 0)
        scale = double(resolution) / std::min(m_view.width, m_view.height);
    options.width = std::max(2, int(std::lround(m_view.width * scale)) & ~1);
    options.height = std::max(2, int(std::lround(m_view.height * scale)) & ~1);
    return startExport(options);
}

QString ProjectController::exportPath(const QVariantMap &settings) const
{
    const QUrl folder = settings.value("folder").toUrl();
    QString name = settings.value("name").toString().trimmed();
    const QString format = settings.value("format").toString();
    if (!folder.isLocalFile() || !exportFormats().contains(format))
        return {};
    const QString suffix = format.endsWith(QLatin1String("_sequence")) ? QString() : QStringLiteral(".") + format; // a folder
    if (!suffix.isEmpty() && name.endsWith(suffix, Qt::CaseInsensitive))
        name.chop(suffix.size());
    const QString forbidden = QStringLiteral("<>:\"/\\|?*");
    if (name.isEmpty() || name.endsWith(QLatin1Char('.')) || std::any_of(name.cbegin(), name.cend(), [&](QChar c) {
            return c < QLatin1Char(' ') || forbidden.contains(c);
        }))
        return {};
    return QDir(folder.toLocalFile()).filePath(name + suffix);
}

QVariantMap ProjectController::exportCatalog() const
{
    QVariantList codecs;
    for (const ExportCodec &c : exportCodecs())
        codecs << QVariantMap{{"id", QLatin1String(c.id)}, {"label", QLatin1String(c.label)}, {"formats", c.formats},
                              {"alpha", c.alpha}, {"opaque", c.opaque}, {"lossless", c.lossless}};
    return {{"formats", exportFormats()}, {"codecs", codecs}};
}

bool ProjectController::fileExists(const QString &path) const { return QFileInfo::exists(path); }

QUrl ProjectController::defaultExportFolder() const
{
    return hasPath() ? folderUrl()
                     : QUrl::fromLocalFile(QStandardPaths::writableLocation(QStandardPaths::MoviesLocation));
}

bool ProjectController::captionsFileExists(const QUrl &url) const
{
    if (!url.isLocalFile())
        return false;
    QString path = url.toLocalFile();
    if (!path.endsWith(QLatin1String(".srt"), Qt::CaseInsensitive))
        path += QStringLiteral(".srt");
    return QFileInfo::exists(path);
}

bool ProjectController::exportCaptions(const QUrl &url, bool useRange, bool overwrite)
{
    if (!url.isLocalFile())
        return false;
    m_session.commitGesture();
    double start = 0, end = 0;
    if (useRange) {
        const auto range = markedRange(m_session.project(), m_view.duration());
        if (!range.valid()) {
            setStatus(QStringLiteral("Set Out after In before exporting."), true);
            return false;
        }
        start = range.start;
        end = range.end;
    }
    QString path = url.toLocalFile();
    if (!path.endsWith(QLatin1String(".srt"), Qt::CaseInsensitive))
        path += QStringLiteral(".srt");
    QString error;
    if (!moga::exportCaptions(m_original ? *m_original : m_session.project(), m_session.activeCompositionId(), path, start, end, &error, overwrite)) {
        setStatus(error, true);
        return false;
    }
    setStatus(QStringLiteral("Captions exported: %1").arg(QDir::toNativeSeparators(path)), false);
    return true;
}

bool ProjectController::exportFcpxml(const QUrl &url)
{
    if (!url.isLocalFile())
        return false;
    m_session.commitGesture();
    QString path = url.toLocalFile();
    if (!path.endsWith(QLatin1String(".fcpxml"), Qt::CaseInsensitive))
        path += QStringLiteral(".fcpxml");
    if (m_view.clips.isEmpty()) {
        setStatus(QStringLiteral("There is nothing on the timeline to export."), true);
        return false;
    }
    const QByteArray xml = moga::fcpxml(m_session.project(), m_view, QFileInfo(path).completeBaseName()).toUtf8();
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly) || file.write(xml) != xml.size() || !file.commit()) {
        setStatus(QStringLiteral("Could not write %1. %2").arg(QDir::toNativeSeparators(path), file.errorString()), true);
        return false;
    }
    setStatus(QStringLiteral("FCPXML exported: %1").arg(QDir::toNativeSeparators(path)), false);
    return true;
}

QString ProjectController::exportFcpxmlTo(const QString &folder, const QString &name)
{
    QString base = name.isEmpty() ? QFileInfo(fileName()).completeBaseName() : name;
    for (QChar &ch : base)
        if (ch.unicode() < 0x20 || QStringLiteral("<>:\"/\\|?*").contains(ch))
            ch = u'_';
    const QDir dir(folder);
    QString path = dir.filePath(base + QStringLiteral(".fcpxml"));
    for (int n = 2; QFileInfo::exists(path); ++n)
        path = dir.filePath(QStringLiteral("%1 %2.fcpxml").arg(base).arg(n));
    return exportFcpxml(QUrl::fromLocalFile(path)) ? path : QString();
}

QUrl ProjectController::noticesUrl() const
{
    const QString file = QDir(QCoreApplication::applicationDirPath()).filePath(QStringLiteral("THIRD-PARTY-NOTICES.txt"));
    return QFileInfo::exists(file) ? QUrl::fromLocalFile(file) : QUrl();
}

bool ProjectController::exportWith(const QVariantMap &settings)
{
    if (m_exportThread)
        return false;
    ExportOptions options;
    options.path = exportPath(settings);
    if (options.path.isEmpty()) {
        setStatus(QStringLiteral("Type a file name without \\ / : * ? \" < > | and choose a folder."), true);
        return false;
    }
    if (!settings.value("overwrite").toBool() && QFileInfo::exists(options.path)) {
        setStatus(QStringLiteral("%1 already exists: choose another name.").arg(QFileInfo(options.path).fileName()), true);
        return false;
    }
    pause();
    m_drag.reset();
    m_session.commitGesture();
    if (m_view.duration() <= 0) {
        setStatus(QStringLiteral("The composition is empty: there is nothing to export."), true);
        return false;
    }
    if (settings.value("range").toBool()) {
        const auto range = markedRange(m_session.project(), m_view.duration());
        if (!range.valid()) {
            setStatus(QStringLiteral("Set Out after In before exporting."), true);
            return false;
        }
        options.start = range.start;
        options.end = range.end;
    }
    options.alpha = settings.value("alpha").toBool();
    options.audio = settings.value("audio", true).toBool();
    options.sequence = settings.value("format").toString().endsWith(QLatin1String("_sequence"));
    options.codec = settings.value("format").toString() == QLatin1String("exr_sequence")
        ? QStringLiteral("exr") : settings.value("codec").toString();
    options.loudness = settings.value("loudness").toDouble();
    options.captions = settings.value("captions").toBool();
    options.overwriteCaptions = settings.value("overwrite").toBool();
    if (options.loudness != 0)
        options.report = std::make_shared<ExportReport>();
    const int resolution = settings.value("resolution").toInt();
    double scale = 1;
    if (resolution == -2)
        scale = 0.5;
    else if (resolution > 0)
        scale = double(resolution) / std::min(m_view.width, m_view.height);
    options.width = std::max(2, int(std::lround(m_view.width * scale)) & ~1);
    options.height = std::max(2, int(std::lround(m_view.height * scale)) & ~1);
    const QString shape = settings.value("shape").toString();
    const double tall = shape == QLatin1String("vertical") ? 16.0 / 9.0 : shape == QLatin1String("square") ? 1.0
                      : shape == QLatin1String("portrait") ? 5.0 / 4.0 : 0;
    if (tall > 0) { // as on the Mac, the resolution names the short side of the crop
        const double side = resolution > 0 ? resolution : std::min(m_view.width, m_view.height) * scale;
        const auto even = [](double v) { return std::max(2, int(std::lround(v / 2)) * 2); };
        options.width = even(side);
        options.height = even(side * tall);
        options.crop = true;
        options.reframeX = settings.value("reframeX", 0.5).toDouble();
        options.reframeY = settings.value("reframeY", 0.5).toDouble();
    }
    if (settings.value("quality").toString() == QLatin1String("web"))
        options.videoBitrate = int(std::clamp(options.width * options.height * m_view.fps * 0.07, 5e5, 4e7));
    for (const MediaAsset &a : m_session.project().assets)
        if (!a.isOffline() && sameFile(a.resolvedPath, options.path)) {
            setStatus(QStringLiteral("Cannot export over one of the project's media files."), true);
            return false;
        }
    return startExport(options);
}

bool ProjectController::startExport(const ExportOptions &options)
{
    if (transcribing() && !moga::captions::captionedClips(m_session.project(), m_view).isEmpty()
        && !moga::captions::hidden(m_session.project())) {
        setStatus(QStringLiteral("Still transcribing the captions: wait for it to finish, or cancel it, then export."), true);
        return false;
    }
    struct Result {
        bool ok = false;
        QString error;
    };
    auto result = std::make_shared<Result>();
    m_cancelExport = std::make_shared<std::atomic<bool>>(false);
    m_exportProgress = 0;
    m_exportThread = QThread::create([this, project = m_original, compId = m_session.activeCompositionId(), options,
                                      result, cancel = m_cancelExport] {
        double announced = 0;
        result->ok = exportMovie(*project, compId, options,
                                 [&](double progress) {
                                     if (progress - announced >= 0.005) {
                                         announced = progress;
                                         QMetaObject::invokeMethod(this, [this, progress] {
                                             m_exportProgress = progress;
                                             emit exportChanged();
                                         });
                                     }
                                     return !cancel->load();
                                 },
                                 &result->error);
    });
    connect(m_exportThread, &QThread::finished, this, [this, result, path = options.path, report = options.report] {
        m_exportThread->wait();
        m_exportThread->deleteLater();
        m_exportThread = nullptr;
        if (result->ok)
            setStatus(QStringLiteral("Exported: %1").arg(QDir::toNativeSeparators(path))
                          + (report && std::isfinite(report->measuredLUFS)
                                 ? QStringLiteral(" (%1 LUFS%2)").arg(report->reachedLUFS, 0, 'f', 1)
                                       .arg(report->peakLimited ? QStringLiteral(", held back by the -1 dBFS peak ceiling") : QString())
                                 : QString()),
                      false);
        else if (m_cancelExport->load())
            setStatus(QStringLiteral("Export cancelled."), false);
        else
            setStatus(QStringLiteral("Export failed: %1").arg(result->error), true);
        emit exportChanged();
        emit exportFinished(result->ok);
    });
    m_exportThread->start();
    emit exportChanged();
    return true;
}

void ProjectController::cancelExport()
{
    if (m_cancelExport)
        *m_cancelExport = true;
}

QStringList ProjectController::tabs() const
{
    QStringList names;
    for (int i = 0; i < m_tabs.size(); ++i) {
        const auto &tab = m_tabs.at(i);
        const auto &session = i == m_active ? m_session : tab.session;
        QString name = QFileInfo(session.filePath()).fileName();
        if (name.isEmpty()) name = QStringLiteral("Untitled");
        names << name;
    }
    return names;
}

QVariantList ProjectController::tabDirty() const
{
    QVariantList flags;
    for (int i = 0; i < m_tabs.size(); ++i) {
        const auto &session = i == m_active ? m_session : m_tabs.at(i).session;
        flags << (session.isDirty() || (i == m_active ? m_recovered : m_tabs.at(i).recovered));
    }
    return flags;
}

void ProjectController::activateNextTab(int direction)
{
    if (m_tabs.size() < 2)
        return;
    const int count = int(m_tabs.size());
    activateTab(((m_active + (direction < 0 ? -1 : 1)) % count + count) % count);
}

void ProjectController::closeOtherTabs()
{
    if (m_tabs.size() < 2)
        return;
    pause();
    m_drag.reset();
    m_tabs = QList<Tab>{Tab{}};
    m_active = 0;
    writeRecovery();
    emit documentChanged();
    setStatus(QStringLiteral("Closed the other projects."), false);
}

void ProjectController::parkTab()
{
    pause();
    m_drag.reset();
    m_session.commitGesture();
    m_tabs[m_active] = Tab{std::move(m_session), m_selection, m_playhead, m_recovered};
}

void ProjectController::appendTab()
{
    if (m_started || dirty() || hasPath()) {
        parkTab();
        m_active = int(m_tabs.size());
        m_tabs.append(Tab{});
        m_session = moga::EditSession{};
    }
    m_started = true;
}

void ProjectController::restoreTab(int index)
{
    m_active = index;
    auto &tab = m_tabs[index];
    m_session = std::move(tab.session);
    m_selection = std::move(tab.selection);
    m_playhead = m_playStart = tab.time;
    m_recovered = tab.recovered;
    m_recoveryRevision = 0;
    setStatus(QString(), false);
    refresh();
    writeRecovery();
    emit projectActivated();
}

void ProjectController::activateTab(int index)
{
    if (index < 0 || index >= m_tabs.size() || index == m_active) return;
    parkTab();
    restoreTab(index);
}

bool ProjectController::activateDirtyTab()
{
    if (dirty()) return true;
    for (int i = 0; i < m_tabs.size(); ++i) {
        const auto &tab = m_tabs.at(i);
        if (i != m_active && (tab.recovered || tab.session.isDirty())) {
            activateTab(i);
            return true;
        }
    }
    return false;
}

void ProjectController::closeTab()
{
    pause();
    m_drag.reset();
    if (m_tabs.size() == 1) {
        m_started = false;
        m_session = moga::EditSession{};
        documentReplaced();
        return;
    }
    m_tabs.removeAt(m_active);
    restoreTab(std::min(m_active, int(m_tabs.size()) - 1));
}

// ---------------------------------------------------------------------------------------------
// Preferences

void ProjectController::enablePrefs()
{
    m_prefsPersist = true;
    QSettings settings;
    settings.beginGroup(QStringLiteral("prefs"));
    for (const QString &key : settings.childKeys())
        m_prefs.insert(key, settings.value(key));
    if (m_prefs.contains(QStringLiteral("snapping")))
        setSnapping(m_prefs.value(QStringLiteral("snapping")).toBool());
    if (m_prefs.contains(QStringLiteral("previewDivisor")))
        setPreviewDivisor(m_prefs.value(QStringLiteral("previewDivisor")).toInt());
    m_player.setTransparent(m_prefs.value(QStringLiteral("viewer.transparencyGrid")).toBool());
    if (m_recoveryLock) {
        if (m_prefs.value(QStringLiteral("autosave"), true).toBool())
            m_autosave.start();
        else
            m_autosave.stop();
    }
    ++m_prefsRevision;
    emit prefsChanged();
}

QVariant ProjectController::pref(const QString &key, const QVariant &fallback) const
{
    return m_prefs.value(key, fallback);
}

namespace {
const shortcuts::Action *shortcutAction(const QString &id)
{
    for (const shortcuts::Action &a : shortcuts::actions())
        if (id == QLatin1String(a.id))
            return &a;
    return nullptr;
}
QString shortcutPref(const QString &id) { return QStringLiteral("shortcut.") + id; }
}

QStringList ProjectController::shortcutKeys(const QString &id) const
{
    const shortcuts::Action *a = shortcutAction(id);
    if (!a)
        return {};
    const QString saved = pref(shortcutPref(id)).toString(); // "": the defaults, "none": no key
    if (saved.isEmpty())
        return a->defaults;
    return saved == QLatin1String("none") ? QStringList{} : saved.split(QLatin1Char('\n'));
}

QString ProjectController::shortcutDefault(const QString &id) const
{
    const shortcuts::Action *a = shortcutAction(id);
    return a ? a->defaults.first() : QString();
}

QVariantList ProjectController::shortcutList() const
{
    QVariantList list;
    for (const shortcuts::Action &a : shortcuts::actions())
        list << QVariantMap{{"id", QLatin1String(a.id)}, {"group", QLatin1String(a.group)},
                            {"title", QString::fromUtf8(a.title)}, {"keys", shortcutKeys(QLatin1String(a.id))},
                            {"changed", !pref(shortcutPref(QLatin1String(a.id))).toString().isEmpty()}};
    return list;
}

QVariantMap ProjectController::setShortcut(const QString &id, const QString &key)
{
    const int combined = key.isEmpty() ? 0 : shortcuts::parse(key);
    const int bare = combined & ~int(Qt::KeyboardModifierMask);
    if (!shortcutAction(id) || (!key.isEmpty() && (!combined || bare == Qt::Key_Escape
                                                   || (bare >= Qt::Key_Shift && bare <= Qt::Key_ScrollLock))))
        return {{"ok", false}, {"taken", QString()}};
    QString taken;
    if (combined)
        for (const shortcuts::Action &other : shortcuts::actions()) {
            const QString name = QLatin1String(other.id);
            QStringList keys = shortcutKeys(name);
            if (name == id || keys.removeIf([&](const QString &k) { return shortcuts::parse(k) == combined; }) == 0)
                continue;
            taken = name;
            setPref(shortcutPref(name), keys.isEmpty() ? QStringLiteral("none") : keys.join(QLatin1Char('\n')));
        }
    setPref(shortcutPref(id), combined ? shortcuts::text(combined) : QStringLiteral("none"));
    return {{"ok", true}, {"taken", taken}};
}

QVariantMap ProjectController::setShortcutKey(const QString &id, int key, int modifiers)
{
    if (key <= 0 || key == Qt::Key_unknown)
        return {{"ok", false}, {"taken", QString()}};
    return setShortcut(id, shortcuts::text(shortcuts::normalized(key, modifiers)));
}

void ProjectController::resetShortcut(const QString &id)
{
    const shortcuts::Action *a = shortcutAction(id);
    if (!a)
        return;
    // The defaults come back to it, so whoever was given one of them loses it.
    for (const QString &key : a->defaults)
        for (const shortcuts::Action &other : shortcuts::actions()) {
            const QString name = QLatin1String(other.id);
            QStringList keys = shortcutKeys(name);
            if (name != id && keys.removeAll(key) > 0)
                setPref(shortcutPref(name), keys.isEmpty() ? QStringLiteral("none") : keys.join(QLatin1Char('\n')));
        }
    setPref(shortcutPref(id), QString());
}

void ProjectController::resetShortcuts()
{
    for (const shortcuts::Action &a : shortcuts::actions())
        if (!pref(shortcutPref(QLatin1String(a.id))).toString().isEmpty())
            setPref(shortcutPref(QLatin1String(a.id)), QString());
}

QVariantMap ProjectController::translateKey(int key, int modifiers) const
{
    const int pressed = shortcuts::normalized(key, modifiers);
    const auto result = [](int k, int m) { return QVariantMap{{"key", k}, {"modifiers", m}}; };
    bool freed = false;
    for (const shortcuts::Action &a : shortcuts::actions()) {
        const QString id = QLatin1String(a.id);
        const bool changed = !pref(shortcutPref(id)).toString().isEmpty();
        for (const QString &k : shortcutKeys(id))
            if (shortcuts::parse(k) == pressed) {
                if (!changed)
                    return result(key, modifiers);
                const int standard = shortcuts::parse(a.defaults.first());
                return result(standard & ~int(Qt::KeyboardModifierMask), standard & int(Qt::KeyboardModifierMask));
            }
        if (changed)
            for (const QString &k : a.defaults)
                freed = freed || shortcuts::parse(k) == pressed;
    }
    return freed ? result(0, 0) : result(key, modifiers);
}

void ProjectController::setPref(const QString &key, const QVariant &value)
{
    if (key.isEmpty() || m_prefs.value(key) == value)
        return;
    m_prefs.insert(key, value);
    if (m_prefsPersist)
        QSettings().setValue(QStringLiteral("prefs/") + key, value);
    if (key == QLatin1String("autosave") && m_recoveryLock) {
        if (value.toBool())
            m_autosave.start();
        else
            m_autosave.stop();
    } else if (key == QLatin1String("snapping")) {
        setSnapping(value.toBool());
    } else if (key == QLatin1String("previewDivisor")) {
        setPreviewDivisor(value.toInt());
    } else if (key == QLatin1String("whisperModel") || key == QLatin1String("speechLanguage")) {
        m_speechTried.clear();
        refresh();
        emit speechChanged();
    } else if (key == QLatin1String("useProxies")) {
        refresh();
    } else if (key == QLatin1String("viewer.transparencyGrid")) {
        m_player.setTransparent(value.toBool());
        requestFrame();
    } else if (key == QLatin1String("timeStyle")) {
        // Every text that shows a time is drawn again.
        ++m_prefsRevision;
        emit prefsChanged();
        emit playheadChanged();
        emit selectedChanged();
        emit compositionChanged();
        return;
    }
    ++m_prefsRevision;
    emit prefsChanged();
}

// ---------------------------------------------------------------------------------------------
// Proxies and the disk warning

void ProjectController::scanProxies()
{
    QHash<QString, QString> found;
    for (const MediaAsset &a : m_session.project().assets) {
        if (a.kind != QLatin1String("video") || a.isOffline())
            continue;
        const QString proxy = existingProxy(a.resolvedPath);
        if (!proxy.isEmpty())
            found.insert(a.id, proxy);
    }
    if (found != m_proxies) {
        m_proxies = found;
        emit proxiesChanged();
    }
}

void ProjectController::scheduleShortfall()
{
    m_shortfallStamp = m_session.revision();
    m_shortfallTimer.start();
}

void ProjectController::checkShortfall()
{
    const Project &project = m_session.project();
    const QString compId = m_session.activeCompositionId();
    const double demand = playbackDemand(project, compId);
    QString path;
    qint64 largest = 0;
    for (const Clip &c : m_view.clips) {
        const MediaAsset *a = c.assetId && c.kind == QLatin1String("video") ? project.asset(*c.assetId) : nullptr;
        if (!a || a->isOffline() || m_proxies.contains(a->id))
            continue;
        const qint64 size = QFileInfo(a->resolvedPath).size();
        if (size > largest) {
            largest = size;
            path = a->resolvedPath;
        }
    }
    const auto publish = [this](const QVariantMap &next) {
        if (next != m_shortfall) {
            m_shortfall = next;
            emit shortfallChanged();
        }
    };
    if (demand <= 0 || path.isEmpty()) {
        publish({});
        return;
    }
    const QString root = QStorageInfo(QFileInfo(path).absolutePath()).rootPath();
    const auto judge = [this, demand, path, publish](double available) {
        QVariantMap next;
        if (demand > available)
            next = {{"slow", true}, {"required", demand}, {"available", available},
                    {"volume", volumeName(path)}};
        publish(next);
    };
    if (m_diskSpeed.contains(root)) {
        judge(m_diskSpeed.value(root));
        return;
    }
    const int serial = ++m_shortfallSerial;
    auto *thread = QThread::create([this, path, root, serial] {
        bool fake = false;
        double speed = qEnvironmentVariable("MOGA_FAKE_DISK_MBPS").toDouble(&fake);
        if (!fake)
            speed = measureReadMBps(path);
        QMetaObject::invokeMethod(this, [this, root, speed, serial] {
            if (serial != m_shortfallSerial)
                return;
            m_diskSpeed.insert(root, speed);
            m_shortfallStamp = 0; // judge again with the speed known
            checkShortfall();
        });
    });
    connect(thread, &QThread::finished, thread, &QObject::deleteLater);
    thread->start();
}

void ProjectController::makeProxies(const QStringList &assetIds)
{
    if (m_proxyThread)
        return;
    QList<MediaAsset> jobs;
    for (const MediaAsset &a : m_session.project().assets) {
        if (!assetIds.isEmpty() && !assetIds.contains(a.id))
            continue;
        if (wantsProxy(a) && existingProxy(a.resolvedPath).isEmpty())
            jobs << a;
    }
    if (jobs.isEmpty()) {
        setStatus(QStringLiteral("Nothing needs a proxy: the videos are small or already have one."), false);
        return;
    }
    struct Result {
        int made = 0;
        QString error;
    };
    auto result = std::make_shared<Result>();
    m_cancelProxies = std::make_shared<std::atomic<bool>>(false);
    m_proxyProgress = 0;
    m_proxyThread = QThread::create([this, jobs, result, cancel = m_cancelProxies] {
        const double count = double(jobs.size());
        double announced = 0;
        for (qsizetype i = 0; i < jobs.size() && !cancel->load(); ++i) {
            QString error;
            const bool ok = makeProxy(jobs.at(i), [&, i](double p) {
                const double overall = (double(i) + p) / count;
                if (overall - announced >= 0.01) {
                    announced = overall;
                    QMetaObject::invokeMethod(this, [this, overall] {
                        m_proxyProgress = overall;
                        emit proxiesChanged();
                    });
                }
                return !cancel->load();
            }, &error);
            if (ok)
                ++result->made;
            else if (!cancel->load() && result->error.isEmpty())
                result->error = error;
        }
    });
    connect(m_proxyThread, &QThread::finished, this, [this, result] {
        m_proxyThread->wait();
        m_proxyThread->deleteLater();
        m_proxyThread = nullptr;
        m_proxyProgress = 1;
        const bool cancelled = m_cancelProxies && m_cancelProxies->load();
        m_shortfallStamp = 0;
        refresh(); // picks the new proxies up
        emit proxiesChanged();
        if (cancelled)
            setStatus(QStringLiteral("Proxy creation cancelled."), false);
        else if (!result->error.isEmpty())
            setStatus(QStringLiteral("Proxy failed: %1").arg(result->error), true);
        else
            setStatus(QStringLiteral("Proxies ready: %1").arg(result->made), false);
    });
    m_proxyThread->start();
    setStatus(QStringLiteral("Making proxies…"), false);
    emit proxiesChanged();
}

void ProjectController::cancelProxies()
{
    if (m_proxyThread && m_cancelProxies)
        *m_cancelProxies = true;
}

void ProjectController::reloadAsset(const QString &assetId)
{
    reloadAssets({assetId});
}

void ProjectController::reloadAssets(const QStringList &assetIds)
{
    int done = 0, missing = 0;
    for (const QString &id : assetIds) {
        const MediaAsset *found = asset(id);
        if (!found)
            continue;
        const QString path = found->isOffline() ? found->path : found->resolvedPath;
        if (!QFileInfo::exists(path)) {
            ++missing;
            continue;
        }
        if (relinkAsset(id, QUrl::fromLocalFile(path)))
            ++done;
    }
    if (done || missing)
        setStatus(missing ? QStringLiteral("Reloaded %1; %2 not found on disk.").arg(done).arg(missing)
                          : QStringLiteral("Reloaded from disk: %1").arg(done),
                  missing > 0);
}
