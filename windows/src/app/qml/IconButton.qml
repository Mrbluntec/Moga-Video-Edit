import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Button {
    id: button
    property alias glyph: picture.name
    property string tip
    focusPolicy: Qt.NoFocus
    implicitWidth: 28
    implicitHeight: 28
    padding: 0
    contentItem: Item {
        TransportIcon {
            id: picture
            anchors.centerIn: parent
            tint: button.checked ? Theme.primary : Theme.text
            opacity: button.enabled ? 1 : 0.35
        }
    }
    background: Rectangle {
        radius: 7
        color: button.down || button.checked ? Theme.control : button.hovered ? Theme.hover : "transparent"
    }
    ToolTip.visible: hovered && tip !== ""
    ToolTip.delay: 500
    ToolTip.text: tip
}
