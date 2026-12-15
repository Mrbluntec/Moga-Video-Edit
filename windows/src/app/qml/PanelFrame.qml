import QtQuick
import MogaVideoEdit

// A panel: on its own it shows one tab; inside a dock the dock draws the tabs.
Rectangle {
    id: frame
    property string title
    property bool headerShown: true
    default property alias content: body.data

    color: Theme.panel
    clip: true

    Rectangle {
        visible: frame.headerShown
        x: 6
        y: 1
        width: heading.implicitWidth + 22
        height: 26
        radius: 6
        color: Theme.tabSelected
        Text {
            id: heading
            anchors.centerIn: parent
            text: frame.title
            textFormat: Text.PlainText
            color: Theme.text
            font.pixelSize: 11
            font.weight: Font.DemiBold
        }
        Rectangle {
            x: 6
            width: parent.width - 12
            anchors.bottom: parent.bottom
            height: 2
            color: Theme.tabLine
        }
    }
    Rectangle {
        visible: frame.headerShown
        y: 28
        width: parent.width
        height: 1
        color: Theme.hairline
    }
    Item {
        id: body
        anchors.fill: parent
        anchors.topMargin: frame.headerShown ? 29 : 0
        clip: true
    }
}
