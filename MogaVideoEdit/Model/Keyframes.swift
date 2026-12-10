import Foundation

/// MOGA: animación por keyframes. Cada propiedad animada de un clip es una `KeyTrack`: una lista de claves
/// (segundos desde el inicio del clip, valor, curva hacia la clave siguiente). Es aditivo y opcional: un proyecto
/// antiguo no trae `anim`, y el zoom y los movimientos X/Y de siempre siguen igual. Sólo depende de Foundation.

/// La curva del tramo que sale de una clave hacia la siguiente.
enum KeyEase: String, Codable, CaseIterable {
    case linear, easeIn, easeOut, easeInOut, hold
    /// Deathcore Motion Tools: overshoot, spring, bounce and a Bézier with per-key influence.
    case back, elastic, bounce, bezier

    var label: String {
        switch self {
        case .linear: "Linear"
        case .easeIn: "Ease In"
        case .easeOut: "Ease Out"
        case .easeInOut: "Easy Ease"
        case .hold: "Hold"
        case .back: "Back"
        case .elastic: "Elastic"
        case .bounce: "Bounce"
        case .bezier: "Bezier"
        }
    }

    /// 0...1 → 0...1.
    func apply(_ u: Double, outInf: Double = Keyframe.defaultInfluence, inInf: Double = Keyframe.defaultInfluence) -> Double {
        let k = min(max(u, 0), 1)
        switch self {
        case .linear: return k
        case .easeIn: return k * k * k
        case .easeOut: return 1 - (1 - k) * (1 - k) * (1 - k)
        case .easeInOut: return k * k * (3 - 2 * k)
        case .hold: return 0
        case .back:
            let c1 = 1.70158, c3 = c1 + 1
            return 1 + c3 * pow(k - 1, 3) + c1 * pow(k - 1, 2)
        case .elastic:
            if k == 0 || k == 1 { return k }
            return pow(2, -10 * k) * sin((k * 10 - 0.75) * (2 * Double.pi / 3)) + 1
        case .bounce:
            let n = 7.5625, d = 2.75
            if k < 1 / d { return n * k * k }
            if k < 2 / d { let x = k - 1.5 / d; return n * x * x + 0.75 }
            if k < 2.5 / d { let x = k - 2.25 / d; return n * x * x + 0.9375 }
            let x = k - 2.625 / d
            return n * x * x + 0.984375
        case .bezier:
            // Cubic-bezier timing curve: control points (out, 0) and (1 - in, 1); influences are 1...100 %.
            let x1 = min(max(outInf, 1), 100) / 100, x2 = 1 - min(max(inInf, 1), 100) / 100
            func bx(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * x1 + 3 * (1 - t) * t * t * x2 + t * t * t }
            func by(_ t: Double) -> Double { 3 * (1 - t) * t * t + t * t * t }
            var lo = 0.0, hi = 1.0
            for _ in 0..<40 { let m = (lo + hi) / 2; if bx(m) < k { lo = m } else { hi = m } }
            return by((lo + hi) / 2)
        }
    }
}

struct Keyframe: Codable, Hashable {
    /// Segundos desde el inicio del clip.
    var t: Double
    var v: Double
    var ease: KeyEase = .easeInOut
    /// Influence (1...100 %) of the handle leaving / arriving at this key when the segment's ease is `.bezier`.
    var outInf = Keyframe.defaultInfluence
    var inInf = Keyframe.defaultInfluence
    static let defaultInfluence = 33.333
}

struct KeyTrack: Codable, Hashable {
    /// Siempre ordenadas por `t`, sin dos en el mismo instante.
    private(set) var keys: [Keyframe] = []

    static let sameTime = 1.0 / 120

    var isEmpty: Bool { keys.isEmpty }

    /// El valor en `u`; antes de la primera clave vale la primera, después de la última, la última.
    func value(at u: Double) -> Double? {
        guard let first = keys.first, let last = keys.last else { return nil }
        if u <= first.t { return first.v }
        if u >= last.t { return last.v }
        var i = 0
        while i + 1 < keys.count, keys[i + 1].t <= u { i += 1 }
        let a = keys[i], b = keys[i + 1]
        let span = b.t - a.t
        guard span > 1e-9 else { return b.v }
        return a.v + (b.v - a.v) * a.ease.apply((u - a.t) / span, outInf: a.outInf, inInf: b.inInf)
    }

