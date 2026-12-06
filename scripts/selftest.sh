#!/bin/bash
# El arnés de la app: compila con MOGA_FULL_SELFTEST y pasa las comprobaciones del motor,
# del modelo y de la interfaz.
#
#   ./scripts/selftest.sh [carpeta-de-medios] [carpeta-de-salida]
#
# El SelfTest son 65 pruebas en 65 funciones (el type-checker de Swift no puede con el cuerpo
# entero en una sola: medido, 15 GB de memoria y el compilador muerto con "unable to open
# dependencies file"). Por eso la app normal no lo compila: va detrás de MOGA_FULL_SELFTEST.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# El build del arnés va fuera del repo (y no en /tmp, que esta máquina limpia):
BUILD="${SELFTEST_BUILD:-$(dirname "$ROOT")/.build-selftest}"
MEDIA="${1:-$ROOT/build/selftest-media}"
OUT="${2:-$ROOT/build/selftest-out}"
APP="$BUILD/Build/Products/Debug/Moga Video Edit.app"
BIN="$APP/Contents/MacOS/MogaVideoEdit"

mkdir -p "$MEDIA" "$OUT"
# El arnés necesita su material. Si no está, se hace de mentira: con un tono en vez de voz, las
# pruebas de aislamiento de voz y de idioma fallan (no es un fallo del motor, es el material).
if ! ls "$MEDIA"/*.mp4 >/dev/null 2>&1; then
  echo "▸ haciendo material de prueba en $MEDIA"
  for n in a_clip c_clip e_clip air freeze; do
    ffmpeg -y -v error -f lavfi -i "testsrc2=s=640x360:d=5:r=30" -f lavfi -i "sine=frequency=300:duration=5" \
      -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$MEDIA/$n.mp4" 2>/dev/null
  done
  ffmpeg -y -v error -f lavfi -i "testsrc2=s=640x360:d=3:r=30" -f lavfi -i "sine=frequency=300:duration=3" \
    -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$MEDIA/d_clip.mp4" 2>/dev/null
  ffmpeg -y -v error -f lavfi -i "testsrc2=s=640x360:d=3:r=30" -c:v libx264 -pix_fmt yuv420p "$MEDIA/clip.mov" 2>/dev/null
  for w in b_tone ducked crossfade edit enhance_off enhance_on f_speech g_speech_long; do
    ffmpeg -y -v error -f lavfi -i "sine=frequency=440:duration=3" "$MEDIA/$w.wav" 2>/dev/null
  done
fi

echo "▸ compilando el arnés (tarda: el SelfTest es enorme)…"
cd "$ROOT"
xcodebuild -project MogaVideoEdit.xcodeproj -scheme MogaVideoEdit -configuration Debug \
  -derivedDataPath "$BUILD" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG MOGA_FULL_SELFTEST" \
  OTHER_SWIFT_FLAGS="\$(inherited) -Xfrontend -solver-expression-time-threshold=600000" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="-" \
  build > "$BUILD.log" 2>&1 || { tail -25 "$BUILD.log"; exit 1; }

echo "▸ pasando las comprobaciones"
"$BIN" --selftest "$MEDIA" "$OUT" | tee "$OUT/selftest.log"
grep -q "SELFTEST OK" "$OUT/selftest.log"
