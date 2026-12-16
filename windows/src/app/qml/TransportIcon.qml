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
        case "fullScreen":
            path([3, 6.5, 3, 3, 6.5, 3])
            path([9.5, 3, 13, 3, 13, 6.5])
            path([13, 9.5, 13, 13, 9.5, 13])
            path([6.5, 13, 3, 13, 3, 9.5])
            break
        }
    }
}
