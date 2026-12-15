import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

// Split out of EditorModel.swift (no behaviour change): Layers
extension EditorModel {
    // MARK: - Alignment & Distribution (MOGA)

    enum ClipAlignment {
        case left, centerH, right
        case top, centerV, bottom
        case centerBoth
    }

    enum ClipDistribution {
        case horizontal, vertical
    }

    /// Mitad del ancho y alto visibles de un clip (en fracción del cuadro) teniendo en cuenta escala, forma vectorial y proporción del medio.
    func visualHalfSize(of clip: Clip, in p: Project, scale: Double) -> (hw: Double, hh: Double) {
        let cw = max(1.0, Double(p.width))
        let ch = max(1.0, Double(p.height))
        if let sh = clip.shape {
            let shortSide = min(cw, ch)
            let wFrac = (sh.width * shortSide) / cw
            let hFrac = (sh.height * shortSide) / ch
            return (0.5 * wFrac * scale, 0.5 * hFrac * scale)
        }
        if let aid = clip.assetID, let asset = p.asset(aid), asset.width > 0, asset.height > 0 {
            let aw = Double(asset.width), ah = Double(asset.height)
            let fit = min(cw / aw, ch / ah)
            let wFrac = (aw * fit) / cw
            let hFrac = (ah * fit) / ch
            return (0.5 * wFrac * scale, 0.5 * hFrac * scale)
        }
        return (0.5 * scale, 0.5 * scale)
    }

    /// Alinea los clips indicados (visuales y/o títulos) respecto al cuadro o al margen Title Safe (80%).
    func alignClips(_ ids: [UUID], _ alignment: ClipAlignment, toSafeMargin: Bool? = nil) {
        let idSet = Set(ids)
        guard !idSet.isEmpty else { return }
        let safe = toSafeMargin ?? alignToSafeMargin
        let limit: Double = safe ? 0.40 : 0.50
        let textInsetX: Double = safe ? 0.10 : 0.05
        let textInsetY: Double = safe ? 0.10 : 0.08
        let tNow = playhead

        mutate { p in
            for i in p.clips.indices where idSet.contains(p.clips[i].id) {
                let kind = p.clips[i].kind
                if kind == .text {
                    var tx = p.clips[i].text.x
                    var ty = p.clips[i].text.y
                    switch alignment {
                    case .left:       tx = textInsetX
                    case .centerH:    tx = 0.5
                    case .right:      tx = 1.0 - textInsetX
                    case .top:        ty = textInsetY
                    case .centerV:    ty = 0.5
                    case .bottom:     ty = 1.0 - textInsetY
                    case .centerBoth: tx = 0.5; ty = 0.5
                    }
                    p.clips[i].text.x = tx
                    p.clips[i].text.y = ty
                    if p.clips[i].hasTrack(AnimProp.x.rawValue),
                       alignment == .left || alignment == .centerH || alignment == .right || alignment == .centerBoth {
                        p.clips[i].setKey(AnimProp.x.rawValue, tx - 0.5, at: tNow)
                    }
                    if p.clips[i].hasTrack(AnimProp.y.rawValue),
                       alignment == .top || alignment == .centerV || alignment == .bottom || alignment == .centerBoth {
                        p.clips[i].setKey(AnimProp.y.rawValue, ty - 0.5, at: tNow)
                    }
                } else if p.clips[i].isTransformable {
                    var tf = p.clips[i].transform ?? ClipTransform()
                    let effScale = p.clips[i].animValue(AnimProp.scale.rawValue, base: tf.scale, at: tNow)
                    let (hw, hh) = self.visualHalfSize(of: p.clips[i], in: p, scale: effScale)
                    var newX = tf.x
                    var newY = tf.y
                    var changedX = false
                    var changedY = false
                    switch alignment {
                    case .left:
                        newX = tf.clampedAxis(-limit + hw); changedX = true
                    case .centerH:
                        newX = 0; changedX = true
                    case .right:
                        newX = tf.clampedAxis(limit - hw); changedX = true
                    case .top:
                        newY = tf.clampedAxis(-limit + hh); changedY = true
                    case .centerV:
                        newY = 0; changedY = true
                    case .bottom:
                        newY = tf.clampedAxis(limit - hh); changedY = true
                    case .centerBoth:
                        newX = 0; newY = 0; changedX = true; changedY = true
                    }
                    tf.x = newX
                    tf.y = newY
                    p.clips[i].transform = tf.isIdentity ? nil : tf
                    if changedX, p.clips[i].hasTrack(AnimProp.x.rawValue) {
                        p.clips[i].setKey(AnimProp.x.rawValue, newX, at: tNow)
                    }
                    if changedY, p.clips[i].hasTrack(AnimProp.y.rawValue) {
                        p.clips[i].setKey(AnimProp.y.rawValue, newY, at: tNow)
                    }
                }
            }
        }
    }

