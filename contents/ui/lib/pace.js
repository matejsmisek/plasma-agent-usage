.pragma library
.import "usage.js" as Usage
/*
    SPDX-FileCopyrightText: 2026 Chris, 2026 Matej Smisek
    SPDX-License-Identifier: GPL-3.0-or-later

    Daily pace layer — attributes a long usage window (e.g. Claude's 7-day
    limit) to the calendar days inside it, so the panel can show "how much of
    TODAY's slice have I burned" instead of only a week-cumulative number.

    Model (catch-up):
      * The window is split into local calendar days. Each configured working
        day gets an equal share of the 100% weekly budget, weighted by how much
        of that calendar day actually falls inside the window (so partial first/
        last days and DST-length days behave sensibly). Mon-Fri inside a
        Sat-noon..Sat-noon window => 5 full days => 20pp each.
      * `target` is the cumulative budget a day is expected to END on
        (Mon 20, Tue 40, ... Fri 100). `prevTarget` is what is already owed when
        the day STARTS.
      * Today's bar spans [floor .. ceiling] where ceiling = today's `target`
        and floor = the week-percentage observed when today began (kept in the
        history store). Falling behind therefore GROWS the span: filling the bar
        to 100% always means "back on schedule", never "did a nominal day".
      * `nominalMark` is where a nominal day's share (20pp) lands inside that
        span, so the UI can draw a "a normal day's work ends here" tick.

    Pure JS: no QML/Qt dependency beyond the semantic color names borrowed from
    usage.js. Loaded from QML via `import "lib/pace.js" as Pace`, and from the
    Node unit tests through tests/_qmljs.mjs.
*/

// A window shorter than this is already day-sized (or smaller); attributing it
// to days is meaningless, so it is never picked as the pace window.
var MIN_SPAN_HOURS = 48;

// Working days as a 7-char mask indexed by JS Date.getDay() (0 = Sunday).
// Default: Mon-Fri.
var DEFAULT_WORK_DAYS = "0111110";

// Percentage-point slack before we call a deficit/overshoot real, so float
// noise and server rounding don't flip the status back and forth.
var EPS_PP = 0.5;

// The same idea in bar-fill percent, for the color bands.
var EPS_BAR = 0.5;

var WEEKDAY_KEYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

// "0111110" -> [false, true, true, true, true, true, false]
function parseWorkDays(mask) {
    var s = (typeof mask === "string" && mask.length === 7) ? mask : DEFAULT_WORK_DAYS;
    var out = [];
    for (var i = 0; i < 7; i++) out.push(s.charAt(i) === "1");
    return out;
}

function workDaysMask(flags) {
    var s = "";
    for (var i = 0; i < 7; i++) s += (flags && flags[i]) ? "1" : "0";
    return s;
}

function weekdayKey(dow) {
    return WEEKDAY_KEYS[((dow % 7) + 7) % 7];
}

function _pad2(n) { return (n < 10 ? "0" : "") + n; }

// Local-calendar day identity. Deliberately local (not UTC): the user thinks in
// their own Monday, not the API's UTC day.
function dayKey(ms) {
    var d = new Date(ms);
    return d.getFullYear() + "-" + _pad2(d.getMonth() + 1) + "-" + _pad2(d.getDate());
}

function startOfLocalDay(ms) {
    var d = new Date(ms);
    return new Date(d.getFullYear(), d.getMonth(), d.getDate(), 0, 0, 0, 0).getTime();
}

// +1 day via the local calendar, so month ends and DST shifts are handled by
// Date itself rather than by adding 86400000.
function startOfNextLocalDay(ms) {
    var d = new Date(ms);
    return new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1, 0, 0, 0, 0).getTime();
}

// The API re-derives `resets_at` per request, so its sub-second part drifts
// between responses. Round to the minute to get a key that is stable for the
// whole window (otherwise the history would reset on every refresh).
function windowKeyFor(win) {
    if (!win || !win.resetAt) return "";
    var end = new Date(win.resetAt).getTime();
    if (isNaN(end)) return "";
    return (win.key || "window") + "@" + Math.round(end / 60000);
}

