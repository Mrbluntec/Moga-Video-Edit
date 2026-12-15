import Combine
import AVFoundation
import AppKit
import ImageIO
import os
import UniformTypeIdentifiers
import VideoToolbox

private let log = Logger(subsystem: "com.moga.VideoEdit", category: "export")

struct ExportSettings: Equatable {
    enum Format: String, CaseIterable {
        case mp4 = "MP4 Video"
        case mov = "QuickTime (MOV)"
        case mkv = "Matroska (MKV)"
        case webm = "WebM Video"
        case gif = "Animated GIF"
        case apng = "Animated PNG"
        case pngSequence = "PNG Sequence"
        case exrSequence = "OpenEXR Sequence"
        case wav = "WAV Audio"
        case m4a = "M4A Audio"
        case mp3 = "MP3 Audio"
        case flac = "FLAC Audio"
        case fcpxml = "FCPXML Timeline"

        var isVideo: Bool {
            switch self {
            case .mp4, .mov, .mkv, .webm, .gif, .apng, .pngSequence, .exrSequence: true
            case .wav, .m4a, .mp3, .flac, .fcpxml: false
            }
        }

        var isSequence: Bool {
            self == .pngSequence || self == .exrSequence
        }

        var isAudioOnly: Bool {
            switch self {
            case .wav, .m4a, .mp3, .flac: true
            default: false
            }
        }

        var hasAudioOption: Bool {
            switch self {
            case .mp4, .mov, .mkv, .webm: true
            default: false
            }
        }

        var availableCodecs: [Codec] {
            switch self {
            case .mp4: [.h264, .hevc, .av1]
            case .mov: [
                .prores4444, .prores4444XQ, .hevcAlpha,
                .prores422HQ, .prores422, .prores422LT, .prores422Proxy,
                .dnxhrHQX, .dnxhrHQ, .dnxhrSQ,
                .qtrle, .cineform, .utvideo, .ffv1,
                .h264, .hevc,
            ]
            case .mkv: [.h264, .hevc, .av1, .vp9, .ffv1]
            case .webm: [.vp9, .av1]
            case .gif, .apng, .pngSequence, .exrSequence, .wav, .m4a, .mp3, .flac, .fcpxml: []
            }
        }

        var symbol: String {
            switch self {
            case .mp4, .mov, .mkv, .webm: "film"
            case .gif, .apng: "sparkles.rectangle.stack"
            case .pngSequence, .exrSequence: "photo.stack"
            case .wav, .m4a, .mp3, .flac: "waveform"
            case .fcpxml: "chevron.left.forwardslash.chevron.right"
            }
        }
    }

    enum Quality: String, CaseIterable { case high = "High", web = "Web" }

    enum Codec: String, CaseIterable {
        case h264 = "H.264"
        case hevc = "HEVC (H.265)"
        case hevcAlpha = "HEVC with Alpha"
        case prores4444 = "ProRes 4444"
        case prores4444XQ = "ProRes 4444 XQ"
        case prores422HQ = "ProRes 422 HQ"
        case prores422 = "ProRes 422"
        case prores422LT = "ProRes 422 LT"
        case prores422Proxy = "ProRes 422 Proxy"
        case dnxhrHQX = "Avid DNxHR HQX (10-bit)"
        case dnxhrHQ = "Avid DNxHR HQ"
        case dnxhrSQ = "Avid DNxHR SQ"
        case qtrle = "QuickTime Animation (RLE)"
        case cineform = "GoPro CineForm HD"
        case utvideo = "Ut Video (Lossless)"
        case ffv1 = "FFV1 (Lossless)"
        case vp9 = "VP9"
        case av1 = "AV1"

        var supportsAlpha: Bool {
            switch self {
            case .prores4444, .prores4444XQ, .hevcAlpha, .qtrle, .cineform, .utvideo, .ffv1, .vp9: true
            default: false
            }
        }

        var isProRes: Bool {
            switch self {
            case .prores4444, .prores4444XQ, .prores422HQ, .prores422, .prores422LT, .prores422Proxy: true
            default: false
            }
        }

        var isFixedProfile: Bool {
            switch self {
            case .prores4444, .prores4444XQ, .prores422HQ, .prores422, .prores422LT, .prores422Proxy,
                 .dnxhrHQX, .dnxhrHQ, .dnxhrSQ, .qtrle, .cineform, .utvideo, .ffv1: true
            default: false
            }
        }

        var needsFFmpeg: Bool {
            switch self {
            case .prores4444XQ, .dnxhrHQX, .dnxhrHQ, .dnxhrSQ, .qtrle, .cineform, .utvideo, .ffv1, .vp9, .av1: true
            default: false
            }
        }

        var usesQuality: Bool { !isFixedProfile }
    }

    var format = Format.mp4
    /// Output height; nil keeps the sequence size.
    var height: Int?
    var codec = Codec.h264
    var quality = Quality.high
    var includeAudio = true
    /// MOGA: exportar con fondo transparente (ProRes 4444, HEVC con Alpha, WebM VP9, GIF, PNG Sequence).
    var includeAlpha = false
    /// Target integrated loudness in LUFS; nil leaves levels as they are.
    var loudness: Double?
    /// The output's shape. Anything but the sequence's own crops the picture to fit.
    var shape = Shape.original
    /// Which part of the picture to keep when cropping, as the crop's centre (0...1 across and down).
    var reframe = CGPoint(x: 0.5, y: 0.5)
    /// Export just the in/out range, when the timeline has one.
    var rangeOnly = false

