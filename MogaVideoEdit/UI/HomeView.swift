import SwiftUI
import AppKit

/// MOGA: Pantalla de inicio profesional estilo editor de estudio (DaVinci / After Effects / Premiere).
/// Permite abrir proyectos recientes (`.mogaproj` / `.room`), retomar pestañas abiertas, o crear
/// una nueva composición con presets de resolución y FPS.
struct HomeView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var themes = ThemeStore.shared
    @State private var search = ""
    @State private var customW = "1920"
    @State private var customH = "1080"
    @State private var customFPS: Double = 30
    @State private var showCustomForm = false
    @State private var dropHover = false

    private struct CompPreset: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let width: Int
        let height: Int
        let fps: Double
        let aspectLabel: String
        let accent: Color
    }

    private let presets: [CompPreset] = [
        CompPreset(id: "fhd", title: "Full HD 16:9", subtitle: "YouTube · Web", width: 1920, height: 1080, fps: 30, aspectLabel: "16:9", accent: Color(hex: 0xA3E635)),
        CompPreset(id: "4k", title: "4K UHD 16:9", subtitle: "Master · Cinema", width: 3840, height: 2160, fps: 30, aspectLabel: "16:9", accent: Color(hex: 0x38BDF8)),
        CompPreset(id: "reels", title: "Reels / TikTok", subtitle: "Vertical Social", width: 1080, height: 1920, fps: 30, aspectLabel: "9:16", accent: Color(hex: 0xC084FC)),
        CompPreset(id: "reels60", title: "4K Vertical 60", subtitle: "Ultra Smooth", width: 2160, height: 3840, fps: 60, aspectLabel: "9:16", accent: Color(hex: 0xF472B6)),
        CompPreset(id: "portrait", title: "Portrait 4:5", subtitle: "Instagram Feed", width: 1080, height: 1350, fps: 30, aspectLabel: "4:5", accent: Color(hex: 0xFB923C)),
        CompPreset(id: "square", title: "Square 1:1", subtitle: "Ads · Social", width: 1080, height: 1080, fps: 30, aspectLabel: "1:1", accent: Color(hex: 0x2DD4BF)),
    ]

    private var recents: [URL] {
        let list = workspace.active.recentProjects
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.deletingPathExtension().lastPathComponent.lowercased().contains(q)
            || $0.path.lowercased().contains(q)
        }
    }

    private var openTabsWithWork: [EditorModel] {
        workspace.tabs.filter { !$0.isBlank || $0.openPath != nil }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Hairline(vertical: true)
            mainCanvas
        }
        .background(Theme.bg)
        .overlay {
            if dropHover {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Theme.accent.opacity(0.06))
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropHover) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if EditorModel.isProjectFile(url) {
                                workspace.open(url)
                            } else {
                                workspace.createProject(width: 1920, height: 1080, fps: 30)
                                workspace.active.importFiles([url])
                            }
                        }
                    }
                }
            }
            return true
        }
        .id(themes.look)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand header
            HStack(spacing: 11) {
                if let img = NSImage(named: "AppIcon") {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [Color(hex: 0x4E2178), Color(hex: 0xA3E635)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 36, height: 36)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Moga Video Edit")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.text)
                    HStack(spacing: 5) {
                        Text("STUDIO")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.accent)
                        Text("· .mogaproj")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 22)

            // Primary actions
            VStack(spacing: 8) {
                Button {
                    workspace.createProject(width: 1920, height: 1080, fps: 30)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text("New Project")
                            .font(.system(size: 12.5, weight: .bold))
                        Spacer()
                        Text("⌘N")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .opacity(0.65)
                    }
                    .foregroundStyle(Color(hex: 0x0C0A12))
                    .padding(.horizontal, 13)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accent))
                }
                .buttonStyle(.plain)

                HomeSideButton(icon: "folder", title: "Open Project…", shortcut: "⌘O") {
                    workspace.active.openProject()
                }
                HomeSideButton(icon: "square.and.arrow.down", title: "Import Media to New…", shortcut: "⌘I") {
                    workspace.createProject(width: 1920, height: 1080, fps: 30)
                    workspace.active.showImportPanel()
                }
                if !workspace.active.isBlank || workspace.tabs.count > 1 {
                    HomeSideButton(icon: "play.rectangle.fill", title: "Return to Editor", shortcut: "⌘⇧H", highlighted: true) {
                        workspace.showHome = false
                    }
                }
            }
            .padding(.horizontal, 14)

            Divider().opacity(0.18).padding(.vertical, 18).padding(.horizontal, 14)

            // Open tabs quick switcher
            if !openTabsWithWork.isEmpty {
                Text("OPEN IN WORKSPACE")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
                VStack(spacing: 4) {
                    ForEach(openTabsWithWork, id: \.slot) { tab in
                        Button {
                            workspace.select(tab)
                            workspace.showHome = false
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(tab === workspace.active ? Theme.accent : Theme.ink.opacity(0.35))
                                    .frame(width: 6, height: 6)
                                Text(tab.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(tab.project.width)×\(tab.project.height)")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(Theme.textFaint)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.ink.opacity(0.04)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }

            Spacer(minLength: 16)

            // Studio engine status badge
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(Color(hex: 0x30D158)).frame(width: 6, height: 6)
                    Text("Engine Ready")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.textDim)
                }
                Text("Unified AE 3D · \(FXLibrary.all.count) GPU FX\n\(MCPTools.definitions.count) MCP Tools · ProRes / DNxHR / EXR")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Theme.textFaint)
                    .lineSpacing(2)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.bg.opacity(0.75)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1))
            .padding(14)
        }
        .frame(width: 256)
        .background(Theme.panel)
    }

    // MARK: - Main Canvas

    private var mainCanvas: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // Top header + search
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Projects & Compositions")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text("Create a new sequence, choose a format preset, or reopen a .mogaproj file.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textDim)
                    }
                    Spacer()
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                        TextField("Search recent projects…", text: $search)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.text)
                        if !search.isEmpty {
                            Button { search = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textFaint)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(width: 240, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ink.opacity(0.10), lineWidth: 1))
                }

                // New Composition Presets
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("NEW COMPOSITION")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.textDim)
                        Spacer()
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) { showCustomForm.toggle() }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "slider.horizontal.3").font(.system(size: 10.5))
                                Text("Custom Size…").font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(showCustomForm ? Theme.accent : Theme.textDim)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.ink.opacity(showCustomForm ? 0.12 : 0.05)))
                        }
                        .buttonStyle(.plain)
                    }

                    if showCustomForm {
                        customCompBar
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 220), spacing: 12)], spacing: 12) {
                        ForEach(presets) { p in
                            PresetCard(title: p.title, subtitle: p.subtitle, width: p.width, height: p.height,
                                       fps: p.fps, aspectLabel: p.aspectLabel, accent: p.accent) {
                                workspace.createProject(width: p.width, height: p.height, fps: p.fps)
                            }
                        }
                    }
                }

                // Recent Projects
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("RECENT PROJECTS")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.textDim)
                        if !recents.isEmpty {
                            Text("\(recents.count)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(Theme.textFaint)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Theme.ink.opacity(0.08)))
                        }
                        Spacer()
                        if !workspace.active.recentProjects.isEmpty {
                            Button("Clear Recents") {
                                workspace.active.clearRecents()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.textFaint)
                        }
                    }

                    if recents.isEmpty {
                        emptyRecentsView
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 14)], spacing: 14) {
                            ForEach(recents, id: \.self) { url in
                                RecentProjectCard(url: url, onOpen: {
                                    workspace.open(url)
                                }, onReveal: {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                })
                            }
                        }
                    }
                }
            }
            .padding(28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var customCompBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text("W").font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundStyle(Theme.textFaint)
                TextField("1920", text: $customW)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .frame(width: 64)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
            }
            HStack(spacing: 6) {
                Text("H").font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundStyle(Theme.textFaint)
                TextField("1080", text: $customH)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .frame(width: 64)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
            }
            HStack(spacing: 4) {
                Text("FPS").font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundStyle(Theme.textFaint)
                ForEach([24.0, 25.0, 30.0, 60.0], id: \.self) { f in
                    Button("\(Int(f))") { customFPS = f }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(customFPS == f ? Color(hex: 0x0C0A12) : Theme.textDim)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(customFPS == f ? Theme.accent : Theme.bg))
                }
            }
            Spacer()
            Button("Create Composition") {
                let w = max(128, min(7680, Int(customW) ?? 1920))
                let h = max(128, min(7680, Int(customH) ?? 1080))
                workspace.createProject(width: w, height: h, fps: customFPS)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(Color(hex: 0x0C0A12))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.accent))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.ink.opacity(0.12), lineWidth: 1))
    }

    private var emptyRecentsView: some View {
        VStack(spacing: 10) {
            Image(systemName: "film.stack")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.textFaint)
            Text(search.isEmpty ? "No recent projects yet" : "No projects match “\(search)”")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("Start from a preset above, open an existing .mogaproj file, or drop media anywhere here.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textDim)
            Button("Open .mogaproj…") { workspace.active.openProject() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.ink.opacity(0.12), lineWidth: 1))
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel.opacity(0.65)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ink.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

private struct HomeSideButton: View {
    let icon: String
    let title: String
    let shortcut: String
    var highlighted = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(highlighted ? Theme.accent : (hover ? Theme.text : Theme.textDim))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(highlighted ? Theme.text : (hover ? Theme.text : Theme.textDim))
                Spacer()
                Text(shortcut)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(highlighted ? Theme.accent.opacity(hover ? 0.18 : 0.11) : (hover ? Theme.raised : Theme.ink.opacity(0.03))))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(highlighted ? Theme.accent.opacity(0.35) : Theme.ink.opacity(hover ? 0.14 : 0.06), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct PresetCard: View {
    let title: String
    let subtitle: String
    let width: Int
    let height: Int
    let fps: Double
    let aspectLabel: String
    let accent: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    let ratio = CGFloat(width) / CGFloat(max(1, height))
                    let boxW: CGFloat = ratio >= 1 ? 26 : max(14, 24 * ratio)
                    let boxH: CGFloat = ratio >= 1 ? max(14, 26 / ratio) : 24
                    ZStack {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(accent.opacity(hover ? 1 : 0.75), lineWidth: 1.5)
                            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(accent.opacity(0.12)))
                            .frame(width: boxW, height: boxH)
                    }
                    .frame(width: 30, height: 26, alignment: .leading)
                    Spacer()
                    Text(aspectLabel)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.14)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("\(width)×\(height) · \(Int(fps)) fps")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Theme.textDim)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? Theme.raised : Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(hover ? accent.opacity(0.55) : Theme.ink.opacity(0.09), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

private struct RecentProjectCard: View {
    let url: URL
    let onOpen: () -> Void
    let onReveal: () -> Void
    @State private var hover = false

    private var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    private var ext: String { url.pathExtension.lowercased() }
    private var metaText: String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "Missing file" }
        let mod = (attrs[.modificationDate] as? Date).map {
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .abbreviated
            return f.localizedString(for: $0, relativeTo: Date())
        } ?? ""
        let size = (attrs[.size] as? Int64).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        return [mod, size].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 10) {
                // Visual project preview header
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [Color(hex: 0x261542), Color(hex: 0x13101C)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    HStack {
                        Image(systemName: exists ? "film.stack.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(exists ? Theme.ink.opacity(0.65) : Theme.alert)
                        Spacer()
                        Text(".\(ext)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(ext == "mogaproj" ? Color(hex: 0x0C0A12) : Theme.textDim)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(ext == "mogaproj" ? Theme.accent : Theme.ink.opacity(0.12)))
                    }
                    .padding(12)
                }
                .frame(height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2, reservesSpace: true)
                        .truncationMode(.middle)
                        .help(url.lastPathComponent)
                    Text(metaText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(exists ? Theme.textDim : Theme.alert)
                    Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 4)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover ? Theme.raised : Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(hover ? Theme.accent.opacity(0.55) : Theme.ink.opacity(0.09), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .contextMenu {
            Button("Open Project") { onOpen() }
            Button("Reveal in Finder") { onReveal() }
        }
    }
}
