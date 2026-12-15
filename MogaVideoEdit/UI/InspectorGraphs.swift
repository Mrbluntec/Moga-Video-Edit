import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Split out of InspectorView.swift (no behaviour change): shared Inspector graphs
/// A clip's speed across its footage, under the Speed row. The flat middle is the speed (the same as
/// the slider). An inner dot pulled in from either edge makes a ramp; its outer dot then slides left or
/// right to say where the ramp begins, and up or down for the speed before (or after) it. Across the graph
/// is the clip's footage, which stays put while the clip's length changes.
///
/// Two shapes, picked under the graph: 4-point eases into the speed and back out; 2-point eases from one
/// speed to another and holds it to the end (its right dot sets both where the ease ends and that speed).
/// While a dot is held, its speed shows beside it, its timecode takes the clip length's place under the graph,
/// and the playhead goes to its frame.
struct SpeedRampGraph: View {
    struct Shape {
        var mid: Double
        /// Where the ramps begin and end, as fractions across the footage: in-ramp `p1...p2`, out-ramp `p3...p4`.
        var p1 = 0.0, p2 = 0.0, p3 = 1.0, p4 = 1.0
        var start: Double
        var end: Double
        var hasIn: Bool { p2 - p1 > 0.001 }
        var hasOut: Bool { p4 - p3 > 0.001 }
        /// Eases in and holds: the In shape.
        var isTwoPoint: Bool { hasIn && !hasOut }
        var mode: Mode { isTwoPoint ? .rampIn : .inOut }
    }

    let clip: Clip
    let fps: Double
    let onEditing: (Bool) -> Void
    /// The shape mid-drag, and the fraction across the footage of the dot being dragged (nil for the flat middle).
    let onChange: (Shape, Double?) -> Void
    /// A shape set in one go (the 2-point / 4-point buttons).
    let onSet: (Shape) -> Void

    private enum Part { case inStart, inEnd, outStart, outEnd, line, startLine, endLine }
    private enum DragAxis { case horizontal, vertical }
    @State private var dragging: Part?
    @State private var dragAxis: DragAxis?
    @State private var drawn: Shape?
    @State private var fromText = ""
    @State private var fromCancelled = false
    @FocusState private var fromFocused: Bool
    /// The shape the graph was in when the drag began, kept until it ends (a dot pulled away mid-drag
    /// doesn't switch it).
    @State private var draggingMode = Mode.rampIn

    /// In (ease from one speed into another and hold) or In/Out (ease in and back out). There's no Out: easing
    /// from one speed into another at the end is an In with its dots further along.
    enum Mode: String, CaseIterable { case rampIn = "in", inOut }

    private static let lo = 0.1, hi = 10.0
    private static let height: CGFloat = 76

    /// Timeline time of a point `f` of the way across a clip's footage.
    static func time(of f: Double, in clip: Clip) -> Double {
        let s0 = clip.sourceStart
        return clip.start + clip.timelineSpan(from: s0, to: s0 + clip.sourceLength * min(1, max(0, f)))
    }

    /// The clip's ramp as the graph draws it.
    private var shape: Shape {
        let s0 = clip.sourceStart, L = max(1e-6, clip.sourceLength), s1 = s0 + L
        let f = { (s: Double) in min(1, max(0, (s - s0) / L)) }
        var out = Shape(mid: clip.speed, start: clip.speed, end: clip.speed)
        if let r = clip.ramp, clip.isRamped {
            if r.inTo > r.inFrom, r.inTo > s0 + 1e-6 {
                out.p1 = f(r.inFrom)
                out.p2 = f(r.inTo)
                out.start = clip.speed(atSource: s0 + out.p1 * L)
            }
            if r.outTo > r.outFrom, r.outFrom < s1 - 1e-6 {
                out.p3 = max(out.p2, f(r.outFrom))
                out.p4 = max(out.p3, f(r.outTo))
                out.end = clip.speed(atSource: s0 + out.p4 * L)
            }
        }
        return out
    }

    private func mode(_ s: Shape) -> Mode { dragging != nil ? draggingMode : s.mode }

    private func y(_ v: Double, _ h: CGFloat) -> CGFloat {
        let n = (log(min(max(v, Self.lo), Self.hi)) - log(Self.lo)) / (log(Self.hi) - log(Self.lo))
        return 6 + (h - 12) * CGFloat(1 - n)
    }

    private func speed(_ y: CGFloat, _ h: CGFloat) -> Double {
        let n = Double(1 - (y - 6) / (h - 12))
        let v = exp(log(Self.lo) + min(1, max(0, n)) * (log(Self.hi) - log(Self.lo)))
        // A little pull toward 100%.
        return abs(log(v)) < 0.06 ? 1 : v
    }

    /// Where each dot is drawn.
    private func points(_ s: Shape, w: CGFloat, h: CGFloat) -> [(Part, CGPoint)] {
        let midY = y(s.mid, h)
        let x = { (f: Double) in min(max(5, CGFloat(f) * w), w - 5) }
        var out: [(Part, CGPoint)] = []
        // In has no way back out, so no dot to start one.
        out.append((.inEnd, CGPoint(x: x(s.p2), y: midY)))
        if mode(s) != .rampIn { out.append((.outStart, CGPoint(x: x(s.p3), y: midY))) }
        if s.hasIn { out.append((.inStart, CGPoint(x: x(s.p1), y: y(s.start, h)))) }
        if s.hasOut { out.append((.outEnd, CGPoint(x: x(s.p4), y: y(s.end, h)))) }
        return out
    }

