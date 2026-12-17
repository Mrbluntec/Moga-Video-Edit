#include "primitives.h"

#include <QFile>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QList>
#include <QPointF>
#include <QUrl>

#include <algorithm>
#include <cmath>
#include <cstring>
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

// Centres the mesh on the origin and scales it so its longest side is 2.0 (Mac
// Model3DRenderer.normalize): the compositor draws a model unit at a quarter of the frame.
void normalizeMesh(Mesh &m)
{
    if (m.vertices.empty())
        return;
    l3d::Vec3 lo = m.vertices[0], hi = lo;
    for (const l3d::Vec3 &v : m.vertices) {
        lo.x = std::min(lo.x, v.x);
        lo.y = std::min(lo.y, v.y);
        lo.z = std::min(lo.z, v.z);
        hi.x = std::max(hi.x, v.x);
        hi.y = std::max(hi.y, v.y);
        hi.z = std::max(hi.z, v.z);
    }
    const l3d::Vec3 c{(lo.x + hi.x) / 2, (lo.y + hi.y) / 2, (lo.z + hi.z) / 2};
    const double extent = std::max({hi.x - lo.x, hi.y - lo.y, hi.z - lo.z});
    const double k = extent > 1e-5 ? 2.0 / extent : 1.0;
    for (l3d::Vec3 &v : m.vertices)
        v = (v - c) * k;
}

// The default colour the Mac gives a model without a material (ensureMaterials).
QColor modelGrey() { return QColor::fromRgbF(0.78, 0.80, 0.84); }

quint32 u32le(const QByteArray &d, qsizetype at)
{
    if (at < 0 || at + 4 > d.size())
        return 0;
    const auto *b = reinterpret_cast<const uchar *>(d.constData() + at);
    return quint32(b[0]) | quint32(b[1]) << 8 | quint32(b[2]) << 16 | quint32(b[3]) << 24;
}

float f32le(const QByteArray &d, qsizetype at)
{
    const quint32 u = u32le(d, at);
    float f = 0;
    std::memcpy(&f, &u, 4);
    return f;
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
    normalizeMesh(m);
    return m;
}

std::optional<Mesh> parseObj(const QByteArray &data)
{
    Mesh m;
    m.color = modelGrey();
    for (QByteArray line : data.split('\n')) {
        if (line.endsWith('\r'))
            line.chop(1);
        if (line.startsWith("v ")) {
            const QList<QByteArray> p = line.mid(2).simplified().split(' ');
            if (p.size() >= 3)
                m.vertices.push_back({p[0].toFloat(), -p[1].toFloat(), -p[2].toFloat()}); // Y-up file, Y-down world
        } else if (line.startsWith("f ")) {
            const QList<QByteArray> p = line.mid(2).simplified().split(' ');
            QList<int> face;
            for (const QByteArray &token : p) {
                const int rawIndex = token.section('/', 0, 0).toInt();
                const int n = int(m.vertices.size());
                const int index = rawIndex < 0 ? n + rawIndex : rawIndex - 1;
                if (rawIndex != 0 && index >= 0 && index < n)
                    face.append(index);
            }
            for (int i = 1; i + 1 < face.size(); ++i) // a polygon is fanned into triangles
                m.triangles.push_back({face[0], face[i], face[i + 1]});
        }
    }
    if (m.triangles.empty())
        return std::nullopt;
    normalizeMesh(m);
    return m;
}

std::optional<Mesh> parseStl(const QByteArray &data)
{
    Mesh m;
    m.color = modelGrey();
    const quint32 count = data.size() >= 84 ? u32le(data, 80) : 0;
    if (count > 0 && qsizetype(data.size()) == 84 + qsizetype(count) * 50) {
        // Binary STL: 80-byte header, count, then 50 bytes a facet (normal + 3 vertices + attribute).
        for (quint32 i = 0; i < count; ++i) {
            const qsizetype o = 84 + qsizetype(i) * 50 + 12; // after the normal
            const int base = int(m.vertices.size());
            for (int k = 0; k < 3; ++k) {
                const float x = f32le(data, o + k * 12), y = f32le(data, o + k * 12 + 4), z = f32le(data, o + k * 12 + 8);
                m.vertices.push_back({x, -y, -z});
            }
            m.triangles.push_back({base, base + 1, base + 2});
        }
    } else {
        // ASCII STL: three "vertex x y z" lines per facet.
        int seen = 0;
        for (QByteArray line : data.split('\n')) {
            line = line.trimmed();
            if (!line.startsWith("vertex "))
                continue;
            const QList<QByteArray> p = line.mid(7).simplified().split(' ');
            if (p.size() < 3)
                continue;
            m.vertices.push_back({p[0].toFloat(), -p[1].toFloat(), -p[2].toFloat()});
            if (++seen % 3 == 0) {
                const int base = int(m.vertices.size()) - 3;
                m.triangles.push_back({base, base + 1, base + 2});
            }
        }
    }
    if (m.triangles.empty())
        return std::nullopt;
    normalizeMesh(m);
    return m;
}

