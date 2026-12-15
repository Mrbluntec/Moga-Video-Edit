import Foundation
import CoreGraphics

/// MOGA: lo que hace el Inspector, el visor y MCP con el seguimiento de un punto.
extension EditorModel {
    /// Pone o cambia el objetivo de seguimiento de un video (el ancla es el cabezal). `final` confirma el cambio.
    func setTrackTarget(_ id: UUID, final: Bool = true, anchorAtPlayhead: Bool = false, _ change: (inout TrackData) -> Void) {
        let head = playhead
        let body: (inout Project) -> Void = { p in
            guard let i = p.index(of: id) else { return }
            var t = p.clips[i].track ?? TrackData()
            let before = t
            change(&t)
            if anchorAtPlayhead || p.clips[i].track == nil { t.anchor = min(max(head - p.clips[i].start, 0), p.clips[i].duration) }
            // Cambiar el sitio o el tamaño del objetivo invalida lo seguido.
            if t.x != before.x || t.y != before.y || t.size != before.size || t.anchor != before.anchor { t.samples = []; t.lostAt = nil }
            p.clips[i].track = t
        }
        if final { mutate(body) } else { live(autoCommit: false, body) }
    }

    func removeTracking(_ id: UUID) {
        mutate { p in if let i = p.index(of: id) { p.clips[i].track = nil } }
    }

