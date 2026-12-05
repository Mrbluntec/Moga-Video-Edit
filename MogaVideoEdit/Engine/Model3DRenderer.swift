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
    static let extensions: Set<String> = ["obj", "glb", "gltf", "usdz", "usda", "usdc", "dae", "stl", "abc"]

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
    func loadTemplate(url: URL) -> SCNNode? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\(url.path)|\(attrs?[.size] ?? 0)|\(attrs?[.modificationDate] ?? Date.distantPast)"
        lock.lock()
        if let cached = sceneCache[stamp] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let ext = url.pathExtension.lowercased()
        let rawNode: SCNNode?
        if ext == "glb" || ext == "gltf" {
            rawNode = GLBLoader.load(url: url)
        } else {
            rawNode = Self.loadWithModelIO(url: url)
        }
        guard let node = rawNode else { return nil }
        let normalized = Self.normalize(node)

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
        var light: Light3DData?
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
            let lookTarget = SCNVector3(cam.poiX * worldScale, -cam.poiY * worldScale, -cam.poiZ * worldScale)
            let dx = lookTarget.x - camNode.position.x
            let dy = lookTarget.y - camNode.position.y
            let dz = lookTarget.z - camNode.position.z
            if (dx * dx + dy * dy + dz * dz) > 1e-6 {
                camNode.look(at: lookTarget)
            } else {
                camNode.eulerAngles = SCNVector3(cam.rotX * deg, cam.rotY * deg, -cam.rotZ * deg)
            }
        } else {
            camNode.position = SCNVector3(0, 0, defaultCamZ)
            camNode.look(at: SCNVector3(0, 0, 0))
        }
        scene.rootNode.addChildNode(camNode)

        // Iluminación de estudio (o sincronizada con la luz 3D de la composición).
        Self.addLighting(to: scene.rootNode, light: params.light, worldScale: worldScale)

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

    /// Genera una miniatura 3D con ángulo tres cuartos para el panel Media.
    func thumbnail(url: URL, size: CGSize = CGSize(width: 480, height: 270)) -> NSImage? {
        let params = RenderParams(posX: 0, posY: 0, posZ: 0, scale: 1.0, rotX: 12, rotY: 28, rotZ: 0)
        guard let ci = render(url: url, size: size, params: params),
              let cg = TimelineCompositor.context.createCGImage(ci, from: CGRect(origin: .zero, size: size)) else {
            return nil
        }
        return NSImage(cgImage: cg, size: size)
    }

    private static func addLighting(to root: SCNNode, light: Light3DData?, worldScale: Double) {
        let ambNode = SCNNode()
        let amb = SCNLight()
        amb.type = .ambient
        let ambStrength = light?.enabled == true ? max(0.12, light!.ambient) : 0.28
        amb.intensity = ambStrength * 650
        amb.color = NSColor(white: 1.0, alpha: 1.0)
        ambNode.light = amb
        root.addChildNode(ambNode)

        // Luz principal (Key)
        let keyNode = SCNNode()
        let key = SCNLight()
        if let l = light, l.enabled {
            key.type = .omni
            key.intensity = max(0.1, l.intensity) * 1100
            keyNode.position = SCNVector3(l.posX * worldScale, -l.posY * worldScale, -l.posZ * worldScale)
        } else {
            key.type = .directional
            key.intensity = 820
            keyNode.eulerAngles = SCNVector3(-0.55, 0.55, 0)
        }
        key.color = NSColor(srgbRed: 1.0, green: 0.98, blue: 0.95, alpha: 1.0)
        keyNode.light = key
        root.addChildNode(keyNode)

        // Luz de relleno (Fill) suave fría y contraluz (Rim) para separar el volumen del fondo.
        if light?.enabled != true {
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
