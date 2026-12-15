import QtQuick
import MogaVideoEdit

// A number edited by dragging it sideways, or typed after a double click.
// One drag is announced as started, moved..., finished.
Item {
    id: scrub
    property real value: 0
    property real step: 0.01 // value change per pixel
    property real from: -1e9
    property real to: 1e9
    property real factor: 1 // shown = value * factor
    property int decimals: 2
    property string suffix: ""
    signal started
    signal moved(real next)
    signal finished

    implicitHeight: 22
    implicitWidth: 120

    function bounded(v) {
        return Math.max(from, Math.min(to, v))
    }

    Rectangle {
        anchors.fill: parent
        radius: 3
        color: Theme.lane
        border.color: area.containsMouse || input.visible ? Theme.accent : Theme.line
    }
    Text {
        anchors.fill: parent
        anchors.leftMargin: 6
        verticalAlignment: Text.AlignVCenter
        visible: !input.visible
        text: (scrub.value * scrub.factor).toFixed(scrub.decimals) + scrub.suffix
        color: Theme.text
        font.pixelSize: 11
        font.family: Theme.mono
    }
    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        preventStealing: true
        cursorShape: Qt.SizeHorCursor
        property real pressX: 0
        property real pressValue: 0
        property bool dragging: false

        function release() {
            if (dragging)
                scrub.finished()
            dragging = false
        }
        onPressed: mouse => {
            pressX = mouse.x
            pressValue = scrub.value
            dragging = false
        }
        onPositionChanged: mouse => {
            if (!pressed)
                return
            if (!dragging && Math.abs(mouse.x - pressX) > 2) {
                dragging = true
                scrub.started()
            }
            if (dragging)
                scrub.moved(scrub.bounded(pressValue + (mouse.x - pressX) * scrub.step
                        * (mouse.modifiers & Qt.ShiftModifier ? 10 : mouse.modifiers & Qt.AltModifier ? 0.1 : 1)))
        }
        onReleased: release()
        onCanceled: release()
        onDoubleClicked: {
            input.text = (scrub.value * scrub.factor).toFixed(scrub.decimals)
            input.visible = true
            input.forceActiveFocus()
            input.selectAll()
        }
    }
    TextInput {
        id: input
        anchors.fill: parent
        anchors.leftMargin: 6
        visible: false
        verticalAlignment: TextInput.AlignVCenter
        color: Theme.text
        selectionColor: Theme.clipVideo
        font.pixelSize: 11
        font.family: Theme.mono
        clip: true
        onAccepted: {
            const typed = Number(text.trim().replace(",", "."))
            visible = false
            if (text.trim() !== "" && isFinite(typed))
                scrub.moved(scrub.bounded(typed / scrub.factor))
        }
        onActiveFocusChanged: if (!activeFocus) visible = false
        Keys.onEscapePressed: visible = false
    }
}
