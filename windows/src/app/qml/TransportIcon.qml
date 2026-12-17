import QtQuick
import MogaVideoEdit

// Transport glyphs drawn on a 16 px grid: Windows would render the Unicode ones as colour emoji.
Canvas {
    id: icon
    property string name
    property color tint: Theme.text
    width: 16
    height: 16
    onNameChanged: requestPaint()
    onTintChanged: requestPaint()
    onPaint: {
        const g = getContext("2d")
        g.reset()
        g.scale(width / 16, height / 16)
        g.fillStyle = tint
        g.strokeStyle = tint
        g.lineWidth = 1.4
        function triangle(x0, x1) {
            g.beginPath()
            g.moveTo(x0, 3.5)
            g.lineTo(x1, 8)
            g.lineTo(x0, 12.5)
            g.closePath()
            g.fill()
        }
        function path(points) {
            g.beginPath()
            g.moveTo(points[0], points[1])
            for (let i = 2; i < points.length; i += 2)
                g.lineTo(points[i], points[i + 1])
            g.stroke()
        }
        switch (name) {
        case "chevronDown": path([3.5, 6, 8, 10.5, 12.5, 6]); break
        case "chevronRight": path([6, 3.5, 10.5, 8, 6, 12.5]); break
        case "play": triangle(4.5, 13); break
        case "pause": g.fillRect(4, 3.5, 3, 9); g.fillRect(9, 3.5, 3, 9); break
        case "stepBack": triangle(12, 5.5); g.fillRect(3, 3.5, 1.6, 9); break
        case "stepForward": triangle(4, 10.5); g.fillRect(11.4, 3.5, 1.6, 9); break
        case "previousEdit": triangle(9, 4); triangle(14, 9); g.fillRect(2, 3.5, 1.6, 9); break
        case "nextEdit": triangle(2, 7); triangle(7, 12); g.fillRect(12.4, 3.5, 1.6, 9); break
        case "loop":
            path([12, 5, 4, 5, 3, 6, 3, 9])
            path([4, 11, 12, 11, 13, 10, 13, 7])
            path([10, 2.8, 12.4, 5, 10, 7.2])
            path([6, 8.8, 3.6, 11, 6, 13.2])
            break
        case "clear":
            path([4, 4, 12, 12])
            path([12, 4, 4, 12])
            break
        case "guides": // viewfinder: a frame with a crosshair
            g.strokeRect(2.5, 3.5, 11, 9)
            path([8, 6.2, 8, 9.8])
            path([6.2, 8, 9.8, 8])
            break
        case "checker": // transparency grid
            g.strokeRect(3, 3, 10, 10)
            g.fillRect(3, 3, 5, 5)
            g.fillRect(8, 8, 5, 5)
            break
        case "bbox": // layer bounding box
            g.setLineDash([2, 1.5])
            g.strokeRect(3.5, 3.5, 9, 9)
            g.setLineDash([])
            for (const p of [[2, 2], [11, 2], [2, 11], [11, 11]])
                g.fillRect(p[0], p[1], 3, 3)
            break
        case "maskRect": // rectangle mask tool
            g.strokeRect(2.5, 4, 11, 8)
            g.fillRect(1.5, 3, 2.4, 2.4)
            g.fillRect(12.1, 10.6, 2.4, 2.4)
            break
        case "maskEllipse": // ellipse mask tool
            g.save()
            g.translate(8, 8)
            g.scale(1, 8 / 11)
            g.beginPath()
            g.arc(0, 0, 5.5, 0, Math.PI * 2)
            g.restore()
            g.stroke()
            g.fillRect(6.8, 2.8, 2.4, 2.4)
            g.fillRect(6.8, 10.8, 2.4, 2.4)
            break
        case "pen":
            g.beginPath()
            g.moveTo(3, 13)
            g.lineTo(3.8, 9.4)
            g.lineTo(10.6, 2.6)
            g.lineTo(13.4, 5.4)
            g.lineTo(6.6, 12.2)
            g.closePath()
            g.stroke()
            path([9, 4.2, 11.8, 7])
            break
        case "select": // arrow
            g.beginPath()
            g.moveTo(4, 2.5)
            g.lineTo(4, 12.5)
            g.lineTo(6.6, 10)
            g.lineTo(8.8, 14)
            g.lineTo(10.4, 13.2)
            g.lineTo(8.3, 9.3)
            g.lineTo(11.8, 9.3)
            g.closePath()
            g.fill()
            break
        case "cut": // scissors
            g.beginPath()
            g.arc(5, 12, 2, 0, Math.PI * 2)
            g.stroke()
            g.beginPath()
            g.arc(11, 12, 2, 0, Math.PI * 2)
            g.stroke()
            path([5.8, 10.2, 11.2, 2.8])
            path([10.2, 10.2, 4.8, 2.8])
            break
        case "media": // film frame
            g.strokeRect(2.5, 2.5, 11, 11)
            g.fillRect(2.5, 5.5, 11, 0.01)
            path([5.5, 2.5, 5.5, 13.5])
            path([10.5, 2.5, 10.5, 13.5])
            path([2.5, 6, 5.5, 6]); path([2.5, 10, 5.5, 10]); path([10.5, 6, 13.5, 6]); path([10.5, 10, 13.5, 10])
            break
        case "fx": // sparkle
            g.beginPath()
            g.moveTo(8, 1.5); g.lineTo(9.4, 6.6); g.lineTo(14.5, 8); g.lineTo(9.4, 9.4)
            g.lineTo(8, 14.5); g.lineTo(6.6, 9.4); g.lineTo(1.5, 8); g.lineTo(6.6, 6.6)
            g.closePath()
            g.stroke()
            break
        case "aa": // type
            path([2, 12.5, 5.5, 3.5, 9, 12.5])
            path([3.3, 9.5, 7.7, 9.5])
            g.beginPath(); g.arc(11.6, 10.4, 2, 0, Math.PI * 2); g.stroke()
            path([13.6, 8.4, 13.6, 12.5])
            break
        case "palette":
            g.beginPath(); g.arc(8, 8, 5.6, 0, Math.PI * 2); g.stroke()
            for (const d of [[5.2, 6.2], [8, 4.6], [10.8, 6.2]]) { g.beginPath(); g.arc(d[0], d[1], 0.9, 0, Math.PI * 2); g.fill() }
            g.beginPath(); g.arc(9.4, 10.6, 1.6, 0, Math.PI * 2); g.stroke()
            break
        case "program": // monitor
            g.strokeRect(2, 3, 12, 8)
            path([6, 13.5, 10, 13.5])
            break
        case "source": // play in frame
            g.strokeRect(2.5, 3.5, 11, 9)
            g.beginPath(); g.moveTo(6.8, 6); g.lineTo(10.4, 8); g.lineTo(6.8, 10); g.closePath(); g.fill()
            break
        case "inspector": // sliders
            path([2.5, 5, 13.5, 5]); path([2.5, 11, 13.5, 11])
            g.fillRect(5, 3.2, 2.4, 3.6); g.fillRect(9.5, 9.2, 2.4, 3.6)
            break
        case "info":
            g.beginPath(); g.arc(8, 8, 5.6, 0, Math.PI * 2); g.stroke()
            path([8, 7.2, 8, 11]); g.fillRect(7.3, 4.6, 1.4, 1.4)
            break
        case "home":
            g.beginPath(); g.moveTo(2.5, 8); g.lineTo(8, 3); g.lineTo(13.5, 8); g.stroke()
            g.beginPath(); g.moveTo(4, 7.2); g.lineTo(4, 13); g.lineTo(12, 13); g.lineTo(12, 7.2); g.stroke()
            break
        case "plus":
            path([8, 3.5, 8, 12.5]); path([3.5, 8, 12.5, 8])
            break
        case "list":
            path([6, 4.5, 13.5, 4.5]); path([6, 8, 13.5, 8]); path([6, 11.5, 13.5, 11.5])
            g.fillRect(2.5, 3.8, 1.6, 1.6); g.fillRect(2.5, 7.2, 1.6, 1.6); g.fillRect(2.5, 10.7, 1.6, 1.6)
            break
        case "grid":
            g.strokeRect(2.5, 2.5, 4.5, 4.5); g.strokeRect(9, 2.5, 4.5, 4.5)
            g.strokeRect(2.5, 9, 4.5, 4.5); g.strokeRect(9, 9, 4.5, 4.5)
            break
        case "textT":
            path([3.5, 4, 12.5, 4]); path([8, 4, 8, 12.5])
            break
        case "solid":
            g.fillRect(3, 3, 10, 10)
            break
        case "import": // tray with an arrow
            path([8, 2.5, 8, 9.5]); path([5, 6.8, 8, 9.8, 11, 6.8])
            path([2.8, 9.5, 2.8, 13, 13.2, 13, 13.2, 9.5])
            break
        case "layout":
            g.strokeRect(2.5, 3, 11, 10)
            path([2.5, 6, 13.5, 6]); path([6.5, 6, 6.5, 13])
            break
        case "lock":
            g.strokeRect(3.5, 7.5, 9, 6)
            g.beginPath(); g.arc(8, 7, 2.6, Math.PI, 0); g.stroke()
            break
        case "eye":
            g.beginPath(); g.moveTo(1.8, 8); g.quadraticCurveTo(8, 1.5, 14.2, 8); g.quadraticCurveTo(8, 14.5, 1.8, 8); g.stroke()
            g.beginPath(); g.arc(8, 8, 1.9, 0, Math.PI * 2); g.fill()
            break
        case "eyeOff": // an eye with a slash: the layer is hidden
            g.beginPath(); g.moveTo(1.8, 8); g.quadraticCurveTo(8, 1.5, 14.2, 8); g.quadraticCurveTo(8, 14.5, 1.8, 8); g.stroke()
            g.beginPath(); g.arc(8, 8, 1.9, 0, Math.PI * 2); g.fill()
            g.lineWidth = 1.6
            path([2.5, 13.5, 13.5, 2.5])
            break
        case "fullScreen":
            path([3, 6.5, 3, 3, 6.5, 3])
            path([9.5, 3, 13, 3, 13, 6.5])
            path([13, 9.5, 13, 13, 9.5, 13])
            path([6.5, 13, 3, 13, 3, 9.5])
            break
        }
    }
}
