# PROJECT_MAP — Moga Video Edit

Copia de trabajo de **Editroom** (editor de video nativo para Mac, MIT, upstream `robbietilton/Editroom`
en `e921fc7`, v1.2.2 build 23) convertida en **Moga Video Edit** para la agencia MogaGod.
Rama de trabajo: `moga`. Divergencia respecto al upstream: ver `MOGA-CHANGES.md`.

## Arquitectura

```mermaid
graph TD
    App[App/EditroomApp.swift<br/>ventana, menús, About] --> UI
    App --> MCP[MCP/<br/>44 herramientas, servidor, bridge]
    UI[UI/ SwiftUI + AppKit<br/>Theme, Preview, Inspector, Timeline] --> Model
    MCP --> Model[Model/<br/>Project, EditorModel, ZoomMove]
    Model --> Engine[Engine/<br/>Playback, Compositor, Exporter]
    Engine --> LE[Engine/LottieExporter.swift<br/>NUEVO]
    UI --> LX[UI/LottieExport.swift<br/>NUEVO · File > Export Lottie…]
    LX --> LE
    Magic[Magic/ planificador IA] --> Model
    Vendor[Vendor/ffmpeg] --> Engine
```

Pila: Swift 5 (modo de lenguaje), SwiftUI + AppKit, AVFoundation, Metal. Proyecto Xcode con grupos
sincronizados con carpeta: un archivo nuevo dentro de `Editroom/` entra solo en la compilación.

## Design Tokens activos (tema `moga`, por defecto — `UI/Theme.swift`)

- **Marca (del SVG del logo):** morado `#4E2178` / `#53337E` · lima `#9AC31C` / `#A3C62C`.
- **Superficies (casi negro con tinte morado):** bg `#0B0712` · panel `#130D1D` · carril `#0F0A17` · elevado `#1D1429` · campo `#170F22`.
- **Texto:** `#F4F2F8` · tenue `#A79FB8` · muy tenue `#6B6280`.
- **Acento:** lima `#9AC31C` (solo tinte, relleno e iconos; nunca bajo texto).
- **Clips:** video `#4E2178` · título `#53337E` · audio `#3E5510` · borde `#7A4DB3` · sin conexión `#5A1F2A`.
- **Tipografía:** la del sistema. Enfoque: interfaz oscura para editar; el logo va sobre placa clara `#F4F5FA` porque el morado no se lee sobre oscuro.
- Los temas originales (`dark`, `grey`, `amber`, `light`) quedan intactos en Ajustes.

## Índice de módulos

