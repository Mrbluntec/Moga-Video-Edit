#pragma once

// Reads the meshes of a .usdz (or a bare .usdc): the zip's first layer, in USD's binary "crate" format
// 0.4 or later. Points, faces, node transforms, material colours (UsdPreviewSurface diffuseColor or the
// mesh's displayColor) and the up axis; the first time sample of what is animated. No textures, skinning,
// references to other files or text (.usda) layers: a file made only of those gives nothing.

#include "primitives.h"

namespace moga::usd {

// The scene in the port's world (Y down), not normalised. nullopt when nothing can be drawn.
std::optional<primitives::Mesh> parse(const QByteArray &data);

} // namespace moga::usd