    func index(at u: Double) -> Int? { keys.firstIndex { abs($0.t - u) < Self.sameTime } }
    func key(at u: Double) -> Keyframe? { index(at: u).map { keys[$0] } }

    /// Pone una clave en `u` (o cambia la que ya está ahí, conservando su curva si no se da otra).
    mutating func set(_ v: Double, at u: Double, ease: KeyEase? = nil) {
        if let i = index(at: u) {
            keys[i].v = v
            if let ease { keys[i].ease = ease }
        } else {
            keys.append(Keyframe(t: u, v: v, ease: ease ?? .easeInOut))
            keys.sort { $0.t < $1.t }
        }
    }

    mutating func remove(at u: Double) {
        if let i = index(at: u) { keys.remove(at: i) }
    }

    mutating func setEase(_ e: KeyEase, at u: Double) {
        if let i = index(at: u) { keys[i].ease = e }
    }

    mutating func move(from u: Double, to new: Double) {
        guard let i = index(at: u) else { return }
        var k = keys.remove(at: i)
        k.t = new
        keys.removeAll { abs($0.t - new) < Self.sameTime }
        keys.append(k)
        keys.sort { $0.t < $1.t }
    }

    /// Instante de la clave anterior / siguiente a `u`.
    func previous(before u: Double) -> Double? { keys.last { $0.t < u - Self.sameTime }?.t }
    func next(after u: Double) -> Double? { keys.first { $0.t > u + Self.sameTime }?.t }

    /// Tras recortar la cabeza del clip `d` segundos: las claves siguen sobre su imagen. Las que caen antes del nuevo
    /// inicio se pliegan en una sola clave con el valor que había justo ahí, para que no cambie lo que se ve.
    mutating func shift(by d: Double, length: Double) {
        guard d != 0, !keys.isEmpty else { return }
        let atNewStart = value(at: d)
        let carried = ease(atOldTime: d)
        keys = keys.map { var k = $0; k.t -= d; return k }.filter { $0.t > Self.sameTime / 2 }
        if let v = atNewStart, d > 0 { keys.insert(Keyframe(t: 0, v: v, ease: carried), at: 0) }
        fit(length: length)
    }

    private func ease(atOldTime u: Double) -> KeyEase {
        keys.last { $0.t <= u }?.ease ?? .easeInOut
    }

    /// Las claves más allá del final del clip se quitan, dejando una en el borde con el valor que tenía ahí.
    mutating func fit(length: Double) {
        guard let last = keys.last, last.t > length else { return }
        let edge = value(at: length)
        keys.removeAll { $0.t >= length - Self.sameTime / 2 }
        if let edge { keys.append(Keyframe(t: length, v: edge, ease: .linear)) }
    }

    /// El mismo movimiento en un clip de otra duración (cada clave en la misma fracción del clip).
    func scaled(from length: Double, to other: Double) -> KeyTrack {
        guard length > 0, abs(length - other) > 1e-9 else { return self }
        var t = self
        t.keys = keys.map { var k = $0; k.t *= other / length; return k }
        return t
    }
}

/// Lo que se puede animar en un clip (además de los controles de cada efecto, que usan `fx.<id>.<clave>`).
enum AnimProp: String, CaseIterable, Codable {
    case x, y, posZ, scale, rotX, rotY, rotation, opacity
    case exposure, contrast, saturation
    case maskFeather, maskExpansion, maskOpacity

    var label: String {
        switch self {
        case .x: "Position X"
        case .y: "Position Y"
        case .posZ: "Position Z"
        case .scale: "Scale"
        case .rotX: "Rotation X"
        case .rotY: "Rotation Y"
        case .rotation: "Rotation Z"
        case .opacity: "Opacity"
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .saturation: "Saturation"
        case .maskFeather: "Mask Feather"
        case .maskExpansion: "Mask Expansion"
        case .maskOpacity: "Mask Opacity"
        }
    }

    var symbol: String {
        switch self {
        case .x: "arrow.left.and.right"
        case .y: "arrow.up.and.down"
        case .posZ: "cube.transparent"
        case .scale: "arrow.up.left.and.arrow.down.right"
        case .rotX, .rotY: "rotate.3d"
        case .rotation: "rotate.right"
        case .opacity: "circle.lefthalf.striped.horizontal"
        case .exposure: "sun.max"
        case .contrast: "circle.righthalf.filled"
        case .saturation: "drop.halffull"
        case .maskFeather: "aqi.medium"
        case .maskExpansion: "arrow.up.left.and.down.right.magnifyingglass"
        case .maskOpacity: "square.dashed"
        }
    }

