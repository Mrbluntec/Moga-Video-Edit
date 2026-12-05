import Foundation

/// MOGA: lo que el Inspector, la línea de tiempo y MCP hacen con los keyframes de un clip. `t` es siempre tiempo de la
/// línea de tiempo (el cabezal); aquí se pasa a segundos desde el inicio del clip.
extension Clip {
    func animLocal(_ t: Double) -> Double { min(max(t - start, 0), duration) }

    /// El valor de una propiedad sin animar: lo que tiene el encuadre, o el neutro.
    func baseValue(_ p: AnimProp, at t: Double) -> Double {
        // MOGA: un titulo no tiene transform: su sitio es el del texto (y las claves se miden desde el centro).
        if kind == .text {
            switch p {
            case .x: return text.x - 0.5
            case .y: return text.y - 0.5
            case .scale: return 1
            case .posZ: return layer3D?.posZ ?? 0
            case .rotX: return layer3D?.rotX ?? 0
            case .rotY: return layer3D?.rotY ?? 0
            default: return p.neutral
            }
        }
        let tf = transform?.at(animLocal(t)) ?? ClipTransform()
        switch p {
        case .x: return tf.x
        case .y: return tf.y
        case .posZ: return layer3D?.posZ ?? 0
        case .scale: return tf.scale
        case .rotX: return layer3D?.rotX ?? 0
        case .rotY: return layer3D?.rotY ?? 0
        case .rotation: return layer3D?.rotZ ?? p.neutral
        case .opacity: return p.neutral
        case .exposure: return grade?.exposure ?? 0
        case .contrast: return grade?.contrast ?? 0
        case .saturation: return grade?.saturation ?? 0
        case .maskFeather: return vectorMasks?.first?.feather ?? mask?.feather ?? 0
        case .maskExpansion: return vectorMasks?.first?.expansion ?? 0
        case .maskOpacity: return vectorMasks?.first?.opacity ?? 1
        }
    }

    /// Lo que se ve en `t`: el valor de las claves, o `base` si esa propiedad no está animada.
    func animValue(_ key: String, base: Double, at t: Double) -> Double {
        anim?.value(key, at: animLocal(t)) ?? base
    }

    func hasTrack(_ key: String) -> Bool { anim?.track(key) != nil }
    func hasKey(_ key: String, at t: Double) -> Bool { anim?.track(key)?.key(at: animLocal(t)) != nil }

    mutating func setKey(_ key: String, _ v: Double, at t: Double, ease: KeyEase? = nil) {
        var a = anim ?? ClipAnim()
        a.set(key, v, at: animLocal(t), ease: ease)
        anim = a
    }

    mutating func removeKey(_ key: String, at t: Double) {
        guard var a = anim else { return }
        a.remove(key, at: animLocal(t))
        anim = a.isEmpty ? nil : a
    }

    /// El rombo: pone una clave con el valor que se ve ahora, o quita la que hay en el cabezal.
    mutating func toggleKey(_ key: String, current: Double, at t: Double) {
        if hasKey(key, at: t) { removeKey(key, at: t) } else { setKey(key, current, at: t) }
    }

    mutating func setEase(_ key: String, _ e: KeyEase, at t: Double) {
        guard var a = anim, var tr = a.tracks[key] else { return }
        tr.setEase(e, at: animLocal(t))
        a.tracks[key] = tr
        anim = a
    }

    /// Quita toda la animación de una propiedad (deja el valor fijo que tenía en `t`, para que no salte).
    mutating func clearTrack(_ key: String) {
        guard var a = anim else { return }
        a.clear(key)
        anim = a.isEmpty ? nil : a
    }

    /// Quita las claves de los controles de un efecto que ya no está: si no, quedan rombos en la línea de tiempo
    /// de unas claves que ya no existen.
    mutating func clearFXTracks(_ id: UUID) {
        guard var a = anim else { return }
        a.clearFX(id)
        anim = a.isEmpty ? nil : a
    }

    /// Instantes (línea de tiempo) de todas las claves del clip, sin repetir y en orden.
    var keyTimes: [Double] {
        guard let a = anim else { return [] }
        var out: [Double] = []
        for tr in a.tracks.values { for k in tr.keys where !out.contains(where: { abs($0 - (start + k.t)) < KeyTrack.sameTime }) { out.append(start + k.t) } }
        return out.sorted()
    }

    /// La clave anterior / siguiente a `t` en una propiedad, en tiempo de línea de tiempo.
    func neighbourKey(_ key: String, from t: Double, forward: Bool) -> Double? {
        guard let tr = anim?.track(key) else { return nil }
        let u = animLocal(t)
        return (forward ? tr.next(after: u) : tr.previous(before: u)).map { start + $0 }
    }
}
