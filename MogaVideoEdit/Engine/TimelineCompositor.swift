import AVFoundation
import CoreImage
import Metal

/// Where a video layer's picture comes from in its file, for showing it from the scrub frames.
struct ScrubSource {
    let asset: UUID
    let clock: SourceClock
    /// Played backwards: the file's length, which the time is counted back from.
    var reversedLength: Double? = nil

    func time(at t: Double) -> Double {
        let s = clock.source(at: t - 1e-4)
        return reversedLength.map { $0 - s } ?? s
    }
}

/// One visual element on the timeline, already resolved for a specific render size.
struct RenderLayer {
    enum Source {
        case track(CMPersistentTrackID, CGImagePropertyOrientation)
        case image(CIImage)
        case color(CIColor)
        /// Played backwards: at timeline time t the frame is the one just before file time
        /// `length - clock.source(at: t)`, kept no bigger than `limit` pixels.
        case reversed(ReverseFrames, CGImagePropertyOrientation, limit: Int, clock: SourceClock, length: Double)
        /// Played forwards, read straight from the file (HDR and Log): at timeline time t the frame
        /// is the one showing at file time `clock.source(at: t)`.
        case decoded(ReverseFrames, CGImagePropertyOrientation, limit: Int, clock: SourceClock)
        /// MOGA: modelo 3D real (.obj, .glb, .gltf, .usdz, .dae, .stl) renderizado en GPU con Metal/SceneKit.
        case model3D(URL)
        /// MOGA: precomposición anidada (estilo After Effects), renderizada recursivamente sobre fondo transparente.
        case precomp(TimelineInstruction)
    }

    /// When the layer is drawn: the clip, plus any extra a transition shows before or after it.
    let start: Double
    let end: Double
    /// The clip itself, which its own fades are measured from.
    let fadeStart: Double
    let fadeEnd: Double
    let reveal: TransitionEdge?
    let conceal: TransitionEdge?
    let fadeIn: Double
    let fadeOut: Double
    let inCurve: FadeCurve
    let outCurve: FadeCurve
    let source: Source
    /// Baked colour cube for this clip's grade, if it has one.
    let cube: Data?
    /// How the source file's picture is encoded; HDR and Log are converted to Rec.709 first.
    let color: SourceColor
    let transform: ClipTransform?
    /// Added effects that are on (nil when there's none, or it's switched off).
    let mask: ClipMask?
    /// MOGA: máscaras vectoriales encendidas (nil: ninguna).
    let vectorMasks: [VectorMask]?
    /// MOGA: lo que hace a esta capa 3D (su profundidad y su orientación); nil: es una capa 2D.
    let layer3D: Layer3D?
    /// MOGA: los antepasados de esta capa en la cadena de emparentado (del padre hacia arriba).
    /// Heredan su transformación; vacía si la capa no tiene padre.
    var ancestors: [ParentChain.Node] = []
    /// MOGA: el seguimiento de un punto de esta capa (para la mascara que lo persigue).
    let track: TrackData?
    let greenScreen: ChromaKey?
    let dropShadow: TextShadow?
    /// MOGA: efectos espaciales encendidos (nil: ninguno, o apagado).
    let stylize: Stylize?
    let fx: [FXInstance]?
    /// MOGA: keyframes del clip (nil: sin animar).
    let anim: ClipAnim?
    /// MOGA: modo de fusión (nil: Normal).
    let blend: BlendMode?
    /// MOGA: título animado por piezas (nil: título fijo).
    var textAnim: TextAnimPlan?
    /// MOGA: emisor de partículas (nil: ninguno).
    var particles: ParticlePlan?
    /// Hue/Saturation and Levels, as one colour table (nil: neither, or both off).
    let adjust: Data?
    /// A video layer's place in its file, for scrubbing from made-ahead frames (nil: not from them).
    let scrub: ScrubSource?
    /// True when the fitted source fills the entire canvas with no transparent edges (enables opaque occlusion culling).
    let fillsCanvas: Bool
    /// MOGA: el clip al que pertenece esta capa (para encontrar su mate).
    let clipID: UUID
    /// MOGA: si esta capa es el mate de otra, su imagen no se dibuja: sólo enmascara.
    let isMatte: Bool
    /// MOGA: el clip cuyo alfa (o luminancia) recorta esta capa.
    let matteClipID: UUID?
    /// MOGA: cómo se usa el mate.
    let matteMode: MatteMode?
    /// MOGA: estilo de texto original (para extrusión 3D real en Unified 3D).
    let textStyle: TextStyle?
    /// MOGA: la capa tiene encendido su interruptor de desenfoque de movimiento.
    let motionBlur: Bool

    init(clip: Clip, ancestors: [ParentChain.Node] = [], source: Source, cube: Data? = nil, color: SourceColor = .standard,
         plan: TransitionPlan = TransitionPlan(), scrub: ScrubSource? = nil, fillsCanvas: Bool = false, isMatte: Bool = false) {
        self.scrub = scrub
        self.fillsCanvas = fillsCanvas
        clipID = clip.id
        motionBlur = clip.hasMotionBlur
        self.isMatte = isMatte
        matteClipID = clip.matteClipID
        matteMode = clip.matteMode
        textStyle = clip.kind == .text ? clip.text : nil
        self.ancestors = ancestors
        self.cube = cube
        self.color = color
        transform = clip.transform.flatMap { $0.isIdentity ? nil : $0 }
        // Titles and sound have no effects.
        let effects = clip.kind == .video || clip.kind == .image || clip.kind == .solid || clip.kind == .model3D
        mask = effects ? clip.mask.flatMap { $0.on ? $0 : nil } : nil
        vectorMasks = effects ? clip.vectorMasks.flatMap { $0.isEmpty ? nil : $0 } : nil
        layer3D = clip.kind == .model3D ? (clip.layer3D ?? Layer3D(is3D: true)) : clip.layer3D.flatMap { $0.is3D ? $0 : nil }
        track = clip.track
        greenScreen = effects ? clip.greenScreen.flatMap { $0.on ? $0 : nil } : nil
        // The mask's own shadow (a Drop Shadow added before there was one is still drawn).
        dropShadow = effects ? (mask?.dropShadow ?? clip.dropShadow.flatMap { $0.on ? $0 : nil }) : nil
        let hasStylizeAnim = clip.anim?.tracks.keys.contains(where: { $0.hasPrefix("stylize.") }) == true
        stylize = effects ? clip.stylize.flatMap { $0.on && (!$0.isNeutral || hasStylizeAnim) ? $0 : nil } : nil
        fx = effects ? clip.fx.flatMap { $0.contains(where: \.on) ? $0 : nil } : nil
        anim = (effects || clip.kind == .text) ? clip.anim.flatMap { $0.isEmpty ? nil : $0 } : nil
        blend = effects ? clip.blend.flatMap { $0 == .normal ? nil : $0 } : nil
        let footage = clip.kind == .video || clip.kind == .image
        adjust = footage ? ClipEffects.adjustTable(hueSaturation: clip.hueSaturation.flatMap { $0.on ? $0 : nil },
                                                   levels: clip.levels.flatMap { $0.on ? $0 : nil }) : nil
        start = clip.start - plan.leadIn
        end = clip.end + plan.tailOut
        fadeStart = clip.start
        fadeEnd = clip.end
        reveal = plan.reveal
        conceal = plan.conceal
        fadeIn = clip.fadeIn
        fadeOut = clip.fadeOut
        inCurve = clip.inCurve
        outCurve = clip.outCurve
        self.source = source
    }

