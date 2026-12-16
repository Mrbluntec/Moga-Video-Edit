import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Dialog {
    id: dialog
    objectName: "shortcutsDialog"
    anchors.centerIn: parent
    modal: true
    width: 560
    height: Math.min(560, (parent ? parent.height : 600) - 60)
    title: "Keyboard Shortcuts"
    footer: DialogFooter { target: dialog; closeOnly: true }
    padding: 14

    readonly property var groups: [
        { name: "FILE", rows: [["New Project", "Ctrl+N"], ["Open…", "Ctrl+O"], ["Save", "Ctrl+S"], ["Save As…", "Ctrl+Shift+S"],
            ["Import Media…", "Ctrl+I"], ["Export…", "Ctrl+E"], ["Close Tab", "Ctrl+W"], ["Home", "Ctrl+Shift+H"],
            ["Settings…", "Ctrl+,"], ["Next / Previous Project", "Ctrl+Tab / Ctrl+Shift+Tab"],
            ["Show Previous / Next Tab", "Ctrl+Shift+[ / Ctrl+Shift+]"]] },
        { name: "EDIT", rows: [["Undo", "Ctrl+Z"], ["Redo", "Ctrl+Shift+Z"], ["Cut / Copy / Paste Clips", "Ctrl+X / Ctrl+C / Ctrl+V"], ["Select All", "Ctrl+A"], ["Split at Playhead", "Ctrl+K"],
            ["Add Dissolve", "Ctrl+D"], ["Duplicate", "Ctrl+Shift+D"], ["Pre-compose", "Ctrl+Alt+P"], ["Add Text", "Ctrl+T"],
            ["Delete", "Backspace"], ["Ripple Delete", "Shift+Backspace"], ["Ripple Trim Previous to Playhead", "Q"],
            ["Ripple Trim Next to Playhead", "W"]] },
        { name: "TOOLS", rows: [["Selection Tool", "V / A"], ["Cut Tool", "C"], ["Pen Tool", "G"], ["Snapping", "N"],
            ["Delete Mask Point (Pen)", "Delete"]] },
        { name: "PLAYBACK", rows: [["Play / Pause", "Space"], ["Back / Forward One Frame", "Left / Right"],
            ["Previous / Next Edit", "Up / Down"], ["Skimming", "K"], ["Loop", "L"], ["Sticky Edges", "Shift+R"], ["Audio Scrubbing", "Shift+S"],
            ["Go to Start / End", "Home / End"], ["Full Screen Viewer", "F"]] },
        { name: "MARKS", rows: [["Set In", "I"], ["Set Out", "O"], ["Clear In", "Alt+I"], ["Clear Out", "Alt+O"],
            ["Clear In and Out", "Shift+X"], ["Add Marker", "M"]] },
        { name: "VIEW", rows: [["Zoom In / Out (×1.4)", "Ctrl+= / Ctrl+-"], ["Zoom to Fit", "Ctrl+0 or \\"],
            ["Safe Margins", "'"]] }
    ]
    contentItem: ScrollView {
        clip: true
        contentWidth: availableWidth
        Column {
            width: parent.width - 12
            spacing: 6
            Repeater {
                model: dialog.groups
                delegate: Column {
                    required property var modelData
                    width: parent.width
                    spacing: 1
                    Text {
                        topPadding: 8
                        text: modelData.name
                        color: Theme.faint
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        font.letterSpacing: 1.4
                    }
                    Repeater {
                        model: modelData.rows
                        delegate: Item {
                            required property var modelData
                            width: parent.width
                            height: 22
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData[0]
                                color: Theme.text
                                font.pixelSize: 12
                            }
                            Text {
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData[1]
                                color: Theme.dim
                                font.pixelSize: 11
                                font.family: Theme.mono
                            }
                        }
                    }
                }
            }
        }
    }
}
