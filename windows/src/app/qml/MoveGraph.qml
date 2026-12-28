import QtQuick
import MogaVideoEdit

// An animated Zoom, X or Y move of the selected clip (Mac ZoomGraph / AxisGraph): across is the clip, up is the
// scale (100 % to the clip's Scale) or the offset around a dashed centre. The dots set when each move starts and
// ends (sideways) and what it starts from and goes to (up and down); so do the flat lines. Below: In, In/Out, Out;
// the exact start; smooth or even. While a dot is dragged the viewer shows the moment it is at.
Rectangle {
    id: graph
    required property var controller
    required property var selected
    property string which: "zoom" // zoom, xMove or yMove
    readonly property bool zoom: which === "zoom"
    readonly property var move: selected[which] ?? null
    readonly property real scaleNow: selected.moveScale ?? 1
    readonly property real target: zoom ? scaleNow : (which === "xMove" ? selected.moveX : selected.moveY) ?? 0
    readonly property real length: Math.max(selected.length ?? 1, 1e-6)
    readonly property real fps: controller.composition?.fps ?? 30
    readonly property real dimension: Math.max(1, (which === "yMove" ? selected.frameH : selected.frameW) ?? 1)
    readonly property real sign: scaleNow > 1.001 ? -1 : 1 // zoomed in, a positive X frames to the right
    readonly property real span: Math.max(selected.moveReach ?? 1, 0.05)

    // What is drawn: the clip's own move, or the one under the pointer.
    property var held: null
    property real heldTarget: 0
    property string part: ""
    readonly property var m: held ?? move ?? ({ mode: "in", p1: 0, p2: 0, p3: length, p4: length, smooth: true })
    readonly property real goal: held ? heldTarget : target
    readonly property real from: m.from ?? (zoom ? 1 : 0)
    // The zoom graph's height goes in steps (300 %, 500 %, 1000 %), held still during a drag.
    property var heldBounds: null
    readonly property var bounds: heldBounds ?? zoomBounds(goal, from)

    objectName: "moveGraph_" + which
    visible: move !== null
    width: parent ? parent.width : 0
    height: visible ? 118 : 0
    radius: 7
    color: Theme.field

    function zoomBounds(scale, start) {
        const high = Math.max(scale, start), low = Math.min(1, scale, start)
        return { lo: Math.max(0.05, low < 0.99 ? low * 0.85 : 1), top: high < 2.91 ? 3 : high < 4.85 ? 5 : 10 }
    }
    function yOf(v) {
        const h = plot.height
        let n
        if (zoom) {
            const b = bounds
            n = (Math.log(Math.min(Math.max(v, b.lo), b.top)) - Math.log(b.lo)) / Math.max(1e-6, Math.log(b.top) - Math.log(b.lo))
        } else {
            n = (Math.min(Math.max(sign * v, -span), span) + span) / (2 * span)
        }
        return 6 + (h - 12) * (1 - n)
    }
    function valueAt(y) {
        const n = Math.min(1, Math.max(0, 1 - (y - 6) / (plot.height - 12)))
        if (zoom) {
            const b = bounds, v = Math.exp(Math.log(b.lo) + n * (Math.log(b.top) - Math.log(b.lo)))
            return Math.abs(v - 1) < 0.04 ? 1 : Math.max(0.05, Math.round(v * 100) / 100)
        }
        const px = Math.round((n * 2 - 1) * span * dimension)
        return sign * Math.min(span, Math.max(-span, px / dimension))
    }
    function xOf(t) { return Math.min(Math.max(5, t / length * plot.width), plot.width - 5) }
    function amount(u) {
        const ramp = (a, b) => {
            if (b - a <= 1e-6)
                return u >= a ? 1 : 0
            const k = Math.min(1, Math.max(0, (u - a) / (b - a)))
            return m.smooth ? k * k * (3 - 2 * k) : k
        }
        if (m.mode === "out")
            return 1 - ramp(m.p3, m.p4)
        return m.mode === "inOut" && u >= m.p3 ? 1 - ramp(m.p3, m.p4) : ramp(m.p1, m.p2)
    }
    function dots() {
        const out = []
        if (m.mode !== "out")
            out.push({ part: "p1", x: xOf(m.p1), y: yOf(from) }, { part: "p2", x: xOf(m.p2), y: yOf(goal) })
        if (m.mode !== "in")
            out.push({ part: "p3", x: xOf(m.p3), y: yOf(goal) }, { part: "p4", x: xOf(m.p4), y: yOf(from) })
        return out
    }
    function hit(x, y) {
        let near = "", best = 10
        for (const dot of dots()) {
            const d = Math.hypot(x - dot.x, y - dot.y)
            if (d < best) {
                best = d
                near = dot.part
            }
        }
        if (near !== "")
            return near
        const inside = (a, b) => x > xOf(a) && x < xOf(b)
        if (Math.abs(y - yOf(goal)) < 8 && inside(m.mode === "out" ? 0 : m.p2, m.mode === "in" ? length : m.p3))
            return "goal"
        if (Math.abs(y - yOf(from)) < 8 && ((m.mode !== "out" && inside(0, m.p1)) || (m.mode !== "in" && inside(m.p4, length))))
            return "from"
        return ""
    }
    function timeOf(part) {
        if (part === "goal")
            return m.mode === "out" ? m.p3 : m.p2
        if (part === "from")
            return m.mode === "out" ? m.p4 : m.p1
        return m[part]
    }
    // A change made in one go (mode, easing, the typed start).
    function change(fields) { controller.setMove(which, Object.assign({}, move, fields)) }
    function pick(mode) {
        if (mode === move.mode)
            return
        const s = Math.min(Math.max(length * 0.25, 0.5), 2, length / 2)
        change({ mode: mode, p1: 0, p2: mode === "out" ? 0 : s, p3: mode === "in" ? length : length - s, p4: length })
    }

    onMChanged: plot.requestPaint()
    onGoalChanged: plot.requestPaint()
    onBoundsChanged: plot.requestPaint()
    onSpanChanged: plot.requestPaint()

    Canvas {
        id: plot
        x: 8
        y: 8
        width: graph.width - 16
        height: 76
        onWidthChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)
            if (!graph.move || width <= 0)
                return
            const base = graph.yOf(graph.zoom ? 1 : 0)
            const line = () => {
                for (let i = 0; i <= 160; ++i) {
                    const u = i / 160 * graph.length, k = graph.amount(u)
                    const v = graph.zoom ? Math.exp(Math.log(graph.from) + (Math.log(graph.goal) - Math.log(graph.from)) * k)
                                         : graph.from + (graph.goal - graph.from) * k
                    if (i === 0)
                        ctx.moveTo(0, graph.yOf(v))
                    else
                        ctx.lineTo(i / 160 * width, graph.yOf(v))
                }
            }
            const ink = Theme.ink
            ctx.fillStyle = Qt.rgba(ink.r, ink.g, ink.b, 0.05)
            ctx.beginPath()
            line()
            ctx.lineTo(width, base)
            ctx.lineTo(0, base)
            ctx.closePath()
            ctx.fill()
            ctx.strokeStyle = Qt.rgba(ink.r, ink.g, ink.b, 0.14)
            ctx.lineWidth = 1
            ctx.beginPath()
            for (let x = 0; x < width; x += 5) { // the full frame, or the centre
                ctx.moveTo(x, base)
                ctx.lineTo(x + 2, base)
            }
            ctx.stroke()
            ctx.strokeStyle = Theme.text
            ctx.lineWidth = 1.5
            ctx.beginPath()
            line()
            ctx.stroke()
        }
        Connections {
            target: Theme
            function onResolvedChanged() { plot.requestPaint() }
        }
        Repeater {
            model: ["p1", "p2", "p3", "p4"]
            Rectangle {
                required property string modelData
                readonly property real size: graph.part === modelData ? 12 : 10
                visible: modelData < "p3" ? graph.m.mode !== "out" : graph.m.mode !== "in"
                x: graph.xOf(graph.m[modelData]) - width / 2
                y: graph.yOf(modelData === "p1" || modelData === "p4" ? graph.from : graph.goal) - height / 2
                width: size + 5
                height: width
                radius: width / 2
                color: Theme.text
                border.color: Theme.field
                border.width: 2.5
            }
        }
        MouseArea {
            id: area
            property string axis: ""
            property point at
            property real back: 0
            property string over: ""
            anchors.fill: parent
            anchors.margins: -4
            hoverEnabled: true
            preventStealing: true
            cursorShape: axis === "x" ? Qt.SizeHorCursor : axis === "y" ? Qt.SizeVerCursor
                : over === "" ? Qt.ArrowCursor : over === "goal" || over === "from" ? Qt.SizeVerCursor : Qt.SizeAllCursor
            onPressed: mouse => {
                const part = graph.hit(mouse.x - 4, mouse.y - 4)
                if (part === "") {
                    mouse.accepted = false
                    return
                }
                at = Qt.point(mouse.x, mouse.y)
                back = graph.controller.playhead
                axis = part === "goal" || part === "from" ? "y" : ""
                graph.heldBounds = graph.bounds
                graph.heldTarget = graph.target
                graph.held = Object.assign({}, graph.move)
                graph.part = part
                graph.controller.beginEdit(graph.zoom ? "Zoom" : graph.which === "xMove" ? "X Move" : "Y Move")
            }
            onPositionChanged: mouse => {
                if (graph.part === "") {
                    over = graph.hit(mouse.x - 4, mouse.y - 4)
                    return
                }
                if (axis === "") {
                    const dx = Math.abs(mouse.x - at.x), dy = Math.abs(mouse.y - at.y)
                    if (dx < 4 && dy < 4)
                        return
                    axis = dx >= dy ? "x" : "y"
                }
                const next = Object.assign({}, graph.held), part = graph.part, gap = 1 / graph.fps
                const x = mouse.x - 4, y = mouse.y - 4
                if (axis === "x") {
                    let t = Math.min(1, Math.max(0, x / plot.width)) * graph.length
                    t = x < 6 ? 0 : x > plot.width - 6 ? graph.length : Math.round(t * graph.fps) / graph.fps
                    if (part === "p1")
                        next.p1 = Math.max(0, Math.min(t, next.p2 - gap))
                    else if (part === "p2")
                        next.p2 = Math.min(Math.max(t, next.p1 + gap), next.mode === "inOut" ? next.p3 : graph.length)
                    else if (part === "p3")
                        next.p3 = Math.max(Math.min(t, next.p4 - gap), next.mode === "inOut" ? next.p2 : 0)
                    else
                        next.p4 = Math.min(graph.length, Math.max(t, next.p3 + gap))
                } else if (part === "p1" || part === "p4" || part === "from") {
                    next.from = graph.valueAt(y)
                } else {
                    graph.heldTarget = graph.valueAt(y)
                }
                graph.held = next
                graph.controller.setMove(graph.which, next, graph.heldTarget)
                if (!graph.controller.playing)
                    graph.controller.playhead = graph.selected.startTime + Math.min(graph.timeOf(part), graph.length - gap)
            }
            onReleased: finish()
            onCanceled: finish()
            function finish() {
                if (graph.part === "")
                    return
                graph.part = ""
                axis = ""
                graph.controller.endEdit()
                graph.held = null
                graph.heldBounds = null
                if (!graph.controller.playing)
                    graph.controller.playhead = back
            }
        }
    }

    Row {
        x: 8
        y: 91
        spacing: 2
        Repeater {
            model: [{ mode: "in", label: "In" }, { mode: "inOut", label: "In/Out" }, { mode: "out", label: "Out" }]
            Rectangle {
                required property var modelData
                objectName: "moveMode_" + graph.which + "_" + modelData.mode
                width: label.implicitWidth + 10
                height: 18
                radius: 4
                color: graph.m.mode === modelData.mode ? Theme.control : "transparent"
                Text {
                    id: label
                    anchors.centerIn: parent
                    text: parent.modelData.label
                    font.pixelSize: 10
                    color: graph.m.mode === parent.modelData.mode ? Theme.text : Theme.dim
                }
                TapHandler { onTapped: graph.pick(parent.modelData.mode) }
            }
        }
    }
    Row {
        anchors.right: parent.right
        anchors.rightMargin: 8
        y: 91
        spacing: 4
        Text {
            height: 18
            verticalAlignment: Text.AlignVCenter
            text: graph.m.mode === "out" ? "To" : "From"
            font.pixelSize: 10
            color: Theme.faint
        }
        Rectangle {
            width: 44
            height: 18
            radius: 4
            color: Theme.bg
            border.color: start.activeFocus ? Theme.accent : "transparent"
            TextInput {
                id: start
                objectName: "moveFrom_" + graph.which
                readonly property string shown: graph.zoom ? Math.round(graph.from * 100) + "%"
                                                           : String(Math.round(graph.sign * graph.from * graph.dimension))
                anchors.fill: parent
                anchors.rightMargin: 5
                horizontalAlignment: TextInput.AlignRight
                verticalAlignment: TextInput.AlignVCenter
                clip: true
                selectByMouse: true
                font.pixelSize: 10
                font.family: Theme.mono
                color: Theme.text
                selectionColor: Theme.clipVideo
                text: shown
                onShownChanged: if (!activeFocus) text = shown
                function apply() {
                    const typed = parseFloat(text.replace("%", "").replace(",", "."))
                    if (!isNaN(typed) && text !== shown && graph.move)
                        graph.change({ from: graph.zoom ? Math.min(10, Math.max(0.05, typed / 100))
                                                        : graph.sign * typed / graph.dimension })
                    text = shown
                }
                onAccepted: { apply(); focus = false }
                onActiveFocusChanged: if (!activeFocus) apply()
                Keys.onEscapePressed: { text = shown; focus = false }
            }
        }
        Repeater {
            model: [{ smooth: true, label: "Smooth" }, { smooth: false, label: "Linear" }]
            Rectangle {
                required property var modelData
                objectName: "moveEase_" + graph.which + "_" + modelData.label
                width: 20
                height: 18
                radius: 4
                color: graph.m.smooth === modelData.smooth ? Theme.control : "transparent"
                Canvas { // the curve itself, eased or straight
                    readonly property bool eased: parent.modelData.smooth
                    readonly property color tone: graph.m.smooth === eased ? Theme.text : Theme.dim
                    anchors.centerIn: parent
                    width: 11
                    height: 9
                    onToneChanged: requestPaint()
                    onPaint: {
                        const ctx = getContext("2d")
                        ctx.clearRect(0, 0, width, height)
                        ctx.strokeStyle = tone
                        ctx.lineWidth = 1.3
                        ctx.beginPath()
                        ctx.moveTo(1, height - 1)
                        if (eased)
                            ctx.bezierCurveTo(width * 0.55, height - 1, width * 0.45, 1, width - 1, 1)
                        else
                            ctx.lineTo(width - 1, 1)
                        ctx.stroke()
                    }
                }
                TapHandler {
                    onTapped: if (graph.m.smooth !== parent.modelData.smooth) graph.change({ smooth: parent.modelData.smooth })
                }
            }
        }
    }
}
