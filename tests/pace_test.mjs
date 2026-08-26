/*
    Pure-JS unit tests for lib/pace.js (daily attribution of a weekly window).
    Node built-in only — run with: node tests/pace_test.mjs

    NOTE: pace.js works in LOCAL calendar days by design, so these tests pin
    TZ=Europe/Prague via a re-exec below to stay deterministic.
*/

import assert from "node:assert/strict";
import { resolve, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { spawnSync } from "node:child_process";

const __dirname = dirname(fileURLToPath(import.meta.url));

// pace.js is timezone-sensitive; re-exec once under a fixed zone.
const TZ = "Europe/Prague";
if (process.env.TZ !== TZ) {
    const r = spawnSync(process.execPath, [fileURLToPath(import.meta.url)], {
        stdio: "inherit",
        env: { ...process.env, TZ },
    });
    process.exit(r.status ?? 1);
}

const { loadQmlJs } = await import("./_qmljs.mjs");
const Pace = loadQmlJs(resolve(__dirname, "../contents/ui/lib/pace.js"));
const Usage = loadQmlJs(resolve(__dirname, "../contents/ui/lib/usage.js"));

let passed = 0;
const failures = [];
function test(name, fn) {
    try {
        fn();
        passed++;
        console.log("  ok - " + name);
    } catch (e) {
        failures.push({ name, e });
        console.log("  FAIL - " + name + "\n        " + (e && e.message));
    }
}
const near = (a, b, eps = 0.01) =>
    assert.ok(Math.abs(a - b) <= eps, `expected ${a} to be within ${eps} of ${b}`);

// ---- Real-world fixture: the live shape of Claude's weekly window ----
// Window: Sat 2026-08-22 12:00Z .. Sat 2026-08-29 12:00Z (contains exactly one
// Mon-Fri block in Europe/Prague, i.e. UTC+2 in August).
const RESET = "2026-08-29T12:00:00.006820+00:00";
const weeklyWindow = (percent) =>
    Usage.makeWindow("weekly", "Weekly (7day)", percent, RESET, "", 168);
const sessionWindow = (percent) =>
    Usage.makeWindow("session", "Session (5hr)", percent, "2026-08-26T11:40:00.006796+00:00", "", 5);

// local-time helper -> ms
const at = (iso) => new Date(iso).getTime();
const MON = "2026-08-24", TUE = "2026-08-25", WED = "2026-08-26";
const THU = "2026-08-27", FRI = "2026-08-28";

console.log("\n== work-day mask ==");

test("parseWorkDays default is Mon-Fri", () => {
    assert.deepEqual(Pace.parseWorkDays(undefined),
        [false, true, true, true, true, true, false]);
});

test("parseWorkDays round-trips through workDaysMask", () => {
    assert.equal(Pace.workDaysMask(Pace.parseWorkDays("1111111")), "1111111");
    assert.equal(Pace.workDaysMask(Pace.parseWorkDays("0000000")), "0000000");
});

test("parseWorkDays rejects malformed masks and falls back to the default", () => {
    assert.equal(Pace.workDaysMask(Pace.parseWorkDays("011")), Pace.DEFAULT_WORK_DAYS);
    assert.equal(Pace.workDaysMask(Pace.parseWorkDays(null)), Pace.DEFAULT_WORK_DAYS);
});

console.log("\n== window selection ==");

test("pickWindow chooses the weekly window over the 5h session", () => {
    const w = Pace.pickWindow([sessionWindow(38), weeklyWindow(26)]);
    assert.equal(w.key, "weekly");
});

test("pickWindow ignores windows below the 48h threshold", () => {
    assert.equal(Pace.pickWindow([sessionWindow(38)]), null);
    // Gemini's daily window is 24h -> not attributable
    assert.equal(Pace.pickWindow([Usage.makeWindow("daily", "Daily", 10, RESET, "", 24)]), null);
});

test("pickWindow ignores windows with unknown span or no reset time", () => {
    assert.equal(Pace.pickWindow([Usage.makeWindow("x", "X", 10, RESET)]), null);
    assert.equal(Pace.pickWindow([Usage.makeWindow("x", "X", 10, null, "", 168)]), null);
    assert.equal(Pace.pickWindow([]), null);
    assert.equal(Pace.pickWindow(null), null);
});

test("windowKeyFor is stable against the API's drifting sub-second resets_at", () => {
    const a = Pace.windowKeyFor(weeklyWindow(26));
    const b = Pace.windowKeyFor(
        Usage.makeWindow("weekly", "Weekly (7day)", 27, "2026-08-29T12:00:00.999999+00:00", "", 168));
    assert.equal(a, b, "sub-second drift must not invalidate the history");
});

test("windowKeyFor changes when the window itself rolls over", () => {
    const a = Pace.windowKeyFor(weeklyWindow(26));
    const b = Pace.windowKeyFor(
        Usage.makeWindow("weekly", "Weekly (7day)", 0, "2026-09-05T12:00:00.000000+00:00", "", 168));
    assert.notEqual(a, b);
});

console.log("\n== schedule ==");

const bounds = Pace.windowBounds(weeklyWindow(26));
const schedule = Pace.buildSchedule(bounds.startMs, bounds.endMs, Pace.DEFAULT_WORK_DAYS);

test("weekly window starts 168h before its reset", () => {
    assert.equal(new Date(bounds.startMs).toISOString(), "2026-08-22T12:00:00.006Z");
});

test("the Sat-noon..Sat-noon window spans 8 local calendar days", () => {
    // Sat 22 (partial), Sun 23, Mon 24 .. Fri 28, Sat 29 (partial)
    assert.equal(schedule.length, 8);
    assert.deepEqual(schedule.map(s => s.key),
        ["2026-08-22", "2026-08-23", MON, TUE, WED, THU, FRI, "2026-08-29"]);
});

test("exactly the five weekdays are working days", () => {
    const work = schedule.filter(s => s.isWorkDay && s.share > 0).map(s => s.key);
    assert.deepEqual(work, [MON, TUE, WED, THU, FRI]);
});

test("each working day gets 20pp and targets run 20/40/60/80/100", () => {
    const work = schedule.filter(s => s.isWorkDay);
    work.forEach(s => near(s.share, 20));
    assert.deepEqual(work.map(s => Math.round(s.target)), [20, 40, 60, 80, 100]);
    assert.deepEqual(work.map(s => Math.round(s.prevTarget)), [0, 20, 40, 60, 80]);
});

test("weekend days carry no budget and hold the running target", () => {
    const sat = schedule[0], sun = schedule[1], lastSat = schedule[7];
    assert.equal(sat.isWorkDay, false);
    assert.equal(sun.isWorkDay, false);
    near(sat.share, 0);
    near(sun.share, 0);
    near(sun.target, 0);           // nothing owed before Monday
    near(lastSat.target, 100);     // whole budget owed by the trailing Saturday
});

test("the last slot's target is exactly 100 (no float drift)", () => {
    assert.equal(schedule[schedule.length - 1].target, 100);
});

test("partial first/last days are weighted, not counted whole", () => {
    // Sat 22 12:00Z = 14:00 local -> 10h of 24h inside the window
    near(schedule[0].fraction, 10 / 24, 0.001);
    near(schedule[7].fraction, 14 / 24, 0.001);
});

test("enabling all 7 days splits the budget by real time-in-window", () => {
    const all = Pace.buildSchedule(bounds.startMs, bounds.endMs, "1111111");
    const total = all.reduce((a, s) => a + s.share, 0);
    near(total, 100);
    // 6 full days + 10h + 14h = 7 days of weight; a full day is 1/7 of it
    near(all[2].share, 100 / 7, 0.01);
    near(all[0].share, (10 / 24) * (100 / 7), 0.01);
});

test("a window with no working days at all yields zero shares, not NaN", () => {
    const none = Pace.buildSchedule(bounds.startMs, bounds.endMs, "0000000");
    assert.equal(none.length, 8);
    none.forEach(s => assert.equal(s.share, 0));
    none.forEach(s => assert.ok(!isNaN(s.target)));
});

test("buildSchedule rejects an inverted or empty range", () => {
    assert.deepEqual(Pace.buildSchedule(bounds.endMs, bounds.startMs, "0111110"), []);
    assert.deepEqual(Pace.buildSchedule(bounds.startMs, bounds.startMs, "0111110"), []);
});

test("slotIndexAt finds the day containing a moment, -1 outside the window", () => {
    assert.equal(schedule[Pace.slotIndexAt(schedule, at("2026-08-26T10:54:00+02:00"))].key, WED);
    assert.equal(Pace.slotIndexAt(schedule, at("2026-09-10T10:00:00+02:00")), -1);
});

console.log("\n== history store ==");

test("first observation opens today at the current value", () => {
    const h = Pace.updateHistory(null, "k", 26, at("2026-08-26T10:00:00+02:00"));
    assert.deepEqual(h.days[WED], { open: 26, close: 26 });
    assert.equal(h.last.day, WED);
    assert.equal(Pace.dayUsed(h, WED), 0);
});

test("later observations on the same day extend close, not open", () => {
    let h = Pace.updateHistory(null, "k", 26, at("2026-08-26T10:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 31, at("2026-08-26T15:00:00+02:00"));
    assert.deepEqual(h.days[WED], { open: 26, close: 31 });
    assert.equal(Pace.dayUsed(h, WED), 5);
});

test("day rollover opens the new day at YESTERDAY's last value", () => {
    // This is the point of persisting `last`: the widget may only wake up
    // mid-morning, and the first value it sees then is not the day's opening.
    let h = Pace.updateHistory(null, "k", 15, at("2026-08-24T22:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 22, at("2026-08-25T10:00:00+02:00"));
    assert.deepEqual(h.days[MON], { open: 15, close: 15 });
    assert.deepEqual(h.days[TUE], { open: 15, close: 22 });
    assert.equal(Pace.dayUsed(h, TUE), 7);
});

test("a changed window key resets the history", () => {
    let h = Pace.updateHistory(null, "weekly@1", 40, at("2026-08-26T10:00:00+02:00"));
    h = Pace.updateHistory(h, "weekly@2", 3, at("2026-08-26T11:00:00+02:00"));
    assert.equal(h.windowKey, "weekly@2");
    assert.deepEqual(Object.keys(h.days), [WED]);
    assert.deepEqual(h.days[WED], { open: 3, close: 3 });
});

test("a percentage that moves down lowers open so usage never goes negative", () => {
    let h = Pace.updateHistory(null, "k", 26, at("2026-08-26T10:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 20, at("2026-08-26T11:00:00+02:00"));
    assert.equal(Pace.dayUsed(h, WED), 0);
    assert.equal(h.days[WED].open, 20);
});

test("updateHistory never mutates its input", () => {
    const h1 = Pace.updateHistory(null, "k", 10, at("2026-08-24T10:00:00+02:00"));
    const snapshot = JSON.stringify(h1);
    Pace.updateHistory(h1, "k", 99, at("2026-08-26T10:00:00+02:00"));
    assert.equal(JSON.stringify(h1), snapshot);
});

test("dayUsed returns null for a day that was never observed", () => {
    const h = Pace.updateHistory(null, "k", 10, at("2026-08-24T10:00:00+02:00"));
    assert.equal(Pace.dayUsed(h, FRI), null);
    assert.equal(Pace.dayUsed(null, MON), null);
});

test("skipped days (machine off) leave gaps rather than fabricating data", () => {
    let h = Pace.updateHistory(null, "k", 15, at("2026-08-24T22:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 40, at("2026-08-27T09:00:00+02:00"));
    assert.equal(Pace.dayUsed(h, TUE), null);
    assert.equal(Pace.dayUsed(h, WED), null);
    assert.deepEqual(h.days[THU], { open: 15, close: 40 });
});

console.log("\n== the user's worked example ==");

// "On Monday the panel is capped at 100% = 20% of weekly usage. Monday morning
//  the bar reads 0%; after using 15% of weekly it reads 75%."
test("Monday: 15% weekly of a 20pp slice reads 75%", () => {
    const now = at("2026-08-24T18:00:00+02:00");
    const h = Pace.updateHistory(null, "k", 0, at("2026-08-24T00:05:00+02:00"));
    const p = Pace.compute({ windows: [weeklyWindow(15)], workDays: "0111110",
                             history: h, nowMs: now });
    near(p.floor, 0);
    near(p.ceiling, 20);
    near(p.dayPercent, 75);
    assert.equal(p.status, "onTrack");   // nothing owed yet on day one
    near(p.owedPp, 0);
});

test("Monday morning with nothing used reads 0%", () => {
    const p = Pace.compute({ windows: [weeklyWindow(0)], workDays: "0111110",
                             history: null, nowMs: at("2026-08-24T08:00:00+02:00") });
    near(p.dayPercent, 0);
    near(p.ceiling, 20);
});

// "On Tuesday it sits at 0% and the 100% ceiling is at 40%."
test("Tuesday after a 15% Monday: bar sits at 0%, ceiling still 40%", () => {
    let h = Pace.updateHistory(null, "k", 15, at("2026-08-24T23:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 15, at("2026-08-25T08:00:00+02:00"));
    const p = Pace.compute({ windows: [weeklyWindow(15)], workDays: "0111110",
                             history: h, nowMs: at("2026-08-25T08:00:00+02:00") });
    near(p.floor, 15);
    near(p.ceiling, 40);
    near(p.dayPercent, 0);
});

test("Tuesday catch-up: the slice grows to 25pp, and 40% weekly fills it", () => {
    let h = Pace.updateHistory(null, "k", 15, at("2026-08-24T23:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 15, at("2026-08-25T08:00:00+02:00"));
    const paceAt = (pct) => Pace.compute({ windows: [weeklyWindow(pct)], workDays: "0111110",
                                           history: h, nowMs: at("2026-08-25T16:00:00+02:00") });
    near(paceAt(15).dayPercent, 0);
    near(paceAt(20).dayPercent, 20);    // 5 of 25pp
    near(paceAt(27).dayPercent, 48);    // 12 of 25pp
    near(paceAt(40).dayPercent, 100);   // back on schedule
    near(paceAt(40).needPp, 0);
    near(paceAt(15).needPp, 25);
});

test("the nominal-day tick sits at 80% of a 25pp catch-up slice", () => {
    let h = Pace.updateHistory(null, "k", 15, at("2026-08-24T23:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 15, at("2026-08-25T08:00:00+02:00"));
    const p = Pace.compute({ windows: [weeklyWindow(15)], workDays: "0111110",
                             history: h, nowMs: at("2026-08-25T16:00:00+02:00") });
    near(p.nominalMark, 80);   // a normal 20pp day covers 20/25 of today's job
    near(p.sharePp, 20);
});

test("falling further behind keeps growing the slice", () => {
    // Mon opened 0 closed 15, Tue closed 30 -> Wed spans 30..60 (30pp)
    let h = Pace.updateHistory(null, "k", 0, at("2026-08-24T08:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 15, at("2026-08-24T23:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 30, at("2026-08-25T23:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 30, at("2026-08-26T09:00:00+02:00"));
    const p = Pace.compute({ windows: [weeklyWindow(30)], workDays: "0111110",
                             history: h, nowMs: at("2026-08-26T09:00:00+02:00") });
    near(p.floor, 30);
    near(p.ceiling, 60);
    near(p.dayPercent, 0);
    near(p.nominalMark, 100 * 20 / 30, 0.01);
});

console.log("\n== deficit / status ==");

test("deficit is measured against what is owed at the START of today", () => {
    // Wednesday: Mon+Tue are done, so 40pp is owed; actual 26 -> 14pp behind.
    // Today's own 20pp share is not due yet.
    const p = Pace.compute({ windows: [weeklyWindow(26)], workDays: "0111110",
                             history: null, nowMs: at("2026-08-26T10:54:00+02:00") });
    near(p.owedPp, 40);
    near(p.deficitPp, 14);
    near(p.daysBehind, 0.7);
    assert.equal(p.status, "behind");
});

test("exactly on schedule reports onTrack with no deficit", () => {
    const p = Pace.compute({ windows: [weeklyWindow(40)], workDays: "0111110",
                             history: null, nowMs: at("2026-08-26T09:00:00+02:00") });
    near(p.deficitPp, 0);
    assert.equal(p.status, "onTrack");
});

test("past today's ceiling reports ahead", () => {
    const p = Pace.compute({ windows: [weeklyWindow(75)], workDays: "0111110",
                             history: null, nowMs: at("2026-08-26T09:00:00+02:00") });
    assert.equal(p.status, "ahead");
    near(p.needPp, 0);
});

test("dayPercent may exceed 100 while dayFill stays clamped for drawing", () => {
    let h = Pace.updateHistory(null, "k", 40, at("2026-08-26T00:05:00+02:00"));
    const p = Pace.compute({ windows: [weeklyWindow(80)], workDays: "0111110",
                             history: h, nowMs: at("2026-08-26T18:00:00+02:00") });
    assert.ok(p.dayPercent > 100, `expected >100, got ${p.dayPercent}`);
    assert.equal(p.dayFill, 100);
});

console.log("\n== weekends and edges ==");

test("a rest day has no slice to fill and is flagged as such", () => {
    const p = Pace.compute({ windows: [weeklyWindow(26)], workDays: "0111110",
                             history: null, nowMs: at("2026-08-23T14:00:00+02:00") });
    assert.equal(p.isWorkDay, false);
    assert.equal(p.dayPercent, 0);
    near(p.sharePp, 0);
});

test("the trailing Saturday still reports the full week's shortfall", () => {
    const p = Pace.compute({ windows: [weeklyWindow(26)], workDays: "0111110",
                             history: null, nowMs: at("2026-08-29T09:00:00+02:00") });
    assert.equal(p.isWorkDay, false);
    near(p.owedPp, 100);
    near(p.deficitPp, 74);
    assert.equal(p.status, "behind");
});

test("without stored history the floor falls back to the scheduled one", () => {
    // On schedule -> floor is the scheduled prevTarget (40 on Wednesday)
    const on = Pace.compute({ windows: [weeklyWindow(50)], workDays: "0111110",
                              history: null, nowMs: at("2026-08-26T12:00:00+02:00") });
    near(on.floor, 40);
    near(on.dayPercent, 50);
    assert.equal(on.hasHistory, false);
    // Behind -> floor is the current value, so the bar starts at 0 rather than negative
    const behind = Pace.compute({ windows: [weeklyWindow(26)], workDays: "0111110",
                                  history: null, nowMs: at("2026-08-26T12:00:00+02:00") });
    near(behind.floor, 26);
    near(behind.dayPercent, 0);
    assert.ok(behind.dayPercent >= 0);
});

test("compute returns null when no window is attributable", () => {
    assert.equal(Pace.compute({ windows: [sessionWindow(38)], nowMs: Date.now() }), null);
    assert.equal(Pace.compute({ windows: [], nowMs: Date.now() }), null);
    assert.equal(Pace.compute(null), null);
});

test("compute returns null outside the window (stale reset time)", () => {
    assert.equal(Pace.compute({ windows: [weeklyWindow(26)], workDays: "0111110",
                                history: null, nowMs: at("2026-09-20T10:00:00+02:00") }), null);
});

test("a fully disabled work week degrades to null-ish shares without NaN", () => {
    const p = Pace.compute({ windows: [weeklyWindow(26)], workDays: "0000000",
                             history: null, nowMs: at("2026-08-26T12:00:00+02:00") });
    assert.equal(p.isWorkDay, false);
    assert.ok(!isNaN(p.dayPercent));
    assert.ok(!isNaN(p.deficitPp));
    assert.equal(p.daysBehind, 0);
    assert.equal(p.workDayCount, 0);
});

console.log("\n== per-day strip ==");

test("the strip covers the five working days and marks today", () => {
    const p = Pace.compute({ windows: [weeklyWindow(26)], workDays: "0111110",
                             history: null, nowMs: at("2026-08-26T10:54:00+02:00") });
    assert.deepEqual(p.strip.map(s => s.weekday), ["Mon", "Tue", "Wed", "Thu", "Fri"]);
    assert.deepEqual(p.strip.map(s => s.isToday), [false, false, true, false, false]);
    assert.deepEqual(p.strip.map(s => s.isPast), [true, true, false, false, false]);
    assert.deepEqual(p.strip.map(s => s.isFuture), [false, false, false, true, true]);
});

test("the strip reports real per-day consumption once history exists", () => {
    let h = Pace.updateHistory(null, "k", 0, at("2026-08-24T08:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 18, at("2026-08-24T22:00:00+02:00"));   // Mon used 18pp
    h = Pace.updateHistory(h, "k", 24, at("2026-08-25T22:00:00+02:00"));   // Tue used 6pp
    h = Pace.updateHistory(h, "k", 26, at("2026-08-26T10:54:00+02:00"));   // Wed so far 2pp
    const p = Pace.compute({ windows: [weeklyWindow(26)], workDays: "0111110",
                             history: h, nowMs: at("2026-08-26T10:54:00+02:00") });
    const by = Object.fromEntries(p.strip.map(s => [s.weekday, s]));
    near(by.Mon.usedPp, 18);
    near(by.Tue.usedPp, 6);
    near(by.Wed.usedPp, 2);
    near(by.Mon.fill, 90);    // 18 of 20pp
    near(by.Tue.fill, 30);
    assert.equal(by.Thu.usedPp, null);   // never observed
    assert.equal(by.Thu.fill, null);
});

console.log("\n== colors ==");

// Bands are relative to today's slice: below the nominal-day tick is warn,
// from the tick up to the full allocation is ok, past the allocation is danger.

test("behind: below the tick is warn, tick..100 is ok, past 100 is danger", () => {
    // Mon closed at 15 (target 20) -> Tue spans 15..40, tick at 20/25 = 80%
    let h = Pace.updateHistory(null, "k", 15, at("2026-08-24T23:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 15, at("2026-08-25T08:00:00+02:00"));
    const colorAt = (pct) => Pace.paceColor(Pace.compute({
        windows: [weeklyWindow(pct)], workDays: "0111110",
        history: h, nowMs: at("2026-08-25T16:00:00+02:00") }));

    assert.equal(colorAt(15), Usage.COLOR.warn);    //   0% of the bar
    assert.equal(colorAt(25), Usage.COLOR.warn);    //  40%, below the tick
    assert.equal(colorAt(34), Usage.COLOR.warn);    //  76%, still below
    assert.equal(colorAt(35), Usage.COLOR.ok);      //  80%, exactly the tick
    assert.equal(colorAt(38), Usage.COLOR.ok);      //  92%
    assert.equal(colorAt(40), Usage.COLOR.ok);      // 100%, back on schedule
    assert.equal(colorAt(41), Usage.COLOR.danger);  // past today's allocation
    assert.equal(colorAt(60), Usage.COLOR.danger);
});

test("the tick is exactly where warn becomes ok", () => {
    let h = Pace.updateHistory(null, "k", 15, at("2026-08-24T23:00:00+02:00"));
    h = Pace.updateHistory(h, "k", 15, at("2026-08-25T08:00:00+02:00"));
    const p = Pace.compute({ windows: [weeklyWindow(35)], workDays: "0111110",
                             history: h, nowMs: at("2026-08-25T16:00:00+02:00") });
    near(p.nominalMark, 80);
    near(p.dayPercent, 80);
    assert.equal(Pace.paceColor(p), Usage.COLOR.ok);
});

test("a day that starts on schedule collapses the ok band to its allocation", () => {
    // floor == prevTarget, so the slice IS one nominal day and the tick is at 100
    let h = Pace.updateHistory(null, "k", 40, at("2026-08-26T00:05:00+02:00"));
    const colorAt = (pct) => Pace.paceColor(Pace.compute({
        windows: [weeklyWindow(pct)], workDays: "0111110",
        history: h, nowMs: at("2026-08-26T16:00:00+02:00") }));
    assert.equal(colorAt(40), Usage.COLOR.warn);    //   0%
    assert.equal(colorAt(50), Usage.COLOR.warn);    //  50%
    assert.equal(colorAt(59), Usage.COLOR.warn);    //  95%
    assert.equal(colorAt(60), Usage.COLOR.ok);      // 100%, allocation met
    assert.equal(colorAt(62), Usage.COLOR.danger);  // over-spent
});

test("overshooting far is danger, not wrapped back to ok", () => {
    let h = Pace.updateHistory(null, "k", 40, at("2026-08-26T00:05:00+02:00"));
    const p = Pace.compute({ windows: [weeklyWindow(100)], workDays: "0111110",
                             history: h, nowMs: at("2026-08-26T18:00:00+02:00") });
    assert.ok(p.dayPercent > 100);
    assert.equal(p.dayFill, 100);
    assert.equal(Pace.paceColor(p), Usage.COLOR.danger);
});

test("colors are judged per day, so the same weekly % reads differently", () => {
    const colorOn = (pct, when) => Pace.paceColor(Pace.compute({
        windows: [weeklyWindow(pct)], workDays: "0111110",
        history: null, nowMs: at(when) }));
    // 40% weekly: two days' budget already spent on Monday, but a shortfall by Friday
    assert.equal(colorOn(40, "2026-08-24T18:00:00+02:00"), Usage.COLOR.danger);
    assert.equal(colorOn(40, "2026-08-28T18:00:00+02:00"), Usage.COLOR.warn);
});

test("rest days and missing pace are muted", () => {
    const rest = Pace.compute({ windows: [weeklyWindow(26)], workDays: "0111110",
                                history: null, nowMs: at("2026-08-23T14:00:00+02:00") });
    assert.equal(Pace.paceColor(rest), Usage.COLOR.muted);
    assert.equal(Pace.paceColor(null), Usage.COLOR.muted);
});

console.log("\n== DST ==");

test("a 23-hour spring-forward day is still one slot with full weight", () => {
    // Europe/Prague springs forward on 2026-03-29 (a Sunday)
    const win = Usage.makeWindow("weekly", "Weekly", 50, "2026-04-04T12:00:00+00:00", "", 168);
    const b = Pace.windowBounds(win);
    const sched = Pace.buildSchedule(b.startMs, b.endMs, "1111111");
    const dst = sched.filter(s => s.key === "2026-03-29");
    assert.equal(dst.length, 1);
    near(dst[0].fraction, 1);
    assert.equal(dst[0].dayEndMs - dst[0].dayStartMs, 23 * 3600000);
    near(sched.reduce((a, s) => a + s.share, 0), 100);
});

test("no calendar day is skipped or duplicated across a DST boundary", () => {
    const win = Usage.makeWindow("weekly", "Weekly", 50, "2026-04-04T12:00:00+00:00", "", 168);
    const b = Pace.windowBounds(win);
    const keys = Pace.buildSchedule(b.startMs, b.endMs, "1111111").map(s => s.key);
    assert.equal(new Set(keys).size, keys.length, "duplicate day keys");
    assert.deepEqual(keys, [...keys].sort(), "day keys out of order");
});

console.log("");
if (failures.length > 0) {
    console.log(`${passed} passed, ${failures.length} FAILED`);
    failures.forEach(f => console.log(`\n--- ${f.name}\n${f.e && f.e.stack}`));
    process.exit(1);
}
console.log(`${passed} passed`);
