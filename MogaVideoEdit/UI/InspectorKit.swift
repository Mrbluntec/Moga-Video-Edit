import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Split out of InspectorView.swift (no behaviour change): shared Inspector kit

struct AlignIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovered ? Color.white : Theme.text)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .background(hovered ? Color(hex: 0xA78BFA).opacity(0.24) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

// MARK: - Building blocks

/// A titled group of rows. Click the header to fold it away; the choice is remembered per section.
/// What a section's ⋯ menu offers: copying its values, pasting ones copied from another clip, putting it back to
/// how it starts, or taking an added effect off. Nil items aren't shown.
struct SectionMenu {
    var copy: (() -> Void)?
    var paste: (() -> Void)?
    /// Copy and Paste are offered (greyed while there's nothing to copy or paste).
    var copyable = false
    var reset: (() -> Void)?
    /// Reset is offered (greyed while there's nothing to reset).
    var resettable = false
    var remove: (() -> Void)?
    var isEmpty: Bool { !copyable && !resettable && remove == nil }
}

extension Notification.Name {
    /// Sent before a section Reset/Paste/Remove so any focused inspector text field drops focus
    /// without committing its stale text over the reset or pasted value.
    static let inspectorDiscardFocus = Notification.Name("mogavideoedit.inspectorDiscardFocus")
}

extension NSCursor {
    /// Four-way directional arrow cursor styled identically to macOS's `resizeLeftRight` / `resizeUpDown`
    /// (four rounded black triangles with crisp white outlines around an open center, no cross lines).
    static let fourWayArrow: NSCursor = {
        let size: CGFloat = 24
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let cx = rect.midX, cy = rect.midY
            let inner: CGFloat = 4.2    // distance from center to each triangle's base
            let outer: CGFloat = 9.5    // distance from center to each triangle's tip
            let halfBase: CGFloat = 2.6 // half-width of each triangle's base

            let triangles: [NSBezierPath] = [
                // Up
                { let p = NSBezierPath(); p.move(to: NSPoint(x: cx, y: cy + outer)); p.line(to: NSPoint(x: cx + halfBase, y: cy + inner)); p.line(to: NSPoint(x: cx - halfBase, y: cy + inner)); p.close(); return p }(),
                // Right
                { let p = NSBezierPath(); p.move(to: NSPoint(x: cx + outer, y: cy)); p.line(to: NSPoint(x: cx + inner, y: cy - halfBase)); p.line(to: NSPoint(x: cx + inner, y: cy + halfBase)); p.close(); return p }(),
                // Down
                { let p = NSBezierPath(); p.move(to: NSPoint(x: cx, y: cy - outer)); p.line(to: NSPoint(x: cx - halfBase, y: cy - inner)); p.line(to: NSPoint(x: cx + halfBase, y: cy - inner)); p.close(); return p }(),
                // Left
                { let p = NSBezierPath(); p.move(to: NSPoint(x: cx - outer, y: cy)); p.line(to: NSPoint(x: cx - inner, y: cy + halfBase)); p.line(to: NSPoint(x: cx - inner, y: cy - halfBase)); p.close(); return p }(),
            ]

            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
            shadow.shadowOffset = NSSize(width: 0, height: -0.8)
            shadow.shadowBlurRadius = 1.2
            shadow.set()

            NSColor.white.setStroke()
            for p in triangles {
                p.lineWidth = 2.2
                p.lineJoinStyle = .round
                p.stroke()
            }

            NSShadow().set()
            NSColor.black.setFill()
            for p in triangles { p.fill() }
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: size / 2, y: size / 2))
    }()
}

