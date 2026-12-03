#!/bin/bash
# El banco de píxeles del motor de transiciones: compila el motor tal cual está en la app
# (los mismos ficheros de Editroom/) y pasa las comprobaciones. Sale con 1 si algo falla.
#
#   ./scripts/transitions-bank.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cp "$ROOT/Editroom/Engine/Transitions.swift" \
   "$ROOT/Editroom/Engine/TransitionMasks.swift" \
   "$ROOT/Editroom/Model/TransitionKind.swift" "$WORK/"
cp "$ROOT/scripts/transitions-bank/main.swift" "$WORK/main.swift"

swiftc -O -o "$WORK/banco" "$WORK"/*.swift
"$WORK/banco"
