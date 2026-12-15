import Foundation
/// MOGA: máscara vectorial (de las máscaras de Deathcore Desktop: un camino de Bézier sobre el dibujo del clip, con
/// los modos de combinación de After Effects). El camino va en fracciones del cuadro (0...1, con la y desde arriba),
/// como el resto del proyecto; el difuminado y el engorde, en puntos de un cuadro de 1080 de alto.
///
/// El camino es la verdad del recorte: la forma y sus medidas son la manera de rehacerlo.
struct VectorMaskVertex: Codable, Hashable {
    /// El punto, en fracciones del cuadro.
    var x: Double = 0
    var y: Double = 0
    /// Tangente de entrada (relativa al punto): el punto de control del tramo anterior.
    var inX: Double = 0
    var inY: Double = 0
    /// Tangente de salida (relativa al punto): el punto de control del tramo siguiente.
    var outX: Double = 0
    var outY: Double = 0
}
/// El camino de una máscara: sus vértices y si se cierra (si el último tramo vuelve al primero).
struct VectorMaskPath: Codable, Hashable {
    var vertices: [VectorMaskVertex] = []
    var closed: Bool = true
    /// Un camino con menos de dos puntos no dibuja nada.
    var isEmpty: Bool { vertices.count < 2 }
    /// La caja que encierran los vértices (no las curvas, como en Deathcore).
    var bounds: (minX: Double, minY: Double, maxX: Double, maxY: Double)? {
        guard let f = vertices.first else { return nil }
        var b = (f.x, f.y, f.x, f.y)
        for v in vertices.dropFirst() {
            b.0 = min(b.0, v.x); b.1 = min(b.1, v.y); b.2 = max(b.2, v.x); b.3 = max(b.3, v.y)
        }
        return b
    }
}
/// Una máscara vectorial sobre el dibujo de un clip.
struct VectorMask: Codable, Hashable {
    /// Cómo se combina con las máscaras anteriores del clip (los modos de After Effects).
    enum Mode: String, Codable, CaseIterable {
        case add, subtract, intersect, difference
        var label: String {
            switch self {
            case .add: "Add"
            case .subtract: "Subtract"
            case .intersect: "Intersect"
            case .difference: "Difference"
            }
        }
    }
    /// La forma que puede rehacer el camino.
    enum Shape: String, Codable, CaseIterable {
        case rectangle, ellipse, star, polygon, freeform
        var label: String {
            switch self {
            case .rectangle: "Rectangle"
            case .ellipse: "Ellipse"
            case .star: "Star"
            case .polygon: "Polygon"
            case .freeform: "Pen Path"
            }
        }
        var symbol: String {
            switch self {
            case .rectangle: "rectangle"
            case .ellipse: "circle"
            case .star: "star"
            case .polygon: "hexagon"
            case .freeform: "pencil.tip"
            }
        }
    }
    /// La forma que generó el camino (informativo: el camino es la verdad del recorte).
    var shape: Shape = .rectangle
    /// El camino que se dibuja.
    var path: VectorMaskPath = VectorMaskPath()
    /// El centro de la forma, en fracciones del cuadro (la y desde arriba).
    var x = 0.5
    var y = 0.5
    /// El ancho y el alto de la forma, en fracciones del cuadro.
    var width = 0.5
    var height = 0.5
    /// Las esquinas del rectángulo, 0...1 de su lado corto.
    var corner = 0.0
    /// Las puntas de la estrella o los lados del polígono.
    var points = 5
    /// El radio interior de la estrella, 0...1 del exterior.
    var inner = 0.45
    /// Cómo se combina con las máscaras anteriores.
    var mode: Mode = .add
    /// El difuminado del borde, en puntos de un cuadro de 1080 de alto.
    var feather = 0.0
    /// El engorde (positivo) o el adelgazamiento (negativo), en los mismos puntos.
    var expansion = 0.0
    /// La opacidad de la máscara, 0...1.
    var opacity = 1.0
    /// Invertir: lo de dentro se queda fuera.
    var inverted = false
    /// El desplazamiento de la máscara sobre el cuadro, en fracciones.
    var offsetX = 0.0
    var offsetY = 0.0
    /// MOGA: que la máscara persiga al punto que se está siguiendo (la rotoscopia): el camino se mueve con él.
    var followsTrack = false
    /// MOGA: grosor del trazo/línea (en puntos de un cuadro de 1080 de alto; 0 = sin trazo).
    /// Permite dibujar líneas/curvas abiertas con el Pen Tool o contornos en figuras cerradas.
    var strokeWidth = 0.0
    /// MOGA: color propio del trazo (nil = usa el color/imagen del clip; definido = pinta el trazo con este color).
    var strokeColor: RGBA? = nil
    /// MOGA: opacidad del trazo, 0...1.
    var strokeOpacity = 1.0
    /// MOGA: si se rellena el interior cuando el trazado está cerrado (desactivar para figuras solo contorno).
    var fillEnabled = true
    /// MOGA: remate de las puntas del trazo: "round", "butt" o "square".
    var strokeCap = "round"
    /// MOGA: unión de esquinas del trazo: "round", "miter" o "bevel".
    var strokeJoin = "round"
    /// MOGA: límite de inglete para strokeJoin == "miter".
    var miterLimit = 4.0
    /// MOGA: Dashes estilo After Effects (longitud de guion y espacio en px a 1080p; 0 = línea continua).
    var dashLength = 0.0
    var dashGap = 0.0
    var dashOffset = 0.0
    /// MOGA: Trim Paths estilo After Effects (start/end en 0...100 %, offset en grados -360...360).
    var trimStart = 0.0
    var trimEnd = 100.0
    var trimOffset = 0.0
    /// MOGA: Taper estilo After Effects (estrechamiento de puntas: longitud y ancho inicial/final en 0...100 %).
    var taperStartLength = 0.0
    var taperEndLength = 0.0
    var taperStartWidth = 0.0
    var taperEndWidth = 0.0
    /// MOGA: Wave estilo After Effects (ondulación sobre el trazo: amount 0...100 %, length en px, phase en grados).
    var waveAmount = 0.0
    var waveLength = 40.0
    var wavePhase = 0.0
    /// MOGA: dureza del pincel (AE Generate > Stroke: 0...100 %, 100 = borde nítido).
    var brushHardness = 100.0
    /// MOGA: Paint Style (AE Generate > Stroke): "reveal" (recorta el clip/sólido), "onOriginal" (pinta encima), "onTransparent" (solo trazo).
    var paintStyle = "reveal"
    init(shape: Shape = .rectangle, x: Double = 0.5, y: Double = 0.5, width: Double = 0.5, height: Double = 0.5,
         corner: Double = 0, points: Int = 5, inner: Double = 0.45, mode: Mode = .add,
         feather: Double = 0, expansion: Double = 0, opacity: Double = 1, inverted: Bool = false,
         offsetX: Double = 0, offsetY: Double = 0, followsTrack: Bool = false,
         strokeWidth: Double = 0, strokeColor: RGBA? = nil, strokeOpacity: Double = 1,
         fillEnabled: Bool = true, strokeCap: String = "round", strokeJoin: String = "round",
         miterLimit: Double = 4, dashLength: Double = 0, dashGap: Double = 0, dashOffset: Double = 0,
         trimStart: Double = 0, trimEnd: Double = 100, trimOffset: Double = 0,
         taperStartLength: Double = 0, taperEndLength: Double = 0,
         taperStartWidth: Double = 0, taperEndWidth: Double = 0,
         waveAmount: Double = 0, waveLength: Double = 40, wavePhase: Double = 0,
         brushHardness: Double = 100, paintStyle: String = "reveal") {
        self.shape = shape
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.corner = corner
        self.points = points
        self.inner = inner
        self.mode = mode
        self.feather = feather
        self.expansion = expansion
        self.opacity = opacity
        self.inverted = inverted
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.followsTrack = followsTrack
        self.strokeWidth = strokeWidth
        self.strokeColor = strokeColor
        self.strokeOpacity = strokeOpacity
        self.fillEnabled = fillEnabled
        self.strokeCap = strokeCap
        self.strokeJoin = strokeJoin
        self.miterLimit = miterLimit
        self.dashLength = dashLength
        self.dashGap = dashGap
        self.dashOffset = dashOffset
        self.trimStart = trimStart
        self.trimEnd = trimEnd
        self.trimOffset = trimOffset
        self.taperStartLength = taperStartLength
        self.taperEndLength = taperEndLength
        self.taperStartWidth = taperStartWidth
        self.taperEndWidth = taperEndWidth
        self.waveAmount = waveAmount
        self.waveLength = waveLength
        self.wavePhase = wavePhase
        self.brushHardness = brushHardness
        self.paintStyle = paintStyle
        path = VectorMaskPath.generated(shape: shape, x: x, y: y, width: width, height: height,
                                        corner: corner, points: points, inner: inner)
    }
    /// Rehace el camino desde la forma y sus medidas (cambia la forma; borra los puntos movidos a mano).
    mutating func regenerate() {
        guard shape != .freeform else { return }
        path = VectorMaskPath.generated(shape: shape, x: x, y: y, width: width, height: height,
                                        corner: corner, points: points, inner: inner)
    }
    /// MOGA: cambiar las medidas estira el camino en vez de rehacerlo, para no perder los puntos movidos a mano.
    mutating func resize(width newWidth: Double, height newHeight: Double) {
        guard let b = path.bounds, b.maxX > b.minX, b.maxY > b.minY else { regenerate(); return }
        let sx = newWidth / (b.maxX - b.minX)
        let sy = newHeight / (b.maxY - b.minY)
        let cx = (b.minX + b.maxX) / 2, cy = (b.minY + b.maxY) / 2
        for i in path.vertices.indices {
            var v = path.vertices[i]
            v.x = cx + (v.x - cx) * sx
            v.y = cy + (v.y - cy) * sy
            v.inX *= sx; v.inY *= sy
            v.outX *= sx; v.outY *= sy
            path.vertices[i] = v
        }
        width = newWidth
        height = newHeight
    }
    /// Tras mover un punto, las medidas siguen al camino (que es la verdad).
    mutating func syncBounds() {
        guard let b = path.bounds else { return }
        x = (b.minX + b.maxX) / 2
        y = (b.minY + b.maxY) / 2
        width = max(0.001, b.maxX - b.minX)
        height = max(0.001, b.maxY - b.minY)
    }
}
/// MOGA: las formas del camino, con la misma geometría que las de Deathcore (`core/graphics/path.cpp`): las
/// tangentes son relativas a su punto y un camino cerrado se cierra con su propio tramo (una curva, no una recta).
extension VectorMaskPath {
    /// Un rectángulo; con `radius` (en fracciones del cuadro) las esquinas son redondeadas.
    static func rectangle(cx: Double, cy: Double, w: Double, h: Double, radius: Double) -> VectorMaskPath {
        let x0 = cx - w / 2, y0 = cy - h / 2, x1 = cx + w / 2, y1 = cy + h / 2
        let r = min(max(radius, 0), min(w, h) / 2)
        var p = VectorMaskPath()
        p.closed = true
        guard r > 0.001 else {
            p.vertices = [VectorMaskVertex(x: x0, y: y0), VectorMaskVertex(x: x1, y: y0),
                          VectorMaskVertex(x: x1, y: y1), VectorMaskVertex(x: x0, y: y1)]
            return p
        }
        // Los puntos de tangencia de los arcos (ocho vértices): los lados rectos unen dos de ellos con las tangentes
        // a cero, y cada arco lleva sus dos tangentes (la constante del arco de círculo).
        let k = r * 0.5523
        p.vertices = [
            VectorMaskVertex(x: x0 + r, y: y0, inX: -k, outX: 0),
            VectorMaskVertex(x: x1 - r, y: y0, inX: 0, outX: k),
            VectorMaskVertex(x: x1, y: y0 + r, inY: -k, outY: 0),
            VectorMaskVertex(x: x1, y: y1 - r, inY: 0, outY: k),
            VectorMaskVertex(x: x1 - r, y: y1, inX: k, outX: 0),
            VectorMaskVertex(x: x0 + r, y: y1, inX: 0, outX: -k),
            VectorMaskVertex(x: x0, y: y1 - r, inY: k, outY: 0),
            VectorMaskVertex(x: x0, y: y0 + r, inY: 0, outY: -k),
        ]
        return p
    }
    /// Una elipse (cuatro tramos de Bézier, como la de Qt).
    static func ellipse(cx: Double, cy: Double, w: Double, h: Double) -> VectorMaskPath {
        let rx = w / 2, ry = h / 2
        // La constante del arco de círculo (el cuadrado de 2/3 de la altura del cubo), la misma que usa Qt.
        let kx = rx * 0.5522847498, ky = ry * 0.5522847498
        var p = VectorMaskPath()
        p.closed = true
        p.vertices = [
            VectorMaskVertex(x: cx, y: cy - ry, inX: -kx, outX: kx),
            VectorMaskVertex(x: cx + rx, y: cy, inY: -ky, outY: ky),
            VectorMaskVertex(x: cx, y: cy + ry, inX: kx, outX: -kx),
            VectorMaskVertex(x: cx - rx, y: cy, inY: ky, outY: -ky),
        ]
        return p
    }
    /// Una estrella (los vértices alternan entre el radio exterior y el interior) o un polígono (`inner` >= 1).
    static func star(cx: Double, cy: Double, w: Double, h: Double, points: Int, inner: Double) -> VectorMaskPath {
        let n = max(3, points)
        let star = inner < 0.999
        let total = star ? n * 2 : n
        let rx = w / 2, ry = h / 2
        var p = VectorMaskPath()
        p.closed = true
        p.vertices = (0..<total).map { i in
            let a = -Double.pi / 2 + 2 * Double.pi * Double(i) / Double(total)
            let r = (star && i % 2 == 1) ? inner : 1.0
            return VectorMaskVertex(x: cx + cos(a) * rx * r, y: cy + sin(a) * ry * r)
        }
        return p
    }
    /// El camino de una forma con sus medidas.
    static func generated(shape: VectorMask.Shape, x: Double, y: Double, width: Double, height: Double,
                          corner: Double, points: Int, inner: Double) -> VectorMaskPath {
        switch shape {
        case .rectangle: return .rectangle(cx: x, cy: y, w: width, h: height, radius: corner * min(width, height) / 2)
        case .ellipse: return .ellipse(cx: x, cy: y, w: width, h: height)
        case .star: return .star(cx: x, cy: y, w: width, h: height, points: points, inner: inner)
        case .polygon: return .star(cx: x, cy: y, w: width, h: height, points: points, inner: 1)
        case .freeform: return VectorMaskPath(vertices: [], closed: false)
        }
    }

