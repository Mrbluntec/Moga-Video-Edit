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
        case "fullScreen":
            path([3, 6.5, 3, 3, 6.5, 3])
            path([9.5, 3, 13, 3, 13, 6.5])
            path([13, 9.5, 13, 13, 9.5, 13])
            path([6.5, 13, 3, 13, 3, 9.5])
            break
        }
    }
}
