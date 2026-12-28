#pragma once

// CPU renderer for the .moga3d 3D primitives (Mac Model3DRenderer.primitiveNode): a .moga3d file is
// {"shape": "sphere", "color": "E94B3C"} — a unit solid. The mesh is generated here and rasterized
// with a z-buffer through the scene camera and lights, in canvas pixels. Real model files (.obj,
// .glb, .usdz) are not parsed yet.

#include "layer3d.h"
#include "shadow3d.h"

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
        int paint = -1; // its colour in `paints`; -1 is the mesh's own
    };
    std::vector<Tri> triangles;
    std::vector<QColor> paints; // a model file's materials
    QColor color = QColor(0xCC, 0xCC, 0xCC);
};

// A .moga3d file: shape one of cube, sphere, cylinder, cone, torus, capsule, pyramid. nullopt when
// the file is not a .moga3d primitive. The mesh is normalised: centred on the origin, longest side
// 2.0 (Mac Model3DRenderer.normalize) — the compositor draws a model unit at a quarter of the frame.
std::optional<Mesh> parse(const QByteArray &json);

// Model files for the 3D layers (Mac loads .moga3d, .glb/.gltf with its GLBLoader and .obj/.stl
// with ModelIO): here .moga3d, .obj, .stl (binary or ASCII), .glb and .gltf (buffers as data: URIs
// or .bin files next to it — `baseDir` is the model's folder), and .dae (COLLADA) and .usdz (media/usd). glTF takes the first
// primitive of each mesh, like the Mac; both follow the scene's node transforms and keep one colour per
// material, without textures. Y-up model files become the port's Y-down world (y and z flipped).
// Every model is centred and scaled so its longest side is 2.0.
std::optional<Mesh> parseModel(const QByteArray &data, const QString &extension, const QString &baseDir = {});
std::optional<Mesh> parseObj(const QByteArray &data);
std::optional<Mesh> parseStl(const QByteArray &data);
std::optional<Mesh> parseGlb(const QByteArray &data);
std::optional<Mesh> parseGltf(const QByteArray &data, const QString &baseDir = {});
std::optional<Mesh> parseDae(const QByteArray &data);

// Draws the solid into `layer` (premultiplied ARGB32, canvas size): `world` takes the unit solid to
// world pixels (uniform scale included), seen through `camera`, lit by `lights` with the layer's
// material options (two-sided flat shading; without lights, or with `material.acceptsLights` off,
// the flat colour). Every pixel keeps the nearest surface (z-buffer); what crosses the camera's plane is
// cut there. `shadows` are the maps of the scene's shadow-casting lights and `self` this solid's caster.
void rasterize(QImage &layer, const Mesh &mesh, const l3d::Mat4 &world, const l3d::Camera &camera,
               const std::vector<l3d::Light> &lights, const l3d::Material &material = l3d::Material{},
               double ambientOcclusion = 0.0, // camera.ambientOcclusion: creases darken (screen-space, cheap)
               const std::vector<shadow3d::Map> *shadows = nullptr, int self = -1);

// Closed boundary loops of the opaque part of a picture (alpha >= 128), in the picture's own pixels
// (y down): clockwise around the filled part, counter-clockwise around its holes, with the straight
// runs compressed (a point only where the boundary turns). `maxSide` caps the resolution it is traced
// at. For the 3D extrusion of image layers (Mac Silhouette.swift, without Vision).
std::vector<std::vector<QPointF>> outline(const QImage &image, int maxSide = 320);

} // namespace moga::primitives
