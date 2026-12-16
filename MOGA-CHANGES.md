# MOGA-CHANGES — Moga Video Edit

**Moga Video Edit** es la versión de la agencia MogaGod del editor **MogaVideoEdit** de Wonder
Assembly: el mismo programa, con su marca, su tema y las funciones que le faltaban.

| | |
|---|---|
| Upstream | https://github.com/robbietilton/Editroom (remoto `upstream`) — el editor de Wonder Assembly, **Editroom**. A ese remoto no se le sube nunca |
| Repositorio de la agencia | https://github.com/Mrbluntec/Moga-Video-Edit (remoto `origin`, público) |
| Commit fijado | `e921fc7` — *Publish update feed for Editroom 1.2.2* (2026-11-30) |
| Versión | macOS 1.3.2 (build 26) · Windows 0.1.0 preview (`windows/`, AGPL-3.0) |
| Licencia | MIT — © 2026 Wonder Assembly LLC |
| Rama de trabajo | `moga` — 41 commits por delante de `upstream/main`, que está 18 por detrás |
| Nombre de la app | **Moga Video Edit** (id `com.moga.VideoEdit`; el ejecutable y el módulo siguen siendo `MogaVideoEdit`) |
| Toolchain | Xcode 27.2 (build 27B52) · Swift 5 · SwiftUI + AppKit |

La licencia MIT permite modificar y redistribuir. Obligación única: conservar el aviso
de copyright y la licencia en las copias que se distribuyan.

---

## Estado real (2026-12-05)

**Compila, corre y responde.** El fork ya no es un plan:

- `xcodebuild` funciona y `./scripts/install-app.sh` compila, limpia AppleDouble (`._*`), firma en disco interno e instala en `/Applications/Moga Video Edit.app`.
- La app arranca, y su servidor MCP expone **74 herramientas** en `127.0.0.1:47920`.
  Un agente puede montar la línea de tiempo, configurar cámara/luces 3D, empaquetar proyectos (`package_project`), medir fotogramas y exportar sin tocar la interfaz.
  Además de los catálogos (58 efectos, formas, animaciones de texto, partículas, transiciones,
  estilos y modos de fusión), maneja la ventana, los proyectos, los ajustes y Magic (Claude, ChatGPT/Codex, Antigravity `agy` y Apple Intelligence).
- Todo el núcleo base de Deathcore (transiciones, looks, efectos Deathcore, 3D base, máscaras, GLB/OBJ con Alpha) está **verificado por píxeles dentro de la app**, no sólo por compilación; lo añadido en la última tanda (`85f57ca`) está compilado, limpiado, auditado y listado por MCP en vivo. El detalle de cada pieza está en [`PROJECT_MAP.md`](PROJECT_MAP.md).
- **En la máquina queda sólo Moga**: la app oficial `MogaVideoEdit.app` (id `com.moga.VideoEdit`)
  se retiró de `/Applications` y en su sitio está `Moga Video Edit.app` (`com.moga.VideoEdit`),
  compilada desde este repo y arrancada desde ahí. El MCP se sirve en el puerto 47920 desde
  la app instalada, y la configuración del agente (`~/.claude.json`, servidor `mogavideoedit`) apunta
  a `http://127.0.0.1:47920/mcp`: no cambia con la instalación.

### Lo que lleva este fork, commit a commit

