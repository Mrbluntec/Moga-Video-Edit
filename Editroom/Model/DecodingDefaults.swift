import Foundation

/// MOGA: leer un campo con su valor por defecto cuando el proyecto guardado no lo tiene.
///
/// `decode` falla con `keyNotFound` si la clave no está, aunque la propiedad tenga valor por defecto: el
/// sintetizado de Swift no usa los valores por defecto al decodificar. Un proyecto escrito antes de que el campo
/// existiera debe seguir abriendo, así que estos tipos se decodifican a mano, campo a campo.
extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) throws -> T {
        (try decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}
