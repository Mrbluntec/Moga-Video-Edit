#include "model.h"

#include <algorithm>

namespace moga {

QString Clip::text() const
{
    return raw.value(QLatin1String("text")).toObject().value(QLatin1String("string")).toString();
}

double Composition::duration() const
{
    double end = 0;
    for (const Clip &c : clips)
        end = std::max(end, c.end());
    return end;
}

const MediaAsset *Project::asset(const QString &id) const
{
    for (const MediaAsset &a : assets)
        if (a.id == id)
            return &a;
    return nullptr;
}

const Composition *Project::composition(const QString &id) const
{
    if (!compositions)
        return nullptr;
    for (const Composition &c : *compositions)
        if (c.id == id)
            return &c;
    return nullptr;
}

Composition Project::view(const QString &compId) const
{
    const QString active = activeCompId.value_or(QString());

    if (compId != active) {
        if (compId.isEmpty() && mainCompSnapshot)
            return *mainCompSnapshot;
        if (const Composition *stored = composition(compId))
            return *stored;
    }

    Composition live;
    live.id = active;
    const Composition *stored = composition(active);
    live.name = stored ? stored->name : QStringLiteral("Main Comp");
    live.width = width;
    live.height = height;
    live.fps = fps;
    live.videoTracks = videoTracks;
    live.audioTracks = audioTracks;
    live.clips = clips;
    live.markers = markers;
    // The open composition keeps its shutter, camera and light up here.
    for (const char *key : {"motionBlur", "camera3D", "light3D"})
        if (raw.value(QLatin1String(key)).isObject())
            live.raw.insert(QLatin1String(key), raw.value(QLatin1String(key)));
    return live;
}

QString Project::clipName(const Clip &clip) const
{
    if (clip.kind == QLatin1String("text")) {
        QString s = clip.text();
        s.replace(QLatin1Char('\n'), QLatin1Char(' '));
        return s.isEmpty() ? QStringLiteral("Text") : s;
    }
    if (clip.kind == QLatin1String("solid")) {
        if (clip.precompId)
            if (const Composition *c = composition(*clip.precompId))
                return c->name;
        if (!clip.raw.value(QLatin1String("vectorMasks")).toArray().isEmpty()
            || clip.raw.value(QLatin1String("shape")).isObject())
            return QStringLiteral("Shape Layer");
        return QStringLiteral("Solid");
    }
    if (clip.kind == QLatin1String("camera"))
        return QStringLiteral("Camera");
    if (clip.kind == QLatin1String("light"))
        return QStringLiteral("Light");
    if (clip.assetId)
        if (const MediaAsset *a = asset(*clip.assetId))
            return a->name;
    return QStringLiteral("Missing");
}

} // namespace moga
