# =====================================================================
# Auto-tmux: attach SSH logins to tmux, manage sessions, allow disable.
# Single source of truth. See docs/superpowers/specs/2026-06-09-auto-tmux-design.md
# =====================================================================

# ---- defaults (overridable by pre-set globals/universals) ----
set -q tmux_auto_sentinel; or set -g tmux_auto_sentinel "$HOME/.config/tmux/disable-auto"
set -q tmux_auto_stale_hours; or set -g tmux_auto_stale_hours 48
set -q tmux_auto_ghost_minutes; or set -g tmux_auto_ghost_minutes 5
set -q tmux_categorize_script; or set -g tmux_categorize_script "$__fish_config_dir/functions/tmux-categorize.fish"

# ---- selection ----
function __tmux_pick_candidates_from --description 'Read "attached last_attached name" lines; echo detached names, MRU first'
    set -l TAB (printf '\t')
    while read -l line
        test -n "$line"; or continue
        set -l f (string split -m 2 ' ' -- $line)
        test (count $f) -ge 3; or continue
        test "$f[1]" = 0; or continue                 # detached only
        set -l t $f[2]
        string match -qr '^[0-9]+$' -- "$t"; or set t 0
        printf '%s\t%s\n' $t $f[3]
    end | sort -t $TAB -k1,1nr | cut -f2-
end

function __tmux_pick_session --description 'Echo the MRU detached GENERAL session to resume, or nothing (never a landing session)'
    for s in (tmux list-sessions -F '#{session_attached} #{session_last_attached} #{session_name}' 2>/dev/null \
                  | __tmux_pick_candidates_from)
        __tmux_is_landing "$s"; and continue
        if __tmux_session_is_idle "$s"
            echo $s
            return
        end
    end
end

# ---- prune ----
function __tmux_session_is_idle --argument-names session --description 'True if every pane in the session runs only a shell'
    # "=name:" is the exact-SESSION target. A bare name is read as a WINDOW
    # target first, so a session named claude was judged by ANOTHER session's
    # window named claude -- and this verdict decides what prune/dispose kill.
    set -l panes (tmux list-panes -s -t "=$session:" -F '#{pane_current_command}' 2>/dev/null)
    # No panes reported (query failed or session vanished mid-prune): treat as
    # NOT idle so prune never kills a session it could not actually inspect.
    test -n "$panes[1]"; or return 1
    for cmd in $panes
        contains -- $cmd fish bash sh zsh dash; or return 1
    end
    return 0
end

function __tmux_prune --description 'Kill detached, idle-shell sessions older than tmux_auto_stale_hours'
    set -l now (set -q tmux_auto_now; and echo $tmux_auto_now; or date +%s)
    set -l cutoff (math "$now - $tmux_auto_stale_hours * 3600")
    for line in (tmux list-sessions -F '#{session_attached} #{session_activity} #{session_name}' 2>/dev/null)
        set -l f (string split -m 2 ' ' -- $line)
        test (count $f) -ge 3; or continue
        test "$f[1]" = 0; or continue                 # detached
        string match -qr '^[0-9]+$' -- "$f[2]"; or continue
        test "$f[2]" -lt "$cutoff"; or continue       # stale
        __tmux_is_landing "$f[3]"; and continue       # the tick sweep owns landing sessions
        __tmux_session_is_idle "$f[3]"; or continue   # idle shell only
        tmux kill-session -t "=$f[3]" 2>/dev/null
    end
end

# ---- categorize (logic lives in functions/tmux-categorize.fish) ----
# Spike result (2026-06-11, tmux 3.3a): a bare attach DOES immediately adopt the new
# client's size — the stale-dimensions bug therefore comes from a lingering ShellFish
# ghost re-taking "latest" status with later activity, so detaching stale clients
# before attach/switch remains the correct fix.
function __tmux_categorize --description 'Run a categorize pass (classify + rename all sessions)'
    env tmux_auto_ghost_minutes=$tmux_auto_ghost_minutes \
        fish --no-config $tmux_categorize_script categorize 2>/dev/null
end

