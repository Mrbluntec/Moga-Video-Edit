#include "projectio.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonValue>
#include <QSaveFile>

#include <cmath>

namespace moga {
namespace {

// Bounds that no real project reaches; anything outside them is treated as damage.
constexpr double kMaxSeconds = 1e8;
constexpr double kMaxFps = 1000;
constexpr int kMaxDimension = 65536;
constexpr double kMaxSpeed = 10000;
constexpr double kMaxDecibels = 1000;
constexpr qsizetype kMaxTracks = 2000;
constexpr qsizetype kMaxItems = 200000;

QString str(const char *s) { return QString::fromLatin1(s); }

// ---------------------------------------------------------------------------------------------
// Reading. The first problem found is kept; later reads return defaults and are discarded.

struct Errors {
    QString message;
    bool failed() const { return !message.isEmpty(); }
};

class Reader {
public:
    Reader(QJsonObject object, QString where, Errors &errors)
        : m_object(std::move(object)), m_where(std::move(where)), m_errors(errors)
    {
    }

    const QJsonObject &object() const { return m_object; }
    QString where(const char *key) const { return m_where + QLatin1Char('.') + str(key); }

    void fail(const char *key, const QString &what) const
    {
        if (!m_errors.failed())
            m_errors.message = where(key) + QStringLiteral(": ") + what;
    }

    bool has(const char *key) const
    {
        const QJsonValue v = m_object.value(QLatin1String(key));
        return !v.isUndefined() && !v.isNull();
    }

    QString string(const char *key) const
    {
        const QJsonValue v = m_object.value(QLatin1String(key));
        if (!v.isString())
            fail(key, QStringLiteral("missing or not text"));
        return v.toString();
    }

    QString id(const char *key) const
    {
        const QString s = string(key);
        if (s.isEmpty() || s.size() > 64)
            fail(key, QStringLiteral("invalid identifier"));
        return s;
    }

    bool boolean(const char *key) const
    {
        const QJsonValue v = m_object.value(QLatin1String(key));
        if (!v.isBool())
            fail(key, QStringLiteral("missing or not true/false"));
        return v.toBool();
    }

    double number(const char *key, double min, double max) const
    {
        const QJsonValue v = m_object.value(QLatin1String(key));
        if (!v.isDouble()) {
            fail(key, QStringLiteral("missing or not a number"));
            return min > 0 ? min : 0;
        }
        const double d = v.toDouble();
        if (!std::isfinite(d) || d < min || d > max) {
            fail(key, QStringLiteral("number out of range (%1)").arg(d));
            return min > 0 ? min : 0;
        }
        return d;
    }

    int integer(const char *key, int min, int max) const
    {
        const double d = number(key, min, max);
        if (d != std::floor(d))
            fail(key, QStringLiteral("expected a whole number"));
        return static_cast<int>(d);
    }

    bool boolOr(const char *key, bool fallback) const { return has(key) ? boolean(key) : fallback; }
    double numberOr(const char *key, double fallback, double min, double max) const
    {
        return has(key) ? number(key, min, max) : fallback;
    }
    std::optional<QString> optionalId(const char *key) const
    {
        return has(key) ? std::optional<QString>(id(key)) : std::nullopt;
    }

    QJsonObject child(const char *key) const
    {
        const QJsonValue v = m_object.value(QLatin1String(key));
        if (!v.isObject())
            fail(key, QStringLiteral("missing or not an object"));
        return v.toObject();
    }

    template <typename T, typename Parse>
    QList<T> list(const char *key, qsizetype limit, Parse parse) const
    {
        QList<T> out;
        const QJsonValue v = m_object.value(QLatin1String(key));
        if (!v.isArray()) {
            fail(key, QStringLiteral("missing or not a list"));
            return out;
        }
        const QJsonArray array = v.toArray();
        if (array.size() > limit) {
            fail(key, QStringLiteral("too many items (%1)").arg(array.size()));
            return out;
        }
        out.reserve(array.size());
        for (qsizetype i = 0; i < array.size() && !m_errors.failed(); ++i) {
            const QString at = where(key) + QStringLiteral("[%1]").arg(i);
            if (!array.at(i).isObject()) {
                m_errors.message = at + QStringLiteral(": not an object");
                break;
            }
            out.append(parse(Reader(array.at(i).toObject(), at, m_errors)));
        }
        return out;
    }

