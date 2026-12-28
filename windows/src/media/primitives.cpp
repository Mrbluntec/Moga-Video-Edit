#include "primitives.h"
#include "usd.h"

#include <QFile>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QList>
#include <QPointF>
#include <QRegularExpression>
#include <QUrl>
#include <QXmlStreamReader>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <functional>
#include <initializer_list>
#include <limits>
#include <memory>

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
                const int slash = token.indexOf('/');
                const int rawIndex = (slash < 0 ? token : token.left(slash)).toInt();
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

constexpr int kMaxNodeDepth = 64;                  // a scene tree deeper than this is a loop
constexpr size_t kMaxModelVertices = 20'000'000;   // instances of instances multiply

// Adds `part` to `m`, placed by `place`.
void append(Mesh &m, const Mesh &part, const l3d::Mat4 &place)
{
    const int base = int(m.vertices.size()), paints = int(m.paints.size());
    if (part.triangles.empty() || m.vertices.size() + part.vertices.size() > kMaxModelVertices)
        return;
    for (const l3d::Vec3 &v : part.vertices)
        m.vertices.push_back(l3d::point(place, v));
    // A part with paints of its own brings them; the others already point into the model's.
    const int shift = part.paints.empty() ? 0 : paints;
    m.paints.insert(m.paints.end(), part.paints.begin(), part.paints.end());
    for (const Mesh::Tri &t : part.triangles)
        m.triangles.push_back({base + t.a, base + t.b, base + t.c, t.paint < 0 ? -1 : t.paint + shift});
}

// A Y-up model with +Z toward the viewer becomes the port's world (the Mac flips both), normalised.
std::optional<Mesh> finishYUp(Mesh m)
{
    if (m.triangles.empty())
        return std::nullopt;
    for (l3d::Vec3 &v : m.vertices)
        v = {v.x, -v.y, -v.z};
    normalizeMesh(m);
    return m;
}

l3d::Mat4 quaternion(double x, double y, double z, double w)
{
    const double n = std::sqrt(x * x + y * y + z * z + w * w);
    if (n < 1e-9)
        return {};
    x /= n; y /= n; z /= n; w /= n;
    l3d::Mat4 r;
    r.at(0, 0) = 1 - 2 * (y * y + z * z); r.at(1, 0) = 2 * (x * y - z * w);     r.at(2, 0) = 2 * (x * z + y * w);
    r.at(0, 1) = 2 * (x * y + z * w);     r.at(1, 1) = 1 - 2 * (x * x + z * z); r.at(2, 1) = 2 * (y * z - x * w);
    r.at(0, 2) = 2 * (x * z - y * w);     r.at(1, 2) = 2 * (y * z + x * w);     r.at(2, 2) = 1 - 2 * (x * x + y * y);
    return r;
}

l3d::Mat4 gltfTransform(const QJsonObject &node)
{
    const auto read = [&node](const char *key, int count) {
        const QJsonArray a = node.value(QLatin1String(key)).toArray();
        std::vector<double> out;
        if (a.size() == count)
            for (const QJsonValue &v : a)
                out.push_back(v.toDouble());
        return out;
    };
    l3d::Mat4 m;
    if (const auto v = read("matrix", 16); !v.empty()) { // written by columns, like Mat4
        std::copy(v.begin(), v.end(), m.m.begin());
        return m;
    }
    if (const auto t = read("translation", 3); !t.empty())
        m = m * l3d::translation(t[0], t[1], t[2]);
    if (const auto q = read("rotation", 4); !q.empty())
        m = m * quaternion(q[0], q[1], q[2], q[3]);
    if (const auto s = read("scale", 3); !s.empty())
        m = m * l3d::scaling(s[0], s[1], s[2]);
    return m;
}

