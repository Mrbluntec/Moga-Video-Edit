import SwiftUI

struct TimelinePanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            CompositionTabBar(model: model)
            Hairline()
            TimelineToolbar(model: model)
            Hairline()
            HStack(spacing: 0) {
                TrackHeaders(model: model, view: model.view)
                    .frame(width: TimelineLayout.headerWidth)
                Hairline(vertical: true)
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        TimelineCanvasView(model: model)
                            .clipped()
                        RowScaleBar(model: model, view: model.view)
                            .frame(width: RangeBarStyle.thickness)
                    }
                    HStack(spacing: 0) {
                        ZoomScrollBar(model: model, view: model.view)
                        Theme.panel.frame(width: RangeBarStyle.thickness)
                    }
                    .frame(height: RangeBarStyle.thickness)
                }
            }
        }
        .background(Theme.bg)
    }
}

// MARK: - Composition Tabs (After Effects)

/// Barra de pestañas de composiciones en la parte superior del timeline (Main Comp + Pre-comps anidadas).
struct CompositionTabBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let comps = model.project.compositions ?? []
        let activeID = model.project.activeCompID

        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    CompTabPill(
                        title: "Main Comp",
                        symbol: "film.stack",
                        active: activeID == nil,
                        accentColor: Theme.accent
                    ) {
                        model.openComposition(nil)
                    }

                    ForEach(comps) { comp in
                        CompositionTab(model: model, comp: comp, active: activeID == comp.id)
                    }
                }
            }

            Button {
                _ = model.createComposition()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.field.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .help("New Composition")

            Spacer(minLength: 4)

            if activeID != nil {
                Button {
                    model.openComposition(nil)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.left")
                            .font(.system(size: 9, weight: .bold))
                        Text("Back to Main Comp")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help("Return to Main Composition")
            }

            Text("\(model.project.width)×\(model.project.height) · \(Int(model.project.fps.rounded())) fps")
                .font(Theme.mono(10))
                .foregroundStyle(Theme.textFaint)
                .padding(.trailing, 4)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Theme.bg)
    }
}

/// La pestaña de una composición: doble clic o menú contextual para renombrar, menú para borrar.
private struct CompositionTab: View {
    let model: EditorModel
    let comp: Composition
    let active: Bool
    @State private var renaming = false

    var body: some View {
        if renaming {
            CompositionNameField(name: comp.name) { newName in
                renaming = false
                if let newName { model.renameComposition(comp.id, to: newName) }
            }
        } else {
            pill
        }
    }

    private var pill: some View {
        CompTabPill(title: comp.name, symbol: "square.stack.3d.up.fill", active: active, accentColor: Color(hex: 0xF59E0B)) {
            model.openComposition(comp.id)
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { renaming = true })
        .contextMenu {
            Button("Rename") { renaming = true }
            Button("Delete", role: .destructive) { model.confirmDeleteComposition(comp.id) }
        }
    }
}

/// El campo de texto que sustituye a la pestaña: ↩ o perder el foco guarda, Esc cancela (entrega nil).
private struct CompositionNameField: View {
    let done: (String?) -> Void
    @State private var text: String
    @State private var finished = false
    @FocusState private var focused: Bool

    init(name: String, done: @escaping (String?) -> Void) {
        self.done = done
        _text = State(initialValue: name)
    }

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Theme.text)
            .frame(width: 120, height: 22)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.field))
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit { finish(text) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { _, now in
                if !now { finish(text) }
            }
    }

    private func finish(_ value: String?) {
        guard !finished else { return }
        finished = true
        done(value)
    }
}

private struct CompTabPill: View {
    let title: String
    let symbol: String
    let active: Bool
    let accentColor: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(active ? accentColor : Theme.textFaint)
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Theme.text : (hovering ? Theme.text : Theme.textDim))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(active ? Theme.panel : (hovering ? Theme.hover : .clear))
            )
            .overlay(alignment: .bottom) {
                if active {
                    Rectangle()
                        .fill(accentColor)
                        .frame(height: 2)
                        .padding(.horizontal, 6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Toolbar

struct TimelineToolbar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        // Left: editing tools + After Effects quick layer creators. Right: timeline modes and zoom.
        HStack(spacing: 7) {
            HStack(spacing: 2) {
                ToolKey(symbol: "cursorarrow", on: model.tool == .move && !model.penToolActive, help: "Select (V or A)") {
                    model.penToolActive = false
                    model.tool = .move
                }
                ToolKey(symbol: "scissors", on: model.tool == .cut && !model.penToolActive, help: "Cut (C)") {
                    model.penToolActive = false
                    model.tool = .cut
                }
                ToolKey(symbol: "pencil.tip", on: model.penToolActive, help: "Pen Tool — Bézier Masks & Shapes (G)") {
                    model.togglePenTool()
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1))

            TextAction(title: "Split", help: "Split at Playhead (⌘K)") { model.splitAtPlayhead() }
            TextAction(title: "Pre-comp", help: "Pre-compose Selected Layers (⌘⌥P)") {
                _ = model.precomposeSelected()
            }
            .disabled(model.selection.isEmpty)
            TextAction(title: "Delete", help: "Delete (⌫)") { model.deleteSelected() }
                .disabled(model.selection.isEmpty && model.mediaSelection.isEmpty && model.folderSelection.isEmpty)

            Rectangle().fill(Theme.ink.opacity(0.10)).frame(width: 1, height: 16).padding(.horizontal, 2)

            // MOGA: Creación rápida de capas estilo After Effects (Text, Solid, Camera, Light, Null 3D)
            HStack(spacing: 3) {
                LayerCreateChip(symbol: "textformat", label: "Text", tint: Color(hex: 0xF472B6), help: "Add Text Layer") {
                    model.addAtPlayhead(.text)
                }
                LayerCreateChip(symbol: "square.fill", label: "Solid", tint: Color(hex: 0xA3E635), help: "Add Solid / Shape Layer") {
                    model.addAtPlayhead(.solid)
                }
                LayerCreateChip(symbol: "video.fill", label: "Cam", tint: Color(hex: 0x22D3EE), help: "Add 3D Camera Layer (After Effects)") {
                    _ = model.addCameraLayer()
                }
                LayerCreateChip(symbol: "light.max", label: "Light", tint: Color(hex: 0xFBBF24), help: "Add 3D Light Layer (After Effects)") {
                    _ = model.addLightLayer()
                }
                LayerCreateChip(symbol: "viewfinder", label: "Null", tint: Color(hex: 0xC4B5FD), help: "Add 3D Null Object (Parent Controller)") {
                    _ = model.addNullObject3D()
                }
            }

            if model.project.inPoint != nil || model.project.outPoint != nil {
                RangeReadout(model: model).padding(.leading, 4)
            }
            Spacer()
            ToggleChip(title: "Strip", on: model.thumbnails, help: "Filmstrip: pictures in clips. Off shows clips as flat color by type") { model.thumbnails.toggle() }
            ToggleChip(title: "Snap", on: model.snapping, help: "Snapping (N)") { model.snapping.toggle() }
            ToggleChip(title: "Sticky", on: model.sticky, help: "Sticky Edges (⇧R): clips touching a clip that changes length move with it") { model.sticky.toggle() }
            ToggleChip(title: "Skim", on: model.skimming, help: "Skimming (K): hover the timeline to preview frames") { model.skimming.toggle() }
            ToggleChip(title: "Audio", on: model.audioScrub, help: "Audio Scrubbing (⇧S): hear sound while dragging the playhead or skimming") { model.audioScrub.toggle() }
            IconButton(symbol: "arrow.left.and.right", help: "Zoom to Fit (⇧Z)") { model.zoomToFit() }
                .padding(.leading, 4)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Theme.panel).panelTopLight()
    }
}

private struct LayerCreateChip: View {
    let symbol: String
    let label: String
    let tint: Color
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tint.opacity(hover ? 1 : 0.85))
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(hover ? Theme.text : Theme.textDim)
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Theme.raised : Theme.ink.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(hover ? tint.opacity(0.45) : Theme.ink.opacity(0.07), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help(help)
    }
}

