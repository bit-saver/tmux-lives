#!/usr/bin/env fish
# Integration: resurrect save -> kill -> __tmux_restore round-trip, fully isolated.
# A `tmux` PATH shim makes resurrect's bash scripts target our private socket, and
# tmux_resurrect_dir points at a temp save dir. Never touches the real tmux server.
#
# Disposal contract (2026-06-12, post-incident; amended 2026-08-30): login
# restore is HEADLESS and resurrect relaunches only the programs on its list
# (tail, less, vim, ...), so most sessions return as bare shells. The SAVE FILE
# therefore decides: save-time-claude sessions are KEPT as breadcrumb shells
# (cwd preserved, resume with `claude -r`); everything else live-idle is killed.
#
# Those breadcrumbs are now STAMPED like every other kept session. They used to
# be left unstamped so the ownership guard would freeze their name, which under
# pane-cwd naming (2026-08-29) meant they could never track their pane again —
# and since the guard also blocks the display write, they showed nothing at all.
# Resurrect restores each pane's directory, so a stamped breadcrumb is named for
# the project it comes back sitting in.

if not set -q TMUX_LIVES_TEST_UVARS; or test "$TMUX_LIVES_TEST_UVARS" != "$XDG_CONFIG_HOME"
    set -l d (mktemp -d /tmp/tmux-lives-uv.XXXXXX)
    if test -z "$d"; or not test -d "$d"
        echo "FATAL: cannot create an isolated universal store; refusing to run" >&2
        exit 1
    end
    set -gx TMUX_LIVES_TEST_UVARS $d
    set -gx XDG_CONFIG_HOME $d
    set -l fishargs
    test (count $fish_function_path) -gt 0; or set fishargs --no-config
    set -l fish_bin (status fish-path)
    $fish_bin $fishargs (path resolve (status filename)) $argv
    set -l rc $status
    rm -rf $d
    exit $rc
end
set -g FAIL 0
set -g sock test-restore-$fish_pid
set -g shimdir /tmp/tmuxrestore-shim-$fish_pid
set -g rdir /tmp/tmuxrestore-rdir-$fish_pid
set -g plugindir (path resolve (status dirname)/..)

mkdir -p $shimdir $rdir
printf '#!/bin/bash\nexec /usr/bin/tmux -f /dev/null -L %s "$@"\n' $sock > $shimdir/tmux
chmod +x $shimdir/tmux
# Fake claude (comm = "claude"): the breadcrumb candidate must be a real
# claude-running pane at save time.
command -q gcc; or begin; echo 'ABORT: gcc required to build the fake claude'; exit 1; end
printf '#include <unistd.h>\nint main(void){while(1)sleep(1);return 0;}\n' | \
    gcc -x c - -o $shimdir/claude
set -gx PATH $shimdir $PATH           # all tmux calls (fish + restore.sh subprocess) hit our socket
set -gx tmux_resurrect_dir $rdir
set -gx TMUX_AUTO 0                    # keep the startup trigger dormant on source
set -gx tmux_categorize_script $plugindir/functions/tmux-categorize.fish

source $plugindir/conf.d/tmux.fish
source $plugindir/conf.d/tmux-lives-install.fish

function t --description 'assert: t <desc> <expected> <actual>'
    if test "$argv[2]" = "$argv[3]"
        echo "ok   - $argv[1]"
    else
        echo "FAIL - $argv[1]: expected [$argv[2]] got [$argv[3]]"
        set -g FAIL 1
    end
end
function cleanup
    tmux kill-server 2>/dev/null
    rm -f /tmp/tmux-(id -u)/$sock
    rm -rf $shimdir $rdir
end

# ---- Save: claude breadcrumb candidate + unrecoverable app + idle shell ----
tmux new-session -d -s Neuro-X -c $shimdir "$shimdir/claude --enable-auto-mode --name Neuro X"
tmux new-session -d -s gone 'sleep 1000'
tmux new-session -d -s scratch
sleep 0.5     # let pane_current_command settle before saving
tmux set-option -g @resurrect-dir $rdir
# save.sh runs with the real HOME: with any other @resurrect-dir it would write the user's own snapshots.
set -l rd (command tmux -L $sock show-option -gqv @resurrect-dir)
test "$rd" = $rdir; or begin; echo "FAIL - @resurrect-dir is [$rd], not the private dir: refusing to save"; cleanup; exit 1; end
bash ~/.tmux/plugins/tmux-resurrect/scripts/save.sh
t "save: snapshot written" "yes" (test -e $rdir/last; and echo yes; or echo no)
t "save: claude pane recorded" "Neuro-X" \
    (awk -F '\t' '$1=="pane" && $10=="claude" {print $2}' $rdir/last | sort -u | string join ',')

# Simulate the nightly reboot.
tmux kill-server 2>/dev/null
sleep 0.5   # brief settle after kill-server before the server socket clears

# ---- Restore via the REAL function: headless, so most sessions return as shells ----
# stderr silenced: the kill+restart cycle can emit harmless "server exited"/"no
# server" races; the assertions below verify the actual restored state.
__tmux_restore 2>/dev/null
t "restore: claude breadcrumb survives, others killed" "Neuro-X" \
    (tmux list-sessions -F '#{session_name}' 2>/dev/null | sort | string join ',')
t "restore: breadcrumb is a bare shell" "yes" \
    (tmux list-panes -t Neuro-X -F '#{pane_current_command}' 2>/dev/null | string match -qr '^(fish|bash|sh|zsh|dash)$'; and echo yes; or echo no)
t "restore: breadcrumb is STAMPED, so pane-cwd naming can track it" "Neuro-X" \
    (tmux show-option -qv -t Neuro-X @tmux_auto_name 2>/dev/null)
set -l ran (tmux show-option -qv -t '=Neuro-X:' @tmux_lives_claude_ran 2>/dev/null)
t "restore: breadcrumb is marked as claude's again, with the folder it came back in" $shimdir "$ran"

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
set -l rd (command tmux -L $sock show-option -gqv @resurrect-dir)
test "$rd" = $rdir; or begin; echo "FAIL - @resurrect-dir is [$rd], not the private dir: refusing to save"; cleanup; exit 1; end
bash ~/.tmux/plugins/tmux-resurrect/scripts/save.sh
t "save: the claims file lists exactly the claimed session" cli (cat $rdir/tmux-lives-claims 2>/dev/null | string join ',')
tmux kill-server 2>/dev/null
sleep 0.5
__tmux_restore 2>/dev/null
t "restore: a claimed session is not revived; an unclaimed breadcrumb is" Neuro-Y \
    (tmux list-sessions -F '#{session_name}' 2>/dev/null | sort | string join ',')

cleanup
if test $FAIL -eq 0
    echo "ALL PASS"; exit 0
else
    echo "SOME FAILED"; exit 1
end
