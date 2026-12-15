import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Split out of InspectorView.swift (no behaviour change): Effects
extension InspectorView {
    // MARK: Effects

    /// A clip's effect changed while dragging a slider (one undo step when it settles).
    func liveEffect(_ id: UUID, _ body: @escaping (inout Clip) -> Void) {
        model.live(autoCommit: false) { p in if let i = p.index(of: id) { body(&p.clips[i]) } }
    }

    func effect(_ id: UUID, _ body: @escaping (inout Clip) -> Void) {
        model.mutate { p in if let i = p.index(of: id) { body(&p.clips[i]) } }
    }

    /// The same, for every clip in `ids` (one undo step).
    func effect(_ ids: Set<UUID>, _ body: @escaping (inout Clip) -> Void) {
        model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { body(&p.clips[i]) } }
    }

    func liveEffect(_ ids: Set<UUID>, _ body: @escaping (inout Clip) -> Void) {
        model.live(autoCommit: false) { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { body(&p.clips[i]) } }
    }

    /// MOGA: cambia un efecto del catálogo (el de ese tipo) en cada clip elegido que lo tenga.
    func fxEdit(_ ids: Set<UUID>, kind: String, live: Bool, _ change: @escaping (inout FXInstance) -> Void) {
        let body: (inout Clip) -> Void = { clip in
            guard var list = clip.fx, let i = list.firstIndex(where: { $0.kind == kind }) else { return }
            change(&list[i])
            clip.fx = list
        }
        if live { liveEffect(ids, body) } else { effect(ids, body) }
    }

    @ViewBuilder func fxCard(_ inst: FXInstance, clips: [Clip], done: @escaping (Bool) -> Void) -> some View {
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
    @ViewBuilder func effectSections(_ clips: [Clip]) -> some View {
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
    func addEffectButton(_ clips: [Clip], sound: [Clip] = []) -> AddEffectButton {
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
    func toggleRamp(_ clip: Clip, ids: Set<UUID>) {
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

    func applySpeed(_ speed: Double, ids: Set<UUID>) {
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
    @ViewBuilder func shapeRows(_ c: Clip, _ sh: ShapeSpec) -> some View {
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
    func vectorMaskEdit(_ ids: Set<UUID>, _ index: Int, live: Bool = true,
                                _ change: @escaping (inout VectorMask) -> Void) {
        let body: (inout Clip) -> Void = { clip in
            guard var list = clip.vectorMasks, index < list.count else { return }
            change(&list[index])
            clip.vectorMasks = list
        }
        if live { liveEffect(ids, body) } else { effect(ids, body) }
    }
    /// MOGA: las filas de una máscara vectorial: su forma, cómo se combina con las anteriores y sus medidas.
    @ViewBuilder func vectorMaskRows(_ ids: Set<UUID>, _ index: Int, _ m: VectorMask, singleClip: Clip? = nil) -> some View {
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
    func attachMenu(_ id: UUID, _ others: [Clip]) -> some View {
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
    @ViewBuilder func trackSection(_ c: Clip) -> some View {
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
    @ViewBuilder func motionBlurSection(_ clips: [Clip]) -> some View {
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
    @ViewBuilder func motionBlurSettingsSection() -> some View {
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

    @ViewBuilder func layer3DSection(_ clips: [Clip]) -> some View {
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
    @ViewBuilder func parentRow(_ c: Clip) -> some View {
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
    func parentCandidates(_ c: Clip) -> [Clip] {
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
    @ViewBuilder func matteSection(_ clips: [Clip]) -> some View {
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
    func matteCandidates(_ c: Clip) -> [Clip] {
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

    func setMatte(_ id: UUID, _ mate: UUID?, _ modo: MatteMode?) {
        model.mutate { q in
            guard let i = q.index(of: id) else { return }
            q.clips[i].matteClipID = mate
            q.clips[i].matteMode = mate == nil ? nil : (modo ?? .alpha)
        }
    }

    func setParent(_ id: UUID, _ padre: UUID?) {
        model.mutate { q in
            guard let i = q.index(of: id) else { return }
            var l = q.clips[i].layer3D ?? Layer3D()
            l.parentID = padre
            if padre != nil { l.is3D = true }
            q.clips[i].layer3D = l
        }
    }

    @ViewBuilder func blendSection(_ clips: [Clip]) -> some View {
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
    static let transformKeyProps: Set<AnimProp> = [.x, .y, .scale, .rotation, .opacity]

    @ViewBuilder func keyframeSection(_ c: Clip, excluding hidden: Set<AnimProp> = []) -> some View {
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

    @ViewBuilder func transformSection(_ clips: [Clip]) -> some View {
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
    @ViewBuilder func transitionSection(_ clips: [Clip]) -> some View {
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

    @ViewBuilder func transitionRows(_ label: String, cuts: [(into: Clip, from: Clip)], first: (into: Clip, from: Clip)) -> some View {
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

    @ViewBuilder func fadeSection(_ title: String, _ clips: [Clip]) -> some View {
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

    @ViewBuilder func colorSection(_ clips: [Clip]) -> some View {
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

    func runColorMatch(_ ids: [UUID], to reference: ColorMatch.Reference) {
        Task { @MainActor in
            do { _ = try await model.colorMatch(ids, to: reference) }
            catch { model.importError = error.localizedDescription }
        }
    }
    func chooseReferencePicture() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Match"
        panel.message = "Choose the picture whose colors these clips should match."
        return panel.runModal() == .OK ? panel.url : nil
    }
    func chooseCube() -> String? {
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

    @ViewBuilder func textSection(_ c: Clip) -> some View {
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
    @ViewBuilder func textOutlineSection(_ c: Clip, update: @escaping (@escaping (inout TextStyle) -> Void) -> Void) -> some View {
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
    @ViewBuilder func textAnimSection(_ c: Clip) -> some View {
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
    @ViewBuilder func particleRows(_ c: Clip, _ sp: ParticleSpec) -> some View {
        let id = c.id
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout ParticleSpec) -> Void) -> Void = { body in
            liveEffect([id]) { clip in if var s = clip.particles { body(&s); clip.particles = s } }
        }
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
    @ViewBuilder func textShadowSection(_ c: Clip, update: @escaping (@escaping (inout TextStyle) -> Void) -> Void) -> some View {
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
    func titleRow<Control: View>(_ label: String, icon: String, @ViewBuilder control: () -> Control) -> some View {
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
    func titleColorRow(_ label: String, icon: String, color: RGBA, dim: Bool, set: @escaping (RGBA) -> Void) -> some View {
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
    @ViewBuilder func textTransformSection(_ c: Clip) -> some View {
        let w = Double(model.project.width), h = Double(model.project.height)
        let centred = abs(c.text.x - 0.5) < 1e-6 && abs(c.text.y - 0.5) < 1e-6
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
    @ViewBuilder func alignBar(for ids: [UUID]) -> some View {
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

    func alignRefButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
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

    func alignIconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        AlignIconButton(symbol: symbol, help: help, action: action)
    }

}
