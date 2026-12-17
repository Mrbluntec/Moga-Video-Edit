#pragma once
#include <QDesktopServices>
#include <QFileInfo>
#include <QSettings>
#include <QUrl>
#include <QDateTime>

class RecentProjects final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList items READ list NOTIFY changed)
public:
    explicit RecentProjects(bool enabled) : enabled_(enabled) {}
    Q_INVOKABLE QVariantList list() const {
        QVariantList result;
        if (!enabled_) return result;
        for (const auto &path : QSettings().value("recentProjects").toStringList()) {
            QFileInfo file(path);
            result.append(QVariantMap{{"name", file.completeBaseName()}, {"path", path},
                {"ext", file.suffix().toUpper()}, {"missing", !file.isFile()},
                {"detail", file.isFile() ? file.lastModified().toString("dd MMM yyyy  HH:mm") : QStringLiteral("Missing file")}});
        }
        return result;
    }
    Q_INVOKABLE void record(const QUrl &url) {
        if (!enabled_ || !url.isLocalFile()) return;
        QSettings settings;
        auto paths = settings.value("recentProjects").toStringList();
        if (!paths.isEmpty() && paths.first() == url.toLocalFile())
            return;
        paths.removeAll(url.toLocalFile());
        paths.prepend(url.toLocalFile());
        settings.setValue("recentProjects", paths.mid(0, 20));
        emit changed();
    }
    Q_INVOKABLE QUrl local(const QString &path) const { return QUrl::fromLocalFile(path); }
    Q_INVOKABLE void reveal(const QString &path) const {
        QDesktopServices::openUrl(local(QFileInfo(path).absolutePath()));
    }
    Q_INVOKABLE void clear() {
        if (enabled_) {
            QSettings().remove("recentProjects");
            emit changed();
        }
    }
    Q_INVOKABLE void refresh() { emit changed(); }
signals:
    void changed();
private:
    const bool enabled_;
};