function __tmux_detach_ghosts --argument-names session --description 'Detach stale (ghost) clients from a session'
    test -n "$session"; or return 0
    env tmux_auto_ghost_minutes=$tmux_auto_ghost_minutes \
        fish --no-config $tmux_categorize_script ghosts "$session" 2>/dev/null
end

# ---- restore helpers ----
function __tmux_resurrect_dir --description 'Resolve the resurrect save directory'
    if set -q tmux_resurrect_dir              # explicit override / test seam
        echo $tmux_resurrect_dir
        return
    end
    set -l d (tmux show-option -gqv @resurrect-dir 2>/dev/null)
    test -n "$d"; and echo $d; or echo "$HOME/.local/share/tmux/resurrect"
end

function __tmux_usable_save --argument-names dir --description 'Echo the save in <dir> to restore: last when it holds a pane, else the newest save that does, else nothing'
    set -l saves $dir/tmux_resurrect_*.txt
    for save in $dir/last $saves[-1..1]
        grep -qs '^pane'\t $save; and echo $save; and return
    end
end

function __tmux_saved_claude_sessions --argument-names save --description 'Echo saved session names whose pane ran claude (resumable breadcrumbs)'
    test -e "$save"; or return
    # resurrect pane lines are tab-delimited: field 2 = session, field 10 = command.
    awk -F '\t' '$1 == "pane" && $10 == "claude" { print $2 }' "$save" 2>/dev/null | sort -u
end

function __tmux_dispose_restored --description 'Post-restore: keep and stamp claude breadcrumbs + live work; kill the idle rest; purge any clientless landing or claimed session'
    # Login restore is headless, and resurrect relaunches only the programs on
    # its list (tail, less, vim, ...), so most sessions return as bare shells and
    # the SAVE FILE decides what was worth keeping.
    set -l dir (__tmux_resurrect_dir)
    set -l crumbs (__tmux_saved_claude_sessions $dir/last)
    # Sessions an app had claimed (@tmux_lives_name) at the last save, listed by claims-save.
    set -l claims
    set -l claimsfile $dir/tmux-lives-claims
    test -e $claimsfile; and set claims (string split -n \n < $claimsfile)
    for row in (tmux list-sessions -F '#{session_attached} #{session_name}' 2>/dev/null)
        set -l f (string split -m 1 ' ' -- $row)
        set -l att $f[1]; set -l s $f[2]
        # A restored landing session's pane is a bare "fish" prompt, which
        # __tmux_session_is_idle also treats as idle -- but tmux-resurrect has
        # no per-session exclusion, so a save can carry one, and options
        # (hence any breadcrumb stamp) are never restored. A claimed session
        # is its app's to recreate, and a restore cannot restart the app.
        # Kill either before the crumb check, whatever the save file says
        # about it -- unless a client is on it: a login or its app got there
        # first, during the restore.
        if __tmux_is_landing "$s"; or contains -- $s $claims
            test "$att" = 0; and tmux kill-session -t "=$s" 2>/dev/null
            continue
        end
        if contains -- $s $crumbs
            # Claude breadcrumb: a bare shell at the project cwd, ready for
            # `claude -r`. Kept (never killed, however idle it looks) and STAMPED.
            #
            # It used to be left unstamped, so the ownership guard would preserve
            # its meaningful name "instead of reverting it to a number". That
            # rationale died with pane-cwd naming (2026-08-29): an owned session
            # is now named for its pane's project, not a number, and resurrect
            # restores each pane's directory (save-file field 8, replayed by
            # restore.sh as `-c "$dir"`), so a restored breadcrumb comes back
            # sitting in its project and is named for it.
            #
            # Leaving it unstamped is what actively hurt: unowned means the
            # ownership guard blocks every later rename AND every display write,
            # so the session's name freezes at whatever it was at save time while
            # its pane moves on -- observed live, a session still called
            # `tmux-lives` whose pane had been in ~/workspace/neuro for days.
            tmux set-option -t "=$s:" @tmux_auto_name "$s" 2>/dev/null
            # The chooser lists it as claude's by this mark (see __tcz_set_claude_ran), which a save does not keep.
            tmux set-option -F -t "=$s:" @tmux_lives_claude_ran '#{pane_current_path}' 2>/dev/null
            continue
        end
        if __tmux_session_is_idle "$s"
            tmux kill-session -t "=$s" 2>/dev/null
        else
            tmux set-option -t "=$s:" @tmux_auto_name "$s" 2>/dev/null
        end
    end
