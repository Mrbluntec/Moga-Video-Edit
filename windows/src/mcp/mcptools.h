#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QObject>
#include <QStringList>

#include <functional>
#include <memory>

class ProjectController;
class RecentProjects;

// The MCP tools of the Windows app. The catalogue (names, descriptions, parameters) is the one of the
// Mac app, extracted from MogaVideoEdit/MCP/*.swift into tools.json by tools/gen_mcp_catalog.py, so an
// agent sees the same tools on both. A tool this port cannot do yet is still listed and answers with
// "not supported on Windows yet: <why>".
namespace moga::mcp {

struct ToolError {
    QString message;
};

class Tools : public QObject {
    Q_OBJECT
public:
    using Reply = std::function<void(const QJsonObject &)>; // a tools/call result

    Tools(ProjectController *controller, RecentProjects &history, QObject *parent = nullptr);
    ~Tools() override;

    QJsonArray definitions() const { return m_definitions; } // every tool, supported or not
    QStringList names() const;
    QStringList supportedNames() const;
    QStringList unsupportedNames() const;
    QString unsupportedReason(const QString &name) const; // empty when supported

    // Validates `arguments` against the tool's schema, runs it on the calling (GUI) thread and calls
    // `reply` exactly once: now, or later for a tool that waits (export with wait).
    void call(const QString &name, const QJsonObject &arguments, const Reply &reply);

private:
    struct Impl;
    std::unique_ptr<Impl> d;
    QJsonArray m_definitions;
};

} // namespace moga::mcp