    /// Whether the current format + codec combination supports exporting an alpha channel.
    var supportsAlpha: Bool {
        switch format {
        case .mov, .mkv: codec.supportsAlpha
        case .webm: codec == .vp9
        case .gif, .apng, .pngSequence, .exrSequence: true
        default: false
        }
    }

    /// True when this export will actually render with a transparent background and alpha channel.
    var exportsAlpha: Bool {
        if format == .mov && codec == .hevcAlpha { return true }
        return includeAlpha && supportsAlpha
    }

    /// Keeps `codec` valid whenever `format` changes.
    mutating func selectFormat(_ newFormat: Format) {
        format = newFormat
        let valid = newFormat.availableCodecs
        if !valid.isEmpty, !valid.contains(codec) {
            codec = valid[0]
        }
        if !supportsAlpha { includeAlpha = false }
        if format == .mov && codec == .hevcAlpha { includeAlpha = true }
    }

    /// What gets exported: the whole timeline, or just its in/out range moved to start at zero.
    func output(_ project: Project) -> Project {
        guard rangeOnly, let r = project.playRange else { return project }
        return project.cropped(to: r)
    }

    enum Shape: String, CaseIterable {
        case original, vertical, square, portrait

        var label: String {
            switch self {
            case .original: return "Sequence shape"
            case .vertical: return "Vertical 9:16"
            case .square: return "Square 1:1"
            case .portrait: return "Portrait 4:5"
            }
        }

        /// Height over width, or nil for the sequence's own shape.
        var tallness: Double? {
            switch self {
            case .original: return nil
            case .vertical: return 16.0 / 9.0
            case .square: return 1
            case .portrait: return 5.0 / 4.0
            }
        }
    }

    func renderSize(for project: Project) -> CGSize {
        func even(_ v: Double) -> CGFloat { max(2, CGFloat((v / 2).rounded() * 2)) }
        if let tall = shape.tallness {
            // The resolution names the short side; crops are never taller-than-wide in the other direction.
            let short = Double(height ?? min(project.width, project.height))
            return CGSize(width: even(short), height: even(short * tall))
        }
        let h = Double(height ?? project.height)
        let w = h * Double(project.width) / Double(max(1, project.height))
        return CGSize(width: even(w), height: even(h))
    }

    /// Whether the output crops the sequence's picture.
    func crops(_ project: Project) -> Bool {
        let s = renderSize(for: project)
        return abs(Double(s.width / s.height) - Double(project.aspect)) > 0.01
    }

    func videoBitrate(size: CGSize, fps: Double) -> Int {
        var bpp = quality == .high ? 0.2 : 0.085
        if codec == .hevc || codec == .hevcAlpha { bpp *= 0.62 }
        return Int(Double(size.width * size.height) * min(fps, 60) * bpp)
    }

    var fileExtension: String {
        switch format {
        case .mp4: "mp4"
        case .mov: "mov"
        case .mkv: "mkv"
        case .webm: "webm"
        case .gif: "gif"
        case .apng: "apng"
        case .pngSequence: "png"
        case .exrSequence: "exr"
        case .wav: "wav"
        case .m4a: "m4a"
        case .mp3: "mp3"
        case .flac: "flac"
        case .fcpxml: "fcpxml"
        }
    }
}

@MainActor
final class Exporter: ObservableObject {
    enum State: Equatable {
        case idle
        case running
        case done(URL)
        case failed(String)
    }

    @Published private(set) var state = State.idle
    @Published private(set) var progress = 0.0
    /// The finished file's loudness, when the export had a loudness target.
    private(set) var reached: LoudnessMeter.Result?
    private var job: ExportJob?

    func reset() {
        if state != .running { state = .idle }
    }

    func cancel() {
        job?.cancelled = true
        measuringCancelled = true
        pngCancel?.set()
        ffmpegTask?.cancel()
    }

    private var measuringCancelled = false
    private var pngCancel: CancelFlag?
    private var ffmpegTask: Task<(ok: Bool, error: String), Never>?

