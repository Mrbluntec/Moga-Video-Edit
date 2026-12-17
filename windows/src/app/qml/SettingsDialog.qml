import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import MogaVideoEdit

// Settings (Mac: Settings window). Every control is a controller preference, kept between runs.
Dialog {
    id: dialog
    required property var controller
    signal shortcutsRequested()
    objectName: "settingsDialog"
    width: 520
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

    // The editor in miniature in a theme's colours (the Mac's ThemePreview): media, viewer and inspector over the timeline.
    component ThemePreview: Item {
        property var pal
        property real from: 0 // Auto draws two halves: this is the left edge shown of the preview
        clip: true
        Rectangle { anchors.fill: parent; color: pal.bg }
        Rectangle { width: parent.width; height: parent.height * 0.11; color: pal.panel }
        Rectangle { x: parent.width * 0.84; y: parent.height * 0.028; width: parent.width * 0.12; height: parent.height * 0.055; radius: height / 2; color: pal.text }
        Rectangle { y: parent.height * 0.11; width: parent.width * 0.22; height: parent.height * 0.45; color: pal.panel }
        Repeater {
            model: 3
            Rectangle {
                required property int index
                x: parent.width * 0.025; y: parent.height * (0.17 + index * 0.11); width: parent.width * 0.08; height: parent.height * 0.07
                radius: 1.5; color: pal.video
            }
        }
        Rectangle { x: parent.width * 0.29; y: parent.height * 0.16; width: parent.width * 0.42; height: parent.height * 0.33; color: "black" }
        Rectangle { x: parent.width * 0.78; y: parent.height * 0.11; width: parent.width * 0.22; height: parent.height * 0.45; color: pal.panel }
        Repeater {
            model: 3
            Rectangle {
                required property int index
                x: parent.width * 0.81; y: parent.height * (0.19 + index * 0.09); width: parent.width * 0.16; height: 2
                color: Qt.rgba(Qt.color(pal.ink).r, Qt.color(pal.ink).g, Qt.color(pal.ink).b, 0.25)
            }
        }
        Rectangle { y: parent.height * 0.56; width: parent.width; height: parent.height * 0.07; color: pal.panel }
        Repeater {
            model: 3
            Rectangle {
                required property int index
                y: parent.height * (0.65 + index * 0.12); width: parent.width; height: parent.height * 0.1; color: pal.lane
            }
        }
        Repeater {
            model: [[0.04, 0.2], [0.25, 0.28], [0.54, 0.16]]
            Item {
                required property var modelData
                Rectangle {
                    x: parent.parent.width * modelData[0]; y: parent.parent.height * 0.65; width: parent.parent.width * modelData[1]
                    height: parent.parent.height * 0.1; radius: 2; color: pal.video; border.color: pal.clipStroke
                }
                Rectangle {
                    x: parent.parent.width * modelData[0]; y: parent.parent.height * 0.77; width: parent.parent.width * modelData[1]
                    height: parent.parent.height * 0.1; radius: 2; color: pal.audio; border.color: pal.clipStroke
                }
            }
        }
        Rectangle { x: parent.width * 0.04; y: parent.height * 0.89; width: parent.width * 0.66; height: parent.height * 0.1; radius: 2; color: pal.audio; border.color: pal.clipStroke }
        Rectangle { x: parent.width * 0.36; y: parent.height * 0.56; width: 1.5; height: parent.height * 0.44; color: pal.accent }
    }
    component ThemeChoice: Item {
        id: choice
        required property string key
        readonly property bool selected: Theme.appearance === key
        width: 68
        height: 66
        Rectangle {
            x: 0; y: 0; width: parent.width; height: 48; radius: 9; color: "transparent"
            border.width: 2
            border.color: choice.selected ? Theme.accent : (area.containsMouse ? Theme.hairline : "transparent")
            Item {
                x: 3; y: 3; width: parent.width - 6; height: parent.height - 6
                // Auto: Light on the left, Dark on the right.
                ThemePreview { anchors.fill: parent; pal: Theme.palettes[choice.key === "auto" ? "light" : choice.key] }
                Item {
                    visible: choice.key === "auto"
                    x: parent.width / 2; width: parent.width / 2; height: parent.height; clip: true
                    ThemePreview { x: -parent.width; width: parent.width * 2; height: parent.height; pal: Theme.palettes.dark }
                }
            }
        }
        Text {
            y: 52
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: Theme.titles[choice.key]
            color: choice.selected ? Theme.text : Theme.dim
            font.pixelSize: 11
            font.bold: choice.selected
        }
        MouseArea {
            id: area
            objectName: "theme_" + choice.key
            anchors.fill: parent
            hoverEnabled: true
            onClicked: {
                Theme.appearance = choice.key
                dialog.controller.setPref("appearance", choice.key)
            }
        }
    }

    contentItem: Column {
        spacing: 2
        Heading { text: "APPEARANCE" }
        Row {
            spacing: 10
            bottomPadding: 6
            Repeater {
                model: Theme.names
                ThemeChoice { required property string modelData; key: modelData }
            }
        }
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
            label: "Show time as"
            MogaCombo {
                objectName: "prefTimeStyle"
                implicitWidth: 170
                font.family: Theme.mono
                model: ["00:00:05:15", "0:05.50"]
                currentIndex: dialog.controller.timeStyle === "simple" ? 1 : 0
                onActivated: index => dialog.controller.setPref("timeStyle", index === 1 ? "simple" : "timecode")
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
        Row2 {
            label: "Keyboard shortcuts"
            MogaButton {
                objectName: "prefShortcuts"
                text: "Change…"
                onClicked: dialog.shortcutsRequested()
            }
        }
        Heading { text: "MAGIC" }
        Row2 {
            label: "Enable Magic"
            Toggle {
                objectName: "prefMagicEnabled"
                checked: dialog.value("magicEnabled", true)
                onToggled: dialog.controller.setPref("magicEnabled", checked)
            }
        }
        Row2 {
            label: "Claude Code (claude)"
            Text {
                objectName: "magicAppClaude"
                color: Theme.dim
                font.pixelSize: 11
                text: {
                    dialog.revision
                    dialog.controller.magicStatus // the probes answer in the background and change this
                    const installed = dialog.controller.magicState().installed || {}
                    return installed.claude === true ? "Found" : "Not installed"
                }
            }
        }
        Row2 {
            label: "ChatGPT (codex)"
            Text {
                objectName: "magicAppCodex"
                color: Theme.dim
                font.pixelSize: 11
                text: {
                    dialog.revision
                    dialog.controller.magicStatus
                    const installed = dialog.controller.magicState().installed || {}
                    return installed.codex === true ? "Found" : "Not installed"
                }
            }
        }
        Row2 {
            label: "Antigravity (agy)"
            Text {
                objectName: "magicAppAgy"
                color: Theme.dim
                font.pixelSize: 11
                text: {
                    dialog.revision
                    dialog.controller.magicStatus
                    const installed = dialog.controller.magicState().installed || {}
                    return installed.agy === true ? "Found" : "Not installed"
                }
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
        Row2 {
            label: "Speech language"
            MogaCombo {
                objectName: "prefSpeechLanguage"
                implicitWidth: 150
                model: ["Automatic", "Español", "English"]
                currentIndex: Math.max(0, ["", "es", "en"].indexOf(String(dialog.value("speechLanguage", "")).slice(0, 2)))
                onActivated: index => dialog.controller.setPref("speechLanguage", ["", "es", "en"][index])
            }
        }
        Row2 {
            label: "Speech model (whisper ggml file)"
            Row {
                spacing: 6
                MogaButton { text: "Choose…"; onClicked: modelFile.open() }
                MogaButton { text: "Default"; onClicked: dialog.controller.setPref("whisperModel", "") }
            }
        }
        Text {
            objectName: "speechStatus"
            width: parent.width
            wrapMode: Text.WrapAnywhere
            color: Theme.faint
            font.pixelSize: 10
            textFormat: Text.PlainText
            text: {
                dialog.revision
                return dialog.controller.speechProblem !== "" ? dialog.controller.speechProblem
                                                             : "Captions are made on this computer. " + dialog.controller.pref("whisperModel", "")
            }
        }
        FileDialog {
            id: modelFile
            title: "Choose Speech Model"
            nameFilters: ["whisper.cpp model (ggml-*.bin *.bin)"]
            onAccepted: dialog.controller.setPref("whisperModel", dialog.controller.localPath(selectedFile))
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
