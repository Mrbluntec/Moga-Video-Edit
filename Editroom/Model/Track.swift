import Foundation

/// MOGA: seguimiento de un punto de un clip (como el tracker de un punto de Deathcore). Guarda dónde se puso el
/// objetivo y cuánto se movió después, en fracciones del cuadro. Sólo depende de Foundation.
struct TrackData: Codable, Hashable {
    struct Sample: Codable, Hashable {
        /// Segundos desde el inicio del clip.
        var t: Double
        /// Cuánto se ha movido respecto al instante del ancla, en fracciones del cuadro (y hacia abajo).
        var dx: Double
        var dy: Double
    }

    /// Centro del objetivo en el cuadro (0...1, y hacia abajo) en el instante del ancla.
    var x = 0.5
    var y = 0.5
    /// Lado de la caja, como fracción del alto del cuadro.
    var size = 0.12
    /// Segundos desde el inicio del clip en que se puso el objetivo.
    var anchor = 0.0
    var samples: [Sample] = []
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
            return Sample(t: samples[i].t, dx: span.map(\.dx).reduce(0, +) / Double(span.count),
                          dy: span.map(\.dy).reduce(0, +) / Double(span.count))
        }
    }

    /// Las claves de Position que reproducen (o cancelan) el movimiento, para un clip que empieza en `clipStart` y dura
    /// `length`; `sourceStart` es el inicio del clip seguido en la misma línea de tiempo. Una cada `step` segundos.
    func keys(sign: Double, sourceStart: Double, clipStart: Double, length: Double, step: Double = 0.1)
        -> [(t: Double, dx: Double, dy: Double)] {
        guard isTracked else { return [] }
        let smooth = TrackData(x: x, y: y, size: size, anchor: anchor, samples: smoothed(radius: 1), lostAt: lostAt)
        let lo = max(0, sourceStart + (samples.first?.t ?? 0) - clipStart)
        let hi = min(length, sourceStart + (samples.last?.t ?? 0) - clipStart)
        guard hi > lo else { return [] }
        var times: [Double] = []
        var t = lo
        while t < hi - 1e-6 { times.append(t); t += step }
        times.append(hi)
        return times.map { l in
            let o = smooth.offset(at: clipStart + l - sourceStart)
            return (l, sign * o.dx, sign * o.dy)
        }
    }
}