// A glTF document's meshes as one Mesh: buffers come from the GLB's binary chunk or from the .bin
// files / data: URIs of a .gltf (bufferViews name their buffer). First primitive of each mesh,
// POSITION + indices, the colour of the material's baseColorFactor, placed by the scene's nodes and
// without textures (as the Mac's GLBLoader).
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
    std::vector<Mesh> parts(size_t(meshes.size())); // by mesh index; a mesh that cannot be read stays empty
    for (qsizetype meshIndex = 0; meshIndex < meshes.size(); ++meshIndex) {
        Mesh &part = parts[size_t(meshIndex)];
        const QJsonValue meshValue = meshes.at(meshIndex);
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
        if (posCount <= 0 || posStride < 12 || posOff < 0 || posOff + qsizetype(posCount - 1) * posStride + 12 > posBuf.size())
            continue;
        for (int i = 0; i < posCount; ++i) {
            const qsizetype o = posOff + qsizetype(i) * posStride;
            const float x = f32le(posBuf, o), y = f32le(posBuf, o + 4), z = f32le(posBuf, o + 8);
            part.vertices.push_back({x, y, z});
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
                idx.reserve(size_t(std::clamp<qsizetype>(count, 0, idxBuf.size())));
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
                part.triangles.push_back({int(idx[i]), int(idx[i + 1]), int(idx[i + 2])});
        // The colour of a named material: its baseColorFactor (Mac GLBLoader).
        const int materialIndex = prim.value(QLatin1String("material")).toInt(-1);
        if (materialIndex >= 0 && materialIndex < materials.size()) {
            const QJsonArray c = materials.at(materialIndex).toObject()
                .value(QLatin1String("pbrMetallicRoughness")).toObject()
                .value(QLatin1String("baseColorFactor")).toArray();
            if (c.size() >= 3) {
                m.color = QColor::fromRgbF(float(c.at(0).toDouble()), float(c.at(1).toDouble()), float(c.at(2).toDouble()));
                for (Mesh::Tri &t : part.triangles)
                    t.paint = int(m.paints.size());
                m.paints.push_back(m.color);
            }
        }
    }
    const QJsonArray nodes = root.value(QLatin1String("nodes")).toArray();
    const std::function<void(int, const l3d::Mat4 &, int)> visit = [&](int index, const l3d::Mat4 &above, int depth) {
        if (index < 0 || index >= nodes.size() || depth > kMaxNodeDepth || m.vertices.size() > kMaxModelVertices)
            return;
        const QJsonObject node = nodes.at(index).toObject();
        const l3d::Mat4 here = above * gltfTransform(node);
        const int meshIndex = node.value(QLatin1String("mesh")).toInt(-1);
        if (meshIndex >= 0 && size_t(meshIndex) < parts.size())
            append(m, parts[size_t(meshIndex)], here);
        for (const QJsonValue &child : node.value(QLatin1String("children")).toArray())
            visit(child.toInt(-1), here, depth + 1);
    };
    const QJsonArray scenes = root.value(QLatin1String("scenes")).toArray();
    if (!scenes.isEmpty()) {
        const qsizetype scene = std::clamp<qsizetype>(root.value(QLatin1String("scene")).toInt(0), 0, scenes.size() - 1);
        for (const QJsonValue &node : scenes.at(scene).toObject().value(QLatin1String("nodes")).toArray())
            visit(node.toInt(-1), {}, 0);
    } else {
        for (const Mesh &part : parts)
            append(m, part, {});
    }
    return finishYUp(std::move(m));
}

// ---- COLLADA -------------------------------------------------------------------------------------------

struct Xml {
    QString name, text;
    QHash<QString, QString> attributes;
    std::vector<std::unique_ptr<Xml>> children;

    const Xml *child(QLatin1String wanted) const
    {
        for (const auto &c : children)
            if (c->name == wanted)
                return c.get();
        return nullptr;
    }
    // The first descendant along a path of names.
    const Xml *path(std::initializer_list<const char *> names) const
    {
        const Xml *at = this;
        for (const char *n : names)
            if (!(at = at->child(QLatin1String(n))))
                return nullptr;
        return at;
    }
    const Xml *anywhere(QLatin1String wanted) const
    {
        for (const auto &c : children) {
            if (c->name == wanted)
                return c.get();
            if (const Xml *found = c->anywhere(wanted))
                return found;
        }
        return nullptr;
    }
    QString attribute(const char *key) const { return attributes.value(QLatin1String(key)); }
};

