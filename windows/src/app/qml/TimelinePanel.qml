import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Rectangle {
    id: timeline
    objectName: "timeline"
    required property var controller

    readonly property int headerWidth: 456
    // Skimming (K): hovering over the lanes moves the playhead while nothing plays.
    property bool skimming: controller.pref("timeline.skimming", false) === true
    function toggleSkimming() {
        skimming = !skimming
        controller.setPref("timeline.skimming", skimming)
    }
    // Sticky Edges (Shift+R): a trimmed edge carries what touches the clip's end (ProjectController::drag).
    // Filmstrips: frames along video clips.
    // Audio Scrubbing (Shift+S): hear the mix while the playhead is dragged, stepped or skimmed.
    readonly property bool audioScrub: (controller.prefsRevision, controller.pref("timeline.audioScrub", false) === true)
    function toggleAudioScrub() { controller.setPref("timeline.audioScrub", !audioScrub) }
    readonly property bool sticky: (controller.prefsRevision, controller.pref("timeline.sticky", false) === true)
    readonly property bool filmstrips: (controller.prefsRevision, controller.pref("timeline.filmstrips", true) === true)
    function toggleSticky() { controller.setPref("timeline.sticky", !sticky) }
    function toggleFilmstrips() { controller.setPref("timeline.filmstrips", !filmstrips) }
    // The marquee being drawn (lane coordinates), and the value shown by the pointer while dragging.
    property var marquee: null
    property string effectTarget // the clip a dragged panel item would land on
    // Where a library item dragged over the timeline would land (Mac TimelineCanvas's drop ghosts):
    // { row, start, duration } or null.
    property var dropOutline: null
    property var bubble: null
    // The Mac's gain line: 0 dB at 0.3 of the clip's height, +12 at 0.1, -60 at 0.92.
    function gainNorm(db) { return db >= 0 ? 0.3 - db / 12 * 0.2 : 0.3 - db / 60 * 0.62 }
    function gainFromNorm(norm) {
        const n = Math.max(0.1, Math.min(0.92, norm))
        const db = Math.round((n <= 0.3 ? (0.3 - n) / 0.2 * 12 : -(n - 0.3) / 0.62 * 60) * 10) / 10
        return db <= -59.5 ? -60 : db
    }
    // Where the fade dot of a clip sits, from the clip's left edge: at the end of the ramp, kept inside.
    function fadeHandleX(clip, width, fadeIn) {
        const raw = fadeIn ? clip.fadeIn * pps : width - clip.fadeOut * pps
        return Math.max(6, Math.min(width - 6, raw))
    }
    // Pen Tool (G): lit here and in the viewer; the window owns the state.
    property bool penActive: false
    signal penToggled
    readonly property int rowHeight: 40
    readonly property int toolbarY: 30
    readonly property int toolbarHeight: 44 // the Mac's toolbar (TimelinePanel.swift)
    readonly property int rulerY: toolbarY + toolbarHeight
    // The caption track sits above the video tracks, when there is one.
    readonly property int captionLaneHeight: controller.captionTrack.size !== undefined ? 22 : 0
    readonly property int lanesY: rulerY + 24 + captionLaneHeight
    // "select" or "cut": clicking a clip with the cut tool splits it there.
    property string tool: "select"
    // Times of the keyframe being dragged, in seconds into its clip.
    property var keyDrag: null
    readonly property var limits: controller.composition
    readonly property real duration: controller.composition.duration
    readonly property real laneWidth: Math.max(1, width - headerWidth - 2)
    // Until someone zooms or drags, the whole composition fits (at least ten seconds).
    readonly property real fitPps: laneWidth / Math.max(10, duration * 1.08)
    property real zoom: 0
    readonly property real pps: zoom > 0 ? zoom : fitPps
    readonly property real contentWidth: Math.max(laneWidth, (duration + Math.max(5, laneWidth / pps / 3)) * pps)
    property real scrollX: 0
    property real scrollY: 0
    readonly property real maxScrollX: zoom > 0 ? Math.max(0, contentWidth - laneWidth) : 0
    readonly property int addRowHeight: 28 // the "+ Video" and "+ Audio" rows below the tracks
    readonly property real maxScrollY: Math.max(0, rowTop(controller.rows.length) + 2 * addRowHeight - lanes.height)
    readonly property real tickStep: {
        const steps = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600, 7200, 36000]
        for (const s of steps)
            if (s * pps >= 80)
                return s
        return 36000
    }
    signal interacted
    signal renameRequested(string compId, string name)

    color: Theme.panel
    border.color: Theme.line
    radius: 4
    clip: true

    onMaxScrollXChanged: scrollX = Math.min(scrollX, maxScrollX)
    onMaxScrollYChanged: scrollY = Math.min(scrollY, maxScrollY)

    function fit() {
        zoom = 0
        scrollX = 0
    }
    // The Mac's marker colours (Marker.Tint).
    readonly property var tintColors: ({ white: "#EDEDEA", yellow: "#F2B33D", green: "#6CC08B", blue: "#5B9BF0", purple: "#B07CF0", red: "#F0503C" })
    // Opens the marker panel on a marker (Mark > Marker List: the one nearest the playhead).
    function openMarkerPanel(id) {
        const all = controller.markers
        if (all.length === 0) {
            controller.notify("There are no markers yet. Press M to add one at the playhead.")
            return
        }
        let pick = all.find(m => m.id === id)
        if (!pick) {
            pick = all[0]
            for (const m of all)
                if (Math.abs(m.time - controller.playhead) < Math.abs(pick.time - controller.playhead))
                    pick = m
        }
        markerPanel.markerId = pick.id
        markerPanel.x = Math.max(4, Math.min(width - markerPanel.width - 4,
                                             headerWidth + pick.time * pps - scrollX - markerPanel.width / 2))
        markerPanel.y = rulerY + 26
        markerPanel.open()
    }
    // Keeps the time under `anchorX` where it is.
    function zoomBy(factor, anchorX) {
        const time = (anchorX + scrollX) / pps
        zoom = Math.max(fitPps / 4, Math.min(600, pps * factor))
        scrollX = Math.max(0, Math.min(Math.max(0, contentWidth - laneWidth), time * pps - anchorX))
    }
    function timeAt(sceneX, sceneY) {
        return Math.max(0, (lanes.mapFromItem(null, sceneX, sceneY).x + scrollX) / pps)
    }
    // Each track row is rowHeight plus its revealed property rows; tops[i] is where row i starts.
    readonly property int propHeight: 24
    readonly property var tops: {
        const list = [0]
        for (const row of controller.rows)
            list.push(list[list.length - 1] + rowHeight + (row.props ?? []).length * propHeight)
        return list
    }
    readonly property var propList: {
        const list = []
        controller.rows.forEach((row, i) => (row.props ?? []).forEach((p, k) =>
            list.push({ row: i, slot: k, track: row.id, key: p.key, label: p.label, unit: p.unit, factor: p.factor,
                        step: p.step, from: p.from, to: p.to, keys: p.keys })))
        return list
    }
    function rowTop(i) { return tops[Math.min(i, tops.length - 1)] ?? 0 }
    function propTop(p) { return rowTop(p.row) + rowHeight + p.slot * propHeight - scrollY }
    function rowAt(y) {
        const at = y + scrollY
        if (at < 0)
            return -1
        for (let i = 0; i + 1 < tops.length; ++i)
            if (at < tops[i + 1])
                return i
        return tops.length - 1
    }

    Connections {
        target: timeline.controller
        function onPlayheadChanged() {
            if (!timeline.controller.playing || timeline.maxScrollX <= 0)
                return
            const x = timeline.controller.playhead * timeline.pps - timeline.scrollX
            if (x < 0 || x > timeline.laneWidth - 20)
                timeline.scrollX = Math.max(0, Math.min(timeline.maxScrollX, timeline.controller.playhead * timeline.pps - 40))
        }
    }

    // Composition tabs
    ListView {
        x: 1
        y: 1
        id: compTabs
        width: Math.max(0, Math.min(contentWidth, parent.width - 2 - tabTail.width))
        height: 28
        orientation: ListView.Horizontal
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        keyNavigationEnabled: false
        model: timeline.controller.compositions

        delegate: Rectangle {
            id: tab
            required property var modelData
            readonly property bool current: modelData.id === timeline.controller.currentComposition
            width: tabText.implicitWidth + 28
            height: 28
            color: current ? Theme.raised : Theme.panel
            Text {
                id: tabText
                anchors.centerIn: parent
                text: tab.modelData.name
                textFormat: Text.PlainText
                color: tab.current ? Theme.text : Theme.faint
                font.pixelSize: 12
                font.bold: tab.current
            }
            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 2
                visible: tab.current
                color: Theme.accent
            }
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: mouse => {
                    timeline.interacted()
                    if (mouse.button === Qt.LeftButton)
                        timeline.controller.openComposition(tab.modelData.id)
                    else if (tab.modelData.id !== "")
                        tabMenu.popup()
                }
                onDoubleClicked: if (tab.modelData.id !== "")
                    timeline.renameRequested(tab.modelData.id, tab.modelData.name)
            }
            Menu {
                id: tabMenu
                MenuItem {
                    text: "Rename…"
                    onTriggered: timeline.renameRequested(tab.modelData.id, tab.modelData.name)
                }
                MenuItem {
                    text: "Delete Composition"
                    onTriggered: {
                        const controller = timeline.controller, id = tab.modelData.id
                        Qt.callLater(() => controller.deleteComposition(id))
                    }
                }
            }
        }
    }

    // After the tabs, as on the Mac: "+" (New Composition), "Back to Main Comp" inside a pre-comp, WxH · fps.
    Row {
        id: tabTail
        x: 1 + compTabs.width + 4
        y: 3
        height: 22
        spacing: 6
        Rectangle {
            width: 22
            height: 22
            radius: 5
            color: plusArea.containsMouse ? Theme.hover : Qt.rgba(Theme.field.r, Theme.field.g, Theme.field.b, 0.6)
            Text {
                anchors.centerIn: parent
                text: "+"
                color: Theme.dim
                font.pixelSize: 14
                font.bold: true
            }
            MouseArea {
                id: plusArea
                anchors.fill: parent
                hoverEnabled: true
                onClicked: {
                    timeline.interacted()
                    timeline.controller.createComposition()
                }
            }
            ToolTip.visible: plusArea.containsMouse
            ToolTip.text: "New Composition"
        }
        Rectangle {
            visible: timeline.controller.currentComposition !== ""
            width: backText.implicitWidth + 18
            height: 22
            radius: 11
            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, backArea.containsMouse ? 0.24 : 0.14)
            Text {
                id: backText
                anchors.centerIn: parent
                text: "↩ Back to Main Comp"
                color: Theme.accent
                font.pixelSize: 10
                font.bold: true
            }
            MouseArea {
                id: backArea
                anchors.fill: parent
                hoverEnabled: true
                onClicked: {
                    timeline.interacted()
                    timeline.controller.openComposition("")
                }
            }
            ToolTip.visible: backArea.containsMouse
            ToolTip.text: "Return to Main Composition"
        }
        Text {
            anchors.verticalCenter: undefined
            height: 22
            verticalAlignment: Text.AlignVCenter
            text: timeline.controller.composition.width + "×" + timeline.controller.composition.height + " · "
                  + Math.round(timeline.controller.composition.fps) + " fps"
            color: Theme.faint
            font.family: Theme.mono
            font.pixelSize: 10
        }
    }

    component ToolButton: MogaButton {
        id: tool
        property bool active: false
        property string tip
        property string glyph // an icon (TransportIcon) instead of the text
        implicitHeight: 24
        implicitWidth: glyph !== "" ? 30 : Math.max(implicitBackgroundWidth, implicitContentWidth + leftPadding + rightPadding)
        leftPadding: 7
        rightPadding: 7
        opacity: enabled ? 1 : 0.4
        ToolTip.visible: hovered && tip !== ""
        ToolTip.text: tip
        TransportIcon {
            visible: tool.glyph !== ""
            anchors.centerIn: parent
            name: tool.glyph
            tint: tool.active ? Theme.primary : Theme.text
        }
        // An active tool is a lilac tile; an active chip (Snap, Skim, ...) is the lime pill of the Mac.
        Rectangle {
            anchors.fill: parent
            radius: 6
            visible: tool.active
            color: tool.glyph !== "" ? Theme.primarySoft : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.22)
            border.color: tool.glyph !== "" ? Theme.primary : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.7)
        }
    }

    // Toolbar
    Row {
        id: leftTools
        objectName: "timelineEditTools"
        x: 8
        y: timeline.toolbarY + (timeline.toolbarHeight - height) / 2
        height: 24
        spacing: 4
        ToolButton {
            objectName: "selectTool"
            glyph: "select"
            tip: "Select (V or A)"
            active: timeline.tool === "select" && !timeline.penActive
            onClicked: {
                if (timeline.penActive)
                    timeline.penToggled()
                timeline.tool = "select"
            }
        }
        ToolButton {
            objectName: "cutTool"
            glyph: "cut"
            tip: "Cut (C)"
            active: timeline.tool === "cut" && !timeline.penActive
            onClicked: {
                if (timeline.penActive)
                    timeline.penToggled()
                timeline.tool = "cut"
            }
        }
        ToolButton {
            objectName: "penTool"
            glyph: "pen"
            tip: "Pen Tool (G)"
            active: timeline.penActive
            onClicked: timeline.penToggled()
        }
        Item { visible: timeline.width >= 520; width: 8; height: 1 }
        ToolButton {
            text: "Split"
            tip: "Split at Playhead"
            onClicked: timeline.controller.splitAtPlayhead()
        }
        ToolButton {
            text: "Pre-comp"
            visible: timeline.width >= 520
            enabled: timeline.controller.selection.length > 0
            onClicked: timeline.controller.precomposeSelection()
        }
        ToolButton {
            text: "Delete"
            visible: timeline.width >= 520
            enabled: timeline.controller.selection.length > 0
            onClicked: timeline.controller.deleteSelection(false)
        }
        Item { visible: timeline.width >= 620; width: 8; height: 1 }
        ToolButton {
            text: "T  Text"
            visible: timeline.width >= 620
            onClicked: timeline.controller.addTitle()
        }
        ToolButton {
            text: "■  Solid"
            visible: timeline.width >= 620
            onClicked: timeline.controller.addSolid()
        }
        ToolButton {
            objectName: "camChip"
            visible: timeline.width >= 1050
            text: "Cam"
            tip: "New 3D Camera (50 mm)"
            onClicked: timeline.controller.addCamera3D(50)
        }
        ToolButton {
            objectName: "lightChip"
            visible: timeline.width >= 1050
            text: "Light"
            tip: "New 3D Light (point)"
            onClicked: timeline.controller.addLight3D("point")
        }
        ToolButton {
            objectName: "nullChip"
            visible: timeline.width >= 1050
            text: "Null"
            tip: "New 3D Null Object"
            onClicked: timeline.controller.addNull3D()
        }
        Row {
            visible: viewTools.x > 600 + 160
            spacing: 4
            ToolButton {
                text: "I"
                tip: "Set In (I)"
                active: timeline.limits.hasIn
                onClicked: timeline.controller.setRangePoint(true)
            }
            ToolButton {
                text: "O"
                tip: "Set Out (O)"
                active: timeline.limits.hasOut
                onClicked: timeline.controller.setRangePoint(false)
            }
            ToolButton {
                text: "✕"
                font.family: "Segoe UI Symbol"
                tip: "Clear In and Out (Shift+X)"
                enabled: timeline.limits.hasIn || timeline.limits.hasOut
                onClicked: timeline.controller.clearRange()
            }
        }
    }

    Row {
        anchors.right: parent.right
        id: viewTools
        objectName: "timelineViewTools"
        anchors.rightMargin: 8
        y: timeline.toolbarY + (timeline.toolbarHeight - 24) / 2
        spacing: 4
        ToolButton {
            visible: timeline.width >= 1050
            text: "+ V"
            tip: "Add Video Track"
            onClicked: timeline.controller.addTrack("video")
        }
        ToolButton {
            visible: timeline.width >= 1050
            text: "+ A"
            tip: "Add Audio Track"
            onClicked: timeline.controller.addTrack("audio")
        }
        ToolButton {
            text: "Snap"
            tip: "Snapping (N)"
            active: timeline.controller.snapping
            onClicked: timeline.controller.snapping = !timeline.controller.snapping
        }
        ToolButton {
            objectName: "stickyChip"
            visible: timeline.width >= 800
            text: "Sticky"
            tip: "Sticky Edges (Shift+R)"
            active: timeline.sticky
            onClicked: timeline.toggleSticky()
        }
        ToolButton {
            objectName: "stripChip"
            visible: timeline.width >= 800
            text: "Strip"
            tip: "Filmstrips"
            active: timeline.filmstrips
            onClicked: timeline.toggleFilmstrips()
        }
        ToolButton {
            objectName: "audioChip"
            visible: timeline.width >= 800
            text: "Audio"
            tip: "Audio Scrubbing (Shift+S): hear sound while dragging the playhead or skimming"
            active: timeline.audioScrub
            onClicked: timeline.toggleAudioScrub()
        }
        ToolButton {
            text: "Skim"
            visible: timeline.width >= 800
            tip: "Skimming (K)"
            active: timeline.skimming
            onClicked: timeline.toggleSkimming()
        }
        ToolButton {
            text: "−"
            tip: "Zoom Out"
            onClicked: timeline.zoomBy(0.8, timeline.laneWidth / 2)
        }
        ToolButton {
            text: "+"
            tip: "Zoom In"
            onClicked: timeline.zoomBy(1.25, timeline.laneWidth / 2)
        }
        ToolButton {
            text: "Fit"
            tip: "Zoom to Fit"
            onClicked: timeline.fit()
        }
        Text {
            visible: timeline.width >= 620
            anchors.verticalCenter: parent.verticalCenter
            leftPadding: 6
            text: timeline.controller.playheadTimecode
            color: Theme.text
            font.pixelSize: 13
            font.family: Theme.mono
        }
    }

    // Time ruler
    Rectangle {
        x: 1
        y: timeline.rulerY
        width: parent.width - 2
        height: 24
        color: Theme.raised

        Repeater {
            model: [{ x: 10, label: "LAYER" }, { x: 46, label: "SW" }, { x: 102, label: "SOURCE NAME" },
                     { x: 188, label: "MB" }, { x: 214, label: "3D" }, { x: 240, label: "MODE" }, { x: 318, label: "PARENT" }]
            delegate: Text {
                required property var modelData
                x: modelData.x
                anchors.verticalCenter: parent.verticalCenter
                text: modelData.label
                color: Theme.faint
                font.pixelSize: 9
                font.bold: true
                font.family: Theme.mono
            }
        }
        Item {
            id: ruler
            objectName: "ruler"
            x: timeline.headerWidth
            width: timeline.laneWidth
            height: parent.height
            clip: true

            Repeater {
                model: timeline.controller.diskPreviewRanges
                delegate: Rectangle {
                    required property var modelData
                    x: modelData[0] * timeline.pps - timeline.scrollX
                    width: Math.max(1, (modelData[1] - modelData[0]) * timeline.pps)
                    anchors.bottom: parent.bottom
                    height: 2
                    color: "#5697d5"
                }
            }
            Repeater {
                model: timeline.controller.cachedPreviewRanges
                delegate: Rectangle {
                    required property var modelData
                    x: modelData[0] * timeline.pps - timeline.scrollX
                    width: Math.max(1, (modelData[1] - modelData[0]) * timeline.pps)
                    anchors.bottom: parent.bottom
                    height: 2
                    color: "#56b875"
                }
            }

            Rectangle {
                visible: timeline.limits.hasIn || timeline.limits.hasOut
                x: timeline.limits.rangeStart * timeline.pps - timeline.scrollX
                width: Math.max(1, (timeline.limits.rangeEnd - timeline.limits.rangeStart) * timeline.pps)
                height: parent.height
                color: Qt.alpha(Theme.accent, 0.12)
                Rectangle { width: parent.width; height: 2; color: Theme.accent }
                Rectangle { visible: timeline.limits.hasIn; width: 2; height: parent.height; color: Theme.accent }
                Rectangle {
                    visible: timeline.limits.hasOut
                    anchors.right: parent.right
                    width: 2
                    height: parent.height
                    color: Theme.accent
                }
            }
            Repeater {
                model: Math.ceil(timeline.laneWidth / timeline.pps / timeline.tickStep) + 2
                delegate: Item {
                    required property int index
                    readonly property real time: (Math.floor(timeline.scrollX / timeline.pps / timeline.tickStep) + index)
                                                 * timeline.tickStep
                    x: time * timeline.pps - timeline.scrollX
                    Rectangle {
                        width: 1
                        y: 16
                        height: 8
                        color: Theme.faint
                    }
                    Text {
                        x: 3
                        y: 4
                        text: (timeline.controller.timeStyle, timeline.controller.rulerLabel(parent.time, timeline.tickStep))
                        color: Theme.faint
                        font.pixelSize: 9
                        font.family: Theme.mono
                    }
                }
            }
            MouseArea {
                id: rulerArea
                objectName: "rulerArea"
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                // A left press on a marker's flag: a click opens its panel, a drag moves it (one undo step).
                property var markerPress: null
                function markerAt(x) {
                    for (const m of timeline.controller.markers)
                        if (Math.abs(m.time * timeline.pps - timeline.scrollX - x) <= 6)
                            return m.id
                    return ""
                }
                function endMarkerPress() {
                    const press = markerPress
                    markerPress = null
                    if (!press)
                        return
                    if (press.moved)
                        timeline.controller.endMarkerDrag()
                    else
                        timeline.openMarkerPanel(press.id)
                }
                onPressed: mouse => {
                    timeline.interacted()
                    const id = markerAt(mouse.x)
                    if (mouse.button === Qt.RightButton) {
                        if (id !== "")
                            timeline.controller.removeMarker(id)
                        return
                    }
                    if (id !== "") {
                        markerPress = { id: id, x: mouse.x, moved: false }
                        return
                    }
                    timeline.controller.playhead = (mouse.x + timeline.scrollX) / timeline.pps
                }
                onPositionChanged: mouse => {
                    if (!(pressedButtons & Qt.LeftButton))
                        return
                    if (markerPress) {
                        if (!markerPress.moved) {
                            if (Math.abs(mouse.x - markerPress.x) < 4)
                                return
                            markerPress.moved = true
                            timeline.controller.beginMarkerDrag()
                        }
                        timeline.controller.dragMarker(markerPress.id, (mouse.x + timeline.scrollX) / timeline.pps)
                        return
                    }
                    timeline.controller.playhead = (mouse.x + timeline.scrollX) / timeline.pps
                }
                onReleased: endMarkerPress()
                onCanceled: endMarkerPress()
            }
            Repeater {
                model: timeline.controller.markers
                delegate: Item {
                    id: flag
                    required property var modelData
                    objectName: "markerFlag"
                    x: modelData.time * timeline.pps - timeline.scrollX
                    Rectangle {
                        x: -4
                        y: 15
                        width: 8
                        height: 8
                        rotation: 45
                        color: timeline.tintColors[flag.modelData.tint] ?? timeline.tintColors.yellow
                    }
                    Text {
                        x: 7
                        y: 13 // under the ruler's time labels
                        visible: flag.modelData.name !== ""
                        text: flag.modelData.name
                        textFormat: Text.PlainText
                        color: Theme.dim
                        font.pixelSize: 9
                    }
                }
            }
        }
    }

    // Caption track: each caption where it is heard; a click goes there.
    Item {
        objectName: "captionLane"
        visible: timeline.captionLaneHeight > 0
        x: 1
        y: timeline.rulerY + 24
        width: timeline.width - 2
        height: timeline.captionLaneHeight
        Rectangle { anchors.fill: parent; color: Theme.lane; border.color: Theme.line }
        Text {
            x: 8
            anchors.verticalCenter: parent.verticalCenter
            text: timeline.controller.captionTrack.hidden === true ? "CAPTIONS (hidden)" : "CAPTIONS"
            color: Theme.dim
            font.pixelSize: 9
            font.bold: true
        }
        Item {
            x: timeline.headerWidth - 1
            width: timeline.laneWidth
            height: parent.height
            clip: true
            Repeater {
                model: timeline.controller.captionList
                Rectangle {
                    required property var modelData
                    x: modelData.start * timeline.pps - timeline.scrollX
                    y: 2
                    width: Math.max(2, (modelData.end - modelData.start) * timeline.pps - 1)
                    height: parent.height - 4
                    radius: 3
                    clip: true
                    color: Theme.clipVideo
                    opacity: timeline.controller.captionTrack.hidden === true ? 0.4 : 1
                    Text {
                        x: 4
                        anchors.verticalCenter: parent.verticalCenter
                        text: parent.modelData.text
                        textFormat: Text.PlainText
                        color: Theme.text
                        font.pixelSize: 9
                    }
                    TapHandler { onTapped: timeline.controller.playhead = parent.modelData.start + 0.001 }
                }
            }
        }
    }

    // Track headers
    Item {
        x: 1
        y: timeline.lanesY
        width: timeline.headerWidth
        height: lanes.height
        clip: true

        // The Mac's layer rows "+ Video" and "+ Audio" (TimelinePanel.swift AddTrackButton), under the last track.
        Repeater {
            model: [{ kind: "video", label: "+ Video" }, { kind: "audio", label: "+ Audio" }]
            delegate: Rectangle {
                id: addRow
                required property var modelData
                required property int index
                objectName: "addTrackRow_" + modelData.kind
                y: timeline.rowTop(timeline.controller.rows.length) + index * timeline.addRowHeight - timeline.scrollY
                width: parent.width
                height: timeline.addRowHeight
                color: addArea.containsMouse ? Theme.buttonHover : "transparent"
                Text {
                    x: 10
                    anchors.verticalCenter: parent.verticalCenter
                    text: addRow.modelData.label
                    color: addArea.containsMouse ? Theme.text : Theme.dim
                    font.pixelSize: 11
                }
                MouseArea {
                    id: addArea
                    anchors.fill: parent
                    hoverEnabled: true
                    // Deferred: adding a track rebuilds the rows this one hangs under.
                    onClicked: {
                        const controller = timeline.controller, kind = addRow.modelData.kind
                        Qt.callLater(() => controller.addTrack(kind))
                    }
                }
            }
        }

        Repeater {
            model: timeline.controller.rows
            delegate: Rectangle {
                id: head
                TapHandler {
                    acceptedButtons: Qt.RightButton
                    onTapped: {
                        laneMenu.trackId = head.modelData.id
                        laneMenu.gapTime = -1
                        laneMenu.popup()
                    }
                }
                required property var modelData
                required property int index
                y: timeline.rowTop(index) - timeline.scrollY
                width: parent.width
                height: timeline.rowHeight
                color: index % 2 ? Theme.lane : Theme.panel

                Text {
                    objectName: "reveal_" + head.modelData.label
                    visible: head.modelData.kind === "video"
                    x: 0
                    width: 10
                    anchors.verticalCenter: parent.verticalCenter
                    horizontalAlignment: Text.AlignHCenter
                    text: (head.modelData.props ?? []).length ? "▾" : "▸"
                    color: Theme.dim
                    font.pixelSize: 10
                    TapHandler {
                        margin: 4
                        onTapped: {
                            // Deferred: folding rebuilds the rows this one hangs under.
                            const controller = timeline.controller, id = head.modelData.id
                            Qt.callLater(() => controller.toggleTrackReveal(id))
                        }
                    }
                }
                Text {
                    x: 10
                    anchors.verticalCenter: parent.verticalCenter
                    text: head.modelData.label + (head.modelData.duckUnder ? " ↓" : "")
                    color: Theme.text
                    font.pixelSize: 12
                    font.bold: true
                }
                // The selected clip of the track, or else its first one: the columns act on it.
                readonly property var rep: {
                    const clips = modelData.clips
                    return clips.find(c => timeline.controller.selection.indexOf(c.id) >= 0) ?? clips[0] ?? null
                }
                Text {
                    x: head.modelData.kind === "video" ? 100 : 127
                    width: head.modelData.kind === "video" ? 82 : parent.width - x - 86
                    anchors.verticalCenter: parent.verticalCenter
                    // The selected clip of the track, or else its first one.
                    text: {
                        const clips = head.modelData.clips
                        const picked = clips.find(c => timeline.controller.selection.indexOf(c.id) >= 0)
                        return picked ? picked.name : clips.length ? clips[0].name : ""
                    }
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.dim
                    font.pixelSize: 10
                }
                // After Effects' layer columns, on the track's clip: MB · 3D · MODE · PARENT.
                Row {
                    visible: head.modelData.kind === "video" && head.rep !== null && head.rep.visual === true
                    x: 186
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4
                    Rectangle {
                        objectName: "colMB_" + head.modelData.label
                        readonly property bool usable: head.rep?.canMotionBlur === true
                        readonly property bool on: head.rep?.motionBlur === true
                        width: 22; height: 20; radius: 3
                        opacity: usable ? 1 : 0.35
                        color: on ? Theme.accent : Theme.raised
                        border.color: Theme.border
                        Text {
                            anchors.centerIn: parent
                            text: "MB"
                            color: parent.on ? Theme.bg : Theme.dim
                            font.pixelSize: 9
                            font.bold: true
                        }
                        ToolTip.visible: mbHover.hovered
                        ToolTip.text: "Motion Blur"
                        HoverHandler { id: mbHover }
                        MouseArea {
                            anchors.fill: parent
                            enabled: parent.usable
                            onClicked: {
                                const controller = timeline.controller, id = head.rep.id, on = !parent.on
                                Qt.callLater(() => controller.setClipMotionBlur(id, on))
                            }
                        }
                    }
                    Rectangle {
                        objectName: "col3D_" + head.modelData.label
                        readonly property bool on: head.rep?.is3D === true
                        width: 22; height: 20; radius: 3
                        color: on ? Theme.accent : Theme.raised
                        border.color: Theme.border
                        Text {
                            anchors.centerIn: parent
                            text: "3D"
                            color: parent.on ? Theme.bg : Theme.dim
                            font.pixelSize: 9
                            font.bold: true
                        }
                        ToolTip.visible: d3Hover.hovered
                        ToolTip.text: "3D Layer"
                        HoverHandler { id: d3Hover }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                const controller = timeline.controller, id = head.rep.id, on = !parent.on
                                Qt.callLater(() => controller.setLayer3D(id, on))
                            }
                        }
                    }
                    MogaCombo {
                        objectName: "colMode_" + head.modelData.label
                        width: 74; height: 20
                        font.pixelSize: 10
                        model: timeline.controller.composition.blendModes ?? []
                        currentIndex: Math.max(0, model.indexOf(head.rep?.blend ?? "normal"))
                        onActivated: index => {
                            const controller = timeline.controller, id = head.rep.id, mode = model[index]
                            Qt.callLater(() => controller.setBlendFor(id, mode))
                        }
                    }
                    MogaCombo {
                        objectName: "colParent_" + head.modelData.label
                        width: 74; height: 20
                        font.pixelSize: 10
                        readonly property var candidates: [{id: "", name: "None"}].concat(head.rep?.parentCandidates ?? [])
                        model: candidates.map(item => item.name)
                        currentIndex: Math.max(0, candidates.findIndex(item => item.id === (head.rep?.parentId ?? "")))
                        onActivated: index => {
                            const controller = timeline.controller, id = head.rep.id, parent = candidates[index].id
                            Qt.callLater(() => controller.setParent(id, parent))
                        }
                    }
                }
                Row {
                    x: 44
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4
                    Repeater {
                        model: head.modelData.kind === "video"
                               ? [{ flag: "hidden", label: "", tip: "Hide Track" }, { flag: "locked", label: "", tip: "Lock Track" }]
                               : [{ flag: "muted", label: "M", tip: "Mute Track" }, { flag: "solo", label: "S", tip: "Solo Track" },
                                  { flag: "locked", label: "", tip: "Lock Track" }]
                        delegate: Rectangle {
                            id: toggle
                            required property var modelData
                            readonly property bool on: head.modelData[modelData.flag]
                            width: 22
                            height: 20
                            radius: 3
                            color: on ? Theme.accent : Theme.raised
                            border.color: Theme.border
                            objectName: "trackFlag_" + head.modelData.label + "_" + modelData.flag
                            Text {
                                anchors.centerIn: parent
                                visible: toggle.modelData.label !== ""
                                text: toggle.modelData.label
                                color: toggle.on ? Theme.bg : Theme.dim
                                font.pixelSize: 10
                                font.bold: true
                            }
                            // The Mac's eye (hide the layer) and padlock (lock it); a locked track refuses every edit.
                            TransportIcon {
                                visible: toggle.modelData.label === ""
                                anchors.centerIn: parent
                                scale: 0.85
                                name: toggle.modelData.flag === "locked" ? "lock" : toggle.on ? "eyeOff" : "eye"
                                tint: toggle.on ? Theme.bg : Theme.dim
                            }
                            ToolTip.visible: hover.hovered
                            ToolTip.text: toggle.on ? (modelData.flag === "hidden" ? "Show Track" : modelData.flag === "locked" ? "Unlock Track" : modelData.tip) : modelData.tip
                            HoverHandler { id: hover }
                            MouseArea {
                                anchors.fill: parent
                                // Deferred: toggling rebuilds this very row.
                                onClicked: {
                                    const controller = timeline.controller
                                    const id = head.modelData.id, flag = toggle.modelData.flag
                                    Qt.callLater(() => controller.toggleTrackFlag(id, flag))
                                }
                            }
                        }
                    }
                }
            }
        }
        Repeater {
            model: timeline.propList.length
            delegate: Rectangle {
                id: prop
                required property int index
                readonly property var spec: timeline.propList[index] ?? ({ row: 0, slot: 0, keys: [] })
                readonly property var now: {
                    timeline.controller.rows // any edit
                    timeline.controller.playhead
                    return timeline.controller.propAt(spec.track ?? "", spec.key ?? "")
                }
                y: timeline.propTop(spec)
                width: parent.width
                height: timeline.propHeight
                color: Theme.bg
                Text {
                    x: 40
                    anchors.verticalCenter: parent.verticalCenter
                    text: prop.spec.label ?? ""
                    color: Theme.dim
                    font.pixelSize: 11
                }
                // Previous key of this property on the row's clip (the Mac's TrackPropRowHeader chevrons).
                Text {
                    objectName: "propPrevKey_" + prop.spec.key
                    visible: prop.now.clip !== undefined
                    x: 150
                    anchors.verticalCenter: parent.verticalCenter
                    text: "◀"
                    font.pixelSize: 7
                    color: prop.now.hasPrevious === true ? Theme.dim : Theme.faint
                    opacity: prop.now.hasPrevious === true ? 1 : 0.4
                    TapHandler {
                        margin: 6
                        onTapped: {
                            const controller = timeline.controller, clip = prop.now.clip, key = prop.spec.key
                            Qt.callLater(() => controller.stepPropKey(clip, key, -1))
                        }
                    }
                }
                Rectangle {
                    objectName: "propKey_" + prop.spec.key
                    visible: prop.now.clip !== undefined
                    x: 160
                    anchors.verticalCenter: parent.verticalCenter
                    width: 8; height: 8; rotation: 45
                    color: prop.now.onKey ? Theme.accent : "transparent"
                    border.color: prop.now.keyed ? Theme.accent : Theme.dim
                    TapHandler {
                        margin: 6
                        onTapped: {
                            const controller = timeline.controller, clip = prop.now.clip, key = prop.spec.key
                            Qt.callLater(() => controller.togglePropKey(clip, key))
                        }
                    }
                }
                Text {
                    objectName: "propNextKey_" + prop.spec.key
                    visible: prop.now.clip !== undefined
                    x: 173
                    anchors.verticalCenter: parent.verticalCenter
                    text: "▶"
                    font.pixelSize: 7
                    color: prop.now.hasNext === true ? Theme.dim : Theme.faint
                    opacity: prop.now.hasNext === true ? 1 : 0.4
                    TapHandler {
                        margin: 6
                        onTapped: {
                            const controller = timeline.controller, clip = prop.now.clip, key = prop.spec.key
                            Qt.callLater(() => controller.stepPropKey(clip, key, 1))
                        }
                    }
                }
                ScrubValue {
                    objectName: "propValue_" + prop.spec.key
                    visible: prop.now.clip !== undefined
                    x: 192
                    anchors.verticalCenter: parent.verticalCenter
                    width: 76
                    height: 20
                    value: prop.now.value ?? 0
                    step: prop.spec.step ?? 1
                    from: prop.spec.from ?? 0
                    to: prop.spec.to ?? 1
                    factor: prop.spec.factor ?? 1
                    decimals: 1
                    suffix: prop.spec.unit ?? ""
                    onStarted: timeline.controller.beginEdit(prop.spec.label)
                    onMoved: next => timeline.controller.setPropValue(prop.now.clip, prop.spec.key, next)
                    onFinished: timeline.controller.endEdit()
                }
            }
        }

        // Track level and meter of the audio tracks. Counted, not listed: the pill must outlive the rows,
        // which are rebuilt at every step of its own drag.
        Repeater {
            model: timeline.controller.rows.length
            delegate: Row {
                id: level
                required property int index
                readonly property var track: timeline.controller.rows[index] ?? ({})
                visible: track.kind === "audio"
                x: parent.width - width - 6
                y: timeline.rowTop(index) - timeline.scrollY + 4
                spacing: 6
                ScrubValue {
                    objectName: "trackGain_" + (level.track.label ?? "")
                    anchors.verticalCenter: parent.verticalCenter
                    width: 62
                    height: 20
                    value: level.track.gainDB ?? 0
                    step: 0.2
                    from: -60
                    to: 12
                    decimals: 1
                    suffix: " dB"
                    onStarted: timeline.controller.beginEdit("Track Level")
                    onMoved: next => timeline.controller.setTrackGain(level.track.id, next)
                    onFinished: timeline.controller.endEdit()
                }
                LevelMeter {
                    objectName: "trackMeter_" + (level.track.label ?? "")
                    controller: timeline.controller
                    track: level.track.id ?? "-"
                    width: 6
                    height: 32
                }
            }
        }
    }

    Item {
        id: lanes
        objectName: "lanes"
        x: timeline.headerWidth + 1
        y: timeline.lanesY
        width: timeline.laneWidth
        height: parent.height - y - 12
        clip: true

        // The outline of what a dragged library item would add (Mac drop ghosts): its row, start and
        // length, in the same place the clip lands.
        Rectangle {
            objectName: "dropOutline"
            visible: !!timeline.dropOutline
            readonly property var outline: timeline.dropOutline ?? ({ row: 0, start: 0, duration: 0 })
            x: outline.start * timeline.pps - timeline.scrollX
            y: timeline.rowTop(outline.row) - timeline.scrollY + 3
            width: Math.max(2, outline.duration * timeline.pps - 1)
            height: timeline.rowHeight - 6
            radius: 3
            z: 10
            color: Qt.alpha(Theme.accent, 0.16)
            border.color: Theme.accent
            border.width: 2
        }

        Repeater {
            model: timeline.controller.rows
            delegate: Rectangle {
                id: lane
                required property var modelData
                required property int index
                y: timeline.rowTop(index) - timeline.scrollY
                width: lanes.width
                height: timeline.rowHeight
                color: index % 2 ? Theme.lane : Theme.panel
                opacity: modelData.hidden || modelData.muted ? 0.45 : 1

                Repeater {
                    model: lane.modelData.clips
                    delegate: Rectangle {
                        id: block
                        required property var modelData
                        readonly property bool picked: timeline.controller.selection.indexOf(modelData.id) >= 0
                        Rectangle {
                            objectName: "effectTarget"
                            anchors.fill: parent
                            z: 5
                            visible: timeline.effectTarget === block.modelData.id
                            color: Qt.alpha(Theme.accent, 0.28)
                            border.color: Theme.accent
                            border.width: 2
                            radius: 4
                        }
                        readonly property string wave: {
                            if (block.modelData.kind !== "audio" || !block.modelData.assetId
                                || !(block.modelData.duration > 0))
                                return ""
                            const asset = timeline.controller.media.find(
                                item => item.id === block.modelData.assetId)
                            if (!asset || asset.offline)
                                return ""
                            const from = Math.max(0, block.modelData.sourceStart || 0)
                            const heard = block.modelData.speed > 0
                                          ? block.modelData.duration * block.modelData.speed
                                          : block.modelData.duration
                            return "image://wave/" + from.toFixed(3) + "_" + heard.toFixed(3)
                                 + "/" + Qt.btoa(encodeURIComponent(asset.url.toString()))
                                     .replace(/\//g, "_")
                        }
                        x: modelData.start * timeline.pps - timeline.scrollX
                        y: 3
                        width: Math.max(2, modelData.duration * timeline.pps - 1)
                        height: timeline.rowHeight - 6
                        visible: x + width > 0 && x < lanes.width
                        radius: 3
                        clip: true
                        color: modelData.kind === "audio" ? Theme.clipAudio
                             : modelData.kind === "title" ? Theme.clipTitle : Theme.clipVideo
                        border.width: picked ? 2 : 1
                        border.color: picked ? Theme.accent : Theme.border

                        Rectangle {
                            width: Math.min(block.width, block.modelData.transition * timeline.pps)
                            height: parent.height
                            visible: width > 0 && block.modelData.spanFrom === undefined
                            color: "#66a3e635"
                        }
                        // Filmstrip: one frame per tile, only the tiles in view (the Mac's drawFilmstrip).
                        Item {
                            id: strip
                            anchors.fill: parent
                            readonly property var asset: timeline.filmstrips && block.modelData.kind === "video" && block.modelData.assetId
                                ? timeline.controller.media.find(item => item.id === block.modelData.assetId) ?? null : null
                            readonly property bool usable: asset !== null && !asset.offline && asset.kind !== "audio"
                            readonly property real tile: Math.round(height * 16 / 9)
                            readonly property int first: Math.max(0, Math.floor(-block.x / tile))
                            readonly property int count: usable && block.visible
                                ? Math.max(0, Math.ceil(Math.min(block.width, lanes.width - block.x) / tile) - first) : 0
                            opacity: 0.6
                            Repeater {
                                model: strip.count
                                delegate: Image {
                                    required property int index
                                    objectName: "filmFrame"
                                    x: (strip.first + index) * strip.tile
                                    width: strip.tile
                                    height: strip.height
                                    asynchronous: true
                                    fillMode: Image.PreserveAspectCrop
                                    clip: true
                                    source: {
                                        if (!strip.usable)
                                            return ""
                                        const clip = block.modelData, asset = strip.asset
                                        const url = Qt.btoa(encodeURIComponent(asset.url.toString())).replace(/\//g, "_")
                                        if (asset.kind === "image")
                                            return "image://thumb/image/0/" + url
                                        const local = x / timeline.pps * (clip.speed > 0 ? clip.speed : 1)
                                        let at = (clip.sourceStart || 0) + local
                                        if (clip.reversed)
                                            at = asset.duration - at
                                        return "image://skim/" + Math.max(0, Math.min(asset.duration - 0.05, at)).toFixed(1) + "/" + url
                                    }
                                }
                            }
                        }
                        Image {
                            anchors.fill: parent
                            asynchronous: true
                            fillMode: Image.Stretch
                            visible: block.wave !== ""
                            source: block.wave
                        }
                        Text {
                            x: Math.max(6, -block.x + 6)
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.max(0, block.width - x - 6)
                            text: block.modelData.name
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.text
                            font.pixelSize: 11
                        }
                        // Fades: the ramp's line, and its dot for the fades that are set (Mac fade handles).
                        Canvas {
                            anchors.fill: parent
                            visible: block.modelData.fadeIn > 0 || block.modelData.fadeOut > 0
                            readonly property real rampIn: block.modelData.fadeIn * timeline.pps
                            readonly property real rampOut: block.modelData.fadeOut * timeline.pps
                            onRampInChanged: requestPaint()
                            onRampOutChanged: requestPaint()
                            onWidthChanged: requestPaint()
                            onPaint: {
                                const g = getContext("2d")
                                g.reset()
                                g.fillStyle = "rgba(0,0,0,0.45)"
                                g.strokeStyle = "rgba(255,255,255,0.8)"
                                g.lineWidth = 1
                                for (const ramp of [{ w: rampIn, x: 0, s: 1 }, { w: rampOut, x: width, s: -1 }]) {
                                    if (ramp.w <= 0)
                                        continue
                                    g.beginPath()
                                    g.moveTo(ramp.x, height); g.lineTo(ramp.x, 0); g.lineTo(ramp.x + ramp.s * ramp.w, 0)
                                    g.closePath(); g.fill()
                                    g.beginPath()
                                    g.moveTo(ramp.x, height); g.lineTo(ramp.x + ramp.s * ramp.w, 0); g.stroke()
                                }
                            }
                        }
                        Repeater {
                            model: block.width > 36 && (block.modelData.fadeIn > 0 || block.modelData.fadeOut > 0) ? 2 : 0
                            delegate: Rectangle {
                                required property int index
                                objectName: index === 0 ? "fadeInDot" : "fadeOutDot"
                                x: timeline.fadeHandleX(block.modelData, block.width, index === 0) - 4
                                y: 1
                                width: 8; height: 8; radius: 4
                                color: Theme.text
                                border.color: Theme.bg
                            }
                        }
                        // The gain line of an audio clip: drag it up or down, double-click for 0 dB.
                        Rectangle {
                            objectName: "gainLine"
                            visible: block.modelData.kind === "audio"
                            y: Math.round(timeline.gainNorm(block.modelData.gain) * block.height)
                            width: parent.width
                            height: 1
                            color: "#ccffd36b"
                        }
                        Repeater {
                            model: block.modelData.keys
                            delegate: Rectangle {
                                required property real modelData
                                readonly property bool dragged: timeline.keyDrag !== null && timeline.keyDrag.id === block.modelData.id
                                                                && timeline.keyDrag.from === modelData
                                x: (dragged ? timeline.keyDrag.to : modelData) * timeline.pps - 3.5
                                y: block.height - 9
                                width: 7
                                height: 7
                                rotation: 45
                                color: dragged ? Theme.accent : Theme.text
                                border.color: Theme.bg
                            }
                        }
                    }
                }
            }
        }

        // Transition marks over the stretch each covers; the edge away from the cut drags its length.
        Repeater {
            model: {
                const marks = []
                const rows = timeline.controller.rows
                for (let row = 0; row < rows.length; ++row)
                    for (const clip of rows[row].clips)
                        if (clip.spanFrom !== undefined)
                            marks.push({ row: row, from: clip.spanFrom, to: clip.spanTo })
                return marks
            }
            delegate: Rectangle {
                required property var modelData
                objectName: "transitionMark"
                x: modelData.from * timeline.pps - timeline.scrollX
                y: timeline.rowTop(modelData.row) - timeline.scrollY + 6
                width: Math.max(4, (modelData.to - modelData.from) * timeline.pps)
                height: timeline.rowHeight - 12
                color: "#55a3e635"
                border.color: "#a3e635"
                radius: 2
            }
        }

        Rectangle {
            visible: timeline.marquee !== null
            x: timeline.marquee?.x ?? 0
            y: timeline.marquee?.y ?? 0
            width: timeline.marquee?.w ?? 0
            height: timeline.marquee?.h ?? 0
            color: Qt.alpha(Theme.accent, 0.12)
            border.color: Theme.accent
        }
        Rectangle {
            visible: timeline.bubble !== null
            x: Math.min(lanes.width - width, Math.max(0, (timeline.bubble?.x ?? 0) + 12))
            y: Math.max(0, (timeline.bubble?.y ?? 0) - 24)
            z: 2
            width: bubbleText.width + 12
            height: 18
            radius: 4
            color: Theme.raised
            border.color: Theme.border
            Text {
                id: bubbleText
                objectName: "dragBubble"
                anchors.centerIn: parent
                text: timeline.bubble?.text ?? ""
                color: Theme.text
                font.pixelSize: 10
                font.family: Theme.mono
            }
        }

        Rectangle {
            x: timeline.controller.playhead * timeline.pps - timeline.scrollX
            width: 1
            height: parent.height
            color: Theme.accent
        }

        // The keys of each revealed property; drag one to retime it, click to go there.
        Repeater {
            model: timeline.propList
            delegate: Item {
                id: propertyStrip
                required property var modelData
                z: 1
                y: timeline.propTop(modelData)
                width: lanes.width
                height: timeline.propHeight
                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Theme.border; opacity: 0.4 }
                Repeater {
                    model: propertyStrip.modelData.keys
                    delegate: Item {
                        id: dot
                        required property var modelData
                        property real shift: 0
                        objectName: "propDot_" + propertyStrip.modelData.key
                        x: modelData.time * timeline.pps - timeline.scrollX + shift - 7
                        y: 5
                        width: 14
                        height: 14
                        Rectangle { anchors.centerIn: parent; width: 8; height: 8; rotation: 45; color: Theme.accent; border.color: Theme.bg }
                        MouseArea {
                            anchors.fill: parent
                            preventStealing: true
                            property real from: 0
                            onPressed: mouse => from = mapToItem(lanes, mouse.x, 0).x
                            onPositionChanged: mouse => dot.shift = mapToItem(lanes, mouse.x, 0).x - from
                            onReleased: {
                                const controller = timeline.controller, key = propertyStrip.modelData.key
                                const k = dot.modelData, moved = dot.shift / timeline.pps
                                if (Math.abs(dot.shift) < 3) {
                                    dot.shift = 0
                                    controller.playhead = k.time
                                } else {
                                    Qt.callLater(() => controller.movePropKey(k.clip, key, k.local, k.local + moved))
                                }
                            }
                        }
                    }
                }
            }
        }

        HoverHandler {
            enabled: timeline.skimming && !timeline.controller.playing
            onPointChanged: if (!pointer.pressed && point.position.x >= 0)
                timeline.controller.playhead = Math.max(0, (point.position.x + timeline.scrollX) / timeline.pps)
        }
        MouseArea {
            id: pointer
            anchors.fill: parent
            hoverEnabled: true
            preventStealing: true
            property var press: null
            property string hoverMode: ""
            cursorShape: timeline.tool === "cut" ? Qt.CrossCursor
                       : (press && press.dragging ? press.mode : hoverMode) === "move" ? Qt.SizeAllCursor
                       : (press && press.dragging ? press.mode : hoverMode) === "key" ? Qt.PointingHandCursor
                       : (press && press.dragging ? press.mode : hoverMode) === "gain" ? Qt.SizeVerCursor
                       : (press && press.dragging ? press.mode : hoverMode).startsWith("fade") ? Qt.PointingHandCursor
                       : (press && press.dragging ? press.mode : hoverMode) !== "" ? Qt.SizeHorCursor : Qt.ArrowCursor
            acceptedButtons: Qt.LeftButton | Qt.RightButton

            function hit(mx, my) {
                const row = timeline.rowAt(my)
                const rows = timeline.controller.rows
                if (row < 0 || row >= rows.length)
                    return null
                const inRow = my + timeline.scrollY - timeline.rowTop(row)
                if (inRow >= timeline.rowHeight)
                    return null // a property row
                // A transition mark's edge away from its cut comes before the clips under it.
                if (!rows[row].locked) {
                    for (const clip of rows[row].clips) {
                        if (clip.spanFrom === undefined || inRow < 6 || inRow > timeline.rowHeight - 6)
                            continue
                        const cut = clip.start * timeline.pps - timeline.scrollX
                        for (const t of [clip.spanFrom, clip.spanTo]) {
                            const ex = t * timeline.pps - timeline.scrollX
                            if (Math.abs(ex - cut) > 6 && Math.abs(mx - ex) <= 4)
                                return { clip: clip, mode: "transition", row: row, outward: ex < cut ? -1 : 1 }
                        }
                    }
                }
                for (const clip of rows[row].clips) {
                    const left = clip.start * timeline.pps - timeline.scrollX
                    const right = left + clip.duration * timeline.pps
                    // Diamonds sit on the lower edge and may stick out of the clip by half their width.
                    if (inRow > timeline.rowHeight - 14) {
                        for (const key of clip.keys)
                            if (Math.abs(left + key * timeline.pps - mx) <= 5)
                                return { clip: clip, mode: "key", row: row, key: key }
                    }
                    if (mx < left || mx >= right)
                        continue
                    const width = right - left
                    // Fade dots only for fades set: an unset one has no dot, so the edges always trim.
                    if (width > 36 && (clip.fadeIn > 0 || clip.fadeOut > 0) && inRow < 3 + 17) {
                        const hi = left + timeline.fadeHandleX(clip, width, true)
                        const ho = left + timeline.fadeHandleX(clip, width, false)
                        const di = clip.fadeIn > 0 ? Math.abs(mx - hi) : Infinity
                        const dout = clip.fadeOut > 0 ? Math.abs(mx - ho) : Infinity
                        if (Math.min(di, dout) <= 7) {
                            let takeIn = di <= dout
                            if (Math.abs(hi - ho) < 8 && clip.fadeIn > 0 && clip.fadeOut > 0)
                                takeIn = clip.fadeIn !== clip.fadeOut ? clip.fadeIn > clip.fadeOut : mx < hi
                            return { clip: clip, mode: takeIn ? "fadeIn" : "fadeOut", row: row }
                        }
                    }
                    const edge = Math.min(7, width / 4)
                    let mode = mx - left < edge ? "trimStart" : right - mx <= edge ? "trimEnd" : "move"
                    if (mode === "move" && clip.kind === "audio" && !rows[row].locked
                        && Math.abs(inRow - 3 - timeline.gainNorm(clip.gain) * (timeline.rowHeight - 6)) <= 3.5)
                        mode = "gain"
                    return { clip: clip, mode: mode, row: row }
                }
                return null
            }
            function finish() {
                if (press && press.mode === "key") {
                    const drag = timeline.keyDrag
                    timeline.keyDrag = null
                    if (drag && drag.to !== drag.from)
                        timeline.controller.moveClipKeys(drag.id, drag.from, drag.to)
                } else if (press && press.dragging && !press.marquee) {
                    timeline.controller.endDrag()
                }
                timeline.marquee = null
                timeline.bubble = null
                press = null
            }
            // The clips the box touches, plus what was selected before a Shift/Ctrl marquee.
            function drawMarquee(mx, my) {
                const cx = mx + timeline.scrollX, cy = my + timeline.scrollY
                const left = Math.min(cx, press.contentX), right = Math.max(cx, press.contentX)
                const top = Math.min(cy, press.contentY), bottom = Math.max(cy, press.contentY)
                timeline.marquee = { x: left - timeline.scrollX, y: top - timeline.scrollY, w: right - left, h: bottom - top }
                const ids = press.base.slice()
                const rows = timeline.controller.rows
                for (let row = 0; row < rows.length; ++row) {
                    const y = timeline.rowTop(row)
                    if (rows[row].locked || bottom < y + 3 || top > y + timeline.rowHeight - 3)
                        continue
                    for (const clip of rows[row].clips)
                        if (clip.start * timeline.pps <= right && (clip.start + clip.duration) * timeline.pps >= left
                            && ids.indexOf(clip.id) < 0)
                            ids.push(clip.id)
                }
                timeline.controller.selectClips(ids)
            }

            onPressed: mouse => {
                timeline.interacted()
                const found = hit(mouse.x, mouse.y)
                const time = (mouse.x + timeline.scrollX) / timeline.pps
                if (mouse.button === Qt.RightButton) {
                    press = null
                    if (found) {
                        if (timeline.controller.selection.indexOf(found.clip.id) < 0)
                            timeline.controller.select(found.clip.id, false)
                        clipMenu.ends = timeline.controller.transitionEnds()
                        clipMenu.popup()
                    } else {
                        const rows = timeline.controller.rows
                        const row = timeline.rowAt(mouse.y)
                        laneMenu.trackId = row >= 0 && row < rows.length ? rows[row].id : ""
                        laneMenu.gapTime = time
                        laneMenu.popup()
                    }
                    return
                }
                if (found && timeline.tool === "cut") {
                    press = null
                    timeline.controller.splitClipAt(found.clip.id, time)
                    return
                }
                if (!found) {
                    // Empty lane: a click moves the playhead, a drag draws a marquee (Shift/Ctrl adds to it).
                    const extend = (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) !== 0
                    const onProps = mouse.y + timeline.scrollY - timeline.rowTop(timeline.rowAt(mouse.y)) >= timeline.rowHeight
                                    && timeline.rowAt(mouse.y) < timeline.controller.rows.length
                    if (!extend && !onProps)
                        timeline.controller.clearSelection()
                    press = { marquee: true, mode: "", x: mouse.x, y: mouse.y, contentX: mouse.x + timeline.scrollX,
                              contentY: mouse.y + timeline.scrollY, time: time, dragging: false,
                              base: extend ? timeline.controller.selection.slice() : [] }
                    return
                }
                if (mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) {
                    timeline.controller.select(found.clip.id, true)
                    press = null
                    return
                }
                if (timeline.controller.selection.indexOf(found.clip.id) < 0)
                    timeline.controller.select(found.clip.id, false)
                if (found.mode === "key") {
                    timeline.controller.playhead = found.clip.start + found.key
                    timeline.keyDrag = { id: found.clip.id, from: found.key, to: found.key }
                    press = { scrub: false, id: found.clip.id, mode: "key", row: found.row, x: mouse.x,
                              y: mouse.y, key: found.key, length: found.clip.duration, dragging: false }
                    return
                }
                press = { scrub: false, id: found.clip.id, mode: found.mode, row: found.row,
                          x: mouse.x, contentX: mouse.x + timeline.scrollX, y: mouse.y, dragging: false,
                          gain: found.clip.gain, start: found.clip.start, dip: found.clip.dip === true,
                          outward: found.outward ?? 1 }
            }
            onPositionChanged: mouse => {
                if (!pressed) {
                    const found = hit(mouse.x, mouse.y)
                    hoverMode = found ? found.mode : ""
                    return
                }
                if (!press)
                    return
                if (press.marquee) {
                    if (!press.dragging) {
                        if (Math.abs(mouse.x - press.x) < 4 && Math.abs(mouse.y - press.y) < 4)
                            return
                        timeline.zoom = timeline.pps
                        press = Object.assign({}, press, { dragging: true })
                    }
                    drawMarquee(mouse.x, mouse.y)
                    return
                }
                if (press.mode === "key") {
                    if (Math.abs(mouse.x - press.x) < 3 && timeline.keyDrag.to === press.key)
                        return
                    const fps = timeline.controller.composition.fps
                    const to = Math.round((press.key + (mouse.x - press.x) / timeline.pps) * fps) / fps
                    timeline.keyDrag = { id: press.id, from: press.key, to: Math.max(0, Math.min(press.length, to)) }
                    return
                }
                let next = press
                if (!next.dragging) {
                    if (Math.abs(mouse.x - next.x) < 4 && Math.abs(mouse.y - next.y) < 4)
                        return
                    timeline.zoom = timeline.pps // the scale must not move under the drag
                    timeline.controller.beginDrag(next.mode, next.id)
                    next = Object.assign({}, next, { dragging: true })
                    press = next
                }
                if (next.mode === "gain") {
                    const height = timeline.rowHeight - 6
                    const db = timeline.gainFromNorm(timeline.gainNorm(next.gain) + (mouse.y - next.y) / height)
                    timeline.controller.dragValue(db)
                    timeline.bubble = { text: (db > 0 ? "+" : "") + db.toFixed(1) + " dB", x: mouse.x, y: mouse.y }
                    return
                }
                if (next.mode === "transition") {
                    const fps = timeline.controller.composition.fps
                    const reach = Math.max(0, ((mouse.x + timeline.scrollX) / timeline.pps - next.start) * next.outward)
                                  * (next.dip ? 2 : 1)
                    const length = Math.min(5, Math.max(0.1, Math.round(reach * fps) / fps))
                    timeline.controller.dragValue(length)
                    timeline.bubble = { text: length.toFixed(2) + "s", x: mouse.x, y: mouse.y }
                    return
                }
                timeline.controller.drag((mouse.x + timeline.scrollX - next.contentX) / timeline.pps,
                                         timeline.rowAt(mouse.y) - next.row, 8 / timeline.pps)
                if (next.mode === "fadeIn" || next.mode === "fadeOut") {
                    const clips = timeline.controller.rows[next.row].clips
                    const clip = clips.find(c => c.id === next.id)
                    if (clip)
                        timeline.bubble = { text: clip[next.mode].toFixed(2) + "s", x: mouse.x, y: mouse.y }
                }
            }
            onReleased: {
                // A plain click on one clip of a larger selection narrows it to that clip.
                if (press && press.marquee) {
                    if (!press.dragging)
                        timeline.controller.playhead = press.time
                } else if (press && !press.scrub && !press.dragging && press.mode !== "key") {
                    timeline.controller.select(press.id, false)
                }
                finish()
            }
            onCanceled: finish()
            onDoubleClicked: mouse => {
                const found = hit(mouse.x, mouse.y)
                if (found && found.mode === "gain") {
                    press = null
                    timeline.controller.beginDrag("gain", found.clip.id)
                    timeline.controller.dragValue(0)
                    timeline.controller.endDrag()
                    return
                }
                if (found && found.clip.precompId !== "") {
                    press = null
                    timeline.controller.openComposition(found.clip.precompId)
                }
            }
            onWheel: wheel => {
                if (wheel.modifiers & Qt.ControlModifier) {
                    timeline.zoomBy(Math.pow(1.0015, wheel.angleDelta.y), wheel.x)
                    return
                }
                const sideways = wheel.angleDelta.x !== 0 ? wheel.angleDelta.x
                               : (wheel.modifiers & Qt.ShiftModifier) || timeline.maxScrollY <= 0 ? wheel.angleDelta.y : 0
                if (sideways !== 0)
                    timeline.scrollX = Math.max(0, Math.min(timeline.maxScrollX, timeline.scrollX - sideways))
                else
                    timeline.scrollY = Math.max(0, Math.min(timeline.maxScrollY, timeline.scrollY - wheel.angleDelta.y / 2))
            }
        }

        DropArea {
            anchors.fill: parent
            keys: ["moga/effect"]
            function clipUnder(x, y, type) {
                const found = pointer.hit(x, y)
                return found && timeline.controller.effectAccepts(type, found.clip.id) ? found.clip.id : ""
            }
            onPositionChanged: drag => timeline.effectTarget = clipUnder(drag.x, drag.y, drag.source.effect.type)
            onExited: timeline.effectTarget = ""
            onDropped: drop => {
                const item = drop.source.effect
                const id = clipUnder(drop.x, drop.y, item.type)
                timeline.effectTarget = ""
                if (id === "")
                    return
                // Deferred: applying rebuilds the rows this drag is over.
                const controller = timeline.controller
                Qt.callLater(() => controller.notify(controller.dropEffect(item.type, item.id, id)))
                drop.accept()
            }
        }
        DropArea {
            anchors.fill: parent
            keys: ["moga/asset"]
            onPositionChanged: drag => {
                const rows = timeline.controller.rows
                const row = timeline.rowAt(drag.y)
                if (row < 0 || row >= rows.length || !drag.source) {
                    timeline.dropOutline = null
                    return
                }
                const assetId = drag.source.assetId ?? ""
                const item = timeline.controller.media.find(m => m.id === assetId)
                const start = Math.max(0, (drag.x + timeline.scrollX) / timeline.pps)
                const duration = item && item.duration > 0 ? item.duration : 5
                timeline.dropOutline = { row: row, start: start, duration: duration }
            }
            onExited: timeline.dropOutline = null
            onDropped: drop => {
                timeline.dropOutline = null
                const rows = timeline.controller.rows
                const row = timeline.rowAt(drop.y)
                timeline.controller.addAssetToTimeline(drop.source.assetId, (drop.x + timeline.scrollX) / timeline.pps,
                                                       row >= 0 && row < rows.length ? rows[row].id : "")
                drop.accept()
            }
        }
    }

    // The panel a marker's flag opens (Mac MarkerPanel): its name and colour, and every marker to jump to.
    Popup {
        id: markerPanel
        objectName: "markerPanel"
        property string markerId: ""
        readonly property var marker: timeline.controller.markers.find(m => m.id === markerId) ?? null
        width: 270
        padding: 14
        modal: false
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onMarkerChanged: if (!marker && opened) close()
        onOpened: nameField.text = marker ? marker.name : ""
        onClosed: timeline.interacted()
        background: Rectangle { radius: 8; color: Theme.panel; border.color: Theme.line }
        contentItem: Column {
            spacing: 10
            Item {
                width: parent.width
                height: 14
                Text {
                    text: "MARKER"
                    color: Theme.faint
                    font.pixelSize: 10
                    font.letterSpacing: 1.2
                }
                Text {
                    anchors.right: parent.right
                    text: markerPanel.marker ? (timeline.controller.timeStyle, timeline.controller.timecode(markerPanel.marker.time)) : ""
                    color: Theme.faint
                    font.pixelSize: 10
                    font.family: Theme.mono
                }
            }
            TextField {
                id: nameField
                objectName: "markerName"
                width: parent.width
                height: 30
                color: Theme.text
                font.pixelSize: 12
                selectByMouse: true
                placeholderText: "Name"
                background: Rectangle { radius: 7; color: Theme.bg; border.color: nameField.activeFocus ? Theme.text : Theme.stroke }
                onEditingFinished: if (markerPanel.marker && text.trim() !== "" && text.trim() !== markerPanel.marker.name)
                    timeline.controller.renameMarker(markerPanel.markerId, text)
            }
            Row {
                spacing: 7
                height: 22
                Repeater {
                    model: ["white", "yellow", "green", "blue", "purple", "red"]
                    delegate: Rectangle {
                        id: tintDot
                        required property string modelData
                        objectName: "markerTint_" + modelData
                        readonly property bool on: markerPanel.marker?.tint === modelData
                        width: 22; height: 22; radius: 11
                        color: "transparent"
                        border.width: on ? 1.5 : 0
                        border.color: Theme.text
                        Rectangle { anchors.centerIn: parent; width: 15; height: 15; radius: 8; color: timeline.tintColors[tintDot.modelData] }
                        TapHandler { onTapped: timeline.controller.setMarkerTint(markerPanel.markerId, tintDot.modelData) }
                        ToolTip.visible: dotHover.hovered
                        ToolTip.text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                        HoverHandler { id: dotHover }
                    }
                }
                MogaButton {
                    objectName: "markerDelete"
                    text: "Delete"
                    onClicked: timeline.controller.removeMarker(markerPanel.markerId) // the panel closes when the marker goes
                }
            }
            Rectangle { visible: timeline.controller.markers.length > 1; width: parent.width; height: 1; color: Theme.line }
            ListView {
                id: markerList
                objectName: "markerList"
                visible: timeline.controller.markers.length > 1
                width: parent.width
                height: Math.min(timeline.controller.markers.length * 28, 196)
                clip: true
                spacing: 2
                model: timeline.controller.markers
                delegate: Rectangle {
                    id: entry
                    required property var modelData
                    readonly property bool current: modelData.id === markerPanel.markerId
                    width: markerList.width
                    height: 26
                    radius: 5
                    color: current || entryArea.containsMouse ? Theme.buttonHover : "transparent"
                    Rectangle { x: 6; anchors.verticalCenter: parent.verticalCenter; width: 7; height: 7; radius: 4; color: timeline.tintColors[entry.modelData.tint] ?? timeline.tintColors.yellow }
                    Text {
                        x: 21
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - 100
                        text: entry.modelData.name
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: entry.current ? Theme.text : Theme.dim
                        font.pixelSize: 12
                    }
                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        text: (timeline.controller.timeStyle, timeline.controller.timecode(entry.modelData.time))
                        color: Theme.faint
                        font.pixelSize: 10
                        font.family: Theme.mono
                    }
                    MouseArea {
                        id: entryArea
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: {
                            timeline.controller.jumpToMarker(entry.modelData.id)
                            markerPanel.markerId = entry.modelData.id
                            nameField.text = entry.modelData.name
                        }
                    }
                }
            }
        }
    }

    // The transition at one end of a clip (Mac transitionMenu); off where no clip touches it.
    component TransitionMenu: MogaMenu {
        id: transitionMenu
        property var end // {clip, kind} of the clip the transition leads into
        enabled: end !== undefined
        height: Math.min(implicitHeight, 420)
        Repeater {
            model: ["None"].concat(Theme.transitionNames)
            delegate: MogaMenuItem {
                required property string modelData
                required property int index
                readonly property string kind: index === 0 ? "" : Theme.transitionKinds[index - 1]
                text: modelData
                checkable: true
                checked: transitionMenu.end !== undefined && transitionMenu.end.kind === kind
                onTriggered: timeline.controller.setTransitionInto(transitionMenu.end.clip, kind)
            }
        }
    }

    Menu {
        id: clipMenu
        objectName: "clipMenu"
        property var ends: ({}) // the cuts of the clip it opened on
        MenuItem {
            text: "Split at Playhead"
            onTriggered: timeline.controller.splitAtPlayhead()
        }
        MenuItem {
            text: "Duplicate"
            onTriggered: timeline.controller.duplicateSelection()
        }
        MenuItem {
            text: "Pre-compose Selected…"
            onTriggered: timeline.controller.precomposeSelection()
        }
        MenuSeparator {}
        TransitionMenu {
            objectName: "transitionInMenu"
            title: "Transition In"
            end: clipMenu.ends.in
        }
        TransitionMenu {
            objectName: "transitionOutMenu"
            title: "Transition Out"
            end: clipMenu.ends.out
        }
        MenuSeparator {}
        MenuItem {
            text: "Delete"
            onTriggered: timeline.controller.deleteSelection(false)
        }
        MenuItem {
            text: "Ripple Delete"
            onTriggered: timeline.controller.deleteSelection(true)
        }
    }

    Menu {
        id: laneMenu
        readonly property var audioTracks: timeline.controller.rows.filter(t => t.kind === "audio")
        readonly property var audio: audioTracks.find(t => t.id === trackId)
        Menu {
            id: duckMenu
            title: "Duck Under"
            enabled: !!laneMenu.audio && !laneMenu.audio.locked
            function choose(voice, db) {
                if (laneMenu.audio) timeline.controller.setDucking(laneMenu.trackId, voice, db)
            }
            MenuItem {
                text: "None"
                checkable: true
                checked: !laneMenu.audio?.duckUnder
                onTriggered: duckMenu.choose("", laneMenu.audio.duckDB)
            }
            Instantiator {
                model: laneMenu.audioTracks.filter(t => t.id !== laneMenu.trackId)
                delegate: MenuItem {
                    required property var modelData
                    text: modelData.label
                    checkable: true
                    checked: laneMenu.audio?.duckUnder === modelData.id
                    onTriggered: {
                        const id = modelData.id, db = laneMenu.audio.duckDB
                        const target = laneMenu.trackId
                        Qt.callLater(() => timeline.controller.setDucking(target, id, db))
                    }
                }
                onObjectAdded: (index, object) => duckMenu.insertItem(1 + index, object)
                onObjectRemoved: (index, object) => duckMenu.removeItem(object)
            }
            MenuSeparator {}
            component Amount: MenuItem {
                required property int db
                text: "Down " + db + " dB"
                checkable: true
                checked: laneMenu.audio?.duckDB === -db
                onTriggered: duckMenu.choose(laneMenu.audio.duckUnder, -db)
            }
            Amount { db: 6 }
            Amount { db: 12 }
            Amount { db: 18 }
            Amount { db: 24 }
        }
        property string trackId
        property real gapTime: -1 // the lane time clicked; -1 from a track header
        MenuItem {
            text: "Delete Gap"
            // trackId and gapTime are read first so the binding follows them.
            enabled: laneMenu.trackId !== "" && laneMenu.gapTime >= 0
                     && laneMenu.visible && timeline.controller.hasGapAt(laneMenu.trackId, laneMenu.gapTime)
            onTriggered: timeline.controller.deleteGap(laneMenu.trackId, laneMenu.gapTime)
        }
        MenuItem {
            text: "Close All Gaps on Track"
            enabled: laneMenu.trackId !== ""
            onTriggered: timeline.controller.closeTrackGaps(laneMenu.trackId)
        }
        MenuSeparator {}
        MenuItem {
            text: "Add Video Track"
            onTriggered: timeline.controller.addTrack("video")
        }
        MenuItem {
            text: "Add Audio Track"
            onTriggered: timeline.controller.addTrack("audio")
        }
        MenuSeparator {}
        MenuItem {
            text: "Delete Track"
            enabled: laneMenu.trackId !== ""
            onTriggered: timeline.controller.removeTrack(laneMenu.trackId)
        }
    }

    ScrollBar {
        x: timeline.headerWidth + 1
        anchors.bottom: parent.bottom
        width: timeline.laneWidth
        height: 10
        orientation: Qt.Horizontal
        policy: ScrollBar.AlwaysOn
        visible: timeline.maxScrollX > 0
        size: timeline.laneWidth / timeline.contentWidth
        position: timeline.scrollX / timeline.contentWidth
        onPositionChanged: if (pressed) timeline.scrollX = position * timeline.contentWidth
    }
}
