#!/usr/bin/env fish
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
set -g plugindir (path resolve (status dirname)/..)
source $plugindir/conf.d/tmux-lives-install.fish
set -g tmux_categorize_test 1
source $plugindir/functions/tmux-categorize.fish
set -g pass 0; set -g fail 0
function t; test "$argv[2]" = "$argv[3]"; and set -g pass (math $pass+1); or begin; set -g fail (math $fail+1); echo "FAIL: $argv[1]: expected [$argv[2]] got [$argv[3]]"; end; end
set -l out (__tmux_lives_status_lines | string collect)
t "checks fragment"    1 (string match -q '*fragment*'    -- "$out"; and echo 1; or echo 0)
t "checks categorizer" 1 (string match -q '*categorizer*' -- "$out"; and echo 1; or echo 0)
t "emits OK or MISSING" 1 (string match -qr 'OK|MISSING' -- "$out"; and echo 1; or echo 0)
set -e tmux_lives_prefix_key tmux_lives_switcher_key
t "status shows switcher keys" 1 (__tmux_lives_status_lines | string match -q '*switcher keys: prefix=*'; and echo 1; or echo 0)

# ---------------------------------------------------------------------
# The bar as tmux paints it. A client of the test server runs in a pane of a second server, whose capture-pane gives
# the bar's cells with their colors. Session aaa is plain; bbb is an app's.
# ---------------------------------------------------------------------
set -e TMUX; set -e TMUX_PANE
set -g insock test-status-in-$fish_pid
set -g outsock test-status-out-$fish_pid
set -g tstdir /tmp/tmux-lives-status-$fish_pid
mkdir -p $tstdir
function tmux; command tmux -f /dev/null -L $insock $argv; end
function outer; command tmux -f /dev/null -L $outsock $argv; end
# The bar's tick runs this instead of the categorizer, and shows that it ran.
echo 'echo TICK' > $tstdir/tmux-categorize.fish
set -g __tcz_self $tstdir/tmux-categorize.fish
# sh: zsh, as the default shell, would expand =name in a pane's command.
set -gx SHELL /bin/sh
# Named windows: an automatic name is tmux at first, then sleep, and two bars read in between would differ.
for s in aaa bbb
    tmux new-session -d -s $s -x 120 -y 6 -n win 'sleep 600'
end
tmux set -as terminal-features ',*:RGB'
tmux set -g status-style 'bg=#434841,fg=#a0a0a0'
tmux set -g window-status-format '#W'
tmux set -g window-status-current-format '#W'
tmux set -g status-right-length 60
tmux set -g @tmux_lives_status_right 'CLOCK '
tmux set -g @tmux_lives_cap_bg '#638557'
tmux set -g @tmux_lives_cap_fg '#f5f5f5'
tmux set -g @tmux_lives_text_fg '#c8d0c0'
tmux set -g @tmux_lives_prefix_color colour214
tmux set -g @tmux_lives_resize_color colour208
__tcz_status_right_install '#112233'
tmux set -g 'status-format[0]' (__tcz_status_format)
# What the Neurotto CLI gave its session before it had @tmux_lives_state.
tmux set -w -t =bbb: status-left '#[fg=#8fae6f]◆#[default] neurotto '
tmux set -w -t =bbb: status-left-length 20
tmux set -w -t =bbb: status-right '#[align=absolute-centre]#[fg=default]  #[default]#[align=right]'
tmux set -wa -t =bbb: status-right '#[fg=default]#{?window_bigger,[#{window_offset_x}#,#{window_offset_y}] ,}"#{=22:pane_title}" %H:%M %d-%b-%y'
tmux set -w -t =bbb: status-right-length 65
for s in aaa bbb
    outer new-session -d -s $s -x 120 -y 6 "env -u TMUX tmux -u -L $insock attach -t =$s"
end
function __tst_bar --argument-names session glob --description 'the painted bar of <session>'"'"'s client, colors included, once it matches <glob> (polled, ≤ 5 s)'
    set -l row
    for i in (seq 50)
        set row (outer capture-pane -ep -t "=$session:" 2>/dev/null)[-1]
        string match -q -- $glob "$row"; and break
        sleep 0.1
    end
    echo "$row"
