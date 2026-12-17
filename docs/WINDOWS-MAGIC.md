# Magic en Windows: qué es en Mac y plan de port

Investigación de solo lectura (2026-12-15). Fuentes: `MogaVideoEdit/Magic/*.swift`, `MogaVideoEdit/UI/MagicPopover.swift`,
`MogaVideoEdit/Engine/{Transcripts,SceneTags,ColorMatch}.swift`, `MogaVideoEdit/MCP/*`, `windows/src/mcp/mcptools.cpp`.
Todo lo marcado **[sin medir]** es una estimación mía, no una medición; los tamaños de modelos son de memoria y hay que
verificarlos antes de comprometerlos en el instalador.

## 0. Estado tras batch H (2026-12-16)

Hecho de la rebanada 1: 1a `look_at_media`, 1b `note_media` + `notes` (guardadas **en el proyecto**, no por archivo en disco), 1c `download_media`, 1d/1e `analyze_media` (video, foto y beats con FFT propia), 1f cortar silencios (menu Clip > Cut Silences; no es una herramienta MCP porque Mac tampoco la tiene), 1g deteccion de planos (`analyze::sceneCuts`, **sin consumidor todavia**: la usara `auto_edit`).
MCP: 86 reales antes, 90 despues, de 104 listadas. Pendiente: 1h `auto_edit`, 1i `color_match`, 1j `magic`, rebanadas 2-4.
Sin caras ni estetica (se omiten las claves, no se informan como cero). El corte de silencios decodifica en el hilo de la interfaz (**sin medir** en clips largos).
Umbral: suelo = percentil 10, voz = percentil 95 de ventanas de 20 ms; umbral max(-50, suelo+8, pico-30) dB, o -50 si la diferencia es < 12 dB. Probado solo con tonos sinteticos, no con voz real.

## 0b. Estado tras batch G (2026-12-16): rebanada 3 hecha

`get_transcript`, `set_captions` y `search_media` funcionan (MCP 93 de 104). whisper.cpp 1.9.6 opcional (`-DWHISPER_DIR`, estatico, CPU AVX2), modelo ggml del usuario, sin descarga automatica. `search_media.shows` no es semantico: solo nombres de archivo y notas. Sin VAD; los tiempos por palabra son estimaciones. Medido solo con voz sintetica (SAPI), no con habla real.

## 1. Qué es Magic en Mac

Un botón «Magic» en la barra superior abre un popover (380 px) con tres pestañas: **Claude**, **ChatGPT** (y **Antigravity**) y **Local**.
Son dos productos distintos con el mismo botón:

| | Magic con IA (pestañas Claude/ChatGPT/Antigravity) | Magic Local |
|---|---|---|
| Qué hace | Un agente externo edita el proyecto por MCP, sobre un **borrador oculto** (`MCPDraft`, ruta `/mcp?draft=<token>`); al terminar, los cambios se reproducen en la línea de tiempo como **un solo paso de deshacer** | Planificador propio, sin red ni clave: `AutoPlanner` (cortar mejores momentos a ritmo de canción), `LocalImprover` (mejorar un montaje existente), y recetas por palabras clave: `LocalSpeech` (cortar pausas), `LocalCaptions`, `LocalTitle`, `LocalZoom`, `LocalRamp`, `LocalAdd`, `LocalPointed` (`@selected`, `@playhead`, `@in-out`), `LocalCombined` |
| Qué necesita | CLI del agente instalado y con sesión: `claude` (Claude Code), `codex` (ChatGPT), `agy` (Antigravity). Se lanzan con `Process` y un `--mcp-config` que apunta al servidor MCP local; usan el plan de la persona, sin API key. Herramientas web (WebSearch/WebFetch) solo para buscar música | Apple Vision (caras, clasificación, `VNCalculateImageAestheticsScoresRequest` en macOS 15), Accelerate (FFT), AVFoundation (frames/audio), **Apple Intelligence / FoundationModels** solo para convertir el prompt en una receta (`LocalBrain`; sin él, Local funciona «sin prompts») |
| Transcripción | Pide `get_transcript` | `Transcripts`: **Speech de Apple, `SpeechTranscriber`/`SpeechAnalyzer`, exige macOS 26**; en el equipo, en segundo plano tras importar, caché en disco |
| Servicios externos | Solo los del propio agente (Anthropic/OpenAI/Google) | Ninguno. `download_media` (solo audio https ≤200 MB, con licencia anotada) lo usa el agente |

