# Decisions & Scars (framework)

Shipkit's design decisions and the failures that produced them. The operating docs state
each rule once, cleanly, in the file that owns it; this log carries the *why*, so
doctrine doesn't have to. It is a **framework** doc — impersonal, synced from upstream
like `README.md`. It changes when shipkit's design changes.

**Your ship's own history does NOT go here.** Dated incidents on your ship, Captain
rulings, house post-mortems, and locally-learned rules go in **`DECISIONS.local.md`**
(seed it from `DECISIONS.local.example.md`) — gitignored by default, `pull-upstream`
never touches it, and trackable under the same convention as `mate.local.md` when your
ship directory is your durable record. Rule of thumb: if the lesson would hold on a
stranger's ship, it may belong here (upstream it); if it names your repos, your dates,
or your Captain's calls, it's local.

---

## Enforcement must fail closed

**Failure:** v1 installs could write agent defs with a literal `{SHIP_DIR}` left in the
hook command. The hook path was garbage, so PreToolUse enforcement was **silently OFF**
while everything else looked healthy.

**Rule:** the installer asserts every installed hook command path resolves and runs a
placeholder-verification pass; **any FAIL exits non-zero**. An unenforced install must
never be silent or exit green.
**Lives in:** `shipkit_init.py` (assert + placeholder pass), `/shipkit-setup` verify screen.

## The Bosun return-channel rule

**Failure:** the first Bosun deployment ran its sweeps faithfully but never routed
findings anywhere the Mate would see — it read as "idle" for a full day while doing real
work. Lost work that looks like silence.

**Rule:** heartbeat every tick, always; every wake-class finding becomes a drop via
`bosun_emit.py`. A sweep that finds something and doesn't drop it is a bug, not a quiet tick.
**Lives in:** `modules/autonomous/bosun.md` (the return-channel rule).

## The Mate schedules nothing

**Finding (loop-mode v2 design):** any Mate-side timer — even a "long fallback floor"
`ScheduleWakeup` — self-perpetuates into a Mate-owned loop, recreating the model the
two-agent split exists to kill (periodic sweeps starving on the reactive hot path, pacing
coupled to context headroom). Real events already re-invoke the session: the wake-monitor
on drops/inbox edits, `<task-notification>` on crew completion.

**Rule:** the Mate is purely event-driven; anything periodic is the Bosun's.
**Lives in:** `modules/autonomous/mate-event-driven.md`.

**One exception (2026-11):** a hook-based wake watcher does not count as pending work, so
the daemon retires an idle Mate at ~60 min (measured on Claude Code CLI 2.1.325,
2026-11-15; re-check on other versions). A ship that swaps the Monitor for such a
watcher keeps exactly one Mate timer, a keepalive `ScheduleWakeup` re-armed at every turn
end that beats the lock and does nothing else. The Monitor path needs none.

## `/loop`, not `/goal`, keeps the Bosun alive

**Finding:** layering `/goal` over `/loop` breaks the heartbeat two ways: (1) setting a
goal starts a turn immediately — a wind-down-shaped goal condition makes the agent wind
down *now*; (2) the goal evaluator fires after every turn and, if unmet, starts another
turn instead of returning control — vetoing the loop's scheduled sleeps and turning the
paced heartbeat into a hot loop.

**Rule:** `/loop` and `/goal` are *alternative* session-keepers, never layered.
**Lives in:** `modules/autonomous/bosun-loop.md`.

## The `--ensure` staleness threshold must outlast the Bosun's slowest pace

**Failure:** a live ship's Bosun self-paced to an hourly cadence while
`launch-bosun.sh --ensure` kept a tighter (~45m) staleness threshold. Every morning Mate
rotation read the healthy-but-slow heartbeat as "dead Bosun" and launched a duplicate —
**two heartbeat owners**, each clobbering the other's sweep cursor, duplicate drops,
and a corrected cursor overwritten by the stale twin.

**Rule:** the staleness threshold must comfortably exceed the Bosun's slowest self-pace
(the heartbeat is only touched at tick time, so its age legitimately approaches the full
scheduled delay). The Bosun **declares** its pace — bosun-tick writes `pace_secs` into
the cursor JSON — and `--ensure`/`--check` widen the threshold to
`max(BOSUN_STALE_SECS, 2 × pace_secs)`. A fixed threshold alone silently breaks the
moment the Bosun paces slower than whoever chose the constant assumed.
**Lives in:** `modules/autonomous/scripts/launch-bosun.sh` (threshold),
`modules/autonomous/skills/bosun-tick/SKILL.md` step 6 (the declaration).

## Wake-monitor pitfalls (production failures)

