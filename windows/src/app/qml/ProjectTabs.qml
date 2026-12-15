import QtQuick
import QtQuick.Controls

Item {
    id: strip
    required property var controller
    signal newRequested()
    signal closeRequested()
    implicitHeight: 28
    ListView {
        anchors.fill: parent
        anchors.rightMargin: 30
        orientation: ListView.Horizontal
        clip: true
        spacing: 2
        model: strip.controller.tabs
        currentIndex: strip.controller.activeTab
        delegate: Rectangle {
            required property int index
            required property string modelData
            width: Math.min(176, Math.max(100, label.implicitWidth + 44))
            height: strip.height
            radius: 4
            color: ListView.isCurrentItem ? Theme.raised : mouse.containsMouse ? Theme.hover : Theme.panel
            Text {
                id: label
                anchors.verticalCenter: parent.verticalCenter
                x: 10
                width: parent.width - 38
                text: modelData
                textFormat: Text.PlainText
                font.pixelSize: 12
                elide: Text.ElideMiddle
                color: parent.ListView.isCurrentItem ? Theme.text : Theme.dim
            }
            MouseArea {
                id: mouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: strip.controller.activateTab(index)
            }
            ToolButton {
                anchors.right: parent.right
                width: 26
                height: parent.height
                text: "×"
                Accessible.name: "Close project"
                focusPolicy: Qt.NoFocus
                onClicked: {
                    strip.controller.activateTab(index)
                    strip.closeRequested()
                }
            }
        }
    }
    ToolButton {
        anchors.right: parent.right
        width: 28
        height: parent.height
        text: "+"
        Accessible.name: "New project"
        focusPolicy: Qt.NoFocus
        onClicked: strip.newRequested()
    }
}
