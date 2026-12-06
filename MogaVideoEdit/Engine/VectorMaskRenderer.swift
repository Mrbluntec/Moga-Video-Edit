import CoreGraphics
import CoreImage
import Foundation
/// MOGA: máscaras vectoriales (de Deathcore Desktop): el camino se rasteriza, se engorde o se adelgaza, se difumina y
/// las máscaras de un clip se combinan con los modos de After Effects (sumar, restar, intersecar y diferencia), como
/// en su `mask_render.cpp` y en su shader de refinado.
///
/// Lo medido (banco `mask_probe`): un bitmap de CoreGraphics sale SIN voltear al pasar a Core Image (la y de CG es la
/// y hacia arriba), y `CIBlendWithAlphaMask` lee el canal ALFA (mientras que `CIBlendWithMask` lee la luminancia).
///
/// El engorde NO se hace desplazando el nivel (como en el shader de Deathcore): medido, ese truco deja la máscara al
/// 50 % por fuera del borde en cuanto el engorde es grande. Aquí el borde crece (o se adelgaza) de verdad, con la
/// morfología, y el difuminado es un desenfoque de caja: una rampa de anchura exacta, como el borde suave de AE.
enum VectorMaskRenderer {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: CGImage] = [:]
    private struct Key: Hashable {
        let masks: [VectorMask]
        let w: Int
        let h: Int
        /// MOGA: el desplazamiento del punto seguido, que cambia con el tiempo: va en la clave de la caché.
        let tx: Double
        let ty: Double
    }
    /// La imagen del clip recortada por sus máscaras.
    /// `track` es el desplazamiento del punto seguido (en fracciones del cuadro): las máscaras con `followsTrack`
    /// se mueven con él (la rotoscopia).
    static func apply(_ image: CIImage, _ masks: [VectorMask], canvas: CGSize, track: CGPoint = .zero) -> CIImage {
        // MOGA: trazados abiertos sin trazo no recortan hasta cerrarse; si tienen strokeWidth > 0 (líneas/curvas),
        // se renderizan desde 2 vértices igual que un Shape Layer de After Effects.
        let active = masks.filter { m in
            if m.strokeWidth > 0 && m.path.vertices.count >= 2 { return true }
            return !(m.shape == .freeform && (!m.path.closed || m.path.vertices.count < 3))
        }
        guard !active.isEmpty else { return image }
        guard let cg = coverage(active, canvas: canvas, track: track) else { return image }
        return image.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: CIImage(cgImage: cg),
        ])
    }
    /// La cobertura de las máscaras: blanca, con el valor en el alfa (1 dentro, 0 fuera).
    static func coverage(_ masks: [VectorMask], canvas: CGSize, track: CGPoint = .zero) -> CGImage? {
        let w = max(1, Int(canvas.width.rounded())), h = max(1, Int(canvas.height.rounded()))
        let key = Key(masks: masks, w: w, h: h, tx: (Double(track.x) * 1000).rounded() / 1000,
                      ty: (Double(track.y) * 1000).rounded() / 1000)
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        guard let cg = render(masks, width: w, height: h, track: track) else { return nil }
        lock.lock()
        if cache.count > 16 { cache.removeAll() }
        cache[key] = cg
        lock.unlock()
        return cg
    }
    /// El rasterizado de todas las máscaras del clip, combinadas.
    private static func render(_ masks: [VectorMask], width w: Int, height h: Int, track: CGPoint) -> CGImage? {
        // El acumulador (Deathcore: el alfa del búfer del llamador).
        var acc = [UInt8](repeating: 0, count: w * h)
        for (index, mask) in masks.enumerated() {
            var cover = rasterize(mask, width: w, height: h, track: track)
            // El engorde (o el adelgazamiento): el borde crece de verdad.
            let scale = Double(h) / 1080
            let expansionPx = mask.expansion * scale
            if abs(expansionPx) >= 0.5 {
                let r = max(1, Int(abs(expansionPx).rounded()))
                cover = morph(cover, w, h, r, maximum: expansionPx > 0)
            }
            // El difuminado: un desenfoque de caja, que sobre un borde recto deja una rampa lineal de anchura el
            // doble de su radio (el centro de la rampa, en el borde, es la mitad).
            let featherPx = max(0, mask.feather) * scale
            if featherPx >= 1 {
                boxBlur(&cover, w, h, radius: max(1, Int((featherPx / 2).rounded())))
            }
            // La opacidad y la inversión.
            if mask.inverted {
                for i in 0..<cover.count { cover[i] = 255 - cover[i] }
            }
            if mask.opacity < 0.999 {
                for i in 0..<cover.count { cover[i] = UInt8((Double(cover[i]) * mask.opacity).rounded()) }
            }
            // La combinación con las máscaras anteriores (After Effects): la primera empieza de lleno si resta o
            // interseca, y de vacío si suma o resta.
            let first = index == 0
            for i in 0..<cover.count {
                let m = Double(cover[i]) / 255
                let prev = first ? ((mask.mode == .subtract || mask.mode == .intersect) ? 1.0 : 0.0) : Double(acc[i]) / 255
                let v: Double
                switch mask.mode {
                case .add: v = prev + m - prev * m
                case .subtract: v = prev * (1 - m)
                case .intersect: v = prev * m
                case .difference: v = prev + m - 2 * prev * m
                }
                acc[i] = UInt8((min(max(v, 0), 1) * 255).rounded())
            }
        }
        // El blanco premultiplicado: el color es blanco y el alfa el valor de la máscara (como en Deathcore).
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let a = acc[i]
            rgba[i * 4] = a; rgba[i * 4 + 1] = a; rgba[i * 4 + 2] = a; rgba[i * 4 + 3] = a
        }
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        return ctx.makeImage()
    }
    /// El camino de una máscara, dibujado en blanco sobre el búfer (la cobertura queda en el alfa).
    private static func rasterize(_ mask: VectorMask, width w: Int, height h: Int, track: CGPoint) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        // Un camino guardado sin puntos (un proyecto viejo) se rehace desde la forma y sus medidas.
        let path = mask.path.vertices.count >= 2 ? mask.path : VectorMaskPath.generated(
            shape: mask.shape, x: mask.x, y: mask.y, width: mask.width, height: mask.height,
            corner: mask.corner, points: mask.points, inner: mask.inner)
        guard path.vertices.count >= 2 else { return [UInt8](repeating: 0, count: w * h) }
        let fx = CGFloat(w), fy = CGFloat(h)
        // La y del camino va desde arriba; la de Core Graphics, desde abajo. El desplazamiento de la máscara va con
        // el camino, en la misma cuenta.
        // La mascara que persigue al punto se suma su desplazamiento.
        let sigue = mask.followsTrack ? track : .zero
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: (CGFloat(x) + CGFloat(mask.offsetX) + CGFloat(sigue.x)) * fx,
                    y: (1 - (CGFloat(y) + CGFloat(mask.offsetY) + CGFloat(sigue.y))) * fy)
        }
        let vs = path.vertices
        let cg = CGMutablePath()
        cg.move(to: point(vs[0].x, vs[0].y))
        for i in 1..<vs.count {
            let a = vs[i - 1], b = vs[i]
            cg.addCurve(to: point(b.x, b.y),
                        control1: point(a.x + a.outX, a.y + a.outY),
                        control2: point(b.x + b.inX, b.y + b.inY))
        }
        if path.closed && vs.count > 2 {
            let a = vs[vs.count - 1], b = vs[0]
            cg.addCurve(to: point(b.x, b.y),
                        control1: point(a.x + a.outX, a.y + a.outY),
                        control2: point(b.x + b.inX, b.y + b.inY))
            cg.closeSubpath()
        }
        guard let ctx = CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return [UInt8](repeating: 0, count: w * h)
        }
        if mask.fillEnabled && path.closed && vs.count >= 3 {
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.addPath(cg)
            ctx.fillPath()
        }
        if mask.strokeWidth > 0 && vs.count >= 2 {
            let lineW = CGFloat(mask.strokeWidth * Double(h) / 1080.0)
            ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.setLineWidth(max(1, lineW))
            switch mask.strokeCap.lowercased() {
            case "butt", "flat": ctx.setLineCap(.butt)
            case "square": ctx.setLineCap(.square)
            default: ctx.setLineCap(.round)
            }
            ctx.setLineJoin(.round)
            ctx.addPath(cg)
            ctx.strokePath()
        }
        var cover = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { cover[i] = buffer[i * 4 + 3] }
        return cover
    }
    /// Un desenfoque de caja separable sobre la cobertura (el de `mask_render.cpp` de Deathcore).
    private static func boxBlur(_ buffer: inout [UInt8], _ w: Int, _ h: Int, radius: Int) {
        guard radius >= 1 else { return }
        let src = buffer
        var dst = [UInt8](repeating: 0, count: w * h)
        let inv = 1.0 / Double(2 * radius + 1)
        // Horizontal.
        for y in 0..<h {
            let row = y * w
            var sum = 0
            for x in -radius...radius { sum += Int(src[row + min(max(x, 0), w - 1)]) }
            for x in 0..<w {
                dst[row + x] = UInt8((Double(sum) * inv).rounded())
                sum -= Int(src[row + min(max(x - radius, 0), w - 1)])
                sum += Int(src[row + min(max(x + radius + 1, 0), w - 1)])
            }
        }
        // Vertical.
        for x in 0..<w {
            var sum = 0
            for y in -radius...radius { sum += Int(dst[min(max(y, 0), h - 1) * w + x]) }
            for y in 0..<h {
                buffer[y * w + x] = UInt8((Double(sum) * inv).rounded())
                sum -= Int(dst[min(max(y - radius, 0), h - 1) * w + x])
                sum += Int(dst[min(max(y + radius + 1, 0), h - 1) * w + x])
            }
        }
    }
    /// El máximo (crecer) o el mínimo (adelgazar) de cada píxel en un cuadrado de `radius`: dos pasadas, una por eje,
    /// con la cola monótona (O(n) en vez de O(n·radius)).
    private static func morph(_ src: [UInt8], _ w: Int, _ h: Int, _ radius: Int, maximum: Bool) -> [UInt8] {
        guard radius >= 1 else { return src }
        var horizontal = [UInt8](repeating: 0, count: w * h)
        var line = [UInt8](repeating: 0, count: max(w, h))
        for y in 0..<h {
            for x in 0..<w { line[x] = src[y * w + x] }
            let filtered = slidingExtreme(line, count: w, radius: radius, maximum: maximum)
            for x in 0..<w { horizontal[y * w + x] = filtered[x] }
        }
        var out = [UInt8](repeating: 0, count: w * h)
        for x in 0..<w {
            for y in 0..<h { line[y] = horizontal[y * w + x] }
            let filtered = slidingExtreme(line, count: h, radius: radius, maximum: maximum)
            for y in 0..<h { out[y * w + x] = filtered[y] }
        }
        return out
    }
    /// El extremo (el mayor o el menor) de cada posición en su ventana, en una pasada.
    private static func slidingExtreme(_ src: [UInt8], count: Int, radius: Int, maximum: Bool) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        var queue = [Int](repeating: 0, count: count)
        var head = 0, tail = 0, right = -1
        for i in 0..<count {
            let hi = min(count - 1, i + radius)
            while right < hi {
                right += 1
                while tail > head {
                    let j = queue[tail - 1]
                    if maximum ? (src[j] <= src[right]) : (src[j] >= src[right]) { tail -= 1 } else { break }
                }
                queue[tail] = right
                tail += 1
            }
            while queue[head] < i - radius { head += 1 }
            out[i] = src[queue[head]]
        }
        return out
    }
}
