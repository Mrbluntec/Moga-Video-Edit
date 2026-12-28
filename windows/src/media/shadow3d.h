#pragma once

// Shadows of the 3D scene (Mac Model3DRenderer: SceneKit shadow maps). A spot or directional light with
// castsShadows sees the casters from its own place: the nearest surface along each of its rays is kept, and
// whatever lies behind it loses `darkness` of that light. Point and ambient lights cast none, like the Mac.

#include "layer3d.h"

#include <QImage>

#include <optional>
#include <vector>

namespace moga::shadow3d {

// A solid or a flat layer that blocks light, in world pixels. `coverage` cuts the triangles by the
// picture's alpha (u, v are fractions of it); a null image means they are opaque.
struct Caster {
    struct Vertex {
        l3d::Vec3 p;
        double u = 0, v = 0;
    };
    int id = 0;
    double strength = 1; // the layer's opacity
    QImage coverage;
    std::vector<Vertex> triangles; // three per triangle
};

class Map {
public:
    // What `light` sees of the casters; empty when it casts nothing.
    static std::optional<Map> build(const l3d::Light &light, const std::vector<Caster> &casters, int size = 1024);

    const QString &lightId() const { return m_light; }
    // How much of this light the point loses, 0...1 (the light's darkness included). `self` is the caster
    // the point belongs to; a flat layer cannot shade itself (`ownShadow` off), a solid can.
    double loss(l3d::Vec3 p, l3d::Vec3 normal, int self, bool ownShadow) const;

private:
    struct Texel {
        float depth;
        float strength = 0;
        int owner = -1;
    };
    bool project(l3d::Vec3 p, double &x, double &y, double &z) const;
    void fill(const Caster &caster, const Caster::Vertex &a, const Caster::Vertex &b, const Caster::Vertex &c);

    QString m_light;
    double m_darkness = 0;
    bool m_parallel = false;
    l3d::Vec3 m_position, m_right, m_down, m_forward;
    double m_u0 = 0, m_v0 = 0, m_su = 1, m_sv = 1; // light plane -> texels
    int m_size = 0;
    std::vector<Texel> m_texels;
};

// The shading of one face or flat layer with the part each shadow-casting light brings, so that a
// pixel in shadow only subtracts: colour = base - sum(loss * part).
struct Lit {
    struct Part {
        const Map *map;
        l3d::Shading light;
    };
    l3d::Shading base;
    std::vector<Part> parts;

    l3d::Shading at(l3d::Vec3 p, l3d::Vec3 normal, int self, bool ownShadow) const;
};
Lit shade(const std::vector<l3d::Light> &lights, const std::vector<Map> *maps, l3d::Vec3 normal, l3d::Vec3 p,
          l3d::Vec3 eye, const l3d::Material &material);

} // namespace moga::shadow3d
