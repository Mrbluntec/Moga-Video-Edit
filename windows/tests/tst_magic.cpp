// Magic with an external agent, the parts a self-test can drive without a real agent on the machine:
// the draft of a run (its own copy of the document, its tools through the ?draft= address of the MCP
// server, its refusals), the application as one undo step and its guards, the discard, the discovery
// of a CLI with a fake executable, the arguments of each agent, and the prompt history.
#include "agentcli.h"
#include "magicagent.h"
#include "mcpserver.h"
#include "mcptools.h"
#include "projectcontroller.h"
#include "projectio.h"
#include "recentprojects.h"

#include <QDir>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QTest>
#include <QTemporaryDir>

#include <cmath>

using namespace moga;
using namespace moga::mcp;

class TestMagic : public QObject {
    Q_OBJECT

    // One JSON-RPC call answered through the server's own routing; the loop is driven, as answers may
    // come back queued for tools that wait.
    QJsonObject call(const QString &tool, const QJsonObject &args, const QString &draft = {},
                     bool *isError = nullptr)
    {
        QJsonObject params{{"name", tool}};
        if (!args.isEmpty())
            params.insert("arguments", args);
        const QJsonObject request{{"jsonrpc", "2.0"}, {"id", 7}, {"method", "tools/call"},
                                  {"params", params}};
        QJsonValue out;
        bool got = false;
        server->handle(request, [&](const QJsonValue &v) {
            out = v;
            got = true;
        }, draft);
        for (int i = 0; i < 400 && !got; ++i)
            QTest::qWait(25);
        if (!got) {
            QTest::qFail(qPrintable(tool + ": no answer"), __FILE__, __LINE__);
            return {};
        }
        const QJsonObject result = out.toObject().value("result").toObject();
        if (isError)
            *isError = result.value("isError").toBool();
        const QJsonArray content = result.value("content").toArray();
        if (content.isEmpty())
            return {};
        const QJsonObject first = content.first().toObject();
        if (first.value("type").toString() != QLatin1String("text"))
            return {};
        const QJsonDocument doc = QJsonDocument::fromJson(first.value("text").toString().toUtf8());
        return doc.isObject() ? doc.object() : QJsonObject{{"text", first.value("text").toString()}};
    }

private slots:
    void initTestCase()
    {
        QStandardPaths::setTestModeEnabled(true);
        QCoreApplication::setOrganizationName(QStringLiteral("MogaVideoEditTests"));
        c = new ProjectController;
        c->newProject(1280, 720, 30);
        tools = new Tools(c, history);
        server = new Server(tools);
        QVERIFY2(server->listen(0), qPrintable(server->errorString()));
        c->magic()->wireServer(server);
    }

    void cleanupTestCase()
    {
        delete server;
        delete tools;
        delete c;
    }

    // The draft is a whole other editor: its tools answer at its ?draft= address, the main project
    // never moves before the apply, the tools the Mac refuses there answer so, and an unknown token
    // answers that the run stopped.
    void draftIsolation()
    {
        QVERIFY(c->magic()->openDraft());
        const QString token = c->magic()->draftToken();
        QVERIFY(!token.isEmpty());

        bool isError = false;
        const QJsonObject added = call(QStringLiteral("add_title"),
                                       {{"text", QStringLiteral("One")}, {"start", 0}, {"duration", 2}},
                                       token, &isError);
        QVERIFY2(!isError, qPrintable(QJsonDocument(added).toJson(QJsonDocument::Compact)));
        QCOMPARE(added.value("clips").toArray().size(), 1);

        // The main project has no clip of its own: the run never touched it, and the live address
        // (no draft token) still reads the real editor.
        QCOMPARE(c->session().project().clips.size(), 0);
        QCOMPARE(call(QStringLiteral("get_project"), {}).value("clips").toArray().size(), 0);
        QCOMPARE(call(QStringLiteral("get_project"), {}, token).value("clips").toArray().size(), 1);

        // The tools the Mac keeps out of a Magic draft refuse there.
        for (const char *refused : {"magic", "import_media", "save_project", "precompose", "set_ui"}) {
            bool refusedError = false;
            call(QLatin1String(refused), {}, token, &refusedError);
            QVERIFY2(refusedError, refused);
        }

        // A token that is not (or no longer) a run answers "stopped or has finished".
        bool staleError = false;
        const QJsonObject stale = call(QStringLiteral("get_project"), {}, QStringLiteral("nope"), &staleError);
        QVERIFY(staleError);
        QCOMPARE(stale.value("text").toString(),
                 QStringLiteral("This Magic edit was stopped or has finished. Stop now."));

        // Throwing the draft away closes its address too; the main project stays as it was.
        c->magic()->discardDraft();
        QCOMPARE(c->magic()->draftToken(), QString());
        bool closed = false;
        call(QStringLiteral("get_project"), {}, token, &closed);
        QVERIFY(closed);
        QCOMPARE(c->session().project().clips.size(), 0);
    }