namespace {

// A glTF document's meshes as one Mesh: buffers come from the GLB's binary chunk or from the .bin
// files / data: URIs of a .gltf (bufferViews name their buffer). First primitive of each mesh,
// POSITION + indices, the colour of the material's baseColorFactor, no node transforms or textures
// (as the Mac's GLBLoader).
std::optional<Mesh> buildGltf(const QJsonObject &root, const QList<QByteArray> &buffers)
{
    if (buffers.isEmpty())
        return std::nullopt;
    const QJsonArray meshes = root.value(QLatin1String("meshes")).toArray();
    const QJsonArray accessors = root.value(QLatin1String("accessors")).toArray();
    const QJsonArray views = root.value(QLatin1String("bufferViews")).toArray();
    const QJsonArray materials = root.value(QLatin1String("materials")).toArray();
    Mesh m;
    m.color = modelGrey();
    for (const QJsonValue &meshValue : meshes) {
        const QJsonArray prims = meshValue.toObject().value(QLatin1String("primitives")).toArray();
        if (prims.isEmpty())
            continue;
        const QJsonObject prim = prims.first().toObject(); // the Mac's GLBLoader also takes the first
        const int posIndex = prim.value(QLatin1String("attributes")).toObject().value(QLatin1String("POSITION")).toInt(-1);
        if (posIndex < 0 || posIndex >= accessors.size())
            continue;
        const QJsonObject posAcc = accessors.at(posIndex).toObject();
        if (posAcc.value(QLatin1String("componentType")).toInt() != 5126) // FLOAT
            continue;
        const int posViewIndex = posAcc.value(QLatin1String("bufferView")).toInt(-1);
        if (posViewIndex < 0 || posViewIndex >= views.size())
            continue;
        const QJsonObject posView = views.at(posViewIndex).toObject();
        const int posCount = posAcc.value(QLatin1String("count")).toInt();
        const qsizetype posOff = qsizetype(posView.value(QLatin1String("byteOffset")).toDouble(0))
            + qsizetype(posAcc.value(QLatin1String("byteOffset")).toDouble(0));
        const int posStride = posView.value(QLatin1String("byteStride")).toInt(12);
        const QByteArray &posBuf = buffers.at(std::clamp(posView.value(QLatin1String("buffer")).toInt(0), 0, int(buffers.size()) - 1));
        if (posBuf.isEmpty())
            continue;
        const int base = int(m.vertices.size());
        for (int i = 0; i < posCount; ++i) {
            const qsizetype o = posOff + qsizetype(i) * posStride;
            const float x = f32le(posBuf, o), y = f32le(posBuf, o + 4), z = f32le(posBuf, o + 8);
            m.vertices.push_back({x, -y, -z}); // glTF is Y-up with +Z toward the viewer (Mac flips both)
        }
        std::vector<quint32> idx;
        const int idxIndex = prim.value(QLatin1String("indices")).toInt(-1);
        if (idxIndex >= 0 && idxIndex < accessors.size()) {
            const QJsonObject ia = accessors.at(idxIndex).toObject();
            const int ivIndex = ia.value(QLatin1String("bufferView")).toInt(-1);
            if (ivIndex >= 0 && ivIndex < views.size()) {
                const QJsonObject iv = views.at(ivIndex).toObject();
                const int comp = ia.value(QLatin1String("componentType")).toInt();
                const int size = comp == 5125 ? 4 : comp == 5123 ? 2 : 1;
                const int count = ia.value(QLatin1String("count")).toInt();
                const qsizetype off = qsizetype(iv.value(QLatin1String("byteOffset")).toDouble(0))
                    + qsizetype(ia.value(QLatin1String("byteOffset")).toDouble(0));
                const QByteArray &idxBuf = buffers.at(std::clamp(iv.value(QLatin1String("buffer")).toInt(0), 0, int(buffers.size()) - 1));
                idx.reserve(size_t(count));
                for (int i = 0; i < count; ++i) {
                    const qsizetype o = off + qsizetype(i) * size;
                    if (o + size > idxBuf.size())
                        break;
                    idx.push_back(u32le(idxBuf, o) & (size == 4 ? 0xFFFFFFFFu : size == 2 ? 0xFFFFu : 0xFFu));
                }
            }
        }
        if (idx.empty())
            for (int i = 0; i < posCount; ++i)
                idx.push_back(quint32(i));
        for (size_t i = 0; i + 2 < idx.size(); i += 3)
            if (idx[i] < quint32(posCount) && idx[i + 1] < quint32(posCount) && idx[i + 2] < quint32(posCount))
                m.triangles.push_back({base + int(idx[i]), base + int(idx[i + 1]), base + int(idx[i + 2])});
        // The colour of a named material: its baseColorFactor (Mac GLBLoader).
        const int materialIndex = prim.value(QLatin1String("material")).toInt(-1);
        if (materialIndex >= 0 && materialIndex < materials.size()) {
            const QJsonArray c = materials.at(materialIndex).toObject()
                .value(QLatin1String("pbrMetallicRoughness")).toObject()
                .value(QLatin1String("baseColorFactor")).toArray();
            if (c.size() >= 3)
                m.color = QColor::fromRgbF(float(c.at(0).toDouble()), float(c.at(1).toDouble()), float(c.at(2).toDouble()));
        }
    }
    if (m.triangles.empty())
        return std::nullopt;
    normalizeMesh(m);
    return m;
}

} // namespace

