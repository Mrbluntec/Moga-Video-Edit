import SwiftUI
import AppKit
import AVFoundation

/// Displays decoded frames straight from the player's video output. The last frame stays up while
/// a new composition is swapped in, so edits never flash black.
final class PreviewSurface: NSView {
    private let model: EditorModel
    private var link: CADisplayLink?
    private var current: CVPixelBuffer?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        // A viewer that has just appeared (full screen, say) starts on the frame already showing.
        if current == nil, let last = model.engine.lastFrame {
            current = last
            show(last)
        }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// Whether a frame has the viewer's shape. A frame made for the sequence's old shape (it went from vertical to
    /// wide, say) would be stretched to fill: it isn't shown, so the viewer is black for that moment instead.
    private func fits(_ buffer: CVPixelBuffer) -> Bool {
        let w = CGFloat(CVPixelBufferGetWidth(buffer)), h = CGFloat(CVPixelBufferGetHeight(buffer))
        guard w > 0, h > 0, bounds.width > 0, bounds.height > 0 else { return true }
        return abs((w / h) / (bounds.width / bounds.height) - 1) < 0.02
    }

    private func show(_ buffer: CVPixelBuffer?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = model.showTransparencyGrid ? NSColor.clear.cgColor : NSColor.black.cgColor
        let surface = buffer.flatMap { fits($0) ? CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() : nil }
        if let buffer, let surface { prepareHDR(buffer, surface) }
        layer?.contents = surface
        CATransaction.commit()
    }

    private static let hlgSpace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!.copyPropertyList()

    /// An HDR project's frame (HLG): shown with the screen's extra brightness above white (EDR), as Photos and
    /// QuickTime show HDR, on any Mac that has some. SDR frames are shown as they always were.
    private func prepareHDR(_ buffer: CVPixelBuffer, _ surface: IOSurface) {
        let hlg = (CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String)
            == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        if layer?.wantsExtendedDynamicRangeContent != hlg { layer?.wantsExtendedDynamicRangeContent = hlg }
        guard hlg, let space = Self.hlgSpace else { return }
        // What the frame's values mean, on the surface the layer shows.
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space)
    }

    // Resized to a new shape: the frame showing is hidden if it no longer fits (the new one follows).
    override func layout() {
        super.layout()
        if let current, !fits(current) { show(nil) }
    }

    @objc private func step(_ sender: CADisplayLink) {
        if let buffer = model.engine.pullFrame() {
            current = buffer
            show(buffer)
        } else if model.engine.isEmpty, current != nil {
            current = nil
            layer?.contents = nil
        }
        model.tick()
    }
}

struct PreviewSurfaceView: NSViewRepresentable {
    let model: EditorModel
    func makeNSView(context: Context) -> PreviewSurface { PreviewSurface(model: model) }
    func updateNSView(_ nsView: PreviewSurface, context: Context) {}
}

struct PreviewView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var source: SourcePreviewState
    @State private var moveStart: (x: Double, y: Double)?
    @State private var moveEditStart: (x: Bool, y: Bool) = (false, false)
    /// Viewer magnification; nil fits the frame to the space available.
    @State private var zoom: Double?

    init(model: EditorModel) {
        self.model = model
        self.source = model.sourcePreview
    }

    /// The one visual clip in the selection, which dragging in the viewer moves.
    private var target: Clip? {
        let visual = model.selection.compactMap { model.project.clip($0) }.filter { $0.kind != .audio }
        return visual.count == 1 ? visual[0] : nil
    }

    private func setTransform(_ id: UUID, _ body: @escaping (inout ClipTransform) -> Void) {
        model.live(autoCommit: false) { p in
            guard let i = p.index(of: id) else { return }
            var t = p.clips[i].transform ?? ClipTransform()
            body(&t)
            p.clips[i].transform = t.isIdentity ? nil : t
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let aspect = model.project.aspect
                let fit = min(geo.size.width, geo.size.height * aspect)
                // 100% is one frame pixel per screen pixel.
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                let w = zoom.map { CGFloat(Double(model.project.width) * $0) / scale } ?? fit
                let h = w / aspect
                let viewer = picture(w: w, h: h).background(MagicAnchor(key: "viewer"))
                if w <= geo.size.width + 0.5 && h <= geo.size.height + 0.5 {
                    viewer.position(x: geo.size.width / 2, y: geo.size.height / 2)
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        viewer.frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    }
                    .scrollIndicators(.visible)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            // El disco no da para reproducir en tiempo real: se dice, y se ofrecen los proxies.
            .overlay(alignment: .bottomLeading) {
                if let slow = model.previewShortfall {
                    PreviewShortfallBanner(model: model, load: slow)
                        .padding(14)
                }
            }

            // The bar takes the whole space under the picture, so its controls sit in the middle of it.
            TransportBar(model: model, clock: model.clock, meters: model.meters, zoom: $zoom)
        }
        .background(model.viewerOnly ? Color.black : Theme.bg)
    }

    @ViewBuilder private func picture(w: CGFloat, h: CGFloat) -> some View {
                let clip = target
                ZStack(alignment: .topLeading) {
                    if model.showTransparencyGrid {
                        TransparencyGridView()
                            .frame(width: w, height: h)
                    }
                    PreviewSurfaceView(model: model)
                        .frame(width: w, height: h)
                        // Square, as the export is, with its faint edge drawn just outside the picture, not over it.
                        .overlay(Rectangle().inset(by: -0.5).stroke(Theme.ink.opacity(0.05), lineWidth: 1))
                    // Nothing on the timeline yet: say how to start, and take a click as "import". Not while
                    // a Media item is hovered: its frame is drawn underneath, by the player, once skimming rests.
                    if model.project.clips.isEmpty, source.current == nil {
                        EmptyViewerPrompt(hasMedia: !model.project.assets.isEmpty) { model.showImportPanel() }
                            .frame(width: w, height: h)
                    }
                    // A library item being hover-scrubbed shows here, labelled so it isn't mistaken for the edit.
                    if let s = source.current {
                        SourceFrame(current: s).frame(width: w, height: h)
                    }
                    // The picked clip's mask, to size, move and turn, while it's stopped.
                    if model.showLayerControls, let c = clip, c.isTransformable, let m = c.mask, m.on, !model.isPlaying, source.current == nil {
                        MaskHandles(model: model, clip: c, mask: m, w: w, h: h)
                    }
                    // MOGA: márgenes de seguridad y guías en el visor (Action/Title Safe, Social Safe, Tercios, Mira).
                    if model.anyViewerGuideActive {
                        SafeMarginsOverlay(
                            w: w, h: h,
                            safeMargins: model.showSafeMargins,
                            socialSafe: model.showSocialSafe,
                            thirds: model.showThirdsGrid,
                            crosshair: model.showCenterCrosshair
                        )
                    }
                    // MOGA: los nodos de las máscaras vectoriales + Pen Tool interactivo para curvas Bézier.
                    if !model.isPlaying, source.current == nil {
                        if let c = clip, c.isTransformable, (model.penToolActive || (model.showLayerControls && !(c.vectorMasks ?? []).isEmpty)) {
                            VectorMaskHandles(model: model, clip: c, masks: c.vectorMasks ?? [], w: w, h: h, penMode: model.penToolActive)
                        } else if model.penToolActive {
                            PenToolEmptyCanvas(model: model, w: w, h: h)
                        }
                    }
                    // MOGA: el objetivo del seguimiento, para llevarlo sobre lo que se quiere seguir.
                    if model.showLayerControls, let c = clip, c.kind == .video, let t = c.track, !model.isPlaying, source.current == nil {
                        TrackTargetHandle(model: model, clip: c, track: t, w: w, h: h)
                    }
                    // MOGA: gizmo interactivo estilo After Effects en el centro de la capa seleccionada:
                    // X (rojo) e Y (verde) en toda capa 2D/texto/objeto; + Z (azul) cuando es capa 3D, modelo 3D, luz o cámara.
                    if model.showLayerControls, let c = clip, !model.isPlaying, source.current == nil, !model.penToolActive,
                       (c.isTransformable || c.kind == .text || c.kind == .light || (c.kind == .camera && model.viewport3DView != .active)) {
                        Axis3DGizmoOverlay(model: model, clip: c, w: w, h: h)
                    }
                    // MOGA: HUD de cámara de inspección 3D cuando no está en Active Camera.
                    if model.viewport3DView != .active {
                        HStack(spacing: 8) {
                            Image(systemName: "cube.transparent.fill").font(.system(size: 10))
                            Text(model.viewport3DView.rawValue)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("· Drag: Orbit · ⌥ Pan · ⌘ Zoom")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.75))
                            Button("Reset") { model.reset3DViewport() }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(hex: 0x22D3EE))
                            Button("Active Cam") { model.viewport3DView = .active }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color(hex: 0x22D3EE).opacity(0.45), lineWidth: 1))
                        .padding(10)
                    }
                }
                .frame(width: w, height: h, alignment: .topLeading)
                .coordinateSpace(name: "viewer")
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("viewer"))
                        .onChanged { v in
                            if model.viewport3DView != .active {
                                let last = moveStart ?? (0, 0)
                                let curX = Double(v.translation.width)
                                let curY = Double(v.translation.height)
                                let dx = curX - last.x
                                let dy = curY - last.y
                                moveStart = (curX, curY)
                                let mods = NSEvent.modifierFlags
                                model.orbit3DViewport(dx: dx, dy: dy, pan: mods.contains(.option), dolly: mods.contains(.command))
                                return
                            }
                            guard !model.penToolActive else { return }
                            guard let c = target else { return }
                            if c.kind == .text {
                                if moveStart == nil { moveStart = (c.text.x, c.text.y) }
                                guard let s = moveStart else { return }
                                let nx = min(1, max(0, s.x + Double(v.translation.width / w)))
                                let ny = min(1, max(0, s.y + Double(v.translation.height / h)))
                                model.live(autoCommit: false) { p in
                                    if let i = p.index(of: c.id) {
                                        p.clips[i].text.x = nx
                                        p.clips[i].text.y = ny
                                    }
                                }
                            } else if c.isTransformable {
                                let tf = c.transform ?? ClipTransform()
                                if moveStart == nil {
                                    let u = model.playhead - c.start
                                    let atStartX = tf.xMove.map { u >= -1e-3 && u <= c.duration + 1e-3 && $0.amount(at: u) <= 0.001 } ?? false
                                    let atStartY = tf.yMove.map { u >= -1e-3 && u <= c.duration + 1e-3 && $0.amount(at: u) <= 0.001 } ?? false
                                    moveEditStart = (atStartX, atStartY)
                                    // If parked on the start plateau of an X/Y move, dragging sets its Start framing;
                                    // otherwise jump to the zoomed/target framing and edit the target X/Y.
                                    if !atStartX && !atStartY {
                                        if tf.zoom != nil { model.showZoomed(c.id) }
                                        else if tf.xMove != nil { model.showAxisTarget(c.id, axis: .x) }
                                        else if tf.yMove != nil { model.showAxisTarget(c.id, axis: .y) }
                                    }
                                    let sx = atStartX ? (tf.xMove?.from ?? tf.zoomedOffset.x) : tf.zoomedOffset.x
                                    let sy = atStartY ? (tf.yMove?.from ?? tf.zoomedOffset.y) : tf.zoomedOffset.y
                                    moveStart = (sx, sy)
                                }
                                guard let s = moveStart else { return }
                                var nx = s.x + Double(v.translation.width / w)
                                var ny = s.y + Double(v.translation.height / h)
                                // Snap back to centre within a few points.
                                if abs(nx) * Double(w) < 5 { nx = 0 }
                                if abs(ny) * Double(h) < 5 { ny = 0 }
                                // Zoomed in, the picture can't be pulled past the frame's edge.
                                if tf.fills {
                                    let m = (tf.scale - 1) / 2
                                    nx = min(max(nx, -m), m); ny = min(max(ny, -m), m)
                                }
                                let width = Double(model.project.width), height = Double(model.project.height)
                                let rx = (nx * width).rounded() / width
                                let ry = (ny * height).rounded() / height
                                let editStart = moveEditStart
                                setTransform(c.id) {
                                    if editStart.x, $0.xMove != nil { $0.xMove?.from = rx } else { $0.x = rx }
                                    if editStart.y, $0.yMove != nil { $0.yMove?.from = ry } else { $0.y = ry }
                                }
                            }
                        }
                        .onEnded { _ in
                            moveStart = nil
                            moveEditStart = (false, false)
                            model.commitLive()
                        }
                )
    }
}

