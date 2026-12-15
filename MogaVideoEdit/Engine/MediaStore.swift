import AVFoundation
import AppKit
import UniformTypeIdentifiers
import ImageIO
import Accelerate
import os

/// Loaded AVFoundation objects for one imported file.
private let log = Logger(subsystem: "com.moga.VideoEdit", category: "media")

final class MediaRuntime: @unchecked Sendable {
    let asset: AVURLAsset
    var videoTrack: AVAssetTrack?
    var audioTrack: AVAssetTrack?
    var videoRange = CMTimeRange.zero
    var audioRange = CMTimeRange.zero
    /// The sound's sample rate (0 unknown), for playing it back without resampling.
    var audioRate = 0.0
    var orientation = CGImagePropertyOrientation.up
    var naturalSize = CGSize.zero
    /// How the picture is encoded: standard, HDR or Log.
    var sourceColor = SourceColor.standard
    /// MOGA: true cuando el video trae canal alfa (ProRes 4444, HEVC con Alpha, WebM/Animation/PNG/HAP convertidos a 4444).
    var hasAlpha = false
    /// The file's sound played backwards, once it's been made.
    var reversedAudio: (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)?
    /// Its sound split for Voice Isolation (the voice, everything else), once it's been made.
    var enhancedAudio: [(asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)]?
    /// Frames for playing the picture backwards.
    lazy var reverseFrames: ReverseFrames? = videoTrack.map {
        ReverseFrames(asset: asset, track: $0, naturalSize: naturalSize, tenBit: !sourceColor.isStandard,
                      readSettings: sourceColor.readSettings)
    }
    /// HDR clips' frames kept in HDR (HLG, Rec.2020), for an HDR project playing them backwards. PQ is
    /// converted to HLG as it's read, so an HDR project has one kind of HDR.
    lazy var hdrFrames: ReverseFrames? = videoTrack.flatMap { track in
        sourceColor == .hlg || sourceColor == .pq
            ? ReverseFrames(asset: asset, track: track, naturalSize: naturalSize, tenBit: true, readSettings: SourceColor.hlgReadSettings)
            : nil
    }
    var generator: FrameGrabber?
    /// Frames for hover-scrubbing a library tile: closer to the asked-for time than the filmstrip's.
    lazy var scrubGenerator: FrameGrabber = makeGenerator(maximumSize: CGSize(width: 400, height: 240),
                                                          tolerance: CMTime(value: 1, timescale: 10))

    /// Full-size frames for showing a library item in the main viewer while hover-scrubbing it.
    lazy var viewerGenerator: FrameGrabber = makeGenerator(maximumSize: CGSize(width: 1920, height: 1920),
                                                           tolerance: CMTime(value: 1, timescale: 30))

    init(asset: AVURLAsset) { self.asset = asset }

    /// A frame grabber for this file. HDR and Log frames are converted the same way as in playback,
    /// so library tiles, filmstrips and hover previews look like the timeline.
    func makeGenerator(maximumSize: CGSize, tolerance: CMTime? = nil) -> FrameGrabber {
        if !sourceColor.isStandard, let track = videoTrack {
            return ColorFrameGrabber(asset: asset, track: track, naturalSize: naturalSize, orientation: orientation,
                                     color: sourceColor, maximumSize: maximumSize)
        }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = maximumSize
        if let tolerance {
            gen.requestedTimeToleranceBefore = tolerance
            gen.requestedTimeToleranceAfter = tolerance
        }
        return gen
    }
}

struct Waveform {
    let peaksPerSecond: Double
    /// Loudest of all channels, for drawing.
    let peaks: [Float]
    /// The first two channels on their own, for left and right meters (the same for mono).
    let left: [Float]
    let right: [Float]
    /// Average loudness (RMS) of each stretch, for drawing: shows the shape of dense music
    /// better than the very top of each peak.
    let rms: [Float]
}

struct ThumbKey: Hashable {
    let asset: UUID
    let ms: Int
}

@MainActor
final class MediaStore: ObservableObject {
    private(set) var runtimes: [UUID: MediaRuntime] = [:]
    @Published private(set) var posters: [UUID: NSImage] = [:]
    private(set) var waveforms: [UUID: Waveform] = [:]
    private var thumbs: [ThumbKey: CGImage] = [:]
    private var pendingThumbs = Set<ThumbKey>()
    private var stills: [UUID: CGImage] = [:]
    private var waveformJobs = Set<UUID>()
    private var reversedWaveforms: [UUID: Waveform] = [:]
    private var reverseJobs: [UUID: Task<Void, Never>] = [:]
    private var enhanceJobs: [UUID: Task<Void, Never>] = [:]
    /// Files whose reversed or enhanced sound couldn't be made (so an export stops waiting for it).
    private var reverseFailed = Set<UUID>()
    private var enhanceFailed = Set<UUID>()
    /// Files whose sound is being split for Voice Isolation, and how far along (0...1).
    @Published private(set) var enhanceProgress: [UUID: Double] = [:]
    /// Called when a file's enhanced sound is ready, so the timeline can be rebuilt with it.
    var onEnhanceReady: (() -> Void)?
    /// Frames made ahead for hover-scrubbing Media items.
    private let strips = ScrubStrips()
    /// Frames for dragging the playhead and skimming without waiting on the decoder.
    let scrubCache = ScrubCache()
    /// Called when a file's reversed sound is ready, so the timeline can be rebuilt with it.
    var onReverseReady: (() -> Void)?

    /// Called (coalesced) when thumbnails or waveforms arrive so the timeline can redraw.
    var onVisualUpdate: (() -> Void)?
    private var visualUpdateScheduled = false

