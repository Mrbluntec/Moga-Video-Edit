import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import MogaVideoEdit

PanelFrame {
    id: panel
    required property var controller
    title: "Media"

    signal previewRequested(string assetId)
    signal importRequested
    signal editingDone
    signal assetDragged(string assetId, string name, point scenePosition)
    signal assetDropped

    // Thumbnails or list; the list can be sorted by its columns.
    property bool grid: true
    // Hover scrubbing: the thumbnail under the pointer shows the footage at the pointer's position.
    property string skimId: ""
    property real skimFraction: 0
    readonly property bool skimmerOn: { controller.prefsRevision; return controller.pref("skimmer", true) !== false }
    onGridChanged: controller.setPref("mediaView", grid ? "grid" : "list")
    Component.onCompleted: grid = controller.pref("mediaView", "grid") !== "list"
    Connections {
        target: panel.controller
        function onPrefsChanged() { panel.grid = panel.controller.pref("mediaView", "grid") !== "list" }
    }
    property string sortKey: ""
    property bool ascending: true
    property var picked: ({})
    property int anchorIndex: -1
    property var menuAsset: null
    property string folderFilter: ""
    property string subFilter: "" // folder inside the linked one (relative, '/' separated); "" = the whole folder
    readonly property var activeFolder: controller.linkedFolders.find(folder => folder.path === folderFilter) || null

    // The linked folders and the subfolders inside them (from the files in the library), flat and
    // indented for the menu: the Mac's nested media tree.
    function folderMenuItems() {
        const media = controller.media // read so the list follows the library
        void media
        const items = []
        for (const folder of controller.linkedFolders) {
            items.push({ label: folder.name, root: folder.path, rel: "", depth: 0, missing: folder.missing })
            for (const sub of controller.mediaSubfolders(folder.path))
                items.push({ label: sub.name + "  (" + sub.count + ")", root: folder.path, rel: sub.rel,
                             depth: sub.depth + 1, missing: false })
        }
        return items
    }

    readonly property var shown: {
        const needle = search.text.trim().toLowerCase()
        const items = controller.media.filter(m => (!activeFolder || m.folder === activeFolder.path)
                                                   && (!subFilter || m.subfolder === subFilter
                                                       || (!!m.subfolder && m.subfolder.startsWith(subFilter + "/")))
                                                   && (!needle || m.name.toLowerCase().includes(needle)))
        if (!grid && sortKey !== "") {
            const value = m => sortKey === "name" ? m.name.toLowerCase()
                             : sortKey === "duration" ? m.duration
                             : sortKey === "size" ? m.width * m.height : m.fps
            items.sort((a, b) => {
                const x = value(a), y = value(b)
                return (x < y ? -1 : x > y ? 1 : 0) * (ascending ? 1 : -1)
            })
        }
        return items
    }
    readonly property int pickedCount: shown.filter(m => picked[m.id]).length
    readonly property bool showDuration: width >= 330
    readonly property bool showSize: width >= 420
    readonly property bool showFps: width >= 500

    onShownChanged: {
        // Whatever left the list (deleted, filtered out) is no longer picked.
        const keep = {}
        for (const m of shown)
            if (picked[m.id])
                keep[m.id] = true
        picked = keep
    }

    function clock(seconds) {
        const s = Math.round(seconds)
        return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0")
    }
    function thumbSource(m) {
        if (m.offline || !["video", "image"].includes(m.kind))
            return ""
        return "image://thumb/" + m.kind + "/" + m.duration + "/"
            + Qt.btoa(encodeURIComponent(m.url.toString())).replace(/\//g, "_")
    }
    function skimSource(m) {
        const step = Math.round(skimFraction * 24) / 24
        return "image://skim/" + Math.min(m.duration, step * m.duration).toFixed(2) + "/"
            + Qt.btoa(encodeURIComponent(m.url.toString())).replace(/\//g, "_")
    }
    function pick(index, modifiers) {
        const id = shown[index].id
        const next = (modifiers & Qt.ControlModifier) ? Object.assign({}, picked) : ({})
        if ((modifiers & Qt.ShiftModifier) && anchorIndex >= 0) {
            for (let i = Math.min(anchorIndex, index); i <= Math.max(anchorIndex, index); ++i)
                next[shown[i].id] = true
        } else if ((modifiers & Qt.ControlModifier) && next[id]) {
            delete next[id]
            anchorIndex = index
        } else {
            next[id] = true
            anchorIndex = index
        }
        picked = next
    }
    // What a menu acts on: the picked items when the one clicked is among them, else just that one.
    function targets() {
        if (menuAsset && picked[menuAsset.id])
            return shown.filter(m => picked[m.id]).map(m => m.id)
        return menuAsset ? [menuAsset.id] : []
    }
    function removeTargets() {
        const ids = targets()
        if (ids.length === 0)
            return
        if (controller.clipsUsing(ids) > 0) {
            confirmDelete.ids = ids
            confirmDelete.open()
        } else {
            Qt.callLater(() => controller.removeAssets(ids))
        }
    }
    function openMenu(m, index) {
        if (!picked[m.id])
            pick(index, Qt.NoModifier)
        menuAsset = m
        itemMenu.popup()
    }

    component ItemArea: MouseArea {
        id: area
        required property var asset
        required property int index
        anchors.fill: parent
        hoverEnabled: true
        preventStealing: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        property point origin
        property bool dragging: false
        onPressed: mouse => {
            origin = Qt.point(mouse.x, mouse.y)
            dragging = false
            if (mouse.button === Qt.RightButton)
                panel.openMenu(asset, index)
            else if (!panel.picked[asset.id] || mouse.modifiers)
                panel.pick(index, mouse.modifiers)
        }
        onExited: if (panel.skimId === asset.id) panel.skimId = ""
        onPositionChanged: mouse => {
            if (!(pressedButtons & Qt.LeftButton)) {
                if (panel.skimmerOn && panel.grid && asset.kind === "video" && !asset.offline && asset.duration > 0) {
                    panel.skimId = asset.id
                    panel.skimFraction = Math.max(0, Math.min(1, (mouse.x - 4) / Math.max(1, width - 8)))
                }
                return
            }
            if (!dragging && Math.abs(mouse.x - origin.x) + Math.abs(mouse.y - origin.y) > 8)
                dragging = true
            if (dragging)
                panel.assetDragged(asset.id, asset.name, mapToItem(null, mouse.x, mouse.y))
        }
        onReleased: {
            if (dragging)
                panel.assetDropped()
            dragging = false
        }
        onClicked: mouse => {
            if (mouse.button === Qt.LeftButton && !mouse.modifiers && !dragging)
                panel.pick(index, Qt.NoModifier)
        }
        onDoubleClicked: mouse => {
            if (mouse.button === Qt.LeftButton && !asset.offline)
                panel.previewRequested(asset.id)
        }
    }

    component Thumb: Rectangle {
        id: thumb
        required property var asset
        radius: 6
        clip: true
        color: asset.offline ? Theme.offline : asset.kind === "audio" ? Theme.clipAudio : Theme.clipVideo
        Text {
            anchors.centerIn: parent
            text: ({ video: "VID", audio: "AUD", image: "IMG", model3D: "3D" })[thumb.asset.kind] ?? "?"
            color: Theme.text
            font.pixelSize: 9
            font.bold: true
        }
        Image {
            anchors.fill: parent
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            sourceSize: Qt.size(192, 108)
            source: panel.thumbSource(thumb.asset)
        }
        Image {
            objectName: "skimFrame"
            anchors.fill: parent
            visible: panel.skimId === thumb.asset.id
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: false
            source: visible ? panel.skimSource(thumb.asset) : ""
            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width * panel.skimFraction
                height: 2
                color: Theme.accent
            }
        }
        Rectangle {
            visible: panel.controller.proxied.includes(thumb.asset.id)
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.margins: 3
            width: 14
            height: 14
            radius: 3
            color: Theme.accent
            Text { anchors.centerIn: parent; text: "P"; color: Theme.accentText; font.pixelSize: 9; font.bold: true }
        }
    }

    Item {
        id: header
        width: parent.width
        height: folderPicker.visible ? 76 : 44
        Text {
            x: 10
            y: (44 - height) / 2
            text: "MEDIA"
            color: Theme.faint
            font.pixelSize: 10
            font.weight: Font.DemiBold
            font.letterSpacing: 1.6
        }
        Row {
            anchors.right: parent.right
            anchors.rightMargin: 8
            y: (44 - height) / 2
            spacing: 4
            IconButton { glyph: panel.grid ? "list" : "grid"; tip: panel.grid ? "View as List" : "View as Thumbnails"; onClicked: panel.grid = !panel.grid }
            IconButton { glyph: "textT"; tip: "Add Text"; onClicked: panel.controller.addTitle() }
            IconButton { glyph: "solid"; tip: "Add Solid"; onClicked: panel.controller.addSolid() }
            IconButton { glyph: "import"; tip: "Import Media (Ctrl+I)"; onClicked: panel.importRequested() }
        }
        MogaButton {
            id: folderPicker
            objectName: "linkedFolderPicker"
            x: 8
            y: 42
            width: parent.width - 16
            visible: panel.controller.linkedFolders.length > 0
            text: panel.activeFolder
                  ? panel.activeFolder.name + (panel.subFilter ? " / " + panel.subFilter.split("/").join(" / ") : "")
                  : "All Media"
            contentItem: Text {
                text: folderPicker.text
                color: Theme.text
                font: folderPicker.font
                elide: Text.ElideRight
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
            ToolTip.visible: hovered && !!panel.activeFolder
            ToolTip.text: panel.activeFolder ? panel.activeFolder.path : ""
            onClicked: foldersMenu.popup(0, height + 2)
            MogaMenu {
                id: foldersMenu
                MogaMenuItem {
                    text: "All Media"
                    onTriggered: { panel.folderFilter = ""; panel.subFilter = "" }
                }
                Repeater {
                    model: panel.folderMenuItems()
                    delegate: MogaMenuItem {
                        required property var modelData
                        text: "    ".repeat(modelData.depth ?? 0) + modelData.label.replace(/&/g, "&&")
                              + (modelData.missing ? " (Offline)" : "")
                        checkable: true
                        checked: panel.folderFilter === modelData.root && panel.subFilter === modelData.rel
                        onTriggered: { panel.folderFilter = modelData.root; panel.subFilter = modelData.rel }
                    }
                }
                MogaSeparator {}
                MogaMenuItem { text: "Link Folder…"; onTriggered: panel.chooseFolder("") }
                MogaMenuItem {
                    text: "Reload Folder"
                    enabled: !!panel.activeFolder
                    onTriggered: panel.controller.reloadFolder(panel.activeFolder.path)
                }
                MogaMenuItem {
                    text: "Relink Folder…"
                    enabled: !!panel.activeFolder
                    onTriggered: panel.chooseFolder(panel.activeFolder.path)
                }
                MogaMenuItem {
                    text: "Unlink Folder"
                    enabled: !!panel.activeFolder
                    onTriggered: panel.controller.removeFolder(panel.activeFolder.path)
                }
            }
        }
    }

    TextField {
        id: search
        visible: panel.controller.media.length > 0
        x: 8
        y: header.height
        width: parent.width - 16
        height: 26
        topPadding: 0
        bottomPadding: 0
        leftPadding: 8
        verticalAlignment: TextInput.AlignVCenter
        placeholderText: "Search media"
        focusPolicy: Qt.ClickFocus
        color: Theme.text
        font.pixelSize: 11
        background: Rectangle {
            radius: 7
            color: Theme.field
            border.color: search.activeFocus ? Theme.accent : Theme.stroke
        }
        Keys.onEscapePressed: {
            text = ""
            panel.editingDone()
        }
        onAccepted: panel.editingDone()
    }

    // List column titles, the way the Mac list has them; a click sorts, a second one reverses.
    Row {
        id: columns
        visible: !panel.grid && panel.controller.media.length > 0
        x: 8
        y: header.height + search.height + 4
        width: parent.width - 16
        height: visible ? 20 : 0
        component Title: Text {
            id: title
            required property string key
            property alias label: title.text
            height: 20
            verticalAlignment: Text.AlignVCenter
            color: panel.sortKey === key ? Theme.accent : Theme.faint
            font.pixelSize: 10
            font.weight: Font.DemiBold
            MouseArea {
                anchors.fill: parent
                onClicked: {
                    if (panel.sortKey !== title.key) {
                        panel.sortKey = title.key
                        panel.ascending = true
                    } else if (panel.ascending) {
                        panel.ascending = false
                    } else {
                        panel.sortKey = ""
                    }
                }
            }
        }
        Title { key: "name"; label: "Name" + (panel.sortKey === "name" ? (panel.ascending ? " ▲" : " ▼") : "")
                width: parent.width - (panel.showDuration ? 56 : 0) - (panel.showSize ? 84 : 0) - (panel.showFps ? 44 : 0) }
        Title { key: "duration"; visible: panel.showDuration; width: 56; horizontalAlignment: Text.AlignRight
                label: "Duration" + (panel.sortKey === "duration" ? (panel.ascending ? " ▲" : " ▼") : "") }
        Title { key: "size"; visible: panel.showSize; width: 84; horizontalAlignment: Text.AlignRight
                label: "Size" + (panel.sortKey === "size" ? (panel.ascending ? " ▲" : " ▼") : "") }
        Title { key: "fps"; visible: panel.showFps; width: 44; horizontalAlignment: Text.AlignRight
                label: "FPS" + (panel.sortKey === "fps" ? (panel.ascending ? " ▲" : " ▼") : "") }
    }

    // Behind the lists: the menu of the panel itself.
    MouseArea {
        anchors.fill: parent
        anchors.topMargin: header.height + search.height + 6
        acceptedButtons: Qt.RightButton | Qt.LeftButton
        onPressed: mouse => {
            if (mouse.button === Qt.RightButton)
                panelMenu.popup()
            else
                panel.picked = ({})
        }
    }
    MogaMenu {
        id: panelMenu
        MogaMenuItem { text: "Add Text"; onTriggered: panel.controller.addTitle() }
        MogaMenuItem { text: "Add Solid"; onTriggered: panel.controller.addSolid() }
        MogaMenuItem { text: "Import Media…"; keys: "Ctrl+I"; onTriggered: panel.importRequested() }
        MogaMenuItem { text: "Link Folder…"; onTriggered: panel.chooseFolder("") }
        MogaSeparator {}
        MogaMenuItem { text: "View as Thumbnails"; checkable: true; checked: panel.grid; onTriggered: panel.grid = true }
        MogaMenuItem { text: "View as List"; checkable: true; checked: !panel.grid; onTriggered: panel.grid = false }
    }
    MogaMenu {
        id: itemMenu
        MogaMenuItem {
            text: "Open in Source Monitor"
            enabled: panel.menuAsset && !panel.menuAsset.offline
            onTriggered: panel.previewRequested(panel.menuAsset.id)
        }
        MogaMenuItem {
            text: "Add to Timeline"
            enabled: panel.menuAsset && !panel.menuAsset.offline
            onTriggered: panel.controller.addAssetToTimeline(panel.menuAsset.id, panel.controller.playhead)
        }
        MogaMenuItem {
            text: "Make Proxy"
            enabled: panel.menuAsset && panel.menuAsset.kind === "video" && !panel.menuAsset.offline
                     && !panel.controller.proxiesBusy
                     && panel.targets().some(id => !panel.controller.hasProxy(id))
            onTriggered: panel.controller.makeProxies(panel.targets())
        }
        MogaMenuItem {
            text: "Reload from Disk"
            enabled: panel.menuAsset
            onTriggered: panel.controller.reloadAssets(panel.targets())
        }
        MogaMenuItem {
            text: "Match Sequence to Clip"
            enabled: panel.menuAsset && panel.menuAsset.width > 0 && panel.pickedCount <= 1
            onTriggered: panel.controller.matchSequenceTo(panel.menuAsset.id)
        }
        MogaSeparator {}
        MogaMenuItem {
            text: "Locate…"
            enabled: panel.menuAsset && panel.pickedCount <= 1
            onTriggered: locateFile.open()
        }
        MogaMenuItem {
            text: "Show in Explorer"
            enabled: panel.menuAsset && !panel.menuAsset.offline && panel.pickedCount <= 1
            onTriggered: panel.controller.revealAsset(panel.menuAsset.id)
        }
        MogaSeparator {}
        MogaMenuItem {
            text: panel.pickedCount > 1 ? "Delete (" + panel.pickedCount + " Items)" : "Delete"
            onTriggered: panel.removeTargets()
        }
    }
    function chooseFolder(path) {
        linkedFolderDialog.previousPath = path
        linkedFolderDialog.context = panel.controller.documentContext()
        linkedFolderDialog.open()
    }
    FolderDialog {
        id: linkedFolderDialog
        property string previousPath: ""
        property string context: ""
        title: previousPath ? "Relink Media Folder" : "Link Media Folder"
        currentFolder: panel.controller.folderUrl
        onAccepted: {
            if (context !== panel.controller.documentContext())
                return
            if (previousPath)
                panel.controller.relinkFolder(previousPath, selectedFolder)
            else
                panel.controller.linkFolder(selectedFolder)
        }
    }
    FileDialog {
        id: locateFile
        title: "Locate Media"
        onAccepted: if (panel.menuAsset) panel.controller.relinkAsset(panel.menuAsset.id, selectedFile)
    }
    Dialog {
        id: confirmDelete
        property var ids: []
        readonly property int uses: panel.controller.clipsUsing(ids)
        anchors.centerIn: Overlay.overlay
        modal: true
        title: "Delete Media"
        footer: DialogFooter { target: confirmDelete; acceptText: "Delete" }
        contentItem: Item {
            implicitWidth: 300
            implicitHeight: note.implicitHeight
            Text {
                id: note
                width: parent.width
                wrapMode: Text.WordWrap
                color: Theme.text
                font.pixelSize: 12
                text: (confirmDelete.ids.length > 1 ? confirmDelete.ids.length + " files are" : "This file is") + " used by "
                    + confirmDelete.uses + (confirmDelete.uses === 1 ? " clip" : " clips")
                    + ". Deleting removes those clips too. You can undo it."
            }
        }
        onAccepted: {
            const controller = panel.controller, ids = confirmDelete.ids
            Qt.callLater(() => controller.removeAssets(ids))
        }
    }

    Column {
        anchors.centerIn: parent
        width: parent.width - 32
        spacing: 8
        visible: panel.controller.media.length === 0
        TransportIcon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "media"
            tint: Theme.primary
            width: 40
            height: 40
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: "Import media"
            color: Theme.text
            font.pixelSize: 13
            font.weight: Font.DemiBold
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: "Bring in video, audio, images, or 3D models to start editing."
            color: Theme.faint
            font.pixelSize: 11
        }
        MogaButton {
            anchors.horizontalCenter: parent.horizontalCenter
            primary: true
            implicitHeight: 28
            text: "Import media"
            onClicked: panel.importRequested()
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: "Or drag and drop files here"
            color: Theme.faint
            font.pixelSize: 10
        }
    }

    Label {
        anchors.centerIn: parent
        width: Math.max(0, parent.width - 24)
        visible: panel.controller.media.length > 0 && panel.shown.length === 0
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        color: Theme.faint
        text: search.text.trim() ? "No matching media"
              : panel.activeFolder && panel.activeFolder.missing ? "This folder is offline"
              : "No media in this folder"
    }

    // Thumbnails: tiles of at least 88 points, 16:9 pictures.
    GridView {
        id: tiles
        visible: panel.grid
        anchors.fill: parent
        anchors.topMargin: header.height + search.height + 6
        anchors.leftMargin: 8
        anchors.rightMargin: 4
        readonly property int perRow: Math.max(1, Math.floor(width / 96))
        cellWidth: Math.floor(width / perRow)
        cellHeight: Math.round((cellWidth - 8) * 9 / 16) + 36
        model: panel.grid ? panel.shown : []
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: ScrollBar {}
        delegate: Item {
            id: tile
            required property var modelData
            required property int index
            width: tiles.cellWidth
            height: tiles.cellHeight
            Rectangle {
                x: 2
                y: 2
                width: parent.width - 4
                height: parent.height - 4
                radius: 8
                color: panel.picked[tile.modelData.id] ? Theme.tabSelected : "transparent"
                border.color: panel.picked[tile.modelData.id] ? Theme.accent : "transparent"
            }
            Thumb {
                id: tileThumb
                x: 4
                y: 4
                width: parent.width - 8
                height: Math.round(width * 9 / 16)
                asset: tile.modelData
                Rectangle {
                    visible: tile.modelData.kind !== "image" && !tile.modelData.offline
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 3
                    width: stamp.implicitWidth + 8
                    height: 14
                    radius: 3
                    color: "#B0000000"
                    Text {
                        id: stamp
                        anchors.centerIn: parent
                        text: panel.clock(tile.modelData.duration)
                        color: Theme.text
                        font.pixelSize: 9
                    }
                }
            }
            Text {
                x: 6
                y: tileThumb.y + tileThumb.height + 3
                width: parent.width - 12
                text: tile.modelData.name
                textFormat: Text.PlainText
                elide: Text.ElideMiddle
                horizontalAlignment: Text.AlignHCenter
                color: tile.modelData.offline ? Theme.error : Theme.text
                font.pixelSize: 11
            }
            ItemArea {
                objectName: "media_" + tile.index
                asset: tile.modelData
                index: tile.index
            }
        }
    }

    ListView {
        id: list
        visible: !panel.grid
        anchors.fill: parent
        anchors.topMargin: header.height + search.height + 6 + columns.height
        model: panel.grid ? [] : panel.shown
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: ScrollBar {}
        delegate: Rectangle {
            id: item
            required property var modelData
            required property int index
            readonly property real thumbWidth: Math.max(64, Math.min(104, list.width * 0.2))
            width: ListView.view.width
            height: Math.round(thumbWidth * 9 / 16) + 12
            color: panel.picked[modelData.id] ? Theme.tabSelected
                 : area.containsMouse ? Theme.raised : index % 2 ? Theme.panel : Theme.lane
            Thumb {
                id: listThumb
                x: 8
                anchors.verticalCenter: parent.verticalCenter
                width: item.thumbWidth
                height: Math.round(width * 9 / 16)
                asset: item.modelData
            }
            Column {
                x: listThumb.x + listThumb.width + 8
                width: parent.width - x - 8 - (panel.showDuration ? 56 : 0) - (panel.showSize ? 84 : 0)
                       - (panel.showFps ? 44 : 0)
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Text {
                    width: parent.width
                    text: item.modelData.name
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.text
                    font.pixelSize: 12
                }
                Text {
                    width: parent.width
                    text: item.modelData.offline ? "Missing file"
                          : panel.showDuration ? item.modelData.kind : item.modelData.detail
                    elide: Text.ElideRight
                    color: item.modelData.offline ? Theme.error : Theme.faint
                    font.pixelSize: 10
                }
            }
            Row {
                anchors.right: parent.right
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                component Cell: Text {
                    horizontalAlignment: Text.AlignRight
                    color: Theme.dim
                    font.pixelSize: 11
                }
                Cell { visible: panel.showDuration; width: 56
                       text: item.modelData.kind === "image" ? "—" : panel.clock(item.modelData.duration) }
                Cell { visible: panel.showSize; width: 84
                       text: item.modelData.width > 0 ? item.modelData.width + "×" + item.modelData.height : "—" }
                Cell { visible: panel.showFps; width: 44
                       text: item.modelData.fps > 0 ? Number(item.modelData.fps).toFixed(item.modelData.fps % 1 ? 2 : 0) : "—" }
            }
            ItemArea {
                id: area
                objectName: "media_" + item.index
                asset: item.modelData
                index: item.index
            }
        }
    }
}
