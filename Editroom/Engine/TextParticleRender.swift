import CoreImage
import CoreGraphics
import Foundation

/// MOGA: lo que el compositor necesita para dibujar un título animado: la imagen entera, la caja de cada pieza
/// y la animación. A cada instante recorta las piezas que no están en su sitio y las compone movidas.
struct TextAnimPlan {
    let spec: TextAnim
    let image: CIImage
    let pieces: [CGRect]
    /// Inicio y duración del clip en la línea de tiempo.
    let start: Double
    let length: Double
    /// Tamaño del cuadro respecto a 1080 de alto.
    let k: Double

    func image(at t: Double) -> CIImage {
        let u = t - start
        var resting = true
        var poses: [(dx: Double, dy: Double, scale: Double, alpha: Double)] = []
        poses.reserveCapacity(pieces.count)
        for i in pieces.indices {
            let p = spec.amount(piece: i, of: pieces.count, at: u, length: length)
            if p < 1 { resting = false }
            poses.append(spec.pose(p))
        }
        // Todo en su sitio: la imagen entera, sin costuras.
        if resting { return image }
        var out = CIImage.empty()
        for (i, r) in pieces.enumerated() {
            let pose = poses[i]
            guard pose.alpha > 0.002 else { continue }
            var piece = image.cropped(to: r)
            if abs(pose.scale - 1) > 1e-4 {
                let c = CGPoint(x: r.midX, y: r.midY)
                piece = piece.transformed(by: CGAffineTransform(translationX: -c.x, y: -c.y)
                    .concatenating(CGAffineTransform(scaleX: pose.scale, y: pose.scale))
                    .concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
            }
            if abs(pose.dx) > 1e-4 || abs(pose.dy) > 1e-4 {
                piece = piece.transformed(by: CGAffineTransform(translationX: pose.dx * k, y: pose.dy * k))
            }
            if pose.alpha < 0.998 {
                piece = piece.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: pose.alpha)])
            }
            out = piece.composited(over: out)
        }
        // Sin recortar, la imagen hereda la extensión infinita de `CIImage.empty()` y todo lo que viene detrás
        // (efectos, Stylize, las máscaras de transición) la descarta con su `guard !box.isInfinite`. Se recorta a
        // la caja, que es la misma que tiene la imagen en reposo.
        return out.cropped(to: image.extent)
    }
}

/// MOGA: lo que el compositor necesita para dibujar un emisor de partículas.
struct ParticlePlan {
    let spec: ParticleSpec
    let color: RGBA
    let start: Double
    let canvas: CGSize

    func image(at t: Double) -> CIImage? {
        let w = Int(canvas.width), h = Int(canvas.height)
        guard w > 0, h > 0, w < 16384, h < 16384,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let alive = spec.alive(at: max(t - start, 0), w: Double(w), h: Double(h))
        guard !alive.isEmpty else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        ctx.setBlendMode(spec.sprite.glows ? .plusLighter : .normal)
        for p in alive {
            let e = spec.fadeColor ? p.t : 0
            let r = color.r + (spec.endColor.r - color.r) * e
            let g = color.g + (spec.endColor.g - color.g) * e
            let b = color.b + (spec.endColor.b - color.b) * e
            let a = p.alpha * color.a * (spec.fadeColor ? 1 : 1)
            guard a > 0.002 else { continue }
            let cx = CGFloat(p.x), cy = CGFloat(p.y), s = CGFloat(p.size)
            switch spec.sprite {
            case .soft:
                let comps: [CGFloat] = [r, g, b, a, r, g, b, 0]
                if let grad = CGGradient(colorSpace: space, colorComponents: comps, locations: [0, 1], count: 2) {
                    ctx.drawRadialGradient(grad, startCenter: CGPoint(x: cx, y: cy), startRadius: 0,
                                           endCenter: CGPoint(x: cx, y: cy), endRadius: s, options: [])
                }
            case .dot:
                ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
                ctx.fillEllipse(in: CGRect(x: cx - s / 2, y: cy - s / 2, width: s, height: s))
            case .spark:
                // Una estrella de cuatro puntas con un núcleo brillante; parpadea según su vida.
                let tw = 0.6 + 0.4 * sin(p.t * 24 + p.spin)
                ctx.setFillColor(red: r, green: g, blue: b, alpha: a * tw)
                let long = s * 1.6, thin = s * 0.14
                ctx.beginPath()
                ctx.move(to: CGPoint(x: cx, y: cy + long)); ctx.addLine(to: CGPoint(x: cx + thin, y: cy + thin))
                ctx.addLine(to: CGPoint(x: cx + long, y: cy)); ctx.addLine(to: CGPoint(x: cx + thin, y: cy - thin))
                ctx.addLine(to: CGPoint(x: cx, y: cy - long)); ctx.addLine(to: CGPoint(x: cx - thin, y: cy - thin))
                ctx.addLine(to: CGPoint(x: cx - long, y: cy)); ctx.addLine(to: CGPoint(x: cx - thin, y: cy + thin))
                ctx.closePath(); ctx.fillPath()
                let comps: [CGFloat] = [1, 1, 1, a * tw * 0.8, r, g, b, 0]
                if let grad = CGGradient(colorSpace: space, colorComponents: comps, locations: [0, 1], count: 2) {
                    ctx.drawRadialGradient(grad, startCenter: CGPoint(x: cx, y: cy), startRadius: 0,
                                           endCenter: CGPoint(x: cx, y: cy), endRadius: s * 0.7, options: [])
                }
            case .square:
                ctx.saveGState()
                ctx.translateBy(x: cx, y: cy)
                ctx.rotate(by: CGFloat((p.spin + p.t * 540) * .pi / 180))
                ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
                ctx.fill(CGRect(x: -s / 2, y: -s * 0.3, width: s, height: s * 0.6))
                ctx.restoreGState()
            }
        }
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }
}