    private func notifyVisual() {
        guard !visualUpdateScheduled else { return }
        visualUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.visualUpdateScheduled = false
                self?.onVisualUpdate?()
            }
        }
    }

    // MARK: Import

    /// Probes a file and returns a library asset, converting through ffmpeg when AVFoundation can't read it.
    /// Pass `replacing` to point an existing library item at a new file: it keeps its identity and
    /// name, so every clip made from it follows. The new file must be the same kind of media.
    func importFile(_ url: URL, replacing old: MediaAsset? = nil) async -> MediaAsset? {
        let name = old?.name ?? url.deletingPathExtension().lastPathComponent
        let id = old?.id ?? UUID()
        // MOGA: modelos 3D (.obj, .glb, .gltf, .usdz, .dae, .stl, .abc)
        if Model3DRenderer.isModel3D(url) {
            let valid = await Task.detached(priority: .userInitiated) {
                Model3DRenderer.shared.loadTemplate(url: url) != nil
            }.value
            guard valid else { return nil }
            if let old, old.kind != .model3D { return nil }
            let asset = MediaAsset(id: id, path: url.path, name: name, kind: .model3D, duration: 0, width: 1920, height: 1080, fps: 0, hasAudio: false)
            forget(id)
            loadModel3D(asset)
            return asset
        }
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()), type.conforms(to: .image) {
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               CGImageSourceGetCount(src) <= 1,
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                var w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
                var h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
                if let o = props[kCGImagePropertyOrientation] as? UInt32, o >= 5 { swap(&w, &h) }
                guard w > 0, h > 0 else { return nil }
                if let old, old.kind != .image { return nil }
                let asset = MediaAsset(id: id, path: url.path, name: name, kind: .image, duration: 0, width: w, height: h, fps: 0, hasAudio: false)
                forget(id)
                loadStill(asset)
                return asset
            }
            // Imágenes animadas (GIF, WebP animado, APNG) o formatos que ImageIO no abre (DPX, etc.):
            // pasan por el flujo de video (FFmpeg -> ProRes 4444 con alfa si corresponde).
        }

        var playable: String?
        var probed = await Self.probe(url)
        if probed == nil, let converted = await FFmpeg.makePlayable(url) {
            probed = await Self.probe(converted)
            playable = converted.path
        }
        guard let (rt, info) = probed else { return nil }
        if let old, old.kind != (rt.videoTrack != nil ? .video : .audio) { return nil }
        forget(id)
        let asset = MediaAsset(id: id, path: url.path, playablePath: playable, name: name,
                               kind: rt.videoTrack != nil ? .video : .audio,
                               duration: info.duration, width: info.width, height: info.height,
                               fps: info.fps, hasAudio: rt.audioTrack != nil)
        adopt(rt, for: asset)
        return asset
    }

    /// Re-attaches runtimes for assets coming from a saved project. When a converted copy has gone
    /// but its original is still there, the original is converted again; the new copies' paths are
    /// returned by asset id so the project can be updated.
    /// Files a project just opened is still loading: not drawn as missing until they turn out to be.
    private(set) var opening = Set<UUID>()

    /// A project's files about to load (marked before its first frame is drawn).
    /// MOGA: si el medio tiene proxy y estanlos encendidos, se edita con el proxy (el original se
    /// deja para exportar).
    var useProxies = true

    /// El proxy de este medio, si lo hay y esta a mano.
    nonisolated static func proxyURL(for asset: MediaAsset, useProxies: Bool) -> URL? {
        guard useProxies, let p = asset.proxyPath, FileManager.default.fileExists(atPath: p) else { return nil }
        return URL(fileURLWithPath: p)
    }

    func expect(_ assets: [MediaAsset]) {
        for a in assets where isOffline(a) { opening.insert(a.id) }
    }

    /// True while a file the timeline uses is still being probed. Composing then would leave that clip out
    /// (the builder skips sources it can't open yet), which reads as black or as a missing track.
    func isLoadingMedia(in project: Project) -> Bool {
        let ids = Set(project.clips.compactMap(\.assetID))
        return !opening.isDisjoint(with: ids)
    }

    /// The files as the project holds them, for exporting: editing reads the proxy, but an export made
    /// from a 640-px proxy is that proxy's picture stretched to the sequence's size, not the footage.
    private var originals: [UUID: MediaRuntime] = [:]
    private var originalsTried = Set<UUID>()

    func needsOriginals(_ project: Project) -> Bool {
        project.assets.contains {
            $0.kind == .video && useProxies && $0.proxyPath != nil
                && originals[$0.id] == nil && !originalsTried.contains($0.id)
                && FileManager.default.fileExists(atPath: $0.url.path)
        }
    }

    /// The timeline's clips and those inside its precomp layers (nested ones too).
    func timelineClips(_ project: Project) -> [Clip] {
        func inside(_ clips: [Clip], _ depth: Int) -> [Clip] {
            guard depth < 4 else { return clips }
            return clips + clips.flatMap { c in c.precompID.flatMap { project.composition($0) }.map { inside($0.clips, depth + 1) } ?? [] }
        }
        return inside(project.clips, 0)
    }

    /// Files on the timeline whose original can't be read though they have a proxy, which mustn't be exported instead.
    func missingOriginals(_ project: Project) -> [String] {
        guard useProxies else { return [] }
        let used = Set(timelineClips(project).compactMap(\.assetID))
        return project.assets.filter {
            used.contains($0.id) && $0.kind == .video && $0.proxyPath != nil
                && (originals[$0.id] == nil || !FileManager.default.fileExists(atPath: $0.url.path))
        }.map(\.name)
    }

    /// Reads the original files' tracks (not their proxies) before an export composes them.
    func prepareOriginals(for project: Project) async {
        let wanted = project.assets.filter {
            $0.kind == .video && useProxies && $0.proxyPath != nil
                && originals[$0.id] == nil && !originalsTried.contains($0.id)
                && FileManager.default.fileExists(atPath: $0.url.path)
        }
        guard !wanted.isEmpty else { return }
        log.notice("Export reads \(wanted.count, privacy: .public) original file(s) instead of their proxies")
        let concurrency = 3
        await withTaskGroup(of: (UUID, MediaRuntime?).self) { group in
            var next = 0
            func enqueue(_ a: MediaAsset) {
                group.addTask {
                    guard let (rt, _) = await Self.probe(a.url) else { return (a.id, nil) }
                    return (a.id, rt)
                }
            }
            while next < min(concurrency, wanted.count) { enqueue(wanted[next]); next += 1 }
            for await (id, rt) in group {
                if let rt { originals[id] = rt } else { originalsTried.insert(id) }
                if next < wanted.count { enqueue(wanted[next]); next += 1 }
            }
        }
    }

    /// What an export composes: the original file, or what's loaded if it couldn't be read.
    func exportRuntime(_ id: UUID) -> MediaRuntime? { originals[id] ?? runtimes[id] }

    /// Whether to show a file as missing: not loaded, and not still loading.
    func looksOffline(_ asset: MediaAsset) -> Bool {
        isOffline(asset) && !opening.contains(asset.id)
    }

    /// Done loading a file, found or not: it's shown as it is.
    private func opened(_ id: UUID) {
        guard opening.remove(id) != nil else { return }
        notifyVisual()
    }

    func restore(_ assets: [MediaAsset]) async -> [UUID: String] {
        var reconverted: [UUID: String] = [:]
        expect(assets)
        // Qué fichero se lee para editar cada medio: el proxy o el original. Sin esto no hay forma de
        // saber si la vista previa sufre por el disco o por otra cosa.
        log.notice("Restore \(assets.filter { $0.kind == .video }.count, privacy: .public) video, proxies \(self.useProxies, privacy: .public): \(assets.filter { $0.kind == .video && self.useProxies && $0.proxyPath == nil }.map(\.name).joined(separator: ", "), privacy: .public)")
        var pending: [MediaAsset] = []
        for a in assets where runtimes[a.id] == nil {
            if a.kind == .image { loadStill(a) }
            else if a.kind == .model3D { loadModel3D(a) }
            else { pending.append(a) }
        }
        guard !pending.isEmpty else { return reconverted }
        // Probe media concurrently (bounded to 4 in flight) so large projects open much faster without thrashing disk.
        let concurrency = 4
        // MOGA: si hay proxies, lo que se lee para editar es el proxy (se decide aqui, antes del grupo).
        let conProxies = useProxies
        await withTaskGroup(of: (MediaAsset, MediaRuntime?, String?).self) { group in
            var next = 0
            func enqueue(_ a: MediaAsset) {
                group.addTask {
                    var asset = a
                    var converted: String?
                    var stale = false
                    if let playable = asset.playablePath, FileManager.default.fileExists(atPath: asset.path) {
                        stale = FileManager.default.fileExists(atPath: playable) ? !(await FFmpeg.soundPlays(URL(fileURLWithPath: playable))) : true
                    }
                    if stale, let again = await FFmpeg.makePlayable(URL(fileURLWithPath: asset.path)) {
                        asset.playablePath = again.path
                        converted = again.path
                    }
                    // MOGA: con proxy, lo que se lee para editar es el proxy; los datos del medio
                    // (duracion, tamano, cadencia) siguen siendo los del original.
                    let url = Self.proxyURL(for: asset, useProxies: conProxies) ?? asset.url
                    guard FileManager.default.fileExists(atPath: url.path),
                          let (rt, _) = await Self.probe(url) else { return (asset, nil, converted) }
                    return (asset, rt, converted)
                }
            }
            while next < min(concurrency, pending.count) {
                enqueue(pending[next])
                next += 1
            }
            for await (asset, rt, converted) in group {
                if let converted { reconverted[asset.id] = converted }
                if let rt { adopt(rt, for: asset) }
                opened(asset.id)
                if next < pending.count {
                    enqueue(pending[next])
                    next += 1
                }
            }
        }
        return reconverted
    }

    func isOffline(_ asset: MediaAsset) -> Bool {
        switch asset.kind {
        case .image: stills[asset.id] == nil
        case .model3D: modelURLs[asset.id] == nil
        case .video, .audio: runtimes[asset.id] == nil
        }
    }

    private var modelURLs: [UUID: URL] = [:]

    func modelURL(_ id: UUID?) -> URL? {
        guard let id else { return nil }
        return modelURLs[id]
    }

    private func loadModel3D(_ asset: MediaAsset) {
        let url = asset.url
        let id = asset.id
        guard FileManager.default.fileExists(atPath: url.path) else {
            opened(id)
            return
        }
        stamps[id] = FileStamp(asset.path)
        modelURLs[id] = url
        opening.remove(id)
        notifyVisual()
        Task.detached(priority: .userInitiated) {
            let thumb = Model3DRenderer.shared.thumbnail(url: url)
            await MainActor.run { [weak self] in
                if let thumb { self?.posters[id] = thumb }
                self?.onStillLoaded?()
                self?.notifyVisual()
            }
        }
    }

    private var tagURLs: [UUID: URL] = [:]

    // MARK: Files changed on disk

    /// A file as it was when it was opened: its size and when it was last changed.
    struct FileStamp: Equatable {
        let size: Int
        let date: Date
        /// The file's identity on its disk: a file replaced by another of the same name (a rotated copy, say, that
        /// kept its size and date) is a different file.
        let number: Int
        init?(_ path: String) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: path),
                  let date = a[.modificationDate] as? Date else { return nil }
            size = (a[.size] as? NSNumber)?.intValue ?? 0
            self.date = date
            number = (a[.systemFileNumber] as? NSNumber)?.intValue ?? 0
        }
    }
    private var stamps: [UUID: FileStamp] = [:]

    /// Items whose file is different now from when it was opened (saved over, re-exported), with how
    /// it is now. A file that's gone is offline instead, not changed.
    func changedOnDisk(_ assets: [MediaAsset]) -> [UUID: FileStamp] {
        var changed: [UUID: FileStamp] = [:]
        for a in assets {
            guard let was = stamps[a.id], let now = FileStamp(a.path), now != was else { continue }
            changed[a.id] = now
        }
        return changed
    }

    /// Opens an item's file again, as it is on disk now: its picture, sound, length and everything made
    /// from it (thumbnails, waveform, scrub frames, what's seen and said in it) come from the new file.
    /// Returns the item as the new file describes it, keeping its identity and name.
    func reload(_ asset: MediaAsset) async -> MediaAsset? {
        let original = URL(fileURLWithPath: asset.path)
        for url in Set([original, asset.url]) {
            SceneTagStore.shared.forget(url)
            Transcripts.shared.forget(url)
            AnalysisWarmer.shared.forget(url)
        }
        reverseJobs[asset.id]?.cancel()
        reverseJobs[asset.id] = nil
        enhanceJobs[asset.id]?.cancel()
        enhanceJobs[asset.id] = nil
        enhanceProgress[asset.id] = nil
        // A converted copy is made again from the new original (named for it, so it's a new copy).
        guard let fresh = await importFile(original, replacing: asset) else { return nil }
        notifyVisual()
        return fresh
    }

    /// What a library item shows ("pool", "beach"), once it's been seen.
    func sceneTags(_ id: UUID) -> SceneTags? { tagURLs[id].flatMap { SceneTagStore.shared.tags(for: $0) } }

    /// The file a library item's sound is read from (its converted copy, if it has one).
    func soundURL(_ id: UUID) -> URL? { runtimes[id]?.audioTrack != nil ? runtimes[id]?.asset.url : nil }

    /// What's said in a library item, if it's been heard yet.
    func transcript(_ id: UUID) -> Transcript? { soundURL(id).flatMap { Transcripts.shared.transcript(for: $0) } }

    func forget(_ id: UUID) {
        runtimes[id] = nil
        posters[id] = nil
        waveforms[id] = nil
        reversedWaveforms[id] = nil
        stills[id] = nil
        originals[id] = nil
        originalsTried.remove(id)
        reverseJobs.removeValue(forKey: id)?.cancel()
        enhanceJobs.removeValue(forKey: id)?.cancel()
        enhanceProgress[id] = nil
        reverseFailed.remove(id)
        enhanceFailed.remove(id)
        thumbs = thumbs.filter { $0.key.asset != id }
        pendingThumbs = pendingThumbs.filter { $0.asset != id }
        scrubFrames = scrubFrames.filter { $0.key.asset != id }
        waveformJobs.remove(id)
        stamps[id] = nil
        strips.forget(id)
        scrubCache.forget(id)
    }

    private func adopt(_ rt: MediaRuntime, for asset: MediaAsset) {
        runtimes[asset.id] = rt
        stamps[asset.id] = FileStamp(asset.path)
        if rt.videoTrack != nil {
            // Within a quarter second of each tile's time: with no tolerance AVFoundation hands back the
            // nearest keyframe, and in a file with few of them every tile showed the same picture.
            let gen = rt.makeGenerator(maximumSize: CGSize(width: 320, height: 120), tolerance: CMTime(value: 1, timescale: 4))
            rt.generator = gen
            makePoster(asset, rt)
            tagURLs[asset.id] = rt.asset.url
            // The background work (all of it reading the file) waits a moment, so the poster and the
            // timeline's frames, which someone is looking at, come first.
            later { [weak self] in
                // What it shows, for Media search and Magic: once, in the background.
                SceneTagStore.shared.make(rt.asset.url, isVideo: true, duration: asset.duration)
                // Its best moments, as Magic scores them: ready before Magic needs them.
                AnalysisWarmer.shared.warm(asset.url, kind: asset.kind, song: false)
                self?.strips.make(asset.id, rt, duration: asset.duration)
                if rt.sourceColor.isStandard { self?.scrubCache.make(asset.id, url: rt.asset.url, duration: asset.duration) }
            }
        }
        if rt.audioTrack != nil {
            makeWaveform(asset.id, rt)
            // A song (sound only, 8 seconds or more): its tempo and beats, ready for Magic.
            if rt.videoTrack == nil, asset.duration >= 8 { AnalysisWarmer.shared.warm(asset.url, kind: asset.kind, song: true) }
            // What's said in it, for Magic and Media search: made once, in the background.
            later { Transcripts.shared.make(rt.asset.url) }
        }
    }

    /// Background work on a newly opened file, a few seconds on.
    private func later(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { work() } }
    }

    struct ProbeInfo {
        var duration = 0.0, width = 0, height = 0, fps = 0.0
    }

    nonisolated static func probe(_ url: URL) async -> (MediaRuntime, ProbeInfo)? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let (tracks, playable) = try? await asset.load(.tracks, .isPlayable), playable else { return nil }
        let rt = MediaRuntime(asset: asset)
        var info = ProbeInfo()
        for t in tracks {
            if t.mediaType == .video, rt.videoTrack == nil {
                guard let (decodable, size, tf, rate, range) = try? await t.load(.isDecodable, .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange),
                      decodable, size.width > 0, range.duration.seconds > 0 else { continue }
                rt.videoTrack = t
                rt.videoRange = range
                rt.naturalSize = size
                let rect = CGRect(origin: .zero, size: size).applying(tf)
                info.width = Int(abs(rect.width).rounded())
                info.height = Int(abs(rect.height).rounded())
                info.fps = Double(rate)
                rt.orientation = orientation(for: tf)
                rt.sourceColor = SourceColor.of(t)
                rt.hasAlpha = await Self.trackHasAlpha(t)
            } else if t.mediaType == .audio, rt.audioTrack == nil {
                guard let (decodable, range, scale) = try? await t.load(.isDecodable, .timeRange, .naturalTimeScale),
                      decodable, range.duration.seconds > 0 else { continue }
                rt.audioTrack = t
                rt.audioRange = range
                rt.audioRate = Double(scale)
            }
        }
        guard rt.videoTrack != nil || rt.audioTrack != nil else { return nil }
        // A file whose video stream can't be decoded should go through conversion rather than import as audio.
        if rt.videoTrack == nil, tracks.contains(where: { $0.mediaType == .video }) { return nil }
        info.duration = max(rt.videoRange.end.seconds, rt.audioRange.end.seconds)
        if rt.videoTrack != nil { info.duration = rt.videoRange.end.seconds }
        guard info.duration.isFinite, info.duration > 0 else { return nil }
        return (rt, info)
    }

    nonisolated static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        if abs(t.a) < 0.5 {
            return t.b > 0 ? .right : .left
        }
        return t.a < 0 ? .down : .up
    }

    /// MOGA: detecta si una pista de video de AVFoundation trae canal alfa (ProRes 4444, HEVC con Alpha, Animation, PNG, etc.).
    nonisolated static func trackHasAlpha(_ track: AVAssetTrack) async -> Bool {
        guard let descs = try? await track.load(.formatDescriptions) else { return false }
        let alphaSubtypes: Set<FourCharCode> = [
            kCMVideoCodecType_AppleProRes4444,
            kCMVideoCodecType_AppleProRes4444XQ,
            kCMVideoCodecType_HEVCWithAlpha,
            kCMVideoCodecType_Animation,
            0x706E6720, // 'png '
            0x48617041, // 'HapA'
            0x48617059, // 'HapY'
        ]
        for desc in descs {
            let sub = CMFormatDescriptionGetMediaSubType(desc)
            if alphaSubtypes.contains(sub) { return true }
            if let ext = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel) as? Bool, ext {
                return true
            }
            if let num = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel) as? NSNumber, num.boolValue {
                return true
            }
            if let depth = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_Depth) as? Int,
               depth == 32 || depth == 64 {
                return true
            }
        }
        return false
    }

    // MARK: Posters & stills

    /// The Media tile's picture. A frame that doesn't come (the file busy, a slow drive) is asked for
    /// again a few times, a little later each time, rather than leaving the tile blank.
    private func makePoster(_ asset: MediaAsset, _ rt: MediaRuntime, attempt: Int = 0) {
        let gen = rt.makeGenerator(maximumSize: CGSize(width: 480, height: 480))
        let t = CMTime(seconds: min(1, asset.duration * 0.1), preferredTimescale: 600)
        let id = asset.id
        gen.generateCGImageAsynchronously(for: t) { [weak self] cg, _, _ in
            Task { @MainActor in
                guard let self, self.runtimes[id] === rt else { return }
                if let cg {
                    self.posters[id] = NSImage(cgImage: cg, size: .zero)
                } else if attempt < 5 {
                    try? await Task.sleep(nanoseconds: UInt64(0.5 * pow(2, Double(attempt)) * 1e9))
                    self.makePoster(asset, rt, attempt: attempt + 1)
                }
            }
        }
    }

    private func loadStill(_ asset: MediaAsset) {
        let url = asset.url
        let id = asset.id
        stamps[id] = FileStamp(asset.path)
        tagURLs[id] = url
        SceneTagStore.shared.make(url, isVideo: false, duration: 0)
        AnalysisWarmer.shared.warm(url, kind: .image, song: false)
        Task.detached(priority: .userInitiated) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3840,
            ]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                await MainActor.run { [weak self] in self?.opened(id) }
                return
            }
            await MainActor.run { [weak self] in
                self?.stills[id] = cg
                self?.posters[id] = NSImage(cgImage: cg, size: .zero)
                self?.onStillLoaded?()
                self?.opening.remove(id)
                self?.notifyVisual()
            }
        }
    }

    var onStillLoaded: (() -> Void)?

    func still(_ id: UUID?) -> CGImage? {
        guard let id else { return nil }
        return stills[id]
    }

    // MARK: Timeline thumbnails

    /// Returns a cached filmstrip thumbnail, kicking off generation when missing.
    func thumbnail(asset id: UUID, time: Double) -> CGImage? {
        let key = ThumbKey(asset: id, ms: Int((time * 1000).rounded()))
        if let img = thumbs[key] { return img }
        guard !pendingThumbs.contains(key), let rt = runtimes[id], let gen = rt.generator else { return nil }
        pendingThumbs.insert(key)
        gen.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 600)) { [weak self] cg, _, _ in
            Task { @MainActor in
                // (Not from a file that has since been opened again.)
                guard let self, self.runtimes[id] === rt else { return }
                self.pendingThumbs.remove(key)
                guard let cg else { return }
                if self.thumbs.count > 1500 { self.thumbs.removeAll() }
                self.thumbs[key] = cg
                self.notifyVisual()
            }
        }
        return nil
    }

    /// A timeline thumbnail only if it's already made (asks for nothing).
    func cachedThumbnail(asset id: UUID, time: Double) -> CGImage? {
        thumbs[ThumbKey(asset: id, ms: Int((time * 1000).rounded()))]
    }

    private var scrubFrames: [ThumbKey: CGImage] = [:]

    /// A hover-scrub frame made ahead, at once: the nearest to a point across the item (0 to 1). Nil
    /// until its strip is made; asking moves it to the front of the line.
    func instantFrame(asset: MediaAsset, at fraction: Double) -> CGImage? {
        if let img = strips.frame(asset.id, at: fraction) { return img }
        if let rt = runtimes[asset.id] { strips.make(asset.id, rt, duration: asset.duration, soon: true) }
        return nil
    }

    /// A frame for hover-scrubbing a library tile. Cached frames come back at once; otherwise any
    /// earlier request still in flight is dropped, so the frame keeps up with the mouse.
    func scrubFrame(asset id: UUID, time: Double, completion: @escaping (CGImage) -> Void) {
        let key = ThumbKey(asset: id, ms: Int((time * 1000).rounded()))
        if let img = scrubFrames[key] { return completion(img) }
        guard let rt = runtimes[id], rt.videoTrack != nil else { return }
        let gen = rt.scrubGenerator
        gen.cancelAllCGImageGeneration()
        gen.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 600)) { [weak self] cg, _, _ in
            guard let cg else { return }
            Task { @MainActor in
                guard let self, self.runtimes[id] === rt else { return }
                if self.scrubFrames.count > 600 { self.scrubFrames.removeAll() }
                self.scrubFrames[key] = cg
                completion(cg)
            }
        }
    }

    /// A full-size frame for the main viewer. Any earlier request still in flight is dropped.
    func viewerFrame(asset id: UUID, time: Double, cancelEarlier: Bool = true, completion: @escaping (CGImage) -> Void) {
        guard let rt = runtimes[id], rt.videoTrack != nil else { return }
        let gen = rt.viewerGenerator
        if cancelEarlier { gen.cancelAllCGImageGeneration() }
        gen.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 600)) { cg, _, _ in
            guard let cg else { return }
            // Its values are the file's Rec.709 ones, as playback's are, but labelled "CoreMedia 709",
            // which is shown lighter than playback; labelled Rec.709 it looks as playback does.
            let shown = (cg.colorSpace?.name as String?) == "kCGColorSpaceCoreMedia709" ? (cg.copy(colorSpace: Self.rec709) ?? cg) : cg
            Task { @MainActor in completion(shown) }
        }
    }

    nonisolated static let rec709 = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    // MARK: Reversed sound

    /// A file's reversed sound, if it's ready. If it isn't, it starts being made (`onReverseReady`
    /// says when it's done).
    func reversedAudio(_ id: UUID) -> (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)? {
        if let r = runtimes[id]?.reversedAudio { return r }
        _ = prepareReversedAudio(id)
        return nil
    }

    @discardableResult
    func prepareReversedAudio(_ id: UUID) -> Task<Void, Never>? {
        guard let rt = runtimes[id], rt.reversedAudio == nil, let track = rt.audioTrack else { return nil }
        if let job = reverseJobs[id] { return job }
        let asset = rt.asset
        let out = ReverseAudio.cacheURL(for: asset.url)
        let job = Task { [weak self] in
            let ready: Bool = await Task.detached(priority: .userInitiated) {
                if FileManager.default.fileExists(atPath: out.path) { return true }
                do { try ReverseAudio.render(asset: asset, track: track, to: out); return true } catch { return false }
            }.value
            let file = AVURLAsset(url: out, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            var loaded: (AVAssetTrack, CMTimeRange)?
            if ready, let t = try? await file.loadTracks(withMediaType: .audio).first, let r = try? await t.load(.timeRange) { loaded = (t, r) }
            // (Not from a file that has since been opened again.)
            guard let self, self.runtimes[id] === rt else { return }
            self.reverseJobs[id] = nil
            if let (t, r) = loaded {
                self.reverseFailed.remove(id)
                rt.reversedAudio = (file, t, r)
                self.onReverseReady?()
            } else {
                self.reverseFailed.insert(id)
                log.error("Couldn't make the reversed sound of \(asset.url.lastPathComponent, privacy: .public)")
            }
        }
        reverseJobs[id] = job
        return job
    }

    // MARK: Enhanced sound

    /// A file's sound split for Voice Isolation (the voice, everything else), if it's ready. If it isn't, it starts being
    /// made (`enhanceProgress` shows how far, `onEnhanceReady` says when it's done).
    func enhancedAudio(_ id: UUID) -> [(asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)]? {
        if let e = runtimes[id]?.enhancedAudio { return e }
        _ = prepareEnhancedAudio(id)
        return nil
    }

    @discardableResult
    func prepareEnhancedAudio(_ id: UUID) -> Task<Void, Never>? {
        guard let rt = runtimes[id], rt.enhancedAudio == nil, let track = rt.audioTrack else { return nil }
        if let job = enhanceJobs[id] { return job }
        let asset = rt.asset
        let stems = AudioEnhancer.stems(for: asset.url)
        if !AudioEnhancer.ready(stems) { enhanceProgress[id] = 0 }
        let job = Task { [weak self] in
            let ready: Bool = await Task.detached(priority: .userInitiated) {
                if AudioEnhancer.ready(stems) { return true }
                do {
                    var last = 0.0
                    try AudioEnhancer.render(asset: asset, track: track, to: stems) { p in
                        guard p - last >= 0.01 || p >= 1 else { return }
                        last = p
                        Task { @MainActor [weak self] in if self?.enhanceProgress[id] != nil { self?.enhanceProgress[id] = p } }
                    }
                    return true
                } catch { return false }
            }.value
            // Each file kept with its track: a track whose file has been let go can't be read.
            var loaded: [(AVURLAsset, AVAssetTrack, CMTimeRange)] = []
            if ready {
                for url in [stems.voice, stems.rest] {
                    let file = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                    if let t = try? await file.loadTracks(withMediaType: .audio).first, let r = try? await t.load(.timeRange) { loaded.append((file, t, r)) }
                }
            }
            guard let self, self.runtimes[id] === rt else { return }
            self.enhanceJobs[id] = nil
            self.enhanceProgress[id] = nil
            if loaded.count == 2 {
                self.enhanceFailed.remove(id)
                rt.enhancedAudio = loaded.map { (asset: $0.0, track: $0.1, range: $0.2) }
                self.onEnhanceReady?()
            } else {
                self.enhanceFailed.insert(id)
                log.error("Couldn't make the enhanced sound of \(asset.url.lastPathComponent, privacy: .public)")
            }
        }
        enhanceJobs[id] = job
        return job
    }

    /// Waits until every enhanced clip's sound is ready (before exporting).
    func prepareEnhancedAudio(for project: Project) async {
        let ids = Set(timelineClips(project).filter { $0.kind == .audio && $0.voiceIsolation?.on == true }.compactMap(\.assetID))
        for id in ids { await prepareEnhancedAudio(id)?.value }
    }

    func needsEnhancedAudio(_ project: Project) -> Bool {
        timelineClips(project).contains { c in
            guard c.kind == .audio, c.voiceIsolation?.on == true, let id = c.assetID, let rt = runtimes[id] else { return false }
            return rt.audioTrack != nil && rt.enhancedAudio == nil
        }
    }

    /// Waits until every reversed clip's sound is ready (before exporting).
    func prepareReversedAudio(for project: Project) async {
        let ids = Set(timelineClips(project).filter { $0.kind == .audio && $0.playsBackwards }.compactMap(\.assetID))
        for id in ids { await prepareReversedAudio(id)?.value }
    }

    func needsReversedAudio(_ project: Project) -> Bool {
        timelineClips(project).contains { c in
            guard c.kind == .audio, c.playsBackwards, let id = c.assetID, let rt = runtimes[id] else { return false }
            return rt.audioTrack != nil && rt.reversedAudio == nil
        }
    }

    /// Names of the timeline's files whose reversed or enhanced sound failed to be made.
    func failedSound(_ project: Project) -> [String] {
        let ids = Set(timelineClips(project).compactMap { c -> UUID? in
            guard c.kind == .audio, let id = c.assetID, let rt = runtimes[id], rt.audioTrack != nil else { return nil }
            if c.playsBackwards, rt.reversedAudio == nil, reverseFailed.contains(id) { return id }
            if c.voiceIsolation?.on == true, rt.enhancedAudio == nil, enhanceFailed.contains(id) { return id }
            return nil
        })
        return project.assets.filter { ids.contains($0.id) }.map(\.name)
    }

    // MARK: Waveforms

    /// The waveform the way a clip plays it: mirrored for a reversed clip.
    func waveform(_ c: Clip) -> Waveform? {
        guard let id = c.assetID, let wf = waveforms[id] else { return nil }
        guard c.playsBackwards else { return wf }
        if let r = reversedWaveforms[id] { return r }
        let r = Waveform(peaksPerSecond: wf.peaksPerSecond, peaks: wf.peaks.reversed(), left: wf.left.reversed(), right: wf.right.reversed(), rms: wf.rms.reversed())
        reversedWaveforms[id] = r
        return r
    }

    private func makeWaveform(_ id: UUID, _ rt: MediaRuntime) {
        guard let track = rt.audioTrack, !waveformJobs.contains(id) else { return }
        waveformJobs.insert(id)
        let asset = rt.asset
        Task.detached(priority: .userInitiated) {
            // Made once per file and kept on disk, so reopening a project shows waveforms at once.
            let cache = WaveformReader.cacheURL(for: asset.url)
            var wf = WaveformReader.load(cache)
            if wf == nil {
                wf = await BlockingWork.run { WaveformReader.read(asset: asset, track: track) }
                if let wf { WaveformReader.save(wf, to: cache) }
            }
            await MainActor.run { [weak self] in
                // (Not from a file that has since been opened again.)
                guard let self, self.runtimes[id] === rt else { return }
                self.waveformJobs.remove(id)
                if let wf { self.waveforms[id] = wf; self.reversedWaveforms[id] = nil }
                self.notifyVisual()
            }
        }
    }
}