/// MOGA: el objetivo de seguimiento en el visor: una caja con mira. Sigue lo seguido mientras no se haya estabilizado el clip.
private struct TrackTargetHandle: View {
    let model: EditorModel
    let clip: Clip
    let track: TrackData
    let w: CGFloat
    let h: CGFloat
    @State private var start: CGPoint?

    private var shown: CGPoint {
        var x = track.x, y = track.y
        if track.isTracked, !clip.hasTrack("x"), !clip.hasTrack("y") {
            let o = track.offset(at: model.playhead - clip.start)
            x += o.dx; y += o.dy
        }
        return CGPoint(x: x * w, y: y * h)
    }

    var body: some View {
        let side = max(CGFloat(track.size) * h, 14)
        let c = shown
        ZStack {
            RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.95), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            RoundedRectangle(cornerRadius: 3).stroke(Color.black.opacity(0.35), lineWidth: 0.5).padding(-1)
            Path { p in
                p.move(to: CGPoint(x: side / 2 - 6, y: side / 2)); p.addLine(to: CGPoint(x: side / 2 + 6, y: side / 2))
                p.move(to: CGPoint(x: side / 2, y: side / 2 - 6)); p.addLine(to: CGPoint(x: side / 2, y: side / 2 + 6))
            }.stroke(Color.white, lineWidth: 1.5)
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .position(c)
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("viewer"))
                .onChanged { v in
                    if start == nil { start = shown }
                    guard let s = start else { return }
                    let nx = min(max(Double((s.x + v.translation.width) / w), 0), 1)
                    let ny = min(max(Double((s.y + v.translation.height) / h), 0), 1)
                    model.setTrackTarget(clip.id, final: false, anchorAtPlayhead: true) { $0.x = nx; $0.y = ny }
                }
                .onEnded { _ in start = nil; model.commitLive() }
        )
    }
}

/// MOGA: los nodos de las máscaras vectoriales en el visor: el contorno de cada máscara y un punto en cada vértice,
/// para darle forma (arrastrando un punto, la curva se mueve con él) y para llevarla sobre el dibujo.
private struct VectorMaskHandles: View {
    let model: EditorModel
    let clip: Clip
    let masks: [VectorMask]
    let w: CGFloat
    let h: CGFloat
    var penMode: Bool = false
    /// La máscara y el nodo seleccionado (muestra sus manejadores Bézier in/out).
    @State private var selectedNode: (mask: Int, node: Int)?
    /// Estado del arrastre de un nodo existente (posición inicial del vértice).
    @State private var nodeStart: (mask: Int, node: Int, vx: Double, vy: Double, px: Double, py: Double)?
    /// Estado del arrastre al crear un punto nuevo con la Pen Tool (arrastrar estira las tangentes).
    @State private var drawingVertex: (mask: Int, node: Int, x: Double, y: Double)?

    /// Cómo coloca el clip su dibujo ahora mismo (su escala y su desplazamiento, en fracciones del cuadro).
    private var placed: (scale: CGFloat, dx: CGFloat, dy: CGFloat) {
        guard let t = clip.transform?.at(model.playhead - clip.start) else { return (1, 0, 0) }
        return (CGFloat(t.scale), CGFloat(t.x) * w, CGFloat(t.y) * h)
    }
    /// Un punto del camino (en fracciones del cuadro) donde se ve.
    private func view(_ px: Double, _ py: Double, _ mask: VectorMask) -> CGPoint {
        let p = placed
        let x = px + mask.offsetX, y = py + mask.offsetY
        return CGPoint(x: w / 2 + (CGFloat(x) * w - w / 2) * p.scale + p.dx,
                       y: h / 2 + (CGFloat(y) * h - h / 2) * p.scale + p.dy)
    }
    /// Lo contrario: un punto de la pantalla, en fracciones del cuadro.
    private func fraction(_ at: CGPoint, _ mask: VectorMask) -> (Double, Double) {
        let p = placed
        let x = Double((at.x - w / 2 - p.dx) / p.scale / w + 0.5) - mask.offsetX
        let y = Double((at.y - h / 2 - p.dy) / p.scale / h + 0.5) - mask.offsetY
        return (x, y)
    }
    private func rawFraction(_ at: CGPoint) -> (Double, Double) {
        let p = placed
        let x = Double((at.x - w / 2 - p.dx) / p.scale / w + 0.5)
        let y = Double((at.y - h / 2 - p.dy) / p.scale / h + 0.5)
        return (x, y)
    }
    /// El contorno de una máscara.
    private func outline(_ mask: VectorMask) -> Path {
        var p = Path()
        let vs = mask.path.vertices
        guard vs.count >= 2 else { return p }
        p.move(to: view(vs[0].x, vs[0].y, mask))
        for i in 1..<vs.count {
            let a = vs[i - 1], b = vs[i]
            p.addCurve(to: view(b.x, b.y, mask),
                       control1: view(a.x + a.outX, a.y + a.outY, mask),
                       control2: view(b.x + b.inX, b.y + b.inY, mask))
        }
        if mask.path.closed && vs.count > 2 {
            let a = vs[vs.count - 1], b = vs[0]
            p.addCurve(to: view(b.x, b.y, mask),
                       control1: view(a.x + a.outX, a.y + a.outY, mask),
                       control2: view(b.x + b.inX, b.y + b.inY, mask))
            p.closeSubpath()
        }
        return p
    }

