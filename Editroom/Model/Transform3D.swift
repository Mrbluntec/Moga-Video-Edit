import CoreGraphics
import Foundation

/// Lo que hace a una capa 3D.
struct Layer3D: Codable, Hashable {
    /// Si la capa vive en el espacio 3D (con la cámara).
    var is3D = false
    /// La profundidad, en píxeles del lienzo (positivo = más lejos).
    var posZ = 0.0
    /// La orientación, en GRADOS (la interfaz).
    var rotX = 0.0, rotY = 0.0, rotZ = 0.0
    /// El ancla 3D: el pivote de la rotación (en píxeles, sobre el centro de la capa).
    var anchorZ = 0.0
    /// MOGA: el clip al que esta capa está emparentada (la columna "Parent" de After Effects).
    /// Hereda su transformación —posición, escala, giro y profundidad— medida en su espacio.
    var parentID: UUID?

    var isNeutral: Bool { self == Layer3D() }
}

/// MOGA: la luz 3D de la composición (de Deathcore, `core/timeline/layer3d.h`): un punto de luz que sombrea
/// las capas 3D con un difuso de Lambert y un brillo especular de Blinn-Phong.
struct Light3DData: Codable, Hashable {
    var enabled = false
    /// La posición de la luz, en píxeles del lienzo (el origen en el centro).
    var posX = 400.0, posY = -400.0, posZ = -800.0
    /// La intensidad de la luz (0...2).
    var intensity = 1.0
    /// La luz ambiente (0...1): el suelo del sombreado, sin el que la cara en sombra es negra.
    var ambient = 0.35
    /// La fuerza del reflejo especular (0...2).
    var specular = 0.25
    /// Lo perfilado del brillo (1...256): a más, más pequeño y brillante.
    var shininess = 32.0

