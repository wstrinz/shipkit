# Module: Mate Event-Driven Mode (the idle/wake half)

**This is the doctrine for the Mate half of Ship's autonomous shape: an event-driven Mate
that boots, idles cheaply, and acts only on wakes.** The companion half is the
heartbeat-owning Bosun ([bosun-loop.md](bosun-loop.md)). Core `mate.md` runs
**request/response** when a human drives the Mate turn by turn; this module is what's
different when the Mate runs as a durable background agent (`ship-mate`) alongside the
Bosun.

**You enter this mode through the `ship-watch-start` skill**, not by reading this doc —
the Mate boots via `/ship-watch-start`, which re-anchors → acquires the mate-lock → arms
the wake-monitor → bootstraps the Bosun → preflights → **goes idle**. This module is the
*meaning* behind those steps.

## The core inversion

In the older model the Mate ran `/loop /ship-tick` and owned the heartbeat. **It no longer
does.** The Bosun owns the heartbeat; the Mate is **event-driven**:

- It does **NOT** run `/loop`. It does **NOT** tick on a timer. It does **NOT** wind down on
  a context gauge (there's no loop to gate, so **headroom is not a launch blocker** — an
  idle Mate is cheap).
- It **boots once** (`ship-watch-start`), then **idles**. Each wake handles one event and
  returns to idle.

## Wake sources (what wakes an idle Mate)

| Source | Mechanism | Mate's response |
|---|---|---|
| Captain drop / inbox edit | wake-monitor (`wake_monitor.py` → `classify_input.py`) | Respond + act (queue, dispatch, MCP reads; external writes only on explicit authorization) |
| Bosun delta-drop | the Bosun writes a drop → wake-monitor picks it up | Act on the finding (Bosun proposes, Mate decides + acts) |
| Crew completion | harness `<task-notification>` | Reap: review the log, run the review gate, update ticket/queue, decide next |
| Familiar command (opt-in `familiar` module) | a `familiar-*` drop the classifier lets wake you → wake-monitor | Run `familiar_drop.py validate` on it first; then execute within standing orders, push back where it is wrong, reply in `inbox/familiar/`. See [familiar/familiar.md](../familiar/familiar.md) §5 and §12 |

**The Mate schedules NOTHING — no `ScheduleWakeup`, no timer.** Even a "long fallback floor"
self-perpetuates into a Mate-side loop, which this design forbids: the wake-monitor + Bosun
drops + crew `<task-notification>`s re-invoke the session on real events without any timer.
Anything periodic is the Bosun's job. Never poll for crew; a backgrounded crew re-invokes the
Mate when it finishes. (This is the canonical statement of the no-timer invariant — other
docs point here; history in `DECISIONS.md`. Its one exception, a keepalive that only a
hook-based wake watcher needs, is below.)

### Idle retire, and the one timer you may need

Every runtime figure in this subsection was measured on Claude Code CLI 2.1.325
(2026-11-15) unless marked otherwise; re-check on your version. The background daemon
retires a session that sits idle with **nothing pending** for about 60 minutes. A pending
`ScheduleWakeup` counts as pending; a hook, even one parked waiting to wake you, does not.