end

function __tmux_restore --description 'First post-reboot login: restore the resurrect snapshot, then dispose live-idle sessions'
    # Start the server WITH a throwaway holder session rather than a bare `start-server`.
    # A freshly start-servered EMPTY server races exit-empty (default on) and dies before
    # restore.sh can populate it ("server exited unexpectedly"); a holder session keeps the
    # server alive deterministically. This matches resurrect's own design (it expects a
    # non-empty server and cleans up its placeholder "0" via handle_session_0). The holder
    # is killed once real sessions exist, and is never in the save file so prune ignores it.
    set -l holder __tmux_restore_holder_$fish_pid   # pid-suffixed so it can never match a saved session name
    tmux -u new-session -d -s $holder 2>/dev/null
    set -q tmux_resurrect_dir; and tmux set-option -g @resurrect-dir "$tmux_resurrect_dir"
    set -l dir (__tmux_resurrect_dir)
    set -l save (__tmux_usable_save $dir)
    if test -z "$save"
        tmux kill-session -t "$holder" 2>/dev/null
        return
    end
    set -l from (path basename $save)
    if not awk 'seen[$0]++ { exit 1 }' $save
        # Two saves that start in the same second write one file, every line twice. restore.sh would then zoom
        # a window in and out again and type a program's command twice: give it a copy without the repeats.
        awk '!seen[$0]++' $save >$dir/tmux-lives-restore; and set from tmux-lives-restore
    end
    # restore.sh, and __tmux_dispose_restored after it, read what last names.
    test $from = last; or ln -sf $from $dir/last
    tmux run-shell ~/.tmux/plugins/tmux-resurrect/scripts/restore.sh
    # wait until restore finishes creating real sessions (up to ~5s)
    for i in (seq 50)
        test (tmux list-sessions 2>/dev/null | count) -gt 1; and break
        sleep 0.1
    end
    tmux kill-session -t "$holder" 2>/dev/null
    # Relaunched programs (nvim/tail/... via @resurrect-processes) appear via send-keys a
    # beat after restore.sh returns; settle before judging live state.
    sleep 1
    __tmux_dispose_restored
end

# ---- predicates ----
function __tmux_auto_enabled --description 'False if auto-tmux is disabled via sentinel or TMUX_AUTO=0'
    set -q TMUX_AUTO; and test "$TMUX_AUTO" = 0; and return 1
    test -e "$tmux_auto_sentinel"; and return 1
    return 0
end

# ---- context gate ----
function __tmux_should_autostart --description 'True when an SSH login with a terminal, outside VS Code, should auto-attach tmux'
    set -q SSH_CONNECTION; or return 1
    set -q TMUX; and return 1
    # A tool-spawned interactive shell (VS Code's environment probe) has no terminal: exec'ing tmux there fails.
    isatty stdin; and isatty stdout; or return 1
    # VS Code's terminal and its environment probe (which may get a pty) stay plain shells.
    test "$TERM_PROGRAM" = vscode; and return 1
    set -q VSCODE_RESOLVING_ENVIRONMENT; and return 1
    command -q tmux; or return 1
    __tmux_auto_enabled
end

function __tmux_trace_in_function --description 'True if a stack-trace blob shows an enclosing function (e.g. fisher sourcing conf.d), i.e. NOT a genuine top-level startup'
    string match -q '*in function*' -- "$argv"
end

# ---- landing (kill switch: universal tmux_lives_landing) ----
function __tmux_is_landing --argument-names name --description 'true if <name> is a landing session (must agree with __tcz_is_landing in tmux-categorize.fish)'
    string match -q -- '_landing-*' "$name"