    func opacity(at t: Double) -> Double {
        var o = 1.0
        // The clip's own fades; in the extra a transition shows, they hold their value at that end.
        let ft = min(max(t, fadeStart), fadeEnd)
        if fadeIn > 0 { o = min(o, inCurve.apply((ft - fadeStart) / fadeIn)) }
        if fadeOut > 0 { o = min(o, outCurve.apply((fadeEnd - ft) / fadeOut)) }
        if let r = reveal, r.kind.fadesByOpacity { o *= r.progress(t) }
        if let c = conceal { o *= 1 - c.progress(t) }
        if let k = anim?.value(.opacity, at: ft - fadeStart) { o *= min(max(k, 0), 1) }
        return max(0, min(1, o))
    }

    /// El encuadre en `t`: el de siempre (zoom y movimientos X/Y) con las claves de Position y Scale encima.
    func framing(at t: Double) -> ClipTransform? { layerFraming(transform, anim, at: t - fadeStart) }

    /// Giro en grados (positivo: en el sentido del reloj).
    func rotation(at t: Double) -> Double { layerRotation(anim, at: t - fadeStart) }

    /// MOGA: propiedades 3D en `t` con keyframes de transformación, extrusión y materiales aplicados encima.
    func layer3DResolved(at t: Double) -> Layer3D? {
        guard var l = layer3D else { return nil }
        if let a = anim {
            let u = t - fadeStart
            if let v = a.value(.posZ, at: u) { l.posZ = v }
            if let v = a.value(.rotX, at: u) { l.rotX = v }
            if let v = a.value(.rotY, at: u) { l.rotY = v }
            if let v = a.value("3d.extrusion", at: u) { l.extrusionDepth = max(0, v) }
            if let v = a.value("3d.ambient", at: u) { l.matAmbient = max(0, v) }
            if let v = a.value("3d.diffuse", at: u) { l.matDiffuse = max(0, v) }
            if let v = a.value("3d.specular", at: u) { l.matSpecular = max(0, v) }
            if let v = a.value("3d.shininess", at: u) { l.matShininess = max(0.05, v) }
            if let v = a.value("3d.metal", at: u) { l.matMetal = min(max(v, 0), 1) }
            if let v = a.value("3d.rough", at: u) { l.matRough = min(max(v, 0.02), 1) }
        }
        return l
    }

    /// MOGA: el desplazamiento del punto seguido en `t` (en fracciones del cuadro), para la máscara que lo
    /// persigue (la rotoscopia).
    func trackOffset(at t: Double) -> CGPoint {
        guard let track, track.isTracked else { return .zero }
        let o = track.offset(at: t - fadeStart)
        return CGPoint(x: o.dx, y: o.dy)
    }

    /// Los efectos con los controles animados puestos al valor que tienen en `t`.
    func fxList(at t: Double) -> [FXInstance]? {
        guard let list = fx else { return nil }
        guard let a = anim, a.hasFX else { return list }
        let u = t - fadeStart
        return list.map { inst in
            var i = inst
            let defKeys = FXLibrary.def(inst.kind)?.params.map(\.key) ?? []
            for key in Set(inst.values.keys).union(defKeys).union([FXLibrary.amountKey]) {
                if let v = a.value(ClipAnim.fxKey(inst.id, key), at: u) { i.values[key] = v }
            }
            return i
        }
    }

    /// How far the transition that brings this clip in has got, from 0 to 1. The transitions that come in
    /// by fading up have no picture of their own: they fade with the layer's opacity.
    func transition(at t: Double) -> Double? {
        guard let r = reveal, !r.kind.fadesByOpacity, t < r.end else { return nil }
        return r.progress(t)
    }

    /// True when this layer is 100% opaque and covers every pixel of `canvas` at time `t`,
    /// allowing the compositor to skip decoding and rendering all layers underneath it.
    func occludesCanvas(at t: Double, opacity: Double) -> Bool {
        guard fillsCanvas, !motionBlur, opacity >= 0.999, blend == nil, mask == nil, vectorMasks == nil, greenScreen == nil, dropShadow == nil, transition(at: t) == nil,
              abs(rotation(at: t)) < 1e-6 else {
            return false
        }
        if let tf = framing(at: t) {
            guard tf.scale >= 1 - 1e-4 else { return false }
            let margin = (tf.scale - 1) / 2
            guard abs(tf.x) <= margin + 1e-4, abs(tf.y) <= margin + 1e-4 else { return false }
        }
        return true
    }
}

