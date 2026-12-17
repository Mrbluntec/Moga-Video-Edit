#pragma once

// Shared pieces of the MCP tool handlers (read.cpp, edit.cpp). Everything runs on the GUI thread:
// the server is a QTcpServer in that thread, so a handler may call ProjectController directly.

#include "mcptools.h"
#include "projectcontroller.h"
#include "renderer.h"

#include <QColor>
#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QThreadPool>

#include <cmath>
#include <functional>
#include <optional>

namespace moga::mcp {

using SyncHandler = std::function<QJsonValue(const QJsonObject &)>;
using AsyncHandler = std::function<void(const QJsonObject &, const Tools::Reply &)>;

struct Registry {
    QHash<QString, SyncHandler> sync;
    QHash<QString, AsyncHandler> async;
};

struct Context {
    explicit Context(ProjectController &controller) : c(controller) {}
    ProjectController &c;
    FrameRenderer renderer;
    struct LastExport {
        bool has = false;
        bool ok = false;
        QString path;
    } lastExport;
    QString exportPath; // of the export in flight

    const EditSession &s() const { return c.session(); }
    Composition view() const { return c.session().activeComposition(); }

    QObject jobs;     // where background results come back to, and what owns transfers
    QThreadPool pool; // declared after `jobs`: destroyed first, waiting for its work
};

void registerRead(Registry &registry, Context &ctx);
void registerEdit(Registry &registry, Context &ctx);
void registerFiles(Registry &registry, Context &ctx); // export_lottie, package_project

void registerSpeech(Registry &registry, Context &ctx); // get_transcript, set_captions, search_media
void registerMedia(Registry &registry, Context &ctx); // look_at, note, analyze, download
QString mediaNote(const MediaAsset &asset); // the note saved by note_media, empty when none or outdated

// --- Argument access (all throw ToolError) ---------------------------------------------------------
constexpr double kHuge = 1.0e7; // the cap of any number that has no range of its own

inline std::optional<double> optNumber(const QJsonObject &a, const char *key, double lo = -kHuge, double hi = kHuge)
{
    const QJsonValue v = a.value(QLatin1String(key));
    if (v.isUndefined() || v.isNull())
        return std::nullopt;
    if (!v.isDouble() || !std::isfinite(v.toDouble()))
        throw ToolError{QStringLiteral("%1 must be a number.").arg(QLatin1String(key))};
    const double n = v.toDouble();
    if (n < lo || n > hi)
        throw ToolError{QStringLiteral("%1 must be between %2 and %3.").arg(QLatin1String(key)).arg(lo).arg(hi)};
    return n;
}

inline double number(const QJsonObject &a, const char *key, double fallback, double lo = -kHuge, double hi = kHuge)
{
    return optNumber(a, key, lo, hi).value_or(fallback);
}

inline std::optional<QString> optString(const QJsonObject &a, const char *key)
{
    const QJsonValue v = a.value(QLatin1String(key));
    if (v.isUndefined() || v.isNull())
        return std::nullopt;
    if (!v.isString())
        throw ToolError{QStringLiteral("%1 must be a string.").arg(QLatin1String(key))};
    return v.toString();
}

inline QString requiredString(const QJsonObject &a, const char *key)
{
    const auto s = optString(a, key);
    if (!s || s->isEmpty())
        throw ToolError{QStringLiteral("%1 is needed.").arg(QLatin1String(key))};
    return *s;
}

inline std::optional<bool> optBool(const QJsonObject &a, const char *key)
{
    const QJsonValue v = a.value(QLatin1String(key));
    if (v.isUndefined() || v.isNull())
        return std::nullopt;
    if (!v.isBool())
        throw ToolError{QStringLiteral("%1 must be true or false.").arg(QLatin1String(key))};
    return v.toBool();
}

inline QStringList stringList(const QJsonObject &a, const char *key, int maxCount = 5000)
{
    QStringList out;
    const QJsonValue v = a.value(QLatin1String(key));
    if (v.isUndefined() || v.isNull())
        return out;
    if (!v.isArray())
        throw ToolError{QStringLiteral("%1 must be a list of strings.").arg(QLatin1String(key))};
    const QJsonArray arr = v.toArray();
    if (arr.size() > maxCount)
        throw ToolError{QStringLiteral("%1 has too many entries (max %2).").arg(QLatin1String(key)).arg(maxCount)};
    for (const QJsonValue &item : arr) {
        if (!item.isString())
            throw ToolError{QStringLiteral("%1 must be a list of strings.").arg(QLatin1String(key))};
        out << item.toString();
    }
    return out;
}

inline QColor hexColor(const QString &text)
{
    QString t = text.trimmed();
    if (!t.startsWith(QLatin1Char('#')))
        t.prepend(QLatin1Char('#'));
    const QColor color(t);
    if (!color.isValid())
        throw ToolError{QStringLiteral("%1 is not a hex colour like #FFFFFF.").arg(text)};
    return color;
}

inline QJsonObject object(const QJsonObject &a, const char *key)
{
    const QJsonValue v = a.value(QLatin1String(key));
    return v.isObject() ? v.toObject() : QJsonObject();
}

// --- Timeline lookups -------------------------------------------------------------------------------
QString trackLabel(const Composition &comp, const QString &trackId); // V1, A2 ... (empty when unknown)
QString resolveTrack(const Composition &comp, const QString &label); // a label or an id -> the id
const Clip *findClip(const Composition &comp, const QString &id);
Clip requireClip(Context &ctx, const QString &id);
QJsonObject clipJson(Context &ctx, const Composition &comp, const Clip &clip);
QJsonObject ok(QJsonObject extra = {});
QJsonValue colorJson(const QJsonValue &rgba);

// Selects exactly these clips in the controller (the editing calls act on the selection).
void selectOnly(Context &ctx, const QStringList &ids);

// One undo step around a run of setClipValue calls.
class EditScope {
public:
    EditScope(Context &ctx, const QString &name) : m_c(ctx.c) { m_c.beginEdit(name); }
    ~EditScope() { m_c.endEdit(); }
    EditScope(const EditScope &) = delete;
    EditScope &operator=(const EditScope &) = delete;

private:
    ProjectController &m_c;
};

// Moves a clip to `start` (and `track` when given) and keeps its length; returns the clip as it is now.
void placeClip(Context &ctx, const QString &clipId, std::optional<double> start, const QString &trackLabelOrId);
void setClipEnd(Context &ctx, const QString &clipId, double end);

QStringList clipIds(const Composition &comp);
QStringList newClipIds(const QStringList &before, const Composition &after);

} // namespace moga::mcp
