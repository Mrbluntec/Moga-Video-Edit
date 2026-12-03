import Foundation

/// MOGA: animación de un título por letras, palabras o líneas (los "animadores de texto" de Deathcore y After Effects).
/// Cada pieza entra una tras otra (`stagger`), y con `animateOut` salen al final del clip en el mismo orden.
/// Sólo depende de Foundation.
struct TextAnim: Codable, Hashable {
    enum Preset: String, Codable, CaseIterable {
        case fade, rise, drop, slide, pop, typewriter

        var label: String {
            switch self {
            case .fade: "Fade"
            case .rise: "Rise"
            case .drop: "Drop"
            case .slide: "Slide"
            case .pop: "Pop"
            case .typewriter: "Typewriter"
            }
        }

        var symbol: String {
            switch self {
            case .fade: "circle.lefthalf.striped.horizontal"
            case .rise: "arrow.up.to.line"
            case .drop: "arrow.down.to.line"
            case .slide: "arrow.right.to.line"
            case .pop: "plus.magnifyingglass"
            case .typewriter: "character.cursor.ibeam"
            }
        }
    }

    enum Unit: String, Codable, CaseIterable {
        case character, word, line
        var label: String { rawValue.capitalized }
    }

    var preset: Preset = .rise
    var unit: Unit = .character
    /// Lo que dura la entrada de cada pieza (s).
    var duration = 0.5
    /// Retraso entre una pieza y la siguiente (s).
    var stagger = 0.06
    /// Recorrido de Rise, Drop y Slide, en puntos de un cuadro de 1080 de alto.
    var distance = 50.0
    var animateOut = false

    static let durationRange = 0.05...3.0
    static let staggerRange = 0.0...1.0
    static let distanceRange = 0.0...300.0

    /// Qué tan presente está la pieza `i` de `n` a los `u` segundos de un clip de `length` s (0 fuera, 1 del todo).
    func amount(piece i: Int, of n: Int, at u: Double, length: Double) -> Double {
        let d = max(duration, 1e-3)
        let pin = min(max((u - Double(i) * stagger) / d, 0), 1)
        guard animateOut else { return pin }
        // La salida va en el mismo orden y termina justo al final del clip.
        let outStart = length - (Double(max(n - 1, 0)) * stagger + d)
        let pout = min(max(1 - (u - outStart - Double(i) * stagger) / d, 0), 1)
        return min(pin, pout)
    }

    /// Cuánto se mueve, escala y se ve una pieza con presencia `p`. `dx`, `dy` en puntos de 1080 (y hacia arriba).
    func pose(_ p: Double) -> (dx: Double, dy: Double, scale: Double, alpha: Double) {
        let e = 1 - pow(1 - p, 3)   // salida suave
        switch preset {
        case .fade: return (0, 0, 1, p)
        case .rise: return (0, -(1 - e) * distance, 1, e)
        case .drop: return (0, (1 - e) * distance, 1, e)
        case .slide: return (-(1 - e) * distance, 0, 1, e)
        case .pop:
            // Un pequeño rebote: pasa un poco de 1 y vuelve.
            let back = 1 + 0.18 * sin(.pi * min(p, 1)) * (p < 1 ? 1 : 0)
            return (0, 0, (0.3 + 0.7 * e) * back, min(1, p * 2.5))
        case .typewriter: return (0, 0, 1, p > 0.001 ? 1 : 0)
        }
    }
}

/// MOGA: decodificar campo a campo, para que un proyecto guardado antes de que existiera un campo siga abriendo.
extension TextAnim {
    enum CodingKeys: String, CodingKey { case preset, unit, duration, stagger, distance, animateOut }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TextAnim()
        self.preset = try c.value(.preset, d.preset)
        self.unit = try c.value(.unit, d.unit)
        self.duration = try c.value(.duration, d.duration)
        self.stagger = try c.value(.stagger, d.stagger)
        self.distance = try c.value(.distance, d.distance)
        self.animateOut = try c.value(.animateOut, d.animateOut)
    }
}
