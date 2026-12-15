import AppKit

/// MOGA: qué propiedades se ven bajo cada capa (U, P, S, R, T de After Effects, o el chevron).
struct TrackReveal: Equatable {
    enum Mode: String, CaseIterable {
        case all, keyframed, position, scale, rotation, opacity

        /// Si el modo enseña la fila de esta propiedad (`.keyframed` depende de los clips, no de la clave).
        func shows(_ key: String) -> Bool {
            switch self {
            case .all, .keyframed: true
            case .position: ["x", "y", "posZ", "cam.posX", "cam.posY", "cam.posZ", "light.posX", "light.posY", "light.posZ"].contains(key)
            case .scale: key == AnimProp.scale.rawValue
            case .rotation: ["rotation", "rotX", "rotY", "cam.rotX", "cam.rotY", "cam.rotZ"].contains(key)
            case .opacity: key == AnimProp.opacity.rawValue
            }
        }
    }

    var modes: [UUID: Mode] = [:]

    var isEmpty: Bool { modes.isEmpty }
    func contains(_ trackID: UUID) -> Bool { modes[trackID] != nil }
}

/// Vertical arrangement of the timeline, shared by the canvas and the track headers.
struct TimelineLayout {
    static let ruler: CGFloat = 26
    static let zone: CGFloat = 26
    static let gap: CGFloat = 1
    static let divider: CGFloat = 9
    // MOGA: anchos de las columnas de la cabecera (los comparten las filas y la cabecera de columnas).
    static let headerInset: CGFloat = 6
    static let columnSpacing: CGFloat = 4
    /// Chevron (20) + etiqueta de color (4) + nombre de pista (26) y sus dos separaciones.
    static let layerColumn: CGFloat = 58
    /// Ojo/candado o M/S/candado.
    static let switchColumn: CGFloat = 68
    static let sourceColumn: CGFloat = 134
    static let threeDColumn: CGFloat = 22
    static let blurColumn: CGFloat = 20
    static let modeColumn: CGFloat = 60
    static let headerWidth: CGFloat = 456
    static let propRowHeight: CGFloat = 22

    struct Row {
        let track: Track
        let index: Int
        let y: CGFloat
        let height: CGFloat
    }

    /// MOGA: sub-fila desplegable estilo After Effects (Transformación y Keyframes) bajo una capa de vídeo.
    struct PropSpec {
        let key: String
        let label: String
        let unit: String
        let step: Double
        let scaleDisplay: Double   // 100 for normalized 0..1 / scale, 1 for degrees/px
        let range: ClosedRange<Double>
    }

    struct PropRow: Identifiable {
        let id: String
        let track: Track
        let spec: PropSpec
        let y: CGFloat
        let height: CGFloat
    }

    private(set) var rows: [Row] = []
    private(set) var propRows: [PropRow] = []
    /// The caption track's row, at the top, when the sequence has one.
    private(set) var captionY: CGFloat?
    private(set) var videoZoneY: CGFloat = 0
    private(set) var dividerY: CGFloat = 0
    private(set) var audioZoneY: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0

    /// Height everything except the track rows takes up.
    static let fixedHeight = zone * 2 + divider
    static let captionRow: CGFloat = 30

    /// Height the caption track takes above the video tracks (none without one).
    static func captionSpace(_ project: Project) -> CGFloat { project.captions == nil ? 0 : captionRow + gap }

    /// Propiedades de transformación desplegables para una pista de vídeo (2D, 3D, Cámara o Luz).
    static func propSpecs(for track: Track, in project: Project) -> [PropSpec] {
        guard track.kind == .video else { return [] }
        let clips = project.clips.filter { $0.trackID == track.id }
        if clips.contains(where: { $0.kind == .camera }) {
            return [
                PropSpec(key: "cam.posX", label: "Position X", unit: "px", step: 2, scaleDisplay: 1, range: -4000...4000),
                PropSpec(key: "cam.posY", label: "Position Y", unit: "px", step: 2, scaleDisplay: 1, range: -4000...4000),
                PropSpec(key: "cam.posZ", label: "Position Z", unit: "px", step: 4, scaleDisplay: 1, range: -6000...6000),
                PropSpec(key: "cam.fov",  label: "Zoom / FOV", unit: "°",  step: 0.5, scaleDisplay: 1, range: 10...120),
                PropSpec(key: "cam.rotX", label: "Rotation X", unit: "°",  step: 0.5, scaleDisplay: 1, range: -360...360),
                PropSpec(key: "cam.rotY", label: "Rotation Y", unit: "°",  step: 0.5, scaleDisplay: 1, range: -360...360),
                PropSpec(key: "cam.rotZ", label: "Rotation Z", unit: "°",  step: 0.5, scaleDisplay: 1, range: -360...360),
            ]
        }
        if clips.contains(where: { $0.kind == .light }) {
            return [
                PropSpec(key: "light.posX",      label: "Position X", unit: "px", step: 2, scaleDisplay: 1, range: -4000...4000),
                PropSpec(key: "light.posY",      label: "Position Y", unit: "px", step: 2, scaleDisplay: 1, range: -4000...4000),
                PropSpec(key: "light.posZ",      label: "Position Z", unit: "px", step: 4, scaleDisplay: 1, range: -6000...6000),
                PropSpec(key: "light.intensity", label: "Intensity",  unit: "%",  step: 0.02, scaleDisplay: 100, range: 0...5),
            ]
        }
        let is3D = clips.contains { $0.kind == .model3D || $0.layer3D?.is3D == true }
        var specs: [PropSpec] = [
            PropSpec(key: AnimProp.x.rawValue,        label: "Position X", unit: "%", step: 0.005, scaleDisplay: 100, range: -2...2),
            PropSpec(key: AnimProp.y.rawValue,        label: "Position Y", unit: "%", step: 0.005, scaleDisplay: 100, range: -2...2),
        ]
        if is3D {
            specs.append(PropSpec(key: AnimProp.posZ.rawValue, label: "Position Z", unit: "px", step: 3, scaleDisplay: 1, range: -3000...3000))
        }
        specs.append(PropSpec(key: AnimProp.scale.rawValue, label: "Scale", unit: "%", step: 0.01, scaleDisplay: 100, range: 0.05...8))
        if is3D {
            specs.append(PropSpec(key: AnimProp.rotX.rawValue, label: "Orientation X", unit: "°", step: 0.5, scaleDisplay: 1, range: -720...720))
            specs.append(PropSpec(key: AnimProp.rotY.rawValue, label: "Orientation Y", unit: "°", step: 0.5, scaleDisplay: 1, range: -720...720))
        }
        specs.append(PropSpec(key: AnimProp.rotation.rawValue, label: is3D ? "Rotation Z" : "Rotation", unit: "°", step: 0.5, scaleDisplay: 1, range: -1080...1080))
        specs.append(PropSpec(key: AnimProp.opacity.rawValue,  label: "Opacity",  unit: "%", step: 0.01, scaleDisplay: 100, range: 0...1))
        return specs
    }