/// Whether each section was left folded, kept by its title.
enum InspectorSectionState {
    static func key(_ title: String) -> String { "inspector.collapsed.\(title)" }
    /// Opened, for a section that's about to appear (an effect just added).
    static func open(_ title: String) { UserDefaults.standard.set(false, forKey: key(title)) }
    @MainActor static func discardFocus() {
        NotificationCenter.default.post(name: .inspectorDiscardFocus, object: nil)
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    let action: (String, () -> Void)?
    let menu: SectionMenu?
    /// Shows a dot beside the title while folded, so a changed section isn't hidden silently.
    let marked: Bool
    /// Beside the title (Grade's before/after eye).
    let accessory: AnyView?
    /// Right after the title, in its colour (Voice Isolation's spinner while it works).
    let status: AnyView?
    @ViewBuilder let content: Content
    // Plain state (saved to defaults by hand) so opening and closing can animate.
    @State private var collapsed: Bool
    private let key: String
    @State private var hovering = false
    /// The pointer is over the section (its header or what's in it): its ⋯ shows.
    @State private var inside = false

    init(_ title: String, action: (String, () -> Void)? = nil, menu: SectionMenu? = nil, collapsedByDefault: Bool = false,
         marked: Bool = false, accessory: AnyView? = nil, status: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.action = action
        self.menu = menu
        self.marked = marked
        self.accessory = accessory
        self.status = status
        self.content = content()
        key = "inspector.collapsed.\(title)"
        _collapsed = State(initialValue: UserDefaults.standard.object(forKey: "inspector.collapsed.\(title)") as? Bool ?? collapsedByDefault)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 7.5, weight: .bold))
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                            .frame(width: 8)
                        Text(title.uppercased())
                            .font(Theme.label())
                            .kerning(1.6)
                            // Always whole, however much the eye and the rest of the row take.
                            .fixedSize()
                        if let status { status }
                        if marked && collapsed {
                            Circle().fill(Theme.accent).frame(width: 5, height: 5)
                        }
                        if accessory == nil { Spacer(minLength: 0) }
                    }
                    .foregroundStyle(hovering ? Theme.textDim : Theme.textFaint)
                    .frame(height: 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                if let accessory {
                    accessory
                    // The rest of the row still folds and unfolds the section.
                    Color.clear.frame(height: 16).contentShape(Rectangle()).onTapGesture { toggle() }
                }
                if let menu, !menu.isEmpty {
                    if accessory == nil { Spacer(minLength: 0) }
                    SectionMenuButton(title: title, menu: menu)
                        // Only while the pointer's over the section, so the headers stay quiet (its place is kept).
                        .opacity(inside ? 1 : 0)
                        .animation(.easeOut(duration: 0.12), value: inside)
                } else if let action, !collapsed {
                    TextLink(title: action.0, action: action.1)
                }
            }
            if !collapsed {
                // Fades where it is while the section closes over it, like a drawer.
                content.transition(.opacity)
            }
        }
        // Nothing of it shows past its own edges as it opens or closes (a tall section's content never slides over
        // the ones above).
        .clipped()
        // Found by its title, to scroll to when it's just been added.
        .id(title)
        .contentShape(Rectangle())
        .onHover { inside = $0 }
    }

    private func toggle() {
        withAnimation(.easeOut(duration: 0.08)) { collapsed.toggle() }
        UserDefaults.standard.set(collapsed, forKey: key)
    }
}

/// ⋯ at the right of a section's title: Copy, Paste, Reset, Remove Effect.
struct SectionMenuButton: View {
    let title: String
    let menu: SectionMenu
    @State private var hovering = false

    var body: some View {
        Menu {
            if menu.copyable {
                Button("Copy \(title)") { menu.copy?() }.disabled(menu.copy == nil)
                Button("Paste \(title)") { InspectorSectionState.discardFocus(); menu.paste?() }.disabled(menu.paste == nil)
                if menu.resettable || menu.remove != nil { Divider() }
            }
            if menu.resettable { Button("Reset") { InspectorSectionState.discardFocus(); menu.reset?() }.disabled(menu.reset == nil) }
            if let remove = menu.remove { Button("Remove Effect") { InspectorSectionState.discardFocus(); remove() } }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .rotationEffect(.degrees(90))
                .foregroundStyle(hovering ? Theme.textDim : Theme.textFaint)
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help("\(title) options")
        .accessibilityLabel("\(title) options")
    }
}


struct TextLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.accent : Theme.textDim)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Slim slider: accent fill, white knob.
struct ThinSlider: View {
    /// Normalised 0...1.
    let value: Double
    let onEditing: (Bool) -> Void
    let onChange: (Double) -> Void
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 13
            let travel = max(1, geo.size.width - knob)
            let x = CGFloat(min(1, max(0, value))) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.12)).frame(height: 2)
                Capsule().fill(Theme.text).frame(width: x + knob / 2, height: 2)
                Circle()
                    .fill(Theme.text)
                    .frame(width: knob, height: knob)
                    .overlay(Circle().strokeBorder(Theme.panel, lineWidth: 3).padding(-3))
                    .scaleEffect(dragging || hovering ? 1.12 : 1)
                    .offset(x: x)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !dragging {
                            dragging = true
                            onEditing(true)
                        }
                        onChange(Double(min(1, max(0, (v.location.x - knob / 2) / travel))))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEditing(false)
                    }
            )
        }
        .frame(height: 20)
    }
}