    /// Distribuye uniformemente los centros de 3 o más clips seleccionados en horizontal o vertical.
    func distributeClips(_ ids: [UUID], _ axis: ClipDistribution) {
        let idSet = Set(ids)
        let tNow = playhead
        let eligible = project.clips.filter { idSet.contains($0.id) && ($0.kind == .text || $0.isTransformable) }
        guard eligible.count >= 3 else { return }

        func currentCoord(_ c: Clip) -> Double {
            if c.kind == .text {
                return axis == .horizontal ? (c.text.x - 0.5) : (c.text.y - 0.5)
            }
            let tf = c.transform ?? ClipTransform()
            return axis == .horizontal
                ? c.animValue(AnimProp.x.rawValue, base: tf.x, at: tNow)
                : c.animValue(AnimProp.y.rawValue, base: tf.y, at: tNow)
        }

        let sorted = eligible.sorted { currentCoord($0) < currentCoord($1) }
        guard let first = sorted.first, let last = sorted.last else { return }
        let lo = currentCoord(first)
        let hi = currentCoord(last)
        let span = hi - lo
        let steps = Double(sorted.count - 1)
        var targets: [UUID: Double] = [:]
        for (idx, clip) in sorted.enumerated() {
            targets[clip.id] = lo + span * (Double(idx) / steps)
        }

        mutate { p in
            for i in p.clips.indices {
                guard let val = targets[p.clips[i].id] else { continue }
                if p.clips[i].kind == .text {
                    if axis == .horizontal {
                        p.clips[i].text.x = min(max(0.5 + val, 0), 1)
                        if p.clips[i].hasTrack(AnimProp.x.rawValue) { p.clips[i].setKey(AnimProp.x.rawValue, val, at: tNow) }
                    } else {
                        p.clips[i].text.y = min(max(0.5 + val, 0), 1)
                        if p.clips[i].hasTrack(AnimProp.y.rawValue) { p.clips[i].setKey(AnimProp.y.rawValue, val, at: tNow) }
                    }
                } else if p.clips[i].isTransformable {
                    var tf = p.clips[i].transform ?? ClipTransform()
                    let clamped = tf.clampedAxis(val)
                    if axis == .horizontal {
                        tf.x = clamped
                        if p.clips[i].hasTrack(AnimProp.x.rawValue) { p.clips[i].setKey(AnimProp.x.rawValue, clamped, at: tNow) }
                    } else {
                        tf.y = clamped
                        if p.clips[i].hasTrack(AnimProp.y.rawValue) { p.clips[i].setKey(AnimProp.y.rawValue, clamped, at: tNow) }
                    }
                    p.clips[i].transform = tf.isIdentity ? nil : tf
                }
            }
        }
    }

    /// Atajo para alinear la selección actual desde menús o barra de herramientas.
    func alignSelected(_ alignment: ClipAlignment) {
        alignClips(Array(selection), alignment)
    }

    var canAlignSelection: Bool {
        project.clips.contains { selection.contains($0.id) && ($0.kind == .text || $0.isTransformable) }
    }

    var canDistributeSelection: Bool {
        project.clips.filter { selection.contains($0.id) && ($0.kind == .text || $0.isTransformable) }.count >= 3
    }