**Failures:** four, all from a production loop: a zsh `nomatch` glob abort that silently
broke drops-detection while the rest of the loop looked healthy; a count-delta monitor
that self-woke on the Mate's own `mv`-to-processed; wake storms from unclassified
bookkeeping drops; self-wakes on the Mate clearing its own inbox lines.

**Rules:** enumerate-don't-glob, dedup by net-new filename, classify-before-wake,
clear-safe content keys. `wake_monitor.py` solves all four by construction.
**Lives in:** `modules/wake-monitor/wake-monitor.md` § Pitfalls.

## mate-lock `status` exits 1 when held (by design)

**Finding:** `status` is an "is the lock free?" predicate, so a healthy `STATE: held`
report exits 1. Chained unguarded under `&&` / `set -e`, a *successful* boot reads as a
failure.

**Rule:** guard it (`… status || [ $? -eq 1 ]`, as `ship-up.sh` does).
**Lives in:** `mate-lock.py` usage text, `ship-watch-start` step 3.

## Windows/Git-Bash is a supported substrate — with two traps

**Failures (first Windows bring-up):**

1. **A bare `bash` on Windows can resolve to WSL's `System32\bash.exe` stub**, which can't
   see the Windows script path — the hook command errors and enforcement **fails open,
   silently**. **Rule:** the hook interpreter is resolved at install time; POSIX keeps a
   bare `bash`, Windows requires an absolute Git-Bash path and the install fails without
   one. Hook commands render as `<interpreter> <abs-path>` so enforcement never depends on
   the exec bit or shebang resolution. **Lives in:** `shipkit_init.py`,
   `loop.config.example.json` (`_hooks`).
2. **Git-Bash has no `pkill`.** Process sweeps (the wake-monitor kill-sweep) need a
   PowerShell fallback. **Lives in:** `ship-watch-start` step 4, `ship-up.sh --rotate-mate`.

## Loop-mode v2: the two-agent split (2026-07)

**Decision:** replace the single "Mate runs `/loop`" model with a two-agent split — a
**read-only Bosun** owns the heartbeat (sole write path `bosun_emit.py`), the **Mate is
event-driven** and owns all authority. Bookkeeping stops starving on the Mate's reactive
hot path; pacing decouples from context headroom (the Bosun paces by *heat*); a read-only
librarian can't corrupt the store. Upgrades from the pre-v2 shape carry known footguns
(copied boot skills that keep launching the dead loop, lingering flat hooks that still
resolve) — the judgment for those lives in `.claude/skills/shipkit-setup/upgrade.md` and
`UPGRADING.md`, which deliberately keep their history inline.

## The enforcement envelope, made exact (2026-07)

**Finding (external review):** crew agents carry Write/Edit tools, but the only
PreToolUse hook matched Bash — so a *direct* Write/Edit call to `queue.md`,
`captain.md`, or `inbox/` never passed through any guard, while the docs said "writes
blocked by hook." Prose claimed more than the mechanism delivered.

**Decisions:** (1) a Write/Edit path guard (`core/hooks/validate-crew-write.sh`) now
blocks the indisputable shared-state boundaries for crew/pilot; ticket single-ticket
scope stays prompt-governed. (2) The docs describe the command hooks as what they are —
**fail-loud guardrails against accidental violations, not a sandbox** (an allowed
interpreter or build script can do anything the process can); the security boundary for
unattended writable agents is the sandbox + filesystem/credential scoping.
**Lives in:** `core/hooks/validate-crew-write.sh` (+ tests), `subagent-roster.md`
§ Security model.

## Available ≠ enabled: the install record (2026-07)

**Finding (external review):** a full shipkit clone carries every module's source whether
or not the operator selected it, and the installer forgot its answer the moment it exited
— so "installed" meant three different things (present in the clone / selected /
materialized), a doc-only module's selection evaporated, and peer-comms activated by
file-existence rather than by choice.

**Decision:** the installer persists the semantic install record to `state/install.json`
(schema, preset, resolved module set, install mode, source commit) after — and only after
— the enforcement gates pass. Re-runs union additively, mirroring the installer's
file-level behavior. The record is authoritative for consumers when present:
`classify_input.py` gates the peer-comms pre-filter on it (legacy file-existence only as
the pre-record fallback), the dry-run report surfaces it, and upgrades/doctor diff against
it. Per-machine and gitignored, like `loop.config.json`.
**Lives in:** `shipkit_init.py` (`write_install_manifest`), `lib/classify_input.py`
(`_peer_comms_enabled`).

## Modules are the single extension surface (2026-07)

