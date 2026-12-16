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
    // `silent`: no sound track; `sequence`: a folder of PNGs; `lossless`: no bit rate to choose.
    readonly property var formats: [
        { text: "MP4 (H.264 + AAC)", format: "mp4", codec: "", video: true, alpha: false },
        { text: "MOV (ProRes 422 HQ + PCM)", format: "mov", codec: "", video: true, alpha: false, lossless: true },
        { text: "MOV (ProRes 4444 + Alpha)", format: "mov", codec: "", video: true, alpha: true, lossless: true },
        { text: "MKV (H.264 + AAC)", format: "mkv", codec: "", video: true, alpha: false },
        { text: "MKV (FFV1 lossless + PCM)", format: "mkv", codec: "ffv1", video: true, alpha: false, lossless: true },
        { text: "MKV (FFV1 lossless + Alpha)", format: "mkv", codec: "ffv1", video: true, alpha: true, lossless: true },
        { text: "WebM (VP9 + Opus)", format: "webm", codec: "vp9", video: true, alpha: false },
        { text: "WebM (VP9 + Alpha)", format: "webm", codec: "vp9", video: true, alpha: true },
        { text: "GIF (animated, 256 colors)", format: "gif", codec: "", video: true, alpha: false, silent: true },
        { text: "APNG (animated PNG + Alpha)", format: "apng", codec: "", video: true, alpha: true, silent: true },
        { text: "PNG sequence (folder)", format: "png_sequence", codec: "", video: true, alpha: false, silent: true, sequence: true, lossless: true },
        { text: "PNG sequence + Alpha (folder)", format: "png_sequence", codec: "", video: true, alpha: true, silent: true, sequence: true, lossless: true },
        { text: "WAV (audio only)", format: "wav", codec: "", video: false, alpha: false },
        { text: "M4A (AAC audio only)", format: "m4a", codec: "", video: false, alpha: false },
        { text: "FLAC (audio only)", format: "flac", codec: "", video: false, alpha: false }
    ]
    readonly property var kind: formats[format.currentIndex]
    readonly property bool prores: kind.format === "mov"
    readonly property bool alpha: kind.alpha
    readonly property bool silent: kind.silent === true
    readonly property bool h264: kind.video && !kind.lossless && !silent // has a bit rate to choose
    readonly property bool hasSound: !silent && (!kind.video || audio.checked)
    readonly property real loudness: [0, -14, -16, -23][lufs.currentIndex]
    readonly property int resolution: [0, 2160, 1440, 1080, 720][size.currentIndex]
    property url folder
    readonly property var settings: ({
        folder: folder, name: nameField.text, format: kind.format, alpha: kind.alpha,
        resolution: resolution, range: useRange, quality: quality.currentIndex === 1 ? "web" : "high",
        audio: kind.video ? audio.checked : true, overwrite: false, codec: kind.codec,
        loudness: hasSound ? loudness : 0, captions: kind.video && captionsBox.checked
    })
    // Where the file will go, "" while the name or folder cannot be used.
    function pathFor(request) {
        let name = request.name.trim()
        const ext = request.format === "png_sequence" ? "" : "." + request.format
        if (name.toLowerCase().endsWith(ext))
            name = name.slice(0, name.length - ext.length)
        const folder = request.folder.toString()
        if (!folder.startsWith("file:") || name === "" || name.endsWith(".") || /[<>:"\/\\|?*\x00-\x1f]/.test(name))
            return ""
        return decodeURIComponent(folder.replace(/^file:\/+/, "")).replace(/\/$/, "") + "/" + name + ext
    }

    // Output picture size, as the exporter will round it.
    function sizeFor(shortSide) {
        const w = compInfo.width, h = compInfo.height
        const scale = shortSide > 0 ? shortSide / Math.min(w, h) : 1
        return Qt.size(Math.max(2, Math.round(w * scale) & ~1), Math.max(2, Math.round(h * scale) & ~1))
    }
    function sizeLabel(name, shortSide) {
        const s = sizeFor(shortSide)
        return name + " (" + s.width + " × " + s.height + ")"
    }
    readonly property size output: sizeFor(resolution)
    readonly property real seconds: useRange ? compInfo.rangeEnd - compInfo.rangeStart : compInfo.duration
    // A rough size, from the bit rates the exporter picks.
    readonly property real estimate: {
        const pixels = output.width * output.height * compInfo.fps
        let bits = 0
        if (kind.video)
            bits = kind.sequence ? pixels * 6 : kind.codec === "ffv1" ? pixels * 8 : silent ? pixels * 2
                 : prores ? pixels * (alpha ? 5.2 : 3.5)
                 : Math.min(quality.currentIndex === 1 ? 4e7 : 8e7, Math.max(quality.currentIndex === 1 ? 5e5 : 1e6,
                                                                              pixels * (quality.currentIndex === 1 ? 0.07 : 0.14)))
        if (hasSound)
            bits += ["mp4", "mkv", "m4a", "webm"].includes(kind.format) && kind.codec !== "ffv1" ? 192000 : kind.format === "flac" ? 900000 : 1536000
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
                        text: sheet.kind.sequence ? "" : "." + sheet.kind.format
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
                    model: ["Whole timeline", "In to out · " + (sheet.controller.timeStyle, sheet.controller.timecode(Math.max(0, sheet.compInfo.rangeEnd - sheet.compInfo.rangeStart)))]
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
                    // Each names the picture it makes, as the Mac's list does (a vertical frame names its short side).
                    model: [sheet.sizeLabel("Source", 0), sheet.sizeLabel("4K", 2160), sheet.sizeLabel("1440p", 1440),
                            sheet.sizeLabel("1080p", 1080), sheet.sizeLabel("720p", 720)]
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
                visible: sheet.kind.video && !sheet.silent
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
            Row {
                visible: sheet.hasSound
                spacing: 8
                Label { text: "Loudness" }
                MogaCombo {
                    id: lufs
                    objectName: "exportLoudness"
                    implicitWidth: 192
                    implicitHeight: 28
                    model: ["As mixed", "−14 LUFS · web, YouTube", "−16 LUFS · podcasts", "−23 LUFS · broadcast"]
                }
            }
            Row {
                visible: sheet.kind.video
                spacing: 8
                Label { text: "Captions" }
                CheckBox {
                    id: captionsBox
                    objectName: "exportCaptions"
                    checked: false
                    text: "Also write titles and captions as .srt"
                    focusPolicy: Qt.NoFocus
                    contentItem: Text {
                        leftPadding: 24
                        text: captionsBox.text
                        color: Theme.text
                        font.pixelSize: 11
                        verticalAlignment: Text.AlignVCenter
                    }
                }
            }
            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                color: Theme.faint
                font.pixelSize: 10
                text: "Not available in this build: HEVC, ProRes 422/LT/Proxy, DNxHR, AV1, CineForm, QuickTime Animation, MP3 and EXR "
                    + "(they need encoders that are GPL or non-free and are not part of the bundled FFmpeg)."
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
                    + (sheet.controller.timeStyle, sheet.controller.timecode(sheet.seconds)) + " · about " + sheet.megabytes(sheet.estimate)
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
