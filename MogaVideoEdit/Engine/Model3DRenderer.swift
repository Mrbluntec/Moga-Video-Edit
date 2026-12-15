import AppKit
import CoreImage
import Foundation
import Metal
import ModelIO
import SceneKit
import SceneKit.ModelIO

/// MOGA: motor de renderizado 3D real en GPU (Metal + SceneKit + ModelIO) para modelos `.obj`, `.glb`, `.gltf`,
/// `.usdz`, `.dae` y `.stl`.
///
/// Cada modelo se normaliza al centro `(0, 0, 0)` con diámetro 2.0 para que cualquier archivo (en mm, cm o m)
/// aparezca encuadrado y listo para animar en X/Y/Z, RotX/RotY/RotZ y Scale con keyframes, sincronizado con la
/// cámara 3D y la luz 3D de la composición, devolviendo una `CIImage` con canal alfa transparente.
final class Model3DRenderer: @unchecked Sendable {
    static let shared = Model3DRenderer()

    /// Extensiones 3D soportadas de forma nativa.
    static let extensions: Set<String> = ["obj", "glb", "gltf", "usdz", "usda", "usdc", "dae", "stl", "abc", "moga3d"]

    static func isModel3D(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    private let lock = NSLock()
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let renderer: SCNRenderer?
    private var sceneCache: [String: SCNNode] = [:]

    private init() {
        let dev = MTLCreateSystemDefaultDevice()
        device = dev
        commandQueue = dev?.makeCommandQueue()
        if let dev {
            let r = SCNRenderer(device: dev, options: nil)
            r.autoenablesDefaultLighting = false
            renderer = r
        } else {
            renderer = nil
        }
    }

    // MARK: - Carga de modelos (OBJ, USDZ, DAE, STL vía ModelIO/SceneKit + GLB/glTF 2.0 nativo)

    /// Carga y normaliza el nodo raíz del modelo 3D (cacheado por ruta + fecha de modificación).
    /// La huella del archivo, preguntada al disco como mucho cada 2 s: en un disco externo preguntarlo en
    /// cada cuadro (y en cada muestra del desenfoque) cuesta varios milisegundos.
    private func fileStamp(_ url: URL) -> String {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let known = stamps[url.path]
        lock.unlock()
        if let known, now - known.at < 2 { return known.stamp }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\(url.path)|\(attrs?[.size] ?? 0)|\(attrs?[.modificationDate] ?? Date.distantPast)"
        lock.lock()
        stamps[url.path] = (stamp, now)
        lock.unlock()
        return stamp
    }
    private var stamps: [String: (stamp: String, at: Double)] = [:]

    func loadTemplate(url: URL) -> SCNNode? {
        let stamp = fileStamp(url)
        lock.lock()
        if let cached = sceneCache[stamp] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let ext = url.pathExtension.lowercased()
        let rawNode: SCNNode?
        if ext == "moga3d" {
            rawNode = Self.primitiveNode(url: url)
        } else if ext == "glb" || ext == "gltf" {
            rawNode = GLBLoader.load(url: url)
        } else {
            rawNode = Self.loadWithModelIO(url: url)
        }
        guard let node = rawNode else { return nil }
        let normalized = Self.normalize(node)
        // Con la caja ya escrita, SceneKit no la vuelve a medir (vértice a vértice) cada vez que un clon
        // entra en la escena de un cuadro.
        normalized.enumerateHierarchy { child, _ in
            if let g = child.geometry { g.boundingBox = g.boundingBox }
        }

        lock.lock()
        if sceneCache.count > 24 { sceneCache.removeAll() }
        sceneCache[stamp] = normalized
        lock.unlock()
        return normalized
    }

    private static func loadWithModelIO(url: URL) -> SCNNode? {
        let ext = url.pathExtension.lowercased()
        // Para .usdz / .dae SceneKit preserva jerarquía, materiales PBR y animaciones directamente.
        if ext == "usdz" || ext == "usda" || ext == "usdc" || ext == "dae" {
            if let scene = try? SCNScene(url: url, options: [.checkConsistency: false]) {
                let container = SCNNode()
                for child in scene.rootNode.childNodes {
                    container.addChildNode(child.clone())
                }
                if !container.childNodes.isEmpty {
                    Self.ensureMaterials(on: container)
                    return container
                }
            }
        }
        // ModelIO para .obj (con .mtl), .stl, .abc y fallback general.
        let asset = MDLAsset(url: url)
        asset.loadTextures()
        for i in 0..<asset.count {
            if let mesh = asset.object(at: i) as? MDLMesh {
                mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.25)
            }
        }
        let scene = SCNScene(mdlAsset: asset)
        let container = SCNNode()
        for child in scene.rootNode.childNodes {
            container.addChildNode(child.clone())
        }
        guard !container.childNodes.isEmpty else { return nil }
        Self.ensureMaterials(on: container)
        return container
    }

    /// Si alguna geometría no trae material (p. ej. un .obj sin .mtl o un .stl), le asigna un PBR limpio.
    private static func ensureMaterials(on node: SCNNode) {
        if let geom = node.geometry {
            let needsDefault = geom.materials.isEmpty || geom.materials.allSatisfy { m in
                m.diffuse.contents == nil
            }
            if needsDefault {
                let mat = SCNMaterial()
                mat.lightingModel = .physicallyBased
                mat.diffuse.contents = NSColor(srgbRed: 0.78, green: 0.80, blue: 0.84, alpha: 1)
                mat.roughness.contents = NSNumber(value: 0.42)
                mat.metalness.contents = NSNumber(value: 0.12)
                mat.isDoubleSided = true
                geom.materials = [mat]
            } else {
                for m in geom.materials {
                    m.isDoubleSided = true
                    if m.lightingModel == .constant { m.lightingModel = .physicallyBased }
                }
            }
        }
        for c in node.childNodes { ensureMaterials(on: c) }
    }

    /// Centra el modelo en `(0, 0, 0)` y lo escala para que su dimensión máxima mida `2.0` unidades.
    private static func normalize(_ node: SCNNode) -> SCNNode {
        let (minB, maxB) = node.boundingBox
        let cx = (minB.x + maxB.x) * 0.5
        let cy = (minB.y + maxB.y) * 0.5
        let cz = (minB.z + maxB.z) * 0.5
        let dx = maxB.x - minB.x
        let dy = maxB.y - minB.y
        let dz = maxB.z - minB.z
        let extent = max(dx, max(dy, dz))
        let scale: CGFloat = extent > 1e-5 ? (2.0 / extent) : 1.0

        let pivot = SCNNode()
        node.position = SCNVector3(-cx * scale, -cy * scale, -cz * scale)
        node.scale = SCNVector3(scale, scale, scale)
        pivot.addChildNode(node)
        return pivot
    }

