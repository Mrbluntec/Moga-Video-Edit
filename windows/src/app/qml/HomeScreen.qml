import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// Project home (UI/HomeView.swift).
Rectangle {
    id: home
    property var recents: [] // { path, name, ext, detail, missing }
    property var tabs: [] // titles of the open projects
    property var tabDirty: []
    property int activeTab: 0
    property bool hasWork: false // something is open: shows Return to Editor and the tab list
    property string activeSize // "WxH" of the active tab
    property bool dropping: false // files are being dragged over the window
    property string query
    property var keys: ({ new: ["Ctrl+N"], open: ["Ctrl+O"], importMedia: ["Ctrl+I"], home: ["Ctrl+Shift+H"] })
    Shortcut { enabled: home.visible; sequences: home.keys.new; onActivated: home.createRequested(1920,1080,30) }
    Shortcut { enabled: home.visible; sequences: home.keys.open; onActivated: home.openRequested() }
    Shortcut { enabled: home.visible; sequences: home.keys.importMedia; onActivated: home.importRequested() }
    Shortcut { enabled: home.visible; sequences: home.keys.home; onActivated: home.returnRequested() }

    signal createRequested(int width, int height, real fps)
    signal openRequested
    signal importRequested
    signal returnRequested
    signal recentRequested(string path)
    signal revealRequested(string path)
    signal clearRequested
    signal tabRequested(int index)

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
        property bool highlighted: false // Return to Editor: accent at 11 %
        property int tall: 32
        signal clicked
        width: parent ? parent.width : 0
        height: tall
        radius: 9
        color: accented ? Theme.accent
             : highlighted ? Qt.alpha(Theme.accent, rowHover.hovered ? 0.18 : 0.11)
             : rowHover.hovered ? Theme.raised : Qt.alpha(Theme.text, 0.03)
        border.width: accented ? 0 : 1
        border.color: highlighted ? Qt.alpha(Theme.accent, 0.35) : Qt.alpha(Theme.text, rowHover.hovered ? 0.14 : 0.06)
        HoverHandler { id: rowHover }
        TapHandler { onTapped: row.clicked() }
        Text {
            x: 12
            anchors.verticalCenter: parent.verticalCenter
            text: row.text
            color: row.accented ? Theme.accentText : row.highlighted || rowHover.hovered ? Theme.text : Theme.dim
            font.pixelSize: 12
            font.weight: row.accented ? Font.Bold : Font.Medium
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
        color: Theme.dim
        font.pixelSize: 11
        font.weight: Font.Bold
        font.family: Theme.mono
    }
    // A rounded dashed outline (QML's Rectangle border is always solid).
    component DashedFrame: Canvas {
        id: frame
        property real radius: 12
        property color lineColor: "white"
        property real lineWidth: 1
        property var dash: [5, 4]
        onLineColorChanged: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            if (width < 4 || height < 4)
                return
            ctx.strokeStyle = lineColor
            ctx.lineWidth = lineWidth
            ctx.setLineDash(dash)
            const x = lineWidth / 2, y = x, w = width - lineWidth, h = height - lineWidth, r = Math.min(radius, w / 2, h / 2)
            ctx.beginPath()
            ctx.moveTo(x + r, y)
            ctx.lineTo(x + w - r, y)
            ctx.arcTo(x + w, y, x + w, y + r, r)
            ctx.lineTo(x + w, y + h - r)
            ctx.arcTo(x + w, y + h, x + w - r, y + h, r)
            ctx.lineTo(x + r, y + h)
            ctx.arcTo(x, y + h, x, y + h - r, r)
            ctx.lineTo(x, y + r)
            ctx.arcTo(x, y, x + r, y, r)
            ctx.closePath()
            ctx.stroke()
        }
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
                    Row {
                        spacing: 5
                        Text { text: "STUDIO"; color: Theme.accent; font.pixelSize: 10; font.bold: true; font.family: Theme.mono }
                        Text { text: "· .mogaproj"; color: Theme.faint; font.pixelSize: 10; font.weight: Font.Medium; font.family: Theme.mono }
                    }
                }
            }
            SideRow { text: "New Project"; keys: "Ctrl+N"; accented: true; tall: 36; onClicked: home.createRequested(1920, 1080, 30) }
            SideRow { text: "Open Project…"; keys: "Ctrl+O"; onClicked: home.openRequested() }
            SideRow { text: "Import Media to New…"; keys: "Ctrl+I"; onClicked: home.importRequested() }
            SideRow { visible: home.hasWork; text: "Return to Editor"; keys: "Ctrl+Shift+H"; highlighted: true; onClicked: home.returnRequested() }
            Item { width: 1; height: 14; visible: home.hasWork }
            Caption { visible: home.hasWork; text: "OPEN IN WORKSPACE"; color: Theme.faint; font.pixelSize: 10; leftPadding: 4; bottomPadding: 4 }
            Repeater {
                model: home.hasWork ? home.tabs : []
                delegate: Rectangle {
                    id: tabRow
                    required property string modelData
                    required property int index
                    readonly property bool active: index === home.activeTab
                    width: parent.width
                    height: 28
                    radius: 6
                    color: tabHover.hovered ? Theme.raised : Qt.alpha(Theme.text, 0.04)
                    HoverHandler { id: tabHover }
                    TapHandler { onTapped: home.tabRequested(tabRow.index) }
                    Rectangle {
                        x: 10
                        anchors.verticalCenter: parent.verticalCenter
                        width: 6
                        height: 6
                        radius: 3
                        color: tabRow.active ? Theme.accent : Qt.alpha(Theme.text, 0.35)
                    }
                    Text {
                        x: 24
                        width: parent.width - x - (sizeText.visible ? sizeText.width + 18 : 10)
                        anchors.verticalCenter: parent.verticalCenter
                        text: tabRow.modelData + (home.tabDirty[tabRow.index] === true ? " •" : "")
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.text
                        font.pixelSize: 12
                        font.weight: Font.Medium
                    }
                    Text {
                        id: sizeText
                        visible: tabRow.active && home.activeSize !== ""
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        text: home.activeSize
                        color: Theme.faint
                        font.pixelSize: 10
                        font.family: Theme.mono
                    }
                }
            }
        }
        // What this build really does: the effects are drawn on the CPU and export is FFmpeg's.
        Rectangle {
            x: 14
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 14
            width: parent.width - 28
            height: badge.implicitHeight + 24
            radius: 9
            color: Qt.alpha(Theme.bg, 0.75)
            border.color: Qt.alpha(Theme.text, 0.08)
            Column {
                id: badge
                x: 12
                y: 12
                spacing: 6
                Row {
                    spacing: 6
                    Rectangle { width: 6; height: 6; radius: 3; y: 4; color: "#30D158" }
                    Text { text: "Engine Ready"; color: Theme.dim; font.pixelSize: 11; font.weight: Font.DemiBold }
                }
                Text {
                    text: "Unified AE 3D · 59 CPU FX\nMCP Tools · H.264 / ProRes / WebM"
                    color: Theme.faint
                    font.pixelSize: 10
                    font.family: Theme.mono
                    lineHeight: 1.2
                }
            }
        }
        Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: Theme.hairline }
    }

    Rectangle {
        visible: home.dropping
        z: 10
        anchors.fill: parent
        anchors.margins: 12
        radius: 12
        color: Qt.alpha(Theme.accent, 0.06)
        DashedFrame { anchors.fill: parent; radius: 12; lineColor: Theme.accent; lineWidth: 2; dash: [8, 6] }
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
                    Text { text: "Create a new sequence, choose a format preset, or reopen a .mogaproj file."; color: Theme.dim; font.pixelSize: 12 }
                }
                Field {
                    id: searchField
                    anchors.right: parent.right
                    width: 240
                    height: 30
                    leftPadding: 26
                    rightPadding: 24
                    placeholderText: "Search recent projects…"
                    onTextChanged: home.query = text
                    Text {
                        x: 9
                        anchors.verticalCenter: parent.verticalCenter
                        text: "⌕"
                        font.family: "Segoe UI Symbol"
                        color: Theme.faint
                        font.pixelSize: 14
                    }
                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        visible: searchField.text !== ""
                        text: "✕"
                        font.family: "Segoe UI Symbol"
                        color: Theme.faint
                        font.pixelSize: 10
                        TapHandler { onTapped: searchField.clear() }
                    }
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
                    Caption { anchors.verticalCenter: parent.verticalCenter; text: "W"; color: Theme.faint }
                    Field { id: customWidth; text: "1920"; font.family: Theme.mono; validator: IntValidator { bottom: 128; top: 7680 } }
                    Caption { anchors.verticalCenter: parent.verticalCenter; text: "H"; color: Theme.faint }
                    Field { id: customHeight; text: "1080"; font.family: Theme.mono; validator: IntValidator { bottom: 128; top: 7680 } }
                    Caption { anchors.verticalCenter: parent.verticalCenter; text: "FPS"; color: Theme.faint }
                    Repeater {
                        model: [24, 25, 30, 60]
                        delegate: MogaButton {
                            required property int modelData
                            height: 28
                            text: String(modelData)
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
                            { name: "Full HD 16:9", sub: "YouTube · Web", aspect: "16:9", w: 1920, h: 1080, fps: 30, tint: "#A3E635" },
                            { name: "4K UHD 16:9", sub: "Master · Cinema", aspect: "16:9", w: 3840, h: 2160, fps: 30, tint: "#38BDF8" },
                            { name: "Reels / TikTok", sub: "Vertical Social", aspect: "9:16", w: 1080, h: 1920, fps: 30, tint: "#C084FC" },
                            { name: "4K Vertical 60", sub: "Ultra Smooth", aspect: "9:16", w: 2160, h: 3840, fps: 60, tint: "#F472B6" },
                            { name: "Portrait 4:5", sub: "Instagram Feed", aspect: "4:5", w: 1080, h: 1350, fps: 30, tint: "#FB923C" },
                            { name: "Square 1:1", sub: "Ads · Social", aspect: "1:1", w: 1080, h: 1080, fps: 30, tint: "#2DD4BF" }
                        ]
                        delegate: Rectangle {
                            id: preset
                            required property var modelData
                            width: Math.min(220, Math.floor((presets.width - 12 * (presets.columns - 1)) / presets.columns))
                            height: 112
                            radius: 11
                            color: presetHover.hovered ? Theme.raised : Theme.panel
                            border.color: presetHover.hovered ? Qt.alpha(modelData.tint, 0.55) : Qt.alpha(Theme.text, 0.09)
                            HoverHandler { id: presetHover }
                            TapHandler {
                                onTapped: home.createRequested(preset.modelData.w, preset.modelData.h, preset.modelData.fps)
                            }
                            Item {
                                anchors.fill: parent
                                anchors.margins: 13
                                Rectangle {
                                    readonly property real ratio: preset.modelData.w / preset.modelData.h
                                    width: ratio >= 1 ? 26 : Math.max(14, 24 * ratio)
                                    height: ratio >= 1 ? Math.max(14, 26 / ratio) : 24
                                    radius: 3
                                    color: Qt.alpha(preset.modelData.tint, 0.12)
                                    border.width: 1.5
                                    border.color: Qt.alpha(preset.modelData.tint, presetHover.hovered ? 1 : 0.75)
                                }
                                Rectangle {
                                    anchors.right: parent.right
                                    width: aspectText.implicitWidth + 12
                                    height: aspectText.implicitHeight + 4
                                    radius: height / 2
                                    color: Qt.alpha(preset.modelData.tint, 0.14)
                                    Text {
                                        id: aspectText
                                        anchors.centerIn: parent
                                        text: preset.modelData.aspect
                                        color: preset.modelData.tint
                                        font.pixelSize: 10
                                        font.bold: true
                                        font.family: Theme.mono
                                    }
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
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                    }
                                    Text {
                                        text: preset.modelData.w + "×" + preset.modelData.h + " · " + preset.modelData.fps + " fps"
                                        color: Theme.dim
                                        font.pixelSize: 11
                                        font.family: Theme.mono
                                    }
                                    Text {
                                        text: preset.modelData.sub
                                        color: Theme.faint
                                        font.pixelSize: 10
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
                    Row {
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8
                        Caption { anchors.verticalCenter: parent.verticalCenter; text: "RECENT PROJECTS" }
                        Rectangle {
                            visible: home.shown.length > 0
                            anchors.verticalCenter: parent.verticalCenter
                            width: countText.implicitWidth + 12
                            height: countText.implicitHeight + 4
                            radius: height / 2
                            color: Qt.alpha(Theme.text, 0.08)
                            Text {
                                id: countText
                                anchors.centerIn: parent
                                text: home.shown.length
                                color: Theme.faint
                                font.pixelSize: 10
                                font.bold: true
                                font.family: Theme.mono
                            }
                        }
                    }
                    MogaButton {
                        anchors.right: parent.right
                        visible: home.recents.length > 0
                        text: "Clear Recents"
                        onClicked: home.clearRequested()
                    }
                }
                Rectangle {
                    visible: home.shown.length === 0
                    width: parent.width
                    height: emptyColumn.implicitHeight + 84
                    radius: 12
                    color: Qt.alpha(Theme.panel, 0.65)
                    DashedFrame { anchors.fill: parent; radius: 12; lineColor: Qt.alpha(Theme.text, 0.18) }
                    Column {
                        id: emptyColumn
                        anchors.centerIn: parent
                        spacing: 10
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "▤"
                            font.family: "Segoe UI Symbol"
                            color: Theme.faint
                            font.pixelSize: 28
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: home.query.trim() === "" ? "No recent projects yet" : "No projects match “" + home.query + "”"
                            textFormat: Text.PlainText
                            color: Theme.text
                            font.pixelSize: 14
                            font.weight: Font.DemiBold
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "Start from a preset above, open an existing .mogaproj file, or drop media anywhere here."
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