    Reader nested(const char *key) const { return Reader(child(key), where(key), m_errors); }

private:
    QJsonObject m_object;
    QString m_where;
    Errors &m_errors;
};

Track readTrack(const Reader &r)
{
    Track t;
    t.raw = r.object();
    t.id = r.id("id");
    t.kind = r.string("kind");
    if (t.kind != QLatin1String("video") && t.kind != QLatin1String("audio"))
        r.fail("kind", QStringLiteral("unknown track kind"));
    t.hidden = r.boolOr("hidden", false);
    t.muted = r.boolOr("muted", false);
    t.solo = r.boolOr("solo", false);
    t.locked = r.boolOr("locked", false);
    t.gainDB = r.numberOr("gainDB", 0, -kMaxDecibels, kMaxDecibels);
    t.duckUnder = r.optionalId("duckUnder");
    t.duckDB = r.numberOr("duckDB", -12, -kMaxDecibels, kMaxDecibels);
    return t;
}

Transition readTransition(const Reader &r)
{
    Transition t;
    t.raw = r.object();
    t.kind = r.string("kind");
    t.duration = r.number("duration", 0, kMaxSeconds);
    return t;
}

Clip readClip(const Reader &r)
{
    Clip c;
    c.raw = r.object();
    c.id = r.id("id");
    c.trackId = r.id("trackID");
    c.kind = r.string("kind");
    c.assetId = r.optionalId("assetID");
    c.start = r.number("start", -kMaxSeconds, kMaxSeconds);
    c.duration = r.number("duration", 0, kMaxSeconds);
    c.sourceStart = r.number("sourceStart", -kMaxSeconds, kMaxSeconds);
    c.speed = r.number("speed", 0, kMaxSpeed);
    c.fadeIn = r.number("fadeIn", 0, kMaxSeconds);
    c.fadeOut = r.number("fadeOut", 0, kMaxSeconds);
    c.gainDB = r.number("gainDB", -kMaxDecibels, kMaxDecibels);
    c.linkId = r.optionalId("linkID");
    if (r.has("transitionIn"))
        c.transitionIn = readTransition(r.nested("transitionIn"));
    c.precompId = r.optionalId("precompID");
    return c;
}

Marker readMarker(const Reader &r)
{
    Marker m;
    m.raw = r.object();
    m.id = r.id("id");
    m.time = r.number("time", -kMaxSeconds, kMaxSeconds);
    m.name = r.string("name");
    m.tint = r.string("tint");
    return m;
}

MediaAsset readAsset(const Reader &r)
{
    MediaAsset a;
    a.raw = r.object();
    a.id = r.id("id");
    a.path = r.string("path");
    if (r.has("relativePath"))
        a.relativePath = r.string("relativePath");
    a.name = r.string("name");
    a.kind = r.string("kind");
    a.duration = r.number("duration", 0, 1e12);
    a.width = r.integer("width", 0, 1000000);
    a.height = r.integer("height", 0, 1000000);
    a.fps = r.number("fps", 0, 1e6);
    a.hasAudio = r.boolean("hasAudio");
    return a;
}

std::optional<QList<Marker>> readMarkers(const Reader &r)
{
    if (!r.has("markers"))
        return std::nullopt;
    return r.list<Marker>("markers", kMaxItems, readMarker);
}

Composition readComposition(const Reader &r)
{
    Composition c;
    c.raw = r.object();
    c.id = r.id("id");
    c.name = r.string("name");
    c.width = r.integer("width", 1, kMaxDimension);
    c.height = r.integer("height", 1, kMaxDimension);
    c.fps = r.number("fps", 0.001, kMaxFps);
    c.videoTracks = r.list<Track>("videoTracks", kMaxTracks, readTrack);
    c.audioTracks = r.list<Track>("audioTracks", kMaxTracks, readTrack);
    c.clips = r.list<Clip>("clips", kMaxItems, readClip);
    c.markers = readMarkers(r);
    return c;
}

Project readProject(const Reader &r)
{
    Project p;
    p.raw = r.object();
    p.width = r.integer("width", 1, kMaxDimension);
    p.height = r.integer("height", 1, kMaxDimension);
    p.fps = r.number("fps", 0.001, kMaxFps);
    if (r.has("hdr"))
        p.hdr = r.boolean("hdr");
    p.settingsLocked = r.boolean("settingsLocked");
    p.videoTracks = r.list<Track>("videoTracks", kMaxTracks, readTrack);
    p.audioTracks = r.list<Track>("audioTracks", kMaxTracks, readTrack);
    p.clips = r.list<Clip>("clips", kMaxItems, readClip);
    p.assets = r.list<MediaAsset>("assets", kMaxItems, readAsset);
    p.markers = readMarkers(r);
    if (r.has("inPoint"))
        p.inPoint = r.number("inPoint", -kMaxSeconds, kMaxSeconds);
    if (r.has("outPoint"))
        p.outPoint = r.number("outPoint", -kMaxSeconds, kMaxSeconds);
    if (r.has("compositions"))
        p.compositions = r.list<Composition>("compositions", kMaxTracks, readComposition);
    p.activeCompId = r.optionalId("activeCompID");
    if (r.has("mainCompSnapshot"))
        p.mainCompSnapshot = readComposition(r.nested("mainCompSnapshot"));
    if (const QJsonArray history = r.object().value(QLatin1String("magicHistory")).toArray();
        !history.isEmpty() && history.size() <= 200) {
        QList<QJsonObject> entries;
        for (const QJsonValue &value : history)
            if (const QJsonObject entry = value.toObject(); !entry.value("text").toString().isEmpty())
                entries.append(entry);
        if (!entries.isEmpty())
            p.magicHistory = entries;
    }
    return p;
}

// ---------------------------------------------------------------------------------------------
// Writing. A key is touched only when the model disagrees with what the original object holds.

void put(QJsonObject &o, const char *key, const QJsonValue &value)
{
    const QLatin1String k(key);
    if (o.value(k) != value)
        o.insert(k, value);
}

// For fields with a default: an absent key stays absent while the value is still the default.
void putDefaulted(QJsonObject &o, const char *key, const QJsonValue &value, const QJsonValue &fallback)
{
    if (!o.contains(QLatin1String(key)) && value == fallback)
        return;
    put(o, key, value);
}

template <typename T>
void putOptional(QJsonObject &o, const char *key, const std::optional<T> &value)
{
    if (value)
        put(o, key, QJsonValue(*value));
    else if (!o.value(QLatin1String(key)).isNull())
        o.remove(QLatin1String(key));
}

QJsonObject write(const Track &t)
{
    QJsonObject o = t.raw;
    put(o, "id", t.id);
    put(o, "kind", t.kind);
    putDefaulted(o, "hidden", t.hidden, false);
    putDefaulted(o, "muted", t.muted, false);
    putDefaulted(o, "solo", t.solo, false);
    putDefaulted(o, "locked", t.locked, false);
    putDefaulted(o, "gainDB", t.gainDB, 0.0);
    putOptional(o, "duckUnder", t.duckUnder);
    putDefaulted(o, "duckDB", t.duckDB, -12.0);
    return o;
}

QJsonObject write(const Transition &t)
{
    QJsonObject o = t.raw;
    put(o, "kind", t.kind);
    put(o, "duration", t.duration);
    return o;
}

QJsonObject write(const Clip &c)
{
    QJsonObject o = c.raw;
    put(o, "id", c.id);
    put(o, "trackID", c.trackId);
    put(o, "kind", c.kind);
    putOptional(o, "assetID", c.assetId);
    put(o, "start", c.start);
    put(o, "duration", c.duration);
    put(o, "sourceStart", c.sourceStart);
    put(o, "speed", c.speed);
    put(o, "fadeIn", c.fadeIn);
    put(o, "fadeOut", c.fadeOut);
    put(o, "gainDB", c.gainDB);
    putOptional(o, "linkID", c.linkId);
    if (c.transitionIn)
        put(o, "transitionIn", write(*c.transitionIn));
    else if (!o.value(QLatin1String("transitionIn")).isNull())
        o.remove(QLatin1String("transitionIn"));
    putOptional(o, "precompID", c.precompId);
    return o;
}

QJsonObject write(const Marker &m)
{
    QJsonObject o = m.raw;
    put(o, "id", m.id);
    put(o, "time", m.time);
    put(o, "name", m.name);
    put(o, "tint", m.tint);
    return o;
}

QJsonObject write(const MediaAsset &a)
{
    QJsonObject o = a.raw;
    put(o, "id", a.id);
    put(o, "path", a.path);
    putOptional(o, "relativePath", a.relativePath);
    put(o, "name", a.name);
    put(o, "kind", a.kind);
    put(o, "duration", a.duration);
    put(o, "width", a.width);
    put(o, "height", a.height);
    put(o, "fps", a.fps);
    put(o, "hasAudio", a.hasAudio);
    return o;
}

QJsonObject write(const Composition &c);

template <typename T>
QJsonArray writeList(const QList<T> &items)
{
    QJsonArray array;
    for (const T &item : items)
        array.append(write(item));
    return array;
}

template <typename T>
void putOptionalList(QJsonObject &o, const char *key, const std::optional<QList<T>> &items)
{
    if (items)
        put(o, key, writeList(*items));
    else if (!o.value(QLatin1String(key)).isNull())
        o.remove(QLatin1String(key));
}

QJsonObject write(const Composition &c)
{
    QJsonObject o = c.raw;
    put(o, "id", c.id);
    put(o, "name", c.name);
    put(o, "width", c.width);
    put(o, "height", c.height);
    put(o, "fps", c.fps);
    put(o, "videoTracks", writeList(c.videoTracks));
    put(o, "audioTracks", writeList(c.audioTracks));
    put(o, "clips", writeList(c.clips));
    putOptionalList(o, "markers", c.markers);
    return o;
}

QJsonObject write(const Project &p)
{
    QJsonObject o = p.raw;
    put(o, "width", p.width);
    put(o, "height", p.height);
    put(o, "fps", p.fps);
    putOptional(o, "hdr", p.hdr);
    put(o, "settingsLocked", p.settingsLocked);
    put(o, "videoTracks", writeList(p.videoTracks));
    put(o, "audioTracks", writeList(p.audioTracks));
    put(o, "clips", writeList(p.clips));
    put(o, "assets", writeList(p.assets));
    putOptionalList(o, "markers", p.markers);
    putOptional(o, "inPoint", p.inPoint);
    putOptional(o, "outPoint", p.outPoint);
    putOptionalList(o, "compositions", p.compositions);
    putOptional(o, "activeCompID", p.activeCompId);
    if (p.mainCompSnapshot)
        put(o, "mainCompSnapshot", write(*p.mainCompSnapshot));
    else if (!o.value(QLatin1String("mainCompSnapshot")).isNull())
        o.remove(QLatin1String("mainCompSnapshot"));
    if (p.magicHistory && !p.magicHistory->isEmpty()) {
        QJsonArray entries;
        for (const QJsonObject &entry : *p.magicHistory)
            entries.append(entry);
        put(o, "magicHistory", entries);
    } else if (!o.value(QLatin1String("magicHistory")).isNull()) {
        o.remove(QLatin1String("magicHistory"));
    }
    return o;
}

// ---------------------------------------------------------------------------------------------
// Media paths

bool isNetworkPath(const QString &path)
{
    return path.startsWith(QLatin1String("//")) || path.startsWith(QLatin1String("\\\\"));
}

// An absolute path this machine may safely probe. On Windows a macOS "/Users/..." path is foreign
// (it would resolve against the current drive), and probing a UNC path named by an untrusted file
// would send the user's credentials to that server.
bool isLocalAbsolute(const QString &path)
{
    if (path.isEmpty() || isNetworkPath(path))
        return false;
#ifdef Q_OS_WIN
    if (path.startsWith(QLatin1Char('/')) || path.startsWith(QLatin1Char('\\')))
        return false;
#endif
    return QDir::isAbsolutePath(path);
}

// `relative` seen from `baseDir`; empty when it is not a usable relative path.
QString joinRelative(const QString &baseDir, const QString &relative)
{
    if (baseDir.isEmpty() || relative.isEmpty() || isNetworkPath(relative) || QDir::isAbsolutePath(relative))
        return {};
    return QDir::cleanPath(baseDir + QLatin1Char('/') + relative);
}

// macOS file names may be stored decomposed; copies made on other systems may not be.
QString existing(const QString &candidate)
{
    if (candidate.isEmpty())
        return {};
    const QString forms[] = {candidate,
                             candidate.normalized(QString::NormalizationForm_C),
                             candidate.normalized(QString::NormalizationForm_D)};
    for (const QString &path : forms)
        if (QFileInfo::exists(path))
            return path;
    return {};
}

QString locate(const QString &path, const std::optional<QString> &relativePath, const QString &projectDir)
{
    if (isLocalAbsolute(path)) {
        const QString found = existing(path);
        if (!found.isEmpty())
            return found;
    }
    return relativePath ? existing(joinRelative(projectDir, *relativePath)) : QString();
}

QString canonical(const QString &path)
{
    const QString c = QFileInfo(path).canonicalFilePath();
    return c.isEmpty() ? QDir::cleanPath(QFileInfo(path).absoluteFilePath()) : c;
}

// The new relativePath of one file or folder, or nullopt if none can express it (another drive).
std::optional<QString> restamp(const QString &path, const std::optional<QString> &oldRelative,
                               const QString &oldDir, const QString &newDir)
{
    QString target = locate(path, oldRelative, oldDir);
    if (target.isEmpty() && oldRelative)
        target = joinRelative(oldDir, *oldRelative); // offline: keep pointing at the same place
    if (target.isEmpty() && isLocalAbsolute(path))
        target = path;
    if (target.isEmpty())
        return oldRelative;
    const QString relative = QDir(newDir).relativeFilePath(canonical(target));
    if (QDir::isAbsolutePath(relative))
        return std::nullopt;
    return relative;
}

void restampProject(Project &project, const QString &oldDir, const QString &newDir)
{
    for (MediaAsset &a : project.assets)
        a.relativePath = restamp(a.path, a.relativePath, oldDir, newDir);

    // Folders are not modeled yet, but their relativePath has to follow the project too.
    if (!project.raw.value(QLatin1String("folders")).isArray())
        return;
    QJsonArray folders = project.raw.value(QLatin1String("folders")).toArray();
    for (qsizetype i = 0; i < folders.size(); ++i) {
        QJsonObject folder = folders.at(i).toObject();
        const QString path = folder.value(QLatin1String("path")).toString();
        if (path.isEmpty())
            continue;
        std::optional<QString> old;
        if (folder.value(QLatin1String("relativePath")).isString())
            old = folder.value(QLatin1String("relativePath")).toString();
        putOptional(folder, "relativePath", restamp(path, old, oldDir, newDir));
        folders.replace(i, folder);
    }
    project.raw.insert(QLatin1String("folders"), folders);
}

void setError(QString *error, const QString &message)
{
    if (error)
        *error = message;
}

} // namespace

bool isProjectFile(const QString &path)
{
    const QString suffix = QFileInfo(path).suffix().toLower();
    return suffix == QLatin1String("mogaproj") || suffix == QLatin1String("room")
        || suffix == QLatin1String("cutplay");
}

std::optional<Document> parseDocument(const QByteArray &json, QString *error)
{
    QJsonParseError parseError;
    const QJsonDocument parsed = QJsonDocument::fromJson(json, &parseError);
    if (parseError.error != QJsonParseError::NoError) {
        setError(error, QStringLiteral("Damaged JSON at position %1: %2")
                            .arg(parseError.offset)
                            .arg(parseError.errorString()));
        return std::nullopt;
    }
    if (!parsed.isObject()) {
        setError(error, QStringLiteral("The file is not a project: the root object is missing."));
        return std::nullopt;
    }

    Errors errors;
    const Reader root(parsed.object(), QStringLiteral("documento"), errors);
    Document document;
    document.raw = parsed.object();
    document.version = root.integer("version", 1, 1000000);
    if (!errors.failed() && document.version != 1)
        root.fail("version", QStringLiteral("version %1 is not supported (only 1)").arg(document.version));
    if (!errors.failed())
        document.project = readProject(root.nested("project"));
    if (errors.failed()) {
        setError(error, errors.message);
        return std::nullopt;
    }
    return document;
}

QByteArray serializeDocument(const Document &document)
{
    QJsonObject root = document.raw;
    put(root, "version", document.version);
    put(root, "project", write(document.project));
    return QJsonDocument(root).toJson(QJsonDocument::Compact);
}

int resolveMedia(Project &project, const QString &projectDir)
{
    int offline = 0;
    for (MediaAsset &a : project.assets) {
        a.resolvedPath = locate(a.path, a.relativePath, projectDir);
        if (a.resolvedPath.isEmpty())
            ++offline;
    }
    return offline;
}

std::optional<Document> loadProject(const QString &filePath, QString *error)
{
    const QFileInfo info(filePath);
    if (!info.isFile()) {
        setError(error, QStringLiteral("The file does not exist: %1").arg(filePath));
        return std::nullopt;
    }
    QFile file(filePath);
    if (!file.open(QIODevice::ReadOnly)) {
        setError(error, QStringLiteral("Cannot open: %1").arg(file.errorString()));
        return std::nullopt;
    }
    if (file.size() > kMaxProjectBytes) {
        setError(error, QStringLiteral("The file is too large to be a project."));
        return std::nullopt;
    }
    std::optional<Document> document = parseDocument(file.readAll(), error);
    if (document)
        resolveMedia(document->project, info.absolutePath());
    return document;
}

bool saveProject(Document &document, const QString &filePath, const QString &previousDir, QString *error)
{
    const QString newDir = canonical(QFileInfo(filePath).absolutePath());
    Document copy = document;
    if (!previousDir.isEmpty() && canonical(previousDir) != newDir)
        restampProject(copy.project, canonical(previousDir), newDir);

    const QByteArray bytes = serializeDocument(copy);
    QSaveFile file(filePath);
    if (!file.open(QIODevice::WriteOnly) || file.write(bytes) != bytes.size() || !file.commit()) {
        setError(error, QStringLiteral("Cannot save: %1").arg(file.errorString()));
        return false;
    }
    resolveMedia(copy.project, newDir);
    document = std::move(copy);
    return true;
}

} // namespace moga
