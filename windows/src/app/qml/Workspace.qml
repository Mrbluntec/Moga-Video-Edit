import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Item {
    id: root
    required property var host
    readonly property alias viewer: viewer
    readonly property alias timeline: timeline
    signal importRequested()
    signal renameRequested(string compId, string name)

    // The Mac's five presets, in its order (WorkspacePreset).
    readonly property var workspaces: [
        { key: "editing", name: "Editing" },
        { key: "motion", name: "Motion / 3D" },
        { key: "color", name: "Color" },
        { key: "audio", name: "Audio" },
        { key: "premiere", name: "Premiere Dual" }
    ]
    property string current: "editing"
    property var layout: ({left: ["media", "effects", "textShape", "color"], center: ["program", "source"], right: ["inspector", "info"]})
    property bool dual: false
    readonly property bool compactWidth: width < 830
    readonly property bool compactHeight: height < 450

    // Per preset: panels per dock (WorkspaceLayout.apply), and library width, inspector width and timeline
    // height in pixels (WorkspaceLayout.sizes).
    readonly property var presets: ({
        editing:  { layout: {left: ["media", "effects", "textShape", "color"], center: ["program", "source"], right: ["inspector", "info"]}, dual: false, media: true, inspector: true, timeline: 430, left: 270, right: 300, center: "program" },
        premiere: { layout: {left: ["media", "effects", "textShape"], center: ["source", "program"], right: ["inspector"]}, dual: true, media: true, inspector: true, timeline: 300, left: 230, right: 270, center: "program" },
        motion:   { layout: {left: ["effects", "textShape", "media"], center: ["program"], right: ["inspector", "info"]}, dual: false, media: true, inspector: true, timeline: 500, left: 270, right: 340, center: "program" },
        color:    { layout: {left: ["color", "media"], center: ["program", "source"], right: ["inspector", "info"]}, dual: false, media: true, inspector: true, timeline: 260, left: 310, right: 390, center: "program" },
        audio:    { layout: {left: ["media", "effects"], center: ["program", "source"], right: ["inspector"]}, dual: false, media: true, inspector: true, timeline: 520, left: 230, right: 290, center: "program" }
    })

    function sizeTo(p) {
        leftDock.SplitView.preferredWidth = p.left
        rightDock.SplitView.preferredWidth = p.right
        timeline.SplitView.preferredHeight = p.timeline
    }

    // Window menu: brings a panel to the front, wherever it lives (or adds it to the left dock).
    function showPanel(key) {
        const d = dockFor(key)
        if (!d.panels.includes(key)) {
            move(key, "left")
            return
        }
        d.current = key
        if (d === leftDock) host.mediaShown = true
        if (d === rightDock) host.inspectorShown = true
        save()
        host.focusBack()
    }

    function applyPreset(key) {
        const p = presets[key] ?? presets.editing
        current = presets[key] ? key : "editing"
        host.mediaShown = p.media
        host.inspectorShown = p.inspector
        layout = JSON.parse(JSON.stringify(p.layout))
        leftDock.current = layout.left[0] ?? ""
        center.current = p.center
        rightDock.current = layout.right[0] ?? ""
        dual = p.dual
        sizeTo(p)
        save()
        host.focusBack()
    }

    // The workspace and its panels are kept between runs, like the Mac's.
    function save() {
        host.controller.setPref("workspace", JSON.stringify({
            key: current, layout: layout, dual: dual, media: host.mediaShown, inspector: host.inspectorShown,
            left: leftDock.current, center: center.current, right: rightDock.current,
            leftWidth: Math.round(leftDock.width), rightWidth: Math.round(rightDock.width)
        }))
    }
    function restore() {
        const text = host.controller.pref("workspace", "")
        if (!text)
            return
        try {
            const w = JSON.parse(text)
            if (!w.layout || !w.layout.left || !w.layout.center || !w.layout.right)
                return
            current = presets[w.key] ? w.key : "editing"
            layout = w.layout
            dual = !!w.dual
            host.mediaShown = !!w.media
            host.inspectorShown = !!w.inspector
            leftDock.current = w.left ?? ""
            center.current = w.center ?? "program"
            rightDock.current = w.right ?? ""
            if (w.leftWidth > 150) leftDock.SplitView.preferredWidth = w.leftWidth
            if (w.rightWidth > 200) rightDock.SplitView.preferredWidth = w.rightWidth
        } catch (e) {
        }
    }
    Component.onCompleted: restore()

    function dockFor(key) {
        if (host.viewerOnly && key === "program") return center
        if (layout.left.includes(key)) return leftDock
        if (layout.right.includes(key)) return rightDock
        return center
    }

    function move(key, target) {
        const next = {}
        for (const d of [leftDock, center, rightDock]) {
            const list = layout[d.side].filter(k => k !== key)
            if (target === d.side) {
                list.push(key)
                d.current = key
            } else if (d.current === key) {
                d.current = list[0] ?? ""
            }
            next[d.side] = list
        }
        layout = next
        if (target === "left") host.mediaShown = true
        if (target === "right") host.inspectorShown = true
        save()
        host.focusBack()
    }

    function showSource(asset) {
        sourceMonitor.assetId = asset
        const d = dockFor("source")
        if (!d.visible || !d.panels.includes("source")) move("source", "center")
        else d.current = "source"
    }

    component Dock: DockArea {
        controller: root.host.controller
        panels: root.layout[side] ?? []
        titles: ({media:"Media", effects:"Effects", textShape:"Text & Shapes", color:"Color", source:"Source", program:"Program", inspector:"Inspector", info:"Info"})
        dual: side === "center" && root.dual
        onPicked: key => { current = key; root.host.focusBack() }
        onMoveRequested: (key, to) => root.move(key, to)
        onCloseRequested: key => root.move(key, "")
        onAddRequested: key => root.move(key, side)
        onDualToggled: { root.dual = !root.dual; current = "program"; root.save() }
    }

    component Slot: Item {
        required property string panelKey
        readonly property var dock: root.dockFor(panelKey)
        readonly property var area: dock.slot(panelKey)
        parent: dock.body
        visible: area.shown
        x: area.x
        width: Math.max(0, area.width)
        height: dock.body.height
        clip: true
    }

    SplitView {
        anchors.fill: parent
        orientation: Qt.Vertical
        handle: SplitHandleLine { vertical: true }
        SplitView {
            SplitView.fillHeight: true
            SplitView.minimumHeight: root.compactHeight ? Math.min(180, Math.round(root.height * 0.46)) : 240
            handle: SplitHandleLine {}
            Dock {
                id: leftDock
                objectName: "mediaDock"
                side: "left"
                current: "media"
                visible: root.host.mediaShown && !root.host.viewerOnly
                SplitView.preferredWidth: 270
                SplitView.minimumWidth: root.compactWidth ? Math.min(190, Math.round(root.width * 0.23)) : 190
                SplitView.maximumWidth: 440
            }
            Dock {
                id: center
                objectName: "programDock"
                side: "center"
                current: "program"
                bare: root.host.viewerOnly
                SplitView.fillWidth: true
                SplitView.minimumWidth: root.compactWidth ? Math.min(360, Math.round(root.width * 0.34)) : 360
            }
            Dock {
                id: rightDock
                objectName: "inspectorDock"
                side: "right"
                current: "inspector"
                visible: root.host.inspectorShown && !root.host.viewerOnly
                SplitView.preferredWidth: 300
                SplitView.minimumWidth: root.compactWidth ? Math.min(250, Math.round(root.width * 0.34)) : 250
                SplitView.maximumWidth: 500
            }
        }
        TimelinePanel {
            id: timeline
            SplitView.preferredHeight: Math.min(430, Math.round(root.host.height * 0.44))
            SplitView.minimumHeight: root.compactHeight ? Math.min(150, Math.round(root.height * 0.40)) : 170
            SplitView.maximumHeight: root.compactHeight ? Math.max(0, Math.round(root.height * 0.54))
                                                        : Math.max(170, root.host.height - 300)
            visible: !root.host.viewerOnly
            controller: root.host.controller
            penActive: root.host.penTool
            onPenToggled: root.host.penTool = !root.host.penTool
            onInteracted: root.host.focusBack()
            onRenameRequested: (compId, name) => root.renameRequested(compId, name)
        }
    }

    Slot {
        panelKey: "media"
        ProjectPanel {
            anchors.fill: parent
            headerShown: false
            controller: root.host.controller
            onImportRequested: root.importRequested()
            onPreviewRequested: assetId => root.showSource(assetId)
            onEditingDone: root.host.focusBack()
            onAssetDragged: (assetId, name, position) => {
                const p = root.mapFromItem(null, position.x, position.y)
                ghost.effect = null
                ghost.assetId = assetId
                ghost.label = name
                ghost.x = p.x
                ghost.y = p.y
                ghost.active = true
            }
            onAssetDropped: {
                ghost.Drag.drop()
                ghost.active = false
            }
        }
    }
    Slot {
        panelKey: "effects"
        ToolPanel {
            anchors.fill: parent
            mode: "effects"
            controller: root.host.controller
            onEditingDone: root.host.focusBack()
            onItemDragged: (item, position) => root.dragItem(item, position)
            onItemDropped: root.dropItem()
        }
    }
    Slot {
        panelKey: "textShape"
        ToolPanel {
            anchors.fill: parent
            mode: "textShape"
            controller: root.host.controller
            onEditingDone: root.host.focusBack()
            onItemDragged: (item, position) => root.dragItem(item, position)
            onItemDropped: root.dropItem()
        }
    }
    Slot {
        panelKey: "color"
        ToolPanel {
            anchors.fill: parent
            mode: "color"
            controller: root.host.controller
            onEditingDone: root.host.focusBack()
            onItemDragged: (item, position) => root.dragItem(item, position)
            onItemDropped: root.dropItem()
        }
    }
    Slot {
        panelKey: "program"
        CompositionPanel {
            id: viewer
            anchors.fill: parent
            headerShown: false
            controller: root.host.controller
            fullScreen: root.host.viewerOnly
            penTool: root.host.penTool
            onPenToolToggled: root.host.penTool = !root.host.penTool
            onImportRequested: root.importRequested()
            onFullScreenRequested: root.host.toggleViewerOnly()
            onEditingDone: root.host.focusBack()
        }
    }
    Slot {
        panelKey: "source"
        SourceMonitor {
            id: sourceMonitor
            anchors.fill: parent
            headerShown: false
            controller: root.host.controller
        }
    }
    Slot {
        panelKey: "inspector"
        InspectorPanel {
            anchors.fill: parent
            headerShown: false
            controller: root.host.controller
            onEditingDone: root.host.focusBack()
        }
    }
    function dragItem(item, position) {
        const p = root.mapFromItem(null, position.x, position.y)
        ghost.effect = item
        ghost.label = item.name
        ghost.x = p.x
        ghost.y = p.y
        ghost.active = true
    }
    function dropItem() {
        ghost.Drag.drop()
        ghost.active = false
    }
    Rectangle {
        id: ghost
        property var effect: null // the panel item being dragged; null while a media asset is
        property string assetId
        property string label
        property bool active: false
        visible: active
        width: ghostText.implicitWidth + 16
        height: 24
        radius: 4
        color: Theme.clipVideo
        border.color: Theme.accent
        opacity: 0.85
        z: 100
        Drag.active: active
        Drag.keys: effect ? ["moga/effect"] : ["moga/asset"]
        Text {
            id: ghostText
            anchors.centerIn: parent
            text: ghost.label
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: 11
        }
    }
}