end

function __tmux_landing_enabled --description 'true iff landing is on: unset tmux_lives_landing, or its value is literally "on". Must agree with __tmux_lives_landing_enabled + __tmux_lives_key (tmux-lives-install.fish) -- this file does not load that one, so the rule is mirrored, not shared.'
    set -q tmux_lives_landing; or return 0
    test "$tmux_lives_landing" = on
end

function __tmux_fragment_path --description 'the managed fragment (must agree with __tmux_lives_fragment_path in tmux-lives-install.fish; seam tmux_lives_fragment_file)'
    set -q tmux_lives_fragment_file; and echo $tmux_lives_fragment_file; or echo "$HOME/.config/tmux/tmux-lives.conf"
end

function __tmux_landing_ready --description 'true iff landing is on AND the managed fragment exists: its tick sweep and pane-died hook are what clean landing sessions up'
    __tmux_landing_enabled; and test -e (__tmux_fragment_path)
end

function __tmux_landing_create --description 'Create a detached landing session through the categorizer and print its name; prints nothing on any failure.'
    # landing-new retries names, so two logins racing for _landing-1 both get a
    # session. Empty or malformed output means "no landing": callers then fall
    # back rather than exec a tmux command line built from it.
    set -l name (fish --no-config $tmux_categorize_script landing-new 2>/dev/null)
    test (count $name) -eq 1; and __tmux_is_landing "$name"; and echo $name
end

# ---- orchestrator ----
function __tmux_ensure_server --description 'Start the tmux server, restoring the saved snapshot if none is running'
    tmux list-sessions >/dev/null 2>&1; and return 0
    __tmux_restore
end

function __tmux_autostart --description 'Restore (first login after reboot), then land: attach a fresh landing session when enabled and one could be created, else categorize/prune/pick-or-create as before'
    command -q tmux; or return
    if not tmux has-session 2>/dev/null     # no server yet → first login after a reboot
        __tmux_restore
    end
    if __tmux_landing_ready
        __tmux_prune
        set -l landing (__tmux_landing_create)
        test -n "$landing"; and exec tmux -u attach-session -t "=$landing"
    end
    __tmux_categorize
    __tmux_prune
    set -l target (__tmux_pick_session)
    if test -n "$target"
        __tmux_detach_ghosts "$target"
        # -d guards the pick-to-exec race only; targets are detached generals, so this
        # kicks no one in practice (accepted race-window exception to no-blanket-kick).
        exec tmux -u attach-session -d -t "=$target"
    else
        exec tmux -u new-session
    end
end

# ---- user commands ----
function __tmux_lives_picker --description 'Open the categorized session switcher. tmux-lives picker [-t]'
    if not command -q tmux
        echo "tmux not installed" >&2
        return 1
    end
    set -l take ''
    contains -- -t $argv; or contains -- --take $argv; and set take --take
    if set -q TMUX
        set -l client (tmux display-message -p '#{client_name}' 2>/dev/null)
        # Run the categorizer as a subprocess: its __tcz_* helpers are NOT autoloaded
        # into the interactive shell (functions/ files autoload by filename, and nothing
        # calls `tmux-categorize`). $take stays a separate token (empty -> no extra arg).
        env tmux_auto_ghost_minutes=$tmux_auto_ghost_minutes \
            fish --no-config $tmux_categorize_script open-switcher "$client" $take
        return
    end
    # Outside tmux: with landing on, landing IS the picker -- attach a fresh
    # one. -t/--take asks to take a session over, so it keeps the legacy path.
    __tmux_ensure_server
    if test -z "$take"; and __tmux_landing_ready
        set -l landing (__tmux_landing_create)
        test -n "$landing"; and exec tmux -u attach-session -t "=$landing"
    end
    __tmux_categorize
    set -l target (__tmux_pick_session)
    test -n "$target"; or set target (fish --no-config $tmux_categorize_script new-general)
    __tmux_detach_ghosts "$target"
    set -l pop "tmux display-popup -B -E -w 100% -h 100% -- fish --no-config $tmux_categorize_script landing switch ''"
    test -n "$take"; and set pop "$pop $take"
    exec tmux -u attach-session -d -t "=$target" \; run-shell -b "$pop"
