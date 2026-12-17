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
    // What this computer can write (asked when the sheet first opens: encoders are probed).
    property var catalog: ({ formats: [], codecs: [] })
    // `silent`: no sound track; `sequence`: a folder of pictures.
    readonly property var allFormats: [
        { text: "MP4", format: "mp4", video: true },
        { text: "QuickTime (MOV)", format: "mov", video: true },
        { text: "Matroska (MKV)", format: "mkv", video: true },
        { text: "WebM", format: "webm", video: true },
        { text: "Animated GIF", format: "gif", video: true, silent: true },
        { text: "Animated PNG", format: "apng", video: true, silent: true },
        { text: "PNG sequence (folder)", format: "png_sequence", video: true, silent: true, sequence: true },
        { text: "OpenEXR sequence (folder)", format: "exr_sequence", video: true, silent: true, sequence: true },
        { text: "WAV (audio only)", format: "wav", video: false },
        { text: "M4A (AAC audio only)", format: "m4a", video: false },
        { text: "MP3 (audio only)", format: "mp3", video: false },
        { text: "FLAC (audio only)", format: "flac", video: false }
    ]
    readonly property var formats: allFormats.filter(f => catalog.formats.indexOf(f.format) >= 0)
    readonly property var kind: formats[Math.max(0, format.currentIndex)] || allFormats[0]
    readonly property var codecs: catalog.codecs.filter(c => c.formats.indexOf(kind.format) >= 0)
    readonly property var codec: codecs[Math.max(0, Math.min(codecBox.currentIndex, codecs.length - 1))]
                                 || { id: "", alpha: false, opaque: true, lossless: false }
    readonly property bool alpha: codec.alpha && background.currentIndex === 1
    readonly property bool silent: kind.silent === true
    readonly property bool prores: kind.format === "mov"
    readonly property bool hasQuality: kind.video && !codec.lossless // has a bit rate to choose
    readonly property string shape: ["original", "vertical", "square", "portrait"][shapeBox.currentIndex]
    readonly property real tallness: [0, 16 / 9, 1, 5 / 4][shapeBox.currentIndex]
    property real reframeX: 0.5
    property real reframeY: 0.5
    readonly property bool hasSound: !silent && (!kind.video || audio.checked)
    readonly property real loudness: [0, -14, -16, -23][lufs.currentIndex]
    readonly property int resolution: [0, 2160, 1440, 1080, 720][size.currentIndex]
    property url folder
    readonly property var settings: ({
        folder: folder, name: nameField.text, format: kind.format, alpha: alpha,
        resolution: resolution, range: useRange, quality: quality.currentIndex === 1 ? "web" : "high",
        shape: kind.video ? shape : "original", reframeX: reframeX, reframeY: reframeY,
        audio: kind.video ? audio.checked : true, overwrite: false, codec: codec.id,
        loudness: hasSound ? loudness : 0, captions: kind.video && captionsBox.checked
    })
    // Where the file will go, "" while the name or folder cannot be used.
    function pathFor(request) {
        let name = request.name.trim()
        const ext = request.format.endsWith("_sequence") ? "" : "." + request.format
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
        if (tallness > 0 && kind.video) {
            const side = shortSide > 0 ? shortSide : Math.min(w, h)
            return Qt.size(Math.max(2, Math.round(side / 2) * 2), Math.max(2, Math.round(side * tallness / 2) * 2))
        }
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
            bits = kind.sequence ? pixels * 6 : silent ? pixels * 2
                 : codec.id.startsWith("prores") ? pixels * (alpha ? 5.2 : 3.5)
                 : codec.lossless ? pixels * 8
                 : Math.min(quality.currentIndex === 1 ? 4e7 : 8e7, Math.max(quality.currentIndex === 1 ? 5e5 : 1e6,
                                                                              pixels * (quality.currentIndex === 1 ? 0.07 : 0.14)))
                   * (codec.id === "hevc" || codec.id === "av1" ? 0.62 : 1)
        if (hasSound)
            bits += kind.format === "flac" ? 900000 : kind.format === "wav" || codec.lossless ? 1536000 : 192000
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
        if (catalog.formats.length === 0)
            catalog = controller.exportCatalog()
        if (!controller.exporting) {
            reframeX = 0.5
            reframeY = 0.5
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
                visible: sheet.codecs.length > 1
                spacing: 8
                Label { text: "Codec" }
                MogaCombo {
                    id: codecBox
                    objectName: "exportCodec"
                    implicitWidth: 192
                    implicitHeight: 28
                    model: sheet.codecs.map(c => c.label)
                }
            }
            Row {
                visible: sheet.codec.alpha
                spacing: 8
                Label { text: "Background" }
                MogaCombo {
                    id: background
                    objectName: "exportBackground"
                    implicitWidth: 192
                    implicitHeight: 28
                    model: ["Opaque", "Transparent"]
                }
            }
            Row {
                visible: sheet.kind.video
                spacing: 8
                Label { text: "Shape" }
                MogaCombo {
                    id: shapeBox
                    objectName: "exportShape"
                    implicitWidth: 192
                    implicitHeight: 28
                    model: ["Sequence shape", "Vertical 9:16", "Square 1:1", "Portrait 4:5"]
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
                visible: sheet.hasQuality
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
                text: "Not available on Windows: HEVC with alpha and HDR (HLG). FCPXML: File > Export FCPXML."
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
                // Dims what the crop leaves out; drag the bright window to choose what to keep.
                Item {
                    id: reframe
                    objectName: "exportReframe"
                    readonly property real aspect: sheet.compInfo.width / Math.max(1, sheet.compInfo.height)
                    readonly property real crop: sheet.output.width / Math.max(1, sheet.output.height)
                    visible: sheet.kind.video && sheet.tallness > 0 && Math.abs(crop - aspect) > 0.01
                    width: Math.min(parent.width, parent.height * aspect)
                    height: width / aspect
                    anchors.centerIn: parent
                    readonly property real windowWidth: crop < aspect ? height * crop : width
                    readonly property real windowHeight: crop < aspect ? height : width / crop
                    readonly property real winX: Math.max(0, Math.min(width - windowWidth, sheet.reframeX * width - windowWidth / 2))
                    readonly property real winY: Math.max(0, Math.min(height - windowHeight, sheet.reframeY * height - windowHeight / 2))
                    Rectangle { color: "#99000000"; width: reframe.winX; height: reframe.height }
                    Rectangle { color: "#99000000"; x: reframe.winX + reframe.windowWidth; width: reframe.width - x; height: reframe.height }
                    Rectangle { color: "#99000000"; x: reframe.winX; width: reframe.windowWidth; height: reframe.winY }
                    Rectangle { color: "#99000000"; x: reframe.winX; y: reframe.winY + reframe.windowHeight; width: reframe.windowWidth; height: reframe.height - y }
                    Rectangle {
                        x: reframe.winX
                        y: reframe.winY
                        width: reframe.windowWidth
                        height: reframe.windowHeight
                        color: "transparent"
                        border.color: "#e6ffffff"
                        border.width: 1.5
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.OpenHandCursor
                        property point grab
                        onPressed: mouse => grab = Qt.point(mouse.x - (reframe.winX + reframe.windowWidth / 2),
                                                            mouse.y - (reframe.winY + reframe.windowHeight / 2))
                        onPositionChanged: mouse => {
                            const halfX = reframe.windowWidth / 2 / reframe.width, halfY = reframe.windowHeight / 2 / reframe.height
                            sheet.reframeX = Math.max(halfX, Math.min(1 - halfX, (mouse.x - grab.x) / reframe.width))
                            sheet.reframeY = Math.max(halfY, Math.min(1 - halfY, (mouse.y - grab.y) / reframe.height))
                        }
                    }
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