enum RowIcon {
    case symbol(String)
    case fadeIn
    case fadeOut
}

struct RowIconView: View {
    let icon: RowIcon

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: 11, weight: .medium))
        case .fadeIn:
            HStack(spacing: 1) {
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold))
                Capsule().frame(width: 1.5, height: 10)
            }
        case .fadeOut:
            HStack(spacing: 1) {
                Capsule().frame(width: 1.5, height: 10)
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold))
            }
        }
    }
}

/// One parameter: icon, name, slider, typed value, and an optional trailing control.
struct ParamRow: View {
    let icon: RowIcon
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    var logarithmic = false
    /// What ↑/↓ change it by (ten times with Shift); nil goes by what the field shows.
    var step: Double?
    let format: (Double) -> String
    let onEditing: (Bool) -> Void
    let onChange: (Double) -> Void
    var trailing: AnyView?
    /// A small button inside the value field, on its right (the speed ramp).
    var inside: AnyView?
    /// Wider for a section whose names are longer (Saturation, Lightness), so they don't wrap.
    var labelWidth: CGFloat = 52
    /// The value's type size.
    var valueSize: CGFloat = 11.5

    @State private var text = ""
    @State private var cancelled = false
    @FocusState private var focused: Bool

    private var normalised: Double {
        let v = min(max(value, range.lowerBound), range.upperBound)
        if logarithmic { return (log(v) - log(range.lowerBound)) / (log(range.upperBound) - log(range.lowerBound)) }
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func denormalise(_ n: Double) -> Double {
        if logarithmic { return exp(log(range.lowerBound) + n * (log(range.upperBound) - log(range.lowerBound))) }
        return range.lowerBound + n * (range.upperBound - range.lowerBound)
    }

    var body: some View {
        HStack(spacing: 8) {
            RowIconView(icon: icon)
                .foregroundStyle(Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
                .frame(width: labelWidth, alignment: .leading)
            ThinSlider(value: normalised, onEditing: onEditing) { onChange(denormalise($0)) }
            // Always a text field, so Tab moves to the next row's value like any form. Return or leaving the
            // field applies what was typed; Esc puts the value back.
            HStack(spacing: 4) {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .onSubmit { focused = false }
                    .onExitCommand {
                        cancelled = true
                        focused = false
                    }
                    .onChange(of: focused) { _, isFocused in
                        if isFocused {
                            cancelled = false
                        } else {
                            if !cancelled { commit() }
                            text = format(value)
                        }
                    }
                    .onChange(of: value) { _, v in
                        if !focused { text = format(v) }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .inspectorDiscardFocus)) { _ in
                        if focused {
                            cancelled = true
                            focused = false
                            text = format(value)
                        }
                    }
                    .onAppear { text = format(value) }
                    .arrowSteps(focused) { up, big in nudge(up: up, big: big) }
                    .font(Theme.mono(valueSize))
                    .foregroundStyle(Theme.text)
                    .padding(.leading, 6)
                    .padding(.trailing, inside == nil ? 6 : 0)
                    .frame(maxHeight: .infinity)
                    // The whole number part is the click target, not just the digits.
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { focused = true })
                    .overlay { if !focused { scrubArea } }
                if let inside { inside.padding(.trailing, 4) }
            }
            .frame(width: 68, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.text.opacity(focused ? 0.85 : 0)))
            if let trailing { trailing }
        }
        .frame(height: 28)
    }

    /// Arrastrar sobre el valor lo ajusta; un clic sin arrastre abre el campo para escribir.
    private var scrubArea: some View {
        let base = step ?? (format(value).contains(".") ? 0.1 : 1)
        // Rangos pequeños (0.1...5 s) van más finos para que un arrastre corto no los agote.
        let perPoint = min(base, (range.upperBound - range.lowerBound) / 200)
        return ValueScrubArea(value: value, range: range, perPoint: perPoint,
                              onEditing: onEditing, onChange: onChange) { focused = true }
    }

    /// ↑/↓ while typing: the value up or down a step, by what the field shows (1 for whole numbers,
    /// 0.1 for decimals; ten times that with Shift). What's been typed counts as the starting point.
    private func nudge(up: Bool, big: Bool) {
        let shown = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .filter { "0123456789.-".contains($0) }
        let start = Double(shown) ?? value
        let step = (self.step ?? (format(value).contains(".") ? 0.1 : 1)) * (big ? 10 : 1)
        // To the next whole step, so 0.47 goes to 0.5, not 0.57.
        let n = (start / step).rounded(up ? .down : .up) + (up ? 1 : -1)
        let v = min(max((n * step * 1e6).rounded() / 1e6, range.lowerBound), range.upperBound)
        onEditing(true)
        onChange(v)
        onEditing(false)
        text = format(v)
        cancelled = false
    }

    /// Reads the number out of whatever is in the field ("100%", "0.50s", "−18.8 dB" all work).
    private func commit() {
        guard text != format(value) else { return }
        let cleaned = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .filter { "0123456789.-".contains($0) }
        if let v = Double(cleaned) {
            onEditing(true)
            onChange(min(max(v, range.lowerBound), range.upperBound))
            onEditing(false)
        }
    }
}

