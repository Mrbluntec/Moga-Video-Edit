import Foundation

/// MOGA: forma vectorial (de las formas de Deathcore: rectángulo, elipse, polígono, estrella…). Vive sobre un clip
/// `.solid`: el color del clip es su relleno, y el resto de lo que ya tiene un clip (Transform, keyframes, fusión,
/// efectos, máscara, fundidos, transiciones) funciona igual. Sólo depende de Foundation.
struct ShapeSpec: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case rectangle, ellipse, triangle, polygon, star

        var label: String {
            switch self {
            case .rectangle: "Rectangle"
            case .ellipse: "Ellipse"
            case .triangle: "Triangle"
            case .polygon: "Polygon"
            case .star: "Star"
            }
        }

        var symbol: String {
            switch self {
            case .rectangle: "rectangle"
            case .ellipse: "circle"
            case .triangle: "triangle"
            case .polygon: "hexagon"
            case .star: "star"
            }
        }
    }

    var kind: Kind = .rectangle
    /// Ancho y alto, como fracción del lado corto del cuadro (1 = el cuadro entero de lado a lado en ese eje).
    var width = 0.5
    var height = 0.5
    /// Esquinas redondeadas del rectángulo, 0...100 (100: tan redondo como se puede).
    var corner = 0.0
    /// Lados del polígono, o puntas de la estrella.
    var points = 5
    /// Estrella: radio interior respecto al exterior, 10...90 (%).
    var inner = 45.0
    /// Contorno, en píxeles de un cuadro de 1080 de alto (0: sin contorno).
    var outline = 0.0
    var outlineColor = RGBA.white

    static let pointsRange = 3...12
    static let sizeRange = 0.02...3.0

    /// Las formas que ofrece el panel.
    static let presets: [(name: String, blurb: String, spec: ShapeSpec)] = [
        ("Rectangle", "A plain rectangle.", ShapeSpec(kind: .rectangle, width: 0.6, height: 0.4)),
        ("Rounded Rectangle", "A rectangle with soft corners.", ShapeSpec(kind: .rectangle, width: 0.6, height: 0.4, corner: 35)),
        ("Ellipse", "A circle or an oval.", ShapeSpec(kind: .ellipse, width: 0.5, height: 0.5)),
        ("Triangle", "Points up.", ShapeSpec(kind: .triangle, width: 0.5, height: 0.5)),
        ("Polygon", "Regular, from 3 to 12 sides.", ShapeSpec(kind: .polygon, width: 0.5, height: 0.5, points: 6)),
        ("Star", "From 3 to 12 points.", ShapeSpec(kind: .star, width: 0.5, height: 0.5, points: 5)),
        ("Line", "A thin bar, for underlines and dividers.", ShapeSpec(kind: .rectangle, width: 0.7, height: 0.012)),
    ]

    /// Vértices de un polígono regular o de una estrella en el círculo de radio 1 (y hacia arriba), para dibujar.
    func unitVertices() -> [(x: Double, y: Double)] {
        let n: Int
        switch kind {
        case .triangle: n = 3
        case .polygon: n = min(max(points, Self.pointsRange.lowerBound), Self.pointsRange.upperBound)
        case .star: n = min(max(points, Self.pointsRange.lowerBound), Self.pointsRange.upperBound) * 2
        default: return []
        }
        let r = min(max(inner, 10), 90) / 100
        return (0..<n).map { i in
            let a = Double.pi / 2 + Double(i) * 2 * .pi / Double(n)
            let k = kind == .star && i % 2 == 1 ? r : 1.0
            return (cos(a) * k, sin(a) * k)
        }
    }
}

/// MOGA: decodificar campo a campo, para que un proyecto guardado antes de que existiera un campo siga abriendo.
extension ShapeSpec {
    enum CodingKeys: String, CodingKey { case kind, width, height, corner, points, inner, outline, outlineColor }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ShapeSpec()
        self.kind = try c.value(.kind, d.kind)
        self.width = try c.value(.width, d.width)
        self.height = try c.value(.height, d.height)
        self.corner = try c.value(.corner, d.corner)
        self.points = try c.value(.points, d.points)
        self.inner = try c.value(.inner, d.inner)
        self.outline = try c.value(.outline, d.outline)
        self.outlineColor = try c.value(.outlineColor, d.outlineColor)
    }
}
