import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Split out of InspectorView.swift (no behaviour change): KeyframesCamLight
extension InspectorView {
    // MARK: - Universal Keyframe Helpers & After Effects Camera/Light Inspectors (MOGA)

    func animDiamondOrNil(for clips: [Clip], key: String, currentValue: Double) -> AnyView? {
        guard clips.count == 1, let c = clips.first else { return nil }
        return animKeyDiamond(for: c, key: key, currentValue: currentValue)
    }

    func syncAnimKey(_ clip: inout Clip, key: String, value: Double) {
        if clip.hasTrack(key) { clip.setKey(key, value, at: model.playhead) }
    }

    func animKeyDiamond(for clip: Clip, key: String, currentValue: Double) -> AnyView {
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

    @ViewBuilder func cameraClipSections(_ c: Clip) -> some View {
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

    @ViewBuilder func lightClipSections(_ c: Clip) -> some View {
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