    var body: some View {
        let s = drawn ?? shape
        VStack(spacing: 5) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        // 100%, for reference.
                        var base = Path()
                        base.move(to: CGPoint(x: 0, y: y(1, h)))
                        base.addLine(to: CGPoint(x: w, y: y(1, h)))
                        ctx.stroke(base, with: .color(Theme.ink.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        // The speed across the footage.
                        let line = curve(s, w: w, h: h)
                        var area = line
                        area.addLine(to: CGPoint(x: w, y: y(1, h)))
                        area.addLine(to: CGPoint(x: 0, y: y(1, h)))
                        area.closeSubpath()
                        ctx.fill(area, with: .color(Theme.ink.opacity(0.05)))
                        ctx.stroke(line, with: .color(Theme.text), lineWidth: 1.5)
                    }
                    ForEach(points(s, w: w, h: h), id: \.0) { part, p in dot(at: p, held: part == dragging) }
                    if let part = dragging, dragAxis == .vertical {
                        let p = anchor(part, s, w: w, h: h)
                        // The speed beside the dot or line while it's locked vertically.
                        let pct = "\(Int((speedAt(part, s) * 100).rounded()))%"
                        Text(pct)
                            .font(Theme.mono(10.5))
                            .foregroundStyle(Theme.text)
                            .fixedSize()
                            .position(x: min(max(26, p.x), w - 26), y: p.y < 16 ? p.y + 12 : p.y - 11)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if dragging == nil {
                        guard let part = hit(g.startLocation, s: s, w: w, h: h) else { return }
                        draggingMode = s.mode
                        dragging = part
                        dragAxis = (part == .line || part == .startLine || part == .endLine) ? .vertical : nil
                        drawn = s
                        onEditing(true)
                    }
                    guard let part = dragging, var d = drawn else { return }
                    if dragAxis == nil {
                        let dx = abs(g.translation.width), dy = abs(g.translation.height)
                        guard dx >= 4 || dy >= 4 else { return }
                        dragAxis = dx >= dy ? .horizontal : .vertical
                        (dragAxis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
                    }
                    guard let axis = dragAxis else { return }
                    let p = g.location
                    var f = Double(min(max(0, p.x), w) / w)
                    if p.x < 6 { f = 0 }
                    if p.x > w - 6 { f = 1 }
                    switch (part, axis) {
                    case (.inEnd, .horizontal):
                        let had = d.hasIn
                        d.p2 = min(max(f, d.p1), d.p3)
                        if !d.hasIn { d.p1 = d.p2; d.start = d.mid } else if !had { d.p1 = 0; d.start = 1 }
                    case (.outStart, .horizontal):
                        let had = d.hasOut
                        d.p3 = max(min(f, d.p4), d.p2)
                        if !d.hasOut { d.p4 = d.p3; d.end = d.mid } else if !had { d.p4 = 1; d.end = 1 }
                    case (.inStart, .horizontal):
                        // Up to its inner dot, never onto it (pulling the inner dot back out removes a ramp).
                        d.p1 = min(f, d.p2 - 0.01)
                    case (.outEnd, .horizontal):
                        d.p4 = max(f, d.p3 + 0.01)
                    case (.inEnd, .vertical), (.outStart, .vertical), (.line, _):
                        d.mid = speed(p.y, h)
                    case (.inStart, .vertical), (.startLine, _):
                        d.start = speed(p.y, h)
                    case (.outEnd, .vertical), (.endLine, _):
                        d.end = speed(p.y, h)
                    }
                    // A ramp squeezed to nothing is gone.
                    if !d.hasIn { d.p1 = 0; d.p2 = 0; d.start = d.mid }
                    if !d.hasOut { d.p3 = 1; d.p4 = 1; d.end = d.mid }
                    drawn = d
                    onChange(d, axis == .vertical ? nil : fraction(part, d))
                }.onEnded { _ in
                    guard dragging != nil else { return }
                    dragging = nil
                    dragAxis = nil
                    drawn = nil
                    NSCursor.arrow.set()
                    onEditing(false)
                })
                .onContinuousHover { phase in
                    guard dragging == nil else { return }
                    if case .active(let p) = phase {
                        switch hit(p, s: s, w: w, h: h) {
                        case .inEnd, .outStart, .inStart, .outEnd: NSCursor.fourWayArrow.set()
                        case .line, .startLine, .endLine: NSCursor.resizeUpDown.set()
                        case nil: NSCursor.arrow.set()
                        }
                    } else {
                        NSCursor.arrow.set()
                    }
                }
            }
            .frame(height: Self.height)
            HStack(spacing: 4) {
                modes(s)
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Text("From")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                    TextField("", text: $fromText)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .focused($fromFocused)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.text)
                        .frame(width: 36)
                        .onSubmit { fromFocused = false }
                        .onExitCommand { fromCancelled = true; fromFocused = false }
                        .onChange(of: fromFocused) { _, focused in
                            if focused {
                                fromCancelled = false
                            } else {
                                if !fromCancelled { commitFrom(s) }
                                fromText = "\(Int((shape.start * 100).rounded()))%"
                            }
                        }
                        .onChange(of: s.start) { _, v in
                            if !fromFocused { fromText = "\(Int((v * 100).rounded()))%" }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .inspectorDiscardFocus)) { _ in
                            if fromFocused {
                                fromCancelled = true
                                fromFocused = false
                                fromText = "\(Int((shape.start * 100).rounded()))%"
                            }
                        }
                        .onAppear { fromText = "\(Int((s.start * 100).rounded()))%" }
                }
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
                // How long the clip plays with its ramp. (A held dot's time shows on the playhead, which follows it.)
                Text(RangeReadout.length(clip.duration))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.textDim)
                    .help("How long the clip plays with its ramp")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
    }

    private func commitFrom(_ s: Shape) {
        let cleaned = fromText.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pct = Double(cleaned), pct.isFinite else { return }
        let next = (pct / 100).clamped(to: Self.lo...Self.hi)
        var d = s
        let mirrored = abs(d.end - d.start) < 1e-4
        d.start = next
        if d.hasOut, mirrored { d.end = next }
        if !d.hasIn { d.p1 = 0; d.p2 = min(0.25, d.p3) }
        onSet(d)
    }

    /// In, In/Out.
    private func modes(_ s: Shape) -> some View {
        ShapeLabels(options: [(Mode.rampIn, "In", "Ease from one speed into another"),
                              (.inOut, "In/Out", "Ease into the speed and back out")],
                    picked: mode(s)) { pick($0, from: s) }
    }

    /// Switches shape, keeping as much of the ramp as fits the other one.
    private func pick(_ m: Mode, from s: Shape) {
        guard m != s.mode else { return }
        // Just the ease in: the one ease there is, or the way out turned round to come in.
        let asIn = { (s: Shape) -> Shape in
            var d = s
            if d.hasIn { d.p3 = 1; d.p4 = 1; d.end = d.mid; return d }
            return Shape(mid: s.end, p1: s.p3, p2: s.p4, p3: 1, p4: 1, start: s.mid, end: s.end)
        }
        var d: Shape
        switch m {
        case .rampIn:
            d = asIn(s)
        case .inOut:
            // Ease back to the starting speed, in the room after the first ease (made if there's little).
            d = asIn(s)
            if d.p2 > 0.6 {
                let k = 0.6 / d.p2
                d.p1 *= k; d.p2 *= k
            }
            let room = 1 - d.p2
            d.p3 = d.p2 + room * 0.4
            d.p4 = d.p2 + room * 0.7
            d.end = d.start
        }
        onSet(d)
    }

    /// Where a part's speed label hangs.
    private func anchor(_ part: Part, _ s: Shape, w: CGFloat, h: CGFloat) -> CGPoint {
        let x = { (f: Double) in min(max(5, CGFloat(f) * w), w - 5) }
        switch part {
        case .inStart: return CGPoint(x: x(s.p1), y: y(s.start, h))
        case .outEnd: return CGPoint(x: x(s.p4), y: y(s.end, h))
        case .inEnd: return CGPoint(x: x(s.p2), y: y(s.mid, h))
        case .outStart: return CGPoint(x: x(s.p3), y: y(s.mid, h))
        case .line: return CGPoint(x: CGFloat(s.p2 + s.p3) / 2 * w, y: y(s.mid, h))
        case .startLine: return CGPoint(x: CGFloat(s.p1) / 2 * w, y: y(s.start, h))
        case .endLine: return CGPoint(x: CGFloat(s.p4 + 1) / 2 * w, y: y(s.end, h))
        }
    }

    /// How far across the footage a dot is.
    private func fraction(_ part: Part, _ s: Shape) -> Double {
        switch part {
        case .inStart: s.p1
        case .inEnd: s.p2
        case .outStart: s.p3
        case .outEnd: s.p4
        case .line: (s.p2 + s.p3) / 2
        case .startLine: s.p1 / 2
        case .endLine: (s.p4 + 1) / 2
        }
    }

    private func speedAt(_ part: Part, _ s: Shape) -> Double {
        switch part {
        case .inStart, .startLine: s.start
        case .outEnd, .endLine: s.end
        case .inEnd, .outStart, .line: s.mid
        }
    }

    /// The speed line: flat at the start speed, eased into the middle speed, held, eased out to the end speed.
    private func curve(_ s: Shape, w: CGFloat, h: CGFloat) -> Path {
        let ease = { (u: Double) in u * u * (3 - 2 * u) }
        let blend = { (a: Double, b: Double, u: Double) in exp(log(a) + (log(b) - log(a)) * ease(min(1, max(0, u)))) }
        let at = { (x: Double) -> Double in
            if s.hasIn, x < s.p2 { return x <= s.p1 ? s.start : blend(s.start, s.mid, (x - s.p1) / (s.p2 - s.p1)) }
            if s.hasOut, x > s.p3 { return x >= s.p4 ? s.end : blend(s.mid, s.end, (x - s.p3) / (s.p4 - s.p3)) }
            return s.mid
        }
        var path = Path()
        let n = 160
        for i in 0...n {
            let x = Double(i) / Double(n)
            let pt = CGPoint(x: CGFloat(x) * w, y: y(at(x), h))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }

    /// The nearest dot within reach (an inner dot when they sit together), else the flat middle.
    private func hit(_ p: CGPoint, s: Shape, w: CGFloat, h: CGFloat) -> Part? {
        var near: (part: Part, d: CGFloat)?
        for (part, at) in points(s, w: w, h: h) {
            let d: CGFloat = hypot(p.x - at.x, p.y - at.y)
            guard d < 10 else { continue }
            let inner = part == Part.inEnd || part == Part.outStart
            if let n = near {
                // Two dots together: the inner one, which makes or shapes the ramp.
                if abs(n.d - d) < 2 { if inner { near = (part, d) } } else if d < n.d { near = (part, d) }
            } else {
                near = (part, d)
            }
        }
        if let near {
            // Inner dots on top of each other: whichever side the drag is toward.
            if mode(s) == .inOut, near.part == Part.inEnd || near.part == Part.outStart {
                let x2 = CGFloat(s.p2) * w, x3 = CGFloat(s.p3) * w
                if abs(x2 - x3) < 10 { return p.x < (x2 + x3) / 2 ? .inEnd : .outStart }
            }
            return near.part
        }
        let midY = y(s.mid, h)
        if p.x > CGFloat(s.p2) * w, p.x < CGFloat(s.p3) * w, abs(p.y - midY) < 8 { return .line }
        if s.hasIn, p.x < CGFloat(s.p1) * w, abs(p.y - y(s.start, h)) < 8 { return .startLine }
        if s.hasOut, p.x > CGFloat(s.p4) * w, abs(p.y - y(s.end, h)) < 8 { return .endLine }
        return nil
    }

    private func dot(at p: CGPoint, held: Bool) -> some View {
        let size: CGFloat = held ? 12 : 10
        return Circle().fill(Theme.text).frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Theme.field, lineWidth: 2.5).padding(-2.5))
            .position(p)
            .allowsHitTesting(false)
    }
}

