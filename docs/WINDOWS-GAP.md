# Mac -> Windows: inventario de funciones y huecos (2026-12-15)

Auditoria de solo lectura. Metodo: lectura del codigo Mac (`MogaVideoEdit/UI|Model|Engine|MCP`) y del Windows (`windows/src/app/qml`, `app`, `core`, `media`, `mcp`);
nada se ejecuto. No se confio en `WINDOWS-PARITY.md` / `WINDOWS-UI-PARITY.md`: cada fila se contrasto con el codigo (algunas filas de esos docs estan desfasadas:
p. ej. ya existen Safe Margins, Align, Package, Export Lottie, ramp graph, mattes, particulas en el modelo). Rutas Windows bajo `windows/src/`.
Estado: HAS = funciona en Windows; PARTIAL = existe pero falta algo (se dice que); MISSING = no existe en la UI/motor de Windows.
Esfuerzo: S (horas), M (1-2 dias), L (varios dias o dependencia externa). Impacto: H/M/L para un editor de video.
"MCP-only" = existe la herramienta MCP pero no hay UI. "no verificado" = no se pudo comprobar leyendo.

## Resumen de conteo

Filas inventariadas: 252 (areas 1-21). **HAS 125 | PARTIAL 32 | MISSING 93 | n/a o no verificado 2.**
Paridad aproximada por filas (no ponderada por tamano), tras batch A: ~54 % HAS, ~12 % PARTIAL, ~34 % MISSING (estimado, no recontado). Las MISSING de mas peso son captions/transcripcion, Magic, GPU, modelos 3D y copiar/pegar clips.

Batch G (2026-12-16): captions y transcripcion (whisper.cpp opcional, `-DWHISPER_DIR`) HECHOS; no hay transcripcion automatica al importar, ni carpetas, ni etiquetas de imagen. Conteos sin recontar.

Batch M (2026-12-18): **LocalImprover** — Magic sobre un montaje ya cargado lo MEJORA (Mac test63 1:1 en `tst_localimprover`): repetidos y debiles fuera, los largos recortados a su mejor momento, cada corte al compas, un look, exposicion pareja y el sonido (musica al nuevo fin, FX en los cortes). Sin caras/estetica (no se miden), sin ramas "speed"/"nivelar audio" de la recipe (sin lector de peticiones). Codigo listo, verificacion en PC pendiente. Conteos sin recontar.

Batch C (2026-12-16): paneles Shape, Particles, Track y ruedas de color HECHOS (ver filas). Zoom/Axis graphs e histograma de Levels NO hechos. Los conteos de arriba no se han recontado tras este lote.

Batch D (2026-12-16): arrastrar titulos y shapes, target de tracking y gizmo X/Y/Z en el visor HECHOS. Vistas/orbita 3D y HUD de camara NO hechos (no es barato: requiere camara de inspeccion en el render). Conteos no recontados.

Batch E y F (2026-12-16): arrastre desde Effects/Text/Color, miniaturas, grupo Adjust, medidores, track level y Audio Scrubbing HECHOS (ver filas). Voice Isolation NO (falta motor). Conteos no recontados.

Batches I y L (2026-12-16): export con menu de codec (21 codecs, 41 combinaciones codec/contenedor/alfa verificadas leyendo cada archivo en esta maquina), Shape/reframe, MP3, EXR y atajos configurables HECHOS. El FFmpeg LGPL enlazado NO puede: HEVC con alfa; HDR HLG y FCPXML no estan implementados. En otro equipo el menu solo ofrece lo que su codificador abre. Conteos no recontados.

## Top 25 huecos (MISSING/PARTIAL) por impacto en un editor de video

1. ~~Copiar / Cortar / Pegar clips~~ **HECHO (batch A)**: Ctrl+C/X/V + menu Edit, como Mac (`EditSession::copyClips/pasteClips`, tests `tst_batcha`, `tst_mcp`, selftest).
2. ~~Transcripcion + captions~~ **HECHO (batch G)**: whisper.cpp local en hilo propio (progreso, cancelar, auto/es/en), pista de captions, texto y estilo editables, quemado en preview y export, en el `.srt`. Falta: transcribir al importar.
3. **Interaccion directa en el visor**: titulos, gizmo X/Y/Z y target de tracking **HECHO (batch D)**; vistas/orbita 3D y HUD **HECHOS (2026-12-19, preview only)**. M, M.
4. **Compositor GPU / tiempo real** (Mac Metal; Windows CPU/QPainter, sin QRhi; **RAM preview y Disk cache HECHOS** el 16-12; el compositor GPU requiere Deathcore, F: desconectado). L, H.
5. **Panel Effects**: arrastrar sobre clip e Inspector, miniaturas (FX y Looks), grupo Adjust (batch E) y presets Stylize en el Inspector (batch AA) **HECHO**; **falta**: vista galeria, miniaturas de transiciones. S, L.
6. **Gestos del timeline**: marquee, asas de fundido, rubber band de ganancia y borde de transicion **HECHO (batch B)**; **sigue MISSING**: hover-scrub de clip. S, L.
7. ~~Audio metering y scrub~~ **HECHO (batch F)**: medidores por pista y de salida, Audio Scrubbing (Shift+S), track level en cabecera.
8. ~~**Editor de Shape y de Particulas en el Inspector**~~ **HECHO (batch C)**.
9. ~~**Sticky Edges** y **Filmstrips**~~ **HECHO (batch B)**: Shift+R / chip Sticky (trim), chip Strip.
10. **Export**: codec menu, Shape/reframe, Background, MP3, EXR y FCPXML **HECHO**; **sigue MISSING**: HDR HLG y HEVC con alfa. M-L.
11. **Tracking UI**: seccion Track (batch C) y target en el visor (batch D) **HECHO**; **sigue MISSING**: progreso/cancelar. S, L.
12. **Magic + conexion de agentes** (popover Magic, Settings > Magic con Claude/ChatGPT/Antigravity, Magic Local, menciones @). L, H para quien lo usa.
13. **Sequence editable**: Frame (preset + W/H) y Frame rate **HECHO (batch A)**; Camera/Light On **HECHO**; **sigue MISSING**: Dynamic range SDR/HDR (el renderer es SDR, no se ofrece).
14. **3D restante**: sin texturas en los modelos (**sombras**, **.dae** y **.usdz** HECHOS 2026-12-28, lotes AB y AC, probado en Mac con Qt; falta el PC; DoF, orbita/vistas, keyframes 3D, **primitivas .moga3d**, **extrusion 3D de imagenes** y **loaders .obj/.stl/.glb/.gltf** HECHOS 2026-12-19). L, H en 3D.
15. **Color**: ruedas, AI Color Match, histograma de Levels y copy/paste/reset por seccion **HECHO** (batch AA).
16. **Voice Isolation / AudioEnhancer** (voz aislada + pulida). L, M.
17. **Carpetas de medios enlazadas** HECHAS (2026-12-19: link/relink/reload/remove, **arbol anidado** en el menu y **seguimiento automatico** con QFileSystemWatcher); quedan: analisis de medios con caras y busqueda por transcripcion. M-L, M.
18. ~~Zoom move y axis move~~ **HECHO (batch AA)**: graficas y MCP (antes `set_transform` rechazaba `zoom`, `x_move`, `y_move`, `focus_x/y` y `motion_blur`).
19. ~~Atajos configurables~~ **HECHO (batch L)**.
20. ~~Ajuste "Show time as"~~ **HECHO (batch A)**: Settings, visor, regla, Inspector, Info, Export.
21. **Reveal de propiedades en el timeline** (U/P/S/R/T, filas de propiedades bajo cada pista). M, M.
22. **Motion Tools** (`motion_sequence/keys/anchor`) y **ancla 2D**: **HECHO** (2026-12-16).
23. **Marcadores con panel**: **HECHO (batch A)** (renombrar, color, mover, lista, saltar, borrar); sin comentario, Mac tampoco lo tiene en el panel.
24. **Actualizacion automatica** (Mac Updates/Sparkle; Windows solo instalador). M, M.
25. **Upscaler, SourceColor (HDR/Log a Rec.709), FrameCache, ScrubStrips** (motor): sin equivalente. L, M.

