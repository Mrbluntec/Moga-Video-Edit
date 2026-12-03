import CoreImage
import CoreGraphics
import Foundation

/// MOGA: catálogo de efectos portados de Deathcore Studio, hechos sólo con filtros integrados de Core Image (sin kernels
/// propios). Cada entrada dice cómo se llama, qué controles tiene y cómo dibuja. Todo lo demás (panel Effects, inspector,
/// compositor, MCP) se arma leyendo este catálogo.
struct FXDef {
    let kind: String
    let name: String
    let category: FXCategory
    let symbol: String
    let blurb: String
    let params: [FXParam]
    let render: (_ image: CIImage, _ v: FXValues, _ time: Double, _ box: CGRect) -> CIImage
}

/// Los valores de un efecto: lo que tiene el clip, y el valor por defecto en lo que falte.
struct FXValues {
    let defs: [FXParam]
    let stored: [String: Double]
    subscript(_ key: String) -> Double {
        if let v = stored[key] { return v }
        return defs.first { $0.key == key }?.def ?? 0
    }
}

enum FXLibrary {
    static let amountKey = "amount"
    static let amountParam = FXParam(key: amountKey, label: "Amount", range: 0...100, def: 100, unit: .percent, symbol: "circle.lefthalf.striped.horizontal")

    static func def(_ kind: String) -> FXDef? { byKind[kind] }
    private static let byKind: [String: FXDef] = Dictionary(uniqueKeysWithValues: all.map { ($0.kind, $0) })

    static func newInstance(_ kind: String) -> FXInstance? {
        guard let d = def(kind) else { return nil }
        var v: [String: Double] = [:]
        for p in d.params { v[p.key] = p.def }
        return FXInstance(kind: kind, values: v)
    }

