import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import MogaVideoEdit

PanelFrame {
    id: panel
    required property var controller
    readonly property var clip: controller.selected
    readonly property bool has: clip.id !== undefined
    readonly property var comp: controller.composition
    // Section titles the person has closed.
    property var collapsed: ({"Color":true,"Hue / Saturation":true,"Levels":true,"Chroma Key":true,"Mask":true,"Drop Shadow":true,"Stylize":true})
    property bool alignSafe: false // the Transform buttons align to the 80 % safe margin instead of the frame
    signal editingDone
    title: "Inspector"

    // A panel item dropped here goes to the selected clip.
    DropArea {
        objectName: "inspectorDrop"
        parent: panel
        anchors.fill: parent
        z: 10
        keys: ["moga/effect"]
        onDropped: drop => {
            const item = drop.source.effect, controller = panel.controller
            if (!panel.has || !controller.effectAccepts(item.type, panel.clip.id))
                return
            const id = panel.clip.id
            Qt.callLater(() => controller.notify(controller.dropEffect(item.type, item.id, id)))
            drop.accept()
        }
        Rectangle {
            anchors.fill: parent
            visible: parent.containsDrag && panel.has
            color: "transparent"
            border.color: Theme.accent
            border.width: 2
        }
    }

    readonly property var easeKeys: ["linear", "easeIn", "easeOut", "easeInOut", "hold", "back", "elastic", "bounce", "bezier"]
    readonly property var easeLabels: ["Linear", "Ease In", "Ease Out", "Easy Ease", "Hold", "Back", "Elastic", "Bounce", "Bezier"]

    function pickColor(target, current) {
        picker.target = target
        picker.selectedColor = current
        picker.open()
    }

    component EffectRow: Row {
        id: effect
        required property string group
        readonly property bool grade: group === "grade"
        readonly property bool applied: grade ? !panel.clip.grade?.off : (panel.clip[group]?.on ?? false)
        spacing: 6
        MogaButton {
            text: effect.applied ? "Enabled" : "Disabled"
            accented: effect.applied
            onClicked: panel.controller.setClipValue(effect.group + (effect.grade ? ".off" : ".on"),
                Number(effect.grade ? effect.applied : !effect.applied))
        }
        MogaButton {
            text: "Reset"
            onClicked: panel.controller.setClipValue(effect.group + ".reset", 0)
        }
    }

    component Section: Column {
        id: section
        property string title
        property string key // its values can be copied, pasted and reset from the ⋯ menu; "" has no menu
        default property alias content: body.data
        readonly property bool open: panel.collapsed[title] !== true
        width: parent ? parent.width : 0
        Item {
            width: parent.width
            height: 30
            TransportIcon {
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: 3
                name: section.open ? "chevronDown" : "chevronRight"
                tint: Theme.dim
                width: 12
                height: 12
            }
            Text {
                x: 17
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: 3
                text: section.title.toUpperCase()
                color: Theme.dim
                font.pixelSize: 10
                font.bold: true
                font.letterSpacing: 1.6
            }
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.line
            }
            TapHandler {
                onTapped: {
                    const next = Object.assign({}, panel.collapsed)
                    next[section.title] = section.open
                    panel.collapsed = next
                }
            }
            AbstractButton {
                objectName: "sectionMenu_" + section.key
                visible: section.key !== ""
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: 3
                width: 24
                height: 20
                focusPolicy: Qt.NoFocus
                contentItem: Text {
                    text: "⋯"
                    color: parent.hovered ? Theme.text : Theme.dim
                    font.pixelSize: 14
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
                onClicked: {
                    sectionMenu.key = section.key
                    sectionMenu.popup(this, 0, height)
                }
            }
        }
        Column {
            id: body
            width: parent.width
            visible: section.open
            spacing: 2
            bottomPadding: 4
        }
    }

    // What a section's ⋯ offers (Mac SectionMenu); Paste and Reset act on every selected clip, as one undo step.
    MogaMenu {
        id: sectionMenu
        objectName: "sectionMenu"
        property string key
        MogaMenuItem { text: "Copy"; onTriggered: panel.controller.copySection(sectionMenu.key) }
        MogaMenuItem {
            text: "Paste"
            enabled: panel.controller.copiedSections.indexOf(sectionMenu.key) >= 0
            onTriggered: panel.controller.pasteSection(sectionMenu.key)
        }
        MogaMenuItem {
            text: "Reset"
            enabled: sectionMenu.key !== "titleText" // a title always has a font, a size and a colour
            onTriggered: panel.controller.resetSection(sectionMenu.key)
        }
    }

    component AddLayerButton: Button {
        id: add
        property color tone: Theme.primary
        width: parent ? parent.width : 0
        height: 30
        focusPolicy: Qt.NoFocus
        contentItem: Text {
            text: add.text
            color: add.tone
            font.pixelSize: 11
            font.weight: Font.DemiBold
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            radius: 7
            color: Qt.rgba(add.tone.r, add.tone.g, add.tone.b, add.down ? 0.26 : add.hovered ? 0.2 : 0.12)
            border.color: Qt.rgba(add.tone.r, add.tone.g, add.tone.b, 0.6)
        }
    }

    // The Mac's frame sizes and rates (InspectorView+Captions.swift sizes, EditorModel.frameRates).
    readonly property var sizePresets: [
        { label: "4K  3840 × 2160", w: 3840, h: 2160 }, { label: "1440p  2560 × 1440", w: 2560, h: 1440 },
        { label: "1080p  1920 × 1080", w: 1920, h: 1080 }, { label: "720p  1280 × 720", w: 1280, h: 720 },
        { label: "Vertical  1080 × 1920", w: 1080, h: 1920 }, { label: "Vertical 4K  2160 × 3840", w: 2160, h: 3840 },
        { label: "Square  1080 × 1080", w: 1080, h: 1080 }]
    readonly property var frameRates: [23.976, 24, 25, 29.97, 30, 50, 59.94, 60, 100, 119.88, 120]
    function fpsLabel(fps) { return (Math.abs(fps - Math.round(fps)) < 0.001 ? String(Math.round(fps)) : fps.toFixed(2)) + " fps" }

    // A whole number typed into the field and applied on Enter or when it loses focus.
    component IntField: Rectangle {
        id: field
        property int value: 0
        property int from: 1
        property int to: 16384
        signal committed(int next)
        implicitHeight: 28
        radius: 7
        color: Theme.field
        border.color: input.activeFocus ? Theme.accent : Theme.stroke
        TextInput {
            id: input
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 6
            verticalAlignment: TextInput.AlignVCenter
            color: Theme.text
            selectionColor: Theme.clipVideo
            font.pixelSize: 12
            font.family: Theme.mono
            clip: true
            validator: IntValidator { bottom: field.from; top: field.to }
            inputMethodHints: Qt.ImhDigitsOnly
            text: String(field.value)
            function apply() {
                const typed = parseInt(text)
                if (!isNaN(typed) && typed >= field.from && typed <= field.to && typed !== field.value)
                    field.committed(typed)
                else
                    text = String(field.value)
            }
            onAccepted: { apply(); panel.editingDone() }
            onActiveFocusChanged: if (!activeFocus) apply()
            Keys.onEscapePressed: { text = String(field.value); panel.editingDone() }
            Connections {
                target: field
                function onValueChanged() { if (!input.activeFocus) input.text = String(field.value) }
            }
        }
    }

    // A labelled on / off switch of the sequence.
    component SwitchRow: Item {
        id: row
        property string label
        property bool on: false
        signal toggled(bool next)
        width: parent ? parent.width : 0
        height: 30
        Text {
            x: 2
            anchors.verticalCenter: parent.verticalCenter
            text: row.label
            color: Theme.text
            font.pixelSize: 12
        }
        Rectangle {
            id: knob
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            width: 34
            height: 18
            radius: 9
            color: row.on ? Theme.primary : Theme.control
            Rectangle {
                x: row.on ? parent.width - width - 2 : 2
                anchors.verticalCenter: parent.verticalCenter
                width: 14
                height: 14
                radius: 7
                color: Theme.text
            }
            TapHandler { onTapped: row.toggled(!row.on) }
        }
    }

    component Label: Text {
        width: 80
        anchors.verticalCenter: parent.verticalCenter
        color: Theme.faint
        font.pixelSize: 11
        elide: Text.ElideRight
    }

    component Glyph: Text {
        property bool active: true
        signal tapped
        width: 15
        height: 22
        verticalAlignment: Text.AlignVCenter
        horizontalAlignment: Text.AlignHCenter
        color: active ? Theme.dim : Theme.line
        font.pixelSize: 10
        TapHandler {
            enabled: parent.active
            onTapped: parent.tapped()
        }
    }

    // A labelled, draggable property of the selected clip; animatable ones carry keyframe controls.
    component Property: Column {
        id: prop
        property string label
        property string key
        property string move // zoom, xMove or yMove: the value can move over the clip (the ∿ button)
        readonly property bool moving: move !== "" && panel.clip[move] !== undefined
        property bool animatable: false
        property alias value: scrub.value
        property alias step: scrub.step
        property alias from: scrub.from
        property alias to: scrub.to
        property alias factor: scrub.factor
        property alias decimals: scrub.decimals
        property alias suffix: scrub.suffix
        readonly property var state: animatable && panel.clip.animation ? panel.clip.animation[key] : undefined
        width: parent ? parent.width : 0
        spacing: 2

        Item {
            width: parent.width
            height: 26
            Label { text: prop.label }
            ScrubValue {
                id: scrub
                objectName: "scrub_" + prop.key
                x: 84
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - x - (prop.animatable ? 49 : 0) - (prop.move !== "" ? 20 : 0)
                onStarted: {
                    if (prop.moving)
                        panel.controller.showMoveTarget(prop.move) // what's being set is what's seen
                    panel.controller.beginEdit(prop.label)
                }
                onMoved: next => panel.controller.setClipValue(prop.key, next)
                onFinished: panel.controller.endEdit()
            }
            Glyph {
                objectName: "move_" + prop.key
                visible: prop.move !== ""
                x: scrub.x + scrub.width + 4
                anchors.verticalCenter: parent.verticalCenter
                text: "∿"
                font.pixelSize: 14
                color: prop.moving ? Theme.accent : Theme.dim
                onTapped: panel.controller.toggleMove(prop.move)
            }
            Row {
                visible: prop.animatable
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                Glyph {
                    text: "◀"
                    active: prop.state?.hasPrevious === true
                    onTapped: panel.controller.stepKey(prop.key, -1)
                }
                Glyph {
                    objectName: "key_" + prop.key
                    text: prop.state?.onKey === true ? "◆" : "◇"
                    font.pixelSize: 13
                    color: prop.state?.animated === true ? Theme.accent : Theme.dim
                    onTapped: panel.controller.toggleKey(prop.key)
                }
                Glyph {
                    text: "▶"
                    active: prop.state?.hasNext === true
                    onTapped: panel.controller.stepKey(prop.key, 1)
                }
            }
        }
        Item {
            visible: prop.state?.onKey === true
            width: parent.width
            height: 26
            Label { text: "  Easing" }
            MogaCombo {
                x: 84
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - x - 49
                model: panel.easeLabels
                currentIndex: panel.easeKeys.indexOf(prop.state?.ease ?? "")
                onActivated: index => panel.controller.setKeyEase(prop.key, panel.easeKeys[index])
            }
        }
    }

    // A title style number.
    component StyleValue: Item {
        id: style
        property string label
        property string key
        property alias value: styleScrub.value
        property alias step: styleScrub.step
        property alias from: styleScrub.from
        property alias to: styleScrub.to
        property alias factor: styleScrub.factor
        property alias decimals: styleScrub.decimals
        property alias suffix: styleScrub.suffix
        width: parent ? parent.width : 0
        height: 26
        Label { text: style.label }
        ScrubValue {
            id: styleScrub
            objectName: "scrub_" + style.key
            x: 84
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - x
            onStarted: panel.controller.beginEdit(style.label)
            onMoved: next => panel.controller.setTextStyle(style.key, next)
            onFinished: panel.controller.endEdit()
        }
    }

    // A number of the sequence's own camera or light.
    component SequenceValue: Item {
        id: own
        property string label
        property string of // camera or light
        property string field
        property alias value: ownScrub.value
        property alias step: ownScrub.step
        property alias from: ownScrub.from
        property alias to: ownScrub.to
        property alias factor: ownScrub.factor
        property alias decimals: ownScrub.decimals
        property alias suffix: ownScrub.suffix
        width: parent ? parent.width : 0
        height: 26
        Label { text: own.label }
        ScrubValue {
            id: ownScrub
            objectName: "scrub_sequence_" + own.of + "_" + own.field
            x: 84
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - x
            onStarted: panel.controller.beginEdit(own.of === "camera" ? "Camera" : "Light")
            onMoved: next => panel.controller.dragSequence(own.of, own.field, next)
            onFinished: panel.controller.endEdit()
        }
    }

    component Swatch: Rectangle {
        width: 30
        height: 20
        radius: 3
        border.color: Theme.border
    }

    // Label, on/off switch and, when there is one, a colour.
    component StyleSwitch: Item {
        id: sw
        property string label
        property string key
        property bool on: false
        property color tone: "black"
        width: parent ? parent.width : 0
        height: 28
        Label { text: sw.label }
        Row {
            x: 84
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6
            MogaButton {
                objectName: "toggle_" + sw.key
                text: sw.on ? "On" : "Off"
                onClicked: panel.controller.setTextStyle(sw.key + "On", !sw.on)
            }
            Swatch {
                visible: sw.on
                anchors.verticalCenter: parent.verticalCenter
                color: sw.tone
                TapHandler { onTapped: panel.pickColor(sw.key + "Color", sw.tone) }
            }
        }
    }

    // A colour wheel of the grade: the puck's direction tints (red at the right, green at 120 degrees,
    // blue at 240, clockwise as drawn), its distance is the strength. Double click returns to neutral.
    component ColorWheel: Column {
        id: cw
        property string title
        property string tone
        readonly property var point: panel.clip.grade?.[tone]
        readonly property real px: point?.x ?? 0
        readonly property real py: point?.y ?? 0
        spacing: 3
        function put(x, y) {
            panel.controller.setClipValue("grade." + cw.tone + ".x", x)
            panel.controller.setClipValue("grade." + cw.tone + ".y", y)
        }
        Item {
            id: disk
            objectName: "wheel_" + cw.tone
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.min(78, cw.width - 4)
            height: width
            Canvas {
                anchors.fill: parent
                onPaint: {
                    const g = getContext("2d")
                    g.reset()
                    const r = width / 2
                    g.fillStyle = String(Theme.field)
                    g.beginPath(); g.arc(r, r, r - 1, 0, 2 * Math.PI); g.fill()
                    g.lineWidth = 3
                    for (let a = 0; a < 360; a += 4) {
                        g.strokeStyle = String(Qt.hsla(a / 360, 0.85, 0.55, 0.9))
                        g.beginPath(); g.arc(r, r, r - 2, a * Math.PI / 180, (a + 5) * Math.PI / 180); g.stroke()
                    }
                    g.strokeStyle = String(Theme.line)
                    g.lineWidth = 1
                    g.beginPath(); g.moveTo(r, 7); g.lineTo(r, height - 7); g.moveTo(7, r); g.lineTo(width - 7, r); g.stroke()
                }
            }
            Rectangle {
                width: 11
                height: 11
                radius: 6
                color: cw.px !== 0 || cw.py !== 0 ? Theme.accent : "white"
                border.color: "#80000000"
                x: disk.width / 2 + cw.px * (disk.width / 2 - 8) - width / 2
                y: disk.height / 2 + cw.py * (disk.height / 2 - 8) - height / 2
            }
            MouseArea {
                anchors.fill: parent
                preventStealing: true
                property bool dragging: false
                function move(mouse) {
                    let x = (mouse.x - width / 2) / (width / 2 - 8)
                    let y = (mouse.y - height / 2) / (height / 2 - 8)
                    const m = Math.sqrt(x * x + y * y)
                    if (m > 1) { x /= m; y /= m }
                    if (m < 0.06) { x = 0; y = 0 }
                    cw.put(Math.round(x * 100) / 100, Math.round(y * 100) / 100)
                }
                function release() {
                    if (dragging) panel.controller.endEdit()
                    dragging = false
                }
                onPositionChanged: mouse => {
                    if (!pressed) return
                    if (!dragging) { dragging = true; panel.controller.beginEdit("Color Wheel") }
                    move(mouse)
                }
                onReleased: release()
                onCanceled: release()
                onDoubleClicked: {
                    panel.controller.beginEdit("Reset Color Wheel")
                    cw.put(0, 0)
                    panel.controller.endEdit()
                }
            }
        }
        ScrubValue {
            objectName: "level_" + cw.tone
            width: parent.width - 4
            anchors.horizontalCenter: parent.horizontalCenter
            value: panel.clip.grade?.[cw.tone + "Level"] ?? 0
            from: -100; to: 100; step: 1; decimals: 0
            onStarted: panel.controller.beginEdit(cw.title + " Level")
            onMoved: next => panel.controller.setClipValue("grade." + cw.tone + "Level", next)
            onFinished: panel.controller.endEdit()
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: cw.title
            color: Theme.dim
            font.pixelSize: 11
        }
    }

    Flickable {
        id: flick
        anchors.fill: parent
        anchors.margins: 8
        contentHeight: column.height
        boundsBehavior: Flickable.StopAtBounds
        interactive: false
        clip: true
        ScrollBar.vertical: ScrollBar {}
        WheelHandler {
            onWheel: event => flick.contentY = Math.max(0, Math.min(Math.max(0, flick.contentHeight - flick.height),
                                                                     flick.contentY - event.angleDelta.y / 3))
        }

        Column {
            id: column
            width: parent.width - 8

            Column {
                id: captionsColumn
                objectName: "captionsColumn"
                width: parent.width
                visible: panel.controller.captionTrack.size !== undefined
                readonly property var track: panel.controller.captionTrack
                Section {
                    title: "Captions"
                    Text {
                        visible: panel.controller.transcribing
                        width: parent.width
                        wrapMode: Text.WordWrap
                        color: Theme.faint
                        font.pixelSize: 10
                        textFormat: Text.PlainText
                        text: "Listening to " + panel.controller.transcribeName + "… "
                              + Math.round(panel.controller.transcribeProgress * 100) + "%"
                    }
                    MogaButton {
                        objectName: "captionCancel"
                        visible: panel.controller.transcribing
                        text: "Cancel"
                        onClicked: panel.controller.cancelTranscription()
                    }
                    Text {
                        visible: !panel.controller.transcribing && panel.controller.speechProblem !== "" && panel.controller.captionList.length === 0
                        width: parent.width
                        wrapMode: Text.WordWrap
                        color: Theme.faint
                        font.pixelSize: 10
                        text: panel.controller.speechProblem
                    }
                    Repeater {
                        model: [{ key: "size", label: "Size", from: 28, to: 140, scale: 1 },
                                { key: "position", label: "Position %", from: 10, to: 95, scale: 100 }]
                        Item {
                            required property var modelData
                            width: parent ? parent.width : 0
                            height: 26
                            Label { text: parent.modelData.label }
                            ScrubValue {
                                objectName: "caption_" + parent.modelData.key
                                x: 84
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - x
                                from: parent.modelData.from
                                to: parent.modelData.to
                                step: 1
                                decimals: 0
                                value: (captionsColumn.track[parent.modelData.key] ?? 0) * parent.modelData.scale
                                onStarted: panel.controller.beginEdit("Caption Style")
                                onMoved: next => panel.controller.setCaptionStyle(parent.modelData.key, next / parent.modelData.scale)
                                onFinished: panel.controller.endEdit()
                            }
                        }
                    }
                    Repeater {
                        model: [{ label: "Text", toggle: "", colorKey: "textColor" },
                                { label: "Highlight", toggle: "highlight", colorKey: "highlightColor" },
                                { label: "Outline", toggle: "outline", colorKey: "outlineColor" }]
                        Item {
                            id: captionColor
                            required property var modelData
                            readonly property bool on: modelData.toggle === "" || captionsColumn.track[modelData.toggle] === true
                            width: parent ? parent.width : 0
                            height: 28
                            Label { text: captionColor.modelData.label }
                            Row {
                                x: 84
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 6
                                MogaButton {
                                    objectName: "caption_" + captionColor.modelData.toggle
                                    visible: captionColor.modelData.toggle !== ""
                                    text: captionColor.on ? "On" : "Off"
                                    onClicked: panel.controller.setCaptionStyle(captionColor.modelData.toggle, !captionColor.on)
                                }
                                Swatch {
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: captionsColumn.track[captionColor.modelData.colorKey] ?? "white"
                                    TapHandler {
                                        onTapped: {
                                            captionPicker.key = captionColor.modelData.colorKey
                                            captionPicker.selectedColor = captionsColumn.track[captionPicker.key]
                                            captionPicker.open()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Row {
                        spacing: 6
                        MogaButton {
                            objectName: "captionHide"
                            text: captionsColumn.track.hidden === true ? "Show" : "Hide"
                            onClicked: panel.controller.setCaptionStyle("hidden", captionsColumn.track.hidden !== true)
                        }
                        MogaButton {
                            objectName: "captionRemove"
                            text: "Remove All"
                            onClicked: panel.controller.removeCaptionTrack()
                        }
                    }
                    ListView {
                        objectName: "captionEditList"
                        width: parent.width
                        height: Math.min(240, contentHeight)
                        clip: true
                        spacing: 2
                        model: panel.controller.captionList
                        delegate: TextField {
                            required property var modelData
                            objectName: "captionText"
                            width: ListView.view.width
                            text: modelData.text
                            color: Theme.text
                            font.pixelSize: 11
                            background: Rectangle {
                                color: Theme.lane
                                border.color: parent.activeFocus ? Theme.accent : Theme.line
                                radius: 3
                            }
                            onActiveFocusChanged: if (activeFocus) panel.controller.playhead = modelData.start + 0.001
                            onEditingFinished: if (text !== modelData.text) panel.controller.setCaptionText(modelData.id, text)
                        }
                    }
                }
                ColorDialog {
                    id: captionPicker
                    property string key: "textColor"
                    title: "Caption Color"
                    onAccepted: panel.controller.setCaptionStyle(key, selectedColor)
                }
            }

            Column {
                id: sequence
                width: parent.width
                visible: !panel.has
                spacing: 2
                readonly property var shutter: panel.comp.motionBlur ?? {}
                Row {
                    spacing: 8
                    bottomPadding: 6
                    TransportIcon { name: "inspector"; tint: Theme.dim; anchors.verticalCenter: parent.verticalCenter }
                    Text {
                        text: "Sequence"
                        color: Theme.text
                        font.pixelSize: 14
                        font.bold: true
                    }
                }
                Section {
                    title: "Frame"
                    MogaCombo {
                        objectName: "seqSizePreset"
                        width: parent.width
                        height: 30
                        displayText: panel.comp.width + " × " + panel.comp.height
                        model: panel.sizePresets.map(item => item.label)
                        onActivated: index => panel.controller.setSequenceSize(panel.sizePresets[index].w, panel.sizePresets[index].h)
                    }
                    Row {
                        width: parent.width
                        spacing: 6
                        topPadding: 2
                        IntField {
                            objectName: "seqWidth"
                            width: (parent.width - 24) / 2
                            value: panel.comp.width
                            onCommitted: next => panel.controller.setSequenceSize(next, panel.comp.height)
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "×"
                            color: Theme.dim
                            font.pixelSize: 12
                        }
                        IntField {
                            objectName: "seqHeight"
                            width: (parent.width - 24) / 2
                            value: panel.comp.height
                            onCommitted: next => panel.controller.setSequenceSize(panel.comp.width, next)
                        }
                    }
                }
                Section {
                    title: "Frame Rate"
                    MogaCombo {
                        objectName: "seqFps"
                        width: parent.width
                        height: 30
                        displayText: panel.fpsLabel(panel.comp.fps)
                        model: panel.frameRates.map(rate => panel.fpsLabel(rate))
                        onActivated: index => panel.controller.setSequenceFps(panel.frameRates[index])
                    }
                }
                Section {
                    title: "Camera"
                    SwitchRow {
                        objectName: "seqCameraOn"
                        label: "On"
                        on: panel.comp.cameraOn === true
                        onToggled: next => panel.controller.setSequenceCamera("enabled", next)
                    }
                    SequenceValue {
                        visible: panel.comp.cameraOn === true
                        label: "Position X"; of: "camera"; field: "posX"; value: panel.comp.camera?.posX ?? 0
                        step: 2; from: -panel.comp.width; to: panel.comp.width
                        decimals: 0; suffix: " px"
                    }
                    SequenceValue {
                        visible: panel.comp.cameraOn === true
                        label: "Position Y"; of: "camera"; field: "posY"; value: panel.comp.camera?.posY ?? 0
                        step: 2; from: -panel.comp.height; to: panel.comp.height
                        decimals: 0; suffix: " px"
                    }
                    SequenceValue {
                        visible: panel.comp.cameraOn === true
                        label: "Depth"; of: "camera"; field: "posZ"; value: panel.comp.camera?.posZ ?? -1000
                        step: 4; from: -4000; to: 4000
                        decimals: 0; suffix: " px"
                    }
                    SequenceValue {
                        visible: panel.comp.cameraOn === true
                        label: "Field of view"; of: "camera"; field: "fov"; value: panel.comp.camera?.fov ?? 50
                        step: 0.5; from: 5; to: 160
                        decimals: 0; suffix: "°"
                    }
                    SwitchRow {
                        objectName: "seqCameraDof"
                        visible: panel.comp.cameraOn === true
                        label: "Depth of field"
                        on: panel.comp.camera?.dofEnabled === true
                        onToggled: next => panel.controller.setSequenceCamera("dofEnabled", next)
                    }
                    SequenceValue {
                        visible: panel.comp.cameraOn === true && panel.comp.camera?.dofEnabled === true
                        label: "Focus"; of: "camera"; field: "dofFocus"; value: panel.comp.camera?.dofFocus ?? 1000
                        step: 4; from: 1; to: 4000
                        decimals: 0; suffix: " px"
                    }
                    SequenceValue {
                        visible: panel.comp.cameraOn === true && panel.comp.camera?.dofEnabled === true
                        label: "Aperture"; of: "camera"; field: "dofAperture"; value: panel.comp.camera?.dofAperture ?? 25
                        step: 0.5; from: 0; to: 200
                        decimals: 0; suffix: " px"
                    }
                    AddLayerButton {
                        objectName: "addCameraLayer"
                        text: "Add Animatable Camera Layer"
                        tone: "#2DD4BF"
                        onClicked: panel.controller.addCamera3D(50)
                    }
                }
                Section {
                    title: "Light"
                    SwitchRow {
                        objectName: "seqLightOn"
                        label: "On"
                        on: panel.comp.lightOn === true
                        onToggled: next => panel.controller.setSequenceLight("enabled", next)
                    }
                    SequenceValue {
                        visible: panel.comp.lightOn === true
                        label: "Position X"; of: "light"; field: "posX"; value: panel.comp.light?.posX ?? 400
                        step: 2; from: -panel.comp.width; to: panel.comp.width
                        decimals: 0; suffix: " px"
                    }
                    SequenceValue {
                        visible: panel.comp.lightOn === true
                        label: "Position Y"; of: "light"; field: "posY"; value: panel.comp.light?.posY ?? -400
                        step: 2; from: -panel.comp.height; to: panel.comp.height
                        decimals: 0; suffix: " px"
                    }
                    SequenceValue {
                        visible: panel.comp.lightOn === true
                        label: "Depth"; of: "light"; field: "posZ"; value: panel.comp.light?.posZ ?? -800
                        step: 4; from: -4000; to: 4000
                        decimals: 0; suffix: " px"
                    }
                    SequenceValue {
                        visible: panel.comp.lightOn === true
                        label: "Intensity"; of: "light"; field: "intensity"; value: panel.comp.light?.intensity ?? 1
                        step: 0.01; from: 0; to: 2
                        factor: 100; decimals: 0; suffix: " %"
                    }
                    SequenceValue {
                        visible: panel.comp.lightOn === true
                        label: "Ambient"; of: "light"; field: "ambient"; value: panel.comp.light?.ambient ?? 0.35
                        step: 0.005; from: 0; to: 1
                        factor: 100; decimals: 0; suffix: " %"
                    }
                    SequenceValue {
                        visible: panel.comp.lightOn === true
                        label: "Specular"; of: "light"; field: "specular"; value: panel.comp.light?.specular ?? 0.25
                        step: 0.01; from: 0; to: 2
                        factor: 100; decimals: 0; suffix: " %"
                    }
                    SequenceValue {
                        visible: panel.comp.lightOn === true
                        label: "Shininess"; of: "light"; field: "shininess"; value: panel.comp.light?.shininess ?? 32
                        step: 1; from: 1; to: 256
                        decimals: 0
                    }
                    AddLayerButton {
                        objectName: "addLightLayer"
                        text: "Add Animatable Light Layer"
                        tone: "#F2C14E"
                        onClicked: panel.controller.addLight3D("point")
                    }
                }
                Section {
                    title: "Motion Blur"
                    Item {
                        width: parent.width
                        height: 30
                        Text {
                            x: 2
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Enable"
                            color: Theme.text
                            font.pixelSize: 12
                        }
                        Rectangle {
                            id: blurSwitch
                            objectName: "toggle_sequenceBlur"
                            readonly property bool on: sequence.shutter.enabled ?? true
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: 34
                            height: 18
                            radius: 9
                            color: on ? Theme.primary : Theme.control
                            Rectangle {
                                x: blurSwitch.on ? parent.width - width - 2 : 2
                                anchors.verticalCenter: parent.verticalCenter
                                width: 14
                                height: 14
                                radius: 7
                                color: Theme.text
                            }
                            TapHandler { onTapped: panel.controller.setSequenceMotionBlur("enabled", !blurSwitch.on) }
                        }
                    }
                }
                Text {
                    width: parent.width
                    topPadding: 6
                    wrapMode: Text.WordWrap
                    text: "Duration: " + (panel.controller.timeStyle, panel.controller.timecode(panel.comp.duration)) + "  ·  " + panel.comp.name
                    textFormat: Text.PlainText
                    color: Theme.faint
                    font.pixelSize: 10
                }
                // Dynamic range (SDR / HDR) is not offered: the renderer works in SDR only. A project that asks for HDR says so.
                Text {
                    objectName: "seqHdrNote"
                    visible: panel.comp.hdr === true
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: "This project is set to HDR (HLG). Windows renders and exports it as SDR (Rec. 709)."
                    color: Theme.error
                    font.pixelSize: 10
                }
            }

            Column {
                width: parent.width
                visible: panel.has
                spacing: 2

                Text {
                    width: parent.width
                    text: panel.clip.name ?? ""
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.text
                    font.pixelSize: 13
                    font.bold: true
                }
                Text {
                    width: parent.width
                    bottomPadding: 4
                    text: (panel.clip.kind ?? "") + " · start " + (panel.clip.start ?? "") + " · length " + (panel.clip.duration ?? "")
                    elide: Text.ElideRight
                    color: Theme.faint
                    font.pixelSize: 10
                }

                Section {
                    title: "Text"
                    key: "titleText"
                    visible: panel.clip.isText === true
                    ScrollView {
                        width: parent.width
                        height: 60
                        TextArea {
                            id: titleText
                            objectName: "titleText"
                            property string clipId: ""
                            wrapMode: TextEdit.Wrap
                            textFormat: TextEdit.PlainText
                            color: Theme.text
                            font.pixelSize: 12
                            background: Rectangle {
                                color: Theme.lane
                                border.color: titleText.activeFocus ? Theme.accent : Theme.line
                                radius: 3
                            }
                            function sync() {
                                const s = panel.clip
                                if (s.isText !== true)
                                    return
                                if (s.id !== clipId || (!activeFocus && text !== s.text)) {
                                    clipId = s.id
                                    text = s.text
                                }
                            }
                            Connections {
                                target: panel.controller
                                function onSelectedChanged() { titleText.sync() }
                            }
                            // Typing is one undo step until the field loses focus.
                            onTextChanged: {
                                if (!activeFocus || clipId !== panel.clip.id || text === panel.clip.text)
                                    return
                                panel.controller.beginEditOnce()
                                panel.controller.setClipValue("text", text)
                            }
                            onActiveFocusChanged: if (!activeFocus) panel.controller.endEdit()
                            Keys.onEscapePressed: panel.editingDone()
                        }
                    }
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Font" }
                        MogaCombo {
                            id: fontFamily
                            objectName: "fontFamily"
                            x: 84
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - x
                            model: ["System"].concat(panel.controller.fontFamilies)
                            readonly property string name: panel.clip.fontName ?? ""
                            currentIndex: name === "" ? 0 : model.indexOf(name)
                            // Every name in its own letters (Mac FontPicker).
                            delegate: ItemDelegate {
                                id: fontRow
                                required property string modelData
                                required property int index
                                width: ListView.view ? ListView.view.width : 200
                                height: 26
                                highlighted: fontFamily.highlightedIndex === index
                                contentItem: Text {
                                    text: fontRow.modelData
                                    textFormat: Text.PlainText
                                    color: Theme.text
                                    font.pixelSize: 14
                                    font.family: fontRow.index === 0 ? Qt.application.font.family : fontRow.modelData
                                    elide: Text.ElideRight
                                    verticalAlignment: Text.AlignVCenter
                                }
                                background: Rectangle { color: fontRow.highlighted ? Theme.buttonHover : Theme.sheet }
                            }
                            // A font of the authoring Mac that is not installed keeps its name.
                            displayText: currentIndex < 0 ? name : currentText
                            onActivated: index => panel.controller.setTextStyle("fontName", index === 0 ? "" : model[index])
                        }
                    }
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Weight" }
                        MogaButton {
                            x: 84
                            anchors.verticalCenter: parent.verticalCenter
                            text: panel.clip.bold === true ? "Bold" : "Regular"
                            onClicked: panel.controller.setTextStyle("bold", panel.clip.bold !== true)
                        }
                    }
                    StyleValue {
                        label: "Size"; key: "size"; value: panel.clip.textSize ?? 110
                        step: 1; from: 12; to: 600; decimals: 0
                    }
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Color" }
                        Swatch {
                            x: 84
                            anchors.verticalCenter: parent.verticalCenter
                            color: panel.clip.textColor ?? "white"
                            TapHandler { onTapped: panel.pickColor("color", parent.color) }
                        }
                    }
                }

                Section {
                    title: "Animate"
                    key: "titleAnimation"
                    visible: panel.clip.isText === true
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Preset" }
                        MogaCombo {
                            id: textPreset
                            objectName: "titleAnimationPreset"
                            readonly property var settings: panel.clip.titleAnimation
                            readonly property var ids: ["", "fade", "rise", "drop", "slide", "pop", "typewriter"]
                            x: 84
                            width: parent.width - x
                            model: ["None", "Fade", "Rise", "Drop", "Slide", "Pop", "Typewriter"]
                            currentIndex: settings ? ids.indexOf(settings.preset ?? "rise") : 0
                            onActivated: index => panel.controller.setTextStyle("anim.preset", ids[index])
                        }
                    }
                    Column {
                        width: parent.width
                        visible: !!textPreset.settings
                        spacing: 3
                        Item {
                            width: parent.width
                            height: 28
                            Label { text: "By" }
                            MogaCombo {
                                readonly property var ids: ["character", "word", "line"]
                                x: 84
                                width: parent.width - x
                                model: ["Character", "Word", "Line"]
                                currentIndex: ids.indexOf(textPreset.settings?.unit ?? "character")
                                onActivated: index => panel.controller.setTextStyle("anim.unit", ids[index])
                            }
                        }
                        StyleValue {
                            label: "Duration"; key: "anim.duration"; value: textPreset.settings?.duration ?? 0.5
                            step: 0.01; from: 0.05; to: 3; decimals: 2; suffix: " s"
                        }
                        StyleValue {
                            label: "Stagger"; key: "anim.stagger"; value: textPreset.settings?.stagger ?? 0.06
                            step: 0.01; from: 0; to: 1; decimals: 2; suffix: " s"
                        }
                        StyleValue {
                            visible: [2,3,4].includes(textPreset.currentIndex)
                            label: "Distance"; key: "anim.distance"; value: textPreset.settings?.distance ?? 50
                            step: 1; from: 0; to: 300; decimals: 0; suffix: " px"
                        }
                        MogaButton {
                            width: parent.width
                            checked: textPreset.settings?.animateOut === true
                            text: checked ? "Animate Out · On" : "Animate Out · Off"
                            onClicked: panel.controller.setTextStyle("anim.animateOut", !checked)
                        }
                    }
                }

                Section {
                    title: "Outline"
                    key: "titleOutline"
                    visible: panel.clip.isText === true
                    StyleSwitch {
                        label: "Outline"; key: "outline"
                        on: panel.clip.outlineOn === true
                        tone: panel.clip.outlineColor ?? "black"
                    }
                    StyleValue {
                        visible: panel.clip.outlineOn === true
                        label: "Width"; key: "outlineWidth"; value: panel.clip.outlineWidth ?? 6
                        step: 0.2; from: 1; to: 40; decimals: 1
                    }
                }

                Section {
                    title: "Shadow"
                    key: "titleShadow"
                    visible: panel.clip.isText === true
                    StyleSwitch {
                        label: "Shadow"; key: "shadow"
                        on: panel.clip.shadowOn === true
                        tone: panel.clip.shadowColor ?? "black"
                    }
                    StyleValue {
                        visible: panel.clip.shadowOn === true
                        label: "Opacity"; key: "shadowOpacity"; value: panel.clip.shadowOpacity ?? 0.6
                        step: 0.005; from: 0; to: 1; factor: 100; decimals: 0; suffix: " %"
                    }
                    StyleValue {
                        visible: panel.clip.shadowOn === true
                        label: "Blur"; key: "shadowBlur"; value: panel.clip.shadowBlur ?? 14
                        step: 0.2; from: 0; to: 60; decimals: 1
                    }
                    StyleValue {
                        visible: panel.clip.shadowOn === true
                        label: "Distance"; key: "shadowDistance"; value: panel.clip.shadowDistance ?? 5
                        step: 0.2; from: 0; to: 60; decimals: 1
                    }
                }

                Section {
                    title: "Fill"
                    visible: panel.clip.isSolid === true
                    Row {
                        spacing: 6
                        Rectangle {
                            width: 26
                            height: 26
                            radius: 3
                            color: panel.clip.color ?? "black"
                            border.color: Theme.border
                        }
                        Repeater {
                            model: ["#000000", "#ffffff", "#4e2178", "#a3e635", "#f0503c"]
                            delegate: Rectangle {
                                required property string modelData
                                width: 20
                                height: 20
                                y: 3
                                radius: 10
                                color: modelData
                                border.color: Theme.dim
                                TapHandler { onTapped: panel.controller.setSolidColor(parent.color) }
                            }
                        }
                        MogaButton {
                            text: "More…"
                            onClicked: panel.pickColor("solid", panel.clip.color)
                        }
                    }
                }

                Section {
                    id: shapeSection
                    title: "Shape"
                    visible: panel.clip.shape !== undefined
                    readonly property var spec: panel.clip.shape ?? ({})
                    readonly property var kinds: ["rectangle", "ellipse", "triangle", "polygon", "star"]
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Type" }
                        MogaCombo {
                            objectName: "shapeKind"
                            x: 84
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - x
                            model: ["Rectangle", "Ellipse", "Triangle", "Polygon", "Star"]
                            currentIndex: Math.max(0, shapeSection.kinds.indexOf(shapeSection.spec.kind))
                            onActivated: index => panel.controller.setShape("kind", shapeSection.kinds[index])
                        }
                    }
                    Property {
                        label: "Width"; key: "shape.width"; value: shapeSection.spec.width ?? 0.5
                        from: 0.02; to: 3; factor: 100; step: 0.005; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Height"; key: "shape.height"; value: shapeSection.spec.height ?? 0.5
                        from: 0.02; to: 3; factor: 100; step: 0.005; decimals: 0; suffix: " %"
                    }
                    Property {
                        visible: shapeSection.spec.kind === "rectangle"
                        label: "Corners"; key: "shape.corner"; value: shapeSection.spec.corner ?? 0
                        from: 0; to: 100; step: 0.5; decimals: 0
                    }
                    Property {
                        visible: shapeSection.spec.kind === "polygon" || shapeSection.spec.kind === "star"
                        label: shapeSection.spec.kind === "star" ? "Points" : "Sides"; key: "shape.points"
                        value: shapeSection.spec.points ?? 5; from: 3; to: 12; step: 0.05; decimals: 0
                    }
                    Property {
                        visible: shapeSection.spec.kind === "star"
                        label: "Inner"; key: "shape.inner"; value: shapeSection.spec.inner ?? 45
                        from: 10; to: 90; step: 0.5; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Outline"; key: "shape.outline"; value: shapeSection.spec.outline ?? 0
                        from: 0; to: 60; step: 0.25; decimals: 0; suffix: " px"
                    }
                    Item {
                        visible: (shapeSection.spec.outline ?? 0) > 0
                        width: parent.width
                        height: 26
                        Label { text: "Outline colour" }
                        Swatch {
                            x: 84
                            anchors.verticalCenter: parent.verticalCenter
                            color: panel.clip.shapeStroke ?? "white"
                            TapHandler { onTapped: panel.pickColor("shapeOutline", parent.color) }
                        }
                    }
                }
                Section {
                    id: particleSection
                    title: "Particles"
                    visible: panel.clip.particles !== undefined
                    readonly property var spec: panel.clip.particles ?? ({})
                    readonly property var sprites: ["soft", "dot", "spark", "square"]
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Sprite" }
                        MogaCombo {
                            objectName: "particleSprite"
                            x: 84
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - x
                            model: ["Soft", "Dot", "Spark", "Square"]
                            currentIndex: Math.max(0, particleSection.sprites.indexOf(particleSection.spec.sprite))
                            onActivated: index => panel.controller.setParticles("sprite", particleSection.sprites[index])
                        }
                    }
                    Property {
                        label: "Rate"; key: "particles.rate"; value: particleSection.spec.rate ?? 40
                        from: 1; to: 300; step: 0.5; decimals: 0; suffix: " /s"
                    }
                    Property {
                        label: "Life"; key: "particles.life"; value: particleSection.spec.life ?? 1.8
                        from: 0.2; to: 8; step: 0.02; decimals: 1; suffix: " s"
                    }
                    Property {
                        label: "Speed"; key: "particles.speed"; value: particleSection.spec.speed ?? 0.3
                        from: 0; to: 1.5; factor: 100; step: 0.005; decimals: 0
                    }
                    Property {
                        label: "Direction"; key: "particles.angle"; value: particleSection.spec.angle ?? 0
                        from: -180; to: 180; step: 1; decimals: 0; suffix: "°"
                    }
                    Property {
                        label: "Spread"; key: "particles.spread"; value: particleSection.spec.spread ?? 40
                        from: 0; to: 360; step: 1; decimals: 0; suffix: "°"
                    }
                    Property {
                        label: "Gravity"; key: "particles.gravity"; value: particleSection.spec.gravity ?? 0
                        from: -1.5; to: 1.5; factor: 100; step: 0.005; decimals: 0
                    }
                    Property {
                        label: "Size"; key: "particles.size"; value: particleSection.spec.size ?? 0.03
                        from: 0.005; to: 0.2; factor: 100; step: 0.0005; decimals: 1; suffix: " %"
                    }
                    Property {
                        label: "End size"; key: "particles.sizeEnd"; value: particleSection.spec.sizeEnd ?? 0.3
                        from: 0; to: 3; factor: 100; step: 0.01; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Origin X"; key: "particles.x"; value: particleSection.spec.x ?? 0.5
                        from: -0.1; to: 1.1; factor: 100; step: 0.005; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Origin Y"; key: "particles.y"; value: particleSection.spec.y ?? 0.8
                        from: -0.1; to: 1.1; factor: 100; step: 0.005; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Line width"; key: "particles.width"; value: particleSection.spec.width ?? 0
                        from: 0; to: 1.2; factor: 100; step: 0.005; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Seed"; key: "particles.seed"; value: particleSection.spec.seed ?? 7
                        from: 0; to: 99; step: 0.25; decimals: 0
                    }
                    SwitchRow {
                        objectName: "particleFade"
                        label: "Fade colour"
                        on: particleSection.spec.fadeColor !== false
                        onToggled: next => panel.controller.setParticles("fadeColor", next)
                    }
                    Item {
                        visible: particleSection.spec.fadeColor !== false
                        width: parent.width
                        height: 26
                        Label { text: "End colour" }
                        Swatch {
                            x: 84
                            anchors.verticalCenter: parent.verticalCenter
                            color: panel.clip.particleEndColor ?? "white"
                            TapHandler { onTapped: panel.pickColor("particleEnd", parent.color) }
                        }
                    }
                    SwitchRow {
                        objectName: "particlePrewarm"
                        label: "Start filled"
                        on: particleSection.spec.prewarm === true
                        onToggled: next => panel.controller.setParticles("prewarm", next)
                    }
                }
                Section {
                    title: "Playback"
                    key: "playback"
                    visible: panel.clip.hasSound === true || panel.clip.retimable === true
                    Property {
                        visible: panel.clip.hasSound === true
                        label: "Volume"; key: "gain"; value: panel.clip.gain ?? 0
                        step: 0.2; from: -60; to: 12; decimals: 1; suffix: " dB"
                    }
                    Property {
                        visible: panel.clip.retimable === true
                        label: "Speed"; key: "speed"; value: panel.clip.speed ?? 1
                        step: 0.01; from: 0.05; to: 100; factor: 100; decimals: 0; suffix: " %"
                    }
                    // MOGA: the speed ramp (SpeedRamp.swift). The toggle offers the Mac's default
                    // "eases into the speed" curve; the graph's dots drag the segments, positions
                    // sideways and their segment's speed up and down (log scale).
                    Item {
                        visible: panel.clip.retimable === true
                        width: parent.width
                        height: visible ? 28 : 0
                        Label { text: "Speed Ramp" }
                        MogaButton {
                            x: 84
                            width: Math.max(0, parent.width - x)
                            text: panel.clip.ramped ? "Remove Ramp" : "Speed Ramp"
                            onClicked: panel.controller.toggleRamp()
                        }
                    }
                    Canvas {
                        id: rampGraph
                        visible: (panel.clip.ramped ?? false) === true
                        width: parent.width
                        height: visible ? 120 : 0
                        // Speeds are read up and down on a log scale of 5%..2000%.
                        readonly property real speedLow: 0.05
                        readonly property real speedHigh: 20
                        readonly property var lowLn: Math.log(speedLow)
                        readonly property var highLn: Math.log(speedHigh)
                        property double vStart: shape ? shape.startSpeed : 1
                        property double vMid: shape ? (shape.mid ?? 1) : 1
                        property double vEnd: shape ? shape.endSpeed : 1
                        property double p1: shape ? shape.p1 : 0
                        property double p2: shape ? shape.p2 : 0
                        property double p3: shape ? shape.p3 : 1
                        property double p4: shape ? shape.p4 : 1
                        property int draggingDot: -1
                        readonly property var shape: panel.clip.ramp ?? null

                        function yOf(v) {
                            const s = Math.min(speedHigh, Math.max(speedLow, v));
                            return height * (1 - (Math.log(s) - lowLn) / (highLn - lowLn));
                        }
                        function speedAt(dragX) {
                            const v = speedLow * Math.pow(speedHigh / speedLow,
                                                          1 - Math.min(1, Math.max(0, dragX / height)));
                            return v;
                        }
                        function speedOf(u) {
                            const blend = (a, b, k) => Math.exp(Math.log(a) + (Math.log(b) - Math.log(a)) * k * k * (3 - 2 * k));
                            if (u < p2)
                                return u <= p1 ? vStart : blend(vStart, vMid, (u - p1) / (p2 - p1));
                            if (u > p3)
                                return u >= p4 ? vEnd : blend(vMid, vEnd, (u - p3) / (p4 - p3));
                            return vMid;
                        }
                        onShapeChanged: {
                            if (draggingDot >= 0)
                                return;
                            vStart = shape ? shape.startSpeed : 1;
                            vMid = shape ? (shape.mid ?? 1) : 1;
                            vEnd = shape ? shape.endSpeed : 1;
                            p1 = shape ? shape.p1 : 0;
                            p2 = shape ? shape.p2 : 0;
                            p3 = shape ? shape.p3 : 1;
                            p4 = shape ? shape.p4 : 1;
                            requestPaint();
                        }
                        onP1Changed: requestPaint()
                        onP2Changed: requestPaint()
                        onP3Changed: requestPaint()
                        onP4Changed: requestPaint()
                        onVStartChanged: requestPaint()
                        onVMidChanged: requestPaint()
                        onVEndChanged: requestPaint()
                        onWidthChanged: requestPaint()
                        onHeightChanged: requestPaint()
                        onPaint: {
                            const ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);
                            if (width <= 0)
                                return;
                            ctx.fillStyle = "#1c1729";
                            ctx.fillRect(0, 0, width, height);
                            // the clip's own speed as a faint reference line
                            ctx.strokeStyle = "#4a4160";
                            ctx.lineWidth = 1;
                            ctx.beginPath();
                            const atMid = yOf(vMid);
                            ctx.moveTo(0, atMid);
                            ctx.lineTo(width, atMid);
                            ctx.stroke();
                            // filled curve of the whole footage
                            ctx.beginPath();
                            for (let step = 0; step <= 120; ++step) {
                                const u = step / 120;
                                const y = yOf(speedOf(u));
                                if (step === 0)
                                    ctx.moveTo(u * width, y);
                                else
                                    ctx.lineTo(u * width, y);
                            }
                            ctx.strokeStyle = "#a3e635";
                            ctx.lineWidth = 1.5;
                            ctx.stroke();
                            // segment marks and the dots
                            ctx.lineWidth = 1;
                            for (const [u, y] of [[p1, yOf(vStart)], [p2, yOf(vMid)], [p3, yOf(vMid)], [p4, yOf(vEnd)]]) {
                                ctx.strokeStyle = draggingDot >= 0 ? "#8a81a0" : "#7a4db3";
                                ctx.beginPath();
                                ctx.moveTo(u * width, 0);
                                ctx.lineTo(u * width, height);
                                ctx.stroke();
                            }
                            for (const [u, y] of [[p1, yOf(vStart)], [p2, yOf(vMid)], [p3, yOf(vMid)], [p4, yOf(vEnd)]]) {
                                ctx.fillStyle = "#a3e635";
                                ctx.beginPath();
                                ctx.arc(u * width, y, 4.5, 0, 2 * Math.PI);
                                ctx.fill();
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            function nearest(x, y) {
                                var dot = -1, best = 400;
                                const spots = [[rampGraph.p1, rampGraph.yOf(rampGraph.vStart), 0],
                                               [rampGraph.p2, rampGraph.yOf(rampGraph.vMid), 1],
                                               [rampGraph.p3, rampGraph.yOf(rampGraph.vMid), 2],
                                               [rampGraph.p4, rampGraph.yOf(rampGraph.vEnd), 3]];
                                for (var i = 0; i < spots.length; ++i) {
                                    const d = Math.pow(spots[i][0] * rampGraph.width - x, 2)
                                              + Math.pow(spots[i][1] - y, 2);
                                    if (d < best) {
                                        best = d;
                                        dot = spots[i][2];
                                    }
                                }
                                return dot;
                            }
                            onPressed: mouse => { rampGraph.draggingDot = nearest(mouse.x, mouse.y); }
                            onReleased: {
                                if (rampGraph.draggingDot < 0)
                                    return;
                                rampGraph.draggingDot = -1;
                                panel.controller.setRamp(rampGraph.p1, rampGraph.p2, rampGraph.p3,
                                                         rampGraph.p4, rampGraph.vStart,
                                                         rampGraph.vMid, rampGraph.vEnd);
                            }
                            onPositionChanged: mouse => {
                                if (rampGraph.draggingDot < 0)
                                    return;
                                const u = Math.min(1, Math.max(0, mouse.x / rampGraph.width));
                                const speed = rampGraph.speedAt(Math.min(rampGraph.height,
                                                                         Math.max(0, mouse.y)));
                                if (rampGraph.draggingDot === 0)
                                    rampGraph.p1 = Math.min(rampGraph.p2 - 0.02, u);
                                else if (rampGraph.draggingDot === 1) {
                                    rampGraph.p2 = Math.min(rampGraph.p3 - 0.01, Math.max(rampGraph.p1 + 0.001, u));
                                    rampGraph.vMid = speed;
                                } else if (rampGraph.draggingDot === 2) {
                                    rampGraph.p3 = Math.max(rampGraph.p2 + 0.001, Math.min(rampGraph.p4, u));
                                    rampGraph.vMid = speed;
                                } else
                                    rampGraph.p4 = Math.max(rampGraph.p3 + 0.02, u);
                            }
                        }
                    }
                }

                Section {
                    title: "Transform"
                    key: panel.clip.isText === true ? "titlePosition" : "transform"
                    visible: panel.clip.visual === true
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Blend Mode" }
                        MogaCombo {
                            objectName: "blendMode"
                            x: 84
                            width: Math.max(0, parent.width - x)
                            anchors.verticalCenter: parent.verticalCenter
                            readonly property var modes: panel.clip.blendModes ?? []
                            model: Array.from(modes, key => key.charAt(0).toUpperCase()
                                   + key.slice(1).replace(/([A-Z])/g, " $1"))
                            currentIndex: modes.indexOf(panel.clip.blend ?? "normal")
                            displayText: currentIndex < 0 ? panel.clip.blend ?? "" : currentText
                            onActivated: index => panel.controller.setClipValue("blend", modes[index])
                        }
                    }
                    Property {
                        label: "Scale"; key: "scale"; animatable: true; value: panel.clip.scale ?? 1
                        step: 0.005; from: 0.05; to: 10; factor: 100; decimals: 1; suffix: " %"
                        move: panel.clip.canAnchor === true ? "zoom" : ""
                    }
                    MoveGraph { controller: panel.controller; selected: panel.clip; which: "zoom" }
                    Property {
                        label: "Position X"; key: "x"; animatable: true; value: panel.clip.x ?? 0
                        step: 0.002; from: -10; to: 10; factor: 100; decimals: 1; suffix: " %"
                        move: panel.clip.canAnchor === true ? "xMove" : ""
                    }
                    MoveGraph { controller: panel.controller; selected: panel.clip; which: "xMove" }
                    Property {
                        label: "Position Y"; key: "y"; animatable: true; value: panel.clip.y ?? 0
                        step: 0.002; from: -10; to: 10; factor: 100; decimals: 1; suffix: " %"
                        move: panel.clip.canAnchor === true ? "yMove" : ""
                    }
                    MoveGraph { controller: panel.controller; selected: panel.clip; which: "yMove" }
                    Property {
                        label: "Rotation"; key: "rotation"; animatable: true; value: panel.clip.rotation ?? 0
                        step: 0.5; from: -720; to: 720; decimals: 1; suffix: "°"
                    }
                    // The pivot of Scale and Rotation, shown in frame pixels and stored as a fraction.
                    Property {
                        visible: panel.clip.canAnchor === true
                        label: "Anchor X"; key: "anchorX"; value: panel.clip.anchorX ?? 0
                        factor: panel.clip.frameW ?? 1920; step: 1 / factor; from: -1; to: 1; decimals: 0; suffix: " px"
                    }
                    Property {
                        visible: panel.clip.canAnchor === true
                        label: "Anchor Y"; key: "anchorY"; value: panel.clip.anchorY ?? 0
                        factor: panel.clip.frameH ?? 1080; step: 1 / factor; from: -1; to: 1; decimals: 0; suffix: " px"
                    }
                    Property {
                        label: "Opacity"; key: "opacity"; animatable: true; value: panel.clip.opacity ?? 1
                        step: 0.005; from: 0; to: 1; factor: 100; decimals: 0; suffix: " %"
                    }
                    // Align and distribute the selected clips to the frame or the 80 % safe margin (Mac
                    // Inspector's six icons; the Clip menu has them too).
                    Row {
                        width: parent.width
                        height: 28
                        spacing: 4
                        MogaButton { objectName: "alignLeft"; text: "Left"; onClicked: panel.controller.alignSelection("left", panel.alignSafe) }
                        MogaButton { objectName: "alignCenterH"; text: "Center H"; onClicked: panel.controller.alignSelection("center_h", panel.alignSafe) }
                        MogaButton { objectName: "alignRight"; text: "Right"; onClicked: panel.controller.alignSelection("right", panel.alignSafe) }
                        MogaButton {
                            objectName: "alignSafeToggle"
                            text: panel.alignSafe ? "Safe 80%" : "Frame"
                            checkable: true
                            checked: panel.alignSafe
                            onClicked: panel.alignSafe = !panel.alignSafe
                        }
                    }
                    Row {
                        width: parent.width
                        height: 28
                        spacing: 4
                        MogaButton { objectName: "alignTop"; text: "Top"; onClicked: panel.controller.alignSelection("top", panel.alignSafe) }
                        MogaButton { objectName: "alignCenterV"; text: "Center V"; onClicked: panel.controller.alignSelection("center_v", panel.alignSafe) }
                        MogaButton { objectName: "alignBottom"; text: "Bottom"; onClicked: panel.controller.alignSelection("bottom", panel.alignSafe) }
                        MogaButton { objectName: "alignCenterFrame"; text: "Center in Frame"; onClicked: panel.controller.alignSelection("center_frame", panel.alignSafe) }
                    }
                    Row {
                        width: parent.width
                        height: 28
                        spacing: 4
                        MogaButton { objectName: "distributeH"; text: "Distribute H"; onClicked: panel.controller.distributeSelection(true) }
                        MogaButton { objectName: "distributeV"; text: "Distribute V"; onClicked: panel.controller.distributeSelection(false) }
                    }
                }

                // A pre-composition clip: opens its composition in the viewer (Mac Inspector).
                Section {
                    title: "Pre-composition"
                    visible: !!panel.clip.precompId
                    MogaButton {
                        objectName: "openPrecomp"
                        text: "Open Pre-comp"
                        onClicked: panel.controller.openComposition(panel.clip.precompId)
                    }
                }

                // MOGA: 3D layers (Layer3D): depth, orientation and the light they accept, seen
                // through the sequence's camera. The scrubbers of an animated property key at the playhead.
                Section {
                    id: layer3DSection
                    title: "3D Layer"
                    key: "layer3D"
                    visible: panel.clip.visual === true && panel.clip.kind !== "audio"
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "3D Layer" }
                        MogaButton {
                            objectName: "toggle_3d"
                            x: 84
                            text: panel.clip.is3D ? "On" : "Off"
                            accented: panel.clip.is3D === true
                            onClicked: panel.controller.setLayer3D(panel.clip.id, !panel.clip.is3D)
                        }
                    }
                    Property {
                        visible: panel.clip.is3D === true
                        label: "Position Z"; key: "posZ"; animatable: true; value: panel.clip.posZ ?? 0
                        step: 2; from: -100000; to: 100000; decimals: 0; suffix: " px"
                    }
                    Property {
                        visible: panel.clip.is3D === true
                        label: "Rotation X"; key: "rotX"; animatable: true; value: panel.clip.rotX ?? 0
                        step: 0.5; from: -3600; to: 3600; decimals: 1; suffix: "°"
                    }
                    Property {
                        visible: panel.clip.is3D === true
                        label: "Rotation Y"; key: "rotY"; animatable: true; value: panel.clip.rotY ?? 0
                        step: 0.5; from: -3600; to: 3600; decimals: 1; suffix: "°"
                    }
                    Property {
                        visible: panel.clip.is3D === true
                        label: "Anchor Z"; key: "l3d.anchorZ"; value: panel.clip.anchorZ ?? 0
                        step: 2; from: -100000; to: 100000; decimals: 0; suffix: " px"
                    }
                    // 3D Extrude (Mac Layer3D.extrusionDepth): the image's outline becomes the solid's sides.
                    Property {
                        visible: panel.clip.is3D === true && panel.clip.kind === "image"
                        label: "Extrusion"; key: "l3d.extrusionDepth"; value: panel.clip.extrusionDepth ?? 0
                        step: 1; from: 0; to: 500; decimals: 0; suffix: " px"
                    }
                    Item {
                        visible: panel.clip.is3D === true
                        width: parent.width
                        height: 28
                        Label { text: "Lights" }
                        MogaButton {
                            objectName: "toggle_acceptsLights"
                            x: 84
                            text: panel.clip.acceptsLights ? "Accepts" : "Ignores"
                            accented: panel.clip.acceptsLights === true
                            onClicked: panel.controller.setClipValue("l3d.acceptsLights", !panel.clip.acceptsLights)
                        }
                    }
                }

                // MOGA: a camera layer (Camera3DData) and a light layer (Light3DData).
                Section {
                    id: cameraSection
                    title: "Camera"
                    visible: panel.clip.rig === "camera"
                    readonly property var data: panel.clip.rigData ?? {}
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Type" }
                        MogaButton {
                            objectName: "toggle_twoNode"
                            x: 84
                            readonly property bool two: cameraSection.data.twoNode ?? true
                            text: two ? "Two-Node" : "One-Node"
                            accented: two
                            onClicked: panel.controller.setClipValue("cam.twoNode", !two)
                        }
                    }
                    Property {
                        label: "Lens"; key: "cam.lensMm"; value: panel.clip.lensMm ?? 50
                        step: 0.5; from: 5; to: 1000; decimals: 0; suffix: " mm"
                    }
                    Property {
                        label: "Field of View"; key: "cam.fov"; animatable: true; value: panel.clip["cam.fov"] ?? 50
                        step: 0.2; from: 5; to: 160; decimals: 1; suffix: "°"
                    }
                    Repeater {
                        model: [
                            {label: "Position X", key: "cam.posX"}, {label: "Position Y", key: "cam.posY"},
                            {label: "Position Z", key: "cam.posZ"}, {label: "Target X", key: "cam.poiX", two: true},
                            {label: "Target Y", key: "cam.poiY", two: true}, {label: "Target Z", key: "cam.poiZ", two: true},
                            {label: "Rotation X", key: "cam.rotX", deg: true}, {label: "Rotation Y", key: "cam.rotY", deg: true},
                            {label: "Rotation Z", key: "cam.rotZ", deg: true}
                        ]
                        delegate: Property {
                            required property var modelData
                            visible: !modelData.two || (cameraSection.data.twoNode ?? true)
                            label: modelData.label; key: modelData.key; animatable: true
                            value: panel.clip[modelData.key] ?? 0
                            step: modelData.deg ? 0.5 : 2; from: -1000000; to: 1000000
                            decimals: modelData.deg ? 1 : 0; suffix: modelData.deg ? "°" : " px"
                        }
                    }
                    // Depth of field (Mac Camera3D: dofEnabled, dofFocus, dofAperture, dofBlur; the
                    // compositor blurs each 3D layer by the circle of confusion of its depth).
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Depth of Field" }
                        MogaButton {
                            objectName: "toggle_dof"
                            x: 84
                            readonly property bool on: cameraSection.data.dofEnabled ?? false
                            text: on ? "On" : "Off"
                            accented: on
                            onClicked: panel.controller.setClipValue("cam.dofEnabled", !on)
                        }
                    }
                    Item {
                        width: parent.width
                        height: 28
                        visible: cameraSection.data.dofEnabled === true
                        Label { text: "Focus on POI" }
                        MogaButton {
                            objectName: "toggle_dofPOI"
                            x: 84
                            readonly property bool on: cameraSection.data.autoFocusPOI ?? false
                            text: on ? "On" : "Off"
                            accented: on
                            onClicked: panel.controller.setClipValue("cam.autoFocusPOI", !on)
                        }
                    }
                    Property {
                        visible: cameraSection.data.dofEnabled === true
                        label: "Focus Distance"; key: "cam.dofFocus"; animatable: true
                        value: panel.clip["cam.dofFocus"] ?? 1000
                        step: 5; from: 0; to: 100000; decimals: 0; suffix: " px"
                    }
                    Property {
                        visible: cameraSection.data.dofEnabled === true
                        label: "Aperture"; key: "cam.dofAperture"; animatable: true
                        value: panel.clip["cam.dofAperture"] ?? 25
                        step: 1; from: 0; to: 200; decimals: 1
                    }
                    Property {
                        visible: cameraSection.data.dofEnabled === true
                        label: "Blur"; key: "cam.dofBlur"
                        value: cameraSection.data.dofBlur ?? 100
                        step: 1; from: 0; to: 300; decimals: 0; suffix: " %"
                    }
                    // Scene effects of the camera (Mac Model3DRenderer): bloom on the bright parts and
                    // ambient occlusion on the creases of the 3D solids.
                    Property {
                        label: "Bloom"; key: "cam.bloom"; value: cameraSection.data.bloom ?? 0
                        step: 1; from: 0; to: 100; decimals: 0
                    }
                    Property {
                        label: "Bloom Threshold"; key: "cam.bloomThreshold"; value: cameraSection.data.bloomThreshold ?? 70
                        step: 1; from: 0; to: 100; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Ambient Occlusion"; key: "cam.ambientOcclusion"; value: cameraSection.data.ambientOcclusion ?? 0
                        step: 1; from: 0; to: 100; decimals: 0
                    }
                }
                Section {
                    id: lightSection
                    title: "Light"
                    visible: panel.clip.rig === "light"
                    readonly property var data: panel.clip.rigData ?? {}
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Type" }
                        MogaCombo {
                            objectName: "lightKind"
                            x: 84
                            width: Math.max(0, parent.width - x)
                            anchors.verticalCenter: parent.verticalCenter
                            readonly property var kinds: ["point", "spot", "directional", "ambient"]
                            model: ["Point", "Spot", "Parallel", "Ambient"]
                            currentIndex: kinds.indexOf(lightSection.data.kind ?? "point")
                            onActivated: index => panel.controller.setClipValue("light.kind", kinds[index])
                        }
                    }
                    Property {
                        label: "Intensity"; key: "light.intensity"; animatable: true; value: panel.clip["light.intensity"] ?? 1
                        step: 0.01; from: 0; to: 5; factor: 100; decimals: 0; suffix: " %"
                    }
                    Repeater {
                        model: [{label: "Position X", key: "light.posX"}, {label: "Position Y", key: "light.posY"},
                                {label: "Position Z", key: "light.posZ"}]
                        delegate: Property {
                            required property var modelData
                            label: modelData.label; key: modelData.key; animatable: true
                            value: panel.clip[modelData.key] ?? 0
                            step: 2; from: -1000000; to: 1000000; decimals: 0; suffix: " px"
                        }
                    }
                    // The rest of the Mac's Light 3D inspector: ambient, specular, shininess, cone (spot),
                    // target, falloff and shadows (the shadow map itself is not drawn yet).
                    Property {
                        label: "Ambient"; key: "light.ambient"; value: lightSection.data.ambient ?? 0.35
                        step: 0.01; from: 0; to: 1; factor: 100; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Specular"; key: "light.specular"; value: lightSection.data.specular ?? 0.25
                        step: 0.01; from: 0; to: 2; factor: 100; decimals: 0; suffix: " %"
                    }
                    Property {
                        label: "Shininess"; key: "light.shininess"; value: lightSection.data.shininess ?? 32
                        step: 1; from: 1; to: 256; decimals: 0
                    }
                    Property {
                        visible: (lightSection.data.kind ?? "point") === "spot"
                        label: "Cone Angle"; key: "light.coneAngle"; value: lightSection.data.coneAngle ?? 60
                        step: 1; from: 2; to: 175; decimals: 0; suffix: "°"
                    }
                    Property {
                        visible: (lightSection.data.kind ?? "point") === "spot"
                        label: "Cone Feather"; key: "light.coneFeather"; value: lightSection.data.coneFeather ?? 50
                        step: 1; from: 0; to: 100; decimals: 0; suffix: " %"
                    }
                    Repeater {
                        model: [{label: "Target X", key: "light.targetX"}, {label: "Target Y", key: "light.targetY"},
                                {label: "Target Z", key: "light.targetZ"}]
                        delegate: Property {
                            required property var modelData
                            visible: ["spot", "directional"].indexOf(lightSection.data.kind ?? "point") >= 0
                            label: modelData.label; key: modelData.key
                            value: lightSection.data[modelData.key.slice(6)] ?? 0
                            step: 2; from: -1000000; to: 1000000; decimals: 0; suffix: " px"
                        }
                    }
                    Item {
                        width: parent.width
                        height: 28
                        visible: ["point", "spot"].indexOf(lightSection.data.kind ?? "point") >= 0
                        Label { text: "Falloff" }
                        MogaCombo {
                            objectName: "lightFalloff"
                            x: 84
                            width: Math.max(0, parent.width - x)
                            anchors.verticalCenter: parent.verticalCenter
                            readonly property var kinds: ["none", "smooth", "inverseSquareClamped"]
                            model: ["None", "Smooth", "Inverse Square"]
                            currentIndex: kinds.indexOf(lightSection.data.falloff ?? "none")
                            onActivated: index => panel.controller.setClipValue("light.falloff", kinds[index])
                        }
                    }
                    Property {
                        visible: ["point", "spot"].indexOf(lightSection.data.kind ?? "point") >= 0
                                 && (lightSection.data.falloff ?? "none") !== "none"
                        label: "Falloff Radius"; key: "light.falloffRadius"; value: lightSection.data.falloffRadius ?? 500
                        step: 5; from: 0; to: 100000; decimals: 0; suffix: " px"
                    }
                    Property {
                        visible: ["point", "spot"].indexOf(lightSection.data.kind ?? "point") >= 0
                                 && (lightSection.data.falloff ?? "none") !== "none"
                        label: "Falloff Distance"; key: "light.falloffDistance"; value: lightSection.data.falloffDistance ?? 1000
                        step: 5; from: 1; to: 100000; decimals: 0; suffix: " px"
                    }
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Shadows" }
                        MogaButton {
                            objectName: "lightShadows"
                            x: 84
                            readonly property bool on: lightSection.data.castsShadows ?? false
                            text: on ? "Casts" : "Off"
                            accented: on
                            onClicked: panel.controller.setClipValue("light.castsShadows", !on)
                        }
                    }
                    Property {
                        visible: lightSection.data.castsShadows === true
                        label: "Shadow Darkness"; key: "light.shadowDarkness"; value: lightSection.data.shadowDarkness ?? 85
                        step: 0.5; from: 0; to: 100; decimals: 0; suffix: " %"
                    }
                }

                // MOGA: the track matte (MatteMode): another clip's alpha or luminance cuts this
                // one; the candidates sit on earlier video tracks, like on the Mac.
                Section {
                    id: trackSection
                    title: "Track"
                    visible: panel.clip.trackable === true
                    readonly property var t: panel.clip.track
                    readonly property bool measured: (t?.samples ?? 0) >= 2
                    readonly property bool point: t !== undefined && t.planar !== true
                    MogaButton {
                        objectName: "trackSetTarget"
                        visible: !trackSection.point
                        text: "Set point target"
                        onClicked: panel.controller.setClipValue("track.size", trackSection.t?.size ?? 0.12)
                    }
                    Property {
                        visible: trackSection.point
                        label: "Target X"; key: "track.x"; value: trackSection.t?.x ?? 0.5
                        from: 0; to: 1; factor: 100; step: 0.002; decimals: 1; suffix: " %"
                    }
                    Property {
                        visible: trackSection.point
                        label: "Target Y"; key: "track.y"; value: trackSection.t?.y ?? 0.5
                        from: 0; to: 1; factor: 100; step: 0.002; decimals: 1; suffix: " %"
                    }
                    Property {
                        visible: trackSection.point
                        label: "Box size"; key: "track.size"; value: trackSection.t?.size ?? 0.12
                        from: 0.03; to: 0.5; factor: 100; step: 0.001; decimals: 0; suffix: " %"
                    }
                    Text {
                        width: parent.width
                        visible: trackSection.t !== undefined
                        wrapMode: Text.Wrap
                        color: Theme.faint
                        font.pixelSize: 10
                        text: trackSection.point
                            ? "The target is placed on the clip's first frame. Moving it discards the measurement."
                            : "Camera motion measured over the whole picture."
                    }
                    Flow {
                        width: parent.width
                        spacing: 6
                        MogaButton {
                            objectName: "trackRun"
                            visible: trackSection.point
                            enabled: !panel.controller.tracking
                            text: panel.controller.tracking ? "Working..." : (trackSection.measured ? "Track again" : "Track")
                            onClicked: panel.controller.runTracking(false)
                        }
                        MogaButton {
                            objectName: "trackCamera"
                            enabled: !panel.controller.tracking
                            text: panel.controller.tracking ? "Working..." : "Analyze camera"
                            onClicked: panel.controller.runTracking(true)
                        }
                        MogaButton {
                            objectName: "trackCancel"
                            visible: panel.controller.tracking
                            text: "Cancel"
                            onClicked: panel.controller.cancelTracking()
                        }
                        MogaButton {
                            objectName: "trackStabilize"
                            visible: trackSection.measured
                            text: "Stabilize"
                            onClicked: panel.controller.applyTracking("")
                        }
                        MogaButton {
                            objectName: "trackRemove"
                            visible: trackSection.t !== undefined
                            text: "Remove track"
                            onClicked: panel.controller.removeTracking()
                        }
                    }
                    ProgressBar {
                        objectName: "trackProgress"
                        visible: panel.controller.tracking
                        width: parent.width
                        from: 0
                        to: 100
                        value: panel.controller.trackingProgress
                        Accessible.name: "Tracking progress"
                    }
                    MogaCombo {
                        objectName: "trackAttach"
                        width: parent.width
                        visible: trackSection.measured && (panel.clip.trackTargets?.length ?? 0) > 0
                        model: (panel.clip.trackTargets ?? []).map(item => item.name)
                        currentIndex: -1
                        displayText: "Attach to..."
                        onActivated: index => panel.controller.applyTracking(panel.clip.trackTargets[index].id)
                    }
                }
                Section {
                    id: matteSection
                    title: "Matte"
                    visible: panel.clip.visual === true
                    readonly property var chosen: panel.clip.matte ?? {}
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Matte" }
                        MogaCombo {
                            x: 84
                            width: Math.max(0, parent.width - x)
                            readonly property var candidates: [{id: "", name: "None"}]
                                .concat(panel.clip.matteCandidates ?? [])
                            model: candidates.map(item => item.name)
                            currentIndex: {
                                const id = matteSection.chosen.id ?? ""
                                return candidates.findIndex(item => item.id === id)
                            }
                            onActivated: index =>
                                panel.controller.setMatte(candidates[index].id,
                                                          (matteSection.chosen.mode ?? "alpha"))
                        }
                    }
                    Item {
                        visible: (matteSection.chosen.id ?? "") !== ""
                        width: parent.width
                        height: visible ? 28 : 0
                        Label { text: "Cut by" }
                        MogaCombo {
                            x: 84
                            width: Math.max(0, parent.width - x)
                            readonly property var modes: ["alpha", "alphaInverted", "luma", "lumaInverted"]
                            model: ["Alpha", "Alpha Inverted", "Luminance", "Luminance Inverted"]
                            currentIndex: modes.indexOf(matteSection.chosen.mode ?? "alpha")
                            onActivated: index => panel.controller.setMatteMode(modes[index])
                        }
                    }
                }

                // MOGA: parenting (ParentChain): the layer inherits its parent's position, scale and
                // rotation. The parents offered sit on lower video tracks, like on the Mac.
                Section {
                    id: parentSection
                    title: "Parent"
                    visible: panel.clip.visual === true && panel.clip.kind !== "audio"
                    readonly property var picked: {
                        const rows = panel.controller.rows
                        for (let i = 0; i < rows.length; ++i)
                            for (const c of rows[i].clips)
                                if (c.id === panel.clip.id)
                                    return c
                        return {}
                    }
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Parent" }
                        MogaCombo {
                            objectName: "parentPicker"
                            x: 84
                            width: Math.max(0, parent.width - x)
                            readonly property var candidates: [{id: "", name: "None"}]
                                .concat(parentSection.picked.parentCandidates ?? [])
                            model: candidates.map(item => item.name)
                            currentIndex: {
                                const id = parentSection.picked.parentId ?? ""
                                return Math.max(0, candidates.findIndex(item => item.id === id))
                            }
                            onActivated: index => panel.controller.setParent(panel.clip.id, candidates[index].id)
                        }
                    }
                }

                // MOGA: motion blur (MotionBlur.swift): the layer's switch and the sequence's shutter.
                Section {
                    id: blurSection
                    title: "Motion Blur"
                    visible: panel.clip.canMotionBlur === true
                    readonly property var shutter: panel.controller.composition.motionBlur ?? {}
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Layer" }
                        MogaButton {
                            objectName: "toggle_motionBlur"
                            x: 84
                            text: panel.clip.motionBlur ? "On" : "Off"
                            accented: panel.clip.motionBlur === true
                            onClicked: panel.controller.setClipMotionBlur(panel.clip.id, !panel.clip.motionBlur)
                        }
                    }
                    Item {
                        width: parent.width
                        height: 28
                        Label { text: "Master" }
                        MogaButton {
                            objectName: "toggle_motionBlurMaster"
                            x: 84
                            text: (blurSection.shutter.enabled ?? true) ? "Sequence on" : "Sequence off"
                            accented: blurSection.shutter.enabled ?? true
                            onClicked: panel.controller.setSequenceMotionBlur("enabled", !(blurSection.shutter.enabled ?? true))
                        }
                    }
                    Repeater {
                        model: [
                            {label: "Shutter Angle", key: "shutterAngle", def: 180, from: 0, to: 720, step: 1, suffix: "°"},
                            {label: "Shutter Phase", key: "shutterPhase", def: -90, from: -360, to: 360, step: 1, suffix: "°"},
                            {label: "Samples", key: "samples", def: 16, from: 2, to: 64, step: 0.2, suffix: ""}
                        ]
                        delegate: Item {
                            id: shutterRow
                            required property var modelData
                            width: parent.width
                            height: 28
                            Label { text: shutterRow.modelData.label }
                            ScrubValue {
                                objectName: "scrub_" + shutterRow.modelData.key
                                x: 84
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - x
                                value: blurSection.shutter[shutterRow.modelData.key] ?? shutterRow.modelData.def
                                step: shutterRow.modelData.step
                                from: shutterRow.modelData.from
                                to: shutterRow.modelData.to
                                decimals: 0
                                suffix: shutterRow.modelData.suffix
                                onStarted: panel.controller.beginEdit("Motion Blur Settings")
                                onMoved: next => panel.controller.setSequenceMotionBlur(shutterRow.modelData.key, next)
                                onFinished: panel.controller.endEdit()
                            }
                        }
                    }
                }

                // MOGA: vector masks (VectorMask.swift): Bézier paths that cut the layer's picture.
                Section {
                    id: maskSection
                    title: "Masks"
                    key: "vectorMasks"
                    visible: panel.clip.visual === true && panel.clip.kind !== "audio"
                    Row {
                        spacing: 4
                        Repeater {
                            model: [{shape: "rectangle", label: "▭ Rectangle"}, {shape: "ellipse", label: "◯ Ellipse"},
                                    {shape: "star", label: "★ Star"}, {shape: "polygon", label: "⬡ Polygon"}]
                            delegate: MogaButton {
                                required property var modelData
                                objectName: "addMask_" + modelData.shape
                                text: modelData.label
                                onClicked: panel.controller.addVectorMask(modelData.shape)
                            }
                        }
                    }
                    Repeater {
                        model: panel.clip.vectorMasks ?? []
                        delegate: Column {
                            id: maskItem
                            required property var modelData
                            required property int index
                            width: parent.width
                            spacing: 2
                            Item {
                                width: parent.width
                                height: 26
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Mask " + (maskItem.index + 1) + " · " + (maskItem.modelData.shape ?? "")
                                    color: Theme.text
                                    font.bold: true
                                    font.pixelSize: 12
                                }
                                MogaButton {
                                    anchors.right: parent.right
                                    objectName: "deleteMask_" + maskItem.index
                                    text: "Delete"
                                    onClicked: panel.controller.removeVectorMask(maskItem.index)
                                }
                            }
                            Item {
                                width: parent.width
                                height: 28
                                Label { text: "Mode" }
                                MogaCombo {
                                    x: 84
                                    width: Math.max(0, parent.width - x)
                                    readonly property var modes: ["add", "subtract", "intersect", "difference"]
                                    model: ["Add", "Subtract", "Intersect", "Difference"]
                                    currentIndex: Math.max(0, modes.indexOf(maskItem.modelData.mode ?? "add"))
                                    onActivated: i => panel.controller.setVectorMask(maskItem.index, "mode", modes[i])
                                }
                            }
                            Item {
                                width: parent.width
                                height: 28
                                Label { text: "Inverted" }
                                MogaButton {
                                    x: 84
                                    text: maskItem.modelData.inverted ? "On" : "Off"
                                    accented: maskItem.modelData.inverted === true
                                    onClicked: panel.controller.setVectorMask(maskItem.index, "inverted",
                                                                              !maskItem.modelData.inverted)
                                }
                            }
                            Repeater {
                                model: [
                                    {label: "Feather", key: "feather", def: 0, from: 0, to: 1000, step: 0.5, factor: 1, suffix: " pt"},
                                    {label: "Expansion", key: "expansion", def: 0, from: -500, to: 500, step: 0.5, factor: 1, suffix: " pt"},
                                    {label: "Opacity", key: "opacity", def: 1, from: 0, to: 1, step: 0.005, factor: 100, suffix: " %"},
                                    {label: "Center X", key: "x", def: 0.5, from: -1, to: 2, step: 0.002, factor: 100, suffix: " %"},
                                    {label: "Center Y", key: "y", def: 0.5, from: -1, to: 2, step: 0.002, factor: 100, suffix: " %"},
                                    {label: "Width", key: "width", def: 0.5, from: 0.01, to: 4, step: 0.002, factor: 100, suffix: " %"},
                                    {label: "Height", key: "height", def: 0.5, from: 0.01, to: 4, step: 0.002, factor: 100, suffix: " %"}
                                ]
                                delegate: Item {
                                    id: maskRow
                                    required property var modelData
                                    width: parent.width
                                    height: 28
                                    Label { text: maskRow.modelData.label }
                                    ScrubValue {
                                        objectName: "scrub_mask" + maskItem.index + "_" + maskRow.modelData.key
                                        x: 84
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: parent.width - x
                                        value: maskItem.modelData[maskRow.modelData.key] ?? maskRow.modelData.def
                                        step: maskRow.modelData.step
                                        from: maskRow.modelData.from
                                        to: maskRow.modelData.to
                                        factor: maskRow.modelData.factor
                                        decimals: maskRow.modelData.factor === 100 ? 0 : 1
                                        suffix: maskRow.modelData.suffix
                                        onStarted: panel.controller.beginEdit("Edit Mask")
                                        onMoved: next => panel.controller.setVectorMask(maskItem.index,
                                                                                         maskRow.modelData.key, next)
                                        onFinished: panel.controller.endEdit()
                                    }
                                }
                            }
                            // Stroke (Stroke / Trim Paths / Dashes / Taper / Wave of After Effects).
                            Item {
                                width: parent.width
                                height: 28
                                Label { text: "Paint" }
                                MogaCombo {
                                    x: 84
                                    width: Math.max(0, parent.width - x)
                                    objectName: "maskPaint_" + maskItem.index
                                    readonly property var styles: ["reveal", "onOriginal", "onTransparent"]
                                    model: ["Reveal", "On original", "On transparent"]
                                    currentIndex: Math.max(0, styles.indexOf(maskItem.modelData.paintStyle ?? "reveal"))
                                    onActivated: i => panel.controller.setVectorMask(maskItem.index, "paintStyle", styles[i])
                                }
                            }
                            Item {
                                width: parent.width
                                height: 28
                                Label { text: "Stroke color" }
                                Row {
                                    x: 84
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 3
                                    Repeater {
                                        model: ["", "#ffffff", "#000000", "#ff3b30", "#ffcc00", "#34c759", "#00c7ff", "#5856d6", "#ff2d92"]
                                        delegate: Rectangle {
                                            required property string modelData
                                            objectName: "maskStrokeColor_" + maskItem.index + "_" + modelData
                                            width: 16; height: 16; radius: 3
                                            color: modelData === "" ? "transparent" : modelData
                                            border.color: Theme.text
                                            border.width: 1
                                            Text { visible: parent.modelData === ""; anchors.centerIn: parent
                                                   text: "×"; color: Theme.text; font.pixelSize: 11 }
                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: panel.controller.setVectorMask(maskItem.index, "strokeColor", parent.modelData)
                                            }
                                        }
                                    }
                                    // Any colour, beyond the eight swatches.
                                    Rectangle {
                                        objectName: "maskStrokeColorPick_" + maskItem.index
                                        width: 16; height: 16; radius: 3
                                        color: "transparent"
                                        border.color: Theme.text
                                        border.width: 1
                                        Text { anchors.centerIn: parent; text: "…"; color: Theme.text; font.pixelSize: 11 }
                                        MouseArea { anchors.fill: parent; onClicked: strokeColorDialog.open() }
                                    }
                                }
                                ColorDialog {
                                    id: strokeColorDialog
                                    title: "Stroke Color"
                                    onAccepted: {
                                        const hex = v => Math.round(v * 255).toString(16).padStart(2, "0")
                                        panel.controller.setVectorMask(maskItem.index, "strokeColor",
                                            "#" + hex(selectedColor.r) + hex(selectedColor.g) + hex(selectedColor.b))
                                    }
                                }
                            }
                            Item {
                                width: parent.width
                                height: 28
                                Label { text: "Cap" }
                                MogaCombo {
                                    x: 84
                                    width: Math.max(0, parent.width - x) / 2 - 2
                                    readonly property var caps: ["butt", "round", "square"]
                                    model: ["Butt", "Round", "Square"]
                                    currentIndex: Math.max(0, caps.indexOf(maskItem.modelData.strokeCap ?? "round"))
                                    onActivated: i => panel.controller.setVectorMask(maskItem.index, "strokeCap", caps[i])
                                }
                                MogaCombo {
                                    x: 84 + (parent.width - 84) / 2 + 2
                                    width: Math.max(0, parent.width - x)
                                    readonly property var joins: ["miter", "round", "bevel"]
                                    model: ["Miter", "Round", "Bevel"]
                                    currentIndex: Math.max(0, joins.indexOf(maskItem.modelData.strokeJoin ?? "round"))
                                    onActivated: i => panel.controller.setVectorMask(maskItem.index, "strokeJoin", joins[i])
                                }
                            }
                            Repeater {
                                model: [
                                    {label: "Stroke width", key: "strokeWidth", def: 0, from: 0, to: 500, step: 0.5, factor: 1, suffix: " pt"},
                                    {label: "Stroke opacity", key: "strokeOpacity", def: 1, from: 0, to: 1, step: 0.005, factor: 100, suffix: " %"},
                                    {label: "Hardness", key: "brushHardness", def: 100, from: 0, to: 100, step: 0.5, factor: 1, suffix: " %"},
                                    {label: "Trim start", key: "trimStart", def: 0, from: 0, to: 100, step: 0.5, factor: 1, suffix: " %"},
                                    {label: "Trim end", key: "trimEnd", def: 100, from: 0, to: 100, step: 0.5, factor: 1, suffix: " %"},
                                    {label: "Trim offset", key: "trimOffset", def: 0, from: -3600, to: 3600, step: 1, factor: 1, suffix: " °"},
                                    {label: "Dash", key: "dashLength", def: 0, from: 0, to: 1000, step: 0.5, factor: 1, suffix: " pt"},
                                    {label: "Gap", key: "dashGap", def: 0, from: 0, to: 1000, step: 0.5, factor: 1, suffix: " pt"},
                                    {label: "Dash offset", key: "dashOffset", def: 0, from: -2000, to: 2000, step: 0.5, factor: 1, suffix: " pt"},
                                    {label: "Taper start", key: "taperStartLength", def: 0, from: 0, to: 100, step: 0.5, factor: 1, suffix: " %"},
                                    {label: "Taper end", key: "taperEndLength", def: 0, from: 0, to: 100, step: 0.5, factor: 1, suffix: " %"},
                                    {label: "Miter limit", key: "miterLimit", def: 4, from: 1, to: 20, step: 0.1, factor: 1, suffix: ""},
                                    {label: "Wave amount", key: "waveAmount", def: 0, from: 0, to: 100, step: 0.5, factor: 1, suffix: " %"},
                                    {label: "Wave length", key: "waveLength", def: 40, from: 4, to: 1000, step: 0.5, factor: 1, suffix: " pt"},
                                    {label: "Wave phase", key: "wavePhase", def: 0, from: -3600, to: 3600, step: 1, factor: 1, suffix: " °"}
                                ]
                                delegate: Item {
                                    id: strokeRow
                                    required property var modelData
                                    width: parent.width
                                    height: 28
                                    Label { text: strokeRow.modelData.label }
                                    ScrubValue {
                                        objectName: "scrub_mask" + maskItem.index + "_" + strokeRow.modelData.key
                                        x: 84
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: parent.width - x
                                        value: maskItem.modelData[strokeRow.modelData.key] ?? strokeRow.modelData.def
                                        step: strokeRow.modelData.step
                                        from: strokeRow.modelData.from
                                        to: strokeRow.modelData.to
                                        factor: strokeRow.modelData.factor
                                        decimals: strokeRow.modelData.factor === 100 ? 0 : 1
                                        suffix: strokeRow.modelData.suffix
                                        onStarted: panel.controller.beginEdit("Edit Mask")
                                        onMoved: next => panel.controller.setVectorMask(maskItem.index,
                                                                                         strokeRow.modelData.key, next)
                                        onFinished: panel.controller.endEdit()
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    title: "Effects"
                    visible: panel.clip.visual === true
                    MogaCombo {
                        id: addEffect
                        objectName: "effectPicker"
                        width: parent.width
                        model: panel.controller.effectCatalog
                        textRole: "name"
                        displayText: "+ Add effect"
                        onActivated: index => panel.controller.changeEffect(model[index].kind,"add")
                    }
                    Repeater {
                        model: panel.clip.effects?.length ?? 0
                        delegate: Column {
                            id: effectItem
                            required property int index
                            readonly property var info: panel.clip.effects?.[index]
                            width: parent.width
                            spacing: 2
                            Text {
                                text: effectItem.info?.label ?? ""
                                color: Theme.text
                                font.bold: true
                                font.pixelSize: 12
                                height: 24
                                verticalAlignment: Text.AlignVCenter
                            }
                            Row {
                                spacing: 3
                                MogaButton {
                                    text: effectItem.info?.enabled ? "On" : "Off"
                                    accented: effectItem.info?.enabled ?? false
                                    onClicked: panel.controller.changeEffect(effectItem.info.uid,"toggle")
                                }
                                MogaButton {
                                    text: "↑"
                                    enabled: effectItem.index>0
                                    onClicked: panel.controller.changeEffect(effectItem.info.uid,"up")
                                }
                                MogaButton {
                                    text: "↓"
                                    enabled: effectItem.index+1 < (panel.clip.effects?.length ?? 0)
                                    onClicked: panel.controller.changeEffect(effectItem.info.uid,"down")
                                }
                                MogaButton {
                                    text: "Remove"
                                    onClicked: panel.controller.changeEffect(effectItem.info.uid,"remove")
                                }
                            }
                            Repeater {
                                model: effectItem.info?.params?.length ?? 0
                                delegate: Property {
                                    required property int index
                                    readonly property var spec: effectItem.info?.params?.[index]
                                    label: spec?.label ?? ""
                                    key: spec?.key ?? ""
                                    from: spec?.low ?? 0
                                    to: spec?.high ?? 100
                                    value: panel.clip[key] ?? 0
                                    step: (to-from)/250
                                    animatable: true
                                }
                            }
                        }
                    }
                }
                Section {
                    title: "Stylize"
                    key: "stylize"
                    visible: panel.clip.visual === true
                    EffectRow { group: "stylize" }
                    MogaCombo {
                        objectName: "stylizePreset"
                        width: parent.width
                        model: panel.controller.stylizePresets
                        currentIndex: panel.controller.stylizePresets.indexOf(panel.clip.stylizePreset ?? "")
                        displayText: currentIndex < 0 ? "Preset" : currentText
                        onActivated: index => panel.controller.setStylizePreset(panel.controller.stylizePresets[index])
                    }
                    MogaCombo {
                        width: parent.width
                        model: ["No mirror","Left to right","Top to bottom"]
                        currentIndex: ["none","left","top"].indexOf(panel.clip.stylize?.mirror ?? "none")
                        onActivated: index => panel.controller.setClipValue("stylize.mirror",index)
                    }
                    Repeater {
                        model: ["Vignette","Grain","Aberration","Pixelate","Glitch"]
                        delegate: Property {
                            required property string modelData
                            label: modelData
                            key: "stylize."+modelData.toLowerCase()
                            value: panel.clip[key] ?? 0
                            from: 0; to: 100; step: 0.5; animatable: true
                        }
                    }
                }
                Section {
                    title: "Color"
                    key: "grade"
                    visible: panel.clip.footage === true
                    EffectRow { group: "grade" }
                    MogaButton {
                        id: matchColorButton
                        objectName: "matchColorButton"
                        text: "AI Color Match…"
                        onClicked: matchColorMenu.open()
                        Menu {
                            id: matchColorMenu
                            property var references: []
                            property var clipIds: []
                            property string contextToken: ""
                            onAboutToShow: {
                                const clips = []
                                clipIds = panel.controller.selection
                                contextToken = panel.controller.documentContext()
                                for (const row of panel.controller.rows)
                                    for (const clip of row.clips)
                                        if ((clip.kind === "video" || clip.kind === "image") && clip.assetId
                                            && clipIds.indexOf(clip.id) < 0)
                                            clips.push(clip)
                                references = clips.sort((a, b) => a.start - b.start).slice(0, 40)
                            }
                            Instantiator {
                                model: matchColorMenu.references
                                delegate: MenuItem {
                                    required property var modelData
                                    text: modelData.name + "  ·  " + modelData.start.toFixed(1) + "s"
                                    onTriggered: {
                                        if (matchColorMenu.contextToken !== panel.controller.documentContext()) {
                                            panel.controller.notify("Project or composition changed. Choose the reference again.")
                                            return
                                        }
                                        panel.controller.matchColor(matchColorMenu.clipIds, modelData.id, "")
                                    }
                                }
                                onObjectAdded: (index, object) => matchColorMenu.insertItem(index, object)
                                onObjectRemoved: (index, object) => matchColorMenu.removeItem(object)
                            }
                            MenuSeparator { visible: matchColorMenu.references.length > 0 }
                            MenuItem {
                                text: "Picture…"
                                onTriggered: {
                                    matchPicturePicker.clipIds = matchColorMenu.clipIds
                                    matchPicturePicker.contextToken = matchColorMenu.contextToken
                                    matchPicturePicker.open()
                                }
                            }
                        }
                    }
                    MogaCombo {
                        width: parent.width
                        readonly property string look: panel.clip.grade?.look ?? ""
                        model: ["No look"].concat(panel.controller.colorLooks)
                        currentIndex: look === "" ? 0 : model.indexOf(look)
                        displayText: currentIndex < 0 ? look.split("/").pop() : currentText
                        onActivated: index => panel.controller.setLook(index === 0 ? "" : model[index])
                    }
                    MogaButton { text: "Load 3D LUT…"; onClicked: cubePicker.open() }
                    Property {
                        label: "Intensity"; key: "grade.lookIntensity"
                        value: panel.clip.grade?.lookIntensity ?? 1
                        from: 0; to: 1; factor: 100; step: 0.005; suffix: " %"
                    }
                    Property {
                        label: "Exposure"; key: "exposure"
                        value: panel.clip["exposure"] ?? 0; from: -2; to: 2; step: 0.01; factor: 1; animatable: true
                    }
                    Property {
                        label: "Contrast"; key: "contrast"
                        value: panel.clip["contrast"] ?? 0; from: -1; to: 1; step: 0.01; factor: 50; animatable: true
                    }
                    Property {
                        label: "Saturation"; key: "saturation"
                        value: panel.clip["saturation"] ?? 0; from: -1; to: 1; step: 0.01; factor: 100; animatable: true
                    }
                    Property {
                        label: "Temp"; key: "color.temp"
                        value: panel.clip["color.temp"] ?? 0; from: -50; to: 50; step: 0.5; factor: 1; animatable: true
                    }
                    Property {
                        label: "Tint"; key: "color.tint"
                        value: panel.clip["color.tint"] ?? 0; from: -50; to: 50; step: 0.5; factor: 1; animatable: true
                    }
                    Row {
                        width: parent.width
                        topPadding: 6
                        Repeater {
                            model: ["Shadows", "Midtones", "Highlights"]
                            delegate: ColorWheel {
                                required property string modelData
                                width: parent.width / 3
                                title: modelData
                                tone: modelData.toLowerCase()
                            }
                        }
                    }
                }
                Section {
                    title: "Hue / Saturation"
                    key: "hueSaturation"
                    visible: panel.clip.footage === true
                    EffectRow { group: "hueSaturation" }
                    MogaCombo {
                        id: hueRange
                        width: parent.width
                        model: ["Master","Reds","Yellows","Greens","Cyans","Blues","Magentas"]
                        readonly property string rangeName: currentText.toLowerCase()
                    }
                    Property {
                        label: "Hue"; key: "hueSaturation.shifts." + hueRange.rangeName + ".hue"
                        value: panel.clip.hueSaturation?.shifts?.[hueRange.rangeName]?.hue ?? 0; from: -180; to: 180; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        label: "Saturation"; key: "hueSaturation.shifts." + hueRange.rangeName + ".saturation"
                        value: panel.clip.hueSaturation?.shifts?.[hueRange.rangeName]?.saturation ?? 0; from: -100; to: 100; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        label: "Lightness"; key: "hueSaturation.shifts." + hueRange.rangeName + ".lightness"
                        value: panel.clip.hueSaturation?.shifts?.[hueRange.rangeName]?.lightness ?? 0; from: -100; to: 100; step: 0.5; factor: 1; animatable: false
                    }

                }
                Section {
                    title: "Levels"
                    key: "levels"
                    visible: panel.clip.footage === true
                    EffectRow { group: "levels" }
                    LevelsHistogram { controller: panel.controller; selected: panel.clip }

                    Property {
                        label: "Black"; key: "levels.black"
                        value: panel.clip.levels?.black ?? 0; from: 0; to: 254; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        // Where the middle line is, on Black and White's own scale (as the Mac shows it).
                        label: "Midtones"; key: "levels.mid"
                        value: panel.clip.levelsMid ?? 127.5; from: 0; to: 255; step: 0.5; factor: 1; decimals: 0; animatable: false
                    }
                    Property {
                        label: "White"; key: "levels.white"
                        value: panel.clip.levels?.white ?? 255; from: 1; to: 255; step: 0.5; factor: 1; animatable: false
                    }
                }
                Section {
                    title: "Chroma Key"
                    key: "greenScreen"
                    visible: panel.clip.footage === true
                    EffectRow { group: "greenScreen" }
                    MogaButton {
                        text: "Blue screen" + (panel.clip.greenScreen?.blue ? " On" : " Off")
                        onClicked: panel.controller.setClipValue("greenScreen.blue", panel.clip.greenScreen?.blue ? 0 : 1)
                    }
                    Property {
                        label: "Threshold"; key: "greenScreen.threshold"
                        value: panel.clip.greenScreen?.threshold ?? 40; from: 0; to: 100; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        label: "Feather"; key: "greenScreen.feather"
                        value: panel.clip.greenScreen?.feather ?? 10; from: 0; to: 100; step: 0.5; factor: 1; animatable: false
                    }
                }
                Section {
                    title: "Mask"
                    key: "mask"
                    visible: panel.clip.visual === true
                    EffectRow { group: "mask" }
                    MogaButton {
                        text: "Invert" + (panel.clip.mask?.keepOutside ? " On" : " Off")
                        onClicked: panel.controller.setClipValue("mask.keepOutside", panel.clip.mask?.keepOutside ? 0 : 1)
                    }
                    Property {
                        label: "Center X"; key: "mask.x"
                        value: panel.clip.mask?.x ?? 0.5; from: -1; to: 2; step: 0.002; factor: 100; animatable: false
                    }
                    Property {
                        label: "Center Y"; key: "mask.y"
                        value: panel.clip.mask?.y ?? 0.5; from: -1; to: 2; step: 0.002; factor: 100; animatable: false
                    }
                    Property {
                        label: "Width"; key: "mask.width"
                        value: panel.clip.mask?.width ?? 0.6; from: 0.001; to: 4; step: 0.002; factor: 100; animatable: false
                    }
                    Property {
                        label: "Height"; key: "mask.height"
                        value: panel.clip.mask?.height ?? 0.6; from: 0.001; to: 4; step: 0.002; factor: 100; animatable: false
                    }
                    Property {
                        label: "Rotation"; key: "mask.rotation"
                        value: panel.clip.mask?.rotation ?? 0; from: -720; to: 720; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        label: "Feather"; key: "mask.feather"
                        value: panel.clip.mask?.feather ?? 0; from: 0; to: 300; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        label: "Roundness"; key: "mask.corners"
                        value: panel.clip.mask?.corners ?? 0; from: 0; to: 100; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        label: "Shadow"; key: "mask.shadow"
                        value: panel.clip.mask?.shadow ?? 0; from: 0; to: 100; step: 0.5; factor: 1; animatable: false
                    }
                }
                Section {
                    title: "Drop Shadow"
                    key: "dropShadow"
                    visible: panel.clip.visual === true
                    EffectRow { group: "dropShadow" }

                    Property {
                        label: "Opacity"; key: "dropShadow.opacity"
                        value: panel.clip.dropShadow?.opacity ?? 0.6; from: 0; to: 1; step: 0.005; factor: 100; animatable: false
                    }
                    Property {
                        label: "Blur"; key: "dropShadow.blur"
                        value: panel.clip.dropShadow?.blur ?? 14; from: 0; to: 300; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        label: "Distance"; key: "dropShadow.distance"
                        value: panel.clip.dropShadow?.distance ?? 5; from: -500; to: 500; step: 0.5; factor: 1; animatable: false
                    }
                    Property {
                        label: "Red"; key: "dropShadow.color.r"
                        value: panel.clip.dropShadow?.color?.r ?? 0; from: 0; to: 1; step: 0.005; factor: 255; animatable: false
                    }
                    Property {
                        label: "Green"; key: "dropShadow.color.g"
                        value: panel.clip.dropShadow?.color?.g ?? 0; from: 0; to: 1; step: 0.005; factor: 255; animatable: false
                    }
                    Property {
                        label: "Blue"; key: "dropShadow.color.b"
                        value: panel.clip.dropShadow?.color?.b ?? 0; from: 0; to: 1; step: 0.005; factor: 255; animatable: false
                    }
                }
                Section {
                    title: "Transitions"
                    visible: panel.clip.visual === true
                    MogaCombo {
                        id: transitions
                        readonly property var kinds: [""].concat(Theme.transitionKinds)
                        width: parent.width
                        model: ["None"].concat(Theme.transitionNames)
                        currentIndex: kinds.indexOf(panel.clip.transitionKind ?? "")
                        displayText: currentIndex < 0 ? panel.clip.transitionKind ?? "" : currentText
                        onActivated: index => panel.controller.setTransitionKind(kinds[index])
                    }
                    Item {
                        width: parent.width
                        height: 26
                        visible: (panel.clip.transitionKind ?? "") !== ""
                        Label { text: "Length" }
                        ScrubValue {
                            objectName: "scrub_transition"
                            x: 84
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - x
                            value: panel.clip.transitionDuration ?? 0.5
                            step: 0.01
                            from: 0.05
                            to: 10
                            suffix: " s"
                            onStarted: panel.controller.beginEdit("Transition")
                            onMoved: next => panel.controller.setTransitionDuration(next)
                            onFinished: panel.controller.endEdit()
                        }
                    }
                }

                Section {
                    title: "Fade"
                    Repeater {
                        model: ["fadeInCurve","fadeOutCurve"]
                        delegate: MogaCombo {
                            required property string modelData
                            readonly property var names: ["linear","easeIn","easeOut","smooth"]
                            width: parent.width
                            model: ["Linear","Ease In","Ease Out","Smooth"]
                            currentIndex: Math.max(0,names.indexOf(panel.clip[modelData] ?? "linear"))
                            displayText: (modelData === "fadeInCurve" ? "In   ·   " : "Out   ·   ") + currentText
                            onActivated: index => panel.controller.setClipValue(modelData,index)
                        }
                    }
                    Property {
                        label: "Fade In"; key: "fadeIn"; value: panel.clip.fadeIn ?? 0
                        step: 0.02; from: 0; to: 3600; suffix: " s"
                    }
                    Property {
                        label: "Fade Out"; key: "fadeOut"; value: panel.clip.fadeOut ?? 0
                        step: 0.02; from: 0; to: 3600; suffix: " s"
                    }
                }
            }
        }
    }

    FileDialog {
        id: cubePicker
        title: "Load 3D LUT"
        nameFilters: ["3D LUT (*.cube)"]
        onAccepted: panel.controller.loadCube(selectedFile)
        onVisibleChanged: if (!visible) panel.editingDone()
    }
    FileDialog {
        id: matchPicturePicker
        property var clipIds: []
        property string contextToken: ""
        title: "Choose a Color Match Reference"
        fileMode: FileDialog.OpenFile
        nameFilters: ["Pictures (*.png *.jpg *.jpeg *.webp *.bmp *.tif *.tiff)", "All files (*)"]
        onAccepted: {
            if (contextToken !== panel.controller.documentContext()) {
                panel.controller.notify("Project or composition changed. Choose the reference again.")
                return
            }
            panel.controller.matchColor(clipIds, "", selectedFile)
        }
    }
    ColorDialog {
        id: picker
        property string target: "solid"
        title: "Color"
        onAccepted: {
            if (target === "solid") panel.controller.setSolidColor(selectedColor)
            else if (target === "shapeOutline") panel.controller.setShape("outlineColor", selectedColor)
            else if (target === "particleEnd") panel.controller.setParticles("endColor", selectedColor)
            else panel.controller.setTextStyle(target, selectedColor)
        }
    }
}
