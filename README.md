# Agent Usage — KDE Plasma 6 Widget

A KDE Plasma 6 panel widget that shows your **AI coding agent** usage side‑by‑side: **Claude Code**, **OpenAI Codex**, and **Google Gemini CLI** — session/weekly limits, reset countdowns, and per‑model breakdown.

![Agent Usage on the KDE panel](screenshots/on-panel.png)

*The compact readout sits in your panel bar; click it for the full popup — drop it on any Plasma 6 panel. (Screenshots use mock data.)*

<details><summary>Popup close-up</summary>

![Popup detail](screenshots/agent-usage.png)

</details>

## Features

- **Daily pace loader** — splits the weekly limit across your working days and shows how much of *today's* share you have burned. See [Daily pace](#daily-pace).
- **Three agents in one widget** — Claude, Codex, Gemini, each toggle‑able.
- **Compact panel** — text / circular ring / vertical bar styles; color‑coded (green `<50%`, yellow `<80%`, red `≥80%`). Agents you aren't logged into are hidden from the panel automatically.
- **Detailed popup** — per‑agent section: plan badge, each limit window as a progress bar + reset countdown, per‑model rows (Claude Sonnet/Opus).
- **Rate‑limit self‑healing** (Claude/Codex) — honors `retry-after`, exponential backoff, token‑refresh watch.
- **Local cache** (24h) + stale dimming, configurable refresh interval, multi‑language UI.

## Supported agents & data sources

| Agent | Source | Notes |
|---|---|---|
| **Claude** | `GET api.anthropic.com/api/oauth/usage` | Official, server‑computed %. Reads `~/.claude/.credentials.json`. |
| **Codex** | `GET chatgpt.com/backend-api/wham/usage` | Official, server‑computed %. **ChatGPT‑subscription mode only** (API‑key mode has no usage endpoint). Reads `~/.codex/auth.json`. |
| **Gemini** | Local request count (default) | **Estimate**: counts today's requests in `~/.gemini` logs ÷ daily tier cap. Requires **python3**. No network, ToS‑safe. |
| **Gemini** | `retrieveUserQuota` endpoint (opt‑in) | Exact server %, **off by default**. ⚠️ Google forbids third‑party tools reusing the CLI's OAuth — **account‑suspension risk**. Enable only if you accept that. |

## Daily pace

The weekly limit tells you how much of the week you have spent, but not whether
you are *on track*. The pace loader answers that: it hands each working day an
equal share of the weekly budget and shows how much of **today's** share is gone.

With the default Mon–Fri, a 7‑day window becomes five 20pp days:

| | Mon | Tue | Wed | Thu | Fri |
|---|---|---|---|---|---|
| should end the day at | 20% | 40% | 60% | 80% | 100% |

The loader is **0–100% of today's slice**, not of the week. Monday morning it
reads 0%; after burning 15% of the weekly limit it reads 75%. Tuesday it starts
at 0% again with its ceiling at 40%.

**Falling behind grows the slice.** If Monday ended at 15% instead of 20%, then
Tuesday's slice spans 15% → 40% — 25pp rather than 20pp. Filling the bar always
means "back on schedule", never just "did an average day". A faint tick marks
where a *nominal* day's share would have ended, so you can see the difference.

The popup adds the numbers behind it: today's slice bounds, how many
percentage points you are behind the schedule (and roughly how many days that
is), and a per‑working‑day strip of what each day actually consumed. That strip
comes from locally recorded samples, so it fills in as the widget runs — days
before you installed it show as `?`.

Colours are banded by the two landmarks on the bar itself — the nominal‑day tick
and the full allocation:

| fill | colour | meaning |
|---|---|---|
| below the tick | **yellow** | not even a nominal day's worth done |
| tick → 100% | **green** | a full day done, up to back on schedule |
| above 100% | **red** | past today's whole allocation |

Rest days are grey. The bands are measured against *today's* slice, so the same
weekly percentage reads differently on Monday than on Friday. Note that a day
which *starts* on schedule has a slice exactly one nominal day long — the tick
lands on 100% and the green band narrows to that point, so such a day reads
yellow until its allocation is met and red once it is exceeded.

