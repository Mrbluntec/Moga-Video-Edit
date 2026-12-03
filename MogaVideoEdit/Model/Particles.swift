import Foundation

/// MOGA: emisor de partículas (de las partículas GPU de Deathcore). Una partícula `k` nace en `k / rate` y vive `life`
/// segundos; su posición se calcula en cerrado a partir de su número, sin estado, así que se puede saltar a cualquier
/// instante y exportar igual que se ve. Vive en un clip `.solid` (el color del clip es el color de nacimiento).
/// Sólo depende de Foundation.
struct ParticleSpec: Codable, Hashable {
    enum Sprite: String, Codable, CaseIterable {
        case soft, dot, spark, square
        var label: String {
            switch self {
            case .soft: "Soft glow"
            case .dot: "Dot"
            case .spark: "Spark"
            case .square: "Square"
            }
        }
        /// Se suma a lo de debajo (luz) en vez de taparlo.
        var glows: Bool { self == .soft || self == .spark }
    }

    var sprite: Sprite = .soft
    /// Partículas por segundo.
    var rate = 40.0
    /// Segundos que vive cada una.
    var life = 1.8
    /// Velocidad al nacer, en lados cortos del cuadro por segundo.
    var speed = 0.3
    /// Dirección en grados (0 arriba, positivo en sentido horario) y apertura del abanico.
    var angle = 0.0
    var spread = 40.0
    /// Gravedad en lados cortos por segundo² (positiva: cae).
    var gravity = 0.0
    /// Tamaño al nacer (fracción del lado corto) y multiplicador al morir.
    var size = 0.03
    var sizeEnd = 0.3
    /// Dónde nace (0...1 desde arriba-izquierda) y el ancho de la línea de nacimiento (fracción del ancho).
    var x = 0.5
    var y = 0.8
    var width = 0.0
    /// Color al morir; con `fadeColor` apagado se queda el de nacimiento.
    var endColor = RGBA(r: 1, g: 0.2, b: 0.05, a: 1)
    var fadeColor = true
    /// Empieza ya lleno (como si llevara emitiendo desde antes), en vez de arrancar vacío.
    var prewarm = false
    var seed = 7

    static let rateRange = 1.0...300.0
    static let lifeRange = 0.2...8.0

    struct Particle { let x: Double, y: Double; let size: Double; let alpha: Double; let t: Double; let spin: Double; let k: Int }

    /// Número aleatorio estable en 0...1 para la partícula `k` y un `salt`.
    static func rand(_ k: Int, _ salt: Int, seed: Int) -> Double {
        var h = UInt64(truncatingIfNeeded: k &* 73856093 ^ salt &* 19349663 ^ seed &* 83492791)
        h ^= h >> 33; h = h &* 0xff51afd7ed558ccd
        h ^= h >> 33; h = h &* 0xc4ceb9fe1a85ec53
        h ^= h >> 33
        return Double(h % 1_000_000) / 1_000_000
    }

    /// Las partículas vivas a los `u` segundos, en píxeles de un cuadro `w × h` (y hacia arriba).
    func alive(at u: Double, w: Double, h: Double) -> [Particle] {
        let short = min(w, h)
        let time = u + (prewarm ? life : 0)
        let first = max(0, Int(ceil((time - life) * rate)))
        let last = Int(floor(time * rate))
        guard last >= first else { return [] }
        let count = min(last - first + 1, 2000)
        var out: [Particle] = []
        out.reserveCapacity(count)
        for k in first..<(first + count) {
            let age = time - Double(k) / rate
            let t = age / life
            guard t >= 0, t < 1 else { continue }
            let theta = (angle + (Self.rand(k, 1, seed: seed) - 0.5) * spread) * .pi / 180
            let v = speed * (0.6 + 0.8 * Self.rand(k, 2, seed: seed))
            let ex = x * w + (Self.rand(k, 3, seed: seed) - 0.5) * width * w
            let ey = (1 - y) * h
            let px = ex + sin(theta) * v * age * short
            let py = ey + (cos(theta) * v * age - 0.5 * gravity * age * age) * short
            let fadeIn = min(t / 0.1, 1)
            let o = min(max((t - 0.55) / 0.45, 0), 1)
            let alpha = fadeIn * (1 - o * o * (3 - 2 * o))
            let s = size * short * (1 + (sizeEnd - 1) * t) * (0.7 + 0.6 * Self.rand(k, 4, seed: seed))
            out.append(Particle(x: px, y: py, size: max(s, 0.5), alpha: alpha, t: t, spin: Self.rand(k, 5, seed: seed) * 360, k: k))
        }
        return out
    }

