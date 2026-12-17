#pragma once

// CPU renderer for the .moga3d 3D primitives (Mac Model3DRenderer.primitiveNode): a .moga3d file is
// {"shape": "sphere", "color": "E94B3C"} — a unit solid. The mesh is generated here and rasterized
// with a z-buffer through the scene camera and lights, in canvas pixels. Real model files (.obj,
// .glb, .usdz) are not parsed yet.

#include "layer3d.h"

#include <QByteArray>
#include <QColor>
#include <QImage>
#include <QPointF>

#include <optional>
#include <vector>

namespace moga::primitives {

struct Mesh {
    std::vector<l3d::Vec3> vertices; // unit solid, centred on the origin
    struct Tri {
        int a = 0, b = 0, c = 0;
    };
    std::vector<Tri> triangles;
    QColor color = QColor(0xCC, 0xCC, 0xCC);
};

// A .moga3d file: shape one of cube, sphere, cylinder, cone, torus, capsule, pyramid. nullopt when
// the file is not a .moga3d primitive.
std::optional<Mesh> parse(const QByteArray &json);

// Draws the solid into `layer` (premultiplied ARGB32, canvas size): `world` takes the unit solid to
// world pixels (uniform scale included), seen through `camera`, lit by `lights` (two-sided flat
// shading; without lights, the flat colour). Every pixel keeps the nearest surface (z-buffer).
void rasterize(QImage &layer, const Mesh &mesh, const l3d::Mat4 &world, const l3d::Camera &camera,
               const std::vector<l3d::Light> &lights);

// Closed boundary loops of the opaque part of a picture (alpha >= 128), in the picture's own pixels
// (y down): clockwise around the filled part, counter-clockwise around its holes, with the straight
// runs compressed (a point only where the boundary turns). `maxSide` caps the resolution it is traced
// at. For the 3D extrusion of image layers (Mac Silhouette.swift, without Vision).
std::vector<std::vector<QPointF>> outline(const QImage &image, int maxSide = 320);

} // namespace moga::primitives
