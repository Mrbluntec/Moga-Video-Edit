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
    /// MOGA: el catálogo por tipo. Se arma a mano y no con `Dictionary(uniqueKeysWithValues:)`: esa
    /// inicialización peta (EXC_BREAKPOINT) si hay dos efectos con el mismo tipo, y un duplicado
    /// mataba la app al abrir el panel de efectos (pasó el 2026-12-05: tres caídas seguidas).
    /// Aquí se queda el primero y no se cae nadie.
    private static let byKind: [String: FXDef] = {
        var d: [String: FXDef] = [:]
        for f in all where d[f.kind] == nil { d[f.kind] = f }
        return d
    }()

    static func newInstance(_ kind: String) -> FXInstance? {
        guard let d = def(kind) else { return nil }
        var v: [String: Double] = [:]
        for p in d.params { v[p.key] = p.def }
        return FXInstance(kind: kind, values: v)
    }

    /// Dibuja un efecto sobre la imagen de un clip. Siempre devuelve la extensión de entrada.
    ///
    /// MOGA: el efecto conserva SU alfa, como en After Effects: un desenfoque extiende la capa y una
    /// sombra aparece detrás de ella. Antes el resultado se multiplicaba por el alfa original
    /// (`CISourceInCompositing`), y eso recortaba justo lo que el efecto hace: la sombra de una capa con
    /// canal alfa salía invisible (medido: cambio 0,00). Las barras de un clip más pequeño que el cuadro
    /// no se pierden: están fuera de la extensión de la imagen, así que el recorte la deja intacta.
    static func apply(_ inst: FXInstance, to image: CIImage, time: Double) -> CIImage {
        guard inst.on, let d = def(inst.kind) else { return image }
        let box = image.extent
        guard !box.isInfinite, !box.isEmpty else { return image }
        var out = d.render(image, FXValues(defs: d.params, stored: inst.values), time, box)
        // MOGA: el efecto puede salirse de la imagen (una sombra va detrás, un desenfoque se
        // extiende), así que el recorte es el de la unión de las dos, no el de la imagen.
        out = out.cropped(to: destino(of: out, and: box))
        let amount = (inst.values[amountKey] ?? 100).clamped01x100
        if amount < 99.5 {
            out = image.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: out, kCIInputTimeKey: amount / 100,
            ]).cropped(to: destino(of: out, and: box))
        }
        return out
    }

    /// La caja donde puede quedar el resultado: la imagen y lo que el efecto haya añadido fuera de ella.
    private static func destino(of out: CIImage, and box: CGRect) -> CGRect {
        let e = out.extent
        guard !e.isInfinite, !e.isEmpty, e.width < 1e5, e.height < 1e5 else { return box }
        return box.union(e)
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

        FXDef(kind: "radialBlur", name: "CC Radial Blur", category: .blur, symbol: "rays", blurb: "After Effects-style zoom blur radiating from a focal point.",
              params: [FXParam(key: "amount", label: "Amount", range: 0...100, def: 35),
                       FXParam(key: "centerX", label: "Center X", range: 0...100, def: 50, unit: .percent),
                       FXParam(key: "centerY", label: "Center Y", range: 0...100, def: 50, unit: .percent)],
              render: { img, v, _, box in
                  let cx = box.minX + box.width * (v["centerX"] / 100)
                  let cy = box.minY + box.height * (1 - v["centerY"] / 100)
                  let amt = v["amount"] / 100 * short(box) * 0.055
                  guard amt > 0.1 else { return img }
                  return img.clampedToExtent().applyingFilter("CIZoomBlur", parameters: [
                      kCIInputCenterKey: CIVector(x: cx, y: cy),
                      kCIInputAmountKey: amt,
                  ]).cropped(to: box)
              }),

        // ---- Light & Glow
        FXDef(kind: "deepGlow", name: "Deep Glow", category: .light, symbol: "sparkles", blurb: "Physically based multi-octave inverse-square glow (Deathcore / After Effects style).",
              params: [FXParam(key: "radius", label: "Radius", range: 1...300, def: 85),
                       FXParam(key: "exposure", label: "Exposure", range: 0...300, def: 100, unit: .percent),
                       FXParam(key: "threshold", label: "Threshold", range: 0...95, def: 25, unit: .percent),
                       FXParam(key: "aspect", label: "Aspect Ratio", range: -100...100, def: 0),
                       FXParam(key: "tint", label: "Tint Hue", range: 0...360, def: 210, unit: .degrees, symbol: "paintpalette"),
                       FXParam(key: "tintAmount", label: "Tint Amount", range: 0...100, def: 0, unit: .percent),
                       FXParam(key: "chroma", label: "Chromatic", range: 0...100, def: 0, unit: .percent)],
              render: { img, v, _, box in
                  let exp = v["exposure"] / 100
                  guard exp > 0.005 else { return img }
                  let thresh = min(0.95, max(0, v["threshold"] / 100))
                  let inv = 1.0 / max(0.05, 1.0 - thresh)
                  var bright = img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: inv, y: 0, z: 0, w: 0),
                      "inputGVector": CIVector(x: 0, y: inv, z: 0, w: 0),
                      "inputBVector": CIVector(x: 0, y: 0, z: inv, w: 0),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      "inputBiasVector": CIVector(x: -thresh * inv, y: -thresh * inv, z: -thresh * inv, w: 0),
                  ]).applyingFilter("CIColorClamp", parameters: [
                      "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputMaxComponents": CIVector(x: 4, y: 4, z: 4, w: 1),
                  ])
                  let tintAmt = v["tintAmount"] / 100
                  if tintAmt > 0.005 {
                      let tc = color(hue: v["tint"], sat: 0.9, bri: 1.0)
                      let mr = 1.0 + (Double(tc.red) - 1.0) * tintAmt
                      let mg = 1.0 + (Double(tc.green) - 1.0) * tintAmt
                      let mb = 1.0 + (Double(tc.blue) - 1.0) * tintAmt
                      bright = bright.applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: mr, y: 0, z: 0, w: 0),
                          "inputGVector": CIVector(x: 0, y: mg, z: 0, w: 0),
                          "inputBVector": CIVector(x: 0, y: 0, z: mb, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      ])
                  }
                  let baseR = max(1.0, (v["radius"] / 100) * short(box) * 0.032)
                  let asp = v["aspect"] / 100
                  let sx: CGFloat = asp >= 0 ? CGFloat(1.0 + asp * 2.2) : CGFloat(1.0 / (1.0 - asp * 2.2))
                  let sy: CGFloat = asp < 0 ? CGFloat(1.0 - asp * 2.2) : CGFloat(1.0 / (1.0 + asp * 2.2))
                  let octaves: [(mult: Double, weight: Double)] = [
                      (0.18, 0.42), (0.42, 0.28), (0.95, 0.19), (2.0, 0.12), (4.0, 0.07)
                  ]
                  var acc: CIImage?
                  for oct in octaves {
                      let r = min(220, baseR * oct.mult)
                      var pass = bright.clampedToExtent()
                      if abs(asp) > 0.02 {
                          pass = pass
                              .transformed(by: CGAffineTransform(scaleX: 1.0 / sx, y: 1.0 / sy))
                              .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: r])
                              .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                      } else {
                          pass = pass.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: r])
                      }
                      let weighted = gain(pass.cropped(to: box), oct.weight * exp)
                      acc = acc.map { weighted.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? weighted
                  }
                  guard var halo = acc else { return img }
                  let chroma = v["chroma"] / 100
                  if chroma > 0.01 {
                      let shift = chroma * short(box) * 0.012
                      let rCh = halo.transformed(by: CGAffineTransform(translationX: shift, y: 0))
                          .applyingFilter("CIColorMatrix", parameters: [
                              "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                              "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                              "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                              "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                          ])
                      let gCh = halo.applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                          "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                          "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      ])
                      let bCh = halo.transformed(by: CGAffineTransform(translationX: -shift, y: 0))
                          .applyingFilter("CIColorMatrix", parameters: [
                              "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                              "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                              "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                              "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                          ])
                      halo = rCh
                          .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: gCh])
                          .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: bCh])
                          .cropped(to: box)
                  }
                  return halo.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img]).cropped(to: box)
              }),

        FXDef(kind: "lightWrap", name: "Light Wrap", category: .light, symbol: "sun.haze", blurb: "Wraps soft rim light around alpha edges for seamless compositing.",
              params: [FXParam(key: "intensity", label: "Intensity", range: 0...100, def: 55, unit: .percent),
                       FXParam(key: "width", label: "Width", range: 1...100, def: 35),
                       FXParam(key: "hue", label: "Colour", range: 0...360, def: 40, unit: .degrees, symbol: "paintpalette"),
                       FXParam(key: "saturation", label: "Saturation", range: 0...100, def: 25, unit: .percent)],
              render: { img, v, _, box in
                  let strength = v["intensity"] / 100
                  guard strength > 0.005 else { return img }
                  let invAlpha = img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                      "inputGVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                      "inputBVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 1),
                  ])
                  let rad = max(1, v["width"] / 100 * short(box) * 0.04)
                  let blurred = invAlpha.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: rad]).cropped(to: box)
                  let tint = color(hue: v["hue"], sat: v["saturation"] / 100, bri: 1.0)
                  let tinted = blurred.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: Double(tint.red) * strength, y: 0, z: 0, w: 0),
                      "inputGVector": CIVector(x: 0, y: Double(tint.green) * strength, z: 0, w: 0),
                      "inputBVector": CIVector(x: 0, y: 0, z: Double(tint.blue) * strength, w: 0),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                  ])
                  let masked = tinted.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: img])
                  return masked.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img]).cropped(to: box)
              }),

        FXDef(kind: "lightRays", name: "CC Light Rays", category: .light, symbol: "sun.max.trianglebadge.exclamationmark", blurb: "Volumetric rays bursting from bright areas around a point.",
              params: [FXParam(key: "intensity", label: "Intensity", range: 0...100, def: 65, unit: .percent),
                       FXParam(key: "radius", label: "Radius", range: 5...100, def: 45),
                       FXParam(key: "centerX", label: "Center X", range: 0...100, def: 50, unit: .percent),
                       FXParam(key: "centerY", label: "Center Y", range: 0...100, def: 50, unit: .percent)],
              render: { img, v, _, box in
                  let inten = v["intensity"] / 100
                  guard inten > 0.005 else { return img }
                  let cx = box.minX + box.width * (v["centerX"] / 100)
                  let cy = box.minY + box.height * (1 - v["centerY"] / 100)
                  let bright = img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: 1.8, y: 0, z: 0, w: 0),
                      "inputGVector": CIVector(x: 0, y: 1.8, z: 0, w: 0),
                      "inputBVector": CIVector(x: 0, y: 0, z: 1.8, w: 0),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      "inputBiasVector": CIVector(x: -0.6, y: -0.6, z: -0.6, w: 0),
                  ]).applyingFilter("CIColorClamp")
                  let rays = bright.clampedToExtent().applyingFilter("CIZoomBlur", parameters: [
                      kCIInputCenterKey: CIVector(x: cx, y: cy),
                      kCIInputAmountKey: v["radius"] / 100 * short(box) * 0.09,
                  ]).cropped(to: box)
                  return gain(rays, inten * 1.15).applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img]).cropped(to: box)
              }),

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

        FXDef(kind: "tritone", name: "Tritone", category: .color, symbol: "swatchpalette", blurb: "After Effects Tritone: maps shadows, midtones and highlights to 3 colours.",
              params: [FXParam(key: "shadows", label: "Shadows", range: 0...360, def: 245, unit: .degrees),
                       FXParam(key: "midtones", label: "Midtones", range: 0...360, def: 315, unit: .degrees),
                       FXParam(key: "highlights", label: "Highlights", range: 0...360, def: 48, unit: .degrees),
                       FXParam(key: "blend", label: "Blend", range: 0...100, def: 100, unit: .percent)],
              render: { img, v, _, box in
                  let b = v["blend"] / 100
                  guard b > 0.005 else { return img }
                  let shadowCol = color(hue: v["shadows"], sat: 0.85, bri: 0.22)
                  let midCol = color(hue: v["midtones"], sat: 0.75, bri: 0.62)
                  let hiCol = color(hue: v["highlights"], sat: 0.55, bri: 1.0)
                  let lowHalf = img.applyingFilter("CIFalseColor", parameters: ["inputColor0": shadowCol, "inputColor1": midCol])
                  let hiHalf = img.applyingFilter("CIFalseColor", parameters: ["inputColor0": midCol, "inputColor1": hiCol])
                  let luma = img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
                  let tri = hiHalf.applyingFilter("CIBlendWithMask", parameters: [
                      kCIInputBackgroundImageKey: lowHalf,
                      kCIInputMaskImageKey: luma,
                  ]).cropped(to: box)
                  return b >= 0.995 ? tri : img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: tri, kCIInputTimeKey: b]).cropped(to: box)
              }),

        FXDef(kind: "threshold", name: "Threshold", category: .color, symbol: "circle.lefthalf.striped.horizontal", blurb: "Converts the image to crisp high-contrast black and white.",
              params: [FXParam(key: "level", label: "Level", range: 0...100, def: 50, unit: .percent)],
              render: { img, v, _, box in
                  img.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": v["level"] / 100]).cropped(to: box)
              }),

        // ---- After Effects Stylize & Distort Essentials
        FXDef(kind: "dropShadow", name: "Drop Shadow", category: .stylize, symbol: "shadow", blurb: "After Effects Drop Shadow: directional soft shadow behind alpha layers.",
              params: [FXParam(key: "opacity", label: "Opacity", range: 0...100, def: 65, unit: .percent),
                       FXParam(key: "angle", label: "Direction", range: -180...180, def: 135, unit: .degrees, symbol: "rotate.right"),
                       FXParam(key: "distance", label: "Distance", range: 0...200, def: 22),
                       FXParam(key: "softness", label: "Softness", range: 0...100, def: 25)],
              render: { img, v, _, box in
                  let op = v["opacity"] / 100
                  guard op > 0.005 else { return img }
                  let rad = v["angle"] * .pi / 180
                  let dist = v["distance"] * (short(box) / 1080.0)
                  let dx = cos(rad) * dist
                  let dy = -sin(rad) * dist
                  let silhouette = img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: op),
                  ]).transformed(by: CGAffineTransform(translationX: dx, y: dy))
                  let blurR = v["softness"] * (short(box) / 1080.0) * 0.45
                  let shadow = blurR > 0.2
                      ? silhouette.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurR])
                      : silhouette
                  // MOGA: sin recortar: la sombra va DETRÁS de la capa y cae fuera de su cuadro (si se
                  // recorta aquí, no se ve nunca: medido, cambio 0,00). El recorte final, en `apply`,
                  // es el de la unión de las dos cajas.
                  return img.composited(over: shadow)
              }),

        FXDef(kind: "chromaticAberration", name: "Chromatic Aberration", category: .distort, symbol: "camera.filters", blurb: "Splits red and blue channels for optical prism fringes.",
              params: [FXParam(key: "amount", label: "Amount", range: 0...100, def: 28),
                       FXParam(key: "angle", label: "Angle", range: -180...180, def: 0, unit: .degrees, symbol: "rotate.right")],
              render: { img, v, _, box in
                  let px = v["amount"] / 100 * short(box) * 0.025
                  guard px > 0.1 else { return img }
                  let rad = v["angle"] * .pi / 180
                  let dx = cos(rad) * px, dy = sin(rad) * px
                  let r = img.clampedToExtent().transformed(by: CGAffineTransform(translationX: dx, y: dy))
                      .applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                          "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                          "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      ])
                  let g = img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                      "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                  ])
                  let b = img.clampedToExtent().transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
                      .applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                          "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                          "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      ])
                  return r.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: g])
                      .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: b])
                      .cropped(to: box)
              }),

        FXDef(kind: "turbulentDisplace", name: "Turbulent Displace", category: .distort, symbol: "wind", blurb: "After Effects Turbulent Displace: organic animated fractal warp.",
              params: [FXParam(key: "amount", label: "Amount", range: 0...100, def: 30),
                       FXParam(key: "size", label: "Size", range: 5...100, def: 40),
                       FXParam(key: "speed", label: "Evolution", range: 0...100, def: 25, symbol: "speedometer")],
              render: { img, v, t, box in
                  // MOGA: el empuje, en píxeles (Core Image desplaza (mapa - 0,5) × escala).
                  let amt = v["amount"] / 100 * short(box) * 0.5
                  guard amt > 0.2, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return img }
                  let drift = CGFloat(t * v["speed"] * 1.4)
                  // La turbulencia del tamaño pedido: el ruido se genera a baja resolución y se amplía.
                  // Desenfocar un ruido de resolución completa lo aplana (su recorrido se encoge) y el
                  // empuje se vuelve un traslado de todo el cuadro en vez de una turbulencia.
                  let cell = max(4, short(box) * v["size"] / 100 * 0.5)
                  let lado = max(2, Int(Double(box.width) / Double(cell)))
                  let gris = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: box)
                  // El ruido de Core Image sale premultiplicado (su color por su alfa, que es
                  // aleatorio): sus canales van comprimidos (desviación medida 0,046) y el
                  // desplazamiento era un traslado, no una turbulencia (medido: 0,07 de cambio, o
                  // sea nada). Se usa su ALFA, que sí va plana de 0 a 1 y cuya media es 0,5, justo
                  // lo que el desplazamiento quiere; y se compone sobre un gris medio para que el
                  // mapa quede con alfa 1 (si no, Core Image lo lee premultiplicado).
                  var field = noise
                      .transformed(by: CGAffineTransform(translationX: drift, y: drift * 0.6))
                      .cropped(to: CGRect(x: 0, y: 0, width: lado, height: lado))
                      .transformed(by: CGAffineTransform(scaleX: CGFloat(box.width) / CGFloat(lado),
                                                         y: CGFloat(box.height) / CGFloat(lado)))
                      .cropped(to: box)
                      .applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                          "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                          "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                          "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      ])
                      .applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: gris])
                      .cropped(to: box)
                  return img.clampedToExtent().applyingFilter("CIDisplacementDistortion", parameters: [
                      "inputDisplacementImage": field,
                      kCIInputScaleKey: amt,
                  ]).cropped(to: box)
              }),FXDef(kind: "mosaic", name: "Mosaic", category: .stylize, symbol: "square.grid.3x3", blurb: "After Effects Mosaic: pixelates the image into sharp blocks.",
              params: [FXParam(key: "size", label: "Block Size", range: 1...100, def: 20)],
              render: { img, v, _, box in
                  let px = max(2, v["size"] / 100 * short(box) * 0.09)
                  return img.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                      kCIInputScaleKey: px,
                      kCIInputCenterKey: CIVector(x: box.midX, y: box.midY),
                  ]).cropped(to: box)
              }),

        FXDef(kind: "posterize", name: "Posterize", category: .stylize, symbol: "stairs", blurb: "Reduces tonal levels for a graphic print look.",
              params: [FXParam(key: "levels", label: "Levels", range: 2...32, def: 6, unit: .count)],
              render: { img, v, _, box in
                  img.applyingFilter("CIColorPosterize", parameters: ["inputLevels": max(2, v["levels"].rounded())]).cropped(to: box)
              }),

        FXDef(kind: "emboss", name: "Emboss", category: .stylize, symbol: "square.3.layers.3d.top.filled", blurb: "After Effects Emboss: directional relief from luminance edges.",
              params: [FXParam(key: "intensity", label: "Relief", range: 0...100, def: 55)],
              render: { img, v, _, box in
                  let k = v["intensity"] / 100 * 3.0
                  let weights: [CGFloat] = [-k, -k * 0.5, 0, -k * 0.5, 1, k * 0.5, 0, k * 0.5, k]
                  return img.clampedToExtent().applyingFilter("CIConvolution3X3", parameters: [
                      "inputWeights": CIVector(values: weights, count: 9),
                      "inputBias": 0.0,
                  ]).cropped(to: box)
              }),

        // ---- After Effects 2027 Studio Pack (from /Applications/Adobe After Effects 2027/Plug-ins/Effects)
        FXDef(kind: "unmult", name: "Unmult", category: .color, symbol: "checkerboard.rectangle", blurb: "After Effects Unmult: removes black background by turning luminance into alpha.",
              params: [FXParam(key: "threshold", label: "Clip Black", range: 0...50, def: 0, unit: .percent),
                       FXParam(key: "boost", label: "Alpha Boost", range: 50...250, def: 100, unit: .percent)],
              render: { img, v, _, box in
                  let clip = v["threshold"] / 100
                  let boost = v["boost"] / 100
                  let alphaMask = img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                      "inputAVector": CIVector(x: 0.34 * boost, y: 0.59 * boost, z: 0.14 * boost, w: 0),
                      "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: -clip),
                  ]).applyingFilter("CIColorClamp")
                  return img.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: alphaMask]).cropped(to: box)
              }),

        FXDef(kind: "fill", name: "Fill", category: .color, symbol: "paintbrush.fill", blurb: "After Effects Fill: replaces the layer's RGB with a solid colour while preserving alpha.",
              params: [FXParam(key: "hue", label: "Hue", range: 0...360, def: 265, unit: .degrees, symbol: "paintpalette"),
                       FXParam(key: "sat", label: "Saturation", range: 0...100, def: 85, unit: .percent),
                       FXParam(key: "bri", label: "Brightness", range: 0...100, def: 95, unit: .percent),
                       FXParam(key: "opacity", label: "Opacity", range: 0...100, def: 100, unit: .percent)],
              render: { img, v, _, box in
                  let op = v["opacity"] / 100
                  guard op > 0.005 else { return img }
                  let c = color(hue: v["hue"], sat: v["sat"] / 100, bri: v["bri"] / 100)
                  let solid = CIImage(color: c).cropped(to: box)
                  let filled = solid.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: img])
                  return op >= 0.995 ? filled : img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: filled, kCIInputTimeKey: op]).cropped(to: box)
              }),

        FXDef(kind: "tint", name: "Tint", category: .color, symbol: "drop.halffull", blurb: "After Effects Tint: remaps blacks and whites with an Amount to Tint blend.",
              params: [FXParam(key: "blackHue", label: "Map Black", range: 0...360, def: 230, unit: .degrees),
                       FXParam(key: "whiteHue", label: "Map White", range: 0...360, def: 50, unit: .degrees),
                       FXParam(key: "amount", label: "Amount", range: 0...100, def: 100, unit: .percent)],
              render: { img, v, _, box in
                  let amt = v["amount"] / 100
                  guard amt > 0.005 else { return img }
                  let tinted = img.applyingFilter("CIFalseColor", parameters: [
                      "inputColor0": color(hue: v["blackHue"], sat: 0.75, bri: 0.14),
                      "inputColor1": color(hue: v["whiteHue"], sat: 0.45, bri: 1.0),
                  ]).cropped(to: box)
                  return amt >= 0.995 ? tinted : img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: tinted, kCIInputTimeKey: amt]).cropped(to: box)
              }),

        FXDef(kind: "gradientRamp", name: "Gradient Ramp", category: .light, symbol: "rectangle.lefthalf.inset.filled", blurb: "After Effects Gradient Ramp: smooth two-colour gradient blended over the clip.",
              params: [FXParam(key: "startHue", label: "Start Colour", range: 0...360, def: 265, unit: .degrees),
                       FXParam(key: "endHue", label: "End Colour", range: 0...360, def: 190, unit: .degrees),
                       FXParam(key: "angle", label: "Angle", range: -180...180, def: 90, unit: .degrees, symbol: "rotate.right"),
                       FXParam(key: "blend", label: "Blend", range: 0...100, def: 60, unit: .percent)],
              render: { img, v, _, box in
                  let b = v["blend"] / 100
                  guard b > 0.005 else { return img }
                  let rad = v["angle"] * .pi / 180
                  let dx = cos(rad) * box.width * 0.5
                  let dy = sin(rad) * box.height * 0.5
                  let p0 = CIVector(x: box.midX - dx, y: box.midY - dy)
                  let p1 = CIVector(x: box.midX + dx, y: box.midY + dy)
                  guard let grad = CIFilter(name: "CILinearGradient", parameters: [
                      "inputPoint0": p0, "inputColor0": color(hue: v["startHue"], sat: 0.85, bri: 0.9),
                      "inputPoint1": p1, "inputColor1": color(hue: v["endHue"], sat: 0.85, bri: 0.9),
                  ])?.outputImage?.cropped(to: box) else { return img }
                  let masked = grad.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: img])
                  return b >= 0.995 ? masked : img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: masked, kCIInputTimeKey: b]).cropped(to: box)
              }),

        FXDef(kind: "lensFlare", name: "Lens Flare", category: .light, symbol: "sparkle", blurb: "After Effects Lens Flare: bright optical starburst and rays at a movable point.",
              params: [FXParam(key: "brightness", label: "Brightness", range: 0...100, def: 65, unit: .percent),
                       FXParam(key: "centerX", label: "Center X", range: 0...100, def: 30, unit: .percent),
                       FXParam(key: "centerY", label: "Center Y", range: 0...100, def: 30, unit: .percent),
                       FXParam(key: "hue", label: "Tint", range: 0...360, def: 42, unit: .degrees, symbol: "paintpalette")],
              render: { img, v, _, box in
                  let bri = v["brightness"] / 100
                  guard bri > 0.005 else { return img }
                  let cx = box.minX + box.width * (v["centerX"] / 100)
                  let cy = box.minY + box.height * (1 - v["centerY"] / 100)
                  let col = color(hue: v["hue"], sat: 0.45, bri: 1.0)
                  guard let flare = CIFilter(name: "CISunbeamsGenerator", parameters: [
                      kCIInputCenterKey: CIVector(x: cx, y: cy),
                      kCIInputColorKey: col,
                      "inputSunRadius": short(box) * 0.045 * (0.5 + bri),
                      "inputMaxStriationRadius": 2.4,
                      "inputStriationStrength": 0.65 * bri,
                      "inputStriationContrast": 1.35,
                  ])?.outputImage?.cropped(to: box) else { return img }
                  return gain(flare, bri * 1.15).applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img]).cropped(to: box)
              }),

        FXDef(kind: "opticsComp", name: "Optics Compensation", category: .distort, symbol: "viewfinder.circle", blurb: "After Effects Optics Compensation: wide-angle barrel or pincushion lens warp.",
              params: [FXParam(key: "fov", label: "Field of View", range: -100...100, def: 45)],
              render: { img, v, _, box in
                  let s = v["fov"] / 100
                  guard abs(s) > 0.01 else { return img }
                  let rad = hypot(box.width, box.height) * 0.58
                  return img.clampedToExtent().applyingFilter("CIBumpDistortion", parameters: [
                      kCIInputCenterKey: CIVector(x: box.midX, y: box.midY),
                      kCIInputRadiusKey: rad,
                      kCIInputScaleKey: s * 0.65,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "spherize", name: "Spherize", category: .distort, symbol: "globe", blurb: "After Effects Spherize: wraps a circular region onto a 3D sphere.",
              params: [FXParam(key: "radius", label: "Radius", range: 5...100, def: 45, unit: .percent),
                       FXParam(key: "strength", label: "Strength", range: -100...100, def: 60),
                       FXParam(key: "centerX", label: "Center X", range: 0...100, def: 50, unit: .percent),
                       FXParam(key: "centerY", label: "Center Y", range: 0...100, def: 50, unit: .percent)],
              render: { img, v, _, box in
                  let cx = box.minX + box.width * (v["centerX"] / 100)
                  let cy = box.minY + box.height * (1 - v["centerY"] / 100)
                  return img.clampedToExtent().applyingFilter("CIBumpDistortion", parameters: [
                      kCIInputCenterKey: CIVector(x: cx, y: cy),
                      kCIInputRadiusKey: max(10, v["radius"] / 100 * short(box) * 0.65),
                      kCIInputScaleKey: v["strength"] / 100,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "mirror", name: "Mirror", category: .distort, symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", blurb: "After Effects Mirror: reflects one half of the frame across a symmetry axis.",
              params: [FXParam(key: "angle", label: "Angle", range: -180...180, def: 0, unit: .degrees, symbol: "rotate.right"),
                       FXParam(key: "centerX", label: "Center X", range: 0...100, def: 50, unit: .percent)],
              render: { img, v, _, box in
                  let cx = box.minX + box.width * (v["centerX"] / 100)
                  return img.clampedToExtent().applyingFilter("CIKaleidoscope", parameters: [
                      "inputCount": 2,
                      kCIInputCenterKey: CIVector(x: cx, y: box.midY),
                      kCIInputAngleKey: v["angle"] * .pi / 180,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "linearWipe", name: "Linear Wipe", category: .stylize, symbol: "rectangle.split.2x1", blurb: "After Effects Linear Wipe: directional alpha wipe with soft feather.",
              params: [FXParam(key: "completion", label: "Completion", range: 0...100, def: 35, unit: .percent),
                       FXParam(key: "angle", label: "Wipe Angle", range: -180...180, def: 90, unit: .degrees, symbol: "rotate.right"),
                       FXParam(key: "feather", label: "Feather", range: 0...100, def: 15)],
              render: { img, v, _, box in
                  let comp = v["completion"] / 100
                  if comp <= 0.001 { return img }
                  if comp >= 0.999 { return CIImage(color: .clear).cropped(to: box) }
                  let rad = v["angle"] * .pi / 180
                  let dx = cos(rad), dy = sin(rad)
                  let span = abs(dx) * box.width + abs(dy) * box.height
                  let pos = (comp - 0.5) * span
                  let f = max(1.0, v["feather"] / 100 * short(box) * 0.25)
                  let p0 = CIVector(x: box.midX + dx * (pos - f * 0.5), y: box.midY + dy * (pos - f * 0.5))
                  let p1 = CIVector(x: box.midX + dx * (pos + f * 0.5), y: box.midY + dy * (pos + f * 0.5))
                  guard let mask = CIFilter(name: "CILinearGradient", parameters: [
                      "inputPoint0": p0, "inputColor0": gray(0),
                      "inputPoint1": p1, "inputColor1": gray(1),
                  ])?.outputImage?.cropped(to: box) else { return img }
                  return img.applyingFilter("CIBlendWithMask", parameters: [
                      kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: box),
                      kCIInputMaskImageKey: mask,
                  ]).cropped(to: box)
              }),

        FXDef(kind: "venetianBlinds", name: "Venetian Blinds", category: .stylize, symbol: "line.3.horizontal", blurb: "After Effects Venetian Blinds: striped reveal with adjustable width and angle.",
              params: [FXParam(key: "completion", label: "Completion", range: 0...100, def: 30, unit: .percent),
                       FXParam(key: "width", label: "Width", range: 5...100, def: 25),
                       FXParam(key: "angle", label: "Direction", range: -90...90, def: 0, unit: .degrees, symbol: "rotate.right")],
              render: { img, v, _, box in
                  let comp = v["completion"] / 100
                  if comp <= 0.001 { return img }
                  if comp >= 0.999 { return CIImage(color: .clear).cropped(to: box) }
                  let stripeW = max(4, v["width"] / 100 * short(box) * 0.18)
                  guard let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
                      kCIInputCenterKey: CIVector(x: box.midX, y: box.midY),
                      "inputColor0": gray(1),
                      "inputColor1": gray(0),
                      kCIInputWidthKey: stripeW * (1 - comp),
                      kCIInputSharpnessKey: 1.0,
                  ])?.outputImage else { return img }
                  let rad = v["angle"] * .pi / 180
                  let rotated = abs(rad) > 0.001
                      ? stripes.transformed(by: CGAffineTransform(translationX: -box.midX, y: -box.midY)
                          .rotated(by: rad)
                          .translatedBy(x: box.midX, y: box.midY))
                      : stripes
                  return img.applyingFilter("CIBlendWithMask", parameters: [
                      kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: box),
                      kCIInputMaskImageKey: rotated.cropped(to: box),
                  ]).cropped(to: box)
              }),

        FXDef(kind: "fractalNoise", name: "Fractal Noise", category: .stylize, symbol: "cloud.fog", blurb: "After Effects Fractal Noise: animated organic clouds and procedural texture.",
              params: [FXParam(key: "contrast", label: "Contrast", range: 20...300, def: 130, unit: .percent),
                       FXParam(key: "scale", label: "Scale", range: 5...100, def: 40),
                       FXParam(key: "speed", label: "Evolution", range: 0...100, def: 20, symbol: "speedometer"),
                       FXParam(key: "blend", label: "Opacity", range: 0...100, def: 50, unit: .percent)],
              render: { img, v, t, box in
                  let op = v["blend"] / 100
                  guard op > 0.005, let rnd = CIFilter(name: "CIRandomGenerator")?.outputImage else { return img }
                  let drift = CGFloat(t * v["speed"] * 1.2)
                  let baseR = max(2, v["scale"] / 100 * short(box) * 0.04)
                  let n1 = rnd.transformed(by: CGAffineTransform(translationX: drift, y: drift * 0.5))
                      .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: baseR]).cropped(to: box)
                  let n2 = rnd.transformed(by: CGAffineTransform(translationX: -drift * 0.6, y: drift * 0.9))
                      .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: baseR * 2.5]).cropped(to: box)
                  let clouds = n1.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: n2])
                      .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0, kCIInputContrastKey: v["contrast"] / 100])
                      .cropped(to: box)
                  return op >= 0.995 ? clouds : img.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: clouds, kCIInputTimeKey: op]).cropped(to: box)
              }),

        FXDef(kind: "unsharpMask", name: "Unsharp Mask", category: .blur, symbol: "triangle.lefthalf.filled", blurb: "After Effects Unsharp Mask: crisp studio edge sharpening.",
              params: [FXParam(key: "radius", label: "Radius", range: 1...50, def: 8),
                       FXParam(key: "intensity", label: "Amount", range: 0...200, def: 80, unit: .percent)],
              render: { img, v, _, box in
                  img.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                      kCIInputRadiusKey: v["radius"],
                      kCIInputIntensityKey: v["intensity"] / 100,
                  ]).cropped(to: box)
              }),
    ]
}

extension Double {
    var clamped01x100: Double { min(100, max(0, self)) }
}
