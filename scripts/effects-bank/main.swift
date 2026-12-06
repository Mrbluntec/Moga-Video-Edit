import CoreImage
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MOGA: el banco de los efectos. Compila el catálogo real del editor (FXLibrary.swift +
// FXLibraryDeathcore.swift + Model/FX.swift) y comprueba cada efecto: que cambie la imagen, que
// no rompa el alfa, y que los valores dados por el shader de Deathcore.
// No es parte de la app: lo compila scripts/effects-bank.sh con los mismos ficheros.

let outDir = URL(fileURLWithPath: FileManager.default.temporaryDirectory.path).appendingPathComponent("fxbank")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let context: CIContext = {
    let options: [CIContextOption: Any] = [
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull(),
        .cacheIntermediates: false,
    ]
    return CIContext(options: options)
}()

let size = CGSize(width: 320, height: 180)
let rect = CGRect(origin: .zero, size: size)

func pixels(_ image: CIImage) -> [UInt8] {
    var buf = [UInt8](repeating: 0, count: Int(size.width * size.height * 4))
    buf.withUnsafeMutableBytes { p in
        context.render(image, toBitmap: p.baseAddress!, rowBytes: Int(size.width * 4),
                       bounds: rect, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
    return buf
}

func writePNG(_ image: CIImage, _ name: String, _ canvas: CGSize? = nil) {
    guard let cg = context.createCGImage(image, from: CGRect(origin: .zero, size: canvas ?? size)) else { return }
    let url = outDir.appendingPathComponent("\(name).png")
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, cg, nil)
    CGImageDestinationFinalize(dest)
}

/// Un degradado rojo→azul, un radial blanco→negro y dos cuadrados: color variado y bordes limpios.
func sample() -> CIImage {
    let grad = CIFilter(name: "CILinearGradient", parameters: [
        "inputPoint0": CIVector(x: 0, y: 0),
        "inputPoint1": CIVector(x: size.width, y: 0),
        "inputColor0": CIColor(red: 0.95, green: 0.15, blue: 0.15),
        "inputColor1": CIColor(red: 0.15, green: 0.35, blue: 0.95),
    ])!.outputImage!.cropped(to: rect)
    let radial = CIFilter(name: "CIRadialGradient", parameters: [
        "inputCenter": CIVector(x: size.width * 0.72, y: size.height * 0.66),
        "inputRadius0": 0,
        "inputRadius1": size.height * 0.45,
        "inputColor0": CIColor(red: 1, green: 1, blue: 1),
        "inputColor1": CIColor(red: 0, green: 0, blue: 0),
    ])!.outputImage!.cropped(to: rect)
    var img = radial.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: grad]).cropped(to: rect)
    func square(_ x: Double, _ y: Double, _ c: CIColor) -> CIImage {
        CIImage(color: c).cropped(to: CGRect(x: x, y: y, width: 46, height: 46))
    }
    img = square(16, 16, CIColor(red: 0.1, green: 0.9, blue: 0.2)).composited(over: img)
    img = square(size.width - 62, size.height - 62, CIColor(red: 0.95, green: 0.9, blue: 0.1)).composited(over: img)
    return img.cropped(to: rect)
}

let base = sample()
let basePx = pixels(base)
var failures: [String] = []

writePNG(base, "00-base")
print("catálogo: \(FXLibrary.all.count) efectos en total (\(FXLibrary.core.count) antiguos + \(FXLibraryDeathcore.defs.count) nuevos)")

// MARK: - Cada efecto del catálogo cambia algo y no toca el alfa
//
// MOGA: se comprueba TODOS, no sólo los de Deathcore: un efecto que no se ve es un efecto roto.

