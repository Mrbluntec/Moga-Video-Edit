import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// A menu row with its shortcut on the right. The keys themselves are handled in Main.qml.
MenuItem {
    id: item
    property string keys
    implicitHeight: 24
    implicitWidth: 242
    leftPadding: 24
    rightPadding: 10
    font.pixelSize: 12
    contentItem: Item {
        implicitHeight: 16
        Text {
            anchors.left: parent.left
            anchors.right: shortcut.left
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            text: item.text
            textFormat: Text.PlainText
            elide: Text.ElideRight
            font: item.font
            color: item.enabled ? Theme.text : Theme.faint
        }
        Text {
            id: shortcut
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: Theme.reboundKeys[item.keys] !== undefined ? Theme.reboundKeys[item.keys] : item.keys
            font.pixelSize: 11
            color: Theme.faint
        }
    }
    indicator: Text {
        x: 8
        anchors.verticalCenter: parent.verticalCenter
        visible: item.checkable && item.checked
        text: "✓"
        font.pixelSize: 12
        color: Theme.accent
    }
    arrow: Text {
        x: item.width - width - 8
        anchors.verticalCenter: parent.verticalCenter
        visible: item.subMenu !== null
        text: "›"
        font.pixelSize: 14
        color: Theme.dim
    }
    background: Rectangle {
        radius: 4
        color: item.highlighted && item.enabled ? Theme.buttonHover : "transparent"
    }
}
