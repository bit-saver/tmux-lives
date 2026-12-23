#!/usr/bin/env fish
# tmux-categorize: live-state session classification, naming, overview, menu, ghost-detach.
# Runs under `fish --no-config` (fast, no conf.d side effects — safe inside tmux #()).
# Spec: docs/superpowers/specs/2026-06-11-tmux-categorized-sessions-design.md
# Subcommands: categorize | tick | overview | menu | open-switcher <client> | landing [switch <client> [--take]] | claim <pane> <raw> | ghosts <session> | switch <session> <client> | commandeer <client> <session> | claude-session <folder> | slug <text...>
# Tests source this file with tmux_categorize_test set, which suppresses the dispatcher.

# Shell list — MUST match __tmux_session_is_idle in conf.d/tmux.fish (test-enforced).
set -g __tcz_shells fish bash sh zsh dash
# Boring pager/tailer commands: don't count as "running" for naming purposes.
set -g __tcz_boring tail less watch cat more bat
# What continues Claude in a folder when setup continue names no command.
set -g __tcz_continue_default 'claude --continue'
set -g __tcz_self (path resolve (status filename))
# The one place the landing pane's command is spelled. Its stderr goes nowhere:
# the diff painter never repaints an unchanged row, so error text would stay on
# screen. A redirect inside fish cannot do this -- fish's own errors bypass it.
set -g __tcz_landing_cmd sh -c 'exec fish --no-config "$0" landing 2>/dev/null' $__tcz_self
# A refresh beside the landing app (__tcz_landing_refresh): sh writes what the landing-rows verb prints to <file>.<its pid>.
# The file is its own to remove: when told to end, or within 0.2 s of the app, its parent, being gone, however that ended.
set -g __tcz_landing_refresh_cmd sh -c 'f=$1.$$; test -d "${1%/*}" || mkdir -p "${1%/*}"; shift; trap "rm -f \"\$f\" \"\$f.part\"" EXIT; trap exit HUP INT TERM; fish --no-config "$0" landing-rows "$@" >"$f.part" && mv "$f.part" "$f"; while test -e "$f" && kill -0 $PPID; do sleep 0.2; done' $__tcz_self
# The chooser's project groups, in display order: a project row's category is its group.
set -g __tcz_landing_groups projects workspace work other
# The rows that fold idle projects away, Enter opening each one level: the older row, the inactive row.
set -g __tcz_landing_fold_categories older inactive
# The row categories with no session behind them: an idle project's group, or a row that folds projects away.
set -g __tcz_landing_idle_categories $__tcz_landing_groups $__tcz_landing_fold_categories
# The key that opens the chooser's search.
set -g __tcz_landing_find_key space
# The chooser's search text stops at this many characters; the rest of a paste is drained.
set -g __tcz_landing_find_max 40
# The landing frame's glyphs: the header line, its junction over the divider, the divider and the top line, drawn in
# the mode color, then the pointer, drawn in its section's color. The first three are eighth blocks; for a terminal
# that lacks them, ─ ┬ │ draw the same frame.
set -g __tcz_landing_frame_glyphs ▔ ▕ ▕ ─ ➜
# Folders that are never a project, with $HOME and $TMPDIR (macOS reports /tmp as /private/tmp),
# and trees no folder below which is one either. Read by __tcz_generic_dir and discovery's skip.
set -g __tcz_generic_folders / /tmp /var/tmp /private/tmp /private/var/tmp
set -g __tcz_generic_trees /var/folders /private/var/folders

function __tcz_slugify --description 'argv -> tmux-safe session name ([A-Za-z0-9-])'
    # Callers must pass slugs with -- / -t "=$slug" style protection when handing them to tmux
    # (slug never starts with - after trim, but the contract should be explicit).
    set -l s (string join ' ' -- $argv)
    # Collapse every run of non-alphanumerics — INCLUDING dashes — to a single dash,
    # so an explicit name like "Foo - Bar" slugs to "Foo-Bar", not "Foo---Bar".
    set s (string replace -ra '[^A-Za-z0-9]+' '-' -- "$s")
    set s (string trim -c - -- "$s")
    test -n "$s"; and echo $s; or echo session
end

function __tcz_git_root --argument-names path --description 'pure: walk up from <path> looking for a .git entry, stopping at $HOME or / -- returns the discovered repo root, or nothing if none is found before the walk reaches (and abandons) that boundary. No subprocess -- test -e in a loop, never git rev-parse: this runs per session per pass, and this project spent a whole cycle removing exactly this shape of per-session fork (a macOS process-enumeration tool routing through a root daemon). test -e, not -d, and that is load-bearing: in a linked WORKTREE or a SUBMODULE .git is a regular FILE holding a `gitdir:` pointer, and a -d probe misses both -- a pane inside one would fall back to the deepest directory own basename, exactly the failure this walk exists to fix. This project uses git worktree for its own isolated builds. $HOME and / are themselves eligible (checked, then abandoned on no match) so a path that already IS a repo root resolves to itself; whether a root that IS a generic directory should COUNT as a project is the caller decision -- see __tcz_project_name.'
    set -l p (string replace -r '/+$' '' -- "$argv[1]")
    test -n "$p"; or set p /
    while true
        test -e "$p/.git"; and echo "$p"; and return 0
        if test "$p" = "$HOME"; or test "$p" = "/"
            return 1
        end
        set -l parent (path dirname -- "$p")
        test "$parent" = "$p"; and return 1
        set p "$parent"
    end
end

function __tcz_generic_dir --argument-names path --description 'pure: true when <path> is a folder that is never a project -- $HOME, $TMPDIR, one of __tcz_generic_folders, or one of __tcz_generic_trees or anything below it. Shared by session naming, Claude project discovery and the chooser'"'"'s busy check.'
    set -l p (string replace -r '/+$' '' -- "$path")
    test -n "$p"; or return 0                  # "/" collapses to empty
    contains -- "$p" "$HOME" $__tcz_generic_folders $__tcz_generic_trees; and return 0
    set -l tmpdir (string replace -r '/+$' '' -- "$TMPDIR")
    test -n "$tmpdir"; and test "$p" = "$tmpdir"; and return 0
    for t in $__tcz_generic_trees
        string match -q -- "$t/*" "$p"; and return 0
    end
    return 1
end

function __tcz_project_name --argument-names path --description 'the active pane'"'"'s cwd -> project name, or NOTHING when the directory carries no project meaning. A generic folder (__tcz_generic_dir: $HOME, /, the temp folders) deliberately yields empty so the caller falls back to gen-N rather than naming a session after your home directory or `tmp`. Otherwise: the basename of the nearest git root at or above <path> (__tcz_git_root, stopping at $HOME or /), else <path>'"'"'s own basename when no repo is found -- and a walk result that itself LANDS on a generic folder (a dotfiles repo at $HOME/.git, say) counts as no repo found, so it takes that same basename fallback rather than naming every subdirectory of home after home. The walk exists for exactly one measured case (a pane sitting in a subdirectory of a repo whose own basename is useless, e.g. .../pingy-android/user) and is a no-op everywhere else. Spaces are PRESERVED: this feeds the display layer, and the safe tmux name is slugified separately by the caller.'
    test -n "$path"; or return
    set -l p (string replace -r '/+$' '' -- "$path")
    __tcz_generic_dir "$p"; and return
    set -l root (__tcz_git_root "$p")
    # A walk that lands on a generic folder (a dotfiles repo at $HOME/.git) found no
    # repo: else every non-repo folder under home would be named after home, and
    # __tcz_unique would collide them into name / name-2 / name-3.
    test -n "$root"; and __tcz_generic_dir "$root"; and set root ''
    test -n "$root"; and set p "$root"
    path basename -- "$p"
end

function __tcz_landing_group_roots --description 'pure: the folders whose children make the chooser'"'"'s project groups, in group order -- ~/projects ~/workspace ~/Work. A root itself is never a project.'
    printf '%s\n' $HOME/projects $HOME/workspace $HOME/Work
end

function __tcz_landing_group_of --description 'pure: project folders (argv) -> their chooser groups, one per line: the group of the first root each is below (__tcz_landing_group_roots), else other'
    set -l roots (__tcz_landing_group_roots)
    for folder in $argv
        set -l g other
        set -l i 0
        for root in $roots
            set i (math $i + 1)
            string match -q -- "$root/*" "$folder"; and set g $__tcz_landing_groups[$i]; and break
        end
        echo $g
    end
end

function __tcz_claude_project_of --argument-names folder --description 'pure: a Claude conversation'"'"'s folder -> its project folder, or nothing. A folder inside a git repo -> the repo root; a linked worktree -> its main repository (its .git is a file reading `gitdir: <repo>/.git/worktrees/<name>`); never a generic folder (__tcz_generic_dir) or a group root (__tcz_landing_group_roots). No subprocess.'
    set -l p (string replace -r '/+$' '' -- "$folder")
    set -l roots (__tcz_landing_group_roots)
    set -l root (__tcz_git_root "$p")
    # A repo rooted at a generic folder or a group root (a dotfiles repo at $HOME) is no repo.
    if test -n "$root"; and not __tcz_generic_dir "$root"; and not contains -- "$root" $roots
        set p $root
        # test -r first: a failed `<` redirect prints a warning that 2>/dev/null cannot catch.
        if test -f "$p/.git"; and test -r "$p/.git"
            read -l line < "$p/.git"
            set -l gitdir (string replace -r '^gitdir:\s*' '' -- "$line")
            string match -q -- '/*' "$gitdir"; or set gitdir "$p/$gitdir"
            set -l main (string replace -rf '/\.git/worktrees/[^/]+/*$' '' -- (path normalize -- "$gitdir"))
            test -n "$main"; and set p $main
        end
    end
    __tcz_generic_dir "$p"; and return 1
    contains -- "$p" $roots; and return 1
    echo $p
end

function __tcz_landing_projects_at --argument-names folder --description 'pure: the known projects (argv[2..]) that <folder> is in, one per line, or nothing: the project it maps to (__tcz_claude_project_of), and each one above it that is no git repo (~/Work/myEMS, whose api/ and web/ are repos).'
    set -l known $argv[2..]
    set -l proj (__tcz_claude_project_of "$folder")
    test -n "$proj"; and contains -- "$proj" $known; and echo $proj
    set -l up (path dirname -- "$folder")
    while string match -qr -- '^/.' "$up"
        contains -- "$up" $known; and not test -e "$up/.git"; and echo $up
        set up (path dirname -- "$up")
    end
end

function __tcz_display_name --argument-names category project task --description 'compose what a human reads: "project · task" for a claude session, the project alone for anything else. The task is DELIBERATELY ignored outside the claude category — that is what stops a node dev server reading as `node`. Uses U+00B7, the same separator the status bar already puts between fields. Returns nothing when there is neither a project nor a task, leaving the caller on the tmux name.'
    if test "$category" = claude; and test -n "$project"; and test -n "$task"
        echo "$project · $task"
        return
    end
    test -n "$project"; and echo "$project"; and return
    test "$category" = claude; and test -n "$task"; and echo "$task"
end

function __tcz_title_name --description 'claude pane title -> display name, or empty if unusable'
    # A trusted claude title always begins with a leading status-glyph WORD
    # (one or more non-space codepoints) followed by a space.
    # If that prefix is absent the title cannot be reliably parsed, so return nothing.
    string match -qr '^\S+\s' -- "$argv[1]"; or return
    set -l t (string replace -r '^\S+\s+' '' -- "$argv[1]")
    string match -qr '[A-Za-z0-9]' -- "$t"; and echo $t
end

function __tcz_free_name --argument-names prefix --description '<prefix>, then taken names -> smallest free <prefix>-N (N from 1)'
    set -l taken $argv[2..]
    set -l n 1
    while contains -- "$prefix-$n" $taken
        set n (math $n + 1)
    end
    echo "$prefix-$n"
end

function __tcz_unique --description '__tcz_unique <desired> <taken...> -> collision-free name'
    set -l desired $argv[1]
    set -l taken $argv[2..]
    if not contains -- $desired $taken
        echo $desired
        return
    end
    set -l n 2
    while contains -- "$desired-$n" $taken
        set n (math $n + 1)
    end
    echo "$desired-$n"
end

# --- non-Linux pid table: ONE ps snapshot per pass ---------------------------
# macOS has no /proc, so every pid helper takes its fallback branch — and
# /usr/bin/pgrep on macOS links libsysmon.dylib, delegating enumeration to the
# /usr/libexec/sysmond ROOT DAEMON, which walks every process AND every thread
# per call. Measured on macwork 2026-08-17: ~4 of 14 cores in sysmond, 0.4%
# idle, fan at 63%, from 56 subprocess spawns per pass at ~17 passes/second.
# /bin/ps is libsysmon-clean, so on macOS the intuition inverts: pgrep is the
# expensive primitive and ps is the cheap one. Two ps spawns answer all three
# helpers for all pids, and take pgrep invocations to ZERO — which removes
# sysmond from the path entirely, since it is only reachable via pgrep.
#
# Two spawns rather than one because BOTH `comm` and `args` can contain spaces,
# so each needs to be the last column of its own snapshot. Still 28x better.
#
# Lifetime is one PASS, not one process: every caller today is a one-shot
# `fish --no-config <script> <verb>` where those coincide, but __tcz_main
# flushes on entry so a long-lived shell could never be served a stale table.
function __tcz_ps_flush --description 'drop the per-pass ps snapshot so the next lookup rebuilds it'
    # GLOB, not regex: `string match -r` returns the MATCHED SUBSTRING, so a
    # prefix pattern yields the literal prefix and `set -e` erases a variable
    # that does not exist while every real entry survives. The symptom is
    # duplicate pids accumulating in the kids index across loads, not an error.
    for v in (set --names | string match '__tcz_ps_*')
        set -e $v
    end
end

function __tcz_ps_load --description 'build the per-pass pid table from ONE ps snapshot pair (pid/ppid/comm and pid/args), keyed into per-pid globals. No-op once loaded.'
    set -q __tcz_ps_loaded; and return
    set -g __tcz_ps_loaded 1
    for line in (ps -A -ww -o pid=,ppid=,comm= 2>/dev/null)
        set -l m (string match -r '^\s*(\d+)\s+(\d+)\s+(.+)$' -- $line)
        test (count $m) -eq 4; or continue
        set -l raw (string trim -- $m[4])
        # `--`: a login shell's comm is "-fish"/"-bash"; without it path basename
        # parses the leading dash as an option and errors (macOS pane shells).
        test -n "$raw"; and set -g __tcz_ps_comm_$m[2] (path basename -- $raw)
        set -ga __tcz_ps_kids_$m[3] $m[2]
    end
    for line in (ps -A -ww -o pid=,args= 2>/dev/null)
        set -l m (string match -r '^\s*(\d+)\s+(.+)$' -- $line)
        test (count $m) -eq 3; or continue
        set -g __tcz_ps_args_$m[2] (string trim -- $m[3])
    end
end

# --- global @tmux_lives_* option table: ONE `tmux show -g` snapshot per pass -
# Mirrors __tcz_ps_load exactly: nine `show -gv @tmux_lives_…` calls (one call
# per key), measured in production, collapse to the one bulk read `tmux show
# -g` already proven (live server) to return all 37 @tmux_lives_* globals at
# once. This first cut covers the THREE global keys the categorizer reads by a
# literal, non-parameterized name: tabs_color, heal_interval, heal_at.
#
# tick-call-batching task 5: the per-tty emit-cache keys
# (@tmux_lives_emit_<tty>_<field>) were left OUT of this table by task 2 on
# purpose, pending the write-after-read audit — NOT because `show -g`'s bulk
# read doesn't already carry them (it does; the parse loop below has no key
# filter). __tcz_emit_get now reads them through __tcz_tmux_global exactly
# like tabs_color/heal_interval/heal_at, and __tcz_emit_set WRITE-THROUGHS the
# memo entry the instant it writes (see its own docstring) rather than
# invalidating-and-reloading: a reload would re-issue this task's own
# just-collapsed four-call batch, which defeats the point. That write-through
# is what makes __tcz_recolor's force-mode re-read (right after its own
# dedup-mode pass may have just written the same key, earlier in the same
# tick) see the fresh value instead of a stale one — the exact read-after-
# write hazard this comment used to flag as unsolved.
#
# One residual gap, found by direct probe against a real server (not assumed):
# `tmux show -g`'s bulk format has no escape for an embedded TAB (it prints
# the literal two bytes `\` `t`, indistinguishable from a value that legitimately
# contains that same two-character text) and DROPS an embedded newline entirely
# (verified: "line1\nline2" round-trips as "line1line2", with no representation
# at all — a hard limit of tmux's own encoder, not of __tcz_tmux_unquote).
# Verified SAFE for what actually reaches this table: hex colours, and title
# text containing unicode, embedded quotes, and embedded backslashes all
# round-trip byte-for-byte (probed live). The one path a tab could reach here
# is a composed title incorporating an externally-set @tmux_lives_name that
# itself contains a literal tab (the case Task 3 built greedy-last-field
# handling for) — worst case on a stale first-of-pass read is a spurious
# "changed" dedup verdict, i.e. one harmless extra re-emit, never a wrong
# display and never a stuck one (the very next tick's fresh load — or, within
# the same pass, __tcz_emit_set's own write-through — corrects it). Judged not
# worth a fragile ordered multi-escape unescaper for a redraw-only, self-
# healing edge case; documented rather than silently shipped.
function __tcz_tmux_flush --description 'drop the per-pass tmux global-@option snapshot so the next lookup rebuilds it'
    # GLOB, not regex — the exact trap __tcz_ps_flush already carries a comment
    # for: `string match -r` with a prefix PATTERN returns the MATCHED
    # SUBSTRING, so a regex flush here would erase a variable literally named
    # `__tcz_tmux_` while every real per-key entry (including the loaded
    # sentinel, itself named with the same prefix) silently survives. A glob
    # has no such failure mode.
    for v in (set --names | string match '__tcz_tmux_*')
        set -e $v
    end
end

function __tcz_tmux_load --description 'build the per-pass tmux read-side memo from TWO calls: ONE `tmux show -g` for every global @tmux_lives_* option (keyed into per-key globals, key = the option name with the @tmux_lives_ prefix stripped), and ONE `tmux list-sessions -F` for every session-scoped field this pass might need (tick-call-batching task 3): session_name/attached/last_attached/path/created plus @tmux_lives_claude, @tmux_auto_name, @tmux_lives_display, @tmux_lives_claude_ran and @tmux_lives_name -- the same format __tcz_snapshot already read for #{@tmux_lives_name} alone, extended. Kept in PARALLEL ARRAYS indexed by row order, not a dynamic `set -g field_$name` -- __tcz_categorize'"'"'s own comment already documents why: a session name can contain a space (silent wrong concatenation) or other characters (an outright `set` error), and neither fails loudly. @tmux_lives_name stays LAST and greedy: it is written by an EXTERNAL app (e.g. neurotto), so unlike the other four (all written only by tmux-lives itself, via __tcz_slugify, a plain/`project · task` composition or a pane path) it may contain a literal tab -- only one field in a tab-separated row can safely be greedy, and this is the one the pre-task-3 format already treated that way. No-op once loaded (per pass).'
    set -q __tcz_tmux_loaded; and return
    set -g __tcz_tmux_loaded 1
    for line in (tmux show -g 2>/dev/null)
        set -l m (string match -r '^@tmux_lives_(\S+)\s+(.*)$' -- $line)
        test (count $m) -eq 3; or continue
        set -g __tcz_tmux_g_$m[2] (__tcz_tmux_unquote $m[3])
    end
    set -l TAB (printf '\t')
    set -l sfmt (printf '#{session_name}\t#{session_attached}\t#{session_last_attached}\t#{session_path}\t#{session_created}\t#{@tmux_lives_claude}\t#{@tmux_auto_name}\t#{@tmux_lives_display}\t#{@tmux_lives_claude_ran}\t#{@tmux_lives_name}')
    for line in (tmux list-sessions -F $sfmt 2>/dev/null)
        set -l f (string split -m 9 $TAB -- $line)   # name is last; keep an embedded tab whole
        test (count $f) -ge 10; or continue
        set -ga __tcz_tmux_sess_names $f[1]
        set -ga __tcz_tmux_sess_attached $f[2]
        set -ga __tcz_tmux_sess_lastattached $f[3]
        # Field 4 (#{session_path}) has no accessor any more — naming reads the
        # active pane's cwd instead — but it stays in sfmt and stays captured
        # here BECAUSE the split is positional: removing it would renumber
        # fields 5-10 onto the wrong accessors, silently.
        set -ga __tcz_tmux_sess_path $f[4]
        set -ga __tcz_tmux_sess_created $f[5]
        set -ga __tcz_tmux_sess_claude $f[6]
        set -ga __tcz_tmux_sess_auto $f[7]
        set -ga __tcz_tmux_sess_display $f[8]
        set -ga __tcz_tmux_sess_ran $f[9]
        set -ga __tcz_tmux_sess_name $f[10]
    end
end

function __tcz_tmux_unquote --argument-names raw --description 'pure: one VALUE token from a `tmux show -g` bulk line -> the raw value `tmux show -gv` would return for the same key. Handles exactly what every @tmux_lives_* value this project writes actually needs: a bare token (heal_interval/heal_at, plain integers, and any other bare token — tmux still doubles an embedded backslash even outside quotes, so that is unescaped too), a double-quoted token with the embedded quote/backslash unescaped (tabs_color, an #RRGGBB hex — tmux quotes on the leading #), and the empty-value quoting (two single quotes). This is NOT a general tmux-vis unescaper: no \t/\n/octal/$-escape handling, and tmux'"'"'s choice of single-quote wrapping (used for some values containing an embedded " with no '"'"') is not recognised at all — verified by direct probe that none of this is reachable for tabs_color/heal_interval/heal_at (always a bare integer or a #-led hex, both round-tripped exactly), so a future key with a wilder value must extend this.'
    test "$raw" = "''"; and return
    if string match -qr '^".*"$' -- "$raw"
        set -l inner (string sub -s 2 -e -1 -- "$raw")
        set inner (string replace -a '\\"' '"' -- "$inner")
        set inner (string replace -a '\\\\' '\\' -- "$inner")
        printf '%s\n' "$inner"
    else
        printf '%s\n' (string replace -a '\\\\' '\\' -- "$raw")
    end
end

function __tcz_tmux_global --argument-names key --description 'read the memoized value of global @tmux_lives_<key> (loads __tcz_tmux_load on first use this pass; empty and unset are indistinguishable, matching `show -gv`s own behaviour on an unset option)'
    __tcz_tmux_load
    set -l v __tcz_tmux_g_$key
    set -q $v; and printf '%s\n' $$v
end

function __tcz_tmux_sess_index --argument-names session --description 'index of <session> in the per-pass session table (loads __tcz_tmux_load on first use this pass), or nothing if not found / no server. Keyed by the RAW session name (matching #{session_name}) -- never a __tcz_session_target-resolved target, which is a differently-shaped string ("=name:") that would never match. This is also why callers below need no target-resolution handling at all: a local array lookup by name has no -t misresolution to sidestep in the first place.'
    __tcz_tmux_load
    contains -i -- "$session" $__tcz_tmux_sess_names
end

function __tcz_tmux_sess_claude --argument-names session --description 'memoized @tmux_lives_claude for <session> -- the pre-write snapshot for this pass. This is exactly what __tcz_set_claude_opt'"'"'s dedup read wants (compare against the about-to-be-written value, then write); nothing else in a pass reads @tmux_lives_claude, so there is no later reader for that write to make stale.'
    set -l i (__tcz_tmux_sess_index "$session")
    test -n "$i"; and printf '%s\n' $__tcz_tmux_sess_claude[$i]
end

function __tcz_tmux_sess_ran --argument-names session --description 'memoized @tmux_lives_claude_ran for <session>: a folder of the project claude last ran in there, or nothing. __tcz_set_claude_ran writes it once per pass, with no reader after it.'
    set -l i (__tcz_tmux_sess_index "$session")
    test -n "$i"; and printf '%s\n' $__tcz_tmux_sess_ran[$i]
end

function __tcz_tmux_sess_auto --argument-names session --description 'memoized @tmux_auto_name for <session>. Safe with no invalidation: its only reader (__tcz_owned) is always called, for a given session, strictly before that same session'"'"'s own @tmux_auto_name write later in the same __tcz_categorize/__tcz_claim pass -- both of which flush this memo at their own entry, so it is fresh for the whole call regardless of caller.'
    set -l i (__tcz_tmux_sess_index "$session")
    test -n "$i"; and printf '%s\n' $__tcz_tmux_sess_auto[$i]
end

function __tcz_tmux_sess_name --argument-names session --description 'memoized @tmux_lives_name (the external claim) for <session>. Safe to memoize with NO invalidation, unconditionally: this option is written only by other apps (e.g. neurotto), never by tmux-lives itself, so no in-pass write can ever make it stale.'
    set -l i (__tcz_tmux_sess_index "$session")
    test -n "$i"; and printf '%s\n' $__tcz_tmux_sess_name[$i]
end

# __tcz_tmux_sess_path (the accessor) is GONE. #{session_path} was superseded
# for naming by the project-from-pane-cwd design (2026-08-19/20) -- it is never
# better than the active pane's live cwd, since the two agree until a `cd` and
# the pane path is right after one -- which left the accessor with zero callers
# in production and in the suite. This repo deleted __tmux_lives_theme_schemes
# for exactly that reason, so this follows suit rather than being "left
# defined". The FORMAT FIELD and the $__tcz_tmux_sess_path array it fills stay
# (see __tcz_tmux_load): field 4 of sfmt is positional, and dropping it would
# silently renumber fields 5-10 onto the wrong accessors.

function __tcz_tmux_activepath --argument-names session --description 'memoized active-pane cwd for <session> this pass (project-from-pane-cwd design, 2026-08-19/20) -- the cwd of the active pane of <session>'"'"'s active window, i.e. the one you'"'"'d see if you attached. Populated by __tcz_snapshot'"'"'s own pane walk as a side effect (zero extra tmux calls: the SAME list-panes row __tcz_snapshot already fetches for category aggregation carries #{pane_current_path}), re-keyed by __tcz_categorize on a successful rename exactly like __tcz_tmux_sess_names. Empty when no __tcz_snapshot has run yet this pass (the on-attach -> __tcz_retitle path has no preceding categorize/snapshot call) or when <session> is outside a narrowed snapshot'"'"'s one-session scope -- callers fall back to a live per-session lookup in that case, same pattern as @tmux_lives_display.'
    set -l i (contains -i -- "$session" $__tcz_tmux_activepath_names)
    test -n "$i"; and printf '%s\n' $__tcz_tmux_activepath_paths[$i]
end

# --- pane-walk memo: ONE list-panes fetch per session, shared across the whole
# pass (tick-call-batching task 4) ---------------------------------------
# __tcz_snapshot already issues the canonical pane walk for a pass (-a
# unnarrowed, or -s -t <only> narrowed -- see its own docstring) to build its
# category/claude aggregation. It now ALSO stashes every parsed pane row
# (session/cmd/pid/title) into these same parallel arrays as it goes, so
# __tcz_set_claude_opt and __tcz_session_has_claude -- both of which used to
# issue their OWN separate `list-panes -s -t <session>` call, per session and
# per client respectively -- can read the SAME walk instead of repeating it.
#
# A session __tcz_snapshot never touched this pass (there is no preceding
# categorize/snapshot call at all -- e.g. the on-attach -> __tcz_retitle path,
# which fires straight off a client-attached hook) is simply not pre-loaded;
# __tcz_tmux_panes falls back to exactly the one live per-session call this
# replaces, so this is strictly load-bearing-neutral in the worst case and a
# real reduction whenever __tcz_snapshot already walked that session in the
# same pass.
#
# Deliberately NOT a `-a` fallback on a miss: that would defeat the narrowed
# (fish_postexec) pass, whose entire point is touching only its own $only
# session (see __tcz_snapshot's own docstring) -- a miss stays scoped to the
# one session actually being asked for.
function __tcz_tmux_pane_fetch --argument-names session --description 'internal: one live -s -t list-panes call for <session> (cmd/pid/title), appended into the shared per-pass pane memo and marking <session> loaded. Called only by __tcz_tmux_panes on a cache miss.'
    set -l TAB (printf '\t')
    for line in (tmux list-panes -s -t (__tcz_session_target "$session") -F "#{pane_current_command}$TAB#{pane_pid}$TAB#{pane_title}" 2>/dev/null)
        set -l f (string split -m 2 $TAB -- $line)   # title last, greedy
        test (count $f) -ge 2; or continue
        set -ga __tcz_tmux_pane_sess $session
        set -ga __tcz_tmux_pane_cmd $f[1]
        set -ga __tcz_tmux_pane_pid $f[2]
        set -ga __tcz_tmux_pane_title "$f[3]"
    end
    set -ga __tcz_tmux_pane_loaded $session
end

function __tcz_tmux_panes --argument-names session --description 'memoized "cmd<TAB>pid<TAB>title" rows, one per pane, for <session> this pass -- shared by __tcz_set_claude_opt and __tcz_session_has_claude. Already covered by __tcz_snapshot'"'"'s own walk this pass costs nothing here at all; a session it never touched falls back to __tcz_tmux_pane_fetch (one live call, same as before), cached so a second reader of the same session later in the pass is free.'
    contains -- "$session" $__tcz_tmux_pane_loaded; or __tcz_tmux_pane_fetch "$session"
    for i in (seq (count $__tcz_tmux_pane_sess))
        test "$__tcz_tmux_pane_sess[$i]" = "$session"; and printf '%s\t%s\t%s\n' "$__tcz_tmux_pane_cmd[$i]" "$__tcz_tmux_pane_pid[$i]" "$__tcz_tmux_pane_title[$i]"
    end
end

# --- client memo: ONE list-clients fetch per pass, shared by __tcz_recolor
# and __tcz_retitle (tick-call-batching task 5) ---------------------------
# Deliberately its OWN lazy trigger, NOT folded into __tcz_tmux_load'"'"'s
# upfront batch. __tcz_categorize'"'"'s own reads trigger THAT load early --
# before its per-session rename loop runs -- so a client'"'"'s #{client_session}
# captured at that point would show the PRE-rename name for any client
# attached to a session __tcz_categorize is about to rename, which is exactly
# the staleness this task exists to prevent. Loading on first use instead
# means that in the tick pass (categorize, then recolor/retitle in sequence)
# this always fires AFTER every rename has already happened, reproducing the
# timing the two separate live list-clients calls it replaces already had --
# a client that attaches or detaches strictly between two same-pass readers
# (recolor's dedup call and retitle's, or the later heal-triggered force
# recolor) is not re-observed, but that is no different from today: a
# just-attached client is handled immediately by __tcz_on_attach regardless of
# the tick, and any drift is caught by the very next tick ~status-interval
# later, exactly like every other snapshot-once-per-pass read in this file.
function __tcz_tmux_clients --description 'memoized "pid<TAB>tty<TAB>session" rows, one per attached client, for this pass -- the union of the fields __tcz_recolor and __tcz_retitle used to fetch with their own separate list-clients calls. No-op once loaded (per pass); see the comment above for why this loads lazily rather than as part of __tcz_tmux_load'"'"'s upfront batch.'
    if not set -q __tcz_tmux_cli_loaded
        set -g __tcz_tmux_cli_loaded 1
        set -l TAB (printf '\t')
        for line in (tmux list-clients -F "#{client_pid}$TAB#{client_tty}$TAB#{client_session}" 2>/dev/null)
            set -ga __tcz_tmux_cli_rows "$line"
        end
    end
    for line in $__tcz_tmux_cli_rows
        printf '%s\n' $line
    end
end

function __tcz_pid_comm --description 'pid -> executable name (portable: /proc on Linux, one shared ps snapshot elsewhere)'
    set -l pid $argv[1]
    test -n "$pid"; or return
    if test -r /proc/self/comm; and not set -q tcz_force_ps
        cat /proc/$pid/comm 2>/dev/null
    else
        __tcz_ps_load
        set -l v __tcz_ps_comm_$pid
        set -q $v; and printf '%s\n' $$v
    end
end

function __tcz_pid_cmdline --description 'pid -> space-joined argv (portable: /proc on Linux, ps elsewhere)'
    set -l pid $argv[1]
    test -n "$pid"; or return
    if test -r /proc/self/comm; and not set -q tcz_force_ps
        string split0 < /proc/$pid/cmdline 2>/dev/null | string join ' '
    else
        __tcz_ps_load
        set -l v __tcz_ps_args_$pid
        set -q $v; and printf '%s\n' $$v
    end
end

function __tcz_pid_environ --description 'pid -> environment KEY=VALUE lines (portable: /proc on Linux, ps elsewhere; test seam tmux_lives_fake_environ)'
    if set -q tmux_lives_fake_environ
        printf '%s\n' $tmux_lives_fake_environ
        return
    end
    set -l pid $argv[1]
    test -n "$pid"; or return
    if test -r /proc/self/comm; and not set -q tcz_force_ps
        tr '\0' '\n' < /proc/$pid/environ 2>/dev/null
    else
        # Memoized per pid in the SAME per-pass table (the __tcz_ps_ prefix means
        # __tcz_ps_flush clears it), because this runs twice per attached client:
        # 18 of the 20 ps spawns left in a tick after the snapshot landed.
        # Deliberately NOT folded into __tcz_ps_load: a whole-machine `ps -Aeww`
        # would carry every process's entire environment, a worse trade than one
        # spawn per client. `eww` (not `e`) because BSD ps truncates its last
        # column at 79 columns with no tty — the same reason both snapshots
        # above carry `-ww`. An empty result caches as an empty list, which
        # `set -q` still reports as set, so a dead pid is not re-probed.
        set -l v __tcz_ps_environ_$pid
        set -q $v; or set -g $v (ps eww -p $pid 2>/dev/null | string collect)
        printf '%s\n' $$v
    end
end

function __tcz_pid_children --description 'pid -> direct child pids (portable: /proc on Linux, one shared ps snapshot elsewhere)'
    set -l pid $argv[1]
    test -n "$pid"; or return
    # `pgrep -P` walks every entry in /proc on each call, so it costs whatever the
    # host's process count costs — measured at ~140 ms on a 400-process Docker host
    # versus ~2 ms for this read. The tick called it 10x, which was 77% of a 1.9 s
    # tick and kept ~2 cores busy. Union across task/*: a multi-threaded process
    # forks from whichever thread ran, and `children` is per-thread. An unmatched
    # glob yields no iterations silently, which matters because this function's
    # stderr would land in the status bar.
    #
    # The fallback no longer calls pgrep AT ALL. On macOS pgrep is a sysmond
    # client and was the whole storm; the shared ps snapshot answers this from
    # a reverse ppid index built in the same two spawns as comm and args.
    if test -r /proc/self/comm; and not set -q tcz_force_ps
        for f in /proc/$pid/task/*/children
            string split -n ' ' <$f 2>/dev/null
        end
    else
        __tcz_ps_load
        set -l v __tcz_ps_kids_$pid
        set -q $v; and printf '%s\n' $$v
    end
end

function __tcz_client_terminal --argument-names pid --description 'client pid -> shellfish|iterm2|other, from LC_TERMINAL in the client process environ (__tcz_pid_environ; tmux_lives_fake_environ seam). The terminals that take per-tab color/title escapes.'
    # Substring match: works for Linux per-line environ AND macOS single-line `ps eww`.
    set -l env (__tcz_pid_environ $pid)
    if string match -q '*LC_TERMINAL=ShellFish*' -- $env
        echo shellfish
    else if string match -q '*LC_TERMINAL=iTerm2*' -- $env
        echo iterm2
    else
        echo other
    end
end

function __tcz_client_is_shellfish --argument-names pid --description 'true if the client process environment contains LC_TERMINAL=ShellFish (wrapper: __tcz_client_terminal = shellfish)'
    test (__tcz_client_terminal $pid) = shellfish
end

function __tcz_client_device --argument-names pid --description 'client pid -> its device: the first field of SSH_CONNECTION in its environment, else local'
    # Anchored on start-of-line or a space: Linux environ is one KEY=VALUE per
    # line, macOS `ps eww` is one space-separated line.
    set -l m (__tcz_pid_environ $pid | string match -rg '(?:^|\s)SSH_CONNECTION=(\S+)')
    test -n "$m[1]"; and echo $m[1]; or echo local
end

function __tcz_emit_barcolor --argument-names tty color --description 'write the ShellFish setbarcolor OSC for <color> to <tty> (non-passthrough; client-tty level)'
    test -n "$color"; or return 0
    printf '\033]6;settoolbar://?ver=2&color=%s\a' (printf '%s' "$color" | base64 | string join '') > $tty
end

function __tcz_emit_itermtab --argument-names tty hex --description 'write iTerm2 tab-color escapes (OSC 6 triplet) to a client tty; non-hex -> the reset escape. The iTerm side of the ShellFish bar-color mirror.'
    set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- "$hex")
    if test (count $m) -eq 3
        set -l r (math "0x$m[1]")
        set -l g (math "0x$m[2]")
        set -l b (math "0x$m[3]")
        printf '\e]6;1;bg;red;brightness;%d\a\e]6;1;bg;green;brightness;%d\a\e]6;1;bg;blue;brightness;%d\a' $r $g $b > $tty 2>/dev/null
    else
        printf '\e]6;1;bg;*;default\a' > $tty 2>/dev/null
    end
end

function __tcz_emit_key --argument-names tty --description 'sanitize a client tty into an @option-safe key (/dev/pts/9 -> devpts9)'
    string replace -ra '[^a-zA-Z0-9]' '' -- "$tty"
end
function __tcz_emit_get --argument-names tty field --description 'read the last-emitted <field> (title|color) cached for <tty>. tick-call-batching task 5: served from the per-pass global @option memo (__tcz_tmux_global) instead of its own `show -gv` call -- the key composed here is one this table already carries out of __tcz_tmux_load'"'"'s single `show -g`, per that function'"'"'s own docstring. Correct for a same-pass read after an earlier same-pass write ONLY because __tcz_emit_set write-throughs this exact memo entry on every write -- see its docstring.'
    __tcz_tmux_global emit_(__tcz_emit_key $tty)_$field
end
function __tcz_emit_set --argument-names tty field value --description 'cache the last-emitted <field> (title|color) for <tty>: writes tmux'"'"'s global @option AND the memoized copy of that SAME key in the same call (tick-call-batching task 5), so a later same-pass reader (__tcz_recolor'"'"'s force-mode pass re-reads the very key its own dedup-mode pass may have just written, earlier in the same tick) sees this write instead of a stale pre-write snapshot. Write-through, not invalidate-and-reload: erasing just this one memo key would make a later read see "unset" (wrong -- it has a value, just not a cached one); reloading the whole per-pass table would re-issue the four-call batch this cycle exists to avoid. __tcz_tmux_load is called first so this is well-defined even as the very first tmux read/write of a pass (every current call site already triggers a load before reaching here, but this makes that a guarantee, not an accident).'
    tmux set -g @tmux_lives_emit_(__tcz_emit_key $tty)_$field "$value" 2>/dev/null
    __tcz_tmux_load
    set -g __tcz_tmux_g_emit_(__tcz_emit_key $tty)_$field "$value"
end

function __tcz_hostname --description 'short hostname (cache + test seam: tmux_lives_hostname)'
    if not set -q tmux_lives_hostname; or test -z "$tmux_lives_hostname"
        set -g tmux_lives_hostname (hostname -s 2>/dev/null)
        test -n "$tmux_lives_hostname"; or set -g tmux_lives_hostname (uname -n 2>/dev/null | string split -f1 .)
    end
    echo $tmux_lives_hostname
end

function __tcz_host_kind --description 'remote|local: universal tmux_lives_host_kind override, else SSH env, else local'
    if set -q tmux_lives_host_kind; and test -n "$tmux_lives_host_kind"
        echo $tmux_lives_host_kind; return
    end
    if test -n "$SSH_CONNECTION"; or test -n "$SSH_TTY"
        echo remote; return
    end
    echo local
end

function __tcz_dir_display --argument-names path --description 'path -> display dir: $HOME as ~, else basename'
    test -n "$path"; or return 0
    test "$path" = "$HOME"; and echo '~'; or basename -- "$path"
end

function __tcz_format_title --description 'host, dir, is_claude(0/1) -> "[<h>] <dir>[ (C)]", where <h> is the host'"'"'s FIRST CHARACTER only. The ShellFish/iTerm2 tab strip is the scarcest space in this UI -- several tabs share one row -- and the host is the least surprising thing on it, so it gets one column rather than a whole word plus a colon. An empty host degrades to the bare dir, never an empty bracket.'
    set -l h (string sub -l 1 -- "$argv[1]")
    set -l s "$argv[2]"
    test -n "$h"; and set s "[$h] $s"
    test "$argv[3]" = 1; and set s "$s (C)"
    echo $s
end

function __tcz_status_identity --description 'pure: the centre identity format. Collapsed so a claude session shows ONE readable "✦ name" — NOT "slug ✦ name" (the session slug is slugify(--name), so the old append-form doubled it). Precedence, claim outermost: @tmux_lives_name, else @tmux_lives_display (the project[/task] name __tcz_categorize writes), else the claude --name (claude branch) / session_name (non-claude branch).'
    # claude session (@tmux_lives_claude set): "✦ " + (@tmux_lives_name, else @tmux_lives_display, else the claude name).
    # otherwise: @tmux_lives_name, else @tmux_lives_display, else the session slug.
    # @tmux_lives_name is an EXTERNAL claim (written by other apps, e.g. neurotto — never
    # by this repo) and must stay OUTERMOST on both branches so that integration keeps
    # winning everywhere.
    echo '#{?#{!=:#{@tmux_lives_claude},},#[fg=#{@tmux_lives_mark_fg}]✦#[fg=#{@tmux_lives_text_fg}] #{?#{!=:#{@tmux_lives_name},},#{@tmux_lives_name},#{?#{!=:#{@tmux_lives_display},},#{@tmux_lives_display},#{@tmux_lives_claude}}},#{?#{!=:#{@tmux_lives_name},},#{@tmux_lives_name},#{?#{!=:#{@tmux_lives_display},},#{@tmux_lives_display},#{session_name}}}}'
end

function __tcz_status_right_merge --argument-names current ours --description 'pure: merge our status-right content with any FOREIGN #() interpolation already there -> "<foreign prefix><ours>". The prefix is whatever precedes our marker, kept ONLY when it contains a #( command interpolation — so tmux\'s DEFAULT status-right is replaced while a plugin hook survives. Why: tmux-continuum schedules its autosave by PREPENDING #(continuum_save.sh) to status-right; the status bar refresh IS its scheduler (no daemon, no timer), so a bare `set -g status-right` discards it and session snapshots stop permanently and silently.'
    set -l marker '#{T:@tmux_lives_status_right}'
    # Truncate at the marker (regex-escaped — it is full of format punctuation).
    # No match leaves $current intact, which is what we want when the marker is
    # absent: a plugin may have set status-right before we ever ran.
    set -l re (string escape --style=regex -- "$marker")
    set -l pre (string replace -r -- "$re"'.*$' '' "$current")
    # Keep the prefix ONLY if it is nothing but command interpolations and space.
    # A looser "contains #(" test would weld a user's own decorated status-right on
    # forever — `#(uptime) %H:%M` would render their clock next to ours with no way
    # to remove it. tmux's DEFAULT status-right has no #() at all and is dropped here,
    # which is the point: otherwise we'd paint the default clock beside our own.
    # KNOWN LIMIT: a group ends at its first `)`, so a hook whose command contains a
    # literal `)` is not recognised and gets dropped. Still strictly better than the
    # assignment this replaces, which preserved nothing at all. Test pins the shape.
    string match -qr '^(\s*#\([^)]*\)\s*)+$' -- "$pre"; or set pre ''
    printf '%s\n' "$pre$ours"
end

function __tcz_status_right_install --argument-names color --description 'install our status-right content without discarding a foreign #() hook, and a copy of it in @tmux_lives_right. Called from the managed fragment via run-shell (plain run-shell is SYNCHRONOUS in tmux 3.3a, so the value lands before the fragment finishes sourcing).'
    # Must reproduce byte-for-byte what the fragment used to assign, so that a
    # re-install replaces our old rendering rather than stacking a second copy —
    # this is what `setup color` relies on when the baked colour changes.
    set -l ours (string join '' '#{T:@tmux_lives_status_right}' \
        '#(fish --no-config ' $__tcz_self ' tick ' "'$color'" ')')
    set -l cur (tmux show -gv status-right 2>/dev/null)
    set -l merged (__tcz_status_right_merge "$cur" "$ours")
    tmux set -g status-right "$merged"
    # A session's own status-right hides the global one, and a format cannot read past it: the bar shows this there.
    tmux set -g @tmux_lives_right "$merged"
end

function __tcz_status_format --description 'pure: the status-format[0] string (all tunables are @options; right zone renders status-right so tick/continuum survive). An app cannot break it with its own status-right, colors it with status-style, and shows its state after the name with @tmux_lives_state.'
    # PUA glyphs via codepoints (never paste literal PUA): powerline slants.
    set -l slantR (printf '\U0000e0b0')   # right-pointing, closes a left-anchored cap
    set -l slantL (printf '\U0000e0b2')   # left-pointing, opens a right-anchored cap
    # The cap background follows the mode: prefix -> prefix color, resize -> resize color, else the base cap bg.
    set -l capbg '#{?client_prefix,#{@tmux_lives_prefix_color},#{?#{==:#{client_key_table},tmuxlives-resize},#{@tmux_lives_resize_color},#{@tmux_lives_cap_bg}}}'
    set -l glyph '#{?#{==:#{@tmux_lives_host_kind},remote},#{@tmux_lives_glyph_remote},#{@tmux_lives_glyph_local}}'
    set -l win '#{W:#{T:window-status-format}#{?window_end_flag,,#{T:window-status-separator}},#{T:window-status-current-format}#{?window_end_flag,,#{T:window-status-separator}}}'
    set -l id (__tcz_status_identity)
    # An app's state, as styled text after the name; its style ends with it. Cut at 30 columns: tmux trims a center that
    # is too long from both ends, the name with it.
    set -l state '#{?#{!=:#{@tmux_lives_state},}, #{=/30/…:@tmux_lives_state}#[default],}'
    # host cap (far left): styled segment + slant into the bar, then the window list (flat). bg=default is the bar's
    # own background, a session's status-style included.
    set -l hostcap "#[fg=#{@tmux_lives_cap_fg},bg=$capbg] $glyph #{host_short} #[fg=$capbg,bg=default,none]$slantR#[default]"
    # centre: prefix chevron, then the resize badge, else identity + state
    set -l centre "#{?client_prefix,❯ ,}#{?#{==:#{client_key_table},tmuxlives-resize},◇ RESIZE ◇  #[fg=#{@tmux_lives_cap_fg}]arrows move · x kill · esc/enter done,#[fg=#{@tmux_lives_text_fg}]$id$state#[fg=default]}"
    # clock cap (far right): slant opening the cap, then status-right (tick + continuum live here), or our copy of it
    # where an app set its own. One of the two is expanded, so a job in both runs once.
    set -l right '#{?#{m:*tmux-categorize*,#{status-right}},#{T;=/#{status-right-length}:status-right},#{T;=/#{status-right-length}:@tmux_lives_right}}'
    set -l clockcap "#[fg=$capbg,bg=default]$slantL#[fg=#{@tmux_lives_cap_fg},bg=$capbg] $right #[default]"
    echo "#[align=left]$hostcap $win#[align=centre]$centre#[align=right]$clockcap"
end

function __tcz_cmdline_name --description 'pane_pid -> claude --name value (checks pid + direct children)'
    test -n "$argv[1]"; or return
    # A pid could be recycled between the children read and the comm read; worst case is a harmless miss.
    for pid in $argv[1] (__tcz_pid_children $argv[1])
        test "$(__tcz_pid_comm $pid)" = claude; or continue
        set -l cmd (__tcz_pid_cmdline $pid)
        set -l m (string match -r -- '--name\s+(.+)$' "$cmd")
        if test (count $m) -ge 2
            # Drop trailing flags (" --resume", " -r"). A name's " - Word" tail is safe:
            # the dash there is followed by a space, which --?\S+ cannot match.
            set -l name (string replace -r '(\s+--?\S+)+$' '' -- $m[2])
            if test -n "$name"
                echo $name
                return
            end
        end
    end
end

function __tcz_pane_is_claude --description 'cmd + pane_pid -> is this pane running claude?'
    test "$argv[1]" = claude; and return 0
    # A plain interactive shell in the foreground is not claude. `sh` is the
    # exception: tmux runs string commands via `sh -c`, so a script named claude
    # reports pane_current_command=sh while the process comm is claude.
    if contains -- "$argv[1]" $__tcz_shells
        test "$argv[1]" = sh; or return 1
    end
    # Otherwise inspect the pane pid and its children for a process whose comm is
    # claude. Covers the sh -c wrapper and macOS, where tmux reports the native
    # installer's version-named binary (~/.local/share/claude/versions/X.Y.Z) as
    # pane_current_command while the real claude process is a child of the pane shell.
    for pid in $argv[2] (__tcz_pid_children $argv[2])
        test "$(__tcz_pid_comm $pid)" = claude; and return 0
    end
    return 1
end

function __tcz_dup_ordinal --description 'pure: argv rows are "claimed\tname\tdisplay" (claim 0/1, display LAST/greedy so an embedded literal tab -- e.g. a @tmux_lives_name claim -- survives, same convention __tcz_snapshot itself uses for field 5) -> one line per row, in the same order, the display with " [N]" appended when 2+ UNCLAIMED rows share it (N from 1, by sorted session name). A display held by only one unclaimed row, and every CLAIMED row (an external @tmux_lives_name claim is a deliberate name and is never renumbered -- excluded from grouping in BOTH directions: it never receives an ordinal and never counts toward a sibling'"'"'s group size), passes through unchanged.'
    set -l TAB (printf '\t')
    set -l claims; set -l names; set -l disps
    for row in $argv
        set -l f (string split -m 2 $TAB -- $row)
        set -a claims $f[1]; set -a names $f[2]; set -a disps $f[3]
    end
    for i in (seq (count $names))
        if test "$claims[$i]" = 1
            echo "$disps[$i]"
            continue
        end
        set -l group
        for j in (seq (count $names))
            test "$claims[$j]" = 1; and continue
            test "$disps[$j]" = "$disps[$i]"; and set -a group $names[$j]
        end
        if test (count $group) -lt 2
            echo "$disps[$i]"
            continue
        end
        set -l rank (contains -i -- $names[$i] (printf '%s\n' $group | sort))
        echo "$disps[$i] [$rank]"
    end
end

function __tcz_snapshot --argument-names only --description 'one line per session: name\tcategory\tattached\tlast_attached\tdisplay. Field 5 is NEVER empty — a project/task-less display falls back to the tmux name (a blank field would desync __tcz_menu_args'"'"'s display-menu argv and blank a picker row). With <only>, restricted to that one session — the pane walk and its pid inspection are the expensive half, so this is what makes a narrowed pass cheap rather than merely shorter.'
    # Flush the shared per-pass tmux memo (tick-call-batching task 3) at our own
    # entry, same reasoning as __tcz_categorize's own entry flush: __tcz_snapshot
    # is called at most once per __tcz_main pass in production (from
    # __tcz_categorize or __tcz_overview, never both, never twice), so
    # self-flushing here costs nothing and guarantees the session data it loads
    # -- which __tcz_owned/the claim checks/__tcz_set_claude_opt then all share
    # for the rest of that pass -- is fresh regardless of caller, including a
    # direct call from outside __tcz_main (this file's own tests).
    __tcz_tmux_flush
    # The 5th field (#{?#{&&:#{pane_active},#{window_active}},1,0}) marks the
    # ONE row per session that is the active pane of that session's active
    # window -- the pane you'd actually see if you attached (project-from-
    # pane-cwd design, 2026-08-19/20). Naming is now anchored to THAT pane's
    # cwd, never any other pane's, and never #{session_path} (fixed at
    # creation, never better than the live pane path -- see the design doc).
    # Field 5 is 2 when that active pane is dead (remain-on-exit, pane-died pending).
    set -l pane_fmt (printf '#{session_name}\t#{pane_current_command}\t#{pane_pid}\t#{pane_current_path}\t#{?#{&&:#{pane_active},#{window_active}},#{?pane_dead,2,1},0}\t#{pane_title}')
    set -l panes
    if test -n "$only"
        # __tcz_session_target: list-panes wants an exact SESSION target, and a
        # bare name (even "=name") can resolve to another session's WINDOW of
        # the same name -- "=name:" pins it to the session part, exactly.
        set panes (tmux list-panes -s -t (__tcz_session_target "$only") -F $pane_fmt 2>/dev/null)
    else
        set panes (tmux list-panes -a -F $pane_fmt 2>/dev/null)
    end
    test -n "$panes[1]"; or return
    set -l TAB (printf '\t')
    # Per-session aggregation. list-panes -a arrives in session/window/pane order,
    # so "first" below honors the lowest-window-then-pane rule from the spec.
    set -l names; set -l cats; set -l cpid; set -l ctitle; set -l cpath; set -l cran
    for line in $panes
        set -l f (string split -m 5 $TAB -- $line)    # title is last; keep embedded tabs
        test (count $f) -ge 5; or continue
        set -l s $f[1]
        # tick-call-batching task 4: stash this row into the shared per-pass pane
        # memo as we go, so __tcz_set_claude_opt / __tcz_session_has_claude read
        # the SAME walk instead of issuing their own list-panes call for a
        # session this pass already has panes for. See __tcz_tmux_panes.
        set -ga __tcz_tmux_pane_sess $s
        set -ga __tcz_tmux_pane_cmd $f[2]
        set -ga __tcz_tmux_pane_pid $f[3]
        set -ga __tcz_tmux_pane_title "$f[6]"
        set -l i (contains -i -- $s $names)
        if test -z "$i"
            set -a names $s; set -a cats general
            set -a cpid ''; set -a ctitle ''; set -a cpath ''; set -a cran ''
            set i (count $names)
            set -ga __tcz_tmux_pane_loaded $s
        end
        # pane_current_command may report "sh" even when the pane_pid comm is "claude"
        # (tmux runs commands via sh -c and doesn't always update pane_current_command).
        # Check both the reported command and the actual /proc comm of the pane pid.
        set -l is_claude 0
        __tcz_pane_is_claude $f[2] $f[3]; and set is_claude 1
        if test $is_claude -eq 1
            set cats[$i] claude
            if test -z "$cpid[$i]"
                set cpid[$i] $f[3]; set ctitle[$i] "$f[6]"; set cran[$i] "$f[4]"
            end
        else if not contains -- $f[2] $__tcz_shells; and not contains -- $f[2] $__tcz_boring
            test "$cats[$i]" = claude; or set cats[$i] running
        end
        test "$f[5]" = 1; and set cpath[$i] "$f[4]"
        test "$f[5]" = 2; and set -ga __tcz_tmux_activedead $s
    end
    # Share this pass's active-pane-cwd-per-session with __tcz_categorize and
    # __tcz_session_title (project-from-pane-cwd design): both need the SAME
    # value __tcz_snapshot just computed, and re-deriving it would mean either
    # a second pane walk (a tmux call this cycle exists to avoid) or a second
    # fork (the walk this design forbids re-forking for). Re-keyed on rename
    # by __tcz_categorize, same convention as __tcz_tmux_sess_names.
    set -g __tcz_tmux_activepath_names $names
    set -g __tcz_tmux_activepath_paths $cpath
    # Per session, in the same order: the cwd of its first claude pane, or '' (read by __tcz_set_claude_ran).
    set -g __tcz_tmux_claudepath_paths $cran
    # attached / last_attached lookup -- served from the shared per-pass session
    # memo (tick-call-batching task 3) rather than __tcz_snapshot's own
    # list-sessions call: __tcz_tmux_load already fetches session_name/
    # attached/last_attached/path/@tmux_lives_name (among other fields other
    # callers need), so this is a local array read, not a second tmux call.
    # $sdisp here is the @tmux_lives_name CLAIM (an external override), not
    # @tmux_lives_display -- same naming the pre-task-3 code used.
    __tcz_tmux_load
    set -l snames $__tcz_tmux_sess_names
    set -l satt $__tcz_tmux_sess_attached
    set -l slast $__tcz_tmux_sess_lastattached
    set -l sdisp $__tcz_tmux_sess_name
    set -l atts; set -l lasts; set -l disps; set -l claims
    for i in (seq (count $names))
        set -l att 0
        set -l last 0
        set -l j (contains -i -- $names[$i] $snames)
        if test -n "$j"
            test "$satt[$j]" = 0; or set att 1
            string match -qr '^[0-9]+$' -- "$slast[$j]"; and set last $slast[$j]
        end
        # Project = __tcz_project_name of THIS session's own active-pane cwd
        # (project-from-pane-cwd design), never #{session_path} -- $cpath[$i]
        # was just computed above, in the SAME per-line walk, indexed by the
        # SAME $i as $names/$cats/$cpid/$ctitle.
        set -l proj (__tcz_project_name "$cpath[$i]")
        set -l task
        if test "$cats[$i]" = claude
            set task (__tcz_cmdline_name $cpid[$i])
            test -n "$task"; or set task (__tcz_title_name "$ctitle[$i]")
        end
        set -l display (__tcz_display_name $cats[$i] "$proj" "$task")
        # @tmux_lives_name is an EXTERNAL claim and outranks everything.
        set -l claim 0
        if test -n "$j"; and test -n "$sdisp[$j]"
            set display "$sdisp[$j]"
            set claim 1
        end
        # Field 5 must never be empty: __tcz_menu_args uses it verbatim as a
        # display-menu item NAME, and an empty name desyncs tmux's argv parsing
        # of the remaining triples (measured: "not enough arguments", rc=1 — the
        # WHOLE menu fails to open, not just that row). __tcz_display_name
        # legitimately returns nothing for a no-project, no-task session (every
        # session tmux-lives itself creates with -c "$HOME" lands here) — fall
        # back to the tmux name, restoring the pre-naming-redesign invariant.
        # Safe to do only here, at the snapshot level: __tcz_categorize's
        # display write is gated on `test -n "$proj"` (see M3 below it), so a
        # fallback that only fires when there is NO project can never reach
        # @tmux_lives_display — it stays genuinely absent, as designed.
        test -n "$display"; or set display "$names[$i]"
        set -a atts $att; set -a lasts $last; set -a disps "$display"; set -a claims $claim
    end
    # Duplicate-ordinal suffixing (spec 2026-08-19): two sessions in the same
    # project compose the SAME display ("tmux-lives", "tmux-lives") even
    # though their tmux addresses stay distinct ("tmux-lives", "tmux-lives-2").
    # Only on an UNNARROWED pass -- a narrowed <only> pass sees just one
    # session and cannot detect a sibling, so it must stay bare; the write in
    # __tcz_categorize tolerates that bareness instead of churning the option
    # on every command (see __tcz_display_current). Runs AFTER the claim
    # override just above, on purpose: an app-set @tmux_lives_name is a
    # deliberate name and is never renumbered (__tcz_dup_ordinal excludes
    # claimed rows both ways -- neither suffixed nor counted for a sibling).
    if test -z "$only"
        set -l rows
        for i in (seq (count $names))
            set -a rows (printf '%s\t%s\t%s' $claims[$i] $names[$i] "$disps[$i]")
        end
        set disps (__tcz_dup_ordinal $rows)
    end
    for i in (seq (count $names))
        __tcz_is_landing $names[$i]; and continue
        printf '%s\t%s\t%s\t%s\t%s\n' $names[$i] $cats[$i] $atts[$i] $lasts[$i] "$disps[$i]"
    end
end

function __tcz_session_target --argument-names session --description 'the -t target for any option (set-option/show-option), window/pane (list-panes, display-message) or capture-pane command that names a session BY NAME: "=<name>:". tmux 3.3a reads a bare name -- and even "=name" -- as a WINDOW target first, searched in whichever session it treats as current, so a session NAMED claude resolved to another session'"'"'s WINDOW named claude (every Claude window is) and categorize wrote displays onto the wrong session. The trailing ":" makes the whole string the SESSION part of the target and "=" makes that match exact; the same form resolves a purely numeric name correctly (bare "0" and "=0" do not), and a missing session fails cleanly instead of falling through. Pure: no tmux call. Session-typed commands (has-session, rename-session, kill-session, switch-client, list-clients) take "=name" and do not need this. Residual: tmux still reads a $<digits>-shaped string as a session ID, so a session literally named "$1" is unaddressable by any form.'
    printf '=%s:\n' "$session"
end

function __tcz_session_of_pane --argument-names pane --description 'pane id -> its session name; empty when no pane is given. A pane target establishes pane context, so a session-scoped format resolves correctly here — unlike `-t "=session"`, which returns empty for EVERY format, not just pane-scoped ones (display-message rejects "=name" altogether; __tcz_session_title instead targets through __tcz_session_target'"'"'s "=name:" form, not a pane target).'
    test -n "$pane"; or return
    tmux display-message -p -t "$pane" '#{session_name}' 2>/dev/null
end

function __tcz_owned --description 'true if we may rename: name == @tmux_auto_name, or purely numeric'
    set -l cur $argv[1]
    string match -qr '^(gen-)?[0-9]+$' -- "$cur"; and return 0
    # tick-call-batching task 3: served from the per-pass session memo instead
    # of a live show-option call, one per non-numeric session per pass. Caller
    # (__tcz_categorize/__tcz_claim) flushes the memo at its own entry, and
    # this read always happens strictly before that same pass writes THIS
    # session's own @tmux_auto_name (see __tcz_tmux_sess_auto's docstring).
    set -l rec (__tcz_tmux_sess_auto "$cur")
    test "$rec" = "$cur"
end

function __tcz_display_current --argument-names computed stored narrowed --description 'pure: true when <stored> @tmux_lives_display already reflects <computed>. Exact match always counts. When <narrowed> is non-empty (this is a fish_postexec pass restricted to one session), <computed> with a bracketed duplicate ordinal appended (" [N]", one or more digits, anchored to the very end) ALSO counts -- a narrowed pass has no visibility into siblings (__tcz_snapshot only suffixes on an unnarrowed pass), so without this a postexec pass would strip the tick'"'"'s suffix on every single command: postexec writes X, the tick writes "X [1]", the next command writes X again -- the exact per-tick set-option churn on an option the status bar reads that caused the ShellFish cursor-flicker bug. An UNNARROWED pass gets NO such tolerance: its own <computed> is already final (suffixed or not), so a mismatch there is a real change and must heal a stale ordinal immediately, not wait for a narrowed pass that will never come. Narrow ON PURPOSE: matches only a bracketed integer at the very end, so a genuinely different stored value (e.g. a stale display from a former duplicate set) is still rewritten.'
    test "$stored" = "$computed"; and return 0
    if test -z "$narrowed"; or test -z "$computed"
        return 1
    end
    set -l re (string escape --style=regex -- "$computed")
    string match -qr '^'"$re"' \[[0-9]+\]$' -- "$stored"
end

function __tcz_categorize --argument-names only --description 'rename every owned session to its live-state name from its PROJECT (the git root, else the basename, of its active pane'"'"'s cwd -- never #{session_path}, never the running process; project-from-pane-cwd design, 2026-08-19/20); also syncs @tmux_lives_display. With <only>, just that session — a command run in one pane cannot change another session\'s classification, so the per-command hook has no reason to walk the whole server. The periodic tick stays unnarrowed as the backstop. SAFE because $others below comes from a fresh `tmux list-sessions`, NOT from the snapshot, so the collision-avoidance universe is unaffected by the filter.'
    # Flush the shared per-pass tmux memo (tick-call-batching task 3) at our
    # own entry: __tcz_main already does this before dispatching here, so in
    # production this is a harmless no-op re-clear of an already-empty table
    # -- but __tcz_categorize is also called directly (the modal launcher's
    # "categorize" action, and this file's own tests), where nothing upstream
    # flushed. Self-flushing here, once, is what lets every per-session read
    # below (__tcz_owned, the @tmux_lives_name claim check, and
    # __tcz_set_claude_opt's dedup read) share ONE list-sessions call for the
    # whole pass regardless of caller, instead of needing every caller to
    # remember to flush first.
    __tcz_tmux_flush
    set -l TAB (printf '\t')
    # tick-call-batching task 5: this used to be its own standalone
    # `list-sessions -F "name\tpath\tdisplay"` call, issued BEFORE __tcz_snapshot
    # below, kept deliberately separate from __tcz_tmux_load's own session read
    # (task 3's, which already carries name/path/display among other fields)
    # because at the time nothing routed through it yet. It is a strict subset
    # of that same call -- but capturing it via __tcz_tmux_load HERE, before
    # __tcz_snapshot runs, does NOT collapse the two calls: __tcz_snapshot
    # self-flushes at ITS OWN entry (own docstring, same reasoning as this
    # function's), so an early load here would be wiped and immediately
    # reloaded from scratch the instant __tcz_snapshot starts -- a real,
    # measured regression (an EXTRA show-g + list-sessions pair caught by
    # running the call-count harness after wiring this in the obvious order).
    # So __tcz_snapshot runs FIRST -- its own internal __tcz_tmux_load call is
    # what actually performs the one shared list-sessions fetch -- and pnames/
    # pdisps are read from the memo straight after: __tcz_tmux_load here is
    # then a free no-op (already loaded), not a second call. Plain array
    # reads, not accessor calls: this needs the WHOLE table (for the
    # `contains -i -- $cur $pnames` lookup per session below), the same shape
    # __tcz_snapshot already uses for its own copy of these same arrays.
    # Project (below) no longer comes from this table at all -- it comes from
    # __tcz_tmux_activepath, __tcz_snapshot's OWN pane-walk memo (see there):
    # a session's project source is its active pane's cwd, which list-sessions
    # cannot supply (project-from-pane-cwd design, 2026-08-19/20).
    set -l snap_rows (__tcz_snapshot $only)
    __tcz_tmux_load
    set -l pnames $__tcz_tmux_sess_names
    set -l pdisps $__tcz_tmux_sess_display
    # Fail closed, mirroring __tcz_snapshot's own `test -n "$panes[1]"; or return`: a
    # transient failure of THIS list-sessions call (server hiccup, race) must not fall
    # through with every $pi lookup empty, which would read every owned session as
    # project-less and rename the whole owned set to gen-N for a tick (reproduced —
    # a real server still has sessions, so list-panes/list-sessions can succeed
    # independently and keep the per-session loop running). Bailing out of the WHOLE
    # pass costs one self-healing tick of staleness; renaming everyone to gen-N costs
    # a visible flap plus a round of display churn. The two calls now share one
    # __tcz_snapshot invocation rather than being fully independent, so this check
    # runs after both have already fired (a minor cost only in the failure case,
    # already rare, and inherent to sharing the fetch — not worth restructuring
    # __tcz_snapshot to abort mid-way for it).
    test -n "$pnames[1]"; or return

    # Ahead of the loop: it goes by the names the walk saw, and the loop renames sessions.
    __tcz_set_claude_ran

    for line in $snap_rows
        set -l f (string split -m 4 $TAB -- $line)
        test (count $f) -ge 5; or continue
        set -l cur $f[1]
        __tcz_set_claude_opt $cur

        set -l pi (contains -i -- $cur $pnames)
        set -l curdisp
        test -n "$pi"; and set curdisp "$pdisps[$pi]"

        # A session with an explicit @tmux_lives_name is claimed by an app; leave its slug
        # alone. tick-call-batching task 3: served from the per-pass session memo, keyed
        # by the RAW name -- a local array lookup has no -t misresolution to sidestep, so
        # unlike the live show-option call this replaces, it never needs
        # __tcz_session_target at all. (That call used to read a DIFFERENT session's claim
        # for a numeric $cur, via a bare-number -t; the memo's by-name lookup can't do that.)
        set -l claimed (__tcz_tmux_sess_name "$cur")
        if test -n "$claimed"
            # Claimed sessions carry no display either. Dedup — write only when there is
            # something to clear, not an unconditional unset every pass: that is exactly the
            # per-tick set-option churn that forced bar redraws and caused the ShellFish
            # cursor flicker at __tcz_set_claude_opt, fixed there by this same dedup.
            test -n "$curdisp"; and tmux set-option -u -t (__tcz_session_target "$cur") @tmux_lives_display 2>/dev/null
            continue
        end

        # A dead active pane reports an empty path: the session is closing, not
        # project-less. Renaming it now would race the pane-died handler.
        contains -- "$cur" $__tcz_tmux_activedead; and continue

        # Project = the git root, else the basename, of the active pane's cwd
        # (project-from-pane-cwd design, 2026-08-19/20) -- never #{session_path}
        # (never better: they agree until a `cd`, and after that the pane path
        # is right), never the running process/category (spec N8). Empty for
        # a generic folder (__tcz_generic_dir) and unreadable/empty paths by
        # __tcz_project_name's own contract. __tcz_tmux_activepath is
        # __tcz_snapshot's OWN pane-walk memo, already fresh for $cur from the
        # $snap_rows call just above -- no extra tmux call, no fork.
        set -l proj (__tcz_project_name (__tcz_tmux_activepath "$cur"))
        set -l desired
        if test -n "$proj"
            set desired (__tcz_slugify "$proj")
        else if string match -qr '^gen-[0-9]+$' -- "$cur"
            # gen-N general names are stable once assigned: set at revert time, never
            # renumbered/compacted on later passes. This is BY DESIGN — do not "fix" by adding
            # compaction. (Legacy bare-numeric names are NOT stable here — they fall through
            # below and get promoted to gen-N; only gen-N is skipped.)
            test -n "$curdisp"; and tmux set-option -u -t (__tcz_session_target "$cur") @tmux_lives_display 2>/dev/null
            continue
        end
        # else: $desired stays empty and falls through to the gen-N assignment below — this
        # is what stops __tcz_slugify from ever being handed "", which would otherwise return
        # its own literal fallback token "session" instead of leaving room for gen-N.

        # Ownership guard applies to ALL categories: never rename a hand-named session.
        if not __tcz_owned "$cur"
            test -n "$curdisp"; and tmux set-option -u -t (__tcz_session_target "$cur") @tmux_lives_display 2>/dev/null
            continue
        end
        set -l others
        for s in (tmux list-sessions -F '#{session_name}' 2>/dev/null)
            test "$s" != "$cur"; and set -a others $s
        end
        test -n "$desired"; or set desired (__tcz_free_name gen $others)
        set desired (__tcz_unique $desired $others)

        # The no-op short-circuit below skips ONLY the rename+stamp, never the display sync
        # that follows it. A session that is already correctly named — which, after the
        # first pass, is every session — must still keep its display in step with a
        # changing task name; folding the display write behind this check would give a
        # session its display for exactly one pass and lose it forever after.
        if test "$desired" != "$cur"
            tmux has-session -t "=$cur" 2>/dev/null; or continue   # concurrency re-check
            # exact-name match wins over prefix matching since we always pass full existing names
            tmux rename-session -t "=$cur" -- "$desired" 2>/dev/null; or continue
            # Re-key the per-pass session memo the instant the rename succeeds: it was
            # loaded (by __tcz_snapshot, above) under $cur, and later in THIS SAME pass
            # __tcz_retitle reads a client's session by its NEW name (its own client
            # memo loads after this rename) straight into __tcz_tmux_sess_name.
            # A project-less rename (the gen-N promotion) writes no @tmux_lives_display,
            # so unlike the claude+display case __tcz_session_title's docstring already
            # covers, there is no live display read to short-circuit before the stale
            # by-old-name lookup misses and falls through to an empty path — reproduced
            # as an attached ShellFish/iTerm2 tab showing "[<h>] " (blank dir) for
            # this one in-pass tick instead of "[<h>] ~". Flipping just the name in
            # place keeps every other column (claude/auto/path) correctly aligned to
            # the same row.
            set -l __rk (__tcz_tmux_sess_index "$cur")
            test -n "$__rk"; and set -g __tcz_tmux_sess_names[$__rk] "$desired"
            # Same re-key for the active-pane-cwd memo (project-from-pane-cwd
            # design): __tcz_session_title reads it back by the NEW name later
            # in this same tick pass (via __tcz_retitle), and a project-less
            # (gen-N) rename writes no @tmux_lives_display to short-circuit
            # that read first -- exactly the by-old-name-miss class of bug the
            # sess_names re-key above already exists to prevent.
            set -l __rk2 (contains -i -- "$cur" $__tcz_tmux_activepath_names)
            test -n "$__rk2"; and set -g __tcz_tmux_activepath_names[$__rk2] "$desired"
            # Stamp with one silent retry: a lost stamp would permanently freeze the name
            # (ownership guard would treat it as hand-named), so one retry is cheap insurance.
            set -l stamptgt (__tcz_session_target "$desired")
            tmux set-option -t "$stamptgt" @tmux_auto_name "$desired" 2>/dev/null
            or tmux set-option -t "$stamptgt" @tmux_auto_name "$desired" 2>/dev/null
        end

        # Display sync. Field 5 of the snapshot row IS the composed display already (Task
        # 3's __tcz_display_name pass) — write it verbatim, never recompose it here (that
        # would be composing a display out of a display). Dedup against the batched read
        # above so this is a write only on an actual change — via __tcz_display_current,
        # not a bare equality check: a NARROWED ($only set) pass composes a BARE display
        # (__tcz_snapshot only suffixes duplicates on an unnarrowed pass), so a stored
        # "<f[5]> [N]" from the last tick must count as already-current here too, or
        # every command would rewrite the option right back to bare — the exact per-tick
        # set-option churn that caused the ShellFish cursor flicker elsewhere in this file.
        # Gated on $proj, not just $f[5]: a claude session with NO project but a live
        # --name/title task still
        # composes a non-empty (task-only) display in __tcz_display_name, and writing
        # THAT here would give a gen-N-bound session a display for exactly one pass —
        # it gets cleared right back out on the very next tick by the stable-gen-N
        # bailout above, a spurious write/unset pair for a session the spec's own
        # table says should carry no display ("any session started in ~ or /tmp ->
        # gen-1 ... display: none"). Skip straight to the clear-if-present branch
        # instead, same treatment as the other project-less bailout paths.
        if test -n "$proj"; and test -n "$f[5]"
            __tcz_display_current "$f[5]" "$curdisp" "$only"; or tmux set-option -t (__tcz_session_target "$desired") @tmux_lives_display "$f[5]" 2>/dev/null
        else
            test -n "$curdisp"; and tmux set-option -u -t (__tcz_session_target "$desired") @tmux_lives_display 2>/dev/null
        end
    end
end

function __tcz_overview --description 'snapshot sorted claude>running>general, MRU within group'
    set -l TAB (printf '\t')
    for line in (__tcz_snapshot)
        set -l f (string split -m 4 $TAB -- $line)
        test (count $f) -ge 5; or continue
        set -l rank 2
        test "$f[2]" = claude; and set rank 0
        test "$f[2]" = running; and set rank 1
        printf '%s\t%s\t%s\n' $rank $f[4] "$line"
    end | sort -t $TAB -k1,1n -k2,2nr | cut -f3-
end

function __tcz_ghosts_from --argument-names cutoff --description 'stdin "client\tactivity" -> clients older than cutoff'
    set -l TAB (printf '\t')
    while read -l line
        set -l f (string split $TAB -- $line)
        test (count $f) -ge 2; or continue
        string match -qr '^[0-9]+$' -- "$f[2]"; or continue
        test "$f[2]" -lt "$cutoff"; and echo $f[1]
    end
end

function __tcz_ghosts --argument-names session --description 'detach stale clients from a session'
    test -n "$session"; or return 0
    set -l gm 5
    set -q tmux_auto_ghost_minutes; and set gm $tmux_auto_ghost_minutes
    set -l now (date +%s)
    set -q tmux_auto_now; and set now $tmux_auto_now
    set -l fmt (printf '#{client_name}\t#{client_activity}')
    # list-clients -t "=$session": the = exact-name prefix works on tmux 3.3a (verified empirically).
    for c in (tmux list-clients -t "=$session" -F $fmt 2>/dev/null | __tcz_ghosts_from (math "$now - $gm * 60"))
        tmux detach-client -t "$c" 2>/dev/null
    end
    return 0
end

function __tcz_menu_args --argument-names current --description 'stdin overview lines (+ optional current session to mark) -> argv triples for display-menu'
    set -l TAB (printf '\t')
    # Pass 1: collect entries. Bases (display names) and indicators are kept
    # separate so indicators can be right-aligned at a common column next to
    # tmux's key column. Indicators are bracketed to look distinct from keys.
    set -l e_names
    set -l e_cats
    set -l e_bases
    set -l e_inds
    set -l e_dim
    set -l maxbase 0
    while read -l line
        set -l f (string split -m 4 $TAB -- $line)
        test (count $f) -ge 5; or continue
        set -l base "$f[5]"
        set -l ind ''
        set -l dim 0
        if test -n "$current"; and test "$f[1]" = "$current"
            # The session this client is sitting in: dimmed, marked, [current].
            # Menu item names are tmux formats, so #[dim]/#[default] style it.
            set base "▸ $f[5]"
            set ind '[current]'
            set dim 1
        else if test "$f[3]" = 1
            set ind '[attached]'
        end
        set -a e_names $f[1]
        set -a e_cats $f[2]
        set -a e_bases "$base"
        set -a e_inds "$ind"
        set -a e_dim $dim
        set -l w (string length -- "$base")
        test $w -gt $maxbase; and set maxbase $w
    end
    # Indicators start two columns past the widest base; build final labels and
    # measure the widest one for the header rule width.
    set -l indcol (math $maxbase + 2)
    set -l e_labels
    set -l maxw 0
    for i in (seq (count $e_names))
        set -l label "$e_bases[$i]"
        set -l w (string length -- "$label")
        if test -n "$e_inds[$i]"
            set label "$label"(string repeat -n (math "$indcol - $w") ' ')"$e_inds[$i]"
            set w (math "$indcol + "(string length -- "$e_inds[$i]"))
        end
        test "$e_dim[$i]" = 1; and set label "#[fg=colour143]$label#[default]"
        set -a e_labels "$label"
        test $w -gt $maxw; and set maxw $w
    end
    # Header rule width: widest label + the key chrome tmux adds (" (1)" ≈ 4 cols).
    set -l total (math $maxw + 4)
    # Pass 2: emit header/item triples.
    set -l key 0
    set -l group ''
    for i in (seq (count $e_names))
        if test "$e_cats[$i]" != "$group"
            set group $e_cats[$i]
            # Color-coded per category (user palette: claude orange, running cyan,
            # general green; colour208 because tmux has no named orange).
            set -l hcol colour208
            test "$group" = running; and set hcol cyan
            test "$group" = general; and set hcol green
            # 2-dash lead-in, name, trailing rule filling to the menu edge.
            set -l word "── $group "
            set -l right (math "$total - "(string length -- "$word"))
            test $right -lt 2; and set right 2
            printf '%s\n%s\n%s\n' \
                "-#[fg=$hcol,bold]$word"(string repeat -n $right ─)"#[default]" '' ''
        end
        set key (math $key + 1)
        # keys 1-9 jump directly; later items are arrow-selectable only
        set -l keystr $key
        test $key -gt 9; and set keystr ''
        # Escape the session name for each quoting layer it crosses:
        # sh single-quote context inside run-shell: ' -> '\''
        set -l sn_sh (string replace -a "'" "'\\''" -- "$e_names[$i]")
        # tmux outer double-quote context around the run-shell arg: " -> \"
        set -l sn_dq (string replace -a '"' '\\"' -- "$sn_sh")
        # ONE run-shell does ghosts + switch-client with proper argv. Never put the
        # target in tmux's own string layer: {=name} parses as a command block at
        # selection time ("unknown command: =name"). #{client_name} expands to the
        # choosing client so the script can target it with switch-client -c.
        printf '%s\n%s\n%s\n' "$e_labels[$i]" "$keystr" \
            "run-shell \"fish --no-config $__tcz_self switch '$sn_dq' '#{client_name}'\""
    end
end

function __tcz_menu --description 'open the categorized session switcher (needs an attached client)'
    __tcz_categorize >/dev/null 2>&1     # picker truth-up: names current before listing
    # while-read, not command substitution: header triples carry EMPTY key/command
    # elements that $(...) would drop.
    # Resolve the invoking client's session: run-shell (prefix S) has client
    # context; from `ts` the inherited $TMUX_PANE steers display-message.
    set -l current (tmux display-message -p '#{session_name}' 2>/dev/null)
    set -l args
    __tcz_overview | __tcz_menu_args $current | while read -l a
        set -a args "$a"
    end
    test (count $args) -gt 0; or return 0
    tmux display-menu -T ' switch session ' -- $args
end

function __tcz_modal_menu_args --description 'display-menu triples (label/key/command) for the command-modal fallback'
    # Each action is a label, a shortcut key, and a tmux command. CLI verbs run via
    # `fish -c`; categorizer-native verbs re-enter this script ($__tcz_self).
    # NB: no "theme" row here — this menu is the fallback for tmux builds WITHOUT
    # display-popup, so a row that itself opens a display-popup could never work
    # (Task 8 review carry-over). The CLI (`tmux-lives setup theme list`/knobs) is
    # the no-popup surface for that build instead.
    printf '%s\n' \
        'new session'    n "run-shell 'fish -c \"tmux-lives new\"'" \
        'clear idle'     c "run-shell 'fish -c \"tmux-lives clear\"'" \
        'categorize'     g "run-shell 'fish --no-config $__tcz_self tick'" \
        'picker'         s "run-shell 'fish --no-config $__tcz_self open-switcher'" \
        'scratch toggle' t "run-shell 'fish --no-config $__tcz_self scratch'" \
        'bar color'      b "command-prompt -p 'bar color (css):' 'run-shell \"fish -c \\\"tmux-lives setup color %%\\\"\"'"
end

function __tcz_modal_menu --argument-names client --description 'display-menu fallback for the command modal (no display-popup)'
    set -l args
    __tcz_modal_menu_args | while read -l a
        set -a args "$a"
    end
    test (count $args) -gt 0; or return 0
    tmux display-menu -T ' tmux-lives ' -- $args
end

function __tcz_switch --argument-names session client --description 'switch <session> <client> [--take]: switch the choosing client to <session>; other clients are left alone unless --take, which detaches them all'
    test -n "$session"; or return 0
    # no-blanket-kick (conf.d/tmux.fish:176): visiting a session must not evict
    # anyone. This used to call __tcz_ghosts unconditionally, dropping any client
    # idle > tmux_auto_ghost_minutes (5) — so a plain pick silently "took" sessions
    # the user only meant to switch to. Removed rather than gated: under --take,
    # detach-client -s already drops EVERY client on the session, a strict superset
    # of the idle ones ghost-detach would pick. Matches `tmux-lives attach -t`.
    # TRADE-OFF: ghost-detach's original job was evicting a stale client whose size
    # squashed the session (the "stale Claude TUI size" fix). This was its only
    # load-bearing call site, so that no longer happens on a plain switch — use
    # --take (or `tmux-lives picker -t`) when a stale client is sizing you down.
    test "$argv[3]" = --take; and tmux detach-client -s "=$session" 2>/dev/null
    if test -n "$client"
        tmux switch-client -c "$client" -t "=$session" 2>/dev/null
    else
        tmux switch-client -t "=$session" 2>/dev/null
    end
    return 0
end

function __tcz_pick_general --argument-names exclude --description 'MRU detached general session, optionally excluding one'
    # Deliberately lean (no snapshot/display-name//proc work): the ShellFish
    # springboard flash lasts exactly as long as this function runs.
    set -l TAB (printf '\t')
    set -l fmt (printf '#{session_attached}\t#{session_last_attached}\t#{session_name}')
    for line in (tmux list-sessions -F $fmt 2>/dev/null | sort -t $TAB -k2,2nr)
        set -l f (string split -m 2 $TAB -- $line)
        test (count $f) -ge 3; or continue
        __tcz_is_landing $f[3]; and continue
        test "$f[1]" = 0; or continue                  # detached only
        test "$f[3]" != "$exclude"; or continue
        # general = at least one pane, every pane a bare shell (fail-safe: an
        # un-inspectable session is never picked)
        set -l cmds (tmux list-panes -s -t (__tcz_session_target "$f[3]") -F '#{pane_current_command}' 2>/dev/null)
        test -n "$cmds[1]"; or continue
        set -l idle 1
        for cmd in $cmds
            contains -- $cmd $__tcz_shells; or begin
                set idle 0
                break
            end
        end
        test $idle -eq 1; or continue
        echo $f[3]
        return
    end
end

function __tcz_new_general --argument-names dir --description 'Create a detached general session named with the smallest free gen-N; echo its name. <dir> is the birth directory: pass one to PIN it, omit it to INHERIT the caller cwd (no -c emitted at all). The pin belongs to the call site, not here, because the two callers genuinely differ. __tcz_commandeer passes $HOME: it is reached only from the client-attached -> run-shell springboard path, and run-shell was measured to execute at the tmux SERVER cwd -- an artifact of wherever the server was started, which pane-cwd naming would surface as a spurious project name on a brand-new tab. The `new-general` dispatcher case passes NOTHING: its caller is __tmux_lives_picker outside tmux, a plain child of the user interactive shell with a real cwd they chose, so pinning there would contradict rule 2 of the project-from-pane-cwd design (a session inherits the cwd of the shell that asked for it) in the direction opposite that design own headline.'
    set -l name (__tcz_free_name gen (tmux list-sessions -F '#{session_name}' 2>/dev/null))
    # Empty list -> zero args, so a bare call emits no -c and inherits.
    set -l cflag
    test -n "$dir"; and set cflag -c "$dir"
    tmux new-session -d $cflag -s "$name" 2>/dev/null; and echo $name
end

function __tcz_is_landing --argument-names name --description 'true if <name> is a landing session (_landing-N; slugs never contain _)'
    string match -q -- '_landing-*' "$name"
end

function __tcz_landing_new --argument-names client --description 'create a landing session running the landing app; with <client>, move it there in the same tmux call; print the name'
    # Two tabs can pick the same free name at once:
    # - the loser's new-session fails, prints no id, and stops the chain -- retry with a fresh name;
    # - a failed switch removes only the session this call created, by the id it printed.
    for try in 1 2 3 4 5
        set -l name (__tcz_free_name _landing (tmux list-sessions -F '#{session_name}' 2>/dev/null))
        set -l id
        if test -n "$client"
            set id (tmux new-session -d -s "$name" -c "$HOME" -P -F '#{session_id}' $__tcz_landing_cmd \; switch-client -c "$client" -t "=$name" 2>/dev/null)
            set -l rc $status
            test -n "$id"; or continue
            if test $rc -ne 0
                tmux kill-session -t "$id" 2>/dev/null
                return 1
            end
        else
            set id (tmux new-session -d -s "$name" -c "$HOME" -P -F '#{session_id}' $__tcz_landing_cmd 2>/dev/null)
            test -n "$id"; or continue
        end
        echo $name
        return 0
    end
    return 1
end

function __tcz_pane_died --argument-names pane --description 'pane-died hook: respawn a dead landing pane, drop a dead pane in any other session, or -- on a session'"'"'s last live pane -- send each attached client to a new landing session and kill the session'
    test -n "$pane"; or return 0
    # Resolve the session from the pane: a tick can rename it between the
    # pane's death and this handler, so the name the hook captured may be stale.
    set -l s (tmux display-message -p -t $pane '#{session_id} #{session_name}' 2>/dev/null | string split -m 1 ' ')
    test -n "$s[1]"; or return 0
    if __tcz_is_landing "$s[2]"
        tmux respawn-pane -k -t $pane $__tcz_landing_cmd 2>/dev/null
        return 0
    end
    set -l live (tmux list-panes -s -t $s[1] -F '#{pane_dead}' 2>/dev/null | string match 0)
    if test (count $live) -gt 0
        tmux kill-pane -t $pane 2>/dev/null
        return 0
    end
    __tcz_session_close $s[1]
    # The kill fails only on a session already gone: the hook must not fail then, or tmux reports it in a client's pane.
    return 0
end

function __tcz_session_close --argument-names session --description 'close <session> (a name, or a $N session id) the landing way: move each attached client to a new landing session, then kill it. False when the kill failed (the session is gone or renamed).'
    test -n "$session"; or return 0
    set -l tgt "=$session"
    string match -qr '^\$[0-9]+$' -- "$session"; and set tgt $session
    for c in (tmux list-clients -t $tgt -F '#{client_name}' 2>/dev/null)
        __tcz_landing_new $c >/dev/null
    end
    tmux kill-session -t $tgt 2>/dev/null
end

function __tcz_landing_ready --description 'true iff this server carries the landing-on pane-died hook (a window hook, hence -gw), which cleans up what __tcz_session_close makes; the server-side counterpart of __tmux_landing_ready. show-hooks also lists unset hook names, so only the pane-died[N] form that runs the categorizer verb counts.'
    tmux show-hooks -gw 2>/dev/null | string match -qr '^pane-died\[\d+\] .* pane-died '
end

function __tcz_landing_evict --argument-names pane session --description 'a window/split opened in a landing session: give its client a real session in $HOME instead, then drop the extra pane'
    __tcz_is_landing $session; or return 0
    # No client, no new session: it would only sit there idle.
    set -l client (__tcz_landing_client $session)
    test -n "$client"; and __tcz_landing_new_shell $client
    tmux kill-pane -t $pane 2>/dev/null
    return 0
end

function __tcz_landing_sweep --description 'kill landing sessions nobody is attached to, except ones created in the last 10 s (reads the per-pass session memo only, so a clean pass costs zero tmux calls)'
    __tcz_tmux_load
    set -l now
    for i in (seq (count $__tcz_tmux_sess_names))
        __tcz_is_landing $__tcz_tmux_sess_names[$i]; or continue
        test "$__tcz_tmux_sess_attached[$i]" = 0; or continue
        # landing-new creates the session detached and the shell attaches a moment
        # later: a session that young is on its way to a client, not abandoned.
        # The clock is read only once a clientless candidate exists.
        test -n "$now"; or set now (set -q tmux_auto_now; and echo $tmux_auto_now; or date +%s)
        set -l created $__tcz_tmux_sess_created[$i]
        string match -qr '^\d+$' -- "$created"; and test (math "$now - $created") -lt 10; and continue
        tmux kill-session -t "=$__tcz_tmux_sess_names[$i]" 2>/dev/null
    end
end

function __tcz_claims_save --argument-names save --description 'resurrect post-save-layout hook (set by the fragment): write the claimed sessions (@tmux_lives_name set), one per line, to tmux-lives-claims in the directory of <save>, the save file, replacing the previous list (empty when none)'
    test -n "$save"; or return 1
    __tcz_tmux_load
    for s in $__tcz_tmux_sess_names
        set -l claim (__tcz_tmux_sess_name $s)
        test -n "$claim"; or continue
        printf '%s\n' $s
    end > (path dirname -- $save)/tmux-lives-claims
end

# --- Claude project discovery: idle-project source data for the landing app -

function __tcz_claude_projects_dir --description 'pure: root directory of Claude transcripts (seam tmux_lives_claude_projects_dir, else $HOME/.claude/projects)'
    if set -q tmux_lives_claude_projects_dir
        echo $tmux_lives_claude_projects_dir
    else
        echo "$HOME/.claude/projects"
    end
end

function __tcz_claude_project_cache --description 'pure: path to the discovery cache FILE (seam tmux_lives_project_cache, else $XDG_CACHE_HOME/tmux-lives/projects.tsv, else $HOME/.cache/tmux-lives/projects.tsv -- same seam idiom as __tmux_lives_render_cache_path in tmux-lives-install.fish)'
    if set -q tmux_lives_project_cache
        echo $tmux_lives_project_cache
    else if set -q XDG_CACHE_HOME
        echo "$XDG_CACHE_HOME/tmux-lives/projects.tsv"
    else
        echo "$HOME/.cache/tmux-lives/projects.tsv"
    end
end

function __tcz_claude_project_hidden --description 'pure: path to the hidden-projects FILE, beside the discovery cache: the cache path with .tsv replaced by -hidden.tsv, so the cache'"'"'s seam moves both'
    string replace -r -- '(\.tsv)?$' -hidden.tsv (__tcz_claude_project_cache)
end

# The discovery cache's first line. A cache without it is ignored whole: its rows mean something else.
set -g __tcz_proj_cache_head '# tmux-lives projects v3'
# The hidden-projects file's first line; a file without it is ignored whole.
set -g __tcz_proj_hidden_head '# tmux-lives hidden v1'

function __tcz_write_file --argument-names file --description '__tcz_write_file <file> <lines...>: replace <file> with <lines> through a temp beside it and a rename, then sweep the file'"'"'s stray temps (a writer killed between the two leaves one). Prints nothing; returns 1 when <file> could not be replaced.'
    set -l dir (path dirname -- $file)
    test -d "$dir"; or mkdir -p "$dir" 2>/dev/null
    # Temps are named after the file, so the sweep can only ever touch its own leftovers.
    set -l tmp (mktemp "$file.XXXXXX" 2>/dev/null)
    test -n "$tmp"; or return 1
    printf '%s\n' $argv[2..] > $tmp; or begin; rm -f $tmp; return 1; end
    mv $tmp "$file" 2>/dev/null; or return 1
    set -l strays $file.*       # a glob in `set`: no match is no error
    set strays (string match -er '\.[A-Za-z0-9]{6}$' -- $strays)
    test (count $strays) -gt 0; and rm -f -- $strays
    return 0
end

function __tcz_read_file --argument-names file head --description '__tcz_read_file <file> <head>: the lines of <file> after its first, when that first line is <head>; nothing when <file> is missing or opens with anything else'
    test -r "$file"; or return 0
    set -l first 1
    while read -l line
        if test $first -eq 1
            test "$line" = "$head"; or return 0
            set first 0
            continue
        end
        printf '%s\n' "$line"
    end < $file
end

function __tcz_hidden_read --description 'lines "folder\tdate": the projects hidden with x (__tcz_claude_project_hidden); nothing when the file is missing or lacks its header'
    __tcz_read_file (__tcz_claude_project_hidden) $__tcz_proj_hidden_head | string match -r '^[^\t]+\t[0-9]+$'
end

function __tcz_landing_hide --description '__tcz_landing_hide <"folder\tdate"...>: hide these projects from discovery until a conversation newer than <date> exists there; a folder already hidden takes the new date. False when the hidden file could not be written.'
    set -l TAB (printf '\t')
    set -l folders (string split -f1 $TAB -- $argv)
    set -l keep
    for line in (__tcz_hidden_read)
        contains -- (string split -f1 $TAB -- $line) $folders; or set -a keep $line
    end
    __tcz_write_file (__tcz_claude_project_hidden) $__tcz_proj_hidden_head $keep $argv
end

function __tcz_claude_projects --description 'lines "folder\tdate" (epoch seconds), newest first: one per existing Claude project, from interactive conversations (entrypoint cli or none) with a typed prompt, dated by their newest last turn, its folder that one'"'"'s cwd via __tcz_claude_project_of; one hidden with x stays out until a newer conversation. Cached per directory; a changed one keeps its cached row until quiet (__tcz_project_settle).'
    set -l root (__tcz_claude_projects_dir)
    set -l cache (__tcz_claude_project_cache)
    set -l TAB (printf '\t')

    # Rows: dir, its newest transcript's mtime (the key), the directory's date, that conversation's cwd.
    set -l cdirs; set -l ckeys; set -l cdates; set -l ccwds
    for line in (__tcz_read_file $cache $__tcz_proj_cache_head)
        set -l f (string split -m 3 $TAB -- $line)
        test (count $f) -eq 4; or continue
        set -a cdirs $f[1]; set -a ckeys $f[2]; set -a cdates $f[3]; set -a ccwds $f[4]
    end

    # Directories named after a folder that is never a project are not read at all: a generic
    # folder's directory can hold thousands of headless transcripts. Claude names a directory
    # by turning every character but a letter or digit into a dash.
    set -l skip
    for g in $__tcz_generic_folders $HOME $TMPDIR (__tcz_landing_group_roots)
        set -a skip (string replace -ra '[^A-Za-z0-9]' '-' -- (string replace -r '(.)/+$' '$1' -- $g))
    end
    # A directory below a generic tree: a slug is letters, digits and dashes, safe in a regex as it is.
    set -l below '^('(string join '|' -- (string replace -ra '[^A-Za-z0-9]' '-' -- $__tcz_generic_trees))')-'

    # One row per source directory, project or not: that is what gets cached, so a
    # directory with no conversation that counts is not re-read until it changes.
    # <changed>: a re-read happened, or the directory set itself moved.
    set -l ddirs; set -l dkeys; set -l ddates; set -l dcwds
    set -l changed 0
    set -l now                        # the clock, read at most once: only when a cached key moved
    set -l settle (__tcz_project_settle)
    for dir in $root/*/
        set dir (string replace -r '/+$' '' -- $dir)
        set -l base (path basename -- $dir)
        contains -- $base $skip; and continue
        string match -qr -- $below $base; and continue
        # Pair each transcript with its mtime as it is read: `path mtime` prints nothing for a
        # dangling symlink or a vanished file, and `pairs` must alternate mtime and file.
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

        set -l idx (contains -i -- "$dir" $cdirs)
        if test -n "$idx"; and test "$ckeys[$idx]" != "$key"
            # Still being written: the cached row stands, under its old key, until the directory is quiet.
            test -n "$now"; or set now (date +%s)
            test (math $now - $key) -lt $settle; and set key $ckeys[$idx]
        end
        set -l date ''; set -l cwd ''
        if test -n "$idx"; and test "$ckeys[$idx]" = "$key"
            set date $cdates[$idx]; set cwd $ccwds[$idx]
        else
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
        end
        set -a ddirs $dir; set -a dkeys $key; set -a ddates "$date"; set -a dcwds "$cwd"
    end
    test (count $ddirs) -eq (count $cdirs); or set changed 1

    if test "$changed" = 1
        set -l lines $__tcz_proj_cache_head
        set -l i 0
        for d in $ddirs
            set i (math $i + 1)
            set -a lines "$d$TAB$dkeys[$i]$TAB$ddates[$i]$TAB$dcwds[$i]"
        end
        __tcz_write_file $cache $lines
    end

    # Each conversation's folder -> its project (__tcz_claude_project_of); dedupe,
    # keeping the newest; drop a project whose folder no longer exists.
    set -l ufolders; set -l udates
    set -l i 0
    for cwd in $dcwds
        set i (math $i + 1)
        test -n "$cwd"; or continue
        set -l proj (__tcz_claude_project_of $cwd)
        test -n "$proj"; and test -d "$proj"; or continue
        set -l j (contains -i -- "$proj" $ufolders)
        if test -n "$j"
            test "$ddates[$i]" -gt "$udates[$j]"; and set udates[$j] $ddates[$i]
        else
            set -a ufolders $proj; set -a udates $ddates[$i]
        end
    end

    # Nothing discovered: no hidden row can be judged, so the hidden file is left alone.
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
    set -l rows
    set -l i 0
    for folder in $ufolders
        set i (math $i + 1)
        set -a rows "$folder$TAB$udates[$i]"
    end
    printf '%s\n' $rows | sort -t\t -k2,2nr
end

function __tcz_claude_cwds --description 'lines: "<pane id>\t<cwd>" of every pane, across every session, currently running claude (ONE tmux list-panes -a call; the claude test is __tcz_pane_is_claude)'
    set -l TAB (printf '\t')
    set -l fmt (printf '#{pane_current_command}\t#{pane_pid}\t#{pane_id}\t#{pane_current_path}')
    for row in (tmux list-panes -a -F $fmt 2>/dev/null)
        set -l f (string split -m 2 $TAB -- $row)
        test (count $f) -eq 3; or continue
        __tcz_pane_is_claude "$f[1]" "$f[2]"; and echo $f[3]
    end
end

function __tcz_continue_cmd --description 'the command that continues Claude in a folder: the one named with setup continue, else __tcz_continue_default'
    # Read live: the per-pass memo can hold tmux's escapes for a command.
    set -l cmd (tmux show-options -gqv @tmux_lives_continue 2>/dev/null)
    test -n "$cmd"; or set cmd $__tcz_continue_default
    printf '%s\n' "$cmd"
end

function __tcz_claude_start --argument-names folder how --description 'start claude in a new session born in <folder>, typing the command that continues it there, or claude --resume when <how> is resume; print the session'"'"'s id, as the categorizer may rename it'
    set -l id (tmux new-session -d -c "$folder" -P -F '#{session_id}' 2>/dev/null)
    test -n "$id"; or return 1
    # Read only now: where no server ran, the new session started one, and that loaded the option.
    set -l cmd (__tcz_continue_cmd)
    test "$how" = resume; and set cmd 'claude --resume'
    # -l: a command named like a key (dc, home) is text too. The \: tmux takes a ; at the end of an argument for its own.
    tmux send-keys -t $id -l -- (string replace -r ';$' '\\\\;' -- "$cmd") \; send-keys -t $id Enter 2>/dev/null
    echo $id
end

function __tcz_claude_session --argument-names folder --description 'print the id of the pane claude runs in for exactly <folder> (claude keys its conversations by folder), else that of a new session that continues it there; nothing (status 1) when neither can be'
    # tmux reports resolved folders, and starts a session whose folder is missing in another one.
    set folder (path resolve -- "$folder")
    test -d "$folder"; or return 1
    for row in (__tcz_claude_cwds)
        set -l f (string split -m 1 \t -- $row)
        test "$f[2]" = "$folder"; and echo $f[1]; and return
    end
    __tcz_claude_start "$folder"
end

function __tcz_age --argument-names secs --description 'pure: seconds -> a short relative-age token (now / Nm / Nh / Nd / Nw)'
    if test "$secs" -lt 60
        echo now
    else if test "$secs" -lt 3600
        echo (math "floor($secs / 60)")m
    else if test "$secs" -lt 86400
        echo (math "floor($secs / 3600)")h
    else if test "$secs" -lt 604800
        echo (math "floor($secs / 86400)")d
    else
        echo (math "floor($secs / 604800)")w
    end
end

# --- the landing app: a full-pane chooser, one per tab (_landing-N) ---------

function __tcz_landing_model --argument-names self --description '__tcz_landing_model <self> [--open|--all] [-- <discovery rows>]: chooser rows "target\tcategory\tmark\tlast\tdisplay" for <self> (mark 2: my device is on it, 1: some client). Live general, then claude sessions (MRU first), then parked ones (claude last ran there, in a known project), then every idle project behind "▸ inactive (N)"; --open: the recent ones by group and "▸ older (N)"; --all: all of them.'
    set -e argv[1]
    # How far the gray rows are opened: empty (folded), --open or --all.
    set -l depth
    contains -- "$argv[1]" --open --all; and set depth $argv[1]; and set -e argv[1]
    set -l TAB (printf '\t')
    set -l cpids; set -l csess
    set -l me; set -l meact -1
    for line in (tmux list-clients -F "#{client_pid}$TAB#{client_session}$TAB#{client_activity}" 2>/dev/null)
        set -l f (string split -m 2 $TAB -- $line)
        test (count $f) -eq 3; or continue
        set -a cpids $f[1]; set -a csess $f[2]
        # My client: the most recently active one on my session.
        if test "$f[2]" = "$self"; and test "$f[3]" -gt $meact 2>/dev/null
            set me (count $cpids); set meact $f[3]
        end
    end
    # Sessions another client from my device is on. Clients on landing
    # sessions are skipped: those sessions are never listed.
    set -l here
    if test -n "$me"
        set -l mine (__tcz_client_device $cpids[$me])
        set -l j 0
        for pid in $cpids
            set j (math $j + 1)
            test $j -eq $me; and continue
            __tcz_is_landing $csess[$j]; and continue
            contains -- $csess[$j] $here; and continue
            set -l dev (__tcz_client_device $pid)
            test "$dev" = "$mine"; and set -a here $csess[$j]
        end
    end
    set -l disc
    if test "$argv[1]" = --
        set disc $argv[2..]
    else
        set disc (__tcz_claude_projects)
    end
    # Known projects: discovery's, and those hidden with x (hiding takes a project off the idle rows only).
    # With no row at all string split would read stdin.
    set -l known $disc (__tcz_hidden_read)
    set -q known[1]; and set known (string split -f1 $TAB -- $known)
    # A project is running when a parked session or a claude pane is in it.
    set -l busy
    # Live rows in the overview's order. A claude session goes to the claude section; so does a parked one (claude has
    # left it, and its active pane is still in the known project claude ran in), after them. Everything else is
    # general, a plain terminal in a claude project's folder too.
    set -l crows; set -l grows; set -l parked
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
        set -l ran (__tcz_tmux_sess_ran $f[1])
        test -n "$ran"; and set ran (__tcz_claude_project_of "$ran")
        set -l at (__tcz_tmux_activepath $f[1])
        set -l projs
        test -n "$ran"; and test -n "$at"; and not __tcz_generic_dir "$at"; and set projs (__tcz_landing_projects_at $at $known)
        if contains -- "$ran" $projs
            set -a parked (printf '%s\tparked\t%s\t%s\t%s' $f[1] $mark $f[4] "$f[5]")
            set -a busy $projs
        else
            set -a grows (printf '%s\tgeneral\t%s\t%s\t%s' $f[1] $mark $f[4] "$f[5]")
        end
    end
    for cwd in (__tcz_claude_cwds | string split -m 1 -f2 $TAB)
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
        set -l secs (math $now - $f[2])
        if test "$depth" != --all; and test $secs -gt $after
            set nold (math $nold + 1)
            continue
        end
        set -a pf $f[1]; set -a pm $f[2]; set -a pa $secs
    end
    set -l pg (__tcz_landing_group_of $pf)
    # general first, then the claude section: its live sessions, then the gray rows.
    for r in $grows
        printf '%s\n' $r
    end
    for r in $crows $parked
        printf '%s\n' $r
    end
    if test -z "$depth"; and test (count $pf) -gt 0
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
    set -l prows
    set -l i 0
    for folder in $pf
        set i (math $i + 1)
        set -a prows (printf '%s\t%s\t0\t%s\t%s · %s' $folder $pg[$i] $pm[$i] (path basename -- $folder) (__tcz_age $pa[$i]))
    end
    for g in $__tcz_landing_groups
        string match -- "*$TAB$g$TAB*" $prows
    end
    test $nold -gt 0; and printf 'older\tolder\t0\t%s\t▸ older (%s)\n' $nold $nold
end

function __tcz_landing_rows --argument-names self --description '__tcz_landing_rows <self> [--open|--all] [-- <discovery rows>]: all that a refresh of the landing app needs, one item a line: the launch command (empty: none), the one that continues Claude, the chooser rows (__tcz_landing_model), a --, the discovery rows -- those given, else read now.'
    set -l depth
    contains -- "$argv[2]" --open --all; and set depth $argv[2]
    set -l at (contains -i -- -- $argv)
    set -l disc
    if test -n "$at"
        set disc $argv[(math $at + 1)..]
    else
        set disc (__tcz_claude_projects)
    end
    set -l model (__tcz_landing_model "$self" $depth -- $disc)
    printf '%s\n' "$(__tcz_tmux_global launch)" "$(__tcz_continue_cmd)" $model -- $disc
end

function __tcz_landing_refresh --description '__tcz_landing_refresh <self> [--open|--all] [-- <discovery rows>]: run __tcz_landing_rows in a process of its own, in place of one still under way. Its lines are in the file __tcz_lr_file once that exists; with no such file and __tcz_lr_pid gone it failed. End it with __tcz_landing_refresh_end.'
    __tcz_landing_refresh_end
    # The rows it has come along in the environment: as arguments ps would show them.
    set -l at (contains -i -- -- $argv)
    if test -n "$at"
        set -fx __tcz_lr_known (string join \n -- $argv[(math $at + 1)..] | string collect)
        set argv $argv[1..(math $at - 1)]
    end
    set -l base (path dirname -- (__tcz_claude_project_cache))/landing-rows
    # Its own process group: a tab's hangup does not reach it before it has cleaned up, and one signal ends all of it.
    # (fish gives none to a pipe that a builtin heads.)
    status job-control full
    $__tcz_landing_refresh_cmd $base $argv </dev/null >/dev/null 2>&1 &
    set -g __tcz_lr_pid $last_pid
    status job-control interactive
    set -g __tcz_lr_file $base.$__tcz_lr_pid
    set -g __tcz_lr_since (__tcz_now_ms)
end

function __tcz_landing_refresh_end --description 'end the refresh under way, if any, taken or not; it removes its file'
    set -q __tcz_lr_pid; or return 0
    kill -s TERM -- -$__tcz_lr_pid 2>/dev/null
    set -e __tcz_lr_pid __tcz_lr_file __tcz_lr_since
end

function __tcz_landing_find --argument-names text --description 'pure: __tcz_landing_find <text> -- <model lines>: the rows whose name has <text> in it, case ignored: the closest one'"'"'s number, then every match'"'"'s in list order; nothing when none has. Closest: the name, or a session'"'"'s project, is <text>, else the name starts with it, else a word of it does, else it is anywhere; the first row among equals.'
    test -n "$text"; or return 1
    set -l re (string escape --style=regex -- "$text")
    set -l best; set -l rank 9; set -l hits; set -l i 0
    for row in $argv[3..]
        set i (math $i + 1)
        set -l f (string split -m 4 \t -- $row)
        set -l name "$f[5]"
        # A project's name is its folder's: the row adds its age.
        contains -- "$f[2]" $__tcz_landing_groups; and set name (path basename -- $f[1])
        string match -qri -- "$re" "$name"; or continue
        set -a hits $i
        set -l r 3
        string match -qri -- "(^|[^[:alnum:]])$re" "$name"; and set r 2
        string match -qri -- "^$re" "$name"; and set r 1
        string match -qri -- "^$re( · |\$)" "$name"; and set r 0
        test $r -lt $rank; and set best $i; and set rank $r
    end
    test -n "$best"; or return 1
    printf '%s\n' $best $hits
end

function __tcz_landing_older_after --description 'pure: seconds after which an idle project hides behind the chooser'"'"'s older row: the seam tmux_lives_landing_older_after, else 21 days'
    if string match -qr '^[0-9]+$' -- "$tmux_lives_landing_older_after"
        echo $tmux_lives_landing_older_after
    else
        echo 1814400
    end
end

function __tcz_project_settle --description 'pure: seconds a directory'"'"'s newest transcript must be quiet before discovery re-reads the directory: the seam tmux_lives_project_settle, else 60. A transcript still being written belongs to a working session.'
    if string match -qr '^[0-9]+$' -- "$tmux_lives_project_settle"
        echo $tmux_lives_project_settle
    else
        echo 60
    end
end

function __tcz_landing_client --argument-names self --description 'the client a landing session serves: the most recently active one attached to <self> (a tab can share it through a GUI session list or a hand attach)'
    set -l best; set -l bestact -1
    for line in (tmux list-clients -t "=$self" -F '#{client_activity} #{client_name}' 2>/dev/null)
        set -l f (string split -m 1 ' ' -- $line)
        test (count $f) -eq 2; or continue
        test "$f[1]" -gt $bestact 2>/dev/null; or continue
        set best $f[2]; set bestact $f[1]
    end
    test -n "$best"; and echo $best
end

function __tcz_landing_new_shell --argument-names client --description 'a new general session in $HOME for <client>; removed again if the switch fails'
    set -l gen (__tcz_new_general $HOME)
    test -n "$gen"; or return 1
    tmux switch-client -c "$client" -t "=$gen" 2>/dev/null; and return 0
    tmux kill-session -t "=$gen" 2>/dev/null
    return 1
end

function __tcz_landing_info --argument-names row w h --description 'the preview column for a project row, the inactive row or the older row: what Enter does, clipped to <w> cols and <h> lines'
    set -l f (string split -m 4 \t -- "$row")
    set -l MUT (__tcz_theme muted); set -l RST (__tcz_theme reset)
    set -l lines
    if contains -- "$f[2]" $__tcz_landing_groups
        set -l dir $f[1]
        string match -q -- "$HOME/*" $dir; and set dir "~"(string sub -s (math (string length -- $HOME) + 1) -- $dir)
        set -l age (__tcz_age (math (date +%s) - $f[4]))
        test "$age" = now; or set age "$age ago"
        set lines '' " $dir" " $MUT""last conversation $age$RST" '' " ⏎ $(__tcz_tmux_global continue)" ' r claude --resume'
    else if test "$f[2]" = older
        set -l noun projects
        test "$f[4]" = 1; and set noun project
        set -l over (__tcz_age (__tcz_landing_older_after))
        set lines '' " $f[4] older $noun" " $MUT""last conversation over $over ago$RST" '' ' ⏎ show them'
    else if test "$f[2]" = inactive
        set lines '' ' inactive projects' " $MUT$f[4]$RST" '' ' ⏎ show them'
    end
    set -l n 0
    for l in $lines
        test $n -lt $h; or break
        printf '%s%s\n' (__tcz_popup_truncate "$l" $w) $RST
        set n (math $n + 1)
    end
end

function __tcz_landing_start --argument-names folder how client --description 'start claude in a new session born in <folder> (__tcz_claude_start: <how> is continue or resume) and move <client> there'
    set -l id (__tcz_claude_start "$folder" $how)
    test -n "$id"; or return 1
    tmux switch-client -c "$client" -t $id 2>/dev/null; and return 0
    # The client is gone: do not leave an unwatched claude behind.
    tmux kill-session -t $id 2>/dev/null
    return 1
end

function __tcz_launch_name --argument-names cmd --description 'pure: the session a launch command makes: its first word, the folder dropped, with . and : as _ (tmux itself writes them so in a session name)'
    string match -rg '^\s*(?:\S*/)?([^\s/]+)' -- "$cmd" | string replace -ra '[.:]' _
end

function __tcz_landing_launch --argument-names cmd client take --description '__tcz_landing_launch <command> <client> [--take]: switch <client> to the session of the app named with setup launch (__tcz_launch_name), running <command> first when there is none. False when no such session came of it.'
    set -l name (__tcz_launch_name "$cmd")
    test -n "$name"; or return 1
    if not tmux has-session -t "=$name" 2>/dev/null
        # It runs outside tmux, so that a script that asks for TMUX or a terminal moves no client. (One that calls
        # switch-client unasked moves the client active last.) That puts its tmux on the default server: from an app on
        # another one it is not run.
        set -l sock (env -u TMUX -u TMUX_PANE tmux display-message -p '#{socket_path}' 2>/dev/null)
        test "$sock" = (string split -f1 , -- "$TMUX"); or return 1
        __tcz_landing_say "starting $name …"
        # Seconds it may take (seam tmux_lives_launch_wait): macOS has no timeout. With no session by then its process
        # group is ended; with one it runs on.
        set -l wait 10
        string match -qr '^[1-9][0-9]*$' -- "$tmux_lives_launch_wait"; and set wait $tmux_lives_launch_wait
        status job-control full          # the group; the user's own fish, as the command may be a function
        env -u TMUX -u TMUX_PANE -u __tcz_quiet fish -c "$cmd" </dev/null >/dev/null 2>&1 &
        set -l pid $last_pid
        status job-control interactive
        for i in (seq (math "$wait * 20"))
            jobs -q $pid; or break
            sleep 0.05
        end
        if not tmux has-session -t "=$name" 2>/dev/null
            jobs -q $pid; and kill -s KILL -- -$pid 2>/dev/null
            return 1
        end
    end
    __tcz_switch $name "$client" $take
end

function __tcz_landing_paint --description '__tcz_landing_paint <sel> <rows> <cols> <hold> <mode> <current> -- <model lines...>: diff-paint the header (SWITCHING when <mode> is switch, else LANDING) and frame. A notice (__tcz_lp_note) replaces badge and legend, a search (__tcz_lp_find, __tcz_lp_hits) the legend. <hold> = 1: a held move, the preview kept. <current>: the session marked [current]. Returns 1 when nothing shown changed.'
    set -l sel $argv[1]; set -l rows $argv[2]; set -l cols $argv[3]; set -l hold $argv[4]
    set -l mode $argv[5]; set -l current $argv[6]
    set -e argv[1..7]
    set -l model $argv
    set -l lay (__tcz_popup_layout $cols | string split ' ')
    set -l cap
    set -l f (string split -m 2 \t -- $model[(math $sel + 1)])
    if test "$hold" != 1; and test $lay[2] -gt 0; and test -n "$f[1]"; and not contains -- "$f[2]" $__tcz_landing_idle_categories
        set cap (tmux capture-pane -e -p -t (__tcz_session_target "$f[1]") 2>/dev/null)
    end
    # <hold> is in the key: the quiet repaint after a hold, same row, must not be skipped.
    # __tcz_lp_find is set, if empty, while a search is open.
    set -l find
    set -q __tcz_lp_find; and set find "search $__tcz_lp_find"
    # From the refresh's own read of the options. Only its name is used: a command past its first word can hold tmux's escapes here.
    set -l launch (__tcz_tmux_global launch)
    # The preview names the continue command.
    set -l key (string join \n -- $sel $rows $cols $hold "$mode" "$current" "$__tcz_lp_note" "$find" "$launch" "$(__tcz_tmux_global continue)" $model $cap | string collect)
    if test "$__tcz_pe_force" != 1; and set -q __tcz_lp_key; and test "$key" = "$__tcz_lp_key"
        return 1
    end
    set -g __tcz_lp_key "$key"
    # The mode color says which app this is: coral for the landing app, teal for the switcher over a session.
    set -l mc 203; set -l badge LANDING
    # x hides on a gray row and kills on a live one.
    set -l xdo kill
    contains -- "$f[2]" $__tcz_landing_idle_categories; and set xdo hide
    set -l app (__tcz_launch_name "$launch")
    test -n "$app"; and set app '`' (__tcz_popup_truncate $app 7)          # a cell is 10 wide, its gap included
    set -l keys '↑↓' move '⏎' open '␣' search $app n new r resume x $xdo d detach
    if test "$mode" = switch
        set mc 37; set badge SWITCHING
        set -a keys esc close
    end
    set -g __tcz_pf_keep $hold; set -g __tcz_pf_cap $cap
    set -l frame (__tcz_popup_frame $sel $lay[1] $lay[2] (math $rows - 3) "$current" $mc -- $model)
    set -g __tcz_pf_keep 0; set -g __tcz_pf_cap
    # Three header rows over the frame: the top line, the badge and legend, the header line.
    set -l top (printf '\e[38;5;%sm%s\e[0m' $mc (string repeat -n (math $cols - 1) $__tcz_landing_frame_glyphs[4]))
    set badge (printf '\e[1;7;38;5;%sm %s \e[0m' $mc $badge)
    if test -n "$find"
        # A search: the text with a block cursor, which match the pointer is on (0: none), of how many, and the keys that work.
        set -l MUT (__tcz_theme muted); set -l RST (__tcz_theme reset)
        set keys esc cancel
        set -l at ''
        if set -q __tcz_lp_hits[1]
            set keys '⏎' open '↑↓' next esc cancel
            set at "  $MUT"(contains -i -- (math $sel + 1) $__tcz_lp_hits; or echo 0)" of "(count $__tcz_lp_hits)"$RST"
        else if test -n "$__tcz_lp_find"
            set at (printf '  \e[1;38;5;208mno match\e[0m')
        end
        set badge "$badge  $MUT""search$RST "(printf '\e[1m%s\e[7m \e[0m' "$__tcz_lp_find")"$at  "
    end
    # The last key's padding goes, or a legend that fits would end in a ….
    set -l legend "$badge"(__tcz_legend_row 10 $keys | string trim -r)
    # A notice (killed, hid) takes the badge and legend's place until the next key that is taken.
    test -n "$__tcz_lp_note"; and set legend (printf '\e[1;38;5;208m  %s\e[0m' "$__tcz_lp_note")
    __tcz_popup_emit "$top" (__tcz_popup_truncate "$legend" (math $cols - 1)) (__tcz_landing_header_line $lay[1] $lay[2] $cols $mc) $frame
end

function __tcz_landing_header_line --argument-names listw prevw cols color --description 'pure: the header line under the badge and key legend: <cols> - 1 wide (as the legend) in 256-color <color>, with the junction over the list/preview divider when there is a preview (glyphs: __tcz_landing_frame_glyphs)'
    set -l g $__tcz_landing_frame_glyphs
    set -l w (math $cols - 1)
    set -l line (string repeat -n $w $g[1])
    if test $prevw -gt 0; and test $listw -lt $w
        # Quoted: a zero-width repeat is an empty list, which would empty an unquoted concatenation.
        set -l left (string repeat -n $listw $g[1])
        set -l right (string repeat -n (math $w - $listw - 1) $g[1])
        set line "$left$g[2]$right"
    end
    printf '\e[38;5;%sm%s\e[0m' $color "$line"
end

function __tcz_tty_drain --argument-names last --description 'discard input until 0.3 s pass with none: a burst whose tail straggles in over several reads is one burst. <last> is the key token read just before; true when the burst, that key included, ended in Return.'
    # A read returns at once while bytes flow; only the final, empty one waits.
    while __tcz_popup_readbyte 3
        set last $__tcz_rk_byte $__tcz_rk_left
        set -g __tcz_rk_left
    end
    contains -- "$last[-1]" enter 0d 0a
end

function __tcz_tty_size --description 'the tty'"'"'s rows and columns, one per line; nothing (status 1) when stty cannot tell'
    set -l sz (stty size 2>/dev/null)
    string match -qr '^[1-9][0-9]* [1-9][0-9]*$' -- "$sz"; or return 1
    string split ' ' -- $sz
end

function __tcz_now_ms --description 'milliseconds on a clock for short intervals: /proc/uptime where it exists (no fork), else perl, else whole seconds'
    if test -r /proc/uptime
        read -l up rest < /proc/uptime
        math "round($up * 1000)"
    else if command -q perl
        perl -MTime::HiRes=time -e 'printf("%d\n", time() * 1000)'
    else
        math (date +%s) '*' 1000
    end
end

function __tcz_landing_say --argument-names text --description 'write <text> on the legend'"'"'s row at once, cut to the page'"'"'s width as a painted notice is. Sets __tcz_pe_force: the legend is overwritten, so the next paint is a full one.'
    set -l sz (__tcz_tty_size); or set sz 24 80
    printf '\e[2;1H\e[K\e[1;38;5;208m%s\e[0m' (__tcz_popup_truncate "  $text" (math $sz[2] - 1))
    set -g __tcz_pe_force 1
end

function __tcz_landing_confirm --argument-names what --description 'ask "<what> ?  (y/n)" on the legend'"'"'s row and read one key: true on y or Y.'
    __tcz_landing_say "$what ?  (y/n)"
    stty min 1 time 0 2>/dev/null
    __tcz_popup_readbyte
    contains -- "$__tcz_rk_byte" 79 59
end

function __tcz_landing --argument-names mode client --description 'the landing app: a full-pane chooser that never exits on its own (q and Esc are no-ops; pane-died respawns a crash). `switch <client> [--take]`: the switcher, the same app in a popup over <client>'"'"'s session -- that session marked [current] under the pointer, no settle window; an action, d, q or Esc closes it.'
    set -l TAB (printf '\t')
    set -l take ''
    contains -- --take $argv; and set take --take
    set -l current ''
    if test "$mode" = switch
        # display-popup does not expand a format after `--`: resolve the client from inside the popup.
        if test -z "$client"; or string match -q '*#{*' -- "$client"
            set client (tmux display-message -p '#{client_name}' 2>/dev/null)
        end
        # display-message -c ignores the client for any format and answers for the newest one: read the client's session off the list.
        for line in (tmux list-clients -F "#{client_name}$TAB#{client_session}" 2>/dev/null)
            set -l f (string split -m 1 $TAB -- $line)
            test "$f[1]" = "$client"; and set current $f[2]
        end
        test -n "$current"; or set current (tmux display-message -p '#{session_name}' 2>/dev/null)
    else
        set mode landing
        set client ''
    end
    # The session this app serves: its own landing session, or the one the switcher opened over.
    set -l self $current
    test $mode = landing; and set self (__tcz_session_of_pane "$TMUX_PANE")
    set -l saved (stty -g 2>/dev/null)
    stty -icanon -echo 2>/dev/null
    printf '\e[?25l\e[2J'
    set -g __tcz_pe_prev
    set -g __tcz_pe_force 1
    set -e __tcz_lp_key
    set -g __tcz_lp_note ''
    set -e __tcz_lp_find __tcz_lp_hits        # the search text, set (if empty) while a search is open, and the matching rows
    set -g __tcz_rk_left              # input read and not used yet (__tcz_popup_readbyte)
    set -l model; set -l disc; set -l sel 0; set -l size ''; set -l rows; set -l cols
    set -l stale 1                    # re-snapshot on the next turn
    set -l pass 0                     # 0 = the idle-project list is due
    set -l pending ''                 # a key already read: past a held move, or at the first paint
    set -l hold 0                     # 1 after a move or a search's text: repaint the list only until input is quiet
    set -l depth                      # how far the gray rows are opened: empty, --open or --all; until the app restarts
    set -l shown                      # the targets listed when a gray row was opened, to find the first revealed row
    # The settle window: typed-ahead text can still arrive just after the first paint. Over on one quiet second, the
    # first key that acts, or text that ended in its Return.
    # - 3: the page is not drawn yet
    # - 1: a key other than a move waits 0.3 s to show it came alone
    # - 2: the same, and text came without its Return: the next lone Enter is that Return
    # - 0: over
    set -l settle 3
    test $mode = switch; and set settle 0     # the switcher opens on a keypress: nothing was typed ahead
    set -l back; set -l backsel 0; set -l backdepth  # $model, $sel and $depth when a search opened: Esc puts them back
    set -l xlast                      # the last x, on __tcz_now_ms: a repeat within a second is not taken
    set -l launch                     # the user's own app (setup launch), read when its key is pressed
    # Idle cadence: once idle_after seconds pass with no key, refresh every idle_refresh seconds (test
    # seams; 60 and 15). `idle` counts read timeouts in deciseconds, so it never runs ahead of the clock.
    set -l idle 0; set -l idle_after 600; set -l slow 150
    string match -qr '^[0-9]+(\.[0-9]+)?$' -- "$tmux_lives_landing_idle_after"
    and set idle_after (math "round($tmux_lives_landing_idle_after * 10)")
    string match -qr '^[0-9]+(\.[0-9]+)?$' -- "$tmux_lives_landing_idle_refresh"
    and set slow (math "min(255, max(1, round($tmux_lives_landing_idle_refresh * 10)))")
    # How long a timed refresh may take, in ms (seam tmux_lives_landing_refresh_limit, in seconds; 10).
    set -l limit 10000
    string match -qr '^[1-9][0-9]*$' -- "$tmux_lives_landing_refresh_limit"; and set limit (math "$tmux_lives_landing_refresh_limit * 1000")
    while true
        # Live sessions re-snapshot every 3 s (15 s once idle) and after an action; the
        # idle-project list only every 10th pass and after an action (running
        # claude panes are still checked every pass). A move only repaints.
        # - after an action: here, as the user waits for it; it overtakes a timed refresh under way
        # - a timed refresh: beside the app, taken when it is ready and no move is under way
        set -l got
        if test $stale -eq 1
            __tcz_landing_refresh_end
            __tcz_ps_flush
            __tcz_tmux_flush
            set -l known -- $disc; test $pass -eq 0; and set known
            set got (__tcz_landing_rows "$self" $depth $known)
        else if test $hold -eq 0; and set -q __tcz_lr_pid; and test -e $__tcz_lr_file
            set got (string split \n < $__tcz_lr_file)
            __tcz_landing_refresh_end
        end
        if set -l cut (contains -i -- -- $got)
            set pass (math "($pass + 1) % 10")
            # The legend and the preview read these two commands from the per-pass memo. The second takes the place of the
            # option's own copy there, which has tmux's escapes.
            set -g __tcz_tmux_g_launch $got[1]
            set -g __tcz_tmux_g_continue $got[2]
            set disc $got[(math $cut + 1)..]
            # The pointer follows its row (target and category) when rows shift.
            set -l keep (string replace -r '^([^\t]*\t[^\t]*)\t.*$' '$1' -- $model[(math $sel + 1)])
            set model $got[2..$cut]; set -e model[1 -1]
            set -l at (contains -i -- "$keep" (string replace -r '^([^\t]*\t[^\t]*)\t.*$' '$1' -- $model))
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
            if test -n "$at"
                set sel (math $at - 1)
            else if test $sel -ge (count $model)
                set sel (math (count $model) - 1)
                test $sel -lt 0; and set sel 0          # an empty list: no row, never -1
            end
            if set -q shown[1]
                # A gray row was opened: the pointer goes to the first project it revealed.
                set -l i 0
                for r in $model
                    set i (math $i + 1)
                    set -l rf (string split -m 2 \t -- $r)
                    contains -- "$rf[2]" $__tcz_landing_groups; or continue
                    contains -- "$rf[1]" $shown; and continue
                    set sel (math $i - 1)
                    break
                end
                set shown
            end
            # Names change: match again. The pointer stays on its row.
            set -q __tcz_lp_find; and set -g __tcz_lp_hits (__tcz_landing_find "$__tcz_lp_find" -- $model)[2..]
            set stale 0
        end
        if test $hold -eq 0
            set rows 24; set cols 80
            set -l sz (__tcz_tty_size); and set rows $sz[1]; and set cols $sz[2]
            if test "$rows $cols" != "$size"
                set size "$rows $cols"
                set -g __tcz_pe_force 1
            end
        end
        __tcz_landing_paint $sel $rows $cols $hold $mode "$current" -- $model
        if test $settle -eq 3
            # An Enter already waiting at the first paint was typed before anybody saw a row: it opens none.
            set settle 1
            set pending enter
            while test "$pending" = enter
                set pending (__tcz_popup_readkey timeout 0)
            end
            test "$pending" = timeout; and set pending ''
        end
        set -l rkmode timeout
        set -q __tcz_lp_find; and set rkmode text
        set -l tok $pending
        set pending ''
        if test -z "$tok"
            set -l wait 30
            if test $hold -eq 1
                set wait 2                # 0.2 s with no key ends a hold (stty counts tenths)
            else if test $settle -gt 0
                set wait 10
            else if test $idle -ge $idle_after
                set wait $slow
            end
            # A refresh under way is looked for every 0.2 s.
            set -q __tcz_lr_pid; and set wait 2
            set tok (__tcz_popup_readkey $rkmode $wait)
            if test "$tok" = timeout; and test $hold -eq 1
                # Input went quiet after a move: repaint with the preview, without a refresh.
                set hold 0
                set tok quiet
            else if test "$tok" = timeout
                if not set -q __tcz_lr_pid
                    set settle 0
                    test $idle -lt $idle_after; and set idle (math $idle + $wait)
                    set -l known -- $disc; test $pass -eq 0; and set known
                    __tcz_landing_refresh "$self" $depth $known
                end
                # Nothing is painted until it is there or a key is.
                while test "$tok" = timeout; and not test -e $__tcz_lr_file; and jobs -q $__tcz_lr_pid
                    if test (math (__tcz_now_ms) - $__tcz_lr_since) -ge $limit
                        # It hangs. The next timeout starts a fresh one.
                        __tcz_landing_refresh_end
                        break
                    end
                    set tok (__tcz_popup_readkey $rkmode 2)
                end
            end
            if not contains -- $tok timeout quiet
                # Any key wakes an idle tab: refresh now (project list too), then back to 3 s.
                test $idle -ge $idle_after; and set pass 0; and __tcz_landing_refresh "$self" $depth
                set idle 0
            end
        end
        if set -q __tcz_lp_find; and not contains -- $tok timeout quiet up down
            # A search takes all the text that is queued, up to its limit, then acts on the key read past it.
            set -l was "$__tcz_lp_find"
            while string match -q -- '+*' "$tok"; or test "$tok" = back
                if test "$tok" = back
                    set __tcz_lp_find (string sub -e -1 -- "$__tcz_lp_find")
                else if test "$tok" = '+ '; and test -z "$__tcz_lp_find"
                    # A search does not start with a space, nor with the rest of a held Space that opened it.
                else if test (string length -- "$__tcz_lp_find") -lt $__tcz_landing_find_max
                    set __tcz_lp_find "$__tcz_lp_find"(string sub -s 2 -- "$tok")
                else
                    __tcz_tty_drain
                    set tok drained
                    break
                end
                # With nothing kept, the last read took all there was.
                set tok timeout
                set -q __tcz_rk_left[1]; and set tok (__tcz_popup_readkey text 0)
            end
            if test "$__tcz_lp_find" != "$was"
                # The pointer goes to the closest match; with none it stays.
                set -l found (__tcz_landing_find "$__tcz_lp_find" -- $model)
                set -q found[1]; and set sel (math $found[1] - 1)
                set -g __tcz_lp_hits $found[2..]
                set hold 1
            end
            # Enter opens the row under the pointer only when it matches what was typed.
            test "$tok" = enter; and not contains -- (math $sel + 1) $__tcz_lp_hits; and set tok drained
            if contains -- $tok enter cancel
                # Either ends the search. Esc also puts the old list and pointer back, for the refresh to find that row again.
                set -e __tcz_lp_find __tcz_lp_hits
                set depth $backdepth
                if test $tok = cancel
                    set model $back; set sel $backsel; set stale 1
                    set tok drained
                end
            else if not contains -- $tok up down
                set tok drained
            end
        else if contains -- $tok up down pgup pgdn
            # Held keys: discard queued repeats, one step per frame. A different key read past is kept for the next
            # turn, where these same rules apply to it. A move never leaves the landing: it acts in the settle window
            # too, and does not end it.
            # With nothing kept, the last read took all there was.
            while set -q __tcz_rk_left[1]; and test -z "$pending"
                set pending (__tcz_popup_readkey $rkmode 0)
                contains -- $pending up down pgup pgdn timeout; and set pending ''
            end
        else if not contains -- $tok timeout quiet $__tcz_landing_find_key
            # A key acts only alone. More input already pending means typed-ahead or pasted text (ShellFish
            # types `cd "<dir>"` + Enter into every new tab): drain it all, act on none. Not the search key:
            # it only opens the search, and what is queued behind it is its text.
            set -l k2 (__tcz_popup_readkey timeout 0)
            if test "$tok $k2" = 'enter enter'
                # CR LF is one Return, not a burst. The tty turns a CR into an LF, so it reads as two Enters.
                set k2 (__tcz_popup_readkey timeout 0)
            end
            if test $settle -gt 0; and contains -- "$k2" timeout $tok
                # Alone so far: typed-ahead text has more behind it, a person's key at most its own repeats.
                set k2 $tok
                while test "$k2" = "$tok"
                    set k2 (__tcz_popup_readkey timeout 3)
                end
            end
            if test "$k2" != timeout
                # Text without its Return keeps an open window open for it; a closed one stays closed.
                __tcz_tty_drain $k2; and set settle 0
                test $settle -gt 0; and set settle 2
                set tok drained
            else
                test "$settle $tok" = '2 enter'; and set tok drained; and set settle 0
                if test $tok = launch
                    # Read live, for a change made since the last refresh. With no app set the key means nothing here.
                    set launch (tmux show-options -gqv @tmux_lives_launch 2>/dev/null)
                    test -n "$launch"; or set tok other
                end
                # Only a key that acts ends the window: a lone c can be the start of a cd.
                contains -- $tok enter r n d kill launch; and set settle 0
            end
        end
        contains -- $tok up down pgup pgdn $__tcz_landing_find_key; and set hold 1
        set -l n (count $model)
        set -l row (string split \t -- $model[(math $sel + 1)])
        if test "$tok" = kill
            # x acts in place and the next row slides under the pointer: a double tap or a held key
            # must not act on it. Each repeat restarts the second.
            set -l xnow (__tcz_now_ms)
            set -l xprev $xlast
            set xlast $xnow
            test -n "$xprev"; and test (math $xnow - $xprev) -lt 1000; and continue
        end
        # A notice lasts until the next key that is taken.
        contains -- $tok timeout quiet drained; or set -g __tcz_lp_note ''
        switch $tok
            case timeout
                # The refresh is over. One that failed left no file: build the rows here. One the limit ended waits for the next timeout.
                set -q __tcz_lr_pid; and not test -e $__tcz_lr_file; and set stale 1
            case up down
                # Moves wrap around the ends; page keys stop at them. With a search typed they go from match to match.
                if test -n "$__tcz_lp_find"
                    set -l hits $__tcz_lp_hits; set -l past -gt
                    test $tok = up; and set hits $hits[-1..1]; and set past -lt
                    set -q hits[1]; or continue
                    set -l to $hits[1]
                    for h in $hits
                        test $h $past (math $sel + 1); and set to $h; and break
                    end
                    set sel (math $to - 1)
                else if test $n -gt 0
                    set -l step 1
                    test $tok = up; and set step -1
                    set sel (math "($sel + $step + $n) % $n")
                end
            case pgup
                # A page is one frame height (rows - 3) less one row.
                set sel (math "max(0, $sel - max(1, $rows - 4))")
            case pgdn
                test $n -gt 0; and set sel (math "min($n - 1, $sel + max(1, $rows - 4))")
            case $__tcz_landing_find_key
                # The search: every project is listed while it is open.
                set settle 0
                set back $model; set backsel $sel; set backdepth $depth
                set depth --all
                set -g __tcz_lp_find ''; set -g __tcz_lp_hits
                set stale 1
            case enter r n launch
                if test $tok = enter; and contains -- "$row[2]" $__tcz_landing_fold_categories
                    # A row that folds projects away: open it, one level per row.
                    set depth --open
                    test "$row[2]" = older; and set depth --all
                    set shown (string split -f1 \t -- $model)
                    set stale 1
                    continue
                end
                set stale 1; set pass 0
                # My client: the switcher's own, or the landing tab's, read at action time.
                set -l to $client
                test -n "$to"; or set to (__tcz_landing_client "$self")
                test -n "$to"; or continue
                if test $tok = n
                    __tcz_landing_new_shell $to
                else if test $tok = launch
                    if not __tcz_landing_launch "$launch" $to $take
                        set -g __tcz_lp_note "could not start "(__tcz_launch_name "$launch")
                        __tcz_tty_drain          # typed while the command ran: meant for the app
                        continue
                    end
                else if contains -- "$row[2]" $__tcz_landing_groups
                    set -l how continue
                    test $tok = r; and set how resume
                    __tcz_landing_start $row[1] $how $to
                else
                    test $tok = enter; and test -n "$row[1]"; or continue
                    __tcz_switch $row[1] $to $take
                end
                # The switcher closes once it acted.
                test $mode = switch; and break
                # Leave once no tab is left here. A failed move leaves this tab
                # here, and killing an attached landing session would detach it.
                set -l others (tmux list-clients -t "=$self" -F '#{client_name}' 2>/dev/null)
                test (count $others) -eq 0; and tmux kill-session -t "=$self" 2>/dev/null
                test $tok = launch; and __tcz_tty_drain          # as above, on a page another tab keeps open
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
                        __tcz_ps_flush
                        for r in (__tcz_landing_model "$self" --all -- $disc)
                            set -l f (string split -m 4 \t -- $r)
                            contains -- "$f[2]" $__tcz_landing_groups; or continue
                            test "$row[2]" = older; and test (math $now - $f[4]) -le $after; and continue
                            set -a victims "$f[1]$TAB$f[4]"
                        end
                        set -l noun projects
                        test (count $victims) -eq 1; and set noun project
                        set what (count $victims)" $row[2] $noun"
                        test "$row[2]" = inactive; and set what "all $what"
                        __tcz_landing_confirm "hide $what"; or set victims
                    end
                    if test (count $victims) -gt 0
                        if __tcz_landing_hide $victims
                            set -g __tcz_lp_note "hid $what"
                        else
                            set -g __tcz_lp_note "could not hide $what"
                        end
                    end
                    set stale 1; set pass 0
                    continue
                end
                if __tcz_landing_confirm "kill $row[1]"
                    # The prompt waits as long as it takes, and the tick renames sessions meanwhile: the kill can miss.
                    set -l killed 1
                    if __tcz_landing_ready
                        # Its tabs land on landing, like any closing session.
                        __tcz_session_close $row[1]; or set killed 0
                    else
                        # Landing off: its tabs detach, as __tmux_lives_close does.
                        tmux set-option -t (__tcz_session_target $row[1]) detach-on-destroy on \; kill-session -t "=$row[1]" 2>/dev/null; or set killed 0
                    end
                    # The switcher's own session is gone and its client landed or detached: nothing is left to switch.
                    test "$row[1]" = "$current"; and break
                    if test $killed -eq 0
                        set -g __tcz_lp_note "could not kill $row[1]"
                    else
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
                end
                set stale 1; set pass 0
            case d
                set stale 1; set pass 0
                set -l to $client
                test -n "$to"; or set to (__tcz_landing_client "$self")
                test -n "$to"; and tmux detach-client -t $to 2>/dev/null
                test $mode = switch; and break
                # A detached client can linger in the list for a moment: leave it out.
                set -l others (tmux list-clients -t "=$self" -F '#{client_name}' 2>/dev/null | string match -v -- "$to")
                test (count $others) -eq 0; and tmux kill-session -t "=$self" 2>/dev/null
            case cancel
                # q and Esc close the switcher; in landing mode they do nothing.
                test $mode = switch; and break
        end
    end
    __tcz_landing_refresh_end
    stty $saved 2>/dev/null
    printf '\e[?25h'
end

function __tcz_commandeer --argument-names client session landing --description 'commandeer <client> <session> [landing]: bounce a fresh ShellFish springboard onto a real session, or -- with <landing> = on -- onto a new landing session (default off = today: bounce to a general session)'
    # ShellFish (tmux toggle ON) creates each tab as `new-session -s shellfish-N`
    # with no -A: the session is a disposable landing pad. Bounce the client to
    # the MRU detached general session (plain-login parity) and dispose of the
    # springboard. Only ever touches FRESH, BARE shellfish-N sessions.
    string match -qr '^shellfish-[0-9]+$' -- "$session"; or return 0
    set -l cmds (tmux list-panes -t (__tcz_session_target "$session") -F '#{pane_current_command}' 2>/dev/null)
    test (count $cmds) -eq 1; or return 0
    contains -- $cmds[1] $__tcz_shells; or return 0
    if test "$landing" = on
        # Create-and-switch in one tmux call (__tcz_landing_new) so the tick
        # sweep can never see the new landing session clientless. Dispose of
        # the springboard only once that succeeded.
        __tcz_landing_new "$client" >/dev/null; and tmux kill-session -t "=$session" 2>/dev/null
        return 0
    end
    set -l created 0
    set -l target (__tcz_pick_general "$session")
    if test -z "$target"
        # Pin $HOME here, not inside __tcz_new_general: THIS path is the one
        # whose caller has no cwd worth honouring. client-attached dispatches a
        # run-shell, which was measured on an isolated -L socket to execute at
        # the tmux SERVER's cwd (on rocket, ~/workspace/tmux-lives — wherever
        # the server happened to be started), so an inherited birth dir would
        # name a fresh commandeered tab after that directory under pane-cwd
        # naming. The other caller of __tcz_new_general — the `new-general`
        # dispatcher case, reached from __tmux_lives_picker outside tmux — is a
        # plain child of the user's interactive shell and deliberately inherits.
        set target (__tcz_new_general "$HOME")
        set created 1
    end
    test -n "$target"; or return 0
    __tcz_ghosts "$target"
    # Dispose of the springboard only after a SUCCESSFUL switch — on failure the
    # client is still sitting on it. Clean up our own fallback session likewise.
    if tmux switch-client -c "$client" -t "=$target" 2>/dev/null
        tmux kill-session -t "=$session" 2>/dev/null
    else if test $created -eq 1
        tmux kill-session -t "=$target" 2>/dev/null
    end
    return 0
end

function __tcz_popup_layout --argument-names cols --description 'cols -> "listwidth previewwidth" (preview 0 when too narrow)'
    test -n "$cols"; and test "$cols" -gt 0 2>/dev/null; or set cols 80
    if test $cols -lt 60
        echo "$cols 0"
        return 0
    end
    set -l list (math "floor($cols * 42 / 100)")
    test $list -lt 20; and set list 20
    test $list -gt 40; and set list 40
    set -l prev (math "$cols - $list - 1")
    test $prev -lt 1; and set prev 1
    echo "$list $prev"
end

function __tcz_popup_shorten --argument-names width --description 'pure: __tcz_popup_shorten <width> <lines...>: each line cut to <width> DISPLAY COLUMNS with a trailing … (wide/zero-width AND SGR-aware; never cuts mid-escape; a line with color in it resets it before the …)'
    set -q argv[2]; or return 0
    # string shorten also cuts a line that fits when it ends in an escape: a zero-width space goes last while it looks.
    string shorten -m $width -c \e'[0m…' -- $argv[2..]\u200b | string trim -r -c \u200b | string replace -r '^([^\e]*)\e\[0m…$' '$1…'
end

function __tcz_popup_truncate --argument-names text width --description 'truncate text to <width> DISPLAY COLUMNS (__tcz_popup_shorten); nothing for a width below 1'
    test -n "$width"; and test "$width" -gt 0 2>/dev/null; or begin; echo ''; return 0; end
    __tcz_popup_shorten $width "$text"
end

function __tcz_popup_list_row --argument-names listwidth sel current row find --description 'pure: one chooser row, exactly <listwidth> columns, between its section'"'"'s rail and a right rail two columns in: green in general, orange in the claude section, gray for the fold rows. A parked row is faint and marked [exited]. <sel> = 1: the pointer in the rail cell and the band behind the text. <current>: the [current] session. <find>: a search'"'"'s text, marked in the name.'
    set -l f (string split -m 4 \t -- "$row")
    set -l name "$f[1]"; set -l cat "$f[2]"; set -l att "$f[3]"; set -l disp "$f[5]"
    # Section color (rail, pointer) and right-rail color; the text stops three columns short: a gap, the right rail, a blank.
    set -l sc 208; set -l rc 208; set -l textw (math $listwidth - 5)
    if test "$cat" = general
        set sc 2; set rc 2
    else if contains -- "$cat" $__tcz_landing_fold_categories
        set rc 245
    end
    # Only a live row can be current: the inactive and older rows and an idle project are no session.
    set -l iscur 0
    test -n "$current"; and test "$name" = "$current"; and not contains -- "$cat" $__tcz_landing_idle_categories; and set iscur 1
    set -l mk ''
    if test $iscur -eq 1
        set mk '[current]'
    else if test "$att" = 2
        set mk '[here]'
    else if test "$att" = 1
        set mk '[attached]'
    end
    # A parked row is marked [exited], before its other marker.
    set -l ex ''
    test "$cat" = parked; and set ex '[exited]'
    # The markers sit flush right, a space before each. The row's own is dropped when the name would get no room;
    # [exited] gives way sooner: it stays only when the whole name still fits beside it.
    set -l namespace $textw
    if test -n "$mk"
        set namespace (math $textw - (string length -- "$mk") - 1)
        if test $namespace -lt 1
            set mk ''; set namespace $textw
        end
    end
    if test -n "$ex"
        set -l room (math $namespace - (string length -- "$ex") - 1)
        if test $room -ge 1; and test $room -ge (string length --visible -- "$disp")
            set namespace $room
        else
            set ex ''
        end
    end
    test $namespace -lt 1; and set namespace 1
    set -l shown (__tcz_popup_truncate "$disp" $namespace)
    set -l pad (math $namespace - (string length --visible -- "$shown"))
    test $pad -lt 0; and set pad 0
    set -l pads (string repeat -n $pad ' ')
    # The name's style and what ends it: idle projects are muted (name, then age), the fold rows gray, the current
    # session yellow, a parked one faint.
    set -l style ''; set -l rest ''
    if contains -- "$cat" $__tcz_landing_groups
        set -l nl (string length -- (string replace -r ' · [^·]*$' '' -- "$disp"))
        set style (printf '\e[38;5;247m')
        set rest (printf '\e[38;5;243m%s\e[39m' (string sub -s (math $nl + 1) -- "$shown"))
        set shown (string sub -l $nl -- "$shown")
    else if contains -- "$cat" $__tcz_landing_fold_categories
        set style (printf '\e[38;5;247m'); set rest (printf '\e[39m')
    else if test $iscur -eq 1
        set style (printf '\e[38;5;179m'); set rest (printf '\e[39m')
    else if test "$cat" = parked
        set style (printf '\e[2m'); set rest (printf '\e[22m')
    end
    if test -n "$find"
        # A match is bold teal (22 first: on a faint row bold alone stays faint), then the name's own style again.
        set -l mark (printf '\e[22;1;38;5;44m$0\e[22;39m%s' "$style")
        set shown (string replace -ria -- (string escape --style=regex -- "$find") "$mark" "$shown")
    end
    set -l text "$style$shown$rest"
    set -l mkpart ''
    if test -n "$mk"
        set mkpart (printf ' \e[2m%s\e[22m' $mk)
        test $iscur -eq 1; and test "$sel" != 1; and set mkpart (printf ' \e[38;5;179m%s\e[39m' $mk)
    end
    test -n "$ex"; and set mkpart (printf ' \e[2m%s\e[22m%s' $ex "$mkpart")
    # The row's text, which the band lies behind under the pointer, and what follows it up to the right rail:
    # the text runs through the last marker, else it is the name alone and the padding follows.
    set -l body "$text$pads$mkpart"; set -l tail ' '
    if test -z "$mkpart"
        set body "$text"; set tail "$pads "
    end
    # The rail cell: the pointer, the current session's ❯, or the section's rail.
    set -l lead (printf '\e[38;5;%sm│\e[39m ' $sc)
    test $iscur -eq 1; and set lead (printf '\e[38;5;179m❯\e[39m ')
    if test "$sel" = 1
        # The band fades at both ends: a half-tone cell before the text and one after it.
        set -l edge (__tcz_theme band-edge)
        # The pointer is its section's color, yellow on the current session.
        set -l pc $sc
        test $iscur -eq 1; and set pc 179
        set lead (printf '\e[38;5;%sm%s\e[39m%s ' $pc $__tcz_landing_frame_glyphs[5] $edge)
        set body (printf '%s%s%s \e[49m' (__tcz_theme band) "$body" $edge)
        set tail (string sub -s 2 -- "$tail")
    end
    printf '%s%s%s\e[0m\e[38;5;%sm│\e[0m \n' "$lead" "$body" "$tail" $rc
end

function __tcz_popup_list_lines --argument-names listwidth selidx current --description 'landing rows (stdin) -> the chooser list, every line <listwidth> wide: general, then claude (live sessions, a box per directory, the gray inactive or older box); right rails, no bottom borders. Pointer on row #<selidx> (-1: none); <current> marked. Records each row, its line and the first line its window keeps in __tcz_pl_row, __tcz_pl_line and __tcz_pl_first.'
    test -n "$listwidth"; and test "$listwidth" -gt 0 2>/dev/null; or set listwidth 30
    test -n "$selidx"; or set selidx 0
    set -g __tcz_pl_row; set -g __tcz_pl_line; set -g __tcz_pl_first
    set -l sect ''; set -l box ''; set -l n 0; set -l idx 0
    while read -l row
        set -l f (string split -m 4 \t -- $row)
        test (count $f) -ge 5; or continue
        # Sections: general, else claude. Boxes: an idle project's group, and the inactive or older row's own.
        set -l rsect claude; set -l rbox ''
        test "$f[2]" = general; and set rsect general
        contains -- "$f[2]" $__tcz_landing_idle_categories; and set rbox $f[2]
        set -l first 0
        if test "$rsect" != "$sect"
            set -l c 208
            test $rsect = general; and set c 2
            set -l lead "╭── $rsect "
            set -l fill (math $listwidth - (string length -- "$lead") - 2)
            if test $fill -gt 0
                set -l rule (string repeat -n $fill ─)
                printf '\e[1;38;5;%sm%s%s╮\e[0m \n' $c "$lead" "$rule"
            else
                # Too narrow for the rule: the word alone, cut or padded to the width.
                set -l cut (__tcz_popup_truncate "$lead" $listwidth)
                set -l pad (string repeat -n (math $listwidth - (string length --visible -- "$cut")) ' ')
                printf '\e[1;38;5;%sm%s\e[0m%s\n' $c "$cut" "$pad"
            end
            set n (math $n + 1); set first $n
        end
        if test -n "$rbox"; and test "$rbox" != "$box"
            # The box rule runs from the rail's gap to the ╮ two columns in, the name centered in it.
            set -l c 208; set -l word " $rbox "
            if contains -- "$rbox" $__tcz_landing_fold_categories
                set c 245; set word ''
            end
            set -l span (math "max(0, $listwidth - 4)")
            set word (__tcz_popup_truncate "$word" $span)
            set -l wl (string length --visible -- "$word")
            set -l lh (math "floor(($span - $wl) / 2)")
            set -l lrule (string repeat -n $lh ─)
            set -l rrule (string repeat -n (math $span - $wl - $lh) ─)
            printf '\e[38;5;208m│\e[0m \e[1;38;5;%sm%s%s%s╮\e[0m \n' $c "$lrule" "$word" "$rrule"
            set n (math $n + 1)
            test $first -gt 0; or set first $n
        end
        set sect $rsect; set box $rbox
        set -l s 0
        test $idx -eq $selidx; and set s 1
        __tcz_popup_list_row $listwidth $s "$current" "$row"
        set n (math $n + 1)
        test $first -gt 0; or set first $n
        set -a __tcz_pl_row "$row"; set -a __tcz_pl_line $n; set -a __tcz_pl_first $first
        set idx (math $idx + 1)
    end
end

function __tcz_strip_sgr --description 'strip ANSI SGR (colour) escapes from each argument'
    set -q argv[1]; or return 0
    string replace -ra '\x1b\[[0-9;]*m' '' -- $argv
end

function __tcz_popup_clip --argument-names w h --description '__tcz_popup_clip <w> <h> <lines...> -> the BOTTOM h lines (trailing blanks stripped, newest last), each truncated to w cols, top-padded with blanks to exactly h so the most recent line sits on the last row (bottom-anchored)'
    test -n "$w"; and test "$w" -gt 0 2>/dev/null; or set w 40
    test -n "$h"; and test "$h" -gt 0 2>/dev/null; or set h 20
    set -l lines $argv[3..]
    # drop trailing blank (whitespace-only, ignoring colour) lines so the last kept line is real
    set -l bare (__tcz_strip_sgr $lines | string trim)
    while set -q bare[1]; and test -z "$bare[-1]"
        set -e bare[-1]; set -e lines[-1]
    end
    # keep only the most recent h lines (the tail — what's happening now)
    set -l n (count $lines)
    test $n -gt $h; and set lines $lines[(math $n - $h + 1)..-1]
    # bottom-anchor: blank rows on top so the newest line lands on the last row
    test $n -lt $h; and string repeat -N -n (math $h - $n) \n
    test $n -gt 0; and printf '%s\e[0m\n' (__tcz_popup_shorten $w $lines)
end

function __tcz_popup_preview --argument-names session w h --description '__tcz_popup_preview <session> <w> <h> [<its capture'"'"'s lines>]: colored capture-pane (-e) of session active pane, clipped to w×h'
    test -n "$session"; or return 0
    # capture-pane needs the same exact-session form as list-panes: a bare or
    # "=name" (no colon) target can resolve against another session's WINDOW
    # of the same name, so "=name:" pins it to the session part, exactly.
    set -l cap $argv[4..]
    set -q cap[1]; or set cap (tmux capture-pane -e -p -t (__tcz_session_target "$session") 2>/dev/null)
    __tcz_popup_clip $w $h $cap
end

function __tcz_legend_row --argument-names pitch --description 'pure: one aligned key-legend row — argv[2..] = <key> <label> pairs; each cell = key (key color) + space + label (muted) padded to <pitch> visible cols; leading space. The shared key-legend convention for every tmux-lives popup.'
    set -l KEY (__tcz_theme key)
    set -l MUT (__tcz_theme muted)
    set -l RST (__tcz_theme reset)
    set -l out ' '
    set -l rest $argv[2..]
    while test (count $rest) -ge 2
        set -l cell "$rest[1] $rest[2]"
        set -l pad (math "$pitch - "(string length --visible -- "$cell"))
        test $pad -lt 0; and set pad 0
        set -l padstr (string repeat -n $pad ' ')
        set out "$out$KEY$rest[1]$RST $MUT$rest[2]$RST$padstr"
        set -e rest[1..2]
    end
    printf '%s' "$out"
end

function __tcz_popup_readbyte --argument-names wait --description 'read the next input byte, as hex, into __tcz_rk_byte; empty (status 1) when none comes. <wait>: in tenths of a second, for the landing app; without it the tty settings decide.'
    # Why dd: fish's own read on the tty runs its line editor, which swallows the arrows' escape sequences. And dd heads
    # a pipeline because a (dd …) in a function that is a pipe's RHS does not inherit the piped stdin (fish quirk).
    if set -q __tcz_rk_left
        # The landing app (__tcz_rk_left is set) reads all that is waiting and keeps there what it has not used.
        if not set -q __tcz_rk_left[1]
            test -n "$wait"; and stty min 0 time $wait 2>/dev/null
            dd bs=1024 count=1 2>/dev/null | od -An -v -tx1 | read -gaz __tcz_rk_left
        end
        set -g __tcz_rk_byte "$__tcz_rk_left[1]"
        set -e __tcz_rk_left[1]
    else
        dd bs=1 count=1 2>/dev/null | od -An -tx1 | string trim | read -g __tcz_rk_byte
    end
    test -n "$__tcz_rk_byte"
end

function __tcz_popup_readkey --argument-names mode wait --description 'read one keystroke -> up|down|pgup|pgdn|left|right|v|w|V|s|S|e|E|d|D|o|O|p|P|m|M|a|r|b|t|z|c|n|tab|space|launch|enter|cancel|kill|timeout|other; with mode=timeout an empty read returns timeout instead of cancel; with mode=text so does it, and a printable character is +<itself>, Backspace back. <wait>: see __tcz_popup_readbyte.'
    # left/right (h/l + CSI C/D) and v/w are only consumed by the cap-picker's
    # direction-flip / vividness / wheel controls; the landing loop's switch has no
    # matching case for any of them so it silently ignores them there (same as
    # any other token its cases don't list).
    __tcz_popup_readbyte $wait
    set -l b $__tcz_rk_byte
    if test -z "$b"
        contains -- "$mode" timeout text; and echo timeout; or echo cancel
        return
    end
    if test "$mode" = text
        # A search being typed: the characters themselves, not the keys they are elsewhere.
        switch "$b"
            case 7f 08; echo back; return
            case '2*' '3*' '4*' '5*' '6*' '7*'; printf '+%b\n' "\x$b"; return
        end
    end
    switch "$b"
        case 6a; echo down; return                  # j
        case 6b; echo up; return                    # k
        case 68; echo left; return                  # h
        case 6c; echo right; return                 # l
        case 76; echo v; return                      # v (cap-picker: cycle vividness)
        case 77; echo w; return                      # w (cap-picker: toggle wheel)
        case 73; echo s; return                      # s (theme-picker: chroma shape)
        case 65; echo e; return                      # e (theme-picker: hue ease)
        case 62; echo b; return                      # b (theme-picker: set seed)
        case 74; echo t; return                      # t (theme-picker: typed hex, from edit mode)
        case 64; echo d; return                      # d (theme-picker: cycle contrast)
        case 61; echo a; return                      # a (theme-picker: apply preview)
        case 6f; echo o; return                      # o (theme-picker: rotate placement)
        case 72; echo r; return                      # r (theme-picker: reset knobs)
        case 7a; echo z; return                      # z (theme-picker: shake)
        case 63; echo c; return                      # c (theme-picker: retired — unused, harmless no-op)
        case 6e; echo n; return                      # n (landing: a new shell; no case in the other pickers)
        case 09; echo tab; return                    # TAB (theme-picker: switch lists)
        case 20; echo space; return                  # Space (landing: search)
        case 60; echo launch; return                 # backtick (landing: the app named with setup launch)
        case 71; echo cancel; return                # q
        case 78; echo kill; return                  # x
        case 0d 0a; echo enter; return              # CR / LF
        case 56; echo V; return                      # V (theme-picker: vividness backward)
        case 53; echo S; return                      # S (theme-picker: shape toggle)
        case 45; echo E; return                      # E (theme-picker: ease toggle)
        case 44; echo D; return                      # D (theme-picker: contrast backward)
        case 4f; echo O; return                      # O (theme-picker: rotate backward)
        case 70; echo p; return                      # p (theme-picker: cycle seed placement)
        case 50; echo P; return                      # P (theme-picker: cycle placement backward)
        case 6d; echo m; return                      # m (theme-picker: toggle mode)
        case 4d; echo M; return                      # M (theme-picker: toggle mode, same as m)
    end
    if test "$b" = 1b                                # ESC
        # bare ESC vs CSI (\e[…) / SS3 (\eO…) arrow: the follow-read waits 0.1 s at most. The landing app's reader
        # sets the tty itself, and only when the rest of the sequence is not here yet.
        set -q __tcz_rk_left; or stty min 0 time 1 2>/dev/null
        __tcz_popup_readbyte 1
        set -l b2 $__tcz_rk_byte
        set -l b3 ''
        if test "$b2" = 5b; or test "$b2" = 4f       # [ or O
            __tcz_popup_readbyte 1
            set b3 $__tcz_rk_byte
            # A longer sequence (5~ PgUp, 3~ Delete, 1;5D Ctrl-Left) runs through bytes 20-3f to a final one:
            # read it all HERE, while the tty is still non-blocking, or its tail is the next key. Restoring
            # stty first and then reading would block forever when a byte is absent.
            set -l bn $b3
            while string match -qr '^[23]' -- "$bn"
                __tcz_popup_readbyte 1
                set bn $__tcz_rk_byte
            end
        end
        set -q __tcz_rk_left; or stty min 1 time 0 2>/dev/null
        if test "$b2" = 5b; or test "$b2" = 4f
            switch "$b3"
                case 41; echo up; return             # A (up)
                case 42; echo down; return           # B (down)
                case 43; echo right; return          # C (right)
                case 44; echo left; return           # D (left)
                case 35; echo pgup; return           # 5~ (page up)
                case 36; echo pgdn; return           # 6~ (page down)
            end
            echo other; return
        end
        test "$mode $b2" = 'text 7f'; and echo back; and return     # Option-Backspace
        echo cancel; return                          # bare ESC
    end
    echo other
end

function __tcz_popup_emit --description 'Paint a popup frame differentially: emit only the rows whose text differs from the previously painted frame, each cursor-addressed, so a one-row cursor move ships ~851 bytes instead of the whole ~12.7KB frame (851 is the real wire byte count — the design docs 747 figure was a character count, which undercounts the multi-byte UTF-8 box-drawing/block glyphs the rows actually carry). That is the difference between smooth and unusable over a remote SSH link — construction is only ~30ms, so on the iPad emission WAS the per-keypress cost (docs/superpowers/specs/2026-08-21-picker-partial-repaint-design.md). Falls back to the historical whole-frame paint when __tcz_pe_force is set, or when the incoming row count differs from the previous frame: frames of different heights cannot be meaningfully diffed, and a resized popup is the likeliest way for our model of the screen to stop matching reality. Owns __tcz_pe_prev (rows last painted), __tcz_pe_force, and __tcz_pe_partial (set when the last paint was partial, so the caller can schedule a full self-heal once input settles).'
    set -l n (count $argv)
    test $n -eq 0; and return
    if test "$__tcz_pe_force" = 1; or test (count $__tcz_pe_prev) -ne $n
        # The historical whole-frame emission, unchanged. Newlines BETWEEN rows
        # only: a trailing newline after the last row scrolls the top border off.
        printf '\e[?2026h\e[H'
        test $n -gt 1; and printf '%s\e[K\n' $argv[1..-2]
        printf '%s\e[K' $argv[-1]
        printf '\e[J\e[?2026l'
        set -g __tcz_pe_prev $argv
        set -g __tcz_pe_force 0
        set -g __tcz_pe_partial 0
        return
    end
    # Collect dirty indices first, THEN emit. Two passes over 52 strings is
    # free, and it means the sync wrapper is never written for a frame with
    # nothing in it.
    set -l dirty; set -l prev $__tcz_pe_prev
    for row in $argv
        test "$row" = "$prev[1]"; or set -a dirty (math $n - (count $prev) + 1)
        set -e prev[1]
    end
    set -g __tcz_pe_prev $argv
    test (count $dirty) -eq 0; and return
    printf '\e[?2026h'
    for i in $dirty
        # Row content goes through %s as an ARGUMENT, never into the format
        # string: rows carry arbitrary text and a literal % would otherwise be
        # interpreted as a conversion.
        printf '\e[%d;1H%s\e[K' $i "$argv[$i]"
    end
    printf '\e[?2026l'
    set -g __tcz_pe_partial 1
end

function __tcz_popup_list_memo --argument-names listw current --description '__tcz_popup_list_memo <listw> <current> -- <model lines...>: the pointer-free list and where each row sits (__tcz_pf_left, __tcz_pf_rrow, __tcz_pf_rline, __tcz_pf_rfirst), rebuilt only when an input changes'
    set -e argv[1..3]                  # argv[3] is the literal '--' separator
    set -l key (string join \n -- $listw "$current" $argv | string collect)
    set -q __tcz_pf_lkey; and test "$key" = "$__tcz_pf_lkey"; and return 0
    # The list with no row selected; __tcz_popup_list_lines records where each drawn row landed.
    set -g __tcz_pf_left (printf '%s\n' $argv | __tcz_popup_list_lines $listw -1 "$current")
    set -g __tcz_pf_rrow $__tcz_pl_row
    set -g __tcz_pf_rline $__tcz_pl_line
    set -g __tcz_pf_rfirst $__tcz_pl_first
    set -g __tcz_pf_lkey "$key"
end

function __tcz_popup_frame --description '__tcz_popup_frame <sel> <listw> <prevw> <rows> <current> <color> -- <model lines...>: <rows> lines, each ending in erase-to-EOL, the divider in 256-color <color>. An overflowing list scrolls only to keep the selection in view (its top line: __tcz_pd_top). A search (__tcz_lp_find, __tcz_lp_hits) is marked in its rows. __tcz_pf_keep = 1: the last preview column again, if its size still matches.'
    set -l sel $argv[1]; set -l listw $argv[2]; set -l prevw $argv[3]; set -l rows $argv[4]; set -l current $argv[5]
    set -l color $argv[6]
    set -e argv[1..7]                  # argv[7] is the literal '--' separator
    set -l model $argv
    set -l TAB (printf '\t')
    set -l DIV (printf '\e[38;5;%sm%s\e[0m' $color $__tcz_landing_frame_glyphs[3])
    set -l EL (printf '\e[K')
    # The list is built once per model (__tcz_popup_list_memo); a move redraws only the selected row, a search also
    # its matches in the window.
    __tcz_popup_list_memo $listw "$current" -- $model
    set -l left $__tcz_pf_left
    set -l si (math $sel + 1)
    if set -q __tcz_pf_rline[$si]
        set left[$__tcz_pf_rline[$si]] (__tcz_popup_list_row $listw 1 "$current" "$__tcz_pf_rrow[$si]" "$__tcz_lp_find")
    end
    # Window: the pointer moves first; the list scrolls only when the
    # selected row (with its section or box rule, when it opens one) would leave the window.
    set -l top 0
    if test (count $left) -gt $rows
        # A sel past the end walks to the last row, as a range would.
        set -l k (math "min($si, "(count $__tcz_pf_rline)")")
        set -l line $__tcz_pf_rline[$k]; set -l first $__tcz_pf_rfirst[$k]
        set -q __tcz_pd_top; and set top $__tcz_pd_top
        test $first -le $top; and set top (math $first - 1)
        test $line -gt (math $top + $rows); and set top (math $line - $rows)
        set -l maxtop (math (count $left) - $rows)
        test $top -gt $maxtop; and set top $maxtop
        test $top -lt 0; and set top 0
    end
    set -g __tcz_pd_top $top
    for i in $__tcz_lp_hits
        set -l line $__tcz_pf_rline[$i]
        test $i -ne $si; and test $line -gt $top; and test $line -le (math $top + $rows); or continue
        set left[$line] (__tcz_popup_list_row $listw 0 "$current" "$__tcz_pf_rrow[$i]" "$__tcz_lp_find")
    end
    set -l right
    if test $prevw -gt 0
        if test "$__tcz_pf_keep" = 1; and test "$__tcz_pf_rdims" = "$prevw $rows"
            set right $__tcz_pf_right
        else
            set -l selrow $model[(math $sel + 1)]
            set -l f (string split -m 2 $TAB -- $selrow)
            if contains -- "$f[2]" $__tcz_landing_idle_categories
                set right (__tcz_landing_info "$selrow" $prevw $rows)
            else
                # __tcz_pf_cap: the paint took this pane's capture already, to see whether it changed.
                set right (__tcz_popup_preview "$f[1]" $prevw $rows $__tcz_pf_cap)
            end
            set -g __tcz_pf_right $right
            set -g __tcz_pf_rdims "$prevw $rows"
        end
    end
    test $rows -gt 0; or return 0
    # The list's window, filled up with blank lines, then each line joined to the preview's.
    set left $left[(math $top + 1)..(math $top + $rows)]
    set -l blank (math $rows - (count $left))
    test $blank -gt 0; and set -a left (string repeat -N -n $blank -- (string repeat -n $listw ' ')\n)
    if test $prevw -eq 0
        printf "%s$EL\n" $left
        return 0
    end
    for lseg in $left
        printf '%s%s%s%s\n' "$lseg" $DIV "$right[1]" $EL
        set -e right[1]
    end
end

function __tcz_modal_legend --argument-names has_scratch modalkey scratchkey resizekey switcherkey --description 'pure: the command-launcher legend box (design B: categorized commands + keybind table). Keys passed in so it reflects the effective binds.'
    set -l O (printf '\e[38;5;208m'); set -l OD (printf '\e[38;5;130m')  # orange, dim-orange border
    set -l YO (printf '\e[38;5;179m')             # muted yellow-orange (the picker's accent)
    set -l CY (printf '\e[36m'); set -l GR (printf '\e[32m')
    set -l T (printf '\e[0m')
    set -l KG (printf '\e[38;5;245m')             # keys-footer label: soft grey (was muddy dim)
    set -l IW 30                                  # inner width (between the borders)
    # one bordered line: colored content + its visible twin, padded to IW so
    # EVERY line is the same width and the borders line up. Pad via a QUOTED
    # var — an inline (string repeat -n 0 …) yields ZERO args and shifts
    # printf's fields, collapsing the full-width rules to "││".
    function __tcz_ml_ln --no-scope-shadowing --argument-names colored vis w od t
        set -l pad (math "$w - "(string length -- "$vis")); test $pad -lt 0; and set pad 0
        set -l padstr (string repeat -n $pad ' ')
        printf '%s│%s%s│%s\n' $od "$colored$t$padstr" $od $t
    end
    set -l lines
    # top border with title
    set -a lines $OD"╭─ "$O"tmux-lives"$OD" "(string repeat -n (math "$IW - 13") ─)"╮"$T
    for spec in "session:$YO" "scratch:$CY" "config:$GR" "keys:$KG"
        set -l lab (string split -f1 : $spec); set -l col (string split -f2 : $spec)
        set -l rv " $lab "(string repeat -n (math "$IW - 3 - "(string length -- $lab)) ─)" "
        set -a lines (__tcz_ml_ln "$col$rv" "$rv" $IW $OD $T)
        switch $lab
            case session
                set -a lines (__tcz_ml_ln "   $O"p"$T picker    $O"n"$T new" "   p picker    n new" $IW $OD $T)
                set -a lines (__tcz_ml_ln "   $O"c"$T clear     $O"g"$T categorize" "   c clear     g categorize" $IW $OD $T)
            case scratch
                set -a lines (__tcz_ml_ln "   $O"t"$T toggle    $O"r"$T resize…" "   t toggle    r resize…" $IW $OD $T)
            case config
                set -a lines (__tcz_ml_ln "   $O"b"$T bar color" "   b bar color" $IW $OD $T)
                set -a lines (__tcz_ml_ln "   $O""k theme""$T" "   k theme" $IW $OD $T)
            case keys
                set -a lines (__tcz_ml_ln "   $O$modalkey$KG menu     $O$resizekey$KG resize" "   $modalkey menu     $resizekey resize" $IW $OD $T)
                set -a lines (__tcz_ml_ln "   $O$scratchkey$KG scratch  $O$switcherkey$KG picker" "   $scratchkey scratch  $switcherkey picker" $IW $OD $T)
                set -a lines (__tcz_ml_ln "   $O"esc"$KG close" "   esc close" $IW $OD $T)
        end
    end
    set -a lines $OD"╰"(string repeat -n $IW ─)"╯"$T
    functions -e __tcz_ml_ln
    printf '%s\n' $lines
end

function __tcz_modal_action --argument-names key --description 'pure: launcher keyname -> action token (single-shot; resize-mode gating is in __tcz_resize_enter)'
    switch "$key"
        case p; echo picker
        case n; echo new
        case c; echo clear
        case g; echo categorize
        case t; echo scratch
        case r; echo resize
        case b; echo color
        case k; echo theme
        case esc q; echo close
        case '*'; echo noop
    end
end

function __tcz_modal_readkey --description 'read one keystroke -> keyname (launcher letters; enter/esc parsed)'
    set -l b ''
    dd bs=1 count=1 2>/dev/null | od -An -tx1 | string trim | read b
    test -z "$b"; and begin; echo close; return; end          # EOF
    switch "$b"
        case 0d 0a; echo enter; return
        case 70; echo p; return
        case 6e; echo n; return
        case 63; echo c; return
        case 67; echo g; return
        case 74; echo t; return
        case 72; echo r; return
        case 62; echo b; return
        case 6b; echo k; return
        case 71; echo q; return
        case 1b; echo esc; return
    end
    echo other
end

function __tcz_modal_run --argument-names action client --description 'perform one launcher action (single-shot; the popup exits right after)'
    switch "$action"
        case picker
            # Defer: run AFTER this popup closes, so the picker popup is not nested.
            tmux run-shell -b "fish --no-config $__tcz_self open-switcher '$client'" 2>/dev/null
        case theme
            # Defer: run AFTER this popup closes; open the theme picker in its OWN popup
            # (the theme-picker verb runs INSIDE a popup, unlike open-switcher which
            # opens one itself — so we must wrap it here).
            tmux run-shell -b "tmux display-popup -B -E -w 52 -h 85% -- fish --no-config $__tcz_self theme-picker '$client'" 2>/dev/null
        case new
            fish -c 'tmux-lives new' 2>/dev/null
        case clear
            fish -c 'tmux-lives clear' 2>/dev/null
            tmux display-message 'tmux-lives: cleared idle sessions' 2>/dev/null
        case categorize
            __tcz_categorize >/dev/null 2>&1
            tmux display-message 'tmux-lives: categorized' 2>/dev/null
        case scratch
            __tcz_scratch "$client"
        case resize
            __tcz_resize_enter "$client"
        case color
            # cooked-read prompt handled by the loop-free __tcz_modal (needs the tty); no-op here
        case close noop
            # nothing
    end
end

function __tcz_modal --argument-names client modalkey scratchkey resizekey switcherkey --description 'single-shot command launcher (runs inside display-popup): draw legend, read ONE key, act, exit'
    if test -z "$client"; or string match -q '*#{*' -- "$client"
        set client (tmux display-message -p '#{client_name}' 2>/dev/null)
    end
    test -n "$modalkey"; or set modalkey M-m
    test -n "$scratchkey"; or set scratchkey M-t
    test -n "$resizekey"; or set resizekey M-r
    test -n "$switcherkey"; or set switcherkey M-s
    set -l sp (__tcz_scratch_pane)
    set -l has 0; test -n "$sp[1]"; and set has 1
    set -l saved (stty -g)
    stty -icanon -echo min 1 time 0
    printf '\e[?25l\e[2J\e[H'
    __tcz_modal_legend $has $modalkey $scratchkey $resizekey $switcherkey
    set -l action (__tcz_modal_action (__tcz_modal_readkey))
    if test "$action" = color
        stty "$saved" 2>/dev/null
        printf '\e[2J\e[H bar color (empty=skip): '
        set -l val ''
        read -l val
        test -n "$val"; and fish -c 'tmux-lives setup color $argv[1]' "$val" 2>/dev/null
    else
        __tcz_modal_run $action "$client"
    end
    stty $saved 2>/dev/null
    printf '\e[?25h\e[2J\e[H'
    return 0
end

function __tcz_open_switcher --argument-names client --description 'open the switcher: the landing app in switch mode, full screen in a borderless popup (display-menu fallback if display-popup is unsupported)'
    if tmux list-commands 2>/dev/null | grep -q display-popup
        # Build argv as a list so --take stays a SEPARATE token (concatenating it onto
        # "$client" would deliver one bogus "client --take" arg to the popup process).
        set -l cmd fish --no-config $__tcz_self landing switch "$client"
        contains -- --take $argv; and set -a cmd --take
        tmux display-popup -B -E -w 100% -h 100% -- $cmd
    else
        __tcz_menu
    end
end

# --- theme picker (v3): pure builders. The interactive loop is __tcz_theme_picker. ---
function __tcz_thp_cacheclear --description 'erase every memoized picker builder result. The ONE invalidation point: called from __tcz_thp_reload, which is the only thing that may rewrite the palette arrays. Rows are keyed by INDEX, so a list whose indices shift (expand/collapse) MUST come through here or cached rows go stale against the wrong scheme. -e/--entire is load-bearing: a bare -r returns the matched substring, not the variable name, and would erase nothing.'
    for v in (set --names | string match -er '^__tcz_(?:cc|rc|sc)_')
        set -e $v
    end
end
function __tcz_thp_fg --argument-names hex --description 'hex -> truecolor foreground SGR; empty output for non-hex'
    set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- "$hex")
    test (count $m) -eq 3; and printf '\e[38;2;%d;%d;%dm' (math "0x$m[1]") (math "0x$m[2]") (math "0x$m[3]")
end
function __tcz_thp_bg --argument-names hex --description 'hex -> truecolor background SGR; empty output for non-hex'
    set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- "$hex")
    test (count $m) -eq 3; and printf '\e[48;2;%d;%d;%dm' (math "0x$m[1]") (math "0x$m[2]") (math "0x$m[3]")
end

# DEPENDS ON ENGINE FUNCTIONS (__tmux_lives_hex_to_rgb01, __tmux_lives_rgb_to_oklch),
# which live in conf.d/tmux-lives-install.fish and are only sourced by the picker
# itself (functions/tmux-categorize.fish:2446, inside __tcz_theme_picker). These two
# stay top-level like every other __tcz_thp_* helper -- that is what makes them
# testable -- but do not call them from anywhere the engine file is not already
# sourced: fish aborts the whole calling statement silently rather than erroring.
function __tcz_thp_sortkey --argument-names seedhue hexes --description 'pure: a fixed-width lexicographically-sortable key for one palette, built from the `tabs` role ALONE (the widest block on the swatch strip and the one that covers most of a real ShellFish screen). Three fields: GROUP (0 coloured, 1 near-grey below chroma 0.05, 2 unusable/non-hex), then a 30-degree HUE BUCKET measured clockwise from the seed hue and CENTRED on it (bucket 0 is -15..+15 degrees, so the seed own family never splits across the ends of the list), then LIGHTNESS DESCENDING so each family reads light -> dark. For the near-grey group the bucket is forced to a CONSTANT (0): a greys hue is not visible on screen (fix round 1, 2026-09-15 — an earlier version of this docstring said computing it from the hue anyway "is fine"; it is not, since it re-introduces hue as a silent tie-breaker ahead of lightness for the one group where hue is meaningless), so lightness is the near-grey groups only discriminator, same as it is inside every coloured hue bucket. The previous (pre-Option-A) key walked all seven roles and compared hue at 0.001 degrees, so its lightness field never broke a tie and families rendered as a jumble; it also cost 349ms per list rebuild against 61ms for this one (42-scheme catalog, measured 2026-09-14).'
    set -l pal (string split ' ' -- "$hexes")
    set -l h ''
    test (count $pal) -ge 3; and set h "$pal[3]"
    if not string match -qr '^#[0-9a-fA-F]{6}$' -- "$h"
        # Unusable: sort last. Shape-check BEFORE converting — __tmux_lives_hex_to_rgb01
        # has no check of its own and fish's math diagnostics go straight to stderr,
        # which lands in the middle of the popup frame this helper draws inside.
        printf '2%02d%08.3f\n' 99 999.999
        return
    end
    set -l rgb (__tmux_lives_hex_to_rgb01 "$h")
    set -l o (__tmux_lives_rgb_to_oklch $rgb[1] $rgb[2] $rgb[3])
    set -l group 0
    # Brief said `test (math "$o[2] < 0.05") -eq 1`, but fish 4.7.1's math has
    # no comparison operators at all (verified: it errors "Logical operations
    # are not supported, use `test` instead" and prints to stderr — exactly
    # the corruption hazard the comment above is warning about, on every
    # single call). The file's own established convention (e.g.
    # __tmux_lives_clip01, __tmux_lives_rgb_to_oklch's `if test $H -lt 0`) is
    # to compare floats with `test` directly — fish's test builtin handles
    # decimals natively. Followed that instead.
    test $o[2] -lt 0.05; and set group 1
    set -l bucket 0
    # Only a coloured tabs contributes a real hue bucket. A near-grey's hue
    # is not visible on screen, so bucketing it would make hue a silent
    # tie-breaker ahead of lightness for exactly the group where hue is
    # meaningless (fix round 1) -- forcing the constant here, rather than
    # computing then discarding it, is also why $d no longer needs computing
    # at all when $group is 1.
    if test $group -eq 0
        set -l d (math "($o[3] - $seedhue + 360) % 360")
        set bucket (math "floor((($d + 15) % 360) / 30)")
    end
    printf '%d%02d%08.3f\n' $group $bucket (math "(1 - $o[1]) * 1000")
end
function __tcz_thp_order --description 'pure: 1-based palette indices in colour order. argv[1] is the seed hex; argv[2..] are space-joined 7-hex palettes. Ties break on the original index so the total order is STABLE — the row caches are keyed by position, and a wobbling order would silently mis-key them.'
    set -l seedhex $argv[1]
    set -l shue 0
    if string match -qr '^#[0-9a-fA-F]{6}$' -- "$seedhex"
        set -l srgb (__tmux_lives_hex_to_rgb01 "$seedhex")
        set shue (__tmux_lives_rgb_to_oklch $srgb[1] $srgb[2] $srgb[3])[3]
    end
    set -l lines
    set -l i 0
    for p in $argv[2..]
        set i (math $i + 1)
        set -a lines (printf '%s|%05d' (__tcz_thp_sortkey $shue "$p") $i)
    end
    printf '%s\n' $lines | sort | string replace -r '^.*\|0*' ''
end

function __tcz_thp_cells_uncached --argument-names hexes --description 'pure: the scheme swatch strip, 16 visible cols. Input is the engine palette order (bar sep tabs active windows cap text); OUTPUT is ordered by measured on-screen area — tabs(5) bar(4) cap(2), a blank tier column, then the trim roles windows(1) sep(1) text(1), then active(1) as a fourth trim cell (picker-legibility-autoapply Task 6: window-status-current-format now reads @tmux_lives_active_fg, so it finally paints somewhere and earns a cell). tabs leads because it covers ~1.8x the area of bar on a real ShellFish client. Each cell is ▇ (U+2587, lower seven-eighths) in the role colour rather than a filled cell, so one eighth stays clear at the TOP and vertically adjacent strips stop merging. Non-hex roles degrade to blanks of the same width so the strip stays aligned. Memoized by __tcz_thp_cells below — this is the ~17-command-substitution pure engine, 96% of an uncached scheme row.'
    set -l pal (string split ' ' -- "$hexes")
    set -l RST (printf '\e[0m')
    set -l cells ''
    # idx into the palette, then how many columns that role gets. idx 0 = the
    # tier gap: big areas to its left, trim to its right. Widths sum to 16.
    # HAZARD (carried forward from Task 1's review): $cells accumulates via
    # "$cells"(string repeat -n $wid …) — if $wid were ever 0, fish's
    # zero-output command substitution does not just skip that column, it
    # COLLAPSES THE WHOLE ACCUMULATED LIST to zero elements (verified: `set
    # cells "ABC"(string repeat -n 0 ' ')` yields an empty list, not "ABC"),
    # destroying every column built so far. Every width in this list,
    # including active's below, must stay >= 1.
    for pair in 3:5 1:4 6:2 0:1 5:1 2:1 7:1 4:1
        set -l f (string split ':' -- $pair)
        set -l idx $f[1]
        set -l wid $f[2]
        if test $idx -eq 0
            set cells "$cells"(string repeat -n $wid ' ')
            continue
        end
        set -l fg ''
        test (count $pal) -ge $idx; and set fg (__tcz_thp_fg "$pal[$idx]")
        if test -n "$fg"
            set cells "$cells$fg"(string repeat -n $wid ▇)"$RST"
        else
            set cells "$cells"(string repeat -n $wid ' ')
        end
    end
    printf '%s\n' "$cells"
end
function __tcz_thp_cells --argument-names hexes cachekey --description 'memoizing front for __tcz_thp_cells_uncached. <cachekey> should be the SAME identity __tcz_thp_row already keys its own cache on (the scheme index) — a schemes hexes cannot change without a reload, and every reload goes through __tcz_thp_cacheclear, so the row cachekey already uniquely identifies the palette this call renders; __tcz_thp_row_uncached passes its own <cachekey> straight through rather than deriving a second one. This is the saving Task 3 exists for: after Task 1, a cursor move leaves exactly two ROWS row-cache-dirty (the old and new selected index), but those two indices hexes are unchanged, so their cells lookup here hits a slot __tcz_thp_cells already populated the first time that index was drawn — the 5.4ms/row swatch-strip cost (96% of an uncached row) is paid once per index per reload generation, not once per cursor move. Without <cachekey>, uncached and byte-identical. if-block on BOTH miss and hit (review M-1 pattern, see __tcz_thp_band): a keyed call whose result is a genuinely empty list must re-emit zero bytes, not one via `printf %s\n` given no arguments -- __tcz_thp_cells_uncached never actually produces empty output in practice (even an all-non-hex <hexes> still emits 16 blank columns) but the shape is shared with the other five memoizing fronts, where it IS reachable, and "one shape, not one-and-a-half" is the point made throughout this file.'
    if test -z "$cachekey"
        __tcz_thp_cells_uncached "$hexes"
        return
    end
    set -l k "__tcz_cc_$cachekey"
    if set -q $k
        set -l cached $$k
        test (count $cached) -gt 0; and printf '%s\n' $cached
        return
    end
    set -g $k (__tcz_thp_cells_uncached "$hexes")
    set -l fresh $$k
    test (count $fresh) -gt 0; and printf '%s\n' $fresh
end

function __tcz_thp_band_uncached --argument-names hex --description 'pure: a 16-col band in one colour, drawn with the same ▇ top gap as __tcz_thp_cells so the second list lines up with the scheme list. Non-hex -> 16 blanks.'
    set -l fg (__tcz_thp_fg "$hex")
    if test -z "$fg"
        set -l blank (string repeat -n 16 ' ')
        printf '%s\n' "$blank"
        return
    end
    printf '%s\n' "$fg"(string repeat -n 16 ▇)(printf '\e[0m')
end
function __tcz_thp_band --argument-names hex cachekey --description 'memoizing front for __tcz_thp_band_uncached. Both production call sites pass $legacy, which __tcz_thp_init sets exactly once at picker open and nothing thereafter mutates, so a CONSTANT cachekey ("band") is correct at the CALL SITE (same reasoning as chiptitle/host: fixed at picker-open, unlike __tcz_thp_tabstrips OWN colour inputs, which this same commit corrected AWAY from a constant key — see its docstring, not this one, for that case). review M-3: the call-site key alone does not encode $hex, so a hypothetical future caller passing a DIFFERENT hex under the same "band" key would silently get a stale cache hit; self-guarded here by folding $hex into the actual cache-slot name, its leading # stripped (fish rejects # in a variable name — confirmed: `set -g x_#hex 1` errors "invalid variable name") via one `string sub`, negligible at bands ~2 calls/redraw (unlike the row/leg hot path the "plain interpolation only" rule in Task 2s brief was written to protect). Without <cachekey>, uncached and byte-identical. if-block on BOTH the miss and hit paths (review M-1): a keyed call whose cached value is a genuinely EMPTY list (the uncached builder produced zero bytes) must re-emit zero bytes, not a stray blank line from `printf %s\n` given no arguments (review I-2) — __tcz_thp_band_uncached never does this in practice (always >=16 chars) but the shape is shared with __tcz_thp_tabstrip/__tcz_thp_leg below, where it is reachable, and "one shape, not one-and-a-half" is the point.'
    if test -z "$cachekey"
        __tcz_thp_band_uncached "$hex"
        return
    end
    set -l hexkey (string sub -s 2 -- "$hex")
    set -l k "__tcz_sc_band_$cachekey"_"$hexkey"
    if set -q $k
        set -l cached $$k
        test (count $cached) -gt 0; and printf '%s\n' $cached
        return
    end
    set -g $k (__tcz_thp_band_uncached "$hex")
    set -l fresh $$k
    test (count $fresh) -gt 0; and printf '%s\n' $fresh
end

function __tcz_thp_row_uncached --argument-names hexes name selected current cachekey dim --description 'pure: one scheme row = marker(1) + the area-weighted swatch strip (16 visible cols, see __tcz_thp_cells) + space + name; <hexes> is the engine-order palette (bar sep tabs active windows cap text), space-joined; non-hex cells degrade to blank gaps; <current> = 1 renders the name in brand bold (the current entry), unless the row is also the cursor, where the selection styling wins. <cachekey> (Task 3) is NOT used to cache this functions own output — __tcz_thp_row above already owns that — it is forwarded verbatim to __tcz_thp_cells so the swatch strip can be memoized by the SAME scheme-index identity independently of whether this row itself was a cache hit or miss: a cursor move dirties this rows own __tcz_rc_ entry (selected changed) without changing <hexes>, so the cells lookup below still hits the __tcz_cc_ slot an earlier draw of this same index already populated.'
    set -l cells (__tcz_thp_cells "$hexes" "$cachekey")
    set -l marker ' '
    set -l namecol (__tcz_theme muted)
    if test "$selected" = 1
        set marker (__tcz_theme brand)'▌'(__tcz_theme reset)
        set namecol (__tcz_theme sel-fg)(printf '\e[1m')
    end
    # The current entry is marked by its NAME, in brand bold — the same language as
    # the second list's `current` label. The old ❯ prefix is gone: it sat on a row
    # that is never the cursor while wearing a glyph that means "cursor".
    if test "$current" = 1; and test "$selected" != 1
        set namecol (__tcz_theme brand)(printf '\e[1m')
    end
    # <dim> = 1 wraps the whole row in SGR 2 (faint): the seed has moved and
    # these strips were computed from the OLD seed, so they are stale until `a`
    # recomputes them. Faint costs nothing to render — no colour is recomputed,
    # the swatch glyphs simply lose intensity — and it is legible on every
    # terminal this runs on. SGR 22 (not 0) closes it, so the row's own colour
    # resets stay meaningful.
    set -l faint ''
    set -l unfaint ''
    if test "$dim" = 1
        set faint (printf '\e[2m')
        set unfaint (printf '\e[22m')
    end
    if test "$dim" = 1
        # __tcz_thp_cells separates its colour groups with SGR 0, and SGR 0
        # resets INTENSITY as well as colour — so a single leading \e[2m dies
        # at the first group boundary. Measured before this: 6 of 26 columns
        # dimmed on an unselected row, and on the CURSOR row (the one you are
        # actually looking at while dialling in a seed) only the marker. Re-arm
        # the attribute after every reset in the finished row rather than
        # threading it through the memoized cells builder.
        set -l body (printf '%s%s %s%s%s' "$marker" "$cells" "$namecol" "$name" (__tcz_theme reset))
        printf '%s%s%s' "$faint" (string replace -a (__tcz_theme reset) (__tcz_theme reset)"$faint" -- "$body") "$unfaint"
        return
    end
    printf '%s%s %s%s%s' "$marker" "$cells" "$namecol" "$name" (__tcz_theme reset)
end
function __tcz_thp_row --argument-names hexes name selected current cachekey dim --description 'memoizing front for __tcz_thp_row_uncached. With <cachekey> (the scheme index) the rendered row is cached in a global and reused; without it, nothing is cached and the call is byte-identical to the uncached builder. The key is built by plain interpolation only — deriving one from <hexes> would need string replace to strip # and spaces, at two command substitutions per lookup, which costs more than it saves (measured 0.06ms interpolated vs 5.6ms to rebuild). Task 3: <cachekey> is ALSO forwarded straight through to __tcz_thp_row_uncached, which forwards it again to __tcz_thp_cells — both branches below pass it (empty in the first, the real key in the second), so an uncached call stays fully uncached at the cells layer too, and a cached call lets a row-cache MISS still hit the cells cache when only <selected>/<current> changed.'
    test -z "$cachekey"; and __tcz_thp_row_uncached "$hexes" "$name" "$selected" "$current" "$cachekey" "$dim"; and return
    # <dim> MUST be part of the key. Without it the first draw of an index wins
    # the slot and every later draw at the other staleness returns it, so the
    # strips would never visibly dim (or never undim) while the whole suite
    # stayed green — the row cache is invalidated only by __tcz_thp_cacheclear,
    # which a mere seed change does not call.
    set -l k "__tcz_rc_$cachekey"_"$selected"_"$current"_"$dim"
    set -q $k; and printf '%s\n' $$k; and return
    set -g $k (__tcz_thp_row_uncached "$hexes" "$name" "$selected" "$current" "$cachekey" "$dim")
    printf '%s\n' $$k
end
function __tcz_thp_staterow_uncached --argument-names w cells name label selected live --description 'pure: one SECOND-LIST row, exactly <w> visible cols: marker(1) + <cells> (the area-weighted strip, 16 visible cols — see __tcz_thp_cells) + space(1) + <name> left-aligned + pad + <label> flush right + one trailing space. <cells> is pre-rendered (__tcz_thp_cells for a palette, __tcz_thp_band for a single colour) so both lists draw their 16 columns identically; the padding math measures <cells> directly rather than assuming a fixed width, so a future resize of the strip cannot silently desync this row again. <live> = 1 renders the label BOLD in `brand` — it means this really is what is on the bar right now, which is the readout that replaced the chevron; otherwise muted.'
    set -l marker ' '
    set -l namecol (__tcz_theme muted)
    if test "$selected" = 1
        set marker (__tcz_theme brand)'▌'(__tcz_theme reset)
        set namecol (__tcz_theme sel-fg)(printf '\e[1m')
    end
    set -l labcol (__tcz_theme muted)
    set -l labon ''
    if test "$live" = 1
        set labcol (__tcz_theme brand)
        set labon (printf '\e[1m')
    end
    # marker(1) + cells(measured) + space(1) + name + pad + label + trailing space(1).
    # cellslen is MEASURED, not a literal: the maxnlen/pad formulas below used
    # to bake in the OLD cells width as fixed constants, so widening
    # __tcz_thp_cells (this task's 14 -> 15) would have silently pushed every
    # staterow one column past <w> — __tcz_thp_ln (the caller's frame wrapper)
    # pads to w but never truncates. Deriving cellslen here instead means a
    # future strip-width change can't desync this row again.
    set -l cellslen (string length --visible -- "$cells")
    set -l llen (string length --visible -- "$label")
    # Truncate the NAME so the row is structurally incapable of overflowing
    # <w>: __tcz_thp_ln (the caller's frame wrapper) pads to w but never
    # truncates, and the old pad-floor-of-1 let a too-long name+label push the
    # printed row past w — which wraps in a fixed-height popup and silently
    # adds a physical row, exactly what the 26-row frame proof exists to catch
    # (and, being an element count rather than a display-column measurement,
    # cannot see). Unreachable with today's catalog (longest name is 11 cols)
    # but made impossible rather than merely unlikely.
    set -l maxnlen (math "$w - $cellslen - 4 - $llen")
    test $maxnlen -lt 0; and set maxnlen 0
    set -l nlen (string length --visible -- "$name")
    test $nlen -gt $maxnlen; and set name (string sub -l $maxnlen -- "$name"); and set nlen $maxnlen
    set -l pad (math "$w - $cellslen - 3 - $nlen - $llen")
    test $pad -lt 1; and set pad 1
    # Capture the repeat into a var and interpolate it QUOTED: a zero-output command
    # substitution used as a bare argument VANISHES from the arg list and shifts every
    # later printf field. The -lt 1 floor also catches math's "-0" STRING.
    set -l padstr (string repeat -n $pad ' ')
    printf '%s%s %s%s%s%s%s%s%s \n' \
        "$marker" "$cells" \
        "$namecol" "$name" (__tcz_theme reset) \
        "$padstr" \
        "$labon$labcol" "$label" (__tcz_theme reset)
end
function __tcz_thp_staterow --argument-names w cells name label selected live cachekey --description 'memoizing front for __tcz_thp_staterow_uncached. <cachekey> is an OPAQUE caller-built string, not just "<selected>_<live>" verbatim — the two production call sites (currow/offrow) both draw <selected>=0 <live>=0 at once (e.g. browsing the scheme list with no preview active), and a bare "<selected>_<live>" key would let one clobber the others cache slot despite different <cells>/<name>/<label>; callers prefix a row-identity token (e.g. "cur_"/"off_") to keep the two rows in separate slots (review I-1, proven live by a call-site mutation test: reverting to the bare key makes the off row disappear and the current row render twice in ONE frame). Without <cachekey>, uncached and byte-identical. if-block on BOTH miss and hit (review M-1): a hit whose cached value is a genuinely empty list must re-emit zero bytes, not one via `printf %s\n` given no arguments — see __tcz_thp_band for the full reasoning and __tcz_thp_tabstrip for where this is actually reachable.'
    if test -z "$cachekey"
        __tcz_thp_staterow_uncached "$w" "$cells" "$name" "$label" "$selected" "$live"
        return
    end
    set -l k "__tcz_sc_staterow_$cachekey"
    if set -q $k
        set -l cached $$k
        test (count $cached) -gt 0; and printf '%s\n' $cached
        return
    end
    set -g $k (__tcz_thp_staterow_uncached "$w" "$cells" "$name" "$label" "$selected" "$live")
    set -l fresh $$k
    test (count $fresh) -gt 0; and printf '%s\n' $fresh
end
function __tcz_thp_preview_uncached --argument-names hexes capfg host name w --description 'pure: the fake status-bar row from 7 role hexes (bar sep tabs active windows cap text) + cap fg — host cap, windows, ✦ identity, clock cap; EXACTLY <w> visible cols (host/name truncated, gaps computed)'
    set -l p (string split ' ' -- "$hexes")
    set -l slR (printf '\U0000e0b0')
    set -l slL (printf '\U0000e0b2')
    set -l glyph (printf '\U0000ea7a')
    set -l R (printf '\e[0m')
    # width budget: fixed segments max out at 47 visible cols (host<=6, name<=10),
    # so the two computed gaps always land the row at EXACTLY w=50; the final
    # truncate call is a pure backstop.
    set host (string sub -l 6 -- "$host")
    set name (string sub -l 10 -- "$name")
    set -l capbg (__tcz_thp_bg "$p[6]")
    set -l barbg (__tcz_thp_bg "$p[1]")
    set -l capfgS (__tcz_thp_fg "$capfg")
    set -l capfgc (__tcz_thp_fg "$p[6]")
    set -l sepfg (__tcz_thp_fg "$p[2]")
    set -l winfg (__tcz_thp_fg "$p[5]")
    set -l textfg (__tcz_thp_fg "$p[7]")
    set -l left "$capbg$capfgS $glyph $host $R$barbg$capfgc$slR$R"
    set -l leftv " x $host x"   # glyph + slant are 1 col each
    set -l win "$barbg $winfg""claude$sepfg • $winfg""edit$R"
    set -l winv " claude • edit"
    set -l mid "$barbg$capfgc✦ $textfg$name$R"
    set -l midv "✦ $name"
    set -l right "$barbg$capfgc$slL$R$capbg$capfgS 9:41 AM $R"
    set -l rightv "x 9:41 AM "
    set -l used (math (string length --visible -- "$leftv")" + "(string length --visible -- "$winv")" + "(string length --visible -- "$midv")" + "(string length --visible -- "$rightv"))
    set -l gaptotal (math "$w - $used")
    test $gaptotal -lt 2; and set gaptotal 2
    set -l g1 (math "floor($gaptotal / 2)")
    set -l g2 (math "$gaptotal - $g1")
    set -l gap1 "$barbg"(string repeat -n $g1 ' ')"$R"
    set -l gap2 "$barbg"(string repeat -n $g2 ' ')"$R"
    set -l row "$left$win$gap1$mid$gap2$right"
    # backstop clamps to exactly w visible cols; the gap math lands there already
    __tcz_popup_truncate "$row" $w
end
function __tcz_thp_preview --argument-names hexes capfg host name w cachekey --description 'memoizing front for __tcz_thp_preview_uncached. <cachekey> should be the cursor identity that selected <hexes>/<capfg> (both lists — focus+sel+sel2, not sel alone: the second list (current/off) drives its own selection independently of the scheme lists sel), since host/name/w are frame-constant. review I-1: proven live by a call-site mutation test — collapsing the key to bare $sel leaves the preview bar showing the SCHEME colours after tabbing to the off row, because $sel is unchanged by that tab and the stale scheme-keyed entry is still there to hit. Without <cachekey>, uncached and byte-identical. if-block on BOTH miss and hit (review M-1) — see __tcz_thp_band.'
    if test -z "$cachekey"
        __tcz_thp_preview_uncached "$hexes" "$capfg" "$host" "$name" "$w"
        return
    end
    set -l k "__tcz_sc_preview_$cachekey"
    if set -q $k
        set -l cached $$k
        test (count $cached) -gt 0; and printf '%s\n' $cached
        return
    end
    set -g $k (__tcz_thp_preview_uncached "$hexes" "$capfg" "$host" "$name" "$w")
    set -l fresh $$k
    test (count $fresh) -gt 0; and printf '%s\n' $fresh
end
function __tcz_thp_ln --argument-names content w od t --description 'pad ALREADY-COLORED content to visible width w and wrap it in the themed frame (│…│)'
    set -l vis (__tcz_strip_sgr "$content")
    set -l pad (math "$w - "(string length --visible -- "$vis"))
    test $pad -lt 0; and set pad 0
    set -l padstr (string repeat -n $pad ' ')
    printf '%s│%s%s│%s\n' $od "$content$t$padstr" $od $t
end
function __tcz_thp_sep --argument-names w od t --description 'the frame mid separator (├──┤)'
    printf '%s├%s┤%s\n' $od (string repeat -n $w ─) $t
end
function __tcz_thp_zsep --argument-names w label od t --description 'pure: zone separator ├─ <label> ─…┤ (BOLD title-role label; empty label -> plain __tcz_thp_sep). od = border SGR, t = reset.'
    if test -z "$label"
        __tcz_thp_sep $w $od $t
        return
    end
    set -l MUT (__tcz_theme title)
    set -l len (string length --visible -- "$label")
    set -l fill (math "$w - 3 - $len")
    test $fill -lt 0; and set fill 0
    set -l fillstr (string repeat -n $fill ─)
    printf '%s├─ \e[1m%s%s\e[22m%s %s┤%s\n' $od $MUT "$label" $od "$fillstr" $t
end
function __tcz_thp_tabstrip_uncached --argument-names tabshex tabsfg title w --description 'pure: fake ShellFish tab BAR — a full-<w>-col band in the tabs-role color: the active tab (bold <title>) plus two faint ⋯ tabs behind │ separators, mimicking the real iOS tab strip the tabs role paints. EMPTY when tabshex is non-hex or title is empty (the reserved preview row renders blank).'
    set -l bg (__tcz_thp_bg "$tabshex")
    test -n "$bg"; or return
    test -n "$title"; or return
    # fixed furniture is 10 visible cols: ' '+title+' '+'│ ⋯ │ ⋯ '
    set -l maxt (math "$w - 10")
    set title (string sub -l $maxt -- "$title")
    set -l fgS (__tcz_thp_fg "$tabsfg")
    set -l B1 (printf '\e[1m')
    set -l FA (printf '\e[2m')
    set -l NI (printf '\e[22m')
    set -l RST (printf '\e[0m')
    set -l used (math "10 + "(string length --visible -- "$title"))
    set -l pad (math "$w - $used")
    test $pad -lt 0; and set pad 0
    set -l padstr (string repeat -n $pad ' ')
    printf '%s%s %s%s%s %s│ ⋯ │ ⋯ %s%s%s' "$bg" "$fgS" "$B1" "$title" "$NI" "$FA" "$NI" "$padstr" "$RST"
end
function __tcz_thp_tabstrip --argument-names tabshex tabsfg title w cachekey --description 'memoizing front for __tcz_thp_tabstrip_uncached. <tabshex>/<tabsfg> track the SAME cursor-selection branch as __tcz_thp_preview (curtabs/curtabsfg are pulled from the same curpal/curfg assignment) -- NOT frame-constant despite chiptitle/w being fixed at picker-open -- so <cachekey> must be the same cursor identity used for the preview (focus+sel+sel2). if-block, not an `and`-chain: __tcz_thp_tabstrip_uncached returns 1 (not 0) on its early-return paths (non-hex tabshex, the common non-ShellFish case; empty title) -- proved live -- so `test -z "$cachekey"; and BUILDER; and return` would silently fall through to the cache-WRITE branch on every uncached non-ShellFish call. review I-2: a keyed call on THAT SAME early-return path produces zero bytes uncached, but `set -g $k (…)` binds an EMPTY LIST and `set -q $k` reports it as set, so a naive `printf %s\n $$k` replay (zero arguments) prints a lone newline instead of nothing -- reachable on the most common production path (every non-ShellFish client). Fixed by checking the cached lists own element COUNT before printing, on both the hit and the just-computed-miss path, so a genuinely empty result replays as genuinely zero bytes. Without <cachekey>, uncached and byte-identical.'
    if test -z "$cachekey"
        __tcz_thp_tabstrip_uncached "$tabshex" "$tabsfg" "$title" "$w"
        return
    end
    set -l k "__tcz_sc_tabstrip_$cachekey"
    if set -q $k
        set -l cached $$k
        test (count $cached) -gt 0; and printf '%s\n' $cached
        return
    end
    set -g $k (__tcz_thp_tabstrip_uncached "$tabshex" "$tabsfg" "$title" "$w")
    set -l fresh $$k
    test (count $fresh) -gt 0; and printf '%s\n' $fresh
end
function __tcz_thp_shellfish --description 'true iff any attached client is ShellFish — the production detection (__tcz_client_is_shellfish; tmux_lives_fake_environ seam applies), checked ONCE at picker open.'
    for pid in (tmux list-clients -F '#{client_pid}' 2>/dev/null)
        __tcz_client_is_shellfish $pid; and return 0
    end
    return 1
end
function __tcz_thp_slider --argument-names label value selected --description 'pure: one RGB slider row = marker(1)+label(1)+space+32-cell bar+space+3-char value; filled cells wear the channel color AT the value (intensity visible), gaps are muted ·; fixed 39 visible cols'
    set -l fill (math "round($value * 32 / 255)")
    test $fill -gt 32; and set fill 32
    test $fill -lt 0; and set fill 0
    set -l chanhex '#000000'
    switch $label
        case R; set chanhex (printf '#%02x0000' $value)
        case G; set chanhex (printf '#00%02x00' $value)
        case B; set chanhex (printf '#0000%02x' $value)
    end
    set -l bar ''
    if test $fill -gt 0
        set -l bg (__tcz_thp_bg "$chanhex")
        set -l cells (string repeat -n $fill ' ')
        set bar "$bg$cells"(printf '\e[0m')
    end
    set -l rest (math "32 - $fill")
    if test $rest -gt 0
        set -l gapc (string repeat -n $rest '·')
        set -l MUT (__tcz_theme muted)
        set -l RS (__tcz_theme reset)
        set bar "$bar$MUT$gapc$RS"
    end
    set -l marker ' '
    set -l labcol (__tcz_theme muted)
    if test "$selected" = 1
        # Same glyph as __tcz_thp_row/__tcz_thp_staterow — all three markers sit in
        # column 1 of the same frame, so a mismatched half-block here would read as
        # a bug even though this row's own layout doesn't need the clearance.
        set marker (__tcz_theme brand)'▌'(__tcz_theme reset)
        set labcol (__tcz_theme key)
    end
    set -l valtxt (string pad -w 3 -- $value)
    set -l VC (__tcz_theme value)
    set -l RS2 (__tcz_theme reset)
    printf '%s%s%s%s %s %s%s%s' "$marker" "$labcol" "$label" "$RS2" "$bar" "$VC" "$valtxt" "$RS2"
end
function __tcz_thp_vismap --argument-names sel n dirn --description 'pure: move the picker cursor one step within the SCHEME list — scheme_0 … scheme_{n-1} (sel 0..n-1). up = max(0, sel-1); down = min(n-1, sel+1). The second list (current + off) is a SEPARATE list with its own cursor, reached only with ⇥, so this never leaves the scheme range.'
    set -l vp $sel
    if test "$dirn" = up
        set vp (math $vp - 1)
        test $vp -lt 0; and set vp 0
    else
        set vp (math $vp + 1)
        set -l last (math $n - 1)
        test $last -lt 0; and set last 0
        test $vp -gt $last; and set vp $last
    end
    echo $vp
end
function __tcz_thp_window --argument-names sel total winsize --description 'pure: window a long list -> "<start> <count>" (0-based first visible index + rows to draw), clamped so sel stays visible and the window never overruns total'
    if test $total -le $winsize
        echo "0 $total"; return
    end
    # --scale=0: fish's `math` is floating-point, not integer division — an
    # ODD winsize (e.g. 7) makes `winsize / 2` land on .5 for EVERY sel, so an
    # un-truncated $start would be fractional on every non-clamped call. That
    # fractional string then blows up downstream ($toks[$idx] -> fish "Invalid
    # index value") — truncate here so start is always a clean integer.
    set -l start (math --scale=0 "$sel - $winsize / 2")
    # --scale=0 truncates toward zero, so a fractional negative like -0.5
    # becomes the STRING "-0" — not "0". `test -0 -lt 0` is false (string
    # "-0" numerically equals 0), so the old `-lt 0` clamp let "-0" through
    # uncaught, and the caller's `string split ' ' -- "-0 7"` then errors
    # ("-0: unknown option", -0 parsed as a flag). `-le 0` catches -0 too;
    # the harmless 0 -> 0 case still no-ops.
    test $start -le 0; and set start 0
    set -l maxstart (math "$total - $winsize")
    test $start -gt $maxstart; and set start $maxstart
    echo "$start $winsize"
end

function __tcz_thp_swatch --argument-names hex hue L C --description 'pure: 4-line big seed swatch — 12-col color band + readouts (hex bold / hue·L·chroma / the seed-IS-the-bar copy). Non-hex hex -> blank band, empty text.'
    set -l MUT (__tcz_theme muted)
    set -l RST (__tcz_theme reset)
    set -l band '            '
    set -l bg (__tcz_thp_bg "$hex")
    test -n "$bg"; and set band "$bg            $RST"
    set -l t1 ''
    set -l t2 ''
    if test -n "$bg"
        set t1 (printf '\e[1m%s\e[22m' "$hex")
        set t2 "$MUT""hue $hue° · L $L · chroma $C$RST"
    end
    printf '%s\n' "$band  $t1" "$band  $t2" "$band  $MUT""rendered as-is on the bar;$RST" "$band  $MUT""companions derive from it$RST"
end
function __tcz_thp_seedzone_uncached --argument-names w hex hue L C editing chan r g b --description 'the seed configuration zone — MODE-DEPENDENT height: 4 rows idle, 9 rows editing (picker-responsiveness-and-layout Task 6, growing the colour block 2 -> 3 rows so the hex moves OFF the blocks right side and INTO its own centre, painted in a contrast-aware foreground rather than sitting in the default terminal colour beside it). NOT pure, as of Task 6: when <hex> parses it calls the engines own __tmux_lives_contrast_fg (via __tcz_thp_fg, the same hex->truecolor-SGR helper __tcz_thp_bg mirrors for backgrounds) to derive that foreground — the ONLY __tcz_thp_* builder in this file with an external __tmux_lives_* dependency. Sourced with the engine unavailable, this does not fail cleanly: it still emits 4 correctly-sized rows but sprays a three-frame fish stack trace to stderr, which lands on screen inside a display-popup. Not reachable today — the sole caller (__tcz_theme_picker) always sources conf.d/tmux-lives-install.fish first. Row 1 is the zone separator (label seed). Rows 2-4 are a 3-row colour block (a run of spaces on hex as background via __tcz_thp_bg, since a block reads as a filled area rather than a glyph strip) — row 2 (top) and row 4 (bottom) are block only; row 3 (the MIDDLE block row) carries the 7-char hex CENTRED inside the 12-col block itself (2 blank cols, the hex, 3 blank cols — the block is a fixed width so this is a literal pad, not a runtime centring computation), painted with __tmux_lives_contrast_fg`(<hex>)`s WCAG-readable fg — plus the muted hue/L/C readout, unchanged, immediately to the right of the block on that same row. Idle stops there. Editing (editing=1) appends a blank row, the three __tcz_thp_slider R/G/B bars (the one at <chan> marked selected), and a trailing blank — blank rows bracket the slider group, none divides it. A non-hex hex still emits the right row count at the right width, with a blank (uncoloured) block and no readout text (row 3s hex/contrast-fg painting is skipped the same way row 2s hex+readout used to be). Rows 1, 2 and 4 honour w exactly (w+2 visible cols, border glyphs included, like __tcz_thp_zsep/__tcz_thp_ln — __tcz_thp_ln pads SHORT content but never truncates); rows 5-9 (the editing-only blank/slider/blank rows) do too, unchanged from before. Row 3 does NOT: its content is a FIXED 12-col block (hex now baked INSIDE it) + 2 + the hue/L/C readout, which comes to exactly 39 visible columns at the example values (123°/0.47/0.078) but the readout is NOT fixed-width — hue formats %.0f (up to 3 digits), L %.2f, C %.3f, so a worst case like 359°/1.00/0.400 is a 27-char readout, 41 total — so row 3 only honours w reliably at w >= 41, not 39 (below that it overflows w+2, same class of bug the old fixed-8-row version already had, just at a lower threshold now that the hex no longer sits outside the block and the redundant hex-flanking gap is gone). rows 1-4 are IDENTICAL in both states. The only caller passes w=50 (IW), so none of this is reachable today. Callers append the result to their own `lines` verbatim — it already carries the frame borders, so do not re-wrap it in __tcz_thp_ln.'
    set -l BORDER (__tcz_theme border)
    set -l RST (__tcz_theme reset)
    set -l MUT (__tcz_theme muted)
    set -l lines
    set -a lines (__tcz_thp_zsep $w seed $BORDER $RST)
    set -l band '            '
    set -l bg (__tcz_thp_bg "$hex")
    set -l blockrow "$band"
    test -n "$bg"; and set blockrow "$bg$band$RST"
    set -l midblock "$blockrow"
    set -l readout ''
    if test -n "$bg"
        set -l fgSGR (__tcz_thp_fg (__tmux_lives_contrast_fg "$hex"))
        set midblock "$bg""  ""$fgSGR""$hex""$RST""$bg""   ""$RST"
        set readout "$MUT""hue $hue° · L $L · C $C$RST"
    end
    set -a lines (__tcz_thp_ln "$blockrow" $w $BORDER $RST)
    set -a lines (__tcz_thp_ln "$midblock  $readout" $w $BORDER $RST)
    set -a lines (__tcz_thp_ln "$blockrow" $w $BORDER $RST)
    if test "$editing" = 1
        set -l s1 0
        set -l s2 0
        set -l s3 0
        test "$chan" = 1; and set s1 1
        test "$chan" = 2; and set s2 1
        test "$chan" = 3; and set s3 1
        set -l row1 (__tcz_thp_slider R $r $s1)
        set -l row2 (__tcz_thp_slider G $g $s2)
        set -l row3 (__tcz_thp_slider B $b $s3)
        set -a lines (__tcz_thp_ln '' $w $BORDER $RST)
        set -a lines (__tcz_thp_ln "$row1" $w $BORDER $RST)
        set -a lines (__tcz_thp_ln "$row2" $w $BORDER $RST)
        set -a lines (__tcz_thp_ln "$row3" $w $BORDER $RST)
        set -a lines (__tcz_thp_ln '' $w $BORDER $RST)
    end
    printf '%s\n' $lines
end
function __tcz_thp_seedzone --argument-names w hex hue L C editing chan r g b cachekey --description 'memoizing front for __tcz_thp_seedzone_uncached. <cachekey> must encode everything that varies: editing/chan plus the seed itself -- r/g/b are used rather than <hex> verbatim because they are already-parsed plain integers (no string replace needed to build the key), and are a lossless stand-in for <hex> here since the seed is always stored/typed lowercase (__tcz_thp_reload / the hex-entry screen both lower-case it before use) and the row renders nothing hex-derived at all when <hex> fails to parse (r=g=b=0 uniformly in that case, matching the uncached builders own blank-block fallback). <hue>/<L>/<C> are pure functions of r/g/b so they need no separate key component. review I-1: proven live by a call-site mutation test — dropping r/g/b from the key (editing/chan alone) freezes the readout across a channel drag within the same editing/chan pair, because the stale entry from the previous colour is still there to hit. if-block on BOTH miss and hit (review M-1) — see __tcz_thp_band. Without <cachekey>, uncached and byte-identical.'
    if test -z "$cachekey"
        __tcz_thp_seedzone_uncached "$w" "$hex" "$hue" "$L" "$C" "$editing" "$chan" "$r" "$g" "$b"
        return
    end
    set -l k "__tcz_sc_seedzone_$cachekey"
    if set -q $k
        set -l cached $$k
        test (count $cached) -gt 0; and printf '%s\n' $cached
        return
    end
    set -g $k (__tcz_thp_seedzone_uncached "$w" "$hex" "$hue" "$L" "$C" "$editing" "$chan" "$r" "$g" "$b")
    set -l fresh $$k
    test (count $fresh) -gt 0; and printf '%s\n' $fresh
end
function __tcz_thp_readchar --description 'seed-entry raw byte -> <hexchar>|hash|back|enter|esc|up|down|left|right|t|other (dd HEAD-of-pipeline; tty already raw)'
    set -l b ''
    dd bs=1 count=1 2>/dev/null | od -An -tx1 | string trim | read b
    test -z "$b"; and begin; echo esc; return; end
    switch "$b"
        case 0d 0a; echo enter; return
        case 7f 08; echo back; return
        case 23; echo hash; return
        case 74; echo t; return                       # t (edit mode: type hex)
    end
    if test "$b" = 1b                                # ESC
        # bare ESC vs CSI (\e[…) / SS3 (\eO…) arrow: non-blocking follow-read,
        # mirroring __tcz_popup_readkey's pattern above. Without this, a bare
        # `1b` returned `esc` immediately and leaked the following `[`+letter
        # bytes, which the outer picker's loop then read as an ↑↓ keystroke
        # and moved the scheme selection out from under seed entry. Arrows are
        # now CLASSIFIED (up/down/left/right); the hex editor still ignores
        # them (ignore-case below), while edit mode's R/G/B sliders consume
        # them. A genuine bare ESC still aborts entry.
        stty min 0 time 1 2>/dev/null
        set -l b2 ''
        dd bs=1 count=1 2>/dev/null | od -An -tx1 | string trim | read b2
        set -l b3 ''
        if test "$b2" = 5b; or test "$b2" = 4f       # [ or O
            dd bs=1 count=1 2>/dev/null | od -An -tx1 | string trim | read b3
        end
        stty min 1 time 0 2>/dev/null
        if test "$b2" = 5b; or test "$b2" = 4f
            switch "$b3"
                case 41; echo up; return
                case 42; echo down; return
                case 43; echo right; return
                case 44; echo left; return
            end
            echo other; return
        end
        echo esc; return                              # bare ESC
    end
    set -l ch (printf '%b' "\\x$b" 2>/dev/null)
    if string match -qr -- '^[0-9a-fA-F]$' "$ch"
        echo $ch
        return
    end
    echo other
end

function __tcz_thp_leg_uncached --argument-names cols --description 'pure: cross-row-aligned legend grid — argv[2..] = <key> <desc> pairs, `cols` pairs per row, row-major. Column widths are the MAX key/desc visible-width over ALL rows (not per-row) — the fix for the old __tcz_legend_row-per-row wiring, where each rows cell widths were sized independently and column 3 landed at a different x on every row. Each cell = key (key color, padded to the columns keyw) + 1 space + desc (muted, padded to the columns descw); cells joined by a 3-space gap; each row prefixed by 1 space. Prints one line per grid row.'
    set -l pairs $argv[2..-1]
    set -l n (count $pairs)
    test (math "$n % 2") -eq 0; or return 1     # malformed: odd key/desc count
    set -l npairs (math "$n / 2")
    set -l keys
    set -l descs
    for i in (seq 1 2 $n)
        set -a keys $pairs[$i]
        set -a descs $pairs[(math $i + 1)]
    end
    # column widths = MAX over ALL rows — the whole point: this is what makes
    # descriptions line up column-to-column regardless of a shorter/longer
    # icon on some other row. fish math has no max()/comparison op, so track
    # it via test+set (NOT `math max`).
    set -l keyw
    set -l descw
    for c in (seq 1 $cols)
        set -a keyw 0
        set -a descw 0
    end
    for i in (seq 1 $npairs)
        set -l col (math "($i - 1) % $cols + 1")
        set -l kw (string length --visible -- $keys[$i])
        set -l dw (string length --visible -- $descs[$i])
        test $kw -gt $keyw[$col]; and set keyw[$col] $kw
        test $dw -gt $descw[$col]; and set descw[$col] $dw
    end
    set -l KC (__tcz_theme key)
    set -l DC (__tcz_theme muted)
    set -l RS (__tcz_theme reset)
    set -l line ' '
    for i in (seq 1 $npairs)
        set -l col (math "($i - 1) % $cols + 1")
        # pad from the PLAIN glyph width, THEN colorize (SGR has 0 visible width)
        set -l kpad (string pad -r -w $keyw[$col] -- $keys[$i])
        set -l dpad (string pad -r -w $descw[$col] -- $descs[$i])
        set -l cell "$KC$kpad$RS $DC$dpad$RS"
        if test $col -eq 1
            set line "$line$cell"
        else
            set line "$line   $cell"
        end
        # emit a line every `cols` cells — a counter/modulo, NOT a precomputed
        # row count via --scale=0 division (that ROUNDS).
        if test $col -eq $cols
            printf '%s\n' "$line"
            set line ' '
        end
    end
    test "$line" != ' '; and printf '%s\n' "$line"    # trailing partial row, if any
end
function __tcz_thp_leg --argument-names cols --description 'memoizing front for __tcz_thp_leg_uncached. cachekey is trailing but __tcz_thp_leg_uncached is variadic (argv[2..] = an even-count run of key/desc pairs), so a plain 7th-positional slot does not exist to give it, and an odd-vs-even PARITY trick (an earlier draft of this function) is unsound: "leg guards odd pair count" (__tcz_thp_leg 3 a b c) already covers a genuinely malformed ODD pair count with no key intended, which parity cannot tell apart from "1 pair + a trailing key" -- caught by that pre-existing test regressing before this shipped. Instead the trailing arg is only ever treated as a cachekey when it carries the unambiguous "--cachekey=<key>" sentinel, which no real key/desc pair token can collide with; anything else (including a bare odd leftover) passes straight through to __tcz_thp_leg_uncached and hits its normal malformed-input handling (review M-5: this makes the sentinel collision-free by CONVENTION, not construction — a real description reading literally "--cachekey=oops" would still be misread as a key; not fixed, pinned by a test instead, since disallowing that substring in every description everywhere is a worse trade). review I-2: a keyed call whose remaining pairs are STILL malformed (e.g. __tcz_thp_leg 3 a b c --cachekey=Z, 3 real tokens left after stripping the sentinel) reaches __tcz_thp_leg_uncacheds own odd-count guard and produces zero bytes -- reachable through this wrappers own contract, not just a theoretical case — and the same empty-list-replays-as-one-newline hazard as __tcz_thp_tabstrip applies; fixed the same way. Without the sentinel, uncached and byte-identical.'
    set -l rest $argv[2..-1]
    set -l cachekey ''
    if test (count $rest) -gt 0; and string match -q -- '--cachekey=*' -- "$rest[-1]"
        set cachekey (string sub -s 12 -- "$rest[-1]")
        set rest $rest[1..-2]
    end
    if test -z "$cachekey"
        __tcz_thp_leg_uncached $cols $rest
        return
    end
    set -l k "__tcz_sc_leg_$cachekey"
    if set -q $k
        set -l cached $$k
        test (count $cached) -gt 0; and printf '%s\n' $cached
        return
    end
    set -g $k (__tcz_thp_leg_uncached $cols $rest)
    set -l fresh $$k
    test (count $fresh) -gt 0; and printf '%s\n' $fresh
end

function __tcz_thp_apply_and_recolor --description 'apply <seed> [mode lspan peakc peakpos arrangement] live via a config-loaded subprocess child, invoked with -c (the only way to reach set -U/@tmux_lives_bar_color from this --no-config runtime), flush the per-pass tmux global-@option memo so the very next read reflects the write just made rather than whatever this pass loaded before it (tick-call-batching task 2 review fix: the picker loop is the one genuinely long-lived pass in this codebase -- __tcz_tmux_load never re-fires across its whole while-true session, so a write from a CHILD process is invisible to it without this), then push the resolved tab colour to attached ShellFish/iTerm2 clients via __tcz_tab_color + __tcz_recolor. Flush lives HERE, right after the write, not before each read site -- a future read site is then correct for free instead of needing to remember to flush first. Shared by every write-then-recolor site in the theme picker (apply/off/list preview in __tcz_thp_apply_now, and the esc/cancel revert) -- none of these reads wants the pre-write value (contrast __tcz_set_claude_opt'"'"'s dedup read, which does and must not gain a flush).'
    fish -c 'set -g tmux_lives_bar_color $argv[1]; __tmux_lives_theme_apply_live $argv[2..]' $argv >/dev/null 2>&1
    __tcz_tmux_flush
    set -l tabhex (__tcz_tab_color '')
    test -n "$tabhex"; and __tcz_recolor "$tabhex"
end

function __tcz_theme_picker --argument-names client --description 'interactive theme picker (gallery model): tab-chip + fake-bar preview, a seed configuration zone, then a windowed scrollable list of catalog entries (all 42 by default; m collapses to just the curated 14) — each entry is a full five-field recipe (mode, lightness span, peak chroma, peak position, arrangement) baked into the catalog, never user-cycled — plus a second, UNTITLED list at the bottom holding the current theme and off (the current row is a frozen snapshot of the persisted theme, taken once at open). Two lists, two cursors: sel (0..n-1) walks the scheme list via __tcz_thp_vismap (clamped to n-1); sel2 (0 = current, 1 = off) walks the second list. focus (list/state/roll) tracks which list ↑↓/jk steers; ⇥ cycles between them (list -> state -> roll -> list, or list -> state -> list before the first roll of the session), and ↑↓ never crosses between them. The current entrys NAME renders in brand bold (matching the second-list current label) whichever row matches the anchors full five-field recipe — it clears the moment any field of it differs. b seed (RGB sliders; t drops to typed hex), m expand/collapse the catalog 14<->42 (opens expanded; reloads and clamps sel to the new length), o toggles colour ordering, M toggles a mono-only 36-row scheme list (m is inert while it is on), z roll (sample a genuine recipe from the measured acceptable ridge of the full v6 space — not a catalog row at all — and push it as a new, session-local, 12-deep history reachable via ⇥; ↑↓ steps back through it), a apply preview (no save; a scheme/off row previews its own recipe, the current row previews its own frozen recipe — vividness/shape/ease/contrast were removed in v5.1, provably inert, never reached the engine; phase was retired outright in v6, superseded by the recipes own five fields), enter save (via the CLI by catalog name, silenced; a recipe matching no catalog name — e.g. a rolled theme — saves by writing its five universals directly; the current row saves its snapshot verbatim), Esc/q revert+close. The earlier relationship-axis pickers p/P place-cycle and r reset keys are RETIRED outright; its m/M mode-toggle is a retired MEANING, not a retired key — m and M are both live today with new jobs (catalog expand/collapse and mono-only, described above) — the recipe now comes from the selected catalog entry, never a user-cycled knob. Runs INSIDE a display-popup (-w 52 -h 85%); the frame always emits exactly as many rows as the popup — 17 static chrome/seed-zone/second-list/legend rows idle, 22 editing (the seed zone is 4 rows idle / 9 editing — Task 6 grew the colour block 2 -> 3 rows so the hex could move off to the side and into the middle of the block; the browsing legend is 3 rows, 11 pairs at cols 4 — see __tcz_thp_seedzone and STATIC_IDLE/STATIC_EDIT below) + a scheme window derived from the popup'"'"'s own reported height (WIN = rows - STATIC_IDLE or STATIC_EDIT depending on mode, read via `stty size`; a popup taller than the client refuses to open on tmux 3.3a rather than clamping, so a fixed row count could not survive a shorter client). The open-time admission floor is checked against the STRICTER STATIC_EDIT regardless of which mode the picker opens in, so a later b press can never overflow the popup it already opened in. The window holds WIN virtual rows, one per scheme regardless of the 14-vs-42 catalog size, and when the catalog is shorter than WIN the remainder is padded with blank framed rows so the frame still ends exactly at the popup'"'"'s bottom.'
    # This script runs under fish --no-config: the install-side engine is sourced
    # ONCE below so the HOT path (palette batch, draw, readouts) runs in-process
    # (no per-keypress subprocess spawn — the 2026-07-17 live lag, brutal on
    # macOS). BUT --no-config neither READS nor WRITES universal variables, so
    # every universal-touching ACTION (init state read, a-preview, esc-revert,
    # seed applies, ⏎ saves) goes through a config-loaded fish child —
    # one subprocess per user action, never per keypress. This file's only
    # top-level statement is a guarded pi global, so sourcing is side-effect-free.
    set -l __tcz_engine "$__fish_config_dir/conf.d/tmux-lives-install.fish"
    test -r $__tcz_engine; and source $__tcz_engine
    set -l seed ''
    set -l theme mono
    set -l tlspan 0.55
    set -l tpeakc 0.11
    set -l tpeakpos 0.50
    set -l tarr deep
    # The anchor snapshot: the persisted recipe frozen at open, which the
    # `current` row renders and which esc reverts to. anch_name is the catalog
    # name that recipe resolves to, or EMPTY when it resolves to none — which
    # is exactly what a rolled theme does once Task 8 lands, and is why the
    # save path cannot assume a name exists.
    set -l anch_theme mono
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anch_name ''
    set -l expanded 1
    set -l legacy ''
    set -l previewed 0
    set -l order catalog
    set -l mono_only 0
    function __tcz_thp_init --no-scope-shadowing
        # Universal reads MUST go through a config-loaded child: this process
        # runs --no-config, which neither READS nor WRITES universal variables
        # (2026-07-17 live bug: in-process reads saw no seed at all). One
        # subprocess at open + per save action; the hot path stays in-process.
        set -l init (fish -c '
            echo (__tmux_lives_seed_hex (__tmux_lives_key tmux_lives_bar_color ""))
            echo (__tmux_lives_key tmux_lives_theme mono)
            echo (__tmux_lives_key tmux_lives_theme_lspan 0.55)
            echo (__tmux_lives_key tmux_lives_theme_peakc 0.11)
            echo (__tmux_lives_key tmux_lives_theme_peakpos 0.50)
            echo (__tmux_lives_key tmux_lives_theme_arrangement deep)
            echo (__tmux_lives_derive_status (__tmux_lives_key tmux_lives_bar_color "") (__tmux_lives_key tmux_lives_status_invert 0))
            echo (__tmux_lives_key tmux_lives_theme_order catalog)
            echo (__tmux_lives_key tmux_lives_theme_mono_only 0)' 2>/dev/null)
        test (count $init) -ge 1; and set seed $init[1]
        test (count $init) -ge 2; and test -n "$init[2]"; and set theme $init[2]
        test (count $init) -ge 3; and test -n "$init[3]"; and set tlspan $init[3]
        test (count $init) -ge 4; and test -n "$init[4]"; and set tpeakc $init[4]
        test (count $init) -ge 5; and test -n "$init[5]"; and set tpeakpos $init[5]
        test (count $init) -ge 6; and test -n "$init[6]"; and set tarr $init[6]
        set legacy ''
        test (count $init) -ge 7; and set legacy (string replace -rf '.*bg=([^,]+).*' '$1' -- "$init[7]")
        set -l initorder ''
        test (count $init) -ge 8; and set initorder $init[8]
        set order catalog
        # mono-only toggle (Task 2): read like order above -- a field that is
        # absent (an install that predates this universal) or anything but
        # "1" defaults OFF, matching a fresh install with nothing persisted.
        set -l initmono ''
        test (count $init) -ge 9; and set initmono $init[9]
        set mono_only 0
        test "$initmono" = 1; and set mono_only 1
        test "$initorder" = colour; and set order colour
        test -n "$seed"; or set seed '#3a3a3a'   # no seed yet: neutral, so the picker still teaches
        # Freeze the anchor from the values just read, then reverse-look-up its
        # catalog name. A recipe matching no row leaves anch_name empty.
        set anch_theme $theme; set anch_lspan $tlspan; set anch_peakc $tpeakc
        set anch_peakpos $tpeakpos; set anch_arr $tarr
        set anch_name ''
        for e in (__tmux_lives_theme_catalog_v6)
            set -l f (string split '|' -- $e)
            if test "$f[2]" = "$theme"; and test "$f[3]" = "$tlspan"; and test "$f[4]" = "$tpeakc"; and test "$f[5]" = "$tpeakpos"; and test "$f[6]" = "$tarr"
                set anch_name $f[1]
                break
            end
        end
    end
    __tcz_thp_init
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    set -l cachekeys
    set -l cacheblobs
    function __tcz_thp_reload --no-scope-shadowing --description 'batch: catalog entries (14 default / 42 all; or the 36-row mono grid while mono_only is on) + fgs, in-process; v6 engine results cached by knob-state key (seed/expanded/mono_only)'
        # Rows are keyed by index; expanding or collapsing shifts what each
        # index means, and a new seed changes every palette. This is the ONE
        # invalidation point, which is what lets the row key stay a bare
        # integer instead of a sanitised palette string.
        __tcz_thp_cacheclear
        set toks; set pals; set fgs; set tabsfgs; set recipes
        # mono-only (Task 2) is a third knob alongside seed/expanded: it swaps
        # the row SOURCE entirely (catalog vs grid), so a blob cached under the
        # old two-part key would silently serve the wrong list's colours the
        # instant the toggle flips back to a seed/expanded pair it had already
        # visited under the other mode.
        set -l key "$seed|$expanded|$mono_only"
        set -l blob ''
        set -l ci (contains -i -- "$key" $cachekeys)
        if test -n "$ci"
            set blob $cacheblobs[$ci]
        else
            set -l lines
            # Expanding APPENDS the rest rather than swapping the row source: the
            # full catalog is in tier order, so a wholesale swap scatters the
            # curated rows and you lose track of what you have seen. mono-only
            # is a SEPARATE row source, never mixed with the catalog: the
            # 36-row grid (__tmux_lives_theme_mono_grid) replaces the catalog
            # outright rather than joining it, and $expanded is simply not
            # consulted while it is active (restored, untouched, on the way
            # back out).
            set -l rows
            if test "$mono_only" = 1
                set rows (__tmux_lives_theme_mono_grid)
            else
                set rows (__tmux_lives_theme_catalog_v6_default)
                test "$expanded" = 1; and set -a rows (__tmux_lives_theme_catalog_v6_rest)
            end
            for e in $rows
                set -l f (string split '|' -- $e)
                set -l p (__tmux_lives_theme_render_cached $seed $f[2] $f[3] $f[4] $f[5] $f[6])
                test (count $p) -eq 7; or set p "" "" "" "" "" "" ""
                # cap/tabs are pinned (fields 6/3 of pal) -> compute their fgs once
                set -l capfg (__tmux_lives_contrast_fg "$p[6]")
                set -l tabsfg (__tmux_lives_contrast_fg "$p[3]")
                set -l pj (string join ' ' $p)
                set -l recipe "$f[2]|$f[3]|$f[4]|$f[5]|$f[6]"
                set -a lines "$f[1]|$pj|$capfg|$tabsfg|$recipe"
            end
            set -l bj (string join \x1e $lines)
            set blob "$bj"
            set -a cachekeys "$key"
            set -a cacheblobs "$blob"
        end
        for line in (string split \x1e -- $blob)
            # -m 4: caps the split at 4 pipes so the recipe (field 5, itself
            # "mode|lspan|peakc|peakpos|arrangement") keeps its embedded |s
            # intact — this only holds because fields 1-4 (name/palette/
            # capfg/tabsfg) are themselves guaranteed pipe-free; a pipe
            # creeping into any of them would shift the split and corrupt
            # the recipe field.
            set -l f (string split -m 4 '|' -- $line)   # recipe is last; keep embedded |
            test -n "$f[1]"; or continue
            set -a toks $f[1]
            set -a pals "$f[2]"
            set -a fgs "$f[3]"
            set -a tabsfgs "$f[4]"
            set -a recipes "$f[5]"
        end
        if test "$order" = colour
            # All five arrays are index-parallel; they must be permuted
            # together or a row renders one scheme's name over another's
            # colours.
            set -l perm (__tcz_thp_order "$seed" $pals)
            # Apply the permutation ONLY if it is a complete one. A short or
            # empty perm would silently truncate the catalog to nothing and
            # the frame would still render, just empty — this file has already
            # shipped one defect of exactly that shape (a zero-output command
            # substitution collapsing an enclosing list), and a picker that
            # shows no schemes has no other symptom to notice it by.
            if test (count $perm) -eq (count $pals)
                set -l t2; set -l p2; set -l f2; set -l b2; set -l r2
                for i in $perm
                    set -a t2 $toks[$i]; set -a p2 $pals[$i]; set -a f2 $fgs[$i]
                    set -a b2 $tabsfgs[$i]; set -a r2 $recipes[$i]
                end
                set toks $t2; set pals $p2; set fgs $f2; set tabsfgs $b2; set recipes $r2
            end
        end
        # The strips now reflect $seed, whoever asked for the reload — init, m,
        # z, a hexentry commit, or `a`. Recording it here rather than at the
        # five call sites means a future sixth is correct for free.
        set stripseed $seed
    end
    function __tcz_thp_hexentry --no-scope-shadowing --description 'typed-hex seed entry (raw; live swatch + hue/L/chroma readouts at parse-complete). Framed like every other picker screen (picker-seed-section Task 5): the popup itself opens with display-popup -B, so tmux draws no border of its own — an unframed screen used to float on the users scrollback. Reuses __tcz_thp_ln/__tcz_theme border rather than hand-rolling a new frame style; $BORDER/$RST/$BRAND/$IW are the callers own (shared via --no-scope-shadowing, already set before the interactive loop that can reach here).'
        set -l buf (string replace -r '^#' '' -- $seed)
        set -l cand ''
        set -l hue ''
        set -l okl ''
        set -l okc ''
        set -l entering 1
        # Top-border title, measured the same way __tcz_thp_zsep measures its own
        # label — pieces summed into a length rather than a hardcoded fill count,
        # so it can never silently drift out of step with $IW.
        set -l htA "╭─ "
        set -l htWord seed
        set -l htB " ─ typed hex "
        set -l heB1 (printf '\e[1m')
        set -l heB0 (printf '\e[22m')
        set -l htlen (math (string length -- $htA)+(string length -- $htWord)+(string length -- $htB)+1)
        set -l htfill (math "$IW + 2 - $htlen")
        test $htfill -lt 0; and set htfill 0
        # Capture the repeat into a var FIRST and interpolate it QUOTED — the same
        # zero-output-substitution hazard __tcz_thp_zsep's own $fillstr guards
        # against: at fill=0, `string repeat -n 0 ─` emits nothing, and splicing
        # that directly into this concatenation (no intervening var) would make
        # the WHOLE right-hand side a zero-element list, silently vanishing the
        # entire top border row instead of just its dash fill.
        set -l htfillstr (string repeat -n $htfill ─)
        set -l hetop $BORDER$htA$heB1$BRAND$htWord$heB0$BORDER$htB"$htfillstr╮"$RST
        set -l hebot $BORDER"╰"(string repeat -n $IW ─)"╯"$RST
        printf '\e[2J'
        while test $entering -eq 1
            set cand ''
            set hue ''
            set okl ''
            set okc ''
            set -l b6 $buf
            string match -qr '^[0-9a-fA-F]{3}$' -- $buf; and set b6 (string sub -l 1 -- $buf)(string sub -l 1 -- $buf)(string sub -s 2 -l 1 -- $buf)(string sub -s 2 -l 1 -- $buf)(string sub -s 3 -l 1 -- $buf)(string sub -s 3 -l 1 -- $buf)
            if string match -qr '^[0-9a-fA-F]{6}$' -- $b6
                set cand "#"(string lower -- $b6)
                set -l rgb (__tmux_lives_hex_to_rgb01 $cand)
                set -l ok (__tmux_lives_rgb_to_oklch $rgb[1] $rgb[2] $rgb[3])
                set -l ro (printf '%.0f %.2f %.3f' $ok[3] $ok[1] $ok[2])
                set -l rop (string split ' ' -- "$ro")
                set hue "$rop[1]"; set okl "$rop[2]"; set okc "$rop[3]"
            end
            set -l sw4 (__tcz_thp_swatch "$cand" "$hue" "$okl" "$okc")
            set -l leg (__tcz_legend_row 14 '⏎' apply esc cancel)
            set -l hdrrow (printf ' %sseed — this IS the bar color%s' "$heB1" "$heB0")
            set -l bufrow (printf ' #%s_' "$buf")
            set -l helines
            set -a helines $hetop
            set -a helines (__tcz_thp_ln "$hdrrow" $IW $BORDER $RST)
            set -a helines (__tcz_thp_ln "$bufrow" $IW $BORDER $RST)
            set -a helines (__tcz_thp_ln '' $IW $BORDER $RST)
            for row in $sw4
                set -a helines (__tcz_thp_ln "$row" $IW $BORDER $RST)
            end
            set -a helines (__tcz_thp_ln '' $IW $BORDER $RST)
            set -a helines (__tcz_thp_ln "$leg" $IW $BORDER $RST)
            set -a helines $hebot
            # Differential paint, same atomic-update pattern as the main frame
            # below — commits only the rows that changed.
            __tcz_popup_emit $helines
            set -l tok (__tcz_thp_readchar)
            switch $tok
                case back
                    test -n "$buf"; and set buf (string sub -e -1 -- $buf)
                case enter
                    if test -n "$cand"
                        # PREVIEW ONLY — ⏎ at the top level is what commits. Writing the
                        # universal here is why Esc could not restore the seed: it was
                        # already gone, and every role derives from it, so the scheme
                        # looked unrestored too even with its own universals intact.
                        set seed $cand
                        __tcz_thp_seedbatch
                        set note "seed previewed: $seed"
                        set flashfield seed
                    end
                    set entering 0
                case esc
                    set entering 0
                case hash other t up down left right
                    # ignored in hex entry ('#' implied; arrows/t are slider-screen tokens)
                case '*'
                    # $tok IS the typed hex character
                    test (string length -- $buf) -lt 6; and set buf "$buf"(string lower -- $tok)
            end
        end
        printf '\e[2J'
    end
    # The seed the visible scheme strips were actually built from. Staleness is
    # DERIVED from it (seeddirty = seed != stripseed) rather than tracked as a
    # flag, because a flag cannot answer the case that matters: edit a channel,
    # press `a` to recompute, then esc. The seed reverts but the strips still
    # show the abandoned edit — genuinely stale — whereas a flag cleared by `a`
    # and re-cleared by esc would call them fresh. Comparing against the source
    # of truth is correct in every ordering without enumerating any of them.
    #
    # MUST be declared BEFORE the init reload below. __tcz_thp_reload is
    # --no-scope-shadowing and writes this variable; a `set -l` AFTER the call
    # re-assigns the existing local back to empty, which made every seed differ
    # from it and opened the picker permanently stale — the whole list drawn
    # faint and the first `a` swallowed recomputing strips that were already
    # correct, on every single open.
    set -l stripseed ''
    __tcz_thp_reload
    set -l n (count $toks)          # n = catalog rows (14/42); the scheme list is sel 0..n-1
    # anchor snapshot: the persisted theme, frozen for this picker session by
    # __tcz_thp_init (anch_theme/lspan/peakc/peakpos/arr/name above); only the
    # seed needs capturing here, since init runs before this reload.
    set -l anch_seed $seed
    # Two-list model. The scheme list owns `sel` (0..n-1); the second list — the
    # current theme and off — owns `sel2` (0 = current, 1 = off). ⇥ moves between
    # them and ↑↓ never crosses. This replaces the old linear order, where off was
    # sel n and the current row was an sel n+1 tail reachable only by pressing c.
    set -l focus list
    set -l sel2 0
    # Session-local roll history (Task 8): each entry is a "mode|lspan|peakc|
    # peakpos|arrangement" recipe string joined the same way $recipes already
    # are, so it splits with the same idiom everywhere it is consumed. Bounded
    # to 12 (see case z) so "the second one was better" stays recoverable
    # without growing unboundedly across a long session; not persisted, on
    # purpose — naming and saving a roll permanently is a separate, deferred
    # feature, and configuration stays cheap until an explicit save adopts it.
    set -l rollhist
    set -l rollat 0
    # Review fix: parallel palette/fg arrays, one render PER ROLL (a discrete
    # action, not a per-keypress one), so stepping rollat with ↑↓ is a bare
    # array index -- same cost class as $pals/$fgs/$tabsfgs, no new render
    # call in the hot path. Pushed and trimmed in LOCKSTEP with $rollhist in
    # case z below -- desyncing any one of the four arrays from $rollat would
    # replay a wrong palette against a correct-looking history entry.
    set -l rollpals
    set -l rollfgs
    set -l rolltabsfgs
    # Fix round 2 review finding: curidx used to key the preview/tab-chip
    # memo by $rollat directly, but $rollat PINS at count($rollhist) (12)
    # once the history is capped -- $focus/$sel/$sel2 don't move either, so
    # every roll past the 12th produced the SAME curidx while the content at
    # index 12 kept changing underneath it, and the memo (whose only
    # invalidation point, __tcz_thp_cacheclear, is called from nowhere in
    # this arm) happily replayed the 12th roll's render forever after. A
    # STABLE, NEVER-REUSED id per pushed entry closes it without touching
    # the memo at all: two different rolls can never collide on the same id
    # even after one evicts the other, and stepping back to the SAME
    # surviving entry still yields the SAME id (a real cache hit, not a
    # rebuild) since eviction removes entries from the front, never
    # renumbers the ones that remain. rollnextid only ever grows.
    set -l rollids
    set -l rollnextid 1
    set -l anchpal ''
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    # Recomputes anchpal/anchfg/anchtabsfg for the CURRENT $seed against the
    # frozen anchor recipe (anch_theme/lspan/peakc/peakpos/arr — these never
    # change after the snapshot above). --no-scope-shadowing so it mutates the
    # caller's vars directly, same as reload does
    # for toks/pals/fgs/tabsfgs. Call once here AND again after any seed edit
    # (hexentry's ⏎, or the in-frame edit's settle — picker-legibility-
    # autoapply Task 6 deleted the standalone sliders screen, its own third
    # call site) — every OTHER row already re-derives from $seed
    # via __tcz_thp_reload; without this, the `current` row's band, and the
    # top preview/tab chip whenever the cursor sits on it, silently kept
    # rendering the OLD seed while `a`/`⏎` had already moved on to the new one.
    function __tcz_thp_reanchor --no-scope-shadowing
        set anchpal ''
        set anchfg '#f5f5f5'
        set anchtabsfg '#f5f5f5'
        if test "$anch_theme" != off
            set -l ap (__tmux_lives_theme_render_cached $seed $anch_theme $anch_lspan $anch_peakc $anch_peakpos $anch_arr)
            if test (count $ap) -eq 7
                set -l apj (string join ' ' $ap)
                set anchpal "$apj"
                set -l af (__tmux_lives_contrast_fg "$ap[6]")
                test -n "$af"; and set anchfg "$af"
                set -l atf (__tmux_lives_contrast_fg "$ap[3]")
                test -n "$atf"; and set anchtabsfg "$atf"
            end
        end
    end
    __tcz_thp_reanchor
    # Whole-branch review I2: rollpals/rollfgs/rolltabsfgs (the roll-history
    # preview arrays, pushed only by case z below) were never rebuilt when the
    # seed moved -- reload/reanchor cover the scheme strips and the current-row
    # anchor, but nothing recomputed a roll's palette for a new seed, so
    # roll+seed-edit left the roll preview (and its tab OSC) rendering the OLD
    # seed while everything else had already moved on, with no stale/dim
    # indicator to say so. One place, called alongside every reload+reanchor
    # pair, so a future seed-changing call site gets this for free too.
    # Gate BEFORE reload (which unconditionally sets stripseed = seed) — a
    # bare settle with nothing actually touched (e.g. entering edit mode and
    # pressing enter without moving a channel) must recompute nothing.
    # Indices/ids stay unchanged (this rewrites CONTENT, not membership),
    # which is safe only because __tcz_thp_reload — called first, always —
    # wipes the memoized draw cache via __tcz_thp_cacheclear on every call, so
    # a rolled entry's unchanged rollid cannot serve a stale cached render on
    # the next draw.
    function __tcz_thp_seedbatch --no-scope-shadowing --description 'the reload+reanchor+roll-rebuild triple, in one place'
        set -l dirty 0
        test "$seed" != "$stripseed"; and set dirty 1
        __tcz_thp_reload
        __tcz_thp_reanchor
        if test $dirty -eq 1; and test (count $rollhist) -gt 0
            for i in (seq (count $rollhist))
                set -l rf (string split '|' -- $rollhist[$i])
                test (count $rf) -eq 5; or continue
                set -l rp (__tmux_lives_theme_render_cached $seed $rf[1] $rf[2] $rf[3] $rf[4] $rf[5])
                test (count $rp) -eq 7; or continue
                set rollpals[$i] (string join ' ' $rp)
                set rollfgs[$i] (__tmux_lives_contrast_fg "$rp[6]")
                set rolltabsfgs[$i] (__tmux_lives_contrast_fg "$rp[3]")
            end
        end
    end
    set -l sel 0
    # Seed edit mode (Task 4): editing=1 shows the seedzone's R/G/B sliders
    # instead of its readouts and reroutes ↑↓/←→ to them (see the seedzone
    # draw call and the arrow dispatch below). chan selects which channel
    # (1=R/2=G/3=B) ←→ moves. editseed captures $seed at the moment editing
    # is entered, so esc has something to revert to that is scoped to the
    # CURRENT edit session — not the picker-open anchor ($anch_seed, which
    # the outer Esc/cancel path still owns).
    set -l editing 0
    set -l chan 1
    set -l editseed ''
    set -l saved (stty -g)
    set -g __tcz_thp_saved $saved
    function __tcz_thp_cleanup --on-signal INT --on-signal TERM
        stty "$__tcz_thp_saved" 2>/dev/null
        printf '\e[?25h\e[0m'
        exit 130
    end
    set -l IW 50
    # Window size lives out here so BOTH the draw loop and the key dispatch (which
    # pages by it) see one value — a second literal would drift.
    # The popup opens at a PERCENTAGE height, because a popup taller than the client
    # does not clamp on tmux 3.3a — it refuses to open. So the picker cannot know its
    # height in advance and must ask. `stty size` reports the popup's real dimensions
    # ($LINES/$COLUMNS are not exported into a popup). One derived quantity; every
    # other measurement in this function stays fixed.
    # picker-legibility-autoapply Task 3: the seed zone is 3 rows idle, 8 rows
    # editing (see __tcz_thp_seedzone) — the user reviewed the earlier FIXED
    # 8-row zone live and chose a compact idle zone (more schemes visible) over
    # a scheme list that never moves, accepting that the window shrinks when b
    # is pressed. So the static row budget is mode-dependent too: the old zone
    # was 8 rows inside a STATIC of 21, so idle was 21 − 8 + 3 = 16 and editing
    # stayed 21 − 8 + 8 = 21 (unchanged — the editing zone is still 8 rows).
    # picker-legibility-autoapply Task 5 briefly added a tenth browsing-legend
    # pair (A auto), tipping the legend from 3 rows to 4 in BOTH modes and
    # moving idle 16 -> 17 / editing 21 -> 22. drop-autoapply-debounce-seed
    # Task 1 removed that pair (auto-apply itself is gone — see case a below)
    # and put the arithmetic back where it was: idle 17 -> 16, editing 22 -> 21.
    # picker-responsiveness-and-layout Task 6 grows the seed zone itself by one
    # row (2 -> 3 colour-block rows, so the hex can move off the block's right
    # side and into its own centre — see __tcz_thp_seedzone), moving idle
    # 16 -> 17 and editing 21 -> 22 again — same NEW numbers as Task 5's, but
    # for an unrelated reason (a wider seed zone, not a legend pair), so this
    # is not a re-revert.
    # Both names are read directly by the frame proof, which derives its own
    # WIN from them rather than restating a literal — a wrong value here used
    # to keep the whole gate green while the frame overflowed the popup and
    # scrolled its own top border away.
    set -l STATIC_IDLE 17
    set -l STATIC_EDIT 22
    set -l dims (stty size 2>/dev/null | string split ' ')
    set -l rows 26
    set -l cols (math "$IW + 2")       # the loop reads the real width
    test (count $dims) -ge 1; and test -n "$dims[1]"; and set rows $dims[1]
    # The picker always OPENS idle (editing is 0 above, before this block runs),
    # so the initial WIN (what the first, idle draw actually uses) is computed
    # from STATIC_IDLE — the same value the b/enter/esc arms below fall back to
    # when they leave edit mode.
    set -l WIN (math "$rows - $STATIC_IDLE")
    # BEGIN floor-check
    # The OPEN-TIME ADMISSION gate must guard the STRICTER of the two modes,
    # not the one the picker happens to open in: gating on STATIC_IDLE alone
    # admits rows 19-20 (idle's WIN is a comfortable 3-4 there), but the first
    # b press recomputes WIN against STATIC_EDIT and goes NEGATIVE — the
    # windowed list draws zero rows and no padding branch can help (both the
    # window count and the padding delta come out negative too), so the frame
    # collapses to exactly the STATIC_EDIT row count regardless of how far
    # under it rows falls, overflowing a 19- or 20-row popup and scrolling its
    # own top border away — the exact defect this task's own brief names.
    # Checking the floor against STATIC_EDIT instead guarantees the frame
    # fits in BOTH modes before the picker ever opens, and costs nothing: it
    # restored the pre-Task-3 admission threshold EXACTLY (rows >= 24, since
    # STATIC_EDIT 21 is what the single STATIC constant used to be) — Task 5's
    # extra legend row briefly moved STATIC_EDIT 21 -> 22 (floor 25), and
    # drop-autoapply-debounce-seed Task 1 reverted it back to 21, so the floor
    # was 24 again. picker-responsiveness-and-layout Task 6 grows STATIC_EDIT
    # 21 -> 22 for an unrelated reason (a third seed-block row, not a legend
    # pair), moving the floor to 25 rows once more.
    if test (math "$rows - $STATIC_EDIT") -lt 3
        # Too short to draw a usable list in either mode. Say so plainly
        # rather than rendering a frame that overflows and scrolls its own
        # top border away.
        printf '\e[2J\e[H tmux-lives: window too short for the theme picker\n (needs %s rows, has %s)\n' (math "$STATIC_EDIT + 3") $rows
        stty $saved 2>/dev/null
        return 0
    end
    # END floor-check
    set -l BORDER (__tcz_theme border)
    set -l BRAND (__tcz_theme brand)
    set -l KEY (__tcz_theme key)
    set -l MUTED (__tcz_theme muted)
    set -l SELBG (__tcz_theme sel-bg)
    set -l RST (__tcz_theme reset)
    set -l host (__tcz_hostname)
    set -l sf 0
    __tcz_thp_shellfish; and set sf 1
    set -l chiptitle ''
    if test $sf -eq 1
        set -l cursess (tmux display-message -p '#{session_name}' 2>/dev/null)
        test -n "$cursess"; and set chiptitle (__tcz_session_title $cursess)
    end
    set -l note ''
    set -l flashfield ''
    # picker-seed-section Task 6 fix round 1: a batch reload/reanchor is owed
    # whenever a live channel edit has happened but the picker hasn't yet
    # settled. This is DELIBERATELY separate from $flashfield — flashfield is
    # a purely cosmetic highlight flag (its only consumer, __tcz_thp_seedrow,
    # was unreferenced since Task 3 and deleted outright in
    # picker-legibility-autoapply Task 6) that several OTHER arms clear on
    # their own unrelated keypresses (m/z/tab) with no idea it also carries a
    # recompute obligation. Coupling the two meant those arms silently
    # cancelled a pending batch. seeddirty is cleared ONLY where it is
    # consumed, in the settle block below.
    set -l seeddirty 0
    stty -icanon -echo min 1 time 0
    printf '\e[?25l\e[2J'
    # The screen was just cleared, so the emitter's model of it is stale by
    # definition. Force the first paint to be whole.
    set -e __tcz_pe_prev
    set -g __tcz_pe_force 1
    set -l apply ''
    # Set instead of $apply when the save action is "the current row" but its
    # recipe resolves to no catalog name (anch_name empty — exactly what a
    # rolled theme, Task 8, produces): $apply can't carry a name, so this flag
    # tells the post-loop save block to write the five universals directly.
    set -l apply_unnamed 0
    function __tcz_thp_apply_now --no-scope-shadowing --description 'apply whatever the cursor is currently on, live — the exact body case a runs. A scheme/off row previews its own recipe; the current row re-previews its own frozen snapshot. Always followed by a __tcz_recolor tab emit.'
        if test $focus = state
            if test $sel2 -eq 0
                __tcz_thp_apply_and_recolor "$seed" $anch_theme $anch_lspan $anch_peakc $anch_peakpos $anch_arr
                set previewed 2
                # "previewing" dropped and "revert" -> "undo": the v6 mode+
                # arrangement pair (up to "complementary"+"accent"/"bright"/
                # "centre") runs long enough that the old wording overflowed
                # IW=50 in 42 of 42 catalog rows, not just a worst case —
                # measured, not assumed. This exact wording is the one
                # measured to fit at 50 in all 42; "(live)" still carries the
                # not-yet-saved meaning "previewing" used to.
                set note "● $anch_theme $anch_arr (live) — ⏎ save · esc undo"
            else
                __tcz_thp_apply_and_recolor "$seed" off 0.55 0.11 0.50 deep
                set previewed 1
                # "revert" -> "undo" only, for consistency with the other two
                # notes below — "off" alone never overflowed IW.
                set note "● previewing off — ⏎ save · esc undo"
            end
        else if test $focus = roll
            # Task 8: a rolled recipe never sits in $recipes (it is not a
            # catalog row), so it is read back out of $rollhist instead —
            # same split idiom the scheme-list branch below uses on $recipes.
            set -l rf (string split '|' -- $rollhist[$rollat])
            if test (count $rf) -eq 5
                __tcz_thp_apply_and_recolor "$seed" $rf[1] $rf[2] $rf[3] $rf[4] $rf[5]
                set previewed 1
                set note "● roll $rollat/"(count $rollhist)" (live) — ⏎ save · esc undo"
            end
        else
            set -l pi (math $sel + 1)
            set -l rc (string split '|' -- $recipes[$pi])
            __tcz_thp_apply_and_recolor "$seed" $rc[1] $rc[2] $rc[3] $rc[4] $rc[5]
            set previewed 1
            # "previewing" dropped: the longest catalog NAME ("complementary
            # bright") overflowed IW=50 in 14 of 42 rows; measured fit at 45
            # in all 42 once dropped. "revert" -> "undo" for consistency.
            set note "● $toks[$pi] — ⏎ save · esc undo"
        end
    end
    while true
        # BEGIN size-follow
        # A client that shrinks under the open popup shrinks it too, dropping its top rows: read the
        # tty every pass and repaint whole at a new size.
        set -l sz (__tcz_tty_size)
        if set -q sz[1]; and test "$sz" != "$rows $cols"
            set rows $sz[1]; set cols $sz[2]
            set WIN (math "$rows - $STATIC_IDLE")
            test "$editing" = 1; and set WIN (math "$rows - $STATIC_EDIT")
            set -g __tcz_pe_force 1
        end
        # END size-follow
        if test (math "$rows - $STATIC_EDIT") -lt 3; or test $cols -lt (math "$IW + 2")
            # Too small for the frame: the open-time message instead, polled so growth repaints without
            # a key. Only Esc/q acts, closing the normal way: a live preview is reverted first.
            set -l msg ' tmux-lives: window too short for the theme picker' " (needs "(math "$STATIC_EDIT + 3")" rows, has $rows)"
            test $cols -lt (math "$IW + 2"); and set msg ' tmux-lives: window too narrow for the theme picker' " (needs "(math "$IW + 2")" columns, has $cols)"
            test $rows -lt 2; and set msg $msg[1]
            set -l out
            for l in $msg
                set -a out (__tcz_popup_truncate "$l" $cols)
            end
            __tcz_popup_emit $out
            stty min 0 time 5 2>/dev/null
            set -l k (__tcz_popup_readkey timeout)
            stty min 1 time 0 2>/dev/null
            test "$k" = cancel; or continue
            if test $previewed -ne 0; or test "$seed" != "$anch_seed"
                __tcz_thp_apply_and_recolor "$anch_seed"
            end
            break
        end
        # BEGIN stale-derive
        # Staleness is derived, not tracked — see $stripseed's declaration.
        set seeddirty 0
        test "$seed" != "$stripseed"; and set seeddirty 1
        # END stale-derive
        # cursor row palette — two lists, two lookups. focus=list: sel is
        # LINEAR 0..n-1 into $pals/$fgs/$tabsfgs (1-indexed, so capture sel+1
        # into a var FIRST — a math() expression written directly inside a
        # quoted subscript is a fish "Invalid index value" ERROR, not a valid
        # index). focus=state: sel2 selects within the second list — 0 =
        # current (the anchor snapshot; an EMPTY anchpal, e.g. the persisted
        # theme was off/no-seed, falls through to the legacy branch), 1 = off
        # (legacy colors).
        set -l curpal ''
        set -l curfg '#f5f5f5'
        set -l curtabsfg '#f5f5f5'
        if test $focus = state
            # second list: sel2 0 = current (the anchor snapshot), 1 = off (legacy colors)
            if test $sel2 -eq 0; and test -n "$anchpal"
                set curpal $anchpal
                set curfg $anchfg
                set curtabsfg $anchtabsfg
            else
                set -l lb "$legacy"
                test -n "$lb"; or set lb '#444444'
                set curpal "$lb #6b6b6b #6b6b6b #6b6b6b #9a9a9a #444444 #d3d8d0"
                set curfg '#f5f5f5'
            end
        else if test $focus = roll
            # Task 8 review fix: roll history has its own PRE-COMPUTED
            # palette/fg arrays (rollpals/rollfgs/rolltabsfgs, pushed in
            # lockstep with $rollhist by case z below) -- the same
            # batch-once-index-many convention $pals/$fgs/$tabsfgs already
            # use, so stepping rollat costs one array index, not a render
            # call. Without this branch the preview bar and tab chip kept
            # showing whatever the SCHEME list's cursor last rendered while
            # the note line claimed "roll N/M" -- wrong data next to a label
            # asserting otherwise, in the one interaction the feature exists
            # for.
            set curpal $rollpals[$rollat]
            set -l cf $rollfgs[$rollat]
            test -n "$cf"; and set curfg $cf
            set curtabsfg "$rolltabsfgs[$rollat]"
        else
            set -l pi (math $sel + 1)
            set curpal $pals[$pi]
            set -l cf $fgs[$pi]
            test -n "$cf"; and set curfg $cf
            set curtabsfg "$tabsfgs[$pi]"
        end
        set -l ptoks (string split ' ' -- $curpal)
        set -l curtabs "$ptoks[3]"
        # staticcache: the cursor identity that picked $curpal/$curfg/$curtabs/
        # $curtabsfg above -- both lists share it (focus disambiguates which of
        # sel/sel2 is live), so the SAME key caches both the tab chip and the
        # preview bar. NOT just $sel: the second list (current/off) has its own
        # cursor sel2, independent of the scheme lists sel (see the if/else
        # above) -- a key of $sel alone would let a current<->off move (which
        # changes curpal) hit a stale cache slot keyed only by whatever $sel
        # happened to be left at. Fix round 2 review finding: a bare $rollat
        # is NOT safe here once the 12-entry cap is in play -- $rollat PINS
        # at 12 forever after the cap engages, while the CONTENT at index 12
        # keeps changing with every further roll, and __tcz_thp_cacheclear
        # (the memo's ONLY invalidation point) is never called from case z,
        # so a bare $rollat key would replay the 12th roll's render forever
        # after the 13th. $rollids[$rollat] is a STABLE, NEVER-REUSED id
        # instead -- two different rolls can never collide on it even after
        # one evicts the other, and stepping back to a SURVIVING entry still
        # yields the SAME id (a real cache hit), since eviction drops
        # entries off the front without renumbering the ones that remain.
        set -l rollkey 0
        test $focus = roll; and set rollkey $rollids[$rollat]
        set -l curidx "$focus"_"$sel"_"$sel2"_"$rollkey"
        set -l B1 (printf '\e[1m')
        set -l B0 (printf '\e[22m')
        # NB: fish does NOT interpret \e inside quoted strings (only printf does) —
        # the bold SGRs must be printf-captured vars, never "\e[1m" literals.
        set -l lines
        set -a lines $BORDER"╭─ $B1"$BRAND"theme$B0"$BORDER" ─ preview "(string repeat -n (math "$IW - 18") ─)"╮"$RST
        # capture-then-quote: __tcz_thp_tabstrip prints NOTHING when non-ShellFish (the
        # common case) — a zero-output command substitution used as a bare argument
        # VANISHES from the arg list, so __tcz_thp_ln would silently get 3 args
        # instead of 4 (content=$IW, w=$BORDER, ...) and spray math/test errors into
        # the popup on every redraw. Capture into a var first, then quote it.
        set -l chip (__tcz_thp_tabstrip "$curtabs" "$curtabsfg" "$chiptitle" $IW $curidx)
        set -a lines (__tcz_thp_ln "$chip" $IW $BORDER $RST)
        set -a lines (__tcz_thp_ln (__tcz_thp_preview "$curpal" "$curfg" "$host" Monitoring $IW $curidx) $IW $BORDER $RST)
        # picker-legibility-autoapply Task 3: the seed is a MODE-DEPENDENT
        # section — 4 rows idle (zsep + 3-row colour block, hex now centred
        # INSIDE the block itself with the hue/L/C readout beside it —
        # picker-responsiveness-and-layout Task 6), 9 rows editing (the same
        # 4 + a blank + the 3 R/G/B sliders + a blank) — see
        # __tcz_thp_seedzone. This call passes
        # the live editing/chan state (picker-seed-section Task 4's wiring).
        # hue/L/C and r/g/b are recomputed from $seed every redraw (in-process
        # fish math, no subprocess spawn) — the point in doing this is that the edit-mode
        # flip needs no extra plumbing here, and that holds: a ←→ channel
        # move (below) mutates $seed itself, and this block picks it up on
        # the very next redraw. The zone arrives already framed (zsep +
        # __tcz_thp_ln rows), so it is appended to lines verbatim — wrapping
        # it in __tcz_thp_ln again would double the border.
        set -l seedm (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- "$seed")
        set -l seedr 0
        set -l seedg 0
        set -l seedb 0
        if test (count $seedm) -eq 3
            set seedr (math "0x$seedm[1]")
            set seedg (math "0x$seedm[2]")
            set seedb (math "0x$seedm[3]")
        end
        set -l seedrgb01 (__tmux_lives_hex_to_rgb01 $seed)
        set -l seedoklch (__tmux_lives_rgb_to_oklch $seedrgb01[1] $seedrgb01[2] $seedrgb01[3])
        set -l seedro (printf '%.0f %.2f %.3f' $seedoklch[3] $seedoklch[1] $seedoklch[2])
        set -l seedrop (string split ' ' -- "$seedro")
        # staticcache: editing/chan plus the parsed r/g/b fully determine the
        # zone's content (hue/L/C are pure functions of r/g/b; a non-hex seed
        # renders identically for every non-hex value, and always parses to
        # r=g=b=0 above, so those collapse to one cache slot too, matching the
        # uncached builder's own blank-block fallback).
        set -l seedkey "$editing"_"$chan"_"$seedr"_"$seedg"_"$seedb"
        set -a lines (__tcz_thp_seedzone $IW "$seed" "$seedrop[1]" "$seedrop[2]" "$seedrop[3]" $editing $chan $seedr $seedg $seedb $seedkey)
        # Windowed scrolling list: only the SCHEME rows scroll; the second list
        # (current + off) is pinned below, always drawn. sel can never exceed
        # n-1 (vismap clamps it there), so the window anchor no longer needs a
        # clamp for an off/anchor cursor position — that clamp is dead, removed.
        # The frame is STATIC_IDLE (17) or STATIC_EDIT (22) static rows
        # (border/chip/preview/seed-zone[4-or-9 rows, mode-dependent, already
        # includes its own zsep]/schemes-zsep/second-list-zsep/current/off/
        # blank-zsep/legend×3/note/
        # bottom-border) + WIN scheme rows = rows (the popup's own reported
        # height, see STATIC_IDLE/STATIC_EDIT above).
        # Virtual rows = schemes, 1:1 — under colour ordering the header would sit
        # between an arbitrary interleaved pair, so it was dropped (the More
        # Schemes header and its +1 offset are gone). sel indexes SCHEMES and
        # nothing else, so vismap needs no change: there is no boundary to step
        # over any more.
        set -l vtotal $n
        set -l vsel $sel
        set -l win (__tcz_thp_window $vsel $vtotal $WIN)
        set -l ws (string split ' ' $win)
        set -l start $ws[1]
        set -l count $ws[2]
        # Bare `schemes`: the subtitle and the scroll-position overflow counts are
        # gone at the user request. KNOWN COST, accepted: those counts were the only
        # cue that the list scrolls at all. It still scrolls; you just cannot see how much.
        set -a lines (__tcz_thp_zsep $IW schemes $BORDER $RST)
        if test $count -gt 0
            for i in (seq $start (math $start + $count - 1))
                set -l si $i
                set -l idx (math $si + 1)
                set -l selflag 0
                test $focus = list; and test $si -eq $sel; and set selflag 1
                set -l curflag 0
                test "$recipes[$idx]" = "$anch_theme|$anch_lspan|$anch_peakc|$anch_peakpos|$anch_arr"; and set curflag 1
                set -l row (__tcz_thp_row "$pals[$idx]" $toks[$idx] $selflag $curflag $idx $seeddirty)
                if test $selflag -eq 1
                    # Pad to $IW BEFORE wrapping in SELBG: __tcz_thp_ln pads to the
                    # frame width AFTER this returns, and its own padstr carries no
                    # color, so the band used to stop at the end of the name with
                    # bare spaces between it and the right border. Padding here first
                    # means __tcz_thp_ln's own pad comes out to 0 and adds nothing
                    # unstyled — the band reaches the last inner column instead.
                    set -l rowpad (math "$IW - "(string length --visible -- (__tcz_strip_sgr "$row")))
                    test $rowpad -lt 0; and set rowpad 0
                    set -l rowpadstr (string repeat -n $rowpad ' ')
                    set row (string replace -a -- "$RST" "$RST$SELBG" "$row")
                    set row "$SELBG$row$rowpadstr$RST"
                end
                set -a lines (__tcz_thp_ln "$row" $IW $BORDER $RST)
            end
        end
        # WIN is derived from the popup's own height and mode (see
        # STATIC_IDLE/STATIC_EDIT/rows above), so
        # it routinely exceeds the list — __tcz_thp_window returns "0 <total>" (fewer
        # than WIN rows) whenever total <= WIN, and the loop above then draws fewer
        # than WIN rows with nothing to fill the rest. Pad with blank framed rows so
        # the frame always ends exactly at the popup's bottom, not short of it.
        set -l winpad (math "$WIN - $count")
        if test $winpad -gt 0
            for i in (seq 1 $winpad)
                set -a lines (__tcz_thp_ln '' $IW $BORDER $RST)
            end
        end
        # ── second list: the current theme and off. Untitled: no word covers both,
        # and the user would rather have none than a bad one. ⇥ moves the cursor here.
        # `current` is lit only while the persisted theme really is what is applied
        # (spec §6: no preview in effect, OR the preview in effect is the current
        # row's own recipe).
        set -l islive 1
        test $previewed -eq 1; and set islive 0
        # A previewed-but-uncommitted seed (b/hexentry, no `a` yet) also diverges
        # from what's persisted, regardless of $previewed — the row it's drawn
        # against (via __tcz_thp_reanchor) already tracks the new seed, so the
        # label would otherwise claim live for a bar that is not actually saved.
        test "$seed" != "$anch_seed"; and set islive 0
        # Previewing the off row IS "the current row's own recipe" when the
        # persisted theme really is off — off has no recipe to diverge on, so
        # that preview and the current row render identically.
        if test $previewed -eq 1; and test "$anch_theme" = off; and test $focus = state; and test $sel2 -eq 1
            set islive 1
        end
        set -a lines (__tcz_thp_zsep $IW '' $BORDER $RST)
        set -l curflag2 0
        test $focus = state; and test $sel2 -eq 0; and set curflag2 1
        set -l anchcells (__tcz_thp_band "$legacy" band)
        test -n "$anchpal"; and set anchcells (__tcz_thp_cells "$anchpal" anchcells)
        # The state row names the CATALOG ENTRY (e.g. "mono deep"), not the bare
        # scheme name (e.g. "mono") — several catalog rows share a scheme, so
        # the row whose whole job is "what do I have" would otherwise be
        # ambiguous about lspan/peakc/peakpos/arrangement. Look up the entry
        # whose recipe matches the anchor within the CURRENTLY LOADED list
        # (collapsing/expanding can drop it out of view — see anch_name in
        # __tcz_thp_init for the separate full-catalog lookup the save path
        # uses instead); fall back to the bare scheme name when nothing
        # matches (e.g. a rolled or CLI-only recipe with no catalog row at all).
        set -l anchname $anch_theme
        set -l anchrecipe "$anch_theme|$anch_lspan|$anch_peakc|$anch_peakpos|$anch_arr"
        set -l ari (contains -i -- "$anchrecipe" $recipes)
        test -n "$ari"; and set anchname $toks[$ari]
        # staticcache: "cur_"/"off_" prefixes below are load-bearing, not
        # decorative -- browsing the scheme list (focus=list) drives BOTH
        # curflag2=0 and offflag=0 at once, and islive is frequently 0 too, so
        # a bare "<selected>_<live>" key ("0_0") would be shared by this row
        # and the off row despite different content; see __tcz_thp_staterow.
        set -l currow (__tcz_thp_staterow $IW "$anchcells" "$anchname" current $curflag2 $islive "cur_$curflag2"_"$islive")
        if test $curflag2 -eq 1
            # See the scheme-row band comment above: pad to $IW before wrapping so
            # __tcz_thp_ln's own pad comes out to 0 and the band reaches the right
            # border. __tcz_thp_staterow already fills $IW on its own, so rowpad is
            # normally 0 here — kept generic rather than assumed, so a future
            # staterow change can't silently reopen this gap.
            set -l rowpad (math "$IW - "(string length --visible -- (__tcz_strip_sgr "$currow")))
            test $rowpad -lt 0; and set rowpad 0
            set -l rowpadstr (string repeat -n $rowpad ' ')
            set currow (string replace -a -- "$RST" "$RST$SELBG" "$currow")
            set currow "$SELBG$currow$rowpadstr$RST"
        end
        set -a lines (__tcz_thp_ln "$currow" $IW $BORDER $RST)
        set -l offflag 0
        test $focus = state; and test $sel2 -eq 1; and set offflag 1
        set -l offrow (__tcz_thp_staterow $IW (__tcz_thp_band "$legacy" band) 'legacy look' off $offflag 0 "off_$offflag")
        if test $offflag -eq 1
            set -l rowpad (math "$IW - "(string length --visible -- (__tcz_strip_sgr "$offrow")))
            test $rowpad -lt 0; and set rowpad 0
            set -l rowpadstr (string repeat -n $rowpad ' ')
            set offrow (string replace -a -- "$RST" "$RST$SELBG" "$offrow")
            set offrow "$SELBG$offrow$rowpadstr$RST"
        end
        set -a lines (__tcz_thp_ln "$offrow" $IW $BORDER $RST)
        set -a lines (__tcz_thp_zsep $IW '' $BORDER $RST)
        # The legend follows $editing: idle advertises the browsing keys,
        # editing advertises the seed-editing keys instead — a STATIC footer
        # was the actual "⏎ closes the picker" bug (case enter already gated
        # on $editing correctly), since it kept naming save/close and never
        # the channel/adjust/hex keys while editing. Both branches must cost
        # the SAME row count: STATIC_IDLE/STATIC_EDIT (Task 3) each bake in a
        # fixed legend height, so a legend that grows or shrinks per mode
        # silently breaks the frame's total row count. The editing set is
        # only 5 pairs (2 rows via __tcz_thp_leg) — padded with blank framed
        # rows rather than invented pairs. picker-legibility-autoapply Task 5
        # briefly added `A auto` as the browsing legend's tenth pair AT COLS=3
        # (measured: 9 pairs render 3 rows at cols=3, 10 render 4 — the tenth
        # spilled into a partial row), which grew idle 3 -> 4 rows and padded
        # editing's own blank rows 1 -> 2 to match. drop-autoapply-debounce-seed
        # Task 1 removed auto-apply and that pair with it, so browsing was
        # back to 9 pairs / 3 rows and editing's pad was back to 1 blank row.
        # legibility-floors-and-scheme-ordering Task 8 review: `o`/`order`
        # (Task 7's colour-ordering toggle, dispatched but never advertised)
        # is a TENTH browsing pair added WITHOUT repeating that cost — cols=3
        # was never the only option, and widening to cols=4 fits 10 pairs
        # into the SAME 3 rows (measured: 49 of the 50 available visible
        # columns, one to spare, no description shortened), so
        # STATIC_IDLE/STATIC_EDIT and editing's own pad stay untouched. The
        # editing legend below is a separate call with its own pair count and
        # width — deliberately NOT touched by this.
        # mono-only picker toggle (Task 2): `M`/`mono` is an ELEVENTH browsing
        # pair, appended the same way `o`/`order` was — measured (not assumed)
        # to still fit at cols=4: 11 pairs render 3 rows (ceil(11/4)), max row
        # width 49 of 50 visible columns, so STATIC_IDLE/STATIC_EDIT again stay
        # untouched. The pair is static text advertising the KEY, not the
        # current mono_only VALUE, so the existing "--cachekey=$editing" is
        # still the whole cache identity — nothing here is seed/state-derived.
        if test "$editing" = 1
            set leglines (__tcz_thp_leg 3 '↑↓' channel '←→' adjust t 'type hex' a schemes '⏎' apply esc revert "--cachekey=$editing")
            set -a leglines ''
        else
            set leglines (__tcz_thp_leg 4 '↑↓' move '⇞⇟' page b seed  m curated z roll '⇥' current/off  a apply '⏎' save esc close  o order  M mono "--cachekey=$editing")
        end
        for lline in $leglines
            set -a lines (__tcz_thp_ln "$lline" $IW $BORDER $RST)
        end
        # I1 fix: __tcz_thp_ln pads short content but never truncates long
        # content, so a note whose visible width (leading space included)
        # exceeds $IW would push the printed row past the popup's width and
        # wrap, scrolling the top border off-screen. $note is free text
        # (catalog names vary in length; a future wording tweak could
        # push any of these over again) — truncating HERE, at the one draw
        # site, makes an overlong note structurally incapable of overflowing
        # the frame regardless of what text ever lands in $note. Capture into
        # a var and interpolate quoted: __tcz_popup_truncate on already-short
        # content returns it unchanged via `echo --`, but a would-be-empty
        # result used as a bare argument VANISHES from the arg list rather
        # than passing through as an empty string, which has broken real
        # printf calls in this file before.
        set -l noterow (__tcz_popup_truncate " $MUTED$note$RST" $IW)
        set -a lines (__tcz_thp_ln "$noterow" $IW $BORDER $RST)
        set -a lines $BORDER"╰"(string repeat -n $IW ─)"╯"$RST
        # Differential paint: only the rows that changed go out (~851 bytes
        # instead of ~12,697 — 851 is the real wire byte count, see
        # __tcz_popup_emit's own docstring for why the design doc's original
        # 747 undercounts it). __tcz_popup_emit falls back to the whole frame
        # when forced or when the height changes.
        __tcz_popup_emit $lines
        set -l tok
        if test -n "$flashfield"; or test "$__tcz_pe_partial" = 1
            # flash active, and/or a batch reload is owed: wait up to ~0.7s
            # (drop-autoapply-debounce-seed Task 2 — was ~0.5s; the user
            # asked to debounce the seed harder, past a mid-adjustment
            # hesitation but short enough that a deliberate stop still reads
            # as answered); on timeout clear the flash and/or run the owed
            # batch. A real key is handled exactly like the blocking read.
            # seeddirty must be checked here TOO (not just flashfield) —
            # picker-seed-section Task 6 fix round 1: m/z/tab clear
            # flashfield on their own unrelated keypresses, and if this
            # branch were gated on flashfield alone, clearing it would also
            # stop the timed poll from ever running again, so a batch left
            # owed after one of those arms would never fire — the picker
            # falls to a plain blocking read instead and the deferred
            # catch-up is silently lost until the next seed edit (or never,
            # if none comes).
            stty min 0 time 7 2>/dev/null
            set tok (__tcz_popup_readkey timeout)
            stty min 1 time 0 2>/dev/null
            if test "$tok" = timeout
                set flashfield ''
                # BEGIN self-heal
                # A partial paint means our model of the screen is only as good
                # as the assumption that nothing else touched it. A resize, a
                # redraw from underneath, or a dropped byte would leave a stale
                # mix that no later partial paint corrects — later frames only
                # touch rows that changed since the stale one. Input has now
                # settled, so a whole repaint costs nothing anybody is waiting
                # on. What terminates this is BELT AND BRACES, not one thing:
                # the partial flag is cleared HERE, directly, and it is cleared
                # AGAIN as a side effect of the forced full paint this triggers
                # (the emitter's own force branch always clears it). Verified by
                # trace, not just by design — removing either clear alone still
                # terminates, because the other one covers it; only removing
                # BOTH loops, into a permanent ~0.7s full-repaint cycle. Once
                # cleared (by whichever), the next iteration has no flash, no
                # batch and no partial paint outstanding, so it drops to a
                # normal blocking read. One heal per scroll burst.
                if test "$__tcz_pe_partial" = 1
                    set -g __tcz_pe_force 1
                    set -g __tcz_pe_partial 0
                end
                # END self-heal
                continue
            end
        else
            set tok (__tcz_popup_readkey)
        end
        switch $tok
            case up down pgup pgdn
                if test "$editing" = 1
                    # Edit mode: ↑↓ pick the R/G/B channel; there is no list to
                    # page here, so pgup/pgdn are ignored while editing.
                    switch $tok
                        case up
                            test $chan -gt 1; and set chan (math $chan - 1)
                        case down
                            test $chan -lt 3; and set chan (math $chan + 1)
                    end
                    # Drain queued autorepeat the same way the non-editing
                    # branch below does, and for the same reason: without
                    # this, every autorepeat byte gets its own full-frame
                    # rebuild, and chan clamps at 1-3 after two steps -- read
                    # live as "jerk a couple times and then go dark until you
                    # let go". Swallow without counting; re-assert non-
                    # blocking INSIDE the loop (readkey's CSI branch leaves
                    # the tty blocking on return, and a drain read after it
                    # hangs -- hit for real once). Do not escalate the poll
                    # timeout here: the loop only breaks on a poll timeout,
                    # so a longer wait would never time out while autorepeat
                    # keeps arriving faster than it (see the non-editing
                    # drain's own comment for the measured cost of that).
                    while true
                        stty min 0 time 0 2>/dev/null
                        set -l k2 (__tcz_popup_readkey)
                        switch "$k2"
                            case up down
                            case '*'; break
                        end
                    end
                    stty min 1 time 0 2>/dev/null
                else
                    # Drain, then move ONE row. The drain is what prevents the original
                    # defect — an unbounded redraw backlog that kept scrolling for seconds
                    # after release — but it must not COUNT what it swallows. Re-assert
                    # non-blocking INSIDE the loop: readkey's CSI branch leaves the tty
                    # blocking on return, and a drain read after it hangs (hit for real once).
                    set -l steps 0
                    switch $tok
                        case up;   set steps -1
                        case down; set steps 1
                        case pgup; set steps (math "0 - $WIN")
                        case pgdn; set steps $WIN
                    end
                    set -l gap 0
                    while true
                        stty min 0 time $gap 2>/dev/null
                        set -l k2 (__tcz_popup_readkey)
                        switch "$k2"
                            # SWALLOW queued autorepeats without counting them. Summing the
                            # burst (the 2026-07-29 form) moved many rows per redraw, so the
                            # intermediate positions were never drawn and release landed on
                            # the accumulated total rather than the last row you saw. One row
                            # per render cycle instead: a held key scrolls at whatever rate
                            # the terminal can actually paint, and release stops where it is.
                            # NB do not escalate `gap` here: the loop only breaks on a POLL
                            # TIMEOUT, so a gap=1 (~100ms) wait never times out while
                            # autorepeat keeps delivering faster than that — no redraw, no
                            # movement, until release, when exactly one row applies (measured:
                            # 2 rows moved in 2s of holding, at a 61ms redraw cost). A gap=0
                            # poll still drains whatever the terminal has already buffered, so
                            # the anti-backlog property survives without ever blocking on it.
                            case up down
                            # pages DO coalesce — discrete, not autorepeated in practice
                            case pgup; set steps (math "$steps - $WIN"); set gap 1
                            case pgdn; set steps (math "$steps + $WIN"); set gap 1
                            case '*';  break
                        end
                    end
                    stty min 1 time 0 2>/dev/null
                    if test $focus = state
                        # the second list is two rows; clamp within it
                        set sel2 (math "$sel2 + $steps")
                        test $sel2 -lt 0; and set sel2 0
                        test $sel2 -gt 1; and set sel2 1
                    else if test $focus = roll
                        # focus=roll is only reachable after a roll has
                        # happened (case z / ⇥), so $rollhist is never empty
                        # here in practice — clamp both ends anyway rather
                        # than relying on that, since ⇥ can leave and
                        # re-enter the state.
                        set rollat (math "$rollat + $steps")
                        test $rollat -lt 1; and set rollat 1
                        test $rollat -gt (count $rollhist); and set rollat (count $rollhist)
                    else
                        set -l dir down
                        test $steps -lt 0; and set dir up
                        for _i in (seq (math "abs($steps)"))
                            set sel (__tcz_thp_vismap $sel $n $dir)
                        end
                    end
                end
            # ←→ move the seed's selected R/G/B channel, but ONLY while editing —
            # outside edit mode they stay unbound, same as they were when phase
            # (their old occupant) was hidden: a different seed is the better
            # lever than a knob nobody reaches for. Coalesced the same way the
            # retired standalone sliders screen did it — a burst of autorepeat
            # collapses to one net delta rather than one delta per byte.
            case left right
                if test "$editing" = 1
                    set -l delta -8
                    test "$tok" = right; and set delta 8
                    # Drain queued autorepeat WITHOUT counting it -- same rule as the
                    # list's own ↑↓ drain and the editing-mode channel-select drain
                    # just above. The old form summed each queued key into delta
                    # (2026-08-09), so a burst applied one large jump and no
                    # intermediate value was ever drawn -- there was nothing to stop
                    # on. Swallowing instead means exactly one 8-unit step per frame:
                    # a held key steps at whatever rate the terminal can actually
                    # paint, and release stops on the last value you saw.
                    while true
                        stty min 0 time 0 2>/dev/null
                        set -l k2 (__tcz_popup_readkey)
                        switch "$k2"
                            case left right
                            case '*';   break
                        end
                    end
                    stty min 1 time 0 2>/dev/null
                    set -l names seedr seedg seedb
                    set -l vn $names[$chan]
                    set -l cur $$vn
                    set cur (math "$cur + $delta")
                    test $cur -lt 0; and set cur 0
                    test $cur -gt 255; and set cur 255
                    set $vn $cur
                    set seed (printf '#%02x%02x%02x' $seedr $seedg $seedb)
                    # drop-autoapply-debounce-seed Task 2: a channel keypress
                    # costs a redraw and NOTHING else — zero palette work.
                    # picker-seed-section Task 6 used to recompute the
                    # cursor's own scheme inline here (~40ms); the user tried
                    # that live and found it sluggish stacked on top of the
                    # redraw cost, and asked to debounce the seed entirely
                    # instead. The seed zone and preview bar need no separate
                    # repaint call: both already re-derive from $seed on
                    # every redraw (see the draw loop above), which is cheap
                    # in-process OKLCH math, not an engine call. The scheme
                    # strips (pals/fgs/tabsfgs, including the cursor's own
                    # row) stay at the OLD seed until the batch below catches
                    # up. seeddirty is what defers that batch (reload +
                    # reanchor) to the settle block below — flashfield is a
                    # separate, purely cosmetic flag that other arms (m/z/tab)
                    # clear on their own unrelated keypresses; seeddirty
                    # survives that and is cleared only once the batch it
                    # tracks actually runs, so a held key never queues more
                    # than the one deferred catch-up and the catch-up cannot
                    # be silently cancelled by an intervening keypress.
                    set flashfield seed
                end
            case m
                if test "$mono_only" = 1
                    # m collapses/expands the CATALOG's curated-14 subset — a
                    # distinction the mono grid does not have (it is a flat
                    # 36-row list outside the curated-14 mechanism entirely,
                    # per __tmux_lives_theme_mono_grid's own contract). Say so
                    # rather than silently doing nothing, or the key reads as
                    # broken instead of inapplicable.
                    set note "● m is inert in mono-only — press M to leave"
                else
                    # expand/collapse the catalog: 14 curated rows <-> all 42.
                    # Reload FIRST so $n reflects the NEW list length before the
                    # sel clamp below runs (an un-reloaded $n would clamp against
                    # the stale count). Place/mode/reset (p/P/m-M/r) are RETIRED —
                    # this m is a different key (expand), not the old mode toggle.
                    # Remember WHICH scheme the cursor is on, not its index: expanding
                    # interleaves the hidden rows between the curated ones, so a kept
                    # index lands on an unrelated scheme and you lose your place while
                    # browsing. Re-find the same row by name in the new list instead.
                    set -l keep ''
                    if test $sel -lt $n
                        # Compute the index into a VAR first. Inlining an arithmetic
                        # expression inside a quoted list subscript makes fish reject it
                        # with "Invalid index value" and spray a stack trace into the
                        # popup; a guard test greps for that shape, and it matches
                        # comments too — so do not spell the shape out even in prose.
                        set -l ki (math "$sel + 1")
                        set keep "$toks[$ki]"
                    end
                    test "$expanded" = 1; and set expanded 0; or set expanded 1
                    __tcz_thp_reload
                    set n (count $toks)
                    if test -n "$keep"
                        set -l found (contains -i -- "$keep" $toks)
                        # collapsing can drop the row entirely (it was a hidden one) —
                        # fall back to the clamp below rather than guessing a neighbour.
                        test -n "$found"; and set sel (math $found - 1)
                    end
                    set -l lastrow (math $n - 1)
                    test $lastrow -lt 0; and set lastrow 0
                    test $sel -gt $lastrow; and set sel $lastrow
                    set flashfield ''
                end
            case M
                # mono-only toggle (Task 2 of the picker feature): restrict the
                # scheme list to __tmux_lives_theme_mono_grid's 36 rows instead
                # of the v6 catalog. Reload FIRST (same discipline as m/o) so
                # $n reflects the new list length before $sel is reset. Unlike
                # m's expand/collapse, there is no "same scheme, new position"
                # to preserve here — mono-only swaps to an entirely different
                # row source, so the cursor resets to the top exactly as o's
                # colour-ordering toggle already does, for the same reason.
                test "$mono_only" = 1; and set mono_only 0; or set mono_only 1
                __tcz_thp_reload
                set n (count $toks)
                set sel 0
                fish -c 'set -U tmux_lives_theme_mono_only $argv[1]' "$mono_only" >/dev/null 2>&1
                set -l monolabel off
                test "$mono_only" = 1; and set monolabel on
                set note "● mono-only: $monolabel"
            case o
                if test "$order" = colour
                    set order catalog
                else
                    set order colour
                end
                __tcz_thp_reload
                set sel 0
                # Important 3 (final-fix-report, whole-branch review): o has no
                # editing guard and used to unconditionally reset WIN to the
                # IDLE budget -- pressing b (entering the seed editor, which
                # DOES recompute WIN against the wider STATIC_EDIT) then o
                # left WIN oversized by STATIC_EDIT - STATIC_IDLE rows for
                # every redraw after, overflowing the popup by exactly that
                # many rows. o does not change the static row count at all
                # (it only reorders the catalog and reloads it), so unlike
                # every other WIN-recomputing site in this file (b, esc,
                # enter-while-editing), it has nothing to recompute -- the
                # fix is deleting the write, not guarding it.
                fish -c 'set -U tmux_lives_theme_order $argv[1]' "$order" >/dev/null 2>&1
                set note "● order: $order"
            case b
                # Toggles the seedzone between readouts and its R/G/B sliders —
                # ignored while focus is on the second list, which has no seed
                # of its own to edit. Entering captures $editseed so esc (below)
                # has this edit session's starting point to revert to; leaving
                # via b needs no such capture — every ←→ move already commits
                # straight into $seed (see case left right), so there is
                # nothing left to "keep".
                if test $focus != state
                    if test "$editing" = 1
                        set editing 0
                        # Leaving: the zone shrinks 9 -> 4, so the window grows.
                        # WIN is read by both the draw loop and the paging
                        # dispatch (see its own declaration comment above) —
                        # recomputing it here, not adjusting $sel, is what lets
                        # __tcz_thp_window's own clamp (already called every
                        # redraw) keep the selection visible without moving it.
                        set WIN (math "$rows - $STATIC_IDLE")
                    else
                        set editing 1
                        set chan 1
                        set editseed $seed
                        # Entering: the zone grows 4 -> 9, so the window shrinks.
                        set WIN (math "$rows - $STATIC_EDIT")
                    end
                end
            case t
                # A detour within edit mode, not a separate destination: on
                # ⏎/esc __tcz_thp_hexentry just returns here, and neither it
                # nor this arm touches $editing, so it is still 1 afterward —
                # the next redraw shows the sliders again, seed and all (the
                # draw section re-derives seedr/g/b from $seed every frame,
                # so a hexentry commit is picked up with no extra plumbing).
                # Idle (editing=0) it's a no-op, symmetric with b's own gate.
                if test "$editing" = 1
                    # The hex-entry screen owns the whole terminal while it
                    # runs, and hands it back with different content. Force a
                    # whole paint on each side of the handover so neither
                    # frame diffs against the other's leftovers.
                    set -g __tcz_pe_force 1
                    __tcz_thp_hexentry
                    set -g __tcz_pe_force 1
                end
            case z
                # Task 8: z no longer jumps within the catalog — it ROLLS a
                # genuine recipe out of the full v6 space (mode x lspan x
                # peakc x peakpos x arrangement), which is not a catalog row
                # at all. __tmux_lives_theme_roll samples the MEASURED
                # acceptable ridge (peakC 0.13-0.18 x peakPos 0.3-0.85, ~95%
                # bound-1 hit rate) rather than the v6 core spec's documented
                # envelope (peakC 0.01-0.26 uniform, only 34.6%), so this
                # costs about one render, not several. The result becomes a
                # new selectable STATE (like current/off), not a cursor move —
                # ⇥ reaches it once it exists (see case tab below).
                # mono-only (Task 2): pin the sampled mode so a roll while
                # browsing the mono grid stays a mono recipe -- __tmux_lives_
                # theme_roll's own pinMode argument is a no-op (ignored, same
                # unpinned sample as before) whenever it is empty, so this is
                # the SAME call either way, not a branch.
                set -l pinmode ''
                test "$mono_only" = 1; and set pinmode mono
                set -l r (__tmux_lives_theme_roll "$seed" $pinmode)
                if test (count $r) -eq 5
                    # Review fix: render ONCE here -- a discrete action, not
                    # the per-keypress hot path -- and cache the result
                    # alongside the recipe, the same batch-once-index-many
                    # convention the catalog reload already uses for
                    # $pals/$fgs/$tabsfgs (capfg from role 6/cap, tabsfg from
                    # role 3/tabs; a guard test greps this arm for the reload
                    # call's ABSENCE, so its name is deliberately not spelled
                    # out here even in prose). Without this the cursor-row
                    # preview block had nowhere accurate to read from while
                    # browsing history with ↑↓, and fell back to whatever the
                    # SCHEME list's cursor last rendered -- wrong colours next
                    # to a note line claiming "roll N/M". Degrades to
                    # blank-but-still-pushed on a render failure (mirrors that
                    # same reload's own fallback) so the four arrays below
                    # never desynchronise from each other.
                    set -l rp (__tmux_lives_theme_render_cached $seed $r[1] $r[2] $r[3] $r[4] $r[5])
                    test (count $rp) -eq 7; or set rp "" "" "" "" "" "" ""
                    set -l capfg (__tmux_lives_contrast_fg "$rp[6]")
                    set -l tabsfg (__tmux_lives_contrast_fg "$rp[3]")
                    # Bounded history so "the second one was better" is
                    # recoverable. Session-local and deliberately not
                    # persisted: naming and saving a roll permanently is a
                    # separate, deferred feature — the user's own reason being
                    # that naming carries a commitment cost.
                    set -a rollhist (string join '|' $r)
                    set -a rollpals (string join ' ' $rp)
                    set -a rollfgs $capfg
                    set -a rolltabsfgs $tabsfg
                    # Fix round 2: a STABLE id for this entry, assigned once
                    # and never reused -- see its declaration comment above
                    # for why curidx needs this instead of $rollat once the
                    # cap is in play.
                    set -a rollids $rollnextid
                    set rollnextid (math $rollnextid + 1)
                    # Trim all FIVE arrays in lockstep -- $rollpals/_fgs/
                    # _tabsfgs/_ids must stay index-aligned with $rollhist, or
                    # a step through history reads a palette one entry off
                    # from the recipe it is supposedly previewing.
                    if test (count $rollhist) -gt 12
                        set rollhist $rollhist[2..]
                        set rollpals $rollpals[2..]
                        set rollfgs $rollfgs[2..]
                        set rolltabsfgs $rolltabsfgs[2..]
                        set rollids $rollids[2..]
                    end
                    set rollat (count $rollhist)
                    set focus roll
                    __tcz_thp_apply_and_recolor "$seed" $r[1] $r[2] $r[3] $r[4] $r[5]
                    set previewed 1
                    set note "● roll $rollat/"(count $rollhist)" — ↑↓ step back · ⏎ save · esc revert"
                end
                set flashfield ''
            case tab
                # move between THREE things now: the scheme list, the second
                # (current/off) list, and roll history once at least one roll
                # has happened this session. `c` is retired: a key meaning
                # "current" that lands on current, from which you arrow to
                # off, promises one thing and does another. ⇥ carries no such
                # claim and cycles list -> state -> roll -> list (or
                # list -> state -> list when $rollhist is still empty, since
                # there is nothing to tab into yet).
                # Ignored while editing (Task 4 review Minor, folded in here): the
                # second list has no seed of its own, and letting ⇥ through moved
                # focus to `state` while `editing` still owned ↑↓/←→ — the second
                # list's cursor drew as selected but arrows kept moving the RGB
                # channel, ⏎ exited edit mode instead of acting on the state row,
                # and b (itself focus-gated) could no longer get back. One key
                # (b) recovers it, but the fix is one line, same gate as b's own.
                if test "$editing" != 1
                    switch $focus
                        case list
                            set focus state
                        case state
                            if test (count $rollhist) -gt 0
                                set focus roll
                            else
                                set focus list
                            end
                        case roll
                            set focus list
                    end
                    set flashfield ''
                end
            # previewed: 0 none, 1 a LISTED scheme, 2 the current row. The distinction
            # matters because previewing the current row still leaves the persisted
            # theme on the bar — so `current` stays lit. It is never reset: `cancel`
            # needs it to know a revert is owed.
            case a
                if test "$editing" = 1; or test "$seeddirty" = 1
                    # `a` means "make what I am looking at correct". While
                    # editing the seed, or any time the strips are stale from
                    # a seed change, that means recompute them from the seed
                    # now showing in the colour block. Deliberately LOCAL: it
                    # touches no tmux option and emits no tab OSC, so edit
                    # mode stays entirely private, per the standing rule that
                    # configuration is cheap and adoption is explicit.
                    #
                    # This arm also CLOSES a hole. `case a` used to be
                    # ungated, so pressing it mid-slider-drag ran the full
                    # apply-preview — nine tmux options plus the tab OSC,
                    # 200-400ms, on the real bar — while you were still
                    # dialling in a colour, and the editing legend never
                    # advertised it. That is the same unasked bar contact the
                    # auto-apply feature was cancelled for. Gating on the
                    # stale flag TOO (not editing alone) matters twice: b
                    # leaves edit mode without recomputing, so without it the
                    # strips would stay dimmed with no way back short of
                    # re-entering the editor; and entering edit mode without
                    # touching a channel leaves the seed clean, which under an
                    # editing-only gate would still let `a` reach the bar.
                    __tcz_thp_seedbatch
                    # Say so. Without a note the recompute is silent, any
                    # earlier `● previewing X` stays on screen through it, and
                    # `a` reads as having done nothing.
                    set note '● schemes rebuilt for this seed'
                else
                    __tcz_thp_apply_now
                end
            case enter
                if test "$editing" = 1
                    # BEGIN enter-edit
                    # ⏎ while editing APPLIES the seed to the schemes and
                    # leaves edit mode. The two seed keys divide as: `a` is
                    # "show me what this seed does" (rebuild, stay in the
                    # editor, keep dialling); ⏎ is "this is the seed — apply
                    # it and let me out".
                    #
                    # The rebuild is the point. Every ←→ move commits straight
                    # into $seed, so there is no staged SEED to apply here —
                    # this arm used to say "nothing more to do" on exactly
                    # that reasoning, and it was wrong, because the scheme
                    # strips are DERIVED from the seed and only a reload
                    # rebuilds them. Leaving without one dropped you back into
                    # the list with every strip still built from the previous
                    # seed, rendered stale/dim, and `a` the only way back.
                    #
                    # Reanchor with it: the `current` row's frozen palette is
                    # derived from the seed too, so it goes stale in the same
                    # breath. Both calls are the pair `case a` already makes.
                    # A reload with an unchanged seed hits the knob-state
                    # cache, so pressing ⏎ without having touched a channel
                    # costs nothing.
                    #
                    # Still LOCAL: no tmux option, no tab OSC. Applying the
                    # seed to the schemes is not adopting a scheme — that
                    # stays on `a` from the list, and ⏎ from the list.
                    __tcz_thp_seedbatch
                    set editing 0
                    # The zone shrinks 9 -> 4 on the way out — see case b's own
                    # comment for why this recompute (not a $sel adjustment) is
                    # what keeps the selection visible.
                    set WIN (math "$rows - $STATIC_IDLE")
                    # END enter-edit
                else
                    if test $focus = state
                        if test $sel2 -eq 0
                            # anch_name is the catalog name the persisted recipe
                            # resolves to at open, or empty if it matches none —
                            # which a rolled theme (Task 8) will not. Handle
                            # both: a name saves through the CLI below; no name
                            # saves by writing the five universals directly.
                            if test -n "$anch_name"
                                set apply $anch_name
                            else
                                set apply_unnamed 1
                            end
                        else
                            set apply off
                        end
                    else if test $focus = roll
                        # A rolled recipe has no catalog name by construction
                        # (it was never in $recipes to begin with — see case
                        # z), so it always takes the unnamed-save path. Reuse
                        # the anchor snapshot as the CARRIER for those five
                        # fields rather than adding a second variable: nothing
                        # reads $anch_theme/etc again before the loop breaks
                        # below, and the post-loop unnamed-save call already
                        # sends exactly these five names.
                        set -l rf (string split '|' -- $rollhist[$rollat])
                        if test (count $rf) -eq 5
                            set anch_theme $rf[1]; set anch_lspan $rf[2]; set anch_peakc $rf[3]
                            set anch_peakpos $rf[4]; set anch_arr $rf[5]
                            set apply_unnamed 1
                        end
                    else
                        set -l pi (math $sel + 1)
                        # mono-only (Task 2): most of the 36 grid rows (every
                        # off-diagonal cell — see __tmux_lives_theme_mono_grid)
                        # match no row in the v6 catalog by construction, so
                        # toks[$pi] is then a grid-only compound name ("mono
                        # deep·bright") the CLI cannot resolve — see
                        # __tmux_lives_theme_catalog_name's own docstring for
                        # why a caller cannot just print <mode> <arrangement>
                        # and assume it names itself. Reverse-look up the
                        # recipe (the same lookup the CLI itself already does)
                        # to find a real catalog name when one exists (the six
                        # diagonal rows); when it does not, reuse the anchor
                        # snapshot as the carrier for the unnamed-save path —
                        # exactly what a rolled recipe (case z, above) already
                        # does. Outside mono-only, toks[$pi] IS always a real
                        # catalog name (every catalog row's own name), so nothing
                        # here changes for that path.
                        if test "$mono_only" = 1
                            set -l rc (string split '|' -- $recipes[$pi])
                            set -l cname ''
                            test (count $rc) -eq 5; and set cname (__tmux_lives_theme_catalog_name $rc[1] $rc[2] $rc[3] $rc[4] $rc[5])
                            if test -n "$cname"
                                set apply $cname
                            else if test (count $rc) -eq 5
                                set anch_theme $rc[1]; set anch_lspan $rc[2]; set anch_peakc $rc[3]
                                set anch_peakpos $rc[4]; set anch_arr $rc[5]
                                set apply_unnamed 1
                            end
                        else
                            set apply $toks[$pi]
                        end
                    end
                    break
                end
            case cancel
                if test "$editing" = 1
                    # BEGIN edit-esc
                    # Leaves edit mode only — the picker stays open. This arm
                    # never exits the read loop: esc while editing reverts the
                    # seed to what it was when edit mode was entered, it does
                    # not close the picker (contrast the plain esc/q below,
                    # which does exit and reverts all the way to $anch_seed).
                    set seed $editseed
                    set editing 0
                    # Nothing to set: staleness is derived from $stripseed, so
                    # reverting $seed automatically reports the strips fresh
                    # again IF they were built from $editseed, and still stale
                    # if an `a` during this edit rebuilt them for the seed we
                    # are now abandoning. Both are correct without a flag.
                    set note ''
                    # The zone shrinks 9 -> 4 on the way out — see case b's own
                    # comment for why this recompute (not a $sel adjustment) is
                    # what keeps the selection visible.
                    set WIN (math "$rows - $STATIC_IDLE")
                    # END edit-esc
                else
                    # Restore BOTH. Restoring the theme alone is what made this look
                    # broken: every role derives from the seed, so a correct theme
                    # rendered against a changed seed still is not what you started with.
                    if test $previewed -ne 0; or test "$seed" != "$anch_seed"
                        __tcz_thp_apply_and_recolor "$anch_seed"
                    end
                    break
                end
        end
    end
    functions -e __tcz_thp_cleanup
    functions -e __tcz_thp_init
    functions -e __tcz_thp_reload
    functions -e __tcz_thp_reanchor
    functions -e __tcz_thp_seedbatch
    functions -e __tcz_thp_hexentry
    functions -e __tcz_thp_apply_now
    set -e __tcz_thp_saved
    stty $saved
    printf '\e[?25h\e[2J\e[H'
    # Commit the seed only if it actually moved — the CLI call below re-renders
    # the fragment, and every fragment write re-sources status-right.
    if test -n "$apply"; or test $apply_unnamed -eq 1
        if test "$seed" != "$anch_seed"
            fish -c 'tmux-lives setup color $argv[1]' "$seed" >/dev/null 2>&1
        end
    end
    if test "$apply" = off
        fish -c 'tmux-lives setup theme off' >/dev/null 2>&1
    else if test -n "$apply"
        fish -c 'tmux-lives setup theme $argv[1]' "$apply" >/dev/null 2>&1
    else if test $apply_unnamed -eq 1
        # No catalog name — save the anchor's five recipe fields directly,
        # the same universals the CLI itself would set, through the same
        # config-loaded child every other universal-touching action here uses.
        fish -c 'set -U tmux_lives_theme $argv[1]; set -U tmux_lives_theme_lspan $argv[2]; set -U tmux_lives_theme_peakc $argv[3]; set -U tmux_lives_theme_peakpos $argv[4]; set -U tmux_lives_theme_arrangement $argv[5]; __tmux_lives_write_fragment; __tmux_lives_theme_apply_live' $anch_theme $anch_lspan $anch_peakc $anch_peakpos $anch_arr >/dev/null 2>&1
    end
    return 0
end

function __tcz_theme --argument-names role --description 'tl theme palette -> truecolor SGR for a named role (brand/border/title/key/muted/value/mark/flash/sel-bg/sel-fg/band/band-edge/reset)'
    switch $role
        case brand;  printf '\e[38;2;255;138;31m'
        case border; printf '\e[38;2;168;106;44m'
        case key;    printf '\e[38;2;245;207;138m'
        case muted;  printf '\e[38;2;154;138;114m'
        # section-separator titles: the brand orange pulled down ~18%. Distinct from
        # `border` (which would blend the label into the rule it sits on) and from
        # `brand` (which the top border's own `theme` title already uses).
        case title;  printf '\e[38;2;210;120;42m'
        case value;  printf '\e[38;2;111;199;184m'
        # mark: a TRUE neutral grey for the active-column rule. Intentionally neither `key`
        # (tan — the ▐ selector; sharing it read as a colour collision) nor `muted` (a WARM
        # tan-grey). The rule sits inside the swatch strip, so it must recede from the
        # colour story rather than join it; neutral grey also stays legible both ways —
        # darker than a light swatch, lighter than a dark one.
        case mark;   printf '\e[38;2;138;138;138m'
        # change-flash blue (picker configuration zone; 2026-07-17 UX request)
        case flash;  printf '\e[38;2;95;168;232m'
        case sel-bg; printf '\e[48;2;25;25;19m'     # near-black band: must read as CHROME, never as one of the scheme colors beside it (2026-07-17 picker feedback)
        case sel-fg; printf '\e[38;2;242;239;233m'
        # The chooser's band, a little lighter than a dark background, and the half-tone cell on each end of it.
        case band;      printf '\e[48;2;48;48;42m'
        case band-edge; printf '\e[48;2;44;44;38m'
        case reset;  printf '\e[0m'
    end
end

function __tcz_unquote --description 'strip ONE matched pair of surrounding quotes ("..." or '"'"'...'"'"') from argv[1]; an unmatched or purely interior quote passes through unchanged. Undoes the literal quoting a typed `claude --name "..."` leaves in the preexec-captured raw command text -- the tick'"'"'s __tcz_cmdline_name instead reads /proc argv, which never carries the shell'"'"'s quote characters, so without this the instant preexec display and the ~15s tick display visibly disagree for exactly as long as the tick takes to catch up.'
    set -l s "$argv[1]"
    set -l n (string length -- "$s")
    if test $n -ge 2
        set -l first (string sub -l 1 -- "$s")
        set -l last (string sub -s -1 -- "$s")
        if test "$first" = "$last"; and contains -- "$first" '"' "'"
            echo (string sub -s 2 -l (math $n - 2) -- "$s")
            return
        end
    end
    echo "$s"
end

function __tcz_claim --argument-names pane raw --description 'claim <pane> <raw>: instant claude rename from preexec, landing on exactly the project-slug name the next __tcz_categorize pass would produce (spec N1: no raw/task text ever reaches the tmux address, even transiently) -- so there is nothing left to flap. <raw> feeds only the display'"'"'s task half, never the tmux name. No project (<pane>'"'"'s own cwd is $HOME/tmp/etc, per __tcz_project_name'"'"'s own contract) -> do nothing at all and let the tick assign gen-N against ITS OWN fresh $others universe; inventing a gen-N here would be a second, independent generator and a route to duplicate names. NB this names from the LITERAL preexec pane cwd, while __tcz_categorize names a session from the active pane of its active WINDOW -- the two agree whenever `claude` is typed interactively (you must be focused on a pane to type in it), which is why nothing observes the difference today, but a send-keys- or run-shell-driven launch into a NON-focused pane would name the session for that pane and the next tick would rename it to the visible one: a one-pass flap, not a wrong end state.'
    test -n "$pane"; or return 0
    # Flush the shared per-pass tmux memo (tick-call-batching task 3), same
    # reasoning as __tcz_categorize's own entry flush: __tcz_main already does
    # this before dispatching here in production, but __tcz_claim is also
    # exercised directly (this file's own tests), where nothing upstream
    # flushed. Self-flushing here guarantees __tcz_owned and the claim check
    # below see fresh state regardless of caller.
    __tcz_tmux_flush
    set -l TAB (printf '\t')
    # One display-message call for both fields -- #{pane_current_path}, not
    # #{session_path} (project-from-pane-cwd design, 2026-08-19/20: the
    # session's own project source is its active pane's cwd, never the
    # session's fixed creation dir). <pane> IS the exact pane the preexec hook
    # fired in, so this needs no "active pane of the active window" logic --
    # unlike __tcz_categorize/__tcz_session_title, which resolve a SESSION to
    # its currently-active pane, this already has the pane.
    set -l info (tmux display-message -pt "$pane" "#{session_name}$TAB#{pane_current_path}" 2>/dev/null)
    test -n "$info"; or return 0
    set -l parts (string split -m 1 $TAB -- $info)
    set -l cur $parts[1]
    set -l cwd $parts[2]
    test -n "$cur"; or return 0
    __tcz_owned "$cur"; or return 0
    # @tmux_lives_name is an EXTERNAL claim (the verb here is also called "claim" --
    # unrelated, unfortunate collision) and outranks everything, exactly as
    # __tcz_categorize. tick-call-batching task 3: served from the per-pass session
    # memo, keyed by the RAW name -- a local array lookup has no -t misresolution to
    # sidestep, so this needs no __tcz_session_target even though $cur is almost
    # always still numeric here (this fires at the FIRST `claude` launch in a fresh
    # pane, before any tick has renamed it -- the live show-option call this replaces
    # was the single most likely call site in the file for the numeric -t bug).
    set -l claimed (__tcz_tmux_sess_name "$cur")
    test -z "$claimed"; or return 0
    set -l proj (__tcz_project_name "$cwd")
    test -n "$proj"; or return 0
    set -l desired (__tcz_slugify "$proj")
    set -l others
    for s in (tmux list-sessions -F '#{session_name}' 2>/dev/null)
        test "$s" != "$cur"; and set -a others $s
    end
    set desired (__tcz_unique $desired $others)
    if test "$desired" != "$cur"
        tmux rename-session -t "=$cur" -- "$desired" 2>/dev/null; or return 0
        # stamp + one silent retry (a lost stamp would freeze the name as hand-named)
        set -l stamptgt (__tcz_session_target "$desired")
        tmux set-option -t "$stamptgt" @tmux_auto_name "$desired" 2>/dev/null
        or tmux set-option -t "$stamptgt" @tmux_auto_name "$desired" 2>/dev/null
    end
    # Write the same pair __tcz_categorize would compose, so the tick has nothing left
    # to correct. No dedup guard here -- unlike the ~15s tick (where an unconditional
    # set-option forced bar redraws and caused the ShellFish cursor flicker, see
    # __tcz_set_claude_opt), this runs once per `claude` launch, so there is no
    # redraw-storm risk to guard against.
    # $raw is the preexec-captured command line AS TYPED -- for `claude --name
    # "Fix the picker lag"` that is the literal quoted text, quotes included,
    # while the tick's __tcz_cmdline_name reads /proc argv (already shell-
    # parsed, no quotes) -- so without unquoting here, the instant display
    # shows literal quotes for as long as it takes the tick to overwrite it.
    # Display only: $raw never feeds the tmux name (see $desired above).
    set -l display (__tcz_display_name claude "$proj" (__tcz_unquote "$raw"))
    tmux set-option -t (__tcz_session_target "$desired") @tmux_lives_display "$display" 2>/dev/null
end

function __tcz_tab_color --argument-names fallback --description 'effective ShellFish tab colour: the live tabs-role @option (@tmux_lives_tabs_color, set by the themed fragment) when non-empty, else <fallback> (the baked seed / legacy)'
    set -l eff (__tcz_tmux_global tabs_color)
    test -n "$eff"; and echo $eff; or echo $fallback
end

function __tcz_on_attach --argument-names pid tty color --description 'on-attach <client_pid> <client_tty> [color]: ShellFish/iTerm2 -> set bar/tab color + retitle; else re-apply the non-ShellFish baseline (iTerm2 gets the emissions but, like ShellFish, must NOT trigger the baseline re-source).'
    switch (__tcz_client_terminal $pid)
        case shellfish
            set -l eff (__tcz_tab_color "$color")
            __tcz_emit_barcolor $tty $eff
            __tcz_emit_set $tty color $eff
            __tcz_retitle
        case iterm2
            set -l eff (__tcz_tab_color "$color")
            __tcz_emit_itermtab $tty $eff
            __tcz_emit_set $tty color $eff
            __tcz_retitle
        case '*'
            # Baseline path default mirrors __tmux_lives_baseline_path in conf.d/tmux-lives-install.fish — keep in sync.
            set -l baseline (set -q tmux_lives_baseline_conf; and echo $tmux_lives_baseline_conf; or echo "$HOME/.tmux-lives.conf")
            test -e $baseline; and tmux source-file $baseline 2>/dev/null
    end
    return 0
end

function __tcz_recolor --argument-names color mode --description 'emit the ShellFish bar-color / iTerm2 tab-color OSC to attached clients of either kind. mode=dedup emits only when the color changed for that tty; else force. Updates the per-tty cache on emit (the cache stores the resolved color, terminal-agnostic — shared by both kinds).'
    set color (__tcz_tab_color "$color")
    test -n "$color"; or return 0
    set -l TAB (printf '\t')
    # tick-call-batching task 5: served from the shared per-pass client memo
    # (__tcz_tmux_clients) instead of its own list-clients call -- see that
    # function's docstring for why it loads lazily rather than up front.
    for line in (__tcz_tmux_clients)
        set -l parts (string split $TAB -- $line)
        set -l pid $parts[1]
        set -l tty $parts[2]
        test -n "$tty"; or continue
        switch (__tcz_client_terminal $pid)
            case shellfish
                set -l cached (__tcz_emit_get $tty color)
                test "$mode" = dedup; and test "$color" = "$cached"; and continue
                __tcz_emit_barcolor $tty $color
                __tcz_emit_set $tty color $color
            case iterm2
                set -l cached (__tcz_emit_get $tty color)
                test "$mode" = dedup; and test "$color" = "$cached"; and continue
                __tcz_emit_itermtab $tty $color
                __tcz_emit_set $tty color $color
            case '*'
                continue
        end
    end
end

function __tcz_heal_due --argument-names now --description 'true (rc0) when the color-only backstop is due: @tmux_lives_heal_interval>0 and now>=@tmux_lives_heal_at (unset=due); advances @tmux_lives_heal_at to now+interval. interval 0 (or unset->120) gates it.'
    set -l interval (__tcz_tmux_global heal_interval)
    test -n "$interval"; or set interval 120
    test "$interval" -gt 0 2>/dev/null; or return 1
    set -l at (__tcz_tmux_global heal_at)
    if test -z "$at"; or test "$now" -ge "$at" 2>/dev/null
        # Not invalidated in the memo on this write: nothing in this pass reads
        # @tmux_lives_heal_at again afterward — this is the ONLY call site, and
        # __tcz_heal_due itself is called at most once per __tcz_main invocation,
        # which flushes __tcz_tmux_load fresh on entry. Same "correct to read the
        # pre-write snapshot, prove no later reader exists" shape this file
        # already uses for __tcz_set_claude_opt's dedup read — not a hazard.
        tmux set -g @tmux_lives_heal_at (math $now + $interval) 2>/dev/null
        return 0
    end
    return 1
end

function __tcz_emit_title --argument-names tty title --description 'write the OSC 0 title escape for <title> to <tty> (non-passthrough; client-tty level). OSC 0, not OSC 2: it sets the icon title as well as the window title, and iTerm2 builds its tab label from the icon title alone (only OSC 0/1 change it), so an OSC 2 title never reached an iTerm2 tab. OSC 0 is also what fish emits for every bare-shell title ShellFish and iTerm2 already show.'
    test -n "$title"; or return 0
    printf '\033]0;%s\a' "$title" > $tty
end

function __tcz_session_has_claude --argument-names session --description 'true if any pane in the session runs claude. tick-call-batching task 4: served from the shared per-pass pane memo (__tcz_tmux_panes) instead of its own list-panes call -- see that function'"'"'s docstring for the fetch-or-reuse contract.'
    set -l TAB (printf '\t')
    for line in (__tcz_tmux_panes "$session")
        set -l p (string split $TAB -- $line)
        __tcz_pane_is_claude "$p[1]" "$p[2]"; and return 0
    end
    return 1
end

function __tcz_set_claude_opt --argument-names session --description 'set @tmux_lives_claude on <session> = its claude --name, else the pane title via __tcz_title_name (empty if no claude pane / unparseable title). Options are targeted via __tcz_session_target (a bare -t, or even "=name" with no colon, can hit the wrong session -- see that function'"'"'s docstring). tick-call-batching task 4: the pane walk below is served from the shared per-pass pane memo (__tcz_tmux_panes) instead of its own list-panes call -- see that function'"'"'s docstring for the fetch-or-reuse contract (which already targets via __tcz_session_target internally).'
    test -n "$session"; or return
    set -l TAB (printf '\t')
    set -l name ''
    # A bare -t (even "=name" with no colon) can resolve to another session's
    # WINDOW of the same name -- not just for numeric names -- so resolve once
    # via __tcz_session_target for the write.
    set -l tgt (__tcz_session_target "$session")
    for line in (__tcz_tmux_panes "$session")
        # -m 2: the title is last and may contain tabs.
        set -l parts (string split -m 2 $TAB -- $line)
        # Not a literal cmd match: on macOS pane_current_command is the native install's
        # version-named binary (e.g. 2.1.270) -- the same detection the snapshot uses.
        __tcz_pane_is_claude "$parts[1]" "$parts[2]"; or continue
        set name (__tcz_cmdline_name $parts[2])
        # claude is usually started WITHOUT --name (e.g. `claude -c`), so the cmdline
        # yields nothing and the readable name lives in the pane title instead — that
        # title feeds @tmux_lives_claude and the display's task half only, never the
        # session name (which comes solely from __tcz_slugify on the active pane's cwd).
        # Without this the option stayed empty and the status-bar centre fell back to
        # session_name: a slug (spaces -> dashes), and a frozen one for unstamped
        # restored breadcrumbs. --name still wins: a flag beats a volatile title.
        if test -z "$name"; and test (count $parts) -ge 3
            set name (__tcz_title_name "$parts[3]")
        end
        test -n "$name"; and break
    end
    # Dedup: only write when the value actually CHANGED. An unconditional set every tick /
    # fish_postexec forces a redraw of the bar (@tmux_lives_claude is status-read), which makes
    # tmux re-emit the cursor style → ShellFish cursor flicker (see [[shellfish-cursor-flicker]]).
    # Capture+quote the current value (empty -> zero-word subst would throw; the empty-cache gotcha).
    # tick-call-batching task 3: served from the per-pass session memo, keyed by the RAW
    # $session (never $tgt -- $tgt is always the differently-shaped "=name:" string,
    # which would never match the memo's #{session_name}-keyed rows). This is the memo's ONE
    # deliberately pre-write read: it must see the value from BEFORE this same call's own
    # write below, which is exactly what the dedup wants, so it is correct to leave
    # unflushed -- see __tcz_tmux_sess_claude's own docstring.
    set -l cur (__tcz_tmux_sess_claude "$session")
    test "$name" = "$cur"; and return
    tmux set-option -t "$tgt" @tmux_lives_claude "$name" 2>/dev/null
end

function __tcz_set_claude_ran --description 'keep the mark @tmux_lives_claude_ran, the project claude last ran in: set on each session this pass saw running claude, taken off any other that is marked with the same project and runs none. A generic folder sets nothing. Writes only what changed (a write redraws the bar).'
    set -l on; set -l projs          # the sessions running claude in a project, and those projects
    set -l i 0
    for at in $__tcz_tmux_claudepath_paths
        set i (math $i + 1)
        test -n "$at"; or continue
        set -l proj (__tcz_claude_project_of "$at")
        test -n "$proj"; or continue
        set -l s $__tcz_tmux_activepath_names[$i]
        set -a on $s; set -a projs $proj
        set -l ran (__tcz_tmux_sess_ran "$s")
        test "$ran" = "$proj"; or tmux set-option -t (__tcz_session_target "$s") @tmux_lives_claude_ran "$proj" 2>/dev/null
    end
    set -q on[1]; or return 0
    for s in $__tcz_tmux_sess_names
        contains -- $s $on; and continue
        set -l ran (__tcz_tmux_sess_ran "$s")
        test -n "$ran"; or continue
        # A restore marks with the pane's folder, so compare projects.
        set ran (__tcz_claude_project_of "$ran")
        contains -- "$ran" $projs; or continue
        # A narrowed pass has not seen this session's panes, so ask.
        __tcz_session_has_claude $s; and continue
        tmux set-option -u -t (__tcz_session_target "$s") @tmux_lives_claude_ran 2>/dev/null
    end
end

function __tcz_session_title --argument-names session --description 'session -> "[<h>] <dir>[ (C)]" (<h> = the first character of the short hostname; the active pane'"'"'s live cwd, not the session'"'"'s fixed creation dir; session-wide claude). Precedence: @tmux_lives_name, else @tmux_lives_display, else the dir. Reads the active pane'"'"'s cwd on purpose, not #{session_path} (project-from-pane-cwd design, 2026-08-19/20, reversing the prior #{session_path} choice): this is what makes an unowned, hand-named session (e.g. myems-web-con) show its REAL directory instead of a stale/generic one, and it means a `cd` in the pane, or switching to a different window, now DOES move the tab -- intended, not a regression (session names in this system already track live state). display-message -p -t <tgt> #{pane_current_path} resolves to the CURRENTLY SELECTED window'"'"'s active pane (verified empirically), the same pane __tcz_categorize'"'"'s own pane walk targets, so both surfaces agree.'
    test -n "$session"; or return 0
    __tcz_is_landing $session; and begin
        __tcz_format_title (__tcz_hostname) landing ''
        return 0
    end
    # __tcz_session_target's "=name:" form is needed below for both the
    # @tmux_lives_display show-option call and the live path fallback'"'"'s
    # display-message call: a bare -t, or "=name" with no colon, can resolve
    # either of these against a WINDOW of the same name in a different session
    # (see __tcz_session_target'"'"'s own docstring) -- "=name:" pins the whole
    # string to the session part and stays exact for every command family here.
    set -l tgt (__tcz_session_target "$session")
    set -l claude 0
    __tcz_session_has_claude $session; and set claude 1
    # @tmux_lives_name: tick-call-batching task 3, served from the per-pass session
    # memo keyed by the RAW $session (no __tcz_session_target needed -- see
    # __tcz_tmux_sess_name's docstring). Safe unconditionally: this option is never
    # written by tmux-lives itself.
    #
    # @tmux_lives_display deliberately STAYS a live show-option call, NOT migrated:
    # __tcz_categorize writes @tmux_lives_display for this same session earlier in the
    # very same `tick` pass (before __tcz_retitle -> here), so a memoized pre-tick
    # snapshot would read the STALE, pre-categorize value -- a real behaviour change,
    # not the safe pre-write read __tcz_set_claude_opt relies on (reproduced by
    # mutation in task 3: "proj · My Task" silently became "proj (C)").
    #
    # tick-call-batching task 5 examined this (it was explicitly left for this task
    # to decide) and chose to leave it live. Making it safe would require write-
    # through tracking through a RENAME as well as a display write -- unlike the
    # emit cache (a flat per-tty key __tcz_emit_set can update in place), a session
    # can be RENAMED by this same __tcz_categorize pass before __tcz_retitle reads
    # it back by name, so the memo's own #{session_name} index would ALSO need to
    # move mid-pass to keep the lookup correct: real, if bounded, complexity and a
    # second chance to reproduce the exact bug this task's mutation already found
    # once. Not attempted because measurement showed it would not pay for that
    # risk: on the call-count harness's fixture (fresh client attaches, so the
    # per-tty emit cache starts empty), the two DEDUP writes plus the heal
    # backstop's one FORCE write already cost 3 tmux calls per newly-attached
    # client -- so even a perfect display fix (saving the 4th, this read) leaves
    # the client-count delta at ~4 for a 1-vs-3-client fixture, still above this
    # suite's SMALL_CONST=3. The "O(clients)" ratchet was going to stay unflipped
    # either way; see test-tmux-tick-calls.fish and task-5-report.md.
    set -l name (__tcz_tmux_sess_name "$session")
    test -n "$name"; or set name (tmux show-option -qv -t "$tgt" @tmux_lives_display 2>/dev/null)
    if test -z "$name"
        # Lazy: only fetched when neither a claim nor a display exists, so the
        # common (named/displayed) case pays no extra cost at all. Prefer this
        # pass's own __tcz_tmux_activepath memo (project-from-pane-cwd design)
        # -- free, __tcz_snapshot already walked every pane this pass -- and
        # fall back to one live call only when no snapshot has run yet this
        # pass (e.g. the on-attach -> __tcz_retitle path) or <session> fell
        # outside a narrowed snapshot's one-session scope.
        set -l path (__tcz_tmux_activepath "$session")
        test -n "$path"; or set path (tmux display-message -p -t "$tgt" '#{pane_current_path}' 2>/dev/null)
        set name (__tcz_dir_display $path)
    end
    __tcz_format_title (__tcz_hostname) "$name" $claude
end

function __tcz_emit_prune --description 'drop @tmux_lives_emit_<key>_{title,color} cache globals for a tty no longer among currently attached clients (client departure). /dev/ttysNNN paths are OS-recycled, so a leaked entry left behind could later collide with an unrelated new client landing on the same path. Reads the per-pass @option memo __tcz_tmux_load already populated (set --names -- no live tmux read needed to DISCOVER staleness) and the already-fetched __tcz_tmux_clients rows; issues a tmux WRITE only for a key it actually removes, so a clean pass (the common case) costs zero tmux calls beyond what its caller already paid.'
    __tcz_tmux_load
    set -l TAB (printf '\t')
    set -l live
    for line in (__tcz_tmux_clients)
        set -l parts (string split $TAB -- $line)
        set -l tty $parts[2]
        test -n "$tty"; and set -a live (__tcz_emit_key $tty)
    end
    for name in (set --names | string match '__tcz_tmux_g_emit_*')
        set -l m (string match -r '^__tcz_tmux_g_emit_([a-zA-Z0-9]+)_(title|color)$' -- $name)
        test (count $m) -eq 3; or continue
        set -l key $m[2]
        set -l field $m[3]
        contains -- $key $live; and continue
        tmux set -gu @tmux_lives_emit_"$key"_"$field" 2>/dev/null
        set -e $name
    end
end

function __tcz_retitle --argument-names mode --description 'emit each attached client its own OSC 0 title (see __tcz_emit_title for why 0, not 2). Title emission is a plain escape every terminal either understands or silently ignores, so — unlike __tcz_recolor/__tcz_on_attach, whose colour escapes really are terminal-specific — this no longer gates on __tcz_client_terminal. A client whose environment lacks LC_TERMINAL (e.g. one spawned by this project'"'"'s own session picker, which re-execs without carrying it through) used to be silently skipped here forever, freezing its tab title on whatever it showed before. mode=dedup emits only when the title changed for that tty; else force. Updates the per-tty cache on emit, then prunes cache entries (__tcz_emit_prune) for any tty no longer among attached clients.'
    set -l TAB (printf '\t')
    # tick-call-batching task 5: served from the shared per-pass client memo
    # (__tcz_tmux_clients) instead of its own list-clients call -- the SAME
    # memo __tcz_recolor now shares, collapsing what were two separate
    # list-clients reads into one.
    for line in (__tcz_tmux_clients)
        set -l parts (string split $TAB -- $line)
        set -l tty $parts[2]
        set -l session $parts[3]
        test -n "$tty"; or continue
        set -l title (__tcz_session_title $session)
        test -n "$title"; or continue
        set -l cached (__tcz_emit_get $tty title)
        test "$mode" = dedup; and test "$title" = "$cached"; and continue
        __tcz_emit_title $tty $title
        __tcz_emit_set $tty title $title
    end
    __tcz_emit_prune
end

function __tcz_scratch_pane --description 'echo the marked scratch pane id in the current window (empty if none)'
    tmux list-panes -F '#{?#{==:#{@tmux_lives_scratch},1},#{pane_id},}' 2>/dev/null | string match -rv '^$'
end

function __tcz_scratch --description 'toggle a marked scratch shell pane beside the active pane (create+focus, or refocus origin + kill)'
    set -l existing (__tcz_scratch_pane)
    if test -n "$existing[1]"
        set -l origin (tmux show-options -wqv @tmux_lives_scratch_origin 2>/dev/null)
        test -n "$origin"; and tmux select-pane -t "$origin" 2>/dev/null
        tmux kill-pane -t "$existing[1]" 2>/dev/null
        tmux set-window-option -qu @tmux_lives_scratch_origin 2>/dev/null
        return 0
    end
    set -l origin (tmux list-panes -F '#{?#{pane_active},#{pane_id},}' 2>/dev/null | string match -rv '^$')
    test -n "$origin[1]"; and tmux set-window-option @tmux_lives_scratch_origin "$origin[1]" 2>/dev/null
    tmux split-window -h -p 45 2>/dev/null
    tmux set -p @tmux_lives_scratch 1 2>/dev/null
    return 0
end

function __tcz_write_state --description 'persist the live status-position + visibility to the state file (seam: tmux_lives_state_file; default mirrors __tmux_lives_state_path — keep in sync)'
    set -l pos (tmux show -gv status-position 2>/dev/null); test -n "$pos"; or set pos bottom
    set -l vis (tmux show -gv status 2>/dev/null); test -n "$vis"; or set vis on
    set -l state (set -q tmux_lives_state_file; and echo $tmux_lives_state_file; or echo "$HOME/.config/tmux/tmux-lives-state.conf")
    mkdir -p (path dirname $state) 2>/dev/null
    printf 'set -g status-position %s\nset -g status %s\n' $pos $vis >$state
end
function __tcz_status_pos_toggle --description 'flip status-position top<->bottom, apply live + persist'
    set -l new bottom; test (tmux show -gv status-position 2>/dev/null) = bottom; and set new top
    tmux set -g status-position $new 2>/dev/null
    __tcz_write_state
end
function __tcz_status_vis_toggle --description 'flip status on<->off, apply live + persist'
    set -l new off; test (tmux show -gv status 2>/dev/null) = off; and set new on
    tmux set -g status $new 2>/dev/null
    __tcz_write_state
end

function __tcz_scratch_orient --argument-names dir --description 'recreate the scratch pane with a new orientation (h=side-by-side, w=stacked)'
    set -l p (__tcz_scratch_pane)
    test -n "$p[1]"; or return 0
    set -l flag -h; test "$dir" = w; and set flag -v
    tmux kill-pane -t "$p[1]" 2>/dev/null
    tmux split-window $flag -p 45 2>/dev/null
    tmux set -p @tmux_lives_scratch 1 2>/dev/null
    return 0
end

function __tcz_scratch_resize --argument-names dir --description 'resize the marked scratch pane (L/R = 4 cols, U/D = 2 rows)'
    set -l p (__tcz_scratch_pane)
    test -n "$p[1]"; or return 0
    switch "$dir"
        case L; tmux resize-pane -t "$p[1]" -L 4 2>/dev/null
        case R; tmux resize-pane -t "$p[1]" -R 4 2>/dev/null
        case U; tmux resize-pane -t "$p[1]" -U 2 2>/dev/null
        case D; tmux resize-pane -t "$p[1]" -D 2 2>/dev/null
    end
end

function __tcz_resize_enter --argument-names client --description 'enter the native scratch resize key-table if a scratch exists; else nudge'
    set -l p (__tcz_scratch_pane)
    if test -z "$p[1]"
        tmux display-message 'tmux-lives: no scratch pane — press the scratch key to create one' 2>/dev/null
        return 0
    end
    test -n "$client"; and tmux switch-client -c "$client" -T tmuxlives-resize 2>/dev/null; or tmux switch-client -T tmuxlives-resize 2>/dev/null
    tmux display-message -d 0 'scratch:  ←→↑↓ resize · h/w split · x close · esc done' 2>/dev/null
end

function __tcz_quiet_exec --description 're-exec this verb (argv) once with its stderr to /dev/null, for the verbs that draw in a popup: fish writes its own errors past any in-process redirect, and there they would stay on screen. Returns at once when already quiet.'
    set -q __tcz_quiet; and return 0
    set -lx __tcz_quiet 1
    exec sh -c 'exec fish --no-config "$0" "$@" 2>/dev/null' $__tcz_self $argv
end

function __tcz_main
    # One PASS = one ps snapshot + one global-@option snapshot. Every verb below
    # is normally reached as a one-shot `fish --no-config <script> <verb>`, where
    # pass and process coincide — but flushing here means a long-lived caller
    # could never be served a stale pid table or a stale @option table either.
    __tcz_ps_flush
    __tcz_tmux_flush
    switch "$argv[1]"
        case categorize
            # Optional pane argument narrows the pass to that pane's session.
            # The per-command fish_postexec hook passes $TMUX_PANE; the periodic
            # tick passes nothing and still sweeps the whole server, so anything
            # genuinely cross-session is picked up within one status-interval.
            __tcz_categorize (__tcz_session_of_pane "$argv[2]")
        case tick
            __tcz_categorize >/dev/null 2>&1
            __tcz_landing_sweep
            test -n "$argv[2]"; and __tcz_recolor $argv[2] dedup
            __tcz_retitle dedup
            test -n "$argv[2]"; and __tcz_heal_due (date +%s); and __tcz_recolor $argv[2]
            return 0
        case overview
            __tcz_overview
        case menu
            __tcz_menu
        case open-switcher
            __tcz_open_switcher $argv[2..]
        case theme-picker
            __tcz_quiet_exec $argv
            __tcz_theme_picker $argv[2..]
        case scratch
            __tcz_scratch $argv[2..]
        case scratch-resize
            __tcz_scratch_resize $argv[2]
        case scratch-orient
            __tcz_scratch_orient $argv[2]
        case scratch-kill
            # kill-only: only toggle when a scratch actually exists, so a
            # stray/unguarded call can never CREATE one (guarded pane-id form).
            set -l p (__tcz_scratch_pane); test -n "$p[1]"; and __tcz_scratch
        case resize-enter
            __tcz_resize_enter $argv[2..]
        case status-pos-toggle
            __tcz_status_pos_toggle
        case status-vis-toggle
            __tcz_status_vis_toggle
        case modal
            __tcz_modal $argv[2..]
        case modal-menu
            __tcz_modal_menu $argv[2..]
        case recolor
            __tcz_recolor $argv[2..]
        case retitle
            __tcz_retitle
        case claim
            __tcz_claim $argv[2..]
        case ghosts
            __tcz_ghosts $argv[2]
        case switch
            __tcz_switch $argv[2..]
        case commandeer
            __tcz_commandeer $argv[2..]
        case on-attach
            __tcz_on_attach $argv[2..]
        case slug
            __tcz_slugify $argv[2..]
        case new-general
            # No directory argument, deliberately: this verb's caller is
            # __tmux_lives_picker's outside-tmux branch (conf.d/tmux.fish), a
            # plain child of the user's interactive shell, so the session it
            # creates INHERITS the cwd they asked from. Only __tcz_commandeer
            # pins $HOME, and it does so at its own call site — do not add an
            # argv passthrough here.
            __tcz_new_general
        case claude-session
            __tcz_claude_session $argv[2]
        case landing-new
            __tcz_landing_new $argv[2]
        case landing
            # The landing pane's command already sends stderr nowhere; the switcher's popup does not.
            test "$argv[2]" = switch; and __tcz_quiet_exec $argv
            __tcz_landing $argv[2..]
        case landing-rows
            # The discovery rows the app has already (see __tcz_landing_refresh).
            set -q __tcz_lr_known; and set -a argv -- (string split -n \n -- "$__tcz_lr_known")
            __tcz_landing_rows $argv[2..]
        case pane-died
            # argv[3], the hook's session name, is not trusted (see __tcz_pane_died).
            __tcz_pane_died $argv[2]
        case landing-evict
            __tcz_landing_evict $argv[2] $argv[3]
        case session-close
            __tcz_session_close $argv[2]
        case claims-save
            __tcz_claims_save $argv[2]
        case host-kind
            __tcz_host_kind
        case status-format
            __tcz_status_format
        case status-right-install
            __tcz_status_right_install "$argv[2]"
        case '*'
            echo "usage: tmux-categorize.fish categorize|tick|overview|menu|open-switcher|theme-picker|modal|modal-menu|scratch|scratch-resize|scratch-orient|scratch-kill|resize-enter|status-pos-toggle|status-vis-toggle|recolor|retitle|claim|ghosts|switch|commandeer|on-attach|slug|new-general|claude-session|landing-new|landing|landing-rows|pane-died|landing-evict|session-close|claims-save|host-kind|status-format|status-right-install" >&2
            return 1
    end
end

# Script entrypoint. This file lives in functions/, so fisher SOURCES it on
# install/update — a top-level `return` here would propagate out of fisher's own
# function and abort the install (files copied, but no events emitted and no
# summary). So gate the dispatcher with a single `if` and NO top-level return:
# run only when invoked as a script (args present) and not under test.
if not set -q tmux_categorize_test; and test (count $argv) -gt 0
    __tcz_main $argv
end