    // The apply is ONE undo step of the main project, inside the same guards the local Magic keeps.
    void applyAndDiscard()
    {
        QVERIFY(c->magic()->openDraft());
        const QString token = c->magic()->draftToken();
        bool isError = false;
        call(QStringLiteral("add_title"), {{"text", QStringLiteral("One")}, {"start", 0}, {"duration", 2}},
             token, &isError);
        QVERIFY2(!isError, "add_title in the draft");
        const QString undoName = QStringLiteral("Magic — Test");
        QCOMPARE(c->magic()->applyDraft(undoName), true);
        QCOMPARE(c->session().project().clips.size(), 1);
        QCOMPARE(c->session().project().clips.first().text(), QStringLiteral("One"));
        QCOMPARE(c->session().undoName(), undoName);
        // One undo: the person's previous edit comes back exactly, and redo returns it once.
        QVERIFY(c->session().undo());
        QCOMPARE(c->session().project().clips.size(), 0);
        QVERIFY(c->session().redo());
        QCOMPARE(c->session().project().clips.size(), 1);

        // An applied run has no draft any more: its address answers stopped.
        c->magic()->discardDraft();
        bool stopped = false;
        call(QStringLiteral("get_project"), {}, token, &stopped);
        QVERIFY(stopped);
    }

    // The guards: a project that moved after the draft was taken leaves the draft out.
    void applyGuards()
    {
        QVERIFY(c->magic()->openDraft());
        const quint64 revision = c->session().revision();
        QVERIFY(!c->session().addMarker(1.0, QStringLiteral("After")).isEmpty());
        QVERIFY(c->session().revision() != revision);
        QCOMPARE(c->magic()->applyDraft(QStringLiteral("Magic — Test")), false);
        c->magic()->discardDraft();
        QCOMPARE(c->magic()->applyDraft(QStringLiteral("Magic — Test")), false);
    }

    // The CLI discovery probes what it finds and refuses what does not answer --version.
    void cliProbe()
    {
        const QString folder = QDir(temp.path()).absoluteFilePath(QStringLiteral("probe"));
        QVERIFY(QDir().mkpath(folder));
        QString path = folder + QStringLiteral("/fakecli");
        QString bad = folder + QStringLiteral("/failcli");
        const auto write = [](const QString &file, const QString &content) {
            QFile f(file);
            if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate))
                return false;
            return f.write(content.toUtf8()) == qint64(content.size());
        };
#ifdef Q_OS_WIN
        path += QStringLiteral(".cmd");
        bad += QStringLiteral(".cmd");
        QVERIFY2(write(path, QStringLiteral("@echo off\r\necho fake-agent 1.2.3\r\nexit /b 0\r\n")),
                 qPrintable(path));
        QVERIFY2(write(bad, QStringLiteral("@echo off\r\necho refused\r\nexit /b 1\r\n")),
                 qPrintable(bad));
#else
        QVERIFY2(write(path, QStringLiteral("#!/bin/sh\necho fake-agent 1.2.3\n")), qPrintable(path));
        QFile::setPermissions(path, QFile::permissions(path) | QFileDevice::ExeOwner | QFileDevice::ExeUser);
        QVERIFY2(write(bad, QStringLiteral("#!/bin/sh\necho refused\nexit 1\n")), qPrintable(bad));
        QFile::setPermissions(bad, QFile::permissions(bad) | QFileDevice::ExeOwner | QFileDevice::ExeUser);
