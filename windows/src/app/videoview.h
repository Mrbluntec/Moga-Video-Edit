#pragma once

#include <QImage>
#include <QPainter>
#include <QQuickPaintedItem>
#include <qqmlregistration.h>

// Paints a picture stretched over the item (QML keeps the aspect ratio): the composed preview frame,
// a thumbnail, or the part `from`..`to` (fractions of the width) of a waveform.
class VideoView : public QQuickPaintedItem {
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QImage frame READ frame WRITE setFrame NOTIFY frameChanged)
    Q_PROPERTY(qreal from READ from WRITE setFrom NOTIFY rangeChanged)
    Q_PROPERTY(qreal to READ to WRITE setTo NOTIFY rangeChanged)
    Q_PROPERTY(bool checker READ checker WRITE setChecker NOTIFY checkerChanged)

public:
    explicit VideoView(QQuickItem *parent = nullptr) : QQuickPaintedItem(parent) {}

    QImage frame() const { return m_frame; }
    void setFrame(const QImage &frame)
    {
        m_frame = frame;
        emit frameChanged();
        update();
    }
    qreal from() const { return m_from; }
    void setFrom(qreal value) { setRange(value, m_to); }
    qreal to() const { return m_to; }
    void setTo(qreal value) { setRange(m_from, value); }

    bool checker() const { return m_checker; }
    void setChecker(bool on)
    {
        if (on == m_checker)
            return;
        m_checker = on;
        emit checkerChanged();
        update();
    }

    void paint(QPainter *painter) override
    {
        if (m_checker) {
            // The transparency grid behind a picture rendered with a clear canvas (8 px squares).
            const QRectF area = boundingRect();
            painter->fillRect(area, QColor(0xC8, 0xC8, 0xC8));
            const QColor dark(0x96, 0x96, 0x96);
            constexpr int cell = 8;
            for (int y = 0; y * cell < area.height(); ++y)
                for (int x = (y % 2); x * cell < area.width(); x += 2)
                    painter->fillRect(QRectF(x * cell, y * cell, cell, cell).intersected(area), dark);
        }
        if (m_frame.isNull())
            return;
        painter->setRenderHint(QPainter::SmoothPixmapTransform);
        const QRectF source(m_from * m_frame.width(), 0, (m_to - m_from) * m_frame.width(), m_frame.height());
        painter->drawImage(boundingRect(), m_frame, source);
    }

signals:
    void frameChanged();
    void rangeChanged();
    void checkerChanged();

private:
    bool m_checker = false;
    void setRange(qreal from, qreal to)
    {
        if (from == m_from && to == m_to)
            return;
        m_from = from;
        m_to = to;
        emit rangeChanged();
        update();
    }

    QImage m_frame;
    qreal m_from = 0;
    qreal m_to = 1;
};