## Plan por lotes (cada uno cabe en una sesion de agente)

| Lote | Contenido | Esfuerzo | Notas |
|---|---|---|---|
| A. Edicion basica rapida | Copy/Cut/Paste de clips (+ Edit menu y atajos), "Show time as", marcador con panel, botones Align/Safe 80% en Inspector, Sequence Frame/FPS editables, menu por seccion (copy/paste/reset), Stylize presets en ToolPanel, Open Pre-comp/Null en Inspector | M | Casi todo es C++ pequeno en `EditSession` + QML; abrir con tests `tst_edit` |
| B. Gestos del timeline | marquee, asas de fundido, rubber band de ganancia, track level + meter de pista, arrastrar borde de transicion, Sticky Edges, filmstrips, prev/next keyframe en cabecera, reveal U/P/S/R/T | L | Todo en `TimelinePanel.qml` + `beginDrag/drag` del controlador |
| C. Paneles del Inspector | editor Shape, editor Particulas, Zoom/Axis graphs, ruedas de color + histograma Levels, seccion Track, Voice Isolation (solo UI si el motor llega) | L | Los datos ya viajan por `selected()`; falta QML y setters |
| D. Visor | Titulos arrastrables, gizmo X/Y/Z, target de tracking, medidor de salida, vistas 3D (Active Cam/Top/Front/Left/Right + orbita) | L | `ViewerLayerControls.qml`, `viewerxform.*` |
| E. Effects panel pro | Drag&drop a clip/timeline, miniaturas generadas, vista galeria, grupo Adjust | M | `ToolPanel.qml` + `thumbnailprovider.h` |
| F. Audio | medidores, Audio Scrubbing (mixer ya existe), true peak, Voice Isolation (necesita modelo, decidir libreria) | L | `media/mixer.cpp`, `loudness.cpp` |
| G. Captions | **HECHO (batch G)**: whisper.cpp, caption track, estilos, quemado, corregir palabras | L | `media/{speech,transcripts,captiontrack,captionpaint}.*`, `app/captioncontroller.cpp`, `mcp/mcpspeech.cpp` |
| H. Medios y Magic | carpetas enlazadas, AgentConnect + Magic Local (analisis, notas, `look_at_media`, `download_media` y cortar silencios: **HECHO batch H**) | L | `media/analyze.*`, `mcp/mcpmedia.cpp` |
| I. Export | **HECHO (batch I)** salvo HDR y FCPXML | M-L | `ExportSheet.qml`, `exporter.*` |
| J. GPU | QRhi/shaders para FX, transiciones, 3D; RAM preview | L | fase 4 pendiente |
| K. 3D modelos | render de .obj/.glb/.usdz, extrusion, primitivas, DoF, sombras | L | `layer3d.h`, `renderer.cpp` |
| L. Ajustes | Shortcuts **HECHO (batch L)**; faltan Magic/AI apps, Updates, toggle FCPXML y auto-guardado del propio proyecto | M | `SettingsDialog.qml` |

## Inventario por area

