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
    // Guides and viewer options, kept in the preferences like the Mac's UserDefaults ("viewer.*").
    readonly property bool safeMargins: viewerFlag("safeMargins", false)
    readonly property bool socialSafe: viewerFlag("socialSafe", false)
    readonly property bool thirdsGrid: viewerFlag("thirdsGrid", false)
    readonly property bool crosshair: viewerFlag("crosshair", false)
    readonly property bool transparencyGrid: viewerFlag("transparencyGrid", false)
    readonly property bool layerControls: viewerFlag("layerControls", true)
    // The viewer's 3D inspection camera (preview only): active | orbit | front | top | left | right.
    readonly property string view3D: controller.view3D
    readonly property bool inspecting3D: view3D !== "active"
    readonly property bool guidesActive: safeMargins || socialSafe || thirdsGrid || crosshair
    property bool penTool: false // Pen Tool (G): PenOverlay draws Bézier masks on the picture
    signal penToolToggled
    // 0 fits the viewer; otherwise the fraction of the composition's pixels shown (1 = 100 %).
    property real viewZoom: 0
    property real panX: 0
    property real panY: 0
    function viewerFlag(key, fallback) {
        return (controller.prefsRevision, controller.pref("viewer." + key, fallback) === true)
    }
    function setViewerFlag(key, on) {
        controller.setPref("viewer." + key, on)
    }
    function toggleViewerFlag(key) {
        setViewerFlag(key, !viewerFlag(key, key === "layerControls"))
    }
    function hideGuides() {
        for (const key of ["safeMargins", "socialSafe", "thirdsGrid", "crosshair"])
            setViewerFlag(key, false)
    }
    function setZoom(factor) {
        if (factor === 0)
            panX = panY = 0
        viewZoom = factor
    }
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
    // Typed times are read as the Mac does (Timecode.parse): "1:02:03" counts from the right, digits in pairs,
    // and with Show time as "0:05.50" also minutes and seconds.
    function seekTimecode(typed) {
        const seconds = controller.parseTime(typed)
        if (seconds >= 0)
            controller.playhead = seconds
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
            objectName: "previewStage"
            anchors.fill: parent
            anchors.margins: 16
            anchors.bottomMargin: transport.height + 16
            clip: true

            // Wheel pans, Ctrl+wheel zooms about the pointer, a middle-button drag pans.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.MiddleButton
                property point last
                onPressed: mouse => last = Qt.point(mouse.x, mouse.y)
                onPositionChanged: mouse => {
                    panel.panX += mouse.x - last.x
                    panel.panY += mouse.y - last.y
                    last = Qt.point(mouse.x, mouse.y)
                }
                onWheel: wheel => {
                    if (wheel.modifiers & Qt.ControlModifier) {
                        const base = panel.viewZoom > 0 ? panel.viewZoom : picture.width / Math.max(1, panel.comp.width)
                        panel.setZoom(Math.max(0.05, Math.min(8, base * (wheel.angleDelta.y > 0 ? 1.1 : 1 / 1.1))))
                    } else if (panel.viewZoom > 0) {
                        panel.panY += wheel.angleDelta.y / 2
                        panel.panX += wheel.angleDelta.x / 2
                    }
                }
            }

            Rectangle {
                id: picture
                objectName: "picture"
                readonly property real aspect: panel.comp.width / Math.max(1, panel.comp.height)
                readonly property real fitWidth: Math.max(0, Math.min(stage.width, stage.height * aspect))
                width: panel.viewZoom > 0 ? panel.comp.width * panel.viewZoom : fitWidth
                height: width / aspect
                x: (stage.width - width) / 2 + (panel.viewZoom > 0 ? panel.panX : 0)
                y: (stage.height - height) / 2 + (panel.viewZoom > 0 ? panel.panY : 0)
                color: panel.transparencyGrid ? "transparent" : "black"

                VideoView {
                    objectName: "videoView"
                    anchors.fill: parent
                    frame: panel.controller.frame
                    checker: panel.transparencyGrid
                }
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -1
                    color: "transparent"
                    border.color: Qt.alpha(Theme.text, 0.05)
                }
                SafeMarginsOverlay {
                    objectName: "guides"
                    anchors.fill: parent
                    visible: panel.guidesActive
                    safeMargins: panel.safeMargins
                    socialSafe: panel.socialSafe
                    thirds: panel.thirdsGrid
                    crosshair: panel.crosshair
                }
                ViewerLayerControls {
                    objectName: "layerControls"
                    anchors.fill: parent
                    visible: !panel.inspecting3D && panel.layerControls && !panel.penTool && panel.controller.maskTool === "" && panel.comp.duration > 0
                    controller: panel.controller
                    onInteracted: panel.editingDone()
                }
                // The Pen's path, points and handles; with the Pen off it still shows the picked clip's masks.
                PenOverlay {
                    objectName: "penOverlay"
                    anchors.fill: parent
                    visible: !panel.inspecting3D && (panel.penTool || panel.layerControls)
                    controller: panel.controller
                    onInteracted: panel.editingDone()
                }
                // Rectangle / ellipse masks: drawn by dragging with the shape tool, then resized and moved by handles.
                MaskBoxOverlay {
                    objectName: "maskOverlay"
                    anchors.fill: parent
                    visible: !panel.inspecting3D && panel.penTool === false && (panel.layerControls || panel.controller.maskTool !== "")
                    controller: panel.controller
                    onInteracted: panel.editingDone()
                }
                ViewerGizmo {
                    objectName: "gizmo"
                    anchors.fill: parent
                    visible: !panel.inspecting3D && panel.layerControls && !panel.penTool && panel.controller.maskTool === "" && panel.comp.duration > 0
                    controller: panel.controller
                    onInteracted: panel.editingDone()
                }
                // The inspection camera's gestures (Mac Viewport3DState.orbit/pan/dolly): only while a 3D
                // inspection view is on. Drag orbits, Shift+drag (or middle/right button) pans, the wheel dollies.
                MouseArea {
                    objectName: "inspect3D"
                    anchors.fill: parent
                    enabled: panel.inspecting3D
                    visible: enabled
                    acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                    property point last
                    onPressed: mouse => last = Qt.point(mouse.x, mouse.y)
                    onPositionChanged: mouse => {
                        if (!pressed)
                            return
                        const dx = mouse.x - last.x, dy = mouse.y - last.y
                        last = Qt.point(mouse.x, mouse.y)
                        if ((mouse.buttons & Qt.LeftButton && (mouse.modifiers & Qt.ShiftModifier))
                                || (mouse.buttons & (Qt.MiddleButton | Qt.RightButton)))
                            panel.controller.pan3D(dx, dy)
                        else
                            panel.controller.orbit3D(dx, dy)
                    }
                    onWheel: wheel => panel.controller.dolly3D(wheel.angleDelta.y / 12)
                }
            }

            // The inspection camera's HUD (Mac PreviewView): the view's name, how to move it, and a
            // way back to the active camera. Preview only.
            Rectangle {
                objectName: "view3dHud"
                visible: panel.inspecting3D
                x: 8
                y: 8
                width: hudRow.implicitWidth + 16
                height: 26
                radius: 6
                color: Qt.darker(Theme.panel, 1.05)
                border.color: Theme.stroke
                Row {
                    id: hudRow
                    anchors.centerIn: parent
                    spacing: 8
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: panel.view3D === "orbit" ? "Custom View (Orbit)" : panel.view3D.charAt(0).toUpperCase() + panel.view3D.slice(1)
                        color: Theme.accent
                        font.pixelSize: 11
                        font.bold: true
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "drag: orbit · Shift+drag: pan · wheel: dolly"
                        color: Theme.dim
                        font.pixelSize: 10
                    }
                    MogaButton {
                        objectName: "view3dActiveButton"
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Active Cam"
                        onClicked: panel.controller.setView3D("active")
                    }
                }
            }

            Column {
                anchors.centerIn: parent
                visible: panel.comp.duration <= 0
                spacing: 8
                Canvas {
                    anchors.horizontalCenter: parent.horizontalCenter
                    visible: stage.height >= 105
                    width: 44
                    height: 36
                    onPaint: {
                        const g = getContext("2d")
                        g.reset()
                        g.strokeStyle = Theme.primary
                        g.fillStyle = Theme.primary
                        g.lineWidth = 2
                        g.strokeRect(5, 2, 34, 32)
                        for (let i = 0; i < 4; ++i) {
                            g.fillRect(8, 6 + i * 7, 3, 3)
                            g.fillRect(33, 6 + i * 7, 3, 3)
                        }
                        g.fillRect(15, 14, 14, 1.5)
                        g.fillRect(15, 20, 14, 1.5)
                    }
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    visible: stage.height >= 76
                    text: "Start with your media"
                    color: Theme.text
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    visible: stage.height >= 150
                    width: Math.min(260, Math.max(0, stage.width - 16))
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    text: "Import video, audio, images, or 3D models to begin editing."
                    color: Theme.faint
                    font.pixelSize: 12
                }
                MogaButton {
                    objectName: "viewerImport"
                    anchors.horizontalCenter: parent.horizontalCenter
                    visible: stage.height >= implicitHeight
                    primary: true
                    implicitHeight: 30
                    text: "Import media"
                    onClicked: panel.importRequested()
                }
            }
        }

        Rectangle {
            id: transport
            // Narrow docks put the buttons above the timecode and the options.
            readonly property bool wide: width >= 1000
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: width < 310 ? 64 : 76
            color: Theme.transport

            Rectangle {
                width: parent.width
                height: 1
                color: Theme.hairline
            }

            Column {
                objectName: "viewerTimeControls"
                x: 14
                y: transport.wide ? (transport.height - height) / 2 : transport.height - height - 2
                spacing: 0
                Item {
                    width: Math.max(timecode.implicitWidth, typing.visible ? (transport.width < 320 ? 104 : 130) : 0)
                    height: timecode.implicitHeight
                    Text {
                        id: timecode
                        visible: !typing.visible
                        text: panel.controller.playheadTimecode
                        color: Theme.text
                        font.weight: Font.Medium
                        font.pixelSize: transport.wide ? 24 : 13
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
                    text: "/ " + (panel.controller.timeStyle, panel.controller.timecode(panel.comp.duration))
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
                    implicitWidth: transport.width < 310 ? 36 : 46
                    implicitHeight: implicitWidth
                    padding: 0
                    onClicked: panel.controller.togglePlay()
                    contentItem: Item {
                        TransportIcon {
                            anchors.centerIn: parent
                            width: 18
                            height: 18
                            name: panel.controller.playing ? "pause" : "play"
                            tint: Theme.bg
                        }
                    }
                    background: Rectangle {
                        radius: width / 2
                        color: play.down ? Qt.darker(Theme.text, 1.25) : Theme.text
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
                objectName: "viewerOptions"
                anchors.right: parent.right
                anchors.rightMargin: 10
                y: transport.wide ? (transport.height - height) / 2 : transport.height - height - 4
                spacing: 6
                Row {
                    visible: transport.width >= 310
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2
                    Repeater {
                        model: 2
                        delegate: LevelMeter {
                            required property int index
                            objectName: "outputMeter" + index
                            controller: panel.controller
                            side: index
                            width: 4
                            height: transport.wide ? 44 : 22
                        }
                    }
                }
                // The 3D inspection view of the viewer (Mac PreviewView's 3D Viewport Camera View menu).
                // Hidden on the compact transport so it never collides with the timecode.
                MogaButton {
                    id: view3dButton
                    objectName: "view3dButton"
                    visible: transport.width >= 320
                    anchors.verticalCenter: parent.verticalCenter
                    text: "3D"
                    checkable: true
                    checked: panel.inspecting3D
                    onClicked: view3dMenu.popup(0, -view3dMenu.implicitHeight - 4)
                    MogaMenu {
                        id: view3dMenu
                        MogaMenuItem { text: "Active Cam"; checkable: true; checked: panel.view3D === "active"; onTriggered: panel.controller.setView3D("active") }
                        MogaMenuItem { text: "3D Orbit"; checkable: true; checked: panel.view3D === "orbit"; onTriggered: panel.controller.setView3D("orbit") }
                        MogaMenuItem { text: "Front"; checkable: true; checked: panel.view3D === "front"; onTriggered: panel.controller.setView3D("front") }
                        MogaMenuItem { text: "Top"; checkable: true; checked: panel.view3D === "top"; onTriggered: panel.controller.setView3D("top") }
                        MogaMenuItem { text: "Left"; checkable: true; checked: panel.view3D === "left"; onTriggered: panel.controller.setView3D("left") }
                        MogaMenuItem { text: "Right"; checkable: true; checked: panel.view3D === "right"; onTriggered: panel.controller.setView3D("right") }
                        MogaSeparator {}
                        MogaMenuItem { text: "Reset Orbit"; onTriggered: panel.controller.resetOrbit3D() }
                    }
                }
                IconButton {
                    id: guidesButton
                    visible: transport.width >= 245
                    objectName: "guidesButton"
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "guides"
                    tip: "Safe Margins & Guides (')"
                    checked: panel.guidesActive
                    onClicked: guideMenu.popup(0, -guideMenu.implicitHeight - 4)
                    MogaMenu {
                        id: guideMenu
                        MogaMenuItem {
                            text: "Title & Action Safe (90% / 80%)"
                            keys: "'"
                            checkable: true
                            checked: panel.safeMargins
                            onTriggered: { panel.setViewerFlag("safeMargins", checked); checked = Qt.binding(() => panel.safeMargins) }
                        }
                        MogaMenuItem {
                            text: "Social Safe (Reels / TikTok / Shorts)"
                            checkable: true
                            checked: panel.socialSafe
                            onTriggered: { panel.setViewerFlag("socialSafe", checked); checked = Qt.binding(() => panel.socialSafe) }
                        }
                        MogaMenuItem {
                            text: "Rule of Thirds (3×3)"
                            checkable: true
                            checked: panel.thirdsGrid
                            onTriggered: { panel.setViewerFlag("thirdsGrid", checked); checked = Qt.binding(() => panel.thirdsGrid) }
                        }
                        MogaMenuItem {
                            text: "Center Crosshair"
                            checkable: true
                            checked: panel.crosshair
                            onTriggered: { panel.setViewerFlag("crosshair", checked); checked = Qt.binding(() => panel.crosshair) }
                        }
                        MogaSeparator {}
                        MogaMenuItem { text: "Hide All Guides"; enabled: panel.guidesActive; onTriggered: panel.hideGuides() }
                    }
                }
                IconButton {
                    objectName: "checkerButton"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "checker"
                    tip: panel.transparencyGrid ? "Hide Transparency Grid (Black Background)" : "Show Transparency Grid (Alpha Canvas)"
                    checked: panel.transparencyGrid
                    onClicked: panel.toggleViewerFlag("transparencyGrid")
                }
                IconButton {
                    objectName: "layerControlsButton"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "bbox"
                    tip: panel.layerControls ? "Hide Layer Bounding Box & Controls" : "Show Layer Bounding Box & Controls"
                    checked: panel.layerControls
                    onClicked: panel.toggleViewerFlag("layerControls")
                }
                IconButton {
                    objectName: "penButton"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "pen"
                    tip: "Pen Tool (G)"
                    checked: panel.penTool
                    onClicked: panel.penToolToggled()
                }
                IconButton {
                    objectName: "maskRectButton"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "maskRect"
                    tip: "Rectangle Mask Tool: drag in the viewer to draw, then use the handles"
                    checked: panel.controller.maskTool === "rectangle"
                    onClicked: panel.controller.maskTool = panel.controller.maskTool === "rectangle" ? "" : "rectangle"
                }
                IconButton {
                    objectName: "maskEllipseButton"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "maskEllipse"
                    tip: "Ellipse Mask Tool: drag in the viewer to draw, then use the handles"
                    checked: panel.controller.maskTool === "ellipse"
                    onClicked: panel.controller.maskTool = panel.controller.maskTool === "ellipse" ? "" : "ellipse"
                }
                MogaCombo {
                    objectName: "viewerZoom"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    implicitWidth: 72
                    implicitHeight: 22
                    model: ["Fit", "25%", "50%", "100%", "200%"]
                    currentIndex: [0, 0.25, 0.5, 1, 2].indexOf(panel.viewZoom) < 0 ? 0 : [0, 0.25, 0.5, 1, 2].indexOf(panel.viewZoom)
                    onActivated: index => panel.setZoom([0, 0.25, 0.5, 1, 2][index])
                }
                MogaCombo {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.width >= 208
                    implicitWidth: transport.width >= 320 ? 92 : 64
                    implicitHeight: 22
                    objectName: "previewQuality"
                    model: ["Full", "Half", "Third", "Quarter"]
                    currentIndex: [1, 2, 3, 4].indexOf(panel.controller.previewDivisor)
                    onActivated: index => panel.controller.previewDivisor = [1, 2, 3, 4][index]
                }
                MogaButton {
                    objectName: "markIn"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    implicitHeight: 22
                    implicitWidth: 34
                    leftPadding: 4
                    rightPadding: 4
                    text: "In"
                    checkable: true
                    checked: panel.comp.hasIn
                    ToolTip.visible: hovered
                    ToolTip.text: "Set In at the playhead (I). Alt+I clears it."
                    onClicked: {
                        panel.controller.setRangePoint(true)
                        checked = Qt.binding(() => panel.comp.hasIn)
                    }
                }
                MogaButton {
                    objectName: "markOut"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide
                    implicitHeight: 22
                    implicitWidth: 38
                    leftPadding: 4
                    rightPadding: 4
                    text: "Out"
                    checkable: true
                    checked: panel.comp.hasOut
                    ToolTip.visible: hovered
                    ToolTip.text: "Set Out at the playhead (O). Alt+O clears it."
                    onClicked: {
                        panel.controller.setRangePoint(false)
                        checked = Qt.binding(() => panel.comp.hasOut)
                    }
                }
                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: transport.wide && (panel.comp.hasIn || panel.comp.hasOut)
                    implicitWidth: 22
                    implicitHeight: 22
                    glyph: "clear"
                    tip: "Clear In and Out (Shift+X)"
                    onClicked: panel.controller.clearRange()
                }
                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: 24
                    implicitHeight: 22
                    glyph: "loop"
                    visible: transport.width >= 245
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

        // The disk cannot feed this edit at full speed: offer 640-pixel proxies (PreviewLoad.swift).
        Rectangle {
            id: shortfall
            objectName: "shortfallBanner"
            readonly property var info: panel.controller.shortfall
            visible: info.slow === true || panel.controller.proxiesBusy
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.margins: 8
            width: Math.min(parent.width - 16, bannerRow.implicitWidth + 20)
            height: 30
            radius: 7
            color: "#E6241A0A"
            border.color: Theme.yellow
            Row {
                id: bannerRow
                anchors.verticalCenter: parent.verticalCenter
                x: 10
                spacing: 8
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    color: Theme.yellow
                    font.pixelSize: 11
                    textFormat: Text.PlainText
                    text: panel.controller.proxiesBusy
                          ? "Making proxies… " + Math.round(panel.controller.proxyProgress * 100) + "%"
                          : "Playback can't keep up with this disk (" + Number(shortfall.info.required).toFixed(1)
                            + " of " + Number(shortfall.info.available).toFixed(shortfall.info.available < 1 ? 2 : 1) + " MB/s on " + shortfall.info.volume + ")"
                }
                MogaButton {
                    anchors.verticalCenter: parent.verticalCenter
                    implicitHeight: 22
                    text: panel.controller.proxiesBusy ? "Cancel" : "Make Proxies"
                    onClicked: panel.controller.proxiesBusy ? panel.controller.cancelProxies()
                                                            : panel.controller.makeProxies([])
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
