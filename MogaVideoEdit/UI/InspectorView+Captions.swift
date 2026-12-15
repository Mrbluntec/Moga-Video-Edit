import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Split out of InspectorView.swift (no behaviour change): Captions
extension InspectorView {
    // MARK: Captions

    /// The picked caption's words, to retype, and the style every caption shares.
    @ViewBuilder var captionSection: some View {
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
    func captionColorRow(_ label: String, icon: String, on: Bool?, color: RGBA, toggle: ((inout CaptionStyle) -> Void)? = nil,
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

    static let sizes: [(String, Int, Int)] = [
        ("4K  3840 × 2160", 3840, 2160),
        ("1440p  2560 × 1440", 2560, 1440),
        ("1080p  1920 × 1080", 1920, 1080),
        ("720p  1280 × 720", 1280, 720),
        ("Vertical  1080 × 1920", 1080, 1920),
        ("Vertical 4K  2160 × 3840", 2160, 3840),
        ("Square  1080 × 1080", 1080, 1080),
    ]

    /// MOGA: la luz 3D de la secuencia: dónde está y how strong ilumina.
    @ViewBuilder func lightSection() -> some View {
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
    @ViewBuilder func cameraSection() -> some View {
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

    @ViewBuilder var sequenceSection: some View {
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

}
