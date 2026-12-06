import SwiftUI
import AppKit

/// MOGA: Sistema de interfaz modular estilo After Effects / Premiere Pro.
/// Permite organizar pestañas en los 3 docks (Izquierda, Centro, Derecha), activar el modo Dual Monitor
/// (Source Monitor + Program Monitor lado a lado), añadir/cerrar/mover pestañas y cambiar de Workspace en un clic.
enum WorkspacePanelKind: String, CaseIterable, Codable, Identifiable, Hashable {
    case media
    case effects
    case textShape
    case color
    case sourceMonitor
    case programMonitor
    case inspector
    case projectInfo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .media: "Media"
        case .effects: "Effects"
        case .textShape: "Text & Shapes"
        case .color: "Color"
        case .sourceMonitor: "Source"
        case .programMonitor: "Program"
        case .inspector: "Inspector"
        case .projectInfo: "Info"
        }
    }

    var symbol: String {
        switch self {
        case .media: "photo.on.rectangle.angled"
        case .effects: "sparkles"
        case .textShape: "textformat"
        case .color: "paintpalette"
        case .sourceMonitor: "play.rectangle"
        case .programMonitor: "tv"
        case .inspector: "slider.horizontal.3"
        case .projectInfo: "info.circle"
        }
    }
}

enum WorkspacePreset: String, CaseIterable, Identifiable {
    case editing = "Editing"
    case motion3D = "Motion / 3D"
    case color = "Color"
    case audio = "Audio"
    case dualMonitor = "Premiere Dual"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .editing: "film"
        case .motion3D: "cube.transparent"
        case .color: "paintpalette"
        case .audio: "waveform"
        case .dualMonitor: "rectangle.split.2x1"
        }
    }
}

enum DockSlot: String, CaseIterable {
    case left = "Left"
    case center = "Center"
    case right = "Right"
}

@MainActor
final class WorkspaceLayout: ObservableObject {
    static let shared = WorkspaceLayout()

    @Published var activePreset: WorkspacePreset = .editing
    @Published var leftTabs: [WorkspacePanelKind] = [.media, .effects, .textShape, .color]
    @Published var leftActive: WorkspacePanelKind = .media

    @Published var centerTabs: [WorkspacePanelKind] = [.programMonitor, .sourceMonitor]
    @Published var centerActive: WorkspacePanelKind = .programMonitor
    /// Modo Premiere Dual: muestra Source Monitor y Program Monitor lado a lado en el dock central.
    @Published var dualMonitor: Bool = false

    @Published var rightTabs: [WorkspacePanelKind] = [.inspector, .projectInfo]
    @Published var rightActive: WorkspacePanelKind = .inspector

    @Published var inspectorWidth: CGFloat = 296

    /// Asset actualmente cargado en el Source Monitor (estilo Premiere Pro).
    @Published var sourceAssetID: UUID?

    private init() {
        restore()
    }

    func apply(preset: WorkspacePreset) {
        activePreset = preset
        switch preset {
        case .editing:
            leftTabs = [.media, .effects, .textShape, .color]
            leftActive = .media
            centerTabs = [.programMonitor, .sourceMonitor]
            centerActive = .programMonitor
            dualMonitor = false
            rightTabs = [.inspector, .projectInfo]
            rightActive = .inspector
            PanelLayout.shared.showLibrary = true
            PanelLayout.shared.showInspector = true
        case .dualMonitor:
            leftTabs = [.media, .effects, .textShape]
            leftActive = .media
            centerTabs = [.sourceMonitor, .programMonitor]
            centerActive = .programMonitor
            dualMonitor = true
            rightTabs = [.inspector]
            rightActive = .inspector
            PanelLayout.shared.showLibrary = true
            PanelLayout.shared.showInspector = true
        case .motion3D:
            leftTabs = [.effects, .textShape, .media]
            leftActive = .effects
            centerTabs = [.programMonitor]
            centerActive = .programMonitor
            dualMonitor = false
            rightTabs = [.inspector, .projectInfo]
            rightActive = .inspector
            PanelLayout.shared.showLibrary = true
            PanelLayout.shared.showInspector = true
        case .color:
            leftTabs = [.color, .media]
            leftActive = .color
            centerTabs = [.programMonitor, .sourceMonitor]
            centerActive = .programMonitor
            dualMonitor = false
            rightTabs = [.inspector, .projectInfo]
            rightActive = .inspector
            PanelLayout.shared.showLibrary = true
            PanelLayout.shared.showInspector = true
        case .audio:
            leftTabs = [.media, .effects]
            leftActive = .media
            centerTabs = [.programMonitor, .sourceMonitor]
            centerActive = .programMonitor
            dualMonitor = false
            rightTabs = [.inspector]
            rightActive = .inspector
            PanelLayout.shared.showLibrary = true
            PanelLayout.shared.showInspector = true
            PanelLayout.shared.timelineHeight = max(PanelLayout.shared.timelineHeight, 340)
        }
        syncLegacyLeftTab()
        save()
    }

