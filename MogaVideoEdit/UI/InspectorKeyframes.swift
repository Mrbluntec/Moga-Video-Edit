import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Split out of InspectorView.swift (no behaviour change): shared Inspector keyframes
/// Shows or hides part of the captions' look: a bare eye, a little brighter on hover.
struct CaptionEye: View {
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // The same size as Grade's eye.
            Image(systemName: on ? "eye" : "eye.slash")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(on ? Theme.textDim : Theme.textFaint)
                // Hovered: a touch brighter than it is, on or off.
                .brightness(hovering ? 0.1 : 0)
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(on ? "Hide" : "Show")
        .accessibilityLabel(on ? "Hide" : "Show")
    }
}

/// A caption's words, retyped in place: set on Return or when the field is left; Escape puts them back.
/// Double-clicking a caption on the timeline puts the cursor here.
struct CaptionTextField: View {
    @ObservedObject var model: EditorModel
    let block: CaptionBlock
    @State private var text = ""
    /// The caption as it was when typing began: its words are the ones retyped, however the text changes.
    @State private var editing: CaptionBlock?
    @State private var cancelled = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.text)
            .lineLimit(1...4)
            .focused($focused)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
            // Outlined while typing in it, like the other fields.
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.text.opacity(focused ? 0.85 : 0)))
            .onAppear { text = block.text; takeRequest() }
            .onChange(of: block) { _, b in if !focused { text = b.text } }
            .onChange(of: model.captionEditRequest) { _, _ in takeRequest() }
            // Shown in the viewer as it's typed (the playhead goes to the caption if it's elsewhere).
            .onChange(of: text) { _, t in
                guard focused, let b = editing else { return }
                model.typeCaptionText(b, t)
            }
            .onChange(of: focused) { _, now in
                if now {
                    editing = block
                    if model.playhead < block.start || model.playhead >= block.end { model.seek(to: (block.start + block.end) / 2) }
                } else {
                    commit()
                }
            }
            .onSubmit { focused = false }
            .onExitCommand {
                cancelled = true
                model.discardLive()
                text = block.text
                focused = false
            }
    }

    private func takeRequest() {
        guard model.captionEditRequest == block.id else { return }
        model.captionEditRequest = nil
        DispatchQueue.main.async { focused = true }
    }

    /// Typing ends: what was typed is one undo step. Emptied, the caption's words are left out.
    private func commit() {
        defer { editing = nil; cancelled = false }
        guard !cancelled, let b = editing else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.discardLive()
            model.setCaptionText(b, to: "")
        } else {
            model.commitLive()
        }
    }
}


// MARK: - MOGA: keyframes

/// El rombo de una propiedad animable: clave en el cabezal, saltar a la anterior/siguiente, y (clic derecho) la curva.
struct KeyDiamond: View {
    let animated: Bool
    let onKey: Bool
    let ease: KeyEase?
    let toggle: () -> Void
    let jump: (Bool) -> Void
    let setEase: (KeyEase) -> Void
    let clear: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 1) {
            if animated { arrow("chevron.left", forward: false) }
            Button(action: toggle) {
                Image(systemName: onKey ? "diamond.fill" : "diamond")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(animated ? Theme.accent : Theme.textDim)
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(animated ? Theme.accent.opacity(onKey ? 0.16 : 0.07) : Theme.ink.opacity(hovering ? 0.12 : 0.06)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(onKey ? "Remove the keyframe at the playhead" : "Set a keyframe at the playhead")
            .contextMenu {
                if let ease {
                    Section("Curve to the next keyframe") {
                        ForEach(KeyEase.allCases, id: \.self) { e in
                            Button((e == ease ? "✓  " : "     ") + e.label) { setEase(e) }
                        }
                    }
                }
                if animated { Button("Remove all keyframes", role: .destructive, action: clear) }
            }
            if animated { arrow("chevron.right", forward: true) }
        }
    }

    private func arrow(_ name: String, forward: Bool) -> some View {
        Button { jump(forward) } label: {
            Image(systemName: name)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Theme.textDim)
                .frame(width: 12, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(forward ? "Next keyframe" : "Previous keyframe")
    }
}

/// Un control animable: muestra el valor en el cabezal (el de las claves, o el fijo), y moverlo pone una clave allí
/// cuando ya está animado. `staticChange` es lo que hace mover el control mientras no hay claves (nil: crea la primera).
struct AnimatedParamRow: View {
    let model: EditorModel
    @ObservedObject private var clock: Clock
    let clipID: UUID
    let key: String
    let icon: String
    let label: String
    /// Multiplicador y sufijo con que se muestra el valor guardado.
    let k: Double
    let suffix: String
    let range: ClosedRange<Double>
    let labelWidth: CGFloat
    let base: (Clip) -> Double
    let staticChange: ((Double) -> Void)?

    init(model: EditorModel, clipID: UUID, key: String, icon: String, label: String, k: Double, suffix: String,
         range: ClosedRange<Double>, labelWidth: CGFloat, base: @escaping (Clip) -> Double, staticChange: ((Double) -> Void)?) {
        self.model = model; self.clipID = clipID; self.key = key; self.icon = icon; self.label = label; self.k = k
        self.suffix = suffix; self.range = range; self.labelWidth = labelWidth; self.base = base; self.staticChange = staticChange
        _clock = ObservedObject(wrappedValue: model.clock)
    }

    var body: some View {
        let _ = clock.frame
        if let c = model.project.clip(clipID) {
            let t = model.playhead
            let shown = c.animValue(key, base: base(c), at: t)
            let animated = c.hasTrack(key)
            let id = clipID, key = key, range = range, k = k
            ParamRow(icon: .symbol(icon), label: label, value: shown * k, range: range.lowerBound * k...range.upperBound * k,
                     step: 1, format: { v in
                         let n = (v * 10).rounded() / 10
                         return (n == n.rounded() ? "\(Int(n))" : String(format: "%.1f", n)) + suffix
                     },
                     onEditing: { if !$0 { model.commitLive() } },
                     onChange: { v in
                         let stored = (((v * 10).rounded() / 10) / k).clamped(to: range)
                         if !animated, let staticChange { staticChange(stored * k); return }
                         model.live(autoCommit: false) { p in if let i = p.index(of: id) { p.clips[i].setKey(key, stored, at: t) } }
                     },
                     trailing: AnyView(KeyDiamond(
                        animated: animated, onKey: c.hasKey(key, at: t), ease: c.anim?.track(key)?.key(at: c.animLocal(t))?.ease,
                        toggle: { model.mutate { p in if let i = p.index(of: id) { p.clips[i].toggleKey(key, current: shown, at: t) } } },
                        jump: { forward in if let s = c.neighbourKey(key, from: t, forward: forward) { model.seek(to: s) } },
                        setEase: { e in model.mutate { p in if let i = p.index(of: id) { p.clips[i].setEase(key, e, at: t) } } },
                        clear: { model.mutate { p in if let i = p.index(of: id) { p.clips[i].clearTrack(key) } } })),
                     labelWidth: labelWidth)
        }
    }
}


struct TrackButtonLabel: View {
    let title: String
    let primary: Bool
    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(primary ? Theme.onText : Theme.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(primary ? Theme.accent : Theme.button))
    }
}

struct TrackButton: View {
    let title: String
    let primary: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { TrackButtonLabel(title: title, primary: primary) }.buttonStyle(.plain)
    }
}

