import CoreImage
import CoreGraphics

/// MOGA: transiciones de Deathcore Studio (linear_wipe y venetian_blinds) como máscaras de Core Image.
/// Descubren la imagen entrante: con `progress` 0 no se ve nada y con 1 se ve entera.
enum TransitionMasks {
    /// Barrido en diagonal con borde suave.
    static func linearWipe(_ image: CIImage, progress p: Double, angle: Double = 30, feather: Double = 0.15) -> CIImage {
        let box = image.extent
        guard !box.isInfinite, !box.isEmpty else { return image }
        let rad = angle * .pi / 180
        let dir = CGPoint(x: cos(rad), y: sin(rad))
        // Mitad de la proyección del cuadro sobre la dirección: de un borde al otro del barrido.
        let half = 0.5 * (abs(dir.x) * box.width + abs(dir.y) * box.height)
        let c = CGPoint(x: box.midX, y: box.midY)
        let f = max(0.002, feather * 0.5)
        let thresh = -f + p * (1 + 2 * f)           // de -f a 1+f
        func at(_ pos: Double) -> CIVector {        // pos 0...1 a lo largo de la dirección
            let s = (pos - 0.5) * 2 * half
            return CIVector(x: c.x + dir.x * s, y: c.y + dir.y * s)
        }
        let mask = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": at(thresh - f), "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 1),
            "inputPoint1": at(thresh + f), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
        ])?.outputImage
        return apply(mask, to: image, box: box)
    }

    /// Lamas paralelas que se abren desde su centro.
    static func blinds(_ image: CIImage, progress p: Double, angle: Double = 90, width: Double = 0.12, feather: Double = 0.2) -> CIImage {
        let box = image.extent
        guard !box.isInfinite, !box.isEmpty else { return image }
        let pitch = max(4, width * min(box.width, box.height))
        let f = max(0.01, feather * 0.5)
        let thresh = -f + p * (1 + 2 * f)
        // Una lama: onda triangular (1 en el centro, 0 en los bordes), de 1 px de alto, que se repite sin fin.
        func ramp(_ x0: Double, _ x1: Double, _ c0: Double, _ c1: Double) -> CIImage? {
            CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: x0, y: 0), "inputColor0": CIColor(red: c0, green: c0, blue: c0),
                "inputPoint1": CIVector(x: x1, y: 0), "inputColor1": CIColor(red: c1, green: c1, blue: c1),
            ])?.outputImage
        }
        guard let rise = ramp(0, pitch / 2, 0, 1)?.cropped(to: CGRect(x: 0, y: 0, width: pitch / 2, height: 1)) else { return image }
        let fall = rise.transformed(by: CGAffineTransform(scaleX: -1, y: 1).concatenating(CGAffineTransform(translationX: pitch, y: 0)))
        let tri = rise.composited(over: fall).cropped(to: CGRect(x: 0, y: 0, width: pitch, height: 1))
        let rad = angle * .pi / 180
        // El centro de una lama cae en el centro del cuadro; luego se gira el conjunto.
        let place = CGAffineTransform(translationX: box.midX - pitch / 2, y: 0)
            .concatenating(CGAffineTransform(translationX: -box.midX, y: -box.midY))
            .concatenating(CGAffineTransform(rotationAngle: rad))
            .concatenating(CGAffineTransform(translationX: box.midX, y: box.midY))
        // Lo visible: tri > 1 - thresh, con un borde de ancho 2f. El resultado va al canal alfa.
        let k = 1 / (2 * f)
        let b = 0.5 - (1 - thresh) * k
        let mask = tri.applyingFilter("CIAffineTile")
            .transformed(by: place)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: k, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: b),
            ])
            .applyingFilter("CIColorClamp")
        return apply(mask, to: image, box: box)
    }

    private static func apply(_ mask: CIImage?, to image: CIImage, box: CGRect) -> CIImage {
        guard let mask else { return image }
        return image.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: mask.cropped(to: box),
        ]).cropped(to: box)
    }
}