    func start(project whole: Project, media: MediaStore, settings: ExportSettings, url: URL) {
        guard state != .running else { return }
        let project = settings.output(whole)
        progress = 0
        reached = nil
        measuringCancelled = false
        if settings.format == .fcpxml {
            state = .running
            do {
                let title = url.deletingPathExtension().lastPathComponent
                try FCPXMLExporter.export(project: project, title: title, to: url)
                progress = 1
                state = .done(url)
            } catch {
                state = .failed(error.localizedDescription)
            }
            return
        }
        if media.needsOriginals(project) {
            // The editor plays proxies; an export is the footage itself, so its files are read first.
            state = .running
            measuringCancelled = false
            Task {
                await media.prepareOriginals(for: project)
                guard !measuringCancelled else { state = .idle; return }
                state = .idle
                start(project: project, media: media, settings: settings, url: url)
            }
            return
        }
        let missing = media.missingOriginals(project)
        if !missing.isEmpty {
            state = .failed("Original files are missing or unreadable: \(missing.joined(separator: ", ")).")
            return
        }
        if media.needsReversedAudio(project) || media.needsEnhancedAudio(project) {
            // Reversed or enhanced clips' sound is still being made: wait for it first.
            state = .running
            measuringCancelled = false
            Task {
                await media.prepareReversedAudio(for: project)
                await media.prepareEnhancedAudio(for: project)
                guard !measuringCancelled else { state = .idle; return }
                let failed = media.failedSound(project)
                guard failed.isEmpty else {
                    state = .failed("Couldn't prepare the sound of \(failed.joined(separator: ", ")).")
                    return
                }
                state = .idle
                start(project: project, media: media, settings: settings, url: url)
            }
            return
        }
        let wantsAudio = settings.format.isAudioOnly || (settings.format.hasAudioOption && settings.includeAudio)
        if let target = settings.loudness, wantsAudio,
           let mix = CompositionBuilder.build(project: project, media: media, renderSize: CGSize(width: 16, height: 16),
                                              includeVideo: false, includeAudio: true, exporting: true), mix.hasAudio {
            // As Premiere does: every track turned by the same amount to reach the target, and where that takes
            // peaks over the ceiling, a true-peak limiter on the way out keeps them under it (issue #24). The mix is
            // measured again through the limiter, which takes off a little loudness, and that's made up.
            state = .running
            measuringCancelled = false
            let ceiling = Self.ceiling(settings)
            Task.detached(priority: .userInitiated) {
                var gain = 0.0
                var limit: Double?
                if let first = LoudnessMeter.measure(mix) {
                    gain = min(target - first.lufs, 40)
                    if first.truePeakDB + gain > ceiling {
                        limit = ceiling
                        // Where the loud moments carry much of the loudness, limiting them takes some off, and making that
                        // up gives the limiter more to do: a few rounds settle it (one, for most mixes).
                        for _ in 0..<4 {
                            guard let limited = LoudnessMeter.measure(mix, gainDB: gain, limitDB: ceiling) else { break }
                            let short = target - limited.lufs
                            gain = min(gain + short, 40)
                            if abs(short) < 0.1 { break }
                        }
                    }
                }
                let (g, l) = (gain, limit)
                await MainActor.run {
                    guard !self.measuringCancelled else {
                        self.state = .idle
                        return
                    }
                    // The gain goes on the samples as they're written, not on the tracks' volume, which the mix
                    // can't take past full.
                    self.begin(project: project, media: media, settings: settings, url: url, gain: g, limit: l, measure: true)
                }
            }
            return
        }
        begin(project: project, media: media, settings: settings, url: url)
    }

    /// The highest true peak a loudness-targeted export may have: −1 dBTP, as streaming services ask, with room in a
    /// compressed file for the encoder's own overshoot.
    static func ceiling(_ settings: ExportSettings) -> Double {
        (settings.format == .wav || settings.format == .flac) ? -1.1 : -1.5
    }