/// The zoom on Scale, drawn like the speed ramp: across is the clip, up is the scale, from the full frame
/// (100%) at the bottom to the zoomed-in Scale. The dots set when each move starts and ends; the top line sets
/// the Scale. Along the bottom: In, In/Out, Out; and smooth or even moves.
struct ZoomGraph: View {
    let clip: Clip
    let zoom: ZoomMove
    let scale: Double
    let fps: Double
    let onEditing: (Bool) -> Void
    /// Mid-drag: the zoom, the scale, and the time into the clip of the dot held (nil for vertical drags).
    let onChange: (ZoomMove, Double, Double?) -> Void
    /// A change made in one go (the buttons or typed From/To value).
    let onSet: (ZoomMove) -> Void

    private enum Part { case p1, p2, p3, p4, startLine, line }
    private enum DragAxis { case horizontal, vertical }
    @State private var dragging: Part?
    @State private var dragAxis: DragAxis?
    @State private var drawn: (zoom: ZoomMove, scale: Double)?
    @State private var fromText = ""
    @State private var fromCancelled = false
    @FocusState private var fromFocused: Bool

    private static let height: CGFloat = 76
    /// Graph vertical bounds held during a drag so it doesn't rescale under the pointer.
    @State private var dragBounds: (lo: Double, top: Double)?
    /// The highest top shown for this clip: the graph steps up when a zoom needs more room, never back down.
    @State private var keptTop = 0.0