/// Capa sobre un campo numérico: arrastrar en horizontal ajusta el valor (⇧ ×10, ⌥ ÷10) como un
/// solo paso de deshacer; un clic sin movimiento avisa para escribir.
struct ValueScrubArea: View {
    let value: Double
    let range: ClosedRange<Double>
    let perPoint: Double
    let onEditing: (Bool) -> Void
    let onChange: (Double) -> Void
    let onClick: () -> Void

    /// Valor sin redondear que lleva el arrastre, y el último desplazamiento ya aplicado.
    @State private var running: Double?
    @State private var lastX: CGFloat = 0

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active = phase { NSCursor.resizeLeftRight.set() } else if running == nil { NSCursor.arrow.set() }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { drag($0.translation.width) }
                    .onEnded { _ in finish() }
            )
            .help("Drag sideways to scrub (⇧ ×10, ⌥ ÷10), or click to type")
    }

    private func drag(_ x: CGFloat) {
        if running == nil {
            guard abs(x) >= 2 else { return }
            running = min(max(value, range.lowerBound), range.upperBound)
            lastX = 0
            onEditing(true)
        }
        NSCursor.resizeLeftRight.set()
        let flags = NSEvent.modifierFlags
        let factor = flags.contains(.shift) ? 10.0 : (flags.contains(.option) ? 0.1 : 1.0)
        let moved = Double(x - lastX) * perPoint * factor
        lastX = x
        let next = min(max((running ?? value) + moved, range.lowerBound), range.upperBound)
        running = next
        onChange(next)
    }

    private func finish() {
        if running != nil {
            running = nil
            lastX = 0
            onEditing(false)
            NSCursor.arrow.set()
        } else {
            onClick()
        }
    }
}

