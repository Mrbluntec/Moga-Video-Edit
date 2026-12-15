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

    readonly property var workspaces: [
        { key: "editing", name: "Editing" },
        { key: "review", name: "Source & Program" },
        { key: "inspect", name: "Inspection" }
    ]
    property var layout: ({left: ["media"], center: ["program", "source"], right: ["inspector", "info"]})
    property bool dual: false

    function applyPreset(key) {
        host.mediaShown = key !== "inspect"
        host.inspectorShown = key !== "review"
        layout = {left: ["media"], center: ["program", "source"], right: ["inspector", "info"]}
        leftDock.current = "media"
        center.current = "program"
        rightDock.current = "inspector"
        dual = key === "review"
        host.focusBack()
    }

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
        titles: ({media:"Media", source:"Source", program:"Program", inspector:"Inspector", info:"Info"})
        dual: side === "center" && root.dual
        onPicked: key => { current = key; root.host.focusBack() }
        onMoveRequested: (key, to) => root.move(key, to)
        onCloseRequested: key => root.move(key, "")
        onAddRequested: key => root.move(key, side)
        onDualToggled: { root.dual = !root.dual; current = "program" }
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
            SplitView.minimumHeight: 240
            handle: SplitHandleLine {}
            Dock {
                id: leftDock
                side: "left"
                current: "media"
                visible: root.host.mediaShown && !root.host.viewerOnly
                SplitView.preferredWidth: 270
                SplitView.minimumWidth: 190
                SplitView.maximumWidth: 440
            }
            Dock {
                id: center
                side: "center"
                current: "program"
                bare: root.host.viewerOnly
                SplitView.fillWidth: true
                SplitView.minimumWidth: 360
            }
            Dock {
                id: rightDock
                side: "right"
                current: "inspector"
                visible: root.host.inspectorShown && !root.host.viewerOnly
                SplitView.preferredWidth: 300
                SplitView.minimumWidth: 250
                SplitView.maximumWidth: 500
            }
        }
        TimelinePanel {
            id: timeline
            SplitView.preferredHeight: Math.min(430, Math.round(root.host.height * 0.44))
            SplitView.minimumHeight: 170
            SplitView.maximumHeight: Math.max(170, root.host.height - 300)
            visible: !root.host.viewerOnly
            controller: root.host.controller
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
        panelKey: "program"
        CompositionPanel {
            id: viewer
            anchors.fill: parent
            headerShown: false
            controller: root.host.controller
            fullScreen: root.host.viewerOnly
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
    Rectangle {
        id: ghost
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
        Drag.keys: ["moga/asset"]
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

