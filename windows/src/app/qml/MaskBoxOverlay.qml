import QtQuick
import MogaVideoEdit

// Rectangle and ellipse masks in the viewer (Windows addition: the Mac edits their x / y / size / corner in the
// Inspector only). With a shape chosen in the viewer's bar, a drag over the picture draws one (Shift: square,
// Alt: from the centre). Otherwise the picked mask shows its box with eight handles that resize it (Shift on a
// corner keeps the shape, Alt resizes about the centre) and, for a rectangle, a round grip that sets its corner
// radius; the dot in the middle of any rectangle / ellipse mask carries it and picks it. The box follows the
// clip's own transform and the mask's offset, as the renderer paints it. All of the editing is
// ProjectController::mask*; one press..release is one undo step. A press that lands on no grip passes through
// to the layer controls below.
Item {
    id: overlay
    required property var controller
    readonly property var sel: controller.selected
    readonly property bool maskable: sel.visual === true && sel.kind !== "text"
    readonly property string tool: controller.maskTool
    readonly property bool drawing: tool !== ""
    readonly property int picked: controller.maskPicked
    readonly property bool shown: !controller.playing && !controller.penOn && maskable
    readonly property color ink: "#F59E0B"
    signal interacted

    // [{mask, handle, x, y}] with x, y in fractions of the frame: re-read when the selection, the playhead, the pick or an undo / redo moves.
    readonly property var grips: shown && !drawing ? (sel, controller.playhead, controller.maskPicked, controller.composition, controller.canUndo, controller.canRedo,
                                                            controller.maskGrips()) : []
    readonly property var corners: {
        const order = ["topLeft", "topRight", "bottomRight", "bottomLeft"]
        const out = []
        for (const name of order) {
            for (const g of grips)
                if (g.mask === picked && g.handle === name)
                    out.push(Qt.point(g.x * width, g.y * height))
        }
        return out
    }

    Canvas {
        id: frame
        anchors.fill: parent
        visible: overlay.corners.length === 4
        renderTarget: Canvas.Image
        onPaint: {
            const g = getContext("2d")
            g.reset()
            const c = overlay.corners
            if (c.length !== 4)
                return
            g.strokeStyle = "#F59E0B"
            g.lineWidth = 1
            g.setLineDash([4, 3])
            g.beginPath()
            g.moveTo(c[0].x, c[0].y)
            for (let i = 1; i < 4; ++i)
                g.lineTo(c[i].x, c[i].y)
            g.closePath()
            g.stroke()
        }
        Connections {
            target: overlay
            function onCornersChanged() { frame.requestPaint() }
        }
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
    }

    Repeater {
        model: overlay.grips.length
        delegate: Rectangle {
            id: dot
            required property int index
            readonly property var grip: overlay.grips[index]
            objectName: "maskHandle"
            property string handle: grip ? grip.handle : ""
            property int mask: grip ? grip.mask : -1
            visible: grip !== undefined
            readonly property bool centre: handle === "move"
            readonly property bool round: centre || handle === "radius"
            width: centre ? 9 : handle === "radius" ? 10 : 8
            height: width
            radius: round ? width / 2 : 1
            x: grip ? grip.x * overlay.width - width / 2 : 0
            y: grip ? grip.y * overlay.height - height / 2 : 0
            color: centre ? (mask === overlay.picked ? overlay.ink : "transparent") : handle === "radius" ? overlay.ink : "white"
            border.color: centre ? overlay.ink : "#CC000000"
            border.width: centre ? 1.5 : 0.75
        }
    }

    // One area over the picture: with a shape chosen it draws; otherwise it takes the press only when a grip is under it.
    MouseArea {
        id: area
        objectName: "maskCapture"
        anchors.fill: parent
        enabled: overlay.shown && (overlay.drawing || overlay.grips.length > 0)
        acceptedButtons: Qt.LeftButton
        cursorShape: overlay.drawing ? Qt.CrossCursor : Qt.ArrowCursor
        onPressed: mouse => {
            if (!overlay.controller.maskPress(mouse.x / width, mouse.y / height, height))
                mouse.accepted = false
        }
        onPositionChanged: mouse => {
            if (pressed)
                overlay.controller.maskDrag(mouse.x / width, mouse.y / height, height,
                                            (mouse.modifiers & Qt.ShiftModifier) !== 0,
                                            (mouse.modifiers & Qt.AltModifier) !== 0)
        }
        onReleased: { overlay.controller.maskRelease(); overlay.interacted() }
        onCanceled: overlay.controller.maskRelease()
    }

    // The hint over the picture while a shape is chosen.
    Rectangle {
        objectName: "maskBar"
        visible: overlay.drawing && !overlay.controller.playing
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 8
        width: Math.min(parent.width - 16, barRow.implicitWidth + 24)
        height: 30
        radius: 8
        color: "#C2000000"
        border.color: "#24FFFFFF"
        Row {
            id: barRow
            anchors.centerIn: parent
            spacing: 8
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: overlay.tool === "ellipse" ? "Ellipse Mask" : "Rectangle Mask"
                font.pixelSize: 11
                font.weight: Font.DemiBold
                color: overlay.ink
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: overlay.width > 520
                text: overlay.maskable ? "Drag to draw · Shift: square · Alt: from centre · Esc: cancel"
                                       : "Pick a layer first"
                font.pixelSize: 10
                color: "#B8FFFFFF"
            }
        }
    }
}
