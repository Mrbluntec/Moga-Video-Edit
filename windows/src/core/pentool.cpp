#include "pentool.h"

#include "penpath.h"

#include <QJsonArray>

#include <algorithm>
#include <cmath>
#include <vector>

namespace moga {
namespace {

double distance(QPointF a, QPointF b, double aspect) { return std::hypot((a.x() - b.x()) * aspect, a.y() - b.y()); }

} // namespace

void PenTool::setClip(const QString &clipId)
{
    if (clipId != m_clip) {
        m_clip = clipId;
        m_vertex = -1;
    }
    // As togglePenTool: the last mask of the clip is the one being drawn.
    const int n = maskCount();
    m_mask = n > 0 ? n - 1 : -1;
}

int PenTool::maskCount() const
{
    for (const Clip &c : m_session.project().clips)
        if (c.id == m_clip)
            return int(c.raw.value(QLatin1String("vectorMasks")).toArray().size());
    return 0;
}

QJsonObject PenTool::path(int mask) const
{
    for (const Clip &c : m_session.project().clips) {
        if (c.id != m_clip)
            continue;
        const QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        if (mask >= 0 && mask < masks.size())
            return masks.at(mask).toObject().value(QLatin1String("path")).toObject();
    }
    return {};
}

QPointF PenTool::offset(int mask) const
{
    for (const Clip &c : m_session.project().clips) {
        if (c.id != m_clip)
            continue;
        const QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        if (mask >= 0 && mask < masks.size()) {
            const QJsonObject m = masks.at(mask).toObject();
            return {m.value(QLatin1String("offsetX")).toDouble(0), m.value(QLatin1String("offsetY")).toDouble(0)};
        }
    }
    return {};
}

bool PenTool::store(int mask, const QJsonObject &p) { return m_session.setVectorMaskPath(m_clip, mask, p); }

bool PenTool::open(int mask) const { return !pen::isClosed(path(mask)); }

PenTool::Pick PenTool::pick(QPointF at, const Metrics &m, bool penOn) const
{
    const int masks = maskCount();
    // Tangent handles sit on top: the picked point's, and with the Pen on those of the mask in hand.
    for (int mi = masks - 1; mi >= 0; --mi) {
        const QJsonObject p = path(mi);
        const QPointF here = at - offset(mi);
        for (int vi = pen::count(p) - 1; vi >= 0; --vi) {
            const bool shown = (mi == m_mask && vi == m_vertex) || (penOn && mi == m_mask);
            if (!shown)
                continue;
            if (pen::hasOut(p, vi) && distance(here, pen::outHandle(p, vi), m.aspect) <= m.vertexTol)
                return {Target::OutHandle, mi, vi};
            if (pen::hasIn(p, vi) && distance(here, pen::inHandle(p, vi), m.aspect) <= m.vertexTol)
                return {Target::InHandle, mi, vi};
        }
    }
    // Points: the picked mask first, then from the topmost.
    std::vector<int> order;
    if (m_mask >= 0 && m_mask < masks)
        order.push_back(m_mask);
    for (int mi = masks - 1; mi >= 0; --mi)
        if (mi != m_mask)
            order.push_back(mi);
    for (const int mi : order) {
        const QJsonObject p = path(mi);
        const QPointF here = at - offset(mi);
        for (int vi = pen::count(p) - 1; vi >= 0; --vi)
            if (distance(here, pen::vertexAt(p, vi), m.aspect) <= m.vertexTol)
                return {Target::Vertex, mi, vi};
    }
    return {};
}

bool PenTool::press(QPointF at, const Metrics &m, bool penOn, double time)
{
    release();
    const Pick hit = pick(at, m, penOn);
    if (hit.target != Target::None) {
        QJsonObject p = path(hit.mask);
        // The first point of an open curve closes it (three points or more).
        if (hit.target == Target::Vertex && penOn && hit.vertex == 0 && !pen::isClosed(p) && pen::count(p) >= 3
            && hit.mask == m_mask) {
            m_session.beginGesture(QStringLiteral("Close Mask Path"));
            pen::setClosed(p, true);
            const bool ok = store(hit.mask, p);
            m_session.commitGesture();
            m_vertex = 0;
            return ok;
        }
        m_mask = hit.mask;
        m_vertex = hit.vertex;
        m_dragMask = hit.mask;
        m_dragVertex = hit.vertex;
        m_press = at;
        m_vertexStart = pen::vertexAt(p, hit.vertex);
        m_drag = hit.target == Target::Vertex ? Drag::Vertex
               : hit.target == Target::OutHandle ? Drag::OutHandle : Drag::InHandle;
        m_session.beginGesture(hit.target == Target::Vertex ? QStringLiteral("Move Mask Point")
                                                            : QStringLiteral("Move Mask Handle"));
        return true;
    }
    if (!penOn)
        return false;

    // On a mask's outline: a point goes in there, and dragging pulls its tangents.
    for (int mi = 0; mi < maskCount(); ++mi) {
        QJsonObject p = path(mi);
        if (pen::count(p) < 2)
            continue;
        const QPointF here = at - offset(mi);
        const auto edge = pen::closestPoint(p, here.x(), here.y(), m.aspect);
        if (!edge || edge->distance >= m.edgeTol)
            continue;
        m_session.beginGesture(QStringLiteral("Add Mask Point"));
        const int index = pen::insertPoint(p, edge->segment, edge->t);
        const bool ok = store(mi, p);
        m_mask = mi;
        m_vertex = index;
        m_drag = Drag::Tangents;
        m_dragMask = mi;
        m_dragVertex = index;
        m_press = at;
        m_vertexStart = pen::vertexAt(p, index);
        if (!ok)
            release();
        return ok;
    }

    // On the open mask in hand: a new point at its end.
    if (m_mask >= 0 && m_mask < maskCount() && open(m_mask)) {
        QJsonObject p = path(m_mask);
        m_session.beginGesture(QStringLiteral("Add Mask Point"));
        const QPointF here = at - offset(m_mask);
        const int index = pen::append(p, here.x(), here.y());
        const bool ok = store(m_mask, p);
        m_vertex = index;
        m_drag = Drag::Tangents;
        m_dragMask = m_mask;
        m_dragVertex = index;
        m_press = at;
        m_vertexStart = here;
        if (!ok)
            release();
        return ok;
    }

    // Nothing open: a new mask (on the picked clip, else a Shape Layer of its own) with this first point.
    QJsonObject fresh{{"vertices", QJsonArray()}, {"closed", false}};
    pen::append(fresh, at.x(), at.y());
    m_session.beginGesture(m_clip.isEmpty() ? QStringLiteral("Pen Shape Layer") : QStringLiteral("Pen Mask"));
    int index = -1;
    if (m_clip.isEmpty()) {
        const QString id = m_session.addPenLayer(time, fresh);
        if (!id.isEmpty()) {
            m_clip = id;
            index = 0;
        }
    } else {
        index = m_session.addFreeformMask(m_clip, fresh);
    }
    if (index < 0) {
        m_session.commitGesture();
        return false;
    }
    m_mask = index;
    m_vertex = 0;
    m_drag = Drag::Tangents;
    m_dragMask = index;
    m_dragVertex = 0;
    m_press = at;
    m_vertexStart = at;
    return true;
}

void PenTool::drag(QPointF at, const Metrics &m, bool broken)
{
    if (m_drag == Drag::None || m_dragMask < 0)
        return;
    QJsonObject p = path(m_dragMask);
    if (m_dragVertex < 0 || m_dragVertex >= pen::count(p))
        return;
    switch (m_drag) {
    case Drag::Tangents: {
        // A drag shorter than a few pixels stays a plain corner point.
        if (distance(at, m_press, m.aspect) < m.dragTol)
            return;
        const QPointF v = pen::vertexAt(p, m_dragVertex);
        const QPointF here = at - offset(m_dragMask);
        pen::setTangents(p, m_dragVertex, here.x() - v.x(), here.y() - v.y());
        break;
    }
    case Drag::Vertex:
        pen::moveVertex(p, m_dragVertex, m_vertexStart.x() + (at.x() - m_press.x()),
                        m_vertexStart.y() + (at.y() - m_press.y()));
        break;
    case Drag::InHandle:
    case Drag::OutHandle: {
        const QPointF v = pen::vertexAt(p, m_dragVertex);
        const QPointF here = at - offset(m_dragMask);
        pen::setHandle(p, m_dragVertex, m_drag == Drag::OutHandle, here.x() - v.x(), here.y() - v.y(), broken);
        break;
    }
    case Drag::None:
        return;
    }
    store(m_dragMask, p);
}

void PenTool::release()
{
    if (m_drag != Drag::None)
        m_session.commitGesture();
    m_drag = Drag::None;
}

bool PenTool::closePath(int mask)
{
    QJsonObject p = path(mask);
    if (pen::count(p) < 3 || pen::isClosed(p))
        return false;
    pen::setClosed(p, true);
    return store(mask, p);
}

bool PenTool::toggleClosed(int mask)
{
    QJsonObject p = path(mask);
    if (pen::count(p) < 3)
        return false;
    pen::setClosed(p, !pen::isClosed(p));
    return store(mask, p);
}

bool PenTool::toggleSmooth(int mask, int vertex)
{
    QJsonObject p = path(mask);
    if (vertex < 0 || vertex >= pen::count(p))
        return false;
    pen::toggleSmooth(p, vertex);
    return store(mask, p);
}

bool PenTool::deleteVertex(int mask, int vertex)
{
    QJsonObject p = path(mask);
    if (vertex < 0 || vertex >= pen::count(p))
        return false;
    pen::removeVertex(p, vertex);
    m_vertex = -1;
    return store(mask, p);
}

bool PenTool::toggleStroke(int mask)
{
    if (mask < 0 || mask >= maskCount())
        return false;
    bool on = false, solid = false;
    for (const Clip &c : m_session.project().clips)
        if (c.id == m_clip) {
            const QJsonObject o = c.raw.value(QLatin1String("vectorMasks")).toArray().at(mask).toObject();
            on = o.value("strokeWidth").toDouble() > 0;
            solid = c.kind == QLatin1String("solid");
        }
    m_session.beginGesture(QStringLiteral("Toggle Path Stroke"));
    bool ok = m_session.setVectorMask(m_clip, mask, QStringLiteral("strokeWidth"), on ? 0.0 : 8.0);
    if (!on && !solid) {
        // As on the Mac: a stroke on a picture is painted over it, in white until told otherwise.
        m_session.setVectorMask(m_clip, mask, QStringLiteral("paintStyle"), QStringLiteral("onOriginal"));
        m_session.setVectorMask(m_clip, mask, QStringLiteral("strokeColor"), QStringLiteral("#FFFFFF"));
    }
    m_session.commitGesture();
    return ok;
}

bool PenTool::toggleFill(int mask)
{
    if (mask < 0 || mask >= maskCount())
        return false;
    bool fill = true;
    for (const Clip &c : m_session.project().clips)
        if (c.id == m_clip)
            fill = c.raw.value(QLatin1String("vectorMasks")).toArray().at(mask).toObject().value("fillEnabled").toBool(true);
    return m_session.setVectorMask(m_clip, mask, QStringLiteral("fillEnabled"), !fill);
}

} // namespace moga
