import CoreImage
import CoreGraphics

/// MOGA: una imagen de muestra hecha con generadores de Core Image, para las miniaturas del panel Effects y para
/// probar los efectos sin depender de ningún medio: cielo en degradado, formas con borde, luces y una franja oscura.
enum FXSample {
    static func make(width: Int = 192, height: Int = 120) -> CIImage {
        let box = CGRect(x: 0, y: 0, width: width, height: height)
        let w = Double(width), h = Double(height)
        var img = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: h), "inputColor0": CIColor(red: 0.95, green: 0.62, blue: 0.30),
            "inputPoint1": CIVector(x: w, y: 0), "inputColor1": CIColor(red: 0.20, green: 0.35, blue: 0.75),
        ])!.outputImage!.cropped(to: box)
        func rect(_ x: Double, _ y: Double, _ rw: Double, _ rh: Double, _ c: CIColor) {
            let r = CGRect(x: x * w, y: y * h, width: rw * w, height: rh * h)
            img = CIImage(color: c).cropped(to: r).composited(over: img)
        }
        func dot(_ x: Double, _ y: Double, _ r: Double, _ c: CIColor) {
            let d = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: x * w, y: y * h), "inputRadius0": r * h * 0.85, "inputRadius1": r * h,
                "inputColor0": c, "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
            ])!.outputImage!.cropped(to: box)
            img = d.composited(over: img)
        }
        rect(0, 0, 1, 0.22, CIColor(red: 0.10, green: 0.12, blue: 0.16))                 // suelo
        rect(0.10, 0.22, 0.20, 0.38, CIColor(red: 0.62, green: 0.18, blue: 0.28))        // bloques
        rect(0.40, 0.22, 0.16, 0.55, CIColor(red: 0.95, green: 0.93, blue: 0.88))
        rect(0.66, 0.22, 0.24, 0.28, CIColor(red: 0.20, green: 0.62, blue: 0.45))
        dot(0.78, 0.82, 0.12, CIColor(red: 1, green: 0.97, blue: 0.80))                  // sol
        dot(0.22, 0.75, 0.05, CIColor(red: 1, green: 1, blue: 1))                        // luces
        dot(0.58, 0.88, 0.04, CIColor(red: 1, green: 0.9, blue: 0.7))
        return img
    }
}
