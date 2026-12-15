import SwiftUI

/// Receives files dropped on the Dock icon or opened with the app from Finder. They can arrive
/// before the editor exists, so they wait until it does.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var pending: [URL] = []
    /// Files dropped on the icon or opened from Finder while MogaVideoEdit was quit: it starts on a new
    /// project with them, instead of reopening the last one.
    private(set) var openedAtLaunch = false
    private(set) var launching = true

    @MainActor weak var model: EditorModel? {
        didSet {
            flush()
            if let model { MCPServer.shared.attach(model) }
        }
    }

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    /// The very first time MogaVideoEdit opens, its window fills the screen (less the menu bar and Dock).
    /// After that macOS remembers whatever size the person leaves it at.
    private func fillScreenOnFirstLaunch() {
        let key = "filledScreenOnFirstLaunch"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        var token: NSObjectProtocol?
        let fill: (NSWindow) -> Void = { window in
            guard !UserDefaults.standard.bool(forKey: key),
                  window.identifier?.rawValue.hasPrefix("main") == true,
                  let screen = window.screen ?? NSScreen.main else { return }
            window.setFrame(screen.visibleFrame, display: true, animate: false)
            UserDefaults.standard.set(true, forKey: key)
            if let token { NotificationCenter.default.removeObserver(token) }
        }
        token = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { if let w = note.object as? NSWindow { fill(w) } }
        }
        DispatchQueue.main.async { NSApp.windows.forEach(fill) }
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        var urls: [URL] = []
        let count = list.numberOfItems
        // A single file can come as the item itself rather than a list of one.
        for i in 0..<max(count, 1) {
            let item = count > 0 ? list.atIndex(i + 1) : list
            if let url = item?.fileURLValue { urls.append(url) }
        }
        guard !urls.isEmpty else { return }
        application(NSApp, open: urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Files dropped on the Dock icon or opened from Finder once MogaVideoEdit is running come here directly. Left to
        // SwiftUI, each one presented the window again, fading it out and back in. (Set after SwiftUI's own handler,
        // which replaces one set any earlier; files that open the app still arrive through it, as the window opens.)
        DispatchQueue.main.async {
            NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(self.openDocuments(_:withReply:)),
                                                         forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
        }
        // Files that open the app arrive just before this; any after it are dropped on a running MogaVideoEdit.
        DispatchQueue.main.async { self.launching = false }
        fillScreenOnFirstLaunch()
        // macOS adds Services to the app menu, and Writing Tools, AutoFill, Start Dictation and Emoji &
        // Symbols to the Edit menu. None of them help with editing video, so they come out once the menus
        // exist, and again whenever they're put back (SwiftUI rebuilds menus as commands change).
        DispatchQueue.main.async { MenuCleanup.removeExtras() }
        if CommandLine.arguments.contains("--dump-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                for top in NSApp.mainMenu?.items ?? [] {
                    NSLog("MENU %@", top.title)
                    for i in top.submenu?.items ?? [] {
                        NSLog("MENU    %@ [%@ %lu] %@%@", i.title, i.keyEquivalent, i.keyEquivalentModifierMask.rawValue, i.action.map { NSStringFromSelector($0) } ?? "-", i.isEnabled ? "" : " (off)")
                    }
                }
            }
        }
        // MOGA: sin auto-actualizacion. El feed de Sparkle es del autor original y sustituiria esta
        // compilacion por la oficial en el primer arranque.
        // DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Updates.shared.start() }
        NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { note in
            // Tidied once SwiftUI has finished updating the menus, never in the middle of it.
            MainActor.assumeIsolated { MenuCleanup.scheduleTidy() }
        }
    }

    /// With Auto-save off, unsaved changes ask Save, Don't Save or Cancel before MogaVideoEdit quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { Workspace.shared.confirmQuit() } ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Workspace.shared.autosaveAll() }
        MainActor.assumeIsolated { MagicAgent.terminateRunningProcesses() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            if launching { openedAtLaunch = true }
            pending += urls
            flush()
        }
    }

    @MainActor private func flush() {
        guard model != nil, !pending.isEmpty else { return }
        let urls = pending
        pending = []
        Workspace.shared.openFromOutside(urls, atLaunch: openedAtLaunch && !flushedOnce)
        flushedOnce = true
    }
    private var flushedOnce = false
}

