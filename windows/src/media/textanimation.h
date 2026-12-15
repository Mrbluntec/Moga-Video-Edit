#pragma once
#include <QJsonObject>
#include <QPainter>
#include <QPainterPath>
#include <QTextBoundaryFinder>
#include <QTextLayout>
#include <algorithm>
#include <cmath>
#include <numbers>

namespace moga {
struct TextAnimation {
    QString preset, unit;
    double duration, stagger, distance;
    bool out;

    explicit TextAnimation(const QJsonObject &a)
        : preset(a.value("preset").toString("rise")), unit(a.value("unit").toString("character")),
          duration(std::clamp(a.value("duration").toDouble(.5), .05, 3.)),
          stagger(std::clamp(a.value("stagger").toDouble(.06), 0., 1.)),
          distance(std::clamp(a.value("distance").toDouble(50), 0., 300.)),
          out(a.value("animateOut").toBool()) {}

    double amount(int index, int count, double time, double length) const
    {
        const double enter = (time - index * stagger) / duration;
        const double leave = (length - time - (count - 1 - index) * stagger) / duration;
        return std::clamp(out ? std::min(enter, leave) : enter, 0., 1.);
    }

    // Use shaped glyph positions so kerning, ligatures and combining marks survive staggering.
    template<class Draw>
    void paint(QPainter &painter, const QTextLayout &layout, const QString &text,
               double widest, double pad, double k, double time, double length, Draw draw) const
    {
        QList<QPainterPath> pieces;
        QTextBoundaryFinder grapheme(QTextBoundaryFinder::Grapheme, text);
        for (int i = 0; i < layout.lineCount(); ++i) {
            const QTextLine line = layout.lineAt(i);
            const int start = line.textStart(), end = start + line.textLength();
            QList<int> group(line.textLength(), -1);
            int current = -1;
            for (int j = start; j < end; ++j) {
                if (text.at(j).isSpace())
                    continue;
                grapheme.setPosition(j);
                if (current < 0 || (unit == "word" && text.at(j-1).isSpace())
                    || (unit == "character" && grapheme.isAtBoundary())) {
                    current = int(pieces.size());
                    pieces.append(QPainterPath());
                }
                group[j-start] = current;
            }
            const QPointF origin(pad + (widest - line.naturalTextWidth()) * .5, pad);
            for (const auto &run : line.glyphRuns(-1, -1, QTextLayout::RetrieveAll)) {
                const auto indices = run.stringIndexes();
                const auto glyphs = run.glyphIndexes();
                const auto points = run.positions();
                const auto font = run.rawFont();
                for (qsizetype j = 0; j < indices.size(); ++j) {
                    const int id = group.value(int(indices[j])-start, -1);
                    if (id >= 0)
                        pieces[id].addPath(font.pathForGlyph(glyphs[j]).translated(origin + points[j]));
                }
            }
        }
        for (int i=0; i<pieces.size(); ++i) {
            const double p = amount(i,int(pieces.size()),time,length);
            if (p <= 0 || (preset == "typewriter" && p <= .001))
                continue;
            const double residual = (1-p)*(1-p)*(1-p), offset = residual*distance*k;
            painter.save();
            painter.setOpacity(1-residual);
            if (preset == "rise") painter.translate(0,offset);
            else if (preset == "drop") painter.translate(0,-offset);
            else if (preset == "slide") painter.translate(-offset,0);
            else if (preset == "pop") {
                const double s = (1-.7*residual)*(1+.18*std::sin(std::numbers::pi*p));
                const QPointF c = pieces[i].boundingRect().center();
                painter.translate(c);
                painter.scale(s,s);
                painter.translate(-c);
                painter.setOpacity(std::min(1.,p*2.5));
            } else painter.setOpacity(preset == "typewriter" ? 1. : p);
            pieces[i].setFillRule(Qt::WindingFill);
            draw(pieces[i]);
            painter.restore();
        }
    }
};
}