| Commit | Qué trae |
|---|---|
| `670bb0d` | El mapa de divergencia con el upstream y el parche obligatorio de Sparkle |
| `ea75e6c` | **Moga Video Edit**: marca (nombre, id, icono, logo), tema `moga`, exportación Lottie y el arreglo de compilación |
| `fa3e3d8` | `PROJECT_MAP.md`: arquitectura, tokens y checkpoint |
| `0e840bd` | De Deathcore: efectos genéricos (23), keyframes, 17 modos de fusión, formas, texto animado, partículas y el tracker de un punto |
| `d862b34` | El estabilizador planar, con detección de cortes y sus herramientas MCP |
| `9288c19` | Las máscaras vectoriales |
| `503faf3` | El 3D: matrices, quaterniones, cámara en perspectiva y capa en el espacio; y los huecos de la auditoría de interfaz |
| `4cbe76c` | Línea de tiempo accesible y navegable con teclado; el panel al día |
| `e3e954a` | La proyección 3D a mano (el filtro de Core Image no sirve) y la profundidad de campo |
| `08bbb49` | Las luces 3D y la rotoscopia, con herramientas propias del tracker |
| `5212ecd` | La fusión 3D en el espacio de la cámara, y el Deshacer que nombra la acción |
| `df3f5e1` | El menú llama *Vector Masks* a la sección |
| `6d383ff` | **El emparentado 3D** (la columna "Parent"), con cadena de cualquier largo; y de paso el fallo del giro en grados |
| `122860c` | El registro del fork al día y el README con lo que añade |
| `4ab6aff` | El panel de herramientas en cuatro pestañas |
| `3962f26` | El icono de la app y el logo en transparencia |
| `57301b0` | El agente de IA maneja todo el programa por MCP |
| `084fc4c` | El registro al día con el panel, el icono y el MCP |
| `6b1d297` | El nombre y el sitio de Moga Video Edit |
| `59c9845` | El proyecto pasa de MogaVideoEdit a Moga Video Edit |
| `e66883b` | El icono del repositorio es el nuestro, y el README ya no dice MogaVideoEdit |
| `e583f78` | La captura del README, ahora de Moga Video Edit |
| `c489d62` | Dos trampas del MCP y de las instancias, anotadas en el mapa |
| `2a16b79` | **Las 42 transiciones de Deathcore** (los 42 tipos del shader `copy.frag`), portadas a Core Image y comprobadas por píxel |
| `4e0fb73` | **La segunda tanda de Deathcore: doce efectos más** (35 en total), comprobados contra el shader por píxel dentro de la app |
| `8fdfa80` | El registro del fork al día con las doce filas que faltaban |
| `585e800` | **La forma de la transición sigue a la imagen, no al lienzo**: con un vertical encajado el iris se comía la imagen (82,8 % visible al 50 % del cruce, sin borde) y el deslizamiento desaparecía (0 %). Medido antes y después en la app |
| `ffeb8ad` | `scripts/install-app.sh`: compilar → limpiar los stubs AppleDouble → firmar en el disco interno → instalar y verificar. Las trampas del volumen externo, en `PROJECT_MAP.md` |
| `92a4526` | **El mate de seguimiento** (como en After Effects): el alfa o la luminancia de otro clip recorta a éste. Cuatro modos, los de Deathcore; verificado por píxeles en la app |
| `89e8858` | **Los proxies** (copias pequeñas para editar el 4K sin que el disco sufra) y **el banco del motor de transiciones en el repo** (`scripts/transitions-bank.sh`, 150 comprobaciones) |
| `2f9a806` · `8f50eeb` | Mapa y registro actualizados con el mate, los proxies, el banco y capturas reales de interfaz |
| `f8d6752` · `0119748` | Banco de comprobación de efectos (`scripts/effects-bank.sh`) y checkpoint en el repo |
| `70786d4` | **Proyección 3D en GPU (`Engine/ProjectiveWarp.swift`)**: `CIKernel` compilado a Metal (export 4K con capa 3D de ~4 min a 4,6 s) |
| `fc4f45c` | Renombrar todo el núcleo, proyecto Xcode y conector MCP de `Editroom` a `MogaVideoEdit` |
| `f1a0d45` | **Videos con canal Alpha, códecs pro y exportación ampliada** (ProRes 4444/HEVC/WebM VP9/GIF/PNG Alpha, DNxHD/HR, CineForm, HAP, AV1, MXF) + **Antigravity en Magic** |
| `cbfa505` | Usar CLI oficial `agy` para Antigravity en Magic y actualizar modelos vigentes de todos los servicios |
| `7401d54` | **Modelos 3D reales** (`.obj`, `.glb`, `.gltf`, `.usdz`, `.dae`, `.stl`, `.abc`) en Metal + **Pen Tool Bézier (`G`)** + **Workspace modular AE/Premiere** + **Source Monitor** + **Keyframes universales (`posZ`, `rotX`, `rotY`, color/máscara)** + **Package Project (`⌘⇧P`)** |
| `85f57ca` | **Motor 3D Unificado estilo After Effects** (binning 3D Metal + SceneKit, cámara One/Two-Node con lentes 36mm y Auto-Focus POI, capas multi-luz `point/spot/directional/ambient` con caída y sombras, `Null 3D`, Material Options, texto 3D extruido, HUD de órbita/vistas en visor) + **Deep Glow + 23 efectos Studio AE 2027 (58 totales)** + **Alineación y Distribución** + **Márgenes de seguridad (`'`, Social Safe, 3×3) y pulido UI** |

### La trampa de Sparkle (sigue viva, ya neutralizada)

La app se auto-actualizaba contra el feed del autor:

