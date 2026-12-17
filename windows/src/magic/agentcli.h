#pragma once

#include <QProcess>
#include <QString>
#include <QStringList>

#include <optional>

// The programs an external agent of Magic runs on this computer (Mac MCP/AgentConnect.swift, only the
// CLI half: its app routes do not apply to Windows). Each CLI is found by PATH and the well-known
// install routes of Windows, and every candidate is verified by actually running `--version`; one
// that doesn't answer is not assumed. With none found the state is "not installed", not an error.
//
// A stopped run leaves its whole process tree dead: the process is put in a fresh Win32 Job object
// when it starts, and stopping is TerminateJobObject (children and grandchildren included; killing
// the QProcess alone would not).
namespace moga::agentcli {

enum class Kind { Claude, Codex, Antigravity };

QString kindId(Kind kind);      // the id the API speaks: "claude", "codex", "agy"
QString displayName(Kind kind); // "Claude", "Codex", "Antigravity"
std::optional<Kind> kindOf(const QString &id);

struct Found {
    Kind kind = Kind::Claude;
    QString path;    // the launcher found (claude.exe, claude.cmd, agy.exe…)
    QString version; // what `--version` printed, first line
};

// One program to launch: `prefix` holds what has to run before it (a .cmd/.bat shim is started by
// cmd.exe; the path itself comes in `program`), so the caller passes prefix and program as given.
struct Command {
    QString program;
    QStringList args; // the prefix of shims ("cmd", "/c") or the run's own arguments
};

// Finds and verifies the CLI of `kind`. What verifies this run is cached; `refresh` throws the cache
// away first. On a non-Windows build it returns nullopt without a probe.
std::optional<Found> find(Kind kind, bool refresh = false);
bool available(Kind kind); // found and verified, as the cache knows it now

// How to start a launcher: shims (.cmd/.bat) go through cmd.exe, the rest directly. Empty when the
// file does not exist.
Command launcherCommand(const QString &path);

// Runs `program --version` (the shim form included through a prefix) and says whether it answered:
// exit code 0 and some text read back. Blocking, safe on worker threads; ~8 s cap.
bool probe(const QString &program, const QStringList &prefix = {}, QString *version = nullptr);

// Blocking run to the end (null output, ~30 s cap), for `agy mcp add …`; -1 when it did not run to
// completion with code 0.
int runSync(const QString &program, const QStringList &args);

// The arguments of a Magic run, replicas of Mac MagicAgent.launch. `config` is the literal of the
// `--mcp-config` of Claude Code; `url` is the endpoint of the draft the agent edits, `folder` the
// empty working folder of the run. Claude and Codex read their brief from stdin, so it is not here;
// `agy` carries it in the argument line.
QStringList claudeArgs(const QString &config, const QString &model = {}, const QString &effort = {});
QStringList codexArgs(const QString &url, const QString &folder, const QString &model = {},
                      const QString &effort = {});
QStringList agyArgs(const QString &model = {}, const QString &brief = {});

// What the agent is up to from the last tool it ran ("cutting", "checking"…), as the Mac says it.
QString doingWord(const QString &tool);

// The Win32 Job object of a run. `assignJob` puts the running process (and everything it spawns) in
// a fresh Job; `killJob` finishes it, tree and all. They return 0/false outside Windows.
quint64 assignJob(const QProcess &process);
bool killJob(quint64 job);

} // namespace moga::agentcli
