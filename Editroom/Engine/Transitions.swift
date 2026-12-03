import CoreGraphics
import CoreImage
import Foundation
/// MOGA: las transiciones de Deathcore Desktop (su `shaders/copy.frag`, 41 tipos) portadas a Core Image.
///
/// Deathcore dibuja los DOS clips de la transición con el MISMO shader —el que sale y el que entra— y el
/// shader decide con `uIsIncoming` qué hace cada uno. Aquí el modelo es el de un editor de corte: el clip que
/// entra se dibuja ENCIMA del que sale y se revela (o se mueve, o se deforma); el que sale se queda quieto
/// debajo. Por eso estas transiciones sólo tocan la imagen entrante.
///
/// Hay tres familias:
///  - REVELADO: el clip entra por una cobertura, que es una función por píxel (el iris, el reloj, el damero).
///  - MOVIMIENTO: el clip entra desplazándose, girando o acercándose.
///  - EFECTO: el color, el desenfoque o el grano cambian mientras entra.
///
/// El progreso va de 0 (el clip aún no entra) a 1 (ya ha entrado del todo). Deathcore lo suaviza con
/// `p*p*(3-2p)` salvo en el paquete de las geométricas (130-141), que lo usa crudo, y en el latigazo (116),
/// que usa un cubico.
enum TransitionFX {
    /// El clip que entra, con su transición aplicada.
    static func apply(_ image: CIImage, kind: TransitionKind, progress raw: Double, canvas: CGSize) -> CIImage {
        guard canvas.width > 1, canvas.height > 1, canvas.width.isFinite, canvas.height.isFinite else { return image }
        // La forma de la transición va con la PICTURA del clip entrante, no con el lienzo de la secuencia.
        // Si el medio no llena el cuadro (un vertical encajado en una secuencia horizontal), una forma
        // medida en el lienzo sería mayor que la imagen: el iris se la comía entera y el deslizamiento
        // desaparecía (medido). Aquí se trabaja sobre la parte visible de la imagen, trasladada al origen,
        // y el resultado se devuelve a su sitio.
        let box = image.extent.intersection(CGRect(origin: .zero, size: canvas))
        guard box.width > 1, box.height > 1 else {
            return applyInBox(image, kind: kind, progress: raw, box: canvas)
        }
        let moved = image.transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY))
        let out = applyInBox(moved, kind: kind, progress: raw, box: box.size)
        return out.transformed(by: CGAffineTransform(translationX: box.minX, y: box.minY))
    }

    /// La transición, medida sobre `box` (el cuadro en el que vive la imagen).
    private static func applyInBox(_ image: CIImage, kind: TransitionKind, progress raw: Double, box: CGSize) -> CIImage {
        let pRaw = min(max(raw, 0), 1)
        let p = eased(pRaw)
        switch kind.style {
        case .fade:
            return image
        case .reveal:
            return reveal(image, kind: kind, p: p, pRaw: pRaw, canvas: box)
        case .motion:
            return motion(image, kind: kind, p: p, pRaw: pRaw, canvas: box)
        case .effect:
            return effect(image, kind: kind, p: p, pRaw: pRaw, canvas: box)
        }
    }

    // MARK: - Revealed by a shape
    /// El clip entra por una cobertura: la forma que se abre es una función de cada píxel.
    private static func reveal(_ image: CIImage, kind: TransitionKind, p: Double, pRaw: Double, canvas: CGSize) -> CIImage {
        let frame = CGRect(origin: .zero, size: canvas)
        // Las dos primeras ya venían portadas: son un degradado de Core Image, no una cobertura por píxel.
        switch kind {
        case .linearWipe:
            return TransitionMasks.linearWipe(image, progress: p).cropped(to: frame)
        case .blinds:
            return TransitionMasks.blinds(image, progress: p).cropped(to: frame)
        default:
            break
        }
        guard let mask = coverage(kind: kind, p: p, pRaw: pRaw, canvas: canvas, image: image) else { return image }
        var out = image
        // El color del borde, si lo tiene.
        if kind == .colorPush {
            // Deathcore satura lo que está cerca del corte; aquí la saturación sube con el cruce entero.
            let boost = 1 + 1.2 * sin(pRaw * Double.pi)
            out = out.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.2126 + 0.7874 * boost, y: 0.7152 - 0.7152 * boost, z: 0.0722 - 0.0722 * boost, w: 0),
                "inputGVector": CIVector(x: 0.2126 - 0.2126 * boost, y: 0.7152 + 0.2848 * boost, z: 0.0722 - 0.0722 * boost, w: 0),
                "inputBVector": CIVector(x: 0.2126 - 0.2126 * boost, y: 0.7152 - 0.7152 * boost, z: 0.0722 + 0.9278 * boost, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }
        // El brillo del borde, encima de la imagen y antes de recortarla.
        if let glow = mask.glow {
            out = out.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: glow])
        }
        return out.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: mask.alpha,
        ]).cropped(to: frame)
    }

    // MARK: - Moved
    /// El clip entra desplazándose, girando o acercándose.
    private static func motion(_ image: CIImage, kind: TransitionKind, p: Double, pRaw: Double, canvas: CGSize) -> CIImage {
        let frame = CGRect(origin: .zero, size: canvas)
        let cx = canvas.width / 2, cy = canvas.height / 2
        func aboutCenter(_ s: Double) -> CGAffineTransform {
            CGAffineTransform(translationX: -cx, y: -cy)
                .concatenating(CGAffineTransform(scaleX: s, y: s))
                .concatenating(CGAffineTransform(translationX: cx, y: cy))
        }
        switch kind {
        case .slide, .push:
            // Entra por la derecha, empujando. El desenfoque de movimiento es el del "slide" de Deathcore.
            let off = (1 - p) * canvas.width
            var img = image.transformed(by: CGAffineTransform(translationX: off, y: 0)).cropped(to: frame)
            if kind == .slide {
                img = img.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sin(pRaw * Double.pi) * 2.5])
            }
            return img
        case .drop:
            // Cae desde arriba: la imagen baja y ocupa la parte de arriba del cuadro.
            let off = (1 - p) * canvas.height
            return image.transformed(by: CGAffineTransform(translationX: 0, y: -off)).cropped(to: frame)
        case .zoom, .crossZoom:
            // Se acerca desde fuera (Deathcore: 1.5x en el zoom, 1.4x en el cruzado) y entra fundiéndose.
            let s = kind == .zoom ? 1 + (1 - p) * 0.5 : 1 + (1 - p) * 0.4
            let img = image.transformed(by: aboutCenter(s)).cropped(to: frame)
            return fade(img, p)
        case .vertigo:
            // Crece desde el centro mientras el otro se aleja.
            let s = 0.6 + p * 0.4
            let img = image.transformed(by: aboutCenter(s)).cropped(to: frame)
            return fade(img, p)
        case .spin:
            // Una vuelta entera, entrando por la mitad.
            let angle = p * 2 * Double.pi - Double.pi
            let m = CGAffineTransform(translationX: -cx, y: -cy)
                .concatenating(CGAffineTransform(rotationAngle: -angle))
                .concatenating(CGAffineTransform(translationX: cx, y: cy))
            let img = image.transformed(by: m).cropped(to: frame)
            return fade(img, smoothstep(0, 0.5, p))
        case .whipPan:
            // Entra de golpe, con la separación de colores del latigazo.
            let q = cubic(pRaw)
            let off = (1 - q) * canvas.width
            let img = image.transformed(by: CGAffineTransform(translationX: off, y: 0)).cropped(to: frame)
            return split(img, amount: sin(pRaw * Double.pi) * canvas.width * 0.012)
        default:
            return image
        }
    }

    // MARK: - Worked on
    /// El color, el desenfoque o el grano cambian mientras el clip entra.
    private static func effect(_ image: CIImage, kind: TransitionKind, p: Double, pRaw: Double, canvas: CGSize) -> CIImage {
        let frame = CGRect(origin: .zero, size: canvas)
        let sinP = sin(pRaw * Double.pi)
        switch kind {
        case .flash:
            // El blanco del destello se lleva el cuadro entero.
            let flash = sinP
            let faded = fade(image, pRaw)
            return tint(faded, flash * 0.85, flash * 0.85, flash * 0.9)
        case .blur:
            // El desenfoque radial de Deathcore: el mismo cuadro thrice, hacia dentro y hacia fuera.
            let amount = sinP * 0.022 * canvas.width
            let k = amount / max(canvas.width, canvas.height)
            let outward = image.transformed(by: CGAffineTransform(translationX: -canvas.width / 2, y: -canvas.height / 2)
                .concatenating(CGAffineTransform(scaleX: 1 + k, y: 1 + k))
                .concatenating(CGAffineTransform(translationX: canvas.width / 2, y: canvas.height / 2))).cropped(to: frame)
            // Las dos mitades se suman con alfa 0.5 cada una: así el alfa de la suma es 1 y el fundido
            // posterior queda bien. Sumar con alfa 1 (como hacía antes) daba un alfa de 2, y al componer
            // sobre el clip saliente el fondo se restaba en vez de verse (medido).
            let blurred = fade(image, 0.5)
                .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: fade(outward, 0.5)])
            return fade(blurred, p)
        case .glitch:
            // Las bandas que saltan de lado (en Deathcore el salto depende de la fila), con la separación
            // de color.
            let shifted = bands(image, amount: sinP, time: pRaw * 12, box: frame)
            let separated = split(shifted, amount: sinP * canvas.width * 0.01)
            return separated.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: p)])
        case .neon:
            // El destello eléctrico entre los dos clips.
            let color = CIColor(red: 0.48 + sin(pRaw * 6.28) * 0.2, green: 0.1, blue: 0.95 + cos(pRaw * 6.28) * 0.05, alpha: 1)
            let glow = sinP * sinP * 1.2
            let faded = fade(image, pRaw)
            // El destello se suma al COLOR, nunca al alfa: sumando al alfa, el total pasaba de 1 y al
            // componer sobre el clip saliente el fondo se restaba (medido).
            return tint(faded, color.red * glow, color.green * glow, color.blue * glow)
        case .mosaic:
            // El mosaico: Deathcore agranda los bloques a mitad del cruce. Core Image no tiene el escalado
            // con el vecino más próximo (no existe CINearestNeighborScale), así que los bloques se
            // replican a mano.
            let blocks = 2 + 54 * sinP
            guard let pix = pixelate(image, blocks: blocks, canvas: canvas) else { return image }
            return pix.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: p)])
        case .shatter:
            // La fragmentación: la imagen entrante aparece en bloques, cada uno con su retardo.
            guard let mask = coverage(kind: kind, p: p, pRaw: pRaw, canvas: canvas, image: image) else { return image }
            return image.applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: mask.alpha,
            ]).cropped(to: frame)
        case .kaleidoscope:
            // El pliegue angular: Core Image no tiene pliegue, así que se hace a mano.
            return kaleidoscope(image, p: p, pRaw: pRaw, canvas: canvas)
        case .burn:
            // El borde de fuego: la imagen entra por su propia luminancia.
            guard let mask = coverage(kind: kind, p: p, pRaw: pRaw, canvas: canvas, image: image) else { return image }
            var out = image
            if let glow = mask.glow {
                out = out.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: glow])
            }
            return out.applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: mask.alpha,
            ]).cropped(to: frame)
        default:
            return image
        }
    }

    // MARK: - The coverage
    /// La cobertura de una transición: el alfa de la imagen entrante y, si lo lleva, el brillo del borde.
    private struct Mask {
        let alpha: CIImage
        let glow: CIImage?
    }

    /// La cobertura por píxel. Se calcula a media resolución (la forma es suave, y esto va en cada cuadro)
    /// y Core Image la escala al tamaño del lienzo.
    private static func coverage(kind: TransitionKind, p: Double, pRaw: Double, canvas: CGSize, image: CIImage?) -> Mask? {
        let w = max(2, Int(canvas.width.rounded()))
        let h = max(2, Int(canvas.height.rounded()))
        let scale = min(1, 640 / Double(max(w, h)))
        let mw = max(2, Int((Double(w) * scale).rounded()))
        let mh = max(2, Int((Double(h) * scale).rounded()))
        // La luminancia, para el borde de fuego: la imagen a media resolución.
        var luma: [Double]?
        if kind == .burn, let image {
            luma = luminance(image, width: mw, height: mh, canvas: canvas)
        }
        let sample = sampler(kind, p: p, pRaw: pRaw, luma: luma, lw: mw, lh: mh)
        var alpha = [UInt8](repeating: 0, count: mw * mh)
        var glow = [UInt8](repeating: 0, count: mw * mh)
        for row in 0..<mh {
            // La v del shader va de arriba abajo; el búfer de Core Graphics va de abajo arriba.
            let v = 1 - Double(row) / Double(mh - 1)
            for x in 0..<mw {
                let u = Double(x) / Double(mw - 1)
                let (a, g) = sample(u, v)
                alpha[row * mw + x] = UInt8((min(max(a, 0), 1) * 255).rounded())
                glow[row * mw + x] = UInt8((min(max(g, 0), 1) * 255).rounded())
            }
        }
        let fit = CGAffineTransform(scaleX: CGFloat(canvas.width) / CGFloat(mw), y: CGFloat(canvas.height) / CGFloat(mh))
        guard let alphaImage = bitmap(alpha, w: mw, h: mh, tint: nil) else { return nil }
        var glowImage: CIImage?
        if let tint = glowTint(kind), glow.contains(where: { $0 > 0 }) {
            glowImage = bitmap(glow, w: mw, h: mh, tint: tint)?.transformed(by: fit)
        }
        return Mask(alpha: alphaImage.transformed(by: fit), glow: glowImage)
    }

    /// La función de cada píxel: (u, v) → (alfa, brillo del borde). `u` y `v` van de 0 a 1, `v` hacia abajo
    /// (como en el shader).
    private static func sampler(_ kind: TransitionKind, p: Double, pRaw: Double, luma: [Double]?, lw: Int, lh: Int)
        -> (Double, Double) -> (Double, Double) {
        let sinP = sin(pRaw * Double.pi)          // el brillo del borde: crece y se apaga
        switch kind {
        case .wipe:
            return { u, _ in
                (smoothstep(p + 0.02, p - 0.02, u), smoothstep(0.04, 0, abs(u - p)) * 0.35 * sinP)
            }
        case .iris:
            return { u, v in
                let d = hypot(u - 0.5, v - 0.5)
                let r = p * 0.85
                return (smoothstep(r + 0.02, r - 0.02, d), smoothstep(0.04, 0, abs(d - r)) * 0.35 * sinP)
            }
        case .star:
            return { u, v in
                let dx = u - 0.5, dy = v - 0.5
                let d = hypot(dx, dy)
                let seg = 2 * Double.pi / 5
                var a = atan2(dy, dx).truncatingRemainder(dividingBy: seg)
                if a < 0 { a += seg }
                if a > seg / 2 { a = seg - a }
                let th = p * 0.75 * (cos(Double.pi / 5) / cos(a))
                return (smoothstep(th + 0.02, th - 0.02, d), smoothstep(0.04, 0, abs(d - th)) * 0.35 * sinP)
            }
        case .heart:
            // MOGA: el corazón de Deathcore se cierra al terminar el cruce (su umbral va al revés y
            // además el corazón no llega a abrirse); aquí crece desde el centro, como cualquier iris.
            return { u, v in
                let r = max(0.0001, p * 0.75)
                let hx = (u - 0.5) / r
                let hy = -(v - 0.45) / r
                let sq = hx * hx + hy * hy - 1
                let hd = sq * sq * sq - hx * hx * hy * hy * hy
                return (smoothstep(0.04, -0.04, hd), smoothstep(0.12, 0, abs(hd)) * 0.35 * sinP)
            }
        case .curtain:
            return { u, _ in
                let d = abs(u - 0.5)
                let open = p * 0.5
                return (d <= open ? 1 : 0, smoothstep(0.015, 0, abs(d - open)) * 0.35 * sinP)
            }
        case .waveCurtain:
            return { u, v in
                let edge = p + sin(v * 8 * Double.pi) * 0.04 * sinP
                return (smoothstep(edge + 0.02, edge - 0.02, u), smoothstep(0.03, 0, abs(u - edge)) * 0.35 * sinP)
            }
        case .pinwheel:
            return { u, v in
                let angle = atan2(v - 0.5, u - 0.5)
                let phase = frac(((angle + Double.pi) / (2 * Double.pi)) * 8)
                return (phase <= p ? 1 : 0, 0)
            }
        case .pixelDissolve:
            return { u, v in
                let n = hash(floor(u * 90), floor(v * 90))
                return (smoothstep(p + 0.05, p - 0.05, n), 0)
            }
        case .colorPush:
            return { u, _ in
                (smoothstep(p + 0.02, p - 0.02, u), smoothstep(0.04, 0, abs(u - p)) * 0.35 * sinP)
            }
        case .roll:
            return { u, _ in
                let rollX = 1 - p
                return (u >= rollX ? 1 : 0, smoothstep(0.02, 0, abs(u - rollX)) * 0.45 * sinP)
            }
        case .pagePeel:
            return { u, v in
                let c = 1 - p * 1.4
                let d = ((u - c) + (v - c)) / 2.0.squareRoot()
                return (d >= 0 ? 1 : 0, 0)
            }
        case .shatter:
            // La imagen entrante aparece en bloques, cada uno con su retardo (el del shader, `cellDelay`).
            return { u, v in
                let cell = hash(floor(u * 12), floor(v * 12))
                let delay = cell * 0.4
                let cellP = min(max((p - delay) / 0.6, 0), 1)
                return (smoothstep(0.3, 0.5, cellP), 0)
            }
        case .burn:
            // La imagen entra por su propia luminancia, con el borde de fuego en el umbral.
            return { u, v in
                guard let luma, !luma.isEmpty else { return (0, 0) }
                let col = min(max(Int((u * Double(lw - 1)).rounded()), 0), lw - 1)
                let row = min(max(Int(((1 - v) * Double(lh - 1)).rounded()), 0), lh - 1)
                let l = luma[row * lw + col]
                let th = 1 - p
                let a = smoothstep(th - 0.05, th + 0.05, l)
                let fire = smoothstep(0.08, 0, abs(l - th)) * sinP
                return (a, fire)
            }
        // El paquete geométrico de Deathcore (130-141): un campo escalar, y lo que esté por debajo del
        // progreso queda tapado.
        case .diamond:
            return { u, v in (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, abs(u - 0.5) + abs(v - 0.5)), 0) }
        case .blindsH:
            return { u, v in (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, frac(v * 10)), 0) }
        case .checker:
            return { u, v in
                let cx = floor(u * 10), cy = floor(v * 10)
                let f = 0.5 * Double((Int(cx) + Int(cy)) % 2) + 0.5 * frac(u * 10)
                return (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, f), 0)
            }
        case .spiral:
            return { u, v in
                let dx = u - 0.5, dy = v - 0.5
                let f = frac((atan2(dy, dx) + Double.pi) / (2 * Double.pi) + hypot(dx, dy) * 2)
                return (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, f), 0)
            }
        case .clock:
            return { u, v in
                let f = (atan2(v - 0.5, u - 0.5) + Double.pi) / (2 * Double.pi)
                return (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, f), 0)
            }
        case .stripes:
            return { u, v in (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, frac((u + v) * 8)), 0) }
        case .bricks:
            return { u, v in
                let row = floor(v * 12)
                let off = (Int(row) % 2 == 0) ? 0.0 : 0.5
                let f = hash(floor(u * 14 + off), row)
                return (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, f), 0)
            }
        case .aperture:
            return { u, v in (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, abs(v - 0.5) * 2), 0) }
        case .box:
            return { u, v in
                let f = hypot(min(u, 1 - u), min(v, 1 - v)) * 1.41421356
                return (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, f), 0)
            }
        case .zigzag:
            return { u, v in
                let row = Int(floor(min(v, 0.99999) * 12))
                let f = (Double(row) + (row % 2 == 0 ? u : 1 - u)) / 12
                return (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, f), 0)
            }
        case .noise:
            return { u, v in
                let f = u * 0.65 + 0.35 * hash(floor(u * 80), floor(v * 80))
                return (1 - smoothstep(pRaw - 0.025, pRaw + 0.025, f), 0)
            }
        default:
            return { _, _ in (1, 0) }
        }
    }

    /// El color del brillo del borde, si esta transición lo lleva.
    private static func glowTint(_ kind: TransitionKind) -> (Double, Double, Double)? {
        switch kind {
        case .wipe, .iris, .curtain, .roll, .colorPush: return (1, 1, 1)
        case .star: return (1, 0.9, 0.2)
        case .heart: return (1, 0.4, 0.7)
        case .waveCurtain: return (0.5, 0.8, 1)
        case .burn: return (1, 0.45, 0.1)
        default: return nil
        }
    }

    // MARK: - Helpers
    /// La imagen se funde: su alfa baja a `a` y su color, que va premultiplicado, baja con ella.
    private static func fade(_ image: CIImage, _ a: Double) -> CIImage {
        guard a < 0.999 else { return image }
        return image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: a)])
    }

    /// Le suma un color a la imagen sin tocar su alfa: el sesgo de la matriz va al color.
    ///
    /// Sumarlo con `CIAdditionCompositing` sumaría también el alfa, y si el total pasa de 1, al componer
    /// sobre el clip saliente el fondo se resta en vez de verse (medido: el rojo desaparecía).
    private static func tint(_ image: CIImage, _ r: Double, _ g: Double, _ b: Double) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: r, y: g, z: b, w: 0),
        ])
    }

    /// El suavizado de Deathcore: `p*p*(3-2p)`.
    private static func eased(_ x: Double) -> Double { x * x * (3 - 2 * x) }
    /// El cubico del latigazo.
    private static func cubic(_ x: Double) -> Double {
        let inv = -2 * x + 2
        return x < 0.5 ? 4 * x * x * x : 1 - (inv * inv * inv) / 2
    }
    /// `smoothstep` como en GLSL (con los bordes invertidos, como los usa Deathcore).
    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        guard e1 != e0 else { return x < e0 ? 0 : 1 }
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }
    private static func frac(_ x: Double) -> Double { x - x.rounded(.down) }
    /// El ruido de Deathcore: `fract(sin(dot(cell, vec2(127.1,311.7))) * 43758.5453)`.
    private static func hash(_ x: Double, _ y: Double) -> Double {
        let s = sin(x * 127.1 + y * 311.7) * 43758.5453
        return s - s.rounded(.down)
    }
    /// La imagen en bloques duros: cada bloque toma el color de su centro.
    private static func pixelate(_ image: CIImage, blocks: Double, canvas: CGSize) -> CIImage? {
        let W = max(1, Int(canvas.width.rounded())), H = max(1, Int(canvas.height.rounded()))
        let bw = max(2, Int(blocks.rounded()))
        let bh = max(2, Int((Double(bw) * canvas.height / canvas.width).rounded()))
        guard let small = pixels(image, width: bw, height: bh, canvas: canvas) else { return nil }
        var out = [UInt8](repeating: 0, count: W * H * 4)
        out.withUnsafeMutableBufferPointer { dst in
            small.withUnsafeBufferPointer { src in
                for y in 0..<H {
                    let sy = min(bh - 1, y * bh / H)
                    for x in 0..<W {
                        let sx = min(bw - 1, x * bw / W)
                        let s = (sy * bw + sx) * 4
                        let d = (y * W + x) * 4
                        dst[d] = src[s]; dst[d + 1] = src[s + 1]; dst[d + 2] = src[s + 2]; dst[d + 3] = src[s + 3]
                    }
                }
            }
        }
        guard let ctx = CGContext(data: &out, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }
    /// La luminancia de la imagen, a la resolución de la cobertura.
    private static func luminance(_ image: CIImage, width: Int, height: Int, canvas: CGSize) -> [Double]? {
        let frame = CGRect(origin: .zero, size: canvas)
        let small = image.cropped(to: frame).transformed(by: CGAffineTransform(
            scaleX: CGFloat(width) / frame.width, y: CGFloat(height) / frame.height))
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])
        ctx.render(small, toBitmap: &buffer, rowBytes: width * 4,
                   bounds: CGRect(x: 0, y: 0, width: width, height: height),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        var out = [Double](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            out[i] = (0.2126 * Double(buffer[i * 4]) + 0.7152 * Double(buffer[i * 4 + 1]) + 0.0722 * Double(buffer[i * 4 + 2])) / 255
        }
        return out
    }
    /// Un búfer de un canal como imagen: en blanco (el alfa es el valor) o teñido (el brillo del borde).
    private static func bitmap(_ buffer: [UInt8], w: Int, h: Int, tint: (Double, Double, Double)?) -> CIImage? {
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let a = buffer[i]
            if let tint {
                rgba[i * 4] = UInt8(min(max(tint.0 * Double(a), 0), 255))
                rgba[i * 4 + 1] = UInt8(min(max(tint.1 * Double(a), 0), 255))
                rgba[i * 4 + 2] = UInt8(min(max(tint.2 * Double(a), 0), 255))
                rgba[i * 4 + 3] = a
            } else {
                rgba[i * 4] = a; rgba[i * 4 + 1] = a; rgba[i * 4 + 2] = a; rgba[i * 4 + 3] = a
            }
        }
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }
    /// Las bandas que saltan de lado: el desplazamiento de cada fila sale de su propio número.
    private static func bands(_ image: CIImage, amount: Double, time: Double, box: CGRect) -> CIImage {
        let step = floor(time * 12)
        func rnd(_ i: Double) -> Double {
            let v = sin(i * 12.9898 + step * 78.233) * 43758.5453
            return v - v.rounded(.down)
        }
        let rows = 16
        var out = image
        for i in 0..<rows {
            let h = box.height / Double(rows)
            let y = box.minY + Double(i) * h
            let dx = (rnd(Double(i) * 3 + 1) - 0.5) * 2 * box.width * 0.12 * amount
            let strip = CGRect(x: box.minX, y: y, width: box.width, height: h)
            out = image.cropped(to: strip)
                .transformed(by: CGAffineTransform(translationX: dx, y: 0))
                .cropped(to: strip)
                .composited(over: out)
        }
        return out.cropped(to: box)
    }
    /// La separación de colores: el rojo se va a un lado y el azul al otro.
    private static func split(_ image: CIImage, amount: Double) -> CIImage {
        guard amount > 0.5 else { return image }
        func channel(_ r: CIVector, _ g: CIVector, _ b: CIVector, _ dx: Double) -> CIImage {
            let img = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": r, "inputGVector": g, "inputBVector": b, "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            return dx == 0 ? img : img.transformed(by: CGAffineTransform(translationX: dx, y: 0))
        }
        let red = channel(CIVector(x: 1, y: 0, z: 0, w: 0), CIVector(x: 0, y: 0, z: 0, w: 0), CIVector(x: 0, y: 0, z: 0, w: 0), amount)
        let green = channel(CIVector(x: 0, y: 0, z: 0, w: 0), CIVector(x: 0, y: 1, z: 0, w: 0), CIVector(x: 0, y: 0, z: 0, w: 0), 0)
        let blue = channel(CIVector(x: 0, y: 0, z: 0, w: 0), CIVector(x: 0, y: 0, z: 0, w: 0), CIVector(x: 0, y: 0, z: 1, w: 0), -amount)
        // El máximo, no la suma: al sumar, el alfa de las tres se juntaría (1+1+1) y la transición ya no
        // se fundiría nunca (medido).
        return red.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
    }
    /// El caleidoscopio: un pliegue angular del propio clip. Core Image no tiene pliegue, así que se
    /// pliega a mano, a media resolución, y Core Image lo escala al lienzo.
    private static func kaleidoscope(_ image: CIImage, p: Double, pRaw: Double, canvas: CGSize) -> CIImage {
        let frame = CGRect(origin: .zero, size: canvas)
        let w = 640
        let h = max(2, Int((Double(w) * canvas.height / canvas.width).rounded()))
        let segs = 6 + floor(sin(pRaw * Double.pi) * 6)
        let segAngle = 2 * Double.pi / Double(segs)
        guard let source = pixels(image, width: w, height: h, canvas: canvas) else { return image }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let v = 1 - Double(y) / Double(h - 1)
            for x in 0..<w {
                let u = Double(x) / Double(w - 1)
                let dx = u - 0.5, dy = v - 0.5
                let radius = hypot(dx, dy)
                var angle = atan2(dy, dx) + pRaw * 2
                angle = angle.truncatingRemainder(dividingBy: segAngle)
                if angle < 0 { angle += segAngle }
                if angle > segAngle / 2 { angle = segAngle - angle }
                let kx = frac(cos(angle) * radius + 0.5)
                let ky = frac(sin(angle) * radius + 0.5)
                // Del pliegue al original, según el progreso: al final el clip entra sin pliegue.
                let su = u + (kx - u) * (1 - p)
                let sv = v + (ky - v) * (1 - p)
                let sx = min(max(Int((su * Double(w)).rounded(.down)), 0), w - 1)
                let sy = min(max(Int(((1 - sv) * Double(h)).rounded(.down)), 0), h - 1)
                let s = (sy * w + sx) * 4
                let o = (y * w + x) * 4
                out[o] = source[s]; out[o + 1] = source[s + 1]; out[o + 2] = source[s + 2]; out[o + 3] = source[s + 3]
            }
        }
        guard let ctx = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = ctx.makeImage() else { return image }
        let folded = CIImage(cgImage: cg)
            .transformed(by: CGAffineTransform(scaleX: canvas.width / CGFloat(w), y: canvas.height / CGFloat(h)))
            .cropped(to: frame)
        return folded.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: p)])
    }
    /// Los píxeles de una imagen, en un búfer RGBA.
    private static func pixels(_ image: CIImage, width: Int, height: Int, canvas: CGSize) -> [UInt8]? {
        let frame = CGRect(origin: .zero, size: canvas)
        let small = image.cropped(to: frame).transformed(by: CGAffineTransform(
            scaleX: CGFloat(width) / frame.width, y: CGFloat(height) / frame.height))
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])
        ctx.render(small, toBitmap: &buffer, rowBytes: width * 4,
                   bounds: CGRect(x: 0, y: 0, width: width, height: height),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return buffer
    }
}
