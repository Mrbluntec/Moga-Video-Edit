#include "mcpserver.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QTimer>
#include <QTcpSocket>
#include <QUrl>

#include <memory>

namespace moga::mcp {

namespace {

constexpr int kMaxHeader = 16 * 1024;

bool isLoopbackHost(QString host)
{
    // Host header: name[:port]; IPv6 as [::1]:port.
    if (host.startsWith(QLatin1Char('[')))
        host = host.mid(1, host.indexOf(QLatin1Char(']')) - 1);
    else
        host = host.section(QLatin1Char(':'), 0, 0);
    host = host.toLower();
    return host == QLatin1String("127.0.0.1") || host == QLatin1String("localhost") || host == QLatin1String("::1");
}

QJsonObject rpcError(const QJsonValue &id, int code, const QString &message)
{
    return {{"jsonrpc", "2.0"}, {"id", id}, {"error", QJsonObject{{"code", code}, {"message", message}}}};
}

QByteArray statusLine(int status)
{
    switch (status) {
    case 200: return "200 OK";
    case 202: return "202 Accepted";
    case 204: return "204 No Content";
    case 400: return "400 Bad Request";
    case 403: return "403 Forbidden";
    case 404: return "404 Not Found";
    case 405: return "405 Method Not Allowed";
    case 413: return "413 Payload Too Large";
    case 503: return "503 Service Unavailable";
    default: return "500 Internal Server Error";
    }
}

} // namespace

Server::Server(Tools *tools, QObject *parent) : QObject(parent), m_tools(tools)
{
    connect(&m_server, &QTcpServer::newConnection, this, &Server::onConnection);
}

bool Server::listen(quint16 port) { return m_server.listen(QHostAddress::LocalHost, port); }

void Server::onConnection()
{
    while (QTcpSocket *socket = m_server.nextPendingConnection()) {
        if (!socket->peerAddress().isLoopback()) {
            socket->abort();
            socket->deleteLater();
            continue;
        }
        if (m_buffers.size() >= m_maxConnections) {
            connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
            respond(socket, 503);
            continue;
        }
        m_buffers.insert(socket, {});
        // Absolute deadline for the whole request (not reset per byte); stops once it is complete.
        armDeadline(socket);
        connect(socket, &QTcpSocket::readyRead, this, [this, socket] { onData(socket); });
        connect(socket, &QTcpSocket::disconnected, this, [this, socket] {
            m_buffers.remove(socket);
            socket->deleteLater();
        });
    }
}

void Server::armDeadline(QTcpSocket *socket)
{
    auto *idle = socket->findChild<QTimer *>(QStringLiteral("idle"));
    if (!idle) {
        idle = new QTimer(socket);
        idle->setObjectName(QStringLiteral("idle"));
        idle->setSingleShot(true);
        connect(idle, &QTimer::timeout, socket, &QTcpSocket::abort);
    }
    idle->start(m_idleMs);
}

void Server::respond(QTcpSocket *socket, int status, const QByteArray &body, const QByteArray &type)
{
    if (!socket || socket->state() != QAbstractSocket::ConnectedState)
        return;
    armDeadline(socket); // a responded socket whose client never reads must expire too
    QByteArray head = "HTTP/1.1 " + statusLine(status) + "\r\nConnection: close\r\nContent-Length: "
                      + QByteArray::number(body.size()) + "\r\n";
    if (!body.isEmpty())
        head += "Content-Type: " + type + "\r\n";
    if (status == 405)
        head += "Allow: POST\r\n";
    head += "\r\n";
    socket->write(head + body);
    socket->disconnectFromHost();
}

void Server::onData(QTcpSocket *socket)
{
    QByteArray &buffer = m_buffers[socket];
    buffer += socket->readAll();
    const qsizetype headEnd = buffer.indexOf("\r\n\r\n");
    if (headEnd < 0) {
        if (buffer.size() > kMaxHeader)
            respond(socket, 413);
        return;
    }
    if (headEnd > kMaxHeader) {
        respond(socket, 413);
        return;
    }
    const QList<QByteArray> lines = buffer.left(headEnd).split('\n');
    const QList<QByteArray> request = lines.first().trimmed().split(' ');
    QHash<QByteArray, QByteArray> headers;
    for (qsizetype i = 1; i < lines.size(); ++i) {
        const qsizetype colon = lines.at(i).indexOf(':');
        if (colon > 0)
            headers.insert(lines.at(i).left(colon).trimmed().toLower(), lines.at(i).mid(colon + 1).trimmed());
    }
    if (request.size() < 2) {
        respond(socket, 400);
        return;
    }
    const QByteArray method = request.at(0);
    const QList<QByteArray> route = request.at(1).split('?');
    const QByteArray path = route.first();
    const QHash<QByteArray, QByteArray> query = [route] {
        QHash<QByteArray, QByteArray> out;
        if (route.size() < 2)
            return out;
        for (const QByteArray &pair : route.at(1).split('&')) {
            const qsizetype equals = pair.indexOf('=');
            if (equals <= 0)
                continue;
            out.insert(QByteArray::fromPercentEncoding(pair.left(equals)),
                       QByteArray::fromPercentEncoding(pair.mid(equals + 1)));
        }
        return out;
    }();
    if (!isLoopbackHost(QString::fromLatin1(headers.value("host")))) {
        respond(socket, 403);
        return;
    }
    if (headers.contains("origin")) {
        const QUrl origin(QString::fromLatin1(headers.value("origin")));
        if (!isLoopbackHost(origin.host())) {
            respond(socket, 403);
            return;
        }
    }
    if (path != "/mcp" && path != "/") {
        respond(socket, 404);
        return;
    }
    if (method != "POST") {
        respond(socket, 405);
        return;
    }
    bool okLength = false;
    const qint64 length = headers.value("content-length").toLongLong(&okLength);
    if (!okLength || length < 0) {
        respond(socket, 400);
        return;
    }
    if (length > kMaxBody) {
        respond(socket, 413);
        return;
    }
    if (buffer.size() - (headEnd + 4) < length)
        return; // more to come
    const QByteArray body = buffer.mid(headEnd + 4, length);
    buffer.clear();
    disconnect(socket, &QTcpSocket::readyRead, this, nullptr);
    if (auto *idle = socket->findChild<QTimer *>(QStringLiteral("idle")))
        idle->stop(); // the tool call may take as long as it needs

    QJsonParseError error;
    const QJsonDocument doc = QJsonDocument::fromJson(body, &error);
    if (error.error != QJsonParseError::NoError || (!doc.isObject() && !doc.isArray())) {
        respond(socket, 200, QJsonDocument(rpcError(QJsonValue::Null, -32700, QStringLiteral("Parse error"))).toJson(QJsonDocument::Compact));
        return;
    }
    QPointer<QTcpSocket> guard(socket);
    const auto send = [this, guard](const QJsonValue &response) {
        if (!guard)
            return;
        if (response.isNull() || response.isUndefined())
            respond(guard, 202);
        else
            respond(guard, 200,
                    response.isArray() ? QJsonDocument(response.toArray()).toJson(QJsonDocument::Compact)
                                       : QJsonDocument(response.toObject()).toJson(QJsonDocument::Compact));
    };
    handle(doc.isArray() ? QJsonValue(doc.array()) : QJsonValue(doc.object()), send,
           QString::fromUtf8(query.value("draft")));
}

void Server::handle(const QJsonValue &message, const std::function<void(const QJsonValue &)> &reply,
                    const QString &draftToken)
{
    if (message.isObject()) {
        handleOne(message.toObject(), reply, draftToken);
        return;
    }
    // A batch: answer once all the calls have.
    const QJsonArray items = message.toArray();
    if (items.isEmpty()) {
        reply(rpcError(QJsonValue::Null, -32600, QStringLiteral("Empty batch")));
        return;
    }
    struct Batch {
        QJsonArray out;
        int pending = 0;
    };
    auto batch = std::make_shared<Batch>();
    batch->pending = int(items.size());
    for (const QJsonValue &item : items)
        handleOne(item.toObject(), [batch, reply](const QJsonValue &response) {
            if (!response.isNull() && !response.isUndefined())
                batch->out.append(response);
            if (--batch->pending == 0)
                reply(batch->out.isEmpty() ? QJsonValue(QJsonValue::Null) : QJsonValue(batch->out));
        }, draftToken);
}

namespace {

// The content object of a tool call that failed before any tool ran (the Magic draft of a stopped
// run, a tool the draft may not run).
QJsonObject callFailure(const QString &message)
{
    return {{"content", QJsonArray{QJsonObject{{"type", "text"}, {"text", message}}}}, {"isError", true}};
}

} // namespace

void Server::handleOne(const QJsonObject &m, const std::function<void(const QJsonValue &)> &reply,
                       const QString &draftToken)
{
    const QString method = m.value("method").toString();
    const bool notification = !m.contains("id");
    const QJsonValue id = m.value("id");
    const auto result = [&](const QJsonObject &r) {
        if (!notification)
            reply(QJsonObject{{"jsonrpc", "2.0"}, {"id", id}, {"result", r}});
        else
            reply(QJsonValue(QJsonValue::Null));
    };
    if (m.value("jsonrpc").toString() != QLatin1String("2.0") || method.isEmpty()) {
        if (notification)
            reply(QJsonValue(QJsonValue::Null));
        else
            reply(rpcError(id, -32600, QStringLiteral("Invalid request")));
        return;
    }
    if (method == QLatin1String("initialize")) {
        const QString asked = m.value("params").toObject().value("protocolVersion").toString();
        result({{"protocolVersion", asked.isEmpty() ? QStringLiteral("2025-03-26") : asked},
                {"capabilities", QJsonObject{{"tools", QJsonObject{{"listChanged", false}}}}},
                {"serverInfo", QJsonObject{{"name", "mogavideoedit"}, {"version", "1.1.0"}}},
                {"instructions",
                 QStringLiteral("Moga Video Edit for Windows. The same tools as the Mac app; the ones this port cannot do yet "
                                "answer \"not supported on Windows yet\". Times are seconds; tracks are V1, V2… and A1, A2….")}});
        return;
    }
    if (method.startsWith(QLatin1String("notifications/"))) {
        reply(QJsonValue(QJsonValue::Null));
        return;
    }
    if (method == QLatin1String("ping")) {
        result({});
        return;
    }
    if (method == QLatin1String("tools/list")) {
        // The same list a draft gets: the Mac's draft only refuses at call time.
        result({{"tools", m_tools->definitions()}});
        return;
    }
    if (method == QLatin1String("tools/call")) {
        const QJsonObject params = m.value("params").toObject();
        const QString name = params.value("name").toString();
        if (name.isEmpty()) {
            reply(rpcError(id, -32602, QStringLiteral("params.name is needed")));
            return;
        }
        if (params.contains("arguments") && !params.value("arguments").isObject() && !params.value("arguments").isNull()) {
            reply(rpcError(id, -32602, QStringLiteral("params.arguments must be an object")));
            return;
        }
        if (!draftToken.isEmpty()) {
            // A Magic draft: its tools and its project, with the tools the Mac refuses in a draft.
            const DraftRoute route = m_draftRouter ? m_draftRouter(draftToken, name) : DraftRoute{};
            if (!route.tools) {
                result(callFailure(QStringLiteral("This Magic edit was stopped or has finished. Stop now.")));
                return;
            }
            if (route.blocked) {
                result(callFailure(QStringLiteral("%1 isn't available while making a Magic edit.").arg(name)));
                return;
            }
            route.tools->call(name, params.value("arguments").toObject(), [id, notification, reply](const QJsonObject &r) {
                if (notification)
                    reply(QJsonValue(QJsonValue::Null));
                else
                    reply(QJsonObject{{"jsonrpc", "2.0"}, {"id", id}, {"result", r}});
            });
            return;
        }
        m_tools->call(name, params.value("arguments").toObject(), [id, notification, reply](const QJsonObject &r) {
            if (notification)
                reply(QJsonValue(QJsonValue::Null));
            else
                reply(QJsonObject{{"jsonrpc", "2.0"}, {"id", id}, {"result", r}});
        });
        return;
    }
    if (notification)
        reply(QJsonValue(QJsonValue::Null));
    else
        reply(rpcError(id, -32601, QStringLiteral("Method not found: %1").arg(method)));
}

} // namespace moga::mcp