```
Info.plist         SUFeedURL = .../Mrbluntec/Moga-Video-Edit/main/appcast.xml
                   SUEnableAutomaticChecks = true
                   SUPublicEDKey = vbFPYYiK4V1vHIpbrWv3a1N7qQwOQVRpeqEuWGmh9QA=
MogaVideoEditApp.swift:83    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Updates.shared.start() }
MogaVideoEditApp.swift:245   Button("Check for Updates…") { Updates.check() }
```

Una compilación propia **sería sustituida por la oficial** en el primer arranque: la
firma del autor es válida para Sparkle. En este fork ya está neutralizado por las tres
vías (`SUEnableAutomaticChecks=false`, sin `Updates.shared.start()`, sin el menú), pero
**si se pierde en un rebase del upstream, hay que reaplicarlo**: es el único cambio
crítico.

Alternativa si algún día queremos actualizaciones propias: generar un par de claves
Sparkle, sustituir `SUPublicEDKey` y `SUFeedURL`, y publicar nuestro `appcast.xml`.

### Otra trampa: la app en marcha puede ser una imagen vieja

El binario en ejecución y el del disco no son siempre el mismo (un relink no reinicia la
app). Antes de dar por buena una prueba, compara la fecha del proceso con la del binario:

```bash
ps -o lstart -p $(pgrep -f "Moga Video Edit")
ls -l "build/Debug/Moga Video Edit.app/Contents/MacOS/MogaVideoEdit"
```

Si el proceso es más viejo que el binario, hay que firmarlo (`codesign`), matarlo y
volver a abrirlo; si no, se estaría probando el código anterior.

---

## Compilar

```bash
./scripts/install-app.sh          # compila, firma, instala en /Applications y abre
```

Lo que hace el script y por qué: en el volumen externo macOS escribe un fichero `._`
junto a cada fichero, y dentro del bundle rompen la firma (`codesign` dice
"Operation not permitted" y la verificación "unsealed contents"): la app instalada
así no arranca. El script limpia el bundle con `dot_clean`, lo firma en un directorio
del **disco interno** y lo instala. A mano, los mismos pasos:

```bash
cd ~/antigravity/MogaVideoEdit
xcodebuild -project MogaVideoEdit.xcodeproj -target MogaVideoEdit -configuration Debug \
           CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build
dot_clean -m "build/Debug/Moga Video Edit.app"          # sólo en volumen externo
codesign --force --deep -s - "build/Debug/Moga Video Edit.app"
open "build/Debug/Moga Video Edit.app"
```

El target (`-target MogaVideoEdit`) deja la app en `build/Debug/`. La variante por *scheme*
(`-scheme MogaVideoEdit -derivedDataPath build`) deja la salida en `build/Build/Products/Debug/`
— son dos rutas distintas y confundirlas hace perder media hora.

El servidor MCP levanta con la app: `MCPServer.port` = 47920 en `127.0.0.1`.
`MogaVideoEdit --mcp` es un puente por stdio que le pasa.

---

## Traer cambios del autor

```bash
git fetch origin
git log --oneline moga..origin/main        # qué hay nuevo
git rebase origin/main                     # o merge, según el caso
```

**Va a chocar.** Upstream toca `UI/TimelineCanvas.swift`, `Model/EditorModel.swift` y
`project.pbxproj`, y las dos primeras son zonas donde MOGA también cambió. El parche de
Sparkle sí aguanta.

---

## Lo que queda (honestamente, 2026-12-05)

- **Verificación visual y de exportación de la última tanda (`85f57ca`):** sombras proyectadas multi-luz y texto 3D extruido en `renderUnifiedScene`, el shader ampliado de `deepGlow`, los 23 nuevos efectos AE, las guías Safe Margins y los botones de Align & Distribute están compilados, limpios y expuestos por MCP, pero falta captura visual / MP4 de prueba específica de esas funciones nuevas en pantalla.
- **Diez shaders de Deathcore pendientes:** `ascii_art`, `bend_it`, `color_wheels`, `mesh_warp`, `uv_warp`, `ripple`, `time_warp`, `time_difference`, `saber` y `pro_fx` (requieren kernels Metal/CPU propios).
- **Suite de pruebas:** viven en el repo `scripts/transitions-bank.sh` y `scripts/effects-bank.sh`, pero no hay target `XCTest`; el `--selftest` sigue tras `MOGA_FULL_SELFTEST`.
- **Tracker de un punto y planar:** estabilizador planar verificado en material real; el tracker de un punto sigue sin rotación/escala del objetivo ni recorte automático al estabilizar.
- **El rebase con el upstream** está pendiente: `moga` va **41 commits por delante** y **18 por detrás** de `upstream/main`.