    func openInSourceMonitor(_ assetID: UUID) {
        sourceAssetID = assetID
        if !dualMonitor {
            if !centerTabs.contains(.sourceMonitor) {
                centerTabs.append(.sourceMonitor)
            }
            // En modo simple, activar Dual Monitor automáticamente si hay espacio o enfocar Source Monitor.
            dualMonitor = true
        }
        save()
    }

    func addTab(_ kind: WorkspacePanelKind, to slot: DockSlot) {
        switch slot {
        case .left:
            if !leftTabs.contains(kind) { leftTabs.append(kind) }
            leftActive = kind
            PanelLayout.shared.showLibrary = true
        case .center:
            if !centerTabs.contains(kind) { centerTabs.append(kind) }
            centerActive = kind
        case .right:
            if !rightTabs.contains(kind) { rightTabs.append(kind) }
            rightActive = kind
            PanelLayout.shared.showInspector = true
        }
        syncLegacyLeftTab()
        save()
    }

    func closeTab(_ kind: WorkspacePanelKind, in slot: DockSlot) {
        switch slot {
        case .left:
            guard leftTabs.count > 1 else { return }
            leftTabs.removeAll { $0 == kind }
            if leftActive == kind { leftActive = leftTabs.first ?? .media }
        case .center:
            guard centerTabs.count > 1 else { return }
            centerTabs.removeAll { $0 == kind }
            if centerActive == kind { centerActive = centerTabs.first ?? .programMonitor }
            if kind == .sourceMonitor { dualMonitor = false }
        case .right:
            guard rightTabs.count > 1 else { return }
            rightTabs.removeAll { $0 == kind }
            if rightActive == kind { rightActive = rightTabs.first ?? .inspector }
        }
        syncLegacyLeftTab()
        save()
    }

    func moveTab(_ kind: WorkspacePanelKind, from: DockSlot, to: DockSlot) {
        guard from != to else { return }
        addTab(kind, to: to)
        closeTab(kind, in: from)
    }

    func syncLegacyLeftTab() {
        switch leftActive {
        case .media: PanelLayout.shared.leftTab = .media
        case .effects: PanelLayout.shared.leftTab = .effects
        case .textShape: PanelLayout.shared.leftTab = .textShape
        case .color: PanelLayout.shared.leftTab = .color
        default: break
        }
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(leftTabs.map(\.rawValue), forKey: "ws.leftTabs")
        d.set(leftActive.rawValue, forKey: "ws.leftActive")
        d.set(centerTabs.map(\.rawValue), forKey: "ws.centerTabs")
        d.set(centerActive.rawValue, forKey: "ws.centerActive")
        d.set(dualMonitor, forKey: "ws.dualMonitor")
        d.set(rightTabs.map(\.rawValue), forKey: "ws.rightTabs")
        d.set(rightActive.rawValue, forKey: "ws.rightActive")
        d.set(Double(inspectorWidth), forKey: "ws.inspectorWidth")
    }

    private func restore() {
        let d = UserDefaults.standard
        if let arr = d.stringArray(forKey: "ws.leftTabs") {
            let parsed = arr.compactMap(WorkspacePanelKind.init(rawValue:))
            if !parsed.isEmpty { leftTabs = parsed }
        }
        if let raw = d.string(forKey: "ws.leftActive"), let k = WorkspacePanelKind(rawValue: raw), leftTabs.contains(k) {
            leftActive = k
        }
        if let arr = d.stringArray(forKey: "ws.centerTabs") {
            let parsed = arr.compactMap(WorkspacePanelKind.init(rawValue:))
            if !parsed.isEmpty { centerTabs = parsed }
        }
        if let raw = d.string(forKey: "ws.centerActive"), let k = WorkspacePanelKind(rawValue: raw), centerTabs.contains(k) {
            centerActive = k
        }
        dualMonitor = d.bool(forKey: "ws.dualMonitor")
        if let arr = d.stringArray(forKey: "ws.rightTabs") {
            let parsed = arr.compactMap(WorkspacePanelKind.init(rawValue:))
            if !parsed.isEmpty { rightTabs = parsed }
        }
        if let raw = d.string(forKey: "ws.rightActive"), let k = WorkspacePanelKind(rawValue: raw), rightTabs.contains(k) {
            rightActive = k
        }
        let iw = d.double(forKey: "ws.inspectorWidth")
        if iw >= 240 && iw <= 520 { inspectorWidth = CGFloat(iw) }
    }
}

/// Barra de pestañas estilo After Effects para cualquier dock (con botón `+` para añadir pestañas,
/// menú contextual para mover entre docks y `×` para cerrar).
struct DockTabBar: View {
    @ObservedObject var ws: WorkspaceLayout
    let slot: DockSlot
    let tabs: [WorkspacePanelKind]
    @Binding var active: WorkspacePanelKind
    var showDualToggle: Bool = false

