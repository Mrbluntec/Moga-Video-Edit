import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// The dialog's buttons in English (the platform's own button texts follow the system language).
Item {
    id: footer
    required property var target
    property bool closeOnly: false
    property string acceptText: "OK"
    implicitHeight: 46
    implicitWidth: row.implicitWidth + 24
    Row {
        id: row
        anchors.right: parent.right
        anchors.rightMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        spacing: 8
        MogaButton {
            visible: !footer.closeOnly
            text: "Cancel"
            onClicked: footer.target.reject()
        }
        MogaButton {
            text: footer.closeOnly ? "Close" : footer.acceptText
            accented: !footer.closeOnly
            onClicked: footer.closeOnly ? footer.target.close() : footer.target.accept()
        }
    }
}
