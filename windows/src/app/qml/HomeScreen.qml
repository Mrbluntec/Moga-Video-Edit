import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// Project home (UI/HomeView.swift).
Rectangle {
    id: home
    property var recents: [] // { path, name, ext, detail, missing }
    property var workspaces: [] // { key, name }
    property string query
    Shortcut { enabled: home.visible; sequence: "Ctrl+N"; onActivated: home.createRequested(1920,1080,30) }
    Shortcut { enabled: home.visible; sequence: "Ctrl+O"; onActivated: home.openRequested() }
    Shortcut { enabled: home.visible; sequence: "Ctrl+I"; onActivated: home.importRequested() }
    Shortcut { enabled: home.visible; sequence: "Ctrl+Shift+H"; onActivated: home.returnRequested() }

    signal createRequested(int width, int height, real fps)
    signal openRequested
    signal importRequested
    signal returnRequested
    signal recentRequested(string path)
    signal revealRequested(string path)
    signal clearRequested
    signal workspaceRequested(string key)

    readonly property var shown: {
        const q = query.trim().toLowerCase()
        return q === "" ? recents : recents.filter(r => r.path.toLowerCase().indexOf(q) >= 0)
    }

    color: Theme.bg

    // Clicks do not fall through to the editor underneath.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onWheel: wheel => wheel.accepted = true
    }

    component SideRow: Rectangle {
        id: row
        property string text
        property string keys
        property bool accented: false
        property int tall: 28
        signal clicked
        width: parent ? parent.width : 0
        height: tall
        radius: 9
        color: accented ? Theme.accent : rowHover.hovered ? Theme.hover : "transparent"
        HoverHandler { id: rowHover }
        TapHandler { onTapped: row.clicked() }
        Text {
            x: 12
            anchors.verticalCenter: parent.verticalCenter
            text: row.text
            color: row.accented ? Theme.accentText : Theme.text
            font.pixelSize: 12
            font.weight: row.accented ? Font.Bold : Font.Normal
        }
        Text {
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            text: row.keys
            color: row.accented ? Theme.accentText : Theme.faint
            font.pixelSize: 10
        }
    }
    component Caption: Text {
        color: Theme.faint
        font.pixelSize: 10
        font.weight: Font.DemiBold
        font.letterSpacing: 1.6
    }
    component Field: TextField {
        implicitWidth: 76
        implicitHeight: 28
        font.pixelSize: 12
        color: Theme.text
        placeholderTextColor: Theme.faint
        background: Rectangle {
            radius: 7
            color: Theme.sheetField
            border.color: parent.activeFocus ? Theme.accent : Theme.stroke
        }
    }

    Rectangle {
        id: sidebar
        width: 256
        height: parent.height
        color: Theme.panel

        Column {
            x: 14
            y: 16
            width: parent.width - 28
            spacing: 4
            Row {
                spacing: 10
                bottomPadding: 12
                Rectangle {
                    width: 36
                    height: 36
                    radius: 9
                    gradient: Gradient {
                        GradientStop { position: 0; color: Theme.clipVideo }
                        GradientStop { position: 1; color: Theme.accent }
                    }
                    Text {
                        anchors.centerIn: parent
                        text: "M"
                        color: Theme.text
                        font.pixelSize: 18
                        font.bold: true
                    }
                }
                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    Text { text: "Moga Video Edit"; color: Theme.text; font.pixelSize: 14; font.bold: true }
                    Text { text: "STUDIO · .mogaproj"; color: Theme.faint; font.pixelSize: 10; font.family: Theme.mono }
                }
            }
            SideRow { text: "New Project"; keys: "Ctrl+N"; accented: true; tall: 36; onClicked: home.createRequested(1920, 1080, 30) }
            SideRow { text: "Open Project…"; keys: "Ctrl+O"; onClicked: home.openRequested() }
            SideRow { text: "Import Media to New…"; keys: "Ctrl+I"; onClicked: home.importRequested() }
            SideRow { text: "Return to Editor"; keys: "Ctrl+Shift+H"; onClicked: home.returnRequested() }
            Item { width: 1; height: 14 }
            Caption { text: "OPEN IN WORKSPACE"; leftPadding: 12; bottomPadding: 4 }
            Repeater {
                model: home.workspaces
                delegate: SideRow {
                    required property var modelData
                    text: modelData.name
                    onClicked: home.workspaceRequested(modelData.key)
                }
            }
        }
        Row {
            x: 18
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 16
            spacing: 8
            Rectangle { width: 8; height: 8; radius: 4; y: 3; color: "#30D158" }
            Column {
                Text { text: "Engine Ready"; color: Theme.text; font.pixelSize: 11; font.weight: Font.DemiBold }
                Text { text: "FFmpeg · H.264 · ProRes export"; color: Theme.faint; font.pixelSize: 10 }
            }
        }
        Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: Theme.hairline }
    }

    Flickable {
        id: flick
        anchors.left: sidebar.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        contentHeight: main.height + 56
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: ScrollBar {}

        Column {
            id: main
            x: 28
            y: 28
            width: flick.width - 56
            spacing: 26

            Item {
                width: parent.width
                height: 40
                Column {
                    spacing: 2
                    Text { text: "Projects & Compositions"; color: Theme.text; font.pixelSize: 20; font.bold: true }
                    Text { text: "Start a composition or pick up where you left off"; color: Theme.dim; font.pixelSize: 12 }
                }
                Field {
                    anchors.right: parent.right
                    width: 240
                    height: 30
                    placeholderText: "Search recent projects…"
                    onTextChanged: home.query = text
                }
            }

            Column {
                width: parent.width
                spacing: 10
                Item {
                    width: parent.width
                    height: 26
                    Caption { text: "NEW COMPOSITION"; anchors.verticalCenter: parent.verticalCenter }
                    MogaButton {
                        anchors.right: parent.right
                        text: "Custom Size…"
                        checked: custom.visible
                        onClicked: custom.visible = !custom.visible
                    }
                }
                Row {
                    id: custom
                    visible: false
                    spacing: 8
                    property int fps: 30
                    readonly property bool valid: customWidth.acceptableInput && customHeight.acceptableInput
                    Field { id: customWidth; text: "1920"; validator: IntValidator { bottom: 128; top: 7680 } }
                    Text { anchors.verticalCenter: parent.verticalCenter; text: "×"; color: Theme.faint }
                    Field { id: customHeight; text: "1080"; validator: IntValidator { bottom: 128; top: 7680 } }
                    Repeater {
                        model: [24, 25, 30, 60]
                        delegate: MogaButton {
                            required property int modelData
                            height: 28
                            text: modelData + " fps"
                            checked: custom.fps === modelData
                            onClicked: custom.fps = modelData
                        }
                    }
                    MogaButton {
                        height: 28
                        accented: true
                        enabled: custom.valid
                        text: "Create Composition"
                        onClicked: home.createRequested(parseInt(customWidth.text), parseInt(customHeight.text), custom.fps)
                    }
                }
                Flow {
                    id: presets
                    width: parent.width
                    spacing: 12
                    readonly property int columns: Math.max(1, Math.floor((width + 12) / 177))
                    Repeater {
                        model: [
                            { name: "Full HD", w: 1920, h: 1080, fps: 30, tint: "#A3E635" },
                            { name: "4K UHD", w: 3840, h: 2160, fps: 30, tint: "#38BDF8" },
                            { name: "Reels / TikTok", w: 1080, h: 1920, fps: 30, tint: "#C084FC" },
                            { name: "4K Vertical 60", w: 2160, h: 3840, fps: 60, tint: "#F472B6" },
                            { name: "Portrait 4:5", w: 1080, h: 1350, fps: 30, tint: "#FB923C" },
                            { name: "Square", w: 1080, h: 1080, fps: 30, tint: "#2DD4BF" }
                        ]
                        delegate: Rectangle {
                            id: preset
                            required property var modelData
                            width: Math.min(220, Math.floor((presets.width - 12 * (presets.columns - 1)) / presets.columns))
                            height: 112
                            radius: 11
                            color: presetHover.hovered ? Theme.sheetHover : Theme.panel
                            border.color: presetHover.hovered ? modelData.tint : Theme.stroke
                            HoverHandler { id: presetHover }
                            TapHandler {
                                onTapped: home.createRequested(preset.modelData.w, preset.modelData.h, preset.modelData.fps)
                            }
                            Item {
                                anchors.fill: parent
                                anchors.margins: 13
                                Rectangle {
                                    readonly property real aspect: preset.modelData.w / preset.modelData.h
                                    width: aspect >= 1 ? 40 : 40 * aspect
                                    height: aspect >= 1 ? 40 / aspect : 40
                                    radius: 3
                                    color: "transparent"
                                    border.width: 2
                                    border.color: preset.modelData.tint
                                }
                                Column {
                                    anchors.bottom: parent.bottom
                                    width: parent.width
                                    spacing: 2
                                    Text {
                                        width: parent.width
                                        text: preset.modelData.name
                                        elide: Text.ElideRight
                                        color: Theme.text
                                        font.pixelSize: 12
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        text: preset.modelData.w + "×" + preset.modelData.h + " @ " + preset.modelData.fps
                                        color: Theme.faint
                                        font.pixelSize: 10
                                        font.family: Theme.mono
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Column {
                width: parent.width
                spacing: 10
                Item {
                    width: parent.width
                    height: 26
                    Caption {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "RECENT PROJECTS  " + home.recents.length
                    }
                    MogaButton {
                        anchors.right: parent.right
                        visible: home.recents.length > 0
                        text: "Clear Recents"
                        onClicked: home.clearRequested()
                    }
                }
                Rectangle {
                    visible: home.recents.length === 0
                    width: parent.width
                    height: 120
                    radius: 11
                    color: "transparent"
                    border.color: Theme.stroke
                    Column {
                        anchors.centerIn: parent
                        spacing: 10
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "No recent projects yet"
                            color: Theme.dim
                            font.pixelSize: 12
                        }
                        MogaButton {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "Open .mogaproj…"
                            onClicked: home.openRequested()
                        }
                    }
                }
                Text {
                    visible: home.recents.length > 0 && home.shown.length === 0
                    text: "No project matches your search"
                    color: Theme.faint
                    font.pixelSize: 12
                }
                Flow {
                    id: cards
                    width: parent.width
                    spacing: 12
                    readonly property int columns: Math.max(1, Math.floor((width + 12) / 242))
                    Repeater {
                        model: home.shown
                        delegate: Rectangle {
                            id: card
                            required property var modelData
                            width: Math.min(300, Math.floor((cards.width - 12 * (cards.columns - 1)) / cards.columns))
                            height: 130
                            radius: 11
                            color: cardHover.hovered ? Theme.sheetHover : Theme.panel
                            border.color: cardHover.hovered ? Theme.border : Theme.stroke
                            HoverHandler { id: cardHover }
                            MouseArea {
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                onClicked: mouse => {
                                    if (mouse.button === Qt.RightButton)
                                        cardMenu.popup()
                                    else if (!card.modelData.missing)
                                        home.recentRequested(card.modelData.path)
                                }
                            }
                            Rectangle {
                                x: 1
                                y: 1
                                width: parent.width - 2
                                height: 68
                                radius: 10
                                opacity: card.modelData.missing ? 0.35 : 1
                                gradient: Gradient {
                                    orientation: Gradient.Horizontal
                                    GradientStop { position: 0; color: Theme.clipVideo }
                                    GradientStop { position: 1; color: Theme.well }
                                }
                                Rectangle {
                                    x: 9
                                    y: 9
                                    width: chip.implicitWidth + 10
                                    height: 17
                                    radius: 4
                                    color: Theme.bg
                                    Text {
                                        id: chip
                                        anchors.centerIn: parent
                                        text: card.modelData.ext
                                        color: Theme.accent
                                        font.pixelSize: 9
                                        font.family: Theme.mono
                                    }
                                }
                            }
                            Column {
                                x: 11
                                y: 76
                                width: parent.width - 22
                                spacing: 2
                                Text {
                                    width: parent.width
                                    text: card.modelData.name
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: Theme.text
                                    font.pixelSize: 12
                                    font.weight: Font.DemiBold
                                }
                                Text {
                                    text: card.modelData.detail
                                    color: card.modelData.missing ? Theme.error : Theme.faint
                                    font.pixelSize: 10
                                }
                                Text {
                                    width: parent.width
                                    text: card.modelData.path
                                    textFormat: Text.PlainText
                                    elide: Text.ElideMiddle
                                    color: Theme.faint
                                    font.pixelSize: 9
                                }
                            }
                            MogaMenu {
                                id: cardMenu
                                MogaMenuItem {
                                    text: "Open Project"
                                    enabled: !card.modelData.missing
                                    onTriggered: {
                                        const h = home, path = card.modelData.path
                                        Qt.callLater(() => h.recentRequested(path))
                                    }
                                }
                                MogaMenuItem {
                                    text: "Reveal in Explorer"
                                    enabled: !card.modelData.missing
                                    onTriggered: home.revealRequested(card.modelData.path)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
