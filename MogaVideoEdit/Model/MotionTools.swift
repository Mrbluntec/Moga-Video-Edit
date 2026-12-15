import Foundation

/// Deathcore Motion Tools, ported: pure edits over a `Project`'s clips (sequence layers, bulk key operations, depth).
/// No UI and no EditorModel here; the MCP tools call them inside `EditorModel.mutate`, so each is one undo step.
enum MotionTools {
    enum SequenceAction: String, CaseIterable { case down, up, random, chain }
    enum KeyAction: String, CaseIterable {
        case linear, hold, ease, ease_in, ease_out, back, elastic, bounce, snap, clone, clone_reverse, bezier, cycle, pingpong, offset, `continue`
    }
    enum DepthAction: String, CaseIterable { case distribute, toggle_3d, reset_rotation }

    /// Cap on how many keys one repeat may write into a single property.
    static let keyLimit = 600

    /// Sorted by time, one key per instant (the later one wins).
    static func normalized(_ keys: [Keyframe]) -> [Keyframe] {
        var out: [Keyframe] = []
        for k in keys.sorted(by: { $0.t < $1.t }) {
            if let last = out.last, abs(last.t - k.t) < KeyTrack.sameTime { out[out.count - 1] = k } else { out.append(k) }
        }
        return out
    }

    /// Selected clips, top layer first (higher track number is above), then by start.
    static func layerOrder(_ ids: [UUID], in p: Project) -> [Clip] {
        func rank(_ c: Clip) -> Int {
            if let i = p.trackIndex(c.trackID, kind: .video) { return i }
            if let i = p.trackIndex(c.trackID, kind: .audio) { return -1 - i }
            return -1000
        }
        return ids.compactMap { p.clip($0) }.sorted { rank($0) != rank($1) ? rank($0) > rank($1) : $0.start < $1.start }
    }

    /// Spreads layers in time. Groups of `step` layers start `offsetFrames` apart; `chain` starts each one where the
    /// previous ends. Returns false (and changes nothing) if a moved clip would land on another clip of its track.
    @discardableResult
    static func sequence(_ ids: [UUID], action: SequenceAction, offsetFrames: Int, step: Int, in p: inout Project, seed: UInt64 = 7) -> Bool {
        var order = layerOrder(ids, in: p)
        guard order.count > 1 else { return true }
        switch action {
        case .down, .chain: break
        case .up: order.reverse()
        case .random:
            var g = SeededGenerator(seed: seed)
            order.shuffle(using: &g)
        }
        let base = order.map(\.start).min() ?? 0
        let gap = Double(offsetFrames) / max(p.fps, 1)
        let per = max(step, 1)
        var starts: [UUID: Double] = [:]
        var cursor = base
        for (i, c) in order.enumerated() {
            if action == .chain { starts[c.id] = cursor; cursor += c.duration + gap }
            else { starts[c.id] = base + Double(i / per) * gap }
        }
        var trial = p
        for i in trial.clips.indices { if let s = starts[trial.clips[i].id] { trial.clips[i].start = max(0, s) } }
        for c in trial.clips where starts[c.id] != nil {
            for o in trial.clips where o.id != c.id && o.trackID == c.trackID && o.start < c.end - 1e-6 && c.start < o.end - 1e-6 { return false }
        }
        p = trial
        return true
    }

