/*
    SPDX-FileCopyrightText: 2025 izll, 2026 Chris
    SPDX-License-Identifier: GPL-3.0-or-later

    Root PlasmoidItem. Instantiates one ProviderController per enabled
    provider (this Spec wires only Claude), renders compact/full via
    Repeater over the controllers' UsageModels. No provider-specific
    fetch logic lives here — it is all inside the adapter + controller.
*/

import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import org.kde.plasma.plasmoid
import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.plasma.core as PlasmaCore
import "components"
import "adapters/ClaudeAdapter.js" as ClaudeAdapter
import "adapters/CodexAdapter.js" as CodexAdapter
import "adapters/GeminiAdapter.js" as GeminiAdapter
import "adapters/GeminiEndpointAdapter.js" as GeminiEndpointAdapter
import "lib/usage.js" as Usage
import "lib/pace.js" as Pace
import "lib/accounts.js" as Accounts

PlasmoidItem {
    id: root

    Translations {
        id: i18n
        currentLanguage: Plasmoid.configuration.language || "system"
    }
    function tr(t) { return i18n.tr(t) }

    readonly property bool isVerticalLayout: Plasmoid.configuration.panelLayout === "vertical"
    property string lastUpdate: ""

    // ---- daily pace settings (shared by every provider) ----
    readonly property bool paceEnabled: Plasmoid.configuration.enablePace !== false
    readonly property string paceWorkDays:
        Plasmoid.configuration.paceWorkDays || Pace.DEFAULT_WORK_DAYS
    readonly property bool paceOnPanel: root.paceEnabled
        && Plasmoid.configuration.showPaceInPanel !== false

    // Per-agent, per-indicator panel visibility (see lib/usage.js).
    readonly property var hiddenPanelItems:
        Usage.parseHiddenItems(Plasmoid.configuration.panelHiddenItems || "")

    // Detected Claude Code version -> user agent (passed to adapters that want it)
    property string userAgent: ""

    // ---- ccswitch accounts (see lib/accounts.js) ----
    readonly property bool ccswitchEnabled: Plasmoid.configuration.enableCcswitch !== false
    readonly property string ccswitchCmd: Plasmoid.configuration.ccswitchCommand || "ccswitch"
    readonly property string remoteHost: (Plasmoid.configuration.ccswitchRemoteHost || "").trim()
    // Metadata of the saved accounts, replaced on every probe.
    property var ccAccounts: []
    // Just the names, reassigned only when the set changes: the Instantiator
    // below rebuilds every account controller whenever its model is reassigned.
    property var ccAccountNames: []
    // false until the first `ccswitch ls --json` answered (or timed out); the
    // plain Claude provider waits for it so it does not fetch just to be replaced.
    property bool accountsProbed: false
    readonly property bool useAccounts: root.ccswitchEnabled && root.ccAccountNames.length > 0
    // The account switched in on the remote host, and whether the last check got through.
    property string remoteActive: ""
    property bool remoteReachable: false
    property bool remoteProbed: false
    property double remoteCheckedAt: 0
    readonly property bool showRemote: root.useAccounts && root.remoteHost !== ""
    // The account the panel shows: switched on remote > live here > first.
    readonly property string panelAccount: Accounts.pickPanelAccount(root.ccAccounts, root.remoteActive)
    property var accountControllers: []

    function accountByName(name) {
        for (var i = 0; i < root.ccAccounts.length; i++) {
            if (root.ccAccounts[i].name === name) return root.ccAccounts[i]
        }
        return null
    }

    // Adapter object wrapping the imported ClaudeAdapter.js namespace, so it can
    // be passed as a plain `var` to the generic controller.
    readonly property var claudeAdapter: ({
        id: ClaudeAdapter.id,
        displayName: ClaudeAdapter.displayName,
        iconName: ClaudeAdapter.iconName,
        source: ClaudeAdapter.source,
        credentialCmd: ClaudeAdapter.credentialCmd,
        rateLimitWatchCmd: ClaudeAdapter.rateLimitWatchCmd,
        parseCredential: ClaudeAdapter.parseCredential,
        buildXhr: ClaudeAdapter.buildXhr,
        parseUsage: ClaudeAdapter.parseUsage
    })

    // Adapter object wrapping the imported CodexAdapter.js namespace.
    readonly property var codexAdapter: ({
        id: CodexAdapter.id,
        displayName: CodexAdapter.displayName,
        iconName: CodexAdapter.iconName,
        source: CodexAdapter.source,
        credentialCmd: CodexAdapter.credentialCmd,
        parseCredential: CodexAdapter.parseCredential,
        buildXhr: CodexAdapter.buildXhr,
        parseUsage: CodexAdapter.parseUsage
    })

    // Adapter object wrapping the imported GeminiAdapter.js namespace (local source).
    readonly property var geminiLocalAdapter: ({
        id: GeminiAdapter.id,
        displayName: GeminiAdapter.displayName,
        iconName: GeminiAdapter.iconName,
        source: GeminiAdapter.source,
        credentialCmd: GeminiAdapter.credentialCmd,
        parseCredential: GeminiAdapter.parseCredential,
        parseUsage: GeminiAdapter.parseUsage
    })

    // Adapter object wrapping the imported GeminiEndpointAdapter.js namespace
    // (endpoint source, opt-in). Only fed to the controller when the user
    // explicitly enables geminiUseEndpoint — never by default.
    readonly property var geminiEndpointAdapter: ({
        id: GeminiEndpointAdapter.id,
        displayName: GeminiEndpointAdapter.displayName,
        iconName: GeminiEndpointAdapter.iconName,
        source: GeminiEndpointAdapter.source,
        credentialCmd: GeminiEndpointAdapter.credentialCmd,
        parseCredential: GeminiEndpointAdapter.parseCredential,
        buildXhr: GeminiEndpointAdapter.buildXhr,
        parseUsage: GeminiEndpointAdapter.parseUsage
    })

    // Absolute path to the Gemini helper, for config.scriptPath injection.
    // DataSource runs a shell, so strip the file:// prefix to a local path.
    readonly property string geminiScriptPath:
        Qt.resolvedUrl("../code/gemini_count.py").toString().replace("file://", "")

    // Single mirror of the on-disk cache, shared by every controller: each one
    // rewrites the whole file, so they must agree on its contents.
    readonly property var cacheStore: ({})

    // ---- Controllers (one per enabled provider) ----
    // This Spec ships the Claude, Codex and Gemini adapters.

    // The plain Claude provider (the live login in ~/.claude). Held back until
    // the ccswitch probe answered, and unused while ccswitch accounts exist.
    ProviderController {
        id: claudeController
        cacheStore: root.cacheStore
        adapter: (root.accountsProbed && !root.useAccounts) ? root.claudeAdapter : null
        config: ({
            refreshInterval: Plasmoid.configuration.refreshInterval || 5,
            paceEnabled: root.paceEnabled,
            paceWorkDays: root.paceWorkDays
        })
        userAgent: root.userAgent
        onModelChanged: root._refreshLastUpdate()
    }

    // One Claude controller per ccswitch account.
    Instantiator {
        id: accountInstantiator
        model: root.useAccounts ? root.ccAccountNames : []
        delegate: ProviderController {
            required property var modelData
            cacheStore: root.cacheStore
            adapter: root.claudeAdapter
            cacheKey: "claude@" + modelData
            accountName: modelData
            account: root.accountByName(modelData)
            config: ({
                refreshInterval: Plasmoid.configuration.refreshInterval || 5,
                paceEnabled: root.paceEnabled,
                paceWorkDays: root.paceWorkDays,
                account: modelData,
                ccswitchCmd: root.ccswitchCmd
            })
            userAgent: root.userAgent
            onModelChanged: root._refreshLastUpdate()
        }
        onObjectAdded: root._collectAccountControllers(null)
        onObjectRemoved: function(index, object) { root._collectAccountControllers(object) }
    }

    function _collectAccountControllers(removed) {
        var list = []
        for (var i = 0; i < accountInstantiator.count; i++) {
            var o = accountInstantiator.objectAt(i)
            if (o && o !== removed) list.push(o)
        }
        root.accountControllers = list
    }

    ProviderController {
        id: codexController
        cacheStore: root.cacheStore
        adapter: root.codexAdapter
        config: ({
            refreshInterval: Plasmoid.configuration.refreshInterval || 5,
            paceEnabled: root.paceEnabled,
            paceWorkDays: root.paceWorkDays
        })
        onModelChanged: root._refreshLastUpdate()
    }

    ProviderController {
        id: geminiController
        cacheStore: root.cacheStore
        // Opt-in: when geminiUseEndpoint is true use the official endpoint adapter,
        // otherwise the default local adapter (Spec 3). Default is local.
        adapter: Plasmoid.configuration.geminiUseEndpoint
            ? root.geminiEndpointAdapter : root.geminiLocalAdapter
        config: ({
            refreshInterval: Plasmoid.configuration.refreshInterval || 5,
            scriptPath: root.geminiScriptPath,
            geminiProject: Plasmoid.configuration.geminiProject || "",
            paceEnabled: root.paceEnabled,
            paceWorkDays: root.paceWorkDays
        })
        onModelChanged: root._refreshLastUpdate()
    }

    // Re-fetch immediately when the user toggles the endpoint opt-in, so the
    // adapter switch takes effect without waiting for the next interval.
    Connections {
        target: Plasmoid.configuration
        function onGeminiUseEndpointChanged() { geminiController.refresh() }
    }

    // List of active controllers (filtered by config toggles)
    readonly property var controllers: {
        var list = []
        if (Plasmoid.configuration.enableClaude !== false) {
            if (root.useAccounts) list = list.concat(root.accountControllers)
            else list.push(claudeController)
        }
        if (Plasmoid.configuration.enableCodex !== false) list.push(codexController)
        if (Plasmoid.configuration.enableGemini !== false) list.push(geminiController)
        return list
    }

    // Controllers shown on the panel: drop providers that are notLoggedIn or
    // disabled (those live only in the popup). ok/loading/rateLimited/
    // tokenError/error still appear. Recomputed whenever any model.state moves.
    readonly property var panelControllers: {
        var list = []
        for (var i = 0; i < controllers.length; i++) {
            var m = controllers[i].model
            var s = m ? m.state : Usage.STATE.loading
            if (s === Usage.STATE.notLoggedIn || s === Usage.STATE.disabled) continue
            // Of the ccswitch accounts, only the switched-in one sits on the panel.
            if (controllers[i].accountName && controllers[i].accountName !== root.panelAccount) continue
            list.push(controllers[i])
        }
        return list
    }

    readonly property bool anyData: {
        for (var i = 0; i < controllers.length; i++) {
            var m = controllers[i].model
            if (m && (m.state === Usage.STATE.ok
                || m.state === Usage.STATE.rateLimited
                || m.state === Usage.STATE.tokenError)) return true
        }
        return false
    }

    function iconPathFor(controller) {
        var name = (controller && controller.adapter) ? controller.adapter.iconName : "widget.svg"
        return Qt.resolvedUrl("../icons/" + name)
    }

    function _refreshLastUpdate() {
        // newest lastSuccess among controllers
        var newest = 0
        for (var i = 0; i < controllers.length; i++) {
            var m = controllers[i].model
            if (m && m.lastSuccess > newest) newest = m.lastSuccess
        }
        if (newest > 0) {
            root.lastUpdate = Qt.formatTime(new Date(newest), "hh:mm:ss")
        }
    }

    function refreshAll() {
        root.probeAccounts()
        root.probeRemote()
        for (var i = 0; i < controllers.length; i++) controllers[i].refresh()
    }

    // ---- ccswitch probes ----
    Plasma5Support.DataSource {
        id: accountsReader
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName)
            root._onAccounts(data["stdout"] || "")
        }
    }
    function probeAccounts() {
        if (!root.ccswitchEnabled) {
            root._onAccounts("")
            return
        }
        accountsReader.connectSource(Accounts.listCmd(root.ccswitchCmd))
    }
    function _onAccounts(stdout) {
        var parsed = root.ccswitchEnabled ? Accounts.parseAccountList(stdout) : null
        var list = parsed ? parsed.accounts : []
        if (JSON.stringify(list) !== JSON.stringify(root.ccAccounts)) root.ccAccounts = list
        var names = Accounts.names(list)
        if (!Accounts.sameNames(names, root.ccAccountNames)) root.ccAccountNames = names
        root.accountsProbed = true
    }
    // ccswitch missing or hung: fall back to the plain provider rather than
    // leave Claude blank.
    Timer {
        interval: 5000
        running: !root.accountsProbed
        onTriggered: root.accountsProbed = true
    }

    Plasma5Support.DataSource {
        id: remoteReader
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName)
            var name = Accounts.parseRemoteActive(data["stdout"] || "")
            root.remoteProbed = true
            root.remoteReachable = name !== ""
            if (name !== "") {
                root.remoteActive = name
                root.remoteCheckedAt = Date.now()
            }
        }
    }
    function probeRemote() {
        if (!root.showRemote) return
        remoteReader.connectSource(Accounts.remoteCmd(root.remoteHost))
    }
    onShowRemoteChanged: {
        if (root.showRemote) root.probeRemote()
    }
    onRemoteHostChanged: {
        root.remoteActive = ""
        root.remoteReachable = false
        root.remoteProbed = false
        root.probeRemote()
    }
    onCcswitchEnabledChanged: root.probeAccounts()
    onCcswitchCmdChanged: root.probeAccounts()

    // The remote switch is cheap to check and changes on its own (the watcher
    // there falls back at a limit), so poll it every minute; the local account
    // list only changes on `ccswitch add/rm`, so the refresh interval will do.
    Timer {
        interval: 60000
        running: root.showRemote
        repeat: true
        onTriggered: root.probeRemote()
    }
    Timer {
        interval: Math.max(Plasmoid.configuration.refreshInterval || 5, 1) * 60000
        running: root.ccswitchEnabled
        repeat: true
        onTriggered: root.probeAccounts()
    }

    // Status tags for an account column in the popup.
    function accountTags(controller) {
        var tags = []
        if (!controller || !controller.accountName) return tags
        var name = controller.accountName
        if (root.showRemote && root.remoteActive === name) {
            tags.push(root.remoteReachable
                ? { text: "⇄ " + root.tr("switched on") + " " + root.remoteHost, kind: "active" }
                : { text: root.remoteHost + " " + root.tr("(last seen)"), kind: "muted" })
        }
        var a = controller.account
        if (a && a.live) tags.push({ text: root.tr("live on this machine"), kind: "muted" })
        if (a && !a.enabled) tags.push({ text: root.tr("fallback off"), kind: "muted" })
        return tags
    }
    function accountDetail(controller) {
        var a = controller ? controller.account : null
        if (!a) return ""
        return a.org && a.org.indexOf(a.email) < 0 ? a.email + " · " + a.org : a.email
    }

    // ---- Claude Code version detection (shared user agent) ----
    Plasma5Support.DataSource {
        id: versionReader
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            var stdout = (data["stdout"] || "").trim()
            disconnectSource(sourceName)
            var match = stdout.match(/^(\d+\.\d+\.\d+)/)
            if (match) root.userAgent = "claude-code/" + match[1]
        }
    }

    // ---- launcher for "Open Claude" actions ----
    Plasma5Support.DataSource {
        id: launcher
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) { disconnectSource(sourceName) }
    }
    function launchClaude() {
        launcher.connectSource("bash -c 'cd $HOME && if command -v konsole >/dev/null; then konsole --hold -e env -u CLAUDECODE bash -lc claude; elif command -v gnome-terminal >/dev/null; then gnome-terminal -- env -u CLAUDECODE bash -lc \"claude; exec bash\"; elif command -v xfce4-terminal >/dev/null; then xfce4-terminal --hold -e \"env -u CLAUDECODE bash -lc claude\"; elif command -v xterm >/dev/null; then xterm -hold -e env -u CLAUDECODE bash -lc claude; fi &'")
    }
    function launchCodex() {
        launcher.connectSource("bash -c 'cd $HOME && if command -v konsole >/dev/null; then konsole --hold -e bash -lc codex; elif command -v gnome-terminal >/dev/null; then gnome-terminal -- bash -lc \"codex; exec bash\"; elif command -v xfce4-terminal >/dev/null; then xfce4-terminal --hold -e \"bash -lc codex\"; elif command -v xterm >/dev/null; then xterm -hold -e bash -lc codex; fi &'")
    }
    function launchGemini() {
        launcher.connectSource("bash -c 'cd $HOME && if command -v konsole >/dev/null; then konsole --hold -e bash -lc gemini; elif command -v gnome-terminal >/dev/null; then gnome-terminal -- bash -lc \"gemini; exec bash\"; elif command -v xfce4-terminal >/dev/null; then xfce4-terminal --hold -e \"bash -lc gemini\"; elif command -v xterm >/dev/null; then xterm -hold -e bash -lc gemini; fi &'")
    }
    // Dispatch the popup "login" action to the right launcher by provider id.
    function launchProvider(providerId) {
        if (providerId === "codex") root.launchCodex()
        else if (providerId === "gemini") root.launchGemini()
        else root.launchClaude()
    }

    // ============ COMPACT ============
    compactRepresentation: Item {
        Layout.minimumWidth: usageFlow.implicitWidth + Kirigami.Units.largeSpacing * 2
        Layout.minimumHeight: root.isVerticalLayout
            ? usageFlow.implicitHeight + Kirigami.Units.largeSpacing * 2
            : Kirigami.Units.iconSizes.medium
        Layout.preferredWidth: usageFlow.implicitWidth + Kirigami.Units.largeSpacing * 2
        Layout.preferredHeight: root.isVerticalLayout
            ? usageFlow.implicitHeight + Kirigami.Units.largeSpacing * 2 : -1

        MouseArea {
            anchors.fill: parent
            onClicked: root.expanded = !root.expanded
        }

        GridLayout {
            id: usageFlow
            anchors.centerIn: parent
            columns: root.isVerticalLayout ? 1 : -1
            rows: root.isVerticalLayout ? -1 : 1
            flow: root.isVerticalLayout ? GridLayout.TopToBottom : GridLayout.LeftToRight
            columnSpacing: Kirigami.Units.largeSpacing
            rowSpacing: Kirigami.Units.smallSpacing

            // Empty-state placeholder: no provider is in use on the panel
            // (none enabled, or all notLoggedIn/disabled) — show a single
            // widget icon instead of per-provider error dots.
            Kirigami.Icon {
                visible: root.panelControllers.length === 0
                source: Qt.resolvedUrl("../icons/widget.svg")
                Layout.preferredWidth: Kirigami.Units.iconSizes.smallMedium
                Layout.preferredHeight: Kirigami.Units.iconSizes.smallMedium
                opacity: 0.6
            }

            Repeater {
                model: root.panelControllers

                // Wrap each provider with a leading thin separator (skipped for
                // the first): vertical layout uses a horizontal line, horizontal
                // layout uses a vertical line.
                delegate: GridLayout {
                    id: panelCell
                    required property var modelData
                    required property int index
                    columns: root.isVerticalLayout ? 1 : -1
                    rows: root.isVerticalLayout ? -1 : 1
                    flow: root.isVerticalLayout ? GridLayout.TopToBottom : GridLayout.LeftToRight
                    columnSpacing: Kirigami.Units.smallSpacing
                    rowSpacing: Kirigami.Units.smallSpacing

                    // Vertical layout -> horizontal divider above; horizontal
                    // layout -> vertical divider to the left.
                    Rectangle {
                        visible: panelCell.index > 0
                        Layout.preferredWidth: root.isVerticalLayout ? Kirigami.Units.gridUnit : 1
                        Layout.preferredHeight: root.isVerticalLayout ? 1 : Kirigami.Units.iconSizes.small
                        color: Kirigami.Theme.disabledTextColor
                        opacity: 0.3
                    }

                    ProviderPanelItem {
                        model: panelCell.modelData.model
                        badgeText: panelCell.modelData.accountName && root.ccAccounts.length > 1
                            ? Accounts.initial(panelCell.modelData.accountName) : ""
                        panelStyle: Plasmoid.configuration.panelStyle || "text"
                        showIcon: Plasmoid.configuration.showIcon !== false
                        vertical: root.isVerticalLayout
                        showPace: root.paceOnPanel
                        hiddenItems: root.hiddenPanelItems
                        iconPath: root.iconPathFor(panelCell.modelData)
                    }
                }
            }
        }
    }

    // ============ FULL ============
    fullRepresentation: Item {
        id: popupRoot
        // One column per provider / account, side by side; wraps into rows
        // only when the screen is too narrow for all of them.
        readonly property real columnWidth: Kirigami.Units.gridUnit * 17
        readonly property real maxPopupWidth: Screen.desktopAvailableWidth > 0
            ? Screen.desktopAvailableWidth - Kirigami.Units.gridUnit * 2
            : Kirigami.Units.gridUnit * 80
        readonly property int columnCount: Math.max(1, Math.min(
            root.controllers.length,
            Math.floor((popupRoot.maxPopupWidth - Kirigami.Units.largeSpacing * 2 + columnsGrid.columnSpacing)
                       / (popupRoot.columnWidth + columnsGrid.columnSpacing))))
        readonly property real wantedWidth: Math.max(
            columnsGrid.implicitWidth + Kirigami.Units.largeSpacing * 2,
            Kirigami.Units.gridUnit * 16)
        // Minimum too: a popup size remembered from the narrow single-column
        // days must not squeeze the columns.
        Layout.minimumWidth: popupRoot.wantedWidth
        Layout.preferredWidth: popupRoot.wantedWidth
        // Ask for the height the content actually wants, so every provider
        // section is visible without scrolling. The ceiling is the screen's
        // usable height (minus the panel) rather than a fixed number of grid
        // units, so a tall screen simply shows more.
        //
        // The overflow fix is the `anchors.fill` on the column below, NOT the
        // ceiling: with the old top/left/right anchoring the column took its
        // full implicit height and drew outside the dialog, which is how the
        // lower half ended up past the panel edge.
        readonly property real maxPopupHeight: Screen.desktopAvailableHeight > 0
            ? Screen.desktopAvailableHeight - Kirigami.Units.gridUnit * 3
            : Kirigami.Units.gridUnit * 60

        // Requested as BOTH the minimum and the preferred height: with no
        // scrolling left, a popup shorter than its content does not overflow any
        // more (the column fills it) but the sections get squeezed instead, so
        // the layout must not be allowed to go below what the content needs.
        readonly property real wantedHeight: Math.min(
            contentCol.implicitHeight + Kirigami.Units.largeSpacing * 2,
            popupRoot.maxPopupHeight)

        Layout.minimumHeight: popupRoot.wantedHeight
        Layout.preferredHeight: popupRoot.wantedHeight

        ColumnLayout {
            id: contentCol
            anchors.fill: parent
            anchors.margins: Kirigami.Units.largeSpacing
            spacing: Kirigami.Units.mediumSpacing

            // ---- fixed header ----
            ColumnLayout {
                id: popupHeader
                Layout.fillWidth: true
                spacing: Kirigami.Units.mediumSpacing

                RowLayout {
                    Layout.fillWidth: true
                    PlasmaComponents.Label {
                        text: root.tr("Agent Usage")
                        font.bold: true
                        font.pixelSize: Math.round(Kirigami.Theme.defaultFont.pixelSize * 1.3)
                    }
                    Item { Layout.fillWidth: true }
                    PlasmaComponents.Label {
                        visible: root.showRemote
                        text: {
                            if (root.remoteActive === "") {
                                return root.remoteHost + ": " + (root.remoteProbed ? root.tr("unreachable") : "…")
                            }
                            var t = root.remoteHost + " → " + root.remoteActive
                            if (!root.remoteReachable) {
                                t += " (" + root.tr("unreachable, last seen") + " "
                                    + Qt.formatTime(new Date(root.remoteCheckedAt), "hh:mm") + ")"
                            }
                            return t
                        }
                        font.pixelSize: Kirigami.Theme.smallFont.pixelSize
                        color: root.remoteReachable ? Kirigami.Theme.positiveTextColor
                                                    : Kirigami.Theme.disabledTextColor
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: Kirigami.Theme.disabledTextColor
                    opacity: 0.3
                }
            }

            // ---- provider list ----
            // Placeholder when no provider enabled
            PlasmaComponents.Label {
                visible: root.controllers.length === 0
                text: root.tr("Enable a provider in settings")
                color: Kirigami.Theme.disabledTextColor
                font.italic: true
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }

            GridLayout {
                id: columnsGrid
                Layout.fillWidth: true
                columns: popupRoot.columnCount
                columnSpacing: Kirigami.Units.largeSpacing
                rowSpacing: Kirigami.Units.largeSpacing

                Repeater {
                    model: root.controllers

                    // One card per provider / account. The account switched in on
                    // the remote host gets a tinted frame.
                    delegate: Rectangle {
                        id: popupCell
                        required property var modelData
                        required property int index
                        readonly property bool switched: root.showRemote && !!modelData.accountName
                            && modelData.accountName === root.remoteActive
                        readonly property color frameTint: switched ? Kirigami.Theme.positiveTextColor
                                                                    : Kirigami.Theme.disabledTextColor
                        readonly property real pad: Kirigami.Units.largeSpacing

                        Layout.alignment: Qt.AlignTop
                        Layout.preferredWidth: popupRoot.columnWidth
                        Layout.preferredHeight: popupSection.implicitHeight + pad * 2
                        radius: Kirigami.Units.cornerRadius
                        color: switched ? Qt.rgba(frameTint.r, frameTint.g, frameTint.b, 0.07) : "transparent"
                        border.width: 1
                        border.color: Qt.rgba(frameTint.r, frameTint.g, frameTint.b, switched ? 0.6 : 0.25)

                        ProviderPopupSection {
                            id: popupSection
                            x: popupCell.pad
                            y: popupCell.pad
                            width: popupCell.width - popupCell.pad * 2
                            model: popupCell.modelData.model
                            iconPath: root.iconPathFor(popupCell.modelData)
                            showPace: root.paceEnabled
                            accountName: popupCell.modelData.accountName || ""
                            accountDetail: root.accountDetail(popupCell.modelData)
                            tags: root.accountTags(popupCell.modelData)
                            trFn: root.tr
                            onLoginRequested: root.launchProvider(popupCell.modelData.model ? popupCell.modelData.model.id : "claude")
                        }
                    }
                }
            }

            // Rate limit warning (low refresh)
            PlasmaComponents.Label {
                visible: (Plasmoid.configuration.refreshInterval || 5) < 5
                text: "⚠ " + root.tr("Values under 5 min may cause rate limiting")
                font.pixelSize: Kirigami.Theme.smallFont.pixelSize
                color: Kirigami.Theme.neutralTextColor
                font.italic: true
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }

            // Absorbs any slack so the sections keep their natural heights and
            // the footer stays pinned to the bottom.
            Item { Layout.fillHeight: true }

            // ---- fixed footer ----
            ColumnLayout {
                id: popupFooter
                Layout.fillWidth: true
                spacing: Kirigami.Units.mediumSpacing

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: Kirigami.Theme.disabledTextColor
                    opacity: 0.3
                }

                RowLayout {
                    Layout.fillWidth: true
                    PlasmaComponents.Label {
                        text: root.lastUpdate !== ""
                            ? root.tr("Updated:") + " " + root.lastUpdate
                            : root.tr("Loading...")
                        font.pixelSize: Kirigami.Theme.smallFont.pixelSize
                        color: Kirigami.Theme.disabledTextColor
                    }
                    Item { Layout.fillWidth: true }
                    PlasmaComponents.Button {
                        icon.name: "view-refresh"
                        text: root.tr("Refresh")
                        onClicked: root.refreshAll()
                    }
                }
            }
        }
    }

    // ---- background / panel ----
    readonly property bool isOnPanel: Plasmoid.location === PlasmaCore.Types.TopEdge
        || Plasmoid.location === PlasmaCore.Types.BottomEdge
        || Plasmoid.location === PlasmaCore.Types.LeftEdge
        || Plasmoid.location === PlasmaCore.Types.RightEdge

    Plasmoid.backgroundHints: isOnPanel ? PlasmaCore.Types.DefaultBackground : PlasmaCore.Types.NoBackground

    Rectangle {
        visible: !root.isOnPanel
        anchors.fill: parent
        color: Kirigami.Theme.backgroundColor
        opacity: Plasmoid.configuration.backgroundOpacity
        radius: Kirigami.Units.cornerRadius
    }

    // ---- icon install (for about page) ----
    Plasma5Support.DataSource {
        id: iconInstaller
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) { disconnectSource(sourceName) }
    }

    Plasmoid.icon: "agent-usage-widget"
    toolTipMainText: root.tr("Agent Usage")
    toolTipSubText: {
        var lines = []
        for (var i = 0; i < root.panelControllers.length; i++) {
            var m = root.panelControllers[i].model
            if (!m || !m.windows || m.windows.length === 0) continue
            var who = (m.displayName || m.id)
            var acct = root.panelControllers[i].accountName
            if (acct) {
                who += " (" + acct + (root.showRemote && root.remoteActive === acct
                    ? ", " + root.tr("switched on") + " " + root.remoteHost : "") + ")"
            }
            var parts = [who + " " + Math.round(m.windows[0].percent) + "%"]
            var p = m.pace
            if (p) {
                if (!p.isWorkDay) {
                    parts.push(root.tr("Rest day"))
                } else {
                    parts.push(root.tr("Today") + " " + Math.round(p.dayPercent) + "%")
                }
                if (p.status === "behind") {
                    parts.push(root.tr("Behind by") + " " + Math.round(p.deficitPp) + "pp")
                } else if (p.status === "ahead") {
                    parts.push(root.tr("Ahead of schedule by") + " "
                        + Math.round(p.weeklyPercent - p.ceiling) + "pp")
                } else {
                    parts.push(root.tr("On schedule"))
                }
            }
            lines.push(parts.join(" · "))
        }
        return lines.length > 0 ? lines.join("\n") : root.tr("No usage data")
    }

    Component.onCompleted: {
        var iconSource = Qt.resolvedUrl("../icons/widget.svg").toString().replace("file://", "")
        iconInstaller.connectSource("bash -c 'ICON_DIR=${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor/scalable/apps && mkdir -p $ICON_DIR && cp \"" + iconSource + "\" $ICON_DIR/agent-usage-widget.svg && chmod 644 $ICON_DIR/agent-usage-widget.svg 2>/dev/null'")
        versionReader.connectSource("claude --version 2>/dev/null")
        root.probeAccounts()
        root.probeRemote()
    }
}
