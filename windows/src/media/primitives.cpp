#include "primitives.h"

#include <QHash>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointF>

#include <algorithm>
#include <cmath>
#include <limits>

namespace moga::primitives {

namespace {

constexpr double kPi = 3.14159265358979323846;

int vertex(Mesh &m, double x, double y, double z)
{
    m.vertices.push_back({x, y, z});
    return int(m.vertices.size()) - 1;
}

void tri(Mesh &m, int a, int b, int c) { m.triangles.push_back({a, b, c}); }
void quad(Mesh &m, int a, int b, int c, int d)
{
    tri(m, a, b, c);
    tri(m, a, c, d);
}

// A stack of rings (each a full turn of `segments` vertices), joined ring to ring by quads. When
// `poleTop` / `poleBottom` are true the first / last ring is one point (a cone or a sphere's pole).
void rings(Mesh &m, const std::vector<std::vector<int>> &rows, bool poleTop, bool poleBottom)
{
    for (size_t r = 0; r + 1 < rows.size(); ++r) {
        const std::vector<int> &a = rows[r], &b = rows[r + 1];
        const size_t n = std::max(a.size(), b.size());
        for (size_t i = 0; i < n; ++i) {
            const size_t j = (i + 1) % n;
            if (a.size() == 1) { // top pole fan
                tri(m, a[0], b[i % b.size()], b[j % b.size()]);
            } else if (b.size() == 1) { // bottom pole fan
                tri(m, a[i], a[j], b[0]);
            } else {
                quad(m, a[i], a[j], b[j], b[i]);
            }
        }
    }
    (void) poleTop;
    (void) poleBottom;
}

Mesh cube()
{
    Mesh m;
    const double h = 0.5;
    // 0..3 bottom (y = -h), 4..7 top (y = +h); (x, z) corners
    vertex(m, -h, -h, -h); vertex(m, h, -h, -h); vertex(m, h, -h, h); vertex(m, -h, -h, h);
    vertex(m, -h, h, -h); vertex(m, h, h, -h); vertex(m, h, h, h); vertex(m, -h, h, h);
    quad(m, 0, 1, 2, 3); // top (y = -h)
    quad(m, 4, 7, 6, 5); // bottom (y = +h)
    quad(m, 0, 4, 5, 1);
    quad(m, 1, 5, 6, 2);
    quad(m, 2, 6, 7, 3);
    quad(m, 3, 7, 4, 0);
    return m;
}

Mesh sphere(int ringsCount = 24, int segments = 36)
{
    Mesh m;
    std::vector<std::vector<int>> rows;
    for (int i = 0; i <= ringsCount; ++i) {
        const double theta = -kPi / 2 + kPi * double(i) / ringsCount; // -90..90
        const double y = 0.5 * std::sin(theta), r = 0.5 * std::cos(theta);
        if (i == 0 || i == ringsCount) {
            rows.push_back({vertex(m, 0, y, 0)});
            continue;
        }
        std::vector<int> row;
        for (int j = 0; j < segments; ++j) {
            const double phi = 2 * kPi * double(j) / segments;
            row.push_back(vertex(m, r * std::cos(phi), y, r * std::sin(phi)));
        }
        rows.push_back(row);
    }
    rings(m, rows, true, true);
    return m;
}

Mesh cylinder(int segments = 36)
{
    Mesh m;
    std::vector<std::vector<int>> rows;
    const double h = 0.5, r = 0.5;
    for (const double y : {-h, h}) {
        std::vector<int> row;
        for (int j = 0; j < segments; ++j) {
            const double phi = 2 * kPi * double(j) / segments;
            row.push_back(vertex(m, r * std::cos(phi), y, r * std::sin(phi)));
        }
        rows.push_back(row);
    }
    rings(m, rows, false, false);
    // Caps: a centre vertex and a fan over the ring.
    const int top = vertex(m, 0, -h, 0), bottom = vertex(m, 0, h, 0);
    for (int j = 0; j < segments; ++j) {
        const int i0 = rows[0][j], i1 = rows[0][(j + 1) % segments];
        tri(m, top, i0, i1);
        const int b0 = rows[1][j], b1 = rows[1][(j + 1) % segments];
        tri(m, bottom, b1, b0);
    }
    return m;
}

Mesh cone(int segments = 36)
{
    Mesh m;
    // Apex up in a Y-down world (y = -0.5), base at y = +0.5.
    const int apex = vertex(m, 0, -0.5, 0);
    std::vector<int> base;
    for (int j = 0; j < segments; ++j) {
        const double phi = 2 * kPi * double(j) / segments;
        base.push_back(vertex(m, 0.5 * std::cos(phi), 0.5, 0.5 * std::sin(phi)));
    }
    for (int j = 0; j < segments; ++j)
        tri(m, apex, base[j], base[(j + 1) % segments]);
    const int centre = vertex(m, 0, 0.5, 0);
    for (int j = 0; j < segments; ++j)
        tri(m, centre, base[(j + 1) % segments], base[j]);
    return m;
}

Mesh torus(int ringSegments = 36, int pipeSegments = 18)
{
    Mesh m;
    const double R = 0.4, r = 0.16;
    std::vector<std::vector<int>> rows;
    for (int i = 0; i < ringSegments; ++i) {
        const double u = 2 * kPi * double(i) / ringSegments;
        std::vector<int> row;
        for (int j = 0; j < pipeSegments; ++j) {
            const double v = 2 * kPi * double(j) / pipeSegments;
            row.push_back(vertex(m, (R + r * std::cos(v)) * std::cos(u), r * std::sin(v),
                                 (R + r * std::cos(v)) * std::sin(u)));
        }
        rows.push_back(row);
    }
    rows.push_back(rows.front()); // closes the ring
    rings(m, rows, false, false);
    return m;
}

Mesh capsule(int segments = 32, int capRings = 8)
{
    Mesh m;
    const double r = 0.3, cylHalf = 0.2; // height = 0.2 + 0.3 + 0.2 + 0.3 = 1
    std::vector<std::vector<int>> rows;
    // Top cap: from the top pole (y = -0.5) to the equator (y = -0.2).
    for (int i = 0; i <= capRings; ++i) {
        const double theta = -kPi / 2 + (kPi / 2) * double(i) / capRings;
        const double y = -cylHalf + r * std::sin(theta), rr = r * std::cos(theta);
        if (i == 0) {
            rows.push_back({vertex(m, 0, y, 0)});
            continue;
        }
        std::vector<int> row;
        for (int j = 0; j < segments; ++j) {
            const double phi = 2 * kPi * double(j) / segments;
            row.push_back(vertex(m, rr * std::cos(phi), y, rr * std::sin(phi)));
        }
        rows.push_back(row);
    }
    // Bottom cap: from the lower equator (y = +0.2) down to the bottom pole (y = +0.5).
    for (int i = 1; i <= capRings; ++i) {
        const double theta = (kPi / 2) * double(i) / capRings;
        const double y = cylHalf + r * std::sin(theta), rr = r * std::cos(theta);
        if (i == capRings) {
            rows.push_back({vertex(m, 0, y, 0)});
            continue;
        }
        std::vector<int> row;
        for (int j = 0; j < segments; ++j) {
            const double phi = 2 * kPi * double(j) / segments;
            row.push_back(vertex(m, rr * std::cos(phi), y, rr * std::sin(phi)));
        }
        rows.push_back(row);
    }
    rings(m, rows, true, true);
    return m;
}

Mesh pyramid()
{
    Mesh m;
    const double h = 0.5;
    const int apex = vertex(m, 0, -h, 0); // up in a Y-down world
    const int a = vertex(m, -h, h, -h), b = vertex(m, h, h, -h), c = vertex(m, h, h, h), d = vertex(m, -h, h, h);
    tri(m, apex, a, b);
    tri(m, apex, b, c);
    tri(m, apex, c, d);
    tri(m, apex, d, a);
    quad(m, a, d, c, b);
    return m;
}

} // namespace

std::optional<Mesh> parse(const QByteArray &json)
{
    const QJsonDocument doc = QJsonDocument::fromJson(json);
    if (!doc.isObject())
        return std::nullopt;
    const QJsonObject o = doc.object();
    const QString shape = o.value(QLatin1String("shape")).toString().trimmed().toLower();
    Mesh m;
    if (shape == QLatin1String("cube")) m = cube();
    else if (shape == QLatin1String("sphere")) m = sphere();
    else if (shape == QLatin1String("cylinder")) m = cylinder();
    else if (shape == QLatin1String("cone")) m = cone();
    else if (shape == QLatin1String("torus")) m = torus();
    else if (shape == QLatin1String("capsule")) m = capsule();
    else if (shape == QLatin1String("pyramid")) m = pyramid();
    else
        return std::nullopt;
    QString hex = o.value(QLatin1String("color")).toString().trimmed();
    if (hex.startsWith(QLatin1Char('#')))
        hex.remove(0, 1);
    bool ok = hex.size() == 6;
    const uint v = hex.toUInt(&ok, 16);
    ok = ok && hex.size() == 6;
    if (ok)
        m.color = QColor(int((v >> 16) & 255), int((v >> 8) & 255), int(v & 255));
    return m;
}

void rasterize(QImage &layer, const Mesh &mesh, const l3d::Mat4 &world, const l3d::Camera &camera,
               const std::vector<l3d::Light> &lights)
{
    const int w = layer.width(), h = layer.height();
    if (w <= 0 || h <= 0 || mesh.triangles.empty() || layer.format() != QImage::Format_ARGB32_Premultiplied)
        return;
    const QSizeF canvas(w, h);
    struct Point {
        double x = 0, y = 0, depth = 0;
        bool ok = false;
    };
    std::vector<Point> screen(mesh.vertices.size());
    for (size_t i = 0; i < mesh.vertices.size(); ++i) {
        const l3d::Vec3 wp = l3d::point(world, mesh.vertices[i]);
        screen[i].depth = l3d::depthOf(camera, wp);
        const auto s = l3d::screenFraction(wp, camera, canvas);
        screen[i].ok = bool(s) && screen[i].depth > 1.0; // triangles touching the near plane are dropped
        if (screen[i].ok) {
            screen[i].x = s->x() * w;
            screen[i].y = s->y() * h;
        }
    }
    const double baseR = mesh.color.redF(), baseG = mesh.color.greenF(), baseB = mesh.color.blueF();
    std::vector<float> zbuf(size_t(w) * size_t(h), std::numeric_limits<float>::infinity());
    for (const Mesh::Tri &t : mesh.triangles) {
        const Point &a = screen[size_t(t.a)], &b = screen[size_t(t.b)], &c = screen[size_t(t.c)];
        if (!a.ok || !b.ok || !c.ok)
            continue;
        const double area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y);
        if (std::abs(area) < 1e-9)
            continue;
        // Flat shading of the face, both sides lit: the normal turned toward the camera.
        const l3d::Vec3 p0 = l3d::point(world, mesh.vertices[size_t(t.a)]);
        const l3d::Vec3 p1 = l3d::point(world, mesh.vertices[size_t(t.b)]);
        const l3d::Vec3 p2 = l3d::point(world, mesh.vertices[size_t(t.c)]);
        l3d::Vec3 n = l3d::normalized(l3d::cross(p1 - p0, p2 - p0));
        const l3d::Vec3 centre = {(p0.x + p1.x + p2.x) / 3, (p0.y + p1.y + p2.y) / 3, (p0.z + p1.z + p2.z) / 3};
        if (l3d::dot(n, camera.position - centre) < 0)
            n = n * -1.0;
        const l3d::Shading s = l3d::shadeAt(lights, n, centre, camera.position);
        const int R = int(std::clamp(baseR * s.dr + s.sr, 0.0, 1.0) * 255 + 0.5);
        const int G = int(std::clamp(baseG * s.dg + s.sg, 0.0, 1.0) * 255 + 0.5);
        const int B = int(std::clamp(baseB * s.db + s.sb, 0.0, 1.0) * 255 + 0.5);
        const QRgb pixel = qRgba(R, G, B, 255);
        const int minX = std::clamp(int(std::floor(std::min({a.x, b.x, c.x}))), 0, w - 1);
        const int maxX = std::clamp(int(std::ceil(std::max({a.x, b.x, c.x}))), 0, w - 1);
        const int minY = std::clamp(int(std::floor(std::min({a.y, b.y, c.y}))), 0, h - 1);
        const int maxY = std::clamp(int(std::ceil(std::max({a.y, b.y, c.y}))), 0, h - 1);
        const double invArea = 1.0 / area;
        for (int y = minY; y <= maxY; ++y) {
            float *zrow = zbuf.data() + size_t(y) * size_t(w);
            QRgb *line = reinterpret_cast<QRgb *>(layer.scanLine(y));
            for (int x = minX; x <= maxX; ++x) {
                const double px = x + 0.5, py = y + 0.5;
                const double w0 = ((b.x - px) * (c.y - py) - (c.x - px) * (b.y - py)) * invArea;
                const double w1 = ((c.x - px) * (a.y - py) - (a.x - px) * (c.y - py)) * invArea;
                const double w2 = 1.0 - w0 - w1;
                if (w0 < -1e-9 || w1 < -1e-9 || w2 < -1e-9)
                    continue;
                const double invZ = w0 / a.depth + w1 / b.depth + w2 / c.depth;
                if (invZ <= 0)
                    continue;
                const float depth = float(1.0 / invZ);
                if (depth >= zrow[x])
                    continue;
                zrow[x] = depth;
                line[x] = pixel;
            }
        }
    }
}