    /// Las filas que se ven bajo una pista según lo que se haya pedido revelar.
    static func propSpecs(for track: Track, in project: Project, mode: TrackReveal.Mode) -> [PropSpec] {
        let specs = propSpecs(for: track, in: project)
        guard mode == .keyframed else { return specs.filter { mode.shows($0.key) } }
        let clips = project.clips.filter { $0.trackID == track.id }
        return specs.filter { spec in clips.contains { $0.anim?.track(spec.key)?.keys.isEmpty == false } }
    }

    /// Altura adicional que ocupan las capas desplegadas (para scroll vertical sincronizado).
    static func extraHeight(project: Project, expanded: TrackReveal) -> CGFloat {
        guard !expanded.isEmpty else { return 0 }
        var total: CGFloat = 0
        for t in project.videoTracks {
            guard let mode = expanded.modes[t.id] else { continue }
            total += CGFloat(propSpecs(for: t, in: project, mode: mode).count) * (propRowHeight + gap)
        }
        return total
    }

    init(project: Project, rowHeight: CGFloat, expanded: TrackReveal = TrackReveal()) {
        var y: CGFloat = 0
        if project.captions != nil {
            captionY = y
            y += Self.captionRow + Self.gap
        }
        videoZoneY = y
        y += Self.zone
        for (i, t) in project.videoTracks.enumerated().reversed() {
            rows.append(Row(track: t, index: i, y: y, height: rowHeight))
            y += rowHeight + Self.gap
            if let mode = expanded.modes[t.id] {
                for spec in Self.propSpecs(for: t, in: project, mode: mode) {
                    propRows.append(PropRow(
                        id: "\(t.id.uuidString):\(spec.key)",
                        track: t,
                        spec: spec,
                        y: y,
                        height: Self.propRowHeight
                    ))
                    y += Self.propRowHeight + Self.gap
                }
            }
        }
        dividerY = y
        y += Self.divider
        for (i, t) in project.audioTracks.enumerated() {
            rows.append(Row(track: t, index: i, y: y, height: rowHeight))
            y += rowHeight + Self.gap
        }
        audioZoneY = y
        y += Self.zone
        contentHeight = y
    }

    /// Vertical band (content coordinates) for a track id, including the "new track" placeholders.
    func band(for trackID: UUID) -> (y: CGFloat, height: CGFloat)? {
        if trackID == TrackToken.newVideo { return (videoZoneY + 2, Self.zone - 4) }
        if trackID == TrackToken.newAudio { return (audioZoneY + 2, Self.zone - 4) }
        guard let row = rows.first(where: { $0.track.id == trackID }) else { return nil }
        return (row.y, row.height)
    }
}

/// MOGA: un clip de la línea de tiempo para el lector de pantalla. La línea se dibuja entera en una sola vista,
/// así que sin esto el lector no encontraba nada: cada clip sale como un botón con su nombre y su sitio.
final class TimelineClipElement: NSAccessibilityElement {
    private let clipName: String
    private let clipDetail: String
    private let clipRect: NSRect
    private let host: NSView
    private let onPress: () -> Void

    init(host: NSView, name: String, detail: String, rect: NSRect, press: @escaping () -> Void) {
        self.clipName = name
        self.clipDetail = detail
        self.clipRect = rect
        self.host = host
        self.onPress = press
        super.init()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { clipName }
    override func accessibilityValue() -> Any? { clipDetail }
    override func accessibilityHelp() -> String? { "Select the clip" }
    override func accessibilityChildren() -> [Any]? { nil }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }

    /// El lector de pantalla la quiere en coordenadas de pantalla, no en las de la vista.
    override func accessibilityFrame() -> NSRect { host.convert(clipRect, to: nil) }
}

/// NSMenuItem that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, enabled: Bool = true, checked: Bool = false, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = enabled
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

enum Cursors {
    static let cut: NSCursor = {
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size, flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            guard let symbol = NSImage(systemSymbolName: "scissors", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return false }
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = .zero
            shadow.set()
            let s = symbol.size
            symbol.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }()
}
