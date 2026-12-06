#!/bin/bash
# El arnés de la app: compila con MOGA_FULL_SELFTEST y pasa las comprobaciones del motor,
# del modelo y de la interfaz.
#
#   ./scripts/selftest.sh [carpeta-de-medios] [carpeta-de-salida]
#
# Por qué el compilador necesita un margen: el SelfTest es un cuerpo de ~3.000 líneas en una
# sola función (por eso la app normal no lo compila: va detrás de MOGA_FULL_SELFTEST). Con el
# margen por defecto, el solver de Swift pasa a un camino más guloso con esas expresiones
# largas y el compilador muere con "unable to open dependencies file". Con más margen usa el
# camino barato: tarda más, pero compila y da el mismo resultado.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="${SELFTEST_BUILD:-$ROOT/build-selftest}"
MEDIA="${1:-$ROOT/build/selftest-media}"
OUT="${2:-$ROOT/build/selftest-out}"
APP="$BUILD/Build/Products/Debug/Moga Video Edit.app"
BIN="$APP/Contents/MacOS/MogaVideoEdit"

mkdir -p "$MEDIA" "$OUT"
# El arnés necesita un fichero de video con sonido: si no hay ninguno, se hace uno.
if ! ls "$MEDIA"/*.mp4 "$MEDIA"/*.mov >/dev/null 2>&1; then
  echo "▸ haciendo material de prueba en $MEDIA"
  ffmpeg -y -v error -f lavfi -i "testsrc2=s=640x360:d=6:r=30" -f lavfi -i "sine=frequency=440:duration=6" \
    -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$MEDIA/clip.mp4" 2>/dev/null \
    || ffmpeg -y -v error -f lavfi -i "testsrc2=s=640x360:d=6:r=30" -pix_fmt yuv420p "$MEDIA/clip.mp4"
fi

echo "▸ compilando el arnés (tarda: el SelfTest es enorme)…"
cd "$ROOT"
xcodebuild -project MogaVideoEdit.xcodeproj -scheme MogaVideoEdit -configuration Debug \
  -derivedDataPath "$BUILD" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG MOGA_FULL_SELFTEST" \
  OTHER_SWIFT_FLAGS="$(inherited) -Xfrontend -solver-expression-time-threshold=600000" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="-" \
  build > "$BUILD.log" 2>&1 || { tail -25 "$BUILD.log"; exit 1; }

echo "▸ pasando las comprobaciones"
"$BIN" --selftest "$MEDIA" "$OUT" | tee "$OUT/selftest.log"
grep -q "SELFTEST OK" "$OUT/selftest.log"
