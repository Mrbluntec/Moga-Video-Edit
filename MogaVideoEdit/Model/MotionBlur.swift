import Foundation

/// MOGA: desenfoque de movimiento al estilo After Effects. Estos son los ajustes de la composición
/// (su interruptor maestro y el obturador); cada capa tiene además su propio interruptor (`Clip.motionBlur`).
struct MotionBlur: Codable, Hashable {
    /// El interruptor maestro de la composición.
    var enabled = true
    /// Cuánto está abierto el obturador, en grados de un cuadro (0…720; 180 es medio cuadro).
    var shutterAngle: Double = 180
    /// Cuándo se abre respecto al cuadro, en grados (−360…360; −90 centra los 180° en el cuadro).
    var shutterPhase: Double = -90
    /// Muestras por cuadro (2…64).
    var samples = 16

    static let angleRange: ClosedRange<Double> = 0...720
    static let phaseRange: ClosedRange<Double> = -360...360
    static let sampleRange: ClosedRange<Int> = 2...64

    init(enabled: Bool = true) { self.enabled = enabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, true)
        shutterAngle = try c.value(.shutterAngle, 180)
        shutterPhase = try c.value(.shutterPhase, -90)
        samples = try c.value(.samples, 16)
    }
}

/// Lo que el compositor necesita para muestrear: los ajustes y la duración de un cuadro.
struct MotionBlurPlan {
    let settings: MotionBlur
    let frame: Double
    /// En el visor las muestras se ajustan a lo que la capa se mueve (la exportación usa siempre todas).
    let preview: Bool

    /// Nil cuando el maestro está apagado o el obturador no se abre.
    init?(_ settings: MotionBlur?, fps: Double, preview: Bool = false) {
        guard let settings, settings.enabled, settings.shutterAngle > 0, fps > 0 else { return nil }
        self.settings = settings
        frame = 1 / fps
        self.preview = preview
    }

    var samples: Int { settings.samples.clamped(to: MotionBlur.sampleRange) }

    /// Muestras del visor para una capa cuyo borde recorre `pixels` (del lienzo del visor) con el obturador
    /// abierto: una cada 2 px basta para que no se vean saltos, sin pasar nunca de las de la composición.
    /// Como el recorrido se mide en el lienzo, bajar la resolución del visor también las baja.
    func previewSamples(pixels: Double) -> Int {
        guard pixels.isFinite else { return samples }
        return min(samples, max(2, Int((min(pixels, 1000) / 2).rounded(.up)) + 1))
    }

    /// El grupo 3D con Z-buffer vuelve a dibujar la escena entera en cada muestra: en el visor, pocas.
    var sceneSamples: Int { preview ? min(samples, 5) : samples }

    /// Los instantes (el centro de cada tramo del obturador) que se promedian para el cuadro en `t`.
    func times(at t: Double, count: Int? = nil) -> [Double] {
        let n = max(1, count ?? samples)
        let open = t + settings.shutterPhase / 360 * frame
        let length = settings.shutterAngle.clamped(to: MotionBlur.angleRange) / 360 * frame
        return (0..<n).map { open + (Double($0) + 0.5) / Double(n) * length }
    }
}

extension Clip {
    /// Las capas que tienen imagen propia (el sonido, la cámara y las luces no).
    var canMotionBlur: Bool { kind == .video || kind == .image || kind == .solid || kind == .text || kind == .model3D }
    var hasMotionBlur: Bool { motionBlur == true && canMotionBlur }
}

extension Project {
    /// Pone o quita el interruptor en esas capas. La primera vez que se enciende una, enciende también el
    /// maestro (si la composición nunca tuvo ajustes), para que el efecto se vea.
    mutating func setMotionBlur(_ on: Bool, clips ids: Set<UUID>) {
        for i in clips.indices where ids.contains(clips[i].id) && clips[i].canMotionBlur {
            clips[i].motionBlur = on ? true : nil
        }
        if on, motionBlur == nil { motionBlur = MotionBlur() }
    }
}