    /// The graph's height in fixed steps: 300%, then 500%, then 1000%. A zoom at (or dragged to) a step's
    /// top moves the graph up to the next.
    private static func step(for scale: Double) -> Double {
        [3.0, 5.0].first { scale < $0 * 0.97 } ?? ClipTransform.scaleRange.upperBound
    }

    private var length: Double { max(clip.duration, 1e-6) }

    private var bounds: (lo: Double, top: Double) {
        if let dragBounds { return dragBounds }
        let hi = max(scale, zoom.startScale)
        let lo = min(1.0, min(scale, zoom.startScale))
        return (max(ClipTransform.scaleRange.lowerBound, lo < 0.99 ? lo * 0.85 : 1.0), max(Self.step(for: hi), keptTop))
    }

    private func y(_ v: Double, _ h: CGFloat) -> CGFloat {
        let b = bounds
        let n = (log(min(max(v, b.lo), b.top)) - log(b.lo)) / max(1e-6, log(b.top) - log(b.lo))
        return 6 + (h - 12) * CGFloat(1 - n)
    }

    private func scaleFromY(_ y: CGFloat, _ h: CGFloat) -> Double {
        let b = bounds
        let n = Double(1 - (y - 6) / (h - 12))
        let v = exp(log(b.lo) + min(1, max(0, n)) * (log(b.top) - log(b.lo)))
        // Gentle snap toward 100%.
        if abs(v - 1.0) < 0.04 { return 1.0 }
        return max(ClipTransform.scaleRange.lowerBound, (v * 100).rounded() / 100)
    }

    private func x(_ t: Double, _ w: CGFloat) -> CGFloat { min(max(5, CGFloat(t / length) * w), w - 5) }

    private func time(_ part: Part, _ z: ZoomMove) -> Double {
        switch part {
        case .p1: return z.p1
        case .p2: return z.p2
        case .p3: return z.p3
        case .p4: return z.p4
        case .startLine: return z.mode == .zoomOut ? min(max(z.p4, 0), max(0, length - 1e-3)) : min(max(z.p1, 0), max(0, length - 1e-3))
        case .line: return z.mode == .zoomOut ? z.p3 : z.p2
        }
    }

    /// The dots this mode has, and where each sits.
    private func dots(_ z: ZoomMove, _ s: Double, w: CGFloat, h: CGFloat) -> [(Part, CGPoint)] {
        let yEnd = y(s, h), yStart = y(z.startScale, h)
        var out: [(Part, CGPoint)] = []
        if z.mode != .zoomOut {
            out.append((.p1, CGPoint(x: x(z.p1, w), y: yStart)))
            out.append((.p2, CGPoint(x: x(z.p2, w), y: yEnd)))
        }
        if z.mode != .zoomIn {
            out.append((.p3, CGPoint(x: x(z.p3, w), y: yEnd)))
            out.append((.p4, CGPoint(x: x(z.p4, w), y: yStart)))
        }
        return out
    }

    private func startSpans(_ z: ZoomMove) -> [(Double, Double)] {
        switch z.mode {
        case .zoomIn: return [(0, z.p1)]
        case .zoomOut: return [(z.p4, length)]
        case .inOut: return [(0, z.p1), (z.p4, length)]
        }
    }