    var body: some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(tabs) { tab in
                        let selected = active == tab && !(showDualToggle && ws.dualMonitor)
                        HStack(spacing: 4) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 10, weight: .medium))
                            Text(tab.title)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                            if tabs.count > 1 {
                                Button {
                                    ws.closeTab(tab, in: slot)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(Theme.textFaint)
                                }
                                .buttonStyle(.plain)
                                .opacity(selected ? 0.85 : 0.45)
                            }
                        }
                        .foregroundStyle(selected ? Theme.text : Theme.textDim)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selected ? Color(hex: 0xA78BFA).opacity(0.18) : Color.clear)
                        )
                        .overlay(alignment: .bottom) {
                            if selected {
                                Rectangle()
                                    .fill(Color(hex: 0xB794F4))
                                    .frame(height: 2)
                                    .padding(.horizontal, 4)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if showDualToggle && ws.dualMonitor { ws.dualMonitor = false }
                            active = tab
                            ws.syncLegacyLeftTab()
                        }
                        .contextMenu {
                            ForEach(DockSlot.allCases, id: \.self) { dest in
                                if dest != slot {
                                    Button("Move to \(dest.rawValue) Dock") { ws.moveTab(tab, from: slot, to: dest) }
                                }
                            }
                            if tabs.count > 1 {
                                Divider()
                                Button("Close Tab", role: .destructive) { ws.closeTab(tab, in: slot) }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            if showDualToggle {
                Button {
                    ws.dualMonitor.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Dual")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(ws.dualMonitor ? Color(hex: 0x38BDF8) : Theme.textDim)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(ws.dualMonitor ? Color(hex: 0x38BDF8).opacity(0.16) : Color.clear))
                }
                .buttonStyle(.plain)
                .help("Dual Monitor: Source | Program (Premiere Pro style)")
            }
            // Botón `+` estilo After Effects para añadir cualquier pestaña a este dock.
            Menu {
                ForEach(WorkspacePanelKind.allCases) { kind in
                    Button {
                        ws.addTab(kind, to: slot)
                    } label: {
                        Label(kind.title, systemImage: kind.symbol)
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add panel tab to \(slot.rawValue) dock")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Hairline(solid: true) }
    }
}

/// Selector compacto de Workspace para la barra superior (estilo Premiere Pro / After Effects).
struct WorkspaceSwitcher: View {
    @ObservedObject var ws: WorkspaceLayout

    var body: some View {
        Menu {
            ForEach(WorkspacePreset.allCases) { preset in
                Button {
                    ws.apply(preset: preset)
                } label: {
                    Label(preset.rawValue, systemImage: preset.symbol)
                }
            }
            Divider()
            Button("Reset Workspace") { ws.apply(preset: .editing) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: ws.activePreset.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(ws.activePreset.rawValue)
                    .font(.system(size: 11, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .opacity(0.7)
            }
            .foregroundStyle(Theme.textDim)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.ink.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.ink.opacity(0.08), lineWidth: 0.75))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Switch Workspace Layout (Editing, Premiere Dual, Motion / 3D, Color, Audio)")
    }
}

/// Panel compacto de información del proyecto y estadísticas (Info panel estilo After Effects).
struct ProjectInfoPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let p = model.project
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("PROJECT INFO")
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(1.1)
                    .foregroundStyle(Theme.textFaint)

                infoCard("Sequence") {
                    row("Resolution", "\(p.width) × \(p.height)")
                    row("Frame Rate", InspectorView.fpsLabel(p.fps))
                    row("Duration", Timecode.string(p.duration, fps: p.fps))
                    row("Color Space", p.isHDR ? "HDR (Rec.2020 HLG)" : "SDR (Rec.709)")
                }
                infoCard("Composition") {
                    row("Video Tracks", "\(p.videoTracks.count)")
                    row("Audio Tracks", "\(p.audioTracks.count)")
                    row("Total Clips", "\(p.clips.count)")
                    row("Media Assets", "\(p.assets.count)")
                    row("3D Camera", p.camera3D?.enabled == true ? "Active" : "Off")
                    row("3D Light", p.light3D?.enabled == true ? "Active" : "Off")
                }
                if let cid = model.selection.first, let clip = p.clips.first(where: { $0.id == cid }) {
                    infoCard("Selected Clip") {
                        row("Name", p.name(of: clip))
                        row("Type", clip.kind.rawValue)
                        row("Start", Timecode.string(clip.start, fps: p.fps))
                        row("Duration", Timecode.string(clip.duration, fps: p.fps))
                        row("Keyframes", "\(clip.keyTimes.count)")
                        row("Vector Masks", "\(clip.vectorMasks?.count ?? 0)")
                    }
                }
            }
            .padding(14)
        }
        .background(Theme.panel)
    }

    private func infoCard<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.text)
            VStack(spacing: 5) { content() }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.ink.opacity(0.07), lineWidth: 0.75))
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.textFaint)
            Spacer()
            Text(value).font(Theme.mono(11, .medium)).foregroundStyle(Theme.textDim)
        }
    }
}