    private func begin(project: Project, media: MediaStore, settings: ExportSettings, url: URL, gain: Double = 0, limit: Double? = nil, measure: Bool = false) {
        progress = 0
        let audioOnly = settings.format.isAudioOnly
        let wantsAudio = audioOnly || (settings.format.hasAudioOption && settings.includeAudio)
        let alpha = settings.exportsAlpha
        let size = settings.renderSize(for: project)
        guard let built = CompositionBuilder.build(project: project, media: media, renderSize: size,
                                                   includeVideo: !audioOnly, includeAudio: wantsAudio,
                                                   reframe: settings.crops(project) ? settings.reframe : nil,
                                                   // Video drawn bigger than its pixels (a 1080p sequence at 4K) is upscaled, not stretched.
                                                   upscale: true, transparentBackground: alpha, exporting: true) else {
            state = .failed("The timeline is empty.")
            return
        }
        if audioOnly && !built.hasAudio {
            state = .failed("There's no audio on the timeline.")
            return
        }

        // Secuencia PNG (estilo After Effects Render Queue): escribe frames RGBA/RGB directos en una carpeta.
        if settings.format == .pngSequence {
            state = .running
            let folder = url.pathExtension.lowercased() == "png" ? url.deletingPathExtension() : url
            let flag = CancelFlag()
            pngCancel = flag
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    try ExportJob.exportPNGSequence(built: built, to: folder, alpha: alpha, cancelled: { flag.isSet }) { p in
                        Task { @MainActor [weak self] in
                            guard let self, self.state == .running else { return }
                            self.progress = max(self.progress, p)
                        }
                    }
                    await MainActor.run { [weak self] in
                        Upscaler.shared.purge()
                        self?.progress = 1
                        self?.state = .done(folder)
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        Upscaler.shared.purge()
                        self?.state = error is ExportJob.Cancelled && flag.isSet ? .idle : .failed(error.localizedDescription)
                    }
                }
            }
            return
        }

        // Formatos y códecs que requieren post-transcodificación con FFmpeg (WebM, MKV, GIF, APNG, OpenEXR,
        // Avid DNxHR, QuickTime Animation RLE, ProRes 4444 XQ, CineForm, Ut Video, FFV1, AV1, MP3, FLAC):
        // renderizamos primero a un intermedio nativo rapidísimo (ProRes 4444/422 o WAV 24-bit) y luego convertimos.
        let needsFFmpeg = settings.format == .webm || settings.format == .mkv || settings.format == .gif
            || settings.format == .apng || settings.format == .exrSequence
            || settings.format == .mp3 || settings.format == .flac
            || (settings.format.isVideo && settings.codec.needsFFmpeg)
        var renderSettings = settings
        let targetURL: URL
        if needsFFmpeg {
            let ext = audioOnly ? "wav" : "mov"
            targetURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("moga-export-\(UUID().uuidString).\(ext)")
            if audioOnly {
                renderSettings.format = .wav
            } else {
                renderSettings.format = .mov
                renderSettings.codec = alpha ? .prores4444 : .prores422HQ
                renderSettings.includeAlpha = alpha
                renderSettings.includeAudio = settings.format.hasAudioOption && settings.includeAudio
            }
        } else {
            targetURL = url
        }

        do {
            let job = try ExportJob(built: built, settings: renderSettings, size: size, fps: project.fps, url: targetURL, gainDB: gain, limitDB: limit)
            self.job = job
            state = .running
            let phaseWeight = needsFFmpeg ? 0.85 : 1.0
            job.run(progress: { [weak self] p in
                Task { @MainActor in
                    guard let self, self.state == .running else { return }
                    self.progress = max(self.progress, p * phaseWeight)
                }
            }, completion: { [weak self] error in
                Task { @MainActor in
                    guard let self else { return }
                    self.job = nil
                    // The upscaler's frames (a few hundred MB at 4K) aren't kept between exports.
                    Upscaler.shared.purge()
                    if let error {
                        if needsFFmpeg { try? FileManager.default.removeItem(at: targetURL) }
                        self.state = (error as? ExportJob.Cancelled) != nil ? .idle : .failed(error.localizedDescription)
                        return
                    }
                    if needsFFmpeg {
                        defer { try? FileManager.default.removeItem(at: targetURL) }
                        guard !self.measuringCancelled else { self.state = .idle; return }
                        let fm = FileManager.default
                        let sequence = settings.format == .exrSequence
                        // A sequence goes into a folder; a file is written aside and takes its name once whole, so
                        // cancelling never touches one that was already there.
                        let finalOutURL = sequence && url.pathExtension.lowercased() == "exr" ? url.deletingPathExtension()
                            : sequence ? url
                            : url.deletingLastPathComponent()
                                .appendingPathComponent(".part-\(UUID().uuidString.prefix(8))-\(url.lastPathComponent)")
                        let madeFolder = sequence && !fm.fileExists(atPath: finalOutURL.path)
                        if sequence { try? fm.createDirectory(at: finalOutURL, withIntermediateDirectories: true) }
                        let before = sequence ? Set((try? fm.contentsOfDirectory(atPath: finalOutURL.path)) ?? []) : []
                        let args = ExportJob.ffmpegArgs(from: targetURL, to: finalOutURL, settings: settings, fps: project.fps)
                        let task = Task { await FFmpeg.runExternal(args) }
                        self.ffmpegTask = task
                        let (ok, errMsg) = await task.value
                        self.ffmpegTask = nil
                        if self.measuringCancelled {
                            if sequence {
                                let made = ((try? fm.contentsOfDirectory(atPath: finalOutURL.path)) ?? [])
                                    .filter { !before.contains($0) && $0.hasSuffix(".exr") }
                                ExportJob.discard(made.map { finalOutURL.appendingPathComponent($0) }, folder: madeFolder ? finalOutURL : nil)
                            } else {
                                try? fm.removeItem(at: finalOutURL)
                            }
                            self.state = .idle
                            return
                        }
                        if !ok {
                            if !sequence { try? fm.removeItem(at: finalOutURL) }
                            self.state = .failed(errMsg.isEmpty ? "FFmpeg export failed." : errMsg)
                            return
                        }
                        if !sequence {
                            do {
                                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                                try fm.moveItem(at: finalOutURL, to: url)
                            } catch {
                                self.state = .failed(error.localizedDescription)
                                return
                            }
                        }
                    }
                    if measure {
                        // What the file came out at, to say so (and whether the target was met).
                        let reached = await Task.detached(priority: .userInitiated) { LoudnessMeter.measure(file: url) }.value
                        self.reached = reached
                        self.progress = 1
                        self.state = .done(url)
                    } else {
                        self.progress = 1
                        self.state = .done(url)
                    }
                }
            })
        } catch {
            if needsFFmpeg { try? FileManager.default.removeItem(at: targetURL) }
            state = .failed(error.localizedDescription)
        }
    }
}

/// Exports run one after another in the background while editing carries on. Each one renders the
/// timeline as it was when it was added.
@MainActor
final class ExportQueue: ObservableObject {
    enum Status: Equatable { case waiting, running, done, failed(String), cancelled }

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        let project: Project
        let settings: ExportSettings
        var status = Status.waiting
        /// The finished file's loudness, when it had a target.
        var reached: LoudnessMeter.Result?
        var name: String { url.lastPathComponent }

        /// "−14.0 LUFS", and the target when it was missed by more than a little (on near-silent sound, say).
        var loudnessNote: String? {
            guard let target = settings.loudness, let reached else { return nil }
            let got = String(format: "%.1f LUFS", reached.lufs).replacingOccurrences(of: "-", with: "−")
            return abs(reached.lufs - target) > 1 ? got + " (target \(Int(target.rounded())))".replacingOccurrences(of: "-", with: "−") : got
        }
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var progress = 0.0
    private var startedAt = Date()
    private let exporter = Exporter()
    private weak var media: MediaStore?
    private var bag: [Any] = []
    private var clearTimer: Timer?
    private var waitingForMedia: [UUID: Date] = [:]

    init() {
        bag.append(exporter.$progress.sink { [weak self] p in self?.progress = p })
        bag.append(exporter.$state.sink { [weak self] state in
            // Published before the value changes; read it on the next turn.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exporterChanged(state) } }
        })
    }

    var current: Item? { items.first { $0.status == .running } }
    var waiting: Int { items.filter { $0.status == .waiting }.count }
    var isBusy: Bool { items.contains { $0.status == .running || $0.status == .waiting } }

    /// Seconds left on the current export, once there's enough progress to guess.
    var timeLeft: Double? {
        guard current != nil, progress > 0.03 else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        return elapsed / progress * (1 - progress)
    }

    func add(project: Project, media: MediaStore, settings: ExportSettings, url: URL) {
        self.media = media
        clearTimer?.invalidate()
        items.append(Item(url: url, project: project, settings: settings))
        startNext()
    }