std::vector<std::vector<QPointF>> outline(const QImage &image, int maxSide)
{
    std::vector<std::vector<QPointF>> loops;
    if (image.isNull() || image.width() < 3 || image.height() < 3)
        return loops;
    QImage src = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
    const int longest = std::max(src.width(), src.height());
    if (maxSide > 0 && longest > maxSide) {
        const double k = double(maxSide) / longest;
        src = src.scaled(std::max(3, int(std::lround(src.width() * k))), std::max(3, int(std::lround(src.height() * k))),
                         Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                  .convertToFormat(QImage::Format_ARGB32_Premultiplied);
    }
    const int w = src.width(), h = src.height();
    const auto filled = [&](int x, int y) {
        return x >= 0 && y >= 0 && x < w && y < h && qAlpha(src.pixel(x, y)) >= 128;
    };
    // Boundary edges of the filled pixels, directed clockwise around the fill (screen coords, y down):
    // the edges of a filled region chain into its outline, and an empty hole inside chains the other way.
    struct Edge {
        int x0, y0, x1, y1;
        bool used = false;
    };
    std::vector<Edge> edges;
    const auto key = [w](int x, int y) { return qint64(y) * (w + 1) + x; };
    QHash<qint64, std::vector<int>> from;
    const auto addEdge = [&](int x0, int y0, int x1, int y1) {
        from[key(x0, y0)].push_back(int(edges.size()));
        edges.push_back({x0, y0, x1, y1, false});
    };
    for (int y = 0; y < h; ++y)
        for (int x = 0; x < w; ++x) {
            if (!filled(x, y))
                continue;
            if (!filled(x, y - 1)) addEdge(x, y, x + 1, y);         // top, to the right
            if (!filled(x + 1, y)) addEdge(x + 1, y, x + 1, y + 1); // right, down
            if (!filled(x, y + 1)) addEdge(x + 1, y + 1, x, y + 1); // bottom, to the left
            if (!filled(x - 1, y)) addEdge(x, y + 1, x, y);         // left, up
        }
    for (int start = 0; start < int(edges.size()); ++start) {
        if (edges[size_t(start)].used)
            continue;
        std::vector<QPointF> loop;
        int current = start;
        while (true) {
            Edge &e = edges[size_t(current)];
            if (e.used)
                break;
            e.used = true;
            loop.push_back(QPointF(e.x0, e.y0));
            int next = -1;
            if (const auto it = from.constFind(key(e.x1, e.y1)); it != from.constEnd())
                for (const int candidate : it.value())
                    if (!edges[size_t(candidate)].used) {
                        next = candidate;
                        break;
                    }
            if (next < 0)
                break;
            current = next;
            if (current == start)
                break;
        }
        if (loop.size() < 4)
            continue;
        // Straight runs compressed: a point is kept only where the boundary turns.
        std::vector<QPointF> kept;
        for (size_t i = 0; i < loop.size(); ++i) {
            const QPointF &prev = loop[(i + loop.size() - 1) % loop.size()];
            const QPointF &pt = loop[i];
            const QPointF &nextP = loop[(i + 1) % loop.size()];
            const double cross = (pt.x() - prev.x()) * (nextP.y() - pt.y()) - (pt.y() - prev.y()) * (nextP.x() - pt.x());
            if (std::abs(cross) > 1e-9)
                kept.push_back(pt);
        }
        if (kept.size() < 3)
            continue;
        const double sx = double(image.width()) / w, sy = double(image.height()) / h;
        for (QPointF &pt : kept)
            pt = QPointF(pt.x() * sx, pt.y() * sy);
        loops.push_back(std::move(kept));
    }
    return loops;
}

} // namespace moga::primitives