// MOGA: los efectos que cambian el alfa a propósito (las máscaras y el unmultiply): para ellos el
// alfa es el efecto, no un fallo.
let tocanAlfa: Set<String> = ["unmult", "linearWipe", "venetianBlinds", "fractalNoise", "dropShadow"]
// MOGA: una imagen con alfa (para la sombra, que sólo se ve detrás de una capa con canal alfa).
let conAlfa: CIImage = {
    let sq = CIImage(color: CIColor(red: 0.9, green: 0.4, blue: 0.1, alpha: 1)).cropped(to: CGRect(x: 40, y: 30, width: 90, height: 70))
    return sq
}()

for def in FXLibrary.all {
    guard var inst = FXLibrary.newInstance(def.kind) else {
        failures.append("\(def.kind): newInstance devolvió nil")
        continue
    }
    // El mezclador de canales es neutro de serie: se mezcla de otra manera para verlo.
    if def.kind == "channelMixer" {
        inst.values["rr"] = 0
        inst.values["rg"] = 100
        inst.values["gg"] = 0
        inst.values["gr"] = 100
    }
    // La sombra sale detrás de una capa con alfa: se le da una, y separada de sobra para que se vea
    // (con la distancia de serie, sobre una imagen de 180 px, la sombra es de tres píxeles).
    if def.kind == "dropShadow" {
        inst.values["distance"] = 120
        inst.values["softness"] = 40
    }
    let fuente = def.kind == "dropShadow" ? conAlfa : base
    let referencia = def.kind == "dropShadow" ? pixels(conAlfa) : basePx
    let out = FXLibrary.apply(inst, to: fuente, time: 1.3)
    let outPx = pixels(out)
    writePNG(out, def.kind)
    var delta = 0.0
    var alphaBroken = false
    var diferencias: [Double] = []
    for i in stride(from: 0, to: min(outPx.count, referencia.count), by: 4) {
        // MOGA: el alfa también cuenta: una sombra es negra sobre fondo transparente, así que sólo
        // se nota en el alfa.
        let d = (abs(Double(outPx[i]) - Double(referencia[i])) + abs(Double(outPx[i + 1]) - Double(referencia[i + 1]))
               + abs(Double(outPx[i + 2]) - Double(referencia[i + 2])) + abs(Double(outPx[i + 3]) - Double(referencia[i + 3]))) / 4
        delta += d
        if outPx[i + 3] != referencia[i + 3] { alphaBroken = true }
        diferencias.append(d)
    }
    delta /= Double(referencia.count / 4)
    // MOGA: una deformación mueve la imagen sin cambiar el promedio, así que también se mira el
    // percentil 99 de la diferencia (con la media sola, los efectos que desplazan pasaban por alto).
    diferencias.sort()
    let p99 = diferencias.isEmpty ? 0 : diferencias[min(diferencias.count - 1, Int(Double(diferencias.count) * 0.99))]
    let changed = delta > 0.15 || p99 > 5
    if !changed { failures.append("\(def.kind): la imagen no cambió (delta medio \(String(format: "%.2f", delta)), p99 \(String(format: "%.1f", p99)))") }
    let rompeAlfa = alphaBroken && !tocanAlfa.contains(def.kind)
    if rompeAlfa { failures.append("\(def.kind): cambió el alfa") }
    let marcaCambia = changed ? "cambia" : "NO CAMBIA"
    let marcaAlfa = rompeAlfa ? "  ALFA ROTO" : ""
    print("\(def.kind.padding(toLength: 16, withPad: " ", startingAt: 0))  delta \(String(format: "%6.2f", delta))  p99 \(String(format: "%6.1f", p99))  \(marcaCambia)\(marcaAlfa)")
}

// MARK: - Comprobaciones con nombre: un color sólido y la cuenta del shader
//
// La cuenta del shader de Deathcore, transcrita aquí aparte, es el patrón: si la tabla que aplica el editor
// devuelve lo mismo (con el redondeo de una tabla de 32 niveles), el port es fiel.

