import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import MogaVideoEdit

// The export sheet: the form on the left, a preview and the summary on the right. It starts the
// export itself (in the background) and shows its progress; closing it does not stop it.
Dialog {
    id: sheet
    required property var controller
    objectName: "exportDialog"
    anchors.centerIn: Overlay.overlay
    modal: true
    title: "Export"
    width: 700
    padding: 16
    closePolicy: Popup.CloseOnEscape

    readonly property var compInfo: controller.composition
    readonly property bool marked: compInfo.hasIn || compInfo.hasOut
    readonly property bool validRange: marked && compInfo.rangeEnd > compInfo.rangeStart
    readonly property bool useRange: validRange && scope.currentIndex === 1
    readonly property var formats: [
        { text: "MP4 (H.264 + AAC)", format: "mp4", video: true, alpha: false },
        { text: "MOV (ProRes 422 HQ + PCM)", format: "mov", video: true, alpha: false },
        { text: "MOV (ProRes 4444 + Alpha)", format: "mov", video: true, alpha: true },
        { text: "MKV (H.264 + AAC)", format: "mkv", video: true, alpha: false },
        { text: "WAV (audio only)", format: "wav", video: false, alpha: false },
        { text: "M4A (AAC audio only)", format: "m4a", video: false, alpha: false },
        { text: "FLAC (audio only)", format: "flac", video: false, alpha: false }
    ]
    readonly property var kind: formats[format.currentIndex]
    readonly property bool prores: kind.format === "mov"
    readonly property bool alpha: kind.alpha
    readonly property bool h264: kind.video && !prores
    readonly property int resolution: [0, 2160, 1440, 1080, 720][size.currentIndex]
    property url folder
    readonly property var settings: ({
        folder: folder, name: nameField.text, format: kind.format, alpha: kind.alpha,
        resolution: resolution, range: useRange, quality: quality.currentIndex === 1 ? "web" : "high",
        audio: kind.video ? audio.checked : true, overwrite: false
    })
    // Where the file will go, "" while the name or folder cannot be used.
    function pathFor(request) {
        let name = request.name.trim()
        const ext = "." + request.format
        if (name.toLowerCase().endsWith(ext))
            name = name.slice(0, name.length - ext.length)
        const folder = request.folder.toString()
        if (!folder.startsWith("file:") || name === "" || name.endsWith(".") || /[<>:"\/\\|?*\x00-\x1f]/.test(name))
            return ""
        return decodeURIComponent(folder.replace(/^file:\/+/, "")).replace(/\/$/, "") + "/" + name + ext
    }

    // Output picture size, as the exporter will round it.
    readonly property size output: {
        const w = compInfo.width, h = compInfo.height
        const scale = resolution > 0 ? resolution / Math.min(w, h) : 1
        return Qt.size(Math.max(2, Math.round(w * scale) & ~1), Math.max(2, Math.round(h * scale) & ~1))
    }
    readonly property real seconds: useRange ? compInfo.rangeEnd - compInfo.rangeStart : compInfo.duration
    // A rough size, from the bit rates the exporter picks.
    readonly property real estimate: {
        const pixels = output.width * output.height * compInfo.fps
        let bits = 0
        if (kind.video)
            bits = prores ? pixels * (alpha ? 5.2 : 3.5)
                 : Math.min(quality.currentIndex === 1 ? 4e7 : 8e7, Math.max(quality.currentIndex === 1 ? 5e5 : 1e6,
                                                                              pixels * (quality.currentIndex === 1 ? 0.07 : 0.14)))
        if (!kind.video || audio.checked)
            bits += ["mp4", "mkv", "m4a"].includes(kind.format) ? 192000 : kind.format === "flac" ? 900000 : 1536000
        return bits * seconds / 8
    }
    function megabytes(bytes) {
        return bytes >= 1e9 ? (bytes / 1e9).toFixed(2) + " GB" : Math.max(0.1, bytes / 1e6).toFixed(1) + " MB"
    }
    function begin(overwrite) {
        const request = Object.assign({}, settings)
        request.overwrite = overwrite
        controller.exportWith(request)
    }

    onAboutToShow: {
        if (!controller.exporting) {
            folder = controller.defaultExportFolder()
            const base = controller.fileName.replace(/\.[^.]*$/, "")
            nameField.text = base === "" ? "Untitled" : base
            scope.currentIndex = validRange ? 1 : 0
        }
    }
    Connections {
        target: sheet.controller
        function onExportFinished(ok) { if (ok) sheet.close() }
    }

    component Label: Text {
        width: 84
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        color: Theme.label
        font.pixelSize: 11
    }

    contentItem: Row {
        spacing: 16
        Column {
            width: 284
            spacing: 8
            enabled: !sheet.controller.exporting
            Row {
                spacing: 8
                Label { text: "Filename" }
                TextField {
                    id: nameField
                    objectName: "exportName"
                    width: 192
                    height: 28
                    topPadding: 0
                    bottomPadding: 0
                    color: Theme.text
                    font.pixelSize: 12
                    selectByMouse: true
                    background: Rectangle {
                        radius: 6
                        color: Theme.sheetField
                        border.color: nameField.activeFocus ? Theme.accent : Theme.stroke
                    }
                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        text: "." + sheet.kind.format
                        color: Theme.faint
                        font.pixelSize: 12
                    }
                    rightPadding: 40
                }
            }
            Row {
                spacing: 8
                Label { text: "Location" }
                Rectangle {
                    width: 192
                    height: 28
                    radius: 6
                    color: Theme.sheetField
                    border.color: Theme.stroke
                    Text {
                        anchors.fill: parent
                        anchors.margins: 8
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideMiddle
                        text: sheet.folder.toString() === "" ? "Choose…" : decodeURIComponent(sheet.folder.toString().replace(/^file:\/+/, ""))
                        textFormat: Text.PlainText
                        color: Theme.text
                        font.pixelSize: 11
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: place.open()
                    }
                }
            }
            Row {
                visible: sheet.marked
                spacing: 8
                Label { text: "Range" }
                MogaCombo {
                    id: scope
                    objectName: "exportScope"
                    implicitWidth: 192
                    implicitHeight: 28
                    enabled: sheet.validRange
                    model: ["Entire composition", "In to Out"]
                }
            }
            Row {
                spacing: 8
                Label { text: "Format" }
                MogaCombo {
                    id: format
                    objectName: "exportFormat"
                    implicitWidth: 192
                    implicitHeight: 28
                    model: sheet.formats.map(f => f.text)
                }
            }
            Row {
                visible: sheet.kind.video
                spacing: 8
                Label { text: "Resolution" }
                MogaCombo {
                    id: size
                    implicitWidth: 192
                    implicitHeight: 28
                    model: ["Source (" + sheet.compInfo.width + "×" + sheet.compInfo.height + ")", "4K", "1440p", "1080p", "720p"]
                }
            }
            Row {
                visible: sheet.h264
                spacing: 8
                Label { text: "Quality" }
                MogaCombo {
                    id: quality
                    implicitWidth: 192
                    implicitHeight: 28
                    model: ["High", "Web"]
                }
            }
            Row {
                visible: sheet.kind.video
                spacing: 8
                Label { text: "Audio" }
                CheckBox {
                    id: audio
                    checked: true
                    text: "Include sound"
                    focusPolicy: Qt.NoFocus
                    contentItem: Text {
                        leftPadding: 24
                        text: audio.text
                        color: Theme.text
                        font.pixelSize: 11
                        verticalAlignment: Text.AlignVCenter
                    }
                }
            }
        }
        Rectangle { width: 1; height: parent.height; color: Theme.hairline }
        Column {
            width: 360
            spacing: 10
            Rectangle {
                width: parent.width
                height: 202
                radius: 8
                color: "#101013"
                clip: true
                VideoView {
                    anchors.fill: parent
                    visible: sheet.kind.video
                    frame: sheet.controller.frame
                }
                Text {
                    anchors.centerIn: parent
                    visible: !sheet.kind.video
                    text: "Audio only"
                    color: Theme.faint
                    font.pixelSize: 13
                }
            }
            Text {
                width: parent.width
                elide: Text.ElideMiddle
                textFormat: Text.PlainText
                text: sheet.pathFor(sheet.settings) === "" ? "Type a file name and choose a folder." : sheet.pathFor(sheet.settings).replace(/\//g, "\\")
                color: sheet.pathFor(sheet.settings) === "" ? Theme.error : Theme.text
                font.pixelSize: 11
            }
            Text {
                width: parent.width
                color: Theme.dim
                font.pixelSize: 11
                wrapMode: Text.WordWrap
                text: (sheet.kind.video ? sheet.output.width + "×" + sheet.output.height + " · " + Number(sheet.compInfo.fps).toFixed(sheet.compInfo.fps % 1 ? 2 : 0) + " fps · " : "")
                    + sheet.controller.timecode(sheet.seconds) + " · about " + sheet.megabytes(sheet.estimate)
            }
            Text {
                visible: sheet.controller.warnings.length > 0
                width: parent.width
                wrapMode: Text.WordWrap
                text: "Excluded from export: " + sheet.controller.warnings.join(", ")
                textFormat: Text.PlainText
                color: Theme.error
                font.pixelSize: 10
            }
            Column {
                visible: sheet.controller.exporting
                width: parent.width
                spacing: 6
                Text {
                    text: "Exporting…  " + Math.round(sheet.controller.exportProgress * 100) + "%"
                    color: Theme.text
                    font.pixelSize: 12
                }
                ProgressBar {
                    width: parent.width
                    value: sheet.controller.exportProgress
                }
            }
        }
    }

    footer: Item {
        implicitHeight: 52
        Row {
            anchors.right: parent.right
            anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            MogaButton {
                visible: sheet.controller.exporting
                text: "Cancel Export"
                onClicked: sheet.controller.cancelExport()
            }
            MogaButton {
                text: sheet.controller.exporting ? "Hide" : "Cancel"
                onClicked: sheet.close()
            }
            MogaButton {
                visible: !sheet.controller.exporting
                objectName: "exportStart"
                text: "Export"
                accented: true
                enabled: sheet.pathFor(sheet.settings) !== ""
                onClicked: {
                    if (sheet.controller.fileExists(sheet.pathFor(sheet.settings))) {
                        replace.fileName = sheet.pathFor(sheet.settings).split("/").pop()
                        replace.open()
                    }
                    else
                        sheet.begin(false)
                }
            }
        }
    }

    FolderDialog {
        id: place
        title: "Export Location"
        currentFolder: sheet.folder
        onAccepted: sheet.folder = selectedFolder
    }
    Dialog {
        id: replace
        objectName: "exportReplace"
        anchors.centerIn: Overlay.overlay
        modal: true
        property string fileName
        title: "Replace “" + fileName + "”?"
        footer: DialogFooter { target: replace; acceptText: "Replace" }
        contentItem: Item {
            implicitWidth: 300
            implicitHeight: note.implicitHeight
            Text {
                id: note
                width: parent.width
                wrapMode: Text.WordWrap
                color: Theme.text
                font.pixelSize: 12
                text: "A file with this name already exists in this folder. Replacing it overwrites its contents."
            }
        }
        onAccepted: sheet.begin(true)
    }
}
