<p align="center"><img src="docs/icon.png" width="128" alt="Moga Video Edit icon"></p>

# Moga Video Edit

**Moga Video Edit** is MogaGod Agency's version of [Editroom](https://github.com/robbietilton/Editroom)
by Wonder Assembly — the same editor, with our brand, our theme and the features it was missing.

Video editing for Mac, fast and powerful: color grading, speed ramps, transitions, audio mixing,
loudness targets and exports in any shape, in a 7.5 MB app that plays 4K in realtime, with no
buffering. Say what you want and watch Claude, ChatGPT or your Mac cut it for you.

Because it's open source (MIT), you can download the Xcode project and add, remove, or modify any
feature to fit your workflow.

![Moga Video Edit editing a timeline](docs/screenshot.webp)

## Qué añade sobre MogaVideoEdit 1.2.2

**Moga Video Edit** es la versión de la agencia MogaGod del editor
[Editroom](https://github.com/robbietilton/Editroom) de Wonder Assembly (MIT): el mismo programa,
con su marca, su tema y las funciones que le faltaban. Vive en
[github.com/Mrbluntec/Moga-Video-Edit](https://github.com/Mrbluntec/Moga-Video-Edit), sobre la rama
`moga`, con el historial completo del upstream.

Lo que añade:

- **Marca y tema:** nombre, identificador, icono y logo propios, con el tema `moga`
  (superficies `#0C0A12` / `#13101C`, morado `#4E2178` / `#53337E` y lima `#A3E635`) como predeterminado.
- **3D Unificado estilo After Effects (Metal + SceneKit):** cámara animable en timeline
  (One-Node / Two-Node, lentes 36mm `15..135mm`, Auto-Focus POI y profundidad de campo),
  capas de múltiples luces 3D (`point`, `spot`, `directional`, `ambient` con caída y sombras),
  `Null 3D`, Material Options, texto 3D extruido, modelos 3D reales (`.obj`, `.glb`, `.gltf`,
  `.usdz`, `.dae`, `.stl`, `.abc`), emparentado (`Parent`) en cadena y HUD de órbita/vistas
  (`Active Camera`, `Custom View`, `Front`, `Top`, `Left`, `Right`) en el visor.
- **Workspace modular AE / Premiere, Márgenes y Alineación:** 3 docks configurables con paneles
  movibles, **Source Monitor** dual con `Mark In/Out`, **Márgenes de seguridad** (`'` —
  Action Safe 90%, Title Safe 80%, Social Safe 9:16, rejilla 3×3 y retícula central) y
  herramientas de **Alineación y Distribución** (7 alineaciones respecto al cuadro o Safe 80% +
  distribución horizontal/vertical).
- **Alpha & Códecs Pro + Package Project (`⌘⇧P`):** soporte de transparencia de entrada/salida
  (`ProRes 4444 Alpha`, `HEVC Alpha`, `WebM VP9 Alpha`, `GIF` y `PNG Sequence` con Alpha),
  DNxHD/HR, CineForm, HAP, AV1, MXF, proxies `.mov` y empaquetado portable de proyecto + `Assets/`.
- **Estabilizador planar** con detección de cortes, **rotoscopia** (una máscara que
  persigue al punto seguido), **mate de seguimiento** (Alfa/Luma) y **tracker de un punto**.
- **Máscaras vectoriales y Pen Tool (`G`):** trazado Bézier libre en visor (De Casteljau,
  `⌥` para romper tangentes) con modos sumar, restar, intersecar, diferencia, difuminado y engorde.
- **Efectos, transiciones y keyframes universales:** catálogo de **59 efectos GPU** (Deep Glow +
  pack Studio After Effects 2027 + catálogo Deathcore), **42 transiciones**, formas, texto
  animado, partículas y keyframes para posición 3D, rotación XYZ, color, máscara, cámara, luces y FX.
- **Línea de tiempo accesible:** cada clip es un elemento del lector de pantalla con su
  nombre, su pista y sus tiempos, y se recorre con Tab.
- **104 herramientas MCP + Antigravity en Magic:** servidor en `127.0.0.1:47920` para que
  agentes (Claude, Codex, **Antigravity `agy`**, ChatGPT o modelo local) monten la línea de tiempo,
  ajusten 3D/efectos/cámaras/luces, empaqueten y exporten sin tocar la interfaz.

## Plataformas

| | macOS | Windows |
|---|---|---|
| Código | `MogaVideoEdit/` (Swift 5 · SwiftUI + AppKit · Metal) | `windows/` (C++20 · Qt 6 · FFmpeg, escrito desde cero) |
| Versión | 1.3.2 (build 26) | 0.1.0 preview (instalador Inno Setup) |
| Licencia | MIT (upstream Editroom) | AGPL-3.0 (`windows/LICENSE`, avisos en `windows/THIRD-PARTY-NOTICES.txt`) |
| MCP | 104 herramientas | 86 reales de 104 (el resto, «no soportado aún») |
| Firma | ad-hoc, sin notarizar (vista previa) | sin firmar; ver `docs/WINDOWS-SIGNING.md` |

Las dos versiones comparten la misma interfaz (tema `moga` y los otros 5), los mismos atajos
(Ctrl en lugar de ⌘) y **abren siempre en la pantalla de inicio**; las pestañas de la sesión
anterior se restauran detrás. Estado detallado de la paridad: [`docs/WINDOWS-PARITY.md`](docs/WINDOWS-PARITY.md)
y [`docs/WINDOWS-UI-PARITY.md`](docs/WINDOWS-UI-PARITY.md).

Documentación: [`PROJECT_MAP.md`](PROJECT_MAP.md) (arquitectura, tokens, módulo por
módulo y checkpoint) y [`MOGA-CHANGES.md`](MOGA-CHANGES.md) (estado del fork, trampas y
lo que queda). La licencia MIT del upstream se conserva.

## Installation

**Moga Video Edit** se compila e instala directamente con `./scripts/install-app.sh` (limpia stubs AppleDouble en volúmenes externos, firma en disco interno e instala en `/Applications/Moga Video Edit.app`), o abriendo `MogaVideoEdit.xcodeproj` en Xcode para compilar el target `MogaVideoEdit` (o en terminal:

```bash
xcodebuild -project MogaVideoEdit.xcodeproj -target MogaVideoEdit -configuration Debug \
           CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build
codesign --force --deep -s - "build/Debug/Moga Video Edit.app"
open "build/Debug/Moga Video Edit.app"
```

). La app se llama **Moga Video Edit** (`com.moga.VideoEdit`), aunque el ejecutable siga siendo
`MogaVideoEdit` — los scripts que conectan con los agentes lo buscan por ese nombre.

El upstream, por su parte, se distribuye en DMG: [GitHub Releases](https://github.com/Mrbluntec/Moga-Video-Edit/releases/latest).

## Features

### Editing
- Sharp from edit to export in 4K, in realtime: no lag or buffering (and proxies `.mov` when the
  material is too big for the machine)
- Opens any format: iPhone, Canon, Sony, Nikon and Fuji footage, and files macOS can't open itself (MXF, MKV, WebM…)
- Markers and in/out points, to mark the moments that matter and work on or export just part of your edit
- Split, ripple delete, close gaps, detach audio, duplicate, freeze frame and reverse
- Text and solids, on as many video and audio tracks as you need
- Editable keyboard shortcuts

### Color
- Color grading: load your own LUTs or pick a look, then fine-tune exposure, contrast, white balance and saturation
- Copy a grade from one clip and paste it onto others

### Speed and transitions
- Speed ramps: slow down part of a clip, then ease back to normal speed
- Dissolve, dip to black or wipe between clips
- Fade picture and sound in and out, with a choice of curves

### Audio
- Cut to the beat: cuts land on the beat of your music automatically
- Solo, mute and set levels per track, with meters and waveforms
- Even out audio levels across clips

### Export
- Loudness targets: export at the right level for YouTube, podcasts or broadcast (-14 LUFS and others), no audio know-how needed
- Export any shape: turn one edit into vertical, square or portrait, and choose what stays in frame

### Find any moment
- Search for what's in a clip: people, places and things (beach, car, night, laughing, dog…)
- Every clip is transcribed, so you can search what was said

### Magic
Say what you want, and watch it get cut. Type a request like *"Make an intro montage from the best moments. Cut to the beat. Slow-mo on @birthday-party when cake is thrown"* and pick who does the work:

- **Claude** — uses your Claude plan, through the Claude app
- **ChatGPT** — uses your ChatGPT plan, through ChatGPT or Codex
- **Local** — runs entirely on your Mac with Apple's on-device model, with nothing sent anywhere

Mention a clip with `@` or point at the playhead with `@playhead`. Every Magic edit can be undone.

### Works with AI agents
- Claude and ChatGPT can edit an open project directly over MCP, with their own cursor on the timeline. Connect them in Settings › Magic; no API keys needed.

## Requirements

- macOS 14 or later on a Mac with Apple silicon
- Magic's Local option needs Apple Intelligence (macOS 26 or later)
- Magic's Claude and ChatGPT options need the Claude app, or ChatGPT / Codex, signed in to your plan
- Xcode 26 or later (to build from source)

## Building

Open `MogaVideoEdit.xcodeproj` and run the **MogaVideoEdit** scheme.

## Releasing

`scripts/release.sh` builds a Release version, signs it with Developer ID, notarizes and staples it, and packages it into `dist/MogaVideoEdit-<version>.dmg`. `scripts/publish.sh` then creates the GitHub Release and updates the Sparkle feed (`appcast.xml`).

They need, all kept outside this repository:

- a **Developer ID Application** certificate in the login keychain
- notarization credentials saved with `xcrun notarytool store-credentials "mogavideoedit-notary" …`
- the Sparkle signing key in the login keychain (`generate_keys --account mogavideoedit`)
- [`create-dmg`](https://github.com/create-dmg/create-dmg) (`brew install create-dmg`) and [`gh`](https://cli.github.com)

## License

MIT — see [LICENSE](LICENSE).

MogaVideoEdit includes [FFmpeg](https://ffmpeg.org) 9.1, licensed under the GNU LGPL 2.1 or later, which it runs as a separate program to open formats macOS can't. See [Vendor/ffmpeg](Vendor/ffmpeg/README.md) for its source and build options. Updates are handled by [Sparkle](https://sparkle-project.org) (MIT).
