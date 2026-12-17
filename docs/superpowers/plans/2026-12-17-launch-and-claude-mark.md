# Claude's Own Session, the Bar Contract, Search Keys and the Launch Key — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Only the session Claude ran in is listed as a Claude session; an app's own status-right no longer breaks the bar and an app can show its state there; Tab and Space open the search; backtick opens the user's own app.

**Architecture:** Task 1 adds a session option written by the categorizer's pass and read by the landing model. Task 2 changes the `status-format[0]` string and where `status-right` is installed. Task 3 adds two tokens to the key reader, one action to the landing loop, and one `setup` setting that travels to the app through the fragment, like the landing switch.

**Tech Stack:** fish 4.x, tmux 3.3a; tests are the repo's own `t "<desc>" <expected> "<actual>"` suites.

**Specs:** `docs/superpowers/specs/2026-09-26-landing-session-design.md` — "Which session was Claude's (2026-12-17 …)" under Rulings for v4.1, "Parked sessions (v4.1)", Keys, "Search", "Launch (2026-12-17)", and the Testing bullets "Launch", "The mark", "Search". `docs/superpowers/specs/2026-07-07-neurotto-cli-session-naming-design.md` — Part 5.

## What already exists

Line numbers are `functions/tmux-categorize.fish` at `179c8de` unless another file is named.

- `__tcz_set_claude_opt` (`functions/tmux-categorize.fish:5391`) — called per session by the categorizer's pass (`:938`); finds the session's claude pane and writes `@tmux_lives_claude` only when it changed. The mark goes beside it.
- `__tcz_tmux_load` (`functions/tmux-categorize.fish:270`) — the per-pass memo of session options, with one accessor per field (`__tcz_tmux_sess_claude`, `:322`). The mark is read through it.
- `__tcz_snapshot`'s pane walk (`functions/tmux-categorize.fish:686` on) — has every pane's path and whether it runs claude; it already fills memos as it goes (`__tcz_tmux_activepath`).
- `__tcz_landing_model` (`functions/tmux-categorize.fish:1667` on), with `__tcz_landing_projects_at` and `__tcz_claude_project_of` — decides `parked` from the active pane's folder today.
- `__tmux_dispose_restored` (`conf.d/tmux.fish:99`) — stamps a restored session the save file shows running claude.
- `__tcz_status_format` (`functions/tmux-categorize.fish:619`) and `__tcz_status_identity` (`:581`) — the bar's one format string. `__tcz_status_right_install` (`:609`) and `__tcz_status_right_merge` (`:590`) — put our clock and tick into the global `status-right` without dropping a foreign `#()`.
- `__tcz_popup_readkey` (`functions/tmux-categorize.fish:2548` on) — byte to token; `09` is `tab`, `20` and `60` are `other`.
- `__tcz_landing` — the loop: the type-ahead rule, `case s` (opens the search), the action arm `case enter r n` with its after-action steps, `__tcz_lp_note` for notices, `__tcz_switch` (`:1228`).
- `__tmux_lives_landing_cmd` (`conf.d/tmux-lives-install.fish:2310`) and the landing switch's path to the app: universal, `__tmux_lives_write_fragment`, the fragment's positional arguments (`:45`–`:48`), a global `@option`. `setup launch` follows it.

## New names and files

- No new file.
- `@tmux_lives_claude_ran` (session option) — the project folder Claude ran in. Nothing that exists outlives Claude's exit: `@tmux_lives_claude` is emptied then, and the folder alone cannot tell two sessions apart.
- `@tmux_lives_state` (session option) — an app's state on the bar. `@tmux_lives_name` is the app's name and is also a title and a claim, so state cannot go in it.
- `@tmux_lives_right` (global option) — a copy of our `status-right` content, for a session whose own `status-right` hides it; tmux formats cannot read the global value past a session's override.
- `tmux_lives_launch` (universal), `@tmux_lives_launch` (global option), `setup launch` and its function — the user's app. Named like the landing setting's chain.
- `__tcz_landing_launch` (function) — beside `__tcz_landing_start` and `__tcz_landing_new_shell`, which start other things; this one starts a command that makes its own session and then switches.
- Tokens `space` and `launch` of `__tcz_popup_readkey`.

