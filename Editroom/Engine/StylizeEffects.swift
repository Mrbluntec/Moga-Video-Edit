import CoreImage
import CoreGraphics

/// MOGA: aplica `Stylize` a la imagen de un clip con filtros integrados de Core Image (sin kernels propios).
/// Siempre devuelve una imagen con la extensión de entrada: los filtros que desbordan se recortan, y lo que
/// estaba transparente (barras de un clip más pequeño que el cuadro) sigue transparente.
enum StylizeEffects {
    static func apply(_ image: CIImage, _ s: Stylize, time: Double) -> CIImage {
        let box = image.extent
        guard !box.isInfinite, !box.isEmpty, !s.isNeutral else { return image }
        var out = image

        if s.mirror != .none { out = mirror(out, s.mirror, box) }
        if s.pixelate > 0 { out = pixelate(out, s.pixelate, box) }
        if s.glitch > 0 { out = glitch(out, s.glitch, time: time, box: box) }
        if s.aberration > 0 { out = aberration(out, s.aberration, box) }
        if s.grain > 0 { out = grain(out, s.grain, time: time, box: box) }
        if s.vignette > 0 { out = vignette(out, s.vignette, box) }

        // Lo que no había en el original (transparencia) no debe aparecer por culpa de un filtro.
        return out.cropped(to: box).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: image])
    }

    // MARK: - Efectos

    /// La mitad izquierda (o la de arriba) se refleja sobre la otra.
    private static func mirror(_ image: CIImage, _ mode: Stylize.Mirror, _ box: CGRect) -> CIImage {
        switch mode {
        case .none:
            return image
        case .left:
            let half = CGRect(x: box.minX, y: box.minY, width: box.width / 2, height: box.height)
            // Se voltea alrededor del eje vertical que pasa por el centro.
            // concatenating aplica en el orden escrito (scaledBy aplicaría la escala primero y la mitad saldría del cuadro).
            let flip = CGAffineTransform(translationX: -box.midX, y: 0)
                .concatenating(CGAffineTransform(scaleX: -1, y: 1))
                .concatenating(CGAffineTransform(translationX: box.midX, y: 0))
            return image.cropped(to: half).transformed(by: flip).composited(over: image).cropped(to: box)
        case .top:
            // En Core Image la "y" crece hacia arriba: la parte de arriba es la de mayor y.
            let half = CGRect(x: box.minX, y: box.midY, width: box.width, height: box.height / 2)
            let flip = CGAffineTransform(translationX: 0, y: -box.midY)
                .concatenating(CGAffineTransform(scaleX: 1, y: -1))
                .concatenating(CGAffineTransform(translationX: 0, y: box.midY))
            return image.cropped(to: half).transformed(by: flip).composited(over: image).cropped(to: box)
        }
    }

    /// Franjas horizontales desplazadas. Todo sale de una función del tiempo (12 cambios por segundo),
    /// así el visor y la exportación dan el mismo fotograma.
    private static func glitch(_ image: CIImage, _ amount: Double, time: Double, box: CGRect) -> CIImage {
        let step = floor(time * 12)
        func rnd(_ i: Double) -> Double {
            let v = sin(i * 12.9898 + step * 78.233) * 43758.5453
            return v - floor(v)
        }
        let k = amount / 100
        let bands = 2 + Int(k * 8)
        var out = image
        for i in 0..<bands {
            let n = Double(i)
            let h = box.height * (0.02 + rnd(n * 3 + 1) * 0.10)
            let y = box.minY + rnd(n * 3 + 2) * (box.height - h)
            // Con poca fuerza no todas las franjas saltan en cada golpe.
            guard rnd(n * 3 + 3) < 0.35 + k * 0.65 else { continue }
            let dx = (rnd(n * 7 + 5) - 0.5) * 2 * box.width * 0.18 * k
            let strip = CGRect(x: box.minX, y: y, width: box.width, height: h)
            out = image.cropped(to: strip)
                .transformed(by: CGAffineTransform(translationX: dx, y: 0))
                .cropped(to: strip)
                .composited(over: out)
        }
        return out.cropped(to: box)
    }

    private static func pixelate(_ image: CIImage, _ amount: Double, _ box: CGRect) -> CIImage {
        // De bloques de 2 px a ~5 % del lado menor del cuadro.
        let block = 2 + amount / 100 * min(box.width, box.height) * 0.05
        return image.applyingFilter("CIPixellate", parameters: [
            kCIInputScaleKey: block,
            kCIInputCenterKey: CIVector(x: box.minX, y: box.minY),
        ]).cropped(to: box)
    }

    /// Rojo hacia un lado y azul hacia el otro; el verde se queda en su sitio.
    private static func aberration(_ image: CIImage, _ amount: Double, _ box: CGRect) -> CIImage {
        let d = amount / 100 * box.width * 0.012
        // Opaco para sumar canales sin que la transparencia se acumule; el recorte final devuelve la forma original.
        let opaque = image.composited(over: CIImage(color: .black).cropped(to: box))
        func channel(_ r: Double, _ g: Double, _ b: Double) -> CIImage {
            opaque.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }
        let red = channel(1, 0, 0).transformed(by: CGAffineTransform(translationX: -d, y: 0))
        let green = channel(0, 1, 0)
        let blue = channel(0, 0, 1).transformed(by: CGAffineTransform(translationX: d, y: 0))
        // Máximo y no suma: los tres canales son disjuntos y así el alfa se queda en 1 (con la suma valdría 3
        // y la imagen saldría oscura).
        let sum = red.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
        return sum.cropped(to: box)
    }

    /// Ruido gris que se mueve de un fotograma a otro (función del tiempo, así la exportación sale igual que el visor).
    private static func grain(_ image: CIImage, _ amount: Double, time: Double, box: CGRect) -> CIImage {
        let k = amount / 100 * 0.45
        let jitter = CGAffineTransform(translationX: CGFloat(sin(time * 91.7) * 300), y: CGFloat(cos(time * 47.3) * 300))
        let noise = (CIFilter(name: "CIRandomGenerator")?.outputImage ?? CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)))
            .transformed(by: jitter)
            .cropped(to: box)
            .applyingFilter("CIColorMatrix", parameters: [
                // Gris = media de los tres canales; k controla la amplitud alrededor de 0,5.
                "inputRVector": CIVector(x: k / 3, y: k / 3, z: k / 3, w: 0),
                "inputGVector": CIVector(x: k / 3, y: k / 3, z: k / 3, w: 0),
                "inputBVector": CIVector(x: k / 3, y: k / 3, z: k / 3, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0.5 - 0.5 * k, y: 0.5 - 0.5 * k, z: 0.5 - 0.5 * k, w: 1),
            ])
        return noise.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: box)
    }

    private static func vignette(_ image: CIImage, _ amount: Double, _ box: CGRect) -> CIImage {
        // CIVignette trabaja sobre el centro de la imagen; el radio cubre la diagonal.
        let intensity = amount / 100 * 1.6
        let radius = Double(hypot(box.width, box.height)) / 2 / Double(max(box.width, box.height)) * 1.4
        return image.applyingFilter("CIVignette", parameters: [
            kCIInputIntensityKey: intensity,
            kCIInputRadiusKey: radius,
        ]).cropped(to: box)
    }
}
