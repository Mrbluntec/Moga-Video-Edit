import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Split out of InspectorView.swift (no behaviour change): shared Inspector controls
/// ⋯ beside the +: the picked clips' properties as a whole.
struct ClipPropertiesMenu: View {
    @ObservedObject var model: EditorModel
    @State private var hovering = false

    var body: some View {
        Menu {
            // (Their shortcuts are the Clip menu's; given here too, they'd run twice.)
            Button("Copy Properties") { model.copyProperties() }.disabled(!model.canCopyProperties)
            Button("Paste Properties") { model.pasteProperties() }.disabled(!model.canPasteProperties)
            Divider()
            Button("Reset All") { model.resetProperties() }.disabled(!model.canResetProperties)
            Button("Remove All Effects") { model.removeEffects() }.disabled(!model.canRemoveEffects)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11.5, weight: .bold))
                .rotationEffect(.degrees(90))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(hovering ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Clip properties")
    }
}

/// Add effect: a quiet + at the top right of the Inspector, with what isn't on the clip yet.
struct AddEffectButton: View {
    var grade: (() -> Void)? = nil
    var hueSaturation: (() -> Void)? = nil
    var levels: (() -> Void)? = nil
    let mask: (() -> Void)?
    let greenScreen: (() -> Void)?
    /// For sound: grading, masking and sound each in a group of their own.
    var voiceIsolation: (() -> Void)? = nil
    /// MOGA: Stylize (efectos espaciales de Deathcore).
    var stylize: (() -> Void)? = nil
    /// MOGA: máscaras vectoriales.
    var vectorMask: (() -> Void)? = nil
    /// MOGA: la sombra que suelta la capa (la dibujaba el motor, pero no había forma de ponerla).
    var dropShadow: (() -> Void)? = nil
    /// Effects copied from another clip, to paste onto this one.
    var pastes: [(String, () -> Void)] = []
    @State private var hovering = false

    var body: some View {
        if grade != nil || hueSaturation != nil || levels != nil || mask != nil || greenScreen != nil || voiceIsolation != nil || stylize != nil || vectorMask != nil || dropShadow != nil || !pastes.isEmpty {
            Menu {
                if let grade { Button("Color", action: grade) }
                if let hueSaturation { Button("Hue/Saturation", action: hueSaturation) }
                if let levels { Button("Levels", action: levels) }
                // Colour above, the rest below.
                if (grade != nil || hueSaturation != nil || levels != nil) && (mask != nil || greenScreen != nil) { Divider() }
                if let mask { Button("Mask", action: mask) }
                if let vectorMask { Button("Vector Masks", action: vectorMask) }
                if let greenScreen { Button("Green Screen", action: greenScreen) }
                if let stylize { Button("Stylize", action: stylize) }
                if let dropShadow { Button("Drop Shadow", action: dropShadow) }
                if let voiceIsolation {
                    if grade != nil || hueSaturation != nil || levels != nil || mask != nil || greenScreen != nil { Divider() }
                    Button("Voice Isolation", action: voiceIsolation)
                }
                if !pastes.isEmpty {
                    Divider()
                    ForEach(pastes.indices, id: \.self) { i in Button(pastes[i].0, action: pastes[i].1) }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(hovering ? 0.1 : 0)))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .help("Add effect")
            .accessibilityLabel("Add effect")
        }
    }
}

/// While a file's sound is being split for Voice Isolation: a small spinner and how far along, beside the section's title.
struct EnhanceStatus: View {
    @ObservedObject var media: MediaStore
    let files: Set<UUID>

    var body: some View {
        let working = files.compactMap { media.enhanceProgress[$0] }
        if !working.isEmpty {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 10, height: 10)
                Text("\(Int((working.reduce(0, +) / Double(working.count) * 100).rounded()))%")
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
            }
            .padding(.leading, 4)
            .transition(.opacity)
        }
    }
}

/// A title's words, outlined while typing in it like the other fields.
struct TitleTextBox: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 11.5))
            .scrollContentBackground(.hidden)
            .focused($focused)
            .padding(6)
            .frame(height: 68)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.text.opacity(focused ? 0.85 : 0)))
    }
}

/// A choice of a few, side by side in one field, the picked one raised (Regular or Bold).
struct Segments: View {
    let options: [String]
    let selected: Int
    let pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                Segment(title: options[i], on: i == selected) { if i != selected { pick(i) } }
            }
        }
        .padding(2)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ink.opacity(0.05)))
    }

    private struct Segment: View {
        let title: String
        let on: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 11, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Theme.text : (hovering ? Theme.text : Theme.textDim))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Theme.ink.opacity(0.14) : (hovering ? Theme.hover : .clear)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

struct MenuField<Content: View>: View {
    let label: String
    var symbol: String?
    var height: CGFloat = 28
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accent)
                }
                Text(label).font(.system(size: 11.5)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal, 11)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.hover : Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ink.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Font family chooser: a field showing the current font that opens a searchable list, each name