### 1. Inspector (secciones)

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Inspector | Sequence: Frame (preset menu + W x H) | HAS (batch A, `setSequence` deshacible) | `app/qml/InspectorPanel.qml:296-312` | M | M |
| Inspector | Sequence: Frame rate (menu de fps) | HAS (batch A, mismas 11 tasas que Mac) | `InspectorPanel.qml:313-329` | S | M |
| Inspector | Sequence: Dynamic range SDR (Rec.709) / HDR (HLG) | MISSING (render lo avisa como SDR; MCP `hdr` no aplicado) | `media/renderer.cpp` (unsupportedFeatures), `mcp/mcpedit.cpp:1442` | L | M |
| Inspector | Sequence: Camera (On, X/Y/Depth, FOV, DoF focus/aperture) y Light (On, X/Y/Depth, intensidad, ambient, specular, shininess) como controles de secuencia | PARTIAL: interruptores On reales (batch A, deshacibles, el renderer los lee) + botones "Add Animatable ..."; X/Y/Depth/FOV/DoF e intensidad HECHOS (lote AC, 2026-12-28) | `InspectorPanel.qml:330-347` | S | L |
| Inspector | Sequence: Motion blur master | HAS | `InspectorPanel.qml:348-381`, `setSequenceMotionBlur` | - | - |
| Inspector | Cabecera de seccion con menu (copiar/pegar/reset/quitar seccion) y ojo on/off | HAS (batch AA, 2026-12-28, probado en Mac con Qt; falta compilar en el PC): menu ⋯ con Copy/Paste/Reset en 10 secciones, sobre todos los clips elegidos; y (lote AB) en Text, Animate, Outline, Shadow, posicion del titulo y Vector Masks | `InspectorPanel.qml` (Section), `EditSession::pasteSection` | S | M |
| Inspector | Texto: contenido, fuente (lista), Regular/Bold, tamano, color | HAS | `InspectorPanel.qml:417-500` (Font, Weight, Size, Color) | - | - |
| Inspector | Texto: Outline (color/ancho), Shadow (opacidad/blur/distancia) | HAS | `InspectorPanel.qml:557-588` | - | - |
| Inspector | Texto: Animate (6 presets, unidades, duracion/stagger/distancia) | HAS | `InspectorPanel.qml:506-556`, `media/textanimation.h` | - | - |
| Inspector | Texto: posicion X/Y propia del titulo + selector de color libre | PARTIAL: color con 5 muestras fijas en solidos; titulo sin caja en visor | `InspectorPanel.qml:600-617`, `docs` visor | S | M |
| Inspector | Solid: color con selector (Color Panel) | HAS | `InspectorPanel.qml:589-618` (`pickColor`) | - | - |
| Inspector | Shape: tipo, ancho/alto, esquinas, puntos, radio interior, contorno y color | HAS (batch C; un gesto = un paso de deshacer; `tst_batchc`, selftest) | `InspectorPanel.qml` seccion Shape | - | - |
| Inspector | Particles: Sprite, Rate, Life, Speed, Direction, Spread, Gravity, Size/End size, Origin X/Y, Line width, Seed, Fade/End colour, Start filled | HAS (batch C; `tst_batchc`, selftest) | `InspectorPanel.qml` seccion Particles, `EditSession::setParticles` | - | - |
| Inspector | Playback: Volume, Speed | HAS | `InspectorPanel.qml:620-632` | - | - |
| Inspector | Speed ramp con grafico de 4 puntos | HAS | `InspectorPanel.qml:633-796` | - | - |
| Inspector | Voice Isolation (Amount, voz/polish) | MISSING (batch F: omitido; lo enlazado de FFmpeg no incluye avfilter ni hay modelo de separacion) | `media/renderer.cpp` (add "Voice isolation") | L | M |
| Inspector | Transform: Scale, Position X/Y, Rotation, Opacity, Blend mode (17) | HAS | `InspectorPanel.qml:798-841`, `media/blend.h` | - | - |
| Inspector | Transform: Anchor 2D | HAS (2026-12-16): Inspector, `set_transform`, `motion_anchor` | `InspectorPanel.qml`, `EditSession::moveAnchor` | - | - |
| Inspector | Transform: botones Frame / Safe 80% / alinear (6 iconos) | HAS (2026-12-19): botones Left/Center H/Right + Top/Center V/Bottom/Center in Frame + Distribute H/V y conmutador Frame/Safe 80% en la seccion Transform (`alignSelection`/`distributeSelection`) | `InspectorPanel.qml` | S | L |
| Inspector | Transform: Zoom move (graph In/Out/InOut) y X/Y axis move (graphs) | HAS (batch AA, 2026-12-28, probado en Mac con Qt; falta compilar en el PC) | `MoveGraph.qml`, `core/motionmove.h`, `mcp/mcpedit.cpp` (setMoves) | M | M |
| Inspector | 3D Layer (Position Z, Rot X/Y, Anchor Z), enable | HAS | `InspectorPanel.qml:842-893` | - | - |
| Inspector | Camera 3D (One/Two-Node, FOV, posicion, target, rotacion) | HAS | `InspectorPanel.qml:894-937` | - | - |
| Inspector | Camera: Depth of Field (focus, aperture) y Point of Interest animable | HAS (2026-12-19): DoF RENDERIZA en el compositor CPU (campo `circleOfConfusion` de Mac) y la seccion Camera tiene Depth of Field On/Off, Focus on POI, Focus Distance, Aperture y Blur; `cam.dofFocus`/`cam.dofAperture` animables (MCP y timeline) | `media/layer3d.h`, `media/renderer.cpp`, `InspectorPanel.qml` | L | M |
| Inspector | Light 3D (type, intensity, posicion) | HAS (2026-12-19): seccion completa — Type, Intensity, Position, Ambient, Specular, Shininess, Cone Angle/Feather (spot), Target X/Y/Z (spot/parallel), Falloff (None/Smooth/Inverse Square) + Radius/Distance, Shadows (Casts + Shadow Darkness); las sombras se dibujan (lote AB, `media/shadow3d`; oscuridad 0-100 %, 85 por defecto) y el color de luz queda en el JSON (`light.color`) | `InspectorPanel.qml`, `editsession.cpp setLight` | M | M |
| Inspector | Matte (None / capa + modo alpha/luma/invertidos) | HAS | `InspectorPanel.qml:976-1017` | - | - |
| Inspector | Parent (pick-whip como combo) | HAS (combo; sin pick-whip arrastrable) | `InspectorPanel.qml:1018-1050` | - | - |
| Inspector | Motion blur por capa (Shutter angle/phase/samples) | HAS | `InspectorPanel.qml:1051-1111` | - | - |
| Inspector | Vector Masks: formas, modo, feather, expansion, opacidad, invert | HAS | `InspectorPanel.qml:1112-1190` | - | - |
| Inspector | Mask strokes (width, cap, trim, dash, taper, miter, wave) + color libre | HAS | `InspectorPanel.qml:1218-1312` | - | - |
| Inspector | Mask rectangular legacy (x/y/w/h/rotacion/feather/corners/shadow) | HAS | `InspectorPanel.qml:1548-1590`, `core/adjustments.h` | - | - |
| Inspector | Effects: stack con enable, reorder, remove, parametros animables | HAS | `InspectorPanel.qml:1343-1409` | - | - |
| Inspector | Stylize: Vignette, Grain, Aberration, Pixelate, Glitch, Mirror | HAS | `InspectorPanel.qml:1410-1430` | - | - |
| Inspector | Color: Exposure, Contrast, Saturate, Temp, Tint (animables) | HAS | `InspectorPanel.qml:1431-1468` | - | - |
| Inspector | Color: 3 ruedas Shadows/Midtones/Highlights (rueda grafica + nivel) | HAS (batch C: arrastrar, doble clic neutral, un paso de deshacer; el nivel es un valor arrastrable) | `InspectorPanel.qml` (`ColorWheel`) | - | - |
| Inspector | Color: AI Color Match (a otro clip o imagen) | HAS (2026-12-16): MCP `color_match`, como en Mac | `media/colormatch.cpp` | - | - |
| Inspector | Color: Look (15) + Load .cube + Intensity | HAS | `InspectorPanel.qml:1435-1448`, `media/looks.cpp` | - | - |
| Inspector | Hue/Saturation (7 rangos) | HAS | `InspectorPanel.qml:1489-1512` | - | - |
| Inspector | Levels (black/mid/white) + histograma | HAS (batch AA, 2026-12-28, probado en Mac con Qt; falta compilar en el PC); sin histograma en precomps | `LevelsHistogram.qml`, `media/thumbnail.cpp` | S | L |
| Inspector | Green Screen (Chroma Key) | HAS | `InspectorPanel.qml:1531-1547` | - | - |
| Inspector | Drop Shadow | HAS | `InspectorPanel.qml:1589-1618` | - | - |
| Inspector | Transitions (42 kinds, longitud) + Fade in/out con curva | HAS | `InspectorPanel.qml:1619-1690` | - | - |
| Inspector | Track (point/planar tracking: target, run, apply, stabilize, remove) | PARTIAL (batch C+D): seccion Track, medicion en hilo aparte, Stabilize / Attach / Remove deshacibles; target arrastrable en el visor y anclado al fotograma del playhead; **falta** porcentaje de progreso y cancelar | `InspectorPanel.qml`, `ViewerLayerControls.qml`, `ProjectController::runTracking/dragTrackTarget`, `tracking::measureClip` | S | L |
| Inspector | Keyframe: rombo set/remove, flechas prev/next, menu de curva (9 easings), borrar todas | HAS (menu Easing; bezier sin manijas, igual que Mac) | `InspectorPanel.qml:128-200`, `stepKey/setKeyEase` | - | - |
| Inspector | Pre-composition: boton "Open Pre-comp" | HAS (2026-12-19): seccion Pre-composition con boton Open Pre-comp (`openComposition(precompId)`); `precompId` va en el mapa de seleccion | `InspectorPanel.qml`, `projectcontroller.cpp` | S | L |
| Inspector | Null Object: texto/explicacion + parent column | PARTIAL: se crea, parent por combo | `Main.qml` New 3D Null | S | L |
| Inspector | Caption: palabras (editar/borrar) y Style (Size, Position, colores, resaltado, contorno) | HAS (lista de todas las captions; Mac muestra la seleccionada) | `InspectorPanel.qml` | - | - |
| Inspector | Info del clip / Sequence info (panel Info) | HAS | `DockArea.qml:80-110` | - | - |

### 2. Effects (59 FX), Looks y Stylize

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Effects | 59 FX (47 `FXLibrary` + 12 Deathcore): mismos `kind` | HAS (CPU) | `core/fxcatalog.cpp:7-65`, `media/fx*.cpp` | - | - |
| Effects | Aplicar FX por doble clic | HAS | `ToolPanel.qml` (`applyEffect`) | - | - |
| Effects | Aplicar FX arrastrando desde el panel al clip/timeline | HAS (batch E: tambien looks, transiciones, Adjust y animaciones de texto, al clip o al Inspector; un paso de deshacer) | `ToolPanel.qml`, `TimelinePanel.qml`, `ProjectController::dropEffect` | - | - |
| Effects | Miniaturas / vista galeria / grupo Adjust | PARTIAL (batch E: miniaturas de FX y Looks y grupo Adjust sin Blend, que ya esta siempre en el Inspector; **falta** vista galeria) | `ToolPanel.qml`, `thumbnailprovider.h` | S | L |
| Effects | Grupos Blur&Sharpen, Light&Glow, Distort, Retro, Stylize, Color, Looks | HAS (lista por texto) | `ToolPanel.qml` | - | - |
| Effects | Presets Stylize (Mirror, Vignette...) de un clic | PARTIAL (batch AA): los 6 del Mac en Inspector > Stylize; no en el panel Effects | `InspectorPanel.qml`, `ProjectController::setStylizePreset` | S | L |
| Effects | Looks integrados + Deathcore (15) | HAS | `media/looks.cpp` | - | - |
| Effects | Blend modes (17) | HAS | `media/blend.h` | - | - |
| Effects | FX en tiempo real (GPU) | MISSING (CPU; lento a 4K) | `media/renderer.cpp`, doc fase 4 | L | H |
| Effects | Upscaler (MetalFX) al exportar mas grande que la fuente | MISSING | sin hits "upscal" | L | L |

### 3. Transitions

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Transitions | 42 transiciones (`TransitionKind`) | HAS (UI lista 42, compositor las dibuja) | `InspectorPanel.qml:1624-1626`, `media/transitions.cpp` | - | - |
| Transitions | Add Dissolve en playhead (Ctrl+D) | HAS | `Main.qml:660` | - | - |
| Transitions | Transicion In/Out por clip + longitud | HAS | `InspectorPanel.qml:1619-1650`, `setTransitionKind/Duration` | - | - |
| Transitions | Arrastrar el borde de la transicion en el timeline | HAS (batch B: 0.1-5 s, un paso de deshacer, el dip crece a ambos lados) | `TimelinePanel.qml` (`transitionMark`), `EditSession::transitionSpan` | - | - |
| Transitions | Aplicar desde el panel por drag | HAS (batch E) | ver Effects | - | - |
| Transitions | Menu contextual Transition In/Out (por clip) | HAS (lote AC, 2026-12-28): los dos submenus con las 42 transiciones | `TimelinePanel.qml` (TransitionMenu), `ProjectController::transitionEnds` | S | L |