**Decision:** the vestigial `roles/` mechanism is removed. A new capability — including a
new agent type — is a module folder with a `module.json`; modules ship agents, skills,
hooks, and scripts (see `modules/README.md` § Adding a module). One mechanism, one
manifest, one installer path. The ruby `mate-lock.rb` parity was dropped at the same time
(python3 is already a hard prerequisite; two lock implementations was one to maintain and
one to drift).

## Substrate changes are pre-flight, and the maker is never the checker (2026-08)

**Decision:** edits to the ship's own substrate — guards, hooks, **agent definitions**, role
docs, skills, scheduler units — happen in a session that is **not** carrying product work, and
they are reviewed by someone other than whoever made them.

**Why, concretely — "substrate" is not one kind of file, and the kinds have different
latencies.** Several take effect *never* until you do something else:

| What | When your edit takes effect | The trap |
|---|---|---|
| Hooks rendered into an agent def (`core/hooks/validate-*`) | **Immediately**, for any agent whose definition names that hook | You change the rules a *currently running* crew is judged by, mid-watch |
| A hook installed **by copy** outside the repo (e.g. `modules/substrate-integrity/hooks/`, whose header says the live copy belongs at `~/.claude/hooks/`) | **Never** — until you copy it again | You edit the version-controlled source, verify nothing, and the live copy is still the old one |
| **Agent definitions** (`core/agents/*.md`) | **Never** — the installer leaves an existing def untouched unless you pass `--refresh-agents` | You *tighten* crew permissions in a proper pre-flight pass and it takes effect in no session, while you believe crew are more restricted than they are |
| Role docs (`core/mate.md`, `core/crew.md`) | **Next session** — read at start | The edit is invisible in the session making it and inherited whole by the next one |
| Skills, symlink install | Not reliably in the session that edits them | Don't rely on either answer: an author's own session is not a valid test of a skill edit |
| Skills, **copy** install (`--install-mode copy`; the default on Windows) | **Never** — re-running the installer reports "already exists (a COPY, not a symlink) — left untouched" | You edit the repo skill, re-install to be safe, and the live copy is still the old one; the installer's staleness reporter only inspects skill dirs whose names begin `ship` (plus `bosun-tick`), so a `navigator` copy is never flagged |
| Scheduler units (launchd/cron) | On next load, and they run **unattended** | A bad edit fails where nobody is watching |
| Tickets, `queue.md`, notes, `DECISIONS.md` | Immediately, and harmlessly | None — these are **not** substrate; apply them mid-flight freely |

"Don't change the airplane while flying." A substrate itch discovered mid-flight is a ticket
for the next pre-flight pass, not a now-edit. Recovery, if an edit bricks a running session:
revert with `git` from a plain shell or a fresh session.

The rows that bite are the ones where the latency is **never**: the edit looks like it
landed, nothing errors, and nothing is actually in force. An edit you cannot observe is an
edit you have not tested — which is the whole reason this work wants a dedicated pass and a
second pair of eyes rather than a confident author.

**Rule:**
- **Who shapes ≠ who builds ≠ who checks.** One seat shapes the change and sets the review
  bar, another executes it in a cleared hands-on pass, and an **independent** reviewer (a
  fresh model/session that did not write it) gates it. The load-bearing safety is
  maker ≠ **checker**, and it holds regardless of which seat is the maker. See `core/mate.md`
  § Maker ≠ Checker.
- **Don't hand substrate to a crew subagent — and don't assume a guard is stopping them.**
  Core's write guard (`core/hooks/validate-crew-write.sh`) protects `queue.md`, `captain.md`,
  and `inbox/**` — **not** the hook scripts themselves, so on a core install a crew `Edit` of
  `core/hooks/validate-crew-bash.sh` lands silently. **Before relying on any protection here,
  read your own install's deny list and confirm the file you care about is in it** — each
  guard matches its own way (core's write guard on full paths anchored at the ship root; the
  `substrate-integrity` hook on hand-enumerated basenames), so "it's a guard, surely it's
  covered" is exactly the assumption that fails. Measured once on a live ship: that module's
  list covered 6 of 14 substrate files and named 7 that no longer existed. Those numbers are
  one install's, not a property of the kit — the point is that nobody had checked, not the
  specific count. This rule is doctrine you enforce, not a mechanism you inherit.
- **Not the long-lived coordination session either** — keep the heavy build out of the one
  context that is expensive to rebuild.

