#include "shadow3d.h"

#include <limits>

namespace moga::shadow3d {

using l3d::Vec3;

namespace {

constexpr double kNear = 1.0; // world pixels in front of a spot light

Caster::Vertex between(const Caster::Vertex &a, const Caster::Vertex &b, double t)
{
    return {a.p + (b.p - a.p) * t, a.u + (b.u - a.u) * t, a.v + (b.v - a.v) * t};
}

} // namespace

bool Map::project(Vec3 p, double &x, double &y, double &z) const
{
    const Vec3 d = p - m_position;
    z = l3d::dot(d, m_forward);
    double u = l3d::dot(d, m_right), v = l3d::dot(d, m_down);
    if (!m_parallel) {
        if (z < kNear * 0.999)
            return false;
        u /= z;
        v /= z;
    }
    x = (u - m_u0) * m_su;
    y = (v - m_v0) * m_sv;
    return true;
}

void Map::fill(const Caster &caster, const Caster::Vertex &a, const Caster::Vertex &b, const Caster::Vertex &c)
{
    double ax, ay, az, bx, by, bz, cx, cy, cz;
    if (!project(a.p, ax, ay, az) || !project(b.p, bx, by, bz) || !project(c.p, cx, cy, cz))
        return;
    const double area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay);
    if (std::abs(area) < 1e-9)
        return;
    const auto texel = [this](double value) { return int(std::clamp(value, 0.0, double(m_size - 1))); };
    if (std::max({ax, bx, cx}) < 0 || std::max({ay, by, cy}) < 0 || std::min({ax, bx, cx}) > m_size
        || std::min({ay, by, cy}) > m_size)
        return;
    const int minX = texel(std::floor(std::min({ax, bx, cx}))), maxX = texel(std::ceil(std::max({ax, bx, cx})));
    const int minY = texel(std::floor(std::min({ay, by, cy}))), maxY = texel(std::ceil(std::max({ay, by, cy})));
    // Perspective interpolates 1/z; the parallel rays of a directional light interpolate straight.
    const double ka = m_parallel ? 1 : 1 / az, kb = m_parallel ? 1 : 1 / bz, kc = m_parallel ? 1 : 1 / cz;
    const bool cut = !caster.coverage.isNull();
    for (int y = minY; y <= maxY; ++y)
        for (int x = minX; x <= maxX; ++x) {
            const double px = x + 0.5, py = y + 0.5;
            double w0 = ((bx - px) * (cy - py) - (cx - px) * (by - py)) / area;
            double w1 = ((cx - px) * (ay - py) - (ax - px) * (cy - py)) / area;
            double w2 = 1 - w0 - w1;
            if (w0 < -1e-9 || w1 < -1e-9 || w2 < -1e-9)
                continue;
            w0 *= ka;
            w1 *= kb;
            w2 *= kc;
            const double sum = w0 + w1 + w2;
            const float depth = float((w0 * az + w1 * bz + w2 * cz) / sum);
            Texel &t = m_texels[size_t(y) * size_t(m_size) + size_t(x)];
            if (depth >= t.depth)
                continue;
            if (cut) {
                const double u = (w0 * a.u + w1 * b.u + w2 * c.u) / sum, v = (w0 * a.v + w1 * b.v + w2 * c.v) / sum;
                const int ix = std::clamp(int(u * caster.coverage.width()), 0, caster.coverage.width() - 1);
                const int iy = std::clamp(int(v * caster.coverage.height()), 0, caster.coverage.height() - 1);
                if (qAlpha(reinterpret_cast<const QRgb *>(caster.coverage.constScanLine(iy))[ix]) < 128)
                    continue;
            }
            t = {depth, float(caster.strength), caster.id};
        }
}