struct Collada {
    std::unique_ptr<Xml> root;
    QHash<QString, const Xml *> byId;

    const Xml *ref(const QString &url) const
    {
        return url.startsWith(QLatin1Char('#')) ? byId.value(url.mid(1)) : nullptr;
    }
};

std::vector<double> numbers(const Xml *e)
{
    std::vector<double> out;
    if (!e)
        return out;
    static const QRegularExpression space(QStringLiteral("\\s+"));
    for (const QStringView part : QStringView(e->text).split(space, Qt::SkipEmptyParts)) {
        const double v = part.toDouble();
        out.push_back(std::isfinite(v) ? v : 0.0);
    }
    return out;
}

std::optional<Collada> readCollada(const QByteArray &data)
{
    Collada doc;
    std::vector<Xml *> open;
    QXmlStreamReader reader(data);
    while (!reader.atEnd()) {
        switch (reader.readNext()) {
        case QXmlStreamReader::StartElement: {
            if (open.size() > size_t(kMaxNodeDepth) * 4)
                return std::nullopt;
            auto element = std::make_unique<Xml>();
            element->name = reader.name().toString();
            for (const QXmlStreamAttribute &a : reader.attributes())
                element->attributes.insert(a.name().toString(), a.value().toString());
            Xml *raw = element.get();
            if (const QString id = raw->attribute("id"); !id.isEmpty())
                doc.byId.insert(id, raw);
            if (open.empty())
                doc.root = std::move(element);
            else
                open.back()->children.push_back(std::move(element));
            open.push_back(raw);
            break;
        }
        case QXmlStreamReader::Characters:
            if (!open.empty())
                open.back()->text += reader.text();
            break;
        case QXmlStreamReader::EndElement:
            if (!open.empty())
                open.pop_back();
            break;
        default:
            break;
        }
    }
    if (reader.hasError() || !doc.root || doc.root->name != QLatin1String("COLLADA"))
        return std::nullopt;
    return doc;
}

// The diffuse colour of a material (its effect's <diffuse><color>); a texture leaves the default.
std::optional<QColor> colladaColor(const Collada &doc, const Xml *material)
{
    const Xml *instance = material ? material->child(QLatin1String("instance_effect")) : nullptr;
    const Xml *effect = instance ? doc.ref(instance->attribute("url")) : nullptr;
    const Xml *diffuse = effect ? effect->anywhere(QLatin1String("diffuse")) : nullptr;
    const std::vector<double> c = numbers(diffuse ? diffuse->child(QLatin1String("color")) : nullptr);
    if (c.size() < 3)
        return std::nullopt;
    const auto unit = [](double v) { return float(std::clamp(v, 0.0, 1.0)); };
    return QColor::fromRgbF(unit(c[0]), unit(c[1]), unit(c[2]));
}

