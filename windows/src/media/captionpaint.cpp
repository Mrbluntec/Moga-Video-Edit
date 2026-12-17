#include "captionpaint.h"

#include "captiontrack.h"

#include <QFont>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QPainter>
#include <QPainterPath>

#include <algorithm>
#include <cmath>

namespace moga::captions {

void paint(const Project &project, const Composition &comp, double time, QImage &frame)
{
    if (!qobject_cast<QGuiApplication *>(QCoreApplication::instance()) || hidden(project))
        return;
    const QList<Block> all = blocks(project, comp);
    const auto it = std::find_if(all.cbegin(), all.cend(),
                                 [&](const Block &b) { return time >= b.start && time < b.end; });
    if (it == all.cend())
        return;
    const Style s = style(project);
    int lit = -1;
    if (s.highlight)
        for (qsizetype i = 0; i < it->words.size(); ++i)
            if (i == 0 || it->words.at(i).start <= time)
                lit = int(i);

    const double pt = s.size * std::min(frame.width(), frame.height()) / 1080.0;
    QFont font(QStringLiteral("Segoe UI"));
    font.setPixelSize(std::max(1, int(std::lround(pt))));
    font.setWeight(QFont::ExtraBold);
    const QFontMetricsF metrics(font);
    const double space = metrics.horizontalAdvance(QLatin1Char(' ')) + pt * 0.06;
    const double widest = frame.width() * 0.86;

    struct Line {
        QList<int> words;
        double width = 0;
    };
    QList<Line> lines{Line{}};
    for (qsizetype i = 0; i < it->words.size(); ++i) {
        const double w = metrics.horizontalAdvance(it->words.at(i).text);
        if (!lines.last().words.isEmpty() && lines.last().width + space + w > widest)
            lines << Line{};
        lines.last().width += (lines.last().words.isEmpty() ? 0 : space) + w;
        lines.last().words << int(i);
    }
    const double height = metrics.height() * double(lines.size());
    const double pad = pt * 0.3;
    const double top = std::clamp(s.y * frame.height() - height / 2, pad, std::max(pad, frame.height() - height - pad));

    QList<QPair<QPainterPath, int>> paths;
    for (qsizetype l = 0; l < lines.size(); ++l) {
        double x = (frame.width() - lines.at(l).width) / 2;
        const double baseline = top + metrics.height() * double(l) + metrics.ascent();
        for (const int i : lines.at(l).words) {
            QPainterPath path;
            path.addText(QPointF(x, baseline), font, it->words.at(i).text);
            paths << qMakePair(path, i);
            x += metrics.horizontalAdvance(it->words.at(i).text) + space;
        }
    }
    QPainter painter(&frame);
    painter.setRenderHint(QPainter::Antialiasing);
    if (s.outline)
        for (const auto &p : std::as_const(paths))
            painter.strokePath(p.first, QPen(s.outlineColor, pt * 0.22, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    for (const auto &p : std::as_const(paths))
        painter.fillPath(p.first, p.second == lit ? s.highlightColor : s.textColor);
}

} // namespace moga::captions
