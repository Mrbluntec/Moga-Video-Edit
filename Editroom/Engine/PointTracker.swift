import AVFoundation
import Vision
import CoreGraphics

/// MOGA: sigue un punto de un video con Vision (la misma idea que el tracker de un punto de Deathcore, con el motor
/// que trae macOS). Lee los cuadros del archivo con el giro ya aplicado y los pasa uno a uno al seguidor de objetos.
enum PointTracker {
    struct Output: Sendable {
        var samples: [TrackData.Sample]
        var lostAt: Double?
    }

    enum Failure: Error, LocalizedError {
        case noFrame
        var errorDescription: String? { "The clip's frame couldn't be read." }
    }

    /// `times`: para cada paso, los segundos del clip y los del archivo. `anchor` es el índice del paso donde se puso el
    /// objetivo. `place` lleva un punto del cuadro (fracciones del visor) al cuadro del archivo y viceversa.
    static func run(url: URL, times: [(local: Double, source: Double)], anchor: Int, target: TrackData,
                    canvas: CGSize, scale: Double, offset: CGPoint,
                    progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Output {
        guard !times.isEmpty, anchor >= 0, anchor < times.count else { return Output(samples: [], lostAt: nil) }
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.02, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)

        func frame(_ i: Int) async -> CGImage? {
            try? await gen.image(at: CMTime(seconds: max(times[i].source, 0), preferredTimescale: 600)).image
        }
        guard let first = await frame(anchor) else { throw Failure.noFrame }
        let W = Double(first.width), H = Double(first.height)
        // Cuánto del cuadro ocupa la imagen del archivo (ajustada), y dónde cae el objetivo sobre ella.
        let fit = min(Double(canvas.width) / W, Double(canvas.height) / H)
        let fitW = W * fit / Double(canvas.width), fitH = H * fit / Double(canvas.height)
        let k = max(scale, 0.01)
        let u0 = 0.5 + ((target.x - 0.5 - Double(offset.x)) / k) / fitW
        let v0 = 0.5 + ((target.y - 0.5 - Double(offset.y)) / k) / fitH
        var bw = (target.size * Double(canvas.height) / Double(canvas.width) / k) / fitW
        var bh = (target.size / k) / fitH
        bw = min(max(bw, 0.02), 0.6); bh = min(max(bh, 0.02), 0.6)
        guard (0...1).contains(u0), (0...1).contains(v0) else { return Output(samples: [], lostAt: nil) }
        let start = CGRect(x: min(max(u0 - bw / 2, 0), 1 - bw), y: min(max(1 - v0 - bh / 2, 0), 1 - bh), width: bw, height: bh)

        // Una pasada en un sentido; devuelve lo seguido y el instante en que se perdió, si se perdió.
        func pass(_ indices: [Int], share: (lo: Double, hi: Double)) async -> (pts: [(Int, Double, Double)], lost: Int?) {
            var out: [(Int, Double, Double)] = []
            let handler = VNSequenceRequestHandler()
            var obs = VNDetectedObjectObservation(boundingBox: start)
            let req = VNTrackObjectRequest(detectedObjectObservation: obs)
            req.trackingLevel = .accurate
            for (n, i) in indices.enumerated() {
                if Task.isCancelled { break }
                guard let img = n == 0 ? first : await frame(i) else { return (out, i) }
                if n == 0 { out.append((i, 0, 0)); progress(share.lo); continue }
                req.inputObservation = obs
                do { try handler.perform([req], on: img) } catch { return (out, i) }
                guard let r = req.results?.first as? VNDetectedObjectObservation, r.confidence > 0.25 else { return (out, i) }
                obs = r
                let u = Double(r.boundingBox.midX), v = 1 - Double(r.boundingBox.midY)
                out.append((i, (u - u0) * fitW * k, (v - v0) * fitH * k))
                progress(share.lo + (share.hi - share.lo) * Double(n) / Double(max(indices.count - 1, 1)))
            }
            return (out, nil)
        }

        let forward = await pass(Array(anchor..<times.count), share: (0, 0.5))
        let back = await pass(Array((0...anchor).reversed()), share: (0.5, 1))
        var all = (forward.pts + back.pts.dropFirst()).sorted { $0.0 < $1.0 }
        // El primer paso fallido (índice del cuadro que no se pudo seguir) marca dónde se perdió, hacia delante.
        let lost = forward.lost.map { times[$0].local }
        if all.isEmpty { all = [(anchor, 0, 0)] }
        return Output(samples: all.map { .init(t: times[$0.0].local, dx: $0.1, dy: $0.2) }, lostAt: lost)
    }
}
