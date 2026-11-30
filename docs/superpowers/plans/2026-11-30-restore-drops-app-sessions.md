# Restore Drops App Sessions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A tmux-resurrect restore never revives a session an app has claimed with `@tmux_lives_name` (the Neurotto CLI's `cli`): every save lists the claimed sessions beside the save file, and the post-restore disposal kills each listed session nobody is attached to.

**Architecture:** The managed fragment sets resurrect's `@resurrect-hook-post-save-layout` to a new categorizer verb, `claims-save`. Resurrect evals the hook with the save file's path appended; the verb reads the per-pass session memo (`__tcz_tmux_load`) and writes the names of the sessions carrying `@tmux_lives_name` to `tmux-lives-claims` in that file's directory, replacing it each save. `__tmux_dispose_restored` reads that file from `__tmux_resurrect_dir` and gives a listed session the landing session's treatment (one `if`): killed before the breadcrumb and idle checks unless a client is on it. A missing file leaves dispose exactly as it is today.

**Tech Stack:** fish 4 (`fish --no-config` scripts), tmux 3.3a (rocket) / 3.7b (macwork), tmux-resurrect at `cff343c` (`~/.tmux/plugins/tmux-resurrect`: `scripts/save.sh`, `restore.sh`, `helpers.sh`), the repo's fish test suites.

**Spec:** `docs/superpowers/specs/2026-07-07-neurotto-cli-session-naming-design.md` → "### Part 4 — tmux-lives: a restore never revives an app's session (2026-11-30)": read its **Why**, **Design** and **Testing** paragraphs. Parts 1–3 shipped in July and are context only (Part 1 is where `@tmux_lives_name`, the claim, comes from).

## Global Constraints

- ⛔ **LIVE-SERVER RULE.** Every agent shell runs inside the user's LIVE tmux: `$TMUX` names his real server and `TMUX` beats `TMUX_TMPDIR`. Every tmux command you type names its socket (`command tmux -f /dev/null -L <name>` / `-S <path>`) or runs inside a suite that pins one; never a bare `tmux`, never a bare `kill-server`. Unsetting `TMUX` is NOT isolation: a bare `tmux` then reaches `/tmp/tmux-1000/default`, which is his live server. An ad-hoc probe that runs resurrect's scripts or a categorizer verb (both call a bare `tmux`) puts a PATH shim first: a `tmux` script that runs `exec /usr/bin/tmux -L <name> -f /dev/null "$@"`. A review agent killed the live server on 2026-09-29 (`docs/2026-09-29-review-agent-killed-live-tmux-server.md`). Put this rule in every sub-agent prompt.
- ⛔ **Never deploy.** No `fisher install/update`, no `cp` into `~/.config/fish/`, no edits to `~/.tmux.conf`, no `set -U`. Create branch `feat/restore-drops-app-sessions` from `main` and work on it in place in `/home/bitsaver/workspace/tmux-lives` (no worktree); commit there. The user deploys with his own `fisher update`.
- ⛔ **Never touch the real resurrect directory** `~/.local/share/tmux/resurrect` (it holds the snapshot his next reboot restores). Every save in a test or probe runs against a private server whose `@resurrect-dir` you have set to a temp dir first, and every dispose call has the `tmux_resurrect_dir` seam pointed at a temp dir. A mutation that moves the claims file points at a temp dir or the scratch tree, never at a default path.
- Never `find /` on this host (CIFS mounts hang it). The Bash tool runs zsh: quote `=word`, and a non-matching glob aborts the command.
- **Gate:** each suite is its own Bash call with `timeout: 600000`, plain then `--no-config`. **Never run two suites at once, and start nothing else while one runs.**
  - `fish tests/test-<name>.fish 2>&1 | grep -E '^FAIL|ALL PASS|SOME FAILED|FAILED \('` (and the same with `fish --no-config`)
  - the popup suite only as `env -u TMUX -u TMUX_PANE PATH=$PWD/artifacts/notmux:$PATH fish [--no-config] tests/test-tmux-popup.fish` (create the stub first if `artifacts/notmux/tmux` is missing: `mkdir -p artifacts/notmux && printf '#!/bin/sh\nexit 1\n' > artifacts/notmux/tmux && chmod +x artifacts/notmux/tmux`)
  - never wrap a suite in shell `timeout`; never judge by `tail -1`
  - the harness backgrounds a Bash call at about 180 s even with `timeout: 600000`. Send the two long suites to a log instead (`fish tests/test-tmux-categorize.fish > <scratch>/cat.log 2>&1`, about 6 min; `tests/test-tmux-install.fish`, about 5 min), let a backgrounded run finish untouched (killing it mid-way leaks its test servers), and judge the log with the grep above once its completion notice arrives
  - afterwards `/tmp/tmux-1000/` holds only `default` and `neurotest*` (sweep leaked `-L` sockets; never touch `default`)
