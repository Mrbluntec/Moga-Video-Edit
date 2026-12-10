import AppKit
import AVFoundation
/// MOGA: AI Color Match. Looks at a frame of the clip and a frame of a reference (another clip, a library
/// item or a picture) and finds the Color settings that make the first look like the second: exposure,
/// contrast, saturation, temperature, tint and the shadows / midtones / highlights wheels.
///
/// It runs on the machine, with no network: the grade is solved against the app's own colour maths
/// (`GradeBaker.stepper`), so what is measured is exactly what the viewer and the export will show.
@MainActor
enum ColorMatch {
    typealias RGB = (Double, Double, Double)

    // MARK: What is measured

    /// A frame reduced to the few numbers that say how it looks.
    struct Features {
        /// Luma at the 5th, 50th and 95th percentile (the darks, the middle, the brights).
        var p5 = 0.0, p50 = 0.5, p95 = 1.0
        /// How far colours sit from grey, on average.
        var chroma = 0.0
        /// Average colour cast over the whole frame: (r−luma, g−luma, b−luma).
        var cast: RGB = (0, 0, 0)
        /// The same for the shadows, midtones and highlights (weighted as the grade weighs them), and how strongly
        /// a wheel offset moves each (the mean of its weight, squared over its mean).
        var bandCast: [RGB] = [(0, 0, 0), (0, 0, 0), (0, 0, 0)]
        var bandGain: [Double] = [0.5, 0.5, 0.5]
    }

    static func luma(_ c: RGB) -> Double { 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2 }
    private static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func clamp01(_ c: RGB) -> RGB { (clamp01(c.0), clamp01(c.1), clamp01(c.2)) }