func solid(_ r: Double, _ g: Double, _ b: Double) -> CIImage {
    CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: rect)
}
func probe(_ kind: String, _ r: Double, _ g: Double, _ b: Double, _ values: [String: Double] = [:]) -> (Double, Double, Double) {
    guard var inst = FXLibrary.newInstance(kind) else { return (-1, -1, -1) }
    for (k, v) in values { inst.values[k] = v }
    let px = pixels(FXLibrary.apply(inst, to: solid(r, g, b), time: 1.3))
    return (Double(px[0]) / 255, Double(px[1]) / 255, Double(px[2]) / 255)
}
func near(_ a: Double, _ b: Double, _ tol: Double = 0.012) -> Bool { abs(a - b) <= tol }
func check(_ name: String, _ ok: Bool, _ detail: String) {
    print("\(ok ? "PASA " : "FALLA") \(name): \(detail)")
    if !ok { failures.append("\(name): \(detail)") }
}
func check3(_ name: String, _ got: (Double, Double, Double), _ want: (Double, Double, Double), _ tol: Double = 0.012) {
    let ok = near(got.0, want.0, tol) && near(got.1, want.1, tol) && near(got.2, want.2, tol)
    print("\(ok ? "PASA " : "FALLA") \(name): \(String(format: "%.3f %.3f %.3f", got.0, got.1, got.2)) vs \(String(format: "%.3f %.3f %.3f", want.0, want.1, want.2))")
    if !ok { failures.append("\(name): \(got) en vez de \(want)") }
}

// sepia: 0.393/0.769/0.189 sobre el rojo.
check3("sepia", probe("sepia", 1, 0, 0), (0.393, 0.349, 0.272))
// channelShuffle: R←G, G←B, B←R, y el otro sentido.
check3("channelShuffle", probe("channelShuffle", 1, 0, 0), (0, 0, 1))
check3("channelShuffle invertido", probe("channelShuffle", 1, 0, 0, ["order": 1]), (0, 1, 0))
// dayNight: el blanco sale azul de luna.
check3("dayNight", probe("dayNight", 1, 1, 1), (pow(0.269, 1.35), pow(0.545, 1.35), 1.0))
// infrared: el verde sale blanco, el azul sale negro.
check3("infrared verde", probe("infrared", 0, 1, 0), (1, 1, 1))
check3("infrared azul", probe("infrared", 0, 0, 1), (0, 0, 0))
// filmPortra: los negros suben a 0.04 (el pie levantado del film).
check3("filmPortra negros", probe("filmPortra", 0, 0, 0), (0.04, 0.04, 0.04))
// cinematic: sombras al turquesa, altas luces a la naranja.
check3("cinematic sombras", probe("cinematic", 0, 0, 0), (0, 0, 0.0464))
check3("cinematic luces", probe("cinematic", 1, 1, 1), (1, 1, (0.94 - 0.5) * 1.08 + 0.5))
// animeLook: satura de más.
check3("animeLook", probe("animeLook", 0.8, 0.2, 0.2), (pow(0.9678, 0.9), pow(0.1282, 0.9), pow(0.1282, 0.9)))

// Los que son espaciales: no se comprueban con un color, sino con diferencias de píxel.
func render(_ kind: String, _ values: [String: Double] = [:], time: Double = 1.3) -> [UInt8] {
    guard var inst = FXLibrary.newInstance(kind) else { return basePx }
    for (k, v) in values { inst.values[k] = v }
    return pixels(FXLibrary.apply(inst, to: base, time: time))
}
func totalDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
    var d = 0.0
    for i in stride(from: 0, to: min(a.count, b.count), by: 4) { d += abs(Double(a[i]) - Double(b[i])) }
    return d
}

// Echo: hay estela, pero la imagen no se quema.
let echo = render("echo", ["echoes": 4, "offset": 25, "decay": 50, "start": 60])
let echoMean = (stride(from: 0, to: echo.count, by: 4).reduce(0.0) { $0 + Double(echo[$1]) }) / Double(echo.count / 4)
check("echo", totalDiff(echo, basePx) > 5000 && echoMean < 215, "diferencia \(Int(totalDiff(echo, basePx))), rojo medio \(Int(echoMean))")