    private var activeMaskIdx: Int? {
        guard !masks.isEmpty else { return nil }
        return min(max(0, model.penMaskIndex), masks.count - 1)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Capa de captura del Pen Tool (debajo de los nodos y manejadores, encima del video).
            if penMode {
                Color.clear
                    .frame(width: w, height: h)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("viewer"))
                            .onChanged { v in handlePenDrag(v) }
                            .onEnded { _ in
                                drawingVertex = nil
                                model.commitLive()
                            }
                    )
            }

            // Contornos de todas las máscaras vectoriales.
            ForEach(Array(masks.enumerated()), id: \.offset) { i, m in
                let isActive = penMode && i == activeMaskIdx
                outline(m)
                    .stroke(isActive ? Color(hex: 0x38BDF8) : Color.white.opacity(m.mode == .subtract ? 0.55 : 0.9),
                            style: StrokeStyle(lineWidth: isActive ? 1.8 : 1.2, dash: m.mode == .subtract ? [4, 3] : []))
                    .allowsHitTesting(false)
            }

            // Líneas de tangentes Bézier (antenas) del nodo seleccionado o de la máscara activa en Pen Mode.
            ForEach(Array(masks.enumerated()), id: \.offset) { i, m in
                ForEach(Array(m.path.vertices.enumerated()), id: \.offset) { j, v in
                    let showHandles = (selectedNode?.mask == i && selectedNode?.node == j)
                        || (penMode && i == activeMaskIdx && (abs(v.inX) > 1e-4 || abs(v.inY) > 1e-4 || abs(v.outX) > 1e-4 || abs(v.outY) > 1e-4))
                    if showHandles {
                        tangentOverlay(i, j, vertex: v, mask: m)
                    }
                }
            }

            // Nodos (vértices) de cada máscara.
            ForEach(Array(masks.enumerated()), id: \.offset) { i, m in
                ForEach(Array(m.path.vertices.enumerated()), id: \.offset) { j, v in
                    node(i, j, at: view(v.x, v.y, m), isFirstOpen: penMode && i == activeMaskIdx && !m.path.closed && j == 0 && m.path.vertices.count >= 3)
                }
            }

            // Barra flotante del Pen Tool arriba del visor.
            if penMode {
                penHUD
                    .frame(width: w, alignment: .top)
                    .padding(.top, 8)
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .onExitCommand { if penMode { model.penToolActive = false } }
    }

    private var penHUD: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "pencil.tip").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: 0x38BDF8))
                Text("Pen Tool").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.white)
            }
            Text("Click: point · Drag: curve · Click edge: add · ⌥: break handle · 2× click: smooth")
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.72))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let idx = activeMaskIdx, idx < masks.count {
                let m = masks[idx]
                Button(m.strokeWidth > 0 ? "Stroke \(Int(m.strokeWidth.rounded()))px" : "Stroke Off") {
                    model.mutate(action: "Toggle Path Stroke") { p in
                        guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, idx < list.count else { return }
                        if list[idx].strokeWidth > 0 {
                            list[idx].strokeWidth = 0
                        } else {
                            list[idx].strokeWidth = 8
                            if p.clips[i].kind != .solid && list[idx].paintStyle == "reveal" {
                                list[idx].paintStyle = "onOriginal"
                                if list[idx].strokeColor == nil { list[idx].strokeColor = RGBA.white }
                            }
                        }
                        p.clips[i].vectorMasks = list
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(m.strokeWidth > 0 ? Color.black : Color.white.opacity(0.85))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(m.strokeWidth > 0 ? Theme.accent : Color.white.opacity(0.14)))
                .help("Toggle vector line/stroke width (open or closed paths — full AE Stroke controls in Inspector)")

                Button(m.fillEnabled ? "Fill On" : "Fill Off") {
                    model.mutate(action: "Toggle Path Fill") { p in
                        guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, idx < list.count else { return }
                        list[idx].fillEnabled.toggle()
                        p.clips[i].vectorMasks = list
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(m.fillEnabled ? Color.white : Color.white.opacity(0.55))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(m.fillEnabled ? 0.22 : 0.1)))
                .help("Toggle interior fill for closed shapes")
            }
            if let idx = activeMaskIdx, !masks[idx].path.closed, masks[idx].path.vertices.count >= 2 {
                Button("Finish Open") {
                    model.mutate(action: "Finish Open Path") { p in
                        guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, idx < list.count else { return }
                        if list[idx].strokeWidth <= 0 {
                            list[idx].strokeWidth = 8
                            if p.clips[i].kind != .solid && list[idx].paintStyle == "reveal" {
                                list[idx].paintStyle = "onOriginal"
                                if list[idx].strokeColor == nil { list[idx].strokeColor = RGBA.white }
                            }
                        }
                        p.clips[i].vectorMasks = list
                    }
                    model.penToolActive = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Theme.accent))
                .help("Keep this line/curve open with Stroke and exit Pen Tool")
            }
            if let idx = activeMaskIdx, !masks[idx].path.closed, masks[idx].path.vertices.count >= 3 {
                Button("Close Path") { closeMask(idx) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color(hex: 0x38BDF8)))
            }
            Button("New Path") { model.startNewPenMask(on: clip.id) }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.14)))
            Button("Done") { model.penToolActive = false }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.22)))
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.76)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
        .padding(.horizontal, 12)
    }

    /// Clic o arrastre sobre el lienzo en modo Pen Tool:
    /// 1) Si hay una máscara cerrada y el clic cae cerca de una curva, inserta un punto exacto (De Casteljau).
    /// 2) Si la máscara activa está abierta, añade un nuevo vértice y al arrastrar estira sus tangentes Bézier.
    /// 3) Si no hay ninguna máscara abierta, crea una nueva máscara `.freeform` con el primer punto allí.
    private func handlePenDrag(_ v: DragGesture.Value) {
        if let d = drawingVertex {
            guard d.mask < masks.count else { return }
            let m = masks[d.mask]
            let (lx, ly) = fraction(v.location, m)
            let dx = lx - d.x, dy = ly - d.y
            let distPx = hypot(v.location.x - v.startLocation.x, v.location.y - v.startLocation.y)
            guard distPx >= 3 else { return }
            model.live(autoCommit: false) { p in
                guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks,
                      d.mask < list.count, d.node < list[d.mask].path.vertices.count else { return }
                var vert = list[d.mask].path.vertices[d.node]
                vert.outX = dx; vert.outY = dy
                vert.inX = -dx; vert.inY = -dy
                list[d.mask].path.vertices[d.node] = vert
                p.clips[i].vectorMasks = list
            }
            return
        }

        let aspect = Double(w / max(h, 1))
        // ¿El clic cae sobre el contorno de alguna máscara existente? Insertar punto en la curva!
        for (mi, m) in masks.enumerated() where m.path.vertices.count >= 2 {
            let (fx, fy) = fraction(v.startLocation, m)
            if let hit = m.path.closestPoint(to: fx, fy, aspect: aspect), hit.dist < 0.025 {
                var insertedIdx = 0
                model.live(autoCommit: false) { p in
                    guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, mi < list.count else { return }
                    insertedIdx = list[mi].path.insertPoint(onSegment: hit.segment, t: hit.t)
                    list[mi].shape = .freeform
                    list[mi].syncBounds()
                    p.clips[i].vectorMasks = list
                }
                model.penMaskIndex = mi
                selectedNode = (mi, insertedIdx)
                let pt = m.path.eval(segment: hit.segment, t: hit.t)
                drawingVertex = (mi, insertedIdx, pt.x, pt.y)
                return
            }
        }

        // Si la máscara activa está abierta, añadir vértice al final.
        if let idx = activeMaskIdx, !masks[idx].path.closed {
            let m = masks[idx]
            let (fx, fy) = fraction(v.startLocation, m)
            var newNode = 0
            model.live(autoCommit: false) { p in
                guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, idx < list.count else { return }
                list[idx].path.vertices.append(VectorMaskVertex(x: fx, y: fy))
                newNode = list[idx].path.vertices.count - 1
                list[idx].syncBounds()
                p.clips[i].vectorMasks = list
            }
            selectedNode = (idx, newNode)
            drawingVertex = (idx, newNode, fx, fy)
        } else {
            // Crear nueva máscara `.freeform` abierta con este primer vértice.
            let (fx, fy) = rawFraction(v.startLocation)
            model.startNewPenMask(on: clip.id, firstVertex: VectorMaskVertex(x: fx, y: fy))
            let newMask = model.penMaskIndex
            selectedNode = (newMask, 0)
            drawingVertex = (newMask, 0, fx, fy)
        }
    }

    @ViewBuilder
    private func tangentOverlay(_ maskIndex: Int, _ nodeIndex: Int, vertex v: VectorMaskVertex, mask m: VectorMask) -> some View {
        let center = view(v.x, v.y, m)
        let inPt = view(v.x + v.inX, v.y + v.inY, m)
        let outPt = view(v.x + v.outX, v.y + v.outY, m)
        let hasIn = abs(v.inX) > 1e-4 || abs(v.inY) > 1e-4
        let hasOut = abs(v.outX) > 1e-4 || abs(v.outY) > 1e-4
        if hasIn {
            Path { p in p.move(to: center); p.addLine(to: inPt) }
                .stroke(Color(hex: 0x38BDF8).opacity(0.75), lineWidth: 1)
                .allowsHitTesting(false)
            handleDot(maskIndex, nodeIndex, isOut: false, at: inPt)
        }
        if hasOut {
            Path { p in p.move(to: center); p.addLine(to: outPt) }
                .stroke(Color(hex: 0x38BDF8).opacity(0.75), lineWidth: 1)
                .allowsHitTesting(false)
            handleDot(maskIndex, nodeIndex, isOut: true, at: outPt)
        }
    }

    private func handleDot(_ maskIndex: Int, _ nodeIndex: Int, isOut: Bool, at: CGPoint) -> some View {
        Circle()
            .fill(Color(hex: 0x38BDF8))
            .overlay(Circle().strokeBorder(Color.black.opacity(0.5), lineWidth: 0.5))
            .frame(width: 7, height: 7)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
            .position(at)
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("viewer"))
                    .onChanged { drag in
                        guard maskIndex < masks.count, nodeIndex < masks[maskIndex].path.vertices.count else { return }
                        let m = masks[maskIndex]
                        let vert = m.path.vertices[nodeIndex]
                        let (lx, ly) = fraction(drag.location, m)
                        let broken = NSEvent.modifierFlags.contains(.option)
                        model.live(autoCommit: false) { p in
                            guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks,
                                  maskIndex < list.count else { return }
                            list[maskIndex].shape = .freeform
                            list[maskIndex].path.setHandle(vertex: nodeIndex, isOut: isOut,
                                                           dx: lx - vert.x, dy: ly - vert.y, broken: broken)
                            p.clips[i].vectorMasks = list
                        }
                    }
                    .onEnded { _ in model.commitLive() }
            )
    }

    /// Un nodo: clic para cerrar (si es el 1º de una curva abierta), arrastrar para mover,
    /// doble clic para alternar suave/esquina, clic derecho para borrar/cerrar.
    private func node(_ maskIndex: Int, _ nodeIndex: Int, at: CGPoint, isFirstOpen: Bool) -> some View {
        let isSelected = selectedNode?.mask == maskIndex && selectedNode?.node == nodeIndex
        return ZStack {
            Circle()
                .fill(isFirstOpen ? Color(hex: 0x38BDF8) : isSelected ? Color(hex: 0xFF4A1C) : Color.white)
                .frame(width: isFirstOpen || isSelected ? 10 : 8, height: isFirstOpen || isSelected ? 10 : 8)
            Circle()
                .strokeBorder(Color.black.opacity(0.5), lineWidth: 0.75)
                .frame(width: isFirstOpen || isSelected ? 10 : 8, height: isFirstOpen || isSelected ? 10 : 8)
        }
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
        .position(at)
        .onTapGesture(count: 2) {
            toggleSmooth(maskIndex, nodeIndex)
        }
        .onTapGesture(count: 1) {
            if isFirstOpen {
                closeMask(maskIndex)
            } else {
                selectedNode = (maskIndex, nodeIndex)
                model.penMaskIndex = maskIndex
            }
        }
        .contextMenu {
            Button("Toggle Smooth / Corner") { toggleSmooth(maskIndex, nodeIndex) }
            if maskIndex < masks.count {
                Button(masks[maskIndex].path.closed ? "Open Path" : "Close Path") {
                    toggleClosed(maskIndex)
                }
            }
            Divider()
            Button("Delete Point", role: .destructive) { deleteNode(maskIndex, nodeIndex) }
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("viewer"))
                .onChanged { v in
                    if nodeStart == nil {
                        guard maskIndex < masks.count, nodeIndex < masks[maskIndex].path.vertices.count else { return }
                        let m = masks[maskIndex]
                        let vert = m.path.vertices[nodeIndex]
                        let (px, py) = fraction(v.startLocation, m)
                        nodeStart = (maskIndex, nodeIndex, vert.x, vert.y, px, py)
                        selectedNode = (maskIndex, nodeIndex)
                        model.penMaskIndex = maskIndex
                    }
                    guard let s = nodeStart, s.mask == maskIndex, s.node == nodeIndex, maskIndex < masks.count else { return }
                    let m = masks[maskIndex]
                    let (nx, ny) = fraction(v.location, m)
                    move(maskIndex, nodeIndex, to: (s.vx + (nx - s.px), s.vy + (ny - s.py)))
                }
                .onEnded { _ in
                    nodeStart = nil
                    model.commitLive()
                })
    }

    /// Mueve un nodo a su nueva posición `(nx, ny)` manteniendo intactas sus tangentes relativas `in`/`out`.
    private func move(_ maskIndex: Int, _ nodeIndex: Int, to: (Double, Double)) {
        model.live(autoCommit: false) { p in
            guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, maskIndex < list.count else { return }
            guard nodeIndex < list[maskIndex].path.vertices.count else { return }
            list[maskIndex].path.vertices[nodeIndex].x = to.0
            list[maskIndex].path.vertices[nodeIndex].y = to.1
            list[maskIndex].shape = .freeform
            list[maskIndex].syncBounds()
            p.clips[i].vectorMasks = list
        }
    }

    private func closeMask(_ maskIndex: Int) {
        model.mutate(action: "Close Mask Path") { p in
            guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, maskIndex < list.count else { return }
            list[maskIndex].path.closed = true
            list[maskIndex].syncBounds()
            p.clips[i].vectorMasks = list
        }
    }

    private func toggleClosed(_ maskIndex: Int) {
        model.mutate(action: "Toggle Path Closed") { p in
            guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, maskIndex < list.count else { return }
            list[maskIndex].path.closed.toggle()
            p.clips[i].vectorMasks = list
        }
    }

    private func toggleSmooth(_ maskIndex: Int, _ nodeIndex: Int) {
        model.mutate(action: "Convert Mask Point") { p in
            guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, maskIndex < list.count else { return }
            list[maskIndex].shape = .freeform
            list[maskIndex].path.toggleSmooth(at: nodeIndex)
            p.clips[i].vectorMasks = list
        }
    }

    private func deleteNode(_ maskIndex: Int, _ nodeIndex: Int) {
        selectedNode = nil
        model.mutate(action: "Delete Mask Point") { p in
            guard let i = p.index(of: clip.id), var list = p.clips[i].vectorMasks, maskIndex < list.count else { return }
            list[maskIndex].shape = .freeform
            list[maskIndex].path.removeVertex(at: nodeIndex)
            list[maskIndex].syncBounds()
            p.clips[i].vectorMasks = list
        }
    }
}

