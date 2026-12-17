import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// Keyboard shortcuts (Mac: Settings > Shortcuts): click a key to record another one; a key already in
// use moves to the new action. Escape cancels the recording.
Dialog {
    id: dialog
    required property var controller
    objectName: "shortcutsDialog"
    anchors.centerIn: parent
    modal: true
    width: 560
    height: Math.min(560, (parent ? parent.height : 600) - 60)
    title: "Keyboard Shortcuts"
    footer: DialogFooter { target: dialog; closeOnly: true }
    padding: 14
    closePolicy: recording === "" ? Popup.CloseOnEscape : Popup.NoAutoClose

    property string recording: ""
    property string note: ""
    readonly property var actions: { controller.prefsRevision; return visible ? controller.shortcutList() : [] }
    onClosed: { recording = ""; note = "" }

    function titleOf(id) {
        const found = actions.find(a => a.id === id)
        return found ? found.title : id
    }
    function record(id) {
        recording = id
        note = "Press the new keys for " + titleOf(id) + " (Escape cancels)."
        recorder.forceActiveFocus()
    }
    // Returns false for a key that is only a modifier, so the recording goes on.
    function take(key, modifiers) {
        if ([Qt.Key_Shift, Qt.Key_Control, Qt.Key_Alt, Qt.Key_Meta, Qt.Key_AltGr].indexOf(key) >= 0)
            return false
        if (key !== Qt.Key_Escape) {
            const result = controller.setShortcutKey(recording, key, modifiers)
            note = !result.ok ? "That key can't be a shortcut." : result.taken !== "" ? "Taken from " + titleOf(result.taken) + "." : ""
        } else {
            note = ""
        }
        recording = ""
        return true
    }

    contentItem: Item {
        Item {
            id: recorder
            objectName: "shortcutRecorder"
            Keys.onShortcutOverride: event => event.accepted = dialog.recording !== ""
            Keys.onPressed: event => {
                if (dialog.recording === "")
                    return
                event.accepted = true
                dialog.take(event.key, event.modifiers)
            }
        }
        ListView {
            anchors.fill: parent
            anchors.bottomMargin: 34
            clip: true
            model: dialog.actions
            reuseItems: false
            ScrollBar.vertical: ScrollBar {}
            property real kept: 0
            onContentYChanged: if (!moving) return; else kept = contentY
            onModelChanged: Qt.callLater(() => contentY = kept)
            delegate: Column {
                id: row
                required property var modelData
                required property int index
                width: ListView.view.width - 14
                Text {
                    visible: row.index === 0 || dialog.actions[row.index - 1].group !== row.modelData.group
                    topPadding: 8
                    text: row.modelData.group.toUpperCase()
                    color: Theme.faint
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.letterSpacing: 1.4
                }
                Item {
                    width: parent.width
                    height: 26
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.modelData.title
                        color: Theme.text
                        font.pixelSize: 12
                    }
                    Row {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 6
                        MogaButton {
                            visible: row.modelData.changed
                            text: "Reset"
                            onClicked: dialog.controller.resetShortcut(row.modelData.id)
                        }
                        MogaButton {
                            objectName: "shortcut_" + row.modelData.id
                            implicitWidth: 170
                            accented: dialog.recording === row.modelData.id
                            text: dialog.recording === row.modelData.id ? "Press keys…"
                                : row.modelData.keys.length ? row.modelData.keys.join("  /  ") : "None"
                            onClicked: dialog.record(row.modelData.id)
                        }
                    }
                }
            }
        }
        Text {
            anchors.left: parent.left
            anchors.right: restore.left
            anchors.rightMargin: 8
            anchors.verticalCenter: restore.verticalCenter
            elide: Text.ElideRight
            color: Theme.faint
            font.pixelSize: 11
            text: dialog.note
        }
        MogaButton {
            id: restore
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            text: "Restore Defaults"
            onClicked: { dialog.controller.resetShortcuts(); dialog.note = "" }
        }
    }
}