### 4. Text / Shapes / Particles / Color panels

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Text | Add Text (Ctrl+T), Add Solid | HAS | `Main.qml` Clip menu | - | - |
| Text | 6 animaciones de titulo | HAS | `ToolPanel.qml`, `core/editsession.cpp` | - | - |
| Text | Titulo arrastrable en el visor (mueve text.x/y) | HAS (batch D: arrastrar en el visor con el titulo seleccionado, un paso de deshacer) | `ViewerLayerControls.qml` | - | - |
| Text | Lista de fuentes con vista previa (FontPicker) | HAS (lote AC): cada nombre en su letra; sin buscador | `InspectorPanel.qml` (fontFamily) | S | L |
| Shapes | 7 presets (Rect, Rounded, Ellipse, Triangle, Polygon, Star, Line) | HAS | `Main.qml` Add Shape, `renderer.cpp shapeImage` | - | - |
| Shapes | Editar shape (controles) | HAS (batch C) | ver Inspector | - | - |
| Particles | 6 presets de emisor | HAS | `media/particles.cpp`, `Main.qml` Add Particles | - | - |
| Particles | Editar emisor (sliders del spec) | HAS (batch C) | ver Inspector | - | - |
| Color panel | Busqueda de Color/Looks en el dock | HAS | `ToolPanel.qml:28` | - | - |

### 5. Color / grade

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Color | Grade basico, Hue/Sat, Levels, Chroma | HAS | `core/adjustments.h`, `media/fxcolor.cpp`, `levels.*` | - | - |
| Color | Ruedas de color graficas | HAS (batch C) | `InspectorPanel.qml` | - | - |
| Color | Copy/Paste Grade | HAS | `Main.qml:735-736` | - | - |
| Color | AI Color Match | HAS (2026-12-16) | `media/colormatch.cpp` | - | - |
| Color | SourceColor: HDR/Log a Rec.709 (cubos de color por tipo de archivo) | MISSING | sin hits | L | M |
| Color | Exposicion `2^EV` (paridad numerica) | HAS (formula identica a `GradeRecipe.apply`, revisada en codigo 2026-12-28; con keyframes el Mac suma filtros Core Image sobre el cubo y Windows sustituye la base) | `media/renderer.cpp` (Grade) | - | - |
| Color | Scopes (waveform/vector) | MISSING en ambas (no hay en Mac tampoco; solo histograma de Levels) | - | - | L |

### 6. Keyframes / curves

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Keyframes | Rombos U/P/S/R/T por propiedad en Inspector | HAS | `InspectorPanel.qml:128-200`, `toggleKey` | - | - |
| Keyframes | Keyframes de color, FX params, stylize, vmask | HAS | `renderer.cpp` (keys soportadas), `tst_fx` | - | - |
| Keyframes | Flechas anterior/siguiente keyframe | HAS | `stepKey` | - | - |
| Keyframes | 9 curvas (Linear, Ease, Hold, Back, Elastic, Bounce, Bezier) | HAS | `InspectorPanel.qml:17-18` | - | - |
| Keyframes | Arrastrar keyframes en el timeline | HAS | `TimelinePanel.qml:850` (`moveClipKeys`) | - | - |
| Keyframes | Reveal Keyframed / Position / Scale / Rotation / Opacity (U P S R T) con filas en el timeline | HAS (2026-12-16); **falta** menu de curvas por clave en la fila | `TimelinePanel.qml`, `ProjectController::propRows` | - | - |
| Keyframes | Prev/Next Keyframe en la cabecera de capa del timeline | HAS (2026-12-19): flechas ◀ ◆ ▶ en las sub-filas de propiedades del timeline (`propPrevKey_`/`propNextKey_` → `ProjectController::stepPropKey(clip, key, ±1)`, con `hasPrevious`/`hasNext` en `propAt`; el Inspector ya las tenía) | TimelinePanel.qml, projectcontroller.cpp | S | L |
| Keyframes | Graficas de velocidad/valor | MISSING en ambas (Mac solo ZoomGraph/AxisGraph/SpeedRamp) | - | - | L |

### 7. Timeline editing

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Timeline | Mover/recortar clips, split, Cut tool, snap, Ctrl/Shift seleccionar | HAS | `TimelinePanel.qml:840-930` | - | - |
| Timeline | Marquee (seleccion por caja) | HAS (batch B: incluye enlazados, salta pistas bloqueadas, Shift/Ctrl suma) | `TimelinePanel.qml`, `selectClips` | - | - |
| Timeline | Asas de fundido arrastrables en el clip | HAS (batch B: como Mac, solo en clips que ya tienen fundido; un paso de deshacer) | `TimelinePanel.qml` | - | - |
| Timeline | Linea de ganancia (rubber band) en clips de audio | HAS (batch B: arrastrar -60..+12 dB, doble clic 0 dB) | `TimelinePanel.qml`, `dragValue` | - | - |
| Timeline | Copiar / Cortar / Pegar clips (Ctrl+C/X/V) | HAS (batch A: pega en el playhead, offsets relativos, misma pista, un paso de deshacer, pistas bloqueadas respetadas) | `Main.qml:974-975` solo Shift+C/V; Edit menu sin Cut/Copy/Paste; sin invokable | M | H |
| Timeline | Duplicate (Ctrl+Shift+D) | HAS | `duplicateSelection` | - | - |
| Timeline | Delete / Ripple Delete / Ripple Trim Start-End / Close All Gaps | HAS | `Main.qml:741-745` | - | - |
| Timeline | Borrar un hueco concreto (Delete Gap) | HAS (menu del carril, 2026-12-16) | `TimelinePanel.qml` laneMenu | - | - |
| Timeline | Sticky Edges (el vecino sigue al retime) | PARTIAL (batch B: en el trim, `EditSession::trimSticky`; Mac tambien lo aplica a otras operaciones como pegar/insertar, Windows no) | `tst_gestures.cpp`, selftest | S | L |
| Timeline | Filmstrips (miniaturas en el clip) | HAS (batch B: solo mosaicos visibles, `image://skim`; chip Strip) | `TimelinePanel.qml` | - | - |
| Timeline | Waveform en clips de audio | HAS | `TimelinePanel.qml:739`, `WaveformProvider` | - | - |
| Timeline | Skimming (K) y Snapping (N) | HAS | `Main.qml` View | - | - |
| Timeline | Zoom in/out/fit (x1.4) | HAS | `Main.qml` View | - | - |
| Timeline | In/Out, Clear In/Out, marcadores (Add/Clear All) | HAS | `Main.qml` Mark | - | - |
| Timeline | Marcador: panel (renombrar, mover por drag) | HAS (batch A: panel con nombre, 6 colores, lista, saltar, borrar; arrastrar la bandera mueve; Mark > Markers...) | `TimelinePanel.qml:485-507`, sin `renameMarker` | S | M |
| Timeline | Tracks: add/delete V/A, rename, mute/solo/lock/hide (iconos ojo/candado y filas "+ Video"/"+ Audio" como Mac, batch A) | HAS | `TimelinePanel.qml` menus | - | - |
| Timeline | Track: blend mode (columna MODE), parent (PARENT), switches 3D/MB/SW | HAS | `TimelinePanel.qml` cabeceras | - | - |
| Timeline | Track: nivel (volumen de pista) con deslizador | HAS: `trackGain_` ScrubValue en la cabecera de pista de audio (-60..+12 dB, un undo) + `LevelMeter`; `setTrackGain` en controller y sesión, MCP `set_track gain_db` | TimelinePanel.qml | S | M |
| Timeline | Duck Under otra pista | HAS | `TimelinePanel.qml` ("Duck Under","Down") | - | - |
| Timeline | Captions track | PARTIAL: carril con click para ir; editar/ocultar/borrar en Inspector; sin seleccion ni Delete en el carril | `TimelinePanel.qml` | S | M |
| Timeline | Composition tabs: +, Back to Main, badge WxH fps; rename/delete | HAS | `TimelinePanel.qml:77-207` | - | - |
| Timeline | Pre-compose / New Composition / abrir precomp | HAS | `Main.qml`, `projectcontroller.h` | - | - |
| Timeline | Freeze Frame, Reverse, Detach Audio, Even Out Levels | HAS | `Main.qml` Clip | - | - |
| Timeline | Copy/Paste Properties; Match Sequence to Clip; Reveal in Media | HAS | `Main.qml:733-740` | - | - |
| Timeline | Chips Cam/Light/Null, Pen, Select/Cut, T Text, Solid | HAS | `TimelinePanel.qml` toolbar | - | - |
| Timeline | Soltar efecto arrastrado desde el panel | HAS (batch E: resalta el clip que lo acepta) | ver Effects | - | - |
| Timeline | Soltar medios con vista previa de borde (drop outline) | HAS (2026-12-19): al arrastrar un item de la biblioteca (`moga/asset`) el timeline pinta el contorno donde caeria (fila bajo el puntero, inicio por el tiempo del puntero y duracion del medio o 5 s), como los ghosts de Mac TimelineCanvas (`dropOutline`, `onPositionChanged`/`onExited` del DropArea) | `TimelinePanel.qml` | S | L |
| Timeline | Previsualizar el fotograma al arrastrar un borde | no verificado | - | S | L |
| Timeline | Undo/Redo con nombre ("Undo Split") | HAS (2026-12-16) | `Main.qml` menu Edit | - | - |