end

function __tmux_lives_new --description 'Create a new categorized session in the invoking cwd. tmux-lives new [name]'
    if not command -q tmux
        echo "tmux not installed" >&2
        return 1
    end
    set -l name
    test (count $argv) -gt 0; and set name (fish --no-config $tmux_categorize_script slug $argv[1])
    if test -n "$name"; and tmux has-session -t "=$name" 2>/dev/null
        echo "tmux-lives new: session '$name' already exists — use: tmux-lives attach $name" >&2
        return 1
    end
    if set -q TMUX
        if test -n "$name"
            tmux new-session -d -s "$name"
            tmux switch-client -t "=$name"
        else
            # Identify the new session by its stable #{session_id} ($N), not its name:
            # __tmux_categorize renames the numeric session (e.g. 1 -> gen-1), and the
            # id never changes, so the switch lands on it regardless. Resolving by the
            # numeric name failed — that name is gone after the rename, so switch-client
            # got a dead target ("can't find session: N").
            set -l sid (tmux new-session -dP -F '#{session_id}')
            test -n "$sid"; or begin
                echo "tmux-lives new: could not create a session" >&2
                return 1
            end
            __tmux_categorize
            tmux switch-client -t "$sid"
        end
        return
    end
    __tmux_ensure_server
    if test -n "$name"
        exec tmux -u new-session -A -s "$name"
    else
        exec tmux -u new-session
    end
end

function __tmux_lives_claude --description 'Go to the pane Claude runs in for this folder, or continue Claude here in a new session. tmux-lives claude'
    if not command -q tmux
        echo "tmux not installed" >&2
        return 1
    end
    set -q TMUX; or __tmux_ensure_server
    set -l id (fish --no-config $tmux_categorize_script claude-session $PWD)
    # A pane's id (%N) or a new session's ($N): either is a target, and a pane's brings its window along.
    if not string match -qr '^[%$][0-9]+$' -- "$id"
        echo "tmux-lives claude: could not create a session" >&2
        return 1
    end
    if set -q TMUX
        tmux switch-client -t "$id"
        return
    end
    exec tmux -u attach-session -t "$id"
end

# ---- rename hooks (inside tmux only) ----
function __tmux_rename_on_preexec --on-event fish_preexec --description 'Instant claude rename when you launch it, with claude or with the command set with setup continue or resume'
    set -q TMUX; or return 0
    if not string match -qr '^\s*claude(\s|$)' -- "$argv[1]"
        set -l line "$(string trim -- "$argv[1]")"
        test -n "$line"; and contains -- "$line" "$tmux_lives_continue" "$tmux_lives_resume"; or return 0
    end
    set -l raw (string match -r -- '--name\s+(.+)$' "$argv[1]")[2]
    # Drop trailing flags (" --resume", " -r") — same rule as __tcz_cmdline_name.
    set raw (string replace -r '(\s+--?\S+)+$' '' -- "$raw")
    # No $PWD arg: __tcz_claim fetches the pane's cwd itself via display-message
    # (project-from-pane-cwd design, 2026-08-19/20 -- reversing spec N3), so a
    # separate $PWD argument here would be redundant, not wrong.
    fish --no-config $tmux_categorize_script claim "$TMUX_PANE" "$raw" >/dev/null 2>&1 &
    disown
end

function __tmux_categorize_on_postexec --on-event fish_postexec --description 'Re-categorize this pane\'s session after each command (reverts on exit)'
    set -q TMUX; or return 0
    # NARROWED to this pane's session. A command run here cannot change another
    # session's classification, so the whole-server pass this used to do was N
    # times the necessary work by construction — and it fires after EVERY command
    # in EVERY shell, backgrounded and disowned so passes overlap rather than
    # serialize. Measured on macwork as the dominant driver: holding client count
    # constant and removing only command activity cut process spawns by 86%.
    # The ~15s tick still runs unnarrowed, so anything genuinely cross-session is
    # corrected within one status-interval.
    fish --no-config $tmux_categorize_script categorize "$TMUX_PANE" >/dev/null 2>&1 &
    disown
