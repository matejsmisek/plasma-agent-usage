/*
    SPDX-FileCopyrightText: 2025 izll, 2026 Chris
    SPDX-License-Identifier: GPL-3.0-or-later

    Compact panel representation for ONE provider.
    Pure presentation: input a UsageModel + panelStyle. No data fetching.
*/

import QtQuick
import QtQuick.Layouts
import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami
import "../lib/usage.js" as Usage

RowLayout {
    id: panelItem

    // A UsageModel (see lib/usage.js)
    property var model
    property string panelStyle: "text"
    property bool showIcon: true
    property bool vertical: false
    property string iconPath: ""
    // Short account marker drawn on the icon (ccswitch accounts), "" for none.
    property string badgeText: ""
    // Daily-pace loader (see lib/pace.js); hidden when the provider has no
    // attributable window or the feature is switched off.
    property bool showPace: true
    // Parsed "<providerId>:<key>" hidden-item set (see lib/usage.js).
    property var hiddenItems: ({})

    spacing: Kirigami.Units.smallSpacing

    readonly property string state: model ? model.state : Usage.STATE.loading
    readonly property bool hasError: state === Usage.STATE.tokenError
        || state === Usage.STATE.rateLimited
        || state === Usage.STATE.error
        || state === Usage.STATE.notLoggedIn
    readonly property bool dimmed: state === Usage.STATE.tokenError || state === Usage.STATE.rateLimited
    readonly property bool isStale: model ? model.isStale === true : false
    readonly property string providerId: model ? (model.id || "") : ""
    // Windows the user chose to keep on the panel. An unrecognised key is shown
    // by default, so a provider we do not have a toggle for never goes blank.
    readonly property var windows: {
        var all = (model && model.windows) ? model.windows : []
        var out = []
        for (var i = 0; i < all.length; i++) {
            if (!Usage.isItemHidden(panelItem.hiddenItems, panelItem.providerId, all[i].key)) {
                out.push(all[i])
            }
        }
        return out
    }
    readonly property var pace: (model && showPace
        && !Usage.isItemHidden(panelItem.hiddenItems, panelItem.providerId, "pace"))
        ? (model.pace || null) : null
    // Show numbers only when ok (or ok-with-error overlay states that still keep last values)
    readonly property bool showNumbers: state === Usage.STATE.ok
        || state === Usage.STATE.tokenError
        || state === Usage.STATE.rateLimited

    // Map a semantic color name (from usage.js) to a concrete Kirigami theme color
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
    function colorFor(percent) {
        return themeColor(Usage.usageColor(percent))
    }
    function itemOpacity() {
        if (panelItem.dimmed) return 0.5
        if (panelItem.isStale) return 0.6
        return 1.0
    }

    // Provider icon with error dot
    Item {
        visible: panelItem.showIcon
        Layout.preferredWidth: Kirigami.Units.iconSizes.smallMedium
        Layout.preferredHeight: Kirigami.Units.iconSizes.smallMedium

        Kirigami.Icon {
            anchors.fill: parent
            source: panelItem.iconPath
        }

        // Account initial, top-right (the error dot owns bottom-right)
        Rectangle {
            visible: panelItem.badgeText !== ""
            width: Math.max(badgeLabel.implicitWidth + 4, height)
            height: Math.round(Kirigami.Units.iconSizes.smallMedium * 0.55)
            radius: height / 2
            color: Kirigami.Theme.highlightColor
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.rightMargin: -4
            anchors.topMargin: -3
            PlasmaComponents.Label {
                id: badgeLabel
                anchors.centerIn: parent
                text: panelItem.badgeText
                font.pixelSize: Math.max(Math.round(parent.height * 0.75), 7)
                font.bold: true
                color: Kirigami.Theme.highlightedTextColor
            }
        }

        Rectangle {
            visible: panelItem.hasError
            width: 8
            height: 8
            radius: 4
            color: Kirigami.Theme.negativeTextColor
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.rightMargin: -2
            anchors.bottomMargin: -2
        }
    }

    // Warning glyph for hard errors (no numbers to show)
    PlasmaComponents.Label {
        visible: panelItem.hasError && !panelItem.showNumbers
        text: "⚠"
        font.pixelSize: Kirigami.Theme.defaultFont.pixelSize
        color: Kirigami.Theme.negativeTextColor
    }

    // Per-window renderer
    Repeater {
        model: panelItem.showNumbers ? panelItem.windows : []

        delegate: RowLayout {
            id: winRow
            required property var modelData
            required property int index
            spacing: Kirigami.Units.smallSpacing

            // separator between windows (text style, horizontal only)
            PlasmaComponents.Label {
                visible: winRow.index > 0 && !panelItem.vertical
                    && (panelItem.panelStyle === "text" || !panelItem.panelStyle)
                text: "|"
                opacity: 0.5
                font.pixelSize: Kirigami.Theme.defaultFont.pixelSize
            }

            // === TEXT STYLE ===
            Rectangle {
                visible: panelItem.panelStyle === "text" || !panelItem.panelStyle
                Layout.preferredWidth: 10
                Layout.preferredHeight: 10
                radius: 5
                color: panelItem.colorFor(winRow.modelData.percent)
                opacity: panelItem.itemOpacity()
            }
            PlasmaComponents.Label {
                visible: panelItem.panelStyle === "text" || !panelItem.panelStyle
                text: Math.round(winRow.modelData.percent) + "%"
                font.pixelSize: Kirigami.Theme.defaultFont.pixelSize
                font.bold: true
                opacity: panelItem.itemOpacity()
            }

            // === CIRCULAR STYLE ===
            Item {
                visible: panelItem.panelStyle === "circular"
                Layout.preferredWidth: 28
                Layout.preferredHeight: 28
                opacity: panelItem.itemOpacity()

                CircularProgress {
                    anchors.fill: parent
                    percent: winRow.modelData.percent
                    progressColor: panelItem.colorFor(winRow.modelData.percent)
                }
                PlasmaComponents.Label {
                    anchors.centerIn: parent
                    text: Math.round(winRow.modelData.percent)
                    font.pixelSize: 9
                    font.bold: true
                }
            }

            // === BAR STYLE ===
            Item {
                visible: panelItem.panelStyle === "bar"
                Layout.preferredWidth: 32
                Layout.preferredHeight: panelItem.height > 0 ? panelItem.height : 24
                opacity: panelItem.itemOpacity()

                Rectangle {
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
                        height: Math.max((parent.height - 2) * Math.min(winRow.modelData.percent / 100, 1), 1)
                        radius: 2
                        color: panelItem.colorFor(winRow.modelData.percent)
                    }
                }
                PlasmaComponents.Label {
                    anchors.centerIn: parent
                    text: Math.round(winRow.modelData.percent)
                    font.pixelSize: 9
                    font.bold: true
                }
            }
        }
    }

    // === DAILY PACE LOADER ===
    // Separator, then today's slice of the weekly budget. Drawn as a bar in
    // every panel style: it is a progress-to-goal meter, not a usage readout,
    // so it deliberately does not mimic the window indicators next to it.
    Rectangle {
        visible: panelItem.pace !== null && panelItem.showNumbers
            && panelItem.windows.length > 0
        Layout.preferredWidth: panelItem.vertical ? Kirigami.Units.gridUnit : 1
        Layout.preferredHeight: panelItem.vertical ? 1 : Kirigami.Units.iconSizes.small
        color: Kirigami.Theme.disabledTextColor
        opacity: 0.3
    }

    PaceBar {
        visible: panelItem.pace !== null && panelItem.showNumbers
        pace: panelItem.pace
        panelStyle: panelItem.panelStyle
        vertical: panelItem.vertical
        panelHeight: panelItem.height
        extraOpacity: panelItem.itemOpacity()
    }
}