/// A single instruction spans the whole timeline; the compositor resolves what is visible per frame.
final class TimelineInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    /// Bottom-most first.
    let layers: [RenderLayer]

    /// The sequence is laid out at this size, and the output is the window at `offset` within it
    /// (the same as the output, unless exporting to a different shape).
    let canvas: CGSize
    let offset: CGPoint
    /// Captions, drawn over everything in the output's own frame.
    let captions: [CaptionLayer]
    /// Video drawn bigger than its own pixels is enlarged with the upscaler (on export), not just stretched.
    let upscale: Bool
    /// An HDR project: put together in HDR (HLG, Rec.2020), SDR at standard white within it.
    let hdr: Bool
    /// MOGA: la cámara de la composición (el 3D), ya en las unidades del lienzo. Nil: no hay cámara y las capas son 2D.
    let camera3D: Camera3DData?
    /// MOGA: la luz 3D, también en las unidades del lienzo.
    let light3D: Light3DData?
    /// MOGA: capas animables de cámara 3D en la línea de tiempo (estilo After Effects), ordenadas de arriba hacia abajo.
    let cameraLayers: [Clip]
    /// MOGA: capas animables de luz 3D en la línea de tiempo (estilo After Effects), ordenadas de arriba hacia abajo.
    let lightLayers: [Clip]
    /// MOGA: cuánto smaller es el lienzo que el proyecto (el visor y la exportación renderizan más pequeño).
    let unitScale: Double
    /// MOGA: exportar con fondo transparente (ProRes 4444, HEVC con Alpha, WebM Alpha, PNG sequence).
    let transparentBackground: Bool
    /// MOGA: cómo se muestrea el desenfoque de movimiento (nil: el maestro está apagado).
    let motionBlur: MotionBlurPlan?
    /// MOGA: la caché de cuadros del visor (nil al exportar y en las precomposiciones).
    let frameCache: FrameCache?

    init(timeRange: CMTimeRange, layers: [RenderLayer], trackIDs: [CMPersistentTrackID], canvas: CGSize, offset: CGPoint = .zero,
         captions: [CaptionLayer] = [], upscale: Bool = false, hdr: Bool = false, camera3D: Camera3DData? = nil,
         unitScale: Double = 1, light3D: Light3DData? = nil, cameraLayers: [Clip] = [], lightLayers: [Clip] = [],
         transparentBackground: Bool = false, motionBlur: MotionBlurPlan? = nil, frameCache: FrameCache? = nil) {
        self.frameCache = frameCache
        self.motionBlur = motionBlur
        self.upscale = upscale
        self.hdr = hdr
        self.camera3D = camera3D
        self.light3D = light3D
        self.cameraLayers = cameraLayers
        self.lightLayers = lightLayers
        self.unitScale = unitScale
        self.transparentBackground = transparentBackground
        self.timeRange = timeRange
        self.canvas = canvas
        self.offset = offset
        self.layers = layers
        self.captions = captions
        self.requiredSourceTrackIDs = trackIDs.map { NSNumber(value: $0) }
    }

    /// Transforma un punto 3D (px del lienzo) por la matriz del mundo de una capa padre (`parentID`).
    private func transformPoint(_ pt: (Double, Double, Double), byParent parentID: UUID, at t: Double) -> (Double, Double, Double) {
        guard let parent = layers.first(where: { $0.clipID == parentID }) else { return pt }
        let cx = Double(canvas.width / 2), cy = Double(canvas.height / 2)
        let tf = parent.framing(at: t) ?? ClipTransform()
        var l3d = parent.layer3DResolved(at: t) ?? Layer3D(is3D: true)
        l3d.posZ *= unitScale
        l3d.anchorZ *= unitScale
        let turn = parent.rotation(at: t)
        let mat = Transform3D.worldMatrix(ancestors: parent.ancestors, layer3D: l3d, tf: tf, turn: turn,
                                          at: t, halfW: cx, halfH: cy, flat: false)
        let x = mat[0, 0] * pt.0 + mat[1, 0] * pt.1 + mat[2, 0] * pt.2 + mat[3, 0]
        let y = mat[0, 1] * pt.0 + mat[1, 1] * pt.1 + mat[2, 1] * pt.2 + mat[3, 1]
        let z = mat[0, 2] * pt.0 + mat[1, 2] * pt.1 + mat[2, 2] * pt.2 + mat[3, 2]
        return (x, y, z)
    }

    /// Devuelve la cámara 3D activa en `t`: primero la capa `.camera` más alta que cubra `t`, y si no hay, la cámara global del proyecto.
    /// Si la cámara está emparentada (`parentID`), hereda la transformación 3D del padre (estilo After Effects).
    func activeCamera(at t: Double) -> Camera3DData? {
        for clip in cameraLayers where t >= clip.start - 1e-4 && t <= clip.end + 1e-4 {
            if var cam = clip.resolvedCamera(at: t, unitScale: unitScale) {
                if let pid = cam.parentID {
                    let wp = transformPoint((cam.posX, cam.posY, cam.posZ), byParent: pid, at: t)
                    cam.posX = wp.0; cam.posY = wp.1; cam.posZ = wp.2
                    if cam.effectiveTwoNode {
                        let wpoi = transformPoint((cam.poiX, cam.poiY, cam.poiZ), byParent: pid, at: t)
                        cam.poiX = wpoi.0; cam.poiY = wpoi.1; cam.poiZ = wpoi.2
                    }
                }
                return cam
            }
        }
        return camera3D
    }

    /// Devuelve TODAS las luces 3D activas en `t` (estilo After Effects: Key + Fill + Rim + Ambient simultáneas).
    /// Si una luz está emparentada (`parentID`), hereda la transformación 3D del padre.
    func activeLights(at t: Double) -> [Light3DData] {
        var out: [Light3DData] = []
        for clip in lightLayers where t >= clip.start - 1e-4 && t <= clip.end + 1e-4 {
            if var luz = clip.resolvedLight(at: t, unitScale: unitScale) {
                if let pid = luz.parentID {
                    let wp = transformPoint((luz.posX, luz.posY, luz.posZ), byParent: pid, at: t)
                    luz.posX = wp.0; luz.posY = wp.1; luz.posZ = wp.2
                    if luz.effectiveKind == .spot || luz.effectiveKind == .directional {
                        let tgt = luz.effectiveTarget
                        let wt = transformPoint((tgt.x, tgt.y, tgt.z), byParent: pid, at: t)
                        luz.targetX = wt.0; luz.targetY = wt.1; luz.targetZ = wt.2
                    }
                }
                out.append(luz)
            }
        }
        if out.isEmpty, let global = light3D, global.enabled {
            out.append(global)
        }
        return out
    }
}

/// Cuenta las peticiones que llegan al compositor y cuánto tardan, para saber desde «Viewer stalled» si el
/// visor se queda sin cuadros porque el compositor no recibe trabajo o porque lo recibe y tarda.
final class CompositorStats: @unchecked Sendable {
    static let shared = CompositorStats()
    private let lock = NSLock()
    private var arrived = 0
    private var finished = 0
    private var incomplete = 0
    private var cached = 0
    private var slowest = 0.0
    private var lastFinish = 0.0

    func arrive() {
        lock.lock(); arrived += 1; lock.unlock()
    }

    func finish(took: Double, complete: Bool, fromCache: Bool) {
        lock.lock()
        finished += 1
        if !complete { incomplete += 1 }
        if fromCache { cached += 1 }
        slowest = max(slowest, took)
        lastFinish = CACurrentMediaTime()
        lock.unlock()
    }

    var summary: String {
        lock.lock(); defer { lock.unlock() }
        let idle = lastFinish > 0 ? Int((CACurrentMediaTime() - lastFinish) * 1000) : -1
        return "compositor \(arrived)/\(finished) cached \(cached) incomplete \(incomplete) slowest \(Int(slowest * 1000))ms idle \(idle)ms"
    }
}