/// drawn in its own face. Type to filter; Return picks the first match.
struct FontPicker: View {
    let selection: String
    let onPick: (String) -> Void
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 8) {
                Text(selection.isEmpty ? "System" : selection)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal, 11)
            .frame(height: 28)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.hover : Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ink.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .popover(isPresented: $open, arrowEdge: .leading) {
            FontList(selection: selection) { family in
                onPick(family)
                open = false
            }
        }
    }
}

struct FontList: View {
    let selection: String
    let onPick: (String) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    private static let families = NSFontManager.shared.availableFontFamilies

    private var matches: [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let all = [""] + Self.families
        guard !q.isEmpty else { return all }
        return all.filter { ($0.isEmpty ? "System" : $0).localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textFaint)
                TextField("Search fonts", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .focused($focused)
                    .onSubmit { if let first = matches.first { onPick(first) } }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            Hairline()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(matches, id: \.self) { family in
                            FontRow(family: family, selected: family == selection) { onPick(family) }
                                .id(family)
                        }
                        if matches.isEmpty {
                            Text("No fonts match").font(.system(size: 11.5)).foregroundStyle(Theme.textFaint).padding(12)
                        }
                    }
                    .padding(4)
                }
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
            }
        }
        .frame(width: 260, height: 360)
        .background(Theme.panel)
        .onAppear { focused = true }
    }
}

struct FontRow: View {
    let family: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(family.isEmpty ? "System" : family)
                    .font(family.isEmpty ? .system(size: 14) : .custom(family, size: 14))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accent) }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    /// A colour well while what it's for is switched off: the same well in the same place, veiled in the panel's own
    /// colour so it reads as faded (rather than faded itself, which macOS draws with a diagonal), and not clickable.
    func dimmedWell(_ dimmed: Bool) -> some View {
        disabled(dimmed)
            .overlay(Rectangle().fill(Theme.panel.opacity(dimmed ? 0.62 : 0)).allowsHitTesting(false))
    }
}

struct ColorField: View {
    let color: RGBA
    let onChange: (RGBA) -> Void

    var body: some View {
        // macOS's own colour well, at its own size: never squeezed, so its ring is never cut off.
        ColorPicker("", selection: Binding(get: { color.color }, set: { onChange(RGBA($0)) }), supportsOpacity: false)
            .labelsHidden()
            .fixedSize()
    }
}

/// Width × height entry for a custom sequence size. Return or clicking away applies, Esc reverts.
struct FrameSizeFields: View {
    let width: Int
    let height: Int
    let apply: (Int, Int) -> Void
    @State private var w = ""
    @State private var h = ""
    @FocusState private var focus: Int?

    var body: some View {
        HStack(spacing: 6) {
            field($w, tag: 0)
            Text("×").font(.system(size: 11.5)).foregroundStyle(Theme.textFaint)
            field($h, tag: 1)
        }
        .onAppear(perform: sync)
        .onChange(of: width) { _, _ in sync() }
        .onChange(of: height) { _, _ in sync() }
        .onChange(of: focus) { _, new in
            if new == nil { commit() }
        }
    }

    private func field(_ text: Binding<String>, tag: Int) -> some View {
        TextField("", text: text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(Theme.mono(11.5))
            .foregroundStyle(Theme.text)
            .focused($focus, equals: tag)
            // ↑/↓: two pixels bigger or smaller (twenty with Shift), since sizes are kept even.
            .arrowSteps(focus == tag) { up, big in
                let was = Int(text.wrappedValue.filter(\.isNumber)) ?? (tag == 0 ? width : height)
                let n = max(16, min(8192, was / 2 * 2 + (up ? 2 : -2) * (big ? 10 : 1)))
                text.wrappedValue = String(n)
                commit()
            }
            .onSubmit {
                commit()
                focus = nil
            }
            .onExitCommand {
                sync()
                focus = nil
            }
            .frame(height: 28)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.text.opacity(focus == tag ? 0.85 : 0)))
            // The whole box is the click target, not just the line of text.
            .contentShape(Rectangle())
            .onTapGesture { focus = tag }
    }

    private func sync() {
        w = String(width)
        h = String(height)
    }

    private func commit() {
        guard let nw = Int(w.filter(\.isNumber)), let nh = Int(h.filter(\.isNumber)) else { return sync() }
        // Encoders need even dimensions.
        let cw = min(8192, max(16, nw / 2 * 2)), ch = min(8192, max(16, nh / 2 * 2))
        if cw != width || ch != height { apply(cw, ch) } else { sync() }
    }
}

