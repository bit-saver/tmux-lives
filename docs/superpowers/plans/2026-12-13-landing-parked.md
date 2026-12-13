# Chooser v4.1: Parked Sessions — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A live session that sits in a discovered Claude project with no Claude running is listed in the chooser's claude section (category `parked`, drawn faint) and takes its project off the idle rows.

**Architecture:** The landing model (`__tcz_landing_model`) decides it, from the active-pane path the snapshot already memoizes (no new tmux call). One new pure helper, `__tcz_landing_projects_at`, states "which discovered projects is this folder in" once; the model uses it both to park a session and to mark projects busy (replacing the inline busy rule). The row drawer gets one text branch; the box test in the list builder switches to the existing idle-category list; the app's pointer follows a live session by name when its category changes.

**Tech Stack:** fish 4.x, tmux 3.3a; tests are the repo's own `t "<desc>" <expected> "<actual>"` suites.

**Spec:** `docs/superpowers/specs/2026-09-26-landing-session-design.md` — "Parked sessions (v4.1)" in "The landing app", the faint-row bullet under Drawing, "Rulings for v4.1", and the "Parked sessions (v4.1)" bullet under Testing.

## What already exists

- `__tcz_landing_model` (`functions/tmux-categorize.fish:1645`) — builds the chooser's rows; chooses the section at `:1688` and computes the busy projects at `:1697`–`:1723`. This change extends it.
- `__tcz_claude_project_of` (`functions/tmux-categorize.fish:98`) — pure: a folder to its project folder. Reused as is.
- `__tcz_tmux_activepath` (`functions/tmux-categorize.fish:333`) — a session's active-pane cwd from the per-pass memo the snapshot fills. Reused as is.
- `__tcz_claude_cwds` (`functions/tmux-categorize.fish:1619`) — the cwd of every pane running claude. Reused as is.
- `__tcz_landing_idle_categories` (`functions/tmux-categorize.fish:22`) — the categories that are no live session. Reused in the list builder and the follow block.
- `__tcz_popup_list_row` (`functions/tmux-categorize.fish:2323`) and `__tcz_popup_list_lines` (`:2381`) — the row drawer and the list builder. Each gets a small edit.
- The pointer-follow block in `__tcz_landing` (`functions/tmux-categorize.fish:1979`–`:1992`), whose by-name loop for the switcher's current session is generalized.
- Tests: `t`, `fresh_server`, `cleanup`, `__tcg_conv`, `__tcg_ready`, `__tcg_screen_has`, `__tcg_client_on`, `__tcg_display` (`tests/test-tmux-categorize.fish:77`, `:108`, `:85`, `:127`, `:10405`, `:10375`, `:10382`, `:10533`); `t`, `vis`, `$FX` (`tests/test-tmux-popup.fish:25`, `:35`, `:92`).

## New names and files

- No new file.
- `__tcz_landing_projects_at` (function) — the rule "a folder is in a project" exists today only inline in the model's idle loop, phrased from the project's side (is any claude cwd in this project?). Parking a session needs the same rule from the folder's side; one helper serves both and the inline copy is deleted, so the rule stays spelled once.
- `parked` (a row category) — the category carries a row's layout and color in this code (`general`, `claude`, a group, a fold row). A session in a Claude project with no claude running is a new kind of row: claude section, no box, faint. The mark field is the client marker and `last` is a date, so neither can carry it.

## Global constraints

- ⛔ Your shell runs inside the user's LIVE tmux, and `TMUX` beats `TMUX_TMPDIR`. Never run a bare `tmux` command: every ad-hoc call names a socket (`command tmux -L <name> -f /dev/null …`). Never `kill-server` without `-L`. Never touch the `default` socket or `neurotest*`.
- Never deploy: do not write under `~/.config/fish`, `~/.tmux.conf`, or set universals.
- The Bash tool is zsh: a non-matching glob aborts the command; use `find … -delete`. Never `find /`.
- Suites: `fish tests/test-tmux-popup.fish` (seconds) and `fish tests/test-tmux-categorize.fish` (~6 min). Run each as ONE foreground Bash call with `timeout: 600000`, output to a log file, then `grep -E '^FAIL' <log>` and `tail -3 <log>`. Never wrap a suite in a shell `timeout`. Never run two suites at once. If a call comes back "backgrounded", do not wait on it: start nothing else until its completion notice arrives, then read the log.
- Briefs in this repo have contained defective assertions before. Every new assertion must be shown to FAIL against the pre-change code (say how you proved it). If the code disagrees with this plan, the code wins: say so in your report.
- Capture into a variable before `t` (`set -l x (…)` then `t … "$x"`): an undefined function called directly inside a `t` line aborts the statement silently.
- Read `~/.claude/projects/-home-bitsaver-workspace-tmux-lives/memory/codebase-conventions.md` before editing: brief comments, `--description` on every function, no new files, erase test helpers (`functions -e`) after their last use.
- Do not edit `CLAUDE.md` (the controller does). Do not change the pointer glyph `▐` (a later change).

