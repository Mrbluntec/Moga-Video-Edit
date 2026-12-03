#!/bin/zsh
# Rebuilds the app icon set from one square image (PNG, JPEG or WebP).
#   scripts/make-icon.sh path/to/artwork.png [scale] [tile]
# Without "tile", the artwork is placed on the standard macOS rounded-square tile (824pt inside a 1024pt
# canvas, transparent corners, soft shadow) and written out at every size the asset catalog needs.
# With "tile", the artwork is ALREADY a macOS tile (rounded square, its own rim and shadow): it is only
# fitted into that same grid, keeping its transparency, so it does not end up as a tile inside a tile.
set -e
[[ -f "$1" ]] || { echo "usage: scripts/make-icon.sh <square image> [scale] [tile]"; exit 1 }
root="${0:A:h:h}"
set_dir="$root/MogaVideoEdit/Assets.xcassets/AppIcon.appiconset"
master="$(mktemp -d)/icon_1024.png"
swift "$root/scripts/make-icon.swift" "$1" "$master" "${2:-1}" "${3:-}"
for n in 16 32 128 256 512; do
  for s in 1 2; do
    sips -z $((n * s)) $((n * s)) "$master" --out "$set_dir/icon_${n}x${n}@${s}x.png" >/dev/null
  done
done
echo "Icon set updated. Rebuild the app to pick it up."
