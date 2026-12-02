import CoreImage
import CoreGraphics
import Foundation

/// MOGA: dibuja una `ShapeSpec` en una imagen del tamaño del cuadro (transparente fuera de la forma), con CoreGraphics.
enum ShapeRenderer {
    private struct Key: Hashable { let spec: ShapeSpec; let fill: RGBA; let w: Int; let h: Int }
    private static var cache: [Key: CIImage] = [:]
    private static let lock = NSLock()

    static func image(_ spec: ShapeSpec, fill: RGBA, size: CGSize) -> CIImage? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 0, h > 0 else { return nil }
        let key = Key(spec: spec, fill: fill, w: w, h: h)
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        guard let cg = draw(spec, fill: fill, w: w, h: h) else { return nil }
        let img = CIImage(cgImage: cg)
        lock.lock()
        if cache.count > 24 { cache.removeAll() }
        cache[key] = img
        lock.unlock()
        return img
    }

    private static func draw(_ spec: ShapeSpec, fill: RGBA, w: Int, h: Int) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        let short = Double(min(w, h))
        let hw = max(0.5, spec.width * short / 2), hh = max(0.5, spec.height * short / 2)
        let cx = Double(w) / 2, cy = Double(h) / 2
        let box = CGRect(x: cx - hw, y: cy - hh, width: hw * 2, height: hh * 2)
        let path = CGMutablePath()
        switch spec.kind {
        case .rectangle:
            let r = min(hw, hh) * min(max(spec.corner, 0), 100) / 100
            if r > 0.5 { path.addRoundedRect(in: box, cornerWidth: r, cornerHeight: r) } else { path.addRect(box) }
        case .ellipse:
            path.addEllipse(in: box)
        case .triangle, .polygon, .star:
            let v = spec.unitVertices()
            // Se estira para que el ancho y el alto pedidos sean los de lo dibujado.
            let minX = v.map(\.x).min() ?? -1, maxX = v.map(\.x).max() ?? 1
            let minY = v.map(\.y).min() ?? -1, maxY = v.map(\.y).max() ?? 1
            let sx = (maxX - minX) > 1e-9 ? hw * 2 / (maxX - minX) : hw
            let sy = (maxY - minY) > 1e-9 ? hh * 2 / (maxY - minY) : hh
            let pts = v.map { CGPoint(x: cx - hw + ($0.x - minX) * sx, y: cy - hh + ($0.y - minY) * sy) }
            if let first = pts.first {
                path.move(to: first)
                for p in pts.dropFirst() { path.addLine(to: p) }
                path.closeSubpath()
            }
        }
        ctx.addPath(path)
        ctx.setFillColor(CGColor(colorSpace: space, components: [fill.r, fill.g, fill.b, fill.a])!)
        ctx.fillPath()
        if spec.outline > 0.01 {
            ctx.addPath(path)
            ctx.setLineWidth(spec.outline * Double(h) / 1080)
            ctx.setLineJoin(.miter)
            ctx.setStrokeColor(CGColor(colorSpace: space, components: [spec.outlineColor.r, spec.outlineColor.g, spec.outlineColor.b, 1])!)
            ctx.strokePath()
        }
        return ctx.makeImage()
    }
}
