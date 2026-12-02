import Foundation

/// MOGA: efectos espaciales portados de Deathcore Studio (vignette, film_grain, chromatic_shift, pixelate,
/// mirror). Un único bloque opcional en el clip: un proyecto antiguo no lo tiene y se abre igual.
struct Stylize: Codable, Hashable {
    /// Apagado con el ojo del inspector, sin perder los valores.
    var on = true
    /// 0...100. Oscurece los bordes.
    var vignette = 0.0
    /// 0...100. Grano de película, distinto en cada fotograma.
    var grain = 0.0
    /// 0...100. Separa los canales rojo y azul, como una lente barata.
    var aberration = 0.0
    /// 0...100. Mosaico de píxeles grandes.
    var pixelate = 0.0
    /// 0...100. Franjas horizontales que saltan de lado, a golpes.
    var glitch = 0.0
    var mirror = Mirror.none

    enum Mirror: String, Codable, CaseIterable, Hashable {
        case none, left, top
        var label: String {
            switch self {
            case .none: "None"
            case .left: "Left to right"
            case .top: "Top to bottom"
            }
        }
    }

    /// Lo que trae un clip al añadir el efecto: algo que se ve, para que no parezca que no pasa nada.
    static let starter = Stylize(vignette: 45, grain: 25)

    /// Combinaciones listas para un clic.
    static let presets: [(name: String, value: Stylize)] = [
        ("VHS", Stylize(vignette: 20, grain: 35, aberration: 35, glitch: 15)),
        ("Old film", Stylize(vignette: 55, grain: 60)),
        ("Camcorder", Stylize(vignette: 35, grain: 25, aberration: 20)),
        ("Glitch", Stylize(aberration: 50, glitch: 70)),
        ("Retro pixels", Stylize(vignette: 25, pixelate: 40)),
        ("Mirror", Stylize(vignette: 20, mirror: .left)),
    ]

    /// Mismos valores, sin mirar si está encendido.
    func sameLook(as o: Stylize) -> Bool {
        vignette == o.vignette && grain == o.grain && aberration == o.aberration && pixelate == o.pixelate && glitch == o.glitch && mirror == o.mirror
    }

    var isNeutral: Bool { vignette == 0 && grain == 0 && aberration == 0 && pixelate == 0 && glitch == 0 && mirror == .none }

    init(on: Bool = true, vignette: Double = 0, grain: Double = 0, aberration: Double = 0, pixelate: Double = 0, glitch: Double = 0, mirror: Mirror = .none) {
        self.on = on; self.vignette = vignette; self.grain = grain; self.aberration = aberration
        self.pixelate = pixelate; self.glitch = glitch; self.mirror = mirror
    }

    /// `decodeIfPresent` en todo: un proyecto guardado antes de que existiera un campo se abre igual.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? true
        vignette = try c.decodeIfPresent(Double.self, forKey: .vignette) ?? 0
        grain = try c.decodeIfPresent(Double.self, forKey: .grain) ?? 0
        aberration = try c.decodeIfPresent(Double.self, forKey: .aberration) ?? 0
        pixelate = try c.decodeIfPresent(Double.self, forKey: .pixelate) ?? 0
        glitch = try c.decodeIfPresent(Double.self, forKey: .glitch) ?? 0
        mirror = try c.decodeIfPresent(Mirror.self, forKey: .mirror) ?? .none
    }
}
