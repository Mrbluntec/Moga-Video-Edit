# MOGA-CHANGES — Moga Video Edit

**Moga Video Edit** es la versión de la agencia MogaGod del editor **MogaVideoEdit** de Wonder
Assembly: el mismo programa, con su marca, su tema y las funciones que le faltaban.

| | |
|---|---|
| Upstream | https://github.com/Mrbluntec/Moga-Video-Edit (remoto `upstream`) |
| Repositorio de la agencia | https://github.com/Mrbluntec/Moga-Video-Edit (remoto `origin`, público) |
| Commit fijado | `e921fc7` — *Publish update feed for MogaVideoEdit 1.2.2* (2026-11-30) |
| Versión | 1.2.2 (build 23) |
| Licencia | MIT — © 2026 Wonder Assembly LLC |
| Rama de trabajo | `moga` — 25 commits por delante de `upstream/main`, que está 18 por detrás |
| Nombre de la app | **Moga Video Edit** (id `com.moga.VideoEdit`; el ejecutable y el módulo siguen siendo `MogaVideoEdit`) |
| Toolchain | Xcode 27.2 (build 27B52) · Swift 5 · SwiftUI + AppKit |

La licencia MIT permite modificar y redistribuir. Obligación única: conservar el aviso
de copyright y la licencia en las copias que se distribuyan.

---

## Estado real (2026-12-03)

**Compila, corre y responde.** El fork ya no es un plan:

- `xcodebuild` funciona (Xcode 27.2 instalado con licencia aceptada).
- La app arranca, y su servidor MCP expone **71 herramientas** en `127.0.0.1:47920`.
  Un agente puede montar la línea de tiempo, medir fotogramas y exportar sin tocar la interfaz.
  Además de los catálogos (efectos, formas, animaciones de texto, partículas, transiciones,
  estilos y modos de fusión), maneja la ventana, los proyectos, los ajustes y Magic.
- Todo lo portado de Deathcore está **verificado por píxeles dentro de la app**, no por
  compilación. El detalle de cada pieza —qué se vio y qué no— está en `PROJECT_MAP.md`.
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
| `2a16b79` | **Las 41 transiciones de Deathcore**, portadas a Core Image y comprobadas por píxel |
| `4e0fb73` | **La segunda tanda de Deathcore: doce efectos más** (35 en total), comprobados contra el shader por píxel dentro de la app |
| `8fdfa80` | El registro del fork al día con las doce filas que faltaban |
| `585e800` | **La forma de la transición sigue a la imagen, no al lienzo**: con un vertical encajado el iris se comía la imagen (82,8 % visible al 50 % del cruce, sin borde) y el deslizamiento desaparecía (0 %). Medido antes y después en la app |
| (este) | `scripts/install-app.sh`: compilar → limpiar los stubs AppleDouble → firmar en el disco interno → instalar y verificar. Las trampas del volumen externo, en `PROJECT_MAP.md` |
| `92a4526` | **El mate de seguimiento** (como en After Effects): el alfa o la luminancia de otro clip recorta a éste. Cuatro modos, los de Deathcore; verificado por píxeles en la app |
| `89e8858` | **Los proxies** (copias pequeñas para editar el 4K sin que el disco sufra) y **el banco del motor de transiciones en el repo** (`scripts/transitions-bank.sh`, 150 comprobaciones) |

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

## Lo que queda (honestamente)

- **De la interfaz nueva ya se ha visto en pantalla bastante más** (2026-12-03): la
  galería de transiciones, la sección **3D** (con *Parent*), la del **tracker**
  (Analyze camera again / Stabilize / Attach to…) y la de **cámara** (posición,
  profundidad, campo de visión y profundidad de campo). El truco: `screencapture -l<id>`
  captura una ventana aunque esté tapada, y la **Accessibility API**
  (`AXUIElementCreateApplication`) devuelve el árbol completo de la app SwiftUI, así que
  se pulsan sus botones sin ratón. Lo que **sigue sin verse**: el arrastre de vértices
  de una máscara vectorial y el botón *Stabilize* sobre una toma real.
- **Las comprobaciones del motor de transiciones ya viven en el repo**
  (`scripts/transitions-bank.sh`, 150 comprobaciones por píxel, sobre el motor tal cual
  está en la app). Lo que **sigue sin haber**: una suite de pruebas del resto (un solo
  target, ningún XCTest) y el `--selftest` de la app, que en esta máquina no compila
  (el compilador se queda sin memoria con ese cuerpo de 3.000 líneas; en el repo está
  detrás de `MOGA_FULL_SELFTEST`).
- **Exportar con los sistemas nuevos, comprobado** (2026-12-03): una capa 3D girada con
  máscara vectorial sale en el MP4 igual que en el visor (media 4,3 contra 4,2), y las
  claves del estabilizador también viajan (los dos exports son distintos). La proyección
  3D va por CPU: en el visor (640×360) no se nota, pero en una exportación 4K con capas
  3D irá lenta.
- **El tracker con material sintético no encuentra nada que corregir** (medido): un
  recorte con ruido da 91 «cortes» falsos en 4 s, y con un degradado liso no hay textura
  que seguir. Con material real (un comercial) sí: el estabilizador planar ya está
  medido contra él.
- **El tracker de un punto** sigue sin cubrir: rotación y escala del objetivo, recorte
  automático al estabilizar.
- **El rebase con el upstream** está pendiente, y con él la decisión de qué hacer con
  los 25 commits que tiene detrás.
