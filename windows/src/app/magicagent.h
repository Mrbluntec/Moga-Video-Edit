#pragma once

#include "mcptools.h"
#include "recentprojects.h"

#include <QElapsedTimer>
#include <QObject>
#include <QProcess>
#include <QSet>
#include <QTemporaryDir>
#include <QTimer>
#include <QVariant>

#include <memory>

class ProjectController;
namespace moga {
namespace mcp {
class Server;
}
struct Document;
struct Project;
}

// Magic with an external agent (Mac Magic/MagicAgent.swift): Claude (Claude Code), Codex (ChatGPT)
// or Antigravity (`agy`) works out the edit in the background on a hidden draft of the project, over
// the app's own MCP tools, with the plan of the person. Nothing moves while it thinks: the draft is
// its own ProjectController (a copy of the document, no interface, no autosave), reachable only
// through `?draft=<token>` on the MCP server. When it finishes, what it left is put onto the main
// project as ONE undo step (the guards of the local Magic apply); on stop, failure or timeout the
// draft is thrown away and nothing is touched.
//
// No tab interface here (it comes with part B): this whole piece is driven through MCP (`magic`) and
// the Q_INVOKABLEs; the progress text rides on the existing `magicRunning` / `magicStatus` properties.
class MagicAgent : public QObject {
    Q_OBJECT
public:
    explicit MagicAgent(ProjectController &controller, QObject *parent = nullptr);
    ~MagicAgent() override;

    // Puts this in as the `?draft=` router of the MCP server. The server may be absent in capture and
    // test modes; then no run can start.
    void wireServer(moga::mcp::Server *server);

    bool running() const { return m_process != nullptr; }
    QString status() const { return m_status; }
    QString agentId() const { return m_agentId; }

    // What the `magic` tool reports for an agent run: running, agent (claude/codex/agy), its display
    // name, model, effort, seconds and status, plus the CLIs of the machine, read from what already
    // answered --version (this never probes from the interface thread).
    QVariantMap state() const;

public slots:
    // The request in the words the person typed; model and effort empty = the defaults of the agent.
    // Returns false (with `status`) when nothing can start: Magic busy, not Main Comp, an export or a
    // gesture in progress, no server, or the CLI not found.
    Q_INVOKABLE bool start(const QString &agentId, const QString &request, const QString &model = {},
                           const QString &effort = {});
    Q_INVOKABLE void stop();

    // Keeps a prompt just sent with Magic in the project, last 20, each once (Mac MagicHistory). Not
    // an undoable edit.
    void recordPrompt(const QString &text, const QString &tab);

    // The draft at the core of the whole piece, also the seams the tests use (a real run needs a real
    // agent on the machine, which a self-test cannot assume). `openDraft` takes a copy of the
    // document into its own controller, fresh and isolated. `applyDraft` puts it into the main
    // project as one undo step, inside the same guards the local Magic keeps; anything that changed
    // meanwhile (revision, composition, gesture, export) leaves the draft out. `discardDraft` throws
    // the draft away without touching anything.
    bool openDraft();
    bool applyDraft(const QString &undoName);
    void discardDraft();
    QString draftToken() const { return m_token; }

signals:
    void stateChanged();

private:
    void finish(int code);
    void readStream();
    void readError();
    void readClaude(const QJsonObject &message);
    void readCodex(const QJsonObject &message);
    void readAntigravity(const QJsonObject &message);
    void toolCalled(const QString &tool);
    void note(const QString &text);
    void cleanup();
    static bool signInExpired(const QString &text);

    ProjectController &m_controller;
    moga::mcp::Server *m_server = nullptr;

    // The draft: one at a time.
    QString m_token;
    std::unique_ptr<ProjectController> m_draft;     // its own editor, never shown
    std::unique_ptr<moga::mcp::Tools> m_draftTools; // the tools run inside it
    RecentProjects m_draftHistory{false};           // nothing is persisted from the draft
    QSet<QString> m_refused;                        // the tools the Mac keeps out of a draft
    quint64 m_revision = 0;   // the main session when the draft was taken
    quint64 m_generation = 0; // its document generation, the same guard
    QString m_composition;    // the composition that was open (always Main Comp)

    // The run.
    QString m_agentId, m_agentName, m_model, m_effort, m_status, m_request, m_brief;
    QStringList m_selected; // the clips selected when the request was sent
    QElapsedTimer m_elapsed;
    QTimer m_timeoutTimer;
    std::unique_ptr<QProcess> m_process;
    quint64 m_job = 0;
    std::unique_ptr<QTemporaryDir> m_folder;
    QByteArray m_pending, m_errorText;
    QString m_lastMessage, m_failure;
    QString m_agyPath, m_agySavedUrl; // the endpoint `agy` had before the run, put back afterwards
    bool m_stopped = false;
};