| Módulo | Función | Agente | Estado |
|---|---|---|---|
| `UI/Theme.swift` | Paleta `moga` + caso `AppTheme.moga` (por defecto) | jarvis-code | hecho, visto en app |
| `Info.plist`, `project.pbxproj` | Nombre "Moga Video Edit", id `com.moga.VideoEdit`; ejecutable y módulo siguen `Editroom` | jarvis-code | hecho |
| `App/EditroomApp.swift` | Sparkle sin arranque; ventana y About renombrados; menú Export Lottie | jarvis-code | hecho |
| `App/SelfTest.swift` | Cuerpo de `run` tras `MOGA_FULL_SELFTEST` (el compilador moría por memoria, señal 9) | jarvis-code | hecho; el arnés `--selftest` queda desactivado |
| `Engine/LottieExporter.swift` | Línea de tiempo → Lottie 5.7: sólidos, textos, imágenes; posición, zoom/escala y fundidos | jarvis-code | hecho; probado con sólidos+texto en lottie-web |
| `UI/LottieExport.swift` | Panel de guardado y aviso de lo no exportable | jarvis-code | compila; menú **no** probado con clics |
| `Assets.xcassets/AppIcon.appiconset` | Icono desde el logo (script `scripts/make-icon.sh`) | creative-agency-director | hecho; visto en About |
| `Assets.xcassets/MogaMark.imageset` | Logo vectorial sin el rótulo "Agencia Digital" | creative-agency-director | hecho |
| `UI/PreviewView.swift` | Logo en el visor vacío | luxury-web-architect | hecho, visto en app |
| `Model/DeathcoreLooks.swift` | 7 looks nuevos en el menú de color: Portra, Cinematic, Anime, Day for night, Infrared, Sepia (de `DeathcoreDesktop/shaders/`) y Moga duotone (morado→lima). Se enlazan con `] + DeathcoreLooks.all` en `BuiltInLook.all` | jarvis-code | compila; matemática probada con arnés aislado (sin NaN ni fuera de rango); **no vistos en la app** |
| `Model/Stylize.swift` + `Engine/StylizeEffects.swift` | Efectos espaciales por clip (viñeta, grano animado, aberración cromática, pixelado, glitch, espejo) con CoreImage. Campo `Clip.stylize` (opcional, compatible hacia atrás); gancho en `TimelineCompositor` tras la máscara; sección "Stylize" y entrada en el menú "+" del Inspector; incluido en "Remove All Effects" | jarvis-code | los 5 controles vistos en el visor; glitch y menú "Preset" (VHS, Old film, Camcorder, Glitch, Retro pixels, Mirror; `Stylize.presets`) **compilan pero no se han visto**; **exportación con Stylize no probada** ; `MCP/MCPTools.swift` ya lo lee y lo escribe en `set_effects` (objeto `stylize`; compila, **no probado con un agente**) |
| `Engine/TransitionMasks.swift` | Transiciones "Diagonal Wipe" y "Blinds" (de `linear_wipe.frag` y `venetian_blinds.frag`) como máscaras de CoreImage. `TransitionKind.linearWipe/.blinds` con `revealsByMask`; se enganchan donde ya iba `wipe` en `TimelineCompositor` y salen solas en los menús (`allCases`) y en MCP `set_transition` | jarvis-code | máscaras renderizadas aparte y vistas (0, 25, 50, 75, 100 %); **no probadas en la línea de tiempo ni exportadas**; ángulo y ancho fijos (30° / lamas horizontales) |
| `UI/TimelineCanvas.swift` (cuadrito de transición) | Cuadrito "+" en cada corte entre dos clips contiguos sin transición (`Zone.addTransition`, `cutButtonRect/Hit`, `showTransitionMenu`); abre un menú con las 5 transiciones y la aplica con `model.setTransition`. No sale con la herramienta Cut ni durante un arrastre | luxury-web-architect | visto en la app: aparece, abre el menú y aplica Blinds; deshecho después |
| `UI/EffectsPanel.swift` + `Model/Workspace.swift` (`PanelLayout`) + `UI/ContentView.swift` + `App/EditroomApp.swift` | Panel **Effects** estilo Premiere en la columna izquierda, con pestañas MEDIA / EFFECTS: buscador, carpetas plegables (Transitions, Stylize, Stylize Presets, Color Looks, Adjust) y **doble clic** para aplicar al clip seleccionado (transiciones: al clip que sigue a otro). Menú **Window**: Media / Effects / Inspector con tilde; se recuerdan en `UserDefaults` (`moga.*`). Llama a los mismos cambios que el inspector, sin tocar modelo ni compositor | luxury-web-architect | visto en la app: pestañas, carpetas, 6 presets, y el doble clic añadió una sección Stylize al clip (valor no el esperado: grano 26, viñeta 0, sin aclarar). **Sin ver:** conmutadores del menú Window, arrastrar-y-soltar (no existe aún), transiciones y looks desde el panel |
| `Model/FX.swift` + `Engine/FXLibrary.swift` + `Engine/FXSample.swift` | **Sistema de efectos genérico** portado de Deathcore: `Clip.fx: [FXInstance]?` (tipo + valores por clave, compatible hacia atrás) y un catálogo de 23 efectos de CoreImage sin kernels propios: Gaussian/Directional/Dream/Lens Blur, Sharpen, Glow, Neon Outline, Light Sweep, Edge Detect, Bulge, Twirl, Wave Warp, Heat Haze, Kaleidoscope, Motion Tile, Brush Strokes, CRT TV, Old Film, Bleach Bypass, Black & White, Invert, Channel Mixer, Duo Tone. Todos con control "Amount". **Añadir un efecto = una entrada en `FXLibrary.all`**: panel, inspector, compositor y MCP lo leen del catálogo | jarvis-code | los 23 renderizados aparte en hoja de contactos y revisados; Invert visto en el visor de la app. **Sin ver en la app:** los otros 22. Fuera por no ser portables sin kernels o sin fotogramas vecinos: echo, time warp/difference, partículas, mesh warp, ASCII, DOF real |
| `UI/InspectorView.swift` (`fxCard`) | Una tarjeta por efecto del catálogo, con sus controles generados de la definición, ojo, reset y quitar. Edita el efecto de ese tipo en todos los clips elegidos | luxury-web-architect | visto: aparece la tarjeta Invert con Amount |
| `UI/EffectsPanel.swift` (rediseño) | Panel Effects con filtros por categoría, buscador, rejilla de 2 columnas con **miniaturas reales** (el efecto sobre una imagen de muestra, caché en segundo plano), botón "+" al pasar el ratón, y pie que dice sobre qué clip se aplica | luxury-web-architect | visto: filtros, rejilla, miniaturas de transiciones/stylize/efectos, búsqueda, aplicar con doble clic |
| `MCP/MCPTools.swift` (`fx`) | `set_effects` acepta `fx` {tipo: {amount, controles…}} con la lista de tipos en la descripción; el estado del clip devuelve `fx` | jarvis-code | compila; **no probado con un agente** |