// Roughen: la imagen se rompe (el ruido mueve los píxeles de verdad).
let rough = render("roughen", ["grain": 30, "strength": 70])
check("roughen", totalDiff(rough, basePx) > 5000, "diferencia \(Int(totalDiff(rough, basePx)))")

// Glow: las luces se derraman sin quemar el resto.
let glow = render("deepGlow", ["threshold": 70, "radius": 40])
check("deepGlow", totalDiff(glow, basePx) > 1000, "diferencia \(Int(totalDiff(glow, basePx)))")

// Split RGB: el rojo y el azul se separan.
let split = render("rgbSplit", ["split": 90])
var splitChanged = 0
for i in stride(from: 0, to: split.count, by: 4) where abs(Double(split[i + 2]) - Double(basePx[i + 2])) > 12 { splitChanged += 1 }
check("rgbSplit", splitChanged > 500, "\(splitChanged) píxeles con el azul desplazado")

// VHS: las bandas se mueven y salen líneas de barrido.
let vhs = render("glitchVHS", ["split": 80, "lines": 60])
check("glitchVHS", totalDiff(vhs, basePx) > 3000, "diferencia \(Int(totalDiff(vhs, basePx)))")

// Catálogo: los nuevos están dentro y los antiguos siguen ahí.
check("catálogo", FXLibrary.all.count == FXLibrary.core.count + FXLibraryDeathcore.defs.count
      && FXLibrary.def("sepia") != nil && FXLibrary.def("gaussianBlur") != nil,
      "\(FXLibrary.all.count) efectos")

// MARK: - Coste por fotograma (la tabla de color se sube a la GPU en cada cuadro)

print("\ncoste por fotograma (320x180, 20 renders):")
for def in FXLibraryDeathcore.defs {
    guard let inst = FXLibrary.newInstance(def.kind) else { continue }
    let start = Date()
    for _ in 0..<20 {
        let out = FXLibrary.apply(inst, to: base, time: 1.3)
        var buf = [UInt8](repeating: 0, count: Int(size.width * size.height * 4))
        buf.withUnsafeMutableBytes { p in
            context.render(out, toBitmap: p.baseAddress!, rowBytes: Int(size.width * 4), bounds: rect,
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
    }
    let ms = Date().timeIntervalSince(start) / 20 * 1000
    print("  \(def.kind.padding(toLength: 16, withPad: " ", startingAt: 0)) \(String(format: "%6.2f ms", ms))")
}

// MARK: - Hoja de contactos: el original y cada efecto, en rejilla.

var tiles: [CIImage] = [base]
for def in FXLibraryDeathcore.defs {
    guard let inst = FXLibrary.newInstance(def.kind) else { continue }
    tiles.append(FXLibrary.apply(inst, to: base, time: 1.3))
}
let cols = 4
let rows = Int(ceil(Double(tiles.count) / Double(cols)))
let cell = CGSize(width: size.width, height: size.height)
var sheetImage = CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: cell.width * CGFloat(cols), height: cell.height * CGFloat(rows)))
for (i, tile) in tiles.enumerated() {
    let col = i % cols, row = i / cols
    let x = CGFloat(col) * cell.width
    let y = CGFloat(rows - 1 - row) * cell.height
    sheetImage = tile.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: sheetImage)
}
writePNG(sheetImage, "99-contact-sheet", CGSize(width: cell.width * CGFloat(cols), height: cell.height * CGFloat(rows)))
print("hoja de contactos: 99-contact-sheet.png (\(tiles.count) tiles)")

print("\n=== \(failures.isEmpty ? "TODO OK" : "FALLAN \(failures.count)") ===")
for f in failures { print("  - \(f)") }
