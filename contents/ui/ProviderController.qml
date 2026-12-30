/*
    SPDX-FileCopyrightText: 2025 izll, 2026 Chris
    SPDX-License-Identifier: GPL-3.0-or-later

    Generic per-provider runtime. One instance per enabled provider.
    Holds an adapter (pure JS) and runs the full pipeline:
      read credentials (DataSource) -> parseCredential
        -> (endpoint) buildXhr + XMLHttpRequest -> parseUsage
        -> produce read-only `model` (UsageModel)
    Manages: 55s min fetch interval, refreshInterval timer, 24h cache,
    stale flag, 401/429 states, and (if adapter exposes rateLimitWatchCmd)
    rate-limit token-watch self-healing.

    NO provider-specific fetch logic lives here — everything goes through
    the adapter contract.
*/

import QtQuick
import QtCore
import org.kde.plasma.plasma5support as Plasma5Support
import "lib/usage.js" as Usage
import "lib/pace.js" as Pace

Item {
    id: controller

    // The adapter (pure JS module object: id, displayName, credentialCmd, ...)
    property var adapter
    // Plasmoid.configuration (or a subset). refreshInterval in minutes, plus userAgent.
    property var config: ({})
    // Detected user agent passed down (e.g. claude-code/<ver>); adapter may use it.
    property string userAgent: ""
    // Key of this instance in the shared cache file (pace history lives there
    // too). Defaults to the provider id; ccswitch accounts use "claude@<name>"
    // so two Claude accounts never share a record.
    property string cacheKey: adapter ? adapter.id : ""
    // Display-only metadata for a ccswitch account ({ name, email, ... });
    // null for a plain provider. Never read by the fetch pipeline.
    property var account: null
    // The ccswitch account name ("" for a plain provider).
    property string accountName: ""

    // Read-only UsageModel produced by this controller.
    readonly property alias model: d.model

    readonly property int minFetchIntervalMs: 55000
    readonly property string legacyCachePath: "$HOME/.local/share/plasma-agent-usage-cache.json"

    QtObject {
        id: d
        property var model: controller.adapter
            ? Usage.makeModel(controller.adapter.id, {
                  displayName: controller.adapter.displayName,
                  source: controller.adapter.source,
                  state: Usage.STATE.loading
              })
            : Usage.makeModel("unknown", { state: Usage.STATE.loading })

        property var credState: null
        // Daily-pace history: { windowKey, days: {...}, last: {...} } (see lib/pace.js).
        // Persisted inside the shared cache file so day boundaries survive restarts.
        property var paceHistory: null
        property bool paceLoaded: false   // persisted history restored (or known absent)
        property bool pacePending: false  // a sample arrived before that happened
        // Used only when no shared cacheStore was injected.
        property var ownCacheStore: ({})
        property double lastFetchTime: 0
        property double lastSuccessTime: 0
        property int rateLimitRetryCount: 0
        property int rateLimitRetryMs: 0   // from retry-after
    }

    // ---- stale threshold ----
    readonly property int refreshMinutes: Math.max((controller.config && controller.config.refreshInterval) || 5, 1)
    readonly property int staleThresholdMs:
        (d.model && d.model.state === Usage.STATE.rateLimited && d.rateLimitRetryMs > 0)
            ? d.rateLimitRetryMs + 60000
            : refreshMinutes * 60000 * 3

    // Patch a few fields onto the current model and reassign (so bindings update)
    function _patchModel(patch) {
        var m = d.model || {}
        var copy = {}
        for (var k in m) { if (m.hasOwnProperty(k)) copy[k] = m[k] }
        for (var j in patch) { if (patch.hasOwnProperty(j)) copy[j] = patch[j] }
        d.model = copy
    }

    // ---------- DataSources ----------

    // Reads credentials / local data
    Plasma5Support.DataSource {
        id: credReader
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            var stdout = data["stdout"] || ""
            disconnectSource(sourceName)
            controller._onCredentials(stdout)
        }
    }

    // Token watcher (rate-limit self-heal); only used if adapter provides the hook
    Plasma5Support.DataSource {
        id: tokenWatcher
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            var stdout = data["stdout"] || ""
            disconnectSource(sourceName)
            controller._onTokenWatch(stdout)
        }
    }

    // Cache store. Deliberately NOT written through the executable DataSource:
    // that would put the JSON into the command, and Plasma keeps memory for every
    // distinct source name ever connected, so plasmashell grew by gigabytes and
    // stalled on each refresh. Only ever connect constant commands.
    Settings {
        id: cacheFile
        location: StandardPaths.writableLocation(StandardPaths.GenericDataLocation)
            + "/plasma-agent-usage-cache.ini"
    }

    // Reads the JSON cache file of older versions (first start after upgrading)
    Plasma5Support.DataSource {
        id: cacheReader
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            var stdout = (data["stdout"] || "").trim()
            disconnectSource(sourceName)
            controller._onCacheLoaded(stdout)
        }
    }

    // ---------- pipeline ----------

    function refresh() {
        if (!controller.adapter) return
        var cmd = controller.adapter.credentialCmd(controller._adapterConfig())
        if (!cmd) {
            // local provider with no credential step: go straight to (no-op) usage
            controller._onCredentials("")
            return
        }
        credReader.connectSource(cmd)
    }

    function _adapterConfig() {
        var c = {}
        if (controller.config) {
            for (var k in controller.config) {
                if (controller.config.hasOwnProperty(k)) c[k] = controller.config[k]
            }
        }
        if (controller.userAgent) c.userAgent = controller.userAgent
        return c
    }

    function _onCredentials(stdout) {
        var cred = controller.adapter.parseCredential(stdout, controller._adapterConfig())
        d.credState = cred

        if (!cred || cred.ok === false) {
            controller._patchModel({
                state: cred && cred.state ? cred.state : Usage.STATE.notLoggedIn,
                plan: cred && cred.plan ? cred.plan : (d.model ? d.model.plan : ""),
                error: cred && cred.error ? cred.error : ""
            })
            return
        }

        // plan available early
        if (cred.plan) controller._patchModel({ plan: cred.plan })

        if (controller.adapter.source === "endpoint") {
            controller._fetchUsage(false)
        } else {
            // local source: adapter.parseUsage with no http
            var m = controller.adapter.parseUsage(200, stdout, function() { return null }, cred)
            controller._applyModel(m)
        }
    }

    function _fetchUsage(force) {
        var now = Date.now()
        if (!force && d.lastFetchTime > 0 && (now - d.lastFetchTime) < controller.minFetchIntervalMs) {
            return
        }
        d.lastFetchTime = now

        var req = controller.adapter.buildXhr(d.credState, controller._adapterConfig())
        if (!req) {
            controller._patchModel({ state: Usage.STATE.notLoggedIn })
            return
        }

        var xhr = new XMLHttpRequest()
        xhr.open(req.method || "GET", req.url)
        if (req.headers) {
            for (var h in req.headers) {
                if (req.headers.hasOwnProperty(h)) xhr.setRequestHeader(h, req.headers[h])
            }
        }
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            var getHeader = function(name) { return xhr.getResponseHeader(name) }
            var m = controller.adapter.parseUsage(xhr.status, xhr.responseText, getHeader, d.credState)
            controller._applyModel(m)
        }
        xhr.send(req.body || null)
    }

    function _applyModel(m) {
        if (!m) return

        if (m.state === Usage.STATE.ok) {
            d.lastSuccessTime = Date.now()
            d.rateLimitRetryCount = 0
            d.rateLimitRetryMs = 0
            m.lastSuccess = d.lastSuccessTime
            m.isStale = false
            d.model = m
            // Fold this observation into the pace history, then attach the
            // derived pace object to the model (patches d.model again).
            controller._recomputePace(true)
            controller._saveCache(d.model)
        } else if (m.state === Usage.STATE.rateLimited) {
            d.rateLimitRetryCount++
            if (m.retryAfter && m.retryAfter > 0) d.rateLimitRetryMs = m.retryAfter * 1000
            d.lastFetchTime = 0  // allow retry timer to fire
            // keep previous windows/models so the panel can still show dimmed values
            controller._patchModel({ state: Usage.STATE.rateLimited, error: m.error || "" })
        } else if (m.state === Usage.STATE.tokenError) {
            controller._patchModel({ state: Usage.STATE.tokenError, error: m.error || "" })
        } else {
            // error / other: keep cached values if any, just flip state
            controller._patchModel({ state: m.state, error: m.error || "" })
        }
    }

    // ---------- daily pace ----------

    readonly property bool paceEnabled: !(controller.config && controller.config.paceEnabled === false)
    readonly property string paceWorkDays:
        (controller.config && controller.config.paceWorkDays) || Pace.DEFAULT_WORK_DAYS

    // Opened once the persisted history has been restored (or found absent);
    // any sample that arrived earlier is replayed now.
    function _openPaceGate() {
        if (d.paceLoaded) return
        d.paceLoaded = true
        if (d.pacePending) {
            d.pacePending = false
            if (controller._recomputePace(true) && d.model
                    && d.model.state === Usage.STATE.ok) {
                controller._saveCache(d.model)
            }
        }
    }

    // Recompute the pace object hanging off the model.
    //   sample = true  -> also fold the current window percentage into the
    //                     history (a real observation, or a day rollover)
    //   sample = false -> pure recompute (clock moved, config changed)
    // Returns true when the persisted history changed and the caller should
    // write the cache file.
    function _recomputePace(sample) {
        var m = d.model
        if (!controller.paceEnabled) {
            if (m && m.pace) controller._patchModel({ pace: null })
            return false
        }
        if (!m || !m.windows || m.windows.length === 0) return false

        var win = Pace.pickWindow(m.windows)
        if (!win) {
            // Provider has no window long enough to split across days.
            if (m.pace) controller._patchModel({ pace: null })
            return false
        }

        var dirty = false
        if (sample) {
            if (!d.paceLoaded) {
                d.pacePending = true
                return false
            }
            var next = Pace.updateHistory(d.paceHistory, Pace.windowKeyFor(win),
                                          win.percent, Date.now())
            // Compare the MATERIAL content only. A whole-object comparison also
            // saw `last.ms`, which moves on every sample, so this reported a
            // change once a minute and had the caller rewrite the cache file --
            // one shell process per provider per minute, forever.
            if (Pace.historyDigest(next) !== Pace.historyDigest(d.paceHistory)) {
                d.paceHistory = next
                dirty = true
            }
        }

        // Only reassign the model when the pace actually moved: this runs every
        // minute, and each patch re-binds the whole panel and popup.
        var pace = Pace.compute({
            windows: m.windows,
            workDays: controller.paceWorkDays,
            history: d.paceHistory,
            nowMs: Date.now()
        })
        if (JSON.stringify(pace) !== JSON.stringify(m.pace || null)) {
            controller._patchModel({ pace: pace })
        }
        return dirty
    }

    // Roll the day over and refresh "resets in" without waiting for a fetch.
    // Sampling here is deliberate: at midnight the last known percentage is
    // exactly what should be recorded as the new day's opening value.
    Timer {
        interval: 60000
        running: true
        repeat: true
        onTriggered: {
            if (d.lastSuccessTime <= 0) return
            if (controller._recomputePace(true) && d.model
                    && d.model.state === Usage.STATE.ok) {
                controller._saveCache(d.model)
            }
        }
    }

    // Config changes (work days, feature toggle) must not wait for a fetch.
    onPaceEnabledChanged: controller._recomputePace(false)
    onPaceWorkDaysChanged: controller._recomputePace(false)

    // Safety net: if the cache DataSource never reports back, don't strand the
    // pace feature waiting for a gate that will never open.
    Timer {
        interval: 5000
        running: !d.paceLoaded
        repeat: false
        onTriggered: controller._openPaceGate()
    }

    // ---------- cache ----------

    function _saveCache(m) {
        var record = {
            id: m.id,
            displayName: m.displayName,
            plan: m.plan,
            state: m.state,
            source: m.source,
            windows: m.windows,
            models: m.models,
            pace: d.paceHistory,
            timestamp: Date.now()
        }
        // Merge into the multi-provider cache file under this provider's id.
        // We keep an in-memory mirror of the whole file (seeded by cacheReader at
        // startup) and rewrite the merged object — dependency-free, no jq/python.
        var pid = controller.cacheKey || m.id
        controller._cacheMemory[pid] = record
        cacheFile.setValue("cache", JSON.stringify(controller._cacheMemory))
    }

    // Mirror of the whole cache file, keyed by provider id. Every controller
    // rewrites the ENTIRE file, so this object MUST be shared between them —
    // with one mirror each, the last writer reverts every other provider to
    // whatever that writer saw at startup. Injected by main.qml; the fallback
    // keeps a lone controller (and the tests) working.
    property var cacheStore: null
    readonly property var _cacheMemory: cacheStore ? cacheStore : d.ownCacheStore

    function _onCacheLoaded(stdout) {
        var rec = null
        try {
            if (stdout.length > 2) {
                var all = JSON.parse(stdout) || {}
                // Merge, never replace: another controller may already have
                // written a fresher record into the shared store while this
                // read was in flight, and it must not be reverted to the file.
                var store = controller._cacheMemory
                for (var k in all) {
                    if (all.hasOwnProperty(k) && !store.hasOwnProperty(k)) store[k] = all[k]
                }
                rec = all[controller.cacheKey] || null
            }
        } catch (e) {
            rec = null  // ignore cache parse errors
        }

        // Restore the pace history BEFORE opening the gate: opening it replays a
        // sample that arrived while the read was in flight, and that replay must
        // see the persisted opening values. The history is keyed by window and
        // self-invalidates, so it is restored regardless of the 24h cutoff.
        if (rec && rec.pace) d.paceHistory = rec.pace
        controller._openPaceGate()

        if (!rec) return
        var age = Date.now() - (rec.timestamp || 0)
        if (age >= 86400000) return  // > 24h, ignore
        // Only seed if we don't already have fresh data
        if (d.lastSuccessTime > 0) return
        d.lastSuccessTime = rec.timestamp || 0
        controller._patchModel({
            plan: rec.plan || "",
            windows: rec.windows || [],
            models: rec.models || [],
            state: d.model.state === Usage.STATE.loading ? Usage.STATE.ok : d.model.state,
            lastSuccess: rec.timestamp || 0,
            isStale: age > controller.staleThresholdMs
        })
        // Cached windows are enough to render the pace bar right away, so the
        // panel isn't blank until the first network round-trip lands.
        controller._recomputePace(false)
    }

    function loadCache() {
        var saved = String(cacheFile.value("cache", "") || "")
        if (saved.length > 2) {
            controller._onCacheLoaded(saved)
            return
        }
        cacheReader.connectSource("cat " + controller.legacyCachePath + " 2>/dev/null")
    }

    // ---------- timers ----------

    Timer {
        id: staleTimer
        interval: 60000
        running: true
        repeat: true
        onTriggered: {
            if (d.lastSuccessTime > 0) {
                var stale = (Date.now() - d.lastSuccessTime) > controller.staleThresholdMs
                if (d.model && d.model.isStale !== stale) {
                    controller._patchModel({ isStale: stale })
                }
            }
        }
    }

    Timer {
        id: refreshTimer
        interval: controller.refreshMinutes * 60000
        running: d.model ? d.model.state !== Usage.STATE.rateLimited : true
        repeat: true
        onTriggered: controller.refresh()
    }

    // Rate-limit backoff: retry-after + 10s buffer, else 5/10/15min capped
    readonly property int rateLimitBackoffMs: d.rateLimitRetryMs > 0
        ? d.rateLimitRetryMs + 10000
        : Math.min((d.rateLimitRetryCount + 1) * 300000, 900000)

    Timer {
        id: rateLimitRetryTimer
        interval: controller.rateLimitBackoffMs
        running: d.model ? d.model.state === Usage.STATE.rateLimited : false
        repeat: true
        onTriggered: controller.refresh()
    }

    // Token watcher during rate limit (only if adapter exposes the hook)
    Timer {
        id: tokenWatchTimer
        interval: 30000
        running: (d.model ? d.model.state === Usage.STATE.rateLimited : false)
            && controller.adapter && typeof controller.adapter.rateLimitWatchCmd === "function"
        repeat: true
        onTriggered: {
            var cmd = controller.adapter.rateLimitWatchCmd(controller._adapterConfig())
            if (cmd) tokenWatcher.connectSource(cmd)
        }
    }

    function _onTokenWatch(stdout) {
        var cred = controller.adapter.parseCredential(stdout, controller._adapterConfig())
        if (cred && cred.ok && cred.accessToken
                && (!d.credState || cred.accessToken !== d.credState.accessToken)) {
            d.credState = cred
            d.rateLimitRetryCount = 0
            d.rateLimitRetryMs = 0
            d.lastFetchTime = 0
            controller._patchModel({ state: Usage.STATE.loading })
            controller._fetchUsage(true)
        }
    }

    // An adapter assigned after construction (main.qml holds the plain Claude
    // provider back until it knows whether ccswitch accounts replace it) still
    // has to load its cache and fetch once. Later adapter swaps are the
    // owner's business (see the Gemini endpoint toggle in main.qml).
    // Gated on completion: before it, cacheStore may not be injected yet, and a
    // cache write from the private fallback mirror would clobber the shared file.
    property bool _completed: false
    property bool _started: false
    function _start() {
        if (!controller._completed || controller._started || !controller.adapter) return
        controller._started = true
        controller.loadCache()
        controller.refresh()
    }
    onAdapterChanged: controller._start()
    Component.onCompleted: {
        controller._completed = true
        controller._start()
    }
}
