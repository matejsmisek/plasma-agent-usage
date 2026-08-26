/*
    SPDX-FileCopyrightText: 2026 Chris, 2026 Matej Smisek
    SPDX-License-Identifier: GPL-3.0-or-later

    Popup block for the daily pace: today's slice as a bar, the shortfall
    against the schedule, and a per-working-day strip showing what each day
    actually consumed.

    Pure presentation: feed it a pace object from lib/pace.js.
*/

import QtQuick
import QtQuick.Layouts
import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami
import "../lib/pace.js" as Pace

ColumnLayout {
    id: paceSection

    property var pace: null
    // Translation function injected by the parent: tr(text) -> string
    property var trFn: (function(t){ return t })

    visible: !!pace
    Layout.fillWidth: true
    spacing: Kirigami.Units.smallSpacing

    function tr(t) { return paceSection.trFn ? paceSection.trFn(t) : t }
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

    readonly property color barColor: themeColor(Pace.paceColor(paceSection.pace))
    readonly property bool restDay: !!pace && pace.isWorkDay === false
    // Round for display only; the underlying numbers stay fractional.
    function pp(v) { return Math.round(v) }

    // ---- header: "Today (Wed)" + the day's own percentage ----
    RowLayout {
        Layout.fillWidth: true

        PlasmaComponents.Label {
            text: paceSection.pace
                ? paceSection.tr("Today") + " (" + paceSection.tr(paceSection.pace.weekday) + ")"
                : ""
            font.bold: true
        }
        Item { Layout.fillWidth: true }
        PlasmaComponents.Label {
            text: paceSection.restDay
                ? paceSection.tr("Rest day")
                : Math.round(paceSection.pace ? paceSection.pace.dayPercent : 0) + "%"
            color: paceSection.restDay ? Kirigami.Theme.disabledTextColor : paceSection.barColor
            font.bold: true
        }
    }

    // ---- today's slice ----
    Rectangle {
        id: dayTrack
        Layout.fillWidth: true
        height: 10
        radius: 5
        color: Kirigami.Theme.backgroundColor
        border.color: Kirigami.Theme.disabledTextColor
        border.width: 1

        Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: paceSection.pace
                ? Math.max(0, parent.width * Math.min(paceSection.pace.dayFill, 100) / 100)
                : 0
            radius: 5
            color: paceSection.barColor
            visible: !paceSection.restDay && width > 0
        }

        // Where a nominal day's share ends inside a grown catch-up slice.
        Rectangle {
            visible: !paceSection.restDay && paceSection.pace
                && paceSection.pace.nominalMark < 99
            width: 1
            color: Kirigami.Theme.textColor
            opacity: 0.55
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            x: Math.round(parent.width * (paceSection.pace ? paceSection.pace.nominalMark : 100) / 100)
        }
    }

    // ---- what today's slice actually spans ----
    PlasmaComponents.Label {
        visible: !paceSection.restDay && !!paceSection.pace
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        font.pixelSize: Kirigami.Theme.smallFont.pixelSize
        color: Kirigami.Theme.disabledTextColor
        text: {
            if (!paceSection.pace) return ""
            var p = paceSection.pace
            var span = paceSection.tr("Slice") + " " + paceSection.pp(p.floor) + "% → "
                     + paceSection.pp(p.ceiling) + "%"
            if (p.needPp > 0.5) {
                return span + "  ·  " + paceSection.pp(p.needPp) + "pp "
                     + paceSection.tr("to go")
            }
            return span + "  ·  " + paceSection.tr("slice complete")
        }
    }

    // ---- verdict against the schedule ----
    PlasmaComponents.Label {
        visible: !!paceSection.pace
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        font.pixelSize: Kirigami.Theme.smallFont.pixelSize
        font.bold: true
        color: {
            if (!paceSection.pace) return Kirigami.Theme.textColor
            if (paceSection.pace.status === "behind") return Kirigami.Theme.neutralTextColor
            if (paceSection.pace.status === "ahead") return Kirigami.Theme.positiveTextColor
            return Kirigami.Theme.positiveTextColor
        }
        text: {
            if (!paceSection.pace) return ""
            var p = paceSection.pace
            if (p.status === "behind") {
                var days = Math.round(p.daysBehind * 10) / 10
                return paceSection.tr("Behind by") + " " + paceSection.pp(p.deficitPp) + "pp"
                     + "  (~" + days + " " + paceSection.tr("days") + ")"
            }
            if (p.status === "ahead") {
                return paceSection.tr("Ahead of schedule by") + " "
                     + paceSection.pp(p.weeklyPercent - p.ceiling) + "pp"
            }
            return paceSection.tr("On schedule")
        }
    }

    // ---- per-day strip ----
    PlasmaComponents.Label {
        visible: !!paceSection.pace && paceSection.pace.strip.length > 0
        text: paceSection.tr("By Day")
        font.bold: true
        font.pixelSize: Kirigami.Theme.smallFont.pixelSize
    }

    RowLayout {
        Layout.fillWidth: true
        visible: !!paceSection.pace && paceSection.pace.strip.length > 0
        spacing: Kirigami.Units.smallSpacing

        Repeater {
            model: paceSection.pace ? paceSection.pace.strip : []

            delegate: ColumnLayout {
                id: dayCell
                required property var modelData
                Layout.fillWidth: true
                spacing: 2

                // weekday initial, emphasised for today
                PlasmaComponents.Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: paceSection.tr(dayCell.modelData.weekday)
                    font.pixelSize: Kirigami.Theme.smallFont.pixelSize
                    font.bold: dayCell.modelData.isToday
                    color: dayCell.modelData.isToday
                        ? Kirigami.Theme.textColor
                        : Kirigami.Theme.disabledTextColor
                }

                // that day's consumption against its own share
                Rectangle {
                    Layout.fillWidth: true
                    height: 22
                    radius: 3
                    color: Kirigami.Theme.backgroundColor
                    border.color: dayCell.modelData.isToday
                        ? Kirigami.Theme.highlightColor
                        : Kirigami.Theme.disabledTextColor
                    border.width: dayCell.modelData.isToday ? 2 : 1

                    // Unobserved days (widget not running) stay empty rather
                    // than being drawn as "used nothing".
                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: dayCell.modelData.isToday ? 2 : 1
                        height: {
                            var f = dayCell.modelData.fill
                            if (f === null || f === undefined) return 0
                            return Math.max(1, (parent.height - 4) * Math.min(f, 100) / 100)
                        }
                        radius: 2
                        visible: dayCell.modelData.fill !== null
                            && dayCell.modelData.fill !== undefined
                        color: {
                            var f = dayCell.modelData.fill
                            if (f === null || f === undefined) return "transparent"
                            if (f >= 99) return Kirigami.Theme.positiveTextColor
                            return Kirigami.Theme.highlightColor
                        }
                    }

                    PlasmaComponents.Label {
                        anchors.centerIn: parent
                        visible: dayCell.modelData.fill === null
                            || dayCell.modelData.fill === undefined
                        text: dayCell.modelData.isFuture ? "" : "?"
                        font.pixelSize: 9
                        color: Kirigami.Theme.disabledTextColor
                    }
                }

                // cumulative target this day should end on
                PlasmaComponents.Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: paceSection.pp(dayCell.modelData.target) + "%"
                    font.pixelSize: Kirigami.Theme.smallFont.pixelSize
                    color: Kirigami.Theme.disabledTextColor
                }
            }
        }
    }

    // Explains the "?" cells rather than leaving them looking like a bug.
    PlasmaComponents.Label {
        visible: !!paceSection.pace && !paceSection.pace.hasHistory
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        text: paceSection.tr("Per-day history builds up as the widget runs")
        font.pixelSize: Kirigami.Theme.smallFont.pixelSize
        font.italic: true
        color: Kirigami.Theme.disabledTextColor
    }
}