    /// El sombreado de una capa: cuánto le multiplica la luz (difuso) y cuánto de brillo especular le suma.
    ///
    /// La matemática está portada de `layer3DLighting` de Deathcore: la normal del plano de la capa (el producto
    /// vectorial de sus tangentes), la luz difusa de Lambert (el coseno entre la normal y la dirección de la luz)
    /// y el brillo de Blinn-Phong (el coseno entre la normal y el vector medio entre la luz y el observador).
    func shading(model: Transform3D.Mat4, cam: Camera3DData, halfH: Double) -> (shade: Double, spec: Double) {
        guard enabled else { return (1, 0) }
        // Las tangentes del plano en el mundo (las columnas 0 y 1 del modelo) y la normal N = Ty × Tx.
        let tx = (model[0, 0], model[0, 1], model[0, 2])
        let ty = (model[1, 0], model[1, 1], model[1, 2])
        var n = (ty.1 * tx.2 - ty.2 * tx.1, ty.2 * tx.0 - ty.0 * tx.2, ty.0 * tx.1 - ty.1 * tx.0)
        let nLen = (n.0 * n.0 + n.1 * n.1 + n.2 * n.2).squareRoot()
        guard nLen > 1e-6 else { return (1, 0) }
        n = (n.0 / nLen, n.1 / nLen, n.2 / nLen)

        // El centro del plano en el mundo.
        let p = (model[3, 0], model[3, 1], model[3, 2])
        // El observador: la cámara activa, o la de por defecto (a −D).
        let fovY = min(max(cam.fov, 5), 160)
        let d = max(1, halfH) / tan(fovY * 0.5 * Double.pi / 180)
        var eye = (0.0, 0.0, -d)
        if cam.enabled {
            let c = cam.camera()
            eye = (c.x, c.y, c.z)
        }
        var v = (eye.0 - p.0, eye.1 - p.1, eye.2 - p.2)
        let vLen = (v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot()
        v = vLen > 1e-6 ? (v.0 / vLen, v.1 / vLen, v.2 / vLen) : (0, 0, -1)

        // El plano tiene dos caras: la que se ve mira al observador.
        var nn = n
        if nn.0 * v.0 + nn.1 * v.1 + nn.2 * v.2 < 0 { nn = (-nn.0, -nn.1, -nn.2) }

        // La dirección de la luz puntual.
        var l = (posX - p.0, posY - p.1, posZ - p.2)
        let lLen = (l.0 * l.0 + l.1 * l.1 + l.2 * l.2).squareRoot()
        l = lLen > 1e-6 ? (l.0 / lLen, l.1 / lLen, l.2 / lLen) : (0, 0, -1)

        let ndotl = max(0, nn.0 * l.0 + nn.1 * l.1 + nn.2 * l.2)
        let amb = min(max(ambient, 0), 1)
        let inten = max(0, intensity)
        let shade = max(1e-4, amb + (1 - amb) * inten * ndotl)

        // El brillo especular (Blinn-Phong): el vector medio entre la luz y el observador.
        var spec = 0.0
        let specStrength = min(max(specular, 0), 2)
        if ndotl > 0, specStrength > 0, inten > 0 {
            var h = (l.0 + v.0, l.1 + v.1, l.2 + v.2)
            let hLen = (h.0 * h.0 + h.1 * h.1 + h.2 * h.2).squareRoot()
            if hLen > 1e-6 {
                h = (h.0 / hLen, h.1 / hLen, h.2 / hLen)
                let ndoth = max(0, nn.0 * h.0 + nn.1 * h.1 + nn.2 * h.2)
                spec = specStrength * inten * pow(ndoth, min(max(shininess, 1), 256))
            }
        }
        return (shade, spec)
    }
}

/// La cámara de la composición, con sus datos.
struct Camera3DData: Codable, Hashable {
    var enabled = false
    /// La posición, en píxeles del lienzo (el origen en el centro).
    var posX = 0.0, posY = 0.0, posZ = -1000.0
    /// El punto de interés: hacia dónde mira la cámara. Si está en el origen, mira al centro.
    var poiX = 0.0, poiY = 0.0, poiZ = 0.0
    /// La orientación, en GRADOS (sólo se usa si el punto de interés está EN la cámara).
    var rotX = 0.0, rotY = 0.0, rotZ = 0.0
    /// El campo de visión vertical, en grados.
    var fov = 50.0
    /// La PROFUNDIDAD DE CAMPO (Camera Options de After Effects): las capas 3D se desenfocan según su
    /// distancia al plano de foco.
    var dofEnabled = false
    var dofFocus = 1000.0, dofAperture = 25.0, dofBlur = 100.0
    /// El diafragma: 0 = disco, 3...10 = polígono.
    var irisSides = 0
    var irisRotation = 0.0

    /// El diámetro del círculo de confusión (px del mundo) de un punto a la profundidad de cámara `z`.
    func circleOfConfusion(z: Double) -> Double {
        guard dofEnabled, z > 1e-3, dofFocus > 0 else { return 0 }
        return max(0, dofAperture) * abs(z - dofFocus) / z * max(0, dofBlur) / 100
    }

    /// La cámara matemática. La orientación sale de mirar al punto de interés (si no hay punto, mira al eje −Z,
    /// como en After Effects cuando la cámara no está emparentada a nada).
    func camera() -> Transform3D.Camera3D {
        var c = Transform3D.Camera3D()
        c.x = posX; c.y = posY; c.z = posZ
        c.fovY = min(max(fov, 5), 160)
        let dz0 = poiZ - c.z
        if poiX == c.x && poiY == c.y && dz0 == 0 {
            // El punto de interés está EN la cámara: la orientación sale de los ejes.
            c.rot = Transform3D.quatFromEuler(rotX * Double.pi / 180, rotY * Double.pi / 180, rotZ * Double.pi / 180)
            return c
        }
        // Mirar al punto de interés: el giro que lleva el eje −Z de la cámara al vector (poi − posición).
        let dx = poiX - c.x, dy = poiY - c.y, dz = poiZ - c.z
        let len = (dx * dx + dy * dy + dz * dz).squareRoot()
        guard len > 1e-6 else { return c }
        let fx = dx / len, fy = dy / len, fz = dz / len
        // Con la convención de la cámara (el Z hacia el observador), el "adelante" es −Z.
        let yaw = atan2(-fx, -fz)
        let pitch = atan2(fy, (fx * fx + fz * fz).squareRoot())
        c.rot = Transform3D.quatFromEuler(pitch, yaw, rotZ * Double.pi / 180)
        return c
    }
}

/// MOGA: la matemática 3D del compositor, portada de Deathcore Desktop (`core/timeline/transform3d.h` y
/// `layer3d.h`). Matrices 4×4, cuaterniones y la cámara en perspectiva.
///
/// Convención (la de Deathcore, como en GLSL): matrices 4×4 en COLUMNAS, el multiplicador por la izquierda y
/// el punto en el espacio homogéneo (x, y, z, w). La proyección de la cámara usa el eje Z de Vulkan: el Z
/// apunta hacia el observador y el sistema de coordenadas es zurdo.
///
/// El convenio no se dedujo: se copió tal cual y se comprobó con los mismos vectores que los tests de
/// Deathcore (`tests/transform3d_tests.cpp`), que están en el banco de `MOGA-CHANGES.md`.
enum Transform3D {
    /// Una matriz 4×4 en columnas (como en GLSL): `m[columna * 4 + fila]`.
    struct Mat4 {
        var m: [Double]

