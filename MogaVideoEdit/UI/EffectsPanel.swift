import SwiftUI
import AppKit
import CoreImage

/// MOGA: el panel de herramientas de la columna izquierda, como el de Premiere pero con miniaturas: cada
/// tarjeta muestra el efecto ya aplicado a una imagen de muestra. Por defecto es un árbol por categoría, como
/// en After Effects; con buscador, vista de miniaturas, doble clic (o "+") y arrastre hasta un clip.
/// Va en tres pestañas (efectos, texto y formas, y color): cada una lleva sus grupos.
/// Es una vista más del editor: llama a los mismos cambios que el inspector y lee el catálogo `FXLibrary`.
struct EffectsPanel: View {
    @ObservedObject var model: EditorModel
    /// MOGA: la pestaña del panel: efectos, texto y formas, o color.
    var tab: PanelLayout.LeftTab = .effects
    @State private var query = ""
    @State private var filter = "All"
    @State private var note: String?
    /// MOGA: árbol (como el "Effects & Presets" de AE) o miniaturas; se recuerda entre sesiones.
    @AppStorage("effectsPanel.layout") private var layoutRaw = PanelViewMode.tree.rawValue
    /// Categorías desplegadas del árbol, separadas por "|".
    @AppStorage("effectsPanel.openGroups") private var openRaw = ""

    fileprivate struct Item: Identifiable {
        let id: String
        let name: String
        let group: String
        let symbol: String
        let blurb: String
        var thumb: (() async -> CIImage)?
        let run: () -> String?              // devuelve un aviso (éxito o motivo de no aplicar)
        /// Sobre qué clip se puede soltar; `nil` = no se arrastra (añade un clip nuevo en el cabezal).
        var accepts: ((Clip, Project) -> Bool)? = nil
    }

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    private var mode: PanelViewMode { PanelViewMode(rawValue: layoutRaw) ?? .tree }

    var body: some View {
        VStack(spacing: 0) {
            header
            if mode == .grid { chips }
            list
            Hairline()
            footer
        }
        .background(Theme.panel)
        // MOGA: al cambiar de pestaña, el filtro de grupo puede no existir en la nueva.
        .onChange(of: tab) { _, _ in filter = "All" }
    }

