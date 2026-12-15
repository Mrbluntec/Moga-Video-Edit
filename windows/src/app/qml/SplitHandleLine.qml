import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

// The Mac splitter: a 1 px line that answers over 9 px.
Rectangle {
    id: handle
    property bool vertical: false // true between panels stacked top to bottom
    implicitWidth: 1
    implicitHeight: 1
    color: SplitHandle.pressed ? Qt.rgba(Theme.ink.r, Theme.ink.g, Theme.ink.b, 0.45)
         : SplitHandle.hovered ? Theme.border : Theme.line
    containmentMask: Item {
        x: handle.vertical ? 0 : -4
        y: handle.vertical ? -4 : 0
        width: handle.vertical ? handle.width : 9
        height: handle.vertical ? 9 : handle.height
    }
}