    /// Dibuja un efecto sobre la imagen de un clip. Siempre devuelve la extensión de entrada y deja transparente lo que
    /// ya lo era (las barras de un clip más pequeño que el cuadro).
    static func apply(_ inst: FXInstance, to image: CIImage, time: Double) -> CIImage {
        guard inst.on, let d = def(inst.kind) else { return image }
        let box = image.extent
        guard !box.isInfinite, !box.isEmpty else { return image }
        var out = d.render(image, FXValues(defs: d.params, stored: inst.values), time, box).cropped(to: box)
        let amount = (inst.values[amountKey] ?? 100).clamped01x100
        if amount < 99.5 {
            out = image.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: out, kCIInputTimeKey: amount / 100,
            ]).cropped(to: box)
        }
        return out.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: image])
    }

    static func apply(_ list: [FXInstance], to image: CIImage, time: Double) -> CIImage {
        list.reduce(image) { apply($1, to: $0, time: time) }
    }

    // MARK: - Ayudas

    static func short(_ box: CGRect) -> Double { Double(min(box.width, box.height)) }
    private static func mid(_ box: CGRect) -> CIVector { CIVector(x: box.midX, y: box.midY) }
    private static func gray(_ g: Double) -> CIColor { CIColor(red: g, green: g, blue: g) }

    private static func blur(_ image: CIImage, sigma: Double, box: CGRect) -> CIImage {
        guard sigma > 0.05 else { return image }
        return image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigma]).cropped(to: box)
    }

    private static func gain(_ image: CIImage, _ k: Double, bias: Double = 0) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
        ])
    }

    private static func hash(_ x: Double) -> Double {
        let v = sin(x * 12.9898) * 43758.5453
        return v - floor(v)
    }

    private static func color(hue: Double, sat: Double, bri: Double) -> CIColor {
        // HSB a RGB sin AppKit, para que el catálogo se pueda probar aparte.
        let h = (hue / 60).truncatingRemainder(dividingBy: 6), c = bri * sat
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = bri - c
        let (r, g, b): (Double, Double, Double)
        switch Int(h) {
        case 0: (r, g, b) = (c, x, 0)
        case 1: (r, g, b) = (x, c, 0)
        case 2: (r, g, b) = (0, c, x)
        case 3: (r, g, b) = (0, x, c)
        case 4: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        return CIColor(red: r + m, green: g + m, blue: b + m)
    }

    /// Mapa de desplazamiento: gris medio sin desplazar; `k` cuánto se aparta de él.
    private static func displace(_ image: CIImage, map: CIImage, scale: Double, box: CGRect) -> CIImage {
        image.clampedToExtent().applyingFilter("CIDisplacementDistortion", parameters: [
            "inputDisplacementImage": map, kCIInputScaleKey: scale,
        ]).cropped(to: box)
    }

    // MARK: - Catálogo

    /// Los portados en la primera tanda, más los de `FXLibraryDeathcore` (la segunda tanda, con la matemática de
    /// los shaders de Deathcore). El catálogo entero se lee desde un solo sitio, así que añadir una entrada lo
    /// ofrece el panel Effects, el Inspector y el MCP.
    static let all: [FXDef] = core + FXLibraryDeathcore.defs
    static let core: [FXDef] = [
        // ---- Blur & Sharpen
        FXDef(kind: "gaussianBlur", name: "Gaussian Blur", category: .blur, symbol: "aqi.medium", blurb: "Soft, even blur.",
              params: [FXParam(key: "radius", label: "Radius", range: 0...100, def: 20)],
              render: { img, v, _, box in blur(img, sigma: v["radius"] / 100 * short(box) * 0.05, box: box) }),

        FXDef(kind: "directionalBlur", name: "Directional Blur", category: .blur, symbol: "wind", blurb: "Motion streak in one direction.",
              params: [FXParam(key: "length", label: "Length", range: 0...100, def: 35),
                       FXParam(key: "angle", label: "Angle", range: -180...180, def: 0, unit: .degrees, symbol: "rotate.right")],
              render: { img, v, _, box in
                  img.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                      kCIInputRadiusKey: v["length"] / 100 * Double(box.width) * 0.06,
                      kCIInputAngleKey: v["angle"] * .pi / 180,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "dreamBlur", name: "Dream Blur", category: .blur, symbol: "cloud", blurb: "Soft focus with a luminous haze.",
              params: [FXParam(key: "radius", label: "Softness", range: 0...100, def: 40),
                       FXParam(key: "glow", label: "Glow", range: 0...100, def: 50, symbol: "sun.max")],
              render: { img, v, _, box in
                  let soft = blur(img, sigma: v["radius"] / 100 * short(box) * 0.04, box: box)
                  // La mitad de la imagen se funde con su versión borrosa, y encima va un velo de luz.
                  let hazy = img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: soft, kCIInputTimeKey: 0.55])
                  return gain(soft, v["glow"] / 100 * 0.45).applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: hazy])
              }),

        FXDef(kind: "sharpen", name: "Sharpen", category: .blur, symbol: "triangle", blurb: "Crisper edges and detail.",
              params: [FXParam(key: "strength", label: "Strength", range: 0...100, def: 50)],
              render: { img, v, _, box in
                  img.applyingFilter("CIUnsharpMask", parameters: [
                      kCIInputRadiusKey: max(1, short(box) * 0.003), kCIInputIntensityKey: v["strength"] / 100 * 2.2,
                  ])
              }),

        FXDef(kind: "lensBlur", name: "Lens Blur", category: .blur, symbol: "camera.aperture", blurb: "Keeps the centre sharp, defocuses the edges.",
              params: [FXParam(key: "focus", label: "Focus size", range: 0...100, def: 35),
                       FXParam(key: "blur", label: "Blur", range: 0...100, def: 45)],
              render: { img, v, _, box in
                  let focusR = v["focus"] / 100 * short(box) * 0.5
                  let mask = CIFilter(name: "CIRadialGradient", parameters: [
                      "inputCenter": mid(box), "inputRadius0": focusR, "inputRadius1": focusR + short(box) * 0.4,
                      "inputColor0": gray(0), "inputColor1": gray(1),
                  ])?.outputImage?.cropped(to: box)
                  guard let mask else { return img }
                  return img.clampedToExtent().applyingFilter("CIMaskedVariableBlur", parameters: [
                      "inputMask": mask, kCIInputRadiusKey: min(100, v["blur"] / 100 * short(box) * 0.04),
                  ]).cropped(to: box)
              }),

        // ---- Light & Glow
        FXDef(kind: "glow", name: "Glow", category: .light, symbol: "sun.max", blurb: "Bright areas bloom softly.",
              params: [FXParam(key: "radius", label: "Radius", range: 0...100, def: 35),
                       FXParam(key: "intensity", label: "Intensity", range: 0...100, def: 60)],
              render: { img, v, _, box in
                  img.clampedToExtent().applyingFilter("CIBloom", parameters: [
                      kCIInputRadiusKey: max(0.5, v["radius"] / 100 * short(box) * 0.06), kCIInputIntensityKey: v["intensity"] / 100 * 2,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "neonOutline", name: "Neon Outline", category: .light, symbol: "pencil.and.outline", blurb: "Glowing coloured edges on a darkened picture.",
              params: [FXParam(key: "hue", label: "Colour", range: 0...360, def: 78, unit: .degrees, symbol: "paintpalette"),
                       FXParam(key: "edges", label: "Edges", range: 0...100, def: 60),
                       FXParam(key: "glow", label: "Glow", range: 0...100, def: 55, symbol: "sun.max")],
              render: { img, v, _, box in
                  let c = color(hue: v["hue"], sat: 0.9, bri: 1)
                  let g = 2.2
                  let edges = img.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 1 + v["edges"] / 100 * 9])
                      .applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: c.red * g / 3, y: c.red * g / 3, z: c.red * g / 3, w: 0),
                          "inputGVector": CIVector(x: c.green * g / 3, y: c.green * g / 3, z: c.green * g / 3, w: 0),
                          "inputBVector": CIVector(x: c.blue * g / 3, y: c.blue * g / 3, z: c.blue * g / 3, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      ])
                  let lit = edges.clampedToExtent().applyingFilter("CIBloom", parameters: [
                      kCIInputRadiusKey: max(1, v["glow"] / 100 * short(box) * 0.03), kCIInputIntensityKey: v["glow"] / 100 * 2,
                  ]).cropped(to: box)
                  return lit.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: gain(img, 0.22)])
              }),

        FXDef(kind: "lightSweep", name: "Light Sweep", category: .light, symbol: "light.max", blurb: "A band of light that glides across the picture.",
              params: [FXParam(key: "speed", label: "Speed", range: 1...100, def: 35, symbol: "speedometer"),
                       FXParam(key: "width", label: "Width", range: 5...100, def: 30),
                       FXParam(key: "intensity", label: "Intensity", range: 0...100, def: 65),
                       FXParam(key: "angle", label: "Angle", range: -90...90, def: 25, unit: .degrees, symbol: "rotate.right")],
              render: { img, v, t, box in
                  let rad = v["angle"] * .pi / 180
                  let dir = CGPoint(x: cos(rad), y: sin(rad))
                  let half = 0.5 * (abs(dir.x) * Double(box.width) + abs(dir.y) * Double(box.height))
                  let travel = (t * v["speed"] / 40).truncatingRemainder(dividingBy: 1.6) - 0.3     // de -0,3 a 1,3
                  let s = (travel - 0.5) * 2 * half
                  let c = CGPoint(x: Double(box.midX) + Double(dir.x) * s, y: Double(box.midY) + Double(dir.y) * s)
                  let w = max(4, v["width"] / 100 * half * 1.2)
                  func at(_ d: Double) -> CIVector { CIVector(x: c.x + Double(dir.x) * d, y: c.y + Double(dir.y) * d) }
                  func ramp(_ a: Double, _ b: Double, _ c0: Double, _ c1: Double) -> CIImage? {
                      CIFilter(name: "CILinearGradient", parameters: [
                          "inputPoint0": at(a), "inputColor0": gray(c0), "inputPoint1": at(b), "inputColor1": gray(c1),
                      ])?.outputImage
                  }
                  guard let up = ramp(-w, 0, 0, 1), let down = ramp(0, w, 1, 0) else { return img }
                  let band = gain(up.applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: down]).cropped(to: box), v["intensity"] / 100)
                  return band.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img])
              }),

        FXDef(kind: "edgeDetect", name: "Edge Detect", category: .light, symbol: "scribble", blurb: "Outlines of everything in the picture.",
              params: [FXParam(key: "strength", label: "Strength", range: 0...100, def: 45)],
              render: { img, v, _, _ in img.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 0.5 + v["strength"] / 100 * 9]) }),

        // ---- Distort
        FXDef(kind: "bulge", name: "Bulge", category: .distort, symbol: "circle.circle", blurb: "Swells or pinches the centre.",
              params: [FXParam(key: "strength", label: "Strength", range: -100...100, def: 55),
                       FXParam(key: "radius", label: "Radius", range: 5...100, def: 55)],
              render: { img, v, _, box in
                  img.clampedToExtent().applyingFilter("CIBumpDistortion", parameters: [
                      kCIInputCenterKey: mid(box), kCIInputRadiusKey: v["radius"] / 100 * short(box) * 0.8, kCIInputScaleKey: v["strength"] / 100,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "twirl", name: "Twirl", category: .distort, symbol: "tornado", blurb: "Spins the picture around its centre.",
              params: [FXParam(key: "angle", label: "Angle", range: -720...720, def: 120, unit: .degrees, symbol: "rotate.right"),
                       FXParam(key: "radius", label: "Radius", range: 5...100, def: 60)],
              render: { img, v, _, box in
                  img.clampedToExtent().applyingFilter("CITwirlDistortion", parameters: [
                      kCIInputCenterKey: mid(box), kCIInputRadiusKey: v["radius"] / 100 * short(box) * 0.9, kCIInputAngleKey: v["angle"] * .pi / 180,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "waveWarp", name: "Wave Warp", category: .distort, symbol: "water.waves", blurb: "The picture ripples like a flag.",
              params: [FXParam(key: "strength", label: "Strength", range: 0...100, def: 50),
                       FXParam(key: "length", label: "Wavelength", range: 5...100, def: 30),
                       FXParam(key: "speed", label: "Speed", range: 0...100, def: 30, symbol: "speedometer")],
              render: { img, v, t, box in
                  let wl = max(12, v["length"] / 100 * Double(box.width) * 0.6)
                  let shift = t * v["speed"] / 100 * wl * 1.5
                  guard let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
                      "inputCenter": CIVector(x: 0, y: 0), "inputColor0": gray(0), "inputColor1": gray(1),
                      "inputWidth": wl / 2, "inputSharpness": 1,
                  ])?.outputImage else { return img }
                  // Bandas duras, suavizadas: una onda continua entre 0 y 1 (con nitidez 0 el generador sale gris liso).
                  // Las bandas van en diagonal: con un mapa que sólo cambia en x los bordes verticales se desplazarían enteros y no se vería onda.
                  let tilted = CGAffineTransform(translationX: shift, y: 0).concatenating(CGAffineTransform(rotationAngle: .pi * 0.22))
                  let map = blur(stripes.transformed(by: tilted).cropped(to: box.insetBy(dx: -wl, dy: -wl)),
                                 sigma: wl * 0.18, box: box)
                  return displace(img, map: map, scale: v["strength"] / 100 * short(box) * 0.45, box: box)
              }),

        FXDef(kind: "heatHaze", name: "Heat Haze", category: .distort, symbol: "thermometer.sun", blurb: "Shimmering air, like heat over asphalt.",
              params: [FXParam(key: "strength", label: "Strength", range: 0...100, def: 35),
                       FXParam(key: "scale", label: "Scale", range: 1...100, def: 40),
                       FXParam(key: "speed", label: "Speed", range: 0...100, def: 50, symbol: "speedometer")],
              render: { img, v, t, box in
                  guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return img }
                  let moved = noise.transformed(by: CGAffineTransform(translationX: 0, y: t * v["speed"] * 6))
                      .cropped(to: box)
                  let softened = blur(moved, sigma: max(2, v["scale"] / 100 * short(box) * 0.04), box: box)
                  // El ruido borroso queda cerca del gris medio: se estira para que el desplazamiento se note.
                  let map = gain(softened, 5, bias: -2)
                  return displace(img, map: map, scale: v["strength"] / 100 * short(box) * 0.16, box: box)
              }),

        FXDef(kind: "kaleidoscope", name: "Kaleidoscope", category: .distort, symbol: "seal", blurb: "Mirrored wedges around the centre.",
              params: [FXParam(key: "count", label: "Segments", range: 2...24, def: 6, unit: .count, symbol: "number"),
                       FXParam(key: "angle", label: "Angle", range: -180...180, def: 0, unit: .degrees, symbol: "rotate.right")],
              render: { img, v, t, box in
                  img.clampedToExtent().applyingFilter("CIKaleidoscope", parameters: [
                      "inputCount": v["count"].rounded(), kCIInputCenterKey: mid(box), kCIInputAngleKey: v["angle"] * .pi / 180,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "motionTile", name: "Motion Tile", category: .distort, symbol: "square.grid.2x2", blurb: "Repeats the picture in a grid, optionally scrolling.",
              params: [FXParam(key: "tiles", label: "Tiles", range: 1...8, def: 2, unit: .count, symbol: "number"),
                       FXParam(key: "scroll", label: "Scroll", range: -100...100, def: 0, symbol: "arrow.left.arrow.right")],
              render: { img, v, t, box in
                  let n = max(1, v["tiles"].rounded())
                  guard n > 1 else { return img }
                  let small = img.transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY)
                      .concatenating(CGAffineTransform(scaleX: 1 / n, y: 1 / n))
                      .concatenating(CGAffineTransform(translationX: box.minX, y: box.minY)))
                  let tw = Double(box.width) / n, th = Double(box.height) / n
                  let dx = (t * v["scroll"] / 100 * tw).truncatingRemainder(dividingBy: tw)
                  // Copias a mano (en vez de CIAffineTile): una columna de más a la izquierda cubre el desplazamiento.
                  var out = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: box)
                  for row in 0..<Int(n) {
                      for col in -1..<Int(n) {
                          out = small.transformed(by: CGAffineTransform(translationX: dx + Double(col) * tw, y: Double(row) * th)).composited(over: out)
                      }
                  }
                  return out.cropped(to: box)
              }),

        // ---- Stylize
        FXDef(kind: "brushStrokes", name: "Brush Strokes", category: .stylize, symbol: "paintbrush.pointed", blurb: "Flattened, painted look.",
              params: [FXParam(key: "size", label: "Brush size", range: 0...100, def: 45),
                       FXParam(key: "flatten", label: "Flatten colour", range: 0...100, def: 35)],
              render: { img, v, _, box in
                  // La mediana alisa dentro de las formas y respeta los bordes; se repite según el tamaño del pincel.
                  var out = img
                  let passes = 1 + Int(v["size"] / 100 * 4)
                  for _ in 0..<passes { out = out.clampedToExtent().applyingFilter("CIMedianFilter").cropped(to: box) }
                  out = out.applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: max(1.5, short(box) * 0.004), kCIInputIntensityKey: 1.1])
                  if v["flatten"] > 3 {
                      out = out.applyingFilter("CIColorPosterize", parameters: ["inputLevels": 32 - v["flatten"] / 100 * 26])
                  }
                  return out
              }),

        // ---- Retro
        FXDef(kind: "crtTV", name: "CRT TV", category: .retro, symbol: "tv", blurb: "Curved tube, scanlines and colour fringing.",
              params: [FXParam(key: "scan", label: "Scanlines", range: 0...100, def: 55),
                       FXParam(key: "curve", label: "Curvature", range: 0...100, def: 30),
                       FXParam(key: "fringe", label: "Colour fringe", range: 0...100, def: 25)],
              render: { img, v, t, box in
                  var out = img
                  if v["curve"] > 0 {
                      out = out.clampedToExtent().applyingFilter("CIBumpDistortion", parameters: [
                          kCIInputCenterKey: mid(box), kCIInputRadiusKey: Double(hypot(box.width, box.height)) * 0.55,
                          kCIInputScaleKey: -v["curve"] / 100 * 0.35,
                      ]).cropped(to: box)
                  }
                  out = StylizeEffects.apply(out, Stylize(vignette: 35, aberration: v["fringe"] / 100 * 40), time: t)
                  if v["scan"] > 0, let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
                      "inputCenter": CIVector(x: 0, y: 0), "inputColor0": gray(1), "inputColor1": gray(1 - v["scan"] / 100 * 0.6),
                      "inputWidth": max(1, short(box) * 0.0022), "inputSharpness": 0.6,
                  ])?.outputImage {
                      let lines = stripes.transformed(by: CGAffineTransform(rotationAngle: .pi / 2)).cropped(to: box)
                      out = lines.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: out]).cropped(to: box)
                  }
                  return out
              }),

        FXDef(kind: "oldFilm", name: "Old Film", category: .retro, symbol: "film", blurb: "Sepia, grain, flicker and dark corners.",
              params: [FXParam(key: "sepia", label: "Sepia", range: 0...100, def: 65),
                       FXParam(key: "grain", label: "Grain", range: 0...100, def: 45),
                       FXParam(key: "flicker", label: "Flicker", range: 0...100, def: 35),
                       FXParam(key: "vignette", label: "Vignette", range: 0...100, def: 45)],
              render: { img, v, t, box in
                  let toned = img.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: v["sepia"] / 100])
                  let level = 1 + (hash(floor(t * 18)) - 0.5) * v["flicker"] / 100 * 0.5
                  return StylizeEffects.apply(gain(toned, level), Stylize(vignette: v["vignette"], grain: v["grain"]), time: t)
              }),

        FXDef(kind: "bleachBypass", name: "Bleach Bypass", category: .retro, symbol: "circle.lefthalf.filled.righthalf.striped.horizontal", blurb: "Silvery, high-contrast film process.",
              params: [FXParam(key: "contrast", label: "Contrast", range: 0...100, def: 50)],
              render: { img, v, _, _ in
                  let mono = img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
                  let strong = mono.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: img])
                  let mixed = img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: strong, kCIInputTimeKey: 0.55])
                  return mixed.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.7, kCIInputContrastKey: 1 + v["contrast"] / 100 * 0.25])
              }),

        // ---- Color
        FXDef(kind: "blackWhite", name: "Black & White", category: .color, symbol: "circle.lefthalf.filled", blurb: "Removes the colour.",
              params: [FXParam(key: "contrast", label: "Contrast", range: -50...100, def: 15)],
              render: { img, v, _, _ in
                  img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0, kCIInputContrastKey: 1 + v["contrast"] / 100 * 0.6])
              }),

        FXDef(kind: "invert", name: "Invert", category: .color, symbol: "circle.righthalf.filled.inverse", blurb: "Turns the picture into its negative.",
              params: [],
              render: { img, _, _, _ in img.applyingFilter("CIColorInvert") }),

        FXDef(kind: "channelMixer", name: "Channel Mixer", category: .color, symbol: "slider.horizontal.3", blurb: "Each output colour from a mix of the inputs.",
              params: [FXParam(key: "rr", label: "Red ← Red", range: -200...200, def: 100, unit: .percent),
                       FXParam(key: "rg", label: "Red ← Green", range: -200...200, def: 0, unit: .percent),
                       FXParam(key: "rb", label: "Red ← Blue", range: -200...200, def: 0, unit: .percent),
                       FXParam(key: "gr", label: "Green ← Red", range: -200...200, def: 0, unit: .percent),
                       FXParam(key: "gg", label: "Green ← Green", range: -200...200, def: 100, unit: .percent),
                       FXParam(key: "gb", label: "Green ← Blue", range: -200...200, def: 0, unit: .percent),
                       FXParam(key: "br", label: "Blue ← Red", range: -200...200, def: 0, unit: .percent),
                       FXParam(key: "bg", label: "Blue ← Green", range: -200...200, def: 0, unit: .percent),
                       FXParam(key: "bb", label: "Blue ← Blue", range: -200...200, def: 100, unit: .percent)],
              render: { img, v, _, _ in
                  img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: v["rr"] / 100, y: v["rg"] / 100, z: v["rb"] / 100, w: 0),
                      "inputGVector": CIVector(x: v["gr"] / 100, y: v["gg"] / 100, z: v["gb"] / 100, w: 0),
                      "inputBVector": CIVector(x: v["br"] / 100, y: v["bg"] / 100, z: v["bb"] / 100, w: 0),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                  ])
              }),

        FXDef(kind: "duoTone", name: "Duo Tone", category: .color, symbol: "circle.hexagongrid", blurb: "Two colours, one for shadows and one for lights.",
              params: [FXParam(key: "shadow", label: "Shadows", range: 0...360, def: 270, unit: .degrees, symbol: "moon"),
                       FXParam(key: "light", label: "Lights", range: 0...360, def: 78, unit: .degrees, symbol: "sun.max")],
              render: { img, v, _, _ in
                  img.applyingFilter("CIFalseColor", parameters: [
                      "inputColor0": color(hue: v["shadow"], sat: 0.85, bri: 0.28),
                      "inputColor1": color(hue: v["light"], sat: 0.7, bri: 1),
                  ])
              }),
    ]
}

extension Double {
    var clamped01x100: Double { min(100, max(0, self)) }
}