/// Lienzo del Pen Tool cuando no hay ningún clip seleccionado en el cabezal: al hacer clic crea un Shape Layer (Solid) con el primer punto.
private struct PenToolEmptyCanvas: View {
    @ObservedObject var model: EditorModel
    let w: CGFloat
    let h: CGFloat

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("viewer"))
                        .onEnded { v in
                            let fx = Double(v.startLocation.x / max(w, 1))
                            let fy = Double(v.startLocation.y / max(h, 1))
                            let dx = Double((v.location.x - v.startLocation.x) / max(w, 1))
                            let dy = Double((v.location.y - v.startLocation.y) / max(h, 1))
                            let dist = hypot(v.location.x - v.startLocation.x, v.location.y - v.startLocation.y)
                            let vert = dist >= 3
                                ? VectorMaskVertex(x: fx, y: fy, inX: -dx, inY: -dy, outX: dx, outY: dy)
                                : VectorMaskVertex(x: fx, y: fy)
                            model.startNewPenMask(firstVertex: vert)
                        }
                )
            HStack(spacing: 8) {
                Image(systemName: "pencil.tip").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: 0x38BDF8))
                Text("Pen Tool — Click to create a new Line / Shape Layer (no layer selected)")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white)
                Spacer(minLength: 4)
                Button("Done") { model.penToolActive = false }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.22)))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.76)))
            .padding(.horizontal, 12).padding(.top, 8)
        }
        .frame(width: w, height: h, alignment: .top)
        .onExitCommand { model.penToolActive = false }
    }
}
/// A clip's mask in the viewer: its outline, a dot on each edge to size it (from its middle, snapping to a square),
/// and a dot in the middle to move it over the picture. They follow the clip as Transform places it.
private struct MaskHandles: View {
    let model: EditorModel
    let clip: Clip
    let mask: ClipMask
    let w: CGFloat
    let h: CGFloat
    @State private var start: ClipMask?

    /// Where the clip's picture is placed now: its scale, and its offset as a fraction of the frame.
    private var placed: (scale: CGFloat, dx: CGFloat, dy: CGFloat) {
        guard let t = clip.transform?.at(model.playhead - clip.start) else { return (1, 0, 0) }
        return (CGFloat(t.scale), CGFloat(t.x) * w, CGFloat(t.y) * h)
    }

    /// A point on the clip's picture (fractions of the frame) where it shows in the viewer.
    private func view(_ px: Double, _ py: Double) -> CGPoint {
        let p = placed
        return CGPoint(x: w / 2 + (CGFloat(px) * w - w / 2) * p.scale + p.dx,
                       y: h / 2 + (CGFloat(py) * h - h / 2) * p.scale + p.dy)
    }

    /// A point in the mask's own frame (unturned, from its centre, in viewer points at the picture's size) where it shows.
    private func local(_ lx: CGFloat, _ ly: CGFloat) -> CGPoint {
        let a = mask.rotation * .pi / 180
        let rx = lx * cos(a) - ly * sin(a), ry = lx * sin(a) + ly * cos(a)
        let c = view(mask.x, mask.y), s = placed.scale
        return CGPoint(x: c.x + rx * s, y: c.y + ry * s)
    }