// Pick the window to attribute: the longest one that is at least
// minSpanHours long. Returns null when the provider has no such window
// (e.g. Gemini's daily-only quota), which disables the feature for it.
function pickWindow(windows, minSpanHours) {
    var min = (typeof minSpanHours === "number") ? minSpanHours : MIN_SPAN_HOURS;
    if (!windows || !windows.length) return null;
    var best = null;
    for (var i = 0; i < windows.length; i++) {
        var w = windows[i];
        if (!w || !w.resetAt) continue;
        var span = Number(w.spanHours);
        if (isNaN(span) || span < min) continue;
        if (!best || span > Number(best.spanHours)) best = w;
    }
    return best;
}

function windowBounds(win) {
    if (!win || !win.resetAt) return null;
    var end = new Date(win.resetAt).getTime();
    if (isNaN(end)) return null;
    var span = Number(win.spanHours);
    if (isNaN(span) || span <= 0) return null;
    return { startMs: end - span * 3600000, endMs: end };
}

// Split [startMs, endMs) into local calendar-day slots and hand each working
// day an equal share of 100%, weighted by the fraction of that day inside the
// window. Non-working days get share 0 (their target equals the previous day's).
function buildSchedule(startMs, endMs, workDays) {
    var wd = Array.isArray(workDays) ? workDays : parseWorkDays(workDays);
    var slots = [];
    if (!(endMs > startMs)) return slots;

    var cursor = startOfLocalDay(startMs);
    var totalWeight = 0;
    // A window is days long, never months; the cap just stops a pathological
    // resetAt from spinning here forever.
    var guard = 0;
    while (cursor < endMs && guard++ < 40) {
        var next = startOfNextLocalDay(cursor);
        var dayMs = next - cursor;
        var fromMs = Math.max(cursor, startMs);
        var toMs = Math.min(next, endMs);
        var fraction = dayMs > 0 ? Math.max(0, toMs - fromMs) / dayMs : 0;
        var dow = new Date(cursor).getDay();
        var isWorkDay = wd[dow] === true;
        var weight = isWorkDay ? fraction : 0;
        totalWeight += weight;
        slots.push({
            key: dayKey(cursor),
            dow: dow,
            dayStartMs: cursor,
            dayEndMs: next,
            fromMs: fromMs,
            toMs: toMs,
            fraction: fraction,
            isWorkDay: isWorkDay,
            weight: weight,
            share: 0,
            prevTarget: 0,
            target: 0
        });
        cursor = next;
    }

    var run = 0;
    for (var i = 0; i < slots.length; i++) {
        slots[i].prevTarget = run;
        slots[i].share = totalWeight > 0 ? (100 * slots[i].weight / totalWeight) : 0;
        run += slots[i].share;
        slots[i].target = run;
    }
    // Absorb float drift so the last day's target is exactly 100.
    if (slots.length > 0) slots[slots.length - 1].target = totalWeight > 0 ? 100 : 0;
    return slots;
}

function slotIndexAt(schedule, nowMs) {
    if (!schedule) return -1;
    for (var i = 0; i < schedule.length; i++) {
        if (nowMs >= schedule[i].dayStartMs && nowMs < schedule[i].dayEndMs) return i;
    }
    return -1;
}

// ---------------- history store ----------------
// Shape: { windowKey, days: { "YYYY-MM-DD": { open, close } }, last: { day, ms, percent } }
// `open` is the week-percentage when that day began, `close` the last value
// seen during it — so close-open is what the day actually consumed.

function emptyHistory(windowKey) {
    return { windowKey: windowKey || "", days: {}, last: null };
}

function _cloneHistory(h) {
    var days = {};
    if (h && h.days) {
        for (var k in h.days) {
            if (!h.days.hasOwnProperty(k)) continue;
            days[k] = { open: Number(h.days[k].open), close: Number(h.days[k].close) };
        }
    }
    return {
        windowKey: h ? h.windowKey : "",
        days: days,
        last: (h && h.last) ? { day: h.last.day, ms: h.last.ms, percent: Number(h.last.percent) } : null
    };
}

