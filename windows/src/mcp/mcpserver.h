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
class Server : public QObject {
    Q_OBJECT
public:
    static constexpr quint16 kDefaultPort = 47920;
    static constexpr qint64 kMaxBody = 8 * 1024 * 1024;

    explicit Server(Tools *tools, QObject *parent = nullptr);
    bool listen(quint16 port = kDefaultPort); // 0 picks a free port
    quint16 port() const { return m_server.serverPort(); }
    QString errorString() const { return m_server.errorString(); }

    // One JSON-RPC message (or a batch). `reply` gets the response, or null for a notification.
    void handle(const QJsonValue &message, const std::function<void(const QJsonValue &)> &reply);

private:
    void onConnection();
    void onData(QTcpSocket *socket);
    void respond(QTcpSocket *socket, int status, const QByteArray &body = {}, const QByteArray &type = "application/json");
    void handleOne(const QJsonObject &message, const std::function<void(const QJsonValue &)> &reply);

    Tools *m_tools;
    QTcpServer m_server;
    QHash<QTcpSocket *, QByteArray> m_buffers;
};

} // namespace moga::mcp
