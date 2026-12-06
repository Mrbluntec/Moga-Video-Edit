# PROJECT_MAP — Moga Video Edit

**Moga Video Edit** es el fork de la agencia MogaGod sobre **Editroom**, el editor nativo de macOS de Wonder Assembly (MIT, https://github.com/robbietilton/Editroom), fijado en `e921fc7` (v1.2.2 build 23) y con el núcleo renombrado aquí a `MogaVideoEdit`. El remoto `origin` es el repo de la agencia (público, `Mrbluntec/Moga-Video-Edit`) y `upstream` es el del autor: **nunca se le sube nada**. Rama `moga` en `origin` (56 commits por delante / 18 detrás de `upstream/main`, que va por la 1.2.6). Ver historial detallado en [`MOGA-CHANGES.md`](MOGA-CHANGES.md).

## Arquitectura

```mermaid
graph TD
    App[App/ MogaVideoEditApp, Shortcuts<br/>menús, ' Safe Margins, G Pen, Sparkle off] --> UI
    App --> MCP[MCP/ 81 herramientas :47920<br/>MCPTools, MCPCatalog, MCPApp, AgentConnect]
    UI[UI/ Theme, WorkspaceLayout, PreviewView,<br/>SourceMonitor, Inspector, EffectsPanel, Timeline] --> Model
    MCP --> Model[Model/ Project, EditorModel, Keyframes,<br/>Transform3D, ParentChain, VectorMask, FX, Shape]
    Model --> Engine[Engine/ CompositionBuilder, TimelineCompositor,<br/>Exporter, MediaStore, Lottie, FCPXML]
    Engine --> R3D[Engine/ Model3DRenderer + ProjectiveWarp<br/>Unified AE 3D: Metal + SceneKit + GLB/OBJ/USDZ]
    Engine --> FX[Engine/ FXLibrary + FXLibraryDeathcore<br/>58 FX GPU + Transitions 42 + VectorMaskRenderer]
    Magic[Magic/ Claude, Codex, Antigravity agy, Local] --> Model
    Vendor[Vendor/ffmpeg + Homebrew fullBinary] --> Engine
```

Pila: Swift 5 · SwiftUI + AppKit · AVFoundation · Core Image · Metal + SceneKit. Proyecto Xcode sincronizado por carpeta (`MogaVideoEdit/`).

## Design Tokens activos (tema `moga`, por defecto — `UI/Theme.swift`)

- **Marca SVG:** morado `#4E2178` / `#53337E` · lima `#9AC31C` / `#A3E635`
- **Superficies:** bg `#0C0A12` · panel `#13101C` · lane `#0F0C17` · raised `#1C1729` · field `#171324` · ink `#C4B5FD` (stroke `0.11`, hover `0.08`)
- **Texto y acento:** text `#F5F3FA` · dim `#ADA5C0` · faint `#7E7594` · hint `#827898` · acento lima `#A3E635` (`onText #0C0A12`)
- **Clips:** video `#4E2178` · título `#53337E` · audio `#3E5510` · borde `#7A4DB3` · offline `#5A1F2A`
- **Tipografía:** sistema (`SF Pro`) + HUD técnico monoespacio; otros 4 temas (`dark`, `grey`, `amber`, `light`) intactos.

## Índice de módulos

| Módulo | Función | Agente | Estado |
|---|---|---|---|
| `App/` (`MogaVideoEditApp.swift`, `SelfTest.swift`) | Ventana, menús (Safe Margins `'`, Align submenu, Pen `G`, Package `⌘⇧P`), Sparkle neutralizado | jarvis-code | hecho y compilado |
| `UI/Theme.swift`, `WorkspaceLayout.swift`, `ContentView.swift` | Paleta `moga` `#0C0A12`/`#A3E635`, 3 docks modulares AE/Premiere, workspaces persistentes | luxury-web-architect | hecho y visto |
| `UI/PreviewView.swift`, `SourceMonitorView.swift` | Visor Program/Source dual, Safe Margins (`90%/80%/Social/3×3/+`), Pen Tool Bézier, 3D Orbit HUD | luxury-web-architect | hecho y compilado |
| `UI/InspectorView.swift`, `EffectsPanel.swift`, `TimelineCanvas.swift` | Secciones (`All/Motion/Color/Effects/Audio`), Align & Distribute (7 modos + Safe 80%), panel Effects con miniaturas GPU, timeline accesible Tab | luxury-web-architect | hecho y visto |
| `Model/Transform3D.swift`, `ParentChain.swift`, `Engine/Model3DRenderer.swift`, `ProjectiveWarp.swift`, `TimelineCompositor.swift` | Motor **3D Unificado AE**: binning 3D, One/Two-Node Camera (36mm `15..135mm`, DoF), Multi-Light (`point/spot/directional/ambient`, caída, sombras), Null 3D, Material Options, texto 3D extruido (`SCNText`), modelos `.obj/.glb/.usdz` y homografía Metal | jarvis-code | hecho, auditado y compilado; pruebas 3D base verificadas por píxel |
| `Model/FX.swift`, `Engine/FXLibrary.swift`, `Engine/FXLibraryDeathcore.swift`, `Model/DeathcoreLooks.swift`, `Stylize.swift` | **58 efectos GPU únicos**: Deep Glow pro + 23 AE 2027 Studio FX (`radialBlur`, `lightWrap`, `lightRays`, `chromaticAberration`, `turbulentDisplace`, `unmult`, `lensFlare`, etc.) + 35 base/Deathcore; 7 looks y Stylize | jarvis-code | 0 duplicados; **los 58 verificados por píxel** (`scripts/effects-bank.sh`, 2026-12-05): cada uno cambia la imagen y no rompe el alfa |
| `Model/TransitionKind.swift`, `Engine/Transitions.swift`, `TransitionMasks.swift` | **42 transiciones**, las 42 del shader `copy.frag` de Deathcore (los tipos 0, 1 y 102–141; `linearWipe` y `blinds` con filtros de Core Image) | jarvis-code | 42/42 comprobadas por píxel (`scripts/transitions-bank.sh`) |
| `Model/VectorMask.swift`, `Engine/VectorMaskRenderer.swift`, `Track.swift`, `PlanarTracker.swift`, `PointTracker.swift` | Máscaras Bézier (`G`, De Casteljau, ⌥ romper tangentes), rotoscopia, tracking 1-punto + planar Vision, Mate de seguimiento (4 modos) | jarvis-code | comprobado por píxel y MP4 |
| `Model/Shape.swift`, `TextAnim.swift`, `Particles.swift`, `Keyframes.swift`, `ClipAnimation.swift` | Formas vectoriales, texto animado, partículas sin estado, keyframes universales (`x/y/posZ/scale/rotX/rotY/rotation/opacity/color/máscara/FX/camera/light`) | jarvis-code | comprobado por píxel en app |
| `Engine/MediaStore.swift`, `Exporter.swift`, `LottieExporter.swift`, `FCPXMLExporter.swift` | Alpha en entrada/salida (ProRes 4444/XQ, HEVC Alpha, DNxHR HQX/HQ/SQ, QT Animation RLE, CineForm HD, Ut Video, FFV1 Lossless, WebM/MKV VP9/AV1, GIF, APNG, PNG/OpenEXR seq), códecs pro (`FFmpeg.fullBinary`), proxies `.mov`, Lottie 5.7, Package Project | jarvis-code | smoke-tested en FFmpeg y compilado |
| `MCP/` (`MCPTools.swift`, `MCPCatalog.swift`, `MCPApp.swift`) + `Magic/` | **81 herramientas MCP** en `:47920` (incluye capas 3D cámara/luz/null, alineación/distribución, keyframes universales, formatos/códecs export, Safe Margins y Viewport 3D); Magic con Antigravity (`agy`), Claude, Codex y Local | jarvis-code | servidor vivo verificado |
| `scripts/` (`install-app.sh`, `transitions-bank.sh`, `effects-bank.sh`, `selftest.sh`) | Compilación/limpieza `._*`/firma en disco interno/instalación + bancos de comprobación + el arnés de la app | jarvis-code | funcionando en cada build; el arnés (`--selftest`) necesita margen para el solver (abajo) |

## Decisiones y trampas

- **Identidad fija para conectores:** el ejecutable/módulo sigue siendo `MogaVideoEdit` y el servidor MCP `mogavideoedit`; **Sparkle desactivado** (reaplicar si se hace rebase de `upstream`).
- **Volumen externo (`exFAT`):** macOS crea `._*` AppleDouble que rompen `codesign` y flippea permisos. Usar siempre `./scripts/install-app.sh` (limpia y firma en temp interno) y `git -c core.fileMode=false add <rutas>` (nunca `git add .` ni `-A`). Limpiar `.git/objects/pack/._*` si aparecen.
- **Motor 3D AE unificado:** `Model3DRenderer.renderUnifiedScene` combina mallas `.obj/.glb/.usdz`, planos 3D y `SCNText` extruido en el mismo Z-buffer 32-bit; `TimelineCompositor` agrupa capas 3D contiguas (binning AE) y rompe el bin en capas 2D o blend modes específicos. Respetar `unitScale` (px secuencia vs px preview), POI de cámara y `turn * .pi / 180`. Parent solo ofrece pistas posteriores (`V1` detrás de `V2`).
- **La forma de una transición va con la PICTURA del clip entrante, no con el lienzo de la secuencia.** El compositor encaja el medio dentro del cuadro, así que un vertical en una secuencia horizontal deja barras y la imagen ocupa 202 de los 640 píxeles de ancho: una forma medida en el lienzo sería mayor que la imagen (el iris se la comía entera y el deslizamiento desaparecía; medido 82,8 % visible y 0 % visible, contra 56,9 % y 50 % ahora). `TransitionFX.apply` trabaja sobre la parte visible de la imagen, trasladada al origen, y la devuelve a su sitio.
- **El `SelfTest` está partido en 65 funciones, y por qué.** El type-checker de Swift revisa el cuerpo de una función como si fuera una sola expresión: con las ~3.000 líneas del arnés en una sola se dispara, llega a 15 GB de memoria y el compilador muere con "unable to open dependencies file" (parece un fallo del disco, y no lo es). Cada prueba es ahora su propia función y el estado compartido (medios, proyecto, clips de la cabecera, ajustes de exportación y veredicto) vive en una clase pequeña: con el cuerpo partido el compilador se queda en **626 MB** y compila. La partición la hace `scripts/split-selftest.py` y `scripts/selftest.sh` deja el arnés a un comando. La app normal no lo compila: va detrás de `MOGA_FULL_SELFTEST`.
- **El arnés necesita material de verdad, y sin él falla por eso.** `scripts/selftest.sh` fabrica clips y tonos de mentira cuando no encuentra material: las pruebas de aislamiento de voz y de idioma fallan entonces (medido: 117 comprobaciones, y las que fallan son las que necesitan voz humana y las que dependen de material que el arnés fabrica él). Con material real, esas pruebas pasan.
- **El ruido de Core Image sale PREMULTIPLICADO** (su color por su alfa, que es aleatorio): sus canales van comprimidos (desviación medida 0,046) y su alfa es un ruido 0..1. Para un mapa de desplazamiento hay que usar su **alfa** (que sí va plana y con media 0,5, justo lo que quiere `CIDisplacementDistortion`, que desplaza (mapa − 0,5) × escala) y componerlo sobre un gris medio para que el mapa quede con alfa 1. Con el ruido tal cual, el empuje era un traslado de todo el cuadro y la turbulencia, nada (medido: 0,07 de cambio).
- **Un efecto conserva SU alfa, como en After Effects.** El resultado ya no se multiplica por el alfa original (eso recortaba justo lo que el efecto hace: la sombra de una capa con canal alfa salía invisible) y el recorte es el de la **unión** de la caja de la imagen y la del efecto, para que una sombra o un desenfoque puedan salirse. Sin esto, la sombra nunca se ve (medido: cambio 0,00).
- **Al medir un efecto, la media no basta:** un efecto que desplaza mueve la imagen sin cambiar el promedio (medido: cambio medio 0 con un máximo de 179). El banco mira además el percentil 99 de la diferencia y el alfa.
- **`Dictionary(uniqueKeysWithValues:)` peta con las claves repetidas, y aquí eso mataba la app.** El 2026-12-05 la app se cayó tres veces seguidas al abrir el panel de efectos: el catálogo por tipo se armaba con esa inicialización y, con un efecto repetido en un estado de trabajo, saltaba el `EXC_BREAKPOINT` (`_NativeDictionary.merge`). Ahora el catálogo se arma a mano (se queda el primero) y el reinicio de los controles de un efecto usa `uniquingKeysWith`. Los demás usos de esa función del repo son sobre identificadores de pista (UUID), que no se repiten.
- **Core Image / Metal FX:** `FrameGrab.swift` redondea a `1/600s` (evita cuadro anterior). `CIColorCube` exige `inputCubeDimension` y trabaja en sRGB sin conversión lineal. `FXLibrary.swift` aloja la definición única de `deepGlow` (sin duplicar en `FXLibraryDeathcore.swift`). Evitar claves `kCIInputCountKey` no disponibles antes de macOS 26 (usar `"inputCount"`).
- **MCP y segunda instancia:** el MCP escribe sobre la pestaña activa (verificar `list_projects`/`get_project`); no matar con `kill` una segunda instancia porque `launchd` tumba el servicio compartido.
- **Convención eje Y en proyección 3D (`Transform3D.projectWorldPoint`):** `Transform3D.localMatrix` coloca `+Y` hacia abajo (`py: -tf.y * 2` → `y = +tf.y * H`), por lo que la proyección a pantalla debe usar `ny = 0.5 + (yCam * d / zCam) / (2 * hh)` y punta `+Y` en `(0, +L, 0)` para que el gizmo y el objeto suban/bajen en la misma dirección que el puntero.

## Checkpoint ejecutivo

**Estado a 2026-12-06 (commit `3528f89` en `origin/moga`)** — Compilado, limpiado, auditado, instalado en `/Applications/Moga Video Edit.app` y en ejecución con MCP vivo (probado: `list_projects` responde).

- **Completado en los últimos hitos (`7401d54` → `3528f89`):**
  1. **Safe Margins & Guides + UI Polish:** Action Safe 90%, Title Safe 80%, Social Safe (9:16), rejilla 3×3, retícula central, badge de aspecto, atajo `'`, paleta `moga` refinada (`#0C0A12` / `#13101C` / `#A3E635`).
  2. **Alineación y Distribución:** 7 acciones de alineación (`Left`, `Center H`, `Right`, `Top`, `Center V`, `Bottom`, `Center in Frame`) con selector `Frame` vs `Safe 80%`, `Distribute H/V` para ≥3 clips y creación automática de keyframes cuando X/Y están animados.
  3. **Motor 3D Unificado AE + Cámara & Multi-Luz + Gizmo X/Y/Z:** capas `.camera` (One-Node/Two-Node, presets 36mm `15..135mm`, Auto-Focus POI, DoF, parent), capas `.light` (`point/spot/directional/ambient`, RGB, cono/pluma, caída None/Smooth/InverseSquare, sombras), `Null 3D`, Material Options, texto 3D extruido, binning 3D en `TimelineCompositor`, HUD de cámara/órbita en visor (`Active Camera`, `Custom View`, `Front`, `Top`, `Left`, `Right`; arrastrar/⌥/⌘) y **gizmo 3D interactivo en el centro del objeto** (`Axis3DGizmoOverlay`: ejes `X` rojo, `Y` verde, `Z` azul proyectados en perspectiva con arrastre directo y auto-keyframe).
  4. **Deep Glow + Pack FX Studio AE 2027:** auditoría de `/Applications/Adobe After Effects 2027/Plug-ins`, upgrade de `deepGlow` en `FXLibrary.swift` y +23 efectos GPU nuevos (**58 efectos únicos** en total, 0 duplicados).
  5. **Keyframes universales en todo efecto y modificación animable (2026-12-06):** rombo `KeyDiamond` (con salto prev/next, easing y auto-sync al mover el slider) añadido directamente en `InspectorView` y evaluado en `TimelineCompositor` para **Transform** (`Scale`, `X`, `Y`, `Rotation`, `Opacity`), **Text Transform**, **3D y Material Options** (`Depth`, `Tilt`, `Turn`, `3D Extrude`, `Ambient`, `Diffuse`, `Specular`, `Shininess`), **Color** (`Exposure`, `Contrast`, `Saturate`, `Temp`, `Tint`), **Mask**, **Vector Masks** (`Feather`, `Expansion`, `Opacity`, `Offset X/Y`), **Green Screen** (`Amount`, `Feather`), **Stylize** (`Vignette`, `Film grain`, `Chroma`, `Pixelate`, `Glitch`), **Drop Shadow** (`Opacity`, `Blur`, `Distance`), **Camera 3D**, **Light 3D** y los **58 efectos de `FXLibrary`** (corrigiendo además `fxList(at:)` para evaluar parámetros animados que aún estaban en su valor por defecto).
  6. **Códecs de exportación estilo Deathcore Studio + Postproducción (2026-12-06):** añadidos a `Exporter`, `ExportSheet`, `ExportProgress` y MCP `export`: **Matroska (MKV)**, **OpenEXR Sequence (Alpha 32f)**, **Animated PNG (APNG)**, **ProRes 4444 XQ**, **Avid DNxHR HQX / HQ / SQ**, **QuickTime Animation (RLE Alpha)**, **GoPro CineForm HD**, **Ut Video (Lossless Alpha)**, **FFV1 (Lossless Alpha)** y **AV1 en MP4/MKV** (10/10 perfiles verificados en FFmpeg).
  7. **Auditoría y limpieza de código:** eliminación de `Light3DData.shading()` muerto, fix de `setRamp` en `Project.swift` y `selftest.sh`, limpieza de `._*`, verificación de compilación (`install-app.sh`) y listado MCP (`list_effects`) en vivo.
  8. **Exposición por MCP de las nuevas funciones:** Safe Margins, viewport 3D, presets de workspace, lápiz `G` y catálogo de formatos/export (`exportFormats()`), commit `3528f89`; app instalada y MCP verificado vivo.
- **Siguiente decisión / Pendientes:**
  1. **Verificación visual/export MP4 de extremo a extremo** de sombras proyectadas multi-luz, texto 3D extruido, `deepGlow`, Safe Margins y Align/Distribute — **verificado** (audiovisual-analyst, MCP + export + ffprobe/contact sheet). MP4: /Users/godfilms/Movies/MOGA_VERIFICACION_3D.mp4 (h264 1920×1080 30fps 8s, −14.0 LUFS integrado, TP −13.2 dBTP).
  2. Portar los 10 shaders restantes de Deathcore que requieren kernels Metal/CPU propios (`ascii_art`, `bend_it`, `color_wheels`, `mesh_warp`, `uv_warp`, `ripple`, `time_warp`, `time_difference`, `saber`, `pro_fx`).
  3. ~~**Verificar por píxeles los 23 efectos AE nuevos**~~ — **hecho** el 2026-12-05: el banco `scripts/effects-bank.sh` mide ahora los **58** efectos del catálogo (que cambian la imagen y no rompen el alfa), y encontró dos fallos reales: `turbulentDisplace` no desplazaba nada y la `dropShadow` no podía aparecer detrás de una capa con canal alfa.
  4. Decidir suite `XCTest` dedicada y eventual rebase frente a `upstream/main` (`56` commits delante / `18` detrás).
