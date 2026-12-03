import CoreImage
import CoreGraphics
import Foundation
/// MOGA: segunda tanda de efectos traídos de Deathcore Studio (sus shaders en `shaders/*.frag`), dibujados con los
/// filtros integrados de Core Image. La cuenta es la del shader; donde el shader depende de la luminancia del píxel
/// hace falta una tabla de color (CIColorCube) y no basta una matriz de color. Al entrar en el catálogo, el panel
/// Effects, el Inspector y el MCP los ofrecen sin tocar nada más: `FXLibrary.all` los suma a los ya portados.
enum FXLibraryDeathcore {
    static let defs: [FXDef] = [
        // ---- Color
        FXDef(kind: "sepia", name: "Sepia", category: .color, symbol: "sun.haze", blurb: "The brown of an old photograph.",
              params: [],
              render: { img, _, _, box in
                  cubeSepia.applied(to: img).cropped(to: box)
              }),
        FXDef(kind: "filmPortra", name: "Film Portra", category: .color, symbol: "camera.filters", blurb: "Warm film: lifted blacks and soft skin.",
              params: [],
              render: { img, _, _, box in
                  cubePortra.applied(to: img).cropped(to: box)
              }),
        FXDef(kind: "dayNight", name: "Day to Night", category: .color, symbol: "moon.stars", blurb: "Turns the day into moonlight.",
              params: [],
              render: { img, _, _, box in
                  cubeDayNight.applied(to: img).cropped(to: box)
              }),
        FXDef(kind: "infrared", name: "Infrared", category: .color, symbol: "thermometer.medium", blurb: "False colour: leaves white, sky black.",
              params: [],
              render: { img, _, _, box in
                  cubeInfrared.applied(to: img).cropped(to: box)
              }),
        FXDef(kind: "cinematic", name: "Cinematic", category: .color, symbol: "film", blurb: "Teal shadows and orange lights.",
              params: [],
              render: { img, _, _, box in
                  cubeCinematic.applied(to: img).cropped(to: box)
              }),
        FXDef(kind: "animeLook", name: "Anime", category: .color, symbol: "paintbrush.pointed", blurb: "Flat, saturated, comic-book colour.",
              params: [],
              render: { img, _, _, box in
                  cubeAnime.applied(to: img).cropped(to: box)
              }),
        FXDef(kind: "channelShuffle", name: "Channel Shuffle", category: .color, symbol: "circle.hexagongrid", blurb: "Sends each colour where another was.",
              params: [FXParam(key: "order", label: "Order", range: 0...1, def: 0)],
              render: { img, v, _, _ in
                  // 0: el rojo toma el verde, el verde el azul, el azul el rojo. 1: el otro sentido.
                  let second = v["order"] >= 0.5
                  return img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": second ? CIVector(x: 0, y: 0, z: 1, w: 0) : CIVector(x: 0, y: 1, z: 0, w: 0),
                      "inputGVector": second ? CIVector(x: 1, y: 0, z: 0, w: 0) : CIVector(x: 0, y: 0, z: 1, w: 0),
                      "inputBVector": second ? CIVector(x: 0, y: 1, z: 0, w: 0) : CIVector(x: 1, y: 0, z: 0, w: 0),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                  ])
              }),
        // ---- Distort
        FXDef(kind: "rgbSplit", name: "RGB Split", category: .distort, symbol: "camera.filters", blurb: "Red and blue pulled apart.",
              params: [FXParam(key: "split", label: "Split", range: 0...100, def: 40),
                       FXParam(key: "angle", label: "Angle", range: -180...180, def: 0, unit: .degrees)],
              render: { img, v, _, box in
                  let rad = v["angle"] * .pi / 180
                  let d = v["split"] / 100 * 0.02 * Double(box.width)
                  let dx = cos(rad) * d, dy = sin(rad) * d
                  // El shader toma el rojo un poco más allá y el azul un poco antes; aquí se desplaza al revés
                  // porque la imagen es la que se mueve.
                  let red = channel(of: img, r: 1, g: 0, b: 0).transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
                  let green = channel(of: img, r: 0, g: 1, b: 0)
                  let blue = channel(of: img, r: 0, g: 0, b: 1).transformed(by: CGAffineTransform(translationX: dx, y: dy))
                  let sum = red.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
                      .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
                  return sum.cropped(to: box)
              }),
        FXDef(kind: "echo", name: "Echo Trails", category: .distort, symbol: "square.on.square", blurb: "Copies of the picture left behind.",
              params: [FXParam(key: "echoes", label: "Echoes", range: 1...8, def: 4, unit: .count),
                       FXParam(key: "start", label: "Start", range: 0...200, def: 75, unit: .percent),
                       FXParam(key: "decay", label: "Decay", range: 0...100, def: 50),
                       FXParam(key: "offset", label: "Offset", range: 0...100, def: 25),
                       FXParam(key: "mode", label: "Mode", range: 0...3, def: 0)],
              render: { img, v, _, box in
                  // El shader empieza con la imagen a media intensidad y va sumando copias cada vez más apagadas.
                  let n = max(1, Int(v["echoes"].rounded()))
                  let decay = v["decay"] / 100
                  let start = v["start"] / 100
                  let step = v["offset"] / 100 * 0.06 * Double(box.width)
                  var acc = img.applyingFilter("CIColorMatrix", parameters: [
                      "inputRVector": CIVector(x: start, y: 0, z: 0, w: 0),
                      "inputGVector": CIVector(x: 0, y: start, z: 0, w: 0),
                      "inputBVector": CIVector(x: 0, y: 0, z: start, w: 0),
                      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                  ])
                  for i in 1...n {
                      let copy = img.transformed(by: CGAffineTransform(translationX: CGFloat(Double(i) * step), y: 0)).cropped(to: box)
                      // Cada eco pesa la intensidad inicial por la decaída, elevada a la i.
                      let fade = start * pow(decay, Double(i))
                      let faded = copy.applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: fade, y: 0, z: 0, w: 0),
                          "inputGVector": CIVector(x: 0, y: fade, z: 0, w: 0),
                          "inputBVector": CIVector(x: 0, y: 0, z: fade, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      ])
                      acc = join(acc, faded, mode: Int(v["mode"].rounded()))
                  }
                  return acc.cropped(to: box)
              }),
        FXDef(kind: "roughen", name: "Roughen", category: .distort, symbol: "square.grid.3x3.square", blurb: "The picture breaks up like rough paper.",
              params: [FXParam(key: "grain", label: "Grain", range: 1...100, def: 20, unit: .count),
                       FXParam(key: "strength", label: "Strength", range: 0...100, def: 40)],
              render: { img, v, _, box in
                  // El ruido que trae Core Image sale con alfa aleatoria, y el mapa de desplazamiento se lee
                  // premultiplicado: si se deja así, medio mapa se va. Se compone sobre un gris medio, que deja
                  // el alfa a 1 y el promedio en 0.5.
                  //
                  // Rojo y verde salen de canales distintos del ruido porque el shader desplaza cada eje con
                  // su propio turbulencia: con un solo canal para los dos, todo el empuje va en diagonal.
                  let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: box)
                  var map = (CIFilter(name: "CIRandomGenerator")?.outputImage ?? CIImage(color: .gray))
                      .cropped(to: box)
                      .applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                          "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                          "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      ])
                      .applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: gray])
                      .cropped(to: box)
                  // El grano grande se consigue emborronando el ruido: bajarlo de resolución lo aplana (el
                  // promedio de muchos números aleatorios es siempre 0.5, y el desplazamiento se anula).
                  let radius = v["grain"] / 100 * 3
                  if radius > 0.05 {
                      map = map.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: box)
                  }
                  // El ruido sale con poco contraste: sin estirarlo, el desplazamiento es de un par de píxeles y
                  // no se nota.
                  map = map.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.8])
                  let scale = v["strength"] / 100 * FXLibrary.short(box) * 0.25
                  return img.clampedToExtent().applyingFilter("CIDisplacementDistortion", parameters: [
                      "inputDisplacementImage": map, kCIInputScaleKey: scale,
                  ]).cropped(to: box)
              }),

        // ---- Light
        FXDef(kind: "deepGlow", name: "Deep Glow", category: .light, symbol: "sparkles", blurb: "A wide halo out of the brightest parts.",
              params: [FXParam(key: "threshold", label: "Threshold", range: 0...100, def: 75),
                       FXParam(key: "radius", label: "Radius", range: 0...100, def: 30)],
              render: { img, v, _, box in
                  let t = v["threshold"] / 100
                  // La luminancia por debajo del umbral no da halo; la de encima, sí.
                  let bright = img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
                      .applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0),
                          "inputGVector": CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0),
                          "inputBVector": CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                      ])
                      .applyingFilter("CIColorMatrix", parameters: [
                          "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                          "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                          "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                          "inputBiasVector": CIVector(x: -t, y: -t, z: -t, w: 0),
                      ])
                      .applyingFilter("CIColorClamp", parameters: [
                          "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                          "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
                      ])
                  let r1 = v["radius"] / 100 * FXLibrary.short(box) * 0.05
                  let near = bright.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: r1]).cropped(to: box)
                  let far = bright.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: r1 * 2.8]).cropped(to: box)
                  let bloom = far.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: near])
                  return img.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: bloom]).cropped(to: box)
              }),

        // ---- Retro
        FXDef(kind: "glitchVHS", name: "VHS", category: .retro, symbol: "tv", blurb: "Old videotape: lines that jump and colours that slip.",
              params: [FXParam(key: "split", label: "Split", range: 0...100, def: 35),
                       FXParam(key: "lines", label: "Lines", range: 0...100, def: 40)],
              render: { img, v, time, box in
                  // Las líneas saltan a golpes. Todo sale de una función del tiempo, para que el visor y la
                  // exportación den el mismo fotograma.
                  let step = floor(time * 12)
                  func rnd(_ i: Double) -> Double {
                      let x = sin(i * 12.9898 + step * 78.233) * 43758.5453
                      return x - floor(x)
                  }
                  let k = v["split"] / 100
                  var out = img
                  let bands = 3 + Int(k * 7)
                  for i in 0..<bands {
                      let n = Double(i)
                      let h = box.height * (0.015 + rnd(n * 3 + 1) * 0.07)
                      let y = box.minY + rnd(n * 3 + 2) * (box.height - h)
                      // Con poca fuerza no todas las franjas saltan en cada golpe.
                      guard rnd(n * 3 + 3) < 0.3 + k * 0.7 else { continue }
                      let dx = (rnd(n * 7 + 5) - 0.5) * 2 * box.width * 0.12 * k
                      let strip = CGRect(x: box.minX, y: y, width: box.width, height: h)
                      out = img.cropped(to: strip)
                          .transformed(by: CGAffineTransform(translationX: dx, y: 0))
                          .cropped(to: strip)
                          .composited(over: out)
                  }
                  // Separación de canales, como la cinta gastada.
                  let d = k * box.width * 0.012
                  let red = channel(of: out, r: 1, g: 0, b: 0).transformed(by: CGAffineTransform(translationX: -d, y: 0))
                  let green = channel(of: out, r: 0, g: 1, b: 0)
                  let blue = channel(of: out, r: 0, g: 0, b: 1).transformed(by: CGAffineTransform(translationX: d, y: 0))
                  var split = red.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
                      .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
                      .cropped(to: box)
                  // Las líneas de barrido: el brillo sube y baja con la fila.
                  let scan = v["lines"] / 100
                  if scan > 0, let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
                      "inputCenter": CIVector(x: 0, y: 0),
                      "inputColor0": CIColor(red: 1, green: 1, blue: 1),
                      "inputColor1": CIColor(red: 1 - scan * 0.5, green: 1 - scan * 0.5, blue: 1 - scan * 0.5),
                      "inputWidth": max(1, FXLibrary.short(box) * 0.004), "inputSharpness": 0.6,
                  ])?.outputImage {
                      let lines = stripes.transformed(by: CGAffineTransform(rotationAngle: .pi / 2)).cropped(to: box)
                      split = lines.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: split]).cropped(to: box)
                  }
                  return split
              }),
    ]

    // MARK: - Ayudas

    /// Un solo canal de la imagen, opaco: los tres canales se desplazan por separado y se vuelven a juntar.
    private static func channel(of image: CIImage, r: Double, g: Double, b: Double) -> CIImage {
        let box = image.extent
        let opaque = image.composited(over: CIImage(color: .black).cropped(to: box))
        return opaque.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
    }

    /// Cómo se junta cada eco con lo que ya había: los cuatro operadores de Deathcore que Core Image trae.
    private static func join(_ acc: CIImage, _ echo: CIImage, mode: Int) -> CIImage {
        switch mode {
        case 1: return acc.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: echo])
        case 2: return acc.applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: echo])
        case 3: return acc.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: echo])
        default: return acc.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: echo])
        }
    }

    // MARK: - Tablas de color

    /// Una tabla de color: los datos y el lado de la tabla. Core Image pide el lado aparte
    /// (`inputCubeDimension`); sin él espera una tabla de 2x2x2 y rechaza la nuestra por su longitud
    /// ("inputCubeData is not of the expected length"), que es lo que pasa si se olvida.
    private struct Cube {
        let data: Data
        let size: Int
        func applied(to image: CIImage) -> CIImage {
            image.applyingFilter("CIColorCube", parameters: ["inputCubeData": data, "inputCubeDimension": size])
        }
    }

    /// Una tabla de 32³ con la transformación de Deathcore para cada (r,g,b). Se calcula una vez; de ahí en
    /// adelante el filtro la aplica. El shader escribe en sRGB, y el espacio de trabajo de Core Image también es
    /// sRGB (medido: un gris de 0.5 con gamma 4 sale 0.063, no 0.277), así que la cuenta del shader se aplica
    /// tal cual, sin conversión.
    private static func colorCube(_ f: @escaping (Double, Double, Double) -> (Double, Double, Double), size: Int = 32) -> Cube {
        var data = [Float](repeating: 0, count: size * size * size * 4)
        var i = 0
        for b in 0..<size {
            let bv = Double(b) / Double(size - 1)
            for g in 0..<size {
                let gv = Double(g) / Double(size - 1)
                for r in 0..<size {
                    let rv = Double(r) / Double(size - 1)
                    let (ro, go, bo) = f(rv, gv, bv)
                    data[i] = Float(ro)
                    data[i + 1] = Float(go)
                    data[i + 2] = Float(bo)
                    data[i + 3] = 1
                    i += 4
                }
            }
        }
        return Cube(data: data.withUnsafeBytes { Data($0) }, size: size)
    }

    private static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = clamp01((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }

    private static let cubeSepia = colorCube { r, g, b in
        (clamp01(0.393 * r + 0.769 * g + 0.189 * b),
         clamp01(0.349 * r + 0.686 * g + 0.168 * b),
         clamp01(0.272 * r + 0.534 * g + 0.131 * b))
    }

    private static let cubePortra = colorCube { r, g, b in
        var c = (pow(r, 0.92) * 0.88 + 0.04, pow(g, 0.92) * 0.88 + 0.04, pow(b, 0.92) * 0.88 + 0.04)
        let luma = 0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2
        // El calor se mete en los medios: ni en las sombras más cerradas ni en las altas luces.
        let w = smoothstep(0.1, 0.7, luma) * (1 - smoothstep(0.7, 1.0, luma))
        c = (c.0 + 0.04 * w, c.1 + 0.015 * w, c.2 - 0.025 * w)
        // El verde de la piel no se deja tan verde.
        if c.1 > c.0 && c.1 > c.2 {
            c.1 += ((c.0 + c.2) * 0.5 - c.1) * 0.15
        }
        return (clamp01(c.0), clamp01(c.1), clamp01(c.2))
    }

    private static let cubeDayNight = colorCube { r, g, b in
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        // El shader multiplica el color por 0.55 y no lo vuelve a usar: lo que sale es función de la luminancia.
        let n = (luma * 0.269, luma * 0.545, luma * 1.145)
        return (pow(clamp01(n.0), 1.35), pow(clamp01(n.1), 1.35), pow(clamp01(n.2), 1.35))
    }

    private static let cubeInfrared = colorCube { r, g, b in
        let foliage = clamp01(g + r * 0.5 - b * 1.5)
        let skyWater = clamp01(b - (r + g) * 0.5)
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        let v = smoothstep(0.08, 0.92, clamp01(luma + foliage * 0.55 - skyWater * 0.45))
        return (v, v, v)
    }

    private static let cubeCinematic = colorCube { r, g, b in
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        let shadowW = 1 - smoothstep(0.15, 0.55, luma)
        let highlightW = smoothstep(0.45, 0.85, luma)
        var c = (r - 0.06 * shadowW + 0.08 * highlightW,
                 g + 0.02 * shadowW + 0.02 * highlightW,
                 b + 0.08 * shadowW - 0.06 * highlightW)
        c = ((c.0 - 0.5) * 1.08 + 0.5, (c.1 - 0.5) * 1.08 + 0.5, (c.2 - 0.5) * 1.08 + 0.5)
        return (clamp01(c.0), clamp01(c.1), clamp01(c.2))
    }

    private static let cubeAnime = colorCube { r, g, b in
        var c = (r, g, b)
        // Los azules se saturan; los verdes, más.
        if c.2 > c.0 * 1.1 {
            c.1 = min(1, c.1 * 1.25)
            c.2 = min(1, c.2 * 1.15)
        }
        if c.1 > c.2 && c.1 > c.0 {
            c.1 = min(1, c.1 * 1.3)
            c.0 = min(1, c.0 * 1.1)
        }
        let luma = 0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2
        // Saturar más allá de 1: los colores se van de la parte gris.
        c = (luma + (c.0 - luma) * 1.4, luma + (c.1 - luma) * 1.4, luma + (c.2 - luma) * 1.4)
        return (pow(clamp01(c.0), 0.9), pow(clamp01(c.1), 0.9), pow(clamp01(c.2), 0.9))
    }
}
