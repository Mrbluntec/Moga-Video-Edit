import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

enum Tool { case move, cut }

/// MOGA: resolución de previsualización en tiempo real estilo After Effects (Full / Half / Third / Quarter).
/// Solo afecta la previsualización del visor: la exportación siempre renderiza a resolución completa.
enum PreviewResolution: String, CaseIterable, Identifiable {
    case full, half, third, quarter
    var id: Self { self }
    var label: String {
        switch self {
        case .full: "Full"
        case .half: "Half"
        case .third: "Third"
        case .quarter: "Quarter"
        }
    }
    var scale: Double {
        switch self {
        case .full: 1.0
        case .half: 0.5
        case .third: 1.0 / 3.0
        case .quarter: 0.25
        }
    }
}

enum DragPayload: Equatable {
    case asset(UUID)
    case solid
    case text
}

/// Zoom and scroll of the timeline. Kept separate so scrolling doesn't invalidate the whole UI.
@MainActor
final class TimelineViewState: ObservableObject {
    static let minPPS: CGFloat = 0.05
    static let maxPPS: CGFloat = 2400

    @Published var pps: CGFloat = 80
    @Published var scrollX: CGFloat = 0
    @Published var scrollY: CGFloat = 0
    @Published var rowHeight: CGFloat = 62
    @Published var viewWidth: CGFloat = 900
    @Published var viewHeight: CGFloat = 300
    /// Pistas de vídeo con el árbol de Transformación/Keyframes desplegado (estilo After Effects).
    @Published var expandedTracks = TrackReveal()
    /// Set until the timeline has reported its real size and the tracks have been centred in it.
    var needsInitialCentering = true

    static let rowRange: ClosedRange<CGFloat> = 30...110
}

/// Publishes only when the visible frame number changes.
@MainActor
final class Clock: ObservableObject {
    @Published var frame = 0

    func update(time: Double, fps: Double) {
        let f = Int((time * fps).rounded())
        if f != frame { frame = f }
    }
}

struct SavedDocument: Codable {
    var version = 1
    var project: Project
}

@MainActor
final class EditorModel: ObservableObject {
    @Published var project = Project() {
        didSet { lastEdit = Date() }
    }
    @Published var selection: Set<UUID> = [] {
        didSet {
            if !selection.isEmpty, !captionSelection.isEmpty || captionsFocused { captionSelection = []; captionsFocused = false }
            // Clips picked on the timeline (a click, ⌘A, a drop): Media lets go of its picks, so Delete is for the clips.
            if !selection.isEmpty, selection != oldValue, !mediaSelection.isEmpty || !folderSelection.isEmpty || !incomingSelection.isEmpty {
                clearMediaPicks()
            }
        }
    }

