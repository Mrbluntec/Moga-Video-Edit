import AppKit
import Foundation

/// The app around the cut: the panels, the projects, the settings and Magic. What an agent needs to
/// drive the editor itself, not only the timeline.
@MainActor
enum MCPApp {
    // MARK: The window

    /// What the window shows right now.
    static func uiJSON(_ model: EditorModel) -> Any {
        let layout = PanelLayout.shared
        let p = model.project
        let selection = model.selection.compactMap { id -> [String: Any]? in
            guard let c = p.clip(id) else { return nil }
            return ["id": c.id.uuidString, "name": p.name(of: c), "kind": c.kind.rawValue,
                    "track": MCPTools.trackName(c.trackID, p)]
        }
        // La caché de cuadros del visor (la barra verde).
        let cache = model.engine.frameCache
        let previewCache: [String: Any] = [
            "frames": cache?.count ?? 0,
            "total_frames": Int((p.duration * p.fps).rounded(.up)),
            "ranges": (cache?.ranges() ?? []).map { [($0.start * 1000).rounded() / 1000, ($0.end * 1000).rounded() / 1000] },
            "disk_frames": cache?.diskCount ?? 0,
            "disk_ranges": (cache?.ranges(onDisk: true) ?? []).map { [($0.start * 1000).rounded() / 1000, ($0.end * 1000).rounded() / 1000] },
        ]
        return [
            "preview_cache": previewCache,
            "timeline_zoom": Double(model.view.pps),
            "thumbnails": model.thumbnails,
            "snapping": model.snapping,
            "sticky_edges": model.sticky,
            "skimming": model.skimming,
            "audio_scrubbing": model.audioScrub,
            "viewer_fullscreen": model.viewerOnly,
            "left_tab": layout.leftTab.rawValue,
            "show_library": layout.showLibrary,
            "show_inspector": layout.showInspector,
            "workspace_preset": WorkspaceLayout.shared.activePreset.rawValue,
            "show_safe_margins": model.showSafeMargins,
            "show_social_safe": model.showSocialSafe,
            "show_thirds_grid": model.showThirdsGrid,
            "show_center_crosshair": model.showCenterCrosshair,
            "viewport_3d_view": model.viewport3DView.rawValue,
            "pen_tool": model.penToolActive,
            "preview_resolution": model.previewResolution.rawValue,
            "show_layer_controls": model.showLayerControls,
            "show_transparency_grid": model.showTransparencyGrid,
            "show_home": Workspace.shared.showHome,
            "expanded_tracks": model.view.expandedTracks.modes.keys.compactMap { id -> String? in
                guard let idx = p.videoTracks.firstIndex(where: { $0.id == id }) else { return nil }
                return "V\(idx + 1)"
            }.sorted(),
            "theme": ThemeStore.shared.theme.rawValue,
            "time_style": ThemeStore.shared.timeStyle.rawValue,
            "selection": selection,
            "playhead": n(model.playhead),
            "tabs": tabsJSON(),
            "magic": magicJSON(),
        ]
    }

    /// The projects open in tabs.
    static func tabsJSON() -> [[String: Any]] {
        Workspace.shared.tabs.map { t in
            ["title": t.title, "path": t.openPath ?? NSNull(), "dirty": t.isDirty,
             "clips": t.project.clips.count] as [String: Any]
        }
    }