        init(_ m: [Double]) { self.m = m }

        static func identity() -> Mat4 { Mat4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]) }

        /// El elemento de la columna y la fila (así se indexa en Deathcore: `at(columna, fila)`).
        subscript(column: Int, row: Int) -> Double {
            get { m[column * 4 + row] }
            set { m[column * 4 + row] = newValue }
        }
    }

    /// M · v: el punto se transforma con la matriz a la IZQUIERDA.
    static func multiplyPoint(_ a: Mat4, _ x: Double, _ y: Double, _ z: Double) -> (x: Double, y: Double, z: Double) {
        (a[0, 0] * x + a[1, 0] * y + a[2, 0] * z + a[3, 0],
         a[0, 1] * x + a[1, 1] * y + a[2, 1] * z + a[3, 1],
         a[0, 2] * x + a[1, 2] * y + a[2, 2] * z + a[3, 2])
    }

    /// A · B: el resultado aplica primero B y luego A (el orden importa).
    static func multiply(_ a: Mat4, _ b: Mat4) -> Mat4 {
        var r = Mat4([Double](repeating: 0, count: 16))
        for c in 0..<4 {
            for row in 0..<4 {
                var s = 0.0
                for k in 0..<4 { s += a[k, row] * b[c, k] }
                r[c, row] = s
            }
        }
        return r
    }

    static func translation(_ x: Double, _ y: Double, _ z: Double) -> Mat4 {
        var r = Mat4.identity()
        r[3, 0] = x; r[3, 1] = y; r[3, 2] = z
        return r
    }

    static func scale(_ x: Double, _ y: Double, _ z: Double) -> Mat4 {
        var r = Mat4.identity()
        r[0, 0] = x; r[1, 1] = y; r[2, 2] = z
        return r
    }

    /// Giro alrededor de X (radianes), con la convención de la mano derecha.
    static func rotX(_ rad: Double) -> Mat4 {
        let c = cos(rad), s = sin(rad)
        var r = Mat4.identity()
        r[1, 1] = c;  r[2, 1] = -s
        r[1, 2] = s;  r[2, 2] = c
        return r
    }

    /// Giro alrededor de Y.
    static func rotY(_ rad: Double) -> Mat4 {
        let c = cos(rad), s = sin(rad)
        var r = Mat4.identity()
        r[0, 0] = c;  r[2, 0] = s
        r[0, 2] = -s; r[2, 2] = c
        return r
    }

    /// Giro alrededor de Z (el giro plano que ya usan los clips).
    static func rotZ(_ rad: Double) -> Mat4 {
        let c = cos(rad), s = sin(rad)
        var r = Mat4.identity()
        r[0, 0] = c;  r[1, 0] = -s
        r[0, 1] = s;  r[1, 1] = c
        return r
    }

    /// Un cuaternión: w + x·i + y·j + z·k.
    struct Quat {
        var w = 1.0, x = 0.0, y = 0.0, z = 0.0

        static func identity() -> Quat { Quat() }

        static func fromAxisAngle(_ ax: Double, _ ay: Double, _ az: Double, _ rad: Double) -> Quat {
            let len = (ax * ax + ay * ay + az * az).squareRoot()
            guard len > 1e-8 else { return Quat() }
            let s = sin(rad * 0.5) / len
            return Quat(w: cos(rad * 0.5), x: ax * s, y: ay * s, z: az * s)
        }

        var norm: Double { (w * w + x * x + y * y + z * z).squareRoot() }

        func normalized() -> Quat {
            let n = norm
            guard n > 1e-8 else { return Quat() }
            return Quat(w: w / n, x: x / n, y: y / n, z: z / n)
        }

        /// Hamilton: el producto a·b (primero b, luego a).
        static func * (lhs: Quat, rhs: Quat) -> Quat {
            Quat(w: lhs.w * rhs.w - lhs.x * rhs.x - lhs.y * rhs.y - lhs.z * rhs.z,
                 x: lhs.w * rhs.x + lhs.x * rhs.w + lhs.y * rhs.z - lhs.z * rhs.y,
                 y: lhs.w * rhs.y - lhs.x * rhs.z + lhs.y * rhs.w + lhs.z * rhs.x,
                 z: lhs.w * rhs.z + lhs.x * rhs.y - lhs.y * rhs.x + lhs.z * rhs.w)
        }

        /// La interpolación lineal normalizada: barata y sin el caso singular del slerp.
        static func nlerp(_ a: Quat, _ b: Quat, _ t: Double) -> Quat {
            var r = Quat(w: b.w * (1 - t) + a.w * t, x: b.x * (1 - t) + a.x * t,
                          y: b.y * (1 - t) + a.y * t, z: b.z * (1 - t) + a.z * t)
            // Si el camino pasa por el lado opuesto, se invierte para no dar la vuelta larga.
            if a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z < 0 {
                r = Quat(w: -r.w, x: -r.x, y: -r.y, z: -r.z)
            }
            return r.normalized()
        }

        /// El ángulo del giro, en grados (para leerlo).
        var degrees: Double {
            2 * atan2((x * x + y * y + z * z).squareRoot(), w) * 180 / Double.pi
        }
    }

    /// El cuaternión de un giro por ejes. El ORDEN es el de After Effects (y el de EffectCraft): se aplica primero
    /// X, luego Y, luego Z. Con el producto de Hamilton a·b (que aplica b primero), eso es qz · qy · qx.
    static func quatFromEuler(_ rx: Double, _ ry: Double, _ rz: Double) -> Quat {
        let qx = Quat.fromAxisAngle(1, 0, 0, rx)
        let qy = Quat.fromAxisAngle(0, 1, 0, ry)
        let qz = Quat.fromAxisAngle(0, 0, 1, rz)
        return (qz * qy * qx).normalized()
    }

    /// La matriz de rotación de un cuaternión.
    static func mat4FromQuat(_ q: Quat) -> Mat4 {
        let n = q.normalized()
        let xx = n.x * n.x, yy = n.y * n.y, zz = n.z * n.z
        let xy = n.x * n.y, xz = n.x * n.z, yz = n.y * n.z
        let wx = n.w * n.x, wy = n.w * n.y, wz = n.w * n.z
        var r = Mat4.identity()
        r[0, 0] = 1 - 2 * (yy + zz); r[1, 0] = 2 * (xy - wz);     r[2, 0] = 2 * (xz + wy)
        r[0, 1] = 2 * (xy + wz);     r[1, 1] = 1 - 2 * (xx + zz); r[2, 1] = 2 * (yz - wx)
        r[0, 2] = 2 * (xz - wy);     r[1, 2] = 2 * (yz + wx);     r[2, 2] = 1 - 2 * (xx + yy)
        return r
    }

    /// Una cámara en perspectiva, con la convención de Vulkan (el eje Z apunta HACIA el observador).
    struct Camera3D {
        /// La posición de la cámara, en el espacio de la composición (píxeles del lienzo, el origen en el centro).
        var x = 0.0, y = 0.0, z = -10.0
        /// La orientación.
        var rot = Quat.identity()
        /// El campo de visión vertical, en grados.
        var fovY = 50.0
        var zNear = 0.1, zFar = 1000.0

        /// La matriz de vista (mundo → cámara): primero se deshace la rotación y luego se traslada.
        func view() -> Mat4 {
            let r = Transform3D.mat4FromQuat(rot)
            let t = Transform3D.translation(-x, -y, -z)
            return Transform3D.multiply(t, r)
        }

        /// La matriz de proyección (cámara → clip), con el rango de profundidad de Vulkan (0...1).
        func projection(aspect: Double) -> Mat4 {
            let f = 1 / tan(fovY * 0.5 * Double.pi / 180)
            var p = Mat4([Double](repeating: 0, count: 16))
            p[0, 0] = f / (aspect > 0 ? aspect : 1)
            p[1, 1] = f
            p[2, 2] = zFar / (zFar - zNear)
            p[3, 2] = -(zNear * zFar) / (zFar - zNear)
            p[2, 3] = 1
            return p
        }
    }

    /// La matriz 4×4 del modelo de una capa 3D: su posición (2D y 3D), su escala y su orientación.
    ///
    /// `halfW`/`halfH`: la mitad del lienzo en píxeles (para pasar la posición 2D de NDC a píxeles). La rotación 2D
    /// (alrededor de Z) y la 3D se componen: primero X, luego Y, luego Z (el orden de After Effects).
    static func layerModelMatrix(_ l: Layer3D, px: Double, py: Double, sx: Double, sy: Double, rot2d: Double,
                                 ax: Double, ay: Double, halfW: Double, halfH: Double) -> Mat4 {
        let deg2rad = Double.pi / 180
        let q = quatFromEuler(l.rotX * deg2rad, l.rotY * deg2rad, (l.rotZ + rot2d / deg2rad) * deg2rad)
        let rs = multiply(mat4FromQuat(q), scale(sx, sy, 1))
        // La posición: la 2D (NDC → píxeles) más la profundidad.
        let x = px * halfW
        let y = -py * halfH
        let z = l.posZ
        // El pivote 3D: se traslada al pivote, se escala/gira y se vuelve del pivote.
        let ancX = ax * halfW
        let ancY = -ay * halfH
        let ancZ = l.anchorZ
        if ancX != 0 || ancY != 0 || ancZ != 0 {
            let pre = translation(-ancX, -ancY, -ancZ)
            let post = translation(x + ancX, y + ancY, z + ancZ)
            return multiply(post, multiply(rs, pre))
        }
        return multiply(translation(x, y, z), rs)
    }

    /// MOGA: la matriz local de una capa: su posición, su escala y su giro, en el espacio de su
    /// padre (o del mundo, si no tiene padre).
    ///
    /// El giro 2D entra en RADIANES y con el signo del reloj, como en el camino 2D del compositor
    /// (que lo aplica con `rotationAngle: -turn`, es decir, a la derecha). `flat` es para cuando
    /// no hay cámara: los giros en 3D y la profundidad se dejan a un lado, igual que la capa misma.
    static func localMatrix(layer3D: Layer3D?, tf: ClipTransform, turn: Double,
                             halfW: Double, halfH: Double, flat: Bool) -> Mat4 {
        var l3d = layer3D ?? Layer3D()
        if flat {
            l3d.rotX = 0
            l3d.rotY = 0
            l3d.posZ = 0
            l3d.anchorZ = 0
        }
        return layerModelMatrix(l3d, px: tf.x * 2, py: -tf.y * 2, sx: tf.scale, sy: tf.scale,
                                rot2d: turn * .pi / 180, ax: 0, ay: 0, halfW: halfW, halfH: halfH)
    }

    /// MOGA: la matriz del mundo de una capa: la de su padre (si lo tiene) por la suya.
    ///
    /// `ancestors` van del padre hacia arriba: se componen del más lejano al más cercano y la capa
    /// se multiplica al final, así que un nieto hereda de su padre, que hereda de su abuelo. Lo que
    /// hereda una capa es la transformación de su padre —dónde está, cómo se escala, cómo gira y
    /// a qué profundidad está—, no su dibujo: que el padre esté oculto no cambia nada.
    static func worldMatrix(ancestors: [ParentChain.Node], layer3D: Layer3D?, tf: ClipTransform,
                             turn: Double, at t: Double, halfW: Double, halfH: Double, flat: Bool) -> Mat4 {
        var world = Mat4.identity()
        for node in ancestors.reversed() {
            let ntf = node.framing(at: t) ?? ClipTransform()
            world = multiply(world, localMatrix(layer3D: node.layer3D, tf: ntf, turn: node.rotation(at: t),
                                                halfW: halfW, halfH: halfH, flat: flat))
        }
        return multiply(world, localMatrix(layer3D: layer3D, tf: tf, turn: turn,
                                           halfW: halfW, halfH: halfH, flat: flat))
    }

    /// MOGA: la transformación de un lienzo plano (el de Core Image, con la Y hacia arriba) a partir
    /// de la matriz del mundo: el dibujo se coloca, se escala y se gira como en el camino 2D.
    ///
    /// El mundo crece hacia abajo (como el `y` del encuadre, que es hacia abajo) y el lienzo de Core
    /// Image hacia arriba, así que la Y se da la vuelta al traducir.
    static func flatAffine(_ w: Mat4, canvas: CGSize) -> CGAffineTransform {
        let cx = canvas.width / 2, cy = canvas.height / 2
        let a = w[0, 0], b = w[1, 0], c = w[0, 1], d = w[1, 1]
        let tx = w[3, 0], ty = w[3, 1]
        return CGAffineTransform(a: a, b: -c, c: -b, d: d,
                                  tx: cx - a * cx + b * cy + tx,
                                  ty: cy + c * cx - d * cy - ty)
    }

    /// Proyecta un plano 3D (con su matriz de modelo 4×4 en píxeles del mundo) a la homografía 3×3 en columnas que
    /// consume el compositor:
    ///     [x_clip, y_clip, w_clip]ᵀ = H · [fit_x, fit_y, 1]ᵀ
    /// Con una capa en Z = 0 sin giro 3D y la cámara por defecto, `w_clip = 1` y la matriz coincide con el
    /// transform 2D de siempre (la capa no salta al activar el interruptor 3D).
    static func projectModelMatrix3D(_ model: Mat4, halfW: Double, halfH: Double, cam: Camera3DData) -> [Double] {
        let deg2rad = Double.pi / 180
        let hw = max(1, halfW)
        let hh = max(1, halfH)
        let fovY = min(max(cam.fov, 5), 160)
        // Distancia focal en píxeles: a Z_c = D, un píxel del mundo ocupa un píxel del lienzo.
        let d = hh / tan(fovY * 0.5 * deg2rad)

        // Base ortonormal de la cámara en el mundo: Right (+X pantalla), Up (+Y arriba) y Forward (+Z al fondo).
        var cx = 0.0, cy = 0.0, cz = -d
        var rRight = [1.0, 0.0, 0.0]
        var rUp = [0.0, 1.0, 0.0]
        var rFwd = [0.0, 0.0, 1.0]
        if cam.enabled {
            let c = cam.camera()
            cx = c.x; cy = c.y; cz = c.z
            let r = mat4FromQuat(c.rot)
            // El frente de la cámara es su eje −Z llevado al mundo, el arriba es +Y y la derecha vista desde la
            // cámara es −X.
            rRight = [-r[0, 0], -r[0, 1], -r[0, 2]]
            rUp = [r[1, 0], r[1, 1], r[1, 2]]
            rFwd = [-r[2, 0], -r[2, 1], -r[2, 2]]
        }

        // En el compositor, `fit` va en [-1, 1] con +X a la derecha y +Y hacia abajo.
        let u = [model[0, 0] * hw, model[0, 1] * hw, model[0, 2] * hw]
        let v = [-model[1, 0] * hh, -model[1, 1] * hh, -model[1, 2] * hh]
        let p = [model[3, 0] - cx, model[3, 1] - cy, model[3, 2] - cz]

        func dot(_ a: [Double], _ b: [Double]) -> Double { a[0] * b[0] + a[1] * b[1] + a[2] * b[2] }

        var out = [Double](repeating: 0, count: 9)
        // Columna 0 (multiplica fit_x)
        out[0] = dot(u, rRight) / hw
        out[1] = -dot(u, rUp) / hh
        out[2] = dot(u, rFwd) / d
        // Columna 1 (multiplica fit_y)
        out[3] = dot(v, rRight) / hw
        out[4] = -dot(v, rUp) / hh
        out[5] = dot(v, rFwd) / d
        // Columna 2 (término independiente)
        out[6] = dot(p, rRight) / hw
        out[7] = -dot(p, rUp) / hh
        out[8] = dot(p, rFwd) / d
        return out
    }

    /// MOGA: la profundidad de una capa ya compuesta en el mundo: la distancia de su centro a la
    /// cámara. Con padre, la profundidad se hereda: el hijo está a la profundidad de su padre más la suya.
    static func depth(_ model: Mat4, cam: Camera3DData) -> Double {
        let c = cam.camera()
        let x = model[3, 0] - c.x
        let y = model[3, 1] - c.y
        let z = model[3, 2] - c.z
        return (x * x + y * y + z * z).squareRoot()
    }

    /// La inversa de una homografía 3×3 en COLUMNAS (`h[j * 3 + i]` es el elemento de la fila `i`, columna `j`).
    /// Nil si la matriz es singular.
    static func invert3x3(_ h: [Double]) -> [Double]? {
        func m(_ i: Int, _ j: Int) -> Double { h[j * 3 + i] }
        let det = m(0, 0) * (m(1, 1) * m(2, 2) - m(1, 2) * m(2, 1))
                 - m(0, 1) * (m(1, 0) * m(2, 2) - m(1, 2) * m(2, 0))
                 + m(0, 2) * (m(1, 0) * m(2, 1) - m(1, 1) * m(2, 0))
        guard abs(det) > 1e-12 else { return nil }
        var inv = [Double](repeating: 0, count: 9)
        inv[0] = (m(1, 1) * m(2, 2) - m(1, 2) * m(2, 1)) / det
        inv[3] = (m(0, 2) * m(2, 1) - m(0, 1) * m(2, 2)) / det
        inv[6] = (m(0, 1) * m(1, 2) - m(0, 2) * m(1, 1)) / det
        inv[1] = (m(1, 2) * m(2, 0) - m(1, 0) * m(2, 2)) / det
        inv[4] = (m(0, 0) * m(2, 2) - m(0, 2) * m(2, 0)) / det
        inv[7] = (m(0, 2) * m(1, 0) - m(0, 0) * m(1, 2)) / det
        inv[2] = (m(1, 0) * m(2, 1) - m(1, 1) * m(2, 0)) / det
        inv[5] = (m(0, 1) * m(2, 0) - m(0, 0) * m(2, 1)) / det
        inv[8] = (m(0, 0) * m(1, 1) - m(0, 1) * m(1, 0)) / det
        return inv
    }
}

