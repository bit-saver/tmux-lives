# Restore Finds a Usable Save; No Key Waits for the App's Own Work — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A dangling `last` no longer loses every session at a restart; an arrow tap takes half the time and never waits for a preview or a refresh.

**Architecture:** Task 1 changes `__tmux_restore` only. Task 2 replaces three slow spots in the drawing and key reading with fish builtins, output unchanged. Task 3 moves the timed refresh into a background process.

**Tech Stack:** fish ≥ 3.6 (`string shorten`; both machines run 4.x), tmux 3.3a.

**Specs:** `docs/superpowers/specs/2026-08-18-session-naming-design.md`, "Amendment 2026-12-20"; `docs/superpowers/specs/2026-09-26-landing-session-design.md`, "Feel (2026-12-20 …)" and its Testing bullet.

## What already exists

- `__tmux_restore` (`conf.d/tmux.fish:154`), `__tmux_resurrect_dir` (`:80`), `__tmux_saved_claude_sessions` (`:91`), `__tmux_dispose_restored` (`:99`) — the restore at first login.
- `__tcz_popup_frame` (`functions/tmux-categorize.fish`, the `while test $r -lt $rows` loop), `__tcz_popup_truncate` (`:2503`), `__tcz_popup_clip` and `__tcz_popup_preview` (`:2736`), `__tcz_popup_emit` (`:2854`) — drawing.
- `__tcz_popup_readkey`, `__tcz_tty_drain`, `__tcz_landing_confirm`, the loop in `__tcz_landing` — keys. `__tcz_thp_readchar` is the theme picker's own reader.
- `__tcz_claude_projects`, `__tcz_landing_model` and the loop's `if test $stale -eq 1` block — the refresh. `__tcz_landing_launch` — the existing pattern for a background process and `jobs -q`.
- Measuring: `/tmp/claude-1000/s/230079202046/scratchpad/keys/` — `setup.sh` (a private 16-session server), `feel.py <rev…>` (human-like taps: delay and rows moved, per checkout in that folder), `prof.py` (profile of 20 taps), `shorten.fish`.

## New names and files

- No new file in the repo.
- A helper that names the save to restore, beside `__tmux_resurrect_dir` — the choice is tested without a restore.
- The kept bytes of the key reader (one global, owner prefix as in the style guide) — a read that takes what is waiting needs a place for what it did not use.
- A categorizer verb that prints the refresh's rows — the background process needs an entry point; none prints the landing model.

## Global constraints

- ⛔ Your shell runs inside the user's LIVE tmux, and `TMUX` beats `TMUX_TMPDIR`. Never a bare `tmux`: name a socket. Never `kill-server` without one. Never touch `default`. A real `restore.sh` run uses a private server, a private `@resurrect-dir` and `TMUX_TMPDIR`, never his saves in `~/.local/share/tmux/resurrect` (read-only, copy from there if needed).
- Never deploy; never write under `~/.config/fish`; never touch `user/`. The Bash tool is zsh. No `rm` inside `bash -c '…'`. Never `find /`.
- One suite at a time, foreground, `timeout: 600000`, to a log; `grep -E '^FAIL'`. If backgrounded, wait for the notice.
- Every new assertion fails before the change, or is a guard that fails under a named mutant. Code wins over this plan; say where.
- Read the style guide `~/.claude/projects/-home-bitsaver-workspace-tmux-lives/memory/codebase-conventions.md`. Do not edit `CLAUDE.md`, specs or this plan. Commits end with `Claude-Session: https://claude.ai/code/session_01EPQG3tWAjC1u1c3w9wG9JH`.

### Task 1: The restore finds a usable save

- [ ] Tests first (`tests/test-tmux-restore.fish`), the six cases in the amendment, plus the real `restore.sh` once with a doubled save (duplicate lines in, one session each out).
- [ ] The choice: what `last` names when readable with a `pane` line, else the newest `tmux_resurrect_*.txt` that has one; point `last` at it (`ln -sf`, relative name, as resurrect does). If the real `restore.sh` mishandles doubled lines, restore from a copy with repeated lines dropped; if it copes, change nothing for that and say so.
- [ ] Restore and auto suites, both modes. Commit `fix(restore): a save pointer that leads nowhere no longer loses every session`.

### Task 2: Drawing and reading cost less

- [ ] Record the old output first: frames, previews, rows at several sizes and contents (colored, wide, zero-width, truncated), and compare byte for byte. `string shorten -m W -c '<ESC>[0m…'` puts the reset where ours is; a line cut with no color in it then gains a reset ours does not have: keep the bytes equal or show that nothing visible changes, and say which.
- [ ] `string shorten` in one call for the preview's lines and inside `__tcz_popup_truncate`; the frame joined with one builtin per row; no external `seq` on a paint; no tty-size read while a move is held.
- [ ] The key reader keeps what it read and did not use, for the landing app only (the theme picker's readers stay as they are); the drain, the prompt and the first-paint read use the same kept bytes; "is more pending" needs no second read when the last one came back short.
- [ ] README: fish 3.6 or newer.
- [ ] `feel.py` before and after. Popup, categorize, tick-calls suites, both modes. Commit `perf(landing): an arrow tap takes half the time; the preview is drawn in one go`.

### Task 3: The refresh runs beside the app

- [ ] Tests first: the Testing bullet "Feel". Then the verb, the process, the hand-over in the loop. A pending refresh is polled without painting or capturing. The idle cadence (3 s, then 15 s) and the every-10th-pass discovery stay. Nothing is left behind when the app is killed (its session closed, the popup closed, SIGHUP).
- [ ] `feel.py` again: the spec's targets. Idle CPU over 60 s before and after, at 3 s and 15 s.
- [ ] Popup, categorize, auto suites, both modes. Commit `perf(landing): the timed refresh no longer holds the keys`.

### Task 4: Fit review

- [ ] Run the `fit-review` skill on the branch with base = the commit before Task 1; fix, re-run the suites it touches, commit.