    /// Sigue el objetivo del clip y guarda lo que se movió. Devuelve un aviso, o nil si no hay nada que decir.
    func runTrack(_ id: UUID, progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> String {
        guard let c = project.clip(id), c.kind == .video, let asset = project.asset(c.assetID), let target = c.track else {
            return "Pick a video clip with a target first."
        }
        if c.playsBackwards || c.isFreeze { return "Tracking doesn't work on a reversed or frozen clip." }
        let step = 1 / min(max(asset.fps, 10), 30)
        let n = max(Int((c.duration / step).rounded(.up)), 1)
        let times = (0...n).map { i -> (local: Double, source: Double) in
            let l = min(Double(i) * step, c.duration)
            return (l, c.sourceTime(at: c.start + l))
        }
        let anchor = min(max(Int((target.anchor / step).rounded()), 0), n)
        let tf = c.transform?.at(target.anchor) ?? ClipTransform()
        do {
            let out = try await PointTracker.run(url: asset.url, times: times, anchor: anchor, target: target,
                                                 canvas: CGSize(width: project.width, height: project.height),
                                                 scale: tf.scale, offset: CGPoint(x: tf.x, y: tf.y), progress: progress)
            guard out.samples.count >= 2 else { return "The target is outside the picture, or it was lost at once." }
            mutate { p in
                guard let i = p.index(of: id), var t = p.clips[i].track else { return }
                t.samples = out.samples
                t.lostAt = out.lostAt
                // Un seguimiento de un punto no trae giro ni escala: el planar se mide aparte.
                t.planar = false
                p.clips[i].track = t
            }
            let span = (out.samples.last?.t ?? 0) - (out.samples.first?.t ?? 0)
            if let lost = out.lostAt { return String(format: "Tracked %.1f s; lost the target at %.1f s.", span, lost) }
            return String(format: "Tracked %.1f s.", span)
        } catch {
            return error.localizedDescription
        }
    }

    /// MOGA: seguimiento planar. Registra cada cuadro contra el primero con la homografía de Vision y saca el giro,
    /// la escala y el desplazamiento del contenido. No hace falta objetivo: mira el cuadro entero.
    func runPlanarTrack(_ id: UUID, progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> String {
        guard let c = project.clip(id), c.kind == .video, let asset = project.asset(c.assetID) else {
            return "Pick a video clip first."
        }
        if c.playsBackwards || c.isFreeze { return "Tracking doesn't work on a reversed or frozen clip." }
        let step = 1 / min(max(asset.fps, 10), 30)
        let n = max(Int((c.duration / step).rounded(.up)), 1)
        let times = (0...n).map { i -> (local: Double, source: Double) in
            let l = min(Double(i) * step, c.duration)
            return (l, c.sourceTime(at: c.start + l))
        }
        // El ancla es el primer cuadro del clip: es la posición de reposo de la cámara.
        let tf = c.transform?.at(0) ?? ClipTransform()
        do {
            let out = try await PlanarTracker.run(url: asset.url, times: times, anchor: 0,
                                                 canvas: CGSize(width: project.width, height: project.height),
                                                 scale: tf.scale, progress: progress)
            guard out.samples.count >= 2 else { return "The clip couldn't be analysed." }
            mutate { p in
                guard let i = p.index(of: id) else { return }
                var t = p.clips[i].track ?? TrackData()
                t.samples = out.samples.map {
                    TrackData.Sample(t: $0.t, dx: $0.dx, dy: $0.dy, rot: $0.rot, scl: $0.scale)
                }
                t.lostAt = out.lostAt
                t.cuts = out.cuts
                t.planar = true
                t.anchor = 0
                p.clips[i].track = t
            }
            let span = (out.samples.last?.t ?? 0) - (out.samples.first?.t ?? 0)
            let cuts = out.cuts.count
            if let lost = out.lostAt { return String(format: "Analysed %.1f s; lost the picture at %.1f s.", span, lost) }
            if cuts > 0 {
                return String(format: "Analysed %.1f s of camera motion; %d cut\(cuts == 1 ? "" : "s") found.", span, cuts)
            }
            return String(format: "Analysed %.1f s of camera motion.", span)
        } catch {
            return error.localizedDescription
        }
    }

    /// Escribe claves de Position: `stabilize` cancela el movimiento en el propio clip; si no, lo copia en `targets`.
    /// Con un seguimiento planar se escriben además las claves de giro y de escala.
    @discardableResult
    func applyTrack(from id: UUID, to targets: [UUID], stabilize: Bool) -> String {
        guard let src = project.clip(id), let t = src.track, t.isTracked else { return "Track the clip first." }
        let ids = stabilize ? [id] : targets.filter { $0 != id }
        guard !ids.isEmpty else { return "Pick a clip to attach." }
        var done = 0
        mutate { p in
            for tid in ids {
                guard let i = p.index(of: tid), p.clips[i].kind != .audio else { continue }
                let c = p.clips[i]
                let keys = t.keys(sign: stabilize ? -1 : 1, sourceStart: src.start, clipStart: c.start, length: c.duration)
                guard keys.count >= 2 else { continue }
                let baseX = c.kind == .text ? 0 : (c.transform?.x ?? 0)
                let baseY = c.kind == .text ? 0 : (c.transform?.y ?? 0)
                let baseScale = c.transform?.scale ?? 1
                p.clips[i].clearTrack("x")
                p.clips[i].clearTrack("y")
                for k in keys {
                    p.clips[i].setKey("x", baseX + k.dx, at: c.start + k.t, ease: .linear)
                    p.clips[i].setKey("y", baseY + k.dy, at: c.start + k.t, ease: .linear)
                }
                if t.planar {
                    // El giro va en su propia pista; la escala multiplica la del clip, porque la clave la reemplaza.
                    p.clips[i].clearTrack("rotation")
                    p.clips[i].clearTrack("scale")
                    for k in keys {
                        p.clips[i].setKey("rotation", k.rot, at: c.start + k.t, ease: .linear)
                        p.clips[i].setKey("scale", baseScale * (stabilize ? 1 / max(k.scl, 0.01) : k.scl),
                                         at: c.start + k.t, ease: .linear)
                    }
                }
                done += 1
            }
        }
        if done == 0 { return "Nothing to key: the clips don't overlap the tracked stretch." }
        let what = t.planar ? "Position, rotation and scale keys" : "Position keys"
        return stabilize ? "Stabilized: \(what) cancel the motion." : "Attached to \(done) clip\(done == 1 ? "" : "s"): \(what) follow the target."
    }
}