    static func features(of px: [RGB]) -> Features {
        var f = Features()
        guard !px.isEmpty else { return f }
        let ls = px.map { luma($0) }.sorted()
        func pct(_ q: Double) -> Double { ls[min(ls.count - 1, max(0, Int((Double(ls.count - 1) * q).rounded())))] }
        f.p5 = pct(0.05); f.p50 = pct(0.5); f.p95 = pct(0.95)
        var chroma = 0.0
        var cast: RGB = (0, 0, 0)
        var bandSum = [RGB](repeating: (0, 0, 0), count: 3)
        var w1 = [Double](repeating: 0, count: 3), w2 = [Double](repeating: 0, count: 3)
        for c in px {
            let l = luma(c)
            let d: RGB = (c.0 - l, c.1 - l, c.2 - l)
            chroma += (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()
            cast = (cast.0 + d.0, cast.1 + d.1, cast.2 + d.2)
            let lc = clamp01(l)
            let w = [1 - lc, 4 * lc * (1 - lc), lc]
            for k in 0..<3 {
                bandSum[k] = (bandSum[k].0 + d.0 * w[k], bandSum[k].1 + d.1 * w[k], bandSum[k].2 + d.2 * w[k])
                w1[k] += w[k]; w2[k] += w[k] * w[k]
            }
        }
        let n = Double(px.count)
        f.chroma = chroma / n
        f.cast = (cast.0 / n, cast.1 / n, cast.2 / n)
        for k in 0..<3 where w1[k] > 1e-6 {
            f.bandCast[k] = (bandSum[k].0 / w1[k], bandSum[k].1 / w1[k], bandSum[k].2 / w1[k])
            f.bandGain[k] = max(0.15, w2[k] / w1[k])
        }
        return f
    }

    /// How far apart two frames look: 0 is the same. Not a unit, only a way to tell better from worse.
    static func distance(_ a: Features, _ b: Features) -> Double {
        var d = 2 * abs(a.p50 - b.p50) + abs((a.p95 - a.p5) - (b.p95 - b.p5)) + 0.5 * (abs(a.p5 - b.p5) + abs(a.p95 - b.p95))
        d += 3 * abs(a.chroma - b.chroma)
        d += 4 * (abs(a.cast.0 - b.cast.0) + abs(a.cast.1 - b.cast.1) + abs(a.cast.2 - b.cast.2))
        for k in 0..<3 {
            d += 1.5 * (abs(a.bandCast[k].0 - b.bandCast[k].0) + abs(a.bandCast[k].1 - b.bandCast[k].1) + abs(a.bandCast[k].2 - b.bandCast[k].2))
        }
        return d
    }

    // MARK: Solving

    struct Result {
        var grade: ColorGrade
        /// How far the clip's frame was from the reference before, and how far the solved grade leaves it (see `distance`).
        var before: Double
        var after: Double
    }

    /// A wheel position that adds this RGB offset (its grey part is dropped: a wheel only moves colour).
    static func wheel(for o: RGB) -> WheelPoint {
        let m = (o.0 + o.1 + o.2) / 3
        let r = o.0 - m, g = o.1 - m, b = o.2 - m
        var x = r / 0.22, y = ((g - b) / 3.0.squareRoot()) / 0.22
        let len = (x * x + y * y).squareRoot()
        if len > 1 { x /= len; y /= len }
        return WheelPoint(x: (x * 1000).rounded() / 1000, y: (y * 1000).rounded() / 1000)
    }

    /// The Color settings that bring `source` (RGB samples of the clip's frame, before its own adjustments) to look like
    /// `reference`. The clip's look stays; its adjustments and wheels are replaced. `strength` 0...1 moves only that
    /// share of the way.
    static func solve(source: [RGB], reference: [RGB], keeping base: ColorGrade?, strength: Double = 1) -> Result {
        var start = ColorGrade()
        start.look = base?.look
        start.lookIntensity = base?.lookIntensity ?? 1
        let target = features(of: reference)
        var exposure = 0.0, contrast = 0.0, saturation = 0.0, temperature = 0.0, tint = 0.0
        var off: [RGB] = [(0, 0, 0), (0, 0, 0), (0, 0, 0)]

        func make() -> ColorGrade {
            var g = start
            g.exposure = exposure; g.contrast = contrast; g.saturation = saturation
            g.temperature = temperature; g.tint = tint
            g.shadows = wheel(for: off[0]); g.midtones = wheel(for: off[1]); g.highlights = wheel(for: off[2])
            return g
        }
        func measure(_ g: ColorGrade) -> Features {
            let step = GradeBaker.stepper(for: g)
            return features(of: source.map { clamp01(step($0)) })
        }

        var best = (grade: make(), score: Double.infinity)
        var first = Double.infinity
        let damp = 0.8
        for _ in 0..<10 {
            let g = make()
            let f = measure(g)
            let score = distance(f, target)
            if first == .infinity { first = score }
            if score < best.score { best = (g, score) }
            if score < 0.004 { break }
            // Brightness: the medians meet.
            exposure = min(2, max(-2, exposure + damp * log2(max(target.p50, 0.02) / max(f.p50, 0.02))))
            // Contrast: the spread between darks and brights meets.
            let ratio = (target.p95 - target.p5) / max(f.p95 - f.p5, 0.05)
            let k = (1 + contrast / 50 * 0.6) * (1 + (ratio - 1) * damp)
            contrast = min(50, max(-50, (k - 1) / 0.6 * 50))
            // Saturation: the average distance from grey meets.
            let rs = target.chroma / max(f.chroma, 0.005)
            let s = (1 + saturation / 100) * (1 + (rs - 1) * damp)
            saturation = min(100, max(-100, (s - 1) * 100))
            // Whole-frame colour cast: temperature (red against blue) and tint (green against magenta).
            let dc: RGB = (target.cast.0 - f.cast.0, target.cast.1 - f.cast.1, target.cast.2 - f.cast.2)
            let t = (dc.0 - dc.2) / 2 * damp
            temperature = min(50, max(-50, temperature + t / 0.12 * 50))
            let ti = -dc.1 / 0.2848 * damp
            tint = min(50, max(-50, tint + ti / 0.1 * 50))
            // What is left of the cast in each tonal range goes to its wheel.
            for b in 0..<3 {
                let db: RGB = (target.bandCast[b].0 - f.bandCast[b].0 - dc.0,
                               target.bandCast[b].1 - f.bandCast[b].1 - dc.1,
                               target.bandCast[b].2 - f.bandCast[b].2 - dc.2)
                let m = (db.0 + db.1 + db.2) / 3
                let step = damp / f.bandGain[b]
                off[b] = (off[b].0 + (db.0 - m) * step, off[b].1 + (db.1 - m) * step, off[b].2 + (db.2 - m) * step)
                // Not past what a wheel can hold.
                let mag = max(abs(off[b].0), abs(off[b].1), abs(off[b].2))
                if mag > 0.22 { let k = 0.22 / mag; off[b] = (off[b].0 * k, off[b].1 * k, off[b].2 * k) }
            }
        }
        var grade = best.grade
        let share = min(1, max(0, strength))
        if share < 1 {
            grade.exposure *= share; grade.contrast *= share; grade.saturation *= share
            grade.temperature *= share; grade.tint *= share
            for kp in [\ColorGrade.shadows, \ColorGrade.midtones, \ColorGrade.highlights] {
                grade[keyPath: kp] = WheelPoint(x: grade[keyPath: kp].x * share, y: grade[keyPath: kp].y * share)
            }
        }
        grade.exposure = (grade.exposure * 100).rounded() / 100
        grade.contrast = grade.contrast.rounded(); grade.saturation = grade.saturation.rounded()
        grade.temperature = (grade.temperature * 10).rounded() / 10; grade.tint = (grade.tint * 10).rounded() / 10
        grade.off = false
        let after = distance(measure(grade), target)
        return Result(grade: grade, before: first.isFinite ? first : 0, after: after)
    }

    // MARK: Full match (tone curves baked into a look)

    /// How each of red, green and blue should be remapped so the clip's histogram becomes the reference's: 65 points
    /// per channel across 0...1, smoothed and kept rising. This is what carries a match across very different light
    /// (a deep blue dusk sky against a hazy daytime one), which the few sliders of `solve` cannot.
    static func curves(source: [RGB], reference: [RGB]) -> [[Double]] {
        let n = 64
        func channel(_ px: [RGB], _ k: Int) -> [Double] { px.map { k == 0 ? $0.0 : k == 1 ? $0.1 : $0.2 }.sorted() }
        return (0..<3).map { k in
            let ss = channel(source, k), rs = channel(reference, k)
            guard !ss.isEmpty, !rs.isEmpty else { return (0...n).map { Double($0) / Double(n) } }
            func quantile(_ t: Double) -> Double {
                let x = min(1, max(0, t)) * Double(rs.count - 1)
                let i = Int(x), f = x - Double(i)
                return i + 1 < rs.count ? rs[i] * (1 - f) + rs[i + 1] * f : rs[i]
            }
            var c = (0...n).map { i -> Double in
                let v = Double(i) / Double(n)
                var lo = 0, hi = ss.count
                while lo < hi { let m = (lo + hi) / 2; if ss[m] < v { lo = m + 1 } else { hi = m } }
                return quantile(Double(lo) / Double(ss.count))
            }
            for _ in 0..<3 {
                let prev = c
                for i in 0...n { c[i] = (prev[max(0, i - 1)] + 2 * prev[i] + prev[min(n, i + 1)]) / 4 }
            }
            for i in 1...n { c[i] = max(c[i], c[i - 1]) }
            return c
        }
    }

    private static func through(_ curve: [Double], _ v: Double) -> Double {
        let n = curve.count - 1
        let x = min(1, max(0, v)) * Double(n)
        let i = min(n - 1, Int(x)), f = x - Double(i)
        return curve[i] * (1 - f) + curve[i + 1] * f
    }

    /// A colour through the curves, `strength` of the way.
    static func apply(_ curves: [[Double]], _ c: RGB, strength: Double) -> RGB {
        let o: RGB = (through(curves[0], c.0), through(curves[1], c.1), through(curves[2], c.2))
        return (c.0 + (o.0 - c.0) * strength, c.1 + (o.1 - c.1) * strength, c.2 + (o.2 - c.2) * strength)
    }

    /// The .cube file (33³) that does `step` and then the curves, `strength` of the way.
    static func cubeText(curves: [[Double]], strength: Double, after step: (RGB) -> RGB) -> String {
        let n = 33
        var out = "TITLE \"MogaVideoEdit AI Color Match\"\nLUT_3D_SIZE \(n)\n"
        out.reserveCapacity(n * n * n * 24)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = clamp01(step((Double(r) / Double(n - 1), Double(g) / Double(n - 1), Double(b) / Double(n - 1))))
            let o = clamp01(apply(curves, c, strength: strength))
            out += String(format: "%.5f %.5f %.5f\n", o.0, o.1, o.2)
        } } }
        return out
    }

    /// Where baked matches are kept (a project that uses one needs the file).
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MogaVideoEdit/ColorMatch", isDirectory: true)
    }

    /// Solves the full match: the clip's colours remapped to the reference's, written as a look. The clip keeps what its
    /// own look did (it is inside the file); its adjustments are replaced.
    static func solveFull(source: [RGB], reference: [RGB], keeping base: ColorGrade?, strength: Double) throws -> Result {
        var lookOnly = ColorGrade()
        lookOnly.look = base?.look
        lookOnly.lookIntensity = base?.lookIntensity ?? 1
        let step = GradeBaker.stepper(for: lookOnly)
        let seen = source.map { clamp01(step($0)) }
        let target = features(of: reference)
        let cs = curves(source: seen, reference: reference)
        let share = min(1, max(0, strength))
        let after = distance(features(of: seen.map { clamp01(apply(cs, $0, strength: share)) }), target)
        let before = distance(features(of: seen), target)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("match-\(UUID().uuidString.prefix(8)).cube")
        try cubeText(curves: cs, strength: share, after: step).write(to: file, atomically: true, encoding: .utf8)
        guard GradeBaker.cubeFile(file.path) != nil else { throw ColorMatchError("Couldn't build the color table.") }
        var grade = ColorGrade()
        grade.look = file.path
        grade.lookIntensity = 1
        return Result(grade: grade, before: before, after: after)
    }

    // MARK: Frames

    /// Where a frame of this picture comes from.
    enum Reference {
        /// A clip on the timeline, as it looks now (its own grade included), at a timeline time (default: its middle).
        case clip(UUID, at: Double?)
        /// A library item, at a time in the file (default: its middle).
        case asset(UUID, at: Double?)
        /// A picture file.
        case file(URL)
    }

    /// How many samples a frame is reduced to.
    private static let side = 72

    /// RGB samples (Rec.709-encoded 0...1) of a decoded frame, shrunk to a small grid.
    static func samples(of image: CGImage) -> [RGB] {
        let aspect = Double(image.width) / Double(max(1, image.height))
        let w = aspect >= 1 ? side : max(8, Int(Double(side) * aspect))
        let h = aspect >= 1 ? max(8, Int(Double(side) / aspect)) : side
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return [] }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var out: [RGB] = []
        out.reserveCapacity(w * h)
        for i in 0..<(w * h) {
            let a = Double(p[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            out.append((Double(p[i * 4]) / 255 / a, Double(p[i * 4 + 1]) / 255 / a, Double(p[i * 4 + 2]) / 255 / a))
        }
        return out
    }

    private static func picture(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }

    /// A frame of a library item: a photo as it is, a video at `time` seconds into the file.
    private static func frame(of asset: MediaAsset, at time: Double?) async -> CGImage? {
        if asset.kind == .image { return picture(asset.url) }
        guard asset.kind == .video else { return nil }
        let t = min(max(0, time ?? asset.duration / 2), max(0, asset.duration - 0.05))
        return await VideoFrameSampler.frames(in: asset.url, at: [t], maxSize: CGSize(width: 256, height: 256)).first?.image
    }

    /// The time in the file that a clip shows at a timeline time (default: its middle).
    static func fileTime(of clip: Clip, at timeline: Double?) -> Double {
        let t = min(max(timeline ?? clip.start + clip.duration / 2, clip.start), clip.end)
        if clip.freeze == true { return clip.sourceStart }
        return clip.sourceStart + (t - clip.start) * clip.speed
    }

    /// Samples of a clip's own picture: as the file is (`graded: false`) or as it shows with its grade.
    static func samples(of clip: Clip, in p: Project, at timeline: Double?, graded: Bool) async -> [RGB]? {
        guard let asset = p.asset(clip.assetID), let image = await frame(of: asset, at: fileTime(of: clip, at: timeline)) else { return nil }
        let px = samples(of: image)
        guard !px.isEmpty else { return nil }
        guard graded, let grade = clip.grade, !grade.isNeutral, !grade.off else { return px }
        let step = GradeBaker.stepper(for: grade)
        return px.map { clamp01(step($0)) }
    }

    static func samples(of reference: Reference, in p: Project) async -> [RGB]? {
        switch reference {
        case .clip(let id, let at):
            guard let c = p.clip(id), c.kind == .video || c.kind == .image else { return nil }
            return await samples(of: c, in: p, at: at, graded: true)
        case .asset(let id, let at):
            guard let a = p.asset(id), let image = await frame(of: a, at: at) else { return nil }
            let px = samples(of: image)
            return px.isEmpty ? nil : px
        case .file(let url):
            guard let image = picture(url) else { return nil }
            let px = samples(of: image)
            return px.isEmpty ? nil : px
        }
    }
}