    var body: some View {
        let hw = CGFloat(mask.width) * w / 2, hh = CGFloat(mask.height) * h / 2
        let square = abs(hw - hh) < 0.25
        let corners = [local(-hw, -hh), local(hw, -hh), local(hw, hh), local(-hw, hh)]
        ZStack(alignment: .topLeading) {
            // A perfect square: solid, in the timeline's snapping yellow.
            Path { p in p.addLines(corners); p.closeSubpath() }
                .stroke(square ? snap : Color.white.opacity(0.9), style: StrokeStyle(lineWidth: square ? 1.5 : 1, dash: square ? [] : [4, 3]))
                .allowsHitTesting(false)
            // Sizing: each edge from the middle, the opposite edge moving with it.
            dot(local(hw, 0)) { d in resize(d, dx: 1, dy: 0) }
            dot(local(-hw, 0)) { d in resize(d, dx: -1, dy: 0) }
            dot(local(0, hh)) { d in resize(d, dx: 0, dy: 1) }
            dot(local(0, -hh)) { d in resize(d, dx: 0, dy: -1) }
            // Moving it over the picture.
            dot(local(0, 0), ring: true) { d in
                guard let s = start else { return }
                let k = placed.scale
                set { $0.x = s.x + Double(d.width / k / w); $0.y = s.y + Double(d.height / k / h) }
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
    }

    /// An edge dragged: the mask grows or shrinks across that way (both edges, from its middle).
    private func resize(_ d: CGSize, dx: CGFloat, dy: CGFloat) {
        guard let s = start else { return }
        let a = s.rotation * .pi / 180, k = placed.scale
        // The drag in the mask's own (unturned) frame.
        let lx = (d.width * cos(a) + d.height * sin(a)) / k
        let ly = (-d.width * sin(a) + d.height * cos(a)) / k
        // Within 6 points on screen of a square, it's a square (so 100% corners makes a circle).
        set {
            if dx != 0 {
                var nw = min(2, max(0.02, s.width + Double(2 * lx * dx / w)))
                let square = s.height * Double(h / w)
                if abs(nw - square) * Double(w * k) < 6 { nw = square }
                $0.width = nw
            }
            if dy != 0 {
                var nh = min(2, max(0.02, s.height + Double(2 * ly * dy / h)))
                let square = s.width * Double(w / h)
                if abs(nh - square) * Double(h * k) < 6 { nh = square }
                $0.height = nh
            }
        }
    }

    private func set(_ body: @escaping (inout ClipMask) -> Void) {
        model.live(autoCommit: false) { p in
            guard let i = p.index(of: clip.id), var m = p.clips[i].mask else { return }
            body(&m)
            p.clips[i].mask = m
        }
    }

    private let snap = Color(nsColor: Theme.NS.snap)

    private func dot(_ at: CGPoint, ring: Bool = false, drag: @escaping (CGSize) -> Void) -> some View {
        let square = abs(CGFloat(mask.width) * w - CGFloat(mask.height) * h) < 0.5
        return ZStack {
            if ring {
                Circle().stroke(Color.white, lineWidth: 2).frame(width: 11, height: 11)
                    .shadow(color: .black.opacity(0.5), radius: 2)
            } else {
                RoundedRectangle(cornerRadius: 2).fill(square ? snap : Color.white).frame(width: 9, height: 9)
                    .shadow(color: .black.opacity(0.5), radius: 2)
            }
        }
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
        .position(at)
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("viewer"))
                .onChanged { v in
                    if start == nil { start = mask }
                    drag(v.translation)
                }
                .onEnded { _ in
                    start = nil
                    model.commitLive()
                })
    }
}

/// Tablero de transparencia estilo After Effects dibujado detrás del visor cuando `showTransparencyGrid` está activo.
private struct TransparencyGridView: View {
    var body: some View {
        Canvas { ctx, size in
            let cell: CGFloat = 12
            let light = Color(white: 0.24)
            let dark = Color(white: 0.16)
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(dark))
            let cols = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            var path = Path()
            for r in 0..<rows {
                for c in 0..<cols where (r + c) % 2 == 0 {
                    path.addRect(CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell))
                }
            }
            ctx.fill(path, with: .color(light))
        }
        .allowsHitTesting(false)
    }
}

struct TransportBar: View {
    @ObservedObject var model: EditorModel
    let clock: Clock
    /// Redraws the times when Show time as changes.
    @ObservedObject private var themes = ThemeStore.shared
    let meters: MeterState
    @Binding var zoom: Double?

    private static let zooms: [(String, Double?)] = [("Fit", nil), ("25%", 0.25), ("50%", 0.5), ("100%", 1), ("200%", 2)]

    private var aspectBadge: String {
        let p = model.project
        let r = Double(p.width) / Double(max(1, p.height))
        if abs(r - 16.0 / 9.0) < 0.04 { return "16:9" }
        if abs(r - 9.0 / 16.0) < 0.04 { return "9:16" }
        if abs(r - 1.0) < 0.04 { return "1:1" }
        if abs(r - 4.0 / 5.0) < 0.04 { return "4:5" }
        if abs(r - 4.0 / 3.0) < 0.04 { return "4:3" }
        if abs(r - 21.0 / 9.0) < 0.06 { return "21:9" }
        return "\(p.width)×\(p.height)"
    }

    var body: some View {
        let fps = model.project.fps
        ZStack {
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    LiveTimecodeField(clock: clock, fps: fps) { model.seek(to: $0) }
                    Text("/ " + Timecode.string(model.project.duration, fps: fps))
                        .font(Theme.mono(11.5, .regular))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer()
                // MOGA: menú y toggle de Márgenes de Seguridad (Title/Action Safe, Social Safe, Tercios, Mira) + Aspect badge.
                Menu {
                    Toggle("Title & Action Safe (90% / 80%)", isOn: $model.showSafeMargins)
                    Toggle("Social Safe (Reels / TikTok / Shorts)", isOn: $model.showSocialSafe)
                    Toggle("Rule of Thirds (3×3)", isOn: $model.showThirdsGrid)
                    Toggle("Center Crosshair", isOn: $model.showCenterCrosshair)
                    if model.anyViewerGuideActive {
                        Divider()
                        Button("Hide All Guides") {
                            model.showSafeMargins = false
                            model.showSocialSafe = false
                            model.showThirdsGrid = false
                            model.showCenterCrosshair = false
                        }
                    }
                } label: {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(model.anyViewerGuideActive ? Color(hex: 0xB794F4) : Theme.textDim)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(model.anyViewerGuideActive ? Color(hex: 0xA78BFA).opacity(0.18) : Color.clear))
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Safe Margins & Guides (')")
                // MOGA: Toggle Transparency Grid (fondo transparente / tablero alfa estilo After Effects)
                IconButton(symbol: "checkerboard.rectangle", active: model.showTransparencyGrid, size: 28,
                           help: model.showTransparencyGrid ? "Hide Transparency Grid (Black Background)" : "Toggle Transparency Grid (Alpha Canvas)") {
                    model.showTransparencyGrid.toggle()
                }
                // MOGA: Toggle Layer Controls / Bounding Box & Axis Gizmo (estilo ⌘⇧H de After Effects)
                IconButton(symbol: "rectangle.dashed", active: model.showLayerControls, size: 28,
                           help: model.showLayerControls ? "Hide Layer Bounding Box & Controls" : "Show Layer Bounding Box & Controls") {
                    model.showLayerControls.toggle()
                }
                // MOGA: Resolución de Previsualización estilo After Effects (Full / Half / Third / Quarter)
                Menu {
                    Section("Preview Resolution (Export stays Full)") {
                        ForEach(PreviewResolution.allCases) { res in
                            Button {
                                model.previewResolution = res
                            } label: {
                                if model.previewResolution == res {
                                    Label(res.label, systemImage: "checkmark")
                                } else {
                                    Text(res.label)
                                }
                            }
                        }
                    }
                } label: {
                    Text(model.previewResolution.label)
                        .font(Theme.mono(10.5, .semibold))
                        .foregroundStyle(model.previewResolution == .full ? Theme.textDim : Theme.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.field))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("After Effects Preview Resolution: Half/Third/Quarter for smooth real-time playback (Export is always Full)")
                IconButton(symbol: "pencil.tip", active: model.penToolActive, size: 28, help: "Pen Tool — Draw Bezier Masks & Shapes (G)") { model.togglePenTool() }
                Menu {
                    Section("Add 3D Camera Layer") {
                        ForEach(Camera3DData.LensPreset.allCases) { preset in
                            Button("\(preset.label) (\(Int(preset.fov))°)") { model.addCameraLayer(preset: preset) }
                        }
                    }
                    Section("Add 3D Light Layer") {
                        ForEach(Light3DData.LightKind.allCases) { kind in
                            Button {
                                model.addLightLayer(kind: kind)
                            } label: {
                                Label("\(kind.label) Light", systemImage: kind.symbol)
                            }
                        }
                    }
                    Section("3D Rigging") {
                        Button {
                            model.addNullObject3D()
                        } label: {
                            Label("3D Null Object (Controller)", systemImage: "cube.transparent")
                        }
                    }
                } label: {
                    Image(systemName: "video.badge.plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textDim)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add 3D Camera or Light Layer (After Effects style)")
                // MOGA: Selector de vista 3D (Active Camera / 3D Orbit / Front / Top / Left / Right) estilo After Effects.
                Menu {
                    ForEach(Viewport3DView.allCases) { v in
                        Button {
                            model.viewport3DView = v
                        } label: {
                            if model.viewport3DView == v {
                                Label(v.rawValue, systemImage: "checkmark")
                            } else {
                                Text(v.rawValue)
                            }
                        }
                    }
                    if model.viewport3DView != .active {
                        Divider()
                        Button("Reset 3D Orbit") { model.reset3DViewport() }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cube.transparent")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(model.viewport3DView.shortLabel)
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(model.viewport3DView == .active ? Theme.textDim : Color(hex: 0x22D3EE))
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(model.viewport3DView == .active ? Theme.ink.opacity(0.06) : Color(hex: 0x06B6D4).opacity(0.18)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(model.viewport3DView == .active ? Theme.ink.opacity(0.08) : Color(hex: 0x22D3EE).opacity(0.45), lineWidth: 0.75))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("3D Viewport Camera View (Active Camera, 3D Orbit, Top, Front, Left, Right)")
                IconButton(symbol: "repeat", active: model.loop, size: 28, help: "Loop Playback (L)") { model.loop.toggle() }
                Text(aspectBadge)
                    .font(Theme.mono(10.5, .medium))
                    .foregroundStyle(Theme.textDim)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.ink.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.ink.opacity(0.08), lineWidth: 0.75))
                // Output level, left and right.
                HStack(spacing: 2) {
                    LevelMeter(meters: meters, side: .left).frame(width: 4)
                    LevelMeter(meters: meters, side: .right).frame(width: 4)
                }
                .frame(height: 24)
                .padding(.horizontal, 4)
                .help("Output level, left and right")
                Menu {
                    ForEach(Self.zooms, id: \.0) { item in
                        Button(item.0) { zoom = item.1 }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(Self.zooms.first { $0.1 == zoom }?.0 ?? "Fit")
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
                    }
                    .foregroundStyle(Theme.textDim)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.field))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Viewer zoom")
                IconButton(symbol: model.viewerOnly ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           size: 28, help: model.viewerOnly ? "Exit Full Screen (F or Esc)" : "Full Screen Viewer (F)") {
                    model.toggleViewerFullScreen()
                }
            }
            HStack(alignment: .center, spacing: 4) {
                IconButton(symbol: "backward.end.fill", size: 32, help: "Previous Edit (↑ or ⇧←)") { model.jumpToEdit(forward: false) }
                IconButton(symbol: "backward.frame.fill", size: 32, help: "Back One Frame (←)") { model.step(frames: -1) }
                PlayButton(playing: model.isPlaying) { model.togglePlay() }
                    .padding(.horizontal, 10)
                IconButton(symbol: "forward.frame.fill", size: 32, help: "Forward One Frame (→)") { model.step(frames: 1) }
                IconButton(symbol: "forward.end.fill", size: 32, help: "Next Edit (↓ or ⇧→)") { model.jumpToEdit(forward: true) }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 76)
    }
}

/// A library item's frame filling the viewer, with its name and source time in the corner.
private struct SourceFrame: View {
    let current: SourcePreviewState.Current
    @ObservedObject private var themes = ThemeStore.shared