end
function __tst_count --argument-names bar --description 'how often each of argv[2..] is in <bar>'
    for w in $argv[2..]
        count (string match -a -r -- $w "$bar")
    end | string join ' '
end
function __tst_bg --argument-names bar at --description 'the background <bar> has where <at> starts, as r;g;b'
    string match -a -r '48;2;[0-9;]+' -- (string split -m 1 -- $at "$bar")[1] | string replace '48;2;' '' | tail -n 1
end
set -l slantR (printf '\U0000e0b0'); set -l slantL (printf '\U0000e0b2')

set -l bara (__tst_bar aaa '*CLOCK TICK*')
set -l barb (__tst_bar bbb '*CLOCK TICK*')
set -l wanta (string replace aaa NAME -- "$bara"); set -l gotb (string replace bbb NAME -- "$barb")
t "bar: a session with an app's own status-right and status-left is painted like a plain one, but for the name" "$wanta" "$gotb"
t "bar: the clock and the tick's job are in each of the two bars once" "1 1 | 1 1" "$(__tst_count "$bara" CLOCK TICK) | $(__tst_count "$barb" CLOCK TICK)"
# tmux-continuum prepends its job to the global status-right once the fragment has loaded.
tmux set -g status-right '#(echo CONT)'(tmux show -gv status-right)
set -l contA (__tst_count (__tst_bar aaa '*CONT*') CONT CLOCK TICK)
set -l contB (__tst_count (__tst_bar bbb '*CLOCK TICK*') CONT CLOCK TICK)
__tcz_status_right_install '#112233'
set -l contB2 (__tst_count (__tst_bar bbb '*CONT*') CONT CLOCK TICK)
set -l contA2 (__tst_count (__tst_bar aaa '*CONT*') CONT CLOCK TICK)
t "bar: a plugin's job prepended later runs on a plain session's bar, and on the app's after the next fragment load, each job once" "1 1 1 | 0 1 1 | 1 1 1 | 1 1 1" "$contA | $contB | $contA2 | $contB2"
tmux set -g status-right (string replace '#(echo CONT)' '' -- (tmux show -gv status-right))
__tcz_status_right_install '#112233'

# @tmux_lives_state: ◆ in the app's color; an underline, which would run on into the cap if it did not end there.
set -l plain (__tst_bar bbb '* CLOCK TICK*')
tmux set -t =bbb: @tmux_lives_state '#[fg=#6fb7c9,underscore]◆ ##1 %H'
set -l st (__tst_bar bbb '*◆*')
set -l stplain (string replace -ra '\e\[[0-9;]*m' '' -- "$st" | string match -r 'bbb.*')
t "state: shown right after the name, a ## as one # and a %H as it is" 1 (string match -qr '^bbb ◆ #1 %H {9}' -- "$stplain"; and echo 1; or echo 0)
t "state: it starts in the app's color" 1 (string match -q '*bbb *'\e'[38;2;111;183;201m◆*' -- "$st"; and echo 1; or echo 0)
set -l cap0 (string match -r "\\S*$slantL.*" -- "$plain"); set -l cap1 (string match -r "\\S*$slantL.*" -- "$st")
t "state (guard): its style ends with it, so the clock cap is painted as without it" "1 $cap0" "$(test -n "$cap0"; and echo 1) $cap1"
set -l sta (__tst_bar aaa '*CLOCK TICK*')
t "state (guard): another session shows nothing" "$bara" "$sta"
# Unset or empty, the string is what it is without the feature: the name is followed by its own closing style.
set -l unset (tmux display-message -p -t =aaa: (__tcz_status_format) | string match -r 'aaa.*')
tmux set -t =aaa: @tmux_lives_state ''
set -l empty (tmux display-message -p -t =aaa: (__tcz_status_format) | string match -r 'aaa.*')
t "state (guard): unset or empty adds nothing to the string" "1 1" "$(string match -q 'aaa#[fg=default]#[align=right]*' -- "$unset"; and echo 1; or echo 0) $(string match -q 'aaa#[fg=default]#[align=right]*' -- "$empty"; and echo 1; or echo 0)"
# The prefix chevron stands before the name, the resize badge in its place.
outer send-keys -t =bbb: C-b
set -l pfx (__tst_bar bbb '*❯*' | string replace -ra '\e\[[0-9;]*m' '')
outer send-keys -t =bbb: C-b
t "state (guard): under the prefix the chevron leads, then name and state" 1 (string match -q '*❯ bbb ◆ #1*' -- "$pfx"; and echo 1; or echo 0)
# The table exists once it has a key.
tmux bind-key -T tmuxlives-resize Escape switch-client -T root
set -l cl (tmux list-clients -t =bbb -F '#{client_name}')
tmux switch-client -c $cl -T tmuxlives-resize
tmux refresh-client -S -t $cl
set -l rsz (__tst_count (__tst_bar bbb '*RESIZE*') RESIZE bbb ◆)
t "state (guard): the resize badge takes the place of name and state" "1 0 0" "$rsz"
tmux switch-client -c $cl -T root
tmux refresh-client -S -t $cl

