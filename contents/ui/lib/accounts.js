.pragma library
/*
    SPDX-License-Identifier: GPL-3.0-or-later

    ccswitch multi-account support: pure helpers, no QML runtime dependency.

    ccswitch (github.com/matejsmisek/ccswitch) keeps several named Claude Code
    logins and swaps the live one. With it installed the widget shows one
    Claude section per saved account, and the panel follows the account that is
    switched in on a remote host (read over SSH), since that is where the
    agents actually burn the limits.

    Contract with ccswitch:
      ccswitch ls --json     -> { live, accounts: [{ name, email, org, plan,
                                  tier, enabled, relogin, live, ... }] }
      ccswitch token <name>  -> { accessToken, rateLimitTier, ... }
                                or { error, relogin }
    Neither ever prints a refresh token; ccswitch alone rotates those.
*/

// Single-quote a value for sh. Account names are already restricted by
// ccswitch to [A-Za-z0-9_.@+-], this is belt and braces for the host field.
function shellQuote(s) {
    return "'" + String(s).replace(/'/g, "'\\''") + "'";
}

// ~/.local/bin is where ccswitch installs itself, and plasmashell's PATH often
// does not include it.
var PATH_PREFIX = "PATH=\"$HOME/.local/bin:$PATH\" ";

function listCmd(ccswitchCmd) {
    return PATH_PREFIX + (ccswitchCmd || "ccswitch") + " ls --json 2>/dev/null";
}

function tokenCmd(ccswitchCmd, name) {
    return PATH_PREFIX + (ccswitchCmd || "ccswitch") + " token " + shellQuote(name) + " 2>/dev/null";
}

// Ask a remote host which account it has switched in. Falls back to the raw
// state file when the remote ccswitch predates `ls --json`.
// A ControlMaster socket keeps the once-a-minute poll to one TCP connection.
function remoteCmd(host) {
    if (!host) return "";
    var remote = "PATH=$HOME/.local/bin:$PATH; ccswitch ls --json 2>/dev/null"
        + " || cat ~/.local/state/ccswitch/active.json";
    return "ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5"
        + " -o ServerAliveCountMax=2"
        + " -o ControlMaster=auto -o ControlPath=\"${XDG_RUNTIME_DIR:-/tmp}/agentusage-ssh-%C\""
        + " -o ControlPersist=10m "
        + shellQuote(host) + " " + shellQuote(remote) + " 2>/dev/null";
}

// `ccswitch ls --json` stdout -> { live, accounts } or null when ccswitch is
// missing, broken, or has no accounts saved.
function parseAccountList(stdout) {
    var text = String(stdout || "").trim();
    if (text.length < 2) return null;
    var data;
    try { data = JSON.parse(text); } catch (e) { return null; }
    if (!data || !Array.isArray(data.accounts) || data.accounts.length === 0) return null;
    var accounts = [];
    for (var i = 0; i < data.accounts.length; i++) {
        var a = data.accounts[i] || {};
        if (!a.name) continue;
        accounts.push({
            name: String(a.name),
            email: a.email || "",
            org: a.org || "",
            accountUuid: a.accountUuid || "",
            plan: a.plan || "",
            tier: a.tier || "",
            enabled: a.enabled !== false,
            relogin: a.relogin === true,
            live: a.live === true || (data.live && data.live === a.name)
        });
    }
    if (accounts.length === 0) return null;
    return { live: data.live || "", accounts: accounts };
}

// Remote stdout -> the name of the account switched in there, or "".
// Accepts both `ccswitch ls --json` and a bare active.json.
function parseRemoteActive(stdout) {
    var text = String(stdout || "").trim();
    if (text.length < 2) return "";
    try {
        var data = JSON.parse(text);
        if (!data) return "";
        if (typeof data.live === "string") return data.live;
        if (typeof data.name === "string") return data.name;
    } catch (e) { /* fall through */ }
    return "";
}

function names(accounts) {
    var out = [];
    for (var i = 0; i < (accounts || []).length; i++) out.push(accounts[i].name);
    return out;
}

function sameNames(a, b) {
    if (!a || !b || a.length !== b.length) return false;
    for (var i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
    return true;
}

// Which account the panel shows: the one switched in on the remote host, else
// the one live on this machine, else the first in the chain.
function pickPanelAccount(accounts, remoteActive) {
    var list = accounts || [];
    if (list.length === 0) return "";
    var i;
    if (remoteActive) {
        for (i = 0; i < list.length; i++) if (list[i].name === remoteActive) return remoteActive;
    }
    for (i = 0; i < list.length; i++) if (list[i].live) return list[i].name;
    return list[0].name;
}

// Short label for the panel badge: the first letter, upper-cased.
function initial(name) {
    var s = String(name || "").replace(/^[^A-Za-z0-9]+/, "");
    return s.length > 0 ? s.charAt(0).toUpperCase() : "";
}