    var body: some View {
        let a = current.asset
        let fps = a.fps > 1 ? a.fps : 30
        ZStack(alignment: .topLeading) {
            // Until its first frame is decoded, the viewer's own picture stays showing underneath
            // rather than going black.
            if let img = current.image {
                Color.black
                Image(decorative: img, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 6) {
                // Trimming a clip's edge: just the time (the clip is the one being dragged).
                if current.note == nil { Text(a.name).font(.system(size: 11.5, weight: .semibold)) }
                Text(Timecode.string(current.time, fps: fps)).font(Theme.mono(11.5, .regular))
                    .foregroundStyle(Color(hex: current.note == nil ? 0x9A9A96 : 0xF2F2F0))
            }
            // On the picture, so light type in every theme.
            .foregroundStyle(Color(hex: 0xF2F2F0))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.65)))
            .padding(10)
        }
        // The whole viewer, label in its top-left corner, also when the picture is drawn underneath by the
        // player (scrub frames) rather than here.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }
}

/// MOGA: Gizmo interactivo de ejes 3D (X rojo, Y verde, Z azul) estilo After Effects en el centro del objeto o capa 3D.
private struct Axis3DGizmoOverlay: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var clock: Clock
    let clip: Clip
    let w: CGFloat
    let h: CGFloat

    enum Axis: String, CaseIterable {
        case x = "X", y = "Y", z = "Z"
        var color: Color {
            switch self {
            case .x: Color(hex: 0xFF453A)
            case .y: Color(hex: 0x30D158)
            case .z: Color(hex: 0x0A84FF)
            }
        }
    }

    @State private var activeAxis: Axis?
    @State private var hoveredAxis: Axis?
    @State private var dragStartVal: Double?
    @State private var liveReadout: String?

    init(model: EditorModel, clip: Clip, w: CGFloat, h: CGFloat) {
        self.model = model
        self.clip = clip
        self.w = w
        self.h = h
        _clock = ObservedObject(wrappedValue: model.clock)
    }

    private func activeCamera(at t: Double) -> Camera3DData {
        if model.viewport3DView != .active {
            return Viewport3DState.shared.snapshot().inspectionCamera()
        }
        if let camClip = model.project.clips.last(where: { $0.kind == .camera && $0.camera3D?.enabled == true && t >= $0.start && t <= $0.end }),
           let resolved = camClip.resolvedCamera(at: t, unitScale: 1) {
            return resolved
        }
        return model.project.camera3D ?? Camera3DData(enabled: false)
    }

    private func worldMatrix(for c: Clip, at t: Double, halfW: Double, halfH: Double) -> Transform3D.Mat4 {
        if c.kind == .light, let luz = c.resolvedLight(at: t, unitScale: 1) {
            return Transform3D.translation(luz.posX, luz.posY, luz.posZ)
        }
        if c.kind == .camera, let cam = c.resolvedCamera(at: t, unitScale: 1) {
            return Transform3D.translation(cam.posX, cam.posY, cam.posZ)
        }
        let u = c.animLocal(t)
        let tf: ClipTransform = {
            if c.kind == .text {
                var t0 = ClipTransform()
                t0.x = c.animValue(AnimProp.x.rawValue, base: c.text.x - 0.5, at: t)
                t0.y = c.animValue(AnimProp.y.rawValue, base: c.text.y - 0.5, at: t)
                t0.scale = c.animValue(AnimProp.scale.rawValue, base: 1, at: t)
                return t0
            }
            return layerFraming(c.transform, c.anim, at: u) ?? ClipTransform()
        }()
        var l3 = c.layer3D ?? Layer3D(is3D: true)
        if let a = c.anim {
            if let v = a.value(.posZ, at: u) { l3.posZ = v }
            if let v = a.value(.rotX, at: u) { l3.rotX = v }
            if let v = a.value(.rotY, at: u) { l3.rotY = v }
        }
        let turn = layerRotation(c.anim, at: u)
        return Transform3D.localMatrix(layer3D: l3, tf: tf, turn: turn, halfW: halfW, halfH: halfH, flat: false)
    }

    var body: some View {
        let _ = clock.frame
        let t = model.playhead
        let currentClip = model.project.clip(clip.id) ?? clip
        let is3DObject = currentClip.kind == .model3D || currentClip.layer3D?.is3D == true || currentClip.kind == .light || currentClip.kind == .camera
        let seqW = max(1, Double(model.project.width))
        let seqH = max(1, Double(model.project.height))
        let halfW = seqW / 2, halfH = seqH / 2
        let cam = is3DObject ? activeCamera(at: t) : Camera3DData(enabled: false)
        let world: Transform3D.Mat4 = {
            if is3DObject {
                return worldMatrix(for: currentClip, at: t, halfW: halfW, halfH: halfH)
            }
            let u = currentClip.animLocal(t)
            let tf: ClipTransform = {
                if currentClip.kind == .text {
                    var t0 = ClipTransform()
                    t0.x = currentClip.animValue(AnimProp.x.rawValue, base: currentClip.text.x - 0.5, at: t)
                    t0.y = currentClip.animValue(AnimProp.y.rawValue, base: currentClip.text.y - 0.5, at: t)
                    t0.scale = currentClip.animValue(AnimProp.scale.rawValue, base: 1, at: t)
                    return t0
                }
                return layerFraming(currentClip.transform, currentClip.anim, at: u) ?? ClipTransform()
            }()
            let turn = layerRotation(currentClip.anim, at: u)
            return Transform3D.localMatrix(layer3D: nil, tf: tf, turn: turn, halfW: halfW, halfH: halfH, flat: true)
        }()
        let axisWorldLen = max(140.0, min(seqW, seqH) * 0.16)

        let pO = Transform3D.multiplyPoint(world, 0, 0, 0)
        let pX = Transform3D.multiplyPoint(world, axisWorldLen, 0, 0)
        let pY = Transform3D.multiplyPoint(world, 0, axisWorldLen, 0)
        let pZ = Transform3D.multiplyPoint(world, 0, 0, axisWorldLen)

        if let nO = Transform3D.projectWorldPoint(pO, halfW: halfW, halfH: halfH, cam: cam) {
            let origin = CGPoint(x: nO.x * w, y: nO.y * h)
            let rawX = Transform3D.projectWorldPoint(pX, halfW: halfW, halfH: halfH, cam: cam).map { CGPoint(x: $0.x * w, y: $0.y * h) }
            let rawY = Transform3D.projectWorldPoint(pY, halfW: halfW, halfH: halfH, cam: cam).map { CGPoint(x: $0.x * w, y: $0.y * h) }
            let rawZ = is3DObject ? Transform3D.projectWorldPoint(pZ, halfW: halfW, halfH: halfH, cam: cam).map { CGPoint(x: $0.x * w, y: $0.y * h) } : nil

            let tipX = clampedTip(from: origin, to: rawX ?? CGPoint(x: origin.x + 62, y: origin.y), fallback: CGPoint(x: 62, y: 0))
            let tipY = clampedTip(from: origin, to: rawY ?? CGPoint(x: origin.x, y: origin.y + 62), fallback: CGPoint(x: 0, y: 62))
            let tipZ = clampedTip(from: origin, to: rawZ ?? CGPoint(x: origin.x - 36, y: origin.y + 36), fallback: CGPoint(x: -38, y: 38), minLen: 22)

            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    if is3DObject {
                        drawAxis(in: &ctx, from: origin, to: tipZ, axis: .z)
                    }
                    drawAxis(in: &ctx, from: origin, to: tipY, axis: .y)
                    drawAxis(in: &ctx, from: origin, to: tipX, axis: .x)

                    let r: CGFloat = 4.5
                    let centerRect = CGRect(x: origin.x - r, y: origin.y - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: centerRect), with: .color(.black.opacity(0.65)))
                    ctx.stroke(Path(ellipseIn: centerRect), with: .color(.white.opacity(0.95)), lineWidth: 1.5)
                }
                .allowsHitTesting(false)

                if is3DObject {
                    axisHandle(axis: .z, origin: origin, tip: tipZ, clip: currentClip, seqW: seqW, seqH: seqH)
                }
                axisHandle(axis: .y, origin: origin, tip: tipY, clip: currentClip, seqW: seqW, seqH: seqH)
                axisHandle(axis: .x, origin: origin, tip: tipX, clip: currentClip, seqW: seqW, seqH: seqH)

                if let text = liveReadout, let ax = activeAxis {
                    Text(text)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(ax.color.opacity(0.92), in: Capsule())
                        .position(x: min(max(origin.x, 48), w - 48), y: max(18, origin.y - 24))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
        }
    }

    private func clampedTip(from o: CGPoint, to raw: CGPoint, fallback: CGPoint, minLen: CGFloat = 18) -> CGPoint {
        let dx = raw.x - o.x, dy = raw.y - o.y
        let len = hypot(dx, dy)
        if len < minLen {
            return CGPoint(x: o.x + fallback.x, y: o.y + fallback.y)
        }
        let targetLen = min(max(len, 44), 92)
        return CGPoint(x: o.x + dx / len * targetLen, y: o.y + dy / len * targetLen)
    }

    private func drawAxis(in ctx: inout GraphicsContext, from o: CGPoint, to tip: CGPoint, axis: Axis) {
        let isHot = activeAxis == axis || hoveredAxis == axis
        let col = activeAxis == axis ? Color(hex: 0xFDE047) : axis.color
        let lineW: CGFloat = isHot ? 2.6 : 1.9

        var shadow = Path()
        shadow.move(to: o); shadow.addLine(to: tip)
        ctx.stroke(shadow, with: .color(.black.opacity(0.55)), lineWidth: lineW + 1.8)
        ctx.stroke(shadow, with: .color(col), lineWidth: lineW)

        let dx = tip.x - o.x, dy = tip.y - o.y
        let len = max(1, hypot(dx, dy))
        let ux = dx / len, uy = dy / len
        let px = -uy, py = ux
        let headLen: CGFloat = isHot ? 11 : 9.5
        let headW: CGFloat = isHot ? 4.8 : 4.0
        var arrow = Path()
        arrow.move(to: CGPoint(x: tip.x + ux * 2, y: tip.y + uy * 2))
        arrow.addLine(to: CGPoint(x: tip.x - ux * headLen + px * headW, y: tip.y - uy * headLen + py * headW))
        arrow.addLine(to: CGPoint(x: tip.x - ux * headLen - px * headW, y: tip.y - uy * headLen - py * headW))
        arrow.closeSubpath()
        ctx.fill(arrow, with: .color(col))
    }

    @ViewBuilder
    private func axisHandle(axis: Axis, origin: CGPoint, tip: CGPoint, clip: Clip, seqW: Double, seqH: Double) -> some View {
        let dx = tip.x - origin.x, dy = tip.y - origin.y
        let len = max(1, hypot(dx, dy))
        let ux = Double(dx / len), uy = Double(dy / len)
        let labelPos = CGPoint(x: tip.x + dx / len * 13, y: tip.y + dy / len * 13)
        let isHot = activeAxis == axis || hoveredAxis == axis
        let col = activeAxis == axis ? Color(hex: 0xFDE047) : axis.color

        Text(axis.rawValue)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(col.opacity(isHot ? 0.95 : 0.82)))
            .overlay(Circle().strokeBorder(Color.black.opacity(0.5), lineWidth: 1))
            .position(labelPos)
            .onHover { over in hoveredAxis = over ? axis : (hoveredAxis == axis ? nil : hoveredAxis) }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("viewer"))
                    .onChanged { v in
                        activeAxis = axis
                        let projPx = Double(v.translation.width) * ux + Double(v.translation.height) * uy
                        applyAxisDrag(axis: axis, projectedPx: projPx, clip: clip, seqW: seqW, seqH: seqH)
                    }
                    .onEnded { _ in
                        activeAxis = nil
                        dragStartVal = nil
                        liveReadout = nil
                        model.commitLive()
                    }
            )
    }

    private func applyAxisDrag(axis: Axis, projectedPx: Double, clip: Clip, seqW: Double, seqH: Double) {
        let t = model.playhead
        let scaleToSeq = seqW / max(1, Double(w))
        let deltaSeq = projectedPx * scaleToSeq
        let id = clip.id

        if clip.kind == .light {
            let luz = clip.resolvedLight(at: t, unitScale: 1) ?? Light3DData()
            if dragStartVal == nil {
                switch axis {
                case .x: dragStartVal = luz.posX
                case .y: dragStartVal = luz.posY
                case .z: dragStartVal = luz.posZ
                }
            }
            let nv = ((dragStartVal ?? 0) + deltaSeq).rounded()
            liveReadout = "\(axis.rawValue): \(Int(nv)) px"
            model.live(autoCommit: false) { p in
                guard let i = p.index(of: id) else { return }
                var l = p.clips[i].light3D ?? Light3DData()
                switch axis {
                case .x: l.posX = nv; if p.clips[i].hasTrack("light.posX") { p.clips[i].setKey("light.posX", nv, at: t) }
                case .y: l.posY = nv; if p.clips[i].hasTrack("light.posY") { p.clips[i].setKey("light.posY", nv, at: t) }
                case .z: l.posZ = nv; if p.clips[i].hasTrack("light.posZ") { p.clips[i].setKey("light.posZ", nv, at: t) }
                }
                p.clips[i].light3D = l
            }
            return
        }

        if clip.kind == .camera {
            let cam = clip.resolvedCamera(at: t, unitScale: 1) ?? Camera3DData()
            if dragStartVal == nil {
                switch axis {
                case .x: dragStartVal = cam.posX
                case .y: dragStartVal = cam.posY
                case .z: dragStartVal = cam.posZ
                }
            }
            let nv = ((dragStartVal ?? 0) + deltaSeq).rounded()
            liveReadout = "\(axis.rawValue): \(Int(nv)) px"
            model.live(autoCommit: false) { p in
                guard let i = p.index(of: id) else { return }
                var c = p.clips[i].camera3D ?? Camera3DData()
                switch axis {
                case .x: c.posX = nv; if p.clips[i].hasTrack("cam.posX") { p.clips[i].setKey("cam.posX", nv, at: t) }
                case .y: c.posY = nv; if p.clips[i].hasTrack("cam.posY") { p.clips[i].setKey("cam.posY", nv, at: t) }
                case .z: c.posZ = nv; if p.clips[i].hasTrack("cam.posZ") { p.clips[i].setKey("cam.posZ", nv, at: t) }
                }
                p.clips[i].camera3D = c
            }
            return
        }

        switch axis {
        case .x:
            if clip.kind == .text {
                if dragStartVal == nil { dragStartVal = clip.animValue(AnimProp.x.rawValue, base: clip.text.x - 0.5, at: t) }
                let nv = (dragStartVal ?? 0) + projectedPx / max(1, Double(w))
                liveReadout = "X: \(Int((nv * seqW).rounded())) px"
                model.live(autoCommit: false) { p in
                    guard let i = p.index(of: id) else { return }
                    p.clips[i].text.x = 0.5 + nv
                    if p.clips[i].hasTrack(AnimProp.x.rawValue) { p.clips[i].setKey(AnimProp.x.rawValue, nv, at: t) }
                }
            } else {
                let tf = clip.transform ?? ClipTransform()
                if dragStartVal == nil { dragStartVal = clip.animValue(AnimProp.x.rawValue, base: tf.x, at: t) }
                let nv = (dragStartVal ?? 0) + projectedPx / max(1, Double(w))
                liveReadout = "X: \(Int((nv * seqW).rounded())) px"
                model.live(autoCommit: false) { p in
                    guard let i = p.index(of: id) else { return }
                    var nt = p.clips[i].transform ?? ClipTransform()
                    nt.x = nt.clampedAxis(nv)
                    p.clips[i].transform = nt.isIdentity ? nil : nt
                    if p.clips[i].hasTrack(AnimProp.x.rawValue) { p.clips[i].setKey(AnimProp.x.rawValue, nv, at: t) }
                }
            }
        case .y:
            if clip.kind == .text {
                if dragStartVal == nil { dragStartVal = clip.animValue(AnimProp.y.rawValue, base: clip.text.y - 0.5, at: t) }
                let nv = (dragStartVal ?? 0) + projectedPx / max(1, Double(h))
                liveReadout = "Y: \(Int((nv * seqH).rounded())) px"
                model.live(autoCommit: false) { p in
                    guard let i = p.index(of: id) else { return }
                    p.clips[i].text.y = 0.5 + nv
                    if p.clips[i].hasTrack(AnimProp.y.rawValue) { p.clips[i].setKey(AnimProp.y.rawValue, nv, at: t) }
                }
            } else {
                let tf = clip.transform ?? ClipTransform()
                if dragStartVal == nil { dragStartVal = clip.animValue(AnimProp.y.rawValue, base: tf.y, at: t) }
                let nv = (dragStartVal ?? 0) + projectedPx / max(1, Double(h))
                liveReadout = "Y: \(Int((nv * seqH).rounded())) px"
                model.live(autoCommit: false) { p in
                    guard let i = p.index(of: id) else { return }
                    var nt = p.clips[i].transform ?? ClipTransform()
                    nt.y = nt.clampedAxis(nv)
                    p.clips[i].transform = nt.isIdentity ? nil : nt
                    if p.clips[i].hasTrack(AnimProp.y.rawValue) { p.clips[i].setKey(AnimProp.y.rawValue, nv, at: t) }
                }
            }
        case .z:
            let baseZ = clip.layer3D?.posZ ?? 0
            if dragStartVal == nil { dragStartVal = clip.animValue(AnimProp.posZ.rawValue, base: baseZ, at: t) }
            let nv = ((dragStartVal ?? 0) + deltaSeq).clamped(to: -4000...4000).rounded()
            liveReadout = "Z: \(Int(nv)) px"
            model.live(autoCommit: false) { p in
                guard let i = p.index(of: id) else { return }
                var l = p.clips[i].layer3D ?? Layer3D(is3D: true)
                l.posZ = nv
                p.clips[i].layer3D = l
                if p.clips[i].hasTrack(AnimProp.posZ.rawValue) { p.clips[i].setKey(AnimProp.posZ.rawValue, nv, at: t) }
            }
        }
    }
}