- **On the wake-monitor path (this kit's default) you need no timer.** A Monitor watch
  ends after at most 30 minutes (the documented limit, checked 2026-11-12) and its re-arm is
  a turn, so the session never idles 60 minutes.
- **If you replace the Monitor with a hook-based watcher** (a `Stop` hook with
  `asyncRewake: true`, which wakes an idle session in about 2s, reaches the model through
  its stderr, and re-arms at every turn end), an idle Mate *will* be retired at 60 minutes.
  The reference ship runs that shape and allows exactly **one** Mate timer for it, a
  keepalive: at the end of every turn,
  `ScheduleWakeup(delaySeconds: 3300, prompt: "Mate keepalive: beat the lock, glance at
  inbox/drops, re-schedule the keepalive, stop.")`. Re-scheduling supersedes the pending one,
  so exactly one stays pending, about 55 minutes after the last turn. The keepalive turn
  beats the lock, glances at the drops, re-schedules and stops; it does no sweep. The
  runtime clamps `delaySeconds` to [60, 3600]. A chain of same-prompt wakeups ages out after
  7 days (read from the CLI 2.1.325 build, not observed), so a Mate that never rotates may
  lose it within a week. This kit does not ship that watcher yet: it needs a seat stamp in `mate-lock.py`, so
  a watcher wired in a global `settings.json` can tell the Mate's session from every other.

## What a wake does (the per-wake handler, not a periodic tick)

On each wake, **handle that event** and return to idle:

1. **Name the wake** — which source, what it touches.
2. **Reconcile what it touches** — not a full sweep (that's the Bosun's job); just the
   slice the event affects (the reaped ticket, the dropped finding, the steered item).
3. **Act if Autonomous-tier** — dispatch queued work if there's capacity and the work is in
   the Autonomous tier (`mate.md` → "Autonomy & Bright Lines"). Confirm-first / Never items
   → Awaiting Captain with the action stated, never acted on.
4. **Surface where the Captain reads** (your surface is in `mate.local.md`) — the
   idle-perception cost of staying silent usually outweighs the reasons to stay quiet.
5. **Return to idle** — stop and wait for the next event (no rescheduling — the Mate has no timer).

The tick *semantics* core knew (reap / reconcile / dispatch-on-capacity / curate) still
apply — but now as **what gets done on a wake**, not what runs on a timer. The periodic
sweep is the Bosun's `bosun-tick`.

## Single-instance + lock

The Mate is single-instance: `ship-watch-start` acquires the mate-lock
(`mate-lock.py`) and takes over the wake-monitor (kill any prior, re-arm exactly one
in this session). A prior bg-Mate's lock is usually STALE (an event-driven Mate doesn't beat
the heartbeat) → a plain `acquire` auto-takes-over.

Rotation (a REPLACEMENT Mate on a fresh context) is the session-lifecycle primitive:
`ship-up.sh --rotate-mate`. The **procedure** the outgoing Mate runs is the
`ship-watch-rotate` skill (detect → prep the handoff → rotate → verify the successor took
the deck) — the same core/procedure split as this doc vs `ship-watch-start`. The day/night
cadence built on it — fresh daily rotation, economy-model overnight Mate, self-escalation
license — is the [night-economy module](../night-economy/night-economy.md).

**A rotation is not complete when `--rotate-mate` returns.** It releases the outgoing lock
~8s after launching, without verifying the successor came up — so the verify phase (a FRESH
lock held by the new id, the Bosun still ticking) is part of the primitive, not optional
diligence.

## Post-compaction continuation

A long-lived bg Mate can survive an auto-compaction — it wakes into a summarized context,
not a fresh launch. Resume via `/ship-watch-start` in RESUME mode: re-anchor on the ship
FILES (not the summary), verify the wake-monitor + Bosun survived (re-arm / re-ensure if
not), do NOT open a "new watch" or re-run the full preflight. Compaction is a context event,
not a watch boundary.

The ship-mate def wires `hooks/compact-handoff.sh` on `PreCompact` (writes
`state/precompact-handoff.md`, the snapshot RESUME detection reads, and steers the summary)
and on `SessionStart` matcher `compact` (injects the re-anchor directive). It acts only when
the hook payload's `agent_type` is `ship-mate`: the kit's mate-lock holds a synthetic label,
not the Claude session id, so it can't name the firing session. Other sessions stand down,
so a global `settings.json` registration is safe, but it double-fires for the Mate; keep
the frontmatter copy only.

## Structural bright lines

Running as `ship-mate`, the autonomy bright lines are **structural**, not just disciplined:
`validate-mate-bash.sh` hard-blocks merges / mark-ready / external posts / deploys / prod
writes / push-to-main, and `validate-mate-mcp.sh` confirm-gates MCP writes (audit-logged).
A headless Mate can't get in-band confirmation, so it **surfaces** Confirm-first/Never items
(drop / queue / Awaiting-Captain); it never executes them. The hooks are a backstop for the
Mate's own over-eagerness — the `mate.md` discipline still governs.

Per-deployment exceptions are **seams, not discipline**. Your surfaces (deploy, prod-write,
chat, tracker) go in `hooks/mate-deny-local.sh` (copy `templates/mate-deny-local.sh`; it is
gitignored and never synced, runs in a subshell so it can only add denies, and fails closed
if broken). The push-to-main carve-out seam (`MATE_PUSH_MAIN_CARVEOUT` — an explicit-URL-only
exception for at most one publish repo, force-push never; ships empty) still lives in the
hook file itself, so re-apply it after a sync. Extend the live-fire test suite when you
populate either.
