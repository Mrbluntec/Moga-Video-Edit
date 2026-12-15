import Foundation

/// The catalogues an agent needs before it can name a valid effect, shape, title animation, particle
/// emitter, transition, stylize look or blend mode. Everything here is read-only: the app's own
/// catalogues are the only truth, so they can't drift from what the tools accept.
@MainActor
enum MCPCatalog {
    // MARK: Effects

    /// The effects set_effects takes, with the kind as the key the fx object asks for, including every parameter and range.
    static func effects() -> Any {
        ["effects": FXLibrary.all.map { d in
            let params: [[String: Any]] = (d.params + [FXLibrary.amountParam]).map { p in
                ["key": p.key, "label": p.label, "default": n(p.def),
                 "min": n(p.range.lowerBound), "max": n(p.range.upperBound)] as [String: Any]
            }
            return ["kind": d.kind, "name": d.name, "category": d.category.rawValue,
                    "blurb": d.blurb, "params": params] as [String: Any]
        }]
    }

    // MARK: Export formats & codecs

    /// All export formats, extensions, available codecs and alpha channel support.
    static func exportFormats() -> Any {
        let formats: [[String: Any]] = ExportSettings.Format.allCases.map { f in
            let codecs: [[String: Any]] = f.availableCodecs.map { c in
                ["name": c.rawValue, "supports_alpha": c.supportsAlpha, "uses_quality": c.usesQuality] as [String: Any]
            }
            var sample = ExportSettings()
            sample.selectFormat(f)
            return [
                "name": f.rawValue,
                "extension": sample.fileExtension,
                "is_video": f.isVideo,
                "is_sequence": f.isSequence,
                "is_audio_only": f.isAudioOnly,
                "supports_alpha": sample.supportsAlpha || f.availableCodecs.contains(where: \.supportsAlpha),
                "codecs": codecs,
            ] as [String: Any]
        }
        return ["formats": formats]
    }

    // MARK: Shapes

    /// The shapes a solid can take, with the measures as set_effects shape asks for them (percent of
    /// the frame's shorter side).
    static func shapes() -> Any {
        ["shapes": ShapeSpec.presets.map { p in
            ["name": p.name, "blurb": p.blurb, "kind": p.spec.kind.rawValue,
             "width": n(p.spec.width * 100), "height": n(p.spec.height * 100),
             "points": p.spec.points, "corner": n(p.spec.corner), "inner": n(p.spec.inner)] as [String: Any]
        }]
    }

    // MARK: Title animations

    /// The animations a title can have; the preset is what set_title_style animation asks for.
    static func textPresets() -> Any {
        ["presets": TextAnim.Preset.allCases.map { p in
            ["preset": p.rawValue, "label": p.label, "blurb": textBlurbs[p.rawValue] ?? ""] as [String: Any]
        }]
    }

    private static let textBlurbs: [String: String] = [
        "fade": "The pieces fade in.",
        "rise": "The pieces rise into place.",
        "drop": "The pieces drop into place.",
        "slide": "The pieces slide in from the side.",
        "pop": "The pieces pop in.",
        "typewriter": "The text appears letter by letter.",
    ]

    // MARK: Particles

    /// The particle emitters a solid can have, with the numbers as set_effects particles asks for
    /// them (speed, gravity, size and position in the same scale the tool takes).
    static func particles() -> Any {
        let out: [[String: Any]] = ParticleSpec.presets.map { p in
            let s = p.spec
            return ["name": p.name, "blurb": p.blurb, "sprite": s.sprite.rawValue,
                    "rate": n(s.rate), "life": n(s.life),
                    "speed": n(s.speed * 100), "angle": n(s.angle), "spread": n(s.spread),
                    "gravity": n(s.gravity * 100),
                    "size": n(s.size * 100), "size_end": n(s.sizeEnd * 100),
                    "x": n(s.x * 100), "y": n(s.y * 100),
                    "color": MCPTools.hex(s.endColor)]
        }
        return ["particles": out]
    }

    // MARK: Transitions

    /// The transitions set_transition takes; the kind is what it asks for.
    static func transitions() -> Any {
        ["transitions": TransitionKind.allCases.map { k in
            ["kind": k.rawValue, "label": k.label] as [String: Any]
        }]
    }

    // MARK: Stylize

    /// The stylize looks: the six one-click styles of the Effects panel and the presets that set
    /// several settings at once.
    static func stylize() -> Any {
        var out: [[String: Any]] = []
        for s in styles {
            out.append(["name": s.name, "kind": "style", "blurb": s.blurb, "values": values(s.value)] as [String: Any])
        }
        for p in Stylize.presets {
            out.append(["name": p.name, "kind": "preset", "blurb": presetBlurb(p.value), "values": values(p.value)] as [String: Any])
        }
        return ["styles": out]
    }

    /// The six one-click styles of the Effects panel's Stylize group, with the values it applies.
    private static let styles: [(name: String, blurb: String, value: Stylize)] = [
        ("Vignette", "Darkens the edges.", Stylize(vignette: 55)),
        ("Film Grain", "Moving film grain.", Stylize(grain: 45)),
        ("Chromatic Aberration", "Splits red and blue like a cheap lens.", Stylize(aberration: 50)),
        ("Pixelate", "Big square pixels.", Stylize(pixelate: 35)),
        ("Glitch", "Bands that jump sideways.", Stylize(glitch: 55)),
        ("Mirror", "Reflects one half over the other.", Stylize(mirror: .left)),
    ]

    /// The settings a look sets, as the names the catalogue uses.
    private static func values(_ v: Stylize) -> [String: Any] {
        ["vignette": n(v.vignette), "grain": n(v.grain), "chromatic_aberration": n(v.aberration),
         "pixelate": n(v.pixelate), "glitch": n(v.glitch), "mirror": v.mirror.rawValue]
    }

    /// What a preset sets, said out loud.
    private static func presetBlurb(_ v: Stylize) -> String {
        var parts: [String] = []
        if v.vignette > 0 { parts.append("vignette \(Int(v.vignette.rounded()))") }
        if v.grain > 0 { parts.append("grain \(Int(v.grain.rounded()))") }
        if v.aberration > 0 { parts.append("chromatic aberration \(Int(v.aberration.rounded()))") }
        if v.pixelate > 0 { parts.append("pixelate \(Int(v.pixelate.rounded()))") }
        if v.glitch > 0 { parts.append("glitch \(Int(v.glitch.rounded()))") }
        if v.mirror != .none { parts.append("mirror \(v.mirror.rawValue)") }
        guard !parts.isEmpty else { return "Sets nothing." }
        return "Sets " + parts.joined(separator: ", ") + "."
    }

    // MARK: Blend modes

    /// The blend modes set_effects blend takes; the kind is what it asks for.
    static func blendModes() -> Any {
        ["modes": BlendMode.allCases.map { m in
            ["kind": m.rawValue, "label": m.label] as [String: Any]
        }]
    }

    // MARK: Numbers

    /// A number for the JSON, with the decimals trimmed (60, not 60.00000000000001).
    private static func n(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}
