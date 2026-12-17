#include "mcpdownload.h"

#include "probe.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHostAddress>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QRegularExpression>
#include <QTemporaryFile>

#include <memory>

namespace moga::mcp {
namespace {

bool loopback(const QString &host)
{
    const QHostAddress address(host);
    return host.compare(QLatin1String("localhost"), Qt::CaseInsensitive) == 0 || (!address.isNull() && address.isLoopback());
}

// Why this address may not be fetched; empty when it may. Also asked of every redirect.
QString refusal(const QUrl &url)
{
    const bool test = downloadLimits().allowLoopbackHttp && url.scheme() == QLatin1String("http") && loopback(url.host());
    if (!url.isValid() || url.host().isEmpty() || (url.scheme() != QLatin1String("https") && !test))
        return QStringLiteral("Use an https link to the audio file.");
    if (test)
        return {};
    // A literal address on this computer or its network is never a music site.
    const QHostAddress address(url.host());
    if (loopback(url.host()) || (!address.isNull() && (address.isLinkLocal() || address.isPrivateUse())))
        return QStringLiteral("That link points at this computer or its local network.");
    return {};
}

QString cleanName(const QString &name)
{
    static const QRegularExpression bad(QStringLiteral("[/\\\\:?%*|\"<>\\x00-\\x1f]"));
    QString t = name;
    t.replace(bad, QStringLiteral(" "));
    t = t.trimmed().left(80).trimmed();
    while (t.endsWith(QLatin1Char('.')))
        t.chop(1);
    return t.isEmpty() ? QStringLiteral("Music") : t;
}

QString extensionFor(const QUrl &url, const QString &mime)
{
    static const QStringList types{"mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac"};
    const QString ext = QFileInfo(url.path()).suffix().toLower();
    if (types.contains(ext))
        return ext;
    if (mime == QLatin1String("audio/mp4") || mime == QLatin1String("audio/x-m4a") || mime == QLatin1String("audio/aac"))
        return QStringLiteral("m4a");
    if (mime == QLatin1String("audio/wav") || mime == QLatin1String("audio/x-wav") || mime == QLatin1String("audio/wave"))
        return QStringLiteral("wav");
    if (mime == QLatin1String("audio/aiff") || mime == QLatin1String("audio/x-aiff"))
        return QStringLiteral("aiff");
    if (mime == QLatin1String("audio/flac") || mime == QLatin1String("audio/x-flac"))
        return QStringLiteral("flac");
    return QStringLiteral("mp3");
}

} // namespace

DownloadLimits &downloadLimits()
{
    static DownloadLimits limits;
    return limits;
}

void downloadAudio(const DownloadRequest &request, QObject *parent,
                   const std::function<void(const QString &, const QString &)> &done)
{
    if (const QString why = refusal(request.url); !why.isEmpty()) {
        done({}, why);
        return;
    }
    auto temp = std::make_shared<QTemporaryFile>();
    if (!temp->open()) {
        done({}, QStringLiteral("Couldn't make a temporary file."));
        return;
    }
    auto *manager = new QNetworkAccessManager(parent);
    QNetworkRequest get(request.url);
    get.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("MogaVideoEdit"));
    get.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::UserVerifiedRedirectPolicy);
    get.setMaximumRedirectsAllowed(8);
    get.setTransferTimeout(120000);
    QNetworkReply *reply = manager->get(get);
    auto stopped = std::make_shared<QString>(); // why this side gave the transfer up
    const qint64 cap = downloadLimits().maxBytes;
    const QString tooBig = QStringLiteral("That file is over %1 MB, too big for a music track.")
                               .arg(std::max<qint64>(1, downloadLimits().maxBytes / (1024 * 1024)));

    QObject::connect(reply, &QNetworkReply::redirected, reply, [reply, stopped](const QUrl &to) {
        const QString why = refusal(to);
        if (why.isEmpty()) {
            emit reply->redirectAllowed();
        } else {
            *stopped = why;
            reply->abort();
        }
    });
    const auto drain = [reply, temp, stopped, cap, tooBig] {
        if (!stopped->isEmpty())
            return;
        const qint64 declared = reply->header(QNetworkRequest::ContentLengthHeader).toLongLong();
        const QByteArray chunk = reply->readAll();
        if (declared > cap || temp->size() + chunk.size() > cap) {
            *stopped = tooBig;
            reply->abort();
        } else if (temp->write(chunk) != chunk.size()) {
            *stopped = QStringLiteral("Couldn't write the download to disk.");
            reply->abort();
        }
    };
    QObject::connect(reply, &QNetworkReply::readyRead, reply, drain);
    QObject::connect(reply, &QNetworkReply::finished, parent, [=] {
        drain();
        reply->deleteLater();
        manager->deleteLater();
        const auto fail = [&done](const QString &why) { done({}, why); };
        if (!stopped->isEmpty())
            return fail(*stopped);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (status && (status < 200 || status >= 300))
            return fail(QStringLiteral("The site answered %1; that link didn't give a file.").arg(status));
        if (reply->error() != QNetworkReply::NoError)
            return fail(QStringLiteral("Couldn't download it: %1").arg(reply->errorString()));
        const QString mime = reply->header(QNetworkRequest::ContentTypeHeader).toString().section(QLatin1Char(';'), 0, 0)
                                 .trimmed().toLower();
        if (mime.startsWith(QLatin1String("text/")) || mime.contains(QLatin1String("html")) || mime.contains(QLatin1String("json")))
            return fail(QStringLiteral("That link is a web page, not an audio file. Find the direct link to the file (it usually ends in .mp3 or .wav)."));
        temp->flush();
        if (temp->size() <= 0)
            return fail(QStringLiteral("The download was empty."));

        if (!QDir().mkpath(request.folder))
            return fail(QStringLiteral("Couldn't make the folder %1.").arg(request.folder));
        const QDir folder(request.folder);
        const QString ext = extensionFor(reply->url(), mime);
        const QString base = cleanName(request.name.isEmpty() ? QFileInfo(request.url.path()).completeBaseName() : request.name);
        QString path = folder.filePath(base + QLatin1Char('.') + ext);
        for (int n = 2; QFileInfo::exists(path); ++n)
            path = folder.filePath(QStringLiteral("%1 %2.%3").arg(base).arg(n).arg(ext));
        temp->close();
        if (!QFile::copy(temp->fileName(), path))
            return fail(QStringLiteral("Couldn't save it to %1.").arg(path));

        // Only keep it if it really is sound, at least a second long.
        QString error;
        const std::optional<MediaInfo> info = probeMedia(path, &error);
        if (!info || !info->hasAudio || info->duration < 1) {
            QFile::remove(path);
            return fail(QStringLiteral("That file isn't audio MogaVideoEdit can play. Find the direct link to an .mp3 or .wav."));
        }

        QFile sources(folder.filePath(QStringLiteral("Sources.txt")));
        if (sources.open(QIODevice::WriteOnly | QIODevice::Append)) {
            const auto given = [](const QString &s) { return s.isEmpty() ? QStringLiteral("not given") : s; };
            sources.write(QStringLiteral("%1\n  Downloaded: %2\n  File: %3\n  Found on: %4\n  Licence: %5\n\n")
                              .arg(QFileInfo(path).fileName(), QDateTime::currentDateTimeUtc().toString(Qt::ISODate),
                                   request.url.toString(), given(request.sourcePage), given(request.licence))
                              .toUtf8());
        }
        done(path, {});
    });
}

} // namespace moga::mcp
