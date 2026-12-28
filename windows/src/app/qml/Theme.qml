pragma Singleton
import QtQuick

// The Mac app's themes (MogaVideoEdit/UI/Theme.swift: Palette.moga / dark / grey / amber / light, and Auto,
// which is Light or Dark as the system is). `appearance` is the one the person picked (Settings >
// Appearance, saved in the preferences as "appearance"); every colour below follows it.
QtObject {
    // The transitions every menu offers, in the Mac's order (dipToWhite is left out: the Mac cannot reopen it).
    readonly property var transitionKinds: ["dissolve", "dipToBlack", "wipe", "linearWipe", "blinds", "flash", "blur", "slide", "push", "drop", "color_push", "zoom", "cross_zoom", "vertigo", "whip_pan", "spin", "page_peel", "curtain", "kaleidoscope", "heart", "mosaic", "star", "roll", "neon", "shatter", "wave_curtain", "glitch", "iris", "burn", "pixel_dissolve", "pinwheel", "diamond", "blinds_h", "checker", "spiral", "clock", "stripes", "bricks", "aperture", "box", "zigzag", "noise"]
    readonly property var transitionNames: ["Dissolve", "Dip to Black", "Wipe", "Diagonal Wipe", "Blinds (Vertical)", "Flash", "Blur", "Slide", "Push", "Drop", "Color Push", "Zoom", "Cross Zoom", "Vertigo", "Whip Pan", "Spin", "Page Peel", "Curtain", "Kaleidoscope", "Heart", "Mosaic", "Star", "Roll", "Neon", "Shatter", "Wave Curtain", "Glitch", "Iris", "Burn", "Pixel Dissolve", "Pinwheel", "Diamond", "Blinds (Horizontal)", "Checkerboard", "Spiral", "Clock", "Stripes", "Bricks", "Aperture", "Box", "Zigzag", "Noise"]

    id: theme

    // Menu shortcut labels the person has rebound: default key -> the key shown (set by Main.qml).
    property var reboundKeys: ({})

    readonly property var names: ["auto", "moga", "dark", "grey", "amber", "light"]
    readonly property var titles: ({ auto: "Auto", moga: "Moga", dark: "Dark", grey: "Grey", amber: "Amber", light: "Light" })

    property string appearance: "moga"
    // Auto is Light or Dark as Windows is.
    readonly property string resolved: appearance === "auto" ? (Qt.styleHints.colorScheme === Qt.Light ? "light" : "dark")
                                                              : (names.indexOf(appearance) > 0 ? appearance : "moga")
    readonly property bool isLight: resolved === "light"

    // Every value is the Mac's (Palette.*), in the same order as its initialiser.
    readonly property var palettes: ({
        dark: { bg: "#0A0A0A", panel: "#111111", lane: "#0D0D0D", laneAlt: "#0A0A0A", raised: "#1A1A1A", field: "#181818",
                ink: "#FFFFFF", strokeAlpha: 0.085, hoverAlpha: 0.07,
                text: "#F2F2F0", textDim: "#9A9A96", textFaint: "#7C7C78", onText: "#0A0A0A", accent: "#FF4A1C",
                video: "#1E1E1E", audio: "#151515", textClip: "#1B1B1B", clipStroke: "#2C2C2C", offline: "#5A1F1F",
                hint: "#7C7C78", well: "#262626", control: "#3A3A3A", button: "#242424", buttonHover: "#2E2E2E",
                transport: "#161616", outline: "#2C2C2C", meterLow: "#D9D9D6", chip: "#C9C9C5",
                sheet: "#141414", sheetField: "#1E1E1E", sheetFieldHover: "#262626", sheetFieldStroke: "#2E2E2E", sheetLabel: "#A8A8A4" },
        moga: { bg: "#0C0A12", panel: "#13101C", lane: "#0F0C17", laneAlt: "#0C0A12", raised: "#1C1729", field: "#171324",
                ink: "#C4B5FD", strokeAlpha: 0.11, hoverAlpha: 0.08,
                text: "#F5F3FA", textDim: "#ADA5C0", textFaint: "#8A81A0", onText: "#0C0A12", accent: "#A3E635",
                video: "#4E2178", audio: "#3E5510", textClip: "#53337E", clipStroke: "#7A4DB3", offline: "#5A1F2A",
                hint: "#827898", well: "#241D35", control: "#3A2F54", button: "#241D35", buttonHover: "#31264A",
                transport: "#181324", outline: "#2D2442", meterLow: "#C8BEDA", chip: "#C4B5FD",
                sheet: "#13101C", sheetField: "#1A1527", sheetFieldHover: "#231C35", sheetFieldStroke: "#31264A", sheetLabel: "#ADA5C0" },
        grey: { bg: "#1C1C1C", panel: "#232323", lane: "#1F1F1F", laneAlt: "#1C1C1C", raised: "#2D2D2D", field: "#2A2A2A",
                ink: "#FFFFFF", strokeAlpha: 0.09, hoverAlpha: 0.07,
                text: "#F2F2F0", textDim: "#A6A6A2", textFaint: "#8B8B88", onText: "#1C1C1C", accent: "#FF4A1C",
                video: "#333333", audio: "#2A2A2A", textClip: "#303030", clipStroke: "#444444", offline: "#6A2A2A",
                hint: "#8B8B88", well: "#383838", control: "#4C4C4C", button: "#363636", buttonHover: "#404040",
                transport: "#2A2A2A", outline: "#444444", meterLow: "#D9D9D6", chip: "#CFCFCB",
                sheet: "#262626", sheetField: "#303030", sheetFieldHover: "#383838", sheetFieldStroke: "#424242", sheetLabel: "#AEAEAA" },
        amber: { bg: "#100B06", panel: "#18120A", lane: "#130E08", laneAlt: "#100B06", raised: "#261C10", field: "#22190E",
                 ink: "#FFE8CC", strokeAlpha: 0.09, hoverAlpha: 0.075,
                 text: "#F7E7CF", textDim: "#B39B7C", textFaint: "#927B5E", onText: "#140E07", accent: "#FFA43A",
                 video: "#2E2316", audio: "#21180D", textClip: "#2A1F13", clipStroke: "#45341F", offline: "#5E2414",
                 hint: "#927B5E", well: "#352816", control: "#523F27", button: "#33261A", buttonHover: "#403021",
                 transport: "#21190F", outline: "#3E3022", meterLow: "#E6D6BD", chip: "#D8C6AA",
                 sheet: "#1A140C", sheetField: "#261D13", sheetFieldHover: "#30251A", sheetFieldStroke: "#3A2D1F", sheetLabel: "#B8A182" },
        light: { bg: "#E3E3E0", panel: "#F4F4F2", lane: "#EAEAE7", laneAlt: "#E3E3E0", raised: "#FFFFFF", field: "#FFFFFF",
                 ink: "#000000", strokeAlpha: 0.11, hoverAlpha: 0.055,
                 text: "#1C1C1B", textDim: "#5F5F5B", textFaint: "#686863", onText: "#FFFFFF", accent: "#F0451A",
                 video: "#6A6A67", audio: "#73736F", textClip: "#6A6A67", clipStroke: "#5A5A57", offline: "#9A3A30",
                 hint: "#686863", well: "#D5D5D1", control: "#C6C6C1", button: "#E4E4E1", buttonHover: "#DADAD6",
                 transport: "#E6E6E3", outline: "#C4C4BF", meterLow: "#8C8C87", chip: "#3A3A38",
                 sheet: "#F4F4F2", sheetField: "#FFFFFF", sheetFieldHover: "#F8F8F6", sheetFieldStroke: "#D3D3CE", sheetLabel: "#5F5F5B" }
    })
    readonly property var p: palettes[resolved]

    readonly property color bg: p.bg
    readonly property color panel: p.panel
    readonly property color lane: p.lane
    readonly property color laneAlt: p.laneAlt
    readonly property color raised: p.raised
    readonly property color field: p.field
    readonly property color ink: p.ink
    readonly property color hairline: Qt.rgba(ink.r, ink.g, ink.b, p.strokeAlpha)
    readonly property color hover: Qt.rgba(ink.r, ink.g, ink.b, p.hoverAlpha)
    readonly property color text: p.text
    readonly property color dim: p.textDim
    readonly property color faint: p.textFaint
    readonly property color hint: p.hint
    readonly property color accent: p.accent
    readonly property color accentText: p.onText
    readonly property color error: "#FF4A1C" // the Mac's alert: the same red-orange in every theme
    readonly property color yellow: "#F2C14E" // the Mac's snap / meter yellow
    readonly property color line: p.outline
    readonly property color clipVideo: p.video
    readonly property color clipTitle: p.textClip
    readonly property color clipAudio: p.audio
    readonly property color border: p.clipStroke
    readonly property color offline: p.offline
    readonly property color well: p.well
    readonly property color control: p.control
    readonly property color button: p.button
    readonly property color buttonHover: p.buttonHover
    readonly property color transport: p.transport
    readonly property color meterLow: p.meterLow
    readonly property color chip: p.chip
    readonly property color sheet: p.sheet
    readonly property color sheetField: p.sheetField
    readonly property color sheetHover: p.sheetFieldHover
    readonly property color stroke: p.sheetFieldStroke
    readonly property color label: p.sheetLabel
    // Selected tab: the Moga theme keeps its violet; the others take their ink and accent (the Mac has no such token).
    readonly property color tabSelected: resolved === "moga" ? Qt.rgba(0.655, 0.545, 0.980, 0.18) : Qt.rgba(ink.r, ink.g, ink.b, 0.16)
    readonly property color tabLine: resolved === "moga" ? "#B794F4" : accent

    // Primary buttons and selected states: the Mac's lilac in the Moga theme; lime / orange stay for Export and active chips.
    readonly property color primary: resolved === "moga" ? "#B794F4" : accent
    readonly property color primaryText: resolved === "moga" ? "#1A1030" : p.onText
    readonly property color primarySoft: Qt.rgba(primary.r, primary.g, primary.b, 0.16)
    readonly property string mono: Qt.platform.os === "windows" ? "Consolas" : "Menlo"
}