/// The in/out range: click In or Out to go there, ✕ to clear it.
struct RangeReadout: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var themes = ThemeStore.shared
    @State private var hoveringClear = false

    var body: some View {
        let p = model.project
        let range = p.playRange
        HStack(spacing: 6) {
            point("In", p.inPoint ?? 0)
            point("Out", p.outPoint ?? p.duration)
            if let r = range {
                Text("· " + Self.length(r.end - r.start))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textFaint)
            }
            Button { model.clearRange() } label: {
                Text("✕").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hoveringClear ? Theme.text : Theme.textFaint)
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringClear = $0 }
            .help("Clear In and Out (⇧X)")
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.bg))
    }

    private func point(_ label: String, _ t: Double) -> some View {
        Button { model.seek(to: t) } label: {
            HStack(spacing: 5) {
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textFaint)
                Text(Timecode.string(t, fps: model.project.fps))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.text)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Go to \(label) (\(label == "In" ? "I" : "O") sets it)")
    }

    static func length(_ s: Double) -> String {
        if s < 60 { return s < 10 ? String(format: "%.1fs", s) : "\(Int(s.rounded()))s" }
        return Timecode.short(s)
    }
}

/// One key of the tool selector.
struct ToolKey: View {
    let symbol: String
    let on: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Glyph(symbol: symbol, size: 12)
                .foregroundStyle(on || hovering ? Theme.text : Theme.textDim)
                .frame(width: 30, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Theme.raised : .clear))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ink.opacity(on ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

/// A labelled on/off toggle.
struct ToggleChip: View {
    let title: String
    let on: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(on || hovering ? Theme.text : Theme.textDim.opacity(0.72))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(on ? Theme.accent.opacity(0.16) : (hovering ? Theme.hover : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

/// A plain text command button.
struct TextAction: View {
    let title: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

// MARK: - Zoom / scroll bars

enum RangeBarStyle {
    static let thickness: CGFloat = 15
    static let handle: CGFloat = 11
}

/// A scrollbar thumb with a grip at each end: drag the middle to scroll, drag a grip to zoom.
private struct RangeThumb: View {
    let vertical: Bool
    let hot: Int?     // 0 = start grip, 1 = body, 2 = end grip
    let active: Bool

    var body: some View {
        let lit = hot != nil || active
        ZStack {
            Capsule().fill(Theme.ink.opacity(lit ? 0.3 : 0.2))
            if vertical {
                VStack { grip(0); Spacer(minLength: 0); grip(2) }
            } else {
                HStack { grip(0); Spacer(minLength: 0); grip(2) }
            }
        }
    }

    private func grip(_ part: Int) -> some View {
        Circle()
            .fill(Theme.bg)
            // The grips work as a pair, so they light up as a pair.
            .overlay(Circle().strokeBorder(hot == 0 || hot == 2 ? Theme.ink : Theme.ink.opacity(0.6), lineWidth: 2))
            .frame(width: RangeBarStyle.handle, height: RangeBarStyle.handle)
    }
}

/// What a bar drag started from. Captured once on mouse-down; every later position is computed
/// from this, never from the previous frame, so a drag can't drift, flip handles or snap.
private final class BarDrag {
    var part = 1
    var pps: CGFloat = 0
    var scrollX: CGFloat = 0
    var scrollY: CGFloat = 0
    var rowHeight: CGFloat = 0
    var length: CGFloat = 0
    var content: CGFloat = 0
    var start: CGFloat = 0
    var mirror: CGFloat = 1
    /// What sat in the middle of the timeline when a row-zoom drag began.
    var anchor: (fixed: CGFloat, rows: CGFloat) = (0, 0)
}

/// Where a thumb's two edges end up when one grip is dragged. The dragged edge follows the mouse
/// exactly; the other edge mirrors it. An edge already at the end of the bar stays there, so the
/// other edge alone carries the change, and a grip at the end can't be pulled further out.
/// `move` is the mouse travel along the bar since the drag began; lengths are in bar points.
/// `mirror` is how far the other edge travels for each point the dragged one does: 1 keeps the
/// middle of the thumb fixed, 0 keeps the other edge fixed.
func gripDrag(part: Int, start a0: CGFloat, end b0: CGFloat, move: CGFloat, bar: CGFloat,
              minLength: CGFloat, maxLength: CGFloat, mirror: CGFloat = 1) -> (start: CGFloat, end: CGFloat) {
    // Positive `grow` pulls the dragged grip outward.
    var grow = part == 2 ? move : -move
    grow = min(grow, part == 2 ? bar - b0 : a0)
    func edges(_ g: CGFloat) -> (start: CGFloat, end: CGFloat) {
        part == 2 ? (max(0, a0 - g * mirror), b0 + g) : (a0 - g, min(bar, b0 + g * mirror))
    }
    func fits(_ g: CGFloat) -> Bool {
        let e = edges(g)
        return e.end - e.start >= minLength - 0.0001 && e.end - e.start <= maxLength + 0.0001
    }
    if !fits(grow) {
        // Length only ever increases with `grow`, so close in on the limit from the starting size.
        var ok: CGFloat = 0, bad = grow
        for _ in 0..<40 {
            let mid = (ok + bad) / 2
            if fits(mid) { ok = mid } else { bad = mid }
        }
        grow = ok
    }
    return edges(grow)
}

private func barPart(at p: CGFloat, thumb: CGFloat, length: CGFloat) -> Int? {
    guard p >= thumb - 2, p <= thumb + length + 2 else { return nil }
    let grip = min(RangeBarStyle.handle + 3, length / 3)
    if p < thumb + grip { return 0 }
    if p > thumb + length - grip { return 2 }
    return 1
}

/// Horizontal bar under the timeline. The bar is the whole scrollable timeline and the thumb is what's
/// on screen. Drag the thumb to scroll; drag either grip to zoom both sides, centred on the playhead.
struct ZoomScrollBar: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var view: TimelineViewState
    @State private var drag: BarDrag?
    @State private var hot: Int?

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let extent = CGFloat(model.extent)
            let minLen = RangeBarStyle.handle * 2 + 6
            let len = max(minLen, min(1, view.viewWidth / view.pps / extent) * w)
            let x = min(max(0, view.scrollX / view.pps / extent * w), w - len)
            ZStack(alignment: .topLeading) {
                Theme.panel
                RangeThumb(vertical: false, hot: hot, active: drag != nil)
                    .frame(width: len, height: RangeBarStyle.handle)
                    .offset(x: x, y: (geo.size.height - RangeBarStyle.handle) / 2)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard drag == nil else { return }
                if case .active(let p) = phase { hot = barPart(at: p.x, thumb: x, length: len) } else { hot = nil }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let d: BarDrag
                        if let existing = drag {
                            d = existing
                        } else {
                            d = BarDrag()
                            if let part = barPart(at: v.startLocation.x, thumb: x, length: len) {
                                d.part = part
                            } else {
                                // Click on the empty bar: centre the thumb there, then keep dragging it.
                                let start = (v.startLocation.x - len / 2) / w * extent
                                model.setView(scrollX: start * view.pps)
                                d.part = 1
                            }
                            d.pps = view.pps
                            d.scrollX = view.scrollX
                            // Zoom around the playhead: the far edge moves just enough to hold the playhead
                            // where it is on screen. With the playhead at the far edge that edge doesn't move
                            // at all; with it in the middle both edges move equally. If the playhead is off
                            // screen, or nearer the grip being dragged, fall back to the middle of the view.
                            let t = (CGFloat(model.playhead) * view.pps - view.scrollX) / max(1, view.viewWidth)
                            if d.part == 2, t >= 0, t <= 0.5 { d.mirror = t / (1 - t) }
                            else if d.part == 0, t >= 0.5, t <= 1 { d.mirror = (1 - t) / t }
                            else { d.mirror = 1 }
                            drag = d
                            hot = d.part
                        }
                        let dx = v.translation.width
                        if d.part == 1 {
                            model.setView(scrollX: d.scrollX + dx / w * extent * d.pps)
                        } else {
                            // The grip stays under the mouse and the other end mirrors it.
                            let a0 = d.scrollX / d.pps / extent * w
                            let e = gripDrag(part: d.part, start: a0, end: a0 + view.viewWidth / d.pps / extent * w, move: dx, bar: w,
                                             minLength: view.viewWidth / TimelineViewState.maxPPS / extent * w, maxLength: w,
                                             mirror: d.mirror)
                            let pps = view.viewWidth / ((e.end - e.start) / w * extent)
                            model.setView(pps: pps, scrollX: e.start / w * extent * pps)
                        }
                    }
                    .onEnded { _ in
                        drag = nil
                        hot = nil
                    }
            )
        }
        .overlay(Hairline(), alignment: .top)
    }
}

/// Vertical bar beside the timeline. The thumb's length is the row zoom (full bar at the smallest
/// rows) and its position is the scroll. Drag it to scroll; drag either grip to scale rows from both
/// ends, keeping whatever is in the middle of the timeline in the middle.
struct RowScaleBar: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var view: TimelineViewState
    @State private var drag: BarDrag?
    @State private var hot: Int?

    var body: some View {
        GeometryReader { geo in
            let top = TimelineLayout.ruler
            let h = max(1, geo.size.height - top)
            let minLen = RangeBarStyle.handle * 2 + 6
            let world = model.rowsWorld
            let len = max(minLen, model.rowWindow * h)
            let y = min(max(0, (view.scrollY - model.minScrollY) / world * h), h - len)
            ZStack(alignment: .topLeading) {
                Theme.panel
                RangeThumb(vertical: true, hot: hot, active: drag != nil)
                    .frame(width: RangeBarStyle.handle, height: len)
                    .offset(x: (geo.size.width - RangeBarStyle.handle) / 2, y: top + y)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard drag == nil else { return }
                if case .active(let p) = phase { hot = barPart(at: p.y - top, thumb: y, length: len) } else { hot = nil }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let d: BarDrag
                        if let existing = drag {
                            d = existing
                        } else {
                            d = BarDrag()
                            if let part = barPart(at: v.startLocation.y - top, thumb: y, length: len) {
                                d.part = part
                            } else {
                                model.setView(scrollY: model.minScrollY + (v.startLocation.y - top - len / 2) / h * world)
                                d.part = 1
                            }
                            d.scrollY = view.scrollY
                            d.rowHeight = view.rowHeight
                            d.length = model.rowWindow * h
                            d.content = world
                            d.start = (view.scrollY - model.minScrollY) / world * h
                            d.anchor = model.rowAnchor(at: view.scrollY + model.rowsVisible / 2)
                            drag = d
                            hot = d.part
                        }
                        let dy = v.translation.height
                        if d.part == 1 {
                            model.setView(scrollY: d.scrollY + dy / h * d.content)
                        } else {
                            // A shorter thumb means taller rows. The grip stays under the mouse and the other end mirrors it.
                            let rows = TimelineViewState.rowRange
                            let e = gripDrag(part: d.part, start: d.start, end: d.start + d.length, move: dy, bar: h,
                                             minLength: model.rowWindow(rowHeight: rows.upperBound) * h,
                                             maxLength: model.rowWindow(rowHeight: rows.lowerBound) * h)
                            // Rows are whole points tall, so take the height whose thumb is closest to the one asked for.
                            var best = view.rowHeight, miss = CGFloat.infinity
                            for r in stride(from: rows.lowerBound, through: rows.upperBound, by: 1) {
                                let off = abs(model.rowWindow(rowHeight: r) * h - (e.end - e.start))
                                if off < miss { miss = off; best = r }
                            }
                            // Whatever was in the middle of the timeline stays there, so rows grow and shrink
                            // around it instead of the view hopping as the thumb is re-fitted each step.
                            let centre = d.anchor.fixed + d.anchor.rows * best
                            model.setView(scrollY: centre - model.rowsVisible / 2, rowHeight: best)
                        }
                    }
                    .onEnded { _ in
                        drag = nil
                        hot = nil
                    }
            )
        }
        .overlay(Hairline(vertical: true), alignment: .leading)
    }
}

