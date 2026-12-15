import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// The Program viewer and its transport bar (UI/PreviewView.swift).
PanelFrame {
    id: panel
    required property var controller
    property bool loop: false
    property bool fullScreen: false
    readonly property var comp: controller.composition
    signal importRequested
    signal fullScreenRequested
    signal editingDone
    title: "Program"

    // Moves the playhead to the cut before (-1) or after (+1) it.
    function jumpEdit(direction) {
        const now = controller.playhead
        const half = 0.5 / comp.fps
        let target = direction < 0 ? 0 : comp.duration
        for (const row of controller.rows) {
            for (const clip of row.clips) {
                for (const t of [clip.start, clip.start + clip.duration]) {
                    if (direction < 0 && t < now - half && t > target)
                        target = t
                    if (direction > 0 && t > now + half && t < target)
                        target = t
                }
            }
        }
        controller.playhead = target
    }
    function seekTimecode(typed) {
        const parts = typed.trim().split(/[:;]/).map(Number)
        if (typed.trim() === "" || parts.length > 4 || parts.some(v => !isFinite(v) || v < 0))
            return
        if (parts.length === 1) {
            controller.playhead = parts[0] // seconds
            return
        }
        while (parts.length < 4)
            parts.unshift(0)
        controller.playhead = parts[0] * 3600 + parts[1] * 60 + parts[2] + parts[3] / Math.round(comp.fps)
    }
    function aspectLabel() {
        let a = comp.width, b = comp.height
        while (b)
            [a, b] = [b, a % b]
        const w = comp.width / a, h = comp.height / a
        return w > 50 || h > 50 ? (comp.width / comp.height).toFixed(2) + ":1" : w + ":" + h
    }

    // With Loop on, running into the end starts over.
    Connections {
        target: panel.controller
        function onPlayingChanged() {
            const c = panel.controller
            if (panel.loop && !c.playing && panel.comp.duration > 0
                    && c.playhead >= panel.comp.duration - 1.5 / panel.comp.fps)
                Qt.callLater(() => { if (!c.playing) c.togglePlay() })
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.bg

        Item {
            id: stage
            anchors.fill: parent
            anchors.margins: 16
            anchors.bottomMargin: transport.height + 16

            Rectangle {
                readonly property real aspect: panel.comp.width / panel.comp.height
                anchors.centerIn: parent
                width: Math.max(0, Math.min(stage.width, stage.height * aspect))
                height: width / aspect
                color: "black"

                VideoView {
                    objectName: "videoView"
                    anchors.fill: parent
                    frame: panel.controller.frame
                }
            }

            Column {
                anchors.centerIn: parent
                visible: panel.comp.duration <= 0
                spacing: 8
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "Start with your media"
                    color: Theme.text
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "Drag media to the timeline"
                    color: Theme.faint
                    font.pixelSize: 12
                }
                MogaButton {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "Import media"
                    onClicked: panel.importRequested()
                }
            }
        }

        Rectangle {
            id: transport
            // Narrow docks put the buttons above the timecode and the options.
            readonly property bool wide: width >= 660
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 76
            color: Theme.transport

            Rectangle {
                width: parent.width
                height: 1
                color: Theme.hairline
            }

            Column {
                x: 14
                y: transport.wide ? (transport.height - height) / 2 : transport.height - height - 2
                spacing: 0
                Item {
                    width: Math.max(timecode.implicitWidth, typing.visible ? 130 : 0)
                    height: timecode.implicitHeight
                    Text {
                        id: timecode
                        visible: !typing.visible
                        text: panel.controller.playheadTimecode
                        color: Theme.accent
                        font.pixelSize: transport.wide ? 20 : 13
                        font.family: Theme.mono
                        TapHandler {
                            onTapped: {
                                typing.text = panel.controller.playheadTimecode
                                typing.visible = true
                                typing.forceActiveFocus()
                                typing.selectAll()
                            }
                        }
                    }
                    TextInput {
                        id: typing
                        visible: false
                        anchors.fill: parent
                        color: Theme.text
                        selectionColor: Theme.clipVideo
                        font: timecode.font
                        onAccepted: {
                            panel.seekTimecode(text)
                            visible = false
                            panel.editingDone()
                        }
                        onActiveFocusChanged: if (!activeFocus) visible = false
                        Keys.onEscapePressed: {
                            visible = false
                            panel.editingDone()
                        }
                    }
                }
                Text {
                    text: "/ " + panel.controller.timecode(panel.comp.duration)
                          + (panel.controller.rate !== 0 && panel.controller.rate !== 1
                             ? "  " + panel.controller.rate + "×" : "")
                    color: Theme.faint
                    font.pixelSize: transport.wide ? 11 : 9
                    font.family: Theme.mono
                }
            }

            Row {
                x: (parent.width - width) / 2
                y: transport.wide ? (transport.height - height) / 2 : 2
                spacing: 8
                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    glyph: "previousEdit"
                    tip: "Previous edit (Up)"
                    onClicked: panel.jumpEdit(-1)
                }
                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    glyph: "stepBack"
                    tip: "Back one frame (Left)"
                    onClicked: panel.controller.step(-1)
                }
                Button {
                    id: play
                    objectName: "playButton"
                    focusPolicy: Qt.NoFocus
                    implicitWidth: 46
                    implicitHeight: 46
                    padding: 0
                    onClicked: panel.controller.togglePlay()
                    contentItem: Item {
                        TransportIcon {
                            anchors.centerIn: parent
                            width: 18
                            height: 18
                            name: panel.controller.playing ? "pause" : "play"
                            tint: Theme.accentText
                        }
                    }
                    background: Rectangle {
                        radius: 23
                        color: play.down ? Qt.darker(Theme.accent, 1.2) : Theme.accent
                        border.width: 5
                        border.color: play.hovered ? Theme.control : Theme.button
                    }
                }
                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    glyph: "stepForward"
                    tip: "Forward one frame (Right)"
                    onClicked: panel.controller.step(1)
                }
                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    glyph: "nextEdit"
                    tip: "Next edit (Down)"
                    onClicked: panel.jumpEdit(1)
                }
            }

            Row {
                anchors.right: parent.right
                anchors.rightMargin: 10
                y: transport.wide ? (transport.height - height) / 2 : transport.height - height - 4
                spacing: 6
                MogaCombo {
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: 92
                    implicitHeight: 22
                    model: ["Full", "Half", "Quarter"]
                    currentIndex: [1, 2, 4].indexOf(panel.controller.previewDivisor)
                    onActivated: index => panel.controller.previewDivisor = [1, 2, 4][index]
                }
                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "loop"
                    tip: "Loop playback (L)"
                    checked: panel.loop
                    onClicked: panel.loop = !panel.loop
                }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    width: aspectText.implicitWidth + 12
                    height: 18
                    radius: 4
                    color: "transparent"
                    border.color: Theme.stroke
                    Text {
                        id: aspectText
                        anchors.centerIn: parent
                        text: panel.aspectLabel()
                        color: Theme.dim
                        font.pixelSize: 10
                        font.family: Theme.mono
                    }
                }
                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "fullScreen"
                    tip: "Full screen viewer (F)"
                    checked: panel.fullScreen
                    onClicked: panel.fullScreenRequested()
                }
            }
        }

        MogaButton {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 6
            visible: panel.controller.warnings.length > 0
            text: "⚠ " + panel.controller.warnings.length + " not rendered"
            onClicked: warnings.open()

            Popup {
                id: warnings
                y: parent.height + 4
                x: parent.width - width
                width: 340
                contentItem: Column {
                    spacing: 6
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: "This project uses features this version neither shows nor exports:"
                        color: Theme.text
                        font.pixelSize: 12
                        font.bold: true
                    }
                    Repeater {
                        model: panel.controller.warnings
                        delegate: Text {
                            required property string modelData
                            width: parent.width
                            wrapMode: Text.WordWrap
                            text: "• " + modelData
                            textFormat: Text.PlainText
                            color: Theme.dim
                            font.pixelSize: 11
                        }
                    }
                }
            }
        }
    }
}
