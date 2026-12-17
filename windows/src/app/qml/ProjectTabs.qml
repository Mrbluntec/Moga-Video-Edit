import QtQuick
import QtQuick.Controls
import MogaVideoEdit

Item {
    id: strip
    required property var controller
    signal newRequested()
    signal closeRequested()
    signal closeOthersRequested()
    implicitHeight: 28
    ListView {
        id: list
        x: 0
        height: parent.height
        width: Math.max(0, Math.min(contentWidth, strip.width - 30))
        orientation: ListView.Horizontal
        clip: true
        spacing: 2
        model: strip.controller.tabs
        currentIndex: strip.controller.activeTab
        delegate: Rectangle {
            id: tab
            required property int index
            required property string modelData
            readonly property bool unsaved: strip.controller.tabDirty[index] === true
            width: Math.min(176, Math.max(64, label.implicitWidth + 44 + (unsaved ? 12 : 0)))
            height: strip.height
            radius: 4
            color: ListView.isCurrentItem && strip.controller.tabs.length > 1 ? Theme.raised : mouse.containsMouse ? Theme.hover : "transparent"
            Rectangle {
                id: dot
                objectName: "tabDot_" + tab.index
                visible: tab.unsaved
                x: 9
                anchors.verticalCenter: parent.verticalCenter
                width: 7
                height: 7
                radius: 4
                color: Theme.accent
            }
            Text {
                id: label
                anchors.verticalCenter: parent.verticalCenter
                x: tab.unsaved ? 22 : 10
                width: parent.width - x - 28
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
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                onClicked: mouse => {
                    strip.controller.activateTab(index)
                    if (mouse.button === Qt.RightButton)
                        tabMenu.popup()
                    else if (mouse.button === Qt.MiddleButton)
                        strip.closeRequested()
                }
            }
            ToolButton {
                anchors.right: parent.right
                width: 26
                height: parent.height
                visible: mouse.containsMouse || tab.ListView.isCurrentItem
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
    MogaMenu {
        id: tabMenu
        MogaMenuItem { text: "Close Project"; keys: "Ctrl+W"; onTriggered: strip.closeRequested() }
        MogaMenuItem {
            text: "Close Other Projects"
            enabled: strip.controller.tabs.length > 1
            onTriggered: strip.closeOthersRequested()
        }
    }
    ToolButton {
        x: list.width + 2
        width: 28
        height: parent.height
        text: "+"
        Accessible.name: "New project"
        focusPolicy: Qt.NoFocus
        onClicked: strip.newRequested()
    }
}
