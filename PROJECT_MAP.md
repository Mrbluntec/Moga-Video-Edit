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

## Decisiones y trampas

- **No renombrar el ejecutable ni el módulo `Editroom`:** los scripts de conexión con agentes (`MCP/AgentConnect.swift`) lo buscan por ese nombre. Tampoco el servidor MCP `editroom`.
- **Sparkle desactivado** (`SUEnableAutomaticChecks=false`, sin `Updates.shared.start()`, sin menú "Check for Updates…"). Si se pierde en un rebase del upstream, reaplicarlo o el Editroom oficial sustituye esta compilación.
- **Compilar:** `xcodebuild -project Editroom.xcodeproj -scheme Editroom -configuration Debug -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO build`, luego `codesign --force --deep -s - "build/Build/Products/Debug/Moga Video Edit.app"`. Requiere Xcode con licencia aceptada. `build/` está ignorado por git.
- **Lottie no puede expresar** video, audio, efectos, transiciones, contorno/sombra de texto ni subtítulos: se avisan, no se descartan en silencio.
- Origen de las funciones nuevas: `~/antigravity/DeathcoreDesktop` (C++/Vulkan/Qt). No se copia código: se porta la lógica a Swift.

## Checkpoint ejecutivo

**Completado** (commit `ea75e6c` en `moga`): marca, tema, icono, logo en pantallas, Lottie, Sparkle fuera, arreglo de compilación.

**Sin comprobar:** exportación de imágenes a Lottie; menú Export Lottie con clics reales; clips de audio con el verde nuevo; Ajustes, cuadro de exportar y menús con el tema nuevo; edición, importación y exportación de video con la app compilada; refresco del icono en Dock/Finder.

**Siguiente decisión:** qué función de Deathcore traer después. Candidatas, de menor a mayor coste: modos de fusión, *looks* (24) y glows como efectos Metal/CoreImage; máscaras vectoriales; tracker de un punto; 3D (capas y cámara). Opcional: herramienta MCP `export_lottie` en `MCP/MCPTools.swift` (archivo único de 114 KB).
