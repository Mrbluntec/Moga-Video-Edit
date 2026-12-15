import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Dialog {
    id: dialog
    objectName: "aboutDialog"
    anchors.centerIn: parent
    modal: true
    width: 400
    property url noticesUrl: ""
    title: "About Moga Video Edit"
    footer: DialogFooter { target: dialog; closeOnly: true }
    padding: 18
    contentItem: Column {
        spacing: 10
        Row {
            spacing: 12
            Rectangle {
                width: 52
                height: 52
                radius: 12
                color: Theme.clipVideo
                border.color: Theme.border
                Text {
                    anchors.centerIn: parent
                    text: "M"
                    color: Theme.accent
                    font.pixelSize: 28
                    font.weight: Font.Bold
                }
            }
            Column {
                anchors.verticalCenter: parent.verticalCenter
                Text { text: "Moga Video Edit"; color: Theme.text; font.pixelSize: 17; font.weight: Font.DemiBold }
                Text { text: "Version " + Qt.application.version + " · Windows"; color: Theme.faint; font.pixelSize: 11 }
            }
        }
        Text {
            width: parent.width
            wrapMode: Text.WordWrap
            color: Theme.text
            font.pixelSize: 12
            text: "Moga Agencia Digital. The Windows edition of the editor, built with Qt and FFmpeg. It opens and saves the same .mogaproj projects as the Mac app."
        }
        Text {
            width: parent.width
            wrapMode: Text.WordWrap
            color: Theme.faint
            font.pixelSize: 11
            text: "Based on Editroom by Wonder Assembly (MIT). Moga Video Edit for Windows is free software under the "
                  + "GNU AGPL v3. It uses Qt 6 (LGPL v3) and FFmpeg (LGPL v3 build); both can be replaced by "
                  + "your own build of the same version by swapping their DLLs."
        }
        MogaButton {
            text: "Licenses and notices…"
            visible: dialog.noticesUrl.toString() !== ""
            onClicked: Qt.openUrlExternally(dialog.noticesUrl)
        }
    }
}