| `Model/Keyframes.swift` + `Model/ClipAnimation.swift` + `Clip.anim` + `RenderLayer.framing/rotation/fxList` + sección **Keyframes** del Inspector + rombos en cada control de efecto + rombos en la línea de tiempo + MCP `set_effects.keyframes` | Animación por keyframes (de `property.h` de Deathcore): Position X/Y, Scale, Rotation, Opacity y cualquier control de un efecto (`fx.<id>.<clave>`). Claves en segundos desde el inicio del clip con curva por tramo (Linear, Ease In/Out, Easy Ease, Hold). Aditivo y opcional (`anim`): un proyecto antiguo no cambia; las claves de Position/Scale mandan sobre Transform y Zoom. Se pliegan al recortar la cabeza (`trimHead`), se cortan en la cola (`trimTail`, `sanitize`) | jarvis-code | **probado:** matemática en un arnés aparte (12 comprobaciones); en la app: Opacity, Rotation y Scale animan en el visor, el rombo y las flechas funcionan, deshacer limpia. **Sin ver:** rombos en controles de efectos, Position X/Y, partir un clip animado, exportar, MCP `keyframes` (el MCP de esta sesión es la app instalada, sin el campo) |

| `Model/Shape.swift` + `Engine/ShapeRenderer.swift` + `Clip.shape` + grupo **Shapes** en `EffectsPanel` + filas de forma en la sección Solid + MCP `add_solid.shape` / `set_effects.shape` | Formas vectoriales (de las formas de Deathcore): rectángulo (con esquinas), elipse, triángulo, polígono 3–12, estrella 3–12 puntas con radio interior, contorno con color. Es un clip `.solid` con `shape`: el color del clip es el relleno, así que Transform, keyframes, fusión, efectos, máscara y fundidos funcionan sin tocar nada. Se dibuja con CoreGraphics al tamaño del cuadro (caché de 24) y entra al compositor como imagen, igual que un título | jarvis-code | **visto en la app:** el panel con las 7 formas y miniaturas, añadir Star (pista libre, cabezal), sus filas en el Inspector, el menú Blend con 17 modos y Multiply tiñendo el video de abajo; deshecho después. **Sin ver:** exportar, MCP, animar el tamaño con keyframes (Width/Height no son animables aún; sí Scale/Position/Rotation/Opacity). **No hecho:** máscaras de trazado libre y pluma (necesitan editar nodos en el visor) |
| `Model/TextAnim.swift` + `Model/Particles.swift` + `Engine/TextParticleRender.swift` + `TextStyle.animation` + `Clip.particles` + grupos **Text** y **Particles** en `EffectsPanel` + sección Animate (títulos) y filas de partículas (Solid) + MCP `set_title_style.animation` / `add_solid.particles` / `set_effects.particles` | Texto animado por letra, palabra o línea (Fade, Rise, Drop, Slide, Pop, Typewriter; duración, retraso, distancia, salida al final) y emisor de partículas sin estado (6 presets: Sparks, Snow, Embers, Fireflies, Stars, Confetti; el color del sólido es el de nacimiento). El texto recorta la imagen del título en cajas que no se solapan (`TextRenderer.pieces`, NSLayoutManager) y las compone movidas a cada instante; con todo en reposo devuelve la imagen entera. Las partículas se calculan en cerrado (hash por número), así que se puede saltar a cualquier instante y exportar igual | jarvis-code | **visto en la app:** grupos y miniaturas en el panel, Embers añadido en el cabezal con sus 15 filas en el Inspector y partículas subiendo en el visor, título con Rise por letras a medias ("Te" puesto, "x" subiendo, "t" abajo); deshecho. Lógica pura: 16 comprobaciones; las 6 partículas dibujadas fuera de la app. **Sin ver:** Word/Line, Pop/Typewriter/Slide/Drop en la app, Animate out, exportar, MCP (el MCP instalado es el viejo), costuras entre piezas con contorno/sombra gruesos, rendimiento con >200 partículas |
| `Model/Track.swift` + `Model/TrackActions.swift` + `Engine/PointTracker.swift` + `Clip.track` + sección **Track** del Inspector + `TrackTargetHandle` en `PreviewView` | Tracker de un punto (el de Deathcore, con Vision en vez de código propio): se pone un objetivo en el visor (caja arrastrable), se sigue hacia delante y hacia atrás desde el cabezal (AVAssetImageGenerator + VNTrackObjectRequest, hasta 30 cuadros/s) y se guarda el recorrido en fracciones del cuadro. **Stabilize** escribe claves de Position que lo cancelan; **Attach to…** las escribe en otro clip (video, imagen, sólido o título; los títulos ahora admiten claves de posición). Tiene en cuenta el ajuste del archivo al cuadro y el Transform del clip | jarvis-code | **medido sin interfaz:** video sintético con un cuadrado a velocidad conocida; el error al final fue de 0,9 % del ancho en X y 0,4 % del alto en Y, hacia atrás y hacia delante, sin perderlo; 12 comprobaciones del modelo. **Visto en la app (clip real, 15 s):** Set target, caja en el visor, Track con avance (siguió 10,8 s y avisó de que perdió el objetivo ahí, en un corte de escena), Stabilize (Position X −4,3 % / Y 1,7 % con claves y rombos en el clip); deshecho. **Sin ver:** Attach to…, que la caja siga bien lo seguido en un clip sin cortes, exportar, y MCP (no hay herramienta aún). **No hecho:** rotación y escala del objetivo, tracker planar, estabilizar con recorte automático |

