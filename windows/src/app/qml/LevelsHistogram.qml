import QtQuick
import MogaVideoEdit

// Levels' histogram (Mac LevelsHistogram): the tones of the clip's own picture at the playhead, before Levels, with
// the black, middle and white lines to drag and what is past the ends shaded.
Rectangle {
    id: graph
    required property var controller
    required property var selected
    readonly property real black: selected.levels?.black ?? 0
    readonly property real white: selected.levels?.white ?? 255
    readonly property real mid: selected.levelsMid ?? 127.5
    // The frame asked for; it waits for the playhead to rest, and stays put while playing.
    readonly property string wanted: {
        if (!visible || selected.histogramUrl === undefined)
            return ""
        const ink = Theme.ink.toString().slice(-6)
        return "image://histogram/" + (selected.histogramTime < 0 ? "-1" : selected.histogramTime.toFixed(2)) + "/"
            + Qt.btoa(encodeURIComponent(selected.histogramUrl.toString())).replace(/\//g, "_") + "/" + ink
    }
    onWantedChanged: rest.restart()

    objectName: "levelsHistogram"
    width: parent ? parent.width : 0
    height: 64
    radius: 7
    color: Theme.field

    Timer {
        id: rest
        interval: 120
        onTriggered: if (graph.controller.playing) restart(); else picture.source = graph.wanted
    }
    Image {
        id: picture
        objectName: "levelsHistogramPicture"
        anchors.fill: parent
        asynchronous: true
        retainWhileLoading: true
        opacity: 0.32
    }
    Rectangle { width: graph.width * graph.black / 255; height: graph.height; color: "#66000000" }
    Rectangle { x: graph.width * graph.white / 255; width: graph.width - x; height: graph.height; color: "#66000000" }
    Repeater {
        model: [graph.black, graph.white, graph.mid]
        Rectangle {
            required property real modelData
            required property int index
            x: Math.min(graph.width - 1, Math.max(0, graph.width * modelData / 255 - 0.5))
            width: 1
            height: graph.height
            color: Theme.dim
            opacity: index === 2 ? 0.55 : 1
        }
    }
    MouseArea {
        property int line: -1
        property int over: -1
        anchors.fill: parent
        hoverEnabled: true
        preventStealing: true
        cursorShape: line >= 0 || over >= 0 ? Qt.SizeHorCursor : Qt.ArrowCursor
        // Black or white win over the middle when they are level.
        function near(x) {
            let best = -1, distance = 6.001
            for (const [i, v] of [graph.black, graph.white, graph.mid].entries()) {
                const d = Math.abs(x - width * v / 255)
                if (d < distance) {
                    distance = d
                    best = i
                }
            }
            return best
        }
        onPressed: mouse => {
            line = near(mouse.x)
            if (line >= 0)
                graph.controller.beginEdit("Levels")
            else
                mouse.accepted = false
        }
        onPositionChanged: mouse => {
            over = near(mouse.x)
            if (line < 0)
                return
            const v = Math.round(Math.min(1, Math.max(0, mouse.x / width)) * 255)
            if (line === 0)
                graph.controller.setClipValue("levels.black", Math.min(v, 254))
            else if (line === 1)
                graph.controller.setClipValue("levels.white", Math.max(v, 1))
            else
                graph.controller.setClipValue("levels.mid", v)
        }
        onReleased: finish()
        onCanceled: finish()
        function finish() {
            if (line >= 0)
                graph.controller.endEdit()
            line = -1
        }
    }
}