Otros componentes de UI (puramente presentación, 3.100+ líneas): `MagicShow` (enjambre de cursores falsos que «arrastran» los controles),
`MagicThinking` (escaneo animado en 3 fases), `AgentPresence` (cursor de cada agente conectado), `MagicHistory` (últimos 20 prompts, en el proyecto),
`MagicMentions` (`@playhead`, `@selected`, `@in-out`, `@clip:`, `@marker:`, `@folder:`), menú de Ideas, ajustes («Enable Magic», «Show Magic at work», filas «AI apps»).

Análisis local que alimenta ambos (`MediaAnalyzer.swift`, caché JSON por ruta+tamaño+fecha):
- Vídeo/foto: ~60 muestras a 160x90 con brillo, nitidez (varianza del Laplaciano), movimiento (diferencia entre muestras), colorido (Hasler-Süsstrunk), nº de caras (Vision) y puntuación estética (Vision, macOS 15).
- Música: tempo y compases por flujo espectral + autocorrelación + rejilla de pulsos ajustada, fase de compás por energía de graves.
- `SceneTags`: etiquetas de lo que se ve (Vision `VNClassifyImageRequest`, un fotograma cada pocos segundos; palabras clave extra de Apple Intelligence).

## 2. Herramientas MCP que dependen de Magic

Lista exacta de «not supported on Windows yet» (`windows/src/mcp/mcptools.cpp`, 18) clasificada por dependencia real.
Ojo: **varios motivos escritos en `mcptools.cpp` son inexactos**: `auto_edit` y `color_match` no usan IA ni agente (el código Mac dice «no network and no key»), son cálculo local.

| Herramienta | Depende de (Mac) | ¿Necesita ML? |
|---|---|---|
| `analyze_media` | `MediaAnalyzer` (muestras + caras + estética; beats de música) | No, salvo caras/estética |
| `auto_edit` | `AutoPlanner` sobre `analyze_media`, beats, título; sustituye el timeline (un deshacer) | No |
| `look_at_media` | `ContactSheet` (70 líneas): rejilla de fotogramas con su tiempo | No |
| `note_media` | `MediaNotes` (39 líneas): nota por archivo en disco; `list_media` la devuelve como `notes` | No |
| `download_media` | `MediaDownload` (https, ≤200 MB, solo audio, licencia al lado) | No |
| `get_transcript` | `Transcripts` (Speech de Apple, macOS 26) | Sí (reconocimiento de voz) |
| `set_captions` | `get_transcript` + pista de subtítulos con estilo, edición de palabras | Sí (por la transcripción) |
| `search_media` | `shows` = `SceneTags` (Vision), `said` = transcripciones | Sí |
| `magic` (status/stop) | Estado de `MagicAgent`/`MagicState` | No (solo estado; sin agente no hay nada que parar) |
| `color_match` | `ColorMatch.swift` (391 líneas): mide un fotograma y resuelve el grado contra `GradeBaker.stepper`; «AI» solo en el nombre | No |

Fuera del alcance de Magic aunque estén en la misma lista: `add_primitive` (3D), `clear_recents`, `reveal_properties`, `motion_sequence`, `motion_keys`, `motion_anchor`, `list_shortcuts`, `set_shortcut`.

