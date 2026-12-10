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
    /// MOGA: Material Options de After Effects para capas 3D.
    var acceptsLights: Bool?
    var castsShadows: Bool?
    var extrusionDepth: Double?
    var matAmbient: Double?
    var matDiffuse: Double?
    var matSpecular: Double?
    var matShininess: Double?
    /// MOGA PBR: metalness and roughness (0...1). nil on both = the After Effects (Blinn) material. Either one set turns
    /// extruded titles, shapes, logos and primitives into physically based surfaces that reflect the studio environment.
    var matMetal: Double?
    var matRough: Double?

    var effectiveAcceptsLights: Bool { acceptsLights ?? true }
    var effectiveCastsShadows: Bool { castsShadows ?? true }
    var effectiveExtrusionDepth: Double { max(0, extrusionDepth ?? 0) }
    var effectiveMatAmbient: Double { matAmbient ?? 1.0 }
    var effectiveMatDiffuse: Double { matDiffuse ?? 1.0 }
    var effectiveMatSpecular: Double { matSpecular ?? 1.0 }
    var effectiveMatShininess: Double { matShininess ?? 1.0 }
    var isPBR: Bool { matMetal != nil || matRough != nil }
    var effectiveMetal: Double { min(max(matMetal ?? 0, 0), 1) }
    var effectiveRough: Double { min(max(matRough ?? 0.35, 0.02), 1) }

    var isNeutral: Bool { self == Layer3D() }
}

/// MOGA: vistas de cámara del visor 3D (estilo After Effects: Active Camera, Custom Orbit, Front, Top, Left, Right).
enum Viewport3DView: String, CaseIterable, Identifiable {
    case active = "Active Camera"
    case customOrbit = "Custom View (Orbit)"
    case front = "Front"
    case top = "Top"
    case left = "Left"
    case right = "Right"

    var id: String { rawValue }
    var shortLabel: String {
        switch self {
        case .active: "Active Cam"
        case .customOrbit: "3D Orbit"
        case .front: "Front"
        case .top: "Top"
        case .left: "Left"
        case .right: "Right"
        }
    }
}

/// Estado thread-safe de la cámara de inspección del visor 3D (nunca afecta a la exportación final).
final class Viewport3DState {
    static let shared = Viewport3DState()
    private let lock = NSLock()
    private var _view: Viewport3DView = .active
    private var _yaw: Double = -28.0     // grados
    private var _pitch: Double = 18.0    // grados
    private var _distance: Double = 1400.0 // px
    private var _panX: Double = 0.0
    private var _panY: Double = 0.0
    private var _showGrid: Bool = true

    struct Snapshot {
        let view: Viewport3DView
        let yaw: Double
        let pitch: Double
        let distance: Double
        let panX: Double
        let panY: Double
        let showGrid: Bool

        /// MOGA: cámara equivalente en píxeles de secuencia para proyectar gizmos/ejes 3D en vistas de inspección.
        func inspectionCamera() -> Camera3DData {
            var cam = Camera3DData(enabled: true)
            cam.twoNode = true
            cam.fov = 45
            let d = max(120, distance)
            switch view {
            case .active:
                return cam
            case .customOrbit:
                let yr = yaw * .pi / 180
                let pr = pitch * .pi / 180
                cam.poiX = panX; cam.poiY = panY; cam.poiZ = 0
                cam.posX = panX + d * cos(pr) * sin(yr)
                cam.posY = panY + d * sin(pr)
                cam.posZ = -d * cos(pr) * cos(yr)
            case .front:
                cam.poiX = panX; cam.poiY = panY; cam.poiZ = 0
                cam.posX = panX; cam.posY = panY; cam.posZ = -d
            case .top:
                cam.poiX = panX; cam.poiY = 0; cam.poiZ = panY
                cam.posX = panX; cam.posY = d; cam.posZ = panY - 1
            case .left:
                cam.poiX = 0; cam.poiY = panY; cam.poiZ = panX
                cam.posX = -d; cam.posY = panY; cam.posZ = panX
            case .right:
                cam.poiX = 0; cam.poiY = panY; cam.poiZ = panX
                cam.posX = d; cam.posY = panY; cam.posZ = panX
            }
            return cam
        }
    }

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(view: _view, yaw: _yaw, pitch: _pitch, distance: _distance, panX: _panX, panY: _panY, showGrid: _showGrid)
    }

    func setView(_ v: Viewport3DView) {
        lock.lock(); _view = v; lock.unlock()
    }

    func orbit(dx: Double, dy: Double) {
        lock.lock()
        _yaw += dx * 0.45
        _pitch = min(85, max(-85, _pitch + dy * 0.45))
        lock.unlock()
    }

    func pan(dx: Double, dy: Double) {
        lock.lock()
        _panX -= dx * (_distance / 900.0)
        _panY -= dy * (_distance / 900.0)
        lock.unlock()
    }

    func dolly(delta: Double) {
        lock.lock()
        _distance = min(8000, max(120, _distance * (1.0 - delta * 0.008)))
        lock.unlock()
    }

    func resetOrbit() {
        lock.lock()
        _yaw = -28.0; _pitch = 18.0; _distance = 1400.0; _panX = 0; _panY = 0
        lock.unlock()
    }
}