# A long state: at 80 columns 40 characters of it after the name are wider than the middle, which tmux trims from both
# ends. The window's name makes up for the host's, so that the room is the same on every machine.
tmux new-session -d -s ccc -x 80 -y 6 -n (string repeat -n (math "max(1, 22 - "(string length -- (hostname -s))")") w) 'sleep 600'
tmux set -t =ccc: @tmux_lives_state '#[fg=#6fb7c9,underscore]1234567890##23456789012345678901234567890123456789'
outer new-session -d -s ccc -x 80 -y 6 "env -u TMUX tmux -u -L $insock attach -t =ccc"
set -l long (__tst_bar ccc '*CLOCK TICK*')
set -l longplain (string replace -ra '\e\[[0-9;]*m' '' -- "$long" | string match -r '\S*ccc.*|\d.*' | string replace -r ' {2,}.*$' '')
t "state: more than 30 columns are cut with …, a ## counted once and its style not at all, so the name stays on an 80-column bar" "ccc 1234567890#2345678901234567890…" "$longplain"
set -l capc (string match -r "\\S*$slantL.*" -- "$long")
t "state: ... and its style ends with it there too" "$cap0" "$capc"
# The clock is as wide as the session's status-right-length says, also where the bar shows our copy of it.
tmux set -w -t =bbb: status-right-length 5
set -l clk
for i in (seq 50)
    set clk (__tst_count (__tst_bar bbb '*CLOCK*') CLOCK TICK)
    test "$clk" = '1 0'; and break
    sleep 0.1
end
t "bar (guard): an app's session with status-right-length 5 shows five columns of the clock" "1 0" "$clk"
tmux set -w -t =bbb: status-right-length 65

# An alert colors the bar with status-style, as the CLI does; the slants meet the bar, whatever its color.
set -l style0 "$(__tst_bg "$bara" $slantR) $(__tst_bg "$bara" $slantL)"
tmux set -w -t =bbb: status-style 'bg=#b3332e,fg=#ffe9e9'
set -l alert (__tst_bar bbb '*48;2;179;51;46m*bbb*')
set -l style1 "$(__tst_bg "$alert" $slantR) $(__tst_bg "$alert" $slantL)"
t "style: the slants' background is the theme's bar color, and an alert's with status-style set on the session" "67;72;65 67;72;65 | 179;51;46 179;51;46" "$style0 | $style1"

outer kill-server 2>/dev/null; tmux kill-server 2>/dev/null
rm -f /tmp/tmux-(id -u)/$insock /tmp/tmux-(id -u)/$outsock
rm -rf $tstdir
functions -e tmux outer __tst_bar __tst_count __tst_bg
test $fail -eq 0; and echo "ALL PASS ($pass)"; or begin; echo "FAILED ($fail)"; exit 1; end
