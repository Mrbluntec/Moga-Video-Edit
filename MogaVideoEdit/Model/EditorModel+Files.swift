import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

// Split out of EditorModel.swift (no behaviour change): Files
extension EditorModel {
    // MARK: Files

    /// Before the project is closed (another opened, a new one, or quitting). With Auto-save on, a saved project
    /// is already on disk; untitled work asks before it's thrown away. With it off, any unsaved changes ask to be saved.
    func confirmDiscard(quitting: Bool = false) -> Bool {
        if Self.autosaves {
            // Quitting keeps untitled work in the recovery copy, which reopens next time.
            guard !quitting, isDirty, fileURL != nil || !project.isEmptyDocument else { return true }
            // A save that fails keeps the tab open (and autosaveNow keeps a recovery copy).
            if fileURL != nil { autosaveNow(); return !isDirty }
            let alert = MogaVideoEditAlert()
            alert.messageText = "Discard unsaved changes?"
            alert.informativeText = "Your changes to “\(title)” will be lost."
            alert.addButton(withTitle: "Discard")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            dropUnsaved()
            return true
        }
        commitLive()
        guard isDirty, fileURL != nil || !project.isEmptyDocument else { return true }
        let alert = MogaVideoEditAlert()
        alert.messageText = "Save changes to “\(title)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let dont = alert.addButton(withTitle: "Don't Save")
        dont.keyEquivalent = "d"
        dont.keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !isDirty
        case .alertThirdButtonReturn:
            dropUnsaved()
            return true
        default:
            return false
        }
    }

    /// Projects are saved as `.mogaproj`; `.room` and `.cutplay` are accepted for backward compatibility.
    static let projectExtension = "mogaproj"
    static let projectExtensions = ["mogaproj", "room", "cutplay"]
    static func isProjectFile(_ url: URL) -> Bool { projectExtensions.contains(url.pathExtension.lowercased()) }

    /// Files handed to the app from outside: a project opens, anything else is imported.
    /// Files dropped on this tab: a project opens in a tab of its own, anything else is imported here.
    func handleOpen(_ urls: [URL]) {
        for project in urls where Self.isProjectFile(project) { Workspace.shared.open(project) }
        let media = urls.filter { !Self.isProjectFile($0) }
        if !media.isEmpty { importFiles(media) }
        NSApp.activate()
    }

    /// The project is closed, leaving an empty Untitled one in its place (⌘W on the only tab). Unsaved work
    /// asks first, as closing a tab does; returns false if that's cancelled. With `confirm` off the work is
    /// thrown away without asking: for an agent that has been told to discard it.
    @discardableResult
    func closeProject(confirm: Bool = true) -> Bool {
        restoreIfNeeded()
        guard !isBlank else { return true }
        if confirm {
            guard confirmDiscard() else { return false }
        } else {
            dropUnsaved()
        }
        load(Project(), url: nil)
        try? FileManager.default.removeItem(at: recoveryURL)
        recoveryFor = nil
        lastRecovered = nil
        lastSession = nil
        return true
    }

    /// File > New: a new tab.
    func newProject() { Workspace.shared.newTab() }

    // MARK: Recent projects


    /// Adds a project to Open Recent. Test launches leave the list alone.
    func noteRecent(_ url: URL) {
        let args = CommandLine.arguments
        guard !args.contains("--selftest"), !args.contains("--open") else { return }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        recentProjects = NSDocumentController.shared.recentDocumentURLs
    }

    func openRecent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            importError = "“\(url.lastPathComponent)” can't be found. It may have been moved or deleted."
            return
        }
        Workspace.shared.open(url)
    }

    func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentProjects = []
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.projectExtensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Workspace.shared.open(url)
    }

    func save() {
        guard let url = fileURL else { return saveAs() }
        write(to: url)
        noteRecent(url)
    }

    func saveAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: Self.projectExtension) ?? .json]
        panel.nameFieldStringValue = title + "." + Self.projectExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(to: url)
        noteRecent(url)
    }

    /// Self-tests: saves as Save As would, without its panel.
    func saveForTest(to url: URL) { write(to: url) }

    /// MOGA: Save As without its panel, for the agents that know where the file goes. Overwrites what's there.
    func saveAs(to url: URL) { write(to: url); noteRecent(url) }

    /// MOGA: Empaquetar proyecto (Collect Files): guarda en una carpeta el archivo `.room` y únicamente
    /// los assets usados en la línea de tiempo dentro de `Assets/`, con rutas relativas portables.
    func packageProject() {
        let panel = NSSavePanel()
        panel.title = "Package Project"
        panel.message = "Creates a portable folder with the project file and only the media used on the timeline."
        panel.prompt = "Package"
        panel.nameFieldLabel = "Folder:"
        panel.nameFieldStringValue = title
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let res = try packageProject(to: folder)
            let alert = MogaVideoEditAlert()
            alert.messageText = "Project Packaged"
            var msg = "Saved “\(res.projectURL.lastPathComponent)” with \(res.copied) used asset\(res.copied == 1 ? "" : "s") in \(folder.lastPathComponent)/Assets."
            if !res.missing.isEmpty {
                msg += "\n\nMissing files (\(res.missing.count)): " + res.missing.prefix(5).joined(separator: ", ")
            }
            alert.informativeText = msg
            alert.addButton(withTitle: "Show in Finder")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([res.projectURL])
            }
        } catch {
            let alert = MogaVideoEditAlert()
            alert.messageText = "Couldn't package project"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    /// Empaqueta el proyecto y sus assets usados en `folder` (crea `folder/<nombre>.room` y `folder/Assets/`).
    /// No altera el proyecto ni los archivos abiertos actualmente.
    @discardableResult
    func packageProject(to folder: URL) throws -> (projectURL: URL, copied: Int, missing: [String]) {
        commitLive()
        let fm = FileManager.default
        let assetsDir = folder.appendingPathComponent("Assets", isDirectory: true)
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        // Recolectar únicamente los assets referenciados en la línea de tiempo.
        let everyClip = project.allClips
        var usedIDs = Set(everyClip.compactMap(\.assetID))
        for clip in everyClip {
            if let rev = clip.reversedFrom { usedIDs.insert(rev.assetID) }
        }

        var packagedAssets: [MediaAsset] = []
        var copiedBySource: [String: URL] = [:]
        var usedNames = Set<String>()
        var missing: [String] = []
        var copied = 0

        for orig in project.assets where usedIDs.contains(orig.id) {
            // Resolver archivo fuente real (original, bookmark o playablePath si el original falta).
            let sourcePath: String? = {
                if fm.fileExists(atPath: orig.path) { return orig.path }
                if let resolved = Bookmark.resolve(orig.bookmark), fm.fileExists(atPath: resolved) { return resolved }
                if let p = orig.playablePath, fm.fileExists(atPath: p) { return p }
                return nil
            }()
            guard let srcPath = sourcePath else {
                missing.append(orig.name)
                packagedAssets.append(orig)
                continue
            }
            let srcURL = URL(fileURLWithPath: srcPath).standardizedFileURL
            let destURL: URL
            if let existing = copiedBySource[srcURL.path] {
                destURL = existing
            } else {
                let baseName = srcURL.deletingPathExtension().lastPathComponent
                let ext = srcURL.pathExtension
                var candidate = srcURL.lastPathComponent
                var n = 2
                while usedNames.contains(candidate.lowercased()) || fm.fileExists(atPath: assetsDir.appendingPathComponent(candidate).path) {
                    candidate = ext.isEmpty ? "\(baseName) \(n)" : "\(baseName) \(n).\(ext)"
                    n += 1
                }
                usedNames.insert(candidate.lowercased())
                let dst = assetsDir.appendingPathComponent(candidate)
                try fm.copyItem(at: srcURL, to: dst)
                copiedBySource[srcURL.path] = dst
                destURL = dst
                copied += 1
            }

            var copy = orig
            copy.path = destURL.path
            copy.relativePath = "Assets/" + destURL.lastPathComponent
            copy.bookmark = Bookmark.make(destURL.path)
            copy.playablePath = nil
            copy.proxyPath = nil
            packagedAssets.append(copy)
        }

        var packaged = project
        packaged.assets = packagedAssets
        packaged.folders = nil
        packaged.hiddenMedia = nil
        packaged.stampRelativePaths(projectDir: folder)

        let projectName = folder.lastPathComponent.isEmpty ? title : folder.lastPathComponent
        let projectURL = folder.appendingPathComponent(projectName + "." + Self.projectExtension)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(SavedDocument(project: packaged)).write(to: projectURL, options: .atomic)
        return (projectURL, copied, missing)
    }

    func write(to url: URL) {
        commitLive()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // Copies dropped from Photos while it was unsaved go beside the project now.
            adoptHeldMedia(projectDir: url.deletingLastPathComponent())
            var saved = project
            saved.stampRelativePaths(projectDir: url.deletingLastPathComponent())
            try encoder.encode(SavedDocument(project: saved)).write(to: url, options: .atomic)
            if fileURL == nil || recoveryFor != nil { try? FileManager.default.removeItem(at: recoveryURL) }
            recoveryFor = nil
            lastRecovered = nil
            fileURL = url
            isDirty = false
            lastSession = url.path
        } catch {
            importError = "Couldn't save to \(url.lastPathComponent)."
        }
    }

    func load(_ p: Project, url: URL?, offerLocate: Bool = false) {
        // Something's open now: what was open last time isn't reopened over it.
        needsRestore = false
        if isPlaying { pause() }
        commitLive()
        undoStack.removeAll()
        redoStack.removeAll()
        redoLabels.removeAll()
        undoLabels.removeAll()
        redoLabels.removeAll()
        redoKnown.removeAll()
        selection = []
        mediaSelection = []
        folderSelection = []
        mediaFolder = nil
        playhead = 0
        // Its files are loading from here: drawn as clips, not as missing, until they're found or aren't.
        media.expect(p.assets)
        // Older projects: bookmarks for files and folders that are where they were.
        var p = p
        for i in p.assets.indices where p.assets[i].bookmark == nil { p.assets[i].bookmark = Bookmark.make(p.assets[i].path) }
        for i in (p.folders ?? []).indices where p.folders![i].bookmark == nil { p.folders![i].bookmark = Bookmark.make(p.folders![i].path) }
        // Proxies hechos en una sesión anterior: el proyecto puede no tenerlos apuntados y siguen sirviendo.
        for i in p.assets.indices where p.assets[i].proxyPath == nil {
            if let proxy = FFmpeg.rememberedProxy(for: p.assets[i]) { p.assets[i].proxyPath = proxy.path }
        }
        project = p
        fileURL = url
        isDirty = false
        setView(scrollX: 0)
        fitRows()
        setNeedsRebuild()
        Task {
            let reconverted = await media.restore(p.assets)
            for i in self.project.assets.indices {
                if let path = reconverted[self.project.assets[i].id] { self.project.assets[i].playablePath = path }
            }
            self.objectWillChange.send()
            self.setNeedsRebuild()
            await self.syncFolders()
            // Copies held for an unsaved project that's been left behind.
            if !CommandLine.arguments.contains("--selftest") { self.clearUnusedHeldMedia() }
            if offerLocate, !self.missingAssets.isEmpty { self.offerToLocateMissing() }
            self.checkPreviewLoad()
        }
    }

}