std::optional<Mesh> parseGlb(const QByteArray &data)
{
    if (data.size() < 20 || u32le(data, 0) != 0x46546C67u) // "glTF"
        return std::nullopt;
    QByteArray json, bin;
    qsizetype at = 12;
    while (at + 8 <= data.size()) {
        const quint32 len = u32le(data, at), type = u32le(data, at + 4);
        at += 8;
        if (at + qsizetype(len) > data.size())
            return std::nullopt;
        if (type == 0x4E4F534Au) // "JSON"
            json = data.mid(at, int(len));
        else if (type == 0x004E4942u) // "BIN\0"
            bin = data.mid(at, int(len));
        at += len;
    }
    if (json.isEmpty() || bin.isEmpty())
        return std::nullopt;
    const QJsonDocument doc = QJsonDocument::fromJson(json);
    if (!doc.isObject())
        return std::nullopt;
    return buildGltf(doc.object(), QList<QByteArray>{bin});
}

std::optional<Mesh> parseGltf(const QByteArray &data, const QString &baseDir)
{
    const QJsonDocument doc = QJsonDocument::fromJson(data);
    if (!doc.isObject())
        return std::nullopt;
    const QJsonObject root = doc.object();
    QList<QByteArray> buffers;
    for (const QJsonValue &value : root.value(QLatin1String("buffers")).toArray()) {
        const QString uri = value.toObject().value(QLatin1String("uri")).toString();
        QByteArray bytes;
        if (uri.startsWith(QLatin1String("data:"))) {
            const qsizetype comma = uri.indexOf(QLatin1Char(','));
            if (comma >= 0)
                bytes = QByteArray::fromBase64(uri.mid(comma + 1).toLatin1());
        } else if (!uri.isEmpty() && !baseDir.isEmpty()) {
            QFile file(baseDir + QLatin1Char('/') + QUrl::fromPercentEncoding(uri.toUtf8()));
            if (file.open(QIODevice::ReadOnly))
                bytes = file.readAll();
        }
        buffers.append(bytes);
    }
    if (buffers.isEmpty())
        return std::nullopt;
    return buildGltf(root, buffers);
}

std::optional<Mesh> parseModel(const QByteArray &data, const QString &extension, const QString &baseDir)
{
    const QString ext = extension.trimmed().toLower();
    if (ext == QLatin1String("moga3d"))
        return parse(data);
    if (ext == QLatin1String("obj"))
        return parseObj(data);
    if (ext == QLatin1String("stl"))
        return parseStl(data);
    if (ext == QLatin1String("glb"))
        return parseGlb(data);
    if (ext == QLatin1String("gltf"))
        return parseGltf(data, baseDir);
    return std::nullopt;
}

void rasterize(QImage &layer, const Mesh &mesh, const l3d::Mat4 &world, const l3d::Camera &camera,
               const std::vector<l3d::Light> &lights, const l3d::Material &material, double ambientOcclusion)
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
        const l3d::Shading s = l3d::shadeAt(lights, n, centre, camera.position, material);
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
    // Ambient occlusion (Mac camera ambientOcclusion, SceneKit SSAO): a cheap screen-space stand-in —
    // a pixel whose neighbours one step away are clearly in front of it sits in a crease and darkens.
    if (ambientOcclusion > 0.01) {
        const int R = std::max(2, std::min(w, h) / 64);
        static const int dirs[8][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {-1, -1}, {1, -1}, {-1, 1}};
        const double strength = std::clamp(ambientOcclusion, 0.0, 100.0) / 100.0 * 1.5;
        for (int y = 0; y < h; ++y) {
            QRgb *line = reinterpret_cast<QRgb *>(layer.scanLine(y));
            for (int x = 0; x < w; ++x) {
                const float z = zbuf[size_t(y) * size_t(w) + size_t(x)];
                if (!std::isfinite(z))
                    continue;
                double occ = 0;
                int used = 0;
                for (const auto &d : dirs) {
                    const int nx = std::clamp(x + d[0] * R, 0, w - 1), ny = std::clamp(y + d[1] * R, 0, h - 1);
                    const float nz = zbuf[size_t(ny) * size_t(w) + size_t(nx)];
                    if (!std::isfinite(nz))
                        continue;
                    occ += std::clamp((double(z) - double(nz)) / std::max(1.0, double(z)) * 12.0, 0.0, 1.0);
                    ++used;
                }
                if (used == 0 || occ <= 0)
                    continue;
                const double dark = 1.0 - strength * (occ / used);
                const QRgb p = line[x];
                line[x] = qRgba(int(qRed(p) * dark), int(qGreen(p) * dark), int(qBlue(p) * dark), qAlpha(p));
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