/// What the viewer shows on an empty timeline: a dashed drop area with a film frame and an arrow.
/// MOGA: márgenes de seguridad profesionales y guías sobre el visor (Action/Title Safe 90%/80%,
/// Social Safe Reels/TikTok/Shorts, Regla de tercios 3×3 y Mira central). Puramente visual, no afecta al export.
private struct SafeMarginsOverlay: View {
    let w: CGFloat
    let h: CGFloat
    let safeMargins: Bool
    let socialSafe: Bool
    let thirds: Bool
    let crosshair: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                let cw = size.width, ch = size.height

                // 1. Social Safe (Reels / TikTok / Shorts): áreas ocupadas por la interfaz móvil.
                if socialSafe {
                    let danger = Color(hex: 0xFF4A6E).opacity(0.18)
                    let edge = Color(hex: 0xFF4A6E).opacity(0.55)
                    let topH = ch * 0.14
                    let botH = ch * 0.20
                    let rightW = cw * 0.16
                    ctx.fill(Path(CGRect(x: 0, y: 0, width: cw, height: topH)), with: .color(danger))
                    ctx.fill(Path(CGRect(x: 0, y: ch - botH, width: cw, height: botH)), with: .color(danger))
                    ctx.fill(Path(CGRect(x: cw - rightW, y: topH, width: rightW, height: ch - topH - botH)), with: .color(danger))
                    let safeRect = CGRect(x: cw * 0.04, y: topH, width: cw - rightW - cw * 0.04, height: ch - topH - botH)
                    ctx.stroke(Path(safeRect), with: .color(edge), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }

                // 2. Regla de tercios (3×3)
                if thirds {
                    var grid = Path()
                    for k in 1...2 {
                        let gx = cw * CGFloat(k) / 3
                        let gy = ch * CGFloat(k) / 3
                        grid.move(to: CGPoint(x: gx, y: 0)); grid.addLine(to: CGPoint(x: gx, y: ch))
                        grid.move(to: CGPoint(x: 0, y: gy)); grid.addLine(to: CGPoint(x: cw, y: gy))
                    }
                    ctx.stroke(grid, with: .color(Color.white.opacity(0.30)), lineWidth: 0.75)
                }

                // 3. Action Safe (90%) y Title Safe (80%) — estándar broadcast / After Effects / Premiere
                if safeMargins {
                    let actionRect = CGRect(x: cw * 0.05, y: ch * 0.05, width: cw * 0.90, height: ch * 0.90)
                    let titleRect = CGRect(x: cw * 0.10, y: ch * 0.10, width: cw * 0.80, height: ch * 0.80)
                    ctx.stroke(Path(actionRect), with: .color(Color(hex: 0xC4B5FD).opacity(0.55)), lineWidth: 1)
                    ctx.stroke(Path(titleRect), with: .color(Color.white.opacity(0.72)), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))

                    // Marcas de centro en los 4 bordes del cuadro Action Safe y cruz central pequeña
                    var ticks = Path()
                    let tLen: CGFloat = 8
                    ticks.move(to: CGPoint(x: cw / 2, y: actionRect.minY)); ticks.addLine(to: CGPoint(x: cw / 2, y: actionRect.minY + tLen))
                    ticks.move(to: CGPoint(x: cw / 2, y: actionRect.maxY)); ticks.addLine(to: CGPoint(x: cw / 2, y: actionRect.maxY - tLen))
                    ticks.move(to: CGPoint(x: actionRect.minX, y: ch / 2)); ticks.addLine(to: CGPoint(x: actionRect.minX + tLen, y: ch / 2))
                    ticks.move(to: CGPoint(x: actionRect.maxX, y: ch / 2)); ticks.addLine(to: CGPoint(x: actionRect.maxX - tLen, y: ch / 2))
                    let cLen: CGFloat = 7
                    ticks.move(to: CGPoint(x: cw / 2 - cLen, y: ch / 2)); ticks.addLine(to: CGPoint(x: cw / 2 + cLen, y: ch / 2))
                    ticks.move(to: CGPoint(x: cw / 2, y: ch / 2 - cLen)); ticks.addLine(to: CGPoint(x: cw / 2, y: ch / 2 + cLen))
                    ctx.stroke(ticks, with: .color(Color.white.opacity(0.65)), lineWidth: 1)
                }

