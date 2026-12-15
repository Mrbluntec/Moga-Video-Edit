import QtQuick
import MogaVideoEdit

// The Pen tool over the viewer (PreviewView.swift VectorMaskHandles and PenToolEmptyCanvas): the outline of
// every mask of the picked clip, a dot on each point and the Bézier handles of the picked point.
//   Pen on  : click adds a point (on an outline it inserts one there, on the first point of an open path it
//             closes it), dragging while adding pulls the curve out, a new path starts when none is open,
//             dragging a point or handle edits it (Alt breaks the handle), double click on a point makes it
//             smooth or a corner, right click opens the point's menu, Delete removes the picked point.
//   Pen off : the points and handles of the clip's masks can still be dragged.
// All of the editing is ProjectController::pen*, in the masks' own space; one press..release is one undo step.
Item {
    id: pen
    required property var controller
    readonly property var sel: controller.selected
    readonly property bool penOn: controller.penOn
    readonly property bool maskable: sel.visual === true && sel.kind !== "text"
    readonly property var masks: maskable && sel.vectorMasks !== undefined ? sel.vectorMasks : []
    // Where the clip's own picture lands in the frame: x' = m0 x + m2 y + m4, y' = m1 x + m3 y + m5 (fractions).
    readonly property var matrix: (sel, controller.playhead, controller.pictureToFrame())
    readonly property int activeMask: controller.penMask
    readonly property int pickedVertex: controller.penVertex
    readonly property color blue: "#38BDF8"
    readonly property bool shown: !controller.playing && (penOn || masks.length > 0)
    signal interacted

    function toView(px, py, mask) {
        const m = matrix
        const x = px + (mask.offsetX || 0)
        const y = py + (mask.offsetY || 0)
        return Qt.point((m[0] * x + m[2] * y + m[4]) * width, (m[1] * x + m[3] * y + m[5]) * height)
    }
    function verticesOf(mask) {
        return mask.path && mask.path.vertices ? mask.path.vertices : []
    }
    function tangent(v, key) {
        return Math.abs(v[key + "X"]) > 1e-4 || Math.abs(v[key + "Y"]) > 1e-4
    }

    // Every point (kind 0), then the handles shown (kind 1 in, 2 out): the handles come last so the
    // grips already made keep their place while a point is picked.
    readonly property var vertexGrips: {
        const out = []
        for (let i = 0; i < masks.length; ++i) {
            const vs = verticesOf(masks[i])
            for (let j = 0; j < vs.length; ++j)
                out.push({ kind: 0, mask: i, vertex: j, pos: toView(vs[j].x, vs[j].y, masks[i]),
                           firstOpen: penOn && i === activeMask && j === 0 && masks[i].path.closed !== true && vs.length >= 3 })
        }
        return out
    }
    readonly property var handleGrips: {
        const out = []
        for (let i = 0; i < masks.length; ++i) {
            const vs = verticesOf(masks[i])
            for (let j = 0; j < vs.length; ++j) {
                const v = vs[j]
                const shownHere = (i === activeMask && j === pickedVertex) || (penOn && i === activeMask)
                if (!shownHere)
                    continue
                const from = toView(v.x, v.y, masks[i])
                if (tangent(v, "in"))
                    out.push({ kind: 1, mask: i, vertex: j, pos: toView(v.x + v.inX, v.y + v.inY, masks[i]), from: from })
                if (tangent(v, "out"))
                    out.push({ kind: 2, mask: i, vertex: j, pos: toView(v.x + v.outX, v.y + v.outY, masks[i]), from: from })
            }
        }
        return out
    }
    readonly property var grips: vertexGrips.concat(handleGrips)

    function gripAt(x, y) { // a point (not a handle) under (x, y), for the menu and the double click
        for (const g of vertexGrips)
            if (Math.hypot(g.pos.x - x, g.pos.y - y) <= 10)
                return g
        return null
    }

    Canvas {
        id: canvas
        anchors.fill: parent
        visible: pen.shown
        renderTarget: Canvas.Image
        onPaint: {
            const g = getContext("2d")
            g.reset()
            for (let i = 0; i < pen.masks.length; ++i) {
                const m = pen.masks[i]
                const vs = pen.verticesOf(m)
                if (vs.length < 2)
                    continue
                const active = pen.penOn && i === pen.activeMask
                const at = (x, y) => pen.toView(x, y, m)
                const curve = (a, b) => {
                    const c1 = at(a.x + a.outX, a.y + a.outY), c2 = at(b.x + b.inX, b.y + b.inY), p = at(b.x, b.y)
                    g.bezierCurveTo(c1.x, c1.y, c2.x, c2.y, p.x, p.y)
                }
                const first = at(vs[0].x, vs[0].y)
                g.beginPath()
                g.moveTo(first.x, first.y)
                for (let k = 1; k < vs.length; ++k)
                    curve(vs[k - 1], vs[k])
                if (m.path.closed && vs.length > 2) {
                    curve(vs[vs.length - 1], vs[0])
                    g.closePath()
                }
                const subtract = m.mode === "subtract"
                g.lineWidth = active ? 1.8 : 1.2
                g.strokeStyle = active ? "#38BDF8" : subtract ? "rgba(255,255,255,0.55)" : "rgba(255,255,255,0.9)"
                g.setLineDash(subtract ? [4, 3] : [])
                g.stroke()
            }
            // The antennae of the handles.
            g.setLineDash([])
            g.strokeStyle = "rgba(56,189,248,0.75)"
            g.lineWidth = 1
            for (const h of pen.handleGrips) {
                g.beginPath()
                g.moveTo(h.from.x, h.from.y)
                g.lineTo(h.pos.x, h.pos.y)
                g.stroke()
            }
        }
        Connections {
            target: pen
            function onGripsChanged() { canvas.requestPaint() }
            function onMasksChanged() { canvas.requestPaint() }
            function onShownChanged() { canvas.requestPaint() }
        }
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
    }

    // The dots.
    Repeater {
        model: pen.shown ? pen.vertexGrips.length : 0
        delegate: Rectangle {
            id: dot
            required property int index
            readonly property var grip: pen.vertexGrips[index]
            objectName: "penPoint"
            visible: grip !== undefined
            readonly property bool picked: grip !== undefined && grip.mask === pen.activeMask && grip.vertex === pen.pickedVertex
            width: grip && (grip.firstOpen || picked) ? 10 : 8
            height: width
            radius: width / 2
            x: grip ? grip.pos.x - width / 2 : 0
            y: grip ? grip.pos.y - height / 2 : 0
            color: grip && grip.firstOpen ? pen.blue : picked ? "#FF4A1C" : "white"
            border.color: "#80000000"
            border.width: 0.75
        }
    }
    Repeater {
        model: pen.shown ? pen.handleGrips.length : 0
        delegate: Rectangle {
            id: handleDot
            required property int index
            readonly property var grip: pen.handleGrips[index]
            objectName: "penHandle"
            visible: grip !== undefined
            width: 7
            height: 7
            radius: 3.5
            x: grip ? grip.pos.x - 3.5 : 0
            y: grip ? grip.pos.y - 3.5 : 0
            color: pen.blue
            border.color: "#80000000"
            border.width: 0.5
        }
    }

    // Pen on: the whole picture takes the mouse.
    MouseArea {
        id: capture
        objectName: "penCapture"
        anchors.fill: parent
        enabled: pen.penOn
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.CrossCursor
        onPressed: mouse => {
            if (mouse.button === Qt.RightButton) {
                const g = pen.gripAt(mouse.x, mouse.y)
                if (g)
                    nodeMenu.openFor(g, mouse.x, mouse.y)
                return
            }
            pen.controller.penPress(mouse.x / width, mouse.y / height, height)
        }
        onPositionChanged: mouse => {
            if (pressed && (mouse.buttons & Qt.LeftButton))
                pen.controller.penDrag(mouse.x / width, mouse.y / height, height, (mouse.modifiers & Qt.AltModifier) !== 0)
        }
        onReleased: mouse => {
            if (mouse.button === Qt.LeftButton) {
                pen.controller.penRelease()
                pen.interacted()
            }
        }
        onCanceled: pen.controller.penRelease()
        onDoubleClicked: mouse => {
            const g = pen.gripAt(mouse.x, mouse.y)
            if (g)
                pen.controller.penToggleSmooth(g.mask, g.vertex)
        }
    }

    // Pen off: only the points and handles take the mouse, so the rest still moves the layer.
    Repeater {
        model: pen.shown && !pen.penOn ? pen.grips.length : 0
        delegate: MouseArea {
            id: grab
            required property int index
            readonly property var grip: pen.grips[index]
            objectName: "penGrip"
            visible: grip !== undefined
            width: 20
            height: 20
            x: grip ? grip.pos.x - 10 : 0
            y: grip ? grip.pos.y - 10 : 0
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: Qt.PointingHandCursor
            function inPen(mouse) { return mapToItem(pen, mouse.x, mouse.y) }
            onPressed: mouse => {
                if (!grip)
                    return
                if (mouse.button === Qt.RightButton) {
                    if (grip.kind === 0)
                        nodeMenu.openFor(grip, grip.pos.x, grip.pos.y)
                    return
                }
                const p = inPen(mouse)
                pen.controller.penPress(p.x / pen.width, p.y / pen.height, pen.height)
            }
            onPositionChanged: mouse => {
                if (!pressed || !(mouse.buttons & Qt.LeftButton))
                    return
                const p = inPen(mouse)
                pen.controller.penDrag(p.x / pen.width, p.y / pen.height, pen.height, (mouse.modifiers & Qt.AltModifier) !== 0)
            }
            onReleased: mouse => {
                if (mouse.button === Qt.LeftButton) {
                    pen.controller.penRelease()
                    pen.interacted()
                }
            }
            onCanceled: pen.controller.penRelease()
            onDoubleClicked: if (grip && grip.kind === 0) pen.controller.penToggleSmooth(grip.mask, grip.vertex)
        }
    }

    MogaMenu {
        id: nodeMenu
        property int maskIndex: -1
        property int vertexIndex: -1
        readonly property bool closedPath: maskIndex >= 0 && maskIndex < pen.masks.length
                                           && pen.masks[maskIndex].path.closed === true
        function openFor(grip, x, y) {
            maskIndex = grip.mask
            vertexIndex = grip.vertex
            pen.controller.penSelect(grip.mask, grip.vertex)
            popup(x, y)
        }
        MogaMenuItem { text: "Toggle Smooth / Corner"; onTriggered: pen.controller.penToggleSmooth(nodeMenu.maskIndex, nodeMenu.vertexIndex) }
        MogaMenuItem { text: nodeMenu.closedPath ? "Open Path" : "Close Path"; onTriggered: pen.controller.penToggleClosed(nodeMenu.maskIndex) }
        MogaSeparator {}
        MogaMenuItem { text: "Delete Point"; onTriggered: pen.controller.penDeleteVertex(nodeMenu.maskIndex, nodeMenu.vertexIndex) }
    }

    // The bar over the picture.
    component PenChip: Rectangle {
        id: chip
        property string label
        property bool strong: false
        property bool on: false
        property color tint: "#24FFFFFF"
        signal clicked
        implicitWidth: chipText.implicitWidth + 16
        implicitHeight: 20
        radius: 10
        color: strong ? tint : (on ? "#38FFFFFF" : "#24FFFFFF")
        Text {
            id: chipText
            anchors.centerIn: parent
            text: chip.label
            font.pixelSize: 11
            font.weight: Font.DemiBold
            color: chip.strong ? "black" : "white"
        }
        MouseArea { anchors.fill: parent; onClicked: chip.clicked() }
    }
    Rectangle {
        id: bar
        objectName: "penBar"
        visible: pen.penOn && pen.shown
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 8
        width: Math.min(parent.width - 16, barRow.implicitWidth + 24)
        height: 30
        radius: 8
        color: "#C2000000"
        border.color: "#24FFFFFF"
        readonly property var active: pen.activeMask >= 0 && pen.activeMask < pen.masks.length ? pen.masks[pen.activeMask] : null
        readonly property int count: active && active.path && active.path.vertices ? active.path.vertices.length : 0
        readonly property bool openPath: active !== null && active.path.closed !== true
        Row {
            id: barRow
            anchors.centerIn: parent
            spacing: 8
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "Pen Tool"
                font.pixelSize: 11
                font.weight: Font.DemiBold
                color: pen.blue
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: pen.width > 640
                text: pen.sel.id === undefined
                      ? "Click: new Shape Layer (no layer picked)"
                      : "Click: point · Drag: curve · Click edge: add · Alt: break handle · 2× click: smooth"
                font.pixelSize: 10
                color: "#B8FFFFFF"
            }
            PenChip {
                anchors.verticalCenter: parent.verticalCenter
                visible: bar.active !== null
                label: bar.active && bar.active.strokeWidth > 0 ? "Stroke " + Math.round(bar.active.strokeWidth) + "px" : "Stroke Off"
                strong: bar.active !== null && bar.active.strokeWidth > 0
                tint: Theme.accent
                onClicked: pen.controller.penToggleStroke()
            }
            PenChip {
                anchors.verticalCenter: parent.verticalCenter
                visible: bar.active !== null
                label: bar.active && bar.active.fillEnabled === false ? "Fill Off" : "Fill On"
                on: bar.active !== null && bar.active.fillEnabled !== false
                onClicked: pen.controller.penToggleFill()
            }
            PenChip {
                anchors.verticalCenter: parent.verticalCenter
                visible: bar.openPath && bar.count >= 2
                label: "Finish Open"
                strong: true
                tint: Theme.accent
                onClicked: pen.controller.penFinishOpen()
            }
            PenChip {
                objectName: "penClose"
                anchors.verticalCenter: parent.verticalCenter
                visible: bar.openPath && bar.count >= 3
                label: "Close Path"
                strong: true
                tint: pen.blue
                onClicked: pen.controller.penClosePath()
            }
            PenChip {
                anchors.verticalCenter: parent.verticalCenter
                label: "New Path"
                onClicked: pen.controller.penNewPath()
            }
            PenChip {
                anchors.verticalCenter: parent.verticalCenter
                label: "Done"
                onClicked: pen.controller.penOn = false
            }
        }
    }
}
