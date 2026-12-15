#include "viewerxform.h"

#include "timeline.h"

#include <algorithm>
#include <cmath>
#include <numbers>

namespace moga::viewer {

Layer layerAt(const Clip &clip, double u)
{
    const timeline::Framing f = timeline::framing(clip, u);
    return {f.x, f.y, f.anchorX, f.anchorY, f.scale, f.rotation};
}

QTransform placement(const Layer &layer, QSizeF canvas)
{
    // The renderer's localStep, about the centre of the frame.
    QTransform t;
    t.translate(canvas.width() / 2.0, canvas.height() / 2.0);
    t.translate((layer.x + layer.anchorX) * canvas.width(), (layer.y + layer.anchorY) * canvas.height());
    t.rotate(layer.rotation);
    t.scale(layer.scale, layer.scale);
    t.translate(-layer.anchorX * canvas.width(), -layer.anchorY * canvas.height());
    t.translate(-canvas.width() / 2.0, -canvas.height() / 2.0);
    return t;
}

QPointF pivot(const Layer &layer, QSizeF canvas)
{
    return {canvas.width() * (0.5 + layer.x + layer.anchorX), canvas.height() * (0.5 + layer.y + layer.anchorY)};
}

QPointF center(const Layer &layer, QSizeF canvas)
{
    return placement(layer, canvas).map(QPointF(canvas.width() / 2, canvas.height() / 2));
}

double scaleByDrag(const Layer &start, QSizeF canvas, QPointF grab, QPointF pointer)
{
    const QPointF p = pivot(start, canvas);
    const double from = std::max(1.0, std::hypot(grab.x() - p.x(), grab.y() - p.y()));
    const double to = std::hypot(pointer.x() - p.x(), pointer.y() - p.y());
    const double next = std::clamp(start.scale * to / from, 0.05, 10.0);
    return std::round(next * 1000) / 1000;
}

double rotateByDrag(const Layer &start, QSizeF canvas, QPointF grab, QPointF pointer, bool snap)
{
    const QPointF p = pivot(start, canvas);
    const auto angle = [&p](QPointF at) { return std::atan2(at.y() - p.y(), at.x() - p.x()) * 180 / std::numbers::pi; };
    double turn = angle(pointer) - angle(grab); // the short way round, not across the -180/180 seam
    if (turn > 180)
        turn -= 360;
    else if (turn <= -180)
        turn += 360;
    double next = start.rotation + turn;
    if (snap)
        next = std::round(next / 15) * 15;
    return std::round(next * 10) / 10;
}

} // namespace moga::viewer
