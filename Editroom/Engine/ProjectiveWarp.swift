import CoreGraphics
import CoreImage
import Foundation

/// MOGA: proyección de una capa 3D. Se remuestrea el dibujo de la capa con la homografía de la cámara.
///
/// Se hace a mano y no con `CIPerspectiveCorrection` porque el filtro de Core Image no deja fijar la
/// correspondencia entre el cuadrilátero de control y las esquinas del resultado de forma inequívoca (medido: la
/// salida sale recortada y desplazada, y la carta no se ve más grande sino más pequeña).
enum ProjectiveWarp {
    /// La homografía en COLUMNAS (`m(i,j) = h[j*3 + i]`): lleva el cuadro de la capa (coordenadas `fit`, de −1 a 1
    /// con la Y hacia abajo) al lugar donde lo dibuja la cámara.
    /// Devuelve nil si la imagen no se puede leer o la homografía no sirve.
    /// `shade` multiplica el color de la capa (el difuso de la luz 3D) y `spec` le suma el brillo especular
    /// con su caida radial, como el shader de Deathcore (`color.rgb * shade + spec * radial * alpha`).
    static func warp(_ image: CIImage, with h: [Double], canvas: CGSize, context: CIContext,
                     shade: Double = 1, spec: Double = 0) -> CIImage? {
        guard let inv = Transform3D.invert3x3(h) else { return nil }
        let src = image.extent
        let sw = Int(src.width.rounded()), sh = Int(src.height.rounded())
        let dw = Int(canvas.width.rounded()), dh = Int(canvas.height.rounded())
        guard sw > 1, sh > 1, dw > 1, dh > 1 else { return nil }
        guard let cg = context.createCGImage(image, from: CGRect(x: 0, y: 0, width: CGFloat(sw), height: CGFloat(sh))) else { return nil }

        // Los píxeles de la capa, en fila (el contexto de Core Graphics crece hacia arriba: la fila 0 del
        // búfer es la de abajo, asi que al muestrear se invierte la fila).
        var bytes = [UInt8](repeating: 0, count: sw * sh * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &bytes, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: CGFloat(sw), height: CGFloat(sh)))

        // El resultado: el mismo tamaño que el lienzo.
        var out = [UInt8](repeating: 0, count: dw * dh * 4)
        for y in 0..<dh {
            let fy = 2 * (Double(y) + 0.5) / Double(dh) - 1
            for x in 0..<dw {
                let fx = 2 * (Double(x) + 0.5) / Double(dw) - 1
                // El punto de la capa que cae aquí (la homografía al revés).
                let den = inv[2] * fx + inv[5] * fy + inv[8]
                guard abs(den) > 1e-9 else { continue }
                let qx = (inv[0] * fx + inv[3] * fy + inv[6]) / den
                let qy = (inv[1] * fx + inv[4] * fy + inv[7]) / den
                // Del cuadro de la capa a sus píxeles (origen arriba-izquierda).
                let sx = (qx + 1) / 2 * Double(sw) - 0.5
                let sy = (qy + 1) / 2 * Double(sh) - 0.5
                let i = ((dh - 1 - y) * dw + x) * 4
                if sx < 0 || sy < 0 || sx > Double(sw - 1) || sy > Double(sh - 1) { continue }
                // Bilineal, para que el borde no staircase.
                let x0 = Int(sx), y0 = Int(sy)
                let x1 = min(x0 + 1, sw - 1), y1 = min(y0 + 1, sh - 1)
                let ax = sx - Double(x0), ay = sy - Double(y0)
                let r0 = sh - 1 - y0, r1 = sh - 1 - y1
                // La caida radial del brillo especular, en las coordenadas de la capa.
                let radial = max(0.25, min(1, 1 - ((sx + 0.5) / Double(sw) - 0.5) * ((sx + 0.5) / Double(sw) - 0.5) * 1.6
                                               - ((sy + 0.5) / Double(sh) - 0.5) * ((sy + 0.5) / Double(sh) - 0.5) * 1.6))
                let alpha = Double(bytes[(r0 * sw + x0) * 4 + 3])
                for c in 0..<3 {
                    let p00 = Double(bytes[(r0 * sw + x0) * 4 + c])
                    let p10 = Double(bytes[(r0 * sw + x1) * 4 + c])
                    let p01 = Double(bytes[(r1 * sw + x0) * 4 + c])
                    let p11 = Double(bytes[(r1 * sw + x1) * 4 + c])
                    var v = p00 * (1 - ax) * (1 - ay) + p10 * ax * (1 - ay) + p01 * (1 - ax) * ay + p11 * ax * ay
                    v = v * shade + spec * radial * alpha
                    out[i + c] = UInt8(max(0, min(255, v.rounded())))
                }
                // El alfa no lo toca la luz.
                out[i + 3] = UInt8(max(0, min(255, alpha.rounded())))
            }
        }
        guard let dst = CGContext(data: &out, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: dw * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage() else { return nil }
        return CIImage(cgImage: dst)
    }
}