    // MARK: - Operaciones Bézier del Pen Tool (De Casteljau, tangentes y edición de puntos)

    var segmentCount: Int {
        guard vertices.count >= 2 else { return 0 }
        return closed ? vertices.count : vertices.count - 1
    }

    /// Evalúa la curva Bézier cúbica del segmento `seg` en `t` (0...1).
    func eval(segment seg: Int, t: Double) -> (x: Double, y: Double) {
        let n = vertices.count
        let a = vertices[seg], b = vertices[(seg + 1) % n]
        let p0x = a.x, p0y = a.y
        let p1x = a.x + a.outX, p1y = a.y + a.outY
        let p2x = b.x + b.inX, p2y = b.y + b.inY
        let p3x = b.x, p3y = b.y
        let u = 1 - t
        let u2 = u * u, t2 = t * t
        let x = u2 * u * p0x + 3 * u2 * t * p1x + 3 * u * t2 * p2x + t2 * t * p3x
        let y = u2 * u * p0y + 3 * u2 * t * p1y + 3 * u * t2 * p2y + t2 * t * p3y
        return (x, y)
    }

    /// Busca el punto más cercano del contorno a `(x, y)` (con `aspect = w/h` para medir distancia isotrópica).
    func closestPoint(to x: Double, _ y: Double, aspect: Double = 16.0 / 9.0) -> (segment: Int, t: Double, dist: Double)? {
        let count = segmentCount
        guard count > 0 else { return nil }
        var best: (Int, Double, Double)?
        let steps = 28
        for seg in 0..<count {
            for k in 1..<steps {
                let t = Double(k) / Double(steps)
                let pt = eval(segment: seg, t: t)
                let dx = (pt.x - x) * aspect
                let dy = pt.y - y
                let d = (dx * dx + dy * dy).squareRoot()
                if best == nil || d < best!.2 { best = (seg, t, d) }
            }
        }
        return best
    }

