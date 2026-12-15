import QtQuick
import MogaVideoEdit

// Guides over the viewer picture (SafeMarginsOverlay in UI/PreviewView.swift): Action Safe 90 % and Title Safe
// 80 %, the Reels/TikTok/Shorts zones, rule of thirds and a centre crosshair. Purely visual, never exported.
Item {
    id: overlay
    property bool safeMargins: false
    property bool socialSafe: false
    property bool thirds: false
    property bool crosshair: false
    // Hit tests go to what is underneath.
    enabled: false

    Canvas {
        id: canvas
        anchors.fill: parent
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        Connections {
            target: overlay
            function onSafeMarginsChanged() { canvas.requestPaint() }
            function onSocialSafeChanged() { canvas.requestPaint() }
            function onThirdsChanged() { canvas.requestPaint() }
            function onCrosshairChanged() { canvas.requestPaint() }
        }
        onPaint: {
            const g = getContext("2d")
            g.reset()
            const cw = width, ch = height
            const line = (x0, y0, x1, y1) => { g.moveTo(x0, y0); g.lineTo(x1, y1) }
            if (overlay.socialSafe) {
                const topH = ch * 0.14, botH = ch * 0.20, rightW = cw * 0.16
                g.fillStyle = Qt.rgba(1, 0.29, 0.43, 0.18)
                g.fillRect(0, 0, cw, topH)
                g.fillRect(0, ch - botH, cw, botH)
                g.fillRect(cw - rightW, topH, rightW, ch - topH - botH)
                g.strokeStyle = Qt.rgba(1, 0.29, 0.43, 0.55)
                g.lineWidth = 1
                g.setLineDash([4, 3])
                g.beginPath()
                g.rect(cw * 0.04, topH, cw - rightW - cw * 0.04, ch - topH - botH)
                g.stroke()
                g.setLineDash([])
            }
            if (overlay.thirds) {
                g.strokeStyle = Qt.rgba(1, 1, 1, 0.30)
                g.lineWidth = 0.75
                g.beginPath()
                for (let k = 1; k <= 2; ++k) {
                    line(cw * k / 3, 0, cw * k / 3, ch)
                    line(0, ch * k / 3, cw, ch * k / 3)
                }
                g.stroke()
            }
            if (overlay.safeMargins) {
                const ax = cw * 0.05, ay = ch * 0.05, aw = cw * 0.90, ah = ch * 0.90
                g.lineWidth = 1
                g.strokeStyle = Qt.rgba(0.769, 0.710, 0.992, 0.55) // #C4B5FD
                g.beginPath()
                g.rect(ax, ay, aw, ah)
                g.stroke()
                g.strokeStyle = Qt.rgba(1, 1, 1, 0.72)
                g.setLineDash([5, 4])
                g.beginPath()
                g.rect(cw * 0.10, ch * 0.10, cw * 0.80, ch * 0.80)
                g.stroke()
                g.setLineDash([])
                // Centre marks on the four edges of the Action Safe box, and a small cross in the middle.
                g.strokeStyle = Qt.rgba(1, 1, 1, 0.65)
                g.beginPath()
                line(cw / 2, ay, cw / 2, ay + 8)
                line(cw / 2, ay + ah, cw / 2, ay + ah - 8)
                line(ax, ch / 2, ax + 8, ch / 2)
                line(ax + aw, ch / 2, ax + aw - 8, ch / 2)
                line(cw / 2 - 7, ch / 2, cw / 2 + 7, ch / 2)
                line(cw / 2, ch / 2 - 7, cw / 2, ch / 2 + 7)
                g.stroke()
            }
            if (overlay.crosshair) {
                g.strokeStyle = Qt.rgba(0.639, 0.902, 0.208, 0.45) // #A3E635
                g.lineWidth = 0.75
                g.setLineDash([3, 3])
                g.beginPath()
                line(cw / 2, 0, cw / 2, ch)
                line(0, ch / 2, cw, ch / 2)
                g.stroke()
                g.setLineDash([])
                g.strokeStyle = Qt.rgba(0.639, 0.902, 0.208, 0.85)
                g.lineWidth = 1
                g.beginPath()
                g.arc(cw / 2, ch / 2, 5, 0, Math.PI * 2)
                g.stroke()
            }
        }
    }

    Text {
        visible: overlay.safeMargins
        x: overlay.width * 0.05 + 5
        y: overlay.height * 0.05 + 3
        text: "ACTION 90%"
        color: Qt.rgba(0.769, 0.710, 0.992, 0.7)
        font.pixelSize: 10
        font.family: Theme.mono
    }
    Text {
        visible: overlay.safeMargins
        x: overlay.width * 0.10 + 5
        y: overlay.height * 0.10 + 3
        text: "TITLE 80%"
        color: Qt.rgba(1, 1, 1, 0.78)
        font.pixelSize: 10
        font.family: Theme.mono
    }
    Text {
        visible: overlay.socialSafe
        x: 8
        y: 6
        text: "SOCIAL UI ZONE"
        color: Qt.rgba(1, 0.48, 0.58, 0.85)
        font.pixelSize: 10
        font.bold: true
        font.family: Theme.mono
    }
}
