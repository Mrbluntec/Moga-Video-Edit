#pragma once

#include "mcptools.h"

#include <QHash>
#include <QJsonValue>
#include <QObject>
#include <QTcpServer>

#include <functional>

namespace moga::mcp {

// MCP over HTTP (JSON-RPC 2.0 on POST /mcp), like the Mac app's server on 127.0.0.1:47920.
// Loopback only: it listens on 127.0.0.1, drops any peer that is not local, and refuses a Host or
// Origin that is not localhost (DNS rebinding). Requests are limited in size.
//
// The query of the address may carry ?draft=<token>: everything of that request is routed to the Magic
// run of an external agent (its own tools and project), never to the live app.
//
// The router of a draft: what serves a tool call inside it. `tools` null means a run that is stopped,
// timed out or already applied (the call answers "This Magic edit was stopped or has finished. Stop
// now."); `blocked` means the run is live but the tool is one the Mac keeps out of a Magic draft.
struct DraftRoute {
    Tools *tools = nullptr;
    bool blocked = false;
};

class Server : public QObject {
    Q_OBJECT
public:
    static constexpr quint16 kDefaultPort = 47920;
    static constexpr qint64 kMaxBody = 8 * 1024 * 1024;
    static constexpr int kMaxConnections = 32;   // the extra ones get a 503
    static constexpr int kIdleTimeoutMs = 30000; // absolute deadline to send a whole request (and again to read the reply)

    explicit Server(Tools *tools, QObject *parent = nullptr);
    bool listen(quint16 port = kDefaultPort); // 0 picks a free port
    quint16 port() const { return m_server.serverPort(); }
    bool isListening() const { return m_server.isListening(); }
    void setIdleTimeout(int ms) { m_idleMs = ms; } // tests shorten it
    void setMaxConnections(int n) { m_maxConnections = n; }
    QString errorString() const { return m_server.errorString(); }

    // Who answers the tool calls of a `?draft=` address (the Magic run of an external agent). Without
    // one, a draft address behaves as a stopped run.
    using DraftRouter = std::function<DraftRoute(const QString &token, const QString &tool)>;
    void setDraftRouter(const DraftRouter &router) { m_draftRouter = router; }

    // One JSON-RPC message (or a batch). `reply` gets the response, or null for a notification.
    // `draftToken` (the ?draft= of the address) sends everything to the Magic run instead.
    void handle(const QJsonValue &message, const std::function<void(const QJsonValue &)> &reply,
                const QString &draftToken = {});

private:
    void onConnection();
    void onData(QTcpSocket *socket);
    void armDeadline(QTcpSocket *socket);
    void respond(QTcpSocket *socket, int status, const QByteArray &body = {}, const QByteArray &type = "application/json");
    void handleOne(const QJsonObject &message, const std::function<void(const QJsonValue &)> &reply,
                   const QString &draftToken = {});

    Tools *m_tools;
    DraftRouter m_draftRouter;
    QTcpServer m_server;
    QHash<QTcpSocket *, QByteArray> m_buffers;
    int m_idleMs = kIdleTimeoutMs;
    int m_maxConnections = kMaxConnections;
};

} // namespace moga::mcp
