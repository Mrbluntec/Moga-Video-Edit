import Foundation

/// MOGA: un efecto puesto en un clip. Genérico a propósito: `kind` nombra una entrada de `FXLibrary` y `values` guarda
/// sus controles por clave. Un efecto nuevo es una entrada del catálogo; el modelo, el inspector, el panel Effects y la
/// herramienta MCP no cambian. Un `kind` que esta versión no conoce se conserva en el archivo y simplemente no se dibuja.
struct FXInstance: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: String
    var on = true
    var values: [String: Double] = [:]

    init(id: UUID = UUID(), kind: String, on: Bool = true, values: [String: Double] = [:]) {
        self.id = id; self.kind = kind; self.on = on; self.values = values
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(String.self, forKey: .kind)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? true
        values = try c.decodeIfPresent([String: Double].self, forKey: .values) ?? [:]
    }
}

enum FXCategory: String, CaseIterable, Codable {
    case blur = "Blur & Sharpen"
    case light = "Light & Glow"
    case distort = "Distort"
    case stylize = "Stylize"
    case retro = "Retro"
    case color = "Color"

    var symbol: String {
        switch self {
        case .blur: "aqi.medium"
        case .light: "sparkles"
        case .distort: "water.waves"
        case .stylize: "paintbrush.pointed"
        case .retro: "tv"
        case .color: "circle.lefthalf.filled"
        }
    }
}

enum FXUnit { case plain, percent, degrees, count }

struct FXParam {
    let key: String
    let label: String
    let range: ClosedRange<Double>
    let def: Double
    var unit: FXUnit = .plain
    var symbol = "slider.horizontal.3"
}
