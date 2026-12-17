#include "timeformat.h"

#include <QRegularExpression>
#include <QStringList>

#include <algorithm>
#include <cmath>

namespace moga {

namespace {

QString two(qint64 v) { return QStringLiteral("%1").arg(v, 2, 10, QLatin1Char('0')); }

QString simple(double seconds)
{
    const qint64 cs = std::llround(std::max(0.0, seconds) * 100);
    const qint64 c = cs % 100, secs = cs / 100;
    const qint64 s = secs % 60, m = (secs / 60) % 60, h = secs / 3600;
    return h > 0 ? QStringLiteral("%1:%2:%3.%4").arg(h).arg(two(m)).arg(two(s)).arg(two(c))
                 : QStringLiteral("%1:%2.%3").arg(m).arg(two(s)).arg(two(c));
}

QString full(double seconds, double fps)
{
    const double rate = std::isfinite(fps) && fps > 0 ? fps : 30;
    const qint64 base = std::max<qint64>(1, std::llround(rate));
    const qint64 frames = std::llround(std::max(0.0, seconds) * rate);
    const qint64 total = frames / base;
    return two(total / 3600) + u':' + two(total / 60 % 60) + u':' + two(total % 60) + u':' + two(frames % base);
}

} // namespace

TimeStyle timeStyleFromName(const QString &name)
{
    return name == QLatin1String("simple") ? TimeStyle::Simple : TimeStyle::Timecode;
}

QString timeStyleName(TimeStyle style) { return style == TimeStyle::Simple ? QStringLiteral("simple") : QStringLiteral("timecode"); }

QString formatTime(double seconds, double fps, TimeStyle style)
{
    if (!std::isfinite(seconds))
        seconds = 0;
    return style == TimeStyle::Simple ? simple(seconds) : full(seconds, fps);
}

QString formatTimeShort(double seconds)
{
    const qint64 secs = std::llround(std::max(0.0, std::isfinite(seconds) ? seconds : 0.0));
    const qint64 s = secs % 60, m = (secs / 60) % 60, h = secs / 3600;
    return h > 0 ? QStringLiteral("%1:%2:%3").arg(h).arg(two(m)).arg(two(s)) : QStringLiteral("%1:%2").arg(m).arg(two(s));
}

QString formatRulerLabel(double seconds, double step, double fps, TimeStyle style)
{
    if (style == TimeStyle::Simple)
        return step < 1 ? simple(seconds) : formatTimeShort(seconds);
    return full(seconds, fps);
}

std::optional<double> parseTime(const QString &text, double fps, TimeStyle style)
{
    const double rate = std::isfinite(fps) && fps > 0 ? fps : 30;
    const qint64 base = std::max<qint64>(1, std::llround(rate));
    const QString typed = text.trimmed();
    if (typed.isEmpty())
        return std::nullopt;
    static const QRegularExpression minutesAndSeconds(QStringLiteral(R"(^\d+(:\d{1,2}){0,2}(\.\d+)?$)"));
    if (style == TimeStyle::Simple && minutesAndSeconds.match(typed).hasMatch()) {
        double total = 0;
        for (const QString &part : typed.split(QLatin1Char(':')))
            total = total * 60 + part.toDouble();
        return total;
    }
    QList<qint64> parts;
    static const QRegularExpression separators(QStringLiteral("[:;.]"));
    if (typed.contains(separators)) {
        const QStringList pieces = typed.split(separators, Qt::SkipEmptyParts);
        if (pieces.isEmpty() || pieces.size() > 4)
            return std::nullopt;
        for (const QString &piece : pieces) {
            bool ok = false;
            const qint64 v = piece.toLongLong(&ok);
            if (!ok || v < 0)
                return std::nullopt;
            parts.append(v);
        }
    } else {
        if (typed.size() > 8)
            return std::nullopt;
        for (const QChar ch : typed)
            if (!ch.isDigit())
                return std::nullopt;
        QString digits = typed;
        while (!digits.isEmpty()) {
            const int take = std::min<qsizetype>(2, digits.size());
            parts.prepend(digits.last(take).toLongLong());
            digits.chop(take);
        }
    }
    QList<qint64> r(parts.crbegin(), parts.crend());
    while (r.size() < 4)
        r.append(0);
    const qint64 frames = ((r[3] * 60 + r[2]) * 60 + r[1]) * base + r[0];
    return double(frames) / rate;
}

} // namespace moga
