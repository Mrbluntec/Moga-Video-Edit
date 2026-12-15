# Paridad Mac → Windows

Objetivo (2026-12-15): la app de `windows/` debe tener las mismas funciones y la misma UI/UX que la de Mac.
Inventario con evidencia en código (revisado el 2026-12-15, sustituye a la primera tabla).

## Datos que condicionan el port

- La app Mac tiene 59 efectos (47 en `FXLibrary`, 12 en `FXLibraryDeathcore`), 42 transiciones y 17 modos de fusión.
- Casi todos los tipos usan `Codable` sintetizado: toda clave no opcional es obligatoria al escribir
  `.mogaproj` (p. ej. `outline{on,color,width}`, `shadow{on,color,opacity,blur,distance}`).
- La UI de Mac está en inglés; la de Windows está en inglés también.
- El compositor actual (QPainter + bucles en CPU) renderiza 59/59 efectos, ~20 transiciones
  (13 GPU-style + dissolve/dip/wipe/slide/push directos) y las formas, pero no motion blur,
  partículas, mattes ni 3D: la fase 4 (GPU, QRhi/shaders) es la puerta de esas piezas.

## Fases

| # | Contenido | Estado |
|---|---|---|
| 1 | UI/UX base: menús, atajos, barra de título, paneles, visor, inspector, timeline | hecho: proxies, Settings/About/Shortcuts, pestañas con punto, In/Out, 7 workspaces, inicio, recientes, docks, Source Monitor, miniaturas, export en 2 columnas |
| 2 | Títulos, keyframes (rombos U/P/S/R/T + color + parámetros de FX) | hecho (`tst_edit`, keys de ajustes en `adjustments.h`, keys FX en `tst_fx`) |
| 3 | Text-anim (6 presets × unidades, stagger), export por rango, marcadores, ducking, curvas de fundido, rampa | hecho: text-anim, rango, marcadores, ducking, fades, waveform en clips, **rampa de velocidad con gráfico** (`RampGraph` en `InspectorPanel`, toggle estilo Mac, 2026-12-15). **Pendientes:** proxies (0 hits) |
| 4 | Compositor GPU | pendiente: hoy CPU/QPainter (`renderer.cpp`); sin QRhi/shaders |
| 5 | Blend (17), looks (6) + LUT `.cube`, Hue/Sat, Levels, chroma, sombra, **formas**, máscaras, mattes | hecho: blend 17, looks + `.cube` (UI `InspectorPanel.qml:908`), chroma, sombra, máscara rectangular, **formas dibujadas** (`renderer.cpp shapeImage`), **mattes con los 4 modos** (`matteCut`, 2026-12-15), **máscaras vectoriales Bézier**, **trazos de máscara** (stroke, trim, dash, taper, wave). **Pendientes:** control de Wave/Miter en el inspector y selector de color libre |
| 6 | 59 efectos (render 59/59), transiciones (42 en UI, ~20 dibujadas), motion blur, **partículas**, parenting | hecho: 59 efectos, las 38 reveals de transición + 6 directas (la nota «13 dibujadas» era errónea), **partículas completas** (`particles.{h,cpp}`, 2026-12-15), **parenting** y **motion blur** (CPU) |
| 7 | 3D: capas, cámara, luces, extrusión, modelos | capas 3D reales en el compositor CPU (`src/media/layer3d.h`): posición Z, rotación X/Y/Z, ancla Z, cámara One/Two-Node con FOV, perspectiva por homografía, orden por profundidad entre capas 3D contiguas, luces (point/spot/directional/ambient, difusa + especular por capa), claves `posZ/rotX/rotY/cam.*/light.*`, undo, Inspector (3D Layer/Camera/Light) y MCP set_transform 3D, add_camera_layer, set_camera, add_light_layer, set_light, add_null_3d, motion_depth. Faltan: sombras, profundidad de campo, bloom/AO, extrusión, materiales PBR, modelos/primitivas, parent de cámara/luz en la cadena y recorte de capas que cruzan el plano de la cámara (se omiten enteras). Import Lottie básico (`lottieimport.cpp`, `ProjectController::importLottie`, sin entrada de menú aún: sólidas, rect/elipse/estrella con relleno, nulls, texto; avisa de paths, trazos, mattes, efectos, imágenes, parenting; una pista por capa) |
| 8 | Export H.264/ProRes 4444 alfa + audio WAV/FLAC/AAC | hecho: H.264, ProRes 4444 alfa, **FFV1 (MKV alfa)**, **WebM VP9 alfa**, **GIF**, **APNG**, **secuencia PNG**, **loudness BS.1770 propio (±0.001 LU)**, **SRT** (File > Export Captions + sidecar). **Fuera por no estar en el FFmpeg LGPL:** HEVC, ProRes 422/XQ, DNxHR, AV1, MP3, EXR. **Pendientes:** pitch |
| 9 | MCP (87 herramientas), tracking, análisis de medios, Magic, HDR | servidor MCP en 127.0.0.1:47920; 104 herramientas listadas, 84 reales y 20 «not supported on Windows yet». Tracking real (punto y planar, `src/media/tracking/`, derivado de Deathcore, AGPL-3.0): set_track_target, track_point, analyze_camera, apply_camera_track, remove_camera_track; pitch granular en el mixer cuando un clip suena a otra velocidad. Ahora reales: set_parent, freeze_frame, reverse_clip, detach_audio, align_clips, distribute_clips, close_gaps, ripple_trim, copy_properties, even_out_levels, make_proxies, reload_media, set_settings (parcial). Siguen sin soporte (20; lista previa, sin re-auditar): IA, descargas, package, Motion Tools, list_shortcuts/set_shortcut (atajos fijos en QML)…; 3D y Lottie pasan a parcial (fila 7) |

