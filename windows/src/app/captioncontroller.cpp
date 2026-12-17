// Captions and transcription (the Mac's Transcripts and EditorModel+Captions), part of ProjectController.

#include "projectcontroller.h"

#include "captiontrack.h"
#include "speech.h"

#include <QFileInfo>

#include <algorithm>

using namespace moga;

namespace {
const QString kModelPref = QStringLiteral("whisperModel");
const QString kLanguagePref = QStringLiteral("speechLanguage");
} // namespace

QString ProjectController::speechLanguage() const { return speech::languageCode(pref(kLanguagePref, QString()).toString()); }

QString ProjectController::speechModel() const { return speech::findModel(pref(kModelPref, QString()).toString()); }

QString ProjectController::speechProblem() const
{
    if (!speech::available())
        return QStringLiteral("Captions need speech recognition, and this build has none (built without whisper.cpp).");
    if (speechModel().isEmpty())
        return QStringLiteral("No speech model. Put ggml-small.bin in a models folder beside the program or in "
                              "%APPDATA%\\MogaVideoEdit\\models, or choose it in Settings.");
    return {};
}

std::optional<Transcript> ProjectController::transcriptOf(const QString &assetId) const
{
    const MediaAsset *a = asset(assetId);
    if (!a || a->isOffline())
        return std::nullopt;
    auto t = transcripts::find(*a);
    // Heard as another language than the one now picked: it is heard again.
    if (t && speechLanguage() != QLatin1String("auto") && t->language != speechLanguage())
        return std::nullopt;
    return t;
}

void ProjectController::transcribe(const QString &assetId, const SpeechDone &done)
{
    const auto fail = [&done](const QString &why) {
        if (done)
            done(why);
    };
    const MediaAsset *a = asset(assetId);
    if (!a || a->isOffline() || a->kind == QLatin1String("image") || (a->kind == QLatin1String("video") && !a->hasAudio))
        return fail(QStringLiteral("That item has no sound to transcribe."));
    if (transcriptOf(assetId))
        return fail({});
    if (const QString why = speechProblem(); !why.isEmpty())
        return fail(why);
    for (SpeechJob &job : m_speechJobs)
        if (job.path == a->resolvedPath && job.language == speechLanguage()) {
            if (done)
                job.waiting << done;
            return;
        }
    SpeechJob job{a->id, a->resolvedPath, a->name, a->duration, speechLanguage(), speechModel(), {}};
    if (done)
        job.waiting << done;
    m_speechJobs << job;
    startSpeech();
    emit speechChanged();
}

void ProjectController::startSpeech()
{
    if (m_speechThread || m_speechJobs.isEmpty())
        return;
    const SpeechJob job = m_speechJobs.first();
    m_speechProgress = 0;
    m_cancelSpeech = std::make_shared<std::atomic<bool>>(false);
    auto result = std::make_shared<speech::Result>();
    m_speechThread = QThread::create([this, job, result, cancel = m_cancelSpeech] {
        int shown = -1;
        *result = speech::transcribe(job.path, job.duration, job.model, job.language, *cancel, [this, &shown](double p) {
            if (int(p * 100) == shown)
                return;
            shown = int(p * 100);
            QMetaObject::invokeMethod(this, [this, p] {
                m_speechProgress = p;
                emit speechChanged();
            }, Qt::QueuedConnection);
        });
        if (result->ok && !*cancel && !transcripts::put(job.path, result->transcript)) {
            result->ok = false;
            result->error = QStringLiteral("The transcript couldn't be saved.");
        }
    });
    connect(m_speechThread, &QThread::finished, this, [this, result] { finishSpeech(*result); });
    m_speechThread->start(QThread::LowPriority);
}

void ProjectController::finishSpeech(const speech::Result &result)
{
    m_speechThread->deleteLater();
    m_speechThread = nullptr;
    if (m_speechJobs.isEmpty())
        return;
    const SpeechJob job = m_speechJobs.takeFirst();
    const QString error = result.ok ? QString() : result.cancelled ? QStringLiteral("Transcription cancelled.") : result.error;
    if (result.ok)
        setStatus(result.transcript.words.isEmpty() ? QStringLiteral("No speech heard in %1.").arg(job.name)
                                                    : QStringLiteral("Transcribed %1.").arg(job.name), false);
    else
        setStatus(error, !result.cancelled);
    startSpeech();
    refreshCaptions();
    requestFrame();
    emit speechChanged();
    for (const SpeechDone &done : job.waiting)
        done(error);
}

void ProjectController::cancelTranscription()
{
    if (m_speechJobs.isEmpty())
        return;
    if (m_cancelSpeech)
        *m_cancelSpeech = true;
    // The running job stays until its thread ends; the ones waiting are dropped now.
    QList<SpeechJob> dropped = m_speechJobs.mid(m_speechThread ? 1 : 0);
    m_speechJobs.resize(m_speechThread ? 1 : 0);
    emit speechChanged();
    for (const SpeechJob &job : std::as_const(dropped))
        for (const SpeechDone &done : job.waiting)
            done(QStringLiteral("Transcription cancelled."));
}

void ProjectController::shutdownSpeech()
{
    if (!m_speechThread)
        return;
    *m_cancelSpeech = true;
    m_speechThread->disconnect(this);
    m_speechThread->wait();
    delete m_speechThread;
    m_speechThread = nullptr;
    m_speechJobs.clear();
}

