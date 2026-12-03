#!/bin/bash
# Compila Moga Video Edit y deja la app instalada en /Applications, firmada y verificada.
#
# Por qué el script y no los comandos sueltos: en un volumen externo (exFAT, APFS con
# sincronización) macOS escribe un fichero `._` (AppleDouble) junto a cada fichero que
# escribe. Dentro del bundle esos stubs rompen la firma ("Operation not permitted" al
# firmar, "unsealed contents" al verificar) y la app no arranca. Aquí se limpia el
# bundle ANTES de firmar y, además, se firma en un directorio del disco interno, donde
# no se crean.
#
#   ./scripts/install-app.sh              # compila, instala y abre
#   ./scripts/install-app.sh --no-open    # sin abrirla
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
APP_NAME="Moga Video Edit"
INSTALLED="/Applications/$APP_NAME.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

OPEN=1
[ "${1:-}" = "--no-open" ] && OPEN=0

echo "▸ compilando (Debug)…"
cd "$ROOT"
xcodebuild -project MogaVideoEdit.xcodeproj -scheme MogaVideoEdit -configuration Debug \
           -derivedDataPath "$BUILD" \
           CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="-" \
           build > "$WORK/build.log" 2>&1 || { tail -30 "$WORK/build.log"; exit 1; }

BUILT="$BUILD/Build/Products/Debug/$APP_NAME.app"
[ -d "$BUILT" ] || { echo "no está la app en $BUILT"; exit 1; }

echo "▸ limpiando los stubs AppleDouble del bundle…"
dot_clean -m "$BUILT" >/dev/null 2>&1 || true
find "$BUILT" -name '._*' -delete 2>/dev/null || true

echo "▸ firmando (ad-hoc) en el disco interno…"
cp -R "$BUILT" "$WORK/$APP_NAME.app"
codesign --force --deep -s - "$WORK/$APP_NAME.app"
codesign --verify --deep --strict "$WORK/$APP_NAME.app"

echo "▸ instalando en /Applications…"
if pgrep -f "$APP_NAME.app/Contents/MacOS" >/dev/null 2>&1; then
  # La app está abierta: se cierra, o seguiría corriendo la versión anterior.
  # La app guarda una copia de recuperación de lo que está sin guardar.
  echo "  (cerrando la app que está abierta)"
  osascript -e "tell application id \"com.moga.VideoEdit\" to quit" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -f "$APP_NAME.app/Contents/MacOS" >/dev/null 2>&1 || break
    sleep 1
  done
fi
rm -rf "$INSTALLED"
cp -R "$WORK/$APP_NAME.app" "$INSTALLED"
codesign --force --deep -s - "$INSTALLED"
codesign --verify --deep --strict "$INSTALLED"

echo "▸ listo: $INSTALLED"
codesign -dv "$INSTALLED" 2>&1 | grep -E 'Identifier|flags' || true

if [ "$OPEN" = "1" ]; then
  echo "▸ abriendo"
  open -a "$INSTALLED"
fi