Configure it under **Daily pace** in the widget settings — turn it off, hide it
from the panel while keeping it in the popup, or pick which days count as
working days (any subset; the share per day adjusts). Providers whose longest
window is under 48h (Gemini's daily quota) have no pace bar, since splitting a
day across days means nothing.

## Multiple Claude accounts (ccswitch)

With [ccswitch](https://github.com/matejsmisek/ccswitch) installed (`ccswitch ls --json`
and `ccswitch token` are required), the widget shows one Claude column per saved
account, side by side in the popup. Tokens come from `ccswitch token <name>`, so
standby accounts are refreshed by ccswitch alone and the widget never touches a
refresh token.

The panel shows only one account: the one switched in on the SSH host configured
under **Claude accounts** (default `clauder`, checked every minute over a shared
ControlMaster connection). If the host can't be reached, it falls back to the last
known account, then to the account live on this machine. Account names must match
on both machines. Leave the host empty to follow this machine only. Without
ccswitch the widget reads `~/.claude/.credentials.json` as before.

## Requirements

- **KDE Plasma 6.0+**
- The agent CLI(s) you want to track, **installed and logged in** (`claude` / `codex` / `gemini`).
- **python3** — only for Gemini local request‑counting. Claude and Codex are pure QML, zero dependencies.

## Installation

### From the KDE Store (easiest)

Available on the KDE Store: **[Agent Usage](https://store.kde.org/p/2365328/)**.

Right‑click your panel → **Add Widgets…** → **Get New Widgets…** → **Download New Plasma Widgets…** → search **Agent Usage** → Install.

### From source

```bash
git clone https://github.com/matejsmisek/plasma-agent-usage.git
cd plasma-agent-usage
./install.sh              # installs/updates the widget in place
```

Or manually:

```bash
./build.sh               # produces plasma-agent-usage.plasmoid
kpackagetool6 -t Plasma/Applet -i plasma-agent-usage.plasmoid
```

Then right‑click your panel → **Add Widgets…** → search **Agent Usage**.

Uninstall: `kpackagetool6 -t Plasma/Applet -r org.kde.plasma.agentusage`

## Configuration

Right‑click the widget → **Configure…**:

- **Agents** — enable/disable Claude, Codex, Gemini independently.
- **Refresh interval** — default 5 min (lower values may trigger rate limiting).
- **Panel** — layout (horizontal/vertical), style (text/circular/bar), show icons.
- **Daily pace** — enable/disable the loader, hide it from the panel, and choose your working days. See [Daily pace](#daily-pace).
- **Gemini endpoint (opt‑in)** — switches Gemini from local estimate to the official `retrieveUserQuota` endpoint. Carries an explicit account‑suspension warning; leave off unless you understand the risk.

## How it works

Each agent is a small **adapter** (`contents/ui/adapters/*.js`) that produces a normalized `UsageModel`; a generic `ProviderController.qml` runs the fetch (HTTP for Claude/Codex, a python3 helper for Gemini local counting) and the UI renders every enabled agent the same way. Adding an agent is just another adapter.

The daily pace lives in `contents/ui/lib/pace.js` — pure functions over the
normalized windows, so it works for any adapter that reports a window span
(`spanHours`). It keeps a small per‑day history (opening/closing weekly
percentage per calendar day) inside the existing cache file, which is what makes
the catch‑up slice and the per‑day strip possible. Day boundaries are **local
calendar days**, and partial or DST‑length days are weighted by how much of them
falls inside the window.

> **Plasmoid JS note:** the `.js` files use QML‑native modules (`.pragma library` / `.import`), **not** ES modules — required by the QML engine. Unit tests load them via a small shim (`tests/_qmljs.mjs`); run `node tests/*.mjs`.

## Credits & License

- Fork of **[plasma-agent-usage](https://github.com/cygmris/plasma-agent-usage)** by **Chris**, which is based on **[plasma-claude-usage](https://github.com/izll/plasma-claude-usage)** by **izll**.
- Built with **[Claude](https://claude.ai)** (Anthropic).
- Authors: **Chris**, **Matej Smisek** (daily pace)
- License: **GPL‑3.0‑or‑later** (see [`LICENSE`](LICENSE)).
