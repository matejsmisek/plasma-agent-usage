/*
    ccswitch multi-account helpers + the Claude adapter's ccswitch mode.
    Node built-in only — run with: node tests/accounts_test.mjs
*/

import assert from "node:assert/strict";
import { resolve, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { loadQmlJs } from "./_qmljs.mjs";
const __dirname = dirname(fileURLToPath(import.meta.url));
const A = loadQmlJs(resolve(__dirname, "../contents/ui/lib/accounts.js"));
const Claude = loadQmlJs(resolve(__dirname, "../contents/ui/adapters/ClaudeAdapter.js"));
const { STATE } = loadQmlJs(resolve(__dirname, "../contents/ui/lib/usage.js"));

let passed = 0;
function test(name, fn) {
    try { fn(); passed++; console.log("  ok - " + name); }
    catch (e) { console.error("  FAIL - " + name + "\n        " + (e && e.message ? e.message : e)); process.exitCode = 1; }
}

const LS = JSON.stringify({
    version: 1, live: "work", manual: false,
    accounts: [
        { name: "work", live: true, email: "me@corp", org: "Corp", plan: "team", tier: "default_claude_max_5x", enabled: true, relogin: false },
        { name: "personal", live: false, email: "me@home", org: "", plan: "max", enabled: false, relogin: true }
    ]
});

console.log("accounts.js");

test("parseAccountList reads names, live and flags", () => {
    const r = A.parseAccountList(LS);
    assert.equal(r.live, "work");
    assert.deepEqual(A.names(r.accounts), ["work", "personal"]);
    assert.equal(r.accounts[0].live, true);
    assert.equal(r.accounts[1].enabled, false);
    assert.equal(r.accounts[1].relogin, true);
});
test("parseAccountList: missing ccswitch / garbage / no accounts -> null", () => {
    assert.equal(A.parseAccountList(""), null);
    assert.equal(A.parseAccountList("bash: ccswitch: command not found"), null);
    assert.equal(A.parseAccountList(JSON.stringify({ accounts: [] })), null);
});
test("parseRemoteActive accepts ls --json and bare active.json", () => {
    assert.equal(A.parseRemoteActive(LS), "work");
    assert.equal(A.parseRemoteActive(JSON.stringify({ name: "personal", manual: true })), "personal");
    assert.equal(A.parseRemoteActive(""), "");
    assert.equal(A.parseRemoteActive("ssh: connect to host clauder: timed out"), "");
});
test("pickPanelAccount: remote switch wins, then local live, then first", () => {
    const accts = A.parseAccountList(LS).accounts;
    assert.equal(A.pickPanelAccount(accts, "personal"), "personal");
    assert.equal(A.pickPanelAccount(accts, ""), "work");
    assert.equal(A.pickPanelAccount(accts, "unknown-remote-name"), "work");
    assert.equal(A.pickPanelAccount(accts.map(a => ({ ...a, live: false })), ""), "work");
    assert.equal(A.pickPanelAccount([], "x"), "");
});
test("sameNames compares order-sensitively", () => {
    assert.equal(A.sameNames(["a", "b"], ["a", "b"]), true);
    assert.equal(A.sameNames(["a", "b"], ["b", "a"]), false);
    assert.equal(A.sameNames([], ["a"]), false);
});
test("tokenCmd quotes the account and prepends ~/.local/bin", () => {
    const c = A.tokenCmd("ccswitch", "it's");
    assert.match(c, /^PATH="\$HOME\/\.local\/bin:\$PATH" ccswitch token 'it'\\''s' 2>\/dev\/null$/);
});
test("remoteCmd is empty without a host, batch-mode ssh otherwise", () => {
    assert.equal(A.remoteCmd(""), "");
    const c = A.remoteCmd("clauder");
    assert.match(c, /^ssh -o BatchMode=yes /);
    assert.match(c, / 'clauder' /);
    assert.match(c, /ccswitch ls --json/);
    assert.match(c, /active\.json/);
});
test("initial", () => {
    assert.equal(A.initial("personal"), "P");
    assert.equal(A.initial("_x"), "X");
    assert.equal(A.initial(""), "");
});

console.log("ClaudeAdapter (ccswitch mode)");

test("credentialCmd uses ccswitch token for an account, the file otherwise", () => {
    assert.match(Claude.credentialCmd({ account: "work", ccswitchCmd: "ccswitch" }), /ccswitch token 'work'/);
    assert.match(Claude.credentialCmd({}), /\.credentials\.json/);
    assert.equal(Claude.rateLimitWatchCmd({ account: "work" }), Claude.credentialCmd({ account: "work" }));
});
test("parseCredential reads the bare block ccswitch prints", () => {
    const r = Claude.parseCredential(JSON.stringify({ name: "work", accessToken: "tok", rateLimitTier: "default_claude_max_5x" }), {});
    assert.equal(r.ok, true);
    assert.equal(r.accessToken, "tok");
    assert.equal(r.plan, "Max 5x");
});
test("parseCredential: ccswitch relogin error -> tokenError with the fix", () => {
    const r = Claude.parseCredential(JSON.stringify({ name: "personal", error: "refresh token rejected", relogin: true }), {});
    assert.equal(r.ok, false);
    assert.equal(r.state, STATE.tokenError);
    assert.match(r.error, /ccswitch add personal --replace/);
});
test("parseCredential: other ccswitch error passes its message through", () => {
    const r = Claude.parseCredential(JSON.stringify({ name: "x", error: "HTTP 500 from ..." }), {});
    assert.equal(r.state, STATE.tokenError);
    assert.equal(r.error, "HTTP 500 from ...");
});

console.log(`\n${passed} passed`);
