import SwiftUI
import AVFoundation
import AVKit
import AppKit

/// MOGA: Previsualizador de Medios independiente estilo Premiere Pro (Source Monitor).
/// Permite reproducir cualquier medio de la librería (video, audio, foto o modelo 3D) sin tocar el timeline,
/// marcar puntos In (`[`) y Out (`]`), hacer scrub frame a frame e insertar el rango elegido al timeline.
struct SourceMonitorView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var ws: WorkspaceLayout

    @State private var player: AVPlayer?
    @State private var loadedAssetID: UUID?
    @State private var playing = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var markIn: Double? = nil
    @State private var markOut: Double? = nil
    @State private var timeObserver: Any?
    @State private var model3DAngle: Double = 25

    private var asset: MediaAsset? {
        if let id = ws.sourceAssetID, let found = model.project.asset(id) { return found }
        return model.project.assets.first
    }

    var body: some View {
        VStack(spacing: 0) {
            // Cabecera del Source Monitor
            HStack(spacing: 8) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x38BDF8))
                Text(asset?.name ?? "Source Monitor")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let a = asset {
                    Text(badgeText(a))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.textFaint)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.ink.opacity(0.06)))
                }
                Spacer()
                if !model.project.assets.isEmpty {
                    Menu {
                        ForEach(model.project.assets) { a in
                            Button(a.name) { ws.sourceAssetID = a.id }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Media").font(.system(size: 10.5, weight: .medium))
                            Image(systemName: "chevron.down").font(.system(size: 8))
                        }
                        .foregroundStyle(Theme.textDim)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.ink.opacity(0.06)))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.panel)
            .overlay(alignment: .bottom) { Hairline(solid: true) }

            // Visor del Source Monitor
            ZStack {
                Color.black
                if let a = asset {
                    switch a.kind {
                    case .video:
                        if let player {
                            SourceAVPlayerSurface(player: player)
                        }
                    case .audio:
                        VStack(spacing: 10) {
                            Image(systemName: "waveform")
                                .font(.system(size: 42, weight: .light))
                                .foregroundStyle(Color(hex: 0x9AC31C))
                            Text(a.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.white.opacity(0.9))
                            Text(Timecode.string(duration, fps: model.project.fps))
                                .font(Theme.mono(12)).foregroundStyle(Color.white.opacity(0.6))
                        }
                    case .image:
                        if let cg = model.media.still(a.id) {
                            Image(nsImage: NSImage(cgImage: cg, size: .zero))
                                .resizable().scaledToFit()
                        }
                    case .model3D:
                        if let img = model.media.posters[a.id] {
                            VStack(spacing: 8) {
                                Image(nsImage: img)
                                    .resizable().scaledToFit()
                                    .padding(12)
                                Text("3D Model · Drag to Timeline or click Insert to animate in 3D")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Color.white.opacity(0.6))
                                    .padding(.bottom, 8)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(Theme.textFaint)
                        Text("Double-click any media in the library to preview here")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            // Scrubber con rango Mark In / Out
            if let a = asset, a.kind == .video || a.kind == .audio {
                sourceScrubber
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .background(Theme.panel)
            }

            // Barra de transporte y botones de edición (Mark In, Mark Out, Insert to Timeline)
            HStack(spacing: 8) {
                if let a = asset, a.kind == .video || a.kind == .audio {
                    Text(Timecode.string(currentTime, fps: model.project.fps))
                        .font(Theme.mono(11, .medium))
                        .foregroundStyle(Theme.text)
                    Text("/ " + Timecode.string(duration, fps: model.project.fps))
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.textFaint)

                    Spacer(minLength: 4)

                    IconButton(symbol: "backward.frame.fill", size: 24, help: "Step Back 1 Frame") { step(-1) }
                    IconButton(symbol: playing ? "pause.fill" : "play.fill", active: playing, size: 26, help: "Play / Pause Source") { togglePlay() }
                    IconButton(symbol: "forward.frame.fill", size: 24, help: "Step Forward 1 Frame") { step(1) }

                    Divider().frame(height: 14)

                    IconButton(symbol: "bracket.square.left", active: markIn != nil, size: 24, help: "Mark In") {
                        markIn = currentTime
                        if let mo = markOut, mo <= currentTime { markOut = nil }
                    }
                    IconButton(symbol: "bracket.square.right", active: markOut != nil, size: 24, help: "Mark Out") {
                        markOut = currentTime
                        if let mi = markIn, mi >= currentTime { markIn = nil }
                    }
                    if markIn != nil || markOut != nil {
                        IconButton(symbol: "xmark.circle", size: 22, help: "Clear In/Out") {
                            markIn = nil; markOut = nil
                        }
                    }
                } else {
                    Spacer()
                }

                Spacer(minLength: 4)

                if let a = asset {
                    Button {
                        insertToTimeline(a)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.to.line")
                                .font(.system(size: 10, weight: .semibold))
                            Text(markIn != nil || markOut != nil ? "Insert Range" : "Insert")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Theme.accent))
                    }
                    .buttonStyle(.plain)
                    .help("Insert selected range into timeline at playhead")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.panel)
            .overlay(alignment: .top) { Hairline(solid: true) }
        }
        .onAppear { loadAssetIfNeeded() }
        .onChange(of: ws.sourceAssetID) { _, _ in loadAssetIfNeeded() }
        .onDisappear { tearDownPlayer() }
    }

    private var sourceScrubber: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let dur = max(duration, 0.001)
            let frac = min(max(currentTime / dur, 0), 1)
            let inFrac = min(max((markIn ?? 0) / dur, 0), 1)
            let outFrac = min(max((markOut ?? dur) / dur, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.12)).frame(height: 5)
                if markIn != nil || markOut != nil {
                    Capsule()
                        .fill(Color(hex: 0x38BDF8).opacity(0.55))
                        .frame(width: max(2, CGFloat(outFrac - inFrac) * w), height: 5)
                        .offset(x: CGFloat(inFrac) * w)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: 11, height: 11)
                    .shadow(radius: 1)
                    .offset(x: max(0, min(w - 11, CGFloat(frac) * w - 5.5)))
            }
            .frame(height: 16)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let f = min(max(Double(v.location.x / w), 0), 1)
                        seek(to: f * dur)
                    }
            )
        }
        .frame(height: 16)
    }

    private func badgeText(_ a: MediaAsset) -> String {
        switch a.kind {
        case .video: "\(a.width)×\(a.height) · \(Int(a.fps.rounded()))fps"
        case .audio: "Audio"
        case .image: "\(a.width)×\(a.height)"
        case .model3D: "3D Model"
        }
    }

    private func loadAssetIfNeeded() {
        guard let a = asset else { tearDownPlayer(); return }
        guard loadedAssetID != a.id else { return }
        tearDownPlayer()
        loadedAssetID = a.id
        markIn = nil
        markOut = nil
        currentTime = 0
        duration = a.duration
        guard a.kind == .video || a.kind == .audio else { return }
        let p = AVPlayer(url: a.url)
        player = p
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { t in
            MainActor.assumeIsolated {
                currentTime = t.seconds.isFinite ? t.seconds : 0
                if let mo = markOut, playing, currentTime >= mo {
                    p.pause()
                    playing = false
                }
            }
        }
    }

    private func tearDownPlayer() {
        if let obs = timeObserver, let p = player { p.removeTimeObserver(obs) }
        timeObserver = nil
        player?.pause()
        player = nil
        playing = false
    }

    private func togglePlay() {
        guard let p = player else { return }
        if playing {
            p.pause()
            playing = false
        } else {
            if let mo = markOut, currentTime >= mo - 0.02 {
                seek(to: markIn ?? 0)
            } else if currentTime >= duration - 0.05 {
                seek(to: markIn ?? 0)
            }
            p.play()
            playing = true
        }
    }

    private func seek(to t: Double) {
        let clamped = min(max(t, 0), max(duration, 0))
        currentTime = clamped
        player?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func step(_ frames: Int) {
        let fps = max(1, asset?.fps ?? model.project.fps)
        seek(to: currentTime + Double(frames) / fps)
    }

    private func insertToTimeline(_ a: MediaAsset) {
        let t = model.project.snapFrame(model.playhead)
        let srcStart = (a.kind == .video || a.kind == .audio) ? (markIn ?? 0) : 0
        let rawDur: Double
        if a.kind == .video || a.kind == .audio {
            let end = markOut ?? a.duration
            rawDur = max(0.1, end - srcStart)
        } else {
            rawDur = 5.0
        }
        let vTrack = model.project.freeTrack(.video, start: t, duration: rawDur) ?? model.project.videoTracks.first?.id ?? UUID()
        let aTrack = model.project.freeTrack(.audio, start: t, duration: rawDur) ?? model.project.audioTracks.first?.id ?? UUID()
        var clips = model.makeClips(.asset(a.id), at: t, videoTrack: vTrack, audioTrack: aTrack)
        for i in clips.indices {
            if clips[i].kind.usesSource {
                clips[i].sourceStart = srcStart
                clips[i].duration = rawDur
            }
        }
        guard !clips.isEmpty else { return }
        let ids = Set(clips.map(\.id))
        model.mutate(action: "Insert from Source") { p in
            for c in clips { p.clips.append(c) }
        }
        model.selection = ids
        model.seek(to: t + rawDur)
    }
}

private struct SourceAVPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        v.player = player
        return v
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }
}
