#include "fcpxml.h"

#include <QHash>
#include <QJsonObject>
#include <QSet>
#include <QUrl>

#include <algorithm>
#include <cmath>
#include <numeric>

namespace moga {
namespace {

// An exact reduced time: num/den seconds.
struct Rational {
    qint64 num = 0, den = 1;
    Rational() = default;
    Rational(qint64 n, qint64 d)
    {
        d = std::max<qint64>(1, d);
        const qint64 g = std::max<qint64>(1, std::gcd(std::abs(n), d));
        num = n / g;
        den = d / g;
    }
    double seconds() const { return double(num) / double(den); }
    QString str() const
    {
        if (num == 0)
            return QStringLiteral("0s");
        return den == 1 ? QStringLiteral("%1s").arg(num) : QStringLiteral("%1/%2s").arg(num).arg(den);
    }
};
Rational operator+(const Rational &a, const Rational &b) { return {a.num * b.den + b.num * a.den, a.den * b.den}; }
Rational operator-(const Rational &a, const Rational &b) { return {a.num * b.den - b.num * a.den, a.den * b.den}; }
bool operator<(const Rational &a, const Rational &b) { return a.num * b.den < b.num * a.den; }
Rational larger(const Rational &a, const Rational &b) { return a < b ? b : a; }

Rational frameDuration(double fps)
{
    static const struct { double fps; int num, den; } known[] = {
        {23.976, 1001, 24000}, {24, 100, 2400},       {25, 100, 2500},
        {29.97, 1001, 30000},  {30, 100, 3000},       {50, 100, 5000},
        {59.94, 1001, 60000},  {60, 100, 6000},       {120, 100, 12000}};
    for (const auto &k : known)
        if (std::abs(k.fps - fps) < 0.05)
            return {k.num, k.den};
    return {100, qint64(std::max(1.0, std::round(fps))) * 100};
}

QString esc(QString s)
{
    // XML 1.0 forbids most control characters even when escaped.
    s.removeIf([](QChar c) { return c.unicode() < 0x20 && c != u'\t' && c != u'\n' && c != u'\r'; });
    return s.toHtmlEscaped().replace(u'\'', QLatin1String("&apos;"));
}

QString fmt(double v)
{
    QString s = QString::number(std::round(v * 1000) / 1000, 'f', 3);
    while (s.endsWith(u'0'))
        s.chop(1);
    if (s.endsWith(u'.'))
        s.chop(1);
    return s;
}

QString rgba(const QJsonObject &c, double fallback)
{
    return QStringLiteral("%1 %2 %3 %4")
        .arg(fmt(c.value("r").toDouble(fallback)), fmt(c.value("g").toDouble(fallback)),
             fmt(c.value("b").toDouble(fallback)), fmt(c.value("a").toDouble(1)));
}

bool flag(const Clip &c, const char *key) { return c.raw.value(QLatin1String(key)).toBool(); }

} // namespace

QString fcpxml(const Project &project, const Composition &timeline, const QString &title)
{
    const QString name = title.isEmpty() ? QStringLiteral("Untitled") : title;
    const Rational fd = frameDuration(timeline.fps);
    const auto snap = [&](double seconds) {
        return Rational(qint64(std::llround(std::max(0.0, seconds) / fd.seconds())) * fd.num, fd.den);
    };
    const Rational total = larger(fd, snap(timeline.duration()));

    // Linked video and sound with the same timing export as one synced asset-clip, not as doubled audio.
    QHash<QString, const Clip *> linkedAudio;
    QSet<QString> consumed;
    for (const Clip &v : timeline.clips) {
        if (v.kind != "video" || !v.linkId || !v.assetId || flag(v, "freeze"))
            continue;
        for (const Clip &a : timeline.clips)
            if (a.kind == "audio" && a.linkId == v.linkId && a.assetId == v.assetId && !consumed.contains(a.id)
                && !flag(a, "freeze") && flag(a, "reversed") == flag(v, "reversed") && std::abs(a.start - v.start) < 1e-4
                && std::abs(a.duration - v.duration) < 1e-4 && std::abs(a.sourceStart - v.sourceStart) < 1e-4
                && std::abs(a.speed - v.speed) < 1e-4) {
                linkedAudio.insert(v.id, &a);
                consumed.insert(a.id);
                break;
            }
    }

    const auto track = [&](const QString &id, int *index) -> const Track * {
        for (const QList<Track> *list : {&timeline.videoTracks, &timeline.audioTracks})
            for (qsizetype i = 0; i < list->size(); ++i)
                if (list->at(i).id == id) {
                    if (index)
                        *index = int(i);
                    return &list->at(i);
                }
        return nullptr;
    };
    const bool anySolo = std::any_of(timeline.audioTracks.cbegin(), timeline.audioTracks.cend(),
                                     [](const Track &t) { return t.solo; });
    const auto audible = [&](const Track *t) { return !t || (!t->muted && (!anySolo || t->solo)); };

    // Resources: r1 is the sequence's format.
    int next = 2;
    const auto newId = [&next] { return QStringLiteral("r%1").arg(next++); };
    QSet<QString> used;
    bool dissolve = false, titles = false, solids = false;
    for (const Clip &c : timeline.clips) {
        if (c.assetId)
            used.insert(*c.assetId);
        dissolve |= c.transitionIn.has_value();
        titles |= c.kind == "text";
        solids |= c.kind == "solid";
    }
    QHash<QString, QString> assetRef, assetFormat;
    QList<const MediaAsset *> assets;
    for (const MediaAsset &a : project.assets) {
        if (!used.contains(a.id))
            continue;
        assets << &a;
        if (a.kind == "video" || a.kind == "image")
            assetFormat.insert(a.id, a.width == timeline.width && a.height == timeline.height
                                             && std::abs(a.fps - timeline.fps) < 0.05
                                         ? QStringLiteral("r1")
                                         : newId());
        assetRef.insert(a.id, newId());
    }
    const QString dissolveId = dissolve ? newId() : QString();
    const QString titleId = titles ? newId() : QString();
    const QString solidId = solids ? newId() : QString();

    // One clip as XML; `lane` is empty on the spine.
    const auto element = [&](const Clip &clip, const Rational &offset, const Rational &duration, std::optional<int> lane,
                             const QString &nested, const QString &indent) -> QString {
        const Track *on = track(clip.trackId, nullptr);
        const QString laneAttr = lane ? QStringLiteral(" lane=\"%1\"").arg(*lane) : QString();
        const bool off = clip.kind == "audio" ? !audible(on) : on && on->hidden;
        const QString enabled = off ? QStringLiteral(" enabled=\"0\"") : QString();
        QString inner;
        const QJsonObject tr = clip.raw.value("transform").toObject();
        if ((clip.kind == "video" || clip.kind == "image" || clip.kind == "solid") && !tr.isEmpty()) {
            // FCPXML positions are percent of the frame height, +Y up.
            const double aspect = double(timeline.width) / std::max(1, timeline.height);
            const QString scale = fmt(tr.value("scale").toDouble(1));
            inner += indent + "    <adjust-transform position=\"" + fmt(tr.value("x").toDouble() * 100 * aspect) + " "
                     + fmt(-tr.value("y").toDouble() * 100) + "\" scale=\"" + scale + " " + scale + "\"/>\n";
        }
        const bool freeze = flag(clip, "freeze");
        if (freeze || ((clip.kind == "video" || clip.kind == "audio") && std::abs(clip.speed - 1) > 1e-4)) {
            const auto exact = [](double s) { return Rational(std::llround(s * 60000), 60000); };
            const Rational from = exact(clip.sourceStart);
            const Rational to = freeze ? from : exact(clip.sourceStart + clip.duration * clip.speed);
            inner += indent + "    <timeMap>\n";
            inner += indent + "        <timept time=\"0s\" value=\"" + from.str() + "\" interp=\"smooth2\"/>\n";
            inner += indent + "        <timept time=\"" + duration.str() + "\" value=\"" + to.str()
                     + "\" interp=\"smooth2\"/>\n";
            inner += indent + "    </timeMap>\n";
        }
        const auto volume = [&](double db, bool muted) {
            if (muted)
                inner += indent + "    <adjust-volume amount=\"-96dB\"/>\n";
            else if (std::abs(db) > 0.05)
                inner += indent + "    <adjust-volume amount=\"" + fmt(db) + "dB\"/>\n";
        };
        const auto close = [&](const QString &tag, const QString &open) -> QString {
            if (inner.isEmpty() && nested.isEmpty())
                return indent + open + "/>\n";
            return indent + open + ">\n" + inner + nested + indent + "</" + tag + ">\n";
        };
        const auto head = [&](const QString &tag, const QString &ref, const QString &label, const QString &start) -> QString {
            return "<" + tag + " ref=\"" + ref + "\"" + laneAttr + " offset=\"" + offset.str() + "\" name=\"" + esc(label)
                   + "\" duration=\"" + duration.str() + "\" start=\"" + start + "\"";
        };

        if (clip.kind == "text") {
            const QJsonObject text = clip.raw.value("text").toObject();
            const QString style = "ts_" + clip.id.left(8);
            QString font = text.value("fontName").toString();
            if (font.isEmpty())
                font = QStringLiteral("Helvetica");
            QString out = indent + head("title", titleId, clip.text(), "0s") + enabled + ">\n";
            out += indent + "    <text>\n" + indent + "        <text-style ref=\"" + style + "\">" + esc(clip.text())
                   + "</text-style>\n" + indent + "    </text>\n";
            out += indent + "    <text-style-def id=\"" + style + "\">\n" + indent + "        <text-style font=\""
                   + esc(font) + "\" fontSize=\"" + fmt(text.value("size").toDouble(96)) + "\" fontColor=\""
                   + rgba(text.value("color").toObject(), 1) + "\""
                   + (text.value("bold").toBool() ? " bold=\"1\"" : "") + " alignment=\"center\"/>\n" + indent
                   + "    </text-style-def>\n";
            return out + inner + nested + indent + "</title>\n";
        }
        if (clip.kind == "solid" && !clip.precompId)
            return indent + head("video", solidId, "Solid", "0s") + enabled + ">\n" + indent
                   + "    <param name=\"Color\" key=\"9999/999166631/999166633/5/999166635\" value=\""
                   + rgba(clip.raw.value("color").toObject(), 0) + "\"/>\n" + inner + nested + indent + "</video>\n";
        if (clip.kind == "camera" || clip.kind == "light")
            return {};
        const MediaAsset *asset = clip.assetId ? project.asset(*clip.assetId) : nullptr;
        if (!asset) // pre-comps and missing media keep their time as a gap, with whatever hangs from it
            return lane ? QString()
                        : indent + "<gap offset=\"" + offset.str() + "\" duration=\"" + duration.str()
                              + "\" start=\"0s\">\n" + nested + indent + "</gap>\n";
        const QString ref = assetRef.value(asset->id);
        if (clip.kind == "audio") {
            volume(clip.gainDB + (on ? on->gainDB : 0), !audible(on));
            // <audio> takes the sound out of a video file without its picture showing on an audio lane.
            const QString tag = asset->kind == "audio" ? QStringLiteral("asset-clip") : QStringLiteral("audio");
            return close(tag, head(tag, ref, asset->name, snap(clip.sourceStart).str()) + " role=\"dialogue\"" + enabled);
        }
        if (clip.kind != "video")
            return close("video", head("video", ref, asset->name, "0s") + enabled);
        QString tag = asset->hasAudio ? QStringLiteral("video") : QStringLiteral("asset-clip");
        if (const Clip *sound = linkedAudio.value(clip.id)) {
            tag = QStringLiteral("asset-clip");
            const Track *soundTrack = track(sound->trackId, nullptr);
            volume(sound->gainDB + (soundTrack ? soundTrack->gainDB : 0), !audible(soundTrack));
        }
        const QString format = assetFormat.contains(asset->id) ? " format=\"" + assetFormat.value(asset->id) + "\""
                                                               : QString();
        const QString start = freeze ? QStringLiteral("0s") : snap(clip.sourceStart).str();
        return close(tag, head(tag, ref, asset->name, start) + format + enabled);
    };

    // The spine: V1's clips and the gaps between them, from 0 to the end.
    struct Segment {
        Rational offset, duration;
        const Clip *clip = nullptr;
        bool transition = false;
        QList<std::pair<const Clip *, int>> children;
        QList<Marker> markers;
    };
    const QString v1 = timeline.videoTracks.isEmpty() ? QString() : timeline.videoTracks.first().id;
    QList<const Clip *> main;
    QList<std::pair<const Clip *, int>> connected;
    for (const Clip &c : timeline.clips) {
        int index = 0;
        track(c.trackId, &index);
        if (c.kind == "audio") {
            if (!consumed.contains(c.id))
                connected.append({&c, -(index + 1)});
        } else if (c.trackId == v1) {
            main << &c;
        } else {
            connected.append({&c, std::max(1, index)});
        }
    }
    std::sort(main.begin(), main.end(), [](const Clip *a, const Clip *b) { return a->start < b->start; });
    std::stable_sort(connected.begin(), connected.end(), [](const auto &a, const auto &b) {
        return std::abs(a.first->start - b.first->start) > 1e-6 ? a.first->start < b.first->start : a.second < b.second;
    });
    QList<Segment> segments;
    Rational cursor;
    for (const Clip *c : std::as_const(main)) {
        const Rational start = snap(c->start);
        const Rational end = larger(start + fd, snap(c->end()));
        if (cursor < start) {
            segments.append(Segment{cursor, start - cursor, nullptr, false, {}, {}});
            cursor = start;
        }
        const Rational from = larger(start, cursor);
        const Rational duration = larger(fd, end - from);
        const bool transition = c->transitionIn && !segments.isEmpty() && segments.last().clip;
        segments.append(Segment{from, duration, c, transition, {}, {}});
        cursor = from + duration;
    }
    if (cursor < total || segments.isEmpty())
        segments.append(Segment{cursor, larger(fd, total - cursor), nullptr, false, {}, {}});
    const auto spanning = [&](double seconds) -> Segment & {
        const Rational t = snap(seconds);
        qsizetype found = 0;
        for (qsizetype i = 0; i < segments.size(); ++i)
            if (!(t < segments.at(i).offset))
                found = i;
        return segments[found];
    };
    for (const auto &item : std::as_const(connected))
        spanning(item.first->start).children.append(item);
    QList<Marker> markers = timeline.markers.value_or(QList<Marker>());
    std::sort(markers.begin(), markers.end(), [](const Marker &a, const Marker &b) { return a.time < b.time; });
    for (const Marker &m : std::as_const(markers))
        spanning(m.time).markers.append(m);

    QString xml = QStringLiteral("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE fcpxml>\n"
                                 "<fcpxml version=\"1.10\">\n    <resources>\n");
    const QString space = project.hdr.value_or(false) ? QStringLiteral("9-18-9 (Rec. 2020 HLG)")
                                                      : QStringLiteral("1-1-1 (Rec. 709)");
    const QString rate = std::abs(timeline.fps - std::round(timeline.fps)) < 0.01
                             ? QString::number(std::lround(timeline.fps))
                             : QString::number(timeline.fps, 'f', 2);
    xml += "        <format id=\"r1\" name=\"FFVideoFormat" + QString::number(timeline.height) + "p" + rate
           + "\" frameDuration=\"" + fd.str() + "\" width=\"" + QString::number(timeline.width) + "\" height=\""
           + QString::number(timeline.height) + "\" colorSpace=\"" + space + "\"/>\n";
    for (const MediaAsset *a : std::as_const(assets)) {
        const QString id = assetFormat.value(a->id);
        if (id.isEmpty() || id == "r1")
            continue;
        xml += "        <format id=\"" + id + "\" frameDuration=\""
               + frameDuration(a->fps > 0 ? a->fps : timeline.fps).str() + "\" width=\""
               + QString::number(std::max(2, a->width)) + "\" height=\"" + QString::number(std::max(2, a->height))
               + "\"/>\n";
    }
    for (const MediaAsset *a : std::as_const(assets)) {
        const QString src = QUrl::fromLocalFile(a->resolvedPath.isEmpty() ? a->path : a->resolvedPath)
                                .toString(QUrl::FullyEncoded);
        const bool picture = a->kind == "video" || a->kind == "image";
        QString attrs = "id=\"" + assetRef.value(a->id) + "\" name=\"" + esc(a->name) + "\" start=\"0s\" duration=\""
                        + (a->kind == "image" ? QStringLiteral("0s") : larger(fd, snap(a->duration)).str()) + "\"";
        if (picture)
            attrs += " hasVideo=\"1\" format=\"" + assetFormat.value(a->id) + "\"";
        if (a->kind == "audio" || a->hasAudio)
            attrs += " hasAudio=\"1\" audioSources=\"1\" audioChannels=\"2\" audioRate=\"48000\"";
        xml += "        <asset " + attrs + ">\n            <media-rep kind=\"original-media\" src=\"" + esc(src)
               + "\"/>\n        </asset>\n";
    }
    if (dissolve)
        xml += "        <effect id=\"" + dissolveId
               + "\" name=\"Cross Dissolve\" uid=\"FxPlug:4731E73A-8DAC-4113-9A30-AE85B1761265\"/>\n";
    if (titles)
        xml += "        <effect id=\"" + titleId
               + "\" name=\"Basic Title\" uid=\".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti\"/>\n";
    if (solids)
        xml += "        <effect id=\"" + solidId
               + "\" name=\"Custom\" uid=\".../Generators.localized/Solids.localized/Custom.localized/Custom.motn\"/>\n";

    xml += "    </resources>\n    <library>\n        <event name=\"" + esc(name) + "\">\n            <project name=\""
           + esc(name) + "\">\n                <sequence format=\"r1\" duration=\"" + total.str()
           + "\" tcStart=\"0s\" tcFormat=\"NDF\" audioLayout=\"stereo\" audioRate=\"48k\">\n                    <spine>\n";
    const QString indent = QStringLiteral("                        ");
    for (const Segment &segment : std::as_const(segments)) {
        if (segment.transition) {
            const Rational d = larger(fd, snap(segment.clip->transitionIn->duration));
            const Rational from = larger(Rational(), segment.offset - Rational(d.num, d.den * 2));
            xml += indent + "<transition name=\"Cross Dissolve\" offset=\"" + from.str() + "\" duration=\"" + d.str()
                   + "\">\n" + indent + "    <filter-video ref=\"" + dissolveId + "\" name=\"Cross Dissolve\"/>\n"
                   + indent + "</transition>\n";
        }
        // Children and markers are timed in the parent's own source time.
        const Clip *c = segment.clip;
        const Rational local = c && c->kind == "video" && !flag(*c, "freeze") ? snap(c->sourceStart) : Rational();
        QString nested;
        for (const auto &[child, lane] : segment.children)
            nested += element(*child, local + (snap(child->start) - segment.offset), larger(fd, snap(child->duration)),
                              lane, QString(), indent + "    ");
        for (const Marker &m : segment.markers)
            nested += indent + "    <marker start=\"" + (local + (snap(m.time) - segment.offset)).str()
                      + "\" duration=\"" + fd.str() + "\" value=\""
                      + esc(m.name.isEmpty() ? QStringLiteral("Marker") : m.name) + "\"/>\n";
        if (c && c->kind != "camera" && c->kind != "light")
            xml += element(*c, segment.offset, segment.duration, std::nullopt, nested, indent);
        else
            xml += indent + "<gap name=\"Gap\" offset=\"" + segment.offset.str() + "\" duration=\""
                   + segment.duration.str() + "\" start=\"0s\">\n" + nested + indent + "</gap>\n";
    }
    xml += "                    </spine>\n                </sequence>\n            </project>\n        </event>\n"
           "    </library>\n</fcpxml>\n";
    return xml;
}

} // namespace moga
