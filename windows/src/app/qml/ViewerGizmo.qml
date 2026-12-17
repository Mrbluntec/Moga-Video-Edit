import QtQuick
import MogaVideoEdit

// The X / Y / Z arrows on the picked layer (Axis3DGizmoOverlay of PreviewView.swift): X and Y on every
// picture and title, Z too on 3D layers and lights. Drag an arrow's letter to move along that axis.
// Cameras have none: the Mac shows theirs only in the inspection views, which this port lacks.
Item {
    id: root
    required property var controller
    signal interacted
    readonly property var sel: controller.selected
    readonly property var g: sel.gizmo

    readonly property bool shown: !controller.playing && g !== undefined
    readonly property point origin: shown ? Qt.point(g.o[0] * width, g.o[1] * height) : Qt.point(0, 0)

    // Where an arrow ends on screen: along the projected axis, 44..92 px long; a fixed direction when the
    // axis points at the camera.
    function tip(end, dx, dy, shortest) {
        if (!shown || end === undefined)
            return Qt.point(origin.x + dx, origin.y + dy)
        const vx = end[0] * width - origin.x, vy = end[1] * height - origin.y
        const len = Math.hypot(vx, vy)
        if (len < shortest)
            return Qt.point(origin.x + dx, origin.y + dy)
        const want = Math.min(Math.max(len, 44), 92)
        return Qt.point(origin.x + vx / len * want, origin.y + vy / len * want)
    }

    component Arrow: Item {
        id: arrow
        required property int axis // 0 x, 1 y, 2 z
        required property point end
        required property color tone
        readonly property real dx: end.x - root.origin.x
        readonly property real dy: end.y - root.origin.y
        readonly property real len: Math.max(1, Math.hypot(dx, dy))
        readonly property color ink: grip.pressed ? "#fde047" : tone

        Rectangle {
            x: root.origin.x
            y: root.origin.y - height / 2
            width: arrow.len
            height: grip.containsMouse || grip.pressed ? 3 : 2
            color: arrow.ink
            transformOrigin: Item.Left
            rotation: Math.atan2(arrow.dy, arrow.dx) * 180 / Math.PI
        }
        Rectangle {
            objectName: "gizmo" + "XYZ"[arrow.axis]
            x: arrow.end.x + arrow.dx / arrow.len * 13 - width / 2
            y: arrow.end.y + arrow.dy / arrow.len * 13 - height / 2
            width: 20
            height: 20
            radius: 10
            color: arrow.ink
            border.color: "#80000000"
            Text {
                anchors.centerIn: parent
                text: "XYZ"[arrow.axis]
                color: "white"
                font.pixelSize: 10
                font.bold: true
            }
            MouseArea {
                id: grip
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                property point from
                property point along // unit vector of the arrow when taken
                property real start
                property string key
                property real perPixel // value per viewer pixel along the arrow
                onPressed: mouse => {
                    from = mapToItem(root, mouse.x, mouse.y)
                    along = Qt.point(arrow.dx / arrow.len, arrow.dy / arrow.len)
                    const comp = root.controller.composition
                    const pixels = Math.max(1, comp.width) / Math.max(1, root.width)
                    if (root.sel.kind === "light") {
                        key = ["light.posX", "light.posY", "light.posZ"][arrow.axis]
                        start = root.g.light[arrow.axis]
                        perPixel = pixels
                    } else if (arrow.axis === 2) {
                        key = "posZ"
                        start = root.sel.posZ
                        perPixel = pixels
                    } else {
                        key = arrow.axis === 0 ? "x" : "y"
                        start = arrow.axis === 0 ? root.sel.x : root.sel.y
                        perPixel = 1 / Math.max(1, arrow.axis === 0 ? root.width : root.height)
                    }
                    root.controller.beginEdit("Move " + "XYZ"[arrow.axis])
                }
                onPositionChanged: mouse => {
                    if (!pressed)
                        return
                    const p = mapToItem(root, mouse.x, mouse.y)
                    let value = start + ((p.x - from.x) * along.x + (p.y - from.y) * along.y) * perPixel
                    if (key === "posZ")
                        value = Math.round(Math.max(-4000, Math.min(4000, value)))
                    else if (key.startsWith("light."))
                        value = Math.round(value)
                    root.controller.setClipValue(key, value)
                }
                onReleased: { root.controller.endEdit(); root.interacted() }
                onCanceled: root.controller.endEdit()
            }
        }
    }

    Item {
        anchors.fill: parent
        visible: root.shown
        Arrow {
            axis: 2
            tone: "#0a84ff"
            visible: root.shown && root.g.threeD
            end: root.tip(root.shown ? root.g.z : undefined, -38, 38, 22)
        }
        Arrow { axis: 1; tone: "#30d158"; end: root.tip(root.shown ? root.g.y : undefined, 0, 62, 18) }
        Arrow { axis: 0; tone: "#ff453a"; end: root.tip(root.shown ? root.g.x : undefined, 62, 0, 18) }
        Rectangle {
            x: root.origin.x - 4.5
            y: root.origin.y - 4.5
            width: 9
            height: 9
            radius: 4.5
            color: "#a6000000"
            border.color: "#f2ffffff"
            border.width: 1.5
        }
    }
}
