import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Button {
    id: button
    property bool accented: false
    focusPolicy: Qt.NoFocus
    implicitHeight: 26
    leftPadding: 10
    rightPadding: 10
    font.pixelSize: 11
    contentItem: Text {
        text: button.text
        font: button.font
        color: !button.enabled ? Theme.faint : button.accented ? Theme.accentText : Theme.text
        verticalAlignment: Text.AlignVCenter
        horizontalAlignment: Text.AlignHCenter
    }
    background: Rectangle {
        radius: 6
        opacity: button.enabled ? 1 : 0.5
        color: button.accented ? (button.down ? Qt.darker(Theme.accent, 1.2) : Theme.accent)
             : button.down || button.checked ? Theme.control
             : button.hovered && button.enabled ? Theme.buttonHover : Theme.button
        border.color: button.accented ? Theme.accent : Theme.stroke
    }
}
