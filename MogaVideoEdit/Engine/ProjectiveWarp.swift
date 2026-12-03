import CoreGraphics
import CoreImage
import Foundation

/// MOGA: proyección de una capa 3D en GPU mediante Core Image (`CIKernel`).
///
/// Evalúa la homografía inversa en cada píxel del lienzo directamente en la GPU, sin bajar la
/// imagen a CPU (`createCGImage` / `CGContext`). Aplica muestreo bilineal por hardware y la
/// iluminación 3D (difuso `shade` + especular `spec` con caída radial en coordenadas de la capa).
///
/// No usa `CIPerspectiveCorrection` porque ese filtro rectifica un cuadrilátero a rectángulo y
/// no permite expresar la homografía arbitraria de cámara (incluyendo capas que cruzan el plano
/// de la cámara) ni combinar el sombreado 3D en un solo pase.
enum ProjectiveWarp {
    // Compilado una sola vez a Metal por el backend de Core Image.
    private static let kernel: CIKernel? = {
        let src = """
        kernel vec4 mogaProjectiveWarp(
            sampler src,
            vec4 row0,
            vec4 row1,
            vec4 row2,
            vec4 dims,
            vec4 light
        ) {
            vec2 dc = destCoord();
            float fx = 2.0 * dc.x / dims.z - 1.0;
            float fy = 2.0 * dc.y / dims.w - 1.0;
            vec3 p = vec3(fx, fy, 1.0);
            float den = dot(row2.xyz, p);
            if (abs(den) <= 1e-6) {
                return vec4(0.0);
            }
            float qx = dot(row0.xyz, p) / den;
            float qy = dot(row1.xyz, p) / den;
            float px = (qx + 1.0) * 0.5 * dims.x;
            float py = (qy + 1.0) * 0.5 * dims.y;
            if (px < 0.5 || py < 0.5 || px > dims.x - 0.5 || py > dims.y - 0.5) {
                return vec4(0.0);
            }
            vec4 c = sample(src, samplerTransform(src, vec2(px, py)));
            vec2 u = vec2(qx * 0.5, qy * 0.5);
            float radial = clamp(1.0 - (u.x * u.x + u.y * u.y) * 1.6, 0.25, 1.0);
            vec3 rgb = clamp(c.rgb * light.x + vec3(light.y * radial * c.a), 0.0, 1.0);
            return vec4(rgb, c.a);
        }
        """
        return CIKernel(source: src)
    }()

    /// La homografía en COLUMNAS (`m(i,j) = h[j*3 + i]`): lleva el cuadro de la capa (coordenadas `fit`, de −1 a 1
    /// con la Y hacia abajo) al lugar donde lo dibuja la cámara.
    /// Devuelve nil si la imagen no se puede leer o la homografía no sirve.
    /// `shade` multiplica el color de la capa (el difuso de la luz 3D) y `spec` le suma el brillo especular
    /// con su caída radial, como el shader de Deathcore (`color.rgb * shade + spec * radial * alpha`).
    static func warp(_ image: CIImage, with h: [Double], canvas: CGSize, context: CIContext,
                     shade: Double = 1, spec: Double = 0) -> CIImage? {
        guard let inv = Transform3D.invert3x3(h), inv.count >= 9 else { return nil }
        let src = image.extent
        let sw = src.width.rounded(), sh = src.height.rounded()
        let dw = canvas.width.rounded(), dh = canvas.height.rounded()
        guard sw > 1, sh > 1, dw > 1, dh > 1 else { return nil }
        guard let k = kernel else { return nil }

        // Normalizar origen de la imagen fuente a (0, 0) si no lo está.
        let aligned = (src.origin.x != 0 || src.origin.y != 0)
            ? image.transformed(by: CGAffineTransform(translationX: -src.origin.x, y: -src.origin.y))
            : image
        let srcRect = CGRect(x: 0, y: 0, width: sw, height: sh)
        let dstRect = CGRect(x: 0, y: 0, width: dw, height: dh)

        let row0 = CIVector(x: inv[0], y: inv[3], z: inv[6], w: 0)
        let row1 = CIVector(x: inv[1], y: inv[4], z: inv[7], w: 0)
        let row2 = CIVector(x: inv[2], y: inv[5], z: inv[8], w: 0)
        let dims = CIVector(x: sw, y: sh, z: dw, w: dh)
        let light = CIVector(x: shade, y: spec, z: 0, w: 0)

        return k.apply(
            extent: dstRect,
            roiCallback: { _, _ in srcRect },
            arguments: [aligned, row0, row1, row2, dims, light]
        )
    }
}