    private var shown: [Item] {
        let groups = tab.panelGroups
        return items.filter { item in
            guard groups.contains(item.group) else { return false }
            if !query.isEmpty { return item.name.localizedCaseInsensitiveContains(query) || item.blurb.localizedCaseInsensitiveContains(query) }
            return mode == .tree || filter == "All" || item.group == filter
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Color.clear.frame(height: 0).id("fx-top")
                rows(shown)
                    .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 12)
            }
            .onAppear { DispatchQueue.main.async { proxy.scrollTo("fx-top", anchor: .top) } }
            .onChange(of: filter) { _, _ in proxy.scrollTo("fx-top", anchor: .top) }
            .onChange(of: query) { _, _ in proxy.scrollTo("fx-top", anchor: .top) }
            .onChange(of: layoutRaw) { _, _ in proxy.scrollTo("fx-top", anchor: .top) }
            // MOGA: al cambiar de pestaña, la lista es otra: arriba del todo, no donde se quedó la anterior.
            .onChange(of: tab) { _, _ in DispatchQueue.main.async { proxy.scrollTo("fx-top", anchor: .top) } }
        }
    }

    private func rows(_ all: [Item]) -> some View {
        LazyVStack(alignment: .leading, spacing: mode == .tree ? 1 : 14) {
            ForEach(tab.panelGroups, id: \.self) { group in
                section(group, all.filter { $0.group == group })
            }
            if all.isEmpty {
                Text("Nothing matches \"\(query)\".")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.textDim)
                    .frame(maxWidth: .infinity).padding(.top, 30)
            }
        }
    }

    @ViewBuilder
    private func section(_ group: String, _ members: [Item]) -> some View {
        if !members.isEmpty {
            if mode == .tree { branch(group, members) } else { gallery(group, members) }
        }
    }

    /// Una categoría del árbol. Con texto en el buscador, las que coinciden salen desplegadas.
    @ViewBuilder
    private func branch(_ group: String, _ members: [Item]) -> some View {
        let open = !query.isEmpty || openGroups.contains(group)
        TreeHeader(title: group, open: open) { toggle(group) }
        if open {
            ForEach(members) { EffectRow(item: $0, model: model, apply: apply) }
        }
    }

    private func gallery(_ group: String, _ members: [Item]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if filter == "All" || !query.isEmpty {
                Text(group.uppercased()).font(Theme.label()).kerning(1.2).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(members) { EffectCard(item: $0, model: model, apply: apply) }
            }
        }
    }

    private var openGroups: Set<String> { Set(openRaw.split(separator: "|").map(String.init)) }

    private func toggle(_ group: String) {
        guard query.isEmpty else { return }
        var set = openGroups
        if set.remove(group) == nil { set.insert(group) }
        openRaw = set.sorted().joined(separator: "|")
    }

    // MARK: - Piezas

    private var header: some View {
        HStack(spacing: 6) {
            search
            modeButton(.tree, symbol: "list.bullet.indent", help: "Tree view")
            modeButton(.grid, symbol: "square.grid.2x2", help: "Thumbnail view")
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
    }

    private func modeButton(_ value: PanelViewMode, symbol: String, help: String) -> some View {
        let on = mode == value
        return Button { layoutRaw = value.rawValue } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? Theme.onText : Theme.textDim)
                .frame(width: 28, height: 28)
                .background(on ? Theme.accent : Theme.field, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textDim)
            TextField(tab.panelSearch, text: $query)
                .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.text)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.textDim)
            }
        }
        .padding(.horizontal, 10).frame(height: 28)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 7))
    }

    /// MOGA: las categorías saltan de línea: ninguna queda cortada en el borde de la columna.
    private var chips: some View {
        WrapRow(spacing: 5) {
            ForEach(["All"] + tab.panelGroups, id: \.self) { chip($0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func chip(_ name: String) -> some View {
        let on = filter == name && query.isEmpty
        return Button { filter = name; query = "" } label: {
            Text(name)
                .font(.system(size: 10.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Theme.onText : Theme.textDim)
                .fixedSize()
                .padding(.horizontal, 9).frame(height: 22)
                .background(on ? Theme.accent : Theme.field, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        let count = picture.count
        let text: String
        if let note { text = note }
        else if count == 0 {
            text = model.selection.isEmpty
                ? "Drag an effect onto a clip, or select a clip and double-click it."
                : "Select a video, photo or solid."
        }
        else if count == 1, let c = model.project.clip(picture.first!) { text = "Applies to \(model.project.name(of: c))." }
        else { text = "Applies to \(count) selected clips." }
        return HStack(spacing: 6) {
            Image(systemName: count == 0 ? "cursorarrow.click" : "checkmark.circle").font(.system(size: 10.5))
            Text(text).lineLimit(2)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.textDim)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .onChange(of: model.selection) { _, _ in note = nil }
    }

    private func apply(_ item: Item) { note = item.run() ?? "\(item.name) applied." }

    // MARK: - Qué se aplica

    /// Clips elegidos que se pueden tocar: sin pistas bloqueadas y con imagen. El compositor no dibuja efectos en
    /// un título, así que un título no entra aquí.
    private var picture: Set<UUID> {
        let p = model.project
        return Set(p.unlocked(model.selection).filter { p.clip($0).map(\.isTransformable) ?? false })
    }

    /// Aplica un cambio a los clips elegidos que lo admiten. `onFootageOnly` para lo que el compositor no puede
    /// graduar: ni un sólido ni un título llevan grado de color (su color es el que se les pone).
    private func edit(_ name: String, onFootageOnly: Bool = false, _ change: @escaping (inout Clip) -> Void) -> () -> String? {
        { [model] in
            let p = model.project
            let ids = Set(p.unlocked(model.selection).filter { id in
                guard let c = p.clip(id) else { return false }
                return onFootageOnly ? (c.kind == .video || c.kind == .image) : c.isTransformable
            })
            guard !ids.isEmpty else {
                return onFootageOnly ? "Select a video or photo first." : "Select a video, photo or solid first."
            }
            model.mutate { q in for i in q.clips.indices where ids.contains(q.clips[i].id) { change(&q.clips[i]) } }
            return "\(name) applied to \(ids.count) clip\(ids.count == 1 ? "" : "s")."
        }
    }

    private func stylize(_ name: String, _ f: @escaping (inout Stylize) -> Void) -> () -> String? {
        edit(name) { c in
            var s = c.stylize ?? Stylize()
            s.on = true
            f(&s)
            c.stylize = s
        }
    }

    private func fx(_ def: FXDef) -> () -> String? {
        edit(def.name) { c in
            var list = c.fx ?? []
            if let i = list.firstIndex(where: { $0.kind == def.kind }) { list[i].on = true }
            else if let n = FXLibrary.newInstance(def.kind) { list.append(n) }
            c.fx = list
        }
    }

    private func transition(_ kind: TransitionKind) -> () -> String? {
        { [model] in
            let p = model.project
            let ids = Set(p.unlocked(model.selection).filter { id in
                guard let c = p.clip(id), c.kind != .audio else { return false }
                return p.previous(touching: c) != nil
            })
            guard !ids.isEmpty else { return "Select a clip that follows another one on its track." }
            model.setTransitions(into: ids) { $0 = Transition(kind: kind, duration: 0.5) }
            return "\(kind.label) added at the start of \(ids.count) clip\(ids.count == 1 ? "" : "s")."
        }
    }

    // MARK: - Catálogo del panel

    private static let onPicture: (Clip, Project) -> Bool = { c, _ in c.isTransformable }
    private static let onFootage: (Clip, Project) -> Bool = { c, _ in c.kind == .video || c.kind == .image }

    private var items: [Item] {
        var out: [Item] = []

        for (name, blurb, spec) in ShapeSpec.presets {
            out.append(Item(id: "sh/\(name)", name: name, group: "Shapes", symbol: spec.kind.symbol, blurb: blurb,
                            thumb: { Thumbs.shape(spec) },
                            run: { [model] in model.addShape(spec); return "\(name) added at the playhead." }))
        }

        for preset in TextAnim.Preset.allCases {
            out.append(Item(id: "tx/\(preset.rawValue)", name: preset.label, group: "Text", symbol: preset.symbol,
                            blurb: "Animates a selected title letter by letter.",
                            thumb: { Thumbs.text(preset) },
                            run: { [model] in
                                let p = model.project
                                let ids = Set(p.unlocked(model.selection).filter { p.clip($0)?.kind == .text })
                                guard !ids.isEmpty else { return "Select a title first." }
                                model.mutate { q in
                                    for i in q.clips.indices where ids.contains(q.clips[i].id) {
                                        var a = q.clips[i].text.animation ?? TextAnim()
                                        a.preset = preset
                                        q.clips[i].text.animation = a
                                    }
                                }
                                return "\(preset.label) added to \(ids.count) title\(ids.count == 1 ? "" : "s")."
                            }, accepts: { c, _ in c.kind == .text }))
        }

        for (name, blurb, spec) in ParticleSpec.presets {
            out.append(Item(id: "pt/\(name)", name: name, group: "Particles", symbol: "sparkles", blurb: blurb,
                            thumb: { Thumbs.particles(spec) },
                            run: { [model] in model.addParticles(spec); return "\(name) added at the playhead." }))
        }

        for kind in TransitionKind.allCases {
            out.append(Item(id: "tr/\(kind.rawValue)", name: kind.label, group: "Transitions", symbol: "rectangle.on.rectangle",
                            blurb: "Goes at the start of a clip that follows another.",
                            thumb: { Thumbs.transition(kind) }, run: transition(kind),
                            accepts: { c, p in c.kind != .audio && p.previous(touching: c) != nil }))
        }

        let stylizeItems: [(String, String, String, Stylize)] = [
            ("Vignette", "circle.dashed", "Darkens the edges.", Stylize(vignette: 55)),
            ("Film Grain", "circle.grid.3x3", "Moving film grain.", Stylize(grain: 45)),
            ("Chromatic Aberration", "camera.filters", "Splits red and blue like a cheap lens.", Stylize(aberration: 50)),
            ("Pixelate", "square.grid.3x3", "Big square pixels.", Stylize(pixelate: 35)),
            ("Glitch", "waveform.path", "Bands that jump sideways.", Stylize(glitch: 55)),
            ("Mirror", "rectangle.split.2x1", "Reflects one half over the other.", Stylize(mirror: .left)),
        ]
        for (name, sym, blurb, sample) in stylizeItems {
            out.append(Item(id: "st/\(name)", name: name, group: "Stylize", symbol: sym, blurb: blurb,
                            thumb: { StylizeEffects.apply(Thumbs.sample, sample, time: 1.3) },
                            run: stylize(name) { s in
                                if sample.vignette > 0 { s.vignette = max(s.vignette, sample.vignette) }
                                if sample.grain > 0 { s.grain = max(s.grain, sample.grain) }
                                if sample.aberration > 0 { s.aberration = max(s.aberration, sample.aberration) }
                                if sample.pixelate > 0 { s.pixelate = max(s.pixelate, sample.pixelate) }
                                if sample.glitch > 0 { s.glitch = max(s.glitch, sample.glitch) }
                                if sample.mirror != .none { s.mirror = sample.mirror }
                            }, accepts: Self.onPicture))
        }
        for pr in Stylize.presets {
            out.append(Item(id: "sp/\(pr.name)", name: pr.name, group: "Stylize", symbol: "wand.and.stars", blurb: "Stylize preset: several settings at once.",
                            thumb: { StylizeEffects.apply(Thumbs.sample, pr.value, time: 1.3) },
                            run: edit(pr.name) { $0.stylize = pr.value }, accepts: Self.onPicture))
        }

        for def in FXLibrary.all {
            out.append(Item(id: "fx/\(def.kind)", name: def.name, group: def.category.rawValue, symbol: def.symbol, blurb: def.blurb,
                            thumb: { FXLibrary.apply(FXLibrary.newInstance(def.kind)!, to: Thumbs.sample, time: 1.3) },
                            run: fx(def), accepts: Self.onPicture))
        }

        for look in BuiltInLook.all {
            out.append(Item(id: "lk/\(look.name)", name: look.name, group: "Looks", symbol: "camera.filters", blurb: "Colour look.",
                            thumb: { await Thumbs.look(look.name) },
                            run: edit(look.name, onFootageOnly: true) { c in
                                var g = c.grade ?? ColorGrade()
                                g.look = look.name
                                c.grade = g
                            }, accepts: Self.onFootage))
        }

        // El último booleano dice si el ajuste sólo admite material grabado: el compositor no gradúa un sólido
        // ni un título (su color es el que se les pone).
        let adjust: [(String, String, String, Bool, (inout Clip) -> Void)] = [
            ("Color", "circle.lefthalf.filled", "Colour wheels, exposure, contrast.", true, { $0.grade = $0.grade ?? ColorGrade() }),
            ("Hue/Saturation", "paintpalette", "Shift hue, saturation and lightness.", true, { $0.hueSaturation = $0.hueSaturation ?? HueSaturation() }),
            ("Levels", "slider.horizontal.3", "Black, white and midtone points.", true, { $0.levels = $0.levels ?? LevelsAdjust() }),
            ("Mask", "circle.square", "Keep or hide a shape of the picture.", false, { $0.mask = $0.mask ?? ClipMask() }),
            ("Green Screen", "person.crop.rectangle", "Key out a green or blue screen.", false, { $0.greenScreen = $0.greenScreen ?? ChromaKey() }),
            // MOGA: las que el motor ya sabía dibujar y aquí no se ofrecían.
            ("Vector Masks", "square.dashed", "Cut the picture with a drawn shape.", false, { $0.vectorMasks = ($0.vectorMasks ?? []).isEmpty ? [VectorMask()] : $0.vectorMasks }),
            ("Drop Shadow", "shadow", "A soft shadow under the picture.", false, { $0.dropShadow = $0.dropShadow ?? TextShadow() }),
            ("Blend", "circle.lefthalf.filled", "Mix the clip with what is under it.", false, { $0.blend = $0.blend ?? .normal }),
        ]
        for (name, sym, blurb, footageOnly, change) in adjust {
            out.append(Item(id: "ad/\(name)", name: name, group: "Adjust", symbol: sym, blurb: blurb, thumb: nil, run: edit(name, onFootageOnly: footageOnly, change),
                            accepts: footageOnly ? Self.onFootage : Self.onPicture))
        }
        return out
    }
}

// MARK: - Miniaturas

/// Imagen de muestra y miniaturas hechas con Core Image, una sola vez cada una y fuera del hilo principal.
private enum Thumbs {
    static let sample = FXSample.make(width: 200, height: 124)

    /// Una forma sobre el fondo oscuro de las miniaturas.
    static func shape(_ spec: ShapeSpec) -> CIImage {
        let fill = RGBA(r: 0.96, g: 0.72, b: 0.24, a: 1)
        guard let img = ShapeRenderer.image(spec, fill: fill, size: sample.extent.size) else { return back }
        return img.composited(over: back)
    }
    /// Partículas a mitad de vida sobre el fondo oscuro.
    static func particles(_ spec: ParticleSpec) -> CIImage {
        var s = spec
        s.prewarm = true
        let color = RGBA(r: 1, g: 0.78, b: 0.35, a: 1)
        let plan = ParticlePlan(spec: s, color: color, start: 0, canvas: sample.extent.size)
        guard let img = plan.image(at: 1.5) else { return back }
        return img.composited(over: back)
    }

    /// Cuatro letras con la animación a medias: las primeras ya puestas, las últimas por llegar.
    static func text(_ preset: TextAnim.Preset) -> CIImage {
        let size = sample.extent.size
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return back }
        let anim = TextAnim(preset: preset)
        let font = NSFont.systemFont(ofSize: 44, weight: .bold)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for (i, ch) in "MOGA".enumerated() {
            let pose = anim.pose([1, 0.8, 0.45, 0.15][i])
            let str = NSAttributedString(string: String(ch), attributes: [
                .font: font, .foregroundColor: NSColor(srgbRed: 0.96, green: 0.72, blue: 0.24, alpha: pose.alpha)])
            let box = str.size()
            let x = size.width / 2 - 2 * 40 + CGFloat(i) * 40 + pose.dx * 0.4
            let y = size.height / 2 - box.height / 2 + pose.dy * 0.4
            ctx.saveGState()
            ctx.translateBy(x: x + box.width / 2, y: y + box.height / 2)
            ctx.scaleBy(x: pose.scale, y: pose.scale)
            str.draw(at: CGPoint(x: -box.width / 2, y: -box.height / 2))
            ctx.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return back }
        return CIImage(cgImage: cg).composited(over: back)
    }

    private static var back: CIImage { CIImage(color: CIColor(red: 0.07, green: 0.05, blue: 0.11)).cropped(to: sample.extent) }

    /// El horneado del color vive en el hilo principal; el dibujo de la miniatura, no.
    static func look(_ name: String) async -> CIImage {
        let cube: Data? = await MainActor.run {
            var g = ColorGrade()
            g.look = name
            return GradeBaker.cube(for: g)
        }
        guard let cube else { return sample }
        return sample.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": GradeCube.dimension, "inputCubeData": cube])
    }

    /// La transición a medio camino: la imagen entrante sobre el fondo oscuro.
    static func transition(_ kind: TransitionKind) -> CIImage {
        let box = sample.extent
        switch kind {
        case .dissolve:
            return sample.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.5)]).composited(over: back)
        case .dipToBlack:
            return sample.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.3, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.3, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.3, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        default:
            // MOGA: el resto del juego de Deathcore, con su motor.
            return TransitionFX.apply(sample, kind: kind, progress: 0.5, canvas: box.size).composited(over: back)
        }
    }
}

private final class ThumbCache: @unchecked Sendable {
    static let shared = ThumbCache()
    private let context = CIContext()
    private let lock = NSLock()
    private var cache: [String: NSImage] = [:]

    func image(_ key: String, make: @escaping () async -> CIImage) async -> NSImage? {
        lock.lock(); let hit = cache[key]; lock.unlock()
        if let hit { return hit }
        return await Task.detached(priority: .utility) { [self] () -> NSImage? in
            let box = Thumbs.sample.extent
            let made = await make()
            guard let cg = context.createCGImage(made.cropped(to: box), from: box) else { return nil }
            let ns = NSImage(cgImage: cg, size: NSSize(width: 100, height: 62))
            lock.lock(); cache[key] = ns; lock.unlock()
            return ns
        }.value
    }
}

// MARK: - Tarjeta

private struct EffectCard: View {
    let item: EffectsPanel.Item
    let model: EditorModel
    let apply: (EffectsPanel.Item) -> Void
    @State private var hovered = false
    @State private var image: NSImage?
    @State private var flash = false
    @State private var lastTrigger = Date.distantPast

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Theme.field
                            Image(systemName: item.symbol).font(.system(size: 18)).foregroundStyle(Theme.textDim)
                        }
                    }
                }
                .frame(height: 62)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(hovered ? Theme.accent : Theme.stroke, lineWidth: hovered ? 1.5 : 1))

                Button { trigger() } label: {
                    Image(systemName: flash ? "checkmark" : "plus")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Theme.onText)
                        .frame(width: 20, height: 20)
                        .background(Theme.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(5)
                .opacity(hovered || flash ? 1 : 0)
                // Invisible pero pulsable: sin esto, un clic en la esquina de la miniatura aplicaba el efecto.
                .allowsHitTesting(hovered || flash)
            }
            Text(item.name)
                .font(.system(size: 11)).foregroundStyle(hovered ? Theme.text : Theme.textDim)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { trigger() }
        .modifier(EffectDraggable(item: item, model: model))
        .help(item.helpText)
        .task(id: item.id) {
            if let make = item.thumb { image = await ThumbCache.shared.image(item.id, make: make) }
        }
    }

    private func trigger() {
        // Un doble clic sobre el botón dispara su acción dos veces, y además la del doble clic de la tarjeta:
        // la segunda se come, para no aplicar el efecto tres veces.
        let now = Date()
        guard now.timeIntervalSince(lastTrigger) > 0.35 else { return }
        lastTrigger = now
        apply(item)
        flash = true
        Task { try? await Task.sleep(nanoseconds: 900_000_000); flash = false }
    }
}

