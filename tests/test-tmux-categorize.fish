#!/usr/bin/env fish
# Tests for functions/tmux-categorize.fish (auto-tmux v2 categorizer).
# Run: fish tests/test-tmux-categorize.fish
# Pure tests source the script with tmux_categorize_test set (main dispatch suppressed).
# Integration tests use an isolated socket via a PATH shim (propagates to subprocesses)
# plus a fake `claude` binary so the real detection path is exercised.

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
# Which session tmux treats as "current" decides whether a bare or colon-less target
# misresolves, and an inherited TMUX/TMUX_PANE (the gate usually runs inside tmux)
# can make a wrong target land correctly by luck. Run the whole suite with neither.
set -e TMUX
set -e TMUX_PANE
# What the panes' shells run stays out of the user's fish and bash histories.
set -gx XDG_DATA_HOME $TMUX_LIVES_TEST_UVARS/data
set -gx HISTFILE $TMUX_LIVES_TEST_UVARS/bash_history
set -g FAIL 0
set -g sock test-tcz-$fish_pid
set -g shimdir /tmp/tcz-shim-$fish_pid
set -g plugindir (path resolve (status dirname)/..)
source $plugindir/conf.d/tmux-lives-install.fish

# picker-render-cost Task 3: every reload/reanchor/roll call site this suite
# exercises now runs through __tmux_lives_theme_render_cached, which resolves
# its cache directory via the tmux_lives_render_cache_dir seam (else
# XDG_CACHE_HOME, else $HOME/.cache/tmux-lives -- see
# __tmux_lives_render_cache_path). Set a WHOLE-FILE default temp dir before any
# test can reach it, so no individual assertion in this ~9000-line suite has
# to remember its own seam -- this repo has already truncated a real user file
# once by forgetting exactly that (the funcs-file leak test-tmux-install.fish's
# own I-3 guard exists for). Removed in the hygiene section at the end of this
# file, which also proves the real default was never touched (before/after
# bracket, captured here before anything runs).
set -g __tcg_real_rc_dir "$HOME/.cache/tmux-lives"
set -g __tcg_real_rc_existed_before (test -d "$__tcg_real_rc_dir"; and echo yes; or echo no)
set -g __tcg_rc_dir /tmp/tcg-rc-$fish_pid
set -gx tmux_lives_render_cache_dir $__tcg_rc_dir

# Landing Task 5: same idiom for the Claude-project-discovery seams. Exported
# (not just -g) so they reach every test tmux server this file starts, and so
# a landing app started inside one of those servers (Task 6) never reads the
# real ~/.claude/projects or writes the real ~/.cache/tmux-lives/projects.tsv.
# Removed in the hygiene section at the end, which checks the real cache for
# this run's footprint. Not its mtime: the user's own landing apps rewrite it.
set -g __tcg_real_proj_cache "$HOME/.cache/tmux-lives/projects.tsv"
set -g __tcg_real_proj_rows_before (cat "$__tcg_real_proj_cache" 2>/dev/null | string match -v -- '#*' | count)
set -gx tmux_lives_claude_projects_dir /tmp/tcg-projects-$fish_pid
set -g __tcg_proj_root $tmux_lives_claude_projects_dir
set -gx tmux_lives_project_cache /tmp/tcg-projcache-$fish_pid.tsv
# Discovery re-reads a changed directory at once, not once it has been quiet: every block expects that but the
# settle block, which erases the seam for its duration.
set -gx tmux_lives_project_settle 0

mkdir -p $shimdir
printf '#!/bin/bash\nexec /usr/bin/tmux -f /dev/null -L %s "$@"\n' $sock > $shimdir/tmux
chmod +x $shimdir/tmux
# Fake claude: compiled binary so pane_current_command shows "claude" (not "sh"),
# stays running, and /proc/pid/cmdline carries all args (incl. --name ...).
command -q gcc; or begin; echo 'ABORT: gcc required to build the fake claude'; exit 1; end
printf '#include <unistd.h>\nint main(void){while(1)sleep(1);return 0;}\n' | \
    gcc -x c - -o $shimdir/claude
set -gx PATH $shimdir $PATH
# shimdir/tmux + shimdir/claude are used by integration tests added in later tasks.

function t --description 'assert: t <desc> <expected> <actual>'
    if test "$argv[2]" = "$argv[3]"
        echo "ok   - $argv[1]"
    else
        echo "FAIL - $argv[1]: expected [$argv[2]] got [$argv[3]]"
        set -g FAIL 1
    end
end
function cleanup
    command tmux -L $sock kill-server 2>/dev/null
    rm -f /tmp/tmux-(id -u)/$sock
    # tick-call-batching task 4: the per-pass memo (session @options AND, as of
    # this task, the pane walk) is keyed by SESSION NAME, and this suite reuses
    # short names ("sA", "0", "alpha", ...) across many independently-built real
    # -L $sock fixtures. Without this, a name fetched against an EARLIER fixture
    # could satisfy a later __tcz_tmux_panes/__tcz_tmux_sess_* lookup against a
    # DIFFERENT real session that merely happens to share the name, silently
    # serving stale data instead of querying the fixture actually under test.
    # cleanup already means "the tmux state below this point may be completely
    # different" -- flushing here makes that true for the in-process read memo
    # too, mirroring __tcz_main's own flush-per-pass discipline.
    functions -q __tcz_tmux_flush; and __tcz_tmux_flush
end

set -g tmux_categorize_test 1
source $plugindir/functions/tmux-categorize.fish

# Reset the test server to a single fresh session, race-free. A `new-session` issued
# right after `kill-server` can land on the still-dying old server (which then exits —
# seen as "server exited unexpectedly"), so the new session/pane vanishes. Poll until
# the old server is actually gone before creating the new one (condition, not sleep).
function fresh_server --description 'kill the test server, wait until it is gone, then create one fresh detached session'
    command tmux -L $sock kill-server 2>/dev/null
    for i in (seq 50)
        command tmux -L $sock list-sessions >/dev/null 2>&1; or break
    end
    command tmux -L $sock new-session -d -x 120 -y 40
    # Same reasoning as cleanup's own flush, immediately above -- see its comment.
    functions -q __tcz_tmux_flush; and __tcz_tmux_flush
end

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
    # One clock read for both: two reads of a relative <when> can straddle a second.
    set -l at @(date -u -d "$when" +%s)
    __tcg_conv_lines $cwd $at $entry > $file
    touch -d $at $file
end

# ---------------------------------------------------------------------
# Pure-ish: __tcz_pane_is_claude (cmd fast-path + sh/comm fallback)
# ---------------------------------------------------------------------
t "is_claude: cmd claude -> yes" "0" (__tcz_pane_is_claude claude 1; echo $status)
$shimdir/claude --enable-auto-mode &
set -l icpid $last_pid
sleep 0.2
t "is_claude: sh wrapper + comm -> yes" "0" (__tcz_pane_is_claude sh $icpid; echo $status)
t "is_claude: fish pane -> no" "1" (__tcz_pane_is_claude fish $icpid; echo $status)
kill $icpid 2>/dev/null
# macOS: the native installer's claude is a version-named binary
# (~/.local/share/claude/versions/X.Y.Z), so tmux reports pane_current_command as
# the version (e.g. 2.1.185), NOT 'claude' — and the real claude process is a CHILD
# of the pane shell. Detection must walk the pane pid's children (comm stays claude).
fish -c "$shimdir/claude --enable-auto-mode --name Mac Ver & sleep 3" &
set -l macpid $last_pid
sleep 0.4
t "is_claude: versioned cmd + claude child -> yes" "0" (__tcz_pane_is_claude 2.1.185 $macpid; echo $status)
kill $macpid 2>/dev/null
pkill -f "$shimdir/claude.*Mac Ver" 2>/dev/null          # this run's own: another may be under way

# ---------------------------------------------------------------------
# ShellFish client detection (fake-environ seam + real /proc)
# ---------------------------------------------------------------------
set -g tmux_lives_fake_environ "LC_TERMINAL=ShellFish"
t "is_shellfish: exact env -> yes" "0" (__tcz_client_is_shellfish 999; echo $status)
set -g tmux_lives_fake_environ "TERM=xterm-256color" "HOME=/home/x"
t "is_shellfish: no LC_TERMINAL -> no" "1" (__tcz_client_is_shellfish 999; echo $status)
set -g tmux_lives_fake_environ "TERM=xterm" "LC_TERMINAL=ShellFish" "PWD=/tmp"
t "is_shellfish: among many -> yes" "0" (__tcz_client_is_shellfish 999; echo $status)
set -g tmux_lives_fake_environ "LC_TERMINAL_VERSION=42"
t "is_shellfish: VERSION key only -> no" "1" (__tcz_client_is_shellfish 999; echo $status)
set -e tmux_lives_fake_environ
# real /proc read works (HOME is always present). Deliberately NOT asserting on
# LC_TERMINAL of self: the user's own ~/.tmux.conf global default can legitimately
# put LC_TERMINAL=ShellFish in a tmux pane's environ, which would flake a self-check.
t "pid_environ: reads real /proc" 1 (string match -q '*HOME=*' -- (__tcz_pid_environ $fish_pid); and echo 1; or echo 0)

# ---------------------------------------------------------------------
# Bar-color emission (deterministic bytes to a target path)
# ---------------------------------------------------------------------
set -l bcf /tmp/tcz-bar-$fish_pid
rm -f $bcf
__tcz_emit_barcolor $bcf "#1f6feb"
set -l bcwant (printf '\033]6;settoolbar://?ver=2&color=%s\a' (printf '%s' '#1f6feb' | base64))
t "barcolor: exact escape bytes" "$bcwant" (cat $bcf)
rm -f $bcf
__tcz_emit_barcolor $bcf ""
t "barcolor: empty color writes nothing" "0" (test ! -s $bcf; echo $status)
rm -f $bcf
set -l bclong (string repeat -n 70 a)
__tcz_emit_barcolor $bcf $bclong
set -l bclongwant (printf '\033]6;settoolbar://?ver=2&color=%s\a' (printf '%s' $bclong | base64 | string join ''))
t "barcolor: long color = single OSC" "$bclongwant" (cat $bcf)
rm -f $bcf

# --- title builders ---
set -g tmux_lives_hostname macwork
t "hostname uses the seam" macwork (__tcz_hostname)
set -g __tcz_oldhome $HOME; set -g HOME /home/x
t "dir_display basenames a path" tmux-lives (__tcz_dir_display /home/x/workspace/tmux-lives)
t "dir_display shows ~ for HOME" '~' (__tcz_dir_display /home/x)
set -g HOME $__tcz_oldhome; set -e __tcz_oldhome
t "format_title plain" "[r] neurotto" (__tcz_format_title rocket neurotto 0)
t "format_title with claude" "[m] tmux-lives (C)" (__tcz_format_title macwork tmux-lives 1)
# The host is abbreviated to its first character -- the tab strip is the
# scarcest space in the UI and the host is the least surprising thing on it.
t "format_title takes only the host's first character" "[b] proj" (__tcz_format_title bigserver01 proj 0)
# Degrade to the bare dir rather than rendering an empty bracket.
t "format_title with no host at all" "proj" (__tcz_format_title "" proj 0)
t "format_title with no host, claude" "proj (C)" (__tcz_format_title "" proj 1)
set -e tmux_lives_hostname

# ---------------------------------------------------------------------
# on-attach: ShellFish branch colors the tty; non-ShellFish sources baseline
# ---------------------------------------------------------------------
set -l oaf /tmp/tcz-oa-$fish_pid
# ShellFish client -> color written to the tty path
rm -f $oaf
set -g tmux_lives_fake_environ "LC_TERMINAL=ShellFish"
__tcz_on_attach 999 $oaf "#abcdef"
t "on-attach: ShellFish writes color" "0" (test -s $oaf; echo $status)
# non-ShellFish client -> NO color written to the tty
rm -f $oaf
set -g tmux_lives_fake_environ "TERM=xterm"
__tcz_on_attach 999 $oaf "#abcdef"
t "on-attach: non-ShellFish writes no color" "0" (test ! -s $oaf; echo $status)
# non-ShellFish client -> the baseline file IS sourced (integration via the test socket)
set -l oabase /tmp/tcz-oa-baseline-$fish_pid.conf
echo 'set -g @tl_oa sourced' > $oabase
set -g tmux_lives_baseline_conf $oabase
command tmux -L $sock new-session -d -s oa 2>/dev/null
__tcz_on_attach 999 /dev/null ''
t "on-attach: non-ShellFish sources baseline" "sourced" (command tmux -L $sock show -gv @tl_oa 2>/dev/null)
command tmux -L $sock kill-server 2>/dev/null
# iTerm2 client -> color written to the tty too (mirrors the ShellFish flow)
rm -f $oaf
set -g tmux_lives_fake_environ "LC_TERMINAL=iTerm2"
__tcz_on_attach 999 $oaf "#abcdef"
t "on-attach: iTerm2 writes color" "0" (test -s $oaf; echo $status)
# iTerm2 client -> baseline is NOT re-sourced (only true non-mirrored 'other' clients get it)
command tmux -L $sock new-session -d -s oa2 2>/dev/null
command tmux -L $sock set -g @tl_oa presourced 2>/dev/null
__tcz_on_attach 999 /dev/null ''
t "on-attach: iTerm2 does not source baseline" "presourced" (command tmux -L $sock show -gv @tl_oa 2>/dev/null)
command tmux -L $sock kill-server 2>/dev/null
# dispatch path: real `fish --no-config <cat> on-attach …` (seam must be EXPORTED to reach the child)
set -l oadf /tmp/tcz-oa-dispatch-$fish_pid
rm -f $oadf
set -gx tmux_lives_fake_environ "LC_TERMINAL=ShellFish"
fish --no-config $plugindir/functions/tmux-categorize.fish on-attach 999 $oadf "#0a0a0a"
t "on-attach dispatch: ShellFish colors tty" "0" (test -s $oadf; echo $status)
set -e tmux_lives_fake_environ
rm -f $oadf
set -e tmux_lives_fake_environ
set -e tmux_lives_baseline_conf
rm -f $oaf $oabase

# ---------------------------------------------------------------------
# __tcz_tmux_load / __tcz_tmux_flush / __tcz_tmux_global / __tcz_tmux_unquote
# (tick-call-batching task 2): __tcz_ps_load's sibling — one `tmux show -g`
# snapshot per pass, memoized into per-key globals, instead of a separate
# `show -gv @tmux_lives_<key>` call for every read.
# ---------------------------------------------------------------------
fresh_server
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
command tmux set -g @tmux_lives_tabs_color '#1f6feb' 2>/dev/null
command tmux set -g @tmux_lives_heal_interval 42 2>/dev/null
t "tmux_global reads a hex-color key (tmux quotes it on the leading #)" "#1f6feb" (__tcz_tmux_global tabs_color)
t "tmux_global reads a bare-integer key" "42" (__tcz_tmux_global heal_interval)
t "tmux_global returns empty for a key that was never set" "" (__tcz_tmux_global heal_at)

# Memoization: a server-side change made AFTER the load must stay invisible
# until the next explicit flush — this is the whole point of batching (one
# read serves every accessor call for the rest of the pass), so proving the
# memo does NOT self-refresh is as important as proving it loads correctly.
command tmux set -g @tmux_lives_tabs_color '#abcdef' 2>/dev/null
t "tmux_global is memoized: a change after load stays invisible until flushed" "#1f6feb" (__tcz_tmux_global tabs_color)
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "tmux_global sees the change once flushed" "#abcdef" (__tcz_tmux_global tabs_color)

# The actual point of task 2 (extended by task 3): three accessor calls for
# three different GLOBAL keys, after one flush, must cost exactly TWO `tmux`
# invocations, not six — one `show -g` for every global key, PLUS one
# `list-sessions -F` (tick-call-batching task 3's session-scoped half, loaded
# by the same __tcz_tmux_load and therefore paid on this same first touch even
# though nothing here reads a session-scoped field). Was ONE invocation before
# task 3 added the session half.
set -g tgshim /tmp/tcz-tgshim-$fish_pid; set -g tglog /tmp/tcz-tglog-$fish_pid
rm -rf $tgshim $tglog; mkdir -p $tgshim $tglog
printf '#!/bin/bash\necho x >> %s/calls\nexec /usr/bin/tmux -f /dev/null -L %s "$@"\n' $tglog $sock > $tgshim/tmux
chmod +x $tgshim/tmux
set -g tg_path_save $PATH
set -gx PATH $tgshim $PATH
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_tmux_global tabs_color >/dev/null
__tcz_tmux_global heal_interval >/dev/null
__tcz_tmux_global heal_at >/dev/null
set -l tg_calls 0
test -f $tglog/calls; and set tg_calls (string trim -- (wc -l < $tglog/calls))
t "tmux_global: three accessor calls after one flush cost exactly two tmux invocations (show -g + list-sessions)" 2 $tg_calls
set -gx PATH $tg_path_save
rm -rf $tgshim $tglog
# This test's own accessor calls just loaded the memo from THIS block's real
# $sock server state at whatever point in the suite this runs -- flush so that
# snapshot cannot leak into any later test that forgets to flush before its
# own first memo-backed read (this bit once: every downstream __tcz_snapshot
# assertion failed en masse until this flush was added here).
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# __tcz_tmux_unquote round-tripped against REAL tmux escaping, not hand-built
# escape sequences (which this codebase has gotten subtly wrong before) —
# tmux itself produces the `show -g` quoting, so proving __tcz_tmux_global
# agrees with a direct `show -gv` on the SAME key for a variety of values is
# a stronger, less error-prone check than asserting a specific quoted string.
# Includes values beyond what any @tmux_lives_* key actually uses today
# (semicolon, space, an embedded+doubled backslash) as bonus coverage; the two
# genuinely out-of-scope shapes (a $, and a value tmux single-quote-wraps) are
# pinned separately below as a documented, known gap rather than asserted here.
fresh_server
for v in '#1f6feb' plain42 '' 'a;b' 'has space' 'back\slash'
    functions -q __tcz_tmux_flush; and __tcz_tmux_flush
    command tmux set -g @tmux_lives_rt_test "$v" 2>/dev/null
    set -l want (command tmux show -gv @tmux_lives_rt_test 2>/dev/null)
    functions -q __tcz_tmux_flush; and __tcz_tmux_flush
    set -l got (__tcz_tmux_global rt_test)
    t "tmux_unquote agrees with a direct show -gv for value: '$v'" "$want" "$got"
end

# Known, documented limitation, pinned rather than silent: neither is reachable
# for tabs_color/heal_interval/heal_at (always a bare integer or a #-led hex —
# proven above), so __tcz_tmux_unquote's docstring says it does not attempt
# either. A future change here is judged against what actually happens today,
# not a guess at it.
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
command tmux set -g @tmux_lives_rt_test 'a$b' 2>/dev/null
t "tmux_unquote known gap: a \$ inside double quotes is not unescaped" 'a\$b' (__tcz_tmux_global rt_test)
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
command tmux set -g @tmux_lives_rt_test 'quote"inside' 2>/dev/null
t "tmux_unquote known gap: tmux's single-quote wrap is not recognised" "'quote\"inside'" (__tcz_tmux_global rt_test)

command tmux set -g -u @tmux_lives_rt_test 2>/dev/null
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
command tmux -L $sock kill-server 2>/dev/null

# glob, not regex (the trap __tcz_ps_flush's own comment documents): a plain
# per-key sentinel must be gone after flush. This is the exact class of bug a
# `string match -r '^__tcz_tmux_'` mutation reintroduces — verified by hand:
# `string match -r` on a bare prefix pattern returns the MATCHED SUBSTRING
# (the literal "__tcz_tmux_" three times over, for three real names), so
# `set -e` on that erases a variable that does not exist while every real
# entry -- including this sentinel -- silently survives.
set -g __tcz_tmux_g_probe_999999 SENTINEL
set -g __tcz_tmux_loaded 1
__tcz_tmux_flush
t "tmux_flush clears a real per-key entry" "" "$__tcz_tmux_g_probe_999999"
t "tmux_flush clears the loaded sentinel too" 0 (set -q __tcz_tmux_loaded; and echo 1; or echo 0)

# pure: __tcz_tmux_unquote's own contract, independent of any tmux process
t "tmux_unquote: bare token passes through unchanged" "abc123" (__tcz_tmux_unquote "abc123")
t "tmux_unquote: two single quotes is the empty-value marker" "" (__tcz_tmux_unquote "''")

# ---------------------------------------------------------------------
# tabs-role resolution (v3 Phase 2): __tcz_tab_color resolves the live
# @tmux_lives_tabs_color option (seeded by the themed fragment, tabs-role
# sample when themed / '' under the legacy look) over the baked-in
# fallback; __tcz_recolor/__tcz_on_attach route through it.
#
# __tcz_tab_color now reads through __tcz_tmux_load's per-PASS memo (tick-
# call-batching task 2: nine `show -gv @tmux_lives_…` calls collapse to one
# `tmux show -g`) -- so unlike a live `show -gv`, a second call inside this
# same fish process will NOT see a state change unless the memo is flushed
# first. __tcz_main flushes on every entry (production is always one pass per
# process), but these three assertions call __tcz_tab_color directly, so each
# state change below gets its own explicit flush -- same idiom this file
# already uses for __tcz_ps_flush around the ps snapshot.
# ---------------------------------------------------------------------
fresh_server
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
command tmux set -g -u @tmux_lives_tabs_color 2>/dev/null
t "tab_color falls back when option unset" "#999999" (__tcz_tab_color "#999999")
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
command tmux set -g @tmux_lives_tabs_color '#6e6e22' 2>/dev/null
t "tab_color prefers the live tabs role" "#6e6e22" (__tcz_tab_color "#999999")
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
command tmux set -g @tmux_lives_tabs_color '' 2>/dev/null
t "tab_color: empty option falls back" "#999999" (__tcz_tab_color "#999999")
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
command tmux set -g -u @tmux_lives_tabs_color 2>/dev/null
command tmux -L $sock kill-server 2>/dev/null
t "recolor resolves via tab_color" yes (string match -q '*__tcz_tab_color*' -- (functions __tcz_recolor | string collect); and echo yes; or echo no)
t "on-attach resolves via tab_color" yes (string match -q '*__tcz_tab_color*' -- (functions __tcz_on_attach | string collect); and echo yes; or echo no)

# ---------------------------------------------------------------------
# Pure: name helpers
# ---------------------------------------------------------------------
t "slug: spaces -> dashes"        "TMUX-Setup-2"      (__tcz_slugify "TMUX Setup 2")
t "slug: dots/colons stripped"    "a-b-c"             (__tcz_slugify "a.b:c")
t "slug: trims edge dashes"       "mid-dle"           (__tcz_slugify "  mid dle! ")
t "slug: empty -> session"        "session"           (__tcz_slugify "...")
t "title: glyph stripped"         "TMUX Setup 2"      (__tcz_title_name "✳ TMUX Setup 2")
t "title: spinner stripped"       "TMUX Setup 2"      (__tcz_title_name "⠂ TMUX Setup 2")
# Claude Code once titled panes "<name> - <current task>" and this stripped the task. Current
# Claude Code (2.1.26x, measured 2026-09-14) titles a pane with the session name alone, and names
# themselves contain " - " ("Pingy - Mac 4"), so the strip only ever cut real names.
set -l tn_dash (__tcz_title_name "✳ Pingy - Mac 4")
t "title: a dash inside the name is kept" "Pingy - Mac 4" "$tn_dash"
set -l tn_dash2 (__tcz_title_name "✳ Pingy Android - Part 35")
t "title: a multi-word name with a dash is kept" "Pingy Android - Part 35" "$tn_dash2"
t "title: garbage -> empty"       ""                  (__tcz_title_name "Gi=1,a=q;")
set -g pn1 (__tcz_project_name /home/bitsaver/projects/neurotto)
set -g pn2 (__tcz_project_name /home/bitsaver/workspace/tmux-lives/)
set -g pn3 (__tcz_project_name "$HOME")
set -g pn4 (__tcz_project_name /tmp)
set -g pn5 (__tcz_project_name /)
set -g pn6 (__tcz_project_name "")
set -g pn7 (__tcz_project_name "/home/bitsaver/My Project")
t "project: basename of a project dir"        "neurotto"   "$pn1"
t "project: trailing slash ignored"           "tmux-lives" "$pn2"
t "project: \$HOME is not a project"          ""           "$pn3"
t "project: /tmp is not a project"            ""           "$pn4"
t "project: / is not a project"               ""           "$pn5"
t "project: empty path is not a project"      ""           "$pn6"
t "project: spaces survive (display layer)"   "My Project" "$pn7"

# ---------------------------------------------------------------------
# __tcz_git_root (pure): the walk-up-for-.git helper behind the
# project-from-pane-cwd design (2026-08-19/20, reversing session-naming's N3
# and N9). No subprocess ever -- this project spent a whole cycle removing
# exactly this shape of per-session fork (macOS pgrep -> sysmond), so a
# regression back to `git rev-parse` here would be the same class of bug.
# ---------------------------------------------------------------------
set -g grbase /tmp/tcz-gitroot-$fish_pid
rm -rf $grbase
mkdir -p $grbase/repo/.git $grbase/repo/sub/deep
mkdir -p $grbase/norepo/sub/deep
mkdir -p "$grbase/repo with spaces/.git" "$grbase/repo with spaces/sub"
t "git_root: finds the root from a nested subdirectory" "$grbase/repo" \
    (__tcz_git_root $grbase/repo/sub/deep)
t "git_root: the repo root itself resolves to itself" "$grbase/repo" \
    (__tcz_git_root $grbase/repo)
t "git_root: no repo anywhere in the chain -> nothing" "" \
    (__tcz_git_root $grbase/norepo/sub/deep)
t "git_root: a path with spaces survives" "$grbase/repo with spaces" \
    (__tcz_git_root "$grbase/repo with spaces/sub")
t "git_root: trailing slash ignored" "$grbase/repo" \
    (__tcz_git_root "$grbase/repo/sub/deep/")
t "git_root: empty path -> nothing" "" (__tcz_git_root "")

# A linked worktree or a submodule carries .git as a regular FILE, not a
# directory (it holds a `gitdir:` pointer). A `test -d` probe misses both, and
# a pane inside one then falls back to the deepest directory's own basename --
# precisely the failure the walk exists to fix. This project uses `git
# worktree` for its own isolated builds, so it is a live case, not a hypothetical.
mkdir -p $grbase/wtree/sub
printf 'gitdir: %s/repo/.git/worktrees/wtree\n' $grbase > $grbase/wtree/.git
t "git_root: a .git FILE (worktree/submodule) is a repo root too" "$grbase/wtree" \
    (__tcz_git_root $grbase/wtree/sub)

# Boundary: must never walk ABOVE $HOME, even when a repo genuinely exists
# one level up. Fake $HOME so the fixture is self-contained and does not
# depend on where this checkout or the real $HOME happen to sit.
set -g grhome $grbase/homeworld
mkdir -p $grhome/.git $grhome/home/sub/deep
set -g __tcz_grhome_save $HOME
set -g HOME $grhome/home
t "git_root: does not escape above \$HOME to find an outer repo" "" \
    (__tcz_git_root $HOME/sub/deep)
# ...but a repo genuinely INSIDE $HOME's own subtree is still found.
mkdir -p $HOME/sub/inner/.git $HOME/sub/inner/deeper
t "git_root: a repo inside \$HOME's own subtree is still found" "$HOME/sub/inner" \
    (__tcz_git_root $HOME/sub/inner/deeper)
set -g HOME $__tcz_grhome_save
set -e __tcz_grhome_save grhome

# Boundary: a path with no repo and OUTSIDE $HOME's tree must stop at / and
# return nothing, not loop or error.
t "git_root: no repo, outside \$HOME, stops at / -> nothing" "" \
    (__tcz_git_root $grbase/norepo/sub/deep)

# No subprocess: stub `git` as a function and prove it is never invoked.
set -g grforkmarker /tmp/tcz-gitroot-forked-$fish_pid
rm -f $grforkmarker
function git; touch $grforkmarker; end
__tcz_git_root $grbase/repo/sub/deep >/dev/null
t "git_root: never forks a git subprocess" "no" \
    (test -e $grforkmarker; and echo yes; or echo no)
functions -e git
rm -f $grforkmarker
set -e grforkmarker

# __tcz_project_name end to end: the walk exists for exactly one case (a
# nested subdir whose OWN basename is useless, e.g. .../pingy-android/user)
# -- confirm the project name comes from the REPO ROOT's basename, not the
# pane cwd's own.
t "project: nested subdir resolves to the git root's basename, not its own" "repo" \
    (__tcz_project_name $grbase/repo/sub/deep)
t "project: no repo -> falls back to the path's own basename (unchanged)" "deep" \
    (__tcz_project_name $grbase/norepo/sub/deep)

# A walk result that LANDS on a generic directory ($HOME, /, /tmp, /var/tmp)
# counts as "no repo found", not as a project. With a dotfiles repo at
# $HOME/.git -- an ordinary setup -- every non-repo subdirectory of home would
# otherwise resolve to the home directory's own basename, and they would all
# then collide into name / name-2 / name-3 via __tcz_unique: materially worse
# than the gen-N they replace. Falling back to the path's OWN basename (rather
# than yielding nothing) is the consistent reading: __tcz_project_name already
# yields nothing for a generic INPUT path, and "no repo found -> basename" is
# its documented fallback. Fake $HOME -- same idiom as the boundary tests
# above -- rather than create a real $HOME/.git on this machine.
mkdir -p $grbase/dotfiles/.git $grbase/dotfiles/notarepo/sub
set -g __tcz_grhome_save2 $HOME
set -g HOME $grbase/dotfiles
t "project: a .git at a generic root is not a project (basename instead)" "sub" \
    (__tcz_project_name $grbase/dotfiles/notarepo/sub)
# The exclusion belongs to __tcz_project_name, not to the walk: __tcz_git_root
# still reports what it found, so a future caller wanting the raw root gets it.
t "git_root: still reports a generic-root repo (the exclusion is the caller's)" "$grbase/dotfiles" \
    (__tcz_git_root $grbase/dotfiles/notarepo/sub)
set -g HOME $__tcz_grhome_save2
set -e __tcz_grhome_save2
rm -rf $grbase
set -e grbase

# --- chooser v2: one generic-folder list (__tcz_generic_dir) for naming, discovery and the busy check ---
set -l gd_had_tmpdir (set -q TMPDIR; and echo 1; or echo 0)
set -l gd_tmpdir_save "$TMPDIR"
set -l gdt /tmp/tcz-gd-$fish_pid
rm -rf $gdt; mkdir -p $gdt/tmpdir/.git $gdt/tmpdir/sub
set -gx TMPDIR $gdt/tmpdir/
set -l gd1 (__tcz_project_name /private/tmp)
set -l gd2 (__tcz_project_name /private/var/tmp)
set -l gd3 (__tcz_project_name /var/folders/ab/cd1234/T)
set -l gd4 (__tcz_project_name /var/folders/ab/cd1234/T/scratch)
set -l gd5 (__tcz_project_name $gdt/tmpdir)
set -l gd6 (__tcz_project_name $gdt/tmpdir/sub)
set -l gd7 (__tcz_project_name /tmp/tcz-gd-plain)
if test $gd_had_tmpdir = 1; set -gx TMPDIR $gd_tmpdir_save; else; set -e TMPDIR; end
rm -rf $gdt
t "generic: macOS /private/tmp is not a project" "" "$gd1"
t "generic: /private/var/tmp is not a project" "" "$gd2"
t "generic: a /var/folders temp folder is not a project" "" "$gd3"
t "generic: nor is anything below /var/folders" "" "$gd4"
t "generic: \$TMPDIR (trailing slash and all) is not a project" "" "$gd5"
t "generic: a walk that lands on \$TMPDIR's .git found no repo (own basename)" sub "$gd6"
t "generic (non-regression): a folder inside /tmp is still a project" tcz-gd-plain "$gd7"
set -l gdp
for p in / '' $HOME $HOME/ /tmp/ /var/folders /private/var/folders/x/y
    __tcz_generic_dir "$p"; and set -a gdp y; or set -a gdp n
end
t "generic_dir: /, empty, \$HOME, \$HOME/, /tmp/, /var/folders, below /private/var/folders" "y y y y y y y" "$gdp"
set -l gdn (functions -q __tcz_generic_dir; and echo defined; or echo undefined)
for p in /tmp/x /var/foldersx $HOME/projects /privatetmp
    __tcz_generic_dir "$p"; and set -a gdn y; or set -a gdn n
end
t "generic_dir: a folder inside /tmp, a look-alike, a home subfolder" "defined n n n n" "$gdn"
set -l gdbody_list (functions __tcz_generic_dir 2>/dev/null | string collect)
set -l gdbody_disc (functions __tcz_claude_projects | string collect)
set -l gdbody_name (functions __tcz_project_name | string collect)
set -l gdbody_model (functions __tcz_landing_model | string collect)
# The list is the global __tcz_generic_folders: __tcz_generic_dir and discovery's skip read it, and no body spells a folder.
set -l gdl (contains -- /private/tmp $__tcz_generic_folders; and string match -q '*$__tcz_generic_folders*' -- "$gdbody_list"; and echo 1; or echo 0)
set -l gdd (string match -q '*$__tcz_generic_folders*' -- "$gdbody_disc"; and echo 1; or echo 0)
set -l gdl2 (string match -q '*/private/tmp*' -- "$gdbody_list" "$gdbody_disc"; and echo 1; or echo 0)
set -l gdn2 (string match -q '*/var/tmp*' -- "$gdbody_name"; and echo 1; or echo 0)
set -l gdm (string match -q '*/var/tmp*' -- "$gdbody_model"; and echo 1; or echo 0)
t "generic: the folder list is spelled once (naming and the busy check call __tcz_generic_dir; it and discovery read __tcz_generic_folders)" "1 1 0 0 0" "$gdl $gdd $gdl2 $gdn2 $gdm"

# --- chooser v2: a conversation's folder -> its project (__tcz_claude_project_of) ---
set -l po /tmp/tcz-po-$fish_pid
rm -rf $po
mkdir -p $po/repo/.git/worktrees/wt $po/repo/.git/worktrees/wt2 $po/repo/.git/modules/mod $po/repo/sub/deep \
    $po/wt/src $po/wt2 $po/repo/.claude/worktrees/fade $po/repo/mod/x $po/plain/sub
printf 'gitdir: %s/repo/.git/worktrees/wt\n' $po > $po/wt/.git
printf 'gitdir: ../repo/.git/worktrees/wt2\n' > $po/wt2/.git
printf 'gitdir: %s/repo/.git/worktrees/fade\n' $po > $po/repo/.claude/worktrees/fade/.git
printf 'gitdir: ../.git/modules/mod\n' > $po/repo/mod/.git
set -l po1 (__tcz_claude_project_of $po/repo/sub/deep)
set -l po2 (__tcz_claude_project_of $po/wt/src)
set -l po3 (__tcz_claude_project_of $po/wt2)
set -l po4 (__tcz_claude_project_of $po/repo/.claude/worktrees/fade)
set -l po5 (__tcz_claude_project_of $po/repo/.claude/worktrees/gone)
set -l po6 (__tcz_claude_project_of $po/repo/mod/x)
set -l po7 (__tcz_claude_project_of $po/plain/sub)
t "project_of: a folder inside a repo -> the repo root" $po/repo "$po1"
t "project_of: a linked worktree -> its main repository" $po/repo "$po2"
t "project_of: a worktree with a relative gitdir -> its main repository" $po/repo "$po3"
t "project_of: a worktree kept inside its own repo (.claude/worktrees) -> that repo" $po/repo "$po4"
t "project_of: a removed worktree's folder walks up to its repo" $po/repo "$po5"
t "project_of: a submodule is its own project (its gitdir is no worktree)" $po/repo/mod "$po6"
t "project_of: no repo -> the folder itself" $po/plain/sub "$po7"
set -l pog
for p in $po/plain / /tmp /private/tmp $HOME
    set -l r (__tcz_claude_project_of $p)
    set -a pog "[$r]"
end
t "project_of: generic folders are never projects" "[$po/plain] [] [] [] []" "$pog"
set -g __tcz_po_home_save $HOME
set -g HOME $po/home
mkdir -p $HOME/.git $HOME/projects/foo $HOME/workspace $HOME/Work/myEMS/api/.git $HOME/Work/myEMS/api/src
set -l poh
for p in $HOME/projects/foo $HOME/projects $HOME/workspace $HOME/Work $HOME/Work/myEMS $HOME/Work/myEMS/api/src $HOME
    set -l r (__tcz_claude_project_of $p)
    set -a poh "[$r]"
end
set -g HOME $__tcz_po_home_save
set -e __tcz_po_home_save
t "project_of: group roots and a dotfiles \$HOME are never projects; what is inside them is" \
    "[$po/home/projects/foo] [] [] [] [$po/home/Work/myEMS] [$po/home/Work/myEMS/api] []" "$poh"
set -g pofork /tmp/tcz-po-forked-$fish_pid
rm -f $pofork
function git; touch $pofork; end
__tcz_claude_project_of $po/wt/src >/dev/null
functions -e git
t "project_of (non-regression): never forks a git subprocess" no (test -e $pofork; and echo yes; or echo no)
rm -f $pofork; set -e pofork
mkdir -p $po/locked
printf 'gitdir: %s/repo/.git/worktrees/wt\n' $po > $po/locked/.git
chmod 000 $po/locked/.git
if test -r $po/locked/.git
    echo "SKIP: project_of's unreadable .git needs a non-root run"
else
    set -l polk (fish --no-config -c "set -g tmux_categorize_test 1; source $plugindir/functions/tmux-categorize.fish; __tcz_claude_project_of $po/locked" 2>&1)
    t "project_of: an unreadable .git prints nothing and keeps its folder" $po/locked "$polk"
end
chmod 600 $po/locked/.git
rm -rf $po

set -g dn1 (__tcz_display_name claude  neurotto "Fix the picker lag")
set -g dn2 (__tcz_display_name claude  neurotto "")
set -g dn3 (__tcz_display_name claude  ""        "Fix the picker lag")
set -g dn4 (__tcz_display_name running neuro     node)
set -g dn5 (__tcz_display_name general neuro     "")
set -g dn6 (__tcz_display_name general ""        "")
t "display: claude is project then task"      "neurotto · Fix the picker lag" "$dn1"
t "display: claude with no task is project"   "neurotto"                      "$dn2"
t "display: no project falls back to task"    "Fix the picker lag"            "$dn3"
t "display: running IGNORES the process name" "neuro"                         "$dn4"
t "display: general is the project"           "neuro"                         "$dn5"
t "display: nothing to show -> empty"         ""                              "$dn6"

# ---------------------------------------------------------------------
# __tcz_dup_ordinal: pure duplicate-ordinal suffix (spec 2026-08-19). argv
# rows are "claimed\tname\tdisplay" (display LAST/greedy, so an embedded
# literal tab in a claim survives -- same convention __tcz_snapshot itself
# uses for field 5, see the "literal tab" test further down).
# ---------------------------------------------------------------------
t "dup: the function exists" 1 (functions -q __tcz_dup_ordinal; and echo 1; or echo 0)
t "dup: a single session gets no ordinal" "tmux-lives" \
    (__tcz_dup_ordinal (printf '0\talpha\ttmux-lives'))
set -g do2 (__tcz_dup_ordinal (printf '0\tzulu\ttmux-lives') (printf '0\talpha\ttmux-lives'))
t "dup: two duplicates, row 1 (zulu, sorted 2nd) -> [2]" "tmux-lives [2]" "$do2[1]"
t "dup: two duplicates, row 2 (alpha, sorted 1st) -> [1]" "tmux-lives [1]" "$do2[2]"
set -g do3 (__tcz_dup_ordinal (printf '0\tcarol\tX') (printf '0\talice\tX') (printf '0\tbob\tX'))
t "dup: triple duplicate, row 1 (carol, sorted 3rd) -> [3]" "X [3]" "$do3[1]"
t "dup: triple duplicate, row 2 (alice, sorted 1st) -> [1]" "X [1]" "$do3[2]"
t "dup: triple duplicate, row 3 (bob, sorted 2nd) -> [2]"   "X [2]" "$do3[3]"
set -g do5 (__tcz_dup_ordinal (printf '0\ts1\tneurotto · Fix the lag') (printf '0\ts2\tneurotto'))
t "dup: a claude task display isn't grouped with a bare-project sibling (row 1)" "neurotto · Fix the lag" "$do5[1]"
t "dup: a claude task display isn't grouped with a bare-project sibling (row 2)" "neurotto" "$do5[2]"
set -g do4 (__tcz_dup_ordinal (printf '1\tclaimed\tSame') (printf '0\tother\tSame'))
t "dup: a claimed row is never renumbered" "Same" "$do4[1]"
t "dup: a claimed row is excluded from a sibling's own group count too" "Same" "$do4[2]"
set -e do2 do3 do4 do5

# ---------------------------------------------------------------------
# __tcz_display_current: pure write-guard tolerance for a bracketed
# duplicate ordinal (spec 2026-08-19) -- <computed> <stored> <narrowed>.
# The tick (__tcz_snapshot, unnarrowed) owns ordinal assignment; a narrowed
# fish_postexec pass composes a bare display and must not treat that as a
# change, or every command would strip the tick's suffix right back off --
# the exact per-tick set-option churn on an option the status bar reads
# that caused the ShellFish cursor-flicker bug elsewhere in this file.
# ---------------------------------------------------------------------
t "dispcur: the function exists" 1 (functions -q __tcz_display_current; and echo 1; or echo 0)
t "dispcur: exact match, narrowed -> current" 0 (__tcz_display_current "X" "X" 1; echo $status)
t "dispcur: exact match, unnarrowed -> current" 0 (__tcz_display_current "X" "X" ""; echo $status)
# THE genuinely new behavior -- these are RED against a stub/exact-match-only
# comparison, since "X" != "X [1]".
t "dispcur: narrowed pass tolerates a single-digit ordinal" 0 \
    (__tcz_display_current "X" "X [1]" 1; echo $status)
t "dispcur: narrowed pass tolerates a multi-digit ordinal" 0 \
    (__tcz_display_current "X" "X [12]" 1; echo $status)
# Guards / non-regression pins below -- NOT expected to be red pre-fix (a
# naive exact-match comparison already rewrites in every one of these
# cases too); kept and mutation-tested so a future over-broad tolerance
# regex can't silently swallow a real change.
t "dispcur: unnarrowed pass does NOT tolerate a stale ordinal (must heal within one tick)" 1 \
    (__tcz_display_current "X" "X [1]" ""; echo $status)
t "dispcur: narrowed pass does not swallow a genuinely different base (over-correction guard)" 1 \
    (__tcz_display_current "Y" "X [1]" 1; echo $status)
t "dispcur: narrowed pass rejects trailing garbage after the bracket" 1 \
    (__tcz_display_current "X" "X [1] extra" 1; echo $status)
t "dispcur: narrowed pass rejects a non-digit inside the brackets" 1 \
    (__tcz_display_current "X" "X [abc]" 1; echo $status)
t "dispcur: narrowed pass requires the space before the bracket" 1 \
    (__tcz_display_current "X" "X[1]" 1; echo $status)

# ---------------------------------------------------------------------
# __tcz_unquote: undo a typed `claude --name "..."` surrounding quote pair
# before it reaches the display -- the preexec-captured raw text is the
# command line AS TYPED (quotes and all), while the tick's own extraction
# (/proc argv) never carries them, so without this the instant claim
# display and the tick's display visibly disagree for one tick.
# ---------------------------------------------------------------------
t "unquote: double-quoted pair stripped"    "Fix the picker lag" (__tcz_unquote '"Fix the picker lag"')
t "unquote: single-quoted pair stripped"    "Fix the picker lag" (__tcz_unquote "'Fix the picker lag'")
t "unquote: no quotes -> unchanged"         "Fix the picker lag" (__tcz_unquote "Fix the picker lag")
t "unquote: unmatched leading quote -> unchanged" '"Fix the picker lag' (__tcz_unquote '"Fix the picker lag')
t "unquote: mismatched quote types -> unchanged"  '"Fix the picker lag'"'" (__tcz_unquote '"Fix the picker lag'"'")
t "unquote: interior quote (not surrounding) -> unchanged" 'Fix "the" picker' (__tcz_unquote 'Fix "the" picker')
t "unquote: empty quoted pair -> empty"     ""                    (__tcz_unquote '""')
t "unquote: empty input -> empty"           ""                    (__tcz_unquote "")
t "unquote: single quote char alone -> unchanged" '"' (__tcz_unquote '"')
# Matching first/last chars that are NOT quote characters must never strip —
# this is the specific check that distinguishes "surrounding quotes" from
# "any matching bookend char", and nothing above exercises it.
t "unquote: matching non-quote bookend chars -> unchanged" 'aFix the picker laga' (__tcz_unquote 'aFix the picker laga')

t "free_gen: empty -> gen-1"        "gen-1" (__tcz_free_name gen)
t "free_gen: gen-1 taken -> gen-2"  "gen-2" (__tcz_free_name gen gen-1)
t "free_gen: skips gaps"            "gen-2" (__tcz_free_name gen gen-1 gen-3)
t "owned: gen-N"                    "0" (__tcz_owned gen-2; echo $status)
t "owned: legacy numeric"           "0" (__tcz_owned 4; echo $status)
t "owned: hand name (no stamp)"     "1" (__tcz_owned mydev; echo $status)
t "unique: free name unchanged"   "lnav"              (__tcz_unique lnav work 0)
t "unique: collision suffixed"    "lnav-2"            (__tcz_unique lnav lnav work)
t "unique: counts up"             "lnav-3"            (__tcz_unique lnav lnav lnav-2)
t "slug: already clean -> unchanged"   "lnav"          (__tcz_slugify "lnav")
t "slug: multi-arg joined"             "foo-bar"       (__tcz_slugify foo bar)
t "slug: leading dash stripped"        "foo"           (__tcz_slugify "-foo")
t "slug: ' - ' collapses to one dash"  "Pingy-Android-Part-12" (__tcz_slugify "Pingy Android - Part 12")
t "slug: repeated dashes collapse"     "a-b"           (__tcz_slugify "a -- b")
t "title: variation-selector glyph ok" "TMUX Setup 2"  (__tcz_title_name "✳️ TMUX Setup 2")
t "unique: desired ending in -2"       "lnav-2-2"      (__tcz_unique lnav-2 lnav-2)

# ---------------------------------------------------------------------
# __tcz_cmdline_name: --name extraction from a live (fake) claude process
# ---------------------------------------------------------------------
$shimdir/claude --enable-auto-mode --name TMUX Setup 2 &
set -l fakepid $last_pid
sleep 0.2
t "cmdline: --name extracted (multi-word)" "TMUX Setup 2" (__tcz_cmdline_name $fakepid)
kill $fakepid 2>/dev/null
$shimdir/claude --enable-auto-mode &
set -l fakepid2 $last_pid
sleep 0.2
t "cmdline: no --name -> empty" "" (__tcz_cmdline_name $fakepid2)
kill $fakepid2 2>/dev/null
t "cmdline: bogus pid -> empty" "" (__tcz_cmdline_name 99999999)

$shimdir/claude --enable-auto-mode --name Flag Tail --resume &
set -l fakepid3 $last_pid
sleep 0.2
t "cmdline: trailing flags stripped" "Flag Tail" (__tcz_cmdline_name $fakepid3)
kill $fakepid3 2>/dev/null
# child path: pass the PARENT pid; claude is its direct child (pgrep -P branch)
fish -c "$shimdir/claude --enable-auto-mode --name Child Test & sleep 3" &
set -l parentpid $last_pid
sleep 0.4
t "cmdline: found via child pgrep" "Child Test" (__tcz_cmdline_name $parentpid)
kill $parentpid 2>/dev/null
pkill -f "$shimdir/claude.*Child Test" 2>/dev/null

# ---------------------------------------------------------------------
# __tcz_snapshot (integration, isolated socket via PATH shim)
# ---------------------------------------------------------------------
cleanup
# c1/c_title pin -c $HOME (a generic, excluded dir) so their display isolates
# the --name/title extraction under test from project-name composition, which
# has its own dedicated coverage below (snapshot: running session displays
# the PROJECT) and in the __tcz_project_name/__tcz_display_name unit tests.
tmux new-session -d -s c1 -c $HOME "$shimdir/claude --enable-auto-mode --name TMUX Setup 2"
tmux new-session -d -s r1 -c /tmp 'sleep 1000'
tmux new-session -d -s g1 -c $HOME
sleep 0.5     # let pane_current_command settle
t "snap: categories"  "c1	claude,g1	general,r1	running" \
    (__tcz_snapshot | cut -f1,2 | sort | string join ',')
t "snap: claude display from --name" "TMUX Setup 2" \
    (__tcz_snapshot | string match -e 'c1	*' | cut -f5)
# Re-scoped 2026-08-18 (fix wave): a project/task-less display is NOT the
# empty string these used to pin — __tcz_display_name returns nothing, but
# __tcz_snapshot now falls back to the tmux session name so field 5 is never
# blank (a blank field desyncs __tcz_menu_args' display-menu argv and blanks
# a picker row). The user-visible outcome is the row shows the session name.
t "snap: running display falls back to the session name for a generic (excluded) cwd" "r1" \
    (__tcz_snapshot | string match -e 'r1	*' | cut -f5)
t "snap: general display falls back to the session name for a generic (excluded) cwd" "g1" \
    (__tcz_snapshot | string match -e 'g1	*' | cut -f5)
t "snap: detached flag"              "0" \
    (__tcz_snapshot | string match -e 'c1	*' | cut -f3)

# --- __tcz_popup_list_lines (integration, item 1 regression coverage): a
# no-project session must render a NON-BLANK row, not just a padded border
# with nothing readable in it. Reuses the still-live r1/g1 fixture above.
set -l povl (__tcz_overview | __tcz_popup_list_lines 30 0 '' | string join "\n")
t "popup: no-project running row is non-blank (shows the session name)" yes \
    (string match -q '*r1*' -- "$povl"; and echo yes; or echo no)
t "popup: no-project general row is non-blank (shows the session name)" yes \
    (string match -q '*g1*' -- "$povl"; and echo yes; or echo no)

# --- __tcz_menu_args / display-menu (integration, item 1 regression coverage):
# a no-project session's item label must never be empty. An empty menu-item
# NAME is tmux's own SEPARATOR shape (name only; key/command are meant to be
# omitted for it) — so tmux silently consumes the NEXT triple's key/command as
# belonging to that empty-named separator, desyncing every remaining item and
# erroring on the trailing incomplete group. Reproduced live pre-fix: rc=1,
# "not enough arguments" — the WHOLE menu refuses to open for one detached
# no-project session. This needs a REAL attached client: tmux only walks the
# item list after resolving a target client, so a clientless call fails
# earlier with "no current client" regardless of the args, which would mask
# this bug entirely. Dedicated minimal fixture (one no-project session) so
# the item's array index is unambiguous: header (1-3) + item (4-6). Started
# with -f /dev/null and a plain `sleep`, NOT the bare login shell: the shell
# defaults to the user's own REAL (fisher-installed) fish config, whose live
# tmux-lives hooks fire the instant a real client attaches and genuinely
# destabilize this throwaway socket — reproduced (server gone within ~1s of
# attach) and confirmed fixed by both changes together.
cleanup
tmux -f /dev/null new-session -d -s g2 -c $HOME 'sleep 60'
sleep 0.5
set -l menu_args2
__tcz_overview | __tcz_menu_args | while read -l a
    set -a menu_args2 "$a"
end
t "menu: no-project session label is non-empty" "yes" \
    (test -n "$menu_args2[4]"; and echo yes; or echo no)
env TERM=xterm-256color script -qec "tmux attach" /dev/null >/dev/null 2>&1 &
set -l menu_n 0
while test $menu_n -lt 25; and test (tmux list-clients 2>/dev/null | count) -eq 0
    sleep 0.2
    set menu_n (math $menu_n + 1)
end
set -l menu_client (tmux list-clients -F '#{client_name}' 2>/dev/null | head -1)
set -l menu_out (tmux display-menu -c "$menu_client" -- $menu_args2 2>&1)
set -l menu_rc $status
t "menu: real display-menu opens for a no-project session (rc 0)" "0" "$menu_rc"
t "menu: no 'not enough arguments' desync" "" \
    (string match -e 'not enough arguments' -- "$menu_out")
set -e menu_args2 menu_client menu_out menu_rc menu_n
cleanup

# display fallbacks: no --name -> gated title; unusable title with a project dir -> project name
cleanup
mkdir -p /tmp/tcz-myproj-$fish_pid
tmux new-session -d -s c_title -c $HOME "$shimdir/claude --enable-auto-mode"
tmux select-pane -t c_title: -T "✳ My Work Project"
tmux new-session -d -s c_cwd -c /tmp/tcz-myproj-$fish_pid "$shimdir/claude --enable-auto-mode"
tmux select-pane -t c_cwd: -T ""
sleep 0.5
t "snap: claude display from title" "My Work Project" \
    (__tcz_snapshot | string match -e 'c_title	*' | cut -f5)
t "snap: claude display from cwd"   "tcz-myproj-$fish_pid" \
    (__tcz_snapshot | string match -e 'c_cwd	*' | cut -f5)
rm -rf /tmp/tcz-myproj-$fish_pid
cleanup
t "snap: no server -> empty" "" (__tcz_snapshot | string join ',')

# tick-call-batching task 4 follow-up: the two assertions just above exercise
# __tcz_snapshot's OWN local title aggregation ($ctitle, used for the DISPLAY
# field) -- a separate mechanism from the NEW shared pane-walk memo
# (__tcz_tmux_pane_title, populated by __tcz_snapshot's prefill and consumed by
# __tcz_set_claude_opt via __tcz_tmux_panes). Nothing above touches @tmux_lives_claude,
# so nothing above can catch a broken title stash on the memo side -- confirmed
# unable to: mutating `set -ga __tcz_tmux_pane_title "$f[5]"` to always store empty
# left all 1161 pre-follow-up assertions green. This one goes through the real
# __tcz_categorize -> __tcz_snapshot (prefill) -> __tcz_set_claude_opt path with a
# claude pane that has NO --name (so the readable name can only come from the
# TITLE, via the memo) and checks the option __tcz_set_claude_opt actually writes.
cleanup
tmux new-session -d -s titleclaude -c $HOME "$shimdir/claude --enable-auto-mode"
tmux select-pane -t titleclaude: -T "✳ Title Only Task"
sleep 0.5
__tcz_categorize
t "categorize: a claude name sourced from the pane TITLE (no --name) reaches @tmux_lives_claude via the snapshot prefill" \
    "Title Only Task" (tmux show-option -qv -t titleclaude @tmux_lives_claude 2>/dev/null)
cleanup

# ---------------------------------------------------------------------
# Boring-command deprioritization: a session whose only non-shell pane
# command is a pager/tailer (tail/less/watch/cat/more/bat) must NOT count
# as "running" — it falls through to general (dir-named). A session
# running a real program must still be categorized "running" (guard
# must not over-reach).
# ---------------------------------------------------------------------
cleanup
# Separate project dirs for b1/real1 (not the original shared one): sharing a
# dir made them a duplicate-display PAIR once the 2026-08-19 ordinal feature
# landed, which would have suffixed b1's display and broken the "= dir
# basename" assertion below for a reason unrelated to what it tests. Keeping
# them apart preserves this fixture's original, narrower intent.
mkdir -p $HOME/tcz-boring-$fish_pid $HOME/tcz-real-$fish_pid
tmux new-session -d -s b1 -c $HOME/tcz-boring-$fish_pid 'tail -f /dev/null'
tmux new-session -d -s real1 -c $HOME/tcz-real-$fish_pid "node -e 'setInterval(function(){}, 1000)'"
sleep 0.5
t "snap: boring command -> general (not running)" "general" \
    (__tcz_snapshot | string match -e 'b1	*' | cut -f2)
t "snap: boring display = dir basename (not tail)" "tcz-boring-$fish_pid" \
    (__tcz_snapshot | string match -e 'b1	*' | cut -f5)
t "snap: real program -> still running (guard doesn't over-reach)" "running" \
    (__tcz_snapshot | string match -e 'real1	*' | cut -f2)
rm -rf $HOME/tcz-boring-$fish_pid $HOME/tcz-real-$fish_pid
cleanup

# ---------------------------------------------------------------------
# __tcz_snapshot displays the PROJECT (dir basename), never the process
# name, for a running session — the naming redesign's first wiring.
# ---------------------------------------------------------------------
cleanup
mkdir -p $HOME/tcz-proj-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-proj-$fish_pid 'sleep 500'
sleep 0.5
set -g snap_disp (__tcz_snapshot | string match -e '0	*' | cut -f5)
set -g snap_arity (__tcz_snapshot | head -1 | awk -F'\t' '{print NF}')
t "snapshot: running session displays the PROJECT, not the command" "tcz-proj-$fish_pid" "$snap_disp"
t "snapshot: row still has exactly 5 fields"                        5 "$snap_arity"
rm -rf $HOME/tcz-proj-$fish_pid
cleanup

# End-to-end "project · task" composition through __tcz_snapshot itself — the
# spec's headline example (a claude session gets "<project> · <task>"). Task 2
# unit-tests __tcz_display_name's composition directly; this is the only place
# that proves it actually survives field 5, the -m 4 greedy split, and every
# consumer, for a REAL claude session with both a project dir and a --name.
cleanup
mkdir -p $HOME/tcz-ptask-$fish_pid
tmux new-session -d -s pt -c $HOME/tcz-ptask-$fish_pid "$shimdir/claude --enable-auto-mode --name Fix the picker lag"
sleep 0.5
t "snapshot: claude project · task composition, end to end" "tcz-ptask-$fish_pid · Fix the picker lag" \
    (__tcz_snapshot | string match -e 'pt	*' | cut -f5)
rm -rf $HOME/tcz-ptask-$fish_pid
cleanup

# ---------------------------------------------------------------------
# __tcz_snapshot: duplicate displays get a bracketed ordinal (spec
# 2026-08-19). Two sessions started in the same project compose the SAME
# display -- the picker and tab title must still tell them apart.
# ---------------------------------------------------------------------
cleanup
mkdir -p $HOME/tcz-dupdisp-$fish_pid
tmux new-session -d -s zulu -c $HOME/tcz-dupdisp-$fish_pid 'sleep 500'
tmux new-session -d -s alpha -c $HOME/tcz-dupdisp-$fish_pid 'sleep 500'
sleep 0.5
t "snap: duplicate, sorted-first session name -> [1]" "tcz-dupdisp-$fish_pid [1]" \
    (__tcz_snapshot | string match -e 'alpha	*' | cut -f5)
t "snap: duplicate, sorted-second session name -> [2]" "tcz-dupdisp-$fish_pid [2]" \
    (__tcz_snapshot | string match -e 'zulu	*' | cut -f5)
tmux kill-session -t "=zulu"
sleep 0.3
t "snap: dropping back to one member removes the ordinal" "tcz-dupdisp-$fish_pid" \
    (__tcz_snapshot | string match -e 'alpha	*' | cut -f5)
rm -rf $HOME/tcz-dupdisp-$fish_pid
cleanup

mkdir -p $HOME/tcz-triple-$fish_pid
tmux new-session -d -s cc -c $HOME/tcz-triple-$fish_pid 'sleep 500'
tmux new-session -d -s aa -c $HOME/tcz-triple-$fish_pid 'sleep 500'
tmux new-session -d -s bb -c $HOME/tcz-triple-$fish_pid 'sleep 500'
sleep 0.5
t "snap: triple duplicate, ordinal by sorted name (aa -> [1])" "tcz-triple-$fish_pid [1]" \
    (__tcz_snapshot | string match -e 'aa	*' | cut -f5)
t "snap: triple duplicate, ordinal by sorted name (bb -> [2])" "tcz-triple-$fish_pid [2]" \
    (__tcz_snapshot | string match -e 'bb	*' | cut -f5)
t "snap: triple duplicate, ordinal by sorted name (cc -> [3])" "tcz-triple-$fish_pid [3]" \
    (__tcz_snapshot | string match -e 'cc	*' | cut -f5)
rm -rf $HOME/tcz-triple-$fish_pid
cleanup

# A claude session's task-qualified display cannot collide with a bare
# sibling's project-only display -- the whole point of the task half
# (equality is on the DISPLAY, not the project — spec's own example).
mkdir -p $HOME/tcz-nodupe-$fish_pid
tmux new-session -d -s ndc -c $HOME/tcz-nodupe-$fish_pid "$shimdir/claude --enable-auto-mode --name Some Task"
tmux new-session -d -s ndb -c $HOME/tcz-nodupe-$fish_pid 'sleep 500'
sleep 0.5
t "snap: a claude task display is never suffixed against a bare-project sibling" "tcz-nodupe-$fish_pid · Some Task" \
    (__tcz_snapshot | string match -e 'ndc	*' | cut -f5)
t "snap: the bare-project sibling is never suffixed either" "tcz-nodupe-$fish_pid" \
    (__tcz_snapshot | string match -e 'ndb	*' | cut -f5)
rm -rf $HOME/tcz-nodupe-$fish_pid
cleanup

# A @tmux_lives_name claim is a deliberate name and is never renumbered, even
# when it happens to be byte-equal to a sibling's composed project display --
# and it is excluded from the sibling's own group count too (the sibling is
# now the SOLE unclaimed session with that display, so it stays bare as well).
mkdir -p $HOME/tcz-claimdup-$fish_pid
tmux new-session -d -s claimant2 -c $HOME/tcz-claimdup-$fish_pid 'sleep 500'
tmux set-option -t claimant2 @tmux_lives_name "tcz-claimdup-$fish_pid"
tmux new-session -d -s plainsib -c $HOME/tcz-claimdup-$fish_pid 'sleep 500'
sleep 0.5
t "snap: a claimed session keeps its claim verbatim, no ordinal" "tcz-claimdup-$fish_pid" \
    (__tcz_snapshot | string match -e 'claimant2	*' | cut -f5)
t "snap: the claim is excluded from the sibling's own group count" "tcz-claimdup-$fish_pid" \
    (__tcz_snapshot | string match -e 'plainsib	*' | cut -f5)
rm -rf $HOME/tcz-claimdup-$fish_pid
cleanup

# The suffixing pass only runs on an UNNARROWED call: a narrowed pass sees
# just its own session and cannot detect a sibling, so it must compose a
# BARE display even when a real duplicate exists (the whole reason
# __tcz_categorize's write needs the [N]-tolerant comparison at all).
mkdir -p $HOME/tcz-narrowdup-$fish_pid
tmux new-session -d -s dupA -c $HOME/tcz-narrowdup-$fish_pid 'sleep 500'
tmux new-session -d -s dupB -c $HOME/tcz-narrowdup-$fish_pid 'sleep 500'
sleep 0.5
t "snap: unnarrowed pass suffixes a real duplicate" "yes" \
    (string match -qr ' \[[0-9]+\]$' -- (__tcz_snapshot | string match -e 'dupA	*' | cut -f5); and echo yes; or echo no)
t "snap: narrowed pass over the SAME duplicate leaves the display bare" "tcz-narrowdup-$fish_pid" \
    (__tcz_snapshot dupA | cut -f5)
rm -rf $HOME/tcz-narrowdup-$fish_pid
cleanup

# ---------------------------------------------------------------------
# __tcz_categorize (integration)
# ---------------------------------------------------------------------
cleanup
# session "0" now needs a REAL project dir, not -c $HOME: Task 4 makes the tmux
# NAME come from the project alone, never the --name/task, so a $HOME-pinned
# claude session no longer renames to its --name slug -- it falls to gen-N
# like everything else with no project (see the C5 controller correction).
# session "2" is explicitly pinned to $HOME (a generic, excluded dir) rather
# than left unpinned: unpinned, it inherits THIS test run's own cwd, which
# (invoked from the repo root, as documented) is a REAL project ("tmux-lives")
# under Task 4 and would rename itself right past the gen-N fallback this
# test exists to check -- silently, since the assertion below only checks
# that *some* gen-N session exists, not which one earned it.
mkdir -p $HOME/tcz-run-$fish_pid $HOME/tcz-claude-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-claude-$fish_pid "$shimdir/claude --enable-auto-mode --name TMUX Setup 2"
tmux new-session -d -s 1 -c $HOME/tcz-run-$fish_pid 'sleep 1000'
tmux new-session -d -s 2 -c $HOME
tmux new-session -d -s handname 'sleep 1000'      # unowned non-numeric -> guard protects
sleep 0.5
__tcz_categorize
t "cat: claude renamed to its project (never the --name slug)" "yes" \
    (tmux has-session -t "=tcz-claude-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "cat: claude stamped" "tcz-claude-$fish_pid" (tmux show-option -qv -t "tcz-claude-$fish_pid" @tmux_auto_name)
t "cat: claude display still carries the task" "tcz-claude-$fish_pid · TMUX Setup 2" \
    (tmux show-option -qv -t "tcz-claude-$fish_pid" @tmux_lives_display)
t "cat: running renamed to project" "yes" (tmux has-session -t "=tcz-run-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "cat: numeric general (no project) renamed to gen-N" "yes" (tmux has-session -t =gen-1 2>/dev/null; and echo yes; or echo no)
t "cat: hand-named protected"    "yes" (tmux has-session -t =handname 2>/dev/null; and echo yes; or echo no)
t "cat: idempotent (no churn)"   "" (__tcz_categorize | string join ',')

# C1: a second pass over an already-correctly-named session must NOT drop its
# display. The no-op rename short-circuit (desired == cur) must skip only the
# rename+stamp, never the display sync -- else a session keeps its display for
# exactly one pass and loses it forever after (the defect the brief's own
# tests, run only once, cannot see).
__tcz_categorize
t "cat: display survives a second (no-op) pass" "tcz-claude-$fish_pid · TMUX Setup 2" \
    (tmux show-option -qv -t "tcz-claude-$fish_pid" @tmux_lives_display)
rm -rf $HOME/tcz-run-$fish_pid $HOME/tcz-claude-$fish_pid

# revert: owned claude-named session whose claude died -> numeric. Pinned to
# $HOME (not left unpinned) so it specifically exercises the no-project
# fallback rather than picking up the repo root as its own project.
tmux kill-session -t "=tcz-claude-$fish_pid"
tmux new-session -d -s stale-claude -c $HOME
tmux set-option -t stale-claude @tmux_auto_name stale-claude
__tcz_categorize
t "cat: owned idle reverts to gen-N" "gen-1" \
    (tmux list-sessions -F '#{session_name}' | string match -r '^gen-[0-9]+$' | sort -V | head -n1)
# The assertion above only proves SOME gen-N session exists (gen-1 was already
# taken by session "2"), not that stale-claude itself reverted -- tighten
# with a direct check that its own old name is gone.
t "cat: stale-claude specifically was renamed off its old name" "no" \
    (tmux has-session -t =stale-claude 2>/dev/null; and echo yes; or echo no)

# C4: a non-claude, non-shell process with no project must land on gen-N,
# never the literal token "session" -- __tcz_slugify's own fallback for an
# EMPTY input. The old switch-based code called __tcz_slugify on the
# (project-less) DISPLAY, which composes to "" here, and __tcz_slugify ""
# hands back "session" instead of leaving room for the gen-N fallback below
# it -- a session named "session" would never again be recognized as
# unnamed. This implementation never calls __tcz_slugify on an empty string:
# an empty project skips straight past it to __tcz_free_name.
cleanup
tmux new-session -d -s 3 -c $HOME "node -e 'setInterval(function(){}, 1000)'"
sleep 0.5
__tcz_categorize
t "cat: no-project running lands on gen-N, never the literal 'session'" "yes" \
    (tmux has-session -t =gen-1 2>/dev/null; and echo yes; or echo no)
t "cat: no-project running is never named the literal 'session'" "no" \
    (tmux has-session -t =session 2>/dev/null; and echo yes; or echo no)

# collision: two OWNED (numeric) claude sessions sharing one project dir. The
# --name no longer feeds the tmux name at all (project does), so this now
# needs a shared project dir to produce a collision; the --name stays only to
# prove the DISPLAY half still distinguishes the two via the task.
cleanup
mkdir -p $HOME/tcz-collision-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-collision-$fish_pid "$shimdir/claude --name Same Name"
tmux new-session -d -s 1 -c $HOME/tcz-collision-$fish_pid "$shimdir/claude --name Same Name"
sleep 0.5
__tcz_categorize
t "cat: collision suffixed" "tcz-collision-$fish_pid,tcz-collision-$fish_pid-2" \
    (tmux list-sessions -F '#{session_name}' | sort | string join ',')
rm -rf $HOME/tcz-collision-$fish_pid
# guard: a hand-NAMED claude session is never renamed
tmux new-session -d -s myclaude "$shimdir/claude --name Steal"
sleep 0.5
__tcz_categorize
t "cat: hand-named claude protected" "yes" \
    (tmux has-session -t =myclaude 2>/dev/null; and echo yes; or echo no)

# --- bare-number -t targeting (tmux 3.3a) -------------------------------------------
# set-option/show-option resolve a BARE NUMBER in -t as the CURRENT session, NOT the
# session NAMED that number (verified: with alpha=$0, "0"=$1, zulu=$2, a write aimed at
# -t 0 landed on zulu). Fresh sessions are named 0,1,2..., so every option lookup for one
# hits a DIFFERENT session. Worst case: that session carries @tmux_lives_name, the numeric
# one is misread as claimed, and it is skipped -> permanently stranded at its numeric name,
# re-failing every pass. Reproduced live before the fix.
# -c pins to a real project dir (not $HOME): the assertion needs the session to
# actually RENAME (proving it wasn't wrongly skipped as claimed), and under
# Task 4 a $HOME-pinned session no longer renames to its --name slug at all.
cleanup
mkdir -p $HOME/tcz-numsess-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-numsess-$fish_pid "$shimdir/claude --name Numeric Claude"
tmux new-session -d -s claimant
tmux set-option -t claimant @tmux_lives_name "Claimed By App"
sleep 0.5
__tcz_categorize
t "cat: numeric session not stranded by another session's claim" "yes" \
    (tmux has-session -t "=tcz-numsess-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "cat: the claiming session keeps its own name" "yes" \
    (tmux has-session -t =claimant 2>/dev/null; and echo yes; or echo no)
rm -rf $HOME/tcz-numsess-$fish_pid

# --- @tmux_lives_display staleness + the neurotto-protecting claim guard -----------
# From the task brief, Step 1, essentially verbatim. The C1 second-pass-persistence
# assertion lives in the main "cat:" block above, not duplicated here.
cleanup
mkdir -p $HOME/tcz-cat-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-cat-$fish_pid 'sleep 500'
tmux new-session -d -s 1 'sleep 500'                      # started in the harness cwd
sleep 0.5
__tcz_categorize
t "categorize: session named for its project" "yes" \
    (tmux has-session -t "=tcz-cat-$fish_pid" 2>/dev/null; and echo yes; or echo no)
set -g cat_disp (tmux show-option -qv -t "tcz-cat-$fish_pid" @tmux_lives_display)
t "categorize: display option written" "tcz-cat-$fish_pid" "$cat_disp"

# STALENESS: a hand-rename must drop the display, or the picker keeps the old name.
tmux rename-session -t "=tcz-cat-$fish_pid" "My Project"
__tcz_categorize
set -g stale_disp (tmux show-option -qv -t "My Project" @tmux_lives_display)
t "categorize: hand-rename clears the stale display" "" "$stale_disp"
t "categorize: hand-rename still sticks" "yes" \
    (tmux has-session -t "=My Project" 2>/dev/null; and echo yes; or echo no)

# THE REGRESSION THAT WOULD BREAK NEUROTTO.
tmux new-session -d -s claimed 'sleep 500'
tmux set-option -t claimed @tmux_lives_name "Neurotto CLI"
__tcz_categorize
t "categorize: an app claim still suppresses renaming" "yes" \
    (tmux has-session -t "=claimed" 2>/dev/null; and echo yes; or echo no)
set -g claim_disp (tmux show-option -qv -t claimed @tmux_lives_display)
t "categorize: a claimed session carries no display" "" "$claim_disp"

# COLLISION: the project-derived name must still go through __tcz_unique. The
# spec promises `neurotto` / `neurotto-2`; nothing tested it.
cleanup
mkdir -p $HOME/tcz-dup-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-dup-$fish_pid 'sleep 500'
tmux new-session -d -s 1 -c $HOME/tcz-dup-$fish_pid 'sleep 500'
sleep 0.5
__tcz_categorize
t "categorize: two sessions in one project collide safely" "yes" \
    (tmux has-session -t "=tcz-dup-$fish_pid-2" 2>/dev/null; and echo yes; or echo no)
t "categorize: no duplicate session names" "yes" \
    (test (tmux list-sessions -F '#{session_name}' | count) -eq (tmux list-sessions -F '#{session_name}' | sort -u | count); and echo yes; or echo no)
rm -rf $HOME/tcz-dup-$fish_pid $HOME/tcz-cat-$fish_pid
cleanup

# ---------------------------------------------------------------------
# THE DECISIVE ASSERTION (project-from-pane-cwd design, 2026-08-19/20):
# cd-ing the pane to a different project RENAMES and RE-DISPLAYS the
# session. This is what the whole design reduces to -- session_path is
# never better than the pane's live cwd, because they agree until a `cd`
# and after that the pane path is right. Verified by hand to FAIL against
# the prior #{session_path} code (session_path is fixed at session creation
# and does not move -- a stash of this branch's own changes reproduces the
# old "stuck on tcz-cdA" behaviour).
# ---------------------------------------------------------------------
cleanup
mkdir -p $HOME/tcz-cdA-$fish_pid $HOME/tcz-cdB-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-cdA-$fish_pid bash
sleep 0.5
__tcz_categorize
t "cd-rename: named for the project it started in" "yes" \
    (tmux has-session -t "=tcz-cdA-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "cd-rename: displayed for the project it started in" "tcz-cdA-$fish_pid" \
    (tmux show-option -qv -t "tcz-cdA-$fish_pid" @tmux_lives_display)
tmux send-keys -t "tcz-cdA-$fish_pid" "cd $HOME/tcz-cdB-$fish_pid" Enter
sleep 0.5
__tcz_categorize
t "cd-rename: THE decisive assertion -- cd to a different project renames the session" "yes" \
    (tmux has-session -t "=tcz-cdB-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "cd-rename: the old (pre-cd) project name is gone" "no" \
    (tmux has-session -t "=tcz-cdA-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "cd-rename: the display follows the cd too" "tcz-cdB-$fish_pid" \
    (tmux show-option -qv -t "tcz-cdB-$fish_pid" @tmux_lives_display)
rm -rf $HOME/tcz-cdA-$fish_pid $HOME/tcz-cdB-$fish_pid
cleanup

# The git-root walk, end to end through __tcz_categorize: a pane sitting in a
# subdirectory of a repo whose own basename is useless (the measured
# .../pingy-android/user case) must be named for the REPO, not the
# subdirectory.
mkdir -p $HOME/tcz-gitwalk-$fish_pid/.git $HOME/tcz-gitwalk-$fish_pid/user
tmux new-session -d -s 0 -c $HOME/tcz-gitwalk-$fish_pid/user 'sleep 500'
sleep 0.5
__tcz_categorize
t "cat: a pane in a repo subdirectory is named for the repo root, not its own dir" "yes" \
    (tmux has-session -t "=tcz-gitwalk-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "cat: never named for the useless subdirectory basename" "no" \
    (tmux has-session -t =user 2>/dev/null; and echo yes; or echo no)
rm -rf $HOME/tcz-gitwalk-$fish_pid
cleanup

# The pane walk picks the active pane of the ACTIVE WINDOW -- the pane you
# would actually see if you attached -- not merely the last pane_active row
# the walk happens to visit. Every other naming fixture in this file is
# single-window/single-pane, so nothing else in the suite can tell those two
# apart: both mutations that break this (dropping the #{window_active}
# conjunct from the format's 5th field, and ignoring that flag at the $cpath
# accumulator) leave the whole suite green without it. Two windows, two
# DIFFERENT projects, first window selected -- and then the selection moved,
# so this tracks the selection rather than merely the lowest window index.
set -g wwbase /tmp/tcz-winwalk-$fish_pid
rm -rf $wwbase
mkdir -p $wwbase/alphaproj $wwbase/betaproj
# Address by #{session_id}/#{window_id} throughout: the session is born with a
# purely numeric name, which tmux 3.3a mis-resolves under -t even with "="
# (see __tcz_session_target). Ids have no such trap.
set -g wwid (tmux new-session -dP -F '#{session_id}' -c $wwbase/alphaproj)
tmux new-window -t "$wwid" -c $wwbase/betaproj
set -g wwwins (tmux list-windows -t "$wwid" -F '#{window_id}')
t "cat/win: the fixture really has two windows" "2" (count $wwwins)
tmux select-window -t "$wwwins[1]"
sleep 0.5
__tcz_categorize
t "cat: named for the SELECTED window's project" "yes" \
    (tmux has-session -t =alphaproj 2>/dev/null; and echo yes; or echo no)
t "cat: NOT named for the unselected window's project" "no" \
    (tmux has-session -t =betaproj 2>/dev/null; and echo yes; or echo no)
tmux select-window -t "$wwwins[2]"
sleep 0.3
__tcz_categorize
t "cat: re-selecting the other window re-names the session" "yes" \
    (tmux has-session -t =betaproj 2>/dev/null; and echo yes; or echo no)
rm -rf $wwbase
set -e wwbase wwid wwwins
cleanup

# --- I1: anti-churn -- a second pass over an UNCHANGED server must emit ZERO
# @tmux_lives_display set-option calls, not merely leave the end-state
# unchanged. This is the property that guards against reintroducing the
# per-tick set-option churn that caused the ShellFish cursor flicker (fixed at
# __tcz_set_claude_opt by this same dedup discipline). Spy on the emitted tmux
# commands rather than inferring from end state -- the idiom already used
# above for "switch: --take detaches the session's clients".
cleanup
mkdir -p $HOME/tcz-churn-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-churn-$fish_pid 'sleep 500'
sleep 0.5
__tcz_categorize   # first pass: establishes steady state (rename + display write)
function tmux; set -a __t_cmds "$argv"; command tmux -L $sock $argv; end
set -g __t_cmds
__tcz_categorize   # second pass over an otherwise-unchanged server
functions -e tmux
t "cat: steady-state second pass writes zero @tmux_lives_display options" "0" \
    (count (string match -r 'set-option.*@tmux_lives_display' -- $__t_cmds))
set -e __t_cmds
rm -rf $HOME/tcz-churn-$fish_pid
cleanup

# --- N1: THE churn assertion that matters (spec 2026-08-19) -- a narrowed
# fish_postexec-style pass over a session whose stored @tmux_lives_display is
# already "<computed> [N]" must emit ZERO set-option calls. Without the
# [N]-tolerant comparison in __tcz_categorize, this fires on EVERY command:
# postexec writes the bare display, the tick writes it back suffixed, the
# next command writes the bare display again -- the exact per-tick
# set-option churn on an option the status bar reads that caused the
# ShellFish cursor-flicker bug. Spy on emitted tmux commands, not end state:
# a green suite without this assertion proves nothing, since the whole
# failure mode is an extra write nobody sees.
cleanup
mkdir -p $HOME/tcz-dupchurn-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-dupchurn-$fish_pid 'sleep 500'
tmux new-session -d -s 1 -c $HOME/tcz-dupchurn-$fish_pid 'sleep 500'
sleep 0.5
__tcz_categorize   # unnarrowed: renames both, stamps a bracketed ordinal on each
set -g dc_name1 "tcz-dupchurn-$fish_pid"
set -g dc_name2 "tcz-dupchurn-$fish_pid-2"
set -g dc_disp1 (tmux show-option -qv -t "$dc_name1" @tmux_lives_display)
set -g dc_disp2 (tmux show-option -qv -t "$dc_name2" @tmux_lives_display)
t "dup: unnarrowed tick suffixes the first member"  "yes" \
    (string match -qr ' \[[0-9]+\]$' -- "$dc_disp1"; and echo yes; or echo no)
t "dup: unnarrowed tick suffixes the second member" "yes" \
    (string match -qr ' \[[0-9]+\]$' -- "$dc_disp2"; and echo yes; or echo no)
t "dup: the two ordinals are distinct" "yes" \
    (test "$dc_disp1" != "$dc_disp2"; and echo yes; or echo no)
function tmux; set -a __t_cmds "$argv"; command tmux -L $sock $argv; end
set -g __t_cmds
__tcz_categorize "$dc_name1"   # narrowed pass over the already-suffixed member
functions -e tmux
t "dup: narrowed pass over an already-suffixed session writes zero @tmux_lives_display options" "0" \
    (count (string match -r 'set-option.*@tmux_lives_display' -- $__t_cmds))
set -e __t_cmds dc_name1 dc_name2 dc_disp1 dc_disp2
rm -rf $HOME/tcz-dupchurn-$fish_pid
cleanup

# --- N2: the over-correction guard, end to end (spec: "a stored X [1] when
# the computed display is Y must still be rewritten"). A narrowed pass must
# still heal a stale display that merely LOOKS like "<something> [N]" but
# whose base does not match the freshly computed one.
cleanup
mkdir -p $HOME/tcz-guard-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-guard-$fish_pid 'sleep 500'
sleep 0.5
__tcz_categorize   # unnarrowed: singleton, no ordinal
set -g gd_name "tcz-guard-$fish_pid"
tmux set-option -t "$gd_name" @tmux_lives_display "Stale Unrelated [1]"
__tcz_categorize "$gd_name"   # narrowed pass: computed display is "$gd_name", bare
set -g gd_disp (tmux show-option -qv -t "$gd_name" @tmux_lives_display)
t "dup: a stale display shaped like '<other> [N]' is still rewritten (no over-tolerance)" "$gd_name" "$gd_disp"
set -e gd_name gd_disp
rm -rf $HOME/tcz-guard-$fish_pid
cleanup

# --- M1: the claim-path clear, with a session that GENUINELY had a display
# first -- not the vacuous shape above (THE REGRESSION THAT WOULD BREAK
# NEUROTTO block claims a session that was never named/displayed by
# categorize at all, so deleting that clear leaves the suite green). This is
# spec line 103's exact scenario: an app claims a session the categorizer
# previously named AND displayed.
cleanup
mkdir -p $HOME/tcz-claim1-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-claim1-$fish_pid 'sleep 500'
sleep 0.5
__tcz_categorize
set -g m1_disp (tmux show-option -qv -t "tcz-claim1-$fish_pid" @tmux_lives_display)
t "cat: M1 fixture genuinely has a display before the claim" "tcz-claim1-$fish_pid" "$m1_disp"
tmux set-option -t "tcz-claim1-$fish_pid" @tmux_lives_name "Claimed After Naming"
__tcz_categorize
set -g m1_disp2 (tmux show-option -qv -t "tcz-claim1-$fish_pid" @tmux_lives_display)
t "cat: a claim arriving AFTER naming still clears the display" "" "$m1_disp2"
set -e m1_disp m1_disp2
rm -rf $HOME/tcz-claim1-$fish_pid
cleanup

# --- M2: the stable-gen-N clear, with a genuinely-present prior display. A
# gen-N session can never legitimately EARN a display through production code
# (post-M3 fix below, it has no project by definition) -- so this simulates a
# stale value, the kind a manual poke, a migration, or an old fisher version
# could leave behind, to prove the categorizer still cleans it up on its
# regular bailout pass rather than only ever seeing an already-empty option.
cleanup
tmux new-session -d -s gen-1 -c $HOME
tmux set-option -t gen-1 @tmux_auto_name gen-1
tmux set-option -t gen-1 @tmux_lives_display "stale leftover value"
sleep 0.3
__tcz_categorize
set -g m2_disp (tmux show-option -qv -t gen-1 @tmux_lives_display)
t "cat: stable gen-N clears a stale display on its bailout pass" "" "$m2_disp"
t "cat: stable gen-N session itself is untouched (still gen-1)" "yes" \
    (tmux has-session -t =gen-1 2>/dev/null; and echo yes; or echo no)
set -e m2_disp
cleanup

# --- M3: the success-path write is gated on $proj, not just $f[5] -- a
# no-project claude session still composes a non-empty (task-only) display in
# __tcz_display_name, and writing it here would give a gen-N-bound session a
# display for exactly one pass before the very next tick's stable-gen-N
# bailout clears it right back out: a spurious write/unset pair for a session
# the spec's own table says should carry no display at all. Spy on the FIRST
# pass itself (not a second pass) to prove the write never happens even once,
# not merely that dedup hides it afterward.
cleanup
tmux new-session -d -s 0 -c $HOME "$shimdir/claude --enable-auto-mode --name No Project Task"
sleep 0.5
function tmux; set -a __t_cmds "$argv"; command tmux -L $sock $argv; end
set -g __t_cmds
__tcz_categorize
functions -e tmux
t "cat: no-project claude session never gets a display write, not even pass 1" "0" \
    (count (string match -r 'set-option.*@tmux_lives_display' -- $__t_cmds))
t "cat: no-project claude session is still renamed to gen-N" "yes" \
    (tmux has-session -t =gen-1 2>/dev/null; and echo yes; or echo no)
set -e __t_cmds
cleanup

# --- M4: a transient failure of the batched project/display lookup ALONE
# (not the rest of the tmux server -- list-sessions/list-panes elsewhere in
# the same pass keep succeeding) must not rename every owned session to
# gen-N for a tick. Intercept ONLY that one list-sessions call.
cleanup
tmux new-session -d -s alpha -c $HOME 'sleep 1000'
tmux new-session -d -s bravo -c $HOME 'sleep 1000'
tmux set-option -t alpha @tmux_auto_name alpha
tmux set-option -t bravo @tmux_auto_name bravo
sleep 0.3
function tmux
    if string match -qr -- 'list-sessions.*@tmux_lives_display' "$argv"
        return 0
    end
    command tmux -L $sock $argv
end
__tcz_categorize
functions -e tmux
t "cat: a failed batched lookup renames NEITHER session (fails closed)" "alpha,bravo" \
    (tmux list-sessions -F '#{session_name}' | sort | string join ',')
cleanup

# --- M5 (fix wave 2026-08-18): the __tcz_snapshot empty-display fallback
# (item 1 -- field 5 falls back to the tmux name so the picker/menu never see
# a blank row/label) must NEVER leak into @tmux_lives_display. This is the
# TRUE empty-display case M3 didn't cover: M3's fixture is a claude session
# with a task, so __tcz_display_name still returns something non-empty
# there. A general session in a generic (excluded) cwd is the case where
# __tcz_display_name returns NOTHING and __tcz_snapshot's field 5 becomes
# the fallback session name. Prove the categorize write stays gated on
# $proj (not on whether field 5 is populated), so this session's
# @tmux_lives_display stays genuinely unset even though the snapshot row
# feeding it is not blank.
cleanup
tmux new-session -d -s 0 -c $HOME
sleep 0.5
set -g m5_snap (__tcz_snapshot | string match -e '0	*' | cut -f5)
t "M5: snapshot field 5 IS the session-name fallback, not empty" "0" "$m5_snap"
__tcz_categorize
set -g m5_disp (tmux show-option -qv -t gen-1 @tmux_lives_display)
t "M5: no-project general session still carries no @tmux_lives_display after categorize" "" "$m5_disp"
set -e m5_snap m5_disp
cleanup

# --- narrowed categorize (fish_postexec) --------------------------------------------
# A command run in pane X cannot change the classification of session Y, so the
# postexec hook's full server-wide pass does N times the necessary work BY
# CONSTRUCTION. Narrowing it filters the expensive half — one `list-panes -s -t`
# and one session's pid inspection instead of `-a` across everything. The ~15s
# tick stays unnarrowed as the backstop for anything genuinely cross-session.
#
# THE SAFETY PROPERTY, and the reason this is safe at all: __tcz_categorize
# derives its collision-avoidance universe ($others) from a FRESH
# `tmux list-sessions`, NOT from the snapshot. So filtering the snapshot cannot
# shrink the name universe and cannot produce duplicate session names. The last
# assertion here is what pins that; without it, narrowing would be a rename bug.
cleanup
tmux new-session -d -s alpha 'sleep 1000'
tmux new-session -d -s bravo 'sleep 1000'
# STAMPED as owned. A hand-named session is protected by the ownership guard and
# would never be renamed by ANY pass, narrowed or not -- which made the first cut
# of these assertions vacuous (they passed against unnarrowed code).
tmux set-option -t alpha @tmux_auto_name alpha
tmux set-option -t bravo @tmux_auto_name bravo
sleep 0.5
t "snapshot: unfiltered sees every session"      2 (__tcz_snapshot | count)
t "snapshot: filtered sees only its own session" 1 (__tcz_snapshot alpha | count)
t "snapshot: filtered row is the right session"  "alpha" (__tcz_snapshot alpha | cut -f1)
t "snapshot: unknown session filter -> empty"    0 (__tcz_snapshot nosuchsession | count)

# Only the named session gets recategorized; the other keeps its old name.
__tcz_categorize alpha
t "narrowed: the target was recategorized"   "no"  (tmux has-session -t =alpha 2>/dev/null; and echo yes; or echo no)
t "narrowed: the other session is untouched" "yes" (tmux has-session -t =bravo 2>/dev/null; and echo yes; or echo no)
cleanup

# Collision avoidance must still consult sessions OUTSIDE the filter: `target`
# wants the project-derived name `tcz-collide-$fish_pid`, which an unfiltered
# session already holds (a literal name, standing in for another session that
# independently computed the same slug).
mkdir -p $HOME/tcz-collide-$fish_pid
tmux new-session -d -s target -c $HOME/tcz-collide-$fish_pid 'sleep 1000'
tmux new-session -d -s tcz-collide-$fish_pid 'sleep 1000'
tmux set-option -t target @tmux_auto_name target
sleep 0.5
__tcz_categorize target
t "narrowed: the outside session kept its name" "yes" \
    (tmux has-session -t "=tcz-collide-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "narrowed: target dodged the outside name"    "yes" \
    (tmux has-session -t "=tcz-collide-$fish_pid-2" 2>/dev/null; and echo yes; or echo no)
t "narrowed: no duplicate session names"        "yes" \
    (test (tmux list-sessions -F '#{session_name}' 2>/dev/null | count) -eq (tmux list-sessions -F '#{session_name}' 2>/dev/null | sort -u | count); and echo yes; or echo no)
rm -rf $HOME/tcz-collide-$fish_pid
cleanup

# ...and a numeric session's claude identity must land on ITSELF, not on a neighbour.
cleanup
tmux new-session -d -s 0 "$shimdir/claude --name Cross Write"
tmux new-session -d -s neighbour
sleep 0.5
# tick-call-batching task 3: __tcz_set_claude_opt's dedup read is now served from
# the per-pass session memo, so it must be fresh for sessions "0"/"neighbour" --
# flush any load an earlier test in this suite left cached before they existed.
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt 0
set -g sid0 ''
for l in (tmux list-sessions -F '#{session_name} #{session_id}' 2>/dev/null)
    set -l p (string split ' ' -- $l)
    test "$p[1]" = 0; and set -g sid0 $p[2]
end
t "set_claude_opt: numeric session gets its OWN claude name" "Cross Write" \
    (tmux show-option -qv -t "$sid0" @tmux_lives_claude 2>/dev/null)
t "set_claude_opt: the neighbour is untouched" "" \
    (tmux show-option -qv -t neighbour @tmux_lives_claude 2>/dev/null)
set -e sid0
cleanup

# __tcz_session_target: ONE exact-session form for every -t that names a session.
# tmux 3.3a reads a bare "claude" -- and even "=claude" -- as a WINDOW target first,
# searched in whichever session it treats as current, so a session NAMED claude can
# resolve to another session's WINDOW named claude (every Claude window is). The
# trailing ":" makes the whole string the SESSION part; "=" makes it exact. Numeric
# names need no special case in this form ("=0:" is the session named 0).
set -g __tsc_called 0
function tmux; set -g __tsc_called 1; end
set -l st_word (__tcz_session_target claude)
set -l st_num (__tcz_session_target 0)
set -l st_space (__tcz_session_target 'my proj')
set -l st_dollar (__tcz_session_target '$1')
functions -e tmux
t "session_target: an ordinary name becomes an exact SESSION target" "=claude:" "$st_word"
t "session_target: a numeric name uses the same form, no id lookup" "=0:" "$st_num"
t "session_target: a name with a space survives whole" "=my proj:" "$st_space"
t "session_target: keys off the original name, not a resolved shape" '=$1:' "$st_dollar"
t "session_target: makes no tmux call" 0 "$__tsc_called"
set -e __tsc_called

# ...and end to end: a session named "claude" next to a session whose WINDOW is named
# "claude". Built in both creation orders with TMUX/TMUX_PANE erased, because which
# session tmux treats as current decides whether a bare target misresolves.
function __tsc_build --argument-names order --description 'collision fixture: session claude (window main, no display, pane prints MARK-TARGET) + session other (WINDOW named claude, display OTHER-DISPLAY, pane prints MARK-OTHER). order = target-first|target-last'
    command tmux -L $sock kill-server 2>/dev/null
    for i in (seq 50)
        command tmux -L $sock list-sessions >/dev/null 2>&1; or break
    end
    functions -q __tcz_tmux_flush; and __tcz_tmux_flush
    if test "$order" = target-first
        command tmux -L $sock -f /dev/null new-session -d -x 120 -y 40 -s claude -n main 'echo MARK-TARGET; exec sleep 600'
        command tmux -L $sock new-session -d -x 120 -y 40 -s other -n claude 'echo MARK-OTHER; exec sleep 600'
    else
        command tmux -L $sock -f /dev/null new-session -d -x 120 -y 40 -s other -n claude 'echo MARK-OTHER; exec sleep 600'
        command tmux -L $sock new-session -d -x 120 -y 40 -s claude -n main 'echo MARK-TARGET; exec sleep 600'
    end
    sleep 0.3
    set -l ids (command tmux -L $sock list-sessions -F '#{session_id} #{session_name}')
    set -g __tsc_tid ''
    set -g __tsc_oid ''
    for line in $ids
        set -l p (string split ' ' -- $line)
        test "$p[2]" = claude; and set -g __tsc_tid $p[1]
        test "$p[2]" = other; and set -g __tsc_oid $p[1]
    end
    command tmux -L $sock set-option -t "$__tsc_oid" @tmux_lives_display OTHER-DISPLAY
    # A distinct sentinel per session (unlike the read assertion's old "" expectation,
    # which a tmux ERROR also produces) so the read assertion below can tell "reached
    # claude" from "reached other" from "errored" -- all three are distinguishable outcomes.
    command tmux -L $sock set-option -t "$__tsc_tid" @tsc_read TARGET-READ
    command tmux -L $sock set-option -t "$__tsc_oid" @tsc_read OTHER-READ
end

set -q TMUX; and set -g __tsc_saved_tmux $TMUX
set -q TMUX_PANE; and set -g __tsc_saved_pane $TMUX_PANE
set -e TMUX; set -e TMUX_PANE
set -g __tsc_collides 0
for order in target-first target-last
    __tsc_build $order
    set -l built (test -n "$__tsc_tid" -a -n "$__tsc_oid"; and echo yes; or echo no)
    t "collision[$order]: fixture built both sessions" yes "$built"
    # Independent of the helper: does THIS order reproduce tmux's ambiguity at all?
    set -l bare (command tmux -L $sock show-option -qv -t claude @tmux_lives_display)
    test "$bare" = OTHER-DISPLAY; and set -g __tsc_collides 1

    set -l got (tmux show-option -qv -t (__tcz_session_target claude) @tsc_read)
    t "collision[$order]: a read through the target reaches session claude, not other" "TARGET-READ" "$got"

    tmux set-option -t (__tcz_session_target claude) @tsc_probe W 2>/dev/null
    set -l landed (command tmux -L $sock list-sessions -F '#{session_name}=#{@tsc_probe}' | string match '*=W' | string join ,)
    t "collision[$order]: a write through the target lands on session claude only" "claude=W" "$landed"

    functions -q __tcz_tmux_flush; and __tcz_tmux_flush
    set -l snaprow (__tcz_snapshot claude)
    set -l snapname (string split -f1 \t -- "$snaprow[1]")
    t "collision[$order]: a narrowed snapshot walks session claude's own panes" claude "$snapname"

    set -l cap (__tcz_popup_preview claude 80 10 | string match -r 'MARK-[A-Z]+')
    t "collision[$order]: the picker preview captures session claude's pane" MARK-TARGET "$cap[1]"

    functions -q __tcz_tmux_flush; and __tcz_tmux_flush
    set -l ttl (__tcz_session_title claude)
    set -l ttlhit (string match -q '*OTHER-DISPLAY*' -- "$ttl"; and echo yes; or echo no)
    t "collision[$order]: session claude's tab title never carries other's display" no "$ttlhit"
    set -l ttlnonempty (test -n "$ttl"; and echo yes; or echo no)
    t "collision[$order]: session claude has a tab title at all" yes "$ttlnonempty"

    # categorize's claimed branch must clear a stale display on claude ITSELF. other's
    # display is emptied first, so a mis-aimed unset is a silent no-op there and the
    # stale value on claude is what survives.
    command tmux -L $sock set-option -t "$__tsc_tid" @tmux_lives_name Ext
    command tmux -L $sock set-option -t "$__tsc_tid" @tmux_lives_display STALE
    command tmux -L $sock set-option -u -t "$__tsc_oid" @tmux_lives_display
    __tcz_categorize >/dev/null 2>&1
    set -l after (command tmux -L $sock show-option -qv -t "$__tsc_tid" @tmux_lives_display)
    t "collision[$order]: categorize clears the stale display on session claude itself" "" "$after"
end
t "collision: the fixture reproduced tmux's session/window ambiguity in at least one order" 1 "$__tsc_collides"
set -q __tsc_saved_tmux; and set -gx TMUX $__tsc_saved_tmux
set -q __tsc_saved_pane; and set -gx TMUX_PANE $__tsc_saved_pane
set -e __tsc_saved_tmux __tsc_saved_pane __tsc_collides __tsc_tid __tsc_oid
functions -e __tsc_build
cleanup

# ...and the pane lookups themselves must read the RIGHT session's panes.
tmux new-session -d -s 0 "$shimdir/claude --name Numeric Pane"
tmux new-session -d -s plain-shell
sleep 0.5
t "has_claude: numeric session running claude is detected" "yes" (__tcz_session_has_claude 0; and echo yes; or echo no)
t "has_claude: the neighbour is correctly claude-free" "no" (__tcz_session_has_claude plain-shell; and echo yes; or echo no)
cleanup

# tick-call-batching task 4: the pane-walk memo is keyed by SESSION NAME, and this
# suite reuses short names ("probe", "0", "sA", ...) across many independently-built
# real -L $sock fixtures. Reusing the SAME name for a claude-then-no-claude pair
# across a cleanup boundary is what actually discriminates cleanup's own
# __tcz_tmux_flush (added this task) from a coincidence: the block above measures
# "0" claude -> yes THEN "0" claude-free never reused after it, so it cannot tell a
# fresh read from a stale one still saying "yes" from an earlier fixture. This one
# can, in both directions.
tmux new-session -d -s probe "$shimdir/claude --name Probe One"
sleep 0.4
t "has_claude: fresh fixture (with claude)" "yes" (__tcz_session_has_claude probe; and echo yes; or echo no)
cleanup
tmux new-session -d -s probe 'sleep 1000'
sleep 0.4
t "has_claude: same session NAME, rebuilt claude-free -- must not read the earlier fixture's cached yes" "no" \
    (__tcz_session_has_claude probe; and echo yes; or echo no)
cleanup
tmux new-session -d -s probe "$shimdir/claude --name Probe Two"
sleep 0.4
t "has_claude: same session NAME, rebuilt WITH claude again -- must not read the middle fixture's cached no" "yes" \
    (__tcz_session_has_claude probe; and echo yes; or echo no)
cleanup

# fresh_server's own flush is the SAME fix as cleanup's, for the SAME reason -- not
# mere symmetry, a reproducible bug with a completely realistic trigger: fresh_server
# creates its one session with NO explicit -s name, so tmux auto-numbers it, and a
# fresh server's first (only) session is ALWAYS named "0". Two consecutive
# fresh_server calls therefore reuse the name "0" for two entirely different real
# sessions, exactly like the "probe" pair above but via the OTHER helper.
fresh_server
tmux send-keys -t 0 "$shimdir/claude --name Zero Round A" Enter
sleep 0.6
t "has_claude: fresh_server round A, session 0 (with claude)" "yes" (__tcz_session_has_claude 0; and echo yes; or echo no)
fresh_server
sleep 0.4
t "has_claude: fresh_server round B, same auto-numbered name 0, claude-free -- must not read round A's cached yes" "no" \
    (__tcz_session_has_claude 0; and echo yes; or echo no)
cleanup

# capture-pane needs the same exact-session "=name:" form as every other command
# family here — a bare "=name" with no colon errors ("can't find pane: =name").
# Regression-tested end-to-end, because a source grep for a literal '-t "=' would
# pass vacuously through whichever helper is in use.
tmux new-session -d -s preview-me 'echo PREVIEW_MARKER; sleep 500'
sleep 0.5
set -g prev (__tcz_popup_preview preview-me 40 6 | string collect)
t "popup_preview: renders a NON-numeric session" "yes" (string match -q '*PREVIEW_MARKER*' -- "$prev"; and echo yes; or echo no)
set -e prev
cleanup

# ---------------------------------------------------------------------
# @tmux_lives_name: explicit display override + claimed-session no-rename
# Session name is numeric (42) rather than the brief's "dev1" example: a
# non-numeric unstamped session is already protected by the pre-existing
# __tcz_owned guard, so the no-rename assertion would pass trivially either
# way. A numeric (owned) session WOULD be slug-renamed absent the new
# claimed-skip check, so this actually exercises it.
# ---------------------------------------------------------------------
cleanup
tmux new-session -d -s 42 'sleep 1000'
tmux set-option -t 42 @tmux_lives_name "Neurotto CLI"
sleep 0.5
t "snap: @tmux_lives_name overrides display" "yes" \
    (__tcz_snapshot | string match -q '42	*	Neurotto CLI'; and echo yes; or echo no)
__tcz_categorize
t "cat: claimed session keeps its tmux name" "yes" \
    (tmux has-session -t =42 2>/dev/null; and echo yes; or echo no)
t "cat: claimed session not slug-renamed" "no" \
    (tmux has-session -t "=Neurotto-CLI" 2>/dev/null; and echo yes; or echo no)
cleanup

# A @tmux_lives_name claim containing a literal tab must survive whole as the
# greedy last field, not get truncated at the embedded tab — this is exactly
# the property the position-4 (path) / greedy-position-5 (claim) split exists
# to preserve. NOT a RED discriminator: pre-change, the claim was ALREADY the
# greedy last field, so this passed before Task 3 too. It is a deliberate
# non-regression guard, pinned because the reviewer had to construct this case
# by hand to verify it. cut -f5 cannot be used here (it would itself split on
# the embedded tab); split the same way production does instead.
cleanup
set -l TAB (printf '\t')
set -l claim (printf 'Left\tRight')
tmux new-session -d -s 44 'sleep 1000'
tmux set-option -t 44 @tmux_lives_name "$claim"
sleep 0.5
set -l tabline (__tcz_snapshot | string match -e '44	*')
set -l tabfields (string split -m 4 $TAB -- $tabline)
t "snap: a claim containing a literal tab survives whole in field 5" "$claim" "$tabfields[5]"
cleanup

# ---------------------------------------------------------------------
# lifecycle: rename when claude starts in a shell pane, revert when it exits.
# UNDER TASK 4 THE TMUX NAME NO LONGER REVERTS -- it is pinned to the project
# for the session's whole life (project doesn't change when a process
# starts/stops), so the old "-c $HOME -> renamed to the --name slug -> reverts
# to gen-N" story is gone: $HOME has no project, so a $HOME-pinned session
# would sit at gen-N throughout with no transition to observe at all (that
# was verified, not assumed -- see the C5 controller correction). Re-pointed
# at a real project dir, this now exercises what DOES change across the
# lifecycle: the NAME stays put while the DISPLAY gains/drops the task.
# ---------------------------------------------------------------------
cleanup
mkdir -p $HOME/tcz-lifecycle-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-lifecycle-$fish_pid
tmux send-keys -t 0 "$shimdir/claude --enable-auto-mode --name Lifecycle" Enter
sleep 0.8
__tcz_categorize
t "cat: lifecycle rename via shell pane" "yes" \
    (tmux has-session -t "=tcz-lifecycle-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "cat: lifecycle used the fake binary" "yes" \
    (pgrep -af -- '--name Lifecycle' | string match -q "*$shimdir*"; and echo yes; or echo no)
t "cat: lifecycle display carries the task while claude runs" "tcz-lifecycle-$fish_pid · Lifecycle" \
    (tmux show-option -qv -t "tcz-lifecycle-$fish_pid" @tmux_lives_display)
# Kill the claude process directly (SIGTERM; C-c/SIGINT is absorbed by fish job control).
set -l lcpid (tmux list-panes -t "tcz-lifecycle-$fish_pid" -F '#{pane_pid}' 2>/dev/null)
pkill -TERM -P $lcpid 2>/dev/null; or kill -TERM $lcpid 2>/dev/null
sleep 0.5
__tcz_categorize
t "cat: lifecycle NAME stays pinned to the project after claude exits" "yes" \
    (tmux has-session -t "=tcz-lifecycle-$fish_pid" 2>/dev/null; and echo yes; or echo no)
# THIS is the steady-state-freshness guard for C1's shipped structure (dedup
# intact, display sync merely decoupled from the rename short-circuit) --
# NOT "cat: display survives a second (no-op) pass" above, which only proves
# an UNCHANGING value persists and passes just as well if the write stays
# nested behind the short-circuit (verified: it does, since with the value
# unchanging pass 2 never touches the option either way). Here the DESIRED
# VALUE changes between passes (task present -> task gone) while the tmux
# NAME does not, which only a decoupled write can track. Do not weaken this
# one thinking it cosmetic -- it is load-bearing for C1.
t "cat: lifecycle DISPLAY drops the task once claude exits" "tcz-lifecycle-$fish_pid" \
    (tmux show-option -qv -t "tcz-lifecycle-$fish_pid" @tmux_lives_display)
rm -rf $HOME/tcz-lifecycle-$fish_pid
cleanup

# ---------------------------------------------------------------------
# __tcz_overview: claude -> running -> general, MRU within group
# ---------------------------------------------------------------------
cleanup
tmux new-session -d -s g1
tmux new-session -d -s r1 'sleep 1000'
tmux new-session -d -s c1 "$shimdir/claude --name Zed"
sleep 0.5
t "overview: group order" "claude,running,general" \
    (__tcz_overview | cut -f2 | string join ',')
cleanup

# ---------------------------------------------------------------------
# Ghosts: pure cutoff filter + live no-op safety
# ---------------------------------------------------------------------
t "ghosts_from: stale client listed"  "old"  (printf 'old\t100\nfresh\t900\n' | __tcz_ghosts_from 500 | string join ',')
t "ghosts_from: fresh kept"           ""     (printf 'fresh\t900\n' | __tcz_ghosts_from 500 | string join ',')
t "ghosts_from: junk line skipped"    ""     (printf 'bad\tnotnum\n' | __tcz_ghosts_from 500 | string join ',')
cleanup
tmux new-session -d -s lonely
t "ghosts: clientless session no-op (rc 0)" "0" (__tcz_ghosts lonely; echo $status)
# NOTE: the actual tmux detach-client branch is untestable in a headless harness
# (list-clients is always empty without a real terminal). __tcz_ghosts_from, which
# selects the candidates, is tested above; live behavior is verified at deployment.
cleanup

# ---------------------------------------------------------------------
# __tcz_menu_args (pure): overview lines -> display-menu argv triples
# ---------------------------------------------------------------------
set -l ov (printf 'Zed-1\tclaude\t1\t900\tZed\nlnav\trunning\t0\t800\tlnav\n3\tgeneral\t0\t0\t~\n')
# Collect via while-read (NOT command substitution): the header triples contain
# empty key/command lines that must survive as empty list elements.
set -l args
printf '%s\n' $ov | __tcz_menu_args | while read -l a
    set -a args "$a"
end
t "menu: 3 headers + 3 items, 3 args each" "18" (count $args)
t "menu: first header disabled (- prefix)" "-" (string sub -l 1 -- $args[1])
# Headers: color-coded (orange/cyan/green), 2-dash lead-in ("── name "),
# trailing rule to the menu width. Indicators are bracketed and
# right-aligned at a common column (widest base "lnav"=4 +2 → col 6; widest
# label "Zed   [attached]"=16; +4 key chrome → rule width 20).
t "menu: claude header orange left-anchored" "-#[fg=colour208,bold]── claude ──────────#[default]" $args[1]
t "menu: running header cyan left-anchored"  "-#[fg=cyan,bold]── running ─────────#[default]"      $args[7]
t "menu: general header green left-anchored" "-#[fg=green,bold]── general ─────────#[default]"     $args[13]
t "menu: claude label right-aligned [attached]" "Zed   [attached]" $args[4]
t "menu: numeric shortcut keys" "1" $args[5]
# Selection runs ONE run-shell -> `switch` subcommand (ghosts + switch-client with
# proper argv). Brace-quoted {=name} targets are FORBIDDEN: tmux 3.3a parses them
# as command blocks at selection time -> "unknown command: =name" in the status bar.
t "menu: item runs the switch subcommand" "yes" \
    (string match -q "*tmux-categorize.fish switch 'Zed-1' *" -- $args[6]; and echo yes; or echo no)
t "menu: item passes the choosing client" "yes" \
    (string match -q '*#{client_name}*' -- $args[6]; and echo yes; or echo no)
t "menu: no brace-quoted target (parse bug)" "no" \
    (string match -q '*{=*' -- $args[6]; and echo yes; or echo no)

# Regression: special-char (hand-named) sessions survive all quoting layers
set -l args_sq
printf "foo'bar\tclaude\t0\t900\tfoo'bar\n" | __tcz_menu_args | while read -l a
    set -a args_sq "$a"
end
t "menu: quote-name switch arg sh-escaped" "yes" \
    (string match -q "*switch 'foo'\\''bar' *" -- $args_sq[6]; and echo yes; or echo no)
t "menu: quote-name no braces either" "no" \
    (string match -q '*{=*' -- $args_sq[6]; and echo yes; or echo no)

# Current-session marker: passed as an argument so the builder stays pure.
set -l ov_cur (printf 'Zed-1\tclaude\t1\t900\tZed\nlnav\trunning\t0\t800\tlnav\n')
set -l args_cur
printf '%s\n' $ov_cur | __tcz_menu_args Zed-1 | while read -l a
    set -a args_cur "$a"
end
t "menu: current gets yellow right-aligned [current]" "#[fg=colour143]▸ Zed  [current]#[default]" $args_cur[4]
t "menu: non-current rows unchanged"    "lnav"                             $args_cur[10]
set -l args_bogus
printf '%s\n' $ov_cur | __tcz_menu_args nosuch | while read -l a
    set -a args_bogus "$a"
end
t "menu: unknown current leaves labels alone" "Zed   [attached]" $args_bogus[4]

# New style: 2-dash lead-in header + muted-yellow current marker.
set -l TAB (printf '\t')
set -l ov_style "neuro"$TAB"claude"$TAB"0"$TAB"100"$TAB"neuro
mydev"$TAB"general"$TAB"1"$TAB"50"$TAB"mydev"
set -l margs (printf '%s\n' $ov_style | __tcz_menu_args neuro | string join "\n")
t "menu: 2-dash lead-in header"  "yes" (string match -q '*── claude *' -- "$margs"; and echo yes; or echo no)
t "menu: header rule to edge"    "yes" (string match -q '*── claude ────*' -- "$margs"; and echo yes; or echo no)
t "menu: current uses yellow"    "yes" (string match -q '*#[fg=colour143]*' -- "$margs"; and echo yes; or echo no)
t "menu: current not dimmed"     "no"  (string match -q '*#\[dim\]*' -- "$margs"; and echo yes; or echo no)

# ---------------------------------------------------------------------
# __tcz_claim (integration): instant claude rename from preexec data.
# Task 5b: this must land on exactly the PROJECT slug the next categorize
# pass would produce (spec N1) -- never the raw --name/task text, even
# transiently -- so there is nothing left to flap. <raw> feeds only the
# display's task half now; the third (cwd) argument is gone (__tcz_claim
# fetches #{pane_current_path} from tmux itself -- project-from-pane-cwd
# design, 2026-08-19/20, reversing spec N3 -- so a separate cwd argument
# from the caller would be redundant).
# ---------------------------------------------------------------------

# RED (pre-fix), proven against the unmodified function: it renamed straight
# to the raw task text's slug ("Fix the picker lag" -> Fix-the-picker-lag),
# ignoring the project entirely -- reproduced 0 -> Fix-the-picker-lag before
# this change; see task-5b-report.md for the failing run.
cleanup
mkdir -p $HOME/tcz-claim-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-claim-$fish_pid
set -l pane (tmux list-panes -t 0 -F '#{pane_id}')
__tcz_claim $pane "Fix the picker lag"
t "claim: instant rename lands on the project, not the raw task text" "yes" \
    (tmux has-session -t "=tcz-claim-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "claim: never took the raw task text as the tmux name" "no" \
    (tmux has-session -t =Fix-the-picker-lag 2>/dev/null; and echo yes; or echo no)
t "claim: stamped to the project slug" "tcz-claim-$fish_pid" \
    (tmux show-option -qv -t "tcz-claim-$fish_pid" @tmux_auto_name)
t "claim: display is project (dot) task" "tcz-claim-$fish_pid · Fix the picker lag" \
    (tmux show-option -qv -t "tcz-claim-$fish_pid" @tmux_lives_display)
rm -rf $HOME/tcz-claim-$fish_pid

# THE decisive claim-side assertion (project-from-pane-cwd design): __tcz_claim
# names from the PANE's live cwd, not the session's creation dir -- a `cd`
# BEFORE `claude` is launched (exactly what the preexec hook observes) must
# land on the NEW project, never the one the session started in.
cleanup
mkdir -p $HOME/tcz-claimcdA-$fish_pid $HOME/tcz-claimcdB-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-claimcdA-$fish_pid bash
set -l panecd (tmux list-panes -t 0 -F '#{pane_id}')
tmux send-keys -t 0 "cd $HOME/tcz-claimcdB-$fish_pid" Enter
sleep 0.5
__tcz_claim $panecd "Fix the picker lag"
t "claim: lands on the project the pane is CURRENTLY in, not where the session started" "yes" \
    (tmux has-session -t "=tcz-claimcdB-$fish_pid" 2>/dev/null; and echo yes; or echo no)
t "claim: never named for the session's original (pre-cd) project" "no" \
    (tmux has-session -t "=tcz-claimcdA-$fish_pid" 2>/dev/null; and echo yes; or echo no)
rm -rf $HOME/tcz-claimcdA-$fish_pid $HOME/tcz-claimcdB-$fish_pid

# Item 2 (fix wave 2026-08-18): a typed `claude --name "Fix the picker lag"`
# is captured by the preexec hook's regex as the LITERAL quoted text, quotes
# included -- that is the design's own headline example, and the only way to
# type a multi-word name. __tcz_claim must not let those quotes leak into the
# display: the tick's own extraction (/proc argv, already shell-parsed) never
# carries them, so an unstripped quote pair would visibly disagree with the
# tick for as long as the tick takes to overwrite it.
cleanup
mkdir -p $HOME/tcz-claimq-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-claimq-$fish_pid
set -l paneq (tmux list-panes -t 0 -F '#{pane_id}')
__tcz_claim $paneq '"Fix the picker lag"'
t "claim: quoted --name strips the surrounding quotes from the display" \
    "tcz-claimq-$fish_pid · Fix the picker lag" \
    (tmux show-option -qv -t "tcz-claimq-$fish_pid" @tmux_lives_display)
rm -rf $HOME/tcz-claimq-$fish_pid

# Generic dir ($HOME, per __tcz_project_name's own contract): no project ->
# do nothing at all, and specifically never fall back to "claude-<cwd>" --
# Task 3 deleted that fallback in __tcz_snapshot; this is its twin here.
cleanup
tmux new-session -d -s 0 -c $HOME
set -l pane (tmux list-panes -t 0 -F '#{pane_id}')
__tcz_claim $pane "Some Task"
t "claim: no project -> name untouched" "yes" (tmux has-session -t =0 2>/dev/null; and echo yes; or echo no)
# FORWARD-ONLY GUARD, no pre-fix RED: pre-fix code renamed the session (to
# "Some-Task"), so "no claude-<cwd> name exists" was unobservable there by
# construction -- it passed for the wrong reason, not because the fallback
# was already gone. Kept as a guard against a future regression, not a
# discriminator of this one.
t "claim: no project -> never falls back to claude-<cwd>" "no" \
    (tmux list-sessions -F '#{session_name}' | string match -qr '^claude-'; and echo yes; or echo no)
# FORWARD-ONLY GUARD, no pre-fix RED: same reason -- pre-fix, session "0" no
# longer exists under that name once renamed, so this reads an empty lookup
# on a name that isn't there rather than proving no display was written.
t "claim: no project -> no display written" "" (tmux show-option -qv -t 0 @tmux_lives_display)
# Empty raw specifically -- this is the exact input shape that used to build
# "claude-<basename>" (the deleted fallback); with no project either, nothing
# should happen at all.
__tcz_claim $pane ""
t "claim: no project + empty raw -> still untouched, no fallback name" "yes" \
    (tmux has-session -t =0 2>/dev/null; and echo yes; or echo no)

# Ownership guard: a hand-named session is never touched by the claim path
# (non-regression -- this guard already existed pre-fix; kept exercised
# under the new call shape).
cleanup
mkdir -p $HOME/tcz-claim-guard-$fish_pid
tmux new-session -d -s handpick -c $HOME/tcz-claim-guard-$fish_pid
set -l pane (tmux list-panes -t handpick -F '#{pane_id}')
__tcz_claim $pane "Steal Attempt"
t "claim: ownership guard protects a hand-named session" "yes" \
    (tmux has-session -t =handpick 2>/dev/null; and echo yes; or echo no)
rm -rf $HOME/tcz-claim-guard-$fish_pid

# External claim (@tmux_lives_name): unrelated to the `claim` VERB (the name
# collision is coincidental), but the claim PATH must still respect it, same
# as __tcz_categorize. This is NEW coverage -- the pre-fix function never
# checked @tmux_lives_name at all, and __tcz_owned's purely-numeric check
# would otherwise wave a fresh externally-claimed session straight through.
cleanup
mkdir -p $HOME/tcz-claim-ext-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-claim-ext-$fish_pid
tmux set-option -t 0 @tmux_lives_name "Neurotto CLI"
set -l pane (tmux list-panes -t 0 -F '#{pane_id}')
__tcz_claim $pane "Some Task"
t "claim: an external @tmux_lives_name claim blocks the rename" "yes" \
    (tmux has-session -t =0 2>/dev/null; and echo yes; or echo no)
rm -rf $HOME/tcz-claim-ext-$fish_pid

# Collision: two owned sessions sharing one project dir -> second gets -2.
cleanup
mkdir -p $HOME/tcz-claim-dup-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-claim-dup-$fish_pid
tmux new-session -d -s 1 -c $HOME/tcz-claim-dup-$fish_pid
set -l pane0 (tmux list-panes -t (__tcz_session_target 0) -F '#{pane_id}')
set -l pane1 (tmux list-panes -t (__tcz_session_target 1) -F '#{pane_id}')
__tcz_claim $pane0 "First"
__tcz_claim $pane1 "Second"
t "claim: collision suffixed" "tcz-claim-dup-$fish_pid,tcz-claim-dup-$fish_pid-2" \
    (tmux list-sessions -F '#{session_name}' | sort | string join ',')
rm -rf $HOME/tcz-claim-dup-$fish_pid

# THE FLAP, end to end: after claim, a following __tcz_categorize performs no
# further rename. This is the assertion that actually encodes the point of
# the task -- it must discriminate a pre-fix regression, not just confirm a
# steady state, so the raw task text's slug is chosen to DIFFER from the
# project: if claim ever again landed on the raw slug, categorize's very next
# pass would rename it out from under this assertion, and $claim_name would
# stop matching $cat_name. Mutation-checked (see report) by reverting the fix
# and confirming this specific assertion goes red.
cleanup
mkdir -p $HOME/tcz-claim-flap-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-claim-flap-$fish_pid
set -l pane (tmux list-panes -t 0 -F '#{pane_id}')
__tcz_claim $pane "Totally Different Task Text"
set -g claim_name (tmux display-message -p -t "$pane" '#{session_name}')
__tcz_categorize
set -g cat_name (tmux display-message -p -t "$pane" '#{session_name}')
t "claim: name after claim equals name after the next categorize (no flap)" \
    "$claim_name" "$cat_name"
t "claim: that steady name is the project, not the raw task text" \
    "tcz-claim-flap-$fish_pid" "$claim_name"
rm -rf $HOME/tcz-claim-flap-$fish_pid
cleanup

# ---------------------------------------------------------------------
# Dispatcher + tick silence (subprocess — exercises the real entrypoint)
# ---------------------------------------------------------------------
cleanup
mkdir -p $HOME/tcz-tick-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-tick-$fish_pid 'sleep 1000'
t "main: tick emits nothing"  "" (fish --no-config $plugindir/functions/tmux-categorize.fish tick | string join ',')
t "main: tick renamed via subprocess" "yes" (tmux has-session -t "=tcz-tick-$fish_pid" 2>/dev/null; and echo yes; or echo no)
rm -rf $HOME/tcz-tick-$fish_pid
t "main: slug subcommand" "prod-debug" (fish --no-config $plugindir/functions/tmux-categorize.fish slug "prod:debug")
# switch subcommand: headless (no client) must degrade silently, rc 0
cleanup
tmux new-session -d -s sw1
t "switch: headless degrades silently (rc 0)" "0" (__tcz_switch sw1 ''; echo $status)
cleanup

# no-blanket-kick: a plain switch must NOT disturb other clients. Ghost-detach
# evicts any client idle > tmux_auto_ghost_minutes, so running it on every pick
# silently "takes" sessions the user only meant to visit. It must be gated on
# --take, like `tmux-lives attach -t` already is (conf.d/tmux.fish:344-348).
# Spying on the emitted tmux commands looks like the better test but is VACUOUS
# here: headless, list-clients returns nothing, so __tcz_ghosts never reaches its
# detach-client call and a "no detach-client was issued" assertion passes whether
# or not the gate exists (verified — it passed against the unfixed code). The
# invocation itself is the only non-vacuous seam, so spy on that.
tmux new-session -d -s gsw
functions -c __tcz_ghosts __tcz_ghosts_bak
function __tcz_ghosts; set -g __g_called 1; end
set -g __g_called 0
__tcz_switch gsw ''
t "switch: plain switch does NOT ghost-detach" "0" "$__g_called"
functions -e __tcz_ghosts
functions -c __tcz_ghosts_bak __tcz_ghosts
functions -e __tcz_ghosts_bak
set -e __g_called
# The --take path is observable by command-spy where the plain path is not:
# __tcz_switch issues detach-client -s itself, unconditionally, rather than
# behind an (always-empty headless) list-clients loop.
function tmux; set -a __t_cmds "$argv"; command tmux -L $sock $argv; end
set -g __t_cmds
__tcz_switch gsw '' --take
t "switch: --take detaches the session's clients" "1" \
    (string match -qr 'detach-client -s' -- "$__t_cmds"; and echo 1; or echo 0)
functions -e tmux
set -e __t_cmds
cleanup
t "main: bad subcommand rc=1" "1" (fish --no-config $plugindir/functions/tmux-categorize.fish bogus 2>/dev/null; echo $status)
cleanup

# ---------------------------------------------------------------------
# __tcz_pick_general + __tcz_commandeer (ShellFish springboard bounce).
# Headless caveat: switch-client always fails without a real client, which is
# exactly what lets us pin the failure-path guarantees (springboard preserved,
# fallback session cleaned up). The success path is verified live.
# ---------------------------------------------------------------------
cleanup
tmux new-session -d -s busy 'sleep 1000'
tmux new-session -d -s shellfish-8
sleep 0.3
t "newgen: creates smallest-free general" "gen-1" (__tcz_new_general)
# Creation cwd: __tcz_new_general itself INHERITS -- the $HOME pin belongs to
# the caller that needs it, because its two callers genuinely differ.
# __tcz_commandeer is reached only from client-attached -> run-shell, which
# executes at the tmux SERVER's cwd (an artifact of wherever the server was
# started), so it pins $HOME explicitly -- covered behaviourally below. The
# `new-general` dispatcher case, reached from __tmux_lives_picker's
# outside-tmux branch, is a plain child of the user's interactive shell and
# passes nothing, so that session is born where they asked for it (rule 2 of
# the project-from-pane-cwd design: a session inherits the cwd of the shell
# that asked for it).
set -l ngdir /tmp/tcz-ngcwd-$fish_pid
mkdir -p $ngdir
set -l ng_saved $PWD
cd $ngdir
set -l ng_name (__tcz_new_general)
cd $ng_saved
t "newgen: a bare call inherits the caller's cwd" "$ngdir" \
    (tmux list-panes -t "=$ng_name" -F '#{pane_start_path}' 2>/dev/null)
tmux kill-session -t "=$ng_name" 2>/dev/null
# ...and an explicit directory argument pins it.
cd $ngdir
set -l ng_pin (__tcz_new_general "$HOME")
cd $ng_saved
t "newgen: an explicit directory pins the birth dir" "$HOME" \
    (tmux list-panes -t "=$ng_pin" -F '#{pane_start_path}' 2>/dev/null)
tmux kill-session -t "=$ng_pin" 2>/dev/null
rm -rf $ngdir
t "pickgen: MRU detached general, springboard excluded" "gen-1" (__tcz_pick_general shellfish-8)
t "commandeer: non-shellfish name no-op" "0" (__tcz_commandeer /dev/null busy; echo $status)
tmux new-session -d -s shellfish-9 'sleep 1000'
sleep 0.3
__tcz_commandeer /dev/null shellfish-9
t "commandeer: busy shellfish untouched" "yes" (tmux has-session -t =shellfish-9 2>/dev/null; and echo yes; or echo no)
__tcz_commandeer /dev/pts/nonexistent shellfish-8
t "commandeer: failed switch keeps springboard" "yes" (tmux has-session -t =shellfish-8 2>/dev/null; and echo yes; or echo no)
t "commandeer: target untouched on failed switch" "yes" (tmux has-session -t =gen-1 2>/dev/null; and echo yes; or echo no)
tmux kill-session -t gen-1
__tcz_commandeer /dev/pts/nonexistent shellfish-8
t "commandeer: fallback session cleaned up on failed switch" "busy,shellfish-8,shellfish-9" \
    (tmux list-sessions -F '#{session_name}' | sort | string join ',')
cleanup

# The $HOME pin lives at the ONE call site whose justification it is:
# __tcz_commandeer is reached only from the client-attached -> run-shell
# springboard path, and run-shell was measured (isolated -L socket) to execute
# at the tmux SERVER's cwd -- so a brand-new commandeered tab must not inherit
# that, or pane-cwd naming surfaces a spurious project name. Behavioural, not
# a source grep: drive the real __tcz_commandeer from a cwd that is NOT $HOME
# and read the created session's own birth directory. switch-client can never
# succeed headless and commandeer disposes of the session it created on a
# failed switch, so shim exactly that one verb to succeed and leave every
# other tmux call real.
cleanup
tmux new-session -d -s shellfish-3
sleep 0.3
set -l cmdir /tmp/tcz-cmdcwd-$fish_pid
mkdir -p $cmdir
set -l cm_saved $PWD
cd $cmdir
function tmux
    test "$argv[1]" = switch-client; and return 0
    command tmux -L $sock $argv
end
__tcz_commandeer /dev/null shellfish-3
functions -e tmux
cd $cm_saved
rm -rf $cmdir
t "commandeer: switch succeeded, springboard disposed of" "gen-1" \
    (tmux list-sessions -F '#{session_name}' 2>/dev/null | sort | string join ',')
t "commandeer: the session it creates is born in \$HOME, not the caller's cwd" "$HOME" \
    (tmux list-panes -t =gen-1 -F '#{pane_start_path}' 2>/dev/null)
cleanup

# ---------------------------------------------------------------------
# popup switcher wiring (the pure render helpers are covered by
# tests/test-tmux-popup.fish; here we assert the dispatch + entry points)
# ---------------------------------------------------------------------
t "no leftover __tcz_fzf_lines" absent (functions -q __tcz_fzf_lines; and echo present; or echo absent)
t "no leftover __tcz_fzfpick"   absent (functions -q __tcz_fzfpick; and echo present; or echo absent)

# open-switcher opens a display-popup running the landing app in switch mode for the client.
# Shim tmux: make `list-commands` advertise display-popup (so the capability
# probe passes), and echo everything else so nothing actually launches.
set -g sw_shim /tmp/tcz-sw-$fish_pid
mkdir -p $sw_shim
printf '#!/bin/sh\ncase "$*" in *list-commands*) echo display-popup;; *) printf "TMUX"; printf "|%%s" "$@"; echo;; esac\n' > $sw_shim/tmux; chmod +x $sw_shim/tmux
set -g sw_path_save $PATH
set -gx PATH $sw_shim $PATH
set -g sw_out (__tcz_open_switcher c1)
set -gx PATH $sw_path_save
t "open-switcher uses display-popup" yes (string match -q '*display-popup*' -- "$sw_out"; and echo yes; or echo no)
t "open-switcher opens the landing app in switch mode, full screen and borderless" yes (string match -q '*|display-popup|-B|-E|-w|100%|-h|100%|--|fish|--no-config|*|landing|switch|c1' -- "$sw_out"; and echo yes; or echo no)
set -gx PATH $sw_shim $PATH
set -g sw_take (__tcz_open_switcher c1 --take)
set -gx PATH $sw_path_save
t "open-switcher threads --take (separate token)" yes (string match -q '*|landing|switch|c1|--take' -- "$sw_take"; and echo yes; or echo no)
rm -rf $sw_shim

# the dispatcher no longer routes `popup` (or `fzfpick`)
set -g main_src (functions __tcz_main | string collect)
t "dispatcher: the two-pane popup verb is gone (usage, rc 1)" 1 (fish --no-config $plugindir/functions/tmux-categorize.fish popup </dev/null >/dev/null 2>&1; echo $status)
t "dispatcher dropped fzfpick"     no  (string match -q '*fzfpick*' -- "$main_src"; and echo yes; or echo no)
t "dispatcher has new-general case" yes (string match -q '*case new-general*' -- "$main_src"; and echo yes; or echo no)

# C1 functional: new-general subcommand via the real dispatcher creates a gen-N session
cleanup
tmux new-session -d -s existing
set -l ng_out (fish --no-config $plugindir/functions/tmux-categorize.fish new-general)
t "new-general: prints a gen-N name"    yes (string match -q 'gen-*' -- "$ng_out"; and echo yes; or echo no)
t "new-general: session actually exists" yes (tmux has-session -t "=$ng_out" 2>/dev/null; and echo yes; or echo no)
cleanup

# claims-save, through the real dispatcher (resurrect's post-save-layout hook):
# the sessions carrying @tmux_lives_name, one per line, in tmux-lives-claims
# beside the save file, which every save replaces.
set -l csdir /tmp/tcz-claims-$fish_pid
mkdir -p $csdir
tmux new-session -d -s claimed1
tmux new-session -d -s "it's spaced"
tmux new-session -d -s plain1
tmux set-option -t '=claimed1:' @tmux_lives_name "Neurotto CLI"
tmux set-option -t "=it's spaced:" @tmux_lives_name "Spaced"
fish --no-config $plugindir/functions/tmux-categorize.fish claims-save $csdir/tmux_resurrect_1.txt
t "claims-save: lists exactly the claimed sessions, one name per line" "claimed1,it's spaced" (cat $csdir/tmux-lives-claims 2>/dev/null | string join ',')
tmux set-option -u -t '=claimed1:' @tmux_lives_name
tmux set-option -u -t "=it's spaced:" @tmux_lives_name
fish --no-config $plugindir/functions/tmux-categorize.fish claims-save $csdir/tmux_resurrect_2.txt
t "claims-save: none claimed -> an empty file, replacing the last" 0 (test -f $csdir/tmux-lives-claims; and wc -c < $csdir/tmux-lives-claims | string trim; or echo missing)
rm -rf $csdir
cleanup

# ---------------------------------------------------------------------
# The shell list must match __tmux_session_is_idle in conf.d/tmux.fish.
# ---------------------------------------------------------------------
set -l confd_list (string match -r 'contains -- \$cmd ([a-z ]+); or return' < $plugindir/conf.d/tmux.fish)[2]
t "shell lists in sync" "$__tcz_shells" "$confd_list"

# ---------------------------------------------------------------------
# Portable pid inspection (B): /proc and ps branches must agree on Linux
# ---------------------------------------------------------------------
t "pid_comm /proc -> fish"      "fish" (__tcz_pid_comm $fish_pid)
t "pid_cmdline /proc has fish"  "1"    (string match -q '*fish*' -- (__tcz_pid_cmdline $fish_pid); and echo 1; or echo 0)
set -g tcz_force_ps 1
t "pid_comm ps -> fish"         "fish" (__tcz_pid_comm $fish_pid)
t "pid_cmdline ps has fish"     "1"    (string match -q '*fish*' -- (__tcz_pid_cmdline $fish_pid); and echo 1; or echo 0)
set -e tcz_force_ps
t "pid_comm empty pid -> empty" ""     (__tcz_pid_comm "")
# Regression (macOS): a login shell's comm starts with a dash ("-fish"). `path
# basename` must get `--` or fish parses "-fish" as an option and errors, so
# __tcz_pid_comm returns empty and claude detection on the pane shell breaks.
# The shim now emits a `pid ppid comm` row because the fallback reads a shared
# `ps -Ao pid=,ppid=,comm=` snapshot rather than `ps -o comm= -p <pid>`; the
# GUARANTEE under test is unchanged — a dash-prefixed comm must survive intact.
set -g psshim /tmp/tcz-psshim-$fish_pid
mkdir -p $psshim
# The SECOND row is what actually exercises `path basename`. On Linux `comm` is
# already bare, so basename is a no-op and deleting it left the whole gate green
# (review-caught). macOS `comm` is a FULL PATH — that is the only case the call
# exists for, and it was covered by nothing.
printf '#!/bin/sh\nprintf "%%s\\n" "12345 1 -fish" "12346 1 /Users/u/.local/state/claude/versions/1.2.3/claude"\n' > $psshim/ps
chmod +x $psshim/ps
set -g ps_path_save $PATH
set -gx PATH $psshim $PATH
set -g tcz_force_ps 1
functions -q __tcz_ps_flush; and __tcz_ps_flush
t "pid_comm: dash-prefixed comm survives" "-fish" (__tcz_pid_comm 12345 2>/dev/null)
t "pid_comm: macOS full-path comm is basenamed" "claude" (__tcz_pid_comm 12346 2>/dev/null)
functions -q __tcz_ps_flush; and __tcz_ps_flush
set -e tcz_force_ps
set -gx PATH $ps_path_save
rm -rf $psshim

# ---------------------------------------------------------------------
# macOS pgrep -> sysmond storm. Verified on the Mac in
# docs/2026-08-18-verification-pgrep-sysmond-fix-on-macos.md; the originating
# handoff was pruned after the fix landed (see git history).
#
# On macOS there is no /proc, so EVERY call takes the fallback branch, and
# /usr/bin/pgrep there links libsysmon.dylib -- it delegates enumeration to the
# /usr/libexec/sysmond ROOT DAEMON, which walks every process and every thread
# per request. Measured on macwork: ~4 of 14 cores, 0.4% idle. /bin/ps is
# libsysmon-clean, so on macOS the intuition inverts -- pgrep is the expensive
# primitive and ps is the cheap one.
#
# The CPU symptom is unreproducible on Linux (pgrep scans /proc in-process and
# never touches a daemon), so SPAWN COUNT is the portable invariant that
# actually encodes the bug. Reproduced here at 56 spawns per tick with
# tcz_force_ps set, against 0 on the native /proc path.
# ---------------------------------------------------------------------
set -g spshim /tmp/tcz-spawnshim-$fish_pid
set -g splog /tmp/tcz-spawnlog-$fish_pid
rm -rf $spshim $splog; mkdir -p $spshim $splog
printf '#!/bin/sh\necho x >> %s/ps\nexec /bin/ps "$@"\n' $splog > $spshim/ps
printf '#!/bin/sh\necho x >> %s/pgrep\nexec /usr/bin/pgrep "$@"\n' $splog > $spshim/pgrep
chmod +x $spshim/ps $spshim/pgrep
# Gather the probe pids BEFORE the shim goes on PATH — otherwise the harness's
# own `ps` is counted against the helpers and the bound measures the wrong thing.
set -g sp_pids (ps -Ao pid= 2>/dev/null | string trim | head -12)
set -g sp_path_save $PATH
set -gx PATH $spshim $PATH
set -g tcz_force_ps 1
functions -q __tcz_ps_flush; and __tcz_ps_flush
for p in $sp_pids
    __tcz_pid_comm $p >/dev/null 2>&1
    __tcz_pid_cmdline $p >/dev/null 2>&1
    __tcz_pid_children $p >/dev/null 2>&1
end
set -g sp_ps 0; test -f $splog/ps; and set sp_ps (string trim -- (wc -l < $splog/ps))
set -g sp_pgrep 0; test -f $splog/pgrep; and set sp_pgrep (string trim -- (wc -l < $splog/pgrep))
t "pid helpers: fallback spawns NO pgrep (macOS sysmond path)" 0 $sp_pgrep
# BOUNDED BOTH WAYS. `0 -le 2` is true, so an upper bound alone passes when the
# helpers do nothing at all — making all three a bare `return` satisfied both of
# these (review-caught). The lower bound plus a real-value check below is what
# makes them mean "one snapshot happened", not "nothing happened".
t "pid helpers: fallback is O(1) ps spawns, not O(pids)" 1 (test $sp_ps -ge 1 -a $sp_ps -le 2; and echo 1; or echo 0)
t "pid helpers: the probe loop actually resolved something" 1 (test -n (__tcz_pid_comm $fish_pid); and echo 1; or echo 0)
set -e tcz_force_ps
set -gx PATH $sp_path_save
rm -rf $spshim $splog

# The snapshot must not change what the helpers RETURN -- only how many
# processes they spawn getting there. `fish -c 'sleep …' &` is deliberately a
# parent WITH a child (fish forks sleep), so children has something to find.
fish -c 'sleep 5' &
set -g kidparent $last_pid
sleep 0.4
set -g kids_proc (__tcz_pid_children $kidparent 2>/dev/null | sort | string join ,)
set -g comm_proc (__tcz_pid_comm $kidparent)
set -g cmd_proc (__tcz_pid_cmdline $kidparent)
set -g tcz_force_ps 1
functions -q __tcz_ps_flush; and __tcz_ps_flush
set -g kids_ps (__tcz_pid_children $kidparent 2>/dev/null | sort | string join ,)
set -g comm_ps (__tcz_pid_comm $kidparent)
set -g cmd_ps (__tcz_pid_cmdline $kidparent)
set -e tcz_force_ps
t "pid_children: snapshot agrees with /proc" "$kids_proc" "$kids_ps"
t "pid_comm: snapshot agrees with /proc"     "$comm_proc" "$comm_ps"
# cmdline had only a `*fish*` substring check, so storing the whole ps line —
# pid glued onto the front of every command line — stayed green (review-caught).
# Compared as a SET of tokens: /proc joins argv with single spaces while ps
# preserves the original spacing, so a byte comparison would be brittle for the
# wrong reason.
# The strengthening above shipped its own hole: `fish -c 'sleep 5'` puts a `-c`
# token in the data, and `string join` parses its ARGUMENTS for options with no
# `--` to stop it — both sides threw `unknown option -c`, both substitutions
# collapsed to "", and "" = "" passed unconditionally on every run (silent on
# stderr in a `2>&1` capture, visible on a bare run). The comment above already
# tells this story once — a reviewer catching a weak assertion, replaced by
# something weaker still — so this is a repeat of the pattern, not a new one.
t "pid_cmdline: snapshot agrees with /proc (tokens)" (string join ' ' -- (string split -n ' ' -- "$cmd_proc")) (string join ' ' -- (string split -n ' ' -- "$cmd_ps"))
t "pid_cmdline: does not leak the pid column" 0 (string match -qr '^\s*'$kidparent'\s' -- "$cmd_ps"; and echo 1; or echo 0)
t "pid_children: found a real child to compare" 1 (test -n "$kids_proc"; and echo 1; or echo 0)
kill $kidparent 2>/dev/null

# The snapshot's lifetime is one PASS. __tcz_main flushes on entry so a
# long-lived caller can never be served a stale table -- plant a sentinel in the
# table, run a harmless verb, and it must be gone. Without this the flush is a
# correct line bound by nothing: removing it broke no assertion at all.
# ONE SENTINEL PER TABLE. A single comm sentinel left a flush that erases
# comm+args+loaded but NOT kids fully green (review-caught) — which is verbatim
# the unbounded stale/duplicate pid growth the original `string match -r` bug
# produced. Each table needs its own or the flush is only partly pinned.
set -g __tcz_ps_comm_999999 SENTINEL
set -g __tcz_ps_args_999999 SENTINEL
set -g __tcz_ps_kids_999999 SENTINEL
set -g __tcz_ps_environ_999999 SENTINEL
# Same property, same reason, for the tmux global-@option table __tcz_tmux_load
# added (tick-call-batching task 2) -- __tcz_main must flush it on entry too, or
# a long-lived caller could be served a global @option snapshot from a PRIOR
# pass. Its own sentinel: __tcz_tmux_flush is glob-based (__tcz_tmux_*), so this
# also re-covers the loaded flag by construction (same prefix).
set -g __tcz_tmux_g_probe_999999 SENTINEL
set -g __tcz_tmux_loaded 1
__tcz_main host-kind >/dev/null 2>&1
t "__tcz_main flushes the comm table on entry"    "" "$__tcz_ps_comm_999999"
t "__tcz_main flushes the args table on entry"    "" "$__tcz_ps_args_999999"
t "__tcz_main flushes the kids table on entry"    "" "$__tcz_ps_kids_999999"
t "__tcz_main flushes the environ table on entry" "" "$__tcz_ps_environ_999999"
t "__tcz_main flushes the tmux global-@option table on entry" "" "$__tcz_tmux_g_probe_999999"
t "__tcz_main flushes the tmux loaded sentinel on entry" 0 (set -q __tcz_tmux_loaded; and echo 1; or echo 0)
set -e __tcz_ps_comm_999999 __tcz_ps_args_999999 __tcz_ps_kids_999999 __tcz_ps_environ_999999 __tcz_tmux_g_probe_999999

# PLATFORM GATE, not per-pid readability. The gate was `test -r /proc/$pid/comm`,
# so a pid that exits mid-pass fell through to the fallback ON LINUX and built
# the entire snapshot — measured 188ms against 2.5ms, and it contradicted the
# claim that the /proc path was untouched. Either gate passed the whole suite,
# so nothing pinned it (review-caught).
fish -c 'true' &
set -g deadpid $last_pid
wait 2>/dev/null
functions -q __tcz_ps_flush; and __tcz_ps_flush
__tcz_pid_comm $deadpid >/dev/null 2>&1
__tcz_pid_children $deadpid >/dev/null 2>&1
t "a dead pid does NOT build the ps table on Linux" 0 (set -q __tcz_ps_loaded; and echo 1; or echo 0)
t "a dead pid still resolves to empty"              "" (__tcz_pid_comm $deadpid 2>/dev/null)
set -e deadpid

# __tcz_pid_environ is a FOURTH helper of the same per-pid shape, which the
# macwork handoff did not list. It is called TWICE per attached client in one
# pass — 18 of the 20 ps spawns left after the snapshot landed. It does not link
# libsysmon so it is not the sysmond storm, but the repeat is free to remove:
# memoize per pid, in the same per-pass table, cleared by the same flush.
# NB `ps eww` output is deliberately NOT pre-snapshotted for all pids — that
# would carry every process's entire environment.
set -g eshim /tmp/tcz-eshim-$fish_pid
set -g elog /tmp/tcz-elog-$fish_pid
rm -rf $eshim $elog; mkdir -p $eshim $elog
printf '#!/bin/sh\necho x >> %s/ps\nexec /bin/ps "$@"\n' $elog > $eshim/ps
chmod +x $eshim/ps
set -g e_path_save $PATH
set -gx PATH $eshim $PATH
set -g tcz_force_ps 1
functions -q __tcz_ps_flush; and __tcz_ps_flush
set -g env1 (__tcz_pid_environ $fish_pid 2>/dev/null | string collect)
set -g e_after1 (string trim -- (wc -l < $elog/ps))
set -g env2 (__tcz_pid_environ $fish_pid 2>/dev/null | string collect)
set -g e_after2 (string trim -- (wc -l < $elog/ps))
t "pid_environ: second call for the same pid spawns nothing" "$e_after1" "$e_after2"
t "pid_environ: memoized value matches the first read" "$env1" "$env2"
t "pid_environ: still returns something real" 1 (string match -q '*PATH*' -- "$env1"; and echo 1; or echo 0)
set -e tcz_force_ps
set -gx PATH $e_path_save
rm -rf $eshim $elog

# ---------------------------------------------------------------------
# pid -> direct children. `pgrep -P` rescans all of /proc per call (~140 ms on
# a busy Docker host with 400+ processes); /proc/<pid>/task/*/children is a
# single read (~2 ms). The tick called pgrep 10x, which was 77% of its 1.9 s
# runtime and kept ~2 cores busy. The ps branch stays for non-Linux.
# ---------------------------------------------------------------------
sleep 30 &
set -g kidpid $last_pid
t "pid_children /proc finds the child" 1 (contains -- $kidpid (__tcz_pid_children $fish_pid); and echo 1; or echo 0)
set -g tcz_force_ps 1
# The fallback now reads a per-PASS ps snapshot, so a process spawned after the
# snapshot was taken is invisible to it — exactly as a process spawned after a
# `pgrep` call was invisible to that call. __tcz_main flushes on entry so each
# real pass starts fresh; this suite runs many scenarios in ONE process, so it
# has to flush explicitly wherever it spawns something mid-scenario.
functions -q __tcz_ps_flush; and __tcz_ps_flush
t "pid_children fallback finds the child" 1 (contains -- $kidpid (__tcz_pid_children $fish_pid); and echo 1; or echo 0)
set -e tcz_force_ps
functions -q __tcz_ps_flush; and __tcz_ps_flush
# Compared against a THIRD-PARTY parent, not $fish_pid. Taking the snapshot runs
# `ps` as a child of whichever shell runs it, so asking that same shell for its
# own children legitimately yields one more pid than /proc does (which spawns
# nothing). That artifact is impossible in production — lookups target pane pids,
# never the categorizer's own — so comparing self-children would be testing the
# harness rather than the helper.
fish -c 'sleep 5' &
set -g agreeparent $last_pid
sleep 0.4
t "pid_children /proc and fallback agree" (__tcz_pid_children $agreeparent | sort | string join ',') (begin; set -g tcz_force_ps 1; __tcz_ps_flush; __tcz_pid_children $agreeparent | sort | string join ','; set -e tcz_force_ps; end)
t "pid_children agree-test had a real child" 1 (test -n (__tcz_pid_children $agreeparent | string join ','); and echo 1; or echo 0)
kill $agreeparent 2>/dev/null
set -e agreeparent
t "pid_children empty pid -> empty"    ""  (__tcz_pid_children "")
t "pid_children childless pid -> empty" "" (__tcz_pid_children $kidpid)
kill $kidpid 2>/dev/null
set -e kidpid

# ---------------------------------------------------------------------
# Regression: fisher SOURCES this file during install/update. A top-level
# `return` in the sourced file propagates out of fisher's OWN function and
# aborts the install (no post-install message, no fisher summary, files copied
# but fish_plugins not committed). Sourcing it inside a function — clean
# subshell so tmux_categorize_test is unset and argv is empty, exactly like
# fisher — MUST NOT abort the caller. (--no-config keeps the assertion from
# capturing interactive-config startup escapes, e.g. ShellFish's settoolbar OSC.)
# ---------------------------------------------------------------------
t "fisher-safe: sourcing categorizer doesn't abort caller" "CONTINUED" \
    (fish --no-config -c "function f; source $plugindir/functions/tmux-categorize.fish; echo CONTINUED; end; f")

# ---------------------------------------------------------------------
# scratch split toggle (uses the PATH tmux shim -> isolated -L $sock)
# ---------------------------------------------------------------------
fresh_server
__tcz_scratch
t "scratch create -> one marked pane" 1 (command tmux -L $sock list-panes -F '#{@tmux_lives_scratch}' | grep -c '^1$')
t "scratch_pane echoes a pane id" yes (string match -qr '^%' -- (__tcz_scratch_pane); and echo yes; or echo no)
t "scratch create -> marked pane is active" 1 (command tmux -L $sock list-panes -F '#{?#{&&:#{pane_active},#{==:#{@tmux_lives_scratch},1}},1,}' | grep -c '^1$')
__tcz_scratch
t "scratch remove -> no marked panes" 0 (command tmux -L $sock list-panes -F '#{@tmux_lives_scratch}' | grep -c '^1$')
t "scratch remove -> back to one pane" 1 (command tmux -L $sock list-panes | wc -l | string trim)
# orientation: recreate stacked, still exactly one marked pane
__tcz_scratch
__tcz_scratch_orient w
t "scratch_orient keeps one marked pane" 1 (command tmux -L $sock list-panes -F '#{@tmux_lives_scratch}' | grep -c '^1$')
command tmux -L $sock kill-server 2>/dev/null
# split width: 45% (source-guard, live split-window is manual smoke)
t "scratch splits at 45%" 1 (functions __tcz_scratch | string match -q '*split-window*-p 45*'; and echo 1; or echo 0)
t "scratch orient splits at 45%" 1 (functions __tcz_scratch_orient | string match -q '*-p 45*'; and echo 1; or echo 0)

# ---------------------------------------------------------------------
# launcher dispatch (__tcz_modal_run) — single-shot, close-then-run
# ---------------------------------------------------------------------
fresh_server
t "run scratch creates a marked pane" 1 (__tcz_modal_run scratch ''; command tmux -L $sock list-panes -F '#{@tmux_lives_scratch}' | grep -c '^1$')
fresh_server
t "run categorize runs (no crash)" 0 (__tcz_modal_run categorize ''; echo $status)
t "run close is a no-op" 0 (__tcz_modal_run close ''; echo $status)
t "run picker uses deferred run-shell -b" yes (string match -q '*run-shell -b*open-switcher*' -- (functions __tcz_modal_run | string collect); and echo yes; or echo no)
command tmux -L $sock kill-server 2>/dev/null
# loop-free launcher wiring (interactive popup is runtime-verified)
set -g MSRC (functions __tcz_modal | string collect)
t "modal reads one key (no while loop)" yes (string match -q '*__tcz_modal_readkey*' -- "$MSRC"; and string match -q '*while true*' -- "$MSRC"; and echo no; or echo yes)
t "modal draws legend" yes (string match -q '*__tcz_modal_legend*' -- "$MSRC"; and echo yes; or echo no)
t "modal dispatches via run" yes (string match -q '*__tcz_modal_run*' -- "$MSRC"; and echo yes; or echo no)

# dispatch smoke test: modal-menu wiring in __tcz_main
set -g MAINSRC (functions __tcz_main | string collect)
t "main dispatches modal" yes (string match -q '*case modal*' -- "$MAINSRC"; and echo yes; or echo no)
t "main dispatches modal-menu" yes (string match -q '*modal-menu*' -- "$MAINSRC"; and echo yes; or echo no)
t "main dispatches scratch" yes (string match -q '*case scratch*' -- "$MAINSRC"; and echo yes; or echo no)

# ---------------------------------------------------------------------
# M-m modal "k" theme entry (Task 6): opens the theme picker (the verb itself
# lands in Task 8), mirroring picker/bar color's deferred-popup pattern
# ---------------------------------------------------------------------
t "modal action k -> theme" theme (__tcz_modal_action k)
t "modal readkey byte 6b (k) -> k" k (printf 'k' | __tcz_modal_readkey)
t "modal k opens the theme picker (deferred, own popup)" yes \
    (string match -q '*display-popup -B -E -w 52 -h 85%*theme-picker*' -- (functions __tcz_modal_run | string collect); and echo yes; or echo no)
set -g LEGEND (__tcz_modal_legend 0 M-m M-t M-r M-s | string collect)
t "modal legend names the theme" yes (string match -q '*k theme*' -- "$LEGEND"; and echo yes; or echo no)
# display-menu is the no-display-popup fallback for tmux builds WITHOUT
# display-popup — so a theme row that itself opens a display-popup could never
# work there (Task 8 review carry-over). Dropped from the menu; the CLI
# (`tmux-lives setup theme list`/knobs) is the no-popup surface instead.
set -g MENUARGS (__tcz_modal_menu_args | string collect)
t "menu_args no longer offers a theme row (no-display-popup fallback can't use it)" no \
    (string match -q '*theme*theme-picker*' -- "$MENUARGS"; and echo yes; or echo no)

# ---------------------------------------------------------------------
# recolor: emit the ShellFish OSC to attached ShellFish clients
# ---------------------------------------------------------------------
set -g tt1 /tmp/tcz-tty1-$fish_pid; set -g tt2 /tmp/tcz-tty2-$fish_pid
rm -f $tt1 $tt2; touch $tt1 $tt2
function tmux
    if test "$argv[1]" = list-clients
        printf '111\t%s\n222\t%s\n' "$tt1" "$tt2"
    else
        command tmux $argv
    end
end
# __tcz_recolor resolves @tmux_lives_tabs_color via __tcz_tab_color's memoized
# read (tick-call-batching task 2) -- flush so this section's direct calls
# (bypassing __tcz_main's own flush-on-entry) see the real, isolated test
# server's current (unset) tabs_color rather than a table some earlier
# section's assertions left behind.
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
set -gx tmux_lives_fake_environ "LC_TERMINAL=ShellFish"
__tcz_recolor '#1f6feb'
t "recolor emits OSC to shellfish client 1" yes (test -s $tt1; and echo yes; or echo no)
t "recolor emits OSC to shellfish client 2" yes (test -s $tt2; and echo yes; or echo no)
t "recolor OSC carries settoolbar" yes (string match -q '*settoolbar*' -- (cat $tt1 | string collect); and echo yes; or echo no)
# non-shellfish env -> no emit
rm -f $tt1; touch $tt1
set -gx tmux_lives_fake_environ "TERM=xterm"
__tcz_recolor '#1f6feb'
t "recolor skips non-shellfish client" no (test -s $tt1; and echo yes; or echo no)
# tick re-emits the stored bar color (self-heal). Stub __tcz_categorize so the
# tick verb does NOT run the full categorize against the live server; reuse the
# recolor block's `tmux` list-clients stub + temp ttys ($tt1/$tt2) above.
functions -c __tcz_categorize __tcz_cat_bak
function __tcz_categorize; end
rm -f $tt1; touch $tt1; set -gx tmux_lives_fake_environ "LC_TERMINAL=ShellFish"
__tcz_main tick "#1f6feb"
t "tick re-emits color to shellfish client" yes (string match -q '*settoolbar*' -- (cat $tt1 | string collect); and echo yes; or echo no)
rm -f $tt1; touch $tt1
__tcz_main tick ''
t "tick with empty color does not emit" no (test -s $tt1; and echo yes; or echo no)
rm -f $tt1; touch $tt1
__tcz_main tick
t "bare tick (no color) does not emit" no (test -s $tt1; and echo yes; or echo no)
functions -e __tcz_categorize; functions -c __tcz_cat_bak __tcz_categorize; functions -e __tcz_cat_bak
set -e tmux_lives_fake_environ
functions -e tmux
rm -f $tt1 $tt2

# --- title emit ---
set -g ttl /tmp/tcz-title-$fish_pid; rm -f $ttl; touch $ttl
__tcz_emit_title $ttl "macwork: tmux-lives (C)"
# OSC 0, not OSC 2: iTerm2 builds its tab label from the session's "icon title",
# which only OSC 0 and OSC 1 set (iterm2.com/documentation-session-title.html);
# OSC 2 there sets the window title alone, so an iTerm2 tab kept whatever the
# local shell last named it (seen 2026-09-23: "~ — macwork" over rocket's tasker).
# OSC 0 sets both titles, and it is what fish itself emits for every bare-shell
# tab title ShellFish and iTerm2 already show. Single quotes don't interpret
# `\033`, so match the literal `]0;` that follows the ESC byte in the file.
set -l ttlbytes (cat $ttl | string collect)
t "emit_title writes OSC 0 + title (sets iTerm2's tab title too)" yes (string match -q '*]0;macwork: tmux-lives (C)*' -- "$ttlbytes"; and echo yes; or echo no)
t "emit_title writes exactly one title escape" 1 (string match -ra ']\d;' -- "$ttlbytes" | count)
rm -f $ttl; touch $ttl
__tcz_emit_title $ttl ""
t "emit_title empty is a no-op" no (test -s $ttl; and echo yes; or echo no)
rm -f $ttl

# session_has_claude / session_title via a tmux stub (switch on subcommand).
# __tcz_session_title reads the ACTIVE PANE's live cwd (project-from-pane-cwd
# design, 2026-08-19/20), not #{session_path}, and consults @tmux_lives_display
# between the claim and the dir fallback.
#
# tick-call-batching task 3: __tcz_session_title's @tmux_lives_name read comes
# from the batched per-pass session memo (__tcz_tmux_load's `list-sessions -F`).
# __tcz_session_has_claude's pane walk is served from the shared per-pass pane
# memo (__tcz_tmux_panes) instead of its own list-panes call. No __tcz_snapshot
# has run in this standalone test (no `case list-panes` row this stub returns
# feeds __tcz_snapshot's own aggregation -- __tcz_session_has_claude calls
# __tcz_tmux_panes directly), so the __tcz_tmux_activepath memo is always empty
# here and every call below exercises the LIVE `display-message` fallback --
# a new `case display-message` row supplies the active pane's cwd directly
# (there is no more session_path position to carry it in). EVERY simulated
# state change below (panes OR path OR name) needs an explicit
# __tcz_tmux_flush before the next __tcz_session_has_claude/__tcz_session_title
# call, or that call would see a STALE memoized value instead of the one just
# set (same idiom this file already uses for __tcz_tmux_global/__tcz_heal_due).
# @tmux_lives_display stays a live show-option read, deliberately NOT migrated
# (see __tcz_session_title's own docstring for why), so it needs no such flush.
function tmux
    switch "$argv[1]"
        case list-panes
            printf '%s\n' $tcz_test_panes    # __tcz_session_has_claude: cmd\tpid per pane
        case show-option
            echo $tcz_test_display           # @tmux_lives_display override (still live)
        case display-message
            echo $tcz_test_path              # the active pane's live cwd (fallback only)
        case list-sessions
            # @tmux_lives_name (10, last, greedy) is the only field
            # __tcz_session_title reads from this row; the rest (attached/
            # last_attached/path/created/claude/auto_name/display/claude_ran) are unused.
            printf 'sA\t0\t0\t\t\t\t\t\t\t%s\n' $tcz_test_name
    end
end
set -g __tcz_oldhome $HOME; set -g HOME /home/x; set -g tmux_lives_hostname macwork
set -g tcz_test_panes (printf 'fish\t999')
set -g tcz_test_path /home/x/workspace/tmux-lives
set -g tcz_test_name ''
set -g tcz_test_display ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "session_has_claude false for shells" no (__tcz_session_has_claude sA; and echo yes; or echo no)
t "session_title no claude" "[m] tmux-lives" (__tcz_session_title sA)
set -g tcz_test_panes (printf 'claude\t999')
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "session_has_claude true with a claude pane" yes (__tcz_session_has_claude sA; and echo yes; or echo no)
t "session_title with claude" "[m] tmux-lives (C)" (__tcz_session_title sA)
set -g tcz_test_panes (printf 'fish\t999')
set -g tcz_test_display 'My Project'
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "session_title honors @tmux_lives_display over dir" "[m] My Project" (__tcz_session_title sA)
set -g tcz_test_name 'Neurotto CLI'
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "session_title honors @tmux_lives_name over display and dir" "[m] Neurotto CLI" (__tcz_session_title sA)
functions -e tmux
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
set -g HOME $__tcz_oldhome; set -e __tcz_oldhome; set -e tmux_lives_hostname; set -e tcz_test_panes; set -e tcz_test_path; set -e tcz_test_name; set -e tcz_test_display

# empty active-pane cwd must not shift args (arg-shift guard)
function tmux
    switch "$argv[1]"
        case list-panes
            printf 'claude\t999\n'           # session has claude
        case display-message
            echo ''                          # empty active-pane cwd
        case list-sessions
            printf 'sA\t0\t0\t\t\t\t\t\t\t\n'   # empty name (10)
    end
end
set -g __tcz_oldhome $HOME; set -g HOME /home/x; set -g tmux_lives_hostname macwork
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "session_title empty pane cwd keeps the (C) flag (no arg-shift)" "[m]  (C)" (__tcz_session_title sA)
functions -e tmux
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
set -g HOME $__tcz_oldhome; set -e __tcz_oldhome; set -e tmux_lives_hostname

# ---------------------------------------------------------------------
# __tcz_theme title — section separators in dimmed orange
# ---------------------------------------------------------------------
# The brand orange pulled down ~18%: distinct from the frame rule AND from the
# undimmed brand the picker uses for its own `theme` title in the top border.
t "theme title role is the dimmed orange" (printf '\e[38;2;210;120;42m') (__tcz_theme title)
set -g ZS (__tcz_thp_zsep 40 schemes (__tcz_theme border) (__tcz_theme reset))
t "zsep label wears the title role" 1 (string match -q '*'(__tcz_theme title)'*' -- "$ZS"; and echo 1; or echo 0)
t "zsep label no longer wears muted"  0 (string match -q '*'(__tcz_theme muted)'*' -- "$ZS"; and echo 1; or echo 0)
t "zsep is still exactly w visible cols" 42 (string length --visible -- "$ZS")
# an empty label still falls through to the plain rule
t "zsep with no label is the plain rule" 42 (string length --visible -- (__tcz_thp_zsep 40 '' (__tcz_theme border) (__tcz_theme reset)))

# ---------------------------------------------------------------------
# __tcz_status_right_merge — pure: keep a FOREIGN #() hook, replace ours
# ---------------------------------------------------------------------
# tmux-continuum schedules its autosave by prepending #(continuum_save.sh) to
# status-right — the status bar's refresh IS its scheduler, there is no daemon.
# A bare `set -g status-right` in the fragment discards it, and autosave stops
# permanently and silently. Recovery today is accidental: it only works because
# ~/.tmux.conf happens to source the fragment BEFORE the tpm run-line, so tpm
# re-sources continuum.tmux, which re-prepends — and even that is skipped when
# continuum's own `another_tmux_server_running` guard trips.
# The function must EXIST. Without this, every assertion below is invisible: when a
# command substitution calls an undefined function fish aborts the whole statement, so
# `t` never runs, nothing prints, and this suite (no pass counter) still says ALL PASS.
t "srm the function exists" 1 (functions -q __tcz_status_right_merge; and echo 1; or echo 0)
set -g OURS '#{T:@tmux_lives_status_right}#(cat.fish tick)'
# a foreign hook already present is kept, ours goes after it
t "srm keeps a foreign hook" "#(FOREIGN)$OURS" (__tcz_status_right_merge '#(FOREIGN)' "$OURS")
# re-merging an already-merged value is idempotent (the fragment re-sources often)
t "srm is idempotent" "#(FOREIGN)$OURS" (__tcz_status_right_merge "#(FOREIGN)$OURS" "$OURS")
# tmux's DEFAULT status-right carries no #() and must be replaced, not preserved
t "srm drops tmux's default" "$OURS" (__tcz_status_right_merge '"#{=21:pane_title}" %H:%M %d-%b-%y' "$OURS")
# empty / unset current
t "srm handles an empty current" "$OURS" (__tcz_status_right_merge '' "$OURS")
# a value that is already exactly ours stays exactly ours
t "srm handles an exact match" "$OURS" (__tcz_status_right_merge "$OURS" "$OURS")
# a foreign hook with NO marker present (first install after a plugin got there first)
t "srm keeps a foreign hook with no marker" "#(FOREIGN)$OURS" (__tcz_status_right_merge '#(FOREIGN)' "$OURS")
# ours may have been rendered with a DIFFERENT baked colour — the old one is replaced,
# not accumulated (this is what `setup color` relies on)
t "srm replaces a stale rendering of ours" "#(FOREIGN)$OURS" (__tcz_status_right_merge '#(FOREIGN)#{T:@tmux_lives_status_right}#(cat.fish tick OLDCOLOR)' "$OURS")
# several stacked hooks are all kept
t "srm keeps multiple foreign hooks" "#(A)#(B)$OURS" (__tcz_status_right_merge '#(A)#(B)' "$OURS")
# a hook with surrounding whitespace still qualifies
t "srm tolerates whitespace around hooks" "  #(A) $OURS" (__tcz_status_right_merge '  #(A) ' "$OURS")
# a user's DECORATED status-right is dropped, not welded on forever: keeping
# `#(uptime) %H:%M` would paint their clock beside ours with no way to remove it
t "srm drops a decorated foreign value" "$OURS" (__tcz_status_right_merge '#(uptime) %H:%M' "$OURS")
# CONTRACT: only a PREFIX is preserved. continuum prepends (verified in continuum.tmux),
# so this covers the real case; a plugin using `set -ga status-right` would be dropped.
t "srm keeps only a prefix, not a suffix" "$OURS" (__tcz_status_right_merge "$OURS#(APPENDED)" "$OURS")
# KNOWN LIMIT: a group ends at its first ')', so a hook whose command contains a literal
# ')' is not recognised. Pinned so the behaviour is a decision, not a surprise.
t "srm known limit: a hook containing ) is dropped" "$OURS" (__tcz_status_right_merge '#(echo (x))' "$OURS")

# ---------------------------------------------------------------------
# __tcz_status_format — pure status-format[0] builder
# ---------------------------------------------------------------------
set -g SF (__tcz_status_format)
t "sf has all three align zones" yes (string match -q '*#[align=left]*' -- "$SF"; and string match -q '*#[align=centre]*' -- "$SF"; and string match -q '*#[align=right]*' -- "$SF"; and echo yes; or echo no)
t "sf right zone renders status-right (tick/continuum preserved)" yes (string match -q '*#{T;=/#{status-right-length}:status-right}*' -- "$SF"; and echo yes; or echo no)
t "sf window list is names-only, no trailing sep" yes (string match -q '*#{W:*window_end_flag*window-status-separator*' -- "$SF"; and echo yes; or echo no)
t "sf window list template-expands the option" yes (string match -q '*#{T:window-status-format}*' -- "$SF"; and echo yes; or echo no)
t "sf identity honors @tmux_lives_name then @tmux_lives_display then session_name" yes (string match -q '*#{?#{!=:#{@tmux_lives_name},},#{@tmux_lives_name},#{?#{!=:#{@tmux_lives_display},},#{@tmux_lives_display},#{session_name}}}*' -- "$SF"; and echo yes; or echo no)
t "sf identity uses the collapsed claude idiom (single readable ✦ mark)" yes (string match -q '*✦#[fg=#{@tmux_lives_text_fg}] #{?#{!=:#{@tmux_lives_name},},#{@tmux_lives_name},#{?#{!=:#{@tmux_lives_display},},#{@tmux_lives_display},#{@tmux_lives_claude}}}*' -- "$SF"; and echo yes; or echo no)
t "sf separator is format-expanded (T:)" yes (string match -q '*#{T:window-status-separator}*' -- "$SF"; and echo yes; or echo no)
t "sf centre identity wears the text role" yes (string match -q '*#[fg=#{@tmux_lives_text_fg}]#{?#{!=:#{@tmux_lives_claude},*' -- "$SF"; and echo yes; or echo no)
t "identity ✦ wears the mark role" yes (string match -q '*#[fg=#{@tmux_lives_mark_fg}]✦*' -- (__tcz_status_identity); and echo yes; or echo no)
t "sf host cap picks glyph by host_kind" yes (string match -q '*#{?#{==:#{@tmux_lives_host_kind},remote},#{@tmux_lives_glyph_remote},#{@tmux_lives_glyph_local}}*' -- "$SF"; and echo yes; or echo no)
t "sf host cap shows hostname" yes (string match -q '*#{host_short}*' -- "$SF"; and echo yes; or echo no)
t "sf prefix shows chevron via client_prefix" yes (string match -q '*#{?client_prefix,*❯*' -- "$SF"; and echo yes; or echo no)
t "sf resize badge via key-table" yes (string match -q '*#{?#{==:#{client_key_table},tmuxlives-resize},*◇ RESIZE ◇*' -- "$SF"; and echo yes; or echo no)
t "sf caps recolor on prefix/resize" yes (string match -q '*#{@tmux_lives_prefix_color}*' -- "$SF"; and string match -q '*#{@tmux_lives_resize_color}*' -- "$SF"; and string match -q '*#{@tmux_lives_cap_bg}*' -- "$SF"; and echo yes; or echo no)

# --- identity collapse (behavioral, private -L socket): a --name-derived claude
#     session shows a single readable "✦ name", NOT the redundant "slug ✦ name".
#     (Regression 2026-07-10: "TMUX-Setup-13 ✦ TMUX Setup 13" — session slug is
#     slugify(claude --name), so the old append-form doubled the identity.)
# __tcz_status_identity returns a tmux format string, and a grep cannot tell a
# working #{?...} nesting from a malformed one — tmux does not error on a bad
# format, it silently renders literal text or nothing, and source-file returns
# rc 0 with zero stderr even on a bad line (this repo has shipped that exact class
# of bug once already: an unquoted #hex value tmux read as a comment). The grep
# checks below are necessary but not sufficient; expanding the format through a
# REAL tmux (display-message -p, the same expansion path the status bar uses) is
# what actually proves the three-level precedence — claim, then display, then the
# original fallback — on both the claude and non-claude branches.
set -g ident (__tcz_status_identity)
t "identity: consults the display option" 1 (string match -q '*@tmux_lives_display*' -- "$ident"; and echo 1; or echo 0)
t "identity: the claim still appears first" 1 (test (string match -r '@tmux_lives_name' -- "$ident" | count) -ge 1; and echo 1; or echo 0)
set -e ident

set -g idsock tli-id-$fish_pid
command tmux -L $idsock new-session -d -s TMUX-Setup-13 2>/dev/null
command tmux -L $idsock new-session -d -s gen-1 2>/dev/null
command tmux -L $idsock new-session -d -s disp-only 2>/dev/null
command tmux -L $idsock set -g @tmux_lives_mark_fg default 2>/dev/null
command tmux -L $idsock set -g @tmux_lives_text_fg default 2>/dev/null
set -g IDFMT (__tcz_status_identity)
command tmux -L $idsock set-option -t TMUX-Setup-13 @tmux_lives_claude "TMUX Setup 13" 2>/dev/null
t "identity: claude session collapses to a single '✦ name'" "#[fg=default]✦#[fg=default] TMUX Setup 13" (command tmux -L $idsock display-message -p -t TMUX-Setup-13 "$IDFMT" 2>/dev/null)
t "identity: non-claude session shows its name only" "gen-1" (command tmux -L $idsock display-message -p -t gen-1 "$IDFMT" 2>/dev/null)
# non-claude: display wins over the session_name fallback
command tmux -L $idsock set-option -t disp-only @tmux_lives_display "Proj A" 2>/dev/null
t "identity: non-claude display wins over session_name" "Proj A" (command tmux -L $idsock display-message -p -t disp-only "$IDFMT" 2>/dev/null)
# non-claude: the claim still wins over display, not just over the old fallback
command tmux -L $idsock set-option -t disp-only @tmux_lives_name "Claimed" 2>/dev/null
t "identity: non-claude claim wins over display" "Claimed" (command tmux -L $idsock display-message -p -t disp-only "$IDFMT" 2>/dev/null)
# claude: display wins over the claude-name fallback
command tmux -L $idsock set-option -t TMUX-Setup-13 @tmux_lives_display "Proj B · task" 2>/dev/null
t "identity: claude display wins over the claude name" "#[fg=default]✦#[fg=default] Proj B · task" (command tmux -L $idsock display-message -p -t TMUX-Setup-13 "$IDFMT" 2>/dev/null)
# claude: the claim still wins over display
command tmux -L $idsock set-option -t TMUX-Setup-13 @tmux_lives_name "Neurotto CLI" 2>/dev/null
t "identity: @tmux_lives_name overrides the claude name (still ✦-marked)" "#[fg=default]✦#[fg=default] Neurotto CLI" (command tmux -L $idsock display-message -p -t TMUX-Setup-13 "$IDFMT" 2>/dev/null)
command tmux -L $idsock kill-server 2>/dev/null
set -e idsock; set -e IDFMT

# real-tmux integration: __tcz_session_title must resolve the ACTIVE PANE's
# live cwd (project-from-pane-cwd design, 2026-08-19/20, reversing the prior
# #{session_path} choice), not the session's fixed creation dir, and must
# still consult @tmux_lives_display before falling back to the dir. This is
# what restores pre-naming-cycle behaviour: a `cd` in the pane, or switching
# to a different window, now DOES relabel the tab -- intended, since this is
# what makes an unowned hand-named session (e.g. myems-web-con) show its REAL
# directory instead of a stale/generic one. `display-message -p -t <tgt>
# '#{pane_current_path}'` resolves to the CURRENTLY SELECTED window's active
# pane (verified empirically -- see conf.d/tmux.fish's own probe history),
# targeted via __tcz_session_target's "=name:" form for the same window-name
# collision reason the neighbouring show-option call already documents.
# The stub tests above can't catch a real-tmux targeting quirk, so drive a
# private -L socket, following the suite's existing pattern.
set -g tsock tcz-title-$fish_pid
set -g twdir /tmp/tcz-titledir-$fish_pid
rm -rf $twdir; mkdir -p $twdir/deep
command tmux -L $tsock -f /dev/null new-session -d -s realsess -c $twdir 2>/dev/null
# ts1's pane cd's into deep/ right after the session starts. No send-keys: typing
# into a real interactive shell would land in the operator's actual history (only
# fish's is redirected, by XDG_DATA_HOME at the top, and this exact class
# of leak has hit this repo twice already). Baking the cd into the pane's own start
# command writes no history at all and settles near-instantly.
command tmux -L $tsock -f /dev/null new-session -d -s ts1 -c $twdir "cd $twdir/deep; exec sleep 60" 2>/dev/null
sleep 0.3
function tmux; command tmux -L $tsock $argv; end
set -g tmux_lives_hostname boxhost
# tick-call-batching task 3: __tcz_session_title's @tmux_lives_name read is now
# served from the per-pass session memo -- flush before the first read against
# this fresh $tsock server, so nothing an earlier test cached leaks in here.
# No __tcz_snapshot has run against $tsock this pass, so __tcz_tmux_activepath
# is empty and every call below exercises the LIVE display-message fallback --
# the real-tick, zero-extra-call (memoized) path is proven separately below.
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "session_title resolves the active pane's cwd (real tmux, no cd)" "[b] "(basename $twdir) (__tcz_session_title realsess)
t "title: THE decisive assertion -- a cd inside the pane DOES relabel the tab (was pinned to session start dir pre-fix)" "[b] deep" (__tcz_session_title ts1)
command tmux -L $tsock set-option -t ts1 @tmux_lives_display "My Project" 2>/dev/null
t "title: honors @tmux_lives_display over the dir" "[b] My Project" (__tcz_session_title ts1)
command tmux -L $tsock set-option -t ts1 @tmux_lives_name "Claimed" 2>/dev/null
# @tmux_lives_name is memoized (unlike @tmux_lives_display just above, which
# stays a live read) -- the write above happened after the memo was loaded, so
# it must be flushed or this read would see the pre-write empty name instead.
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "title: the claim still wins over display" "[b] Claimed" (__tcz_session_title ts1)

# multi-window: __tcz_session_title must TRACK whichever window is currently
# selected -- `list-panes`/`display-message -t session` (no -s) resolve to
# the session's CURRENTLY SELECTED window's active pane (verified: exactly
# one row, not one per window), so both creating a new window (which
# activates it) and later re-selecting an older one must be visible in the
# title. This is the reversal of the prior "stays stable across window
# selection" guarantee -- session names in this system already track live
# state, and a fixed session-start dir was the exception, not the rule.
mkdir -p $twdir/mw-start $twdir/mw-w1 $twdir/mw-w2
command tmux -L $tsock -f /dev/null new-session -d -s mw -c $twdir/mw-start 2>/dev/null
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "title: multi-window baseline is the lone window's active pane" "[b] mw-start" (__tcz_session_title mw)
command tmux -L $tsock -f /dev/null new-window -t mw -c $twdir/mw-w1 2>/dev/null
sleep 0.2
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "title: a newly-created (and thus newly-active) window relabels the tab" "[b] mw-w1" (__tcz_session_title mw)
command tmux -L $tsock -f /dev/null new-window -t mw -c $twdir/mw-w2 2>/dev/null
sleep 0.2
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "title: a second new window relabels the tab again" "[b] mw-w2" (__tcz_session_title mw)
command tmux -L $tsock select-window -t mw:0 2>/dev/null
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "title: re-selecting the FIRST window moves the tab back (genuinely tracks selection, not just 'latest')" "[b] mw-start" (__tcz_session_title mw)
command tmux -L $tsock select-window -t mw:1 2>/dev/null
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "title: selecting the middle window tracks it too" "[b] mw-w1" (__tcz_session_title mw)

functions -e tmux
command tmux -L $tsock kill-server 2>/dev/null
set -e tmux_lives_hostname; set -e tsock; rm -rf $twdir; set -e twdir
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# The memoized, zero-extra-call path: within a REAL tick pass, __tcz_categorize
# already walked every pane (via __tcz_snapshot), so __tcz_session_title's
# fallback must be served from that SAME memo (__tcz_tmux_activepath) rather
# than issuing its own live display-message call. Proven by SPYING on emitted
# tmux commands, not by end state (a live call and a memoized read produce the
# identical title -- the whole point is which one gets used, exactly the
# discipline test-tmux-tick-calls.fish applies to the tick as a whole).
set -g mtsock tcz-title-memo-$fish_pid
# -c $HOME (a generic, excluded dir): the session gets NO project and NO
# display, which is what forces __tcz_session_title all the way through to
# the dir-fallback branch this test exists to check -- a project dir would
# get a live @tmux_lives_display show-option hit first (categorize writes
# one), short-circuiting before __tcz_tmux_activepath is ever consulted and
# making the assertion below pass vacuously regardless of memoization.
set -g tmux_lives_hostname boxhost-memo
command tmux -L $mtsock -f /dev/null new-session -d -s 0 -c $HOME 'sleep 500' 2>/dev/null
sleep 0.3
function tmux; command tmux -L $mtsock $argv; end
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_categorize   # populates __tcz_tmux_activepath for the (now-renamed, gen-1) session
set -l mtname (command tmux -L $mtsock list-sessions -F '#{session_name}')
t "title/memo fixture: the session was actually promoted to gen-N (no display to short-circuit on)" "gen-1" "$mtname"
function tmux; set -a __mt_cmds "$argv"; command tmux -L $mtsock $argv; end
set -g __mt_cmds
set -l mttitle (__tcz_session_title "$mtname")
functions -e tmux
t "title: the memoized fallback still resolves the right dir" "[b] ~" "$mttitle"
t "title: within a tick pass, the memoized active-pane path costs zero display-message calls" "0" \
    (count (string match -r 'display-message' -- $__mt_cmds))
set -e __mt_cmds mtname mttitle tmux_lives_hostname
command tmux -L $mtsock kill-server 2>/dev/null
set -e mtsock
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# retitle: per-client loop, terminal-agnostic (Fix 1, 2026-09) -- title
# emission no longer gates on __tcz_client_terminal; only __tcz_recolor and
# __tcz_on_attach's colour escapes stay terminal-specific. Stub session_title
# + list-clients.
set -g rt1 /tmp/tcz-rt1-$fish_pid; set -g rt2 /tmp/tcz-rt2-$fish_pid
rm -f $rt1 $rt2; touch $rt1 $rt2
functions -c __tcz_session_title __tcz_st_bak
function __tcz_session_title; echo "t-$argv[1]"; end
function tmux
    test "$argv[1]" = list-clients; and printf '111\t%s\tsA\n222\t%s\tsB\n' "$rt1" "$rt2"
end
set -gx tmux_lives_fake_environ "LC_TERMINAL=ShellFish"
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_retitle
t "retitle titles shellfish client 1" yes (string match -q '*t-sA*' -- (cat $rt1 | string collect); and echo yes; or echo no)
t "retitle titles shellfish client 2" yes (string match -q '*t-sB*' -- (cat $rt2 | string collect); and echo yes; or echo no)
rm -f $rt1; touch $rt1
set -gx tmux_lives_fake_environ "TERM=xterm"
__tcz_retitle
# Inverted 2026-09: this used to assert the client was SKIPPED -- that was
# the bug itself (a client whose environment lacks LC_TERMINAL, e.g. one
# spawned by this project's own session picker via a re-exec that does not
# carry it through, stayed frozen on its old tab title forever). Now every
# attached client gets a title regardless of what __tcz_client_terminal
# reports. This IS the regression test for the diagnosed bug.
t "retitle titles a client with an unidentifiable terminal too (regression test)" yes (string match -q '*t-sA*' -- (cat $rt1 | string collect); and echo yes; or echo no)
functions -e tmux; functions -e __tcz_session_title; functions -c __tcz_st_bak __tcz_session_title; functions -e __tcz_st_bak
set -e tmux_lives_fake_environ
rm -f $rt1 $rt2
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# ---------------------------------------------------------------------
# retitle dedup/force (independent of Fix 1's terminal-gate removal): a
# client with an unidentifiable terminal now gets a title at all, but the
# per-tty dedup contract from tick-call-batching task 5 must still hold --
# mode=dedup emits only on change, anything else (force) always emits.
# ---------------------------------------------------------------------
set -g rt3 /tmp/tcz-rt3-$fish_pid
rm -f $rt3; touch $rt3
functions -c __tcz_session_title __tcz_st_bak
function __tcz_session_title; echo "dt-$argv[1]"; end
function tmux
    test "$argv[1]" = list-clients; and printf '333\t%s\tsD\n' "$rt3"
end
set -gx tmux_lives_fake_environ "TERM=xterm"
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_retitle dedup
set -l rt3_1 (cat $rt3 | string collect)
t "retitle dedup: first pass emits (no prior cache)" yes (string match -q '*dt-sD*' -- "$rt3_1"; and echo yes; or echo no)
rm -f $rt3; touch $rt3
__tcz_retitle dedup
set -l rt3_2 (cat $rt3 | string collect)
t "retitle dedup: unchanged title is suppressed on the next pass" '' "$rt3_2"
__tcz_retitle
set -l rt3_3 (cat $rt3 | string collect)
t "retitle force: emits even though the title has not changed" yes (string match -q '*dt-sD*' -- "$rt3_3"; and echo yes; or echo no)
functions -e tmux; functions -e __tcz_session_title; functions -c __tcz_st_bak __tcz_session_title; functions -e __tcz_st_bak
set -e tmux_lives_fake_environ
rm -f $rt3; set -e rt3
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# ---------------------------------------------------------------------
# colour paths stay terminal-gated (the assertion that stops a future edit
# from over-applying Fix 1): a client with an unidentifiable terminal gets
# a title (above) but must still get NO colour escape from __tcz_recolor.
# ---------------------------------------------------------------------
set -g CG_LOG
functions -c __tcz_emit_barcolor __tcz_ebc_bak
function __tcz_emit_barcolor; set -g CG_LOG $CG_LOG "c:$argv[2]"; end
functions -c __tcz_emit_title __tcz_et_bak
function __tcz_emit_title; set -g CG_LOG $CG_LOG "t:$argv[2]"; end
functions -c __tcz_session_title __tcz_st_bak
function __tcz_session_title; echo "cg-$argv[1]"; end
function tmux
    test "$argv[1]" = list-clients; and printf '555\t/dev/pts/cg-%s\tsE\n' $fish_pid
end
set -gx tmux_lives_fake_environ "TERM=xterm"
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_recolor '#654321'
__tcz_retitle
set -l cg_log "$CG_LOG"
t "colour gate: unidentifiable client still gets a title" yes (string match -q '*t:cg-sE*' -- "$cg_log"; and echo yes; or echo no)
t "colour gate: unidentifiable client gets NO colour escape" yes (string match -q '*c:*' -- "$cg_log"; and echo no; or echo yes)
functions -e tmux __tcz_emit_barcolor __tcz_emit_title __tcz_session_title
functions -c __tcz_ebc_bak __tcz_emit_barcolor; functions -e __tcz_ebc_bak
functions -c __tcz_et_bak __tcz_emit_title; functions -e __tcz_et_bak
functions -c __tcz_st_bak __tcz_session_title; functions -e __tcz_st_bak
set -e tmux_lives_fake_environ CG_LOG
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# ---------------------------------------------------------------------
# emit-cache pruning (Fix 2): a departed client's title/color entries are
# dropped; a still-attached client's are kept. /dev/ttysNNN paths are
# OS-recycled, so a leaked entry could later collide with an unrelated new
# client on the same path. Run the transition TWICE, as two independent
# tick-shaped passes (flush + reseed between them) -- a stateful defect
# that survives one transition often fails on the second.
# ---------------------------------------------------------------------
set -g PRUNE_UNSET
function tmux
    switch "$argv[1]"
        case list-clients
            printf '%s\n' $PRUNE_ROWS
        case set
            contains -- -gu $argv; and set -ga PRUNE_UNSET "$argv[-1]"
        case '*'
    end
end

# Pass 1: A attached, B departed (B's cache is a leftover from an earlier tick).
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
set -g __tcz_tmux_loaded 1
set -g __tcz_tmux_g_emit_devptsAA_title 'old-A-title'
set -g __tcz_tmux_g_emit_devptsAA_color '#111111'
set -g __tcz_tmux_g_emit_devptsBB_title 'old-B-title'
set -g __tcz_tmux_g_emit_devptsBB_color '#222222'
set -g PRUNE_ROWS (printf '111\t/dev/pts/AA\tsA')
__tcz_emit_prune
t "prune 1: B's departed title entry is unset via tmux" 0 (contains -- '@tmux_lives_emit_devptsBB_title' $PRUNE_UNSET; echo $status)
t "prune 1: B's departed color entry is unset via tmux" 0 (contains -- '@tmux_lives_emit_devptsBB_color' $PRUNE_UNSET; echo $status)
set -l bb1 (__tcz_tmux_global emit_devptsBB_title)
t "prune 1: B's memo entry is actually gone" '' "$bb1"
set -l aa1 (__tcz_tmux_global emit_devptsAA_title)
t "prune 1: A's live entry is untouched" 'old-A-title' "$aa1"
t "prune 1: A was never targeted by an unset" 1 (contains -- '@tmux_lives_emit_devptsAA_title' $PRUNE_UNSET; echo $status)

# Pass 2 (a later tick): A has now departed; B's tty path was reused by a
# brand-new client that just got a fresh title cached (mirrors the ordering
# __tcz_retitle itself produces: __tcz_emit_set writes a NEW value for a
# reused tty before this same pass's own __tcz_emit_prune runs).
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
set -g __tcz_tmux_loaded 1
set -g __tcz_tmux_g_emit_devptsAA_title 'old-A-title'
set -g __tcz_tmux_g_emit_devptsAA_color '#111111'
set -g __tcz_tmux_g_emit_devptsBB_title 'new-B-title'
set -g __tcz_tmux_g_emit_devptsBB_color '#333333'
set -g PRUNE_ROWS (printf '222\t/dev/pts/BB\tsB')
set -g PRUNE_UNSET
__tcz_emit_prune
t "prune 2: A's now-departed title entry is unset via tmux" 0 (contains -- '@tmux_lives_emit_devptsAA_title' $PRUNE_UNSET; echo $status)
t "prune 2: A's now-departed color entry is unset via tmux" 0 (contains -- '@tmux_lives_emit_devptsAA_color' $PRUNE_UNSET; echo $status)
set -l aa2 (__tcz_tmux_global emit_devptsAA_title)
t "prune 2: A's memo entry is actually gone" '' "$aa2"
set -l bb2 (__tcz_tmux_global emit_devptsBB_title)
t "prune 2: B's freshly-reattached entry survives, not treated as stale" 'new-B-title' "$bb2"

functions -e tmux
set -e PRUNE_UNSET PRUNE_ROWS
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# ---------------------------------------------------------------------
# per-tty emit dedup: the tick must emit only when the value changed
# ---------------------------------------------------------------------
set -g EMITTED
functions -q __tcz_emit_barcolor; and functions -c __tcz_emit_barcolor __tcz_ebc_bak
function __tcz_emit_barcolor; set -g EMITTED $EMITTED "c:$argv[2]"; end
functions -q __tcz_client_terminal; and functions -c __tcz_client_terminal __tcz_ct_bak
function __tcz_client_terminal; echo shellfish; end   # every client is ShellFish
set -g DEDUP_color ''
function tmux
    switch "$argv[1]"
        case list-clients; printf '111\t/dev/pts/9\n'
        case show
            # __tcz_recolor now resolves @tmux_lives_tabs_color (v3 Phase 2) via
            # __tcz_tab_color, which since tick-call-batching task 2 reads a
            # memoized ONE-SHOT bulk `show -g` (argv[2] = -g) rather than a
            # per-key `show -gv @key` (argv[2] = -gv) -- keep the two shapes
            # distinct or the tabs-role lookup would alias onto $DEDUP_color
            # (the per-tty cache, still read per-key/unbatched) and skew this
            # dedup test.
            if test "$argv[2]" = -g
                echo "@tmux_lives_tabs_color ''"
            else
                echo $DEDUP_color            # show -gv @..._color (per-tty cache)
            end
        case set; set -g DEDUP_color "$argv[-1]"  # set -g @..._color <val>
        case '*'
    end
end
# __tcz_tab_color's bulk read is memoized per pass -- flush so THIS section's
# stub (not whatever an earlier section left behind) is what gets loaded.
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
# key sanitization
t "emit_key strips non-alnum" devpts9 (__tcz_emit_key /dev/pts/9)
# force always emits + caches
__tcz_recolor '#111111'
t "recolor force emits" 'c:#111111' "$EMITTED[-1]"
t "recolor force caches the value" '#111111' "$DEDUP_color"
# dedup with cache == value -> skip
set -g EMITTED
__tcz_recolor '#111111' dedup
t "recolor dedup skips unchanged" '' "$EMITTED"
# dedup with a changed value -> emit + recache
__tcz_recolor '#222222' dedup
t "recolor dedup emits on change" 'c:#222222' "$EMITTED[-1]"
t "recolor dedup recaches" '#222222' "$DEDUP_color"
functions -e tmux __tcz_emit_barcolor __tcz_client_terminal
functions -q __tcz_ebc_bak; and functions -c __tcz_ebc_bak __tcz_emit_barcolor; and functions -e __tcz_ebc_bak
functions -q __tcz_ct_bak; and functions -c __tcz_ct_bak __tcz_client_terminal; and functions -e __tcz_ct_bak
set -e EMITTED; set -e DEDUP_color

# ---------------------------------------------------------------------
# staleness: a value written mid-pass is visible to a same-pass read after it
# (tick-call-batching task 5's explicit "add a staleness test"). Against a
# REAL tmux server, not a stub -- a stub could accidentally answer correctly
# without the memo'"'"'s write-through actually doing anything; this exercises
# __tcz_emit_set's real tmux write AND its in-process memo write together,
# and __tcz_emit_get's read of __tcz_tmux_global -> __tcz_tmux_load's real
# `show -g` + __tcz_tmux_unquote parse for the cross-pass case.
# ---------------------------------------------------------------------
set -g stsock tcz-stale-$fish_pid
command tmux -L $stsock new-session -d -s stale-sess 2>/dev/null
sleep 0.2
function tmux; command tmux -L $stsock $argv; end
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

set -g STTY /dev/pts/77
t "staleness: an unset emit key reads empty before any write" "" (__tcz_emit_get $STTY color)

__tcz_emit_set $STTY color '#abc123'
# THE staleness assertion: write mid-pass, then read the SAME key right
# after -- no flush between the write and this read -- must see the value
# just written, not whatever was cached (nothing, here) before the write.
t "staleness: a value written mid-pass is visible to a same-pass read after it" '#abc123' (__tcz_emit_get $STTY color)

# a write only touches its own key -- an unrelated tty's cache is untouched
t "staleness: a write does not leak into an unrelated cached key" "" (__tcz_emit_get /dev/pts/78 color)

# a SECOND write to the SAME key is visible immediately too, not just the first
__tcz_emit_set $STTY color '#def456'
t "staleness: a second same-pass write is visible immediately as well" '#def456' (__tcz_emit_get $STTY color)

# cross-pass: flushing and reloading must pick up what was actually persisted
# to the real tmux option, not just the in-process memo half -- proves
# __tcz_emit_set's tmux write and its memo write-through agree with each
# other, not merely that the memo half looks right in isolation.
__tcz_tmux_flush
t "staleness: the write also reached real tmux, not only the in-process memo" '#def456' (__tcz_emit_get $STTY color)

functions -e tmux
command tmux -L $stsock kill-server 2>/dev/null
set -e stsock; set -e STTY
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# ---------------------------------------------------------------------
# real end-to-end: a session RENAMED by __tcz_categorize mid-pass still gets
# a correctly-composed title for its already-attached client, in the SAME
# `tick` pass (tick-call-batching task 5). This is the concrete scenario the
# read-after-write audit exists to catch: __tcz_tmux_clients loads AFTER
# __tcz_categorize's renames (own docstring), so #{client_session} in this
# pass'"'"'s client memo is the NEW name -- but the per-pass session memo
# (__tcz_tmux_sess_name, and the active-pane-cwd memo beside it) was loaded at
# pass start under the OLD (pre-rename) name, and Task 5 added no
# rename-tracking to it -- only __tcz_categorize'"'"'s own re-key, below, moves
# those keys when a rename lands (see
# __tcz_session_title'"'"'s own docstring for why -- deliberately left live).
# Proven safe here, not assumed: the ONLY thing that triggers a rename
# (a non-empty project) is also exactly what makes __tcz_categorize write
# @tmux_lives_display for that SAME session in the SAME pass, and
# __tcz_session_title'"'"'s live (never-memoized) display read picks that up
# directly by the session'"'"'s NEW name -- short-circuiting before the stale
# path/name memo lookups would ever be consulted.
#
# The project dir'"'"'s own basename is a WEAK discriminator on its own -- it is
# by definition identical to __tcz_dir_display'"'"'s bare-name fallback, so a
# fixture with no task suffix cannot tell "resolved via the live display read"
# apart from "coincidentally fell through to the dir fallback and got the same
# string anyway" (caught in review: an earlier cut of this fixture used a bare
# sleep pane and passed even with the live display read stubbed out from under
# it). A claude pane with --name adds a " · <task>" suffix the dir fallback
# cannot produce, which is what actually discriminates the two paths.
# ---------------------------------------------------------------------
cleanup
mkdir -p $HOME/tcz-rn-$fish_pid
tmux new-session -d -s 0 -c $HOME/tcz-rn-$fish_pid "$shimdir/claude --enable-auto-mode --name Fix the thing"
sleep 0.3
env LC_TERMINAL=ShellFish TERM=xterm-256color script -qec "tmux attach -t 0" /dev/null >/dev/null 2>&1 &
set -l rn_n 0
while test $rn_n -lt 25; and test (tmux list-clients 2>/dev/null | count) -eq 0
    sleep 0.2
    set rn_n (math $rn_n + 1)
end
set -g tmux_lives_hostname rntest
set -l rn_tty (tmux list-clients -F '#{client_tty}')
__tcz_main tick '#445566' >/dev/null 2>&1
set -l rn_names (tmux list-sessions -F '#{session_name}')
set -l rn_key (__tcz_emit_key $rn_tty)
set -l rn_title (tmux show-option -gqv @tmux_lives_emit_"$rn_key"_title)
t "rename-mid-pass: the session was actually renamed off its numeric name" "tcz-rn-$fish_pid" "$rn_names"
t "rename-mid-pass: the attached client's title carries the task suffix (proves the live display read, not the stale-name dir fallback)" "[r] tcz-rn-$fish_pid · Fix the thing (C)" "$rn_title"
set -e tmux_lives_hostname
rm -rf $HOME/tcz-rn-$fish_pid
cleanup

# ---------------------------------------------------------------------
# rename-mid-pass, project-less counterpart (fix wave 2026-08-19): the
# claude+display fixture above is proven safe only because __tcz_categorize
# writes @tmux_lives_display for that SAME session in the SAME pass, and
# __tcz_session_title's live (never-memoized) display read short-circuits
# before the stale-by-old-name path/name memo lookups are ever consulted.
# A project-less rename (numeric -> gen-N, __tcz_categorize's stable-gen-N
# bailout) writes NO display at all, so nothing short-circuits: the
# fallback path lookup DOES get consulted, and it is __tcz_tmux_activepath
# (the active-pane cwd, since the project-from-pane-cwd design; #{session_path}
# when this fixture was written) -- the per-pass memo loaded before this rename
# and, absent __tcz_categorize'"'"'s re-key, still keyed by the pre-rename
# numeric name. Reproduced pre-fix: the
# attached client's IN-PASS title read "<host>: " (blank dir, a by-name
# lookup miss) instead of "<host>: ~".
#
# Started with -f /dev/null and a plain `sleep`, same reasoning as the g2
# fixture above: this is the FIRST new-session after `cleanup` kills the
# server, so it is what actually starts the new server process and decides
# whether it loads the user's REAL (fisher-installed) ~/.tmux.conf. Without
# -f /dev/null that real config's own live tmux-lives hooks fire the instant
# the real client attaches below and race-rename this throwaway session
# using a DIFFERENT (installed, possibly older) categorizer before our own
# __tcz_main tick ever runs -- reproduced: session ended up named "sleep"
# (the pane's running command, the installed version's naming scheme) and
# every assertion below failed against a session that no longer existed
# under this name.
# ---------------------------------------------------------------------
cleanup
tmux -f /dev/null new-session -d -s 0 -c $HOME 'sleep 500'
sleep 0.3
env LC_TERMINAL=ShellFish TERM=xterm-256color script -qec "tmux attach -t 0" /dev/null >/dev/null 2>&1 &
set -l pl_n 0
while test $pl_n -lt 25; and test (tmux list-clients 2>/dev/null | count) -eq 0
    sleep 0.2
    set pl_n (math $pl_n + 1)
end
set -g tmux_lives_hostname pltest
set -l pl_tty (tmux list-clients -F '#{client_tty}')
__tcz_main tick '#445566' >/dev/null 2>&1
set -l pl_names (tmux list-sessions -F '#{session_name}')
set -l pl_key (__tcz_emit_key $pl_tty)
set -l pl_title (tmux show-option -gqv @tmux_lives_emit_"$pl_key"_title)
t "rename-mid-pass, project-less: the session was promoted off its numeric name" "gen-1" "$pl_names"
t "rename-mid-pass, project-less: the attached client's IN-PASS title carries the real dir, not a blank one left by the stale-by-old-name path memo" "[p] ~" "$pl_title"
set -e tmux_lives_hostname
cleanup

# --- host-kind detection (seeds @tmux_lives_host_kind -> which glyph) ---
set -e tmux_lives_host_kind
set -l ssh_conn_save $SSH_CONNECTION
set -l ssh_tty_save $SSH_TTY
set -gx SSH_CONNECTION '10.0.0.5 40000 10.0.0.1 22'
set -e SSH_TTY
t "host_kind remote when SSH_CONNECTION set" remote (__tcz_host_kind)
set -e SSH_CONNECTION
set -e SSH_TTY
t "host_kind local with no ssh env" local (__tcz_host_kind)
set -gx tmux_lives_host_kind remote   # explicit override wins even locally
t "host_kind override wins" remote (__tcz_host_kind)
set -e tmux_lives_host_kind
# restore SSH env for later tests
if set -q ssh_conn_save; and test -n "$ssh_conn_save"; set -gx SSH_CONNECTION $ssh_conn_save; end
if set -q ssh_tty_save; and test -n "$ssh_tty_save"; set -gx SSH_TTY $ssh_tty_save; end
set -e ssh_conn_save ssh_tty_save

# --- @tmux_lives_claude population + DEDUP (only set-option when the value CHANGED; the
#     unconditional per-tick/per-command set forced needless bar redraws → ShellFish cursor flicker) ---
# tick-call-batching task 3: __tcz_set_claude_opt's dedup read now comes from the
# batched per-pass session memo, not a live show-option call -- so the stub grew a
# `case list-sessions` row (replacing `case show-option`) carrying $CLAUDE_CUR, and
# EVERY simulated state change below needs an explicit __tcz_tmux_flush before the
# next __tcz_set_claude_opt call, or that call would read a STALE memoized value
# instead of the $CLAUDE_CUR just set (same idiom already used elsewhere in this
# file for __tcz_tmux_global/__tcz_heal_due).
set -g CLAUDE_SET ''
set -g CLAUDE_CUR ''
function tmux
    switch "$argv[1]"
        case set-option
            set -g CLAUDE_SET "$argv"   # capture the last set-option
        case list-sessions
            # session_name/attached/last_attached/path/created/auto_name/display/claude_ran/name
            # are unused by __tcz_set_claude_opt -- only the claude field (position 6,
            # not greedy-last) matters here.
            printf 'sA\t0\t0\t\t\t%s\t\t\t\t\n' $CLAUDE_CUR
        case list-panes
            printf '%s\n' $tcz_claude_panes
    end
end
set -g tcz_claude_panes (printf 'claude\t4242')
functions -c __tcz_cmdline_name __tcz_cmdline_name_bak
functions -e __tcz_cmdline_name; function __tcz_cmdline_name; echo opus; end
# changed (cur empty -> opus): sets
set -g CLAUDE_CUR ''; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt writes @tmux_lives_claude when it changed" yes (string match -q '*set-option*sA*@tmux_lives_claude*opus*' -- "$CLAUDE_SET"; and echo yes; or echo no)
# unchanged (cur already opus): SKIPS the set (no redraw)
set -g CLAUDE_CUR opus; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt skips the set when unchanged (no needless redraw)" yes (test -z "$CLAUDE_SET"; and echo yes; or echo no)
# claude went away (cur opus, now non-claude -> ''): sets (clears)
set -g tcz_claude_panes (printf 'fish\t4242')
set -g CLAUDE_CUR opus; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt clears @tmux_lives_claude when a claude went away" yes (string match -q '*@tmux_lives_claude*' -- "$CLAUDE_SET"; and not string match -q '*opus*' -- "$CLAUDE_SET"; and echo yes; or echo no)
# already empty non-claude: SKIPS
set -g CLAUDE_CUR ''; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt skips when already empty (non-claude)" yes (test -z "$CLAUDE_SET"; and echo yes; or echo no)
# --- title fallback: claude is usually started WITHOUT --name (e.g. `claude -c`), so
#     __tcz_cmdline_name returns nothing and @tmux_lives_claude stayed empty. The centre
#     identity then fell back to session_name — a SLUG (spaces become dashes) which is also
#     frozen for unstamped restored breadcrumbs, so it showed e.g. "TMUX-Setup-18" while the
#     live title said "TMUX Setup 21". The readable name is right there in the pane title,
#     and __tcz_categorize already trusts the title to name the session.
set -g tcz_claude_panes (printf 'claude\t4242\t⠂ TMUX Setup 21')
functions -e __tcz_cmdline_name; function __tcz_cmdline_name; end
set -g CLAUDE_CUR ''; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt falls back to the pane title when there is no --name" yes (string match -q '*@tmux_lives_claude*TMUX Setup 21*' -- "$CLAUDE_SET"; and echo yes; or echo no)
# tick-call-batching task 4: a title containing a literal embedded tab must survive
# the round trip through the new pane memo (__tcz_tmux_pane_fetch splits -m 2 so
# title stays the greedy-last field -> __tcz_tmux_panes re-serializes it verbatim,
# tab included, via printf -> __tcz_set_claude_opt splits -m 2 again) exactly as it
# did with the direct list-panes call this replaced -- same property this file
# already pins for @tmux_lives_name's own greedy-last field (see the "Left\tRight"
# test near the numeric-session block above), now proven for the pane TITLE path.
set -l TABtc (printf '\t')
set -l titletab (printf '⠂ Left\tRight')
set -l wantfrag (printf 'Left%sRight' $TABtc)
set -g tcz_claude_panes (printf 'claude\t4242\t%s' $titletab)
set -g CLAUDE_CUR ''; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt: a pane title containing a literal tab survives whole" "yes" \
    (string match -q "*@tmux_lives_claude*$wantfrag*" -- "$CLAUDE_SET"; and echo yes; or echo no)
# --name still WINS when present (stable flag beats a volatile title)
functions -e __tcz_cmdline_name; function __tcz_cmdline_name; echo opus; end
set -g CLAUDE_CUR ''; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt prefers --name over the pane title" yes (string match -q '*@tmux_lives_claude*opus*' -- "$CLAUDE_SET"; and echo yes; or echo no)
# an untrusted title (no leading glyph word) must NOT become the name
set -g tcz_claude_panes (printf 'claude\t4242\tbare-title')
functions -e __tcz_cmdline_name; function __tcz_cmdline_name; end
set -g CLAUDE_CUR ''; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt ignores an unparseable title" yes (test -z "$CLAUDE_SET"; and echo yes; or echo no)
# macOS: tmux reports a native-install claude pane's pane_current_command as the
# version-named binary (e.g. 2.1.270), and the real claude process is a CHILD of the
# pane pid -- measured on macwork 2026-09-16, every claude session. A literal cmd match
# skipped every such pane, so @tmux_lives_claude stayed empty on every macOS session and
# the bar lost its mark while the snapshot (which walks the pid tree) still classified
# the session as claude. The pid primitives are stubbed to that shape: pane 4242 ->
# child 4243 whose comm is claude; pane 5252 has no children.
functions -c __tcz_pid_children __tcz_pid_children_bak
functions -c __tcz_pid_comm __tcz_pid_comm_bak
functions -e __tcz_pid_children __tcz_pid_comm
function __tcz_pid_children; test "$argv[1]" = 4242; and echo 4243; end
function __tcz_pid_comm
    switch "$argv[1]"
        case 4243
            echo claude
        case '*'
            echo fish
    end
end
set -g tcz_claude_panes (printf '2.1.270\t4242\t✳ Watchface 52')
set -g CLAUDE_CUR ''; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt: a version-named cmd with a claude child is claude (macOS)" yes (string match -q '*@tmux_lives_claude*Watchface 52*' -- "$CLAUDE_SET"; and echo yes; or echo no)
# guard: a version-named cmd with NO claude child is not claude, whatever its title says
set -g tcz_claude_panes (printf '2.1.270\t5252\t✳ Watchface 52')
set -g CLAUDE_CUR ''; set -g CLAUDE_SET ''
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_set_claude_opt sA
t "set_claude_opt: a version-named cmd without a claude child stays empty" yes (test -z "$CLAUDE_SET"; and echo yes; or echo no)
functions -e __tcz_pid_children __tcz_pid_comm
functions -c __tcz_pid_children_bak __tcz_pid_children; functions -e __tcz_pid_children_bak
functions -c __tcz_pid_comm_bak __tcz_pid_comm; functions -e __tcz_pid_comm_bak
functions -e tmux; functions -e __tcz_cmdline_name; functions -c __tcz_cmdline_name_bak __tcz_cmdline_name; functions -e __tcz_cmdline_name_bak; set -e tcz_claude_panes; set -e CLAUDE_SET; set -e CLAUDE_CUR
functions -q __tcz_tmux_flush; and __tcz_tmux_flush

# ---------------------------------------------------------------------
# scratch resize verbs
# ---------------------------------------------------------------------
fresh_server
__tcz_scratch      # create a scratch so there are two panes
set -g w0 (command tmux -L $sock list-panes -F '#{pane_width}' | sort -n | head -1)
__tcz_scratch_resize L
set -g w1 (command tmux -L $sock list-panes -F '#{pane_width}' | sort -n | head -1)
t "scratch_resize changes a pane width" yes (test "$w0" != "$w1"; and echo yes; or echo no)
# resize-enter with a scratch switches the key table (assert via source: uses switch-client -T)
t "resize_enter uses tmuxlives-resize table" yes (string match -q '*switch-client*tmuxlives-resize*' -- (functions __tcz_resize_enter | string collect); and echo yes; or echo no)
t "resize_enter nudges when no scratch" yes (string match -q '*display-message*' -- (functions __tcz_resize_enter | string collect); and echo yes; or echo no)
# no-scratch: resize-enter must NOT error
fresh_server
t "resize_enter no-scratch is clean" 0 (__tcz_resize_enter ''; echo $status)
command tmux -L $sock kill-server 2>/dev/null
t "main dispatches scratch-resize" yes (string match -q '*scratch-resize*' -- (functions __tcz_main | string collect); and echo yes; or echo no)
t "main dispatches resize-enter" yes (string match -q '*resize-enter*' -- (functions __tcz_main | string collect); and echo yes; or echo no)

# ---------------------------------------------------------------------
# status-bar toggles: flip the live option + persist to the state file
# ---------------------------------------------------------------------
set -g statefile /tmp/tcz-state-$fish_pid.conf
set -gx tmux_lives_state_file $statefile
rm -f $statefile
fresh_server
command tmux -L $sock set -g status-position bottom
__tcz_status_pos_toggle
t "pos toggle flips bottom->top (live)" top (command tmux -L $sock show -gv status-position)
t "pos toggle writes the state file" yes (test -f $statefile; and echo yes; or echo no)
t "state file records position top" yes (string match -q '*status-position top*' -- (cat $statefile | string collect); and echo yes; or echo no)
__tcz_status_pos_toggle
t "pos toggle flips top->bottom (live)" bottom (command tmux -L $sock show -gv status-position)
command tmux -L $sock set -g status on
__tcz_status_vis_toggle
t "vis toggle flips on->off (live)" off (command tmux -L $sock show -gv status)
t "state file records status off" yes (string match -q '*set -g status off*' -- (cat $statefile | string collect); and echo yes; or echo no)
__tcz_status_vis_toggle
t "vis toggle flips off->on (live)" on (command tmux -L $sock show -gv status)
t "state file always writes both lines" 2 (cat $statefile | grep -c '^set -g status')
t "main dispatches status-pos-toggle" yes (string match -q '*status-pos-toggle*' -- (functions __tcz_main | string collect); and echo yes; or echo no)
t "main dispatches status-vis-toggle" yes (string match -q '*status-vis-toggle*' -- (functions __tcz_main | string collect); and echo yes; or echo no)
command tmux -L $sock kill-server 2>/dev/null
set -e tmux_lives_state_file
rm -f $statefile

# ---------------------------------------------------------------------
# __tcz_heal_due — the color-only backstop timer
# ---------------------------------------------------------------------
set -g HEAL_at ''; set -g HEAL_interval 120
function tmux
    switch "$argv[1]"
        case show
            # __tcz_heal_due now reads BOTH keys off one memoized bulk `show -g`
            # (argv = (show -g), no per-key argv[3] to switch on) -- emit the
            # bulk-line shape the real `tmux show -g` uses, one option per line,
            # value bare (no quoting needed: these are always plain integers).
            # An unset heal_at must be ABSENT from the bulk dump, matching real
            # tmux's own "unset custom option never appears" behaviour.
            echo "@tmux_lives_heal_interval $HEAL_interval"
            test -n "$HEAL_at"; and echo "@tmux_lives_heal_at $HEAL_at"
        case set
            string match -q '*heal_at' -- "$argv[3]"; and set -g HEAL_at "$argv[-1]"
        case '*'
    end
end
# Each __tcz_heal_due call below is a direct call (not through __tcz_main, so
# no automatic flush-on-entry) and this block deliberately exercises a
# SEQUENCE of states -- unset, just-scheduled, before-schedule, at-schedule,
# disabled -- so the memoized bulk read must be flushed before EVERY call, or
# a later call in the sequence would silently see an earlier call's snapshot
# (the exact read-after-write staleness hazard __tcz_tmux_load introduces).
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "heal due when unset (schedules)" 0 (__tcz_heal_due 1000; echo $status)
t "heal_at advanced to now+interval" 1120 "$HEAL_at"
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "heal not due before the interval" 1 (__tcz_heal_due 1100; echo $status)
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "heal due at/after the schedule" 0 (__tcz_heal_due 1120; echo $status)
set -g HEAL_interval 0
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
t "heal disabled when interval 0" 1 (__tcz_heal_due 999999; echo $status)
functions -e tmux; set -e HEAL_at; set -e HEAL_interval

# ---------------------------------------------------------------------
# tl theme palette (__tcz_theme). The v2 cap-picker cluster that consumed it —
# families/swatch-line/dma/inert/restore/sep + __tcz_cap_picker itself — was
# deleted in Task 6; __tcz_theme stays as the palette accessor for the v3
# theme picker (Task 8).
# ---------------------------------------------------------------------
t "theme brand is truecolor ff8a1f" 1 (test (__tcz_theme brand) = (printf '\e[38;2;255;138;31m'); and echo 1; or echo 0)
t "theme key is f5cf8a"    1 (test (__tcz_theme key)    = (printf '\e[38;2;245;207;138m'); and echo 1; or echo 0)
t "theme value is 6fc7b8"  1 (test (__tcz_theme value)  = (printf '\e[38;2;111;199;184m'); and echo 1; or echo 0)
t "theme selbg is 191913 bg" 1 (test (__tcz_theme sel-bg) = (printf '\e[48;2;25;25;19m'); and echo 1; or echo 0)
t "theme reset" 1 (test (__tcz_theme reset) = (printf '\e[0m'); and echo 1; or echo 0)
# `mark` is a neutral grey, distinct from both `key` (tan) and `muted` (warm
# tan-grey) — it read as a rule rather than part of the warm colour story when
# the (now-deleted) v2 swatch-line underlined an active column with it; kept
# distinct for whatever the v3 theme picker (Task 8) marks with it next.
t "theme mark is neutral grey 8a8a8a" 1 (test (__tcz_theme mark) = (printf '\e[38;2;138;138;138m'); and echo 1; or echo 0)
t "theme mark differs from key"   1 (test (__tcz_theme mark) != (__tcz_theme key); and echo 1; or echo 0)
t "theme mark differs from muted" 1 (test (__tcz_theme mark) != (__tcz_theme muted); and echo 1; or echo 0)

# --- shared key-legend builder + darker sel-bg ---
set -l lg (__tcz_legend_row 12 '↑↓' move '⏎' switch x kill esc close)
set -l lgp (__tcz_strip_sgr "$lg")
t "legend row visible width = 1 + 4*pitch" 49 (string length --visible -- "$lgp")
t "legend row carries all labels" 1 (string match -q '*move*switch*kill*close*' -- "$lgp"; and echo 1; or echo 0)
t "legend key colored" 1 (string match -q '*38;2;245;207;138*' -- "$lg"; and echo 1; or echo 0)
t "sel-bg darkened" 1 (test (__tcz_theme sel-bg) = (printf '\e[48;2;25;25;19m'); and echo 1; or echo 0)

# --- theme-picker pure builders ----------------------------------------------
set -g THX "#0e190d #4c5620 #6e6e22 #8b8130 #998a3e #b59e59 #ffdeba"
t "thp_fg hex -> SGR" yes (string match -q '*38;2;14;25;13*' -- (__tcz_thp_fg "#0e190d"); and echo yes; or echo no)
t "thp_fg non-hex -> empty" 0 (count (__tcz_thp_fg colour238))
t "thp_row lead is 18 visible cols + name" (math 18 + 4) (string length --visible -- (__tcz_strip_sgr (__tcz_thp_row "$THX" warm 0)))
t "thp_row selected keeps the width" (math 18 + 4) (string length --visible -- (__tcz_strip_sgr (__tcz_thp_row "$THX" warm 1)))
t "thp_row selected carries the ▌ marker" yes (string match -q '*▌*' -- (__tcz_thp_row "$THX" warm 1); and echo yes; or echo no)
# __tcz_thp_off_row is retired (picker-second-list Task 3) — its fixed
# natural-width contract has no equivalent under __tcz_thp_staterow's
# always-exactly-w model; that invariant is covered by the staterow block
# further down instead of being pinned here.
t "thp_preview is exactly 50 cols" 50 (string length --visible -- (__tcz_strip_sgr (__tcz_thp_preview "$THX" "#111111" rocket Monitoring 50)))
t "thp_preview holds width on long names" 50 (string length --visible -- (__tcz_strip_sgr (__tcz_thp_preview "$THX" "#111111" a-very-long-host An-Extremely-Long-Session-Name 50)))
# a malformed role hex must degrade to uncolored text, never collapse a segment
t "thp_preview holds width on a malformed hex" 50 (string length --visible -- (__tcz_strip_sgr (__tcz_thp_preview "#0e190d wat #6e6e22 #8b8130 #998a3e #b59e59 #ffdeba" "#111111" rocket Monitoring 50)))
t "thp_preview holds width when cap hex is bad" 50 (string length --visible -- (__tcz_strip_sgr (__tcz_thp_preview "#0e190d #4c5620 #6e6e22 #8b8130 #998a3e colour238 #ffdeba" "#111111" rocket Monitoring 50)))
t "readkey knows s/e/b" yes (string match -q '*case 73*' -- (functions __tcz_popup_readkey | string collect); and string match -q '*case 65*' -- (functions __tcz_popup_readkey | string collect); and string match -q '*case 62*' -- (functions __tcz_popup_readkey | string collect); and echo yes; or echo no)
t "readkey knows d" yes (string match -q '*case 64*' -- (functions __tcz_popup_readkey | string collect); and echo yes; or echo no)
t "readkey a" a (echo -n a | __tcz_popup_readkey)
t "readkey o" o (echo -n o | __tcz_popup_readkey)
t "readkey r" r (echo -n r | __tcz_popup_readkey)

# --- shift-reverse readkey tokens (Task 4) ---
t "readkey V" V (echo -n V | __tcz_popup_readkey)
t "readkey S" S (echo -n S | __tcz_popup_readkey)
t "readkey E" E (echo -n E | __tcz_popup_readkey)
t "readkey D" D (echo -n D | __tcz_popup_readkey)
t "readkey O" O (echo -n O | __tcz_popup_readkey)

# --- Theme v4 picker rewrite (Phase 2), Task 3: readkey must deliver p/P/m/M.
# Without an explicit case, readkey's catch-all returns "other" for any byte —
# so the theme-picker's new p/P/m/M dispatch arms would be unreachable dead
# code without these mappings. ---
t "readkey p" p (echo -n p | __tcz_popup_readkey)
t "readkey P" P (echo -n P | __tcz_popup_readkey)
t "readkey m" m (echo -n m | __tcz_popup_readkey)
t "readkey M" M (echo -n M | __tcz_popup_readkey)

# --- v3.1 picker builders (Task 5) ---
set -l zs (__tcz_thp_zsep 50 'adjustments · apply to all schemes' "" "")
set -l zsp (__tcz_strip_sgr "$zs")
t "zsep total width w+2" 52 (string length --visible -- (string trim -- "$zsp"))
t "zsep carries the label" 1 (string match -q '*adjustments · apply to all schemes*' -- "$zsp"; and echo 1; or echo 0)
set -l boldon (printf '\e[1m')
t "zsep label is bold" 1 (string match -q "*$boldon*" -- "$zs"; and echo 1; or echo 0)
set -l zse (__tcz_thp_zsep 50 '' "" "")
t "zsep empty label = plain sep" (__tcz_thp_sep 50 "" "") "$zse"
# --- change-flash (Task 3): flash role + timeout readkey ---
t "theme flash role" (printf '\e[38;2;95;168;232m') (__tcz_theme flash)
t "readkey timeout mode" timeout (printf '' | __tcz_popup_readkey timeout)
t "readkey EOF still cancels by default" cancel (printf '' | __tcz_popup_readkey)

# --- anchor-wave builders (Task 1); picker-second-list Task 5: the ❯ chevron
# is retired — the current entry is marked by rendering its NAME in brand
# bold instead (the same language as the second list's `current` label).
set -l CURM (printf '\e[38;5;179m')
set -l BRANDB (__tcz_theme brand)(printf '\e[1m')
set -l rowc (__tcz_thp_row '#111111 #222222 #333333 #444444 #555555 #666666 #777777' wide 0 1)
t "row current flag renders the name in brand bold" 1 (string match -q "*$BRANDB"wide"*" -- "$rowc"; and echo 1; or echo 0)
t "row current no longer wears the switcher yellow" 0 (string match -q "*$CURM*" -- "$rowc"; and echo 1; or echo 0)
set -l rown (__tcz_thp_row '#111111 #222222 #333333 #444444 #555555 #666666 #777777' wide 0)
t "row without current has no chevron" 0 (string match -q '*❯*' -- "$rown"; and echo 1; or echo 0)
t "row current is the same width as without (no glyph added)" 0 (math (string length --visible -- (__tcz_strip_sgr "$rowc")) - (string length --visible -- (__tcz_strip_sgr "$rown")))
set -l rowcs (__tcz_thp_row '#111111 #222222 #333333 #444444 #555555 #666666 #777777' wide 1 1)
t "row current+selected: selection styling wins over brand bold" 0 (string match -q "*$BRANDB*" -- "$rowcs"; and echo 1; or echo 0)
# picker-second-list Task 3: __tcz_thp_off_row is retired. Its old combined
# "❯ <name> · current" chevron text is replaced by __tcz_thp_staterow's
# separate name/label columns — the chevron is gone by design, not just moved.
set -l offc (__tcz_thp_staterow 50 (__tcz_thp_band '#5c6b52') 'off · current' myrole 0 1)
t "staterow replaces off-row's chevron text with a name/label split" 1 (string match -q '*off · current*myrole*' -- (__tcz_strip_sgr "$offc"); and echo 1; or echo 0)
t "staterow off-style row never renders a chevron" 0 (string match -q '*❯*' -- (__tcz_strip_sgr "$offc"); and echo 1; or echo 0)
t "readkey z" z (echo -n z | __tcz_popup_readkey)
# picker current-zone refinement, Task 2: c jumps to/from the current zone.
t "readkey c" c (echo -n c | __tcz_popup_readkey)

# tab STRIP: a full-width fake ShellFish tab bar (active bold title + faint ⋯
# tabs behind │ separators) — replaces the old single title chip (user: the
# preview should show the TAB BAR the tabs role paints, 2026-07-19)
set -l ts (__tcz_thp_tabstrip '#626f55' '#111111' 'rocket: tmux-lives (C)' 50)
t "tabstrip is exactly w cols" 50 (string length --visible -- (__tcz_strip_sgr "$ts"))
t "tabstrip carries the active title" 1 (string match -q '*rocket: tmux-lives (C)*' -- (__tcz_strip_sgr "$ts"); and echo 1; or echo 0)
t "tabstrip shows inactive tabs" 1 (string match -q '*│*⋯*│*⋯*' -- (__tcz_strip_sgr "$ts"); and echo 1; or echo 0)
set -l _tsb (printf '\e[1m')
t "tabstrip active tab is bold" 1 (string match -q "*$_tsb*" -- "$ts"; and echo 1; or echo 0)
t "tabstrip empty without tabs color" '' (__tcz_thp_tabstrip '' '#111111' 'x' 50 | string collect)
t "tabstrip empty without title" '' (__tcz_thp_tabstrip '#626f55' '#111111' '' 50 | string collect)
# shellfish probe honors the fake-environ seam (following __tcz_client_is_shellfish pattern)
# Stub tmux to return a fake client PID for list-clients
function tmux
    if contains -- list-clients $argv
        echo 9999
        return 0
    end
    command tmux $argv
end
set -g tmux_lives_fake_environ 'LC_TERMINAL=ShellFish'
t "shellfish probe true via seam" 0 (__tcz_thp_shellfish; echo $status)
set -g tmux_lives_fake_environ 'LC_TERMINAL=xterm'
t "shellfish probe false via seam" 1 (__tcz_thp_shellfish; echo $status)
set -e tmux_lives_fake_environ
functions -e tmux

# ---------------------------------------------------------------------
# __tcz_thp_cells / __tcz_thp_band — swatches with a top gap
# ---------------------------------------------------------------------
# A terminal cannot shave pixels, but ▇ (U+2587, lower seven-eighths) drawn in the
# role colour leaves one eighth of the cell clear at the TOP, so stacked strips
# stop reading as one solid block. Foreground glyph, NOT a background fill.
t "cells fn exists" 1 (functions -q __tcz_thp_cells; and echo 1; or echo 0)
t "band fn exists"  1 (functions -q __tcz_thp_band; and echo 1; or echo 0)
set -g CELLS (__tcz_thp_cells '#112233 #223344 #334455 #445566 #556677 #667788 #778899')
# picker-legibility-autoapply Task 6: cells widened 15 -> 16 (active earns a
# fourth trim cell, now that window-status-current-format reads it).
t "cells is 16 visible cols" 16 (string length --visible -- "$CELLS")
# Inked cells move 14 -> 15 (5+4+2+1+1+1+1) now that active is drawn too —
# the 16th column is the tier gap. This count now DOES discriminate the
# active-cell addition, on top of its original job as a non-regression
# guard that the seven-eighths glyph is still what draws a cell.
t "cells still uses the seven-eighths block" 15 (count (string match -ra '▇' -- "$CELLS"))
t "cells sets FOREGROUND, not background" 0 (count (string match -ra '48;2;' -- "$CELLS"))
t "cells carries each role colour" 1 (string match -q '*38;2;17;34;51*' -- "$CELLS"; and echo 1; or echo 0)
# a non-hex cell degrades to a blank gap, keeping the strip aligned
t "cells degrades non-hex to blanks" 16 (string length --visible -- (__tcz_thp_cells '#112233 nope #334455 #445566 #556677 #667788 #778899'))
set -g BAND (__tcz_thp_band '#5f772b')
t "band is 16 visible cols" 16 (string length --visible -- "$BAND")
# band has no tier gap (it is one colour end to end), so unlike the cells
# glyph-count guard above, this DOES move with the width: 15 -> 16.
t "band uses the same glyph, now 16 wide" 16 (count (string match -ra '▇' -- "$BAND"))
t "band blank fallback is 16 visible cols" 16 (string length --visible -- (__tcz_thp_band nope))

# --- ordering and widths, asserted on the RENDERED strip -----------------------
# Each role gets a distinguishable colour so a run length is unambiguous.
# Order is by on-screen area: tabs bar cap · gap · windows sep text · active.
set -g W1 (__tcz_thp_cells '#010101 #020202 #030303 #040404 #050505 #060606 #070707')
set -g W1V (__tcz_strip_sgr "$W1")
t "strip: tabs leads with 5 cells" 1 (string match -qr '^(\e\[[0-9;]*m)*[^\e]*▇{5}' -- "$W1"; and echo 1; or echo 0)
# fg colour order proves WHICH role sits where, independent of run length.
set -g W1SEQ (string join ' ' (string match -ra '38;2;[0-9]+;[0-9]+;[0-9]+' -- "$W1"))
t "strip: role order is tabs bar cap windows sep text active" \
  "38;2;3;3;3 38;2;1;1;1 38;2;6;6;6 38;2;5;5;5 38;2;2;2;2 38;2;7;7;7 38;2;4;4;4" "$W1SEQ"
t "strip: active (#040404) now appears, as the trailing trim cell" 1 (string match -ra '38;2;4;4;4' -- "$W1" | count)
# The tier gap is 1 column wide per the mapping table (5+4+2+1+1+1+1+1=16), so
# exactly one blank CHARACTER appears, never two adjacent — a single-space
# pattern is the only one this can ever match. (Caught pre-implementation:
# the brief's own draft used a two-space pattern, which cannot match a
# 1-column gap and would fail both before AND after the fix.)
t "strip: exactly one blank tier column" 1 (string match -ra ' ' -- "$W1V" | count)
# and the scheme row still shows ink cells inside it (unaffected by the reorder)
t "row strip still shows ink cells inside the row" 1 (string match -q '*▇▇*' -- (__tcz_thp_row '#112233 #223344 #334455 #445566 #556677 #667788 #778899' demo 0 0); and echo 1; or echo 0)

# ---------------------------------------------------------------------
# __tcz_thp_staterow — the second list's row: name left, role label RIGHT
# ---------------------------------------------------------------------
t "staterow fn exists" 1 (functions -q __tcz_thp_staterow; and echo 1; or echo 0)
set -g SR (__tcz_thp_staterow 50 (__tcz_thp_band '#5f772b') 'mono soft' current 0 1)
t "staterow is exactly w visible cols" 50 (string length --visible -- "$SR")
t "staterow shows the name" 1 (string match -q '*mono soft*' -- "$SR"; and echo 1; or echo 0)
t "staterow shows the label" 1 (string match -q '*current*' -- "$SR"; and echo 1; or echo 0)
# the label ends one column short of the border: exactly one trailing space
t "staterow label ends one col short" 1 (string match -qr 'current(\e\[[0-9;]*m)* $' -- "$SR"; and echo 1; or echo 0)
# live -> the label is bold in brand; not live -> muted
t "staterow live label wears brand" 1 (string match -q '*'(__tcz_theme brand)'current*' -- "$SR"; and echo 1; or echo 0)
set -g SRD (__tcz_thp_staterow 50 (__tcz_thp_band '#5f772b') 'mono soft' current 0 0)
t "staterow not-live label wears muted" 1 (string match -q '*'(__tcz_theme muted)'current*' -- "$SRD"; and echo 1; or echo 0)
t "staterow not-live is still w cols" 50 (string length --visible -- "$SRD")
# selection puts the ▌ marker in brand and brightens the name
set -g SRS (__tcz_thp_staterow 50 (__tcz_thp_band '#5f772b') 'legacy look' off 1 0)
t "staterow selected shows the marker" 1 (string match -q '*▌*' -- "$SRS"; and echo 1; or echo 0)
t "staterow selected is still w cols" 50 (string length --visible -- "$SRS")
# width holds for a long name and a short label, and vice versa
t "staterow long name still w cols" 50 (string length --visible -- (__tcz_thp_staterow 50 (__tcz_thp_band '#5f772b') 'a-very-long-scheme-name-here' off 0 0))
# review finding 7: the pad-floor-of-1 above meant nlen+llen > w-18 used to
# push the printed row PAST w (__tcz_thp_ln, the caller's frame wrapper,
# pads to w but never truncates) — which wraps in the fixed-height popup and
# silently adds a physical row, exactly what the 26-row frame proof exists to
# prevent and, being an element count rather than a display-column
# measurement, cannot see. Unreachable with today's catalog (longest name is
# 11 cols) but an absurdly long name must still measure exactly w.
t "staterow absurdly long name still measures exactly w" 50 (string length --visible -- (__tcz_thp_staterow 50 (__tcz_thp_band '#5f772b') (string repeat -n 40 x) current 0 0))
# it accepts a full 7-role strip too — the current row shows its real palette
t "staterow accepts a 7-role strip" 50 (string length --visible -- (__tcz_thp_staterow 50 (__tcz_thp_cells '#112233 #223344 #334455 #445566 #556677 #667788 #778899') 'mono soft' current 0 1))
# and the retired builder is gone (catfile isn't defined until further down
# the suite, so pin it locally here rather than forward-reference it)
set -l catfile $plugindir/functions/tmux-categorize.fish
t "off_row builder is gone" 0 (grep -c '__tcz_thp_off_row' $catfile)

# --- Task 2: marker glyph and band extent ---------------------------------------
# ▌ (U+258C, LEFT half block) replaces ▐ (U+2590, RIGHT half). Same width and
# height; the ink moves to the left of the cell, which buys half a column of
# clearance from the first swatch without spending a column on it.
set -g R2 (__tcz_thp_row '#112233 #223344 #334455 #445566 #556677 #667788 #778899' demo 1 0)
t "row: selected marker is the left half block" 1 (string match -q '*▌*' -- "$R2"; and echo 1; or echo 0)
t "row: the right half block is gone" 0 (string match -ra '▐' -- "$R2" | count)
set -g S2 (__tcz_thp_staterow 50 (__tcz_thp_band '#112233') current live 1 1)
t "staterow: selected marker is the left half block" 1 (string match -q '*▌*' -- "$S2"; and echo 1; or echo 0)
t "staterow: the right half block is gone" 0 (string match -ra '▐' -- "$S2" | count)
# Unselected rows must carry no marker ink at all, only its column.
set -g R2U (__tcz_thp_row '#112233 #223344 #334455 #445566 #556677 #667788 #778899' demo 0 0)
t "row: unselected row has no marker glyph" 0 (string match -ra '▌|▐' -- "$R2U" | count)
# __tcz_thp_slider carries the identical marker line — all three sit in column 1
# of the same frame (scheme row, state row, slider row), so a mismatched glyph
# in any one of them would read as a bug even though the slider's own layout
# doesn't need the extra clearance.
t "thp_slider selected marker is the left half block" 1 (string match -q '*▌*' -- (__tcz_thp_slider R 10 1); and echo 1; or echo 0)
t "thp_slider: the right half block is gone" 0 (string match -ra '▐' -- (__tcz_thp_slider R 10 1) | count)

# --- Task 1: the scheme-row cache -----------------------------------------
# The discriminator is a CALL COUNT, not a grep. A "fix" that caches but still
# rebuilds every row passes any string-shaped assertion and fails this one.
set -g __t1_calls 0
functions --copy __tcz_thp_row_uncached __t1_real
function __tcz_thp_row_uncached
    set -g __t1_calls (math $__t1_calls + 1)
    __t1_real $argv
end

set -g __t1_pal '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
__tcz_thp_cacheclear

# transparency: cached output must equal uncached, on miss AND on hit
set -g __t1_a (__t1_real "$__t1_pal" 'mono soft' 0 0 | string escape)
set -g __t1_b (__tcz_thp_row "$__t1_pal" 'mono soft' 0 0 7 | string escape)
set -g __t1_c (__tcz_thp_row "$__t1_pal" 'mono soft' 0 0 7 | string escape)
t "rowcache: cached output matches uncached (miss)" "$__t1_a" "$__t1_b"
t "rowcache: cached output matches uncached (hit)"  "$__t1_a" "$__t1_c"

# the hit did no work
set -g __t1_calls 0
__tcz_thp_row "$__t1_pal" 'mono soft' 0 0 7 >/dev/null
t "rowcache: a cache hit calls the builder zero times" 0 $__t1_calls

# a cursor move dirties exactly TWO rows out of 35
__tcz_thp_cacheclear
for i in (seq 35)
    __tcz_thp_row "$__t1_pal" "scheme$i" (test $i -eq 5; and echo 1; or echo 0) 0 $i >/dev/null
end
set -g __t1_calls 0
for i in (seq 35)
    __tcz_thp_row "$__t1_pal" "scheme$i" (test $i -eq 6; and echo 1; or echo 0) 0 $i >/dev/null
end
t "rowcache: moving the cursor one row rebuilds exactly 2 rows" 2 $__t1_calls

# no key -> no caching, byte-identical to the original builder
set -g __t1_calls 0
__tcz_thp_row "$__t1_pal" 'mono soft' 0 0 >/dev/null
__tcz_thp_row "$__t1_pal" 'mono soft' 0 0 >/dev/null
t "rowcache: omitting the key bypasses the cache entirely" 2 $__t1_calls

# invalidation: clearing forces a rebuild
__tcz_thp_cacheclear
set -g __t1_calls 0
__tcz_thp_row "$__t1_pal" 'mono soft' 0 0 7 >/dev/null
t "rowcache: cacheclear forces a rebuild" 1 $__t1_calls

functions --erase __tcz_thp_row_uncached
functions --copy __t1_real __tcz_thp_row_uncached

# --- Task 2: the static-row cache ------------------------------------------
# Once scheme rows are cached (Task 1), the FRAME-CONSTANT rows dominate a
# redraw: the preview bar, the tab chip, the seed zone, the legend, the two
# second-list rows, and the legacy band feeding two of those. Same
# discriminator as Task 1 throughout: a call COUNT, not a grep.
set -g __t2_pal '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'

# -- preview: hexes capfg host name w [cachekey] --
set -g __t2_calls 0
functions --copy __tcz_thp_preview_uncached __t2_prev_real
function __tcz_thp_preview_uncached
    set -g __t2_calls (math $__t2_calls + 1)
    __t2_prev_real $argv
end
__tcz_thp_cacheclear
set -g __t2_a (__t2_prev_real "$__t2_pal" '#f5f5f5' somehost Monitoring 50 | string escape)
set -g __t2_b (__tcz_thp_preview "$__t2_pal" '#f5f5f5' somehost Monitoring 50 k1 | string escape)
t "staticcache: preview cached output matches uncached" "$__t2_a" "$__t2_b"
set -g __t2_calls 0
__tcz_thp_preview "$__t2_pal" '#f5f5f5' somehost Monitoring 50 k1 >/dev/null
t "staticcache: preview hit calls the builder zero times" 0 $__t2_calls
set -g __t2_calls 0
__tcz_thp_preview "$__t2_pal" '#f5f5f5' somehost Monitoring 50 >/dev/null
__tcz_thp_preview "$__t2_pal" '#f5f5f5' somehost Monitoring 50 >/dev/null
t "staticcache: preview omitting the key bypasses the cache" 2 $__t2_calls
functions --erase __tcz_thp_preview_uncached
functions --copy __t2_prev_real __tcz_thp_preview_uncached

# -- tabstrip: tabshex tabsfg title w [cachekey] --
# tabstrip's uncached builder returns STATUS 1 (not 0) on its early-return
# paths (non-hex tabshex, empty title) — the common non-ShellFish case. Proved
# live before this shipped: `test -z "$cachekey"; and BUILDER; and return`
# (Task 1's exact `and`-chain shape) silently falls through to the cache-WRITE
# branch whenever BUILDER returns nonzero, even with cachekey empty — which
# would have broken "no key -> always uncached" on every non-ShellFish redraw.
# The two blocks below cover the normal path and that early-return path
# separately.
set -g __t2_calls 0
functions --copy __tcz_thp_tabstrip_uncached __t2_tab_real
function __tcz_thp_tabstrip_uncached
    set -g __t2_calls (math $__t2_calls + 1)
    __t2_tab_real $argv
end
__tcz_thp_cacheclear
set -g __t2_a (__t2_tab_real '#98b3a0' '#f5f5f5' my-session 50 | string escape)
set -g __t2_b (__tcz_thp_tabstrip '#98b3a0' '#f5f5f5' my-session 50 k1 | string escape)
t "staticcache: tabstrip cached output matches uncached" "$__t2_a" "$__t2_b"
set -g __t2_calls 0
__tcz_thp_tabstrip '#98b3a0' '#f5f5f5' my-session 50 k1 >/dev/null
t "staticcache: tabstrip hit calls the builder zero times" 0 $__t2_calls
set -g __t2_calls 0
__tcz_thp_tabstrip '#98b3a0' '#f5f5f5' my-session 50 >/dev/null
__tcz_thp_tabstrip '#98b3a0' '#f5f5f5' my-session 50 >/dev/null
t "staticcache: tabstrip omitting the key bypasses the cache" 2 $__t2_calls
# the early-return (status 1) path, unkeyed: must still call through every time
set -g __t2_calls 0
__tcz_thp_tabstrip notahex '#f5f5f5' my-session 50 >/dev/null
__tcz_thp_tabstrip notahex '#f5f5f5' my-session 50 >/dev/null
t "staticcache: tabstrip early-return path still bypasses cache unkeyed" 2 $__t2_calls
functions --erase __tcz_thp_tabstrip_uncached
functions --copy __t2_tab_real __tcz_thp_tabstrip_uncached

# -- seedzone: w hex hue L C editing chan r g b [cachekey] --
set -g __t2_calls 0
functions --copy __tcz_thp_seedzone_uncached __t2_sz_real
function __tcz_thp_seedzone_uncached
    set -g __t2_calls (math $__t2_calls + 1)
    __t2_sz_real $argv
end
__tcz_thp_cacheclear
set -g __t2_a (__t2_sz_real 50 '#5f772b' 96 0.42 0.054 0 1 95 119 43 | string escape)
set -g __t2_b (__tcz_thp_seedzone 50 '#5f772b' 96 0.42 0.054 0 1 95 119 43 k1 | string escape)
t "staticcache: seedzone cached output matches uncached" "$__t2_a" "$__t2_b"
set -g __t2_calls 0
__tcz_thp_seedzone 50 '#5f772b' 96 0.42 0.054 0 1 95 119 43 k1 >/dev/null
t "staticcache: seedzone hit calls the builder zero times" 0 $__t2_calls
set -g __t2_calls 0
__tcz_thp_seedzone 50 '#5f772b' 96 0.42 0.054 0 1 95 119 43 >/dev/null
__tcz_thp_seedzone 50 '#5f772b' 96 0.42 0.054 0 1 95 119 43 >/dev/null
t "staticcache: seedzone omitting the key bypasses the cache" 2 $__t2_calls
functions --erase __tcz_thp_seedzone_uncached
functions --copy __t2_sz_real __tcz_thp_seedzone_uncached

# -- staterow: w cells name label selected live [cachekey] --
set -g __t2_calls 0
functions --copy __tcz_thp_staterow_uncached __t2_sr_real
function __tcz_thp_staterow_uncached
    set -g __t2_calls (math $__t2_calls + 1)
    __t2_sr_real $argv
end
__tcz_thp_cacheclear
set -g __t2_cells (__tcz_thp_cells "$__t2_pal")
set -g __t2_a (__t2_sr_real 50 "$__t2_cells" 'mono soft' current 1 1 | string escape)
set -g __t2_b (__tcz_thp_staterow 50 "$__t2_cells" 'mono soft' current 1 1 cur_1_1 | string escape)
t "staticcache: staterow cached output matches uncached" "$__t2_a" "$__t2_b"
set -g __t2_calls 0
__tcz_thp_staterow 50 "$__t2_cells" 'mono soft' current 1 1 cur_1_1 >/dev/null
t "staticcache: staterow hit calls the builder zero times" 0 $__t2_calls
set -g __t2_calls 0
__tcz_thp_staterow 50 "$__t2_cells" 'mono soft' current 1 1 >/dev/null
__tcz_thp_staterow 50 "$__t2_cells" 'mono soft' current 1 1 >/dev/null
t "staticcache: staterow omitting the key bypasses the cache" 2 $__t2_calls
functions --erase __tcz_thp_staterow_uncached
functions --copy __t2_sr_real __tcz_thp_staterow_uncached
# collision proof: both production call sites (currow/offrow) can carry
# selected=0 live=0 AT ONCE (browsing the scheme list, no preview active)
# despite different cells/name/label — a bare "<selected>_<live>" cachekey
# (the brief's literal formula) would let one serve the other's cached
# content. The call sites prefix a row-identity token ("cur_"/"off_")
# instead; this proves that actually separates them.
__tcz_thp_cacheclear
set -g __t2_cur (__tcz_thp_staterow 50 "$__t2_cells" 'mono soft' current 0 0 cur_0_0 | string escape)
set -g __t2_off (__tcz_thp_staterow 50 (__tcz_thp_band '#444444') 'legacy look' off 0 0 off_0 | string escape)
t "staticcache: staterow cur/off share no slot despite equal selected_live" no (test "$__t2_cur" = "$__t2_off"; and echo yes; or echo no)

# -- band: hex [cachekey] --
set -g __t2_calls 0
functions --copy __tcz_thp_band_uncached __t2_band_real
function __tcz_thp_band_uncached
    set -g __t2_calls (math $__t2_calls + 1)
    __t2_band_real $argv
end
__tcz_thp_cacheclear
set -g __t2_a (__t2_band_real '#444444' | string escape)
set -g __t2_b (__tcz_thp_band '#444444' band | string escape)
t "staticcache: band cached output matches uncached" "$__t2_a" "$__t2_b"
set -g __t2_calls 0
__tcz_thp_band '#444444' band >/dev/null
t "staticcache: band hit calls the builder zero times" 0 $__t2_calls
set -g __t2_calls 0
__tcz_thp_band '#444444' >/dev/null
__tcz_thp_band '#444444' >/dev/null
t "staticcache: band omitting the key bypasses the cache" 2 $__t2_calls
functions --erase __tcz_thp_band_uncached
functions --copy __t2_band_real __tcz_thp_band_uncached

# -- leg: cols <key desc>... [--cachekey=X] --
# leg's uncached builder ALSO returns nonzero (status 1) whenever the pair
# count divides evenly into <cols> with no trailing partial row — proved
# live for the exact browsing-legend shape below (9 pairs / cols 3). Same
# and-chain hazard as tabstrip, plus a second hazard the brief's own key
# formula ran into: an odd/even PARITY test cannot tell "1 pair + a trailing
# key" apart from a genuinely malformed odd pair count with no key intended,
# and a pre-existing test ("leg guards odd pair count") already covers that
# malformed case — an unambiguous "--cachekey=X" sentinel is used instead.
set -g __t2_calls 0
functions --copy __tcz_thp_leg_uncached __t2_leg_real
function __tcz_thp_leg_uncached
    set -g __t2_calls (math $__t2_calls + 1)
    __t2_leg_real $argv
end
__tcz_thp_cacheclear
set -g __t2_a (__t2_leg_real 3 '↑↓' move '⇞⇟' page b seed m more z shake '⇥' current/off a apply '⏎' save esc close | string escape)
set -g __t2_b (__tcz_thp_leg 3 '↑↓' move '⇞⇟' page b seed m more z shake '⇥' current/off a apply '⏎' save esc close --cachekey=0 | string escape)
t "staticcache: leg cached output matches uncached" "$__t2_a" "$__t2_b"
set -g __t2_calls 0
__tcz_thp_leg 3 '↑↓' move '⇞⇟' page b seed m more z shake '⇥' current/off a apply '⏎' save esc close --cachekey=0 >/dev/null
t "staticcache: leg hit calls the builder zero times" 0 $__t2_calls
set -g __t2_calls 0
__tcz_thp_leg 3 '↑↓' move '⇞⇟' page b seed m more z shake '⇥' current/off a apply '⏎' save esc close >/dev/null
__tcz_thp_leg 3 '↑↓' move '⇞⇟' page b seed m more z shake '⇥' current/off a apply '⏎' save esc close >/dev/null
t "staticcache: leg omitting the key bypasses the cache" 2 $__t2_calls
# the pre-existing malformed-input guard must still work: an odd pair count
# with no --cachekey= sentinel is NOT mistaken for a keyed call.
t "staticcache: leg still guards a genuinely odd pair count" 0 (count (__tcz_thp_leg 3 a b c))
functions --erase __tcz_thp_leg_uncached
functions --copy __t2_leg_real __tcz_thp_leg_uncached

# -- cacheclear reaches every new __tcz_sc_ cache, not just some of them --
__tcz_thp_cacheclear
__tcz_thp_preview "$__t2_pal" '#f5f5f5' somehost Monitoring 50 k1 >/dev/null
__tcz_thp_tabstrip '#98b3a0' '#f5f5f5' my-session 50 k1 >/dev/null
__tcz_thp_seedzone 50 '#5f772b' 96 0.42 0.054 0 1 95 119 43 k1 >/dev/null
__tcz_thp_staterow 50 "$__t2_cells" 'mono soft' current 1 1 cur_1_1 >/dev/null
__tcz_thp_band '#444444' band >/dev/null
__tcz_thp_leg 3 '↑↓' move '⇞⇟' page b seed m more z shake '⇥' current/off a apply '⏎' save esc close --cachekey=0 >/dev/null
t "staticcache: all six builders populate __tcz_sc_ entries" 6 (count (set --names | string match -er '^__tcz_sc_'))
__tcz_thp_cacheclear
t "staticcache: cacheclear erases every __tcz_sc_ entry" 0 (count (set --names | string match -er '^__tcz_sc_'))

# --- Task 3: the swatch-strip cache -----------------------------------------
# __tcz_thp_cells costs 5.4ms and is 96% of an uncached scheme row (5.6ms).
# After Task 1 it only runs for the two ROWS a cursor move leaves row-cache
# dirty (their <selected> changed, not their <hexes>) -- this task memoizes
# it too so those two rows stop paying the swatch-strip cost on every move.
# Same discriminator as Tasks 1/2: a call COUNT, not a grep.
set -g __t3_calls 0
functions --copy __tcz_thp_cells_uncached __t3_real
function __tcz_thp_cells_uncached
    set -g __t3_calls (math $__t3_calls + 1)
    __t3_real $argv
end
__tcz_thp_cacheclear
set -g __t3_pal '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
set -g __t3_a (__t3_real "$__t3_pal" | string escape)
set -g __t3_b (__tcz_thp_cells "$__t3_pal" 3 | string escape)
set -g __t3_c (__tcz_thp_cells "$__t3_pal" 3 | string escape)
t "cellcache: cached matches uncached (miss)" "$__t3_a" "$__t3_b"
t "cellcache: cached matches uncached (hit)"  "$__t3_a" "$__t3_c"
set -g __t3_calls 0
__tcz_thp_cells "$__t3_pal" 3 >/dev/null
t "cellcache: a hit calls the builder zero times" 0 $__t3_calls
set -g __t3_calls 0
__tcz_thp_cells "$__t3_pal" >/dev/null
__tcz_thp_cells "$__t3_pal" >/dev/null
t "cellcache: omitting the key bypasses the cache" 2 $__t3_calls
# invalidation: clearing forces a rebuild (Task 1/2 convention)
__tcz_thp_cacheclear
set -g __t3_calls 0
__tcz_thp_cells "$__t3_pal" 3 >/dev/null
t "cellcache: cacheclear forces a rebuild" 1 $__t3_calls
# __tcz_thp_cacheclear's regex ('^__tcz_(?:cc|rc|sc)_') already anticipated a
# "cc" (cells cache) namespace before this task existed -- prove it actually
# reaches a real __tcz_cc_ entry rather than assuming the regex was right.
__tcz_thp_cacheclear
__tcz_thp_cells "$__t3_pal" 3 >/dev/null
t "cellcache: populates a __tcz_cc_ entry" 1 (count (set --names | string match -er '^__tcz_cc_'))
__tcz_thp_cacheclear
t "cellcache: cacheclear erases every __tcz_cc_ entry" 0 (count (set --names | string match -er '^__tcz_cc_'))
functions --erase __tcz_thp_cells_uncached
functions --copy __t3_real __tcz_thp_cells_uncached

# real call-site guard: __tcz_thp_row_uncached must pass its OWN <cachekey>
# straight through to __tcz_thp_cells -- a test that hand-builds a key and
# calls __tcz_thp_cells directly (all the cellcache: assertions above) cannot
# see whether the ACTUAL call site inside __tcz_thp_row_uncached does this
# (Task 2s review found exactly this class of gap: six correct wrappers,
# four call-site mutations that still passed every hand-keyed test). Two row
# calls at the SAME index but a DIFFERENT <selected> are both ROW-cache
# MISSES (Task 1 keys rows by index_selected_current), yet <hexes> for that
# index is unchanged, so the cells builder should still run only once.
# Proven live: reverting __tcz_thp_row_uncacheds call site to
# `__tcz_thp_cells "$hexes"` (dropping the key) makes this 2, with every
# cellcache: assertion above still ALL PASS.
set -g __t3_calls2 0
functions --copy __tcz_thp_cells_uncached __t3_real2
function __tcz_thp_cells_uncached
    set -g __t3_calls2 (math $__t3_calls2 + 1)
    __t3_real2 $argv
end
__tcz_thp_cacheclear
__tcz_thp_row "$__t3_pal" schemeA 0 0 7 >/dev/null
__tcz_thp_row "$__t3_pal" schemeA 1 0 7 >/dev/null
t "cellcache: row_uncached forwards its cachekey to cells (call-site guard)" 1 $__t3_calls2
functions --erase __tcz_thp_cells_uncached
functions --copy __t3_real2 __tcz_thp_cells_uncached

# --- theme picker loop (interactive body = live smoke; wiring + structure tested) ---
t "main routes theme-picker" yes (string match -q '*case theme-picker*' -- (functions __tcz_main | string collect); and echo yes; or echo no)
# Gallery picker rewrite, Task 2: _reload batches via the catalog now, not
# the v4 relationship list directly (superseded — see the "Gallery picker
# rewrite, Task 2" section further down for the catalog-wiring guards).
t "picker batches palettes via the catalog" yes (string match -q '*__tmux_lives_theme_catalog_v6*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
t "picker applies through the CLI, silenced" yes (string match -q '*tmux-lives setup theme*>/dev/null 2>&1*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
# The phase arrows retired with the phase field; the SAME drain now serves ↑↓
# (and pgup/pgdn), which is what a held arrow needed all along — it used to
# queue one redraw per autorepeat press and scroll on for seconds after
# release. ↑↓ no longer SUM the drained burst into one net move (that traded
# the backlog for undrawn intermediate positions and an overshoot on
# release, Task 8) — they swallow it, moving one row per render cycle.
t "picker up/down drain swallows without accumulating" yes (begin; string match -q '*case up down*' -- (functions __tcz_theme_picker | string collect); and not string match -q '*case up down; set gap 1*' -- (functions __tcz_theme_picker | string collect); end; and echo yes; or echo no)
t "picker pages by WIN, not a literal" yes (string match -q '*case pgup; set steps (math "$steps - $WIN"); set gap 1*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
t "picker has no phase-delta arm left" no (string match -q '*math $delta + 5*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
t "picker restores the terminal on signals" yes (string match -q '*__tcz_thp_cleanup*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
# Theme v4 picker rewrite (Phase 2), Task 3: the contrast toggle (case d) and
# its --contrast/--rotate save flags are retired — 'd' is now free (place/mode
# moved to p/P/m/M), and the engine's --rotate flag ERRORS return 1, so the
# old save silently failed on every ⏎ before this fix.
t "picker contrast toggle (case d) retired" yes (not string match -qr 'case d\b' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
t "picker save no longer sends contrast/rotate" yes (begin; not string match -q '*--contrast*' -- (functions __tcz_theme_picker | string collect); and not string match -q '*--rotate*' -- (functions __tcz_theme_picker | string collect); end; and echo yes; or echo no)
# picker-partial-repaint Task 2: the whole-frame emission (and this guard's
# subject matter) moved out of __tcz_theme_picker's own source and into
# __tcz_popup_emit, which both picker frames now call — see the "the picker
# routes BOTH its frames through the emitter" block below for the guard that
# no inline paint remains in the picker itself. Renamed emit: … (fix round,
# Minor 3) so the name matches the function this now actually checks.
t "emit: last row printed without newline" yes (string match -q '*$argv[1..-2]*' -- (functions __tcz_popup_emit | string collect); and echo yes; or echo no)
# readkey's ESC/CSI-arrow branch leaves the tty in `min 1 time 0` (blocking) on
# return, so each drain iteration must re-assert non-blocking BEFORE reading —
# otherwise the second buffered read blocks forever (empirically confirmed hang).
# NB this specific literal (a gap-less "stty min 0 time 0") used to live ONLY in
# the orphaned seed RGB-slider's ←→ drain (__tcz_thp_sliders, still defined but
# unreferenced pending Task 5) — a separate loop in a separate function from the
# ↑↓/pgup/pgdn drain below, which uses a variable gap ($gap) and has its own,
# differently-scoped pin further down ("picker drain re-asserts non-blocking
# inside the loop"). picker-seed-section Task 4 added a SECOND occurrence of the
# same gap-less shape — the in-frame edit mode's own ←→ channel-value drain,
# in the main dispatch rather than the (then still orphaned) popup screen —
# so the count moved 1->2. picker-legibility-autoapply Task 6 deletes
# __tcz_thp_sliders outright, taking its own gap-less drain with it, so the
# count moves back 2->1 — the survivor is the in-frame edit's drain, the
# only one left. This test used to be named as if it covered the
# ↑↓/pgup/pgdn drain; it never did — renamed to say what it actually checks
# rather than retired, since the gap-less-drain hang guard has no other
# cover. picker-responsiveness Task 4 adds a SECOND occurrence again — the
# edit-mode ↑↓ channel-select drain, which the defect report required to
# stay gap-less (no `gap 1` escalation, same reasoning as the ↑↓/pgup/pgdn
# arm's own arrow case just below) — so the count moves 1->2 once more.
t "picker gap-less drains re-assert non-blocking each iteration" 2 (string match -a -r 'while true(?=\n\s+stty min 0 time 0)' -- (functions __tcz_theme_picker | string collect) | count)
# The ↑↓/pgup/pgdn drain must NEVER escalate on the arrow arm: it only breaks
# on a poll TIMEOUT, so a gap=1 (~100ms) wait never times out while autorepeat
# keeps delivering faster than that — no redraw, no movement, until release
# (measured on this host: 2 rows moved in 2s of holding, at a 61ms redraw
# cost). Pages DO still escalate — they are discrete keypresses, never
# autorepeated in practice, so coalescing a burst of them is safe. A single
# press still settles instantly either way (first pass is gap=0).
t "picker drain re-asserts non-blocking inside the loop" 1 (string match -a -r 'while true(?=\n\s+stty min 0 time \$gap)' -- (functions __tcz_theme_picker | string collect) | count)
t "picker drain: arrows do not escalate, pages do" yes (begin; not string match -q '*case up down; set gap 1*' -- (functions __tcz_theme_picker | string collect); and test (count (string match -ar 'set gap 1' -- (functions __tcz_theme_picker | string collect))) -eq 2; end; and echo yes; or echo no)

# --- Task 8: z key redesigned — roll, not shake ---------------------------
# z no longer moves the cursor to a random row of the catalog (the Gallery
# picker rewrite Task 4 "shake" this block used to pin). It ROLLS a genuine
# recipe out of the full v6 space via __tmux_lives_theme_roll — which is not
# a catalog row at all — and pushes it onto a bounded, session-local history:
# a NEW selectable STATE (focus=roll), reachable via ⇥ once at least one roll
# has happened (see the case-tab tests further down). The two designs share
# only the key.
set -l pk2 (functions __tcz_theme_picker | string collect)
set -l cz8 (awk '/^            case tab$/{exit} /^            case z$/{f=1} f{print}' $catfile | string collect)
t "case-z body extraction is non-empty (task 8)" 1 (test -n "$cz8"; and echo 1; or echo 0)
t "picker still has a z arm" 1 (string match -q '*case z*' -- "$pk2"; and echo 1; or echo 0)
t "z calls the roll sampler" 1 (string match -q '*__tmux_lives_theme_roll "$seed"*' -- "$cz8"; and echo 1; or echo 0)
t "z no longer expands the catalog" 0 (string match -q '*set expanded 1*' -- "$cz8"; and echo 1; or echo 0)
t "z no longer reloads the catalog" 0 (string match -q '*__tcz_thp_reload*' -- "$cz8"; and echo 1; or echo 0)
# The picker side needs no `random` call of its own any more — rolling moved
# entirely into the engine (__tmux_lives_theme_roll, tested separately in
# test-tmux-install.fish, including its own equivalent landmine guard).
t "z contains no random call of its own (rolling moved into the engine)" 0 (string match -qr 'random ' -- "$cz8"; and echo 1; or echo 0)
t "z appends to the roll history via the same join idiom recipes use" 1 (string match -q '*set -a rollhist (string join '"'"'|'"'"' $r)*' -- "$cz8"; and echo 1; or echo 0)
t "z bounds the history to 12 entries" 1 (string match -q '*count $rollhist) -gt 12*' -- "$cz8"; and echo 1; or echo 0)
t "z lands rollat on the newest entry" 1 (string match -q '*set rollat (count $rollhist)*' -- "$cz8"; and echo 1; or echo 0)
t "z switches focus to roll" 1 (string match -q '*set focus roll*' -- "$cz8"; and echo 1; or echo 0)
t "z live-applies the rolled recipe via the shared helper" 1 (string match -q '*__tcz_thp_apply_and_recolor "$seed" $r[1] $r[2] $r[3] $r[4] $r[5]*' -- "$cz8"; and echo 1; or echo 0)
t "z's note mentions roll" 1 (string match -q '*roll*' -- "$cz8"; and echo 1; or echo 0)

t "legend advertises z shake" 1 (string match -q '*z shake*' -- (__tcz_strip_sgr (__tcz_legend_row 12 '←→' phase m more z shake)); and echo 1; or echo 0)
# picker current-zone + legend-grid refinement, Task 1: the picker's legend
# is now the __tcz_thp_leg 3x3 grid (see the dedicated section below), which
# RE-ADDS the ↑↓ nav hint dropped here by the earlier gallery-picker-rewrite
# Task 4 (it had no room in the 2-row fixed-pitch layout). Superseded — the
# "dropped the nav hint" contract from that task no longer holds by design;
# real coverage now lives in "picker legend names nav (up/down move)" below.

# --- raw-mode seed entry (live swatch + hue readout) ---
t "thp_readchar exists with hex classification" yes (string match -q '*0-9a-fA-F*' -- (functions __tcz_thp_readchar | string collect); and echo yes; or echo no)
t "picker b-case is raw (no cooked read)" no (string match -q '*read -l val*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
t "picker b-case shows a hue readout" yes (string match -q '*hue*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
t "picker b-case uses readchar" yes (string match -q '*__tcz_thp_readchar*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
# Task 3 review fix: a bare `1b` used to return `esc` immediately, leaking the
# following `[`+letter bytes of an arrow keypress into the outer picker's ↑↓
# handling (the escape sequence's letter moved the scheme selection). readchar
# must now mirror __tcz_popup_readkey's non-blocking CSI/SS3 follow-read.
t "readchar disambiguates bare ESC from CSI" yes (string match -q '*5b*' -- (functions __tcz_thp_readchar | string collect); and string match -q '*min 0 time 1*' -- (functions __tcz_thp_readchar | string collect); and echo yes; or echo no)
# picker-legibility-autoapply Task 6: "seed entry paints atomically" is
# retired, not retargeted. It pinned one literal printf shape — DECSET 2026
# immediately followed by cursor-home, a space, and the bold "seed" open —
# and its own comment claimed "both the hexentry and sliders screens share
# this exact opening." Verified false for hexentry even before this
# deletion: hexentry opens its DECSET separately (`printf
# '\e[?2026h\e[H'`) from its content, which is built line-by-line via
# `$helines`/`__tcz_thp_ln` (it grew a real border in picker-seed-section
# Task 5), so the combined literal never matched hexentry's source — only
# sliders' single big printf had this exact shape. With sliders gone, the
# pattern cannot appear anywhere in the picker again; keeping the assertion
# would just be a permanent, and now misleadingly-named, vacuous "no" ->
# rewritten to "yes" by deleting the check rather than the coverage it
# never actually had.

# --- RGB slider seed picker (Task 1): readchar tokens + slider row builder ---
t "thp_slider width fixed at 39" 39 (string length --visible -- (__tcz_strip_sgr (__tcz_thp_slider R 128 0)))
t "thp_slider width holds at extremes+selected" 78 (math (string length --visible -- (__tcz_strip_sgr (__tcz_thp_slider G 0 1)))" + "(string length --visible -- (__tcz_strip_sgr (__tcz_thp_slider B 255 1))))
t "thp_slider gap cells at 0" 32 (string match -a -r '·' -- (__tcz_strip_sgr (__tcz_thp_slider R 0 0)) | count)
t "thp_slider gap cells at 128" 16 (string match -a -r '·' -- (__tcz_strip_sgr (__tcz_thp_slider R 128 0)) | count)
t "thp_slider gap cells at 255" 0 (string match -a -r '·' -- (__tcz_strip_sgr (__tcz_thp_slider R 255 0)) | count)
t "thp_slider selected carries ▌" yes (string match -q '*▌*' -- (__tcz_thp_slider R 10 1); and echo yes; or echo no)
t "readchar classifies arrows + t" yes (begin; set -l l (functions __tcz_thp_readchar | string collect); string match -q '*case 41; echo up*' -- $l; and string match -q '*case 44; echo left*' -- $l; and string match -q '*case 74; echo t*' -- $l; end; and echo yes; or echo no)
t "hex entry ignores the new tokens" yes (string match -q '*case hash other t up down left right*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)

# --- RGB slider seed picker (Task 2): slider screen, b reroute, hexentry extraction ---
# picker-seed-section Task 4 retires the reroute this test used to pin: b no
# longer opens a separate popup screen, it toggles the seedzone's own in-frame
# edit mode (see the "Task 4: edit mode" block further down). __tcz_thp_sliders
# stays defined but loses its only caller here — expected, not a defect, until
# Task 5 gives it (and __tcz_thp_hexentry, reachable only through it today)
# a new one.
t "sliders apply composes a hex" yes (string match -q '*#%02x%02x%02x*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
t "hexentry erased on exit" yes (string match -q '*functions -e __tcz_thp_hexentry*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)

# --- Task 6: dead builders gone, active wired ---------------------------------
# picker-legibility-autoapply Task 6: __tcz_thp_sliders lost its only caller
# when picker-seed-section Task 4 moved seed editing in-frame, and
# __tcz_thp_seedrow lost its only consumer the same way — both are deleted
# outright here, along with the sliders teardown line. Two reachability
# greps that used to sit just above ("b no longer opens the old sliders
# screen", "sliders route t to the hex editor") are retired, not retargeted:
# once the function itself is gone, grepping for a call to it is checking
# for something that structurally cannot exist — a permanent vacuous truth,
# not a live guard. "sliders erased on exit" is retargeted above to just
# __tcz_thp_hexentry (the only seed screen left to tear down); "sliders
# apply composes a hex" survives unmodified — the in-frame edit's own commit
# (~:2553) uses the identical printf shape, so the pattern still exists in
# the picker body for a different reason now.
set -l catfile $plugindir/functions/tmux-categorize.fish
t "sliders builder is gone" 0 (string match -ra 'function __tcz_thp_sliders' -- (cat $catfile | string collect) | count)
t "seedrow builder is gone" 0 (string match -ra 'function __tcz_thp_seedrow' -- (cat $catfile | string collect) | count)
t "no teardown for the removed sliders" 0 (string match -ra 'functions -e __tcz_thp_sliders' -- (cat $catfile | string collect) | count)
# active earns its cell only now that something paints it.
set -g CELLS7 (__tcz_thp_cells '#010101 #020202 #030303 #040404 #050505 #060606 #070707')
t "cells is 16 visible cols once active is drawn" 16 (string length --visible -- "$CELLS7")
t "active (#040404) now appears" 1 (string match -ra '38;2;4;4;4' -- "$CELLS7" | count)

# Grep-guards: the v2 cap-picker cluster and the install-side v2 palette engine
# it called must both be fully gone from the categorizer file.
set -l catfile $plugindir/functions/tmux-categorize.fish
t "v2 cap cluster gone from the categorizer" 0 (grep -c '__tcz_cap_' $catfile)
t "categorizer no longer names the v2 palette" 0 (grep -c '__tmux_lives_palette' $catfile)
# INVERTED 2026-08-17. This guard used to REQUIRE `pgrep -P` as the non-Linux
# fallback. It is now banned outright: on macOS /usr/bin/pgrep links
# libsysmon.dylib and delegates to the /usr/libexec/sysmond ROOT DAEMON, which
# walks every process AND thread per call — ~4 of 14 cores on macwork, 0.4%
# idle. /bin/ps is libsysmon-clean, so the non-Linux path reads one shared ps
# snapshot instead. Both halves are pinned, because each alone is defeatable:
# pgrep absent from any CODE line, AND the fallback still present (the original
# guard existed to stop someone "fixing" this by deleting the branch entirely).
# Comments are stripped first — this file now discusses pgrep at length, and a
# guard that greps its own prose is the trap this repo keeps walking into.
set -l __t_code (grep -v '^\s*#' $catfile | string collect)
t "pgrep is gone from the categorizer (macOS sysmond storm)" 0 (printf '%s\n' "$__t_code" | grep -c 'pgrep')
t "__tcz_pid_children keeps a non-Linux fallback" 1 (awk '/^function __tcz_pid_children/,/^end$/' $catfile | grep -c '__tcz_ps_load')
# Bare CALL sites only — a loose match also counts __tcz_ps_loaded (the sentinel)
# and the function's own definition, which is how this first read 7 instead of 3.
t "the ps snapshot feeds at least the three pid helpers" 1 (test (printf '%s\n' "$__t_code" | grep -cE '^ +__tcz_ps_load$') -ge 3; and echo 1; or echo 0)
# STRUCTURAL, deliberately, because this one CANNOT be pinned behaviourally on
# Linux: GNU ps does not truncate when writing to a pipe, so dropping `ww` is a
# no-op here and green either way. On macOS BSD ps sets termwidth 79 whenever no
# ioctl(TIOCGWINSZ) succeeds — always, for a `#()` status hook — and truncates
# the LAST column. macOS `comm` is a full path, and pid+ppid spend 12 of those
# columns, leaving 67; the developer's own claude path is 65. Two characters of
# margin, and crossing it kills claude detection silently and totally. The
# repo's own __tcz_pid_environ already carried `eww` for exactly this reason.
t "both snapshots carry -ww (BSD truncates the last column at 79 cols)" 2 (printf '%s\n' "$__t_code" | grep -c 'ps -A -ww -o')
t "pid_environ keeps eww, not e"                                        1 (printf '%s\n' "$__t_code" | grep -c 'ps eww -p')

# tick-call-batching task 2: the three literal-keyed global reads must be
# GONE from the categorizer (routed through __tcz_tmux_global instead). The
# per-tty emit-cache read was deliberately left alone by task 2 (see
# __tcz_tmux_load's OLD comment, since rewritten) -- task 5 is the one that
# routes it too, see the two guards right after this block.
t "tab_color no longer calls show -gv @tmux_lives_tabs_color directly" 0 (printf '%s\n' "$__t_code" | grep -c 'show -gv @tmux_lives_tabs_color')
t "heal_due no longer calls show -gv @tmux_lives_heal_interval directly" 0 (printf '%s\n' "$__t_code" | grep -c 'show -gv @tmux_lives_heal_interval')
t "heal_due no longer calls show -gv @tmux_lives_heal_at directly" 0 (printf '%s\n' "$__t_code" | grep -c 'show -gv @tmux_lives_heal_at')
t "tab_color routes through __tcz_tmux_global" 1 (awk '/^function __tcz_tab_color/,/^end$/' $catfile | grep -c '__tcz_tmux_global tabs_color')
t "heal_due routes through __tcz_tmux_global" 2 (awk '/^function __tcz_heal_due/,/^end$/' $catfile | grep -c '__tcz_tmux_global')

# tick-call-batching task 5: the per-tty emit-cache read is now ALSO routed
# through the shared global memo (it was already inside __tcz_tmux_load's one
# `show -g`, per that function's own docstring -- task 2 just never wired a
# reader to it, pending this task's write-after-read audit). No more direct
# `show -gv @tmux_lives_emit_...` anywhere in the file.
t "the per-tty emit-cache read no longer calls show -gv directly" 0 (printf '%s\n' "$__t_code" | grep -c 'show -gv @tmux_lives_emit_')
t "emit_get routes through __tcz_tmux_global" 1 (awk '/^function __tcz_emit_get/,/^end$/' $catfile | grep -c '__tcz_tmux_global emit_')
# emit_set still WRITES tmux directly (a write can't be batched away — see the
# CLAUDE.md map, "2 writes, stay") AND write-throughs the same key into the
# memo so a later same-pass read (the staleness property) sees it.
t "emit_set still writes tmux directly" 1 (awk '/^function __tcz_emit_set/,/^end$/' $catfile | grep -c 'tmux set -g @tmux_lives_emit_')
t "emit_set write-throughs the memo entry for the same key it just wrote" 1 (awk '/^function __tcz_emit_set/,/^end$/' $catfile | grep -c 'set -g __tcz_tmux_g_emit_')
t "__tcz_main flushes both the ps and tmux tables, in order" yes (string match -qr '(?s)__tcz_ps_flush\s*\n\s*__tcz_tmux_flush' -- "$__t_code"; and echo yes; or echo no)
# fish performs NO command substitution inside double quotes: `math "(random …) * 5"`
# hands math the LITERAL text (Unknown-function stderr into the popup) and the failed
# substitution leaves an EMPTY LIST that vanishes from unquoted arg lists downstream
# (2026-07-20 z-shake live bug: error spam + all-black palettes). Capture into a var
# BEFORE the math; this guard bans substitution-looking calls inside quoted math.
t "guard: no command substitution inside quoted math" 0 (count (string match -ar 'math "[^"]*\((?:random|date|count|string|math) ' -- (cat $catfile | string collect)))
# live-smoke regressions (2026-07-16): a QUOTED math-index ("$pals[(math ...)]") is an
# fish "Invalid index value" ERROR that sprays a 3-line stderr trace into the popup on
# EVERY draw (frame scrolls out + flicker + empty preview palette); the title edge must
# span the full inner width like every other row; and the frame must paint atomically
# (DECSET 2026, the __tcz_popup_emit pattern) or each redraw visibly flickers.
t "picker: no quoted math-index anywhere in the categorizer" 0 (grep -c '"\$[a-z]*\[(math' $catfile)
t "picker: title edge spans the full inner width" yes (string match -q '*$IW - 18*' -- (functions __tcz_theme_picker | string collect); and echo yes; or echo no)
# picker-partial-repaint Task 2: same relocation as the guard above — the
# sync-output wrapping now lives in __tcz_popup_emit, which the picker calls
# for both its frames instead of writing the escapes itself. Fix round
# (Minor 4): a match-ANYWHERE check is satisfiable by only ONE of the
# emitter's two paint paths wrapping in sync — e.g. stripping the sync
# escapes from the partial-diff path alone still leaves a 2026h/2026l pair
# in the whole-frame fallback, and the old check would stay green.
# __tcz_popup_emit has exactly one 2026h/2026l PAIR per path (whole-frame
# and partial-diff), so requiring count 2 of each — not merely >=1 — is what
# actually proves both paths are covered independently. Renamed emit: …
# (Minor 3) to match the function this now checks.
set -g __t10b_emitlines (string split \n -- (functions __tcz_popup_emit | string match -rv '^\s*#' | string collect))
t "emit: both paint paths wrap in synchronized output (2026h)" 2 (string match -r '2026h' -- $__t10b_emitlines | count)
t "emit: both paint paths wrap in synchronized output (2026l)" 2 (string match -r '2026l' -- $__t10b_emitlines | count)

# perf fix + universal-persistence fix: the HOT path (reload/draw/readouts)
# is in-process, but every universal-TOUCHING action must go through a
# config-loaded `fish -c` subprocess — `fish --no-config` (the picker's
# runtime) neither READS nor WRITES universal variables, so an in-process
# `set -U`/`__tmux_lives_key` is silently wrong (2026-07-17 live bug: seed
# invisible, saves lost). Extract the function body (top-level `end` closes
# it; nested helpers' `end`s are indented).
set -l pbody (awk '/^function __tcz_theme_picker/,/^end$/' $catfile | string collect)
set -l rbody (string match -r '(?s)function __tcz_thp_reload.*?\n    end' -- "$pbody")
t "guard: hot-path reload has no fish -c" 0 (string match -q '*fish -c*' -- "$rbody"; and echo 1; or echo 0)
t "guard: reload has no universal reads" 0 (string match -q '*__tmux_lives_key*' -- "$rbody"; and echo 1; or echo 0)
# picker-second-list Task 5 fix round: case a's second-list branch split
# from one site (anchor-or-off, sharing a call) into two (a-current, a-off),
# since off now needs its OWN apply_live call (`off bar derived`) rather than
# falling out of the old sel-linear else branch. 8 -> 9 sites.
# Task 7 (Esc restores the seed): the two seed-screen commits are GONE — the
# RGB-slider and typed-hex screens no longer touch the universal at all, they
# only reload the in-process preview — so those 2 sites drop out. A single
# NEW site takes their place: the exit path now commits the seed once, on
# save, only if it moved. Net -2 +1 = 9 -> 8.
# picker-legibility-autoapply Task 5: case a's three apply-preview sites moved
# verbatim into __tcz_thp_apply_now (shared with the settle-timeout auto-
# apply — same text, same count, just relocated), and the A toggle added ONE
# new site (the set -U write). Net +1 = 8 -> 9. drop-autoapply-debounce-seed
# Task 1 removed the A toggle and its write site outright (not merely the
# settle-timeout caller — the toggle itself is gone). Net -1 = 9 -> 8.
# tick-call-batching task 2 review fix: the 4 write-then-recolor sites
# (a-current, a-off, a-list, esc-revert) moved OUT of __tcz_theme_picker's own
# body into a shared top-level helper, __tcz_thp_apply_and_recolor, so the
# flush this fix needed (a write from a fish -c CHILD is invisible to the
# picker's own __tcz_tmux_load memo, which never re-fires across the picker's
# one long-lived while-true pass) lives in exactly one place instead of four.
# 8 -> 4 remaining directly in $pbody (init + seed-commit-on-save + 2 saves);
# the other 4 are now pinned separately, against the helper's OWN body, below.
# Task 7 (v6 recipes): the state-row save branch gained a THIRD direct site —
# when the persisted recipe matches no catalog row (anch_name empty, exactly
# what a rolled theme, Task 8, produces), there is no name for the CLI, so
# that branch writes the five universals directly through its own config-
# loaded child rather than through `tmux-lives setup theme <name>`. 4 -> 5.
# legibility-floors-and-scheme-ordering Task 7: the o toggle adds ONE new
# site — persisting tmux_lives_theme_order — configuration, not adoption, so
# it gets its own direct write rather than sharing apply_and_recolor (which
# is for writes that also need a live recolor). 5 -> 6.
# mono-only picker toggle (Task 2): M adds a SEVENTH — persisting
# tmux_lives_theme_mono_only — the same configuration-not-adoption reasoning
# as o's own site right above it. 6 -> 7.
t "guard: exactly 7 action-site subprocesses remain directly in the picker body" 7 (count (string match -ar 'fish -c' -- "$pbody"))
# 7 = init + seed-commit-on-save + 2 named saves (off/scheme) + 1 unnamed-save
# + 1 order-toggle + 1 mono-only-toggle
set -l aarbody (awk '/^function __tcz_thp_apply_and_recolor/,/^end$/' $catfile | string collect)
t "guard: apply_and_recolor body extraction is non-empty" 1 (test -n "$aarbody"; and echo 1; or echo 0)
t "guard: apply_and_recolor is exactly one action-site subprocess (the 4 old sites share it)" 1 (count (string match -ar 'fish -c' -- "$aarbody"))
t "guard: apply_and_recolor flushes the tmux memo right after its write, not before" yes (string match -qr '(?s)fish -c[^\n]*\n\s*__tcz_tmux_flush' -- "$aarbody"; and echo yes; or echo no)
t "guard: picker sources the engine" 1 (string match -q '*conf.d/tmux-lives-install.fish*' -- "$pbody"; and echo 1; or echo 0)

# --- Task 7: the reload composes, it does not swap the row source ----------------
set -g RB7 (awk '/function __tcz_thp_reload/,/^    end$/' $catfile | string collect)
t "reload body extraction is non-empty" 1 (test -n "$RB7"; and echo 1; or echo 0)
t "reload composes with catalog_v6_rest" yes (string match -q '*__tmux_lives_theme_catalog_v6_rest*' -- "$RB7"; and echo yes; or echo no)
t "reload no longer swaps to the whole catalog wholesale" 0 (string match -ra 'set rows \(__tmux_lives_theme_catalog_v6\)' -- "$RB7" | count)

# The two source-greps above are defeatable: e.g. appending catalog_rest BUT
# also prepending it ahead of the curated rows still contains the string
# "catalog_rest" and still avoids the banned wholesale-swap shape, so both
# checks pass while the "curated 14 first, then the rest" contract that keeps
# a collapse a stable subset (and lets case-m's find-by-name reliably locate
# the cursor's row across a collapse/expand) is broken. Prove composition
# DIRECTLY instead: eval
# the real function body (function definitions are global in fish regardless
# of where `function` runs) so __tcz_thp_reload becomes callable, then call it
# normally (not eval'd) from a throwaway wrapper that declares the locals it
# reads ($seed/$expanded — Task 7 dropped $phase from the cache key entirely,
# it is no longer read here) and writes ($toks/$pals/$fgs/$tabsfgs/
# $recipes/$cachekeys/$cacheblobs) — --no-scope-shadowing means the call
# operates directly on the wrapper's own locals, exactly as it does when
# called from inside __tcz_theme_picker's loop.
eval $RB7
function __t7_reload_compose --description 'call the REAL __tcz_thp_reload with expanded=1 against a throwaway scope; prints the composed $toks, one per line'
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    set -l cachekeys
    set -l cacheblobs
    set -l seed '#5f772b'
    set -l expanded 1
    __tcz_thp_reload
    printf '%s\n' $toks
end
set -g TOKS7 (__t7_reload_compose)
t "reload composed, expanded: all 42 catalog rows present" 42 (count $TOKS7)
set -g DEFNAMES7
for e in (__tmux_lives_theme_catalog_v6_default)
    set -a DEFNAMES7 (string split '|' -- $e)[1]
end
t "reload composed: exactly 14 curated names in catalog_v6_default" 14 (count $DEFNAMES7)
t "reload composed: curated 14 come first, in catalog-default order" (string join \x1e -- $DEFNAMES7) (string join \x1e -- $TOKS7[1..14])

# --- Theme v4 picker rewrite (Phase 2), Task 1: engine wiring in _reload/_init ---
# _reload/_init must consume the v4 engine (the v5 palette function — 9-arg
# when this task shipped; theme-surface-cleanup Task 3 later dropped the four
# inert vividness/shape/ease/contrast trailers, so it's 5-arg now, see the Task 5
# arity guard below) instead of the deleted v3 machinery (theme_schemes/theme_ring/rotpal/the
# rotate universal). $pbody is the already-extracted __tcz_theme_picker
# function body from the guard block above. NB the relationship-list-iteration
# part of this contract is itself superseded by the Gallery picker rewrite's
# Task 2 (further down) — the picker now iterates catalog rows, not
# __tmux_lives_theme_relationships directly.
# Gallery picker rewrite, Task 2 (2026-07-24) further supersedes this: the
# relationship list is no longer referenced directly in the picker body at
# all (it comes in per-row via the catalog) — see the "Gallery picker
# rewrite, Task 2" guards further down for the current contract.
t "picker no longer iterates relationships directly" 0 (string match -q '*__tmux_lives_theme_relationships*' -- "$pbody"; and echo 1; or echo 0)
t "picker drops v3 schemes"       0 (string match -q '*__tmux_lives_theme_schemes*'      -- "$pbody"; and echo 1; or echo 0)
t "picker drops deleted ring"     0 (string match -q '*__tmux_lives_theme_ring*'         -- "$pbody"; and echo 1; or echo 0)
t "picker drops rotpal"           0 (string match -q '*__tcz_thp_rotpal*'                -- "$pbody"; and echo 1; or echo 0)
# Task 5: __tcz_thp_rotpal was the v3.2 display-side rotation-permutation
# builder — module-level (not nested in the picker, so not part of the
# helper-erase teardown block), left dangling once Task 1 dropped its
# _reload call and Task 3 dropped the o/O rotate keys. Confirmed zero callers
# anywhere in functions/ or conf.d/ before removal; the function is now gone
# entirely (not merely uncalled).
t "rotpal function fully removed" 0 (functions -q __tcz_thp_rotpal; and echo 1; or echo 0)
# Gallery picker rewrite, Task 2: place/mode are no longer LIVE picker knobs
# — _init originally dropped their universal reads entirely (per-catalog-
# entry fields now, read out of each row in _reload). Gallery Task 4 found
# that was too aggressive: the anchor snapshot (the persisted theme, frozen
# at open) still needs the PERSISTED place/mode to build its own recipe, so
# _init re-reads them (see the "anchor reads persisted place/mode" guards
# above) — just never as something a knob mutates during the loop. The
# universals themselves always existed for the CLI (conf.d/tmux-lives-
# install.fish, --place/--mode flags) — this guard is scoped to $pbody only.
t "picker drops rotate universal" 0 (string match -q '*tmux_lives_theme_rotate*' -- "$pbody"; and echo 1; or echo 0)

# Task 5: every v5 palette-function call in the picker body must carry
# the full v4 signature (seed relationship place mode phase) — a regression
# to a shorter call would silently drop a param and desync the preview from
# what the engine actually renders. theme-surface-cleanup Task 3 (2026-08-06)
# dropped the four inert vividness/shape/ease/contrast trailers the engine
# never read, so the honest contract is 5 args, not the old 9. Extract each
# call's argument text (everything between the function name and the closing
# paren of its command substitution) and count space-separated tokens, rather
# than a substring match, so this guard actually goes red if either call
# loses an arg. picker-seed-section Task 6 briefly added a third call (a
# direct per-keystroke recompute in case left/right); drop-autoapply-
# debounce-seed Task 2 removed it outright — a channel keypress now costs
# zero palette calls — so the count below is back to 2.
# Task 7 (v6 recipes): the v5 palette function (seed+relationship+
# place+mode+phase, 5-arg) is replaced by __tmux_lives_theme_render (v6,
# seed+mode+lspan+peakc+peakpos+arrangement, 6-arg) — same TWO call sites
# (reload + reanchor), one more argument each since the recipe grew a field.
# Task 8 review fix: a THIRD site joined them — case z now renders the
# rolled recipe ONCE (a discrete action, not a per-keypress one) so the
# cursor-row preview block has an accurate rollpals/rollfgs/rolltabsfgs entry
# to index while browsing history, instead of falling back to whatever the
# scheme list's cursor last rendered. 2 -> 3, same justified-bump shape as
# the apply_now guard's 3 -> 4 further down this file.
# Whole-branch review I2: __tcz_thp_seedbatch's roll-rebuild loop adds a
# FOURTH call, same 6-arg shape (seed + the roll's own 5 recipe fields) — the
# per-call arg-count loop just below picks it up for free. 3 -> 4.
# picker-render-cost Task 3: all 4 sites now call __tmux_lives_theme_render_cached
# (a byte-identical, disk-cached front for the raw renderer -- see that
# suite's own Task 3 section further down this file), not the raw render
# function directly. Same 4 call sites, same 6-arg shape; only the callee name
# changed, so the pattern below is updated to match it.
set -l palcalls (string match -ar '.*__tmux_lives_theme_render_cached \$.*' -- (string split \n -- "$pbody"))
t "picker has exactly 4 render calls" 4 (count $palcalls)
for pc in $palcalls
    set -l argtail (string replace -r '.*__tmux_lives_theme_render_cached ' '' -- $pc)
    set -l argstr (string replace -r '\).*' '' -- $argtail)
    set -l nargs (count (string split ' ' -- $argstr))
    t "render call is 6-arg: $argstr" 6 $nargs
end

# --- Gallery picker rewrite, Task 2: _reload/_init consume the catalog ------
# Supersedes the "Task 1" engine-wiring section above (relationship-axis v4
# picker): the picker no longer treats place/mode as top-level knobs — they
# are now per-catalog-entry fields, read out of the v5 catalog /
# catalog-default rows in _reload. The palette signature
# itself is unchanged in shape (still relationship/place/mode positionally,
# just sourced from a catalog row instead of picker vars) — theme-surface-
# cleanup Task 3 shortened it 9->5 args, dropping the inert trailers.
# Task 7 (v6 recipes): catalog_default -> catalog_v6_default (14 rows, same
# count, new name); the palette signature grew 5->6 args (mode/lspan/peakc/
# peakpos/arrangement replacing relationship/place/mode/phase).
t "picker uses catalog"             1 (string match -q '*__tmux_lives_theme_catalog_v6*' -- "$pbody"; and echo 1; or echo 0)
t "picker default-12 accessor"      1 (string match -q '*__tmux_lives_theme_catalog_v6_default*' -- "$pbody"; and echo 1; or echo 0)
t "picker drops relationships iter" 0 (string match -q '*for tok in (__tmux_lives_theme_relationships)*' -- "$pbody"; and echo 1; or echo 0)
t "picker has recipes array"        1 (string match -q '*recipes*' -- "$pbody"; and echo 1; or echo 0)
t "picker has expanded state"       1 (string match -q '*expanded*' -- "$pbody"; and echo 1; or echo 0)
t "picker still 6-arg render"       1 (string match -q '*__tmux_lives_theme_render_cached $seed *$f[6])*' -- "$pbody"; and echo 1; or echo 0)

# --- Gallery picker rewrite, Task 3: windowed scrolling list + linear nav ---
# __tcz_thp_window <sel> <total> <winsize> -> "<start> <count>", the 0-based
# first visible index + how many rows to draw, clamped so sel stays visible
# and the window never overruns total. Pure; module-level (not nested inside
# __tcz_theme_picker, so it is NOT part of the picker's --no-scope-shadowing
# helper teardown at the end of the function).
t "window: fits, no scroll"    "0 5"  (__tcz_thp_window 0 5 8)
t "window: top of long list"   "0 8"  (__tcz_thp_window 2 28 8)
# NB: "$sel - $winsize / 2" divides FIRST (8/2=4), so sel=12 centers at
# start=12-4=8 — pinning the literal transcribed formula's actual output,
# not a naively-centered "9" some other halving would give.
t "window: scrolled middle"    "8 8"  (__tcz_thp_window 12 28 8)
t "window: clamped at bottom"  "20 8" (__tcz_thp_window 27 28 8)
t "window: sel always visible" 1 (set -l w (__tcz_thp_window 15 28 8); set -l s (string split ' ' $w); test 15 -ge $s[1] -a 15 -lt (math $s[1] + $s[2]); and echo 1; or echo 0)
# fish's `math` is FLOATING-POINT division, not integer — an ODD winsize
# makes "$winsize / 2" land on .5 for EVERY sel, so an un-truncated start
# would be fractional on every non-clamped call, and a fractional
# $toks[$idx] downstream is a fish "Invalid index value" ERROR (live-
# breaking, not cosmetic; this is how the bug was originally caught, back
# when the render loop's $WIN was 7 — Task 5 moved the real WIN to 8, but
# the pure function must stay correct for ANY winsize, odd or even). Pins
# the --scale=0 truncation fix with an odd winsize=7 and a start that must
# land on a clean integer (12 - 7/2 = 8.5 -> truncated 8).
t "window: odd winsize stays integer (no fractional start)" "8 7" (__tcz_thp_window 12 28 7)
# --scale=0 truncates -0.5 toward zero to the STRING "-0", which the old
# `-lt 0` clamp didn't catch (`test -0 -lt 0` is false) -> caller's
# `string split ' ' -- "-0 7"` errored on "-0" as an unknown option.
t "window: sel=3 no -0 start" "0 7" (__tcz_thp_window 3 12 7)

# --- Theme v4 picker rewrite (Phase 2), Task 2: adjustments zone (place/mode)
# + the 6-relationship list ---
# Scope narrowly to the actual kv-zone regions rather than the whole $pbody:
# "place"/"mode" already appear elsewhere in the picker (var decls, v4
# _reload's cache key + the __tmux_lives_theme_relationships call), and
# "vividness"/"rotate" legitimately survive in the function docstring + the
# o/O/r/z dispatch (Tasks 3-5 territory) — so a whole-body substring check
# would either pass trivially before this edit or never go green after it.
# Anchor on the actual zsep call sites (non-greedy across the draw-loop kv
# lines) and the litkv function body.
# NB: string match -r's multi-line match output gets auto-split-then-space-
# joined by the enclosing command substitution unless piped through `string
# collect` (same "capture then quote" class of landmine as the rest of this
# file) — without it, embedded newlines vanish and a later `string split \n`
# sees one flattened line instead of several.
set -l zonebody (string match -r '(?s)__tcz_thp_zsep \$IW .adjustments.*?__tcz_thp_zsep \$IW' -- "$pbody" | string collect)
# Gallery rewrite Task 4 supersedes this Task 2 zone content: place/mode are
# no longer top-level knobs (they come from the selected catalog entry's
# recipe), so the adjustments zone shrinks further to seed + phase only.
t "zone drops place"       0 (string match -q '*place*'     -- "$zonebody"; and echo 1; or echo 0)
t "zone drops mode"        0 (string match -q '*mode*'      -- "$zonebody"; and echo 1; or echo 0)
t "zone drops vividness"   0 (string match -q '*vividness*' -- "$zonebody"; and echo 1; or echo 0)
t "zone drops rotate lbl"  0 (string match -q '*rotate*'    -- "$zonebody"; and echo 1; or echo 0)
# the brief's own regex for this ("kv .*place .\$place") is VACUOUS: a bare
# mid-pattern `$` in PCRE is an end-of-subject anchor, so `.*place .$place`
# can never match ANYTHING regardless of what the code says (verified: both
# a string containing `place "$place"` and one without it return no-match).
# Assert the real thing instead — the exact literal call text is gone.
t "zone drops place kv" 0 (string match -q '*seed "$seedchip" place "$place" mode "$mode"*' -- "$pbody"; and echo 1; or echo 0)
# Task 2 review Minor (folded in Task 5): the old form nested an uncollected
# greedy `string match -r` directly as a bare command-substitution argument —
# it worked, but relied on argument-splitting incidentals rather than an
# explicit gate. Conform to the zonebody/litbody discipline two lines above:
# a bounded, non-greedy regex piped through `string collect`, captured into
# its own var first.
# Task 5 cleanup: the label itself was ALSO stale — "relationship · hue-
# travels for your seed" described the pre-gallery relationship-axis picker;
# the gallery list is a list of curated SCHEMES (catalog entries). Genuine
# gate: this assertion was RED against the old "relationship" text before
# the rename. picker-second-list Task 5 (later) went further and made the
# rule BARE — no subtitle, no overflow markers — so the label match now
# targets the bare `schemes` token directly (no leading quote character).
set -l schemelabelbody (string match -r '(?s)__tcz_thp_zsep \$IW schemes.*?\)' -- "$pbody" | string collect)
t "list label is schemes" 1 (string match -q '*schemes*' -- "$schemelabelbody"; and echo 1; or echo 0)
t "list label drops stale relationship text" 0 (string match -q '*hue-travels for your seed*' -- "$pbody"; and echo 1; or echo 0)
t "adjustments label drops 'apply to all schemes'" 0 (string match -q '*apply to all schemes*' -- "$pbody"; and echo 1; or echo 0)
# __tcz_thp_kv and __tcz_thp_litkv are GONE: when phase was hidden, the zone
# (initially with 3 rows: zsep + label row + value row) collapsed to 2 rows
# (zsep + one horizontal row), and the kv builder was no longer needed.
t "picker has no lit-first repaint" 0 (string match -q '*__tcz_thp_litkv*' -- "$pbody"; and echo 1; or echo 0)
# The "zone renders seed label and value inline" check that used to live here
# (a grep of $pbody for the literal tokens 'configuration' and 'SEED')
# stopped tracking the render the moment picker-seed-section Task 3 replaced
# the single inline row with the fixed 8-row __tcz_thp_seedzone: the zsep
# label is now lowercase 'seed' and the readout row is a bare bold hex with
# no label, but both old literals still survive elsewhere in this function's
# own docstring/comments, so the grep kept reporting ok against a render it
# no longer described. Replaced with a real content check against the
# eval'd draw block (__t9_frame_text) — see "seed zone separator renders" /
# "seed hex renders in the zone" near that harness's own definition further
# down this file (the harness isn't defined yet at this point in the script).

# --- Gallery picker rewrite, Task 4: key dispatch — recipe-based
# apply/save (place+mode come from the SELECTED catalog entry's recipe, not
# user-cycled knobs), m repurposed to expand/collapse the 12->28 catalog, z
# shake picks a random catalog row. Supersedes the earlier v4-relationship-
# axis picker's p/P place-mode-cycle, m/M mode-toggle, and r reset keys
# (dae0155/45b66ed), which this task deletes outright. Final key map: up/
# down/jk move, left/right phase, b seed, m expand/collapse, z shake, a
# apply, enter save, esc/q close. $pbody is the already-extracted
# __tcz_theme_picker function body (defined above, Task 1 section).
t "no place-cycle key"         0 (string match -qr 'case p\b' -- "$pbody"; and echo 1; or echo 0)
t "no place-cycle-reverse key" 0 (string match -qr 'case P\b' -- "$pbody"; and echo 1; or echo 0)
t "no mode-toggle key"         0 (string match -qr 'case m M\b' -- "$pbody"; and echo 1; or echo 0)
t "no reset key"               0 (string match -qr 'case r\b' -- "$pbody"; and echo 1; or echo 0)
t "no vividness key"           0 (string match -qr 'case v\b' -- "$pbody"; and echo 1; or echo 0)
# "no rotate key" (retired the old hue-rotate `o`) is GONE, not merely relaxed:
# legibility-floors-and-scheme-ordering Task 7 gives `o` a new, unrelated job
# (toggle catalog/colour ordering), so asserting its absence would now assert
# against this task's own intentional feature. See "T7: o is dispatched" above.
t "m is expand"                1 (string match -q '*expanded*' -- "$pbody"; and string match -qr 'case m\b' -- "$pbody"; and echo 1; or echo 0)
t "expand toggles the flag"    1 (string match -q '*test "$expanded" = 1; and set expanded 0; or set expanded 1*' -- "$pbody"; and echo 1; or echo 0)
# picker-second-list Task 5: off/current left the linear sel range entirely
# (they now live on sel2, a separate list), so the post-expand clamp target
# moved from n+1 (old off/anchor tail) to n-1 (the new last scheme row).
t "expand clamps sel to the last scheme row" 1 (string match -q '*set -l lastrow (math $n - 1)*test $sel -gt $lastrow; and set sel $lastrow*' -- "$pbody"; and echo 1; or echo 0)
# Coarse presence check only — NOT about the save arm specifically (that's
# pinned precisely by "save no longer reads recipes directly (past hexentry)"
# / "save derives the name from toks (past hexentry)" below, :4115-4116).
# This just confirms $pbody references recipes[ SOMEWHERE (e.g. apply-preview,
# pinned separately right below); the old label read as if it asserted the
# save arm reads recipes[, which contradicts the later, more precise guard.
t "picker body references recipes[ somewhere" 1 (string match -q '*recipes[*' -- "$pbody"; and echo 1; or echo 0)
t "apply-preview derives from recipe" 1 (string match -qr '(?s)case a\b.*?recipes\[' -- "$pbody"; and echo 1; or echo 0)
# Task 7 fix round (review Finding 2): "case enter\b.*?recipes\[" silently
# anchored on __tcz_thp_hexentry's OWN "case enter" (its typed-hex commit
# key, line ~2633) rather than the real save dispatch (line ~3492) — the
# non-greedy search starts at the FIRST "case enter" textually, which is
# hexentry's; hexentry's sits before BOTH recipes[ occurrences in the file
# (inside __tcz_thp_apply_now and the curflag draw check), so the regex
# found a real match belonging to an unrelated function and reported "found"
# for the wrong reason — proven: this assertion still passes even with the
# real dispatch's own case-enter body deleted outright. And the property it
# named was ALREADY false regardless of which case enter it landed on: the
# save arm no longer reads recipes[] at all — it reads $toks[$pi] directly
# (the catalog NAME), and the CLI looks the recipe up by name. That left the
# single most user-visible change in this task — 42 of 44 selectable rows
# saving by catalog name through a different CLI shape — pinned by nothing.
#
# Fix: strip __tcz_thp_hexentry's entire nested body out of $pbody first
# (same awk range-exclusion idiom "switcher-yellow retired" above uses), so
# the ONLY "case enter" left is the real dispatch one, then assert the
# actual v6 contract on what survives.
set -l pbody_nohex (printf '%s\n' "$pbody" | awk '
    /function __tcz_thp_hexentry/ {skip=1}
    skip && /^    end$/ {skip=0; next}
    !skip {print}
' | string collect)
t "pbody_nohex extraction is non-empty" 1 (test -n "$pbody_nohex"; and echo 1; or echo 0)
# Prove the exclusion actually excised hexentry's BODY, not just its
# definition line — its own function name and a marker unique to its own
# case-enter arm (the "seed previewed:" note it sets, found nowhere else in
# the picker) must both be gone. A bare substring count of "case enter" is
# NOT a safe proxy for this: line ~3107 discusses "case enter" in a COMMENT
# ("was the actual '⏎ closes the picker' bug (case enter already gated...")
# — the same comment-defeats-grep trap this repo has hit before — so after a
# correct exclusion there are still TWO "case enter" substrings left (the
# comment, plus the real dispatch), not one; an "exactly 1" count would be
# permanently red for a reason unrelated to the exclusion working.
t "pbody_nohex no longer defines hexentry" 0 (string match -q '*function __tcz_thp_hexentry*' -- "$pbody_nohex"; and echo 1; or echo 0)
t "pbody_nohex dropped hexentry's own seed-preview note (body content, not just the def line)" 0 (string match -q '*seed previewed: $seed*' -- "$pbody_nohex"; and echo 1; or echo 0)
# Anchor on the EXACT case-label line, not a bare "case enter" substring: the
# comment at ~3107 ("case enter already gated...") means a loose (?s)case
# enter\b search — even past hexentry — still finds a real match starting
# from THAT comment, and its non-greedy .*? then lands on the first toks[/
# recipes[ that happens to follow it textually (case m's $toks[$ki], well
# before the real save dispatch) rather than the save arm's own. Caught by
# mutation, not assumed: with (?s)case enter\b, reverting the save arm to
# `recipes[$pi]` (no toks[ anywhere after the real case enter) still read
# "save derives the name from toks" as PASSING, because the comment-anchored
# search found case m's unrelated toks[$ki] instead. A real case-enter LABEL
# is always alone on its own line at this switch's fixed 12-space indent;
# the comment mention never is (it has a `#` and other text on the same
# line) — (?ms) with ^...$ line anchors excludes it structurally rather than
# hoping no future comment mentions the phrase.
t "save derives the name from toks (past hexentry)" 1 (string match -qr '(?ms)^            case enter$.*?toks\[' -- "$pbody_nohex"; and echo 1; or echo 0)
# SUPERSEDED (mono-only picker toggle, Task 2 of the picker feature): the
# absolute "save never reads recipes[" guard that used to sit here encoded a
# real v6-rewrite contract — every catalog row's OWN NAME is always a name
# the CLI can resolve, so the list-focus save arm never needed to look past
# it. The mono grid breaks that premise on purpose: most of its 36 rows
# (every off-diagonal cell — see __tmux_lives_theme_mono_grid) are real
# five-field recipes that match NO row in the v6 catalog, so toks[$pi] is
# then a grid-only compound name ("mono deep·bright") the CLI cannot
# resolve, and the save arm must consult recipes[$pi] to tell the two cases
# apart. A source-grep cannot honestly express "reads recipes[] ONLY inside
# the mono_only branch" — the whole point of the SDD lesson this project
# already carries (composition bugs hide behind checks that pin each link
# but never the wiring) — so the real contract is pinned by EXECUTING the
# save arm below (T2 "case enter, list focus" block), not by a static regex.
# This coarse presence check just proves the resolution mechanism the CLI
# itself uses is actually reachable from the save arm at all.
t "save arm can reach the catalog-name reverse lookup (mono-only's escape hatch)" 1 (string match -qr '(?ms)^            case enter$.*?__tmux_lives_theme_catalog_name' -- "$pbody_nohex"; and echo 1; or echo 0)
# The CLI call shape itself: the name, and only the name — no --place/--mode/
# --phase flags reintroduced (those error on the v6 CLI; see the whole-body
# "save no longer passes --place/--mode" guards a few lines down for the
# blunter whole-body negative this complements).
t "save calls the CLI with exactly the name, no flags" 1 (string match -q '*fish -c '"'"'tmux-lives setup theme $argv[1]'"'"' "$apply" >/dev/null 2>&1*' -- "$pbody"; and echo 1; or echo 0)
# Task 7 fix round (review Finding 3, second half): pin the five universal
# NAMES the unnamed-save branch (:3606, reached when anch_name is empty —
# Task 8's rolled-theme case) writes, scoped to that ONE call, not $pbody
# broadly. The existing "anchor reads persisted lspan/peakc/peakpos/
# arrangement" guards above match anywhere in $pbody, and are ALREADY
# satisfied by __tcz_thp_init's own fish -c echo lines alone (which read the
# same five universal names to POPULATE the anchor in the first place) — so a
# misspelled universal name in THIS branch specifically would not be caught
# by them. The exact literal call text, five `set -U` names in order plus
# the two follow-up calls, is unique in the file, so a plain substring match
# is a precise pin, not a loose one.
t "the unnamed-save branch sets exactly the five persisted universals, by name, in order, then re-renders and applies live" 1 (string match -q '*fish -c '"'"'set -U tmux_lives_theme $argv[1]; set -U tmux_lives_theme_lspan $argv[2]; set -U tmux_lives_theme_peakc $argv[3]; set -U tmux_lives_theme_peakpos $argv[4]; set -U tmux_lives_theme_arrangement $argv[5]; __tmux_lives_write_fragment; __tmux_lives_theme_apply_live'"'"' $anch_theme $anch_lspan $anch_peakc $anch_peakpos $anch_arr*' -- "$pbody"; and echo 1; or echo 0)
# Task 7 (v6 recipes): the v6 CLI dropped --place/--mode entirely (they now
# error — "removed in v6 — a scheme is now a recipe ... chosen by name"), and
# the save path follows suit: it saves by catalog NAME (`tmux-lives setup
# theme <name>`), never by flag. Both checks flip from "save passes" to
# "save no longer passes".
t "save no longer passes --place" 0 (string match -q '*--place*' -- "$pbody"; and echo 1; or echo 0)
t "save no longer passes --mode"  0 (string match -q '*--mode*'  -- "$pbody"; and echo 1; or echo 0)
# fish landmine guard: no command substitution inside quoted math (z-shake)
t "shake captures random first" 0 (count (string match -ar 'math "[^"]*\(random' -- "$pbody"))
# anchor snapshot: place/mode Task 2 dropped as picker-level READS turn out to
# still be needed — the anchor's own (relationship, place, mode) tuple must
# reflect the PERSISTED theme, not the (now-deleted) live place/mode knobs.
# Task 7 (v6 recipes): place/mode are gone; the anchor's tuple is the full
# five-field recipe, so __tcz_thp_init reads all four of the fields the v5
# anchor didn't already cover via $theme (lspan/peakc/peakpos/arrangement).
t "anchor reads persisted lspan"       1 (string match -q '*tmux_lives_theme_lspan*'       -- "$pbody"; and echo 1; or echo 0)
t "anchor reads persisted peakc"       1 (string match -q '*tmux_lives_theme_peakc*'       -- "$pbody"; and echo 1; or echo 0)
t "anchor reads persisted peakpos"     1 (string match -q '*tmux_lives_theme_peakpos*'     -- "$pbody"; and echo 1; or echo 0)
t "anchor reads persisted arrangement" 1 (string match -q '*tmux_lives_theme_arrangement*' -- "$pbody"; and echo 1; or echo 0)

# --- Theme v4 picker rewrite (Phase 2), Task 4: anchor place/mode snapshot +
# v4 legend. Task 3 left a forward reference — its case-a/case-enter sel-0
# (anchor) branches already read $anch_place/$anch_mode (see lines using
# `$anch_place`/`$anch_mode` in the apply/save arms) — so those vars must be
# CAPTURED here for the picker to even parse. A whole-$pbody substring check
# for "anch_place"/"place" would pass VACUOUSLY even before this task's
# edits: "place"/"mode" already pervade $pbody (adjustments zone, Task 2/3
# dispatch), and the literal substring "anch_place" already appears at the
# Task-3 forward-reference sites. Scope narrowly instead: (a) the anchor
# SNAPSHOT declaration block itself (bounded by its own comment through the
# first post-snapshot var), and (b) the actual __tcz_thp_ln-wrapped
# legend-row draw calls (not the whole file/function body).
# Task 7 (v6 recipes): the anchor snapshot MOVED — it is now taken inside
# __tcz_thp_init (immediately after the universal reads it snapshots), not in
# the block right after __tcz_thp_reload the old $anchsnap awk range covered;
# the recipe grew from place/mode (2 fields) to lspan/peakc/peakpos/
# arrangement (4 fields, alongside $theme, already covered elsewhere) and
# gained anch_name (the reverse-looked-up catalog name). Scope to the
# __tcz_thp_init body instead, the same narrowing principle as before.
set -l initbody (awk '/function __tcz_thp_init/,/^    end$/' $catfile | string collect)
t "anchor snapshots theme"        1 (string match -q '*set anch_theme $theme*'         -- "$initbody"; and echo 1; or echo 0)
t "anchor snapshots lspan"        1 (string match -q '*set anch_lspan $tlspan*'        -- "$initbody"; and echo 1; or echo 0)
t "anchor snapshots peakc"        1 (string match -q '*set anch_peakc $tpeakc*'        -- "$initbody"; and echo 1; or echo 0)
t "anchor snapshots peakpos"      1 (string match -q '*set anch_peakpos $tpeakpos*'    -- "$initbody"; and echo 1; or echo 0)
t "anchor snapshots arrangement"  1 (string match -q '*set anch_arr $tarr*'            -- "$initbody"; and echo 1; or echo 0)
t "anchor drops rotate"           0 (string match -q '*anch_rotate*' -- "$initbody"; and echo 1; or echo 0)
# Task 7 fix round (review Finding 3): the assertion this replaces matched
# the literal `set anch_name ''` — the INITIALISER at :2496, immediately
# ABOVE the reverse-lookup loop that actually resolves it. Deleting the
# whole loop leaves that literal untouched and the old assertion still
# passed — at which point anch_name is ALWAYS empty, every current-row save
# silently falls through to the direct-write path, and the CLI save path
# this recipe is supposed to take when it DOES match a catalog row becomes
# dead code with nothing to notice. Task 8 depends on this mechanism.
#
# Exercise the REAL lookup, the way __t7_reload_compose exercises the real
# __tcz_thp_reload: extract just the reverse-lookup block (bounded by its
# own comment through the for-loop's own closing `end` — NOT __tcz_thp_init's
# outer `end`, four columns further left) and eval it in a throwaway wrapper
# that seeds theme/tlspan/tpeakc/tpeakpos/tarr directly, standing in for what
# the fish -c universal read above this block would have left there. No
# universal-store or subprocess dependency, so this is fast and hermetic.
set -g ANCHLOOKUP7 (awk '/# Freeze the anchor from the values just read/,/^        end$/' $catfile | string collect)
t "anchor lookup extraction is non-empty" 1 (test -n "$ANCHLOOKUP7"; and echo 1; or echo 0)
t "anchor lookup extraction stopped at the for-loop's own end (did not swallow __tcz_thp_init's closing end)" 0 (string match -ra 'function __tcz_thp_reload' -- "$ANCHLOOKUP7" | count)
function __t7_anchlookup --argument-names theme tlspan tpeakc tpeakpos tarr --description 'eval the REAL anchor reverse-lookup block from __tcz_thp_init against caller-supplied recipe fields; returns the resolved $anch_name.'
    eval $ANCHLOOKUP7
    echo $anch_name
end
# "mono deep" is the catalog row for mono|0.55|0.11|0.50|deep — verified
# directly against the shipped __tmux_lives_theme_catalog_v6, not assumed;
# also the exact default recipe __tcz_theme_picker's own locals fall back to
# when nothing is persisted, so this is a real, reachable case, not a
# hand-picked edge value.
t "anchor lookup resolves a persisted catalog recipe to its name" 'mono deep' (__t7_anchlookup mono 0.55 0.11 0.50 deep)
# "nonexistent" is not one of the six real arrangement names
# (__tmux_lives_theme_arrangements: deep/bright/centre/split/stack/accent),
# so no catalog row can match regardless of the other four fields — this is
# exactly Task 8's rolled-theme case.
t "anchor lookup resolves a non-catalog recipe to empty" '' (__t7_anchlookup mono 0.55 0.11 0.50 nonexistent)
# the anchor's OWN palette-build call must also carry the v6 signature (seed
# mode lspan peakc peakpos arrangement) — the same v3-breakage Task 1 fixed
# for the main list, now grown from 5 to 6 args (place+mode+phase replaced by
# lspan+peakc+peakpos+arrangement). Checked against the full $pbody since
# this exact call text is unique to __tcz_thp_reanchor.
t "anchor render call is 6-arg (lspan+peakc+peakpos+arrangement, drops phase)" 1 (string match -q '*__tmux_lives_theme_render_cached $seed $anch_theme $anch_lspan $anch_peakc $anch_peakpos $anch_arr)*' -- "$pbody"; and echo 1; or echo 0)

# --- mono-only picker toggle (Task 2): the universal defaults OFF when unset
# ---------------------------------------------------------------------------
# Exercise the REAL parsing block from __tcz_thp_init, the same way
# __t7_anchlookup exercises the real anchor reverse-lookup right above: no
# universal-store or subprocess dependency, so this is fast and hermetic —
# a synthetic $init array stands in for what the fish -c universal read
# above this block would have left there.
set -g INITMONO2 (awk '/# mono-only toggle \(Task 2\): read like order above/,/test "\$initmono" = 1; and set mono_only 1/' $catfile | string collect)
t "init-mono extraction is non-empty" 1 (test -n "$INITMONO2"; and echo 1; or echo 0)
function __t2_initmono --argument-names field9 --description 'eval the REAL mono-only parsing block from __tcz_thp_init against a synthetic $init array of 8 fields plus <field9> (the tmux_lives_theme_mono_only read). An empty <field9> leaves $init at 8 elements -- simulating a pre-Task-2 install with no universal to read at all, not merely an empty one -- exactly the "count $init -ge 9" guard exists to handle. Returns the resolved $mono_only.'
    set -l init a b c d e f g catalog
    test -n "$field9"; and set -a init $field9
    eval $INITMONO2
    echo $mono_only
end
t "init-mono: field absent (pre-Task-2 install) defaults OFF" 0 (__t2_initmono '')
t "init-mono: field present, value 1, turns ON" 1 (__t2_initmono 1)
t "init-mono: field present, value 0, stays OFF" 0 (__t2_initmono 0)
t "init-mono: field present, garbage value, stays OFF (unrecognised defaults off, same as order)" 0 (__t2_initmono garbage)

# picker current-zone + legend-grid refinement, Task 1: the two fixed-pitch
# __tcz_legend_row calls (was 2, itself "was 3" before the gallery rewrite)
# are folded into ONE __tcz_thp_leg 3-col grid call — see the dedicated
# section below for the row-count/content coverage that replaces this.
# picker-legibility-autoapply Task 4: the footer is now built via TWO
# __tcz_thp_leg calls, branched on $editing (idle/editing) — this block used
# to assume a single call. Isolate the idle-branch line (the only one that
# still names more/shake/place/mode) via a marker unique to it, so the rest
# of this block keeps testing exactly what it always tested; the editing
# branch's own content is asserted against the rendered frame further down
# (LEGI/LEGE).
set -l leglinesall (string match -ra -- "__tcz_thp_leg .*" $pbody)
t "legend is built via two __tcz_thp_leg calls (idle/editing)" 2 (count $leglinesall)
# Isolate via `roll` rather than the old `shake` marker (itself a replacement
# for an even older `more` marker — see the retired comment this one
# replaces): Task 8 renamed the idle branch's `z` pair from shake to roll,
# so `shake` no longer appears anywhere in the idle line. `roll` is unique to
# the idle branch (absent from editing's — the editing legend never mentions
# rolling at all).
set -l leglines (string match -r -- '.*roll.*' $leglinesall)
t "idle legend line isolated for the checks below" 1 (count $leglines)
# Gallery rewrite Task 4: place/mode are no longer knobs, so the legend no
# longer names them (m was repurposed to expand, then Task 7 flipped the
# default to open expanded and repurposed m again, to collapse — see
# "legend names curated").
t "legend drops place" 0 (string match -q '*place*' -- $leglines; and echo 1; or echo 0)
t "legend drops mode"  0 (string match -q '*mode*'  -- $leglines; and echo 1; or echo 0)
t "legend names curated" 1 (string match -q '*curated*' -- $leglines; and echo 1; or echo 0)
t "legend names roll (task 8, was shake)" 1 (string match -q '*roll*' -- $leglines; and echo 1; or echo 0)
t "legend drops contrast"  0 (string match -qr 'contrast' -- $leglines; and echo 1; or echo 0)
t "legend drops vividness" 0 (string match -qr 'vivid'    -- $leglines; and echo 1; or echo 0)
# brief's literal guard: no __tcz_legend_row call anywhere in the categorizer
# still names the retired rotate knob (this scope is whole-file, but genuine:
# before this task exactly one legend_row call names "rotate").
t "legend drops rotate" 0 (string match -qr 'rotate' -- (awk '/__tcz_legend_row/' $catfile | string collect); and echo 1; or echo 0)

# --- picker v4 — 26-row windowed frame, key-map + dead-knob guards ---
set -l catsrc (cat $catfile | string collect)
t "guard: no theme_polarity in categorizer" 0 (string match -q '*tmux_lives_theme_polarity*' -- "$catsrc"; and echo 1; or echo 0)
t "guard: no theme_range in categorizer" 0 (string match -q '*tmux_lives_theme_range*' -- "$catsrc"; and echo 1; or echo 0)
# Gallery picker rewrite, Task 5: the fixed 6-relationship-row list (Tasks
# 1-4 predecessor) became a WINDOWED WIN=8 scheme list, so the frame grew
# 22->24 rows. Picker current-zone + legend-grid refinement, Task 3
# (2026-07-25): the current zone gained its own `├─ current ─┤` zsep (+1)
# and the legend grid grew 2->3 rows (+1), so the frame grew AGAIN 24->26 —
# the emitted-row count was recounted directly off the draw loop's
# `set -a lines` call sites. 2026-07-29: seed+phase moved from two stacked
# kv pairs onto ONE space-between row pair, freeing 2 static rows, which
# went to the WINDOW rather than shrinking the frame (the catalog had just
# grown 28->37, later re-weeded to 35 — see the mono-slate dedup fix). So
# the split was 15 static (chrome/off/current-zsep/anchor/legend×3) +
# WIN=11 scheme rows = 26 — SAME total, CONSTANT across the 14-vs-35
# catalog size. The exact-height contract (rows 1..-2 with \n,
# last without) demands -h == emitted; 27/24/22/20 are stale everywhere.
# picker-seed-section Task 1 (2026-08-07): 26 was a FIXED number, which
# cannot survive a shorter client (a popup taller than the client refuses to
# open on 3.3a). -h is now a percentage and WIN is derived from the popup's
# own reported size at open time — see the WINSRC block below, which pins
# the discriminators for that change. 26/27/24/22/20 are now ALL stale.
t "picker popup: no stale 52x26 anywhere" 0 (string match -q '*-w 52 -h 26*' -- "$catsrc"; and echo 1; or echo 0)
t "picker popup: no stale 52x27 anywhere" 0 (string match -q '*-w 52 -h 27*' -- "$catsrc"; and echo 1; or echo 0)
t "picker popup: no stale 52x24 anywhere" 0 (string match -q '*-w 52 -h 24*' -- "$catsrc"; and echo 1; or echo 0)
t "picker popup: no stale 52x22 anywhere" 0 (string match -q '*-w 52 -h 22*' -- "$catsrc"; and echo 1; or echo 0)
t "picker popup: no stale 52x20 anywhere" 0 (string match -q '*-w 52 -h 20*' -- "$catsrc"; and echo 1; or echo 0)
# "picker draw loop: WIN is 11" is retired here, not merely renamed: it pinned
# the OLD hardcoded literal as the CORRECT state, which is now the exact thing
# being removed. The WINSRC block immediately below is its replacement.

# --- Task 1: WIN is derived from the popup height ------------------------------
set -g WINSRC (awk '/^function __tcz_theme_picker/,/^end$/' $catfile | string collect)
t "picker body extraction is non-empty" 1 (test -n "$WINSRC"; and echo 1; or echo 0)
t "picker no longer hardcodes a window size" 0 (string match -ra 'set -l WIN 11' -- "$WINSRC" | count)
t "picker reads its own popup size" 1 (string match -qr 'stty size' -- "$WINSRC"; and echo 1; or echo 0)
t "no open site still pins 26 rows" 0 (grep -c -- '-w 52 -h 26' $catfile)

# --- picker-seed-section Task 2: preview and cancel emit the tab OSC directly ---
# Without this the tab lags the status bar by up to one status-interval (15s) in
# BOTH directions, so ESC appears not to restore. Force mode, not dedup: the dedup
# cache would suppress a restore that returns to an already-emitted value.
set -g PB2 (awk '/^function __tcz_theme_picker/,/^end$/' $catfile | string collect)
t "picker body extraction is non-empty" 1 (test -n "$PB2"; and echo 1; or echo 0)
t "picker emits the tab colour on preview/cancel" yes (string match -qr '__tcz_recolor' -- "$PB2"; and echo yes; or echo no)
t "picker's recolor calls are force, not dedup" 0 (string match -ra '__tcz_recolor[^\n]*dedup' -- "$PB2" | count)

# --- picker-seed-section Task 3: the seed zone ------------------------------------
# SUPERSEDED by picker-legibility-autoapply Task 3, immediately below: the FIXED
# 8-row design (both states padded to 8 so the scheme list never shifted) is what
# the user reviewed live and rejected in favor of a compact idle zone (more
# schemes on screen) and a roomy edit zone (real slider breathing room), accepting
# that the list moves when you press b. `seedzone exists` survives unchanged
# (a bare existence check); everything else here is replaced by the row-inventory
# tests below.
t "seedzone exists" 0 (functions -q __tcz_thp_seedzone; echo $status)

# --- picker-responsiveness-and-layout Task 6: the seed zone is 4 rows idle,
# 9 editing (up from 3/8 — the colour block itself grew 2 -> 3 rows so the
# hex could move off the block's right side and into its own centre) -------
set -g SZI (__tcz_thp_seedzone 50 '#5f772b' 123 0.47 0.078 0 1 95 119 43)
set -g SZE (__tcz_thp_seedzone 50 '#5f772b' 123 0.47 0.078 1 1 95 119 43)
t "seedzone idle is 4 rows" 4 (count $SZI)
t "seedzone editing is 9 rows" 9 (count $SZE)
for i in (seq 4)
    set -l v (__tcz_strip_sgr "$SZI[$i]")
    t "idle row $i is exactly 52 visible cols" 52 (string length --visible -- "$v")
end
for i in (seq 9)
    set -l v (__tcz_strip_sgr "$SZE[$i]")
    t "editing row $i is exactly 52 visible cols" 52 (string length --visible -- "$v")
end
# Rows 1-4 are identical between states: only the slider block appears.
t "rows 1-4 are identical in both states" 1 (test "$SZI[1]$SZI[2]$SZI[3]$SZI[4]" = "$SZE[1]$SZE[2]$SZE[3]$SZE[4]"; and echo 1; or echo 0)
t "idle shows the hex" 1 (string match -q '*5f772b*' -- (string join ' ' $SZI); and echo 1; or echo 0)
t "idle shows the readouts beside it" 1 (string match -q '*hue*' -- (string join ' ' $SZI); and echo 1; or echo 0)
t "the retired copy is gone" 0 (string match -ra 'rendered as-is' -- (string join ' ' $SZE) | count)
# The hex renders INSIDE the middle block row (row 3 of the zone), not beside
# it: stripped of SGR, it must be preceded by only the block's own left
# padding (<=3 cols of whitespace after the border), not by the whole 12-col
# block plus a gap the way the old (row 2) placement was.
set -g SZI3 (__tcz_strip_sgr "$SZI[3]")
t "seedzone: the hex sits inside the block" 1 (string match -qr '^.\s{0,3}#5f772b' -- "$SZI3"; and echo 1; or echo 0)

# --- Task 6 fix round (review I1): the placement check above passed
# unchanged through three real mutations that each broke the actual point of
# this task — a dropped contrast fg (m2: hex silently renders in the
# terminal's default foreground on the seed background, the exact
# unreadable-at-a-mid-tone-seed case this task exists to prevent), a
# flush-left hex (m5: centring destroyed), and a dropped $bg reassertion
# after the hex (m6: the block's right pad loses its fill, a visible notch).
# All three left the full categorize suite at 961 ok / 0 FAIL. These three
# groups pin each property directly, each mutation-proven below to fail
# against its corresponding assertion(s) and pass against the other two —
# not just "some assertion somewhere fails."
#
# (1) the fg itself: a dark and a light seed must each show __tmux_lives_
# contrast_fg's own SGR immediately before the hex text (not just present
# somewhere in the row), and the two must differ. #1a1a2e/#f0e6d2 are
# comfortably on opposite sides of contrast_fg's WCAG crossover (0.179),
# so this is not a near-boundary pick that could flip on a rounding change.
set -g SZDARK (__tcz_thp_seedzone 50 '#1a1a2e' 250 0.15 0.05 0 1 26 26 46)
set -g SZLIGHT (__tcz_thp_seedzone 50 '#f0e6d2' 60 0.90 0.05 0 1 240 230 210)
set -g SZDARKFG (string match -rg '\e\[38;2;([0-9]+;[0-9]+;[0-9]+)m#1a1a2e' -- "$SZDARK[3]")
set -g SZLIGHTFG (string match -rg '\e\[38;2;([0-9]+;[0-9]+;[0-9]+)m#f0e6d2' -- "$SZLIGHT[3]")
t "seedzone: dark-seed fg extraction is non-empty" 1 (test -n "$SZDARKFG"; and echo 1; or echo 0)
t "seedzone: light-seed fg extraction is non-empty" 1 (test -n "$SZLIGHTFG"; and echo 1; or echo 0)
t "seedzone: dark seed's hex fg is 245;245;245 (contrast_fg's light value)" "245;245;245" "$SZDARKFG"
t "seedzone: light seed's hex fg is 17;17;17 (contrast_fg's dark value)" "17;17;17" "$SZLIGHTFG"
t "seedzone: dark and light hex fg colours differ" 1 (test "$SZDARKFG" != "$SZLIGHTFG"; and echo 1; or echo 0)
# (2) exact centring: the 12-col block interior, char for char, not just
# "somewhere in 0-3 leading cols" the way the placement check above allows.
set -g SZI3BLOCK (string sub -s 2 -l 12 -- "$SZI3")
t "seedzone: the 12-col block interior is exactly 2sp + hex + 3sp (centred)" "  #5f772b   " "$SZI3BLOCK"
# (3) the block's own background is RE-asserted after the hex's reset, so
# the trailing pad stays filled rather than reverting to the terminal
# default — counted in the RAW (un-stripped) row since stripping SGR would
# make a filled and an unfilled trailing pad look identical.
t "seedzone: the block's own background is reasserted after the hex (no notch in the right pad)" 2 (count (string match -ra '48;2;95;119;43' -- "$SZI[3]"))

# Blank rows surround the slider group and none divides it.
set -g SZE5 (__tcz_strip_sgr "$SZE[5]"); set -g SZE9 (__tcz_strip_sgr "$SZE[9]")
t "row 5 is blank" 1 (string match -qr '^│ *│$' -- "$SZE5"; and echo 1; or echo 0)
t "row 9 is blank" 1 (string match -qr '^│ *│$' -- "$SZE9"; and echo 1; or echo 0)
t "rows 6-8 all carry a channel bar" 3 (count (string match -ra 'R|G|B' -- (string join \n $SZE[6..8])))
# The selected channel tracks chan.
set -g SZC2 (__tcz_thp_seedzone 50 '#5f772b' 123 0.47 0.078 1 2 95 119 43)
t "chan=1 marks row 6, not row 7" 1 (test "$SZE[6]" != "$SZC2[6]" -a "$SZE[7]" != "$SZC2[7]"; and echo 1; or echo 0)

# --- Task 3: the retired knobs are gone from the picker -------------------------
# Bounded to the picker body: these names legitimately survive nowhere else in
# this file, but an unbounded grep would also match unrelated prose.
set -g PBODY3 (awk '/^function __tcz_theme_picker/,/^end$/' $catfile | string collect)
t "picker: no vividness local"  0 (string match -ra 'set -l viv ' -- "$PBODY3" | count)
t "picker: no shape local"      0 (string match -ra 'set -l shape ' -- "$PBODY3" | count)
t "picker: no ease local"       0 (string match -ra 'set -l ease ' -- "$PBODY3" | count)
t "picker: no contrast local"   0 (string match -ra 'set -l contrast ' -- "$PBODY3" | count)
t "picker: no anch_viv"         0 (string match -ra 'anch_viv' -- "$PBODY3" | count)
# Positive counterpart: the palette calls must still EXIST, so the guards above
# cannot be satisfied by deleting the calls outright. picker-seed-section
# Task 6's third (case left/right's direct per-keystroke recompute) is gone
# again — drop-autoapply-debounce-seed Task 2 removed it, back to 2. Task 7
# (v6 recipes): the v5 palette function was replaced by __tmux_lives_theme_render,
# same two call sites (reload + reanchor). Task 8 review fix: a third site
# (case z, rendering the rolled recipe once per roll) — 2 -> 3.
# Whole-branch review I2: __tcz_thp_seedbatch's roll-rebuild loop adds a
# fourth, legitimate site (rebuilding rollpals/rollfgs/rolltabsfgs for a
# changed seed) — 3 -> 4.
t "picker: still has exactly 4 render calls" 4 (string match -ra '__tmux_lives_theme_render_cached ' -- "$PBODY3" | count)

# --- Task 7: seed screens — big swatch + shared legend ---
set -l sw (__tcz_thp_swatch '#485b3c' 134 0.45 0.054)
t "swatch emits 4 lines" 4 (count $sw)
t "swatch line1 carries bold hex" 1 (string match -q '*#485b3c*' -- (__tcz_strip_sgr "$sw[1]"); and echo 1; or echo 0)
t "swatch line2 readouts" 1 (string match -q '*hue 134° · L 0.45 · chroma 0.054*' -- (__tcz_strip_sgr "$sw[2]"); and echo 1; or echo 0)
t "swatch line3 copy" 1 (string match -q '*rendered as-is on the bar*' -- (__tcz_strip_sgr "$sw[3]"); and echo 1; or echo 0)
set -l swe (__tcz_thp_swatch '' '' '' '')
t "swatch non-hex still 4 lines" 4 (count $swe)
# the dead hue-only contract line is gone from the categorizer
set -l catsrc2 (cat $catfile | string collect)
t "guard: hue-only copy retired" 0 (string match -q '*only its HUE drives the theme*' -- "$catsrc2"; and echo 1; or echo 0)

# --- anchor row: static pins ---
set -l pk (functions __tcz_theme_picker | string collect)
# Task 7 (v6 recipes): the snapshot is now taken inside __tcz_thp_init (a
# --no-scope-shadowing function, so it reads "set anch_theme", not "set -l
# anch_theme"), and it saves by catalog NAME ($anch_name), not by the bare
# scheme ($anch_scheme, retired).
t "picker snapshots the anchor after init" 1 (string match -q '*set anch_theme $theme*' -- "$pk"; and echo 1; or echo 0)
t "picker anchor palette computed once at open" 1 (string match -q '*__tmux_lives_theme_render_cached $seed $anch_theme*' -- "$pk"; and echo 1; or echo 0)
t "picker cursor starts on the top scheme (sel 0)" 1 (string match -q '*set -l sel 0*' -- "$pk"; and echo 1; or echo 0)
t "picker anchor enter saves the snapshot" 1 (string match -q '*set apply $anch_name*' -- "$pk"; and echo 1; or echo 0)
# the apply_live preview form is now mode lspan peakc peakpos arrangement —
# anch_lspan/anch_peakc/anch_peakpos/anch_arr read the anchor's own persisted
# recipe fields (phase is retired outright, not merely dropped as a trailer).
t "picker anchor a-preview uses snapshot args" 1 (string match -q '*$anch_theme $anch_lspan $anch_peakc $anch_peakpos $anch_arr*' -- "$pk"; and echo 1; or echo 0)
t "thp_restore is gone" 0 (functions -q __tcz_thp_restore; and echo 1; or echo 0)
# picker-second-list Task 5: off and the current/anchor row moved into a
# SECOND list at the bottom (its own cursor, sel2, reached with ⇥ — see the
# "second list + ⇥ focus" section further down). Draw order within it is now
# current BEFORE off (was off then anchor, pre-Task-5) — the current row is
# the var $currow, and off keeps its old var name $offrow.
t "picker draws the second list: current before off" 1 (string match -qr '(?s)set -a lines \(__tcz_thp_ln "\$currow".*set -a lines \(__tcz_thp_ln "\$offrow"' -- "$pk"; and echo 1; or echo 0)
# one vismap call now — inside the step loop, so a multi-row jump reuses the SAME
# clamp as a single press (the current zone stays out of the ↑↓ walk).
t "picker up/down go through vismap" 1 (count (string match -ar '__tcz_thp_vismap \$sel \$n' -- "$pk"))
t "picker steps through vismap in a loop" 1 (string match -q '*for _i in (seq (math "abs($steps)"))*' -- "$pk"; and echo 1; or echo 0)
# picker-second-list Task 5: off and current/anchor left the ↑↓ order
# ENTIRELY — they are no longer sel values at all (n and n+1 respectively);
# they live on sel2, a separate list reached only via ⇥ (dispatch, tested in
# the "second list + ⇥ focus" section further down). vismap's down-clamp
# moved from n (off) to n-1 (the last scheme) — off is not a stop anymore.
# "vismap down clamps at n (off), not n+1" (a call with sel=10=n) is DELETED
# outright, not rewritten: sel=n is now simply an out-of-range input for this
# n=10 convention, and the concept it pinned — off as a walkable stop — no
# longer exists. The equivalent in-range coverage (n=5, both directions,
# every sel 0..n-1) lives in the "second list + ⇥ focus" section's
# "vismap never yields n" test.
t "vismap: down from last scheme stays (off left the walk)" 9 (__tcz_thp_vismap 9 10 down)
t "vismap: an out-of-range sel still clamps to n-1" 9 (__tcz_thp_vismap 11 10 down)
# up has NO upper clamp by design — it only ever decrements or floors at 0
# (see __tcz_thp_vismap's description) — so these two still return their
# pre-Task-5 values verbatim; only their framing ("current zone", "off") is
# retired, since sel=n/n+1 are no longer meaningful positions to begin with.
t "vismap: up decrements without an upper clamp" 10 (__tcz_thp_vismap 11 10 up)
t "vismap: up from n decrements to n-1" 9 (__tcz_thp_vismap 10 10 up)
t "vismap: up from scheme 0 stays" 0 (__tcz_thp_vismap 0 10 up)
t "vismap: plain moves work" 3 (__tcz_thp_vismap 2 10 down)

# --- Gallery picker rewrite, Task 4: preview-palette lookup + list marker go
# LINEAR (sel 0..n-1 scheme / n off / n+1 anchor), matching Task 3's vismap.
# Pre-Task-4 the lookup used the OLD numbering (sel 0 = anchor, 1..n =
# schemes 1-indexed, >n = off) and the marker compared row NAME to the
# anchor RELATIONSHIP — always false, since $toks holds catalog entry names
# ("ember glow") while $anch_scheme holds a relationship ("ember").
# Task 7 (v6 recipes): the marker now compares the full FIVE-field recipe
# ($anch_theme|$anch_lspan|$anch_peakc|$anch_peakpos|$anch_arr, phase gone).
t "marker compares the full recipe, not the name" 1 (string match -q '*test "$recipes[$idx]" = "$anch_theme|$anch_lspan|$anch_peakc|$anch_peakpos|$anch_arr"*' -- "$pk"; and echo 1; or echo 0)
t "marker no longer compares toks to anch_theme" 0 (string match -q '*test "$toks[$idx]" = "$anch_theme"*' -- "$pk"; and echo 1; or echo 0)
t "preview indexes pals at the captured sel+1" 1 (string match -q '*set -l pi (math $sel + 1)*set curpal $pals[$pi]*' -- "$pk"; and echo 1; or echo 0)
# picker-second-list Task 5 fix round: the preview lookup's off/current branch
# is no longer `test $sel -eq $n; or test -z "$anchpal"` (retired along with
# every other consumer of the linear sel range) — it now branches on
# `focus`/`sel2` like the rest of the second-list consumers (case a, case
# enter). Empty anchpal still falls through to the same legacy/off palette.
t "preview second-list branch checks sel2 and anchpal" 1 (string match -q '*test $sel2 -eq 0; and test -n "$anchpal"*' -- "$pk"; and echo 1; or echo 0)

set -l catsrc3 (cat $catfile | string collect)
# picker current-zone + legend-grid refinement, Task 3 (2026-07-25): 52x26 is
# now the CURRENT correct popup geometry (was a stale v3.1/Phase-2 value
# guarded against here pre-windowing) — the "no stale 52x24" guard above
# (picker v4 section) now plays that role for the value THIS task retires.

# --- Task 4: lit-first kv repaint before recompute ---
set -l pk3 (functions __tcz_theme_picker | string collect)
# The lit-first kv repaint is retired: its only callers were the ←→ phase arms.
t "no orphaned litkv definition" 0 (string match -q '*function __tcz_thp_litkv*' -- "$pk3"; and echo 1; or echo 0)
t "no orphaned litkv cleanup" 0 (string match -q '*functions -e __tcz_thp_litkv*' -- "$pk3"; and echo 1; or echo 0)
# the anchor used to keep the PERSISTED phase even though the picker pinned
# its working phase at 0 — otherwise confirming your own theme would
# silently zero it. RETIRED, not migrated: Task 7 (v6 recipes) drops phase
# outright — --phase errors on the CLI, __tmux_lives_theme_phase no longer
# exists, and the anchor's own five fields (lspan/peakc/peakpos/arrangement,
# already pinned above) carry no phase concept to lose. Confirm both the
# hidden-knob local and its persisted counterpart are gone, not merely
# unused.
t "picker: no phase local remains" 0 (string match -q '*set -l phase 0*' -- "$pk3"; and echo 1; or echo 0)
t "picker: no persisted_phase local remains" 0 (string match -q '*persisted_phase*' -- "$pk3"; and echo 1; or echo 0)

# --- v3.3 Task 2: preview decolor — claude renders in the windows-role fg,
# not the old static coral. ---
t "guard: preview coral gone" 0 (string match -q '*D97757*' -- (cat $catfile | string collect); and echo 1; or echo 0)
# staticcache: the rendering logic lives in __tcz_thp_preview_uncached now,
# not __tcz_thp_preview (the memoizing front) — but review M-4 caught that
# inspecting ONLY _uncached would let a stray "coral" reappear in the 8-line
# wrapper itself and go unseen. Concatenate both bodies: the coral-absence
# check still means what it says for either function, and the claude-segment
# substring search below is unaffected either way (it's a plain substring
# match, not an exact-body comparison, so the wrapper's own text can't hide
# or fake a match).
set -l pvbody (functions __tcz_thp_preview __tcz_thp_preview_uncached | string collect)
t "guard: preview no longer defines a coral var" 0 (string match -q '*coral*' -- "$pvbody"; and echo 1; or echo 0)
t "preview claude segment uses the windows-role fg" 1 (string match -q '*"$barbg $winfg""claude*' -- "$pvbody"; and echo 1; or echo 0)

# --- v3.3 Task 3: iTerm2 mirroring — detection + emission + wiring ---
set -g tmux_lives_fake_environ 'LC_TERMINAL=iTerm2'
t "client_terminal detects iTerm2" iterm2 (__tcz_client_terminal 4242)
t "is_shellfish false for iTerm2" 1 (__tcz_client_is_shellfish 4242; echo $status)
set -g tmux_lives_fake_environ 'LC_TERMINAL=ShellFish'
t "client_terminal detects ShellFish" shellfish (__tcz_client_terminal 4242)
t "is_shellfish wrapper still true" 0 (__tcz_client_is_shellfish 4242; echo $status)
set -g tmux_lives_fake_environ 'TERM=xterm-256color'
t "client_terminal other" other (__tcz_client_terminal 4242)
set -e tmux_lives_fake_environ
# emit_itermtab escape bytes (write to a temp file standing in for the tty)
set -l tf (mktemp)
__tcz_emit_itermtab $tf '#576733'
set -l want (printf '\e]6;1;bg;red;brightness;87\a\e]6;1;bg;green;brightness;103\a\e]6;1;bg;blue;brightness;51\a' | string escape)
t "itermtab triplet exact" "$want" (cat $tf | string escape)
__tcz_emit_itermtab $tf notahex
set -l wantr (printf '\e]6;1;bg;*;default\a' | string escape)
t "itermtab reset on non-hex" "$wantr" (cat $tf | string escape)
rm -f $tf
# wiring pins: each emission path has an iterm2 branch. The brief's sketched
# `(?s)function X.*iterm2.*^end` form does NOT match here — `(?s)` (DOTALL) lets
# `.` cross newlines but does NOT imply `(?m)` (MULTILINE), so `^end` still only
# anchors to the start of the WHOLE string, never to a mid-file line start; it
# never matches. Body-scoped via the suite's established `awk '/^function X/,/^end$/'`
# style instead (already used above for __tcz_theme_picker/__tcz_thp_reload).
set -l recolor_body (awk '/^function __tcz_recolor/,/^end$/' $catfile | string collect)
set -l onattach_body (awk '/^function __tcz_on_attach/,/^end$/' $catfile | string collect)
set -l retitle_body (awk '/^function __tcz_retitle/,/^end$/' $catfile | string collect)
t "recolor handles iterm2" 1 (string match -q '*iterm2*' -- "$recolor_body"; and echo 1; or echo 0)
t "on-attach handles iterm2" 1 (string match -q '*iterm2*' -- "$onattach_body"; and echo 1; or echo 0)
# retitle DROPPED its iterm2 branch on purpose (Fix 1, 2026-09): title
# emission is a generic OSC 0 escape and no longer gates on
# __tcz_client_terminal -- only the colour escapes in __tcz_recolor and
# __tcz_on_attach above stay terminal-specific. Inverted from expecting a
# branch (1) to expecting none (0).
t "retitle no longer terminal-gates (no iterm2 branch)" 0 (string match -q '*iterm2*' -- "$retitle_body"; and echo 1; or echo 0)

# --- picker current-zone + legend-grid refinement, Task 1: __tcz_thp_leg
# aligned legend grid (cross-row column widths). The bug this replaces: the
# old two-call __tcz_legend_row wiring computed each ROW's cell widths
# independently, so column 3 landed at a different x on every row. The new
# builder takes ALL <key,desc> pairs at once and sizes each column by the
# MAX width across every row, so descriptions line up regardless of which
# row's icon happens to be longer.
set -l L (__tcz_thp_leg 3 '↑↓' move '⇞⇟' page b seed  m more z shake c current  a apply '⏎' save esc close)
t "leg emits 3 rows" 3 (count $L)
set -l lp1 (__tcz_strip_sgr $L[1])
set -l lp2 (__tcz_strip_sgr $L[2])
set -l lp3 (__tcz_strip_sgr $L[3])
# Exact plain-text rows — the strongest cross-row-alignment gate: had any
# column's width been computed per-row instead of as the max over all rows,
# these literal strings would NOT match (concrete, hand/script-verified
# offsets, not derived from the implementation itself).
t "leg row1 exact text" ' ↑↓ move    ⇞⇟ page    b   seed   ' "$lp1"
t "leg row2 exact text" ' m  more    z  shake   c   current' "$lp2"
t "leg row3 exact text" ' a  apply   ⏎  save    esc close  ' "$lp3"
# Column-3 desc starts at the SAME visible offset (col 28) on every row —
# the defining cross-row-alignment property, checked directly by position.
t "leg col3 desc aligns row1" seed    (string sub -s 28 -l 4 -- "$lp1")
t "leg col3 desc aligns row2" current (string sub -s 28 -l 7 -- "$lp2")
t "leg col3 desc aligns row3" close   (string sub -s 28 -l 5 -- "$lp3")
# Column-1 and column-2 descs likewise align across rows (offsets 5 and 16).
t "leg col1 desc aligns row1" move  (string sub -s 5 -l 4 -- "$lp1")
t "leg col1 desc aligns row2" more  (string sub -s 5 -l 4 -- "$lp2")
t "leg col1 desc aligns row3" apply (string sub -s 5 -l 5 -- "$lp3")
t "leg col2 desc aligns row1" page (string sub -s 16 -l 4 -- "$lp1")
t "leg col2 desc aligns row2" shake (string sub -s 16 -l 5 -- "$lp2")
t "leg col2 desc aligns row3" save  (string sub -s 16 -l 4 -- "$lp3")
# icon<->desc gap is exactly 1 space, checked on an UNPADDED cell (col2,
# row1: key width 2 == keyw, desc width 5 == descw, so the single space
# between them is purely the separator, not incidental padding).
t "leg icon-desc gap is 1 space" '⇞⇟ page' (string sub -s 13 -l 7 -- "$lp1")
# each row fits inside the picker's IW (50)
t "leg row1 fits IW" 1 (test (string length --visible -- "$lp1") -le 50; and echo 1; or echo 0)
t "leg row2 fits IW" 1 (test (string length --visible -- "$lp2") -le 50; and echo 1; or echo 0)
t "leg row3 fits IW" 1 (test (string length --visible -- "$lp3") -le 50; and echo 1; or echo 0)
# colors sourced from the shared theme accessor (consistent with every other
# picker element) — key tan, desc muted
t "leg key colored" 1 (string match -q '*38;2;245;207;138*' -- "$L[1]"; and echo 1; or echo 0)
t "leg desc muted"  1 (string match -q '*38;2;154;138;114*' -- "$L[1]"; and echo 1; or echo 0)
# malformed input (odd pair count) guard: no output
t "leg guards odd pair count" 0 (count (__tcz_thp_leg 3 a b c))

# picker wiring: the footer is __tcz_thp_leg calls (editing 5 pairs at
# cols=3; idle 9 pairs at cols=3 — picker-legibility-autoapply Task 5
# briefly grew idle to 10 with A auto; drop-autoapply-debounce-seed Task 1
# removed that pair; legibility-floors-and-scheme-ordering Task 8 review grew
# idle to 10 again with o/order, this time widening cols 3 -> 4 so the row
# count does not move — see the call site's own comment for the arithmetic),
# not two fixed-pitch __tcz_legend_row calls — supersedes the pre-gallery-
# refinement assertions below that grepped for the old call pattern.
# picker-legibility-autoapply Task 4 split this into TWO calls branched on
# $editing; isolate the idle-branch one (the only one the checks below were
# ever about) the same way the $pbody block above does. The two calls no
# longer share a column count, so they are matched separately rather than by
# one shared pattern.
set -l pbody2 (functions __tcz_theme_picker | string collect)
set -l leggrid3 (string match -ra -- "__tcz_thp_leg 3 .*" $pbody2)
set -l leggrid4 (string match -ra -- "__tcz_thp_leg 4 .*" $pbody2)
t "picker legend is built via one 3-col call (editing) and one 4-col call (idle)" "1 1" (string join ' ' -- (count $leggrid3) (count $leggrid4))
# Isolate via `roll`, Task 8's replacement for the old `shake` marker (see
# the equivalent block above for the full history: more -> shake -> roll).
# roll only ever appears in the idle/browsing call, so this still uniquely
# isolates it now that idle is the 4-col call, not the 3-col one.
set -l leggrid (string match -r -- '.*roll.*' $leggrid4)
t "picker legend (idle branch) is a __tcz_thp_leg 4-col call" 1 (count $leggrid)
# scoped to the two RETIRED bottom-legend calls specifically (pitch 12/9) —
# NOT a whole-body absence check, since __tcz_theme_picker's inline seed
# screens (b/t) still legitimately call the shared __tcz_legend_row at
# pitch 14 (out of scope for this task; left untouched).
t "picker drops the old pitch-12 legend_row call" 0 (string match -q '*__tcz_legend_row 12*' -- "$pbody2"; and echo 1; or echo 0)
t "picker drops the old pitch-9 legend_row call"  0 (string match -q '*__tcz_legend_row 9*'  -- "$pbody2"; and echo 1; or echo 0)
t "picker seed-screen legend_row (pitch 14) untouched" 1 (string match -q '*__tcz_legend_row 14*' -- "$pbody2"; and echo 1; or echo 0)
t "picker legend names nav (up/down move)" 1 (string match -q '*↑↓*move*' -- "$leggrid"; and echo 1; or echo 0)
# picker-second-list Task 5: the c key is retired; the legend now advertises
# ⇥ for current/off (the second list), not a bare "current" reached by c.
t "picker legend names current/off (tab)" 1 (string match -q '*current/off*' -- "$leggrid"; and echo 1; or echo 0)
# picker-responsiveness-and-layout Task 7: m's label moved more -> curated
# (the picker now opens expanded; m collapses to the curated 14).
t "picker legend names curated"     1 (string match -q '*curated*' -- "$leggrid"; and echo 1; or echo 0)
t "picker legend names roll (task 8, was shake)" 1 (string match -q '*roll*' -- "$leggrid"; and echo 1; or echo 0)
t "picker legend still drops place" 0 (string match -q '*place*' -- "$leggrid"; and echo 1; or echo 0)
t "picker legend still drops mode"  0 (string match -q '*mode*'  -- "$leggrid"; and echo 1; or echo 0)

# --- picker current-zone + legend-grid refinement, Task 2: the ❯ list marker
# gated on phase as well as recipe. Superseded by picker-second-list Task 5
# for the jump-key/zsep coverage: the current zone is no longer a pinned
# sel-n+1 tail reached by pressing c — it is a row in a SECOND list, reached
# by ⇥, tested in the "second list + ⇥ focus" section further down (readkey's
# tab token, `focus`/`sel2`, `case tab`, the untitled zsep, "current/off" in
# the legend). ---
set -l pk2 (functions __tcz_theme_picker | string collect)
t "picker has case c (retired, superseded by tab)" 0 (string match -qr 'case c\b' -- "$pk2"; and echo 1; or echo 0)
# Task 8: the 2-way ternary became a 3-way cycle (list -> state -> roll ->
# list once a roll has happened this session, list -> state -> list before
# one has). The functional proof is behavioral — see the extended
# __t9_casetab tests in the "case tab is gated while editing" section
# further down — this stays a light structural check that the old ternary
# is genuinely gone and dispatch now runs through a switch.
t "tab no longer uses the old two-way ternary" 0 (string match -q '*test $focus = list; and set focus state; or set focus list*' -- (string replace -ra '\s+' ' ' -- "$pk2"); and echo 1; or echo 0)
t "tab dispatches via a switch on focus (list/state/roll)" 1 (string match -q '*switch $focus*' -- "$pk2"; and echo 1; or echo 0)
# Task 7 (v6 recipes): phase is retired outright, so the marker no longer
# gates on it separately — the full five-field recipe comparison (pinned
# above, "marker compares the full recipe, not the name") is now the WHOLE
# gate, not a recipe-plus-phase pair.
t "marker no longer gates on phase separately" 0 (string match -q '*test "$phase" = "$anch_phase"*' -- "$pk2"; and echo 1; or echo 0)
# the titled `├─ current ─┤` zsep is retired (the second list is untitled);
# in its place, the second list gets its OWN untitled zsep — count 2 total,
# the pre-existing blank separator before the legend plus this new one.
# NB: match PER LINE, not against the whole multi-line $pk2 — a glob match
# against the whole string returns the whole string as its one "match",
# which command substitution then re-splits on newlines, making `count`
# report the picker's total LINE count instead of the occurrence count.
t "second list gets its own untitled zsep" 2 (count (string match -- "*zsep \$IW ''*" -- (string split \n -- "$pk2")))
# named risk (task brief): __tcz_popup_readkey is SHARED with the session
# switcher, which is the landing loop in switch mode — its dispatch switch must
# have NO case c, so the token stays a harmless no-op there instead of
# accidentally doing something. readkey keeps mapping the 'c' byte to the
# token "c" (unused in the picker now).
set -l switcher_body (functions __tcz_landing | string collect)
t "switcher (the landing loop) body is non-empty" 1 (test -n "$switcher_body"; and echo 1; or echo 0)
t "switcher has no case c (readkey's c token is a safe no-op there)" 0 (string match -qr 'case c\b' -- "$switcher_body"; and echo 1; or echo 0)

# --- picker current-zone + legend-grid refinement, Task 3: geometry recount
# (26-row frame -- see the "picker v4 — 26-row windowed frame" section above
# for the -h/-w/WIN pins), the frame-encloses invariant, adjustments-zone
# alignment, and a consolidated pass over the dead-code/key guards the brief
# calls out (most already exist from Tasks 1-2 and the earlier gallery-
# rewrite cycle; this section is the single consolidated checkpoint).

# Frame-encloses: the current/anchor row and every legend row must be
# wrapped in __tcz_thp_ln (padded to IW + │...│-framed), same as every other
# content row -- and the bottom border (╰...╯) must be the LAST `set -a
# lines` emission in the draw loop (nothing appends after it).
# picker-second-list Task 5: the anchor row was renamed $currow (it lives in
# the second list now, alongside $offrow — also frame-enclosed, unchanged).
t "current row is frame-enclosed (thp_ln)" 1 (string match -q '*set -a lines (__tcz_thp_ln "$currow" $IW $BORDER $RST)*' -- "$pk2"; and echo 1; or echo 0)
t "off row is frame-enclosed (thp_ln)" 1 (string match -q '*set -a lines (__tcz_thp_ln "$offrow" $IW $BORDER $RST)*' -- "$pk2"; and echo 1; or echo 0)
# picker-legibility-autoapply Task 4: the __tcz_thp_leg call(s) now feed a
# $leglines var branched on $editing, rather than being wrapped in the for
# loop's own command substitution directly — match from the for loop that
# consumes $leglines through the thp_ln emission, not from __tcz_thp_leg
# itself (which the leggrid/leglines checks above already cover).
t "legend rows are frame-enclosed (thp_ln)" 1 (string match -qr '(?s)for lline in \$leglines.*set -a lines \(__tcz_thp_ln "\$lline" \$IW \$BORDER \$RST\)' -- "$pk2"; and echo 1; or echo 0)
set -l allsetlines (string match -ar 'set -a lines.*' -- "$pk2")
t "bottom border is the last emitted line" 1 (string match -q '*╰*' -- "$allsetlines[-1]"; and echo 1; or echo 0)

# --- configuration zone: seedrow flash affordance (RETIRED) ---
# This section used to unit-test __tcz_thp_seedrow directly — an uppercase
# "SEED" label beside its value, flashing when flagged. Per the "layout
# history" note just below, that design was already superseded by
# picker-seed-section Task 3's __tcz_thp_seedzone (lowercase 'seed'
# separator, no label on the readout row) — seedrow kept being unit-tested
# in isolation even though nothing in __tcz_theme_picker called it anymore.
# picker-legibility-autoapply Task 6 deletes the orphaned builder outright,
# which retires this block with it.

# ---------------------------------------------------------------------
# layout history: this section once checked a horizontal SEED-label+value
# row via source-text greps for 'configuration'/'SEED' — superseded by
# picker-seed-section Task 3's fixed 8-row __tcz_thp_seedzone (lowercase
# 'seed' separator, no label on the readout row). Those two checks moved to
# real content assertions against __t9_frame_text ("seed zone separator
# renders" / "seed hex renders in the zone", near that harness's own
# definition further down this file — see the note at the old inline-row
# site above for why they couldn't just be fixed in place).
# ---------------------------------------------------------------------
set -g PK (functions __tcz_theme_picker | string collect)
t "the old adjustments title is gone" 0 (string match -q '*adjustments*' -- "$PK"; and echo 1; or echo 0)
t "the two-row kv builder is gone"     0 (grep -c '__tcz_thp_kv' $catfile)
t "the spread builder is gone"         0 (grep -c '__tcz_thp_spread' $catfile)
# picker-seed-section Task 1: WIN is derived from the popup's own reported
# height, not a hardcoded literal — "scheme window is 11 rows" retired above
# (WINSRC block) in favor of this same fact, checked here via the $PK
# extraction mechanism instead of raw source text.
t "scheme window is no longer a hardcoded literal" 0 (string match -ra 'set -l WIN 11' -- "$PK" | count)
t "WIN is defined exactly once"        1 (count (string match -ra 'set -l WIN ' -- "$PK"))
t "no stale WIN 10"                    0 (string match -q '*set -l WIN 10*' -- "$PK"; and echo 1; or echo 0)

# ---------------------------------------------------------------------
# second list + ⇥ focus
# ---------------------------------------------------------------------
# readkey gains one token. Safe for the SHARED switcher (the landing loop in
# switch mode): its dispatch has no tab case and NO case '*', so an unlisted
# token is silently ignored there — the same argument that covered p/P/m/M and c.
t "readkey maps 0x09 to tab" 1 (string match -q '*case 09*tab*' -- (functions __tcz_popup_readkey | string collect); and echo 1; or echo 0)
set -g POPBODY (functions __tcz_landing | string collect)
t "switcher has no tab arm"   0 (string match -q '*case tab*' -- "$POPBODY"; and echo 1; or echo 0)
t "switcher still has no catch-all" 0 (string match -q "*case '*'*" -- "$POPBODY"; and echo 1; or echo 0)

# vismap now clamps to the SCHEME list only — off left it, so n is no longer a stop
t "vismap down stops at n-1" 4 (__tcz_thp_vismap 4 5 down)
t "vismap up stops at 0"     0 (__tcz_thp_vismap 0 5 up)
t "vismap walks normally"    3 (__tcz_thp_vismap 2 5 down)
t "vismap never yields n"    0 (set -l bad 0; for s in 0 1 2 3 4; for d in up down; test (__tcz_thp_vismap $s 5 $d) -ge 5; and set bad 1; end; end; echo $bad)

set -g PK2 (functions __tcz_theme_picker | string collect)
t "picker tracks focus"      1 (string match -q '*set -l focus list*' -- "$PK2"; and echo 1; or echo 0)
t "picker tracks sel2"       1 (string match -q '*set -l sel2 0*' -- "$PK2"; and echo 1; or echo 0)
t "picker has a tab arm"     1 (string match -q '*case tab*' -- "$PK2"; and echo 1; or echo 0)
## Brief's literal pattern here was '*case c*' — that ALSO matches "case cancel"
## (a substring, not a whole word), so it can never read 0 regardless of whether the
## "case c" arm exists — verified: `string match -q '*case c*' -- 'case cancel'`
## returns true. Fixed to the word-boundary regex the rest of this file already
## uses for the identical check (e.g. the consolidated guard below).
t "the c key is retired"     0 (string match -qr 'case c\b' -- "$PK2"; and echo 1; or echo 0)
t "legend offers current/off" 1 (string match -q '*current/off*' -- "$PK2"; and echo 1; or echo 0)
t "legend drops the c entry"  0 (string match -q '*c current*' -- "$PK2"; and echo 1; or echo 0)
# the schemes rule loses its subtitle and scroll counts
t "schemes rule is bare"      0 (string match -q '*near-seed*' -- "$PK2"; and echo 1; or echo 0)
t "no scroll-count marks"     0 (string match -q '*▲*' -- "$PK2"; and echo 1; or echo 0)
# the second list's rule is untitled
t "second list rule is untitled" 0 (string match -q "*__tcz_thp_zsep \$IW 'current'*" -- "$PK2"; and echo 1; or echo 0)
# no chevrons anywhere, and the retired switcher-yellow is gone with them
t "no chevron in the picker"  0 (count (string match -ra '❯' -- "$PK2"))
# Scoped to $PK2 (the picker's own body) this was VACUOUS: 38;5;179 never
# lived in __tcz_theme_picker at all — only in __tcz_thp_row/__tcz_thp_off_row
# (the off_row builder is already gone, checked above) — so it read 0 at the
# pre-branch commit too and could never have caught a regression. Re-scoped to
# the WHOLE FILE, minus the two functions allowed the same accent color
# (__tcz_popup_list_row's current-session yellow, __tcz_modal_legend's launcher
# accent) via awk range-deletion, so a reintroduction anywhere in the picker
# actually fails this.
set -l without179 (awk '
    /^function __tcz_popup_list_row/ {skip=1}
    /^function __tcz_modal_legend/ {skip=1}
    skip && /^end$/ {skip=0; next}
    !skip {print}
' $plugindir/functions/tmux-categorize.fish | string collect)
t "switcher-yellow retired (whole file, minus its two legitimate uses)" 0 (count (string match -ra '38;5;179' -- "$without179"))

# ---------------------------------------------------------------------
# fix round: the three consumers of the OLD linear sel range (preview
# palette lookup, case a, case enter) are rewired to branch on `focus`/
# `sel2` too — the movement rewiring alone left `sel == $n` and
# `sel == (math $n + 1)` UNREACHABLE, silently dead-ending the second list's
# preview/apply/save paths.
# ---------------------------------------------------------------------
set -g PK5 (functions __tcz_theme_picker | string collect)
# Bounded, not whole-body: a plain '*case a*focus = state*' / '*case enter*
# focus = state*' glob against the WHOLE $PK5 is VACUOUS — verified against
# the pre-fix body, both read "ok" there. Two reasons: (1) "case enter" occurs
# TWO times in this function's source (picker-legibility-autoapply Task 6
# deleted __tcz_thp_sliders' own "case enter" arm — a third occurrence,
# pre-deletion) — once in the real dispatch, once more in the nested
# `function ... end` DEFINITION earlier in the body (__tcz_thp_hexentry's
# seed-entry loop) — so a bare substring search can still latch onto the
# wrong one; (2) "focus = state" already
# appears earlier in the body regardless of whether case a/enter were ever
# fixed (the up/down dispatch and the second-list draw both have it). Bound
# to the region between "case a" and "case cancel" — both occur EXACTLY ONCE
# in this function (verified), so the region between them is unambiguously
# the real case-a/case-enter dispatch arms and nothing else.
set -l dispatch_tail (string match -r '(?s)case a\b.*?case cancel\b' -- "$PK5" | string collect)
t "apply branches on focus" 1 (string match -qr '(?s)case a\b.*?focus = state.*?case enter\b' -- "$dispatch_tail"; and echo 1; or echo 0)
t "save branches on focus"  1 (string match -qr '(?s)case enter\b.*?focus = state' -- "$dispatch_tail"; and echo 1; or echo 0)
t "off is reachable from the second list" 1 (string match -q '*set apply off*' -- "$dispatch_tail"; and echo 1; or echo 0)
# Same vacuity risk for the preview lookup: "curpal" and "focus = state" each
# recur elsewhere in the body too. "curpal" only spans the cursor-row-palette
# block itself — bound from its first assignment to the next statement after
# the block (`set -l ptoks`, unique, immediately follows it) instead.
set -l curpalblock (string match -r '(?s)set -l curpal .*?set -l ptoks' -- "$PK5" | string collect)
t "preview palette branches on focus" 1 (string match -q '*focus = state*' -- "$curpalblock"; and echo 1; or echo 0)
# no consumer may still read the retired sel range — this is the guard that would
# have caught all three sites at once
t "no surviving reads of the retired sel range" 0 (count (string match -ra 'sel -eq \$n|sel -eq \(math \$n \+ 1\)' -- "$PK5"))

# ---------------------------------------------------------------------
# `current` is a live-state readout, not a static label
# ---------------------------------------------------------------------
set -g PK3 (functions __tcz_theme_picker | string collect)
# previewed is three-valued: 0 none, 1 a LISTED scheme, 2 the current row.
# picker-legibility-autoapply Task 5 moved this whole apply-preview body OUT
# of case a and into __tcz_thp_apply_now (originally shared with the
# settle-timeout auto-apply so the two paths could not drift apart;
# drop-autoapply-debounce-seed Task 1 removed the auto-apply caller and
# kept apply_now, renamed, as case a's sole body) — case a is now a
# one-line call site and no longer contains any of this logic. Bound to the
# function's own body instead of the old case-a block.
set -l aabody (string match -r '(?s)function __tcz_thp_apply_now.*?\n    end' -- "$PK3" | string collect)
t "apply_now body extraction is non-empty" 1 (test -n "$aabody"; and echo 1; or echo 0)
# final review (M1): the only existing __tcz_recolor guard (further down this
# file) greps the WHOLE picker body, so it stays green even with all three
# calls inside THIS function deleted — case cancel's own __tcz_recolor call
# satisfies it regardless. Scoped to aabody instead of the whole picker body.
# tick-call-batching task 2 review fix: the literal `and __tcz_recolor
# "$tabhex"` shape this used to match moved OUT of apply_now entirely, into
# the shared __tcz_thp_apply_and_recolor helper (so the flush the fix needed
# lives in one place, not four) — apply_now's own body now only ever CALLS
# that helper, once per branch, so the guard is scoped to counting those
# call sites instead of the (now relocated) recolor shape. Still bound to
# `bare call, not the --description text` the same way the old guard was:
# a plain substring count would also match the function's own docstring,
# which names __tcz_thp_apply_and_recolor too.
# Task 8: a fourth branch (roll) joined current/off/scheme, each still one
# call to the shared helper. 3 -> 4.
t "apply_now calls __tcz_thp_apply_and_recolor once per branch (current/off/scheme/roll) — scoped to this function, not the whole picker body" 4 (count (string match -ar '^ +__tcz_thp_apply_and_recolor ' -- (string split \n -- "$aabody")))
# Bounded to the current-row branch alone (the sel2 -eq 0 arm) so a fix that
# flips the WRONG branch to previewed 2 can't pass by coincidence.
set -l currowblock (string match -r '(?ms)sel2 -eq 0\b.*?else\b' -- "$aabody" | string collect)
t "current-row preview sets previewed 2"           1 (string match -q '*set previewed 2*' -- "$currowblock"; and echo 1; or echo 0)
t "current-row preview no longer sets previewed 1" 0 (string match -q '*set previewed 1*' -- "$currowblock"; and echo 1; or echo 0)
# the off row, the listed-scheme branch and the roll branch (Task 8) all set
# previewed 1 — exactly three times across the whole function now that the
# current row moved to 2 (regression guard: the three OTHER sites must stay
# put).
set -l applyarm $aabody
t "off, listed-scheme and roll previews all stay at previewed 1" 3 (count (string match -ar 'set previewed 1' -- (string split \n -- "$applyarm")))
t "exactly one site sets previewed 2"                        1 (count (string match -ar 'set previewed 2' -- (string split \n -- "$applyarm")))
# islive is computed from previewed, not the Task 5 placeholder alone. A
# bare '*set -l islive*' (or even '*set -l islive 1*') substring already
# matches the placeholder by itself, both before AND after this fix — the
# real fix's init line is still literally "set -l islive 1", now followed
# by a narrowing test — so a plain substring check can never go RED here.
# Anchored instead to the actual adjacency: the init line immediately
# followed by the narrowing line.
t "islive is derived from previewed" 1 (string match -qr 'set -l islive 1\s*\n\s*test \$previewed -eq 1; and set islive 0' -- "$PK3"; and echo 1; or echo 0)
t "islive is false only for a listed preview" 1 (string match -q '*test $previewed -eq 1*islive 0*' -- "$PK3"; and echo 1; or echo 0)
# the revert on cancel must still fire for BOTH preview kinds
t "cancel reverts for any preview" 1 (string match -q '*test $previewed -ne 0*' -- "$PK3"; and echo 1; or echo 0)
# and the Task 5 placeholder — islive pinned to 1 with nothing computing it
# — is gone. Anchored to the OLD adjacency (the placeholder directly
# followed by the zsep call, nothing narrowing in between), which only the
# unfixed code exhibits — a bare '*set -l islive 1*' substring would still
# match the fixed code's own init line and could never go GREEN.
t "the islive placeholder is gone" 0 (string match -qr 'set -l islive 1\s*\n\s*set -a lines \(__tcz_thp_zsep' -- "$PK3"; and echo 1; or echo 0)

# Consolidated guards: case c retired (picker-second-list Task 5 — superseded
# by tab); the retired axis keys/functions stay gone; the titled current zsep
# is retired along with it (superseded by the second list's own untitled
# zsep + __tcz_thp_leg wiring, both in place); vismap never hands back n (off
# left the walk entirely, not just n+1); the palette call-site count is back
# to 2 (picker-seed-section Task 6's direct per-keystroke call in case
# left/right is gone again — drop-autoapply-debounce-seed Task 2; arity is
# pinned separately by the per-call arg-count loop at ~line 1654).
t "consolidated guard: case c retired (superseded by tab)" 0 (string match -qr 'case c\b' -- "$pk2"; and echo 1; or echo 0)
t "consolidated guard: no case p (retired)"  0 (string match -qr 'case p\b' -- "$pk2"; and echo 1; or echo 0)
t "consolidated guard: no theme_ring"        0 (string match -q '*__tmux_lives_theme_ring*' -- "$pk2"; and echo 1; or echo 0)
t "consolidated guard: no rotpal"            0 (string match -q '*__tcz_thp_rotpal*' -- "$pk2"; and echo 1; or echo 0)
t "consolidated guard: no --rotate flag"     0 (string match -q '*--rotate*' -- "$pk2"; and echo 1; or echo 0)
t "consolidated guard: titled current zsep retired" 0 (string match -q "*__tcz_thp_zsep \$IW 'current'*" -- "$pk2"; and echo 1; or echo 0)
t "consolidated guard: uses __tcz_thp_leg"   1 (string match -q '*__tcz_thp_leg 3*' -- "$pk2"; and echo 1; or echo 0)
t "consolidated guard: vismap never yields n (off left the walk)" 1 (test (__tcz_thp_vismap 10 10 down) -eq 9; and test (__tcz_thp_vismap 11 10 down) -eq 9; and echo 1; or echo 0)
# Task 7 (v6 recipes): the v5 palette function -> __tmux_lives_theme_render.
# Task 8 review fix: case z's new once-per-roll render joins reload+reanchor. 2 -> 3.
# Whole-branch review I2: __tcz_thp_seedbatch's roll-rebuild loop adds a
# FOURTH, legitimate site — rebuilding rollpals/rollfgs/rolltabsfgs for a
# changed seed needs its own render call, same as the scheme strips
# (__tcz_thp_reload) and the current-row anchor (__tcz_thp_reanchor) each do.
# 3 -> 4.
t "consolidated guard: exactly 4 render call sites" 4 (count (string match -ar '.*__tmux_lives_theme_render_cached \$.*' -- (string split \n -- "$pk2")))

# ---------------------------------------------------------------------
# Esc restores the seed: the seed screens are preview-only, ⏎ commits
# ---------------------------------------------------------------------
# The RGB-slider and typed-hex screens used to commit immediately via the
# CLI colour setter, which writes the universal, re-renders the fragment and
# applies live — so Esc had nothing to restore to, and since every role
# derives from the seed, the whole scheme looked unrestored too even with
# its own universals intact. Now the screens only mutate the in-picker
# $seed var and reload the in-process preview; ⏎ at the top level commits,
# and cancel restores both the theme AND the seed.
set -l catfile $plugindir/functions/tmux-categorize.fish
set -g SLB (functions __tcz_theme_picker | string collect)
# the anchor snapshot carries the seed so cancel can restore it
t "anchor snapshot captures the seed" 1 (string match -q '*set -l anch_seed $seed*' -- "$SLB"; and echo 1; or echo 0)
# tick-call-batching task 2 review fix: the live-preview shadow, all three
# case-a call sites' shared shadow, and cancel's restore-by-shadow all moved
# OUT of __tcz_theme_picker's own body ($SLB, still used above/below for
# other checks) into the shared top-level helper __tcz_thp_apply_and_recolor
# — extracted fresh from source, since $SLB no longer contains any of this.
set -l aarbody2 (awk '/^function __tcz_thp_apply_and_recolor/,/^end$/' $catfile | string collect)
# live preview shadows the universal in the child rather than writing it
t "preview shadows the seed in the child" 1 (string match -q '*set -g tmux_lives_bar_color*' -- "$aarbody2"; and echo 1; or echo 0)
# The old "three case-a sites each shadow" count doesn't translate directly:
# there is now exactly ONE shadow site (the helper just checked above),
# shared by three call sites in apply_now — already pinned above by "apply_now
# calls __tcz_thp_apply_and_recolor once per branch", 3. Both halves of the
# original guarantee (one shadow mechanism; three branches wired to it) are
# still each pinned, just against the two functions separately now.
set -l cancelblock (string match -r '(?ms)^ *case cancel$.*?^ *end$' -- "$SLB" | string collect)
t "cancel restores by shadowing the anchor seed" 1 (string match -q '*__tcz_thp_apply_and_recolor "$anch_seed"*' -- "$cancelblock"; and echo 1; or echo 0)
# saving commits the seed — exactly once, in the EXIT path, never in a seed
# screen. awk scopes the seed screen out first (a NESTED function indented 4
# spaces — verified non-empty below rather than trusted blind); the commit
# call must survive only outside it.
#
# picker-legibility-autoapply Task 6: this used to scope out BOTH seed
# screens via two awk ranges concatenated in one command substitution
# (sliders' range first, unpiped; hexentry's range second, piped through
# `string collect`) — SEEDSCREENS, plural. Deleting __tcz_thp_sliders makes
# its awk range match nothing, so left as it was the variable would have
# silently shrunk to the hexentry body alone: still non-empty (the
# "extraction is non-empty" guard below cannot see a range that starts
# matching zero lines instead of failing outright), and the "no setup-color
# commit" guard would keep passing for a reason that no longer has anything
# to do with sliders. Rather than let coverage quietly halve under an
# unchanged name, this is re-scoped to hexentry only (the one seed screen
# left) and renamed singular to say so honestly.
set -g SEEDSCREEN (awk '/^    function __tcz_thp_hexentry/,/^    end$/' $catfile | string collect)
t "seed-screen extraction is non-empty (hexentry)" 1 (test (string length -- "$SEEDSCREEN") -gt 0; and echo 1; or echo 0)
t "no setup-color commit inside the seed screen" 0 (count (string match -ra 'setup color' -- "$SEEDSCREEN"))
# NB the brief's whole-body version of this check ("seed screens do not run
# setup color", asserted 0 against $SLB rather than $SEEDSCREEN) is
# self-contradictory with the very next test below once the exit-path commit
# exists — $SLB legitimately contains exactly one "setup color" after this
# fix, not zero. Dropped in favor of the two SEEDSCREEN-scoped checks above,
# which is what it actually meant to test.
t "exactly one setup-color commit in the whole picker" 1 (count (string match -ra 'setup color' -- "$SLB"))
t "the commit is guarded on a changed seed" 1 (string match -q '*"$seed" != "$anch_seed"*' -- "$SLB"; and echo 1; or echo 0)

# ---------------------------------------------------------------------
# review finding 2: anchpal (the `current` row's own palette) was computed
# ONCE, before the loop, from whatever seed the picker opened with. Every
# SCHEME row already re-derives from $seed via __tcz_thp_reload; the current
# row's band did not — its band, and the top preview/tab chip whenever the
# cursor sat on it, kept rendering the OLD seed after a seed preview even
# though `a`/`⏎` had already moved on to the new one. __tcz_thp_reanchor
# factors this out so it can run again anywhere $seed changes.
# ---------------------------------------------------------------------
t "reanchor function exists" 1 (string match -q '*function __tcz_thp_reanchor*' -- "$SLB"; and echo 1; or echo 0)
t "reanchor runs once at open, right after its own definition" 1 (string match -qr '(?s)function __tcz_thp_reanchor.*?\n    end\n    __tcz_thp_reanchor\n' -- "$SLB"; and echo 1; or echo 0)
# picker-legibility-autoapply Task 6: the pre-existing "2" here was NOT "one
# match per screen" the way the old name implied — verified directly. The
# consuming pattern (reload, a literal embedded \n, then reanchor) makes
# each match itself span two lines; `count` on a captured `string match`
# doesn't count matches, it counts LINES in the captured output (fish's
# command substitution splits on newlines), so hexentry's one real pairing
# was already being counted as 2 on its own — and sliders' own identical
# pairing counted as 0, because the old $SEEDSCREENS concatenated sliders'
# half WITHOUT `string collect`, leaving it a list of individual lines with
# no embedded newline for a multi-line pattern to span. Two independent
# quirks landing on the same number by coincidence. Rewritten with a
# zero-width lookahead (matching the gap-less-drain guard's own technique
# above) so the match text stays single-line and `count` means what it
# says: exactly the one real pairing hexentry has.
# Whole-branch review I2: the seed screen's own reload+reanchor pair moved
# into a shared __tcz_thp_seedbatch (also called from case a and case
# enter-while-editing, so a rolled recipe rebuilds in lockstep with the seed
# everywhere it can change) -- the adjacency this test is actually about no
# longer lives textually inside $SEEDSCREEN at all. Split into the two
# things that together prove the same invariant: hexentry calls seedbatch,
# and seedbatch itself (checked once, not once per call site) reanchors
# immediately after reload.
t "the seed screen calls seedbatch" 1 (string match -ar '(?m)^\s*__tcz_thp_seedbatch\s*$' -- "$SEEDSCREEN" | count)
set -g SEEDBATCHBODY (awk '/^    function __tcz_thp_seedbatch/,/^    end$/' $catfile | string collect)
t "seedbatch body extraction is non-empty" 1 (test -n "$SEEDBATCHBODY"; and echo 1; or echo 0)
t "seedbatch reanchors immediately after reload" 1 (count (string match -ar '__tcz_thp_reload(?=\n\s*__tcz_thp_reanchor)' -- "$SEEDBATCHBODY"))
t "reanchor is erased on exit like its seed-screen siblings" 1 (string match -q '*functions -e __tcz_thp_reanchor*' -- "$SLB"; and echo 1; or echo 0)

# ---------------------------------------------------------------------
# held ↑↓ rate-limits with DISCARD, it does not accumulate
# ---------------------------------------------------------------------
set -g DRAIN (string match -r '(?s)case up down pgup pgdn.*?case tab' -- (functions __tcz_theme_picker | string collect))
t "the drain arm was found" 1 (test -n "$DRAIN"; and echo 1; or echo 0)
# a queued up/down must NOT add to steps — that is the accumulate-and-jump bug
t "queued arrows do not accumulate" 0 (count (string match -ra 'case up;   set steps \(math "\$steps - 1"\)' -- "$DRAIN"))
# a queued up/down must not RE-ARM the drain's ~100ms poll either — the loop
# only exits on a poll TIMEOUT, so escalating here (the pre-fix "case up
# down; set gap 1") meant a held key never redrew at all until release.
# Superseded/deduplicated the old "queued arrows are swallowed" test, which
# pinned the same literal this one now pins the absence of, at a different
# scope than the whole-body "picker drain: arrows do not escalate, pages do".
t "queued arrows do not escalate the gap" 0 (string match -q '*case up down; set gap 1*' -- "$DRAIN"; and echo 1; or echo 0)
# ...and the page arms still do — losing this would silently regress Task 8's
# page-coalescing property ("pages still coalesce" just below).
t "page arms still escalate the gap" 2 (count (string match -ar 'set gap 1' -- "$DRAIN"))
# pages DO still coalesce — they are discrete and not autorepeated
t "pages still coalesce" 1 (string match -q '*case pgup;*steps*WIN*' -- "$DRAIN"; and echo 1; or echo 0)
# the drain-hang guard must survive: readkey's CSI branch leaves the tty BLOCKING
t "drain re-asserts non-blocking inside the loop" 1 (string match -q '*while true*stty min 0 time $gap*' -- "$DRAIN"; and echo 1; or echo 0)
t "drain restores blocking on exit" 1 (string match -q '*stty min 1 time 0*' -- "$DRAIN"; and echo 1; or echo 0)

# ---------------------------------------------------------------------
# Task 9 — prove the frame is exactly 26 rows, in every state, DIRECTLY.
#
# The brief's own Step 1 gave five grep-style assertions (WIN==11,
# __tcz_thp_leg 3-col, "two untitled rules", popup height ==26, no stale
# height). Checked each against the current tree before trusting it (the
# coordinator flagged four earlier waves of defective assertions on this
# branch). All five are individually CORRECT, but four of the five DUPLICATE
# tests Tasks 4-6 already shipped: "scheme window is 11 rows" (WIN==11),
# "picker legend (idle branch) is a __tcz_thp_leg 3-col call" (the legend-cols
# check), "second list gets its own untitled zsep" (the two-untitled-rules
# count), and "picker popup is 52x26 (modal open site)" (the height check) —
# all above in this file. Re-adding them under new names would be bloat with
# no new discriminating power, so only the genuine strengthening is kept: a
# single broad regex over stale heights 10-19/20-25/27-29, which the four
# existing discrete 27/24/22/20 literals above do not cover (e.g. 21/23/25/
# 28/29/10-19).
# picker-seed-section Task 1: -h is now a percentage everywhere, so EVERY
# fixed 2-digit -h literal 10-29 is stale, including 26 (deliberately
# excluded from the range above at the time it was still current).
set -l catsrc9 (cat $catfile | string collect)
t "frame: no stale popup heights (broad)" 0 (count (string match -ra '\-w 52 \-h (2[0-9]|1[0-9])' -- "$catsrc9"))

# The actual Step-1 deliverable: a DIRECT count of what the draw loop emits,
# not indirect evidence (a `set -a lines` site count, or reading the WIN
# literal). Every __tcz_thp_* row builder the draw calls (ln/zsep/leg/row/
# staterow/window/tabstrip/preview/seedrow/cells/band) is a TOP-LEVEL
# function in this file, not nested inside __tcz_theme_picker — so the real
# per-iteration draw block (from the cursor-row palette lookup through the
# bottom border) can be extracted VERBATIM from the live file and evaluated
# against real input state, with zero reimplementation of the row-building
# logic. `eval`, not `source`: fish's `source` opens its OWN local scope (a
# `set -l` inside a sourced file does not survive the source call returning
# — verified against a minimal repro), so `set -l lines` inside the
# extracted block would vanish before it could be counted; `eval` runs
# inline in the calling scope, which is what lets $lines survive.
set -g DRAWTEXT9 (awk '/set -l curpal/,/╰/' $catfile | string collect)
t "frame: draw-block extraction is non-empty" 1 (test -n "$DRAWTEXT9"; and echo 1; or echo 0)

# review finding 2: STATIC (the frame's static-row budget, "set -l STATIC 21")
# lives ABOVE the DRAWTEXT9 extraction range (it feeds WIN once, before the
# redraw loop DRAWTEXT9 is lifted from), so the harness restated its value as
# a bare literal instead of reading it — `grep STATIC tests/*.fish` finds it
# only in comments/docstrings. Mutation-proven: `set -l STATIC 20` in the real
# source left the whole categorize suite ALL PASS, while a real popup at that
# mutation overflows its own height by one row (the 2026-07-14
# top-border-scroll defect, exactly). Read the real value out of the function
# instead of restating it. The non-empty guard is mandatory: a missed
# extraction would silently make WIN — and every frame assertion below —
# garbage rather than merely wrong.
#
# picker-legibility-autoapply Task 3: the seed zone (3 rows idle, 8 editing —
# see __tcz_thp_seedzone above) makes the static budget MODE-DEPENDENT, so a
# single STATIC no longer describes the source. Extended from one extraction
# to two rather than rebuilt: the mechanism (read the real declaration out of
# the function, guard it non-empty, derive WIN from it inside
# __t9_frame_rows) is unchanged. picker-responsiveness-and-layout Task 6 grew
# the seed zone by one more row (3 -> 4 idle, 8 -> 9 editing — the colour
# block itself grew 2 -> 3 rows so the hex could move off the block's right
# side and into its own centre), moving STATIC_IDLE 16 -> 17 and STATIC_EDIT
# 21 -> 22 again — same numbers Task 5 briefly used, for an unrelated reason.
set -g STATIC9I (string match -rg 'set -l STATIC_IDLE (\d+)' -- "$SLB")
set -g STATIC9E (string match -rg 'set -l STATIC_EDIT (\d+)' -- "$SLB")
t "STATIC_IDLE extraction is non-empty" 1 (test -n "$STATIC9I"; and echo 1; or echo 0)
t "STATIC_EDIT extraction is non-empty" 1 (test -n "$STATIC9E"; and echo 1; or echo 0)
t "idle static is 17" 17 "$STATIC9I"
t "editing static is 22" 22 "$STATIC9E"

# Entering edit mode costs 5 window rows. A selection near the bottom of the
# expanded catalog must stay VISIBLE, and sel itself must not be moved to
# achieve it — the window scrolls, the cursor does not.
# window <sel> <total> <winsize> -> "<start> <count>"
set -g WI (string split ' ' -- (__tcz_thp_window 30 36 (math "52 - $STATIC9I")))
set -g WE (string split ' ' -- (__tcz_thp_window 30 36 (math "52 - $STATIC9E")))
t "idle window keeps sel=30 visible"    1 (test 30 -ge $WI[1] -a 30 -lt (math "$WI[1] + $WI[2]"); and echo 1; or echo 0)
t "editing window keeps sel=30 visible" 1 (test 30 -ge $WE[1] -a 30 -lt (math "$WE[1] + $WE[2]"); and echo 1; or echo 0)
t "the two windows differ (the zone really costs rows)" 1 (test "$WI[2]" != "$WE[2]"; and echo 1; or echo 0)

# --- picker-legibility-autoapply Task 3, review fix round: the open-time floor
# must guard BOTH modes, not just the one the picker opens in --------------
# Gating on STATIC_IDLE alone admits rows 19-20 (idle's WIN is comfortably >=3
# there), but pressing b immediately recomputes WIN against STATIC_EDIT and
# goes negative — the window and padding math both collapse and the frame
# overflows a 19- or 20-row popup, scrolling its own top border away. The
# real fix has to be read out of the source, not re-implemented: extract the
# real floor-check block (BEGIN/END floor-check) and eval it with rows/
# STATIC_IDLE/STATIC_EDIT seeded from the STATIC9I/STATIC9E extraction above,
# for real popup heights.
set -g FLOORBLOCK9 (string match -r '# BEGIN floor-check(.|\n)*?# END floor-check' -- "$SLB" | string collect)
t "floor-check extraction is non-empty" 1 (test -n "$FLOORBLOCK9"; and echo 1; or echo 0)
function __t9_floor --argument-names rows --description 'eval the REAL open-time floor-check block (BEGIN/END floor-check, extracted from __tcz_theme_picker) against the given popup height, with STATIC_IDLE/STATIC_EDIT seeded from the real STATIC9I/STATIC9E source extraction. saved is seeded empty (stty "" 2>/dev/null errors quietly to /dev/null — harmless, since only the admit/reject signal matters, not the terminal-restore side effect). The evald block itself is stdout-redirected to /dev/null so its own "window too short" printf (a real, intentional side effect of the reject path) does not leak into the captured result — only the echo below, OUTSIDE the redirected eval, is what the caller sees. Prints "admit" if the block falls through (the picker would open); prints nothing if it return 0s (the picker would refuse to open, exactly like the real too-short bail) — a bare `return` inside an evald block returns from the enclosing function, same as if it were written here directly.'
    set -l saved ''
    set -l STATIC_IDLE $STATIC9I
    set -l STATIC_EDIT $STATIC9E
    eval $FLOORBLOCK9 >/dev/null
    echo admit
end
# The direct discriminator: at rows 19/20/23 the OLD (STATIC_IDLE-only) gate
# admits, which is the bug — pressing b at those sizes then overflows.
# picker-legibility-autoapply Task 5 briefly moved STATIC_EDIT 21 -> 22 (the
# extra legend row for A auto), which moved the floor to rows 25.
# drop-autoapply-debounce-seed Task 1 removed that pair and put STATIC_EDIT
# back to 21, restoring the pre-Task-5 threshold: rows 24 (STATIC_EDIT + 3)
# was the admitted floor once more, one row lower than the Task-5 threshold.
# picker-responsiveness-and-layout Task 6 grows STATIC_EDIT 21 -> 22 again —
# same new number as Task 5's, but for an unrelated reason (a third
# seed-block row, not a legend pair) — moving the floor back to 25: rows 24
# now REJECTS (it used to be the admitted floor) and 25 is admitted instead.
t "floor: rows 19 is rejected (below STATIC_EDIT + 3)" '' (__t9_floor 19)
t "floor: rows 20 is rejected (below STATIC_EDIT + 3)" '' (__t9_floor 20)
t "floor: rows 23 is rejected (below STATIC_EDIT + 3)" '' (__t9_floor 23)
t "floor: rows 24 is rejected (below STATIC_EDIT + 3, Task 6 raised the floor 24 -> 25)" '' (__t9_floor 24)
t "floor: rows 25 is admitted (Task 6 raised the floor 24 -> 25)" admit (__t9_floor 25)

function __t9_frame_rows --argument-names focus sel2 n sel previewed anch_theme anchpal flashfield expanded ndefault rows editing chan notearg --description 'eval the REAL draw block against a given picker state; returns the row count it produced. flashfield is included for completeness (it guards color/timing of the read AFTER the draw, not row count) rather than because this range reads it today. expanded/ndefault used to feed the More Schemes headers virtual-row math; the legibility-floors-and-scheme-ordering plans Task 8 deleted the header and its +1 offset outright, so the draw block no longer reads either positional — both stay in this harnesss own signature only because dozens of existing callers still pass them, and passing them is now a no-op. picker-seed-section Task 1: rows is the popup height WIN is derived from; defaults to 26 (todays fixed size) when omitted, so every pre-Task-1 caller keeps pinning exactly what it always has. picker-legibility-autoapply Task 3: WIN = rows - STATIC_IDLE or STATIC_EDIT depending on <editing>, matching the real function, both read out of it rather than restated — see STATIC9I/STATIC9E above. review finding 3: editing/chan (default 0/1, idle/R) are the seed-zones own edit-mode state, passed positionally to __tcz_thp_seedzone inside DRAWTEXT9 — every pre-finding-3 caller omits them and gets the same idle default the real picker opens in, so nothing here drifts for them. final review (I1): notearg is a trailing addition — empty/omitted reproduces every earlier callers own hardcoded "a note" exactly — that lets a caller feed the draw blocks REAL note-row line (__tcz_thp_ln " $MUTED$note$RST" ...) an arbitrary string, to prove the I1 truncation fix structurally caps it rather than trusting todays wording to stay short.'
    # Task 1's row cache is keyed by index alone, and this harness reuses the
    # same indices across states with different synthetic palettes/selection —
    # clear it first so no state sees a row memoized by an earlier one.
    __tcz_thp_cacheclear
    set -l BORDER (__tcz_theme border)
    set -l BRAND (__tcz_theme brand)
    set -l KEY (__tcz_theme key)
    set -l MUTED (__tcz_theme muted)
    set -l SELBG (__tcz_theme sel-bg)
    set -l RST (__tcz_theme reset)
    set -l IW 50
    test -n "$rows"; or set rows 26
    test -n "$editing"; or set editing 0
    test -n "$chan"; or set chan 1
    set -l static9 $STATIC9I
    test "$editing" = 1; and set static9 $STATIC9E
    set -l WIN (math "$rows - $static9")
    set -l host somehost
    set -l chiptitle ''
    set -l note 'a note'
    test -n "$notearg"; and set note $notearg
    set -l seed '#5f772b'
    set -l seedfg '#f5f5f5'
    set -l legacy '#444444'
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    for i in (seq $n)
        set -a toks "scheme$i"
        set -a pals '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
        set -a fgs '#f5f5f5'
        set -a tabsfgs '#f5f5f5'
        set -a recipes 'mono|0.55|0.11|0.50|deep'
    end
    eval $DRAWTEXT9
    set -g __t9_last_lines $lines
    # picker-legibility-autoapply Task 4: leglines is the real draw block's own
    # legend-row array (set leglines (…) / set -a leglines … inside DRAWTEXT9,
    # branched on $editing) — exposed the same way $lines already is, so the
    # legend's padded row count can be asserted against what the real function
    # actually produced rather than a second, independent __tcz_thp_leg call.
    set -g __t9_last_leglines $leglines
    count $lines
end

function __t9_frame_text --description 'same eval as __t9_frame_rows, but returns the rendered rows so CONTENT can be asserted, not just the row count'
    __t9_frame_rows $argv >/dev/null
    printf '%s\n' $__t9_last_lines
end

# --- review I-1: a NO-CACHECLEAR draw harness, for two-frame walks -----------
# __t9_frame_rows clears the cache at the top of every call, which is correct
# for the isolation it was built for (many synthetic states reusing the same
# scheme-row INDICES) but also means it can never observe a STALE cache
# entry surviving from a previous redraw within the same reload-generation —
# exactly the failure mode of three of the six draw-block cache keys
# (__tcz_thp_preview/tabstrip's curidx, __tcz_thp_seedzone's seedkey, and
# __tcz_thp_leg's --cachekey= sentinel), none of which any existing
# single-frame assertion could catch: verified by mutating each call site in
# turn and confirming the full pre-I-1 suite (922 assertions) stayed ALL
# PASS. __t9_draw_nocc is __t9_frame_rows with that one line removed — same
# body otherwise, same STATIC9I/STATIC9E/DRAWTEXT9 sourcing, same
# $__t9_last_lines/$__t9_last_leglines side globals — plus a trailing
# <seedarg> (default #5f772b, matching every pre-I-1 callers hardcoded seed)
# so the seedkey guard can vary the colour a genuine channel drag would
# produce; every other positional keeps __t9_frame_rows own defaulting
# exactly.
function __t9_draw_nocc --argument-names focus sel2 n sel previewed anch_theme anchpal flashfield expanded ndefault rows editing chan notearg seedarg
    # review M-3: this local-scope setup is a SECOND, independent copy of
    # __t9_frame_rows's own (this one adds only <seedarg> and drops the
    # __tcz_thp_cacheclear call). Nothing ties them together — a future task
    # that adds a local the real draw block (DRAWTEXT9) reads must update
    # BOTH functions by hand, or this one silently evals against a stale
    # scope and gives a confidently-wrong reading with no signal.
    set -l BORDER (__tcz_theme border)
    set -l BRAND (__tcz_theme brand)
    set -l KEY (__tcz_theme key)
    set -l MUTED (__tcz_theme muted)
    set -l SELBG (__tcz_theme sel-bg)
    set -l RST (__tcz_theme reset)
    set -l IW 50
    test -n "$rows"; or set rows 26
    test -n "$editing"; or set editing 0
    test -n "$chan"; or set chan 1
    set -l static9 $STATIC9I
    test "$editing" = 1; and set static9 $STATIC9E
    set -l WIN (math "$rows - $static9")
    set -l host somehost
    set -l chiptitle ''
    set -l note 'a note'
    test -n "$notearg"; and set note $notearg
    set -l seed '#5f772b'
    test -n "$seedarg"; and set seed $seedarg
    set -l seedfg '#f5f5f5'
    set -l legacy '#444444'
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    for i in (seq $n)
        set -a toks "scheme$i"
        set -a pals '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
        set -a fgs '#f5f5f5'
        set -a tabsfgs '#f5f5f5'
        set -a recipes 'mono|0.55|0.11|0.50|deep'
    end
    eval $DRAWTEXT9
    set -g __t9_last_lines $lines
    set -g __t9_last_leglines $leglines
    count $lines
end
function __t9_draw_nocc_text --description 'same as __t9_frame_text, but via __t9_draw_nocc (no cacheclear) -- for I-1s two-frame walks'
    __t9_draw_nocc $argv >/dev/null
    printf '%s\n' $__t9_last_lines
end

set -l PAL9 '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'

# --- picker-seed-section Task 3 (review fix): the seed zone's RENDERED content --
# Two source-text greps further up this file used to stand in for this (the
# "zone renders seed inline" / "zone is titled configuration" / "SEED label
# and value share one row" checks) by matching the picker's SOURCE for the
# literal tokens 'configuration' and 'SEED'. That genuinely tracked the
# render before this task: the zone separator's label WAS 'configuration'
# and __tcz_thp_seedrow DID print a SEED label. picker-seed-section Task 3's
# __tcz_thp_seedzone wiring renders neither any more — the separator label
# is lowercase 'seed' and the readout row is a bare bold hex with no label —
# but both old literals happen to survive elsewhere in this function's own
# docstring/comments, so the old greps kept reporting ok against a render
# they no longer described. These assert the REAL draw block output
# (__t9_frame_text, the same eval-based harness the frame proof below uses)
# instead, and had to move here because that harness isn't defined until
# this point in the file. Seed value matches __t9_frame_rows's own fixed
# harness state ('#5f772b').
set -l seedframe (string join \n -- (__t9_frame_text list 0 14 0 0 mono "$PAL9" ''))
set -l seedframev (__tcz_strip_sgr "$seedframe")
t "seed zone separator renders" yes (string match -q '*├─ seed*' -- "$seedframev"; and echo yes; or echo no)
t "seed hex renders in the zone" yes (string match -q '*#5f772b*' -- "$seedframev"; and echo yes; or echo no)

# Every meaningfully distinct draw path: the window's top/bottom clamp at
# both catalog sizes, which list has focus, which second-list row is
# selected, all three `previewed` values, the persisted-theme-off edge case
# (anchpal genuinely empty, exactly as the real init leaves it), and an
# active change-flash.
t "frame: 26 rows — scheme list, window top, n=14"      26 (__t9_frame_rows list  0 14 0  0 mono "$PAL9" '')
t "frame: 26 rows — scheme list, window bottom, n=14"   26 (__t9_frame_rows list  0 14 13 0 mono "$PAL9" '')
t "frame: 26 rows — scheme list, mid, n=37 (larger than the 35-row catalog)"  26 (__t9_frame_rows list  0 37 20 0 mono "$PAL9" '')
t "frame: 26 rows — scheme list, end, n=37 (larger than the 35-row catalog)"  26 (__t9_frame_rows list  0 37 36 0 mono "$PAL9" '')
t "frame: 26 rows — second list, current selected"      26 (__t9_frame_rows state 0 14 0  0 mono "$PAL9" '')
t "frame: 26 rows — second list, off selected"          26 (__t9_frame_rows state 1 14 0  0 mono "$PAL9" '')
t "frame: 26 rows — previewing a listed scheme (1)"     26 (__t9_frame_rows list  0 14 0  1 mono "$PAL9" '')
t "frame: 26 rows — previewing the current row (2)"     26 (__t9_frame_rows state 0 14 0  2 mono "$PAL9" '')
t "frame: 26 rows — persisted theme off, anchpal empty" 26 (__t9_frame_rows state 0 14 0  0 off  ''      '')
t "frame: 26 rows — seed change-flash active"           26 (__t9_frame_rows list  0 14 0  0 mono "$PAL9" seed)
# Task 8: focus=roll is a new selectable state, but it adds NO new frame
# row — it reuses the existing note line (see case z) rather than drawing
# anything of its own. Direct proof, not just non-regression of the rows
# above: the frame count must still land on 26 with focus itself set to the
# new value.
t "frame: 26 rows — task 8 roll state selected (no new frame row)" 26 (__t9_frame_rows roll 0 14 0  1 mono "$PAL9" '')

# --- final review (I1): the note row is structurally incapable of overflowing --
# Reproduced pre-fix: with the OLD "(current)" wording, __tcz_thp_ln pads short
# content but never truncates long content, so previewing `current` at a
# 5-letter relationship (wheat/amber/ember/coral) drew a 51-visible-column note
# (leading space included) into a 50-column frame -- 53 cols total including both
# borders, one past the popup's 52 -- which wraps and scrolls the top border off
# screen. Fixed two ways: the wording was shortened ("(current)" -> "(live)", so
# every real relationship name now fits with margin) AND the draw site itself now
# truncates via __tcz_popup_truncate, so no note -- not just today's -- can ever
# push the row past IW. Proven here directly against the REAL draw block with a
# note far longer than anything the picker actually emits: the row must still
# come out at exactly IW+2 (both borders), never more.
set -g NOTEROWS1 (__t9_frame_text list 0 14 0 0 mono "$PAL9" '' 0 14 26 0 1 (string repeat -n 200 x))
set -g NOTEROW1V (__tcz_strip_sgr "$NOTEROWS1[-2]")
t "an absurdly long note still renders a row of exactly IW+2 (52) visible columns" 52 (string length --visible -- "$NOTEROW1V")
t "an absurdly long note is truncated with a trailing ellipsis, not silently dropped or wrapped" yes (string match -q '*…*' -- "$NOTEROW1V"; and echo yes; or echo no)
# A short note (well under IW) must still render byte-for-byte through
# __tcz_popup_truncate's own fast path (unchanged), not accidentally get
# clipped by an off-by-one in the new draw-site wrapping.
set -g NOTEROWS2 (__t9_frame_text list 0 14 0 0 mono "$PAL9" '' 0 14 26 0 1 'short note')
set -g NOTEROW2V (__tcz_strip_sgr "$NOTEROWS2[-2]")
t "a short note still renders in full, unclipped" yes (string match -q '*short note*' -- "$NOTEROW2V"; and echo yes; or echo no)
t "a short note's row is still exactly IW+2 (52) visible columns (padded, not shrunk)" 52 (string length --visible -- "$NOTEROW2V")

# --- final review (I1): every note the picker can actually emit fits, by
# construction, not by luck -- enumerated from the SOURCE, not retyped ---------
# Extracts every literal `set note "..."` the real picker body contains (a
# future wording tweak changes what this list holds too, so the assertion
# tracks the actual strings rather than a snapshot of today's). Task 7 (v6
# recipes): the old v5 relationship domain (mono/amber/wheat/.../teal, longest
# 5 chars) is gone, along with $anch_scheme/$rel — the current-row note now
# carries TWO placeholders, $anch_theme (a v6 harmony mode) and $anch_arr (an
# arrangement), and the listed-scheme note carries $toks[$pi] (a catalog NAME
# — "<mode> <arrangement>"). $seed is substituted with a worst-case 7-char hex
# literal. The draw site always prepends exactly one space
# (" $MUTED$note$RST"), so that is added before comparing against IW (50).
#
# Task 7 fix round (review Finding 1): the FIRST wording shipped here
# ("● previewing $anch_theme $anch_arr (live) — ⏎ save · esc revert" /
# "● previewing $toks[$pi] — ⏎ save · esc revert") was measured against a
# constructed mode x arrangement / name domain and found to exceed IW in 42
# of 42 catalog rows for the current-row template (min 52, max 63) and 14 of
# 42 for the listed-scheme template — not a worst-case edge, the ONLY
# behaviour, and specifically on the line that is the only place naming the
# esc action ("esc revert" — the legend says "esc close", a different
# action), so at the long end the hint was destroyed, not abbreviated. Fixed
# by shortening the wording, not by accepting truncation: "previewing" is
# dropped from both, and "revert" -> "undo" (2 chars shorter, applied to all
# three browsing notes for consistency, not just the two that needed it).
# Measured against the REAL 42-row catalog after the fix: current-row
# min=39/max=50, listed-scheme min=32/max=43 — both fit in all 42, restoring
# the plain "fits without truncation" bar below (no per-template branching
# into a truncation-safety fallback, which would have let a FUTURE wording
# regression pass silently by re-routing into "truncation catches it"
# instead of failing).
#
# Iterates the REAL __tmux_lives_theme_catalog_v6 rows directly (not a
# reconstructed mode/arrangement domain) for both placeholders, per review:
# "verify it across all 42 rather than a sample."
set -g NOTELITERALS9 (string match -ar 'set note "[^"]*"' -- (string split \n -- "$pk2") | string replace -r '^set note "(.*)"$' '$1')
t "note-literal extraction found at least the 4 known notes (seed-preview/current/off/scheme)" yes (test (count $NOTELITERALS9) -ge 4; and echo yes; or echo no)
set -g CATALOG9 (__tmux_lives_theme_catalog_v6)
t "catalog9 extraction is exactly 42 rows" 42 (count $CATALOG9)
for tmpl in $NOTELITERALS9
    set -l worst 0
    if string match -q '*$anch_theme*' -- "$tmpl"; and string match -q '*$anch_arr*' -- "$tmpl"
        for e in $CATALOG9
            set -l f (string split '|' -- $e)
            set -l s (string replace -a '$anch_theme' "$f[2]" -- "$tmpl")
            set s (string replace -a '$anch_arr' "$f[6]" -- "$s")
            set -l w (math (string length --visible -- "$s")" + 1")
            test $w -gt $worst; and set worst $w
        end
    else if string match -q '*$toks[$pi]*' -- "$tmpl"
        for e in $CATALOG9
            set -l f (string split '|' -- $e)
            set -l s (string replace -a '$toks[$pi]' "$f[1]" -- "$tmpl")
            set -l w (math (string length --visible -- "$s")" + 1")
            test $w -gt $worst; and set worst $w
        end
    else if string match -q '*$seed*' -- "$tmpl"
        set -l s (string replace -a '$seed' '#ffffff' -- "$tmpl")
        set worst (math (string length --visible -- "$s")" + 1")
    else
        set worst (math (string length --visible -- "$tmpl")" + 1")
    end
    t "note fits within IW (50) at its worst case, leading space included: \"$tmpl\"" yes (test $worst -le 50; and echo yes; or echo no)
end
# end of the name. Extracted from the REAL draw block (__t9_frame_text), asserted
# on rendered output rather than on the styling source.
set -g BANDROW (__t9_frame_text list 0 14 0 0 mono "$PAL9" '' 0 14 26 | string match -r '.*▌.*')
t "band row extraction is non-empty" 1 (test -n "$BANDROW"; and echo 1; or echo 0)
set -g BANDVIS (__tcz_strip_sgr "$BANDROW")
t "selected row is exactly the inner width plus both borders" 52 (string length --visible -- "$BANDVIS")
# sel-bg must still be the active background when the final inner column is drawn.
# __tcz_thp_ln unconditionally re-asserts the FRAME border color right before the
# closing │ (its own printf format), so a reset is NEVER literally adjacent to │
# regardless of whether the band reaches the edge — "\e[0m│" is unsatisfiable and
# would pass vacuously on both sides of this fix (proven: mutation-checked below).
# The real signature of the bug is unstyled padding: a bare reset directly
# followed by a plain SPACE, with no color escape between them. sel-bg re-asserts
# right after every internal reset (the existing replace-all pass), so the ONLY
# place a reset can be followed straight by a space is the trailing pad — exactly
# where the pre-fix code left it unstyled.
t "band survives to the right border" 0 (string match -ra '\e\[0m ' -- "$BANDROW" | count)

# --- frame stays 26 rows across expanded states -----------------------------
# These once covered the More Schemes header (a virtual row spent on a label
# rather than a scheme near the curated/rest boundary); the
# legibility-floors-and-scheme-ordering plan's own Task 8 deleted that header
# outright, so every virtual row is a real scheme now. Kept as plain
# boundary/scroll-position geometry checks — the harness evals the REAL draw
# block, so it cannot drift from the implementation.
t "frame: 26 rows — expanded, near the old header boundary" 26 (__t9_frame_rows list 0 35 13 0 mono "$PAL9" '' 1 14)
t "frame: 26 rows — expanded, scrolled past the old boundary" 26 (__t9_frame_rows list 0 35 30 0 mono "$PAL9" '' 1 14)
t "frame: 26 rows — expanded, top of list"          26 (__t9_frame_rows list 0 35 0  0 mono "$PAL9" '' 1 14)
# sel=34 is the very last of the 35 catalog rows: the window clamps against
# the end (same clamped start as sel=30 above) and the row loop reaches
# idx=35 — toks[35], the highest valid index into a 35-element $toks. An
# off-by-one in the virtual-row math (vtotal/vsel) is most likely to surface
# exactly here, not at the mid-list states above.
t "frame: 26 rows — expanded, very bottom"          26 (__t9_frame_rows list 0 35 34 0 mono "$PAL9" '' 1 14)
t "frame: 26 rows — collapsed is unchanged"         26 (__t9_frame_rows list 0 14 0  0 mono "$PAL9" '' 0 14)

# --- picker-seed-section Task 1: WIN is derived from the popup height, not fixed --
# The real function reads its own popup height via `stty size` and sets
# WIN = rows - STATIC_IDLE (17, idle mode — every call below is editing=0);
# __t9_frame_rows now takes that same rows value and derives WIN
# identically, so these prove the frame still emits EXACTLY its height at sizes
# other than todays fixed 26. picker-seed-section Task 3 raised STATIC 15->21 (the
# seed became a fixed 8-row zone) and this harness's own WIN formula + the floor
# below were updated to match — the two are independent copies of the same
# number, and letting them disagree is exactly what made every one of these
# fail uniformly by 6 (the STATIC delta) until this edit landed. NB the "52 rows"
# case no longer also demonstrates the Step-4b padding branch the way it did
# pre-Task-3 (WIN shrank 37->31, now below the 36-row expanded virtual list it
# used to exceed) — padding is still exercised structurally by the window loop
# (it always fills to WIN, real rows or blanks), just not by this particular size.
t "frame: emits exactly its height — 26 rows (today's size)" 26 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 26)
t "frame: emits exactly its height — 39 rows"                39 (__t9_frame_rows list 0 35 0 1 mono "$PAL9" '' 1 14 39)
t "frame: emits exactly its height — 52 rows"                52 (__t9_frame_rows list 0 35 34 0 mono "$PAL9" '' 1 14 52)
# picker-legibility-autoapply Task 5 briefly moved the real admission floor
# to 25 (STATIC_EDIT 21 -> 22); drop-autoapply-debounce-seed Task 1 restored
# it to 24, and picker-responsiveness-and-layout Task 6 moved it back to 25
# (STATIC_EDIT 21 -> 22 again, for an unrelated reason — a third seed-block
# row, not a legend pair). This call is idle mode either way (WIN = 24 -
# STATIC_IDLE = 7, comfortably positive) so it stays a plain non-collapsed
# size check regardless of where the admission floor itself sits.
t "frame: emits exactly its height — 24 rows"    24 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 24)

# --- picker-seed-section Task 3 (review fix): restore coverage for the padding branch --
# None of the four sizes above satisfies vtotal <= WIN any more (raising STATIC
# 15->21 shrank WIN at every one of them below the collapsed n=14 catalog's virtual
# total), so Task 1's blank-row padding block (__tcz_theme_picker, the winpad loop
# right after the scheme window) had lost ALL coverage — deleting it outright still
# left every assertion above green. This closes that gap directly: n=14 unexpanded
# (vtotal=14) at rows=40 gives WIN=23 (40 - STATIC_IDLE 17), which DOES exceed
# vtotal, so the window loop draws all 14 real rows and the padding branch must
# fill the remaining 9 with blank framed rows for the total to reach 40 at all.
t "frame: emits exactly its height — 40 rows (drives the padding branch, WIN=23 > n=14)" 40 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 40)

# --- picker-legibility-autoapply Task 3: the frame proof, extended to BOTH modes --
# Every size above only ever exercised editing=0 (the harness's own default).
# STATIC is now mode-dependent, so the frame must still emit exactly its height
# while editing too — at the same sizes, plus the 40-row idle padding case
# repeated in editing (WIN 40-22=18 against a 14-row list still exceeds it,
# so the padding branch is exercised in both modes, not just idle) and a
# dedicated editing floor (WIN 24-22=2; picker-responsiveness-and-layout
# Task 6 moved STATIC_EDIT back to 22, for an unrelated reason).
t "frame: 26 rows idle"      26 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 26 0 1)
t "frame: 26 rows editing"   26 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 26 1 1)
t "frame: 40 rows idle"      40 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 40 0 1)
t "frame: 40 rows editing"   40 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 40 1 1)
t "frame: 52 rows idle"      52 (__t9_frame_rows list 0 35 34 0 mono "$PAL9" '' 1 14 52 0 1)
t "frame: 52 rows editing"   52 (__t9_frame_rows list 0 35 34 0 mono "$PAL9" '' 1 14 52 1 1)
# 24-22=2, still positive (not collapsed) even at STATIC_EDIT 22 — but 24 is
# no longer the real admission floor: Task 6 moved it to 25 (see the
# FLOORBLOCK9/__t9_floor tests above). This harness has no floor check of its
# own, so it still draws a (real-picker-unreachable) 24-row frame correctly.
t "frame: 24 rows editing"             24 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 24 1 1)

# --- review fix round: rows 19/20 editing, supplementary evidence -----------
# NOT a discriminator for the open-time floor fix (the floor check lives
# OUTSIDE this draw-only extraction — see the FLOORBLOCK9/__t9_floor tests
# above, which are the real before/after proof). This is a fixed structural
# fact of the widget instead, unchanged by the floor fix either way: below
# STATIC_EDIT, editing's window AND padding math both go negative, so the
# frame collapses to exactly STATIC_EDIT (21 — picker-legibility-autoapply
# Task 5 briefly moved it to 22; drop-autoapply-debounce-seed Task 1 restored
# it to 21; picker-responsiveness-and-layout Task 6 moved it back to 22, for
# an unrelated reason — a third seed-block row, not a legend pair) rows
# regardless of how far under it <rows> falls — which is exactly why the
# floor above must refuse these sizes rather than let the picker ever reach
# them.
t "frame: 19 rows editing collapses to STATIC_EDIT (unreachable once the floor is fixed)" 22 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 19 1 1)
t "frame: 20 rows editing collapses to STATIC_EDIT (unreachable once the floor is fixed)" 22 (__t9_frame_rows list 0 14 0 0 mono "$PAL9" '' 0 14 20 1 1)

# Task 8: the More Schemes header is gone outright — under colour ordering it
# would sit between an arbitrary interleaved pair, so it no longer exists in
# ANY state, expanded or not, near the old boundary or away from it.
t "header absent when collapsed" 0 (__t9_frame_text list 0 14 5 0 mono "$PAL9" '' 0 14 | string match -ra 'More Schemes' | count)
t "header absent when expanded near the old boundary" 0 (__t9_frame_text list 0 35 13 0 mono "$PAL9" '' 1 14 | string match -ra 'More Schemes' | count)
# Same scrolled-past state as "expanded, scrolled past header" above (sel=30):
# only the collapsed case was ever asserted header-free before this.
t "header absent when expanded and scrolled past" 0 (__t9_frame_text list 0 35 30 0 mono "$PAL9" '' 1 14 | string match -ra 'More Schemes' | count)

# --- final review Finding 3: bind the __tcz_thp_seedzone call's positional
# order (…$editing $chan…) with RENDERED CONTENT, not just a row count.
# __t9_frame_rows used to declare neither editing nor chan at all, so the
# real call at functions/tmux-categorize.fish:2117 silently reduced from 10
# args to 8 (this repos own zero-output-argument-vanishing hazard) —
# editing/chan landed on garbage from downstream positionals, and nothing
# here noticed because BOTH of __tcz_thp_seedzone's branches emit exactly 8
# lines regardless. editing=1/chan=2 is the case that actually discriminates
# a swap at the call site: at chan=1 a swap is invisible (editing=1/chan=1
# swapped is still 1/1), but at chan=2 a swap hands __tcz_thp_seedzone
# editing=2/chan=1 — `test "$editing" = 1` is then false, so it falls to the
# IDLE readout branch and the sliders vanish outright, matching the live
# symptom exactly ("←→ silently keeps moving the now-invisible channel").
set -l frameC1raw (string join \n -- (__t9_frame_text list 0 14 0 0 mono "$PAL9" '' 0 14 26 1 1))
set -l frameC1 (__tcz_strip_sgr "$frameC1raw")
t "seed-zone edit render: chan=1 marks the R slider" yes (string match -q '*▌R*' -- "$frameC1"; and echo yes; or echo no)
t "seed-zone edit render: chan=1 does not mark G" no (string match -q '*▌G*' -- "$frameC1"; and echo yes; or echo no)

set -l frameC2raw (string join \n -- (__t9_frame_text list 0 14 0 0 mono "$PAL9" '' 0 14 26 1 2))
set -l frameC2 (__tcz_strip_sgr "$frameC2raw")
t "seed-zone edit render: chan=2 marks the G slider, binding the editing/chan call order" yes (string match -q '*▌G*' -- "$frameC2"; and echo yes; or echo no)
t "seed-zone edit render: chan=2 does not mark R" no (string match -q '*▌R*' -- "$frameC2"; and echo yes; or echo no)

# --- picker-legibility-autoapply Task 4: the legend tells the truth in each mode --
# The reported "enter closes the whole picker" bug lives here, not in the
# dispatch: case enter already gates on $editing and only clears the mode —
# the dispatch is correct. The footer was STATIC, so while editing it kept
# advertising ⏎ save / esc close and named none of the channel keys. ⏎
# silently left edit mode (nothing looked saved), and a second ⏎ then saved
# and closed for real. Asserted against the RENDERED frame (__t9_frame_text),
# not source text — see the band/header assertions above for why a source
# grep would not have caught this class of bug.
set -g LEGI (__t9_frame_text list 0 14 0 0 mono "$PAL9" '' 0 14 26 0 1 | string collect)
# __t9_frame_rows exposes the REAL leglines array the draw block just
# produced via __t9_last_leglines, keyed to whichever call last ran — capture
# the browsing (idle) one HERE, before the editing call below overwrites it.
set -g LEGIROWS $__t9_last_leglines
set -g LEGE (__t9_frame_text list 0 14 0 0 mono "$PAL9" '' 0 14 26 1 1 | string collect)
# __t9_frame_rows (the last call underlying LEGE, editing=1) also exposes the
# REAL leglines array the draw block produced, via __t9_last_leglines — so
# the row-count assertion below binds to what the implementation actually
# emitted, not a second, independent __tcz_thp_leg call that could drift
# from it.
set -g LEGEROWS $__t9_last_leglines
t "idle legend extraction is non-empty" 1 (test -n "$LEGI"; and echo 1; or echo 0)
t "editing legend extraction is non-empty" 1 (test -n "$LEGE"; and echo 1; or echo 0)
t "editing legend names the channel keys" 1 (string match -q '*channel*' -- "$LEGE"; and echo 1; or echo 0)
t "editing legend names adjust" 1 (string match -q '*adjust*' -- "$LEGE"; and echo 1; or echo 0)
t "editing legend names type hex" 1 (string match -q '*type hex*' -- "$LEGE"; and echo 1; or echo 0)
# ⏎ means something different in each mode and the legend must not blur them:
# editing it applies the seed to the schemes and leaves the editor, browsing it
# saves the selected scheme. The label moved `keep` -> `apply` when the arm
# started rebuilding the strips; the "not save" half is what this has always
# been for, and is now actually asserted rather than only named.
t "editing legend says apply" 1 (string match -q '*apply*' -- "$LEGE"; and echo 1; or echo 0)
t "editing legend never says save" 0 (string match -q '*save*' -- "$LEGE"; and echo 1; or echo 0)
t "editing legend does not advertise close" 0 (string match -ra 'close' -- "$LEGE" | count)
t "idle legend still advertises save and close" 1 (string match -q '*save*' -- "$LEGI"; and string match -q '*close*' -- "$LEGI"; and echo 1; or echo 0)
t "idle legend does not name channels" 0 (string match -ra 'channel' -- "$LEGI" | count)

# ⚠️ the row count is load-bearing, not cosmetic: STATIC_IDLE/STATIC_EDIT
# (Task 3) each bake in a FIXED legend row count, so a legend that grows or
# shrinks per mode silently breaks the frame's total row count, with the
# cause hidden three sections away from the symptom. Assert it explicitly so
# the suite enforces the constraint rather than the next person remembering
# it. picker-legibility-autoapply Task 5 briefly added A auto as the
# browsing legend's tenth pair at cols=3 — measured: 9 pairs render 3 rows,
# 10 spill a partial row and render 4 — so both modes moved 3 -> 4 (editing's
# own pad grew from one blank row to two to match).
# drop-autoapply-debounce-seed Task 1 removed auto-apply and that pair with
# it, so browsing was back to 9 pairs / 3 rows and editing's pad was back to
# one blank row.
# Task 8 review fix: the legibility-floors-and-scheme-ordering plan's Task 8
# review added a TENTH browsing pair (o/order, the colour-ordering toggle
# Task 7 wired up but never advertised) WITHOUT growing the row count —
# widening cols 3 -> 4 fits 10 pairs into the same 3 rows (measured: 49 of
# 50 visible columns, one to spare, no description shortened), so
# STATIC_IDLE/STATIC_EDIT and the editing legend's own pad are untouched.
# This assertion used to call __tcz_thp_leg directly with the call site's OWN
# literal args duplicated inline — a second, independent copy that could not
# have caught the very drift it exists to catch (changing the real call site
# would not change this hardcoded copy). Rebound to $LEGIROWS, the REAL
# leglines array the draw block just produced (captured above, before the
# editing call overwrites __t9_last_leglines) — this is what actually stops
# a future pair from silently pushing the frame over.
t "browsing legend is still 3 rows with o/order added" 3 (count $LEGIROWS)
t "browsing legend advertises o / order" yes (string match -q '*order*' -- "$LEGI"; and echo yes; or echo no)
t "editing legend is padded to the same 3 rows" 3 (count $LEGEROWS)

# mono-only picker toggle (Task 2): M/mono is an ELEVENTH browsing pair,
# appended the same way o/order was — measured (not assumed) to still fit at
# cols=4: ceil(11/4) = 3 rows, max row width 49 of 50 visible columns. Bound
# to the SAME $LEGIROWS the assertion right above already rebinds to (not a
# second hardcoded call-site copy — the exact drift that assertion's own
# comment already warns against), so this is the real, current 11-pair
# legend, not a stand-in for it.
t "browsing legend is still 3 rows with M/mono added" 3 (count $LEGIROWS)
t "browsing legend advertises M / mono" yes (string match -q '*mono*' -- "$LEGI"; and echo yes; or echo no)
set -l LEGIMAXW 0
for lrow in $LEGIROWS
    set -l w (string length --visible -- (__tcz_strip_sgr "$lrow"))
    test $w -gt $LEGIMAXW; and set LEGIMAXW $w
end
t "browsing legend with M/mono added still fits within IW=50" yes (test $LEGIMAXW -le 50; and echo yes; or echo no)

# --- review I-1: the six draw-block cache keys, unguarded --------------------
# The reviewer proved all six call-site key EXPRESSIONS (not just the
# wrapper mechanics Task 1/2's own staticcache: tests already cover) are
# unguarded: four separate one-line mutations of the CALL SITE each
# reintroduce a real, visible bug and leave the full suite at ALL PASS. These
# four guards close that gap. Per the review's own instruction, each was
# proven to FAIL against its corresponding mutation before being trusted —
# see the fix report appended to task-2-report.md for the verbatim
# before/after runs; that proof is not repeated here as inline comments
# would just be unverified prose.

# I-1 guard 1 (staterow): the two production call sites can carry
# selected=0/live=0 AT ONCE (any browsing frame — focus=list — has
# curflag2=0 and offflag=0 by construction), and currow renders FIRST — so a
# reverted bare "<selected>_<live>" key collides WITHIN one frame, no
# two-frame walk needed: offrow's lookup hits currow's already-cached slot
# and 'legacy look' (offrow's own name, unique in the whole frame) never
# renders at all.
set -l frameStaterow (__t9_frame_text list 0 14 5 0 mono "$PAL9" '' '' '' 52 0 1 '')
t "frame: browsing shows the off row exactly once (staterow key collision guard)" 1 (string match -ra 'legacy look' -- $frameStaterow | count)

# I-1 guard 2 (preview/tabstrip curidx): a two-frame walk, cache never
# cleared between them — frame A primes the cache at focus=list sel=5, frame
# B tabs to the second list (state, off) with sel left at the SAME 5 (the
# real picker never resets sel on a focus change). A reverted curidx="$sel"
# key means frame B's preview/tabstrip lookups hit frame A's cache
# (identical $sel) and keep showing the SCHEME's bar bg (48;2;68;80;47 — the
# bar role of the harness's own PAL9, #44502f) instead of recomputing the
# legacy/off bg (48;2;68;68;68 — the harness's own $legacy, #444444). Search
# the RAW frame text (SGR intact): both codes are themselves the literal
# substring being asserted on, and __tcz_strip_sgr would delete them.
__tcz_thp_cacheclear
__t9_draw_nocc list 0 14 5 0 mono "$PAL9" '' '' '' 52 0 1 '' >/dev/null
set -l frameOff (string join \n -- (__t9_draw_nocc_text state 1 14 5 0 mono "$PAL9" '' '' '' 52 0 1 ''))
t "frame: tabbing to off recomputes the preview bar to the legacy bg (curidx guard)" yes (string match -q '*48;2;68;68;68*' -- "$frameOff"; and echo yes; or echo no)
t "frame: tabbing to off does not keep the scheme's bar bg (curidx guard)" no (string match -q '*48;2;68;80;47*' -- "$frameOff"; and echo yes; or echo no)

# I-1 guard 3 (seedzone seedkey): a two-frame walk, cache never cleared —
# frame A primes editing=1/chan=1 at seed #5f772b, frame B keeps
# editing/chan identical but drags the colour to #c7772b (a real channel
# move, R 95->199). A reverted seedkey="$editing"_"$chan" (dropping r/g/b)
# means frame B hits frame A's cache and the readout FREEZES on 5f772b —
# the seed sections entire purpose.
__tcz_thp_cacheclear
__t9_draw_nocc list 0 14 5 0 mono "$PAL9" '' '' '' 52 1 1 '' '#5f772b' >/dev/null
set -l frameSeedB (string join \n -- (__t9_draw_nocc_text list 0 14 5 0 mono "$PAL9" '' '' '' 52 1 1 '' '#c7772b'))
t "frame: a channel drag updates the seed readout (seedkey guard)" yes (string match -q '*c7772b*' -- "$frameSeedB"; and echo yes; or echo no)

# I-1 guard 4 (leg --cachekey=$editing): a two-frame walk, cache never
# cleared — frame A renders browsing (editing=0, its own real 3-row legend),
# frame B switches to editing with everything else unchanged. A reverted
# constant sentinel (e.g. "--cachekey=x" at both call sites) means frame B's
# leg call hits frame A's cached BROWSING legend (3 lines) instead of
# computing its own 2-row editing legend — and the editing branch ALWAYS
# appends one more blank line on top of whatever leglines held, so the stale
# 3-line browsing legend becomes 4 elements instead of the intended 3,
# overflowing the exact-height frame by one row (52 -> 53, into a 52-row
# popup — this repos own top-border-scrolls-off failure mode).
__tcz_thp_cacheclear
__t9_draw_nocc list 0 14 5 0 mono "$PAL9" '' '' '' 52 0 1 '' >/dev/null
set -l editRows (__t9_draw_nocc list 0 14 5 0 mono "$PAL9" '' '' '' 52 1 1 '')
t "frame: switching to editing after browsing still emits exactly 52 rows (leg key guard)" 52 $editRows

# I-1 guard 5 (cells cachekey passthrough, Task 3): a two-frame walk, cache
# never cleared -- frame A renders the full 14-row scheme list at sel=5
# (populating a __tcz_cc_ entry for every index). Frame B moves the cursor
# to sel=6 with everything else unchanged: exactly two rows (indices 6 and
# 7, 1-based) become ROW-cache MISSES (their <selected> flag flipped, Task
# 1s own index_selected_current key), but neither index's <hexes> changed,
# so __tcz_thp_row_uncacheds OWN __tcz_thp_cells lookup should HIT the
# __tcz_cc_ slot frame A already populated for those same indices -- this is
# the entire saving Task 3 exists for (the brief's "still runs for the two
# genuinely-dirty rows on every cursor move" cost this closes). anch_scheme=
# off / anchpal='' keeps the second-lists OWN uncached __tcz_thp_cells call
# (functions/tmux-categorize.fish, the "current" rows anchcells line, outside
# Task 3s scope) from also incrementing the spy every frame and confounding
# the count -- with anchpal non-empty this test would need to expect 1, not
# 0, and could not tell "always uncached" apart from "cached correctly plus
# one unrelated always-uncached call" as cleanly. Proven live: reverting
# __tcz_thp_row_uncacheds call site to `__tcz_thp_cells "$hexes"` (dropping
# the key) makes frame B rebuild cells for both dirty rows (count 2) while
# every direct cellcache: assertion above still stays ALL PASS -- proof this
# guard catches what a hand-keyed direct call cannot.
set -g __t3_calls3 0
functions --copy __tcz_thp_cells_uncached __t3_real3
function __tcz_thp_cells_uncached
    set -g __t3_calls3 (math $__t3_calls3 + 1)
    __t3_real3 $argv
end
__tcz_thp_cacheclear
__t9_draw_nocc list 0 14 5 0 off '' '' '' '' 52 0 1 '' >/dev/null
set -g __t3_calls3 0
__t9_draw_nocc list 0 14 6 0 off '' '' '' '' 52 0 1 '' >/dev/null
t "frame: moving the cursor reuses the swatch cache for the two now-dirty rows (cells key guard)" 0 $__t3_calls3
functions --erase __tcz_thp_cells_uncached
functions --copy __t3_real3 __tcz_thp_cells_uncached

# I-1 guard 6 (anchcells cachekey, Task 3 fix round): the second-lists own
# "current" row swatch (functions/tmux-categorize.fish:~2359, `test -n
# "$anchpal"; and set anchcells (__tcz_thp_cells "$anchpal" anchcells)`) was
# LEFT OUT of Task 3s original scope and shipped uncached -- it fired on
# every single redraw whenever a theme is set (anchpal non-empty), which is
# the live case for this user. Fixed with the exact __tcz_thp_band "$legacy"
# band precedent two lines above it: a FRAME-CONSTANT key ("anchcells") is
# correct because anchpal only ever changes inside __tcz_thp_reanchor, and
# every one of its three call sites (the hex-entry commit, the picker-open
# init, and the debounced seed-edit settle) is immediately preceded by
# __tcz_thp_reload, whose own first line is __tcz_thp_cacheclear -- so any
# stale __tcz_cc_anchcells entry is always erased in the same beat anchpal
# moves to a new value; verified by reading every reanchor call site, not
# assumed. A two-frame walk, cache never cleared, anchpal UNCHANGED between
# frames (a plain redraw with no reload in between -- the common case):
# frame A populates __tcz_cc_anchcells, frame B must reuse it, not rebuild
# it. Proven live below (see the report): reverting the call site to
# `__tcz_thp_cells "$anchpal"` (dropping the key) makes frame B rebuild it
# every time.
set -g __t3b_calls 0
functions --copy __tcz_thp_cells_uncached __t3b_real
function __tcz_thp_cells_uncached
    set -g __t3b_calls (math $__t3b_calls + 1)
    __t3b_real $argv
end
__tcz_thp_cacheclear
__t9_draw_nocc list 0 14 5 0 mono "$PAL9" '' '' '' 52 0 1 '' >/dev/null
set -g __t3b_calls 0
__t9_draw_nocc list 0 14 5 0 mono "$PAL9" '' '' '' 52 0 1 '' >/dev/null
t "frame: the current rows swatch is reused across an unchanged-anchpal redraw (anchcells key guard)" 0 $__t3b_calls
functions --erase __tcz_thp_cells_uncached
functions --copy __t3b_real __tcz_thp_cells_uncached

# --- __tcz_popup_emit: differential frame emission ---------------------------
# The picker repainted its whole 52-row frame on every keypress: 12,697 bytes
# to communicate a 747-byte change. Fine locally, unusable over the iPad's SSH
# link. See docs/superpowers/specs/2026-08-21-picker-partial-repaint-design.md.
function __t10_emit --description 'run __tcz_popup_emit with the given rows and return what it emitted, AS CAPTURED. The split fish performs on the command substitution is deliberate and is the assertion signal: the whole-frame path writes a newline BETWEEN rows so it yields one element per row, while a differential paint is cursor-addressed with no newlines and yields exactly one. Verified against real fish.'
    __tcz_popup_emit $argv
end

function __t10_emit_bytes --description 'byte count of what __tcz_popup_emit emitted for the given rows. Goes through a file so no shell layer can reshape the bytes being counted.'
    set -l f (mktemp)
    __tcz_popup_emit $argv >$f
    set -l n (wc -c <$f | string trim)
    rm -f $f
    echo $n
end

function __t10_reset --description 'clear the emitters state so a test starts from a known first-paint'
    set -e __tcz_pe_prev
    set -e __tcz_pe_force
    set -e __tcz_pe_partial
end

set -g __t10_exists (functions -q __tcz_popup_emit; and echo 1; or echo 0)
t "emit: __tcz_popup_emit is defined" 1 $__t10_exists

# (a) WIRE FORMAT — pinned against a hand-written expected string, no parser.
# The partial path has no newlines, so it captures as a single element and can
# be compared exactly. This is the assertion that stops the test and the
# implementation from sharing a wrong assumption about the escape shape.
__t10_reset
__tcz_popup_emit AAA BBB CCC >/dev/null           # first paint, discarded
set -g __t10_part (__t10_emit AAA XXX CCC)        # row 2 only
set -g __t10_want (printf '\e[?2026h\e[2;1HXXX\e[K\e[?2026l')
t "emit: one changed row emits exactly one addressed write" "$__t10_want" "$__t10_part"
t "emit: a partial paint captures as a single element (no newlines)" 1 (count $__t10_part)

# (b) FIRST PAINT IS FULL. Three rows, three elements.
__t10_reset
set -g __t10_first (__t10_emit AAA BBB CCC)
t "emit: the first paint is a whole-frame paint" 3 (count $__t10_first)

# (c) NOTHING CHANGED — emits nothing at all.
__t10_reset
__tcz_popup_emit AAA BBB CCC >/dev/null
set -g __t10_same (__t10_emit_bytes AAA BBB CCC)
t "emit: an identical frame emits zero bytes" 0 $__t10_same

# (d) ROW-COUNT CHANGE forces a full paint (the geometry guard).
__t10_reset
__tcz_popup_emit AAA BBB CCC >/dev/null
set -g __t10_grew (__t10_emit AAA BBB CCC DDD)
t "emit: a different row count forces a whole-frame paint" 4 (count $__t10_grew)

# (e) FORCE flag.
__t10_reset
__tcz_popup_emit AAA BBB CCC >/dev/null
set -g __tcz_pe_force 1
set -g __t10_forced (__t10_emit AAA BBB CCC)
t "emit: __tcz_pe_force repaints in full even when nothing changed" 3 (count $__t10_forced)
t "emit: a full paint clears the force flag" 0 "$__tcz_pe_force"

# (f) PARTIAL flag drives Task 3's self-heal, so pin both transitions.
__t10_reset
__tcz_popup_emit AAA BBB CCC >/dev/null
set -g __t10_pf_full "$__tcz_pe_partial"
__tcz_popup_emit AAA XXX CCC >/dev/null
set -g __t10_pf_part "$__tcz_pe_partial"
t "emit: a full paint leaves __tcz_pe_partial 0" 0 "$__t10_pf_full"
t "emit: a partial paint sets __tcz_pe_partial 1" 1 "$__t10_pf_part"

# (g) EMPTY ROWS survive. If fish ever dropped an empty element from the saved
# frame the row COUNT would shift and every later diff would be garbage. This
# guards a fish behaviour the emitter depends on, not the emitter itself.
__t10_reset
__tcz_popup_emit AAA '' CCC >/dev/null
set -g __t10_emptycount (count $__tcz_pe_prev)
t "emit: an empty row is preserved in the saved frame" 3 $__t10_emptycount

# (h) REAL GEOMETRY — the number this whole change exists for. Two consecutive
# frames at the user's actual size (62-row client -> 52-row popup, expanded
# catalog, one-row cursor move), via the same __t9_draw_nocc harness the frame
# proof uses, which evals the REAL draw block rather than a reimplementation.
# Measured today (this fixture): 851 bytes change on a one-row cursor move
# (real byte count, not the design doc's original character-count 747 —
# see __tcz_popup_emit's own docstring). The spec's 12,697/747 figures are
# from the real ShellFish geometry, a different fixture than $PAL9 below.
# The 2000 threshold is deliberately loose — it must not go red because a
# layout tweak alters a row's width — but it is nowhere near loose enough for
# a whole-frame repaint to slip through. $PAL9 is the synthetic palette the
# frame proof above already uses; it is script-scoped and in scope here.
__t10_reset
set -g __t10_g1 (__t9_draw_nocc_text list 0 35 21 0 mono "$PAL9" '' 1 14 52 0 1)
set -g __t10_g2 (__t9_draw_nocc_text list 0 35 22 0 mono "$PAL9" '' 1 14 52 0 1)
t "emit: the real-geometry fixture really is 52 rows" 52 (count $__t10_g1)
__tcz_popup_emit $__t10_g1 >/dev/null
set -g __t10_gbytes (__t10_emit_bytes $__t10_g2)
t "emit: a one-row cursor move at real geometry stays under 2000 bytes" 1 (test "$__t10_gbytes" -lt 2000; and echo 1; or echo 0)
t "emit: ...and is not zero, i.e. the two fixture frames really do differ" 1 (test "$__t10_gbytes" -gt 0; and echo 1; or echo 0)

# --- __tcz_popup_emit: end-to-end screen EQUIVALENCE -------------------------
# The spec requires TWO assertions "because neither is sufficient alone":
# byte reduction (assertion h above) and equivalence. Byte reduction alone
# cannot tell an emitter that DROPS a changed row from a correct one — both
# read as "under 2000 bytes". Equivalence is a pure screen MODEL: paint frame
# A in full, apply frame B's EMITTED bytes to the model (parsing the real
# \e[<n>;1H addresses, not reimplementing the diff), and assert the model now
# equals B rendered in full. That is the property that actually matters — a
# partial paint must produce the same screen a full repaint would.
#
# Final-review finding: no assertion anywhere in this file performs TWO
# partial paints back to back, so a stale-model bug (the emitter's own
# __tcz_pe_prev never advancing on the partial path) can ship invisibly —
# `down` then `up` would emit nothing at all and leave the wrong row
# highlighted. The chained block below closes that gap.
function __t10_eq_emit_raw --description 'emit rows via __tcz_popup_emit and return exactly what it wrote, as ONE raw string — via a file, so no shell layer reshapes the bytes'
    set -l f (mktemp)
    __tcz_popup_emit $argv >$f
    set -l s (cat $f | string collect --no-trim-newlines)
    rm -f $f
    printf '%s' "$s"
end

function __t10_eq_apply --description '__t10_eq_apply <raw>: apply cursor-addressed writes (\e[<n>;1H<text>\e[K) parsed out of <raw> onto the __t10_eq_screen list, mutating it in place. A partial paint has no other escape shape to produce — see assertion (a) above, which pins the wire format this depends on. -ra with capture groups interleaves matches as full, group1, group2, full, group1, group2, ... (verified against real fish before trusting it here).'
    set -l raw $argv[1]
    set -l pairs (string match -ra '\x1b\[([0-9]+);1H(.*?)\x1b\[K' -- "$raw")
    set -l i 1
    while test $i -le (count $pairs)
        set -l idx $pairs[(math "$i + 1")]
        set -l txt $pairs[(math "$i + 2")]
        set -g __t10_eq_screen[$idx] "$txt"
        set i (math "$i + 3")
    end
end

function __t10_eq_case --description '__t10_eq_case <label>: paint __t10_eq_A in full, emit __t10_eq_B differentially, apply the emitted bytes to a model seeded from A, and assert the model now equals B exactly, row for row.'
    set -l label $argv[1]
    set -g __t10_eq_screen $__t10_eq_A
    set -l raw (__t10_eq_emit_raw $__t10_eq_B)
    __t10_eq_apply "$raw"
    set -l diffcount 0
    for i in (seq 52)
        test "$__t10_eq_screen[$i]" = "$__t10_eq_B[$i]"; or set diffcount (math $diffcount + 1)
    end
    t "emit: equivalence — $label — partial paint reproduces the full frame exactly (rows wrong)" 0 $diffcount
end

# Frame variants at the user's real geometry (52-row popup), covering the
# transitions a live session actually makes: a cursor move, entering/editing/
# leaving seed mode, collapsing/expanding the catalog, switching list focus,
# a changed note, and a changed seed swatch. $PAL9/$DRAWTEXT9 are the same
# script-scoped fixtures the frame proof and assertion (h) above already use.
set -g EQA        (__t9_draw_nocc_text list  0 35 21 0 mono "$PAL9" '' 1 14 52 0 1)
set -g EQB        (__t9_draw_nocc_text list  0 35 22 0 mono "$PAL9" '' 1 14 52 0 1)
set -g EQEDIT     (__t9_draw_nocc_text list  0 35 21 0 mono "$PAL9" '' 1 14 52 1 1)
set -g EQEDIT2    (__t9_draw_nocc_text list  0 35 21 0 mono "$PAL9" '' 1 14 52 1 2)
set -g EQCOLLAPSE (__t9_draw_nocc_text list  0 14 5  0 mono "$PAL9" '' '' '' 52 0 1)
set -g EQSTATE    (__t9_draw_nocc_text state 0 35 21 0 mono "$PAL9" '' 1 14 52 0 1)
set -g EQNOTE     (__t9_draw_nocc_text list  0 35 21 0 mono "$PAL9" '' 1 14 52 0 1 'a different note entirely')
set -g EQSEED     (__t9_draw_nocc_text list  0 35 21 0 mono "$PAL9" '' 1 14 52 0 1 '' '#b04020')

for v in EQA EQB EQEDIT EQEDIT2 EQCOLLAPSE EQSTATE EQNOTE EQSEED
    t "emit: equivalence fixture $v is 52 rows" 52 (count $$v)
end

# Every transition: previous frame painted FULL first (fresh state), then the
# next diffed against it.
for pair in "cursor-move:EQA:EQB" "enter-edit:EQA:EQEDIT" "edit-channel:EQEDIT:EQEDIT2" "leave-edit:EQEDIT:EQA" "collapse:EQA:EQCOLLAPSE" "expand:EQCOLLAPSE:EQA" "focus-state:EQA:EQSTATE" "changed-note:EQA:EQNOTE" "changed-seed:EQA:EQSEED" "identity:EQA:EQA"
    set -l p (string split ':' -- $pair)
    set -g __t10_eq_A $$p[2]
    set -g __t10_eq_B $$p[3]
    set -e __tcz_pe_prev
    set -e __tcz_pe_force
    set -e __tcz_pe_partial
    __tcz_popup_emit $__t10_eq_A >/dev/null      # full first paint
    __t10_eq_case $p[1]
end

# --- chained: many consecutive partial paints, no intervening full ----------
# This is the assertion the stale-model mutation cannot pass: if
# __tcz_pe_prev never advances on the partial path, every diff after the
# first is computed against the wrong baseline and the chain drifts off the
# real screen instead of tracking it.
set -e __tcz_pe_prev; set -e __tcz_pe_force; set -e __tcz_pe_partial
__tcz_popup_emit $EQA >/dev/null
set -g __t10_eq_screen $EQA
for nxt in EQB EQEDIT EQEDIT2 EQA EQNOTE EQSEED EQCOLLAPSE EQSTATE EQA
    __t10_eq_apply (__t10_eq_emit_raw $$nxt)
end
set -g __t10_eq_chaindiff 0
for i in (seq 52)
    test "$__t10_eq_screen[$i]" = "$EQA[$i]"; or set __t10_eq_chaindiff (math $__t10_eq_chaindiff + 1)
end
t "emit: equivalence — 9 chained partial paints still land on the right screen" 0 $__t10_eq_chaindiff

# --- the full-paint path stays byte-identical to the pre-branch emission ----
function __t10_eq_oldpaint --description 'the pre-branch inline whole-frame emission, verbatim from 19416e3 — kept ONLY as a regression anchor for the assertion below'
    set -l rows $argv
    printf '\e[?2026h\e[H'
    test (count $rows) -gt 1; and printf '%s\e[K\n' $rows[1..-2]
    printf '%s\e[K' $rows[-1]
    printf '\e[J\e[?2026l'
end
set -g __t10_eq_f1 (mktemp); set -g __t10_eq_f2 (mktemp)
__t10_eq_oldpaint $EQA >$__t10_eq_f1
set -e __tcz_pe_prev; set -e __tcz_pe_force; set -e __tcz_pe_partial
__tcz_popup_emit $EQA >$__t10_eq_f2
t "emit: equivalence — full-paint path is byte-identical to the pre-branch emission" 0 (cmp -s $__t10_eq_f1 $__t10_eq_f2; echo $status)
rm -f $__t10_eq_f1 $__t10_eq_f2

# --- manual scheme recompute in seed-edit mode -------------------------------
# The seed editor used to regenerate every visible scheme ~0.7s after typing
# stopped. The user asked for that to become manual: while you are dialling in
# a colour you are not looking at the schemes, so the 310-800ms regeneration
# was being paid unasked and at the moment it was least wanted. `a` — which is
# apply-preview while browsing and was silently reachable (ungated) while
# editing, pushing a scheme to the REAL bar mid-slider-drag — now means
# "recompute the strips from this seed" inside edit mode, and the strips render
# dimmed until it is pressed.
set -g __t11_hex '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
set -g __t11_esc (printf '\e')

# (1) a stale row must render differently from a fresh one, and carry SGR 2.
__tcz_thp_cacheclear
set -g __t11_fresh (__tcz_thp_row "$__t11_hex" scheme1 0 0)
set -g __t11_dim (__tcz_thp_row "$__t11_hex" scheme1 0 0 '' 1)
t "stale: a dimmed row differs from a fresh one" 1 (test "$__t11_fresh" != "$__t11_dim"; and echo 1; or echo 0)
t "stale: the dimmed row carries the faint attribute" 1 (string match -qr -- "$__t11_esc"'\[2m' "$__t11_dim"; and echo 1; or echo 0)
t "stale: a fresh row does NOT carry it" 0 (string match -qr -- "$__t11_esc"'\[2m' "$__t11_fresh"; and echo 1; or echo 0)

# (2) THE one that matters: the row cache is keyed by index+selected+current.
# If dim is not in that key, the second call here returns the CACHED bright row
# and the whole feature is invisible on screen while every other assertion
# stays green.
__tcz_thp_cacheclear
set -g __t11_c1 (__tcz_thp_row "$__t11_hex" scheme1 0 0 7)
set -g __t11_c2 (__tcz_thp_row "$__t11_hex" scheme1 0 0 7 1)
t "stale: the row cache key includes the dim state" 1 (test "$__t11_c1" != "$__t11_c2"; and echo 1; or echo 0)

# (3) the editing legend advertises the key.
set -g __t11_body (functions __tcz_theme_picker | string match -rv '^\s*#' | string collect)
set -g __t11_lines (string split \n -- "$__t11_body")
t "recompute: picker body extraction is non-empty" 1 (test -n "$__t11_body"; and echo 1; or echo 0)
t "recompute: the editing legend advertises a" 1 (string match -r "channel.*a schemes" -- $__t11_lines | count)

# (4) NON-REGRESSION GUARD (passes before AND after): adding a sixth pair must
# not grow the editing legend, or STATIC_EDIT silently stops describing the
# frame and the popup overflows its own height. An `A auto` pair did exactly
# that once. Do not report this as vacuous.
t "recompute: the editing legend is still 2 rows with six pairs" 2 (count (__tcz_thp_leg 3 '↑↓' channel '←→' adjust t 'type hex' a schemes '⏎' keep esc revert))
t "recompute: STATIC_EDIT is still 22" 22 (string match -rg 'set -l STATIC_EDIT (\d+)' -- "$__t11_body")

# (5) `a` must be gated on edit mode. Ungated it applies a scheme to the real
# bar mid-drag, which is the config-vs-adoption hole this closes.
set -g __t11_aarm (string match -r 'case a\n(.|\n)*?case enter' -- "$__t11_body" | string collect)
t "recompute: the case a arm was extracted" 1 (test -n "$__t11_aarm"; and echo 1; or echo 0)
t "recompute: case a branches on editing" 1 (string match -q '*editing*' -- "$__t11_aarm"; and echo 1; or echo 0)
t "recompute: case a also recomputes when merely stale (so b-ing out is not a dead end)" 1 (string match -q '*seeddirty*' -- "$__t11_aarm"; and echo 1; or echo 0)
t "recompute: case a still reaches apply-preview when not editing" 1 (string match -q '*__tcz_thp_apply_now*' -- "$__t11_aarm"; and echo 1; or echo 0)
# Whole-branch review I2: the bare __tcz_thp_reload call moved into the
# shared __tcz_thp_seedbatch (reload+reanchor+roll-rebuild, one place for
# every seed-changing call site) -- __tcz_thp_reload no longer appears
# textually inside case a's own arm at all.
t "recompute: case a reloads (via seedbatch) when editing" 1 (string match -q '*__tcz_thp_seedbatch*' -- "$__t11_aarm"; and echo 1; or echo 0)

# (6) the settle poll must no longer arm on a seed edit — that IS the auto
# batch. Its other two clauses (the change-flash and the partial-paint
# self-heal) must survive untouched.
set -g __t11_gate (string match -r 'if test -n "\$flashfield"[^\n]*' -- "$__t11_body" | string collect)
t "recompute: the settle gate was extracted" 1 (test -n "$__t11_gate"; and echo 1; or echo 0)
t "recompute: the settle gate no longer arms on a seed edit" 0 (string match -q '*seeddirty*' -- "$__t11_gate"; and echo 1; or echo 0)
t "recompute: the settle gate still arms on a partial paint (self-heal)" 1 (string match -q '*__tcz_pe_partial*' -- "$__t11_gate"; and echo 1; or echo 0)

# (7) esc while editing REVERTS the seed to the one the strips were already
# computed from, so they are fresh again — not stale. Under the old deferred
# batch this arm set seeddirty=1 to re-arm the reload; with the batch gone,
# leaving it set would dim strips that are actually correct, and `a` would be
# needed to undim something that never went stale.
set -g __t11_raw (functions __tcz_theme_picker | string collect)
set -g __t11_escarm (string match -r '# BEGIN edit-esc(.|\n)*?# END edit-esc' -- "$__t11_raw" | string collect)
t "recompute: the edit-esc arm was extracted" 1 (test -n "$__t11_escarm"; and echo 1; or echo 0)
# Staleness is derived from $stripseed, so the esc arm must not hand-maintain
# the flag at all — reverting $seed reports fresh or stale on its own,
# whichever is true, without this arm having to know which.
t "recompute: the edit-esc arm does not hand-maintain the stale flag" 0 (string match -q '*seeddirty*' -- "$__t11_escarm"; and echo 1; or echo 0)
# Whole-branch review I2: __tcz_thp_seedbatch adds a SECOND, independent
# occurrence of this exact comparison — it cannot reuse the outer loop's own
# $seeddirty, because seedbatch is also called from inside __tcz_thp_hexentry
# (a separate nested function running its OWN inner read loop), where the
# outer $seeddirty reflects whatever it was at the LAST full-loop iteration
# before hexentry was entered, not this call's own seed change. Each call
# site needs a fresh, self-contained check. 1 -> 2.
t "recompute: staleness is derived from the seed the strips were built from" 2 (string match -r 'test "\$seed" != "\$stripseed"' -- $__t11_lines | count)
t "recompute: every reload records the seed it built from" 1 (string match -r '^ *set stripseed \$seed$' -- $__t11_lines | count)

# (8) CRITICAL, found in review. __tcz_thp_reload is --no-scope-shadowing and
# WRITES $stripseed, so a `set -l stripseed` placed AFTER the init reload
# re-assigns that local straight back to empty. Every seed then differs from
# it, and the picker opens permanently stale: the whole list drawn faint and
# the first `a` swallowed recomputing strips that were already correct. Order
# is the whole property, so order is what this asserts.
set -g __t11_declpos (string match -r '^ *set -l stripseed' -- $__t11_lines | count)
t "recompute: stripseed is declared exactly once" 1 $__t11_declpos
set -g __t11_declline (contains -i -- (string match -r '^ *set -l stripseed.*' -- $__t11_lines)[1] $__t11_lines)
set -g __t11_initline (contains -i -- '    __tcz_thp_reload' $__t11_lines)
t "recompute: the init reload call was located" 1 (test -n "$__t11_initline"; and echo 1; or echo 0)
t "recompute: stripseed is declared BEFORE the init reload that writes it" 1 (test "$__t11_declline" -lt "$__t11_initline"; and echo 1; or echo 0)

# (9) IMPORTANT, found in review. __tcz_thp_cells separates its colour groups
# with SGR 0, which resets INTENSITY too — so one leading faint died at the
# first group boundary and only 6 of 26 columns actually dimmed (1 of 26 on the
# cursor row). The row must re-arm the attribute after EVERY reset it contains.
set -g __t11_rst (__tcz_theme reset)
set -g __t11_dimrow (__tcz_thp_row "$__t11_hex" myscheme 0 0 '' 1)
set -g __t11_orphans (math (string replace -a -- "$__t11_rst"(printf '\e[2m') '' "$__t11_dimrow" | string split -- "$__t11_rst" | count) - 1)
t "stale: a dimmed row leaves no reset un-rearmed" 0 $__t11_orphans
# ...and the re-arm must be a real faint, not one cancelled in the same breath
t "stale: the faint is never immediately cancelled" 0 (string match -a -- '*'(printf '\e[2m')"$__t11_rst"'*' "$__t11_dimrow" | count)
set -g __t11_selrow (__tcz_thp_row "$__t11_hex" myscheme 1 0 '' 1)
t "stale: the CURSOR row dims too (it was the worst case)" 0 (math (string replace -a -- "$__t11_rst"(printf '\e[2m') '' "$__t11_selrow" | string split -- "$__t11_rst" | count) - 1)

# (10) IMPORTANT, found in review. Two one-line mutations of shipped code each
# deleted half the feature with the whole suite green: dropping `set seeddirty
# 0` turns staleness into a one-way latch (stale forever, `a` never applies
# again), and passing a literal 0 as the row's dim argument means nothing ever
# dims. Pin the real derivation block and the real call site.
set -g __t11_deriv (string match -r '# BEGIN stale-derive(.|\n)*?# END stale-derive' -- "$__t11_raw" | string collect)
t "recompute: the derivation block is uniquely anchored and non-empty" 1 (test -n "$__t11_deriv"; and echo 1; or echo 0)
function __t11_derive --argument-names seed stripseed --description 'eval the REAL loop-top staleness derivation (BEGIN/END stale-derive) instead of re-implementing it, so a change to either of its two lines is visible here.'
    set -l seeddirty ignored
    eval $__t11_deriv
    echo $seeddirty
end
t "derive: a seed matching the strips reads FRESH" 0 (__t11_derive '#112233' '#112233')
t "derive: a seed differing from the strips reads STALE" 1 (__t11_derive '#112233' '#445566')
t "derive: it RESETS — staleness is not a one-way latch" 0 (__t11_derive '#112233' '#112233')
t "recompute: the draw passes the live flag to the row builder, not a literal" 1 (string match -r '__tcz_thp_row .*\$idx \$seeddirty\)' -- $__t11_lines | count)
t "recompute: a says what it did" 1 (string match -q '*schemes rebuilt*' -- "$__t11_aarm"; and echo 1; or echo 0)

# --- the picker routes BOTH its frames through the emitter -------------------
set -g __t10_body (functions __tcz_theme_picker | string match -rv '^\s*#' | string collect)
t "wiring: picker body extraction is non-empty" 1 (test -n "$__t10_body"; and echo 1; or echo 0)
set -g __t10_bodylines (string split \n -- "$__t10_body")

set -g __t10_calls (string match -r '__tcz_popup_emit ' -- $__t10_bodylines | count)
t "wiring: picker calls the emitter at all three of its screens (the frame, hex entry, too small)" 3 $__t10_calls

set -g __t10_inline (string match -r '2026h' -- $__t10_bodylines | count)
t "wiring: no inline whole-frame paint remains in the picker" 0 $__t10_inline

# The emitter's memoized __tcz_pe_prev is process-global, but each of these
# three handovers hands the terminal to (or back from) a screen with
# DIFFERENT content that the emitter has no way to know about — the exact
# cross-call state-bleed class that broke __t9_hexentry_rows and
# __t9_hexentry_no_trailing_nl above when THEY shared emitter state across
# calls. Both forces are redundant-by-construction today (a fresh
# fish --no-config popup starts with __tcz_pe_prev unset, and the admission
# floor means the main frame's row count can never equal hex-entry's, so the
# geometry guard alone already forces a whole paint) — cheap insurance kept
# on purpose, not dead code to prune. Source-anchored, bounded to the picker
# body like the wiring guards above; Task 1 already proves the flag works
# behaviourally, so this only proves the picker still SETS it at all three
# handover sites plus the one entry-time reset.
# picker-partial-repaint Task 3 adds a FOURTH occurrence — the self-heal
# block's own `__tcz_pe_force 1` — which is not a handover at all (no screen
# hand-off happens; it forces a whole repaint of the SAME frame once input
# settles after a partial paint). The self-heal block's own content is
# pinned separately below.
#
# final review (Minor 6): a bare total count over the whole body cannot tell
# a real regression from a wash — delete one of the three handover forces,
# add a stray `__tcz_pe_force 1` anywhere else in the body, and the total
# stays 4 while this guard stays green. Split it: count occurrences INSIDE
# the # BEGIN self-heal / # END self-heal markers separately from those
# OUTSIDE. This needs the body BEFORE comment-stripping (the markers are
# comments, already gone from $__t10_body/$__t10_bodylines above) — same
# extraction technique the self-heal block below uses, computed fresh here
# because this block runs first in file order.
set -g __t10_rawbody (functions __tcz_theme_picker | string collect)
set -g __t10_healraw (string match -r '# BEGIN self-heal(.|\n)*?# END self-heal' -- "$__t10_rawbody" | string collect)
t "wiring: the raw self-heal block extraction is non-empty (guard precondition)" 1 (test -n "$__t10_healraw"; and echo 1; or echo 0)
# `string replace` on a pattern spanning multiple lines against a multi-line
# STRING returns one OUTPUT ITEM PER RESULTING LINE (the self-heal region
# collapses to one empty line where it was cut out) — that is a fish LIST
# already, so piping it straight into the comment filter is correct, no
# re-collect/re-split needed.
# Task 8 adds a fifth, a resize (# BEGIN size-follow / # END size-follow): cut out and counted the same way.
# It is cut first, collected back into one string, so the self-heal cut still sees a multi-line string.
set -g __t10_sizeraw (string match -r '# BEGIN size-follow(.|\n)*?# END size-follow' -- "$__t10_rawbody" | string collect)
t "wiring: the raw size-follow block extraction is non-empty (guard precondition)" 1 (test -n "$__t10_sizeraw"; and echo 1; or echo 0)
set -l __t10_nosize (string replace -- "$__t10_sizeraw" '' "$__t10_rawbody" | string collect)
set -g __t10_outsidestripped (string replace -- "$__t10_healraw" '' "$__t10_nosize" | string match -rv '^\s*#')
set -g __t10_healstripped (string split \n -- "$__t10_healraw" | string match -rv '^\s*#')
set -g __t10_forcecount_out (string match -r '__tcz_pe_force 1' -- $__t10_outsidestripped | count)
set -g __t10_forcecount_heal (string match -r '__tcz_pe_force 1' -- $__t10_healstripped | count)
set -l __t10_forcecount_size (string split \n -- "$__t10_sizeraw" | string match -rv '^\s*#' | string match -r '__tcz_pe_force 1' | count)
t "wiring: the picker forces a whole paint at all three handover sites" 3 $__t10_forcecount_out
t "wiring: the self-heal block forces its own whole paint (the fourth occurrence, counted separately so a handover regression can't hide behind it)" 1 $__t10_forcecount_heal
t "wiring: a resize forces its own whole paint (the fifth, counted separately like self-heal)" 1 $__t10_forcecount_size

set -g __t10_prevreset (string match -r 'set -e __tcz_pe_prev' -- $__t10_bodylines | count)
t "wiring: the picker discards the emitter's stale frame at entry" 1 $__t10_prevreset

# --- the settle poll also heals a partially-painted screen -------------------
# NB: un-stripped body. The BEGIN/END markers are comments, so the
# comment-stripped $__t10_body from the wiring block above cannot see them.
set -g __t10_raw (functions __tcz_theme_picker | string collect)
t "self-heal: raw picker body extraction is non-empty" 1 (test -n "$__t10_raw"; and echo 1; or echo 0)

set -g __t10_heal (string match -r '# BEGIN self-heal(.|\n)*?# END self-heal' -- "$__t10_raw" | string collect)
t "self-heal: the marked block exists" 1 (test -n "$__t10_heal"; and echo 1; or echo 0)
t "self-heal: it forces a whole repaint" 1 (string match -q '*__tcz_pe_force 1*' -- "$__t10_heal"; and echo 1; or echo 0)
t "self-heal: it clears the partial flag, which is what stops it looping" 1 (string match -q '*__tcz_pe_partial 0*' -- "$__t10_heal"; and echo 1; or echo 0)

# The gate must arm on a partial paint IN ADDITION to the two existing
# conditions. flashfield and seeddirty are deliberately independent — three
# sibling key arms clear flashfield on unrelated keypresses, and coupling them
# once silently cancelled a pending seed batch. Assert all three survive.
# The extraction anchors on flashfield ONLY. It used to require the seeddirty
# clause too, which made it break the day that clause was legitimately removed
# (manual scheme recompute, 2026-08-22) — taking the partial-paint assertion
# below down with it, since both read this same variable. Anchor on the part
# that is load-bearing for THIS block, not on the whole line as it happened to
# read the day it was written.
set -g __t10_gate (string match -r 'if test -n "\$flashfield"[^\n]*' -- "$__t10_raw" | string collect)
t "self-heal: the settle gate still tests flashfield" 1 (test -n "$__t10_gate"; and echo 1; or echo 0)
t "self-heal: the settle gate also arms on a partial paint" 1 (string match -q '*__tcz_pe_partial*' -- "$__t10_gate"; and echo 1; or echo 0)

# --- review I-2: a keyed call to a zero-output builder must emit ZERO bytes,
# not a stray blank line. __tcz_thp_tabstrip_uncached returns nothing on its
# early-return paths (non-hex tabshex — every non-ShellFish client — or an
# empty title); __tcz_thp_leg_uncached returns nothing when its remaining
# pairs are STILL malformed after a valid --cachekey= sentinel is stripped.
# `set -l x (cmd)` cannot see the difference (fish strips a trailing
# newline either way, collapsing "0 bytes" and "1 byte" to the same captured
# value) — piping straight to `wc -c` on the RAW stream is what the
# reviewer measured with, and what actually discriminates the bug.
set -l tabUncachedBytes (__tcz_thp_tabstrip_uncached notahex '#f5f5f5' title 50 | wc -c)
set -l tabCachedMiss (__tcz_thp_tabstrip notahex '#f5f5f5' title 50 zk1 | wc -c)
set -l tabCachedHit (__tcz_thp_tabstrip notahex '#f5f5f5' title 50 zk1 | wc -c)
t "staticcache: tabstrip keyed zero-output matches uncached (miss)" "$tabUncachedBytes" "$tabCachedMiss"
t "staticcache: tabstrip keyed zero-output matches uncached (hit)"  "$tabUncachedBytes" "$tabCachedHit"

set -l legUncachedBytes (__tcz_thp_leg_uncached 3 a b c | wc -c)
set -l legCachedMiss (__tcz_thp_leg 3 a b c --cachekey=zk1 | wc -c)
set -l legCachedHit (__tcz_thp_leg 3 a b c --cachekey=zk1 | wc -c)
t "staticcache: leg keyed zero-output (malformed+key) matches uncached (miss)" "$legUncachedBytes" "$legCachedMiss"
t "staticcache: leg keyed zero-output (malformed+key) matches uncached (hit)"  "$legUncachedBytes" "$legCachedHit"

# --- review M-5: the --cachekey= sentinel is collision-free by convention,
# not construction -- pinned, not fixed (disallowing that literal substring
# in every real description everywhere would be a worse trade than the
# limitation itself, which is not reachable from any production call site
# today: both real callers pass a fixed, hardcoded pair list).
t "staticcache: leg --cachekey= sentinel is convention not construction (known limitation)" '' (__tcz_thp_leg 2 k1 d1 k2 '--cachekey=oops')

# --- Task 9: collapsing from below the header, run for real -----------------
# Task 8's coverage of "collapsing lands sel/n in range" was a SOURCE-TEXT
# GREP over the case-m handler (see the RB7-style "reload composes"
# assertions above), not an execution — grep cannot see whether $sel actually
# ends up in bounds after the toggle. Extract the case-m body itself with awk
# (same technique as $RB7 above) and eval it for real, starting EXPANDED with
# the cursor on a hidden row (sel=30 is index 31 of 42 — inside the 28
# appended "rest" rows, since ndefault=14), then pressing m once.
# mono-only picker toggle (Task 2 of the picker feature) wrapped case m's
# whole body in an "if mono_only ... else ... end" (the mono grid has no
# curated-14 subset to expand/collapse, so m goes quiet there instead) — the
# body no longer ends at a bare "set flashfield ''" with nothing further to
# close, so the old content-marker end pattern would stop one line short of
# the if's own closing "end" and leave $CASEM9 syntactically unclosed. Bound
# by the NEXT case label instead (same "start/exit on adjacent case labels"
# idiom $cz8/CASEZ6/CASET5 already use below) — case M is the very next
# label after case m, so this captures the complete arm, if/else included.
set -g CASEM9 (awk '/^            case M$/{exit} /^            case m$/{f=1} f{print}' $catfile | string collect)
t "case-m body extraction is non-empty" 1 (test -n "$CASEM9"; and echo 1; or echo 0)
# `case` is a switch-only builtin: eval'ing the extracted body alone is a
# RUNTIME error ("'case' builtin not inside of switch block"), because eval
# parses its argument as an independent script — a REAL switch statically
# wrapped around the eval CALL does not splice into it (a switch's direct
# child must itself be a literal `case` at parse time, and $CASEM9 is only
# known at runtime). So the switch wrapper has to be part of the SAME
# eval'd string as the case-m body, not a real switch surrounding the call.
set -g CASEM9WRAP "switch m
$CASEM9
end"
function __t9_case_m --description 'run the REAL case-m handler (via $CASEM9WRAP) against a throwaway scope that declares every local the body reads or writes, with the REAL __tcz_thp_reload already global (eval\'d from $RB7 above). Starts EXPANDED (14 curated + 28 more) with sel=30, presses m once (collapse), prints "<sel>\n<n>".'
    set -l seed '#5f772b'
    set -l expanded 1
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    set -l cachekeys
    set -l cacheblobs
    set -l flashfield ''
    __tcz_thp_reload
    set -l n (count $toks)
    set -l sel 30
    eval $CASEM9WRAP
    printf '%s\n' $sel $n
end
set -g CASEMRES9 (__t9_case_m)
t "case m collapse from a hidden row: sel lands in range, not stale" 13 $CASEMRES9[1]
t "case m collapse from a hidden row: n reflects the collapsed catalog" 14 $CASEMRES9[2]

# --- mono-only picker toggle (Task 2 of the picker feature): m goes quiet --
# m filters curated-vs-all, which is meaningless against the flat 36-row mono
# grid (it sits outside the curated-14 mechanism entirely — see
# __tmux_lives_theme_mono_grid's own docstring). Reusing $CASEM9WRAP (fixed
# above to bound on the next case label, not a content marker) drives the
# SAME real body this file already proved collapses/expands the catalog when
# mono_only is off — this proves the OTHER branch of that same if/else: with
# mono_only=1, __tcz_thp_reload is stubbed as a call counter, since a
# source-grep cannot see whether an if-gated call actually fires at runtime —
# exactly the class of bug this project's own SDD lessons warn never survives
# a link-by-link-only review.
set -g __t2mq_real_reload (functions __tcz_thp_reload | string collect)
set -g __t2mq_reloads 0
function __tcz_thp_reload; set -g __t2mq_reloads (math $__t2mq_reloads + 1); end
function __t2_case_m_mono_quiet --description 'run the REAL case-m handler (via $CASEM9WRAP) against a throwaway scope with mono_only=1. Prints "<sel>\t<n>\t<reload calls>\t<note>".'
    set -l seed '#5f772b'
    set -l expanded 1
    set -l mono_only 1
    set -l toks scheme1 scheme2 scheme3
    set -l pals 'p1' 'p2' 'p3'
    set -l fgs '#111111' '#111111' '#111111'
    set -l tabsfgs '#111111' '#111111' '#111111'
    set -l recipes 'mono|0.55|0.11|0.50|deep' 'mono|0.50|0.17|0.55|bright' 'mono|0.30|0.15|0.75|centre'
    set -l n 3
    set -l sel 1
    set -l note ''
    set -g __t2mq_reloads 0
    eval $CASEM9WRAP
    printf '%s\t%s\t%s\t%s\n' $sel $n $__t2mq_reloads "$note"
end
set -g T2MQ (string split \t -- (__t2_case_m_mono_quiet))
t "m while mono-only: sel unchanged" 1 $T2MQ[1]
t "m while mono-only: n unchanged (list not reloaded/swapped)" 3 $T2MQ[2]
t "m while mono-only: genuinely inert, never reaches reload" 0 $T2MQ[3]
t "m while mono-only: note says so" yes (string match -q '*mono-only*' -- $T2MQ[4]; and echo yes; or echo no)
functions -e __tcz_thp_reload
eval $__t2mq_real_reload

# --- mono-only picker toggle (Task 2): M is dispatched and reaches reload --
# (the one path to __tcz_thp_cacheclear — see __tcz_thp_reload's own
# docstring). M sits immediately after m and before o in the switch, so the
# same "start/exit on the next case label" idiom CASEM9 was just fixed to use
# bounds it precisely.
set -g CASEMONO9 (awk '/^            case o$/{exit} /^            case M$/{f=1} f{print}' $catfile | string collect)
t "case-M body extraction is non-empty" 1 (test -n "$CASEMONO9"; and echo 1; or echo 0)
set -g CASEMONO9WRAP "switch M
$CASEMONO9
end"
function __t2_case_M --description 'run the REAL case-M handler (via $CASEMONO9WRAP) against a throwaway scope, with __tcz_thp_reload stubbed as a call counter that also mutates $toks (so $n, set for real by case Ms own body right after the stubbed call, is observably derived from ITS output, not left stale). Prints "<mono_only>\t<sel>\t<n>\t<reload calls>\t<note>".'
    set -l mono_only 0
    set -l toks scheme1 scheme2 scheme3
    set -l n 3
    set -l sel 2
    set -l note ''
    set -g __t2M_reloads 0
    eval $CASEMONO9WRAP
    printf '%s\t%s\t%s\t%s\t%s\n' $mono_only $sel $n $__t2M_reloads "$note"
end
set -g __t2M_real_reload (functions __tcz_thp_reload | string collect)
function __tcz_thp_reload --no-scope-shadowing
    set -g __t2M_reloads (math $__t2M_reloads + 1)
    set toks w x y z
end
set -g T2M (string split \t -- (__t2_case_M))
t "case M: flips mono_only on" 1 $T2M[1]
t "case M: resets the cursor to the top" 0 $T2M[2]
t "case M: n reflects the reload's own output (4), not left stale at 3" 4 $T2M[3]
t "case M: reaches the reload (the one path to cacheclear)" 1 $T2M[4]
t "case M: note mentions mono-only" yes (string match -q '*mono-only*' -- $T2M[5]; and echo yes; or echo no)
functions -e __tcz_thp_reload
eval $__t2M_real_reload

# ---------------------------------------------------------------------
# review finding 3: `islive` ignored a previewed-but-uncommitted seed change,
# and never credited previewing the off row when the persisted theme is
# genuinely off. Driven through the REAL draw block via $DRAWTEXT9 (same
# technique as the frame proof above, since `islive` is a `set -l` local to
# that same loop and `eval` — not `source` — lets it survive for inspection)
# rather than re-implementing the liveness logic to test against.
# ---------------------------------------------------------------------
function __t9_islive --argument-names focus sel2 n sel previewed anch_theme seed anch_seed --description 'eval the REAL draw block against a given picker state; returns the $islive it produced.'
    set -l BORDER (__tcz_theme border)
    set -l BRAND (__tcz_theme brand)
    set -l KEY (__tcz_theme key)
    set -l MUTED (__tcz_theme muted)
    set -l SELBG (__tcz_theme sel-bg)
    set -l RST (__tcz_theme reset)
    set -l IW 50
    set -l WIN 11
    set -l host somehost
    set -l chiptitle ''
    set -l note 'a note'
    set -l seedfg '#f5f5f5'
    set -l legacy '#444444'
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    set -l anchpal '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
    test "$anch_theme" = off; and set anchpal ''
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    for i in (seq $n)
        set -a toks "scheme$i"
        set -a pals '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
        set -a fgs '#f5f5f5'
        set -a tabsfgs '#f5f5f5'
        set -a recipes 'mono|0.55|0.11|0.50|deep'
    end
    set -l flashfield ''
    eval $DRAWTEXT9
    echo $islive
end
t "islive: unchanged seed, no preview -> live"                     1 (__t9_islive list  0 14 0 0 mono '#111111' '#111111')
t "islive: previewed seed change, no apply yet -> NOT live"        0 (__t9_islive list  0 14 0 0 mono '#111111' '#222222')
t "islive: previewing a listed scheme -> not live"                 0 (__t9_islive list  0 14 0 1 mono '#111111' '#111111')
t "islive: previewing the current row itself -> live"              1 (__t9_islive state 0 14 0 2 mono '#111111' '#111111')
t "islive: previewing off while persisted is off -> live"          1 (__t9_islive state 1 14 0 1 off  '#111111' '#111111')
t "islive: previewing off while persisted is a scheme -> not live" 0 (__t9_islive state 1 14 0 1 mono '#111111' '#111111')

# ---------------------------------------------------------------------
# review finding 4: the state row must name the CATALOG ENTRY whose recipe
# matches the anchor (e.g. "mono soft"), not the bare relationship (e.g.
# "mono") — several catalog rows share a relationship, so the row whose whole
# job is "what do I have" would otherwise be ambiguous about place/mode.
# Falls back to the bare relationship when no catalog row matches (e.g. a
# CLI-only --place low|high config, which has no catalog row at all).
# Task 7 (v6 recipes): the anchor tuple grew from (relationship, place, mode)
# to the full five-field recipe (mode, lspan, peakc, peakpos, arrangement),
# so the harness now takes 5 args and the synthetic catalog carries 5-field
# recipes to match.
# ---------------------------------------------------------------------
function __t9_anchname --argument-names anch_theme anch_lspan anch_peakc anch_peakpos anch_arr --description 'eval the REAL draw block with a caller-controlled catalog (toks/recipes) and return the $anchname it resolved for the state row.'
    set -l BORDER (__tcz_theme border)
    set -l BRAND (__tcz_theme brand)
    set -l KEY (__tcz_theme key)
    set -l MUTED (__tcz_theme muted)
    set -l SELBG (__tcz_theme sel-bg)
    set -l RST (__tcz_theme reset)
    set -l IW 50
    set -l WIN 11
    set -l host somehost
    set -l chiptitle ''
    set -l note 'a note'
    set -l seed '#5f772b'
    set -l seedfg '#f5f5f5'
    set -l legacy '#444444'
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    set -l anchpal '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
    test "$anch_theme" = off; and set anchpal ''
    set -l focus state
    set -l sel2 0
    set -l sel 0
    set -l previewed 0
    set -l toks catalogA catalogB
    set -l pals '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6' '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
    set -l fgs '#f5f5f5' '#f5f5f5'
    set -l tabsfgs '#f5f5f5' '#f5f5f5'
    set -l recipes 'mono|0.55|0.11|0.50|deep' 'triadic|0.40|0.15|0.60|bright'
    set -l n 2
    set -l flashfield ''
    eval $DRAWTEXT9
    echo $anchname
end
t "current row names the catalog entry, not the bare relationship" catalogA (__t9_anchname mono 0.55 0.11 0.50 deep)
t "current row names a different catalog entry sharing no relationship" catalogB (__t9_anchname triadic 0.40 0.15 0.60 bright)
t "current row falls back to the relationship when no catalog row matches" triadic (__t9_anchname triadic 0.99 0.15 0.60 bright)

# --- Task 4: edit mode ----------------------------------------------------------
set -g PB4 (awk '/^function __tcz_theme_picker/,/^end$/' $catfile | string collect)
t "picker body extraction is non-empty" 1 (test -n "$PB4"; and echo 1; or echo 0)
t "b toggles an edit mode" yes (string match -qr 'set editing' -- "$PB4"; and echo yes; or echo no)
t "arrows are mode-dependent" yes (string match -qr 'test "\$editing" = 1' -- "$PB4"; and echo yes; or echo no)
# The esc-in-edit-mode arm must clear the mode WITHOUT leaving the loop. Bound the
# grep to the arm itself: an unanchored multiline pattern over a 700-line body
# matches something the moment edit mode exists at all and proves nothing.
# Anchor on the two unique markers the implementation must place around it.
set -g ESCARM4 (string match -r 'BEGIN edit-esc(.|\n)*?END edit-esc' -- "$PB4")
t "edit-esc arm is uniquely anchored and non-empty" 1 (test -n "$ESCARM4"; and echo 1; or echo 0)
t "edit-esc arm clears the mode" 1 (string match -ra 'set editing 0' -- "$ESCARM4" | count)
t "edit-esc arm does not break the loop" 0 (string match -ra '\bbreak\b' -- "$ESCARM4" | count)
# The drain-hang guard is load-bearing and has been hit for real.
set -g DR4 (string match -ra 'stty min 0 time' -- "$PB4" | count)
t "drain loops re-assert non-blocking mode" yes (test $DR4 -ge 2; and echo yes; or echo no)

# --- Task 4 review fix: behavioural coverage for the arrow/toggle/esc dispatch ----
# Review finding: every assertion above is a SOURCE-TEXT GREP over $PB4 — none of
# them RUN the dispatch. The reviewer mutation-proved all 9 stay green under 5 real
# breakages (deleting the editing branch from case up/down/pgup/pgdn, deleting case
# left/right's editing guard, breaking the 255 clamp, swapping `set seed $editseed`
# for `set seed $anch_seed` in the esc arm, and unbinding the toggle from case b) —
# because e.g. the literal text `test "$editing" = 1` still occurs elsewhere even
# after the branch that matters is deleted. Same technique as $RB7/$CASEM9/$DRAWTEXT9
# above: extract the real arms by content-bounded awk range, assert each extraction
# is non-empty FIRST (an empty range makes every guard built on it vacuous — the
# same reasoning the BEGIN/END edit-esc markers exist for), stub
# __tcz_popup_readkey from a scripted token queue plus a no-op stty, and eval the
# wrapped arm for real against seeded locals. eval, not source: source opens its own
# local scope, so a `set -l` inside would not survive the call returning — these
# arms mutate the CALLER's locals (chan/seedr/seedg/seedb/seed/sel/sel2), which only
# works through eval running inline in the harness function's own scope.
#
# Extraction variables that a later-defined harness function references via `eval`
# MUST be `-g` (global) — a top-level `set -l` is invisible inside a function
# defined afterward (no dynamic scoping in fish). This bit during development: an
# early draft declared one extraction `-l`, and `eval` of an unset variable is a
# silent no-op (zero arguments) — no error, no crash, just the arm never running at
# all. Caught only by printing the "before"/"after" value and seeing them identical.
set -g ARROWUD9 (awk '/^            case left right$/{exit} /^            case up down pgup pgdn$/{f=1} f{print}' $catfile | string collect)
t "up/down arm extraction is non-empty" 1 (test -n "$ARROWUD9"; and echo 1; or echo 0)
set -g ARROWLR9 (awk '/^            case m$/{exit} /^            case left right$/{f=1} f{print}' $catfile | string collect)
t "left/right arm extraction is non-empty" 1 (test -n "$ARROWLR9"; and echo 1; or echo 0)
# `case` is switch-only (same constraint CASEM9WRAP documents above): the two arms
# extracted separately have to be spliced into ONE literal `switch $tok ... end`
# string and eval'd together, mirroring their real adjacency in the file — a real
# switch wrapping the eval CALL does not splice into it, since a switch's direct
# child must be a literal `case` at parse time and the body is only known at
# runtime. `\$tok` stays UNexpanded here (backslash-escaped) so it re-resolves at
# eval time against whichever `$tok` the calling harness function set that call —
# unlike $CASEM9WRAP's hardcoded "switch m", this wrapper is reused across many
# different token scenarios.
set -g ARROW9WRAP "switch \$tok
$ARROWUD9
$ARROWLR9
end"

set -g __t9_real_readkey (functions __tcz_popup_readkey | string collect)
function __tcz_popup_readkey --description 'test stub, temporarily REPLACING the real __tcz_popup_readkey (restored from $__t9_real_readkey below): pops the next token off the global $__t9_rkq queue each call (simulating a drain loop''s buffered reads); returns "other" once exhausted — a safe, deterministic drain terminator regardless of how many tokens a scenario actually queued.'
    if test (count $__t9_rkq) -gt 0
        echo $__t9_rkq[1]
        set -g __t9_rkq $__t9_rkq[2..-1]
    else
        echo other
    end
end
function stty
    # no-op: the real stty targets the actual terminal device, which has no
    # meaningful state to assert on here and may not even be present under the
    # test harness. The extracted arms call it only to toggle blocking mode
    # around a scripted read, which the stub queue above makes irrelevant.
end

function __t9_arrow --argument-names tok editing chan seedhex focus sel sel2 --description 'eval the REAL up/down/pgup/pgdn + left/right dispatch arms (via $ARROW9WRAP) against a throwaway scope that declares every local either arm reads or writes. Trailing argv (argv[8..]) seeds the readkey queue a drain loop consumes AFTER the initial keypress — e.g. two more "right" tokens simulates a 3-press held burst. Prints "<chan>\n<seedr>\n<seedg>\n<seedb>\n<seed>\n<sel>\n<sel2>" (one per line, so a caller can index a single field OR quote the whole capture for a space-joined equality check — both are used by the assertions below).'
    set -l seedr 0
    set -l seedg 0
    set -l seedb 0
    set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- $seedhex)
    if test (count $m) -eq 3
        set seedr (math "0x$m[1]")
        set seedg (math "0x$m[2]")
        set seedb (math "0x$m[3]")
    end
    set -l seed $seedhex
    set -l WIN 5
    set -l n 5
    set -g __t9_rkq $argv[8..-1]
    eval $ARROW9WRAP
    printf '%s\n' $chan $seedr $seedg $seedb $seed $sel $sel2
end

# Mode gate, both directions, for ↑↓ (item 1a/1b): active at editing=1 (chan moves,
# nothing else does), inert at editing=0 (chan is untouched, the pre-existing
# scheme-cursor logic runs exactly as before — proving the gate doesn't regress the
# code it wraps, not just that it exists).
set -g R_UD_UP1 (__t9_arrow up 1 2 '#5f772b' list 0 0)
t "editing=1: up moves chan down by one"        "1 95 119 43 #5f772b 0 0" "$R_UD_UP1"
set -g R_UD_DOWN1 (__t9_arrow down 1 2 '#5f772b' list 0 0)
t "editing=1: down moves chan up by one"        "3 95 119 43 #5f772b 0 0" "$R_UD_DOWN1"
set -g R_UD_DOWN0 (__t9_arrow down 0 2 '#5f772b' list 0 0)
t "editing=0: down leaves chan untouched, sel still moves" "2 95 119 43 #5f772b 1 0" "$R_UD_DOWN0"

# chan floor/ceiling at 1..3 (item: floor/ceiling), still under the active gate.
set -g R_CHFLOOR (__t9_arrow up 1 1 '#5f772b' list 0 0)
t "editing=1: chan floors at 1 (up from 1 stays 1)"   "1 95 119 43 #5f772b 0 0" "$R_CHFLOOR"
set -g R_CHCEIL (__t9_arrow down 1 3 '#5f772b' list 0 0)
t "editing=1: chan ceilings at 3 (down from 3 stays 3)" "3 95 119 43 #5f772b 0 0" "$R_CHCEIL"

# pgup/pgdn are no-ops while editing (item: pgup/pgdn no-ops) — there is no list to
# page; chan, seed, and sel/sel2 must all be exactly what they were.
set -g R_PGUP (__t9_arrow pgup 1 2 '#5f772b' list 0 0)
t "editing=1: pgup is a no-op"   "2 95 119 43 #5f772b 0 0" "$R_PGUP"
set -g R_PGDN (__t9_arrow pgdn 1 2 '#5f772b' list 0 0)
t "editing=1: pgdn is a no-op"   "2 95 119 43 #5f772b 0 0" "$R_PGDN"

# Mode gate, both directions, for ←→ (item 1c/1d): active at editing=1 (the seed
# channel moves), inert at editing=0 (the whole arm is a no-op — nothing moves).
set -g R_LR_RIGHT1 (__t9_arrow right 1 1 '#000000' list 0 0)
t "editing=1: right moves the R channel by +8" "1 8 0 0 #080000 0 0" "$R_LR_RIGHT1"
set -g R_LR_LEFT1 (__t9_arrow left 1 1 '#080000' list 0 0)
t "editing=1: left moves the R channel by -8"  "1 0 0 0 #000000 0 0" "$R_LR_LEFT1"
set -g R_LR_RIGHT0 (__t9_arrow right 0 1 '#000000' list 0 0)
t "editing=0: right is a no-op — seed unchanged" "1 0 0 0 #000000 0 0" "$R_LR_RIGHT0"

# ±8 per press (item) is the single-press cases directly above (8 and -8).
# picker-responsiveness Task 5: the coalescing drain used to SUM each queued
# token into delta (three "right" presses summing to +24), which meant a
# burst applied one large jump with no intermediate value ever drawn — there
# was nothing to stop on. It now DISCARDS the queued tokens instead, so a
# held key steps exactly once per frame regardless of burst depth: three
# coalesced right presses still move only +8, identical to a single press.
set -g R_LR_COALESCE (__t9_arrow right 1 1 '#000000' list 0 0 right right)
t "editing=1: three coalesced right presses still move only +8, not +24" "1 8 0 0 #080000 0 0" "$R_LR_COALESCE"

# Both clamps (item), plus hex well-formedness after each (item) — this is the
# direct discriminator for the reviewer's mutation 3 (255 -> 9999): an unclamped
# 258 prints as 3 hex digits ("102"), so $seed stops matching ^#[0-9a-f]{6}$ even
# before the numeric channel-value assertion catches the wrong number.
set -g R_LR_CLAMPHI (__t9_arrow right 1 1 '#fa0000' list 0 0)
t "editing=1: R channel clamps at the 255 ceiling (250+8)" "1 255 0 0 #ff0000 0 0" "$R_LR_CLAMPHI"
t "editing=1: seed stays a well-formed 6-hex-digit colour after the 255 clamp" yes (string match -qr '^#[0-9a-fA-F]{6}$' -- $R_LR_CLAMPHI[5]; and echo yes; or echo no)
set -g R_LR_CLAMPLO (__t9_arrow left 1 1 '#050000' list 0 0)
t "editing=1: R channel clamps at the 0 floor (5-8)" "1 0 0 0 #000000 0 0" "$R_LR_CLAMPLO"
t "editing=1: seed stays a well-formed 6-hex-digit colour after the 0 clamp" yes (string match -qr '^#[0-9a-fA-F]{6}$' -- $R_LR_CLAMPLO[5]; and echo yes; or echo no)

# --- Task 8: ↑↓/pgup/pgdn dispatch for focus=roll (rollat clamps within
# the history) --------------------------------------------------------------
# Reuses the SAME up/down/pgup/pgdn extraction ($ARROWUD9) the list/state
# tests above already drive — case z/tab live in a different arm and are
# untouched by this one, so no separate extraction is needed. A throwaway
# wrapper seeds focus=roll and a synthetic rollhist of <rollhistn> entries;
# rollat starts at <rollat0>.
function __t9_arrow_roll --argument-names tok rollhistn rollat0 --description 'eval the REAL up/down/pgup/pgdn dispatch arm (via a switch around $ARROWUD9) against a throwaway scope with focus=roll and a synthetic rollhist of <rollhistn> entries, rollat starting at <rollat0>. Prints the resulting rollat.'
    set -l editing 0
    set -l focus roll
    set -l chan 1
    set -l seedr 0
    set -l seedg 0
    set -l seedb 0
    set -l seed '#5f772b'
    set -l WIN 5
    set -l n 5
    set -l sel 0
    set -l sel2 0
    set -l rollhist
    for i in (seq $rollhistn)
        set -a rollhist "mono|0.55|0.13|0.50|deep"
    end
    set -l rollat $rollat0
    set -g __t9_rkq
    eval "switch \$tok
$ARROWUD9
end"
    echo $rollat
end
t "roll arrow: down steps rollat forward by one" 3 (__t9_arrow_roll down 5 2)
t "roll arrow: up steps rollat back by one" 1 (__t9_arrow_roll up 5 2)
t "roll arrow: down clamps at the newest (last) entry" 5 (__t9_arrow_roll down 5 5)
t "roll arrow: up clamps at the oldest (first) entry" 1 (__t9_arrow_roll up 5 1)
t "roll arrow: pgdn jumps by WIN, clamped to the last entry" 5 (__t9_arrow_roll pgdn 5 1)
t "roll arrow: pgup jumps by WIN, clamped to the first entry" 1 (__t9_arrow_roll pgup 5 5)

eval $__t9_real_readkey
functions -e stty

# case b (the toggle) and the edit-esc arm (esc's revert), run for real. The
# extraction's own existence is the discriminator for the reviewer's mutation 5
# (moving the toggle off case b onto some other key): if `case b` no longer appears
# literally at this indentation, the awk range below finds nothing and the
# non-empty assertion fails — the same mechanism that makes an empty range
# dangerous elsewhere is what catches this mutation.
set -g CASEB9 (awk '/^            case z$/{exit} /^            case b$/{f=1} f{print}' $catfile | string collect)
t "case-b body extraction is non-empty" 1 (test -n "$CASEB9"; and echo 1; or echo 0)
set -g CASEB9WRAP "switch \$tok
$CASEB9
end"
function __t9_caseb --argument-names focus editing seed --description 'eval the REAL case-b toggle body against seeded locals (chan/editseed start at sentinel values so an untouched-vs-touched distinction is visible; rows/STATIC_IDLE/STATIC_EDIT are seeded too — picker-legibility-autoapply Task 3s toggle now recomputes WIN on every press, and an unseeded rows/STATIC would make that a math error against undefined locals rather than a clean no-op). Prints "<editing> <chan> <editseed>".'
    set -l tok b
    set -l chan 9
    set -l editseed START
    set -l rows 52
    set -l STATIC_IDLE $STATIC9I
    set -l STATIC_EDIT $STATIC9E
    eval $CASEB9WRAP
    printf '%s %s %s\n' $editing $chan $editseed
end
set -g R_B_ENTER (__t9_caseb list 0 '#123456')
t "case b: entering sets editing=1, resets chan to 1, captures editseed from seed" "1 1 #123456" "$R_B_ENTER"
set -g R_B_LEAVE (__t9_caseb list 1 '#123456')
t "case b: a second press while editing clears editing, leaves chan/editseed untouched" "0 9 START" "$R_B_LEAVE"
set -g R_B_STATE (__t9_caseb state 0 '#123456')
t "case b: ignored entirely while focus is on the second list" "0 9 START" "$R_B_STATE"

# Task 3 (this plan): the toggle must RECOMPUTE WIN, not leave a stale value —
# a stale WIN is invisible to the frame proof, which always derives its own.
# WIN starts at an impossible sentinel (0, which cannot equal either real
# computed value at rows=52) so any post-eval value proves the arm wrote it,
# not that it happened to already agree by coincidence.
function __t9_caseb_win --argument-names editing --description 'eval the REAL case-b toggle body with WIN seeded to a sentinel, to prove the toggle recomputes it rather than leaving it stale. rows/STATIC_IDLE/STATIC_EDIT match the real function via the STATIC9I/STATIC9E extraction above. Prints the resulting $WIN.'
    set -l tok b
    set -l focus list
    set -l chan 9
    set -l editseed START
    set -l seed '#5f772b'
    set -l rows 52
    set -l STATIC_IDLE $STATIC9I
    set -l STATIC_EDIT $STATIC9E
    set -l WIN 0
    eval $CASEB9WRAP
    echo $WIN
end
t "case b: entering edit mode recomputes WIN (not left stale)" (math "52 - $STATIC9E") (__t9_caseb_win 0)
t "case b: leaving edit mode recomputes WIN (not left stale)" (math "52 - $STATIC9I") (__t9_caseb_win 1)

# The esc arm's own extraction, but eval-safe rather than grep-safe: $ESCARM4 above
# (unquoted `string match -r`) is a 10-element LIST — command substitution splits a
# multi-line match into one element per line — which is fine for a substring grep
# (quoting it re-joins with SPACES, and word boundaries survive that) but wrong for
# eval (space-joining would fold every comment into the code that follows it on the
# same "line"). `string collect` re-joins with real newlines instead, matching every
# other eval'd extraction on this file. The pattern also has to include the leading
# "# " — matching bare "BEGIN edit-esc" (skipping the comment marker, which
# $ESCARM4's pattern does) makes the FIRST eval'd line a bogus command invocation
# ("Unknown command: BEGIN") that still happens to leave the rest of the arm
# runnable, but prints an ugly trace on every green run for no reason.
set -g ESCBODY9 (string match -r '# BEGIN edit-esc(.|\n)*?# END edit-esc' -- "$PB4" | string collect)
t "edit-esc arm extraction (eval-safe) is non-empty" 1 (test -n "$ESCBODY9"; and echo 1; or echo 0)
function __t9_esc --argument-names seed editseed anch_seed --description 'eval the REAL edit-esc arm against seeded locals where editseed and anch_seed deliberately differ, so a swap between them is visible. rows/STATIC_IDLE are seeded so the arms own WIN recompute (picker-legibility-autoapply Task 3) does not spray a math error against undefined locals. Prints the resulting $seed.'
    set -l editing 1
    set -l rows 26
    set -l STATIC_IDLE $STATIC9I
    eval $ESCBODY9
    echo $seed
end
# This is the direct discriminator for the reviewer's mutation 4 (swapping
# `set seed $editseed` for `set seed $anch_seed`): editseed and anch_seed are
# deliberately different values below, so a swap changes the printed result.
t "esc restores from editseed, not anch_seed" '#111111' (__t9_esc '#999999' '#111111' '#222222')

# Task 3 (this plan): esc-while-editing must ALSO recompute WIN — the third of
# the three mode-change sites (b, ⏎, esc). Same sentinel technique as case b's
# WIN proof above: WIN starts at 0, which cannot equal the real idle value at
# rows=26, so any other value proves the arm wrote it.
function __t9_esc_win --description 'eval the REAL edit-esc arm with WIN seeded to a sentinel, to prove it recomputes rather than leaving WIN stale. Prints the resulting $WIN.'
    set -l editing 1
    set -l seed '#999999'
    set -l editseed '#111111'
    set -l anch_seed '#222222'
    set -l rows 26
    set -l STATIC_IDLE $STATIC9I
    set -l WIN 0
    eval $ESCBODY9
    echo $WIN
end
t "esc while editing recomputes WIN (not left stale)" (math "26 - $STATIC9I") (__t9_esc_win)

# review fix round: the identical hole existed at the THIRD mode-change site,
# case enter's editing branch (⏎ while editing) — found not by a test but by
# re-reading the diff, which is not a substitute for one. None of the 28
# `eval $…` sites in this file extracted that sub-range, so nothing would
# have caught it: commenting out its WIN recompute left both this suite and
# test-tmux-install.fish fully green. Same extraction technique as case b/esc
# — BEGIN/END markers around just the editing=1 branch (not the else, which
# ends in `break` and cannot be eval'd standalone outside a loop).
set -g ENTERBODY9 (string match -r '# BEGIN enter-edit(.|\n)*?# END enter-edit' -- "$SLB" | string collect)
t "enter-edit arm extraction is non-empty" 1 (test -n "$ENTERBODY9"; and echo 1; or echo 0)
function __t9_enter_win --description 'eval the REAL enter-while-editing arm (BEGIN/END enter-edit) with WIN seeded to a sentinel, to prove it recomputes rather than leaving WIN stale — same sentinel technique as case b/esc above. Prints the resulting $WIN.'
    set -l editing 1
    set -l rows 26
    set -l STATIC_IDLE $STATIC9I
    set -l WIN 0
    eval $ENTERBODY9
    echo $WIN
end
t "enter while editing recomputes WIN (not left stale)" (math "26 - $STATIC9I") (__t9_enter_win)

# ⏎ must also REBUILD the strips. The two seed keys divide as: `a` is "show me
# what this seed does" (recompute, stay in the editor), ⏎ is "this is the seed,
# apply it and let me out". Before this the arm only cleared the mode, so you
# left the editor with the strips still built from the PREVIOUS seed — dimmed,
# with `a` the only way back. Its own comment argued there was "nothing more to
# do" because ←→ commits straight into $seed, which is true of $seed and false
# of everything derived from it.
# Whole-branch review I2: the arm's own two direct calls moved into the
# shared __tcz_thp_seedbatch (reload+reanchor+roll-rebuild). Stubbing
# __tcz_thp_reload/__tcz_thp_reanchor alone is no longer enough to observe
# them firing -- the extracted arm now calls __tcz_thp_seedbatch, which is
# not otherwise registered in this throwaway harness, so pre-fix-for-this-
# test that eval'd "Unknown command" and left both counters at 0 (proving
# the update was needed, not just cosmetic). Eval the REAL seedbatch here
# too, so the stubs beneath it still observe the call.
set -g SEEDBATCH9 (awk '/^    function __tcz_thp_seedbatch/,/^    end$/' $catfile | string collect)
function __t9_enter_reload --description 'eval the REAL enter-while-editing arm (which calls the REAL __tcz_thp_seedbatch) with reload/reanchor stubbed as counters beneath it, to prove the arm rebuilds the strips rather than leaving them on the old seed. Prints "<reloads> <reanchors>".'
    set -g __t9_er_rl 0
    set -g __t9_er_ra 0
    function __tcz_thp_reload;   set -g __t9_er_rl (math $__t9_er_rl + 1); end
    function __tcz_thp_reanchor; set -g __t9_er_ra (math $__t9_er_ra + 1); end
    eval $SEEDBATCH9
    set -l editing 1
    set -l rows 26
    set -l STATIC_IDLE $STATIC9I
    set -l WIN 0
    set -l note ''
    eval $ENTERBODY9
    functions -e __tcz_thp_reload __tcz_thp_reanchor __tcz_thp_seedbatch
    echo "$__t9_er_rl $__t9_er_ra"
end
t "enter while editing rebuilds the strips for the seed just set" "1 1" (__t9_enter_reload)

# --- Task 5: typed hex is framed ------------------------------------------------
# The picker opens with display-popup -B, so tmux draws NO border; every screen
# must draw its own or it floats on the scrollback.
set -g HB5 (awk '/function __tcz_thp_hexentry/,/^    end$/' $catfile | string collect)
t "hexentry body extraction is non-empty" 1 (test -n "$HB5"; and echo 1; or echo 0)
t "hexentry draws its own border" yes (string match -qr '╭|╰' -- "$HB5"; and echo yes; or echo no)

# The grep above is a floor, not a ceiling — it would pass just as well with a
# border glyph sitting in an unrelated comment. Prove the RENDERED FRAME is
# actually bordered, at the SAME width as the rest of the picker (IW+2 = 52),
# on every row: eval-define the real extracted function (the `function …
# end` wrapper registers it globally, exactly like sourcing does for every
# other builder in this file), stub __tcz_thp_readchar so the entering-loop
# reads a scripted "esc" and exits after painting exactly one frame, and seed
# every outer-scope local __tcz_thp_hexentry closes over via
# --no-scope-shadowing (BORDER/RST/BRAND/IW/seed/note/flashfield —
# __tcz_theme_picker sets all of these before its loop can ever reach here;
# picker-responsiveness-and-layout Task 6 (fix round) deleted the dead
# seedfg local that used to be in this list too — this harness's own now-inert
# `set -l seedfg` pre-declaration is left in place deliberately, not an
# oversight: it costs nothing and touching every eval-harness's scope
# mirroring for a variable that was never actually read by any extracted
# fragment is scope creep this fix round was told to avoid).
eval $HB5
t "hexentry is now a real callable function" 0 (functions -q __tcz_thp_hexentry; echo $status)

set -g __t9h_real_readchar (functions __tcz_thp_readchar | string collect)
function __tcz_thp_readchar --description 'test stub, temporarily REPLACING the real __tcz_thp_readchar (restored from $__t9h_real_readchar below): pops the next token off $__t9h_rkq; returns esc once exhausted so the entering-loop always terminates regardless of how many tokens a scenario queued.'
    if test (count $__t9h_rkq) -gt 0
        echo $__t9h_rkq[1]
        set -g __t9h_rkq $__t9h_rkq[2..-1]
    else
        echo esc
    end
end

function __t9_hexentry_rows --argument-names iw --description 'run the REAL __tcz_thp_hexentry for exactly one drawn frame (the queued token is a single "esc", so the entering-loop exits immediately after its first paint) and print each frame ROW, one per output line, SGR left intact (callers strip it as needed). <iw> parameterizes $IW (default 50, the shipped width) — a second call at a different width is what proves the fill is genuinely computed from $IW rather than a value the reviewer could replace with a literal and still see ALL PASS. Captures the actual synchronized-update PAINT rather than peeking at $helines — $helines is a -l local of the WHILE loop inside __tcz_thp_hexentry; that block scope closes before this harness gets control back, so the rendered bytes are the only thing left to assert on, which is also the more faithful check: it is what the user would actually see. Uses PLAIN `string collect` throughout its peeling — see __t9_hexentry_no_trailing_nl below for why `--no-trim-newlines` does NOT belong in this particular pipeline.'
    test -n "$iw"; or set iw 50
    set -l seed '#5f772b'
    set -l seedfg '#f5f5f5'
    set -l note ''
    set -l flashfield ''
    set -l BORDER (__tcz_theme border)
    set -l RST (__tcz_theme reset)
    set -l BRAND (__tcz_theme brand)
    set -l IW $iw
    set -g __t9h_rkq esc
    # picker-partial-repaint Task 2: __tcz_thp_hexentry now paints through
    # __tcz_popup_emit, which memoizes the previous frame GLOBALLY across
    # calls. Two calls at different widths (IW=50 then IW=70) produce the
    # SAME row count, so without a reset the second call would see an
    # unchanged geometry and diff against the first call's frame instead of
    # painting whole — a partial paint has no \e[H/\e[J markers and no \n
    # row separators, which this harness's literal peel below depends on.
    # Force a fresh whole-frame paint every call, matching what this harness
    # has always assumed.
    set -e __tcz_pe_prev
    set -g __tcz_pe_force 1
    set -l out (__tcz_thp_hexentry | string collect)
    # Peel the four wrapper escapes by EXACT literal match, in the order they
    # were printed (leading full-screen clear · sync-update open+home · the
    # single frame's rows, \n-joined · sync-update close · trailing full-screen
    # clear) — what remains is exactly "<row1>\e[K\n<row2>\e[K\n…<rowN>\e[K".
    # `string replace` on a multi-line STRING returns one OUTPUT ITEM PER
    # INPUT LINE rather than one joined string — re-collect after every call,
    # or the next replace's `"$out"` re-joins those items with SPACES (fish's
    # quoting rule for a multi-element var), silently eating the very
    # newlines the row split below depends on. Bit this for real while
    # writing this test: without `| string collect` here, the row count came
    # back 2 (one giant space-joined row) instead of 11.
    #
    # PLAIN `string collect` (no --no-trim-newlines) is deliberate here, not
    # an oversight: `string replace`/`string match` process a multi-line
    # STRING one line at a time and re-echo EVERY line — including the
    # last — with its OWN trailing newline, an artifact of the tool's own
    # per-record convention, not a property of the content. Plain `string
    # collect` trims exactly that one artifact newline back off after each
    # step, which is what makes this 4-step peel reconstruct the original
    # content correctly. Tried --no-trim-newlines on every step first: it
    # preserves those FOUR artifact newlines right along with any genuine
    # one, so even the CORRECT (non-mutated) implementation came back as 11
    # real rows plus 4 fully empty ones — a false positive on every run, not
    # a discriminator. See __t9_hexentry_no_trailing_nl for the check that
    # actually needs to see a genuine trailing newline, and why it works by
    # testing the untouched raw capture directly instead of trying to make
    # this extraction pipeline serve double duty.
    set out (string replace -- (printf '\e[2J') '' "$out" | string collect)
    set out (string replace -- (printf '\e[?2026h\e[H') '' "$out" | string collect)
    set out (string replace -- (printf '\e[J\e[?2026l') '' "$out" | string collect)
    set out (string replace -- (printf '\e[2J') '' "$out" | string collect)
    for row in (string split \n -- "$out")
        string replace -- (printf '\e[K') '' "$row"
    end
end

function __t9_hexentry_no_trailing_nl --description 'run the REAL __tcz_thp_hexentry for one frame and check the RAW captured stdout DIRECTLY — no string replace/match extraction — for a newline sitting immediately before the synchronized-update close marker (\e[J\e[?2026l). That exact shape is what a reintroduced `printf "%s\e[K\n" $helines[-1]` mutation (the top-border-scroll defect: the extra \n pushes the cursor one row past the popup, scrolling the top border off) would produce; the correct implementation prints the last row via `printf "%s\e[K" …` with no trailing \n, so the byte immediately before the close marker is K, never a newline. Deliberately does NOT reuse __t9_hexentry_rows own peeling: string replace/match echo every processed line with their OWN trailing newline (see the comment on that function) and --no-trim-newlines would preserve those artifacts too, not just a genuine one — proven while building this fix (a toy 3-line round trip through string match -rg with --no-trim-newlines came back with two EXTRA \n bytes appended, not the one genuine content byte). A single string match -q existence check on the untouched raw capture sidesteps the whole class: nothing here gets split, re-echoed, or reassembled. Prints yes/no.'
    set -l seed '#5f772b'
    set -l seedfg '#f5f5f5'
    set -l note ''
    set -l flashfield ''
    set -l BORDER (__tcz_theme border)
    set -l RST (__tcz_theme reset)
    set -l BRAND (__tcz_theme brand)
    set -l IW 50
    set -g __t9h_rkq esc
    # picker-partial-repaint Task 2 fix round: same cross-call state-bleed as
    # __t9_hexentry_rows above — this runs AFTER HEROWS5 has already primed
    # __tcz_pe_prev with an IDENTICAL IW=50/seed=#5f772b frame, so without a
    # reset the emitter finds zero dirty rows and emits nothing at all (just
    # __tcz_thp_hexentry's own leading/trailing \e[2J) — the close marker this
    # assertion searches for is then simply absent, and `string match -q`
    # reports "no" unconditionally, whether or not a trailing-newline
    # regression exists. Force a fresh whole-frame paint, matching what this
    # harness has always assumed.
    set -e __tcz_pe_prev
    set -g __tcz_pe_force 1
    set -l out (__tcz_thp_hexentry | string collect --no-trim-newlines)
    # final review (Minor 4): expose the untouched raw capture via a side
    # global — same convention as $__t9_last_lines elsewhere in this file —
    # so the call site can self-check that the close marker this assertion
    # searches for is even PRESENT before trusting a "no" answer. Without
    # that self-check, deleting the two reset lines above (a real regression
    # this repo has already shipped once, on __t9_hexentry_rows's sibling
    # bug) makes the emitter find zero dirty rows and emit NOTHING — the
    # close marker then never appears, "no" is reported for the WRONG
    # reason, and the suite stays ALL PASS.
    set -g __t9h_nonl_raw "$out"
    string match -qr '\n\x1b\[J\x1b\[\?2026l' -- "$out"; and echo yes; or echo no
end

set -g HEROWS5 (__t9_hexentry_rows)
# hdr + buf + blank + swatch(4) + blank + legend = 9 content rows, plus the
# top and bottom border rows = 11. ("top+8+bottom" undercounted the content
# by one row — the two blank spacer rows are each their own row, not one
# shared blank — this repo fixed the same class of off-by-one label at a2f2218.)
t "hexentry paints the expected row count (top+9+bottom)" 11 (count $HEROWS5)
# The direct discriminator for a reintroduced trailing newline after the last
# row — see __t9_hexentry_no_trailing_nl for why it checks the untouched raw
# capture rather than $HEROWS5 (this extraction pipeline can't safely surface
# that signal — see __t9_hexentry_rows' own comment on why). Call it ONCE and
# reuse the result for both assertions below — a second call would re-run
# __tcz_thp_hexentry and could observe different __tcz_pe_* state.
set -g __t9h_nonl_result (__t9_hexentry_no_trailing_nl)
# final review (Minor 4): self-check that the probe actually captured a close
# marker at all, BEFORE trusting the "no newline before it" answer below.
# __t9_hexentry_rows' sibling assertion (row count == 11) is already immune
# to this class on its own — an absent marker corrupts its literal-string
# peel and the count visibly deviates from 11 — so only this one needed the
# explicit guard to bring it to the same level of protection.
t "hexentry no-trailing-nl probe actually captured the close marker (self-check against silent vacuity)" yes (string match -q '*'(printf '\e[J\e[?2026l')'*' -- "$__t9h_nonl_raw"; and echo yes; or echo no)
t "hexentry has no trailing empty row (top-border-scroll defect class)" no "$__t9h_nonl_result"
set -g HEBAD5 0
for row in $HEROWS5
    set -l vis (__tcz_strip_sgr "$row")
    string match -qr '^[╭╰│]' -- "$vis"; or set HEBAD5 (math $HEBAD5 + 1)
    string match -qr '[╮╯│]$' -- "$vis"; or set HEBAD5 (math $HEBAD5 + 1)
    test (string length --visible -- "$vis") -eq 52; or set HEBAD5 (math $HEBAD5 + 1)
end
t "every hexentry row opens+closes on a frame glyph and is 52 cols wide" 0 $HEBAD5
t "hexentry top border carries the seed title" yes (string match -q '*seed*' -- (__tcz_strip_sgr $HEROWS5[1]); and echo yes; or echo no)

# Second width (Minor 5): IW=50 alone can't distinguish a genuinely
# parameterized fill from one where every $IW inside __tcz_thp_hexentry was
# replaced by a literal — both render identically AT 50. IW=70 (row width 72)
# is a value nothing in the function could coincidentally hardcode to and
# still pass the IW=50 checks above.
set -g HEROWS5W (__t9_hexentry_rows 70)
t "hexentry row count holds at a second width (IW=70)" 11 (count $HEROWS5W)
set -g HEBAD5W 0
for row in $HEROWS5W
    set -l vis (__tcz_strip_sgr "$row")
    test (string length --visible -- "$vis") -eq 72; or set HEBAD5W (math $HEBAD5W + 1)
end
t "every row is 72 cols wide at IW=70 (fill genuinely tracks \$IW)" 0 $HEBAD5W

eval $__t9h_real_readchar
functions -e __tcz_thp_hexentry

# named risk (same convention as the existing c/tab guards above): readkey is
# SHARED with the session switcher, so the new 't' mapping must (a) actually
# work through the real reader, not just in an eval'd fragment that presets
# $tok and bypasses it entirely, and (b) stay a safe no-op in the switcher,
# whose own dispatch must have NO case t. $POPBODY is the switcher's body,
# already captured above (picker-second-list Task 5's ⇥ guard section).
t "readkey maps 0x74 to t" t (echo -n t | __tcz_popup_readkey)
t "switcher has no case t (readkey's t token is a safe no-op there)" 0 \
    (string match -qr 'case t\b' -- "$POPBODY"; and echo 1; or echo 0)

# --- Task 5: t (from edit mode) reaches the hex editor; editing stays 1 ----------
set -g CASET5 (awk '/^            case z$/{exit} /^            case t$/{f=1} f{print}' $catfile | string collect)
t "case-t body extraction is non-empty" 1 (test -n "$CASET5"; and echo 1; or echo 0)
set -g CASET5WRAP "switch \$tok
$CASET5
end"
# __tcz_thp_hexentry is stubbed here too (a marker, not the real screen) — this
# block is about REACHABILITY (does case t call it, and only while editing),
# not about hexentry's own content, which the block above already covers.
function __tcz_thp_hexentry --description 'test stub: records that it was reached'
    set -g __t9_hexentry_called 1
end
function __t9_caset --argument-names editing --description 'eval the REAL case-t arm against a seeded editing flag. Prints "<reached 0|1> <editing>" — editing is read back out so a future regression that clears it around the hexentry call is caught, not just assumed.'
    set -g __t9_hexentry_called 0
    set -l tok t
    eval $CASET5WRAP
    printf '%s %s\n' $__t9_hexentry_called $editing
end
t "case t: editing=1 opens the hex editor, editing stays 1" "1 1" (__t9_caset 1)
t "case t: editing=0 is a no-op" "0 0" (__t9_caset 0)
functions -e __tcz_thp_hexentry

# --- Task 5 (Step 4b): tab is gated while editing --------------------------------
# Task 4 review Minor, folded into this task: case tab was not gated by editing,
# so ⇥ mid-edit moved focus to the second list while editing still owned ↑↓/←→ —
# the state row drew as selected but arrows kept moving the RGB channel, ⏎ exited
# edit mode instead of acting on the state row, and b (itself focus-gated) could
# no longer reach back to close it. Recoverable in one keypress, hence Minor, but
# the fix is one line and this task is already in the same dispatch.
set -g CASETAB5 (awk '/^            case a$/{exit} /^            case tab$/{f=1} f{print}' $catfile | string collect)
t "case-tab body extraction is non-empty" 1 (test -n "$CASETAB5"; and echo 1; or echo 0)
set -g CASETAB5WRAP "switch \$tok
$CASETAB5
end"
function __t9_casetab --argument-names editing focus rollhistn --description 'eval the REAL case-tab arm against a seeded editing/focus pair, and an optional synthetic rollhist of <rollhistn> entries (Task 8 — defaults to 0, so every pre-Task-8 caller reproduces the pre-Task-8 behaviour exactly, since an empty rollhist is what makes case tab treat state->roll as state->list). Prints the resulting focus.'
    set -l tok tab
    set -l flashfield START
    set -l rollhist
    test -n "$rollhistn"; or set rollhistn 0
    for i in (seq $rollhistn)
        set -a rollhist "mono|0.55|0.13|0.50|deep"
    end
    eval $CASETAB5WRAP
    echo $focus
end
t "case tab: editing=1 cannot change focus away from list" list (__t9_casetab 1 list)
t "case tab: editing=1 cannot change focus away from state" state (__t9_casetab 1 state)
t "case tab: editing=0 still toggles list->state (non-regression)" state (__t9_casetab 0 list)
t "case tab: editing=0 still toggles state->list when no roll has happened (non-regression)" list (__t9_casetab 0 state 0)
# Task 8: once a roll exists, ⇥ from state goes to roll instead of back to
# list, and ⇥ from roll returns to list — closing the 3-way cycle.
t "case tab: editing=0, state->roll once a roll history exists" roll (__t9_casetab 0 state 1)
t "case tab: editing=0, roll->list (closes the cycle)" list (__t9_casetab 0 roll 1)
# editing still blocks the third state exactly as it blocks the first two.
t "case tab: editing=1 cannot change focus away from roll either" roll (__t9_casetab 1 roll 1)

# --- Task 8: case z end to end (roll pushes onto a bounded, session-local
# history and switches focus) -----------------------------------------------
# __tmux_lives_theme_roll is STUBBED to a fixed, known recipe so this is
# about the WIRING (append/cap/focus/apply/note), not the sampler's own
# correctness — that is covered exhaustively (40-roll sweep, bound 1, the
# landmine guard) in test-tmux-install.fish. __tcz_thp_apply_and_recolor is
# stubbed as a call recorder so a real `fish -c` subprocess never fires from
# this suite. Both are REAL production functions the rest of this file (in
# particular the __t6_seq "-> z then a" sequences and the later
# tick-call-batching end-to-end block) still needs for real, so both are
# saved and restored around this section, the same discipline the readkey/
# stty stubs elsewhere in this file already follow.
set -g __t8z_real_roll (functions __tmux_lives_theme_roll | string collect)
set -g __t8z_real_apply_and_recolor (functions __tcz_thp_apply_and_recolor | string collect)
# mono-only picker toggle (Task 2): the stub also RECORDS what it was
# actually called with, in $__t8z_roll_argv -- $__t8z_calls (below) already
# proves a call happened at all; this is what proves WHAT it was called
# WITH, which is the only way to pin the pinMode argument case z computes.
function __tmux_lives_theme_roll
    set -g __t8z_roll_argv $argv
    printf '%s\n' triadic 0.60 0.15 0.45 accent
end
set -g __t8z_calls 0
function __tcz_thp_apply_and_recolor
    set -g __t8z_calls (math $__t8z_calls + 1)
end
set -g CZ8WRAP "switch \$tok
$cz8
end"
function __t9_casez --argument-names rollhistn monoonly --description 'eval the REAL case-z arm (roll) against a throwaway scope with a synthetic rollhist of <rollhistn> placeholder entries, each distinct (placeholder1..placeholderN) so the OLDEST-dropped assertions below can tell which one survived the cap, and mono_only=<monoonly> (omitted/empty behaves as 0 -- every pre-existing caller predates this parameter and still gets the unpinned path). Prints "<rollhist, ;-joined>\trollat\tfocus\tprevieweD\t<apply_and_recolor call count>\t<1 if note mentions roll, else 0>\t<argv count __tmux_lives_theme_roll was actually called with>\t<its 2nd positional, or the literal ABSENT if fewer than 2 args were passed>".'
    set -l tok z
    set -l seed '#5f772b'
    set -l focus list
    set -l rollat 0
    set -l previewed 0
    set -l note ''
    set -l flashfield START
    set -l mono_only $monoonly
    set -l rollhist
    for i in (seq $rollhistn)
        set -a rollhist "placeholder$i|0.50|0.12|0.40|deep"
    end
    set -g __t8z_calls 0
    set -g __t8z_roll_argv
    eval $CZ8WRAP
    set -l notehas 0
    string match -q '*roll*' -- "$note"; and set notehas 1
    set -l pinval ABSENT
    test (count $__t8z_roll_argv) -ge 2; and set pinval "$__t8z_roll_argv[2]"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' (string join ';' -- $rollhist) $rollat $focus $previewed $__t8z_calls $notehas (count $__t8z_roll_argv) "$pinval"
end
set -g R8Z0 (string split \t -- (__t9_casez 0))
t "case z (empty history): appends exactly one entry" 1 (count (string split ';' -- $R8Z0[1]))
t "case z (empty history): the new entry is the rolled recipe" "triadic|0.60|0.15|0.45|accent" $R8Z0[1]
t "case z: rollat lands on the newest (only) entry" 1 $R8Z0[2]
t "case z: focus becomes roll" roll $R8Z0[3]
t "case z: previewed becomes 1" 1 $R8Z0[4]
t "case z: live-applies exactly once via the shared helper" 1 $R8Z0[5]
t "case z: the note mentions roll" 1 $R8Z0[6]
set -g R8Z12 (string split \t -- (__t9_casez 12))
set -g R8Z12HIST (string split ';' -- $R8Z12[1])
t "case z: history caps at 12, not 13" 12 (count $R8Z12HIST)
t "case z: the oldest entry was dropped, not the newest" no (string match -q 'placeholder1|*' -- $R8Z12HIST[1]; and echo yes; or echo no)
t "case z: the newest entry is the just-rolled recipe" "triadic|0.60|0.15|0.45|accent" $R8Z12HIST[-1]
t "case z: rollat lands on 12 (the newest), not past the cap" 12 $R8Z12[2]

# mono-only picker toggle (Task 2): z pins the roll to mono while the toggle
# is on. Both directions matter -- ON must pin, but OFF must NOT pin, which
# is what stops a fix that pins unconditionally regardless of the toggle
# (a mutation this file's own review specifically asked to be provable).
set -g R2ZPIN_ON (string split \t -- (__t9_casez 1 1))
t "case z, mono-only ON: roll is called with exactly 2 args (seed + pin)" 2 $R2ZPIN_ON[7]
t "case z, mono-only ON: roll is pinned to mono" mono $R2ZPIN_ON[8]
set -g R2ZPIN_OFF (string split \t -- (__t9_casez 1 0))
t "case z, mono-only OFF: roll is called with exactly 2 args (seed + empty pin)" 2 $R2ZPIN_OFF[7]
t "case z, mono-only OFF: roll is NOT pinned to mono" '' $R2ZPIN_OFF[8]

eval $__t8z_real_roll
eval $__t8z_real_apply_and_recolor

# --- Whole-branch review I2: __tcz_thp_seedbatch rebuilds the roll-history
# preview for a new seed, and skips the rebuild when nothing actually
# changed --------------------------------------------------------------
# Before this fix, rollpals/rollfgs/rolltabsfgs were written ONLY inside
# case z (above) -- nothing recomputed them when the seed moved, so
# roll-then-edit-the-seed left the roll preview (and its tab OSC) rendering
# the OLD seed while the scheme strips and colour block had already moved
# on. __tcz_thp_seedbatch is the fix: the shared reload+reanchor+roll-rebuild
# triple now called from every seed-changing site (hexentry's ⏎, case a,
# case enter-while-editing). Extract and eval the REAL function (function
# definitions are global in fish regardless of where `function` runs, same
# technique __tcz_thp_reload's own tests above already use), stubbing
# __tcz_thp_reload/__tcz_thp_reanchor (heavy, tested elsewhere -- this is
# about the roll-rebuild specifically) and __tmux_lives_theme_render (so the
# rebuilt palette's content directly reveals which seed it was built from).
set -l catfile $plugindir/functions/tmux-categorize.fish
# Fresh extraction, not a reuse of the far-earlier $pbody local: this section
# runs thousands of lines after $pbody was set (line ~3782) and other
# sections in between rebind __tcz_theme_picker's own global definition for
# their own stubbing (e.g. $pbody2 at ~4611 reads `functions
# __tcz_theme_picker` directly rather than trusting $pbody for exactly this
# reason) -- re-deriving from $catfile here means this assertion cannot be
# quietly reading stale or substituted text.
set -g PB9 (awk '/^function __tcz_theme_picker/,/^end$/' $catfile | string collect)
set -g SB9 (awk '/^    function __tcz_thp_seedbatch/,/^    end$/' $catfile | string collect)
t "seedbatch body extraction is non-empty" 1 (test -n "$SB9"; and echo 1; or echo 0)
# Anchored to a BARE call line (leading whitespace, nothing else on the
# line): a plain substring count over "$PB9" also hits the function's own
# `function __tcz_thp_seedbatch ...` definition line and the teardown's
# `functions -e __tcz_thp_seedbatch` line, over-counting 3 real call sites as
# 5 (caught running the full suite, not reasoned out in advance).
t "seedbatch is called (not a bare reload+reanchor pair) at hexentry's commit, case a, and case enter-while-editing" 3 (string match -ra '(?m)^\s*__tcz_thp_seedbatch\s*$' -- "$PB9" | count)
set -g __t9_sb_real_reload (functions __tcz_thp_reload 2>/dev/null | string collect)
set -g __t9_sb_real_reanchor (functions __tcz_thp_reanchor 2>/dev/null | string collect)
set -g __t9_sb_real_render (functions __tmux_lives_theme_render | string collect)
function __tcz_thp_reload; end
function __tcz_thp_reanchor; end
function __tmux_lives_theme_render --argument-names __t9sb_seed __t9sb_mode
    # first field encodes exactly which seed+mode this call was made with, so
    # a rebuilt roll palette directly reveals whether it used the CURRENT
    # seed (and the roll's own stored mode) or was skipped entirely.
    printf '%s\n' "$__t9sb_seed:$__t9sb_mode" '#dddddd' '#eeeeee' '#cccccc' '#bbbbbb' '#aaaaaa' '#999999'
end
# picker-render-cost Task 3: seedbatch's roll-rebuild now calls
# __tmux_lives_theme_render_cached, not this stub directly. The stub above is
# still reached on a genuine cache MISS, but a recipe this exact (seed
# #5f772b, triadic|0.60|0.15|0.45|accent) is also produced by the earlier
# case-z roll tests further up this file, which render it for REAL (they
# stub __tmux_lives_theme_roll, not __tmux_lives_theme_render) -- against the
# whole-file default cache dir, that real entry would silently outrank this
# stub. A private, fresh cache dir removes the possibility of a hit from
# anywhere else in this suite, so every lookup below is a guaranteed miss
# that reaches the stub, exactly as this test intends.
set -l __t9sb_dir /tmp/tcg-rc-t9sb-$fish_pid
set -gx tmux_lives_render_cache_dir $__t9sb_dir
eval $SB9
function __t9_seedbatch --argument-names newseed dirty --description 'call the REAL __tcz_thp_seedbatch against a throwaway scope with a 2-entry synthetic rollhist and pre-seeded rollpals/rollfgs/rolltabsfgs. seed = <newseed>; stripseed is set equal to <newseed> when <dirty> is 0 (nothing changed) or to a different value when <dirty> is 1 -- mirroring how __tcz_thp_reload itself would have left stripseed after the LAST rebuild. Prints rollpals[1], rollpals[2], rollfgs[1], rolltabsfgs[1], each on its own line.'
    set -l seed $newseed
    set -l stripseed $newseed
    test $dirty -eq 1; and set stripseed '#000000'
    set -l rollhist "mono|0.55|0.13|0.50|deep" "triadic|0.60|0.15|0.45|accent"
    set -l rollpals "OLD1 OLD1b OLD1c OLD1d OLD1e OLD1f OLD1g" "OLD2 OLD2b OLD2c OLD2d OLD2e OLD2f OLD2g"
    # NOT '#111111'/'#222222' etc: __tmux_lives_contrast_fg only ever returns
    # EXACTLY #111111 or #f5f5f5 (its whole contract is a binary WCAG choice)
    # -- seeding the stale value as one of those two coincidentally matches
    # the recomputed result for SOME hex inputs, making the "is recomputed"
    # assertion pass even with the rebuild removed (caught by mutation: with
    # the roll-rebuild loop deleted, rollfgs[1] stayed staged at '#111111'
    # while __tmux_lives_contrast_fg('#aaaaaa') ALSO happens to be '#111111',
    # so the two were indistinguishable). Neither of these two is ever a
    # possible real output, so no collision is possible.
    set -l rollfgs '#123456' '#abcdef'
    set -l rolltabsfgs '#654321' '#fedcba'
    __tcz_thp_seedbatch
    printf '%s\n' $rollpals[1] $rollpals[2] $rollfgs[1] $rolltabsfgs[1]
end
set -g SBCLEAN (__t9_seedbatch '#5f772b' 0)
t "seedbatch: seed unchanged (stripseed already matches) leaves roll palettes untouched" "OLD1 OLD1b OLD1c OLD1d OLD1e OLD1f OLD1g" $SBCLEAN[1]
t "seedbatch: seed unchanged leaves the SECOND roll entry untouched too" "OLD2 OLD2b OLD2c OLD2d OLD2e OLD2f OLD2g" $SBCLEAN[2]
set -g SBDIRTY (__t9_seedbatch '#5f772b' 1)
t "seedbatch: seed changed rebuilds the first roll entry for the NEW seed AND its own stored mode" "#5f772b:mono #dddddd #eeeeee #cccccc #bbbbbb #aaaaaa #999999" $SBDIRTY[1]
t "seedbatch: seed changed rebuilds the second roll entry too, keeping ITS OWN mode (not the first entry's)" "#5f772b:triadic #dddddd #eeeeee #cccccc #bbbbbb #aaaaaa #999999" $SBDIRTY[2]
t "seedbatch: rollfgs is recomputed from the rebuilt palette's cap field (field 6), not left stale" (__tmux_lives_contrast_fg '#aaaaaa') $SBDIRTY[3]
t "seedbatch: rolltabsfgs is recomputed from the rebuilt palette's tabs field (field 3), not left stale" (__tmux_lives_contrast_fg '#eeeeee') $SBDIRTY[4]
rm -rf $__t9sb_dir
set -gx tmux_lives_render_cache_dir $__tcg_rc_dir
functions -e __tcz_thp_reload; functions -e __tcz_thp_reanchor
test -n "$__t9_sb_real_reload"; and eval $__t9_sb_real_reload
test -n "$__t9_sb_real_reanchor"; and eval $__t9_sb_real_reanchor
eval $__t9_sb_real_render

# --- Task 8: case enter (save) for focus=roll -------------------------------
# The not-editing/save branch of case enter, run for real. "case a" is
# unique in the file (see the pre-existing CASECANCEL6 comment above, same
# reasoning) so capture starts only once it has been seen, which keeps it
# in the theme picker, away from the landing loop (the session switcher)
# and its own earlier arms.
set -g CE8 (awk '/^            case a$/{seen=1} seen && /^            case enter$/{f=1} f && /^            case cancel$/{exit} f{print}' $catfile | string collect)
t "case-enter body extraction is non-empty (task 8)" 1 (test -n "$CE8"; and echo 1; or echo 0)
t "case-enter extraction is the save arm, not the switcher's own enter" 1 (string match -q '*BEGIN enter-edit*' -- "$CE8"; and echo 1; or echo 0)
# break exits the picker's own `while true` read loop — with no enclosing
# loop of its own here, a bare `break` is a hard fish error ("break while
# not inside of loop"), so the wrapper supplies one, exactly mirroring the
# real nesting (while true { switch $tok { case enter ... break } }).
set -g CE8WRAP "while true
switch \$tok
$CE8
end
end"
function __t9_caseenter_roll --argument-names rollhistn rollat0 --description 'eval the REAL case-enter arm (not-editing / save branch) against a throwaway scope with focus=roll, a synthetic rollhist of <rollhistn> placeholder entries and rollat=<rollat0>. Prints "<apply>\t<apply_unnamed>\t<anch_theme>|<anch_lspan>|<anch_peakc>|<anch_peakpos>|<anch_arr>" — the exact three values the post-loop unnamed-save fish -c call (pinned elsewhere, "the unnamed-save branch sets exactly the five persisted universals") reads.'
    set -l tok enter
    set -l editing 0
    set -l focus roll
    set -l sel2 0
    set -l sel 0
    set -l apply ''
    set -l apply_unnamed 0
    set -l anch_name ''
    set -l anch_theme mono
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l toks
    set -l rollhist
    for i in (seq $rollhistn)
        set -a rollhist "placeholder$i|0.50|0.12|0.40|deep"
    end
    set -l rollat $rollat0
    eval $CE8WRAP
    printf '%s\t%s\t%s\n' "$apply" $apply_unnamed "$anch_theme|$anch_lspan|$anch_peakc|$anch_peakpos|$anch_arr"
end
set -g R8E (string split \t -- (__t9_caseenter_roll 3 2))
t "case enter (roll, not editing): apply stays empty — a roll has no catalog name" '' $R8E[1]
t "case enter (roll): apply_unnamed is set (routes through the five-universal save path)" 1 $R8E[2]
# rollat=2 of 3 (the MIDDLE entry, not the newest) — proves the SELECTED
# history entry saves, not always the latest roll, which is the whole point
# of "↑↓ step back" being recoverable.
t "case enter (roll): the anchor carries the SELECTED history entry, not the newest" "placeholder2|0.50|0.12|0.40|deep" $R8E[3]

# --- mono-only picker toggle (Task 2): case enter (save) for focus=list ----
# Reuses the SAME $CE8WRAP the roll tests right above just drove for real —
# the exact real save arm, mono_only added to the throwaway scope. Outside
# mono-only, toks[$pi] is always a real catalog name (every catalog row IS
# its own name), so nothing here should change; inside it, most of the
# 36-row grid (every off-diagonal cell) matches no catalog row by
# construction, so the arm must fall back to the same unnamed-save path a
# rolled recipe already uses. "mono deep" (recipe mono|0.55|0.11|0.50|deep)
# and "mono deep·bright" (mono|0.55|0.11|0.50|bright) are read verbatim off
# the shipped __tmux_lives_theme_mono_grid, not hand-picked — the diagonal
# cell resolves to a real catalog name (it IS the catalog's own "mono deep"
# row); the off-diagonal one, by the grid's own construction, does not.
function __t9_caseenter_list --argument-names monoonly tokname reciperecipe --description 'eval the REAL case-enter arm (not-editing / save branch, via $CE8WRAP) against a throwaway scope with focus=list, mono_only=<monoonly>, a single-entry toks/recipes pair (<tokname>/<reciperecipe>) and sel=0. Prints "<apply>\t<apply_unnamed>\t<anch_theme>|<anch_lspan>|<anch_peakc>|<anch_peakpos>|<anch_arr>".'
    set -l tok enter
    set -l editing 0
    set -l focus list
    set -l sel2 0
    set -l sel 0
    set -l apply ''
    set -l apply_unnamed 0
    set -l mono_only $monoonly
    set -l anch_theme mono
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l toks $tokname
    set -l recipes $reciperecipe
    eval $CE8WRAP
    printf '%s\t%s\t%s\n' "$apply" $apply_unnamed "$anch_theme|$anch_lspan|$anch_peakc|$anch_peakpos|$anch_arr"
end
set -g R2LIST_OFF (string split \t -- (__t9_caseenter_list 0 'analogous centre' 'analogous|0.50|0.15|0.75|centre'))
t "case enter (list, mono_only=0): apply is toks[\$pi] verbatim (unchanged regression)" 'analogous centre' $R2LIST_OFF[1]
t "case enter (list, mono_only=0): apply_unnamed stays 0" 0 $R2LIST_OFF[2]
set -g R2LIST_DIAG (string split \t -- (__t9_caseenter_list 1 'mono deep' 'mono|0.55|0.11|0.50|deep'))
t "case enter (list, mono-only, diagonal grid row): apply resolves to the real catalog name" 'mono deep' $R2LIST_DIAG[1]
t "case enter (list, mono-only, diagonal grid row): apply_unnamed stays 0 (a real name was found)" 0 $R2LIST_DIAG[2]
set -g R2LIST_OD (string split \t -- (__t9_caseenter_list 1 'mono deep·bright' 'mono|0.55|0.11|0.50|bright'))
t "case enter (list, mono-only, off-diagonal grid row): apply stays empty — no catalog name matches" '' $R2LIST_OD[1]
t "case enter (list, mono-only, off-diagonal grid row): apply_unnamed is set (routes through the five-universal save path)" 1 $R2LIST_OD[2]
t "case enter (list, mono-only, off-diagonal grid row): the anchor carries the GRID's own recipe fields" "mono|0.55|0.11|0.50|bright" $R2LIST_OD[3]

# --- Task 8: case a (apply-preview) for focus=roll, via __tcz_thp_apply_now -
# __tcz_thp_apply_now is a NESTED function (defined inside __tcz_theme_picker
# itself), so — same technique __tcz_thp_reload already uses above ("function
# definitions are global in fish regardless of where `function` runs") —
# eval'ing its extracted definition makes it directly callable. Reuses
# $aabody, already extracted above for the apply_now source-text guards.
eval $aabody
set -g __t8an_recorded ''
set -g __t8an_real_apply_and_recolor (functions __tcz_thp_apply_and_recolor | string collect)
function __tcz_thp_apply_and_recolor
    set -g __t8an_recorded "$argv"
end
function __t9_applynow_roll --no-scope-shadowing --argument-names rollhistn rollat0 --description 'call the REAL __tcz_thp_apply_now (roll branch) against a throwaway scope. __tcz_thp_apply_and_recolor is stubbed to record its arguments. Prints "<recorded args>\t<previewed>\t<1 if note mentions roll>".'
    set -l focus roll
    set -l seed '#5f772b'
    set -l previewed 0
    set -l note ''
    set -l rollhist
    for i in (seq $rollhistn)
        set -a rollhist "placeholder$i|0.50|0.12|0.40|deep"
    end
    set -l rollat $rollat0
    set -g __t8an_recorded ''
    __tcz_thp_apply_now
    set -l notehas 0
    string match -q '*roll*' -- "$note"; and set notehas 1
    printf '%s\t%s\t%s\n' "$__t8an_recorded" $previewed $notehas
end
set -g R8AN (string split \t -- (__t9_applynow_roll 3 2))
t "apply_now (roll): forwards the seed and the SELECTED recipe to the shared helper" "#5f772b placeholder2 0.50 0.12 0.40 deep" $R8AN[1]
t "apply_now (roll): previewed becomes 1 (a live preview, not yet saved)" 1 $R8AN[2]
t "apply_now (roll): the note mentions roll" 1 $R8AN[3]
eval $__t8an_real_apply_and_recolor
functions -e __tcz_thp_apply_now

# --- Task 8 review fix: the cursor-row preview actually tracks $rollat -----
# The finding: __tcz_thp_apply_now/case-enter tests above prove the SAVE and
# APPLY-PREVIEW paths read the selected history entry correctly, but neither
# exercises the block that feeds the in-popup preview bar / ShellFish tab
# chip while just BROWSING with ↑↓ (no keypress beyond arrows) -- the one
# surface the reviewer's repro actually complained about (note says "roll
# 2/3", preview bar shows something else). Extracted narrowly (just the
# cursor-row-palette block, not the whole draw loop) so the scope this proves
# something about is exactly the block that changed.
set -g CURSORBLOCK8 (awk '/^        set -l curpal '"'"''"'"'$/,/^        set -l curidx/' $catfile | string collect)
t "cursor-row-palette block extraction is non-empty (task 8)" 1 (test -n "$CURSORBLOCK8"; and echo 1; or echo 0)
t "cursor-row-palette block has a roll branch" 1 (string match -q '*focus = roll*' -- "$CURSORBLOCK8"; and echo 1; or echo 0)
function __t9_cursorroll --argument-names rollat pal1 pal2 --description 'eval the REAL cursor-row-palette block (CURSORBLOCK8) against a throwaway scope with focus=roll, a two-entry rollpals/rollfgs/rolltabsfgs/rollids and the given rollat. Prints "<curpal>\t<curidx>". Fix round 2: rollids seeded 1/2 (matching the two synthetic entries) -- curidx now reads $rollids[$rollat], not the raw $rollat, so an unseeded rollids would make this test vacuous again (both calls would resolve to the SAME empty index).'
    set -l focus roll
    set -l sel 0
    set -l sel2 0
    set -l anchpal ''
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    set -l legacy ''
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l rollpals $pal1 $pal2
    set -l rollfgs '#111111' '#222222'
    set -l rolltabsfgs '#333333' '#444444'
    set -l rollids 1 2
    set -l rollat $rollat
    eval $CURSORBLOCK8
    printf '%s\t%s\n' "$curpal" "$curidx"
end
set -l PALA 'palette-A-marker #101010 #202020 #303030 #404040 #505050 #606060'
set -l PALB 'palette-B-marker #a1a1a1 #b2b2b2 #c3c3c3 #d4d4d4 #e5e5e5 #f6f6f6'
set -g R8CUR1 (string split \t -- (__t9_cursorroll 1 "$PALA" "$PALB"))
set -g R8CUR2 (string split \t -- (__t9_cursorroll 2 "$PALA" "$PALB"))
# THE decisive proof: moving rollat actually changes what curpal shows --
# not just that the branch exists, but that it is WIRED to the selection.
t "cursor-row (roll): rollat=1 shows the first history entry's palette" "$PALA" $R8CUR1[1]
t "cursor-row (roll): rollat=2 shows the SECOND history entry's palette, not the first" "$PALB" $R8CUR2[1]
t "cursor-row (roll): the two renders genuinely differ" 1 (test "$R8CUR1[1]" != "$R8CUR2[1]"; and echo 1; or echo 0)
# curidx must also move with rollat -- this is what stops the preview-bar/
# tab-chip MEMOIZATION (a separate cache, keyed on curidx) from replaying a
# stale render across a rollat step even once curpal itself is correct.
t "cursor-row (roll): curidx moves with rollat too (cache key, not just content)" 1 (test "$R8CUR1[2]" != "$R8CUR2[2]"; and echo 1; or echo 0)

# --- Task 8 review fix: the lockstep trim survives exceeding the 12-entry
# cap -- 13 rolls, then the SELECTED entry's palette must correspond to the
# SAME roll as its recipe, not one entry off. __tmux_lives_theme_roll and
# __tmux_lives_theme_render are BOTH stubbed here (not just the roll
# sampler) so each of the 13 rolls produces a recipe AND a palette that are
# both traceable to the same attempt number, independent of the real
# engine's own hue math -- the property under test is the PICKER's
# bookkeeping, not the engine's rendering, which test-tmux-install.fish
# already covers exhaustively.
set -g __t8lock_real_roll (functions __tmux_lives_theme_roll | string collect)
set -g __t8lock_real_render (functions __tmux_lives_theme_render | string collect)
set -g __t8lock_real_apply_and_recolor (functions __tcz_thp_apply_and_recolor | string collect)
set -g __t8lock_i 0
function __tmux_lives_theme_roll
    set -g __t8lock_i (math $__t8lock_i + 1)
    printf '%s\n' roll$__t8lock_i 0.50 0.12 0.40 deep
end
function __tmux_lives_theme_render
    # argv[2] is the "mode" field case z passes -- here always "rollN". Turn
    # N into a hex nobody could confuse with a real render, so the surviving
    # palette can be traced straight back to which roll produced it.
    set -l tag (string replace -r '^roll' '' -- $argv[2])
    set -l hx (printf '#%06x' (math "$tag * 4096"))
    printf '%s\n' $hx $hx $hx $hx $hx $hx $hx
end
function __tcz_thp_apply_and_recolor
end
function __t9_casez_stack --argument-names count --description 'dispatch the REAL case-z arm <count> times in a row against one persistent throwaway scope (the stubs above make each roll distinguishable). Prints rollhist/rollpals/rollfgs/rolltabsfgs (each \x1e-joined) and rollat, tab-separated. Fix round 2: rollids/rollnextid declared explicitly (case z now writes both) -- undeclared, fish would still auto-create them as function-locals on first write inside the eval and the counter would still work, but relying on that implicitly is fragile; explicit matches every sibling array here.'
    set -l tok z
    set -l seed '#5f772b'
    set -l focus list
    set -l rollat 0
    set -l previewed 0
    set -l note ''
    set -l flashfield START
    set -l rollhist
    set -l rollpals
    set -l rollfgs
    set -l rolltabsfgs
    set -l rollids
    set -l rollnextid 1
    for i in (seq $count)
        eval $CZ8WRAP
    end
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' (string join \x1e -- $rollhist) (string join \x1e -- $rollpals) (string join \x1e -- $rollfgs) (string join \x1e -- $rolltabsfgs) $rollat (string join \x1e -- $rollids)
end
set -g R8LOCK (string split \t -- (__t9_casez_stack 13))
set -g R8LOCKHIST (string split \x1e -- $R8LOCK[1])
set -g R8LOCKPALS (string split \x1e -- $R8LOCK[2])
set -g R8LOCKFGS (string split \x1e -- $R8LOCK[3])
set -g R8LOCKTABSFGS (string split \x1e -- $R8LOCK[4])
set -g R8LOCKAT $R8LOCK[5]
set -g R8LOCKIDS (string split \x1e -- $R8LOCK[6])
t "lockstep: 13 rolls still cap the history at 12" 12 (count $R8LOCKHIST)
t "lockstep: 13 rolls still cap the palette array at 12" 12 (count $R8LOCKPALS)
t "lockstep: 13 rolls still cap the fg array at 12" 12 (count $R8LOCKFGS)
t "lockstep: 13 rolls still cap the tabsfg array at 12" 12 (count $R8LOCKTABSFGS)
# Fix round 2: rollids joins the lockstep trim too -- an out-of-sync rollids
# (e.g. left untrimmed while the other four cap at 12) reproduces almost the
# EXACT bug this fix round closes: rollids[12] would still read "12" (the id
# roll12 itself was assigned) even though the entry actually AT index 12 is
# now roll13's, so curidx would collide with roll12's now-stale cache slot.
t "lockstep: rollids caps at 12 too, in the same lockstep" 12 (count $R8LOCKIDS)
t "lockstep: the oldest surviving id is 2 (id 1 was evicted with roll1)" 2 $R8LOCKIDS[1]
t "lockstep: the id at rollat is 13 (roll13's own id), not 12 (roll12's)" 13 $R8LOCKIDS[$R8LOCKAT]
t "lockstep: the oldest surviving recipe is roll2 (roll1 was evicted)" roll2 (string split '|' -- $R8LOCKHIST[1])[1]
t "lockstep: the newest recipe is roll13" roll13 (string split '|' -- $R8LOCKHIST[-1])[1]
t "lockstep: rollat lands on 12 (the newest)" 12 $R8LOCKAT
# THE decisive check: index-correspondence, not just array length. An
# out-of-lockstep trim (e.g. one array dropped element 1 while another
# dropped a DIFFERENT element, or one array was never trimmed at all) passes
# every count-only assertion above while silently pairing the wrong palette
# with the wrong recipe -- exactly the bug class this fix exists to close.
set -l expectedhex13 (printf '#%06x' (math "13 * 4096"))
set -l wanthex13 "$expectedhex13 $expectedhex13 $expectedhex13 $expectedhex13 $expectedhex13 $expectedhex13 $expectedhex13"
t "lockstep: the palette at rollat corresponds to roll13's recipe, at the SAME index" "$wanthex13" $R8LOCKPALS[$R8LOCKAT]
set -l expectedhex2 (printf '#%06x' (math "2 * 4096"))
set -l wanthex2 "$expectedhex2 $expectedhex2 $expectedhex2 $expectedhex2 $expectedhex2 $expectedhex2 $expectedhex2"
t "lockstep: the oldest surviving palette corresponds to roll2's recipe, at the SAME index" "$wanthex2" $R8LOCKPALS[1]
eval $__t8lock_real_roll
eval $__t8lock_real_render
eval $__t8lock_real_apply_and_recolor

# --- Fix round 2 review finding: curidx must use a STABLE id, not the raw
# rollat, or the preview/tab-chip memo replays a stale render from the 12th
# roll forever after the 13th -----------------------------------------------
# The earlier "cursor-row (roll)" tests above read $curpal directly and
# could not see a caching bug -- that is exactly why it shipped. This one
# routes through the ACTUAL memoized __tcz_thp_preview, extending the
# extraction past curidx construction through the real call site.
set -g CURSORPREVIEWBLOCK8 (awk '/^        set -l curpal '"'"''"'"'$/,/set -a lines \(__tcz_thp_ln \(__tcz_thp_preview/' $catfile | string collect)
t "cursor-row+preview block extraction is non-empty (fix round 2)" 1 (test -n "$CURSORPREVIEWBLOCK8"; and echo 1; or echo 0)
# Anchored to the actual CODE line, not just the substring "rollids[$rollat]" —
# the declaration comment above this code also uses that phrase in prose (explaining
# WHY), so a looser match would stay green even if the code itself reverted to a
# bare $rollat while the comment was left stale — caught by mutation: reverting just
# the code line (comment untouched) flips this from ok to FAIL, where the looser
# substring-only form stayed vacuously green under the identical mutation.
t "cursor-row+preview block keys off a stable id, not the raw rollat" 1 (string match -q '*test $focus = roll; and set rollkey $rollids[$rollat]*' -- "$CURSORPREVIEWBLOCK8"; and echo 1; or echo 0)
function __t9_rollmemo --argument-names rollatarg rollidsblob rollpalsblob --description 'eval the REAL cursor-row-palette-through-preview block (CURSORPREVIEWBLOCK8, through the ACTUAL memoized __tcz_thp_preview -- not a stand-in) against a throwaway scope with focus=roll and the given rollids/rollpals (each \x1e-joined, index-aligned, same length). Deliberately does NOT clear the cache -- the point is to observe whether a key from an EARLIER call still hits, matching case z, which never calls __tcz_thp_cacheclear either. Prints the rendered preview-bar line (the last line __tcz_thp_preview contributes to $lines).'
    set -l BORDER (__tcz_theme border)
    set -l BRAND (__tcz_theme brand)
    set -l RST (__tcz_theme reset)
    set -l IW 50
    set -l host somehost
    set -l chiptitle ''
    set -l focus roll
    set -l sel 0
    set -l sel2 0
    set -l anchpal ''
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    set -l legacy ''
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l rollpals (string split \x1e -- $rollpalsblob)
    set -l rollfgs
    set -l rolltabsfgs
    for i in (seq (count $rollpals))
        set -a rollfgs '#f5f5f5'
        set -a rolltabsfgs '#f5f5f5'
    end
    set -l rollids (string split \x1e -- $rollidsblob)
    set -l rollat $rollatarg
    eval $CURSORPREVIEWBLOCK8
    printf '%s\n' $lines[-1]
end
# Simulate exactly the scenario the review specified: seed the cache under
# the key a 12th roll would produce, then perform a 13th roll (eviction
# shifts rollids from [1..12] to [2..13], rollat stays PINNED at 12 since
# the array length is unchanged), and confirm the render that comes back is
# the 13th roll's, not a replay of the 12th's. Palettes are all-one-hex so a
# decimal SGR triplet in the output unambiguously identifies which roll
# produced it -- #111111 -> 17;17;17, #222222 -> 34;34;34.
__tcz_thp_cacheclear
set -l pal12 '#111111 #111111 #111111 #111111 #111111 #111111 #111111'
set -l pal13 '#222222 #222222 #222222 #222222 #222222 #222222 #222222'
set -l filler 'x' 'x' 'x' 'x' 'x' 'x' 'x' 'x' 'x' 'x' 'x'
# Step A: the state exactly as it is right after the 12th roll -- rollids
# [1..12], rollat=12. This populates the memo's cache slot for whichever key
# rollat=12 computes at this point.
set -g R8MEMO_12 (__t9_rollmemo 12 (string join \x1e -- 1 2 3 4 5 6 7 8 9 10 11 12) (string join \x1e -- $filler "$pal12"))
# Step B: the state immediately after a 13th roll -- eviction dropped roll1's
# id (1) off the front, rollat is STILL 12 (array length unchanged), and the
# entry now AT index 12 is the NEW 13th roll's palette, not the 12th's.
set -g R8MEMO_13 (__t9_rollmemo 12 (string join \x1e -- 2 3 4 5 6 7 8 9 10 11 12 13) (string join \x1e -- $filler "$pal13"))
t "cache: the 12th roll's own render shows the 12th roll's colour" yes (string match -q '*17;17;17*' -- "$R8MEMO_12"; and echo yes; or echo no)
t "cache: after a 13th roll, the render shows the 13TH roll's colour, not the 12th's" yes (string match -q '*34;34;34*' -- "$R8MEMO_13"; and echo yes; or echo no)
t "cache: after a 13th roll, the render no longer shows the 12th roll's stale colour" no (string match -q '*17;17;17*' -- "$R8MEMO_13"; and echo yes; or echo no)
t "cache: the two renders genuinely differ (no stale cache hit)" 1 (test "$R8MEMO_12" != "$R8MEMO_13"; and echo 1; or echo 0)
__tcz_thp_cacheclear

# =====================================================================
# drop-autoapply-debounce-seed Task 2: a channel keypress costs a redraw and
# NOTHING else. picker-seed-section Task 6 (superseded here) had a channel
# keypress recompute the cursor's OWN scheme inline (~40ms) on top of the
# redraw; the user tried the resulting build live and found even that felt
# sluggish stacked on the frame cost, and asked to debounce the seed
# entirely instead — zero palette work until input actually pauses. The
# batch (all visible strips + the anchor row) still runs once, but only
# after a 700ms settle poll (was 500ms).
# =====================================================================
set -l catfile $plugindir/functions/tmux-categorize.fish

# --- Step 1: the per-keystroke palette recompute is gone -------------------------
# picker-seed-section Task 6 added a third call site (a direct per-keystroke
# recompute in case left/right); drop-autoapply-debounce-seed Task 2 removes
# it outright, back to the original 2 (the batch reload and the anchor).
set -g EB6 (awk '/^function __tcz_theme_picker/,/^end$/' $catfile | string collect)
t "picker body extraction is non-empty" 1 (test -n "$EB6"; and echo 1; or echo 0)
# Count call sites rather than pattern-matching across lines. A multiline regex over
# a 700-line body is fragile and hard to prove non-vacuous; a count is neither.
# Task 7 (v6 recipes): the v5 palette function -> __tmux_lives_theme_render.
# Task 8 review fix: a genuinely NEW third site (case z, once per roll) — not
# a regression of the per-keystroke recompute this section verifies is gone;
# case left/right still contributes zero. 2 -> 3.
# Whole-branch review I2: __tcz_thp_seedbatch's roll-rebuild loop adds a
# FOURTH, legitimate site (rebuilding rollpals/rollfgs/rolltabsfgs for a
# changed seed, alongside the same reload+reanchor pair this section is
# about) — not a regression of the per-keystroke recompute either; that
# stays gone. 3 -> 4.
t "picker back to exactly 4 render call sites" 4 (string match -ra '__tmux_lives_theme_render_cached ' -- "$EB6" | count)
# Perf fence retained: one palette call must stay well under a redraw budget —
# still relevant to the batch's own cost, just no longer paid per keystroke.
# Task 7 (v6 recipes): times the picker's actual engine call now,
# __tmux_lives_theme_render, not the retired (now-deleted) v5 palette function.
set -g T6A (date +%s%N)
__tmux_lives_theme_render '#5f772b' mono 0.55 0.11 0.50 deep >/dev/null
set -g T6B (date +%s%N)
t "one render is under 150ms" yes (test (math "($T6B - $T6A) / 1000000") -lt 150; and echo yes; or echo no)

# --- Step 4b: strengthen the drain invariant --------------------------------------
# The suite pins the drain-loop count by exact literal pattern (1 with a literal
# `time 0`, 1 with `time $gap` — see :1448/:1456 above; picker-legibility-
# autoapply Task 6 took the literal-`time 0` count from 2 to 1 when it deleted
# __tcz_thp_sliders' own gap-less drain), which cannot see a NEW drain that
# omits the mandatory in-loop stty reassertion under some OTHER pattern (e.g.
# a literal `time 1`). A relative invariant closes that class: of the
# picker's 3 `while true` loops, exactly 2 are immediately followed, on
# their own next line, by SOME in-loop `stty min 0 time ...` reassertion — the
# exception is the main event loop, which does its own timed read further down
# its body, not on the line right after `while true`. (Both counts moved
# 4->3 / 3->2 with the sliders deletion; the invariant itself — total minus
# safe — stays 1, verified directly rather than assumed.)
set -l wt_total (count (string match -ar 'while true' -- (string split \n -- "$EB6")))
set -l wt_safe (string match -a -r 'while true(?=\n\s+stty min 0 time )' -- "$EB6" | count)
t "drain invariant: exactly one while-true loop (the main event loop) lacks an immediate in-loop stty reassertion" 1 (math "$wt_total - $wt_safe")

# --- Step 3 + 4: extract the (Task-6-updated) left/right arm and the flashfield-
# timeout settle block, and drive both for real via eval against a throwaway
# scope. eval, not source: source opens its own local scope, so a `set -l`
# inside would not survive the call returning (same rationale as $ARROW9WRAP
# above). Both extractions are content-anchored, not line-numbered, so later
# tasks' line drift is safe.
# fix round 1 (Minor 1): non-empty alone cannot see the inverse of the
# vacuity class this branch has hit repeatedly — if an exit anchor ever
# drifted (renamed, deleted), awk's range would run to literal EOF instead
# of stopping: still non-empty, but silently wrong (everything after the
# start, including every later case arm and the picker's own teardown
# calls). `f &&` before the exit test (rather than an unconditional exit
# pattern) additionally guards against the exit text ever matching BEFORE
# the start anchor is seen — not a live risk today (both anchors are
# verified unique at their indentation), but it costs nothing and is the
# same defensive shape used to catch the accidental-anchor-capture class
# elsewhere in this file. Both anchors' non-empty checks are paired with a
# negative-containment check against content known to sit well past the
# intended boundary, so a runaway extraction fails loudly instead of
# silently overrunning.
set -g ARROWLR6 (awk '/^            case left right$/{f=1} f && /^            case m$/{exit} f{print}' $catfile | string collect)
# `a` = the manual scheme recompute (2026-08-22). Extracted HERE, not beside its
# CASE*6 siblings further down, because __t6_e2e is both defined and CALLED
# above them — an eval of a not-yet-assigned wrapper is silently a no-op.
# NB the flag must be set on `case a` BEFORE `case enter` can end the range.
# Both labels are the theme picker's own: the landing loop's arms are
# `case enter r n` and its own, earlier `case cancel`.
set -g CASEA6 (awk '/^            case a$/{f=1} f && /^            case enter$/{exit} f{print}' $catfile | string collect)
set -g CASEA6WRAP "switch \$tok
$CASEA6
end"
t "case-a extraction is non-empty" 1 (test -n "$CASEA6"; and echo 1; or echo 0)
t "left/right arm extraction is non-empty (task 6)" 1 (test -n "$ARROWLR6"; and echo 1; or echo 0)
t "left/right arm extraction stopped before case m (did not run to EOF)" 0 (string match -q '*case m*' -- "$ARROWLR6"; and echo 1; or echo 0)
t "left/right arm extraction did not run all the way to the picker's teardown" 0 (string match -q '*functions -e __tcz_thp_reload*' -- "$ARROWLR6"; and echo 1; or echo 0)
set -g ARROWLR6WRAP "switch \$tok
$ARROWLR6
end"
# The flashfield-timeout block ("has input settled?") sits between the frame
# draw and the main switch; `set -l tok` through the line before `switch $tok`
# is unique in the file at this indentation.
set -g SETTLE6 (awk '/^        set -l tok$/{f=1} f && /^        switch \$tok$/{exit} f{print}' $catfile | string collect)
t "settle-block extraction is non-empty (task 6)" 1 (test -n "$SETTLE6"; and echo 1; or echo 0)
t "settle-block extraction stopped before the main switch (did not run to EOF)" 0 (string match -q '*case m*' -- "$SETTLE6"; and echo 1; or echo 0)
t "settle-block extraction did not run all the way to the picker's teardown" 0 (string match -q '*functions -e __tcz_thp_reload*' -- "$SETTLE6"; and echo 1; or echo 0)
# drop-autoapply-debounce-seed Task 2: pin the debounce VALUE, not merely
# that some stty reassertion exists — the drain-invariant guard above (and
# Task 4's DR4 below) only count occurrences of "stty min 0 time", which
# would pass just as happily on a `time 5` -> `time 10` slip as on the
# intended `time 5` -> `time 7` move. A literal substring on the extracted
# block is exact: "time 7 2>/dev/null" cannot also match "time 70 ..." or
# "time 5 ...", so this is sensitive to the actual tenths-of-a-second value.
t "settle poll is the new 700ms value (time 7)" 1 (string match -q '*stty min 0 time 7 2>/dev/null*' -- "$SETTLE6"; and echo 1; or echo 0)
t "settle poll is no longer the old 500ms value (time 5)" 0 (string match -q '*stty min 0 time 5 2>/dev/null*' -- "$SETTLE6"; and echo 1; or echo 0)

# Stub __tcz_popup_readkey (queue-based, same convention as $ARROW9WRAP's own
# harness above) and stty (no-op — no real tty to assert on under the
# harness) for the duration of these two arms' tests; both are restored below.
set -g __t6_real_readkey (functions __tcz_popup_readkey | string collect)
function __tcz_popup_readkey --description 'test stub (picker-seed-section Task 6): pops the next token off $__t6_rkq each call, "other" once exhausted.'
    if test (count $__t6_rkq) -gt 0
        echo $__t6_rkq[1]
        set -g __t6_rkq $__t6_rkq[2..-1]
    else
        echo other
    end
end
function stty
    # no-op: same rationale as the $ARROW9WRAP harness above — the extracted
    # arms toggle blocking mode around a scripted read, irrelevant here.
end
# __tcz_thp_reload stubbed as a call counter — the Step 3 discriminator IS
# that the per-keystroke path must NOT call it (a mistaken implementation
# that called the batch every keystroke would still move the cursor row
# correctly, so only a call-count assertion catches that class).
set -g __t6_reload_calls 0
function __tcz_thp_reload --description 'test stub (picker-seed-section Task 6): counts calls instead of recomputing the batch.'
    set -g __t6_reload_calls (math $__t6_reload_calls + 1)
end

# __tmux_lives_theme_render (Task 7 renamed from the v5 palette function)
# ALSO stubbed as a call counter here — this IS the Task 2 discriminator: a
# channel keypress must cost ZERO engine calls, not merely skip the batch
# reload. A mistaken implementation that still recomputed the cursor row
# inline would leave pals[1] looking plausible while still failing this
# count, which is why it is a dedicated counter and not inferred from
# pals[1] alone. The real engine implementation is captured first and
# restored immediately after the two assertion blocks below (RES6A/RES6B),
# before anything downstream needs a real result.
set -g __t6_real_render (functions __tmux_lives_theme_render | string collect)
t "captured the real engine render function before stubbing it" 1 (test -n "$__t6_real_render"; and echo 1; or echo 0)
set -g __t6_pal_calls 0
function __tmux_lives_theme_render --description 'test stub (drop-autoapply-debounce-seed Task 2, renamed for the Task 7 v6 engine): counts calls instead of computing a palette.'
    set -g __t6_pal_calls (math $__t6_pal_calls + 1)
end

function __t6_arrow --argument-names tok seedhex --description 'eval the REAL (Task-2-updated) case left/right arm against a throwaway scope seeded with one real catalog recipe (mono|0.55|0.11|0.50|deep) at sel=0/pi=1, editing=1, chan=1 fixed (the arm is a no-op at editing=0, already covered by Task 4/5 tests, not this task''s concern). Trailing argv seeds the readkey queue a held key would drain — a burst of "right right" simulates two more autorepeat presses beyond the initial one. Prints "<pals[1]>\x1e<flashfield>\x1e<seed>\x1e<reload_calls>\x1e<seeddirty>\x1e<pal_calls>".'
    set -l editing 1
    set -l chan 1
    set -l sel 0
    set -l seedr 0
    set -l seedg 0
    set -l seedb 0
    set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- $seedhex)
    if test (count $m) -eq 3
        set seedr (math "0x$m[1]")
        set seedg (math "0x$m[2]")
        set seedb (math "0x$m[3]")
    end
    set -l seed $seedhex
    # The strips start in sync with the seed; the arm under test is what
    # moves them apart. Without this, $stripseed is empty, every comparison
    # reports stale, and the staleness assertions pass for the wrong reason.
    set -l stripseed $seedhex
    set -l flashfield ''
    set -l seeddirty 0
    set -l recipes 'mono|0.55|0.11|0.50|deep'
    set -l pals 'stale stale stale stale stale stale stale'
    set -l fgs '#000000'
    set -l tabsfgs '#000000'
    set -g __t6_reload_calls 0
    set -g __t6_pal_calls 0
    set -g __t6_rkq $argv[3..-1]
    eval $ARROWLR6WRAP
    # Field 5 is DERIVED, exactly as the real loop derives it at the top of
    # each iteration — the channel arm no longer sets a flag (2026-08-22).
    set -l stale 0
    test "$seed" != "$stripseed"; and set stale 1
    printf '%s\x1e%s\x1e%s\x1e%s\x1e%s\x1e%s\n' "$pals[1]" "$flashfield" "$seed" "$__t6_reload_calls" "$stale" "$__t6_pal_calls"
end

set -g RES6A (__t6_arrow right '#000000')
set -g f6a (string split \x1e -- $RES6A)
# drop-autoapply-debounce-seed Task 2: the cursor's own scheme strip is no
# longer touched by a channel keypress at all — it stays on the stale
# placeholder until a real batch reload runs (the settle tests below).
t "channel edit leaves the scheme strip untouched (stale placeholder survives)" yes (test "$f6a[1]" = 'stale stale stale stale stale stale stale'; and echo yes; or echo no)
t "channel edit sets flashfield to seed (drives the settle timeout below)" seed "$f6a[2]"
t "channel edit's seed reflects the +8 delta (the redraw-only part still works)" '#080000' "$f6a[3]"
t "channel edit does not call the batch reload" 0 "$f6a[4]"
# fix round 1 (Important 1, still true): the batch is owed via a DEDICATED
# flag, not flashfield alone — flashfield is cleared by other arms (m/z/tab)
# that have no idea it also carries this obligation, which would otherwise
# silently cancel the deferred reload+reanchor. Assert the dedicated flag
# directly.
t "channel edit moves the seed off the one the strips were built from (stale)" 1 "$f6a[5]"
# THE discriminator: zero engine calls, not just "no batch reload call" — a
# mistaken implementation could skip the batch while still recomputing the
# cursor row inline, which only this count catches.
t "channel edit calls __tmux_lives_theme_render exactly 0 times" 0 "$f6a[6]"

# A held key: the drain now DISCARDS queued presses rather than summing them
# (picker-responsiveness Task 5 — see the R_LR_COALESCE test above for the
# same fix on the $ARROW9WRAP harness), and the arm still costs zero palette
# calls regardless of burst size — the whole point of debouncing is that a
# hold is exactly as cheap as a single tap.
set -g RES6B (__t6_arrow right '#000000' right right)
set -g f6b (string split \x1e -- $RES6B)
t "a 3-press coalesced burst still moves only +8, not +24" '#080000' "$f6b[3]"
t "a coalesced burst still leaves the scheme strip untouched" yes (test "$f6b[1]" = 'stale stale stale stale stale stale stale'; and echo yes; or echo no)
t "a coalesced burst still does not call the batch reload" 0 "$f6b[4]"
t "a coalesced burst also leaves the strips stale" 1 "$f6b[5]"
t "a coalesced burst still calls __tmux_lives_theme_render exactly 0 times" 0 "$f6b[6]"

# Restore the real engine render function before anything downstream needs
# a real result — the settle-block/BAND/e2e tests further down all depend on
# it, via the real reload/reanchor once those are restored in their own turn.
functions -e __tmux_lives_theme_render
eval $__t6_real_render

# --- Step 4: input settling triggers exactly one batch reload + reanchor --------
set -g __t6_reanchor_calls 0
function __tcz_thp_reanchor --description 'test stub (picker-seed-section Task 6): counts calls instead of recomputing the anchor row.'
    set -g __t6_reanchor_calls (math $__t6_reanchor_calls + 1)
end
function __t6_settle --argument-names flash dirty queued --description 'eval the REAL flashfield-timeout block (Step 4, fix round 1) with $flashfield and $seeddirty seeded independently (fix round 1 made them independent flags on purpose) and a stubbed readkey returning <queued>. Wrapped in a bounded for-loop, not source: the extracted body itself calls `continue` on the timeout path, which is only valid inside a loop, and a SECOND pass is expected on a genuine timeout with a still-nonempty flashfield-or-seeddirty condition already false (both cleared by the first pass), the block falls to its own else-branch real read — bounded so a coding mistake cannot spin forever. Prints "<reload_calls> <reanchor_calls> <flashfield> <seeddirty>".'
    set -l flashfield $flash
    set -l seeddirty $dirty
    set -l tok ''
    set -g __t6_reload_calls 0
    set -g __t6_reanchor_calls 0
    set -g __t6_rkq $queued
    for _pass in 1 2 3 4 5
        eval $SETTLE6
        break
    end
    printf '%s %s %s %s\n' $__t6_reload_calls $__t6_reanchor_calls "$flashfield" "$seeddirty"
end

set -g RES6T (__t6_settle seed 1 timeout)
set -g f6t (string split ' ' -- $RES6T)
# INVERTED 2026-08-22. These four used to assert that settling fired the
# deferred batch. The batch is gone: regenerating every visible scheme ~0.7s
# after you stop dragging a slider spent 310-800ms at the one moment you are
# looking at the colour block and not the strips. `a` does it on demand now.
# Kept rather than deleted, and inverted rather than weakened, because they are
# the guard against the auto-batch being reintroduced by accident.
t "settle no longer fires a batch reload (it is manual now)"          0 "$f6t[1]"
t "settle no longer fires a reanchor"                                 0 "$f6t[2]"
t "settle still clears flashfield"                                    '' "$f6t[3]"
t "settle leaves the stale flag SET — only `a` clears it"             1 "$f6t[4]"

# fix round 1 (Important 1) — the core of the fix: seeddirty alone, WITHOUT
# flashfield, must still drive the timed poll and fire the batch. This is
# exactly the state m/z/tab leave things in (they clear flashfield but never
# touch seeddirty) — before the fix this branch was gated on flashfield
# alone, so an empty flashfield meant no timed poll ever ran again and the
# owed batch was lost until another seed edit.
set -g RES6D (__t6_settle '' 1 timeout)
set -g f6d (string split ' ' -- $RES6D)
# INVERTED 2026-08-22, same reason. A dirty seed on its own must no longer
# arm the timed poll at all — that IS the automatic batch.
t "a dirty seed alone no longer fires a batch"        0 "$f6d[1]"
t "a dirty seed alone no longer fires a reanchor"     0 "$f6d[2]"
t "a dirty seed survives a settle (still stale)"      1 "$f6d[4]"

# Negative control: neither flag set -> no timed poll at all (falls to a
# blocking read instead), so the batch cannot fire. Queueing "timeout" here
# is harmless noise (the stub returns it as if it were a real keystroke); the
# only thing under test is that reload/reanchor stay at 0.
set -g RES6N (__t6_settle '' 0 timeout)
set -g f6n (string split ' ' -- $RES6N)
t "settle does nothing when neither flashfield nor seeddirty is set" "0 0" "$f6n[1] $f6n[2]"

set -g RES6K (__t6_settle seed 1 b)
set -g f6k (string split ' ' -- $RES6K)
t "a real key within the flash window does not call the batch reload" 0 "$f6k[1]"
t "a real key within the flash window does not call reanchor"         0 "$f6k[2]"
t "a real key within the flash window leaves flashfield alone (dispatch handles it normally)" seed "$f6k[3]"
t "a real key within the flash window leaves seeddirty owed (dispatch handles it normally)" 1 "$f6k[4]"

# Restore reload/reanchor to their REAL implementations for the remaining
# tests below — readkey/stty stay stubbed a little longer (the end-to-end
# test just below still needs them for the two extracted arms' own internal
# drains); both are restored at the very end of this section.
functions -e __tcz_thp_reload
eval $RB7
functions -e __tcz_thp_reanchor
set -g RA6 (awk '/function __tcz_thp_reanchor/,/^    end$/' $catfile | string collect)
t "reanchor body extraction is non-empty (task 6)" 1 (test -n "$RA6"; and echo 1; or echo 0)
eval $RA6

# --- Step 4: the current row's rendered band actually changes after a seed edit --
# Behavioural, not a grep for the call: __tcz_thp_reanchor exists precisely so
# the current row's band tracks a changed seed (its own comment says so). Prove
# it END TO END, no stubs on reload/reanchor this time — the REAL case
# left/right arm followed by the REAL flashfield-timeout settle block, exactly
# as the picker sequences them across two loop iterations — then render the
# SAME 15-col strip __tcz_theme_picker itself builds at its current-row draw
# site (__tcz_thp_cells "$anchpal") and diff the actual ANSI text against what
# the un-edited seed produces.
function __t6_band --argument-names seedhex --description 'eval the REAL __tcz_thp_reanchor against a fixed anchor recipe (mono|0.55|0.11|0.50|deep) for the given seed directly (no dispatch), then render the current-row''s band exactly as __tcz_theme_picker does at its own current-row draw site (~line 2190). Prints the rendered (ANSI) 15-col strip. Used both as the end-to-end test''s "before" baseline and standalone below to confirm reanchor itself is seed-sensitive.'
    set -l seed $seedhex
    set -l anch_theme mono
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anchpal ''
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    __tcz_thp_reanchor
    __tcz_thp_cells "$anchpal"
end
function __t6_e2e --argument-names old_seed --description 'end to end: the REAL case left/right arm moves the seed one channel-press (chan=1, +8), then the REAL flashfield-timeout block runs a genuine settle (queued token "timeout") — no reload/reanchor stubs, both real. Anchor recipe fixed at mono|0.55|0.11|0.50|deep, matching the anchor snapshot the picker takes at open. Prints the rendered current-row band AFTER settling.'
    set -l editing 1
    set -l chan 1
    set -l sel 0
    set -l seedr 0
    set -l seedg 0
    set -l seedb 0
    set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- $old_seed)
    if test (count $m) -eq 3
        set seedr (math "0x$m[1]")
        set seedg (math "0x$m[2]")
        set seedb (math "0x$m[3]")
    end
    set -l seed $old_seed
    set -l stripseed $old_seed
    set -l flashfield ''
    set -l seeddirty 0
    set -l recipes 'mono|0.55|0.11|0.50|deep'
    set -l pals 'stale stale stale stale stale stale stale'
    set -l fgs '#000000'
    set -l tabsfgs '#000000'
    set -l anch_theme mono
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anchpal ''
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    set -l tok right
    set -g __t6_rkq
    eval $ARROWLR6WRAP
    # 2026-08-22: the recompute is MANUAL. Dispatch a real `a` through the
    # same wrapper the other keys use, instead of eval'ing the settle block —
    # settling deliberately does nothing to the strips now.
    set -l tok a
    set -g __t6_rkq
    eval $CASEA6WRAP
    __tcz_thp_cells "$anchpal"
end
set -g BAND6BEFORE (__t6_band '#000000')
set -g BAND6AFTER (__t6_e2e '#000000')
set -g BAND6EXPECTED (__t6_band '#080000')
t "end-to-end band is non-empty after a real channel edit + a" yes (test -n "$BAND6AFTER"; and echo yes; or echo no)
t "end-to-end: the current row's band actually changes once a is pressed" no (test "$BAND6BEFORE" = "$BAND6AFTER"; and echo yes; or echo no)
# The "differs from before" check above is defeatable: a settle path that never
# reaches reanchor at all would leave $anchpal empty, and __tcz_thp_cells("")
# degrades to a 2-char blank strip (measured) — trivially different from the
# real 154-char band above, but for the wrong reason. Pin the EXACT expected
# band instead: a direct reanchor call for the seed the edit should have
# produced (#000000 + one chan-1 press = #080000, same arithmetic case-left/
# right itself performs).
t "end-to-end: pressing a refreshes the band to match the edited seed" "$BAND6EXPECTED" "$BAND6AFTER"

set -g BAND6A (__t6_band '#5f772b')
set -g BAND6B (__t6_band '#772b5f')
t "reanchor's band is non-empty for a real seed" yes (test -n "$BAND6A"; and echo yes; or echo no)
t "current row's rendered band changes after the seed changes" no (test "$BAND6A" = "$BAND6B"; and echo yes; or echo no)

# --- Step 4 fix round 1 (Important 1): a follow-up keypress must not cancel
# the deferred batch -----------------------------------------------------
# Reviewer repro: → m, → z, and → b ⇥ all left the current row's band stale
# for the rest of the picker session, because flashfield — cleared by these
# three unrelated arms with no idea it also carried a recompute obligation —
# used to be the SOLE signal gating the settle path. seeddirty (this fix
# round) is untouched by all three, so the deferred batch survives them.
# Extract the arms these sequences dispatch through and drive them for real
# — reload/reanchor both real (not stubbed) here, same as the base
# end-to-end test above, since m/z's own pre-existing reload call needs the
# real catalog to do anything meaningful.
set -g CASEM6   (awk '/^            case b$/{exit} /^            case m$/{f=1} f{print}' $catfile | string collect)
set -g CASEB6   (awk '/^            case t$/{exit} /^            case b$/{f=1} f{print}' $catfile | string collect)
set -g CASEZ6   (awk '/^            case tab$/{exit} /^            case z$/{f=1} f{print}' $catfile | string collect)
set -g CASETAB6 (awk '/^            case a$/{exit} /^            case tab$/{f=1} f{print}' $catfile | string collect)
# `a` is the manual scheme recompute inside edit mode (2026-08-22) — the key
# that replaced the deferred batch. Extracted so the sequences below can
# dispatch it for real instead of eval'ing the settle block.
# case cancel (esc/q) is a distinct case label from case a/enter/m/b/z/tab, and
# "case cancel" itself is NOT unique in the file (the landing loop, the session
# switcher, has its own, earlier one) — a plain start/exit awk pair the way
# CASETAB6 does it would risk landing on the wrong one. Disambiguate with a two-flag state
# machine: only start capturing once "case a" (unique in the file) has already
# been seen, so the "case cancel" that trips f=1 is guaranteed to be this
# picker's own.
set -g CASECANCEL6 (awk '/^            case a$/{seen=1} seen && /^            case cancel$/{f=1} f && /^        end$/{exit} f{print}' $catfile | string collect)
t "case-m body extraction is non-empty (task 6)"      1 (test -n "$CASEM6"; and echo 1; or echo 0)
t "case-b body extraction is non-empty (task 6)"      1 (test -n "$CASEB6"; and echo 1; or echo 0)
t "case-z body extraction is non-empty (task 6)"      1 (test -n "$CASEZ6"; and echo 1; or echo 0)
t "case-tab body extraction is non-empty (task 6)"    1 (test -n "$CASETAB6"; and echo 1; or echo 0)
t "case-cancel body extraction is non-empty (task 6)" 1 (test -n "$CASECANCEL6"; and echo 1; or echo 0)
t "case-cancel extraction is the edit-esc arm, not the switchers own cancel" 1 (string match -q '*BEGIN edit-esc*' -- "$CASECANCEL6"; and echo 1; or echo 0)
set -g SEQ6WRAP "switch \$tok
$ARROWLR6
$CASEM6
$CASEB6
$CASEZ6
$CASETAB6
$CASEA6
$CASECANCEL6
end"

function __t6_seq --argument-names old_seed --description 'end to end (fix round 1): the REAL case left/right arm (one chan-1 press, +8) followed by the REAL follow-up arm(s) named in argv[2..] ("m"/"z"/"b"/"tab", each dispatched via $SEQ6WRAP), then the REAL flashfield-timeout settle block run to a genuine timeout — reload/reanchor both real. Anchor recipe fixed at mono|0.55|0.11|0.50|deep, matching the anchor snapshot the picker takes at open. rows/STATIC_IDLE/STATIC_EDIT are seeded so a dispatched b (which recomputes WIN — picker-legibility-autoapply Task 3) does not spray a math error against undefined locals. Prints the rendered current-row band AFTER the whole sequence settles.'
    set -l editing 1
    set -l chan 1
    set -l sel 0
    set -l focus list
    set -l editseed ''
    set -l rows 52
    set -l STATIC_IDLE $STATIC9I
    set -l STATIC_EDIT $STATIC9E
    set -l seedr 0
    set -l seedg 0
    set -l seedb 0
    set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- $old_seed)
    if test (count $m) -eq 3
        set seedr (math "0x$m[1]")
        set seedg (math "0x$m[2]")
        set seedb (math "0x$m[3]")
    end
    set -l seed $old_seed
    # The strips start in sync with the seed; the arm under test is what
    # moves them apart. Without this, $stripseed is empty, every comparison
    # reports stale, and the staleness assertions pass for the wrong reason.
    set -l stripseed $old_seed
    set -l expanded 0
    set -l flashfield ''
    set -l seeddirty 0
    set -l recipes 'mono|0.55|0.11|0.50|deep'
    set -l toks 'mono soft'
    set -l pals 'stale stale stale stale stale stale stale'
    set -l fgs '#000000'
    set -l tabsfgs '#000000'
    set -l n 1
    set -l ndefault 1
    set -l anch_theme mono
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anchpal ''
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    # Step 1: a real channel edit (chan=1, +8) — the seed is now dirty.
    set -l tok right
    set -g __t6_rkq
    eval $SEQ6WRAP
    # Step 2: the follow-up sequence, one dispatched key per argv element.
    for k in $argv[2..-1]
        set tok $k
        set -g __t6_rkq
        eval $SEQ6WRAP
    end
    # The real loop derives staleness at the top of every iteration; do the
    # same before dispatching `a`, or the b-out sequences arrive with a stale
    # 0 and `a` correctly declines to recompute.
    set seeddirty 0
    test "$seed" != "$stripseed"; and set seeddirty 1
    # Step 3: the manual recompute. These sequences used to prove that m/z/tab
    # clearing $flashfield could not cancel the owed automatic batch. There is
    # no owed batch any more, but the sibling property survives and still
    # matters: none of those arms may clear the STALE flag, or the strips would
    # silently un-dim while still showing the old seed. Pressing `a` afterwards
    # must therefore still produce the fresh band.
    set tok a
    set -g __t6_rkq
    eval $SEQ6WRAP
    __tcz_thp_cells "$anchpal"
end

# Every sequence starts from the same seed (#000000) and the same single
# chan-1 press (+8), so the fresh band any of them should settle to is the
# SAME one $BAND6EXPECTED already pins above — reused, not recomputed.
set -g SEQ6_M    (__t6_seq '#000000' m)
set -g SEQ6_Z    (__t6_seq '#000000' z)
set -g SEQ6_BTAB (__t6_seq '#000000' b tab)
t "→ m then a: the band refreshes (m did not drop the stale flag)"      "$BAND6EXPECTED" "$SEQ6_M"
t "→ z then a: the band refreshes (z did not drop the stale flag)"      "$BAND6EXPECTED" "$SEQ6_Z"
t "→ b ⇥ then a: the band refreshes (tab did not drop the stale flag)"  "$BAND6EXPECTED" "$SEQ6_BTAB"

# --- final review Finding 1: esc while editing must re-arm the deferred
# recompute, not just revert $seed --------------------------------------
# None of m/z/b-tab above dispatch through case cancel (it is its own case
# label — a different arm entirely), so they cannot cover this. The pre-fix
# edit-esc arm reverted $seed to $editseed but touched neither seeddirty nor
# flashfield's settle-gate consumer, so the settle block's `if test
# "$seeddirty" = 1` never fired and every strip kept rendering the ABANDONED
# edited seed for the rest of the session even though $seed itself had
# reverted. editseed is pre-seeded to old_seed here (mirroring what the real
# `b` arm captures before any channel move), so the revert has a real prior
# value to land back on.
function __t6_esc_seq --argument-names old_seed --description 'end to end (Finding 1 fix): b →→→→ settle esc settle, matching the reviewers own repro row. A single right-then-immediate-esc is NOT enough to expose this bug: the arrow arm sets seeddirty itself, and esc pre-fix leaves it untouched (not cleared, not re-armed) — so a settle right after esc alone would fire "by accident" off the arrow press own flag and hide the defect. The real failure needs seeddirty to have already been DISCHARGED (cleared to 0 by a real settle) before esc runs, exactly as it is after a hexentry commit or a prior settle in the live repro. Sequence: (1) one real channel edit (chan=1, +8) — seed becomes the EDITED value, seeddirty=1; (2) a real settle — batch reload/reanchor run for the EDITED seed, seeddirty clears to 0; (3) the REAL case-cancel arm (tok=cancel, the token both esc and q map to) reverts $seed to $editseed=old_seed; (4) a second real settle. Pre-fix, step 4 settle gate is false (both flags already clear) so it never recomputes — the abandoned EDITED seeds palette survives. Post-fix, the case-cancel arm re-arms seeddirty in step 3, so step 4 recomputes for the REVERTED seed. Prints "<current-row band>\x1e<first scheme strips pals entry>" after both settles.'
    set -l editing 1
    set -l chan 1
    set -l sel 0
    set -l focus list
    set -l editseed $old_seed
    set -l rows 52
    set -l STATIC_IDLE $STATIC9I
    set -l STATIC_EDIT $STATIC9E
    set -l seedr 0
    set -l seedg 0
    set -l seedb 0
    set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- $old_seed)
    if test (count $m) -eq 3
        set seedr (math "0x$m[1]")
        set seedg (math "0x$m[2]")
        set seedb (math "0x$m[3]")
    end
    set -l seed $old_seed
    set -l stripseed $old_seed
    set -l expanded 0
    set -l flashfield ''
    set -l seeddirty 0
    set -l recipes 'mono|0.55|0.11|0.50|deep'
    set -l toks 'mono soft'
    set -l pals 'stale stale stale stale stale stale stale'
    set -l fgs '#000000'
    set -l tabsfgs '#000000'
    set -l n 1
    set -l ndefault 1
    set -l anch_theme mono
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anchpal ''
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    # Step 1: a real channel edit (chan=1, +8) — the seed becomes dirty.
    set -l tok right
    set -g __t6_rkq
    eval $SEQ6WRAP
    # Step 2: `a` — recompute the strips FOR THE EDITED SEED. This is what
    # makes step 3 interesting: the strips now hold a palette for a seed we
    # are about to abandon.
    set tok a
    set -g __t6_rkq
    eval $CASEA6WRAP
    # Step 3: esc while editing — reverts $seed to $editseed. The strips still
    # show the abandoned edit, so they are genuinely STALE, and a flag cleared
    # by step 2 and left alone by step 3 would wrongly call them fresh. This is
    # the ordering the $stripseed derivation exists for.
    set tok cancel
    set -g __t6_rkq
    eval $SEQ6WRAP
    printf '%s\x1e%s\n' "$seed" "$stripseed"
end

function __t6_pal1 --argument-names seedhex --description 'direct control (Finding 1 fix): the REAL __tcz_thp_reload for the given seed (unexpanded), no dispatch — returns the first catalog rows rendered palette (pals[1]), the scheme-strip counterpart to __t6_band, above, own current-row check.'
    set -l seed $seedhex
    set -l expanded 0
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    __tcz_thp_reload
    echo $pals[1]
end

set -g SEQ6_ESC (__t6_esc_seq '#000000')
set -g f6esc (string split \x1e -- $SEQ6_ESC)
t "→ a then esc: the seed reverts to the pre-edit value" '#000000' "$f6esc[1]"
set -g expected6esc (__t6_pal1 '#000000')
# The payoff: the strips still hold the ABANDONED seed's palette, so seed and
# stripseed disagree and the rows are correctly reported stale. A boolean flag
# cleared by `a` and untouched by esc would have called this fresh.
t "→ a then esc: the strips still hold the abandoned edit, so they read STALE" '#080000' "$f6esc[2]"
t "→ a then esc: seed and stripseed genuinely disagree" 1 (test "$f6esc[1]" != "$f6esc[2]"; and echo 1; or echo 0)

# Restore what this section stubbed.
eval $__t6_real_readkey
functions -e stty
functions -e __tcz_thp_reanchor

# --- picker-legibility-autoapply Task 5, RETIRED by drop-autoapply-debounce-seed
# Task 1: auto-apply on dwell is cancelled outright ------------------------
# The user tried d68deb0 live and reported it "wayyyy too much… everything
# is so lacking in responsivity" — their instruction was to cancel the
# feature, not default it off. These assertions claim the machinery is
# ABSENT. That inverts the usual TDD shape: every one of them FAILS against
# the pre-removal source (case 41 mapped to A in readkey's outer switch,
# case A existed and wrote tmux_lives_theme_autoapply, applydue was armed
# by the movement/m/z arms and consumed by the settle branch) and only
# PASSES once the removal below lands.

# A (byte 0x41) must no longer be mapped in readkey's OUTER switch — only
# the ESC-branch `case 41; echo up` (0x41 as the final byte of ESC [ A, the
# up arrow) may remain, and a bare A now falls through to the switch's own
# default, other.
t "readkey no longer maps 0x41 to A — falls through to other" other (printf A | __tcz_popup_readkey)
# ESC [ A must still resolve to up — the discriminator that this removal did
# not collaterally touch the ESC-branch's own, separate case 41.
t "ESC [ A still resolves to up (the ESC-branch case 41 is untouched)" up (printf '\x1b[A' | __tcz_popup_readkey)
# Exactly one case 41 should remain inside __tcz_popup_readkey itself (the
# ESC-branch up-arrow) — two would mean the outer-switch mapping is back;
# zero would mean the up arrow broke too.
t "readkey has exactly one case 41 left (the ESC-branch up arrow)" 1 (count (string match -ar 'case 41' -- (functions __tcz_popup_readkey | string collect)))

set -g PB9 (functions __tcz_theme_picker | string collect)
t "picker body extraction is non-empty" 1 (test -n "$PB9"; and echo 1; or echo 0)
t "picker has no case A arm" 0 (string match -qr 'case A\b' -- "$PB9"; and echo 1; or echo 0)
t "picker no longer reads or writes the autoapply universal" 0 (string match -q '*tmux_lives_theme_autoapply*' -- "$PB9"; and echo 1; or echo 0)
t "picker no longer declares an autoapply local" 0 (string match -ra 'set -l autoapply\b' -- "$PB9" | count)
t "picker no longer has an applydue variable anywhere" 0 (string match -ra 'applydue' -- "$PB9" | count)
# The browsing legend no longer advertises A auto (the tenth pair is gone —
# see the "browsing legend is 3 rows" arithmetic assertions above).
t "browsing legend no longer names A auto" 0 (string match -ra "'A' auto" -- "$PB9" | count)
# fix round 1 (Important 3): the four previewed/note assertions above all
# grep the FUNCTION body, not case a's own reachable span — proven
# insufficient with two one-token mutations, neither of which touches the
# function's own text: (a) replacing case a's body with `true` (the `a` key
# silently dead) and (b) dropping `--no-scope-shadowing` off
# __tcz_thp_apply_now's definition (the `a` arm, its only caller, becomes
# erroring no-ops, since the function then gets its own fresh scope and
# can no longer reach the caller's $focus/$sel/$previewed/$note at all).
# `a` is mode-dependent since 2026-08-22: apply-preview while browsing,
# manual scheme recompute while editing the seed. It used to be ungated, which
# meant it pushed a scheme to the REAL bar mid-slider-drag.
t "case a still reaches apply-preview" 1 (string match -q '*__tcz_thp_apply_now*' -- "$PB9"; and echo 1; or echo 0)
t "case a is gated on edit mode or staleness" 1 (string match -qr '(?ms)^ *case a$\n *if test "\$editing" = 1; or test "\$seeddirty" = 1' -- "$PB9"; and echo 1; or echo 0)
# Behavioural, not another grep: eval the REAL extracted function body
# ($aabody, from the "current is a live-state readout" section above) and
# call it for real, with fish/__tcz_tab_color/__tcz_recolor stubbed so no
# subprocess or live OSC emission actually fires. Checking that $previewed/
# $note change IN THE CALLER'S OWN SCOPE is what only --no-scope-shadowing
# makes possible — without it this whole block still runs, but previewed
# and note stay exactly as seeded (previewed 0 vs error, both wrong).
# tick-call-batching task 2 review fix: `fish` shadows a real BINARY, so a
# bare `functions -e fish` correctly un-shadows it (PATH resolution takes
# back over — nothing to restore). __tcz_tab_color/__tcz_recolor are
# themselves SOURCE-DEFINED fish functions with no such fallback: a bare
# `function __tcz_tab_color; ...; end` here REPLACES the real one loaded at
# this file's own `source functions/tmux-categorize.fish`, and the later
# bare `functions -e __tcz_tab_color` was found (while building the
# regression test just below) to erase that replacement into NOTHING rather
# than reveal the original — leaving both functions permanently undefined
# for the rest of this file. Pre-existing, harmless only because nothing
# after this block used to call either again; backed up and restored
# properly now, matching this file's own established convention elsewhere
# (functions -c ORIGINAL ORIGINAL_bak / functions -c ORIGINAL_bak ORIGINAL).
function fish; end
functions -c __tcz_tab_color __tcz_tab_color_apply_now_bak
function __tcz_tab_color; echo ''; end
functions -c __tcz_recolor __tcz_recolor_apply_now_bak
function __tcz_recolor; end
eval $aabody
set -l focus list
set -l sel 0
set -l seed '#5f772b'
set -l toks scheme1
set -l recipes 'mono|0.55|0.11|0.50|deep'
set -l previewed 0
set -l note ''
__tcz_thp_apply_now
t "calling the real apply_now changes previewed in the caller (proves --no-scope-shadowing)" 1 "$previewed"
t "calling the real apply_now changes note in the caller too" 1 (test -n "$note"; and echo 1; or echo 0)
functions -e __tcz_thp_apply_now fish __tcz_tab_color __tcz_recolor
functions -c __tcz_tab_color_apply_now_bak __tcz_tab_color; functions -e __tcz_tab_color_apply_now_bak
functions -c __tcz_recolor_apply_now_bak __tcz_recolor; functions -e __tcz_recolor_apply_now_bak

# ---------------------------------------------------------------------
# CRITICAL review fix (tick-call-batching task 2): __tcz_thp_apply_and_recolor
# writes @tmux_lives_tabs_color from a fish -c CHILD, then reads it straight
# back via __tcz_tab_color to push the OSC. The theme picker's while-true
# loop is the one genuinely long-lived pass in this codebase -- __tcz_tmux_load
# never re-fires across the whole session -- so without a flush right after
# the write, a SECOND apply in the same session would read back the FIRST
# apply's memoized value: pressing `a` on one scheme then another would freeze
# the user's ShellFish/iTerm2 tab colour at the first. The stub two blocks up
# (`function __tcz_tab_color; echo ''; end`) is exactly what hid this — the
# real accessor never met the real memo there. This test uses BOTH for real,
# against a real isolated -L server, and is mutation-proven below (comment
# out the flush, confirm both new assertions go red).
#
# __tcz_thp_apply_and_recolor's fish -c child needs a REAL, config-loaded
# fish that can autoload __tmux_lives_theme_apply_live -- unlike this whole
# suite's own outer isolation guard (a throwaway XDG_CONFIG_HOME with no
# fish/conf.d in it, deliberately, so THIS process's own set -U calls never
# touch the real store), so a second, dedicated throwaway XDG_CONFIG_HOME
# with just a copy of the plugin's conf.d/tmux-lives-install.fish (NOT
# conf.d/tmux.fish -- that file's autostart/session wiring is irrelevant here
# and no top-level statement in tmux-lives-install.fish needs it; verified by
# reading the file — its only top-level line seeds a harmless math constant)
# is swapped in for the two calls only, then restored.
set -l aarsock tcz-aar-$fish_pid
set -l aarhome (mktemp -d /tmp/tcz-aar-home.XXXXXX)
mkdir -p $aarhome/fish/conf.d
cp $plugindir/conf.d/tmux-lives-install.fish $aarhome/fish/conf.d/tmux-lives-install.fish
set -l aardir /tmp/tcz-aar-shim-$fish_pid
rm -rf $aardir; mkdir -p $aardir
printf '#!/bin/bash\nexec /usr/bin/tmux -f /dev/null -L %s "$@"\n' $aarsock > $aardir/tmux
chmod +x $aardir/tmux
command tmux -L $aarsock kill-server 2>/dev/null
for i in (seq 50)
    command tmux -L $aarsock list-sessions >/dev/null 2>&1; or break
end
command tmux -L $aarsock -f /dev/null new-session -d -s aar 2>/dev/null
sleep 0.2

set -l aar_path_save $PATH
set -l aar_xdg_save $XDG_CONFIG_HOME
set -gx PATH $aardir $PATH
set -gx XDG_CONFIG_HOME $aarhome
functions -q __tcz_tmux_flush; and __tcz_tmux_flush
__tcz_thp_apply_and_recolor '#111111' mono bar derived 0
set -l aar_first (__tcz_tab_color '')
__tcz_thp_apply_and_recolor '#222222' mono bar derived 0
set -l aar_second (__tcz_tab_color '')
set -l aar_live (command tmux -L $aarsock show -gv @tmux_lives_tabs_color 2>/dev/null)
set -gx PATH $aar_path_save
set -gx XDG_CONFIG_HOME $aar_xdg_save
command tmux -L $aarsock kill-server 2>/dev/null
rm -rf $aardir $aarhome

t "apply_and_recolor: two successive applies both actually reach the real server" 1 (test -n "$aar_first"; and test -n "$aar_second"; and echo 1; or echo 0)
t "apply_and_recolor: the second apply's read differs from the first (not stale)" yes (test "$aar_first" != "$aar_second"; and echo yes; or echo no)
t "apply_and_recolor: the second read matches the real live value, not the first" "$aar_live" "$aar_second"

# --- Task 4: edit-mode ↑↓ channel select must drain -------------------------
# The non-editing branch of `case up down pgup pgdn` already drains held
# repeats (see its own in-source comment); the editing branch (↑↓ picks the
# R/G/B channel) did not, so every autorepeat byte got its own full-frame
# rebuild. `chan` clamps at 1-3, which is why it read live as "jerk a
# couple times and then go dark until you let go".
set -l catfile $plugindir/functions/tmux-categorize.fish

# dispatcher-caught defect #1: the brief's own extraction range-matched on
# TWO bare `case` lines (`/case up down pgup pgdn/,/^            case left
# right$/`), which is not valid fish outside a switch block ("'case'
# builtin not inside of switch block") -- and `eval` still returns status 0
# on that parse error, so a plain non-empty check would PASS VACUOUSLY
# while the body underneath never ran at all. Skip the opening case line
# and stop before the closing one instead.
set -g EDITARM (awk '/^            case up down pgup pgdn$/{f=1;next} /^            case left right$/{exit} f' $catfile | string collect)
t "editarm extraction is non-empty" 1 (test -n "$EDITARM"; and echo 1; or echo 0)
t "editarm extraction does not begin with a bare case line (the range-match trap)" 0 (string match -qr '^\s*case\b' -- (string split \n -- "$EDITARM")[1]; and echo 1; or echo 0)
t "editarm extraction stopped before case left right (did not run past the arm)" 0 (string match -q '*case left right*' -- "$EDITARM"; and echo 1; or echo 0)
# Prove the extraction actually evals as a real switch-body fragment, not
# just that it is non-empty text -- the whole point of the trap above.
#
# fix (coordinator review): checking `$status` after `eval` does NOT
# discriminate here. `eval` runs its argument IN-PROCESS (no subprocess is
# forked), and fish routes a parse-time diagnostic through its own
# interpreter error channel rather than through the calling command's
# stderr fd -- confirmed directly: `eval "not_a_real_command_xyz"
# 2>$errfile` still prints the error to the real terminal and leaves the
# captured file at 0 bytes, for a broken body exactly as much as a clean
# one. The original version of this guard only asserted the probe printed
# "ok", which it did unconditionally regardless of whether the eval
# actually parsed -- fed the brief's own broken range-match extraction, it
# still printed "ok". Real fd redirection only works against a genuine
# child PROCESS, so this shells out to a throwaway `fish --no-config`
# child (a true subprocess, so `2>` on it captures real stderr) and
# asserts its captured stderr is empty. The child gets its own seed locals
# (same shape as the in-process behavioural harness below) plus stubs for
# every production function the extracted body calls: __tcz_popup_readkey,
# stty, and __tcz_thp_vismap -- the last one is needed ONLY here, since a
# --no-config child has no autoload path back into this plugin's own
# functions/ directory the way the rest of this suite (which sources it)
# does. Because the child is fully isolated, there is nothing of the
# parent's to save/restore around it, unlike the old in-process version.
function __t4_evalcheck --argument-names body --description 'run <body> as a real child fish --no-config process and print the byte count captured from its stderr -- 0 means it parsed and ran cleanly, nonzero means a parse/runtime error fired.'
    set -l scriptfile (mktemp)
    set -l errfile (mktemp)
    printf '%s\n' \
        'set -l editing 0' \
        'set -l chan 1' \
        'set -l tok up' \
        'set -l focus list' \
        'set -l sel 0' \
        'set -l sel2 0' \
        'set -l n 1' \
        'set -l WIN 1' \
        'function __tcz_popup_readkey; echo cancel; end' \
        'function stty; end' \
        'function __tcz_thp_vismap; echo 0; end' \
        >$scriptfile
    printf '%s\n' $body >>$scriptfile
    fish --no-config $scriptfile 2>$errfile
    set -l errbytes (wc -c <$errfile | string trim)
    command rm -f $scriptfile $errfile
    echo $errbytes
end
t "editarm extraction evals cleanly in a real child process (zero stderr bytes)" 0 (__t4_evalcheck "$EDITARM")
functions -e __t4_evalcheck

# dispatcher-caught defect #2: the brief's own drain-count assertion counts
# "while true" + immediate "stty min 0 time " matches across the WHOLE arm
# ($EDITARM), which already contains the NON-editing branch's own
# pre-existing, compliant drain -- so the count reads 1 before a single
# line of this task lands, and `t ... 1 $__t4_drains` PASSES VACUOUSLY
# pre-fix. Confirmed directly against the pre-fix source. Worse, once the
# editing branch gets its OWN compliant drain the arm-wide count becomes 2,
# so the brief's literal assertion (still expecting 1) would then FAIL
# post-fix -- backwards. Scope the count to the editing branch alone
# (between its own `if test "$editing" = 1` and the matching `else`) so it
# only reads a drain if THIS branch has one.
set -g EDITONLY (awk '
    /^            case up down pgup pgdn$/ {arm=1}
    arm && /^                if test "\$editing" = 1$/ {f=1; next}
    f && /^                else$/ {exit}
    f {print}
' $catfile | string collect)
t "editonly extraction is non-empty" 1 (test -n "$EDITONLY"; and echo 1; or echo 0)
t "editonly extraction stopped before the else (did not spill into the non-editing branch)" 0 (string match -q '*Drain, then move ONE row*' -- "$EDITONLY"; and echo 1; or echo 0)
set -g __t4_drains (string match -a -r 'while true(?=\n\s+stty min 0 time )' -- "$EDITONLY" | count)
t "editing branch itself has a compliant drain" 1 $__t4_drains

# Behavioural half: drive the REAL extracted arm with a stubbed reader that
# hands it a queued burst, and assert both that the burst was consumed and
# that `chan` advanced only once. Genuine discriminator: pre-fix the arm
# never reads past the first key, so the stub still has queued tokens left.
set -g __t4_queue down down down down
set -g __t4_fed 0
function __t4_readkey
    set -g __t4_fed (math $__t4_fed + 1)
    if test $__t4_fed -le (count $__t4_queue)
        echo $__t4_queue[$__t4_fed]
    else
        echo cancel
    end
end
function __t4_run
    # dispatcher-caught defect #3: `functions --copy OLD NEW` errors if NEW
    # already exists ("Function 'NEW' already exists. Cannot create copy of
    # 'OLD'") -- confirmed directly. The brief's harness copied the stub
    # straight over the still-live __tcz_popup_readkey without erasing it
    # first, which would abort here rather than swap the reader in.
    functions --copy __tcz_popup_readkey __t4_saved_readkey
    functions -e __tcz_popup_readkey
    functions --copy __t4_readkey __tcz_popup_readkey
    function stty; end
    set -l editing 1
    set -l chan 1
    set -l tok down
    set -l focus list
    set -l sel 0
    set -l sel2 0
    set -l n 35
    set -l WIN 31
    eval $EDITARM
    functions -e stty
    functions -e __tcz_popup_readkey
    functions --copy __t4_saved_readkey __tcz_popup_readkey
    functions -e __t4_saved_readkey
    echo "$chan $__t4_fed"
end
set -g __t4_res (string split ' ' -- (__t4_run))
t "editarm: chan advances exactly one step for a held burst" 2 "$__t4_res[1]"
t "editarm: the drain consumed the whole queued burst" 5 "$__t4_res[2]"
functions -e __t4_readkey __t4_run

# --- Task 5: the slider drain must DISCARD, not accumulate ------------------
# The seed's ←→ channel-value drain (added by Task 4 alongside the editing-mode
# ↑↓ channel-select drain) reads queued autorepeat but ACCUMULATES each queued
# key into delta (`set delta (math "$delta - 8")` / `+ 8`), so a burst applies
# one large jump and no intermediate value is ever drawn -- there is nothing
# to stop on. The list's own drain (case up down, non-editing) already
# discards instead of summing (see its 2026-07-29 fix, "accumulated meant a
# held key scrolls faster" above); this task makes the seed slider follow the
# same rule: exactly one 8-unit step per frame regardless of queue depth.
#
# dispatcher-caught defect: the brief's own extraction range-matches on TWO
# bare `case` lines (`/^case left right$/,/^case m$/`), which is not valid
# fish outside a switch block ("'case' builtin not inside of switch block"),
# and `eval` still returns status 0 on that parse error -- so a plain non-
# empty/contains check would PASS VACUOUSLY while nothing underneath the
# range ever actually ran. Skip the opening case line and stop before the
# closing one instead, the same technique Task 4 used for EDITARM.
set -g LRARM (awk '/^            case left right$/{f=1;next} /^            case m$/{exit} f' $catfile | string collect)
t "lrarm extraction is non-empty" 1 (test -n "$LRARM"; and echo 1; or echo 0)
t "lrarm extraction does not begin with a bare case line (the range-match trap)" 0 (string match -qr '^\s*case\b' -- (string split \n -- "$LRARM")[1]; and echo 1; or echo 0)
t "lrarm extraction stopped before case m (did not run past the arm)" 0 (string match -q '*case m*' -- "$LRARM"; and echo 1; or echo 0)

# The accumulating forms must be gone from the drain body.
set -g __t5_acc (string match -a -r 'set delta \(math' -- "$LRARM" | count)
t "lrarm: the drain no longer accumulates delta" 0 $__t5_acc

# Prove the extraction actually evals as a real switch-body fragment, not just
# that it is non-empty text -- same discriminator Task 4 established: $status
# after an in-process `eval` does NOT see a parse error (fish routes it
# through the interpreter's own error channel, not the calling command's
# stderr fd), so this shells out to a throwaway `fish --no-config` child (a
# real subprocess, so `2>` on it captures real stderr) with stubs for every
# production function/local the extracted body touches.
function __t5_evalcheck --argument-names body --description 'run <body> as a real child fish --no-config process and print the byte count captured from its stderr -- 0 means it parsed and ran cleanly, nonzero means a parse/runtime error fired.'
    set -l scriptfile (mktemp)
    set -l errfile (mktemp)
    printf '%s\n' \
        'set -l editing 1' \
        'set -l chan 1' \
        'set -l tok right' \
        'set -l seedr 100' \
        'set -l seedg 100' \
        'set -l seedb 100' \
        'set -l seed "#646464"' \
        'set -l flashfield ""' \
        'set -l seeddirty 0' \
        'function __tcz_popup_readkey; echo cancel; end' \
        'function stty; end' \
        >$scriptfile
    printf '%s\n' $body >>$scriptfile
    fish --no-config $scriptfile 2>$errfile
    set -l errbytes (wc -c <$errfile | string trim)
    command rm -f $scriptfile $errfile
    echo $errbytes
end
t "lrarm extraction evals cleanly in a real child process (zero stderr bytes)" 0 (__t5_evalcheck "$LRARM")
functions -e __t5_evalcheck

# Behavioural half: drive the REAL extracted arm with a stubbed reader holding
# four queued `right`s, and assert the channel moved by exactly one 8-unit
# step rather than five. Genuine discriminator: pre-fix (summing) this yields
# 140 -- seedr starts at 100, delta initialises to 8 (tok=right), and four
# queued rights each add 8 more (100 + 8 + 8*4 = 140); post-fix (discarding)
# it yields 108 (100 + 8, the queued rights swallowed without effect).
set -g __t5_queue right right right right
set -g __t5_fed 0
function __t5_readkey
    set -g __t5_fed (math $__t5_fed + 1)
    if test $__t5_fed -le (count $__t5_queue)
        echo $__t5_queue[$__t5_fed]
    else
        echo cancel
    end
end
function __t5_run
    # dispatcher-caught defect: `functions --copy OLD NEW` errors if NEW
    # already exists -- erase the live __tcz_popup_readkey before copying the
    # stub over it (Task 4 hit and fixed the same trap for EDITARM's harness).
    functions --copy __tcz_popup_readkey __t5_saved_readkey
    functions -e __tcz_popup_readkey
    functions --copy __t5_readkey __tcz_popup_readkey
    function stty; end
    set -l editing 1
    set -l chan 1
    set -l tok right
    set -l seedr 100
    set -l seedg 100
    set -l seedb 100
    set -l seed '#646464'
    set -l flashfield ''
    set -l seeddirty 0
    eval $LRARM
    functions -e stty
    functions -e __tcz_popup_readkey
    functions --copy __t5_saved_readkey __tcz_popup_readkey
    functions -e __t5_saved_readkey
    echo $seedr
end
set -g __t5_r (__t5_run)
t "lrarm: a held burst moves the channel one step, not five" 108 "$__t5_r"
functions -e __t5_readkey __t5_run

# --- picker-responsiveness-and-layout Task 7: the picker opens on the full
# catalog (35), m now collapses to the curated 14 instead of expanding to 35.
# The brief's own legend assertion (grepping for the quoted literal 'm
# expand') is vacuous: the real pair is `m more` (unquoted, bare words), so
# that pattern matches nothing before OR after this change. Assert against
# the real text instead: the new pair must read `m curated`, and the old `m
# more` must be gone.
set -g SLB7 (functions __tcz_theme_picker | string collect)
set -g __t7_init (string match -rg 'set -l expanded (\d)' -- "$SLB7")
t "picker opens expanded" 1 "$__t7_init"
set -g __t7_legnew (string match -a -r 'm curated' -- "$SLB7" | count)
t "legend says m curated" 1 $__t7_legnew
set -g __t7_legold (string match -a -r 'm more' -- "$SLB7" | count)
t "legend no longer says m more" 0 $__t7_legold

# --- whole-branch review (33a0fc2..19ae7bc), I-1: the reload invariant has
# no test ---------------------------------------------------------------
# The spec (docs/superpowers/specs/2026-08-13-picker-responsiveness-and-
# layout-design.md:73) names this explicitly and says "It gets its own
# test" — the plan's self-review wrongly credited Task 1 Step 5 with
# covering it; Step 5 only wires __tcz_thp_cacheclear into
# __tcz_thp_reload's first line, it adds no assertion. The reviewer proved
# it consequential by mutation: adding one line inside `case tab` that
# writes `set pals[1] '...'` directly makes the picker render stale colours
# indefinitely (the row cache misses on the selflag flip that follows a tab
# press, but the swatch-cell cache — keyed by the unchanged scheme INDEX —
# still hits, so both layers serve old ink), while the whole pre-existing
# suite stays ALL PASS. Not a shipped bug — every real assignment site was
# traced and is correct — but a missing guard on the invariant that is what
# makes the bare-integer cache key legal in the first place.
#
# __tcz_thp_reload is a NESTED closure inside __tcz_theme_picker, so a
# "picker body" extraction CONTAINS the reload body verbatim, and every
# assignment inside reload is counted twice if compared naively. The
# invariant instead holds iff the whole-picker-body count of qualifying
# assignment LINES equals the reload-body-only count — i.e. there are ZERO
# such lines anywhere in the picker OUTSIDE __tcz_thp_reload. Both regions
# are bounded the same way $RB7 already is above: an awk range ending at
# the column-0 `end` for the outer function, or the 4-space-indented `end`
# that closes a --no-scope-shadowing nested one (this file's own
# indentation convention: a function's closing `end` sits at the same
# indent as its own `function` keyword). Each extracted region is then
# split into real lines before matching, so `^...` anchors against every
# individual line — no (?m) multiline mode needed, and no risk of a
# multi-line blob silently matching only at its very start.
set -l catfile $plugindir/functions/tmux-categorize.fish
set -l RWPBODY (awk '/^function __tcz_theme_picker/,/^end$/' $catfile | string collect)
t "I-1: picker body extraction is non-empty" 1 (test -n "$RWPBODY"; and echo 1; or echo 0)
set -l RWRBODY (awk '/function __tcz_thp_reload/,/^    end$/' $catfile | string collect)
t "I-1: reload body extraction is non-empty" 1 (test -n "$RWRBODY"; and echo 1; or echo 0)
set -l RWPLINES (string split -- \n -- "$RWPBODY")
set -l RWRLINES (string split -- \n -- "$RWRBODY")
set -l RWPCOUNT (count (string match -ar '^\s*set (?:-a )?(?:toks|pals|fgs|tabsfgs|recipes)\b' -- $RWPLINES))
set -l RWRCOUNT (count (string match -ar '^\s*set (?:-a )?(?:toks|pals|fgs|tabsfgs|recipes)\b' -- $RWRLINES))
t "I-1: reload invariant — every toks/pals/fgs/tabsfgs/recipes write is inside __tcz_thp_reload" yes (test "$RWPCOUNT" -eq "$RWRCOUNT"; and echo yes; or echo no)

# Companion pin: anchpal is the same shape of hazard — its readers elsewhere
# in the picker assume it is always freshly computed for the current
# anchor, which is only true if every write is confined to
# __tcz_thp_reanchor itself. Its three call sites (~:1981, :2041, :2497)
# may only CALL it, never assign anchpal directly.
set -l RWANCHORBODY (awk '/function __tcz_thp_reanchor/,/^    end$/' $catfile | string collect)
t "I-1: reanchor body extraction is non-empty" 1 (test -n "$RWANCHORBODY"; and echo 1; or echo 0)
set -l RWANCHORLINES (string split -- \n -- "$RWANCHORBODY")
set -l RWPANCHCOUNT (count (string match -ar '^\s*set (?:-a )?anchpal\b' -- $RWPLINES))
set -l RWRANCHCOUNT (count (string match -ar '^\s*set (?:-a )?anchpal\b' -- $RWANCHORLINES))
t "I-1: anchpal writes are confined to __tcz_thp_reanchor" yes (test "$RWPANCHCOUNT" -eq "$RWRANCHCOUNT"; and echo yes; or echo no)

# --- Task 7: the picker carries five-field v6 recipes -----------------------
# The picker is an interactive raw-tty loop and cannot be driven end to end
# here, so assert on the source shape — bounded to the function body, with a
# positive count so it cannot pass vacuously. "body was actually captured" are
# the vacuity guards: `functions` on a missing name yields the empty string,
# against which every `string match` returns false and every "no X remains"
# assertion passes.
set -g A6PICK (functions __tcz_theme_picker | string collect)
t "picker: sources the v6 catalog" 1 (string match -q '*__tmux_lives_theme_catalog_v6_default*' -- "$A6PICK"; and echo 1; or echo 0)
t "picker: renders through the v6 entry point" 1 (string match -q '*__tmux_lives_theme_render*' -- "$A6PICK"; and echo 1; or echo 0)
t "picker: body was actually captured" 1 (test (string length "$A6PICK") -gt 2000; and echo 1; or echo 0)
set -g A6APPLY (functions __tcz_thp_apply_and_recolor | string collect)
t "apply_and_recolor: body was actually captured" 1 (test (string length "$A6APPLY") -gt 200; and echo 1; or echo 0)
t "apply_and_recolor: no phase argument remains" 0 (string match -q '*anch_phase*' -- "$A6APPLY"; and echo 1; or echo 0)

# --- Task 6: colour ordering (Option A, 2026-09-15) --------------------------
# The key is built from the `tabs` role ALONE — group (coloured / near-grey /
# unusable), then a 30-degree hue bucket CENTRED on the seed hue, then
# lightness DESCENDING. Centring is what stops the seed's own family
# splitting between the top and bottom of the list; bucketing is what lets
# lightness decide inside a family (the old key compared hue at 0.001
# degrees across all seven roles, so its lightness tie-breaker never ran).
# New width: %d (group, always 1 char since group is always 0/1/2) +
# %02d (bucket) + %08.3f (lightness field) = 11, not the old 84 (7 blocks).
set -g T6K (__tcz_thp_sortkey 120 '#101010 #2a2a2a #444444 #5e5e5e #787878 #929292 #acacac')
t "T6: key is fixed width" 11 (string length -- "$T6K")
# Two palettes differing only in the TABS hue must order by that hue, and the
# one nearer the seed hue clockwise must come first. Kept from the
# pre-Option-A block: still holds under the new key — it is not an
# assertion about the old key's 7-block walk order, just about tabs hue
# mattering relative to the seed, which the new key still does exclusively.
set -g T6A '#202020 #303030 #d02020 #404040 #505050 #606060 #707070'
set -g T6B '#202020 #303030 #20d020 #404040 #505050 #606060 #707070'
t "T6: green seed puts the green-tabs palette first" "2 1" (string join ' ' (__tcz_thp_order '#20d020' "$T6A" "$T6B"))
t "T6: red seed puts the red-tabs palette first" "1 2" (string join ' ' (__tcz_thp_order '#d02020' "$T6A" "$T6B"))
# Determinism: the row caches are keyed by position, so a wobbling order
# would silently mis-key them. Kept unchanged from the pre-Option-A block.
t "T6: order is deterministic across repeated calls" (string join ' ' (__tcz_thp_order '#20d020' "$T6A" "$T6B")) (string join ' ' (__tcz_thp_order '#20d020' "$T6A" "$T6B"))
# Deleted from the pre-Option-A block: "tabs (the FIRST swatch-strip block),
# not bar, decides when two blocks disagree" (T6E/T6F). That assertion
# existed only to prove the OLD key's 7-block walk order put tabs ahead of
# bar; the new key never looks at bar at all, so the question it asked no
# longer has meaning (the fixtures still happen to sort "2 1" under the new
# key too, purely because tabs still is the only field examined — checked,
# not assumed — but that would no longer distinguish this key from any
# other tabs-only design, so keeping it would assert nothing new).

function __t6a_pal --argument-names tabs --description 'a 7-hex palette whose tabs (role 3) is <tabs>; other roles fixed and irrelevant to the key'
    echo "#101010 #202020 $tabs #303030 #404040 #505050 #606060"
end
# seed hue 133.762 (a green seed, matching the user's #78b34c — measured with
# __tmux_lives_hex_to_rgb01 + __tmux_lives_rgb_to_oklch, not the brief's
# rounded "134")
set -g T6SEED '#78b34c'
# same family as the seed, one light one dark: light must come first.
# Measured: the brief's original T6L (#9fd07f, hue-diff 0.067deg) has a
# SMALLER raw hue-distance-from-seed than its T6D (#3d5b28, diff 0.170deg)
# -- so the OLD key, which sorts by that raw distance before lightness,
# already puts the lighter one first BY COINCIDENCE (matching hue tracked
# lightness for that specific pair), and the assertion could not have gone
# red against the pre-fix code. Swapped T6L to #93c775 (diff 1.076deg,
# LARGER than T6D's 0.170deg): the old key now ranks T6D first (smaller raw
# distance) while Option A ranks T6L first (same bucket, higher L) --
# a genuine disagreement. Confirmed both changed assertions actually FAIL
# against the pre-fix code (Step 2 evidence).
set -g T6L (__t6a_pal '#93c775')
set -g T6D (__t6a_pal '#3d5b28')
t "T6A: inside one hue family the lighter tabs sorts first" "1 2" (string join ' ' (__tcz_thp_order $T6SEED "$T6L" "$T6D"))
t "T6A: and the reverse input order gives the same result" "2 1" (string join ' ' (__tcz_thp_order $T6SEED "$T6D" "$T6L"))
# a tabs hue a few degrees BELOW the seed hue must stay in the seed's own
# bucket, not wrap to the end of the list. Measured: the brief's original
# fixture (#6c9451) is H=133.810, i.e. 0.048deg ABOVE the seed (H=133.762),
# not "~0.1 deg below" as the brief claimed — too close, and in the wrong
# direction, to exercise the mod-360 wraparound this test is meant to probe.
# #6e9450 measures H=132.609, 1.153deg BELOW the seed, so its raw clockwise
# distance is ~358.85deg (close to the 360 boundary) and only the +15/mod-360
# centring folds it back into bucket 0. Swapped the fixture, not the
# assertion. A far family (purple, #9d72b3, H=313.73) must sort after both.
set -g T6BELOW (__t6a_pal '#6e9450')
set -g T6FAR (__t6a_pal '#9d72b3')
t "T6A: a tabs hue just below the seed stays with the seed family" "1 2" (string join ' ' (__tcz_thp_order $T6SEED "$T6BELOW" "$T6FAR"))
# near-grey tabs (chroma < 0.05) go last whatever their hue. Measured: the
# brief's original T6GREY (#77876d) has hue 133.454, i.e. slightly BELOW the
# seed -- its raw (uncentered) hue-distance under the OLD key wraps to
# ~359.7deg, which coincidentally is ALSO near the far end of the old key's
# range, so the old key sorted it last too, for the wrong reason (wraparound,
# not grey detection) -- the assertion could not have gone red against the
# pre-fix code. Swapped to #7a8276 (hue 135.0, ~1.24deg ABOVE the seed, so
# its raw distance is small and the OLD key would rank it FIRST, ahead of
# T6FAR) -- a genuine disagreement with Option A's group field, which always
# demotes near-grey regardless of hue. Confirmed this changed assertion
# actually FAILs against the pre-fix code (Step 2 evidence).
set -g T6GREY (__t6a_pal '#7a8276')
t "T6A: a near-grey tabs sorts after every coloured one" "2 1" (string join ' ' (__tcz_thp_order $T6SEED "$T6GREY" "$T6FAR"))
# Fix round 1 (2026-09-15): near-grey tabs must sort by LIGHTNESS ALONE, not
# by hue bucket then lightness — a grey's hue is not visible on screen, so
# ordering greys by hue reads as arbitrary. Measured: T6GREYLATE (#a08296)
# is H=338.654, C=0.046141 (bucket 7 relative to the seed, comfortably
# under the 0.05 near-grey ceiling), T6GREY/#7a8276 above is H=134.998,
# C=0.02022 (bucket 0). T6GREYLATE is LIGHTER (L=0.641057 vs T6GREY's
# L=0.596284) but sits in the LATER bucket — bucket-then-lightness sorts
# T6GREY first (smaller bucket number wins before lightness is ever read);
# lightness-alone must sort T6GREYLATE first regardless of either one's hue.
set -g T6GREYLATE (__t6a_pal '#a08296')
t "T6A: near-grey tabs sort by lightness alone, hue bucket ignored" "1 2" (string join ' ' (__tcz_thp_order $T6SEED "$T6GREYLATE" "$T6GREY"))
# unusable tabs sorts last of all
set -g T6BAD (__t6a_pal 'notahex')
t "T6A: an unusable tabs sorts last" "1 2" (string join ' ' (__tcz_thp_order $T6SEED "$T6FAR" "$T6BAD"))
# stability: equal keys keep input order
set -g T6SAME (__t6a_pal '#9d72b3')
t "T6A: identical palettes keep their input order" "1 2" (string join ' ' (__tcz_thp_order $T6SEED "$T6FAR" "$T6SAME"))


# --- Task 7: the order toggle -------------------------------------------------
# Review fix: the previous comment here ("carries state forward TWICE —
# reorder, read, reorder back, read") described a dynamic double-toggle that
# none of the four assertions below actually run — every one of them is a
# static single-pass grep/awk check against the picker's own source text, not
# an executed toggle. Corrected to say what is actually verified: `o` is
# wired up as a dispatch case, that case's own text names the ONE
# invalidation point (__tcz_thp_reload), and the persisted universal's name
# is spelled correctly at exactly its two legitimate sites (read + write).
# The live-execution gap this left — does __tcz_thp_reload ACTUALLY produce a
# correct, lockstep permutation when $order=colour, not just call something
# named __tcz_thp_reload — is closed below by a real eval'd run, not a grep.
set -g T7SRC (functions __tcz_theme_picker)
t "T7: picker source is non-empty" 1 (test (string length -- "$T7SRC") -gt 1000; and echo 1; or echo 0)
t "T7: o is dispatched" 1 (printf '%s\n' $T7SRC | grep -cE '^\s+case o$')
# `/^ +case o$/,/^ +case /` looks tempting but is unsatisfiable: GNU awk closes
# a range on the SAME line when it matches both the start and end pattern, and
# "case o" itself always matches the generic end pattern `^ +case ` — so that
# range can never capture anything past its own first line (verified: it
# prints exactly one line, "            case o", for ANY body). Scoped instead
# with this suite's own established exit/flag idiom (see the case-tab/case-z
# pairs elsewhere in this file) against the concrete next arm, and checking
# for the actual call this arm makes — __tcz_thp_reload, not
# __tcz_thp_cacheclear directly, since reload is what the design routes
# through and cacheclear's own name never appears in this arm's own text.
t "T7: the toggle clears the row caches" 1 (printf '%s\n' $T7SRC | awk '/^            case b$/{exit} /^            case o$/{f=1} f{print}' | grep -c '__tcz_thp_reload')
# Read (init) and write (toggle) each spell the universal name once, on their
# own line -- a correct, ordinary shape for a universal, not a defect to
# collapse to one occurrence via indirection. Renamed (review fix): this
# counts BOTH legitimate sites, not just the read.
t "T7: the order universal is spelled at both its read and write sites" 2 (printf '%s\n' $T7SRC | grep -c 'tmux_lives_theme_order')
# mono-only picker toggle (Task 2): same shape, its own universal — read
# (init) once, write (M toggle) once.
t "T2: the mono_only universal is spelled at both its read and write sites" 2 (printf '%s\n' $T7SRC | grep -c 'tmux_lives_theme_mono_only')

# Review fix (promoted from Minor): everything above is a static grep/awk
# check against source text -- it proves `case o` NAMES __tcz_thp_reload and
# proves __tcz_thp_order sorts correctly in isolation (Task 6's own tests),
# but nothing had ever actually RUN __tcz_thp_reload with $order=colour and
# checked what came out. That seam -- two things each individually tested,
# never driven together -- is exactly how this project's last cycle shipped
# a Critical that survived nine clean task reviews (a migration reset
# tested in isolation, never as part of the real chain). Close it here with
# a live eval'd run, the same $RB7 technique __t7_reload_compose and
# __t9_case_m already use above. Re-eval $RB7 immediately before use rather
# than trusting it survived every stub/erase other tests apply to
# __tcz_thp_reload between here and there (several do, e.g. the counting
# stub at picker-seed-section Task 6's tests) -- $RB7 itself is untouched
# (set -g once, never reassigned), so re-eval'ing is cheap insurance, not a
# guess.
eval $RB7
function __t7ord_reload_into --argument-names suffix orderval --description 'call the REAL __tcz_thp_reload against a throwaway scope with $order set to <orderval>, then publish all five resulting index-parallel arrays into globals named <array>_<suffix> so two calls (catalog baseline vs colour) survive both returns and can be compared afterward.'
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    set -l cachekeys
    set -l cacheblobs
    set -l seed '#5f772b'
    set -l expanded 1
    set -l order $orderval
    __tcz_thp_reload
    set -g "T7ORD_toks_$suffix" $toks
    set -g "T7ORD_pals_$suffix" $pals
    set -g "T7ORD_fgs_$suffix" $fgs
    set -g "T7ORD_tabsfgs_$suffix" $tabsfgs
    set -g "T7ORD_recipes_$suffix" $recipes
end
__t7ord_reload_into base catalog
__t7ord_reload_into ord colour
t "T7 live: order=colour reload keeps the full 42-row catalog" 42 (count $T7ORD_toks_ord)
# The permutation __tcz_thp_reload is EXPECTED to have applied internally,
# computed independently here from the catalog-order baseline -- confirmed
# non-identity for this seed (real catalog hues, not a coincidence the test
# could pass by accident) so a broken/unpermuted array cannot slip through
# by matching its own unpermuted self.
set -g T7ORD_PERM (__tcz_thp_order '#5f772b' $T7ORD_pals_base)
t "T7 live: the independently-computed permutation is not the identity" no (test (string join ' ' -- $T7ORD_PERM) = (string join ' ' -- (seq 1 (count $T7ORD_PERM))); and echo yes; or echo no)
function __t7ord_apply_perm --description 'apply $T7ORD_PERM to a given list, printing the permuted result one per line.'
    set -l src $argv
    for i in $T7ORD_PERM
        printf '%s\n' $src[$i]
    end
end
# Five separate assertions, one per array, each checked against the SAME
# $T7ORD_PERM -- this is what "lockstep" means and what the mutation below
# proves this catches: a permutation applied to some arrays and not others
# (or applied inconsistently) fails exactly the arrays it desyncs, not all
# five uniformly.
t "T7 live: toks permuted to match __tcz_thp_order" yes (test (string join \x1e -- (__t7ord_apply_perm $T7ORD_toks_base)) = (string join \x1e -- $T7ORD_toks_ord); and echo yes; or echo no)
t "T7 live: pals permuted in lockstep with toks" yes (test (string join \x1e -- (__t7ord_apply_perm $T7ORD_pals_base)) = (string join \x1e -- $T7ORD_pals_ord); and echo yes; or echo no)
t "T7 live: fgs permuted in lockstep with toks" yes (test (string join \x1e -- (__t7ord_apply_perm $T7ORD_fgs_base)) = (string join \x1e -- $T7ORD_fgs_ord); and echo yes; or echo no)
t "T7 live: tabsfgs permuted in lockstep with toks" yes (test (string join \x1e -- (__t7ord_apply_perm $T7ORD_tabsfgs_base)) = (string join \x1e -- $T7ORD_tabsfgs_ord); and echo yes; or echo no)
t "T7 live: recipes permuted in lockstep with toks" yes (test (string join \x1e -- (__t7ord_apply_perm $T7ORD_recipes_base)) = (string join \x1e -- $T7ORD_recipes_ord); and echo yes; or echo no)

# --- mono-only picker toggle (Task 2): the reload composes the mono grid,
# lockstep, live -----------------------------------------------------------
# Same discipline the T7 block right above this one already established for
# the colour-order permutation: a static grep proves the SHAPE of the wiring
# (T2/T7SRC checks above), a live eval'd run proves it actually PRODUCES the
# right thing when driven for real. "Coverage that tested each link but
# never the composition" is exactly the shape that let a Critical through
# nine clean reviews on this project's last cycle (theme_clobber_during_dev
# migration chain) — this is the composition test.
eval $RB7
function __t2mono_reload_into --argument-names suffix mono orderval --description 'call the REAL __tcz_thp_reload against a throwaway scope with $mono_only=<mono> and $order=<orderval>, then publish all five resulting index-parallel arrays into globals named <array>_<suffix>.'
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    set -l cachekeys
    set -l cacheblobs
    set -l seed '#5f772b'
    set -l expanded 1
    set -l order $orderval
    set -l mono_only $mono
    __tcz_thp_reload
    set -g "T2MONO_toks_$suffix" $toks
    set -g "T2MONO_pals_$suffix" $pals
    set -g "T2MONO_fgs_$suffix" $fgs
    set -g "T2MONO_tabsfgs_$suffix" $tabsfgs
    set -g "T2MONO_recipes_$suffix" $recipes
end
__t2mono_reload_into mono 1 catalog
t "T2 live: mono-only reload composes exactly the 36-row grid" 36 (count $T2MONO_toks_mono)
# Ground truth read directly off the shipped grid builder — never restated by
# hand (the same "read off the engine, don't restate" discipline the mono
# grid's own docstring insists on for its (lspan, peakc, peakpos) triples).
set -g T2MONO_GRID (__tmux_lives_theme_mono_grid)
set -g T2MONO_GRID_NAMES
set -g T2MONO_GRID_RECIPES
for e in $T2MONO_GRID
    set -l f (string split '|' -- $e)
    set -a T2MONO_GRID_NAMES $f[1]
    set -a T2MONO_GRID_RECIPES "$f[2]|$f[3]|$f[4]|$f[5]|$f[6]"
end
t "T2 live: composed names are exactly the grid's, in the grid's own order" yes (test (string join \x1e -- $T2MONO_toks_mono) = (string join \x1e -- $T2MONO_GRID_NAMES); and echo yes; or echo no)
t "T2 live: composed recipes match the grid's own fields, index for index" yes (test (string join \x1e -- $T2MONO_recipes_mono) = (string join \x1e -- $T2MONO_GRID_RECIPES); and echo yes; or echo no)
# Lockstep proof: a scheme's name must still line up with its OWN colours.
# Re-derive the expected palette/fgs INDEPENDENTLY from the grid's own
# recipe fields (not by trusting __tcz_thp_reload's internal bookkeeping),
# so a desync between toks/recipes and pals/fgs/tabsfgs cannot hide behind
# both sides reading from the same (possibly wrong) internal state.
set -g T2MONO_EXPECT_PALS
set -g T2MONO_EXPECT_FGS
set -g T2MONO_EXPECT_TABSFGS
for e in $T2MONO_GRID
    set -l f (string split '|' -- $e)
    set -l p (__tmux_lives_theme_render '#5f772b' $f[2] $f[3] $f[4] $f[5] $f[6])
    set -a T2MONO_EXPECT_PALS (string join ' ' $p)
    set -a T2MONO_EXPECT_FGS (__tmux_lives_contrast_fg $p[6])
    set -a T2MONO_EXPECT_TABSFGS (__tmux_lives_contrast_fg $p[3])
end
t "T2 live: pals match an independently-rendered palette, index for index" yes (test (string join \x1e -- $T2MONO_pals_mono) = (string join \x1e -- $T2MONO_EXPECT_PALS); and echo yes; or echo no)
t "T2 live: fgs match an independently-computed contrast fg, index for index" yes (test (string join \x1e -- $T2MONO_fgs_mono) = (string join \x1e -- $T2MONO_EXPECT_FGS); and echo yes; or echo no)
t "T2 live: tabsfgs match an independently-computed contrast fg, index for index" yes (test (string join \x1e -- $T2MONO_tabsfgs_mono) = (string join \x1e -- $T2MONO_EXPECT_TABSFGS); and echo yes; or echo no)
# order=colour on top of mono-only: prove the permutation still carries all
# five arrays together — the exact hazard __tcz_thp_order's own docstring
# warns a bare index-shift defect would produce (a name next to the WRONG
# scheme's colours), now against the grid instead of the catalog.
__t2mono_reload_into monocol 1 colour
t "T2 live: mono-only + order=colour still composes all 36 rows" 36 (count $T2MONO_toks_monocol)
set -g T2MONO_PERM (__tcz_thp_order '#5f772b' $T2MONO_pals_mono)
t "T2 live: mono-only + order=colour permutation is not the identity" no (test (string join ' ' -- $T2MONO_PERM) = (string join ' ' -- (seq 1 (count $T2MONO_PERM))); and echo yes; or echo no)
function __t2mono_apply_perm --description 'apply $T2MONO_PERM to a given list, printing the permuted result one per line.'
    set -l src $argv
    for i in $T2MONO_PERM
        printf '%s\n' $src[$i]
    end
end
t "T2 live: mono+colour toks permuted to match __tcz_thp_order" yes (test (string join \x1e -- (__t2mono_apply_perm $T2MONO_toks_mono)) = (string join \x1e -- $T2MONO_toks_monocol); and echo yes; or echo no)
t "T2 live: mono+colour pals permuted in lockstep with toks" yes (test (string join \x1e -- (__t2mono_apply_perm $T2MONO_pals_mono)) = (string join \x1e -- $T2MONO_pals_monocol); and echo yes; or echo no)
t "T2 live: mono+colour fgs permuted in lockstep with toks" yes (test (string join \x1e -- (__t2mono_apply_perm $T2MONO_fgs_mono)) = (string join \x1e -- $T2MONO_fgs_monocol); and echo yes; or echo no)
t "T2 live: mono+colour tabsfgs permuted in lockstep with toks" yes (test (string join \x1e -- (__t2mono_apply_perm $T2MONO_tabsfgs_mono)) = (string join \x1e -- $T2MONO_tabsfgs_monocol); and echo yes; or echo no)
t "T2 live: mono+colour recipes permuted in lockstep with toks" yes (test (string join \x1e -- (__t2mono_apply_perm $T2MONO_recipes_mono)) = (string join \x1e -- $T2MONO_recipes_monocol); and echo yes; or echo no)

# --- mono-only picker toggle (Task 2): the blob cache key distinguishes
# mono-only --------------------------------------------------------------
# __tcz_thp_reload's blob cache is keyed by "$seed|$expanded|$mono_only" —
# drive it through ONE persistent cachekeys/cacheblobs pair (never reset
# between calls, unlike __t2mono_reload_into above, which is deliberately
# fresh per call and so could never observe a stale hit) across four toggles
# at the SAME seed/expanded, proving a flip back to a previously-visited
# mono_only value re-serves the CORRECT cached blob, not the other mode's.
function __t2mono_cache_toggle --description 'call the REAL __tcz_thp_reload four times against one persistent cachekeys/cacheblobs pair (seed/expanded held fixed throughout), toggling mono_only 0,1,0,1. Prints "<n after each call, tab-separated>\t<are the two mono-only passes byte-identical>".'
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    set -l cachekeys
    set -l cacheblobs
    set -l seed '#5f772b'
    set -l expanded 1
    set -l order catalog
    set -l mono_only 0
    __tcz_thp_reload
    set -l n0 (count $toks)
    set mono_only 1
    __tcz_thp_reload
    set -l n1 (count $toks)
    set -l names1 (string join \x1e -- $toks)
    set mono_only 0
    __tcz_thp_reload
    set -l n2 (count $toks)
    set mono_only 1
    __tcz_thp_reload
    set -l n3 (count $toks)
    set -l names3 (string join \x1e -- $toks)
    set -l samematch no
    test "$names1" = "$names3"; and set samematch yes
    printf '%s\t%s\t%s\t%s\t%s\n' $n0 $n1 $n2 $n3 $samematch
end
set -g T2CACHE (string split \t -- (__t2mono_cache_toggle))
t "cache toggle: mono_only=0 gives the full 42-row catalog" 42 $T2CACHE[1]
t "cache toggle: mono_only=1 gives the 36-row grid, not a stale catalog blob" 36 $T2CACHE[2]
t "cache toggle: back to mono_only=0 gives 42 again, not a stale grid blob" 42 $T2CACHE[3]
t "cache toggle: mono_only=1 again gives 36 again, not stale from the catalog pass" 36 $T2CACHE[4]
t "cache toggle: the two mono-only passes produced the identical, correct list both times" yes $T2CACHE[5]

# --- Important 3 (final-fix-report, whole-branch review): o overflows the popup
# frame when pressed while editing -----------------------------------------
# `o` sits in the shared dispatch switch with no `editing` guard and used to
# unconditionally reset WIN to the IDLE budget (rows - STATIC_IDLE) regardless
# of mode. Press b (the seed editor, which correctly recomputes WIN against
# the wider STATIC_EDIT), then o, and every redraw after is oversized by
# STATIC_EDIT - STATIC_IDLE rows -- a real overflow, not a cosmetic one.
#
# Extracted VERBATIM from the live source, same technique as CASEB9/CASEB9WRAP
# above: case o ends where case b begins, so that is the extraction boundary.
set -g CASEO9 (awk '/^            case b$/{exit} /^            case o$/{f=1} f{print}' $catfile | string collect)
t "case-o body extraction is non-empty" 1 (test -n "$CASEO9"; and echo 1; or echo 0)
set -g CASEO9WRAP "switch \$tok
$CASEO9
end"
function __t9_caseo_overflow --description 'eval the REAL o-toggle body immediately followed by the REAL draw block, BOTH in EDITING mode, to prove pressing o while already editing cannot grow the frame past the popup that opened it. WIN starts at editings OWN correct value (rows - STATIC_EDIT -- exactly what entering edit mode via case b already leaves it at, per __t9_caseb_win above), so a correct o arm must leave it alone; the pre-fix arm unconditionally resets it to the IDLE value instead, growing the frame by STATIC_EDIT - STATIC_IDLE rows on the very next redraw. __tcz_thp_reload is stubbed to a no-op -- this pins the WIN corruption, not whether reload permutes correctly (T7 above already covers that live) -- so the catalog fixture is seeded by hand exactly like __t9_frame_rows own loop, giving the draw block real data to render regardless. Fixture matches the already-proven "26 rows, n=14" case elsewhere in this file. Prints the drawn line count.'
    __tcz_thp_cacheclear
    set -l BORDER (__tcz_theme border)
    set -l BRAND (__tcz_theme brand)
    set -l KEY (__tcz_theme key)
    set -l MUTED (__tcz_theme muted)
    set -l SELBG (__tcz_theme sel-bg)
    set -l RST (__tcz_theme reset)
    set -l IW 50
    set -l rows 26
    set -l editing 1
    set -l chan 1
    set -l STATIC_IDLE $STATIC9I
    set -l STATIC_EDIT $STATIC9E
    set -l WIN (math "$rows - $STATIC_EDIT")
    set -l host somehost
    set -l chiptitle ''
    set -l note 'a note'
    set -l seed '#5f772b'
    set -l seedfg '#f5f5f5'
    set -l legacy '#444444'
    set -l anch_lspan 0.55
    set -l anch_peakc 0.11
    set -l anch_peakpos 0.50
    set -l anch_arr deep
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    set -l focus list
    set -l sel2 0
    set -l n 14
    set -l sel 0
    set -l previewed 0
    set -l anch_theme mono
    set -l anchpal '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
    set -l flashfield ''
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    for i in (seq $n)
        set -a toks "scheme$i"
        set -a pals '#44502f #798c7e #98b3a0 #c9decf #98b3a0 #1caf80 #e0f5e6'
        set -a fgs '#f5f5f5'
        set -a tabsfgs '#f5f5f5'
        set -a recipes 'mono|0.55|0.11|0.50|deep'
    end
    set -l tok o
    set -l order catalog
    function __tcz_thp_reload; end
    eval $CASEO9WRAP
    functions -e __tcz_thp_reload
    eval $DRAWTEXT9
    count $lines
end
t "I3: pressing o while already editing does not grow the frame past the popup (26 rows)" 26 (__t9_caseo_overflow)

# --- Task 8: no group header -------------------------------------------------
set -g T8SRC (functions __tcz_theme_picker)
t "T8: picker source is non-empty" 1 (test (string length -- "$T8SRC") -gt 1000; and echo 1; or echo 0)
t "T8: no More Schemes header is emitted" 0 (printf '%s\n' $T8SRC | grep -c 'thp_grouphdr')
# The virtual-row offset that existed only for the header must go with it, or
# the cursor and the window disagree by one at the boundary.
t "T8: no ndefault virtual-row offset remains" 0 (printf '%s\n' $T8SRC | grep -cE 'set vsel \(math \$sel \+ 1\)')

# --- picker-render-cost Task 3: reload/reanchor/seedbatch/roll serve from the
# render cache, not a fresh render every build --------------------------------
# Four call sites in this file build a scheme's colours from a stored recipe
# and the current seed: __tcz_thp_reload (the list of 14/42/36 rows),
# __tcz_thp_reanchor (the frozen `current`-row snapshot), __tcz_thp_seedbatch
# (its own roll-history rebuild), and case z (the roll preview). Bounded
# per-function source checks pin the WIRING (each named call site now reads
# __tmux_lives_theme_render_cached, not the raw renderer); the end-to-end
# checks below prove the actual behaviour this buys.
set -l catfile $plugindir/functions/tmux-categorize.fish
set -l T3RELOAD (awk '/^    function __tcz_thp_reload/,/^    end$/' $catfile | string collect)
t "reload body extraction is non-empty (task 3)" 1 (test -n "$T3RELOAD"; and echo 1; or echo 0)
t "reload calls the cached renderer, not the raw one" yes (string match -q '*__tmux_lives_theme_render_cached $seed $f[2]*' -- "$T3RELOAD"; and echo yes; or echo no)
t "reload no longer calls the raw renderer directly" 0 (string match -qr 'theme_render \$seed \$f\[2\]' -- "$T3RELOAD"; and echo 1; or echo 0)

set -l T3REANCHOR (awk '/^    function __tcz_thp_reanchor/,/^    end$/' $catfile | string collect)
t "reanchor body extraction is non-empty (task 3)" 1 (test -n "$T3REANCHOR"; and echo 1; or echo 0)
t "reanchor calls the cached renderer" yes (string match -q '*__tmux_lives_theme_render_cached $seed $anch_theme*' -- "$T3REANCHOR"; and echo yes; or echo no)
t "reanchor no longer calls the raw renderer directly" 0 (string match -qr 'theme_render \$seed \$anch_theme' -- "$T3REANCHOR"; and echo 1; or echo 0)

set -l T3SEEDBATCH (awk '/^    function __tcz_thp_seedbatch/,/^    end$/' $catfile | string collect)
t "seedbatch body extraction is non-empty (task 3)" 1 (test -n "$T3SEEDBATCH"; and echo 1; or echo 0)
t "seedbatch roll-rebuild calls the cached renderer" yes (string match -q '*__tmux_lives_theme_render_cached $seed $rf[1]*' -- "$T3SEEDBATCH"; and echo yes; or echo no)
t "seedbatch no longer calls the raw renderer directly" 0 (string match -qr 'theme_render \$seed \$rf\[1\]' -- "$T3SEEDBATCH"; and echo 1; or echo 0)

set -l T3CASEZ (awk '/^            case tab$/{exit} /^            case z$/{f=1} f{print}' $catfile | string collect)
t "case-z body extraction is non-empty (task 3)" 1 (test -n "$T3CASEZ"; and echo 1; or echo 0)
t "case z roll-preview calls the cached renderer" yes (string match -q '*__tmux_lives_theme_render_cached $seed $r[1]*' -- "$T3CASEZ"; and echo yes; or echo no)
t "case z no longer calls the raw renderer directly" 0 (string match -qr 'theme_render \$seed \$r\[1\]' -- "$T3CASEZ"; and echo 1; or echo 0)

# --- end-to-end: a second reload build of the SAME seed serves from the disk
# cache, not the render primitive. Own PRIVATE cache dir (not the whole-file
# default $__tcg_rc_dir set at the top of this file, which by now holds
# entries this suite's many earlier reload/reanchor/seedbatch/case-z tests
# already warmed for common fixture seeds) -- a fresh dir removes any need to
# reason about what else in this ~9000-line file might have already touched
# it. ---------------------------------------------------------------------
set -l t3dir /tmp/tcg-rc-t3-$fish_pid
set -gx tmux_lives_render_cache_dir $t3dir
eval $RB7
set -g __t3_render_probe 0
functions -c __tmux_lives_theme_render __t3_render_bak
functions -e __tmux_lives_theme_render
function __tmux_lives_theme_render
    set -g __t3_render_probe (math $__t3_render_probe + 1)
    __t3_render_bak $argv
end
function __t3_reload_build --argument-names seed expanded --description 'call the real __tcz_thp_reload against a FRESH throwaway scope on every call, mirroring a fresh picker open: __tcz_thp_reload own in-process cachekeys/cacheblobs blob memo starts EMPTY every call, so only the disk-backed render cache can possibly avoid a re-render across two separate calls to this wrapper. Prints the composed toks, one per line.'
    set -l toks
    set -l pals
    set -l fgs
    set -l tabsfgs
    set -l recipes
    set -l cachekeys
    set -l cacheblobs
    set -l seed $seed
    set -l expanded $expanded
    set -l mono_only 0
    __tcz_thp_reload
    printf '%s\n' $toks
end
set -l t3seed '#78b34c'
set -l t3names1 (__t3_reload_build $t3seed 1)
t "reload (cold, 42 rows): composes all 42 catalog rows" 42 (count $t3names1)
t "reload (cold): renders each of the 42 distinct recipes exactly once" 42 $__t3_render_probe
set -g __t3_render_probe 0
set -l t3names2 (__t3_reload_build $t3seed 1)
t "reload (warm, same seed, fresh picker-open scope): renders nothing, served entirely from the disk cache" 0 $__t3_render_probe
t "reload (warm): composed names are still correct, the cache serves the same content, not just fewer renders" yes (test (string join \x1e -- $t3names1) = (string join \x1e -- $t3names2); and echo yes; or echo no)

# Cross-call-site sharing: __tcz_thp_reanchor renders a recipe reload ALREADY
# warmed above (mono deep = mono 0.55 0.11 0.50 deep, a real catalog row) --
# proving the cache is keyed by (engine, seed, recipe), not private to
# whichever call site populated it.
eval $T3REANCHOR
function __t3_reanchor_build --argument-names seed theme lspan peakc peakpos arr --description 'call the real __tcz_thp_reanchor against a throwaway scope with the given anchor recipe. Prints anchpal.'
    set -l seed $seed
    set -l anch_theme $theme
    set -l anch_lspan $lspan
    set -l anch_peakc $peakc
    set -l anch_peakpos $peakpos
    set -l anch_arr $arr
    set -l anchpal ''
    set -l anchfg '#f5f5f5'
    set -l anchtabsfg '#f5f5f5'
    __tcz_thp_reanchor
    echo $anchpal
end
set -l t3direct (string join ' ' (__t3_render_bak $t3seed mono 0.55 0.11 0.50 deep))
set -g __t3_render_probe 0
set -l t3anchor (__t3_reanchor_build $t3seed mono 0.55 0.11 0.50 deep)
t "reanchor (recipe already warmed by reload, above): renders nothing, shares reload disk cache entry" 0 $__t3_render_probe
t "reanchor anchor palette matches the independently-rendered recipe (correct, not just cheap)" "$t3direct" "$t3anchor"

functions -e __tmux_lives_theme_render; functions -c __t3_render_bak __tmux_lives_theme_render; functions -e __t3_render_bak
set -e __t3_render_probe
rm -rf $t3dir
set -gx tmux_lives_render_cache_dir $__tcg_rc_dir

# --- landing: identity, free name, create, exclusions ---
set -l il1 (__tcz_is_landing _landing-3; echo $status)
t "is_landing: reserved name" 0 "$il1"
set -l il2 (__tcz_is_landing tmux-lives; echo $status)
t "is_landing: project name" 1 "$il2"
set -l il3 (__tcz_is_landing landing-3; echo $status)
t "is_landing: look-alike without underscore" 1 "$il3"
set -l ln1 (__tcz_free_name _landing tmux-lives _landing-1 _landing-3)
t "free_name: smallest gap" _landing-2 "$ln1"
set -l ln2 (__tcz_free_name _landing)
t "free_name: empty server" _landing-1 "$ln2"
fresh_server
set -l made (__tcz_landing_new)
t "landing_new: prints the name" _landing-1 "$made"
set -l lcmd (command tmux -L $sock list-panes -t '=_landing-1:' -F '#{pane_start_command}')
t "landing_new: pane runs the landing verb" 1 (string match -q '*--no-config*landing*' -- "$lcmd"; and echo 1; or echo 0)
set -l ov (__tcz_overview | string split -f1 \t)
t "overview hides landing" 0 (contains -- _landing-1 $ov; and echo 1; or echo 0)
# pick_general: leave only landing sessions, one of them an idle bare shell
command tmux -L $sock new-session -d -s _landing-9
sleep 0.3
command tmux -L $sock kill-session -t =0
set -l pg (__tcz_pick_general)
t "pick_general never picks landing" "" "$pg"
set -g tmux_lives_hostname rocket
set -l lt (__tcz_session_title _landing-1)
t "landing tab title" "[r] landing" "$lt"
set -e tmux_lives_hostname
cleanup

# --- landing: pane-died close path (real client) ---
set -l lcat $plugindir/functions/tmux-categorize.fish
fresh_server
# The option and the hooks go first: a victim that dies before the hook exists stays a dead pane.
command tmux -L $sock set -g remain-on-exit on
command tmux -L $sock set-hook -g pane-died "run-shell \"fish --no-config $lcat pane-died '#{pane_id}' '#{session_name}'\""
set -l seen /tmp/tcz-seen-$fish_pid; rm -f $seen
command tmux -L $sock set-hook -g client-session-changed "run-shell 'echo #{session_name} >> $seen'"
command tmux -L $sock new-session -d -s victim -x 80 -y 24 'sleep 2'
# SHELL=/bin/sh: `script -c` runs the command through $SHELL, and when that is
# zsh (this sandbox's Bash-tool shell, not the user's login shell) its unquoted
# equals-expansion reads "=victim" as a command-path lookup and aborts before
# tmux ever runs ("victim not found") -- measured, not a tmux quirk. /bin/sh
# has no such expansion.
env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =victim" /dev/null >/dev/null 2>&1 &
set -l pdn 0
while test $pdn -lt 40; and command tmux -L $sock has-session -t =victim 2>/dev/null
    # tmux 3.3a now and then misses a child's exit until another child of its own ends. A real server's status job is one.
    command tmux -L $sock run-shell true
    sleep 0.2
    set pdn (math $pdn + 1)
end
set -l pdnow (command tmux -L $sock list-clients -F '#{session_name}')
t "close: client lands on a landing session" 1 (string match -q '_landing-*' -- "$pdnow"; and echo 1; or echo 0)
t "close: dead session is gone" 1 (command tmux -L $sock has-session -t =victim 2>/dev/null; and echo 0; or echo 1)
set -l pdvisited (cat $seen 2>/dev/null | string match -v victim | string match -v '_landing-*')
t "close: client never visited another session" "" "$pdvisited"
kill $last_pid 2>/dev/null; rm -f $seen
cleanup

# --- landing: the server's landing-on wiring is the pane-died hook that runs the categorizer ---
# show-hooks lists the bare hook name even when unset, and a hook of the user's own is not the landing one.
fresh_server
set -l lrbare (command tmux -L $sock show-hooks -gw | string match -r '^pane-died.*')
t "landing ready: a fresh server lists the bare hook name, and is not ready" "pane-died 1" "$lrbare $(__tcz_landing_ready; echo $status)"
command tmux -L $sock set-hook -g pane-died "run-shell 'echo mine'"
set -l lrown (command tmux -L $sock show-hooks -gw | string match -r '^pane-died\[.*' | count)
t "landing ready: a pane-died hook of the user's own is not the landing one" "1 1" "$lrown $(__tcz_landing_ready; echo $status)"
command tmux -L $sock set-hook -gu pane-died
command tmux -L $sock set-hook -g pane-died "run-shell \"fish --no-config $lcat pane-died '#{pane_id}' '#{session_name}'\""
t "landing ready: the hook that runs the categorizer's pane-died verb is" 0 (__tcz_landing_ready; echo $status)
cleanup

# --- landing: a non-last pane dies -> only that pane goes ---
fresh_server
command tmux -L $sock set -g remain-on-exit on
command tmux -L $sock split-window -t '=0:' 'sleep 1'
set -l pddead (command tmux -L $sock list-panes -t '=0:' -F '#{pane_id} #{pane_start_command}' | string match '*sleep*' | string split -f1 ' ')
sleep 1.5
fish --no-config $lcat pane-died $pddead 0
set -l pdnls (command tmux -L $sock has-session -t =0 2>/dev/null; echo $status)
t "non-last pane: session survives" 0 "$pdnls"
set -l pdnlp (command tmux -L $sock list-panes -t '=0:' | count)
t "non-last pane: dead pane removed" 1 "$pdnlp"
cleanup

# --- landing: a dead landing pane is respawned ---
fresh_server
set -l pdlnm (__tcz_landing_new)
set -l pdlp (command tmux -L $sock list-panes -t "=$pdlnm:" -F '#{pane_id}')
command tmux -L $sock set -g remain-on-exit on
command tmux -L $sock respawn-pane -k -t $pdlp 'true'
sleep 0.5
fish --no-config $lcat pane-died $pdlp $pdlnm
set -l pdlcmd2 (command tmux -L $sock list-panes -t "=$pdlnm:" -F '#{pane_dead} #{pane_start_command}')
t "landing pane respawned alive" 1 (string match -q '0 *landing*' -- "$pdlcmd2"; and echo 1; or echo 0)
cleanup

# --- landing: evict a window/split opened inside a landing session ---
fresh_server
set -l evlnm (__tcz_landing_new)
command tmux -L $sock split-window -t "=$evlnm:"
set -l evpane (command tmux -L $sock list-panes -t "=$evlnm:" -F '#{pane_id}' | tail -1)
fish --no-config $lcat landing-evict $evpane $evlnm
set -l evcount (command tmux -L $sock list-panes -t "=$evlnm:" | count)
t "evict: split pane removed" 1 "$evcount"
cleanup

# --- isolation: the test server must never see the live installed fragment ---
# fresh_server's own new-session must never load ~/.tmux.conf -- that file
# sources the LIVE installed tmux-lives fragment, whose client-session-changed
# hook runs the real commandeer on this server and races whatever the test
# under it is doing (found by Task 2's reviewer: a decoy session renamed live).
# `show-hooks -g` lists every hook NAME tmux knows about regardless of whether
# anything is attached (a bare "client-session-changed" line is normal and
# proves nothing) -- an attached hook prints as "client-session-changed[0]
# <command>", so that suffix is what actually distinguishes "set" from "known".
fresh_server
set -l isohooks (command tmux -L $sock show-hooks -g)
t "isolation: fresh_server carries no live client-session-changed hook" 0 \
    (string match -qr 'client-session-changed\[' -- "$isohooks"; and echo 1; or echo 0)
cleanup

# --- landing: commandeer lands a ShellFish springboard on landing (real client) ---
# Unlike Task 2's close-path client (attached to a session running `sleep`),
# this springboard's pane is a bare, idle SHELL -- __tcz_commandeer's own guard
# requires that. `script`'s own stdin is closed in this sandbox: on EOF it
# forwards that into the client pty, the shell in the TARGET pane reads it as
# Ctrl-D and exits, destroying the (single-pane) session -- the client
# detaching is a side effect, not the cause. A `sleep`/`tail -f` pane never
# reads its tty, so it's immune (Task 2's `sleep`-running session was never at
# risk). Fix: keep `script`'s stdin from ever hitting EOF via a long-lived,
# silent pipe.
fresh_server
command tmux -L $sock new-session -d -s shellfish-1
sleep 0.3
sleep 20 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =shellfish-1" /dev/null >/dev/null 2>&1 &
set -l cpids (jobs -p)
set -l cl ''
for i in (seq 25)
    set cl (command tmux -L $sock list-clients -F '#{client_name}')[1]
    test -n "$cl"; and break
    sleep 0.2
end
__tcz_commandeer "$cl" shellfish-1 on
sleep 0.3
set -l csess (command tmux -L $sock list-clients -F '#{session_name}')
t "commandeer(on): client moved to a landing session" 1 (string match -q '_landing-*' -- "$csess"; and echo 1; or echo 0)
set -l sess (command tmux -L $sock list-sessions -F '#{session_name}')
t "commandeer(on): springboard disposed" 0 (contains -- shellfish-1 $sess; and echo 1; or echo 0)
t "commandeer(on): no gen session created" 0 (string match -q 'gen-*' -- $sess; and echo 1; or echo 0)
for p in $cpids; kill $p 2>/dev/null; end
cleanup

# --- landing: a failed switch leaves nothing behind (non-regression pre-fix; guards the cleanup) ---
fresh_server
command tmux -L $sock new-session -d -s shellfish-2
sleep 0.3
__tcz_commandeer no-such-client shellfish-2 on
set -l sess2 (command tmux -L $sock list-sessions -F '#{session_name}')
t "commandeer(on), bad client: springboard kept" 1 (contains -- shellfish-2 $sess2; and echo 1; or echo 0)
t "commandeer(on), bad client: no orphan landing" 0 (string match -q '_landing-*' -- $sess2; and echo 1; or echo 0)
cleanup

# --- landing: sweep kills only clientless landing sessions ---
# The sweep spares a session younger than 10 s (the gap between landing-new and
# the shell's attach), so these fixtures are aged past it with the clock seam.
fresh_server
__tcz_landing_new >/dev/null
set -gx tmux_auto_now (math (date +%s) + 60)
__tcz_tmux_flush; __tcz_tmux_load
__tcz_landing_sweep
set -e tmux_auto_now
set -l sw1 (command tmux -L $sock has-session -t =_landing-1 2>/dev/null; and echo 0; or echo 1)
t "sweep: clientless landing killed" 1 "$sw1"
set -l sw2 (command tmux -L $sock has-session -t =0 2>/dev/null; echo $status)
t "sweep: other sessions untouched" 0 "$sw2"
cleanup

# --- landing: sweep never kills a landing session with an attached client ---
# The landing pane runs the placeholder `__tcz_landing` (a `sleep 3600` loop):
# it never reads its own tty, so -- unlike the commandeer test above -- a
# plain `script`-wrapped client survives here with no stdin-pipe workaround.
# Piped anyway, for the same belt-and-suspenders reliability.
fresh_server
set -l swcname (__tcz_landing_new)
sleep 20 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$swcname" /dev/null >/dev/null 2>&1 &
set -l swcpids (jobs -p)
set -l swccl ''
for i in (seq 25)
    set swccl (command tmux -L $sock list-clients -F '#{client_name}')[1]
    test -n "$swccl"; and break
    sleep 0.2
end
# A second, clientless landing session in the same fixture -- must still die.
__tcz_landing_new >/dev/null
set -gx tmux_auto_now (math (date +%s) + 60)
__tcz_tmux_flush; __tcz_tmux_load
__tcz_landing_sweep
set -e tmux_auto_now
set -l swcalive (command tmux -L $sock has-session -t "=$swcname" 2>/dev/null; echo $status)
t "sweep: landing session with an attached client survives" 0 "$swcalive"
set -l swcdead (command tmux -L $sock has-session -t =_landing-2 2>/dev/null; and echo 0; or echo 1)
t "sweep: clientless sibling in the same pass is still killed" 1 "$swcdead"
for p in $swcpids; kill $p 2>/dev/null; end
cleanup

# --- landing: the tick verb actually calls the sweep (real dispatch, not a direct call) ---
fresh_server
set -l tsname (__tcz_landing_new)
env tmux_auto_now=(math (date +%s) + 60) fish --no-config $lcat tick >/dev/null 2>&1
set -l tsdead (command tmux -L $sock has-session -t "=$tsname" 2>/dev/null; and echo 0; or echo 1)
t "tick dispatch sweeps a clientless landing session" 1 "$tsdead"
cleanup

# --- landing: the sweep's grace period (age rule: spare when younger than 10 s) ---
# A landing session created by `landing-new` sits clientless until the shell
# attaches to it; a tick landing in that gap must not kill it. Backdated with
# the clock seam: `now` is pinned relative to the session's real created time.
fresh_server
__tcz_landing_new >/dev/null
set -l lcre (command tmux -L $sock list-sessions -F '#{session_name} #{session_created}' | string replace -rf '^_landing-1 (\d+)$' '$1')
t "sweep grace: the fixture read the session's created time" 1 (string match -qr '^\d+$' -- "$lcre"; and echo 1; or echo 0)
set -gx tmux_auto_now (math $lcre + 9)
__tcz_tmux_flush; __tcz_tmux_load
__tcz_landing_sweep
set -l g9 (command tmux -L $sock has-session -t =_landing-1 2>/dev/null; and echo alive; or echo dead)
t "sweep grace: clientless landing session 9 s old survives" alive "$g9"
set -gx tmux_auto_now (math $lcre + 10)
__tcz_tmux_flush; __tcz_tmux_load
__tcz_landing_sweep
set -l g10 (command tmux -L $sock has-session -t =_landing-1 2>/dev/null; and echo alive; or echo dead)
t "sweep grace: the same session at 10 s is swept" dead "$g10"
set -e tmux_auto_now
cleanup

# --- landing: claude project discovery ---
# Pure filesystem tests -- no tmux server needed. tmux_lives_claude_projects_dir
# and tmux_lives_project_cache are the suite-wide seams set at the top of this
# file; this section is the only one that sets or clears their CONTENTS.
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; mkdir -p $pj/-a $pj/-b $pj/-gone /tmp/tcz-proj-a-$fish_pid /tmp/tcz-proj-b-$fish_pid
rm -f $tmux_lives_project_cache
# One clock read for the date and the mtime, as __tcg_conv does.
set -l pjat @(date -u -d '2 hours ago' +%s)
begin; printf '{"type":"summary"}\n'; __tcg_conv_lines /tmp/tcz-proj-a-$fish_pid $pjat -; end > $pj/-a/s1.jsonl
touch -d $pjat $pj/-a/s1.jsonl
__tcg_conv $pj/-b/s1.jsonl /tmp/tcz-proj-b-$fish_pid '1 hour ago' -
__tcg_conv $pj/-gone/s1.jsonl /tmp/tcz-proj-gone-$fish_pid now -
set -l rows (__tcz_claude_projects)
t "projects: gone folder dropped" 2 (count $rows)
t "projects: newest first" "/tmp/tcz-proj-b-$fish_pid" (string split -f1 \t -- $rows[1])
t "projects: cwd read past a non-cwd first line" "/tmp/tcz-proj-a-$fish_pid" (string split -f1 \t -- $rows[2])
set -l pjrows (cat $tmux_lives_project_cache | string match -v -- '#*')
set -l pjhead (head -n 1 $tmux_lives_project_cache)
t "projects: cache written, one row per directory under its v3 header" "3 # tmux-lives projects v3" "$(count $pjrows) $pjhead"
# s2 is written now, an hour newer than s1, so -b's newest mtime changes
__tcg_conv $pj/-b/s2.jsonl /tmp/tcz-proj-a-$fish_pid now -
set -l rows2 (__tcz_claude_projects)
t "projects: newer transcript re-read" "/tmp/tcz-proj-a-$fish_pid" (string split -f1 \t -- $rows2[1])
t "projects: deduped by folder" 1 (count $rows2)
# fix round 1, finding 2: a WARM call (nothing changed since rows2) must not
# rewrite the cache -- backdate it first so a rewrite would move its mtime.
touch -d '1 minute ago' $tmux_lives_project_cache
set -l cache_mtime_before (path mtime -- $tmux_lives_project_cache)
__tcz_claude_projects >/dev/null
set -l cache_mtime_after (path mtime -- $tmux_lives_project_cache)
t "projects: warm call does not rewrite an unchanged cache" "$cache_mtime_before" "$cache_mtime_after"
# ... but a vanished source directory (the set of directories changed) DOES.
rm -rf $pj/-a
__tcz_claude_projects >/dev/null
set -l cache_rows_after_removal (cat $tmux_lives_project_cache | string match -v -- '#*')
set -l gone_dir_rows (string match -r -- "^$pj/-a\t" $cache_rows_after_removal)
t "projects: a removed directory rewrites the cache" 2 (count $cache_rows_after_removal)
t "projects: the removed directory's row is gone from the cache" 0 (count $gone_dir_rows)
set -l a1 (__tcz_age 300); t "age: minutes" 5m "$a1"
set -l a2 (__tcz_age 10800); t "age: hours" 3h "$a2"
set -l a3 (__tcz_age 172800); t "age: days" 2d "$a3"
set -l a4 (__tcz_age 20); t "age: just now" now "$a4"
set -l a5 (__tcz_age 2419200); t "age: weeks" 4w "$a5"
rm -rf $pj /tmp/tcz-proj-a-$fish_pid /tmp/tcz-proj-b-$fish_pid $tmux_lives_project_cache

# --- chooser v2: discovery reads interactive conversations only and maps folders to projects ---
# Fixture directories: -mixed (an old interactive conversation in a, a newer headless run in b),
# -headless (headless and GUI runs only), -wt (a worktree of repo), -sub (a folder inside repo),
# -gen (a transcript whose cwd is /tmp), -tmp and the two -var-folders ones (named after a generic
# folder: never read, whatever they hold).
set -l pj $tmux_lives_claude_projects_dir
set -l dv /tmp/tcz-dv-$fish_pid
rm -rf $pj $dv; rm -f $tmux_lives_project_cache
mkdir -p $pj/-mixed $pj/-headless $pj/-wt $pj/-sub $pj/-gen $pj/-tmp $pj/-var-folders-xx-T $pj/-private-var-folders-xx-T
mkdir -p $dv/a $dv/b $dv/c $dv/e $dv/repo/.git/worktrees/w1 $dv/repo/src/deep $dv/w1
printf 'gitdir: %s/repo/.git/worktrees/w1\n' $dv > $dv/w1/.git
# One clock read for old.jsonl's date and mtime: the age assertion below compares the two.
set -l dvat @(date -u -d '3 hours ago' +%s)
begin; printf '{"type":"summary"}\n'; __tcg_conv_lines $dv/a $dvat cli; end > $pj/-mixed/old.jsonl
touch -d $dvat $pj/-mixed/old.jsonl
__tcg_conv $pj/-mixed/new.jsonl $dv/b '1 hour ago' sdk-cli
__tcg_conv $pj/-headless/1.jsonl $dv/c now sdk-py
__tcg_conv $pj/-headless/2.jsonl $dv/c now claude-desktop
__tcg_conv $pj/-headless/3.jsonl $dv/c now claude-vscode
__tcg_conv $pj/-wt/s.jsonl $dv/w1 '2 hours ago' cli
__tcg_conv $pj/-sub/s.jsonl $dv/repo/src/deep '4 hours ago' -
__tcg_conv $pj/-gen/s.jsonl /tmp now cli
__tcg_conv $pj/-tmp/s.jsonl $dv/e now cli
__tcg_conv $pj/-var-folders-xx-T/s.jsonl $dv/e now cli
__tcg_conv $pj/-private-var-folders-xx-T/s.jsonl $dv/e now cli
set -g __tcg_dvawk /tmp/tcz-dv-awk-$fish_pid
rm -f $__tcg_dvawk
function awk --description 'test recorder: count discovery awk runs'
    echo run >> $__tcg_dvawk
    command awk $argv
end
set -l dvrows (__tcz_claude_projects)
set -l dvcold (count (cat $__tcg_dvawk 2>/dev/null))
rm -f $__tcg_dvawk
set -l dvrows2 (__tcz_claude_projects)
set -l dvwarm (count (cat $__tcg_dvawk 2>/dev/null))
functions -e awk
rm -f $__tcg_dvawk; set -e __tcg_dvawk
set -l dvfolders (string split -f1 \t -- $dvrows)
t "discovery: interactive conversations only, each folder mapped to its project, newest first" "$dv/repo $dv/a" "$dvfolders"
set -l dvam (string match -- "$dv/a"\t'*' $dvrows | string split -f2 \t)
set -l dvrm (string match -- "$dv/repo"\t'*' $dvrows | string split -f2 \t)
set -l dvam_want (path mtime -- $pj/-mixed/old.jsonl)
set -l dvrm_want (path mtime -- $pj/-wt/s.jsonl)
t "discovery: a project's age is its newest interactive conversation (not a newer headless run; dedupe keeps the newest)" "$dvam_want $dvrm_want" "$dvam $dvrm"
t "discovery: one awk per directory read cold, none warm; the /tmp and var-folders directories are never read" "5 0" "$dvcold $dvwarm"
t "discovery (non-regression): a warm call returns the same rows" "$dvrows" "$dvrows2"
set -l dvtmprow (string match -- "$pj/-tmp"\t'*' < $tmux_lives_project_cache)
set -l dvhead (head -n 1 $tmux_lives_project_cache)
t "discovery: the cache opens with its v3 header and has no row for the skipped directory" "# tmux-lives projects v3|" "$dvhead|$dvtmprow"

# A cache under another header is discarded whole, even rows whose key still matches: a real v2
# cache, every row 4 fields with the key right, so only the header can turn it away.
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-old1 $pj/-old2 $pj/-old3 $dv/r1 $dv/r2 $dv/r3 $dv/wrong
__tcg_conv $pj/-old1/s.jsonl $dv/r1 '1 hour ago' -
__tcg_conv $pj/-old2/s.jsonl $dv/r2 '2 hours ago' -
__tcg_conv $pj/-old3/s.jsonl $dv/r3 '3 hours ago' -
set -l dvm1 (path mtime -- $pj/-old1/s.jsonl)
set -l dvm2 (path mtime -- $pj/-old2/s.jsonl)
set -l dvm3 (path mtime -- $pj/-old3/s.jsonl)
printf '# tmux-lives projects v2\n' > $tmux_lives_project_cache
printf '%s\t%s\t%s\t%s\n' $pj/-old1 $dvm1 $dvm1 $dv/wrong >> $tmux_lives_project_cache
printf '%s\t%s\t%s\t%s\n' $pj/-old2 $dvm2 $dvm2 $dv/wrong >> $tmux_lives_project_cache
printf '%s\t%s\t%s\t%s\n' $pj/-old3 $dvm3 $dvm3 $dv/wrong >> $tmux_lives_project_cache
set -l dvold (__tcz_claude_projects | string split -f1 \t)
set -l dvhead2 (head -n 1 $tmux_lives_project_cache)
t "discovery: a v2 cache is discarded whole, even rows whose key matches" "$dv/r1 $dv/r2 $dv/r3|# tmux-lives projects v3" "$dvold|$dvhead2"

# A group root is no project; directories named after a group root or $HOME are never read.
rm -rf $pj; rm -f $tmux_lives_project_cache
set -l dvgr
begin
    set -lx HOME $dv/home
    mkdir -p $HOME/projects/p1 $HOME/Work/w1
    set -l dvslug_root (string replace -ra '[^A-Za-z0-9]' '-' -- $HOME/projects)
    set -l dvslug_home (string replace -ra '[^A-Za-z0-9]' '-' -- $HOME)
    mkdir -p $pj/-groot $pj/$dvslug_root $pj/$dvslug_home $pj/-work
    __tcg_conv $pj/-groot/s.jsonl $HOME/projects now -
    __tcg_conv $pj/$dvslug_root/s.jsonl $HOME/projects/p1 now -
    __tcg_conv $pj/$dvslug_home/s.jsonl $HOME/projects/p1 now -
    __tcg_conv $pj/-work/s.jsonl $HOME/Work/w1 now -
    set dvgr (__tcz_claude_projects | string split -f1 \t)
end
t "discovery: a group root is no project; directories named after it or \$HOME are never read" "$dv/home/Work/w1" "$dvgr"

# An unreadable transcript is skipped; the others in its directory still count.
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-locked $dv/d
__tcg_conv $pj/-locked/b.jsonl $dv/d '5 hours ago' cli
__tcg_conv $pj/-locked/a.jsonl $dv/e now cli
chmod 000 $pj/-locked/a.jsonl
if test -r $pj/-locked/a.jsonl
    echo "SKIP: discovery's unreadable transcript needs a non-root run"
else
    set -l dvlk (__tcz_claude_projects 2>&1 | string split -f1 \t)
    t "discovery: an unreadable newest transcript is skipped, silently, and an older one still counts" "$dv/d" "$dvlk"
end
chmod 600 $pj/-locked/a.jsonl

# A dangling transcript symlink is skipped without shifting the others: `path mtime` prints nothing for it.
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-dangle $dv/g
ln -s $dv/nowhere.jsonl $pj/-dangle/a-dangling.jsonl
__tcg_conv $pj/-dangle/b.jsonl $dv/g '5 hours ago' cli
__tcg_conv $pj/-dangle/c.jsonl $dv/c '1 hour ago' sdk-cli
__tcg_conv $pj/-dangle/d.jsonl $dv/g '6 hours ago' cli
set -l dgrows (__tcz_claude_projects 2>$dv/dg.err)
set -l dgerr (cat $dv/dg.err | count)
set -l dgrow (string split \t -- $dgrows[1])
set -l dgwant (path mtime -- $pj/-dangle/b.jsonl)
t "discovery: a dangling transcript symlink shifts nothing: the project's age is its newest interactive conversation, with no stderr" "$dv/g $dgwant 0" "$dgrow[1] $dgrow[2] $dgerr"

# --- chooser v4: a project needs a typed prompt, and is dated by its last turn ---
rm -rf $pj; rm -f $tmux_lives_project_cache
set -l tpts (date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%S.000Z)
set -l tpnames str img meta cmd intr tool note reply late
function __tcg_tp --argument-names name --description 'fixture <name>: a transcript whose first line carries the cwd and whose other lines are the arguments after <name>'
    mkdir -p $tmux_lives_claude_projects_dir/-$name $__tcg_tp_root/$name
    begin
        printf '{"type":"system","entrypoint":"cli","cwd":"%s/%s"}\n' $__tcg_tp_root $name
        printf '%s\n' $argv[2..]
    end > $tmux_lives_claude_projects_dir/-$name/s.jsonl
end
set -g __tcg_tp_root $dv/tp
__tcg_tp str '{"type":"user","message":{"role":"user","content":"fix the bug"},"timestamp":"'$tpts'"}'
__tcg_tp img '{"type":"user","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","data":"AAAA"}},{"type":"text","text":"what is this"}]},"timestamp":"'$tpts'"}'
__tcg_tp meta '{"type":"user","message":{"role":"user","content":"a skill body"},"isMeta":true,"timestamp":"'$tpts'"}'
__tcg_tp cmd '{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"},"timestamp":"'$tpts'"}'
__tcg_tp intr '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]},"timestamp":"'$tpts'"}'
__tcg_tp tool '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"plain words"},{"tool_use_id":"t2","type":"tool_result","content":[{"type":"text","text":"plain words"}]}]},"timestamp":"'$tpts'"}'
__tcg_tp note '{"type":"user","message":{"role":"user","content":"<task-notification>done</task-notification>"},"timestamp":"'$tpts'"}'
__tcg_tp reply '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"plain words"}]},"timestamp":"'$tpts'"}'
__tcg_tp late '{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"},"timestamp":"'$tpts'"}' \
    '{"type":"user","message":{"role":"user","content":"fix the bug"},"timestamp":"'$tpts'"}'
set -l tprows (__tcz_claude_projects)
set -l tpfolders (string split -f1 \t -- $tprows)
set -l tplisted
for n in $tpnames
    set -a tplisted (contains -- $dv/tp/$n $tpfolders; and echo 1; or echo 0)
end
set -l tpcached (string match -v -- '#*' < $tmux_lives_project_cache | count)
t "discovery v4: a typed prompt makes a project -- a string, or a list with text and an image; a meta line, a slash command, an interrupt, a tool result, a notification or a reply alone do not; a prompt after a slash command still does (str img meta cmd intr tool note reply late; all 9 directories read)" "1 1 0 0 0 0 0 0 1|9" "$tplisted|$tpcached"
functions -e __tcg_tp; set -e __tcg_tp_root

# The date is the last turn's timestamp, whatever the file's mtime; the mtime when no line has one.
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-date $pj/-nots $pj/-two $pj/-cap $pj/-twocwd $dv/date $dv/nots $dv/win $dv/lose $dv/cap $dv/cwd1 $dv/cwd2
set -l dtw3 (date -u -d '3 days ago' +%Y-%m-%dT%H:%M:%SZ)
set -l dtw1 (date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%SZ)
set -l dtw5 (date -u -d '5 days ago' +%Y-%m-%dT%H:%M:%SZ)
__tcg_conv $pj/-date/s.jsonl $dv/date $dtw3
# A later write with no turn: a newer mtime, and a newer timestamp on a line that is not a turn.
printf '{"type":"system","subtype":"local_command","timestamp":"%s"}\n' (date -u +%Y-%m-%dT%H:%M:%S.000Z) >> $pj/-date/s.jsonl
printf '{"type":"user","message":{"role":"user","content":"hello"},"entrypoint":"cli","cwd":"%s/nots"}\n' $dv > $pj/-nots/s.jsonl
touch -d '2 days ago' $pj/-nots/s.jsonl
__tcg_conv $pj/-two/a.jsonl $dv/win $dtw1
__tcg_conv $pj/-two/b.jsonl $dv/lose $dtw5
touch $pj/-two/b.jsonl                                     # the older conversation has the newer mtime
printf '{"type":"user","message":{"role":"user","content":"hello"},"timestamp":"%s","entrypoint":"cli","cwd":"%s/cap"}\n{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","input":{"timestamp":"2099-01-01T00:00:00.000Z"}}]},"timestamp":"%s"}\n' $dtw5 $dv $dtw5 > $pj/-cap/s.jsonl
touch -d '2 hours ago' $pj/-cap/s.jsonl
# A later turn in another folder: the conversation's folder is still its first cwd line's.
begin; __tcg_conv_lines $dv/cwd1 $dtw1; __tcg_conv_lines $dv/cwd2 $dtw1; end > $pj/-twocwd/s.jsonl
set -l dtrows (__tcz_claude_projects)
set -l dtgot
for d in date nots win lose cap cwd1 cwd2
    set -l r (string match -- "$dv/$d"\t'*' $dtrows | string split -f2 \t)
    set -a dtgot "$d:$r"
end
set -l dtwant "date:"(date -u -d $dtw3 +%s) "nots:"(path mtime -- $pj/-nots/s.jsonl) "win:"(date -u -d $dtw1 +%s) "lose:" "cap:"(path mtime -- $pj/-cap/s.jsonl) "cwd1:"(date -u -d $dtw1 +%s) "cwd2:"
t "discovery v4: dated by the last turn, not the mtime (date); by the mtime with no timestamp (nots); a directory's newest-dated conversation wins over a newer-mtime one (win, lose); a date never post-dates its file (cap); the first cwd line names the folder, not a later one (cwd1, cwd2)" "$dtwant" "$dtgot"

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

# --- chooser v4: a directory still being written keeps its cached row until it is quiet ---
# The seam is erased for this block, so the settle time is the default 60 s.
# - old.jsonl is 30 s old: a directory with no cached row is read at once, quiet or not
# - new.jsonl, written now, is a newer conversation in another folder: the cached row stands, under its old key, unread
#   and the cache unchanged
# - both moved minutes back: the directory is quiet, so it is read and the new conversation's row appears
set -e tmux_lives_project_settle
set -l stdef (__tcz_project_settle)
set -g tmux_lives_project_settle 90; set -l st90 (__tcz_project_settle)
set -g tmux_lives_project_settle 0; set -l st0 (__tcz_project_settle)
set -g tmux_lives_project_settle 1m; set -l stbad (__tcz_project_settle)
set -e tmux_lives_project_settle
t "settle: the seam tmux_lives_project_settle, else 60 (unset 60, 90, 0, 1m is not a number: 60)" "60 90 0 60" "$stdef $st90 $st0 $stbad"
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-st $dv/st1 $dv/st2
__tcg_conv $pj/-st/old.jsonl $dv/st1 '30 seconds ago'
set -l stm1 (path mtime -- $pj/-st/old.jsonl)
set -g __tcg_stawk /tmp/tcz-st-awk-$fish_pid
rm -f $__tcg_stawk
function awk --description 'test recorder: count discovery awk runs'
    echo run >> $__tcg_stawk
    command awk $argv
end
set -l strow1 (__tcz_claude_projects | string replace \t ' ')
set -l stawk1 (count (cat $__tcg_stawk 2>/dev/null))
set -l stc1 (cat $tmux_lives_project_cache)
__tcg_conv $pj/-st/new.jsonl $dv/st2 now
rm -f $__tcg_stawk
set -l strow2 (__tcz_claude_projects | string replace \t ' ')
set -l stawk2 (count (cat $__tcg_stawk 2>/dev/null))
set -l stc2 (cat $tmux_lives_project_cache)
touch -d '3 minutes ago' $pj/-st/old.jsonl
touch -d '2 minutes ago' $pj/-st/new.jsonl
set -l stm3 (path mtime -- $pj/-st/new.jsonl)
rm -f $__tcg_stawk
set -l strow3 (__tcz_claude_projects | string replace \t ' ')
set -l stawk3 (count (cat $__tcg_stawk 2>/dev/null))
functions -e awk
rm -f $__tcg_stawk; set -e __tcg_stawk
set -gx tmux_lives_project_settle 0
t "discovery settle: read at once with no cached row (one awk); written within the settle time, the cached row stands under its old key, with no awk and the cache unchanged; quiet, read again (one awk) and the new conversation's row appears" "$dv/st1 $stm1 1|$dv/st1 $stm1 0 1|$dv/st2 $stm3 1" "$strow1 $stawk1|$strow2 $stawk2 $(test "$stc1" = "$stc2"; and echo 1; or echo 0)|$strow3 $stawk3"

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
# A hide in a second call keeps the first one's row. Then two junk lines (no tab; a date that is not a number) are not
# read. The file is put back as it was for the steps below.
set -l hprev (cat $hfile)
set -l hbrow (string match -- "$dv/hb"\t'*' $hrows)
__tcz_landing_hide $hbrow
set -l hboth (string match -v -- '#*' < $hfile | sort)
set -l hneither (__tcz_claude_projects)
set -l hbothwant (printf '%s\n' $harow $hbrow | sort)
t "hidden (non-regression): a hide in a second call keeps the first one's row -- the file holds both, discovery lists neither" "2 $hbothwant|" "$(count $hboth) $hboth|$hneither"
printf '%s\n' junk "$dv/hc"\tsoon >> $hfile
set -l hjunk (__tcz_hidden_read | sort)
t "hidden (non-regression): a line with no tab or a date that is not a number is not read; the good rows still are" "$hbothwant" "$hjunk"
printf '%s\n' $hprev > $hfile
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
# A hide that cannot be written says so: with the cache seam below a regular file there is no directory to write
# in, so it returns false and no hidden file appears at the usual seam either. Restored, the seam takes the row.
touch $dv/afile
set -l hcache $tmux_lives_project_cache
set -gx tmux_lives_project_cache $dv/afile/projects.tsv
__tcz_landing_hide "$dv/ha"\t1
set -l hbad $status
set -gx tmux_lives_project_cache $hcache
set -l hnone (test -e $hfile; and echo 1; or echo 0)
__tcz_landing_hide "$dv/ha"\t1
set -l hgood $status
set -l hwrote (string match -v -- '#*' < $hfile)
t "hidden: a hide that cannot be written returns false and writes no file; with the seam restored it returns true and writes its row" "1 0 0 1" "$hbad $hnone $hgood $(string match -q -- "$dv/ha"\t1 "$hwrote"; and echo 1; or echo 0)"
rm -f $hfile
rm -rf $pj $dv; rm -f $tmux_lives_project_cache

# --- landing: claude project discovery — running-pane cwds ---
# __tcz_claude_projects is not itself the running-pane filter (that combination
# is the landing app's job, Task 6) -- but __tcz_claude_cwds is a produced
# interface with no test in the brief; covered here as a real integration test
# using the existing shim tmux + fake claude binary and __tcz_pane_is_claude.
cleanup
mkdir -p /tmp/tcz-cwd-claude-$fish_pid /tmp/tcz-cwd-plain-$fish_pid
tmux new-session -d -s cwdc -c /tmp/tcz-cwd-claude-$fish_pid "$shimdir/claude --enable-auto-mode"
tmux new-session -d -s cwdp -c /tmp/tcz-cwd-plain-$fish_pid
sleep 0.5
# fix round 1, finding 1: capture BEFORE asserting -- calling an undefined
# function directly inside `t`'s argument list aborts the whole statement
# silently (no FAIL line); a separate capture line lets only that line abort,
# so the assertion below still runs and fails visibly against $cwds unset/empty.
set -l cwds (__tcz_claude_cwds)
set -l cwdid (command tmux -L $sock display-message -p -t =cwdc: '#{pane_id}')
t "claude_cwds: only the claude pane is reported, its id and its cwd" "$cwdid"\t"/tmp/tcz-cwd-claude-$fish_pid" "$cwds"
rm -rf /tmp/tcz-cwd-claude-$fish_pid /tmp/tcz-cwd-plain-$fish_pid
cleanup

# --- landing: device identity ---
set -g tmux_lives_fake_environ 'TERM=x' 'SSH_CONNECTION=10.0.30.120 49239 192.168.68.101 22'
set -l dv1 (__tcz_client_device 1)
t "device: ssh client address" 10.0.30.120 "$dv1"
set -g tmux_lives_fake_environ 'TERM=x'
set -l dv2 (__tcz_client_device 1)
t "device: local" local "$dv2"
set -g tmux_lives_fake_environ 'TERM=x' 'NOT_SSH_CONNECTION=10.9.9.9 1 2 3'
set -l dv3 (__tcz_client_device 1)
t "device: a look-alike variable is not SSH_CONNECTION" local "$dv3"
set -e tmux_lives_fake_environ

# --- landing: start a project ---
set -g LREC /tmp/tcz-lrec-$fish_pid; rm -f $LREC
function tmux; echo $argv >> $LREC; test "$argv[1]" = new-session; and echo '$9'; return 0; end
__tcz_landing_start /tmp/projx continue cl1
functions -e tmux
set -l rec (cat $LREC)
t "start: new session in the folder, id captured" 1 (string match -q '*new-session -d -c /tmp/projx -P -F #{session_id}*' -- $rec; and echo 1; or echo 0)
t "start: claude --continue sent as text, then Enter" 1 (string match -q '*send-keys -t $9 -l -- claude --continue ; send-keys -t $9 Enter*' -- $rec; and echo 1; or echo 0)
t "start: client switched by id" 1 (string match -q '*switch-client -c cl1 -t $9*' -- $rec; and echo 1; or echo 0)
rm -f $LREC
function tmux; echo $argv >> $LREC; test "$argv[1]" = new-session; and echo '$9'; return 0; end
__tcz_landing_start /tmp/projx resume cl1
functions -e tmux
set -l rec2 (cat $LREC)
t "start: r sends claude --resume" 1 (string match -q '*send-keys -t $9 -l -- claude --resume ; send-keys -t $9 Enter*' -- $rec2; and echo 1; or echo 0)
rm -f $LREC

# --- claude-session: the pane claude runs in for a folder, else a new session that continues it ---
# - a shell in the same folder, and claudes in its parent and its subfolder, all sort before the session looked for,
#   whose active pane is a shell too
# - the commands typed are fish functions of the sandbox config: each records its name, arguments and folder
set -g __tcg_csd (path resolve /tmp)/tcz-cs-$fish_pid
mkdir -p $__tcg_csd/{p,q}/sub $__tcg_csd/{r,s,u,v,w,x} $XDG_CONFIG_HOME/fish/functions
ln -s p $__tcg_csd/link
for fn in claude mycont dc
    echo "function $fn; string join '|' -- $fn \$argv \$PWD >> $__tcg_csd/rec; end" > $XDG_CONFIG_HOME/fish/functions/$fn.fish
end
function __tcg_cs --argument-names folder --description 'the claude-session verb'"'"'s answer and status for <folder>, one a line'
    fish --no-config $plugindir/functions/tmux-categorize.fish claude-session $folder
    echo $status
end
function __tcg_cs_rec --argument-names n --description 'poll (≤ 8 s) until <n> commands ran; print the last'
    for i in (seq 80); test (count (cat $__tcg_csd/rec 2>/dev/null)) -ge $n; and break; sleep 0.1; end
    tail -n 1 $__tcg_csd/rec 2>/dev/null
end
fresh_server
command tmux -L $sock new-session -d -s a-shell -c $__tcg_csd/p
command tmux -L $sock new-session -d -s b-sub -c $__tcg_csd/p/sub "$shimdir/claude --name b"
command tmux -L $sock new-session -d -s c-parent -c $__tcg_csd "$shimdir/claude --name c"
command tmux -L $sock new-session -d -s d-qsub -c $__tcg_csd/q/sub "$shimdir/claude --name d"
command tmux -L $sock new-session -d -s e-here -c $__tcg_csd/p
set -l csid (command tmux -L $sock split-window -d -P -F '#{pane_id}' -t =e-here: -c $__tcg_csd/p "$shimdir/claude --name e")
for i in (seq 50); test (count (__tcz_claude_cwds)) -eq 4; and break; sleep 0.1; end
command tmux -L $sock set -g default-shell (status fish-path)
set -l csn (command tmux -L $sock list-sessions | count)
set -l cs1 (__tcg_cs $__tcg_csd/p)
set -l cs2 (__tcg_cs $__tcg_csd/link)
set -l cs1n (command tmux -L $sock list-sessions | count)
t "claude-session: the pane claude runs in, in exactly that folder, through a symlink too; none is made" "$csid 0|$csid 0|$csn" "$cs1|$cs2|$cs1n"
# None runs claude there: a new session in the folder, with the command typed into its shell. The session's id is printed.
set -l csi 0
for c in 'q|-gu|claude|--continue' 'r|mycont "two words" $HOME|mycont|two words|'$HOME 's||claude|--continue'
    set csi (math $csi + 1)
    set -l f (string split -m 2 '|' -- $c)
    if test "$f[2]" = -gu
        command tmux -L $sock set -gu @tmux_lives_continue 2>/dev/null
    else
        command tmux -L $sock set -g @tmux_lives_continue "$f[2]"
    end
    set -l got (__tcg_cs $__tcg_csd/$f[1])
    set -l ran (__tcg_cs_rec $csi)
    set -l born (command tmux -L $sock display-message -p -t "$got[1]" '#{session_id} #{session_path}' 2>/dev/null)
    t "claude-session: with none in the folder ($f[1]), one is born there and runs the command set, or claude --continue" "0 $got[1] $__tcg_csd/$f[1] $f[3]|$__tcg_csd/$f[1] $(math $csn + $csi)" "$got[2] $born $ran $(command tmux -L $sock list-sessions | count)"
end
# Resume has a setting of its own.
command tmux -L $sock set -g @tmux_lives_continue mycont
__tcz_claude_start $__tcg_csd/u resume >/dev/null
set -l csr (__tcg_cs_rec 4)
command tmux -L $sock set -g @tmux_lives_resume 'mycont r'
__tcz_claude_start $__tcg_csd/u resume >/dev/null
set -a csr (__tcg_cs_rec 5)
set csi (math $csi + 2)
t "claude start: resume runs claude --resume whatever continue is, or the command set for it" "claude|--resume|$__tcg_csd/u mycont|r|$__tcg_csd/u" "$csr"
# tmux takes a ; at the end of an argument for its own. The setting comes from a file, as the fragment writes it.
set -l csshow
for c in 'w mycont;' 'x mycont a \\;'
    set -l f (string split -m 1 ' ' -- $c)
    printf "set -g @tmux_lives_continue '%s'\n" $f[2] > $__tcg_csd/conf
    command tmux -L $sock source-file $__tcg_csd/conf
    set -l got (__tcg_cs $__tcg_csd/$f[1])
    set csi (math $csi + 1)
    __tcg_cs_rec $csi >/dev/null
    # The last match: the terminal echoes what is typed before the shell is up, then the prompt shows it.
    set -l line (command tmux -L $sock capture-pane -p -t "$got[1]" | string match -rg '(mycont.*?) *$')
    set -a csshow "$line[-1]"
end
t "claude-session: a ; that ends the command is typed too" 'mycont;|mycont a \\;' (string join '|' -- $csshow)
# tmux would start it in another folder.
set -l cs3 (__tcg_cs $__tcg_csd/none; __tcg_cs '')
t "claude-session: a folder that does not exist, or none given, prints nothing, fails and makes no session" "1 1 $(math $csn + $csi)" "$cs3 $(command tmux -L $sock list-sessions | count)"
# No server: the new session starts one, whose config sets the option. The command is a key's name too, and is typed.
cleanup
for i in (seq 50); command tmux -L $sock list-sessions >/dev/null 2>&1; or break; end
printf '%s\n' "set -g default-shell $(status fish-path)" 'set -g @tmux_lives_continue dc' > $__tcg_csd/conf
function tmux; command tmux -f $__tcg_csd/conf $argv; end
__tcz_claude_session $__tcg_csd/v >/dev/null
functions -e tmux
set -l csv (__tcg_cs_rec 8)
t "claude-session: where no server ran, the command is the one its config sets; a key's name is typed, not pressed" "dc|$__tcg_csd/v" "$csv"
set -l cshist 0
for i in (seq 50); grep -qs mycont $XDG_DATA_HOME/fish/fish_history; and set cshist 1; and break; sleep 0.1; end
t "isolation: what the panes' fish runs is kept in this run's own history" 1 $cshist
# With nothing set, what setup says is what is typed.
command tmux -L $sock set -gu @tmux_lives_continue
for how in continue resume
    set -l csset (tmux-lives setup $how 2>/dev/null)
    set -l cscmd (__tcz_claude_cmd $how)
    t "$how: setup $how and the start agree on the command with none set" "$how: claude --$how|claude --$how" "$csset|$cscmd"
end
functions -e __tcg_cs __tcg_cs_rec
rm -rf $__tcg_csd $XDG_CONFIG_HOME/fish/functions/{claude,mycont,dc}.fish; set -e __tcg_csd
cleanup

# --- landing: the model (real server, real pty clients, fixture projects) ---
# Three clients: A on the landing session (device 10.9.9.1), B on `0` from the
# same device, C on the claude session lmc from another device. lmr runs claude
# in a subdirectory of a fixture repo, so its repo root counts as running too.
fresh_server
set -l lmi /tmp/tcz-lm-idle-$fish_pid
set -l lmb /tmp/tcz-lm-busy-$fish_pid
set -l lmr /tmp/tcz-lm-repo-$fish_pid
mkdir -p $lmi $lmb $lmr/.git $lmr/sub
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-idle $pj/-busy $pj/-repo
__tcg_conv $pj/-idle/s.jsonl $lmi '2 hours ago' -
__tcg_conv $pj/-busy/s.jsonl $lmb now -
__tcg_conv $pj/-repo/s.jsonl $lmr now -
command tmux -L $sock new-session -d -s _landing-1
command tmux -L $sock new-session -d -s lmc -c $lmb "$shimdir/claude --enable-auto-mode"
command tmux -L $sock new-session -d -s lmr -c $lmr/sub "$shimdir/claude --enable-auto-mode"
sleep 0.3
sleep 30 | env SSH_CONNECTION='10.9.9.1 1 2 3' SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =_landing-1" /dev/null >/dev/null 2>&1 &
sleep 30 | env SSH_CONNECTION='10.9.9.1 4 5 6' SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =0" /dev/null >/dev/null 2>&1 &
sleep 30 | env SSH_CONNECTION='10.9.9.2 7 8 9' SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =lmc" /dev/null >/dev/null 2>&1 &
set -l lmpids (jobs -p)
for i in (seq 30)
    test (command tmux -L $sock list-clients | count) -ge 3; and break
    sleep 0.2
end
set -l lm (__tcz_landing_model _landing-1 --open)
set -l lmf (__tcz_landing_model _landing-1)
t "model v4: folded, the one listable idle project is behind the inactive row (the two running ones are not counted)" "inactive"\t"inactive"\t"0"\t"other 1"\t"▸ inactive (1)" "$lmf[-1]"
set -l lm0 (string match -- '0'\t'*' $lm)
t "model: a live row with a client from my device -> mark 2" "0 general 2" (string split -f1,2,3 \t -- "$lm0" | string join ' ')
set -l lmcr (string match -- 'lmc'\t'*' $lm)
t "model: a live row with a client from another device -> mark 1" "lmc claude 1" (string split -f1,2,3 \t -- "$lmcr" | string join ' ')
set -l lmrr (string match -- 'lmr'\t'*' $lm)
t "model: a live row with no client -> mark 0" "lmr claude 0" (string split -f1,2,3 \t -- "$lmrr" | string join ' ')
t "model: rows listed, none of them a landing session" 1 (test (count $lm) -gt 0; and not string match -q -- '_landing-*' $lm; and echo 1; or echo 0)
set -l lmir (string match -- $lmi\t'*' $lm)
t "model: an idle project row (its category is its group)" "other 0 tcz-lm-idle-$fish_pid · 2h" (string split -f2,3,5 \t -- "$lmir" | string join ' ')
set -l lmimt (string split -f4 \t -- "$lmir")
t "model: a project row carries discovery's date (the fixture's date and mtime agree; the discovery blocks tell them apart)" (path mtime -- $pj/-idle/s.jsonl) "$lmimt"
# Each hidden-row check also proves discovery DID find the folder and the model
# is non-empty, so neither can pass on an empty model.
set -l lmdisc (__tcz_claude_projects | string split -f1 \t)
set -l lmbusy empty-model
test (count $lm) -gt 0; and set lmbusy (string match -q -- $lmb\t'*' $lm; and echo listed; or echo hidden)
set -l lmbdisc (contains -- $lmb $lmdisc; and echo discovered; or echo undiscovered)
t "model: a project whose folder runs claude is hidden" "discovered hidden" "$lmbdisc $lmbusy"
set -l lmrepo empty-model
test (count $lm) -gt 0; and set lmrepo (string match -q -- $lmr\t'*' $lm; and echo listed; or echo hidden)
set -l lmrdisc (contains -- $lmr $lmdisc; and echo discovered; or echo undiscovered)
t "model: a project whose repo runs claude in a subdirectory is hidden" "discovered hidden" "$lmrdisc $lmrepo"
set -l lmnew (string match -- 'new'\t'new'\t'*' $lm)
set -l lmrows (count $lm)
t "model: no new-shell row (n starts one), in a model that has rows" "0 1" "$(count $lmnew) $(test $lmrows -gt 0; and echo 1; or echo 0)"
for p in $lmpids; kill $p 2>/dev/null; end
rm -rf $pj $tmux_lives_project_cache $lmi $lmb $lmr
cleanup

# --- chooser v2: projects grouped by where they live; old ones behind one row ---
function __tcg_gm_shape --description 'model rows -> "<category>:<folder basename>" per project row, "older:<N>" for the older row, "inactive:<its counts>" for the inactive row; live rows left out'
    for r in $argv
        set -l f (string split \t -- $r)
        switch $f[2]
            case general claude
                continue
            case older
                echo "older:$f[4]"
            case inactive
                echo "inactive:$f[4]"
            case '*'
                echo "$f[2]:"(path basename -- $f[1])
        end
    end
end
fresh_server
set -g __tcg_gm_home_save $HOME
set -l gm /tmp/tcz-gm-$fish_pid
set -g HOME $gm/home
set -l gmnow (date +%s)
set -l gmrows (printf '%s\t%s' $gm/oa (math $gmnow - 60)) \
    (printf '%s\t%s' $HOME/Work/ka (math $gmnow - 120)) \
    (printf '%s\t%s' $HOME/workspace/wa (math $gmnow - 180)) \
    (printf '%s\t%s' $HOME/projects/pa (math $gmnow - 240)) \
    (printf '%s\t%s' $HOME/projects/pold (math "$gmnow - 30 * 86400")) \
    (printf '%s\t%s' $gm/ovis (math "$gmnow - 20 * 86400")) \
    (printf '%s\t%s' $gm/oold (math "$gmnow - 22 * 86400"))
set -l gmm (__tcz_landing_model x -- $gmrows)
set -l gmopen (__tcz_landing_model x --open -- $gmrows)
set -l gmall (__tcz_landing_model x --all -- $gmrows)
set -g tmux_lives_landing_older_after 100
set -l gmseam (__tcz_landing_model x --open -- $gmrows)
set -l gmseamf (__tcz_landing_model x -- $gmrows)
set -e tmux_lives_landing_older_after
set -g HOME $__tcg_gm_home_save
set -e __tcg_gm_home_save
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
functions -e __tcg_gm_shape

# A group root itself and look-alikes of one (projectsx, lowercase work) are no group's.
set -g __tcg_lp_home_save $HOME
set -g HOME /h
set -l lpdirs /h/projects/a /h/projects/a/b /h/workspace/w /h/Work/k /h/projects /h/Work /h/projectsx/y /h/work/k /h/x /tmp/y
set -l lprows
for d in $lpdirs
    set -a lprows (printf '%s\t%s' $d (date +%s))
end
set -l lpm (__tcz_landing_model x --open -- $lprows)
set -l lpmodel
for d in $lpdirs
    set -l lprow (string match -- $d\t'*' $lpm)
    set -a lpmodel (string split -f2 \t -- "$lprow")
end
set -g HOME $__tcg_lp_home_save
set -e __tcg_lp_home_save
t "model: a project's group is where it lives (below ~/projects, ~/workspace, ~/Work), else other -- a group root itself and look-alikes included" "projects projects workspace work other other other other other other" "$lpmodel"
cleanup

# --- chooser v4: general first, running folded in; then the live claude sessions, most recently attached first,
# in no box; then the inactive row, or opened, each group's idle projects and the older row, last ---
# - three clients attach to cp, co and cw, 1.2 s apart (last_attached has 1 s resolution); cx is never attached
# - most recently attached first reads cw co cp cx; by name it would read co cp cw cx, by group (v3) cp cw co cx
# - HOME is redirected around the model calls, so cp and cw sit below the fixture's group roots: a model that
#   still grouped live sessions would order them by group
# - the stale discovery row makes the older row exist, so its place (after the projects, last) is pinned
set -l m3home /tmp/tcz-m3h-$fish_pid
set -l m3home_save $HOME
mkdir -p $m3home/projects/cp $m3home/workspace/ww $m3home/projects/pi $m3home/workspace/wi
fresh_server
command tmux -L $sock new-session -d -s cp -c $m3home/projects/cp "$shimdir/claude --name cp"
command tmux -L $sock new-session -d -s cw -c $m3home/workspace/ww "$shimdir/claude --name cw"
command tmux -L $sock new-session -d -s cx -c /tmp "$shimdir/claude --name cx"
command tmux -L $sock new-session -d -s co -c /tmp "$shimdir/claude --name co"
command tmux -L $sock new-session -d -s rn -c /tmp 'sleep 600'
command tmux -L $sock new-session -d -s gg -c /tmp
command tmux -L $sock kill-session -t =0
for s in cp co cw
    sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$s" /dev/null >/dev/null 2>&1 &
    for i in (seq 25)
        set -l m3cl (command tmux -L $sock list-clients -t "=$s" -F '#{client_name}' 2>/dev/null)
        test -n "$m3cl"; and break
        sleep 0.2
    end
    sleep 1.2
end
set -l m3pids (jobs -p)
set -l m3now (date +%s)
set -l m3disc (printf '%s\t%s' $m3home/projects/pi (math $m3now - 60)) \
    (printf '%s\t%s' $m3home/workspace/wi (math $m3now - 120)) \
    (printf '%s\t%s' /tmp/tcz-m3-stale (math $m3now - 30 \* 86400))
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
t "model v4 (non-regression): with no recent idle project the older row stands in the inactive row's place" 1 (string match -q -- 'older'\t'older'\t'0'\t'1'\t'▸ older (1)' $m3old; and not string match -q -- 'inactive'\t'*' $m3old; and echo 1; or echo 0)
for p in $m3pids; kill $p 2>/dev/null; end
rm -rf $m3home
cleanup

# v4.1 parked sessions: a live session claude ran in and left, its active pane still in that known project, goes to
# the claude section as `parked`, after the claude rows, and its project leaves the idle rows and both counts.
# Folders and their sessions, each marked with its project (@tmux_lives_claude_ran) but pkn and pkc:
# - repo (a repo): pkr in its sub/; pkin, born in /tmp, has its active pane (a split) in repo's sub/
# - plain (no repo): pkp two levels below; pkhome in plain/home, which the last model call makes $HOME
# - build: pkw, running a command; busy: pkc, running claude; old (30 days): pko
# - hid (a repo hidden with x, not discovered): pkh
# - idle: pkout, born there, has its active pane (a split) in /tmp; pkn, a terminal claude never ran in
# - dusty (31 days): no session
# - stranger (a repo nobody discovered): pks
fresh_server
set -l pk /tmp/tcz-pk-$fish_pid
rm -rf $pk
mkdir -p $pk/repo/.git $pk/repo/sub $pk/repo/nested/.git $pk/plain/deep/er $pk/plain/api/.git $pk/plain/api/src \
    $pk/plain/home $pk/build/.git $pk/busy/.git $pk/old/.git $pk/hid/.git $pk/idle/.git $pk/dusty/.git $pk/stranger/.git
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
command tmux -L $sock new-session -d -s pkhome -c $pk/plain/home
command tmux -L $sock new-session -d -s pko -c $pk/old
command tmux -L $sock new-session -d -s pkh -c $pk/hid
command tmux -L $sock new-session -d -s pks -c $pk/stranger
command tmux -L $sock new-session -d -s pkin -c /tmp
command tmux -L $sock split-window -t "=pkin:" -c $pk/repo/sub
command tmux -L $sock new-session -d -s pkout -c $pk/idle
command tmux -L $sock split-window -t "=pkout:" -c /tmp
command tmux -L $sock new-session -d -s pkw -c $pk/build 'sleep 600'
command tmux -L $sock new-session -d -s pkn -c $pk/idle
command tmux -L $sock new-session -d -s pkc -c $pk/busy "$shimdir/claude --enable-auto-mode"
for r in pkr=repo pkin=repo pkp=plain pkhome=plain pkw=build pko=old pkh=hid pkout=idle pks=stranger
    set -l f (string split = -- $r)
    command tmux -L $sock set-option -t "=$f[1]:" @tmux_lives_claude_ran $pk/$f[2]
end
sleep 0.5
# A pane reads as its shell until its command starts.
for i in (seq 50)
    set -l pkcmds (command tmux -L $sock list-panes -a -F '#{pane_current_command}' 2>/dev/null)
    contains -- sleep $pkcmds; and contains -- claude $pkcmds; and break
    sleep 0.1
end
set -l pknow (date +%s)
set -l pkdisc (printf '%s\t%s' $pk/repo (math $pknow - 60)) \
    (printf '%s\t%s' $pk/plain (math $pknow - 70)) \
    (printf '%s\t%s' $pk/busy (math $pknow - 80)) \
    (printf '%s\t%s' $pk/build (math $pknow - 85)) \
    (printf '%s\t%s' $pk/idle (math $pknow - 90)) \
    (printf '%s\t%s' $pk/old (math $pknow - 30 \* 86400)) \
    (printf '%s\t%s' $pk/dusty (math $pknow - 31 \* 86400))
__tcz_landing_hide (printf '%s\t%s' $pk/hid $pknow)
set -l pkm (__tcz_landing_model x -- $pkdisc)
set -l pkcats; set -l pkparked; set -l pkgeneral
for r in $pkm
    set -l f (string split \t -- $r)
    set -a pkcats $f[2]
    test "$f[2]" = parked; and set -a pkparked $f[1]
    test "$f[2]" = general; and set -a pkgeneral $f[1]
end
t "model v4.1: general, then claude, then the parked sessions, then the inactive row" "general general general general claude parked parked parked parked parked parked parked inactive" "$pkcats"
t "model v4.1: parked = its active pane in a repo's subfolder (pkr, pkin), below a non-repo project (pkp, pkhome), in an old project, in a hidden one, running a command there" "pkh pkhome pkin pko pkp pkr pkw" "$(printf '%s\n' $pkparked | sort | string join ' ')"
t "model v4.1: general = in an undiscovered repo, its active pane outside the project claude ran in (pkout), a terminal claude never ran in (pkn), and fresh_server's own session" "0 pkn pkout pks" "$(printf '%s\n' $pkgeneral | sort | string join ' ')"
t "model v4.1: parked rows keep the overview's order -- the one running a command first" pkw "$pkparked[1]"
set -l pkhrow (string match -r -- '^pkh\t[^\t]*' $pkm)
t "model v4.1: a project hidden with x still parks its session" "pkh"\t"parked" "$pkhrow"
set -l pkcrow (string match -r -- '^pkc\t[^\t]*' $pkm)
t "model v4.1: a session running claude stays claude, listed once" "pkc"\t"claude" "$pkcrow"
t "model v4.1: parked and running projects leave both counts -- idle and dusty remain" "inactive"\t"inactive"\t"0"\t"other 1 · older 1"\t"▸ inactive (2)" "$pkm[-1]"
set -l pkall (__tcz_landing_model x --all -- $pkdisc)
set -l pkproj
for r in $pkall
    set -l f (string split \t -- $r)
    contains -- $f[2] $__tcz_landing_groups; and set -a pkproj (path basename -- $f[1])
end
t "model v4.1: opened all the way, only the projects with no claude or parked session are listed" "idle dusty" "$pkproj"
# A generic folder never parks: with $HOME on pkhome's folder, plain (no repo) is the project above it.
set -l pkhome_save $HOME
set -gx HOME $pk/plain/home
set -l pkgm (__tcz_landing_model x -- $pkdisc)
set -gx HOME $pkhome_save
set -l pkgrow (string match -r -- '^pkhome\t[^\t]*' $pkgm)
t "model v4.1: a session in a generic folder is never parked, even below a discovered project that is no repo" "pkhome"\t"general" "$pkgrow"
rm -rf $pk; rm -f (__tcz_claude_project_hidden)
cleanup

# Which session was claude's: the categorizer's pass marks each session claude runs in with its project
# (@tmux_lives_claude_ran), one session per project; the model parks by that mark. Claude is started from a shell, so
# the session outlives it. Folders and their sessions:
# - repo (a repo): mka in its sub/, mkb and mkapp (claimed by an app) at its root; claude starts in mka only
# - plain (no repo): mkp; /tmp: mkt; other (a repo): 7, which the pass renames to other; claude runs in all three
function __tcg_mk_wait --argument-names session fmt want --description 'poll (≤ 5 s) until <fmt> of <session> reads <want>'
    for i in (seq 50)
        test "$(command tmux -L $sock display-message -p -t "=$session:" $fmt 2>/dev/null)" = "$want"; and return 0
        sleep 0.1
    end
    return 1
end
function __tcg_mk_claude --argument-names session --description 'start the fake claude from <session>'"'"'s shell'
    command tmux -L $sock send-keys -t "=$session:" "$shimdir/claude" Enter
    __tcg_mk_wait $session '#{pane_current_command}' claude
end
function __tcg_mk_exit --argument-names session --description 'end the claude <session>'"'"'s shell runs'
    __tcz_ps_flush
    for p in (__tcz_pid_children (command tmux -L $sock display-message -p -t "=$session:" '#{pane_pid}'))
        kill $p 2>/dev/null
    end
    __tcg_mk_wait $session '#{pane_current_command}' sh
end
function __tcg_mk_marks --description 'the sessions (argv) with their marks below the fixture'"'"'s root, as name=mark'
    for s in $argv
        set -l v (command tmux -L $sock show-option -qv -t "=$s:" @tmux_lives_claude_ran 2>/dev/null)
        set v (string replace -- "$mkroot/" '' "$v")
        echo "$s=$v"
    end | string join ' '
end
function __tcg_mk_cats --description 'the category the model lists each session (argv) under, in argv order'
    set -l rows (__tcz_landing_model x -- $mkdisc)
    for s in $argv
        string match -rg -- "^$s\t([^\t]*)" $rows
    end | string join ' '
end
function __tcg_mk_writes --description 'a pass (argv: __tcz_categorize'"'"'s), and the tmux calls in it that write'
    function tmux; set -ga __t_cmds "$argv"; command tmux -L $sock $argv; end
    set -g __t_cmds
    __tcz_categorize $argv
    functions -e tmux
    string match -r '^(?:set|rename).*' -- $__t_cmds
    set -e __t_cmds
end
fresh_server
set -g mkroot /tmp/tcz-mk-$fish_pid
rm -rf $mkroot
mkdir -p $mkroot/repo/.git $mkroot/repo/sub $mkroot/plain $mkroot/other/.git
for r in mka=$mkroot/repo/sub mkb=$mkroot/repo mkapp=$mkroot/repo mkp=$mkroot/plain mkt=/tmp 7=$mkroot/other
    set -l f (string split = -- $r)
    command tmux -L $sock new-session -d -s $f[1] -c $f[2] /bin/sh
end
command tmux -L $sock kill-session -t =0
command tmux -L $sock set-option -t =mkapp: @tmux_lives_name 'My App'
for s in mka mkp mkt 7; __tcg_mk_claude $s; end
set -l mknow (date +%s)
set -g mkdisc (printf '%s\t%s' $mkroot/repo $mknow) (printf '%s\t%s' $mkroot/plain $mknow) (printf '%s\t%s' $mkroot/other $mknow)
__tcz_categorize
set -l mk1 (__tcg_mk_marks mka mkb mkapp mkp mkt other)
t "ran: a pass marks each session running claude with its project (the repo's root, a folder that is no repo, a session the pass renames), and no other, nor one in a generic folder" "mka=repo mkb= mkapp= mkp=plain mkt= other=other" "$mk1"
set -l mk2 (__tcg_mk_cats mka mkb mkapp)
t "ran: while claude runs in the first session, the terminals beside it are general" "claude general general" "$mk2"
set -l mkw2 (__tcg_mk_writes); set -l mkw3 (__tcg_mk_writes)
t "ran (guard): the second and third pass over an unchanged server write nothing" "0 0" "$(count $mkw2) $(count $mkw3)"
__tcg_mk_exit mka
__tcz_categorize
set -l mk3 (__tcg_mk_marks mka mkb)
set -l mk4 (__tcg_mk_cats mka mkb mkapp)
t "ran: after claude exits the mark stays; that session is parked, the terminals beside it general" "mka=repo mkb= | parked general general" "$mk3 | $mk4"
# The mark counts only where claude ran: in another known project, or in a generic folder, the session is a terminal.
command tmux -L $sock send-keys -t =mka: "cd $mkroot/other" Enter
__tcg_mk_wait mka '#{pane_current_path}' $mkroot/other
set -l mk5 (__tcg_mk_cats mka)
command tmux -L $sock send-keys -t =mka: "cd /tmp" Enter
__tcg_mk_wait mka '#{pane_current_path}' /tmp
set -a mk5 (__tcg_mk_cats mka)
command tmux -L $sock send-keys -t =mka: "cd $mkroot/repo" Enter
__tcg_mk_wait mka '#{pane_current_path}' $mkroot/repo
set -a mk5 (__tcg_mk_cats mka)
t "ran: a marked session is general in another known project and in /tmp, and parked again back in its own" "general general parked" "$mk5"
# Claude starts in the second session: the mark moves there.
__tcg_mk_claude mkb
__tcz_categorize
set -l mk6 (__tcg_mk_marks mka mkb)
set -l mk7 (__tcg_mk_cats mka mkb)
__tcg_mk_exit mkb
__tcz_categorize
set -l mk8 (__tcg_mk_cats mka mkb)
t "ran: claude starting in the second session moves the mark there, and once it exits the second is parked, the first general" "mka= mkb=repo | general claude | general parked" "$mk6 | $mk7 | $mk8"
# Both at once. The narrowed pass (a command ending) walks one session's panes, and must not take the other for idle.
__tcg_mk_claude mka
__tcz_categorize
command tmux -L $sock set-option -u -t =mkb: @tmux_lives_claude_ran
__tcg_mk_claude mkb
__tcz_categorize mkb
set -l mk9 (__tcg_mk_marks mka mkb)
t "ran: two sessions running claude in one project both keep their marks, after a pass narrowed to one of them too" "mka=repo mkb=repo" "$mk9"
set -l mkw4 (__tcg_mk_writes); set -l mkw5 (__tcg_mk_writes mkb)
t "ran (guard): with both marked, a full and a narrowed pass write nothing" "0 0" "$(count $mkw4) $(count $mkw5)"
# A restore marks with the pane's folder, which can lie below the project's.
__tcg_mk_exit mka; __tcg_mk_exit mkb
command tmux -L $sock set-option -u -t =mkb: @tmux_lives_claude_ran
command tmux -L $sock set-option -t =mka: @tmux_lives_claude_ran $mkroot/repo/sub
set -l mk10 (__tcg_mk_cats mka)
__tcg_mk_claude mkb
__tcz_categorize
set -l mk11 (__tcg_mk_marks mka mkb)
t "ran: a mark naming a folder below the project parks like the project, and moves like it" "parked | mka= mkb=repo" "$mk10 | $mk11"
# The mark is the folder of claude's own pane: a pane beside it, the active one, is in another project.
__tcg_mk_exit mkb
command tmux -L $sock new-session -d -s mksp -c $mkroot/repo /bin/sh
__tcg_mk_claude mksp
command tmux -L $sock split-window -t =mksp: -c $mkroot/plain /bin/sh
__tcg_mk_wait mksp '#{pane_current_path}' $mkroot/plain
__tcz_categorize
set -l mk12 (__tcg_mk_marks mksp)
set -l mk12a (path basename (command tmux -L $sock display-message -p -t =mksp: '#{pane_current_path}'))
t "ran (guard): claude in repo beside an active pane in plain marks the session repo" "plain mksp=repo" "$mk12a $mk12"
rm -rf $mkroot
set -e mkroot mkdisc
functions -e __tcg_mk_wait __tcg_mk_claude __tcg_mk_exit __tcg_mk_marks __tcg_mk_cats __tcg_mk_writes
cleanup

# --- landing: the running app, driven through a real pty client ---
function __tcg_screen_has --argument-names target glob tries --description 'poll capture-pane of <target> (0.1 s steps) until a line matches <glob>'
    for i in (seq $tries)
        command tmux -L $sock capture-pane -p -t $target 2>/dev/null | string match -q -- $glob; and return 0
        sleep 0.1
    end
    return 1
end
function __tcg_client_on --argument-names name --description 'poll (≤ 5 s) for a client on =<name>; print its name'
    for i in (seq 25)
        set -l c (command tmux -L $sock list-clients -t "=$name" -F '#{client_name}' 2>/dev/null)[1]
        test -n "$c"; and echo $c; and return 0
        sleep 0.2
    end
    return 1
end
function __tcg_wait_detached --description 'poll (≤ 3 s) until no client is attached'
    for i in (seq 30)
        set -l cl (command tmux -L $sock list-clients -F '#{client_name}' 2>/dev/null)
        test -z "$cl"; and return 0
        sleep 0.1
    end
    return 1
end
function __tcg_on --argument-names client --description 'the session <client> is on, or nothing'
    command tmux -L $sock list-clients -F '#{client_name} #{session_name}' 2>/dev/null | string match -- "$client *" | string split -f2 ' '
end
function __tcg_wiring --argument-names cat --description 'install the landing-on close wiring on the test server -- remain-on-exit and the pane-died hook that runs <categorizer file> -- before any victim dies'
    command tmux -L $sock set -g remain-on-exit on
    command tmux -L $sock set-hook -g pane-died "run-shell \"fish --no-config $cat pane-died '#{pane_id}' '#{session_name}'\""
end
function __tcg_copy --argument-names file code --description 'a copy of the categorizer at <file> that runs <fish code> before its entrypoint, in the landing app and in its refresh process alike'
    set -l lines (cat $plugindir/functions/tmux-categorize.fish)
    set -l at (contains -i -- (string match -- '# Script entrypoint.*' $lines) $lines)
    printf '%s\n' $lines[1..(math $at - 1)] "$code" $lines[$at..] > $file
end
function __tcg_landing_from --argument-names name file --description 'run the landing app of the categorizer copy <file> in session <name>, with a client on it'
    command tmux -L $sock new-session -d -s $name -c $HOME fish --no-config $file landing
    sleep 60 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$name" /dev/null >/dev/null 2>&1 &
    __tcg_client_on $name >/dev/null
end
function __tcg_ready --argument-names target glob --description 'poll for the chooser (<glob>), then wait out the app'"'"'s settle window, where a key other than a move waits 0.3 s before it acts'
    __tcg_screen_has $target $glob 80; or return 1
    sleep 1.5
end

# q / Esc do nothing; Enter on a live row moves the client there.
fresh_server
set -l la1 (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$la1" /dev/null >/dev/null 2>&1 &
set -l lapids (jobs -p)
__tcg_client_on $la1 >/dev/null
set -l ladrawn (__tcg_ready "=$la1:" '*d detach*'; and echo 1; or echo 0)
t "app: draws the chooser (its key legend)" 1 "$ladrawn"
command tmux -L $sock send-keys -t "=$la1:" q
command tmux -L $sock send-keys -t "=$la1:" Escape
sleep 1
set -l laalive 0
command tmux -L $sock has-session -t "=$la1" 2>/dev/null; and __tcg_screen_has "=$la1:" '*d detach*' 1; and set laalive 1
t "app: q and Esc leave it running and drawing" 1 "$laalive"
command tmux -L $sock send-keys -t "=$la1:" Enter
set -l laon ''
for i in (seq 30)
    set laon (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    test "$laon" = 0; and break
    sleep 0.1
end
t "app: Enter on a live row switches the client there" 0 "$laon"
set -l lagone (command tmux -L $sock has-session -t "=$la1" 2>/dev/null; and echo 0; or echo 1)
t "app: ... and its landing session is gone" 1 "$lagone"
for p in $lapids; kill $p 2>/dev/null; end
cleanup

# Enter on a session that vanished after the last snapshot: the switch fails,
# so the app must keep its own session (killing it would detach the tab). The
# list is then empty; the pointer must come back once a session appears.
fresh_server
set -l lav (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$lav" /dev/null >/dev/null 2>&1 &
set -l lavpids (jobs -p)
__tcg_client_on $lav >/dev/null
__tcg_ready "=$lav:" "*$__tcz_landing_frame_glyphs[5]*"
# A no-op move restarts the app's 3 s read, so no refresh can land between the
# kill and the Enter (sent in one tmux call).
command tmux -L $sock send-keys -t "=$lav:" k
sleep 1
command tmux -L $sock kill-session -t =0 \; send-keys -t "=$lav:" Enter
sleep 1
set -l lavon (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
command tmux -L $sock new-session -d -s zz -c /tmp
set -l lavdraw (__tcg_screen_has "=$lav:" "*$__tcz_landing_frame_glyphs[5] zz*" 50; and echo 1; or echo 0)
t "app: Enter on a vanished session keeps the tab on its landing; from the empty list the pointer comes back" "$lav 1" "$lavon $lavdraw"
for p in $lavpids; kill $p 2>/dev/null; end
cleanup

# n: a new general session in $HOME for this tab; its landing session goes.
fresh_server
set -l la2 (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$la2" /dev/null >/dev/null 2>&1 &
set -l la2pids (jobs -p)
__tcg_client_on $la2 >/dev/null
__tcg_ready "=$la2:" '*d detach*'
command tmux -L $sock send-keys -t "=$la2:" n
set -l la2on ''
for i in (seq 30)
    set la2on (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    string match -q 'gen-*' -- "$la2on"; and break
    sleep 0.1
end
set -l la2gen (string match -q 'gen-*' -- "$la2on"; and echo 1; or echo 0)
set -l la2cwd (command tmux -L $sock display-message -p -t "=$la2on:" '#{pane_current_path}' 2>/dev/null)
set -l la2gone (command tmux -L $sock has-session -t "=$la2" 2>/dev/null; and echo 0; or echo 1)
t "app: n lands the client on a new gen session in \$HOME and its landing session goes" "1 $HOME 1" "$la2gen $la2cwd $la2gone"
for p in $la2pids; kill $p 2>/dev/null; end
cleanup

# The empty chooser (no live session, no project): the pointer stays on 0, never -1; n still starts a shell.
# - the poll waits for a refresh to draw the empty list (legend, no pointer) before a key is sent
function __tcg_wait_empty --argument-names target --description 'poll (≤ 8 s) until <target> draws the chooser with no pointer: nothing is listed'
    for i in (seq 80)
        set -l scr (command tmux -L $sock capture-pane -p -t $target 2>/dev/null)
        string match -q '*d detach*' -- $scr; and not string match -q "*$__tcz_landing_frame_glyphs[5]*" -- $scr; and return 0
        sleep 0.1
    end
    return 1
end
fresh_server
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
set -l la5 (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$la5" /dev/null >/dev/null 2>&1 &
set -l la5pids (jobs -p)
__tcg_client_on $la5 >/dev/null
__tcg_ready "=$la5:" "*$__tcz_landing_frame_glyphs[5]*"
command tmux -L $sock kill-session -t =0
set -l la5empty (__tcg_wait_empty "=$la5:"; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$la5:" NPage
sleep 0.5
command tmux -L $sock new-session -d -s zz -c /tmp
set -l la5draw (__tcg_screen_has "=$la5:" "*$__tcz_landing_frame_glyphs[5] zz*" 80; and echo 1; or echo 0)
t "app (non-regression): PgDn on an empty chooser keeps the pointer on 0: a session that appears is drawn selected" "1 1" "$la5empty $la5draw"
for p in $la5pids; kill $p 2>/dev/null; end
cleanup

fresh_server
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
set -l la6 (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$la6" /dev/null >/dev/null 2>&1 &
set -l la6pids (jobs -p)
__tcg_client_on $la6 >/dev/null
__tcg_ready "=$la6:" "*$__tcz_landing_frame_glyphs[5]*"
command tmux -L $sock kill-session -t =0
set -l la6empty (__tcg_wait_empty "=$la6:"; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$la6:" n
set -l la6on ''
for i in (seq 30)
    set la6on (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    string match -q 'gen-*' -- "$la6on"; and break
    sleep 0.1
end
set -l la6gen (string match -q 'gen-*' -- "$la6on"; and echo 1; or echo 0)
set -l la6cwd (command tmux -L $sock display-message -p -t "=$la6on:" '#{pane_current_path}' 2>/dev/null)
set -l la6gone (command tmux -L $sock has-session -t "=$la6" 2>/dev/null; and echo 0; or echo 1)
t "app (non-regression): n on an empty chooser lands the client on a new gen session in \$HOME and its landing session goes" "1 1 $HOME 1" "$la6empty $la6gen $la6cwd $la6gone"
for p in $la6pids; kill $p 2>/dev/null; end
cleanup
functions -e __tcg_wait_empty

function __tcg_display --argument-names name --description 'the text the live session <name> reads as in the chooser (its snapshot display: the project of its folder, else its name); a placeholder no screen shows when it is not listed'
    set -l d (__tcz_snapshot | string match -- "$name"\t'*' | string split -f5 \t)
    test -n "$d"; and echo $d; or echo "($name not listed)"
end
# The inactive and older rows: idle projects fold behind ▸ inactive (3); moves wrap around the ends, page keys
# stop at them. Enter on the inactive row opens it onto the recent projects in their groups, pointer on the
# first, with ▸ older (1) beneath; Enter on that reveals the old one, pointer on it.
# A live claude session literally named `older` sits in the claude section: when a refresh adds zy's row with the
# pointer on the older row, the pointer stays there -- it follows rows by target AND category (a target-only match
# lands on that session instead).
# HOME is redirected (exported before the server starts, so the landing pane inherits it). Opened, the list reads
# [0, the live older and zz, pv (projects), fresh (other), ▸ older (1)]; revealed, [0, older, zy, zz, pv, ph
# (workspace, the one revealed), fresh]: the revealed row sits above the older row's old slot (a pointer that did
# not move cannot pass) and below the first project row (a pointer sent to the first project row, not the first
# row the reveal added, cannot pass).
# zz and zy are more claude sessions, so a refresh adds zz's row above the inactive row and zy's above the older row.
set -l olhome /tmp/tcz-olh-$fish_pid
set -l olhome_save $HOME
mkdir -p $olhome/projects/pv $olhome/workspace/ph
set -gx HOME $olhome
fresh_server
command tmux -L $sock new-session -d -s older -c /tmp "$shimdir/claude --name older"
set -l pj $tmux_lives_claude_projects_dir
set -l ol /tmp/tcz-ol-$fish_pid
rm -rf $pj $ol; rm -f $tmux_lives_project_cache
mkdir -p $pj/-fresh $pj/-pv $pj/-stale $ol/tcz-ol-fresh-$fish_pid
__tcg_conv $pj/-fresh/s.jsonl $ol/tcz-ol-fresh-$fish_pid now -
__tcg_conv $pj/-pv/s.jsonl $olhome/projects/pv now -
__tcg_conv $pj/-stale/s.jsonl $olhome/workspace/ph '30 days ago' -
set -l ola (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$ola" /dev/null >/dev/null 2>&1 &
set -l olpids (jobs -p)
__tcg_client_on $ola >/dev/null
__tcg_ready "=$ola:" '*d detach*'
set -l ol0 (__tcg_display 0)
set -l olfold (__tcg_screen_has "=$ola:" '*▸ inactive (3)*' 1; and echo 1; or echo 0)
set -l olnone (__tcg_screen_has "=$ola:" '*pv · *' 1; or __tcg_screen_has "=$ola:" '*older (1)*' 1; and echo 0; or echo 1)
set -l olfirst (__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] $ol0*" 1; and echo 1; or echo 0)
t "app v4: idle projects fold behind ▸ inactive (3); no project row and no older row show; the pointer starts on the first row" "1 1 1" "$olfold $olnone $olfirst"
# PgUp on the first row stays there; Up wraps to the last row, Down from it back to the first.
command tmux -L $sock send-keys -t "=$ola:" PPage
sleep 0.5
set -l olpg (__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] $ol0*" 1; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" k
set -l olup (__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (3)*" 20; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" j
set -l oldown (__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] $ol0*" 20; and echo 1; or echo 0)
t "app v4: a page key does not wrap; Up on the first row goes to the last, Down on the last to the first" "1 1 1" "$olpg $olup $oldown"
command tmux -L $sock send-keys -t "=$ola:" k
__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (3)*" 20 >/dev/null
command tmux -L $sock new-session -d -s zz -c /tmp "$shimdir/claude --name zz"
set -l olzz (__tcg_screen_has "=$ola:" '*│ zz*' 50; and echo 1; or echo 0)
set -l olkept (__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (3)*" 1; and echo 1; or echo 0)
t "app v4: after a refresh adds a row above it, the pointer stays on the inactive row" "1 1" "$olzz $olkept"
# Enter opens it: pv and fresh in their boxes, the 30-day-old ph behind ▸ older (1), the pointer on the first project.
command tmux -L $sock send-keys -t "=$ola:" Enter
set -l olopen (__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] pv · *" 30; and echo 1; or echo 0)
set -l olrest (__tcg_screen_has "=$ola:" "*tcz-ol-fresh-$fish_pid*" 1; and __tcg_screen_has "=$ola:" '*▸ older (1)*' 1; and echo 1; or echo 0)
set -l olgone1 (__tcg_screen_has "=$ola:" '*inactive (*' 1; and echo 0; or echo 1)
set -l olhid (__tcg_screen_has "=$ola:" '*ph · *' 1; and echo 0; or echo 1)
t "app v4: Enter on the inactive row shows the recent projects in their boxes with the pointer on the first, the older row beneath, the inactive row gone, the old project still hidden" "1 1 1 1" "$olopen $olrest $olgone1 $olhid"
for i in (seq 8)
    __tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] ▸ older (1)*" 5; and break
    command tmux -L $sock send-keys -t "=$ola:" j
end
command tmux -L $sock new-session -d -s zy -c /tmp "$shimdir/claude --name zy"
set -l olzy (__tcg_screen_has "=$ola:" '*│ zy*' 50; and echo 1; or echo 0)
set -l olkeep (__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] ▸ older (1)*" 1; and echo 1; or echo 0)
t "app: after a refresh adds a row above it, the pointer stays on the older row beside a live session named older (it follows target and category)" "1 1" "$olzy $olkeep"
# The legend says x hides here; x on the older row asks first, n keeps it.
set -l olleg (__tcg_screen_has "=$ola:" '*x hide*' 10; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" x
set -l olask (__tcg_screen_has "=$ola:" '*hide 1 older project ?  (y/n)*' 30; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$ola:" n
# The legend is back once the refresh after n has run: only then can a missing older row tell.
set -l olstay 0
for i in (seq 30)
    set -l scr (command tmux -L $sock capture-pane -p -t "=$ola:")
    string match -q -- ' LANDING *' "$scr[2]"; or begin; sleep 0.1; continue; end
    string match -q -- "*$__tcz_landing_frame_glyphs[5] ▸ older (1)*" $scr; and set olstay 1
    break
end
t "app v4: on a gray row the legend reads x hide; x on the older row asks, naming how many; n keeps it" "1 1 1" "$olleg $olask $olstay"
command tmux -L $sock send-keys -t "=$ola:" Enter
set -l olshow (__tcg_screen_has "=$ola:" "*$__tcz_landing_frame_glyphs[5] ph · *" 30; and echo 1; or echo 0)
set -l olgone (__tcg_screen_has "=$ola:" '*older (1)*' 1; and echo 0; or echo 1)
set -l olon (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
t "app: Enter on the older row reveals it, pointer on it (the first row the reveal added, between two visible projects), the row gone, the tab still on its landing" "1 1 $ola" "$olshow $olgone $olon"
# x on a project row hides it at once: the row goes, row 2 says so until the next key, the file holds it.
sleep 1.1                             # an x within a second of the last is not taken
command tmux -L $sock send-keys -t "=$ola:" x
set -l olhid2 0
for i in (seq 30)
    command tmux -L $sock capture-pane -p -t "=$ola:" | string match -q -- '*ph · *'; or begin; set olhid2 1; break; end
    sleep 0.1
end
set -l olnote (command tmux -L $sock capture-pane -p -t "=$ola:")[2]
set -l olpv (__tcg_screen_has "=$ola:" '*pv · *' 1; and echo 1; or echo 0)
set -l olhf (__tcz_claude_project_hidden)
set -l olrows (string match -v -- '#*' < $olhf)
command tmux -L $sock send-keys -t "=$ola:" j
set -l olback 0
for i in (seq 30)
    set -l r2 (command tmux -L $sock capture-pane -p -t "=$ola:")[2]
    string match -q -- ' LANDING *' "$r2"; and begin; set olback 1; break; end
    sleep 0.1
end
t "app v4: x on a project row hides it alone, with no question -- the row goes and pv stays, row 2 reads hid <name>, the hidden file holds just its folder, and the next key brings the legend back" "1 1 1 1 1 1" "$olhid2 $olpv $(string match -q -- '  hid ph*' "$olnote"; and echo 1; or echo 0) $(count $olrows) $(string match -q -- "$olhome/workspace/ph"\t'*' "$olrows[1]"; and echo 1; or echo 0) $olback"
for p in $olpids; kill $p 2>/dev/null; end
set -gx HOME $olhome_save
rm -rf $pj $ol $olhome $tmux_lives_project_cache $olhf
cleanup

# x asks first (n keeps, y kills); d detaches the tab and removes the landing session.
fresh_server
set -l la3 (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$la3" /dev/null >/dev/null 2>&1 &
set -l la3pids (jobs -p)
__tcg_client_on $la3 >/dev/null
__tcg_ready "=$la3:" '*d detach*'
command tmux -L $sock send-keys -t "=$la3:" x
set -l la3ask (__tcg_screen_has "=$la3:" '*kill 0 ?*' 30; and echo 1; or echo 0)
set -l la3top (command tmux -L $sock capture-pane -p -t "=$la3:")[2]
command tmux -L $sock send-keys -t "=$la3:" n
sleep 0.5
set -l la3kept (command tmux -L $sock has-session -t =0 2>/dev/null; and echo 1; or echo 0)
# After n the badge and legend repaint over the prompt on row 2.
set -l la3back 0
for i in (seq 30)
    set -l la3row2 (command tmux -L $sock capture-pane -p -t "=$la3:")[2]
    string match -q -- ' LANDING *' "$la3row2"; and begin; set la3back 1; break; end
    sleep 0.1
end
t "app: x asks before killing, on row 2 where the legend was, n keeps the session, and the header comes back after n" "1 1 1 1" "$la3ask $(string match -q -- '  kill 0 ?  (y/n)*' "$la3top"; and echo 1; or echo 0) $la3kept $la3back"
sleep 1.1                             # an x within a second of the last is not taken
command tmux -L $sock send-keys -t "=$la3:" x
__tcg_screen_has "=$la3:" '*kill 0 ?*' 30 >/dev/null
command tmux -L $sock send-keys -t "=$la3:" y
set -l la3killed 0
for i in (seq 30)
    command tmux -L $sock has-session -t =0 2>/dev/null; or begin; set la3killed 1; break; end
    sleep 0.1
end
t "app: x then y kills the selected live session" 1 "$la3killed"
command tmux -L $sock send-keys -t "=$la3:" d
__tcg_wait_detached
set -l la3cl (command tmux -L $sock list-clients -F '#{client_name}' 2>/dev/null)
t "app: d detaches the client" "" "$la3cl"
set -l la3gone (command tmux -L $sock has-session -t "=$la3" 2>/dev/null; and echo 0; or echo 1)
t "app: ... and its landing session is gone" 1 "$la3gone"
for p in $la3pids; kill $p 2>/dev/null; end
cleanup

# Enter on an idle project: a new session in its folder runs claude --continue
# (the suite's fake claude is on the server's PATH). The list reads [0, lc, ▸ inactive (1)]: the pointer starts on
# the general session 0, k wraps it to the inactive row, and Enter opens that with the pointer on the project.
fresh_server
command tmux -L $sock new-session -d -s lc -c /tmp "$shimdir/claude --name lc"
set -l lpf /tmp/tcz-lp-proj-$fish_pid
mkdir -p $lpf
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-lp
__tcg_conv $pj/-lp/s.jsonl $lpf now -
set -l la4 (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$la4" /dev/null >/dev/null 2>&1 &
set -l la4pids (jobs -p)
__tcg_client_on $la4 >/dev/null
__tcg_ready "=$la4:" '*d detach*'
set -l la40 (__tcg_display 0)
set -l la4start (__tcg_screen_has "=$la4:" "*$__tcz_landing_frame_glyphs[5] $la40*" 1; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$la4:" k
set -l la4fold (__tcg_screen_has "=$la4:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (1)*" 20; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$la4:" Enter
set -l la4sel (__tcg_screen_has "=$la4:" "*$__tcz_landing_frame_glyphs[5] tcz-lp-proj-$fish_pid*" 30; and echo 1; or echo 0)
t "app v4: the pointer starts on the first row (general); Up wraps to the inactive row; Enter opens it with the pointer on the project" "1 1 1" "$la4start $la4fold $la4sel"
command tmux -L $sock send-keys -t "=$la4:" Enter
set -l la4on ''
for i in (seq 30)
    set la4on (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    test -n "$la4on"; and test "$la4on" != "$la4"; and break
    sleep 0.1
end
set -l la4cwd (command tmux -L $sock display-message -p -t "=$la4on:" '#{pane_current_path}' 2>/dev/null)
set -l la4typed (__tcg_screen_has "=$la4on:" '*claude --continue*' 30; and echo 1; or echo 0)
t "app: Enter on a project moves the client to a session in its folder running claude --continue" "$lpf 1" "$la4cwd $la4typed"
set -l la4gone (command tmux -L $sock has-session -t "=$la4" 2>/dev/null; and echo 0; or echo 1)
t "app: ... and its landing session is gone" 1 "$la4gone"
for p in $la4pids; kill $p 2>/dev/null; end
rm -rf $pj $tmux_lives_project_cache $lpf
cleanup
functions -e __tcg_display

# x on a live claude row asks first, like any live row (its category is claude). General comes
# first, so the pointer starts on 0 and j moves it to kc; the prompt names the row's target.
fresh_server
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
command tmux -L $sock new-session -d -s kc -c /tmp "$shimdir/claude --name kc"
set -l kx (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$kx" /dev/null >/dev/null 2>&1 &
set -l kxpids (jobs -p)
__tcg_client_on $kx >/dev/null
__tcg_ready "=$kx:" '*d detach*'
for i in (seq 6)
    __tcg_screen_has "=$kx:" "*$__tcz_landing_frame_glyphs[5] kc*" 5; and break
    command tmux -L $sock send-keys -t "=$kx:" j
end
command tmux -L $sock send-keys -t "=$kx:" x
set -l kxask (__tcg_screen_has "=$kx:" '*kill kc ?*' 30; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$kx:" n
t "app: x on a live claude row asks before killing" 1 "$kxask"
for p in $kxpids; kill $p 2>/dev/null; end
cleanup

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
__tcg_screen_has "=$iha:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (2)*" 20 >/dev/null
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

# y on the older row hides the old projects only. Opened, the list reads [0, recent, ▸ older (1)]: a filter that
# picked the wrong side hides recent instead, and none hides both.
fresh_server
set -l pj $tmux_lives_claude_projects_dir
set -l oy /tmp/tcz-oy-$fish_pid
set -l oyf (__tcz_claude_project_hidden)
rm -rf $pj $oy; rm -f $tmux_lives_project_cache $oyf
mkdir -p $pj/-recent $pj/-old $oy/recent $oy/old
__tcg_conv $pj/-recent/s.jsonl $oy/recent '1 hour ago'
__tcg_conv $pj/-old/s.jsonl $oy/old '30 days ago'
set -l oya (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$oya" /dev/null >/dev/null 2>&1 &
set -l oypids (jobs -p)
__tcg_client_on $oya >/dev/null
__tcg_ready "=$oya:" '*d detach*'
command tmux -L $sock send-keys -t "=$oya:" k
__tcg_screen_has "=$oya:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (2)*" 20 >/dev/null
command tmux -L $sock send-keys -t "=$oya:" Enter
__tcg_screen_has "=$oya:" "*$__tcz_landing_frame_glyphs[5] recent · *" 30 >/dev/null
command tmux -L $sock send-keys -t "=$oya:" j
__tcg_screen_has "=$oya:" "*$__tcz_landing_frame_glyphs[5] ▸ older (1)*" 20 >/dev/null
command tmux -L $sock send-keys -t "=$oya:" x
__tcg_screen_has "=$oya:" '*hide * ?  (y/n)*' 30 >/dev/null
command tmux -L $sock send-keys -t "=$oya:" y
set -l oyscr
for i in (seq 30)
    set oyscr (command tmux -L $sock capture-pane -p -t "=$oya:")
    string match -q -- '  hid *' "$oyscr[2]"; and break
    sleep 0.1
end
set -l oynote (string trim -r -- "$oyscr[2]")
set -l oyrows (string match -v -- '#*' < $oyf)
t "app v4: y on the older row hides the old project only -- row 2 reads hid 1 older project, the hidden file holds just the old folder, the recent project is still listed" "1 1 1 1" "$(test "$oynote" = '  hid 1 older project'; and echo 1; or echo 0) $(count $oyrows) $(string match -q -- "$oy/old"\t'*' "$oyrows[1]"; and echo 1; or echo 0) $(string match -q -- '*recent · *' $oyscr; and echo 1; or echo 0)"
for p in $oypids; kill $p 2>/dev/null; end
rm -rf $pj $oy $tmux_lives_project_cache $oyf
cleanup

# A double tap of x hides one project: the hide slides the next one under the pointer, and an x within a second of the
# last is not taken. Opened, the list reads [0, x1, x2], the pointer on x1.
# - the two x go in two tmux calls 0.2 s apart: in one call they arrive as a burst, which the app drains whole
# - a second later x is taken again; then a burst the app drains (abc, in one call) leaves the notice
fresh_server
set -l pj $tmux_lives_claude_projects_dir
set -l xx /tmp/tcz-xx-$fish_pid
set -l xxf (__tcz_claude_project_hidden)
rm -rf $pj $xx; rm -f $tmux_lives_project_cache $xxf
mkdir -p $pj/-x1 $pj/-x2 $xx/x1 $xx/x2
__tcg_conv $pj/-x1/s.jsonl $xx/x1 '1 hour ago'
__tcg_conv $pj/-x2/s.jsonl $xx/x2 '2 hours ago'
set -l xa (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$xa" /dev/null >/dev/null 2>&1 &
set -l xpids (jobs -p)
__tcg_client_on $xa >/dev/null
__tcg_ready "=$xa:" '*d detach*'
command tmux -L $sock send-keys -t "=$xa:" k
__tcg_screen_has "=$xa:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (2)*" 20 >/dev/null
command tmux -L $sock send-keys -t "=$xa:" Enter
set -l xon (__tcg_screen_has "=$xa:" "*$__tcz_landing_frame_glyphs[5] x1 · *" 30; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$xa:" x
sleep 0.2
command tmux -L $sock send-keys -t "=$xa:" x
sleep 1
set -l xscr (command tmux -L $sock capture-pane -p -t "=$xa:")
set -l xnote (string trim -r -- "$xscr[2]")
set -l xrows (string match -v -- '#*' < $xxf)
t "app v4: a double tap of x on a project row hides that project only -- the hidden file holds just its folder, the next project is still listed, row 2 reads hid <name>" "1 1 1 1 1" "$xon $(count $xrows) $(string match -q -- "$xx/x1"\t'*' "$xrows[1]"; and echo 1; or echo 0) $(string match -q -- '*x2 · *' $xscr; and echo 1; or echo 0) $(test "$xnote" = '  hid x1'; and echo 1; or echo 0)"
sleep 1.2
command tmux -L $sock send-keys -t "=$xa:" x
set -l xnote2 ''
for i in (seq 30)
    set -l r2 (command tmux -L $sock capture-pane -p -t "=$xa:")[2]
    set xnote2 (string trim -r -- "$r2")
    test "$xnote2" = '  hid x2'; and break
    sleep 0.1
end
set -l xrows2 (string match -v -- '#*' < $xxf | string split -f1 \t | sort)
t "app v4: a second later x is taken again -- the next project hides and row 2 reads hid <name>" "  hid x2|$xx/x1 $xx/x2" "$xnote2|$xrows2"
command tmux -L $sock send-keys -t "=$xa:" abc
sleep 1
set -l xr2 (command tmux -L $sock capture-pane -p -t "=$xa:")[2]
set -l xnote3 (string trim -r -- "$xr2")
t "app v4: a burst the app drains (abc in one call) leaves the notice: row 2 still reads hid <name>" "  hid x2" "$xnote3"
for p in $xpids; kill $p 2>/dev/null; end
rm -rf $pj $xx $tmux_lives_project_cache $xxf
cleanup

# After a kill the pointer goes to a live neighbor: the row after when that is live, else the row before -- never
# the gray row that slides into its place. The list is [0, three live claude sessions, ▸ inactive (1)]. The middle
# one is killed first: the pointer goes to the row after it (a pointer that prefers the row before cannot pass).
# Then the last one: the row after it is gray, so the pointer goes to the live row before it.
function __tcg_kn_ptr --argument-names target not --description 'poll (≤ 2 s) until the pointer is on a live k[abc] row other than <not>; print its name'
    for i in (seq 20)
        set -l n (command tmux -L $sock capture-pane -p -t $target 2>/dev/null | string match -rg "$__tcz_landing_frame_glyphs[5]"' (k[abc])\b')
        test -n "$n"; and test "$n" != "$not"; and echo $n; and return 0
        sleep 0.1
    end
    return 1
end
fresh_server
set -l pj $tmux_lives_claude_projects_dir
set -l kn /tmp/tcz-kn-$fish_pid
rm -rf $pj $kn; rm -f $tmux_lives_project_cache
mkdir -p $pj/-kn $kn/proj
__tcg_conv $pj/-kn/s.jsonl $kn/proj '1 hour ago'
for s in ka kb kc
    command tmux -L $sock new-session -d -s $s -c /tmp "$shimdir/claude --name $s"
end
set -l kna (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$kna" /dev/null >/dev/null 2>&1 &
set -l knpids (jobs -p)
__tcg_client_on $kna >/dev/null
__tcg_ready "=$kna:" '*d detach*'
# k wraps to the inactive row, then climbs the claude rows from the last one.
command tmux -L $sock send-keys -t "=$kna:" k
__tcg_screen_has "=$kna:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (1)*" 20 >/dev/null
command tmux -L $sock send-keys -t "=$kna:" k
set -l knlast (__tcg_kn_ptr "=$kna:" '')
command tmux -L $sock send-keys -t "=$kna:" k
set -l knmid (__tcg_kn_ptr "=$kna:" "$knlast")
set -l knfirst (string match -v -- "$knmid" (string match -v -- "$knlast" ka kb kc))
command tmux -L $sock send-keys -t "=$kna:" x
__tcg_screen_has "=$kna:" "*kill $knmid ?*" 30 >/dev/null
command tmux -L $sock send-keys -t "=$kna:" y
set -l knptr1 (__tcg_screen_has "=$kna:" "*$__tcz_landing_frame_glyphs[5] $knlast*" 40; and echo 1; or echo 0)
set -l knnote1 (command tmux -L $sock capture-pane -p -t "=$kna:")[2]
set -l kndead1 (command tmux -L $sock has-session -t "=$knmid" 2>/dev/null; and echo 0; or echo 1)
t "app v4: killing a live claude row between two live ones -- the session is gone, the pointer is on the row after it, row 2 reads killed <name>" "1 1 1 1" "$(test -n "$knmid"; and echo 1; or echo 0) $kndead1 $knptr1 $(string match -q -- "  killed $knmid*" "$knnote1"; and echo 1; or echo 0)"
sleep 1.1                             # an x within a second of the last is not taken
command tmux -L $sock send-keys -t "=$kna:" x
__tcg_screen_has "=$kna:" "*kill $knlast ?*" 30 >/dev/null
command tmux -L $sock send-keys -t "=$kna:" y
set -l knptr (__tcg_screen_has "=$kna:" "*$__tcz_landing_frame_glyphs[5] $knfirst*" 40; and echo 1; or echo 0)
set -l knnote (command tmux -L $sock capture-pane -p -t "=$kna:")[2]
set -l kndead (command tmux -L $sock has-session -t "=$knlast" 2>/dev/null; and echo 0; or echo 1)
# The notice outlives the 3 s refresh: only a key that is taken clears it.
sleep 3.5
set -l knnote3 (command tmux -L $sock capture-pane -p -t "=$kna:")[2]
t "app v4 (non-regression): the kill notice outlives a refresh -- 3.5 s later row 2 still reads killed <name>" 1 "$(test -n "$knlast"; and string match -q -- "  killed $knlast*" "$knnote3"; and echo 1; or echo 0)"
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
functions -e __tcg_kn_ptr

# v4.1: when claude exits in the session under the pointer, its row turns parked and moves below the other claude
# row; the pointer stays on that session (a pointer that keeps its place lands on the other one). When claude starts
# there again the row is a claude row once more, back above the other, and the pointer is still on it.
# The list is [0, two claude sessions]: pfa in project one, pfb in project two, each claude started from a shell. No
# categorizer pass runs on this server, so the mark that parks a session is set by hand.
function __tcg_pf_rows --argument-names target --description 'the two projects'"'"' rows on <target>'"'"'s screen, top down, each as its first cell (the rail or the pointer) and its project'
    command tmux -L $sock capture-pane -p -t $target 2>/dev/null | string match -rg '^('"$__tcz_landing_frame_glyphs[5]"'|│) (one|two)\b' | string join ' '
end
fresh_server
set -l pj $tmux_lives_claude_projects_dir
set -l pfd /tmp/tcz-pf-$fish_pid
rm -rf $pj $pfd; rm -f $tmux_lives_project_cache
mkdir -p $pj/-one $pj/-two $pfd/one $pfd/two
__tcg_conv $pj/-one/s.jsonl $pfd/one '1 hour ago'
__tcg_conv $pj/-two/s.jsonl $pfd/two '1 hour ago'
command tmux -L $sock new-session -d -s pfa -c $pfd/one /bin/sh
command tmux -L $sock new-session -d -s pfb -c $pfd/two /bin/sh
command tmux -L $sock set-option -t "=pfa:" @tmux_lives_claude_ran $pfd/one
command tmux -L $sock set-option -t "=pfb:" @tmux_lives_claude_ran $pfd/two
command tmux -L $sock send-keys -t "=pfa:" "$shimdir/claude --name pfa" Enter
command tmux -L $sock send-keys -t "=pfb:" "$shimdir/claude --name pfb" Enter
set -l pfl (__tcz_landing_new)
sleep 45 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$pfl" /dev/null >/dev/null 2>&1 &
set -l pfpids (jobs -p)
__tcg_client_on $pfl >/dev/null
__tcg_ready "=$pfl:" '*d detach*'
# A row reads "project · task" only while claude runs there.
__tcg_screen_has "=$pfl:" '*one · pfa*' 50 >/dev/null
__tcg_screen_has "=$pfl:" '*two · pfb*' 50 >/dev/null
command tmux -L $sock send-keys -t "=$pfl:" j
set -l pfat                           # the first claude row: its project, its session
for i in (seq 20)
    set pfat (command tmux -L $sock capture-pane -p -t "=$pfl:" 2>/dev/null | string match -rg '^'"$__tcz_landing_frame_glyphs[5]"' (one|two) · (pf[ab])\b')
    test (count $pfat) -eq 2; and break
    sleep 0.1
end
set -l pfother (string match -v -- "$pfat[1]" one two)
# Its claude exits; the shell it was started from stays.
__tcz_ps_flush
for p in (__tcz_pid_children (command tmux -L $sock list-panes -t "=$pfat[2]:" -F '#{pane_pid}' 2>/dev/null))
    kill $p 2>/dev/null
end
# The app refreshes every 3 s.
set -l pfrows
for i in (seq 80)
    set pfrows (__tcg_pf_rows "=$pfl:")
    test "$pfrows" = "│ $pfother $__tcz_landing_frame_glyphs[5] $pfat[1]"; and break
    sleep 0.1
end
t "app v4.1: claude exits under the pointer -- the pointer stays on that session's row, not the other's" "1 $pfat[1]" "$(test (count $pfat) -eq 2; and echo 1; or echo 0) $(string match -rg "$__tcz_landing_frame_glyphs[5]"' (\w+)' -- "$pfrows")"
t "app v4.1: ... and that row, now parked, sits below the other claude row" "$pfother $pfat[1]" "$(string replace -ra "[$__tcz_landing_frame_glyphs[5]│] " '' -- "$pfrows")"
command tmux -L $sock send-keys -t "=$pfat[2]:" "$shimdir/claude --name $pfat[2]" Enter
set -l pfback
for i in (seq 80)
    set pfback (__tcg_pf_rows "=$pfl:")
    test "$pfback" = "$__tcz_landing_frame_glyphs[5] $pfat[1] │ $pfother"; and break
    sleep 0.1
end
set -l pfclaude (__tcg_screen_has "=$pfl:" "*$pfat[1] · $pfat[2]*" 1; and echo 1; or echo 0)
t "app v4.1: claude starts there again -- a claude row once more, back above the other, the pointer still on it" "1 $__tcz_landing_frame_glyphs[5] $pfat[1] │ $pfother" "$pfclaude $pfback"
for p in $pfpids; kill $p 2>/dev/null; end
rm -rf $pj $pfd $tmux_lives_project_cache
cleanup
functions -e __tcg_pf_rows

# x then y on a session renamed while the prompt waited (the status tick renames sessions): nothing was killed, so row 2
# reads could not kill <name> and the pointer stays on the row. The list is [0, ren1]: a pointer sent to a neighbor
# lands on 0.
# - ren1 runs claude --name rk, so its row reads rk under either name; the prompt names the session
# - first with the landing close wiring (the kill is __tcz_session_close's), then without it (the app's own kill)
function __tcg_rk_note --argument-names target --description 'poll (≤ 3 s) until row 2 of <target> is a kill notice; print it, trailing blanks trimmed'
    set -l note ''
    for i in (seq 30)
        set -l r2 (command tmux -L $sock capture-pane -p -t $target)[2]
        set note (string trim -r -- "$r2")
        string match -qr '^  (killed|could not kill) ' -- "$note"; and break
        sleep 0.1
    end
    echo $note
end
fresh_server
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
__tcg_wiring $lcat
command tmux -L $sock new-session -d -s ren1 -c /tmp "$shimdir/claude --name rk"
set -l rk (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$rk" /dev/null >/dev/null 2>&1 &
set -l rkpids (jobs -p)
__tcg_client_on $rk >/dev/null
__tcg_ready "=$rk:" '*d detach*'
for i in (seq 6)
    __tcg_screen_has "=$rk:" "*$__tcz_landing_frame_glyphs[5] rk*" 5; and break
    command tmux -L $sock send-keys -t "=$rk:" j
end
command tmux -L $sock send-keys -t "=$rk:" x
set -l rkask (__tcg_screen_has "=$rk:" '*kill ren1 ?*' 30; and echo 1; or echo 0)
command tmux -L $sock rename-session -t =ren1 ren2
command tmux -L $sock send-keys -t "=$rk:" y
set -l rknote (__tcg_rk_note "=$rk:")
set -l rkptr (__tcg_screen_has "=$rk:" "*$__tcz_landing_frame_glyphs[5] rk*" 20; and echo 1; or echo 0)
set -l rkalive (command tmux -L $sock has-session -t =ren2 2>/dev/null; and echo 1; or echo 0)
t "app v4: x then y on a session renamed while the prompt waited (landing wiring) -- row 2 reads could not kill <name>, the pointer stays on its row, the session lives on under its new name" "1|  could not kill ren1|1 1" "$rkask|$rknote|$rkptr $rkalive"
command tmux -L $sock set-hook -gu pane-died
sleep 1.1                             # an x within a second of the last is not taken
command tmux -L $sock send-keys -t "=$rk:" x
set -l rkask2 (__tcg_screen_has "=$rk:" '*kill ren2 ?*' 30; and echo 1; or echo 0)
command tmux -L $sock rename-session -t =ren2 ren3
command tmux -L $sock send-keys -t "=$rk:" y
set -l rknote2 (__tcg_rk_note "=$rk:")
set -l rkalive2 (command tmux -L $sock has-session -t =ren3 2>/dev/null; and echo 1; or echo 0)
t "app v4: ... and without the landing wiring -- row 2 reads could not kill <name>, the session lives on" "1|  could not kill ren2|1" "$rkask2|$rknote2|$rkalive2"
for p in $rkpids; kill $p 2>/dev/null; end
cleanup
functions -e __tcg_rk_note

# --- switch mode: the landing app as the switcher, run in a pane for a real client ---
# - client C sits on session a; the app runs in its own session sw, so capture-pane and send-keys reach it
# - a second client D attaches to b after C: the general rows read b, a, sw, so C's session is neither the first row nor the
#   first general row, and a pointer that starts anywhere but on the current session cannot pass
# - the clients are 100 wide: a detached session follows the attached clients' size, and under 92 columns the legend's esc close is cut
function __tcg_swroom --argument-names here --description 'a fresh server with <here>, b and the claude session cl, no projects; a client C on <here> (its name in __tcg_swc), then a client D on b (__tcg_swd), so b is the newest session. Both clients are background jobs.'
    fresh_server
    rm -rf $tmux_lives_claude_projects_dir; rm -f $tmux_lives_project_cache
    command tmux -L $sock new-session -d -s $here -c /tmp
    command tmux -L $sock new-session -d -s b -c /tmp
    command tmux -L $sock new-session -d -s cl -c /tmp "$shimdir/claude --name cl"
    command tmux -L $sock kill-session -t =0
    sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "stty cols 100 rows 30; tmux attach -t =$here" /dev/null >/dev/null 2>&1 &
    set -g __tcg_swc (__tcg_client_on $here)
    sleep 1.2
    sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "stty cols 100 rows 30; tmux attach -t =b" /dev/null >/dev/null 2>&1 &
    set -g __tcg_swd (__tcg_client_on b)
end
function __tcg_swstart --argument-names cat --description 'run the switcher for client C in its own session sw: <categorizer file> [switch args...]'
    command tmux -L $sock new-session -d -s sw -x 100 -y 30 -c /tmp fish --no-config $cat landing switch $__tcg_swc $argv[2..]
end
function __tcg_swat --argument-names client glob --description 'poll (≤ 3 s) until <client> is on a session matching <glob> (empty: on none); print that session, or gone'
    set -l at ''
    for i in (seq 30)
        set at (__tcg_on $client)
        test -n "$glob"; and string match -q -- "$glob" "$at"; and break
        test -z "$glob"; and test -z "$at"; and break
        sleep 0.1
    end
    test -n "$at"; and echo $at; or echo gone
end
function __tcg_swgone --description 'poll (≤ 3 s) until the switcher session sw is gone; print 1 when it is, else 0'
    for i in (seq 30)
        command tmux -L $sock has-session -t =sw 2>/dev/null; or begin; echo 1; return 0; end
        command tmux -L $sock run-shell true          # for an exit tmux missed, as in the close test
        sleep 0.1
    end
    echo 0
end
__tcg_swroom a
set -l swpids (jobs -p)
set -l swc $__tcg_swc
__tcg_swstart $lcat
set -l swdrawn (__tcg_screen_has "=sw:" '*SWITCHING*' 80; and echo 1; or echo 0)
set -l swscr (command tmux -L $sock capture-pane -p -t "=sw:")
set -l swcur (string match -q -- "*$__tcz_landing_frame_glyphs[5] a *[current]*" $swscr; and echo 1; or echo 0)
set -l swesc (string match -q -- '*esc close*' $swscr; and echo 1; or echo 0)
t "switch: the SWITCHING badge and esc close; the current session (the second general row) marked [current] with the pointer on it" "1 1 1" "$swdrawn $swesc $swcur"
# No settle window: text right after the first paint owes no Enter (the landing app would drop the one below), and a move and
# an Enter sent together both act.
command tmux -L $sock send-keys -t "=sw:" a b
sleep 0.6
command tmux -L $sock send-keys -t "=sw:" k Enter
set -l swon (__tcg_swat $swc b)
t "switch: no settle window -- text right after it opens, then k and Enter, move the client up to b, and the switcher exits" "b 1" "$swon $(__tcg_swgone)"
for p in $swpids; kill $p 2>/dev/null; end
cleanup

# - Esc after a move: an Esc that acted like Enter would take the client to sw
__tcg_swroom a
set -l swpids (jobs -p)
set -l swc $__tcg_swc
__tcg_swstart $lcat
__tcg_screen_has "=sw:" "*$__tcz_landing_frame_glyphs[5] a *[current]*" 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" j
set -l swemoved (__tcg_screen_has "=sw:" "*$__tcz_landing_frame_glyphs[5] sw*" 30; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=sw:" Escape
set -l swegone (__tcg_swgone)
t "switch: Esc closes it, the client unmoved (after a move, so an Esc that acted like Enter would show)" "1 a 1" "$swemoved $(__tcg_swat $swc a) $swegone"
for p in $swpids; kill $p 2>/dev/null; end
cleanup

# - x on the current session: the pointer must have started on it (a, not b, the first general row)
__tcg_swroom a
__tcg_wiring $lcat
set -l swpids (jobs -p)
set -l swc $__tcg_swc
__tcg_swstart $lcat
__tcg_screen_has "=sw:" "*$__tcz_landing_frame_glyphs[5] a *[current]*" 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" x
__tcg_screen_has "=sw:" '*kill a ?*' 30 >/dev/null
command tmux -L $sock send-keys -t "=sw:" y
set -l swxl (string match -q '_landing-*' -- (__tcg_swat $swc '_landing-*'); and echo 1; or echo 0)
set -l swxa (command tmux -L $sock has-session -t =a 2>/dev/null; and echo 0; or echo 1)
set -l swxb (command tmux -L $sock has-session -t =b 2>/dev/null; and echo 1; or echo 0)
t "switch: x on the current session closes it the landing way -- this client lands, b stays -- and the switcher exits" "1 1 1 1" "$swxl $swxa $swxb $(__tcg_swgone)"
for p in $swpids; kill $p 2>/dev/null; end
cleanup

# - the landing kill switch: a server without the landing pane-died hook (landing off) closes the session the old way
#   -- the client detaches, no landing session is made. show-hooks lists the bare hook name even when unset.
# - the server's own detach-on-destroy is off, so only the app's session-level on detaches the client
__tcg_swroom a
command tmux -L $sock set -g detach-on-destroy off
set -l swpids (jobs -p)
set -l swc $__tcg_swc
set -l swfhook (command tmux -L $sock show-hooks -gw | string match -r '^pane-died.*')
__tcg_swstart $lcat
__tcg_screen_has "=sw:" "*$__tcz_landing_frame_glyphs[5] a *[current]*" 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" x
__tcg_screen_has "=sw:" '*kill a ?*' 30 >/dev/null
command tmux -L $sock send-keys -t "=sw:" y
set -l swfc (__tcg_swat $swc '')
set -l swfa (command tmux -L $sock has-session -t =a 2>/dev/null; and echo 0; or echo 1)
set -l swfl (command tmux -L $sock list-sessions -F '#{session_name}' | string match '_landing-*' | count)
t "switch: x with no landing hook on the server (landing off) detaches the client and makes no landing session; a is gone, the other client stays on b, the switcher exits" "pane-died gone 1 0 b 1" "$swfhook $swfc $swfa $swfl $(__tcg_on $__tcg_swd) $(__tcg_swgone)"
for p in $swpids; kill $p 2>/dev/null; end
cleanup

# - d detaches this client, leaves the session and the other client, and closes the switcher
__tcg_swroom a
set -l swpids (jobs -p)
set -l swc $__tcg_swc
__tcg_swstart $lcat
__tcg_screen_has "=sw:" '*SWITCHING*' 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" d
set -l swdc (__tcg_swat $swc '')
set -l swda (command tmux -L $sock has-session -t =a 2>/dev/null; and echo 1; or echo 0)
t "switch: d detaches the client, a and the other client stay, and the switcher exits" "gone 1 b 1" "$swdc $swda $(__tcg_on $__tcg_swd) $(__tcg_swgone)"
for p in $swpids; kill $p 2>/dev/null; end
cleanup

# - --take: the move also detaches the other clients of the target (D, on b)
__tcg_swroom a
set -l swpids (jobs -p)
set -l swc $__tcg_swc
__tcg_swstart $lcat --take
__tcg_screen_has "=sw:" "*$__tcz_landing_frame_glyphs[5] a *[current]*" 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" k Enter
set -l swton (__tcg_swat $swc b)
t "switch: --take moves the client to b and detaches the client that was on b" "b gone" "$swton $(__tcg_swat $__tcg_swd '')"
for p in $swpids; kill $p 2>/dev/null; end
cleanup

# - a live session named like the older row: the pointer opens on the session (told by category), not on the older row
set -l pj $tmux_lives_claude_projects_dir
set -l swo /tmp/tcz-sw-old-$fish_pid
__tcg_swroom older
set -l swpids (jobs -p)
rm -rf $swo; mkdir -p $pj/-old $swo
__tcg_conv $pj/-old/s.jsonl $swo '30 days ago' -
__tcg_swstart $lcat
__tcg_screen_has "=sw:" '*SWITCHING*' 80 >/dev/null
set -l swoscr (command tmux -L $sock capture-pane -p -t "=sw:")
set -l swoold (string match -q -- '*▸ older (1)*' $swoscr; and echo 1; or echo 0)
set -l swoat (string match -q -- "*$__tcz_landing_frame_glyphs[5] older *[current]*" $swoscr; and echo 1; or echo 0)
t "switch: a session named older is current -- the older row is listed, and the pointer opens on the session, not on that row" "1 1" "$swoold $swoat"
for p in $swpids; kill $p 2>/dev/null; end
rm -rf $pj $swo $tmux_lives_project_cache
cleanup

# - fish's own errors never reach the switcher's popup: a copy of the categorizer whose paint raises one after every frame
set -l swq /tmp/tcz-swq-$fish_pid.fish
string replace -- '$cols $mc) $frame' '$cols $mc) $frame; __tcg_probe_nosuchcmd' < $lcat > $swq
set -l swqinj (string match -e '__tcg_probe_nosuchcmd' < $swq | count)
__tcg_swroom a
set -l swpids (jobs -p)
__tcg_swstart $swq
set -l swqdrawn (__tcg_screen_has "=sw:" '*╭── claude*' 80; and echo 1; or echo 0)
sleep 1
set -l swqleak (command tmux -L $sock capture-pane -p -t "=sw:" | string match -e 'nosuchcmd' | count)
t "switch: a fish error in its loop never reaches the screen (injected after every frame; the frame drawn; no error text)" "1 1 0" "$swqinj $swqdrawn $swqleak"
for p in $swpids; kill $p 2>/dev/null; end
rm -f $swq
cleanup

# --- landing fix round 1: the idle app emits nothing ---
fresh_server
set -l iz (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$iz" /dev/null >/dev/null 2>&1 &
set -l izpids (jobs -p)
__tcg_client_on $iz >/dev/null
__tcg_screen_has "=$iz:" '*d detach*' 80 >/dev/null
sleep 0.5
set -l izout /tmp/tcz-izout-$fish_pid; rm -f $izout
command tmux -L $sock pipe-pane -o -t "=$iz:" "cat >> $izout"
sleep 3.5
command tmux -L $sock pipe-pane -t "=$iz:"
set -l izbytes 0
test -e $izout; and set izbytes (wc -c < $izout | string trim)
set -l izalive (command tmux -L $sock has-session -t "=$iz" 2>/dev/null; and echo 1; or echo 0)
t "app: an idle refresh with nothing changed writes zero bytes" "1 0" "$izalive $izbytes"
rm -f $izout
for p in $izpids; kill $p 2>/dev/null; end
cleanup

# --- landing fix round 1: two tabs racing for the same free name ---
# The loser must retry under a fresh name, never kill the winner's landing.
fresh_server
set -l rw (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$rw" /dev/null >/dev/null 2>&1 &
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =0" /dev/null >/dev/null 2>&1 &
set -l rwpids (jobs -p)
set -l rwA (__tcg_client_on $rw)
set -l rwB (__tcg_client_on 0)
functions -c __tcz_free_name __tcg_free_name_bak
set -g __tcg_fn_calls 0
function __tcz_free_name
    set -g __tcg_fn_calls (math $__tcg_fn_calls + 1)
    if test $__tcg_fn_calls -eq 1
        echo _landing-1             # the name the other tab just took
        return
    end
    __tcg_free_name_bak $argv
end
set -l rwnew (__tcz_landing_new $rwB)
functions -e __tcz_free_name
functions -c __tcg_free_name_bak __tcz_free_name
functions -e __tcg_free_name_bak
set -e __tcg_fn_calls
sleep 0.3
set -l rwAon (command tmux -L $sock list-clients -F '#{client_name} #{session_name}' | string match -- "$rwA *" | string split -f2 ' ')
set -l rwBon (command tmux -L $sock list-clients -F '#{client_name} #{session_name}' | string match -- "$rwB *" | string split -f2 ' ')
t "landing_new: a name collision retries and never takes the other tab's landing" "$rw _landing-2 _landing-2" "$rwAon $rwBon $rwnew"
for p in $rwpids; kill $p 2>/dev/null; end
cleanup

# --- landing fix round 1: a failed switch leaves nothing behind ---
fresh_server
mkdir -p /tmp/tcz-fs-$fish_pid
set -l fsb (command tmux -L $sock list-sessions -F '#{session_name}' | count)
__tcz_landing_start /tmp/tcz-fs-$fish_pid continue no-such-client
set -l fsrc1 $status
__tcz_landing_new_shell no-such-client
set -l fsrc2 $status
set -l fsa (command tmux -L $sock list-sessions -F '#{session_name}' | count)
t "start / new shell: a failed switch returns 1 and removes the session it made" "1 1 $fsb" "$fsrc1 $fsrc2 $fsa"
rm -rf /tmp/tcz-fs-$fish_pid
cleanup

# --- landing fix round 1: a failed move keeps the tab on its landing (the loop) ---
# The app runs with both movers stubbed to fail.
fresh_server
set -l fmf /tmp/tcz-fm-proj-$fish_pid
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-fm $fmf
__tcg_conv $pj/-fm/s.jsonl $fmf now -
set -l fmrec /tmp/tcz-fmrec-$fish_pid
rm -f $fmrec
set -l fmcmd "set -g tmux_categorize_test 1; source $lcat; function __tcz_landing_start; echo start >> $fmrec; return 1; end; function __tcz_landing_new_shell; echo shell >> $fmrec; return 1; end; __tcz_landing"
command tmux -L $sock new-session -d -s _landing-7 -c $HOME fish --no-config -c "$fmcmd"
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =_landing-7" /dev/null >/dev/null 2>&1 &
set -l fmpids (jobs -p)
__tcg_client_on _landing-7 >/dev/null
__tcg_ready "=_landing-7:" '*d detach*'
# The project is folded: k wraps from the first row to the inactive row, and Enter opens it with the pointer on the project.
command tmux -L $sock send-keys -t "=_landing-7:" k
__tcg_screen_has "=_landing-7:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (1)*" 20 >/dev/null
command tmux -L $sock send-keys -t "=_landing-7:" Enter
__tcg_screen_has "=_landing-7:" "*$__tcz_landing_frame_glyphs[5] tcz-fm-proj-$fish_pid*" 30 >/dev/null
command tmux -L $sock send-keys -t "=_landing-7:" Enter
sleep 1
set -l fmon1 (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
command tmux -L $sock send-keys -t "=_landing-7:" n
sleep 1
set -l fmon2 (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
set -l fmcalls (cat $fmrec 2>/dev/null | string join ' ')
t "app: a failed project start or new shell keeps the tab on its landing (both movers reached)" "_landing-7 _landing-7 start shell" "$fmon1 $fmon2 $fmcalls"
for p in $fmpids; kill $p 2>/dev/null; end
rm -rf $pj $tmux_lives_project_cache $fmf $fmrec
cleanup

# --- landing fix round 1: idle refreshes reuse the project list; an action re-reads it ---
# The app, and the process a timed refresh runs in, have discovery and the model wrapped in recorders.
fresh_server
set -l pcrec /tmp/tcz-pcrec-$fish_pid
set -l pcmod /tmp/tcz-pcmod-$fish_pid
rm -f $pcrec $pcmod
set -l pccat /tmp/tcz-pccat-$fish_pid.fish
__tcg_copy $pccat "functions -c __tcz_claude_projects __pc_bak; function __tcz_claude_projects; echo read >> $pcrec; __pc_bak; end; functions -c __tcz_landing_model __pm_bak; function __tcz_landing_model; echo model >> $pcmod; __pm_bak \$argv; end"
__tcg_landing_from _landing-8 $pccat
set -l pcpids (jobs -p)
__tcg_screen_has "=_landing-8:" '*d detach*' 80 >/dev/null
sleep 6.8                             # two idle refreshes (3 s each)
set -l pcreads1 (count (cat $pcrec 2>/dev/null))
set -l pcmodels (count (cat $pcmod 2>/dev/null))
command tmux -L $sock send-keys -t "=_landing-8:" x
__tcg_screen_has "=_landing-8:" '*kill 0 ?*' 30 >/dev/null
command tmux -L $sock send-keys -t "=_landing-8:" n
sleep 1
set -l pcreads2 (count (cat $pcrec 2>/dev/null))
set -l pcidle (test $pcmodels -ge 3; and echo 1; or echo 0)
t "app: idle refreshes reuse the project list; an action re-reads it" "1 1 2" "$pcidle $pcreads1 $pcreads2"
for p in $pcpids; kill $p 2>/dev/null; end
rm -f $pcrec $pcmod $pccat
cleanup

# --- landing fix round 1: r on a live row does nothing; r on a project resumes ---
# The pointer starts on the live row rl (general comes first); the project is folded behind the inactive row below it.
fresh_server
command tmux -L $sock new-session -d -s rl -c /tmp
command tmux -L $sock kill-session -t =0
set -l rsf /tmp/tcz-rs-proj-$fish_pid
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-rs $rsf
__tcg_conv $pj/-rs/s.jsonl $rsf now -
set -l rsl (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$rsl" /dev/null >/dev/null 2>&1 &
set -l rspids (jobs -p)
__tcg_client_on $rsl >/dev/null
__tcg_ready "=$rsl:" '*d detach*'
for i in (seq 6)
    __tcg_screen_has "=$rsl:" "*$__tcz_landing_frame_glyphs[5] rl*" 5; and break
    command tmux -L $sock send-keys -t "=$rsl:" j
end
set -l rsn1 (command tmux -L $sock list-sessions | count)
command tmux -L $sock send-keys -t "=$rsl:" r
sleep 1
set -l rsn2 (command tmux -L $sock list-sessions | count)
set -l rson1 (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
t "app: r on a live row does nothing" "$rsl $rsn1" "$rson1 $rsn2"
# k wraps from rl to the inactive row, and Enter opens it with the pointer on the project.
command tmux -L $sock send-keys -t "=$rsl:" k
__tcg_screen_has "=$rsl:" "*$__tcz_landing_frame_glyphs[5] ▸ inactive (1)*" 20 >/dev/null
command tmux -L $sock send-keys -t "=$rsl:" Enter
__tcg_screen_has "=$rsl:" "*$__tcz_landing_frame_glyphs[5] tcz-rs-proj-$fish_pid*" 30 >/dev/null
# The commands for Enter and r, set under the open page: the next refresh shows them.
set -l rsset (__tcg_screen_has "=$rsl:" '*⏎ claude --continue*' 10; and echo 1; or echo 0)
command tmux -L $sock set -g @tmux_lives_continue '~/bin/mycc $HOME' \; set -g @tmux_lives_resume '~/bin/mycr $HOME'
set -a rsset (__tcg_screen_has "=$rsl:" '*⏎ ~/bin/mycc $HOME*' 60; and echo 1; or echo 0) (__tcg_screen_has "=$rsl:" '* r ~/bin/mycr $HOME*' 1; and echo 1; or echo 0)
t "app: a project's preview names what Enter and r type, settings changed under the open page included, as they were written" "1 1 1" "$rsset"
command tmux -L $sock send-keys -t "=$rsl:" r
set -l rson ''
for i in (seq 30)
    set rson (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    test -n "$rson"; and test "$rson" != "$rsl"; and break
    sleep 0.1
end
set -l rscwd (command tmux -L $sock display-message -p -t "=$rson:" '#{pane_current_path}' 2>/dev/null)
set -l rstyped (__tcg_screen_has "=$rson:" '*~/bin/mycr $HOME*' 30; and echo 1; or echo 0)
t "app: r on a project starts the resume command in its folder" "$rsf 1" "$rscwd $rstyped"
for p in $rspids; kill $p 2>/dev/null; end
rm -rf $pj $tmux_lives_project_cache $rsf
cleanup

# --- landing fix round 1: x closes a session the landing way ---
# Its other tab lands on a landing session instead of being detached.
fresh_server
__tcg_wiring $lcat
command tmux -L $sock new-session -d -s vx -c /tmp
set -l xl (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$xl" /dev/null >/dev/null 2>&1 &
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =vx" /dev/null >/dev/null 2>&1 &
set -l xpids (jobs -p)
__tcg_client_on $xl >/dev/null
set -l xB (__tcg_client_on vx)
__tcg_ready "=$xl:" '*d detach*'
for i in (seq 6)
    __tcg_screen_has "=$xl:" "*$__tcz_landing_frame_glyphs[5] vx*" 5; and break
    command tmux -L $sock send-keys -t "=$xl:" j
end
command tmux -L $sock send-keys -t "=$xl:" x
__tcg_screen_has "=$xl:" '*kill vx ?*' 30 >/dev/null
command tmux -L $sock send-keys -t "=$xl:" y
set -l xBon ''
for i in (seq 30)
    set xBon (command tmux -L $sock list-clients -F '#{client_name} #{session_name}' | string match -- "$xB *" | string split -f2 ' ')
    string match -q '_landing-*' -- "$xBon"; and test "$xBon" != "$xl"; and break
    sleep 0.1
end
set -l xgone (command tmux -L $sock has-session -t =vx 2>/dev/null; and echo 0; or echo 1)
set -l xBland (string match -q '_landing-*' -- "$xBon"; and test "$xBon" != "$xl"; and echo 1; or echo 0)
t "app: x then y moves the killed session's tab to its own landing session" "1 1" "$xBland $xgone"
for p in $xpids; kill $p 2>/dev/null; end
cleanup

# --- landing fix round 1: several tabs on one landing session ---
# The most recently attached tab is the one served; the landing session goes
# only when no tab is left on it. Tabs attach 1.2 s apart (client_activity has
# 1 s resolution): A oldest, C newest.
fresh_server
set -l tl (__tcz_landing_new)
set -l tlnames
for who in A B C
    test $who = A; or sleep 1.2
    sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$tl" /dev/null >/dev/null 2>&1 &
    set -l c ''
    for i in (seq 25)
        for n in (command tmux -L $sock list-clients -t "=$tl" -F '#{client_name}')
            contains -- $n $tlnames; or begin; set c $n; break; end
        end
        test -n "$c"; and break
        sleep 0.2
    end
    set -a tlnames $c
end
set -l tlpids (jobs -p)
set -l tlA $tlnames[1]; set -l tlB $tlnames[2]; set -l tlC $tlnames[3]
__tcg_screen_has "=$tl:" '*d detach*' 80 >/dev/null
command tmux -L $sock send-keys -t "=$tl:" d
set -l onC x
for i in (seq 30)
    set onC (__tcg_on $tlC)
    test -z "$onC"; and break
    sleep 0.1
end
set -l onA (__tcg_on $tlA); set -l onB (__tcg_on $tlB)
t "app: d with other tabs present detaches only the newest and keeps the landing" " $tl $tl" "$onC $onA $onB"
command tmux -L $sock send-keys -t "=$tl:" Enter
for i in (seq 30)
    set onB (__tcg_on $tlB)
    test "$onB" = 0; and break
    sleep 0.1
end
set onA (__tcg_on $tlA)
t "app: Enter with another tab present moves only the newest and keeps the landing" "0 $tl" "$onB $onA"
command tmux -L $sock send-keys -t "=$tl:" d
set -l tlgone 0
for i in (seq 30)
    command tmux -L $sock has-session -t "=$tl" 2>/dev/null; or begin; set tlgone 1; break; end
    sleep 0.1
end
set onA (__tcg_on $tlA)
t "app: once the last tab leaves, the landing session goes" "1 " "$tlgone $onA"
for p in $tlpids; kill $p 2>/dev/null; end
cleanup

# --- landing fix round 1: held keys and page keys ---
# A burst of j moves one row (the rest is discarded); a non-move key read past
# the burst still acts; PgDn/PgUp move by pages.
fresh_server
for n in s1 s2 s3 s4 s5
    command tmux -L $sock new-session -d -s $n -c /tmp
end
command tmux -L $sock kill-session -t =0
set -l hk (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$hk" /dev/null >/dev/null 2>&1 &
set -l hkpids (jobs -p)
__tcg_client_on $hk >/dev/null
__tcg_ready "=$hk:" "*$__tcz_landing_frame_glyphs[5] s1*"
command tmux -L $sock send-keys -t "=$hk:" j j j j
set -l hk1 (__tcg_screen_has "=$hk:" "*$__tcz_landing_frame_glyphs[5] s2*" 20; and echo 1; or echo 0)
sleep 0.5
set -l hk1b (__tcg_screen_has "=$hk:" "*$__tcz_landing_frame_glyphs[5] s2*" 1; and echo 1; or echo 0)
t "app: a burst of j moves exactly one row" "1 1" "$hk1 $hk1b"
command tmux -L $sock send-keys -t "=$hk:" NPage
set -l hk2 (__tcg_screen_has "=$hk:" "*$__tcz_landing_frame_glyphs[5] s5*" 20; and echo 1; or echo 0)
command tmux -L $sock send-keys -t "=$hk:" PPage
set -l hk3 (__tcg_screen_has "=$hk:" "*$__tcz_landing_frame_glyphs[5] s1*" 20; and echo 1; or echo 0)
t "app: PgDn and PgUp move by pages" "1 1" "$hk2 $hk3"
command tmux -L $sock send-keys -t "=$hk:" j Enter
set -l hkon ''
for i in (seq 30)
    set hkon (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    test "$hkon" = s2; and break
    sleep 0.1
end
t "app: a key read past a move burst still acts (j then Enter opens s2)" s2 "$hkon"
for p in $hkpids; kill $p 2>/dev/null; end
cleanup

# --- chooser v2: which projects count as running (the busy check) ---
# Projects go to the model directly (-- rows), opened so they are listed; the claude panes run the suite's fake claude.
fresh_server
set -l bz /tmp/tcz-bz-$fish_pid
rm -rf $bz
mkdir -p $bz/nonrepo/api/.git $bz/nonrepo/api/src $bz/repo/.git/worktrees/w $bz/repo/vendor/lib/.git $bz/w/src $bz/quiet
printf 'gitdir: %s/repo/.git/worktrees/w\n' $bz > $bz/w/.git
command tmux -L $sock new-session -d -s bz1 -c $bz/nonrepo/api/src "$shimdir/claude --enable-auto-mode"
command tmux -L $sock new-session -d -s bz2 -c $bz/w/src "$shimdir/claude --enable-auto-mode"
sleep 0.5
set -l bznow (date +%s)
set -l bzm (__tcz_landing_model x --open -- (printf '%s\t%s' $bz/nonrepo $bznow) (printf '%s\t%s' $bz/repo $bznow) (printf '%s\t%s' $bz/quiet $bznow))
set -l bznr (string match -q -- "$bz/nonrepo"\t'*' $bzm; and echo listed; or echo hidden)
set -l bzwt (string match -q -- "$bz/repo"\t'*' $bzm; and echo listed; or echo hidden)
set -l bzq (string match -q -- "$bz/quiet"\t'*' $bzm; and echo listed; or echo hidden)
t "busy: a project that is no git repo runs when claude works anywhere below it (its api/ is a repo of its own)" "hidden listed" "$bznr $bzq"
t "busy: a repo runs when claude works in a linked worktree of it" "hidden listed" "$bzwt $bzq"
command tmux -L $sock kill-session -t =bz2
command tmux -L $sock new-session -d -s bz3 -c $bz/repo/vendor/lib "$shimdir/claude --enable-auto-mode"
sleep 0.5
set -l bzm2 (__tcz_landing_model x --open -- (printf '%s\t%s' $bz/repo $bznow))
set -l bzrepo (string match -q -- "$bz/repo"\t'*' $bzm2; and echo listed; or echo hidden)
t "busy (non-regression): a claude in a repo nested inside a repo project leaves that project listed" listed "$bzrepo"
rm -rf $bz
cleanup

# --- chooser v2: a claude below a $HOME dotfiles repo marks nothing else busy ---
fresh_server
set -l bh /tmp/tcz-bh-$fish_pid
mkdir -p $bh/.git $bh/sub $bh/proj
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-proj
__tcg_conv $pj/-proj/s.jsonl $bh/proj now -
command tmux -L $sock new-session -d -s bhc -c $bh/sub "$shimdir/claude --enable-auto-mode"
sleep 0.5
set -l bhm
begin
    set -lx HOME $bh
    set bhm (__tcz_landing_model x --open)
end
set -l bhlisted (string match -q -- $bh/proj\t'*' $bhm; and echo listed; or echo hidden)
t "model (non-regression): a claude below a \$HOME dotfiles repo leaves a project beside it listed" listed "$bhlisted"
rm -rf $pj $tmux_lives_project_cache $bh
cleanup

# --- landing fix round 1: discovery sweeps its own stray temp files ---
set -l pj $tmux_lives_claude_projects_dir
rm -rf $pj; rm -f $tmux_lives_project_cache
mkdir -p $pj/-t /tmp/tcz-tmp-proj-$fish_pid
__tcg_conv $pj/-t/s.jsonl /tmp/tcz-tmp-proj-$fish_pid now -
touch $tmux_lives_project_cache.AbC123 $tmux_lives_project_cache.keep
__tcz_claude_projects >/dev/null
set -l tstray (test -e $tmux_lives_project_cache.AbC123; and echo kept; or echo swept)
set -l tkeep (test -e $tmux_lives_project_cache.keep; and echo kept; or echo swept)
set -l tcache (test -e $tmux_lives_project_cache; and echo written; or echo missing)
t "projects: a write sweeps this cache's own stray temps and nothing else" "swept kept written" "$tstray $tkeep $tcache"
rm -rf $pj $tmux_lives_project_cache $tmux_lives_project_cache.keep $tmux_lives_project_cache.AbC123 /tmp/tcz-tmp-proj-$fish_pid

# --- final fix I-1: a rename between a pane's death and its pane-died handler ---
# A dead pane (remain-on-exit) reports an empty path, so a tick in the
# handler's latency used to rename its session to gen-N; the handler, given
# the old name by the hook, then missed and left the pane dead forever.
function __tcg_pane_dead --argument-names pane --description 'poll (≤ 3 s) until <pane> reports dead'
    for i in (seq 30)
        set -l d (command tmux -L $sock display-message -p -t $pane '#{pane_dead}' 2>/dev/null)
        test "$d" = 1; and return 0
        sleep 0.1
    end
    return 1
end
set -l rcroot /tmp/tcz-rc-$fish_pid
mkdir -p $rcroot/racer $rcroot/moved

# The reviewer's repro: pane dies, a categorize pass runs, then the handler.
fresh_server
command tmux -L $sock set -g remain-on-exit on
command tmux -L $sock new-session -d -s racer -c $rcroot/racer 'sleep 600'
command tmux -L $sock set-option -t '=racer:' @tmux_auto_name racer
set -l rcpane (command tmux -L $sock list-panes -t '=racer:' -F '#{pane_id}')
set -l rcpid (command tmux -L $sock list-panes -t '=racer:' -F '#{pane_pid}')
kill $rcpid
set -l rcdead (__tcg_pane_dead $rcpane; and echo 1; or echo 0)
fish --no-config $lcat categorize >/dev/null 2>&1
fish --no-config $lcat pane-died $rcpane racer
set -l rcleft (command tmux -L $sock list-panes -a -F '#{session_name} #{pane_dead}' 2>/dev/null | string match '* 1')
t "I-1: categorize then pane-died leaves no dead pane behind" "1 " "$rcdead $rcleft"
cleanup

# categorize alone: a dead active pane is a closing session, not a project-less one.
# Control: an owned, misnamed session with a live pane IS renamed in the same pass.
fresh_server
command tmux -L $sock set -g remain-on-exit on
command tmux -L $sock new-session -d -s racer -c $rcroot/racer 'sleep 600'
command tmux -L $sock set-option -t '=racer:' @tmux_auto_name racer
command tmux -L $sock new-session -d -s wrongname -c $rcroot/moved
command tmux -L $sock set-option -t '=wrongname:' @tmux_auto_name wrongname
set -l rc2pane (command tmux -L $sock list-panes -t '=racer:' -F '#{pane_id}')
kill (command tmux -L $sock list-panes -t '=racer:' -F '#{pane_pid}')
__tcg_pane_dead $rc2pane >/dev/null
__tcz_categorize
set -l rc2names (command tmux -L $sock list-sessions -F '#{session_name}' 2>/dev/null)
set -l rc2kept (contains -- racer $rc2names; and echo kept; or echo renamed)
set -l rc2ctl (contains -- moved $rc2names; and echo renamed; or echo stuck)
t "I-1: categorize skips a session whose active pane is dead (control renamed)" "kept renamed" "$rc2kept $rc2ctl"
cleanup

# pane-died after a rename, with a real client: resolves the session from the pane.
fresh_server
command tmux -L $sock set -g remain-on-exit on
command tmux -L $sock new-session -d -s racer -x 80 -y 24 -c /tmp 'sleep 600'
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =racer" /dev/null >/dev/null 2>&1 &
set -l rc3pids (jobs -p)
set -l rc3cl (__tcg_client_on racer)
sleep 0.5
set -l rc3pane (command tmux -L $sock list-panes -t '=racer:' -F '#{pane_id}')
kill (command tmux -L $sock list-panes -t '=racer:' -F '#{pane_pid}')
__tcg_pane_dead $rc3pane >/dev/null
command tmux -L $sock rename-session -t =racer gen-7
fish --no-config $lcat pane-died $rc3pane racer
set -l rc3on ''
for i in (seq 30)
    set rc3on (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    string match -q '_landing-*' -- "$rc3on"; and break
    sleep 0.1
end
set -l rc3gone (command tmux -L $sock has-session -t =gen-7 2>/dev/null; and echo 0; or echo 1)
t "I-1: pane-died after a rename lands the client and kills the renamed session" "1 1 1" (test -n "$rc3cl"; and echo 1; or echo 0)" "(string match -q '_landing-*' -- "$rc3on"; and echo 1; or echo 0)" $rc3gone"
for p in $rc3pids; kill $p 2>/dev/null; end
cleanup

# A dying split after a rename: only that pane goes (it used to fall into the close path and miss).
fresh_server
command tmux -L $sock set -g remain-on-exit on
command tmux -L $sock new-session -d -s racer -c /tmp
command tmux -L $sock split-window -t '=racer:' 'sleep 600'
set -l rc4 (command tmux -L $sock list-panes -t '=racer:' -F '#{pane_id} #{pane_pid} #{pane_start_command}' | string match '*sleep*' | string split ' ')
kill $rc4[2]
__tcg_pane_dead $rc4[1] >/dev/null
command tmux -L $sock rename-session -t =racer gen-8
fish --no-config $lcat pane-died $rc4[1] racer
set -l rc4panes (command tmux -L $sock list-panes -t '=gen-8:' -F '#{pane_dead}' 2>/dev/null | string join ,)
t "I-1: a dying split after a rename: the session keeps its one live pane" 0 "$rc4panes"
cleanup
rm -rf $rcroot
functions -e __tcg_pane_dead

# --- final fix M-5: evict checks for a client before making a session ---
fresh_server
set -l ev2 (__tcz_landing_new)
command tmux -L $sock split-window -t "=$ev2:"
set -l ev2pane (command tmux -L $sock list-panes -t "=$ev2:" -F '#{pane_id}' | tail -1)
fish --no-config $lcat landing-evict $ev2pane $ev2
set -l ev2count (command tmux -L $sock list-panes -t "=$ev2:" | count)
set -l ev2gen (command tmux -L $sock list-sessions -F '#{session_name}' | string match 'gen-*')
t "M-5: a clientless evict drops the pane and leaves no gen-N" "1 " "$ev2count $ev2gen"
cleanup
fresh_server
set -l ev3 (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$ev3" /dev/null >/dev/null 2>&1 &
set -l ev3pids (jobs -p)
__tcg_client_on $ev3 >/dev/null
command tmux -L $sock split-window -t "=$ev3:"
set -l ev3pane (command tmux -L $sock list-panes -t "=$ev3:" -F '#{pane_id}' | tail -1)
fish --no-config $lcat landing-evict $ev3pane $ev3
set -l ev3on (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
set -l ev3count (command tmux -L $sock list-panes -t "=$ev3:" | count)
t "M-5 (non-regression): evict with a client moves it to a gen-N and drops the pane" "1 1" (string match -q 'gen-*' -- "$ev3on"; and echo 1; or echo 0)" $ev3count"
for p in $ev3pids; kill $p 2>/dev/null; end
cleanup

# --- final fix M-7: stderr from the app loop never reaches its screen ---
# The diff painter never repaints an unchanged row, so error text would stay.
# Trigger: a `sort` first on the app's PATH that writes to stderr inside a pane (every refresh sorts).
fresh_server
set -l m7bin /tmp/tcz-m7-bin-$fish_pid
rm -rf $m7bin; mkdir -p $m7bin
printf '#!/bin/sh\nif [ -n "$TMUX_PANE" ]; then touch %s/ran; echo "M7 stderr from the app loop" >&2; fi\nexec /usr/bin/sort "$@"\n' $m7bin > $m7bin/sort
chmod +x $m7bin/sort
set -l m7
begin
    set -lx PATH $m7bin $PATH         # tmux gives a new pane the PATH of the client that created it
    set m7 (__tcz_landing_new)
end
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$m7" /dev/null >/dev/null 2>&1 &
set -l m7pids (jobs -p)
__tcg_client_on $m7 >/dev/null
__tcg_ready "=$m7:" '*d detach*'
sleep 3.5                             # past one idle refresh: the first paint covers the first pass's text
set -l m7ran (test -e $m7bin/ran; and echo 1; or echo 0)
set -l m7err (command tmux -L $sock capture-pane -p -t "=$m7:" | string match -e 'M7 stderr' | count)
t "M-7: a failing command in the app loop leaves no text on its screen" "1 0" "$m7ran $m7err"
for p in $m7pids; kill $p 2>/dev/null; end
rm -rf $m7bin
cleanup

# --- final fix: held arrow keys (the ESC path) drain too ---
# readkey's CSI branch leaves the tty blocking, so the drain must re-arm the
# zero timeout every read or the app blocks after the burst.
fresh_server
for n in s1 s2 s3 s4 s5
    command tmux -L $sock new-session -d -s $n -c /tmp
end
command tmux -L $sock kill-session -t =0
set -l ha (__tcz_landing_new)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$ha" /dev/null >/dev/null 2>&1 &
set -l hapids (jobs -p)
__tcg_client_on $ha >/dev/null
__tcg_ready "=$ha:" "*$__tcz_landing_frame_glyphs[5] s1*"
command tmux -L $sock send-keys -t "=$ha:" Down Down Down Down
set -l ha1 (__tcg_screen_has "=$ha:" "*$__tcz_landing_frame_glyphs[5] s2*" 20; and echo 1; or echo 0)
sleep 0.5
set -l ha1b (__tcg_screen_has "=$ha:" "*$__tcz_landing_frame_glyphs[5] s2*" 1; and echo 1; or echo 0)
t "app: a burst of Down (the ESC path) moves exactly one row" "1 1" "$ha1 $ha1b"
command tmux -L $sock new-session -d -s zz -c /tmp
set -l ha2 (__tcg_screen_has "=$ha:" '*│ zz*' 50; and echo 1; or echo 0)
t "app: ... and the next idle refresh still arrives" 1 "$ha2"
for p in $hapids; kill $p 2>/dev/null; end
cleanup

# --- chooser v2: a held arrow repaints the list only; the preview catches up once input is quiet ---
# 80 sessions whose panes each print MARK-<name>; the app records a timestamp per capture-pane call.
# Down is sent every ~20 ms, like key autorepeat. The rate line is the before/after measurement.
fresh_server
for i in (seq -w 1 80)
    command tmux -L $sock new-session -d -s h$i -c /tmp sh -c "printf 'MARK-h$i\n'; exec sleep 600"
end
command tmux -L $sock kill-session -t =0
set -l hrec /tmp/tcz-hrec-$fish_pid
set -l hsz /tmp/tcz-hsz-$fish_pid
rm -f $hrec $hsz
set -l hcmd "set -g tmux_categorize_test 1; source $lcat; function tmux; contains -- capture-pane \$argv; and date +%s%3N >> $hrec; command tmux \$argv; end; function stty; contains -- size \$argv; and date +%s%3N >> $hsz; command stty \$argv; end; __tcz_landing"
command tmux -L $sock new-session -d -s _landing-5 -c $HOME fish --no-config -c "$hcmd"
sleep 40 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =_landing-5" /dev/null >/dev/null 2>&1 &
set -l hpids (jobs -p)
__tcg_client_on _landing-5 >/dev/null
__tcg_ready "=_landing-5:" "*$__tcz_landing_frame_glyphs[5] h01*"
set -l ht0 (date +%s%3N)
for i in (seq 60)
    command tmux -L $sock send-keys -t "=_landing-5:" Down
    sleep 0.02
end
set -l ht1 (date +%s%3N)
sleep 1
set -l hsel (command tmux -L $sock capture-pane -p -t "=_landing-5:" | string match -rg "$__tcz_landing_frame_glyphs[5] (h[0-9]+)")
set -l hshown (__tcg_screen_has "=_landing-5:" "*MARK-$hsel*" 20; and echo 1; or echo 0)
set -l hduring 0; set -l hafter 0
for ts in (cat $hrec 2>/dev/null)
    test $ts -ge $ht0; or continue
    if test $ts -le $ht1
        set hduring (math $hduring + 1)
    else
        set hafter (math $hafter + 1)
    end
end
set -l hsteps (math (string replace h '' -- "$hsel") - 1)
echo "# hold: $hsteps rows in "(math $ht1 - $ht0)" ms = "(math --scale 1 "$hsteps * 1000 / ($ht1 - $ht0)")" rows/s; captures during the hold $hduring, after $hafter"
set -l hquiet (test $hduring -le 2; and echo 1; or echo 0)
set -l hcaught (test $hafter -ge 1; and echo 1; or echo 0)
t "app: holding Down captures no preview until input is quiet (2 stragglers allowed), then captures" "1 1" "$hquiet $hcaught"
set -l hsized 0; set -l hsizes (cat $hsz 2>/dev/null)
for ts in $hsizes; test $ts -ge $ht0; and test $ts -le $ht1; and set hsized (math $hsized + 1); end
t "app: ... nor does it ask for the page's size then (2 stragglers allowed)" "1 1" "$(test (count $hsizes) -gt 0; and echo 1; or echo 0) $(test $hsized -le 2; and echo 1; or echo 0)"
set -l hselok (string match -qr '^h[0-9]+$' -- "$hsel"; and echo 1; or echo 0)
t "app (non-regression): after release the preview shows the row the pointer is on" "1 1" "$hselok $hshown"
for p in $hpids; kill $p 2>/dev/null; end
cleanup
rm -f $hrec $hsz

# --- typeahead: typed-ahead or pasted text never acts in the chooser ---
# ShellFish types `cd "<dir>"` + Enter into every new tab; the app read it as keys and `d` detached the tab.
# - bytes go in through the client's keyboard (send-keys would skip the client): a FIFO held open read-write, so EOF never comes
# - the client starts on a plain session and moves onto a new landing in one tmux call, as commandeer does
function __tcg_kbd_client --argument-names fifo name --description 'background a pty client attached to =<name> whose keyboard is the FIFO <fifo>'
    rm -f $fifo; mkfifo $fifo
    bash -c 'exec 3<>"$1"; exec env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$2" /dev/null <&3 >/dev/null 2>&1' _ $fifo $name &
end
function __tcg_type --argument-names fifo text --description 'type <text> (printf escapes) on the keyboard <fifo>; opened read-write, so it never blocks once the client is gone'
    printf $text | bash -c 'exec 4<>"$1"; exec cat >&4' _ $fifo
end
function __tcg_where --argument-names landing --description '"<the client'"'"'s session> <1 if =landing exists, else 0>"'
    set -l on (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    set -l alive 0
    command tmux -L $sock has-session -t "=$landing" 2>/dev/null; and set alive 1
    echo "$on $alive"
end
function __tcg_room --argument-names fifo --description 'a fresh server with s1..s5 (each pane prints MARK-<name>) and a keyboard client on s1'
    fresh_server
    for n in s1 s2 s3 s4 s5
        command tmux -L $sock new-session -d -s $n -c /tmp sh -c "printf 'MARK-$n\n'; exec sleep 600"
    end
    command tmux -L $sock kill-session -t =0
    __tcg_kbd_client $fifo s1
end
function __tcg_left --argument-names landing tries --description 'poll (0.1 s steps) until =<landing> is gone; print __tcg_where'
    for i in (seq $tries)
        command tmux -L $sock has-session -t "=$landing" 2>/dev/null; or break
        sleep 0.1
    end
    __tcg_where $landing
end
function __tcg_at --argument-names landing --description 'the session the landing pointer is on'
    command tmux -L $sock capture-pane -p -t "=$landing:" | string match -rg "$__tcz_landing_frame_glyphs[5] (s[0-9])"
end
set -l tyk /tmp/tcz-tyk-$fish_pid

# The reproduction: after the settle window, one burst `cd "/Users/x"` + CR.
fresh_server
__tcg_kbd_client $tyk 0
set -l typids (jobs -p)
set -l tya (__tcz_landing_new (__tcg_client_on 0))
__tcg_ready "=$tya:" '*d detach*'
__tcg_type $tyk 'cd "/Users/x"\r'
sleep 2
set -l tyaw (__tcg_where $tya)
t "typeahead: ShellFish's cd \"<dir>\" + Enter, typed as one burst, leaves the tab on its landing" "$tya 1" "$tyaw"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# A burst whose last byte is Enter: the Enter is part of the burst, not a choice.
fresh_server
__tcg_kbd_client $tyk 0
set -l typids (jobs -p)
set -l tyb (__tcz_landing_new (__tcg_client_on 0))
__tcg_ready "=$tyb:" '*d detach*'
__tcg_type $tyk 'ab\r'
sleep 2
set -l tybw (__tcg_where $tyb)
t "typeahead: a burst ending in Enter (ab + CR) does not switch the tab" "$tyb 1" "$tybw"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# n is the one key that acts and leaves the landing: a burst that starts with it (npm run dev + CR) must not.
# The sessions listed are the landing and the fixture's own, so a gen-* count of 0 is not a dead server's.
fresh_server
__tcg_kbd_client $tyk 0
set -l typids (jobs -p)
set -l tyn (__tcz_landing_new (__tcg_client_on 0))
__tcg_ready "=$tyn:" '*d detach*'
__tcg_type $tyk 'npm run dev\r'
sleep 2
set -l tynw (__tcg_where $tyn)
set -l tynsess (command tmux -L $sock list-sessions -F '#{session_name}')
set -l tynall (count $tynsess)
set -l tyngen (string match -r -- '^gen-' $tynsess | count)
set -l tynup (__tcg_screen_has "=$tyn:" '*d detach*' 1; and echo 1; or echo 0)
t "typeahead: a burst starting with n (npm run dev + CR) starts no shell and leaves the tab on its running landing" "$tyn 1 2 0 1" "$tynw $tynall $tyngen $tynup"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# A move burst followed by text: the move steps once; the text read past it is a burst of its own, drained.
fresh_server
command tmux -L $sock new-session -d -s t2 -c /tmp
__tcg_kbd_client $tyk 0
set -l typids (jobs -p)
set -l tye (__tcz_landing_new (__tcg_client_on 0))
__tcg_ready "=$tye:" '*d detach*'
__tcg_type $tyk 'jcd\r'
sleep 2
set -l tyew (__tcg_where $tye)
set -l tyemoved (__tcg_screen_has "=$tye:" "*$__tcz_landing_frame_glyphs[5] t2*" 1; and echo 1; or echo 0)
t "typeahead: j then cd + CR in one burst moves one row and nothing else" "$tye 1 1" "$tyew $tyemoved"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# Keys waiting when the page is first drawn (an exit typed with one Enter too many): an Enter opens no row, since
# nobody had seen it; n still acts. They are typed while the app is starting.
for line in '\r\r' n
    __tcg_room $tyk
    set -l typids (jobs -p)
    set -l tyc (__tcz_landing_new (__tcg_client_on s1))
    __tcg_type $tyk $line
    set -l tyearly (__tcg_screen_has "=$tyc:" '*d detach*' 1; and echo 0; or echo 1)
    __tcg_screen_has "=$tyc:" '*d detach*' 80 >/dev/null
    sleep 0.6
    if test $line = n
        set -l tycw (__tcg_left $tyc 30)
        t "typeahead (non-regression): n typed before the first paint starts a shell" "1 gen-1 0" "$tyearly $tycw"
    else
        set -l tycw (__tcg_where $tyc)
        __tcg_type $tyk '\r'
        set -l tycw2 (__tcg_left $tyc 30)
        t "typeahead: two Enters typed before the first paint leave the tab on its landing; a lone one 0.6 s after it opens the selected row" "1 $tyc 1 s1 0" "$tyearly $tycw $tycw2"
    end
    for p in $typids; kill $p 2>/dev/null; end
    cleanup
end

# The settle window, the app's first second (t0 = the first paint): a key other than a move waits until 0.3 s pass
# with nothing behind it, then acts. Its own repeat is the same key.
for typ in 'a lone d' 'd twice, 0.15 s apart,' 'd twice in one write,'
    __tcg_room $tyk
    set -l typids (jobs -p)
    set -l tyc (__tcz_landing_new (__tcg_client_on s1))
    __tcg_screen_has "=$tyc:" '*d detach*' 80 >/dev/null
    sleep 0.3
    switch $typ
        case 'a lone d'; __tcg_type $tyk d
        case '*apart,'; __tcg_type $tyk d; sleep 0.15; __tcg_type $tyk d
        case '*write,'; __tcg_type $tyk dd
    end
    set -l tycw (__tcg_left $tyc 15)
    t "typeahead: $typ typed 0.3 s after the first paint detaches the tab within 1.5 s" " 0" "$tycw"
    for p in $typids; kill $p 2>/dev/null; end
    cleanup
end

# Text in chunks under 0.3 s apart is one burst, even with the d alone in its chunk.
__tcg_room $tyk
set -l typids (jobs -p)
set -l tyc (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$tyc:" '*d detach*' 80 >/dev/null
for chunk in c d ' "/Us' 'ers/x"' '\r'
    __tcg_type $tyk $chunk; sleep 0.15
end
sleep 1
set -l tycw (__tcg_where $tyc)
t "typeahead: cd \"<dir>\" + Enter in chunks 0.15 s apart in the settle window leaves the tab on its landing" "$tyc 1" "$tycw"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# A burst that ends in its Return is over, and the window with it: a lone Enter right after opens the row.
# d + CR: the Return is the key read past the d, so nothing is left to drain.
for line in 'cd "/Users/x"\r' 'd\r'
    __tcg_room $tyk
    set -l typids (jobs -p)
    set -l tyc (__tcz_landing_new (__tcg_client_on s1))
    __tcg_screen_has "=$tyc:" '*d detach*' 80 >/dev/null
    __tcg_type $tyk $line; sleep 0.6
    set -l tycw (__tcg_where $tyc)
    __tcg_type $tyk '\r'
    set -l tycw2 (__tcg_left $tyc 30)
    t "typeahead: $line in the settle window leaves the tab on its landing; the lone Enter 0.6 s later opens the selected row" "$tyc 1 s1 0" "$tycw $tycw2"
    for p in $typids; kill $p 2>/dev/null; end
    cleanup
end

# A burst that does not end in its Return -- one in the middle is not the end -- leaves the window open: the next
# lone Enter is that Return, dropped once.
for line in 'cd "/Users/x"' 'cd x\rfoo' 'd\rfoo'
    __tcg_room $tyk
    set -l typids (jobs -p)
    set -l tyc (__tcz_landing_new (__tcg_client_on s1))
    __tcg_screen_has "=$tyc:" '*d detach*' 80 >/dev/null
    __tcg_type $tyk $line; sleep 0.7
    __tcg_type $tyk '\r'; sleep 0.8
    set -l tycw (__tcg_where $tyc)
    __tcg_type $tyk '\r'
    set -l tycw2 (__tcg_left $tyc 30)
    t "typeahead: $line in the settle window, a lone Enter 0.7 s later: the tab is still on its landing" "$tyc 1" "$tycw"
    t "typeahead: ... and the next lone Enter opens the selected row" "s1 0" "$tycw2"
    for p in $typids; kill $p 2>/dev/null; end
    cleanup
end

# A quiet second ends the window, and an Enter still owed by a burst in it is forgotten.
__tcg_room $tyk
set -l typids (jobs -p)
set -l tyc (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$tyc:" '*d detach*' 80 >/dev/null
__tcg_type $tyk 'cd x'; sleep 2.5
set -l tycw (__tcg_where $tyc)
__tcg_type $tyk '\r'
set -l tycw2 (__tcg_left $tyc 30)
t "typeahead (non-regression): a burst in the settle window, then 2.5 s of quiet: the window is over and a lone Enter opens the selected row" "$tyc 1 s1 0" "$tycw $tycw2"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# A lone key with no meaning here does not end the window: the line in chunks 0.4 s apart, a lone c first, opens nothing.
__tcg_room $tyk
set -l typids (jobs -p)
set -l tyc (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$tyc:" '*d detach*' 80 >/dev/null
__tcg_type $tyk c; sleep 0.4
__tcg_type $tyk 'd "/Users/x"'; sleep 0.4
__tcg_type $tyk '\r'; sleep 1
set -l tycw (__tcg_where $tyc)
t "typeahead: c, d \"<dir>\" and Enter 0.4 s apart from the first paint leave the tab on its landing" "$tyc 1" "$tycw"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# Once the window is over a burst does not reopen it and owes no Enter. It is over after a quiet second, or with the
# first key that acts (x, its question answered n).
for first in '' x
    __tcg_room $tyk
    set -l typids (jobs -p)
    set -l tyc (__tcz_landing_new (__tcg_client_on s1))
    if test -z "$first"
        __tcg_ready "=$tyc:" '*d detach*'
    else
        __tcg_screen_has "=$tyc:" '*d detach*' 80 >/dev/null
        __tcg_type $tyk $first
        __tcg_screen_has "=$tyc:" '*kill s1 ?*' 30 >/dev/null
        __tcg_type $tyk n; sleep 0.3
    end
    __tcg_type $tyk ab; sleep 0.6
    set -l tycw (__tcg_where $tyc)
    __tcg_type $tyk '\r'
    set -l tycw2 (__tcg_left $tyc 30)
    set -l how "a quiet second"; test -n "$first"; and set how "the first key that acts"
    t "typeahead: a burst after the settle window ($how ended it), then a lone Enter 0.6 s later: the selected row opens" "$tyc 1 s1 0" "$tycw $tycw2"
    for p in $typids; kill $p 2>/dev/null; end
    cleanup
end

# Moves act in the settle window at once (one step per frame). t0 = the first paint.
# Tapped: Down at +0.1 s and +0.35 s moves the pointer two rows.
__tcg_room $tyk
set -l typids (jobs -p)
set -l tys (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$tys:" "*$__tcz_landing_frame_glyphs[5] s1*" 80 >/dev/null
sleep 0.1
__tcg_type $tyk '\e[B'; sleep 0.25
__tcg_type $tyk '\e[B'
set -l tysat (__tcg_screen_has "=$tys:" "*$__tcz_landing_frame_glyphs[5] s3*" 8; and echo 1; or echo 0)
t "typeahead: tapped Down in the settle window moves the pointer two rows" 1 "$tysat"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# Held: Down every ~33 ms from +0.1 s; the pointer is seen off s1 by the 12th key, with the run still going.
# Moves wrap, so one sample could find it back on s1: each key is watched until it is seen off s1.
__tcg_room $tyk
set -l typids (jobs -p)
set -l tys (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$tys:" "*$__tcz_landing_frame_glyphs[5] s1*" 80 >/dev/null
sleep 0.1
set -l tysheld ''
for i in (seq 24)
    __tcg_type $tyk '\e[B'; sleep 0.033
    if test $i -le 12; and test -z "$tysheld"
        set -l at (__tcg_at $tys)
        string match -qr '^s[2-5]$' -- "$at"; and set tysheld $at
    end
end
t "typeahead: a held Down in the settle window moves the pointer while it is held (seen on s2..s5 by key 12)" 1 (string match -qr '^s[2-5]$' -- "$tysheld"; and echo 1; or echo 0)
for p in $typids; kill $p 2>/dev/null; end
cleanup

# A lone Enter after a move in the window acts: Down at +0.1 s, CR at +0.5 s.
__tcg_room $tyk
set -l typids (jobs -p)
set -l tys (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$tys:" "*$__tcz_landing_frame_glyphs[5] s1*" 80 >/dev/null
sleep 0.1
__tcg_type $tyk '\e[B'; sleep 0.4
__tcg_type $tyk '\r'
set -l tysw (__tcg_left $tys 30)
t "typeahead: Down, then a lone Enter at +0.5 s, opens s2 in the settle window" "s2 0" "$tysw"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# A move does not end the window: a d at +0.5 s still waits, and the text 0.15 s behind it makes it text.
__tcg_room $tyk
set -l typids (jobs -p)
set -l tys (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$tys:" "*$__tcz_landing_frame_glyphs[5] s1*" 80 >/dev/null
sleep 0.1
__tcg_type $tyk '\e[B'; sleep 0.4
__tcg_type $tyk d; sleep 0.15
__tcg_type $tyk 'x\r'; sleep 1
set -l tysw (__tcg_where $tys)
set -l tysp (__tcg_at $tys)
t "typeahead: a move in the settle window does not end it: d at +0.5 s with text 0.15 s behind it is drained, the pointer stays on s2" "$tys 1 s2" "$tysw $tysp"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# The preview follows a move in the window ~0.2 s after input goes quiet, not after the window's own second.
__tcg_room $tyk
set -l typids (jobs -p)
set -l tys (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$tys:" "*$__tcz_landing_frame_glyphs[5] s1*" 80 >/dev/null
sleep 0.1
set -l tyspre (__tcg_screen_has "=$tys:" '*MARK-s2*' 1; and echo 1; or echo 0)
__tcg_type $tyk '\e[B'
set -l tysprev (__tcg_screen_has "=$tys:" '*MARK-s2*' 7; and echo 1; or echo 0)
t "typeahead: after a move in the settle window the moved-to pane shows in the preview within 0.7 s (it was not there before)" "0 1" "$tyspre $tysprev"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# Text typed 5 ms a byte after the settle window, three times: its d is often read alone, and only the second look at the
# terminal sees that more follows.
fresh_server
__tcg_kbd_client $tyk 0
set -l typids (jobs -p)
set -l tyc (__tcz_landing_new (__tcg_client_on 0))
__tcg_ready "=$tyc:" '*d detach*'
for i in 1 2 3
    bash -c 'exec 4<>"$1" 5<> <(:); for c in c d " " "\"" / x "\""; do printf %s "$c" >&4; read -t 0.005 -u 5; done' _ $tyk
    sleep 0.8
end
set -l tycw (__tcg_where $tyc)
t "typeahead: cd \"/x\" typed 5 ms a byte after the settle window leaves the tab on its landing" "$tyc 1" "$tycw"
for p in $typids; kill $p 2>/dev/null; end
cleanup
# Non-regression: a lone d typed after the settle window detaches.
fresh_server
__tcg_kbd_client $tyk 0
set -l typids (jobs -p)
set -l tyd (__tcz_landing_new (__tcg_client_on 0))
__tcg_ready "=$tyd:" '*d detach*'
__tcg_type $tyk d
__tcg_wait_detached
set -l tydw (__tcg_where $tyd)
t "typeahead (non-regression): a lone d typed on the keyboard detaches the tab and removes its landing" " 0" "$tydw"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# A burst whose Enter straggles in 50 ms behind the text is still one burst.
fresh_server
__tcg_kbd_client $tyk 0
set -l typids (jobs -p)
set -l tyf (__tcz_landing_new (__tcg_client_on 0))
__tcg_ready "=$tyf:" '*d detach*'
__tcg_type $tyk 'cd "/Users/x"'; sleep 0.05; __tcg_type $tyk '\r'
sleep 2
set -l tyfw (__tcg_where $tyf)
t "typeahead: cd \"<dir>\" with its Enter 50 ms behind leaves the tab on its landing" "$tyf 1" "$tyfw"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# CR LF is one Return, not a burst: it opens the selected row.
fresh_server
__tcg_kbd_client $tyk 0
set -l typids (jobs -p)
set -l tyg (__tcz_landing_new (__tcg_client_on 0))
__tcg_ready "=$tyg:" '*d detach*'
__tcg_type $tyk '\r\n'
for i in (seq 30)
    set -l on (command tmux -L $sock list-clients -F '#{session_name}' 2>/dev/null)
    test "$on" = 0; and break
    sleep 0.1
end
set -l tygw (__tcg_where $tyg)
t "typeahead: CR LF is one Enter: the tab moves to the selected row and its landing goes" "0 0" "$tygw"
for p in $typids; kill $p 2>/dev/null; end
cleanup

# --- search: Space, then the text; the pointer goes to the closest match ---
function __tcg_finds --argument-names session want --description 'poll (≤ 3 s) until =<session> shows <want>: "<search text and count>|<the name under the pointer>", - for no search open; print what it shows'
    set -l got
    for i in (seq 30)
        set -l scr (command tmux -L $sock capture-pane -p -t "=$session:" 2>/dev/null)
        set -l find (string match -rg '^ [A-Z]+ +search (.*?) +(?:⏎ open|esc cancel)' -- "$scr[2]" | string replace -r '   ' ' ')
        set -l on (string match -rg '^'"$__tcz_landing_frame_glyphs[5]"' (.*?) +(?:\[|│)' -- $scr)
        test -n "$find"; or set find (string match -q '*esc cancel*' -- "$scr[2]"; and echo open; or echo -)
        set got "$find|$on"
        test "$got" = "$want"; and break
        sleep 0.1
    end
    echo "$got"
end
function __tcg_findroom --argument-names fifo --description 'a keyboard room (__tcg_room) with the sessions apex and zeta too, and two idle projects: quokka, and quagga, whose last turn is 30 days old'
    set -l pj $tmux_lives_claude_projects_dir
    rm -rf $pj $__tcg_fdir; rm -f $tmux_lives_project_cache
    mkdir -p $pj/-k $pj/-g $__tcg_fdir/quokka $__tcg_fdir/quagga
    __tcg_conv $pj/-k/s.jsonl $__tcg_fdir/quokka '65 minutes ago'
    __tcg_conv $pj/-g/s.jsonl $__tcg_fdir/quagga '30 days ago'
    __tcg_room $fifo
    command tmux -L $sock new-session -d -s apex -c /tmp sh
    command tmux -L $sock new-session -d -s zeta -c /tmp sh
end
set -g __tcg_fdir /tmp/tcz-find-$fish_pid

# In the first second Space opens the search at once: text 0.15 s behind it would make any other key a burst.
__tcg_findroom $tyk
set -l fipids (jobs -p)
set -l fi (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$fi:" '*d detach*' 80 >/dev/null
sleep 0.2
__tcg_type $tyk ' '; sleep 0.15; __tcg_type $tyk ze
set -l fi1 (__tcg_finds $fi 'ze 1 of 1|zeta')
__tcg_type $tyk '\r'
set -l fi1w (__tcg_left $fi 30)
t "search: Space at +0.2 s, then ze, puts the pointer on zeta; Return opens it" "ze 1 of 1|zeta zeta 0" "$fi1 $fi1w"
for p in $fipids; kill $p 2>/dev/null; end
cleanup

# ShellFish's line still opens nothing. Then the search in one burst: nothing is lost, and its Return counts.
__tcg_findroom $tyk
set -l fipids (jobs -p)
set -l fi (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$fi:" '*d detach*' 80 >/dev/null
__tcg_type $tyk 'cd "/Users/x"\r'; sleep 1
set -l fi1 (__tcg_finds $fi '-|s1')
set -l fi1w (__tcg_where $fi)
t "search (non-regression): ShellFish's cd \"<dir>\" + Enter opens no search and leaves the tab on its landing" "-|s1 $fi 1" "$fi1 $fi1w"
__tcg_type $tyk ' ze\r'
set -l fi2w (__tcg_left $fi 30)
t "search: Space, ze + Return typed as one burst opens zeta" "zeta 0" "$fi2w"
for p in $fipids; kill $p 2>/dev/null; end
cleanup

# The same line split before its space: the Space opens a search, whose text matches nothing, so its Return opens no row.
__tcg_findroom $tyk
set -l fipids (jobs -p)
set -l fi (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$fi:" '*d detach*' 80 >/dev/null
__tcg_type $tyk cd; sleep 0.4
__tcg_type $tyk ' "/Users/x"\r'
set -l fi1 (__tcg_finds $fi '"/Users/x" no match|s1')
sleep 0.5
set -l fi1w (__tcg_where $fi)
t "search: ShellFish's line with its space and the rest 0.4 s late leaves the tab on its landing, no row opened" "\"/Users/x\" no match|s1 $fi 1" "$fi1 $fi1w"
for p in $fipids; kill $p 2>/dev/null; end
cleanup

# The key ends the first second like any key taken: the Return that text before it still owed is forgotten.
__tcg_findroom $tyk
set -l fipids (jobs -p)
set -l fi (__tcz_landing_new (__tcg_client_on s1))
__tcg_screen_has "=$fi:" '*d detach*' 80 >/dev/null
__tcg_type $tyk 'cd x'; sleep 0.6
__tcg_type $tyk ' '
set -l fi1 (__tcg_finds $fi 'open|s1')
__tcg_type $tyk '\e'
set -l fi2 (__tcg_finds $fi '-|s1')
__tcg_type $tyk '\r'
set -l fi2w (__tcg_left $fi 30)
t "search: text without its Return in the first second, then Space, Esc and a lone Return: the selected row opens" "open|s1 -|s1 s1 0" "$fi1 $fi2 $fi2w"
for p in $fipids; kill $p 2>/dev/null; end
cleanup

# One landing from here on, after its first second.
__tcg_findroom $tyk
set -l fipids (jobs -p)
set -l fi (__tcz_landing_new (__tcg_client_on s1))
__tcg_ready "=$fi:" '*▸ inactive (2)*'
# - every idle project takes part, the old one too; Backspace; Esc puts the pointer back and folds the list
__tcg_type $tyk j; sleep 0.4
__tcg_type $tyk j; sleep 0.4
set -l fistart (__tcg_finds $fi '')
__tcg_type $tyk ' '
set -l fi0 (__tcg_finds $fi (string replace -- - open "$fistart"))
__tcg_type $tyk qu
set -l fi1 (__tcg_finds $fi 'qu 1 of 2|quokka · 1h')
__tcg_type $tyk ag
set -l fi2 (__tcg_finds $fi 'quag 1 of 1|quagga · 4w')
__tcg_type $tyk '\x7f\x7f'
set -l fi3 (__tcg_finds $fi 'qu 1 of 2|quokka · 1h')
t "search: the folded projects are found, the one over 21 days old too, and Backspace takes letters off" "qu 1 of 2|quokka · 1h, quag 1 of 1|quagga · 4w, qu 1 of 2|quokka · 1h" "$fi1, $fi2, $fi3"
__tcg_type $tyk '\e'
set -l fi4 (__tcg_finds $fi "$fistart")
set -l fifold (__tcg_screen_has "=$fi:" '*▸ inactive (2)*' 1; and echo 1; or echo 0)
set -l fimoved (contains -- "$fistart" '-|s1' '-|'; and echo 0; or echo 1)
t "search: opening it leaves the pointer where it was, Esc puts it back there (two rows down) and folds the list" "1 open $fistart 1" "$fimoved $(string split -f1 '|' -- "$fi0") $fi4 $fifold"
# - the pointer started on the folded row, which is not listed while the search is open
__tcg_type $tyk '\e[6~'
set -l fi5 (__tcg_finds $fi '-|▸ inactive (2)')
__tcg_type $tyk ' apex'
set -l fi6 (__tcg_finds $fi 'apex 1 of 1|apex')
__tcg_type $tyk '\e'
set -l fi7 (__tcg_finds $fi '-|▸ inactive (2)')
t "search: started on the inactive row, Esc goes back to it" "-|▸ inactive (2), apex 1 of 1|apex, -|▸ inactive (2)" "$fi5, $fi6, $fi7"
# - Enter with nothing typed does nothing: the pointer is on a row the search has just listed
set -l fin (command tmux -L $sock list-sessions | count)
__tcg_type $tyk ' '
set -l fi5 (__tcg_finds $fi 'open|quokka · 1h')
__tcg_type $tyk '\r'; sleep 0.8
set -l fi6 (__tcg_finds $fi 'open|quokka · 1h')
set -l fi6w (__tcg_where $fi)
set -l fi6n (command tmux -L $sock list-sessions | count)
t "search: Space on the inactive row, then Enter with nothing typed: no session starts, the tab stays, the search is open" "open|quokka · 1h, open|quokka · 1h, $fi 1, $fin" "$fi5, $fi6, $fi6w, $fi6n"
# - a long paste: 40 characters are kept, the rest is drained, and Esc acts at once
__tcg_type $tyk (string repeat -n 200 q)
set -l fipaste
for i in (seq 30)
    set fipaste (command tmux -L $sock capture-pane -p -t "=$fi:" 2>/dev/null | string match -rg '^ LANDING   search (q+) +no match')
    test -n "$fipaste"; and break
    sleep 0.1
end
set -l fit0 (__tcz_now_ms)
__tcg_type $tyk '\e'
set -l fi7 (__tcg_finds $fi '-|▸ inactive (2)')
set -l fit1 (math (__tcz_now_ms) - $fit0)
t "search: of 200 pasted characters 40 are kept, no match still on screen; Esc acts within a second" "40 -|▸ inactive (2) 1" "$(string length -- "$fipaste") $fi7 $(test $fit1 -lt 1000; and echo 1; or echo 0)"
# - a Space with no text before it is none, held or after the text is taken back; a later one is text. s and Tab are no keys.
__tcg_type $tyk s; sleep 0.5
__tcg_type $tyk '\t'; sleep 0.5
set -l fi1 (__tcg_finds $fi '-|▸ inactive (2)')
__tcg_type $tyk ' '; sleep 0.15; __tcg_type $tyk ' '; sleep 0.3; __tcg_type $tyk ' ze'
set -l fi2 (__tcg_finds $fi 'ze 1 of 1|zeta')
__tcg_type $tyk ' e'
set -l fi3 (__tcg_finds $fi 'ze e no match|zeta')
__tcg_type $tyk '\x7f\x7f\x7f\x7f'; sleep 0.4; __tcg_type $tyk ' '; sleep 0.3; __tcg_type $tyk ap
set -l fi4 (__tcg_finds $fi 'ap 1 of 1|apex')
t "search: s and Tab open none; Space three times, then ze, searches ze; a Space inside the text is text, one after it is taken back is not" "-|▸ inactive (2), ze 1 of 1|zeta, ze e no match|zeta, ap 1 of 1|apex" "$fi1, $fi2, $fi3, $fi4"
__tcg_type $tyk '\e'
__tcg_finds $fi '-|▸ inactive (2)' >/dev/null
# - arrows go from match to match and wrap (apex, zeta: the s rows lie between or beside them)
__tcg_type $tyk ' e'
set -l fi1 (__tcg_finds $fi 'e 1 of 2|apex')
__tcg_type $tyk '\e[B'
set -l fi2 (__tcg_finds $fi 'e 2 of 2|zeta')
__tcg_type $tyk '\e[B'
set -l fi3 (__tcg_finds $fi 'e 1 of 2|apex')
__tcg_type $tyk '\e[A'
set -l fi4 (__tcg_finds $fi 'e 2 of 2|zeta')
t "search: Down goes to the second match and wraps to the first, Up wraps back" "e 1 of 2|apex, e 2 of 2|zeta, e 1 of 2|apex, e 2 of 2|zeta" "$fi1, $fi2, $fi3, $fi4"
# - a page key does nothing; a refresh keeps the pointer on its row and matches again (aeon is a third match)
__tcg_type $tyk '\e[5~'; sleep 0.4
command tmux -L $sock new-session -d -s aeon -c /tmp sh
set -l fi5
for i in (seq 2); set fi5 (__tcg_finds $fi 'e 3 of 3|zeta'); test "$fi5" = 'e 3 of 3|zeta'; and break; end
t "search: a page key does nothing; a session that appears is matched on the next refresh, the pointer still on zeta" "e 3 of 3|zeta" "$fi5"
# - a letter read past a held move is text, whatever key it is elsewhere; no match: the pointer stays, Return does nothing
set -l fin (command tmux -L $sock list-sessions | count)
__tcg_type $tyk '\e[A\e[An'
set -l fi6 (__tcg_finds $fi 'en no match|apex')
__tcg_type $tyk '\r'; sleep 0.6
set -l fi7 (__tcg_finds $fi 'en no match|apex')
set -l fi7w (__tcg_where $fi)
t "search: two queued Ups then n: one step, and n is text; no match keeps the pointer, and Return leaves the tab where it is" "en no match|apex, en no match|apex, $fi 1" "$fi6, $fi7, $fi7w"
for k in d x q j k r '`'; __tcg_type $tyk $k; sleep 0.15; end
set -l fi8 (__tcg_finds $fi 'endxqjkr` no match|apex')
set -l fi8w (__tcg_where $fi)
set -l fi8n (command tmux -L $sock list-sessions | count)
t "search: characters that are keys elsewhere, typed one by one, are text: the tab is still here, no session came or went" "endxqjkr` no match|apex, $fi 1, $fin" "$fi8, $fi8w, $fi8n"
# - a search behind a move, in one burst
__tcg_type $tyk '\e'
__tcg_finds $fi '-|▸ inactive (2)' >/dev/null
__tcg_type $tyk 'j ze'
set -l fi9 (__tcg_finds $fi 'ze 1 of 1|zeta')
t "search: j, Space and ze in one burst: the search opens behind the move with all its text" "ze 1 of 1|zeta" "$fi9"
# - Esc goes back to the row, not to its place: s3, above zeta, goes while the search is open
__tcg_type $tyk '\e'
__tcg_finds $fi '-|s1' >/dev/null          # the row j had wrapped to
__tcg_type $tyk '\e[A'
__tcg_finds $fi '-|▸ inactive (2)' >/dev/null
__tcg_type $tyk '\e[A'
set -l fi1 (__tcg_finds $fi '-|zeta')
__tcg_type $tyk ' apex'
set -l fi2 (__tcg_finds $fi 'apex 1 of 1|apex')
command tmux -L $sock kill-session -t =s3
__tcg_type $tyk '\e'; sleep 0.8
set -l fi3 (__tcg_finds $fi '-|zeta')
t "search: a session above the starting row goes during the search: Esc still returns to that row" "-|zeta, apex 1 of 1|apex, -|zeta" "$fi1, $fi2, $fi3"
# - Enter on a match that has just gone: nothing opens, and the search is over
__tcg_type $tyk ' ze'
set -l fi4 (__tcg_finds $fi 'ze 1 of 1|zeta')
command tmux -L $sock kill-session -t =zeta
__tcg_type $tyk '\r'
set -l filg (__tcg_screen_has "=$fi:" '*␣ search*d detach*' 30; and echo 1; or echo 0)
set -l fi5w (__tcg_where $fi)
t "search: Enter on a session that has just gone brings the legend back, the tab where it was" "ze 1 of 1|zeta 1 $fi 1" "$fi4 $filg $fi5w"
for p in $fipids; kill $p 2>/dev/null; end
rm -rf $tmux_lives_claude_projects_dir $__tcg_fdir; rm -f $tmux_lives_project_cache $tyk
cleanup

# The switcher: Esc ends the search and leaves it open, a second Esc closes it; Return on a match switches.
__tcg_swroom a
set -l fipids (jobs -p)
set -l fic $__tcg_swc
__tcg_swstart $lcat
__tcg_screen_has "=sw:" "*$__tcz_landing_frame_glyphs[5] a *[current]*" 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" Space b
set -l fi1 (__tcg_finds sw 'b 1 of 1|b')
command tmux -L $sock send-keys -t "=sw:" Escape
set -l fi2 (__tcg_finds sw '-|a')
command tmux -L $sock send-keys -t "=sw:" Escape
set -l figone (__tcg_swgone)
t "search: in the switcher Space opens it, Esc ends the search, the pointer back on the current session; a second Esc closes it" "b 1 of 1|b, -|a, 1 a" "$fi1, $fi2, $figone $(__tcg_on $fic)"
__tcg_swstart $lcat
__tcg_screen_has "=sw:" "*$__tcz_landing_frame_glyphs[5] a *[current]*" 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" Space b Enter
set -l fion (__tcg_swat $fic b)
t "search: in the switcher Space, b and Enter sent together move the client to b and close it" "b 1" "$fion $(__tcg_swgone)"
for p in $fipids; kill $p 2>/dev/null; end
cleanup
functions -e __tcg_finds __tcg_findroom
set -e __tcg_fdir

# --- launch: the user's own app, one key away (setup launch) ---
# - mycli stands for the app: a fish function, found through the sandbox config, over a script that makes the session of its
#   name and, as a real one does, ends by attaching, which fails with no terminal
# - ⛔ the command runs without TMUX, so a tmux of its own would reach the user's server. Here every socket lives in a
#   directory of this block's, checked at the end to hold no default one; the script records the tmux it finds
set -g __tcg_lnd /tmp/tcz-ln-$fish_pid
set -g __tcg_lnrec $__tcg_lnd/rec
mkdir -p $__tcg_lnd $XDG_CONFIG_HOME/fish/functions
set -gx TMUX_TMPDIR $__tcg_lnd
printf '%s\n' '#!/bin/bash' \
    'tty=; for fd in 0 1 2; do [ -t $fd ] && tty=$tty$fd; done' \
    'printf "TMUX=[%s] PANE=[%s] quiet=[%s] tty=[%s] via=%s" "$TMUX" "$TMUX_PANE" "$__tcz_quiet" "$tty" "$(command -v tmux)" >> '$__tcg_lnrec \
    '[ $# -eq 0 ] || printf " <%s>" "$@" >> '$__tcg_lnrec \
    'echo >> '$__tcg_lnrec \
    'case $1 in none) sleep ${2:-0}; exit 0;; hang) sleep 600.'$fish_pid' & sleep 600.'$fish_pid';; slow) sleep 1.2;; stay) tmux new-session -d -s mycli -c /tmp; exec sleep 600.'$fish_pid';; esac' \
    'tmux new-session -d -s "$(basename "$0")" -c /tmp' \
    'tmux attach-session -t "$(basename "$0")"' > $__tcg_lnd/mycli
chmod +x $__tcg_lnd/mycli
cp $__tcg_lnd/mycli $__tcg_lnd/my.app
echo "function mycli; $__tcg_lnd/mycli \$argv; end" > $XDG_CONFIG_HOME/fish/functions/mycli.fish
function __tcg_lnroom --argument-names fifo cmd --description 'a fresh server with a and b, <cmd> as the launch command, and a keyboard client on a'
    rm -rf $tmux_lives_claude_projects_dir $__tcg_lnrec; rm -f $tmux_lives_project_cache
    fresh_server
    command tmux -L $sock new-session -d -s a -c /tmp
    command tmux -L $sock new-session -d -s b -c /tmp
    command tmux -L $sock kill-session -t =0 \; set -g @tmux_lives_launch "$cmd"
    __tcg_kbd_client $fifo a
end
function __tcg_lnrow2 --argument-names target glob tries --description 'poll (0.1 s steps) until row 2 of <target> matches <glob>; print it, trailing blanks trimmed'
    set -l r
    for i in (seq $tries)
        set r (command tmux -L $sock capture-pane -p -t $target 2>/dev/null)[2]
        string match -q -- $glob "$r"; and break
        sleep 0.1
    end
    string trim -r -- "$r"
end
set -l lnran "TMUX=[] PANE=[] quiet=[] tty=[] via=$shimdir/tmux"

# Not running: the command is run once and the client goes there; its landing goes. Then it is there: nothing is run.
__tcg_lnroom $tyk 'mycli slow "two words"'
set -l lnpids (jobs -p)
set -l lnc (__tcg_client_on a)
set -l ln (__tcz_landing_new $lnc)
__tcg_ready "=$ln:" '*␣ search  ` mycli*'
set -l lnk (string match -q '*` mycli   n new*' -- (__tcg_lnrow2 "=$ln:" '*' 1); and echo 1; or echo 0)
__tcg_type $tyk '`'
set -l ln1 (__tcg_lnrow2 "=$ln:" '*starting*' 10)
set -l ln1w (__tcg_left $ln 40)
set -l ln1r (cat $__tcg_lnrec 2>/dev/null)
t "launch: backtick with no such session shows starting mycli …, runs the command once through the user's fish, outside tmux and with no terminal, and takes the tab to its session; the landing goes" "1|  starting mycli …|mycli 0|1|$lnran <slow> <two words>" "$lnk|$ln1|$ln1w|$(count $ln1r)|$ln1r"
set -l ln2 (__tcz_landing_new $lnc)
__tcg_ready "=$ln2:" '*␣ search*'
__tcg_type $tyk '`'
set -l ln2w (__tcg_left $ln2 30)
t "launch: with the session there the key takes the tab to it and runs nothing" "mycli 0|1" "$ln2w|$(count (cat $__tcg_lnrec 2>/dev/null))"
# The setting is read when the key is pressed, and by each refresh for the legend. A path: the folder is no part of the
# session's name, and tmux makes its dot a _.
set -l ln3 (__tcz_landing_new $lnc)
__tcg_ready "=$ln3:" '*␣ search*'
command tmux -L $sock set -g @tmux_lives_launch "$__tcg_lnd/my.app 1"
set -l ln3k (__tcg_lnrow2 "=$ln3:" '*` my_app *' 45)
command tmux -L $sock set -g @tmux_lives_launch "$__tcg_lnd/my.app 2"
__tcg_type $tyk '`'
set -l ln3w (__tcg_left $ln3 30)
t "launch: a setting changed under an open page shows in its legend and is the one that runs; a command with a path and a dot goes to the session tmux made of it" "1|my_app 0|2|$lnran <2>" "$(string match -q '*␣ search  ` my_app*' -- $ln3k; and echo 1; or echo 0)|$ln3w|$(count (cat $__tcg_lnrec 2>/dev/null))|$(tail -n 1 $__tcg_lnrec 2>/dev/null)"
for p in $lnpids; kill $p 2>/dev/null; end
cleanup

# No session comes of it: the notice, until the next key. What is typed while the command runs does nothing (a lone d would detach).
__tcg_lnroom $tyk 'mycli none 1'
set -l lnpids (jobs -p)
set -l ln (__tcz_landing_new (__tcg_client_on a))
__tcg_ready "=$ln:" '*␣ search*'
__tcg_type $tyk '`'; sleep 0.5
__tcg_type $tyk d
set -l ln1 (__tcg_lnrow2 "=$ln:" '*could not*' 30)
sleep 0.5
set -l ln1w (__tcg_where $ln)
set -l ln1b (__tcg_lnrow2 "=$ln:" '*could not*' 1)
__tcg_type $tyk j
set -l ln1c (__tcg_lnrow2 "=$ln:" '*␣ search*' 10)
t "launch: a command that makes no session leaves the tab where it was, with a notice until the next key; a d typed while it ran does nothing" "  could not start mycli|$ln 1|  could not start mycli|1|1" "$ln1|$ln1w|$ln1b|$(string match -q '*LANDING*' -- $ln1c; and echo 1; or echo 0)|$(count (cat $__tcg_lnrec 2>/dev/null))"
# One that never ends is ended, with what it started, when its time is up. The seam: 1 s for 10.
command tmux -L $sock set -g @tmux_lives_launch 'mycli hang' \; set-environment -g tmux_lives_launch_wait 1 \; respawn-pane -k -t "=$ln:"
__tcg_ready "=$ln:" '*␣ search*'
__tcg_type $tyk '`'
set -l ln2r (__tcg_lnrow2 "=$ln:" '*starting*' 10)
set -l ln2p (ps -A -ww -o args= | string match -r "^sleep 600\\.$fish_pid|$__tcg_lnd/mycli hang" | count)
set -l ln2 (__tcg_lnrow2 "=$ln:" '*could not*' 30)
set -l ln2q (ps -A -ww -o args= | string match -r "^sleep 600\\.$fish_pid|$__tcg_lnd/mycli hang" | count)
set -l ln2w (__tcg_where $ln)
t "launch: a command that never ends is ended after its time (a 1 s seam), and the notice says it could not start" "  starting mycli …|1|  could not start mycli|0|$ln 1" "$ln2r|$(test $ln2p -ge 3; and echo 1; or echo 0)|$ln2|$ln2q|$ln2w"
# One that makes its session and runs on: the tab goes there when the time is up, and the command is left alone.
command tmux -L $sock set -g @tmux_lives_launch 'mycli stay'
__tcg_type $tyk '`'
set -l ln6w (__tcg_left $ln 40)
set -l ln6p (ps -A -o pid= -o args= | string match -rg "^\s*(\d+) sleep 600\\.$fish_pid\$")
t "launch (guard): a command that makes its session and keeps running still takes the tab there, and is not ended" "mycli 0|1" "$ln6w|$(count $ln6p)"
for p in $ln6p; kill $p; end
for p in $lnpids; kill $p 2>/dev/null; end
cleanup

# A second tab on the same landing: it stays there, and d, typed by the first while the command runs, does not detach it.
__tcg_lnroom $tyk 'mycli slow'
set -l lnc (__tcg_client_on a)
set -l ln (__tcz_landing_new $lnc)
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =$ln" /dev/null >/dev/null 2>&1 &
set -l lnpids (jobs -p)
__tcg_ready "=$ln:" '*␣ search*'
__tcg_type $tyk '`'; sleep 0.5
__tcg_type $tyk d
set -l ln1 (__tcg_swat $lnc mycli)
sleep 1
set -l ln1n (command tmux -L $sock list-clients -t "=$ln" -F x 2>/dev/null | count)
t "launch: on a landing two tabs share, only the one that pressed the key moves; a d typed meanwhile does not detach the other" "mycli 1" "$ln1 $ln1n"
for p in $lnpids; kill $p 2>/dev/null; end
cleanup

# In the first second: alone, it acts once 0.3 s show it came alone; in pasted text it is text; with no app set it is a key
# with no meaning, which leaves the window open (the d 0.15 s ahead of more text is text then).
for typ in alone pasted unset
    __tcg_lnroom $tyk (test $typ = unset; and echo ''; or echo mycli)
    set -l lnpids (jobs -p)
    set -l ln (__tcz_landing_new (__tcg_client_on a))
    __tcg_screen_has "=$ln:" '*␣ search*' 80 >/dev/null
    sleep 0.1
    switch $typ
        case alone
            __tcg_type $tyk '`'
            set -l ln1 (__tcg_left $ln 30)
            t "launch: a lone backtick in the landing's first second acts" "mycli 0" "$ln1"
        case pasted
            __tcg_type $tyk '`date` && ls\r'; sleep 1.5
            __tcg_type $tyk 'ls `date`\r'; sleep 1
            set -l ln1 (__tcg_where $ln)
            t "launch (guard): a backtick in pasted text, first or later, in the first second or after it, runs nothing" "$ln 1 0" "$ln1 $(count (cat $__tcg_lnrec 2>/dev/null))"
        case unset
            __tcg_type $tyk '`'; sleep 0.9
            __tcg_type $tyk d; sleep 0.15; __tcg_type $tyk 'x\r'; sleep 2
            set -l ln1 (__tcg_where $ln)
            __tcg_type $tyk '`'; sleep 1
            set -l ln1b (__tcg_where $ln)
            set -l ln1k (__tcg_lnrow2 "=$ln:" '*' 1)
            t "launch: with no app set backtick does nothing, in the first second (which it does not end) and after it, and the legend names none" "$ln 1|$ln 1|1|0|3" "$ln1|$ln1b|$(string match -q '*␣ search  n new*' -- $ln1k; and echo 1; or echo 0)|$(count (cat $__tcg_lnrec 2>/dev/null))|$(command tmux -L $sock list-sessions | count)"
    end
    for p in $lnpids; kill $p 2>/dev/null; end
    cleanup
end

# The switcher over a: the client goes straight from a to the app, so that its previous session is a, and the switcher closes.
# - then again over a, --take: the app is there, D moves onto it, and C taking it detaches D
__tcg_swroom a
set -l lnpids (jobs -p)
set -l lnc $__tcg_swc
command tmux -L $sock set -g @tmux_lives_launch mycli
rm -f $__tcg_lnrec
__tcg_swstart $lcat
__tcg_screen_has "=sw:" '*SWITCHING*` mycli*' 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" '`'
set -l ln1 (__tcg_swat $lnc mycli)
set -l ln1g (__tcg_swgone)
command tmux -L $sock switch-client -c $lnc -l
set -l ln1l (__tcg_on $lnc)
t "launch: from the switcher over a the client goes to the app and the switcher closes; the previous session is a" "mycli 1 a $lnran" "$ln1 $ln1g $ln1l $(cat $__tcg_lnrec 2>/dev/null)"
command tmux -L $sock switch-client -c $__tcg_swd -t =mycli
__tcg_swstart $lcat --take
__tcg_screen_has "=sw:" '*SWITCHING*` mycli*' 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" '`'
set -l ln2 (__tcg_swat $lnc mycli)
t "launch: with --take and the app there, the client goes to it, the one that was on it is detached, and nothing is run again" "mycli gone 1 1" "$ln2 $(__tcg_swat $__tcg_swd '') $(__tcg_swgone) $(count (cat $__tcg_lnrec 2>/dev/null))"
# A command that makes none keeps the switcher open over a.
command tmux -L $sock kill-session -t =mycli \; set -g @tmux_lives_launch 'mycli none'
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "stty cols 100 rows 30; tmux attach -t =a" /dev/null >/dev/null 2>&1 &
set -a lnpids (jobs -lp)
set -g __tcg_swc (__tcg_client_on a)
__tcg_swstart $lcat
__tcg_screen_has "=sw:" '*SWITCHING*` mycli*' 80 >/dev/null
command tmux -L $sock send-keys -t "=sw:" '`'
set -l ln3 (__tcg_lnrow2 "=sw:" '*could not*' 30)
t "launch: in the switcher too a command that makes no session leaves the client on a, with the notice" "  could not start mycli a" "$ln3 $(__tcg_on $__tcg_swc)"
# In the popup the fragment's M-s bind opens: the popup closes over the app, and the keyboard reaches its shell.
for p in $lnpids; kill $p 2>/dev/null; end
cleanup
__tcg_lnroom $tyk 'mycli slow'
set -l lnpids (jobs -p)
set -l lnc (__tcg_client_on a)
__tmux_lives_render_fragment $lcat S M-s | string match -e 'bind-key -n M-s display-popup' | string trim > $__tcg_lnd/bk.conf
command tmux -L $sock source-file $__tcg_lnd/bk.conf
sleep 0.5
__tcg_type $tyk '\es'; sleep 1.5
__tcg_type $tyk '`'
set -l ln5 (__tcg_swat $lnc mycli)
sleep 0.5
__tcg_type $tyk 'echo POPGONE\r'
set -l ln5k (__tcg_screen_has "=mycli:" '*POPGONE*' 30; and echo 1; or echo 0)
t "launch: from the M-s popup the client goes to the app, and then the keyboard reaches it (the popup is gone)" "mycli 1 $lnran <slow>" "$ln5 $ln5k $(cat $__tcg_lnrec 2>/dev/null)"
# Outside tmux the command reaches the default server: from an app on any other, it is not run.
command tmux -L $sock kill-session -t =mycli
set -l ln4c (count (cat $__tcg_lnrec 2>/dev/null))
set -lx TMUX $__tcg_lnd/elsewhere,1,0
__tcz_landing_launch 'mycli other' $lnc >/dev/null
set -l ln4 $status
set -e TMUX
t "launch: on a server other than the default one the command is not run" "1 0" "$ln4 $(math (count (cat $__tcg_lnrec 2>/dev/null)) - $ln4c)"
for p in $lnpids; kill $p 2>/dev/null; end
cleanup

set -l lnn
for c in cli 'cli --fast x/y' '/opt/x/my.app a' '~/bin/cli' '  cli' 'a:b.c' ''; set -a lnn "$(__tcz_launch_name $c)"; end
t "launch_name: the first word, its folder dropped, . and : as _; nothing for no command" "cli cli my_app cli cli a_b_c " "$lnn"
set -l lnsocks (path basename $__tcg_lnd/tmux-(id -u)/*)
t "launch (guard): the only socket of this block is the suite's own: no tmux, the commands' included, started a default server" "$sock" "$lnsocks"
command tmux -S $__tcg_lnd/tmux-(id -u)/default kill-server 2>/dev/null
set -e TMUX_TMPDIR
rm -rf $__tcg_lnd $XDG_CONFIG_HOME/fish/functions/mycli.fish $tyk
functions -e __tcg_lnroom __tcg_lnrow2
set -e __tcg_lnd __tcg_lnrec

# --- the fragment's M-s bind opens switch mode in a real popup ---
# - the bind line comes from the real fragment renderer; Alt+S (ESC s) is typed on the client's own keyboard
# - while the popup is up, the process list shows the landing app in switch mode
# - j then Enter in the popup move the client from a to b (the pointer started on a; b follows it)
# - text typed after that reaches b's shell: the popup is gone
fresh_server
rm -rf $tmux_lives_claude_projects_dir; rm -f $tmux_lives_project_cache
command tmux -L $sock new-session -d -s a -c /tmp
command tmux -L $sock new-session -d -s b -c /tmp sh
command tmux -L $sock new-session -d -s cl -c /tmp "$shimdir/claude --name cl"
command tmux -L $sock kill-session -t =0
set -l bkconf /tmp/tcz-bk-$fish_pid.conf
__tmux_lives_render_fragment $lcat S M-s | string match -e 'bind-key -n M-s display-popup' | string trim > $bkconf
set -l bkn (count < $bkconf)
command tmux -L $sock source-file $bkconf
set -l bkf /tmp/tcz-bkf-$fish_pid
__tcg_kbd_client $bkf a
set -l bkpids (jobs -p)
set -l bkc (__tcg_client_on a)
sleep 0.5
__tcg_type $bkf '\es'
sleep 1.5
set -l bkproc (test (ps -A -ww -o args= | string match -e -- "$lcat landing switch" | count) -ge 1; and echo 1; or echo 0)
__tcg_type $bkf j
sleep 0.4
__tcg_type $bkf '\r'
set -l bkon (__tcg_swat $bkc b)
sleep 0.5
__tcg_type $bkf 'echo POPGONE\r'
set -l bkgone (__tcg_screen_has "=b:" '*POPGONE*' 30; and echo 1; or echo 0)
t "switch: the fragment's M-s bind opens switch mode in a popup; j and Enter move the client to b; then the keyboard reaches b (the popup is gone)" "1 1 b 1" "$bkn $bkproc $bkon $bkgone"
for p in $bkpids; kill $p 2>/dev/null; end
rm -f $bkconf $bkf
cleanup

# --- the popup serves the client that pressed the key, not the newest-attached one ---
# - the popup resolves its client from inside (display-popup does not expand '#{client_name}' after --)
# - P presses Alt+S on a; client D attached later is on b and idle: P's typing makes it the most recently active
# - j then Enter must move P off a and leave D on b
fresh_server
rm -rf $tmux_lives_claude_projects_dir; rm -f $tmux_lives_project_cache
command tmux -L $sock new-session -d -s a -c /tmp
command tmux -L $sock new-session -d -s b -c /tmp sh
command tmux -L $sock new-session -d -s c3 -c /tmp sh
command tmux -L $sock kill-session -t =0
__tmux_lives_render_fragment $lcat S M-s | string match -e 'bind-key -n M-s display-popup' | string trim > $bkconf
command tmux -L $sock source-file $bkconf
__tcg_kbd_client $bkf a
set -l bkp (__tcg_client_on a)
sleep 1.2
sleep 30 | env SHELL=/bin/sh TERM=xterm-256color script -qec "tmux attach -t =b" /dev/null >/dev/null 2>&1 &
set bkpids (jobs -p)
set -l bkd (__tcg_client_on b)
sleep 0.8
__tcg_type $bkf '\es'
sleep 1.5
__tcg_type $bkf j
sleep 0.4
__tcg_type $bkf '\r'
sleep 1
set -l bkps (__tcg_on $bkp)
set -l bkds (__tcg_on $bkd)
t "switch: the popup opened by a bind serves the client that pressed it, not the newest-attached one (P left a, D still on b)" "1 b" "$(test -n "$bkps" -a "$bkps" != a; and echo 1; or echo 0) $bkds"
for p in $bkpids; kill $p 2>/dev/null; end
rm -f $bkconf $bkf
cleanup
functions -e __tcg_kbd_client __tcg_type __tcg_where __tcg_room __tcg_left __tcg_at
functions -e __tcg_swroom __tcg_swstart __tcg_swat __tcg_swgone

# --- idle: a landing idle past its threshold refreshes on the slow cadence ---
# Seams: idle after 2 s, then every 6 s. The model builder records each refresh.
fresh_server
set -l ilrec /tmp/tcz-ilrec-$fish_pid
rm -f $ilrec
set -l ilpc /tmp/tcz-ilpc-$fish_pid
rm -f $ilpc
set -l ilcat /tmp/tcz-ilcat-$fish_pid.fish
__tcg_copy $ilcat "set -g tmux_lives_landing_idle_after 2; set -g tmux_lives_landing_idle_refresh 6; functions -c __tcz_landing_model __il_bak; function __tcz_landing_model; date +%s%3N >> $ilrec; __il_bak \$argv; end; functions -c __tcz_claude_projects __ilp_bak; function __tcz_claude_projects; date +%s%3N >> $ilpc; __ilp_bak; end"
__tcg_landing_from _landing-6 $ilcat
set -l ilpids (jobs -p)
__tcg_screen_has "=_landing-6:" '*d detach*' 80 >/dev/null
for i in (seq 200)
    test (count (cat $ilrec 2>/dev/null)) -ge 4; and break
    sleep 0.1
end
set -l ilm (cat $ilrec 2>/dev/null)
set -l ilslow 0
test (count $ilm) -ge 4; and set ilslow (math "$ilm[4] - $ilm[3]")
set -l ilisslow (test $ilslow -ge 5000; and echo 1; or echo 0)
t "idle: once idle, refreshes come on the slow cadence (3rd to 4th refresh >= 5 s apart)" 1 "$ilisslow"
sleep 0.5
set -l ilkey (date +%s%3N)
command tmux -L $sock send-keys -t "=_landing-6:" j
for i in (seq 100)
    test (count (cat $ilrec 2>/dev/null)) -ge 6; and break
    sleep 0.1
end
set ilm (cat $ilrec 2>/dev/null)
set -l ilwoke 0; set -l ilfast 0
if test (count $ilm) -ge 6
    test (math "$ilm[5] - $ilkey") -lt 1000; and set ilwoke 1
    set -l ilgap (math "$ilm[6] - $ilm[5]")
    test $ilgap -ge 2500; and test $ilgap -le 4500; and set ilfast 1
end
t "idle: a key refreshes at once and the next refresh is on the 3 s cadence" "1 1" "$ilwoke $ilfast"
set -l ilpcwoke 0
for ts in (cat $ilpc 2>/dev/null)
    test $ts -ge $ilkey; and test (math "$ts - $ilkey") -lt 1000; and set ilpcwoke 1
end
t "idle: the key that wakes an idle tab re-reads the project list too" 1 "$ilpcwoke"
for p in $ilpids; kill $p 2>/dev/null; end
rm -f $ilrec $ilpc $ilcat
cleanup

# --- feel: a timed refresh runs beside the app and never makes a key wait ---
# The copy's refresh is slow on demand: with the flag file there, the model is built, then held back 1.5 s.
set -l fl /tmp/tcz-feel-$fish_pid
rm -rf $fl $tmux_lives_claude_projects_dir; mkdir -p $fl/quokka $fl/cache $tmux_lives_claude_projects_dir/-fl
__tcg_conv $tmux_lives_claude_projects_dir/-fl/s.jsonl $fl/quokka now -
set -l flcache $tmux_lives_project_cache
set -gx tmux_lives_project_cache $fl/cache/projects.tsv
__tcg_copy $fl/slow.fish "functions -c __tcz_landing_model __fl_bak
function __tcz_landing_model; __fl_bak \$argv; test -e $fl/hang; and date >> $fl/started; and sleep 100; test -e $fl/slow; or return 0; date +%s%3N >> $fl/started; sleep 1.5; end
test -e $fl/seams; and source $fl/seams
function tmux; contains -- capture-pane \$argv; and date +%s%3N >> $fl/caps; command tmux \$argv; end"
function __tcg_fl_room --argument-names cat --description 'a fresh server with s1..s3 and the landing app of <cat> on _landing-1, past its settle window'
    fresh_server
    for n in s1 s2 s3; command tmux -L $sock new-session -d -s $n -c /tmp; end
    command tmux -L $sock kill-session -t =0
    __tcg_landing_from _landing-1 $cat
    __tcg_ready =_landing-1: "*$__tcz_landing_frame_glyphs[5] s1*"
end
function __tcg_fl_slow --argument-names dir --description 'hold refreshes back from now on, and poll (≤ 5 s) until one has begun; print 1 when it has'
    rm -f $dir/started; touch $dir/slow
    for i in (seq 50); test -s $dir/started; and echo 1; and return; sleep 0.1; end
    echo 0
end
function __tcg_fl_left --argument-names dir tries --description '"<refresh processes> <their files>" of the app run from <dir>, polled (0.1 s steps) until both are 0'
    for i in (seq $tries)
        set -g __tcg_fl_n (ps -A -ww -o args= | string match -e -- "$dir/slow.fish" | string match -e landing-rows | count)
        set -l files $dir/cache/landing-rows.*
        set -g __tcg_fl_n "$__tcg_fl_n $(count $files)"
        test "$__tcg_fl_n" = '0 0'; and break
        sleep 0.1
    end
    echo $__tcg_fl_n
end
__tcg_fl_room $fl/slow.fish
set -l flpids (jobs -p)
# The refresh that ran in the settle wait is over: a running app keeps neither its process nor its file.
t "feel: a refresh that has been taken leaves no process and no file beside the running app" "1 0 0" "$(test (count < $fl/caps) -ge 2; and echo 1; or echo 0) $(__tcg_fl_left $fl 15)"
set -l flon (__tcg_fl_slow $fl)
command tmux -L $sock send-keys -t =_landing-1: Down
set -a flon (__tcg_screen_has =_landing-1: "*$__tcz_landing_frame_glyphs[5] s2*" 5; and echo 1; or echo 0)
t "feel: a key pressed while a slow refresh runs moves the pointer within half a second" "1 1" "$flon"
# Nothing is captured while it is waited for: the move's own quiet repaint is over by +0.5 s, the refresh runs on to +1.5 s.
sleep 0.2
set -l flfrom (date +%s%3N)
sleep 0.5
set -l flcaps (for ts in (cat $fl/caps); test $ts -ge $flfrom; and echo $ts; end | count)
t "feel: ... and nothing is captured while the app waits for it" "0 1" "$flcaps $(test (math (date +%s%3N) - (tail -n 1 $fl/started)) -lt 1500; and echo 1; or echo 0)"
# A session that ends elsewhere goes within one refresh, the slow one included, and the pointer keeps its row.
command tmux -L $sock kill-session -t =s1
rm -f $fl/slow
set -l flgone 0
for i in (seq 60)
    if not __tcg_screen_has =_landing-1: '*│ s1 *' 1; set flgone 1; break; end
    sleep 0.1
end
set -l flkeep (__tcg_screen_has =_landing-1: "*$__tcz_landing_frame_glyphs[5] s2*" 1; and echo 1; or echo 0)
t "feel: a session that ends elsewhere leaves the list, the pointer still on its row" "1 1" "$flgone $flkeep"
# An action overtakes a refresh that still lists what it took away: x on s3 while one runs, then the fold opened while one runs.
set -l flover (__tcg_fl_slow $fl)
rm -f $fl/slow
command tmux -L $sock send-keys -t =_landing-1: Down
__tcg_screen_has =_landing-1: "*$__tcz_landing_frame_glyphs[5] s3*" 10 >/dev/null
command tmux -L $sock send-keys -t =_landing-1: x
__tcg_screen_has =_landing-1: '*kill s3 ?*' 10 >/dev/null
command tmux -L $sock send-keys -t =_landing-1: y
set -l flback 0
for i in (seq 30)
    command tmux -L $sock capture-pane -p -t =_landing-1: | string match -q -- '* s3 *'; and test $i -gt 6; and set flback (math $flback + 1)
    sleep 0.1
end
set -a flover $flback (command tmux -L $sock has-session -t =s3 2>/dev/null; and echo 1; or echo 0)
t "feel: a session killed with x while a refresh runs does not come back on screen when that one ends" "1 0 0" "$flover"
set flover (__tcg_fl_slow $fl)
rm -f $fl/slow
command tmux -L $sock send-keys -t =_landing-1: Up
__tcg_screen_has =_landing-1: "*$__tcz_landing_frame_glyphs[5] ▸ inactive (1)*" 10 >/dev/null
command tmux -L $sock send-keys -t =_landing-1: Enter
set -a flover (__tcg_screen_has =_landing-1: '*quokka*' 10; and echo 1; or echo 0)
set -l flfold 0
for i in (seq 25)
    __tcg_screen_has =_landing-1: '*quokka*' 1; or set flfold (math $flfold + 1)
    sleep 0.1
end
t "feel: a fold opened while a refresh runs stays open when that one ends" "1 1 0" "$flover $flfold"
# However the app ends, its refresh and the file go: a closed session (hangup), and a kill with the file there, not taken
# because a move is held.
set -l flend (__tcg_fl_slow $fl) (test (__tcg_fl_left $fl 1 | string split -f1 ' ') -ge 1; and echo 1; or echo 0)
command tmux -L $sock kill-session -t =_landing-1
t "feel: the landing session closed while a refresh runs: no process and no file are left" "1 1 0 0" "$flend $(__tcg_fl_left $fl 40)"
for p in $flpids; kill $p 2>/dev/null; end
rm -f $fl/slow
__tcg_fl_room $fl/slow.fish
set flpids (jobs -p)
set -l flapp (command tmux -L $sock display-message -p -t =_landing-1: '#{pane_pid}')
set flend (__tcg_fl_slow $fl)
set -l flready 0
for i in (seq 30)
    command tmux -L $sock send-keys -t =_landing-1: Down
    set -l files $fl/cache/landing-rows.*
    string match -qr '\.[0-9]+$' -- $files; and set flready 1; and break
    sleep 0.1
end
set -a flend $flready
kill -s KILL $flapp
t "feel: the app killed with its refresh ready and not taken: no process and no file are left" "1 1 0 0" "$flend $(__tcg_fl_left $fl 30)"
for p in $flpids; kill $p 2>/dev/null; end
# The switcher, closed at once.
rm -f $fl/slow
fresh_server
command tmux -L $sock new-session -d -s sw -c /tmp fish --no-config $fl/slow.fish landing switch nobody
__tcg_screen_has =sw: '*esc close*' 80 >/dev/null
set flend (__tcg_fl_slow $fl) (test (__tcg_fl_left $fl 1 | string split -f1 ' ') -ge 1; and echo 1; or echo 0)
command tmux -L $sock send-keys -t =sw: Escape
for i in (seq 20); command tmux -L $sock has-session -t =sw 2>/dev/null; or break; sleep 0.1; end
t "feel: the switcher closed while a refresh runs leaves no process and no file" "1 1 0 0" "$flend $(__tcg_fl_left $fl 3)"
rm -f $fl/slow
# Two pages, the second with the fold open: each takes its own refresh only. A move is held on the first, so that its result
# lies there while the second goes on; then the first is killed.
__tcg_fl_room $fl/slow.fish
set flpids (jobs -p)
__tcg_landing_from _landing-2 $fl/slow.fish
set -a flpids (jobs -p)
__tcg_ready =_landing-2: "*$__tcz_landing_frame_glyphs[5] s1*"
command tmux -L $sock send-keys -t =_landing-2: Up
__tcg_screen_has =_landing-2: "*$__tcz_landing_frame_glyphs[5] ▸ inactive (1)*" 10 >/dev/null
command tmux -L $sock send-keys -t =_landing-2: Enter
command tmux -L $sock new-session -d -s zz -c /tmp
set -l fltwo
for p in _landing-1 _landing-2; set -a fltwo (__tcg_screen_has =$p: '* zz *' 50; and echo 1; or echo 0); end
set flapp (command tmux -L $sock display-message -p -t =_landing-1: '#{pane_pid}')
touch $fl/slow
for i in (seq 50); ps -A -ww -o args= | string match -qr -- "^fish .*$fl/slow.fish landing-rows _landing-1\$"; and break; sleep 0.1; end
rm -f $fl/slow
set -l flmiss 0; set -l fllies 0
for i in (seq 60)
    command tmux -L $sock send-keys -t =_landing-1: Down
    __tcg_screen_has =_landing-2: '*quokka*' 1; or set flmiss (math $flmiss + 1)
    set -l files $fl/cache/landing-rows.*
    string match -qr '\.[0-9]+$' -- $files; and set fllies (math $fllies + 1)
    sleep 0.1
end
kill -s KILL $flapp
command tmux -L $sock kill-session -t =zz
for i in (seq 60); __tcg_screen_has =_landing-2: '* zz *' 1; or break; sleep 0.1; end
set -a fltwo $flmiss (test $fllies -ge 20; and echo 1; or echo 0) (__tcg_screen_has =_landing-2: '* zz *' 1; and echo 1; or echo 0) (__tcg_screen_has =_landing-2: '*quokka*' 1; and echo 1; or echo 0)
t "feel: two landing pages refresh each on its own: the open fold of one stays open beside the other's result, and it goes on when the other is gone" "1 1 0 1 0 1" "$fltwo"
for p in $flpids; kill $p 2>/dev/null; end
# With idle_after 0 every key wakes the page: each starts a refresh in place of the one under way.
echo 'set -g tmux_lives_landing_idle_after 0' > $fl/seams
__tcg_fl_room $fl/slow.fish
set flpids (jobs -p)
touch $fl/slow
for i in 1 2 3; command tmux -L $sock send-keys -t =_landing-1: Down; sleep 0.3; end
set -l flone (ps -A -ww -o args= | string match -r -- "^fish .*$fl/slow.fish landing-rows" | count)
t "feel: three keys that each wake the page leave one refresh process" 1 "$flone"
rm -f $fl/slow
for p in $flpids; kill $p 2>/dev/null; end
# A refresh every 0.3 s, so that discovery's tenth pass comes soon. Each one taken makes a capture.
echo 'set -g tmux_lives_landing_idle_refresh 0.3' >> $fl/seams
__tcg_fl_room $fl/slow.fish
set flpids (jobs -p)
set -l flnew (__tcg_screen_has =_landing-1: '*▸ inactive (1)*' 10; and echo 1; or echo 0)
mkdir -p $fl/quince $tmux_lives_claude_projects_dir/-fq
__tcg_conv $tmux_lives_claude_projects_dir/-fq/s.jsonl $fl/quince now -
set -a flnew (__tcg_screen_has =_landing-1: '*▸ inactive (2)*' 150; and echo 1; or echo 0)
set -l flcap0 (count < $fl/caps)
for i in (seq 50); test (count < $fl/caps) -ge (math $flcap0 + 3); and break; sleep 0.1; end
set -a flnew (__tcg_screen_has =_landing-1: '*▸ inactive (2)*' 1; and echo 1; or echo 0) (test (count < $fl/caps) -ge (math $flcap0 + 3); and echo 1; or echo 0)
t "feel: a project added while the page is open appears, and is still there two refreshes later" "1 1 1 1" "$flnew"
for p in $flpids; kill $p 2>/dev/null; end
# A refresh that hangs is ended at the limit, and the next one brings the list up to date.
echo 'set -g tmux_lives_landing_refresh_limit 1' > $fl/seams
__tcg_fl_room $fl/slow.fish
set flpids (jobs -p)
rm -f $fl/started; touch $fl/hang
for i in (seq 50); test -s $fl/started; and break; sleep 0.1; end
set -l flhang (test -s $fl/started; and echo 1; or echo 0)
rm -f $fl/hang
command tmux -L $sock new-session -d -s zz -c /tmp
set -a flhang (__tcg_screen_has =_landing-1: '* zz *' 70; and echo 1; or echo 0)
t "feel: a refresh that hangs is ended, with its process and file, and the next one brings the list up to date" "1 1 0 0" "$flhang $(__tcg_fl_left $fl 15)"
for p in $flpids; kill $p 2>/dev/null; end
rm -f $fl/seams
# A refresh process that fails: the app builds the rows itself, and no error text reaches its screen.
string replace -r '^( *)(case landing-rows)$' '$1$2; __tcg_nosuchcmd; echo FL stderr >&2; echo ran >> '$fl'/failed; return 1' < $lcat > $fl/fail.fish
__tcg_fl_room $fl/fail.fish
set flpids (jobs -p)
command tmux -L $sock new-session -d -s zz -c /tmp
set -l flfail (__tcg_screen_has =_landing-1: '* zz *' 50; and echo 1; or echo 0) (test -s $fl/failed; and echo 1; or echo 0)
set -a flfail (command tmux -L $sock capture-pane -p -t =_landing-1: | string match -er 'nosuchcmd|FL stderr' | count)
t "feel: a refresh process that fails leaves the list up to date and no text on the screen" "1 1 0" "$flfail"
for p in $flpids; kill $p 2>/dev/null; end
functions -e __tcg_fl_room __tcg_fl_slow __tcg_fl_left __tcg_copy __tcg_landing_from __tcg_conv __tcg_conv_lines
set -e __tcg_fl_n
rm -rf $fl $tmux_lives_claude_projects_dir
set -gx tmux_lives_project_cache $flcache
cleanup

# --- theme picker and switcher: a client that shrinks under the open popup; fish's own errors ---
# Both run through the real verb in a pane: a pane's size is what they read, and capture-pane cannot
# read a popup. The picker sources the engine from $__fish_config_dir: a throwaway config dir holds it.
set -l tpd /tmp/tcz-tpick-$fish_pid
mkdir -p $tpd/xdg/fish/conf.d $tpd/functions
ln -s $plugindir/conf.d/tmux-lives-install.fish $tpd/xdg/fish/conf.d/tmux-lives-install.fish
function __tcg_cap --argument-names pane --description 'the screen of <pane>, one row per line'
    command tmux -L $sock capture-pane -p -t $pane 2>/dev/null
end
function __tcg_framed --argument-names pane h tries --description 'poll (0.1 s steps) until <pane> shows a whole frame: ╭ on row 1, ╰ on row <h>'
    for i in (seq $tries)
        set -l s (__tcg_cap $pane)
        string match -q '╭*' -- "$s[1]"; and string match -q '╰*' -- "$s[$h]"; and return 0
        sleep 0.1
    end
    return 1
end
function __tcg_shape --argument-names pane --description '"<rows that are frame rows exactly 52 wide> <the selected scheme>" on <pane>'
    set -l s (__tcg_cap $pane)
    set -l ok 0
    for r in $s
        string match -qr '^[╭│├╰]' -- $r; and test (string length --visible -- $r) -eq 52; and set ok (math $ok + 1)
    end
    echo $ok (string match -rg '^│▌[▇ ]+ (\S.*?)\s*│$' -- $s)
end

# (a) Shrink above the floor, below it, narrower than the frame, and back.
fresh_server
set -l tpw (command tmux -L $sock new-session -d -s thp -x 52 -y 40 -P -F '#{window_id} #{pane_id}' env XDG_CONFIG_HOME=$tpd/xdg fish --no-config $lcat theme-picker | string split ' ')
set -l tpp $tpw[2]
set -l tpa1 (__tcg_framed $tpp 40 300; and echo 1; or echo 0)      # a cold render cache takes seconds
command tmux -L $sock resize-window -t $tpw[1] -x 52 -y 30
sleep 0.3
command tmux -L $sock send-keys -t $tpp Down
set -l tpa2 (__tcg_framed $tpp 30 30; and echo 1; or echo 0)
set -l tpa3 (__tcg_shape $tpp)
t "theme picker: shrunk from 40 to 30 rows, one step repaints the whole frame at 30 (╭ row 1, ╰ row 30, 30 frame rows 52 wide, the step landed)" "1 1 30 mono bright" "$tpa1 $tpa2 $tpa3"
# The key that wakes it after a resize was pressed on the old frame and still acts (to analogous centre);
# keys while the message shows do nothing.
command tmux -L $sock resize-window -t $tpw[1] -x 52 -y 20
sleep 0.3
command tmux -L $sock send-keys -t $tpp Down
__tcg_screen_has $tpp '*window too short*' 30
command tmux -L $sock send-keys -t $tpp Down
sleep 0.5
set -l tpb (__tcg_cap $tpp)
set -l tpbframe (string match -r '^[╭│├╰]' -- $tpb | count)
t "theme picker: below the floor it shows the open-time message and no frame, and a key leaves it there" " tmux-lives: window too short for the theme picker| (needs 25 rows, has 20)|0" "$tpb[1]|$tpb[2]|$tpbframe"
command tmux -L $sock resize-window -t $tpw[1] -x 52 -y 34
set -l tpc1 (__tcg_framed $tpp 34 30; and echo 1; or echo 0)
set -l tpc2 (__tcg_shape $tpp)
t "theme picker: grown back above the floor, the frame returns without a key (╭ row 1, ╰ row 34, 34 frame rows; the key sent under the message did nothing)" "1 34 analogous centre" "$tpc1 $tpc2"
command tmux -L $sock resize-window -t $tpw[1] -x 40 -y 34
sleep 0.3
command tmux -L $sock send-keys -t $tpp Down
__tcg_screen_has $tpp '*too narrow*' 30
set -l tpn (__tcg_cap $tpp)
set -l tpnw 0
for r in $tpn; test (string length --visible -- $r) -gt $tpnw; and set tpnw (string length --visible -- $r); end
t "theme picker: narrower than its frame it says so, cut to the pane's 40 columns" " tmux-lives: window too narrow for the …| (needs 52 columns, has 40)|40" "$tpn[1]|$tpn[2]|$tpnw"
command tmux -L $sock resize-window -t $tpw[1] -x 52 -y 34
__tcg_framed $tpp 34 30
# In the seed editor the fixed part of the frame is taller: a resize there sizes the list for it.
command tmux -L $sock send-keys -t $tpp b
__tcg_screen_has $tpp '*channel*' 30
command tmux -L $sock resize-window -t $tpw[1] -x 52 -y 30
sleep 0.3
command tmux -L $sock send-keys -t $tpp Down
set -l tpe1 (__tcg_framed $tpp 30 30; and echo 1; or echo 0)
set -l tpe2 (__tcg_shape $tpp)
t "theme picker: resized in the seed editor, the frame is still exactly 30 rows (╭ row 1, ╰ row 30, 30 frame rows)" "1 30 analogous split" "$tpe1 $tpe2"
command tmux -L $sock send-keys -t $tpp b
__tcg_screen_has $tpp '*b seed*' 30
# Below the floor: the Down that wakes the picker acts on the frame it last showed, as any waking key does;
# the Enter pressed while the message shows does nothing, and Esc leaves through the normal close, which
# reverts a live preview first.
command tmux -L $sock send-keys -t $tpp a
set -l tpprev ''
for i in (seq 50)
    set tpprev (command tmux -L $sock show -gv status-style 2>/dev/null | string match -rg '^bg=(#[^,]+)')
    test -n "$tpprev"; and break
    sleep 0.1
end
set -l tpwant (__tmux_lives_theme_render_cached '#3a3a3a' mono 0.55 0.11 0.50 deep)[1]
command tmux -L $sock resize-window -t $tpw[1] -x 52 -y 20
sleep 0.3
command tmux -L $sock send-keys -t $tpp Down
__tcg_screen_has $tpp '*window too short*' 30
command tmux -L $sock send-keys -t $tpp Enter
sleep 0.5
set -l tpstill (__tcg_screen_has $tpp '*window too short*' 1; and echo 1; or echo 0)
command tmux -L $sock send-keys -t $tpp Escape
set -l tpgone 0
for i in (seq 50)
    contains -- $tpp (command tmux -L $sock list-panes -a -F '#{pane_id}' 2>/dev/null); or begin; set tpgone 1; break; end
    sleep 0.1
end
set -l tpafter (command tmux -L $sock show -gv status-style 2>/dev/null | string match -rg '^bg=(#[^,]+)')
set -l tpd1 (test -n "$tpwant"; and test "$tpprev" != "$tpwant"; and echo 1; or echo 0)
t "theme picker: below the floor Enter does nothing, and Esc reverts the live preview to the opening theme and closes" "1 1 1 $tpwant" "$tpd1 $tpstill $tpgone $tpafter"
cleanup

# (b) Stray output: a copy of the categorizer whose loop raises a fish error after every paint. fish writes
# its own errors past any in-process redirect, so only a process-level one keeps them off the screen.
set -l tpcopy $tpd/functions/tmux-categorize.fish
string replace -- '__tcz_popup_emit $lines' '__tcz_popup_emit $lines; __tcg_probe_nosuchcmd' < $lcat > $tpcopy
set -l tpinj (string match -e '__tcg_probe_nosuchcmd' < $tpcopy | count)
fresh_server
set -l tsw (command tmux -L $sock new-session -d -s thq -x 52 -y 40 -P -F '#{window_id} #{pane_id}' env XDG_CONFIG_HOME=$tpd/xdg fish --no-config $tpcopy theme-picker | string split ' ')
__tcg_screen_has $tsw[2] '*esc close*' 300
command tmux -L $sock send-keys -t $tsw[2] Down
sleep 1.5                                       # past the self-heal repaint, which the error would follow again
set -l tss (__tcg_cap $tsw[2])
set -l tssleak (string match -e 'nosuchcmd' -- $tss | count)
set -l tsstop (string sub -l 1 -- "$tss[1]")
set -l tsssel (string match -rg '^│▌[▇ ]+ (\S.*?)\s*│$' -- $tss)
t "theme picker: a fish error in its loop never reaches the screen (injected once; ╭ on row 1 after a step; no error text; the step landed)" "1 ╭ 0 mono bright" "$tpinj $tsstop $tssleak $tsssel"
cleanup

# (c) The session switcher (the landing app in switch mode): the same shrink, 120x40 to 80x30. At 80 columns the
# list is 33 wide and the legend is cut in d detach.
# Only two shell sessions, sw (the switcher, [current], the pointer starts on it) and zz, never attached: the list
# is sw then zz whatever the suite's cwd is called, so the step moves to zz, whose pane is the preview.
fresh_server
command tmux -L $sock new-session -d -s zz -c /tmp sh -c "printf 'ZZ-PREVIEW\n'; exec sh"
command tmux -L $sock kill-session -t =0
set -l sww (command tmux -L $sock new-session -d -s sw -x 120 -y 40 -c /tmp -P -F '#{window_id} #{pane_id}' fish --no-config $lcat landing switch '' | string split ' ')
__tcg_screen_has $sww[2] '*SWITCHING*' 50
set -l sw0 (__tcg_cap $sww[2] | string match -rg '^'"$__tcz_landing_frame_glyphs[5]"' (\S+)')
command tmux -L $sock resize-window -t $sww[1] -x 80 -y 30
sleep 0.3
command tmux -L $sock send-keys -t $sww[2] Down
__tcg_screen_has $sww[2] '*ZZ-PREVIEW*' 30
set -l sws (__tcg_cap $sww[2])
set -l swsel (string match -rg '^'"$__tcz_landing_frame_glyphs[5]"' (\S+)' -- $sws)
set -l swdiv 0
set -l swinlist 0
for r in $sws[3..30]
    set -l c34 (string sub -s 34 -l 1 -- $r)
    contains -- "$c34" $__tcz_landing_frame_glyphs[2..3]; and set swdiv (math $swdiv + 1)
    string match -q '*↑↓*' -- (string sub -l 33 -- $r); and set swinlist (math $swinlist + 1)
end
set -l swlw (string repeat -n 79 -- "$__tcz_landing_frame_glyphs[4]")
set -l swline (test "$sws[1]" = "$swlw"; and echo 1; or echo 0)
set -l swhead (string match -qr '^ SWITCHING  ↑↓ move ' -- "$sws[2]"; and echo 1; or echo 0)
set -l swtop (string match -qr '^╭── ' -- "$sws[4]"; and echo 1; or echo 0)
t "switcher: shrunk to 80x30, one step draws at the new size (the top line on row 1; the legend on row 2, not in the list on rows 3-30; the list's top rule on row 4; the junction and the divider at column 34 on rows 3-30; the step moved sw to zz)" "1 1 1 0 28 sw>zz" "$swline $swhead $swtop $swinlist $swdiv $sw0>$swsel"
command tmux -L $sock send-keys -t $sww[2] Escape
cleanup

# (d) A page key steps one frame height less one row: in a 10-row pane the frame is 7 rows, so a page is 6.
# Twelve shell sessions p10-p21 and the switcher's own sw, none attached: general lists them by name, sw last.
fresh_server
for i in (seq 10 21)
    command tmux -L $sock new-session -d -s p$i -c /tmp sh
end
command tmux -L $sock kill-session -t =0
set -l pgw (command tmux -L $sock new-session -d -s sw -x 80 -y 10 -c /tmp -P -F '#{window_id} #{pane_id}' fish --no-config $lcat landing switch '' | string split ' ')
__tcg_screen_has $pgw[2] '*SWITCHING*' 50
set -l pgseen (__tcg_cap $pgw[2] | string match -rg '^'"$__tcz_landing_frame_glyphs[5]"' (\S+)')
for k in PageUp PageUp PageDown
    set -l was $pgseen[-1]
    command tmux -L $sock send-keys -t $pgw[2] $k
    set -l now $was
    for i in (seq 30)
        set now (__tcg_cap $pgw[2] | string match -rg '^'"$__tcz_landing_frame_glyphs[5]"' (\S+)')
        test -n "$now"; and test "$now" != "$was"; and break
        sleep 0.1
    end
    set -a pgseen "$now"
end
t "switcher: a page key steps one frame height less one row (a 10-row pane: a 7-row frame, so 6 rows; from sw: PgUp, PgUp, PgDn)" "sw p16 p10 p16" "$pgseen"
command tmux -L $sock send-keys -t $pgw[2] Escape
cleanup
rm -rf $tpd
functions -e __tcg_cap __tcg_framed __tcg_shape
functions -e __tcg_screen_has __tcg_client_on __tcg_wait_detached __tcg_on __tcg_wiring __tcg_ready

# --- hygiene: this suite's own shim dir ------------------------------------
# $shimdir holds a COMPILED fake `claude` and was never removed — 43 stale dirs
# had accumulated on the dev host across two days. Same class as the socket leak
# swept in 3e40826, and the same fail-closed shape: an empty $fish_pid would make
# this a much broader path, and $fish_pid is fish-protected so it cannot be
# empty, but the guard encodes the invariant rather than relying on that.
if test -n "$fish_pid"; and string match -qr '^/tmp/tcz-shim-[0-9]+$' -- "$shimdir"
    rm -rf $shimdir
end
t "hygiene: this run leaves no shim dir behind" 0 (test -e "$shimdir"; and echo 1; or echo 0)

# --- hygiene: this suite's own tmux socket files ----------------------------
# Every `-L` server this file starts is killed by its own test, but killing a
# tmux server does not unlink its SOCKET FILE — unlike test-tmux-install.fish,
# this suite has never swept them, and they had accumulated into the hundreds
# in /tmp/tmux-<uid>/ (plus two live orphaned servers from earlier interrupted
# runs). Mirrors the sweep at the end of test-tmux-install.fish exactly: every
# socket this suite creates carries $fish_pid (this re-exec'd process's own
# pid) as a `-$fish_pid` suffix, so the glob cannot touch another run's files,
# `neurotest*` (a different project's sockets), or the user's own `default`.
set -l __tcg_sockdir /tmp/tmux-(id -u)
# FAIL CLOSED before globbing. If $fish_pid were ever empty, `*-$fish_pid`
# collapses to `*-` and would no longer be scoped to this run at all — a
# directory-wide sweep would then risk the user's live `default` socket.
# $fish_pid is a fish-protected special variable and cannot currently be
# empty, but the guard encodes the invariant rather than relying on that,
# same fail-closed shape as the install suite's own sweep.
if test -z "$fish_pid"; or test -z "$__tcg_sockdir"
    echo "FATAL: refusing to sweep sockets without a pid-scoped glob" >&2
    exit 1
end
rm -f $__tcg_sockdir/*-$fish_pid 2>/dev/null
# Self-checking: prove the sweep actually matched this run's names rather
# than silently globbing nothing (the failure mode that let the original
# leak in test-tmux-install.fish go unnoticed for so long).
set -l __tcg_leftover (count (string match -r ".*$fish_pid.*" -- (ls $__tcg_sockdir 2>/dev/null)))
t "hygiene: this run leaves no tmux socket files behind" 0 $__tcg_leftover

# --- hygiene: this suite's own render-cache seam dir ------------------------
# picker-render-cost Task 3: remove the whole-file render-cache seam dir set
# at the top of this file, and prove the REAL default cache directory was
# never touched (same before/after isolation-bracket idiom test-tmux-install.
# fish's own Task 2 section already uses).
rm -rf $__tcg_rc_dir
set -l __tcg_real_rc_existed_after (test -d "$__tcg_real_rc_dir"; and echo yes; or echo no)
t "isolation: real cache dir existence unchanged by this suite" "$__tcg_real_rc_existed_before" "$__tcg_real_rc_existed_after"

# --- hygiene: this suite's own claude-project-discovery seams ---------------
# Drop the seams set at the top, then look for this run's footprint in the REAL project cache. Its mtime
# proves nothing: every landing app on this host rewrites it. A leak from this run shows as either
# - a row (in the file or a stray <cache>.XXXXXX temp) whose transcript dir is under this run's seam root,
#   or whose folder is one of this run's /tmp fixtures, or
# - a cache that had rows and now has none: discovery over an empty seam root writes an empty file.
# The hidden-projects file beside the cache is checked for the same rows; its folder is a row's first field.
rm -rf "$tmux_lives_claude_projects_dir" "$tmux_lives_project_cache"
set -e tmux_lives_claude_projects_dir
set -e tmux_lives_project_cache
function __tcg_proj_leaks --argument-names cache root fre --description 'print each row of <cache>, or of a temp beside it, that this run wrote (transcript dir under <root>, the seam, or a folder -- a row'"'"'s first or last field -- matching <fre>, this suite'"'"'s own fixtures), then "checked"'
    if test -z "$cache"; or test -z "$root"; or test -z "$fre"; or test -z "$fish_pid"
        echo "refusing: no file, seam root, fixture pattern or pid to match on"; return
    end
    for f in $cache $cache.*
        test -f $f; or continue
        test $f = $cache; or string match -rq '\.[A-Za-z0-9]{6}$' -- $f; or continue
        # A production temp can vanish between the glob and the read: skip it, but report one it cannot read.
        test -r $f; or begin; test -e $f; and echo "$f: unreadable"; continue; end
        cat $f 2>/dev/null | while read -l line
            set -l r (string split \t -- $line)
            string match -q -- "$root/*" "$r[1]"; or string match -rq -- $fre "$r[1]"; or string match -rq -- $fre "$r[-1]"; or continue
            echo "$f: $line"
        end
    end
    echo checked
end
set -l __tcg_proj_fre "^/tmp/tc[zg]-[^/]*-$fish_pid(/|\$)"
# Positive control: a stray temp holding one row from the seam and one fixture folder, beside a real row.
set -l lk /tmp/tcg-leakprobe-$fish_pid.tsv
printf '# tmux-lives projects v2\n/home/u/.claude/projects/-real\t1\t/home/u/real\n/home/u/.claude/projects/-tmp\t4\t/tmp/claude-1000/x/scratchpad-%s\n/home/u/.claude/projects/-v2\t5\t5\t/home/u/v2\n' $fish_pid > $lk
printf '%s/-x\t2\t/elsewhere\n/home/u/.claude/projects/-y\t3\t/tmp/tcz-y-%s\n/home/u/.claude/projects/-z\t6\t6\t/tmp/tcz-z-%s\n' $__tcg_proj_root $fish_pid $fish_pid > $lk.Ab12Cd
set -l lkout (__tcg_proj_leaks $lk $__tcg_proj_root $__tcg_proj_fre)
t "isolation: the leak check finds this run's three rows (old and v2 shapes) in a stray temp and passes real ones, even a /tmp one ending in this pid" "4 checked" "$(count $lkout) $lkout[-1]"
rm -f $lk $lk.Ab12Cd
set -l __tcg_rows_after (cat "$__tcg_real_proj_cache" 2>/dev/null | string match -v -- '#*' | count)
set -l __tcg_emptied unknown
if string match -qr '^[0-9]+$' -- "$__tcg_real_proj_rows_before"
    set __tcg_emptied no
    test $__tcg_real_proj_rows_before -gt 0; and test $__tcg_rows_after -eq 0; and set __tcg_emptied yes
end
t "isolation: the real project cache was not emptied or removed by this suite" no "$__tcg_emptied"
set -l __tcg_leaks (__tcg_proj_leaks "$__tcg_real_proj_cache" "$__tcg_proj_root" $__tcg_proj_fre)
t "isolation: the real project cache and its temps hold no row from this suite" checked "$__tcg_leaks"
# The seams are unset, so this is the real hidden-projects file. Positive control: a scratch copy of it with a
# fixture folder planted, beside a real one.
set -l __tcg_real_hidden (__tcz_claude_project_hidden)
set -l hk /tmp/tcg-hiddenprobe-$fish_pid.tsv
cat "$__tcg_real_hidden" 2>/dev/null > $hk
printf '/home/u/real\t1\n/tmp/tcz-hk-%s/p\t2\n' $fish_pid >> $hk
set -l hkout (__tcg_proj_leaks $hk $__tcg_proj_root $__tcg_proj_fre)
t "isolation: the leak check finds a fixture folder planted in a copy of the real hidden-projects file and passes a real one" "2 1 checked" "$(count $hkout) $(string match -q -- "*/tmp/tcz-hk-$fish_pid/p*" $hkout[1]; and echo 1; or echo 0) $hkout[-1]"
rm -f $hk
set -l __tcg_hleaks (__tcg_proj_leaks "$__tcg_real_hidden" "$__tcg_proj_root" $__tcg_proj_fre)
t "isolation: the real hidden-projects file and its temps hold no row from this suite" checked "$__tcg_hleaks"
functions -e __tcg_proj_leaks

if test $FAIL -eq 0
    echo "ALL PASS"; exit 0
else
    echo "SOME FAILED"; exit 1
end
