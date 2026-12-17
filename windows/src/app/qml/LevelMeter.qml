import QtQuick
import MogaVideoEdit

// A vertical level meter (UI/TimelinePanel.swift LevelMeter): grey, yellow from -12 dB, red from -3 dB,
// a short peak hold, and a red top while the signal is at full scale. Empties when playback stops.
Item {
    id: meter
    required property var controller
    property string track // "" is the output
    property int side: -1 // 0 left, 1 right, -1 the louder of both
    readonly property real floorDb: -60
    property real level: floorDb
    property real peak: floorDb
    property bool clipped: false
    property int held: 0

    function at(db) { return Math.max(0, Math.min(1, (db - floorDb) / -floorDb)) }
    Connections {
        target: meter.controller
        function onLevelsChanged() {
            const pair = meter.controller.levels[meter.track]
            if (meter.controller.levels[""] === undefined) {
                meter.level = meter.peak = meter.floorDb
                meter.clipped = false
                return
            }
            const db = !pair ? meter.floorDb : meter.side < 0 ? Math.max(pair[0], pair[1]) : pair[meter.side]
            meter.level = Math.max(db, meter.level - 2)
            meter.clipped = db >= -0.1
            if (db >= meter.peak) {
                meter.peak = db
                meter.held = 30
            } else if (meter.held > 0) {
                meter.held--
            } else {
                meter.peak = Math.max(meter.floorDb, meter.peak - 1)
            }
        }
    }
    Rectangle { anchors.fill: parent; color: Theme.lane }
    Rectangle {
        anchors.bottom: parent.bottom
        width: parent.width
        height: parent.height * meter.at(meter.level)
        color: meter.level > -3 ? "#F0503C" : meter.level > -12 ? "#F2B33D" : "#B9B9B4"
    }
    Rectangle {
        visible: meter.peak > meter.floorDb
        y: parent.height * (1 - meter.at(meter.peak))
        width: parent.width
        height: 1
        color: Theme.text
    }
    Rectangle { width: parent.width; height: 2; visible: meter.clipped; color: "#F0503C" }
}
