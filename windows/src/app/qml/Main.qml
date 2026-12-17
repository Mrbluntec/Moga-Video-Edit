import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import MogaVideoEdit

ApplicationWindow {
    id: window
    required property var controller
    required property var history
    required property bool showHome
    readonly property alias timeline: workspace.timeline
    readonly property alias viewer: workspace.viewer
    function enterEditor() {
        showHome = false
        focusBack()
    }
    property url recentUrl: controller.projectUrl
    onRecentUrlChanged: if (history) history.record(recentUrl)
    Connections {
        target: window.controller
        function onProjectActivated() {
            window.enterEditor()
            Qt.callLater(() => timeline.fit())
        }

    }

    // The Mac's 1480x940, or what the screen leaves (title bar and taskbar included).
    width: Math.max(minimumWidth, Math.min(1480, Screen.desktopAvailableWidth))
    height: Math.max(minimumHeight, Math.min(940, Screen.desktopAvailableHeight - 40))
    // Logical pixels: at 150-200% display scaling a 1080p screen is only 1280x720 or 960x540, so the minimum
    // never asks for more than the screen has (title bar and taskbar included).
    minimumWidth: Math.min(1080, Math.max(1, Screen.desktopAvailableWidth))
    minimumHeight: Math.min(680, Math.max(1, Screen.desktopAvailableHeight - 40))
    visible: true
    color: Theme.bg
    title: controller.fileName + (controller.dirty ? " •" : "") + " — Moga Video Edit"

    palette.window: Theme.panel
    palette.windowText: Theme.text
    palette.base: Theme.lane
    palette.text: Theme.text
    palette.button: Theme.raised
    palette.buttonText: Theme.text
    palette.highlight: Theme.clipVideo
    palette.highlightedText: Theme.text
    palette.light: Theme.raised
    palette.midlight: Theme.raised
    palette.mid: Theme.border
    palette.dark: Theme.dim
    palette.toolTipBase: Theme.raised
    palette.toolTipText: Theme.text
    palette.placeholderText: Theme.faint

    
    property var afterDiscard: null // what waits for the unsaved-changes question
    property var afterSave: null
    property bool viewerOnly: false // F: only the viewer, full screen
    property int visibilityBefore: Window.Windowed
    property bool alignToSafe: false // Clip > Align > Align to Safe Margin (80%)
    property bool penTool: false // Clip > Pen Tool (G): draws Bézier masks in the viewer (the controller owns the tool)
    onPenToolChanged: if (controller.penOn !== penTool) controller.penOn = penTool
    Connections {
        target: window.controller
        function onPenChanged() {
            if (window.penTool !== window.controller.penOn)
                window.penTool = window.controller.penOn
        }
    }
    readonly property real zoomStep: 1.4 // as on the Mac (model.zoom(by: 1.4))
    property bool mediaShown: true
    property bool inspectorShown: true

    function toggleViewerOnly() {
        if (!viewerOnly)
            visibilityBefore = visibility
        viewerOnly = !viewerOnly
        visibility = viewerOnly ? Window.FullScreen : visibilityBefore
    }
    function addDissolve() {
        controller.setTransitionKind("dissolve")
    }
    function clearMarkers() {
        const ids = []
        for (const m of controller.markers)
            ids.push(m.id)
        for (const id of ids)
            controller.removeMarker(id)
    }
    function goHome() {
        if (controller.playing) controller.shuttle(0)
        showHome = true
    }
    function closeOthers() {
        const flags = controller.tabDirty
        let unsavedOthers = 0
        for (let i = 0; i < flags.length; ++i)
            if (i !== controller.activeTab && flags[i])
                ++unsavedOthers
        if (unsavedOthers > 0) {
            closeOthersDialog.count = unsavedOthers
            closeOthersDialog.open()
        } else {
            controller.closeOtherTabs()
        }
    }
    function openExport() {
        if (controller.composition.duration > 0 && !controller.exporting)
            exportDialog.open()
    }

    // Runs `action` at once, or after asking what to do with unsaved changes.
    function guarded(action) {
        if (!controller.dirty) {
            action()
            return
        }
        afterDiscard = action
        unsaved.open()
    }
    function saveThen(action) {
        if (controller.hasPath) {
            if (controller.save() && action)
                action()
            return
        }
        afterSave = action
        saveDialog.open()
    }
    function newProject(w, h, fps) {
        controller.newProject(w, h, fps)
        enterEditor()
    }
    function openProject() {
        openDialog.open()
    }
    function focusBack() {
        root.forceActiveFocus()
    }

    // A field that hides or goes away leaves nothing focused: the shortcuts must keep working.
    onActiveFocusItemChanged: if (!activeFocusItem || activeFocusItem === contentItem) Qt.callLater(focusBack)

    onClosing: close => {
        if (controller.exporting) {
            // Closing now would throw the export away: show its progress with the Cancel button instead.
            close.accepted = false
            progressDialog.open()
            return
        }
        if (controller.activateDirtyTab()) {
            close.accepted = false
            guarded(() => {
                controller.closeTab()
                Qt.callLater(() => window.close())
            })
        }
    }

    // True when the window started on Home (always, except when a project was opened from the command line):
    // work restored from the last session then waits behind Home instead of taking the screen.
    property bool launchedHome: false
    function recoverAtLaunch() {
        controller.recover()
        if (launchedHome)
            showHome = true
    }

    // The theme chosen in Settings > Appearance (a preference, like the Mac's "appearance").
    Connections {
        target: window.controller
        function onPrefsChanged() { Theme.appearance = String(window.controller.pref("appearance", "moga")) }
    }

    Component.onCompleted: {
        Theme.appearance = String(controller.pref("appearance", "moga"))
        launchedHome = showHome
        if (!showHome) root.forceActiveFocus()
        history.record(recentUrl)
        if (controller.hasRecovery())
            recoveryDialog.open()
    }

    FileDialog {
        id: openDialog
        title: "Open Project"
        nameFilters: ["Moga projects (*.mogaproj *.room *.cutplay)"]
        onAccepted: {
            window.controller.open(selectedFile)
            timeline.fit()
        }
    }
    FileDialog {
        id: saveDialog
        title: "Save As"
        fileMode: FileDialog.SaveFile
        defaultSuffix: "mogaproj"
        currentFolder: window.controller.folderUrl
        nameFilters: ["Moga project (*.mogaproj)", "Room (*.room)"]
        onAccepted: {
            const next = window.afterSave
            window.afterSave = null
            if (window.controller.saveAs(selectedFile) && next)
                next()
        }
        onRejected: window.afterSave = null
    }
    FileDialog {
        id: importDialog
        title: "Import Media"
        fileMode: FileDialog.OpenFiles
        nameFilters: ["Media (*.mp4 *.mov *.m4v *.mkv *.avi *.webm *.mp3 *.wav *.m4a *.aac *.flac *.ogg *.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff *.gif)",
                      "All files (*)"]
        onAccepted: {
            if (window.showHome) window.newProject(1920, 1080, 30)
            window.controller.importUrls(selectedFiles)
        }
    }
    FolderDialog {
        id: linkFolderDialog
        objectName: "linkFolderDialog"
        title: "Link Media Folder"
        currentFolder: window.controller.folderUrl
        property string context: ""
        onVisibleChanged: if (visible) context = window.controller.documentContext()
        onAccepted: {
            if (context !== window.controller.documentContext())
                return
            if (window.showHome)
                window.newProject(1920, 1080, 30)
            window.controller.linkFolder(selectedFolder)
        }
    }
    FileDialog {
        id: lottieDialog
        objectName: "lottieDialog"
        title: "Import Lottie"
        nameFilters: ["Lottie animation (*.json *.lottie)", "All files (*)"]
        onAccepted: {
            if (window.showHome) window.newProject(1920, 1080, 30)
            window.controller.importLottie(selectedFile.toString())
            const left = window.controller.lottieNotes()
            lottieNotes.notes = left
            lottieNotes.title = "Lottie Import"
            lottieNotes.heading = "Left out of the import:"
            if (left.length > 0)
                lottieNotes.open()
        }
    }
    FileDialog {
        id: lottieExportDialog
        objectName: "lottieExportDialog"
        title: "Export Lottie"
        fileMode: FileDialog.SaveFile
        defaultSuffix: "json"
        currentFolder: window.controller.folderUrl
        nameFilters: ["Lottie animation (*.json)"]
        onAccepted: {
            if (window.controller.exportLottie(selectedFile.toString())) {
                const left = window.controller.lottieExportNotes()
                if (left.length > 0) {
                    lottieNotes.heading = "Lottie cannot express these; they were left out of the export:"
                    lottieNotes.title = "Lottie Export"
                    lottieNotes.notes = left
                    lottieNotes.open()
                }
            }
        }
    }
    FolderDialog {
        id: packageDialog
        objectName: "packageDialog"
        title: "Package Project: choose the destination folder"
        onAccepted: {
            if (window.controller.packageProject(selectedFolder.toString())) {
                const missing = window.controller.packageNotes()
                if (missing.length > 0) {
                    lottieNotes.heading = "These media files could not be found and were not copied:"
                    lottieNotes.title = "Package Project"
                    lottieNotes.notes = missing
                    lottieNotes.open()
                }
            }
        }
    }
    Dialog {
        id: lottieNotes
        objectName: "lottieNotes"
        property var notes: []
        property string heading: "Left out of the import:"
        width: 460
        anchors.centerIn: parent
        modal: true
        title: "Lottie Import"
        closePolicy: Popup.CloseOnEscape
        contentItem: Text {
            wrapMode: Text.Wrap
            text: lottieNotes.heading + "\n\n• " + lottieNotes.notes.join("\n• ")
            textFormat: Text.PlainText
            color: Theme.text
        }
        footer: Row {
            spacing: 8
            padding: 12
            MogaButton { text: "OK"; accented: true; onClicked: lottieNotes.close() }
        }
    }
    FileDialog {
        id: fcpxmlFile
        objectName: "fcpxmlFile"
        title: "Export FCPXML"
        fileMode: FileDialog.SaveFile
        defaultSuffix: "fcpxml"
        currentFolder: window.controller.folderUrl
        nameFilters: ["Final Cut Pro XML (*.fcpxml)"]
        onAccepted: window.controller.exportFcpxml(selectedFile)
    }

    FileDialog {
        id: captionsFile
        objectName: "captionsFile"
        title: "Export Captions"
        fileMode: FileDialog.SaveFile
        defaultSuffix: "srt"
        currentFolder: window.controller.folderUrl
        nameFilters: ["SubRip captions (*.srt)"]
        onAccepted: {
            if (window.controller.captionsFileExists(selectedFile))
                captionsReplace.open()
            else
                window.controller.exportCaptions(selectedFile, false, false)
        }
    }
    Dialog {
        id: captionsReplace
        objectName: "captionsReplace"
        width: 420
        anchors.centerIn: parent
        modal: true
        title: "Replace Captions?"
        closePolicy: Popup.CloseOnEscape
        contentItem: Text {
            wrapMode: Text.WrapAnywhere
            text: "A captions file with that name already exists. Replace it?"
            textFormat: Text.PlainText
            color: Theme.text
        }
        footer: Row {
            spacing: 8
            padding: 12
            MogaButton {
                text: "Replace"
                accented: true
                onClicked: {
                    captionsReplace.close()
                    window.controller.exportCaptions(captionsFile.selectedFile, false, true)
                }
            }
            MogaButton {
                text: "Cancel"
                onClicked: captionsReplace.close()
            }
        }
    }
    FileDialog {
        id: exportFile
        title: "Export As"
        fileMode: FileDialog.SaveFile
        defaultSuffix: exportDialog.prores ? "mov" : "mp4"
        currentFolder: window.controller.folderUrl
        nameFilters: exportDialog.prores ? ["QuickTime ProRes (*.mov)"] : ["MP4 (*.mp4)"]
        onAccepted: {
            if (window.controller.exportTo(selectedFile, exportDialog.prores, exportDialog.resolution,
                                           exportDialog.useRange, exportDialog.alpha))
                progressDialog.open()
        }
    }

    Dialog {
        id: unsaved
        objectName: "unsaved"
        width: 420
        anchors.centerIn: parent
        modal: true
        title: "Unsaved Changes"
        closePolicy: Popup.CloseOnEscape
        contentItem: Text {
            wrapMode: Text.WrapAnywhere
            text: "Save changes to “" + window.controller.fileName + "”?"
            textFormat: Text.PlainText
            color: Theme.text
        }
        footer: Row {
            spacing: 8
            padding: 12
            MogaButton {
                text: "Save"
                accented: true
                onClicked: {
                    const next = window.afterDiscard
                    unsaved.close()
                    window.saveThen(next)
                }
            }
            MogaButton {
                text: "Cancel"
                onClicked: unsaved.close()
            }
            MogaButton {
                text: "Don't Save"
                onClicked: {
                    const next = window.afterDiscard
                    unsaved.close()
                    next()
                }
            }
        }
        onClosed: window.focusBack()
    }

    Dialog {
        id: recoveryDialog
        objectName: "recoveryDialog"
        width: 440
        anchors.centerIn: parent
        modal: true
        closePolicy: Popup.NoAutoClose
        title: "Recovery"
        contentItem: Text {
            wrapMode: Text.WordWrap
            text: "There is unsaved work from a previous session. Recover it?"
            color: Theme.text
        }
        footer: Row {
            spacing: 8
            padding: 12
            MogaButton {
                text: "Recover"
                onClicked: {
                    window.recoverAtLaunch()
                    recoveryDialog.close()
                }
            }
            MogaButton {
                text: "Discard"
                onClicked: {
                    window.controller.discardRecovery()
                    recoveryDialog.close()
                }
            }
        }
        onClosed: window.focusBack()
    }

    ExportSheet {
        id: exportDialog
        controller: window.controller
        onAccepted: exportFile.open()
        onClosed: window.focusBack()
    }
    Popup {
        id: progressDialog
        objectName: "progressDialog"
        x: parent.width - width - 10
        y: 4
        width: 300
        padding: 12
        closePolicy: Popup.NoAutoClose
        background: Rectangle { color: Theme.sheet; border.color: Theme.stroke; radius: 8 }
        contentItem: Column {
            spacing: 8
            Text {
                text: "Exporting…  " + Math.round(window.controller.exportProgress * 100) + "%"
                color: Theme.text
                font.pixelSize: 12
                font.weight: Font.DemiBold
            }
            ProgressBar {
                width: progressDialog.availableWidth
                value: window.controller.exportProgress
            }
            Row {
                spacing: 6
                MogaButton {
                    text: "Cancel Export"
                    onClicked: window.controller.cancelExport()
                }
                MogaButton {
                    text: "Hide"
                    onClicked: progressDialog.close()
                }
            }
        }
        onClosed: window.focusBack()
        Connections {
            target: window.controller
            function onExportFinished(ok) { progressDialog.close() }
        }
    }

    Dialog {
        id: renameDialog
        objectName: "renameDialog"
        width: 320
        property string compId
        anchors.centerIn: parent
        modal: true
        title: "Rename Composition"
        footer: DialogFooter { target: renameDialog; acceptText: "OK" }
        contentItem: TextField {
            id: renameField
            implicitWidth: 260
            onAccepted: renameDialog.accept()
        }
        onOpened: {
            renameField.forceActiveFocus()
            renameField.selectAll()
        }
        onAccepted: window.controller.renameComposition(compId, renameField.text)
        onClosed: window.focusBack()
    }

    AboutDialog { id: aboutDialog; noticesUrl: window.controller.noticesUrl(); onClosed: window.focusBack() }
    SettingsDialog {
        id: settingsDialog
        controller: window.controller
        onClosed: window.focusBack()
        onShortcutsRequested: { close(); shortcutsDialog.open() }
    }
    ShortcutsDialog { id: shortcutsDialog; controller: window.controller; onClosed: window.focusBack() }
    Dialog {
        id: closeOthersDialog
        objectName: "closeOthersDialog"
        property int count: 0
        width: 420
        anchors.centerIn: parent
        modal: true
        title: "Close Other Projects"
        closePolicy: Popup.CloseOnEscape
        contentItem: Text {
            wrapMode: Text.WordWrap
            text: closeOthersDialog.count + (closeOthersDialog.count === 1 ? " other project has" : " other projects have")
                  + " unsaved changes. Close them and lose those changes?"
            color: Theme.text
        }
        footer: Row {
            spacing: 8
            padding: 12
            MogaButton { text: "Cancel"; onClicked: closeOthersDialog.close() }
            MogaButton {
                text: "Discard and Close"
                onClicked: {
                    closeOthersDialog.close()
                    window.controller.closeOtherTabs()
                }
            }
        }
        onClosed: window.focusBack()
    }

    component BarMenuItem: MenuBarItem {
        id: barItem
        focusPolicy: Qt.NoFocus
        implicitHeight: 26
        leftPadding: 10
        rightPadding: 10
        font.pixelSize: 12
        contentItem: Text {
            text: barItem.text
            font: barItem.font
            color: Theme.text
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            radius: 4
            color: barItem.highlighted ? Theme.buttonHover : "transparent"
        }
    }

    // Title bar: the project tab, what just happened, and Export.
    header: Rectangle {
        visible: !window.viewerOnly && !window.showHome
        implicitHeight: 40
        color: Theme.panel
        Rectangle {
            id: homeFrame
            x: 8
            anchors.verticalCenter: parent.verticalCenter
            width: 30
            height: 28
            radius: 7
            color: homeArea.containsMouse ? Theme.buttonHover : Theme.raised
            border.color: Theme.hairline
            TransportIcon { anchors.centerIn: parent; name: "home"; tint: Theme.text }
            MouseArea { id: homeArea; anchors.fill: parent; hoverEnabled: true; onClicked: window.goHome() }
            ToolTip.visible: homeArea.containsMouse && window.active
            ToolTip.delay: 600
            ToolTip.text: "Home"
            Accessible.name: "Home"
            Accessible.role: Accessible.Button
        }
    MenuBar {
        id: appMenu
        anchors.left: homeFrame.right
        anchors.leftMargin: 6
        anchors.verticalCenter: parent.verticalCenter
        delegate: BarMenuItem {}
        background: Rectangle {
            implicitHeight: 26
            color: "transparent"
        }

        MogaMenu {
            title: "File"
            MogaMenu {
                title: "New"
                MogaMenuItem { text: "Full HD 1920×1080"; keys: "Ctrl+N"; onTriggered: window.newProject(1920, 1080, 30) }
                MogaMenuItem { text: "4K UHD 3840×2160"; onTriggered: window.newProject(3840, 2160, 30) }
                MogaMenuItem { text: "Reels / TikTok 1080×1920"; onTriggered: window.newProject(1080, 1920, 30) }
                MogaMenuItem { text: "4K Vertical 2160×3840, 60 fps"; onTriggered: window.newProject(2160, 3840, 60) }
                MogaMenuItem { text: "Portrait 4:5 1080×1350"; onTriggered: window.newProject(1080, 1350, 30) }
                MogaMenuItem { text: "Square 1080×1080"; onTriggered: window.newProject(1080, 1080, 30) }
            }
            MogaMenuItem { text: "Open…"; keys: "Ctrl+O"; onTriggered: window.openProject() }
            MogaMenu {
                id: recentMenu
                title: "Open Recent"
                readonly property var recents: window.history.items
                onAboutToShow: window.history.refresh()
                Repeater {
                    model: recentMenu.recents
                    delegate: MogaMenuItem {
                        required property var modelData
                        text: modelData.name.replace("&", "&&")
                        enabled: !modelData.missing
                        onTriggered: {
                            const path = modelData.path
                            window.guarded(() => window.controller.open(window.history.local(path)))
                        }
                    }
                }
                MogaSeparator { visible: recentMenu.recents.length > 0 }
                MogaMenuItem {
                    text: "Clear Menu"
                    enabled: recentMenu.recents.length > 0
                    onTriggered: window.history.clear()
                }
            }
            MogaSeparator {}
            MogaMenuItem { text: "Save"; keys: "Ctrl+S"; onTriggered: window.saveThen(null) }
            MogaMenuItem { text: "Save As…"; keys: "Ctrl+Shift+S"; onTriggered: saveDialog.open() }
            MogaSeparator {}
            MogaMenuItem { text: "Import Media…"; keys: "Ctrl+I"; onTriggered: importDialog.open() }
            MogaMenuItem { text: "Link Folder…"; onTriggered: linkFolderDialog.open() }
            MogaMenuItem { text: "Import Lottie…"; onTriggered: { lottieNotes.title = "Lottie Import"; lottieNotes.heading = "Left out of the import:"; lottieDialog.open() } }
            MogaMenuItem { text: "Export Lottie…"; enabled: window.controller.rows.length > 0; onTriggered: lottieExportDialog.open() }
            MogaMenuItem { text: "Package Project…"; onTriggered: packageDialog.open() }
            MogaMenuItem {
                text: "Export…"
                keys: "Ctrl+E"
                enabled: window.controller.composition.duration > 0 && !window.controller.exporting
                onTriggered: window.openExport()
            }
            MogaMenuItem {
                text: "Export FCPXML…"
                enabled: window.controller.composition.duration > 0
                onTriggered: fcpxmlFile.open()
            }
            MogaMenuItem {
                text: "Export Captions…"
                enabled: window.controller.composition.duration > 0
                onTriggered: captionsFile.open()
            }
            MogaSeparator {}
            MogaMenuItem { text: "Make Proxies for All Media"; enabled: !window.controller.proxiesBusy; onTriggered: window.controller.makeProxies([]) }
            MogaSeparator {}
            MogaMenuItem { text: "Close Other Projects"; enabled: window.controller.tabs.length > 1; onTriggered: window.closeOthers() }
            MogaMenuItem { text: "Close Tab"; keys: "Ctrl+W"; onTriggered: window.guarded(() => window.controller.closeTab()) }
            MogaMenuItem { text: "Exit"; keys: "Alt+F4"; onTriggered: window.close() }
        }
        MogaMenu {
            title: "Edit"
            MogaMenuItem { text: window.controller.undoName ? "Undo " + window.controller.undoName : "Undo"; keys: "Ctrl+Z"; enabled: window.controller.canUndo; onTriggered: window.controller.undo() }
            MogaMenuItem { text: window.controller.redoName ? "Redo " + window.controller.redoName : "Redo"; keys: "Ctrl+Shift+Z"; enabled: window.controller.canRedo; onTriggered: window.controller.redo() }
            MogaSeparator {}
            MogaMenuItem { objectName: "editCut"; text: "Cut"; keys: "Ctrl+X"; enabled: clipMenu.picked; onTriggered: window.controller.cutSelection() }
            MogaMenuItem { objectName: "editCopy"; text: "Copy"; keys: "Ctrl+C"; enabled: clipMenu.picked; onTriggered: window.controller.copySelection() }
            MogaMenuItem { objectName: "editPaste"; text: "Paste"; keys: "Ctrl+V"; enabled: window.controller.clipboardCount > 0; onTriggered: window.controller.pasteClips() }
            MogaMenuItem { objectName: "editDuplicate"; text: "Duplicate"; keys: "Ctrl+Shift+D"; enabled: clipMenu.picked; onTriggered: window.controller.duplicateSelection() }
            MogaMenuItem { objectName: "editDelete"; text: "Delete"; keys: "Backspace"; enabled: clipMenu.picked; onTriggered: window.controller.deleteSelection(false) }
            MogaSeparator {}
            MogaMenuItem { objectName: "editSelectAll"; text: "Select All"; keys: "Ctrl+A"; onTriggered: window.controller.selectAll() }
            MogaSeparator {}
            MogaMenuItem { text: "Settings…"; keys: "Ctrl+,"; onTriggered: settingsDialog.open() }
        }
        MogaMenu {
            id: clipMenu
            title: "Clip"
            readonly property bool picked: window.controller.selection.length > 0
            MogaMenuItem { text: "Split at Playhead"; keys: "Ctrl+K"; onTriggered: window.controller.splitAtPlayhead() }
            MogaMenuItem { text: "Pre-compose Selected"; keys: "Ctrl+Alt+P"; enabled: clipMenu.picked; onTriggered: window.controller.precomposeSelection() }
            MogaMenuItem { text: "New Composition"; onTriggered: window.controller.createComposition() }
            MogaMenuItem { text: "Add Dissolve"; keys: "Ctrl+D"; enabled: clipMenu.picked; onTriggered: window.addDissolve() }
            MogaMenuItem { text: "Even Out Audio Levels"; onTriggered: window.controller.evenOutLevels() }
            MogaMenuItem { objectName: "cutSilences"; text: "Cut Silences"; onTriggered: window.controller.cutSilences() }
            MogaMenuItem { objectName: "addCaptions"; text: "Add Captions"; enabled: window.controller.composition.duration > 0; onTriggered: window.controller.addCaptions() }
            MogaMenuItem { objectName: "removeCaptions"; text: "Remove Captions"; enabled: clipMenu.picked && window.controller.captionTrack.size !== undefined; onTriggered: window.controller.removeCaptions() }
            MogaMenuItem { objectName: "cancelTranscription"; text: "Cancel Transcription"; enabled: window.controller.transcribing; onTriggered: window.controller.cancelTranscription() }
            MogaMenuItem { text: "Duplicate"; keys: "Ctrl+Shift+D"; enabled: clipMenu.picked; onTriggered: window.controller.duplicateSelection() }
            MogaMenuItem { text: "Detach Audio"; keys: "Ctrl+Shift+L"; enabled: clipMenu.picked; onTriggered: window.controller.detachAudio() }
            MogaMenuItem { text: "Freeze Frame"; keys: "Alt+F"; enabled: clipMenu.picked; onTriggered: window.controller.freezeFrame() }
            MogaMenuItem { text: "Reverse"; keys: "Alt+R"; enabled: clipMenu.picked; onTriggered: window.controller.reverseSelection() }
            MogaMenuItem { objectName: "penMenu"; text: window.penTool ? "Exit Pen Tool" : "Pen Tool"; keys: "G"; onTriggered: window.penTool = !window.penTool }
            MogaMenuItem { objectName: "rectMaskMenu"; text: window.controller.maskTool === "rectangle" ? "Exit Rectangle Mask Tool" : "Rectangle Mask Tool"; onTriggered: window.controller.maskTool = window.controller.maskTool === "rectangle" ? "" : "rectangle" }
            MogaMenuItem { objectName: "ellipseMaskMenu"; text: window.controller.maskTool === "ellipse" ? "Exit Ellipse Mask Tool" : "Ellipse Mask Tool"; onTriggered: window.controller.maskTool = window.controller.maskTool === "ellipse" ? "" : "ellipse" }
            MogaMenuItem {
                text: "3D Layer"
                checkable: true
                checked: window.controller.selected.is3D === true
                enabled: clipMenu.picked
                onTriggered: window.controller.toggle3DSelection()
            }
            MogaMenu {
                title: "New 3D Camera"
                Repeater {
                    model: [15, 24, 35, 50, 80, 135]
                    delegate: MogaMenuItem {
                        required property int modelData
                        text: modelData + " mm"
                        onTriggered: window.controller.addCamera3D(modelData)
                    }
                }
            }
            MogaMenu {
                title: "New 3D Light"
                MogaMenuItem { text: "Point Light"; onTriggered: window.controller.addLight3D("point") }
                MogaMenuItem { text: "Spot Light"; onTriggered: window.controller.addLight3D("spot") }
                MogaMenuItem { text: "Directional Light"; onTriggered: window.controller.addLight3D("directional") }
                MogaMenuItem { text: "Ambient Light"; onTriggered: window.controller.addLight3D("ambient") }
            }
            MogaMenuItem { text: "New 3D Null Object"; onTriggered: window.controller.addNull3D() }
            MogaMenuItem {
                objectName: "safeMarginsMenu"
                text: viewer.safeMargins ? "Hide Safe Margins" : "Show Safe Margins"
                keys: "'"
                onTriggered: viewer.toggleViewerFlag("safeMargins")
            }
            MogaMenu {
                title: "Align"
                enabled: clipMenu.picked
                MogaMenuItem { text: "Align Left"; onTriggered: window.controller.alignSelection("left", window.alignToSafe) }
                MogaMenuItem { text: "Center Horizontally"; onTriggered: window.controller.alignSelection("center_h", window.alignToSafe) }
                MogaMenuItem { text: "Align Right"; onTriggered: window.controller.alignSelection("right", window.alignToSafe) }
                MogaSeparator {}
                MogaMenuItem { text: "Align Top"; onTriggered: window.controller.alignSelection("top", window.alignToSafe) }
                MogaMenuItem { text: "Center Vertically"; onTriggered: window.controller.alignSelection("center_v", window.alignToSafe) }
                MogaMenuItem { text: "Align Bottom"; onTriggered: window.controller.alignSelection("bottom", window.alignToSafe) }
                MogaSeparator {}
                MogaMenuItem { text: "Center in Frame"; onTriggered: window.controller.alignSelection("center_frame", window.alignToSafe) }
                MogaSeparator {}
                MogaMenuItem {
                    text: "Distribute Horizontally"
                    enabled: window.controller.selection.length > 2
                    onTriggered: window.controller.distributeSelection(true)
                }
                MogaMenuItem {
                    text: "Distribute Vertically"
                    enabled: window.controller.selection.length > 2
                    onTriggered: window.controller.distributeSelection(false)
                }
                MogaSeparator {}
                MogaMenuItem {
                    text: "Align to Safe Margin (80%)"
                    checkable: true
                    checked: window.alignToSafe
                    onTriggered: window.alignToSafe = checked
                }
            }
            MogaSeparator {}
            MogaMenuItem { text: "Copy Properties"; keys: "Ctrl+Alt+C"; enabled: clipMenu.picked; onTriggered: window.controller.copyProperties(false) }
            MogaMenuItem { text: "Paste Properties"; keys: "Ctrl+Alt+V"; enabled: clipMenu.picked; onTriggered: window.controller.pasteProperties(false) }
            MogaMenuItem { text: "Copy Grade"; keys: "Ctrl+Shift+C"; enabled: clipMenu.picked; onTriggered: window.controller.copyProperties(true) }
            MogaMenuItem { text: "Paste Grade"; keys: "Ctrl+Shift+V"; enabled: clipMenu.picked; onTriggered: window.controller.pasteProperties(true) }
            MogaSeparator {}
            MogaMenuItem { text: "Match Sequence to Clip"; enabled: clipMenu.picked; onTriggered: window.controller.matchSequenceToSelection() }
            MogaMenuItem { text: "Reveal in Media"; keys: "Shift+F"; enabled: clipMenu.picked; onTriggered: window.controller.revealSelectedInMedia() }
            MogaSeparator {}
            MogaMenuItem { text: "Delete"; keys: "Backspace"; enabled: clipMenu.picked; onTriggered: window.controller.deleteSelection(false) }
            MogaMenuItem { text: "Ripple Delete"; keys: "Shift+Backspace"; enabled: clipMenu.picked; onTriggered: window.controller.deleteSelection(true) }
            MogaMenuItem { text: "Ripple Trim Start to Playhead"; keys: "Q"; onTriggered: window.controller.rippleTrim(false) }
            MogaMenuItem { text: "Ripple Trim End to Playhead"; keys: "W"; onTriggered: window.controller.rippleTrim(true) }
            MogaMenuItem { text: "Close All Gaps"; onTriggered: window.controller.closeAllGaps() }
            MogaSeparator {}
            MogaMenuItem { text: "Add Text"; keys: "Ctrl+T"; onTriggered: window.controller.addTitle() }
            MogaMenuItem { text: "Add Solid"; onTriggered: window.controller.addSolid() }
            MogaMenu {
                title: "Add Shape"
                MogaMenuItem { text: "Rectangle"; onTriggered: window.controller.addShape("rectangle") }
                MogaMenuItem { text: "Rounded Rectangle"; onTriggered: window.controller.addShape("rounded") }
                MogaMenuItem { text: "Ellipse"; onTriggered: window.controller.addShape("ellipse") }
                MogaMenuItem { text: "Triangle"; onTriggered: window.controller.addShape("triangle") }
                MogaMenuItem { text: "Polygon"; onTriggered: window.controller.addShape("polygon") }
                MogaMenuItem { text: "Star"; onTriggered: window.controller.addShape("star") }
                MogaMenuItem { text: "Line"; onTriggered: window.controller.addShape("line") }
            }
            MogaMenu {
                title: "Add Particles"
                MogaMenuItem { text: "Sparks"; onTriggered: window.controller.addParticles("sparks") }
                MogaMenuItem { text: "Snow"; onTriggered: window.controller.addParticles("snow") }
                MogaMenuItem { text: "Embers"; onTriggered: window.controller.addParticles("embers") }
                MogaMenuItem { text: "Fireflies"; onTriggered: window.controller.addParticles("fireflies") }
                MogaMenuItem { text: "Stars"; onTriggered: window.controller.addParticles("stars") }
                MogaMenuItem { text: "Confetti"; onTriggered: window.controller.addParticles("confetti") }
            }
            MogaSeparator {}
            MogaMenuItem { text: "Add Video Track"; onTriggered: window.controller.addTrack("video") }
            MogaMenuItem { text: "Add Audio Track"; onTriggered: window.controller.addTrack("audio") }
        }
        MogaMenu {
            title: "Mark"
            MogaMenuItem { text: "Set In"; keys: "I"; onTriggered: window.controller.setRangePoint(true) }
            MogaMenuItem { text: "Set Out"; keys: "O"; onTriggered: window.controller.setRangePoint(false) }
            MogaMenuItem { text: "Clear In"; keys: "Alt+I"; onTriggered: window.controller.clearRangePoint(true) }
            MogaMenuItem { text: "Clear Out"; keys: "Alt+O"; onTriggered: window.controller.clearRangePoint(false) }
            MogaMenuItem { text: "Clear In and Out"; keys: "Shift+X"; onTriggered: window.controller.clearRange() }
            MogaMenuItem { text: "Add Marker"; keys: "M"; onTriggered: window.controller.addMarker() }
            MogaMenuItem { objectName: "markerListMenu"; text: "Markers…"; enabled: window.controller.markers.length > 0; onTriggered: timeline.openMarkerPanel("") }
            MogaMenuItem { text: "Clear All Markers"; enabled: window.controller.markers.length > 0; onTriggered: window.clearMarkers() }
        }
        MogaMenu {
            title: "View"
            MogaMenuItem { text: "Zoom In"; keys: "Ctrl+="; onTriggered: timeline.zoomBy(window.zoomStep, timeline.laneWidth / 2) }
            MogaMenuItem { text: "Zoom Out"; keys: "Ctrl+-"; onTriggered: timeline.zoomBy(1 / window.zoomStep, timeline.laneWidth / 2) }
            MogaMenuItem { text: "Zoom to Fit"; keys: "Ctrl+0"; onTriggered: timeline.fit() }
            MogaSeparator {}
            MogaMenuItem { text: "Snapping"; keys: "N"; checkable: true; checked: window.controller.snapping; onTriggered: window.controller.snapping = checked }
            MogaMenuItem { text: "Sticky Edges"; keys: "Shift+R"; checkable: true; checked: timeline.sticky; onTriggered: timeline.toggleSticky() }
            MogaMenuItem { text: "Filmstrips"; checkable: true; checked: timeline.filmstrips; onTriggered: timeline.toggleFilmstrips() }
            MogaMenuItem { text: "Skimming"; keys: "K"; checkable: true; checked: timeline.skimming; onTriggered: timeline.toggleSkimming() }
            MogaMenuItem { text: "Audio Scrubbing"; keys: "Shift+S"; checkable: true; checked: timeline.audioScrub; onTriggered: timeline.toggleAudioScrub() }
            MogaMenuItem { text: "Loop Playback"; keys: "L"; checkable: true; checked: viewer.loop; onTriggered: viewer.loop = checked }
            MogaSeparator {}
            MogaMenuItem { text: "Full Screen Viewer"; keys: "F"; onTriggered: window.toggleViewerOnly() }
        }
        MogaMenu {
            title: "Window"
            MogaMenuItem { text: "Home"; keys: "Ctrl+Shift+H"; onTriggered: window.goHome() }
            MogaSeparator {}
            Repeater {
                model: workspace.workspaces
                delegate: MogaMenuItem {
                    required property var modelData
                    text: modelData.name.replace("&", "&&")
                    checkable: true
                    checked: workspace.current === modelData.key
                    onTriggered: workspace.applyPreset(modelData.key)
                }
            }
            MogaSeparator {}
            MogaMenuItem { text: "Media"; checkable: true; checked: window.mediaShown; onTriggered: window.mediaShown = checked }
            MogaMenuItem { text: "Effects"; onTriggered: workspace.showPanel("effects") }
            MogaMenuItem { text: "Text && Shapes"; onTriggered: workspace.showPanel("textShape") }
            MogaMenuItem { text: "Color"; onTriggered: workspace.showPanel("color") }
            MogaMenuItem { text: "Inspector"; checkable: true; checked: window.inspectorShown; onTriggered: window.inspectorShown = checked }
            MogaSeparator {}
            MogaMenuItem { text: "Show Previous Tab"; keys: "Ctrl+Shift+["; enabled: window.controller.tabs.length > 1; onTriggered: window.controller.activateNextTab(-1) }
            MogaMenuItem { text: "Show Next Tab"; keys: "Ctrl+Shift+]"; enabled: window.controller.tabs.length > 1; onTriggered: window.controller.activateNextTab(1) }
        }
        MogaMenu {
            title: "Help"
            MogaMenuItem { text: "Keyboard Shortcuts"; onTriggered: shortcutsDialog.open() }
            MogaSeparator {}
            MogaMenuItem { text: "About Moga Video Edit"; onTriggered: aboutDialog.open() }
        }
    }

        ProjectTabs {
            id: projectTab
            enabled: !window.controller.exporting
            anchors.left: appMenu.right
            anchors.leftMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(parent.width * 0.34, 560)
            height: 28
            onNewRequested: window.newProject(1920,1080,30)
            onCloseRequested: window.guarded(() => window.controller.closeTab())
            onCloseOthersRequested: window.closeOthers()
            controller: window.controller
        }
        Text {
            anchors.left: projectTab.right
            anchors.right: actions.left
            anchors.margins: 12
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideMiddle
            textFormat: Text.PlainText
            text: window.controller.status
            color: window.controller.statusIsError ? Theme.error : Theme.faint
            font.pixelSize: 11
        }
        Row {
            id: actions
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            MogaButton {
                id: workspaceButton
                objectName: "workspaceButton"
                anchors.verticalCenter: undefined
                text: "  " + (workspace.workspaces.find(w => w.key === workspace.current)?.name ?? "Editing")
                onClicked: workspaceMenu.popup(0, height + 4)
                TransportIcon { x: 8; anchors.verticalCenter: parent.verticalCenter; name: "layout"; tint: Theme.dim }
                leftPadding: 24
                MogaMenu {
                    id: workspaceMenu
                    Repeater {
                        model: workspace.workspaces
                        delegate: MogaMenuItem {
                            required property var modelData
                            text: modelData.name.replace("&", "&&")
                            checkable: true
                            checked: workspace.current === modelData.key
                            onTriggered: workspace.applyPreset(modelData.key)
                        }
                    }
                }
            }
            MogaButton {
                visible: window.controller.exporting
                text: "Exporting " + Math.round(window.controller.exportProgress * 100) + "%"
                onClicked: progressDialog.visible ? progressDialog.close() : progressDialog.open()
            }
            MogaButton {
                id: magicButton
                objectName: "magicButton"
                text: "Magic"
                // Settings > Magic > "Enable Magic" (the Mac's switch); default on.
                visible: { window.controller.prefsRevision; return window.controller.pref("magicEnabled", true) }
                leftPadding: 25
                TransportIcon {
                    x: 8
                    anchors.verticalCenter: parent.verticalCenter
                    width: 13
                    height: 13
                    name: "fx"
                    tint: Theme.text
                }
                Accessible.name: "Magic"
                onClicked: magicPopup.visible ? magicPopup.close() : magicPopup.open()

                Popup {
                    id: magicPopup
                    objectName: "magicPopup"
                    x: magicButton.width - width
                    y: magicButton.height + 4
                    width: 340
                    padding: 14
                    focus: true
                    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
                    background: Rectangle {
                        color: Theme.panel
                        border.color: Theme.hairline
                        radius: 8
                    }
                    contentItem: Column {
                        id: magicContent
                        spacing: 10
                        property string tab: "local" // the Mac's four tabs: local, claude, chatgpt (codex), antigravity (agy)

                        function agentInstalled(id) {
                            const state = window.controller.magicState();
                            const installed = state ? state.installed : null;
                            return installed ? installed[id] === true : false;
                        }
                        function runAgent() {
                            // Runs on a hidden draft over the app's own MCP; the result lands as one undo.
                            if (window.controller.magicAgentStart(magicContent.tab, magicPromptField.text, "", ""))
                                magicPromptField.text = "";
                        }

                        Row {
                            spacing: 4
                            MogaButton {
                                text: "Local"; checkable: true; checked: magicContent.tab === "local"
                                onClicked: magicContent.tab = "local"
                            }
                            MogaButton {
                                text: "Claude"; checkable: true; checked: magicContent.tab === "claude"
                                onClicked: magicContent.tab = "claude"
                            }
                            MogaButton {
                                text: "ChatGPT"; checkable: true; checked: magicContent.tab === "codex"
                                onClicked: magicContent.tab = "codex"
                            }
                            MogaButton {
                                text: "Antigravity"; checkable: true; checked: magicContent.tab === "agy"
                                onClicked: magicContent.tab = "agy"
                            }
                        }

                        // Local: the cut of this port (no AI, no key).
                        Label {
                            visible: magicContent.tab === "local"
                            width: parent.width
                            wrapMode: Text.WordWrap
                            text: window.controller.currentComposition
                                  ? "Open Main Comp to make a cut."
                                  : window.controller.composition.duration > 0
                                    ? "Improves the cut that's open: it keeps your shots and music, closes the gaps and evens out the sound. Undo brings the old edit back."
                                    : "Make a cut from your media library. Magic uses the longest music track it finds."
                            color: Theme.dim
                        }
                        MogaButton {
                            visible: magicContent.tab === "local"
                            objectName: "magicRunButton"
                            text: window.controller.magicRunning
                                  ? "Stop"
                                  : !window.controller.currentComposition && window.controller.composition.duration > 0
                                    ? "Improve the Edit" : "Make a Cut"
                            accented: true
                            enabled: window.controller.magicRunning ||
                                     (!window.controller.exporting && !window.controller.currentComposition)
                            onClicked: {
                                if (window.controller.magicRunning)
                                    window.controller.stopMagic()
                                else
                                    window.controller.startMagic()
                            }
                        }

                        // Claude, ChatGPT and Antigravity: an external agent works on a hidden draft
                        // of the project and the result is put on the timeline as one undo.
                        Label {
                            visible: magicContent.tab !== "local"
                            width: parent.width
                            wrapMode: Text.WordWrap
                            color: Theme.dim
                            text: magicContent.tab === "claude"
                                  ? "Claude Code works on a hidden draft of your project and hands it back as one undo. Needs the claude command installed and signed in."
                                  : magicContent.tab === "codex"
                                    ? "Codex (ChatGPT) works on a hidden draft of your project and hands it back as one undo. Needs the codex command installed and signed in."
                                    : "Antigravity works on a hidden draft of your project and hands it back as one undo. Needs the agy command installed and signed in."
                        }
                        Label {
                            visible: magicContent.tab !== "local" && !magicContent.agentInstalled(magicContent.tab)
                            width: parent.width
                            wrapMode: Text.WordWrap
                            color: Theme.faint
                            text: "Not found on this computer. Install it, sign in, and try again."
                        }
                        TextField {
                            id: magicPromptField
                            objectName: "magicPrompt"
                            visible: magicContent.tab !== "local"
                            width: parent.width
                            height: 28
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 8
                            rightPadding: 8
                            verticalAlignment: TextInput.AlignVCenter
                            placeholderText: "What should Magic do? (optional) @playhead @selected @in-out @clip: @marker: @folder:"
                            focusPolicy: Qt.ClickFocus
                            color: Theme.text
                            font.pixelSize: 11
                            enabled: !window.controller.magicRunning
                            background: Rectangle {
                                radius: 7
                                color: Theme.field
                                border.color: magicPromptField.activeFocus ? Theme.accent : Theme.stroke
                            }
                            onAccepted: magicContent.runAgent()
                        }
                        MogaButton {
                            objectName: "magicAgentRunButton"
                            visible: magicContent.tab !== "local"
                            text: window.controller.magicRunning
                                  ? "Stop"
                                  : magicContent.tab === "claude" ? "Ask Claude"
                                    : magicContent.tab === "codex" ? "Ask ChatGPT" : "Ask Antigravity"
                            accented: true
                            enabled: window.controller.magicRunning ||
                                     (magicContent.agentInstalled(magicContent.tab) && !window.controller.exporting
                                      && !window.controller.currentComposition)
                            onClicked: {
                                if (window.controller.magicRunning)
                                    window.controller.magicAgentStop()
                                else
                                    magicContent.runAgent()
                            }
                        }

                        Label {
                            width: parent.width
                            visible: text.length > 0
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                            text: window.controller.magicStatus
                            color: Theme.text
                        }
                    }
                }
            }
            MogaButton {
                text: "Export"
                accented: true
                font.bold: true
                enabled: window.controller.composition.duration > 0 && !window.controller.exporting
                onClicked: window.openExport()
            }
        }
        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: 1
            color: Theme.hairline
        }
    }

    // Files from outside: a project replaces the current one, anything else is imported.
    DropArea {
        id: fileDrop
        anchors.fill: parent
        onEntered: drag => drag.accepted = drag.hasUrls
        onDropped: drop => {
            if (!drop.hasUrls)
                return
            const urls = []
            for (const u of drop.urls)
                urls.push(u)
            drop.accept()
            if (urls.length === 1 && /\.(mogaproj|room|cutplay)$/i.test(urls[0].toString()))
                window.controller.open(urls[0])
            else
                { window.enterEditor(); window.controller.importUrls(urls) }
        }
    }

    // Every shortcut lives here; a focused text field keeps the keys it uses.
    // On macOS Qt reports Command as ControlModifier.
    // A plain Item, not a FocusScope: forceActiveFocus() has to take the focus back from a text field.
    Item {
        id: root
        visible: !window.showHome
        enabled: visible
        objectName: "root"
        anchors.fill: parent
        focus: true

        Keys.onPressed: event => {
            const c = window.controller
            const k = c.translateKey(event.key, event.modifiers) // a rebound key acts as its default
            if (!k.key) {
                event.accepted = false
                return
            }
            const ctrl = k.modifiers & Qt.ControlModifier
            const shift = k.modifiers & Qt.ShiftModifier
            const alt = k.modifiers & Qt.AltModifier
            let used = true
            if (ctrl && alt) {
                if (k.key === Qt.Key_P)
                    c.precomposeSelection()
                else if (k.key === Qt.Key_C)
                    c.copyProperties(false)
                else if (k.key === Qt.Key_V)
                    c.pasteProperties(false)
                else
                    used = false
            } else if (alt) {
                switch (k.key) {
                case Qt.Key_I: c.clearRangePoint(true); break
                case Qt.Key_O: c.clearRangePoint(false); break
                case Qt.Key_F: c.freezeFrame(); break
                case Qt.Key_R: c.reverseSelection(); break
                default: used = false
                }
            } else if (ctrl) {
                switch (k.key) {
                case Qt.Key_H: if (shift) window.goHome(); else used = false; break
                case Qt.Key_Comma: settingsDialog.open(); break
                case Qt.Key_Tab: c.activateNextTab(1); break
                case Qt.Key_Backtab: c.activateNextTab(-1); break
                // Show Previous / Next Tab. Shift turns [ and ] into { and } on most layouts.
                case Qt.Key_BracketLeft:
                case Qt.Key_BraceLeft: if (shift) c.activateNextTab(-1); else used = false; break
                case Qt.Key_BracketRight:
                case Qt.Key_BraceRight: if (shift) c.activateNextTab(1); else used = false; break
                case Qt.Key_Z: shift ? c.redo() : c.undo(); break
                case Qt.Key_Y: c.redo(); break
                case Qt.Key_S: shift ? saveDialog.open() : window.saveThen(null); break
                case Qt.Key_O: window.openProject(); break
                case Qt.Key_N: window.newProject(1920, 1080, 30); break
                case Qt.Key_I: importDialog.open(); break
                case Qt.Key_E: window.openExport(); break
                case Qt.Key_W: window.guarded(() => window.controller.closeTab()); break
                case Qt.Key_K: c.splitAtPlayhead(); break
                case Qt.Key_L: if (shift) c.detachAudio(); else used = false; break
                case Qt.Key_C: if (shift) c.copyProperties(true); else c.copySelection(); break
                case Qt.Key_V: if (shift) c.pasteProperties(true); else c.pasteClips(); break
                case Qt.Key_X: if (shift) used = false; else c.cutSelection(); break
                case Qt.Key_D: shift ? c.duplicateSelection() : window.addDissolve(); break
                case Qt.Key_T: c.addTitle(); break
                case Qt.Key_A: c.selectAll(); break
                case Qt.Key_Plus:
                case Qt.Key_Equal: timeline.zoomBy(window.zoomStep, timeline.laneWidth / 2); break
                case Qt.Key_Minus: timeline.zoomBy(1 / window.zoomStep, timeline.laneWidth / 2); break
                case Qt.Key_0: timeline.fit(); break
                default: used = false
                }
            } else {
                switch (k.key) {
                case Qt.Key_Space: if (!event.isAutoRepeat) c.togglePlay(); break
                case Qt.Key_Left: shift ? viewer.jumpEdit(-1) : c.step(-1); break
                case Qt.Key_Right: shift ? viewer.jumpEdit(1) : c.step(1); break
                case Qt.Key_Up: viewer.jumpEdit(-1); break
                case Qt.Key_Down: viewer.jumpEdit(1); break
                case Qt.Key_Home: c.playhead = 0; break
                case Qt.Key_End: c.playhead = c.composition.duration; break
                case Qt.Key_K: timeline.toggleSkimming(); break
                case Qt.Key_L: viewer.loop = !viewer.loop; break
                case Qt.Key_F: if (shift) c.revealSelectedInMedia(); else window.toggleViewerOnly(); break
                case Qt.Key_C: timeline.tool = "cut"; break
                case Qt.Key_V:
                case Qt.Key_A: timeline.tool = "select"; break
                case Qt.Key_N: c.snapping = !c.snapping; break
                case Qt.Key_R: if (shift) timeline.toggleSticky(); else c.toggleReveal("rotation"); break
                case Qt.Key_S: if (shift) timeline.toggleAudioScrub(); else c.toggleReveal("scale"); break
                case Qt.Key_U: c.toggleReveal("keyframed"); break
                case Qt.Key_P: c.toggleReveal("position"); break
                case Qt.Key_T: c.toggleReveal("opacity"); break
                case Qt.Key_I: c.setRangePoint(true); break
                case Qt.Key_O: c.setRangePoint(false); break
                case Qt.Key_X: if (shift) c.clearRange(); else used = false; break
                case Qt.Key_M: c.addMarker(); break
                case Qt.Key_Q: c.rippleTrim(false); break
                case Qt.Key_W: c.rippleTrim(true); break
                case Qt.Key_Delete:
                case Qt.Key_Backspace:
                    // A picked mask point goes first (Delete Point); otherwise the clips go.
                    if (c.penVertex >= 0 && c.penMask >= 0)
                        c.penDeleteVertex(c.penMask, c.penVertex)
                    else
                        c.deleteSelection(shift !== 0)
                    break
                case Qt.Key_G: window.penTool = !window.penTool; break
                case Qt.Key_Apostrophe: viewer.toggleViewerFlag("safeMargins"); break
                case Qt.Key_Escape:
                    if (window.penTool) {
                        window.penTool = false
                    } else if (c.maskTool !== "") {
                        c.maskTool = ""
                    } else if (window.viewerOnly) {
                        window.toggleViewerOnly()
                    } else {
                        c.clearSelection()
                        timeline.tool = "select"
                    }
                    break
                case Qt.Key_Plus:
                case Qt.Key_Equal: timeline.zoomBy(window.zoomStep, timeline.laneWidth / 2); break
                case Qt.Key_Minus: timeline.zoomBy(1 / window.zoomStep, timeline.laneWidth / 2); break
                case Qt.Key_Backslash: timeline.fit(); break
                case Qt.Key_Z: if (shift) timeline.fit(); else used = false; break
                default: used = false
                }
            }
            event.accepted = used
        }

        Workspace {
            id: workspace
            objectName: "editingWorkspace"
            anchors.fill: parent
            host: window
            onImportRequested: importDialog.open()
            onRenameRequested: (compId, name) => {
                renameDialog.compId = compId
                renameField.text = name
                renameDialog.open()
            }
        }
    }
    Binding {
        target: Theme
        property: "reboundKeys"
        value: {
            window.controller.prefsRevision
            const map = {}
            for (const a of window.controller.shortcutList())
                if (a.changed) {
                    const standard = window.controller.shortcutDefault(a.id)
                    map[standard] = a.keys.length ? a.keys[0] : ""
                }
            return map
        }
    }
    HomeScreen {
        keys: {
            const c = window.controller
            c.prefsRevision
            return { new: c.shortcutKeys("new"), open: c.shortcutKeys("open"),
                     importMedia: c.shortcutKeys("importMedia"), home: c.shortcutKeys("home") }
        }
        anchors.fill: parent
        visible: window.showHome
        tabs: window.controller.tabs
        tabDirty: window.controller.tabDirty
        activeTab: window.controller.activeTab
        hasWork: window.controller.tabs.length > 1 || window.controller.hasPath || window.controller.dirty
                 || window.controller.media.length > 0 || window.controller.composition.duration > 0
        activeSize: window.controller.composition.width + "×" + window.controller.composition.height
        dropping: fileDrop.containsDrag
        recents: visible ? window.history.items : []
        onVisibleChanged: if (visible) window.history.refresh()
        onCreateRequested: (w,h,fps) => window.newProject(w,h,fps)
        onOpenRequested: window.openProject()
        onImportRequested: importDialog.open()
        onReturnRequested: window.enterEditor()
        onRecentRequested: path => window.controller.open(window.history.local(path))
        onRevealRequested: path => window.history.reveal(path)
        onClearRequested: window.history.clear()
        onTabRequested: index => { window.controller.activateTab(index); window.enterEditor() }
    }
}