## Files

- Modify: `functions/tmux-categorize.fish` — new helper beside `__tcz_claude_project_of` (~line 117); `__tcz_landing_model` (~1645–1731); the follow block in `__tcz_landing` (~1979–1992); `__tcz_popup_list_row` (~2323, 2357–2368); `__tcz_popup_list_lines` (~2389–2392).
- Modify: `tests/test-tmux-popup.fish` — drawer and list assertions, beside the "v4 list" block (~line 92–200).
- Modify: `tests/test-tmux-categorize.fish` — helper and model block after the "model v4" block (ends ~line 10372); one app e2e after the kill-neighbor block (starts ~line 10862).
- Modify: `README.md` — one sentence where the chooser's claude section is described.

---

### Task 1: Parked sessions

- [ ] **Step 1: Failing drawer and list tests** (`tests/test-tmux-popup.fish`, after the "v4 list" assertions that use `$FX`/`$L`, before their helpers are erased)

```fish
# v4.1: a parked row (a session in a Claude project with no claude running) is a claude-section row, faint, in no box.
set -l pkrow (printf 'pk\tparked\t0\t0\ttmux-lives')
set -l pkgot (__tcz_popup_list_row 40 0 '' "$pkrow")
set -l pkwant (printf '\e[38;5;208m│\e[39m \e[2mtmux-lives\e[22m%s \e[0m\e[38;5;208m│\e[0m ' (string repeat -n 25 ' '))
t "v4.1 row: a parked row is faint between the orange rails" "$pkwant" "$pkgot"
set -l pkcur (__tcz_popup_list_row 40 0 pk "$pkrow")
t "v4.1 row: a parked row that is the current session is yellow, not faint" "1 0" "$(string match -q -- '*\e[38;5;179mtmux-lives*' "$pkcur"; and echo 1; or echo 0) $(string match -q -- '*\e[2mtmux-lives*' "$pkcur"; and echo 1; or echo 0)"
# Lines: [1] general rule [2] g1 [3] claude rule [4] cp [5] pk [6] inactive box [7] ▸ inactive (2)
set -l pkl (printf '%s\n' (printf 'g1\tgeneral\t0\t0\tg1') (printf 'cp\tclaude\t0\t0\tcp · task') "$pkrow" (printf 'inactive\tinactive\t0\tother 2\t▸ inactive (2)') | __tcz_popup_list_lines 40 -1 '')
set -l pkvis
for l in $pkl; set -a pkvis (vis "$l"); end
t "v4.1 list: a parked row opens no box and never shows its category" "7 0" "$(count $pkl) $(string match -- '*parked*' $pkvis | count)"
t "v4.1 list: the parked row sits under the claude row, above the inactive box" "5|2 4 5 7" "$(contains -i -- "$pkgot" $pkl)|$__tcz_pl_line"
```

Note on `$pkwant`: list width 40 gives 35 text columns; `tmux-lives` is 10, so 25 pad spaces. A command substitution drops the row's trailing newline, nothing else. If `string match` treats `\e` in the two glob patterns literally, build the patterns with `printf` first.

- [ ] **Step 2: Run the popup suite, expect exactly these four to FAIL**

Run: `fish tests/test-tmux-popup.fish > <scratch>/popup.log 2>&1`, then `grep -E '^FAIL' <scratch>/popup.log`.
Expected: 4 `FAIL` lines, all `v4.1`. (Pre-change, the row is plain text, and the list draws a ` parked ` box rule: 8 lines.) The second assertion must fail on its `0` half or its `1` half for a stated reason; if it passes pre-change, it is vacuous: say so and strengthen it.