## Global constraints

- ⛔ Your shell runs inside the user's LIVE tmux, and `TMUX` beats `TMUX_TMPDIR`. Never run a bare `tmux` command: every ad-hoc call names a socket (`command tmux -L <name> -f /dev/null …`). Never `kill-server` without `-L`. Never touch the `default` socket or `neurotest*`. Never run the user's `cli` command or anything in `~/workspace/neurotto`: tests use a stub command.
- Never deploy: do not write under `~/.config/fish`, `~/.tmux.conf`, or set universals outside the suites' own sandbox.
- The Bash tool is zsh: a non-matching glob aborts the command. Never `find /`. Do not put `rm` inside a `bash -c '…'` string (a safety check refuses it).
- Suites: one foreground Bash call each, `timeout: 600000`, output to a log, then `grep -E '^FAIL' <log>` and `tail -3 <log>`. Never a shell `timeout` around a suite, never two at once; if a call is backgrounded, start nothing until its notice, then read the log.
- Plans here have contained defective code and assertions. Every new assertion fails against the pre-change code, or is named a guard and fails under a mutant. If the code disagrees with this plan, the code wins: say so.
- Capture into a variable before `t`. Mutations only in a full-tree scratch copy.
- Read `~/.claude/projects/-home-bitsaver-workspace-tmux-lives/memory/codebase-conventions.md` first. Brief comments, `--description` under ~400 characters, helpers erased after last use, American spelling. `?` is not a glob wildcard in fish 4. Do not edit `CLAUDE.md`, the specs or this plan.
- `test-tmux-tick-calls.fish` pins the tick's tmux call count: the mark must add no call to a steady pass.
- Known flake: `switch: x on the current session closes it the landing way … got [1 1 1 0]` (tmux 3.3a losing a child exit); the two `close: …` ones have the same shape. Rerun the suite alone before ruling.
- Commit messages end with: `Claude-Session: https://claude.ai/code/session_01EPQG3tWAjC1u1c3w9wG9JH`

---

### Task 1: Only the session Claude ran in is parked