// MARK: - Árbol

private enum PanelViewMode: String { case tree, grid }

private struct TreeHeader: View {
    let title: String
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .bold)).frame(width: 10)
                Image(systemName: open ? "folder.fill" : "folder").font(.system(size: 10.5))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(open ? Theme.text : Theme.textDim)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct EffectRow: View {
    let item: EffectsPanel.Item
    let model: EditorModel
    let apply: (EffectsPanel.Item) -> Void
    @State private var hovered = false
    @State private var flash = false
    @State private var lastTrigger = Date.distantPast

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: item.symbol).font(.system(size: 10)).frame(width: 14)
            Text(item.name).font(.system(size: 11.5)).lineLimit(1)
            Spacer(minLength: 0)
            addButton
        }
        .foregroundStyle(hovered ? Theme.text : Theme.textDim)
        .padding(.leading, 22).padding(.trailing, 4).frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 5).fill(hovered ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { trigger() }
        .modifier(EffectDraggable(item: item, model: model))
        .help(item.helpText)
    }

    private var addButton: some View {
        Button { trigger() } label: {
            Image(systemName: flash ? "checkmark" : "plus")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(Theme.onText)
                .frame(width: 16, height: 16)
                .background(Theme.accent, in: Circle())
        }
        .buttonStyle(.plain)
        .opacity(hovered || flash ? 1 : 0)
        .allowsHitTesting(hovered || flash)
    }

    private func trigger() {
        // Misma guarda que la tarjeta: botón y doble clic no deben aplicar dos veces.
        let now = Date()
        guard now.timeIntervalSince(lastTrigger) > 0.35 else { return }
        lastTrigger = now
        apply(item)
        flash = true
        Task { try? await Task.sleep(nanoseconds: 900_000_000); flash = false }
    }
}

