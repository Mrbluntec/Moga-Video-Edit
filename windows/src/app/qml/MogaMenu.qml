import QtQuick
import QtQuick.Controls.Basic
import MogaVideoEdit

Menu {
    id: menu
    padding: 4
    delegate: MogaMenuItem {}
    background: Rectangle {
        implicitWidth: 250
        color: Theme.sheet
        border.color: Theme.stroke
        radius: 7
    }
}
