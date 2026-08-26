/*
    SPDX-FileCopyrightText: 2026 Chris, 2026 Matej Smisek
    SPDX-License-Identifier: GPL-3.0-or-later

    Compact "loader" bar for the daily pace: how much of TODAY's slice of the
    weekly budget has been consumed. Always drawn horizontally (it reads as a
    loader that way in both panel orientations).

    Pure presentation: feed it a pace object from lib/pace.js.
*/

import QtQuick
import QtQuick.Layouts
import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami
import "../lib/pace.js" as Pace

Item {
    id: paceBar

    // A pace object (see lib/pace.js compute()), or null to hide.
    property var pace: null
    property real barWidth: 46
    property real barHeight: 12
    property real extraOpacity: 1.0

    // A rest day has no budget allocated, so there is nothing to fill.
    readonly property bool restDay: !!pace && pace.isWorkDay === false
    readonly property real fill: pace ? Math.max(0, Math.min(100, pace.dayFill)) : 0

    visible: !!pace
    implicitWidth: barWidth
    implicitHeight: barHeight
    Layout.preferredWidth: barWidth
    Layout.preferredHeight: barHeight
    Layout.alignment: Qt.AlignVCenter
    opacity: extraOpacity

    function themeColor(name) {
        switch (name) {
        case "positiveTextColor": return Kirigami.Theme.positiveTextColor
        case "neutralTextColor":  return Kirigami.Theme.neutralTextColor
        case "negativeTextColor": return Kirigami.Theme.negativeTextColor
        case "highlightColor":    return Kirigami.Theme.highlightColor
        case "disabledTextColor": return Kirigami.Theme.disabledTextColor
        }
        return Kirigami.Theme.textColor
    }
    readonly property color barColor: themeColor(Pace.paceColor(paceBar.pace))

    Rectangle {
        id: track
        anchors.centerIn: parent
        width: paceBar.barWidth
        height: paceBar.barHeight
        radius: height / 2
        color: Kirigami.Theme.backgroundColor
        border.color: Kirigami.Theme.disabledTextColor
        border.width: 1

        Rectangle {
            id: fillRect
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.margins: 1
            width: Math.max(0, (track.width - 2) * paceBar.fill / 100)
            radius: height / 2
            color: paceBar.barColor
            visible: !paceBar.restDay && width > 0

            Behavior on width {
                NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
            }
        }

        // "A nominal day's work ends here" tick. Only meaningful when the
        // catch-up slice is bigger than a nominal day, i.e. when behind.
        Rectangle {
            visible: !paceBar.restDay && paceBar.pace && paceBar.pace.nominalMark < 99
            width: 1
            color: Kirigami.Theme.textColor
            opacity: 0.55
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.topMargin: 1
            anchors.bottomMargin: 1
            x: Math.round(1 + (track.width - 2) * (paceBar.pace ? paceBar.pace.nominalMark : 100) / 100)
        }

        PlasmaComponents.Label {
            anchors.centerIn: parent
            text: paceBar.restDay ? "–" : Math.round(paceBar.pace ? paceBar.pace.dayPercent : 0) + "%"
            font.pixelSize: 9
            font.bold: true
            color: paceBar.restDay ? Kirigami.Theme.disabledTextColor : Kirigami.Theme.textColor
        }
    }
}