private extension EffectsPanel.Item {
    var helpText: String {
        accepts == nil ? "\(blurb)\nDouble-click or press + to add it at the playhead."
            : "\(blurb)\nDrag onto a clip, or double-click to apply to the selected clip."
    }
}

// MARK: - Arrastre al timeline

/// MOGA: el efecto que se está arrastrando. Al portapapeles sólo va su id; el timeline lee de aquí
/// sobre qué clips vale y cómo se aplica (el mismo `run` del doble clic: un solo paso de deshacer).
@MainActor
struct EffectDrag {
    static let prefix = "mogaeffect:"
    static var current: EffectDrag?
    let id: String
    let accepts: (Clip, Project) -> Bool
    let apply: () -> String?
}

private struct EffectDraggable: ViewModifier {
    let item: EffectsPanel.Item
    let model: EditorModel

    @ViewBuilder
    func body(content: Content) -> some View {
        if let accepts = item.accepts {
            content.onDrag {
                // Un arrastre de Media anterior que no llegó a soltarse no debe confundirse con éste.
                model.dragPayload = nil
                EffectDrag.current = EffectDrag(id: item.id, accepts: accepts, apply: item.run)
                return NSItemProvider(object: (EffectDrag.prefix + item.id) as NSString)
            }
        } else {
            content
        }
    }
}