    // MARK: - After Effects-style Camera & Light Layers (MOGA)

    /// Crea una capa de Cámara 3D animable en la pista de video superior disponible (como Layer › New › Camera en After Effects).
    @discardableResult
    func addCameraLayer(preset: Camera3DData.LensPreset = .mm50) -> UUID {
        let start = max(0, playhead)
        let dur = max(5.0, project.duration > start + 0.5 ? project.duration - start : 8.0)
        var createdID = UUID()
        mutate { p in
            let trackID = Self.freeVideoTrackID(in: &p, start: start, duration: dur)
            var cam = Camera3DData()
            cam.enabled = true
            cam.fov = preset.fov
            var clip = Clip(trackID: trackID, kind: .camera, start: start, duration: dur)
            clip.camera3D = cam
            createdID = clip.id
            p.clips.append(clip)
        }
        selection = [createdID]
        return createdID
    }

    /// Crea una capa de Luz 3D animable en la pista de video superior disponible (como Layer › New › Light en After Effects).
    @discardableResult
    func addLightLayer(kind: Light3DData.LightKind = .point) -> UUID {
        let start = max(0, playhead)
        let dur = max(5.0, project.duration > start + 0.5 ? project.duration - start : 8.0)
        var createdID = UUID()
        mutate { p in
            let trackID = Self.freeVideoTrackID(in: &p, start: start, duration: dur)
            var luz = Light3DData()
            luz.enabled = true
            luz.kind = kind
            luz.color = .white
            if kind == .spot {
                luz.coneAngle = 55
                luz.targetX = 0; luz.targetY = 0; luz.targetZ = 0
            }
            var clip = Clip(trackID: trackID, kind: .light, start: start, duration: dur)
            clip.light3D = luz
            createdID = clip.id
            p.clips.append(clip)
        }
        selection = [createdID]
        return createdID
    }

    /// Crea un Objeto Nulo 3D (Layer › New › Null Object en After Effects): capa invisible en 3D para emparentar Cámaras, Luces o capas.
    @discardableResult
    func addNullObject3D() -> UUID {
        let start = max(0, playhead)
        let dur = max(5.0, project.duration > start + 0.5 ? project.duration - start : 8.0)
        var createdID = UUID()
        mutate { p in
            let trackID = Self.freeVideoTrackID(in: &p, start: start, duration: dur)
            var clip = Clip(trackID: trackID, kind: .solid, start: start, duration: dur)
            clip.color = RGBA(r: 0, g: 0, b: 0, a: 0)
            clip.layer3D = Layer3D(is3D: true)
            createdID = clip.id
            p.clips.append(clip)
        }
        selection = [createdID]
        return createdID
    }

    /// Busca una pista de video libre en `[start, start+duration]` desde arriba hacia abajo, o crea una nueva pista arriba.
    static func freeVideoTrackID(in p: inout Project, start: Double, duration: Double) -> UUID {
        let end = start + duration
        for track in p.videoTracks.reversed() where !track.locked {
            let collides = p.clips.contains { $0.trackID == track.id && $0.start < end - 1e-4 && $0.end > start + 1e-4 }
            if !collides { return track.id }
        }
        return p.addTrack(.video)
    }

    /// Refresca el fotograma actual del visor 3D unificado sin reconstruir toda la composición.
    func refresh3DViewport() {
        guard !isPlaying else { return }
        if !engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.seek(to: playhead, fast: true)
        }
    }

    func orbit3DViewport(dx: Double, dy: Double, pan: Bool = false, dolly: Bool = false) {
        if dolly {
            Viewport3DState.shared.dolly(delta: -dy * 1.4)
        } else if pan {
            Viewport3DState.shared.pan(dx: dx, dy: dy)
        } else {
            Viewport3DState.shared.orbit(dx: dx, dy: dy)
        }
        refresh3DViewport()
    }

    func reset3DViewport() {
        Viewport3DState.shared.resetOrbit()
        refresh3DViewport()
    }
}
