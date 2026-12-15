import Foundation

/// MOGA: seguimiento de un clip (como el tracker de un punto de Deathcore, y su versión planar). Guarda cómo se movió
/// el contenido respecto del ancla, en fracciones del cuadro. Sólo depende de Foundation.
struct TrackData: Codable, Hashable {
    struct Sample: Codable, Hashable {
        /// Segundos desde el inicio del clip.
        var t: Double
        /// Cuánto se ha movido respecto del instante del ancla, en fracciones del cuadro (y hacia abajo).
        var dx: Double
        var dy: Double
        /// Giro del contenido respecto del ancla, en grados (horario en pantalla). Sólo lo usa el seguimiento planar.
        var rot: Double = 0
        /// Escala del contenido respecto del ancla (1 es lo mismo que el ancla). Sólo la usa el seguimiento planar.
        var scl: Double = 1
    }

    /// Centro del objetivo en el cuadro (0...1, y hacia abajo) en el instante del ancla.
    var x = 0.5
    var y = 0.5
    /// Lado de la caja, como fracción del alto del cuadro.
    var size = 0.12
    /// Segundos desde el inicio del clip en que se puso el objetivo.
    var anchor = 0.0
    var samples: [Sample] = []
    /// Si el seguimiento es planar: entonces las muestras traen giro y escala, además del desplazamiento.
    var planar = false
    /// Tiempos (segundos desde el inicio del clip) de los cortes de plano que se detectaron al medir.
    var cuts: [Double] = []
    /// Si se perdió el objetivo: segundos desde el inicio del clip.
    var lostAt: Double?

    static let sizeRange = 0.03...0.5

    var isTracked: Bool { samples.count >= 2 }

    /// Dónde está el objetivo en `u` (segundos del clip): interpolado, o el último valor fuera de lo seguido.
    func offset(at u: Double) -> (dx: Double, dy: Double) {
        guard let first = samples.first, let last = samples.last else { return (0, 0) }
        if u <= first.t { return (first.dx, first.dy) }
        if u >= last.t { return (last.dx, last.dy) }
        // Búsqueda binaria del tramo.
        var lo = 0, hi = samples.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if samples[m].t <= u { lo = m } else { hi = m } }
        let a = samples[lo], b = samples[hi]
        let f = (u - a.t) / max(b.t - a.t, 1e-9)
        return (a.dx + (b.dx - a.dx) * f, a.dy + (b.dy - a.dy) * f)
    }

    /// Media móvil de `radius` muestras a cada lado, para quitar el temblor del seguimiento.
    func smoothed(radius: Int) -> [Sample] {
        guard radius > 0, samples.count > 2 else { return samples }
        return samples.indices.map { i in
            let r = min(radius, i, samples.count - 1 - i)
            let span = samples[(i - r)...(i + r)]
            let n = Double(span.count)
            return Sample(t: samples[i].t,
                          dx: span.map(\.dx).reduce(0, +) / n,
                          dy: span.map(\.dy).reduce(0, +) / n,
                          rot: span.map(\.rot).reduce(0, +) / n,
                          scl: span.map(\.scl).reduce(0, +) / n)
        }
    }

    /// Las claves de Position que reproducen (o cancelan) el movimiento, para un clip que empieza en `clipStart` y dura
    /// `length`; `sourceStart` es el inicio del clip seguido en la misma línea de tiempo. Una cada `step` segundos.
    /// `sign` es -1 para estabilizar (cancelar el movimiento) y 1 para seguirlo.
    func keys(sign: Double, sourceStart: Double, clipStart: Double, length: Double, step: Double = 0.1)
        -> [(t: Double, dx: Double, dy: Double, rot: Double, scl: Double)] {
        guard isTracked else { return [] }
        let smooth = TrackData(x: x, y: y, size: size, anchor: anchor, samples: smoothed(radius: 1),
                               planar: planar, lostAt: lostAt)
        let lo = max(0, sourceStart + (samples.first?.t ?? 0) - clipStart)
        let hi = min(length, sourceStart + (samples.last?.t ?? 0) - clipStart)
        guard hi > lo else { return [] }
        var times: [Double] = []
        var t = lo
        while t < hi - 1e-6 { times.append(t); t += step }
        times.append(hi)
        return times.map { l in
            let o = smooth.offset(at: clipStart + l - sourceStart)
            let rot = smooth.rotation(at: clipStart + l - sourceStart)
            let scl = smooth.scale(at: clipStart + l - sourceStart)
            return (l, sign * o.dx, sign * o.dy, sign * rot, scl)
        }
    }

    /// El giro suavizado en `u` (segundos del clip), en grados.
    func rotation(at u: Double) -> Double {
        let s = smoothed(radius: 1)
        guard let first = s.first, let last = s.last else { return 0 }
        if u <= first.t { return first.rot }
        if u >= last.t { return last.rot }
        var lo = 0, hi = s.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if s[m].t <= u { lo = m } else { hi = m } }
        let a = s[lo], b = s[hi]
        let f = (u - a.t) / max(b.t - a.t, 1e-9)
        return a.rot + (b.rot - a.rot) * f
    }

    /// La escala suavizada en `u` (segundos del clip).
    func scale(at u: Double) -> Double {
        let s = smoothed(radius: 1)
        guard let first = s.first, let last = s.last else { return 1 }
        if u <= first.t { return first.scl }
        if u >= last.t { return last.scl }
        var lo = 0, hi = s.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if s[m].t <= u { lo = m } else { hi = m } }
        let a = s[lo], b = s[hi]
        let f = (u - a.t) / max(b.t - a.t, 1e-9)
        return a.scl + (b.scl - a.scl) * f
    }
}

/// El decodificador va en una extensión a propósito: si estuviera en el cuerpo del tipo, Swift dejaría de fabricar
/// el inicializador de miembro y `Sample(t:dx:dy:)` dejaría de existir. Y con `decodeIfPresent`, un proyecto
/// guardado antes del seguimiento planar sigue abriendo.
extension TrackData.Sample {
    enum CodingKeys: String, CodingKey { case t, dx, dy, rot, scl }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decode(Double.self, forKey: .t)
        dx = try c.decode(Double.self, forKey: .dx)
        dy = try c.decode(Double.self, forKey: .dy)
        rot = try c.decodeIfPresent(Double.self, forKey: .rot) ?? 0
        scl = try c.decodeIfPresent(Double.self, forKey: .scl) ?? 1
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(t, forKey: .t)
        try c.encode(dx, forKey: .dx)
        try c.encode(dy, forKey: .dy)
        try c.encode(rot, forKey: .rot)
        try c.encode(scl, forKey: .scl)
    }
}

extension TrackData {
    enum CodingKeys: String, CodingKey { case x, y, size, anchor, samples, planar, cuts, lostAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? 0.12
        anchor = try c.decodeIfPresent(Double.self, forKey: .anchor) ?? 0
        samples = try c.decodeIfPresent([Sample].self, forKey: .samples) ?? []
        planar = try c.decodeIfPresent(Bool.self, forKey: .planar) ?? false
        cuts = try c.decodeIfPresent([Double].self, forKey: .cuts) ?? []
        lostAt = try c.decodeIfPresent(Double.self, forKey: .lostAt)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(size, forKey: .size)
        try c.encode(anchor, forKey: .anchor)
        try c.encode(samples, forKey: .samples)
        try c.encode(planar, forKey: .planar)
        try c.encode(cuts, forKey: .cuts)
        try c.encodeIfPresent(lostAt, forKey: .lostAt)
    }
}