// El decodificador va en una extensión a propósito: si estuviera en el cuerpo del tipo, Swift dejaría de fabricar
// el inicializador de miembro. Y con `decodeIfPresent`, un proyecto guardado antes de que existiera un campo
// sigue abriendo.
extension Light3DData {
    enum CodingKeys: String, CodingKey {
        case enabled, posX, posY, posZ, intensity, ambient, specular, shininess
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        posX = try c.decodeIfPresent(Double.self, forKey: .posX) ?? 400
        posY = try c.decodeIfPresent(Double.self, forKey: .posY) ?? -400
        posZ = try c.decodeIfPresent(Double.self, forKey: .posZ) ?? -800
        intensity = try c.decodeIfPresent(Double.self, forKey: .intensity) ?? 1
        ambient = try c.decodeIfPresent(Double.self, forKey: .ambient) ?? 0.35
        specular = try c.decodeIfPresent(Double.self, forKey: .specular) ?? 0.25
        shininess = try c.decodeIfPresent(Double.self, forKey: .shininess) ?? 32
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(posX, forKey: .posX)
        try c.encode(posY, forKey: .posY)
        try c.encode(posZ, forKey: .posZ)
        try c.encode(intensity, forKey: .intensity)
        try c.encode(ambient, forKey: .ambient)
        try c.encode(specular, forKey: .specular)
        try c.encode(shininess, forKey: .shininess)
    }
}