/// MOGA: la luz 3D de la composición (de Deathcore, `core/timeline/layer3d.h`): soporta Point, Spot, Parallel y Ambient
/// con sombreado difuso de Lambert, brillo especular de Blinn-Phong y color configurable.
struct Light3DData: Codable, Hashable {
    enum LightKind: String, Codable, CaseIterable, Identifiable {
        case point, spot, directional, ambient
        var id: String { rawValue }
        var label: String {
            switch self {
            case .point: "Point"
            case .spot: "Spot"
            case .directional: "Parallel"
            case .ambient: "Ambient"
            }
        }
        var symbol: String {
            switch self {
            case .point: "lightbulb.fill"
            case .spot: "flashlight.on.fill"
            case .directional: "sun.max.fill"
            case .ambient: "circle.lefthalf.filled"
            }
        }
    }

    enum Falloff: String, Codable, CaseIterable, Identifiable {
        case none, smooth, inverseSquareClamped
        var id: String { rawValue }
        var label: String {
            switch self {
            case .none: "None"
            case .smooth: "Smooth"
            case .inverseSquareClamped: "Inverse Square"
            }
        }
    }

    var enabled = false
    /// Tipo de luz (nil equivale a `.point` para proyectos anteriores).
    var kind: LightKind?
    /// Color de la luz (nil equivale a blanco puro).
    var color: RGBA?
    /// La posición de la luz, en píxeles del lienzo (el origen en el centro).
    var posX = 400.0, posY = -400.0, posZ = -800.0
    /// Punto de interés (objetivo) para luces Spot y Parallel (nil = origen 0,0,0).
    var targetX: Double?
    var targetY: Double?
    var targetZ: Double?
    /// Ángulo del cono en grados para Spot (por defecto 60°).
    var coneAngle: Double?
    /// Suavidad del borde del cono Spot (0...100%, estilo After Effects Cone Feather).
    var coneFeather: Double?
    /// Atenuación por distancia (estilo After Effects: None, Smooth, Inverse Square Clamped).
    var falloff: Falloff?
    /// Radio a partir del cual empieza a atenuar (px).
    var falloffRadius: Double?
    /// Distancia de caída (px).
    var falloffDistance: Double?
    /// Si proyecta sombras (en modelos 3D SceneKit).
    var castsShadows: Bool?
    /// Oscuridad de la sombra (0...100%).
    var shadowDarkness: Double?
    /// La intensidad de la luz (0...4).
    var intensity = 1.0
    /// La luz ambiente (0...1): el suelo del sombreado, sin el que la cara en sombra es negra.
    var ambient = 0.35
    /// La fuerza del reflejo especular (0...2).
    var specular = 0.25
    /// Lo perfilado del brillo (1...256): a más, más pequeño y brillante.
    var shininess = 32.0
    /// MOGA: clip/Null 3D padre (estilo After Effects: mover/rotar el Null arrastra la luz).
    var parentID: UUID?

    var effectiveKind: LightKind { kind ?? .point }
    var effectiveColor: RGBA { color ?? .white }
    var effectiveTarget: (x: Double, y: Double, z: Double) { (targetX ?? 0, targetY ?? 0, targetZ ?? 0) }
    var effectiveCone: Double { coneAngle ?? 60.0 }
    var effectiveConeFeather: Double { coneFeather ?? 50.0 }
    var effectiveFalloff: Falloff { falloff ?? .none }
    var effectiveFalloffRadius: Double { max(1, falloffRadius ?? 500.0) }
    var effectiveFalloffDistance: Double { max(1, falloffDistance ?? 1000.0) }
    var effectiveCastsShadows: Bool { castsShadows ?? false }
    var effectiveShadowDarkness: Double { shadowDarkness ?? 85.0 }