// Fold one observation into the history. Returns a NEW object (never mutates
// the input) so QML property assignment sees a change.
//
// Day rollover uses the LAST value seen yesterday as today's opening value,
// which is far more accurate than the first value seen today (the widget may
// only wake up mid-morning).
function updateHistory(history, windowKey, percent, nowMs) {
    var h = (history && typeof history === "object" && history.windowKey === windowKey)
        ? _cloneHistory(history)
        : emptyHistory(windowKey);

    var today = dayKey(nowMs);
    var p = Number(percent);
    if (isNaN(p) || p < 0) p = 0;

    if (h.last && h.last.day !== today) {
        // Seal yesterday at its last observed value, and open today there.
        if (h.days[h.last.day]) h.days[h.last.day].close = h.last.percent;
        if (!h.days[today]) h.days[today] = { open: h.last.percent, close: p };
    }
    if (!h.days[today]) h.days[today] = { open: p, close: p };
    h.days[today].close = p;
    // A window reset (or a server correction) can move the number down; keep
    // `open` a floor so the day's usage never goes negative.
    if (p < h.days[today].open) h.days[today].open = p;

    h.windowKey = windowKey;
    h.last = { day: today, ms: nowMs, percent: p };
    return h;
}

// Material content of a history store, as a comparable string.
//
// `last.ms` is deliberately excluded: it moves on every sample and is never
// read back anywhere, so comparing whole objects reported a change once a
// minute and made the caller rewrite the cache file (spawning a shell through
// the executable DataSource) when nothing had actually changed.
function historyDigest(h) {
    if (!h) return "";
    var days = (h && h.days) ? h.days : {};
    var keys = [];
    for (var k in days) { if (days.hasOwnProperty(k)) keys.push(k); }
    keys.sort();
    var parts = [];
    for (var i = 0; i < keys.length; i++) {
        var rec = days[keys[i]] || {};
        parts.push(keys[i] + ":" + Number(rec.open) + "/" + Number(rec.close));
    }
    var last = h.last ? (h.last.day + ":" + Number(h.last.percent)) : "";
    return (h.windowKey || "") + "|" + parts.join(",") + "|" + last;
}

// Percentage points consumed on `key`, or null when that day was never observed.
function dayUsed(history, key) {
    if (!history || !history.days || !history.days[key]) return null;
    var rec = history.days[key];
    var used = Number(rec.close) - Number(rec.open);
    if (isNaN(used)) return null;
    return used < 0 ? 0 : used;
}

// ---------------- main computation ----------------