- **Baseline at `main` `0a99e84`** (9/9 `ALL PASS` both modes per CLAUDE.md): `test-tmux-install.fish` 962 plain / 961 `--no-config` (the 1-count delta is BY DESIGN — do not "fix" it), `test-generic.fish` 3, `test-tmux-status.fish` 4; measured while planning (plain): categorize 1719 `ok`, auto 139 `ok`, restore 5 `ok`. After this plan: install **963 / 962**, categorize 1721, auto 142, restore 7.
- **Known flake, not this change:** `switch: x on the current session closes it the landing way -- this client lands, b stays -- and the switcher exits` now and then fails on its last field (`__tcg_swgone`, a 3 s poll for the switcher's session to go): while planning it failed in 1 of 4 categorize runs (the first `--no-config` GREEN run, got `[1 1 1 0]`; the re-run passed), as it did in 1 of 8 for the last plan. It tests the switcher, which this plan does not touch. If it fails for you, re-run the suite once before investigating, and report it either way.
- **Briefs in this repo have contained defects every build** (unsatisfiable or vacuous assertions, a fixture whose natural order made the wrong answer coincide with the right one, a false RED claim). If the code disagrees with this plan, the code wins: say so in your report with the evidence.
- Every new assertion is shown to FAIL against the code before its task (RED), except the one a step names as a non-regression guard. Capture into a variable first: an undefined function called directly inside `t` aborts the statement silently and the suite still reports `ALL PASS`. Ask of every fixture: would a plausible wrong implementation land on the same value?
- Mutation checks use full-tree scratch copies (`cp -a` of the repo into the scratchpad), never `git checkout`/`git stash` on the working tree; re-take the copy immediately before each mutation.
- Code comments are brief: what a reader needs now. History, dates and measurements go in the commit message. American spelling in new comments and prose. A `--description` states the caller's contract in under ~400 characters.
- No new files in `conf.d/` or `functions/`. One new function, `__tcz_claims_save`: every verb's body is a `__tcz_<verb>` function its `case` calls. No test helpers. The file name `tmux-lives-claims` is spelled once in each production file (the verb, dispose) and in the tests.
- fish traps that return a wrong answer instead of an error (CLAUDE.md → "Traps"), plus two measured while planning (fish 4.7.1):
  - a zero-output command substitution collapses the whole enclosing argument: capture into a variable, use it quoted
  - `printf --` is not an option terminator; `string match -r` with a prefix pattern returns the matched substring
  - a failed `<` redirect (missing file) prints a `warning:` to fish's OWN stderr: neither a trailing `2>/dev/null` nor a `2>&1` around the calling function catches it. Test for the file first (`test -e`).
  - a `for … end > file` block redirect truncates the file even when the loop prints nothing (that is what makes the empty claims file)
  - never iterate `(seq (count $x))` where the count can be 0: macOS `seq 0` prints `1 0`. The verb iterates the name list itself.
- The hook string is single-quoted in the fragment like its `@resurrect-*` neighbors, carries no `#` (an unquoted `#` starts a tmux comment), and interpolates `$cat` unquoted, as every fragment line does (the renderer assumes no spaces in it).
- Run the repo's own checks only; there is no formatter or linter for fish here.

## Rulings taken for the user

The spec settles the design. These are the choices it leaves to the plan:

- **The hook is `post-save-layout`, not `post-save-all`.** Resurrect passes the save file's path only to `post-save-layout` (`save.sh:246`); `post-save-all` (`:259`) gets no argument, so the verb could not find the directory. The hook fires on every save, including one identical to the last (resurrect then deletes the new file and keeps `last`), so the claims file always describes the newest save.
- **The verb writes beside its argument, dispose reads `__tmux_resurrect_dir`.** In production they are the same directory: resurrect builds the save path as `$(resurrect_dir)/tmux_resurrect_<ts>.txt`. (`__tmux_resurrect_dir` does not expand a `~` or `$HOME` written into `@resurrect-dir`, as resurrect does; `last` shares that limit today and nothing sets the option outside tests.)
- **A claim is checked in the landing branch, one `if` with `or`**, so a listed session gets exactly the landing treatment: killed whatever the save file says (even when it ran claude at save time and would otherwise be a breadcrumb — the spec's "before the breadcrumb and idle checks"), unless a client is on it.
- **A listed session with a client is kept unstamped**, as a landing session is. Unowned, the categorizer never renames it, so it keeps the slug its app targets (`cli`) and the app's next run finds it. Stamping it would let the categorizer rename it for its project: the duplicate this fixes.
- **Where the tests live.** Dispose's own cases already live in `tests/test-tmux-auto.fish` (the `dispose:` block, and M-2, which owns the pty-client recipe a "client on it" case needs), so the new dispose cases go beside M-2. `tests/test-tmux-restore.fish`, which drives resurrect's real scripts, gains a true round trip: the fragment's hook line rendered for real, resurrect's own `save.sh` and `restore.sh`, then `__tmux_restore`.
- **"No claims file: unchanged" is covered three ways:** the auto suite's existing `dispose:` block and the restore suite's existing round trip both run with no claims file and stay as they are; one new non-regression guard runs dispose with no file and asserts it keeps a live session that file used to list and prints nothing (the missing-file warning above is the plausible defect it catches).
- **README unchanged.** It says only that sessions persist across reboots; it never describes what a restore keeps, nor the `@tmux_lives_name` option.
- **`setup teardown` unchanged.** Like every other fragment line that names the categorizer (key binds, the tick in `status-right`), the hook lives in the running server until it restarts without the fragment.

## What already exists

Lines at `0a99e84`; find by content, lines drift.

- **tmux-resurrect** (`~/.tmux/plugins/tmux-resurrect`, read-only): `execute_hook` (`scripts/helpers.sh:143-158`) reads `@resurrect-hook-<kind>`, quotes its arguments with `printf -v args "%q " "$@"` and runs `eval "$hook $args"` in bash. `save_all` (`scripts/save.sh:238`) writes the save file into `$(resurrect_dir)`, then calls `execute_hook "post-save-layout" "$resurrect_file_path"` (`:246`). So the hook runs as `fish --no-config <cat> claims-save /…/tmux_resurrect_<ts>.txt`. Saves come from continuum's `#(continuum_save.sh)`, the systemd save unit (`tmux run-shell …/save.sh` at shutdown, Linux) and `prefix C-s`; all three run inside the server, so the hook's bare `tmux` reaches the right one. `prefix C-s` is a `run-shell`, which shows anything printed in a view pane: the verb prints nothing.
- `__tmux_lives_render_fragment` — `conf.d/tmux-lives-install.fish:24`: the resurrect options at `:72-76`, single-quoted values (`'on'`, `'15'`); `$cat` (argv[1], the categorizer path) interpolated unquoted into every hook and bind.
- `functions/tmux-categorize.fish`: `__tcz_tmux_load` (`:254`, one `list-sessions -F` into parallel arrays, `$__tcz_tmux_sess_names` among them); `__tcz_tmux_sess_name <session>` (`:316`, the session's claim, or nothing); `__tcz_landing_sweep` (`:1340`, the neighbor that also walks the memo), followed by the `# --- Claude project discovery` header (`:1356`); `__tcz_main` (`:5235`) with `case session-close` (`:5320`) and the usage string (`:5329`).
- `conf.d/tmux.fish`: `__tmux_resurrect_dir` (`:84`, seam `tmux_resurrect_dir`), `__tmux_saved_claude_sessions` (`:93`), `__tmux_dispose_restored` (`:99`; its landing branch `:105-114`), `__tmux_restore` (`:145`, restore.sh then a 1 s settle then dispose).
- Tests: `tests/test-tmux-install.fish` — `$frag` (`:128`, rendered with `/X/cat.fish S M-s`), `t` (`:42`, silent on pass, `ALL PASS (N)` at the end). `tests/test-tmux-categorize.fish` — PATH shim pinned to `-L $sock` (`:63-65`), `cleanup` (`:82`), the dispatcher block ending with `new-general` (`:2140-2146`). `tests/test-tmux-auto.fish` — the `dispose:` block (`:343-369`), M-2 (`:371-391`, the `script` pty client and its `list-clients` poll). `tests/test-tmux-restore.fish` — PATH shim, the fake `claude` binary, then one round trip with resurrect's real `save.sh` and `__tmux_restore` (`:70-94`).

## New names and files

- Verb `claims-save <save-file>`; its function `__tcz_claims_save` (categorizer).
- `tmux-lives-claims`: a file in the resurrect directory (beside `last`), one session name per line, replaced each save. Not in the repo.
- No new repo files; no test helpers.

## Found while planning

- `__tmux_dispose_restored`'s opening comment and the restore suite's header say resurrect never relaunches a program on a headless restore. Measured: it relaunches a `tail` typed into a shell within 1 s (resurrect's default process list names `tail`, `less`, `vim`, …); only a pane whose own process was the program, with no shell, comes back bare (resurrect saves no command for it). That relaunch is why the spec's copies looked live to dispose. Task 2 corrects both comments.
- The auto suite's `Restore disposal` header still says breadcrumbs are kept UNSTAMPED; they have been stamped since 2026-08-30. Task 2 corrects it.
- CLAUDE.md "Current state" says chooser v3.1 and its top line await `fisher update` on both machines; on rocket the installed `~/.config/fish` copies of all three code files were byte-identical to `main` on 2026-11-30. Task 3 corrects it (macwork not checked).

## Measured while planning

On full-tree scratch copies of `0a99e84` with this plan's exact edits, applied by script (each find-block asserted unique). Plain mode unless marked.

| Run | install | categorize | auto | restore |
|---|---|---|---|---|
| RED: all new tests, `0a99e84` code | `FAILED (1)` | 2 FAIL, 1719 `ok` | 2 FAIL, 140 `ok` | 2 FAIL, 5 `ok` |
| RED for Task 2: Task 1's code | — | — | 2 FAIL, 140 `ok` | 1 FAIL, 6 `ok` |
| GREEN: Tasks 1–2, plain | `ALL PASS (963)` | `ALL PASS`, 1721 `ok` | `ALL PASS`, 142 `ok` | `ALL PASS`, 7 `ok` |
| GREEN: Tasks 1–2, `--no-config` | `ALL PASS (962)` | `ALL PASS`, 1721 `ok` (the re-run: see the known flake) | `ALL PASS`, 142 `ok` | `ALL PASS`, 7 `ok` |

The other five suites on Tasks 1–2's code, both modes: generic `ALL PASS (3)`, status `ALL PASS (4)`, shellfish 3 `ok`, tick-calls 20 `ok`, popup 143 `ok` — unchanged. The install and categorize suites read nothing Task 2 changes (neither calls dispose), so their Task 2 GREEN is Task 1's.

**End to end, outside the suites** (private `-L` server, `-f /dev/null`, PATH shim): the full rendered fragment with its TPM line stripped sources with rc 0; tmux stores the hook as `fish --no-config <tree>/functions/tmux-categorize.fish claims-save`; resurrect's `save.sh`, run by that server with `run-shell` (as continuum, the systemd unit and `prefix C-s` run it), wrote `tmux-lives-claims` = `cli` and `it's spaced` (16 bytes: an apostrophe and a space in the session name, a tab in its claim), and after both claims were unset a second save replaced it with 0 bytes. The restore suite's new round trip repeats the save half with resurrect's own `save.sh` and adds the restore half.

---

### Task 1: The `claims-save` verb and the fragment's save hook

**Files:**
- Modify: `functions/tmux-categorize.fish` (a new function before the `# --- Claude project discovery` header, ~:1356; a `case` after `case session-close`, ~:5320; the usage string, ~:5329)
- Modify: `conf.d/tmux-lives-install.fish:76` (one fragment line)
- Test: `tests/test-tmux-install.fish` (~:133), `tests/test-tmux-categorize.fish` (~:2146)

**Interfaces:**
- Consumes: `__tcz_tmux_load`; `$__tcz_tmux_sess_names` (every session's name, per pass); `__tcz_tmux_sess_name <session>` (that session's `@tmux_lives_name`, or nothing).
- Produces: the verb `claims-save <save-file>`: writes `<directory of save-file>/tmux-lives-claims`, one claimed session name per line (newline-terminated), replacing the file; 0 bytes when nothing is claimed; prints nothing; with no argument it writes nothing and returns 1. The fragment line, exactly: `set -g @resurrect-hook-post-save-layout 'fish --no-config <cat> claims-save'`. Task 2 reads the file.

- [ ] **Step 1: Write the failing tests**

`tests/test-tmux-install.fish`: directly after the line

```fish
t "fragment has resurrect plugin" 1 (string match -q '*tmux-plugins/tmux-resurrect*' -- "$frag"; and echo 1; or echo 0)
```

add

```fish
t "fragment: each resurrect save runs claims-save" 1 (string split \n -- "$frag" | string match -- "set -g @resurrect-hook-post-save-layout 'fish --no-config /X/cat.fish claims-save'" | count)
```

(A whole-line match, counted: a second copy or a different quoting fails it too.)

`tests/test-tmux-categorize.fish`: directly after these two lines (the end of the `new-general` block)

```fish
t "new-general: session actually exists" yes (tmux has-session -t "=$ng_out" 2>/dev/null; and echo yes; or echo no)
cleanup
```

add

```fish
# claims-save, through the real dispatcher (resurrect's post-save-layout hook):
# the sessions carrying @tmux_lives_name, one per line, in tmux-lives-claims
# beside the save file, which every save replaces.
set -l csdir /tmp/tcz-claims-$fish_pid
mkdir -p $csdir
tmux new-session -d -s claimed1
tmux new-session -d -s plain1
tmux set-option -t '=claimed1:' @tmux_lives_name "Neurotto CLI"
fish --no-config $plugindir/functions/tmux-categorize.fish claims-save $csdir/tmux_resurrect_1.txt
t "claims-save: lists exactly the claimed session" claimed1 (cat $csdir/tmux-lives-claims 2>/dev/null | string join ',')
tmux set-option -u -t '=claimed1:' @tmux_lives_name
fish --no-config $plugindir/functions/tmux-categorize.fish claims-save $csdir/tmux_resurrect_2.txt
t "claims-save: none claimed -> an empty file, replacing the last" 0 (test -f $csdir/tmux-lives-claims; and wc -c < $csdir/tmux-lives-claims | string trim; or echo missing)
rm -rf $csdir
cleanup
```

The save file named in the argument need not exist: the verb only takes its directory. The second call runs on the same directory, so a verb that appended, or skipped writing when nothing is claimed, would leave `claimed1` behind and fail the second assertion; `missing` there means no file was written at all.

- [ ] **Step 2: Run them, RED**

One at a time, each to a log (Global Constraints):

```bash
fish tests/test-tmux-install.fish > <scratch>/t1-red-install.log 2>&1
fish tests/test-tmux-categorize.fish > <scratch>/t1-red-cat.log 2>&1
```

Expected, measured while planning (`grep -E '^FAIL|ALL PASS|SOME FAILED|FAILED \('`):

```
FAIL: fragment: each resurrect save runs claims-save => got [0]
FAILED (1)
```

```
FAIL - claims-save: lists exactly the claimed session: expected [claimed1] got []
FAIL - claims-save: none claimed -> an empty file, replacing the last: expected [0] got [missing]
SOME FAILED
```

(categorize: 1719 `ok` beside the two FAILs.)

- [ ] **Step 3: The verb**

In `functions/tmux-categorize.fish`, insert directly before the line

```fish
# --- Claude project discovery: idle-project source data for the landing app -
```

this function (and its trailing blank line):

```fish
function __tcz_claims_save --argument-names save --description 'resurrect post-save-layout hook: write the claimed sessions (@tmux_lives_name set), one per line, to tmux-lives-claims beside <save>, the save file, replacing it (empty when none)'
    test -n "$save"; or return 1
    __tcz_tmux_load
    for s in $__tcz_tmux_sess_names
        set -l claim (__tcz_tmux_sess_name $s)
        test -n "$claim"; or continue
        printf '%s\n' $s
    end > (path dirname -- $save)/tmux-lives-claims
end

```

In `__tcz_main`, after

```fish
        case session-close
            __tcz_session_close $argv[2]
```

add

```fish
        case claims-save
            # resurrect's post-save-layout hook (the fragment); argv[2] is the save file
            __tcz_claims_save $argv[2]
```

In the usage string in `case '*'`, replace `|session-close|host-kind|` with `|session-close|claims-save|host-kind|`.

- [ ] **Step 4: The fragment line**

In `__tmux_lives_render_fragment` (`conf.d/tmux-lives-install.fish`), after

```fish
    set -a f "set -g @resurrect-capture-pane-contents 'on'"
```

add

```fish
    # Each save lists the claimed sessions beside it: a restore leaves those to their app.
    set -a f "set -g @resurrect-hook-post-save-layout 'fish --no-config $cat claims-save'"
```

- [ ] **Step 5: Run both suites, GREEN, both modes**

Each to a log, one at a time. Expected (measured while planning): install `ALL PASS (963)` plain, `ALL PASS (962)` with `--no-config`; categorize `ALL PASS` with 1721 `ok`, both modes.

- [ ] **Step 6: Mutation check (report the results)**

On a full-tree scratch copy of the Step 5 tree, one at a time; each must fail exactly the assertions listed (measured while planning). The two suites take minutes, so measure each mutation with trimmed copies: the prologue, the new assertions, the summary. In the scratch tree (never name them `test-*.fish`: the generic suite greps those):

```bash
n=$(grep -n '^# Pure-ish: __tcz_pane_is_claude' tests/test-tmux-categorize.fish | cut -d: -f1)
{ head -n $((n-2)) tests/test-tmux-categorize.fish
  echo
  sed -n '/^# claims-save, through the real dispatcher/,/^cleanup$/p' tests/test-tmux-categorize.fish
  printf '%s\n' 'rm -rf $shimdir $__tcg_rc_dir $tmux_lives_claude_projects_dir $tmux_lives_project_cache' 'if test $FAIL -eq 0' '    echo "ALL PASS"; exit 0' 'else' '    echo "SOME FAILED"; exit 1' 'end'
} > tests/trim-cat.fish
{ sed -n '1,/^t "fragment has resurrect plugin"/p' tests/test-tmux-install.fish | sed '$d'
  grep '^t "fragment: each resurrect save runs claims-save"' tests/test-tmux-install.fish
  printf '%s\n' 'rm -rf $__til_rc_dir $tmux_lives_claude_projects_dir $tmux_lives_project_cache' 'test $fail -eq 0; and echo "ALL PASS ($pass)"; or begin; echo "FAILED ($fail)"; exit 1; end'
} > tests/trim-install.fish
```

Unmutated, `fish tests/trim-cat.fish` prints `ALL PASS` and `fish tests/trim-install.fish` `ALL PASS (4)`.

The "round trip" results are the restore suite's new block (written in Task 2), measured on the finished tree, for the record: Task 2's mutations are where you run it.

1. No claim filter (delete `test -n "$claim"; or continue`): every session is listed → categorize: `claims-save: lists exactly the claimed session` (got `claimed1,plain1`) and `claims-save: none claimed -> …` (got `16`); round trip: `save: the claims file lists exactly the claimed session` (got `Neuro-Y,cli`) and `restore: a claimed session is not revived; …` (got nothing: `Neuro-Y` is listed too, so it is killed).
2. Append instead of replace (`end >> (path dirname -- $save)/tmux-lives-claims`) → categorize: only `claims-save: none claimed -> …` (got `9`: `claimed1` left behind), install passes; the round trip passes (its directory starts empty).
3. The file in the hook's working directory (`end > $PWD/tmux-lives-claims`) → both categorize assertions (got nothing, then `missing`), install passes; round trip: both (got nothing, then `Neuro-Y,cli`). Delete the stray `tmux-lives-claims` from the scratch tree afterwards.
4. The hook on `post-save-all`, which gets no argument (`@resurrect-hook-post-save-all` in the fragment line) → install: `fragment: each resurrect save runs claims-save` (got `0`), categorize passes; round trip: both (got nothing, then `Neuro-Y,cli`: there is no hook line to source).
5. The hook double-quoted (`\"fish --no-config $cat claims-save\"`) → install: `fragment: each resurrect save runs claims-save` (got `0`), categorize passes. The round trip passes: tmux stores the same value either way, so the whole-line assertion is what pins the fragment's form.

- [ ] **Step 7: Commit**

```bash
git add functions/tmux-categorize.fish conf.d/tmux-lives-install.fish tests/test-tmux-install.fish tests/test-tmux-categorize.fish
git commit -m "feat(restore): claims-save lists the claimed sessions beside each resurrect save -- the fragment's post-save-layout hook"
```

---

### Task 2: Dispose kills a listed session nobody is on

**Files:**
- Modify: `conf.d/tmux.fish:99-114` (`__tmux_dispose_restored`: its description, its opening comment, the claims read, the landing branch's comment and condition)
- Test: `tests/test-tmux-auto.fish` (the `Restore disposal` header comment, ~:344; a new block after M-2, ~:391), `tests/test-tmux-restore.fish` (the header comment, :6-10; a `source` line, ~:54; a second round trip after the first, ~:94)

**Interfaces:**
- Consumes (Task 1): `tmux-lives-claims` in the resurrect directory, one session name per line; the fragment line `set -g @resurrect-hook-post-save-layout 'fish --no-config <cat> claims-save'`, which the restore suite renders with `__tmux_lives_render_fragment`.
- Produces: nothing new for later tasks. `__tmux_dispose_restored` keeps its name, its (no) arguments and its callers (`__tmux_restore`).

- [ ] **Step 1: Write the failing tests**

`tests/test-tmux-auto.fish`: the header comment of the dispose block is stale (breadcrumbs have been stamped since 2026-08-30; the block's own assertions say so). Replace

```fish
# Restore disposal: save-time-claude sessions are kept as UNSTAMPED breadcrumb
# shells; other live-idle restores are killed; live work is kept AND stamped.
```

with

```fish
# Restore disposal: save-time-claude sessions are kept as breadcrumb shells and
# live work is kept, both stamped; other live-idle restores are killed.
```

Then, directly after the end of the M-2 block

```fish
for p in $m2pids; kill $p 2>/dev/null; end
set -e tmux_resurrect_dir
rm -rf $TMUX_LIVES_TEST_UVARS/rdir-m2
cleanup
```

add

```fish
# A session listed in tmux-lives-claims (an app's, at the last save) is killed
# ahead of the breadcrumb and idle checks unless a client is on it; a kept one
# stays unstamped, so it keeps the name its app looks for.
set -gx tmux_resurrect_dir $TMUX_LIVES_TEST_UVARS/rdir-claims
mkdir -p $tmux_resurrect_dir
printf 'pane\tcrumbC\t0\t1\t:*\t0\t✳ Crumb\t:/home/bitsaver\t1\tclaude\t:claude --name Crumb\n' > $tmux_resurrect_dir/last
printf 'cli\napp\n' > $tmux_resurrect_dir/tmux-lives-claims
tmux new-session -d -s cli 'sleep 1000'
tmux new-session -d -s app 'sleep 1000'
tmux new-session -d -s liveC 'sleep 1000'
tmux new-session -d -s crumbC
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =app" /dev/null >/dev/null 2>&1 &
set -l clpids (jobs -p)
set -l clatt 0
for i in (seq 25)
    set -l c (command tmux -L $sock list-clients -t =app 2>/dev/null)
    test -n "$c"; and set clatt 1; and break
    sleep 0.2
end
__tmux_dispose_restored
set -l clleft (tmux list-sessions -F '#{session_name}' 2>/dev/null | sort | string join ',')
t "claims: dispose kills a listed clientless session, keeps a listed one with a client, live work and a breadcrumb" "1 app,crumbC,liveC" "$clatt $clleft"
t "claims: the kept listed session stays unstamped" "" (tmux show-option -qv -t '=app:' @tmux_auto_name)
# No claims file: nothing is listed, and dispose prints nothing. A subprocess,
# because fish writes a failed `<` redirect's warning to its own stderr.
rm $tmux_resurrect_dir/tmux-lives-claims
tmux new-session -d -s cli 'sleep 1000'
set -l clerr (fish --no-config -c "source $plugindir/conf.d/tmux.fish; __tmux_dispose_restored" 2>&1 >/dev/null)
set -l clkept (tmux list-sessions -F '#{session_name}' 2>/dev/null | string match cli)
t "claims: with no claims file, a live session it listed before is kept and nothing is printed (non-regression)" "cli|" "$clkept|$clerr"
for p in $clpids; kill $p 2>/dev/null; end
set -e tmux_resurrect_dir
rm -rf $TMUX_LIVES_TEST_UVARS/rdir-claims
cleanup
```

(`cli` and `app` both run `sleep 1000`, so each is live: before this task dispose keeps and stamps them, and only the claim can remove `cli`. The last assertion is the non-regression guard: it passes before this task and fails if dispose reads the claims file without testing for it first, which prints a `warning:` at every login restore on a host with no claims file yet.)

`tests/test-tmux-restore.fish`: its header claims resurrect never relaunches anything, which is false (measured while planning: a headless restore relaunches a `tail` typed into a shell within 1 s, as resurrect's default process list names it; that relaunch is why the spec's copies looked live). Replace

```fish
# Disposal contract (2026-06-12, post-incident; amended 2026-08-30): login
# restore is HEADLESS, so resurrect never relaunches anything — every session
# returns as bare shells. The SAVE FILE therefore decides: save-time-claude
# sessions are KEPT as breadcrumb shells (cwd preserved, resume with
# `claude -r`); everything else live-idle is killed.
```

with

```fish
# Disposal contract (2026-06-12, post-incident; amended 2026-08-30): login
# restore is HEADLESS and resurrect relaunches only the programs on its list
# (tail, less, vim, ...), so most sessions return as bare shells. The SAVE FILE
# therefore decides: save-time-claude sessions are KEPT as breadcrumb shells
# (cwd preserved, resume with `claude -r`); everything else live-idle is killed.
```

After

```fish
source $plugindir/conf.d/tmux.fish
```

add

```fish
source $plugindir/conf.d/tmux-lives-install.fish
```

and after the first round trip's last assertion

```fish
t "restore: breadcrumb is STAMPED, so pane-cwd naming can track it" "Neuro-X" \
    (tmux show-option -qv -t Neuro-X @tmux_auto_name 2>/dev/null)
```

add

```fish
# ---- A claimed session is not revived ----
# The fragment's own hook line, rendered for real, makes each save list the
# claimed sessions. cli runs claude so that, unclaimed, the save file would
# keep it as a breadcrumb: the claim alone must remove it.
tmux kill-server 2>/dev/null
sleep 0.5
__tmux_lives_render_fragment $tmux_categorize_script | string match -- '*@resurrect-hook-post-save-layout*' > $shimdir/hook.conf
tmux new-session -d -s cli "$shimdir/claude --enable-auto-mode --name cli"
tmux set-option -t '=cli:' @tmux_lives_name 'Neurotto CLI'
tmux new-session -d -s Neuro-Y "$shimdir/claude --enable-auto-mode --name Neuro Y"
tmux source-file $shimdir/hook.conf
tmux set-option -g @resurrect-dir $rdir
sleep 0.5
bash ~/.tmux/plugins/tmux-resurrect/scripts/save.sh
t "save: the claims file lists exactly the claimed session" cli (cat $rdir/tmux-lives-claims 2>/dev/null | string join ',')
tmux kill-server 2>/dev/null
sleep 0.5
__tmux_restore 2>/dev/null
t "restore: a claimed session is not revived; an unclaimed breadcrumb is" Neuro-Y \
    (tmux list-sessions -F '#{session_name}' 2>/dev/null | sort | string join ',')
```

The first round trip sets no hook, so it stays the "no claims file" case. Here `cli` runs claude so that, unclaimed, the save file would keep it as a breadcrumb; `Neuro-Y` is the control a claims-blind dispose would treat the same way. Only the claim tells them apart.

- [ ] **Step 2: Run them, RED**

```bash
fish tests/test-tmux-auto.fish 2>&1 | grep -E '^FAIL|ALL PASS|SOME FAILED|FAILED \('
fish tests/test-tmux-restore.fish 2>&1 | grep -E '^FAIL|ALL PASS|SOME FAILED|FAILED \('
```

Expected, measured while planning on Task 1's code:

```
FAIL - claims: dispose kills a listed clientless session, keeps a listed one with a client, live work and a breadcrumb: expected [1 app,crumbC,liveC] got [1 app,cli,crumbC,liveC]
FAIL - claims: the kept listed session stays unstamped: expected [] got [app]
SOME FAILED
```

```
FAIL - restore: a claimed session is not revived; an unclaimed breadcrumb is: expected [Neuro-Y] got [Neuro-Y,cli]
SOME FAILED
```

The restore suite's `save: the claims file lists exactly the claimed session` already passes: Task 1 made the hook and the verb. (Before Task 1 it fails too: `expected [cli] got []`, measured.)

- [ ] **Step 3: Dispose reads the claims and treats a listed session like a landing one**

In `conf.d/tmux.fish`, replace the first line of `__tmux_dispose_restored`

```fish
function __tmux_dispose_restored --description 'Post-restore: keep and stamp claude breadcrumbs + live work; kill the idle rest; purge any clientless landing session'
```

with

```fish
function __tmux_dispose_restored --description 'Post-restore: keep and stamp claude breadcrumbs + live work; kill the idle rest; purge any clientless landing or claimed session'
```

and replace

```fish
    set -l crumbs (__tmux_saved_claude_sessions (__tmux_resurrect_dir)/last)
    for row in (tmux list-sessions -F '#{session_attached} #{session_name}' 2>/dev/null)
        set -l f (string split -m 1 ' ' -- $row)
        set -l att $f[1]; set -l s $f[2]
        # A restored landing session's pane is a bare "fish" prompt, which
        # __tmux_session_is_idle also treats as idle -- but tmux-resurrect has
        # no per-session exclusion, so a save can carry one, and options
        # (hence any breadcrumb stamp) are never restored. Kill it before the
        # crumb check, whatever the save file claims about it -- unless a client
        # is on it: that one is a login's, made during the restore.
        if __tmux_is_landing "$s"
```

with

```fish
    set -l dir (__tmux_resurrect_dir)
    set -l crumbs (__tmux_saved_claude_sessions $dir/last)
    # Sessions an app had claimed (@tmux_lives_name) at the last save, listed by claims-save.
    set -l claims
    test -e $dir/tmux-lives-claims; and set claims (string split -n \n < $dir/tmux-lives-claims)
    for row in (tmux list-sessions -F '#{session_attached} #{session_name}' 2>/dev/null)
        set -l f (string split -m 1 ' ' -- $row)
        set -l att $f[1]; set -l s $f[2]
        # A restored landing session's pane is a bare "fish" prompt, which
        # __tmux_session_is_idle also treats as idle -- but tmux-resurrect has
        # no per-session exclusion, so a save can carry one, and options
        # (hence any breadcrumb stamp) are never restored. A claimed session
        # is its app's to recreate, and a restore cannot restart the app.
        # Kill either before the crumb check, whatever the save file says
        # about it -- unless a client is on it: that one is a login's, made
        # during the restore.
        if __tmux_is_landing "$s"; or contains -- $s $claims
```

The landing branch's body (`test "$att" = 0; and tmux kill-session -t "=$s" 2>/dev/null` then `continue`) is unchanged; `tmux kill-session` keeps the `=name` form, which is right for a session-typed command.

The function's opening comment carries the same false claim as the restore suite's header (Step 1). Replace

```fish
    # Login restore is HEADLESS: resurrect never relaunches programs (verified
    # 2026-06-12 post-incident), so every session returns as bare shells and the
    # SAVE FILE decides what was worth keeping.
```

with

```fish
    # Login restore is HEADLESS: resurrect relaunches only the programs on its
    # list (tail, less, vim, ...), so most sessions return as bare shells and the
    # SAVE FILE decides what was worth keeping.
```

- [ ] **Step 4: Run both suites, GREEN, both modes**

Expected (measured while planning): auto `ALL PASS` (142 `ok`), restore `ALL PASS` (7 `ok`), plain and `--no-config`.

- [ ] **Step 5: The full gate**

All 9 suites, plain then `--no-config`, one at a time, categorize and install to logs. Expected (measured while planning): 9/9 `ALL PASS` in both modes; install `ALL PASS (963)` plain / `ALL PASS (962)` `--no-config`; generic 3; status 4. Sweep `/tmp/tmux-1000/` afterwards.

- [ ] **Step 6: Mutation check (report the results)**

On a full-tree scratch copy of the Step 4 tree, one at a time, the auto and restore suites whole (seconds each); each must fail exactly the assertions listed (measured while planning).

6. No claims check (`if __tmux_is_landing "$s"`) → auto: `claims: dispose kills a listed clientless session, …` (got `1 app,cli,crumbC,liveC`) and `claims: the kept listed session stays unstamped` (got `app`); restore: `restore: a claimed session is not revived; …` (got `Neuro-Y,cli`).
7. A listed session killed even with a client (a separate `if contains -- $s $claims` branch, without the `$att` test, ahead of the landing branch) → only `claims: dispose kills a listed clientless session, …` (got `1 crumbC,liveC`).
8. The claims check after the breadcrumb check (landing branch back to `if __tmux_is_landing "$s"`; the claims branch moved below the crumb branch) → only `restore: a claimed session is not revived; …` (got `Neuro-Y,cli`: the save file makes `cli` a breadcrumb). The auto block's `cli` is no breadcrumb, so only the round trip pins the order.
9. A kept listed session stamped (a separate claims branch: kill if clientless, else `tmux set-option -t "=$s:" @tmux_auto_name "$s"`) → only `claims: the kept listed session stays unstamped` (got `app`).
10. The claims read from the wrong directory (`(path dirname -- $dir)/tmux-lives-claims`) → the same three as mutation 6.
11. No `test -e` before the read (`set -l claims (string split -n \n < $dir/tmux-lives-claims)`) → only the guard, `claims: with no claims file, … (non-regression)` (got `cli|warning: An error occurred while redirecting file '…/rdir-claims/tmux-lives-claims' warning: Path '…' does not exist`). The restore suite still passes: its first round trip prints the same two warnings, but no assertion reads them.

- [ ] **Step 7: Commit**

```bash
git add conf.d/tmux.fish tests/test-tmux-auto.fish tests/test-tmux-restore.fish
git commit -m "feat(restore): a restore never revives a claimed session -- dispose kills a listed one with no client, as it does a landing session"
```

---

### Task 3: Docs

**Files:**
- Modify: `CLAUDE.md` (top "⚠ This file is pruned" section, "Dev loop and the gate", "Session naming", "macOS", "Landing session" spec line, "Current state", "Where the history lives"), `docs/superpowers/specs/2026-07-07-neurotto-cli-session-naming-design.md` (Status line)

**Interfaces:** none (no code changes).

README stays as it is (see Rulings).

- [ ] **Step 1: CLAUDE.md (budget 40,000 bytes by `wc -c`; it is at 39,982)**

Run `wc -c CLAUDE.md` before and after and report both. Measured on a copy, the edits below leave it at 39,982 (39,983 once the merge sha replaces "built, awaiting merge and"). The four prunes are a sentence of narrative, an install line README already carries, a vault pointer and a generic git tip; none is a standing decision or a live trap. If your result is over 40,000, prune more of the same kind before committing.

1. Add the new rule after the breadcrumb paragraph in "Session naming". Replace

```
Restored claude breadcrumbs **are stamped** (`@tmux_auto_name`) — unstamped, a name froze at save time
while its pane moved on. The breadcrumb branch still `continue`s past the idle-kill; that half is
load-bearing.
```

with

```
Restored claude breadcrumbs **are stamped** (`@tmux_auto_name`) — unstamped, a name froze at save time
while its pane moved on. The breadcrumb branch still `continue`s past the idle-kill; that half is
load-bearing. **A claimed session is never revived** (resurrect drops options, so a copy loses its
claim): the fragment's `@resurrect-hook-post-save-layout` runs `claims-save`, listing claimed sessions
in `tmux-lives-claims` beside each save; dispose kills a listed one with no client.
```

2. Replace the "Current state" heading and its first paragraph (rocket already runs the chooser v3.1 and top-line code: the installed `~/.config/fish` copies were byte-identical to `main` on 2026-11-30)

```
## Current state — 2026-11-05

**Chooser v3.1 (merged `9fd64a5`) and its top line (merged `b7682fd`) await `fisher update` on
both machines;** then the workspace-TUI sidebar. Mockups `06`–`19`; generators in `artifacts/mockgen/chooser-v3/`.
```

with

```
## Current state — 2026-11-30

**Restore drops app sessions (neurotto-cli spec, Part 4) built, awaiting merge and `fisher update`;**
chooser v3.1 and its top line are live on rocket (macwork unverified). Then the workspace-TUI sidebar;
mockups `06`–`19` in `artifacts/mockgen/chooser-v3/`.
```

3. In "Dev loop and the gate", `` `test-tmux-install.fish` reports **962 plain / 961 `--no-config`** `` → `` `test-tmux-install.fish` reports **963 plain / 962 `--no-config`** ``.

4. Prunes. In "⚠ This file is pruned", delete the line `This file was 231 KB on 2026-09-02 because each cycle appended a narrative and none was removed.` and the blank line after it. In "macOS", replace

```
detection, bare cold-start on first attach. Install: `fisher install bit-saver/tmux-lives` then
`tmux-lives setup install`.
```

with

```
detection, bare cold-start on first attach.
```

In "Landing session", `` Spec: `docs/superpowers/specs/2026-09-26-landing-session-design.md` (vault `Tmux-lives/Landing Session - Design`). `` → `` Spec: `docs/superpowers/specs/2026-09-26-landing-session-design.md`. ``. In "Where the history lives", delete the bullet `` - **git** — `git log --diff-filter=D -- <path>` finds the commit that removed any deleted doc. ``.

- [ ] **Step 2: The spec's Status line**

In `docs/superpowers/specs/2026-07-07-neurotto-cli-session-naming-design.md`, `designed 2026-11-30, not built.` → ``designed 2026-11-30, built on branch `feat/restore-drops-app-sessions`, awaiting merge and `fisher update`.`` Change nothing else: Part 4 already describes the built behavior.

- [ ] **Step 3: Commit**

```bash
git add CLAUDE.md docs/superpowers/specs/2026-07-07-neurotto-cli-session-naming-design.md
git commit -m "docs: a restore never revives a claimed session -- CLAUDE.md and the neurotto-cli spec status"
```

---

### Task 4: Fit review

- [ ] **Step 1:** Invoke the `fit-review` skill on the branch with base = the commit that adds this plan (`git log -1 --format=%h -- docs/superpowers/plans/2026-11-30-restore-drops-app-sessions.md` on `main`; subject `docs(plan): restore drops app sessions -- the Neurotto CLI duplicates`). A fit pass that refactors is a fix wave: a scoped re-review of what it changed, then the full gate (9 suites, both modes) before merging.

### After the plan (controller)

- Merge `feat/restore-drops-app-sessions` into `main` locally and push. Fill the merge sha into the spec's Status (``built (merged to `main` at `<sha>`), awaiting `fisher update`.``) and into CLAUDE.md "Current state" (`built, awaiting merge and` → ``merged `<sha>`, awaiting``), delete this plan file (`git rm`), commit, push.
- Republish the spec to the vault (`vault-publish` skill): `vault-publish --type project --project "$(cat .vault-project)" docs/superpowers/specs/2026-07-07-neurotto-cli-session-naming-design.md --title "Neurotto CLI Session Naming - Design"`, reflow the vault copy to one line per paragraph (if the publish exits 3 because the last vault copy was reflowed, diff the vault copy against the reflowed previous source; force only when that is the whole difference), and give the link `obsidian://open?vault=Vault&file=Notes%2FProjects%2FTmux-lives%2FNeurotto%20CLI%20Session%20Naming%20-%20Design`.
- Ask the user to `fisher update` on both machines (it re-renders the fragment, which carries the hook), then:
  - close the copies made before this fix by hand, once (`x` on each `neurotto [N]` row of the landing page): they carry no claim, so nothing can recognize them
  - after the next save (`prefix C-s`, or continuum within 15 minutes), `cat ~/.local/share/tmux/resurrect/tmux-lives-claims` lists `cli` while the Neurotto CLI runs
  - after the next reboot, no Neurotto session exists until `cli` runs, and then exactly one, "Neurotto CLI"

## Spec coverage

| Spec requirement (Part 4) | Where |
|---|---|
| Save: the fragment sets `@resurrect-hook-post-save-layout` to the categorizer verb `claims-save` | Task 1 Step 4; `fragment: each resurrect save runs claims-save`; the restore round trip renders and sources that line for real; mutations 4, 5 |
| The verb writes the names of the sessions carrying `@tmux_lives_name`, one per line, to `tmux-lives-claims` in the save file's directory | Task 1 Step 3; `claims-save: lists exactly the claimed session`, `save: the claims file lists exactly the claimed session`; mutations 1, 3 |
| Replaced on every save; an empty file when nothing is claimed | `claims-save: none claimed -> an empty file, replacing the last`; mutation 2 |
| Restore: dispose reads `tmux-lives-claims` from the resurrect directory and kills each listed session with no client, before the breadcrumb and idle checks, as for a landing session | Task 2 Step 3; `claims: dispose kills a listed clientless session, …`, `restore: a claimed session is not revived; …`; mutations 6, 8, 10 |
| A listed session with a client is kept | `claims: dispose kills … keeps a listed one with a client, …`, `claims: the kept listed session stays unstamped`; mutations 7, 9 |
| An unlisted live session and a breadcrumb are kept | `claims: dispose kills … live work and a breadcrumb`, `restore: … an unclaimed breadcrumb is` |
| A missing file changes nothing | the existing auto `dispose:` block and restore round trip (no claims file), `claims: with no claims file, … (non-regression)`; mutation 11 |
| A session claimed by hand is treated the same | no special case: the verb lists every session whose `@tmux_lives_name` is non-empty (Task 1 Step 3) |
| Copies made before this ships are closed once by hand; no neurotto change | After the plan (controller): the user's smoke test |