#endif
        QString version;
        QVERIFY2(agentcli::probe(path, {}, &version), qPrintable(path + ": no version"));
        QCOMPARE(version, QStringLiteral("fake-agent 1.2.3"));
        QVERIFY(!agentcli::probe(bad, {}, &version)); // it ran, but did not answer 0 with text
        QVERIFY(!agentcli::probe(folder + QStringLiteral("/no-file"), {}, &version));
        QVERIFY(version.isEmpty());
        // Asking again is the same (the form is stateless).
        QVERIFY(agentcli::probe(path, {}, &version));
        // The state kinds of the API.
        QCOMPARE(agentcli::kindId(agentcli::Kind::Antigravity), QStringLiteral("agy"));
        QVERIFY(agentcli::kindOf(QStringLiteral("Claude")).has_value());
        QVERIFY(!agentcli::kindOf(QStringLiteral("weird")).has_value());
    }

    // The arguments of each agent, the replicas of Mac MagicAgent.launch, pinned as the tests see them.
    void agentArguments()
    {
        const QString url = QStringLiteral("http://127.0.0.1:47920/mcp?draft=abc123");
        const QStringList claude =
            agentcli::claudeArgs(QStringLiteral("{\"mcpServers\":{\"mogavideoedit\":{\"type\":\"http\",\"url\":\"%1\"}}}").arg(url),
                                 QStringLiteral("opus"), QStringLiteral("low"));
        QVERIFY(claude.contains(QStringLiteral("-p")));
        QVERIFY(claude.contains(QStringLiteral("--output-format")));
        QCOMPARE(claude.at(claude.indexOf(QStringLiteral("--output-format")) + 1), QStringLiteral("stream-json"));
        QVERIFY(claude.contains(QStringLiteral("--strict-mcp-config")));
        QCOMPARE(claude.at(claude.indexOf(QStringLiteral("--mcp-config")) + 1),
                 QStringLiteral("{\"mcpServers\":{\"mogavideoedit\":{\"type\":\"http\",\"url\":\"http://127.0.0.1:47920/mcp?draft=abc123\"}}}"));
        QVERIFY(claude.contains(QStringLiteral("--permission-mode")));
        QCOMPARE(claude.at(claude.indexOf(QStringLiteral("--permission-mode")) + 1), QStringLiteral("dontAsk"));
        QVERIFY(claude.contains(QStringLiteral("--tools")));
        QCOMPARE(claude.at(claude.indexOf(QStringLiteral("--tools")) + 1), QStringLiteral("WebSearch,WebFetch"));
        QVERIFY(claude.contains(QStringLiteral("--model")));
        QCOMPARE(claude.at(claude.indexOf(QStringLiteral("--model")) + 1), QStringLiteral("opus"));
        QVERIFY(claude.contains(QStringLiteral("--effort")));
        QCOMPARE(claude.at(claude.indexOf(QStringLiteral("--effort")) + 1), QStringLiteral("low"));

        const QStringList codex = agentcli::codexArgs(url, temp.path(), QStringLiteral("gpt-6-luna"), QStringLiteral("high"));
        QVERIFY(codex.contains(QStringLiteral("-s")));
        QCOMPARE(codex.at(codex.indexOf(QStringLiteral("-s")) + 1), QStringLiteral("read-only"));
        QVERIFY(codex.contains(QStringLiteral("-C")));
        QCOMPARE(codex.at(codex.indexOf(QStringLiteral("-C")) + 1), temp.path());
        QVERIFY(codex.contains(QStringLiteral("mcp_servers.mogavideoedit.url=\"http://127.0.0.1:47920/mcp?draft=abc123\"")));
        QVERIFY(codex.contains(QStringLiteral("mcp_servers.mogavideoedit.tool_timeout_sec=300")));
        QVERIFY(codex.contains(QStringLiteral("mcp_servers.mogavideoedit.startup_timeout_sec=30")));
        QVERIFY(codex.contains(QStringLiteral("approval_policy=\"never\"")));
        QVERIFY(codex.contains(QStringLiteral("-m")));
        QCOMPARE(codex.at(codex.indexOf(QStringLiteral("-m")) + 1), QStringLiteral("gpt-6-luna"));
        QVERIFY(codex.contains(QStringLiteral("model_reasoning_effort=\"high\"")));
        QCOMPARE(codex.last(), QStringLiteral("-")); // the brief rides in stdin

        const QStringList agy = agentcli::agyArgs(QStringLiteral("gemini-4-neon-medium"), QStringLiteral("You're the editor in MogaVideoEdit."));
        QCOMPARE(agy.at(agy.indexOf(QStringLiteral("--output-format")) + 1), QStringLiteral("stream-json"));
        QVERIFY(agy.contains(QStringLiteral("--dangerously-skip-permissions")));
        QVERIFY(agy.contains(QStringLiteral("--disable-slash-commands")));
        QCOMPARE(agy.at(agy.indexOf(QStringLiteral("--model")) + 1), QStringLiteral("gemini-4-neon-medium"));
        QVERIFY(agy.last().startsWith(QStringLiteral("-p=You're the editor")));

        // The word the status line says from the last tool the agent ran, as the Mac spells it.
        QCOMPARE(agentcli::doingWord(QStringLiteral("add_clip")), QStringLiteral("cutting"));
        QCOMPARE(agentcli::doingWord(QStringLiteral("look_at_media")), QStringLiteral("watching"));
        QCOMPARE(agentcli::doingWord(QStringLiteral("no_such_tool")), QStringLiteral("thinking"));
    }

    // The prompt history: last 20, each once, newest first, not an undoable edit, and it survives the
    // project file (the Mac reads the same magicHistory key, its date in Swift's reference seconds).
    void promptHistory()
    {
        // A baseline of one undo step, to prove the history is not an edit.
        QVERIFY(!c->session().addMarker(0.5, QStringLiteral("Baseline")).isEmpty());
        QVERIFY(c->session().canUndo());
        for (int i = 0; i < 25; ++i)
            c->session().recordMagicPrompt(QStringLiteral("prompt %1").arg(i), QStringLiteral("claude"));
        // The same prompt again only stays once (the last is a repeat of the first's text? no: 25
        // distinct prompts -> 20 kept, and the undo state is untouched).
        QCOMPARE(c->session().undoName(), QStringLiteral("Add marker"));
        QVERIFY(c->session().project().magicHistory.has_value());
        QCOMPARE(c->session().project().magicHistory->size(), 20);
        QCOMPARE(c->session().project().magicHistory->first().value("text").toString(),
                 QStringLiteral("prompt 24"));
        c->session().recordMagicPrompt(QStringLiteral("prompt 0"), QStringLiteral("claude"));
        QCOMPARE(c->session().project().magicHistory->size(), 20);
        QCOMPARE(c->session().project().magicHistory->first().value("text").toString(),
                 QStringLiteral("prompt 0"));
        const double date = c->session().project().magicHistory->first().value("date").toDouble();
        QVERIFY(date > 0); // seconds from Swift's reference date

        // Round trip through the projectio the Mac reads.
        QString error;
        const auto back = parseDocument(serializeDocument(c->session().document()), &error);
        QVERIFY2(back.has_value(), qPrintable(error));
        QVERIFY(back->project.magicHistory.has_value());
        QCOMPARE(back->project.magicHistory->size(), 20);

        // The magic tool of the live address reports the merged state (its keys as before, plus the
        // installed CLIs, read from what answered --version).
        bool isError = false;
        const QJsonObject state = call(QStringLiteral("magic"), {{"action", "status"}}, {}, &isError);
        QVERIFY2(!isError, qPrintable(QJsonDocument(state).toJson(QJsonDocument::Compact)));
        QVERIFY(state.contains("running") && state.contains("busy") && state.contains("stage")
                && state.contains("status") && state.contains("installed"));
        QVERIFY(state.value("installed").toObject().contains("claude"));
        // Stop through the same tool is a no-op with nothing running.
        const QJsonObject stopped = call(QStringLiteral("magic"), {{"action", "stop"}}, {}, &isError);
        QVERIFY2(!isError, "magic stop");
        QVERIFY(!stopped.contains("error"));
    }

private:
    ProjectController *c = nullptr;
    Tools *tools = nullptr;
    Server *server = nullptr;
    RecentProjects history{false};
    QTemporaryDir temp;
};

#include "tst_magic.moc"
QTEST_GUILESS_MAIN(TestMagic)
