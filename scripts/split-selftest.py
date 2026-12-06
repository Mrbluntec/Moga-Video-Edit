#!/usr/bin/env python3
"""Parte el SelfTest en 65 funciones: el type-checker de Swift revisa el cuerpo de una función
como si fuera una sola expresión, y con 3.000 líneas dentro se dispara (medido: 15 GB y el
compilador muerto con "unable to open dependencies file"; partido, 626 MB y compila).

Cada bloque `do { ... }` pasa a ser `private static func testNN(_ selfTest: SelftestContext, _ outDir: URL) async`,
con el estado compartido (medios, proyecto, clips de la cabecera y veredicto) en una clase.
"""
import re
import sys

ruta = sys.argv[1]
s = open(ruta).read()
lineas = s.split("\n")

inicios = [i for i, l in enumerate(lineas) if l == "        do {"]
if not inicios:
    sys.exit("no hay bloques")

bloques = []
for ini in inicios:
    fin = next(i for i in range(ini + 1, len(lineas)) if lineas[i] == "        }")
    bloques.append((ini, fin, lineas[ini:fin + 1]))

# Los que van al contexto tal cual (identificadores a secas).
identificadores = ["ok", "media", "project", "mediaDir"]
# Los clips de la cabecera: se usan como "clip.prop" o dentro de una lista.
clips = ["c1", "c2", "solid", "text", "grade"]

metodos = []
llamadas = {}
for n, (ini, fin, cuerpo) in enumerate(bloques, start=1):
    texto = "\n".join(cuerpo)
    # Lo que el bloque declara (o recibe): eso es suyo y no se toca.
    declarados = set(re.findall(r"\b(?:var|let|func)\s+(\w+)", texto))
    declarados |= set(re.findall(r"\(\s*[^)]*?\b(\w+)\s*[,)]", texto))
    declarados |= set(re.findall(r"\bfor\s+(\w+)\s+in\b", texto))
    for nombre in identificadores:
        if nombre == "s":
            continue  # la 's' se mira aparte (hay bloques con una suya)
        texto = re.sub(r"(?<![\w.])" + nombre + r"(?![\w])(?!\s*:)", "selfTest." + nombre, texto)
    # El video del contexto es opcional (la cabecera puede no encontrar ninguno).
    if "video" not in declarados:
        texto = re.sub(r"(?<![\w.])video(?![\w])(?!\s*:)", "selfTest.video!", texto)
    # Los ajustes de exportacion: hay 's' locales en algunos bloques, asi que sólo se
    # cambian cuando el bloque no declara el suyo.
    if not re.search(r"\b(?:var|let)\s+s\b", texto) and not re.search(r"\bfor\s+s\s+in\b", texto):
        texto = re.sub(r"(?<![\w.\'\u2019\"])s(?![\w])(?!\s*:)", "selfTest.s", texto)
    for nombre in clips:
        if nombre in declarados:
            continue
        texto = re.sub(r"(?<![\w.])" + nombre + r"(?=\.)", "selfTest." + nombre, texto)
        texto = re.sub(r"([\[(,]\s*)" + nombre + r"(?=\s*[,\])])", r"\1selfTest." + nombre, texto)
    lineas_b = texto.split("\n")
    assert lineas_b[0].strip() == "do {", lineas_b[0]
    lineas_b = lineas_b[1:-1]
    cuerpo2 = "\n".join(l[4:] if l.startswith("    ") else l for l in lineas_b)
    metodos.append(f"""    /// MOGA: prueba {n} del arnés, en su propia función: el type-checker de Swift no puede
    /// con el cuerpo entero en una sola (medido: 15 GB y el compilador muerto).
    private static func test{n:02d}(_ selfTest: SelftestContext, _ outDir: URL) async {{
{cuerpo2}
    }}
""")
    llamadas[ini] = f"        await test{n:02d}(selfTest, outDir)"

nuevas = []
i = 0
while i < len(lineas):
    if i in llamadas:
        nuevas.append(llamadas[i])
        i = next(fin for (ini, fin, _) in bloques if ini == i) + 1
        continue
    nuevas.append(lineas[i])
    i += 1
texto = "\n".join(nuevas)

# --- La cabecera: el estado compartido pasa al contexto ---------------------------------------
texto = texto.replace("""        let media = MediaStore()
        var project = Project()""",
"""        let selfTest = SelftestContext(mediaDir: mediaDir)
        let media = selfTest.media""")
texto = texto.replace("""        guard let video = project.assets.first(where: { $0.kind == .video && $0.hasAudio }) else {
            log("SELFTEST FAIL no video asset")
            return
        }""",
"""        guard let video = selfTest.project.assets.first(where: { $0.kind == .video && $0.hasAudio }) else {
            log("SELFTEST FAIL no video asset")
            return
        }
        selfTest.video = video""")
texto = texto.replace("""        let v1 = project.videoTracks[0].id, v2 = project.videoTracks[1].id
        let a1 = project.audioTracks[0].id, a2 = project.audioTracks[1].id""",
"""        let v1 = selfTest.project.videoTracks[0].id, v2 = selfTest.project.videoTracks[1].id
        let a1 = selfTest.project.audioTracks[0].id, a2 = selfTest.project.audioTracks[1].id
        selfTest.v1 = v1; selfTest.v2 = v2; selfTest.a1 = a1; selfTest.a2 = a2""")

