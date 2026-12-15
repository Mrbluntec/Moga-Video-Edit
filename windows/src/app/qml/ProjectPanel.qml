import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

PanelFrame {
    id: panel
    required property var controller
    readonly property var shown: {
        const needle = search.text.trim().toLowerCase()
        return needle === "" ? controller.media : controller.media.filter(m => m.name.toLowerCase().includes(needle))
    }
    title: "Media"

    signal previewRequested(string assetId)
    signal importRequested
    signal editingDone
    signal assetDragged(string assetId, string name, point scenePosition)
    signal assetDropped

    Item {
        id: header
        width: parent.width
        height: 44
        Text {
            x: 10
            anchors.verticalCenter: parent.verticalCenter
            visible: parent.width >= 250
            text: "MEDIA"
            color: Theme.faint
            font.pixelSize: 10
            font.weight: Font.DemiBold
            font.letterSpacing: 1.6
        }
        Row {
            anchors.right: parent.right
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4
            MogaButton { text: "Text"; onClicked: panel.controller.addTitle() }
            MogaButton { text: "Solid"; onClicked: panel.controller.addSolid() }
            MogaButton { text: "Import"; onClicked: panel.importRequested() }
        }
    }

    TextField {
        id: search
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

    // Behind the list: the menu of the panel itself.
    MouseArea {
        anchors.fill: list
        acceptedButtons: Qt.RightButton
        onClicked: panelMenu.popup()
    }
    MogaMenu {
        id: panelMenu
        MogaMenuItem { text: "Add Text"; onTriggered: panel.controller.addTitle() }
        MogaMenuItem { text: "Add Solid"; onTriggered: panel.controller.addSolid() }
        MogaMenuItem { text: "Import Media…"; keys: "Ctrl+I"; onTriggered: panel.importRequested() }
    }

    Column {
        anchors.centerIn: list
        width: parent.width - 32
        spacing: 8
        visible: panel.controller.media.length === 0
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
            text: "Bring in video, audio, or images to start editing."
            color: Theme.faint
            font.pixelSize: 11
        }
        MogaButton {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Import Media…"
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

    ListView {
        id: list
        anchors.fill: parent
        anchors.topMargin: header.height + search.height + 6
        model: panel.shown
        boundsBehavior: Flickable.StopAtBounds
        interactive: false
        clip: true
        ScrollBar.vertical: ScrollBar {}
        WheelHandler {
            onWheel: event => list.contentY = Math.max(0, Math.min(Math.max(0, list.contentHeight - list.height),
                                                                    list.contentY - event.angleDelta.y / 3))
        }

        delegate: Rectangle {
            id: item
            required property var modelData
            required property int index
            width: ListView.view.width
            height: 44
            color: area.containsMouse ? Theme.raised : index % 2 ? Theme.panel : Theme.lane

            Rectangle {
                x: 8
                anchors.verticalCenter: parent.verticalCenter
                width: 46
                height: 28
                radius: 6
                color: item.modelData.offline ? Theme.offline
                     : item.modelData.kind === "audio" ? Theme.clipAudio : Theme.clipVideo
                Text {
                    anchors.centerIn: parent
                    text: ({ video: "VID", audio: "AUD", image: "IMG", model3D: "3D" })[item.modelData.kind] ?? "?"
                    color: Theme.text
                    font.pixelSize: 9
                    font.bold: true
                }
                Image {
                    anchors.fill: parent
                    fillMode: Image.PreserveAspectCrop
                    clip: true
                    asynchronous: true
                    sourceSize: Qt.size(92, 56)
                    source: !item.modelData.offline && ["video", "image"].includes(item.modelData.kind)
                            ? "image://thumb/" + item.modelData.kind + "/" + item.modelData.duration
                              + "/" + Qt.btoa(encodeURIComponent(item.modelData.url.toString())).replace(/\//g, "_") : ""
                }
            }
            Column {
                x: 62
                width: parent.width - x - 8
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
                    text: item.modelData.offline ? "Missing file" : item.modelData.detail
                    elide: Text.ElideRight
                    color: item.modelData.offline ? Theme.error : Theme.faint
                    font.pixelSize: 10
                }
            }
            MouseArea {
                id: area
                objectName: "media_" + item.index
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
                        menu.popup()
                }
                onPositionChanged: mouse => {
                    if (!(pressedButtons & Qt.LeftButton))
                        return
                    if (!dragging && Math.abs(mouse.x - origin.x) + Math.abs(mouse.y - origin.y) > 8)
                        dragging = true
                    if (dragging)
                        panel.assetDragged(item.modelData.id, item.modelData.name, mapToItem(null, mouse.x, mouse.y))
                }
                onReleased: {
                    if (dragging)
                        panel.assetDropped()
                    dragging = false
                }
                onClicked: mouse => {
                    if (mouse.button === Qt.LeftButton && !item.modelData.offline)
                        panel.previewRequested(item.modelData.id)
                }
                onDoubleClicked: mouse => {
                    if (mouse.button === Qt.LeftButton)
                        panel.controller.addAssetToTimeline(item.modelData.id, panel.controller.playhead)
                }
            }
            MogaMenu {
                id: menu
                MogaMenuItem {
                    text: "Open in Source Monitor"
                    enabled: !item.modelData.offline
                    onTriggered: panel.previewRequested(item.modelData.id)
                }
                MogaMenuItem {
                    text: "Add to Timeline"
                    onTriggered: panel.controller.addAssetToTimeline(item.modelData.id, panel.controller.playhead)
                }
                MogaSeparator {}
                MogaMenuItem {
                    text: "Delete (and its clips)"
                    onTriggered: {
                        const controller = panel.controller, id = item.modelData.id
                        Qt.callLater(() => controller.removeAsset(id))
                    }
                }
            }
        }
    }
}
