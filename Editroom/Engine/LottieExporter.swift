import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// MOGA: exportacion de la linea de tiempo a Lottie (bodymovin 5.7), portada del alcance de
/// `DeathcoreDesktop/core/interchange/lottie.h`.
///
/// Lo que Lottie SI puede expresar y se exporta: sólidos, textos e imágenes, con su posición, escala
/// (incluidos el zoom y los movimientos X/Y con keyframes) y opacidad (fundidos de entrada y salida).
/// Lo que NO puede (video, audio, efectos, transiciones, contorno y sombra de texto) no se descarta en
/// silencio: se devuelve en `warnings`.
enum LottieExporter {
    struct Result {
        var json: Data
        var warnings: [String]
        var layers: Int
    }

    enum Failure: LocalizedError {
        case nothingToExport
        var errorDescription: String? {
            "No hay nada que Lottie pueda expresar: solo se exportan sólidos, textos e imágenes (el video y el audio no caben en Lottie)."
        }
    }

    /// Imagen más larga permitida al embeberla (px); mantiene el JSON a un tamaño razonable.
    static let maxImageEdge = 1600

    static func export(_ project: Project, name: String = "Moga Video Edit") throws -> Result {
        let fps = max(1, project.fps)
        let W = Double(project.width), H = Double(project.height)
        var warnings: [String] = []
        var assets: [[String: Any]] = []
        var fonts: [String: [String: Any]] = [:]
        var layers: [[String: Any]] = []
        var endFrame = 0.0

        // Pistas de video: el índice 0 es la de más abajo; Lottie pone la capa de arriba primero.
        let visible = Set(project.videoTracks.enumerated().filter { !$0.element.hidden }.map { $0.element.id })
        let order: [UUID: Int] = Dictionary(uniqueKeysWithValues: project.videoTracks.enumerated().map { ($0.element.id, $0.offset) })
        let clips = project.clips
            .filter { visible.contains($0.trackID) && $0.kind != .audio }
            .sorted { (order[$0.trackID] ?? 0, $0.start) > (order[$1.trackID] ?? 0, $1.start) }

        var skippedVideo = 0
        var effectClips = 0
        var transitionClips = 0
        var styledText = 0
        var missingImages = 0

        for clip in clips {
            guard clip.duration > 0 else { continue }
            if clip.kind == .video { skippedVideo += 1; continue }
            if hasEffects(clip) { effectClips += 1 }
            if clip.transitionIn != nil { transitionClips += 1 }

            let ip = clip.start * fps, op = clip.end * fps
            var layer: [String: Any] = [
                "ddd": 0, "ind": layers.count + 1, "sr": 1, "ao": 0, "st": 0, "bm": 0,
                "ip": r(ip), "op": r(op),
            ]
            var ks: [String: Any] = [
                "o": opacity(clip, fps: fps, ip: ip, op: op),
                "r": ["a": 0, "k": 0],
            ]

            switch clip.kind {
            case .solid:
                layer["ty"] = 1
                layer["nm"] = "Sólido \(layers.count + 1)"
                layer["sw"] = project.width
                layer["sh"] = project.height
                layer["sc"] = hex(clip.color)
                ks["a"] = ["a": 0, "k": [r(W / 2), r(H / 2), 0]]
                addFramedMotion(&ks, clip: clip, fps: fps, ip: ip, op: op, W: W, H: H, baseScale: 1)

            case .image:
                guard let id = clip.assetID,
                      let asset = project.assets.first(where: { $0.id == id }),
                      let img = embeddedPNG(path: asset.url.path) else { missingImages += 1; continue }
                let refId = "img_\(assets.count)"
                assets.append(["id": refId, "w": img.width, "h": img.height, "u": "", "p": img.dataURI, "e": 1])
                layer["ty"] = 2
                layer["nm"] = asset.name
                layer["refId"] = refId
                let fit = min(W / Double(img.width), H / Double(img.height))
                ks["a"] = ["a": 0, "k": [r(Double(img.width) / 2), r(Double(img.height) / 2), 0]]
                addFramedMotion(&ks, clip: clip, fps: fps, ip: ip, op: op, W: W, H: H, baseScale: fit)

            case .text:
                let t = clip.text
                if t.showsOutline || t.showsShadow { styledText += 1 }
                let size = t.size * H / 1080
                let family = t.fontName.isEmpty ? "Helvetica" : t.fontName
                let style = t.bold ? "Bold" : "Regular"
                let fName = t.bold ? "\(family)-Bold" : family
                fonts[fName] = ["fName": fName, "fFamily": family, "fStyle": style, "ascent": 75]
                layer["ty"] = 5
                layer["nm"] = String(t.string.prefix(40))
                layer["t"] = [
                    "d": ["k": [[
                        "s": [
                            "s": r(size), "f": fName, "t": t.string.replacingOccurrences(of: "\n", with: "\r"),
                            "j": 2, "tr": 0, "lh": r(size * 1.2), "ls": 0,
                            "fc": [r(t.color.r), r(t.color.g), r(t.color.b)],
                        ] as [String: Any],
                        "t": 0,
                    ] as [String: Any]]],
                    "p": [String: Any](),
                    "m": ["g": 1, "a": ["a": 0, "k": [0, 0]]],
                    "a": [Any](),
                ] as [String: Any]
                // La base del texto cae algo por debajo de su centro visual.
                ks["a"] = ["a": 0, "k": [0, 0, 0]]
                ks["p"] = ["a": 0, "k": [r(t.x * W), r(t.y * H + size * 0.35), 0]]
                ks["s"] = ["a": 0, "k": [100, 100, 100]]

            default:
                continue
            }

            layer["ks"] = ks
            layers.append(layer)
            endFrame = max(endFrame, op)
        }

        guard !layers.isEmpty else { throw Failure.nothingToExport }

        if skippedVideo > 0 { warnings.append("\(skippedVideo) clip(s) de video omitidos: Lottie no puede contener video.") }
        let audio = project.clips.filter { $0.kind == .audio }.count
        if audio > 0 { warnings.append("\(audio) clip(s) de audio omitidos: Lottie no tiene audio.") }
        if effectClips > 0 { warnings.append("\(effectClips) clip(s) con efectos (color, máscara, croma, sombra…) se exportan sin ellos.") }
        if transitionClips > 0 { warnings.append("\(transitionClips) transición(es) no exportadas.") }
        if styledText > 0 { warnings.append("\(styledText) texto(s) con contorno o sombra se exportan sin ellos.") }
        if missingImages > 0 { warnings.append("\(missingImages) imagen(es) omitidas: no se encontró o no se pudo leer el archivo.") }
        if !fonts.isEmpty { warnings.append("Los textos usan fuentes del sistema por nombre: el reproductor debe tenerlas instaladas.") }
        if project.captions != nil { warnings.append("Los subtítulos no se exportan.") }

        var doc: [String: Any] = [
            "v": "5.7.0", "fr": r(fps), "ip": 0, "op": r(endFrame),
            "w": project.width, "h": project.height, "nm": name, "ddd": 0,
            "assets": assets, "layers": layers,
        ]
        if !fonts.isEmpty { doc["fonts"] = ["list": fonts.keys.sorted().compactMap { fonts[$0] }] }
        let data = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
        return Result(json: data, warnings: warnings, layers: layers.count)
    }