                // 4. Mira central y ejes X/Y completos
                if crosshair {
                    var axes = Path()
                    axes.move(to: CGPoint(x: cw / 2, y: 0)); axes.addLine(to: CGPoint(x: cw / 2, y: ch))
                    axes.move(to: CGPoint(x: 0, y: ch / 2)); axes.addLine(to: CGPoint(x: cw, y: ch / 2))
                    ctx.stroke(axes, with: .color(Color(hex: 0xA3E635).opacity(0.45)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                    var center = Path()
                    center.addEllipse(in: CGRect(x: cw / 2 - 5, y: ch / 2 - 5, width: 10, height: 10))
                    ctx.stroke(center, with: .color(Color(hex: 0xA3E635).opacity(0.85)), lineWidth: 1)
                }
            }
            if safeMargins {
                Text("ACTION 90%")
                    .font(Theme.mono(8.5, .medium))
                    .foregroundStyle(Color(hex: 0xC4B5FD).opacity(0.7))
                    .offset(x: w * 0.05 + 5, y: h * 0.05 + 3)
                Text("TITLE 80%")
                    .font(Theme.mono(8.5, .medium))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .offset(x: w * 0.10 + 5, y: h * 0.10 + 3)
            }
            if socialSafe {
                Text("SOCIAL UI ZONE")
                    .font(Theme.mono(8.5, .semibold))
                    .foregroundStyle(Color(hex: 0xFF7A93).opacity(0.85))
                    .offset(x: 8, y: 6)
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

private struct EmptyViewerPrompt: View {
    let hasMedia: Bool
    let onImport: () -> Void
    @State private var hovering = false

    private var p: Palette { Theme.current.isLight ? AppTheme.dark.palette : Theme.p }

    var body: some View {
        let text = Color(hex: p.text), faint = Color(hex: p.textFaint)
        let lavender = Color(hex: 0xB794F4)
        VStack(spacing: 14) {
            Image(systemName: hasMedia ? "film.stack" : "film")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(lavender.opacity(0.9))
            Text(hasMedia ? "Drag media to the timeline" : "Start with your media")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(text)
            Text(hasMedia
                 ? "Double-click any file to preview in Source Monitor, or drag it onto V1."
                 : "Import video, audio, images, or 3D models to begin editing.")
                .font(.system(size: 11.5))
                .foregroundStyle(faint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if !hasMedia {
                Button(action: onImport) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Import media")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color(hex: 0x0C0A12))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Color(hex: 0xC4B5FD) : lavender))
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Isolates per-frame `Clock` observation so playback only re-evaluates the timecode text, not `PreviewView` or `TransportBar`.
private struct LiveTimecodeField: View {
    @ObservedObject var clock: Clock
    let fps: Double
    let onJump: (Double) -> Void

    var body: some View {
        TimecodeField(time: Double(clock.frame) / fps, fps: fps, onJump: onJump)
    }
}

/// The current time. Click it to type a time to jump to: Return or clicking away goes there, Esc cancels.
private struct TimecodeField: View {
    let time: Double
    let fps: Double
    let onJump: (Double) -> Void
    @ObservedObject private var themes = ThemeStore.shared
    @State private var editing = false
    @State private var text = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused, editing { commit() }
                    }
            } else {
                Text(Timecode.string(time, fps: fps))
            }
        }
        .font(Theme.mono(20, .medium))
        .kerning(0.4)
        .foregroundStyle(Theme.text)
        .fixedSize()
        .padding(.horizontal, 7)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(editing || hovering ? Theme.field : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.text.opacity(editing ? 0.85 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onTapGesture {
            guard !editing else { return }
            text = Timecode.string(time, fps: fps)
            editing = true
            focused = true
        }
        .padding(.leading, -7)
        .help("Click to type a time")
    }

    private func commit() {
        if let t = Timecode.parse(text, fps: fps) { onJump(t) }
        editing = false
    }
}

private struct PlayButton: View {
    let playing: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.onText)
                .offset(x: playing ? 0 : 1.5)
                .frame(width: 46, height: 46)
                .background(Circle().fill(hovering ? Theme.ink : Theme.text))
                // A dark ring sets it off from the bar.
                .padding(5)
                .background(Circle().fill(Theme.transport).overlay(Circle().strokeBorder(Theme.ink.opacity(0.05))))
                .scaleEffect(hovering ? 1.05 : 1)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Play / Pause (Space)")
    }
}

/// El disco de los medios no da lo que la vista previa pide: se dice con números y se ofrece la cura
/// (proxies), en vez de dejar al montador mirando una imagen quieta.
struct PreviewShortfallBanner: View {
    @ObservedObject var model: EditorModel
    let load: PreviewLoad.Result
    @State private var working = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 12, weight: .semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text("Playback can't keep up with this disk")
                    .font(.system(size: 11, weight: .semibold))
                Text(String(format: "The edit asks %.0f MB/s; %@ gives %.0f MB/s. Proxies let it play in real time.",
                            load.required, load.volume, load.available))
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.75))
            }
            if working {
                ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 16, height: 16)
            } else {
                Button("Make Proxies") {
                    working = true
                    Task {
                        await model.makeProxies()
                        working = false
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color(hex: 0x22D3EE))
            }
            Button {
                model.previewShortfall = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color(hex: 0x22D3EE).opacity(0.4), lineWidth: 1))
    }
}