// Captioned clips whose file has not been heard yet are queued once (the person can cancel).
void ProjectController::hearCaptioned()
{
    if (!speechProblem().isEmpty())
        return;
    for (const Clip &c : captions::captionedClips(m_session.project(), m_view))
        if (c.assetId && !m_speechTried.contains(*c.assetId) && !transcriptOf(*c.assetId)) {
            m_speechTried.insert(*c.assetId);
            transcribe(*c.assetId);
        }
}

QList<captions::Block> ProjectController::captionBlocks() const { return captions::blocks(m_session.project(), m_view); }

void ProjectController::refreshCaptions()
{
    QVariantMap track;
    QVariantList list;
    const Project &p = m_session.project();
    if (captions::hasTrack(p)) {
        const captions::Style s = captions::style(p);
        for (const captions::Block &b : captionBlocks())
            list << QVariantMap{{"id", b.id}, {"clipId", b.clipId}, {"start", b.start}, {"end", b.end}, {"text", b.text()}};
        track = {{"hidden", captions::hidden(p)}, {"size", s.size}, {"position", s.y}, {"highlight", s.highlight},
                 {"textColor", s.textColor}, {"highlightColor", s.highlightColor}, {"outline", s.outline},
                 {"outlineColor", s.outlineColor}};
    }
    if (track == m_captionTrack && list == m_captionList)
        return;
    m_captionTrack = track;
    m_captionList = list;
    emit captionsChanged();
}

bool ProjectController::addCaptions()
{
    const QSet<QString> picked(m_selection.cbegin(), m_selection.cend());
    const Project &p = m_session.project();
    const bool everything = picked.isEmpty() || picked.size() >= m_view.clips.size();
    QSet<QString> ids = everything ? captions::defaultTargets(p, m_view) : captions::targets(m_view, picked);
    if (ids.isEmpty() && !picked.isEmpty())
        ids = captions::targets(m_view, picked); // the only clip is a sound file: it was still picked
    for (const Clip &c : m_view.clips)
        for (const Track &t : std::as_const(m_view.audioTracks))
            if (t.id == c.trackId && t.locked)
                ids.remove(c.id);
    if (ids.isEmpty()) {
        setStatus(QStringLiteral("Nothing to caption: captions come from clips of people talking."), true);
        return false;
    }
    // Files not heard yet need speech recognition; already heard ones do not.
    for (const Clip &c : m_view.clips)
        if (ids.contains(c.id) && c.assetId && !transcriptOf(*c.assetId) && !speechProblem().isEmpty()) {
            setStatus(speechProblem(), true);
            return false;
        }
    return captionClips(ids);
}

bool ProjectController::captionClips(const QSet<QString> &ids)
{
    for (const Clip &c : m_view.clips)
        if (ids.contains(c.id) && c.assetId)
            m_speechTried.remove(*c.assetId); // asked for again: heard again even if it was cancelled
    const bool changed = m_session.change(QStringLiteral("Captions"), [&ids](Project &p) {
        captions::add(p, ids);
        return true;
    });
    refresh();
    hearCaptioned();
    return changed;
}

void ProjectController::removeCaptions()
{
    const QSet<QString> picked(m_selection.cbegin(), m_selection.cend());
    const QSet<QString> ids = captions::targets(m_view, picked);
    if (ids.isEmpty())
        return;
    m_session.change(QStringLiteral("Remove Captions"), [&ids](Project &p) {
        captions::remove(p, ids);
        return true;
    });
    refresh();
}

void ProjectController::removeCaptionTrack()
{
    m_session.change(QStringLiteral("Remove Captions"), [](Project &p) {
        captions::removeTrack(p);
        return true;
    });
    refresh();
}

bool ProjectController::setCaptionText(const QString &blockId, const QString &text)
{
    for (const captions::Block &b : captionBlocks()) {
        if (b.id != blockId)
            continue;
        if (b.text() == text.simplified())
            return false;
        const bool changed = m_session.change(QStringLiteral("Edit Caption"), [&](Project &p) {
            captions::setText(p, b, text);
            return true;
        });
        refresh();
        return changed;
    }
    return false;
}

void ProjectController::setCaptionStyle(const QString &key, const QVariant &value)
{
    m_session.change(QStringLiteral("Caption Style"), [&](Project &p) {
        if (!captions::hasTrack(p))
            return false;
        if (key == QLatin1String("hidden")) {
            captions::setHidden(p, value.toBool());
            return true;
        }
        captions::Style s = captions::style(p);
        if (key == QLatin1String("size"))
            s.size = value.toDouble();
        else if (key == QLatin1String("position"))
            s.y = value.toDouble();
        else if (key == QLatin1String("highlight"))
            s.highlight = value.toBool();
        else if (key == QLatin1String("outline"))
            s.outline = value.toBool();
        else if (key == QLatin1String("textColor"))
            s.textColor = value.value<QColor>();
        else if (key == QLatin1String("highlightColor"))
            s.highlightColor = value.value<QColor>();
        else if (key == QLatin1String("outlineColor"))
            s.outlineColor = value.value<QColor>();
        else
            return false;
        captions::setStyle(p, s);
        return true;
    });
    refresh();
}