end

function __tmux_lives_auto --description 'Control auto-tmux: on|off|status|toggle'
    switch "$argv[1]"
        case off
            mkdir -p (path dirname "$tmux_auto_sentinel")
            touch "$tmux_auto_sentinel"
            echo "auto-tmux: OFF (sentinel: $tmux_auto_sentinel). Affects future logins only."
        case on
            rm -f "$tmux_auto_sentinel"
            echo "auto-tmux: ON"
        case toggle
            if test -e "$tmux_auto_sentinel"
                __tmux_lives_auto on
            else
                __tmux_lives_auto off
            end
        case '' status
            if __tmux_auto_enabled
                echo "auto-tmux: ON"
            else if set -q TMUX_AUTO; and test "$TMUX_AUTO" = 0
                echo "auto-tmux: OFF (TMUX_AUTO=0 in this shell)"
            else
                echo "auto-tmux: OFF (sentinel: $tmux_auto_sentinel)"
            end
        case '*'
            echo "usage: tmux-lives auto on|off|status|toggle" >&2
            return 1
    end
end

function __tmux_lives_fix --description 'Refresh SSH_AUTH_SOCK and friends from the tmux session environment'
    if not set -q TMUX
        echo "tmux-lives fix: not inside tmux" >&2
        return 1
    end
    for var in SSH_AUTH_SOCK SSH_CONNECTION SSH_CLIENT DISPLAY
        set -l line (tmux show-environment $var 2>/dev/null)
        if string match -q "$var=*" -- $line
            set -gx $var (string replace -r "^$var=" '' -- $line)
        end
    end
end

function __tmux_lives_attach --description 'Attach to an existing session. tmux-lives attach <name> [-t]'
    if not command -q tmux
        echo "tmux not installed" >&2
        return 1
    end
    set -l take 0
    set -l name
    for a in $argv
        switch $a
            case -t --take
                set take 1
            case '*'
                set name $a
        end
    end
    if test -z "$name"
        echo "tmux-lives attach: needs a session name" >&2
        return 1
    end
    set name (fish --no-config $tmux_categorize_script slug $name)
    if set -q TMUX
        if not tmux has-session -t "=$name" 2>/dev/null
            echo "tmux-lives attach: no session '$name' — use: tmux-lives new $name" >&2
            return 1
        end
        test $take -eq 1; and tmux detach-client -s "=$name" 2>/dev/null
        tmux switch-client -t "=$name"
        return
    end
    __tmux_ensure_server
    if not tmux has-session -t "=$name" 2>/dev/null
        echo "tmux-lives attach: no session '$name' — use: tmux-lives new $name" >&2
        return 1
    end
    if test $take -eq 1
        exec tmux -u attach-session -d -t "=$name"
    else
        exec tmux -u attach-session -t "=$name"
    end
end

function __tmux_lives_current_session --description 'Name of the session this client is attached to'
    tmux display-message -p '#{session_name}' 2>/dev/null
end

function __tmux_lives_close --description 'Kill the current session and return to the shell (or, with landing on, to a fresh landing session). tmux-lives close'
    if not set -q TMUX
        echo "tmux-lives close: not inside a tmux session" >&2
        return 1
    end
    set -l cur (__tmux_lives_current_session)
    test -n "$cur"; or return 1
    if __tmux_landing_ready
        # One subprocess, one tested helper (Task 6's __tcz_session_close):
        # moves every client attached to $cur to its own landing session,
        # then kills $cur. If the helper fails, fall through to the direct kill.
        fish --no-config $tmux_categorize_script session-close "$cur" >/dev/null 2>&1; and return
    end
    tmux set-option -t "=$cur:" detach-on-destroy on 2>/dev/null
    tmux kill-session -t "=$cur" 2>/dev/null
end