    /// Subdivisión exacta de De Casteljau: inserta un punto en el segmento `seg` en `t` sin deformar la curva.
    @discardableResult
    mutating func insertPoint(onSegment seg: Int, t: Double) -> Int {
        let n = vertices.count
        guard seg >= 0, seg < segmentCount else { return 0 }
        let nextIdx = (seg + 1) % n
        var a = vertices[seg], b = vertices[nextIdx]
        let p0 = (a.x, a.y)
        let p1 = (a.x + a.outX, a.y + a.outY)
        let p2 = (b.x + b.inX, b.y + b.inY)
        let p3 = (b.x, b.y)

        func lerp(_ u: (Double, Double), _ v: (Double, Double)) -> (Double, Double) {
            (u.0 + (v.0 - u.0) * t, u.1 + (v.1 - u.1) * t)
        }
        let q0 = lerp(p0, p1), q1 = lerp(p1, p2), q2 = lerp(p2, p3)
        let r0 = lerp(q0, q1), r1 = lerp(q1, q2)
        let m = lerp(r0, r1)

        a.outX = q0.0 - a.x; a.outY = q0.1 - a.y
        b.inX = q2.0 - b.x; b.inY = q2.1 - b.y
        vertices[seg] = a
        vertices[nextIdx] = b

        let inserted = VectorMaskVertex(x: m.0, y: m.1,
                                        inX: r0.0 - m.0, inY: r0.1 - m.1,
                                        outX: r1.0 - m.0, outY: r1.1 - m.1)
        let insertAt = seg + 1
        vertices.insert(inserted, at: insertAt)
        return insertAt
    }

