import AVFoundation
import Vision
import CoreGraphics
import simd

/// MOGA: estabilizador planar. Registra cada cuadro contra el cuadro ancla con la homografía de Vision y de ahí
/// saca el giro, la escala y el desplazamiento del contenido. Sólo depende de Foundation, AVFoundation, Vision y
/// CoreGraphics.
///
/// El convenio está medido, no supuesto:
/// - `warpTransform` mapea la imagen flotante (el cuadro) HACIA la imagen de referencia (la ancla). Para el
///   desplazamiento del contenido al revés hace falta la inversa.
/// - La matriz de Vision viene guardada por columnas: la fila lógica `i` es la columna `i` del array, es decir
///   `M(i,j) = warp[j][i]`.
/// - El giro se mide en la convención de la imagen (fila 0 arriba): positivo = HORARIO en pantalla, igual que la
///   clave `rotation` del compositor.
enum PlanarTracker {
    struct Sample: Sendable {
        /// Segundos desde el inicio del clip.
        var t: Double
        /// Giro del contenido respecto del primer cuadro, en grados (horario en pantalla).
        var rot: Double
        /// Escala del contenido respecto del primer cuadro (1 es igual que el primer cuadro).
        var scale: Double
        /// Desplazamiento del centro del contenido, en fracciones del cuadro (y hacia abajo).
        var dx: Double
        var dy: Double
    }

    struct Output: Sendable {
        var samples: [Sample]
        /// Cuadro en el que se perdió el registro (segundos desde el inicio del clip), si se perdió.
        var lostAt: Double?
        /// Tiempos (segundos desde el inicio del clip) de los cortes de plano: en cada uno se vuelve a anclar.
        var cuts: [Double]
    }

    enum Failure: Error, LocalizedError {
        case noFrame
        var errorDescription: String? { "The clip's frame couldn't be read." }
    }

    /// Lado mayor con el que se analiza el cuadro. La homografía de Vision no necesita más: con 960 px basta para
    /// medir el giro con una décima de grado.
    static let analysisSize: CGFloat = 960

    /// Diferencia de luminancia entre dos cuadros seguidos a partir de la cual se mira si hay un corte. Medido en
    /// el clip de prueba: el ruido de un plano está por debajo de 0,004 y un barrido rápido llega a 0,11.
    static let cutTrigger: Double = 0.045
    /// Diferencia a partir de la cual es un corte de plano y no hace falta comprobar nada más.
    static let hardCut: Double = 0.15
    /// Lado del cuadrito en que se compara la luminancia para detectar el corte.
    private static let probeSize = 64
    private static let probeHeight = 36