/// Fila que salta de línea cuando no cabe.
private struct WrapRow: Layout {
    var spacing: CGFloat

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += line + spacing
                line = 0
            }
            points.append(CGPoint(x: x, y: y))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            line = max(line, size.height)
        }
        return (points, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = arrange(subviews, width: bounds.width).points
        for (view, p) in zip(subviews, points) {
            view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }
}

/// MOGA: pestañas de la columna izquierda: Media, Effects, Texto y formas, y Color.
struct LeftPanelTabs: View {
    @ObservedObject var layout: PanelLayout
    var body: some View {
        // MOGA: con cuatro pestañas, la columna estrecha las deja con scroll en vez de cortarlas.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                tab(.media)
                tab(.effects)
                tab(.textShape)
                tab(.color)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
        }
        .frame(height: 28)
        .background(Theme.panel)
    }

    private func tab(_ value: PanelLayout.LeftTab) -> some View {
        let on = layout.leftTab == value
        return Button { layout.leftTab = value } label: {
            Text(value.panelTitle)
                .font(Theme.label(9)).kerning(1)
                .foregroundStyle(on ? Theme.text : Theme.textDim)
                .padding(.horizontal, 6).frame(height: 28)
                .overlay(alignment: .bottom) { Rectangle().fill(on ? Theme.accent : .clear).frame(height: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// MOGA: lo que lleva cada pestaña de la columna izquierda. El panel de herramientas va en tres:
/// la de efectos (efectos y distorsión), la de texto y formas, y la de color (estilo, color, looks y
/// ajustes). Lo que no está en ninguna de las tres se queda en la de efectos.
extension PanelLayout.LeftTab {
    var panelTitle: String {
        switch self {
        case .media: "MEDIA"
        case .effects: "EFFECTS"
        case .textShape: "TEXTO & SHAPES"
        case .color: "COLOR"
        }
    }

    /// Los grupos del panel de herramientas que lleva esta pestaña, en el orden en que se ven.
    var panelGroups: [String] {
        switch self {
        case .media: []
        case .effects: ["Blur & Sharpen", "Light & Glow", "Distort", "Retro", "Transitions", "Particles"]
        case .textShape: ["Shapes", "Text"]
        case .color: ["Stylize", "Color", "Looks", "Adjust"]
        }
    }

    /// Lo que se busca en esta pestaña.
    var panelSearch: String {
        switch self {
        case .media: "Search media"
        case .effects: "Search effects"
        case .textShape: "Search shapes and text"
        case .color: "Search color and adjustments"
        }
    }
}