**Files:** `functions/tmux-categorize.fish` (the memo, the pane walk, the categorizer's pass, the landing model), `conf.d/tmux.fish` (`__tmux_dispose_restored`), `tests/test-tmux-categorize.fish`, `tests/test-tmux-restore.fish`, `README.md`.

- [ ] **Step 1: Tests first** (model and pass, on the suite's isolated server; `$shimdir/claude` is the fake Claude):
  - A session Claude runs in, after one pass, has `@tmux_lives_claude_ran` = the project folder (a repo's root when Claude runs in a subfolder; the folder itself for a project that is no repo). In a generic folder (`/tmp`) it has none.
  - Claude exits: the option stays after the next pass, and the model lists the session as `parked`.
  - A second session in the same folder that never ran Claude is `general` in the model, both while Claude runs in the first and after it exits. Pre-change it is `parked`: this is the user's bug.
  - Claude starts in the second session: after a pass the second has the mark, the first has none, and once Claude exits the second is `parked` and the first `general`.
  - Two sessions running Claude in one project at once both keep their marks, pass after pass (no flapping).
  - A marked session whose pane moved to another known project, or to `/tmp`, is `general`.
  - A steady pass writes no option: compare the recorded tmux calls of the second and third pass, as the suite's existing dedup tests do.
  - Restore: a session in the save file's claude list is marked with its pane's folder; an idle or plain one is not.
  - The existing v4.1 model fixtures park sessions that never ran Claude: give those sessions the mark (set the option directly), so each assertion keeps its meaning, and keep one unmarked control that goes general.
- [ ] **Step 2: The mark.** In the pane walk, remember the folder of the session's claude pane (first one found) the way `__tcz_tmux_activepath` is remembered. Add the option as one more field at the END of the memo's `list-sessions` format (the fields are positional) with an accessor beside `__tcz_tmux_sess_claude`. In the pass, where `__tcz_set_claude_opt` is called: when the session runs Claude and the folder maps to a project (`__tcz_claude_project_of`), and the mark differs, write it and take the same mark off every other session that has it and runs no Claude. A write makes the memo stale: follow the file's flush-after-write rule or keep the memo right by hand; say which.
- [ ] **Step 3: The model.** A session with no Claude is parked when its mark maps to one of the projects its active pane is in (`__tcz_landing_projects_at`, with the known list as today). The generic-folder check stays. An unmarked session goes general and does not take its project off the idle rows.
- [ ] **Step 4: Restore.** Where `__tmux_dispose_restored` stamps a breadcrumb, also set the mark to the session's pane folder (`#{pane_current_path}`); the model maps a folder to its project when it reads.
- [ ] **Step 5:** README: the sentences on exited sessions say "in which Claude last ran"; a second terminal in the same folder is under general.
- [ ] **Step 6:** Categorize, tick-calls, restore and popup suites, plain and `--no-config`. Commit: `fix(landing): only the session Claude ran in stays under claude; another terminal in the same folder is general`.

---

### Task 2: An app cannot break the bar, and has a place on it

**Files:** `functions/tmux-categorize.fish` (`__tcz_status_format`, `__tcz_status_identity` or the centre around it, `__tcz_status_right_install`), `conf.d/tmux-lives-install.fish` only if the fragment needs it, `tests/test-tmux-status.fish`, and wherever the format string is pinned (`tests/test-tmux-install.fish`, `tests/test-tmux-categorize.fish`), `README.md`.

- [ ] **Step 1: Tests first.** Render the real format on an isolated 3.3a server (`display-message -p -t "=<s>:"` of the installed `status-format[0]`, or the suite's existing way):
  - Session B has the CLI's real `status-right` (`#[align=absolute-centre]#[fg=default]  #[default]#[align=right]#[fg=default]"#{=22:pane_title}" %H:%M %d-%b-%y`, built as two options writes like the app does): its rendered bar equals plain session A's except for the name. Pre-change it carries the app's layout.
  - B's bar still carries the tick's `#()` job.
  - `@tmux_lives_state "#[fg=#6fb7c9]◆ executing"` on B shows right after the name, its color ends there, and A shows nothing; with the option empty or unset the string is exactly what it is without the feature.
  - The prefix chevron and the resize badge still win over name and state, as now.
  - With `status-style "bg=#b3332e,fg=#ffe9e9"` on B the two slants' background is the style's, and without it the string still gives the theme's bar color. Check on 3.3a that `bg=default` inside a status format means the bar's own style before relying on it.
- [ ] **Step 2:** `__tcz_status_right_install` writes the merged content to `status-right` and to the global `@tmux_lives_right`. The clock cap renders `status-right` when it carries our tick, else `@tmux_lives_right`: `#{?#{m:*tmux-categorize*,#{status-right}},…,…}` was checked on 3.3a, also with commas in the foreign value. A plugin that prepends its job after us changes `status-right` only, which is why `status-right` stays the first choice.
- [ ] **Step 3:** The state after the identity, with a space before it only when it is set.
- [ ] **Step 4:** Find every place that pins the format string or lists our global options (install suite, teardown: the new global option must be removed where its siblings are) and update them for a stated reason each.
- [ ] **Step 5:** README: one short paragraph for app authors beside `@tmux_lives_name`, if the README documents that option; otherwise none.
- [ ] **Step 6:** Status, install, categorize, tick-calls and shellfish suites, plain and `--no-config`. Commit: `fix(status): an app's own status-right no longer breaks the bar; @tmux_lives_state shows an app's state beside its name`.

---

### Task 3: Tab and Space search; backtick launches

**Files:** `functions/tmux-categorize.fish` (`__tcz_popup_readkey`, `__tcz_landing_paint`, `__tcz_landing`, new `__tcz_landing_launch`), `conf.d/tmux-lives-install.fish` (setting, fragment, help, teardown, completions if any), `conf.d/tmux.fish` (the `setup` shortcut list if it has one), `tests/` (popup, categorize, install), `README.md`.

- [ ] **Step 1: Search keys, tests first.** `20` reads as `space` and `60` as `launch` (text mode unchanged: they are characters). Tab and Space open the search in both modes, at once in the landing's first second, with queued text kept; `s` does nothing. A Space typed while the text is empty is not added (`Space Space z e` searches `ze`); a Space inside the text is. The legend shows `⇥␣ search` (9 of the cell's 10 columns) where `s search` was. ShellFish's line split before its space (`cd`, 0.4 s, ` "/Users/x"`, Return) leaves the tab on its landing with no row opened. Show that the theme picker and any other reader of these tokens treat the two new ones as they treated `other`.
- [ ] **Step 2: The setting, tests first.** `tmux-lives setup launch <command…>` stores the words as one string in the universal `tmux_lives_launch` and rewrites the fragment; `off` erases it; no argument prints `launch: <command>` or `launch: none`. The fragment carries `set -g @tmux_lives_launch` with the value quoted for tmux (a value with a space, a `#`, a double quote and a `$` arrives unchanged; check with a real server), empty when unset. Help line, hidden top-level shortcut and teardown as the landing setting has them.
- [ ] **Step 3: The launch, tests first** with a stub command that makes a session on the test server and records how it was called. Cases: the spec's Testing bullet "Launch", in both modes; the command sees no `TMUX` and no terminal and runs once; a landing left empty is gone afterwards; a switcher opened from `a` leaves the client on the app with `a` as its previous session (`switch-client -l` goes back to `a`); a lone backtick in the landing's first second acts after 0.3 s, and inside pasted text it does nothing; inside a search it is a character.

```fish
function __tcz_landing_launch --argument-names client take --description 'switch <client> to the user'"'"'s own app (@tmux_lives_launch, a command that makes a session named like its first word), running the command first when there is no such session. False when nothing is set or no session came of it.'
    set -l cmd (__tcz_tmux_global @tmux_lives_launch)
    test -n "$cmd"; or return 1
    set -l name (string split -f1 ' ' -- $cmd)
    if not tmux has-session -t "=$name" 2>/dev/null
        # Through the user's fish, since it may be a function; outside tmux and with no terminal, so it cannot
        # move a client itself.
        env -u TMUX -u TMUX_PANE fish -c "$cmd" </dev/null >/dev/null 2>&1
        tmux has-session -t "=$name" 2>/dev/null; or return 1
    end
    __tcz_switch $name $client $take
end
```

  Check before using it: how `__tcz_tmux_global` names its keys and whether the memo is loaded at that point; that a `__tcz_quiet` or test seam exported by the app does not reach the command; that the command talks to the same server the app is on (with `TMUX` removed it uses the default socket: if the app's server is another one, pass it on); a command that never ends (bound it, and say how; macOS has no `timeout`).
- [ ] **Step 4:** In the loop: `launch` joins the keys that act, in the type-ahead rule and in the action arm, with the arm's own after-action steps (the switcher closes, an empty landing goes). Before running a command, paint the notice `starting <name> …`; on failure the notice `could not start <name>`. With nothing set the key does nothing. The legend shows `` ` <name> `` after the search, only when something is set; check the widths the legend tests pin.
- [ ] **Step 5:** README: the Keys sentence (Tab or Space, backtick), and `setup launch` where the setup commands are listed, with a generic example.
- [ ] **Step 6:** All nine suites, plain and `--no-config`, one at a time. Commit: `feat(landing): Tab or Space opens the search; backtick opens the app named with setup launch`.

---

### Task 4: Fit review

- [ ] Run the `fit-review` skill on the branch with base = `618c071`. Fix what it finds, re-run the suites it touches, commit.

## Self-review notes (controller)

- Spec coverage: the mark → Task 1; Part 5 → Task 2; search keys → Task 3 Step 1; launch → Task 3 Steps 2–4.
- Names used across tasks: `@tmux_lives_claude_ran`, `@tmux_lives_right`, `@tmux_lives_state`, `@tmux_lives_launch`, `tmux_lives_launch`, `__tcz_landing_launch`, tokens `space`, `launch`.