// MARK: - Track headers

struct TrackHeaders: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var view: TimelineViewState

    var body: some View {
        let layout = TimelineLayout(project: model.project, rowHeight: view.rowHeight, expanded: view.expandedTracks)
        let ruler = TimelineLayout.ruler
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(layout.rows, id: \.track.id) { row in
                    TrackHeader(model: model, view: view, track: row.track,
                                label: (row.track.kind == .video ? "V" : "A") + "\(row.index + 1)",
                                canDelete: model.project.tracks(row.track.kind).count > 1)
                        .frame(width: TimelineLayout.headerWidth, height: row.height)
                        .offset(y: ruler + row.y - view.scrollY)
                }
                ForEach(layout.propRows) { propRow in
                    TrackPropRowHeader(model: model, row: propRow)
                        .frame(width: TimelineLayout.headerWidth, height: propRow.height)
                        .offset(y: ruler + propRow.y - view.scrollY)
                }
                if let cy = layout.captionY, let track = model.project.captions {
                    CaptionHeader(model: model, track: track)
                        .frame(width: TimelineLayout.headerWidth, height: TimelineLayout.captionRow)
                        .offset(y: ruler + cy - view.scrollY)
                }
                AddTrackButton(label: "Video") { model.addTrack(.video) }
                    .frame(width: TimelineLayout.headerWidth, height: TimelineLayout.zone)
                    .offset(y: ruler + layout.videoZoneY - view.scrollY)
                AddTrackButton(label: "Audio") { model.addTrack(.audio) }
                    .frame(width: TimelineLayout.headerWidth, height: TimelineLayout.zone)
                    .offset(y: ruler + layout.audioZoneY - view.scrollY)

                // MOGA: Cabecera de columnas estilo After Effects alineada con las filas.
                TimelineColumnHeader(model: model)
                    .frame(width: TimelineLayout.headerWidth, height: ruler)
                    .background(Theme.panel)
                    .overlay(Hairline(), alignment: .bottom)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
        .background(Theme.bg)
    }
}

