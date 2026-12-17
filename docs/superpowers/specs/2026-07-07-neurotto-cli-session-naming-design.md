# Design — "Neurotto CLI" session identity (`@tmux_lives_name` display override)

**Date:** 2026-07-07
**Status:** Parts 1–3 shipped (2026-07). **Part 4** (an app's session is not revived by a restore) designed 2026-11-30, merged to `main` at `6aeb29e`, awaiting `fisher update`.
**Repos:** tmux-lives (`functions/tmux-categorize.fish`, the popup switcher) + neurotto (`x/cli.sh` and its sibling scripts)
**Relates to:** the ShellFish tab title (feature a, shipped 2026-07-06) — the title will consume the same display name.

## Why

Live diagnosis (2026-07-07) showed the user's own work-sessions renamed to `tail` / `tail-2`, each **owned** by the categorizer (`@tmux_auto_name` matched). Cause: the neurotto CLI, run from *inside* an existing tmux session, adds a window (`neurotto_cli_window`) whose **log-tail pane** (`tail -f`) becomes the session's first non-shell command → the categorizer names the whole session `tail`. The tail process is lifecycle-independent and orphans, so the name lingers. A dedicated session (the from-shell path) is left alone by the categorizer, so the fix is to make the CLI *always* its own session — and give it a proper name.

Goal: run `cli` anywhere → one canonical session shown as **"Neurotto CLI"** (internally slugged `cli`), your work sessions never hijacked.

## Goals

- The neurotto CLI is one dedicated session, created-or-switched from both a plain shell and inside tmux; it never adds a window to (and renames) the user's work session.
- Humans see **"Neurotto CLI"** for it — in the popup switcher, the categorize overview, and the ShellFish tab title — while the machinery keeps a stable slug (`cli`) to target and reap.
- A general safety net so a pager/tailer pane can never again name a session `tail`/`less`/etc.
- No test touches the live tmux server (the project's hard isolation invariant).

## Non-goals (YAGNI)

- Not solving the orphaned-tail reaping itself (separate Track-B robustness item) — the dedicated-session model makes it irrelevant to *naming*.
- No general user-facing "rename any session" UI — `@tmux_lives_name` is an option apps/users set, not a new command.
- No change to how claude sessions are named.

## Design

### Part 1 — tmux-lives: `@tmux_lives_name` display override

The categorizer already emits a per-session `display` distinct from the tmux session `name` (`__tcz_snapshot` → `name \t category \t attached \t last_attached \t display`; the switcher shows `display`, switches by `name`). Add a highest-priority source for `display`:

- **In `__tcz_snapshot`:** if a session has option `@tmux_lives_name` set (non-empty), its `display` is that value verbatim (ahead of claude/running/general logic). Read it in the per-session pass alongside the existing pane format.
- **In `__tcz_categorize` (rename logic):** a session with `@tmux_lives_name` set is treated as **claimed** — the categorizer does **not** `rename-session` it (its tmux name/slug is left exactly as the app set it). This mirrors the existing "leave un-owned/hand-named sessions alone" guard.
- **Switcher / overview:** already render `display`, so "Neurotto CLI" appears there for free once `display` carries it; the switch target stays the slug `name`. (Confirm the switcher labels by `display` and targets by `name` — it already separates them.)
- **Feature-(a) ShellFish title:** `__tcz_session_title` uses `@tmux_lives_name` for the `<middle>` when set (instead of the dir basename) → the tab reads `[<h>] Neurotto CLI [(C)]`.

Net: `@tmux_lives_name "X"` makes a session read as **X** everywhere a human looks, with the tmux name untouched.

### Part 2 — tmux-lives: boring-command deprioritization

A general safety net (protects any app, not just neurotto): when `__tcz_snapshot` picks the `running` name from the first non-shell pane command, it skips a **boring list** `tail less watch cat more bat` (a `set -l __tcz_boring …` beside `$__tcz_shells`). A session whose only non-shell commands are boring gets no `firstcmd` → falls through to the `general` category → named by its directory basename. So a stray `tail -f` pane can never name a session `tail` again.

### Part 3 — neurotto: one dedicated "Neurotto CLI" session

`x/cli.sh` (and the scripts that target the session) change from "window-in-current-session when inside tmux" to **always one dedicated session**:

- **Slug:** the dedicated session is named **`cli`** (replacing `neurotto_cli_session` as the stable target slug). The `cli` command is unchanged.
- **Create-or-switch:** on `cli`, if session `cli` exists → attach (from shell) or `switch-client -t "=cli"` (from inside tmux); else create it (server + 2-pane window) then attach/switch. So both entry paths converge on the same session; running it from inside tmux switches you to it rather than hijacking your session.
- **Display name:** immediately set `tmux set-option -t "=cli:" @tmux_lives_name "Neurotto CLI"` (tmux 3.3a rejects `=cli` for option commands, and a bare `-t cli` can resolve to a window in the caller's session, so the claim can land on the wrong session). tmux-lives then shows "Neurotto CLI" in the switcher + tab title; neurotto keeps targeting `cli`.
- **Script updates:** the sibling scripts that reference `neurotto_cli_session` (and the malformed `:neurotto_cli_window` probe in `src/cli/index.ts`) retarget the `cli` slug via `-t "=cli"` for session commands and `-t "=cli:"` for option, window and pane commands. The internal window name (`neurotto_cli_window`, used by `kill.sh`/`resize.sh` pattern-matches) can stay as-is (it's an internal marker, not user-visible) to minimize churn.

### Part 4 — tmux-lives: a restore never revives an app's session (2026-11-30)

**Why.** tmux-resurrect saves the `cli` session and restores it after a reboot, but it cannot restore session options, so the copy loses its "Neurotto CLI" claim. `__tmux_dispose_restored` keeps it (resurrect relaunches its log `tail`, so it is not idle) and stamps it, the categorizer renames it for its project, and it shows as `neurotto [N]`. The next `cli` finds no `cli` session and makes a fresh one. The copies compound: after the 2026-11-29 reboot there were three (each window still named `neurotto_cli_window`, a `tail` on top and a bare shell below — the CLI prompt itself is never relaunched).

**Design.** A claim (`@tmux_lives_name`) marks a session an app owns and recreates; a restore cannot restart the app, so it never revives the session:

- **Save:** the fragment sets `@resurrect-hook-post-save-layout` to the categorizer verb `claims-save`. Resurrect passes the save file's path; the verb writes the names of the sessions that carry `@tmux_lives_name`, one per line, to `tmux-lives-claims` in that file's directory, replacing it on every save (an empty file when nothing is claimed). The hook option holds one command, so a user who sets their own later (e.g. in `~/.tmux-lives.conf`) silently replaces `claims-save`, and the last list then stays in force for every later restore.
- **Restore:** `__tmux_dispose_restored` reads `tmux-lives-claims` from the resurrect directory and kills each listed session that has no client, before the breadcrumb and idle checks — as it already does for a restored landing session. A missing file changes nothing.
- **Result:** one "Neurotto CLI" at a time — the 2-pane window `cli` builds (the log on top, the CLI prompt below). After a reboot there is none until `cli` runs, which creates it. No neurotto change.
- A session claimed by hand is treated the same (not revived): today only apps set the claim.
- Copies made before this ships carry no claim, so the fix cannot recognize them; they are closed once by hand (`x` on the landing page).

**Testing.** The verb against a fixture server with one claimed and one unclaimed session (the file lists exactly the claimed one; an empty file when none); the fragment carries the hook line with the categorizer path; dispose with a claims file kills the listed clientless session and keeps a listed session with a client, an unlisted live session and a breadcrumb; dispose with no claims file behaves as before.

### Part 5 — an app's state on the bar (2026-12-17)

**Why.** The Neurotto CLI painted a whole bar of its own into its session's `status-right` (a centered message, then the pane title and a clock) and `status-left`, a layout for tmux's default bar. tmux-lives draws its own bar and puts `status-right` inside the clock cap on the right, so the CLI's layout was drawn inside the cap: a stray block in the middle of the bar and `"[rocket] ./x/start.sh " 08:08 17-Dec-26` where the clock belongs.

**Design.**
- **The clock cap shows only our content.** `status-right` carries our clock and the jobs (the tick, continuum's autosave). When a session overrides it with anything else, the cap shows a copy of our content instead (`@tmux_lives_right`, written where `status-right` is installed), so the clock and the tick stay and an app cannot break the bar.
- **An app has a place for its state:** the session option `@tmux_lives_state`, styled text drawn right after the session's name in the middle (`Neurotto CLI ◆`). `#[…]` styles and `##` work in it; it is not expanded as a format, so `#{…}`, `#(…)` and `%H` in a message show as typed instead of running or turning into the hour. Unset or empty: nothing. It works for any session; the app owns the option, escapes what it did not write (`#` as `##`), and clears it. More than 30 columns are cut with `…`, so a long message cannot push the name off the bar.
- **An app may still color the bar** for an alert with `status-style` on its session or window: the bar's middle takes it, and the caps' slanted edges meet it without a seam. The name keeps the theme's text color unless the app sets `@tmux_lives_text_fg` on its session too, which it should for an alert: the theme's color is hard to read on one.
- **Neurotto's half** (its own repo): `x/cli_status.sh` sets `@tmux_lives_state` (the diamond, and the message when there is one) and, for alerts, `status-style`; it stops setting `status-left`, `status-right`, their lengths and the window formats, and unsets what an older run left. On exit, a client with no previous session goes to a landing (`tmux-categorize.fish landing-new <client>`) instead of being detached.

**Testing.** On an isolated server: the rendered bar of a session with a foreign `status-right` equals a plain session's but for the name; the state option shows after the name and nothing shows without it; with `status-style` set on the session the slants' background follows it.

## Where things live

- **tmux-lives** `functions/tmux-categorize.fish`: `@tmux_lives_name` read in `__tcz_snapshot` (display) + the rename guard in `__tcz_categorize`; `__tcz_session_title` uses it; the `$__tcz_boring` list + the deprioritization in `__tcz_snapshot`.
- **tmux-lives** popup switcher (`conf.d/tmux.fish` / the categorizer's popup): confirm it labels by `display` and targets by `name` (likely already true; adjust only if it conflates them).
- **neurotto** `x/cli.sh`: the create-or-switch flow + the `@tmux_lives_name` set; `x/kill.sh`, `x/toggle.sh`, `x/resize.sh`, `x/tmux.sh`, `src/cli/index.ts`: retarget `cli`.

## Testing & isolation (hard invariant)

- **tmux-lives** (fish, `-L` socket seam / stubs, no live-server touch): `@tmux_lives_name` set on a stub/`-L` session → `__tcz_snapshot` `display` == the value AND `__tcz_categorize` does not rename it; a session with a `tail` pane → not named `tail` (dir fallback); `__tcz_session_title` returns `[<h>] Neurotto CLI` when `@tmux_lives_name` is set. Reuse the recolor/categorize stub harness.
- **neurotto** (`x/cli.sh`): the create-or-switch logic is integration/tmux-shaped; test the branch decision against a private `-L` socket where feasible (seam like the tmux-lives pattern), else cover by the live smoke. The malformed `has-session` probe fix in `index.ts` is unit-checkable.

## Rollout

Two independent deploys: tmux-lives via the user's `fisher update`; neurotto via its normal `deploy`. Order: ship the tmux-lives mechanism first (harmless without a consumer), then neurotto. Live smoke: run `cli` from a shell and from inside tmux → both land on one session shown "Neurotto CLI" (slug `cli`), your work sessions stay put, and a lone `tail -f` elsewhere no longer names its session `tail`.

## Decisions / open questions

- **Display "Neurotto CLI" / slug `cli` / command `cli`** — decoupled (per the user): humans see the title-case name, machines target the slug.
- **Boring list** = `tail less watch cat more bat` (extendable).
- **`@tmux_lives_name` is authoritative** — it overrides category naming and suppresses the rename; it does not need to be slug-safe (it's display-only).
- Cross-repo: one spec, but the plan may split into a tmux-lives plan and a neurotto plan (each independently shippable; tmux-lives first).
