// MOGA: el banco de píxeles del motor de transiciones. Mide cada transición por sus píxeles
// (la cobertura del clip entrante al principio, en mitad y al final del cruce, y la geometría
// de cada una). Se compila con el motor TAL CUAL está en la app: scripts/transitions-bank.sh
// copia los mismos ficheros y los compila juntos, así que esto nunca mide una copia vieja.

import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Banco de las transiciones: mide la COBERTURA de cada una (cuánto del clip entrante se ve) en tres
// momentos del cruce, y dibuja una hoja de contactos para mirarlas de golpe.
//
// La cobertura se mide con el sandwich clásico: la misma imagen sobre negro y sobre blanco. Si en un
// píxel sale `b` sobre negro y `w` sobre blanco, la cobertura es (w - b) / (1 - 0).

let tileW = 176, tileH = 99
let cols = 7

func gradient(_ size: CGSize, _ c0: (Double, Double, Double), _ c1: (Double, Double, Double)) -> CIImage {
    CIFilter(name: "CILinearGradient", parameters: [
        "inputPoint0": CIVector(x: 0, y: 0), "inputColor0": CIColor(red: c0.0, green: c0.1, blue: c0.2, alpha: 1),
        "inputPoint1": CIVector(x: size.width, y: size.height), "inputColor1": CIColor(red: c1.0, green: c1.1, blue: c1.2, alpha: 1),
    ])!.outputImage!.cropped(to: CGRect(origin: .zero, size: size))
}

/// El clip que entra: un degradado cálido con rayas.
func incoming(_ size: CGSize) -> CIImage {
    var out = gradient(size, (0.95, 0.55, 0.1), (0.75, 0.1, 0.35))
    for i in 0..<6 {
        let x = CGFloat(i) * size.width / 6
        let bar = CIImage(color: CIColor(red: 1, green: 0.95, blue: 0.7, alpha: 0.85))
            .cropped(to: CGRect(x: x, y: 0, width: size.width / 18, height: size.height))
        out = bar.composited(over: out)
    }
    return out
}

/// El clip que sale: un degradado frío con un disco.
func outgoing(_ size: CGSize) -> CIImage {
    let base = gradient(size, (0.05, 0.15, 0.4), (0.1, 0.35, 0.65))
    let disc = CIImage(color: CIColor(red: 0.2, green: 0.9, blue: 0.9, alpha: 0.9))
        .cropped(to: CGRect(x: size.width * 0.3, y: size.height * 0.25, width: size.width * 0.4, height: size.height * 0.5))
    return disc.composited(over: base)
}

let ctx = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])
let size = CGSize(width: tileW, height: tileH)

/// Los píxeles de una imagen.
func bytes(_ image: CIImage) -> [UInt8] {
    var buf = [UInt8](repeating: 0, count: tileW * tileH * 4)
    ctx.render(image.cropped(to: CGRect(origin: .zero, size: size)), toBitmap: &buf, rowBytes: tileW * 4,
               bounds: CGRect(origin: .zero, size: size), format: .RGBA8,
               colorSpace: CGColorSpaceCreateDeviceRGB())
    return buf
}

/// La cobertura media de la imagen entrante, y cuántas partes quedan a medio camino.
func coverage(_ kind: TransitionKind, _ p: Double) -> (mean: Double, soft: Double) {
    let inc = incoming(size)
    let treated = TransitionFX.apply(inc, kind: kind, progress: p, canvas: size)
    let onBlack = bytes(treated.composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))))
    let onWhite = bytes(treated.composited(over: CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))))
    var sum = 0.0, soft = 0
    for i in stride(from: 0, to: tileW * tileH, by: 1) {
        // El canal verde: la imagen entrante es saturada, el fondo no.
        let b = Double(onBlack[i * 4 + 1]) / 255
        let w = Double(onWhite[i * 4 + 1]) / 255
        // Con el sandwich: sobre negro sale el color premultiplicado y sobre blanco el mismo más el
        // fondo que la cobertura deja pasar. La diferencia es 1 - cobertura.
        let c = min(max(1 - (w - b), 0), 1)
        // La sandwich da la cobertura del COLOR, no la del alfa: si el color entrante es casi negro, no
        // se puede distinguir. Por eso se mide con el canal que más contraste tiene (el verde).
        sum += c
        if c > 0.05, c < 0.95 { soft += 1 }
    }
    let n = Double(tileW * tileH)
    return (sum / n, Double(soft) / n)
}