## Hecho el 15 de diciembre de 2026 (relevo de la sesión de Codex)

- `recover()` y `writeRecovery()` soportan **todas las pestañas** (formato v2, activa primero,
  con lectura del formato v1 de una pestaña; dañada va a `recovery.damaged`).
  4 comprobaciones nuevas en el selftest.
- **Vector shapes dibujadas de verdad** (`renderer.cpp::shapeImage`, portado 1:1 de
  `ShapeRenderer.swift` + `Shape.swift`: caja del lado corto, esquinas, polígono/estrella
  estirados, contorno a 1080; caché de 16). Fuera del aviso "Vector shapes" en
  `unsupportedFeatures`. 3 comprobaciones por píxel nuevas.
- Import ya es síncrono (`probeMedia` en bucle, como pedía el checkpoint).
- DLLs de FFmpeg copiadas junto a los exes del taller (`moga-win-build`), para correr sin PATH.
- **Waveform en los clips de audio del timeline** (2026-12-15, relevo): `mediaWaveform(path,
  from, duration, cancel)` rebanada + elevación "to fill the lane"; proveedor `image://wave/`
  (`WaveformProvider`, asíncrono) y franja `Image` dentro del bloque de audio en
  `TimelinePanel.qml` (URL estable por estado de clip, QML la cachea). Trampas: la URL da
  **2 campos** para `split('/')` (no 3 como `thumb`), y el elevado alivia audio bajo
  (`TimelineCanvas.swift:2563`). Prueba: `TestMedia::waveform` (en blanco, antes del inicio,
  80 columnas, tinta en la mayoría).
- **Rampa de velocidad con UI** (2026-12-15, relevo): `EditSession::setRamp/removeRamp`
  (fracciones del footage como `SpeedRamp.drawn`, el centro arrastra `speed`, footage y
  desplazamientos con `resolveOverlaps`), `toggleRamp/setRamp/removeRamp` en el controlador
  (grupo enlazado) y el **gráfico Canvas en el Inspector** (4 puntos arrastrables; X posición,
  Y velocidad en log 5..2000 %; eje de referencia; una sola acción de deshacer al soltar).
  El estado llega por `selected().ramp` (fracciones p1..p4 + velocidades). Prueba:
  `EditTest::speedRamp` + 6 comprobaciones del controlador en el selftest, captura `ramp.png`.
- **Track mattes** (2026-12-15, relevo): el render captura la imagen de los clips usados como
  mate (y los deja fuera de la mezcla), y `matteCut()` recorta el clip por cobertura en los
  cuatro modos (`alpha`, `alphaInverted`, `luma`, `lumaInverted`) con los canales premult-
  plicados. `EditSession::setMatte` valida candidatos (pista de video superior, sin audio/texto)
  y controller+Inspector dan la sección Matte con «Cut by». Prueba por píxeles:
  `TestMedia::trackMatte` (los 3 modos, con la trampa documentada: mutar `cut.raw` tras
  `p.clips << cut` no llega al proyecto — se muta a través de `p.clips`). Fuera el falso aviso
  de mattes en `unsupportedFeatures`.