/// Takes macOS's extra menu items back out, found by what they do rather than their titles so it holds in
/// any language, then tidies the separators they leave behind.
@MainActor
enum MenuCleanup {
    private static var tidyPending = false

    /// One tidy of the whole menu bar after the current round of menu changes.
    static func scheduleTidy() {
        guard !tidyPending else { return }
        tidyPending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                tidyPending = false
                removeExtras()
            }
        }
    }

    static func removeExtras() {
        for top in NSApp.mainMenu?.items ?? [] {
            if let menu = top.submenu { removeExtras(in: menu) }
        }
    }

    static func removeExtras(in menu: NSMenu) {
        menu.items.filter(isExtra).forEach(menu.removeItem)
        // macOS adds Enter Full Screen to the end of View; it gets a line of its own above it.
        if let i = menu.items.firstIndex(where: { $0.action == #selector(NSWindow.toggleFullScreen(_:)) }),
           i > 0, !menu.items[i - 1].isSeparatorItem {
            menu.insertItem(.separator(), at: i)
        }
        // No separator at either end of a menu, or two in a row.
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        for i in stride(from: menu.items.count - 1, to: 0, by: -1) where menu.items[i].isSeparatorItem && menu.items[i - 1].isSeparatorItem {
            menu.removeItem(at: i)
        }
    }

    private static func isExtra(_ item: NSMenuItem) -> Bool {
        // Close and ⌘W are gone: there's one editor window, and ⌘Q quits.
        let actions: Set<String> = ["startDictation:", "orderFrontCharacterPalette:", "performClose:", "closeAll:"]
        let identifiers: Set<String> = ["__NSTextViewContextSubmenuIdentifierWritingTools", "_NSMenuItemAutoFillIdentifier",
                                        "_NSMenuItemLegacyWritingToolsSeparatorIdentifier"]
        if let services = NSApp.servicesMenu, item.submenu === services { return true }
        return item.identifier.map { identifiers.contains($0.rawValue) } == true
            || item.action.map { actions.contains(NSStringFromSelector($0)) } == true
    }
}

/// MogaVideoEdit › About MogaVideoEdit: the standard panel, with one quiet line of credits under the version.
enum AboutPanel {
    @MainActor static func show() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        ]
        let credits = NSMutableAttributedString()
        func add(_ text: String, link: String? = nil) {
            var attributes = base
            if let link { attributes[.link] = URL(string: link) }
            credits.append(NSAttributedString(string: text, attributes: attributes))
        }
        add("Moga Agencia Digital\n")
        add("Uses ")
        add("FFmpeg", link: "https://ffmpeg.org")
        add(", licensed under the ")
        add("LGPL 2.1", link: "https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html")
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
        // Links in the text's own colour (white in Dark, black in Light), underlined, not the system blue.
        func textViews(_ view: NSView) -> [NSTextView] { view.subviews.flatMap { ($0 as? NSTextView).map { [$0] } ?? textViews($0) } }
        for window in NSApp.windows {
            for text in textViews(window.contentView ?? NSView()) where text.string == credits.string {
                text.linkTextAttributes = [.foregroundColor: NSColor.labelColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                           .cursor: NSCursor.pointingHand]
            }
        }
    }
}

