import QtQuick
import QtQuick.Controls.Basic
import QtMultimedia
import MogaVideoEdit

PanelFrame {
    id: monitor
    title: "Source"
    required property var controller
    property string assetId: ""
    readonly property var asset: controller.media.find(m => m.id === assetId) ?? null
    readonly property bool available: !!asset && !asset.offline
    readonly property bool still: available && asset.kind === "image"
    readonly property bool playable: available && ["video", "audio"].includes(asset.kind)
    readonly property bool failed: player.error !== MediaPlayer.NoError
    onVisibleChanged: if (!visible) player.pause()

    Connections {
        target: monitor.controller
        function onPlayingChanged() {
            if (monitor.controller.playing)
                player.pause()
        }
    }
    MediaPlayer {
        id: player
        source: monitor.playable ? monitor.asset.url : ""
        audioOutput: AudioOutput {}
        videoOutput: screen
    }
    Text {
        x: 10
        width: parent.width - 20
        height: 30
        verticalAlignment: Text.AlignVCenter
        color: Theme.text
        font.pixelSize: 11
        text: monitor.asset ? monitor.asset.name : "Source Monitor"
        textFormat: Text.PlainText
        elide: Text.ElideMiddle
    }
    Rectangle {
        x: 6
        y: 30
        width: parent.width - 12
        height: Math.max(0, parent.height - 104)
        color: "#101013"
        clip: true
        VideoOutput {
            id: screen
            anchors.fill: parent
            visible: monitor.playable && !monitor.failed && monitor.asset.kind === "video"
        }
        Image {
            id: poster
            anchors.fill: parent
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            sourceSize: Qt.size(1920, 1080)
            source: monitor.still ? monitor.asset.url : ""
        }
        Text {
            anchors.centerIn: parent
            width: parent.width - 24
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
            color: Theme.faint
            font.pixelSize: 12
            textFormat: Text.PlainText
            text: !monitor.asset ? "Select a file in Media to preview it here."
                  : !monitor.available ? "Missing file"
                  : monitor.still ? (poster.status === Image.Error ? "Image unavailable" : "")
                  : !monitor.playable ? "Preview unavailable"
                  : monitor.failed ? player.errorString
                  : monitor.asset.kind === "audio" ? monitor.asset.detail : ""
        }
    }
    Slider {
        id: scrub
        x: 8
        width: parent.width - 16
        anchors.bottom: controls.top
        height: 30
        focusPolicy: Qt.NoFocus
        enabled: monitor.playable && player.seekable
        from: 0
        to: Math.max(1, player.duration)
        value: player.position
        onMoved: player.position = Math.round(value)
    }
    Row {
        id: controls
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 9
        spacing: 6
        MogaButton {
            text: player.playbackState === MediaPlayer.PlayingState ? "Pause" : "Play"
            enabled: monitor.playable && !monitor.failed
            onClicked: {
                if (player.playbackState === MediaPlayer.PlayingState)
                    player.pause()
                else {
                    monitor.controller.pause()
                    player.play()
                }
            }
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            visible: monitor.width > 250 && monitor.playable
            color: Theme.text
            font.pixelSize: 11
            text: (player.position / 1000).toFixed(2) + " / " + (player.duration / 1000).toFixed(2) + " s"
        }
        MogaButton {
            text: "Insert"
            accented: true
            enabled: monitor.playable || monitor.still
            onClicked: {
                player.pause()
                monitor.controller.addAssetToTimeline(monitor.assetId, monitor.controller.playhead)
            }
        }
    }
}