import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Button {
    id: button
    property bool accented: false // the accent fill (Export)
    property bool primary: false // the lilac fill (Import media)
    focusPolicy: Qt.NoFocus
    implicitHeight: 26
    leftPadding: 10
    rightPadding: 10
    font.pixelSize: 11
    contentItem: Text {
        text: button.text
        font: button.font
        color: !button.enabled ? Theme.faint : button.accented ? Theme.accentText : button.primary ? Theme.primaryText : Theme.text
        verticalAlignment: Text.AlignVCenter
        horizontalAlignment: Text.AlignHCenter
    }
    background: Rectangle {
        radius: button.primary ? 7 : 6
        opacity: button.enabled ? 1 : 0.5
        color: button.accented ? (button.down ? Qt.darker(Theme.accent, 1.2) : Theme.accent)
             : button.primary ? (button.down ? Qt.darker(Theme.primary, 1.2) : button.hovered ? Qt.lighter(Theme.primary, 1.08) : Theme.primary)
             : button.down || button.checked ? Theme.control
             : button.hovered && button.enabled ? Theme.buttonHover : Theme.button
        border.color: button.accented ? Theme.accent : button.primary ? Theme.primary : Theme.stroke
    }
}
