# Moga Video Edit → Windows: terreno preparado

Estado: inventario y plan. **No se ha compilado nada en Windows.**

## Punto de partida (medido)

65.436 líneas Swift. Dependencias de Apple por archivo importador (las líneas se solapan entre filas):

| Framework | Archivos | Líneas de esos archivos | Equivalente en Windows |
|---|---|---|---|
| AppKit | 42 | 39.250 | ninguno: se reescribe |
| SwiftUI | 23 | 26.824 | ninguno: se reescribe |
| AVFoundation / AVKit | 29 / 1 | 21.783 | FFmpeg + Media Foundation |
| Core Image | 23 | 9.743 | shaders propios (Vulkan / D3D12) |
| Metal / MetalFX | 3 / 1 | 2.396 | Vulkan / D3D12 |
| SceneKit / ModelIO | 1 / 1 | 1.106 | motor 3D propio |
| Vision, Speech, FoundationModels | 5, 1, 2 | — | ONNX Runtime, Whisper/Vosk, LLM externo |

Sólo importan Foundation unas 8.000 líneas (≈12 %): buena parte de `Model/` (keyframes, máscaras,
formas, rampas, subtítulos), la lógica local de `Magic/`, `MCPCatalog`, `Limiter` y `FCPXMLExporter`.
Son **candidatas** a portarse; no se ha comprobado que compilen aisladas.

Conclusión sin anestesia: Swift existe en Windows, pero la interfaz y el motor de esta app no. Un
"port" de este código es una reescritura de cerca del 85 %.

## Las tres rutas

| Ruta | Qué es | A favor | En contra |
|---|---|---|---|
| **A. Converger en Deathcore Studio** (recomendada) | Llevar a Deathcore (C++20 · Qt Quick · Vulkan · FFmpeg) lo que Moga tiene de más, y abrir proyectos `.mogaproj` allí | Ya funciona en Windows: instalador, pruebas 40/40 y export por GPU en AMD y NVIDIA (10 y 11-dic, `docs/estado-windows.md` de Deathcore); núcleo sin GPU separado | La rama `nucleo-interfaz-20261214` compila en CI pero no se ha abierto en un PC Windows; AGPL-3.0; Moga para Mac y Deathcore siguen siendo dos bases |
| B. Reescribir Moga en multiplataforma | Nueva app con la identidad Moga | Marca propia en ambos sistemas | Meses de trabajo para repetir lo que Deathcore ya hizo |
| C. Núcleo Swift + interfaz nativa de Windows | Compartir `Model/` en Swift | Reutiliza la lógica | Dos interfaces, dos motores y herramientas inmaduras |

## El contrato entre plataformas: el formato de proyecto

`.mogaproj` (y `.room`) es JSON: `SavedDocument { version: 1, project: Project }`
(`Model/EditorModel.swift`, `Model/Project.swift`). Trampas para quien lo lea fuera de Swift:

- `captionFixes` es un diccionario con claves `UUID`: Swift lo escribe como **array plano**
  `[clave, valor, clave, valor…]`, no como objeto.
- `assets[].bookmark` es un marcador de seguridad de macOS en base64: ignorarlo.
- `assets[].path` es absoluto y de macOS; usar `relativePath` respecto a la carpeta del proyecto.
- `videoTracks[0]` es la pista inferior (V1); `audioTracks[0]` es la superior (A1).
- Los campos opcionales ausentes significan "como antes" (`hdr` nil = SDR Rec.709).
- Los looks de Color Match viven como `.cube` en `~/Library/Application Support`: no viajan con el
  proyecto salvo que se empaquete.

## Orden de trabajo para la ruta A

1. Fijar el contrato: proyectos `.mogaproj` de muestra (uno por función) y su render de referencia.
2. Importador `.mogaproj` en `core/serialize` de Deathcore, probado sin GPU.
3. Tabla de paridad: efectos, transiciones, 3D, máscaras y herramientas MCP.
4. Probar en el PC Windows la rama `nucleo-interfaz-20261214` antes de fusionarla.
5. Portar sólo lo que la tabla marque como ausente.

## Decisión tomada (2026-12-14): reescritura desde cero

El Señor eligió una app nueva e independiente con identidad Moga (C++20 · Qt 6 · FFmpeg), en
[`windows/`](../windows/README.md). No toma código de Deathcore, así que sigue bajo MIT. Las tablas
anteriores quedan como registro de las opciones evaluadas.

Tramos: (1) abrir y guardar proyectos y ver el timeline; (2) decodificación FFmpeg y vista previa;
(3) reproducción con audio; (4) edición y deshacer; (5) exportación — **1 a 5 hechos en una primera
versión**, probados en Mac, sin compilar en Windows. (6) efectos, máscaras, 3D, subtítulos y MCP —
pendiente. Detalle del alcance en [`windows/README.md`](../windows/README.md).
