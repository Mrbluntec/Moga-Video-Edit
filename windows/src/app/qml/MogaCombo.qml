import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

ComboBox {
    id: combo
    implicitHeight: 24
    implicitWidth: 130
    font.pixelSize: 11
    focusPolicy: Qt.NoFocus
    leftPadding: 0
    rightPadding: 0
    indicator: TransportIcon {
        x: combo.width - width - 7
        anchors.verticalCenter: parent.verticalCenter
        name: "chevronDown"
        tint: Theme.dim
        width: 12
        height: 12
    }
    background: Rectangle {
        radius: 6
        color: combo.hovered ? Theme.buttonHover : Theme.sheetField
        border.color: Theme.stroke
    }
    contentItem: Text {
        leftPadding: 8
        rightPadding: 20
        text: combo.displayText
        textFormat: Text.PlainText
        font: combo.font
        color: Theme.text
        elide: Text.ElideRight
        verticalAlignment: Text.AlignVCenter
    }
}
