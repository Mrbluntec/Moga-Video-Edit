import CoreImage
import CoreGraphics
import Foundation
import Vision

/// MOGA: the outline of a picture's opaque part, as a path in the picture's own pixels (y up). It is what 3D Extrude
/// pushes back for shapes and logos: the picture stays on the front face and the outline becomes the sides.
enum Silhouette {
    private struct Entry { let image: CIImage; let path: CGPath?; let side: CGColor }
    private static var cache: [ObjectIdentifier: Entry] = [:]
    private static let lock = NSLock()

    /// The outline and the colour of the sides (the picture's average colour, a little darker). nil: nothing opaque.
    static func of(_ image: CIImage, context: CIContext) -> (path: CGPath, side: CGColor)? {
        let key = ObjectIdentifier(image)
        lock.lock()
        if let hit = cache[key], hit.image === image { lock.unlock(); return hit.path.map { ($0, hit.side) } }
        lock.unlock()
        let (path, side) = trace(image, context: context)
        lock.lock()
        if cache.count > 16 { cache.removeAll() }
        cache[key] = Entry(image: image, path: path, side: side)
        lock.unlock()
        return path.map { ($0, side) }
    }

    private static func trace(_ image: CIImage, context: CIContext) -> (CGPath?, CGColor) {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let fallback = CGColor(colorSpace: space, components: [0.5, 0.5, 0.5, 1]) ?? CGColor(gray: 0.5, alpha: 1)
        let e = image.extent
        guard e.width > 1, e.height > 1, e.width.isFinite, e.height.isFinite else { return (nil, fallback) }
        // Average colour, un-premultiplied, for the sides.
        var side = fallback
        let avg = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: e)])
        var px = [Float](repeating: 0, count: 4)
        context.render(avg, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: space)
        if px[3] > 0.001 {
            let k = 0.72 / Double(px[3])
            side = CGColor(colorSpace: space, components: [min(Double(px[0]) * k, 1), min(Double(px[1]) * k, 1), min(Double(px[2]) * k, 1), 1]) ?? fallback
        }
        // Alpha as brightness: white where the picture is there, black where it isn't.
        let mask = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).cropped(to: e)
        guard let cg = context.createCGImage(mask, from: e) else { return (nil, side) }
        let request = VNDetectContoursRequest()
        request.detectsDarkOnLight = false
        request.contrastAdjustment = 2
        request.maximumImageDimension = 640
        guard (try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])) != nil,
              let found = request.results?.first, found.contourCount > 0 else { return (nil, side) }
        var t = CGAffineTransform(translationX: e.minX, y: e.minY).scaledBy(x: e.width, y: e.height)
        // Straight segments (a point only where the outline really turns), so the sides are clean flat faces and
        // reflect evenly; the raw contour has a point every pixel, which shades as bands on metal.
        let outline = CGMutablePath()
        func add(_ c: VNContour) {
            outline.addPath((try? c.polygonApproximation(epsilon: 0.0012).normalizedPath) ?? c.normalizedPath)
            for child in c.childContours { add(child) }
        }
        for c in found.topLevelContours { add(c) }
        return (outline.isEmpty ? nil : outline.copy(using: &t), side)
    }
}