## Decisiones y trampas

- **No renombrar el ejecutable ni el módulo `Editroom`:** los scripts de conexión con agentes (`MCP/AgentConnect.swift`) lo buscan por ese nombre. Tampoco el servidor MCP `editroom`.
- **Sparkle desactivado** (`SUEnableAutomaticChecks=false`, sin `Updates.shared.start()`, sin menú "Check for Updates…"). Si se pierde en un rebase del upstream, reaplicarlo o el Editroom oficial sustituye esta compilación.
- **Compilar:** `xcodebuild -project Editroom.xcodeproj -scheme Editroom -configuration Debug -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build`, luego `codesign --force --deep -s - "build/Build/Products/Debug/Moga Video Edit.app"`. Requiere Xcode con licencia aceptada. `build/` está ignorado por git.
- **Lottie no puede expresar** video, audio, efectos, transiciones, contorno/sombra de texto ni subtítulos: se avisan, no se descartan en silencio.
- Origen de las funciones nuevas: `~/antigravity/DeathcoreDesktop` (C++/Vulkan/Qt). No se copia código: se porta la lógica a Swift.

## Checkpoint ejecutivo

**Completado** (commit `ea75e6c` en `moga`): marca, tema, icono, logo en pantallas, Lottie, Sparkle fuera, arreglo de compilación.

**Sin comprobar:** exportación de imágenes a Lottie; menú Export Lottie con clics reales; clips de audio con el verde nuevo; Ajustes, cuadro de exportar y menús con el tema nuevo; edición, importación y exportación de video con la app compilada; refresco del icono en Dock/Finder.

**Añadido después de `ea75e6c`:** `DeathcoreLooks.swift` (7 looks). Falta verlos aplicados en la app: el selector está en el menú "+" del inspector, que exige control de pantalla completa para abrirlo desde fuera.

**Añadido (Stylize):** efectos espaciales vistos en el visor con un clip real; la prueba se limpió del proyecto restaurado. Glitch añadido (compila, sin verlo en pantalla). MCP `set_effects` acepta `stylize` (compila, sin probar). Falta: ver el glitch, exportar con Stylize y probar el MCP. Trampa de pruebas con clics: el primer clic de cada tanda sólo da foco y las capturas llegan con retraso; un clic "a ciegas" movió el volumen y lanzó una exportación.

**Siguiente decisión:** qué función de Deathcore traer después. Los looks de color y los efectos espaciales ya están. Transiciones `linear_wipe`/`venetian_blinds` hechas. Candidatas restantes (campo en `Clip`, gancho en `TimelineCompositor`, UI en el Inspector): máscaras vectoriales; tracker de un punto; 3D (capas y cámara). Opcional: herramienta MCP `export_lottie` en `MCP/MCPTools.swift` (archivo único de 114 KB).

**Trampa de pruebas:** la app guarda un borrador (`~/Library/Application Support/Editroom/Recovery/Untitled *.room`) con cada cambio y lo restaura al abrir: las pruebas con clics quedan en él. Las capturas llegan con un paso de retraso y el primer clic de cada tanda sólo da foco.

**Aviso:** la app restaura el último proyecto abierto del usuario al arrancar (en pruebas apareció uno con un video "Colorizado"). No guardar desde pruebas automáticas.