### 8. Viewer tools

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Viewer | Transport (play, frame, edit, loop, fullscreen), timecode | HAS | `CompositionPanel.qml` | - | - |
| Viewer | Zoom Fit/25/50/100/200 | HAS | `CompositionPanel.qml:461-466` | - | - |
| Viewer | Tablero de transparencia | HAS | `CompositionPanel.qml:17,412` | - | - |
| Viewer | Safe margins (Action/Title, Social, tercios, mira) | HAS | `SafeMarginsOverlay.qml` | - | - |
| Viewer | Resolucion de preview (calidad) | HAS | `CompositionPanel.qml`, Settings | - | - |
| Viewer | Caja del clip (mover/escalar/girar) | HAS (ampliacion Windows) | `ViewerLayerControls.qml` | - | - |
| Viewer | Gizmo de ejes X/Y/Z para 3D | HAS (batch D: X/Y en capas y titulos, Z en capas 3D y luces; la camara no lleva gizmo en Active Camera, como Mac) | `ViewerGizmo.qml`, `FrameRenderer::gizmo` | - | - |
| Viewer | Arrastrar titulos (text.x/y) | HAS (batch D) | ver Text | - | - |
| Viewer | Pen tool (Bezier) con tangentes | HAS | `PenOverlay.qml`, `core/pentool.*` | - | - |
| Viewer | Mascaras rect/elipse con handles | HAS (ampliacion Windows) | `MaskBoxOverlay.qml` | - | - |
| Viewer | Target de tracking / handles de planar | HAS (batch D: target de punto arrastrable; Mac tampoco tiene handles de planar en el visor) | `ViewerLayerControls.qml` | - | - |
| Viewer | 3D viewport: Active Cam, Orbit, Top/Front/Left/Right, Reset Orbit | HAS (2026-12-19, **solo preview**; la exportacion usa la camara de la composicion): camara de inspeccion `l3d::inspectionCamera` (Mac Viewport3DState: yaw -28, pitch 18, dist 1400, pan) en `renderer.cpp` (`cameraFor`), estado en `ProjectController` (`view3D`, `setView3D/orbit3D/pan3D/dolly3D/resetOrbit3D`), `Player::setInspection` invalida la cache del preview; menu «3D» en el visor (`CompositionPanel.qml`), arrastre=orbit, Shift+arrastre/boton medio=pan, rueda=dolly; MCP `get_ui.viewport_3d_view` + `set_ui.viewport_3d_view/reset_3d_viewport`; `tst_layer3d inspectionCamera` | `media/layer3d.h`, `media/renderer.cpp`, `app/player.*`, `app/projectcontroller.*`, `qml/CompositionPanel.qml`, `mcp/mcpedit.cpp`, `mcp/mcpread.cpp` | L | M |
| Viewer | HUD de camara 3D | HAS (2026-12-19): HUD sobre el visor con el nombre de la vista (Custom View (Orbit)/Front/Top/Left/Right), pistas de gesto y boton «Active Cam» (`view3dHud`, `CompositionPanel.qml`) | `qml/CompositionPanel.qml` | S | L |
| Viewer | Medidor de nivel de salida (L/R) | HAS (batch F: pico real de la mezcla) | `LevelMeter.qml`, `mixer.cpp` | - | - |
| Viewer | Menu "+" de camara/luz 3D con presets de lente | PARTIAL: menu Clip con presets; no en el visor | `Main.qml` New 3D Camera | S | L |
| Viewer | Aviso de funciones no soportadas | HAS (extra de Windows) | `CompositionPanel.qml` ("This project uses features...") | - | - |
| Viewer | Source Monitor (Mark In/Out, insertar rango) | HAS | `SourceMonitor.qml`, `insertAssetRange` | - | - |
| Viewer | Dual monitor (Program + Source) | HAS | `DockArea.qml` "Dual" | - | - |
| Viewer | Fullscreen viewer (F) | HAS | `Main.qml` | - | - |
| Viewer | RAM preview / Disk cache de fotogramas compuestos | HAS (16-12-2026, 1bfa923): cache LRU en RAM del visor + desbordamiento a disco por generacion (1 GiB / 4096 cuadros / reserva 10 GiB), precarga hasta 2 s por delante en reposo; `previewCache` en `get_ui` | `app/player.h`, `app/player.cpp` | L | M |

### 9. Audio

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Audio | Mezcla, volumen (dB), fades con curva, ducking | HAS | `media/mixer.cpp`, `tst_duck.cpp` | - | - |
| Audio | Pitch por velocidad (granular, ~1.5 st de desvio) | PARTIAL | `media/pitchshift.h`, doc reservas | M | L |
| Audio | Even Out Levels | HAS (medicion 50 ms) | `evenOutLevels` | - | - |
| Audio | Loudness BS.1770 al exportar (-14/-16/-23) | HAS (pico de muestra, no true-peak) | `media/loudness.cpp` | S | L |
| Audio | True peak limiter | HAS (ya existia: `PeakLimiter`/`TruePeakDetector` en `media/loudness`, export con objetivo LUFS; fila corregida 2026-12-28) | `media/loudness.*`, `media/exporter.cpp` | - | - |
| Audio | Medidores de pista y salida (Meters.swift) | HAS (batch F: pico L/R de la mezcla real; en pista se muestra el mayor) | `mixer.cpp`, `player.cpp`, `LevelMeter.qml` | - | - |
| Audio | Audio Scrubbing (sonar al arrastrar el playhead) | HAS (batch F: rafaga de 80 ms de la mezcla; Shift+S, chip Audio, menu View) | `player.cpp` (`AudioWorker::scrub`) | - | - |
| Audio | Voice Isolation / AudioEnhancer (3 stems) | MISSING | `renderer.cpp` aviso | L | M |
| Audio | Waveform del clip | HAS | `thumbnail`/`WaveformProvider` | - | - |
| Audio | Detach Audio | HAS | `detachAudio` | - | - |
| Audio | Export solo audio WAV / M4A / FLAC | HAS | `ExportSheet.qml`, `tst_export` | - | - |
| Audio | Export MP3 | HAS (batch I: libmp3lame del FFmpeg LGPL; verificado leyendo el archivo) | `media/exporter.cpp`, `tst_export` | - | - |

