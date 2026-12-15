# Moga Video Edit para Windows

App nueva en C++20 y Qt 6 (Qt Quick). La referencia de formato es la app Swift de este repositorio
(`MogaVideoEdit/Model/Project.swift`); Qt se enlaza de forma
dinámica (LGPL v3).

## Compilar

Windows (Visual Studio 2022 con C++, CMake, Qt 6.8 o posterior `msvc2022_64` con el módulo Qt Multimedia,
y un build compartido LGPL de FFmpeg en `FFMPEG_ROOT`), desde esta carpeta:

```powershell
cmake -S . -B build -DCMAKE_PREFIX_PATH=C:\Qt\6.8.3\msvc2022_64 -DFFMPEG_ROOT=C:\ffmpeg
cmake --build build --config Release
$env:PATH = "C:\Qt\6.8.3\msvc2022_64\bin;C:\ffmpeg\bin;$env:PATH"
ctest --test-dir build -C Release --output-on-failure
cmake --install build --config Release --prefix dist
windeployqt --release --qmldir src\app\qml dist\moga_video_edit.exe
```

macOS (Homebrew: `cmake`, `qtbase`, `qtdeclarative`, `qtmultimedia`, `ffmpeg`). El build va fuera del repositorio:

```sh
cmake -S . -B /tmp/moga-win-build -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH=/opt/homebrew
cmake --build /tmp/moga-win-build -j8
ctest --test-dir /tmp/moga-win-build --output-on-failure
```

`-DMOGA_BUILD_APP=OFF` compila sólo las librerías y sus pruebas, sin la app.

```
moga_video_edit [proyecto.mogaproj] [--screenshot captura.png]
moga_video_edit --selftest <carpeta de salida> <carpeta de medios>   # tests/data
```

CI: `.github/workflows/windows.yml` compila, prueba y sube la carpeta portátil.

## Alcance actual

- `moga_core` (sólo Qt Core): lee y escribe `.mogaproj`, `.room` y `.cutplay` versión 1; lo que no
  modela (efectos, keyframes, subtítulos, bookmarks...) se conserva al guardar. Edición con deshacer
  (`EditSession`).
- `moga_media` (FFmpeg): importar, componer fotogramas, mezclar audio a 48 kHz y exportar MP4
  (H.264 + AAC) o MOV (ProRes).
- App: vista previa y reproducción con audio; importar; mover, recortar, dividir, borrar y duplicar en
  el timeline; títulos, sólidos, transiciones y composiciones; inspector editable; deshacer y rehacer;
  guardar, autoguardado y diálogo de exportación.

- Interfaz en inglés como la de Mac: barra de menús y atajos de Mac, barra de título, paneles redimensionables,
  visor, inspector por secciones y timeline con herramientas de selección y corte.
- Estilo de títulos (fuente, negrita, tamaño, color, contorno, sombra) y keyframes de x, y, escala,
  rotación y opacidad con curvas.

El plan y el estado de la paridad con Mac están en [`../docs/WINDOWS-PARITY.md`](../docs/WINDOWS-PARITY.md).

Límites: importar corre en el hilo de la interfaz; el autoguardado es cada 15 s y sólo lo hace la
primera instancia abierta.

Compilado y probado en Windows 11 el 2026-12-15 (MSVC 14.44, Qt 6.10.3, FFmpeg 8.1.3 LGPL, Ninja):
`ctest` 4/4. Si `FFMPEG_ROOT` cambia, reconfigurar con `cmake --fresh`: CMake conserva en caché la
ruta de cabeceras anterior.

## Interfaz de Windows · 15 de diciembre de 2026

Home abre los proyectos recientes. Window permite elegir Editing, Source & Program o Inspection.
Un clic en un medio abre Source. Cada pestaña guarda su historial, selección y cabezal en memoria.
Guarde las pestañas antes de cambiar de proyecto si necesita recuperación ante cierres inesperados.
Para ejecutar --selftest con QT_QPA_PLATFORM=offscreen en la distribución portátil, incluya
plugins/platforms/qoffscreen.dll de Qt en platforms/ junto a qwindows.dll.

## Licencia

Esta carpeta (`windows/`) se distribuye bajo **AGPL-3.0** (ver `LICENSE`), porque incorpora código derivado de
Deathcore Studio (AGPL-3.0), con permiso de su titular: Portions derived from Deathcore Studio (AGPL-3.0).
Los archivos copiados (`src/media/tracking/`, el pitch granular de `src/media/mixer.cpp`) lo indican en su cabecera.
La `LICENSE` MIT de la raíz del repositorio no cambia.