Dependencias inversas a tener en cuenta: el agente de Magic usa además `get_project`, `list_media`, `get_frame`, `history`, `set_*`, etc., que ya existen en Windows;
`list_media` debe empezar a devolver `notes`; `MCPServer` marca como «ediciones» (replay en el borrador) una lista fija de herramientas que habría que replicar.

## 3. Plan de viabilidad en Windows

Estado base verificado en este equipo: el FFmpeg que se distribuye (n8.1.3, LGPL v3 compartido) incluye `silencedetect`, `silenceremove`, `scdet`, `ebur128`, `astats`, `freezedetect`, `blackdetect`, `signalstats`, `arnndn`, pero **`--disable-whisper`** y sin `libx264/x265`.
La app solo enlaza avformat/avcodec/swscale/swresample/avutil; `avfilter-11.dll` (32 MB) viaja en el paquete sin usarse. Para el primer corte conviene **no** depender de avfilter: ya hay decodificación propia (`audiosource`, `levels`, `loudness` BS.1770, `mixer`, `thumbnail`), y los algoritmos de Mac son de código propio portable (no Deathcore).
Licencias: AGPL-3.0 de `windows/` es compatible con MIT, BSD, Apache-2.0 (para GPLv3/AGPLv3) y LGPL por enlace dinámico. Los pesos de modelos tienen licencia aparte: confirmar cada uno antes de empaquetar.

Orden propuesto por valor/esfuerzo. Los días son estimación mía de desarrollo con pruebas **[sin medir]**.

### Rebanada 1: sin ML (recomendada como primera entrega), ~12-16 días

| # | Pieza | Cómo | Días |
|---|---|---|---|
| 1a | `look_at_media` | Rejilla de N fotogramas con tiempo, reutilizando el decodificador de `get_frame`/`thumbnail`, `QPainter` para rotular; devuelve imagen PNG como ya hace `get_frame` | 0,5 |
| 1b | `note_media` + `notes` en `list_media` | JSON por archivo en `%LOCALAPPDATA%`, clave ruta+tamaño+fecha como `MediaAnalyzer.cacheURL` | 0,5 |
| 1c | `download_media` | `QNetworkAccessManager`, solo https, tope 200 MB, tipo de contenido, comprobar que decodifica como audio con `probeMedia`, rechazar hosts locales/privados (SSRF), licencia en archivo lateral | 1 |
| 1d | `analyze_media` (vídeo/foto) | Port 1:1 de `FrameMeasure` a `QImage` 160x90 (brillo, Laplaciano, diferencia, colorido), 60 muestras, ventanas de `moment_length`; `faces` = 0 y `aesthetic` ausente (documentado); caché igual que Mac | 1-2 |
| 1e | `analyze_media` (música) y beats | Port de `MediaAnalyzer.beats` (flujo espectral, autocorrelación, rejilla, fase de compás). Mac usa Accelerate; en Windows hace falta una FFT: escribir una radix-2 propia (~80 líneas) o KissFFT (BSD) | 2-3 |
| 1f | Detección de silencio y cortar pausas | Ventanas de 20 ms con RMS y umbral adaptativo (percentil del ruido de fondo) → tramos hablados; reutilizar la lógica de `LocalSpeech.plan` (junta 0,45 s, deja 0,12/0,2 s, mínimo 0,3 s). Sustituye a las palabras de la transcripción. Alternativa de FFmpeg: `silencedetect` (`n=-30dB:d=0.4`), pero obligaría a cargar avfilter | 1-2 |
| 1g | Detección de planos | Diferencia de histograma entre muestras consecutivas (lo que hace `scdet`), umbral adaptativo; sirve a `auto_edit` para no cortar un plano por la mitad | 1 |
| 1h | `auto_edit` | Port de `AutoPlanner` (401 líneas): puntuar ventanas, round-robin por orden de filmación, cortes en pulsos, cierre en compás, título; aplicado como **un paso de deshacer** en `EditSession` (el «enjambre» de cursores no se porta) | 3-4 |
| 1i | `color_match` | Port de `ColorMatch` (percentiles de luma, croma, cast por bandas) resolviendo contra el grado propio del renderer. Riesgo: que el solver converja igual exige que la matemática de grado de Windows sea la de `GradeBaker` (hay una reserva abierta sobre exposición `2^(EV/2,2)` en `WINDOWS-PARITY.md`); medir antes | 3-4 |
| 1j | `magic` status/stop | Trivial cuando exista un estado de Magic (rebanada 2) | 0,2 |