    /// Factor de atenuación de After Effects según distancia `dist` (en px del espacio de composición).
    func distanceAttenuation(_ dist: Double) -> Double {
        switch effectiveFalloff {
        case .none:
            return 1.0
        case .smooth:
            let r = effectiveFalloffRadius
            let d = effectiveFalloffDistance
            if dist <= r { return 1.0 }
            let t = min(1.0, (dist - r) / d)
            // Smoothstep invertido (AE Smooth Falloff)
            return 1.0 - (t * t * (3.0 - 2.0 * t))
        case .inverseSquareClamped:
            let r = effectiveFalloffRadius
            let d = effectiveFalloffDistance
            if dist <= r { return 1.0 }
            let x = (dist - r) / d
            return 1.0 / (1.0 + x * x)
        }
    }

    /// Combina múltiples luces 3D activas simultáneamente con su color RGB real, cono Spot (Cone Angle + Feather),
    /// Falloff y Material Options de la capa receptora (lógica completa de After Effects).
    static func compositeShading(lights: [Light3DData], model: Transform3D.Mat4, cam: Camera3DData,
                                 halfH: Double, material: Layer3D? = nil)
        -> (diff: (r: Double, g: Double, b: Double), spec: (r: Double, g: Double, b: Double)) {
        if let mat = material, !mat.effectiveAcceptsLights { return ((1, 1, 1), (0, 0, 0)) }
        let active = lights.filter(\.enabled)
        guard !active.isEmpty else { return ((1, 1, 1), (0, 0, 0)) }
        let mAmb = material?.effectiveMatAmbient ?? 1.0
        let mDiff = material?.effectiveMatDiffuse ?? 1.0
        let mSpec = material?.effectiveMatSpecular ?? 1.0
        let mShin = max(0.1, material?.effectiveMatShininess ?? 1.0)

        // Tangentes y normal de la capa en el mundo
        let tx = (model[0, 0], model[0, 1], model[0, 2])
        let ty = (model[1, 0], model[1, 1], model[1, 2])
        var n = (ty.1 * tx.2 - ty.2 * tx.1, ty.2 * tx.0 - ty.0 * tx.2, ty.0 * tx.1 - ty.1 * tx.0)
        let nLen = (n.0 * n.0 + n.1 * n.1 + n.2 * n.2).squareRoot()
        guard nLen > 1e-6 else { return ((1, 1, 1), (0, 0, 0)) }
        n = (n.0 / nLen, n.1 / nLen, n.2 / nLen)

        let p = (model[3, 0], model[3, 1], model[3, 2])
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

        var nn = n
        if nn.0 * v.0 + nn.1 * v.1 + nn.2 * v.2 < 0 { nn = (-nn.0, -nn.1, -nn.2) }

        var dr = 0.0, dg = 0.0, db = 0.0
        var sr = 0.0, sg = 0.0, sb = 0.0

        for luz in active {
            let col = luz.effectiveColor
            let inten = max(0, luz.intensity)
            let amb = min(max(luz.ambient, 0), 1)

            if luz.effectiveKind == .ambient {
                let a = inten * mAmb
                dr += col.r * a; dg += col.g * a; db += col.b * a
                continue
            }

            // Base ambiental por luz (suelo de sombreado)
            dr += col.r * amb * 0.5 * mAmb; dg += col.g * amb * 0.5 * mAmb; db += col.b * amb * 0.5 * mAmb

            let tgt = luz.effectiveTarget
            var l: (Double, Double, Double)
            var dist = 0.0
            switch luz.effectiveKind {
            case .directional:
                l = (luz.posX - tgt.x, luz.posY - tgt.y, luz.posZ - tgt.z)
            case .point, .spot, .ambient:
                l = (luz.posX - p.0, luz.posY - p.1, luz.posZ - p.2)
            }
            let lLen = (l.0 * l.0 + l.1 * l.1 + l.2 * l.2).squareRoot()
            dist = lLen
            l = lLen > 1e-6 ? (l.0 / lLen, l.1 / lLen, l.2 / lLen) : (0, 0, -1)

            let atten = luz.effectiveKind == .directional ? 1.0 : luz.distanceAttenuation(dist)
            var spotFactor = 1.0
            if luz.effectiveKind == .spot {
                var dir = (tgt.x - luz.posX, tgt.y - luz.posY, tgt.z - luz.posZ)
                let dLen = (dir.0 * dir.0 + dir.1 * dir.1 + dir.2 * dir.2).squareRoot()
                if dLen > 1e-6 {
                    dir = (dir.0 / dLen, dir.1 / dLen, dir.2 / dLen)
                    let cosA = (-l.0) * dir.0 + (-l.1) * dir.1 + (-l.2) * dir.2
                    let halfCone = min(max(luz.effectiveCone, 2), 175) * 0.5 * Double.pi / 180
                    let featherFrac = min(max(luz.effectiveConeFeather, 0), 100) / 100.0
                    let cosOuter = cos(halfCone)
                    let cosInner = cos(halfCone * max(0.01, 1.0 - featherFrac))
                    if cosA <= cosOuter {
                        spotFactor = 0
                    } else if cosA < cosInner {
                        let t = (cosA - cosOuter) / max(1e-5, cosInner - cosOuter)
                        spotFactor = t * t * (3.0 - 2.0 * t)
                    }
                }
            }

            let ndotl = max(0, nn.0 * l.0 + nn.1 * l.1 + nn.2 * l.2) * spotFactor * atten
            let diffContrib = (1.0 - amb * 0.5) * inten * ndotl * mDiff
            dr += col.r * diffContrib
            dg += col.g * diffContrib
            db += col.b * diffContrib

            let specStrength = min(max(luz.specular, 0), 2) * mSpec
            if ndotl > 0, specStrength > 0, inten > 0 {
                var h = (l.0 + v.0, l.1 + v.1, l.2 + v.2)
                let hLen = (h.0 * h.0 + h.1 * h.1 + h.2 * h.2).squareRoot()
                if hLen > 1e-6 {
                    h = (h.0 / hLen, h.1 / hLen, h.2 / hLen)
                    let ndoth = max(0, nn.0 * h.0 + nn.1 * h.1 + nn.2 * h.2)
                    let expShin = min(max(luz.shininess * mShin, 1), 256)
                    let sp = specStrength * inten * spotFactor * atten * pow(ndoth, expShin)
                    sr += col.r * sp
                    sg += col.g * sp
                    sb += col.b * sp
                }
            }
        }
        return ((max(0.02, dr), max(0.02, dg), max(0.02, db)), (sr, sg, sb))
    }
}