### 10. Export formats / sheet

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Export | MP4 H.264 / HEVC / AV1 | HAS (batch I: HEVC = NVENC/AMF/QSV/MediaFoundation o libkvazaar; kvazaar solo tamanos multiplos de 8. AV1 = SVT-AV1/libaom) | `media/exporter.cpp`, menu Codec | - | - |
| Export | MOV ProRes 422 HQ / 422 / LT / Proxy / 4444 / 4444 XQ | HAS (batch I) | menu Codec | - | - |
| Export | MOV DNxHR HQX/HQ/SQ, CineForm, Ut Video, QT Animation, FFV1, H.264, HEVC | HAS (batch I; DNxHR exige 256x120 o mas) | menu Codec | - | - |
| Export | HEVC con alfa | MISSING (ningun codificador HEVC enlazado escribe alfa) | - | L | L |
| Export | VP9 en MKV/WebM, AV1 en MKV/WebM, HEVC en MKV | HAS (batch I) | menu Codec | - | - |
| Export | MKV H.264 / FFV1 (+ alfa) | HAS | `ExportSheet.qml` | - | - |
| Export | WebM VP9 (+ alfa) | HAS | `ExportSheet.qml:34-35` | - | - |
| Export | GIF / APNG / PNG sequence (+ alfa) | HAS | `ExportSheet.qml:36-39` | - | - |
| Export | OpenEXR sequence (+ alfa) | HAS (batch I: valores sRGB en coma flotante, como el paso por FFmpeg del Mac) | `media/exporter.cpp` | - | - |
| Export | FCPXML (Final Cut/Resolve) | HAS (2026-12-16): File > Export FCPXML y MCP `export`; sin probar en Final Cut/Resolve | `core/fcpxml.cpp` | - | - |
| Export | Resolucion 4K/1440/1080/720, rango In-Out, calidad High/Web, audio on/off, loudness | HAS | `ExportSheet.qml:49-60` | - | - |
| Export | Shape: Sequence / Vertical 9:16 / Square / Portrait 4:5 (recorte + reframe) | HAS (batch I: arrastrar la ventana en la vista previa; MCP `shape`, `reframe_x/y`; recorta la imagen ya compuesta, titulos y captions incluidos) | `ExportSheet.qml`, `exporter.cpp` | - | - |
| Export | Background: Transparent/Opaque como fila propia | HAS (batch I, en los codecs con alfa) | `ExportSheet.qml` | - | - |
| Export | HDR HLG (HEVC) | MISSING | `mcpedit.cpp:1442` | L | L |
| Export | Captions SRT sidecar | HAS (titulos y captions; ampliacion, Mac no exporta SRT) | `media/captions.*` | - | - |
| Export | Captions quemadas (CaptionRenderer) | HAS | `media/captionpaint.*` | - | - |
| Export | Preview en la hoja + resumen de tamano | HAS | `ExportSheet.qml` | - | - |
| Export | Progreso, cancelar, abrir al terminar | HAS | `cancelExport`, `ExportProgress` equivalente | - | - |
| Export | Export Lottie | HAS (alcance acotado) | `media/lottieexport.cpp` | - | - |
| Export | Package Project | HAS | `core/packager.cpp` | - | - |

### 11. Media / library

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Media | Importar archivos / drag-drop, miniaturas/lista, orden, busqueda | HAS | `ProjectPanel.qml:17-50` | - | - |
| Media | Hover-scrub de miniaturas (ScrubStrips) | HAS (pref) | `thumbnailprovider.h`, Settings | - | - |
| Media | Open in Source Monitor, Add to Timeline, Locate, Reload, Show in Explorer | HAS | `ProjectPanel.qml` | - | - |
| Media | Make Proxies / usar proxies | HAS | `media/proxy.cpp`, `makeProxies` | - | - |
| Media | Match Sequence to Clip | HAS | `matchSequenceTo` | - | - |
| Media | Carpetas enlazadas (link/sync/relink/reload/remove folder, arbol) | HAS (16-12-2026, 1bfa923 + 2026-12-19): Archivo y Media vinculan carpetas (`linkFolder`/`linkedFolders`), filtro por vínculo, recarga/relocalización/unlink sin borrar medios; MCP acepta carpetas; **arbol anidado**: `mediaSubfolders(root)` ({rel,name,depth,count} desde la biblioteca, prefijos acumulados) en el menu de carpetas de ProjectPanel (indentado, filtro por subcarpeta y sus descendientes via `subfolder` en media); **seguimiento automatico**: `QFileSystemWatcher` sobre cada vínculo y sus subcarpetas (tope 512 dirs), debounce 300 ms, `reloadFolder` al cambiar en disco; re-escaneo tras recarga para pisar subcarpetas nuevas (Mac MediaTree/syncFolders) | app/projectcontroller.{h,cpp}, qml/ProjectPanel.qml | M | M |
| Media | Analisis (beats, mejores momentos, caras), SceneTags, busqueda | PARTIAL (batch H): `analyze_media` mide momentos y beats; sin caras, estetica, SceneTags ni busqueda | `media/analyze.cpp` | L | M |
| Media | Notas por medio | HAS (batch H): `note_media` + `notes` en `list_media`, guardadas en el proyecto (Mac: en disco por archivo; Mac descarta la clave al regrabar) | `mcp/mcpmedia.cpp` | - | - |
| Media | Frame grid (`look_at_media`/ContactSheet) | HAS (batch H) | `media/analyze.cpp` | - | - |
| Media | Descarga de medios (`download_media`) | HAS (batch H): solo https, 200 MB, solo audio, Sources.txt; rechaza hosts locales literales (no resuelve DNS) | `mcp/mcpdownload.cpp` | - | - |
| Media | Medios prometidos (Photos, Mail) -> copia en "From Photos" | n/a Windows | - | - | - |
| Media | 3D models (.obj .glb .gltf .usdz .dae .stl): importar | PARTIAL (2026-12-19): `.moga3d`, `.obj`, `.stl` (binario/ASCII), `.glb` y `.gltf` (buffers `.bin` junto al fichero o `data:` URI, `buildGltf` comun) SE DIBUJAN (`primitives::parseModel` + z-buffer); todos normalizados a extension 2.0 (Mac `normalize`) con flip Y-up→Y-down; `.dae` se dibuja (lote AB, `parseDae`); `.usdz` tambien (lote AC, `media/usd`, capas binarias; las `.usda` de texto no); glb/gltf sin transforms de nodo ni texturas | `media/primitives.{h,cpp}`, `renderer.cpp`, `app/projectcontroller.cpp` | L | M |
| Media | Extrusion 3D de shapes/logos (Silhouette) | HAS (2026-12-19, capas de imagen como en Mac `case .image`): `primitives::outline()` traza el contorno del alfa (loops cerrados, huecos incluidos, tramos rectos comprimidos, sin Vision) y `renderer.cpp extrudeWalls()` empuja el contorno `extrusionDepth` px hacia atras con color medio x0.72 y luces de la escena (`shadeAt`); la imagen queda en la cara frontal. `extrusion_depth` y `mat_*` se aceptan y guardan en `layer3D` (Inspector > 3D Layer > Extrusion y `set_transform`) y los `mat_*` ya SOMBREAN las paredes (ver 3D: PBR) | `media/primitives.{h,cpp}`, `media/renderer.cpp`, `core/editsession.cpp`, `mcp/mcpedit.cpp`, `InspectorPanel.qml` | L | M |
| Media | Primitivas 3D (`add_primitive`) | HAS (2026-12-19): MCP `add_primitive` (cube/sphere/cylinder/cone/torus/capsule/pyramid, color hex, start/duration/track/add_to_timeline) escribe `%APPDATA%/MogaVideoEdit/Primitives/<shape>-<HEX>.moga3d`, lo importa como `model3D` y lo pone en el timeline con `is_3d`; se dibuja en el compositor CPU (`primitives::rasterize`: z-buffer, sombreado plano por cara con las luces de la escena, unidad h/4 como Mac); `tst_layer3d primitiveMesh`; `tst_mcp unsupportedAnswersClearly` exige la lista de no soportadas VACIA | `media/primitives.{h,cpp}`, `mcp/mcpedit.cpp`, `app/projectcontroller.cpp` | L | L |
| Media | Reconectar medios faltantes (relink) | HAS | `relinkAsset` | - | - |

