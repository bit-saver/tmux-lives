# Landing Chooser v4 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A shorter landing list (general first, claude last, idle projects folded behind one `▸ inactive (N)` row, moves that wrap), discovery that counts only typed conversations and dates them by their last turn, `x` that hides a gray row, a kill notice with the pointer on a live neighbor, and orange directory boxes.

**Architecture:** Everything lives in the existing landing app: `__tcz_landing_model` emits the rows, `__tcz_popup_list_lines` / `__tcz_popup_list_row` draw them, `__tcz_landing` is the key loop, `__tcz_landing_paint` paints, `__tcz_claude_projects` is discovery. The older row's "open until the app restarts" mechanism gains one level (folded → recent → all). Hidden projects are a small file beside the discovery cache, filtered inside discovery.

**Tech Stack:** fish 4.x (run as `fish --no-config <file> <verb>`), tmux 3.3a, awk (gawk on rocket; must also run on BSD awk and mawk). No new dependency.

**Spec:** `docs/superpowers/specs/2026-09-26-landing-session-design.md` — sections "The landing app" (Layout (v4), Drawing, Keys), "Claude project discovery" (Typed prompt, Date, Hidden, Cost), "Testing", and "Rulings for v4" at the end. Read them before your task.

## Global Constraints

- ⛔ **Every agent shell runs inside the user's LIVE tmux server, and `TMUX` beats `TMUX_TMPDIR`.** Never run a bare `tmux` command. The suites pin their own `-L` socket; an ad-hoc probe must name its socket (`tmux -L <name> -f /dev/null …`) and never runs `kill-server` without `-L`. Do not touch the `default` socket or anything named `neurotest*`.
- **Never deploy.** Do not write to `~/.config/fish`, `~/.tmux.conf` or universal variables. Work only in this repo.
- **Do not touch the Obsidian vault** (`~/workspace/VAULT`): it is on hold. Do not edit `CLAUDE.md` or `README.md`: the controller does the docs.
- Files: `functions/tmux-categorize.fish` (production), `tests/test-tmux-popup.fish` (pure rendering, tmux stubbed away), `tests/test-tmux-categorize.fish` (real `-L` server, pty clients). No new files.
- Read the style guide first: `/home/bitsaver/.claude/projects/-home-bitsaver-workspace-tmux-lives/memory/codebase-conventions.md`. In short: every function has `--argument-names` and `--description` (under ~400 characters, the caller's contract); private names `__tcz_*`; a function's own globals carry its two-letter prefix (`__tcz_lp_…`); constants are top-of-file globals spelled once; fish builtins plus awk only; `=name:` tmux targets via `__tcz_session_target`; pure helpers print nothing or `return 1`; comments brief (what a reader needs now, no history, no dates); test helpers `__tcg_*` / `__tcp_*` are erased with `functions -e` after their last use.
- awk portability: no `mktime`, `asort`, `gensub`, `\d` or `{n}` intervals. The program in Task 2 was run under gawk, `gawk --posix`, `gawk --traditional` and mawk.
- Colors are xterm-256 literals as in the code today: orange 208, gray 245 (box) and 247 (text), green 2, coral 203, teal 37.
- **Assertions** (this repo's plans have shipped defective ones before; treat every assertion below as suspect):
  - Run each new or changed assertion against the code BEFORE your production change and confirm it FAILS for the reason it names. An assertion that already passes is either a deliberate non-regression guard (say so in its description) or vacuous (fix it).
  - Capture into a variable first, then assert: `set -l x (f …); t "desc" want "$x"`. A function called directly inside `t`'s arguments aborts the statement silently when undefined.
  - If the code and this plan disagree and the spec agrees with the code, the code wins: fix the expectation and say so in your report. Expected strings below were derived by hand.
  - Ask of every fixture: would a plausible wrong implementation land on the same row or value? If yes, change the fixture.
- **Running suites.** Pass an explicit `timeout: 600000` on every Bash call that runs one. `tests/test-tmux-popup.fish` takes seconds. `tests/test-tmux-categorize.fish` takes about 6 minutes: send it to a log file under `/tmp`, start nothing else meanwhile, and if the call comes back saying it was backgrounded, do not re-run it and do not kill it — wait for its completion notice, then grep the log. Never wrap a suite in a shell `timeout`. Read failures with `grep -E '^FAIL' <log>`, never `tail -1`; `test-tmux-categorize.fish` prints `ALL PASS` with no count, so judge by the absence of `FAIL` lines AND the presence of `ALL PASS`.
- Per task, run: popup suite in both modes (`fish tests/test-tmux-popup.fish` and `fish --no-config tests/test-tmux-popup.fish`) and the categorize suite in plain mode. The controller runs the full 9-suite gate in both modes once, after Task 3.
- Known load flakes in the categorize suite (pass when re-run alone): `close: client lands on a landing session`, `switch: x on the current session closes it the landing way…`. Report any other failure.
- Commit after each task with the message given. Do not push.

## What already exists

Line numbers are as of the branch's base, `33d2549`; they drift as tasks land. Everything this plan does extends these:

- The row categories with no session behind them: `functions/tmux-categorize.fish:20` (`__tcz_landing_idle_categories`), built on `__tcz_landing_groups` (`:18`).
- The model: `__tcz_landing_model` (`functions/tmux-categorize.fish:1559`), with its `--all` flag and the older row (`:1659`); the age limit `__tcz_landing_older_after` (`:1665`).
- The preview text for a gray row: `__tcz_landing_info` (`:1692`).
- The painter: `__tcz_landing_paint` (`:1727`) — its skip key (`:1739`), the legend's key list (`:1746`), the legend row (`:1756`); `__tcz_legend_row` (`:2314`); the diff emitter `__tcz_popup_emit` (`:2414`).
- The key loop: `__tcz_landing` (`:1800`) — the open-until-restart state `all` / `shown` (`:1834`–`1835`), the follow-the-row and reveal logic (`:1855`–`1887`), the moves (`:1966`–`1974`), Enter on the older row (`:1976`), `case kill` with its inline y/n prompt (`:2003`–`2022`).
- The list drawer: `__tcz_popup_list_row` (`:2146`), `__tcz_popup_list_lines` (`:2206`); the list memo and frame (`:2449`, `:2461`).
- Discovery: `__tcz_claude_project_cache` (`:1376`), `__tcz_proj_cache_head` (`:1387`), `__tcz_claude_projects` (`:1389`) — its awk (`:1453`), its inline temp-and-rename cache write with the stray sweep (`:1482`–`1504`), the dedupe (`:1506`–`1521`).
- Closing a session: `__tcz_session_close` (`:1316`), `__tcz_landing_ready` (`:1327`).
- Tests: `tests/test-tmux-popup.fish` — `t` (`:25`), `vis` (`:35`), the list fixture `FX` (`:92`), `__tcp_cell` (`:106`), the paint fixture `BM` (`:392`), `__tcz_landing_info` (`:523`). `tests/test-tmux-categorize.fish` — `t` (`:74`), discovery blocks (`:9786`–`9951`), model blocks (`:10001`–`10164`), `__tcg_gm_shape` (`:10060`), app helpers `__tcg_screen_has` (`:10167`) and `__tcg_ready` (`:10197`), app blocks (`:10202`–`10482`), the real-cache bracket (`:11760`).

## New names and files

No new file in the repo. At run time one new file appears beside the discovery cache: `projects-hidden.tsv`. New names, each with why the existing code cannot hold it:

- Category `inactive` and the model flag `--open` — the older row folds only old projects; folding all of them is one level more of the same mechanism, and it needs a name for its row and its level.
- `__tcz_claude_project_hidden`, `__tcz_proj_hidden_head`, `__tcz_hidden_read`, `__tcz_landing_hide` — the user's choice to hide a project is state discovery cannot rebuild from transcripts, and the cache is rewritten from them on every change, so it cannot live there.
- `__tcz_write_file` — the temp-and-rename write with its stray sweep is inline in discovery today; the hidden file needs the same write, so it becomes one helper that both use rather than a second copy.
- `__tcz_landing_confirm` — the y/n prompt is inline in `case kill`; hiding many projects asks the same way.
- `__tcz_lp_note` (a global of the painter) — the landing app has no notice mechanism; the theme picker's `note` is a local of its own loop and paints into its own frame.
- Test helpers `__tcg_conv`, `__tcg_conv_lines` (one place that knows what a typed, timestamped conversation looks like — fixtures were bare `{"cwd":…}` lines) and `__tcg_tp` (one block's fixture writer, erased after it).

---

### Task 1: The list's shape — general first, claude last, the inactive row, wrapping moves, orange boxes

**Files:**
- Modify: `functions/tmux-categorize.fish` — the `__tcz_landing_idle_categories` global (line ~20), `__tcz_landing_model`, `__tcz_landing_info`, `__tcz_landing` (the `all` local, `case up`, `case down`, the Enter-on-older branch), `__tcz_popup_list_row`, `__tcz_popup_list_lines`
- Test: `tests/test-tmux-popup.fish` (the `__tcz_popup_list_lines` block from line ~86, the paint fixtures `BM` at ~392, `__tcz_landing_info` at ~523), `tests/test-tmux-categorize.fish` (model blocks from ~10001, app blocks from ~10325)

**Interfaces:**
- Produces: `__tcz_landing_model <self> [--open|--all] [-- <discovery rows>]`. Rows stay `target\tcategory\tmark\tlast\tdisplay`. Order: `general` rows, live `claude` rows, then the gray rows. Folded (no flag): one row `inactive\tinactive\t0\t<breakdown>\t▸ inactive (<N>)`, where `<breakdown>` is `projects 2 · workspace 1 · older 25` (one `<box> <count>` per box that `--open` would show, in `__tcz_landing_groups` order, then `older <count>`; joined by ` · `) and `<N>` counts every idle project. `--open`: the recent idle projects by box, then `older\tolder\t0\t<N>\t▸ older (<N>)`. `--all`: every idle project by box. With no recent idle project the folded model emits the older row instead of the inactive row.
- Produces: `inactive` is a member of `__tcz_landing_idle_categories`.
- Consumes: nothing from other tasks.

- [ ] **Step 1: Popup suite — rewrite the list fixture in the model's new order and add the folded fixture**

In `tests/test-tmux-popup.fish`, replace the header comment and `FX` of the `__tcz_popup_list_lines` block with:

```fish
# ---------------------------------------------------------------------
# __tcz_popup_list_lines (v4): general, then the claude section (live sessions under its rule, an
# orange box per directory, the gray older box); folded, the claude section ends in the gray inactive
# box; a right rail beside every section and box; every line exactly listwidth columns
# ---------------------------------------------------------------------
set -g TAB (printf '\t')
set -g FX (printf 'g1\tgeneral\t0\t0\tg1') \
    (printf 'g2\tgeneral\t1\t0\tg2') \
    (printf 'cp\tclaude\t2\t0\tcp · task') \
    (printf 'cw\tclaude\t1\t0\tcw') \
    (printf '/h/projects/pi\tprojects\t0\t0\tpi · 2d') \
    (printf '/h/workspace/wi\tworkspace\t0\t0\twi · 1w') \
    (printf 'older\tolder\t0\t3\t▸ older (3)')
# Lines: [1] general rule [2] g1 [3] g2 [4] claude rule [5] cp [6] cw [7] projects box [8] pi
# [9] workspace box [10] wi [11] older box [12] ▸ older (3)
```

Then carry every assertion of that block (down to the "wide-character name" one) over to the new line numbers. The expected values that change:

```fish
t "v4 list: 12 lines, every one 40 columns" "12 40" "$(count $L) $(printf '%s\n' $lw | sort -u | string join ,)"
t "v4 list: records each row's line and the first line its window keeps (its section or box rule when it opens one)" "2 3 5 6 8 10 12|1 3 4 6 7 9 11" "$__tcz_pl_line|$__tcz_pl_first"
t "v4 list: the left rail -- green down general, orange down the whole claude section" "2╭ 2│ 2│ 208╭ 208│ 208│ 208│ 208│ 208│ 208│ 208│ 208│" "$lc1"
t "v4 list: the right rail -- green beside general, orange beside the live sessions and every directory box, gray beside the older box, which ends at its row" "2╮ 2│ 2│ 208╮ 208│ 208│ 208╮ 208│ 208╮ 208│ 245╮ 245│" "$lc39"
t "v4 list: the box rule is bold orange" 1 (string match -q -- '*1;38;5;208m*' $L[7]; and echo 1; or echo 0)
t "v4 list: nothing follows the older row: the list ends on it" 1 (string match -qr '^│ ▸ older \(3\) +│ $' -- (vis $L[12]); and echo 1; or echo 0)
```

- The claude rule is `$L[4]`, the live rows `$L[5]` and `$L[6]`, the projects box rule `$L[7]`, `pi` `$L[8]`, the workspace box rule `$L[9]`, the older box rule `$L[11]`, the older row `$L[12]`, the general rule `$L[1]`, general rows `$L[2]` and `$L[3]`.
- Delete the assertion "the older box's rail runs one row past its row": that row is gone.
- The box rule's left rail is `\e[38;5;208m│` (not bold), so `*1;38;5;208m*` matches the rule only.
- Pointer assertions: `__tcz_popup_list_lines 40 <idx>` takes a 0-based row index: g1 = 0, cp = 2, pi = 4, older = 6. Expected: `"2▐ 1-38 208▐ 1-38 208▐ 1-38 208▐ 1-38"` for (g1 on line 2, cp on line 5, pi on line 8, older on line 12); name the locals as you like.
- `[current]` assertions: `cw` is row index 3 and line 6.
- The drawer-equality assertion compares `(__tcz_popup_list_row 40 1 '' $FX[1])` with the selected `g1` line.

Add after the "no bottom borders" assertion:

```fish
# Folded: the claude section ends in the gray inactive box.
set -l FXF $FX[1..4] (printf 'inactive\tinactive\t0\tprojects 1 · workspace 1 · older 3\t▸ inactive (5)')
set -l LF (printf '%s\n' $FXF | __tcz_popup_list_lines 40 -1 '')
set -l lfrule (string match -q -- '*1;38;5;245m*' $LF[7]; and echo 1; or echo 0)
set -l lfrow (string match -q -- '*38;5;247m▸ inactive (5)*' $LF[8]; and echo 1; or echo 0)
t "v4 list: folded, 8 lines -- the inactive box's wordless bold gray rule, then its row in gray 247 with a gray right rail, and nothing after it" "8 │ "(string repeat -n 36 ─)"╮  1 1 245│" "$(count $LF) $(vis $LF[7]) $lfrule $lfrow $(__tcp_cell $LF[8] 39)"
```

(`__tcp_cell` must still be defined here; move its `functions -e` if needed.) Extend the "only a live row is current" assertion with a fifth case and expect `"0 0 0 1 1"`:

```fish
set -l cgI (__tcp_iscur (vis (__tcz_popup_list_row 40 0 inactive (printf 'inactive\tinactive\t0\tolder 3\t▸ inactive (3)'))))
```

placed after `cgO` (the actual value reads `"$cgO $cgI $cgP $cgL $cgB"`), with the description saying "not the inactive row (a session named inactive is current)".

Reorder the paint fixture `BM` (line ~392) to the model's order — `g1`, `g2`, `cp`, `pi` — and adjust what depends on it: "the claude rule on row 4" becomes the general rule on row 4, and the switcher call keeps the pointer on `g1` with `g2` current (`__tcz_landing_paint 0 30 100 0 switch g2 -- $BM`).

Add to the `__tcz_landing_info` block:

```fish
set -l li5 (__tcz_landing_info (printf 'inactive\tinactive\t0\tprojects 2 · older 25\t▸ inactive (27)') 40 8)
set li5 (vis "$li5")
t "landing_info: the inactive row lists what is behind it and what Enter does" 1 (string match -q '*inactive projects*projects 2 · older 25*show them*' -- "$li5"; and echo 1; or echo 0)
```

- [ ] **Step 2: Run the popup suite and confirm the new expectations fail**

Run: `fish tests/test-tmux-popup.fish 2>&1 | grep -E '^FAIL'`
Expected: FAIL lines for the right rail (`178` cells and the extra rail row), "the box rule is bold orange", "12 lines", the folded fixture (a gold `inactive` word on its rule), `cgI`, and `landing_info: the inactive row`. The left-rail and line-record assertions may already pass or fail depending on the old rail row: note which.

- [ ] **Step 3: Draw the new list**

In `functions/tmux-categorize.fish`:

Global (line ~19):

```fish
# The row categories with no session behind them: an idle project's group, or a row that folds projects away.
set -g __tcz_landing_idle_categories $__tcz_landing_groups older inactive
```

`__tcz_popup_list_row` — the color block and the gray text branch become:

```fish
    # Section color (rail, pointer) and right-rail color; the text stops three columns short: a gap, the right rail, a blank.
    set -l sc 208; set -l rc 208; set -l textw (math $listwidth - 5)
    if test "$cat" = general
        set sc 2; set rc 2
    else if contains -- "$cat" older inactive
        set rc 245
    end
```

```fish
    else if contains -- "$cat" older inactive
        set text (printf '\e[38;5;247m%s\e[39m' "$shown")
```

Its description: `'pure: one chooser row, exactly <listwidth> columns, between its section'"'"'s rail and a right rail two columns in: green in general, orange in the claude section, gray for the inactive and older rows. <sel> = 1: the ▐ pointer in its section'"'"'s color, on a band that stops before the right rail. <current>: the session marked [current].'` Fix the comment above `iscur` to name the inactive row too.

`__tcz_popup_list_lines`:
- delete the `gap` and `oldrail` locals with their comment, the `if test "$box" = older; and test "$rbox" != older` block inside the loop, and the trailing `if test "$box" = older` block after it;
- the box rule colors:

```fish
            # The box rule runs from the rail's gap to the ╮ two columns in, the name centered in it.
            set -l c 208; set -l word " $rbox "
            if contains -- "$rbox" older inactive
                set c 245; set word ''
            end
```

- its comment "Boxes: an idle project's group, and the older row's own." gains the inactive row; its description: `'landing rows (stdin) -> the chooser list, every line <listwidth> wide: general, then the claude section (live sessions, a box per directory, the gray inactive or older box); a right rail beside every section and box, no bottom borders. Pointer on row #<selidx> (-1: none); <current> marked. Records each drawn row, its line and the first line its window keeps in __tcz_pl_row, __tcz_pl_line and __tcz_pl_first.'`

`__tcz_landing_info` — a branch after the `older` one:

```fish
    else if test "$f[2]" = inactive
        set lines '' ' inactive projects' " $MUT$f[4]$RST" '' ' ⏎ show them'
```

and its description says "a project row, the inactive row or the older row".

- [ ] **Step 4: Run the popup suite in both modes**

Run: `fish tests/test-tmux-popup.fish 2>&1 | grep -E '^FAIL|ALL PASS'` and the same with `fish --no-config`.
Expected: `ALL PASS`, no `FAIL`.

- [ ] **Step 5: Categorize suite — the model's order and levels**

In `tests/test-tmux-categorize.fish`:

`__tcg_gm_shape` (line ~10060) gains a case, before `case '*'`:

```fish
            case inactive
                echo "inactive:$f[4]"
```

and its description names it. Replace the four model calls and three assertions of that block (keep the fixture rows `gmrows`) with:

```fish
set -l gmm (__tcz_landing_model x -- $gmrows)
set -l gmopen (__tcz_landing_model x --open -- $gmrows)
set -l gmall (__tcz_landing_model x --all -- $gmrows)
set -g tmux_lives_landing_older_after 100
set -l gmseam (__tcz_landing_model x --open -- $gmrows)
set -l gmseamf (__tcz_landing_model x -- $gmrows)
set -e tmux_lives_landing_older_after
```

```fish
set -l gms0 (__tcg_gm_shape $gmm)
set -l gms1 (__tcg_gm_shape $gmopen)
set -l gms2 (__tcg_gm_shape $gmall)
set -l gms3 (__tcg_gm_shape $gmseam)
set -l gms4 (__tcg_gm_shape $gmseamf)
t "model v4: folded, every idle project is behind one inactive row listing each box's count, then the older count" "inactive:projects 1 · workspace 1 · work 1 · other 2 · older 2" "$gms0"
t "model v4: the inactive row counts them all" 1 (string match -q -- 'inactive'\t'inactive'\t'0'\t'*'\t'▸ inactive (7)' $gmm; and echo 1; or echo 0)
t "model v4: --open lists the recent ones by group in order (projects, workspace, work, other); 21+ days old behind one older row, a 20-day-old one stays" "projects:pa workspace:wa work:ka other:oa other:ovis older:2" "$gms1"
t "model: --all lists the old ones in their groups, newest first, and no older row" "projects:pa projects:pold workspace:wa work:ka other:oa other:ovis other:oold" "$gms2"
t "model: the age limit is a seam (tmux_lives_landing_older_after, seconds), folded and open" "other:oa older:6|inactive:other 1 · older 6" "$gms3|$gms4"
```

The v3.1 order block (line ~10119): rewrite its header comment for the new order and replace its two model calls and assertions:

```fish
set -gx HOME $m3home
set -l m3 (__tcz_landing_model x -- $m3disc)
set -l m3o (__tcz_landing_model x --open -- $m3disc)
set -gx HOME $m3home_save
set -l m3shape; set -l m3oshape
for r in $m3
    set -l f (string split \t -- $r)
    set -a m3shape "$f[2]:"(path basename -- $f[1])
end
for r in $m3o
    set -l f (string split \t -- $r)
    set -a m3oshape "$f[2]:"(path basename -- $f[1])
end
t "model v4: general first, running folded in; then the live claude sessions, most recently attached first; then the inactive row, last" "general:rn general:gg claude:cw claude:co claude:cp claude:cx inactive:inactive" "$m3shape"
t "model v4: --open puts each group's idle projects, then the older row, where the inactive row was" "general:rn general:gg claude:cw claude:co claude:cp claude:cx projects:pi workspace:wi older:older" "$m3oshape"
set -l m3old (__tcz_landing_model x -- (printf '%s\t%s' /tmp/tcz-m3-stale (math $m3now - 30 \* 86400)))
t "model v4: with no recent idle project the older row stands in the inactive row's place" 1 (string match -q -- 'older'\t'older'\t'0'\t'1'\t'▸ older (1)' $m3old; and not string match -q -- 'inactive'\t'*' $m3old; and echo 1; or echo 0)
```

The first model block (line ~10029): its idle-project and hidden assertions need the open list, or they pass on a model that lists no project at all. Change `set -l lm (__tcz_landing_model _landing-1)` to `set -l lm (__tcz_landing_model _landing-1 --open)` and add:

```fish
set -l lmf (__tcz_landing_model _landing-1)
t "model v4: folded, the one listable idle project is behind the inactive row (the two running ones are not counted)" "inactive"\t"inactive"\t"0"\t"other 1"\t"▸ inactive (1)" "$lmf[-1]"
```

- [ ] **Step 6: Categorize suite — the app: the inactive row, wrapping, and the blocks the new order moves**

Rewrite the "older row" app block (line ~10325 to its `cleanup`). Keep its fixture (HOME redirected, live claude session `older`, projects `fresh` (other, now), `pv` (projects, now), `ph` (workspace, 30 days old)) and replace everything from the first `__tcg_ready` to the last assertion with the flow below. The list starts as `[0 (general), older (live claude), ▸ inactive (3)]`.

```fish
__tcg_ready "=$ola:" '*d detach*'
set -l olfold (__tcg_screen_has "=$ola:" '*▸ inactive (3)*' 1; and echo 1; or echo 0)
set -l olnone (__tcg_screen_has "=$ola:" '*pv · *' 1; or __tcg_screen_has "=$ola:" '*older (1)*' 1; and echo 0; or echo 1)
set -l olfirst (__tcg_screen_has "=$ola:" '*▐ 0*' 1; and echo 1; or echo 0)
t "app v4: idle projects fold behind ▸ inactive (3); no project row and no older row show; the pointer starts on the first row" "1 1 1" "$olfold $olnone $olfirst"
# PgUp on the first row stays there; Up wraps to the last row, Down from it back to the first.
command tmux -L $sock send-keys -t "=$ola:" PPage
sleep 0.5
set -l olpg (__tcg_screen_has "=$ola:" '*▐ 0*' 1; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" k
set -l olup (__tcg_screen_has "=$ola:" '*▐ ▸ inactive (3)*' 20; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" j
set -l oldown (__tcg_screen_has "=$ola:" '*▐ 0*' 20; and echo 1; or echo 0)
t "app v4: a page key does not wrap; Up on the first row goes to the last, Down on the last to the first" "1 1 1" "$olpg $olup $oldown"
command tmux -L $sock send-keys -t "=$ola:" k
__tcg_screen_has "=$ola:" '*▐ ▸ inactive (3)*' 20 >/dev/null
command tmux -L $sock new-session -d -s zz -c /tmp "$shimdir/claude --name zz"
set -l olzz (__tcg_screen_has "=$ola:" '*│ zz*' 50; and echo 1; or echo 0)
set -l olkept (__tcg_screen_has "=$ola:" '*▐ ▸ inactive (3)*' 1; and echo 1; or echo 0)
t "app v4: after a refresh adds a row above it, the pointer stays on the inactive row" "1 1" "$olzz $olkept"
# Enter opens it: pv and fresh in their boxes, the 30-day-old ph behind ▸ older (1), the pointer on the first project.
command tmux -L $sock send-keys -t "=$ola:" Enter
set -l olopen (__tcg_screen_has "=$ola:" '*▐ pv · *' 30; and echo 1; or echo 0)
set -l olrest (__tcg_screen_has "=$ola:" "*tcz-ol-fresh-$fish_pid*" 1; and __tcg_screen_has "=$ola:" '*▸ older (1)*' 1; and echo 1; or echo 0)
set -l olgone1 (__tcg_screen_has "=$ola:" '*inactive (*' 1; and echo 0; or echo 1)
set -l olhid (__tcg_screen_has "=$ola:" '*ph · *' 1; and echo 0; or echo 1)
t "app v4: Enter on the inactive row shows the recent projects in their boxes with the pointer on the first, the older row beneath, the inactive row gone, the old project still hidden" "1 1 1 1" "$olopen $olrest $olgone1 $olhid"
for i in (seq 8)
    __tcg_screen_has "=$ola:" '*▐ ▸ older (1)*' 5; and break
    command tmux -L $sock send-keys -t "=$ola:" j
end
# x on the older row has no session to kill: no prompt (it would read `kill older ?`), the app keeps drawing.
command tmux -L $sock send-keys -t "=$ola:" x
set -l olxold (__tcg_screen_has "=$ola:" '*kill older ?*' 15; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" Escape
sleep 1
set -l olxdraw (__tcg_screen_has "=$ola:" '*d detach*' 10; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" Enter
set -l olshow (__tcg_screen_has "=$ola:" '*▐ ph · *' 30; and echo 1; or echo 0)
set -l olgone (__tcg_screen_has "=$ola:" '*older (1)*' 1; and echo 0; or echo 1)
set -l olon (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
t "app: Enter on the older row reveals it, pointer on it (the first row the reveal added, between two visible projects), the row gone, the tab still on its landing" "1 1 $ola" "$olshow $olgone $olon"
t "app: x on the older row asks nothing (only a live row has a session to kill), and the app keeps drawing" "0 1" "$olxold $olxdraw"
```

Rewrite the block's header comment to describe this flow (the session literally named `older` still proves the pointer follows target AND category when the older row appears).

The "Enter on an idle project" block (line ~10427): the pointer now starts on `0`, and the project is folded. Replace from `set -l la4start` to the `t "app: j reaches…"` line with:

```fish
set -l la4start (__tcg_screen_has "=$la4:" '*▐ 0*' 1; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$la4:" k
set -l la4fold (__tcg_screen_has "=$la4:" '*▐ ▸ inactive (1)*' 20; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$la4:" Enter
set -l la4sel (__tcg_screen_has "=$la4:" "*▐ tcz-lp-proj-$fish_pid*" 30; and echo 1; or echo 0)
t "app v4: the pointer starts on the first row (general); Up wraps to the inactive row; Enter opens it with the pointer on the project" "1 1 1" "$la4start $la4fold $la4sel"
```

and fix the block's header comment. The "x on a live claude row" block (line ~10466): the pointer starts on `0`, so move first — insert before the `x`:

```fish
for i in (seq 6)
    __tcg_screen_has "=$kx:" '*▐ kc*' 5; and break
    command tmux -L $sock send-keys -t "=$kx:" j
end
```

and fix its comment.

- [ ] **Step 7: Run the categorize suite and confirm the new assertions fail for the reasons they name**

Run: `fish tests/test-tmux-categorize.fish > /tmp/tcz-t1-red.log 2>&1` (timeout 600000), then `grep -E '^FAIL' /tmp/tcz-t1-red.log`.
Expected: the `model v4` assertions fail (no inactive row; `--open` unknown, so discovery rows shift), the `app v4` assertions fail (no fold, no wrap). Record the list. Other blocks still pass at this point.

- [ ] **Step 8: The model and the loop**

`__tcz_landing_model`: description `'__tcz_landing_model <self> [--open|--all] [-- <discovery rows>]: rows "target\tcategory\tmark\tlast\tdisplay" for the chooser of <self> (mark 2 = a client of my device is on it, 1 = some client). The other live sessions (general); live claude sessions (claude, most recently attached first); then every idle project behind "▸ inactive (N)" -- or, --open, the recent ones by group (<group>) and "▸ older (N)", or, --all, all of them. "--" passes discovery rows in.'`

The flag parse (replacing the `all` lines):

```fish
    # How far the gray rows are opened: 0 folded, 1 the recent projects, 2 all of them.
    set -l level 0
    if test "$argv[1]" = --open
        set level 1; set -e argv[1]
    else if test "$argv[1]" = --all
        set level 2; set -e argv[1]
    end
```

In the project loop, `if test $all -eq 0; and test $secs -gt $after` becomes `if test $level -lt 2; and test $secs -gt $after`.

The output block (replacing everything from the `# The claude section:` comment to the function's end):

```fish
    # general first, then the claude section: its live sessions, then the gray rows.
    for r in $grows
        printf '%s\n' $r
    end
    for r in $crows
        printf '%s\n' $r
    end
    if test $level -eq 0; and test (count $pf) -gt 0
        # Folded: one row for every idle project; its `last` field says what Enter shows.
        set -l parts
        for g in $__tcz_landing_groups
            set -l n (count (string match -- $g $pg))
            test $n -gt 0; and set -a parts "$g $n"
        end
        test $nold -gt 0; and set -a parts "older $nold"
        printf 'inactive\tinactive\t0\t%s\t▸ inactive (%s)\n' (string join ' · ' -- $parts) (math (count $pf) + $nold)
        return
    end
    for g in $__tcz_landing_groups
        string match -- "*$TAB$g$TAB*" $prows
    end
    test $nold -gt 0; and printf 'older\tolder\t0\t%s\t▸ older (%s)\n' $nold $nold
end
```

(The comment above the live-row loop, "a claude session goes to the claude section, everything else to general", stays.)

`__tcz_landing`:
- the local: `set -l depth                      # how far the gray rows are opened: empty, --open or --all; until the app restarts` (rename every use of `$all`; the model call becomes `__tcz_landing_model "$self" $depth -- $disc`);
- the `shown` comment: "the targets listed when a gray row was opened, to find the first revealed row", and the comment inside the `if set -q shown[1]` block: "A gray row was opened: the pointer goes to the first project it revealed.";
- moves:

```fish
            case up
                # Moves wrap around the ends; page keys stop at them.
                test $n -gt 0; and set sel (math "($sel - 1 + $n) % $n")
            case down
                test $n -gt 0; and set sel (math "($sel + 1) % $n")
```

- the Enter branch:

```fish
                if test $tok = enter; and contains -- "$row[2]" inactive older
                    # A row that folds projects away: open it, one level per row.
                    set depth --open
                    test "$row[2]" = older; and set depth --all
                    set shown (string split -f1 \t -- $model)
                    set stale 1
                    continue
                end
```

- the comment in `case kill` ("Live rows only: a project or the older row has no session to kill.") names the inactive row too.

- [ ] **Step 9: Run the categorize suite; adapt the blocks the new order moves**

Run: `fish tests/test-tmux-categorize.fish > /tmp/tcz-t1.log 2>&1` (timeout 600000), then `grep -E '^FAIL' /tmp/tcz-t1.log; grep -c 'ALL PASS' /tmp/tcz-t1.log`.

Every remaining FAIL is fallout from one of three facts; adapt the TEST by these rules and list each adaptation in your report (do not weaken an assertion — keep what it proves, move how it gets there):
1. The list order is general, live claude, gray rows. The pointer starts on the first row: a general session when there is one. A test that assumed it starts on a claude row moves it there first (poll `__tcg_screen_has … '*▐ <name>*'` between `j` presses, as the blocks above do).
2. Idle project rows are folded behind the inactive row until it is opened. A test that drives a project row (`r` resumes, a failed move, the switcher's session named `older`, the busy check through the app) opens it first: `k` wraps from the first row to it, Enter opens it and puts the pointer on the first project.
3. Moves wrap. A held or repeated `j`/`k` that used to rest on the last or first row now goes round: assert on where a bounded number of steps lands, or stop the walk by polling for the row.

If a failure fits none of the three, stop and report it instead of adapting.

Expected at the end: no `FAIL`, `ALL PASS` present.

- [ ] **Step 10: Commit**

```bash
git add functions/tmux-categorize.fish tests/test-tmux-popup.fish tests/test-tmux-categorize.fish
git commit -m "feat(landing): general first and claude last, idle projects behind one inactive row, moves wrap around the ends, directory boxes orange"
```

---

### Task 2: Discovery v3 — typed prompts only, dated by the last turn

**Files:**
- Modify: `functions/tmux-categorize.fish` — `__tcz_proj_cache_head`, `__tcz_claude_projects`; the comment on `pm` in `__tcz_landing_model`
- Test: `tests/test-tmux-categorize.fish` — a fixture helper near the top-of-file helpers, every transcript fixture, the discovery blocks (from line ~9786)

**Interfaces:**
- Produces: `__tcz_claude_projects` still prints `folder\tdate` (epoch seconds), newest first; `date` is now the last turn's timestamp. The cache's first line is `# tmux-lives projects v3`; its rows stay `dir\tkey\tdate\tcwd` (cwd LAST — three suites' leak checks read a row's last field).
- Produces (tests): `__tcg_conv <file> <cwd> [<when>] [<entry>]` and `__tcg_conv_lines <cwd> [<when>] [<entry>]`, used by Task 3's tests too.
- Consumes: nothing from Task 1.

- [ ] **Step 1: The fixture helper**

Add beside the suite's top-of-file helpers (`t`, `cleanup`, `fresh_server`) in `tests/test-tmux-categorize.fish`:

```fish
function __tcg_conv_lines --argument-names cwd when entry --description 'two transcript lines: an interactive conversation in <cwd> with one typed prompt and its reply, both stamped <when> (a GNU date expression, default now). <entry>: the entrypoint (default cli; - leaves the field out)'
    test -n "$when"; or set when now
    test -n "$entry"; or set entry cli
    set -l ts (date -u -d "$when" +%Y-%m-%dT%H:%M:%S.000Z)
    set -l ep "\"entrypoint\":\"$entry\","
    test "$entry" = -; and set ep ''
    printf '{"type":"user","message":{"role":"user","content":"hello"},"timestamp":"%s",%s"cwd":"%s"}\n' $ts "$ep" $cwd
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"hi"}]},"timestamp":"%s"}\n' $ts
end
function __tcg_conv --argument-names file cwd when entry --description 'write <file> as __tcg_conv_lines <cwd> <when> <entry> and set its mtime to <when>, so a fixture'"'"'s date and mtime agree unless a test moves one'
    test -n "$when"; or set when now
    __tcg_conv_lines $cwd "$when" $entry > $file
    touch -d "$when" $file
end
```

Erase both with `functions -e` after their last use in the file (Task 3 adds later uses; put the erase at the end of the last block that uses them and move it when Task 3 lands).

- [ ] **Step 2: Convert every transcript fixture to the helper**

Each `printf '{"cwd":…}' > …/x.jsonl` (with or without `"entrypoint"`) followed by an optional `touch -d '<when>'` becomes one `__tcg_conv <file> <cwd> '<when>' <entry>` call: `<entry>` is the fixture's entrypoint, or `-` where the fixture had no `entrypoint` field; `<when>` is the `touch -d` value, or omitted. Sites (line numbers as of the base commit): 9793–9797, 9806, 9842–9856, 9888–9893, 9913–9916, 9924–9926, 9940–9945, 10013–10016, the three in the inactive/older app block, 10437, 10620–10621, 10718, 10778, 10961, 10978. Find any others with `grep -n '"cwd":' tests/test-tmux-categorize.fish`.

Two fixtures need care:
- 9793 keeps its property "cwd read past a non-cwd first line": `begin; printf '{"type":"summary"}\n'; __tcg_conv_lines /tmp/tcz-proj-a-$fish_pid '2 hours ago' -; end > $pj/-a/s1.jsonl`, then `touch -d '2 hours ago' $pj/-a/s1.jsonl`.
- 9842: the same shape for `-mixed/old.jsonl` (a summary line, then the conversation, entry `cli`, 3 hours ago).

Headless and GUI fixtures (`sdk-cli`, `sdk-py`, `claude-desktop`, `claude-vscode`) go through the helper too, with their entrypoint: they hold a typed prompt, so only the entrypoint excludes them.

Do not change any assertion in this step. With the old code these fixtures still produce the same rows (the first `cwd` line and the mtimes are unchanged).

- [ ] **Step 3: Write the new assertions**

Update the three header assertions to v3 (lines ~9804, ~9881, ~9902: the strings `# tmux-lives projects v2` → `# tmux-lives projects v3`, "v2 header" → "v3 header" in descriptions). In the "cache without the header is discarded" block, make the stale cache a real v2 one — its first line the v2 header:

```fish
printf '# tmux-lives projects v2\n' > $tmux_lives_project_cache
printf '%s\t%s\t%s\t%s\n' $pj/-old1 $dvm1 $dvm1 $dv/wrong >> $tmux_lives_project_cache
printf '%s\t%s\t%s\t%s\n' $pj/-old2 $dvm2 $dvm2 $dv/wrong >> $tmux_lives_project_cache
printf '%s\t%s\t%s\t%s\n' $pj/-old3 $dvm3 $dvm3 $dv/wrong >> $tmux_lives_project_cache
```

with the assertion's description "a v2 cache is discarded whole, even rows whose key matches" (rewrite the comment above it: the 3-field row is gone, the header is what is tested).

Rename the model assertion "a project row carries its transcript mtime" to "a project row carries its conversation's date" (its expectation, `path mtime` of the fixture, still holds: the helper sets both).

Add a new block after the dangling-symlink block (before its `rm -rf $pj $dv`), reusing `$pj` and `$dv`:

```fish
# --- chooser v4: a project needs a typed prompt, and is dated by its last turn ---
rm -rf $pj; rm -f $tmux_lives_project_cache
set -l tpts (date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%S.000Z)
set -l tpnames str img meta cmd intr tool note reply
function __tcg_tp --argument-names name line --description 'fixture <name>: a transcript whose first line carries the cwd and whose only other line is <line>'
    mkdir -p $tmux_lives_claude_projects_dir/-$name $__tcg_tp_root/$name
    printf '{"type":"system","entrypoint":"cli","cwd":"%s/%s"}\n%s\n' $__tcg_tp_root $name $line > $tmux_lives_claude_projects_dir/-$name/s.jsonl
end
set -g __tcg_tp_root $dv/tp
__tcg_tp str '{"type":"user","message":{"role":"user","content":"fix the bug"},"timestamp":"'$tpts'"}'
__tcg_tp img '{"type":"user","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","data":"AAAA"}},{"type":"text","text":"what is this"}]},"timestamp":"'$tpts'"}'
__tcg_tp meta '{"type":"user","message":{"role":"user","content":"a skill body"},"isMeta":true,"timestamp":"'$tpts'"}'
__tcg_tp cmd '{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"},"timestamp":"'$tpts'"}'
__tcg_tp intr '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]},"timestamp":"'$tpts'"}'
__tcg_tp tool '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"plain words"}]},"timestamp":"'$tpts'"}'
__tcg_tp note '{"type":"user","message":{"role":"user","content":"<task-notification>done</task-notification>"},"timestamp":"'$tpts'"}'
__tcg_tp reply '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"plain words"}]},"timestamp":"'$tpts'"}'
set -l tprows (__tcz_claude_projects)
set -l tpfolders (string split -f1 \t -- $tprows)
set -l tplisted
for n in $tpnames
    set -a tplisted (contains -- $dv/tp/$n $tpfolders; and echo 1; or echo 0)
end
set -l tpcached (string match -v -- '#*' < $tmux_lives_project_cache | count)
t "discovery v4: a typed prompt makes a project -- a string, or a list with text and an image; a meta line, a slash command, an interrupt, a tool result, a notification or a reply alone do not (str img meta cmd intr tool note reply; all 8 directories read)" "1 1 0 0 0 0 0 0|8" "$tplisted|$tpcached"
functions -e __tcg_tp; set -e __tcg_tp_root

# The date is the last turn's timestamp, whatever the file's mtime; the mtime when no line has one.
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-date $pj/-nots $pj/-two $pj/-cap $dv/date $dv/nots $dv/win $dv/lose $dv/cap
set -l dtw3 (date -u -d '3 days ago' +%Y-%m-%dT%H:%M:%SZ)
set -l dtw1 (date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%SZ)
set -l dtw5 (date -u -d '5 days ago' +%Y-%m-%dT%H:%M:%SZ)
__tcg_conv $pj/-date/s.jsonl $dv/date $dtw3
touch $pj/-date/s.jsonl                                    # a resume rewrote the file
printf '{"type":"user","message":{"role":"user","content":"hello"},"entrypoint":"cli","cwd":"%s/nots"}\n' $dv > $pj/-nots/s.jsonl
touch -d '2 days ago' $pj/-nots/s.jsonl
__tcg_conv $pj/-two/a.jsonl $dv/win $dtw1
__tcg_conv $pj/-two/b.jsonl $dv/lose $dtw5
touch $pj/-two/b.jsonl                                     # the older conversation has the newer mtime
printf '{"type":"user","message":{"role":"user","content":"hello"},"timestamp":"%s","entrypoint":"cli","cwd":"%s/cap"}\n{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","input":{"timestamp":"2099-01-01T00:00:00.000Z"}}]},"timestamp":"%s"}\n' $dtw5 $dv $dtw5 > $pj/-cap/s.jsonl
touch -d '2 hours ago' $pj/-cap/s.jsonl
set -l dtrows (__tcz_claude_projects)
set -l dtgot
for d in date nots win lose cap
    set -l r (string match -- "$dv/$d"\t'*' $dtrows | string split -f2 \t)
    set -a dtgot "$d:$r"
end
set -l dtwant "date:"(date -u -d $dtw3 +%s) "nots:"(path mtime -- $pj/-nots/s.jsonl) "win:"(date -u -d $dtw1 +%s) "lose:" "cap:"(path mtime -- $pj/-cap/s.jsonl)
t "discovery v4: dated by the last turn, not the mtime (date); by the mtime with no timestamp (nots); a directory's newest-dated conversation wins over a newer-mtime one (win, lose); a date never post-dates its file (cap)" "$dtwant" "$dtgot"

# The epoch arithmetic agrees with date(1) on leap days and year ends. Each file is touched ten days
# past its timestamp, so the never-post-dates rule cannot hide a date that came out too late.
rm -rf $pj; rm -f $tmux_lives_project_cache
set -l epgot; set -l epwant
set -l i 0
for ts in 2024-02-29T23:59:59Z 2025-01-01T00:00:00Z 2025-12-31T23:59:59Z 2026-03-01T00:00:00Z 2000-02-29T12:00:01Z
    set i (math $i + 1)
    mkdir -p $pj/-ep$i $dv/ep$i
    __tcg_conv $pj/-ep$i/s.jsonl $dv/ep$i $ts
    set -l e (date -u -d $ts +%s)
    touch -d @(math $e + 864000) $pj/-ep$i/s.jsonl
    set -a epwant "$dv/ep$i:$e"
end
for r in (__tcz_claude_projects)
    set -a epgot (string replace \t : -- $r)
end
t "discovery v4: timestamps become epoch seconds as date(1) computes them (a leap day, both year ends, the day after February, a century leap day)" "$(printf '%s\n' $epwant | sort)" "$(printf '%s\n' $epgot | sort)"
```

Note on the `cap` fixture: its assistant line's first `"timestamp":"` is the nested 2099 one, so an implementation without the rule dates the row in 2099.

- [ ] **Step 4: Run the suite and confirm the new assertions fail**

Run: `fish tests/test-tmux-categorize.fish > /tmp/tcz-t2-red.log 2>&1` (timeout 600000), then `grep -E '^FAIL' /tmp/tcz-t2-red.log`.
Expected FAIL: the three v3 header assertions (v2 written), the v2-cache-discarded assertion (rows reused), "a typed prompt makes a project" (all 8 listed: `1 1 1 1 1 1 1 1|8`), "dated by the last turn" (`date:` and `cap:` carry mtimes, `win:` is empty and `lose:` is set). The epoch assertion fails on its dates (mtimes ten days late). Everything converted in Step 2 still passes: if a converted fixture fails here, the conversion changed its meaning — fix the conversion, not the assertion.

- [ ] **Step 5: Discovery**

In `functions/tmux-categorize.fish`:

```fish
# The discovery cache's first line. A cache without it is ignored whole: its rows mean something else.
set -g __tcz_proj_cache_head '# tmux-lives projects v3'
```

`__tcz_claude_projects` — description: `'lines "folder\tdate" (epoch seconds), newest first: one per existing Claude project. A directory counts through its interactive conversations ("entrypoint":"cli", or none in older files) that hold a typed prompt; its date is the newest last turn among them, its folder that conversation'"'"'s cwd, mapped by __tcz_claude_project_of. Cached in __tcz_claude_project_cache; a directory is re-read only when its newest transcript changed. Never fails over a cache write.'`

Rename the parallel lists `cias`→`cdates`, `dias`→`ddates`, `umtimes`→`udates` and the local `ia`→`date` throughout the function, and the cache comment to: `# Rows: dir, its newest transcript's mtime (the key), the directory's date, that conversation's cwd.`

The transcript pairing loop collects awk's arguments as it goes (replacing the `files`/`mtimes` loop and the `key` computation):

```fish
        # Pair each transcript with its mtime as it is read: `path mtime` prints nothing for a
        # dangling symlink or a file that just vanished, which would shift two parallel lists.
        set -l pairs; set -l key ''
        for f in $dir/*.jsonl
            set -l m (path mtime -- $f)
            test -n "$m"; or continue
            set -a pairs $m $f
            if test -z "$key"; or test "$m" -gt "$key"
                set key $m
            end
        end
        test -n "$key"; or continue
```

The cache-miss branch (replacing the awk call and the `for hit in $hits` loop):

```fish
            set changed 1
            # The only fork here: one awk reads this directory's transcripts, newest mtime first, and
            # prints "date\tcwd" for the dated conversation that is newest. getline, not awk's main
            # loop: a file that cannot be read is skipped, where the main loop would abort the run.
            set -l hit (awk '
                # "YYYY-MM-DDTHH:MM:SS" (UTC) -> epoch seconds: days from civil, for an awk with no mktime
                function epoch(ts,    y, m, d, era, yoe, doy, doe) {
                    y = substr(ts, 1, 4) + 0; m = substr(ts, 6, 2) + 0; d = substr(ts, 9, 2) + 0
                    if (m <= 2) y--
                    era = int(y / 400); yoe = y - era * 400
                    doy = int((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5) + d - 1
                    doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
                    return (era * 146097 + doe - 719468) * 86400 + substr(ts, 12, 2) * 3600 + substr(ts, 15, 2) * 60 + substr(ts, 18, 2)
                }
                BEGIN {
                    n = int((ARGC - 1) / 2); best = -1; bestcwd = ""
                    for (k = 0; k < n; k++) {
                        # The unread file with the newest mtime; a date is never later than its
                        # file, so once a file is older than the best date the rest cannot win.
                        bi = 0
                        for (i = 1; i < ARGC; i += 2) if (!(i in done) && (bi == 0 || ARGV[i] + 0 > ARGV[bi] + 0)) bi = i
                        done[bi] = 1; mt = ARGV[bi] + 0; f = ARGV[bi + 1]
                        if (mt < best) break
                        cwd = ""; typed = 0; last = ""
                        while ((getline line < f) > 0) {
                            if (cwd == "" && index(line, "\"cwd\":\"")) {
                                e = ""
                                if (match(line, /"entrypoint":"[^"]*"/)) e = substr(line, RSTART + 14, RLENGTH - 15)
                                if (e != "" && e != "cli") break
                                match(line, /"cwd":"[^"]*"/)
                                cwd = substr(line, RSTART + 7, RLENGTH - 8)
                            }
                            u = index(line, "\"type\":\"user\"")
                            if (!u && !index(line, "\"type\":\"assistant\"")) continue
                            if (match(line, /"timestamp":"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/)) {
                                ts = substr(line, RSTART + 13, 19)
                                if (ts > last) last = ts
                            }
                            # A typed prompt: not meta, its text (a string, or a list text item beside no
                            # tool result) opening with neither a wrapper tag nor an interrupt notice.
                            if (typed || !u || index(line, "\"isMeta\":true")) continue
                            p = index(line, "\"message\":{\"role\":\"user\",\"content\":")
                            if (!p) continue
                            rest = substr(line, p + 35)
                            if (substr(rest, 1, 1) == "[") {
                                if (index(rest, "\"type\":\"tool_result\"")) continue
                                q = index(rest, "\"type\":\"text\",\"text\":\"")
                                if (!q) continue
                                rest = substr(rest, q + 21)
                            }
                            if (substr(rest, 1, 1) != "\"") continue
                            if (substr(rest, 2, 1) != "<" && substr(rest, 2, 20) != "[Request interrupted") typed = 1
                        }
                        close(f)
                        if (cwd == "" || !typed) continue
                        when = (last == "") ? mt : epoch(last)
                        if (when > mt) when = mt
                        if (when > best) { best = when; bestcwd = cwd }
                    }
                    if (best >= 0) print best "\t" bestcwd
                }' $pairs)
            if test -n "$hit"
                set -l h (string split -m 1 $TAB -- $hit)
                set date $h[1]; set cwd "$h[2]"
            end
```

This program was validated before the plan was written: its epochs match `date` under gawk, `gawk --posix`, `gawk --traditional` and mawk, and on rocket's 34 real directories it agrees with a JSON-parsing reference on 33 (the 34th differs only because the reference demanded a top-level `cwd` key, which the old code never did). It contains no apostrophe, so it sits in the single-quoted fish string as it is; `\"` reaches awk unchanged, as in the program it replaces.

In `__tcz_landing_model`, the comment on the `pf`/`pm`/`pa` locals becomes `# each listed project's folder, date and age`.

- [ ] **Step 6: Run the suite**

Run: `fish tests/test-tmux-categorize.fish > /tmp/tcz-t2.log 2>&1` (timeout 600000), then `grep -E '^FAIL' /tmp/tcz-t2.log; grep -c 'ALL PASS' /tmp/tcz-t2.log`.
Expected: no `FAIL`, `ALL PASS` present. Also run the popup suite in both modes (it builds no transcripts; it must be untouched).

The discovery awk-count assertion ("one awk per directory read cold, none warm … `5 0`") must still hold unchanged: one awk per changed directory.

- [ ] **Step 7: Commit**

```bash
git add functions/tmux-categorize.fish tests/test-tmux-categorize.fish
git commit -m "feat(landing): discovery counts a project only through a typed prompt and dates it by its last turn -- cache v3"
```

---

### Task 3: `x` hides a gray row; notices; the pointer after a kill

**Files:**
- Modify: `functions/tmux-categorize.fish` — new `__tcz_proj_hidden_head`, `__tcz_claude_project_hidden`, `__tcz_write_file`, `__tcz_hidden_read`, `__tcz_landing_hide`, `__tcz_landing_confirm`; `__tcz_claude_projects` (its cache write, the hidden filter); `__tcz_landing_paint` (the notice, the `x` label); `__tcz_landing` (`case kill`, the notice's life)
- Test: `tests/test-tmux-popup.fish` (paint), `tests/test-tmux-categorize.fish` (hidden unit block, app blocks)

**Interfaces:**
- Consumes: Task 1's model (`--all` lists every listable idle project as `folder\t<group>\t0\t<date>\t…`; categories `inactive`, `older`), Task 2's `__tcg_conv` and dated discovery rows.
- Produces: `__tcz_claude_project_hidden` (path), `__tcz_landing_hide <"folder\tdate"...>`, `__tcz_landing_confirm <what>` (true on y/Y), the global `__tcz_lp_note` (text shown on row 2 in place of the legend; empty = the legend).

- [ ] **Step 1: Popup suite — the notice and the `x` label**

In `tests/test-tmux-popup.fish`, inside the paint block that uses `BM` (before its `functions -e __tcp_cell`), add:

```fish
# A notice takes the legend's place until it is cleared; it is part of the paint key.
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
set -g __tcz_lp_note 'killed cp'
__tcz_landing_paint 0 30 100 0 landing '' -- $BM > /dev/null
set -l nt1 (string match -q -- (printf '\e[1;38;5;208m  killed cp\e[0m')'*' $__tcz_pe_prev[2]; and echo 1; or echo 0)
set -l nt1b (string match -q -- '*LANDING*' (vis $__tcz_pe_prev[2]); and echo 0; or echo 1)
set -g __tcz_lp_note ''
__tcz_landing_paint 0 30 100 0 landing '' -- $BM > /dev/null
set -l nt2rc $status
set -l nt2 (string match -q -- ' LANDING  ↑↓ move*' (vis $__tcz_pe_prev[2]); and echo 1; or echo 0)
t "paint v4: a notice replaces the badge and legend on row 2, bold orange; cleared, the same frame repaints with the legend" "1 1 0 1" "$nt1 $nt1b $nt2rc $nt2"
# x says what it does on the selected row: hide on a gray row, kill on a live one.
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
__tcz_landing_paint 0 30 100 0 landing '' -- $BM > /dev/null
set -l xl1 (vis $__tcz_pe_prev[2])
__tcz_landing_paint 3 30 100 0 landing '' -- $BM > /dev/null
set -l xl2 (vis $__tcz_pe_prev[2])
t "paint v4: the legend reads x kill on a live row and x hide on a project row" "1 0 0 1" "$(string match -q -- '*x kill*' $xl1; and echo 1; or echo 0) $(string match -q -- '*x hide*' $xl1; and echo 1; or echo 0) $(string match -q -- '*x kill*' $xl2; and echo 1; or echo 0) $(string match -q -- '*x hide*' $xl2; and echo 1; or echo 0)"
set -e __tcz_lp_note
```

(`BM` after Task 1 is `g1`, `g2`, `cp`, `pi`: row index 0 is live, 3 is the project.)

- [ ] **Step 2: Categorize suite — hidden projects (filesystem only)**

Add after Task 2's epoch block (before the `rm -rf $pj $dv`):

```fish
# --- chooser v4: hidden projects ---
rm -rf $pj; rm -f $tmux_lives_project_cache
set -l hfile (__tcz_claude_project_hidden)
rm -f $hfile
mkdir -p $pj/-ha $pj/-hb $dv/ha $dv/hb
set -l hw (date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)
__tcg_conv $pj/-ha/s.jsonl $dv/ha $hw
__tcg_conv $pj/-hb/s.jsonl $dv/hb $hw
set -l hrows (__tcz_claude_projects)
set -l harow (string match -- "$dv/ha"\t'*' $hrows)
__tcz_landing_hide $harow
__tcz_landing_hide $harow
set -l hafter (__tcz_claude_projects | string split -f1 \t)
set -l hlines (cat $hfile)
t "hidden: the file sits beside the cache, named after it" (string replace -r -- '\.tsv$' -hidden.tsv $tmux_lives_project_cache) "$hfile"
t "hidden: a hidden project is left out and the other stays; the file is its header and one row (hiding twice adds none)" "$dv/hb|# tmux-lives hidden v1|$harow|2" "$hafter|$hlines[1]|$hlines[2]|$(count $hlines)"
# A newer conversation there shows it again, and its row leaves the file.
__tcg_conv $pj/-ha/s2.jsonl $dv/ha now
set -l hback (__tcz_claude_projects | string split -f1 \t | sort | string join ' ')
set -l hleft (string match -v -- '#*' < $hfile | count)
t "hidden: a newer conversation shows the project again and its row leaves the file" "$dv/ha $dv/hb|0" "$hback|$hleft"
# With nothing discovered the file is left alone; a hidden project whose folder is gone leaves it.
__tcz_landing_hide (string match -- "$dv/hb"\t'*' (__tcz_claude_projects))
set -l hsave $tmux_lives_claude_projects_dir
set -g tmux_lives_claude_projects_dir $dv/no-such-root
__tcz_claude_projects >/dev/null
set -g tmux_lives_claude_projects_dir $hsave
set -l hkept (string match -v -- '#*' < $hfile | count)
rm -rf $dv/hb
__tcz_claude_projects >/dev/null
set -l hgone (string match -v -- '#*' < $hfile | count)
t "hidden: with nothing discovered the file is left alone; a hidden project whose folder is gone leaves it" "1 0" "$hkept $hgone"
rm -f $hfile
```

(The no-such-root call rewrites the cache as empty; the next call re-reads everything. That is fine here.)

- [ ] **Step 3: Categorize suite — the app**

(a) In the inactive/older app block (Task 1's rewrite), replace the part from `# x on the older row has no session to kill` through the block's last assertion with:

```fish
# The legend says x hides here; x on the older row asks first, n keeps it.
set -l olleg (__tcg_screen_has "=$ola:" '*x hide*' 10; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" x
set -l olask (__tcg_screen_has "=$ola:" '*hide 1 older project ?  (y/n)*' 30; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" n
set -l olkeep (__tcg_screen_has "=$ola:" '*▐ ▸ older (1)*' 30; and echo 1; or echo 0)
t "app v4: on a gray row the legend reads x hide; x on the older row asks, naming how many; n keeps it" "1 1 1" "$olleg $olask $olkeep"
command tmux -L $sock send-keys -t "=$ola:" Enter
set -l olshow (__tcg_screen_has "=$ola:" '*▐ ph · *' 30; and echo 1; or echo 0)
set -l olgone (__tcg_screen_has "=$ola:" '*older (1)*' 1; and echo 0; or echo 1)
set -l olon (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
t "app: Enter on the older row reveals it, pointer on it (the first row the reveal added, between two visible projects), the row gone, the tab still on its landing" "1 1 $ola" "$olshow $olgone $olon"
# x on a project row hides it at once: the row goes, row 2 says so until the next key, the file holds it.
command tmux -L $sock send-keys -t "=$ola:" x
set -l olhid2 0
for i in (seq 30)
    command tmux -L $sock capture-pane -p -t "=$ola:" | string match -q -- '*ph · *'; or begin; set olhid2 1; break; end
    sleep 0.1
end
set -l olnote (command tmux -L $sock capture-pane -p -t "=$ola:")[2]
set -l olhf (__tcz_claude_project_hidden)
set -l olfile (string match -- "$olhome/workspace/ph"\t'*' < $olhf | count)
command tmux -L $sock send-keys -t "=$ola:" j
set -l olback 0
for i in (seq 30)
    set -l r2 (command tmux -L $sock capture-pane -p -t "=$ola:")[2]
    string match -q -- ' LANDING *' "$r2"; and begin; set olback 1; break; end
    sleep 0.1
end
t "app v4: x on a project row hides it with no question -- the row goes, row 2 reads hid <name>, the hidden file holds its folder, and the next key brings the legend back" "1 1 1 1" "$olhid2 $(string match -q -- '  hid ph*' "$olnote"; and echo 1; or echo 0) $olfile $olback"
```

and add `$olhf` to that block's final `rm -rf`.

(b) Two new blocks after the "x on a live claude row" block:

```fish
# x on the inactive row asks before hiding everything behind it; y hides them and says so.
fresh_server
set -l pj $tmux_lives_claude_projects_dir
set -l ih /tmp/tcz-ih-$fish_pid
set -l ihf (__tcz_claude_project_hidden)
rm -rf $pj $ih; rm -f $tmux_lives_project_cache $ihf
mkdir -p $pj/-i1 $pj/-i2 $ih/i1 $ih/i2
__tcg_conv $pj/-i1/s.jsonl $ih/i1 '1 hour ago'
__tcg_conv $pj/-i2/s.jsonl $ih/i2 '30 days ago'
set -l iha (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$iha" /dev/null >/dev/null 2>&1 &
set -l ihpids (jobs -p)
__tcg_client_on $iha >/dev/null
__tcg_ready "=$iha:" '*d detach*'
command tmux -L $sock send-keys -t "=$iha:" k
__tcg_screen_has "=$iha:" '*▐ ▸ inactive (2)*' 20 >/dev/null
command tmux -L $sock send-keys -t "=$iha:" x
set -l ihask (__tcg_screen_has "=$iha:" '*hide all 2 inactive projects ?  (y/n)*' 30; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$iha:" y
set -l ihgone 0
for i in (seq 30)
    command tmux -L $sock capture-pane -p -t "=$iha:" | string match -q -- '*inactive (*'; or begin; set ihgone 1; break; end
    sleep 0.1
end
set -l ihnote (command tmux -L $sock capture-pane -p -t "=$iha:")[2]
set -l ihrows (string match -v -- '#*' < $ihf | count)
t "app v4: x on the inactive row asks, naming how many; y hides the recent and the old ones alike, the row goes and row 2 says so" "1 1 1 2" "$ihask $ihgone $(string match -q -- '  hid all 2 inactive projects*' "$ihnote"; and echo 1; or echo 0) $ihrows"
for p in $ihpids; kill $p 2>/dev/null; end
rm -rf $pj $ih $tmux_lives_project_cache $ihf
cleanup

# After a kill the pointer goes to a live neighbor, not to the gray row that slides into its place.
# The list is [0, <two live claude sessions>, ▸ inactive (1)]: the last live row is killed, so the row after it
# is gray and the pointer must go to the live row before it.
fresh_server
set -l pj $tmux_lives_claude_projects_dir
set -l kn /tmp/tcz-kn-$fish_pid
rm -rf $pj $kn; rm -f $tmux_lives_project_cache
mkdir -p $pj/-kn $kn/proj
__tcg_conv $pj/-kn/s.jsonl $kn/proj '1 hour ago'
command tmux -L $sock new-session -d -s ka -c /tmp "$shimdir/claude --name ka"
command tmux -L $sock new-session -d -s kb -c /tmp "$shimdir/claude --name kb"
set -l kna (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$kna" /dev/null >/dev/null 2>&1 &
set -l knpids (jobs -p)
__tcg_client_on $kna >/dev/null
__tcg_ready "=$kna:" '*d detach*'
command tmux -L $sock send-keys -t "=$kna:" k
__tcg_screen_has "=$kna:" '*▐ ▸ inactive (1)*' 20 >/dev/null
command tmux -L $sock send-keys -t "=$kna:" k
set -l knlast ''
for i in (seq 20)
    set knlast (command tmux -L $sock capture-pane -p -t "=$kna:" | string match -rg '▐ (k[ab])\b')
    test -n "$knlast"; and break
    sleep 0.1
end
set -l knother ka
test "$knlast" = ka; and set knother kb
command tmux -L $sock send-keys -t "=$kna:" x
__tcg_screen_has "=$kna:" "*kill $knlast ?*" 30 >/dev/null
command tmux -L $sock send-keys -t "=$kna:" y
set -l knptr (__tcg_screen_has "=$kna:" "*▐ $knother*" 40; and echo 1; or echo 0)
set -l knnote (command tmux -L $sock capture-pane -p -t "=$kna:")[2]
set -l kndead (command tmux -L $sock has-session -t "=$knlast" 2>/dev/null; and echo 0; or echo 1)
command tmux -L $sock send-keys -t "=$kna:" j
set -l knback 0
for i in (seq 30)
    set -l r2 (command tmux -L $sock capture-pane -p -t "=$kna:")[2]
    string match -q -- ' LANDING *' "$r2"; and begin; set knback 1; break; end
    sleep 0.1
end
t "app v4: killing the last live claude row -- the session is gone, the pointer is on the live row before it (not on the inactive row), row 2 reads killed <name>, and the next key brings the legend back" "1 1 1 1 1" "$(test -n "$knlast"; and echo 1; or echo 0) $kndead $knptr $(string match -q -- "  killed $knlast*" "$knnote"; and echo 1; or echo 0) $knback"
for p in $knpids; kill $p 2>/dev/null; end
rm -rf $pj $kn $tmux_lives_project_cache
cleanup
```

(c) The real-cache bracket at the end of the suite (`__tcg_proj_leaks`, line ~11760): add one assertion that the REAL hidden file (seams unset, as that block already does) holds no row whose folder matches this run's fixture prefixes — reuse the block's own fixture regex on each row's FIRST field. Prove the check can see a leak without touching the real file: run the same check over a scratch copy that carries a planted row, and expect it to report one. Follow the block's existing shape.

Move the `functions -e __tcg_conv __tcg_conv_lines` line to after the last block that uses them.

- [ ] **Step 4: Run both suites and confirm the new assertions fail**

Run the popup suite (seconds) and `fish tests/test-tmux-categorize.fish > /tmp/tcz-t3-red.log 2>&1` (timeout 600000); `grep -E '^FAIL' /tmp/tcz-t3-red.log`.
Expected FAIL: both `paint v4` assertions; the `hidden:` assertions (the statements calling the undefined `__tcz_claude_project_hidden` / `__tcz_landing_hide` abort; confirm FAIL lines still print for the assertions, since each value is captured first); the `app v4` assertions of this task ("on a gray row the legend reads x hide", "x on a project row hides", "x on the inactive row", "killing the last live claude row" — pointer on the inactive row, no notice). If any passes, it is vacuous: fix it before going on.

- [ ] **Step 5: The hidden file and the one atomic write**

In `functions/tmux-categorize.fish`, after `__tcz_claude_project_cache`:

```fish
function __tcz_claude_project_hidden --description 'pure: path to the hidden-projects FILE, beside the discovery cache: the cache path with .tsv replaced by -hidden.tsv, so the cache'"'"'s seam moves both'
    string replace -r -- '(\.tsv)?$' -hidden.tsv (__tcz_claude_project_cache)
end
```

beside `__tcz_proj_cache_head`:

```fish
# The hidden-projects file's first line; a file without it is ignored whole.
set -g __tcz_proj_hidden_head '# tmux-lives hidden v1'
```

and before `__tcz_claude_projects`:

```fish
function __tcz_write_file --argument-names file --description '__tcz_write_file <file> <lines...>: replace <file> with <lines> through a temp beside it and a rename, then sweep the file'"'"'s stray temps (a writer killed between the two leaves one). Never fails: a write that cannot happen is skipped.'
    set -l dir (path dirname -- $file)
    test -d "$dir"; or mkdir -p "$dir" 2>/dev/null
    # Temps are named after the file, so the sweep can only ever touch its own leftovers.
    set -l tmp (mktemp "$file.XXXXXX" 2>/dev/null)
    test -n "$tmp"; or return 0
    printf '%s\n' $argv[2..] > $tmp
    if mv $tmp "$file" 2>/dev/null
        set -l strays $file.*       # a glob in `set`: no match is no error
        set strays (string match -er '\.[A-Za-z0-9]{6}$' -- $strays)
        test (count $strays) -gt 0; and rm -f -- $strays
    end
    return 0
end

function __tcz_hidden_read --description 'lines "folder\tdate": the projects hidden with x (__tcz_claude_project_hidden); nothing when the file is missing or lacks its header'
    set -l file (__tcz_claude_project_hidden)
    test -r "$file"; or return 0
    set -l head 1
    while read -l line
        if test $head -eq 1
            test "$line" = "$__tcz_proj_hidden_head"; or return 0
            set head 0
            continue
        end
        string match -qr '^[^\t]+\t[0-9]+$' -- $line; and echo $line
    end < $file
end

function __tcz_landing_hide --description '__tcz_landing_hide <"folder\tdate"...>: hide these projects from discovery until a conversation newer than <date> exists there; a folder already hidden takes the new date'
    set -l TAB (printf '\t')
    set -l folders (string split -f1 $TAB -- $argv)
    set -l keep
    for line in (__tcz_hidden_read)
        contains -- (string split -f1 $TAB -- $line) $folders; or set -a keep $line
    end
    __tcz_write_file (__tcz_claude_project_hidden) $__tcz_proj_hidden_head $keep $argv
end
```

In `__tcz_claude_projects`, the cache write becomes one call (delete the `mkdir`, `mktemp`, `mv` and sweep lines and their comment):

```fish
    if test "$changed" = 1
        set -l lines $__tcz_proj_cache_head
        set -l i 0
        for d in $ddirs
            set i (math $i + 1)
            set -a lines (printf '%s\t%s\t%s\t%s' $d $dkeys[$i] "$ddates[$i]" "$dcwds[$i]")
        end
        __tcz_write_file $cache $lines
    end
```

and after the dedupe loop, replacing the `test (count $ufolders) -gt 0; or return` line:

```fish
    test (count $ufolders) -gt 0; or return
    # A hidden project stays out until a newer conversation exists there. A row whose project has
    # one, or was not discovered at all (its folder is gone), leaves the file.
    set -l hidden (__tcz_hidden_read)
    set -l hkeep
    for line in $hidden
        set -l h (string split -m 1 $TAB -- $line)
        set -l j (contains -i -- "$h[1]" $ufolders)
        test -n "$j"; or continue
        test "$udates[$j]" -gt "$h[2]"; and continue
        set -e ufolders[$j]; set -e udates[$j]
        set -a hkeep $line
    end
    test (count $hkeep) -eq (count $hidden); or __tcz_write_file (__tcz_claude_project_hidden) $__tcz_proj_hidden_head $hkeep
    test (count $ufolders) -gt 0; or return
```

Add to the function's description: "A project hidden with x is left out until it has a newer conversation." (keep the whole under ~400 characters; trim elsewhere if needed).

The existing "stray temp sweep" test (line ~10974) must keep passing unchanged: it now exercises `__tcz_write_file` through the cache write.

- [ ] **Step 6: The notice, the confirm, the keys**

`__tcz_landing_paint`:
- the key gains the notice: `set -l key (string join \n -- $sel $rows $cols $hold "$mode" "$current" "$__tcz_lp_note" $model $cap | string collect)`;
- the legend's keys, and the notice:

```fish
    # x hides on a gray row and kills on a live one.
    set -l xdo kill
    contains -- "$f[2]" $__tcz_landing_idle_categories; and set xdo hide
    set -l keys '↑↓' move '⏎' open n new r resume x $xdo d detach
```

```fish
    set -l legend (printf '\e[1;7;38;5;%sm %s \e[0m' $mc $badge)(__tcz_legend_row 10 $keys)
    # A notice (killed, hid) takes the badge and legend's place until the next key.
    test -n "$__tcz_lp_note"; and set legend (printf '\e[1;38;5;208m  %s\e[0m' "$__tcz_lp_note")
```

- its description gains: "A notice in __tcz_lp_note replaces the badge and legend." (trim to stay under ~400 characters).

A helper before `__tcz_landing`:

```fish
function __tcz_landing_confirm --argument-names what --description 'ask "<what> ?  (y/n)" on the legend'"'"'s row and read one key: true on y or Y. Sets __tcz_pe_force: the prompt overwrote the legend, so the next paint is a full one.'
    printf '\e[2;1H\e[K\e[1;38;5;208m  %s ?  (y/n)\e[0m' "$what"
    set -g __tcz_pe_force 1
    stty min 1 time 0 2>/dev/null
    set -l ans ''
    dd bs=1 count=1 2>/dev/null | od -An -tx1 | string trim | read ans
    test "$ans" = 79; or test "$ans" = 59
end
```

`__tcz_landing`:
- beside `set -e __tcz_lp_key` at startup: `set -g __tcz_lp_note ''`;
- just before `switch $tok`:

```fish
        # A notice lasts until the next key.
        contains -- $tok timeout quiet; or set -g __tcz_lp_note ''
```

- `case kill` in full:

```fish
            case kill
                test -n "$row[1]"; or continue
                if contains -- "$row[2]" $__tcz_landing_idle_categories
                    # A gray row: hide what it stands for. A row that stands for many projects asks first.
                    set -l victims; set -l what
                    if contains -- "$row[2]" $__tcz_landing_groups
                        set victims "$row[1]$TAB$row[4]"
                        set what (path basename -- $row[1])
                    else
                        set -l now (date +%s); set -l after (__tcz_landing_older_after)
                        for r in (__tcz_landing_model "$self" --all -- $disc)
                            set -l f (string split -m 4 \t -- $r)
                            contains -- "$f[2]" $__tcz_landing_groups; or continue
                            test "$row[2]" = older; and test (math $now - $f[4]) -le $after; and continue
                            set -a victims "$f[1]$TAB$f[4]"
                        end
                        set -l noun projects
                        test (count $victims) -eq 1; and set noun project
                        set what (count $victims)" older $noun"
                        test "$row[2]" = inactive; and set what "all "(count $victims)" inactive $noun"
                        __tcz_landing_confirm "hide $what"; or set victims
                    end
                    if test (count $victims) -gt 0
                        __tcz_landing_hide $victims
                        set -g __tcz_lp_note "hid $what"
                    end
                    set stale 1; set pass 0
                    continue
                end
                if __tcz_landing_confirm "kill $row[1]"
                    if __tcz_landing_ready
                        # Its tabs land on landing, like any closing session.
                        __tcz_session_close $row[1]
                    else
                        # Landing off: its tabs detach, as __tmux_lives_close does.
                        tmux set-option -t (__tcz_session_target $row[1]) detach-on-destroy on \; kill-session -t "=$row[1]" 2>/dev/null
                    end
                    # The switcher's own session is gone and its client landed or detached: nothing is left to switch.
                    test "$row[1]" = "$current"; and break
                    set -g __tcz_lp_note "killed $row[1]"
                    # The pointer goes to a live neighbor -- the row after, else the one before: the
                    # killed session's project is idle now and would turn up in its place.
                    for i in (math $sel + 2) $sel
                        test $i -ge 1; and test $i -le $n; or continue
                        set -l nb (string split -m 2 \t -- $model[$i])
                        contains -- "$nb[2]" $__tcz_landing_idle_categories; and continue
                        set sel (math $i - 1)
                        break
                    end
                end
                set stale 1; set pass 0
```

How the pointer move works: `sel` is set to the neighbor's index in the OLD model before the refresh; the refresh's own follow-the-row logic (`keep` = that row's target and category) then finds it in the new model.

- [ ] **Step 7: Run both suites**

Run the popup suite in both modes, then `fish tests/test-tmux-categorize.fish > /tmp/tcz-t3.log 2>&1` (timeout 600000); `grep -E '^FAIL' /tmp/tcz-t3.log; grep -c 'ALL PASS' /tmp/tcz-t3.log`.
Expected: no `FAIL`, `ALL PASS`. The existing kill-prompt assertions (`'  kill 0 ?  (y/n)*'` on row 2, the header back after `n`, `x` then `y` kills) must pass unchanged: `__tcz_landing_confirm` prints the same text.

- [ ] **Step 8: Mutation check of this task's guards**

For each mutation: copy `functions/tmux-categorize.fish` to `/tmp` first, apply, run, restore from the copy, and prove byte-identity with `diff`. Never restore with `git checkout`. Mutations 1 and 2 need only the popup suite. For 3–5 apply all three together and run the categorize suite ONCE, then read which assertions failed.
1. Drop `"$__tcz_lp_note"` from the paint key → "paint v4: a notice replaces…" must FAIL (its third field).
2. Make `xdo` always `kill` → "paint v4: the legend reads…" must FAIL.
3. Remove the neighbor loop → "killing the last live claude row" must FAIL on the pointer field only.
4. Change `-gt` to `-ge` in the hidden filter (`test "$udates[$j]" -gt "$h[2]"`) → "hidden: a hidden project is left out" must FAIL.
5. Make the hidden filter keep undiscovered rows (`set -a hkeep $line` before the `or continue` takes effect) → "a hidden project whose folder is gone leaves it" must FAIL.

Report each mutation's result. A mutation that survives means a guard is asleep: fix the test, re-run.

- [ ] **Step 9: Commit**

```bash
git add functions/tmux-categorize.fish tests/test-tmux-popup.fish tests/test-tmux-categorize.fish
git commit -m "feat(landing): x hides a gray row until a newer conversation; a kill or hide says so on the legend's row; after a kill the pointer goes to a live neighbor"
```

---

### Task 4 (controller): fit review, full gate, docs

- [ ] Run the `fit-review` skill on the branch; treat what it changes as a fix wave (re-run the affected suites).
- [ ] Full gate, each mode its own foreground call with `timeout: 600000`, long suites to a log: `for t in tests/test-*.fish; fish $t; end`, then again with `fish --no-config $t`. Expect 9/9 `ALL PASS` in both modes; `test-tmux-install.fish` 963 plain / 962 `--no-config`.
- [ ] Whole-branch review (`superpowers:requesting-code-review`), told to reproduce and mutate rather than read; serialized with the gate (a reviewer that runs fish is CPU load).
- [ ] Docs: the spec's status line (merged commit), `README.md` (the landing section: list order, the inactive row, wrapping, `x hide`), `CLAUDE.md` "Landing session" and "Current state" (prune to stay under 40,000 bytes; `projects.tsv` v3, the hidden file, the three levels), delete this plan, update memory `project_landing_session.md`. The spec's vault copy waits on the vault hold: record `vault publish pending` in the handoff.
- [ ] Merge to `main` and push when green. The user deploys with `fisher update` and smoke-tests on a device (new ShellFish tab; Alt+S).

---

## Self-review notes (for the controller)

- Spec coverage: Layout v4 and wrapping → Task 1; Typed prompt, Date, Cost, cache v3 → Task 2; Hidden, `x hide`, notices, kill pointer, the `x` label → Task 3; box colors and the dropped rail row → Task 1; deferred search and the unmeasured BSD awk → spec only.
- Names used across tasks: `__tcz_landing_model … [--open|--all]`, categories `inactive`/`older`, `__tcg_conv`/`__tcg_conv_lines`, `__tcz_claude_project_hidden`, `__tcz_landing_hide`, `__tcz_landing_confirm`, `__tcz_write_file`, `__tcz_hidden_read`, `__tcz_lp_note`, `__tcz_proj_hidden_head`.
