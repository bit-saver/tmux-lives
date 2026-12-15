# Chooser Search and First-Second Guard — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A key pressed in the landing page's first second acts (after 0.3 s) instead of being dropped, and `s` searches the chooser's list as you type.

**Architecture:** Both live in the landing app's loop (`__tcz_landing`). Task 1 changes what the settle window does with a lone key: wait 0.3 s for more input, then act. Task 2 adds a search state to the same loop: the shared key reader gets a text mode, one pure matcher ranks the rows, the painter shows the text on the legend's row, and the row drawer marks the matching letters.

**Tech Stack:** fish 4.x, tmux 3.3a; tests are the repo's own `t "<desc>" <expected> "<actual>"` suites.

**Spec:** `docs/superpowers/specs/2026-09-26-landing-session-design.md` — "The first second (settle window)" and "Typed-ahead or pasted text never acts" under Keys, "Search (2026-12-15)", and the two new Testing bullets.

## What already exists

Line numbers are `functions/tmux-categorize.fish` at `a05599d` unless another file is named.

- `__tcz_landing` (`functions/tmux-categorize.fish:1936`) — the app's loop: refresh, paint, read a key, the type-ahead rule (`:2074`–`:2105`), the action switch (`:2119`). Both tasks extend it.
- `__tcz_popup_readkey` (`functions/tmux-categorize.fish:2548`) — raw byte to key token; its `mode` argument already changes what an empty read returns. Task 2 adds a second mode.
- `__tcz_tty_drain` (`functions/tmux-categorize.fish:1900`) — discards input until 0.3 s pass with none. Task 1 makes it report whether the burst ended in Return.
- `__tcz_landing_paint` (`functions/tmux-categorize.fish:1849`) — header, legend and frame through the diff painter; `__tcz_lp_note` already replaces the legend's row and is in the paint key. Task 2 follows that shape.
- `__tcz_popup_frame` (`functions/tmux-categorize.fish:2678`) and `__tcz_popup_list_memo` (`:2666`) — the list is built once and only the selected row is redrawn. Task 2 redraws the matching rows the same way.
- `__tcz_popup_list_row` (`functions/tmux-categorize.fish:2345`) — the one row drawer. Task 2 adds an argument.
- `__tcz_landing_model --all` (`functions/tmux-categorize.fish:1656`) — lists every idle project. Reused as is.
- `__tcz_thp_readchar` (`functions/tmux-categorize.fish:3401`) — the theme picker's hex-digit reader. Not reused: it reads hex digits only and an empty read means Esc, so it cannot be polled with a timeout.
- Tests: the type-ahead blocks and their helpers `__tcg_kbd_client`, `__tcg_type`, `__tcg_where`, `__tcg_room`, `__tcg_at` (`tests/test-tmux-categorize.fish:11840`–`:12070`); the switcher blocks with `__tcg_swroom` (`:10985`); the row and paint blocks of `tests/test-tmux-popup.fish`.

## New names and files