/// La cámara de la composición, con lógica completa de After Effects (One-Node / Two-Node, lentes 36mm, DoF y Auto-Focus al POI).
struct Camera3DData: Codable, Hashable {
    enum LensPreset: String, CaseIterable, Identifiable {
        case mm15, mm24, mm35, mm50, mm80, mm135
        var id: String { rawValue }
        var focalMM: Double {
            switch self {
            case .mm15: 15
            case .mm24: 24
            case .mm35: 35
            case .mm50: 50
            case .mm80: 80
            case .mm135: 135
            }
        }
        var label: String {
            switch self {
            case .mm15: "15mm Ultra Wide"
            case .mm24: "24mm Wide"
            case .mm35: "35mm Film"
            case .mm50: "50mm Standard"
            case .mm80: "80mm Portrait"
            case .mm135: "135mm Telephoto"
            }
        }
        var shortLabel: String { "\(Int(focalMM))mm" }
        /// FOV vertical exacto de After Effects para un sensor de 36mm en composición 16:9 (1920×1080).
        var fov: Double {
            Camera3DData.fovY(forFocalLength: focalMM, compWidth: 1920, compHeight: 1080)
        }
    }

    /// Fórmula óptica de After Effects: `zoom = compWidth * (focalMM / filmSize)` y `fovY = 2 * atan((compHeight/2) / zoom)`.
    static func fovY(forFocalLength mm: Double, compWidth: Double = 1920, compHeight: Double = 1080, filmSize: Double = 36.0) -> Double {
        let zoom = max(1, compWidth * (max(5, mm) / filmSize))
        return 2.0 * atan((compHeight * 0.5) / zoom) * 180.0 / Double.pi
    }

    func zoomPixels(compHeight: Double = 1080) -> Double {
        let rad = min(max(fov, 5), 160) * 0.5 * Double.pi / 180.0
        return (compHeight * 0.5) / max(1e-4, tan(rad))
    }

    func focalLengthMM(compWidth: Double = 1920, compHeight: Double = 1080, filmSize: Double = 36.0) -> Double {
        zoomPixels(compHeight: compHeight) * filmSize / max(1, compWidth)
    }