### 12. Captions / transcribe

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Captions | Transcribe (whisper.cpp), cache en disco | PARTIAL: bajo demanda, no al importar | `media/speech.*` | S | M |
| Captions | Add Captions / caption track / editar palabras / estilo | HAS (menu Clip, Inspector) | `app/captioncontroller.cpp` | - | - |
| Captions | Karaoke (palabra activa resaltada) en render | HAS | `media/captionpaint.cpp` | - | - |
| Captions | Speech language (Settings): Automatico/es/en y modelo | HAS | `SettingsDialog.qml` | - | - |
| Captions | Export SRT | HAS | `exportCaptions` | - | - |
| Captions | Buscar por lo dicho (`search_media`) | PARTIAL: `said` si; `shows` solo nombres y notas (sin etiquetado de imagen) | `mcp/mcpspeech.cpp` | L | M |

### 13. Tracking

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Tracking | Point tracking (target + run + apply a otros clips + stabilize) | HAS (batch C+D: UI en Inspector y target en el visor; falta progreso/cancelar) | `media/trackrun.cpp`, `InspectorPanel.qml` | S | L |
| Tracking | Planar tracking + corner pin | PARTIAL: "Analyze camera" en Inspector (batch C); sin corner pin ni deteccion de cortes | `planar_tracker.*` | M | M |
| Tracking | Camera analysis (`analyze_camera`, apply/remove camera track) | HAS (batch C: Analyze / Stabilize / Attach / Remove) | `InspectorPanel.qml` seccion Track | - | - |

### 14. 3D

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| 3D | Capas 3D (Z, rot X/Y/Z), camara One/Two-Node, luces point/spot/dir/ambient | HAS (CPU, homografia) | `media/layer3d.h`, `InspectorPanel.qml:842-975` | - | - |
| 3D | Camara/luz como capas animables, Null 3D | HAS | `Main.qml` | - | - |
| 3D | Parent de camara/luz en cadena | HAS (lote AB) | `renderer.cpp` (parentWorld) | M | L |
| 3D | Recorte en el plano de camara | HAS (lote AB) | `renderer.cpp` (inFront), `primitives.cpp` | M | L |
| 3D | Sombras, DoF, bloom/AO, PBR | PARTIAL (2026-12-28): **sombras HECHAS** (mapa por luz spot/directional, recorte por alfa, `media/shadow3d`, lote AB); **DoF HECHO** (formula Camera3D.circleOfConfusion, blur por capa en `renderer.cpp`, `tst_layer3d circleOfConfusion`); **PBR/materiales HECHOS** (`l3d::Material` + `materialOf`: `matAmbient/matDiffuse/matSpecular/matShininess` como multiplicadores y `matMetal/matRough` como PBR aproximado — difuso ×(1−metal), exponente 2/rough⁴−2, piso de entorno 0.35·metal, `acceptsLights` off = color plano — aplicado a planos 3D, primitivas, paredes extruidas y modelos; `tst_layer3d materialShading`); **sombras** solo existen en el renderer Metal de Mac (sin portar; siguen en `unsupportedFeatures`); **bloom y AO de camara HECHOS** (2026-12-19, aproximados en CPU: `applyBloom` umbral+blur+add sobre capas model3D con `bloom/bloomThreshold`; AO screen-space barato sobre el z-buffer con `ambientOcclusion`; `set_camera`, `setCamera` e Inspector) | `media/layer3d.h`, `media/primitives.cpp`, `media/renderer.cpp` | L | M |
| 3D | Modelos 3D (Metal/SceneKit/ModelIO) | PARTIAL (2026-12-19): `.moga3d`, `.obj`, `.stl`, `.glb` y `.gltf` dibujados en CPU (z-buffer, sombreado por cara, normalizados a 2.0 como Mac); `.dae` HECHO y nodos glTF aplicados (lote AB); `.usdz` HECHO (lote AC) | `media/primitives.{h,cpp}`, `media/renderer.cpp` | L | H |
| 3D | Vista 3D del visor (orbit/Top/Front/Left/Right) | HAS (2026-12-19): ver fila Viewer 3D viewport (preview only) | `media/layer3d.h`, `app/projectcontroller.cpp`, `qml/CompositionPanel.qml` | L | M |

### 15. Masks

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Masks | Mascara vectorial Bezier + Pen | HAS | `core/penpath.*`, `vectormask.cpp` | - | - |
| Masks | Modos (add/subtract/intersect...), feather, expansion, opacity, invert | HAS | `InspectorPanel.qml:1157-1187` | - | - |
| Masks | Stroke (cap, trim, dash, taper, wave, miter) | HAS | `InspectorPanel.qml:1278-1312` | - | - |
| Masks | Track mattes (alpha/luma +invert) | HAS | `InspectorPanel.qml:976-1017` | - | - |
| Masks | Mover mascara entera arrastrando (Pen apagado) | MISSING | doc Pen "limitaciones" | S | L |
| Masks | Handles para estrella/poligono | MISSING | doc maskbox | S | L |

### 16. Magic / AI

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Magic | Boton Magic + popover (Claude / ChatGPT / Antigravity / Local) | HAS (16-12-2026 boton + popover Local; **2026-12-19 pestañas Claude·ChatGPT·Antigravity con caja de prompt (placeholder de menciones), boton Ask/Stop y estado del agente**, parte B); sin AgentConnect de apps de escritorio, sin menu de Ideas ni Show | `Main.qml` popover (magicPopup), `app/magicagent.{h,cpp}` | L | H |
| Magic | Magic Local (AutoPlanner, LocalBrain, LocalImprover...) | PARTIAL (2026-12-18): AutoPlanner (corte nuevo, `media/autoplan.cpp`) + **LocalImprover** (mejorar un montaje ya cargado, `media/localimprove.cpp`, casos de test63 de Mac 1:1 en `tst_localimprover`); sin LocalBrain (lectura de peticiones), sin SceneTags, sin caras/estetica | `media/autoplan.cpp`, `media/localimprove.cpp` | L | M |
| Magic | Local: cortar pausas | PARTIAL (batch H): Clip > Cut Silences, por energia de audio (no oye palabras: musica cuenta como sonido), un solo undo | `media/analyze.cpp`, `app/projectcontroller.cpp` | - | - |
| Magic | Borrador MCP (`MCPDraft`), un solo undo por run | PARTIAL (2026-12-19): draft de un agente como `ProjectController` aislado (copia del `Document`, sin QML/autosave) con sus `Tools`; el servidor enruta `?draft=<token>` (`mcpserver.{h,cpp}`, router `DraftRoute`); refusals = notForDrafts/notInMagic del Mac + export/magic/switch_composition; al terminar se aplica en Main Comp con UN deshacer (`MagicAgent::applyDraft`, guardas revision/documentGeneration/composición/gesture/export como autoEdit); cancel/fallo/timeout descarta el borrador. STOP real por Job Object de Win32. **Sin verificar en PC (requiere claude/codex/agy instalados)**; sin MagicShow/cursores (viene en parte B) | `app/magicagent.{h,cpp}`, `mcp/mcpserver.{h,cpp}` | L | M |
| Magic | CLI de agentes (AgentConnect): Claude Code, Codex, agy | PARTIAL (2026-12-19): descubrimiento por PATH + rutas conocidas de Windows, cada candidato verificado con `--version` (cacheado), `mcp add`/restore de `agy`, paro real con Job Object; sin rutas de apps de escritorio | `app/magicagent.{h,cpp}` | L | M |
| Magic | Menciones @playhead, @selected, @in-out, @clip, @marker, @folder | PARTIAL (2026-12-19): parser 1:1 del Mac (`magic/mentions.{h,cpp}`: palabras, media con/sin extension, clips con `·n`, marcadores y carpetas con `:only`) + MagicTimes (times/span/recognised no, plain/clock/markersAsTimes sí); casos del selftest Mac replicados en `tst_mentions`. `pointing()` y el brief van dentro del run (`magicagent.cpp`) | `magic/mentions.{h,cpp}` | M | H |
| Magic | Magic Show (cursores), Thinking, Presence, History | PARTIAL (2026-12-19): History HECHO (`Project.magicHistory`, ultimos 20, cada uno una vez, no undoable, serializado en `projectio` con `date` en segundos de la referencia Swift); mención en `mogaagent` state del run; Show/Thinking/Presence MISSING (parte B) | `core/editsession.{h,cpp}`, `core/model.h`, `core/projectio.cpp` | M | L |
| Magic | `auto_edit`, `color_match` | HAS (2026-12-18): MCP; `auto_edit` mejora un montaje cargado (LocalImprover) y corta nuevo en Main Comp vacia, como Mac; **sin caras ni score estetico** | `media/autoplan.cpp`, `media/localimprove.cpp`, `media/colormatch.cpp` | - | - |
| Magic | Primitivas de edicion compartidas (`MagicEdit` + Core) | HAS (2026-12-18, extra): `core/editops.h` — las primitivas de `EditSession` (trim, overlaps, linked/unlocked, rampas) expuestas para el planificador | `core/editops.h`, `core/editsession.cpp` | - | - |