    /// Alterna un vértice entre esquina aguda (tangentes 0) y curva suave (tangentes Catmull-Rom).
    mutating func toggleSmooth(at index: Int) {
        let n = vertices.count
        guard index >= 0, index < n else { return }
        var v = vertices[index]
        let hasHandles = (v.inX * v.inX + v.inY * v.inY + v.outX * v.outX + v.outY * v.outY) > 1e-6
        if hasHandles {
            v.inX = 0; v.inY = 0; v.outX = 0; v.outY = 0
        } else if n >= 3 {
            let prev = vertices[(index - 1 + n) % n]
            let next = vertices[(index + 1) % n]
            let tx = (next.x - prev.x) * 0.2
            let ty = (next.y - prev.y) * 0.2
            v.inX = -tx; v.inY = -ty
            v.outX = tx; v.outY = ty
        }
        vertices[index] = v
    }

    /// Ajusta la tangente `out` (o `in`) de un vértice; salvo `broken == true` (Option), mantiene la opuesta colineal.
    mutating func setHandle(vertex index: Int, isOut: Bool, dx: Double, dy: Double, broken: Bool) {
        guard index >= 0, index < vertices.count else { return }
        var v = vertices[index]
        if isOut {
            v.outX = dx; v.outY = dy
            if !broken {
                let len = (dx * dx + dy * dy).squareRoot()
                let oppLen = (v.inX * v.inX + v.inY * v.inY).squareRoot()
                if len > 1e-6 {
                    let keep = oppLen > 1e-6 ? oppLen : len
                    v.inX = -dx / len * keep
                    v.inY = -dy / len * keep
                } else {
                    v.inX = 0; v.inY = 0
                }
            }
        } else {
            v.inX = dx; v.inY = dy
            if !broken {
                let len = (dx * dx + dy * dy).squareRoot()
                let oppLen = (v.outX * v.outX + v.outY * v.outY).squareRoot()
                if len > 1e-6 {
                    let keep = oppLen > 1e-6 ? oppLen : len
                    v.outX = -dx / len * keep
                    v.outY = -dy / len * keep
                } else {
                    v.outX = 0; v.outY = 0
                }
            }
        }
        vertices[index] = v
    }