    static let presets: [(name: String, blurb: String, spec: ParticleSpec)] = [
        ("Sparks", "Hot sparks thrown upward.",
         ParticleSpec(sprite: .spark, rate: 60, life: 1.2, speed: 0.55, angle: 0, spread: 50, gravity: 0.6, size: 0.022, sizeEnd: 0.2,
                      x: 0.5, y: 0.85, endColor: RGBA(r: 1, g: 0.25, b: 0.05, a: 1))),
        ("Snow", "Soft flakes drifting down.",
         ParticleSpec(sprite: .soft, rate: 45, life: 6, speed: 0.06, angle: 180, spread: 40, gravity: 0.02, size: 0.018, sizeEnd: 1,
                      x: 0.5, y: -0.05, width: 1.1, endColor: .white, fadeColor: false, prewarm: true)),
        ("Embers", "Glowing ash rising.",
         ParticleSpec(sprite: .soft, rate: 35, life: 3, speed: 0.16, angle: 0, spread: 60, gravity: -0.05, size: 0.02, sizeEnd: 0.1,
                      x: 0.5, y: 1.02, width: 0.9, endColor: RGBA(r: 0.9, g: 0.1, b: 0.02, a: 1), prewarm: true)),
        ("Fireflies", "Slow warm lights wandering.",
         ParticleSpec(sprite: .soft, rate: 14, life: 5, speed: 0.05, angle: 0, spread: 360, gravity: 0, size: 0.03, sizeEnd: 1,
                      x: 0.5, y: 0.5, width: 0.9, endColor: RGBA(r: 0.7, g: 1, b: 0.3, a: 1), prewarm: true)),
        ("Stars", "Twinkling stars from a point.",
         ParticleSpec(sprite: .spark, rate: 25, life: 2.2, speed: 0.22, angle: 0, spread: 360, gravity: 0, size: 0.03, sizeEnd: 0.1,
                      x: 0.5, y: 0.5, endColor: .white, fadeColor: false)),
        ("Confetti", "Squares tumbling down.",
         ParticleSpec(sprite: .square, rate: 70, life: 3.5, speed: 0.35, angle: 0, spread: 70, gravity: 0.55, size: 0.016, sizeEnd: 1,
                      x: 0.5, y: 0.1, width: 0.2, endColor: RGBA(r: 0.2, g: 0.6, b: 1, a: 1))),
    ]
}

/// MOGA: decodificar campo a campo, para que un proyecto guardado antes de que existiera un campo siga abriendo.
extension ParticleSpec {
    enum CodingKeys: String, CodingKey {
        case sprite, rate, life, speed, angle, spread, gravity, size, sizeEnd, x, y, width, endColor, fadeColor, prewarm, seed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ParticleSpec()
        self.sprite = try c.value(.sprite, d.sprite)
        self.rate = try c.value(.rate, d.rate)
        self.life = try c.value(.life, d.life)
        self.speed = try c.value(.speed, d.speed)
        self.angle = try c.value(.angle, d.angle)
        self.spread = try c.value(.spread, d.spread)
        self.gravity = try c.value(.gravity, d.gravity)
        self.size = try c.value(.size, d.size)
        self.sizeEnd = try c.value(.sizeEnd, d.sizeEnd)
        self.x = try c.value(.x, d.x)
        self.y = try c.value(.y, d.y)
        self.width = try c.value(.width, d.width)
        self.endColor = try c.value(.endColor, d.endColor)
        self.fadeColor = try c.value(.fadeColor, d.fadeColor)
        self.prewarm = try c.value(.prewarm, d.prewarm)
        self.seed = try c.value(.seed, d.seed)
    }
}