class TimelineCompositor: NSObject, AVVideoCompositing {
    /// HDR projects: colour-managed, in linear Rec.2020 at half float, so HDR and SDR (at standard white, as
    /// BT.2408 places it) go together and come out as HLG. SDR projects use `context`, untouched.
    static let hdrContext: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }()
    static let hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!
    static let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static let context: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }()

    private let queue = DispatchQueue(label: "mogavideoedit.compositor", qos: .userInteractive)
    private let lock = NSLock()
    private var generation = 0

    // Take frames in the decoder's own YUV formats (8- and 10-bit), so a 4K frame isn't converted to
    // RGB on the way in; Core Image converts on the GPU as part of compositing.
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: [
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_32BGRA,
            ],
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable](),
        ]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable](),
        ]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func cancelAllPendingVideoCompositionRequests() {
        lock.lock()
        generation += 1
        lock.unlock()
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        CompositorStats.shared.arrive()
        lock.lock()
        let gen = generation
        lock.unlock()
        queue.async { [weak self] in
            let began = CACurrentMediaTime()
            var complete = true
            var fromCache = false
            defer {
                CompositorStats.shared.finish(took: CACurrentMediaTime() - began, complete: complete, fromCache: fromCache)
            }
            guard let self else { return }
            self.lock.lock()
            let stale = gen != self.generation
            self.lock.unlock()
            if stale {
                request.finishCancelledRequest()
                return
            }
            guard let instruction = request.videoCompositionInstruction as? TimelineInstruction else {
                request.finish(with: NSError(domain: "MogaVideoEdit", code: 1))
                return
            }
            // MOGA: un cuadro ya compuesto sale de la caché. Mirando la escena 3D desde otra vista no se usa:
            // esa vista cambia sin que cambie el montaje.
            let cache = Viewport3DState.shared.snapshot().view == .active ? instruction.frameCache : nil
            let index = cache?.index(at: request.compositionTime.seconds) ?? 0
            if let ready = cache?.frame(index) {
                fromCache = true
                request.finish(withComposedVideoFrame: ready)
                return
            }
            guard var output = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "MogaVideoEdit", code: 1))
                return
            }
            let image = Self.compose(instruction, request: request, complete: &complete)
            let size = request.renderContext.size
            // Un cuadro al que le falta una imagen no se guarda.
            var keep = false
            if cache != nil, complete, let own = FrameCache.buffer(like: output) {
                output = own
                keep = true
            }
            Self.render(image, to: output, size: size, hdr: instruction.hdr)
            if keep { cache?.store(output, at: index) }
            request.finish(withComposedVideoFrame: output)
        }
    }

    /// Draws a composed frame into `output` and tags it: Rec.709, or in an HDR project HLG in Rec.2020. Saying so
    /// stops the encoder or display from "converting" a frame again because it inherited a source's tags.
    static func render(_ image: CIImage, to output: CVPixelBuffer, size: CGSize, hdr: Bool) {
        let bounds = CGRect(origin: .zero, size: size)
        if hdr {
            hdrContext.render(image, to: output, bounds: bounds, colorSpace: hlg)
        } else {
            context.render(image, to: output, bounds: bounds, colorSpace: nil)
        }
        tag(output, hdr: hdr)
    }

    static func tag(_ buffer: CVPixelBuffer, hdr: Bool) {
        CVBufferRemoveAllAttachments(buffer)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                              hdr ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                              hdr ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                              hdr ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    private static func compose(_ instruction: TimelineInstruction, request: AVAsynchronousVideoCompositionRequest,
                                complete: inout Bool) -> CIImage {
        let t = request.compositionTime.seconds + 1e-4
        // HDR: the frame's values as they are; what they mean (HLG or Rec.709) is said per layer below.
        let raw: [CIImageOption: Any]? = instruction.hdr ? [.colorSpace: NSNull()] : nil
        var missing = false
        defer { if missing { complete = false } }
        return compose(instruction, at: t, output: request.renderContext.size) { _, layer in
            let buffer: CVPixelBuffer?
            switch layer.source {
            case .track(let id, _): buffer = request.sourceFrame(byTrackID: id)
            case .reversed(let frames, _, let limit, let clock, let length): buffer = frames.frame(before: length - clock.source(at: t - 1e-4), limit: limit)
            case .decoded(let frames, _, let limit, let clock): buffer = frames.frame(at: clock.source(at: t - 1e-4), limit: limit)
            default: buffer = nil
            }
            if buffer == nil { missing = true }
            return buffer.map { CIImage(cvPixelBuffer: $0, options: raw) }
        }
    }

    /// The frame at timeline time `t`: every layer showing then, bottom first. `picture` gives a video
    /// layer's own frame, as it comes from the file (the player's decoded frame, or a scrub frame).
    /// MOGA: la des-proyeccion del plano Z=0 a traves de la camara: ese plano se ve como una semejanza (una
    /// escala y un giro alrededor del eje de la camara), asi que se deshace con una transformacion afin.
    /// MOGA: la capa recortada por su mate (como en `matte_composite.frag` de Deathcore): el mate
    /// aporta su alfa o su luminancia, y la capa sale con esa cobertura. El mate va premultiplicado,
    /// asi que su alfa es su alfa y su luminancia es la de sus pixeles.
    static func applyMatte(_ image: CIImage, _ mate: CIImage, mode: MatteMode) -> CIImage {
        // La mascara es un blanco premultiplicado con alfa = la cobertura: al multiplicar, la capa
        // sale con ese alfa (su color y su transparencia).
        let mask: CIImage
        switch mode {
        case .luma:
            let w = CIVector(x: 0.2126, y: 0.587, z: 0.114, w: 0)
            mask = mate.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": w, "inputGVector": w, "inputBVector": w, "inputAVector": w,
            ])
        case .lumaInverted:
            let w = CIVector(x: -0.2126, y: -0.587, z: -0.114, w: 0)
            mask = mate.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": w, "inputGVector": w, "inputBVector": w, "inputAVector": w,
                "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
        case .alphaInverted:
            mask = mate.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
        default:
            mask = mate.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }
        let acotada = mask.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
        return image.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: acotada])
    }

    static func unproject(_ image: CIImage, cam: Camera3DData, canvas: CGSize) -> CIImage {
        let hh = max(1, canvas.height / 2)
        let fov = min(max(cam.fov, 5), 160)
        let d = hh / tan(fov * 0.5 * Double.pi / 180)
        let c = cam.camera()
        // La direccion en la que mira la camara (hacia el origen) y la distancia al plano Z=0.
        let mira = (-c.x, -c.y, -c.z)
        let largo = (mira.0 * mira.0 + mira.1 * mira.1 + mira.2 * mira.2).squareRoot()
        guard largo > 1e-6 else { return image }
        // La escala con la que se ve ese plano: la distancia focal sobre la distancia a la camara.
        let k = largo / d
        // El giro de la camara alrededor del lienzo (su eje mira al origen, que es el centro del cuadro).
        let giro = atan2(0.0, -1.0) - atan2(mira.1, mira.0)
        let centro = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        var m = CGAffineTransform(translationX: -centro.x, y: -centro.y)
        m = m.concatenating(CGAffineTransform(rotationAngle: giro))
        m = m.concatenating(CGAffineTransform(scaleX: k, y: k))
        m = m.concatenating(CGAffineTransform(translationX: centro.x, y: centro.y))
        return image.transformed(by: m)
    }

    /// MOGA: la media de las muestras del obturador (en premultiplicado, así que el borde sale semitransparente).
    /// `of` es el número total de muestras: las que no dibujan nada cuentan como transparentes.
    static func average(_ images: [CIImage], of total: Int) -> CIImage {
        let w = 1.0 / Double(max(total, 1))
        var sum: CIImage?
        for image in images {
            let part = image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: w)])
            sum = sum.map { part.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? part
        }
        return sum ?? CIImage.empty()
    }

    /// MOGA: todo lo que mueve a la capa en `gt`. Si es igual en todas las muestras, la capa está quieta.
    /// La imagen de dentro del vídeo, los fundidos, el color y los efectos no cuentan: no son movimiento de la capa.
    private static func motionState(_ layer: RenderLayer, at gt: Double, instruction: TimelineInstruction, canvas: CGSize) -> [AnyHashable] {
        let l3d = layer.layer3DResolved(at: gt)
        var state: [AnyHashable] = [layer.framing(at: gt), layer.rotation(at: gt), l3d]
        if l3d != nil { state.append(instruction.activeCamera(at: gt)) }
        if !layer.ancestors.isEmpty {
            let m = Transform3D.worldMatrix(ancestors: layer.ancestors, layer3D: l3d ?? layer.layer3D,
                                            tf: layer.framing(at: gt) ?? ClipTransform(), turn: layer.rotation(at: gt),
                                            at: gt, halfW: canvas.width / 2, halfH: canvas.height / 2, flat: l3d == nil)
            for column in 0..<4 { for row in 0..<3 { state.append(m[column, row]) } }
        }
        if let a = layer.anim {
            let u = gt - layer.fadeStart
            for key in a.tracks.keys.sorted() where key.lowercased().contains("mask") { state.append(a.value(key, at: u)) }
        }
        if layer.vectorMasks != nil { let o = layer.trackOffset(at: gt); state.append(o.x); state.append(o.y) }
        if let plan = layer.textAnim {
            for i in plan.pieces.indices { state.append(plan.spec.amount(piece: i, of: plan.pieces.count, at: gt - plan.start, length: plan.length)) }
        }
        return state
    }

    /// MOGA: cuántos píxeles del lienzo recorre, como mucho, el borde de la capa mientras el obturador está
    /// abierto. Es una estimación (sirve para elegir muestras en el visor); infinito cuando no se sabe medir.
    private static func travel(_ layer: RenderLayer, over shutter: [Double], instruction: TimelineInstruction, canvas: CGSize) -> Double {
        // Texto animado por piezas y cámara 3D: no se estiman, van con todas las muestras.
        if layer.textAnim != nil || (layer.layer3D != nil && instruction.activeCamera(at: shutter[0]) != nil) { return .infinity }
        let w = Double(canvas.width), h = Double(canvas.height)
        let corners = [(-w / 2, -h / 2), (w / 2, -h / 2), (-w / 2, h / 2), (w / 2, h / 2)]
        func placed(_ gt: Double) -> [(Double, Double)] {
            let tf = layer.framing(at: gt) ?? ClipTransform()
            let turn = layer.rotation(at: gt)
            if !layer.ancestors.isEmpty {
                let m = Transform3D.worldMatrix(ancestors: layer.ancestors, layer3D: layer.layer3D, tf: tf, turn: turn,
                                                at: gt, halfW: w / 2, halfH: h / 2, flat: true)
                return corners.map { (m[0, 0] * $0.0 + m[1, 0] * $0.1 + m[3, 0], m[0, 1] * $0.0 + m[1, 1] * $0.1 + m[3, 1]) }
            }
            let a = turn * .pi / 180
            let ox = tf.pivotX * w, oy = tf.pivotY * h
            return corners.map { c in
                let dx = c.0 - ox, dy = c.1 - oy
                return (tf.scale * (dx * cos(a) - dy * sin(a)) + ox + tf.x * w, tf.scale * (dx * sin(a) + dy * cos(a)) + oy + tf.y * h)
            }
        }
        // Lo que cambia dentro de las máscaras (trim, offset, expansión…), pasado a píxeles.
        func masks(_ gt: Double) -> [Double] {
            guard let a = layer.anim else { return [] }
            return a.tracks.keys.sorted().filter { $0.lowercased().contains("mask") }.map { key in
                let v = a.value(key, at: gt - layer.fadeStart) ?? 0
                if key.hasSuffix("trimStart") || key.hasSuffix("trimEnd") { return v / 100 * 2 * (w + h) / 2 }
                if key.hasSuffix("trimOffset") || key.hasSuffix("rotation") || key.hasSuffix("wavePhase") { return v / 360 * 2 * (w + h) / 2 }
                if key.hasSuffix("offsetX") { return v * w }
                if key.hasSuffix("offsetY") { return v * h }
                return v * h / 1080
            }
        }
        var corner = Array(repeating: 0.0, count: corners.count)
        var mask = 0.0
        var before = placed(shutter[0]), beforeMask = masks(shutter[0])
        // El principio, el medio y el final del obturador bastan, y siguen un movimiento que va y vuelve.
        for gt in [shutter[shutter.count / 2], shutter[shutter.count - 1]] {
            let now = placed(gt), nowMask = masks(gt)
            for i in corners.indices { corner[i] += hypot(now[i].0 - before[i].0, now[i].1 - before[i].1) }
            mask += zip(nowMask, beforeMask).map { abs($0 - $1) }.max() ?? 0
            before = now; beforeMask = nowMask
        }
        return (corner.max() ?? 0) + mask
    }

    private enum Drawn {
        case item(Model3DRenderer.UnifiedItem)
        case image(CIImage, [Double]?, CIImage?)
    }

    static func compose(_ instruction: TimelineInstruction, at t: Double, output: CGSize,
                        picture: (Int, RenderLayer) -> CIImage?) -> CIImage {
        let size = instruction.canvas
        let frame = CGRect(origin: .zero, size: size)

        // Collect active layers and cull everything beneath the topmost full-frame opaque layer so covered
        // B-roll or lower tracks never waste decode/scale/grade GPU work.
        var active: [(index: Int, layer: RenderLayer, opacity: Double)] = []
        for (index, layer) in instruction.layers.enumerated() where t >= layer.start && t < layer.end {
            let opacity = layer.opacity(at: t)
            if opacity <= 0.001 { continue }
            active.append((index, layer, opacity))
        }
        var startAt = 0
        for i in stride(from: active.count - 1, through: 0, by: -1) {
            let item = active[i]
            if item.layer.occludesCanvas(at: t, opacity: item.opacity) {
                startAt = i
                break
            }
        }
        // MOGA: si hay mates o capas 3D activas, no descartar lo de debajo para que el Z-buffer 3D unificado vea toda la escena.
        let activeCamGlobal = instruction.activeCamera(at: t)
        let activeLightsGlobal = instruction.activeLights(at: t)
        let viewportSnap: Viewport3DState.Snapshot? = instruction.upscale ? nil : Viewport3DState.shared.snapshot()
        let inspecting3D = (viewportSnap?.view ?? .active) != .active
        if active.contains(where: { $0.layer.isMatte || $0.layer.layer3D != nil }) || inspecting3D { startAt = 0 }

        var out: CIImage?
        // MOGA: las imagenes de los mates, por clip.
        var matteImages: [UUID: CIImage] = [:]
        // MOGA: 3D Binning unificado (After Effects Advanced 3D): las capas 3D contiguas comparten un único Z-buffer Metal y sombras reales.
        // Cada elemento lleva una versión, o una por muestra del obturador si la capa se mueve con desenfoque.
        var unifiedBin: [[Model3DRenderer.UnifiedItem]] = []
        let shutter: [Double] = instruction.motionBlur?.times(at: t) ?? []
        // Todas las capas del grupo 3D se muestrean en los mismos instantes.
        let sceneShutter: [Double] = instruction.motionBlur.map { $0.times(at: t, count: $0.sceneSamples) } ?? []
        func flushUnified3D() {
            guard !unifiedBin.isEmpty else { return }
            let bin = unifiedBin
            unifiedBin.removeAll(keepingCapacity: true)
            let samples = bin.map(\.count).max() ?? 1
            let frames: [CIImage] = (0..<samples).compactMap { k in
                // La cámara también se muestrea cuando alguna capa del grupo se está desenfocando.
                Model3DRenderer.shared.renderUnifiedScene(
                    items: bin.map { $0.count > k ? $0[k] : $0[0] }, size: size, context: context,
                    camera: samples > 1 ? instruction.activeCamera(at: sceneShutter[k]) : activeCamGlobal, lights: activeLightsGlobal,
                    viewportOverride: viewportSnap, unitScale: instruction.unitScale
                )
            }
            if !frames.isEmpty {
                let rendered = samples > 1 ? Self.average(frames, of: samples) : frames[0]
                if let base = out {
                    out = rendered.composited(over: base)
                } else {
                    let bg = CIImage(color: instruction.transparentBackground ? .clear : .black).cropped(to: frame)
                    out = rendered.composited(over: bg)
                }
            }
        }

        for i in startAt..<active.count {
            let index = active[i].index
            let layer = active[i].layer
            let opacity = active[i].opacity
            let isReal3DLayer: Bool = { if case .model3D = layer.source { return true }; return false }()
            let resolvedL3D = layer.layer3DResolved(at: t)
            let joinsUnified3D = !layer.isMatte && layer.matteClipID == nil && layer.blend == nil
                && (isReal3DLayer || (resolvedL3D != nil && (activeCamGlobal?.enabled == true || inspecting3D)))

            if !joinsUnified3D {
                // Una capa 2D o con modo de fusión cierra el bin 3D actual (regla exacta de 3D Binning de After Effects).
                flushUnified3D()
            }

            // MOGA: desenfoque de movimiento: si la capa lo pide y de verdad se mueve, se dibuja una vez por muestra
            // del obturador. El fotograma del archivo, la opacidad y los efectos se quedan en `t`.
            var times = [t]
            if layer.motionBlur, !shutter.isEmpty {
                let first = Self.motionState(layer, at: shutter[0], instruction: instruction, canvas: size)
                if shutter.dropFirst().contains(where: { Self.motionState(layer, at: $0, instruction: instruction, canvas: size) != first }) {
                    if joinsUnified3D {
                        times = sceneShutter
                    } else if let plan = instruction.motionBlur, plan.preview {
                        let travel = Self.travel(layer, over: shutter, instruction: instruction, canvas: size)
                        times = plan.times(at: t, count: plan.previewSamples(pixels: travel))
                    } else {
                        times = shutter
                    }
                }
            }
            var still: CIImage?
            func draw(_ gt: Double) -> Drawn? {
                let camera = times.count > 1 ? instruction.activeCamera(at: gt) : activeCamGlobal
                // Modelos 3D y Texto Extruido 3D entran directamente al bin unificado sin pasar por 2D.
                if joinsUnified3D, case .model3D(let url) = layer.source {
                    let tf = layer.framing(at: gt) ?? ClipTransform()
                    let l3d = layer.layer3DResolved(at: gt) ?? Layer3D(is3D: true)
                    let turn = layer.rotation(at: gt)
                    return .item(.model3D(
                        url: url, posX: tf.x, posY: tf.y, posZ: l3d.posZ * instruction.unitScale,
                        scale: tf.scale, rotX: l3d.rotX, rotY: l3d.rotY, rotZ: l3d.rotZ + turn,
                        time: max(0, t - layer.fadeStart), opacity: opacity, material: l3d
                    ))
                }
                if joinsUnified3D, let style = layer.textStyle, var l3d = layer.layer3DResolved(at: gt), l3d.effectiveExtrusionDepth > 0.5 {
                    let cx = size.width / 2, cy = size.height / 2
                    let tf = layer.framing(at: gt) ?? ClipTransform()
                    let turn = layer.rotation(at: gt)
                    l3d.posZ *= instruction.unitScale
                    l3d.anchorZ *= instruction.unitScale
                    let model = Transform3D.worldMatrix(ancestors: layer.ancestors, layer3D: l3d, tf: tf, turn: turn,
                                                        at: gt, halfW: cx, halfH: cy, flat: false)
                    return .item(.extrudedText(
                        style: style, depth: l3d.effectiveExtrusionDepth * instruction.unitScale,
                        worldMatrix: model, opacity: opacity, material: l3d
                    ))
                }

                var image: CIImage
                if let ready = still {
                    image = ready
                } else {
                switch layer.source {
                case .track(_, let orientation), .reversed(_, let orientation, _, _, _), .decoded(_, let orientation, _, _):
                    guard var src = picture(index, layer) else { return nil }
                    if orientation != .up { src = src.oriented(orientation) }
                    let e = src.extent
                    guard e.width > 0, e.height > 0 else { return nil }
                    let s = min(size.width / e.width, size.height / e.height)
                    if instruction.upscale, s > 1.01,
                       let up = Upscaler.shared.upscale(src.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)),
                                                        to: CGSize(width: e.width * s, height: e.height * s), slot: index, context: context) {
                        // Enlarged with detail rebuilt, then centred as the plain fit would be.
                        let u = up.extent
                        image = up.transformed(by: CGAffineTransform(translationX: (size.width - u.width) / 2 - u.minX,
                                                                     y: (size.height - u.height) / 2 - u.minY))
                    } else {
                        let tx = (size.width - e.width * s) / 2 - e.minX * s
                        let ty = (size.height - e.height * s) / 2 - e.minY * s
                        image = src.transformed(by: CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: tx, ty: ty))
                    }
                    // After scaling, so a 4K source is converted at the output's size.
                    image = layer.color.toRec709(image)
                    // HDR: HDR clips are HLG (PQ arrives as HLG); SDR and Log (Rec.709 by now) go in at standard white.
                    if instruction.hdr { image = image.matchedToWorkingSpace(from: layer.color.isHDR ? hlg : rec709) ?? image }
                case .image(let img):
                    image = layer.textAnim?.image(at: gt) ?? img
                case .color(let color):
                    if let pp = layer.particles {
                        // Sin partículas vivas no hay nada que dibujar en este instante.
                        guard let img = pp.image(at: t) else { return nil }
                        image = img
                        break
                    }
                    // HDR: a solid's colour is SDR (sRGB), at standard white at most.
                    let c = instruction.hdr ? CIColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha, colorSpace: sRGB) ?? color : color
                    image = CIImage(color: c).cropped(to: frame)
                case .precomp(let subInst):
                    image = Self.compose(subInst, at: t, output: size) { _, subLayer in
                        picture(index, subLayer)
                    }
                case .model3D(let url):
                    let tf = layer.framing(at: gt) ?? ClipTransform()
                    let l3d = layer.layer3DResolved(at: gt) ?? Layer3D(is3D: true)
                    let turn = layer.rotation(at: gt)
                    let params = Model3DRenderer.RenderParams(
                        posX: tf.x,
                        posY: tf.y,
                        posZ: l3d.posZ * instruction.unitScale,
                        scale: tf.scale,
                        rotX: l3d.rotX,
                        rotY: l3d.rotY,
                        rotZ: l3d.rotZ + turn,
                        time: max(0, t - layer.fadeStart),
                        camera: instruction.activeCamera(at: gt),
                        lights: instruction.activeLights(at: t)
                    )
                    guard let rendered = Model3DRenderer.shared.render(url: url, size: size, params: params) else { return nil }
                    image = rendered
                }
                    // Lo que no depende del movimiento se prepara una vez para todas las muestras.
                    switch layer.source {
                    case .track, .reversed, .decoded, .precomp, .color: still = image
                    case .image, .model3D: break
                    }
                }
                // Green screen, then the mask, on the clip's own picture (before Transform, so the mask goes with it).
                if var key = layer.greenScreen {
                    if let a = layer.anim {
                        let u = t - layer.fadeStart
                        if let v = a.value("key.threshold", at: u) { key.threshold = min(max(v, 0), 100) }
                        if let v = a.value("key.feather", at: u) { key.feather = min(max(v, 0), 100) }
                    }
                    image = ClipEffects.key(image, key)
                }
                if var mask = layer.mask {
                    if let a = layer.anim {
                        let u = gt - layer.fadeStart
                        if let v = a.value("mask.corners", at: u) { mask.corners = min(max(v, 0), 100) }
                        if let v = a.value("mask.feather", at: u) ?? a.value(.maskFeather, at: u) { mask.feather = max(0, v) }
                        if let v = a.value("mask.shadow", at: u) { mask.shadow = min(max(v, 0), 100) }
                        if let v = a.value("mask.rotation", at: u) { mask.rotation = v }
                    }
                    image = ClipEffects.mask(image, mask, canvas: size)
                }
                // MOGA: las máscaras vectoriales, también sobre el dibujo propio del clip (antes de Transform),
                // evaluando sus parámetros animables (feather, expansion, opacity, offsetX, offsetY) si tienen keyframes.
                if var masks = layer.vectorMasks {
                    if let a = layer.anim {
                        let u = gt - layer.fadeStart
                        let f = a.value(.maskFeather, at: u)
                        let e = a.value(.maskExpansion, at: u)
                        let o = a.value(.maskOpacity, at: u)
                        for idx in masks.indices {
                            if let v = a.value("vmask.\(idx).feather", at: u) ?? f { masks[idx].feather = max(0, v) }
                            if let v = a.value("vmask.\(idx).expansion", at: u) ?? e { masks[idx].expansion = v }
                            if let v = a.value("vmask.\(idx).opacity", at: u) ?? o { masks[idx].opacity = min(max(v, 0), 1) }
                            if let v = a.value("vmask.\(idx).offsetX", at: u) { masks[idx].offsetX = v }
                            if let v = a.value("vmask.\(idx).offsetY", at: u) { masks[idx].offsetY = v }
                            if let v = a.value("vmask.\(idx).strokeWidth", at: u) { masks[idx].strokeWidth = max(0, v) }
                            if let v = a.value("vmask.\(idx).strokeOpacity", at: u) { masks[idx].strokeOpacity = min(max(v, 0), 1) }
                            if let v = a.value("vmask.\(idx).dashOffset", at: u) { masks[idx].dashOffset = v }
                            if let v = a.value("vmask.\(idx).trimStart", at: u) { masks[idx].trimStart = min(max(v, 0), 100) }
                            if let v = a.value("vmask.\(idx).trimEnd", at: u) { masks[idx].trimEnd = min(max(v, 0), 100) }
                            if let v = a.value("vmask.\(idx).trimOffset", at: u) { masks[idx].trimOffset = v }
                            if let v = a.value("vmask.\(idx).wavePhase", at: u) { masks[idx].wavePhase = v }
                        }
                    }
                    // MOGA: la mascara que persigue al punto se mueve con el.
                    image = VectorMaskRenderer.apply(image, masks, canvas: size, track: layer.trackOffset(at: gt))
                }
                // MOGA: efectos espaciales sobre la imagen propia del clip, antes de Transform (viajan con él).
                if var fx = layer.stylize {
                    if let a = layer.anim {
                        let u = t - layer.fadeStart
                        if let v = a.value("stylize.vignette", at: u) { fx.vignette = min(max(v, 0), 100) }
                        if let v = a.value("stylize.grain", at: u) { fx.grain = min(max(v, 0), 100) }
                        if let v = a.value("stylize.aberration", at: u) { fx.aberration = min(max(v, 0), 100) }
                        if let v = a.value("stylize.pixelate", at: u) { fx.pixelate = min(max(v, 0), 100) }
                        if let v = a.value("stylize.glitch", at: u) { fx.glitch = min(max(v, 0), 100) }
                    }
                    if !fx.isNeutral { image = StylizeEffects.apply(image, fx, time: t) }
                }
                if let list = layer.fxList(at: t) { image = FXLibrary.apply(list, to: image, time: t) }
                // MOGA: la transición que trae este clip (el juego de Deathcore): el clip entra por una forma,
                // se mueve o se deforma, por encima del que sale.
                if let r = layer.reveal, let w = layer.transition(at: t) {
                    image = TransitionFX.apply(image, kind: r.kind, progress: w, canvas: size)
                }
                let isReal3D: Bool = { if case .model3D = layer.source { return true }; return false }()
                let turn = layer.rotation(at: gt)
                // MOGA: la homografia de la capa 3D (si la hay) y su imagen plana, para poder mezclarla
                // con lo de abajo en el espacio de la camara (como en After Effects).
                var homografia3D: [Double]?
                var plano3D: CIImage?
                let activeCam = camera
                let activeLights = activeLightsGlobal
                if joinsUnified3D, var l3d = layer.layer3DResolved(at: gt) {
                    // Plano 3D unificado: entra al mismo Z-buffer y rig de luces/sombras que los modelos 3D.
                    let cx = size.width / 2, cy = size.height / 2
                    let tf = layer.framing(at: gt) ?? ClipTransform()
                    l3d.posZ *= instruction.unitScale
                    l3d.anchorZ *= instruction.unitScale
                    let model = Transform3D.worldMatrix(ancestors: layer.ancestors, layer3D: l3d, tf: tf, turn: turn,
                                                        at: gt, halfW: cx, halfH: cy, flat: false)
                    // MOGA 3D Extrude for shapes and logos: the layer's own picture is the front face, its outline the sides.
                    if l3d.effectiveExtrusionDepth > 0.5, case .image(let raw) = layer.source, layer.textStyle == nil,
                       let sil = Silhouette.of(raw, context: context) {
                        return .item(.extrudedImage(image: image.cropped(to: frame), outline: sil.path, side: sil.side,
                                                    depth: l3d.effectiveExtrusionDepth * instruction.unitScale,
                                                    worldMatrix: model, opacity: opacity, material: l3d))
                    }
                    return .item(.plane(image: image.cropped(to: frame), worldMatrix: model, opacity: opacity, material: l3d))
                }
                if isReal3D {
                    // El modelo 3D ya se proyectó en Metal con su cámara, luz y transformaciones 3D; sólo aplicamos DoF si la cámara lo pide.
                    if let cam = activeCam, cam.enabled, cam.dofEnabled, let l3d = layer.layer3DResolved(at: gt) {
                        let z = abs(l3d.posZ * instruction.unitScale - cam.posZ)
                        let radius = cam.circleOfConfusion(z: z) / 2
                        if radius > 0.2 {
                            image = image.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                        }
                    }
                } else if let l3d = layer.layer3DResolved(at: gt), let cam = activeCam, cam.enabled {
                    // MOGA: la capa es 3D. Su posición y su escala son las de siempre, pero el giro y la
                    // profundidad se ven a través de la cámara: el compositor la proyecta con una homografía.
                    let cx = size.width / 2, cy = size.height / 2
                    let tf = layer.framing(at: gt) ?? ClipTransform()
                    // Las profundidades vienen en pixeles del proyecto; aqui van en los del lienzo.
                    var l3d = l3d
                    l3d.posZ *= instruction.unitScale
                    l3d.anchorZ *= instruction.unitScale
                    // MOGA: la transformación en el mundo. Con padre, la capa hereda la de su padre (y la
                    // de su abuelo, y la de su bisnieto): su posición, su escala, su giro y su
                    // profundidad se miden en el espacio del padre.
                    let model = Transform3D.worldMatrix(ancestors: layer.ancestors, layer3D: l3d, tf: tf, turn: turn,
                                                        at: gt, halfW: cx, halfH: cy, flat: false)
                    let h = Transform3D.projectModelMatrix3D(model, halfW: cx, halfH: cy, cam: cam)
                    homografia3D = h
                    // El lienzo es el dominio de la proyeccion, asi que la imagen se recorta a el antes.
                    plano3D = image.cropped(to: frame)
                    image = plano3D ?? image
                    image = image.cropped(to: frame)
                    // MOGA: múltiples luces 3D con color RGB, cono Spot y Falloff (lógica After Effects).
                    var diffRGB = (1.0, 1.0, 1.0)
                    var specRGB = (0.0, 0.0, 0.0)
                    if !activeLights.isEmpty {
                        let s = Light3DData.compositeShading(lights: activeLights, model: model, cam: cam, halfH: cy, material: l3d)
                        diffRGB = s.diff
                        specRGB = s.spec
                    }
                    image = ProjectiveWarp.warp(image, with: h, canvas: size, context: context, diffRGB: diffRGB, specRGB: specRGB) ?? image
                    // MOGA: profundidad de campo: la capa se desenfoca segun lo lejos que este del plano enfocado.
                    if cam.dofEnabled {
                        let depth = Transform3D.depth(model, cam: cam)
                        let radius = cam.circleOfConfusion(z: depth) / 2
                        if radius > 0.2 {
                            image = image.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                        }
                    }
                } else if !layer.ancestors.isEmpty {
                    // MOGA: una capa con padre y sin cámara: hereda la transformación de su padre en el
                    // plano (dónde está, cómo se escala y cómo gira), medida en el espacio del padre.
                    let cx = size.width / 2, cy = size.height / 2
                    let tf = layer.framing(at: gt) ?? ClipTransform()
                    let world = Transform3D.worldMatrix(ancestors: layer.ancestors, layer3D: layer.layer3D, tf: tf,
                                                        turn: turn, at: gt, halfW: cx, halfH: cy, flat: true)
                    image = image.transformed(by: Transform3D.flatAffine(world, canvas: size))
                } else if let tf = layer.framing(at: gt) ?? (abs(turn) > 1e-6 ? ClipTransform() : nil) {
                    // Scale about the frame's centre, turn it (MOGA: Rotation), then offset (Core Image's y runs up).
                    let cx = size.width / 2, cy = size.height / 2
                    // MOGA Anchor Point: the pivot sits `pivot` away from the centre; the centre lands where it always did.
                    let px = cx + tf.pivotX * size.width, py = cy - tf.pivotY * size.height
                    let m = CGAffineTransform(translationX: -px, y: -py)
                        .concatenating(CGAffineTransform(scaleX: tf.scale, y: tf.scale))
                        .concatenating(CGAffineTransform(rotationAngle: -turn * .pi / 180))
                        .concatenating(CGAffineTransform(translationX: px + tf.x * size.width, y: py - tf.y * size.height))
                    image = image.transformed(by: m)
                }
                // Grade and Hue/Saturation/Levels: in HDR, convert to HLG once around both cubes instead of twice.
                // MOGA: también evaluamos keyframes animados de Color (exposure, contrast, saturation, temp, tint) en GPU.
                if let a = layer.anim {
                    let u = t - layer.fadeStart
                    if let ev = a.value(.exposure, at: u), abs(ev) > 1e-4 {
                        image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: ev])
                    }
                    let con = a.value(.contrast, at: u)
                    let sat = a.value(.saturation, at: u)
                    if con != nil || sat != nil {
                        image = image.applyingFilter("CIColorControls", parameters: [
                            kCIInputContrastKey: max(0, 1 + (con ?? 0)),
                            kCIInputSaturationKey: max(0, 1 + (sat ?? 0)),
                        ])
                    }
                    let temp = a.value("color.temp", at: u)
                    let tint = a.value("color.tint", at: u)
                    if temp != nil || tint != nil {
                        image = image.applyingFilter("CITemperatureAndTint", parameters: [
                            "inputNeutral": CIVector(x: 6500 + (temp ?? 0) * 40, y: (tint ?? 0) * 2),
                            "inputTargetNeutral": CIVector(x: 6500, y: 0),
                        ])
                    }
                }
                if layer.cube != nil || layer.adjust != nil {
                    let clipBounds = image.extent
                    if instruction.hdr { image = image.matchedFromWorkingSpace(to: hlg) ?? image }
                    if let cube = layer.cube {
                        image = image.applyingFilter("CIColorCube", parameters: [
                            "inputCubeDimension": GradeCube.dimension,
                            "inputCubeData": cube,
                        ])
                    }
                    if let adjust = layer.adjust {
                        image = image.applyingFilter("CIColorCube", parameters: [
                            "inputCubeDimension": ClipEffects.adjustDimension,
                            "inputCubeData": adjust,
                        ])
                    }
                    if instruction.hdr { image = image.matchedToWorkingSpace(from: hlg) ?? image }
                    // Core Image's YUV fast path evaluates CIColorCube at (0,0,0) outside a letterboxed/PiP/wiped
                    // clip's extent and leaves non-zero RGB with alpha 0, which SourceOver then adds onto lower
                    // tracks; `cropped(to:)` is optimized away, whereas CISourceInCompositing enforces zero outside.
                    if !clipBounds.isInfinite, !clipBounds.contains(frame) {
                        image = image.applyingFilter("CISourceInCompositing", parameters: [
                            kCIInputBackgroundImageKey: CIImage(color: .white).cropped(to: clipBounds),
                        ])
                    }
                }
                // Its shadow last, under what's showing of it once it's been placed.
                if var shadow = layer.dropShadow {
                    if let a = layer.anim {
                        let u = t - layer.fadeStart
                        if let v = a.value("shadow.opacity", at: u) { shadow.opacity = min(max(v, 0), 1) }
                        if let v = a.value("shadow.blur", at: u) { shadow.blur = max(0, v) }
                        if let v = a.value("shadow.distance", at: u) { shadow.distance = max(0, v) }
                    }
                    image = ClipEffects.shadow(image, shadow, canvas: size)
                }
                if opacity < 0.999 {
                    image = image.applyingFilter("CIColorMatrix", parameters: [
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity),
                    ])
                }
                return .image(image, homografia3D, plano3D)
            }

            var items: [Model3DRenderer.UnifiedItem] = []
            var pictures: [CIImage] = []
            var homografia3D: [Double]?
            var plano3D: CIImage?
            for gt in times {
                switch draw(gt) {
                case .item(let item): items.append(item)
                case .image(let img, let h, let plano):
                    pictures.append(img)
                    // Con desenfoque, la fusión se hace ya sobre la pantalla (no en el plano de la cámara).
                    if times.count == 1 { homografia3D = h; plano3D = plano }
                case nil: break
                }
            }
            if !items.isEmpty {
                unifiedBin.append(items)
                continue
            }
            guard !pictures.isEmpty else { continue }
            var image = times.count > 1 ? Self.average(pictures, of: times.count) : pictures[0]
            let activeCam = activeCamGlobal
            // MOGA: un mate no se dibuja: su imagen es la máscara de la capa que lo usa (como en
            // `matte_composite.frag` de Deathcore). Va en una pista de detrás, así que ya está
            // dibujado cuando llega aquí.
            if layer.isMatte {
                matteImages[layer.clipID] = image
                continue
            }
            if let mateID = layer.matteClipID, let mate = matteImages[mateID] {
                image = TimelineCompositor.applyMatte(image, mate, mode: layer.matteMode ?? .alpha)
            }
            if let base = out {
                if let f = layer.blend?.filter {
                    if let h = homografia3D, let plano = plano3D, let cam = activeCam {
                        // MOGA: la mezcla en el espacio de la cámara (como en After Effects): la capa se mezcla
                        // con lo de abajo en el espacio plano y el resultado es lo que la cámara proyecta.
                        let basePlano = TimelineCompositor.unproject(base, cam: cam, canvas: size)
                        let mezclado = plano.applyingFilter(f, parameters: [kCIInputBackgroundImageKey: basePlano])
                        out = ProjectiveWarp.warp(mezclado, with: h, canvas: size, context: context) ?? mezclado
                    } else {
                        // MOGA: fusionado con lo de abajo; fuera del clip queda lo de abajo tal cual.
                        let blended = image.applyingFilter(f, parameters: [kCIInputBackgroundImageKey: base]).cropped(to: base.extent)
                        out = blended.composited(over: base)
                    }
                } else {
                    out = image.composited(over: base)
                }
            } else if layer.occludesCanvas(at: t, opacity: opacity) {
                out = image
            } else if instruction.transparentBackground {
                out = image.composited(over: CIImage(color: .clear).cropped(to: frame))
            } else {
                out = image.composited(over: CIImage(color: .black).cropped(to: frame))
            }
        }
        flushUnified3D()
        let emptyBg = CIImage(color: instruction.transparentBackground ? .clear : .black).cropped(to: frame)
        var composed = out ?? emptyBg
        if instruction.offset != .zero || output != size {
            composed = composed.transformed(by: CGAffineTransform(translationX: -instruction.offset.x, y: -instruction.offset.y))
        }
        composed = composed.cropped(to: CGRect(origin: .zero, size: output))
        for caption in instruction.captions where t >= caption.start && t < caption.end {
            if let image = caption.image(output: output) { composed = image.composited(over: composed) }
        }
        return composed.cropped(to: CGRect(origin: .zero, size: output))
    }
}

/// HDR projects' compositor: takes HDR frames as they are (10-bit HLG) and makes half-float HLG frames.
final class HDRTimelineCompositor: TimelineCompositor {
    var supportsHDRSourceFrames: Bool { true }
    var supportsWideColorSourceFrames: Bool { true }

    // 10-bit formats only for what may be HDR (no 8-bit RGB, which would clip it), plus 8-bit YUV for the blank
    // base track. ProRes HDR arrives in 4:2:2.
    override var sourcePixelBufferAttributes: [String: any Sendable]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: [
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelFormatType_64RGBAHalf,
                kCVPixelFormatType_32BGRA,
            ],
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable](),
        ]
    }

    override var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable](),
        ]
    }
}