// MARK: - Waveform extraction

enum WaveformReader {
    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MogaVideoEdit/Waveforms", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cacheURL(for source: URL) -> URL {
        folder.appendingPathComponent(ReverseAudio.cacheName(for: source) + ".wave")
    }

    // MARK: Cache file: "ERWF", version, peaks per second, count, then peaks, left, right, rms as Float32.

    private static let magic: UInt32 = 0x4657_5245 // "ERWF"
    private static let version: UInt32 = 1

    static func save(_ wf: Waveform, to url: URL) {
        var d = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(magic); put(version); put(wf.peaksPerSecond); put(UInt32(wf.peaks.count))
        for arr in [wf.peaks, wf.left, wf.right, wf.rms] {
            guard arr.count == wf.peaks.count else { return }
            arr.withUnsafeBytes { d.append(contentsOf: $0) }
        }
        try? d.write(to: url, options: .atomic)
    }

    static func load(_ url: URL) -> Waveform? {
        guard let d = try? Data(contentsOf: url), d.count >= 20 else { return nil }
        return d.withUnsafeBytes { raw -> Waveform? in
            guard raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == magic,
                  raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == version else { return nil }
            let pps = raw.loadUnaligned(fromByteOffset: 8, as: Double.self)
            let n = Int(raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self))
            guard n > 0, d.count == 20 + n * 4 * 4 else { return nil }
            func array(_ k: Int) -> [Float] {
                [Float](unsafeUninitializedCapacity: n) { buf, count in
                    _ = memcpy(buf.baseAddress!, raw.baseAddress! + 20 + k * n * 4, n * 4)
                    count = n
                }
            }
            return Waveform(peaksPerSecond: pps, peaks: array(0), left: array(1), right: array(2), rms: array(3))
        }
    }

    // MARK: Reading

    /// Decodes the sound once and sums it into short stretches. The sums use Accelerate's vector
    /// routines, so they run at full speed whatever the build settings.
    static func read(asset: AVAsset, track: AVAssetTrack, peaksPerSecond: Double = 200) -> Waveform? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        let stall = StallGuard(reader)
        defer { stall.stop() }

        var peaks: [Float] = [], left: [Float] = [], right: [Float] = [], rms: [Float] = []
        // The stretch being filled, which can run across decoded buffers.
        var peak: Float = 0, l: Float = 0, r: Float = 0, squares: Float = 0, fill = 0.0
        var samples = [Float]()
        var loudest = [Float]()

        while let sample = output.copyNextSampleBuffer() {
            stall.tick()
            guard let block = CMSampleBufferGetDataBuffer(sample),
                  let fmt = CMSampleBufferGetFormatDescription(sample),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee else { continue }
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            let framesPerBucket = asbd.mSampleRate / peaksPerSecond
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            let frames = count / channels
            guard frames > 0 else { continue }
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            if loudest.count < frames { loudest = [Float](repeating: 0, count: frames) }
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: raw.baseAddress!)
            }
            samples.withUnsafeBufferPointer { s in
                loudest.withUnsafeMutableBufferPointer { m in
                    let src = s.baseAddress!, dst = m.baseAddress!
                    // Loudest channel of each frame.
                    vDSP_vabs(src, vDSP_Stride(channels), dst, 1, vDSP_Length(frames))
                    for ch in 1..<channels {
                        vDSP_vmaxmg(src + ch, vDSP_Stride(channels), dst, 1, dst, 1, vDSP_Length(frames))
                    }
                    let rightChannel = min(1, channels - 1)
                    var pos = 0
                    while pos < frames {
                        let need = max(1, Int((framesPerBucket - fill).rounded(.up)))
                        let take = min(need, frames - pos)
                        let n = vDSP_Length(take)
                        var v: Float = 0
                        vDSP_maxv(dst + pos, 1, &v, n); peak = max(peak, v)
                        vDSP_svesq(dst + pos, 1, &v, n); squares += v
                        vDSP_maxmgv(src + pos * channels, vDSP_Stride(channels), &v, n); l = max(l, v)
                        vDSP_maxmgv(src + pos * channels + rightChannel, vDSP_Stride(channels), &v, n); r = max(r, v)
                        fill += Double(take)
                        pos += take
                        if fill >= framesPerBucket - 1e-6 {
                            peaks.append(peak)
                            rms.append((squares / Float(max(1, fill))).squareRoot())
                            left.append(l)
                            right.append(r)
                            peak = 0; l = 0; r = 0; squares = 0
                            fill -= framesPerBucket
                        }
                    }
                }
            }
        }
        // A read cut short (its file moved mid-read) isn't kept: it's made again next time.
        guard !peaks.isEmpty, reader.status == .completed else { return nil }
        return Waveform(peaksPerSecond: peaksPerSecond, peaks: peaks, left: left, right: right, rms: rms)
    }
}