- No new file.
- `__tcz_landing_find` (function) — ranks the model's rows against the typed text. Nothing in the file searches rows; it is pure so the ranking can be tested without the app.
- `__tcz_lp_find`, `__tcz_lp_hits` (the painter's globals, like `__tcz_lp_note`) — the search text (unset: no search) and the matching row numbers. The painter's argument list is followed by the model, so state that is usually absent goes the way the notice does.
- `text` (a mode of `__tcz_popup_readkey`) — returns typed characters as `+<char>`, Backspace as `back`. Without it `j` is "down" and `q` is "cancel", so the letter is lost.

## Global constraints

- ⛔ Your shell runs inside the user's LIVE tmux, and `TMUX` beats `TMUX_TMPDIR`. Never run a bare `tmux` command: every ad-hoc call names a socket (`command tmux -L <name> -f /dev/null …`). Never `kill-server` without `-L`. Never touch the `default` socket or `neurotest*`.
- Never deploy: do not write under `~/.config/fish`, `~/.tmux.conf`, or set universals.
- The Bash tool is zsh: a non-matching glob aborts the command; use `find … -delete`. Never `find /`.
- Suites: run each as ONE foreground Bash call with `timeout: 600000`, output to a log file, then `grep -E '^FAIL' <log>` and `tail -3 <log>`. Never wrap a suite in a shell `timeout`. Never run two at once. If a call comes back "backgrounded", start nothing else until its completion notice arrives, then read the log.
- Plans here have contained defective code and assertions. Every new assertion must be shown to FAIL against the pre-change code (or be named a non-regression guard and shown to fail under a mutant). If the code disagrees with this plan, the code wins: say so in the report.
- Capture into a variable before `t`: an undefined function called inside a `t` line aborts the statement silently.
- Mutations only in a full-tree scratch copy; never `git checkout`/`stash` to undo one.
- Read `~/.claude/projects/-home-bitsaver-workspace-tmux-lives/memory/codebase-conventions.md` first: brief comments, `--description` under ~400 characters on every function, test helpers erased after their last use, American spelling.
- `?` is not a glob wildcard in fish 4. Do not edit `CLAUDE.md`.
- Commit messages end with: `Claude-Session: https://claude.ai/code/session_01EPQG3tWAjC1u1c3w9wG9JH`

---

### Task 1: An early key acts

**Files:** `functions/tmux-categorize.fish` (`__tcz_tty_drain`; `__tcz_landing`: the settle declarations at 1973–1975, the read at 2045–2073, the type-ahead rule at 2074–2105); `tests/test-tmux-categorize.fish` (the type-ahead section, 11840–12070).

- [ ] **Step 1: Tests first.** All through a real client's keyboard (`__tcg_kbd_client`, `__tcg_type`), in landing mode, t0 = the first paint (`__tcg_screen_has … '*d detach*' 80`).
  - New: a lone `d` at +0.3 s detaches the tab, polled for at most 1.5 s. Pre-change it is dropped (the tab is still on its landing).
  - New: `dd` typed 0.15 s apart in the window is one key: the tab detaches.
  - New: the line in chunks under 0.3 s apart (`c`, `d "/Us`, `ers/x"`, then `\r`, 0.15 s between them) leaves the tab on its landing.
  - New: `cd "/Users/x"` at once, then its `\r` alone 0.7 s later, leaves the tab on its landing; a second lone `\r` right after that opens the selected row (the window ended with the burst's Return).
  - New: `cd "/Users/x"\r` in one burst, then a lone `d` 0.5 s later detaches: a finished line ends the window. Pre-change it is dropped.
  - Restate: "lone keys typed in the first second (c, d, CR) are drained" and the two assertions around "the settle window ends 2 s after the first paint" describe the old rule; replace them with the new ones above, keeping any guard the old blocks carried (list those guards in the report). "a move in the settle window does not end it: a lone CR at +0.5 s is drained" becomes: Down at +0.1 s, then a lone CR at +0.5 s, opens `s2`.
  - Every other type-ahead assertion stays unchanged and green.
- [ ] **Step 2:** Run only this section against the pre-change code (a scratch tree with the suite cut to its prologue plus this section is fine; say so) and record each failure.
- [ ] **Step 3: `__tcz_tty_drain` says how the burst ended.**

```fish
function __tcz_tty_drain --description 'discard input until 0.3 s pass with none: a burst whose tail straggles in over several reads is one burst. True when its last byte was Return.'
    set -l got x; set -l last ''
    while test -n "$got"
        # VMIN 0 still returns at once while bytes flow; only the final, empty read waits.
        stty min 0 time 3 2>/dev/null
        set got ''
        dd bs=4096 count=1 2>/dev/null | od -An -v -tx1 | string join ' ' | string trim | read got
        test -n "$got"; and set last (string sub -s -2 -- "$got")
    end
    contains -- "$last" 0d 0a
end
```

  Check that its other callers (grep) ignore the status.
- [ ] **Step 4: The loop.** The window no longer needs a clock: delete `settle_t0`, its set at the first read, and the 2 s check. Declarations become:

```fish
    set -l settle 1                   # the first second: a key other than a move waits 0.3 s to show it came alone
    test $mode = switch; and set settle 0     # the switcher opens on a keypress: nothing was typed ahead
    set -l burst 0                    # 1 after typed-ahead text in the window that has not shown its Return yet
```

  In the type-ahead rule, replace the `else if test $settle -eq 1; or test "$k2" != timeout` arm:

```fish
            else
                if test $settle -eq 1; and test "$k2" = timeout
                    # Alone so far: typed-ahead text has more behind it, a person's key at most its own repeats.
                    set k2 $tok
                    while test "$k2" = "$tok"
                        stty min 0 time 3 2>/dev/null
                        set k2 (__tcz_popup_readkey timeout)
                    end
                end
                if test "$k2" != timeout
                    # The line's own Return may be the key read past, or the last byte drained.
                    set burst 1
                    __tcz_tty_drain; and set burst 0
                    test "$k2" = enter; and set burst 0
                    set settle $burst
                    set tok drained
                else if test $burst -eq 1; and test "$tok" = enter
                    set burst 0; set settle 0; set tok drained
                else
                    set settle 0
                end
            end
```

  ⚠ Work out before using it: `__tcz_tty_drain` after `k2 = enter` with more text behind it (`\r` in the middle of a paste) must not read as finished when the drain then ends in text; and `settle $burst` outside the window (settle already 0) must not reopen it. Fix the block so both hold, and test the second (a burst without Return long after the window, then a lone Enter, opens the row: today's behavior).
- [ ] **Step 5:** Update the comments the change makes false (the settle comment above the k2 read, "The clock is read only here and at the first paint"), then run the categorize suite in both modes: zero `^FAIL`, `ALL PASS`. `__tcg_ready` may keep its 1.5 s wait.
- [ ] **Step 6:** Commit: `fix(landing): a key pressed in the first second acts once 0.3 s pass with nothing behind it`.

---

### Task 2: Search

**Files:** `functions/tmux-categorize.fish` (`__tcz_popup_readkey`, new `__tcz_landing_find` beside `__tcz_landing_model`, `__tcz_popup_list_row`, `__tcz_popup_frame`, `__tcz_landing_paint`, `__tcz_landing`); `tests/test-tmux-popup.fish`; `tests/test-tmux-categorize.fish`; `README.md` (the chooser's Keys line).

- [ ] **Step 1: The matcher, tests first.** `__tcz_landing_find <text> -- <model lines>` prints nothing when nothing matches, else the number of the closest row, then the number of every matching row in list order (so the first number appears twice).

```fish
function __tcz_landing_find --argument-names text --description 'pure: __tcz_landing_find <text> -- <model lines>: the rows whose name has <text> in it, case ignored: the closest one'"'"'s number first, then every match'"'"'s in list order; nothing when none has. Closest: the name starts with it, else a word of it does, else it is anywhere; the first row among equals.'
    test -n "$text"; or return 1
    set -l re (string escape --style=regex -- "$text")
    set -l best; set -l rank 9; set -l hits; set -l i 0
    for row in $argv[3..]
        set i (math $i + 1)
        set -l f (string split -m 4 \t -- $row)
        set -l name "$f[5]"
        # A project's age is not part of its name.
        contains -- "$f[2]" $__tcz_landing_groups; and set name (string replace -r ' · [^·]*$' '' -- "$name")
        string match -qri -- "$re" "$name"; or continue
        set -a hits $i
        set -l r 3
        string match -qri -- "(^|[^[:alnum:]])$re" "$name"; and set r 2
        string match -qri -- "^$re" "$name"; and set r 1
        test $r -lt $rank; and set best $i; and set rank $r
    end
    test -n "$best"; or return 1
    printf '%s\n' $best $hits
end
```

  Assertions (popup suite, pure): each rank beats the next whatever the list order (build the fixture so the worse match comes FIRST in the list); ties go to the first row; case ignored; `.`, `*`, `[` and `+` are literal; a space in the text matches; a project row does not match on its age (`2d`); a task word in a claude row matches; no match prints nothing.
- [ ] **Step 2: The text mode of `__tcz_popup_readkey`.** Right after the empty-read check (make that check treat `text` as `timeout`):

```fish
    if test "$mode" = text
        # A search being typed: the letters themselves, not the keys they are elsewhere.
        contains -- "$b" 7f 08; and echo back; and return
        if string match -qr '^([2-6][0-9a-f]|7[0-9a-e])$' -- "$b"
            printf '+%b\n' "\x$b"
            return
        end
    end
```

  Everything else (arrows, Return, Esc) falls through to the existing code. Assertions: feed every byte 20–7e through it and compare with the character (`%`, `\`, quotes and space are the ones that break); `7f` and `08` give `back`; arrows, Return and Esc give their tokens in text mode; in `timeout` mode nothing changed (the existing assertions).
- [ ] **Step 3: The row drawer marks the match.** `__tcz_popup_list_row <listwidth> <sel> <current> <row> [find]`. Each kind of row has a base style (project name `\e[38;5;247m`, current `\e[38;5;179m`, parked `\e[2m`, plain none); mark every occurrence in the name with `string replace -ria` using the escaped text, as `\e[1;38;5;44m…\e[22;39m` (bold teal, the user's pick: glyph-test round 35, SA3) followed by the row's base style again. Only a project's name is marked, never its age. With `find` empty every row is byte-identical to today. Assertions (popup suite, exact strings): a plain, a project, a parked and a current row with a match in the middle; one under the pointer (the band runs unbroken through the mark); a match cut off by the truncation draws no mark and keeps the width; width 40 throughout; `find` empty equals the old output.
- [ ] **Step 4: Frame and painter.** `__tcz_popup_frame`: the selected row's redraw passes `$__tcz_lp_find`; after the window's top is known, every row in `$__tcz_lp_hits` whose line is inside the window (and is not the selected one) is redrawn with it. `__tcz_landing_paint`: add the search text and whether a search is open to the paint key; while `__tcz_lp_find` is set the legend's row is the badge, then the search:

```fish
    if set -q __tcz_lp_find
        set -l at no\ match
        # which match the pointer is on, of how many; nothing typed yet: no count
        …
        set legend (badge)(printf '  \e[38;5;245msearch\e[39m \e[1m%s\e[7m \e[0m  \e[38;5;245m%s\e[39m  ' "$__tcz_lp_find" "$at")(__tcz_legend_row 11 '⏎' open '↑↓' next esc cancel)
    end
```

  Use the theme roles the legend already uses (`__tcz_theme key`, `muted`) instead of literal colors where one fits. The notice keeps its precedence. Add `s search` to the key legend after `⏎ open`, in both modes; the switcher's `esc close` then needs 93 columns: update the spec's "clipped below 83 columns" ruling and any test that pins the legend. Assertions: the row with text and a count, with no match, with nothing typed; a frame with two matches marks both and no others; the paint key changes when only the text does.
- [ ] **Step 5: The loop.** State beside the others:

```fish
    set -l find 0                     # 1 while searching: letters are text, and every project is listed
    set -l back ''; set -l backdepth  # what Esc restores: the row under the pointer (target and category) and $depth
```

  - Both `__tcz_popup_readkey timeout` calls that can run during a search (the main read and the held-move drain) read in `text` mode while `find` is 1.
  - `s` (token `s`) is exempt from the type-ahead rule: no second read, so what is queued behind it stays queued. `case s` opens the search: remember the row and the depth, `find 1`, `depth --all`, `__tcz_lp_find ''`, `__tcz_lp_hits` empty, `stale 1` (without resetting `pass`: discovery is not due).
  - While `find` is 1, before the type-ahead rule and instead of it: take every `+<char>` and `back` already queued (re-arm `stty min 0 time 0` before each extra read), then, if the text changed, recompute the matches, move the pointer to the closest one if there is one, and set `hold 1` so the paint skips the preview until input is quiet. The key read past the text is handled in the same turn: up/down go to the next or previous match, wrapping (as usual when nothing is typed); Return with text but no match is dropped, otherwise the search closes and the existing Enter arm runs on the row under the pointer; Esc puts `back` and `backdepth` back; anything else is dropped.
  - After a refresh during a search, recompute the matches without moving the pointer off its row (the refresh block already keeps the pointer on its row).
  - Esc: the pointer must land on the remembered row after the model is rebuilt folded; a remembered fold row exists only in the folded model. Feed `back` into the refresh block's `keep` instead of adding a second way to place the pointer.
  - Leaving the search by any route erases `__tcz_lp_find` and `__tcz_lp_hits`; so does the app's start (the globals can outlive a test).
- [ ] **Step 6: App tests, first, through a real client's keyboard** (both modes where it matters):
  - Landing: sessions `s1`–`s5` plus `zeta`; `s` then `ze` puts the pointer on `zeta` and the legend's row shows `ze` and `1 of 1`; Return moves the client there.
  - `sze\r` typed in one burst does the same (nothing lost, Return honored).
  - A folded idle project is found by its name and the pointer is on its row; Esc puts the pointer back on the row it started on and the list is folded again (`▸ inactive (N)` on screen).
  - `↓` goes to the second match and wraps back to the first.
  - Text with no match: `no match` on screen, the pointer unmoved, Return leaves the client where it was.
  - Letters that are commands elsewhere (`d`, `n`, `x`, `q`, `j`) typed in a search are text: the tab is still attached, no new session exists, nothing was killed.
  - Switcher: Esc in a search leaves the switcher open, a second Esc closes it.
  - Landing, first second: `s` at +0.2 s opens the search at once.
  - Non-regression: `cd "/Users/x"` + Return still leaves the tab on its landing with no search open.
- [ ] **Step 7:** README Keys line: add `s` search in its place in the order; one sentence, in the line's own form.
- [ ] **Step 8:** Popup and categorize suites, both modes, one at a time: zero `^FAIL`, `ALL PASS`. Commit: `feat(landing): s searches the list as you type`.

---

### Task 3: Fit review

- [ ] Run the `fit-review` skill on the branch with base = the commit before Task 1. Fix what it finds, re-run the suites it touches, commit.

## Self-review notes (controller)

- Spec coverage: first second → Task 1; search: opening and legend → Task 2 Steps 4–5, what it looks at and closest → Step 1, marks → Steps 3–4, arrows/Enter/Backspace/Esc → Steps 5–6, queued typing → Steps 5–6.
- Names used across tasks: `__tcz_landing_find`, `__tcz_lp_find`, `__tcz_lp_hits`, tokens `+<char>` and `back`, mode `text`.
