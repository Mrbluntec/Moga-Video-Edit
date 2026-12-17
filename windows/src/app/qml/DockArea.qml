import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// A tabbed dock (UI/WorkspaceLayout.swift). It draws the tabs; the panels live outside and place
// themselves over `body` with slot().
Rectangle {
    id: dock
    required property var controller
    property string side // "left", "center" or "right"
    property var panels: [] // keys, in tab order
    property string current
    property bool dual: false // centre only: Source beside Program
    property bool bare: false // full screen viewer: the Program alone, no tabs
    property var titles: ({})
    property alias body: body

    signal picked(string key)
    signal closeRequested(string key)
    signal moveRequested(string key, string to)
    signal addRequested(string key)
    signal dualToggled

    readonly property bool sideBySide: dual && panels.indexOf("program") >= 0 && panels.indexOf("source") >= 0
                                       && (current === "program" || current === "source")

    // Where the panel `key` goes inside the body, and whether it shows.
    function slot(key) {
        const width = body.width
        if (bare)
            return { x: 0, width: width, shown: key === "program" }
        if (sideBySide && (key === "program" || key === "source")) {
            const half = Math.floor((width - 1) / 2)
            return key === "source" ? { x: 0, width: half, shown: true }
                                    : { x: half + 1, width: width - half - 1, shown: true }
        }
        return { x: 0, width: width, shown: key === current && panels.indexOf(key) >= 0 }
    }

    color: Theme.panel

    readonly property var glyphs: ({media: "media", effects: "fx", textShape: "aa", color: "palette", program: "program",
                                    source: "source", inspector: "inspector", info: "info"})
    function fullWidth(key) { return 60 + 7 * (titles[key] ?? key).length }
    // When the labels do not all fit, the tabs that are not selected shrink to their icon (as on the Mac).
    readonly property bool crowded: {
        let sum = 0
        for (const k of panels)
            sum += fullWidth(k) + 2
        return sum > width - (side === "center" ? 100 : 40)
    }

    // The "Info" panel: what is open and what is selected.
    component Card: Rectangle {
        id: card
        property string heading
        property var lines: []
        width: parent ? parent.width : 0
        height: content.implicitHeight + 20
        radius: 8
        color: Theme.sheetField
        border.color: Theme.stroke
        Column {
            id: content
            x: 10
            y: 10
            width: parent.width - 20
            spacing: 4
            Text {
                text: card.heading
                color: Theme.faint
                font.pixelSize: 10
                font.weight: Font.DemiBold
                font.letterSpacing: 1.4
            }
            Repeater {
                model: card.lines
                delegate: Text {
                    required property string modelData
                    width: content.width
                    text: modelData
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                    color: Theme.text
                    font.pixelSize: 11
                }
            }
        }
    }

    component InfoPanel: PanelFrame {
        id: info
        required property var controller
        readonly property var comp: controller.composition
        readonly property var clip: controller.selected
        headerShown: false

        Column {
            x: 10
            y: 10
            width: parent.width - 20
            spacing: 8
            Card {
                heading: "SEQUENCE"
                lines: [info.controller.fileName, "Compositions: " + info.controller.compositions.length,
                        "Media items: " + info.controller.media.length]
            }
            Card {
                heading: "COMPOSITION"
                lines: [info.comp.name, "Frame: " + info.comp.width + " × " + info.comp.height,
                        "Frame rate: " + Number(info.comp.fps.toFixed(3)) + " fps",
                        "Duration: " + (info.controller.timeStyle, info.controller.timecode(info.comp.duration))]
            }
            Card {
                heading: "SELECTED CLIP"
                lines: info.clip.id === undefined ? ["No clip selected"]
                       : [info.clip.name, "Type: " + info.clip.kind, "Start: " + info.clip.start,
                          "Length: " + info.clip.duration]
            }
        }
    }

    Item {
        id: bar
        visible: !dock.bare
        width: parent.width
        height: 28
        clip: true

        Row {
            x: 6
            y: 1
            spacing: 2
            Repeater {
                model: dock.panels
                delegate: Rectangle {
                    id: tab
                    required property string modelData
                    readonly property bool active: dock.current === modelData
                                                   || dock.sideBySide && (modelData === "program" || modelData === "source")
                    objectName: "tab_" + modelData
                    // Tabs share the bar when they would not fit at their own size.
                    readonly property bool compact: dock.crowded && !active
                    width: compact ? 30 : Math.min(dock.fullWidth(modelData),
                                    (bar.width - (dualButton.visible ? 90 : 40)) / Math.max(1, dock.panels.length))
                    height: 26
                    radius: 6
                    color: active ? Theme.tabSelected : hover.hovered ? Theme.hover : "transparent"
                    HoverHandler { id: hover }
                    MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                        onClicked: mouse => {
                            // Deferred: changing the layout rebuilds these very tabs.
                            const d = dock, key = tab.modelData
                            if (mouse.button === Qt.RightButton) {
                                tabMenu.key = key
                                tabMenu.popup()
                            } else if (mouse.button === Qt.MiddleButton) {
                                Qt.callLater(() => d.closeRequested(key))
                            } else {
                                d.picked(key)
                            }
                        }
                    }
                    TransportIcon {
                        id: tabIcon
                        x: tab.compact ? 7 : 9
                        anchors.verticalCenter: parent.verticalCenter
                        name: dock.glyphs[tab.modelData] ?? "media"
                        tint: tab.active ? Theme.text : Theme.dim
                    }
                    ToolTip.visible: tab.compact && hover.hovered
                    ToolTip.delay: 400
                    ToolTip.text: dock.titles[tab.modelData] ?? tab.modelData
                    Text {
                        id: heading
                        visible: !tab.compact
                        x: 30
                        width: Math.max(0, tab.width - 52)
                        anchors.verticalCenter: parent.verticalCenter
                        text: dock.titles[tab.modelData] ?? tab.modelData
                        elide: Text.ElideRight
                        color: tab.active ? Theme.text : Theme.dim
                        font.pixelSize: 11
                        font.weight: tab.active ? Font.DemiBold : Font.Normal
                    }
                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 3
                        anchors.verticalCenter: parent.verticalCenter
                        width: 14
                        horizontalAlignment: Text.AlignHCenter
                        visible: !tab.compact && (tab.active || hover.hovered)
                        text: "×"
                        color: closeHover.hovered ? Theme.text : Theme.faint
                        font.pixelSize: 13
                        HoverHandler { id: closeHover }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                const d = dock, key = tab.modelData
                                Qt.callLater(() => d.closeRequested(key))
                            }
                        }
                    }
                    Rectangle {
                        x: 6
                        width: parent.width - 12
                        anchors.bottom: parent.bottom
                        height: 2
                        visible: tab.active
                        color: Theme.tabLine
                    }
                }
            }
            MogaButton {
                width: 22
                height: 22
                y: 2
                leftPadding: 0
                rightPadding: 0
                text: "+"
                onClicked: addMenu.popup()
            }
        }
        MogaButton {
            id: dualButton
            visible: dock.side === "center" && dock.panels.indexOf("source") >= 0 && dock.panels.indexOf("program") >= 0
            anchors.right: parent.right
            anchors.rightMargin: 6
            y: 3
            height: 22
            text: "Dual"
            checked: dock.dual
            onClicked: dock.dualToggled()
        }
    }
    Rectangle {
        visible: !dock.bare
        y: 28
        width: parent.width
        height: 1
        color: Theme.hairline
    }
    Item {
        id: body
        InfoPanel {
            anchors.fill: parent
            controller: dock.controller
            visible: !dock.bare && dock.current === "info"
        }
        anchors.fill: parent
        anchors.topMargin: dock.bare ? 0 : 29
        clip: true

        Text {
            anchors.centerIn: parent
            visible: dock.panels.length === 0
            text: "No panels. Use + to add one."
            color: Theme.faint
            font.pixelSize: 11
        }
        Rectangle {
            visible: !dock.bare && dock.sideBySide
            x: Math.floor((parent.width - 1) / 2)
            width: 1
            height: parent.height
            color: Theme.line
        }
    }

    MogaMenu {
        id: tabMenu
        property string key
        function move(to) {
            const d = dock, k = key
            Qt.callLater(() => d.moveRequested(k, to))
        }
        MogaMenuItem { text: "Move to Left Dock"; enabled: dock.side !== "left"; onTriggered: tabMenu.move("left") }
        MogaMenuItem { text: "Move to Center Dock"; enabled: dock.side !== "center"; onTriggered: tabMenu.move("center") }
        MogaMenuItem { text: "Move to Right Dock"; enabled: dock.side !== "right"; onTriggered: tabMenu.move("right") }
        MogaSeparator {}
        MogaMenuItem {
            text: "Close Tab"
            onTriggered: {
                const d = dock, k = tabMenu.key
                Qt.callLater(() => d.closeRequested(k))
            }
        }
    }
    MogaMenu {
        id: addMenu
        function add(key) {
            const d = dock
            Qt.callLater(() => d.addRequested(key))
        }
        MogaMenuItem { text: "Media"; onTriggered: addMenu.add("media") }
        MogaMenuItem { text: "Effects"; onTriggered: addMenu.add("effects") }
        MogaMenuItem { text: "Text && Shapes"; onTriggered: addMenu.add("textShape") }
        MogaMenuItem { text: "Color"; onTriggered: addMenu.add("color") }
        MogaMenuItem { text: "Program"; onTriggered: addMenu.add("program") }
        MogaMenuItem { text: "Source"; onTriggered: addMenu.add("source") }
        MogaMenuItem { text: "Inspector"; onTriggered: addMenu.add("inspector") }
        MogaMenuItem { text: "Info"; onTriggered: addMenu.add("info") }
    }
}