/// Dropdown showing the current fade shape as a small drawing.
struct CurveMenu: View {
    let selection: FadeCurve
    let rising: Bool
    let active: Bool
    let onPick: (FadeCurve) -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: openMenu) {
            HStack(spacing: 5) {
                CurveGlyph(curve: selection, rising: rising, color: active ? Theme.accent : Theme.textDim)
                    .frame(width: 20, height: 12)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Theme.textDim)
            }
            .frame(width: 48, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : Theme.field))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(selection.label)
    }

    /// A native menu, so each item can show its curve beside the name; the current one is ticked
    /// and opens under the mouse, like a pop-up button.
    private func openMenu() {
        let (menu, current) = Self.menu(selection: selection, rising: rising, onPick: onPick)
        menu.popUp(positioning: current, at: NSEvent.mouseLocation, in: nil)
    }

    static func menu(selection: FadeCurve, rising: Bool, onPick: @escaping (FadeCurve) -> Void) -> (NSMenu, NSMenuItem?) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var current: NSMenuItem?
        for curve in FadeCurve.allCases {
            let item = ActionItem(curve.label, checked: curve == selection) { onPick(curve) }
            // Drawn into the title rather than set as the item's image: macOS can be set to hide menu
            // item icons, but the title always shows.
            let attachment = NSTextAttachment()
            attachment.image = glyph(curve, rising: rising, color: .labelColor)
            attachment.bounds = CGRect(x: 0, y: -2, width: 22, height: 13)
            let title = NSMutableAttributedString(attachment: attachment)
            title.append(NSAttributedString(string: "   " + curve.label, attributes: [.font: NSFont.menuFont(ofSize: 0)]))
            item.attributedTitle = title
            if curve == selection { current = item }
            menu.addItem(item)
        }
        return (menu, current)
    }

    /// The curve drawn as a small template image, for the menu items.
    static func glyph(_ curve: FadeCurve, rising: Bool, color: NSColor? = nil) -> NSImage {
        let size = NSSize(width: 22, height: 13)
        let image = NSImage(size: size, flipped: false) { r in
            let path = NSBezierPath()
            for i in 0...24 {
                let x = Double(i) / 24
                let y = curve.apply(rising ? x : 1 - x)
                let pt = NSPoint(x: 1.5 + CGFloat(x) * (r.width - 3), y: 1.5 + CGFloat(y) * (r.height - 3))
                if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
            }
            path.lineWidth = 1.5
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            (color ?? .black).setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = color == nil
        return image
    }
}