var fallos = 0
func check(_ name: String, _ ok: Bool, _ detail: String) {
    if !ok { fallos += 1 }
    print("  \(ok ? "ok  " : "FALLA") \(name): \(detail)")
}

print("kind                p=0     p=0.5   p=1     borde suave")
for kind in TransitionKind.allCases {
    let c0 = coverage(kind, 0)
    let c5 = coverage(kind, 0.5)
    let c1 = coverage(kind, 1)
    print(String(format: "%-18@ %-7@ %6.3f  %6.3f  %6.3f  %6.3f", kind.rawValue as NSString,
                 "\(kind.style)" as NSString, c0.mean, c5.mean, c1.mean, c5.soft))
    // Las que se funden con la opacidad no pasan por el motor: no hay nada que medir aquí.
    if kind.style == .fade { continue }
    // Al final del cruce, el clip entrante tiene que estar del todo; al principio, nada.
    check("\(kind.rawValue) al principio está vacío", c0.mean < 0.12, String(format: "%.3f", c0.mean))
    check("\(kind.rawValue) al final está lleno", c1.mean > 0.88, String(format: "%.3f", c1.mean))
    check("\(kind.rawValue) a mitad entra algo", c5.mean > 0.15, String(format: "%.3f", c5.mean))
}

// La hoja de contactos, para mirarlas.
let kinds = TransitionKind.allCases
let rows = Int(ceil(Double(kinds.count) / Double(cols)))
let sheetW = cols * tileW, sheetH = rows * tileH
var sheet = [UInt8](repeating: 0, count: sheetW * sheetH * 4)
for (n, kind) in kinds.enumerated() {
    let col = n % cols, row = n / cols
    let masked = TransitionFX.apply(incoming(size), kind: kind, progress: 0.5, canvas: size)
    let frame = masked.composited(over: outgoing(size)).cropped(to: CGRect(origin: .zero, size: size))
    let bytes = bytes(frame)
    for y in 0..<tileH {
        let dstRow = (sheetH - 1 - (row * tileH + y)) * sheetW
        let srcRow = (tileH - 1 - y) * tileW
        for x in 0..<tileW {
            let s = (srcRow + x) * 4, d = (dstRow + col * tileW + x) * 4
            sheet[d] = bytes[s]; sheet[d + 1] = bytes[s + 1]; sheet[d + 2] = bytes[s + 2]; sheet[d + 3] = 255
        }
    }
}
if let c = CGContext(data: &sheet, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: sheetW * 4,
                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
   let cg = c.makeImage() {
    let destino = URL(fileURLWithPath: FileManager.default.temporaryDirectory.path).appendingPathComponent("transiciones.png")
    let out = CGImageDestinationCreateWithURL(destino as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(out, cg, nil)
    CGImageDestinationFinalize(out)
    print("hoja de contactos: \(destino.path)")
}

// ── Aserciones geométricas: qué parte del cuadro debe verse en cada transición ──
// La "calidez" (rojo menos azul) dice si ahí manda el clip entrante (cálido) o el saliente (frío).
func warmth(_ kind: TransitionKind, _ p: Double, where region: (Double, Double) -> Bool) -> Double {
    let inc = incoming(size)
    let treated = TransitionFX.apply(inc, kind: kind, progress: p, canvas: size)
    let frame = treated.composited(over: outgoing(size)).cropped(to: CGRect(origin: .zero, size: size))
    let b = bytes(frame)
    var sum = 0.0, n = 0.0
    for y in 0..<tileH {
        for x in 0..<tileW {
            let u = Double(x) / Double(tileW - 1), v = 1 - Double(y) / Double(tileH - 1)
            guard region(u, v) else { continue }
            let i = (y * tileW + x) * 4
            sum += Double(b[i]) - Double(b[i + 2])
            n += 1
        }
    }
    return n > 0 ? sum / n / 255 : 0
}
func regionCheck(_ name: String, _ kind: TransitionKind, _ p: Double, _ region: (Double, Double) -> Bool,
                 _ wantWarm: Bool, _ limit: Double = 0.05) {
    let w = warmth(kind, p, where: region)
    let ok = wantWarm ? w > limit : w < -limit
    check(name, ok, String(format: "calidez %.3f (%@)", w, wantWarm ? "entra" : "sale"))
}
print("\n── la geometría de cada transición ──")
regionCheck("wipe: la izquierda es la entrante", .wipe, 0.5, { u, _ in u < 0.45 }, true)
regionCheck("wipe: la derecha es la saliente", .wipe, 0.5, { u, _ in u > 0.55 }, false)
regionCheck("slide: entra por la derecha", .slide, 0.5, { u, _ in u > 0.6 }, true)
regionCheck("slide: la izquierda sigue siendo la saliente", .slide, 0.5, { u, _ in u < 0.4 }, false)
regionCheck("drop: entra por arriba", .drop, 0.5, { _, v in v < 0.4 }, true)
regionCheck("drop: abajo sigue la saliente", .drop, 0.5, { _, v in v > 0.6 }, false)
regionCheck("iris: el centro es la entrante", .iris, 0.5, { u, v in abs(u - 0.5) < 0.12 && abs(v - 0.5) < 0.12 }, true)
regionCheck("iris: la esquina es la saliente", .iris, 0.5, { u, v in u < 0.12 && v < 0.12 }, false)
// El reloj barre por el ángulo: a mitad de cruce ya ha dado media vuelta (arriba entra, abajo sale).
regionCheck("clock: arriba es la entrante", .clock, 0.5, { _, v in v < 0.3 }, true)
regionCheck("clock: abajo es la saliente", .clock, 0.5, { _, v in v > 0.7 }, false)
regionCheck("diamond: el centro es la entrante", .diamond, 0.5, { u, v in abs(u - 0.5) < 0.08 && abs(v - 0.5) < 0.08 }, true)
regionCheck("diamond: la esquina es la saliente", .diamond, 0.5, { u, v in u < 0.1 && v < 0.1 }, false)
// La caja de Deathcore abre desde las esquinas (su campo es la distancia a la esquina más cercana).
regionCheck("box: la esquina es la entrante", .box, 0.5, { u, v in u < 0.08 && v < 0.08 }, true)
regionCheck("box: el centro es la saliente", .box, 0.5, { u, v in abs(u - 0.5) < 0.08 && abs(v - 0.5) < 0.08 }, false)
regionCheck("heart: el centro es la entrante", .heart, 0.5, { u, v in abs(u - 0.5) < 0.08 && abs(v - 0.45) < 0.08 }, true)
regionCheck("heart: la esquina es la saliente", .heart, 0.5, { u, v in u < 0.1 && v < 0.1 }, false)
regionCheck("star: el centro es la entrante", .star, 0.5, { u, v in abs(u - 0.5) < 0.06 && abs(v - 0.5) < 0.06 }, true)
regionCheck("star: la esquina es la saliente", .star, 0.5, { u, v in u < 0.1 && v < 0.1 }, false)
regionCheck("aperture: el centro es la entrante", .aperture, 0.5, { _, v in abs(v - 0.5) < 0.08 }, true)
regionCheck("aperture: arriba y abajo son la saliente", .aperture, 0.5, { _, v in v < 0.1 }, false)
regionCheck("curtain: el centro es la entrante", .curtain, 0.5, { u, _ in abs(u - 0.5) < 0.1 }, true)
regionCheck("curtain: el borde es la saliente", .curtain, 0.5, { u, _ in u < 0.08 }, false)
regionCheck("roll: la derecha es la entrante", .roll, 0.5, { u, _ in u > 0.6 }, true)
regionCheck("roll: la izquierda es la saliente", .roll, 0.5, { u, _ in u < 0.3 }, false)
regionCheck("page_peel: la diagonal entra", .pagePeel, 0.5, { u, v in u > 0.7 && v > 0.7 }, true)
regionCheck("page_peel: la otra diagonal sale", .pagePeel, 0.5, { u, v in u < 0.25 && v < 0.25 }, false)
// El zigzag baja en zigzag: a mitad ya ha recorrido la mitad de arriba.
regionCheck("zigzag: arriba es la entrante", .zigzag, 0.5, { _, v in v < 0.3 }, true)
regionCheck("zigzag: abajo es la saliente", .zigzag, 0.5, { _, v in v > 0.7 }, false)
// Las que se abren en gajos o dameros: tiene que haber de las dos clases.
let pin = warmth(.pinwheel, 0.5, where: { _, _ in true })
check("pinwheel: sale y entra a partes", pin > -0.35 && pin < 0.35, String(format: "%.3f", pin))
let chk = warmth(.checker, 0.5, where: { _, _ in true })
check("checker: sale y entra a partes", chk > -0.35 && chk < 0.35, String(format: "%.3f", chk))
let sp = warmth(.spiral, 0.5, where: { _, _ in true })
check("spiral: sale y entra a partes", sp > -0.35 && sp < 0.35, String(format: "%.3f", sp))

print(fallos == 0 ? "\nTODO CORRECTO" : "\n\(fallos) FALLAS")