// MARK: - The editor

extension EditorModel {
    struct ColorMatchOutcome {
        var clip: UUID
        var grade: ColorGrade
        var before: Double
        var after: Double
    }

    /// Gives each clip (video or photo) the Color settings that make its picture look like `reference`, as one undo step.
    /// Returns what was set, or throws a sentence saying why nothing could be.
    func colorMatch(_ clipIDs: [UUID], to reference: ColorMatch.Reference, strength: Double = 1, sliders: Bool = false) async throws -> [ColorMatchOutcome] {
        let p = project
        guard let ref = await ColorMatch.samples(of: reference, in: p) else {
            throw ColorMatchError("Couldn't read a frame of the reference.")
        }
        var results: [ColorMatchOutcome] = []
        for id in clipIDs {
            guard let c = p.clip(id), c.kind == .video || c.kind == .image else { continue }
            if case .clip(let rid, _) = reference, rid == id { continue }
            guard !p.isLocked(c.trackID) else { continue }
            guard let src = await ColorMatch.samples(of: c, in: p, at: nil, graded: false) else { continue }
            let r = sliders ? ColorMatch.solve(source: src, reference: ref, keeping: c.grade, strength: strength)
                            : try ColorMatch.solveFull(source: src, reference: ref, keeping: c.grade, strength: strength)
            results.append(ColorMatchOutcome(clip: id, grade: r.grade, before: r.before, after: r.after))
        }
        guard !results.isEmpty else { throw ColorMatchError("No video or photo clip to match (titles, solids and sound have no color, and locked tracks can't change).") }
        let byID = Dictionary(results.map { ($0.clip, $0.grade) }, uniquingKeysWith: { a, _ in a })
        mutate({ q in
            for i in q.clips.indices {
                guard let g = byID[q.clips[i].id] else { continue }
                q.clips[i].grade = g.isNeutral ? nil : g
            }
        }, action: "Color Match")
        return results
    }
}

struct ColorMatchError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