    /// One operation over every key of the given clips. `at` is timeline seconds (clone / clone_reverse).
    static func keys(_ ids: [UUID], action: KeyAction, influenceIn: Double?, influenceOut: Double?, at: Double?, fps: Double, in p: inout Project) -> Int {
        var touched = 0
        for i in p.clips.indices where ids.contains(p.clips[i].id) {
            guard var anim = p.clips[i].anim else { continue }
            let clip = p.clips[i]
            for key in anim.tracks.keys.sorted() {
                guard let tr = anim.tracks[key], !tr.isEmpty else { continue }
                var ks = tr.keys
                switch action {
                case .linear, .hold, .ease, .ease_in, .ease_out, .back, .elastic, .bounce, .bezier:
                    let e: KeyEase = switch action {
                    case .linear: .linear
                    case .hold: .hold
                    case .ease: .easeInOut
                    case .ease_in: .easeIn
                    case .ease_out: .easeOut
                    case .back: .back
                    case .elastic: .elastic
                    case .bounce: .bounce
                    default: .bezier
                    }
                    for j in ks.indices {
                        ks[j].ease = e
                        if action == .bezier {
                            if let v = influenceOut { ks[j].outInf = min(max(v, 1), 100) }
                            if let v = influenceIn { ks[j].inInf = min(max(v, 1), 100) }
                        }
                    }
                case .snap:
                    let f = max(fps, 1)
                    for j in ks.indices { ks[j].t = (ks[j].t * f).rounded() / f }
                case .clone, .clone_reverse:
                    guard let first = ks.first, let last = ks.last, last.t > first.t else { continue }
                    let origin = (at ?? clip.start) - clip.start
                    let reverse = action == .clone_reverse
                    var added: [Keyframe] = []
                    for k in ks {
                        var n = k
                        n.t = origin + (reverse ? last.t - k.t : k.t - first.t)
                        guard n.t >= 0, n.t <= clip.duration + 1e-9 else { continue }
                        added.append(n)
                    }
                    ks = ks.filter { k in !added.contains { abs($0.t - k.t) < KeyTrack.sameTime } } + added
                case .cycle, .pingpong, .offset:
                    guard let first = ks.first, let last = ks.last, last.t - first.t > 1e-6 else { continue }
                    let period = last.t - first.t, delta = last.v - first.v
                    var out = ks
                    var n = 1
                    while last.t + Double(n) * period - period < clip.duration, out.count < keyLimit {
                        let origin = last.t + Double(n - 1) * period
                        for k in ks {
                            var c = k
                            let mirrored = action == .pingpong && n % 2 == 1
                            c.t = origin + (mirrored ? last.t - k.t : k.t - first.t)
                            if action == .offset { c.v += Double(n) * delta }
                            out.append(c)
                        }
                        n += 1
                    }
                    ks = out.filter { $0.t <= clip.duration + 1e-9 }
                case .continue:
                    guard ks.count >= 2 else { continue }
                    let a = ks[ks.count - 2], b = ks[ks.count - 1]
                    guard b.t > a.t, clip.duration > b.t + 1e-6 else { continue }
                    let slope = (b.v - a.v) / (b.t - a.t)
                    ks[ks.count - 1].ease = .linear
                    ks.append(Keyframe(t: clip.duration, v: b.v + slope * (clip.duration - b.t), ease: .linear))
                }
                anim.tracks[key] = KeyTrack(keys: normalized(ks))
                touched += 1
            }
            p.clips[i].anim = anim
        }
        return touched
    }

    /// Why a clip can't have its anchor moved without the picture jumping, or nil when it can.
    static func anchorBlocker(_ c: Clip) -> String? {
        guard c.isTransformable else { return "has no picture to pivot" }
        if let t = c.transform, t.zoom != nil || t.xMove != nil || t.yMove != nil { return "has an animated zoom or X/Y move: remove it first" }
        if let a = c.anim, [AnimProp.x, .y, .scale, .rotation].contains(where: { a.track($0.rawValue) != nil }) {
            return "has keyframes on position, scale or rotation: the pivot can't be moved without the picture jumping"
        }
        return nil
    }

    /// Moves the pivot to (`x`, `y`) in layer units (-1 left/top edge, 0 centre, 1 right/bottom edge) and shifts the
    /// position by the difference, so the picture doesn't move. Positions are fractions of the frame, y down.
    static func anchor(_ ids: [UUID], x: Double, y: Double, canvas: CGSize, in p: inout Project) {
        for i in p.clips.indices where ids.contains(p.clips[i].id) && anchorBlocker(p.clips[i]) == nil {
            var t = p.clips[i].transform ?? ClipTransform()
            let w = Double(canvas.width), h = Double(canvas.height)
            let a0 = (t.pivotX * w, t.pivotY * h)
            let a1 = (x * 0.5 * w, y * 0.5 * h)
            let d = (a1.0 - a0.0, a1.1 - a0.1)
            let l = p.clips[i].layer3D
            let th = (l?.is3D == true ? l?.rotZ ?? 0 : 0) * Double.pi / 180
            let s = t.scale
            // centre = position + a - s R a  ->  keep it: position -= (I - sR) * d
            let rx = s * (cos(th) * d.0 - sin(th) * d.1), ry = s * (sin(th) * d.0 + cos(th) * d.1)
            t.x -= (d.0 - rx) / w
            t.y -= (d.1 - ry) / h
            t.anchorX = abs(x) < 1e-9 ? nil : x * 0.5
            t.anchorY = abs(y) < 1e-9 ? nil : y * 0.5
            p.clips[i].transform = t.isIdentity ? nil : t
        }
    }

    /// Depth: distribute along Z by layer order (top = 0, each next one `step` further back), toggle 3D, or zero rotation.
    static func depth(_ ids: [UUID], action: DepthAction, step: Double, in p: inout Project) {
        let order = layerOrder(ids, in: p).filter { $0.kind != .audio }
        for (n, c) in order.enumerated() {
            guard let i = p.clips.firstIndex(where: { $0.id == c.id }) else { continue }
            var l = p.clips[i].layer3D ?? Layer3D()
            switch action {
            case .distribute: l.is3D = true; l.posZ = Double(n) * step
            case .toggle_3d: l.is3D.toggle()
            case .reset_rotation: l.rotX = 0; l.rotY = 0; l.rotZ = 0
            }
            p.clips[i].layer3D = l
        }
    }
}

/// Deterministic shuffling for `random`, so the result can be repeated.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