# --- Todo el cuerpo de run() usa el contexto ---------------------------------------------------
inicio_run = texto.index("    static func run(mediaDir: URL, outDir: URL) async {")
fin_run = texto.index('        #else\n        log("SELFTEST omitido', inicio_run)
cuerpo_run = texto[inicio_run:fin_run]
# Los ajustes de exportacion de la cabecera: se cambian con textos literales, porque 's' es un
# nombre muy usado (los ayudantes de dentro tienen los suyos).
for antes, despues in [
        ("var s = ExportSettings()", "selfTest.s = ExportSettings()"),
        ("s.codec = .hevc", "selfTest.s.codec = .hevc"),
        ("s.quality = .web", "selfTest.s.quality = .web"),
        ("s.height = 2160", "selfTest.s.height = 2160"),
        ("s.height = 360", "selfTest.s.height = 360"),
        ("s.includeAudio = false", "selfTest.s.includeAudio = false"),
        ("s.format = .wav", "selfTest.s.format = .wav"),
        ]:
    cuerpo_run = re.sub(r"(?<![\w.])" + re.escape(antes), despues, cuerpo_run)
cuerpo_run = cuerpo_run.replace(", media, s, to:", ", media, selfTest.s, to:")
# Una 's' suelta dentro de un texto con interpolacion ("...))s) ramp=").
cuerpo_run = cuerpo_run.replace("))selfTest.s) ramp=", "))s) ramp=")
# Las sueltas ("s = ExportSettings()"), que no son declaraciones.
cuerpo_run = re.sub(r"(?m)^(\s*)s = ExportSettings\(\)", r"\1selfTest.s = ExportSettings()", cuerpo_run)
# En la cabecera, 'mediaDir' y 'video' son suyos (los pasa al contexto): no se renombran.
for nombre in identificadores:
    if nombre == "mediaDir":
        continue
    cuerpo_run = re.sub(r"(?<![\w.])" + nombre + r"(?![\w])(?!\s*:)", "selfTest." + nombre, cuerpo_run)
for nombre in clips:
    # Las declaraciones de la cabecera son asignaciones al contexto, no declaraciones.
    cuerpo_run = re.sub(r"^(\s*)var " + nombre + r" = ", r"\1selfTest." + nombre + " = ", cuerpo_run, flags=re.M)
    cuerpo_run = re.sub(r"(?<![\w.])" + nombre + r"(?![\w])", "selfTest." + nombre, cuerpo_run)
cuerpo_run = cuerpo_run.replace("        var selfTest.project = selfTest.project\n", "")
# Las declaraciones de la cabecera son asignaciones al contexto (no declaraciones).
cuerpo_run = cuerpo_run.replace("        let selfTest.media = selfTest.media", "        let media = selfTest.media")
cuerpo_run = cuerpo_run.replace("        var selfTest.ok = true", "        selfTest.ok = true")
texto = texto[:inicio_run] + cuerpo_run + texto[fin_run:]
texto = texto.replace('log(ok ? "SELFTEST OK" : "SELFTEST FAIL")', 'log(selfTest.ok ? "SELFTEST OK" : "SELFTEST FAIL")')

# --- La clase del estado compartido -----------------------------------------------------------
clase = """    /// MOGA: el estado que comparten las pruebas del arnés (los medios, el proyecto de la
    /// cabecera, sus clips y el veredicto). Va en una clase para que cada prueba sea su propia
    /// función: el type-checker de Swift revisa el cuerpo de una función como si fuera una sola
    /// expresión, y con 3.000 líneas dentro se dispara.
    private final class SelftestContext {
        let media: MediaStore
        let mediaDir: URL
        var project: Project
        var video: MediaAsset?
        var ok: Bool
        var s: ExportSettings
        // Los clips de la cabecera: aquí sólo hay rellenos válidos (la cabecera los pondrá).
        var c1: Clip, c2: Clip, solid: Clip, text: Clip
        var grade: ColorGrade
        var v1: UUID, v2: UUID, a1: UUID, a2: UUID
        @MainActor init(mediaDir: URL) {
            self.mediaDir = mediaDir
            media = MediaStore()
            project = Project()
            ok = true
            s = ExportSettings()
            c1 = Clip(trackID: UUID(), kind: .video, start: 0, duration: 1)
            c2 = Clip(trackID: UUID(), kind: .video, start: 0, duration: 1)
            solid = Clip(trackID: UUID(), kind: .solid, start: 0, duration: 1)
            text = Clip(trackID: UUID(), kind: .text, start: 0, duration: 1)
            grade = ColorGrade()
            v1 = UUID(); v2 = UUID(); a1 = UUID(); a2 = UUID()
        }
    }

"""
ancla_run = "    static func run(mediaDir: URL, outDir: URL) async {"
texto = texto.replace(ancla_run, clase + ancla_run)

# --- Los métodos, detrás de run() ---------------------------------------------------------------
cierre = texto.rindex("}\n")
texto = texto[:cierre] + "\n" + "\n".join(metodos) + texto[cierre:]

# --- Las declaraciones con varias ataduras ------------------------------------------------------
def partir_declaraciones(t: str) -> str:
    salida = []
    for l in t.split("\n"):
        if re.search(r", selfTest\.\w+ = ", l) and (l.lstrip().startswith("let ") or l.lstrip().startswith("var ")):
            m = re.search(r", selfTest\.\w+ = ", l)
            cabeza, resto = l[:m.start()], l[m.start() + 2:]
            partes, prof, actual = [], 0, ""
            for ch in resto:
                if ch in "([{": prof += 1
                elif ch in ")]}": prof -= 1
                if ch == "," and prof == 0:
                    partes.append(actual); actual = ""
                else:
                    actual += ch
            if actual.strip(): partes.append(actual)
            sangria = cabeza[:len(cabeza) - len(cabeza.lstrip())]
            salida.append(cabeza)
            for parte in partes:
                salida.append(sangria + parte.strip())
        else:
            salida.append(l)
    return "\n".join(salida)

texto = partir_declaraciones(texto)

open(ruta, "w").write(texto)
print(f"partidos {len(metodos)} bloques")