/// A tint wheel: drag the puck toward a colour to push that tonal range toward it. Double-click resets.
struct ColorWheel: View {
    let title: String
    let point: WheelPoint
    /// The range's brightness, -100...100, on the hairline under the wheel.
    let level: Double
    let onChange: (WheelPoint) -> Void
    let onLevel: (Double) -> Void
    let onEnd: () -> Void
    @State private var hovering = false
    @State private var dragging = false
    /// The brightness hairline is being dragged: its number stays up, even passing through zero.
    @State private var levelDragging = false

    private static let size: CGFloat = 78

    var body: some View {
        let s = Self.size
        let active = point.x != 0 || point.y != 0
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(Theme.field)
                // Hue ring: red at 0°, green at 120°, blue at 240°, matching the direction the puck tints.
                Circle()
                    .strokeBorder(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, Color(red: 1, green: 0, blue: 1), .red], center: .center), lineWidth: 3)
                    .opacity(hovering || dragging ? 0.95 : 0.6)
                Rectangle().fill(Theme.ink.opacity(0.1)).frame(width: 1, height: s - 14)
                Rectangle().fill(Theme.ink.opacity(0.1)).frame(width: s - 14, height: 1)
                Circle()
                    .fill(active ? Theme.accent : Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.5), lineWidth: 1))
                    .frame(width: dragging ? 13 : 11, height: dragging ? 13 : 11)
                    .offset(x: CGFloat(point.x) * (s / 2 - 8), y: CGFloat(point.y) * (s / 2 - 8))
            }
            .frame(width: s, height: s)
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        dragging = true
                        var x = Double((v.location.x - s / 2) / (s / 2 - 8))
                        var y = Double((v.location.y - s / 2) / (s / 2 - 8))
                        let m = (x * x + y * y).squareRoot()
                        if m > 1 { x /= m; y /= m }
                        // A small dead zone makes it easy to return to exactly neutral.
                        if m < 0.06 { x = 0; y = 0 }
                        onChange(WheelPoint(x: (x * 100).rounded() / 100, y: (y * 100).rounded() / 100))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEnd()
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                onChange(WheelPoint())
                onEnd()
            })
            .help("Drag to tint \(title.lowercased()). Double-click to reset.")
            LevelLine(level: level, dragging: $levelDragging, onChange: onLevel, onEnd: onEnd)
                .padding(.top, 3)
                .help("Drag to brighten or darken the \(title.lowercased()). Double-click to reset.")
            // The level beside the name once it's moved (and while it's being dragged), so a neutral grade stays
            // quiet. Its own fixed width, wide enough for "-100": the name moves once when it appears, and stays
            // put as the digits change.
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(active || level != 0 ? Theme.text : Theme.textDim)
                if level != 0 || levelDragging {
                    Text(level == 0 ? "0" : (level > 0 ? "+" : "") + "\(Int(level))")
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.textDim)
                        .frame(width: 27, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Under a colour wheel: its range's brightness on a hairline, zero marked in the middle. Drag to set,
/// double-click to reset.
struct LevelLine: View {
    let level: Double
    @Binding var dragging: Bool
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var hovering = false

    private static let width: CGFloat = 66

    var body: some View {
        let w = Self.width
        let x = w / 2 + CGFloat(level / 100) * w / 2
        ZStack(alignment: .leading) {
            Rectangle().fill(Theme.ink.opacity(0.14)).frame(width: w, height: 1)
            Rectangle().fill(Theme.ink.opacity(0.3)).frame(width: 1, height: 6).offset(x: w / 2 - 0.5)
            Capsule().fill(Theme.text.opacity(0.75))
                .frame(width: abs(x - w / 2), height: 2)
                .offset(x: min(x, w / 2))
            Circle()
                .fill(Theme.text)
                .frame(width: 8, height: 8)
                .scaleEffect(dragging || hovering ? 1.2 : 1)
                .offset(x: x - 4)
        }
        .frame(width: w, height: 14)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    dragging = true
                    var value = (Double(v.location.x / w) * 2 - 1) * 100
                    value = min(100, max(-100, value)).rounded()
                    // A small dead zone makes it easy to land exactly on zero.
                    if abs(value) < 3 { value = 0 }
                    onChange(value)
                }
                .onEnded { _ in
                    dragging = false
                    onEnd()
                }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            onChange(0)
            onEnd()
        })
    }
}


/// Beside the Speed field: turns the clip's speed ramp on (the graph opens) or off. A small ramp
/// curve, lit like an active fade curve when on.
struct RampButton: View {
    let on: Bool
    var help: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // A keyframe: what changes over the clip (a speed ramp, a zoom). Filled while on.
            Image(systemName: on ? "diamond.fill" : "diamond")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(on ? Theme.accent : Theme.textDim)
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(on ? Theme.accent.opacity(0.16) : Theme.ink.opacity(hovering ? 0.12 : 0.06)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help ?? (on ? "Remove the speed ramp" : "Speed ramp: ease into and out of the speed"))
    }
}