    // MARK: - Renderizado a CIImage (GPU Metal con canal Alfa)

    struct RenderParams {
        var posX: Double = 0      // fracción del ancho (-1...1, 0 = centro)
        var posY: Double = 0      // fracción del alto (-1...1, positivo = abajo, como ClipTransform)
        var posZ: Double = 0      // píxeles del lienzo (positivo = más lejos)
        var scale: Double = 1.0
        var rotX: Double = 0      // grados
        var rotY: Double = 0      // grados
        var rotZ: Double = 0      // grados
        var time: Double = 0      // segundos locales del clip (para animaciones embebidas)
        var camera: Camera3DData?
        var lights: [Light3DData] = []
    }

    /// Renderiza el modelo 3D en Metal sobre fondo transparente y devuelve una `CIImage` de tamaño `size`.
    func render(url: URL, size: CGSize, params: RenderParams) -> CIImage? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 1, h > 1, let device, let queue = commandQueue, let renderer else { return nil }
        guard let template = loadTemplate(url: url) else { return nil }

        // Textura color RGBA8 con soporte de alfa + depth buffer 32-bit.
        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        colorDesc.usage = [.renderTarget, .shaderRead]
        colorDesc.storageMode = .private
        guard let colorTex = device.makeTexture(descriptor: colorDesc) else { return nil }

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = .private
        guard let depthTex = device.makeTexture(descriptor: depthDesc) else { return nil }

        let scene = SCNScene()
        scene.background.contents = NSColor.clear

        // Modelo clonado con sus transformaciones 3D.
        let modelNode = template.clone()
        // Convertir unidades de lienzo a unidades de mundo SceneKit (alto del lienzo = 4.0 unidades a z = 0 con FOV 50°).
        let worldScale = 4.0 / max(Double(h), 1.0)
        let tx = params.posX * Double(w) * worldScale
        let ty = -params.posY * Double(h) * worldScale
        let tz = -params.posZ * worldScale
        modelNode.position = SCNVector3(tx, ty, tz)
        let s = max(0.01, params.scale)
        modelNode.scale = SCNVector3(s, s, s)
        let deg = Double.pi / 180.0
        // Convención consistente con Transform3D: rotX pitch, rotY yaw, rotZ roll.
        modelNode.eulerAngles = SCNVector3(params.rotX * deg, params.rotY * deg, -params.rotZ * deg)
        scene.rootNode.addChildNode(modelNode)

        // Cámara sincronizada con Camera3DData (o cámara por defecto mirando al origen).
        let camNode = SCNNode()
        let scnCam = SCNCamera()
        let fov = min(max(params.camera?.fov ?? 50.0, 5.0), 160.0)
        scnCam.fieldOfView = fov
        scnCam.zNear = 0.05
        scnCam.zFar = 500.0
        camNode.camera = scnCam

        let defaultCamZ = 2.0 / tan(fov * 0.5 * deg)
        if let cam = params.camera, cam.enabled {
            let cx = cam.posX * worldScale
            let cy = -cam.posY * worldScale
            let cz = -cam.posZ * worldScale
            camNode.position = SCNVector3(cx, cy, cz)
            if cam.effectiveTwoNode {
                let lookTarget = SCNVector3(cam.poiX * worldScale, -cam.poiY * worldScale, -cam.poiZ * worldScale)
                let dx = lookTarget.x - camNode.position.x
                let dy = lookTarget.y - camNode.position.y
                let dz = lookTarget.z - camNode.position.z
                if (dx * dx + dy * dy + dz * dz) > 1e-6 {
                    camNode.look(at: lookTarget)
                    if abs(cam.rotX) > 1e-4 || abs(cam.rotY) > 1e-4 || abs(cam.rotZ) > 1e-4 {
                        let q = Transform3D.quatFromEuler(cam.rotX * deg, cam.rotY * deg, -cam.rotZ * deg)
                        camNode.localRotate(by: SCNQuaternion(x: q.x, y: q.y, z: q.z, w: q.w))
                    }
                } else {
                    camNode.eulerAngles = SCNVector3(cam.rotX * deg, cam.rotY * deg, -cam.rotZ * deg)
                }
            } else {
                // One-Node Camera (After Effects): orientación libre X/Y/Z sin Point of Interest.
                camNode.eulerAngles = SCNVector3(cam.rotX * deg, cam.rotY * deg, -cam.rotZ * deg)
            }
        } else {
            camNode.position = SCNVector3(0, 0, defaultCamZ)
            camNode.look(at: SCNVector3(0, 0, 0))
        }
        scene.rootNode.addChildNode(camNode)

        // Iluminación de estudio (o múltiples luces 3D activas estilo After Effects).
        Self.addLighting(to: scene.rootNode, lights: params.lights, worldScale: worldScale)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.depthAttachment.texture = depthTex
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1.0

        lock.lock()
        renderer.scene = scene
        renderer.pointOfView = camNode
        guard let cmd = queue.makeCommandBuffer() else {
            lock.unlock()
            return nil
        }
        renderer.render(atTime: params.time, viewport: CGRect(x: 0, y: 0, width: w, height: h),
                        commandBuffer: cmd, passDescriptor: pass)
        cmd.commit()
        cmd.waitUntilCompleted()
        lock.unlock()