    var body: some View {
        let z = drawn?.zoom ?? zoom, s = drawn?.scale ?? scale
        VStack(spacing: 5) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        // The full frame (100%), for reference.
                        var base = Path()
                        let refY = y(1, h)
                        base.move(to: CGPoint(x: 0, y: refY))
                        base.addLine(to: CGPoint(x: w, y: refY))
                        ctx.stroke(base, with: .color(Theme.ink.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        let line = curve(z, s, w: w, h: h)
                        var area = line
                        area.addLine(to: CGPoint(x: w, y: refY))
                        area.addLine(to: CGPoint(x: 0, y: refY))
                        area.closeSubpath()
                        ctx.fill(area, with: .color(Theme.ink.opacity(0.05)))
                        ctx.stroke(line, with: .color(Theme.text), lineWidth: 1.5)
                    }
                    ForEach(dots(z, s, w: w, h: h), id: \.0) { part, p in dot(at: p, held: part == dragging) }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if dragging == nil {
                        guard let part = hit(g.startLocation, z, s, w: w, h: h) else { return }
                        dragBounds = bounds
                        dragging = part
                        dragAxis = (part == .line || part == .startLine) ? .vertical : nil
                        drawn = (z, s)
                        onEditing(true)
                    }
                    guard let part = dragging, var d = drawn else { return }
                    if dragAxis == nil {
                        let dx = abs(g.translation.width), dy = abs(g.translation.height)
                        guard dx >= 4 || dy >= 4 else { return }
                        dragAxis = dx >= dy ? .horizontal : .vertical
                        (dragAxis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
                    }
                    guard let axis = dragAxis else { return }
                    var t = Double(min(max(0, g.location.x), w) / w) * length
                    if g.location.x < 6 { t = 0 }
                    if g.location.x > w - 6 { t = length }
                    t = (t * fps).rounded() / fps
                    let gap = 1 / fps
                    switch (part, axis) {
                    case (.p1, .horizontal): d.zoom.p1 = min(t, d.zoom.p2 - gap)
                    case (.p2, .horizontal): d.zoom.p2 = min(max(t, d.zoom.p1 + gap), d.zoom.mode == .inOut ? d.zoom.p3 : length)
                    case (.p3, .horizontal): d.zoom.p3 = max(min(t, d.zoom.p4 - gap), d.zoom.mode == .inOut ? d.zoom.p2 : 0)
                    case (.p4, .horizontal): d.zoom.p4 = max(t, d.zoom.p3 + gap)
                    case (.p1, .vertical), (.p4, .vertical), (.startLine, _):
                        let next = scaleFromY(g.location.y, h)
                        d.zoom.from = abs(next - 1) < 1e-4 ? nil : next
                    case (.p2, .vertical), (.p3, .vertical), (.line, _):
                        d.scale = scaleFromY(g.location.y, h)
                    }
                    d.zoom.p1 = max(0, d.zoom.p1); d.zoom.p4 = min(length, d.zoom.p4)
                    drawn = d
                    onChange(d.zoom, d.scale, axis == .vertical ? time(part, d.zoom) : time(part, d.zoom))
                }.onEnded { _ in
                    guard dragging != nil else { return }
                    if let d = drawn { keptTop = max(keptTop, Self.step(for: max(d.scale, d.zoom.startScale)), dragBounds?.top ?? 0) }
                    dragging = nil
                    dragAxis = nil
                    drawn = nil
                    dragBounds = nil
                    NSCursor.arrow.set()
                    onEditing(false)
                })
                .onContinuousHover { phase in
                    guard dragging == nil else { return }
                    if case .active(let p) = phase {
                        switch hit(p, z, s, w: w, h: h) {
                        case .line, .startLine: NSCursor.resizeUpDown.set()
                        case nil: NSCursor.arrow.set()
                        default: NSCursor.fourWayArrow.set()
                        }
                    } else {
                        NSCursor.arrow.set()
                    }
                }
            }
            .frame(height: Self.height)
            // The shapes on the left, From/To scale in the middle, smooth or linear on the right.
            HStack(spacing: 4) {
                modes(z)
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Text(z.mode == .zoomOut ? "To" : "From")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                    TextField("", text: $fromText)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .focused($fromFocused)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.text)
                        .frame(width: 36)
                        .onSubmit { fromFocused = false }
                        .onExitCommand { fromCancelled = true; fromFocused = false }
                        .onChange(of: fromFocused) { _, focused in
                            if focused {
                                fromCancelled = false
                            } else {
                                if !fromCancelled { commitFrom(z) }
                                fromText = "\(Int((zoom.startScale * 100).rounded()))%"
                            }
                        }
                        .onChange(of: zoom.startScale) { _, v in
                            if !fromFocused { fromText = "\(Int((v * 100).rounded()))%" }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .inspectorDiscardFocus)) { _ in
                            if fromFocused {
                                fromCancelled = true
                                fromFocused = false
                                fromText = "\(Int((zoom.startScale * 100).rounded()))%"
                            }
                        }
                        .onAppear { fromText = "\(Int((z.startScale * 100).rounded()))%" }
                }
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
                easing(z)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
    }

    private func commitFrom(_ z: ZoomMove) {
        let cleaned = fromText.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pct = Double(cleaned), pct.isFinite else { return }
        let next = (pct / 100).clamped(to: ClipTransform.scaleRange)
        var d = z
        d.from = abs(next - 1) < 1e-4 ? nil : next
        if d != z { onSet(d) }
    }

    /// In, In/Out, Out.
    private func modes(_ z: ZoomMove) -> some View {
        ShapeLabels(options: [(ZoomMove.Mode.zoomIn, "In", "Zoom in"),
                              (.inOut, "In/Out", "Zoom in, hold, and back out"),
                              (.zoomOut, "Out", "Zoom out")],
                    picked: z.mode) { pick($0) }
    }

    /// Smooth (eased) or even moves.
    private func easing(_ z: ZoomMove) -> some View {
        HStack(spacing: 1.5) {
            ForEach([true, false], id: \.self) { smooth in
                Button {
                    var d = z; d.smooth = smooth
                    if d != z { onSet(d) }
                } label: {
                    EaseGlyph(smooth: smooth)
                        .stroke(Theme.text.opacity(z.smooth == smooth ? 1 : 0.55), lineWidth: 1.3)
                        .frame(width: 9, height: 7)
                        .frame(width: 20, height: 15)
                        .background(RoundedRectangle(cornerRadius: 3).fill(z.smooth == smooth ? Theme.ink.opacity(0.14) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(smooth ? "Smooth: eases into and out of each move" : "Linear: moves at an even pace")
            }
        }
        .padding(1.5)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
    }

    /// Another mode, starting fresh for it (keeping smooth or linear and starting scale).
    private func pick(_ m: ZoomMove.Mode) {
        guard m != zoom.mode else { return }
        var d = ZoomMove.starter(m, length: length)
        d.smooth = zoom.smooth
        d.from = zoom.from
        onSet(d)
    }

    /// Where the top line runs, between the dots at the zoomed-in scale.
    private func lineSpan(_ z: ZoomMove) -> (Double, Double) {
        switch z.mode {
        case .zoomIn: (z.p2, length)
        case .zoomOut: (0, z.p3)
        case .inOut: (z.p2, z.p3)
        }
    }

    private func curve(_ z: ZoomMove, _ s: Double, w: CGFloat, h: CGFloat) -> Path {
        var path = Path()
        let n = 160
        let s0 = max(z.startScale, 1e-3), s1 = max(s, 1e-3)
        for i in 0...n {
            let u = Double(i) / Double(n) * length
            let v = exp(log(s0) + (log(s1) - log(s0)) * z.amount(at: u))
            let pt = CGPoint(x: CGFloat(u / length) * w, y: y(v, h))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }

    private func hit(_ p: CGPoint, _ z: ZoomMove, _ s: Double, w: CGFloat, h: CGFloat) -> Part? {
        var near: (part: Part, d: CGFloat)?
        for (part, at) in dots(z, s, w: w, h: h) {
            let d = hypot(p.x - at.x, p.y - at.y)
            if d < 10, d < (near?.d ?? .infinity) { near = (part, d) }
        }
        if let near { return near.part }
        let span = lineSpan(z)
        if p.x > x(span.0, w), p.x < x(span.1, w), abs(p.y - y(s, h)) < 8 { return .line }
        for ss in startSpans(z) {
            if p.x > x(ss.0, w), p.x < x(ss.1, w), abs(p.y - y(z.startScale, h)) < 8 { return .startLine }
        }
        return nil
    }

    private func dot(at p: CGPoint, held: Bool) -> some View {
        let size: CGFloat = held ? 12 : 10
        return Circle().fill(Theme.text).frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Theme.field, lineWidth: 2.5).padding(-2.5))
            .position(p)
            .allowsHitTesting(false)
    }
}

/// An animated move on X or Y, matching `ZoomGraph`: across is the clip, up is position (-reach...+reach,
/// with a dashed centre line at 0). Dots set both timing (left/right) and start/end position (up/down);
/// either flat line drags its start or end position up/down, and the `From` field lets an exact start pixel
/// be typed to match an adjacent clip.
struct AxisGraph: View {
    let clip: Clip
    let move: AxisMove
    /// The clip's target offset (`x` or `y`) in normalized coordinates.
    let target: Double
    /// Half-span of the graph's vertical axis in normalized coordinates.
    let reach: Double
    /// Frame pixel width (for X) or height (for Y) used for readouts and typing.
    let dimension: Double
    /// -1 when zoomed in (matching `ParamRow` where positive X/Y frames right/down), +1 at or below 100%.
    let sign: Double
    let fps: Double
    let onEditing: (Bool) -> Void
    /// Mid-drag: the updated move, updated target offset, and time into clip of the point held.
    let onChange: (AxisMove, Double, Double?) -> Void
    /// One-shot update (mode pills, easing toggle, or typed `From` value).
    let onSet: (AxisMove) -> Void

    private enum Part { case p1, p2, p3, p4, startLine, endLine }
    private enum DragAxis { case horizontal, vertical }
    @State private var dragging: Part?
    @State private var dragAxis: DragAxis?
    @State private var drawn: (move: AxisMove, target: Double)?
    @State private var fromText = ""
    @State private var fromCancelled = false
    @FocusState private var fromFocused: Bool

    private static let height: CGFloat = 76
    private var length: Double { max(clip.duration, 1e-6) }
    private var span: Double { max(reach, 0.05) }

    /// Converts internal normalized offset -> Y coordinate on the graph (display positive is up).
    private func y(_ v: Double, _ h: CGFloat) -> CGFloat {
        let disp = sign * v
        let n = (min(max(disp, -span), span) + span) / (2 * span)
        return 6 + (h - 12) * CGFloat(1 - n)
    }

    /// Converts Y coordinate on the graph -> internal normalized offset (whole pixels).
    private func offset(_ y: CGFloat, _ h: CGFloat) -> Double {
        let n = min(max(Double(1 - (y - 6) / (h - 12)), 0), 1)
        let disp = (n * 2 - 1) * span
        let px = (disp * dimension).rounded()
        return sign * (px / max(dimension, 1)).clamped(to: -span...span)
    }

    private func x(_ t: Double, _ w: CGFloat) -> CGFloat { min(max(5, CGFloat(t / length) * w), w - 5) }

    private func displayString(_ v: Double) -> String {
        "\(Int((sign * v * dimension).rounded()))"
    }

    private func dots(_ m: AxisMove, _ endVal: Double, w: CGFloat, h: CGFloat) -> [(Part, CGPoint)] {
        let yStart = y(m.from, h), yEnd = y(endVal, h)
        var out: [(Part, CGPoint)] = []
        if m.mode != .zoomOut {
            out.append((.p1, CGPoint(x: x(m.p1, w), y: yStart)))
            out.append((.p2, CGPoint(x: x(m.p2, w), y: yEnd)))
        }
        if m.mode != .zoomIn {
            out.append((.p3, CGPoint(x: x(m.p3, w), y: yEnd)))
            out.append((.p4, CGPoint(x: x(m.p4, w), y: yStart)))
        }
        return out
    }

    private func startSpans(_ m: AxisMove) -> [(Double, Double)] {
        switch m.mode {
        case .zoomIn: return [(0, m.p1)]
        case .zoomOut: return [(m.p4, length)]
        case .inOut: return [(0, m.p1), (m.p4, length)]
        }
    }

    private func endSpan(_ m: AxisMove) -> (Double, Double) {
        switch m.mode {
        case .zoomIn: return (m.p2, length)
        case .zoomOut: return (0, m.p3)
        case .inOut: return (m.p2, m.p3)
        }
    }

    private func focusTime(_ part: Part, _ m: AxisMove) -> Double {
        switch part {
        case .p1: return m.p1
        case .p2: return m.p2
        case .p3: return m.p3
        case .p4: return m.p4
        case .startLine: return m.startTime(length: length)
        case .endLine: return m.targetTime(length: length)
        }
    }

    var body: some View {
        let m = drawn?.move ?? move, endVal = drawn?.target ?? target
        VStack(spacing: 5) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        // Dashed centre line (0) for reference.
                        var base = Path()
                        let mid = y(0, h)
                        base.move(to: CGPoint(x: 0, y: mid))
                        base.addLine(to: CGPoint(x: w, y: mid))
                        ctx.stroke(base, with: .color(Theme.ink.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        let line = curve(m, endVal, w: w, h: h)
                        var area = line
                        area.addLine(to: CGPoint(x: w, y: mid))
                        area.addLine(to: CGPoint(x: 0, y: mid))
                        area.closeSubpath()
                        ctx.fill(area, with: .color(Theme.ink.opacity(0.05)))
                        ctx.stroke(line, with: .color(Theme.text), lineWidth: 1.5)
                    }
                    ForEach(dots(m, endVal, w: w, h: h), id: \.0) { part, p in dot(at: p, held: part == dragging) }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if dragging == nil {
                        guard let part = hit(g.startLocation, m, endVal, w: w, h: h) else { return }
                        dragging = part
                        dragAxis = (part == .startLine || part == .endLine) ? .vertical : nil
                        drawn = (m, endVal)
                        onEditing(true)
                    }
                    guard let part = dragging, var d = drawn else { return }
                    if dragAxis == nil {
                        let dx = abs(g.translation.width), dy = abs(g.translation.height)
                        guard dx >= 4 || dy >= 4 else { return }
                        dragAxis = dx >= dy ? .horizontal : .vertical
                        (dragAxis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
                    }
                    guard let axis = dragAxis else { return }
                    var t = Double(min(max(0, g.location.x), w) / w) * length
                    if g.location.x < 6 { t = 0 }
                    if g.location.x > w - 6 { t = length }
                    t = (t * fps).rounded() / fps
                    let gap = 1 / fps
                    switch (part, axis) {
                    case (.p1, .horizontal):
                        d.move.p1 = min(t, d.move.p2 - gap)
                    case (.p2, .horizontal):
                        d.move.p2 = min(max(t, d.move.p1 + gap), d.move.mode == .inOut ? d.move.p3 : length)
                    case (.p3, .horizontal):
                        d.move.p3 = max(min(t, d.move.p4 - gap), d.move.mode == .inOut ? d.move.p2 : 0)
                    case (.p4, .horizontal):
                        d.move.p4 = max(t, d.move.p3 + gap)
                    case (.p1, .vertical), (.p4, .vertical), (.startLine, _):
                        d.move.from = offset(g.location.y, h)
                    case (.p2, .vertical), (.p3, .vertical), (.endLine, _):
                        d.target = offset(g.location.y, h)
                    }
                    d.move.p1 = max(0, d.move.p1); d.move.p4 = min(length, d.move.p4)
                    drawn = d
                    onChange(d.move, d.target, focusTime(part, d.move))
                }.onEnded { _ in
                    guard dragging != nil else { return }
                    dragging = nil
                    dragAxis = nil
                    drawn = nil
                    NSCursor.arrow.set()
                    onEditing(false)
                })
                .onContinuousHover { phase in
                    guard dragging == nil else { return }
                    if case .active(let p) = phase {
                        switch hit(p, m, endVal, w: w, h: h) {
                        case .startLine, .endLine: NSCursor.resizeUpDown.set()
                        case nil: NSCursor.arrow.set()
                        default: NSCursor.fourWayArrow.set()
                        }
                    } else {
                        NSCursor.arrow.set()
                    }
                }
            }
            .frame(height: Self.height)
            // Bottom bar: In / In-Out / Out on the left, exact From/To readout in the middle, Smooth / Linear on the right.
            HStack(spacing: 4) {
                ShapeLabels(options: [(ZoomMove.Mode.zoomIn, "In", "Move from start to target"),
                                      (.inOut, "In/Out", "Move to target, hold, and back"),
                                      (.zoomOut, "Out", "Move from target back to start")],
                            picked: m.mode) { nextMode in
                    guard nextMode != m.mode else { return }
                    var d = AxisMove.starter(nextMode, from: m.from, length: length)
                    d.smooth = m.smooth
                    onSet(d)
                }
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Text(m.mode == .zoomOut ? "To" : "From")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                    TextField("", text: $fromText)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .focused($fromFocused)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.text)
                        .frame(width: 38)
                        .onSubmit { fromFocused = false }
                        .onExitCommand { fromCancelled = true; fromFocused = false }
                        .onChange(of: fromFocused) { _, focused in
                            if focused {
                                fromCancelled = false
                            } else {
                                if !fromCancelled { commitFrom(m) }
                                fromText = displayString(move.from)
                            }
                        }
                        .onChange(of: move.from) { _, v in
                            if !fromFocused { fromText = displayString(v) }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .inspectorDiscardFocus)) { _ in
                            if fromFocused {
                                fromCancelled = true
                                fromFocused = false
                                fromText = displayString(move.from)
                            }
                        }
                        .onAppear { fromText = displayString(move.from) }
                }
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
                HStack(spacing: 1.5) {
                    ForEach([true, false], id: \.self) { smooth in
                        Button {
                            var d = m; d.smooth = smooth
                            if d != m { onSet(d) }
                        } label: {
                            EaseGlyph(smooth: smooth)
                                .stroke(Theme.text.opacity(m.smooth == smooth ? 1 : 0.55), lineWidth: 1.3)
                                .frame(width: 9, height: 7)
                                .frame(width: 20, height: 15)
                                .background(RoundedRectangle(cornerRadius: 3).fill(m.smooth == smooth ? Theme.ink.opacity(0.14) : .clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(smooth ? "Smooth: eases into and out of each move" : "Linear: moves at an even pace")
                    }
                }
                .padding(1.5)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
    }

    private func commitFrom(_ m: AxisMove) {
        let cleaned = fromText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let px = Double(cleaned), px.isFinite, dimension > 0 else { return }
        var d = m
        d.from = sign * ((px * 10).rounded() / 10 / dimension).clamped(to: -span...span)
        if d != m { onSet(d) }
    }

    private func curve(_ m: AxisMove, _ endVal: Double, w: CGFloat, h: CGFloat) -> Path {
        var path = Path()
        let n = 160
        for i in 0...n {
            let u = Double(i) / Double(n) * length
            let v = m.from + (endVal - m.from) * m.amount(at: u)
            let pt = CGPoint(x: CGFloat(u / length) * w, y: y(v, h))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }

    private func hit(_ p: CGPoint, _ m: AxisMove, _ endVal: Double, w: CGFloat, h: CGFloat) -> Part? {
        var near: (part: Part, d: CGFloat)?
        for (part, at) in dots(m, endVal, w: w, h: h) {
            let d = hypot(p.x - at.x, p.y - at.y)
            if d < 10, d < (near?.d ?? .infinity) { near = (part, d) }
        }
        if let near { return near.part }
        let es = endSpan(m)
        if p.x > x(es.0, w), p.x < x(es.1, w), abs(p.y - y(endVal, h)) < 8 { return .endLine }
        for ss in startSpans(m) {
            if p.x > x(ss.0, w), p.x < x(ss.1, w), abs(p.y - y(m.from, h)) < 8 { return .startLine }
        }
        return nil
    }

    private func dot(at p: CGPoint, held: Bool) -> some View {
        let size: CGFloat = held ? 12 : 10
        return Circle().fill(Theme.text).frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Theme.field, lineWidth: 2.5).padding(-2.5))
            .position(p)
            .allowsHitTesting(false)
    }
}


