import Foundation

/// MOGA: la cadena de emparentado de una capa (la columna "Parent" de After Effects).
///
/// Una capa con padre hereda la transformación de su padre: su posición, su escala, su giro y su
/// profundidad se miden en el espacio del padre. La cadena tiene los niveles que haga falta: un
/// nieto hereda de su padre, que hereda del abuelo.
///
/// Lo que se hereda NO es el dibujo del padre, sino su transformación: que el padre esté oculto
/// no cambia nada en sus hijos (como en After Effects), y el hijo puede acabar en un momento en que
/// el padre ya no está.
struct ParentChain {
    /// Un eslabón de la cadena: lo justo para heredar su transformación (nada de fuentes ni de
    /// efectos: de un padre sólo se hereda dónde está y cómo se gira).
    struct Node {
        let id: UUID
        /// El comienzo del clip: la base del tiempo de sus claves de animación.
        let start: Double
        /// Lo que hace a la capa 3D (nil si el padre es una capa plana).
        let layer3D: Layer3D?
        let transform: ClipTransform?
        let anim: ClipAnim?

        /// El encuadre en `t`: el de siempre con las claves de Position y Scale encima.
        func framing(at t: Double) -> ClipTransform? {
            layerFraming(transform, anim, at: t - start)
        }
        /// El giro en grados (positivo: en el sentido del reloj).
        func rotation(at t: Double) -> Double {
            layerRotation(anim, at: t - start)
        }
    }

    /// Los antepasados, del padre hacia el bisnieto. Vacía si la capa no tiene padre.
    let nodes: [Node]

    var isEmpty: Bool { nodes.isEmpty }

    /// La cadena de un clip: sus antepasados, del padre hacia arriba.
    ///
    /// Se resuelve con los clips del proyecto y no con las capas dibujadas: un padre en una pista
    /// oculta sigue moviendo a sus hijos. Los ciclos se cortan (una capa no puede ser su propio
    /// antepasado) y un padre que ya no está se ignora.
    ///
    /// `unitScale` pasa las profundidades de los píxeles del proyecto a los del lienzo.
    static func of(_ clip: Clip, in project: Project, unitScale: Double = 1) -> ParentChain {
        var nodes: [Node] = []
        var vistos: Set<UUID> = [clip.id]
        var actual = clip.layer3D?.parentID
        while let id = actual, !vistos.contains(id), let padre = project.clip(id) {
            vistos.insert(id)
            var l3d = padre.layer3D
            l3d?.posZ *= unitScale
            l3d?.anchorZ *= unitScale
            nodes.append(Node(id: padre.id, start: padre.start, layer3D: l3d,
                              transform: padre.transform, anim: padre.anim))
            actual = padre.layer3D?.parentID
        }
        return ParentChain(nodes: nodes)
    }
}

/// El encuadre de una capa en `t`: el de siempre con las claves de Position y Scale encima.
/// Lo comparten la capa que se dibuja y los eslabones de su cadena de emparentado.
func layerFraming(_ transform: ClipTransform?, _ anim: ClipAnim?, at u: Double) -> ClipTransform? {
    guard let a = anim, a.hasFraming else { return transform?.at(u) }
    var f = transform?.at(u) ?? ClipTransform()
    if let v = a.value(.scale, at: u) { f.scale = v }
    if let v = a.value(.x, at: u) { f.x = v }
    if let v = a.value(.y, at: u) { f.y = v }
    return f.isIdentity ? nil : f
}

/// El giro de una capa en `t`, en grados (positivo: en el sentido del reloj).
func layerRotation(_ anim: ClipAnim?, at u: Double) -> Double { anim?.value(.rotation, at: u) ?? 0 }
