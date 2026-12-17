#include "transcripts.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMutex>
#include <QSaveFile>
#include <QStandardPaths>

#include <algorithm>

namespace moga {

QString Transcript::text() const
{
    QStringList out;
    for (const Word &w : words)
        out << w.text;
    return out.join(QLatin1Char(' '));
}

QList<Transcript::Sentence> Transcript::sentences(double gap) const
{
    QList<Sentence> out;
    for (const Word &w : words) {
        const bool ended = out.isEmpty() || out.last().text.endsWith('.') || out.last().text.endsWith('?')
            || out.last().text.endsWith('!');
        if (!ended && w.start - out.last().end < gap) {
            out.last().end = w.end;
            out.last().text += QLatin1Char(' ') + w.text;
        } else {
            out << Sentence{w.start, w.end, w.text};
        }
    }
    return out;
}

namespace {
QString token(const QString &word)
{
    QString out;
    for (const QChar c : word.toLower())
        if (c.isLetterOrNumber() || c == QLatin1Char('\''))
            out += c;
    return out;
}
} // namespace

QList<Transcript::Sentence> Transcript::occurrences(const QString &phrase) const
{
    QStringList want;
    for (const QString &w : phrase.split(QLatin1Char(' '), Qt::SkipEmptyParts))
        if (const QString t = token(w); !t.isEmpty())
            want << t;
    QList<Sentence> out;
    if (want.isEmpty())
        return out;
    QStringList have;
    for (const Word &w : words)
        have << token(w.text);
    for (qsizetype i = 0; i + want.size() <= have.size(); ++i) {
        if (have.mid(i, want.size()) != want)
            continue;
        QStringList around;
        for (qsizetype j = std::max<qsizetype>(0, i - 4); j < std::min(words.size(), i + want.size() + 5); ++j)
            around << words.at(j).text;
        out << Sentence{words.at(i).start, words.at(i + want.size() - 1).end, around.join(QLatin1Char(' '))};
    }
    return out;
}

namespace transcripts {
namespace {

QMutex mutex;
QHash<QString, std::optional<Transcript>> cache; // by cache file name, misses included

QString folder()
{
    const QString override = qEnvironmentVariable("MOGA_TRANSCRIPTS_DIR");
    return override.isEmpty()
        ? QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) + "/Transcripts"
        : override;
}

QString fileFor(const QString &path)
{
    const QFileInfo info(path);
    const QString key = QStringLiteral("%1|%2|%3").arg(info.absoluteFilePath()).arg(info.size())
                            .arg(info.lastModified().toMSecsSinceEpoch());
    return folder() + "/" + QString::fromLatin1(QCryptographicHash::hash(key.toUtf8(), QCryptographicHash::Sha1).toHex())
        + ".json";
}

} // namespace

QString sourcePath(const MediaAsset &asset)
{
    const QString original = asset.raw.value("mogaOriginalPath").toString();
    return original.isEmpty() ? asset.resolvedPath : original;
}

std::optional<Transcript> find(const MediaAsset &asset)
{
    const QString path = sourcePath(asset);
    if (path.isEmpty())
        return std::nullopt;
    const QString name = fileFor(path);
    const QMutexLocker lock(&mutex);
    if (const auto it = cache.constFind(name); it != cache.constEnd())
        return *it;
    std::optional<Transcript> out;
    QFile file(name);
    if (file.open(QIODevice::ReadOnly)) {
        const QJsonObject o = QJsonDocument::fromJson(file.readAll()).object();
        if (o.value("words").isArray()) {
            Transcript t;
            t.language = o.value("language").toString();
            for (const QJsonValue &v : o.value("words").toArray()) {
                const QJsonObject w = v.toObject();
                t.words << Transcript::Word{w.value("start").toDouble(), w.value("end").toDouble(),
                                            w.value("text").toString()};
            }
            out = t;
        }
    }
    cache.insert(name, out);
    return out;
}

bool put(const QString &path, const Transcript &t)
{
    const QString name = fileFor(path);
    QJsonArray words;
    for (const Transcript::Word &w : t.words)
        words.append(QJsonObject{{"start", w.start}, {"end", w.end}, {"text", w.text}});
    const QMutexLocker lock(&mutex);
    cache.insert(name, t);
    QDir().mkpath(folder());
    QSaveFile file(name);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    file.write(QJsonDocument(QJsonObject{{"words", words}, {"language", t.language}}).toJson(QJsonDocument::Compact));
    return file.commit();
}

} // namespace transcripts
} // namespace moga
