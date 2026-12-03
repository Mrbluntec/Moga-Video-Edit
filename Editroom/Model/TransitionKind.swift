import Foundation

/// MOGA: las transiciones de un editor de corte, con el juego completo de Deathcore Desktop.
/// Vive en su propio fichero porque lo usan el motor de render (Engine/Transitions.swift), la interfaz
/// y el MCP.
enum TransitionKind: String, Codable, CaseIterable {
    case dissolve, dipToBlack, wipe
    /// MOGA: de Deathcore Studio (linear_wipe y venetian_blinds).
    case linearWipe, blinds
    /// MOGA: el resto del juego de Deathcore Desktop (su `shaders/copy.frag`), con su identificador original
    /// para que un agente pueda nombrarlas como las nombra Deathcore.
    case flash = "flash"
    case blur = "blur"
    case slide = "slide"
    case push = "push"
    case drop = "drop"
    case colorPush = "color_push"
    case zoom = "zoom"
    case crossZoom = "cross_zoom"
    case vertigo = "vertigo"
    case whipPan = "whip_pan"
    case spin = "spin"
    case pagePeel = "page_peel"
    case curtain = "curtain"
    case kaleidoscope = "kaleidoscope"
    case heart = "heart"
    case mosaic = "mosaic"
    case star = "star"
    case roll = "roll"
    case neon = "neon"
    case shatter = "shatter"
    case waveCurtain = "wave_curtain"
    case glitch = "glitch"
    case iris = "iris"
    case burn = "burn"
    case pixelDissolve = "pixel_dissolve"
    case pinwheel = "pinwheel"
    case diamond = "diamond"
    case blindsH = "blinds_h"
    case checker = "checker"
    case spiral = "spiral"
    case clock = "clock"
    case stripes = "stripes"
    case bricks = "bricks"
    case aperture = "aperture"
    case box = "box"
    case zigzag = "zigzag"
    case noise = "noise"

    var label: String {
        switch self {
        case .dissolve: return "Dissolve"
        case .dipToBlack: return "Dip to Black"
        case .wipe: return "Wipe"
        case .linearWipe: return "Diagonal Wipe"
        case .blinds: return "Blinds (Vertical)"
        case .flash: return "Flash"
        case .blur: return "Blur"
        case .slide: return "Slide"
        case .push: return "Push"
        case .drop: return "Drop"
        case .colorPush: return "Color Push"
        case .zoom: return "Zoom"
        case .crossZoom: return "Cross Zoom"
        case .vertigo: return "Vertigo"
        case .whipPan: return "Whip Pan"
        case .spin: return "Spin"
        case .pagePeel: return "Page Peel"
        case .curtain: return "Curtain"
        case .kaleidoscope: return "Kaleidoscope"
        case .heart: return "Heart"
        case .mosaic: return "Mosaic"
        case .star: return "Star"
        case .roll: return "Roll"
        case .neon: return "Neon"
        case .shatter: return "Shatter"
        case .waveCurtain: return "Wave Curtain"
        case .glitch: return "Glitch"
        case .iris: return "Iris"
        case .burn: return "Burn"
        case .pixelDissolve: return "Pixel Dissolve"
        case .pinwheel: return "Pinwheel"
        case .diamond: return "Diamond"
        case .blindsH: return "Blinds (Horizontal)"
        case .checker: return "Checkerboard"
        case .spiral: return "Spiral"
        case .clock: return "Clock"
        case .stripes: return "Stripes"
        case .bricks: return "Bricks"
        case .aperture: return "Aperture"
        case .box: return "Box"
        case .zigzag: return "Zigzag"
        case .noise: return "Noise"
        }
    }

    /// How the clip comes in: fading up, revealed by a shape, moved, or worked on.
    enum Style { case fade, reveal, motion, effect }
    var style: Style {
        switch self {
        case .dissolve, .dipToBlack: return .fade
        case .slide, .push, .drop, .zoom, .crossZoom, .vertigo, .whipPan, .spin: return .motion
        case .flash, .blur, .glitch, .neon, .mosaic, .shatter, .kaleidoscope, .burn: return .effect
        default: return .reveal
        }
    }

    /// Whether the clip comes in by fading up. The rest bring it in with a shape, a move or an effect,
    /// so fading them up as well would wash the transition out.
    var fadesByOpacity: Bool { style == .fade }

    /// The type code Deathcore gives this transition (`Clip::transitionOutType`).
    var deathcoreCode: Int {
        switch self {
        case .dissolve: return 1
        case .dipToBlack: return 0
        case .slide: return 102
        case .wipe: return 103
        case .zoom: return 104
        case .glitch: return 105
        case .iris: return 106
        case .burn: return 107
        case .pixelDissolve: return 108
        case .crossZoom: return 109
        case .linearWipe: return 110
        case .colorPush: return 111
        case .pinwheel: return 112
        case .push: return 113
        case .drop: return 114
        case .spin: return 115
        case .whipPan: return 116
        case .pagePeel: return 117
        case .flash: return 118
        case .curtain: return 119
        case .kaleidoscope: return 120
        case .heart: return 121
        case .vertigo: return 122
        case .mosaic: return 123
        case .star: return 124
        case .roll: return 125
        case .neon: return 126
        case .shatter: return 127
        case .blur: return 128
        case .waveCurtain: return 129
        case .diamond: return 130
        case .blindsH: return 131
        case .blinds: return 132
        case .checker: return 133
        case .spiral: return 134
        case .clock: return 135
        case .stripes: return 136
        case .bricks: return 137
        case .aperture: return 138
        case .box: return 139
        case .zigzag: return 140
        case .noise: return 141
        }
    }

    /// The names Deathcore gives the ones this editor already had, so an agent can use either vocabulary.
    static let aliases: [String: TransitionKind] = [
        "fade": .dissolve, "cross_dissolve": .dissolve,
        "dip_to_black": .dipToBlack,
        "diagonal_wipe": .linearWipe, "linear_wipe": .linearWipe,
        "blinds_v": .blinds, "venetian_blinds": .blinds, "blinds_vertical": .blinds,
        "blinds_h": .blindsH, "blinds_horizontal": .blindsH,
        "cross_zoom": .crossZoom, "crosszoom": .crossZoom,
        "whip": .whipPan, "whip_pan": .whipPan,
        "page_peel": .pagePeel, "page_turn": .pagePeel,
        "wave_curtain": .waveCurtain, "wavy_curtain": .waveCurtain,
        "pixel_dissolve": .pixelDissolve, "pixel": .pixelDissolve,
        "color_push": .colorPush, "diagonal": .linearWipe,
        "checkerboard": .checker, "clock_wipe": .clock, "spiral_wipe": .spiral,
    ]

    /// The transition with this name: its own, or the one Deathcore calls it.
    static func named(_ s: String) -> TransitionKind? {
        if let k = TransitionKind(rawValue: s) { return k }
        let norm = s.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        if let k = TransitionKind(rawValue: norm) { return k }
        return aliases[norm]
    }
}