    func cancel(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        waitingForMedia[id] = nil
        if items[i].status == .running {
            exporter.cancel()
        } else if items[i].status == .waiting {
            items[i].status = .cancelled
        }
    }

    func clearFinished() {
        for item in items where item.status != .running && item.status != .waiting {
            waitingForMedia[item.id] = nil
        }
        items.removeAll { $0.status != .running && $0.status != .waiting }
    }

    private func startNext() {
        guard current == nil, let media, let i = items.firstIndex(where: { $0.status == .waiting }) else {
            if !isBusy, !items.isEmpty { scheduleClear() }
            return
        }
        // A project that has just opened is still probing its files; composing now would drop every clip
        // whose source isn't ready and export black where they were. Wait for them, up to a minute.
        if media.isLoadingMedia(in: items[i].project) {
            let id = items[i].id
            let since = waitingForMedia[id] ?? Date()
            if waitingForMedia[id] == nil {
                let name = items[i].url.lastPathComponent
                log.notice("Export of \(name, privacy: .public) holds until its media finishes loading")
            }
            waitingForMedia[id] = since
            if Date().timeIntervalSince(since) < 60 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    MainActor.assumeIsolated { self?.startNext() }
                }
                return
            }
        }
        waitingForMedia[items[i].id] = nil
        items[i].status = .running
        progress = 0
        startedAt = Date()
        let item = items[i]
        exporter.reset()
        exporter.start(project: item.project, media: media, settings: item.settings, url: item.url)
    }

    private func exporterChanged(_ state: Exporter.State) {
        guard let i = items.firstIndex(where: { $0.status == .running }) else { return }
        switch exporter.state {
        case .running: return
        case .done:
            items[i].reached = exporter.reached
            items[i].status = .done
        case .failed(let message): items[i].status = .failed(message)
        case .idle: items[i].status = .cancelled
        }
        startNext()
    }

    /// Finished exports stay in the toolbar a little while, then tidy themselves away.
    private func scheduleClear() {
        clearTimer?.invalidate()
        clearTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isBusy, !self.holdOpen else { return }
                self.clearFinished()
            }
        }
    }

    /// Set while the list is open, so finished items don't vanish from under the mouse.
    var holdOpen = false {
        didSet { if !holdOpen, !isBusy { scheduleClear() } }
    }
}

/// Set from the main actor, read from the thread doing the export.
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

/// Reads the composition through the custom compositor and audio mix, and encodes it.
final class ExportJob {
    struct Cancelled: Error {}

    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = []
    private let duration: Double
    private let url: URL
    /// An HDR project's export: frames are HLG in Rec.2020.
    private var hdr = false
    var cancelled = false

    /// Set: the sound goes through a true-peak limiter with this ceiling (dBTP) on its way to the file.
    private var limiter: PeakLimiter?
    /// Gain put on the sound on its way to the file (a loudness target's), before the limiter.
    private var gain: Float = 1
    /// The sound is read as floats and worked on (gain, limiter) before it's written.
    private var processing = false
    private var limitedFormat: CMAudioFormatDescription?

    /// Where the limited sound started, and how many frames of it have gone out.
    private var limitedStart: CMTime?
    private var limitedFrames = 0

    /// A buffer of sound through the limiter: as many frames as went in, from `latency` frames earlier.
    private func limited(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        if limitedStart == nil { limitedStart = CMSampleBufferGetPresentationTimeStamp(sample) }
        let length = CMBlockBufferGetDataLength(block)
        var data = [Float](repeating: 0, count: length / 4)
        data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        if gain != 1 { for k in data.indices { data[k] *= gain } }
        limiter?.process(&data)
        // The first `latency` frames out are the limiter filling up: silence from before the start, dropped.
        let skip = max(0, (limiter?.latency ?? 0) - limitedFrames) * 2
        limitedFrames += data.count / 2
        guard skip < data.count else { return nil }
        return floatBuffer(Array(data[skip...]))
    }

    private func limitedTail() -> CMSampleBuffer? {
        guard var l = limiter, limitedStart != nil else { return nil }
        let rest = l.flush()
        limiter = l
        // The flush gives the last `latency` frames read; as many come out as went in, so whatever hasn't gone out yet is
        // at the end of it (a sound shorter than the latency has silence before it there).
        let owed = min(rest.count, max(0, limitedFrames - emittedFrames) * 2)
        return owed > 0 ? floatBuffer(Array(rest.suffix(owed))) : nil
    }

    /// Frames handed to the writer so far.
    private var emittedFrames = 0