    // MARK: - Motion

    /// Posición y escala de un sólido o una imagen, con el zoom y los movimientos X/Y como keyframes.
    private static func addFramedMotion(_ ks: inout [String: Any], clip: Clip, fps: Double, ip: Double, op: Double,
                                        W: Double, H: Double, baseScale: Double) {
        let base = clip.transform ?? ClipTransform()
        let animated = base.zoom != nil || base.xMove != nil || base.yMove != nil
        func state(_ u: Double) -> (p: [Double], s: [Double]) {
            let t = base.at(u) ?? ClipTransform()
            let k = t.scale * baseScale * 100
            return ([r(W / 2 + t.x * W), r(H / 2 + t.y * H), 0], [r(k), r(k), 100])
        }
        if !animated {
            let st = state(0)
            ks["p"] = ["a": 0, "k": st.p]
            ks["s"] = ["a": 0, "k": st.s]
            return
        }
        let frames = frameSamples(ip: ip, op: op)
        ks["p"] = animatedProperty(frames) { state(($0 - ip) / fps).p }
        ks["s"] = animatedProperty(frames) { state(($0 - ip) / fps).s }
    }

    /// Opacidad (0...100) con los fundidos de entrada y salida del clip.
    private static func opacity(_ clip: Clip, fps: Double, ip: Double, op: Double) -> [String: Any] {
        guard clip.fadeIn > 0 || clip.fadeOut > 0 else { return ["a": 0, "k": 100] }
        var frames: Set<Double> = [ip, op]
        if clip.fadeIn > 0 {
            var f = ip
            while f < ip + clip.fadeIn * fps { frames.insert(f); f += 1 }
            frames.insert(min(op, ip + clip.fadeIn * fps))
        }
        if clip.fadeOut > 0 {
            var f = max(ip, op - clip.fadeOut * fps)
            while f < op { frames.insert(f); f += 1 }
        }
        let sorted = frames.sorted()
        return animatedProperty(sorted) { [r(clip.fadeGain(at: $0 / fps) * 100)] }
    }

    /// Fotogramas donde muestrear una animación continua, con un tope para no inflar el JSON.
    private static func frameSamples(ip: Double, op: Double) -> [Double] {
        let span = max(1, op - ip)
        let step = max(1, ceil(span / 150))
        var out: [Double] = []
        var f = ip
        while f < op { out.append(f); f += step }
        out.append(op)
        return out
    }

    private static func animatedProperty(_ frames: [Double], value: (Double) -> [Double]) -> [String: Any] {
        var keys: [[String: Any]] = []
        for (i, f) in frames.enumerated() {
            var k: [String: Any] = ["t": r(f), "s": value(f)]
            if i < frames.count - 1 {
                k["i"] = ["x": [1], "y": [1]]
                k["o"] = ["x": [0], "y": [0]]
            }
            keys.append(k)
        }
        return ["a": 1, "k": keys]
    }

    // MARK: - Helpers

    private static func hasEffects(_ c: Clip) -> Bool {
        c.grade != nil || c.mask != nil || c.greenScreen != nil || c.dropShadow != nil
            || c.hueSaturation != nil || c.levels != nil
    }

    private static func r(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    private static func hex(_ c: RGBA) -> String {
        func b(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", b(c.r), b(c.g), b(c.b))
    }

    private struct Embedded { var width: Int; var height: Int; var dataURI: String }

    /// Lee una imagen, la reduce si hace falta y la devuelve como `data:image/png;base64,…`.
    private static func embeddedPNG(path: String) -> Embedded? {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageEdge,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Embedded(width: cg.width, height: cg.height,
                        dataURI: "data:image/png;base64," + (out as Data).base64EncodedString())
    }
}
