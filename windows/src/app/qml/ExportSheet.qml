import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Dialog {
    id: exportDialog
    required property var controller
    objectName: "exportDialog"
    anchors.centerIn: parent
    modal: true
    title: "Export"
    width: 720
    standardButtons: Dialog.Ok | Dialog.Cancel
    readonly property var compInfo: controller.composition
    readonly property bool marked: compInfo.hasIn || compInfo.hasOut
    readonly property bool validRange: marked && compInfo.rangeEnd > compInfo.rangeStart
    readonly property bool useRange: validRange && scope.currentIndex === 1
    onAboutToShow: scope.currentIndex = validRange ? 1 : 0
    readonly property bool prores: format.currentIndex > 0
    readonly property bool alpha: format.currentIndex === 2
    readonly property int resolution: [0, -2, 1080, 720][size.currentIndex]
    contentItem: Row {
        spacing: 24
        Column {
            width: 300
            spacing: 12
            Text { text: "COMPOSITION"; color: Theme.accent; font.bold: true }
            Text {
                width: parent.width
                elide: Text.ElideMiddle
                textFormat: Text.PlainText
                text: exportDialog.controller.fileName
                color: Theme.text
                font.pixelSize: 17
            }
            Text {
                readonly property var comp: exportDialog.controller.composition
                text: comp.width + " × " + comp.height + "   ·   " + Number(comp.duration).toFixed(2) + " s"
                color: Theme.faint
            }
            Text {
                visible: exportDialog.marked
                readonly property var info: exportDialog.compInfo
                text: exportDialog.validRange
                    ? exportDialog.controller.timecode(info.rangeStart) + " ? " +
                      exportDialog.controller.timecode(info.rangeEnd) + "  ?  " +
                      (info.rangeEnd - info.rangeStart).toFixed(2) + " s"
                    : "Empty range. Only full export available."
                color: exportDialog.validRange ? Theme.accent : Theme.error
                font.pixelSize: 12
            }
            ScrollView {
                width: parent.width
                height: 112
                visible: exportDialog.controller.warnings.length > 0
                Text {
                    width: 275
                    wrapMode: Text.WordWrap
                    text: "Excluded from export\n• " + exportDialog.controller.warnings.join("\n• ")
                    textFormat: Text.PlainText
                    color: Theme.error
                }
            }
        }
        Column {
            spacing: 12
            Text { text: "OUTPUT"; color: Theme.accent; font.bold: true }
            Row {
                // Revert to the entire composition when no valid interval remains.
                visible: exportDialog.marked
                spacing: 10
                Text { width: 90; text: "Range"; color: Theme.faint; anchors.verticalCenter: parent.verticalCenter }
                MogaCombo {
                    id: scope
                    objectName: "exportScope"
                    implicitWidth: 240
                    enabled: exportDialog.validRange
                    model: ["Entire composition", "In to Out"]
                }
            }
            Row {
                spacing: 10
                Text { width: 90; text: "Format"; color: Theme.faint; anchors.verticalCenter: parent.verticalCenter }
                MogaCombo { id: format; implicitWidth: 240; model: ["MP4 (H.264 + AAC)", "MOV (ProRes 422 HQ + PCM)", "MOV (ProRes 4444 + Alpha)"] }
            }
            Row {
                spacing: 10
                Text { width: 90; text: "Resolution"; color: Theme.faint; anchors.verticalCenter: parent.verticalCenter }
                MogaCombo {
                    id: size
                    implicitWidth: 240
                    model: ["Source (" + exportDialog.controller.composition.width + "×" + exportDialog.controller.composition.height + ")",
                            "Half", "1080p (short side)", "720p (short side)"]
                }
            }

            Text {
                text: exportDialog.alpha ? "Straight alpha  ·  PCM audio"
                      : exportDialog.prores ? "QuickTime  ·  PCM audio" : "MPEG-4  ·  AAC audio"
                color: Theme.faint
            }
        }
    }
}
