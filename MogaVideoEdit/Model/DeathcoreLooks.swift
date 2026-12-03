import Foundation

/// MOGA: looks portados de `DeathcoreDesktop/shaders/` (filter_film_portra, filter_day_night, filter_anime,
/// filter_infrared, sepia, cinematic). Son transformaciones de color por píxel, como todos los looks de
/// MogaVideoEdit (valores Rec.709 de 0 a 1), así que entran en la tabla 3D del grado y se ven igual en el visor
/// y en la exportación. Se añaden al menú desde `BuiltInLook.all`.
enum DeathcoreLooks {
    typealias RGB = (Double, Double, Double)

    /// Los looks nuevos, en el orden del menú.
    static let all: [(name: String, recipe: GradeRecipe)] = [
        ("Portra", GradeRecipe(custom: portra)),
        ("Cinematic", GradeRecipe(custom: cinematic)),
        ("Anime", GradeRecipe(custom: anime)),
        ("Day for night", GradeRecipe(custom: dayForNight)),
        ("Infrared", GradeRecipe(custom: infrared)),
        ("Sepia", GradeRecipe(custom: sepia)),
        ("Moga duotone", GradeRecipe(custom: mogaDuotone)),
    ]

    // MARK: - Helpers

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func clamp(_ c: RGB) -> RGB { (clamp(c.0), clamp(c.1), clamp(c.2)) }
    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = clamp((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }
    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    private static func luma601(_ c: RGB) -> Double { 0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2 }
    private static func luma709(_ c: RGB) -> Double { 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2 }

    // MARK: - Looks

    /// Película negativa de retrato: negros levantados, luces comprimidas, medios cálidos, verdes suaves.
    static func portra(_ input: RGB) -> RGB {
        var c = (pow(clamp(input.0), 0.92), pow(clamp(input.1), 0.92), pow(clamp(input.2), 0.92))
        c = (c.0 * 0.88 + 0.04, c.1 * 0.88 + 0.04, c.2 * 0.88 + 0.04)
        let l = luma601(c)
        let w = smoothstep(0.1, 0.7, l) * (1 - smoothstep(0.7, 1.0, l))
        c = (c.0 + 0.04 * w, c.1 + 0.015 * w, c.2 - 0.025 * w)
        if c.1 > c.0 && c.1 > c.2 { c.1 = mix(c.1, (c.0 + c.2) * 0.5, 0.15) }
        return clamp(c)
    }

    /// Sombras hacia verde azulado y luces hacia naranja, con un poco más de contraste.
    static func cinematic(_ input: RGB) -> RGB {
        let c = clamp(input)
        let l = luma601(c)
        let sw = 1 - smoothstep(0.15, 0.55, l)
        let hw = smoothstep(0.45, 0.85, l)
        var g = (c.0 + (-0.06) * sw + 0.08 * hw,
                 c.1 + 0.02 * sw + 0.02 * hw,
                 c.2 + 0.08 * sw + (-0.06) * hw)
        g = ((g.0 - 0.5) * 1.08 + 0.5, (g.1 - 0.5) * 1.08 + 0.5, (g.2 - 0.5) * 1.08 + 0.5)
        return clamp(g)
    }

    /// Cielos y vegetación más vivos, más saturación y medios tonos elevados.
    static func anime(_ input: RGB) -> RGB {
        var c = clamp(input)
        if c.2 > c.0 * 1.1 {
            c.1 = min(1, c.1 * 1.25)
            c.2 = min(1, c.2 * 1.15)
        }
        if c.1 > c.2 && c.1 > c.0 {
            c.1 = min(1, c.1 * 1.3)
            c.0 = min(1, c.0 * 1.1)
        }
        let l = luma601(c)
        c = (l + (c.0 - l) * 1.4, l + (c.1 - l) * 1.4, l + (c.2 - l) * 1.4)
        c = clamp(c)
        return (pow(c.0, 0.9), pow(c.1, 0.9), pow(c.2, 0.9))
    }

    /// Escena de día que parece de noche: exposición baja y tinte lunar azul.
    static func dayForNight(_ input: RGB) -> RGB {
        let l = luma709(clamp(input))
        let moon: RGB = (0.12, 0.35, 0.85)
        let night: RGB = (mix(l * 0.5, moon.0 * l * 1.6, 0.75),
                          mix(l * 0.5, moon.1 * l * 1.6, 0.75),
                          mix(l * 0.5, moon.2 * l * 1.6, 0.75))
        return clamp((pow(max(0, night.0), 1.35), pow(max(0, night.1), 1.35), pow(max(0, night.2), 1.35)))
    }

    /// Infrarrojo: la vegetación sube al blanco, el cielo y el agua bajan al negro. Sale en blanco y negro.
    static func infrared(_ input: RGB) -> RGB {
        let c = clamp(input)
        let foliage = clamp(c.1 + c.0 * 0.5 - c.2 * 1.5)
        let sky = clamp(c.2 - (c.0 + c.1) * 0.5)
        let ir = smoothstep(0.08, 0.92, clamp(luma601(c) + foliage * 0.55 - sky * 0.45))
        return (ir, ir, ir)
    }

    /// Sepia clásico.
    static func sepia(_ input: RGB) -> RGB {
        let c = clamp(input)
        return clamp((0.393 * c.0 + 0.769 * c.1 + 0.189 * c.2,
                      0.349 * c.0 + 0.686 * c.1 + 0.168 * c.2,
                      0.272 * c.0 + 0.534 * c.1 + 0.131 * c.2))
    }

    /// Dúo-tono con los colores de la marca Moga: sombras en morado profundo, luces en verde lima.
    static func mogaDuotone(_ input: RGB) -> RGB {
        let t = smoothstep(0.05, 0.95, luma709(clamp(input)))
        let dark: RGB = (0x2A / 255.0, 0x10 / 255.0, 0x50 / 255.0)
        let light: RGB = (0x9A / 255.0, 0xC3 / 255.0, 0x1C / 255.0)
        return (mix(dark.0, light.0, t), mix(dark.1, light.1, t), mix(dark.2, light.2, t))
    }
}
