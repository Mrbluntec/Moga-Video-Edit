import CoreVideo
import Foundation

extension Notification.Name {
    /// Se guardaron cuadros nuevos (la regla del timeline repinta su barra verde).
    static let frameCacheChanged = Notification.Name("mogavideoedit.frameCacheChanged")
}

/// MOGA: la caché de cuadros del visor (el «RAM preview» y el «Disk Cache» de After Effects). Guarda los cuadros
/// ya compuestos de UNA versión del montaje: cada cambio visible reconstruye la línea de tiempo y estrena una
/// caché vacía. Lo que no cabe en memoria pasa a archivos en el disco interno y se lee de ahí.
final class FrameCache: @unchecked Sendable {
    /// Cuadros por segundo del montaje: la clave de un cuadro es su número.
    let fps: Double
    /// Memoria como mucho: una cuarta parte de la del equipo, sin pasar de 8 GB.
    private let budget: Int
    /// Disco como mucho, y sin dejar nunca menos de `reserve` libres.
    private let diskBudget: Int
    private static let reserve = 10 << 30
    private let lock = NSLock()
    private var frames: [Int: CVPixelBuffer] = [:]
    private var order: [Int] = []
    private var bytes = 0
    private var announced = false

    /// Un cuadro que está en un archivo: lo justo para rehacer su búfer.
    private struct Stored {
        let width: Int, height: Int, format: OSType, rowBytes: Int
        let attachments: CFDictionary?
        var size: Int { rowBytes * height }
    }
    private var disk: [Int: Stored] = [:]
    private var diskOrder: [Int] = []
    private var diskBytes = 0
    /// Los que salieron de la memoria y se están escribiendo (se siguen sirviendo desde aquí).
    private var writing: [Int: CVPixelBuffer] = [:]
    private var diskBroken = false
    private let writer = DispatchQueue(label: "mogavideoedit.framecache", qos: .utility)
    private let folder: URL

    static let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.moga.VideoEdit/FrameCache", isDirectory: true)