    /// Captions picked on the caption track (by `CaptionBlock.id`); picking clips clears them.
    @Published var captionSelection: Set<String> = []
    /// The caption track's header was clicked: the inspector shows the caption style.
    @Published var captionsFocused = false
    /// A caption to retype: the inspector puts its text field on it.
    @Published var captionEditRequest: String?
    /// Bumped as transcripts become ready, so captions waiting for one appear.
    var transcriptVersion = 0
    var captionCache: (key: Int, blocks: [CaptionBlock])?
    var transcriptWatch: AnyCancellable?
    /// Items picked in the Media panel (click, ⇧-click for a range, ⌘-click to add or take away).
    /// Delete removes these while there are any; clicking the timeline clears them.
    @Published var mediaSelection: Set<UUID> = []
    /// Folders picked in the Media panel, by path, alongside items: Delete takes them out too.
    @Published var folderSelection: Set<String> = []
    var mediaAnchor: MediaPick?
    /// Files are being dragged over the window outside the Media panel and timeline: the panel shows they'll land in it.
    @Published var importDropHover = false
    /// Files another app is still writing for a drop (Photos): shown as placeholders at the end of Media.
    @Published var incomingFiles: [UUID] = []
    /// Placeholders picked in Media: Delete cancels them.
    @Published var incomingSelection: Set<UUID> = []
    /// For each drop, how many of its files were cancelled: those are thrown away as they arrive.
    var incomingCancels: [UUID: Int] = [:]
    /// The drop each placeholder belongs to.
    var incomingDrop: [UUID: UUID] = [:]
    /// Something the Media panel should scroll to (what was just imported).
    @Published var mediaReveal: MediaReveal?
    /// The folder open in the Media panel (its path); nil for the top.
    @Published var mediaFolder: String?
    /// Linked folders whose files are coming in, kept while they're still empty.
    var importingFolders = Set<UUID>()
    /// Files being imported right now, so the same file isn't brought in twice at once.
    var pendingImports = Set<String>()
    var syncingFolders = false
    /// Items taken out because their file was deleted from a linked folder: Undo doesn't bring them back.
    var droppedFromDisk = Set<UUID>()
    /// Files in linked folders that couldn't be imported, left alone from then on.
    var unreadable = Set<String>()
    @Published var tool: Tool = .move
    @Published var snapping = true
    /// Skimming: hovering over the timeline shows that frame in the viewer without moving the playhead.
    @Published var skimming = UserDefaults.standard.object(forKey: "skimming") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(skimming, forKey: "skimming")
            if !skimming { skim(to: nil) }
        }
    }
    /// Clip thumbnails: pictures in video and image clips. Off draws every clip as flat colour by
    /// media type, which reads more clearly on a busy or zoomed-out timeline.
    @Published var thumbnails = UserDefaults.standard.object(forKey: "thumbnails") as? Bool ?? true {
        didSet { UserDefaults.standard.set(thumbnails, forKey: "thumbnails") }
    }
    /// Where the viewer is skimmed to, if anywhere.
    var skimTime: Double?
    /// Audio scrubbing: hear short snippets while dragging the playhead or skimming. Off unless turned on.
    @Published var audioScrub = UserDefaults.standard.bool(forKey: "audioScrub") {
        didSet {
            UserDefaults.standard.set(audioScrub, forKey: "audioScrub")
            if audioScrub {
                scrubber.warmUp()
                scrubber.prepare(project: project, media: media)
            } else {
                scrubber.shutDown()
            }
        }
    }
    let scrubber = AudioScrubber()
    /// The last snippet heard, so the meters can show it.
    var lastScrubSound: (time: Double, at: Double)?

    /// Plays a snippet of the timeline's sound at a time, when audio scrubbing is on.
    func scrubSound(at t: Double) {
        guard audioScrub, !isPlaying else { return }
        scrubber.play(at: t)
        lastScrubSound = (t, CACurrentMediaTime())
    }
    /// Sticky edges: clips touching a clip that changes length move with it, closing or opening up
    /// the space instead of leaving a gap or overlapping.
    @Published var sticky = UserDefaults.standard.bool(forKey: "stickyEdges") {
        didSet { UserDefaults.standard.set(sticky, forKey: "stickyEdges") }
    }
    nonisolated(unsafe) private var gateActive = false
    @Published var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            gateActive = isPlaying
            if isPlaying { PlaybackGate.beginPlayback() } else { PlaybackGate.endPlayback() }
        }
    }
    @Published var fileURL: URL?
    @Published var isDirty = false
    @Published var showExport = false
    @Published var showAgents = false
    /// MOGA: herramienta Pen Tool activa sobre el visor para dibujar/editar curvas Bézier, máscaras y formas libres.
    @Published var penToolActive = false
    /// Índice de la máscara vectorial actualmente activa en la Pen Tool.
    @Published var penMaskIndex = 0
    /// MOGA: márgenes de seguridad y guías en el visor (Action/Title Safe 90%/80%, Social Safe, Tercios, Mira).
    @Published var showSafeMargins: Bool = UserDefaults.standard.bool(forKey: "viewer.safeMargins") {
        didSet { UserDefaults.standard.set(showSafeMargins, forKey: "viewer.safeMargins") }
    }
    @Published var showSocialSafe: Bool = UserDefaults.standard.bool(forKey: "viewer.socialSafe") {
        didSet { UserDefaults.standard.set(showSocialSafe, forKey: "viewer.socialSafe") }
    }
    @Published var showThirdsGrid: Bool = UserDefaults.standard.bool(forKey: "viewer.thirdsGrid") {
        didSet { UserDefaults.standard.set(showThirdsGrid, forKey: "viewer.thirdsGrid") }
    }
    @Published var showCenterCrosshair: Bool = UserDefaults.standard.bool(forKey: "viewer.crosshair") {
        didSet { UserDefaults.standard.set(showCenterCrosshair, forKey: "viewer.crosshair") }
    }
    /// MOGA: si está activo, los botones de alineación encajan contra el margen Title Safe (80%) en vez del borde del cuadro.
    @Published var alignToSafeMargin: Bool = UserDefaults.standard.bool(forKey: "align.safeMargin") {
        didSet { UserDefaults.standard.set(alignToSafeMargin, forKey: "align.safeMargin") }
    }
    /// MOGA: vista de cámara de inspección 3D del visor (Active Camera, 3D Orbit, Front, Top, Left, Right).
    @Published var viewport3DView: Viewport3DView = .active {
        didSet {
            Viewport3DState.shared.setView(viewport3DView)
            refresh3DViewport()
        }
    }
    /// MOGA: resolución de previsualización estilo After Effects (Full / Half / Third / Quarter).
    @Published var previewResolution: PreviewResolution = PreviewResolution(rawValue: UserDefaults.standard.string(forKey: "viewer.previewRes") ?? "") ?? .half {
        didSet {
            UserDefaults.standard.set(previewResolution.rawValue, forKey: "viewer.previewRes")
            engine.previewScale = previewResolution.scale
            rebuildNow(refreshPlayer: true)
        }
    }
    /// MOGA: muestra/oculta el cuadro delimitador, gizmo X/Y/Z y manejadores de capa seleccionada en el visor.
    @Published var showLayerControls: Bool = UserDefaults.standard.object(forKey: "viewer.layerControls") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showLayerControls, forKey: "viewer.layerControls") }
    }
    /// MOGA: activa el tablero de transparencia (alfa) en el canvas del visor, como Toggle Transparency Grid en AE.
    @Published var showTransparencyGrid: Bool = UserDefaults.standard.bool(forKey: "viewer.transparencyGrid") {
        didSet {
            UserDefaults.standard.set(showTransparencyGrid, forKey: "viewer.transparencyGrid")
            engine.transparentBackground = showTransparencyGrid
            rebuildNow(refreshPlayer: true)
        }
    }
    var anyViewerGuideActive: Bool { showSafeMargins || showSocialSafe || showThirdsGrid || showCenterCrosshair }

    func togglePenTool() {
        if penToolActive {
            penToolActive = false
            return
        }
        pause()
        penToolActive = true
        if let cid = selection.first, let c = project.clips.first(where: { $0.id == cid }),
           let list = c.vectorMasks, !list.isEmpty {
            penMaskIndex = list.count - 1
        } else {
            penMaskIndex = 0
        }
    }

    /// Crea una nueva máscara de trazado libre (`.freeform`) en el clip indicado/seleccionado,
    /// o crea una **nueva capa Shape/Line independiente** encima del timeline si no hay ninguna capa seleccionada (filosofía After Effects).
    @discardableResult
    func startNewPenMask(on clipID: UUID? = nil, firstVertex: VectorMaskVertex? = nil) -> UUID? {
        pause()
        let targetID = clipID ?? selection.first(where: { id in
            project.clips.first(where: { $0.id == id })?.isTransformable == true
        })
        var mask = VectorMask(shape: .freeform)
        mask.path = VectorMaskPath(vertices: firstVertex.map { [$0] } ?? [], closed: false)
        if let id = targetID {
            var newIndex = 0
            mutate(action: "Pen Mask") { p in
                guard let i = p.index(of: id) else { return }
                var list = p.clips[i].vectorMasks ?? []
                list.append(mask)
                newIndex = list.count - 1
                p.clips[i].vectorMasks = list
            }
            selection = [id]
            penMaskIndex = newIndex
            penToolActive = true
            return id
        } else {
            // Sin capa seleccionada: crear SIEMPRE una capa Shape/Line propia en una pista libre superior (como After Effects).
            mask.strokeWidth = 8.0
            mask.fillEnabled = true
            let t = project.snapFrame(playhead)
            let dur = 5.0
            let freeTrack = project.freeTrack(.video, start: t, duration: dur)
            var solid = Clip(trackID: freeTrack ?? UUID(), kind: .solid, start: t, duration: dur)
            solid.color = RGBA(r: 0.96, g: 0.96, b: 0.98, a: 1)
            solid.vectorMasks = [mask]
            let newID = solid.id
            mutate(action: "Pen Shape Layer") { p in
                if freeTrack == nil {
                    solid.trackID = p.addTrack(.video)
                }
                p.clips.append(solid)
            }
            selection = [newID]
            penMaskIndex = 0
            penToolActive = true
            return newID
        }
    }

    // MARK: - After Effects Compositions & Pre-compose (⌘⌥P)

    /// Precompone los clips seleccionados (o `clipIDs`) en una nueva composición anidada y la coloca como una sola capa.
    @discardableResult
    func precomposeSelected(clipIDs: Set<UUID>? = nil, name: String? = nil) -> (comp: Composition, clip: Clip)? {
        let ids = clipIDs ?? selection
        guard !ids.isEmpty else { return nil }
        pause()
        var created: (comp: Composition, clip: Clip)?
        mutate(action: "Pre-compose") { p in
            created = p.precompose(clipIDs: ids, name: name)
        }
        if let res = created {
            selection = [res.clip.id]
        }
        return created
    }

    /// Cambia la composición activa en el timeline (`nil` = Main Comp, o UUID de una precomposición).
    func openComposition(_ id: UUID?) {
        guard project.activeCompID != id else { return }
        pause()
        penToolActive = false
        selection = []
        view.expandedTracks = TrackReveal()
        mutate(action: id == nil ? "Main Comp" : "Open Pre-comp") { p in
            _ = p.switchComposition(to: id)
        }
        seek(to: 0)
        fitRows()
    }

    /// Crea una nueva composición vacía estilo After Effects y la abre en el timeline.
    @discardableResult
    func createComposition(name: String? = nil) -> Composition {
        pause()
        let title = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? project.freeCompositionName("Comp")
        let comp = Composition(
            name: title,
            width: project.width, height: project.height, fps: project.fps,
            videoTracks: [Track(kind: .video), Track(kind: .video)],
            audioTracks: [Track(kind: .audio)],
            clips: []
        )
        mutate(action: "New Composition") { p in
            p.syncActiveComposition()
            var list = p.compositions ?? []
            list.append(comp)
            p.compositions = list
            _ = p.switchComposition(to: comp.id)
        }
        selection = []
        view.expandedTracks = TrackReveal()
        seek(to: 0)
        fitRows()
        return comp
    }
    /// Cambia el nombre de una composición (un paso de deshacer). Main Comp no tiene id: no se puede.
    @discardableResult
    func renameComposition(_ id: UUID, to name: String) -> Bool {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, project.composition(id) != nil else { return false }
        mutate(action: "Rename Composition") { p in p.renameComposition(id, to: title) }
        return true
    }

    /// Borra una composición y las capas que la usan, en un solo paso de deshacer. Si es la abierta, vuelve a Main.
    @discardableResult
    func deleteComposition(_ id: UUID) -> Bool {
        guard project.composition(id) != nil else { return false }
        let wasActive = project.activeCompID == id
        let gone = Set(project.clips.filter { $0.precompID == id }.map(\.id))
        pause()
        if wasActive {
            penToolActive = false
            view.expandedTracks = TrackReveal()
        }
        selection = wasActive ? [] : selection.subtracting(gone)
        mutate(action: "Delete Composition") { p in p.deleteComposition(id) }
        if wasActive { seek(to: 0) }
        fitRows()
        return true
    }

    /// Borrar desde la interfaz: pregunta antes si tiene contenido o está puesta como capa.
    func confirmDeleteComposition(_ id: UUID) {
        guard let comp = project.composition(id) else { return }
        let count = project.activeCompID == id ? project.clips.count : comp.clips.count
        let uses = project.compositionUses(id)
        if count > 0 || uses > 0 {
            let alert = MogaVideoEditAlert()
            alert.messageText = "Delete “\(comp.name)”?"
            alert.informativeText = "It contains \(count) layer\(count == 1 ? "" : "s") and is used as a layer \(uses) time\(uses == 1 ? "" : "s"). Those layers are removed too. You can undo this."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        deleteComposition(id)
    }

    /// Playback starts over from the beginning when it reaches the end.
    @Published var loop = UserDefaults.standard.bool(forKey: "loopPlayback") {
        didSet { UserDefaults.standard.set(loop, forKey: "loopPlayback") }
    }
    /// Only the viewer is shown, full screen.
    @Published var viewerOnly = false
    @Published var importCount = 0
    @Published var importError: String?
    /// El disco de los medios no da lo que el montaje pide para la vista previa: se avisa en el visor y
    /// se ofrecen los proxies, en vez de dejar la imagen quieta sin decir por qué.
    @Published var previewShortfall: PreviewLoad.Result?

    let view = TimelineViewState()
    let clock = Clock()
    let media = MediaStore()
    let meters = MeterState()
    let sourcePreview = SourcePreviewState()
    let engine = PlaybackEngine()
    let exports = ExportQueue()

    var playhead: Double = 0
    var tickHandlers: [() -> Void] = []
    /// Set while something is being dragged out of the library.
    var dragPayload: DragPayload?

    var undoStack: [Project] = []
    var redoStack: [Project] = []
    /// MOGA: el nombre de cada paso (para que el menú Deshacer diga qué deshace).
    var undoLabels: [String] = []
    var redoLabels: [String] = []
    /// For each redo step, the library items there were before it: so redoing a deletion takes the
    /// items away again, without touching anything imported since.
    var redoKnown: [Set<UUID>] = []
    var liveSnapshot: Project?
    var liveTimer: Timer?
    var rebuildPending = false
    var lastRebuild = 0.0

    /// Which tab this is, for what it keeps between launches (its recovery copy, what it reopens).
    /// The first tab's is empty, so a project from before tabs reopens in it.
    let slot: String
    /// A tab that isn't in front: it doesn't play or rebuild, and holds no decoded frames.
    var isBackground: Bool
    /// What it had open last time is still to be reopened (a tab not looked at since launch waits until it is).
    var needsRestore: Bool
    var rebuildOnWake = false

    init(slot: String = "", background: Bool = false) {
        self.slot = slot
        isBackground = background
        let args = CommandLine.arguments
        needsRestore = !args.contains("--selftest") && !args.contains("--open")
        defer { sourcePreview.engine = engine }
        engine.previewScale = previewResolution.scale
        engine.transparentBackground = showTransparencyGrid
        engine.onEnded = { [weak self] in
            guard let self else { return }
            if self.loop, self.project.duration > 0 {
                let start = self.loopSpan.start
                self.playhead = start
                self.engine.seek(to: start)
                self.engine.play()
                return
            }
            self.isPlaying = false
            self.playhead = self.project.duration
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                // Leaving macOS full screen while the viewer had it: back to the editor.
                if self?.viewerOnly == true, let window = note.object as? NSWindow {
                    self?.viewerOnly = false
                    ViewerScreen.exit(window)
                }
            }
        }
        // Back from another app: any media saved over there is opened again.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // A tab behind catches up when it's brought to the front.
                guard self?.isBackground == false else { return }
                self?.reloadChangedMedia()
                Task { await self?.syncFolders() }
            }
        }
        // A transcript ready: captions waiting for it appear.
        transcriptWatch = Transcripts.shared.$states.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.project.captions != nil else { return }
                self.transcriptVersion += 1
                self.objectWillChange.send()
                self.setNeedsRebuild()
            }
        }
        media.onStillLoaded = { [weak self] in self?.setNeedsRebuild() }
        media.onReverseReady = { [weak self] in self?.setNeedsRebuild() }
        media.onEnhanceReady = { [weak self] in self?.setNeedsRebuild() }
        Task {
            await BaseVideo.load()
            self.setNeedsRebuild()
            // `--open <project.room>` loads a project at launch.
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--open"), args.count > i + 1 {
                self.open(url: URL(fileURLWithPath: args[i + 1]))
                if let j = args.firstIndex(of: "--seek"), args.count > j + 1, let t = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.seek(to: t)
                }
                // `--pps N` (testing): the timeline zoomed to N points a second.
                if let j = args.firstIndex(of: "--pps"), args.count > j + 1, let v = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.setView(pps: CGFloat(v), scrollX: 0)
                }
                if let j = args.firstIndex(of: "--rows"), args.count > j + 1, let r = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.setView(rowHeight: CGFloat(r))
                    self.centerRows()
                }
                if args.contains("--select-first"), let first = self.project.clips.first {
                    self.selection = self.project.linked([first.id])
                }
                if args.contains("--reverse-first") { self.reverseSelection() }
                if args.contains("--edit-marker"), let m = self.project.markerList.dropFirst().first {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    self.editingMarker = m.id
                }
                // `--scrub-test` (testing): drags the playhead back and forth like a fast scrub, 60 moves a
                // second, and times how far the shown frame falls behind.
                // `--scrub-test [exact]` (testing): drags the playhead like a hand scrub (back and forth across
                // a few seconds, 60 moves a second) and counts how often the viewer's picture changes.
                // `--loop-test` (testing): plays the last two seconds on Loop, three times round, and reports
                // the longest wait between new frames in the viewer at each wrap (a frame is ~17-42 ms).
                if args.contains("--loop-test") {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    let d = self.project.duration
                    self.loop = true
                    // `--loop-test inout`: an in/out range in the middle instead of the whole timeline.
                    if args.contains("inout") { self.mutate { $0.inPoint = d * 0.3; $0.outPoint = d * 0.3 + 1.5 } }
                    self.seek(to: args.contains("inout") ? d * 0.3 + 1 : max(0, d - 2))
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    self.play()
                    var lastShown = -1.0, lastChange = CACurrentMediaTime(), prevPlayhead = self.playhead
                    var gaps: [(at: Double, gap: Double)] = [], wrapTimes: [Double] = []
                    let t0 = CACurrentMediaTime()
                    while CACurrentMediaTime() - t0 < 7.2 {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        let now = CACurrentMediaTime()
                        if self.engine.shownTime != lastShown {
                            if lastShown >= 0 { gaps.append((now, now - lastChange)) }
                            lastShown = self.engine.shownTime
                            lastChange = now
                        }
                        if self.playhead < prevPlayhead - 0.5 {
                            wrapTimes.append(now)
                            // What the viewer shows next, and where the playhead is, right after wrapping.
                            var firstShown = self.engine.shownTime
                            let ph = self.playhead
                            for _ in 0..<50 where firstShown > ph + 0.5 { try? await Task.sleep(nanoseconds: 1_000_000); firstShown = self.engine.shownTime }
                            FileHandle.standardError.write(String(format: "LOOP wrap: playhead %.4f, first frame shown %.4f (loop start %.4f)\n", ph, firstShown, self.loopSpan.start).data(using: .utf8)!)
                        }
                        prevPlayhead = self.playhead
                    }
                    let typical = gaps.map(\.gap).sorted()[gaps.count / 2]
                    let wraps = wrapTimes.map { w in
                        String(format: "%.0f ms", (gaps.filter { abs($0.at - w) < 0.5 }.map(\.gap).max() ?? 0) * 1000)
                    }
                    FileHandle.standardError.write(String(format: "LOOP typical frame %.0f ms\n", typical * 1000).data(using: .utf8)!)
                    self.pause()
                    FileHandle.standardError.write("LOOP wraps=\(wraps.count) longest gap at each: \(wraps.joined(separator: ", "))\n".data(using: .utf8)!)
                    exit(0)
                }
                if args.contains("--scrub-test") {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    // The made-ahead frames for what's on the timeline, unless testing without them.
                    let made = Date()
                    let videos = Set(self.project.clips.filter { $0.kind == .video }.compactMap(\.assetID))
                    while !args.contains("exact"), !videos.allSatisfy({ self.media.scrubCache.has($0) }), Date().timeIntervalSince(made) < 120 {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    FileHandle.standardError.write(String(format: "SCRUB frames ready after %.1fs\n", Date().timeIntervalSince(made)).data(using: .utf8)!)
                    let d = self.project.duration
                    let exact = args.contains("exact")
                    var last = -1.0, updates = 0
                    let t0 = Date()
                    for i in 0..<240 {
                        let u = Double(i) / 60
                        let t = min(d - 0.1, d * 0.2 + min(2.5, d * 0.35) * (1 - cos(u * 2.2)))
                        if exact { self.seek(to: t) } else { self.scrub(to: t) }
                        try? await Task.sleep(nanoseconds: 16_000_000)
                        if self.engine.shownTime != last { updates += 1; last = self.engine.shownTime }
                    }
                    let secs = Date().timeIntervalSince(t0)
                    let stop = Date()
                    while abs(self.engine.shownTime - self.playhead) > 1.5 / self.project.fps, Date().timeIntervalSince(stop) < 3 {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                    }
                    FileHandle.standardError.write(String(format: "SCRUB %@: viewer updated %.0f times a second, exact frame %.0f ms after stopping (shown %.3f, playhead %.3f)\n",
                                                          exact ? "exact" : "fast", Double(updates) / secs, Date().timeIntervalSince(stop) * 1000,
                                                          self.engine.shownTime, self.playhead).data(using: .utf8)!)
                    // The same moment, exact and from scrub frames: how far apart their colours are (0-255).
                    if !exact, let still = self.engine.lastFrame {
                        func mean(_ b: CVPixelBuffer) -> [Double] {
                            CVPixelBufferLockBaseAddress(b, .readOnly)
                            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
                            let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
                            guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return [] }
                            var sum = [0.0, 0.0, 0.0], n = 0.0
                            for y in stride(from: 0, to: h, by: 8) { for x in stride(from: 0, to: w, by: 8) {
                                let p = base + y * row + x * 4
                                sum[0] += Double(p[2]); sum[1] += Double(p[1]); sum[2] += Double(p[0]); n += 1 } }
                            return sum.map { $0 / n }
                        }
                        let a = mean(still)
                        _ = self.engine.showScrubFrame(at: self.playhead, cache: self.media.scrubCache)
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        if let scrubbed = self.engine.lastFrame, scrubbed !== still {
                            let b = mean(scrubbed)
                            FileHandle.standardError.write(String(format: "SCRUB colour exact RGB %.1f %.1f %.1f, scrub frame %.1f %.1f %.1f\n",
                                                                  a[0], a[1], a[2], b[0], b[1], b[2]).data(using: .utf8)!)
                        }
                        self.engine.endScrubFrames()
                    }
                    // One seek at a time, each to somewhere new: how long until its frame is on screen.
                    var waits: [Double] = []
                    for i in 0..<24 {
                        let t = d * (0.1 + 0.8 * Double((i * 7) % 24) / 24)
                        let asked = Date()
                        if exact { self.seek(to: t) } else { self.scrub(to: t) }
                        while abs(self.engine.shownTime - self.playhead) > (exact ? 1.5 / self.project.fps : 0.8), Date().timeIntervalSince(asked) < 2 {
                            try? await Task.sleep(nanoseconds: 1_000_000)
                        }
                        waits.append(Date().timeIntervalSince(asked) * 1000)
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    waits.sort()
                    FileHandle.standardError.write(String(format: "SEEK %@: median %.0f ms, slowest %.0f ms (shown vs asked: %.3f / %.3f)\n", exact ? "exact" : "fast",
                                                          waits[waits.count / 2], waits.last!, self.engine.shownTime, self.playhead).data(using: .utf8)!)
                }
                if args.contains("--show-export") { self.showExport = true }
                if args.contains("--show-agents") { self.showAgents = true }
                // `--import-test <file>` (testing): imports it and times its Media poster and a timeline frame.
                // `--import-offer`: offering to match the sequence to it, as a drop does.
                if let k = args.firstIndex(of: "--import-test"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let t0 = Date()
                    self.importFiles([url], offerMatch: args.contains("--import-offer")) { assets in
                        guard let a = assets.first else { return }
                        FileHandle.standardError.write(String(format: "IMPORT imported %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                        if args.contains("--to-timeline") {
                            let payload = DragPayload.asset(a.id)
                            self.insert(self.makeClips(payload, at: 0, videoTrack: self.project.videoTracks[0].id, audioTrack: self.project.audioTracks[0].id))
                        }
                        Task { @MainActor in
                            var poster = false, frame = false
                            while Date().timeIntervalSince(t0) < 120, !(poster && frame) {
                                if !poster, self.media.posters[a.id] != nil {
                                    poster = true
                                    FileHandle.standardError.write(String(format: "IMPORT poster %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                                }
                                if !frame, self.media.thumbnail(asset: a.id, time: a.duration / 2) != nil {
                                    frame = true
                                    FileHandle.standardError.write(String(format: "IMPORT frame %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                                }
                                try? await Task.sleep(nanoseconds: 50_000_000)
                            }
                            if !poster { FileHandle.standardError.write("IMPORT poster never\n".data(using: .utf8)!) }
                        }
                    }
                }
                // `--switch-theme light` (testing): change the theme while running, as Settings does.
                if let k = args.firstIndex(of: "--switch-theme"), args.count > k + 1, let theme = AppTheme(rawValue: args[k + 1]) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    ThemeStore.shared.theme = theme
                }
                // `--scrub-test` (testing): how long a hover-scrub frame takes once the strips are made.
                if args.contains("--scrub-test") {
                    try? await Task.sleep(nanoseconds: 12_000_000_000)
                    for a in self.project.assets where a.kind == .video {
                        var hits = 0
                        let t0 = CACurrentMediaTime()
                        for i in 0...100 where self.media.instantFrame(asset: a, at: Double(i) / 100) != nil { hits += 1 }
                        let ms = (CACurrentMediaTime() - t0) * 1000 / 101
                        FileHandle.standardError.write("SCRUB \(a.name) \(hits)/101 frames ready, \(String(format: "%.2f", ms)) ms each\n".data(using: .utf8)!)
                    }
                }
                // `--media-menu header|empty` (testing): right-click the Media panel's header or the space under its list.
                if let k = args.firstIndex(of: "--media-menu"), args.count > k + 1,
                   let r = MagicAnchors.rect("libraryList"), let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let at = args[k + 1] == "header" ? NSPoint(x: r.minX + 60, y: r.maxY + 22) : NSPoint(x: r.midX, y: r.minY + 30)
                    if let e = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        DispatchQueue.main.async { w.sendEvent(e) }
                    }
                }
                // `--toggle-time` (testing): switch Show time as a few times, as clicking it would.
                if args.contains("--toggle-time") {
                    for _ in 0..<4 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        let before = self.playhead
                        ThemeStore.shared.timeStyle = ThemeStore.shared.timeStyle == .simple ? .timecode : .simple
                        var seen: [Double] = []
                        for _ in 0..<6 { try? await Task.sleep(nanoseconds: 50_000_000); seen.append(self.playhead) }
                        FileHandle.standardError.write("TOGGLE TIME \(ThemeStore.shared.timeStyle) playhead \(before) -> \(seen)\n".data(using: .utf8)!)
                    }
                }
                // `--scenes <file>` (testing): what Vision sees in a video, every label it gives at 0.2 or more.
                if let k = args.firstIndex(of: "--scenes"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let d = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 5
                    let tags = await SceneTagStore.seeVideo(url, duration: d)
                    let all = await SceneTagStore.allLabels(url, duration: d)
                    FileHandle.standardError.write("SCENES kept: \(tags?.tags.map { "\($0.name) \($0.confidence)" }.joined(separator: ", ") ?? "-")\nSCENES all: \(all)\n".data(using: .utf8)!)
                }
                // `--transcribe <file>` (testing): hear a file and log its words with their times.
                if let k = args.firstIndex(of: "--transcribe"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let t0 = Date()
                    let heard = await Transcripts.transcribe(url)
                    let t: Transcript? = { if case .heard(let x) = heard { return x } else { return nil } }()
                    let words = t?.words.map { String(format: "%.2f-%.2f %@", $0.start, $0.end, $0.text) }.joined(separator: " | ") ?? "nil"
                    FileHandle.standardError.write("TRANSCRIBE \(String(format: "%.1f", Date().timeIntervalSince(t0)))s [\(t?.language ?? "-")] \(words)\n".data(using: .utf8)!)
                }
                if args.contains("--play") { self.play() }
                // `--captions-test <file> <out.png>` (testing): captions a clip of someone talking, logs the
                // captions once what's said has been heard, and draws one over grey to the PNG.
                if let k = args.firstIndex(of: "--captions-test"), args.count > k + 2 {
                    self.importFiles([URL(fileURLWithPath: args[k + 1])], offerMatch: false) { assets in
                        guard let a = assets.first else { return }
                        let v = self.project.videoTracks[0].id, au = self.project.audioTracks[0].id
                        self.insert(self.makeClips(.asset(a.id), at: 0, videoTrack: v, audioTrack: au))
                        let n = self.addCaptions(to: [])
                        Task { @MainActor in
                            let t0 = CACurrentMediaTime()
                            while self.captionBlocks.isEmpty, CACurrentMediaTime() - t0 < 120 {
                                try? await Task.sleep(nanoseconds: 250_000_000)
                            }
                            let blocks = self.captionBlocks
                            var log = "CAPTIONS clips=\(n) blocks=\(blocks.count) after \(Int(CACurrentMediaTime() - t0))s\n"
                            for b in blocks { log += String(format: "  %.2f-%.2f  ", b.start, b.end) + b.text + "\n" }
                            if let b = blocks.dropFirst().first ?? blocks.first, let track = self.project.captions {
                                let size = CGSize(width: 1920, height: 1080)
                                let layers = CaptionRenderer.layers([b], style: track.style)
                                let t = b.words.count > 1 ? (b.words[1].start + b.words[1].end) / 2 : (b.start + b.end) / 2
                                let grey = CIImage(color: CIColor(red: 0.45, green: 0.5, blue: 0.55)).cropped(to: CGRect(origin: .zero, size: size))
                                let image = layers.first { t >= $0.start && t < $0.end }?.image(output: size).map { $0.composited(over: grey) } ?? grey
                                if let cg = TimelineCompositor.context.createCGImage(image, from: CGRect(origin: .zero, size: size)) {
                                    let rep = NSBitmapImageRep(cgImage: cg)
                                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[k + 2]))
                                }
                            }
                            // The AI's fix: the second caption retyped, the third taken out.
                            if blocks.count >= 3 {
                                let out = try? await MCPTools.call("set_captions", ["edit": [["at": (blocks[1].start + blocks[1].end) / 2, "text": "We made MogaVideoEdit"],
                                                                                            ["at": blocks[2].start + 0.01, "text": ""]]], model: self, client: nil)
                                let now = self.captionBlocks
                                log += "CAPTIONS edit via set_captions: \(out == nil ? "failed" : "ok")\n"
                                for b in now.prefix(4) { log += String(format: "  %.2f-%.2f  ", b.start, b.end) + b.text + "\n" }
                            }
                            FileHandle.standardError.write(log.data(using: .utf8)!)
                        }
                    }
                }
                // `--handoff-test <file>` (testing): plays two copies of a clip, moves the second while playing,
                // and logs how evenly the playhead kept moving (the longest it stood still).
                if let k = args.firstIndex(of: "--handoff-test"), args.count > k + 1 {
                    self.importFiles([URL(fileURLWithPath: args[k + 1])], offerMatch: false) { assets in
                        guard let a = assets.first else { return }
                        let v = self.project.videoTracks[0].id, au = self.project.audioTracks[0].id
                        let len = min(a.duration, 4)
                        var clips = self.makeClips(.asset(a.id), at: 0, videoTrack: v, audioTrack: au)
                        clips += self.makeClips(.asset(a.id), at: a.duration, videoTrack: v, audioTrack: au)
                        self.insert(clips)
                        // `--handoff-hdr`: in an HDR project.
                        if args.contains("--handoff-hdr") { self.project.hdr = true }
                        Task { @MainActor in
                            // `--handoff-captions`: with the clips captioned (heard first).
                            if args.contains("--handoff-captions") {
                                self.addCaptions(to: [])
                                if let url = self.media.soundURL(a.id) { _ = await Transcripts.shared.ready(url) }
                                FileHandle.standardError.write("CAPTIONS \(self.captionBlocks.count)\n".data(using: .utf8)!)
                            }
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            if args.contains("--handoff-loop") {
                                self.project.inPoint = 0.5
                                self.project.outPoint = 2.0
                                self.loop = true
                            }
                            self.play()
                            var samples: [(wall: Double, head: Double)] = []
                            let t0 = CACurrentMediaTime()
                            var moved = false, moves = 0
                            var lastShown = -1.0, lastChange = CACurrentMediaTime(), frameGap = 0.0, backward = 0
                            while CACurrentMediaTime() - t0 < 3.5 {
                                if args.contains("--handoff-mute"), !moved, CACurrentMediaTime() - t0 > 1 {
                                    // `--handoff-mute`: mutes and unmutes the first audio track instead.
                                    moved = true
                                    FileHandle.standardError.write("MUTE on\n".data(using: .utf8)!)
                                    self.mutate { $0.audioTracks[0].muted = true }
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 700_000_000)
                                        FileHandle.standardError.write("MUTE off\n".data(using: .utf8)!)
                                        self.mutate { $0.audioTracks[0].muted = false }
                                    }
                                }
                                if moves < (args.contains("--handoff-none") ? 0 : 3), CACurrentMediaTime() - t0 > 1 + Double(moves) * 0.8 {
                                    moves += 1
                                    moved = true
                                    let second = self.project.clips.filter { $0.start > 0.5 }.map(\.id)
                                    if args.contains("--handoff-track") {
                                        // `--handoff-track`: the second copy goes up a track instead (V1→V2, A1→A2).
                                        self.mutate { p in
                                            let v2 = p.videoTracks[1].id, a2 = p.audioTracks[1].id
                                            for id in second { if let i = p.index(of: id) { p.clips[i].trackID = p.clips[i].kind == .audio ? a2 : v2 } }
                                        }
                                    } else {
                                        self.mutate { p in for id in second { if let i = p.index(of: id) { p.clips[i].start += 0.5 } } }
                                    }
                                }
                                if CACurrentMediaTime() - t0 > 0.5 { samples.append((CACurrentMediaTime(), self.playhead)) }
                                if CACurrentMediaTime() - t0 > 0.5, self.engine.shownTime != lastShown {
                                    let now = CACurrentMediaTime()
                                    if lastShown >= 0 { frameGap = max(frameGap, now - lastChange); if self.engine.shownTime < lastShown { backward += 1 } }
                                    lastShown = self.engine.shownTime
                                    lastChange = now
                                }
                                try? await Task.sleep(nanoseconds: 2_000_000)
                            }
                            var stall = 0.0, since = samples[0].wall
                            for i in 1..<samples.count {
                                if samples[i].head > samples[i - 1].head + 1e-6 { since = samples[i].wall } else { stall = max(stall, samples[i].wall - since) }
                            }
                            let drift = (samples.last!.head - samples[0].head) - (samples.last!.wall - samples[0].wall)
                            FileHandle.standardError.write(String(format: "HANDOFF longest still %.0f ms, drift %.0f ms, playing=%@ len=%.1f, moves %d, longest between viewer frames %.0f ms, backward %d\n",
                                                                  stall * 1000, drift * 1000, self.isPlaying ? "yes" : "no", len, moves, frameGap * 1000, backward).data(using: .utf8)!)
                        }
                    }
                }
                if args.contains("--magic") {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    LocalMagic.run("", model: self)
                }
                if args.contains("--magic-ask") {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    // `--magic-tab claude|chatgpt|local` picks the tab first.
                    if let k = args.firstIndex(of: "--magic-tab"), args.count > k + 1, let tab = MagicAgent.Tab(rawValue: args[k + 1]) {
                        MagicAgent.shared.tab = tab
                    }
                    MagicAgent.shared.asking = true
                    // `--magic-reopen` (testing): close the popover and open it again, as after looking around.
                    if args.contains("--magic-reopen") {
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        MagicAgent.shared.asking = false
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        FileHandle.standardError.write("MAGIC REOPEN kept \"\(MagicAgent.shared.prompt)\"\n".data(using: .utf8)!)
                        MagicAgent.shared.asking = true
                    }
                }
                // `--magic-note` (testing): shows a sample finished note.
                if args.contains("--magic-note") {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    MagicAgent.shared.note = MagicAgent.Note(agent: .chatgpt, text: "I cut it from 12 seconds to 8, took out the repeated shots, and timed the cuts to the music. Your library has no sound effects, so I couldn't add any.", changed: true, detail: "GPT-6.2-Sol · Low · 56s")
                }
                // `--magic-local "request"` (testing): Local Magic with a request, read on this Mac.
                if let k = args.firstIndex(of: "--magic-local"), args.count > k + 1 {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    LocalMagic.run(args[k + 1], model: self)
                }
                // `--magic-ai claude|chatgpt "request"` (testing): Magic with an AI, logged to stderr.
                if let k = args.firstIndex(of: "--magic-ai"), args.count > k + 1,
                   let kind = MagicAgent.Kind(rawValue: args[k + 1]) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let request = args.count > k + 2 && !args[k + 2].hasPrefix("--") ? args[k + 2] : ""
                    MagicAgent.shared.start(request: request, with: kind, model: self)
                }
                if args.contains("--curve-menu") {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    let (menu, current) = CurveMenu.menu(selection: .easeIn, rising: true) { _ in }
                    menu.popUp(positioning: current, at: NSPoint(x: 400, y: 600), in: nil)
                }
                // `--queue-exports <dir>`: queues a 4K HEVC and a WAV export, for checking the queue.
                if let k = args.firstIndex(of: "--queue-exports"), args.count > k + 1 {
                    let dir = URL(fileURLWithPath: args[k + 1])
                    var video = ExportSettings()
                    video.height = 2160
                    video.codec = .hevc
                    var audio = ExportSettings()
                    audio.format = .wav
                    self.exports.add(project: self.project, media: self.media, settings: video, url: dir.appendingPathComponent("queued_4k.mp4"))
                    self.exports.add(project: self.project, media: self.media, settings: audio, url: dir.appendingPathComponent("queued.wav"))
                }
                if args.contains("--viewer-fullscreen") {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    self.toggleViewerFullScreen()
                }
            } else if !args.contains("--selftest") {
                // Files that opened the app have arrived by the time launching ends.
                for _ in 0..<100 where AppDelegate.shared?.launching == true { try? await Task.sleep(nanoseconds: 20_000_000) }
                if !self.isBackground { self.restoreIfNeeded() }
            }
        }
        if audioScrub, !background { scrubber.warmUp() }
        if !CommandLine.arguments.contains("--selftest") {
            autosaveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autosaveIfIdle() }
            }
        }
    }

    // MARK: Autosave and recovery

    var autosaveTimer: Timer?
    var lastEdit = Date.distantPast
    var lastRecovered: Project?
    let autosaveQueue = DispatchQueue(label: "mogavideoedit.autosave", qos: .utility)
    var autosaveInFlight = false

    deinit {
        if gateActive { PlaybackGate.endPlayback() }
    }

    /// Unsaved work on an untitled project is kept here, and reopened on the next launch (one for each tab).
    var recoveryURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MogaVideoEdit/Recovery", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Test launches (`--open`, `--selftest`) keep theirs apart, so they never touch a real tab's.
        let args = CommandLine.arguments
        if args.contains("--open") || args.contains("--selftest") { return dir.appendingPathComponent("Untitled (test).mogaproj") }
        let newURL = dir.appendingPathComponent(slot.isEmpty ? "Untitled.mogaproj" : "Untitled \(slot).mogaproj")
        let legacyURL = dir.appendingPathComponent(slot.isEmpty ? "Untitled.room" : "Untitled \(slot).room")
        if !FileManager.default.fileExists(atPath: newURL.path), FileManager.default.fileExists(atPath: legacyURL.path) {
            return legacyURL
        }
        return newURL
    }

    /// This tab's own name for a setting it keeps between launches.
    func slotKey(_ key: String) -> String { slot.isEmpty ? key : key + "." + slot }

    /// What to reopen at launch: a project file's path, or "untitled" for the recovery copy.
    var lastSession: String? {
        get { UserDefaults.standard.string(forKey: slotKey("lastSession")) }
        set {
            guard !CommandLine.arguments.contains("--open"), !CommandLine.arguments.contains("--selftest") else { return }
            UserDefaults.standard.set(newValue, forKey: slotKey("lastSession"))
        }
    }

    /// The tab is closed for good: what it kept for next time goes.
    func forgetSlot() {
        try? FileManager.default.removeItem(at: recoveryURL)
        UserDefaults.standard.removeObject(forKey: slotKey("lastSession"))
        UserDefaults.standard.removeObject(forKey: slotKey("recoveryFor"))
        autosaveTimer?.invalidate()
        autosaveTimer = nil
    }

    /// Settings > General > Auto-save. On (the default), a saved project is written in place as you edit.
    /// Off, the project file changes only on Save; edits still go to the recovery copy, so a crash loses nothing.
    static let autosaveKey = "autosave"
    static var autosaves: Bool { UserDefaults.standard.object(forKey: autosaveKey) as? Bool ?? true }
    /// The project file the recovery copy holds unsaved changes to, when Auto-save is off.
    var recoveryFor: String? {
        get { UserDefaults.standard.string(forKey: slotKey("recoveryFor")) }
        set {
            guard !CommandLine.arguments.contains("--open"), !CommandLine.arguments.contains("--selftest") else { return }
            UserDefaults.standard.set(newValue, forKey: slotKey("recoveryFor"))
        }
    }

    /// Two seconds after the last change, and never in the middle of a drag: a saved project is
    /// saved in place (or, with Auto-save off, kept in the recovery copy), and untitled work goes to the recovery copy.
    /// Encodes and writes atomically on a background queue so Dropbox/iCloud/disk fsync never stalls playback.
    func autosaveIfIdle() {
        guard isDirty, liveSnapshot == nil, !needsRestore, !autosaveInFlight, Date().timeIntervalSince(lastEdit) > 2 else { return }
        if let url = fileURL, Self.autosaves {
            // Copies dropped from Photos while it was unsaved go beside the project first.
            adoptHeldMedia(projectDir: url.deletingLastPathComponent())
            var saved = project
            let snapshot = project
            saved.stampRelativePaths(projectDir: url.deletingLastPathComponent())
            let removeRecovery = recoveryFor != nil
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let ok: Bool
                if let data = try? encoder.encode(SavedDocument(project: saved)) {
                    ok = (try? data.write(to: url, options: .atomic)) != nil
                    if ok && removeRecovery { try? FileManager.default.removeItem(at: recURL) }
                } else {
                    ok = false
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok else { return }
                        self.recoveryFor = nil
                        self.lastRecovered = nil
                        self.lastSession = url.path
                        if self.project == snapshot { self.isDirty = false }
                    }
                }
            }
        } else if let url = fileURL {
            guard lastRecovered != project else { return }
            let snapshot = project
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let ok: Bool
                if let data = try? JSONEncoder().encode(SavedDocument(project: snapshot)) {
                    ok = (try? data.write(to: recURL, options: .atomic)) != nil
                } else {
                    ok = false
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok else { return }
                        self.lastRecovered = snapshot
                        self.recoveryFor = url.path
                        self.lastSession = url.path
                    }
                }
            }
        } else if project.isEmptyDocument {
            let recURL = recoveryURL
            autosaveQueue.async { try? FileManager.default.removeItem(at: recURL) }
            if lastSession == "untitled" { lastSession = nil }
        } else if lastRecovered != project {
            let snapshot = project
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let ok: Bool
                if let data = try? JSONEncoder().encode(SavedDocument(project: snapshot)) {
                    ok = (try? data.write(to: recURL, options: .atomic)) != nil
                } else {
                    ok = false
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok else { return }
                        self.lastRecovered = snapshot
                        self.recoveryFor = nil
                        self.lastSession = "untitled"
                    }
                }
            }
        }
    }

    func autosaveNow() {
        // Not reopened yet: what it keeps on disk is left as it is.
        guard !needsRestore else { return }
        commitLive()
        if let url = fileURL, Self.autosaves {
            guard isDirty else { return }
            write(to: url)
            // The save failed: the changes wait in the recovery copy.
            if isDirty, let data = try? JSONEncoder().encode(SavedDocument(project: project)),
               (try? data.write(to: recoveryURL, options: .atomic)) != nil {
                lastRecovered = project
                recoveryFor = url.path
            }
            lastSession = url.path
        } else if let url = fileURL {
            // Auto-save off: the file is left alone, and the changes wait in the recovery copy.
            guard isDirty, lastRecovered != project else { return }
            if let data = try? JSONEncoder().encode(SavedDocument(project: project)) {
                try? data.write(to: recoveryURL, options: .atomic)
                lastRecovered = project
                recoveryFor = url.path
                lastSession = url.path
            }
        } else if project.isEmptyDocument {
            try? FileManager.default.removeItem(at: recoveryURL)
            if lastSession == "untitled" { lastSession = nil }
        } else if isDirty, lastRecovered != project {
            let encoder = JSONEncoder()
            if let data = try? encoder.encode(SavedDocument(project: project)) {
                try? data.write(to: recoveryURL, options: .atomic)
                lastRecovered = project
                recoveryFor = nil
                lastSession = "untitled"
            }
        }
    }

    /// Unsaved changes are let go: the recovery copy is removed, and the project counts as unchanged.
    func dropUnsaved() {
        try? FileManager.default.removeItem(at: recoveryURL)
        recoveryFor = nil
        lastRecovered = nil
        isDirty = false
        if fileURL == nil, lastSession == "untitled" { lastSession = nil }
    }

    /// Opens whatever was being worked on last time: the project file, or untitled work from the
    /// recovery copy. Nothing to reopen leaves the empty project that's already there.
    func restoreIfNeeded() {
        guard needsRestore else { return }
        needsRestore = false
        restoreLastSession()
    }

    func restoreLastSession() {
        guard let last = lastSession else { return }
        if last == "untitled" {
            guard let data = try? Data(contentsOf: recoveryURL),
                  let doc = try? JSONDecoder().decode(SavedDocument.self, from: data) else { return }
            load(doc.project, url: nil, offerLocate: true)
            lastRecovered = doc.project
            isDirty = true
        } else if FileManager.default.fileExists(atPath: last) {
            let url = URL(fileURLWithPath: last)
            open(url: url)
            // Unsaved changes to it from last time (Auto-save off) come back, still unsaved.
            if recoveryFor == last, let data = try? Data(contentsOf: recoveryURL),
               var doc = try? JSONDecoder().decode(SavedDocument.self, from: data) {
                doc.project.resolveMovedMedia(projectDir: url.deletingLastPathComponent())
                load(doc.project, url: url, offerLocate: true)
                lastRecovered = doc.project
                isDirty = true
            }
        } else if recoveryFor == last, let data = try? Data(contentsOf: recoveryURL),
                  let doc = try? JSONDecoder().decode(SavedDocument.self, from: data) {
            // The file can't be reached (its drive is unplugged, say): the unsaved changes still come back.
            load(doc.project, url: URL(fileURLWithPath: last), offerLocate: true)
            lastRecovered = doc.project
            isDirty = true
        }
    }

    func open(url: URL) {
        do {
            var doc = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: url))
            doc.project.resolveMovedMedia(projectDir: url.deletingLastPathComponent())
            load(doc.project, url: url, offerLocate: true)
            noteRecent(url)
            // Test launches (`--open`, `--selftest`) don't change what opens next time.
            if !CommandLine.arguments.contains("--selftest"), !CommandLine.arguments.contains("--open") { lastSession = url.path }
        } catch {
            importError = "Couldn't open \(url.lastPathComponent)."
        }
    }

    var title: String {
        if needsRestore, let last = lastSession, last != "untitled" { return URL(fileURLWithPath: last).deletingPathExtension().lastPathComponent }
        return fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }
    /// For its tab: unsaved changes, including ones waiting in a tab not reopened yet.
    var showsUnsaved: Bool {
        guard needsRestore, let last = lastSession else { return isDirty }
        return last == "untitled" || recoveryFor == last
    }
    /// The project file open in this tab (or to be, once it's reopened).
    var openPath: String? {
        if needsRestore, let last = lastSession, last != "untitled" { return last }
        return fileURL?.standardizedFileURL.path
    }
    /// Nothing in it: opening something can use this tab rather than a new one.
    var isBlank: Bool {
        !needsRestore && fileURL == nil && project.isEmptyDocument && (project.folders ?? []).isEmpty
    }

    // MARK: Tabs in the background

    /// Sent behind another tab: playback stops and the player lets go of its frames and sound.
    func suspend() {
        guard !isBackground else { return }
        if isPlaying { pause() }
        commitLive()
        skim(to: nil)
        sourcePreview.clear()
        isBackground = true
        rebuildOnWake = true
        engine.unload()
        scrubber.shutDown()
    }

    /// Brought to the front again: the settings shared by all tabs are read again and the player is rebuilt.
    func resume() {
        let d = UserDefaults.standard
        if let v = d.object(forKey: "skimming") as? Bool, v != skimming { skimming = v }
        if let v = d.object(forKey: "thumbnails") as? Bool, v != thumbnails { thumbnails = v }
        if d.bool(forKey: "stickyEdges") != sticky { sticky = d.bool(forKey: "stickyEdges") }
        if d.bool(forKey: "loopPlayback") != loop { loop = d.bool(forKey: "loopPlayback") }
        if d.bool(forKey: "audioScrub") != audioScrub { audioScrub = d.bool(forKey: "audioScrub") }
        guard isBackground else { return }
        isBackground = false
        if audioScrub { scrubber.warmUp() }
        if AppDelegate.shared?.launching != true { restoreIfNeeded() }
        if rebuildOnWake { rebuildOnWake = false; setNeedsRebuild() }
        reloadChangedMedia()
        Task { await syncFolders() }
    }
    var canUndo: Bool { !undoStack.isEmpty || liveSnapshot != nil }
    /// MOGA: lo que el menú Deshacer va a deshacer ("Transform", "Camera"…), si se sabe.
    var undoActionName: String? {
        guard let last = undoLabels.last, !last.isEmpty else { return nil }
        return last
    }
    var canRedo: Bool { !redoStack.isEmpty }

    // MARK: Mutation & undo

    /// One undoable change. `action` es lo que dirá el menú Deshacer ("Transform", "Camera"…).
    /// Trailing-closure form: `mutate(action: "Name") { p in … }` (forward-matches the closure, no Swift 6 warning).
    func mutate(action: String, _ body: (inout Project) -> Void) { mutate(body, action: action) }

    func mutate(_ body: (inout Project) -> Void, action: String? = nil) {
        commitLive()
        var p = project
        body(&p)
        p.sanitize()
        guard p != project else { return }
        undoStack.append(project)
        undoLabels.append(action ?? "")
        if undoStack.count > 200 { undoStack.removeFirst(); if !undoLabels.isEmpty { undoLabels.removeFirst() } }
        redoStack.removeAll()
        redoLabels.removeAll()
        redoKnown.removeAll()
        project = p
        didChange()
    }

    /// A change that belongs to the last undo step (Magic's captions on the cut it just made): one Undo takes
    /// back both. With nothing to undo, it's a step of its own.
    func amendLastStep(_ body: (inout Project) -> Void) {
        commitLive()
        guard !undoStack.isEmpty else { return mutate(body) }
        var p = project
        body(&p)
        p.sanitize()
        guard p != project else { return }
        redoStack.removeAll()
        redoLabels.removeAll()
        redoKnown.removeAll()
        project = p
        didChange()
    }

    /// Continuous change (drag, slider). Coalesces into a single undo step.
    func live(autoCommit: Bool = true, _ body: (inout Project) -> Void) {
        var p = project
        body(&p)
        guard p != project else { return }
        if liveSnapshot == nil { liveSnapshot = project }
        let gainsChanged = p.audioTracks.count == project.audioTracks.count
            && zip(p.audioTracks, project.audioTracks).contains { $0.gainDB != $1.gainDB }
        project = p
        // Track gain drags take effect immediately on `AudioStream` without waiting for the 30ms rebuild timer.
        if gainsChanged {
            engine.audio.setTrackGains(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, Float(dbToLinear($0.gainDB))) }))
        }
        isDirty = true
        setNeedsRebuild()
        liveTimer?.invalidate()
        liveTimer = nil
        if autoCommit {
            liveTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.commitLive() }
            }
        }
    }

    /// Throws away a live change that hasn't been committed: back to how it was, with no undo step.
    func discardLive() {
        liveTimer?.invalidate()
        liveTimer = nil
        guard let snapshot = liveSnapshot else { return }
        liveSnapshot = nil
        project = snapshot
        setNeedsRebuild()
    }

    func commitLive() {
        liveTimer?.invalidate()
        liveTimer = nil
        guard let snapshot = liveSnapshot else { return }
        liveSnapshot = nil
        if snapshot != project {
            undoStack.append(snapshot)
            undoLabels.append("")
            if undoStack.count > 200 { undoStack.removeFirst(); if !undoLabels.isEmpty { undoLabels.removeFirst() } }
            redoStack.removeAll()
            redoLabels.removeAll()
        redoKnown.removeAll()
        }
    }

    func undo() {
        commitLive()
        guard var prev = undoStack.popLast() else { return }
        redoStack.append(project)
        redoLabels.append(undoLabels.popLast() ?? "")
        redoKnown.append(Set(prev.assets.map(\.id)))
        // The library isn't undone (imports and relinks stay), except that items a step deleted come back.
        prev.assets = Self.restoring(prev.assets, into: project.assets)
        // Except items whose file was deleted from a linked folder, unless this step's clips use them.
        let usedThen = Set(prev.clips.compactMap(\.assetID))
        prev.assets.removeAll { droppedFromDisk.contains($0.id) && !usedThen.contains($0.id) }
        Self.keepFolders(&prev, from: project, importing: importingFolders)
        // Magic's prompt history isn't undone either.
        prev.magicHistory = project.magicHistory
        project = prev
        didChange()
    }

    /// Linked folders follow the library: those of either version that still hold something are kept.
    static func keepFolders(_ p: inout Project, from now: Project, importing: Set<UUID>) {
        var folders = now.folders ?? []
        for f in p.folders ?? [] where !folders.contains(where: { $0.id == f.id }) { folders.append(f) }
        p.folders = folders.isEmpty ? nil : folders
        let hidden = Array(Set((p.hiddenMedia ?? []) + (now.hiddenMedia ?? [])))
        p.hiddenMedia = hidden.isEmpty ? nil : hidden
        p.pruneFolders(keeping: importing)
    }

    /// The library now, with any items from `earlier` that are missing put back where they were.
    static func restoring(_ earlier: [MediaAsset], into now: [MediaAsset]) -> [MediaAsset] {
        let current = Dictionary(now.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let earlierIDs = Set(earlier.map(\.id))
        return earlier.map { current[$0.id] ?? $0 } + now.filter { !earlierIDs.contains($0.id) }
    }

    func redo() {
        commitLive()
        guard var next = redoStack.popLast() else { return }
        if let l = redoLabels.popLast() { undoLabels.append(l) }
        let known = redoKnown.popLast() ?? []
        undoStack.append(project)
        // Items the step deleted go again; everything else in the library stays as it is now.
        let deleted = known.subtracting(next.assets.map(\.id))
        next.assets = project.assets.filter { !deleted.contains($0.id) }
        Self.keepFolders(&next, from: project, importing: importingFolders)
        next.magicHistory = project.magicHistory
        project = next
        didChange()
    }

    func didChange() {
        if !captionSelection.isEmpty {
            let ids = Set(captionBlocks.map(\.id))
            let valid = captionSelection.intersection(ids)
            if valid != captionSelection { captionSelection = valid }
        }
        if project.captions == nil { captionsFocused = false }
        // Muting, soloing and track gain are heard at once, not after the rebuild.
        engine.audio.setAudible(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, project.isAudible($0)) }))
        engine.audio.setTrackGains(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, Float(dbToLinear($0.gainDB))) }))
        let valid = selection.intersection(Set(project.clips.map(\.id)))
        if valid != selection { selection = valid }
        isDirty = true
        // Adding or removing a video track moves the video/audio gap; keep it where it was on screen.
        let above = rowsAbove
        if lastRowsAbove > 0, above != lastRowsAbove {
            setView(scrollY: view.scrollY + above - lastRowsAbove)
        } else {
            clampView()
        }
        setNeedsRebuild()
    }

    /// Set while the magic show is building a cut, so the player isn't rebuilt every frame.
    var rebuildSuspended = false {
        didSet { if !rebuildSuspended { setNeedsRebuild() } }
    }

    func setNeedsRebuild() {
        if isBackground { rebuildOnWake = true; return }
        guard !rebuildPending, !rebuildSuspended else { return }
        rebuildPending = true
        let wait = max(0, 0.03 - (CACurrentMediaTime() - lastRebuild))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.rebuildNow() }
        }
    }

    /// Applies a change waiting to be rebuilt now, so the viewer shows it before anything else moves (a zoom
    /// dot dragged on its graph: the curve first, then the playhead to the dot).
    func flushRebuild() {
        rebuildNow()
    }

    func rebuildNow(refreshPlayer: Bool = true) {
        guard rebuildPending else { return }
        rebuildPending = false
        if isBackground { rebuildOnWake = true; return }
        lastRebuild = CACurrentMediaTime()
        engine.rebuild(project: project, media: media, at: playhead, refresh: refreshPlayer)
        // Defer full-timeline AudioScrubber re-rendering while actively playing so mute/solo/live edits
        // don't spin up a background full-length audio decode competing with playback.
        if audioScrub, !isPlaying { scrubber.prepare(project: project, media: media) }
        if isPlaying && engine.isEmpty { isPlaying = false }
    }

    // MARK: Transport

    /// When the viewer last drew (its display link, every screen refresh while the window is on screen).
    var lastTick = 0.0
    /// Space was pressed while the viewer wasn't drawing (the window just opening, say): the clock starts with
    /// its next tick, so the picture and playhead start with it rather than jumping to catch up.
    var startOnTick = false

    func tick() {
        lastTick = CACurrentMediaTime()
        if startOnTick {
            startOnTick = false
            if isPlaying { engine.play() }
        }
        if isPlaying {
            let dur = project.duration
            let span = project.playRange ?? (0, dur)
            // Looping: the engine starts over on its own, with no pause, once it's ready to.
            engine.loopSpan = loop && dur > 0 ? span : nil
            engine.serviceLoop()
            playhead = engine.takeWrap() && loop ? span.start : min(engine.currentTime, max(engine.duration, 0))
            // Within a frame of the end, or stopped by the player: start over when looping (with a
            // seek, when the engine isn't ready to loop by itself yet).
            if loop, !engine.loopsItself, span.end > 0, playhead >= span.end - 1 / project.fps || !engine.isPlaying {
                playhead = span.start
                engine.seek(to: span.start)
                engine.play()
            }
        } else if engine.loopSpan != nil {
            engine.loopSpan = nil
        }
        clock.update(time: playhead, fps: project.fps)
        // While scrubbing with sound, the meters show what's being heard.
        if !isPlaying, let s = lastScrubSound, CACurrentMediaTime() - s.at < AudioScrubber.snippet + 0.05 {
            meters.update(project: project, media: media, time: s.time, playing: true, quickRelease: true)
        } else {
            meters.update(project: project, media: media, time: playhead, playing: isPlaying)
        }
        for handler in tickHandlers { handler() }
    }

    /// Shows just the viewer, full screen, or goes back to the editor.
    func toggleViewerFullScreen() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        viewerOnly.toggle()
        if viewerOnly { ViewerScreen.enter(window) } else { ViewerScreen.exit(window) }
        // The viewer is rebuilt in its new place; give it a frame to show while paused.
        if !isPlaying {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                self.engine.seek(to: self.playhead)
            }
        }
    }

    /// What Loop repeats: the in/out range when there is one, otherwise the whole timeline.
    var loopSpan: (start: Double, end: Double) {
        project.playRange ?? (0, project.duration)
    }

    // MARK: Markers and in/out

    /// The marker the timeline is showing its panel for.
    @Published var editingMarker: UUID?

    /// Adds a marker at the playhead, or opens the one already there.
    func addMarker() {
        let t = project.snapFrame(playhead)
        if let here = project.markerList.first(where: { abs($0.time - t) < 0.5 / project.fps }) {
            editingMarker = here.id
            return
        }
        let m = Marker(time: t, name: "Marker \((project.markers?.count ?? 0) + 1)")
        mutate { p in p.markers = (p.markers ?? []) + [m] }
    }

    func updateMarker(_ id: UUID, _ change: (inout Marker) -> Void) {
        mutate { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            change(&p.markers![i])
        }
    }

    /// While dragging a flag: one undo step for the whole drag.
    func updateMarkerLive(_ id: UUID, _ change: (inout Marker) -> Void) {
        live(autoCommit: false) { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            change(&p.markers![i])
        }
    }

    /// Typing a marker's name: one undo step per pause in typing.
    func renameMarker(_ id: UUID, to name: String) {
        live { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            p.markers![i].name = name
        }
    }

    func setRangeEdgeLive(isIn: Bool, to t: Double) {
        live(autoCommit: false) { p in
            if isIn { p.inPoint = t } else { p.outPoint = t }
        }
    }

    func deleteMarker(_ id: UUID) {
        if editingMarker == id { editingMarker = nil }
        mutate { p in
            p.markers?.removeAll { $0.id == id }
            if p.markers?.isEmpty == true { p.markers = nil }
        }
    }

    /// Removes every marker (one undo step).
    func clearMarkers() {
        guard !(project.markers ?? []).isEmpty else { return }
        editingMarker = nil
        mutate { p in p.markers = nil }
    }

    func setInPoint() {
        let t = project.snapFrame(playhead)
        mutate { p in
            p.inPoint = t
            if let o = p.outPoint, o <= t { p.outPoint = nil }
        }
    }

    func setOutPoint() {
        let t = project.snapFrame(playhead)
        mutate { p in
            p.outPoint = t
            if let i = p.inPoint, i >= t { p.inPoint = nil }
        }
    }

    func clearRange() {
        guard project.inPoint != nil || project.outPoint != nil else { return }
        mutate { p in p.inPoint = nil; p.outPoint = nil }
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    /// Shows the frame at a time without moving the playhead; nil goes back to the playhead's frame.
    func skim(to t: Double?) {
        guard let t else {
            if skimTime != nil {
                skimTime = nil
                if !isPlaying { engine.seek(to: playhead) }
            }
            return
        }
        guard skimming, !isPlaying else { return }
        let time = min(max(0, project.snapFrame(t)), project.duration)
        guard time != skimTime else { return }
        skimTime = time
        if !engine.showScrubFrame(at: time, cache: media.scrubCache) {
            engine.seek(to: time, fast: true)
        }
        settleSoon()
        scrubSound(at: time)
    }

    /// Space while skimming plays from where the skimmer is (the default, as in Final Cut), or from the
    /// playhead. Set in Settings > Shortcuts, under Play / Pause.
    static let playFromSkimmerKey = "playFromSkimmer"

    func play() {
        if let s = skimTime {
            if UserDefaults.standard.object(forKey: Self.playFromSkimmerKey) as? Bool ?? true {
                playhead = s
            } else {
                // The viewer was showing the skimmed frame: back to the playhead to play from there.
                engine.seek(to: playhead)
            }
        }
        skimTime = nil
        settleWork?.cancel()
        engine.endScrubFrames()
        guard project.duration > 0 else { return }
        rebuildNow()
        guard !engine.isEmpty else { return }
        let span = loopSpan
        if playhead >= project.duration - 1 / project.fps || (loop && project.playRange != nil && (playhead < span.start || playhead >= span.end - 1 / project.fps)) {
            playhead = span.start
            engine.seek(to: span.start)
        }
        // Looping: the start is made ready to follow the end right away.
        engine.loopSpan = loop ? span : nil
        // The window is on screen but the viewer hasn't drawn for a moment (it's only just starting): playing starts
        // on its next frame instead of now. Hidden behind another app, it plays at once, as before.
        let onScreen = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("main") == true && $0.occlusionState.contains(.visible) }
        if onScreen, CACurrentMediaTime() - lastTick > 0.1 {
            startOnTick = true
        } else {
            engine.play()
        }
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        startOnTick = false
        engine.pause()
        engine.loopSpan = nil
        isPlaying = false
        let raw = engine.currentTime
        playhead = project.snapFrame(raw)
        // Skip a redundant exact seek when the viewer is already showing the paused frame — avoids flushing
        // the hardware decoder and re-decoding from the previous keyframe on large 4K long-GOP files.
        if abs(engine.shownTime - playhead) > 1.5 / max(project.fps, 1) || engine.seekInFlight {
            engine.seek(to: playhead)
        } else {
            engine.setPausedTime(playhead)
        }
        if audioScrub { scrubber.prepare(project: project, media: media) }
    }

    func seek(to time: Double) {
        skimTime = nil
        settleWork?.cancel()
        engine.endScrubFrames()
        if isPlaying {
            engine.pause()
            isPlaying = false
        }
        playhead = max(0, project.snapFrame(time))
        engine.seek(to: playhead)
    }

    /// Moving the playhead by dragging it: the viewer keeps up with the nearest frame it can show at
    /// once, and the exact frame follows when the drag rests for a moment or stops.
    func scrub(to time: Double) {
        skimTime = nil
        if isPlaying {
            engine.pause()
            isPlaying = false
        }
        playhead = max(0, project.snapFrame(time))
        // A frame from the made-ahead ones at once if they're there; the player's own seek otherwise.
        if !engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.endScrubFrames()
            engine.seek(to: playhead, fast: true)
        }
        settleSoon()
    }

    /// Live-previews a paused edit at `time` (used while dragging keyframe/ramp graph dots): refreshes
    /// `engine.instruction` without kicking off a competing `AVPlayer` seek, and keeps the viewer on a
    /// single rendering pipeline throughout the drag so slow drags never flicker between two values.
    func previewAt(_ time: Double) {
        skimTime = nil
        settleWork?.cancel()
        guard !isPlaying else { return }
        let target = max(0, project.snapFrame(time))
        let moved = abs(target - playhead) > 1e-6
        playhead = target
        rebuildNow(refreshPlayer: false)
        if !engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.endScrubFrames()
            engine.seek(to: playhead, fast: moved)
        }
    }

    /// Ends a live keyframe/ramp drag and snaps the viewer back to `time` immediately via `ScrubCache`
    /// while the exact `AVPlayer` frame settles seamlessly in the background.
    func endPreview(returningTo time: Double) {
        skimTime = nil
        settleWork?.cancel()
        guard !isPlaying else { return }
        playhead = max(0, project.snapFrame(time))
        rebuildNow(refreshPlayer: false)
        if engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.settleAfterScrub(to: playhead)
        } else {
            engine.endScrubFrames()
            engine.seek(to: playhead)
        }
    }

    var settleWork: DispatchWorkItem?

    /// The exact frame once scrubbing or skimming rests (the playhead's, or the skimmer's).
    func settleSoon() {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPlaying else { return }
            self.engine.endScrubFrames()
            self.engine.seek(to: self.skimTime ?? self.playhead)
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    func step(frames: Int) {
        seek(to: playhead + Double(frames) / project.fps)
    }

    func jumpToEdit(forward: Bool) {
        let points = project.editPoints
        let eps = 0.5 / project.fps
        if forward {
            if let t = points.first(where: { $0 > playhead + eps }) { seek(to: t) }
        } else {
            if let t = points.last(where: { $0 < playhead - eps }) { seek(to: t) }
        }
    }

    // MARK: Zoom

    // Every change to zoom or scroll goes through `setView`, so the canvas, the scroll bars and the
    // wheel all agree on one set of limits and nothing can fight over the position.

    /// Seconds of timeline that can be scrolled to: the content plus working room after it.
    var extent: Double { max(30, project.duration * 1.3 + 10) }

    /// Fully zoomed out shows exactly `extent`.
    var minPPS: CGFloat { max(TimelineViewState.minPPS, view.viewWidth / CGFloat(extent)) }
    var maxScrollX: CGFloat { max(0, CGFloat(extent) * view.pps - view.viewWidth) }

    var rowsContent: CGFloat {
        TimelineLayout.fixedHeight + TimelineLayout.captionSpace(project)
            + CGFloat(project.videoTracks.count + project.audioTracks.count) * (view.rowHeight + TimelineLayout.gap)
            + TimelineLayout.extraHeight(project: project, expanded: view.expandedTracks)
    }
    var rowsVisible: CGFloat { max(40, view.viewHeight - TimelineLayout.ruler) }

    /// Distance from the top of the tracks to the middle of the gap between video and audio.
    /// That gap is the vertical "home" of the timeline: the centre of the scroll bar.
    var rowsAbove: CGFloat {
        TimelineLayout.captionSpace(project) + TimelineLayout.zone
            + CGFloat(project.videoTracks.count) * (view.rowHeight + TimelineLayout.gap)
            + TimelineLayout.extraHeight(project: project, expanded: view.expandedTracks)
            + TimelineLayout.divider / 2
    }

    func toggleTrackExpanded(_ trackID: UUID) {
        view.expandedTracks.modes[trackID] = view.expandedTracks.contains(trackID) ? nil : .all
        clampView()
    }

    /// Pistas de vídeo con alguno de estos clips.
    func videoTrackIDs(of clipIDs: Set<UUID>) -> [UUID] {
        let used = Set(project.clips.filter { clipIDs.contains($0.id) }.map(\.trackID))
        return project.videoTracks.map(\.id).filter(used.contains)
    }

    /// Las pistas que tienen alguna fila que enseñar en este modo.
    func revealable(_ ids: [UUID], _ mode: TrackReveal.Mode) -> [UUID] {
        project.videoTracks.filter { ids.contains($0.id) && !TimelineLayout.propSpecs(for: $0, in: project, mode: mode).isEmpty }.map(\.id)
    }

    /// MOGA: U, P, S, R, T de After Effects sobre las capas seleccionadas: enseña sólo eso; otra vez, repliega.
    /// Sin selección, U actúa sobre todas las capas (como en AE) y las demás no hacen nada.
    func toggleReveal(_ mode: TrackReveal.Mode) {
        var ids = videoTrackIDs(of: selection)
        if ids.isEmpty, mode == .keyframed, selection.isEmpty { ids = project.videoTracks.map(\.id) }
        guard !ids.isEmpty else { return }
        let shown = revealable(ids, mode)
        if !shown.isEmpty, shown.allSatisfy({ view.expandedTracks.modes[$0] == mode }) {
            setReveal(nil, tracks: ids)
        } else {
            setReveal(mode, tracks: ids)
        }
    }

    /// Deja estas pistas en el modo pedido (nil las repliega). Las que no tienen nada que enseñar quedan replegadas.
    @discardableResult
    func setReveal(_ mode: TrackReveal.Mode?, tracks ids: [UUID]) -> [UUID] {
        let shown = mode.map { revealable(ids, $0) } ?? []
        var next = view.expandedTracks
        for id in ids { next.modes[id] = shown.contains(id) ? mode : nil }
        view.expandedTracks = next
        clampView()
        return shown
    }

    /// Lo mismo, a partir de clips (MCP).
    func setReveal(_ mode: TrackReveal.Mode?, clips clipIDs: Set<UUID>) -> [UUID] {
        setReveal(mode, tracks: videoTrackIDs(of: clipIDs))
    }

    /// The vertical bar is a window onto a taller "world" whose middle is the video/audio gap, so a
    /// centred thumb always puts that gap in the middle of the view, however many tracks are on
    /// either side. The world is at least big enough to reach both ends of the tracks, and grows as
    /// rows get taller so the thumb's length shows the zoom.
    var rowsWorld: CGFloat {
        let zoomed = rowsVisible * view.rowHeight / TimelineViewState.rowRange.lowerBound
        return max(rowsVisible, zoomed, 2 * rowsAbove, 2 * (rowsContent - rowsAbove))
    }

    /// Fraction of the vertical bar the thumb covers.
    var rowWindow: CGFloat { rowsVisible / rowsWorld }

    /// The same fraction as it would be at another row height.
    func rowWindow(rowHeight r: CGFloat) -> CGFloat {
        let tracks = CGFloat(project.videoTracks.count + project.audioTracks.count)
        let captions = TimelineLayout.captionSpace(project)
        let extra = TimelineLayout.extraHeight(project: project, expanded: view.expandedTracks)
        let above = captions + TimelineLayout.zone + CGFloat(project.videoTracks.count) * (r + TimelineLayout.gap) + extra + TimelineLayout.divider / 2
        let content = TimelineLayout.fixedHeight + captions + tracks * (r + TimelineLayout.gap) + extra
        let zoomed = rowsVisible * r / TimelineViewState.rowRange.lowerBound
        return rowsVisible / max(rowsVisible, zoomed, 2 * above, 2 * (content - above))
    }

    /// `scrollY` is how far the top of the tracks is above the top of the view; it goes negative
    /// when the tracks sit lower than the top.
    var minScrollY: CGFloat { rowsAbove - rowsWorld / 2 }
    var maxScrollY: CGFloat { rowsAbove + rowsWorld / 2 - rowsVisible }
    var centeredScrollY: CGFloat { rowsAbove - rowsVisible / 2 }

    /// A point in the tracks split into fixed-height space above it (ruler zones, gaps, the divider)
    /// and how many rows' worth of height lie above it, so it can be found again at another row height:
    /// `fixed + rows * rowHeight`.
    func rowAnchor(at y: CGFloat) -> (fixed: CGFloat, rows: CGFloat) {
        let r = view.rowHeight
        var segments: [(length: CGFloat, row: Bool)] = [(TimelineLayout.zone, false)]
        for _ in project.videoTracks { segments += [(r, true), (TimelineLayout.gap, false)] }
        segments.append((TimelineLayout.divider, false))
        for _ in project.audioTracks { segments += [(r, true), (TimelineLayout.gap, false)] }
        segments.append((TimelineLayout.zone, false))
        var fixed = min(0, y), rows: CGFloat = 0, pos: CGFloat = 0
        for s in segments {
            let take = min(max(y - pos, 0), s.length)
            if s.row { rows += take / r } else { fixed += take }
            pos += s.length
        }
        fixed += max(0, y - pos)
        return (fixed, rows)
    }

    func centerRows() {
        setView(scrollY: centeredScrollY)
    }

    /// How a timeline opens (at launch, and when a project opens): rows as tall as fit the panel with every
    /// track and the add-track zones above and below in view (no taller than usual, no shorter than the
    /// smallest), centred. When they can't all fit, the tracks start at the top (the add-video zone first), with
    /// no empty space above, and the rest are scrolled to.
    func fitRows() {
        // The track headers run on past the timeline, alongside the scroll bar under it: the add-audio zone,
        // only a label on the headers' side, can sit level with the bar.
        let visible = rowsVisible + RangeBarStyle.thickness
        let tracks = CGFloat(max(1, project.videoTracks.count + project.audioTracks.count))
        let room = visible - TimelineLayout.fixedHeight - TimelineLayout.captionSpace(project) - 6
        setView(rowHeight: min(62, room / tracks - TimelineLayout.gap))
        if rowsContent <= visible {
            setView(scrollY: (rowsContent - visible) / 2)
        } else {
            setView(scrollY: 0)
        }
    }

    func setView(pps: CGFloat? = nil, scrollX: CGFloat? = nil, scrollY: CGFloat? = nil, rowHeight: CGFloat? = nil) {
        if let rowHeight {
            let r = min(TimelineViewState.rowRange.upperBound, max(TimelineViewState.rowRange.lowerBound, rowHeight.rounded()))
            if r != view.rowHeight { view.rowHeight = r }
        }
        let p = min(TimelineViewState.maxPPS, max(minPPS, pps ?? view.pps))
        if p != view.pps { view.pps = p }
        let x = min(max(0, scrollX ?? view.scrollX), maxScrollX)
        if x != view.scrollX { view.scrollX = x }
        let y = min(max(minScrollY, scrollY ?? view.scrollY), maxScrollY)
        if y != view.scrollY { view.scrollY = y }
        lastRowsAbove = rowsAbove
    }

    func clampView() { setView() }

    var lastRowsAbove: CGFloat = 0

    /// Zooms around the playhead: it keeps its place on screen, or is brought to the centre if it was off screen.
    func setZoom(_ newPPS: CGFloat) {
        let old = view.pps
        let pps = min(TimelineViewState.maxPPS, max(minPPS, newPPS))
        guard abs(pps - old) > 1e-9 else { return }
        let px = CGFloat(playhead) * old - view.scrollX
        let anchor = (px >= 0 && px <= view.viewWidth) ? px : view.viewWidth / 2
        setView(pps: pps, scrollX: CGFloat(playhead) * pps - anchor)
    }

    func zoom(by factor: CGFloat) {
        setZoom(view.pps * factor)
    }

    func zoomToFit() {
        let d = max(project.duration, 1)
        setView(pps: (view.viewWidth - 80) / CGFloat(d), scrollX: 0)
    }

    // MARK: Zoom

    /// Set while a speed or zoom dot is dragged in the inspector: the playhead, which follows the dot, shows
    /// its time on the timeline as when it's dragged itself.
    @Published var showPlayheadTime = false

    /// The zoom button on Scale: on, the clip moves between the full frame and its Scale over its length
    /// (zoomed to 200% if it was at 100%); off, its Scale stays as a plain size.
    func toggleZoom(_ id: UUID) {
        guard let c = project.clip(id), c.isTransformable else { return }
        if c.transform?.zoom != nil {
            mutate { p in
                guard let i = p.index(of: id) else { return }
                p.clips[i].transform?.zoom = nil
                if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
            }
            return
        }
        mutate { p in
            guard let i = p.index(of: id) else { return }
            var t = p.clips[i].transform ?? ClipTransform()
            if t.scale <= 1.01 { t.scale = 2 }
            t.zoom = .starter(ZoomMove.newMode, length: p.clips[i].duration)
            p.clips[i].transform = t
        }
        showZoomed(id)
    }

    /// Moves the playhead to where a zooming clip is all the way in, so its framing can be set on the
    /// picture it zooms into. Leaves it if it's there already, and never while playing.
    /// Scale's diamond with several clips picked: a zoom on for all of them (each fitted to its own length), or off
    /// for all when they all have one, as one step.
    func toggleZoom(_ ids: [UUID]) {
        guard ids.count > 1 else { if let id = ids.first { toggleZoom(id) }; return }
        let clips = ids.compactMap { project.clip($0) }.filter(\.isTransformable)
        let allOn = clips.allSatisfy { $0.transform?.zoom != nil }
        let set = Set(clips.map(\.id))
        mutate { p in
            for i in p.clips.indices where set.contains(p.clips[i].id) {
                if allOn {
                    p.clips[i].transform?.zoom = nil
                    if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
                } else if p.clips[i].transform?.zoom == nil {
                    var t = p.clips[i].transform ?? ClipTransform()
                    if t.scale <= 1.01 { t.scale = 2 }
                    t.zoom = .starter(ZoomMove.newMode, length: p.clips[i].duration)
                    p.clips[i].transform = t
                }
            }
        }
    }

    enum TransformAxis { case x, y }

    /// X or Y's diamond: turns an animated move on for one or several clips (each fitted to its own length),
    /// or off when they all have one, as one undo step. Keeps any existing offset untouched when non-zero;
    /// when centered (0), nudges the target slightly so the curve immediately shows a visible move.
    func toggleAxisMove(_ axis: TransformAxis, _ ids: [UUID]) {
        let clips = ids.compactMap { project.clip($0) }.filter(\.isTransformable)
        guard !clips.isEmpty else { return }
        let has: (Clip) -> Bool = { axis == .x ? $0.transform?.xMove != nil : $0.transform?.yMove != nil }
        let allOn = clips.allSatisfy(has)
        let set = Set(clips.map(\.id))
        mutate { p in
            for i in p.clips.indices where set.contains(p.clips[i].id) {
                if allOn {
                    if axis == .x { p.clips[i].transform?.xMove = nil } else { p.clips[i].transform?.yMove = nil }
                    if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
                } else if !has(p.clips[i]) {
                    var t = p.clips[i].transform ?? ClipTransform()
                    let cur = axis == .x ? t.x : t.y
                    let reach = t.axisReach
                    // Centered clips get a modest starter offset so turning the keyframe on shows a clear ramp;
                    // already-positioned clips move from 0 to their current offset losslessly.
                    if abs(cur) < 1e-4, reach > 1e-4 {
                        let nudge = t.fills ? -min(0.25, reach * 0.5) : min(0.25, reach * 0.5)
                        if axis == .x { t.x = nudge } else { t.y = nudge }
                    }
                    let move = AxisMove.starter(ZoomMove.newMode, from: 0, length: p.clips[i].duration)
                    if axis == .x { t.xMove = move } else { t.yMove = move }
                    p.clips[i].transform = t
                }
            }
        }
        if !allOn, clips.count == 1 { showAxisTarget(clips[0].id, axis: axis) }
    }

    func showAxisTarget(_ id: UUID, axis: TransformAxis) {
        guard !isPlaying, let c = project.clip(id) else { return }
        let move = axis == .x ? c.transform?.xMove : c.transform?.yMove
        guard let move else {
            if c.transform?.zoom != nil { showZoomed(id) }
            return
        }
        let u = playhead - c.start
        if u >= 0, u < c.duration, move.amount(at: u) > 0.999 { return }
        seek(to: c.start + move.targetTime(length: c.duration))
    }

    func showZoomed(_ id: UUID) {
        guard !isPlaying, let c = project.clip(id), let z = c.transform?.zoom else { return }
        let u = playhead - c.start
        if u >= 0, u < c.duration, z.amount(at: u) > 0.999 { return }
        seek(to: c.start + z.zoomedTime(length: c.duration))
    }

    func split(clip id: UUID, at t: Double) {
        let targets = project.linked([id])
        mutate { p in _ = p.split(ids: targets, at: t) }
    }

    func detachAudio() {
        let ids = selection
        mutate { $0.unlink(ids: ids) }
    }

    var selectionIsLinked: Bool {
        project.clips.contains { selection.contains($0.id) && $0.linkID != nil }
    }

    func selectAll() {
        selection = Set(project.clips.map(\.id))
        // Even when every clip was already picked (so the selection didn't change): Media lets go.
        clearMediaPicks()
        // The timeline has the keys now (out of the Media search, say), so Delete reaches the clips.
        if let timeline = TimelineCanvas.current, let window = timeline.window { window.makeFirstResponder(timeline) }
    }


    // MARK: State used by the EditorModel+*.swift extensions (stored properties can't live in an extension)

    /// MOGA: la forma que `makeClips` pone en el sólido que está creando (sólo durante `addShape`).
    var pendingShape: ShapeSpec?

    var pendingParticles: ParticleSpec?

    /// A clip's properties copied (⌥⌘C): the clip itself, and its sound when it's a video with its own.
    @Published var copiedProperties: (picture: Clip?, sound: Clip?)?

    /// A section's values copied from a clip (its ⋯ menu), by the section's name: the whole clip is kept, and pasting
    /// takes from it only what that section shows.
    @Published var sectionCopies: [String: Clip] = [:]

    /// A grade copied from a clip, to paste onto others. What the clip hadn't got is taken off where it's pasted,
    /// so they match.
    @Published var copiedGrade: GradeCopy?

    /// Projects opened or saved recently, newest first, as macOS keeps them for this app.
    @Published var recentProjects: [URL] = NSDocumentController.shared.recentDocumentURLs

    var checkingDisk = false

    var previewCheck = 0

}
