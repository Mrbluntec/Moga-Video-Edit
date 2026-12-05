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

            // The bar takes the whole space under the picture, so its controls sit in the middle of it.
            TransportBar(model: model, clock: model.clock, meters: model.meters, zoom: $zoom)
        }
        .background(model.viewerOnly ? Color.black : Theme.bg)
    }

    @ViewBuilder private func picture(w: CGFloat, h: CGFloat) -> some View {
                let clip = target
                ZStack(alignment: .topLeading) {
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
                    if let c = clip, c.isTransformable, let m = c.mask, m.on, !model.isPlaying, source.current == nil {
                        MaskHandles(model: model, clip: c, mask: m, w: w, h: h)
                    }
                    // MOGA: los nodos de las máscaras vectoriales + Pen Tool interactivo para curvas Bézier.
                    if !model.isPlaying, source.current == nil {
                        if let c = clip, c.isTransformable, (model.penToolActive || !(c.vectorMasks ?? []).isEmpty) {
                            VectorMaskHandles(model: model, clip: c, masks: c.vectorMasks ?? [], w: w, h: h, penMode: model.penToolActive)
                        } else if model.penToolActive {
                            PenToolEmptyCanvas(model: model, w: w, h: h)
                        }
                    }
                    // MOGA: el objetivo del seguimiento, para llevarlo sobre lo que se quiere seguir.
                    if let c = clip, c.kind == .video, let t = c.track, !model.isPlaying, source.current == nil {
                        TrackTargetHandle(model: model, clip: c, track: t, w: w, h: h)
                    }
                }
                .frame(width: w, height: h, alignment: .topLeading)
                .coordinateSpace(name: "viewer")
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("viewer"))
                        .onChanged { v in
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
                Text("Pen Tool — Click anywhere to create a freeform shape layer")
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

struct TransportBar: View {
    @ObservedObject var model: EditorModel
    let clock: Clock
    /// Redraws the times when Show time as changes.
    @ObservedObject private var themes = ThemeStore.shared
    let meters: MeterState
    @Binding var zoom: Double?

    private static let zooms: [(String, Double?)] = [("Fit", nil), ("25%", 0.25), ("50%", 0.5), ("100%", 1), ("200%", 2)]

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
                IconButton(symbol: "pencil.tip", active: model.penToolActive, size: 28, help: "Pen Tool — Draw Bezier Masks & Shapes (G)") { model.togglePenTool() }
                IconButton(symbol: "repeat", active: model.loop, size: 28, help: "Loop Playback (L)") { model.loop.toggle() }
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

/// What the viewer shows on an empty timeline: a dashed drop area with a film frame and an arrow.
private struct EmptyViewerPrompt: View {
    let hasMedia: Bool
    let onImport: () -> Void
    @State private var hovering = false

    /// The viewer is black in every theme, so on Light this uses Dark's colours, not Light's dark ones.
    private var p: Palette { Theme.current.isLight ? AppTheme.dark.palette : Theme.p }

    var body: some View {
        let text = Color(hex: p.text), faint = Color(hex: p.textFaint)
        GeometryReader { g in
            VStack(spacing: 16) {
                // MOGA: la marca en la pantalla vacía, en transparencia. Va la variante sobre oscuro: el morado
                // de la marca aclarado al mismo tono, porque el visor es negro y el morado no se leía.
                if !hasMedia {
                    Image("MogaMarkOnDark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 150, height: 50)
                        .padding(.bottom, 6)
                }
                Canvas { ctx, size in
                    let s = size.width / 74
                    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x * s, y: y * s, width: w * s, height: h * s) }
                    var frame = Path(roundedRect: r(1, 9, 58, 40), cornerRadius: 5 * s)
                    for y: CGFloat in [17, 41] { frame.move(to: CGPoint(x: 1 * s, y: y * s)); frame.addLine(to: CGPoint(x: 59 * s, y: y * s)) }
                    for x: CGFloat in [9, 19, 29, 39, 49] {
                        frame.move(to: CGPoint(x: x * s, y: 9 * s)); frame.addLine(to: CGPoint(x: x * s, y: 17 * s))
                        frame.move(to: CGPoint(x: x * s, y: 41 * s)); frame.addLine(to: CGPoint(x: x * s, y: 49 * s))
                    }
                    let style = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
                    ctx.stroke(frame, with: .color(faint), style: style)
                    var arrow = Path()
                    arrow.move(to: CGPoint(x: 66 * s, y: 4 * s)); arrow.addLine(to: CGPoint(x: 66 * s, y: 24 * s))
                    arrow.move(to: CGPoint(x: 59 * s, y: 17 * s)); arrow.addLine(to: CGPoint(x: 66 * s, y: 24 * s)); arrow.addLine(to: CGPoint(x: 73 * s, y: 17 * s))
                    ctx.stroke(arrow, with: .color(text), style: style)
                }
                .frame(width: 96, height: 70)
                // Centred when they wrap (a vertical frame is narrow), and kept off the dashed edge.
                Text(hasMedia ? "Drag media from the library to the timeline" : "Drop video, audio or images anywhere")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(text)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(hasMedia ? "or double-click it to add it at the playhead"
                              : "or press ⌘I to import  ·  MP4, MOV, MKV, WebM, WAV, MP3, JPG, PNG")
                    .font(.system(size: 11.5))
                    .foregroundStyle(faint)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22)
            .frame(width: g.size.width * 0.62, height: g.size.height * 0.58)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(hovering ? Color(hex: p.ink).opacity(0.3) : Color(hex: p.outline))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onTapGesture { if !hasMedia { onImport() } }
            .frame(width: g.size.width, height: g.size.height)
        }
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