/// A ramp's or zoom's shape picked by name (In, In/Out, Out), along the bottom of its graph.
struct ShapeLabels<M: Hashable>: View {
    let options: [(M, String, String)]
    let picked: M
    let pick: (M) -> Void

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(options, id: \.0) { value, label, help in
                Button { pick(value) } label: {
                    Text(label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.text.opacity(picked == value ? 1 : 0.55))
                        .padding(.horizontal, 6)
                        .frame(height: 15)
                        .background(RoundedRectangle(cornerRadius: 3).fill(picked == value ? Theme.ink.opacity(0.14) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(help)
            }
        }
        .padding(1.5)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
    }
}

/// Smooth (an S-curve) or linear (a straight line), for the ease buttons.
struct EaseGlyph: SwiftUI.Shape {
    let smooth: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        if smooth {
            p.addCurve(to: CGPoint(x: r.maxX, y: r.minY), control1: CGPoint(x: r.midX + r.width * 0.15, y: r.maxY),
                       control2: CGPoint(x: r.midX - r.width * 0.15, y: r.minY))
        } else {
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        }
        return p
    }
}


/// Up and down arrow keys while a field is being typed in: `step(up, shift)`, and the keys go no
/// further (a text field would otherwise move the cursor to the start or end).
struct ArrowSteps: ViewModifier {
    let active: Bool
    let step: (Bool, Bool) -> Void
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onChange(of: active) { _, on in on ? start() : stop() }
            .onAppear { if active { start() } }
            .onDisappear(perform: stop)
    }

    private func start() {
        stop()
        let step = step
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.keyCode == 126 || e.keyCode == 125,
                  e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return e }
            step(e.keyCode == 126, e.modifierFlags.contains(.shift))
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

extension View {
    /// ↑/↓ step a number field while it's being typed in (see `ArrowSteps`).
    func arrowSteps(_ active: Bool, step: @escaping (Bool, Bool) -> Void) -> some View {
        modifier(ArrowSteps(active: active, step: step))
    }
}