    var enabled = false
    /// Tipo de cámara de After Effects: `true` (por defecto) = Two-Node Camera (mira al Point of Interest + orientación), `false` = One-Node Camera (rotación libre X/Y/Z).
    var twoNode: Bool?
    /// Bloquea la distancia de enfoque (DoF) a la distancia real entre Position y Point of Interest (`length(position, pointOfInterest)` en AE).
    var autoFocusPOI: Bool?
    /// La posición, en píxeles del lienzo (el origen en el centro).
    var posX = 0.0, posY = 0.0, posZ = -1000.0
    /// El punto de interés: hacia dónde mira la cámara en modo Two-Node.
    var poiX = 0.0, poiY = 0.0, poiZ = 0.0
    /// La orientación / rotación adicional, en GRADOS (en One-Node controla toda la vista; en Two-Node suma sobre el Point of Interest).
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
    /// MOGA scene effects done by the 3D engine itself: bloom (0...100, 0 = off), the brightness it starts at (0...100)
    /// and ambient occlusion (0...100, 0 = off).
    var bloom = 0.0, bloomThreshold = 70.0, ambientOcclusion = 0.0
    /// MOGA: clip/Null 3D padre (estilo After Effects: emparentar la cámara a un Null para orbitar la escena).
    var parentID: UUID?

    var effectiveTwoNode: Bool { twoNode ?? true }
    var effectiveAutoFocusPOI: Bool { autoFocusPOI ?? false }

    /// Distancia real entre la cámara y el Point of Interest.
    var distanceToPOI: Double {
        let dx = poiX - posX, dy = poiY - posY, dz = poiZ - posZ
        return (dx * dx + dy * dy + dz * dz).squareRoot()
    }

    var effectiveFocusDistance: Double {
        (effectiveTwoNode && effectiveAutoFocusPOI) ? max(1, distanceToPOI) : dofFocus
    }

    /// El diámetro del círculo de confusión (px del mundo) de un punto a la profundidad de cámara `z`.
    func circleOfConfusion(z: Double) -> Double {
        let focus = effectiveFocusDistance
        guard dofEnabled, z > 1e-3, focus > 0 else { return 0 }
        return max(0, dofAperture) * abs(z - focus) / z * max(0, dofBlur) / 100
    }

    /// La cámara matemática con lógica exacta de After Effects:
    /// - One-Node: rotación libre por Euler (rotX, rotY, rotZ) sin Point of Interest.
    /// - Two-Node: orienta hacia el Point of Interest y compone la rotación local (rotX, rotY, rotZ) encima.
    func camera() -> Transform3D.Camera3D {
        var c = Transform3D.Camera3D()
        c.x = posX; c.y = posY; c.z = posZ
        c.fovY = min(max(fov, 5), 160)
        let deg = Double.pi / 180
        let localRot = Transform3D.quatFromEuler(rotX * deg, rotY * deg, rotZ * deg)
        guard effectiveTwoNode else {
            c.rot = localRot
            return c
        }
        let dx = poiX - c.x, dy = poiY - c.y, dz = poiZ - c.z
        let len = (dx * dx + dy * dy + dz * dz).squareRoot()
        guard len > 1e-6 else {
            c.rot = localRot
            return c
        }
        let fx = dx / len, fy = dy / len, fz = dz / len
        // Con la convención de la cámara (el Z hacia el observador), el "adelante" es −Z.
        let yaw = atan2(-fx, -fz)
        let pitch = atan2(fy, (fx * fx + fz * fz).squareRoot())
        let lookQ = Transform3D.quatFromEuler(pitch, yaw, 0)
        c.rot = (lookQ * localRot).normalized()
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
                                rot2d: turn * .pi / 180, ax: tf.pivotX * 2, ay: -tf.pivotY * 2, halfW: halfW, halfH: halfH)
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