@main
struct MogaVideoEditApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var workspace = Workspace.shared
    /// The project in the tab in front: the menus act on it.
    private var model: EditorModel { workspace.active }
    @StateObject private var keys = ShortcutStore.shared

    init() {
        // `--mcp`: a go-between for an AI agent, with no window. Never returns.
        MCPBridge.runIfRequested()
        Self.carryOverFromCutAndPlay()
        SelfTest.runIfRequested()
        FormatCheck.runIfRequested()
    }

    /// The app used to be called Cut and Play. Its settings and its Application Support folder
    /// (recovery file, converted and reversed media) move over once, the first time MogaVideoEdit runs.
    private static func carryOverFromCutAndPlay() {
        let defaults = UserDefaults.standard
        if let id = Bundle.main.bundleIdentifier,
           defaults.persistentDomain(forName: id)?.isEmpty ?? true,
           let old = defaults.persistentDomain(forName: "com.wonderassembly.CutAndPlay"), !old.isEmpty {
            defaults.setPersistentDomain(old, forName: id)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = support.appendingPathComponent("CutAndPlay", isDirectory: true)
        let new = support.appendingPathComponent("MogaVideoEdit", isDirectory: true)
        if FileManager.default.fileExists(atPath: old.path), !FileManager.default.fileExists(atPath: new.path) {
            try? FileManager.default.moveItem(at: old, to: new)
            let recovery = new.appendingPathComponent("Recovery")
            try? FileManager.default.moveItem(at: recovery.appendingPathComponent("Untitled.cutplay"),
                                              to: recovery.appendingPathComponent("Untitled.room"))
        }
    }

    var body: some Scene {
        Window("Moga Video Edit", id: "main") {
            WindowRoot(workspace: workspace)
                .frame(minWidth: 1080, minHeight: 680)
        }
        .defaultSize(width: 1480, height: 940)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Moga Video Edit") { AboutPanel.show() }
                // MOGA: sin "Check for Updates…": el actualizador de Sparkle está desactivado en esta compilación.
            }
            CommandGroup(replacing: .newItem) {
                Button("Project Home") { workspace.showHome.toggle() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Divider()
                Button("New") { model.newProject() }.keyboardShortcut(keys.menu(.new))
                Button("Open…") { model.openProject() }.keyboardShortcut(keys.menu(.open))
                Menu("Open Recent") {
                    ForEach(model.recentProjects, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { model.openRecent(url) }
                    }
                    if !model.recentProjects.isEmpty { Divider() }
                    Button("Clear Menu") { model.clearRecents() }
                        .disabled(model.recentProjects.isEmpty)
                }
                Divider()
                Button("Save") { model.save() }.keyboardShortcut(keys.menu(.save))
                Button("Save As…") { model.saveAs() }.keyboardShortcut(keys.menu(.saveAs))
                Button("Package Project…") { model.packageProject() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Divider()
                Button("Import Media…") { model.showImportPanel() }.keyboardShortcut(keys.menu(.importMedia))
                Button("Export…") { model.showExport = true }.keyboardShortcut(keys.menu(.export))
                Button("Export Lottie…") { model.exportLottie() }
                Divider()
                // Always on: with Settings in front it closes Settings.
                Button("Close") { workspace.closeActive() }.keyboardShortcut(keys.menu(.closeTab))
            }
            CommandGroup(replacing: .undoRedo) {
                Button(model.undoActionName.map { "Undo \($0)" } ?? "Undo") { model.undo() }.keyboardShortcut(keys.menu(.undo))
                Button("Redo") { model.redo() }.keyboardShortcut(keys.menu(.redo))
            }
            CommandMenu("Clip") {
                Button("Split at Playhead") { model.splitAtPlayhead() }.keyboardShortcut(keys.menu(.split))
                Button("Pre-compose Selected…") { _ = model.precomposeSelected() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(model.selection.isEmpty)
                Button("New Composition") { _ = model.createComposition() }
                Button("Add Dissolve") { model.addTransitionAtPlayhead() }.keyboardShortcut(keys.menu(.addDissolve))
                    .disabled(!model.canAddDissolve)
                Button("Even Out Audio Levels") { model.evenOutLevels() }
                Button("Detach Audio") { model.detachAudio() }.keyboardShortcut(keys.menu(.detachAudio))
                    .disabled(!model.selectionIsLinked)
                Button("Duplicate") { model.duplicateSelection() }.keyboardShortcut(keys.menu(.duplicate))
                    .disabled(!model.canDuplicate)
                Button("Freeze Frame") { model.freezeFrame() }.keyboardShortcut(keys.menu(.freezeFrame))
                    .disabled(!model.canFreezeFrame)
                Button("Reverse") { model.reverseSelection() }.keyboardShortcut(keys.menu(.reverse))
                    .disabled(!model.canReverse)
                Button(model.penToolActive ? "Exit Pen Tool" : "Pen Tool") { model.togglePenTool() }
                    .keyboardShortcut("g", modifiers: [])
                Menu("New 3D Camera") {
                    ForEach(Camera3DData.LensPreset.allCases) { preset in
                        Button("\(preset.label) (\(Int(preset.fov))°)") { model.addCameraLayer(preset: preset) }
                    }
                }
                Menu("New 3D Light") {
                    ForEach(Light3DData.LightKind.allCases) { kind in
                        Button("\(kind.label) Light") { model.addLightLayer(kind: kind) }
                    }
                }
                Button("New 3D Null Object") { model.addNullObject3D() }
                Button(model.showSafeMargins ? "Hide Safe Margins" : "Show Safe Margins") { model.showSafeMargins.toggle() }
                    .keyboardShortcut("'", modifiers: [])
                Menu("Align") {
                    Button("Align Left") { model.alignSelected(.left) }
                    Button("Center Horizontally") { model.alignSelected(.centerH) }
                    Button("Align Right") { model.alignSelected(.right) }
                    Divider()
                    Button("Align Top") { model.alignSelected(.top) }
                    Button("Center Vertically") { model.alignSelected(.centerV) }
                    Button("Align Bottom") { model.alignSelected(.bottom) }
                    Divider()
                    Button("Center in Frame") { model.alignSelected(.centerBoth) }
                    if model.canDistributeSelection {
                        Divider()
                        Button("Distribute Horizontally") { model.distributeClips(Array(model.selection), .horizontal) }
                        Button("Distribute Vertically") { model.distributeClips(Array(model.selection), .vertical) }
                    }
                    Divider()
                    Toggle("Align to Safe Margin (80%)", isOn: Binding(
                        get: { model.alignToSafeMargin },
                        set: { model.alignToSafeMargin = $0 }
                    ))
                }
                .disabled(!model.canAlignSelection)
                Divider()
                Button("Copy Properties") { model.copyProperties() }
                    .keyboardShortcut(keys.menu(.copyProperties))
                    .disabled(!model.canCopyProperties)
                Button("Paste Properties") { model.pasteProperties() }
                    .keyboardShortcut(keys.menu(.pasteProperties))
                    .disabled(!model.canPasteProperties)
                Button("Copy Grade") { model.copyGrade() }
                    .keyboardShortcut(keys.menu(.copyGrade))
                    .disabled(!model.canCopyGrade)
                Button("Paste Grade") { model.pasteGrade() }
                    .keyboardShortcut(keys.menu(.pasteGrade))
                    .disabled(!model.canPasteGrade)
                Divider()
                Button("Match Sequence to Clip") { if let a = model.matchableAsset { model.matchSequence(to: a) } }
                    .disabled(model.matchableAsset.map { model.sequenceMatches($0) } ?? true)
                Button("Reveal in Media") { model.revealInMedia() }.keyboardShortcut(keys.menu(.revealInMedia))
                    .disabled(model.revealableAsset == nil)
                Divider()
                Button("Delete") { model.deleteSelected() }.keyboardShortcut(keys.menu(.delete))
                    .disabled(!model.canDeleteSelected)
                Button("Ripple Delete") { model.deleteSelected(ripple: true) }.keyboardShortcut(keys.menu(.rippleDelete))
                    .disabled(!model.canDeleteSelected)
                Button("Ripple Trim Start to Playhead") { model.rippleTrim(head: true) }.keyboardShortcut(keys.menu(.rippleTrimStart))
                    .disabled(!model.canRippleTrim)
                Button("Ripple Trim End to Playhead") { model.rippleTrim(head: false) }.keyboardShortcut(keys.menu(.rippleTrimEnd))
                    .disabled(!model.canRippleTrim)
                Button("Close All Gaps") { model.closeAllGaps() }
                Divider()
                Button("Add Text") { model.addAtPlayhead(.text) }.keyboardShortcut(keys.menu(.addText))
                Button("Add Solid") { model.addAtPlayhead(.solid) }
                Button(model.captionsMenuTitle) { model.captionsFromMenu() }
                    .disabled(!model.canCaption)
                Divider()
                Button("Add Video Track") { model.addTrack(.video) }
                Button("Add Audio Track") { model.addTrack(.audio) }
            }
            // Plain-key shortcuts (M, I, O, ⇧X) are run by the editor window first (KeyCommands), and
            // typed as text in a text field.
            CommandMenu("Mark") {
                Button("Add Marker") { model.addMarker() }.keyboardShortcut(keys.menu(.addMarker))
                Button("Clear All Markers") { model.clearMarkers() }
                    .disabled((model.project.markers ?? []).isEmpty)
                Divider()
                Button("Set In") { model.setInPoint() }.keyboardShortcut(keys.menu(.setIn))
                Button("Set Out") { model.setOutPoint() }.keyboardShortcut(keys.menu(.setOut))
                Button("Clear In and Out") { model.clearRange() }.keyboardShortcut(keys.menu(.clearInOut))
                    .disabled(model.project.inPoint == nil && model.project.outPoint == nil)
            }
            CommandGroup(after: .toolbar) {
                Button("Zoom In") { model.zoom(by: 1.4) }.keyboardShortcut(keys.menu(.zoomIn))
                Button("Zoom Out") { model.zoom(by: 1 / 1.4) }.keyboardShortcut(keys.menu(.zoomOut))
                Button("Zoom to Fit") { model.zoomToFit() }.keyboardShortcut(keys.menu(.zoomToFit))
                Divider()
                // The timeline toolbar's toggles, in the same order, ticked when on. Typing in a text
                // field keeps these single keys (see KeyCommands); macOS puts Enter Full Screen after
                // them, and MenuCleanup keeps a line above it.
                Toggle("Filmstrips", isOn: bind(\.thumbnails))
                Toggle("Snapping", isOn: bind(\.snapping)).keyboardShortcut(keys.menu(.snapping))
                Toggle("Sticky Edges", isOn: bind(\.sticky)).keyboardShortcut(keys.menu(.sticky))
                Toggle("Skimming", isOn: bind(\.skimming)).keyboardShortcut(keys.menu(.skimming))
                Toggle("Audio Scrubbing", isOn: bind(\.audioScrub)).keyboardShortcut(keys.menu(.audioScrubbing))
            }
            CommandGroup(before: .windowArrangement) {
                // MOGA: paneles a la vista, como el menú Window de Premiere.
                Toggle("Media", isOn: Binding(
                    get: { PanelLayout.shared.showLibrary && WorkspaceLayout.shared.leftActive == .media },
                    set: { on in if on { WorkspaceLayout.shared.addTab(.media, to: .left) } else { PanelLayout.shared.showLibrary = false } }))
                Toggle("Effects", isOn: Binding(
                    get: { PanelLayout.shared.showLibrary && WorkspaceLayout.shared.leftActive == .effects },
                    set: { on in if on { WorkspaceLayout.shared.addTab(.effects, to: .left) } else { PanelLayout.shared.showLibrary = false } }))
                // MOGA: el panel de herramientas va en tres pestañas (efectos, texto y formas, y color).
                Toggle("Text & Shapes", isOn: Binding(
                    get: { PanelLayout.shared.showLibrary && WorkspaceLayout.shared.leftActive == .textShape },
                    set: { on in if on { WorkspaceLayout.shared.addTab(.textShape, to: .left) } else { PanelLayout.shared.showLibrary = false } }))
                Toggle("Color", isOn: Binding(
                    get: { PanelLayout.shared.showLibrary && WorkspaceLayout.shared.leftActive == .color },
                    set: { on in if on { WorkspaceLayout.shared.addTab(.color, to: .left) } else { PanelLayout.shared.showLibrary = false } }))
                Toggle("Inspector", isOn: Binding(
                    get: { PanelLayout.shared.showInspector },
                    set: { PanelLayout.shared.showInspector = $0 }))
                Divider()
                Button("Show Previous Tab") { workspace.selectPrevious() }.keyboardShortcut(keys.menu(.previousTab))
                    .disabled(workspace.tabs.count < 2)
                Button("Show Next Tab") { workspace.selectNext() }.keyboardShortcut(keys.menu(.nextTab))
                    .disabled(workspace.tabs.count < 2)
                Divider()
            }
        }
        Settings {
            SettingsView(model: model)
        }
    }

    private func bind(_ key: ReferenceWritableKeyPath<EditorModel, Bool>) -> Binding<Bool> {
        let model = model
        return Binding(get: { model[keyPath: key] }, set: { model[keyPath: key] = $0 })
    }
}