// A <geometry>'s polygons in its own space; `materials` are the materials bound to its symbols.
Mesh colladaGeometry(const Collada &doc, const Xml *geometry, const QHash<QString, const Xml *> &materials)
{
    Mesh part;
    const Xml *mesh = geometry ? geometry->child(QLatin1String("mesh")) : nullptr;
    if (!mesh)
        return part;
    QHash<const Xml *, int> bases; // each position source is read once
    for (const auto &group : mesh->children) {
        const QString &kind = group->name;
        const bool lists = kind == QLatin1String("polylist");
        if (!lists && kind != QLatin1String("triangles") && kind != QLatin1String("polygons")
            && kind != QLatin1String("trifans") && kind != QLatin1String("tristrips"))
            continue;
        int stride = 1, offset = -1;
        const Xml *source = nullptr;
        for (const auto &input : group->children) {
            if (input->name != QLatin1String("input"))
                continue;
            const int at = std::clamp(input->attribute("offset").toInt(), 0, 64);
            stride = std::max(stride, at + 1);
            if (input->attribute("semantic") != QLatin1String("VERTEX"))
                continue;
            offset = at;
            if (const Xml *vertices = doc.ref(input->attribute("source")))
                for (const auto &inner : vertices->children)
                    if (inner->name == QLatin1String("input") && inner->attribute("semantic") == QLatin1String("POSITION"))
                        source = doc.ref(inner->attribute("source"));
        }
        if (offset < 0 || !source)
            continue;
        if (!bases.contains(source)) {
            bases.insert(source, int(part.vertices.size()));
            const std::vector<double> values = numbers(source->child(QLatin1String("float_array")));
            const Xml *accessor = source->path({"technique_common", "accessor"});
            const size_t step = size_t(std::clamp(accessor && accessor->attributes.contains(QStringLiteral("stride"))
                                                      ? accessor->attribute("stride").toInt() : 3, 3, 64));
            const size_t first = accessor ? size_t(std::max(0, accessor->attribute("offset").toInt())) : 0;
            for (size_t i = first; i + 2 < values.size(); i += step)
                part.vertices.push_back({values[i], values[i + 1], values[i + 2]});
        }
        const int base = bases.value(source), count = int(part.vertices.size()) - base;
        int paint = -1;
        if (const auto color = colladaColor(doc, materials.value(group->attribute("material")))) {
            paint = int(part.paints.size());
            part.paints.push_back(*color);
        }
        const auto face = [&](int a, int b, int c) {
            if (std::min({a, b, c}) >= 0 && std::max({a, b, c}) < count)
                part.triangles.push_back({base + a, base + b, base + c, paint});
        };
        std::vector<int> sides;
        for (const double v : numbers(group->child(QLatin1String("vcount"))))
            sides.push_back(int(std::clamp(v, 0.0, 1.0e6)));
        for (const auto &list : group->children) {
            if (list->name != QLatin1String("p"))
                continue;
            const std::vector<double> raw = numbers(list.get());
            std::vector<int> index;
            for (size_t i = size_t(offset); i < raw.size(); i += size_t(stride))
                index.push_back(raw[i] >= 0 && raw[i] < 2.0e9 ? int(raw[i]) : -1);
            const size_t n = index.size();
            const auto fan = [&](size_t from, size_t corners) {
                for (size_t i = 1; i + 1 < corners && from + i + 1 < n; ++i)
                    face(index[from], index[from + i], index[from + i + 1]);
            };
            if (kind == QLatin1String("triangles")) {
                for (size_t i = 0; i + 2 < n; i += 3)
                    face(index[i], index[i + 1], index[i + 2]);
            } else if (lists) {
                size_t at = 0;
                for (const int corners : sides) {
                    fan(at, size_t(corners));
                    at += size_t(corners);
                }
            } else if (kind == QLatin1String("tristrips")) {
                for (size_t i = 0; i + 2 < n; ++i)
                    face(index[i], index[i + 1], index[i + 2]);
            } else {
                fan(0, n); // one polygon, or one fan, per <p>
            }
        }
    }
    return part;
}

l3d::Mat4 colladaTransform(const Xml &node)
{
    l3d::Mat4 m;
    for (const auto &step : node.children) {
        if (step->name == QLatin1String("matrix")) {
            const std::vector<double> v = numbers(step.get());
            if (v.size() < 16)
                continue;
            l3d::Mat4 own;
            for (int row = 0; row < 4; ++row)
                for (int col = 0; col < 4; ++col)
                    own.at(col, row) = v[size_t(row * 4 + col)]; // written by rows
            m = m * own;
        } else if (step->name == QLatin1String("translate")) {
            const std::vector<double> v = numbers(step.get());
            if (v.size() >= 3)
                m = m * l3d::translation(v[0], v[1], v[2]);
        } else if (step->name == QLatin1String("scale")) {
            const std::vector<double> v = numbers(step.get());
            if (v.size() >= 3)
                m = m * l3d::scaling(v[0], v[1], v[2]);
        } else if (step->name == QLatin1String("rotate")) {
            const std::vector<double> v = numbers(step.get());
            if (v.size() < 4 || l3d::length({v[0], v[1], v[2]}) < 1e-9)
                continue;
            const l3d::Vec3 axis = l3d::normalized({v[0], v[1], v[2]});
            const double half = v[3] * l3d::kDeg / 2, s = std::sin(half);
            m = m * quaternion(axis.x * s, axis.y * s, axis.z * s, std::cos(half));
        }
    }
    return m;
}

} // namespace