// MARK: - ffmpeg fallback

enum FFmpeg {
    /// MogaVideoEdit's own (a small LGPL build in the app, Contents/MacOS/ffmpeg); one installed on the
    /// Mac only if that's missing.
    static var binary: String? {
        ([Bundle.main.url(forAuxiliaryExecutable: "ffmpeg")?.path].compactMap { $0 }
            + ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// MOGA: prefiere el ffmpeg completo del sistema (Homebrew) cuando existe, porque incluye códecs
    /// profesionales de After Effects / Premiere (ProRes 4444, VP9 Alpha, DNxHR, CineForm, HAP,
    /// Animation, UtVideo, AV1, GIF, MP3, FLAC); cae al embebido si no está instalado.
    static var fullBinary: String? {
        (["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
            + [Bundle.main.url(forAuxiliaryExecutable: "ffmpeg")?.path].compactMap { $0 })
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var ffprobeBinary: String? {
        ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    struct StreamProbe {
        var hasAlpha = false
        var videoCodec: String?
        var pixFmt: String?
    }

    /// Inspecciona el flujo de video con ffprobe (o ffmpeg -i) para detectar canal alfa y códec real.
    static func probeStream(_ url: URL) async -> StreamProbe {
        let ext = url.pathExtension.lowercased()
        var res = StreamProbe()
        if let probe = ffprobeBinary {
            let (ok, out) = await runCapture(probe, [
                "-v", "error", "-select_streams", "v:0",
                "-show_entries", "stream=codec_name,pix_fmt:stream_tags=alpha_mode",
                "-of", "default=noprint_wrappers=1", url.path
            ])
            if ok {
                for line in out.split(separator: "\n") {
                    let parts = line.split(separator: "=", maxSplits: 1)
                    guard parts.count == 2 else { continue }
                    let k = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
                    if k == "codec_name" { res.videoCodec = v }
                    else if k == "pix_fmt" { res.pixFmt = v }
                    else if k == "tag:alpha_mode" || k == "alpha_mode", v == "1" { res.hasAlpha = true }
                }
            }
        }
        if let pf = res.pixFmt {
            if pf.contains("yuva") || pf.contains("rgba") || pf.contains("bgra") || pf.contains("argb")
                || pf.contains("abgr") || pf.contains("gbrap") || pf.hasPrefix("ya") || pf == "pal8" {
                res.hasAlpha = true
            }
        }
        if let c = res.videoCodec, ["qtrle", "png", "apng", "gif", "webp", "hap"].contains(c) {
            if c == "qtrle" || c == "gif" || c == "apng" || c == "webp" || c == "png" {
                res.hasAlpha = true
            }
        }
        if ["gif", "apng", "webp"].contains(ext) { res.hasAlpha = true }
        return res
    }

    static var cacheDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MogaVideoEdit/Converted", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var proxyDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MogaVideoEdit/Proxies", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// El proxy que ya está en disco para este medio aunque el proyecto no lo traiga apuntado: se
    /// nombran por la huella del original (ruta, tamaño, fecha y si tiene alfa), así que tras reiniciar
    /// la app o abrir el proyecto en otro equipo siguen sirviendo sin volver a hacerlos.
    static func rememberedProxy(for asset: MediaAsset) -> URL? {
        guard asset.kind == .video else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: asset.path)
        guard let size = attrs?[.size] as? Int, size > 0 else { return nil }
        let base = (asset.path as NSString).lastPathComponent as NSString
        for alpha in [true, false] {
            let stamp = "\(asset.path)|\(size)|\(attrs?[.modificationDate] ?? Date.distantPast)|\(alpha ? "a" : "o")"
            var hash: UInt64 = 0xcbf29ce484222325
            for byte in stamp.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            let out = proxyDir.appendingPathComponent(base.deletingPathExtension + "-" + String(hash, radix: 36) + ".mov")
            if FileManager.default.fileExists(atPath: out.path) { return out }
        }
        return nil
    }

    /// MOGA: el proxy: una copia mas pequena del fichero, para editar sin que el disco sufra. Se
    /// hace con el codificador de hardware, asi que es rapido; el original sigue intacto y es el
    /// que se exporta. Si el original tiene alfa, el proxy se hace en ProRes 4444 para no perderlo.
    static func makeProxy(_ url: URL, maxWidth: Int) async -> URL? {
        guard let bin = fullBinary ?? binary else { return nil }
        let info = await probeStream(url)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\(url.path)|\(attrs?[.size] ?? 0)|\(attrs?[.modificationDate] ?? Date.distantPast)|\(info.hasAlpha ? "a" : "o")"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in stamp.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let base = url.deletingPathExtension().lastPathComponent + "-" + String(hash, radix: 36)
        let out = proxyDir.appendingPathComponent(base + ".mov")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        // Written aside and renamed once whole, so a half-made proxy is never taken for one.
        let part = proxyDir.appendingPathComponent(base + ".part-\(UUID().uuidString).mov")
        let args: [String]
        if info.hasAlpha {
            args = ["-y", "-i", url.path, "-map", "0:v:0", "-map", "0:a:0?",
                    "-vf", "scale=\(maxWidth):-2:flags=bicubic",
                    "-c:v", "prores_ks", "-profile:v", "4444", "-pix_fmt", "yuva444p10le", "-vendor", "apl0",
                    "-c:a", "aac", "-b:a", "96k", part.path]
        } else {
            args = ["-y", "-i", url.path, "-map", "0:v:0", "-map", "0:a:0?",
                    "-vf", "scale=\(maxWidth):-2:flags=bicubic",
                    "-c:v", "h264_videotoolbox", "-q:v", "60", "-pix_fmt", "yuv420p",
                    "-c:a", "aac", "-b:a", "96k", part.path]
        }
        guard await run(bin, args), await MediaStore.probe(part) != nil else {
            try? FileManager.default.removeItem(at: part)
            return nil
        }
        do { try FileManager.default.moveItem(at: part, to: out) } catch {
            try? FileManager.default.removeItem(at: part)
            return FileManager.default.fileExists(atPath: out.path) ? out : nil
        }
        return out
    }

    /// Rewraps (or, failing that, transcodes) a file into something AVFoundation decodes.
    /// Preserves alpha channel via ProRes 4444 (`yuva444p10le`) and supports pro codecs (DNxHR, CineForm,
    /// Animation/qtrle, WebM VP8/VP9 Alpha, HAP, UtVideo, AV1, MXF, GIF/WebP/APNG).
    static func makePlayable(_ url: URL) async -> URL? {
        guard let bin = fullBinary ?? binary else { return nil }
        if CommandLine.arguments.contains("--import-test") {
            FileHandle.standardError.write("IMPORT converting with \(bin)\n".data(using: .utf8)!)
        }
        let info = await probeStream(url)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\(url.path)|\(attrs?[.size] ?? 0)|\(attrs?[.modificationDate] ?? Date.distantPast)|\(attrs?[.systemFileNumber] ?? 0)|v2-\(info.hasAlpha ? "a" : "o")"
        // A hash that is the same on every launch, so re-converting a file reuses its copy's name.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in stamp.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let base = url.deletingPathExtension().lastPathComponent + "-" + String(hash, radix: 36)
        let out = cacheDir.appendingPathComponent(base + ".mov")
        if FileManager.default.fileExists(atPath: out.path), await MediaStore.probe(out) != nil {
            return out
        }

        // 0. Videos con canal alfa (WebM VP8/VP9 Alpha, QuickTime Animation qtrle, PNG mov, HAP Alpha,
        //    CineForm RGBA, UtVideo RGBA, GIF/WebP/APNG animados): transcodificar a ProRes 4444 con alfa.
        if info.hasAlpha {
            var inputArgs: [String] = ["-y"]
            if info.videoCodec == "vp9" { inputArgs += ["-c:v", "libvpx-vp9"] }
            else if info.videoCodec == "vp8" { inputArgs += ["-c:v", "libvpx"] }
            inputArgs += ["-i", url.path]
            let proresArgs = inputArgs + [
                "-map", "0:v:0", "-map", "0:a:0?",
                "-c:v", "prores_ks", "-profile:v", "4444", "-pix_fmt", "yuva444p10le", "-vendor", "apl0",
                "-c:a", "aac", "-b:a", "256k", out.path
            ]
            if await run(bin, proresArgs), await MediaStore.probe(out) != nil { return out }
            // Reintentar sin audio por si el contenedor (GIF/WebP/PNG) no tiene audio o falla el mapeo.
            let proresNoAudio = inputArgs + [
                "-map", "0:v:0", "-an",
                "-c:v", "prores_ks", "-profile:v", "4444", "-pix_fmt", "yuva444p10le", "-vendor", "apl0",
                out.path
            ]
            if await run(bin, proresNoAudio), await MediaStore.probe(out) != nil { return out }
        }

        // 1. Stream copy into a QuickTime container (instant for H.264/HEVC/AAC inside MKV/MXF/TS etc).
        for tag in [["-tag:v", "hvc1"], []] {
            guard await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a:0?", "-c", "copy"] + tag + [out.path]),
                  await MediaStore.probe(out) != nil else { continue }
            if await soundPlays(out) { return out }
            if await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a:0?", "-c:v", "copy"] + tag
                                + ["-c:a", "aac", "-b:a", "256k", out.path]),
               await MediaStore.probe(out) != nil, await soundPlays(out) { return out }
            if await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a:0?", "-c", "copy"] + tag + [out.path]),
               await MediaStore.probe(out) != nil { return out }
            break
        }

        // 2. Códecs profesionales de edición (DNxHD/DNxHR, CineForm, FFV1, UtVideo, MagicYUV, EXR/DPX, 10-bit):
        //    convertir a ProRes 422 para preservar calidad de edición sin pérdidas visibles.
        let proCodecs: Set<String> = ["dnxhd", "cfhd", "ffv1", "utvideo", "magicyuv", "exr", "dpx", "v210", "r210", "hap"]
        if let c = info.videoCodec, proCodecs.contains(c) {
            if await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a:0?",
                               "-c:v", "prores_ks", "-profile:v", "2", "-pix_fmt", "yuv422p10le", "-vendor", "apl0",
                               "-c:a", "pcm_s24le", out.path]),
               await MediaStore.probe(out) != nil { return out }
        }

        // 3. Full transcode with the hardware encoder (o fallback libx264).
        if await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a:0?",
                           "-c:v", "h264_videotoolbox", "-q:v", "70", "-pix_fmt", "yuv420p",
                           "-c:a", "aac", "-b:a", "256k", out.path]),
           await MediaStore.probe(out) != nil { return out }
        if await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a:0?",
                           "-c:v", "libx264", "-crf", "18", "-preset", "fast", "-pix_fmt", "yuv420p",
                           "-c:a", "aac", "-b:a", "256k", out.path]),
           await MediaStore.probe(out) != nil { return out }
        try? FileManager.default.removeItem(at: out)
        return nil
    }

    /// Ejecuta ffmpeg devolviendo (éxito, stderr) para exportaciones externas (WebM, GIF, MP3, FLAC).
    static func runExternal(_ args: [String]) async -> (ok: Bool, error: String) {
        guard let bin = fullBinary ?? binary else {
            return (false, "FFmpeg is not installed on this Mac.")
        }
        return await runCaptureStderr(bin, args)
    }

    private static func runCapture(_ bin: String, _ args: [String]) async -> (Bool, String) {
        await withCheckedContinuation { cont in
            let p = Process()
            let pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = args
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                cont.resume(returning: (proc.terminationStatus == 0, String(data: data, encoding: .utf8) ?? ""))
            }
            do { try p.run() } catch { cont.resume(returning: (false, "")) }
        }
    }

    /// What a running ffmpeg has written to stderr, read as it goes (a full pipe would stall it).
    private final class PipeText: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        /// The last 64 KB are plenty to say what went wrong.
        func read(_ next: () -> Data) {
            lock.lock(); defer { lock.unlock() }
            data.append(next())
            if data.count > 1 << 16 { data = Data(data.suffix(1 << 16)) }
        }
        var text: String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Cancelling the task ends the process.
    private static func runCaptureStderr(_ bin: String, _ args: [String]) async -> (Bool, String) {
        let p = Process()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let pipe = Pipe()
                let out = PipeText()
                p.executableURL = URL(fileURLWithPath: bin)
                p.arguments = ["-hide_banner", "-loglevel", "error", "-nostdin"] + args
                p.standardOutput = FileHandle.nullDevice
                p.standardError = pipe
                pipe.fileHandleForReading.readabilityHandler = { h in
                    out.read {
                        let d = h.availableData
                        if d.isEmpty { h.readabilityHandler = nil }
                        return d
                    }
                }
                p.terminationHandler = { proc in
                    pipe.fileHandleForReading.readabilityHandler = nil
                    out.read { pipe.fileHandleForReading.readDataToEndOfFile() }
                    cont.resume(returning: (proc.terminationStatus == 0, out.text))
                }
                do {
                    try p.run()
                    if Task.isCancelled { p.terminate() }
                } catch {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    cont.resume(returning: (false, error.localizedDescription))
                }
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }

    /// Whether macOS can decode the file's sound (true when it has none).
    static func soundPlays(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return true }
        guard let reader = try? AVAssetReader(asset: asset) else { return false }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        guard reader.canAdd(out) else { return false }
        reader.add(out)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 600))
        guard reader.startReading() else { return false }
        defer { reader.cancelReading() }
        return out.copyNextSampleBuffer() != nil && reader.status != .failed
    }

    private static func run(_ bin: String, _ args: [String]) async -> Bool {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-hide_banner", "-loglevel", "error", "-nostdin"] + args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { cont.resume(returning: $0.terminationStatus == 0) }
            do { try p.run() } catch { cont.resume(returning: false) }
        }
    }
}