        let ciOpts: [CIImageOption: Any] = [.colorSpace: NSNull()]
        guard let ci = CIImage(mtlTexture: colorTex, options: ciOpts) else { return nil }
        // Metal renderiza con Y hacia abajo; Core Image usa Y hacia arriba.
        let flipped = ci.transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -CGFloat(h)))
        return flipped.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    // MARK: - Unified 3D Scene Engine (After Effects Advanced 3D — Shared Z-Buffer & Shadows)

    enum UnifiedItem {
        case model3D(url: URL, posX: Double, posY: Double, posZ: Double, scale: Double,
                     rotX: Double, rotY: Double, rotZ: Double, time: Double, opacity: Double, material: Layer3D)
        case plane(image: CIImage, worldMatrix: Transform3D.Mat4, opacity: Double, material: Layer3D)
        case extrudedText(style: TextStyle, depth: Double, worldMatrix: Transform3D.Mat4, opacity: Double, material: Layer3D)
        /// MOGA: a shape or logo pushed back: `image` is the front face, `outline` (canvas pixels, y up) the sides.
        case extrudedImage(image: CIImage, outline: CGPath, side: CGColor, depth: Double, worldMatrix: Transform3D.Mat4, opacity: Double, material: Layer3D)
    }

    /// Convierte una matriz 4×4 de mundo de `Transform3D` (píxeles, +Y abajo, +Z adentro)
    /// a `SCNMatrix4` de SceneKit (+Y arriba, +Z afuera, alto de lienzo = 4.0 unidades).
    private static func scnMatrix(from m: Transform3D.Mat4, worldScale: Double) -> SCNMatrix4 {
        let s: [Double] = [1, -1, -1]
        var r = SCNMatrix4Identity
        // Column 0
        r.m11 = CGFloat(m[0, 0] * s[0] * s[0]); r.m12 = CGFloat(m[0, 1] * s[1] * s[0]); r.m13 = CGFloat(m[0, 2] * s[2] * s[0]); r.m14 = 0
        // Column 1
        r.m21 = CGFloat(m[1, 0] * s[0] * s[1]); r.m22 = CGFloat(m[1, 1] * s[1] * s[1]); r.m23 = CGFloat(m[1, 2] * s[2] * s[1]); r.m24 = 0
        // Column 2
        r.m31 = CGFloat(m[2, 0] * s[0] * s[2]); r.m32 = CGFloat(m[2, 1] * s[1] * s[2]); r.m33 = CGFloat(m[2, 2] * s[2] * s[2]); r.m34 = 0
        // Column 3 (translation)
        r.m41 = CGFloat(m[3, 0] * worldScale)
        r.m42 = CGFloat(-m[3, 1] * worldScale)
        r.m43 = CGFloat(-m[3, 2] * worldScale)
        r.m44 = 1
        return r
    }

    /// Renderiza un bloque contiguo de capas 3D (modelos `.obj`/`.glb`/`.usdz`, planos de video/imagen/sólido/texto
    /// y texto extruido en 3D) dentro de UNA SOLA escena Metal/SceneKit con Z-buffer de 32 bits compartido,
    /// intersección real píxel a píxel y sombras proyectadas entre capas (After Effects Unified 3D).
    func renderUnifiedScene(items: [UnifiedItem], size: CGSize, context: CIContext,
                            camera: Camera3DData?, lights: [Light3DData],
                            viewportOverride: Viewport3DState.Snapshot? = nil,
                            unitScale: Double = 1.0) -> CIImage? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 1, h > 1, !items.isEmpty, let device, let queue = commandQueue, let renderer else { return nil }

        // MOGA: 2x2 supersampling (the scene is drawn at twice the size and shrunk), so edges, extruded sides and
        // shadow borders are smooth. Kept at 1 for very large frames, where it would cost more memory than it earns.
        let ss = w * h <= 4_000_000 ? 2 : 1
        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w * ss, height: h * ss, mipmapped: false)
        colorDesc.usage = [.renderTarget, .shaderRead]
        colorDesc.storageMode = .private
        guard let colorTex = device.makeTexture(descriptor: colorDesc) else { return nil }

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w * ss, height: h * ss, mipmapped: false)
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = .private
        guard let depthTex = device.makeTexture(descriptor: depthDesc) else { return nil }

        let scene = SCNScene()
        scene.background.contents = NSColor.clear
        // MOGA: a studio environment (softboxes on a graded sky) lights and is reflected by every physically based surface.
        scene.lightingEnvironment.contents = Self.studioEnvironment
        scene.lightingEnvironment.intensity = 1.0

        let worldScale = 4.0 / max(Double(h), 1.0)
        let deg = Double.pi / 180.0
        let planeW = CGFloat(Double(w) * worldScale)
        let planeH = CGFloat(Double(h) * worldScale)
        let renderRect = CGRect(x: 0, y: 0, width: w, height: h)
        var maxAnimTime = 0.0

        for item in items {
            switch item {
            case .model3D(let url, let posX, let posY, let posZ, let scale, let rotX, let rotY, let rotZ, let time, let opacity, let mat):
                guard let template = loadTemplate(url: url) else { continue }
                let node = template.clone()
                node.position = SCNVector3(posX * Double(w) * worldScale, -posY * Double(h) * worldScale, -posZ * worldScale)
                let s = max(0.01, scale)
                node.scale = SCNVector3(s, s, s)
                node.eulerAngles = SCNVector3(rotX * deg, rotY * deg, -rotZ * deg)
                node.opacity = CGFloat(min(1, max(0, opacity)))
                node.castsShadow = mat.effectiveCastsShadows
                if mat.isPBR {
                    // The cached model is shared: change copies of its materials, never the originals.
                    node.enumerateHierarchy { child, _ in
                        guard let g = child.geometry?.copy() as? SCNGeometry else { return }
                        g.materials = g.materials.map { old in
                            let m = (old.copy() as? SCNMaterial) ?? old
                            Self.applyPBR(m, mat)
                            return m
                        }
                        child.geometry = g
                    }
                }
                scene.rootNode.addChildNode(node)
                maxAnimTime = max(maxAnimTime, time)

            case .plane(let ciImage, let worldMatrix, let opacity, let mat):
                guard let cg = context.createCGImage(ciImage.cropped(to: renderRect), from: renderRect) else { continue }
                let geom = SCNPlane(width: planeW, height: planeH)
                let scnMat = SCNMaterial()
                scnMat.diffuse.contents = cg
                scnMat.isDoubleSided = true
                scnMat.transparencyMode = .aOne
                if mat.effectiveAcceptsLights && !lights.isEmpty {
                    scnMat.lightingModel = .blinn
                    let amb = min(1, max(0, mat.effectiveMatAmbient))
                    scnMat.ambient.contents = NSColor(white: amb, alpha: 1)
                    scnMat.diffuse.intensity = CGFloat(max(0, mat.effectiveMatDiffuse))
                    scnMat.specular.contents = NSColor(white: min(1, max(0, mat.effectiveMatSpecular * 0.5)), alpha: 1)
                    scnMat.shininess = CGFloat(min(1, max(0.05, mat.effectiveMatShininess * 0.25)))
                } else {
                    scnMat.lightingModel = .constant
                }
                geom.materials = [scnMat]
                let node = SCNNode(geometry: geom)
                node.transform = Self.scnMatrix(from: worldMatrix, worldScale: worldScale)
                node.opacity = CGFloat(min(1, max(0, opacity)))
                node.castsShadow = mat.effectiveCastsShadows
                scene.rootNode.addChildNode(node)

            case .extrudedImage(let ciImage, let outline, let side, let depth, let worldMatrix, let opacity, let mat):
                guard let cg = context.createCGImage(ciImage.cropped(to: renderRect), from: renderRect) else { continue }
                var place = CGAffineTransform(scaleX: CGFloat(worldScale), y: CGFloat(worldScale))
                    .translatedBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
                guard let scaled = outline.copy(using: &place) else { continue }
                let bez = NSBezierPath(cgPath: scaled)
                bez.windingRule = .evenOdd
                bez.flatness = 0.004
                let thick = CGFloat(max(1, depth) * worldScale)
                let body = SCNShape(path: bez, extrusionDepth: thick)
                let lit = mat.effectiveAcceptsLights && !lights.isEmpty
                let sideMat = SCNMaterial()
                sideMat.diffuse.contents = NSColor(cgColor: side) ?? NSColor.gray
                sideMat.lightingModel = lit ? .blinn : .constant
                Self.applyPBR(sideMat, mat)
                sideMat.specular.contents = NSColor(white: min(1, max(0, mat.effectiveMatSpecular * 0.8)), alpha: 1)
                sideMat.isDoubleSided = true
                body.materials = [sideMat]
                let bodyNode = SCNNode(geometry: body)
                let (bMin, bMax) = body.boundingBox
                // Centred on its depth, like the title, so the front face sits `thick / 2` toward the camera.
                bodyNode.pivot = SCNMatrix4MakeTranslation(0, 0, (bMin.z + bMax.z) * 0.5)
                bodyNode.castsShadow = mat.effectiveCastsShadows
                let face = SCNPlane(width: planeW, height: planeH)
                let faceMat = SCNMaterial()
                faceMat.diffuse.contents = cg
                faceMat.isDoubleSided = false
                faceMat.transparencyMode = .aOne
                faceMat.lightingModel = lit ? .blinn : .constant
                Self.applyPBR(faceMat, mat)
                face.materials = [faceMat]
                let faceNode = SCNNode(geometry: face)
                faceNode.position = SCNVector3(0, 0, thick / 2 + 0.0005)
                faceNode.castsShadow = false
                let holder = SCNNode()
                holder.addChildNode(bodyNode)
                holder.addChildNode(faceNode)
                holder.transform = Self.scnMatrix(from: worldMatrix, worldScale: worldScale)
                holder.opacity = CGFloat(min(1, max(0, opacity)))
                scene.rootNode.addChildNode(holder)

            case .extrudedText(let style, let depth, let worldMatrix, let opacity, let mat):
                let str = style.string.isEmpty ? "Text" : style.string
                let scnText = SCNText(string: str, extrusionDepth: CGFloat(max(1, depth) * worldScale))
                let ptSize = CGFloat(style.size * (Double(h) / 1080.0) * worldScale)
                let baseFont: NSFont = {
                    if !style.fontName.isEmpty, let f = NSFont(name: style.fontName, size: ptSize) { return f }
                    return NSFont.systemFont(ofSize: ptSize, weight: style.bold ? .bold : .regular)
                }()
                let font = style.bold ? NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask) : baseFont
                scnText.font = font
                scnText.flatness = 0.08
                scnText.chamferRadius = CGFloat(min(depth * 0.08, 4.0) * worldScale)

                let frontMat = SCNMaterial()
                frontMat.diffuse.contents = style.color.nsColor
                frontMat.lightingModel = (mat.effectiveAcceptsLights && !lights.isEmpty) ? .blinn : .constant
                frontMat.specular.contents = NSColor(white: min(1, max(0, mat.effectiveMatSpecular * 0.6)), alpha: 1)
                Self.applyPBR(frontMat, mat)
                let sideMat = SCNMaterial()
                sideMat.diffuse.contents = NSColor(srgbRed: style.color.r * 0.72, green: style.color.g * 0.72, blue: style.color.b * 0.72, alpha: style.color.a)
                sideMat.lightingModel = (mat.effectiveAcceptsLights && !lights.isEmpty) ? .blinn : .constant
                sideMat.specular.contents = NSColor(white: min(1, max(0, mat.effectiveMatSpecular * 0.8)), alpha: 1)
                Self.applyPBR(sideMat, mat)
                scnText.materials = [frontMat, frontMat, sideMat, sideMat, sideMat]

                let textNode = SCNNode(geometry: scnText)
                let (bMin, bMax) = scnText.boundingBox
                textNode.pivot = SCNMatrix4MakeTranslation(
                    (bMin.x + bMax.x) * 0.5,
                    (bMin.y + bMax.y) * 0.5,
                    (bMin.z + bMax.z) * 0.5
                )
                textNode.castsShadow = mat.effectiveCastsShadows

                let holder = SCNNode()
                holder.addChildNode(textNode)
                // Alinear posición base del título (style.x / style.y en 0...1) antes de aplicar la matriz 3D
                let offsetX = CGFloat((style.x - 0.5) * Double(w) * worldScale)
                let offsetY = CGFloat(-(style.y - 0.5) * Double(h) * worldScale)
                textNode.position = SCNVector3(offsetX, offsetY, 0)
                holder.transform = Self.scnMatrix(from: worldMatrix, worldScale: worldScale)
                holder.opacity = CGFloat(min(1, max(0, opacity)))
                scene.rootNode.addChildNode(holder)
            }
        }

        // Cámara (Active Camera o Viewport 3D Inspection Camera en preview)
        let camNode = SCNNode()
        let scnCam = SCNCamera()
        scnCam.zNear = 0.05
        scnCam.zFar = 600.0
        let inspectView = viewportOverride?.view ?? .active
        if inspectView == .active {
            let fov = min(max(camera?.fov ?? 50.0, 5.0), 160.0)
            scnCam.fieldOfView = fov
            let defaultCamZ = 2.0 / tan(fov * 0.5 * deg)
            if let cam = camera, cam.enabled {
                camNode.position = SCNVector3(cam.posX * worldScale, -cam.posY * worldScale, -cam.posZ * worldScale)
                if cam.effectiveTwoNode {
                    let lookTarget = SCNVector3(cam.poiX * worldScale, -cam.poiY * worldScale, -cam.poiZ * worldScale)
                    let dx = lookTarget.x - camNode.position.x
                    let dy = lookTarget.y - camNode.position.y
                    let dz = lookTarget.z - camNode.position.z
                    if (dx * dx + dy * dy + dz * dz) > 1e-6 {
                        camNode.look(at: lookTarget)
                        if abs(cam.rotX) > 1e-4 || abs(cam.rotY) > 1e-4 || abs(cam.rotZ) > 1e-4 {
                            let q = Transform3D.quatFromEuler(cam.rotX * deg, cam.rotY * deg, -cam.rotZ * deg)
                            camNode.localRotate(by: SCNQuaternion(x: q.x, y: q.y, z: q.z, w: q.w))
                        }
                    } else {
                        camNode.eulerAngles = SCNVector3(cam.rotX * deg, cam.rotY * deg, -cam.rotZ * deg)
                    }
                } else {
                    camNode.eulerAngles = SCNVector3(cam.rotX * deg, cam.rotY * deg, -cam.rotZ * deg)
                }
                if cam.dofEnabled {
                    scnCam.wantsDepthOfField = true
                    scnCam.focusDistance = CGFloat(max(0.1, cam.effectiveFocusDistance * worldScale))
                    scnCam.fStop = CGFloat(max(0.8, 32.0 / max(1.0, cam.dofAperture * 0.35)))
                }
                // MOGA: scene effects done by the engine: bloom on the bright parts, ambient occlusion in the creases.
                if cam.bloom > 0.01 {
                    scnCam.wantsHDR = true
                    scnCam.wantsExposureAdaptation = false
                    scnCam.exposureOffset = 0
                    scnCam.minimumExposure = 0
                    scnCam.maximumExposure = 0
                    scnCam.whitePoint = 1
                    scnCam.bloomIntensity = CGFloat(min(max(cam.bloom, 0), 100) / 100 * 1.5)
                    scnCam.bloomThreshold = CGFloat(min(max(cam.bloomThreshold, 0), 100) / 100)
                    scnCam.bloomBlurRadius = CGFloat(10 * ss)
                }
                if cam.ambientOcclusion > 0.01 {
                    scnCam.screenSpaceAmbientOcclusionIntensity = CGFloat(min(max(cam.ambientOcclusion, 0), 100) / 100 * 1.5)
                    scnCam.screenSpaceAmbientOcclusionRadius = 0.5
                    scnCam.screenSpaceAmbientOcclusionBias = 0.03
                    scnCam.screenSpaceAmbientOcclusionDepthThreshold = 0.2
                }
            } else {
                camNode.position = SCNVector3(0, 0, defaultCamZ)
                camNode.look(at: SCNVector3(0, 0, 0))
            }
        } else if let snap = viewportOverride {
            scnCam.fieldOfView = 45.0
            let dist = max(1.0, snap.distance * unitScale * worldScale)
            let panX = snap.panX * unitScale * worldScale
            let panY = -snap.panY * unitScale * worldScale
            let target = SCNVector3(panX, panY, 0)
            switch snap.view {
            case .front:
                camNode.position = SCNVector3(panX, panY, dist)
            case .top:
                camNode.position = SCNVector3(panX, panY + dist, 0.001)
            case .left:
                camNode.position = SCNVector3(panX - dist, panY, 0)
            case .right:
                camNode.position = SCNVector3(panX + dist, panY, 0)
            case .customOrbit, .active:
                let yaw = snap.yaw * deg
                let pitch = snap.pitch * deg
                let cx = panX + dist * cos(pitch) * sin(yaw)
                let cy = panY + dist * sin(pitch)
                let cz = dist * cos(pitch) * cos(yaw)
                camNode.position = SCNVector3(cx, cy, cz)
            }
            camNode.look(at: target)

            // Rejilla de referencia 3D + marcadores de Cámara y Luces en vistas de inspección (como AE).
            if snap.showGrid {
                Self.addReferenceGrid(to: scene.rootNode)
            }
            Self.addSceneGizmos(to: scene.rootNode, camera: camera, lights: lights, worldScale: worldScale)
        }
        camNode.camera = scnCam
        scene.rootNode.addChildNode(camNode)

        // Iluminación unificada (múltiples luces con color, Spot, Falloff y Sombras reales).
        Self.addLighting(to: scene.rootNode, lights: lights, worldScale: worldScale)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.depthAttachment.texture = depthTex
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1.0

        lock.lock()
        renderer.scene = scene
        renderer.pointOfView = camNode
        guard let cmd = queue.makeCommandBuffer() else {
            lock.unlock()
            return nil
        }
        renderer.render(atTime: maxAnimTime, viewport: CGRect(x: 0, y: 0, width: w * ss, height: h * ss),
                        commandBuffer: cmd, passDescriptor: pass)
        cmd.commit()
        cmd.waitUntilCompleted()
        lock.unlock()

        let ciOpts: [CIImageOption: Any] = [.colorSpace: NSNull()]
        guard let ci = CIImage(mtlTexture: colorTex, options: ciOpts) else { return nil }
        let flipped = ci.transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -CGFloat(h * ss)))
        if ss == 1 { return flipped.cropped(to: CGRect(x: 0, y: 0, width: w, height: h)) }
        let small = flipped.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 1.0 / Double(ss), kCIInputAspectRatioKey: 1.0])
        return small.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    /// MOGA PBR: metalness and roughness on a material when the layer asks for them.
    static func applyPBR(_ m: SCNMaterial, _ l: Layer3D) {
        guard l.isPBR else { return }
        m.lightingModel = .physicallyBased
        m.metalness.contents = l.effectiveMetal
        m.roughness.contents = l.effectiveRough
    }

    private static var studioCache: CGImage?
    /// MOGA: the default studio environment, drawn once: a graded sky (cool above, warm floor) with two large
    /// softboxes and a strip light. Equirectangular, so it works as image-based lighting and as reflections.
    static var studioEnvironment: CGImage? {
        if let c = studioCache { return c }
        let w = 1024, h = 512
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let sky = [CGColor(srgbRed: 0.80, green: 0.86, blue: 0.95, alpha: 1), CGColor(srgbRed: 0.42, green: 0.45, blue: 0.50, alpha: 1),
                   CGColor(srgbRed: 0.18, green: 0.16, blue: 0.15, alpha: 1)] as CFArray
        if let g = CGGradient(colorsSpace: nil, colors: sky, locations: [0, 0.5, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: CGFloat(h)), end: .zero, options: [])
        }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.97, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 120, y: 250, width: 190, height: 150))     // key softbox
        ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.92, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 640, y: 270, width: 160, height: 120))     // fill softbox
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 420, width: CGFloat(w), height: 14)) // overhead strip
        studioCache = ctx.makeImage()
        return studioCache
    }

    /// MOGA: the primitive a `.moga3d` file names (`{"shape": "sphere", "color": "E94B3C"}`), a unit solid.
    static func primitiveNode(url: URL) -> SCNNode? {
        guard let data = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = j["shape"] as? String else { return nil }
        let geometry: SCNGeometry
        switch name {
        case "cube": let b = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0.04); geometry = b
        case "sphere": let s = SCNSphere(radius: 0.5); s.segmentCount = 72; geometry = s
        case "cylinder": let c = SCNCylinder(radius: 0.5, height: 1); c.radialSegmentCount = 72; geometry = c
        case "cone": let c = SCNCone(topRadius: 0, bottomRadius: 0.5, height: 1); c.radialSegmentCount = 72; geometry = c
        case "torus": let t = SCNTorus(ringRadius: 0.4, pipeRadius: 0.16); t.ringSegmentCount = 72; t.pipeSegmentCount = 36; geometry = t
        case "capsule": let c = SCNCapsule(capRadius: 0.3, height: 1); c.radialSegmentCount = 48; geometry = c
        case "pyramid": geometry = SCNPyramid(width: 1, height: 1, length: 1)
        default: return nil
        }
        let hex = (j["color"] as? String ?? "CCCCCC").trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var v: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&v)
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        m.metalness.contents = 0.0
        m.roughness.contents = 0.35
        geometry.materials = [m]
        return SCNNode(geometry: geometry)
    }

    /// Rejilla de suelo 3D sutil para vistas de inspección (Custom Orbit / Top / Front / Left / Right).
    private static func addReferenceGrid(to root: SCNNode) {
        let floorY: Float = -2.02
        let half: Float = 8.0
        let step: Float = 1.0
        var verts: [SCNVector3] = []
        var indices: [Int32] = []
        var idx: Int32 = 0
        var v = -half
        while v <= half + 0.001 {
            verts.append(SCNVector3(v, floorY, -half)); verts.append(SCNVector3(v, floorY, half))
            indices.append(idx); indices.append(idx + 1); idx += 2
            verts.append(SCNVector3(-half, floorY, v)); verts.append(SCNVector3(half, floorY, v))
            indices.append(idx); indices.append(idx + 1); idx += 2
            v += step
        }
        let src = SCNGeometrySource(vertices: verts)
        let elem = SCNGeometryElement(indices: indices, primitiveType: .line)
        let geom = SCNGeometry(sources: [src], elements: [elem])
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = NSColor(srgbRed: 0.65, green: 0.55, blue: 0.98, alpha: 0.25)
        geom.materials = [mat]
        let node = SCNNode(geometry: geom)
        node.castsShadow = false
        root.addChildNode(node)
    }

    /// Marcadores visuales de Cámara (cian) y Luces (ámbar/color real) visibles en vistas de inspección 3D.
    private static func addSceneGizmos(to root: SCNNode, camera: Camera3DData?, lights: [Light3DData], worldScale: Double) {
        if let cam = camera, cam.enabled {
            let box = SCNBox(width: 0.22, height: 0.14, length: 0.28, chamferRadius: 0.02)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = NSColor(hex: 0x22D3EE)
            box.materials = [m]
            let n = SCNNode(geometry: box)
            n.position = SCNVector3(cam.posX * worldScale, -cam.posY * worldScale, -cam.posZ * worldScale)
            n.castsShadow = false
            root.addChildNode(n)
        }
        for l in lights where l.enabled && l.effectiveKind != .ambient {
            let sph = SCNSphere(radius: 0.12)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = l.effectiveColor.nsColor
            sph.materials = [m]
            let n = SCNNode(geometry: sph)
            n.position = SCNVector3(l.posX * worldScale, -l.posY * worldScale, -l.posZ * worldScale)
            n.castsShadow = false
            root.addChildNode(n)
        }
    }

    /// Genera una miniatura 3D con ángulo tres cuartos para el panel Media.
    func thumbnail(url: URL, size: CGSize = CGSize(width: 480, height: 270)) -> NSImage? {
        let params = RenderParams(posX: 0, posY: 0, posZ: 0, scale: 1.0, rotX: 12, rotY: 28, rotZ: 0)
        guard let ci = render(url: url, size: size, params: params),
              let cg = TimelineCompositor.context.createCGImage(ci, from: CGRect(origin: .zero, size: size)) else {
            return nil
        }
        return NSImage(cgImage: cg, size: size)
    }

    private static func addLighting(to root: SCNNode, lights: [Light3DData], worldScale: Double) {
        let active = lights.filter(\.enabled)
        if active.isEmpty {
            // Iluminación de estudio por defecto (3 puntos) cuando no hay capas de luz activas.
            let ambNode = SCNNode()
            let amb = SCNLight()
            amb.type = .ambient
            amb.intensity = 180
            amb.color = NSColor(white: 1.0, alpha: 1.0)
            ambNode.light = amb
            root.addChildNode(ambNode)

            let keyNode = SCNNode()
            let key = SCNLight()
            key.type = .directional
            key.intensity = 820
            keyNode.eulerAngles = SCNVector3(-0.55, 0.55, 0)
            key.color = NSColor(srgbRed: 1.0, green: 0.98, blue: 0.95, alpha: 1.0)
            keyNode.light = key
            root.addChildNode(keyNode)

            let fillNode = SCNNode()
            let fill = SCNLight()
            fill.type = .directional
            fill.intensity = 280
            fill.color = NSColor(srgbRed: 0.78, green: 0.86, blue: 1.0, alpha: 1.0)
            fillNode.light = fill
            fillNode.eulerAngles = SCNVector3(-0.25, -0.85, 0)
            root.addChildNode(fillNode)

            let rimNode = SCNNode()
            let rim = SCNLight()
            rim.type = .directional
            rim.intensity = 360
            rim.color = NSColor(srgbRed: 0.92, green: 0.95, blue: 1.0, alpha: 1.0)
            rimNode.light = rim
            rimNode.eulerAngles = SCNVector3(-0.35, Double.pi - 0.4, 0)
            root.addChildNode(rimNode)
            return
        }

        // Luz ambiente base derivada del promedio de `ambient` para evitar caras totalmente negras.
        let avgAmb = active.map(\.ambient).reduce(0, +) / Double(active.count)
        if avgAmb > 0.01 && !active.contains(where: { $0.effectiveKind == .ambient }) {
            let ambNode = SCNNode()
            let amb = SCNLight()
            amb.type = .ambient
            amb.intensity = max(0.05, avgAmb) * 550
            amb.color = NSColor(white: 1.0, alpha: 1.0)
            ambNode.light = amb
            root.addChildNode(ambNode)
        }

        // Añadir TODAS las luces activas (estilo After Effects: Key + Fill + Rim + Ambient).
        for l in active {
            let node = SCNNode()
            let scn = SCNLight()
            let tint = l.effectiveColor
            scn.color = NSColor(srgbRed: tint.r, green: tint.g, blue: tint.b, alpha: 1.0)
            scn.intensity = max(0.02, l.intensity) * (l.effectiveKind == .ambient ? 650 : 1100)
            node.position = SCNVector3(l.posX * worldScale, -l.posY * worldScale, -l.posZ * worldScale)
            let tgt = l.effectiveTarget
            let targetVec = SCNVector3(tgt.x * worldScale, -tgt.y * worldScale, -tgt.z * worldScale)

            switch l.effectiveKind {
            case .point:
                scn.type = .omni
            case .spot:
                scn.type = .spot
                let outer = min(175, max(5, l.effectiveCone))
                let feather = min(100, max(0, l.effectiveConeFeather)) / 100.0
                scn.spotOuterAngle = outer
                scn.spotInnerAngle = max(1, outer * (1.0 - feather))
                node.look(at: targetVec)
            case .directional:
                scn.type = .directional
                node.look(at: targetVec)
            case .ambient:
                scn.type = .ambient
            }

            // Falloff de After Effects
            switch l.effectiveFalloff {
            case .none:
                scn.attenuationFalloffExponent = 0
            case .smooth:
                scn.attenuationStartDistance = l.effectiveFalloffRadius * worldScale
                scn.attenuationEndDistance = (l.effectiveFalloffRadius + l.effectiveFalloffDistance) * worldScale
                scn.attenuationFalloffExponent = 1
            case .inverseSquareClamped:
                scn.attenuationStartDistance = l.effectiveFalloffRadius * worldScale
                scn.attenuationEndDistance = (l.effectiveFalloffRadius + l.effectiveFalloffDistance * 2) * worldScale
                scn.attenuationFalloffExponent = 2
            }

            if l.effectiveCastsShadows && (l.effectiveKind == .spot || l.effectiveKind == .directional) {
                scn.castsShadow = true
                let dark = min(1, max(0, l.effectiveShadowDarkness / 100.0))
                scn.shadowColor = NSColor(white: 0, alpha: dark)
                scn.shadowRadius = 6.0
                scn.shadowMapSize = CGSize(width: 2048, height: 2048)
                scn.shadowSampleCount = 8
                scn.shadowBias = 1.0
            }

            node.light = scn
            root.addChildNode(node)
        }
    }
}