// compute({ windows, workDays, history, nowMs, minSpanHours })
//   -> pace object, or null when the provider has no attributable window.
function compute(opts) {
    if (!opts) return null;
    var now = (typeof opts.nowMs === "number") ? opts.nowMs : Date.now();

    var win = pickWindow(opts.windows, opts.minSpanHours);
    if (!win) return null;
    var bounds = windowBounds(win);
    if (!bounds) return null;

    var schedule = buildSchedule(bounds.startMs, bounds.endMs, opts.workDays);
    if (schedule.length === 0) return null;
    var index = slotIndexAt(schedule, now);
    if (index < 0) return null;

    var slot = schedule[index];
    var percent = Usage.clampPercent(win.percent);
    var history = opts.history || null;

    var stored = (history && history.days && history.days[slot.key])
        ? Number(history.days[slot.key].open) : NaN;
    var hasHistory = !isNaN(stored);
    // Without a stored opening value, fall back to the scheduled floor when on
    // schedule, or to the current value when behind (so the bar starts at 0
    // today rather than showing a meaningless negative fill).
    var floor = hasHistory ? stored : Math.min(percent, slot.prevTarget);
    if (floor > percent) floor = percent;

    var ceiling = slot.target;
    var span = ceiling - floor;

    var dayPercent;
    if (!slot.isWorkDay) {
        // No budget is allocated to a rest day; the bar has nothing to fill.
        dayPercent = 0;
    } else if (span > 0.0001) {
        dayPercent = ((percent - floor) / span) * 100;
    } else {
        dayPercent = (percent >= ceiling) ? 100 : 0;
    }
    if (dayPercent < 0) dayPercent = 0;

    // Where a nominal day's share lands inside the (possibly larger) catch-up
    // span. 100 when the span is nominal or smaller.
    var nominalMark = (slot.isWorkDay && span > 0.0001)
        ? Math.min(100, (slot.share / span) * 100)
        : 100;

    var workSlots = 0;
    var workShare = 0;
    for (var i = 0; i < schedule.length; i++) {
        if (schedule[i].isWorkDay && schedule[i].share > 0) {
            workSlots++;
            workShare += schedule[i].share;
        }
    }
    var avgSharePp = workSlots > 0 ? (workShare / workSlots) : 0;

    // Owed = what the schedule says should already be spent when today starts.
    // Measuring the deficit against that (not against today's ceiling) is the
    // honest "how far behind am I" number: today's share isn't due yet.
    var owedPp = slot.prevTarget;
    var deficitPp = owedPp - percent;

    var status;
    if (percent > ceiling + EPS_PP) status = "ahead";
    else if (deficitPp > EPS_PP) status = "behind";
    else status = "onTrack";

    var strip = [];
    for (var j = 0; j < schedule.length; j++) {
        var s = schedule[j];
        if (!s.isWorkDay || s.share <= 0) continue;
        var used = dayUsed(history, s.key);
        strip.push({
            key: s.key,
            dow: s.dow,
            weekday: weekdayKey(s.dow),
            share: s.share,
            prevTarget: s.prevTarget,
            target: s.target,
            usedPp: used,
            fill: (used !== null && s.share > 0) ? Math.min(100, (used / s.share) * 100) : null,
            isToday: s.key === slot.key,
            isPast: s.dayEndMs <= now,
            isFuture: s.dayStartMs > now
        });
    }

    return {
        windowKey: windowKeyFor(win),
        windowLabel: win.label || "",
        windowResetAt: win.resetAt || null,
        windowStartMs: bounds.startMs,
        windowEndMs: bounds.endMs,
        weeklyPercent: percent,

        dayIndex: index,
        dayKey: slot.key,
        dow: slot.dow,
        weekday: weekdayKey(slot.dow),
        isWorkDay: slot.isWorkDay,

        floor: floor,
        ceiling: ceiling,
        // Uncapped (can exceed 100 when ahead) and capped-for-drawing variants.
        dayPercent: dayPercent,
        dayFill: Math.min(dayPercent, 100),
        nominalMark: nominalMark,

        sharePp: slot.share,
        avgSharePp: avgSharePp,
        // What today still needs to get back on schedule.
        needPp: Math.max(0, ceiling - percent),
        usedTodayPp: hasHistory ? Math.max(0, percent - stored) : null,

        owedPp: owedPp,
        deficitPp: deficitPp,
        daysBehind: avgSharePp > 0 ? (deficitPp / avgSharePp) : 0,

        status: status,
        hasHistory: hasHistory,
        workDayCount: workSlots,
        strip: strip
    };
}

// Semantic color name for the pace bar (resolved to a Kirigami theme color by
// the QML components). Banded by the two landmarks already drawn on the bar:
//
//   fill < nominalMark            -> warn    (not even a nominal day done)
//   nominalMark <= fill <= 100    -> ok      (a full day done, up to on schedule)
//   fill > 100                    -> danger  (past today's whole allocation)
//
// NOTE the bands are measured against today's slice, not against the week, so
// the same weekly percentage reads differently on Monday than on Friday.
//
// When the day STARTS on schedule the slice is exactly one nominal day, so
// nominalMark lands on 100 and the middle band collapses to a point: such a day
// reads warn until its allocation is met and danger once it is exceeded.
function paceColor(pace) {
    if (!pace) return Usage.COLOR.muted;
    // A rest day has no allocation, so there is nothing to judge it against.
    if (!pace.isWorkDay) return Usage.COLOR.muted;

    var mark = (typeof pace.nominalMark === "number") ? pace.nominalMark : 100;
    // Tolerance so float noise at the boundary cannot flicker the color.
    if (pace.dayPercent > 100 + EPS_BAR) return Usage.COLOR.danger;
    if (pace.dayPercent >= mark - EPS_BAR) return Usage.COLOR.ok;
    return Usage.COLOR.warn;
}