### 17. Settings

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Settings | Theme (6 aspectos) | HAS | `SettingsDialog.qml:165`, `Theme.qml` | - | - |
| Settings | Media layout Thumbnails/List | HAS | `SettingsDialog.qml:199-210` | - | - |
| Settings | Show time as (timecode / 0:05.50) | HAS (batch A, `timeformat.cpp`, pref `timeStyle`) | `SettingsDialog.qml` | S | M |
| Settings | Auto-save toggle | HAS: `prefAutosave` (SettingsDialog) escribe la pref `autosave`; el controlador arranca/para `m_autosave` con ella | SettingsDialog.qml, projectcontroller.cpp | S | L |
| Settings | Speech language | HAS | `SettingsDialog.qml` | - | - |
| Settings | FCPXML toggle | No aplica: en Windows el menú está siempre visible | `Main.qml` | - | - |
| Settings | Atajos configurables (rebind, conflictos, restaurar) | HAS (batch L: Settings > Change... o Help > Keyboard Shortcuts; un atajo en uso pasa a la nueva accion) | `ShortcutsDialog.qml`, `app/shortcuts.h` | - | - |
| Settings | Pestana Magic (Enable Magic, Show at work, AI apps con Connect) | PARTIAL (2026-12-19): seccion MAGIC en Settings con Enable Magic (pref `magicEnabled`; oculta el boton Magic) y estado Found/Not installed de Claude Code, ChatGPT (codex) y Antigravity (agy) desde `magicState().installed`; **sin** Show at work (no hay cursores) ni Connect (AgentConnect de apps de escritorio) | SettingsDialog.qml, Main.qml | M | M |
| Settings | Pestana Updates (check automatico) | MISSING | sin hits | M | M |
| Settings | Snap, Skimmer, calidad preview, proxies | HAS (extra Windows) | `SettingsDialog.qml:184-229` | - | - |

### 18. Menus

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Menus | File: New, Open, Open Recent (+Clear), Save, Save As, Package, Import, Export, Export Lottie, Close | HAS | `Main.qml:500-530` | - | - |
| Menus | Project Home (Ctrl+Shift+H) | HAS | `Main.qml` Window > Home | - | - |
| Menus | Edit: Undo (con nombre), Redo | HAS (2026-12-16) | `Main.qml` menu Edit | - | - |
| Menus | Edit: Cut / Copy / Paste (clips), Duplicate, Delete | HAS (batch A) | ver Timeline | M | H |
| Menus | Clip (todo el menu: split ... Add Track) | HAS | `Main.qml:650-780` | - | - |
| Menus | Mark (In, Out, Clear, Marker) | HAS | `Main.qml:779-781` | - | - |
| Menus | View: Zoom, Snapping, Skimming, Loop, Full Screen | HAS | `Main.qml` | - | - |
| Menus | View: Sticky Edges, Audio Scrubbing, Filmstrips | HAS (batch B + F) | ver Timeline | - | - |
| Menus | Window: Media/Effects/Text&Shapes/Color/Inspector, Previous/Next Tab, 5 workspaces | HAS | `Main.qml` | - | - |
| Menus | Help: Shortcuts, About, Licenses | HAS | `Main.qml:820` | - | - |
| Menus | Import Lottie | HAS (extra Windows) | `Main.qml` | - | - |
| Menus | Pestanas: Close Other Tabs, nueva pestana, reorden | HAS (reorden no verificado) | `ProjectTabs.qml`, `closeOtherTabs` | - | - |

### 19. Shortcuts

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Shortcuts | New/Open/Save/SaveAs/Import/Export/Close/Undo/Redo | HAS (Ctrl en vez de Cmd) | `Main.qml:960-980` | - | - |
| Shortcuts | Transport (Space, frame, edit, loop L, F), tools V/A/C, M, I/O, Shift+X | HAS | `Main.qml:990-1010` | - | - |
| Shortcuts | Clip: split, dissolve, detach, duplicate, freeze, reverse, copy/paste props/grade, ripple, reveal | HAS | `Main.qml` | - | - |
| Shortcuts | Sticky (Shift+R), Audio Scrubbing (Shift+S), Package (Ctrl+Shift+P) | PARTIAL: Shift+R (batch B), Shift+S (batch F) | ver Settings/Timeline | S | L |
| Shortcuts | U/P/S/R/T reveal de propiedades | HAS (2026-12-16) | `shortcuts.h` | - | - |
| Shortcuts | G (Pen), `'` (Safe margins), Ctrl+Shift+[ ] | HAS | `Main.qml` | - | - |
| Shortcuts | Atajos reconfigurables + `list_shortcuts/set_shortcut` | HAS (batch L; sin las acciones reveal U/P/S/R/T, que no existen) | `tst_mcp`, selftest | - | - |
| Shortcuts | Copy/Cut/Paste (Ctrl+C/X/V) de clips | HAS (batch A) | `Main.qml:974` | M | H |

### 20. MCP

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| MCP | Servidor MCP local (127.0.0.1:47920), tools/list, undo/redo, get_ui/set_ui, history | HAS | `mcp/mcpserver.cpp`, `tools.json` | - | - |
| MCP | 104 tools listadas: 104 reales, 0 "not supported on Windows yet" | HAS (2026-12-19): `unsupported()` vacío | `mcp/mcptools.cpp` | - | - |
| MCP | Unsupported (1): add_primitive | HAS (2026-12-19): implementado con el renderer de primitivas; `tst_mcp unsupportedAnswersClearly` exige la lista vacía | `mcp/mcpedit.cpp` | M-L | M |
| MCP | Partial: empty composition, HDR (3D props en `set_keyframes` HECHOS 2026-12-19: posZ/rotX/rotY/cam.*/light.* + cam.dofFocus/dofAperture; `particles.remove`, marker edit y folders HECHOS) | PARTIAL | `mcpedit.cpp` | - | - |
| MCP | Catalogos (`list_effects/transitions/looks/blend_modes/stylize/shapes/text_presets/particles/export_formats`) | HAS | `mcpread.cpp`, `tools.json` | - | - |
| MCP | AgentConnect (instalar el MCP en Claude/ChatGPT/Claude Code/Antigravity desde Settings) | MISSING | sin hits | M | M |

### 21. Home / workspaces / shell

| Area | Mac function | Windows | Evidence | Effort | Impact |
|---|---|---|---|---|---|
| Home | Presets de formato, W/H/FPS, recientes, drop de archivos, "Open in workspace", Return to Editor | HAS | `HomeScreen.qml` | - | - |
| Workspaces | 5 presets (Editing, Motion/3D, Color, Audio, Premiere Dual) + docks arrastrables | HAS | `Workspace.qml`, `DockArea.qml` | - | - |
| Shell | Auto-save + recuperacion multi-pestana | HAS | `projectcontroller.cpp` recover | - | - |
| Shell | Actualizacion automatica | MISSING | ver Settings | M | M |
| Shell | Abrir `.mogaproj/.room/.cutplay` de Mac | HAS | `Main.qml:187` | - | - |