    /// Elimina un vértice del trazado.
    mutating func removeVertex(at index: Int) {
        guard index >= 0, index < vertices.count else { return }
        vertices.remove(at: index)
        if vertices.count < 3 { closed = false }
    }
}
/// MOGA: decodificar campo a campo, para que una máscara guardada antes de que existiera un campo siga abriendo.
extension VectorMaskVertex {
    enum CodingKeys: String, CodingKey { case x, y, inX, inY, outX, outY }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VectorMaskVertex()
        x = try c.value(.x, d.x)
        y = try c.value(.y, d.y)
        inX = try c.value(.inX, d.inX)
        inY = try c.value(.inY, d.inY)
        outX = try c.value(.outX, d.outX)
        outY = try c.value(.outY, d.outY)
    }
}
extension VectorMaskPath {
    enum CodingKeys: String, CodingKey { case vertices, closed }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VectorMaskPath()
        vertices = try c.value(.vertices, d.vertices)
        closed = try c.value(.closed, d.closed)
    }
}
extension VectorMask {
    enum CodingKeys: String, CodingKey {
        case shape, path, x, y, width, height, corner, points, inner
        case mode, feather, expansion, opacity, inverted, offsetX, offsetY, followsTrack
        case strokeWidth, strokeColor, strokeOpacity, fillEnabled, strokeCap, strokeJoin, miterLimit
        case dashLength, dashGap, dashOffset
        case trimStart, trimEnd, trimOffset
        case taperStartLength, taperEndLength, taperStartWidth, taperEndWidth
        case waveAmount, waveLength, wavePhase, brushHardness, paintStyle
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VectorMask()
        shape = try c.value(.shape, d.shape)
        path = try c.value(.path, d.path)
        x = try c.value(.x, d.x)
        y = try c.value(.y, d.y)
        width = try c.value(.width, d.width)
        height = try c.value(.height, d.height)
        corner = try c.value(.corner, d.corner)
        points = try c.value(.points, d.points)
        inner = try c.value(.inner, d.inner)
        mode = try c.value(.mode, d.mode)
        feather = try c.value(.feather, d.feather)
        expansion = try c.value(.expansion, d.expansion)
        opacity = try c.value(.opacity, d.opacity)
        inverted = try c.value(.inverted, d.inverted)
        offsetX = try c.value(.offsetX, d.offsetX)
        offsetY = try c.value(.offsetY, d.offsetY)
        followsTrack = try c.value(.followsTrack, d.followsTrack)
        strokeWidth = try c.value(.strokeWidth, d.strokeWidth)
        strokeColor = try c.decodeIfPresent(RGBA.self, forKey: .strokeColor)
        strokeOpacity = try c.value(.strokeOpacity, d.strokeOpacity)
        fillEnabled = try c.value(.fillEnabled, d.fillEnabled)
        strokeCap = try c.value(.strokeCap, d.strokeCap)
        strokeJoin = try c.value(.strokeJoin, d.strokeJoin)
        miterLimit = try c.value(.miterLimit, d.miterLimit)
        dashLength = try c.value(.dashLength, d.dashLength)
        dashGap = try c.value(.dashGap, d.dashGap)
        dashOffset = try c.value(.dashOffset, d.dashOffset)
        trimStart = try c.value(.trimStart, d.trimStart)
        trimEnd = try c.value(.trimEnd, d.trimEnd)
        trimOffset = try c.value(.trimOffset, d.trimOffset)
        taperStartLength = try c.value(.taperStartLength, d.taperStartLength)
        taperEndLength = try c.value(.taperEndLength, d.taperEndLength)
        taperStartWidth = try c.value(.taperStartWidth, d.taperStartWidth)
        taperEndWidth = try c.value(.taperEndWidth, d.taperEndWidth)
        waveAmount = try c.value(.waveAmount, d.waveAmount)
        waveLength = try c.value(.waveLength, d.waveLength)
        wavePhase = try c.value(.wavePhase, d.wavePhase)
        brushHardness = try c.value(.brushHardness, d.brushHardness)
        paintStyle = try c.value(.paintStyle, d.paintStyle)
    }
}