Primer corte mínimo si hay que recortar: **1a, 1b, 1c, 1d, 1f, 1g** (≈6-8 días): el agente y la persona ven y anotan medios, descargan música, se miden momentos y se cortan pausas sin una sola dependencia nueva.

### Rebanada 2: Magic con agentes (IA externa), ~8-12 días, valor alto, sin modelos locales

Es la parte «Magic» propiamente dicha y es viable porque el servidor MCP HTTP ya escucha en `127.0.0.1:47920`.
- **Borrador oculto:** copia del `Project` + `EditSession` aislada, enrutada por `/mcp?draft=<token>`, y reproducción al final como un solo deshacer. **[Desconocido]** si `EditSession` admite hoy una copia independiente; hay que revisar `editsession.h`. Más sencillo que la Mac: al terminar, aplicar el estado del borrador de una vez, sin cursores.
- **Descubrir y lanzar las CLI:** `claude`, `codex`, `agy` en Windows. **[Desconocido]** las rutas de instalación (npm global, `%USERPROFILE%\.local\bin`, instalador de Codex/Antigravity); resolver por `PATH` y rutas conocidas, y verificar cada una con `--version`. Los argumentos de Mac (`-p --output-format stream-json --mcp-config … --permission-mode dontAsk --tools WebSearch,WebFetch`; `codex exec --json --ephemeral -s read-only -c mcp_servers…`) se reutilizan, **[sin comprobar]** que funcionen igual en Windows.
- **Inicio de sesión** (`claude auth login --claudeai`, `codex login`), carpeta de trabajo vacía propia, `NO_PROXY=127.0.0.1,localhost`, tope de tiempo y parada: `TerminateProcess` no mata a los hijos, usar un Job Object.
- **Conexión de apps** (`AgentConnect`: escribe la configuración MCP en Claude Desktop/Codex/Antigravity): rutas de configuración de Windows desconocidas; se puede dejar para después y ofrecer solo el aviso «cópialo en tu agente».
- **UI** (popover con pestañas, caja con `@menciones`, Ideas, historial en el proyecto, ajustes): es QML, trabajo del agente de paneles. Del espectáculo (`MagicShow`, `MagicThinking`, `AgentPresence`) recomiendo **no portarlo**: una barra de progreso con «Stop» basta y ahorra miles de líneas.
- Dependencias previas: 1a, 1b, 1d (el agente mira con `look_at_media` y anota con `note_media`).
- Riesgo a medir: coste/latencia reales de un montaje por agente (en Mac se muestran modelo, esfuerzo y segundos).

### Rebanada 3: transcripción y subtítulos, ~5-8 días

