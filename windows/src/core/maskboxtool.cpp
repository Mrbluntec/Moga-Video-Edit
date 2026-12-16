#include "maskboxtool.h"

#include <QJsonArray>

#include <cmath>

namespace moga {
namespace {

double distance(QPointF a, QPointF b, double aspect) { return std::hypot((a.x() - b.x()) * aspect, a.y() - b.y()); }

} // namespace

QString MaskBoxTool::shapeName() const
{
    return m_shape == Shape::Ellipse ? QStringLiteral("ellipse") : QStringLiteral("rectangle");
}

void MaskBoxTool::setClip(const QString &clipId)
{
    if (clipId != m_clip) {
        release();
        m_clip = clipId;
        m_picked = -1;
    }
    if (m_picked >= maskCount())
        m_picked = -1;
}

int MaskBoxTool::maskCount() const
{
    for (const Clip &c : m_session.project().clips)
        if (c.id == m_clip)
            return int(c.raw.value(QLatin1String("vectorMasks")).toArray().size());
    return 0;
}

QJsonObject MaskBoxTool::mask(int index) const
{
    for (const Clip &c : m_session.project().clips) {
        if (c.id != m_clip)
            continue;
        const QJsonArray masks = c.raw.value(QLatin1String("vectorMasks")).toArray();
        if (index >= 0 && index < masks.size())
            return masks.at(index).toObject();
    }
    return {};
}

bool MaskBoxTool::parametric(const QJsonObject &mask)
{
    const QString shape = mask.value(QLatin1String("shape")).toString();
    return shape == QLatin1String("rectangle") || shape == QLatin1String("ellipse");
}

void MaskBoxTool::pick(int index)
{
    m_picked = index >= 0 && parametric(mask(index)) ? index : -1;
}

std::optional<maskbox::Box> MaskBoxTool::box(int index) const
{
    const QJsonObject m = mask(index);
    if (!parametric(m))
        return std::nullopt;
    maskbox::Box b;
    b.x = m.value("x").toDouble(0.5);
    b.y = m.value("y").toDouble(0.5);
    b.w = m.value("width").toDouble(0.5);
    b.h = m.value("height").toDouble(0.5);
    b.corner = m.value("shape").toString() == QLatin1String("rectangle") ? m.value("corner").toDouble(0) : 0;
    return b;
}

QPointF MaskBoxTool::offset(int index) const
{
    const QJsonObject m = mask(index);
    return {m.value("offsetX").toDouble(0), m.value("offsetY").toDouble(0)};
}

QVector<MaskBoxTool::Grip> MaskBoxTool::grips(double aspect) const
{
    using maskbox::Handle;
    QVector<Grip> out;
    for (int i = 0; i < maskCount(); ++i) {
        const auto b = box(i);
        if (!b)
            continue;
        const QPointF o = offset(i);
        const auto add = [&](Handle h) { out.push_back({i, h, maskbox::handlePoint(*b, h, aspect) + o}); };
        if (i == m_picked) {
            for (const Handle h : {Handle::TopLeft, Handle::Top, Handle::TopRight, Handle::Right, Handle::BottomRight,
                                   Handle::Bottom, Handle::BottomLeft, Handle::Left})
                add(h);
            if (mask(i).value("shape").toString() == QLatin1String("rectangle") && maskbox::hasRadius(*b, aspect))
                add(Handle::Radius);
        }
        add(Handle::Move);
    }
    return out;
}

void MaskBoxTool::openGesture(const QString &name)
{
    m_session.beginGesture(name);
    m_gesture = true;
}

bool MaskBoxTool::press(QPointF at, const Metrics &m)
{
    using maskbox::Handle;
    release();
    if (m_shape != Shape::Off) {
        if (m_clip.isEmpty())
            return false;
        m_drag = Drag::Drawing;
        m_mask = -1;
        m_press = at;
        return true; // nothing is made until the pointer moves
    }
    const auto take = [&](int index, Handle h) {
        m_picked = index;
        m_mask = index;
        m_handle = h;
        m_start = *box(index);
        m_press = at - offset(index);
        m_drag = Drag::Handle;
        openGesture(h == Handle::Move ? QStringLiteral("Move Mask")
                    : h == Handle::Radius ? QStringLiteral("Mask Corner Radius")
                                          : QStringLiteral("Resize Mask"));
        return true;
    };
    // The picked mask's eight handles and round grip, and its centre.
    if (m_picked >= 0) {
        if (const auto b = box(m_picked)) {
            const bool rect = mask(m_picked).value("shape").toString() == QLatin1String("rectangle");
            const Handle h = maskbox::hit(*b, at - offset(m_picked), m.aspect, m.grip, {true, true, rect});
            if (h != Handle::None)
                return take(m_picked, h);
        }
    }
    // The centre of any other rectangle / ellipse: picks it and carries it.
    for (int i = maskCount() - 1; i >= 0; --i) {
        if (i == m_picked)
            continue;
        const auto b = box(i);
        if (b && maskbox::hit(*b, at - offset(i), m.aspect, m.grip, {false, true, false}) == Handle::Move)
            return take(i, Handle::Move);
    }
    return false;
}

void MaskBoxTool::drag(QPointF at, const Metrics &m, bool shift, bool alt)
{
    if (m_drag == Drag::None)
        return;
    if (m_drag == Drag::Drawing) {
        if (m_mask < 0) {
            if (distance(at, m_press, m.aspect) < m.dragTol)
                return;
            openGesture(m_shape == Shape::Ellipse ? QStringLiteral("Draw Ellipse Mask")
                                                  : QStringLiteral("Draw Rectangle Mask"));
            const maskbox::Box b = maskbox::fromDrag(m_press, at, m.aspect, shift, alt);
            m_mask = m_session.addVectorMaskBox(m_clip, shapeName(), b.x, b.y, b.w, b.h);
            if (m_mask < 0) {
                release();
                return;
            }
            m_picked = m_mask;
            m_drew = true;
            return;
        }
        const maskbox::Box b = maskbox::fromDrag(m_press, at, m.aspect, shift, alt);
        m_session.setVectorMaskBox(m_clip, m_mask, b.x, b.y, b.w, b.h);
        return;
    }
    const QPointF local = at - offset(m_mask);
    if (m_handle == maskbox::Handle::Radius) {
        const maskbox::Box b = m_start;
        m_session.setVectorMaskBox(m_clip, m_mask, b.x, b.y, b.w, b.h, maskbox::radiusFromDrag(m_start, local, m.aspect));
        return;
    }
    const maskbox::Box b = maskbox::dragHandle(m_start, m_handle, m_press, local, m.aspect, shift, alt);
    m_session.setVectorMaskBox(m_clip, m_mask, b.x, b.y, b.w, b.h);
}

void MaskBoxTool::release()
{
    if (m_gesture)
        m_session.commitGesture();
    m_gesture = false;
    m_drag = Drag::None;
    m_mask = -1;
}

} // namespace moga