extension Layer3D {
    enum CodingKeys: String, CodingKey { case is3D, posZ, rotX, rotY, rotZ, anchorZ, parentID }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        is3D = try c.decodeIfPresent(Bool.self, forKey: .is3D) ?? false
        posZ = try c.decodeIfPresent(Double.self, forKey: .posZ) ?? 0
        rotX = try c.decodeIfPresent(Double.self, forKey: .rotX) ?? 0
        rotY = try c.decodeIfPresent(Double.self, forKey: .rotY) ?? 0
        rotZ = try c.decodeIfPresent(Double.self, forKey: .rotZ) ?? 0
        anchorZ = try c.decodeIfPresent(Double.self, forKey: .anchorZ) ?? 0
        parentID = try c.decodeIfPresent(UUID.self, forKey: .parentID)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(is3D, forKey: .is3D)
        try c.encode(posZ, forKey: .posZ)
        try c.encode(rotX, forKey: .rotX)
        try c.encode(rotY, forKey: .rotY)
        try c.encode(rotZ, forKey: .rotZ)
        try c.encode(anchorZ, forKey: .anchorZ)
        try c.encodeIfPresent(parentID, forKey: .parentID)
    }
}

extension Camera3DData {
    enum CodingKeys: String, CodingKey {
        case enabled, posX, posY, posZ, poiX, poiY, poiZ, rotX, rotY, rotZ, fov
        case dofEnabled, dofFocus, dofAperture, dofBlur, irisSides, irisRotation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        posX = try c.decodeIfPresent(Double.self, forKey: .posX) ?? 0
        posY = try c.decodeIfPresent(Double.self, forKey: .posY) ?? 0
        posZ = try c.decodeIfPresent(Double.self, forKey: .posZ) ?? -1000
        poiX = try c.decodeIfPresent(Double.self, forKey: .poiX) ?? 0
        poiY = try c.decodeIfPresent(Double.self, forKey: .poiY) ?? 0
        poiZ = try c.decodeIfPresent(Double.self, forKey: .poiZ) ?? 0
        rotX = try c.decodeIfPresent(Double.self, forKey: .rotX) ?? 0
        rotY = try c.decodeIfPresent(Double.self, forKey: .rotY) ?? 0
        rotZ = try c.decodeIfPresent(Double.self, forKey: .rotZ) ?? 0
        fov = try c.decodeIfPresent(Double.self, forKey: .fov) ?? 50
        dofEnabled = try c.decodeIfPresent(Bool.self, forKey: .dofEnabled) ?? false
        dofFocus = try c.decodeIfPresent(Double.self, forKey: .dofFocus) ?? 1000
        dofAperture = try c.decodeIfPresent(Double.self, forKey: .dofAperture) ?? 25
        dofBlur = try c.decodeIfPresent(Double.self, forKey: .dofBlur) ?? 100
        irisSides = try c.decodeIfPresent(Int.self, forKey: .irisSides) ?? 0
        irisRotation = try c.decodeIfPresent(Double.self, forKey: .irisRotation) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(posX, forKey: .posX)
        try c.encode(posY, forKey: .posY)
        try c.encode(posZ, forKey: .posZ)
        try c.encode(poiX, forKey: .poiX)
        try c.encode(poiY, forKey: .poiY)
        try c.encode(poiZ, forKey: .poiZ)
        try c.encode(rotX, forKey: .rotX)
        try c.encode(rotY, forKey: .rotY)
        try c.encode(rotZ, forKey: .rotZ)
        try c.encode(fov, forKey: .fov)
        try c.encode(dofEnabled, forKey: .dofEnabled)
        try c.encode(dofFocus, forKey: .dofFocus)
        try c.encode(dofAperture, forKey: .dofAperture)
        try c.encode(dofBlur, forKey: .dofBlur)
        try c.encode(irisSides, forKey: .irisSides)
        try c.encode(irisRotation, forKey: .irisRotation)
    }
}