    /// MOGA: proyecta un punto 3D del mundo (en píxeles de secuencia) a coordenadas normalizadas [0, 1] del visor
    /// (x=0 izquierda, y=0 arriba). Devuelve nil si queda detrás de la cámara.
    static func projectWorldPoint(_ p: (x: Double, y: Double, z: Double), halfW: Double, halfH: Double, cam: Camera3DData) -> CGPoint? {
        let deg2rad = Double.pi / 180
        let hw = max(1, halfW)
        let hh = max(1, halfH)
        let fovY = min(max(cam.fov, 5), 160)
        let d = hh / tan(fovY * 0.5 * deg2rad)

        var cx = 0.0, cy = 0.0, cz = -d
        var rRight = (1.0, 0.0, 0.0)
        var rUp = (0.0, 1.0, 0.0)
        var rFwd = (0.0, 0.0, 1.0)
        if cam.enabled {
            let c = cam.camera()
            cx = c.x; cy = c.y; cz = c.z
            let r = mat4FromQuat(c.rot)
            rRight = (-r[0, 0], -r[0, 1], -r[0, 2])
            rUp    = ( r[1, 0],  r[1, 1],  r[1, 2])
            rFwd   = (-r[2, 0], -r[2, 1], -r[2, 2])
        }

        let vx = p.x - cx, vy = p.y - cy, vz = p.z - cz
        let zCam = vx * rFwd.0 + vy * rFwd.1 + vz * rFwd.2
        guard zCam > 1 else { return nil }
        let xCam = vx * rRight.0 + vy * rRight.1 + vz * rRight.2
        let yCam = vx * rUp.0 + vy * rUp.1 + vz * rUp.2
        let nx = 0.5 + (xCam * d / zCam) / (2 * hw)
        let ny = 0.5 + (yCam * d / zCam) / (2 * hh)
        return CGPoint(x: nx, y: ny)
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
    enum CodingKeys: String, CodingKey {
        case is3D, posZ, rotX, rotY, rotZ, anchorZ, parentID
        case acceptsLights, castsShadows, extrusionDepth, matAmbient, matDiffuse, matSpecular, matShininess, matMetal, matRough
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        is3D = try c.decodeIfPresent(Bool.self, forKey: .is3D) ?? false
        posZ = try c.decodeIfPresent(Double.self, forKey: .posZ) ?? 0
        rotX = try c.decodeIfPresent(Double.self, forKey: .rotX) ?? 0
        rotY = try c.decodeIfPresent(Double.self, forKey: .rotY) ?? 0
        rotZ = try c.decodeIfPresent(Double.self, forKey: .rotZ) ?? 0
        anchorZ = try c.decodeIfPresent(Double.self, forKey: .anchorZ) ?? 0
        parentID = try c.decodeIfPresent(UUID.self, forKey: .parentID)
        acceptsLights = try c.decodeIfPresent(Bool.self, forKey: .acceptsLights)
        castsShadows = try c.decodeIfPresent(Bool.self, forKey: .castsShadows)
        extrusionDepth = try c.decodeIfPresent(Double.self, forKey: .extrusionDepth)
        matAmbient = try c.decodeIfPresent(Double.self, forKey: .matAmbient)
        matDiffuse = try c.decodeIfPresent(Double.self, forKey: .matDiffuse)
        matSpecular = try c.decodeIfPresent(Double.self, forKey: .matSpecular)
        matShininess = try c.decodeIfPresent(Double.self, forKey: .matShininess)
        matMetal = try c.decodeIfPresent(Double.self, forKey: .matMetal)
        matRough = try c.decodeIfPresent(Double.self, forKey: .matRough)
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
        try c.encodeIfPresent(acceptsLights, forKey: .acceptsLights)
        try c.encodeIfPresent(castsShadows, forKey: .castsShadows)
        try c.encodeIfPresent(extrusionDepth, forKey: .extrusionDepth)
        try c.encodeIfPresent(matAmbient, forKey: .matAmbient)
        try c.encodeIfPresent(matDiffuse, forKey: .matDiffuse)
        try c.encodeIfPresent(matSpecular, forKey: .matSpecular)
        try c.encodeIfPresent(matShininess, forKey: .matShininess)
        try c.encodeIfPresent(matMetal, forKey: .matMetal)
        try c.encodeIfPresent(matRough, forKey: .matRough)
    }
}

extension Camera3DData {
    enum CodingKeys: String, CodingKey {
        case enabled, posX, posY, posZ, poiX, poiY, poiZ, rotX, rotY, rotZ, fov
        case dofEnabled, dofFocus, dofAperture, dofBlur, irisSides, irisRotation, bloom, bloomThreshold, ambientOcclusion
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
        bloom = try c.decodeIfPresent(Double.self, forKey: .bloom) ?? 0
        bloomThreshold = try c.decodeIfPresent(Double.self, forKey: .bloomThreshold) ?? 70
        ambientOcclusion = try c.decodeIfPresent(Double.self, forKey: .ambientOcclusion) ?? 0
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
        try c.encode(bloom, forKey: .bloom)
        try c.encode(bloomThreshold, forKey: .bloomThreshold)
        try c.encode(ambientOcclusion, forKey: .ambientOcclusion)
    }
}