    /// Lo que dejó una ejecución anterior (cerrada o caída) se borra al usar la caché por primera vez. Las carpetas
    /// llevan el número de proceso, así que no se toca lo de otra copia de la app que siga abierta.
    private static let swept: Void = {
        for item in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let pid = Int32(item.lastPathComponent.prefix { $0 != "-" }), kill(pid, 0) != 0 else { continue }
            try? FileManager.default.removeItem(at: item)
        }
    }()

    init(fps: Double, ramBytes: Int? = nil, diskBytes: Int = 20 << 30) {
        _ = Self.swept
        self.fps = max(1, fps)
        // `frameCacheRAMBytes` (defaults) sirve para probar el paso a disco sin llenar gigas.
        let override = UserDefaults.standard.integer(forKey: "frameCacheRAMBytes")
        budget = ramBytes ?? (override > 0 ? override : min(Int(ProcessInfo.processInfo.physicalMemory / 4), 8 << 30))
        diskBudget = diskBytes
        folder = Self.root.appendingPathComponent("\(getpid())-\(UUID().uuidString)", isDirectory: true)
    }

    deinit {
        // Detrás de las escrituras pendientes, para que ninguna recree la carpeta.
        let folder = folder
        writer.async { try? FileManager.default.removeItem(at: folder) }
    }

    func index(at seconds: Double) -> Int { Int((seconds * fps).rounded()) }

    private func file(_ index: Int) -> URL { folder.appendingPathComponent("\(index).raw") }

    func frame(_ index: Int) -> CVPixelBuffer? {
        lock.lock()
        let ready = frames[index] ?? writing[index]
        let stored = disk[index]
        lock.unlock()
        if let ready { return ready }
        guard let stored else { return nil }
        return read(index, stored)
    }

    func contains(_ index: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return frames[index] != nil || writing[index] != nil || disk[index] != nil
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return frames.count
    }

    var diskCount: Int {
        lock.lock(); defer { lock.unlock() }
        return disk.count
    }

    /// Ya no cabe otro cuadro sin perder alguno (ni en memoria ni en disco).
    var isFull: Bool {
        lock.lock(); defer { lock.unlock() }
        guard let any = frames.values.first else { return false }
        let size = CVPixelBufferGetDataSize(any)
        return bytes + size > budget && (diskBroken || diskBytes + size > diskBudget)
    }

    /// Un búfer propio, como `like` (los del reproductor son de un depósito pequeño y no se pueden retener).
    static func buffer(like: CVPixelBuffer) -> CVPixelBuffer? {
        buffer(CVPixelBufferGetWidth(like), CVPixelBufferGetHeight(like), CVPixelBufferGetPixelFormatType(like))
    }

    private static func buffer(_ width: Int, _ height: Int, _ format: OSType) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes as CFDictionary, &out)
        return out
    }

    func store(_ buffer: CVPixelBuffer, at index: Int) {
        lock.lock()
        if frames[index] == nil, writing[index] == nil, disk[index] == nil {
            let size = CVPixelBufferGetDataSize(buffer)
            while bytes + size > budget, !order.isEmpty {
                let old = order.removeFirst()
                if let gone = frames.removeValue(forKey: old) {
                    bytes -= CVPixelBufferGetDataSize(gone)
                    spill(gone, at: old)
                }
            }
            frames[index] = buffer
            order.append(index)
            bytes += size
        }
        // Un aviso cada cuarto de segundo basta para pintar la barra.
        let announce = !announced
        announced = true
        lock.unlock()
        guard announce else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.announced = false
            self.lock.unlock()
            NotificationCenter.default.post(name: .frameCacheChanged, object: nil)
        }
    }

    /// Manda al disco un cuadro que sale de la memoria. Se llama con el candado puesto. Si el disco va
    /// retrasado, el cuadro se pierde en vez de acumular memoria.
    private func spill(_ buffer: CVPixelBuffer, at index: Int) {
        guard !diskBroken, diskBudget > 0, writing.count < 48 else { return }
        writing[index] = buffer
        writer.async { [weak self] in self?.write(index) }
    }

    private func write(_ index: Int) {
        lock.lock()
        let buffer = writing[index]
        lock.unlock()
        guard let buffer else { return }
        let stored = Stored(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                            format: CVPixelBufferGetPixelFormatType(buffer), rowBytes: CVPixelBufferGetBytesPerRow(buffer),
                            attachments: CVBufferCopyAttachments(buffer, .shouldPropagate))
        var written = false
        let free = (try? Self.root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        if free > Int64(Self.reserve + stored.size) {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let data = Data(bytesNoCopy: base, count: stored.size, deallocator: .none)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                written = (try? data.write(to: file(index))) != nil
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        lock.lock()
        writing[index] = nil
        var dropped: [Int] = []
        if written {
            disk[index] = stored
            diskOrder.append(index)
            diskBytes += stored.size
            while diskBytes > diskBudget, !diskOrder.isEmpty {
                let old = diskOrder.removeFirst()
                if let gone = disk.removeValue(forKey: old) { diskBytes -= gone.size; dropped.append(old) }
            }
        } else {
            // Sin sitio o sin permiso: se sigue sólo con la memoria.
            diskBroken = true
        }
        lock.unlock()
        for old in dropped { try? FileManager.default.removeItem(at: file(old)) }
    }

    private func read(_ index: Int, _ stored: Stored) -> CVPixelBuffer? {
        guard let data = try? Data(contentsOf: file(index), options: .uncached), data.count == stored.size,
              let out = Self.buffer(stored.width, stored.height, stored.format) else { return nil }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let base = CVPixelBufferGetBaseAddress(out) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(out)
        data.withUnsafeBytes { raw in
            guard let source = raw.baseAddress else { return }
            for y in 0..<stored.height {
                memcpy(base + y * rowBytes, source + y * stored.rowBytes, min(rowBytes, stored.rowBytes))
            }
        }
        if let attachments = stored.attachments { CVBufferSetAttachments(out, attachments, .shouldPropagate) }
        return out
    }

    /// Los tramos guardados, en segundos: en memoria (barra verde) o sólo en disco (barra azul).
    func ranges(onDisk: Bool = false) -> [(start: Double, end: Double)] {
        lock.lock()
        let memory = Set(frames.keys).union(writing.keys)
        let sorted = (onDisk ? Set(disk.keys).subtracting(memory) : memory).sorted()
        lock.unlock()
        var out: [(start: Double, end: Double)] = []
        for i in sorted {
            let start = Double(i) / fps, end = Double(i + 1) / fps
            if let last = out.last, start - last.end < 0.5 / fps {
                out[out.count - 1].end = end
            } else {
                out.append((start, end))
            }
        }
        return out
    }
}
