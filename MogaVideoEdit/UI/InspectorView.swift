import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct InspectorView: View {
    static let width: CGFloat = 320

    @ObservedObject var model: EditorModel
    /// For saying when the speech language can't be heard (the captions section).
    @ObservedObject private var transcripts = Transcripts.shared
    @State private var speedOrigin: [Clip]?
    /// MOGA: avance del seguimiento en curso (nil: parado) y el último aviso.
    @State private var trackProgress: Double?
    @State private var planarProgress: Double?
    @State private var trackNote: String?
    /// Which colours Hue/Saturation's sliders change (Master: all of them).
    @State private var hueRange = HueSaturation.Range.master
    /// A section just added from the + (by its title): the Inspector scrolls to it, so it's never added out of view.
    @State private var reveal: String?
    @State private var rampOrigin: [Clip]?
    /// Where the playhead was before a ramp dot's drag moved it to the dot; put back when the drag ends.
    @State private var rampPlayhead: Double?
    /// While a zoom dot is dragged: where the playhead was, to go back to after.
    @State private var zoomPlayhead: Double?

    private var selected: [Clip] {
        model.project.clips.filter { model.selection.contains($0.id) }
    }

    var body: some View {
        let clips = selected
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Group {
                    if !clips.isEmpty, clips.allSatisfy({ $0.kind == .solid }) {
                        SolidIcon().frame(width: 15, height: 11)
                    } else {
                        Image(systemName: headerSymbol(clips)).font(.system(size: 12, weight: .medium))
                    }
                }
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 18)
                Text(title(clips))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
                // Add effect: one video, photo or solid picked.
                // + and ⋯ together, close like a small toolbar.
                HStack(spacing: 2) {
                    let visual = clips.filter { $0.kind != .audio }, sound = clips.filter { $0.kind == .audio }
                    let pictures = !visual.isEmpty && visual.allSatisfy(\.isTransformable)
                    if pictures || !sound.isEmpty { addEffectButton(pictures ? visual : [], sound: sound) }
                    // The whole clip: copy and paste all its properties, reset them, take its effects off.
                    if !clips.isEmpty { ClipPropertiesMenu(model: model) }
                }
            }
            // 3 points less on the right: the header's ⋯ (in a 24-point button) lines up with the sections' (in 18).
            .padding(.leading, 16)
            .padding(.trailing, 13)
            .frame(height: 44)

            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if clips.isEmpty, showsCaptions {
                        captionSection
                    } else if clips.isEmpty {
                        sequenceSection
                    } else {
                        clipSections(clips)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 18)
            }
            .onChange(of: reveal) { _, title in
                guard let title else { return }
                // Once it's laid out.
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(title, anchor: .top) }
                    reveal = nil
                }
            }
            }
        }
        .background(Theme.panel)
    }

    private func primary(_ clips: [Clip]) -> Clip? {
        clips.first { $0.kind != .audio } ?? clips.first
    }

    /// Captions picked, or the caption track's header clicked.
    private var showsCaptions: Bool {
        model.project.captions != nil && (model.captionsFocused || !model.captionSelection.isEmpty)
    }

    private func title(_ clips: [Clip]) -> String {
        if clips.isEmpty, showsCaptions {
            let n = model.captionSelection.count
            return n > 1 ? "\(n) captions" : n == 1 ? "Caption" : "Captions"
        }
        if clips.isEmpty { return "Sequence" }
        let groups = Set(clips.map { $0.linkID ?? $0.id })
        if groups.count == 1, let c = primary(clips) { return model.project.name(of: c) }
        // A video and its own sound are one clip.
        return "\(groups.count) clips"
    }

    private func headerSymbol(_ clips: [Clip]) -> String {
        if clips.isEmpty, showsCaptions { return "captions.bubble" }
        guard let c = primary(clips) else { return "rectangle.on.rectangle" }
        if Set(clips.map { $0.linkID ?? $0.id }).count > 1 { return "square.stack" }
        switch c.kind {
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .text: return "textformat"
        case .solid:
            if c.isPrecomp { return "square.stack.3d.up.fill" }
            if c.particles != nil { return "sparkles" }
            if let sh = c.shape { return sh.kind.symbol }
            if c.vectorMasks?.isEmpty == false { return "point.topleft.down.to.point.bottomright.curvepath" }
            if c.color.a < 0.01 { return "viewfinder" }
            return "square.fill"
        case .model3D: return "cube.transparent.fill"
        case .camera: return "video.fill"
        case .light: return "sun.max.fill"
        }
    }

    // MARK: Captions

    /// The picked caption's words, to retype, and the style every caption shares.
    @ViewBuilder private var captionSection: some View {
        let blocks = model.captionBlocks
        let picked = blocks.filter { model.captionSelection.contains($0.id) }
        if let track = model.project.captions {
            if picked.count == 1, let b = picked.first {
                InspectorSection("Caption") {
                    CaptionTextField(model: model, block: b)
                    Text("Corrections apply wherever this clip is used. Delete removes these words from the captions.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            InspectorSection("Style") {
                ParamRow(icon: .symbol("textformat.size"), label: "Size", value: track.style.size, range: CaptionStyle.sizeRange,
                         format: { "\(Int($0.rounded()))" },
                         onEditing: { if !$0 { model.commitLive() } },
                         onChange: { v in model.setCaptionStyle(live: true) { $0.size = v.rounded() } })
                ParamRow(icon: .symbol("arrow.up.and.down"), label: "Position", value: track.style.y * 100, range: 10...95,
                         format: { "\(Int($0.rounded()))%" },
                         onEditing: { if !$0 { model.commitLive() } },
                         onChange: { v in model.setCaptionStyle(live: true) { $0.y = (v / 100 * 1000).rounded() / 1000 } })
                captionColorRow("Text", icon: "textformat", on: nil, color: track.style.textColor) { s, c in s.textColor = c }
                captionColorRow("Word highlight", icon: "highlighter", on: track.style.highlight, color: track.style.highlightColor,
                                toggle: { $0.highlight.toggle() }) { s, c in s.highlightColor = c }
                captionColorRow("Outline", icon: "a.square", on: track.style.outline, color: track.style.outlineColor,
                                toggle: { $0.outline.toggle() }) { s, c in s.outlineColor = c }
                if model.captionsWaiting {
                    Text("Listening for what's said in the captioned clips…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textFaint)
                } else if let language = transcripts.unsupportedLanguage {
                    // Said, rather than captions made from the wrong language.
                    Text("\(language) speech can't be transcribed on this Mac yet. You can choose the speech language in Settings › General.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// A caption colour: its well, and for a part that can be off (highlight, outline) a chip to turn it on.
    private func captionColorRow(_ label: String, icon: String, on: Bool?, color: RGBA, toggle: ((inout CaptionStyle) -> Void)? = nil,
                                 set: @escaping (inout CaptionStyle, RGBA) -> Void) -> some View {
        // Laid out like the slider rows above: icon, name, then the controls on the right.
        HStack(spacing: 8) {
            RowIconView(icon: .symbol(icon))
                .foregroundStyle(on == false ? Theme.textFaint : Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(on == false ? Theme.textFaint : Theme.text)
            // Highlight and outline: an eye right after the name, to show or hide them (as Grade's beside its title).
            if let on, let toggle {
                CaptionEye(on: on) { model.setCaptionStyle(toggle) }
                    .padding(.leading, -4)
            }
            Spacer()
            ColorField(color: color) { c in model.setCaptionStyle(live: true, settles: true) { set(&$0, c) } }
                .dimmedWell(on == false)
        }
    }

    // MARK: Sequence

    private static let sizes: [(String, Int, Int)] = [
        ("4K  3840 × 2160", 3840, 2160),
        ("1440p  2560 × 1440", 2560, 1440),
        ("1080p  1920 × 1080", 1920, 1080),
        ("720p  1280 × 720", 1280, 720),
        ("Vertical  1080 × 1920", 1080, 1920),
        ("Vertical 4K  2160 × 3840", 2160, 3840),
        ("Square  1080 × 1080", 1080, 1080),
    ]

    /// MOGA: la luz 3D de la secuencia: dónde está y how strong ilumina.
    @ViewBuilder private func lightSection() -> some View {
        let p = model.project
        let luz = p.light3D ?? Light3DData()
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout Light3DData) -> Void) -> Void = { body in
            model.live(autoCommit: false) { q in
                var l = q.light3D ?? Light3DData()
                body(&l)
                q.light3D = l
            }
        }
        let w = Double(p.width), h = Double(p.height)
        InspectorSection("Light", collapsedByDefault: true, marked: luz.enabled) {
            titleRow("On", icon: "lightbulb") {
                Toggle("", isOn: Binding(get: { luz.enabled }, set: { on in
                    model.mutate { q in
                        var l = q.light3D ?? Light3DData()
                        l.enabled = on
                        q.light3D = l
                    }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            if luz.enabled {
                ParamRow(icon: .symbol("arrow.left.and.right"), label: "Position X", value: luz.posX,
                         range: -w...w, step: 1, format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.posX = v.rounded() } }, labelWidth: 66)
                ParamRow(icon: .symbol("arrow.up.and.down"), label: "Position Y", value: luz.posY,
                         range: -h...h, step: 1, format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.posY = v.rounded() } }, labelWidth: 66)
                ParamRow(icon: .symbol("arrow.down.to.line"), label: "Depth", value: luz.posZ,
                         range: -4000...4000, step: 1, format: { "\(Int($0.rounded())) px" }, onEditing: done,
                         onChange: { v in set { $0.posZ = v.rounded() } }, labelWidth: 66)
                ParamRow(icon: .symbol("sun.max"), label: "Intensity", value: luz.intensity * 100, range: 0...200, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in set { $0.intensity = (v / 100).clamped(to: 0...2) } }, labelWidth: 66)
                ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Ambient", value: luz.ambient * 100, range: 0...100, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in set { $0.ambient = (v / 100).clamped(to: 0...1) } }, labelWidth: 66)
                ParamRow(icon: .symbol("star"), label: "Specular", value: luz.specular * 100, range: 0...200, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in set { $0.specular = (v / 100).clamped(to: 0...2) } }, labelWidth: 66)
                ParamRow(icon: .symbol("circle"), label: "Shininess", value: luz.shininess, range: 1...256, step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.shininess = v.rounded().clamped(to: 1...256) } }, labelWidth: 66)
            }
            Button {
                model.addLightLayer(kind: .point)
            } label: {
                Label("Add Animatable Light Layer", systemImage: "plus.circle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(hex: 0xFBBF24))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color(hex: 0xF59E0B).opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(hex: 0xF59E0B).opacity(0.28), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    /// MOGA: la cámara de la secuencia: dónde está, hacia dónde mira y cuánto ve.
    @ViewBuilder private func cameraSection() -> some View {
        let p = model.project
        let cam = p.camera3D ?? Camera3DData()
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        /// Cambia la cámara en vivo (al arrastrar) y la deja al soltar.
        let set: (@escaping (inout Camera3DData) -> Void) -> Void = { body in
            model.live(autoCommit: false) { q in
                var c = q.camera3D ?? Camera3DData()
                body(&c)
                q.camera3D = c
            }
        }
        let w = Double(p.width), h = Double(p.height)
        InspectorSection("Camera", collapsedByDefault: true, marked: cam.enabled) {
            titleRow("On", icon: "video") {
                Toggle("", isOn: Binding(get: { cam.enabled }, set: { on in
                    model.mutate { q in
                        var c = q.camera3D ?? Camera3DData()
                        c.enabled = on
                        q.camera3D = c
                    }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            Button {
                model.addCameraLayer(preset: .mm50)
            } label: {
                Label("Add Animatable Camera Layer", systemImage: "video.badge.plus")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(hex: 0x22D3EE))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color(hex: 0x06B6D4).opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(hex: 0x06B6D4).opacity(0.28), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.vertical, 2)
            if cam.enabled {
                ParamRow(icon: .symbol("arrow.left.and.right"), label: "Position X", value: cam.posX,
                         range: -w...w, step: 1, format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.posX = v.rounded() } }, labelWidth: 66)
                ParamRow(icon: .symbol("arrow.up.and.down"), label: "Position Y", value: cam.posY,
                         range: -h...h, step: 1, format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.posY = v.rounded() } }, labelWidth: 66)
                ParamRow(icon: .symbol("arrow.down.to.line"), label: "Depth", value: cam.posZ,
                         range: -4000...4000, step: 1, format: { "\(Int($0.rounded())) px" }, onEditing: done,
                         onChange: { v in set { $0.posZ = v.rounded() } }, labelWidth: 66)
                ParamRow(icon: .symbol("scope"), label: "Field of view", value: cam.fov,
                         range: 5...160, step: 1, format: { "\(Int($0.rounded()))°" }, onEditing: done,
                         onChange: { v in set { $0.fov = v.rounded() } }, labelWidth: 66)
                titleRow("Depth of field", icon: "circle.dashed") {
                    Toggle("", isOn: Binding(get: { cam.dofEnabled }, set: { on in
                        model.mutate { q in
                            var c = q.camera3D ?? Camera3DData()
                            c.dofEnabled = on
                            q.camera3D = c
                        }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                if cam.dofEnabled {
                    ParamRow(icon: .symbol("circle.dotted"), label: "Focus", value: cam.dofFocus,
                             range: 1...4000, step: 1, format: { "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in set { $0.dofFocus = v.rounded() } }, labelWidth: 66)
                    ParamRow(icon: .symbol("aperture"), label: "Aperture", value: cam.dofAperture,
                             range: 0...200, step: 1, format: { "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in set { $0.dofAperture = v.rounded() } }, labelWidth: 66)
                }
            }
        }
    }

    @ViewBuilder private var sequenceSection: some View {
        let p = model.project
        InspectorSection("Frame") {
            MenuField(label: "\(p.width) × \(p.height)") {
                ForEach(Self.sizes, id: \.0) { item in
                    Button(item.0) { model.setSequence(width: item.1, height: item.2) }
                }
            }
            FrameSizeFields(width: p.width, height: p.height) { w, h in
                model.setSequence(width: w, height: h)
            }
        }
        InspectorSection("Frame rate") {
            MenuField(label: Self.fpsLabel(p.fps)) {
                ForEach(EditorModel.frameRates, id: \.self) { rate in
                    Button(Self.fpsLabel(rate)) { model.setFPS(rate) }
                }
            }
            if !p.settingsLocked && !p.assets.contains(where: { $0.kind == .video }) {
                Text("Matches the first video you import.")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
            }
        }
        // MOGA: la camara de la secuencia (el 3D). Con ella encendida, las capas con 3D se ven en perspectiva.
        cameraSection()
        // MOGA: la luz 3D, que sombrea las capas con 3D.
        lightSection()
        // MOGA: el maestro y el obturador del desenfoque de movimiento.
        motionBlurSettingsSection()
        // Folded unless opened (it stays as left): most work is SDR, and HDR is picked here on purpose. Folded, a
        // dot says the project is HDR.
        InspectorSection("Dynamic range", collapsedByDefault: true, marked: p.isHDR) {
            MenuField(label: p.isHDR ? "HDR (HLG)" : "SDR (Rec. 709)") {
                Button("SDR (Rec. 709)") { model.setHDR(false) }
                Button("HDR (HLG)") { model.setHDR(true) }
            }
            Text(p.isHDR ? "HDR footage keeps its bright highlights and exports as 10\u{2011}bit HEVC." : "HDR footage is converted to SDR.")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func fpsLabel(_ fps: Double) -> String {
        (abs(fps - fps.rounded()) < 0.001 ? String(Int(fps)) : String(format: "%.2f", fps)) + " fps"
    }

    // MARK: Clips

    @State private var inspectorCategory: InspectorCategory = .all

    private enum InspectorCategory: String, CaseIterable {
        case all = "All"
        case motion = "Motion"
        case color = "Color"
        case effects = "Effects"
        case audio = "Audio"
    }

    @ViewBuilder private func clipSections(_ clips: [Clip]) -> some View {
        if clips.count == 1, let c = clips.first, c.kind == .camera {
            cameraClipSections(c)
        } else if clips.count == 1, let c = clips.first, c.kind == .light {
            lightClipSections(c)
        } else {
            standardClipSections(clips)
        }
    }

    @ViewBuilder private func standardClipSections(_ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let visual = clips.filter { $0.kind != .audio }
        let audio = clips.filter { $0.kind == .audio }
        let sourced = clips.filter { $0.playsSource }
        let offSpeed = sourced.first.map { abs($0.speed - 1) > 0.001 } ?? false
        let offGain = audio.first.map { abs($0.gainDB) > 0.001 } ?? false

        // Barra de secciones funcionales del Inspector filtrada según el tipo real de capa seleccionada.
        let hasVisual = !visual.isEmpty
        let hasAudio = !audio.isEmpty
        let hasTransformable = !visual.filter(\.isTransformable).isEmpty
        let hasColorable = visual.contains { $0.kind == .video || $0.kind == .image || ($0.kind == .solid && !$0.isPrecomp) || $0.kind == .text }
        let visibleCats: [InspectorCategory] = InspectorCategory.allCases.filter { cat in
            switch cat {
            case .all: return true
            case .motion: return hasVisual
            case .color: return hasColorable
            case .effects: return hasTransformable
            case .audio: return hasAudio
            }
        }
        let activeCat = visibleCats.contains(inspectorCategory) ? inspectorCategory : .all
        if visibleCats.count > 2 {
            HStack(spacing: 3) {
                ForEach(visibleCats, id: \.self) { cat in
                    let sel = activeCat == cat
                    Button {
                        inspectorCategory = cat
                    } label: {
                        Text(cat.rawValue)
                            .font(.system(size: 10.5, weight: sel ? .semibold : .medium))
                            .foregroundStyle(sel ? Theme.text : Theme.textDim)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(sel ? Theme.accent.opacity(0.18) : Color.clear))
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(sel ? Theme.accent.opacity(0.45) : Color.clear, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 4)
        }

        let showMotion = activeCat == .all || activeCat == .motion
        let showColor = activeCat == .all || activeCat == .color
        let showEffects = activeCat == .all || activeCat == .effects
        let showAudio = activeCat == .all || activeCat == .audio

        // Cabecera específica por tipo de capa/objeto: Pre-comp, Text, Null 3D, Particles, Shape, Pen Shape Layer o Solid.
        if showMotion || showColor, clips.count == 1, let c = clips.first {
            if c.kind == .text { textSection(c) }
            if c.kind == .solid {
                if let pid = c.precompID, let comp = model.project.composition(pid) {
                    InspectorSection("Pre-composition") {
                        HStack {
                            Label("\(comp.clips.count) layers · \(String(format: "%.1fs", comp.duration))", systemImage: "square.stack.3d.up.fill")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.textDim)
                            Spacer()
                            Button("Open Pre-comp") { model.openComposition(pid) }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.onText)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Capsule().fill(Theme.accent))
                        }
                    }
                } else if c.color.a < 0.01 && c.shape == nil && c.particles == nil && (c.vectorMasks ?? []).isEmpty {
                    InspectorSection("Null Object (3D Controller)") {
                        Text("Invisible parent controller. Link other layers to this Null in the Timeline Parent column.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    let sectionTitle = c.particles != nil ? "Particles"
                        : (c.shape != nil ? "Shape" : ((c.vectorMasks ?? []).isEmpty ? "Solid" : "Shape Layer"))
                    InspectorSection(sectionTitle, menu: sectionMenu(sectionTitle, source: c, targets: [c], apply: { $0.color = $1.color })) {
                        HStack(spacing: 8) {
                            RowIconView(icon: .symbol("paintbrush"))
                                .foregroundStyle(Theme.textDim)
                                .frame(width: 18)
                            Text("Fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            ColorField(color: c.color) { color in
                                model.live { p in
                                    if let i = p.index(of: c.id) { p.clips[i].color = color }
                                }
                            }
                        }
                        if let sh = c.shape { shapeRows(c, sh) }
                        if let sp = c.particles { particleRows(c, sp) }
                    }
                }
            }
        }

        if showAudio || showMotion, sourced.first != nil || audio.first != nil {
            let ramped = sourced.first?.isRamped ?? false
            // Like the other sections: Reset puts the whole section back (speed, ramp and volume).
            InspectorSection("Playback", menu: playbackMenu(sourced: sourced, audio: audio, ids: ids,
                                                            reset: offSpeed || ramped || offGain ? { model.resetPlayback(volume: Set(audio.map(\.id))) } : nil),
                             marked: offSpeed || ramped || offGain) {
                if let first = audio.first {
                    ParamRow(icon: .symbol("speaker.wave.2"), label: "Volume",
                             value: first.gainDB, range: -60...12, format: formatDB,
                             onEditing: { if !$0 { model.commitLive() } },
                             onChange: { v in
                                 let audioIDs = Set(audio.map(\.id))
                                 model.live(autoCommit: false) { p in
                                     for i in p.clips.indices where audioIDs.contains(p.clips[i].id) { p.clips[i].gainDB = (v * 10).rounded() / 10 }
                                 }
                             })
                }
                if let first = sourced.first {
                    ParamRow(icon: .symbol("clock.arrow.circlepath"), label: "Speed",
                             value: first.speed * 100, range: 10...5000, logarithmic: true,
                             format: { "\(Int($0.rounded()))%" },
                             onEditing: { began in
                                 if began {
                                     speedOrigin = model.project.clips
                                 } else {
                                     speedOrigin = nil
                                     model.commitLive()
                                 }
                             },
                             onChange: { applySpeed($0 / 100, ids: ids) },
                             inside: AnyView(RampButton(on: ramped) { toggleRamp(first, ids: ids) }))
                    // The ramp, while the clip has one (kept up mid-drag, even if a dot is pulled back out).
                    if ramped || rampOrigin != nil {
                        SpeedRampGraph(clip: first, fps: model.project.fps, onEditing: { began in
                            model.showPlayheadTime = began
                            if began {
                                rampOrigin = model.project.clips
                            } else {
                                rampOrigin = nil
                                model.commitLive()
                                if let back = rampPlayhead {
                                    rampPlayhead = nil
                                    model.endPreview(returningTo: back)
                                } else if !model.isPlaying {
                                    model.endPreview(returningTo: model.playhead)
                                }
                            }
                        }, onChange: { shape, focus in
                            guard let origin = rampOrigin else { return }
                            let sticky = model.sticky
                            model.live(autoCommit: false) { p in
                                p.clips = origin
                                p.setRamp(ids: p.linked(ids), speed: shape.mid, points: (shape.p1, shape.p2, shape.p3, shape.p4),
                                          start: shape.start, end: shape.end, sticky: sticky)
                            }
                            // The playhead and viewer follow the dot being dragged, to show the frame it's on
                            // (never while playing, which would stop playback).
                            if let focus, !model.isPlaying, let c = model.project.clips.first(where: { $0.id == first.id }) {
                                if rampPlayhead == nil { rampPlayhead = model.playhead }
                                model.previewAt(SpeedRampGraph.time(of: focus, in: c))
                            }
                        }, onSet: { shape in
                            let sticky = model.sticky
                            model.mutate { p in
                                p.setRamp(ids: p.linked(ids), speed: shape.mid, points: (shape.p1, shape.p2, shape.p3, shape.p4),
                                          start: shape.start, end: shape.end, sticky: sticky)
                            }
                        })
                        .transition(.opacity)
                    }
                }
            }
        }

        let movable = visual.filter(\.isTransformable)
        if !movable.isEmpty {
            if showMotion {
                transformSection(movable)
                if movable.count == 1 { keyframeSection(movable[0], excluding: Self.transformKeyProps) }
                if movable.count == 1, movable[0].kind == .video { trackSection(movable[0]) }
                layer3DSection(movable)
                motionBlurSection(movable)
            }
            if showColor || showEffects { blendSection(movable) }
            if showEffects { matteSection(movable) }
        } else if showMotion, visual.count == 1, visual[0].kind == .text {
            textTransformSection(visual[0])
            // MOGA: un titulo tambien lleva claves (las escribe el estabilizador) y soporte 3D + extrusión.
            keyframeSection(visual[0])
            layer3DSection([visual[0]])
            motionBlurSection([visual[0]])
        }
        if showMotion, !visual.isEmpty { transitionSection(visual) }
        if showMotion, !visual.isEmpty { fadeSection(audio.isEmpty ? "Fade" : "Video fade", visual) }
        if showAudio, !audio.isEmpty { fadeSection(visual.isEmpty ? "Fade" : "Audio fade", audio) }
        // Only footage is graded: a title's or a solid's colour is set directly.
        let graded = visual.filter { ($0.kind == .video || $0.kind == .image) && $0.grade != nil }
        if showColor, !graded.isEmpty { colorSection(graded) }
        // Added effects, then the button to add another: one clip (a video, photo or solid) at a time.
        if showEffects, !visual.isEmpty, visual.allSatisfy(\.isTransformable) { effectSections(visual) }
        if showAudio, !audio.isEmpty { voiceIsolationSection(audio) }
    }

    /// Voice Isolation on the picked sound clips that have it: Amount, how much of everything but the voice is taken out
    /// (100% all of it). The first time, the file's sound is split in the background (a spinner by the title); after that
    /// the slider and the eye change only the mix, at once.
    @ViewBuilder private func voiceIsolationSection(_ clips: [Clip]) -> some View {
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        if let c = clips.first(where: { $0.voiceIsolation != nil }), let e = c.voiceIsolation {
            let have = clips.filter { $0.voiceIsolation != nil }
            let ids = Set(have.map(\.id))
            let files = Set(have.compactMap(\.assetID))
            InspectorSection("Voice Isolation", menu: sectionMenu("Voice Isolation", source: have.count == 1 ? c : nil, targets: have, apply: { $0.voiceIsolation = $1.voiceIsolation },
                                                                  resettable: true,
                                                                  reset: e == VoiceIsolation(on: e.on) ? nil : { effect(ids) { $0.voiceIsolation = VoiceIsolation(on: e.on) } },
                                                                  remove: { effect(ids) { $0.voiceIsolation = nil } }),
                             accessory: AnyView(CaptionEye(on: e.on) { effect(ids) { $0.voiceIsolation?.on.toggle() } }),
                             status: AnyView(EnhanceStatus(media: model.media, files: files))) {
                ParamRow(icon: .symbol("waveform"), label: "Amount", value: e.amount, range: 0...100,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in liveEffect(ids) { $0.voiceIsolation?.amount = v.rounded() } })
                    .opacity(e.on ? 1 : 0.5)
            }
        }
    }

    // MARK: Section menus

    /// Playback's ⋯: its speed and volume, copied from one clip (with its sound) and pasted onto the picked clips. A speed
    /// ramp belongs to its own clip's footage, so the speed is pasted as a steady one; clips change length as with the
    /// Speed field.
    private func playbackMenu(sourced: [Clip], audio: [Clip], ids: Set<UUID>, reset: (() -> Void)?) -> SectionMenu {
        let single = Set(selected.map { $0.linkID ?? $0.id }).count == 1
        let speedFrom = model.sectionCopies["Playback"], volumeFrom = model.sectionCopies["Playback volume"]
        let speedIDs = model.project.unlocked(Set(sourced.map(\.id))), audioIDs = model.project.unlocked(Set(audio.map(\.id)))
        let canPaste = (speedFrom != nil && !speedIDs.isEmpty) || (volumeFrom != nil && !audioIDs.isEmpty)
        return SectionMenu(
            copy: single ? {
                model.sectionCopies["Playback"] = sourced.first
                model.sectionCopies["Playback volume"] = audio.first
            } : nil,
            paste: canPaste ? {
                let sticky = model.sticky
                let group = model.project.linked(speedIDs)
                model.mutate { p in
                    if let s = speedFrom, !group.isEmpty { p.retime(ids: group, sticky: sticky) { $0.speed = s.speed; $0.ramp = nil } }
                    if let v = volumeFrom {
                        for i in p.clips.indices where audioIDs.contains(p.clips[i].id) { p.clips[i].gainDB = v.gainDB }
                    }
                }
            } : nil,
            copyable: true, reset: reset, resettable: true)
    }

    /// A section's ⋯ menu: Copy takes the section's values from `source`; Paste gives `targets` the values copied last
    /// under `key` (as one undo step, unlocked clips only).
    private func sectionMenu(_ key: String, source: Clip?, targets: [Clip], apply: @escaping (inout Clip, Clip) -> Void,
                             resettable: Bool = false, reset: (() -> Void)? = nil, remove: (() -> Void)? = nil) -> SectionMenu {
        let ids = model.project.unlocked(Set(targets.map(\.id)))
        return SectionMenu(
            copy: source.map { s in { model.sectionCopies[key] = s } },
            paste: model.sectionCopies[key].flatMap { s in ids.isEmpty ? nil : {
                model.mutate { p in
                    for i in p.clips.indices where ids.contains(p.clips[i].id) { apply(&p.clips[i], s) }
                }
            } },
            copyable: true, reset: reset, resettable: resettable, remove: remove)
    }

    // MARK: Effects

    /// A clip's effect changed while dragging a slider (one undo step when it settles).
    private func liveEffect(_ id: UUID, _ body: @escaping (inout Clip) -> Void) {
        model.live(autoCommit: false) { p in if let i = p.index(of: id) { body(&p.clips[i]) } }
    }

    private func effect(_ id: UUID, _ body: @escaping (inout Clip) -> Void) {
        model.mutate { p in if let i = p.index(of: id) { body(&p.clips[i]) } }
    }

    /// The same, for every clip in `ids` (one undo step).
    private func effect(_ ids: Set<UUID>, _ body: @escaping (inout Clip) -> Void) {
        model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { body(&p.clips[i]) } }
    }

    private func liveEffect(_ ids: Set<UUID>, _ body: @escaping (inout Clip) -> Void) {
        model.live(autoCommit: false) { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { body(&p.clips[i]) } }
    }

    /// MOGA: cambia un efecto del catálogo (el de ese tipo) en cada clip elegido que lo tenga.
    private func fxEdit(_ ids: Set<UUID>, kind: String, live: Bool, _ change: @escaping (inout FXInstance) -> Void) {
        let body: (inout Clip) -> Void = { clip in
            guard var list = clip.fx, let i = list.firstIndex(where: { $0.kind == kind }) else { return }
            change(&list[i])
            clip.fx = list
        }
        if live { liveEffect(ids, body) } else { effect(ids, body) }
    }

    @ViewBuilder private func fxCard(_ inst: FXInstance, clips: [Clip], done: @escaping (Bool) -> Void) -> some View {
        if let d = FXLibrary.def(inst.kind) {
            let kind = inst.kind
            let ids = Set(clips.filter { ($0.fx ?? []).contains { $0.kind == kind } }.map(\.id))
            let rows = d.params + [FXLibrary.amountParam]
            let labelWidth = CGFloat(min(110, max(52, Double(rows.map { $0.label.count }.max() ?? 6) * 6.4 + 8)))
            let menu = SectionMenu(
                // MOGA: sin `Dictionary(uniqueKeysWithValues:)`: con dos controles del mismo nombre
                // esa inicialización peta y se cae la app (como pasó con el catálogo de efectos).
                reset: { fxEdit(ids, kind: kind, live: false) { $0.values = Dictionary(d.params.map { ($0.key, $0.def) }, uniquingKeysWith: { _, nuevo in nuevo }) } },
                resettable: true,
                remove: { effect(ids) { c in
                    let gone = (c.fx ?? []).filter { $0.kind == kind }
                    let rest = (c.fx ?? []).filter { $0.kind != kind }
                    c.fx = rest.isEmpty ? nil : rest
                    // Las claves de los controles del efecto se van con él.
                    for inst in gone { c.clearFXTracks(inst.id) }
                } })
            InspectorSection(d.name, menu: menu,
                             accessory: AnyView(CaptionEye(on: inst.on) { fxEdit(ids, kind: kind, live: false) { $0.on.toggle() } })) {
                Group {
                    ForEach(rows, id: \.key) { p in
                        if clips.count == 1 {
                            AnimatedParamRow(model: model, clipID: clips[0].id, key: ClipAnim.fxKey(inst.id, p.key), icon: p.symbol,
                                             label: p.label, k: 1, suffix: p.unit == .percent ? "%" : p.unit == .degrees ? "°" : "",
                                             range: p.range, labelWidth: labelWidth,
                                             base: { _ in inst.values[p.key] ?? p.def },
                                             staticChange: { v in fxEdit(ids, kind: kind, live: true) { $0.values[p.key] = v.rounded() } })
                        } else {
                        ParamRow(icon: .symbol(p.symbol), label: p.label, value: inst.values[p.key] ?? p.def, range: p.range,
                                 format: { v in
                                     let n = Int(v.rounded())
                                     switch p.unit {
                                     case .percent: return "\(n)%"
                                     case .degrees: return "\(n)°"
                                     default: return "\(n)"
                                     }
                                 }, onEditing: done,
                                 onChange: { v in fxEdit(ids, kind: kind, live: true) { $0.values[p.key] = v.rounded() } },
                                 labelWidth: labelWidth)
                        }
                    }
                }
                .opacity(inst.on ? 1 : 0.5)
            }
        }
    }

    /// The added effects' sections, for one clip or several: a section shows when any picked clip has that effect,
    /// shows the first one's values, and a change goes to every picked clip that has it.
    @ViewBuilder private func effectSections(_ clips: [Clip]) -> some View {
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        if let c = clips.first(where: { $0.hueSaturation != nil }), let hs = c.hueSaturation {
            let have = clips.filter { $0.hueSaturation != nil }
            let ids = Set(have.map(\.id))
            let shift = hs.shift(hueRange)
            let setShift: (@escaping (inout HueSaturation.Shift) -> Void) -> Void = { body in
                let range = hueRange
                liveEffect(ids) { clip in
                    var v = clip.hueSaturation ?? HueSaturation()
                    var sh = v.shift(range)
                    body(&sh)
                    v.shifts[range] = sh.isZero ? nil : sh
                    clip.hueSaturation = v
                }
            }
            InspectorSection("Hue/Saturation", menu: sectionMenu("Hue/Saturation", source: have.count == 1 ? c : nil, targets: have, apply: { $0.hueSaturation = $1.hueSaturation },
                                                                  resettable: true,
                                                                  reset: hs.isNeutral ? nil : { effect(ids) { $0.hueSaturation?.shifts = [:] } },
                                                                  remove: { effect(ids) { $0.hueSaturation = nil } }),
                             accessory: AnyView(CaptionEye(on: hs.on) { effect(ids) { $0.hueSaturation?.on.toggle() } })) {
                Group {
                    titleRow("Colors", icon: "paintpalette") {
                        MenuField(label: hueRange.label) {
                            ForEach(HueSaturation.Range.allCases, id: \.self) { r in
                                Button(r.label + (hs.shift(r).isZero || r == .master ? "" : "  •")) { hueRange = r }
                            }
                        }
                        .frame(width: 150)
                    }
                    ParamRow(icon: .symbol("swatchpalette"), label: "Hue", value: shift.hue, range: -180...180,
                             format: { v in let n = Int(v.rounded()); return (n > 0 ? "+" : "") + "\(n)°" }, onEditing: done,
                             onChange: { v in setShift { $0.hue = v.rounded() } }, labelWidth: 66)
                    ParamRow(icon: .symbol("drop.halffull"), label: "Saturation", value: shift.saturation, range: -100...100,
                             format: { v in let n = Int(v.rounded()); return (n > 0 ? "+" : "") + "\(n)" }, onEditing: done,
                             onChange: { v in setShift { $0.saturation = v.rounded() } }, labelWidth: 66)
                    ParamRow(icon: .symbol("sun.max"), label: "Lightness", value: shift.lightness, range: -100...100,
                             format: { v in let n = Int(v.rounded()); return (n > 0 ? "+" : "") + "\(n)" }, onEditing: done,
                             onChange: { v in setShift { $0.lightness = v.rounded() } }, labelWidth: 66)
                }
                .opacity(hs.on ? 1 : 0.5)
            }
        }
        if let c = clips.first(where: { $0.levels != nil }), let lv = c.levels {
            let have = clips.filter { $0.levels != nil }
            let ids = Set(have.map(\.id))
            InspectorSection("Levels", menu: sectionMenu("Levels", source: have.count == 1 ? c : nil, targets: have, apply: { $0.levels = $1.levels },
                                                          resettable: true,
                                                          reset: lv.isNeutral ? nil : { effect(ids) { $0.levels?.black = 0; $0.levels?.white = 255; $0.levels?.midtones = nil } },
                                                          remove: { effect(ids) { $0.levels = nil } }),
                             accessory: AnyView(CaptionEye(on: lv.on) { effect(ids) { $0.levels?.on.toggle() } })) {
                Group {
                    LevelsHistogram(model: model, clip: c, black: lv.black, white: lv.white, mid: lv.midPoint,
                                    onChange: { black, white in
                                        liveEffect(ids) { clip in
                                            let top = clip.levels?.white ?? 255, bottom = clip.levels?.black ?? 0
                                            if let black { clip.levels?.black = min(black, top - 1) }
                                            if let white { clip.levels?.white = max(white, bottom + 1) }
                                        }
                                    },
                                    onMid: { x in
                                        // Read against the clip shown; every picked clip gets the same midtones.
                                        let g = lv.midtones(at: x.rounded())
                                        liveEffect(ids) { $0.levels?.midtones = g }
                                    },
                                    onEnd: { done(false) })
                    ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Black", value: lv.black, range: 0...254,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { clip in let top = clip.levels?.white ?? 255; clip.levels?.black = min(v.rounded(), top - 1) } },
                             labelWidth: 66)
                    // Where the middle line is, on the same 0...255 scale as Black and White: halfway leaves the midtones,
                    // nearer black brightens them, nearer white darkens them. It keeps a little inside both.
                    ParamRow(icon: .symbol("circle.bottomhalf.filled"), label: "Midtones", value: lv.midPoint, range: lv.midRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in
                                 let g = lv.midtones(at: v.rounded())
                                 liveEffect(ids) { $0.levels?.midtones = g }
                             },
                             labelWidth: 66)
                    ParamRow(icon: .symbol("sun.max"), label: "White", value: lv.white, range: 1...255,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { clip in let bottom = clip.levels?.black ?? 0; clip.levels?.white = max(v.rounded(), bottom + 1) } },
                             labelWidth: 66)
                }
                .opacity(lv.on ? 1 : 0.5)
            }
        }
        if let c = clips.first(where: { $0.mask != nil }), let m = c.mask {
            let have = clips.filter { $0.mask != nil }
            let ids = Set(have.map(\.id))
            let t = model.playhead
            let mCorners = have.count == 1 ? c.animValue("mask.corners", base: m.corners, at: t) : m.corners
            let mFeather = have.count == 1 ? c.animValue("mask.feather", base: m.feather, at: t) : m.feather
            let mShadow = have.count == 1 ? c.animValue("mask.shadow", base: m.shadow ?? 0, at: t) : (m.shadow ?? 0)
            let mRot = have.count == 1 ? c.animValue("mask.rotation", base: m.rotation, at: t) : m.rotation
            InspectorSection("Mask", menu: sectionMenu("Mask", source: have.count == 1 ? c : nil, targets: have, apply: { $0.mask = $1.mask },
                                                        resettable: true,
                                                        reset: m == ClipMask(on: m.on) ? nil : { effect(ids) { $0.mask = ClipMask(on: m.on) } },
                                                        remove: { effect(ids) { $0.mask = nil } }),
                             accessory: AnyView(CaptionEye(on: m.on) { effect(ids) { $0.mask?.on.toggle() } })) {
                Group {
                    ParamRow(icon: .symbol("square.dashed"), label: "Corners", value: mCorners, range: 0...100,
                             format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.mask?.corners = r; syncAnimKey(&$0, key: "mask.corners", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "mask.corners", currentValue: mCorners))
                    ParamRow(icon: .symbol("aqi.medium"), label: "Feather", value: mFeather, range: 0...200,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.mask?.feather = r; syncAnimKey(&$0, key: "mask.feather", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "mask.feather", currentValue: mFeather))
                    ParamRow(icon: .symbol("shadow"), label: "Shadow", value: mShadow, range: 0...100,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.mask?.shadow = r; syncAnimKey(&$0, key: "mask.shadow", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "mask.shadow", currentValue: mShadow))
                    // MOGA: el motor ya sabia girar la mascara y dejar solo lo de fuera; faltaban los mandos.
                    ParamRow(icon: .symbol("rotate.right"), label: "Rotation", value: mRot, range: -180...180,
                             format: { "\(Int($0.rounded()))°" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.mask?.rotation = r; syncAnimKey(&$0, key: "mask.rotation", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "mask.rotation", currentValue: mRot))
                    titleRow("Keep outside", icon: "square.dashed") {
                        Segments(options: ["Off", "On"], selected: m.keepOutside ? 1 : 0) { i in
                            effect(ids) { $0.mask?.keepOutside = i == 1 }
                        }
                        .frame(width: 120)
                    }
                }
                .opacity(m.on ? 1 : 0.5)
            }
        }
        // MOGA: máscaras vectoriales (caminos de Bézier sobre el dibujo del clip, como las de After Effects).
        if let c = clips.first(where: { !($0.vectorMasks ?? []).isEmpty }), let list = c.vectorMasks {
            let have = clips.filter { !($0.vectorMasks ?? []).isEmpty }
            let ids = Set(have.map(\.id))
            InspectorSection("Vector Masks", menu: sectionMenu("Vector Masks", source: have.count == 1 ? c : nil, targets: have,
                                                               apply: { $0.vectorMasks = $1.vectorMasks },
                                                               resettable: true,
                                                               reset: { effect(ids) { $0.vectorMasks = nil } },
                                                               remove: { effect(ids) { $0.vectorMasks = nil } })) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(list.enumerated()), id: \.offset) { i, m in
                        vectorMaskRows(ids, i, m, singleClip: have.count == 1 ? c : nil)
                    }
                    HStack(spacing: 14) {
                        Button {
                            effect(ids) { clip in
                                var l = clip.vectorMasks ?? []
                                l.append(VectorMask())
                                clip.vectorMasks = l
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                                Text("Add mask").font(.system(size: 11.5))
                            }
                            .foregroundStyle(Theme.textDim)
                        }
                        .buttonStyle(.plain)
                        Button {
                            model.startNewPenMask(on: c.id)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "pencil.tip").font(.system(size: 10, weight: .semibold))
                                Text("Pen Tool").font(.system(size: 11.5))
                            }
                            .foregroundStyle(model.penToolActive ? Color(hex: 0x38BDF8) : Theme.textDim)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        if let c = clips.first(where: { $0.greenScreen != nil }), let k = c.greenScreen {
            let have = clips.filter { $0.greenScreen != nil }
            let ids = Set(have.map(\.id))
            let t = model.playhead
            let kThr = have.count == 1 ? c.animValue("key.threshold", base: k.threshold, at: t) : k.threshold
            let kFth = have.count == 1 ? c.animValue("key.feather", base: k.feather, at: t) : k.feather
            InspectorSection("Green Screen", menu: sectionMenu("Green Screen", source: have.count == 1 ? c : nil, targets: have, apply: { $0.greenScreen = $1.greenScreen },
                                                                resettable: true,
                                                                reset: k == ChromaKey(on: k.on) ? nil : { effect(ids) { $0.greenScreen = ChromaKey(on: k.on) } },
                                                                remove: { effect(ids) { $0.greenScreen = nil } }),
                             accessory: AnyView(CaptionEye(on: k.on) { effect(ids) { $0.greenScreen?.on.toggle() } })) {
                Group {
                    titleRow("Screen", icon: "rectangle.inset.filled") {
                        Segments(options: ["Green", "Blue"], selected: k.blue ? 1 : 0) { i in effect(ids) { $0.greenScreen?.blue = i == 1 } }
                            .frame(width: 150)
                    }
                    ParamRow(icon: .symbol("slider.horizontal.3"), label: "Amount", value: kThr, range: 0...100,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.greenScreen?.threshold = r; syncAnimKey(&$0, key: "key.threshold", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "key.threshold", currentValue: kThr))
                    ParamRow(icon: .symbol("aqi.medium"), label: "Feather", value: kFth, range: 0...100,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.greenScreen?.feather = r; syncAnimKey(&$0, key: "key.feather", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "key.feather", currentValue: kFth))
                }
                .opacity(k.on ? 1 : 0.5)
            }
        }
        // MOGA: Stylize (viñeta, grano, aberración cromática, pixelado, espejo), de Deathcore Studio.
        if let c = clips.first(where: { $0.stylize != nil }), let fx = c.stylize {
            let have = clips.filter { $0.stylize != nil }
            let ids = Set(have.map(\.id))
            let t = model.playhead
            let sVig = have.count == 1 ? c.animValue("stylize.vignette", base: fx.vignette, at: t) : fx.vignette
            let sGrn = have.count == 1 ? c.animValue("stylize.grain", base: fx.grain, at: t) : fx.grain
            let sAbr = have.count == 1 ? c.animValue("stylize.aberration", base: fx.aberration, at: t) : fx.aberration
            let sPix = have.count == 1 ? c.animValue("stylize.pixelate", base: fx.pixelate, at: t) : fx.pixelate
            let sGlt = have.count == 1 ? c.animValue("stylize.glitch", base: fx.glitch, at: t) : fx.glitch
            InspectorSection("Stylize", menu: sectionMenu("Stylize", source: have.count == 1 ? c : nil, targets: have, apply: { $0.stylize = $1.stylize },
                                                           resettable: true,
                                                           reset: fx.isNeutral ? nil : { effect(ids) { $0.stylize = Stylize() } },
                                                           remove: { effect(ids) { $0.stylize = nil } }),
                             accessory: AnyView(CaptionEye(on: fx.on) { effect(ids) { $0.stylize?.on.toggle() } })) {
                Group {
                    titleRow("Preset", icon: "wand.and.stars") {
                        MenuField(label: Stylize.presets.first(where: { $0.value.sameLook(as: fx) })?.name ?? "Custom") {
                            ForEach(Stylize.presets, id: \.name) { pr in
                                Button(pr.name) { effect(ids) { $0.stylize = pr.value } }
                            }
                        }
                        .frame(width: 150)
                    }
                    ParamRow(icon: .symbol("circle.dashed"), label: "Vignette", value: sVig, range: 0...100,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.stylize?.vignette = r; syncAnimKey(&$0, key: "stylize.vignette", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "stylize.vignette", currentValue: sVig))
                    ParamRow(icon: .symbol("circle.grid.3x3"), label: "Film grain", value: sGrn, range: 0...100,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.stylize?.grain = r; syncAnimKey(&$0, key: "stylize.grain", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "stylize.grain", currentValue: sGrn))
                    ParamRow(icon: .symbol("camera.filters"), label: "Chroma", value: sAbr, range: 0...100,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.stylize?.aberration = r; syncAnimKey(&$0, key: "stylize.aberration", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "stylize.aberration", currentValue: sAbr))
                    ParamRow(icon: .symbol("square.grid.3x3"), label: "Pixelate", value: sPix, range: 0...100,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.stylize?.pixelate = r; syncAnimKey(&$0, key: "stylize.pixelate", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "stylize.pixelate", currentValue: sPix))
                    ParamRow(icon: .symbol("waveform.path"), label: "Glitch", value: sGlt, range: 0...100,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.stylize?.glitch = r; syncAnimKey(&$0, key: "stylize.glitch", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "stylize.glitch", currentValue: sGlt))
                    titleRow("Mirror", icon: "rectangle.split.2x1") {
                        MenuField(label: fx.mirror.label) {
                            ForEach(Stylize.Mirror.allCases, id: \.self) { m in
                                Button(m.label) { effect(ids) { $0.stylize?.mirror = m } }
                            }
                        }
                        .frame(width: 150)
                    }
                }
                .opacity(fx.on ? 1 : 0.5)
            }
        }
        // MOGA: efectos del catálogo FXLibrary: una tarjeta por efecto, con los controles que declara su definición.
        // MOGA: los efectos de todos los clips elegidos, no sólo los del primero.
        let fxKinds: [String] = {
            var seen = Set<String>(), out: [String] = []
            for c in clips { for inst in c.fx ?? [] where seen.insert(inst.kind).inserted { out.append(inst.kind) } }
            return out
        }()
        if !fxKinds.isEmpty {
            ForEach(fxKinds, id: \.self) { kind in
                if let inst = clips.compactMap({ $0.fx?.first { $0.kind == kind } }).first {
                    fxCard(inst, clips: clips, done: done)
                }
            }
        }
        if let c = clips.first(where: { $0.dropShadow != nil }), let sh = c.dropShadow {
            let have = clips.filter { $0.dropShadow != nil }
            let ids = Set(have.map(\.id))
            let t = model.playhead
            let shOp = have.count == 1 ? c.animValue("shadow.opacity", base: sh.opacity, at: t) : sh.opacity
            let shBl = have.count == 1 ? c.animValue("shadow.blur", base: sh.blur, at: t) : sh.blur
            let shDs = have.count == 1 ? c.animValue("shadow.distance", base: sh.distance, at: t) : sh.distance
            InspectorSection("Drop Shadow", menu: sectionMenu("Drop Shadow", source: have.count == 1 ? c : nil, targets: have, apply: { $0.dropShadow = $1.dropShadow },
                                                               remove: { effect(ids) { $0.dropShadow = nil } }),
                             accessory: AnyView(CaptionEye(on: sh.on) { effect(ids) { $0.dropShadow?.on.toggle() } })) {
                Group {
                    titleColorRow("Color", icon: "paintpalette", color: sh.color, dim: !sh.on) { col in liveEffect(ids) { $0.dropShadow?.color = col } }
                    ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Opacity", value: shOp * 100, range: 0...100,
                             format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in let r = v.rounded() / 100; liveEffect(ids) { $0.dropShadow?.opacity = r; syncAnimKey(&$0, key: "shadow.opacity", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "shadow.opacity", currentValue: shOp))
                    ParamRow(icon: .symbol("aqi.medium"), label: "Blur", value: shBl, range: 0...120,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.dropShadow?.blur = r; syncAnimKey(&$0, key: "shadow.blur", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "shadow.blur", currentValue: shBl))
                    ParamRow(icon: .symbol("arrow.down"), label: "Distance", value: shDs, range: 0...120,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.dropShadow?.distance = r; syncAnimKey(&$0, key: "shadow.distance", value: r) } },
                             trailing: animDiamondOrNil(for: have, key: "shadow.distance", currentValue: shDs))
                    // A shadow shows on what's under the clip: full frame, there's nothing.
                    if c.mask == nil, c.transform.map({ $0.scale >= 0.999 && $0.zoom == nil }) ?? true {
                        Text("Shows once the clip is smaller than the frame (Transform) or masked.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .opacity(sh.on ? 1 : 0.5)
            }
        }
    }

    /// The + at the top right: the effects this clip hasn't got, and ones copied from another clip to paste onto it.
    /// The + at the top right, for one clip or several: each effect is added to the picked clips that haven't got it,
    /// and an effect copied from a clip is pasted onto them (added where there's none, its values replacing the
    /// clip's own where there is), as one undo step.
    private func addEffectButton(_ clips: [Clip], sound: [Clip] = []) -> AddEffectButton {
        let ids = model.project.unlocked(Set((clips + sound).map(\.id)))
        let voices = sound.filter { ids.contains($0.id) }
        let targets = clips.filter { ids.contains($0.id) }
        let footage = targets.filter { $0.kind == .video || $0.kind == .image }
        let several = targets.count > 1
        /// Adds (or pastes) on the clips `which` picks, as one step.
        func each(_ which: [Clip], _ body: @escaping (inout Clip) -> Void) -> () -> Void {
            let ids = Set(which.map(\.id))
            return { model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { body(&p.clips[i]) } } }
        }
        func add(_ which: [Clip], lacking: (Clip) -> Bool, _ body: @escaping (inout Clip) -> Void) -> (() -> Void)? {
            let missing = which.filter(lacking)
            return missing.isEmpty ? nil : each(missing, body)
        }
        /// Paste is offered for one clip that hasn't got the effect, or for several (all of them get it).
        func paste<V>(_ title: String, _ value: V?, _ which: [Clip], lacking: (Clip) -> Bool,
                      _ body: @escaping (inout Clip, V) -> Void) -> (String, () -> Void)? {
            guard let value, !which.isEmpty, several || which.contains(where: lacking) else { return nil }
            // The sections it brings, open and in view (Paste Grade: Color, Hue/Saturation and Levels).
            let section = String(title.dropFirst("Paste ".count))
            let opens = section == "Grade" ? ["Color", "Hue/Saturation", "Levels"] : [section]
            let apply = each(which) { body(&$0, value) }
            return (title, {
                opens.forEach(InspectorSectionState.open)
                apply()
                reveal = opens[0]
            })
        }
        let copiedGrade = model.copiedGrade.flatMap { $0.isEmpty ? nil : $0 }
        /// Added open (however it was left last time there was one), then scrolled to.
        func shown(_ title: String, _ f: (() -> Void)?) -> (() -> Void)? {
            f.map { f in {
                InspectorSectionState.open(title)
                f()
                reveal = title
            } }
        }
        return AddEffectButton(
            grade: shown("Color", add(footage, lacking: { $0.grade == nil }) { $0.grade = ColorGrade() }),
            hueSaturation: shown("Hue/Saturation", add(footage, lacking: { $0.hueSaturation == nil }) { $0.hueSaturation = HueSaturation() }.map { f in { hueRange = .master; f() } }),
            levels: shown("Levels", add(footage, lacking: { $0.levels == nil }) { $0.levels = LevelsAdjust() }),
            mask: shown("Mask", add(targets, lacking: { $0.mask == nil }) { $0.mask = ClipMask() }),
            greenScreen: shown("Green Screen", add(footage, lacking: { $0.greenScreen == nil }) { $0.greenScreen = ChromaKey() }),
            voiceIsolation: shown("Voice Isolation", add(voices, lacking: { $0.voiceIsolation == nil }) { $0.voiceIsolation = VoiceIsolation() }),
            stylize: shown("Stylize", add(targets, lacking: { $0.stylize == nil }) { $0.stylize = Stylize.starter }),
            vectorMask: shown("Vector Masks", add(targets, lacking: { ($0.vectorMasks ?? []).isEmpty }) { $0.vectorMasks = [VectorMask()] }),
            dropShadow: shown("Drop Shadow", add(targets, lacking: { $0.dropShadow == nil }) { $0.dropShadow = TextShadow() }),
            pastes: [paste("Paste Grade", copiedGrade, footage, lacking: { $0.grade == nil && $0.hueSaturation == nil && $0.levels == nil }) { c, v in
                         c.grade = v.color; c.hueSaturation = v.hueSaturation; c.levels = v.levels },
                     paste("Paste Hue/Saturation", model.sectionCopies["Hue/Saturation"]?.hueSaturation, footage,
                           lacking: { $0.hueSaturation == nil }) { c, v in c.hueSaturation = v },
                     paste("Paste Levels", model.sectionCopies["Levels"]?.levels, footage, lacking: { $0.levels == nil }) { c, v in c.levels = v },
                     paste("Paste Mask", model.sectionCopies["Mask"]?.mask, targets, lacking: { $0.mask == nil }) { c, v in c.mask = v },
                     paste("Paste Green Screen", model.sectionCopies["Green Screen"]?.greenScreen, footage,
                           lacking: { $0.greenScreen == nil }) { c, v in c.greenScreen = v },
                     paste("Paste Voice Isolation", model.sectionCopies["Voice Isolation"]?.voiceIsolation, voices,
                           lacking: { $0.voiceIsolation == nil }) { c, v in c.voiceIsolation = v }].compactMap { $0 })
    }

    /// The ramp button: on, a starter ramp (100%, easing into the speed in the middle of the clip,
    /// back to 100%; a dip to 50% if the speed is 100%); off, the ramp goes and the speed stays.
    private func toggleRamp(_ clip: Clip, ids: Set<UUID>) {
        let group = model.project.linked(ids)
        let sticky = model.sticky
        if clip.isRamped {
            model.mutate { p in p.retime(ids: group, sticky: sticky) { $0.ramp = nil } }
        } else {
            let mid = abs(clip.speed - 1) < 0.001 ? 0.5 : clip.speed
            // A new ramp always starts as In (easing into the speed); the graph switches it to In/Out.
            let points = (0.3, 0.6, 1.0, 1.0)
            model.mutate { p in p.setRamp(ids: group, speed: mid, points: points, start: 1, end: 1, sticky: sticky) }
        }
    }

    private func applySpeed(_ speed: Double, ids: Set<UUID>) {
        guard let origin = speedOrigin else {
            model.setSpeed(speed)
            return
        }
        // Always derive from the clips as they were when the drag began, so rounding never accumulates.
        model.live(autoCommit: false) { p in
            p.clips = origin
            p.setSpeed(ids: p.linked(ids), speed: speed, sticky: model.sticky)
        }
    }

    /// MOGA: los controles de una forma vectorial (bajo Fill, en la sección del sólido).
    @ViewBuilder private func shapeRows(_ c: Clip, _ sh: ShapeSpec) -> some View {
        let id = c.id
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout ShapeSpec) -> Void) -> Void = { body in
            liveEffect([id]) { clip in if var s = clip.shape { body(&s); clip.shape = s } }
        }
        titleRow("Shape", icon: sh.kind.symbol) {
            MenuField(label: sh.kind.label) {
                ForEach(ShapeSpec.Kind.allCases, id: \.self) { k in
                    Button((k == sh.kind ? "✓  " : "     ") + k.label) { effect(id) { $0.shape?.kind = k } }
                }
            }
            .frame(width: 150)
        }
        ParamRow(icon: .symbol("arrow.left.and.right"), label: "Width", value: sh.width * 100, range: 2...300, step: 1,
                 format: { "\(Int($0.rounded()))%" }, onEditing: done, onChange: { v in set { $0.width = (v / 100).clamped(to: ShapeSpec.sizeRange) } },
                 labelWidth: 66)
        ParamRow(icon: .symbol("arrow.up.and.down"), label: "Height", value: sh.height * 100, range: 2...300, step: 1,
                 format: { "\(Int($0.rounded()))%" }, onEditing: done, onChange: { v in set { $0.height = (v / 100).clamped(to: ShapeSpec.sizeRange) } },
                 labelWidth: 66)
        if sh.kind == .rectangle {
            ParamRow(icon: .symbol("square.dashed"), label: "Corners", value: sh.corner, range: 0...100, step: 1,
                     format: { "\(Int($0.rounded()))" }, onEditing: done, onChange: { v in set { $0.corner = v.rounded() } }, labelWidth: 66)
        }
        if sh.kind == .polygon || sh.kind == .star {
            ParamRow(icon: .symbol("star.leadinghalf.filled"), label: sh.kind == .star ? "Points" : "Sides", value: Double(sh.points), range: 3...12, step: 1,
                     format: { "\(Int($0.rounded()))" }, onEditing: done, onChange: { v in set { $0.points = Int(v.rounded()) } }, labelWidth: 66)
        }
        if sh.kind == .star {
            ParamRow(icon: .symbol("circle.circle"), label: "Inner", value: sh.inner, range: 10...90, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done, onChange: { v in set { $0.inner = v.rounded() } }, labelWidth: 66)
        }
        ParamRow(icon: .symbol("scribble.variable"), label: "Outline", value: sh.outline, range: 0...60, step: 1,
                 format: { "\(Int($0.rounded())) px" }, onEditing: done, onChange: { v in set { $0.outline = v.rounded() } }, labelWidth: 66)
        if sh.outline > 0 {
            HStack(spacing: 8) {
                RowIconView(icon: .symbol("paintbrush.pointed")).foregroundStyle(Theme.textDim).frame(width: 18)
                Text("Outline colour").font(.system(size: 11.5)).foregroundStyle(Theme.text)
                Spacer()
                ColorField(color: sh.outlineColor) { col in set { $0.outlineColor = col } }
            }
        }
    }

    /// MOGA: cambia una máscara vectorial (la número `index`) de cada clip elegido que tenga máscaras.
    private func vectorMaskEdit(_ ids: Set<UUID>, _ index: Int, live: Bool = true,
                                _ change: @escaping (inout VectorMask) -> Void) {
        let body: (inout Clip) -> Void = { clip in
            guard var list = clip.vectorMasks, index < list.count else { return }
            change(&list[index])
            clip.vectorMasks = list
        }
        if live { liveEffect(ids, body) } else { effect(ids, body) }
    }
    /// MOGA: las filas de una máscara vectorial: su forma, cómo se combina con las anteriores y sus medidas.
    @ViewBuilder private func vectorMaskRows(_ ids: Set<UUID>, _ index: Int, _ m: VectorMask, singleClip: Clip? = nil) -> some View {
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let t = model.playhead
        let vmFth = singleClip?.animValue("vmask.\(index).feather", base: m.feather, at: t) ?? m.feather
        let vmExp = singleClip?.animValue("vmask.\(index).expansion", base: m.expansion, at: t) ?? m.expansion
        let vmOp  = singleClip?.animValue("vmask.\(index).opacity", base: m.opacity, at: t) ?? m.opacity
        let vmOx  = singleClip?.animValue("vmask.\(index).offsetX", base: m.offsetX, at: t) ?? m.offsetX
        let vmOy  = singleClip?.animValue("vmask.\(index).offsetY", base: m.offsetY, at: t) ?? m.offsetY
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                MenuField(label: m.shape.label) {
                    ForEach(VectorMask.Shape.allCases, id: \.self) { k in
                        Button((k == m.shape ? "✓  " : "     ") + k.label) {
                            vectorMaskEdit(ids, index, live: false) { $0.shape = k; $0.regenerate() }
                        }
                    }
                }
                MenuField(label: m.mode.label) {
                    ForEach(VectorMask.Mode.allCases, id: \.self) { md in
                        Button((md == m.mode ? "✓  " : "     ") + md.label) {
                            vectorMaskEdit(ids, index, live: false) { $0.mode = md }
                        }
                    }
                }
                Button {
                    effect(ids) { clip in
                        guard var l = clip.vectorMasks, index < l.count else { return }
                        l.remove(at: index)
                        clip.vectorMasks = l.isEmpty ? nil : l
                    }
                } label: {
                    Image(systemName: "minus.circle").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textDim)
                .help("Remove this mask")
            }
            ParamRow(icon: .symbol("arrow.left.and.right"), label: "Width", value: m.width * 100, range: 2...300, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in vectorMaskEdit(ids, index) { $0.resize(width: (v / 100).clamped(to: 0.02...3), height: $0.height) } },
                     labelWidth: 66)
            ParamRow(icon: .symbol("arrow.up.and.down"), label: "Height", value: m.height * 100, range: 2...300, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in vectorMaskEdit(ids, index) { $0.resize(width: $0.width, height: (v / 100).clamped(to: 0.02...3)) } },
                     labelWidth: 66)
            if m.shape == .rectangle {
                ParamRow(icon: .symbol("square.dashed"), label: "Corners", value: m.corner * 100, range: 0...100, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in vectorMaskEdit(ids, index) { $0.corner = (v / 100).clamped(to: 0...1); $0.regenerate() } },
                         labelWidth: 66)
            }
            if m.shape == .star || m.shape == .polygon {
                ParamRow(icon: .symbol("star.leadinghalf.filled"), label: m.shape == .star ? "Points" : "Sides",
                         value: Double(m.points), range: 3...12, step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in vectorMaskEdit(ids, index) { $0.points = Int(v.rounded()); $0.regenerate() } },
                         labelWidth: 66)
            }
            if m.shape == .star {
                ParamRow(icon: .symbol("circle.circle"), label: "Inner", value: m.inner * 100, range: 10...90, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in vectorMaskEdit(ids, index) { $0.inner = (v / 100).clamped(to: 0...1); $0.regenerate() } },
                         labelWidth: 66)
            }
            ParamRow(icon: .symbol("aqi.medium"), label: "Feather", value: vmFth, range: 0...200, step: 1,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in
                         let r = v.rounded()
                         vectorMaskEdit(ids, index) { $0.feather = r }
                         if let sc = singleClip, sc.hasTrack("vmask.\(index).feather") {
                             model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).feather", r, at: t) } }
                         }
                     },
                     trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).feather", currentValue: vmFth) },
                     labelWidth: 66)
            ParamRow(icon: .symbol("arrow.up.left.and.arrow.down.right"), label: "Expansion", value: vmExp, range: -100...100, step: 1,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in
                         let r = v.rounded()
                         vectorMaskEdit(ids, index) { $0.expansion = r }
                         if let sc = singleClip, sc.hasTrack("vmask.\(index).expansion") {
                             model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).expansion", r, at: t) } }
                         }
                     },
                     trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).expansion", currentValue: vmExp) },
                     labelWidth: 66)
            ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Opacity", value: vmOp * 100, range: 0...100, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in
                         let r = (v / 100).clamped(to: 0...1)
                         vectorMaskEdit(ids, index) { $0.opacity = r }
                         if let sc = singleClip, sc.hasTrack("vmask.\(index).opacity") {
                             model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).opacity", r, at: t) } }
                         }
                     },
                     trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).opacity", currentValue: vmOp) },
                     labelWidth: 66)
            ParamRow(icon: .symbol("arrow.left.and.right"), label: "Offset X", value: vmOx * 100, range: -100...100, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in
                         let r = (v / 100).clamped(to: -2...2)
                         vectorMaskEdit(ids, index) { $0.offsetX = r }
                         if let sc = singleClip, sc.hasTrack("vmask.\(index).offsetX") {
                             model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).offsetX", r, at: t) } }
                         }
                     },
                     trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).offsetX", currentValue: vmOx) },
                     labelWidth: 66)
            ParamRow(icon: .symbol("arrow.up.and.down"), label: "Offset Y", value: vmOy * 100, range: -100...100, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in
                         let r = (v / 100).clamped(to: -2...2)
                         vectorMaskEdit(ids, index) { $0.offsetY = r }
                         if let sc = singleClip, sc.hasTrack("vmask.\(index).offsetY") {
                             model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).offsetY", r, at: t) } }
                         }
                     },
                     trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).offsetY", currentValue: vmOy) },
                     labelWidth: 66)
            titleRow("Path", icon: "point.topleft.down.to.point.bottomright.curvepath") {
                Segments(options: ["Open", "Closed"], selected: m.path.closed ? 1 : 0) { i in
                    vectorMaskEdit(ids, index, live: false) { $0.path.closed = i == 1 }
                }
                .frame(width: 120)
            }
            titleRow("Fill", icon: "drop.fill") {
                Segments(options: ["Off", "On"], selected: m.fillEnabled ? 1 : 0) { i in
                    vectorMaskEdit(ids, index, live: false) { $0.fillEnabled = i == 1 }
                }
                .frame(width: 120)
            }
            let vmSW = singleClip.map { $0.animValue("vmask.\(index).strokeWidth", base: m.strokeWidth, at: t) } ?? m.strokeWidth
            ParamRow(icon: .symbol("scribble.variable"), label: "Stroke", value: vmSW, range: 0...120, step: 1,
                     format: { $0 < 0.5 ? "Off" : "\(Int($0.rounded())) px" }, onEditing: done,
                     onChange: { v in
                         let r = v.clamped(to: 0...200)
                         vectorMaskEdit(ids, index) { $0.strokeWidth = r }
                         if let sc = singleClip, sc.hasTrack("vmask.\(index).strokeWidth") {
                             model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).strokeWidth", r, at: t) } }
                         }
                     },
                     trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).strokeWidth", currentValue: vmSW) },
                     labelWidth: 66)
            if m.strokeWidth > 0 || vmSW > 0 {
                // Paint Style (AE Generate > Stroke)
                let styleIdx = m.paintStyle.lowercased() == "onoriginal" ? 1 : (m.paintStyle.lowercased() == "ontransparent" ? 2 : 0)
                titleRow("Paint", icon: "paintbrush") {
                    Segments(options: ["Reveal", "Over", "Only"], selected: styleIdx) { i in
                        let st = i == 1 ? "onOriginal" : (i == 2 ? "onTransparent" : "reveal")
                        vectorMaskEdit(ids, index, live: false) { $0.paintStyle = st }
                    }
                    .frame(width: 156)
                }
                // Stroke Color (propio del trazo)
                titleRow("Stroke Color", icon: "paintpalette") {
                    HStack(spacing: 6) {
                        ColorPicker("", selection: Binding(
                            get: { (m.strokeColor ?? RGBA.white).color },
                            set: { c in vectorMaskEdit(ids, index, live: false) { $0.strokeColor = RGBA(c) } }
                        ), supportsOpacity: true)
                        .labelsHidden()
                        if m.strokeColor != nil {
                            Button("Clip") {
                                vectorMaskEdit(ids, index, live: false) { $0.strokeColor = nil }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.textDim)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.field))
                            .help("Inherit color from clip")
                        }
                    }
                }
                let vmSOp = singleClip.map { $0.animValue("vmask.\(index).strokeOpacity", base: m.strokeOpacity, at: t) } ?? m.strokeOpacity
                ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Stroke Op", value: vmSOp * 100, range: 0...100, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in
                             let r = (v / 100).clamped(to: 0...1)
                             vectorMaskEdit(ids, index) { $0.strokeOpacity = r }
                             if let sc = singleClip, sc.hasTrack("vmask.\(index).strokeOpacity") {
                                 model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).strokeOpacity", r, at: t) } }
                             }
                         },
                         trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).strokeOpacity", currentValue: vmSOp) },
                         labelWidth: 66)
                let capIdx = m.strokeCap == "butt" ? 1 : (m.strokeCap == "square" ? 2 : 0)
                titleRow("Line Cap", icon: "line.diagonal") {
                    Segments(options: ["Round", "Butt", "Square"], selected: capIdx) { i in
                        let cap = i == 1 ? "butt" : (i == 2 ? "square" : "round")
                        vectorMaskEdit(ids, index, live: false) { $0.strokeCap = cap }
                    }
                    .frame(width: 156)
                }
                let joinIdx = m.strokeJoin == "miter" ? 1 : (m.strokeJoin == "bevel" ? 2 : 0)
                titleRow("Line Join", icon: "chevron.up.chevron.down") {
                    Segments(options: ["Round", "Miter", "Bevel"], selected: joinIdx) { i in
                        let j = i == 1 ? "miter" : (i == 2 ? "bevel" : "round")
                        vectorMaskEdit(ids, index, live: false) { $0.strokeJoin = j }
                    }
                    .frame(width: 156)
                }
                ParamRow(icon: .symbol("aqi.medium"), label: "Hardness", value: m.brushHardness, range: 0...100, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in vectorMaskEdit(ids, index) { $0.brushHardness = v.clamped(to: 0...100) } },
                         labelWidth: 66)

                // Trim Paths (AE)
                let vmTS = singleClip.map { $0.animValue("vmask.\(index).trimStart", base: m.trimStart, at: t) } ?? m.trimStart
                ParamRow(icon: .symbol("scissors"), label: "Trim Start", value: vmTS, range: 0...100, step: 0.5,
                         format: { String(format: "%.1f%%", $0) }, onEditing: done,
                         onChange: { v in
                             let r = v.clamped(to: 0...100)
                             vectorMaskEdit(ids, index) { $0.trimStart = r }
                             if let sc = singleClip, sc.hasTrack("vmask.\(index).trimStart") {
                                 model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).trimStart", r, at: t) } }
                             }
                         },
                         trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).trimStart", currentValue: vmTS) },
                         labelWidth: 66)
                let vmTE = singleClip.map { $0.animValue("vmask.\(index).trimEnd", base: m.trimEnd, at: t) } ?? m.trimEnd
                ParamRow(icon: .symbol("scissors"), label: "Trim End", value: vmTE, range: 0...100, step: 0.5,
                         format: { String(format: "%.1f%%", $0) }, onEditing: done,
                         onChange: { v in
                             let r = v.clamped(to: 0...100)
                             vectorMaskEdit(ids, index) { $0.trimEnd = r }
                             if let sc = singleClip, sc.hasTrack("vmask.\(index).trimEnd") {
                                 model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).trimEnd", r, at: t) } }
                             }
                         },
                         trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).trimEnd", currentValue: vmTE) },
                         labelWidth: 66)
                let vmTO = singleClip.map { $0.animValue("vmask.\(index).trimOffset", base: m.trimOffset, at: t) } ?? m.trimOffset
                ParamRow(icon: .symbol("arrow.triangle.2.circlepath"), label: "Trim Off", value: vmTO, range: -360...360, step: 1,
                         format: { "\(Int($0.rounded()))°" }, onEditing: done,
                         onChange: { v in
                             vectorMaskEdit(ids, index) { $0.trimOffset = v }
                             if let sc = singleClip, sc.hasTrack("vmask.\(index).trimOffset") {
                                 model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).trimOffset", v, at: t) } }
                             }
                         },
                         trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).trimOffset", currentValue: vmTO) },
                         labelWidth: 66)

                // Dashes (AE)
                ParamRow(icon: .symbol("line.3.horizontal.decrease"), label: "Dash", value: m.dashLength, range: 0...120, step: 1,
                         format: { $0 < 0.5 ? "Solid" : "\(Int($0.rounded())) px" }, onEditing: done,
                         onChange: { v in vectorMaskEdit(ids, index) { $0.dashLength = v.clamped(to: 0...200) } },
                         labelWidth: 66)
                if m.dashLength > 0.25 {
                    ParamRow(icon: .symbol("space"), label: "Dash Gap", value: m.dashGap, range: 0...120, step: 1,
                             format: { $0 < 0.5 ? "Auto" : "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in vectorMaskEdit(ids, index) { $0.dashGap = v.clamped(to: 0...200) } },
                             labelWidth: 66)
                    let vmDO = singleClip.map { $0.animValue("vmask.\(index).dashOffset", base: m.dashOffset, at: t) } ?? m.dashOffset
                    ParamRow(icon: .symbol("arrow.left.and.right"), label: "Dash Off", value: vmDO, range: -400...400, step: 1,
                             format: { "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in
                                 vectorMaskEdit(ids, index) { $0.dashOffset = v }
                                 if let sc = singleClip, sc.hasTrack("vmask.\(index).dashOffset") {
                                     model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).dashOffset", v, at: t) } }
                                 }
                             },
                             trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).dashOffset", currentValue: vmDO) },
                             labelWidth: 66)
                }

                // Taper (AE)
                ParamRow(icon: .symbol("triangle"), label: "Taper St", value: m.taperStartLength, range: 0...100, step: 1,
                         format: { $0 < 0.5 ? "Off" : "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in vectorMaskEdit(ids, index) { $0.taperStartLength = v.clamped(to: 0...100) } },
                         labelWidth: 66)
                ParamRow(icon: .symbol("triangle"), label: "Taper End", value: m.taperEndLength, range: 0...100, step: 1,
                         format: { $0 < 0.5 ? "Off" : "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in vectorMaskEdit(ids, index) { $0.taperEndLength = v.clamped(to: 0...100) } },
                         labelWidth: 66)

                // Wave (AE)
                ParamRow(icon: .symbol("waveform.path"), label: "Wave", value: m.waveAmount, range: 0...100, step: 1,
                         format: { $0 < 0.5 ? "Off" : "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in vectorMaskEdit(ids, index) { $0.waveAmount = v.clamped(to: 0...100) } },
                         labelWidth: 66)
                if m.waveAmount > 0.5 {
                    ParamRow(icon: .symbol("ruler"), label: "Wave Len", value: m.waveLength, range: 6...240, step: 1,
                             format: { "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in vectorMaskEdit(ids, index) { $0.waveLength = v.clamped(to: 4...300) } },
                             labelWidth: 66)
                    let vmWP = singleClip.map { $0.animValue("vmask.\(index).wavePhase", base: m.wavePhase, at: t) } ?? m.wavePhase
                    ParamRow(icon: .symbol("dial.low"), label: "Wave Ph", value: vmWP, range: -360...360, step: 1,
                             format: { "\(Int($0.rounded()))°" }, onEditing: done,
                             onChange: { v in
                                 vectorMaskEdit(ids, index) { $0.wavePhase = v }
                                 if let sc = singleClip, sc.hasTrack("vmask.\(index).wavePhase") {
                                     model.live(autoCommit: false) { p in if let i = p.index(of: sc.id) { p.clips[i].setKey("vmask.\(index).wavePhase", v, at: t) } }
                                 }
                             },
                             trailing: singleClip.map { animKeyDiamond(for: $0, key: "vmask.\(index).wavePhase", currentValue: vmWP) },
                             labelWidth: 66)
                }
            }
            titleRow("Follows the tracker", icon: "viewfinder") {
                Segments(options: ["Off", "On"], selected: m.followsTrack ? 1 : 0) { i in
                    vectorMaskEdit(ids, index, live: false) { $0.followsTrack = i == 1 }
                }
                .frame(width: 120)
            }
            titleRow("Invert", icon: "arrow.uturn.backward") {
                Segments(options: ["Off", "On"], selected: m.inverted ? 1 : 0) { i in
                    vectorMaskEdit(ids, index, live: false) { $0.inverted = i == 1 }
                }
                .frame(width: 120)
            }
        }
    }
    /// MOGA: modo de fusión del clip con lo que hay debajo.
    /// MOGA: el menú de "Attach to…": los clips sobre los que se puede pegar el movimiento medido.
    private func attachMenu(_ id: UUID, _ others: [Clip]) -> some View {
        Menu {
            if others.isEmpty { Text("No other clip over this stretch") }
            ForEach(others) { o in
                Button(model.project.name(of: o)) { trackNote = model.applyTrack(from: id, to: [o.id], stabilize: false) }
            }
        } label: { TrackButtonLabel(title: "Attach to…", primary: false) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    /// MOGA: dos cosas distintas con el mismo nombre: seguir un punto en el visor, o medir el movimiento de la
    /// cámara en todo el cuadro. Cada una tiene su botón, su estado y su "Stabilize"/"Attach to…".
    @ViewBuilder private func trackSection(_ c: Clip) -> some View {
        let id = c.id
        let t = c.track
        let others = model.project.clips.filter { $0.id != id && $0.kind != .audio && $0.start < c.end && $0.end > c.start }
        InspectorSection("Track", menu: SectionMenu(reset: t == nil ? nil : { model.removeTracking(id) }, resettable: true),
                         // MOGA: abierta de entrada: si el seguimiento no se ve, no se sabe que existe.
                         collapsedByDefault: false, marked: t?.isTracked == true) {
            Group {
                // El seguimiento de un punto.
                if t?.planar != true {
                    if let t {
                        ParamRow(icon: .symbol("viewfinder"), label: "Size", value: t.size * 100, range: TrackData.sizeRange.lowerBound * 100...TrackData.sizeRange.upperBound * 100, step: 1,
                                 format: { "\(Int($0.rounded()))%" },
                                 onEditing: { if !$0 { model.commitLive() } },
                                 onChange: { v in model.setTrackTarget(id, final: false) { $0.size = (v / 100).clamped(to: TrackData.sizeRange) } }, labelWidth: 66)
                        Text(String(format: "Target at %.0f%%, %.0f%%, placed at %.1f s. Drag the ring in the viewer to move it.", t.x * 100, t.y * 100, t.anchor))
                            .font(.system(size: 10)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 6) {
                        if t == nil {
                            TrackButton(title: "Set target at playhead", primary: true) {
                                model.setTrackTarget(id, anchorAtPlayhead: true) { _ in }
                                trackNote = nil
                            }
                        } else {
                            TrackButton(title: trackProgress.map { "Tracking \(Int($0 * 100))%" } ?? "Track again", primary: true) {
                                guard trackProgress == nil else { return }
                                trackProgress = 0
                                trackNote = nil
                                Task {
                                    let note = await model.runTrack(id) { v in Task { @MainActor in trackProgress = v } }
                                    trackProgress = nil
                                    trackNote = note
                                }
                            }
                        }
                        if let t, t.isTracked {
                            TrackButton(title: "Stabilize", primary: false) { trackNote = model.applyTrack(from: id, to: [id], stabilize: true) }
                            attachMenu(id, others)
                        }
                    }
                }
                // El análisis de la cámara (el estabilizador planar).
                if t?.planar == true {
                    Text("Camera motion measured over the whole picture: position, rotation and scale.")
                        .font(.system(size: 10)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    TrackButton(title: planarProgress.map { "Analyzing \(Int($0 * 100))%" } ?? (t?.planar == true ? "Analyze camera again" : "Analyze camera"), primary: false) {
                        guard planarProgress == nil else { return }
                        planarProgress = 0
                        trackNote = nil
                        Task {
                            let note = await model.runPlanarTrack(id) { v in Task { @MainActor in planarProgress = v } }
                            planarProgress = nil
                            trackNote = note
                        }
                    }
                    if let t, t.planar, t.isTracked {
                        TrackButton(title: "Stabilize", primary: false) { trackNote = model.applyTrack(from: id, to: [id], stabilize: true) }
                        attachMenu(id, others)
                    }
                }
                if let n = trackNote, t != nil {
                    Text(n).font(.system(size: 10)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// MOGA: el 3D de la capa: su profundidad y sus giros. Se ve en perspectiva con la cámara de la secuencia.
    /// MOGA: el interruptor de desenfoque de movimiento de las capas elegidas.
    @ViewBuilder private func motionBlurSection(_ clips: [Clip]) -> some View {
        let capable = clips.filter(\.canMotionBlur)
        if !capable.isEmpty {
            let on = capable.allSatisfy { $0.motionBlur == true }
            let master = model.project.motionBlur?.enabled == true
            InspectorSection("Motion blur", collapsedByDefault: true, marked: capable.contains { $0.motionBlur == true }) {
                titleRow("Blur its movement", icon: "wind") {
                    Toggle("", isOn: Binding(get: { on }, set: { v in
                        model.mutate { $0.setMotionBlur(v, clips: Set(capable.map(\.id))) }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                if on && !master {
                    Text("Off for the whole composition: turn it on in the sequence settings.")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// MOGA: los ajustes de la composición (como Composition Settings → Advanced en After Effects).
    @ViewBuilder private func motionBlurSettingsSection() -> some View {
        let mb = model.project.motionBlur ?? MotionBlur(enabled: false)
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let live: (@escaping (inout MotionBlur) -> Void) -> Void = { body in
            model.live { p in
                var m = p.motionBlur ?? MotionBlur(enabled: false)
                body(&m)
                p.motionBlur = m
            }
        }
        InspectorSection("Motion blur", collapsedByDefault: true, marked: mb.enabled) {
            titleRow("Enable", icon: "wind") {
                Toggle("", isOn: Binding(get: { mb.enabled }, set: { v in
                    model.mutate { p in
                        var m = p.motionBlur ?? MotionBlur(enabled: false)
                        m.enabled = v
                        p.motionBlur = m
                    }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            if mb.enabled {
                ParamRow(icon: .symbol("camera.aperture"), label: "Angle", value: mb.shutterAngle,
                         range: MotionBlur.angleRange, step: 1, format: { "\(Int($0.rounded()))°" }, onEditing: done,
                         onChange: { v in live { $0.shutterAngle = v.rounded() } }, labelWidth: 66)
                ParamRow(icon: .symbol("timer"), label: "Phase", value: mb.shutterPhase,
                         range: MotionBlur.phaseRange, step: 1, format: { "\(Int($0.rounded()))°" }, onEditing: done,
                         onChange: { v in live { $0.shutterPhase = v.rounded() } }, labelWidth: 66)
                ParamRow(icon: .symbol("square.stack.3d.down.right"), label: "Samples", value: Double(mb.samples),
                         range: Double(MotionBlur.sampleRange.lowerBound)...Double(MotionBlur.sampleRange.upperBound), step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in live { $0.samples = Int(v.rounded()) } }, labelWidth: 66)
            }
        }
    }

    @ViewBuilder private func layer3DSection(_ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let l3 = clips.first?.layer3D ?? Layer3D()
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let camOn = model.project.camera3D?.enabled == true || model.project.clips.contains { $0.kind == .camera && $0.camera3D?.enabled == true }
        InspectorSection("3D", menu: sectionMenu("3D", source: clips.count == 1 ? clips[0] : nil, targets: clips,
                                                 apply: { $0.layer3D = $1.layer3D },
                                                 resettable: true,
                                                 reset: l3.isNeutral ? nil : { effect(ids) { $0.layer3D = nil } },
                                                 remove: { effect(ids) { $0.layer3D = nil } }),
                           collapsedByDefault: true, marked: l3.is3D) {
            titleRow("In 3D space", icon: "cube.transparent") {
                Toggle("", isOn: Binding(get: { l3.is3D }, set: { on in
                    effect(ids) { clip in
                        var l = clip.layer3D ?? Layer3D()
                        l.is3D = on
                        clip.layer3D = l
                    }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            if l3.is3D {
                let t = model.playhead
                let single = clips.count == 1 ? clips[0] : nil
                let vPosZ = single?.animValue(AnimProp.posZ.rawValue, base: l3.posZ, at: t) ?? l3.posZ
                let vRotX = single?.animValue(AnimProp.rotX.rawValue, base: l3.rotX, at: t) ?? l3.rotX
                let vRotY = single?.animValue(AnimProp.rotY.rawValue, base: l3.rotY, at: t) ?? l3.rotY
                let vExt  = single?.animValue("3d.extrusion", base: l3.effectiveExtrusionDepth, at: t) ?? l3.effectiveExtrusionDepth
                let vAmb  = single?.animValue("3d.ambient", base: l3.effectiveMatAmbient, at: t) ?? l3.effectiveMatAmbient
                let vDiff = single?.animValue("3d.diffuse", base: l3.effectiveMatDiffuse, at: t) ?? l3.effectiveMatDiffuse
                let vSpec = single?.animValue("3d.specular", base: l3.effectiveMatSpecular, at: t) ?? l3.effectiveMatSpecular
                let vShin = single?.animValue("3d.shininess", base: l3.effectiveMatShininess, at: t) ?? l3.effectiveMatShininess
                ParamRow(icon: .symbol("arrow.up.and.down.backward"), label: "Depth", value: vPosZ,
                         range: -4000...4000, step: 1, format: { "\(Int($0.rounded())) px" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.layer3D?.posZ = r; syncAnimKey(&$0, key: AnimProp.posZ.rawValue, value: r) } },
                         trailing: animDiamondOrNil(for: clips, key: AnimProp.posZ.rawValue, currentValue: vPosZ), labelWidth: 66)
                ParamRow(icon: .symbol("arrow.trianglehead.clockwise.rotate.90"), label: "Tilt", value: vRotX,
                         range: -180...180, step: 1, format: { "\(Int($0.rounded()))°" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.layer3D?.rotX = r; syncAnimKey(&$0, key: AnimProp.rotX.rawValue, value: r) } },
                         trailing: animDiamondOrNil(for: clips, key: AnimProp.rotX.rawValue, currentValue: vRotX), labelWidth: 66)
                ParamRow(icon: .symbol("arrow.trianglehead.counterclockwise.rotate.90"), label: "Turn", value: vRotY,
                         range: -180...180, step: 1, format: { "\(Int($0.rounded()))°" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.layer3D?.rotY = r; syncAnimKey(&$0, key: AnimProp.rotY.rawValue, value: r) } },
                         trailing: animDiamondOrNil(for: clips, key: AnimProp.rotY.rawValue, currentValue: vRotY), labelWidth: 66)
                // MOGA: el padre de la capa. Sólo tiene sentido en una capa.
                if clips.count == 1, let c = clips.first { parentRow(c) }
                // MOGA: Material Options (After Effects)
                Divider().opacity(0.25).padding(.vertical, 2)
                if clips.count == 1, clips[0].kind == .text || clips[0].kind == .image || clips[0].shape != nil {
                    ParamRow(icon: .symbol("cube.fill"), label: "3D Extrude", value: vExt,
                             range: 0...160, step: 1, format: { "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); liveEffect(ids) { $0.layer3D?.extrusionDepth = r; syncAnimKey(&$0, key: "3d.extrusion", value: r) } },
                             trailing: animDiamondOrNil(for: clips, key: "3d.extrusion", currentValue: vExt), labelWidth: 66)
                }
                titleRow("Casts Shadows", icon: "shadow") {
                    Toggle("", isOn: Binding(get: { l3.effectiveCastsShadows }, set: { on in
                        effect(ids) { clip in
                            var l = clip.layer3D ?? Layer3D(is3D: true)
                            l.castsShadows = on
                            clip.layer3D = l
                        }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                titleRow("Accepts Lights", icon: "sun.max") {
                    Toggle("", isOn: Binding(get: { l3.effectiveAcceptsLights }, set: { on in
                        effect(ids) { clip in
                            var l = clip.layer3D ?? Layer3D(is3D: true)
                            l.acceptsLights = on
                            clip.layer3D = l
                        }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                if l3.effectiveAcceptsLights {
                    ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Ambient", value: vAmb * 100,
                             range: 0...200, step: 1, format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in let r = v / 100; liveEffect(ids) { $0.layer3D?.matAmbient = r; syncAnimKey(&$0, key: "3d.ambient", value: r) } },
                             trailing: animDiamondOrNil(for: clips, key: "3d.ambient", currentValue: vAmb), labelWidth: 66)
                    ParamRow(icon: .symbol("light.max"), label: "Diffuse", value: vDiff * 100,
                             range: 0...200, step: 1, format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in let r = v / 100; liveEffect(ids) { $0.layer3D?.matDiffuse = r; syncAnimKey(&$0, key: "3d.diffuse", value: r) } },
                             trailing: animDiamondOrNil(for: clips, key: "3d.diffuse", currentValue: vDiff), labelWidth: 66)
                    ParamRow(icon: .symbol("star"), label: "Specular", value: vSpec * 100,
                             range: 0...200, step: 1, format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in let r = v / 100; liveEffect(ids) { $0.layer3D?.matSpecular = r; syncAnimKey(&$0, key: "3d.specular", value: r) } },
                             trailing: animDiamondOrNil(for: clips, key: "3d.specular", currentValue: vSpec), labelWidth: 66)
                    ParamRow(icon: .symbol("sparkles"), label: "Shininess", value: vShin * 100,
                             range: 10...300, step: 1, format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in let r = v / 100; liveEffect(ids) { $0.layer3D?.matShininess = r; syncAnimKey(&$0, key: "3d.shininess", value: r) } },
                             trailing: animDiamondOrNil(for: clips, key: "3d.shininess", currentValue: vShin), labelWidth: 66)
                    // MOGA PBR: either one turns titles, shapes, logos and primitives into reflective surfaces.
                    let vMetal = single?.animValue("3d.metal", base: l3.effectiveMetal, at: t) ?? l3.effectiveMetal
                    let vRough = single?.animValue("3d.rough", base: l3.effectiveRough, at: t) ?? l3.effectiveRough
                    ParamRow(icon: .symbol("circle.hexagongrid.fill"), label: "Metalness", value: vMetal * 100,
                             range: 0...100, step: 1, format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in let r = v / 100; liveEffect(ids) { $0.layer3D?.matMetal = r; syncAnimKey(&$0, key: "3d.metal", value: r) } },
                             trailing: animDiamondOrNil(for: clips, key: "3d.metal", currentValue: vMetal), labelWidth: 66)
                    ParamRow(icon: .symbol("circle.dotted"), label: "Roughness", value: vRough * 100,
                             range: 2...100, step: 1, format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in let r = v / 100; liveEffect(ids) { $0.layer3D?.matRough = r; syncAnimKey(&$0, key: "3d.rough", value: r) } },
                             trailing: animDiamondOrNil(for: clips, key: "3d.rough", currentValue: vRough), labelWidth: 66)
                }
                if !camOn {
                    Text("Turn the camera on in the sequence settings to see it in perspective.")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// MOGA: el padre de la capa (la columna "Parent" de After Effects). La capa hereda su
    /// transformación —dónde está, cómo se escala, cómo gira y a qué profundidad está— medida en el
    /// espacio del padre. El padre va en una pista de detrás: si fuese delante, taparía al hijo.
    @ViewBuilder private func parentRow(_ c: Clip) -> some View {
        let candidatos = parentCandidates(c)
        let elegido = c.layer3D?.parentID.flatMap { model.project.clip($0) }
        titleRow("Parent", icon: "link") {
            Menu {
                Button("None") { setParent(c.id, nil) }
                ForEach(candidatos) { o in
                    Button(model.project.name(of: o)) { setParent(c.id, o.id) }
                }
            } label: {
                Text(elegido.map { model.project.name(of: $0) } ?? "None")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    /// Las capas que pueden ser padre de esta: las de las pistas de detrás, que se dibujan antes
    /// y por tanto quedan detrás del hijo (V1 es la pista de atrás; V2 y las de arriba, delante).
    private func parentCandidates(_ c: Clip) -> [Clip] {
        let p = model.project
        guard let mia = p.videoTracks.firstIndex(where: { $0.id == c.trackID }) else { return [] }
        var out: [Clip] = []
        for (i, t) in p.videoTracks.enumerated() where i < mia {
            for otro in p.clips where otro.trackID == t.id && otro.kind != .audio {
                out.append(otro)
            }
        }
        return out
    }

    /// Emparentar una capa (o dejarla sin padre). Una capa con padre vive en el espacio 3D.
    /// MOGA: el mate de seguimiento (como en After Effects): otro clip, en una pista de detrás, decide
    /// qué parte de esta se ve con su alfa o su luminancia.
    @ViewBuilder private func matteSection(_ clips: [Clip]) -> some View {
        let c = clips.first
        let marcada = clips.contains { $0.matteClipID != nil }
        InspectorSection("Matte", collapsedByDefault: true, marked: marcada) {
            if let c {
                let candidatos = matteCandidates(c)
                let elegido = c.matteClipID.flatMap { model.project.clip($0) }
                titleRow("Matte", icon: "square.on.square.dashed") {
                    Menu {
                        Button("None") { setMatte(c.id, nil, nil) }
                        ForEach(candidatos) { o in
                            Button(model.project.name(of: o)) { setMatte(c.id, o.id, c.matteMode ?? .alpha) }
                        }
                    } label: {
                        Text(elegido.map { model.project.name(of: $0) } ?? "None")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                if c.matteClipID != nil {
                    // MOGA: el mate puede recortar por su alfa o por su luminancia (y al reves).
                    HStack {
                        Text("By")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textFaint)
                        Picker("", selection: Binding(get: { c.matteMode ?? .alpha },
                                                     set: { m in setMatte(c.id, c.matteClipID, m) })) {
                            ForEach(MatteMode.allCases.filter { $0 != .none }, id: \.self) { m in
                                Text(m.label).tag(m)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).controlSize(.mini)
                    }
                }
            }
        }
    }

    /// MOGA: los clips que pueden ser mate de este: los de las pistas de detrás (V1 es la de atrás;
    /// V2 y las de arriba, delante), que se dibujan antes y por tanto quedan detrás.
    private func matteCandidates(_ c: Clip) -> [Clip] {
        let p = model.project
        guard let mia = p.videoTracks.firstIndex(where: { $0.id == c.trackID }) else { return [] }
        var out: [Clip] = []
        for (i, t) in p.videoTracks.enumerated() where i < mia {
            for otro in p.clips where otro.trackID == t.id && otro.kind != .audio && otro.kind != .text {
                out.append(otro)
            }
        }
        return out
    }

    private func setMatte(_ id: UUID, _ mate: UUID?, _ modo: MatteMode?) {
        model.mutate { q in
            guard let i = q.index(of: id) else { return }
            q.clips[i].matteClipID = mate
            q.clips[i].matteMode = mate == nil ? nil : (modo ?? .alpha)
        }
    }

    private func setParent(_ id: UUID, _ padre: UUID?) {
        model.mutate { q in
            guard let i = q.index(of: id) else { return }
            var l = q.clips[i].layer3D ?? Layer3D()
            l.parentID = padre
            if padre != nil { l.is3D = true }
            q.clips[i].layer3D = l
        }
    }

    @ViewBuilder private func blendSection(_ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let mode = clips[0].blend ?? .normal
        InspectorSection("Blend", menu: SectionMenu(reset: mode == .normal ? nil : { effect(ids) { $0.blend = nil } }, resettable: true),
                         collapsedByDefault: mode == .normal, marked: mode != .normal) {
            titleRow("Mode", icon: "square.on.square.intersection.dashed") {
                MenuField(label: mode.label) {
                    ForEach(BlendMode.groups.indices, id: \.self) { g in
                        if g > 0 { Divider() }
                        ForEach(BlendMode.groups[g], id: \.self) { m in
                            Button((m == mode ? "✓  " : "     ") + m.label) { effect(ids) { $0.blend = m == .normal ? nil : m } }
                        }
                    }
                }
                .frame(width: 150)
            }
            Text("How this clip mixes with the tracks below it. It shows when something is underneath.")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// MOGA: Keyframes. Posición, escala, giro y opacidad animables: cada fila tiene su rombo (clave en el cabezal),
    /// flechas a la clave anterior y siguiente, y un menú (clic derecho) con la curva del tramo y quitar la animación.
    /// Propiedades que ya tienen su rombo (con flechas y curva) en las filas de Transform.
    private static let transformKeyProps: Set<AnimProp> = [.x, .y, .scale, .rotation, .opacity]

    @ViewBuilder private func keyframeSection(_ c: Clip, excluding hidden: Set<AnimProp> = []) -> some View {
        let id = c.id
        let props = AnimProp.allCases.filter { !hidden.contains($0) }
        InspectorSection("Keyframes", menu: SectionMenu(reset: c.anim == nil ? nil : {
            model.mutate { p in if let i = p.index(of: id) { p.clips[i].anim = nil } }
        }, resettable: true), collapsedByDefault: c.anim == nil, marked: c.anim != nil) {
            Group {
                ForEach(props, id: \.self) { p in
                    AnimatedParamRow(model: model, clipID: id, key: p.rawValue, icon: p.symbol, label: p.label,
                                     k: p.shown.k, suffix: p.shown.suffix, range: p.range, labelWidth: 66,
                                     base: { clip in clip.baseValue(p, at: model.playhead) }, staticChange: nil)
                }
                Text(hidden.isEmpty
                     ? "Move a value or press the diamond to set a keyframe at the playhead. Position and Scale keys take over from Transform and Zoom."
                     : "Position, scale, rotation and opacity are keyframed with the diamonds in Transform.")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func transformSection(_ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let tf = clips[0].transform ?? ClipTransform()
        let w = Double(model.project.width), h = Double(model.project.height)
        let live: (@escaping (inout ClipTransform) -> Void) -> Void = { body in
            model.live(autoCommit: false) { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) {
                    var t = p.clips[i].transform ?? ClipTransform()
                    body(&t)
                    p.clips[i].transform = t.isIdentity ? nil : t
                }
            }
        }
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        InspectorSection("Transform", menu: sectionMenu("Transform", source: clips.count == 1 ? clips[0] : nil, targets: clips,
                                                         apply: { $0.transform = $1.transform }, resettable: true,
                                                         reset: tf.isIdentity ? nil : {
            model.mutate { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].transform = nil }
            }
        }), collapsedByDefault: false, marked: !tf.isIdentity) {
            alignBar(for: clips.map(\.id))
            let tPlay = model.playhead
            let singleTf = clips.count == 1 ? clips[0] : nil
            let curScale = singleTf?.animValue(AnimProp.scale.rawValue, base: tf.scale, at: tPlay) ?? tf.scale
            ParamRow(icon: .symbol("arrow.up.left.and.arrow.down.right"), label: "Scale", value: curScale * 100,
                     // Whole numbers, so it fits beside the zoom button (a typed 128.4 is kept, shown as 128%).
                     range: 5...1000, logarithmic: true, step: 1, format: { "\(Int($0.rounded()))%" },
                     onEditing: { began in
                         // Zooming: show the zoomed-in framing while its scale is set.
                         if began, clips.count == 1 { model.showZoomed(clips[0].id) }
                         done(began)
                     },
                     onChange: { v in
                         let sc = ((v * 10).rounded() / 1000).clamped(to: ClipTransform.scaleRange)
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 var t = p.clips[i].transform ?? ClipTransform()
                                 t.scale = sc
                                 t.clampOffsets()
                                 p.clips[i].transform = t.isIdentity ? nil : t
                                 syncAnimKey(&p.clips[i], key: AnimProp.scale.rawValue, value: sc)
                             }
                         }
                     },
                     trailing: animDiamondOrNil(for: clips, key: AnimProp.scale.rawValue, currentValue: curScale),
                     inside: AnyView(RampButton(on: clips.allSatisfy { $0.transform?.zoom != nil },
                                                help: clips.allSatisfy({ $0.transform?.zoom != nil }) ? "Remove the zoom"
                                                    : "Zoom: move between the full frame and this scale over the clip") {
                         model.toggleZoom(clips.map(\.id))
                     }))
            // The first zooming clip's graph; with several picked, a change goes to each of them at the same points in
            // its own length.
            if let c = clips.first(where: { $0.transform?.zoom != nil }), let zoom = c.transform?.zoom {
                let zoomIDs = Set(clips.filter { $0.transform?.zoom != nil }.map(\.id))
                let apply: (ZoomMove, Double?, inout Project) -> Void = { z, scale, p in
                    for i in p.clips.indices where zoomIDs.contains(p.clips[i].id) {
                        var t = p.clips[i].transform ?? ClipTransform()
                        t.zoom = z.scaled(from: c.duration, to: p.clips[i].duration)
                        if let scale { t.scale = scale; t.clampOffsets() }
                        p.clips[i].transform = t
                    }
                }
                ZoomGraph(clip: c, zoom: zoom, scale: c.transform?.scale ?? tf.scale, fps: model.project.fps, onEditing: { began in
                    model.showPlayheadTime = began
                    if !began {
                        model.commitLive()
                        if let back = zoomPlayhead { zoomPlayhead = nil; model.endPreview(returningTo: back) }
                        else if !model.isPlaying { model.endPreview(returningTo: model.playhead) }
                    }
                }, onChange: { z, scale, focus in
                    model.live(autoCommit: false) { p in apply(z, scale, &p) }
                    // The playhead and viewer follow the dot being dragged (never while playing), showing the
                    // new curve there without competing AVPlayer seeks or mid-drag settle flips.
                    if let focus, !model.isPlaying {
                        if zoomPlayhead == nil { zoomPlayhead = model.playhead }
                        model.previewAt(c.start + focus)
                    }
                }, onSet: { z in
                    model.mutate { p in apply(z, nil, &p) }
                })
                // Each clip starts its graph at its own height.
                .id(c.id)
                .transition(.opacity)
            }
            ParamRow(icon: .symbol("scope"), label: "Anchor X", value: tf.pivotX * w, range: -w...w, step: 1, format: { "\(Int($0.rounded()))" },
                     onEditing: done, onChange: { v in live { $0.anchorX = v == 0 ? nil : (v.rounded() / w) } })
            ParamRow(icon: .symbol("scope"), label: "Anchor Y", value: tf.pivotY * h, range: -h...h, step: 1, format: { "\(Int($0.rounded()))" },
                     onEditing: done, onChange: { v in live { $0.anchorY = v == 0 ? nil : (v.rounded() / h) } })
            let xOn = clips.allSatisfy { $0.transform?.xMove != nil }
            let yOn = clips.allSatisfy { $0.transform?.yMove != nil }
            let sign: Double = tf.fills ? -1 : 1
            let reach = tf.axisReach
            let at = tf.zoomedOffset
            let curX = singleTf?.animValue(AnimProp.x.rawValue, base: at.x, at: tPlay) ?? at.x
            ParamRow(icon: .symbol("arrow.left.and.right"), label: "X", value: sign * curX * w,
                     range: -reach * w...max(reach * w, 0.001), step: 1, format: { "\(Int($0.rounded()))" },
                     onEditing: { began in
                         if began, clips.count == 1 { model.showAxisTarget(clips[0].id, axis: .x) }
                         done(began)
                     },
                     onChange: { v in
                         let raw = sign * (v.rounded() / w)
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 var t = p.clips[i].transform ?? ClipTransform()
                                 let clamped = t.clampedAxis(raw)
                                 t.x = clamped
                                 p.clips[i].transform = t.isIdentity ? nil : t
                                 syncAnimKey(&p.clips[i], key: AnimProp.x.rawValue, value: raw)
                             }
                         }
                     },
                     trailing: animDiamondOrNil(for: clips, key: AnimProp.x.rawValue, currentValue: curX),
                     inside: AnyView(RampButton(on: xOn,
                                                help: xOn ? "Remove the X animation"
                                                    : "Animate X: pan across the frame over the clip") {
                         model.toggleAxisMove(.x, clips.map(\.id))
                     }))
            if let c = clips.first(where: { $0.transform?.xMove != nil }), let xMove = c.transform?.xMove {
                let ctf = c.transform ?? tf
                let xIDs = Set(clips.filter { $0.transform?.xMove != nil }.map(\.id))
                let applyX: (AxisMove, Double?, inout Project) -> Void = { m, target, p in
                    for i in p.clips.indices where xIDs.contains(p.clips[i].id) {
                        var t = p.clips[i].transform ?? ClipTransform()
                        var scaled = m.scaled(from: c.duration, to: p.clips[i].duration)
                        scaled.from = t.clampedAxis(scaled.from)
                        t.xMove = scaled
                        if let target { t.x = t.clampedAxis(target) }
                        p.clips[i].transform = t
                    }
                }
                AxisGraph(clip: c, move: xMove, target: ctf.zoomedOffset.x, reach: ctf.axisReach,
                          dimension: w, sign: ctf.fills ? -1 : 1, fps: model.project.fps,
                          onEditing: { began in
                              model.showPlayheadTime = began
                              if !began {
                                  model.commitLive()
                                  if let back = zoomPlayhead { zoomPlayhead = nil; model.endPreview(returningTo: back) }
                                  else if !model.isPlaying { model.endPreview(returningTo: model.playhead) }
                              }
                          },
                          onChange: { m, target, focus in
                              model.live(autoCommit: false) { p in applyX(m, target, &p) }
                              if let focus, !model.isPlaying {
                                  if zoomPlayhead == nil { zoomPlayhead = model.playhead }
                                  model.previewAt(c.start + focus)
                              }
                          },
                          onSet: { m in
                              model.mutate { p in applyX(m, nil, &p) }
                          })
                .id("\(c.id)-x")
                .transition(.opacity)
            }
            let curY = singleTf?.animValue(AnimProp.y.rawValue, base: at.y, at: tPlay) ?? at.y
            ParamRow(icon: .symbol("arrow.up.and.down"), label: "Y", value: sign * curY * h,
                     range: -reach * h...max(reach * h, 0.001), step: 1, format: { "\(Int($0.rounded()))" },
                     onEditing: { began in
                         if began, clips.count == 1 { model.showAxisTarget(clips[0].id, axis: .y) }
                         done(began)
                     },
                     onChange: { v in
                         let raw = sign * (v.rounded() / h)
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 var t = p.clips[i].transform ?? ClipTransform()
                                 let clamped = t.clampedAxis(raw)
                                 t.y = clamped
                                 p.clips[i].transform = t.isIdentity ? nil : t
                                 syncAnimKey(&p.clips[i], key: AnimProp.y.rawValue, value: raw)
                             }
                         }
                     },
                     trailing: animDiamondOrNil(for: clips, key: AnimProp.y.rawValue, currentValue: curY),
                     inside: AnyView(RampButton(on: yOn,
                                                help: yOn ? "Remove the Y animation"
                                                    : "Animate Y: tilt across the frame over the clip") {
                         model.toggleAxisMove(.y, clips.map(\.id))
                     }))
            if let c = clips.first(where: { $0.transform?.yMove != nil }), let yMove = c.transform?.yMove {
                let ctf = c.transform ?? tf
                let yIDs = Set(clips.filter { $0.transform?.yMove != nil }.map(\.id))
                let applyY: (AxisMove, Double?, inout Project) -> Void = { m, target, p in
                    for i in p.clips.indices where yIDs.contains(p.clips[i].id) {
                        var t = p.clips[i].transform ?? ClipTransform()
                        var scaled = m.scaled(from: c.duration, to: p.clips[i].duration)
                        scaled.from = t.clampedAxis(scaled.from)
                        t.yMove = scaled
                        if let target { t.y = t.clampedAxis(target) }
                        p.clips[i].transform = t
                    }
                }
                AxisGraph(clip: c, move: yMove, target: ctf.zoomedOffset.y, reach: ctf.axisReach,
                          dimension: h, sign: ctf.fills ? -1 : 1, fps: model.project.fps,
                          onEditing: { began in
                              model.showPlayheadTime = began
                              if !began {
                                  model.commitLive()
                                  if let back = zoomPlayhead { zoomPlayhead = nil; model.endPreview(returningTo: back) }
                                  else if !model.isPlaying { model.endPreview(returningTo: model.playhead) }
                              }
                          },
                          onChange: { m, target, focus in
                              model.live(autoCommit: false) { p in applyY(m, target, &p) }
                              if let focus, !model.isPlaying {
                                  if zoomPlayhead == nil { zoomPlayhead = model.playhead }
                                  model.previewAt(c.start + focus)
                              }
                          },
                          onSet: { m in
                              model.mutate { p in applyY(m, nil, &p) }
                          })
                .id("\(c.id)-y")
                .transition(.opacity)
            }
            if clips.count == 1 {
                AnimatedParamRow(model: model, clipID: clips[0].id, key: AnimProp.rotation.rawValue, icon: "rotate.right",
                                 label: "Rotation", k: 1, suffix: "°", range: -720...720, labelWidth: 52,
                                 base: { $0.baseValue(.rotation, at: tPlay) }, staticChange: nil)
                AnimatedParamRow(model: model, clipID: clips[0].id, key: AnimProp.opacity.rawValue, icon: "circle.lefthalf.striped.horizontal",
                                 label: "Opacity", k: 100, suffix: "%", range: 0...1, labelWidth: 52,
                                 base: { $0.baseValue(.opacity, at: tPlay) }, staticChange: nil)
            }
        }
    }

    /// A number to a tenth ("12.5"), whole numbers without the ".0" ("12").
    static func tenths(_ v: Double) -> String {
        let t = (v * 10).rounded() / 10
        return t == t.rounded() ? "\(Int(t))" : String(format: "%.1f", t)
    }


    /// Transitions on the cuts either side of a clip: In blends from the clip before, Out into the clip after.
    /// The cuts into and out of the picked clips. With several, a change goes to every such cut (the first one's
    /// settings shown); a clip with nothing touching it on that side is passed over.
    @ViewBuilder private func transitionSection(_ clips: [Clip]) -> some View {
        let p = model.project
        // Into each picked clip (from the clip before it), and into the clip after each.
        let ins = clips.compactMap { c in p.previous(touching: c).map { (into: c, from: $0) } }
        var seen = Set<UUID>()
        let outs = clips.compactMap { c in p.next(touching: c).map { (into: $0, from: c) } }.filter { seen.insert($0.into.id).inserted }
        if !ins.isEmpty || !outs.isEmpty {
            let marked = ins.contains { $0.into.transitionIn != nil } || outs.contains { $0.into.transitionIn != nil }
            InspectorSection("Transitions", collapsedByDefault: true, marked: marked) {
                if let first = ins.first { transitionRows("In", cuts: ins, first: first) }
                if let first = outs.first { transitionRows("Out", cuts: outs, first: first) }
            }
        } else if clips.count > 1 {
            InspectorSection("Transitions", collapsedByDefault: true) {
                Text("None of these clips meet another on their track.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
        }
    }

    @ViewBuilder private func transitionRows(_ label: String, cuts: [(into: Clip, from: Clip)], first: (into: Clip, from: Clip)) -> some View {
        let t = first.into.transitionIn
        let ids = model.project.unlocked(Set(cuts.map(\.into.id)))
        HStack(spacing: 8) {
            Image(systemName: label == "In" ? "arrow.right.to.line" : "arrow.right.to.line.compact")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
                .frame(width: 52, alignment: .leading)
            MenuField(label: t?.kind.label ?? "None", height: 26) {
                Button("None") { model.setTransitions(into: ids) { $0 = nil } }
                Divider()
                ForEach(TransitionKind.allCases, id: \.self) { kind in
                    Button(kind.label) {
                        // The first's length for all, or each keeps its own if it has one.
                        let length = t?.duration
                        model.setTransitions(into: ids) { tr in
                            var n = tr ?? Transition()
                            if let length, tr == nil { n.duration = length }
                            n.kind = kind
                            tr = n
                        }
                    }
                }
            }
        }
        .frame(height: 28)
        if let t {
            let span = model.project.transitionSpan(from: first.from, into: first.into)
            let actual = span.map { $0.end - $0.start } ?? 0
            ParamRow(icon: .symbol("timer"), label: "Length", value: t.duration, range: 0.1...5,
                     format: { String(format: "%.2fs", $0) },
                     onEditing: { began in
                         guard !began else { return }
                         model.commitLive()
                         model.makeRoomForTransitions(into: ids)
                     },
                     onChange: { v in
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) && p.clips[i].transitionIn != nil {
                                 p.clips[i].transitionIn?.duration = (v * 100).rounded() / 100
                             }
                         }
                     })
            let short = cuts.count > 1 ? cuts.filter { cut in
                guard let d = cut.into.transitionIn?.duration else { return false }
                let got = model.project.transitionSpan(from: cut.from, into: cut.into).map { $0.end - $0.start } ?? 0
                return got < d - 0.01
            }.count : 0
            if short > 0 {
                Text("\(short) of these \(short == 1 ? "is" : "are") shorter: no more media beyond the cut.")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.leading, 26)
            }
            if cuts.count == 1, actual < t.duration - 0.01 {
                Text(actual > 0 ? String(format: "Shortened to %.2fs: no more media beyond the cut.", actual)
                                : "Needs media beyond the cut to blend; try Dip to Black.")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.leading, 26)
            }
        }
    }

    @ViewBuilder private func fadeSection(_ title: String, _ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let first = clips[0]
        let maxFade = max(0.1, min(first.duration, 10))
        InspectorSection(title, menu: sectionMenu(title, source: clips.count == 1 ? first : nil, targets: clips, apply: { t, s in
            // As long as it fits: a fade is never longer than its clip.
            t.fadeIn = min(s.fadeIn, t.duration); t.fadeOut = min(s.fadeOut, t.duration)
            t.fadeInCurve = s.fadeInCurve; t.fadeOutCurve = s.fadeOutCurve
        }, resettable: true, reset: first.fadeIn > 0 || first.fadeOut > 0 ? {
            let ids = Set(clips.map(\.id))
            model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].fadeIn = 0; p.clips[i].fadeOut = 0 } }
        } : nil), collapsedByDefault: true, marked: first.fadeIn > 0 || first.fadeOut > 0) {
            ParamRow(icon: .fadeIn, label: "Fade In",
                     value: first.fadeIn, range: 0...maxFade, format: { String(format: "%.2fs", $0) },
                     onEditing: { if !$0 { model.commitLive() } },
                     onChange: { v in
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 p.clips[i].fadeIn = min(p.snapFrame(v), p.clips[i].duration - p.clips[i].fadeOut)
                             }
                         }
                     },
                     trailing: AnyView(CurveMenu(selection: first.inCurve, rising: true, active: first.fadeIn > 0) { curve in
                         model.mutate { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].fadeInCurve = curve }
                         }
                     }))
            ParamRow(icon: .fadeOut, label: "Fade Out",
                     value: first.fadeOut, range: 0...maxFade, format: { String(format: "%.2fs", $0) },
                     onEditing: { if !$0 { model.commitLive() } },
                     onChange: { v in
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 p.clips[i].fadeOut = min(p.snapFrame(v), p.clips[i].duration - p.clips[i].fadeIn)
                             }
                         }
                     },
                     trailing: AnyView(CurveMenu(selection: first.outCurve, rising: false, active: first.fadeOut > 0) { curve in
                         model.mutate { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].fadeOutCurve = curve }
                         }
                     }))
        }
    }

    @ViewBuilder private func colorSection(_ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let grade = clips[0].grade ?? ColorGrade()
        let live: (@escaping (inout ColorGrade) -> Void) -> Void = { body in
            model.live(autoCommit: false) { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) {
                    var g = p.clips[i].grade ?? ColorGrade()
                    // Changing a grade that's off turns it on, so it isn't adjusted blind.
                    g.off = false
                    body(&g)
                    // Kept even untouched: it's on the clip until it's removed.
                    p.clips[i].grade = g
                }
            }
        }
        let once: (@escaping (inout ColorGrade) -> Void) -> Void = { body in
            model.mutate { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) {
                    var g = p.clips[i].grade ?? ColorGrade()
                    g.off = false
                    body(&g)
                    p.clips[i].grade = g
                }
            }
        }
        let done: (Bool) -> Void = { editing in
            if !editing { model.commitLive() }
        }
        let off = clips.contains { $0.grade?.off == true }
        // The eye: the grade off (kept, but not shown or exported) or on again, for every picked clip that has one.
        let toggleOff = {
            model.mutate { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) {
                    guard var g = p.clips[i].grade else { continue }
                    g.off = !off
                    p.clips[i].grade = g
                }
            }
        }
        InspectorSection("Color", menu: SectionMenu(copy: clips.count == 1 ? { model.sectionCopies["Color"] = clips[0] } : nil,
                                                    paste: model.sectionCopies["Color"].flatMap { s in s.grade == nil ? nil : {
                                                        let g = s.grade
                                                        model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].grade = g } }
                                                    } }, copyable: true,
                                                    reset: grade.isNeutral ? nil : { once { $0 = ColorGrade() } }, resettable: true,
                                                    remove: { model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].grade = nil } } }),
                         accessory: AnyView(CaptionEye(on: !off, action: toggleOff))) {
            HStack(alignment: .top, spacing: 0) {
                ColorWheel(title: "Shadows", point: grade.shadows, level: grade.shadowsLevel,
                           onChange: { pt in live { $0.shadows = pt } }, onLevel: { v in live { $0.shadowsLevel = v } }, onEnd: { model.commitLive() })
                ColorWheel(title: "Midtones", point: grade.midtones, level: grade.midtonesLevel,
                           onChange: { pt in live { $0.midtones = pt } }, onLevel: { v in live { $0.midtonesLevel = v } }, onEnd: { model.commitLive() })
                ColorWheel(title: "Highlights", point: grade.highlights, level: grade.highlightsLevel,
                           onChange: { pt in live { $0.highlights = pt } }, onLevel: { v in live { $0.highlightsLevel = v } }, onEnd: { model.commitLive() })
            }
            .padding(.vertical, 4)
            let tCol = model.playhead
            let singleCol = clips.count == 1 ? clips[0] : nil
            let cExp = singleCol?.animValue(AnimProp.exposure.rawValue, base: grade.exposure, at: tCol) ?? grade.exposure
            let cCon = (singleCol?.animValue(AnimProp.contrast.rawValue, base: grade.contrast / 50, at: tCol) ?? (grade.contrast / 50)) * 50
            let cSat = (singleCol?.animValue(AnimProp.saturation.rawValue, base: grade.saturation / 100, at: tCol) ?? (grade.saturation / 100)) * 100
            let cTmp = singleCol?.animValue("color.temp", base: grade.temperature, at: tCol) ?? grade.temperature
            let cTnt = singleCol?.animValue("color.tint", base: grade.tint, at: tCol) ?? grade.tint
            ParamRow(icon: .symbol("sun.max"), label: "Exposure", value: cExp, range: -2...2,
                     format: { String(format: "%+.2f", $0) }, onEditing: done,
                     onChange: { v in
                         let r = (v * 100).rounded() / 100
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 var g = p.clips[i].grade ?? ColorGrade(); g.off = false; g.exposure = r; p.clips[i].grade = g
                                 syncAnimKey(&p.clips[i], key: AnimProp.exposure.rawValue, value: r)
                             }
                         }
                     },
                     trailing: animDiamondOrNil(for: clips, key: AnimProp.exposure.rawValue, currentValue: cExp))
            ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Contrast", value: cCon, range: -50...50,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in
                         let r = v.rounded()
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 var g = p.clips[i].grade ?? ColorGrade(); g.off = false; g.contrast = r; p.clips[i].grade = g
                                 syncAnimKey(&p.clips[i], key: AnimProp.contrast.rawValue, value: r / 50)
                             }
                         }
                     },
                     trailing: animDiamondOrNil(for: clips, key: AnimProp.contrast.rawValue, currentValue: cCon / 50))
            ParamRow(icon: .symbol("drop"), label: "Saturate", value: cSat, range: -100...100,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in
                         let r = v.rounded()
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 var g = p.clips[i].grade ?? ColorGrade(); g.off = false; g.saturation = r; p.clips[i].grade = g
                                 syncAnimKey(&p.clips[i], key: AnimProp.saturation.rawValue, value: r / 100)
                             }
                         }
                     },
                     trailing: animDiamondOrNil(for: clips, key: AnimProp.saturation.rawValue, currentValue: cSat / 100))
            ParamRow(icon: .symbol("thermometer.medium"), label: "Temp", value: cTmp, range: -50...50,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in
                         let r = v.rounded()
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 var g = p.clips[i].grade ?? ColorGrade(); g.off = false; g.temperature = r; p.clips[i].grade = g
                                 syncAnimKey(&p.clips[i], key: "color.temp", value: r)
                             }
                         }
                     },
                     trailing: animDiamondOrNil(for: clips, key: "color.temp", currentValue: cTmp))
            ParamRow(icon: .symbol("eyedropper"), label: "Tint", value: cTnt, range: -50...50,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in
                         let r = v.rounded()
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 var g = p.clips[i].grade ?? ColorGrade(); g.off = false; g.tint = r; p.clips[i].grade = g
                                 syncAnimKey(&p.clips[i], key: "color.tint", value: r)
                             }
                         }
                     },
                     trailing: animDiamondOrNil(for: clips, key: "color.tint", currentValue: cTnt))
            // MOGA: AI Color Match: the grade that makes these clips look like another clip or a picture.
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 18)
                Text("Match")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                    .frame(width: 52, alignment: .leading)
                MenuField(label: "AI Color Match", height: 26) {
                    let others = model.project.clips
                        .filter { ($0.kind == .video || $0.kind == .image) && !ids.contains($0.id) }
                        .sorted { $0.start < $1.start }
                        .prefix(40)
                    if others.isEmpty { Text("No other clip to match") }
                    ForEach(Array(others)) { other in
                        Button("\(model.project.name(of: other))  ·  \(String(format: "%.1f", other.start))s") {
                            runColorMatch(Array(ids), to: .clip(other.id, at: nil))
                        }
                    }
                    Divider()
                    Button("Picture…") {
                        if let url = chooseReferencePicture() { runColorMatch(Array(ids), to: .file(url)) }
                    }
                }
            }
            .frame(height: 28)
            HStack(spacing: 8) {
                Image(systemName: "camera.filters").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 18)
                Text("Look")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                    .frame(width: 52, alignment: .leading)
                MenuField(label: grade.lookLabel, height: 26) {
                    Button("None") { once { $0.look = nil } }
                    Divider()
                    ForEach(BuiltInLook.all, id: \.name) { item in
                        Button(item.name) { once { $0.look = item.name } }
                    }
                    Divider()
                    Button("Load .cube…") {
                        if let path = chooseCube() { once { $0.look = path } }
                    }
                }
            }
            .frame(height: 28)
            if grade.look != nil {
                ParamRow(icon: .symbol("circle.dotted"), label: "Intensity", value: grade.lookIntensity * 100, range: 0...100,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in live { $0.lookIntensity = v.rounded() / 100 } })
            }
        }
    }

    private func runColorMatch(_ ids: [UUID], to reference: ColorMatch.Reference) {
        Task { @MainActor in
            do { _ = try await model.colorMatch(ids, to: reference) }
            catch { model.importError = error.localizedDescription }
        }
    }
    private func chooseReferencePicture() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Match"
        panel.message = "Choose the picture whose colors these clips should match."
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func chooseCube() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.prompt = "Load"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard GradeBaker.cubeFile(url.path) != nil else {
            model.importError = "“\(url.lastPathComponent)” isn't a 3D .cube LUT this app can read."
            return nil
        }
        return url.path
    }

    @ViewBuilder private func textSection(_ c: Clip) -> some View {
        let update: (@escaping (inout TextStyle) -> Void) -> Void = { body in
            model.live { p in
                if let i = p.index(of: c.id) { body(&p.clips[i].text) }
            }
        }
        InspectorSection("Text", menu: sectionMenu("Text", source: c, targets: [c], apply: { t, s in
            t.text.fontName = s.text.fontName; t.text.bold = s.text.bold; t.text.size = s.text.size; t.text.color = s.text.color
        })) {
            TitleTextBox(text: Binding(get: { c.text.string }, set: { s in update { $0.string = s } }))
            // Rows like the rest of the Inspector: icon, name, then the control on the right.
            titleRow("Font", icon: "textformat") {
                FontPicker(selection: c.text.fontName) { family in update { $0.fontName = family } }
                    .frame(width: 150)
            }
            titleRow("Weight", icon: "bold") {
                Segments(options: ["Regular", "Bold"], selected: c.text.bold ? 1 : 0) { i in
                    model.mutate { p in if let j = p.index(of: c.id) { p.clips[j].text.bold = i == 1 } }
                }
                .frame(width: 150)
            }
            ParamRow(icon: .symbol("textformat.size"), label: "Size", value: c.text.size, range: 12...600, logarithmic: true,
                     format: { "\(Int($0.rounded()))" },
                     onEditing: { if !$0 { model.commitLive() } },
                     onChange: { v in update { $0.size = v.rounded() } })
            titleColorRow("Color", icon: "paintpalette", color: c.text.color, dim: false) { color in update { $0.color = color } }
        }
        textOutlineSection(c, update: update)
        textShadowSection(c, update: update)
        textAnimSection(c)
    }

    /// A title's outline: on or off with its eye, its colour and how wide. Folded until it's used.
    @ViewBuilder private func textOutlineSection(_ c: Clip, update: @escaping (@escaping (inout TextStyle) -> Void) -> Void) -> some View {
        let o = c.text.outline ?? TextOutline(on: false)
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout TextOutline) -> Void) -> Void = { body in
            update { s in
                var v = s.outline ?? TextOutline()
                // Changing it turns it on.
                v.on = true
                body(&v)
                s.outline = v
            }
        }
        InspectorSection("Outline", menu: sectionMenu("Outline", source: c, targets: [c], apply: { $0.text.outline = $1.text.outline }),
                         collapsedByDefault: true, marked: c.text.showsOutline,
                         accessory: AnyView(CaptionEye(on: o.on) {
                             model.mutate { p in
                                 if let i = p.index(of: c.id) {
                                     var v = p.clips[i].text.outline ?? TextOutline(on: false)
                                     v.on.toggle()
                                     p.clips[i].text.outline = v
                                 }
                             }
                         })) {
            titleColorRow("Color", icon: "paintpalette", color: o.color, dim: !o.on) { col in set { $0.color = col } }
            ParamRow(icon: .symbol("lineweight"), label: "Width", value: o.width, range: 1...40,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in set { $0.width = v.rounded() } })
                .opacity(o.on ? 1 : 0.5)
        }
    }

    /// MOGA: animación de entrada y salida de un título, por letras, palabras o líneas.
    @ViewBuilder private func textAnimSection(_ c: Clip) -> some View {
        let a = c.text.animation
        let id = c.id
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout TextAnim) -> Void) -> Void = { body in
            liveEffect([id]) { clip in var v = clip.text.animation ?? TextAnim(); body(&v); clip.text.animation = v }
        }
        InspectorSection("Animate", menu: sectionMenu("Animate", source: c, targets: [c], apply: { $0.text.animation = $1.text.animation }),
                         collapsedByDefault: a == nil, marked: a != nil) {
            titleRow("Preset", icon: "textformat.abc") {
                MenuField(label: a?.preset.label ?? "None") {
                    Button((a == nil ? "✓  " : "     ") + "None") { effect(id) { $0.text.animation = nil } }
                    Divider()
                    ForEach(TextAnim.Preset.allCases, id: \.self) { k in
                        Button((a?.preset == k ? "✓  " : "     ") + k.label) {
                            effect(id) { clip in var v = clip.text.animation ?? TextAnim(); v.preset = k; clip.text.animation = v }
                        }
                    }
                }
                .frame(width: 150)
            }
            if let a {
                titleRow("By", icon: "rectangle.split.3x1") {
                    MenuField(label: a.unit.label) {
                        ForEach(TextAnim.Unit.allCases, id: \.self) { u in
                            Button((a.unit == u ? "✓  " : "     ") + u.label) { effect(id) { $0.text.animation?.unit = u } }
                        }
                    }
                    .frame(width: 150)
                }
                ParamRow(icon: .symbol("timer"), label: "Duration", value: a.duration, range: TextAnim.durationRange, step: 0.05,
                         format: { String(format: "%.2f s", $0) }, onEditing: done, onChange: { v in set { $0.duration = v } })
                ParamRow(icon: .symbol("arrow.right.to.line"), label: "Delay", value: a.stagger, range: TextAnim.staggerRange, step: 0.01,
                         format: { String(format: "%.2f s", $0) }, onEditing: done, onChange: { v in set { $0.stagger = v } })
                if a.preset == .rise || a.preset == .drop || a.preset == .slide {
                    ParamRow(icon: .symbol("arrow.up.and.down"), label: "Distance", value: a.distance, range: TextAnim.distanceRange, step: 1,
                             format: { "\(Int($0.rounded()))" }, onEditing: done, onChange: { v in set { $0.distance = v.rounded() } })
                }
                titleRow("Animate out", icon: "arrow.uturn.right") {
                    Toggle("", isOn: Binding(get: { a.animateOut }, set: { on in effect(id) { $0.text.animation?.animateOut = on } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
            }
        }
    }

    /// MOGA: los controles de un emisor de partículas (bajo Fill, en la sección del sólido).
    @ViewBuilder private func particleRows(_ c: Clip, _ sp: ParticleSpec) -> some View {
        let id = c.id
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout ParticleSpec) -> Void) -> Void = { body in
            liveEffect([id]) { clip in if var s = clip.particles { body(&s); clip.particles = s } }
        }
        let pct: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }
        titleRow("Particles", icon: "sparkles") {
            MenuField(label: sp.sprite.label) {
                ForEach(ParticleSpec.Sprite.allCases, id: \.self) { k in
                    Button((k == sp.sprite ? "✓  " : "     ") + k.label) { effect(id) { $0.particles?.sprite = k } }
                }
            }
            .frame(width: 150)
        }
        ParamRow(icon: .symbol("dot.radiowaves.right"), label: "Rate", value: sp.rate, range: ParticleSpec.rateRange, step: 1,
                 format: { "\(Int($0.rounded()))/s" }, onEditing: done, onChange: { v in set { $0.rate = v.rounded() } }, labelWidth: 66)
        ParamRow(icon: .symbol("hourglass"), label: "Life", value: sp.life, range: ParticleSpec.lifeRange, step: 0.1,
                 format: { String(format: "%.1f s", $0) }, onEditing: done, onChange: { v in set { $0.life = v } }, labelWidth: 66)
        ParamRow(icon: .symbol("speedometer"), label: "Speed", value: sp.speed * 100, range: 0...150, step: 1,
                 format: { "\(Int($0.rounded()))" }, onEditing: done, onChange: { v in set { $0.speed = v / 100 } }, labelWidth: 66)
        ParamRow(icon: .symbol("location.north"), label: "Direction", value: sp.angle, range: -180...180, step: 1,
                 format: { "\(Int($0.rounded()))°" }, onEditing: done, onChange: { v in set { $0.angle = v.rounded() } }, labelWidth: 66)
        ParamRow(icon: .symbol("fan"), label: "Spread", value: sp.spread, range: 0...360, step: 1,
                 format: { "\(Int($0.rounded()))°" }, onEditing: done, onChange: { v in set { $0.spread = v.rounded() } }, labelWidth: 66)
        ParamRow(icon: .symbol("arrow.down.to.line"), label: "Gravity", value: sp.gravity * 100, range: -150...150, step: 1,
                 format: { "\(Int($0.rounded()))" }, onEditing: done, onChange: { v in set { $0.gravity = v / 100 } }, labelWidth: 66)
        ParamRow(icon: .symbol("circle.dotted"), label: "Size", value: sp.size * 100, range: 0.5...20, step: 0.5,
                 format: { String(format: "%.1f%%", $0) }, onEditing: done, onChange: { v in set { $0.size = v / 100 } }, labelWidth: 66)
        ParamRow(icon: .symbol("arrow.down.right.and.arrow.up.left"), label: "End size", value: sp.sizeEnd * 100, range: 0...300, step: 5,
                 format: { "\(Int($0.rounded()))%" }, onEditing: done, onChange: { v in set { $0.sizeEnd = v / 100 } }, labelWidth: 66)
        ParamRow(icon: .symbol("arrow.left.and.right"), label: "Origin X", value: sp.x * 100, range: -10...110, step: 1,
                 format: { "\(Int($0.rounded()))%" }, onEditing: done, onChange: { v in set { $0.x = v / 100 } }, labelWidth: 66)
        ParamRow(icon: .symbol("arrow.up.and.down"), label: "Origin Y", value: sp.y * 100, range: -10...110, step: 1,
                 format: { "\(Int($0.rounded()))%" }, onEditing: done, onChange: { v in set { $0.y = v / 100 } }, labelWidth: 66)
        ParamRow(icon: .symbol("rectangle.expand.vertical"), label: "Line width", value: sp.width * 100, range: 0...120, step: 1,
                 format: { "\(Int($0.rounded()))%" }, onEditing: done, onChange: { v in set { $0.width = v / 100 } }, labelWidth: 66)
        titleRow("Fade colour", icon: "paintbrush.pointed") {
            Toggle("", isOn: Binding(get: { sp.fadeColor }, set: { on in effect(id) { $0.particles?.fadeColor = on } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            ColorField(color: sp.endColor) { col in set { $0.endColor = col } }
        }
        titleRow("Start filled", icon: "forward.end") {
            Toggle("", isOn: Binding(get: { sp.prewarm }, set: { on in effect(id) { $0.particles?.prewarm = on } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        ParamRow(icon: .symbol("dice"), label: "Seed", value: Double(sp.seed), range: 0...99, step: 1,
                 format: { "\(Int($0.rounded()))" }, onEditing: done, onChange: { v in set { $0.seed = Int(v.rounded()) } }, labelWidth: 66)
    }

    /// A title's drop shadow: on or off with its eye, its colour, how strong, how soft and how far down.
    @ViewBuilder private func textShadowSection(_ c: Clip, update: @escaping (@escaping (inout TextStyle) -> Void) -> Void) -> some View {
        let sh = c.text.shadow ?? TextShadow(on: false)
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout TextShadow) -> Void) -> Void = { body in
            update { s in
                var v = s.shadow ?? TextShadow()
                v.on = true
                body(&v)
                s.shadow = v
            }
        }
        InspectorSection("Shadow", menu: sectionMenu("Shadow", source: c, targets: [c], apply: { $0.text.shadow = $1.text.shadow }),
                         collapsedByDefault: true, marked: c.text.showsShadow,
                         accessory: AnyView(CaptionEye(on: sh.on) {
                             model.mutate { p in
                                 if let i = p.index(of: c.id) {
                                     var v = p.clips[i].text.shadow ?? TextShadow(on: false)
                                     v.on.toggle()
                                     p.clips[i].text.shadow = v
                                 }
                             }
                         })) {
            Group {
                titleColorRow("Color", icon: "paintpalette", color: sh.color, dim: !sh.on) { col in set { $0.color = col } }
                ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Opacity", value: sh.opacity * 100, range: 0...100,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in set { $0.opacity = v.rounded() / 100 } })
                ParamRow(icon: .symbol("aqi.medium"), label: "Blur", value: sh.blur, range: 0...60,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.blur = v.rounded() } })
                ParamRow(icon: .symbol("arrow.down"), label: "Distance", value: sh.distance, range: 0...60,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.distance = v.rounded() } })
            }
            .opacity(sh.on ? 1 : 0.5)
        }
    }

    /// A row in a title's sections: icon, name, then its control on the right.
    private func titleRow<Control: View>(_ label: String, icon: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            RowIconView(icon: .symbol(icon))
                .foregroundStyle(Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            control()
        }
    }

    /// A colour row in a title's sections, laid out like the slider rows: icon, name, then the colour well.
    private func titleColorRow(_ label: String, icon: String, color: RGBA, dim: Bool, set: @escaping (RGBA) -> Void) -> some View {
        HStack(spacing: 8) {
            RowIconView(icon: .symbol(icon))
                .foregroundStyle(dim ? Theme.textFaint : Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(dim ? Theme.textFaint : Theme.text)
            Spacer()
            ColorField(color: color, onChange: set)
                .dimmedWell(dim)
        }
    }

    /// Position for a text clip, in frame pixels from the centre like other clips. No scale: the
    /// font size does that and keeps the text sharp.
    @ViewBuilder private func textTransformSection(_ c: Clip) -> some View {
        let w = Double(model.project.width), h = Double(model.project.height)
        let centred = abs(c.text.x - 0.5) < 1e-6 && abs(c.text.y - 0.5) < 1e-6
        let update: (@escaping (inout TextStyle) -> Void) -> Void = { body in
            model.live(autoCommit: false) { p in
                if let i = p.index(of: c.id) { body(&p.clips[i].text) }
            }
        }
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        InspectorSection("Transform", menu: sectionMenu("Title position", source: c, targets: [c], apply: { t, s in
            t.text.x = s.text.x; t.text.y = s.text.y
        }, resettable: true, reset: centred ? nil : {
            model.mutate { p in
                if let i = p.index(of: c.id) {
                    p.clips[i].text.x = 0.5
                    p.clips[i].text.y = 0.5
                }
            }
        }), collapsedByDefault: false, marked: !centred) {
            alignBar(for: [c.id])
            let tTxt = model.playhead
            let tx = c.animValue(AnimProp.x.rawValue, base: c.text.x - 0.5, at: tTxt)
            let ty = c.animValue(AnimProp.y.rawValue, base: c.text.y - 0.5, at: tTxt)
            ParamRow(icon: .symbol("arrow.left.and.right"), label: "X", value: tx * w, range: -w / 2...w / 2,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in
                         let rel = v.rounded() / w
                         model.live(autoCommit: false) { p in
                             if let i = p.index(of: c.id) {
                                 p.clips[i].text.x = 0.5 + rel
                                 syncAnimKey(&p.clips[i], key: AnimProp.x.rawValue, value: rel)
                             }
                         }
                     },
                     trailing: animKeyDiamond(for: c, key: AnimProp.x.rawValue, currentValue: tx))
            ParamRow(icon: .symbol("arrow.up.and.down"), label: "Y", value: ty * h, range: -h / 2...h / 2,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in
                         let rel = v.rounded() / h
                         model.live(autoCommit: false) { p in
                             if let i = p.index(of: c.id) {
                                 p.clips[i].text.y = 0.5 + rel
                                 syncAnimKey(&p.clips[i], key: AnimProp.y.rawValue, value: rel)
                             }
                         }
                     },
                     trailing: animKeyDiamond(for: c, key: AnimProp.y.rawValue, currentValue: ty))
            AnimatedParamRow(model: model, clipID: c.id, key: AnimProp.rotation.rawValue, icon: "rotate.right",
                             label: "Rotation", k: 1, suffix: "°", range: -720...720, labelWidth: 52,
                             base: { $0.baseValue(.rotation, at: tTxt) }, staticChange: nil)
            AnimatedParamRow(model: model, clipID: c.id, key: AnimProp.opacity.rawValue, icon: "circle.lefthalf.striped.horizontal",
                             label: "Opacity", k: 100, suffix: "%", range: 0...1, labelWidth: 52,
                             base: { $0.baseValue(.opacity, at: tTxt) }, staticChange: nil)
        }
    }

    /// MOGA: barra de alineación (estilo After Effects / Premiere) con opción Frame vs Title Safe (80%) y distribución.
    @ViewBuilder private func alignBar(for ids: [UUID]) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("Align")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                Spacer()
                HStack(spacing: 0) {
                    alignRefButton("Frame", active: !model.alignToSafeMargin) {
                        model.alignToSafeMargin = false
                    }
                    alignRefButton("Safe 80%", active: model.alignToSafeMargin) {
                        model.alignToSafeMargin = true
                    }
                }
                .padding(1.5)
                .background(Theme.well, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.ink.opacity(0.10), lineWidth: 1))
            }
            HStack(spacing: 2) {
                alignIconButton("align.horizontal.left", help: "Align Left") { model.alignClips(ids, .left) }
                alignIconButton("align.horizontal.center", help: "Center Horizontally") { model.alignClips(ids, .centerH) }
                alignIconButton("align.horizontal.right", help: "Align Right") { model.alignClips(ids, .right) }
                Rectangle().fill(Theme.ink.opacity(0.10)).frame(width: 1, height: 14).padding(.horizontal, 2)
                alignIconButton("align.vertical.top", help: "Align Top") { model.alignClips(ids, .top) }
                alignIconButton("align.vertical.center", help: "Center Vertically") { model.alignClips(ids, .centerV) }
                alignIconButton("align.vertical.bottom", help: "Align Bottom") { model.alignClips(ids, .bottom) }
                Rectangle().fill(Theme.ink.opacity(0.10)).frame(width: 1, height: 14).padding(.horizontal, 2)
                alignIconButton("scope", help: "Center in Frame") { model.alignClips(ids, .centerBoth) }
            }
            .padding(2)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ink.opacity(0.10), lineWidth: 1))

            if ids.count >= 3 {
                HStack(spacing: 4) {
                    Button {
                        model.distributeClips(ids, .horizontal)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "rectangle.split.3x1").font(.system(size: 10))
                            Text("Distribute H").font(.system(size: 10.5, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .foregroundStyle(Theme.text)
                        .background(Theme.well, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.ink.opacity(0.10), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Distribute selected clips evenly horizontally")

                    Button {
                        model.distributeClips(ids, .vertical)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "rectangle.split.1x2").font(.system(size: 10))
                            Text("Distribute V").font(.system(size: 10.5, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .foregroundStyle(Theme.text)
                        .background(Theme.well, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.ink.opacity(0.10), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Distribute selected clips evenly vertically")
                }
            }
        }
        .padding(.bottom, 4)
    }

    private func alignRefButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Theme.text : Theme.textDim)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(active ? Color(hex: 0xA78BFA).opacity(0.28) : Color.clear, in: RoundedRectangle(cornerRadius: 3.5))
        }
        .buttonStyle(.plain)
    }

    private func alignIconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        AlignIconButton(symbol: symbol, help: help, action: action)
    }

    // MARK: - Universal Keyframe Helpers & After Effects Camera/Light Inspectors (MOGA)

    private func animDiamondOrNil(for clips: [Clip], key: String, currentValue: Double) -> AnyView? {
        guard clips.count == 1, let c = clips.first else { return nil }
        return animKeyDiamond(for: c, key: key, currentValue: currentValue)
    }

    private func syncAnimKey(_ clip: inout Clip, key: String, value: Double) {
        if clip.hasTrack(key) { clip.setKey(key, value, at: model.playhead) }
    }

    private func animKeyDiamond(for clip: Clip, key: String, currentValue: Double) -> AnyView {
        let t = model.playhead
        let animated = clip.hasTrack(key)
        let onKey = clip.hasKey(key, at: t)
        let ease = clip.anim?.track(key)?.key(at: clip.animLocal(t))?.ease
        return AnyView(KeyDiamond(
            animated: animated,
            onKey: onKey,
            ease: ease,
            toggle: {
                model.mutate { p in
                    if let i = p.index(of: clip.id) {
                        p.clips[i].toggleKey(key, current: currentValue, at: t)
                    }
                }
            },
            jump: { forward in
                if let next = clip.neighbourKey(key, from: t, forward: forward) {
                    model.seek(to: next)
                }
            },
            setEase: { e in
                model.mutate { p in
                    if let i = p.index(of: clip.id) {
                        p.clips[i].setEase(key, e, at: t)
                    }
                }
            },
            clear: {
                model.mutate { p in
                    if let i = p.index(of: clip.id) {
                        p.clips[i].clearTrack(key)
                    }
                }
            }
        ))
    }

    @ViewBuilder private func cameraClipSections(_ c: Clip) -> some View {
        let p = model.project
        let w = Double(p.width), h = Double(p.height)
        let t = model.playhead
        let cam = c.resolvedCamera(at: t) ?? (c.camera3D ?? Camera3DData(enabled: true))
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }

        let setCam: (String?, Double?, @escaping (inout Camera3DData) -> Void) -> Void = { key, keyVal, body in
            model.live(autoCommit: false) { q in
                guard let i = q.index(of: c.id) else { return }
                var d = q.clips[i].camera3D ?? Camera3DData(enabled: true)
                body(&d)
                q.clips[i].camera3D = d
                if let key, let keyVal, q.clips[i].hasTrack(key) {
                    q.clips[i].setKey(key, keyVal, at: t)
                }
            }
        }

        InspectorSection("3D Camera (After Effects)", collapsedByDefault: false, marked: cam.enabled) {
            titleRow("Active", icon: "video.fill") {
                Toggle("", isOn: Binding(get: { cam.enabled }, set: { on in
                    model.mutate { q in
                        if let i = q.index(of: c.id) {
                            var d = q.clips[i].camera3D ?? Camera3DData()
                            d.enabled = on
                            q.clips[i].camera3D = d
                        }
                    }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            // Tipo de cámara AE: Two-Node vs One-Node
            HStack(spacing: 4) {
                ForEach([(true, "Two-Node (Target)"), (false, "One-Node (Free)")], id: \.0) { isTwo, label in
                    let active = cam.effectiveTwoNode == isTwo
                    Button(label) {
                        model.mutate { q in
                            if let i = q.index(of: c.id) {
                                var d = q.clips[i].camera3D ?? Camera3DData(enabled: true)
                                d.twoNode = isTwo
                                q.clips[i].camera3D = d
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color.white : Theme.textDim)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(active ? Color(hex: 0x06B6D4).opacity(0.32) : Theme.well, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(active ? Color(hex: 0x22D3EE).opacity(0.6) : Theme.ink.opacity(0.1), lineWidth: 1))
                }
            }
            // Presets ópticos de lente 36mm (After Effects)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                ForEach(Camera3DData.LensPreset.allCases) { preset in
                    let active = abs(cam.fov - preset.fov) < 1.8
                    Button(preset.shortLabel) {
                        model.mutate { q in
                            if let i = q.index(of: c.id) {
                                var d = q.clips[i].camera3D ?? Camera3DData(enabled: true)
                                d.fov = preset.fov
                                q.clips[i].camera3D = d
                                if q.clips[i].hasTrack("cam.fov") { q.clips[i].setKey("cam.fov", preset.fov, at: t) }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color.white : Theme.textDim)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(active ? Color(hex: 0x06B6D4).opacity(0.32) : Theme.well, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(active ? Color(hex: 0x22D3EE).opacity(0.6) : Theme.ink.opacity(0.1), lineWidth: 1))
                }
            }
            HStack {
                Text("Focal: \(Int(cam.focalLengthMM(compWidth: w, compHeight: h).rounded()))mm")
                Spacer()
                Text("Zoom: \(Int(cam.zoomPixels(compHeight: h).rounded())) px")
            }
            .font(Theme.mono(10, .medium))
            .foregroundStyle(Theme.textDim)
            ParamRow(icon: .symbol("scope"), label: "Field of View", value: cam.fov, range: 10...140, step: 0.5,
                     format: { "\(Int($0.rounded()))°" }, onEditing: done,
                     onChange: { v in setCam("cam.fov", v) { $0.fov = v } },
                     inside: animKeyDiamond(for: c, key: "cam.fov", currentValue: cam.fov), labelWidth: 74)
            let camParents = model.project.clips.filter { $0.id != c.id && $0.isTransformable }
            let camParent = cam.parentID.flatMap { model.project.clip($0) }
            titleRow("Parent", icon: "link") {
                Menu {
                    Button("None") {
                        model.mutate { q in if let i = q.index(of: c.id) { q.clips[i].camera3D?.parentID = nil } }
                    }
                    ForEach(camParents) { o in
                        Button(model.project.name(of: o)) {
                            model.mutate { q in if let i = q.index(of: c.id) { q.clips[i].camera3D?.parentID = o.id } }
                        }
                    }
                } label: {
                    Text(camParent.map { model.project.name(of: $0) } ?? "None")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }

        InspectorSection("Transform (Animatable)", collapsedByDefault: false) {
            ParamRow(icon: .symbol("arrow.left.and.right"), label: "Position X", value: cam.posX, range: -w * 2...w * 2, step: 1,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in let r = v.rounded(); setCam("cam.posX", r) { $0.posX = r } },
                     inside: animKeyDiamond(for: c, key: "cam.posX", currentValue: cam.posX), labelWidth: 74)
            ParamRow(icon: .symbol("arrow.up.and.down"), label: "Position Y", value: cam.posY, range: -h * 2...h * 2, step: 1,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in let r = v.rounded(); setCam("cam.posY", r) { $0.posY = r } },
                     inside: animKeyDiamond(for: c, key: "cam.posY", currentValue: cam.posY), labelWidth: 74)
            ParamRow(icon: .symbol("arrow.down.to.line"), label: "Position Z", value: cam.posZ, range: -5000...5000, step: 1,
                     format: { "\(Int($0.rounded())) px" }, onEditing: done,
                     onChange: { v in let r = v.rounded(); setCam("cam.posZ", r) { $0.posZ = r } },
                     inside: animKeyDiamond(for: c, key: "cam.posZ", currentValue: cam.posZ), labelWidth: 74)
            ParamRow(icon: .symbol("rotate.3d"), label: "Pitch (Rot X)", value: cam.rotX, range: -180...180, step: 0.5,
                     format: { "\(Int($0.rounded()))°" }, onEditing: done,
                     onChange: { v in setCam("cam.rotX", v) { $0.rotX = v } },
                     inside: animKeyDiamond(for: c, key: "cam.rotX", currentValue: cam.rotX), labelWidth: 74)
            ParamRow(icon: .symbol("rotate.3d"), label: "Yaw (Rot Y)", value: cam.rotY, range: -180...180, step: 0.5,
                     format: { "\(Int($0.rounded()))°" }, onEditing: done,
                     onChange: { v in setCam("cam.rotY", v) { $0.rotY = v } },
                     inside: animKeyDiamond(for: c, key: "cam.rotY", currentValue: cam.rotY), labelWidth: 74)
            ParamRow(icon: .symbol("rotate.right"), label: "Roll (Rot Z)", value: cam.rotZ, range: -180...180, step: 0.5,
                     format: { "\(Int($0.rounded()))°" }, onEditing: done,
                     onChange: { v in setCam("cam.rotZ", v) { $0.rotZ = v } },
                     inside: animKeyDiamond(for: c, key: "cam.rotZ", currentValue: cam.rotZ), labelWidth: 74)
        }

        if cam.effectiveTwoNode {
            InspectorSection("Point of Interest", collapsedByDefault: false) {
                ParamRow(icon: .symbol("target"), label: "Target X", value: cam.poiX, range: -w * 2...w * 2, step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setCam("cam.poiX", r) { $0.poiX = r } },
                         inside: animKeyDiamond(for: c, key: "cam.poiX", currentValue: cam.poiX), labelWidth: 74)
                ParamRow(icon: .symbol("target"), label: "Target Y", value: cam.poiY, range: -h * 2...h * 2, step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setCam("cam.poiY", r) { $0.poiY = r } },
                         inside: animKeyDiamond(for: c, key: "cam.poiY", currentValue: cam.poiY), labelWidth: 74)
                ParamRow(icon: .symbol("target"), label: "Target Z", value: cam.poiZ, range: -4000...4000, step: 1,
                         format: { "\(Int($0.rounded())) px" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setCam("cam.poiZ", r) { $0.poiZ = r } },
                         inside: animKeyDiamond(for: c, key: "cam.poiZ", currentValue: cam.poiZ), labelWidth: 74)
            }
        }

        InspectorSection("Depth of Field", collapsedByDefault: !cam.dofEnabled, marked: cam.dofEnabled) {
            titleRow("Enabled", icon: "camera.aperture") {
                Toggle("", isOn: Binding(get: { cam.dofEnabled }, set: { on in
                    model.mutate { q in
                        if let i = q.index(of: c.id) {
                            var d = q.clips[i].camera3D ?? Camera3DData(enabled: true)
                            d.dofEnabled = on
                            q.clips[i].camera3D = d
                        }
                    }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            if cam.dofEnabled {
                if cam.effectiveTwoNode {
                    titleRow("Auto-Focus POI", icon: "dot.scope") {
                        Toggle("", isOn: Binding(get: { cam.effectiveAutoFocusPOI }, set: { on in
                            model.mutate { q in
                                if let i = q.index(of: c.id) {
                                    var d = q.clips[i].camera3D ?? Camera3DData(enabled: true)
                                    d.autoFocusPOI = on
                                    q.clips[i].camera3D = d
                                }
                            }
                        }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    }
                }
                if !cam.effectiveAutoFocusPOI || !cam.effectiveTwoNode {
                    ParamRow(icon: .symbol("viewfinder"), label: "Focus Dist", value: cam.dofFocus, range: 50...5000, step: 5,
                             format: { "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in let r = v.rounded(); setCam("cam.dofFocus", r) { $0.dofFocus = r } },
                             inside: animKeyDiamond(for: c, key: "cam.dofFocus", currentValue: cam.dofFocus), labelWidth: 74)
                } else {
                    HStack {
                        Text("Locked to POI")
                        Spacer()
                        Text("\(Int(cam.distanceToPOI.rounded())) px")
                    }
                    .font(Theme.mono(10, .medium))
                    .foregroundStyle(Color(hex: 0x22D3EE))
                }
                ParamRow(icon: .symbol("camera.aperture"), label: "Aperture", value: cam.dofAperture, range: 0...250, step: 1,
                         format: { "\(Int($0.rounded())) px" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setCam("cam.dofAperture", r) { $0.dofAperture = r } },
                         inside: animKeyDiamond(for: c, key: "cam.dofAperture", currentValue: cam.dofAperture), labelWidth: 74)
                ParamRow(icon: .symbol("drop"), label: "Blur Level", value: cam.dofBlur, range: 0...300, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in setCam(nil, nil) { $0.dofBlur = v.rounded() } }, labelWidth: 74)
            }
            // MOGA scene effects of the 3D engine.
            ParamRow(icon: .symbol("sun.max"), label: "Bloom", value: cam.bloom, range: 0...100, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in setCam(nil, nil) { $0.bloom = v.rounded() } }, labelWidth: 74)
            if cam.bloom > 0 {
                ParamRow(icon: .symbol("slider.horizontal.below.rectangle"), label: "Bloom From", value: cam.bloomThreshold, range: 0...100, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in setCam(nil, nil) { $0.bloomThreshold = v.rounded() } }, labelWidth: 74)
            }
            ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Occlusion", value: cam.ambientOcclusion, range: 0...100, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in setCam(nil, nil) { $0.ambientOcclusion = v.rounded() } }, labelWidth: 74)
        }
    }

    @ViewBuilder private func lightClipSections(_ c: Clip) -> some View {
        let p = model.project
        let w = Double(p.width), h = Double(p.height)
        let t = model.playhead
        let luz = c.resolvedLight(at: t) ?? (c.light3D ?? Light3DData(enabled: true))
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }

        let setLight: (String?, Double?, @escaping (inout Light3DData) -> Void) -> Void = { key, keyVal, body in
            model.live(autoCommit: false) { q in
                guard let i = q.index(of: c.id) else { return }
                var d = q.clips[i].light3D ?? Light3DData(enabled: true)
                body(&d)
                q.clips[i].light3D = d
                if let key, let keyVal, q.clips[i].hasTrack(key) {
                    q.clips[i].setKey(key, keyVal, at: t)
                }
            }
        }

        InspectorSection("3D Light Layer", collapsedByDefault: false, marked: luz.enabled) {
            titleRow("Active", icon: luz.effectiveKind.symbol) {
                Toggle("", isOn: Binding(get: { luz.enabled }, set: { on in
                    model.mutate { q in
                        if let i = q.index(of: c.id) {
                            var d = q.clips[i].light3D ?? Light3DData()
                            d.enabled = on
                            q.clips[i].light3D = d
                        }
                    }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            HStack(spacing: 4) {
                ForEach(Light3DData.LightKind.allCases) { kind in
                    let active = luz.effectiveKind == kind
                    Button(kind.label) {
                        model.mutate { q in
                            if let i = q.index(of: c.id) {
                                var d = q.clips[i].light3D ?? Light3DData(enabled: true)
                                d.kind = kind
                                q.clips[i].light3D = d
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color.white : Theme.textDim)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(active ? Color(hex: 0xF59E0B).opacity(0.32) : Theme.well, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(active ? Color(hex: 0xFBBF24).opacity(0.6) : Theme.ink.opacity(0.1), lineWidth: 1))
                }
            }
            HStack(spacing: 8) {
                RowIconView(icon: .symbol("paintbrush"))
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 18)
                Text("Color")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
                ColorField(color: luz.effectiveColor) { col in
                    model.live { q in
                        if let i = q.index(of: c.id) {
                            var d = q.clips[i].light3D ?? Light3DData(enabled: true)
                            d.color = col
                            q.clips[i].light3D = d
                        }
                    }
                }
            }
            ParamRow(icon: .symbol("sun.max"), label: "Intensity", value: luz.intensity * 100, range: 0...400, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in let n = (v / 100).clamped(to: 0...4.0); setLight("light.intensity", n) { $0.intensity = n } },
                     inside: animKeyDiamond(for: c, key: "light.intensity", currentValue: luz.intensity), labelWidth: 74)
            ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Ambient", value: luz.ambient * 100, range: 0...100, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in let n = (v / 100).clamped(to: 0...1); setLight("light.ambient", n) { $0.ambient = n } },
                     inside: animKeyDiamond(for: c, key: "light.ambient", currentValue: luz.ambient), labelWidth: 74)
            ParamRow(icon: .symbol("star"), label: "Specular", value: luz.specular * 100, range: 0...200, step: 1,
                     format: { "\(Int($0.rounded()))%" }, onEditing: done,
                     onChange: { v in let n = (v / 100).clamped(to: 0...2); setLight("light.specular", n) { $0.specular = n } },
                     inside: animKeyDiamond(for: c, key: "light.specular", currentValue: luz.specular), labelWidth: 74)
            ParamRow(icon: .symbol("circle"), label: "Shininess", value: luz.shininess, range: 1...256, step: 1,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in setLight(nil, nil) { $0.shininess = v.rounded().clamped(to: 1...256) } }, labelWidth: 74)
            if luz.effectiveKind == .spot {
                ParamRow(icon: .symbol("flashlight.on.fill"), label: "Cone Angle", value: luz.effectiveCone, range: 5...175, step: 1,
                         format: { "\(Int($0.rounded()))°" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setLight("light.coneAngle", r) { $0.coneAngle = r } },
                         inside: animKeyDiamond(for: c, key: "light.coneAngle", currentValue: luz.effectiveCone), labelWidth: 74)
                ParamRow(icon: .symbol("aqi.low"), label: "Cone Feather", value: luz.effectiveConeFeather, range: 0...100, step: 1,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setLight("light.coneFeather", r) { $0.coneFeather = r } },
                         inside: animKeyDiamond(for: c, key: "light.coneFeather", currentValue: luz.effectiveConeFeather), labelWidth: 74)
            }
            if luz.effectiveKind == .spot || luz.effectiveKind == .directional {
                titleRow("Casts Shadows", icon: "shadow") {
                    Toggle("", isOn: Binding(get: { luz.effectiveCastsShadows }, set: { on in
                        model.mutate { q in
                            if let i = q.index(of: c.id) {
                                var d = q.clips[i].light3D ?? Light3DData(enabled: true)
                                d.castsShadows = on
                                q.clips[i].light3D = d
                            }
                        }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                if luz.effectiveCastsShadows {
                    ParamRow(icon: .symbol("moon.fill"), label: "Shadow Dark", value: luz.effectiveShadowDarkness, range: 0...100, step: 1,
                             format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in setLight(nil, nil) { $0.shadowDarkness = v.rounded() } }, labelWidth: 74)
                }
            }
        }

        if luz.effectiveKind == .point || luz.effectiveKind == .spot {
            InspectorSection("Falloff (After Effects)", collapsedByDefault: luz.effectiveFalloff == .none, marked: luz.effectiveFalloff != .none) {
                HStack(spacing: 4) {
                    ForEach(Light3DData.Falloff.allCases) { f in
                        let active = luz.effectiveFalloff == f
                        Button(f.label) {
                            model.mutate { q in
                                if let i = q.index(of: c.id) {
                                    var d = q.clips[i].light3D ?? Light3DData(enabled: true)
                                    d.falloff = f
                                    q.clips[i].light3D = d
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.white : Theme.textDim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(active ? Color(hex: 0xF59E0B).opacity(0.32) : Theme.well, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(active ? Color(hex: 0xFBBF24).opacity(0.6) : Theme.ink.opacity(0.1), lineWidth: 1))
                    }
                }
                if luz.effectiveFalloff != .none {
                    ParamRow(icon: .symbol("circle.dashed"), label: "Radius", value: luz.effectiveFalloffRadius, range: 10...3000, step: 10,
                             format: { "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in setLight(nil, nil) { $0.falloffRadius = v.rounded() } }, labelWidth: 74)
                    ParamRow(icon: .symbol("arrow.left.and.right"), label: "Falloff Dist", value: luz.effectiveFalloffDistance, range: 10...5000, step: 10,
                             format: { "\(Int($0.rounded())) px" }, onEditing: done,
                             onChange: { v in setLight(nil, nil) { $0.falloffDistance = v.rounded() } }, labelWidth: 74)
                }
            }
        }

        if luz.effectiveKind != .ambient {
            InspectorSection("Position (Animatable)", collapsedByDefault: false) {
                ParamRow(icon: .symbol("arrow.left.and.right"), label: "Position X", value: luz.posX, range: -w * 2...w * 2, step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setLight("light.posX", r) { $0.posX = r } },
                         inside: animKeyDiamond(for: c, key: "light.posX", currentValue: luz.posX), labelWidth: 74)
                ParamRow(icon: .symbol("arrow.up.and.down"), label: "Position Y", value: luz.posY, range: -h * 2...h * 2, step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setLight("light.posY", r) { $0.posY = r } },
                         inside: animKeyDiamond(for: c, key: "light.posY", currentValue: luz.posY), labelWidth: 74)
                ParamRow(icon: .symbol("arrow.down.to.line"), label: "Position Z", value: luz.posZ, range: -4000...4000, step: 1,
                         format: { "\(Int($0.rounded())) px" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setLight("light.posZ", r) { $0.posZ = r } },
                         inside: animKeyDiamond(for: c, key: "light.posZ", currentValue: luz.posZ), labelWidth: 74)
                let luzParents = model.project.clips.filter { $0.id != c.id && $0.isTransformable }
                let luzParent = luz.parentID.flatMap { model.project.clip($0) }
                titleRow("Parent", icon: "link") {
                    Menu {
                        Button("None") {
                            model.mutate { q in if let i = q.index(of: c.id) { q.clips[i].light3D?.parentID = nil } }
                        }
                        ForEach(luzParents) { o in
                            Button(model.project.name(of: o)) {
                                model.mutate { q in if let i = q.index(of: c.id) { q.clips[i].light3D?.parentID = o.id } }
                            }
                        }
                    } label: {
                        Text(luzParent.map { model.project.name(of: $0) } ?? "None")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }

        if luz.effectiveKind == .spot || luz.effectiveKind == .directional {
            let tgt = luz.effectiveTarget
            InspectorSection("Point of Interest", collapsedByDefault: false) {
                ParamRow(icon: .symbol("target"), label: "Target X", value: tgt.x, range: -w * 2...w * 2, step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setLight("light.targetX", r) { $0.targetX = r } },
                         inside: animKeyDiamond(for: c, key: "light.targetX", currentValue: tgt.x), labelWidth: 74)
                ParamRow(icon: .symbol("target"), label: "Target Y", value: tgt.y, range: -h * 2...h * 2, step: 1,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setLight("light.targetY", r) { $0.targetY = r } },
                         inside: animKeyDiamond(for: c, key: "light.targetY", currentValue: tgt.y), labelWidth: 74)
                ParamRow(icon: .symbol("target"), label: "Target Z", value: tgt.z, range: -4000...4000, step: 1,
                         format: { "\(Int($0.rounded())) px" }, onEditing: done,
                         onChange: { v in let r = v.rounded(); setLight("light.targetZ", r) { $0.targetZ = r } },
                         inside: animKeyDiamond(for: c, key: "light.targetZ", currentValue: tgt.z), labelWidth: 74)
            }
        }
    }
}

private struct AlignIconButton: View {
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

private struct InspectorSection<Content: View>: View {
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
private struct SectionMenuButton: View {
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


private struct TextLink: View {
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

private enum RowIcon {
    case symbol(String)
    case fadeIn
    case fadeOut
}

private struct RowIconView: View {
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
private struct ParamRow: View {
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
private struct ValueScrubArea: View {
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

private struct CurveGlyph: View {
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
private struct LineHoverStrip: View {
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

private struct LevelsHistogram: View {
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

/// ⋯ beside the +: the picked clips' properties as a whole.
private struct ClipPropertiesMenu: View {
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
private struct AddEffectButton: View {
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
private struct EnhanceStatus: View {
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
private struct TitleTextBox: View {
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
private struct Segments: View {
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
private struct FontPicker: View {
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

private struct FontList: View {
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

private struct FontRow: View {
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

private struct ColorField: View {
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
private struct FrameSizeFields: View {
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
private struct ColorWheel: View {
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
private struct LevelLine: View {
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
private struct RampButton: View {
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

/// A clip's speed across its footage, under the Speed row. The flat middle is the speed (the same as
/// the slider). An inner dot pulled in from either edge makes a ramp; its outer dot then slides left or
/// right to say where the ramp begins, and up or down for the speed before (or after) it. Across the graph
/// is the clip's footage, which stays put while the clip's length changes.
///
/// Two shapes, picked under the graph: 4-point eases into the speed and back out; 2-point eases from one
/// speed to another and holds it to the end (its right dot sets both where the ease ends and that speed).
/// While a dot is held, its speed shows beside it, its timecode takes the clip length's place under the graph,
/// and the playhead goes to its frame.
private struct SpeedRampGraph: View {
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
private struct ZoomGraph: View {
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
private struct AxisGraph: View {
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
private struct ShapeLabels<M: Hashable>: View {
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
private struct EaseGlyph: SwiftUI.Shape {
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
private struct ArrowSteps: ViewModifier {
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


/// Shows or hides part of the captions' look: a bare eye, a little brighter on hover.
private struct CaptionEye: View {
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
private struct CaptionTextField: View {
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
private struct KeyDiamond: View {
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
private struct AnimatedParamRow: View {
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


private struct TrackButtonLabel: View {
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

private struct TrackButton: View {
    let title: String
    let primary: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { TrackButtonLabel(title: title, primary: primary) }.buttonStyle(.plain)
    }
}