struct CurveGlyph: View {
    let curve: FadeCurve
    let rising: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            for i in 0...20 {
                let x = Double(i) / 20
                let y = curve.apply(rising ? x : 1 - x)
                let pt = CGPoint(x: 1 + CGFloat(x) * (size.width - 2), y: 1 + (1 - CGFloat(y)) * (size.height - 2))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Levels' histogram: the tones of the clip's own picture at the playhead (before Levels), with the black and white
/// points marked and what's past them shaded.
/// Histograms made for Levels, by the frame they're of: shown as soon as each is ready.
@MainActor
final class Histograms: ObservableObject {
    static let shared = Histograms()
    @Published private(set) var made: [String: [Double]] = [:]

    func set(_ key: String, _ bins: [Double]) {
        if made.count > 64 { made.removeAll() }
        made[key] = bins
    }
}

/// A thin strip over one of Levels' lines that shows the resize cursor while the pointer is on it, as the panel
/// dividers do. It has no gesture of its own, so a drag from it reaches the graph's.
struct LineHoverStrip: View {
    @State private var hovering = false

    var body: some View {
        Color.clear
            .frame(width: 12)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != hovering else { return }
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear { if hovering { hovering = false; NSCursor.pop() } }
    }
}

struct LevelsHistogram: View {
    let model: EditorModel
    let clip: Clip
    let black: Double
    let white: Double
    /// The middle (grey) line, 0...255: where the input that comes out mid-grey is.
    var mid: Double = 127.5
    /// A line dragged: the new black point or white point (the other nil), 0...255.
    var onChange: (Double?, Double?) -> Void = { _, _ in }
    /// The middle line dragged to here, 0...255.
    var onMid: (Double) -> Void = { _ in }
    var onEnd: () -> Void = {}
    @ObservedObject private var store = Histograms.shared
    /// The line being dragged: 0 black, 1 white, 2 the middle.
    @State private var grabbed: Int?
    /// A drag that started away from both lines: it moves neither.
    @State private var missed = false

    /// The frame it's of: the clip's file at the playhead (or its middle, with the playhead elsewhere).
    private var frameKey: (key: String, time: Double) {
        let t = model.playhead >= clip.start && model.playhead < clip.end ? model.playhead : (clip.start + clip.end) / 2
        let source = clip.kind == .image ? 0 : clip.sourceTime(at: t)
        return ("\(clip.assetID?.uuidString ?? "")@\(Int((source * 1000).rounded()))", source)
    }

    var body: some View {
        let bins = store.made[frameKey.key] ?? []
        Canvas { ctx, size in
            let w = size.width, h = size.height
            if !bins.isEmpty, let top = bins.max(), top > 0 {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                for (i, v) in bins.enumerated() {
                    let x = w * CGFloat(i) / CGFloat(bins.count - 1)
                    // Square-rooted, so the quieter tones still show beside a tall peak.
                    path.addLine(to: CGPoint(x: x, y: h - h * 0.92 * CGFloat((v / top).squareRoot())))
                }
                path.addLine(to: CGPoint(x: w, y: h))
                path.closeSubpath()
                ctx.fill(path, with: .color(Theme.ink.opacity(0.32)))
            }
            let bx = w * CGFloat(black / 255), wx = w * CGFloat(white / 255)
            ctx.fill(Path(CGRect(x: 0, y: 0, width: bx, height: h)), with: .color(.black.opacity(0.4)))
            ctx.fill(Path(CGRect(x: wx, y: 0, width: w - wx, height: h)), with: .color(.black.opacity(0.4)))
            ctx.fill(Path(CGRect(x: bx - 0.5, y: 0, width: 1, height: h)), with: .color(Theme.textDim))
            ctx.fill(Path(CGRect(x: wx - 0.5, y: 0, width: 1, height: h)), with: .color(Theme.textDim))
            // The middle line, fainter: it's between the two.
            let mx = w * CGFloat(mid / 255)
            ctx.fill(Path(CGRect(x: mx - 0.5, y: 0, width: 1, height: h)), with: .color(Theme.textDim.opacity(0.55)))
        }
        .frame(height: 64)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                // The resize cursor on each line.
                ForEach(0..<3, id: \.self) { i in
                    LineHoverStrip()
                        .frame(height: geo.size.height)
                        .position(x: geo.size.width * CGFloat([black, white, mid][i] / 255), y: geo.size.height / 2)
                }
            }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let w = max(1, geo.size.width)
                        guard !missed else { return }
                        if grabbed == nil {
                            // Only from on a line, as its handle.
                            guard let l = line(near: g.startLocation.x, width: w) else { missed = true; return }
                            grabbed = l
                        }
                        // Held through the drag, even off the line.
                        NSCursor.resizeLeftRight.set()
                        let exact = min(max(g.location.x / w, 0), 1) * 255
                        let v = exact.rounded()
                        switch grabbed {
                        case 0: onChange(min(v, 254), nil)
                        case 1: onChange(nil, max(v, 1))
                        default: onMid(exact)
                        }
                    }
                    .onEnded { _ in
                        if grabbed != nil { onEnd() }
                        grabbed = nil
                        missed = false
                    })
        })
        .task(id: frameKey.key) { await load() }
    }

    /// The line within a few points of `x`: 0 black, 1 white, 2 the middle (the nearest when more than one is; black or
    /// white over the middle when they're level).
    private func line(near x: CGFloat, width w: CGFloat) -> Int? {
        let d = [black, white, mid].map { abs(x - w * $0 / 255) }
        guard let i = d.indices.min(by: { d[$0] < d[$1] }), d[i] <= 6 else { return nil }
        return i
    }


    /// The frame asked for, and waited on (up to a few seconds) while it's made; ready, the histogram shows at once.
    private func load() async {
        let (key, time) = frameKey
        guard store.made[key] == nil else { return }
        for _ in 0..<40 {
            let image: CGImage? = clip.kind == .image ? model.media.still(clip.assetID)
                : clip.assetID.flatMap { model.media.thumbnail(asset: $0, time: time) }
            if let image {
                store.set(key, Self.histogram(image))
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
        }
    }

    /// 64 bins of brightness (Rec. 709 weights), from a small copy of the picture.
    static func histogram(_ image: CGImage) -> [Double] {
        let w = 96, h = max(1, Int(Double(w) * Double(image.height) / Double(max(1, image.width))))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return [] }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var bins = [Double](repeating: 0, count: 64)
        for i in 0..<(w * h) {
            let y = 0.2126 * Double(px[i * 4]) + 0.7152 * Double(px[i * 4 + 1]) + 0.0722 * Double(px[i * 4 + 2])
            bins[min(63, Int(y / 4))] += 1
        }
        return bins
    }
}