// MARK: - Loader nativo GLB / glTF 2.0 (Swift puro, sin dependencias externas)

private enum GLBLoader {
    static func load(url: URL) -> SCNNode? {
        guard let raw = try? Data(contentsOf: url) else { return nil }
        let jsonData: Data
        var binData: Data?
        let baseDir = url.deletingLastPathComponent()

        if url.pathExtension.lowercased() == "glb" {
            guard raw.count >= 20 else { return nil }
            let magic = raw.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
            guard magic == 0x46546C67 else { return nil } // "glTF"
            var offset = 12
            var foundJSON: Data?
            while offset + 8 <= raw.count {
                let len = Int(raw.withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt32.self) })
                let type = raw.withUnsafeBytes { $0.load(fromByteOffset: offset + 4, as: UInt32.self) }
                offset += 8
                guard offset + len <= raw.count else { break }
                let slice = raw.subdata(in: offset..<(offset + len))
                if type == 0x4E4F534A { foundJSON = slice }        // "JSON"
                else if type == 0x004E4942 { binData = slice }     // "BIN\0"
                offset += len
            }
            guard let j = foundJSON else { return nil }
            jsonData = j
        } else {
            jsonData = raw
        }

        guard let doc = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else { return nil }
        let buffers = loadBuffers(doc: doc, binChunk: binData, baseDir: baseDir)
        let bufferViews = doc["bufferViews"] as? [[String: Any]] ?? []
        let accessors = doc["accessors"] as? [[String: Any]] ?? []
        let materials = buildMaterials(doc: doc, buffers: buffers, bufferViews: bufferViews, baseDir: baseDir)
        let meshes = buildMeshes(doc: doc, buffers: buffers, bufferViews: bufferViews, accessors: accessors, materials: materials)
        let rawNodes = doc["nodes"] as? [[String: Any]] ?? []

        let root = SCNNode()
        if let scenes = doc["scenes"] as? [[String: Any]], !scenes.isEmpty {
            let idx = (doc["scene"] as? Int) ?? 0
            let sceneDict = scenes[min(idx, scenes.count - 1)]
            let nodeIndices = sceneDict["nodes"] as? [Int] ?? []
            for ni in nodeIndices {
                if let child = buildNode(index: ni, rawNodes: rawNodes, meshes: meshes) {
                    root.addChildNode(child)
                }
            }
        } else {
            for geom in meshes { root.addChildNode(SCNNode(geometry: geom)) }
        }
        return root.childNodes.isEmpty ? nil : root
    }

    private static func loadBuffers(doc: [String: Any], binChunk: Data?, baseDir: URL) -> [Data] {
        let defs = doc["buffers"] as? [[String: Any]] ?? []
        return defs.enumerated().map { idx, def in
            if let uri = def["uri"] as? String {
                if uri.hasPrefix("data:"), let comma = uri.firstIndex(of: ",") {
                    let b64 = String(uri[uri.index(after: comma)...])
                    if let d = Data(base64Encoded: b64) { return d }
                } else if let d = try? Data(contentsOf: baseDir.appendingPathComponent(uri)) {
                    return d
                }
            }
            if idx == 0, let bin = binChunk { return bin }
            return Data()
        }
    }

    private static func slice(viewIndex: Int, buffers: [Data], bufferViews: [[String: Any]]) -> (data: Data, stride: Int)? {
        guard viewIndex >= 0, viewIndex < bufferViews.count else { return nil }
        let bv = bufferViews[viewIndex]
        guard let bi = bv["buffer"] as? Int, bi < buffers.count,
              let len = bv["byteLength"] as? Int else { return nil }
        let off = bv["byteOffset"] as? Int ?? 0
        let buf = buffers[bi]
        guard off >= 0, off + len <= buf.count else { return nil }
        return (buf.subdata(in: off..<(off + len)), bv["byteStride"] as? Int ?? 0)
    }

    private static func readAccessor(_ index: Int, buffers: [Data], bufferViews: [[String: Any]], accessors: [[String: Any]])
        -> (data: Data, count: Int, compType: Int, type: String, stride: Int)? {
        guard index >= 0, index < accessors.count else { return nil }
        let acc = accessors[index]
        guard let vi = acc["bufferView"] as? Int,
              let count = acc["count"] as? Int,
              let compType = acc["componentType"] as? Int,
              let type = acc["type"] as? String,
              let bv = slice(viewIndex: vi, buffers: buffers, bufferViews: bufferViews) else { return nil }
        let accOff = acc["byteOffset"] as? Int ?? 0
        guard accOff < bv.data.count else { return nil }
        let d = accOff > 0 ? bv.data.subdata(in: accOff..<bv.data.count) : bv.data
        return (d, count, compType, type, bv.stride)
    }

    private static func buildMaterials(doc: [String: Any], buffers: [Data], bufferViews: [[String: Any]], baseDir: URL) -> [SCNMaterial] {
        let imagesRaw = doc["images"] as? [[String: Any]] ?? []
        let texturesRaw = doc["textures"] as? [[String: Any]] ?? []
        let loadedImages: [NSImage?] = imagesRaw.map { img in
            if let vi = img["bufferView"] as? Int, let s = slice(viewIndex: vi, buffers: buffers, bufferViews: bufferViews) {
                return NSImage(data: s.data)
            }
            if let uri = img["uri"] as? String {
                if uri.hasPrefix("data:"), let comma = uri.firstIndex(of: ","),
                   let d = Data(base64Encoded: String(uri[uri.index(after: comma)...])) {
                    return NSImage(data: d)
                }
                return NSImage(contentsOf: baseDir.appendingPathComponent(uri))
            }
            return nil
        }

        func textureImage(_ texInfo: [String: Any]?) -> NSImage? {
            guard let ti = texInfo?["index"] as? Int, ti < texturesRaw.count,
                  let srcIdx = texturesRaw[ti]["source"] as? Int, srcIdx < loadedImages.count else { return nil }
            return loadedImages[srcIdx]
        }

        let matsRaw = doc["materials"] as? [[String: Any]] ?? []
        return matsRaw.map { m in
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            mat.isDoubleSided = (m["doubleSided"] as? Bool) ?? true
            if let pbr = m["pbrMetallicRoughness"] as? [String: Any] {
                if let img = textureImage(pbr["baseColorTexture"] as? [String: Any]) {
                    mat.diffuse.contents = img
                } else if let c = pbr["baseColorFactor"] as? [Double], c.count >= 3 {
                    mat.diffuse.contents = NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: c.count >= 4 ? c[3] : 1.0)
                } else {
                    mat.diffuse.contents = NSColor(srgbRed: 0.8, green: 0.82, blue: 0.85, alpha: 1.0)
                }
                mat.metalness.contents = NSNumber(value: (pbr["metallicFactor"] as? Double) ?? 0.1)
                mat.roughness.contents = NSNumber(value: (pbr["roughnessFactor"] as? Double) ?? 0.5)
            } else {
                mat.diffuse.contents = NSColor(srgbRed: 0.8, green: 0.82, blue: 0.85, alpha: 1.0)
                mat.roughness.contents = NSNumber(value: 0.45)
            }
            if let norm = textureImage(m["normalTexture"] as? [String: Any]) {
                mat.normal.contents = norm
            }
            if let em = m["emissiveFactor"] as? [Double], em.count >= 3, (em[0] + em[1] + em[2]) > 0.001 {
                mat.emission.contents = NSColor(srgbRed: em[0], green: em[1], blue: em[2], alpha: 1.0)
            }
            return mat
        }
    }

    private static func buildMeshes(doc: [String: Any], buffers: [Data], bufferViews: [[String: Any]],
                                    accessors: [[String: Any]], materials: [SCNMaterial]) -> [SCNGeometry] {
        let meshesRaw = doc["meshes"] as? [[String: Any]] ?? []
        var out: [SCNGeometry] = []
        for mesh in meshesRaw {
            guard let prims = mesh["primitives"] as? [[String: Any]], let prim = prims.first,
                  let attrs = prim["attributes"] as? [String: Int],
                  let posIdx = attrs["POSITION"],
                  let posAcc = readAccessor(posIdx, buffers: buffers, bufferViews: bufferViews, accessors: accessors),
                  posAcc.compType == 5126 else { // FLOAT
                out.append(SCNGeometry())
                continue
            }
            var sources: [SCNGeometrySource] = []
            let posStride = posAcc.stride > 0 ? posAcc.stride : 12
            sources.append(SCNGeometrySource(data: posAcc.data, semantic: .vertex, vectorCount: posAcc.count,
                                             usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                             dataOffset: 0, dataStride: posStride))

            if let normIdx = attrs["NORMAL"],
               let normAcc = readAccessor(normIdx, buffers: buffers, bufferViews: bufferViews, accessors: accessors),
               normAcc.compType == 5126 {
                let s = normAcc.stride > 0 ? normAcc.stride : 12
                sources.append(SCNGeometrySource(data: normAcc.data, semantic: .normal, vectorCount: normAcc.count,
                                                 usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                                 dataOffset: 0, dataStride: s))
            }
            if let uvIdx = attrs["TEXCOORD_0"],
               let uvAcc = readAccessor(uvIdx, buffers: buffers, bufferViews: bufferViews, accessors: accessors),
               uvAcc.compType == 5126 {
                let s = uvAcc.stride > 0 ? uvAcc.stride : 8
                sources.append(SCNGeometrySource(data: uvAcc.data, semantic: .texcoord, vectorCount: uvAcc.count,
                                                 usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4,
                                                 dataOffset: 0, dataStride: s))
            }

            let element: SCNGeometryElement
            if let idxAccNum = prim["indices"] as? Int,
               let idxAcc = readAccessor(idxAccNum, buffers: buffers, bufferViews: bufferViews, accessors: accessors) {
                let bpi = idxAcc.compType == 5125 ? 4 : idxAcc.compType == 5123 ? 2 : 1
                element = SCNGeometryElement(data: idxAcc.data, primitiveType: .triangles,
                                             primitiveCount: idxAcc.count / 3, bytesPerIndex: bpi)
            } else {
                var linear = [UInt32](0..<UInt32(posAcc.count))
                let d = Data(bytes: &linear, count: linear.count * 4)
                element = SCNGeometryElement(data: d, primitiveType: .triangles,
                                             primitiveCount: posAcc.count / 3, bytesPerIndex: 4)
            }

            let geom = SCNGeometry(sources: sources, elements: [element])
            if let mi = prim["material"] as? Int, mi < materials.count {
                geom.materials = [materials[mi]]
            } else {
                let def = SCNMaterial()
                def.lightingModel = .physicallyBased
                def.diffuse.contents = NSColor(srgbRed: 0.78, green: 0.80, blue: 0.84, alpha: 1.0)
                def.roughness.contents = NSNumber(value: 0.42)
                def.metalness.contents = NSNumber(value: 0.12)
                def.isDoubleSided = true
                geom.materials = [def]
            }
            out.append(geom)
        }
        return out
    }

    private static func buildNode(index: Int, rawNodes: [[String: Any]], meshes: [SCNGeometry]) -> SCNNode? {
        guard index >= 0, index < rawNodes.count else { return nil }
        let d = rawNodes[index]
        let node = SCNNode()
        if let mi = d["mesh"] as? Int, mi < meshes.count {
            node.geometry = meshes[mi]
        }
        if let mat = d["matrix"] as? [Double], mat.count == 16 {
            node.transform = SCNMatrix4(
                m11: mat[0], m12: mat[1], m13: mat[2], m14: mat[3],
                m21: mat[4], m22: mat[5], m23: mat[6], m24: mat[7],
                m31: mat[8], m32: mat[9], m33: mat[10], m34: mat[11],
                m41: mat[12], m42: mat[13], m43: mat[14], m44: mat[15]
            )
        } else {
            if let t = d["translation"] as? [Double], t.count == 3 {
                node.position = SCNVector3(t[0], t[1], t[2])
            }
            if let r = d["rotation"] as? [Double], r.count == 4 {
                node.orientation = SCNQuaternion(r[0], r[1], r[2], r[3])
            }
            if let s = d["scale"] as? [Double], s.count == 3 {
                node.scale = SCNVector3(s[0], s[1], s[2])
            }
        }
        if let children = d["children"] as? [Int] {
            for ci in children {
                if let c = buildNode(index: ci, rawNodes: rawNodes, meshes: meshes) {
                    node.addChildNode(c)
                }
            }
        }
        return node
    }
}