    /// Changes what the window shows. Only what comes in is changed.
    static func applyUI(_ args: [String: Any], _ model: EditorModel) throws {
        let layout = PanelLayout.shared
        if let z = (args["timeline_zoom"] as? NSNumber)?.doubleValue { model.setZoom(CGFloat(z)) }
        if args["zoom_to_fit"] as? Bool == true { model.zoomToFit() }
        if let b = args["thumbnails"] as? Bool { model.thumbnails = b }
        if let b = args["snapping"] as? Bool { model.snapping = b }
        if let b = args["sticky_edges"] as? Bool { model.sticky = b }
        if let b = args["skimming"] as? Bool { model.skimming = b }
        if let b = args["audio_scrubbing"] as? Bool { model.audioScrub = b }
        if let b = args["viewer_fullscreen"] as? Bool, b != model.viewerOnly { model.toggleViewerFullScreen() }
        if let t = args["tab"] as? String {
            guard let tab = PanelLayout.LeftTab(rawValue: t) else {
                throw MCPToolError("tab is one of: media, effects, textShape, color.")
            }
            if let kind = WorkspacePanelKind(rawValue: t) { WorkspaceLayout.shared.addTab(kind, to: .left) }
            layout.leftTab = tab
        }
        if let b = args["show_library"] as? Bool { layout.showLibrary = b }
        if let b = args["show_inspector"] as? Bool { layout.showInspector = b }
        if let list = args["select"] as? [String] {
            var ids: Set<UUID> = []
            for s in list {
                guard let id = UUID(uuidString: s), model.project.clip(id) != nil else {
                    throw MCPToolError("No clip with id \(s). get_project has them.")
                }
                ids.insert(id)
            }
            model.selection = ids
        }
        if let t = args["time_style"] as? String {
            guard let ts = TimeStyle(rawValue: t) else {
                throw MCPToolError("time_style is one of: \(TimeStyle.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            ThemeStore.shared.timeStyle = ts
        }
        if let b = args["show_safe_margins"] as? Bool { model.showSafeMargins = b }
        if let b = args["show_social_safe"] as? Bool { model.showSocialSafe = b }
        if let b = args["show_thirds_grid"] as? Bool { model.showThirdsGrid = b }
        if let b = args["show_center_crosshair"] as? Bool { model.showCenterCrosshair = b }
        if let b = args["pen_tool"] as? Bool { model.penToolActive = b }
        if let r = args["preview_resolution"] as? String {
            guard let res = PreviewResolution(rawValue: r.lowercased()) else {
                throw MCPToolError("preview_resolution is one of: full, half, third, quarter.")
            }
            model.previewResolution = res
        }
        if let b = args["show_layer_controls"] as? Bool { model.showLayerControls = b }
        if let b = args["show_transparency_grid"] as? Bool { model.showTransparencyGrid = b }
        if let b = args["show_home"] as? Bool { Workspace.shared.showHome = b }
        if let list = args["expanded_tracks"] as? [String] {
            var next = TrackReveal()
            for label in list {
                let s = label.trimmingCharacters(in: .whitespaces).uppercased()
                if s.hasPrefix("V"), let n = Int(s.dropFirst()), n >= 1, n <= model.project.videoTracks.count {
                    next.modes[model.project.videoTracks[n - 1].id] = .all
                } else if let id = UUID(uuidString: label), model.project.videoTracks.contains(where: { $0.id == id }) {
                    next.modes[id] = .all
                } else {
                    throw MCPToolError("Unknown video track '\(label)'. Use V1, V2, …")
                }
            }
            model.view.expandedTracks = next
            model.clampView()
        }
        if let v = args["viewport_3d_view"] as? String {
            let key = v.lowercased().replacingOccurrences(of: " ", with: "")
            let match: Viewport3DView? = switch key {
            case "active", "activecamera", "activecam": .active
            case "custom", "customorbit", "customview(orbit)", "3dorbit", "orbit": .customOrbit
            case "front": .front
            case "top": .top
            case "left": .left
            case "right": .right
            default: Viewport3DView.allCases.first { $0.rawValue.lowercased() == v.lowercased() }
            }
            guard let match else {
                throw MCPToolError("viewport_3d_view is one of: active, customOrbit, front, top, left, right.")
            }
            model.viewport3DView = match
        }
        if args["reset_3d_viewport"] as? Bool == true { model.reset3DViewport() }
        if let wp = args["workspace_preset"] as? String {
            let key = wp.lowercased().replacingOccurrences(of: " ", with: "")
            guard let preset = WorkspacePreset.allCases.first(where: {
                $0.rawValue.lowercased() == wp.lowercased() ||
                $0.rawValue.lowercased().replacingOccurrences(of: " ", with: "") == key
            }) else {
                throw MCPToolError("workspace_preset is one of: \(WorkspacePreset.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            WorkspaceLayout.shared.apply(preset: preset)
        }
    }

    // MARK: Projects

    /// A new, empty project in a new tab (optionally with width, height and fps preset).
    static func newProject(_ args: [String: Any], _ model: EditorModel) -> [String: Any] {
        let w = (args["width"] as? Int) ?? (args["width"] as? Double).map(Int.init)
        let h = (args["height"] as? Int) ?? (args["height"] as? Double).map(Int.init)
        let fps = (args["fps"] as? Double) ?? (args["fps"] as? Int).map(Double.init)
        if let w, let h {
            Workspace.shared.createProject(width: w.clamped(to: 64...8192), height: h.clamped(to: 64...8192), fps: fps ?? 30)
        } else {
            model.newProject()
            if let fps {
                let active = Workspace.shared.active
                active.mutate { $0.fps = max(1, min(120, fps)) }
            }
        }
        let active = Workspace.shared.active
        return ["tab": active.title,
                "width": active.project.width,
                "height": active.project.height,
                "fps": active.project.fps]
    }

    /// Opens a project file: in front if it's already open, else in the tab in front when that's
    /// empty, else in a new one.
    static func openProject(_ args: [String: Any]) throws -> [String: Any] {
        guard let path = args["path"] as? String, !path.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw MCPToolError("path is needed: the project file to open.")
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MCPToolError("There's no file at \(url.path).")
        }
        Workspace.shared.open(url)
        let active = Workspace.shared.active
        let standard = url.standardizedFileURL.path
        guard active.openPath == standard else {
            throw MCPToolError("Couldn't open \(url.lastPathComponent).")
        }
        return ["title": active.title, "path": standard]
    }

    /// Where an agent may write: nothing hidden and nothing in ~/Library, symlinks followed.
    private static func checkWritable(_ url: URL) throws {
        var base = url.standardizedFileURL, rest: [String] = []
        while !FileManager.default.fileExists(atPath: base.path), base.path != "/" {
            rest.insert(base.lastPathComponent, at: 0)
            base.deleteLastPathComponent()
        }
        let real = rest.reduce(base.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").resolvingSymlinksInPath().path.lowercased()
        for u in [url.standardizedFileURL, real] {
            if u.pathComponents.contains(where: { $0.hasPrefix(".") }) || (u.path.lowercased() + "/").hasPrefix(library + "/") {
                throw MCPToolError("Agents can't write to hidden files or folders, or inside ~/Library.")
            }
        }
    }

    /// An existing file is only replaced when it already is a project.
    private static func checkReplaceable(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard (try? JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: url))) != nil else {
            throw MCPToolError("\(url.lastPathComponent) already exists and isn't a project; it won't be overwritten.")
        }
    }

    /// Saves the project to a path, overwriting a project that's there.
    static func saveProjectAs(_ args: [String: Any], _ model: EditorModel) throws -> [String: Any] {
        guard let path = args["path"] as? String, !path.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw MCPToolError("path is needed: where to save the project.")
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard ["mogaproj", "room"].contains(url.pathExtension.lowercased()) else {
            throw MCPToolError("path must end in .mogaproj (or .room).")
        }
        try checkWritable(url)
        try checkReplaceable(url)
        model.saveAs(to: url)
        guard model.fileURL == url else {
            throw MCPToolError("Couldn't save to \(url.lastPathComponent).")
        }
        return ["path": url.standardizedFileURL.path, "title": model.title]
    }

    /// The projects open in tabs and the ones opened or saved recently.
    static func projectsJSON(_ model: EditorModel) -> Any {
        ["tabs": Workspace.shared.tabs.map { t in
            ["title": t.title, "path": t.openPath ?? NSNull(), "dirty": t.isDirty,
             "clips": t.project.clips.count, "blank": t.isBlank] as [String: Any]
        },
         "recent": model.recentProjects.map(\.path)]
    }

    /// Closes the project of the tab in front. With work without saving it refuses, unless `discard`
    /// says the work is to be thrown away: the person is never asked through a modal panel, which would
    /// leave the agent waiting for an answer nobody is there to give.
    static func closeProject(_ args: [String: Any], _ model: EditorModel) throws -> [String: Any] {
        let discard = args["discard"] as? Bool ?? false
        if model.isDirty && !discard {
            throw MCPToolError("There are unsaved changes in this project. Save it with save_project_as, or close it with discard: true to throw the changes away.")
        }
        let closed = model.closeProject(confirm: !discard)
        return ["closed": closed, "title": model.title]
    }

    /// Packages the active project and only its used timeline assets into a portable folder.
    static func packageProject(_ args: [String: Any], _ model: EditorModel) throws -> [String: Any] {
        guard let raw = args["folder"] as? String, !raw.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw MCPToolError("Give the destination folder path in `folder`.")
        }
        let expanded = (raw as NSString).expandingTildeInPath
        let folder = URL(fileURLWithPath: expanded, isDirectory: true)
        let projectFile = folder.appendingPathComponent(folder.lastPathComponent + "." + EditorModel.projectExtension)
        try checkWritable(projectFile)
        try checkWritable(folder.appendingPathComponent("Assets", isDirectory: true))
        try checkReplaceable(projectFile)
        let res = try model.packageProject(to: folder)
        return [
            "folder": folder.path,
            "project": res.projectURL.path,
            "copied_assets": res.copied,
            "missing_assets": res.missing,
        ]
    }

    /// Empties the Open Recent list (File › Open Recent › Clear Menu).
    static func clearRecents(_ model: EditorModel) -> [String: Any] {
        model.clearRecents()
        return ["recent": model.recentProjects.map(\.path)]
    }

    /// Closes a tab: the one in front, or another one by its number in list_projects. With work without
    /// saving it refuses, unless `discard` says the work is to be thrown away. The changes are dropped
    /// before the tab goes, so nobody is asked in a modal panel.
    static func closeTab(_ args: [String: Any], _ model: EditorModel) throws -> [String: Any] {
        let discard = args["discard"] as? Bool ?? false
        let tabs = Workspace.shared.tabs
        var target = model
        if let i = args["index"] as? Int, i >= 0, i < tabs.count { target = tabs[i] }
        if target.isDirty {
            guard discard else {
                throw MCPToolError("That tab has unsaved changes. Save it with save_project_as, or close it with discard: true to throw them away.")
            }
            target.dropUnsaved()
        }
        let title = target.title
        Workspace.shared.close(target)
        return ["closed": title, "tabs": Workspace.shared.tabs.count]
    }

    // MARK: Settings

    /// The app's settings.
    static func settingsJSON(languages: [String] = []) -> Any {
        let d = UserDefaults.standard
        func flag(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }
        return ["autosave": EditorModel.autosaves,
         "media_layout": d.string(forKey: MediaLayout.key) ?? MediaLayout.thumbnails.rawValue,
         "fcpxml_export": flag(FCPXMLExporter.enabledKey, false),
         "play_from_skimmer": flag(EditorModel.playFromSkimmerKey, true),
         "magic_show_work": flag("magicShowWork", true),
         "speech_language": Transcripts.chosenLanguage,
         "speech_languages": languages,
         "theme": ThemeStore.shared.theme.rawValue,
         "themes": AppTheme.allCases.map(\.rawValue),
         "time_style": ThemeStore.shared.timeStyle.rawValue,
         "time_styles": TimeStyle.allCases.map(\.rawValue),
         "magic_enabled": UserDefaults.standard.object(forKey: "magicEnabled") as? Bool ?? true,
         "agents_enabled": MCPServer.shared.enabled]
    }

    /// Changes the app's settings. Only what comes in is changed.
    static func applySettings(_ args: [String: Any]) throws {
        if let t = args["theme"] as? String {
            guard let th = AppTheme(rawValue: t) else {
                throw MCPToolError("theme is one of: \(AppTheme.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            ThemeStore.shared.theme = th
        }
        if let t = args["time_style"] as? String {
            guard let ts = TimeStyle(rawValue: t) else {
                throw MCPToolError("time_style is one of: \(TimeStyle.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            ThemeStore.shared.timeStyle = ts
        }
        let d = UserDefaults.standard
        if let l = args["media_layout"] as? String {
            guard MediaLayout(rawValue: l) != nil else { throw MCPToolError("media_layout is thumbnails or list.") }
            d.set(l, forKey: MediaLayout.key)
        }
        if let b = args["autosave"] as? Bool { d.set(b, forKey: EditorModel.autosaveKey) }
        if let b = args["fcpxml_export"] as? Bool { d.set(b, forKey: FCPXMLExporter.enabledKey) }
        if let b = args["play_from_skimmer"] as? Bool { d.set(b, forKey: EditorModel.playFromSkimmerKey) }
        if let b = args["magic_show_work"] as? Bool { d.set(b, forKey: "magicShowWork") }
        if let l = args["speech_language"] as? String, l != Transcripts.chosenLanguage {
            d.set(l, forKey: Transcripts.languageKey)
            Transcripts.shared.languageChanged()
        }
        if let b = args["magic_enabled"] as? Bool { UserDefaults.standard.set(b, forKey: "magicEnabled") }
        if let b = args["agents_enabled"] as? Bool { MCPServer.shared.enabled = b }
    }

    // MARK: Magic

    /// What Magic is doing: running, its stage, its status and whether it's busy.
    static func magicJSON() -> [String: Any] {
        let state = MagicState.shared
        return ["running": MagicShow.isRunning,
                "stage": state.stage ?? NSNull(),
                "status": state.status ?? NSNull(),
                "busy": state.busy]
    }

    /// Stops whatever Magic is doing.
    static func stopMagic() -> [String: Any] {
        MagicShow.stopAll()
        return magicJSON()
    }

    // MARK: Numbers

    /// A number for the JSON, with the decimals trimmed.
    private static func n(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}