- [ ] **Step 3: The drawer and the list builder**

In `__tcz_popup_list_row`, extend the text branch (after the `iscur` arm) and its comment:

```fish
    # Idle projects are muted (the name, then its age), the inactive and older rows gray, the current session yellow, a parked one faint.
    …
    else if test $iscur -eq 1
        set text (printf '\e[38;5;179m%s\e[39m' "$shown")
    else if test "$cat" = parked
        set text (printf '\e[2m%s\e[22m' "$shown")
    end
```

Add to its `--description`, after "gray for the inactive and older rows": ` A parked row (a session in a Claude project, no claude running) is faint.`

In `__tcz_popup_list_lines`, a box belongs to an idle category only (today the two live categories are spelled out):

```fish
        # Sections: general, else claude. Boxes: an idle project's group, and the inactive or older row's own.
        set -l rsect claude; set -l rbox ''
        test "$f[2]" = general; and set rsect general
        contains -- "$f[2]" $__tcz_landing_idle_categories; and set rbox $f[2]
```

- [ ] **Step 4: Popup suite green** — `grep -E '^FAIL'` prints nothing; the last line is `ALL PASS`.

- [ ] **Step 5: Failing helper and model tests** (`tests/test-tmux-categorize.fish`, a new block right after the "model v4" block's `cleanup`)

```fish
# v4.1 parked sessions: a live session with no claude whose active pane is in a discovered project goes to the
# claude section as `parked`, after the claude rows, and its project leaves the idle rows and both counts.
# Folders: repo (a repo; pkr sits in its sub/), plain (no repo; pkp sits two levels below), busy (pkc runs claude),
# old (30 days; pko sits in it), idle and dusty (no session; dusty is 30 days old), stranger (a repo nobody discovered).
fresh_server
set -l pk /tmp/tcz-pk-$fish_pid
rm -rf $pk
mkdir -p $pk/repo/.git $pk/repo/sub $pk/repo/nested/.git $pk/plain/deep/er $pk/plain/api/.git $pk/plain/api/src \
    $pk/busy/.git $pk/old/.git $pk/idle/.git $pk/dusty/.git $pk/stranger/.git
set -l pka (__tcz_landing_projects_at $pk/repo/sub $pk/repo $pk/plain)
t "projects_at: a subfolder of a discovered repo -> the repo" "$pk/repo" "$pka"
set -l pkb (__tcz_landing_projects_at $pk/plain/deep/er $pk/repo $pk/plain)
t "projects_at: anywhere below a discovered project that is no repo -> that project" "$pk/plain" "$pkb"
set -l pkn (__tcz_landing_projects_at $pk/repo/nested $pk/repo $pk/plain)
t "projects_at: a repo nested in a discovered repo is not in it" "0" (count $pkn)
set -l pkboth (__tcz_landing_projects_at $pk/plain/api/src $pk/plain/api $pk/plain)
t "projects_at: every project the folder is in, the repo it maps to and the non-repo project above" "$pk/plain/api $pk/plain" "$pkboth"
set -l pku (__tcz_landing_projects_at $pk/stranger $pk/repo $pk/plain)
t "projects_at: a folder in no discovered project -> nothing" "0" (count $pku)

command tmux -L $sock new-session -d -s pkr -c $pk/repo/sub
command tmux -L $sock new-session -d -s pkp -c $pk/plain/deep/er
command tmux -L $sock new-session -d -s pko -c $pk/old
command tmux -L $sock new-session -d -s pks -c $pk/stranger
command tmux -L $sock new-session -d -s pkc -c $pk/busy "$shimdir/claude --enable-auto-mode"
sleep 0.5
set -l pknow (date +%s)
set -l pkdisc (printf '%s\t%s' $pk/repo (math $pknow - 60)) \
    (printf '%s\t%s' $pk/plain (math $pknow - 70)) \
    (printf '%s\t%s' $pk/busy (math $pknow - 80)) \
    (printf '%s\t%s' $pk/idle (math $pknow - 90)) \
    (printf '%s\t%s' $pk/old (math $pknow - 30 \* 86400)) \
    (printf '%s\t%s' $pk/dusty (math $pknow - 31 \* 86400))
set -l pkm (__tcz_landing_model x -- $pkdisc)
set -l pkcats; set -l pkparked; set -l pkgeneral
for r in $pkm
    set -l f (string split \t -- $r)
    set -a pkcats $f[2]
    test "$f[2]" = parked; and set -a pkparked $f[1]
    test "$f[2]" = general; and set -a pkgeneral $f[1]
end
t "model v4.1: general, then claude, then the parked sessions, then the inactive row" "general general claude parked parked parked inactive" "$pkcats"
t "model v4.1: parked = in a repo's subfolder, below a non-repo project, in an old project" "pko pkp pkr" "$(printf '%s\n' $pkparked | sort | string join ' ')"
t "model v4.1: a session in an undiscovered repo stays general (with fresh_server's own session)" "0 pks" "$(printf '%s\n' $pkgeneral | sort | string join ' ')"
t "model v4.1: a session running claude stays claude" "pkc"\t"claude" (string match -r -- '^pkc\t[^\t]*' $pkm)
t "model v4.1: parked and running projects leave both counts -- idle and dusty remain" "inactive"\t"inactive"\t"0"\t"other 1 · older 1"\t"▸ inactive (2)" "$pkm[-1]"
set -l pkall (__tcz_landing_model x --all -- $pkdisc)
set -l pkproj
for r in $pkall
    set -l f (string split \t -- $r)
    contains -- $f[2] $__tcz_landing_groups; and set -a pkproj (path basename -- $f[1])
end
t "model v4.1: opened all the way, only the projects with no session are listed" "idle dusty" "$pkproj"
rm -rf $pk
cleanup
```

Check before trusting these: that a bare `tmux` inside `__tcz_landing_model` reaches `$sock` in this suite (the "model v4" block above relies on the same thing); that `fresh_server`'s session `0` has a cwd no fixture discovers; that the `--all` rows come out newest first within the group (`idle` before `dusty`).

- [ ] **Step 6: Run the categorize suite, expect the new assertions to FAIL**

Expected: the five `projects_at` lines and the six `model v4.1` lines fail or print nothing (the helper does not exist; capture-first makes that loud). Record what each printed. The `pkc`/claude line and the general line may PASS pre-change: they are non-regression guards, and you must say so rather than call them fix-discriminators.

- [ ] **Step 7: The helper and the model**

After `__tcz_claude_project_of`:

```fish
function __tcz_landing_projects_at --argument-names folder --description 'pure: the discovered projects (argv[2..]) that <folder> is in, one per line, or nothing: the project it maps to (__tcz_claude_project_of), and each one above it that is no git repo (~/Work/myEMS, whose api/ and web/ are repos).'
    set -l known $argv[2..]
    set -l proj (__tcz_claude_project_of "$folder")
    test -n "$proj"; and contains -- "$proj" $known; and echo $proj
    set -l up (path dirname -- "$folder")
    while string match -q -- '/?*' "$up"
        contains -- "$up" $known; and not test -e "$up/.git"; and echo $up
        set up (path dirname -- "$up")
    end
end
```

In `__tcz_landing_model`, replace everything from the `# Live rows in the overview's order…` comment through the end of the `for line in $disc` idle loop's busy tests with the following (discovery is read first; the idle loop keeps its age logic unchanged below the `contains` line):

```fish
    set -l disc
    if test "$argv[1]" = --
        set disc $argv[2..]
    else
        set disc (__tcz_claude_projects)
    end
    set -l known
    for line in $disc
        set -a known (string split -f1 $TAB -- $line)
    end
    # Live rows in the overview's order. A claude session goes to the claude section; so does a parked one (no
    # claude, its active pane in a discovered project), after them. Everything else is general.
    set -l crows; set -l grows; set -l parked; set -l parkedat
    for line in (__tcz_overview)
        set -l f (string split -m 4 $TAB -- $line)
        test (count $f) -ge 5; or continue
        set -l mark 0
        if contains -- $f[1] $here
            set mark 2
        else if contains -- $f[1] $csess
            set mark 1
        end
        if test "$f[2]" = claude
            set -a crows (printf '%s\tclaude\t%s\t%s\t%s' $f[1] $mark $f[4] "$f[5]")
            continue
        end
        set -l at (__tcz_tmux_activepath $f[1])
        if test -n "$at"; and test -n "$(__tcz_landing_projects_at $at $known)"
            set -a parked (printf '%s\tparked\t%s\t%s\t%s' $f[1] $mark $f[4] "$f[5]")
            set -a parkedat $at
        else
            set -a grows (printf '%s\tgeneral\t%s\t%s\t%s' $f[1] $mark $f[4] "$f[5]")
        end
    end
    # A project is running when a claude pane or a parked session is in it.
    set -l busy
    for cwd in (__tcz_claude_cwds) $parkedat
        set -a busy (__tcz_landing_projects_at $cwd $known)
    end
    set -l after (__tcz_landing_older_after)
    set -l now
    set -l pf; set -l pm; set -l pa           # each listed project's folder, date and age in seconds
    set -l nold 0
    for line in $disc
        set -l f (string split -m 1 $TAB -- $line)
        test (count $f) -eq 2; or continue
        contains -- $f[1] $busy; and continue
        test -n "$now"; or set now (date +%s)
```

The old `cwds`/`busy` block and the `if not test -e "$f[1]/.git"` … `below` block inside the idle loop are deleted: the helper states that rule now. Print the parked rows after the claude rows:

```fish
    for r in $crows $parked
        printf '%s\n' $r
    end
```

Update the model's `--description`: `…Live general, then live claude sessions (most recently attached first) and the parked ones (no claude, in a discovered project), then every idle project behind "▸ inactive (N)"; …`.

- [ ] **Step 8: The pointer follows a live session by name** (`__tcz_landing`, the block that starts `# The pointer follows its row (target and category) when rows shift.`)

Replace the `if test -z "$keep"; and test -n "$current"` … `end` block with:

```fish
            # A live session to find by name: the switcher's current one when it opens, or the one under the
            # pointer when its category changed (claude started or exited there). A gray row can share its name.
            set -l follow
            if test -z "$keep"
                set follow "$current"
            else if test -z "$at"
                set -l kf (string split \t -- $keep)
                contains -- "$kf[2]" $__tcz_landing_idle_categories; or set follow $kf[1]
            end
            if test -n "$follow"
                set -l i 0
                for r in $model
                    set i (math $i + 1)
                    set -l rf (string split -m 2 \t -- $r)
                    contains -- "$rf[2]" $__tcz_landing_idle_categories; and continue
                    test "$rf[1]" = "$follow"; and set at $i; and break
                end
            end
```

- [ ] **Step 9: Failing-first e2e for the pointer** (`tests/test-tmux-categorize.fish`, a new block after the kill-neighbor block; model it on that block: `fresh_server`, the discovery seams, `__tcz_landing_new`, a `script` pty client, `__tcg_client_on`, `__tcg_ready`, `__tcg_screen_has`)

Scenario, with every expectation spelled out:
1. Two discovered projects (`__tcg_conv` rows dated `'1 hour ago'`), folders `$pfd/one` and `$pfd/two`. Two sessions, `pfa` in `one` and `pfb` in `two`, each a plain shell pane in which claude is then started with `send-keys` (`"$shimdir/claude --name pfa"` + Enter), so that claude can exit and leave the shell. Wait until the model shows both as `claude` (poll `__tcz_landing_model`, or the screen).
2. Open a landing app with a real client; wait for it with `__tcg_ready`. Move the pointer to the FIRST claude row and read which session it is from the screen (do not assume the order): call it `$first`, the other `$second`.
3. Make `$first`'s claude exit (`send-keys -t "=$first:" C-c`; if the shim ignores it, kill the shim's pid, found through the pane pid). Its row is now parked, so it moves below `$second`'s.
4. Assert, polling up to 8 s (the app refreshes every 3 s): the pointer is on `$first`'s row (its parked display: use `__tcg_display $first`), and `$second`'s row is not under the pointer.
5. Assert the list still shows `$second` as a claude row above it (so the row really moved: without this the assertion could pass with no category change at all).
6. Kill the client pids, remove the fixtures, `cleanup`, erase any helper you defined.