    /// `times`: para cada paso, los segundos del clip y los del archivo. `anchor` es el índice del paso ancla.
    /// `canvas` es el tamaño de la composición; `scale` es el encuadre del clip, para traducir los píxeles del
    /// cuadro a fracciones de la composición.
    static func run(url: URL, times: [(local: Double, source: Double)], anchor: Int,
                    canvas: CGSize, scale: Double,
                    progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Output {
        guard !times.isEmpty, anchor >= 0, anchor < times.count else { return Output(samples: [], lostAt: nil, cuts: []) }
        let asset = AVURLAsset(url: url)
        let gen = FrameGrab.generator(for: asset, maxSize: CGSize(width: analysisSize, height: analysisSize))

        func frame(_ i: Int) async -> CGImage? {
            try? await gen.image(at: FrameGrab.time(times[i].source)).image
        }
        /// El registro de un cuadro contra una referencia: el movimiento del contenido, si lo hubo.
        func register(_ image: CGImage, against reference: CGImage) -> Motion? {
            let request = VNHomographicImageRegistrationRequest(targetedCGImage: reference)
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            guard (try? handler.perform([request])) != nil,
                  let obs = request.results?.first as? VNImageHomographicAlignmentObservation else { return nil }
            return PlanarTracker.motion(warp: obs.warpTransform, center: (Double(reference.width) / 2, Double(reference.height) / 2))
        }
        guard let reference = await frame(anchor) else { throw Failure.noFrame }
        let W = Double(reference.width), H = Double(reference.height)
        // Cuánto del cuadro ocupa la imagen (ajustada), como fracción del ancho y del alto de la composición.
        let fit = min(Double(canvas.width) / W, Double(canvas.height) / H)
        let fitW = W * fit / Double(canvas.width)
        let fitH = H * fit / Double(canvas.height)
        let k = max(scale, 0.01)
        // El centro de la imagen analizada, en píxeles de fila.
        let cx = W / 2, cy = H / 2
        let center = (x: cx, y: cy)

        // El ancla cambia cuando hay un corte: a partir de ahí se mide contra el cuadro del corte.
        var anchorImage = reference
        // El movimiento acumulado desde el primer cuadro del clip (escala, giro, desplazamiento del centro).
        var acc = Transform(scale: 1, rot: 0, dx: 0, dy: 0)
        // El movimiento acumulado en el ancla: el acumulado es la composición de éste con lo medido en el cuadro.
        var anchorTransform = acc
        // La cadena: el movimiento acumulado cuadro a cuadro. Mide bien cuando la cámara se mueve mucho (el
        // registro contra el ancla se pierde), pero acumula error: por eso el ancla lo corrige cuando concuerda.
        var chain = acc
        var previousImage: CGImage?
        var previousProbe: [UInt8]?

        var out: [Sample] = []
        var lostAt: Double?
        var cuts: [Double] = []
        for i in times.indices {
            if Task.isCancelled { break }
            guard let img = i == anchor ? reference : await frame(i) else {
                lostAt = times[i].local
                break
            }
            let probe = gray(img)
            if i == anchor {
                // El ancla es la referencia: no hay movimiento que medir.
                out.append(Sample(t: times[i].local, rot: 0, scale: 1, dx: 0, dy: 0))
                previousImage = img
                previousProbe = probe
                progress(Double(i) / Double(max(times.count - 1, 1)))
                continue
            }
            // ¿Es un corte de plano? La diferencia con el cuadro anterior lo avisa; el registro entre los dos
            // decide. A través de un corte no hay nada que emparejar: Vision devuelve la identidad, o un movimiento
            // imposible (un salto de escala o de giro que ninguna cámara hace en un cuadro). Un barrido rápido, en
            // cambio, se registra como un movimiento de verdad.
            var isCut = false
            if let pp = previousProbe, let pi = previousImage, let g = probe {
                let diff = difference(g, pp)
                if diff > hardCut {
                    isCut = true
                } else if diff > cutTrigger {
                    if let rel = register(img, against: pi) {
                        isCut = rel.isIdentity || !rel.isPlausible(width: W)
                    } else {
                        isCut = true
                    }
                }
            }
            if isCut {
                cuts.append(times[i].local)
                // El ancla pasa a ser este cuadro y el movimiento acumulado sigue donde estaba, para que las
                // claves no den un salto al cambiar de plano.
                anchorImage = img
                anchorTransform = acc
                chain = acc
                previousImage = img
                previousProbe = probe
                out.append(Sample(t: times[i].local, rot: acc.rot, scale: acc.scale,
                                  dx: acc.dx / W * fitW * k, dy: acc.dy / H * fitH * k))
                progress(Double(i) / Double(max(times.count - 1, 1)))
                continue
            }
            // La cadena: el movimiento de este cuadro respecto del anterior, sumado al de antes. El paso va
            // primero: el movimiento acumulado va desde el primer cuadro, y el paso, del anterior a éste.
            guard let step = register(img, against: previousImage ?? anchorImage) else {
                lostAt = times[i].local
                break
            }
            chain = step.transform.composed(with: chain, around: center)
            previousImage = img
            previousProbe = probe
            // El ancla: la medición directa del movimiento respecto del cuadro de referencia. No deriva, pero se
            // pierde cuando la cámara se mueve mucho o la textura es repetitiva; por eso sólo se usa cuando
            // concuerda con la cadena, y entonces además corrige la deriva de la cadena.
            var measured = chain
            if let againstAnchor = register(img, against: anchorImage) {
                let direct = againstAnchor.transform.composed(with: anchorTransform, around: center)
                if direct.agrees(with: chain, width: W) {
                    measured = direct
                    chain = direct
                }
            }
            acc = measured
            // Los píxeles del cuadro van a fracciones de la composición, con el mismo encuadre que usa el
            // tracker de un punto: el desplazamiento del centro, escalado por el encuadre del clip.
            out.append(Sample(t: times[i].local, rot: acc.rot, scale: acc.scale,
                              dx: acc.dx / W * fitW * k, dy: acc.dy / H * fitH * k))
            progress(Double(i) / Double(max(times.count - 1, 1)))
        }
        return Output(samples: out, lostAt: lostAt, cuts: cuts)
    }

    /// La homografía de Vision (`warpTransform`), en la convención de la imagen.
    struct Motion {
        /// Giro del contenido respecto del ancla, en grados (horario en pantalla).
        var rot: Double
        /// Escala del contenido respecto del ancla.
        var scale: Double
        /// Desplazamiento del centro del contenido, en píxeles de fila (y hacia abajo).
        var dx: Double
        var dy: Double

        /// Sin movimiento: es lo que devuelve el registro cuando no hay nada que emparejar.
        var isIdentity: Bool {
            abs(scale - 1) < 0.02 && abs(rot) < 0.5 && (dx * dx + dy * dy) < 2.25
        }

        /// El mismo movimiento, como transformada acumulada.
        var transform: Transform { Transform(scale: scale, rot: rot, dx: dx, dy: dy) }

        /// Lo que una cámara puede hacer de un cuadro al siguiente: un poco de zoom, un poco de giro y un avance
        /// que no se salga del cuadro. Lo que se sale de esto no es una cámara: es un corte.
        func isPlausible(width: Double) -> Bool {
            scale > 0.85 && scale < 1.18 && abs(rot) < 10 && (dx * dx + dy * dy) < pow(width * 0.2, 2)
        }
    }

    /// Un movimiento acumulado: escala, giro (horario en pantalla) y desplazamiento del centro (píxeles, y hacia
    /// abajo), alrededor de un centro.
    struct Transform {
        var scale: Double
        var rot: Double
        var dx: Double
        var dy: Double

        /// El giro alrededor de un centro, en la convención de la pantalla (y hacia abajo): el vector a la derecha
        /// (1, 0) gira hacia abajo (cos, sin), o sea, en sentido horario.
        static func rotate(_ v: (x: Double, y: Double), _ degrees: Double) -> (x: Double, y: Double) {
            let r = degrees * Double.pi / 180
            let co = cos(r), si = sin(r)
            return (v.x * co - v.y * si, v.x * si + v.y * co)
        }

        /// Si dos mediciones del mismo movimiento concuerdan. La cadena y el ancla tienen que estar de acuerdo
        /// para que el ancla valga: si no, el ancla se ha quedado atrás (la cámara se movió mucho) y manda la
        /// cadena.
        func agrees(with other: Transform, width: Double) -> Bool {
            abs(scale - other.scale) < 0.05 && abs(rot - other.rot) < 5
                && hypot(dx - other.dx, dy - other.dy) < width * 0.05
        }

        /// La composición de dos movimientos: primero `other` y después éste, los dos alrededor de `center`.
        /// (El orden importa: un giro y una traslación no se commutan.)
        func composed(with other: Transform, around center: (x: Double, y: Double)) -> Transform {
            // La forma afín de un giro y una escala alrededor de un centro: q = c - s R c + p.
            func affine(_ t: Transform) -> (x: Double, y: Double) {
                let rc = Transform.rotate(center, t.rot)
                return (center.x - t.scale * rc.x + t.dx, center.y - t.scale * rc.y + t.dy)
            }
            let qo = affine(other)
            let qt = affine(self)
            let s = other.scale * scale
            let r = other.rot + rot
            let ro = Transform.rotate((x: qo.x, y: qo.y), other.rot)
            let q = (x: other.scale * ro.x + qt.x, y: other.scale * ro.y + qt.y)
            // Y de vuelta al desplazamiento del centro.
            let rc = Transform.rotate(center, r)
            return Transform(scale: s, rot: r, dx: s * rc.x + q.x - center.x, dy: s * rc.y + q.y - center.y)
        }
    }

    /// Descompone la homografía en el movimiento del contenido respecto del ancla.
    ///
    /// El convenio está medido sobre un vídeo con temblor conocido (tres modos: sólo traslación, sólo giro y
    /// sólo escala), no deducido:
    /// - La matriz de Vision viene guardada por columnas: la fila lógica `i` es la columna `i` del array, o sea
    ///   `M(i,j) = warp[j][i]`.
    /// - La homografía describe el movimiento del contenido, de la referencia al cuadro. No hay que invertirla.
    /// - Vision mide con la Y hacia arriba (como sus cajas normalizadas) y la pantalla la tiene hacia abajo: el giro
    ///   y la componente vertical del desplazamiento cambian de signo al pasar a pantalla.
    static func motion(warp: simd_float3x3, center: (x: Double, y: Double)) -> Motion? {
        // M lógica, normalizada por su última fila para que el denominador valga 1 en el centro.
        func m(_ i: Int, _ j: Int) -> Double { Double(warp[j][i]) }
        let n = m(2, 2)
        guard abs(n) > 1e-9 else { return nil }
        let a = m(0, 0) / n, b = m(0, 1) / n, c = m(1, 0) / n, d = m(1, 1) / n
        let e = m(0, 2) / n, f = m(1, 2) / n
        let g = m(2, 0) / n, i2 = m(2, 1) / n, j2 = m(2, 2) / n
        // El punto del ancla al que cae el centro del contenido, y el desplazamiento resultante.
        let w = g * center.x + i2 * center.y + j2
        guard abs(w) > 1e-9 else { return nil }
        let px = (a * center.x + b * center.y + e) / w
        let py = (c * center.x + d * center.y + f) / w
        return Motion(rot: -atan2(c, a) * 180 / Double.pi,
                      scale: (a * a + c * c).squareRoot(),
                      dx: px - center.x,
                      dy: -(py - center.y))
    }

    // MARK: Detección de cortes

    /// El cuadro reducido a una rejilla de luminancia, para compararlo con el anterior.
    private static func gray(_ img: CGImage) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: probeSize * probeHeight)
        guard let ctx = CGContext(data: &buffer, width: probeSize, height: probeHeight, bitsPerComponent: 8,
                                  bytesPerRow: probeSize, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: probeSize, height: probeHeight))
        return buffer
    }

    /// La diferencia media entre dos rejillas de luminancia, de 0 a 1.
    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var sum = 0.0
        for i in a.indices { sum += abs(Double(a[i]) - Double(b[i])) }
        return sum / Double(a.count) / 255.0
    }
}