- **Partículas** (2026-12-15, relevo): `media/particles.{h,cpp}` portado 1:1 de
  `ParticleSpec.rand/alive` y `ParticlePlan` (hash estable idéntico, sin estado, 4 sprites
  soft/dot/spark/square, glows con `CompositionMode_Plus`, 6 presets). `addParticles(preset)` /
  `setParticles(field, value)` en el modelo y controlador, menú Clip ▸ Add Particles,
  `selected().particles` para el panel. Pruebas: `EditTest::particles` y
  `TestMedia::particleRender` (nada vivo en t=0 sin prewarm, tinta presente, determinismo
  byte-a-byte). Fuera el falso aviso de partículas. La UI finas (sliders del spec) queda para
  el agente de paneles.
- Arnés: 107 comprobaciones OK; `ctest` 11/11. Sin commit aún.

## Peculiaridades de Mac a decidir

- Keyframes de x/y en títulos: el render los suma a `text.x/y`, pero la edición toma como base
  `text.x-0.5`, y el desplazamiento parece duplicarse. Windows renderiza igual que Mac (aditivo).
- Exposure/contrast/saturation animados parecen aplicarse dos veces si el grade estático no es cero.
- Exposición: Windows usa `2^(EV/2.2)`; Mac probablemente `2^EV`. Falta comparar píxeles.

## Reservas de Opus (2026-12-15)

Trabajo aprobado con reservas (sin commit en `windows/` hasta esta fecha). Pendiente de corregir o confirmar:

1. **MCP:** CERRADA. Timeout de 30 s por conexión y tope de 32 conexiones simultáneas.
2. **MCP durante un gesto del Inspector:** una edición MCP con `beginEdit` abierto cierra el gesto del usuario.
3. **`save_project_as`:** CERRADA. Exige `overwrite:true` para sobrescribir.
4. **`scanProxies`:** CERRADA. Caché de huella SHA1 por ruta + tamaño + fecha de modificación.
5. **Motion blur:** acumula en `quint32` por canal (~132 MB por clip en 4K); bastaría `quint16`.
6. **`tabs()`:** ya no añade « ?»; ahora va en `tabDirty()`. Confirmar en QML y MCP.
7. **MCP idle timeout (CERRADA):** (a) el timer de inactividad se reinicia con cada byte, así que un goteo mantiene la plaza ocupada; y un socket ya respondido sin lectura queda sin timer. Reiniciar el timer en `respond()`.
8. **Caché de huellas de proxies (CERRADA):** (b) la caché no tiene límite de entradas; acotarla (p. ej. LRU).
9. **Secuencia PNG:** borra la carpeta de destino antigua antes del rename; apartarla primero.
10. **Captions:** sobrescribe un `.srt` existente sin avisar.
11. **Loudness:** el tope usa pico de muestra, no true peak.
12. **Strokes de máscara:** `strokeWidth` sin límite en proyecto cargado hace lento el blur de dureza.
13. **make_proxies:** asíncrono y ancho fijo 640; Mac espera el resultado. Confirmar paridad de comportamiento.
14. **even_out_levels:** mide por ventanas de 50 ms; test débil; puede diferir unos dB de Mac.
15. **Offset de títulos con keyframes en align/distribute:** no verificado contra Mac.
16. **Tracking (point/planar):** `trackPoint`/`trackPlanar` son funciones libres, no métodos de la sesión; `track_point` mide el clip completo y no compensa el `transform` del clip.
17. **Pitch granular:** desvía hasta ~1,5 semitonos respecto al tono objetivo; no es paridad con Mac.
18. **Tracking planar sin detección de cortes:** un corte de plano dentro del rango rastreado no reinicia la referencia ni se marca.
19. **3D (CPU):** una capa que cruza el plano de la cámara se omite entera, no se recorta.
20. **3D (CPU):** cámara y luz con `parentID` no aplican su padre en el renderer.
21. **Lottie:** el importador crea una pista por capa y no omite paths Bézier, trazos ni gradientes; avisa, pero no reproduce esos elementos.
22. **3D:** el sentido de giro de rotX/rotY/rotZ no está comparado con After Effects ni con la versión de Mac.

**Licencia:** `windows/` pasa a **AGPL-3.0** (`windows/LICENSE`) por código portado de Deathcore, autorizado por el titular.
**Actualizacion 2026-12-15 (E:):** reservas 2, 5, 9, 10 y 12 cerradas; File > Import Lottie, controles Wave/Miter y color libre en strokes. list_shortcuts/set_shortcut siguen sin soporte (atajos fijos en QML). Repo de trabajo movido a E:/antigravity/Moga Video Edit.
