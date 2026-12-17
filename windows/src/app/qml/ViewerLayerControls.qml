import QtQuick
import MogaVideoEdit

// The picked layer's bounding box over the viewer, with the handles of PreviewView.swift: drag the picture
// to move it (snaps to the centre within 5 px, whole pixels), the corners scale it, the round handle above
// turns it (Shift: 15 degree steps). One drag is one undo step (beginEdit .. endEdit).
// Titles have no box: a drag anywhere moves them (text.x / text.y), as on the Mac. A video clip with a
// tracking target also shows it, to be dragged onto what is to be followed.
Item {
    id: overlay
    required property var controller
    // Width and height of the picture this sits on; the item itself is that picture.
    readonly property var sel: controller.selected
    readonly property bool shown: !controller.playing && sel.visual === true && sel.kind !== "text"
    readonly property bool movable: !controller.playing && sel.visual === true
    readonly property real fitW: sel.fitW === undefined ? 1 : sel.fitW
    readonly property real fitH: sel.fitH === undefined ? 1 : sel.fitH
    // The box is drawn where the renderer puts the picture (viewScale, boxCx...), not from the raw Inspector values.
    readonly property real layerScale: sel.viewScale === undefined ? 1 : sel.viewScale
    readonly property real cx: width * (sel.boxCx === undefined ? 0.5 : sel.boxCx)
    readonly property real cy: height * (sel.boxCy === undefined ? 0.5 : sel.boxCy)
    readonly property real boxW: Math.max(4, width * fitW * layerScale)
    readonly property real boxH: Math.max(4, height * fitH * layerScale)
    // The picture is dragged by what is under the pointer; no box means nothing to drag.
    property bool moveOnly: false
    signal interacted

    function compW() { return Math.max(1, controller.composition.width) }
    function compH() { return Math.max(1, controller.composition.height) }
    function snap(v, size, compSize) {
        if (Math.abs(v) * size < 5)
            return 0
        return Math.round(v * compSize) / compSize
    }

    // Moving: the whole picture is the grip, as on the Mac.
    MouseArea {
        id: mover
        anchors.fill: parent
        enabled: overlay.movable
        property real startX
        property real startY
        property real px
        property real py
        cursorShape: pressed ? Qt.ClosedHandCursor : Qt.ArrowCursor
        onPressed: mouse => {
            startX = overlay.sel.x
            startY = overlay.sel.y
            px = mouse.x
            py = mouse.y
            overlay.controller.beginEdit("Move Layer")
        }
        onPositionChanged: mouse => {
            if (!pressed)
                return
            const title = overlay.sel.kind === "text" // no centre snap; its middle stays inside the frame
            const move = (start, delta, size, compSize) => title
                ? Math.max(-0.5, Math.min(0.5, start + delta / size))
                : overlay.snap(start + delta / size, size, compSize)
            const nx = move(startX, mouse.x - px, overlay.width, overlay.compW())
            const ny = move(startY, mouse.y - py, overlay.height, overlay.compH())
            overlay.controller.setClipValue("x", nx)
            overlay.controller.setClipValue("y", ny)
        }
        onReleased: { overlay.controller.endEdit(); overlay.interacted() }
        onCanceled: overlay.controller.endEdit()
    }

    Item {
        id: box
        visible: overlay.shown
        x: overlay.cx - overlay.boxW / 2
        y: overlay.cy - overlay.boxH / 2
        width: overlay.boxW
        height: overlay.boxH
        rotation: overlay.sel.viewRotation === undefined ? 0 : overlay.sel.viewRotation
        transformOrigin: Item.Center

        Rectangle {
            anchors.fill: parent
            color: "transparent"
            border.color: Theme.accent
            border.width: 1
        }
        Rectangle {
            x: parent.width / 2
            y: -22
            width: 1
            height: 22
            color: Theme.accent
        }

        // The four corners scale about the centre: the ratio of the pointer's distance to the centre.
        Repeater {
            model: [{ ax: -1, ay: -1 }, { ax: 1, ay: -1 }, { ax: -1, ay: 1 }, { ax: 1, ay: 1 }]
            delegate: Rectangle {
                id: grip
                required property var modelData
                objectName: "scaleHandle"
                width: 9
                height: 9
                x: modelData.ax < 0 ? -width / 2 : box.width - width / 2
                y: modelData.ay < 0 ? -height / 2 : box.height - height / 2
                color: Theme.bg
                border.color: Theme.accent
                border.width: 1.5
                MouseArea {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    cursorShape: Qt.SizeFDiagCursor
                    // The scale follows the pointer's distance to the layer's pivot (ProjectController::viewerScale,
                    // viewer::scaleByDrag): the corner you took stays under the pointer.
                    onPressed: mouse => {
                        const p = mapToItem(overlay, mouse.x, mouse.y)
                        overlay.controller.viewerGrab(p.x / overlay.width, p.y / overlay.height)
                        overlay.controller.beginEdit("Scale Layer")
                    }
                    onPositionChanged: mouse => {
                        if (!pressed)
                            return
                        const p = mapToItem(overlay, mouse.x, mouse.y)
                        overlay.controller.setClipValue("scale",
                            overlay.controller.viewerScale(p.x / overlay.width, p.y / overlay.height))
                    }
                    onReleased: { overlay.controller.endEdit(); overlay.interacted() }
                    onCanceled: overlay.controller.endEdit()
                }
            }
        }

        Rectangle {
            id: turn
            objectName: "rotateHandle"
            x: parent.width / 2 - width / 2
            y: -22 - height / 2
            width: 11
            height: 11
            radius: 6
            color: Theme.bg
            border.color: Theme.accent
            border.width: 1.5
            MouseArea {
                anchors.centerIn: parent
                width: 22
                height: 22
                cursorShape: Qt.PointingHandCursor
                // Clockwise turns are positive, as in the renderer and the Inspector (viewer::rotateByDrag).
                onPressed: mouse => {
                    const p = mapToItem(overlay, mouse.x, mouse.y)
                    overlay.controller.viewerGrab(p.x / overlay.width, p.y / overlay.height)
                    overlay.controller.beginEdit("Rotate Layer")
                }
                onPositionChanged: mouse => {
                    if (!pressed)
                        return
                    const p = mapToItem(overlay, mouse.x, mouse.y)
                    overlay.controller.setClipValue("rotation",
                        overlay.controller.viewerRotation(p.x / overlay.width, p.y / overlay.height,
                                                          (mouse.modifiers & Qt.ShiftModifier) !== 0))
                }
                onReleased: { overlay.controller.endEdit(); overlay.interacted() }
                onCanceled: overlay.controller.endEdit()
            }
        }
    }

    // The tracking target (TrackTargetHandle of PreviewView.swift).
    Rectangle {
        id: target
        objectName: "trackTarget"
        readonly property var at: overlay.sel.trackView
        visible: overlay.shown && at !== undefined
        width: at === undefined ? 14 : Math.max(14, at.side * overlay.height)
        height: width
        x: at === undefined ? 0 : at.x * overlay.width - width / 2
        y: at === undefined ? 0 : at.y * overlay.height - height / 2
        radius: 3
        color: "transparent"
        border.color: "white"
        border.width: 1.5
        Rectangle { anchors.fill: parent; anchors.margins: -1; radius: 3; color: "transparent"; border.color: "#59000000" }
        Rectangle { anchors.centerIn: parent; width: 12; height: 1.5; color: "white" }
        Rectangle { anchors.centerIn: parent; width: 1.5; height: 12; color: "white" }
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.SizeAllCursor
            property point grab // pointer to the box's middle
            property point from
            property bool editing: false
            onPressed: mouse => {
                const p = mapToItem(overlay, mouse.x, mouse.y)
                grab = Qt.point(target.at.x * overlay.width - p.x, target.at.y * overlay.height - p.y)
                from = p
            }
            onPositionChanged: mouse => {
                if (!pressed)
                    return
                const p = mapToItem(overlay, mouse.x, mouse.y)
                if (!editing) {
                    if (Math.abs(p.x - from.x) + Math.abs(p.y - from.y) < 1)
                        return // a click leaves the measurement alone
                    overlay.controller.beginEdit("Track Target")
                    editing = true
                }
                overlay.controller.dragTrackTarget((p.x + grab.x) / overlay.width, (p.y + grab.y) / overlay.height)
            }
            function finish() {
                if (!editing)
                    return
                editing = false
                overlay.controller.endEdit()
                overlay.interacted()
            }
            onReleased: finish()
            onCanceled: finish()
        }
    }
}