**Lives in:** `core/mate.md` § Maker ≠ Checker (the review bar), plus the `navigator` module
(shaping + review ownership) and
`modules/substrate-integrity/` (detection: it ships a tamper guard and a tripwire; arming
either is a manual step, see that module's doc).

## Drops propose; promotion to Ready is a live human act (2026-08)

**Decision:** a drop may file a ticket to Backlog, re-summarize a line, or re-order *within*
Backlog. It must **never** move a ticket into **Ready**. Entry into Ready happens on a live
human (or human-directed Navigator) pass, and on nothing else.

**Why:** Ready is the dispatch surface. On an install that dispatches from Ready — the
`autonomous` preset, or any loop that pops the top of the queue — the moment a ticket enters
Ready is the **last point a human sees the work** before an executor acts on it. So a Ready
promotion isn't a status edit, it's agenda-setting: it decides what the ship does next. That
is the one thing an automated writer must not be able to do on its own.

The gap this closes is unauthenticated authorship: a drop's `source:` field is free text that
any process can write. `source: nav` is not evidence that a human passed on the work, so a
Mate that trusts it has no gate at all — it just has a gate that is trivially spoofed by the
next sensor someone wires up.

**Rule:** a drop requesting Ready entry is a **recommendation**. Leave the ticket in Backlog,
surface it, and let a human promote it. This is a discipline gate today, not a structural one
— a typed non-Ready lane plus authenticated drop authorship would make it mechanical, and
until that exists the rule lives in the role docs.

**Corollary — the shovel-ready bar becomes a safety mechanism, not tidiness.** If Ready is
auto-dispatched, an under-specified Ready ticket is an unreviewed instruction to an executor.
Whoever promotes owns that: clear scope, explicit acceptance, and a cold-start fork-point.

**Lives in:** `core/mate.md` § Processing Inbox → Drops (the Mate is the only writer who could
apply such a drop), the `navigator` module (the seat that most often wants to).

## A rotation isn't done when `--rotate-mate` returns (2026-08)

**Failures (three, all from production rotations run by hand):**

1. **The handoff generator REGENERATES; it does not merge.** Run after the outgoing Mate
   filled in its judgment sections, `rotation_prep.py --write` silently replaced them with
   stubs — the one irreplaceable part of the handoff, gone.
2. **A bare `rotation_prep.py` prints and writes nothing**, which reads as success. The
   handoff file stayed stale and the `SHIP_OUTGOING_LOCK_ID` baked into it was two
   rotations dead.
3. **`ship-up.sh --rotate-mate` launches, sleeps ~8s, and releases the outgoing lock
   without checking the successor came up.** A silently-failed launch therefore leaves a
   released lock and *no Mate* — the ship looks idle rather than broken. (The release is
   `--force`, so the mirror case also exists: a successor that boots in under 8s has
   already acquired, and the force-release deletes *its* live lock.)

**Rules:** `--write` **first**, then fill — the previous version is preserved one deep at
`state/bg-mate-handoff.prev.md` as the recovery path. Verify the lock id against the live
lock (`mate-lock.py status --json` → `holder`) rather than trusting a skeleton's copy. And
**verification is part of the primitive, not diligence** — a rotation is complete when a
FRESH lock is held by the *new* id and the Bosun is still ticking, not when the script
exits 0.
**Lives in:** `modules/autonomous/skills/ship-watch-rotate` (the 4 phases),
`modules/autonomous/scripts/rotation_prep.py`, `modules/autonomous/mate-event-driven.md`
(§ Single-instance + lock).

## Count processes with an ANCHORED match; kill broadly (2026-08)

**Failure:** `pgrep -f` and a bare `ps | grep -c` match the whole command line, so a single
healthy monitor measured as **2** and then **3** — the extras being the grep process itself
and an unrelated helper whose command line merely *named* the script. Both readings nearly
triggered a duplicate-monitor incident that did not exist.

**Rule:** count with a match anchored on the interpreter at argv[0]
(`^[^ ]*python[^ ]* .*<script>\.py`), never a substring search — and calibrate before
believing a zero, since interpreter names vary (`python3` · `/usr/bin/python3` ·
`python3.12` · `python.exe`), which is why the anchor is `^[^ ]*python[^ ]*` — matched
**case-insensitively** (`grep -ciE`), because a bare `python3` on stock macOS resolves to a framework
binary rendered `…/MacOS/Python` with a capital P, and a case-sensitive anchor misses it — and not
`^python3`. **The asymmetry is
deliberate: fix the COUNTING, keep the KILL broad.** A narrow `pkill` that misses a real
orphan leaves two monitors double-acking every wake — far worse than sweeping a helper.
**Lives in:** `modules/autonomous/skills/ship-watch-rotate` (§ Phase 4),
`ship-up.sh --rotate-mate` (the broad sweep it justifies).

## Archive the queue, don't thin it; a shelving needs a findable doc (2026-11)

**Failures:** a queue read at every boot grows until the boot read is mostly Backlog and old
Done, and the Mate skims the part that matters. Thinning by hand ("keep the last ~10, drop
older") deletes the one index of what was done and why. Separately, finished designs with a
deliberate no-build decision were filed as Backlog or parked inside a ticket's history, where
nobody found them again; the research was effectively thrown away.

**Decisions:**
- **Split, don't delete.** Non-actionable sections move intact to `queue-archive.md`, which is
  not read at boot. The split is a tool, not a hand edit, and it refuses unless the non-blank
  lines of both files are the same multiset before and after, because a hand split of a
  long queue reliably loses or duplicates an entry.
- **Shelved is its own section with a three-part entry bar**: a complete answer, a named
  resurrection trigger, and a knowledge doc in the searchable lane. The third is the one that
  fails in practice, so the shelving isn't complete until the doc exists.
- **Append, don't insert.** Position is priority, so an insert re-ranks everything below it
  and any position-keyed validator reports every one as a mismatch. The move tool appends by
  default.
- **A new section must be taught to every section-keyed tool in the same change.** A status
  sync that skips unrecognised headings silently freezes every ticket under the new heading.

**Lives in:** `modules/queue-split/` (doctrine, both tools, the archive template),
`core/mate.md` § Creating Tickets (append), the crew/readonly/Bosun hooks (archive ownership).

## A read-only lane must refuse executors, not just writers (2026-11)

**Failure:** the read-only and Bosun hooks allow-listed `env` and `xargs` as "inspection" and
"text processing", so `env bash -c …` and `… | xargs sh` ran anything, and every other line
on the allow-list became advisory. The same class hid in substitution (`cat "$(cmd)"`), zsh
glob qualifiers (`ls *(e:cmd:)`), file redirects, and the write or exec flags of allow-listed
read tools (`sort -o`, `fd -x`, `rg --pre`, `git --output`, `curl -o`). Spelling-based denies
then lost to flags the shell builds after the hook reads the text (`sort $'-o'`). A review
of the first fix found four more ways past it, all about the hook and the shell parsing
differently: a bare `&` was not a separator (`true & env bash -c …`, also in the crew and
Mate hooks); a quote inside a `#` comment or a heredoc body desynced the quote tracking;
globs and brace expansion built a second operand (`uniq f{,.out}`) or a flag from a file
name (`sort *` beside `--output=x`); and curl's `-w` can write files (`%output{…}`).

**Decisions:**
- Executors leave the allow-list entirely; the read uses they served have narrower tools
  (`printenv`, `grep -r`, `rg`).
- One shared fence, verbatim in both hooks and tested for drift, denies substitution, zsh
  executors, comments, heredocs and redirects on the whole command, and the write/exec
  flags per segment. Where the hook's parser and the shell could disagree, refuse the
  syntax rather than model it. A third review found the same classes again through
  escapes (`\>&` read as a redirect, `\<<<` hiding a heredoc), empty quoted words (`''`
  vanished when quotes were stripped, so `-H ''` swallowed the next option) and tar's
  long-option abbreviations. The lesson held: any rule keyed on a neighbouring character
  must ask whether that character was escaped or quoted, and option parsers must read
  shell words, not stripped text. A fourth review added three more of the same kind: a
  newline inside quotes split a segment, a fallback split started a fragment mid-quote,
  and `\b` let `fetch-pack` pass as `fetch` and `file/../bin/x` pass as `file`. Command
  words must END where the allow-list says, and a read-only lane refuses what it cannot
  split rather than guessing.
- A tool with a write or exec flag takes only **literal** arguments: no `$`, `{` or `}`
  outside single quotes, and no unquoted glob or paren. curl and tar get positive option
  lists. Blunt, but it closes the built-argument class by construction instead of by
  enumerating spellings.
- Every Bash hook's shared splitter keeps a quoted newline inside its segment and models
  `$'…'`. On a comment, a heredoc or unbalanced quotes it gives up: the read-only hooks
  refuse, and crew and Mate fall back to a quote-blind split plus a whole-command raw
  scan. A drift test keeps that splitter identical across the four hooks.
- The autonomous Mate's own deny list gets a local seam, `mate-deny-local.sh`, run in a
  subshell so it can add denies and can never relax one, failing closed when broken.

**Lives in:** the `SHIP-RO-FENCE` block in `core/hooks/validate-readonly-bash.sh` and
`modules/autonomous/hooks/validate-bosun-bash.sh`; `validate-mate-bash.sh` (the seam).