std::optional<Map> Map::build(const l3d::Light &light, const std::vector<Caster> &casters, int size)
{
    const bool spot = light.kind == QLatin1String("spot"), parallel = light.kind == QLatin1String("directional");
    if (!light.castsShadows || (!spot && !parallel) || light.intensity <= 0 || light.darkness <= 0 || size < 8)
        return std::nullopt;
    const Vec3 to = light.target - light.position;
    if (l3d::length(to) < 1e-6)
        return std::nullopt;
    Map m;
    m.m_light = light.id;
    m.m_darkness = std::clamp(light.darkness, 0.0, 1.0);
    m.m_parallel = parallel;
    m.m_position = light.position;
    m.m_forward = l3d::normalized(to);
    Vec3 right = l3d::cross(Vec3{0, 1, 0}, m.m_forward);
    if (l3d::length(right) < 1e-6)
        right = Vec3{1, 0, 0}; // straight along Y
    m.m_right = l3d::normalized(right);
    m.m_down = l3d::cross(m.m_forward, m.m_right);
    m.m_size = size;

    // The casters in front of a spot light, cut at its near plane.
    std::vector<std::pair<const Caster *, std::array<Caster::Vertex, 3>>> faces;
    for (const Caster &c : casters)
        for (size_t i = 0; i + 2 < c.triangles.size(); i += 3) {
            const Caster::Vertex tri[3] = {c.triangles[i], c.triangles[i + 1], c.triangles[i + 2]};
            if (parallel) {
                faces.push_back({&c, {tri[0], tri[1], tri[2]}});
                continue;
            }
            const auto poly = l3d::clipNear<Caster::Vertex>(
                tri, [&m](const Caster::Vertex &v) { return l3d::dot(v.p - m.m_position, m.m_forward) - kNear; }, between);
            for (int k = 1; k + 1 < poly.count; ++k)
                faces.push_back({&c, {poly.v[0], poly.v[size_t(k)], poly.v[size_t(k + 1)]}});
        }
    if (faces.empty())
        return std::nullopt;

    // The map covers just what the casters take of the light's view (inside the cone of a spot).
    double u0 = 1e300, v0 = 1e300, u1 = -1e300, v1 = -1e300;
    for (const auto &[caster, tri] : faces)
        for (const Caster::Vertex &v : tri) {
            double x, y, z;
            if (!m.project(v.p, x, y, z)) // still the identity: x, y are light plane units
                continue;
            u0 = std::min(u0, x);
            u1 = std::max(u1, x);
            v0 = std::min(v0, y);
            v1 = std::max(v1, y);
        }
    if (spot) {
        const double reach = std::tan(std::clamp(light.cone, 5.0, 175.0) * 0.5 * l3d::kDeg);
        u0 = std::max(u0, -reach);
        v0 = std::max(v0, -reach);
        u1 = std::min(u1, reach);
        v1 = std::min(v1, reach);
    }
    if (u1 <= u0 || v1 <= v0)
        return std::nullopt;
    const double border = 3.0; // free texels around, so the soft edge never reads outside
    m.m_su = (size - 2 * border) / (u1 - u0);
    m.m_sv = (size - 2 * border) / (v1 - v0);
    m.m_u0 = u0 - border / m.m_su;
    m.m_v0 = v0 - border / m.m_sv;
    m.m_texels.assign(size_t(size) * size_t(size), Texel{std::numeric_limits<float>::infinity()});
    for (const auto &[caster, tri] : faces)
        m.fill(*caster, tri[0], tri[1], tri[2]);
    return m;
}

double Map::loss(Vec3 p, Vec3 normal, int self, bool ownShadow) const
{
    double x, y, z;
    if (!project(p, x, y, z) || x < 0 || y < 0 || x >= m_size || y >= m_size)
        return 0;
    // One texel of the map at this distance, in world pixels: what the depth can be off by, and more on a
    // face that the light grazes.
    const double texel = (m_parallel ? 1.0 : z) / std::min(m_su, m_sv);
    const Vec3 ray = m_parallel ? m_forward : l3d::normalized(p - m_position);
    const double facing = std::abs(l3d::dot(l3d::normalized(normal), ray));
    const double slope = std::min(10.0, std::sqrt(std::max(0.0, 1 - facing * facing)) / std::max(0.05, facing));
    const double other = 0.5 + texel * (0.5 + 2 * slope), own = 1.0 + texel * (1 + 3 * slope);
    double sum = 0;
    for (int dy = -1; dy <= 1; ++dy)
        for (int dx = -1; dx <= 1; ++dx) {
            const int tx = std::clamp(int(x + dx * 1.3), 0, m_size - 1), ty = std::clamp(int(y + dy * 1.3), 0, m_size - 1);
            const Texel &t = m_texels[size_t(ty) * size_t(m_size) + size_t(tx)];
            if (t.owner < 0 || (t.owner == self && !ownShadow))
                continue;
            if (double(t.depth) < z - (t.owner == self ? own : other))
                sum += t.strength;
        }
    return m_darkness * sum / 9;
}

l3d::Shading Lit::at(Vec3 p, Vec3 normal, int self, bool ownShadow) const
{
    l3d::Shading s = base;
    for (const Part &part : parts) {
        const double k = part.map->loss(p, normal, self, ownShadow);
        if (k <= 0)
            continue;
        s.dr -= part.light.dr * k;
        s.dg -= part.light.dg * k;
        s.db -= part.light.db * k;
        s.sr -= part.light.sr * k;
        s.sg -= part.light.sg * k;
        s.sb -= part.light.sb * k;
    }
    return s;
}

Lit shade(const std::vector<l3d::Light> &lights, const std::vector<Map> *maps, Vec3 normal, Vec3 p, Vec3 eye,
          const l3d::Material &material)
{
    Lit out;
    out.base = l3d::shadeAt(lights, normal, p, eye, material);
    if (!maps || !material.acceptsLights)
        return out;
    for (const Map &map : *maps)
        for (size_t i = 0; i < lights.size(); ++i) {
            if (lights[i].id != map.lightId())
                continue;
            const l3d::Shading without = l3d::shadeAt(lights, normal, p, eye, material, int(i));
            const l3d::Shading part{out.base.dr - without.dr, out.base.dg - without.dg, out.base.db - without.db,
                                    out.base.sr - without.sr, out.base.sg - without.sg, out.base.sb - without.sb};
            if (part.dr > 0 || part.dg > 0 || part.db > 0 || part.sr > 0 || part.sg > 0 || part.sb > 0)
                out.parts.push_back({&map, part});
        }
    return out;
}

} // namespace moga::shadow3d
