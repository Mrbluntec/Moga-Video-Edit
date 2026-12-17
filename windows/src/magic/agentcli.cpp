#include "agentcli.h"

#ifdef Q_OS_WIN
#include <qt_windows.h>
#endif

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QHash>
#include <QProcessEnvironment>
#include <QThread>

#include <mutex>

// One-to-one replica of the agent routes of Mac AgentConnect.swift, for Windows: PATH and the
// well-known install routes, each candidate verified with its own `--version` before it is believed.
namespace moga::agentcli {

QString kindId(Kind kind)
{
    switch (kind) {
    case Kind::Claude: return QStringLiteral("claude");
    case Kind::Codex: return QStringLiteral("codex");
    case Kind::Antigravity: return QStringLiteral("agy");
    }
    return {};
}

QString displayName(Kind kind)
{
    switch (kind) {
    case Kind::Claude: return QStringLiteral("Claude");
    case Kind::Codex: return QStringLiteral("Codex");
    case Kind::Antigravity: return QStringLiteral("Antigravity");
    }
    return {};
}

std::optional<Kind> kindOf(const QString &id)
{
    const QString t = id.trimmed().toLower();
    if (t == QLatin1String("claude"))
        return Kind::Claude;
    if (t == QLatin1String("codex") || t == QLatin1String("chatgpt"))
        return Kind::Codex;
    if (t == QLatin1String("agy") || t == QLatin1String("antigravity"))
        return Kind::Antigravity;
    return std::nullopt;
}

namespace {

struct Cache {
    std::mutex mutex;
    QHash<int, Found> verified; // int(Kind) -> what answered --version
};

Cache &cache()
{
    static Cache c;
    return c;
}

QStringList names(Kind kind)
{
    switch (kind) {
    case Kind::Claude: return {QStringLiteral("claude")};
    case Kind::Codex: return {QStringLiteral("codex")};
    case Kind::Antigravity: return {QStringLiteral("agy")};
    }
    return {};
}

// The routes a CLI could be at: PATH first, then the well-known install routes of each one. Only
// candidates that really exist are probed; the probe (not the route) decides, and a miss is "not
// installed", not an error.
QStringList candidates(Kind kind)
{
    QList<QString> folders;
    const QString paths = qEnvironmentVariable("PATH");
    if (!paths.isEmpty())
        for (const QString &item : paths.split(QDir::listSeparator(), Qt::SkipEmptyParts))
            folders << QDir::cleanPath(item.trimmed());
    const QString appData = qEnvironmentVariable("APPDATA");
    if (!appData.isEmpty())
        folders << appData + QStringLiteral("/npm");
    const QString localAppData = qEnvironmentVariable("LOCALAPPDATA");
    if (!localAppData.isEmpty())
        folders << localAppData + QStringLiteral("/Programs");
    folders << QDir::homePath() + QStringLiteral("/.local/bin");

    QStringList out;
    for (const QString &folder : folders) {
        if (folder.isEmpty())
            continue;
        for (const QString &name : names(kind))
            for (const QString &extension : {QStringLiteral(".exe"), QStringLiteral(".cmd"),
                                             QStringLiteral(".bat"), QString()}) {
                const QString full = folder + QLatin1Char('/') + name + extension;
                if (QFile::exists(full) && !out.contains(full))
                    out << full;
            }
    }
    return out;
}

bool isShim(const QString &path)
{
    // A .cmd/.bat shim may only be started by cmd.exe.
    return path.endsWith(QStringLiteral(".cmd"), Qt::CaseInsensitive)
        || path.endsWith(QStringLiteral(".bat"), Qt::CaseInsensitive);
}

// Blocking start -> wait -> one read, used by probe and runSync. Returns false when the program
// never started, its exit is not from a normal termination, or the cap ran out.
bool run(QProcess &process, int capMs, QString *output)
{
    if (!process.waitForStarted(2000)) {
        if (process.state() == QProcess::NotRunning)
            return false;
        // On some drivers the start only reports itself later; the cap below finishes it.
    }
    QElapsedTimer timer;
    timer.start();
    while (process.state() != QProcess::NotRunning) {
        if (!process.waitForFinished(200)) {
            if (timer.elapsed() > capMs) {
                process.kill();
                process.waitForFinished(2000);
                return false;
            }
            continue;
        }
    }
    if (process.state() != QProcess::NotRunning || process.exitStatus() != QProcess::NormalExit)
        return false;
    if (output) {
        const QString text = (process.readAllStandardOutput() + process.readAllStandardError()).trimmed();
        output->clear();
        if (!text.isEmpty())
            output->append(text.split(QLatin1Char('\n')).value(0).trimmed().left(120));
    }
    return process.exitCode() == 0;
}

} // namespace

Command launcherCommand(const QString &path)
{
    Command command;
    if (path.isEmpty() || !QFile::exists(path))
        return command; // not found: empty
    if (isShim(path)) {
        command.program = QStringLiteral("cmd.exe");
        command.args = {QStringLiteral("/c"), path};
    } else {
        command.program = path;
    }
    return command;
}

bool probe(const QString &program, const QStringList &prefix, QString *version)
{
    if (version)
        version->clear();
    if (program.isEmpty())
        return false;
    Command command = launcherCommand(program); // shims through cmd.exe, the rest directly
    if (command.program.isEmpty())
        return false; // the file is not there
    if (!prefix.isEmpty()) { // the caller's own launcher form wins
        command.program = prefix.first();
        command.args = prefix.mid(1) << program;
    }
    command.args.append(QStringLiteral("--version"));
    QProcess process;
    process.setProgram(command.program);
    process.setArguments(command.args);
    process.start();
    QString text;
    if (!run(process, 8000, &text) || text.isEmpty())
        return false;
    if (version)
        *version = text;
    return true;
}

int runSync(const QString &program, const QStringList &args)
{
    QProcess process;
    process.setProgram(program);
    process.setArguments(args);
    process.start();
    if (!run(process, 30000, nullptr))
        return -1;
    return process.exitCode();
}

std::optional<Found> find(Kind kind, bool refresh)
{
#ifndef Q_OS_WIN
    (void) kind;
    (void) refresh;
    return std::nullopt; // the app ships for Windows only; nothing is probed
#else
    if (!refresh) {
        std::lock_guard<std::mutex> lock(cache().mutex);
        const auto it = cache().verified.constFind(int(kind));
        if (it != cache().verified.constEnd())
            return it.value();
    } else {
        std::lock_guard<std::mutex> lock(cache().mutex);
        cache().verified.remove(int(kind));
    }
    for (const QString &candidate : candidates(kind)) {
        if (!QFile::exists(candidate))
            continue;
        QString version;
        if (!probe(candidate, {}, &version))
            continue;
        Found found;
        found.kind = kind;
        found.path = candidate;
        found.version = version;
        std::lock_guard<std::mutex> lock(cache().mutex);
        cache().verified.insert(int(kind), found);
        return found;
    }
    return std::nullopt;
#endif
}

bool available(Kind kind)
{
    std::lock_guard<std::mutex> lock(cache().mutex);
    return cache().verified.contains(int(kind));
}

QStringList claudeArgs(const QString &config, const QString &model, const QString &effort)
{
    // --output-format stream-json --verbose: one JSON object a line, what the run reads. The draft
    // server rides in --mcp-config and nothing else of Claude Code's configuration is trusted
    // (--strict-mcp-config): only Magic's tools plus web search and reading pages are allowed, the
    // four tools that would touch the person's own project or disk are turned down without asking,
    // and its own permission mode means nothing is asked of the person (Magic runs unwatched).
    QStringList args{
        QStringLiteral("-p"), QStringLiteral("--output-format"), QStringLiteral("stream-json"),
        QStringLiteral("--verbose"), QStringLiteral("--no-session-persistence"),
        QStringLiteral("--mcp-config"), config, QStringLiteral("--strict-mcp-config"),
        QStringLiteral("--permission-mode"), QStringLiteral("dontAsk"),
        QStringLiteral("--tools"), QStringLiteral("WebSearch,WebFetch"),
        QStringLiteral("--allowedTools"), QStringLiteral("mcp__mogavideoedit"),
        QStringLiteral("WebSearch"), QStringLiteral("WebFetch"),
        QStringLiteral("--disallowedTools"), QStringLiteral("mcp__mogavideoedit__auto_edit"),
        QStringLiteral("mcp__mogavideoedit__import_media"),
        QStringLiteral("mcp__mogavideoedit__save_project"),
        QStringLiteral("mcp__mogavideoedit__export"),
    };
    if (!model.isEmpty())
        args << QStringLiteral("--model") << model;
    if (!effort.isEmpty())
        args << QStringLiteral("--effort") << effort;
    return args;
}

QStringList codexArgs(const QString &url, const QString &folder, const QString &model, const QString &effort)
{
    // exec --json: one JSON object a line. --ephemeral keeps nothing; the sandbox stays read-only and
    // it agrees to nothing (approval never, the working folder is the fresh empty one); web search
    // stays available for music. The brief rides in stdin (the final "-").
    QStringList args{
        QStringLiteral("--search"), QStringLiteral("exec"), QStringLiteral("--json"),
        QStringLiteral("--ephemeral"), QStringLiteral("--skip-git-repo-check"),
        QStringLiteral("--ignore-user-config"), QStringLiteral("-s"), QStringLiteral("read-only"),
        QStringLiteral("-C"), folder,
        QStringLiteral("-c"), QStringLiteral("mcp_servers.mogavideoedit.url=\"%1\"").arg(url),
        QStringLiteral("-c"), QStringLiteral("mcp_servers.mogavideoedit.tool_timeout_sec=300"),
        QStringLiteral("-c"), QStringLiteral("mcp_servers.mogavideoedit.startup_timeout_sec=30"),
        QStringLiteral("-c"), QStringLiteral("approval_policy=\"never\""),
    };
    if (!model.isEmpty())
        args << QStringLiteral("-m") << model;
    if (!effort.isEmpty())
        args << QStringLiteral("-c") << QStringLiteral("model_reasoning_effort=\"%1\"").arg(effort);
    args << QStringLiteral("-");
    return args;
}

QStringList agyArgs(const QString &model, const QString &brief)
{
    // Mac MagicAgent.launch: the MCP server mogavideoedit is re-pointed at the draft before the run
    // (the runtime does it) and this CLI runs unwatched, its slash commands off; the model rides with
    // --model.
    QStringList args{
        QStringLiteral("--output-format"), QStringLiteral("stream-json"),
        QStringLiteral("--dangerously-skip-permissions"), QStringLiteral("--disable-slash-commands"),
    };
    if (!model.isEmpty())
        args << QStringLiteral("--model") << model;
    args << QStringLiteral("-p=%1").arg(brief);
    return args;
}

QString doingWord(const QString &tool)
{
    static const QHash<QString, QString> words = {
        {QStringLiteral("list_media"), QStringLiteral("reading")},
        {QStringLiteral("get_project"), QStringLiteral("reading")},
        {QStringLiteral("list_looks"), QStringLiteral("reading")},
        {QStringLiteral("look_at_media"), QStringLiteral("watching")},
        {QStringLiteral("note_media"), QStringLiteral("noting")},
        {QStringLiteral("analyze_media"), QStringLiteral("studying")},
        {QStringLiteral("get_transcript"), QStringLiteral("listening")},
        {QStringLiteral("add_clip"), QStringLiteral("cutting")},
        {QStringLiteral("trim_clip"), QStringLiteral("cutting")},
        {QStringLiteral("move_clip"), QStringLiteral("cutting")},
        {QStringLiteral("split_clip"), QStringLiteral("cutting")},
        {QStringLiteral("delete_clips"), QStringLiteral("cutting")},
        {QStringLiteral("set_sequence"), QStringLiteral("cutting")},
        {QStringLiteral("add_track"), QStringLiteral("cutting")},
        {QStringLiteral("set_grade"), QStringLiteral("grading")},
        {QStringLiteral("add_title"), QStringLiteral("titling")},
        {QStringLiteral("set_title_style"), QStringLiteral("titling")},
        {QStringLiteral("search_media"), QStringLiteral("searching")},
        {QStringLiteral("set_marker"), QStringLiteral("marking")},
        {QStringLiteral("delete_markers"), QStringLiteral("marking")},
        {QStringLiteral("set_in_out"), QStringLiteral("marking")},
        {QStringLiteral("set_transform"), QStringLiteral("editing")},
        {QStringLiteral("freeze_frame"), QStringLiteral("editing")},
        {QStringLiteral("reverse_clip"), QStringLiteral("editing")},
        {QStringLiteral("detach_audio"), QStringLiteral("editing")},
        {QStringLiteral("duplicate_clip"), QStringLiteral("editing")},
        {QStringLiteral("add_solid"), QStringLiteral("editing")},
        {QStringLiteral("set_solid_color"), QStringLiteral("editing")},
        {QStringLiteral("set_track"), QStringLiteral("editing")},
        {QStringLiteral("set_audio"), QStringLiteral("finishing")},
        {QStringLiteral("set_transition"), QStringLiteral("finishing")},
        {QStringLiteral("get_frame"), QStringLiteral("checking")},
        {QStringLiteral("playback"), QStringLiteral("checking")},
        {QStringLiteral("history"), QStringLiteral("checking")},
    };
    return words.value(tool, QStringLiteral("thinking"));
}

quint64 assignJob(const QProcess &process)
{
#ifdef Q_OS_WIN
    if (process.state() != QProcess::Running)
        return 0;
    const quint32 pid = quint32(process.processId());
    if (pid == 0)
        return 0;
    HANDLE handle = OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE, FALSE, pid);
    if (!handle)
        return 0;
    HANDLE job = CreateJobObjectW(nullptr, nullptr);
    if (job) {
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof(limits))
            || !AssignProcessToJobObject(job, handle)) {
            CloseHandle(job);
            job = nullptr;
        }
    }
    CloseHandle(handle);
    return reinterpret_cast<quint64>(job);
#else
    (void) process;
    return 0;
#endif
}

bool killJob(quint64 job)
{
#ifdef Q_OS_WIN
    if (!job)
        return false;
    HANDLE handle = reinterpret_cast<HANDLE>(job);
    const bool killed = TerminateJobObject(handle, quint32(-1)) != 0;
    CloseHandle(handle);
    return killed;
#else
    (void) job;
    return false;
#endif
}

} // namespace moga::agentcli