/// Los títulos de columna, con los mismos anchos y separaciones que `TrackHeader`.
private struct TimelineColumnHeader: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: TimelineLayout.columnSpacing) {
            title("LAYER", width: TimelineLayout.layerColumn)
            title("SW", width: TimelineLayout.switchColumn)
            title("SOURCE NAME", width: TimelineLayout.sourceColumn)
            title("3D", width: TimelineLayout.threeDColumn, alignment: .center)
            blurMaster
            title("MODE", width: TimelineLayout.modeColumn)
            Text("PARENT")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 10, weight: .bold, design: .monospaced))
        .foregroundStyle(Theme.textFaint)
        .padding(.horizontal, TimelineLayout.headerInset)
    }

    private func title(_ text: String, width: CGFloat, alignment: Alignment = .leading) -> some View {
        Text(text)
            .lineLimit(1)
            .frame(width: width, alignment: alignment)
    }

    /// El maestro de la composición, como el botón del timeline de After Effects.
    private var blurMaster: some View {
        Button {
            model.mutate { p in
                var m = p.motionBlur ?? MotionBlur(enabled: false)
                m.enabled.toggle()
                p.motionBlur = m
            }
        } label: {
            Text("MB")
                .foregroundStyle(model.project.motionBlur?.enabled == true ? Theme.accent : Theme.textFaint)
                .frame(width: TimelineLayout.blurColumn, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Composition Motion Blur (master switch)")
    }
}

/// The caption track's header: C1, its eye, and a click shows the caption style in the inspector.
struct CaptionHeader: View {
    @ObservedObject var model: EditorModel
    let track: CaptionTrack

    var body: some View {
        let focused = model.captionsFocused || !model.captionSelection.isEmpty
        HStack(spacing: 3) {
            Text("C1")
                .font(Theme.mono(11.5, .semibold))
                .foregroundStyle(track.hidden ? Theme.textFaint : Theme.text)
                .frame(width: 24, alignment: .leading)
            MiniKey(symbol: track.hidden ? "eye.slash" : "eye", on: track.hidden, help: track.hidden ? "Show Captions" : "Hide Captions") {
                model.setCaptionsHidden(!track.hidden)
            }
            Text("Captions")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(focused ? Theme.text : Theme.textDim)
                .padding(.leading, 4)
            Spacer(minLength: 0)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(Hairline(), alignment: .bottom)
        .contentShape(Rectangle())
        .onTapGesture { model.focusCaptions() }
        .help("Captions: click for their style")
        .contextMenu {
            Button(track.hidden ? "Show Captions" : "Hide Captions") { model.setCaptionsHidden(!track.hidden) }
            Divider()
            Button("Delete Caption Track") { model.removeCaptionTrack() }
        }
    }
}

struct AddTrackButton: View {
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                Text(label).font(.system(size: 10, weight: .medium))
                Spacer()
            }
            .foregroundStyle(hovering ? Theme.text : Theme.textFaint)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(hovering ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Add \(label) Track")
    }
}

struct TrackHeader: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var view: TimelineViewState
    let track: Track
    let label: String
    let canDelete: Bool

    private func update(_ body: @escaping (inout Track) -> Void) {
        model.mutate { $0.updateTrack(track.id, body) }
    }

    /// Clip representativo de esta pista (el seleccionado en esta pista, o bajo el cabezal, o el primero de la pista).
    private var representativeClip: Clip? {
        let onTrack = model.project.clips.filter { $0.trackID == track.id }
        if let sel = onTrack.first(where: { model.selection.contains($0.id) }) { return sel }
        let t = model.playhead
        if let atPlay = onTrack.first(where: { t >= $0.start && t <= $0.end }) { return atPlay }
        return onTrack.first
    }

    /// Etiqueta de color estilo After Effects según el tipo predominante de capa en la pista.
    private var labelSwatchColor: Color {
        if track.kind == .audio { return Color(hex: 0x4ADE80) }
        guard let c = representativeClip else { return Theme.ink.opacity(0.22) }
        switch c.kind {
        case .camera: return Color(hex: 0x22D3EE)
        case .light: return Color(hex: 0xFBBF24)
        case .model3D: return Color(hex: 0x60A5FA)
        case .text: return Color(hex: 0xF472B6)
        case .solid:
            if c.isPrecomp { return Color(hex: 0xF59E0B) }
            if c.color.a < 0.01 && c.shape == nil && c.particles == nil && (c.vectorMasks ?? []).isEmpty { return Color(hex: 0xC4B5FD) }
            return Color(hex: 0xA3E635)
        case .video, .image: return Color(hex: 0xA855F7)
        case .audio: return Color(hex: 0x4ADE80)
        }
    }

    private func shortBlend(_ mode: BlendMode?) -> String {
        guard let m = mode, m != .normal else { return "Normal" }
        let s = m.label
        return s.count > 7 ? String(s.prefix(7)) : s
    }

    /// Ojo (o M/S en audio) y candado.
    private var switches: some View {
        HStack(spacing: TimelineLayout.columnSpacing) {
            if track.kind == .audio {
                LetterToggle(letter: "M", on: track.muted, color: Color(hex: 0xF87171), help: "Mute") { update { $0.muted.toggle() } }
                LetterToggle(letter: "S", on: track.solo, color: Theme.accent, help: "Solo") { update { $0.solo.toggle() } }
            } else {
                MiniKey(symbol: track.hidden ? "eye.slash" : "eye", on: track.hidden, help: track.hidden ? "Show Layer" : "Hide Layer") {
                    update { $0.hidden.toggle() }
                }
            }
            MiniKey(symbol: "lock", on: track.locked, help: track.locked ? "Unlock Layer" : "Lock Layer") {
                update { $0.locked.toggle() }
            }
        }
    }

    var body: some View {
        let off = track.locked || (track.kind == .video ? track.hidden : !model.project.isAudible(track))
        let rep = representativeClip
        let trackClips = model.project.clips.filter { $0.trackID == track.id }
        let is3D = rep.map { $0.kind == .model3D || $0.kind == .camera || $0.kind == .light || $0.layer3D?.is3D == true } ?? false
        let expanded = view.expandedTracks.contains(track.id)
        let hasAnyKeys = trackClips.contains { $0.anim?.isEmpty == false }

        HStack(spacing: TimelineLayout.columnSpacing) {
            // AE Disclosure Chevron (despliega Transformación + Keyframes)
            if track.kind == .video {
                Button {
                    model.toggleTrackExpanded(track.id)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(expanded ? Theme.accent : (hasAnyKeys ? Theme.text : Theme.textDim))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 20, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Collapse Transform & Keyframes" : "Expand Transform & Keyframes (U: keyframed · P S R T: one property)")
            } else {
                Spacer().frame(width: 20)
            }

            // AE Layer Label color swatch
            RoundedRectangle(cornerRadius: 1.5)
                .fill(off ? labelSwatchColor.opacity(0.28) : labelSwatchColor)
                .frame(width: 4)
                .padding(.vertical, 6)

            // Track badge (V1, V2, A1…) — clic selecciona los clips de la pista
            Button {
                let ids = Set(trackClips.map(\.id))
                if !ids.isEmpty { model.selection = ids }
            } label: {
                HStack(spacing: 2) {
                    Text(label)
                        .font(Theme.mono(11, .bold))
                        .foregroundStyle(off ? Theme.textFaint : Theme.text)
                    if track.duckUnder != nil {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 7, weight: .heavy))
                            .foregroundStyle(Theme.accent)
                            .help("Ducks under another track")
                    }
                }
                .frame(width: 26, height: 22, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to select all clips on \(label)")

            switches
                .frame(width: TimelineLayout.switchColumn, alignment: .leading)

            SourceNameCell(name: rep.map { model.project.name(of: $0) }, dimmed: off)

            if track.kind == .video {
                // AE 3D Layer Switch (Cubo 3D)
                Button {
                    guard let c = rep, c.kind != .camera, c.kind != .light, c.kind != .model3D else { return }
                    let targetIDs = model.selection.intersection(Set(trackClips.map(\.id)))
                    let ids = targetIDs.isEmpty ? Set(trackClips.map(\.id)) : targetIDs
                    let next3D = !is3D
                    model.mutate { p in
                        for i in p.clips.indices where ids.contains(p.clips[i].id) {
                            var l = p.clips[i].layer3D ?? Layer3D()
                            l.is3D = next3D
                            p.clips[i].layer3D = l
                        }
                    }
                } label: {
                    Image(systemName: is3D ? "cube.fill" : "cube")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(is3D ? Color(hex: 0x22D3EE) : (rep == nil ? Theme.textFaint.opacity(0.35) : Theme.textDim))
                        .frame(width: TimelineLayout.threeDColumn, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(is3D ? Color(hex: 0x22D3EE).opacity(0.16) : Theme.field))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(is3D ? Color(hex: 0x22D3EE).opacity(0.45) : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(rep == nil || rep?.kind == .camera || rep?.kind == .light || rep?.kind == .model3D)
                .help(is3D ? "3D Layer ON (click to toggle)" : "Enable 3D Layer (After Effects)")

                // AE Motion Blur switch (por capa)
                let blurred = rep?.hasMotionBlur == true
                Button {
                    guard let c = rep, c.canMotionBlur else { return }
                    let targetIDs = model.selection.intersection(Set(trackClips.map(\.id)))
                    let ids = targetIDs.isEmpty ? Set(trackClips.map(\.id)) : targetIDs
                    model.mutate { $0.setMotionBlur(!blurred, clips: ids) }
                } label: {
                    Image(systemName: "wind")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(blurred ? Theme.accent : (rep?.canMotionBlur == true ? Theme.textDim : Theme.textFaint.opacity(0.35)))
                        .frame(width: TimelineLayout.blurColumn, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(blurred ? Theme.accent.opacity(0.16) : Theme.field))
                }
                .buttonStyle(.plain)
                .disabled(rep?.canMotionBlur != true)
                .help(blurred ? "Motion Blur ON (click to toggle)" : "Enable Motion Blur (After Effects)")

                // AE Blend Mode dropdown inline
                if let c = rep, c.isTransformable {
                    Menu {
                        ForEach(BlendMode.allCases, id: \.self) { m in
                            Button((c.blend ?? .normal) == m ? "✓ \(m.label)" : m.label) {
                                model.mutate { p in
                                    if let i = p.index(of: c.id) { p.clips[i].blend = m == .normal ? nil : m }
                                }
                            }
                        }
                    } label: {
                        Text(shortBlend(c.blend))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle((c.blend ?? .normal) == .normal ? Theme.textDim : Theme.accent)
                            .lineLimit(1)
                            .frame(width: 50, height: 22, alignment: .leading)
                            .padding(.horizontal, 5)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.field))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: TimelineLayout.modeColumn, height: 22)
                    .help("Blend Mode")
                } else {
                    Text(rep?.kind == .camera ? "Camera" : rep?.kind == .light ? "Light" : "—")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.textFaint)
                        .frame(width: TimelineLayout.modeColumn, alignment: .leading)
                }

                // AE Parent & Link column (Pick-Whip)
                if let c = rep {
                    let parentID = c.kind == .camera ? c.camera3D?.parentID : (c.kind == .light ? c.light3D?.parentID : c.layer3D?.parentID)
                    let parentName = parentID.flatMap { pid in model.project.clip(pid).map { model.project.name(of: $0) } }
                    let myTrackIdx = model.project.videoTracks.firstIndex(where: { $0.id == track.id }) ?? 0
                    let candidates = model.project.clips.filter { other in
                        other.id != c.id && other.kind != .audio && other.kind != .camera && other.kind != .light &&
                        (c.kind == .camera || c.kind == .light || (model.project.videoTracks.firstIndex(where: { $0.id == other.trackID }) ?? 0) < myTrackIdx)
                    }
                    Menu {
                        Button(parentID == nil ? "✓ None" : "None") {
                            model.mutate { p in
                                guard let i = p.index(of: c.id) else { return }
                                if p.clips[i].kind == .camera { p.clips[i].camera3D?.parentID = nil }
                                else if p.clips[i].kind == .light { p.clips[i].light3D?.parentID = nil }
                                else { p.clips[i].layer3D?.parentID = nil }
                            }
                        }
                        if !candidates.isEmpty { Divider() }
                        ForEach(candidates, id: \.id) { cand in
                            Button((parentID == cand.id ? "✓ " : "") + model.project.name(of: cand)) {
                                model.mutate { p in
                                    guard let i = p.index(of: c.id) else { return }
                                    if p.clips[i].kind == .camera { p.clips[i].camera3D?.parentID = cand.id }
                                    else if p.clips[i].kind == .light { p.clips[i].light3D?.parentID = cand.id }
                                    else {
                                        var l = p.clips[i].layer3D ?? Layer3D(is3D: true)
                                        l.parentID = cand.id
                                        p.clips[i].layer3D = l
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "link")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(parentName ?? "None")
                                .font(.system(size: 10, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(parentID != nil ? Theme.accent : Theme.textFaint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 22)
                        .padding(.horizontal, 5)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.field))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("Parent & Link (After Effects Pick-Whip)")
                } else {
                    Spacer(minLength: 0)
                }
            } else {
                Spacer(minLength: 0)
                GainPill(db: track.gainDB) { value in
                    model.live(autoCommit: false) { $0.updateTrack(track.id) { $0.gainDB = value } }
                } onEnd: {
                    model.commitLive()
                }
                LevelMeter(meters: model.meters, track: track.id)
                    .frame(width: 6)
                    .padding(.vertical, 8)
                    .padding(.leading, 3)
            }
        }
        .padding(.horizontal, TimelineLayout.headerInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(Hairline(), alignment: .bottom)
        .contextMenu {
            if track.kind == .audio {
                let others = model.project.audioTracks.enumerated().filter { $0.element.id != track.id }
                Menu("Duck Under") {
                    Toggle("None", isOn: Binding(get: { track.duckUnder == nil }, set: { _ in model.duck(track.id, under: nil) }))
                    Divider()
                    ForEach(others, id: \.element.id) { item in
                        Toggle("A\(item.offset + 1)", isOn: Binding(get: { track.duckUnder == item.element.id },
                                                                   set: { _ in model.duck(track.id, under: item.element.id) }))
                    }
                    Divider()
                    ForEach([-6.0, -12, -18, -24], id: \.self) { db in
                        Toggle("Down \(Int(-db)) dB", isOn: Binding(get: { abs(track.duckDB - db) < 0.01 },
                                                                    set: { _ in model.duck(track.id, under: track.duckUnder, amount: db) }))
                    }
                }
                Divider()
            }
            Button("Add Video Track") { model.addTrack(.video) }
            Button("Add Audio Track") { model.addTrack(.audio) }
            if canDelete {
                Divider()
                Button("Delete Track") { model.removeTrack(track.id) }
            }
        }
    }
}

/// La columna "Source Name": el clip representativo de la pista.
private struct SourceNameCell: View {
    let name: String?
    let dimmed: Bool

    var body: some View {
        Text(name ?? "—")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(name == nil || dimmed ? Theme.textFaint : Theme.text)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(width: TimelineLayout.sourceColumn, alignment: .leading)
            .help(name ?? "Empty track")
    }
}

/// A small square key with an icon, for hide and lock: white when on.
struct MiniKey: View {
    let symbol: String
    let on: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Glyph(symbol: symbol, size: 9.5, weight: .semibold)
                .foregroundStyle(on ? Theme.onText.opacity(0.85) : (hovering ? Theme.text : Theme.textDim))
                .frame(width: 20, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? Theme.text : (hovering ? Theme.hover : Theme.field)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

/// A one-letter toggle, for mute and solo.
struct LetterToggle: View {
    let letter: String
    let on: Bool
    let color: Color
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(letter)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(on ? Color.black.opacity(0.85) : (hovering ? Theme.text : Theme.textDim))
                .frame(width: 20, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(on ? color : (hovering ? Theme.hover : Theme.field)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

/// A vertical segmented level meter. Lit segments are light grey, yellow from -12 dB and red from
/// -3 dB; one segment briefly holds the recent peak; the top segment is red while the signal is at
/// full scale. Everything empties the moment playback stops. Pass no track for the output.
struct LevelMeter: View {
    enum Side { case both, left, right }
    @ObservedObject var meters: MeterState
    var track: UUID?
    /// For the output: one side, or both together.
    var side = Side.both

    private static let segment: CGFloat = 2
    private static let gap: CGFloat = 1

    private static func color(_ db: Double) -> Color {
        db > -3 ? Theme.alert : db > -12 ? Color(nsColor: Theme.NS.snap) : Theme.meterLow
    }

    var body: some View {
        let r = track.map { meters.tracks[$0] ?? MeterReading() }
            ?? (side == .left ? meters.masterLeft : side == .right ? meters.masterRight : meters.master)
        Canvas { ctx, size in
            let seg = Self.segment, gap = Self.gap
            let count = max(4, Int((size.height + gap) / (seg + gap)))
            let span = count - 1
            let lit = Int((Double(span) * ((r.level - MeterState.floor) / -MeterState.floor)).clamped(to: 0...Double(span)))
            let peak = Int((Double(span) * ((r.peak - MeterState.floor) / -MeterState.floor)).clamped(to: 0...Double(span))) - 1
            let totalH = CGFloat(count) * seg + CGFloat(count - 1) * gap
            let topY = size.height - totalH
            // Top segment: clip light.
            ctx.fill(Path(CGRect(x: 0, y: topY, width: size.width, height: seg)),
                     with: .color(r.clipped ? Theme.alert : Theme.well))
            // Remaining segments from top (span - 1) down to bottom (0).
            for step in 0..<span {
                let i = span - 1 - step
                let y = topY + CGFloat(step + 1) * (seg + gap)
                let on = i < lit || (i == peak && r.peak > MeterState.floor + 0.5)
                let col = on ? Self.color(MeterState.floor * (1 - Double(i + 1) / Double(span))) : Theme.well
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: seg)), with: .color(col))
            }
        }
        .help(r.clipped ? "Clipping" : "Level")
    }
}

/// Track level: drag sideways to change, or click to type a value (Return/click away confirms, Esc cancels).
struct GainPill: View {
    let db: Double
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var hovering = false
    @State private var startDB: Double?
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused, editing { commit() }
                    }
            } else {
                Text(formatDB(db).replacingOccurrences(of: " dB", with: ""))
            }
        }
        .font(Theme.mono(10))
        .foregroundStyle(editing || abs(db) > 0.05 ? Theme.text : Theme.textDim)
        .frame(width: 46, height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering || startDB != nil || editing ? Theme.hover : Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.text.opacity(editing ? 0.85 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { v in
                    guard !editing else { return }
                    if startDB == nil { startDB = db }
                    let raw = (startDB ?? 0) + Double(v.translation.width) * 0.15
                    onChange(min(12, max(-60, (raw * 10).rounded() / 10)))
                }
                .onEnded { _ in
                    guard startDB != nil else { return }
                    startDB = nil
                    onEnd()
                }
        )
        .simultaneousGesture(TapGesture().onEnded {
            guard !editing else { return }
            text = db <= -59.5 ? "-60" : String(format: "%.1f", db)
            editing = true
            focused = true
        })
        .help("Track level — drag, or click to type")
    }

    private func commit() {
        let cleaned = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .filter { "0123456789.-".contains($0) }
        if let v = Double(cleaned) {
            onChange(min(12, max(-60, (v * 10).rounded() / 10)))
            onEnd()
        }
        editing = false
    }
}

// MARK: - After Effects Expandable Transform & Keyframe Sub-Row

/// Sub-fila desplegable estilo After Effects para transformar propiedades y crear/navegar keyframes
/// directamente desde las capas del timeline.
private struct TrackPropRowHeader: View {
    @ObservedObject var model: EditorModel
    let row: TimelineLayout.PropRow

    private var targetClip: Clip? {
        let onTrack = model.project.clips.filter { $0.trackID == row.track.id }
        if let sel = onTrack.first(where: { model.selection.contains($0.id) }) { return sel }
        let t = model.playhead
        if let atPlay = onTrack.first(where: { t >= $0.start && t <= $0.end }) { return atPlay }
        return onTrack.first
    }

    private func readValue(of clip: Clip, at t: Double) -> Double {
        let key = row.spec.key
        if let prop = AnimProp(rawValue: key) {
            return clip.animValue(key, base: clip.baseValue(prop, at: t), at: t)
        }
        if key.hasPrefix("cam."), let cam = clip.resolvedCamera(at: t) {
            switch key {
            case "cam.posX": return cam.posX
            case "cam.posY": return cam.posY
            case "cam.posZ": return cam.posZ
            case "cam.fov":  return cam.fov
            case "cam.rotX": return cam.rotX
            case "cam.rotY": return cam.rotY
            case "cam.rotZ": return cam.rotZ
            default: return 0
            }
        }
        if key.hasPrefix("light."), let light = clip.resolvedLight(at: t) {
            switch key {
            case "light.posX": return light.posX
            case "light.posY": return light.posY
            case "light.posZ": return light.posZ
            case "light.intensity": return light.intensity
            default: return 0
            }
        }
        return 0
    }

    private func writeValue(_ raw: Double, to clipID: UUID, at t: Double, live: Bool) {
        let key = row.spec.key
        let v = raw.clamped(to: row.spec.range)
        let apply: (inout Project) -> Void = { p in
            guard let i = p.index(of: clipID) else { return }
            if p.clips[i].hasTrack(key) {
                p.clips[i].setKey(key, v, at: t)
                return
            }
            if let prop = AnimProp(rawValue: key) {
                switch prop {
                case .x:
                    if p.clips[i].kind == .text { p.clips[i].text.x = v + 0.5 }
                    else {
                        var tf = p.clips[i].transform ?? ClipTransform()
                        tf.x = v
                        p.clips[i].transform = tf
                    }
                case .y:
                    if p.clips[i].kind == .text { p.clips[i].text.y = v + 0.5 }
                    else {
                        var tf = p.clips[i].transform ?? ClipTransform()
                        tf.y = v
                        p.clips[i].transform = tf
                    }
                case .scale:
                    var tf = p.clips[i].transform ?? ClipTransform()
                    tf.scale = v
                    p.clips[i].transform = tf
                case .posZ:
                    var l = p.clips[i].layer3D ?? Layer3D(is3D: true)
                    l.posZ = v
                    p.clips[i].layer3D = l
                case .rotX:
                    var l = p.clips[i].layer3D ?? Layer3D(is3D: true)
                    l.rotX = v
                    p.clips[i].layer3D = l
                case .rotY:
                    var l = p.clips[i].layer3D ?? Layer3D(is3D: true)
                    l.rotY = v
                    p.clips[i].layer3D = l
                case .rotation:
                    var l = p.clips[i].layer3D ?? Layer3D()
                    l.rotZ = v
                    p.clips[i].layer3D = l
                    p.clips[i].setKey(key, v, at: t)
                case .opacity:
                    p.clips[i].setKey(key, v, at: t)
                default:
                    p.clips[i].setKey(key, v, at: t)
                }
                return
            }
            if key.hasPrefix("cam."), var cam = p.clips[i].camera3D {
                switch key {
                case "cam.posX": cam.posX = v
                case "cam.posY": cam.posY = v
                case "cam.posZ": cam.posZ = v
                case "cam.fov":  cam.fov = v
                case "cam.rotX": cam.rotX = v
                case "cam.rotY": cam.rotY = v
                case "cam.rotZ": cam.rotZ = v
                default: break
                }
                p.clips[i].camera3D = cam
            } else if key.hasPrefix("light."), var light = p.clips[i].light3D {
                switch key {
                case "light.posX": light.posX = v
                case "light.posY": light.posY = v
                case "light.posZ": light.posZ = v
                case "light.intensity": light.intensity = v
                default: break
                }
                p.clips[i].light3D = light
            }
        }
        if live {
            model.live(autoCommit: false, apply)
        } else {
            model.mutate(apply)
        }
    }

    var body: some View {
        let clip = targetClip
        let t = model.playhead
        let key = row.spec.key
        let hasTrack = clip?.hasTrack(key) ?? false
        let onKey = clip?.hasKey(key, at: t) ?? false
        let prevT = clip?.neighbourKey(key, from: t, forward: false)
        let nextT = clip?.neighbourKey(key, from: t, forward: true)
        let val = clip.map { readValue(of: $0, at: t) } ?? 0

        HStack(spacing: 4) {
            // AE tree guide indent
            Rectangle()
                .fill(Theme.ink.opacity(0.14))
                .frame(width: 1)
                .padding(.leading, 12)
                .padding(.trailing, 4)

            // Keyframe navigator < ◆ >
            HStack(spacing: 0) {
                Button {
                    if let prevT { model.seek(to: prevT) }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(prevT != nil ? Theme.textDim : Theme.textFaint.opacity(0.28))
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(prevT == nil)
                .help("Previous Keyframe")

                Button {
                    guard let clip else { return }
                    model.mutate { p in
                        guard let i = p.index(of: clip.id) else { return }
                        p.clips[i].toggleKey(key, current: val, at: t)
                    }
                } label: {
                    Image(systemName: onKey ? "diamond.fill" : "diamond")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(onKey ? Theme.accent : (hasTrack ? Color(hex: 0x22D3EE) : Theme.textFaint))
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(clip == nil)
                .help(onKey ? "Remove Keyframe at Playhead" : "Add Keyframe at Playhead")

                Button {
                    if let nextT { model.seek(to: nextT) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(nextT != nil ? Theme.textDim : Theme.textFaint.opacity(0.28))
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(nextT == nil)
                .help("Next Keyframe")
            }

            // Stopwatch (AE animation toggle: on = add key / off = clear all keyframes)
            Button {
                guard let clip else { return }
                model.mutate { p in
                    guard let i = p.index(of: clip.id) else { return }
                    if p.clips[i].hasTrack(key) {
                        p.clips[i].clearTrack(key)
                    } else {
                        p.clips[i].setKey(key, val, at: t)
                    }
                }
            } label: {
                Image(systemName: hasTrack ? "stopwatch.fill" : "stopwatch")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(hasTrack ? Color(hex: 0x22D3EE) : Theme.textFaint)
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(clip == nil)
            .help(hasTrack ? "Disable Animation (Clear All Keyframes)" : "Enable Animation (Add Keyframe)")

            // Property name
            Text(row.spec.label)
                .font(.system(size: 10, weight: hasTrack ? .semibold : .regular))
                .foregroundStyle(clip == nil ? Theme.textFaint.opacity(0.45) : (hasTrack ? Theme.text : Theme.textDim))
                .lineLimit(1)

            Spacer(minLength: 2)

            // Inline value scrubber
            if let clip {
                PropValueScrubber(
                    value: val,
                    spec: row.spec,
                    accented: hasTrack,
                    onChange: { newVal in writeValue(newVal, to: clip.id, at: t, live: true) },
                    onEnd: { model.commitLive() }
                )
            } else {
                Text("—")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.textFaint.opacity(0.4))
                    .frame(width: 58, alignment: .trailing)
            }
        }
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Theme.NS.lane))
        .overlay(Hairline(), alignment: .bottom)
    }
}

/// Control numérico estilo After Effects en la sub-fila de capa: arrastra horizontalmente o haz clic para escribir.
private struct PropValueScrubber: View {
    let value: Double
    let spec: TimelineLayout.PropSpec
    let accented: Bool
    let onChange: (Double) -> Void
    let onEnd: () -> Void

    @State private var hovering = false
    @State private var dragStartValue: Double?
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var formatted: String {
        let shown = value * spec.scaleDisplay
        if abs(shown) >= 100 || spec.unit == "px" {
            return String(format: "%.0f%@", shown, spec.unit)
        }
        return String(format: "%.1f%@", shown, spec.unit)
    }

    var body: some View {
        Group {
            if editing {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, f in if !f, editing { commit() } }
            } else {
                Text(formatted)
            }
        }
        .font(Theme.mono(10, .medium))
        .foregroundStyle(editing ? Theme.text : (accented ? Color(hex: 0x22D3EE) : Theme.accent))
        .frame(width: 60, height: 22, alignment: .trailing)
        .padding(.horizontal, 5)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(hovering || dragStartValue != nil || editing ? Theme.hover : Theme.field.opacity(0.65)))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(editing ? Theme.accent : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { g in
                    guard !editing else { return }
                    if dragStartValue == nil { dragStartValue = value }
                    let next = (dragStartValue ?? value) + Double(g.translation.width) * spec.step
                    onChange(next.clamped(to: spec.range))
                }
                .onEnded { _ in
                    guard dragStartValue != nil else { return }
                    dragStartValue = nil
                    onEnd()
                }
        )
        .simultaneousGesture(TapGesture().onEnded {
            guard !editing else { return }
            draft = String(format: "%.1f", value * spec.scaleDisplay)
            editing = true
            focused = true
        })
        .help("Drag sideways to scrub, or click to type")
    }

    private func commit() {
        let cleaned = draft.replacingOccurrences(of: ",", with: ".").filter { "0123456789.-".contains($0) }
        if let v = Double(cleaned) {
            onChange((v / spec.scaleDisplay).clamped(to: spec.range))
            onEnd()
        }
        editing = false
    }
}
