import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// Settings (Mac: Settings window). Every control is a controller preference, kept between runs.
Dialog {
    id: dialog
    required property var controller
    objectName: "settingsDialog"
    width: 460
    anchors.centerIn: parent
    modal: true
    title: "Settings"
    footer: DialogFooter { target: dialog; closeOnly: true }
    padding: 16

    readonly property int revision: controller.prefsRevision
    function value(key, fallback) { revision; return controller.pref(key, fallback) }

    component Row2: Item {
        property alias label: caption.text
        default property alias control: holder.data
        width: parent ? parent.width : 0
        height: 32
        Text {
            id: caption
            anchors.verticalCenter: parent.verticalCenter
            color: Theme.text
            font.pixelSize: 12
        }
        Item {
            id: holder
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            width: childrenRect.width
            height: childrenRect.height
        }
    }
    component Heading: Text {
        topPadding: 8
        color: Theme.faint
        font.pixelSize: 10
        font.weight: Font.DemiBold
        font.letterSpacing: 1.4
    }
    component Toggle: Switch {
        id: toggle
        focusPolicy: Qt.NoFocus
        implicitHeight: 22
        indicator: Rectangle {
            x: toggle.leftPadding
            y: (toggle.height - height) / 2
            implicitWidth: 38
            implicitHeight: 20
            radius: 10
            color: toggle.checked ? Theme.accent : Theme.well
            border.color: Theme.stroke
            Rectangle {
                x: toggle.checked ? parent.width - width - 2 : 2
                y: 2
                width: 16
                height: 16
                radius: 8
                color: toggle.checked ? Theme.accentText : Theme.dim
            }
        }
    }

    contentItem: Column {
        spacing: 2
        Heading { text: "GENERAL" }
        Row2 {
            label: "Autosave a recovery copy every 15 seconds"
            Toggle {
                objectName: "prefAutosave"
                checked: dialog.value("autosave", true)
                onToggled: dialog.controller.setPref("autosave", checked)
            }
        }
        Row2 {
            label: "Snap clips to edges and the playhead"
            Toggle {
                objectName: "prefSnapping"
                checked: dialog.controller.snapping
                onToggled: dialog.controller.snapping = checked
            }
        }
        Row2 {
            label: "Hover scrubbing on thumbnails"
            Toggle {
                objectName: "prefSkimmer"
                checked: dialog.value("skimmer", true)
                onToggled: dialog.controller.setPref("skimmer", checked)
            }
        }
        Heading { text: "MEDIA" }
        Row2 {
            label: "Media panel view"
            MogaCombo {
                objectName: "prefMediaView"
                implicitWidth: 150
                model: ["Thumbnails", "List"]
                currentIndex: dialog.value("mediaView", "grid") === "list" ? 1 : 0
                onActivated: index => dialog.controller.setPref("mediaView", index === 1 ? "list" : "grid")
            }
        }
        Row2 {
            label: "Preview quality"
            MogaCombo {
                objectName: "prefPreview"
                implicitWidth: 150
                model: ["Full", "Half", "Third", "Quarter"]
                currentIndex: [1, 2, 3, 4].indexOf(dialog.controller.previewDivisor)
                onActivated: index => dialog.controller.previewDivisor = [1, 2, 3, 4][index]
            }
        }
        Row2 {
            label: "Use proxies in the preview"
            Toggle {
                objectName: "prefProxies"
                checked: dialog.value("useProxies", true)
                onToggled: dialog.controller.setPref("useProxies", checked)
            }
        }
        Row2 {
            label: dialog.controller.proxiesBusy
                   ? "Making proxies… " + Math.round(dialog.controller.proxyProgress * 100) + "%"
                   : dialog.controller.proxied.length + " proxies in this project"
            Row {
                spacing: 6
                MogaButton {
                    text: dialog.controller.proxiesBusy ? "Cancel" : "Make Proxies"
                    onClicked: dialog.controller.proxiesBusy ? dialog.controller.cancelProxies()
                                                              : dialog.controller.makeProxies([])
                }
            }
        }
        Heading { text: "LANGUAGE" }
        Row2 {
            label: "Speech language (captions, transcripts)"
            MogaCombo {
                objectName: "prefLanguage"
                implicitWidth: 150
                readonly property var names: ["English", "Español", "Português", "Français", "Deutsch", "Italiano"]
                model: names
                currentIndex: Math.max(0, names.indexOf(dialog.value("speechLanguage", "English")))
                onActivated: index => dialog.controller.setPref("speechLanguage", names[index])
            }
        }
        Text {
            width: parent.width
            topPadding: 8
            wrapMode: Text.WordWrap
            color: Theme.faint
            font.pixelSize: 10
            text: "The interface is in English, like the Mac app. Proxies are used by the preview only: exports always read the original files."
        }
    }
}