- **whisper.cpp** (MIT) enlazado directamente (API C), no el filtro de FFmpeg (este build lo trae desactivado). Modelos ggml multilingües de OpenAI (MIT): aprox. tiny 75 MB, base 140 MB, small 470 MB **[tamaños de memoria, verificar]**; no incluirlos en el instalador: descarga bajo demanda con consentimiento y SHA256. Español obligatorio para este usuario.
- Tiempos por palabra: whisper.cpp los da con `token_timestamps`/segmentos cortos, pero son menos precisos que los de Apple **[sin medir; probar con material propio en español antes de prometer cortes por palabra]**. Los «um» suelen omitirse, igual que en Apple.
- Rendimiento en CPU **[desconocido]**: medir factor de tiempo real con `base` y `small` en la máquina objetivo. Aceleración GPU: backend Vulkan de whisper.cpp (sin CUDA propietario).
- Mejora opcional de 1f: **Silero VAD** (MIT, ~2 MB, ONNX) para separar voz de ruido con más fiabilidad que el RMS.
- Habilita `get_transcript`, `set_captions` (ya existe `captions.{h,cpp}` y el export SRT de títulos; falta crear los títulos desde las palabras y estilo), `search_media(said)`, y la versión por palabras de «cortar pausas».
- Windows no tiene un equivalente local de `SpeechAnalyzer`: `Windows.Media.SpeechRecognition` es de dictado en vivo/online, no sirve para archivos.

### Rebanada 4: ver el contenido (etiquetas y caras), ~6-10 días, valor medio

- **ONNX Runtime** (MIT; DLL CPU de unos 10-15 MB **[verificar]**, proveedor DirectML opcional).
- Caras: **YuNet** (OpenCV Zoo, MIT, <1 MB) para `faces` en `analyze_media`.
- `search_media(shows)`: **CLIP ViT-B/32** (MIT) con el texto buscado como embedding sobre un fotograma cada ~2 s (~150-350 MB entre ambos codificadores según cuantización **[verificar]**); da búsqueda libre mejor que el vocabulario cerrado de Vision. Alternativa más barata y peor: MobileNetV3 con las 1000 clases de ImageNet.
- No hay equivalente de la puntuación estética de Apple: se queda sin ella (nitidez, exposición y caras ya puntúan).

### Lo que recomiendo no portar
- `LocalBrain` (prompt → receta con Apple Intelligence): sin equivalente. Un LLM local (llama.cpp, MIT, GGUF de 2-4 GB) es desproporcionado. Las recetas `Local*` ya detectan frases por palabras clave (`asks()`), y en Mac sin Apple Intelligence Local ya funciona sin prompts: mismo comportamiento, con el menú de Ideas.
- Enjambre de cursores y escaneos animados (presentación pura).
- `add_primitive`, `motion_*`, atajos, `clear_recents`, `reveal_properties`: son otras fases.

## 4. Primera rebanada recomendada

**Entregar la rebanada 1 reducida (1a, 1b, 1c, 1d, 1f, 1g, luego 1e + 1h):** corte de pausas por energía de audio, medición de momentos y planos, rejilla de fotogramas, notas y descarga de música. Sin ML, sin descargas de modelos, sin dependencias nuevas, con licencias limpias, y es el requisito previo de todo lo demás (el agente de Magic y `auto_edit` consumen estas herramientas).
Después, la rebanada 2 (agentes), porque convierte el botón «Magic» en lo que es en Mac con coste de modelos cero para nosotros.

Primeros pasos concretos: (1) actualizar los motivos de `unsupported()` en `mcptools.cpp` (`auto_edit`, `color_match`, `magic` no necesitan IA); (2) añadir `notes` a `list_media`; (3) un módulo `src/media/analyze.{h,cpp}` con las muestras y la detección de silencio/planos, con pruebas sobre `tests/data`; (4) decidir con el agente de UI dónde vive el botón Magic.

## 5. Incógnitas

- Si `EditSession` puede clonarse sin efectos para el borrador del agente.
- Rutas de instalación y comportamiento en Windows de `claude`, `codex` y `agy`; sus argumentos no se han probado aquí.
- Precisión por palabra de whisper.cpp en español y velocidad en CPU del equipo objetivo.
- Tamaños exactos de modelos y de la DLL de ONNX Runtime, y licencia de cada peso de modelo concreto.
- Si la matemática de grado de Windows reproduce `GradeBaker` lo bastante para `color_match`.
- Calidad de un umbral RMS de silencio con música de fondo o ruido de sala (por eso se propone Silero VAD como mejora).
