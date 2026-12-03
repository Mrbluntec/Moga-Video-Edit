#!/bin/bash
# El banco de los efectos: compila el catálogo real del editor (los mismos ficheros) y pasa las
# comprobaciones contra el shader de Deathcore. Sale con 1 si algo falla.
#
#   ./scripts/effects-bank.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cp "$ROOT/MogaVideoEdit/Model/FX.swift" \
   "$ROOT/MogaVideoEdit/Model/Stylize.swift" \
   "$ROOT/MogaVideoEdit/Engine/StylizeEffects.swift" \
   "$ROOT/MogaVideoEdit/Engine/FXLibrary.swift" \
   "$ROOT/MogaVideoEdit/Engine/FXLibraryDeathcore.swift" "$WORK/"
cp "$ROOT/scripts/effects-bank/main.swift" "$WORK/main.swift"

swiftc -O -o "$WORK/banco" "$WORK"/*.swift \
  -framework CoreImage -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers
"$WORK/banco"
