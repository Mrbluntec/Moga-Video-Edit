pragma Singleton
import QtQuick

// The "moga" theme of the Mac app (MogaVideoEdit/UI/Theme.swift).
QtObject {
    readonly property color bg: "#0C0A12"
    readonly property color panel: "#13101C"
    readonly property color lane: "#0F0C17"
    readonly property color raised: "#1C1729"
    readonly property color field: "#171324"
    readonly property color ink: "#C4B5FD"
    readonly property color hairline: Qt.rgba(ink.r, ink.g, ink.b, 0.11)
    readonly property color hover: Qt.rgba(ink.r, ink.g, ink.b, 0.08)
    readonly property color text: "#F5F3FA"
    readonly property color dim: "#ADA5C0"
    readonly property color faint: "#8A81A0"
    readonly property color accent: "#A3E635"
    readonly property color accentText: "#0C0A12"
    readonly property color error: "#FF4A1C"
    readonly property color yellow: "#F2C14E"
    readonly property color line: "#2D2442"
    readonly property color clipVideo: "#4E2178"
    readonly property color clipTitle: "#53337E"
    readonly property color clipAudio: "#3E5510"
    readonly property color border: "#7A4DB3"
    readonly property color offline: "#5A1F2A"
    readonly property color well: "#241D35"
    readonly property color control: "#3A2F54"
    readonly property color button: "#241D35"
    readonly property color buttonHover: "#31264A"
    readonly property color transport: "#181324"
    readonly property color sheet: "#13101C"
    readonly property color sheetField: "#1A1527"
    readonly property color sheetHover: "#231C35"
    readonly property color stroke: "#31264A"
    readonly property color label: "#ADA5C0"
    readonly property color tabSelected: Qt.rgba(0.655, 0.545, 0.980, 0.18)
    readonly property color tabLine: "#B794F4"

    readonly property string mono: Qt.platform.os === "windows" ? "Consolas" : "Menlo"
}
