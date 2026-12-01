# MOGA-CHANGES — copia de trabajo del fork

Copia local de **Editroom** para la agencia MogaGod. No es un fork público en GitHub:
es una copia de trabajo con historial completo, lista para modificarse.

| | |
|---|---|
| Upstream | https://github.com/robbietilton/Editroom |
| Commit fijado | `e921fc7` — *Publish update feed for Editroom 1.2.2* (2026-11-30) |
| Versión | 1.2.2 (build 23) |
| Historial | 507 commits |
| Licencia | MIT — © 2026 Wonder Assembly LLC |
| Rama de trabajo | `moga` (creada sobre `main`, sin cambios aplicados todavía) |

La licencia MIT permite modificar y redistribuir. Obligación única: conservar el aviso
de copyright y la licencia en las copias que se distribuyan. Para uso interno no hay
obligación de publicar nada.

---

## Estado actual: no compila en esta máquina

`xcodebuild` no existe. Solo están las Command Line Tools:

```
xcode-select -p  →  /Library/Developer/CommandLineTools
```

Editar y compilar exige **Xcode 26** (App Store, ~15 GB). Sin él, el repositorio es
solo lectura de código: se puede estudiar, no reconstruir.

---

## Trampa previa a cualquier compilación: Sparkle

La app se auto-actualiza contra el feed del autor:

```
Info.plist         SUFeedURL = .../robbietilton/Editroom/main/appcast.xml
                   SUEnableAutomaticChecks = true
                   SUPublicEDKey = vbFPYYiK4V1vHIpbrWv3a1N7qQwOQVRpeqEuWGmh9QA=
EditroomApp.swift:83    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Updates.shared.start() }
EditroomApp.swift:245   Button("Check for Updates…") { Updates.shared.check() }
```

Una compilación propia **sería sustituida por la oficial** en el primer arranque: la
firma del autor es válida para Sparkle. Hay que neutralizarlo antes de construir.

**Parche mínimo (una línea).** En `Editroom/App/EditroomApp.swift`, eliminar la llamada
de la línea 83:

```swift
// antes
DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Updates.shared.start() }
// después: nada. El menú «Check for Updates…» queda inerte (updater == nil).
```

Comprobación de que no hay otra vía: `Updates.active` ya excluye los arranques con
cualquier argumento que empiece por `--`, así que lanzar la app como `Editroom --moga`
también evita el updater sin tocar código. Sirve de plan B, pero no cubre el doble clic.

Alternativa si algún día queremos actualizaciones propias: generar un par de claves
Sparkle, sustituir `SUPublicEDKey` y `SUFeedURL`, y publicar nuestro `appcast.xml`.
No hace falta para uso interno.

---

## Plan de cambios, por orden de retorno

**Nivel 0 — sin compilar.** Presets de export, LUTs de marca, proyecto-plantilla,
atajos. Vive fuera del repo (`ai-agency-core/integrations/editroom/`), no aquí.

**Nivel 1 — envoltorio MCP.** No toca este repositorio. Un servidor Node que se pone
delante de las 44 herramientas de Editroom y añade verbos de la casa. Inmune a las
actualizaciones del autor. **Es la vía recomendada.**

**Nivel 2 — cambios en el editor.** Solo si se instala Xcode. Candidatos, por coste
creciente:

1. Neutralizar Sparkle (línea 83). *Obligatorio antes de cualquier build.*
2. `CFBundleIdentifier` y nombre propios, para que la app de la agencia no colisione
   con la oficial instalada en `/Applications`.
3. UI en español. **Caro**: la app no tiene un solo `.lproj`; las cadenas están
   incrustadas en 86 archivos Swift. No es una traducción, es una refactorización.
4. Herramientas MCP propias dentro de `Editroom/MCP/MCPTools.swift` (114 KB, un solo
   archivo). Aditivo y de bajo riesgo, pero obliga a mantener el fork.

Nota de tamaño: ≈2,2 MB de Swift en 86 archivos, y cinco archivos concentran el 40 %
del código (`SelfTest` 240 KB, `InspectorView` 187 KB, `EditorModel` 166 KB,
`TimelineCanvas` 119 KB, `MCPTools` 114 KB). Personalizable en los bordes, caro en el núcleo.

---

## Compilar (cuando haya Xcode)

```bash
cd ~/Antigravity/Editroom
xcodebuild -project Editroom.xcodeproj -scheme Editroom -configuration Release \
           -derivedDataPath build CODE_SIGN_IDENTITY="-" build
open build/Build/Products/Release/Editroom.app
```

Firma ad-hoc (`-`) suficiente para uso local. Para distribuir haría falta Developer ID
y notarización, como en `scripts/release.sh`.

---

## Traer cambios del autor

```bash
git fetch origin
git log --oneline moga..origin/main        # qué hay nuevo
git rebase origin/main                     # o merge, según el caso
```

Si el parche de Sparkle se pierde en el rebase, reaplicarlo (línea 83). Es el único
cambio crítico.