function __tmux_lives_clear --description 'Kill idle sessions, keeping the current one. tmux-lives clear [--exit|-q|-x]'
    if not command -q tmux
        echo "tmux not installed" >&2
        return 1
    end
    tmux list-sessions >/dev/null 2>&1; or return 0
    set -l do_exit 0
    for a in $argv
        contains -- $a --exit --quit -q -x; and set do_exit 1
    end
    set -l cur ''
    set -q TMUX; and set cur (__tmux_lives_current_session)
    for s in (tmux list-sessions -F '#{session_name}' 2>/dev/null)
        test "$s" = "$cur"; and continue
        __tmux_is_landing "$s"; and continue
        __tmux_session_is_idle "$s"; and tmux kill-session -t "=$s" 2>/dev/null
    end
    if test $do_exit -eq 1; and set -q TMUX
        __tmux_lives_close
    end
end

# ---- shell-side switcher key ----------------------------------------------
# The same key opens the picker in AND out of tmux. Inside tmux this binding is
# dormant whenever the managed fragment is installed with a matching key: tmux's
# root-table `bind -n M-s` consumes the key before the pane shell ever sees it.
# Without that bind it degrades benignly — `tmux-lives picker` inside tmux just
# opens the popup. Outside tmux, fish would otherwise run its own `alt-s`
# preset, which prepends sudo to your PREVIOUS command — the reason pressing it
# at a bare prompt drops a stray `sudo …` on the line.

# Caveat for an UPPERCASE custom key: under the kitty keyboard protocol, ESC+S
# arrives as the CSI-u form and fish reports it as `alt-shift-s`, not `alt-S`, so
# `M-S` would silently not bind in those terminals. The default `M-s` is fine in
# both encodings. Not worth handling until someone actually sets one.
function __tmux_lives_fish_key --argument-names tmuxkey --description 'Translate a tmux key name to fish bind notation: M-s -> alt-s. Only M-<single char> is translatable; anything else (C-M-a, M-Space, "") yields nothing, so the caller simply does not bind.'
    string match -qr '^M-[a-zA-Z0-9]$' -- "$tmuxkey"; or return
    echo "alt-"(string sub -s 3 -- $tmuxkey)
end

function __tmux_lives_shell_key --description 'Bound to the switcher key OUTSIDE tmux: runs the picker as if you had typed it.'
    # Never destroy typed input. The picker execs into tmux, so anything on the
    # command line would be lost with no way back — act only at an empty prompt.
    # Capture-and-quote: a zero-word command substitution makes `test -z` throw.
    set -l cur (commandline | string trim)
    test -z "$cur"; or return
    commandline -r 'tmux-lives picker'
    commandline -f execute
end

# Deliberately NOT routed through fish_user_key_bindings: users define that
# function themselves (this one binds \cl), and defining it here would silently
# clobber theirs. A plain conf.d bind is a USER binding, so it outranks the
# preset (both binding setups only ever `bind --erase --all --preset`).
#
# The `-M insert` bind is NOT redundant. fish's own alt-s preset is registered in
# insert, default AND visual modes; ours in default alone is listed but never
# reachable for a vi user, because a vi prompt starts in INSERT — so the sudo
# hijack would persist there and the picker would never open. Under emacs
# bindings the insert mode is simply never active, making the extra bind a
# harmless no-op.
if status is-interactive; and command -q tmux; and functions -q __tmux_lives_key
    set -l __tl_shellkey (__tmux_lives_fish_key (__tmux_lives_key tmux_lives_switcher_key M-s))
    if test -n "$__tl_shellkey"
        bind $__tl_shellkey __tmux_lives_shell_key
        bind -M insert $__tl_shellkey __tmux_lives_shell_key
    end
end

# ---- trigger (interactive SSH logins only) ----
# Skip when this file is being SOURCED from within a function — fisher re-sources
# conf.d on install/update, and that is never a genuine login; letting
# __tmux_autostart exec tmux there would hijack the install (no summary, partial
# state). A real top-level startup source has no enclosing function in the trace.
if status is-interactive; and not __tmux_trace_in_function (status print-stack-trace | string collect); and __tmux_should_autostart
    __tmux_autostart
end