std::optional<Mesh> parseDae(const QByteArray &data)
{
    const auto doc = readCollada(data);
    if (!doc)
        return std::nullopt;
    Mesh m;
    m.color = modelGrey();
    const std::function<void(const Xml &, const l3d::Mat4 &, int)> visit = [&](const Xml &node, const l3d::Mat4 &above, int depth) {
        if (depth > kMaxNodeDepth || m.vertices.size() > kMaxModelVertices)
            return;
        const l3d::Mat4 here = node.name == QLatin1String("node") ? above * colladaTransform(node) : above;
        for (const auto &child : node.children) {
            if (child->name == QLatin1String("node")) {
                visit(*child, here, depth + 1);
            } else if (child->name == QLatin1String("instance_node")) {
                if (const Xml *other = doc->ref(child->attribute("url")))
                    visit(*other, here, depth + 1);
            } else if (child->name == QLatin1String("instance_geometry") || child->name == QLatin1String("instance_controller")) {
                const Xml *geometry = doc->ref(child->attribute("url"));
                if (geometry && geometry->name == QLatin1String("controller")) { // a skinned mesh, in its rest pose
                    const Xml *skin = geometry->child(QLatin1String("skin"));
                    geometry = skin ? doc->ref(skin->attribute("source")) : nullptr;
                }
                QHash<QString, const Xml *> materials;
                if (const Xml *bound = child->path({"bind_material", "technique_common"}))
                    for (const auto &use : bound->children)
                        if (use->name == QLatin1String("instance_material"))
                            materials.insert(use->attribute("symbol"), doc->ref(use->attribute("target")));
                append(m, colladaGeometry(*doc, geometry, materials), here);
            }
        }
    };
    const Xml *instance = doc->root->path({"scene", "instance_visual_scene"});
    const Xml *scene = instance ? doc->ref(instance->attribute("url")) : nullptr;
    if (!scene)
        scene = doc->root->path({"library_visual_scenes", "visual_scene"});
    if (scene) {
        visit(*scene, {}, 0);
    } else if (const Xml *library = doc->root->child(QLatin1String("library_geometries"))) {
        for (const auto &geometry : library->children)
            append(m, colladaGeometry(*doc, geometry.get(), {}), {});
    }
    // The file says which way is up; Y_UP when it does not.
    const Xml *up = doc->root->path({"asset", "up_axis"});
    const QString axis = up ? up->text.trimmed() : QString();
    for (l3d::Vec3 &v : m.vertices) {
        if (axis == QLatin1String("Z_UP"))
            v = {v.x, v.z, -v.y};
        else if (axis == QLatin1String("X_UP"))
            v = {-v.y, v.x, v.z};
    }
    return finishYUp(std::move(m));
}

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
    if (ext == QLatin1String("dae"))
        return parseDae(data);
    if (ext == QLatin1String("usdz") || ext == QLatin1String("usdc")) {
        auto mesh = usd::parse(data);
        if (mesh)
            normalizeMesh(*mesh);
        return mesh;
    }
    return std::nullopt;
}