    private func floatBuffer(_ data: [Float]) -> CMSampleBuffer? {
        guard let format = limitedFormat, let start = limitedStart, !data.isEmpty else { return nil }
        let frames = data.count / 2
        let bytes = frames * 8
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        guard data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }) == noErr
        else { return nil }
        let pts = start + CMTime(value: CMTimeValue(emittedFrames), timescale: 48000)
        emittedFrames += frames
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                                   sampleCount: frames, presentationTimeStamp: pts,
                                                                   packetDescriptions: nil, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    init(built: BuiltTimeline, settings: ExportSettings, size: CGSize, fps: Double, url: URL, gainDB: Double = 0, limitDB: Double? = nil) throws {
        self.url = url
        duration = built.duration
        try? FileManager.default.removeItem(at: url)
        let audioOnly = settings.format.isAudioOnly
        let fileType: AVFileType = switch settings.format {
        case .wav: .wav
        case .m4a: .m4a
        case .mov: .mov
        default: .mp4
        }
        reader = try AVAssetReader(asset: built.composition)
        writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = (fileType == .mp4 || fileType == .m4a)

        if !audioOnly {
            let exportsAlpha = settings.exportsAlpha
            // An HDR project: 10-bit HEVC in HLG, Rec.2020 (except when exporting alpha or ProRes).
            hdr = built.videoComposition.colorTransferFunction == AVVideoTransferFunction_ITU_R_2100_HLG && !exportsAlpha && !settings.codec.isProRes
            let pixelFormat: OSType = if exportsAlpha {
                kCVPixelFormatType_32BGRA
            } else if hdr {
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            } else {
                kCVPixelFormatType_32BGRA
            }
            let output = AVAssetReaderVideoCompositionOutput(
                videoTracks: built.composition.tracks(withMediaType: .video),
                videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat])
            output.videoComposition = built.videoComposition
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw NSError(domain: "MogaVideoEdit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Couldn't set up video rendering."]) }
            reader.add(output)

            let avCodec: AVVideoCodecType = if hdr {
                .hevc
            } else {
                switch settings.codec {
                case .h264: .h264
                case .hevc: .hevc
                case .hevcAlpha: .hevcWithAlpha
                case .prores4444: .proRes4444
                case .prores422HQ: .proRes422HQ
                case .prores422: .proRes422
                case .prores422LT: .proRes422LT
                case .prores422Proxy: .proRes422Proxy
                case .prores4444XQ, .dnxhrHQX, .dnxhrHQ, .dnxhrSQ, .qtrle, .cineform, .utvideo, .ffv1, .vp9, .av1:
                    settings.exportsAlpha ? .proRes4444 : .proRes422HQ
                }
            }

            var videoSettings: [String: Any] = [
                AVVideoCodecKey: avCodec,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoColorPropertiesKey: hdr ? [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
                ] : [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ]

            if !settings.codec.isProRes {
                var compression: [String: Any] = [
                    AVVideoAverageBitRateKey: settings.videoBitrate(size: size, fps: fps),
                    AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                    AVVideoMaxKeyFrameIntervalKey: Int((fps * 2).rounded()),
                ]
                if hdr {
                    compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
                } else if settings.codec == .h264 {
                    compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
                } else if settings.codec == .hevcAlpha {
                    compression[kVTCompressionPropertyKey_TargetQualityForAlpha as String] = settings.quality == .high ? 0.95 : 0.8
                }
                videoSettings[AVVideoCompressionPropertiesKey] = compression
            }

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw NSError(domain: "MogaVideoEdit", code: 3, userInfo: [NSLocalizedDescriptionKey: "This resolution isn't supported by the encoder."]) }
            writer.add(input)
            pairs.append((output, input))
        }

        if built.hasAudio {
            let pcmAudioOut = settings.format == .wav || (settings.format == .mov && settings.codec.isProRes)
            // Limited sound is read as floats (nothing clipped before the limiter has its say), and handed on as floats.
            let float = limitDB != nil || gainDB != 0
            processing = float
            gain = Float(pow(10, gainDB / 20))
            limiter = limitDB.map { PeakLimiter(ceilingDB: $0) }
            if float {
                var asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
                                                       mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                       mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                                                       mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
                CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                               magicCookie: nil, extensions: nil, formatDescriptionOut: &limitedFormat)
            }
            let pcm: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: float ? 32 : pcmAudioOut ? 24 : 16,
                AVLinearPCMIsFloatKey: float,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let output = AVAssetReaderAudioMixOutput(audioTracks: built.composition.tracks(withMediaType: .audio), audioSettings: pcm)
            output.audioMix = built.audioMix
            output.audioTimePitchAlgorithm = .spectral
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                var stereo = AudioChannelLayout()
                stereo.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
                let layout = Data(bytes: &stereo, count: MemoryLayout<AudioChannelLayout>.size)
                var wavOut = pcm
                wavOut[AVLinearPCMBitDepthKey] = 24
                wavOut[AVLinearPCMIsFloatKey] = false
                var settingsOut: [String: Any] = pcmAudioOut ? wavOut : [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: settings.quality == .high ? 256_000 : 160_000,
                ]
                settingsOut[AVChannelLayoutKey] = layout
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settingsOut)
                input.expectsMediaDataInRealTime = false
                if writer.canAdd(input) {
                    writer.add(input)
                    pairs.append((output, input))
                }
            }
        }
        guard !pairs.isEmpty else { throw NSError(domain: "MogaVideoEdit", code: 4, userInfo: [NSLocalizedDescriptionKey: "Nothing to export."]) }
    }

    /// MOGA: construye los argumentos FFmpeg para códecs y formatos pro (estilo Deathcore Studio + postproducción).
    static func ffmpegArgs(from input: URL, to output: URL, settings: ExportSettings, fps: Double) -> [String] {
        let hasAudio = settings.format.hasAudioOption && settings.includeAudio
        let alpha = settings.exportsAlpha
        switch settings.format {
        case .mp4:
            let audioArgs = hasAudio ? ["-c:a", "aac", "-b:a", settings.quality == .high ? "192k" : "128k"] : ["-an"]
            if settings.codec == .av1 {
                let crf = settings.quality == .high ? "28" : "35"
                return ["-y", "-i", input.path, "-c:v", "libsvtav1", "-crf", crf, "-preset", "6", "-pix_fmt", "yuv420p", "-movflags", "+faststart"] + audioArgs + [output.path]
            }
            return ["-y", "-i", input.path, "-c", "copy", output.path]
        case .mov:
            let audioArgs = hasAudio ? ["-c:a", "pcm_s24le"] : ["-an"]
            switch settings.codec {
            case .prores4444XQ:
                let pix = alpha ? "yuva444p10le" : "yuv444p10le"
                return ["-y", "-i", input.path, "-c:v", "prores_ks", "-profile:v", "5", "-pix_fmt", pix, "-vendor", "apl0"] + audioArgs + [output.path]
            case .dnxhrHQX:
                return ["-y", "-i", input.path, "-c:v", "dnxhd", "-profile:v", "dnxhr_hqx", "-pix_fmt", "yuv422p10le"] + audioArgs + [output.path]
            case .dnxhrHQ:
                return ["-y", "-i", input.path, "-c:v", "dnxhd", "-profile:v", "dnxhr_hq", "-pix_fmt", "yuv422p"] + audioArgs + [output.path]
            case .dnxhrSQ:
                return ["-y", "-i", input.path, "-c:v", "dnxhd", "-profile:v", "dnxhr_sq", "-pix_fmt", "yuv422p"] + audioArgs + [output.path]
            case .qtrle:
                let pix = alpha ? "argb" : "rgb24"
                return ["-y", "-i", input.path, "-c:v", "qtrle", "-pix_fmt", pix] + audioArgs + [output.path]
            case .cineform:
                let pix = alpha ? "gbrap12le" : "yuv422p10le"
                return ["-y", "-i", input.path, "-c:v", "cfhd", "-quality", "film2+", "-pix_fmt", pix] + audioArgs + [output.path]
            case .utvideo:
                let pix = alpha ? "rgba" : "yuv422p"
                return ["-y", "-i", input.path, "-c:v", "utvideo", "-pix_fmt", pix] + audioArgs + [output.path]
            case .ffv1:
                let pix = alpha ? "bgra" : "yuv422p10le"
                return ["-y", "-i", input.path, "-c:v", "ffv1", "-level", "3", "-g", "1", "-pix_fmt", pix] + audioArgs + [output.path]
            default:
                return ["-y", "-i", input.path, "-c", "copy", output.path]
            }
        case .mkv:
            let audioArgs: [String] = {
                guard hasAudio else { return ["-an"] }
                if settings.codec == .ffv1 { return ["-c:a", "flac"] }
                if settings.codec == .vp9 || settings.codec == .av1 { return ["-c:a", "libopus", "-b:a", settings.quality == .high ? "192k" : "128k"] }
                return ["-c:a", "aac", "-b:a", settings.quality == .high ? "192k" : "128k"]
            }()
            switch settings.codec {
            case .h264:
                let crf = settings.quality == .high ? "18" : "23"
                return ["-y", "-i", input.path, "-c:v", "libx264", "-crf", crf, "-preset", "medium", "-pix_fmt", "yuv420p"] + audioArgs + [output.path]
            case .hevc:
                let crf = settings.quality == .high ? "20" : "26"
                return ["-y", "-i", input.path, "-c:v", "libx265", "-crf", crf, "-preset", "medium", "-pix_fmt", "yuv420p"] + audioArgs + [output.path]
            case .av1:
                let crf = settings.quality == .high ? "28" : "35"
                return ["-y", "-i", input.path, "-c:v", "libsvtav1", "-crf", crf, "-preset", "6", "-pix_fmt", "yuv420p"] + audioArgs + [output.path]
            case .vp9:
                let crf = settings.quality == .high ? "24" : "32"
                let pixFmt = alpha ? "yuva420p" : "yuv420p"
                let extra = alpha ? ["-auto-alt-ref", "0"] : []
                return ["-y", "-i", input.path, "-c:v", "libvpx-vp9", "-crf", crf, "-b:v", "0", "-pix_fmt", pixFmt] + extra + audioArgs + [output.path]
            case .ffv1:
                let pix = alpha ? "bgra" : "yuv422p10le"
                return ["-y", "-i", input.path, "-c:v", "ffv1", "-level", "3", "-g", "1", "-pix_fmt", pix] + audioArgs + [output.path]
            default:
                return ["-y", "-i", input.path, "-c", "copy", output.path]
            }
        case .webm:
            let audioArgs = hasAudio ? ["-c:a", "libopus", "-b:a", settings.quality == .high ? "192k" : "128k"] : ["-an"]
            if settings.codec == .av1 {
                let crf = settings.quality == .high ? "28" : "35"
                return ["-y", "-i", input.path, "-c:v", "libsvtav1", "-crf", crf, "-preset", "6", "-pix_fmt", "yuv420p"] + audioArgs + [output.path]
            } else {
                let crf = settings.quality == .high ? "24" : "32"
                let pixFmt = alpha ? "yuva420p" : "yuv420p"
                let extra = alpha ? ["-auto-alt-ref", "0"] : []
                return ["-y", "-i", input.path, "-c:v", "libvpx-vp9", "-crf", crf, "-b:v", "0", "-pix_fmt", pixFmt] + extra + audioArgs + [output.path]
            }
        case .gif:
            let gifFps = min(max(Int(fps.rounded()), 10), 25)
            let filter = alpha
                ? "fps=\(gifFps),split[s0][s1];[s0]palettegen=reserve_transparent=1:transparency_color=ffffff[p];[s1][p]paletteuse=alpha_threshold=128"
                : "fps=\(gifFps),split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse"
            return ["-y", "-i", input.path, "-vf", filter, "-loop", "0", output.path]
        case .apng:
            let pix = alpha ? "rgba" : "rgb24"
            return ["-y", "-i", input.path, "-an", "-c:v", "apng", "-plays", "0", "-pix_fmt", pix, output.path]
        case .exrSequence:
            let pattern = output.appendingPathComponent("frame_%05d.exr").path
            let pix = alpha ? "gbrapf32le" : "gbrpf32le"
            return ["-y", "-i", input.path, "-an", "-c:v", "exr", "-compression", "zip16", "-pix_fmt", pix, pattern]
        case .mp3:
            let br = settings.quality == .high ? "320k" : "192k"
            return ["-y", "-i", input.path, "-vn", "-c:a", "libmp3lame", "-b:a", br, output.path]
        case .flac:
            return ["-y", "-i", input.path, "-vn", "-c:a", "flac", "-compression_level", "5", output.path]
        default:
            return ["-y", "-i", input.path, "-c", "copy", output.path]
        }
    }

    /// Removes the files a cancelled export made, and its folder if it made that too and nothing else is in it.
    static func discard(_ files: [URL], folder: URL?) {
        let fm = FileManager.default
        for f in files { try? fm.removeItem(at: f) }
        if let folder, (try? fm.contentsOfDirectory(atPath: folder.path))?.allSatisfy({ $0.hasPrefix("._") }) == true {
            try? fm.removeItem(at: folder)
        }
    }

    /// MOGA: exporta una secuencia de imágenes PNG (preservando canal alfa cuando `alpha == true`).
    static func exportPNGSequence(built: BuiltTimeline, to folder: URL, alpha: Bool, cancelled: () -> Bool = { false },
                                  progress: @escaping (Double) -> Void) throws {
        let fm = FileManager.default
        let madeFolder = !fm.fileExists(atPath: folder.path)
        // The frames that weren't there before: what a cancelled export takes back.
        var made: [URL] = []
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let reader = try AVAssetReader(asset: built.composition)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: built.composition.tracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        output.videoComposition = built.videoComposition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw NSError(domain: "MogaVideoEdit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Couldn't set up PNG sequence rendering."])
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? Cancelled()
        }
        let ctx = CIContext(options: [.cacheIntermediates: false])
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let total = max(built.duration, 0.001)
        var index = 0
        while !cancelled(), let sample = output.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            index += 1
            let ci = CIImage(cvPixelBuffer: pb)
            let fileURL = folder.appendingPathComponent(String(format: "frame_%05d.png", index))
            let failed = NSError(domain: "MogaVideoEdit", code: 5,
                                 userInfo: [NSLocalizedDescriptionKey: "Couldn't write \(fileURL.lastPathComponent)."])
            guard let cg = ctx.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: srgb) else { throw failed }
            let existed = fm.fileExists(atPath: fileURL.path)
            guard let dest = CGImageDestinationCreateWithURL(fileURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw failed }
            CGImageDestinationAddImage(dest, cg, nil)
            guard CGImageDestinationFinalize(dest) else { throw failed }
            if !existed { made.append(fileURL) }
            let p = CMSampleBufferGetPresentationTimeStamp(sample).seconds / total
            progress(min(1, p))
        }
        if cancelled() {
            reader.cancelReading()
            discard(made, folder: madeFolder ? folder : nil)
            throw Cancelled()
        }
        if reader.status == .failed {
            throw reader.error ?? Cancelled()
        }
    }

    func run(progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        guard writer.startWriting() else { return completion(writer.error ?? Cancelled()) }
        guard reader.startReading() else {
            writer.cancelWriting()
            return completion(reader.error ?? Cancelled())
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        let total = max(duration, 0.001)
        for (index, pair) in pairs.enumerated() {
            let (output, input) = pair
            let queue = DispatchQueue(label: "mogavideoedit.export.\(index)")
            var lastReported = -1.0
            let limiting = processing && output is AVAssetReaderAudioMixOutput
            // The limiter's last moments, once the sound has all been read, still to go in.
            var tail: CMSampleBuffer?
            var tailDone = false
            group.enter()
            input.requestMediaDataWhenReady(on: queue) { [weak self] in
                while input.isReadyForMoreMediaData {
                    guard let self, !self.cancelled else {
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                    if let t = tail {
                        tail = nil
                        tailDone = true
                        if !input.append(t) { input.markAsFinished(); group.leave(); return }
                        continue
                    }
                    guard var sample = output.copyNextSampleBuffer() else {
                        if limiting, !tailDone, let t = self.limitedTail() {
                            tail = t
                            continue
                        }
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                    if limiting {
                        guard let limited = self.limited(sample) else { continue }
                        sample = limited
                    }
                    if index == 0 {
                        let p = CMSampleBufferGetPresentationTimeStamp(sample).seconds / total
                        if p - lastReported >= 0.005 {
                            lastReported = p
                            progress(min(1, p))
                        }
                    }
                    // Frames are Rec.709 once composited (HLG in an HDR project), whatever the sources were. Without
                    // this the encoder sees a source's tags (or ICC profile) and converts the colours a second time.
                    if let frame = CMSampleBufferGetImageBuffer(sample) {
                        TimelineCompositor.tag(frame, hdr: self.hdr)
                    }
                    if !input.append(sample) {
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) { [self] in
            if cancelled {
                reader.cancelReading()
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                completion(Cancelled())
            } else if reader.status == .failed {
                writer.cancelWriting()
                completion(reader.error ?? Cancelled())
            } else if writer.status == .failed {
                completion(writer.error ?? Cancelled())
            } else {
                writer.finishWriting { [self] in
                    completion(writer.status == .completed ? nil : (writer.error ?? Cancelled()))
                }
            }
        }
    }
}
