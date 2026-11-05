/*
    SPDX-FileCopyrightText: 2025 izll, 2026 Chris
    SPDX-License-Identifier: GPL-3.0-or-later
*/

import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM
import "lib/usage.js" as Usage

KCM.SimpleKCM {
    id: configPage

    property string cfg_language
    property int cfg_refreshInterval
    property bool cfg_enableClaude
    property bool cfg_enableCodex
    property bool cfg_enableGemini
    property bool cfg_geminiUseEndpoint
    property string cfg_geminiProject
    property string cfg_panelLayout
    property bool cfg_showIcon
    property string cfg_panelStyle
    property double cfg_backgroundOpacity
    property bool cfg_enablePace
    property bool cfg_showPaceInPanel
    property string cfg_paceWorkDays
    property string cfg_panelHiddenItems
    property bool cfg_enableCcswitch
    property string cfg_ccswitchCommand
    property string cfg_ccswitchRemoteHost

    Translations {
        id: trans
        currentLanguage: cfg_language || "system"
    }

    function tr(text) { return trans.tr(text); }

    readonly property var languageValues: [
        "system", "en_US", "hu_HU", "de_DE", "fr_FR", "es_ES",
        "it_IT", "pt_BR", "ru_RU", "pl_PL", "nl_NL", "tr_TR",
        "ja_JP", "ko_KR", "zh_CN", "zh_TW"
    ]

    readonly property var languageNames: [
        tr("System default"), "English", "Magyar", "Deutsch",
        "Français", "Español", "Italiano", "Português (Brasil)",
        "Русский", "Polski", "Nederlands", "Türkçe",
        "日本語", "한국어", "简体中文", "繁體中文"
    ]

    // Which indicators each agent can put on the panel. Keys are the window keys
    // the adapters emit (plus the synthetic "pace"); labels are what the user
    // sees. Gemini's window is 24h, below the pace threshold, so it has no
    // "Today" entry.
    readonly property var panelAgents: [
        { id: "claude", name: tr("Claude"), items: [
            { key: "session", label: tr("Session (5h)") },
            { key: "weekly",  label: tr("Weekly (7d)") },
            { key: "pace",    label: tr("Today") }
        ]},
        { id: "codex", name: tr("Codex"), items: [
            { key: "primary",   label: tr("Session (5h)") },
            { key: "secondary", label: tr("Weekly (7d)") },
            { key: "pace",      label: tr("Today") }
        ]},
        { id: "gemini", name: tr("Gemini"), items: [
            { key: "daily", label: tr("Daily") }
        ]}
    ]

    // Checked = shown. The config stores the hidden ones, so these invert.
    function panelItemShown(pid, key) {
        return !Usage.isItemHidden(Usage.parseHiddenItems(cfg_panelHiddenItems), pid, key)
    }
    function setPanelItemShown(pid, key, shown) {
        var next = Usage.withItemHidden(cfg_panelHiddenItems, pid, key, !shown)
        if (next !== cfg_panelHiddenItems) cfg_panelHiddenItems = next
    }

    // Mask index (JS Date.getDay(): 0=Sun) in the order the checkboxes are shown.
    readonly property var workDayOrder: [1, 2, 3, 4, 5, 6, 0]
    readonly property var workDayLabels: [
        tr("Mon"), tr("Tue"), tr("Wed"), tr("Thu"), tr("Fri"), tr("Sat"), tr("Sun")
    ]

    function workDayEnabled(dow) {
        var mask = cfg_paceWorkDays && cfg_paceWorkDays.length === 7
            ? cfg_paceWorkDays : "0111110"
        return mask.charAt(dow) === "1"
    }

    function setWorkDay(dow, on) {
        var mask = cfg_paceWorkDays && cfg_paceWorkDays.length === 7
            ? cfg_paceWorkDays : "0111110"
        if ((mask.charAt(dow) === "1") === on) return
        cfg_paceWorkDays = mask.substring(0, dow) + (on ? "1" : "0") + mask.substring(dow + 1)
    }

    readonly property int workDayCount: {
        var n = 0
        for (var i = 0; i < 7; i++) if (workDayEnabled(i)) n++
        return n
    }

    Kirigami.FormLayout {
        QQC2.ComboBox {
            id: languageCombo
            Kirigami.FormData.label: tr("Language:")
            model: languageNames
            currentIndex: languageValues.indexOf(cfg_language)
            onActivated: index => { cfg_language = languageValues[index] }
        }

        RowLayout {
            Kirigami.FormData.label: tr("Refresh interval:")
            QQC2.SpinBox {
                id: refreshSpinBox
                from: 1
                to: 999
                stepSize: 1
                value: cfg_refreshInterval
                onValueChanged: { cfg_refreshInterval = value }
            }
            QQC2.Label { text: tr("minutes") }
        }

        QQC2.Label {
            visible: cfg_refreshInterval < 5
            text: "⚠ " + tr("Values under 5 min may cause rate limiting")
            color: Kirigami.Theme.negativeTextColor
            font.italic: true
            Layout.fillWidth: true
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: tr("Providers")
        }

        QQC2.CheckBox {
            Kirigami.FormData.label: tr("Enable:")
            text: tr("Claude")
            checked: cfg_enableClaude
            onCheckedChanged: cfg_enableClaude = checked
        }
        QQC2.CheckBox {
            text: tr("Codex")
            checked: cfg_enableCodex
            onCheckedChanged: cfg_enableCodex = checked
        }
        QQC2.CheckBox {
            text: tr("Gemini")
            checked: cfg_enableGemini
            onCheckedChanged: cfg_enableGemini = checked
        }

        QQC2.CheckBox {
            id: geminiEndpointCheck
            Kirigami.FormData.label: tr("Gemini quota:")
            text: tr("Use official Gemini quota endpoint")
            checked: cfg_geminiUseEndpoint
            onCheckedChanged: cfg_geminiUseEndpoint = checked
        }

        QQC2.Label {
            visible: geminiEndpointCheck.checked
            text: "⚠ " + tr("Uses Google's official endpoint for exact quota, but Google forbids third-party tools from calling it with CLI credentials — this risks account suspension. Use at your own risk.")
            color: Kirigami.Theme.negativeTextColor
            font.bold: true
            Layout.fillWidth: true
            Layout.maximumWidth: Kirigami.Units.gridUnit * 22
            wrapMode: Text.WordWrap
        }

        QQC2.TextField {
            Kirigami.FormData.label: tr("Gemini project (optional):")
            visible: geminiEndpointCheck.checked
            text: cfg_geminiProject
            onTextChanged: cfg_geminiProject = text
            Layout.preferredWidth: Kirigami.Units.gridUnit * 14
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: tr("Claude accounts (ccswitch)")
        }

        QQC2.CheckBox {
            id: ccswitchCheck
            Kirigami.FormData.label: tr("Accounts:")
            text: tr("Show every ccswitch account side by side")
            checked: cfg_enableCcswitch
            onCheckedChanged: cfg_enableCcswitch = checked
        }

        QQC2.TextField {
            Kirigami.FormData.label: tr("ccswitch command:")
            enabled: ccswitchCheck.checked
            text: cfg_ccswitchCommand
            placeholderText: "ccswitch"
            onTextChanged: cfg_ccswitchCommand = text
            Layout.preferredWidth: Kirigami.Units.gridUnit * 14
        }

        QQC2.TextField {
            Kirigami.FormData.label: tr("Follow switch on host:")
            enabled: ccswitchCheck.checked
            text: cfg_ccswitchRemoteHost
            placeholderText: tr("empty = this machine")
            onTextChanged: cfg_ccswitchRemoteHost = text
            Layout.preferredWidth: Kirigami.Units.gridUnit * 14
        }

        QQC2.Label {
            visible: ccswitchCheck.checked
            text: tr("Without ccswitch the widget shows the live login only. With it, the panel shows the account switched in on the SSH host above (checked every minute, key-based login needed); account names must match on both machines.")
            font.pixelSize: Kirigami.Theme.smallFont.pixelSize
            color: Kirigami.Theme.disabledTextColor
            Layout.fillWidth: true
            Layout.maximumWidth: Kirigami.Units.gridUnit * 22
            wrapMode: Text.WordWrap
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: tr("Daily pace")
        }

        QQC2.CheckBox {
            id: paceCheck
            Kirigami.FormData.label: tr("Daily pace:")
            text: tr("Split the weekly limit across working days")
            checked: cfg_enablePace
            onCheckedChanged: cfg_enablePace = checked
        }

        QQC2.Label {
            visible: paceCheck.checked
            text: tr("Each working day gets an equal share of the weekly limit. The loader shows how much of TODAY's share you have used; fill it and you are back on schedule.")
            font.pixelSize: Kirigami.Theme.smallFont.pixelSize
            color: Kirigami.Theme.disabledTextColor
            Layout.fillWidth: true
            Layout.maximumWidth: Kirigami.Units.gridUnit * 22
            wrapMode: Text.WordWrap
        }

        QQC2.CheckBox {
            Kirigami.FormData.label: tr("Show on panel:")
            visible: paceCheck.checked
            text: tr("Daily pace loader")
            checked: cfg_showPaceInPanel
            onCheckedChanged: cfg_showPaceInPanel = checked
        }

        RowLayout {
            Kirigami.FormData.label: tr("Working days:")
            visible: paceCheck.checked
            spacing: Kirigami.Units.smallSpacing

            Repeater {
                model: 7
                delegate: QQC2.CheckBox {
                    required property int index
                    text: configPage.workDayLabels[index]
                    checked: configPage.workDayEnabled(configPage.workDayOrder[index])
                    onToggled: configPage.setWorkDay(configPage.workDayOrder[index], checked)
                }
            }
        }

        QQC2.Label {
            visible: paceCheck.checked && configPage.workDayCount > 0
            text: configPage.workDayCount === 1
                ? tr("One working day carries the whole weekly limit.")
                : tr("Share per working day:") + " "
                  + (Math.round(1000 / configPage.workDayCount) / 10) + "pp"
            font.pixelSize: Kirigami.Theme.smallFont.pixelSize
            color: Kirigami.Theme.disabledTextColor
            Layout.fillWidth: true
        }

        QQC2.Label {
            visible: paceCheck.checked && configPage.workDayCount === 0
            text: "⚠ " + tr("Pick at least one working day, otherwise there is no share to track.")
            color: Kirigami.Theme.negativeTextColor
            font.italic: true
            Layout.fillWidth: true
            Layout.maximumWidth: Kirigami.Units.gridUnit * 22
            wrapMode: Text.WordWrap
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: tr("Panel display")
        }

        QQC2.ComboBox {
            Kirigami.FormData.label: tr("Layout:")
            model: [tr("Horizontal"), tr("Vertical")]
            currentIndex: cfg_panelLayout === "vertical" ? 1 : 0
            onCurrentIndexChanged: cfg_panelLayout = currentIndex === 1 ? "vertical" : "horizontal"
        }

        QQC2.CheckBox {
            Kirigami.FormData.label: tr("Icon:")
            text: tr("Show Claude icon")
            checked: cfg_showIcon
            onCheckedChanged: cfg_showIcon = checked
        }

        QQC2.ComboBox {
            Kirigami.FormData.label: tr("Style:")
            model: [tr("Text"), tr("Circular"), tr("Bar")]
            currentIndex: cfg_panelStyle === "circular" ? 1 : cfg_panelStyle === "bar" ? 2 : 0
            onCurrentIndexChanged: {
                var styles = ["text", "circular", "bar"]
                cfg_panelStyle = styles[currentIndex]
            }
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: tr("Panel indicators")
        }

        QQC2.Label {
            text: tr("Choose which readouts each agent puts on the panel. Hiding them here does not affect the popup.")
            font.pixelSize: Kirigami.Theme.smallFont.pixelSize
            color: Kirigami.Theme.disabledTextColor
            Layout.fillWidth: true
            Layout.maximumWidth: Kirigami.Units.gridUnit * 22
            wrapMode: Text.WordWrap
        }

        Repeater {
            model: configPage.panelAgents

            delegate: RowLayout {
                id: agentRow
                required property var modelData
                Kirigami.FormData.label: agentRow.modelData.name + ":"
                spacing: Kirigami.Units.smallSpacing

                Repeater {
                    model: agentRow.modelData.items

                    // Addressed through agentRow's id rather than the parent
                    // chain: a Repeater parents its delegates to the Repeater's
                    // parent, so `parent` here is already the RowLayout.
                    delegate: QQC2.CheckBox {
                        required property var modelData
                        text: modelData.label
                        // The pace toggles are meaningless while the feature or
                        // its panel display is switched off entirely.
                        enabled: modelData.key !== "pace"
                            || (cfg_enablePace && cfg_showPaceInPanel)
                        checked: configPage.panelItemShown(agentRow.modelData.id, modelData.key)
                        onToggled: configPage.setPanelItemShown(
                            agentRow.modelData.id, modelData.key, checked)
                    }
                }
            }
        }

        RowLayout {
            Kirigami.FormData.label: tr("Background opacity (desktop):")
            QQC2.Slider {
                id: opacitySlider
                from: 0.0
                to: 1.0
                stepSize: 0.05
                value: cfg_backgroundOpacity
                Layout.preferredWidth: Kirigami.Units.gridUnit * 10
                onMoved: { cfg_backgroundOpacity = value }
            }
            QQC2.Label {
                text: Math.round(opacitySlider.value * 100) + "%"
                Layout.preferredWidth: Kirigami.Units.gridUnit * 2
            }
        }
    }
}