RED proof required: with Step 8 reverted (restore from a file copy taken just before, never `git checkout`; prove byte-identity with `diff` afterwards), assertion 4 must fail with the pointer on `$second`. Report the failing output.

- [ ] **Step 10: README**

In `README.md`, where the chooser's `claude` section is described, add one sentence: `A session that sits in a Claude project's folder after its Claude has exited stays under claude, drawn faint, and stands for its project (the project is not listed again under inactive).` Match the surrounding paragraph's form (no hard wraps if the paragraph has none).

- [ ] **Step 11: Both suites green, both modes**

Run, one at a time, each as its own foreground call with `timeout: 600000`: `fish tests/test-tmux-popup.fish`, `fish --no-config tests/test-tmux-popup.fish`, `fish tests/test-tmux-categorize.fish`, `fish --no-config tests/test-tmux-categorize.fish`. For each: `grep -E '^FAIL'` prints nothing and the last line is `ALL PASS`. Known load flakes (rerun alone before ruling): `close: client lands on a landing session`, `close: dead session is gone`, `switch: x on the current session closes it the landing way…`. Afterwards list `/tmp/tmux-1000/` and remove only sockets your runs leaked (never `default`, never `neurotest*`).

- [ ] **Step 12: Commit**

```bash
git add functions/tmux-categorize.fish tests/test-tmux-popup.fish tests/test-tmux-categorize.fish README.md
git commit -m "feat(landing): a session in a Claude project stays under claude after its claude exits, faint, and stands for its project; the pointer follows a session whose category changes"
```

---

### Task 2: The pointer is an arrow, the band hugs the text

Spec: the pointer bullet under Drawing and "Rulings for the pointer (2026-12-13)".

**Files:** `functions/tmux-categorize.fish` (`__tcz_landing_frame_glyphs`, line 25; `__tcz_popup_list_row`: its `--description`, the rail-cell comment, the `sel` lead and the final `printf`); `tests/test-tmux-popup.fish` (the pointer cell, the band range, the globs that find the pointer, the test that pins the frame glyph list); `tests/test-tmux-categorize.fish` (every chooser-screen match on the pointer glyph; NOT the five theme-picker lines near 3647–3664, which assert the old glyph's absence there).

- [ ] **Step 1:** The glyph joins the frame glyph list as its fifth entry (`➜`), so it stays spelled once and the tests read it; update the comment above the list.
- [ ] **Step 2 (tests first, RED):** popup suite — the selected row's first cell is the list's fifth glyph in the section's color (green in general, orange on a live claude row, a project row and a fold row); the band starts under the first character of the text and ends under its last (the name's when the row has no marker, the marker's when it has one), never under the arrow, the blank after it, the padding or the gap; a pin that the fifth glyph is set, one column wide, and differs from the rail `│`, the current marker `❯` and the fold rows' `▸` (without it every `"*$glyph name*"` match could pass on an empty variable).
- [ ] **Step 3:** `__tcz_popup_list_row`: the `sel` lead is the glyph in the section's color plus a blank, with no band; the band (`__tcz_theme sel-bg`, closed with `\e[49m`) opens before the text and closes after the marker text when there is one, else right after the text, before the padding. Every line stays `<listwidth>` columns.
- [ ] **Step 4:** categorize suite — replace each literal pointer glyph in a chooser-screen match with the list entry, including the wait helper that polls for the pointer's absence (left as the old glyph it would pass every time). Prove at least three converted matches are awake by pointing the list's fifth entry at another glyph in a scratch tree and watching them fail.
- [ ] **Step 5:** popup and categorize suites, plain and `--no-config`, one at a time: zero `^FAIL`, `ALL PASS`. Commit.

---

### Task 3: Fit review

- [ ] **Step 1:** Run the `fit-review` skill on the branch with base = `8d66852` (the commit before this plan's first task): reuse, parallel paths, vocabulary, idioms, comment density, tests reshaping code. Fix what it finds, re-run the suites it touches, commit.

## Self-review notes (controller)

- Spec coverage: parked rule and "in a project" → Steps 5–7; faint row, no box → Steps 1–3; project off idle rows and both counts → Step 5's count and `--all` assertions; pointer ruling → Steps 8–9; chooser-only scope → nothing outside the model, drawer, list builder and app loop changes; hidden and brand-new projects → follow from `known` being discovery's rows (no code).
- The busy rule's rewrite must leave the existing `busy:` and `model:` assertions green unchanged (they are its non-regression guards).
