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
    nonisolated(unsafe) private static var strokeCache: [Key: CGImage] = [:]
    private struct SampleKey: Hashable {
        let path: VectorMaskPath
        let w: Int, h: Int
        let ox: Int, oy: Int
    }
    nonisolated(unsafe) private static var sampleCache: [SampleKey: [SamplePoint]] = [:]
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
        // se renderizan desde 2 vértices igual que un Shape Layer / Stroke de After Effects.
        let active = masks.filter { m in
            if m.strokeWidth > 0 && m.path.vertices.count >= 2 { return true }
            return !(m.shape == .freeform && (!m.path.closed || m.path.vertices.count < 3))
        }
        guard !active.isEmpty else { return image }

        // 1. Separar máscaras de recorte/relleno ("reveal") de trazos pintados encima ("onOriginal" / "onTransparent" o con strokeColor propio).
        let revealMasks = active.filter { m in
            let style = m.paintStyle.lowercased()
            if style == "ontransparent" { return false }
            if style == "onoriginal" { return m.fillEnabled && m.path.closed && m.path.vertices.count >= 3 }
            // "reveal": recorta el clip/sólido (si tiene strokeColor propio, el relleno recorta y el trazo se pinta encima)
            if m.strokeColor != nil { return m.fillEnabled && m.path.closed && m.path.vertices.count >= 3 }
            return true
        }
        let paintedStrokes = active.filter { m in
            guard m.strokeWidth > 0, m.path.vertices.count >= 2 else { return false }
            let style = m.paintStyle.lowercased()
            return style == "onoriginal" || style == "ontransparent" || m.strokeColor != nil
        }

        var result: CIImage
        let onlyTransparent = active.allSatisfy { $0.paintStyle.lowercased() == "ontransparent" }
        if onlyTransparent {
            result = CIImage.empty().cropped(to: CGRect(origin: .zero, size: canvas))
        } else if !revealMasks.isEmpty {
            // Para las revealMasks con strokeColor propio, desactivamos el stroke en la fase de máscara para que no recorte el color del clip.
            let maskPass = revealMasks.map { m -> VectorMask in
                var copy = m
                if copy.strokeColor != nil || copy.paintStyle.lowercased() == "onoriginal" {
                    copy.strokeWidth = 0
                }
                return copy
            }
            if let cg = coverage(maskPass, canvas: canvas, track: track) {
                result = image.applyingFilter("CIBlendWithAlphaMask", parameters: [
                    kCIInputBackgroundImageKey: CIImage.empty(),
                    kCIInputMaskImageKey: CIImage(cgImage: cg),
                ])
            } else {
                result = image
            }
        } else {
            result = image
        }

        // 2. Componer los trazos pintados (color propio o Paint Style On Original / On Transparent).
        if !paintedStrokes.isEmpty {
            let w = max(1, Int(canvas.width.rounded())), h = max(1, Int(canvas.height.rounded()))
            for strokeMask in paintedStrokes {
                guard let strokeCI = renderColoredStrokeCI(strokeMask, width: w, height: h, track: track) else { continue }
                result = strokeCI.composited(over: result)
            }
        }
        return result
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
        // MOGA: ruta rápida directa en CGContext (cero bucles Swift píxel-a-píxel -> 50-100× más rápida en animación).
        if masks.count == 1, let m = masks.first,
           m.mode == .add, !m.inverted, abs(m.expansion) < 0.5, m.feather < 1, m.brushHardness >= 99 {
            return renderFastSingleMask(m, width: w, height: h, track: track, color: .white, alphaMul: m.opacity)
        }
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
            drawAEStroke(into: ctx, mask: mask, path: path, point: point, width: w, height: h)
        }
        var cover = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { cover[i] = buffer[i * 4 + 3] }
        // Brush Hardness (AE Generate > Stroke): suaviza el borde del trazo cuando < 100 %.
        if mask.strokeWidth > 0 && mask.brushHardness < 99 {
            let lineW = mask.strokeWidth * Double(h) / 1080.0
            let softPx = (1.0 - max(0, min(100, mask.brushHardness)) / 100.0) * lineW * 0.45
            if softPx >= 1 {
                boxBlur(&cover, w, h, radius: max(1, Int(softPx.rounded())))
            }
        }
        return cover
    }

    /// Ruta rápida sin bucles por píxel en Swift: dibuja relleno y/o trazo AE directamente en un CGContext RGBA nativo.
    private static func renderFastSingleMask(_ mask: VectorMask, width w: Int, height h: Int, track: CGPoint,
                                             color: RGBA, alphaMul: Double, fillAllowed: Bool = true) -> CGImage? {
        let path = mask.path.vertices.count >= 2 ? mask.path : VectorMaskPath.generated(
            shape: mask.shape, x: mask.x, y: mask.y, width: mask.width, height: mask.height,
            corner: mask.corner, points: mask.points, inner: mask.inner)
        guard path.vertices.count >= 2 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let fx = CGFloat(w), fy = CGFloat(h)
        let sigue = mask.followsTrack ? track : .zero
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: (CGFloat(x) + CGFloat(mask.offsetX) + CGFloat(sigue.x)) * fx,
                    y: (1 - (CGFloat(y) + CGFloat(mask.offsetY) + CGFloat(sigue.y))) * fy)
        }
        let a = CGFloat(min(max(alphaMul, 0), 1))
        let r = CGFloat(color.r), g = CGFloat(color.g), b = CGFloat(color.b)
        let vs = path.vertices
        if fillAllowed && mask.fillEnabled && path.closed && vs.count >= 3 {
            let cg = CGMutablePath()
            cg.move(to: point(vs[0].x, vs[0].y))
            for i in 1..<vs.count {
                let p0 = vs[i - 1], p1 = vs[i]
                cg.addCurve(to: point(p1.x, p1.y),
                            control1: point(p0.x + p0.outX, p0.y + p0.outY),
                            control2: point(p1.x + p1.inX, p1.y + p1.inY))
            }
            let p0 = vs[vs.count - 1], p1 = vs[0]
            cg.addCurve(to: point(p1.x, p1.y),
                        control1: point(p0.x + p0.outX, p0.y + p0.outY),
                        control2: point(p1.x + p1.inX, p1.y + p1.inY))
            cg.closeSubpath()
            ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
            ctx.addPath(cg)
            ctx.fillPath()
        }
        if mask.strokeWidth > 0 && vs.count >= 2 {
            drawAEStroke(into: ctx, mask: mask, path: path, point: point, width: w, height: h,
                         r: r, g: g, b: b, a: a, track: track)
        }
        return ctx.makeImage()
    }

    /// Renderiza un trazo coloreado directo en CGContext + desenfoque GPU (CIGaussianBlur) para 60 FPS en tiempo real.
    private static func renderColoredStrokeCI(_ mask: VectorMask, width w: Int, height h: Int, track: CGPoint) -> CIImage? {
        let col = mask.strokeColor ?? RGBA.white
        let alphaMul = min(max(mask.opacity * mask.strokeOpacity * col.a, 0), 1)
        guard alphaMul > 0.001 else { return nil }
        // Un trazo quieto en una capa que se mueve se rasteriza una vez, no en cada muestra del desenfoque.
        let key = Key(masks: [mask], w: w, h: h, tx: (Double(track.x) * 1000).rounded() / 1000,
                      ty: (Double(track.y) * 1000).rounded() / 1000)
        lock.lock()
        let hit = strokeCache[key]
        lock.unlock()
        guard let cg = hit ?? renderFastSingleMask(mask, width: w, height: h, track: track,
                                                   color: col, alphaMul: alphaMul, fillAllowed: false) else { return nil }
        if hit == nil {
            lock.lock()
            if strokeCache.count > 16 { strokeCache.removeAll() }
            strokeCache[key] = cg
            lock.unlock()
        }
        var ci = CIImage(cgImage: cg)
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        let scale = Double(h) / 1080.0
        var blurRadius = max(0, mask.feather) * scale * 0.45
        if mask.brushHardness < 99 {
            let lineW = mask.strokeWidth * scale
            blurRadius += (1.0 - max(0, min(100, mask.brushHardness)) / 100.0) * lineW * 0.35
        }
        if blurRadius >= 0.5 {
            ci = ci.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius]).cropped(to: extent)
        }
        return ci
    }

    /// Dibuja el trazo estilo After Effects (Trim Paths, Dashes, Line Cap/Join/Miter, Taper y Wave).
    private static func drawAEStroke(into ctx: CGContext, mask: VectorMask, path: VectorMaskPath,
                                     point: (Double, Double) -> CGPoint, width w: Int, height h: Int,
                                     r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1,
                                     track: CGPoint = .zero) {
        let scale = CGFloat(h) / 1080.0
        let lineW = max(1, CGFloat(mask.strokeWidth) * scale)
        let sigue = mask.followsTrack ? track : .zero
        let sKey = SampleKey(path: path, w: w, h: h,
                             ox: Int(((mask.offsetX + Double(sigue.x)) * 1000).rounded()),
                             oy: Int(((mask.offsetY + Double(sigue.y)) * 1000).rounded()))
        let sampled: [SamplePoint]
        lock.lock()
        let cached = sampleCache[sKey]
        lock.unlock()
        if let cached {
            sampled = cached
        } else {
            let fresh = samplePath(path, point: point)
            lock.lock()
            if sampleCache.count > 32 { sampleCache.removeAll() }
            sampleCache[sKey] = fresh
            lock.unlock()
            sampled = fresh
        }
        guard sampled.count >= 2, let totalLen = sampled.last?.dist, totalLen > 0.5 else { return }

        // Trim Paths (Start, End, Offset en grados)
        let trimmedPieces = trimPolyline(sampled, totalLength: totalLen,
                                         startPct: mask.trimStart, endPct: mask.trimEnd,
                                         offsetDeg: mask.trimOffset, closed: path.closed)
        guard !trimmedPieces.isEmpty else { return }

        let cap: CGLineCap = switch mask.strokeCap.lowercased() {
        case "butt", "flat": .butt
        case "square": .square
        default: .round
        }
        let join: CGLineJoin = switch mask.strokeJoin.lowercased() {
        case "miter": .miter
        case "bevel": .bevel
        default: .round
        }

        let hasTaper = mask.taperStartLength > 0.01 || mask.taperEndLength > 0.01
        let hasWave = mask.waveAmount > 0.01
        let hasDash = mask.dashLength > 0.25

        if !hasTaper && !hasWave {
            // Ruta rápida CoreGraphics (nítida con Cap, Join, Miter Limit y Dashes nativos).
            ctx.saveGState()
            ctx.setStrokeColor(red: r, green: g, blue: b, alpha: a)
            ctx.setLineWidth(lineW)
            ctx.setLineCap(cap)
            ctx.setLineJoin(join)
            ctx.setMiterLimit(CGFloat(max(1, mask.miterLimit)))
            if hasDash {
                let dLen = max(1, CGFloat(mask.dashLength) * scale)
                let dGap = max(1, CGFloat(mask.dashGap > 0.25 ? mask.dashGap : mask.dashLength) * scale)
                let phase = CGFloat(mask.dashOffset) * scale
                ctx.setLineDash(phase: phase, lengths: [dLen, dGap])
            }
            for piece in trimmedPieces where piece.count >= 2 {
                let sub = CGMutablePath()
                sub.move(to: piece[0].pt)
                for k in 1..<piece.count { sub.addLine(to: piece[k].pt) }
                let fullClosed = path.closed && abs(mask.trimStart) < 0.01 && abs(mask.trimEnd - 100) < 0.01 && trimmedPieces.count == 1
                if fullClosed { sub.closeSubpath() }
                ctx.addPath(sub)
                ctx.strokePath()
            }
            ctx.restoreGState()
            return
        }

        // Ruta AE avanzada: grosor variable (Taper + Wave) con soporte de Dashes y Trim Paths.
        ctx.saveGState()
        ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
        let tStartLen = min(max(mask.taperStartLength, 0), 100) / 100.0
        let tEndLen   = min(max(mask.taperEndLength, 0), 100) / 100.0
        let tStartW   = min(max(mask.taperStartWidth, 0), 100) / 100.0
        let tEndW     = min(max(mask.taperEndWidth, 0), 100) / 100.0
        let wAmp      = min(max(mask.waveAmount, 0), 100) / 100.0
        let wLenPx    = max(4, CGFloat(mask.waveLength) * scale)
        let wPhaseRad = CGFloat(mask.wavePhase * .pi / 180.0)
        let dLen      = max(1, CGFloat(mask.dashLength) * scale)
        let dGap      = max(1, CGFloat(mask.dashGap > 0.25 ? mask.dashGap : mask.dashLength) * scale)
        let dPeriod   = dLen + dGap
        let dOff      = CGFloat(mask.dashOffset) * scale

        for piece in trimmedPieces where piece.count >= 2 {
            let pieceStartDist = piece[0].dist
            let pieceLen = max(1, (piece.last?.dist ?? pieceStartDist) - pieceStartDist)
            for k in 0..<(piece.count - 1) {
                let a = piece[k], b = piece[k + 1]
                let midDist = ((a.dist + b.dist) * 0.5) - pieceStartDist
                if hasDash {
                    var m = (midDist + dOff).truncatingRemainder(dividingBy: dPeriod)
                    if m < 0 { m += dPeriod }
                    if m > dLen { continue }
                }
                func halfWidth(at d: CGFloat) -> CGFloat {
                    let u = Double(min(max((d - pieceStartDist) / pieceLen, 0), 1))
                    var factor = 1.0
                    if tStartLen > 0.001 && u < tStartLen {
                        let t = u / tStartLen
                        let smooth = t * t * (3 - 2 * t)
                        factor *= tStartW + (1 - tStartW) * smooth
                    }
                    if tEndLen > 0.001 && u > (1 - tEndLen) {
                        let t = (1 - u) / tEndLen
                        let smooth = t * t * (3 - 2 * t)
                        factor *= tEndW + (1 - tEndW) * smooth
                    }
                    if wAmp > 0.001 {
                        let wave = sin(Double((d - pieceStartDist) / wLenPx) * 2 * .pi + Double(wPhaseRad))
                        factor *= max(0.05, 1.0 + wAmp * 0.65 * wave)
                    }
                    return max(0.35, lineW * 0.5 * CGFloat(factor))
                }
                let rA = halfWidth(at: a.dist)
                let rB = halfWidth(at: b.dist)
                let dx = b.pt.x - a.pt.x, dy = b.pt.y - a.pt.y
                let segLen = hypot(dx, dy)
                guard segLen > 0.01 else { continue }
                let nx = -dy / segLen, ny = dx / segLen
                let quad = CGMutablePath()
                quad.move(to: CGPoint(x: a.pt.x + nx * rA, y: a.pt.y + ny * rA))
                quad.addLine(to: CGPoint(x: b.pt.x + nx * rB, y: b.pt.y + ny * rB))
                quad.addLine(to: CGPoint(x: b.pt.x - nx * rB, y: b.pt.y - ny * rB))
                quad.addLine(to: CGPoint(x: a.pt.x - nx * rA, y: a.pt.y - ny * rA))
                quad.closeSubpath()
                ctx.addPath(quad)
                ctx.fillPath()
                // Uniones suaves entre segmentos
                if rA >= 0.75 {
                    ctx.fillEllipse(in: CGRect(x: a.pt.x - rA, y: a.pt.y - rA, width: rA * 2, height: rA * 2))
                }
            }
            if cap == .round, let last = piece.last {
                let rEnd = max(0.5, lineW * 0.5 * CGFloat(tEndLen > 0.001 ? tEndW : 1))
                ctx.fillEllipse(in: CGRect(x: last.pt.x - rEnd, y: last.pt.y - rEnd, width: rEnd * 2, height: rEnd * 2))
            }
        }
        ctx.restoreGState()
    }

    private struct SamplePoint {
        let pt: CGPoint
        let dist: CGFloat
    }

    /// Muestrea cada tramo Bézier cúbico del trazado a polilínea con distancia acumulada exacta.
    private static func samplePath(_ path: VectorMaskPath, point: (Double, Double) -> CGPoint) -> [SamplePoint] {
        let vs = path.vertices
        guard vs.count >= 2 else { return [] }
        let segCount = path.closed && vs.count > 2 ? vs.count : vs.count - 1
        var out: [SamplePoint] = []
        var total: CGFloat = 0
        for s in 0..<segCount {
            let a = vs[s]
            let b = vs[(s + 1) % vs.count]
            let p0 = point(a.x, a.y)
            let p1 = point(a.x + a.outX, a.y + a.outY)
            let p2 = point(b.x + b.inX, b.y + b.inY)
            let p3 = point(b.x, b.y)
            let chord = hypot(p3.x - p0.x, p3.y - p0.y)
            let ctrl  = hypot(p1.x - p0.x, p1.y - p0.y) + hypot(p2.x - p1.x, p2.y - p1.y) + hypot(p3.x - p2.x, p3.y - p2.y)
            let steps = max(8, min(96, Int((max(chord, ctrl) / 6).rounded())))
            for j in 0...steps {
                if s > 0 && j == 0 { continue }
                let t = CGFloat(j) / CGFloat(steps)
                let mt = 1 - t
                let x = mt*mt*mt*p0.x + 3*mt*mt*t*p1.x + 3*mt*t*t*p2.x + t*t*t*p3.x
                let y = mt*mt*mt*p0.y + 3*mt*mt*t*p1.y + 3*mt*t*t*p2.y + t*t*t*p3.y
                let pt = CGPoint(x: x, y: y)
                if let prev = out.last { total += hypot(pt.x - prev.pt.x, pt.y - prev.pt.y) }
                out.append(SamplePoint(pt: pt, dist: total))
            }
        }
        return out
    }

    /// Recorta una polilínea muestreada según Trim Paths (Start %, End %, Offset °).
    private static func trimPolyline(_ pts: [SamplePoint], totalLength: CGFloat,
                                     startPct: Double, endPct: Double, offsetDeg: Double,
                                     closed: Bool) -> [[SamplePoint]] {
        let a = min(max(startPct, 0), 100) / 100.0
        let b = min(max(endPct, 0), 100) / 100.0
        let lo = min(a, b), hi = max(a, b)
        guard hi - lo > 0.0005 else { return [] }
        let off = (offsetDeg / 360.0).truncatingRemainder(dividingBy: 1.0)

        func slice(_ u0: Double, _ u1: Double) -> [SamplePoint] {
            let d0 = CGFloat(min(max(u0, 0), 1)) * totalLength
            let d1 = CGFloat(min(max(u1, 0), 1)) * totalLength
            guard d1 > d0 + 0.05 else { return [] }
            var res: [SamplePoint] = []
            for i in 0..<(pts.count - 1) {
                let pA = pts[i], pB = pts[i + 1]
                if pB.dist < d0 { continue }
                if pA.dist > d1 { break }
                let span = max(0.0001, pB.dist - pA.dist)
                if pA.dist < d0 && pB.dist >= d0 {
                    let f = (d0 - pA.dist) / span
                    res.append(SamplePoint(pt: CGPoint(x: pA.pt.x + (pB.pt.x - pA.pt.x) * f,
                                                       y: pA.pt.y + (pB.pt.y - pA.pt.y) * f), dist: d0))
                } else if res.isEmpty {
                    res.append(pA)
                }
                if pB.dist <= d1 {
                    res.append(pB)
                } else {
                    let f = (d1 - pA.dist) / span
                    res.append(SamplePoint(pt: CGPoint(x: pA.pt.x + (pB.pt.x - pA.pt.x) * f,
                                                       y: pA.pt.y + (pB.pt.y - pA.pt.y) * f), dist: d1))
                    break
                }
            }
            return res
        }

        // En After Effects, Trim Paths › Offset envuelve suavemente módulo 360° tanto en trazados cerrados
        // como abiertos: nunca produce un salto al cruzar 0° ni ±360°.
        if hi - lo >= 0.999 { return [pts] }
        var s0 = (lo + off).truncatingRemainder(dividingBy: 1.0)
        if s0 < 0 { s0 += 1 }
        var s1 = (hi + off).truncatingRemainder(dividingBy: 1.0)
        if s1 < 0 { s1 += 1 }
        if s0 < s1 {
            let p = slice(s0, s1)
            return p.count >= 2 ? [p] : []
        } else {
            // Envuelve alrededor del origen (0/1) sin saltos.
            let p1 = slice(s0, 1.0)
            let p2 = slice(0.0, s1)
            var out: [[SamplePoint]] = []
            if p1.count >= 2 { out.append(p1) }
            if p2.count >= 2 { out.append(p2) }
            return out
        }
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
