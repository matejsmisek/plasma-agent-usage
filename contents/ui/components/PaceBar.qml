/*
    SPDX-FileCopyrightText: 2026 Chris, 2026 Matej Smisek
    SPDX-License-Identifier: GPL-3.0-or-later

    Compact panel indicator for the daily pace: how much of TODAY's slice of the
    weekly budget has been consumed.

    Follows the same panelStyle as the usage windows next to it (text / circular
    / bar) so the panel reads as one set of indicators. What still sets it apart
    is the colour (filling it is the goal, so "in progress" is the highlight
    colour rather than a usage colour) and the reference tick marking where a
    nominal day's share would end — visible only while behind, when today's
    catch-up slice is larger than a nominal day.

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
    property string panelStyle: "text"
    property bool vertical: false
    property real extraOpacity: 1.0
    // Height available on the panel, used by the bar style.
    property real panelHeight: 24

    // A rest day has no budget allocated, so there is nothing to fill.
    readonly property bool restDay: !!pace && pace.isWorkDay === false
    readonly property real fill: pace ? Math.max(0, Math.min(100, pace.dayFill)) : 0
    readonly property real marker: (!restDay && pace && pace.nominalMark < 99)
        ? pace.nominalMark : -1
    readonly property string readout: restDay
        ? "–" : Math.round(pace ? pace.dayPercent : 0) + ""

    readonly property bool isCircular: panelStyle === "circular"
    readonly property bool isBar: panelStyle === "bar"
    readonly property bool isText: !isCircular && !isBar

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

    visible: !!pace
    opacity: extraOpacity
    implicitWidth: content.implicitWidth
    implicitHeight: content.implicitHeight
    Layout.preferredWidth: implicitWidth
    Layout.preferredHeight: isBar ? (paceBar.panelHeight > 0 ? paceBar.panelHeight : 24)
                                  : implicitHeight
    Layout.alignment: Qt.AlignVCenter

    RowLayout {
        id: content
        anchors.centerIn: parent
        spacing: Kirigami.Units.smallSpacing

        // === TEXT STYLE ===
        Rectangle {
            visible: paceBar.isText
            Layout.preferredWidth: 10
            Layout.preferredHeight: 10
            radius: 5
            color: paceBar.restDay ? Kirigami.Theme.disabledTextColor : paceBar.barColor
        }
        PlasmaComponents.Label {
            visible: paceBar.isText
            text: paceBar.restDay ? "–" : paceBar.readout + "%"
            font.pixelSize: Kirigami.Theme.defaultFont.pixelSize
            font.bold: true
        }

        // === CIRCULAR STYLE ===
        Item {
            visible: paceBar.isCircular
            Layout.preferredWidth: 28
            Layout.preferredHeight: 28

            CircularProgress {
                anchors.fill: parent
                percent: paceBar.fill
                progressColor: paceBar.barColor
                markerPercent: paceBar.marker
            }
            PlasmaComponents.Label {
                anchors.centerIn: parent
                text: paceBar.readout
                font.pixelSize: 9
                font.bold: true
                color: paceBar.restDay
                    ? Kirigami.Theme.disabledTextColor : Kirigami.Theme.textColor
            }
        }

        // === BAR STYLE ===
        Item {
            visible: paceBar.isBar
            Layout.preferredWidth: 32
            Layout.preferredHeight: paceBar.panelHeight > 0 ? paceBar.panelHeight : 24

            Rectangle {
                id: track
                anchors.fill: parent
                radius: 3
                color: Kirigami.Theme.backgroundColor
                border.color: Kirigami.Theme.disabledTextColor
                border.width: 1

                Rectangle {
                    anchors.bottom: parent.bottom
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: 1
                    height: Math.max((parent.height - 2) * paceBar.fill / 100, 1)
                    radius: 2
                    color: paceBar.barColor
                    visible: !paceBar.restDay && paceBar.fill > 0
                }

                // Nominal-day tick, drawn across the bar at its height.
                Rectangle {
                    visible: paceBar.marker >= 0
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: 1
                    height: 1
                    color: Kirigami.Theme.textColor
                    opacity: 0.6
                    y: Math.round(1 + (track.height - 2) * (1 - paceBar.marker / 100))
                }
            }
            PlasmaComponents.Label {
                anchors.centerIn: parent
                text: paceBar.readout
                font.pixelSize: 9
                font.bold: true
                color: paceBar.restDay
                    ? Kirigami.Theme.disabledTextColor : Kirigami.Theme.textColor
            }
        }
    }
}
