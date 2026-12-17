import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// The left dock's Effects, Text & Shapes and Color tabs (UI/EffectsPanel.swift: the same groups, a search box,
// a double-click that applies to the selected clips and a footer that says what will happen).
Rectangle {
    id: panel
    required property var controller
    required property string mode // "effects", "textShape" or "color"
    property string query
    property string note
    property var closed: ({})
    signal editingDone
    // Dragging a row onto a clip (the window draws the ghost and drops it).
    signal itemDragged(var item, point scenePosition)
    signal itemDropped
    readonly property var draggable: ["fx", "transition", "look", "adjust", "text"]
    readonly property var adjustments: ["Color", "Hue/Saturation", "Levels", "Mask", "Green Screen", "Vector Masks", "Drop Shadow"]
    function thumbOf(item) {
        return item.type === "fx" || item.type === "look" ? "image://fxthumb/" + item.type + "/" + encodeURIComponent(item.id) : ""
    }

    color: Theme.panel

    readonly property var transitionKinds: ["dissolve", "dipToBlack", "wipe", "linearWipe", "blinds", "flash", "blur", "slide", "push", "drop", "color_push", "zoom", "cross_zoom", "vertigo", "whip_pan", "spin", "page_peel", "curtain", "kaleidoscope", "heart", "mosaic", "star", "roll", "neon", "shatter", "wave_curtain", "glitch", "iris", "burn", "pixel_dissolve", "pinwheel", "diamond", "blinds_h", "checker", "spiral", "clock", "stripes", "bricks", "aperture", "box", "zigzag", "noise"]
    readonly property var transitionNames: ["Dissolve", "Dip to Black", "Wipe", "Diagonal Wipe", "Blinds (Vertical)", "Flash", "Blur", "Slide", "Push", "Drop", "Color Push", "Zoom", "Cross Zoom", "Vertigo", "Whip Pan", "Spin", "Page Peel", "Curtain", "Kaleidoscope", "Heart", "Mosaic", "Star", "Roll", "Neon", "Shatter", "Wave Curtain", "Glitch", "Iris", "Burn", "Pixel Dissolve", "Pinwheel", "Diamond", "Blinds (Horizontal)", "Checkerboard", "Spiral", "Clock", "Stripes", "Bricks", "Aperture", "Box", "Zigzag", "Noise"]
    readonly property var shapes: [["Rectangle", "rectangle"], ["Rounded Rectangle", "rounded"], ["Ellipse", "ellipse"], ["Triangle", "triangle"],
                                   ["Polygon", "polygon"], ["Star", "star"], ["Line", "line"]]
    readonly property var particles: [["Sparks", "sparks"], ["Snow", "snow"], ["Embers", "embers"], ["Fireflies", "fireflies"],
                                      ["Stars", "stars"], ["Confetti", "confetti"]]
    readonly property var textAnimations: [["Fade", "fade"], ["Rise", "rise"], ["Drop", "drop"], ["Slide", "slide"], ["Pop", "pop"],
                                           ["Typewriter", "typewriter"]]

    readonly property string placeholder: mode === "effects" ? "Search effects" : mode === "textShape" ? "Search shapes and text"
                                                                                  : "Search color and adjustments"

    // [{ name, items: [{ name, type, id, tip }] }] in the order the Mac shows them.
    readonly property var groups: {
        const catalog = controller.effectCatalog
        const fx = category => catalog.filter(d => d.category === category).map(d => ({
            name: d.name, type: "fx", id: d.kind, tip: "Drag onto a clip, or double-click to apply to the selected clip."
        }))
        const result = []
        if (mode === "effects") {
            result.push({ name: "Blur & Sharpen", items: fx("blur") })
            result.push({ name: "Light & Glow", items: fx("light") })
            result.push({ name: "Distort", items: fx("distort") })
            result.push({ name: "Retro", items: fx("retro") })
            result.push({ name: "Transitions", items: transitionKinds.map((k, i) => ({
                name: transitionNames[i], type: "transition", id: k, tip: "Drag onto a clip that follows another, or double-click: it goes at its start." })) })
            result.push({ name: "Particles", items: particles.map(p => ({
                name: p[0], type: "particles", id: p[1], tip: "Adds an emitter at the playhead." })) })
        } else if (mode === "textShape") {
            result.push({ name: "Shapes", items: shapes.map(s => ({
                name: s[0], type: "shape", id: s[1], tip: "Adds the shape at the playhead." })) })
            result.push({ name: "Text", items: textAnimations.map(t => ({
                name: t[0], type: "text", id: t[1], tip: "Animates a selected title letter by letter." })) })
        } else {
            result.push({ name: "Stylize", items: fx("stylize") })
            result.push({ name: "Color", items: fx("color") })
            result.push({ name: "Looks", items: controller.colorLooks.map(l => ({
                name: l, type: "look", id: l, tip: "Colour look. Drag onto a clip or double-click." })) })
            result.push({ name: "Adjust", items: adjustments.map(a => ({
                name: a, type: "adjust", id: a, tip: "Drag onto a clip or double-click: switches it on for the Inspector." })) })
        }
        const q = query.trim().toLowerCase()
        if (q === "")
            return result
        return result.map(g => ({ name: g.name, items: g.items.filter(i => i.name.toLowerCase().indexOf(q) >= 0) }))
                     .filter(g => g.items.length > 0)
    }

    function run(item) {
        switch (item.type) {
        case "fx": note = controller.applyEffect(item.id); break
        case "transition": note = controller.applyTransition(item.id); break
        case "look": note = controller.applyLook(item.id); break
        case "adjust": note = controller.applyAdjust(item.id); break
        case "text": note = controller.applyTextAnimation(item.id); break
        case "shape": controller.addShape(item.id); note = item.name + " added at the playhead."; break
        case "particles": controller.addParticles(item.id); note = item.name + " added at the playhead."; break
        }
    }
    function toggle(name) {
        const next = Object.assign({}, closed)
        next[name] = !next[name]
        closed = next
    }
    Connections {
        target: panel.controller
        function onSelectionChanged() { panel.note = "" }
    }

    TextField {
        id: search
        x: 10
        y: 10
        width: parent.width - 20
        height: 28
        placeholderText: panel.placeholder
        placeholderTextColor: Theme.faint
        color: Theme.text
        font.pixelSize: 12
        leftPadding: 10
        rightPadding: 24
        onTextChanged: panel.query = text
        onAccepted: panel.editingDone()
        background: Rectangle {
            radius: 8
            color: Theme.sheetField
            border.color: search.activeFocus ? Theme.accent : Theme.stroke
        }
        Text {
            anchors.right: parent.right
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            visible: search.text !== ""
            text: "✕"
            font.family: "Segoe UI Symbol"
            color: Theme.faint
            font.pixelSize: 10
            TapHandler { onTapped: search.clear() }
        }
    }

    Flickable {
        id: flick
        x: 0
        y: 46
        width: parent.width
        height: parent.height - y - footer.height
        contentHeight: column.height + 10
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: ScrollBar {}

        Column {
            id: column
            width: flick.width
            Repeater {
                model: panel.groups
                delegate: Column {
                    id: section
                    required property var modelData
                    readonly property bool open: panel.query.trim() !== "" || panel.closed[modelData.name] !== true
                    width: column.width
                    Item {
                        width: parent.width
                        height: 26
                        Text {
                            x: 12
                            anchors.verticalCenter: parent.verticalCenter
                            text: (section.open ? "▾ " : "▸ ") + section.modelData.name.toUpperCase()
                            color: Theme.dim
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            font.letterSpacing: 1.2
                        }
                        Text {
                            anchors.right: parent.right
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            text: section.modelData.items.length
                            color: Theme.faint
                            font.pixelSize: 10
                            font.family: Theme.mono
                        }
                        TapHandler { onTapped: panel.toggle(section.modelData.name) }
                    }
                    Repeater {
                        model: section.open ? section.modelData.items : []
                        delegate: Rectangle {
                            id: row
                            required property var modelData
                            width: section.width
                            height: 24
                            color: rowHover.hovered ? Theme.hover : "transparent"
                            HoverHandler { id: rowHover }
                            ToolTip.visible: rowHover.hovered
                            ToolTip.delay: 600
                            ToolTip.text: row.modelData.tip
                            objectName: "tool_" + row.modelData.type + "_" + row.modelData.id
                            readonly property string thumb: panel.thumbOf(row.modelData)
                            MouseArea {
                                anchors.fill: parent
                                preventStealing: true
                                property point origin
                                property bool dragging: false
                                onPressed: mouse => { origin = Qt.point(mouse.x, mouse.y); dragging = false }
                                onPositionChanged: mouse => {
                                    if (!pressed || panel.draggable.indexOf(row.modelData.type) < 0)
                                        return
                                    if (!dragging && Math.abs(mouse.x - origin.x) + Math.abs(mouse.y - origin.y) > 8)
                                        dragging = true
                                    if (dragging)
                                        panel.itemDragged(row.modelData, mapToItem(null, mouse.x, mouse.y))
                                }
                                onReleased: {
                                    if (!dragging)
                                        return
                                    dragging = false
                                    panel.itemDropped()
                                }
                                onDoubleClicked: panel.run(row.modelData)
                            }
                            Image {
                                x: 22
                                anchors.verticalCenter: parent.verticalCenter
                                visible: row.thumb !== ""
                                width: 32
                                height: 20
                                sourceSize: Qt.size(64, 40)
                                source: row.thumb
                                asynchronous: true
                            }
                            Text {
                                x: row.thumb !== "" ? 62 : 26
                                width: parent.width - x - 10
                                anchors.verticalCenter: parent.verticalCenter
                                text: row.modelData.name
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: Theme.text
                                font.pixelSize: 12
                            }
                        }
                    }
                }
            }
            Text {
                visible: panel.groups.length === 0
                x: 12
                topPadding: 12
                text: "Nothing matches your search"
                color: Theme.faint
                font.pixelSize: 12
            }
        }
    }

    Rectangle {
        id: footer
        anchors.bottom: parent.bottom
        width: parent.width
        height: Math.max(34, footerText.implicitHeight + 16)
        color: Theme.panel
        Rectangle { width: parent.width; height: 1; color: Theme.hairline }
        Text {
            id: footerText
            x: 14
            y: 8
            width: parent.width - 28
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            color: Theme.dim
            font.pixelSize: 11
            text: {
                if (panel.note !== "")
                    return panel.note
                const n = panel.controller.selection.length
                if (n === 0)
                    return "Select a clip, then double-click an item to apply it."
                if (n === 1)
                    return "Applies to " + (panel.controller.selected.name ?? "the selected clip") + "."
                return "Applies to " + n + " selected clips."
            }
        }
    }
}
