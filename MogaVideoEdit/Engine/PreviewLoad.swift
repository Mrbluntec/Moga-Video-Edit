import Foundation

/// Lo que la vista previa le pide al disco, y lo que ese disco da. Cuando lo pedido no cabe en lo que
/// el disco entrega, el reproductor no se atasca por un fallo suyo: espera a que lleguen los bytes, y
/// la imagen se queda en el último cuadro. Saberlo permite avisar y ofrecer los proxies en vez de dejar
/// al montador mirando una pantalla quieta.
enum PreviewLoad {
    struct Result {
        /// MB/s que pide el montaje en su punto más cargado.
        let required: Double
        /// MB/s que entrega el disco que tiene los medios, medidos.
        let available: Double
        let volume: String

        /// No cabe: la vista previa no puede ir en tiempo real con estos medios.
        var slow: Bool { available > 0 && required > available * 0.7 }

        var summary: String {
            String(format: "Preview load %.1f of %.1f MB/s on %@", required, available, volume)
        }
    }

    /// MB/s medidos por volumen, una vez por ejecución: medir cuesta medio segundo.
    private static var speeds: [String: Double] = [:]
    private static let speedsLock = NSLock()

    /// Lo que pide el montaje: en cada instante, la suma de los ficheros que lo alimentan. Los clips de
    /// una pista oculta no se leen, así que no cuentan.
    static func required(_ project: Project, useProxies: Bool) -> Double {
        var spans: [(start: Double, end: Double, mbps: Double)] = []
        for clip in project.clips where clip.kind == .video {
            guard let id = clip.assetID,
                  let asset = project.assets.first(where: { $0.id == id }),
                  let track = project.videoTracks.first(where: { $0.id == clip.trackID }), !track.hidden,
                  asset.duration > 0,
                  let size = try? FileManager.default.attributesOfItem(atPath: file(of: asset, useProxies: useProxies).path)[.size] as? Int,
                  size > 0
            else { continue }
            spans.append((clip.start, clip.end, Double(size) / asset.duration / 1_000_000))
        }
        guard !spans.isEmpty else { return 0 }
        var peak = 0.0
        for span in spans {
            // Sólo hace falta mirar dónde empieza cada clip: entre un borde y el siguiente la suma no cambia.
            let at = span.start + 0.01
            var sum = 0.0
            for other in spans where other.start <= at && other.end > at { sum += other.mbps }
            peak = max(peak, sum)
        }
        return peak
    }

    /// El fichero más pesado que se lee para la vista previa: es el que se mide, en su volumen.
    static func heaviest(_ project: Project, useProxies: Bool) -> URL? {
        var best: (URL, Int)?
        for asset in project.assets where asset.kind == .video {
            let url = file(of: asset, useProxies: useProxies)
            guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int else { continue }
            if best == nil || size > best!.1 { best = (url, size) }
        }
        return best?.0
    }

    /// El fichero que se lee para editar este medio: el proxy si lo hay, si no la copia legible.
    static func file(of asset: MediaAsset, useProxies: Bool) -> URL {
        MediaStore.proxyURL(for: asset, useProxies: useProxies) ?? asset.url
    }

    /// Cuánto entrega el disco de este fichero: 16 MB leídos de su mitad, sin caché del sistema, para
    /// que el número sea el del disco y no el de la memoria. Guardado por volumen.
    static func volumeSpeed(_ url: URL) -> (volume: String, mbps: Double) {
        let volume = (try? url.resourceValues(forKeys: [.volumeURLKey]).volume?.path) ?? "/"
        speedsLock.lock()
        let known = speeds[volume]
        speedsLock.unlock()
        if let known { return (volume, known) }
        let mbps = measure(url)
        if mbps > 0 {
            speedsLock.lock()
            speeds[volume] = mbps
            speedsLock.unlock()
        }
        return (volume, mbps)
    }

    private static func measure(_ url: URL) -> Double {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? handle.close() }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size > (4 << 20) else { return 0 }
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        let want = min(16 << 20, size / 2)
        let start = (size - want) / 2
        guard (try? handle.seek(toOffset: UInt64(start))) != nil else { return 0 }
        let from = Date()
        var read = 0
        while read < want, let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty { read += data.count }
        let taken = Date().timeIntervalSince(from)
        guard taken > 0, read > 0 else { return 0 }
        return Double(read) / 1_000_000 / taken
    }

    /// Todo junto, sin medir el disco si el montaje no pide bastante para que importe.
    static func measure(_ project: Project, useProxies: Bool) -> Result? {
        let required = required(project, useProxies: useProxies)
        guard required > 12, let heaviest = heaviest(project, useProxies: useProxies) else { return nil }
        let speed = volumeSpeed(heaviest)
        let name = speed.volume == "/" ? "Macintosh HD" : (speed.volume as NSString).lastPathComponent
        return Result(required: required, available: speed.mbps, volume: name)
    }
}