    /// Rango del valor guardado.
    var range: ClosedRange<Double> {
        switch self {
        case .x, .y: -1.5...1.5
        case .posZ: -2000...2000
        case .scale: 0.05...10
        case .rotX, .rotY, .rotation: -720...720
        case .opacity, .maskOpacity: 0...1
        case .exposure: -2...2
        case .contrast, .saturation: -1...1
        case .maskFeather: 0...200
        case .maskExpansion: -100...100
        }
    }

    /// El valor con el que empieza una propiedad que aún no se animó.
    var neutral: Double {
        switch self {
        case .x, .y, .posZ, .rotX, .rotY, .rotation, .exposure, .contrast, .saturation, .maskFeather, .maskExpansion: 0
        case .scale, .opacity, .maskOpacity: 1
        }
    }

    /// Cómo se muestra: multiplicador y sufijo.
    var shown: (k: Double, suffix: String) {
        switch self {
        case .x, .y, .scale, .opacity, .maskOpacity, .contrast, .saturation: (100, "%")
        case .posZ, .maskFeather, .maskExpansion: (1, "px")
        case .rotX, .rotY, .rotation: (1, "°")
        case .exposure: (1, " EV")
        }
    }
}

struct ClipAnim: Codable, Hashable {
    var tracks: [String: KeyTrack] = [:]

    var isEmpty: Bool { tracks.values.allSatisfy(\.isEmpty) }

    static func fxKey(_ id: UUID, _ param: String) -> String { "fx.\(id.uuidString).\(param)" }

    func track(_ key: String) -> KeyTrack? { tracks[key].flatMap { $0.isEmpty ? nil : $0 } }
    func value(_ key: String, at u: Double) -> Double? { track(key)?.value(at: u) }
    func value(_ p: AnimProp, at u: Double) -> Double? { value(p.rawValue, at: u) }

    var hasFraming: Bool { [AnimProp.x, .y, .scale].contains { track($0.rawValue) != nil } }
    var hasRotation: Bool { track(AnimProp.rotation.rawValue) != nil }
    var hasFX: Bool { tracks.contains { $0.key.hasPrefix("fx.") && !$0.value.isEmpty } }

    mutating func set(_ key: String, _ v: Double, at u: Double, ease: KeyEase? = nil) {
        var t = tracks[key] ?? KeyTrack()
        t.set(v, at: u, ease: ease)
        tracks[key] = t
    }

    mutating func remove(_ key: String, at u: Double) {
        guard var t = tracks[key] else { return }
        t.remove(at: u)
        if t.isEmpty { tracks[key] = nil } else { tracks[key] = t }
    }

    mutating func clear(_ key: String) { tracks[key] = nil }

    /// Quita las pistas de los controles de un efecto (las claves de sus valores), cuando el efecto desaparece.
    mutating func clearFX(_ id: UUID) {
        let prefix = "fx.\(id.uuidString)."
        tracks = tracks.filter { !$0.key.hasPrefix(prefix) }
    }

    mutating func shift(by d: Double, length: Double) {
        for k in tracks.keys { tracks[k]?.shift(by: d, length: length) }
        tracks = tracks.filter { !$0.value.isEmpty }
    }

    mutating func fit(length: Double) {
        for k in tracks.keys { tracks[k]?.fit(length: length) }
    }

    func scaled(from length: Double, to other: Double) -> ClipAnim {
        var a = self
        for (k, t) in tracks { a.tracks[k] = t.scaled(from: length, to: other) }
        return a
    }
}

/// MOGA: decodificar campo a campo, para que un proyecto guardado antes de que existiera un campo siga abriendo.
extension Keyframe {
    enum CodingKeys: String, CodingKey { case t, v, ease, outInf, inInf }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decode(Double.self, forKey: .t)
        v = try c.decode(Double.self, forKey: .v)
        ease = try c.value(.ease, KeyEase.easeInOut)
        outInf = try c.value(.outInf, Keyframe.defaultInfluence)
        inInf = try c.value(.inInf, Keyframe.defaultInfluence)
    }
}

extension KeyTrack {
    enum CodingKeys: String, CodingKey { case keys }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keys = try c.value(.keys, [Keyframe]())
    }
}

extension ClipAnim {
    enum CodingKeys: String, CodingKey { case tracks }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try c.value(.tracks, [String: KeyTrack]())
    }
}