void rasterize(QImage &layer, const Mesh &mesh, const l3d::Mat4 &world, const l3d::Camera &camera,
               const std::vector<l3d::Light> &lights, const l3d::Material &material, double ambientOcclusion,
               const std::vector<shadow3d::Map> *shadows, int self)
{
    const int w = layer.width(), h = layer.height();
    if (w <= 0 || h <= 0 || mesh.triangles.empty() || layer.format() != QImage::Format_ARGB32_Premultiplied)
        return;
    const double lens = (h / 2.0) / std::tan(camera.fovY * 0.5 * l3d::kDeg);
    struct Point {
        l3d::Vec3 p; // world
        double depth = 0, x = 0, y = 0;
    };
    const auto place = [&](Point &q) {
        const l3d::Vec3 d = q.p - camera.position;
        q.x = w / 2.0 + lens * l3d::dot(d, camera.right) / q.depth;
        q.y = h / 2.0 + lens * l3d::dot(d, camera.down) / q.depth;
    };
    constexpr double kNear = 1.0;
    std::vector<Point> screen(mesh.vertices.size());
    for (size_t i = 0; i < mesh.vertices.size(); ++i) {
        screen[i].p = l3d::point(world, mesh.vertices[i]);
        screen[i].depth = l3d::depthOf(camera, screen[i].p);
        if (screen[i].depth >= kNear)
            place(screen[i]);
    }
    const auto byte = [](double v) { return int(std::clamp(v, 0.0, 1.0) * 255 + 0.5); };
    std::vector<float> zbuf(size_t(w) * size_t(h), std::numeric_limits<float>::infinity());
    for (const Mesh::Tri &t : mesh.triangles) {
        const Point corners[3] = {screen[size_t(t.a)], screen[size_t(t.b)], screen[size_t(t.c)]};
        l3d::Clipped<Point> poly;
        if (corners[0].depth >= kNear && corners[1].depth >= kNear && corners[2].depth >= kNear) {
            poly.v = {corners[0], corners[1], corners[2]};
            poly.count = 3;
        } else {
            poly = l3d::clipNear<Point>(
                corners, [](const Point &q) { return q.depth - kNear; },
                [&](const Point &a, const Point &b, double k) {
                    Point q;
                    q.p = a.p + (b.p - a.p) * k;
                    q.depth = kNear;
                    place(q);
                    return q;
                });
            if (poly.count < 3)
                continue;
        }
        // Flat shading of the face, both sides lit: the normal turned toward the camera.
        const l3d::Vec3 p0 = corners[0].p, p1 = corners[1].p, p2 = corners[2].p;
        l3d::Vec3 n = l3d::normalized(l3d::cross(p1 - p0, p2 - p0));
        const l3d::Vec3 centre = (p0 + p1 + p2) * (1.0 / 3);
        if (l3d::dot(n, camera.position - centre) < 0)
            n = n * -1.0;
        const shadow3d::Lit lit = shadow3d::shade(lights, shadows, n, centre, camera.position, material);
        const QColor paint = t.paint >= 0 && size_t(t.paint) < mesh.paints.size() ? mesh.paints[size_t(t.paint)] : mesh.color;
        const double baseR = paint.redF(), baseG = paint.greenF(), baseB = paint.blueF();
        const auto coloured = [&](const l3d::Shading &s) {
            return qRgba(byte(baseR * s.dr + s.sr), byte(baseG * s.dg + s.sg), byte(baseB * s.db + s.sb), 255);
        };
        const QRgb flat = coloured(lit.base);
        for (int k = 1; k + 1 < poly.count; ++k) {
            const Point &a = poly.v[0], &b = poly.v[size_t(k)], &c = poly.v[size_t(k + 1)];
            const double area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y);
            if (std::abs(area) < 1e-9)
                continue;
            // Clamped before they become integers: a face cut at the near plane reaches very far.
            const auto column = [w](double v) { return int(std::clamp(v, 0.0, double(w - 1))); };
            const auto row = [h](double v) { return int(std::clamp(v, 0.0, double(h - 1))); };
            const int minX = column(std::floor(std::min({a.x, b.x, c.x}))), maxX = column(std::ceil(std::max({a.x, b.x, c.x})));
            const int minY = row(std::floor(std::min({a.y, b.y, c.y}))), maxY = row(std::ceil(std::max({a.y, b.y, c.y})));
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
                    const double k0 = w0 / a.depth, k1 = w1 / b.depth, k2 = w2 / c.depth;
                    const double invZ = k0 + k1 + k2;
                    if (invZ <= 0)
                        continue;
                    const float depth = float(1.0 / invZ);
                    if (depth >= zrow[x])
                        continue;
                    zrow[x] = depth;
                    line[x] = lit.parts.empty()
                        ? flat
                        : coloured(lit.at((a.p * k0 + b.p * k1 + c.p * k2) * (1.0 / invZ), n, self, true));
                }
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
