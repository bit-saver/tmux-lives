#!/usr/bin/env fish
# Tests for the pure popup-switcher helpers in functions/tmux-categorize.fish.
# Run: fish tests/test-tmux-popup.fish
# Pure tests only — sources the script with tmux_categorize_test set (no gcc, no real tmux).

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
set -g plugindir (path resolve (status dirname)/..)

function t --description 'assert: t <desc> <expected> <actual>'
    if test "$argv[2]" = "$argv[3]"
        echo "ok   - $argv[1]"
    else
        echo "FAIL - $argv[1]: expected [$argv[2]] got [$argv[3]]"
        set -g FAIL 1
    end
end

# strip SGR escapes so we can assert on visible width/content
function vis --description 'strip ANSI SGR from argv[1]'
    string replace -ra '\x1b\[[0-9;]*m' '' -- "$argv[1]"
end

set -g tmux_categorize_test 1
source $plugindir/functions/tmux-categorize.fish
# The legend shows the launch option from the per-pass memo: loaded and empty here, so that no paint asks a real server.
set -g __tcz_tmux_loaded 1
# The preview names the commands that continue and resume Claude, which a refresh puts there.
set -g __tcz_tmux_g_continue 'claude --continue'; set -g __tcz_tmux_g_resume 'claude --resume'

# ---------------------------------------------------------------------
# __tcz_popup_layout: cols -> "listwidth previewwidth"
# ---------------------------------------------------------------------
t "layout 80 -> list 33, prev 46"   "33 46" (__tcz_popup_layout 80)
t "layout 120 -> list clamped 40"   "40 79" (__tcz_popup_layout 120)
t "layout 50 (narrow) -> no preview" "50 0" (__tcz_popup_layout 50)
t "layout 0/invalid -> defaults 80" "33 46" (__tcz_popup_layout 0)

# ---------------------------------------------------------------------
# __tcz_popup_truncate
# ---------------------------------------------------------------------
t "truncate long adds ellipsis" "hell…" (__tcz_popup_truncate "hello world" 5)
t "truncate exact unchanged"    "hello" (__tcz_popup_truncate "hello" 5)
t "truncate short unchanged"    "hi"    (__tcz_popup_truncate "hi" 5)
t "truncate width 1 -> ellipsis" "…"    (__tcz_popup_truncate "hello" 1)
# wide characters occupy 2 display COLUMNS but count as 1 char: truncation must bound
# columns, not char count. Regression: a ✅-banner session overflowed the preview pane
# by 1 col, wrapping the row and scrolling the whole popup frame.
t "truncate bounds columns (emoji in window)" ok \
    (test (string length --visible (__tcz_popup_truncate "aaaaa✅bbbbb" 7)) -le 7; and echo ok; or echo OVER)
t "truncate bounds columns (CJK)"             ok \
    (test (string length --visible (__tcz_popup_truncate "日本語テストです" 6)) -le 6; and echo ok; or echo OVER)
t "truncate wide char straddling boundary"    ok \
    (test (string length --visible (__tcz_popup_truncate "abc✅def" 5)) -le 5; and echo ok; or echo OVER)

# ANSI-aware: SGR escapes are zero-width, never split, reset before the …
set -g E (printf '\e')
set -g T_FIT (printf '\e[31mhi\e[0m')
t "trunc keeps fitting colored text verbatim" "$T_FIT" (__tcz_popup_truncate "$T_FIT" 10)
set -g T_LONG (printf '\e[31mabcdefghij\e[0m')
set -g T_CUT (__tcz_popup_truncate "$T_LONG" 5)
t "trunc honors visible width (5) ignoring escapes" 5 (string length --visible -- "$T_CUT")
t "trunc resets colour before …" yes (printf '%s' "$T_CUT" | string match -qr '\x1b\[0m…$'; and echo yes; or echo no)
t "trunc leaves no broken escape" "abcd…" (vis "$T_CUT")
# characterization (pins exact output across the perf rewrite of the slow path)
t "trunc plain long -> budget+…"        "abcdefghi…"           (__tcz_popup_truncate "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJ" 10)
t "trunc keeps SGR runs before the cut" (printf 'aaa\e[31mbb\e[0m…')  (__tcz_popup_truncate (printf 'aaa\e[31mbbbbbbbbbb\e[0mccc') 6)
t "trunc wide chars after an SGR run"   (printf '\e[32m日本\e[0m…')    (__tcz_popup_truncate (printf '\e[32m日本語テストです') 6)
# perf guard: truncate must NOT cost O(line length) with per-char builtin calls. The
# wall-clock timing of this (<300ms/50 calls on a heavy colored line) moved to the
# hand-run tests/truncate-perf.fish (chore-hygiene item 2) -- it flaked ~2 runs in 3
# under normal host load, which does not belong in the gate. Run it by hand: fish
# tests/truncate-perf.fish.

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
set -g L (printf '%s\n' $FX | __tcz_popup_list_lines 40 -1 '')
set -l lw
for l in $L; set -a lw (string length --visible -- (vis "$l")); end
t "v4 list: 12 lines, every one 40 columns" "12 40" "$(count $L) $(printf '%s\n' $lw | sort -u | string join ,)"
t "v4 list: records each row's line and the first line its window keeps (its section or box rule when it opens one)" "2 3 5 6 8 10 12|1 3 4 6 7 9 11" "$__tcz_pl_line|$__tcz_pl_first"
function __tcp_cell --argument-names line col --description '"<256-color><glyph>" at visible column <col> of <line>: the last 38;5;N set before it, - after a reset'
    set -l fg -; set -l c 0
    for tok in (string match -ar '\e\[[0-9;]*m|[^\e]' -- "$line")
        if string match -qr '^\e\[' -- "$tok"
            set -l n (string match -rg '38;5;([0-9]+)' -- "$tok")
            test -n "$n"; and set fg $n
            string match -qr '^\e\[(0|39)?m$' -- "$tok"; and set fg -
            continue
        end
        set c (math $c + 1)
        test $c -eq $col; and echo "$fg$tok"; and return 0
    end
    return 1
end
# Every line's first column (a section's rail or its rule's corner) and its 39th (a right rail or a rule's ╮).
set -l lc1; set -l lc39
for l in $L
    set -a lc1 (__tcp_cell $l 1)
    set -a lc39 (__tcp_cell $l 39)
end
t "v4 list: the left rail -- green down general, orange down the whole claude section" "2╭ 2│ 2│ 208╭ 208│ 208│ 208│ 208│ 208│ 208│ 208│ 208│" "$lc1"
t "v4 list: the right rail -- green beside general, orange beside the live sessions and every directory box, gray beside the older box, which ends at its row" "2╮ 2│ 2│ 208╮ 208│ 208│ 208╮ 208│ 208╮ 208│ 245╮ 245│" "$lc39"
t "v4 list: the claude rule opens the section, bold orange, its ╮ two columns in" 1 (string match -qr '^\e\[1;38;5;208m╭── claude ─+╮\e\[0m $' -- $L[4]; and echo 1; or echo 0)
t "v4 list: the live sessions sit directly under the claude rule, in no box, markers just inside the right rail" "1 1" "$(string match -qr '^│ cp · task +\[here\] │ $' -- (vis $L[5]); and echo 1; or echo 0) $(string match -qr '^│ cw +\[attached\] │ $' -- (vis $L[6]); and echo 1; or echo 0)"
t "v4 list: a box rule: its name centered, ╮ two columns in" "│ "(string repeat -n 13 ─)" projects "(string repeat -n 13 ─)"╮ " (vis $L[7])
t "v4 list: the box rule is bold orange" 1 (string match -q -- '*1;38;5;208m*' $L[7]; and echo 1; or echo 0)
t "v4 list: the next box's rule follows its last member directly, its own name centered" "│ "(string repeat -n 12 ─)" workspace "(string repeat -n 13 ─)"╮ " (vis $L[9])
t "v4 list: the older box rule is wordless" "│ "(string repeat -n 36 ─)"╮ " (vis $L[11])
t "v4 list: ... and bold gray 245" 1 (string match -q -- '*1;38;5;245m*' $L[11]; and echo 1; or echo 0)
t "v4 list: the older row reads ▸ older (3) in gray 247" 1 (string match -q -- '*38;5;247m▸ older (3)*' $L[12]; and echo 1; or echo 0)
t "v4 list: nothing follows the older row: the list ends on it" 1 (string match -qr '^│ ▸ older \(3\) +│ $' -- (vis $L[-1]); and echo 1; or echo 0)
t "v4 list: the general rule opens general, bold green, its ╮ two columns in" 1 (string match -qr '^\e\[1;38;5;2m╭── general ─+╮\e\[0m $' -- $L[1]; and echo 1; or echo 0)
t "v4 list: general rows sit between the green rails, a marker just inside the right one" "1 1" "$(string match -qr '^│ g1 +│ $' -- (vis $L[2]); and echo 1; or echo 0) $(string match -qr '^│ g2 +\[attached\] │ $' -- (vis $L[3]); and echo 1; or echo 0)"
t "v4 list: an idle project is muted -- its name, then its age" 1 (string match -q -- '*38;5;247mpi*38;5;243m · 2d*' $L[8]; and echo 1; or echo 0)
set -l nobot 1
for l in $L; string match -qr '[╰╯└┘]' -- $l; and set nobot 0; end
t "v4 list: no bottom borders anywhere" 1 $nobot
# Folded: the claude section ends in the gray inactive box.
set -l FXF $FX[1..4] (printf 'inactive\tinactive\t0\tprojects 1 · workspace 1 · older 3\t▸ inactive (5)')
set -l LF (printf '%s\n' $FXF | __tcz_popup_list_lines 40 -1 '')
set -l lfrule (string match -q -- '*1;38;5;245m*' $LF[7]; and echo 1; or echo 0)
set -l lfrow (string match -q -- '*38;5;247m▸ inactive (5)*' $LF[8]; and echo 1; or echo 0)
t "v4 list: folded, 8 lines -- the inactive box's wordless bold gray rule, then its row in gray 247 with a gray right rail, and nothing after it" "8 │ "(string repeat -n 36 ─)"╮  1 1 245│" "$(count $LF) $(vis $LF[7]) $lfrule $lfrow $(__tcp_cell $LF[8] 39)"

function __tcp_bg --argument-names line role --description 'the columns of <line> whose background is __tcz_theme <role>, as runs: "3-4", "2,5"; - when none, ? for an unknown role'
    set -l want (__tcz_theme $role)
    test -n "$want"; or begin; echo '?'; return; end
    set -l cur ''; set -l col 0; set -l runs; set -l a 0; set -l b 0
    for tok in (string match -ar '\e\[[0-9;]*m|[^\e]' -- "$line")
        if string match -qr '^\e\[' -- "$tok"
            string match -qr '^\e\[48;' -- "$tok"; and set cur $tok
            string match -qr '^\e\[(0|49)?m$' -- "$tok"; and set cur ''
            continue
        end
        set col (math $col + 1)
        if test "$cur" = "$want"
            test $a -eq 0; and set a $col
            set b $col
        else if test $a -gt 0
            set -a runs $a-$b; set a 0
        end
    end
    test $a -gt 0; and set -a runs $a-$b
    set -q runs[1]; or set runs -
    string join , (string replace -r '^(\d+)-\1$' '$1' -- $runs)
end
# The pointer glyph is the frame glyph list's fifth entry, and every match below reads it from there: an empty one
# would pass each of them, and an ASCII one could be a glob or regex metacharacter.
set -l ptrw (string length --visible -- "$__tcz_landing_frame_glyphs[5]")
t "v4 list: the pointer glyph is set, one column wide, none of the rail, the current session's ❯ or a fold row's ▸, and not ASCII" "1 0 0" "$ptrw $(contains -- "$__tcz_landing_frame_glyphs[5]" │ ❯ ▸ ''; and echo 1; or echo 0) $(string match -qr '^[\x00-\x7f]*$' -- "$__tcz_landing_frame_glyphs[5]"; and echo 1; or echo 0)"
t "theme: the chooser's band is lighter than the background, its edge a half-tone between the two" (printf '\e[48;2;48;48;42m \e[48;2;44;44;38m') "$(__tcz_theme band) $(__tcz_theme band-edge)"
# The pointer takes the left rail's cell in its section's color, on the plain background. The band lies behind the
# row's text: to the name's end on a row with no marker (g1, pi · 2d, ▸ older (3)), to the text area's end on one
# with (cp). The cell before it and the cell after it are the band's half-tone edge.
set -l Ls (printf '%s\n' $FX | __tcz_popup_list_lines 40 0 '')
set -l Lsc (printf '%s\n' $FX | __tcz_popup_list_lines 40 2 '')
set -l Lsp (printf '%s\n' $FX | __tcz_popup_list_lines 40 4 '')
set -l Lso (printf '%s\n' $FX | __tcz_popup_list_lines 40 6 '')
set -l lsel
for l in $Ls[2] $Lsc[5] $Lsp[8] $Lso[12]
    set -a lsel (__tcp_cell $l 1) (__tcp_bg $l band) (__tcp_bg $l band-edge)
end
t "v4 list: the pointer -- green in general, orange on a live session, a project and the older row; the band from the text's first column to its last character, a half-tone cell on each end" "2$__tcz_landing_frame_glyphs[5] 3-4 2,5 208$__tcz_landing_frame_glyphs[5] 3-37 2,38 208$__tcz_landing_frame_glyphs[5] 3-9 2,10 208$__tcz_landing_frame_glyphs[5] 3-13 2,14" "$lsel"
# A name that fills the text area: the edge after it is the gap cell. A row off the pointer has no band and no edge.
set -l lfull (__tcz_popup_list_row 40 1 '' (printf 'full\tgeneral\t0\t0\t%s' (string repeat -n 35 x)))
t "v4 list: a name that fills the text area -- the band to its end, the gap cell its edge, the right rail plain" "3-37 2,38 40" "$(__tcp_bg $lfull band) $(__tcp_bg $lfull band-edge) $(string length --visible -- (vis $lfull))"
t "v4 list: a row off the pointer has no band and no edge" "- -" "$(__tcp_bg $L[2] band) $(__tcp_bg $L[2] band-edge)"
set -l lselw
for l in $Ls[2] $Lsc[5] $Lsp[8] $Lso[12]; set -a lselw (string length --visible -- (vis "$l")); end
t "v4 list: a row under the pointer keeps the width" "40 40 40 40" "$lselw"
set -l Lc (printf '%s\n' $FX | __tcz_popup_list_lines 40 0 cw)
t "v4 list: the current session off the pointer: a yellow ❯ in the rail cell, a yellow [current] just inside the right rail" 1 (string match -qr '^❯ cw +\[current\] │ $' -- (vis $Lc[6]); and string match -q -- (printf '\e[38;5;179m❯')'*' $Lc[6]; and string match -q -- (printf '*\e[38;5;179m[current]')'*' $Lc[6]; and echo 1; or echo 0)
set -l Lcs (printf '%s\n' $FX | __tcz_popup_list_lines 40 3 cw)
t "v4 list: the current session under the pointer: the pointer takes the rail cell, the name stays yellow, [current] goes dim" 1 (string match -q -- "$__tcz_landing_frame_glyphs[5] cw *[current] │ " (vis $Lcs[6]); and string match -q -- (printf '*\e[38;5;179mcw')'*' $Lcs[6]; and string match -q -- (printf '*\e[2m[current]')'*' $Lcs[6]; and echo 1; or echo 0)
set -l lcsptr (__tcp_cell $Lcs[6] 1)
t "v4 list: on the current session the pointer is yellow, not its section's orange" "179$__tcz_landing_frame_glyphs[5]" "$lcsptr"
set -l lrow (__tcz_popup_list_row 40 1 '' $FX[1])
t "v4 list: the drawer draws a row as the list does (selected, live)" "$Ls[2]" "$lrow"
# Only a live row can be current: the gray rows and an idle project never take the marker, even when a session shares the name.
function __tcp_iscur --description '1 when argv[1] carries [current] or the current session'"'"'s ❯, else 0'
    string match -q -- '*[current]*' "$argv[1]"; or string match -q -- '*❯*' "$argv[1]"; and echo 1; or echo 0
end
set -l cgO (__tcp_iscur (vis (__tcz_popup_list_row 40 0 older (printf 'older\tolder\t0\t3\tolder (3)'))))
set -l cgI (__tcp_iscur (vis (__tcz_popup_list_row 40 0 inactive (printf 'inactive\tinactive\t0\tolder 3\t▸ inactive (3)'))))
set -l cgP (__tcp_iscur (vis (__tcz_popup_list_row 40 0 cp (printf 'cp\tprojects\t0\t0\tcp · 2d'))))
set -l cgL (__tcp_iscur (vis (__tcz_popup_list_row 40 0 older (printf 'older\tgeneral\t0\t0\tolder'))))
set -l cgB (__tcp_iscur (vis (__tcz_popup_list_row 40 0 cp (printf 'cp\tclaude\t0\t0\tcp'))))
t "v4 list: only a live row is current -- not the older row (a session named older is current), not the inactive row (a session named inactive is current), not an idle project of the same name; a live row, either section, is" "0 0 0 1 1" "$cgO $cgI $cgP $cgL $cgB"
functions -e __tcp_iscur
# Narrow and long: rows truncate with …, a marker that leaves the name no room is dropped, and every line keeps the width.
set -l LN (printf '%s\n' (printf 'averylongsessionname\tclaude\t1\t0\taverylongsessionname') (printf 'averylongsession2\tgeneral\t1\t0\taverylongsession2') | __tcz_popup_list_lines 12 0 '')
set -l lnw
for l in $LN; set -a lnw (string length --visible -- (vis "$l")); end
t "v4 list: at 12 columns every line keeps the width (4 lines)" "4 12" "$(count $LN) $(printf '%s\n' $lnw | sort -u | string join ,)"
t "v4 list: a narrow row drops its marker and truncates its name" 1 (string match -q -- '*…*' (vis $LN[2]); and not string match -q -- '*attached*' (vis $LN[2]); and echo 1; or echo 0)
set -l LL (printf 'supercalifragilistic\tclaude\t1\t0\tsupercalifragilisticexpialidocious\n' | __tcz_popup_list_lines 30 -1 '')
t "v4 list: a long live name truncates with … and keeps its marker before the right rail" "30 1" "$(string length --visible -- (vis $LL[2])) $(string match -qr '….*\[attached\] │ $' -- (vis $LL[2]); and echo 1; or echo 0)"
set -l LE (printf 'sx\tgeneral\t0\t0\tok✅done\n' | __tcz_popup_list_lines 20 0 '')
t "v4 list: a wide-character name keeps the row 20 columns" 20 (string length --visible -- (vis $LE[2]))
# v4.1: a parked row (a session in a Claude project with no claude running) is a claude-section row in no box:
# its name faint, [exited] flush right and faint, before the row's other marker.
set -l pkrow (printf 'pk\tparked\t0\t0\ttmux-lives')
set -l pkgot (__tcz_popup_list_row 40 0 '' "$pkrow")
set -l pkwant (printf '\e[38;5;208m│\e[39m \e[2mtmux-lives\e[22m%s \e[2m[exited]\e[22m \e[0m\e[38;5;208m│\e[0m ' (string repeat -n 16 ' '))
t "v4.1 row: a parked row -- its name faint, [exited] faint just inside the right rail" "$pkwant" "$pkgot"
set -l pkatt (__tcz_popup_list_row 40 0 '' (printf 'pk\tparked\t1\t0\ttmux-lives'))
set -l pkattwant (printf '\e[38;5;208m│\e[39m \e[2mtmux-lives\e[22m%s \e[2m[exited]\e[22m \e[2m[attached]\e[22m \e[0m\e[38;5;208m│\e[0m ' (string repeat -n 5 ' '))
t "v4.1 row: a parked row another device is on -- [exited] before [attached], both faint" "$pkattwant" "$pkatt"
set -l pkcur (__tcz_popup_list_row 40 0 pk "$pkrow")
set -l pkcurwant (printf '\e[38;5;179m❯\e[39m \e[38;5;179mtmux-lives\e[39m%s \e[2m[exited]\e[22m \e[38;5;179m[current]\e[39m \e[0m\e[38;5;208m│\e[0m ' (string repeat -n 6 ' '))
t "v4.1 row: a parked row that is the current session -- a yellow name, [exited] faint, [current] yellow" "$pkcurwant" "$pkcur"
# [exited] gives way to the name: it shows only when the whole name fits beside it and the row's other marker.
set -l pkhoa (printf 'hoa\tparked\t1\t0\thouse-of-auto')
set -l pk40 (vis (__tcz_popup_list_row 40 0 '' "$pkhoa"))
set -l pk33 (vis (__tcz_popup_list_row 33 0 '' "$pkhoa"))
set -l pk16 (vis (__tcz_popup_list_row 16 0 '' "$pkhoa"))
t "v4.1 row: at 40 columns the whole name, [exited] and [attached]" "│ house-of-auto   [exited] [attached] │ " "$pk40"
t "v4.1 row: [exited] gives way to the name -- at 33 columns the whole name and [attached] only" "│ house-of-auto     [attached] │ " "$pk33"
t "v4.1 row: at 16 columns [attached] would leave the name no room -- no marker, the name cut" "│ house-of-a… │ " "$pk16"
set -l pksel (__tcz_popup_list_row 40 1 '' (printf 'pk\tparked\t1\t0\ttmux-lives'))
set -l pkselwant (printf '\e[38;5;208m%s\e[39m%s %s\e[2mtmux-lives\e[22m%s \e[2m[exited]\e[22m \e[2m[attached]\e[22m%s \e[49m\e[0m\e[38;5;208m│\e[0m ' $__tcz_landing_frame_glyphs[5] (__tcz_theme band-edge) (__tcz_theme band) (string repeat -n 5 ' ') (__tcz_theme band-edge))
t "v4.1 row: a parked row under the pointer -- the faint name and both markers on the band, a half-tone cell on each end" "$pkselwant" "$pksel"
t "v4.1 row: a parked row that is the current session is yellow, not faint" "1 0" "$(string match -q -- (printf '*\e[38;5;179mtmux-lives')'*' "$pkcur"; and echo 1; or echo 0) $(string match -q -- (printf '*\e[2mtmux-lives')'*' "$pkcur"; and echo 1; or echo 0)"
# Lines: [1] general rule [2] g1 [3] claude rule [4] cp [5] pk [6] inactive box [7] ▸ inactive (2)
set -l pkl (printf '%s\n' (printf 'g1\tgeneral\t0\t0\tg1') (printf 'cp\tclaude\t0\t0\tcp · task') "$pkrow" (printf 'inactive\tinactive\t0\tother 2\t▸ inactive (2)') | __tcz_popup_list_lines 40 -1 '')
set -l pkvis
for l in $pkl; set -a pkvis (vis "$l"); end
t "v4.1 list: a parked row opens no box and never shows its category" "7 0" "$(count $pkl) $(string match -- '*parked*' $pkvis | count)"
t "v4.1 list: the parked row sits under the claude row, above the inactive box" "5|2 4 5 7" "$(contains -i -- "$pkgot" $pkl)|$__tcz_pl_line"

# --- the chooser's search: the matcher ---
# It prints the closest row's number, then every match's in list order. The fixture lists the worse match first.
set -l fnm (printf 'a\tgeneral\t0\t0\txneuro') (printf 'b\tclaude\t0\t0\tSonos · fix neuro tabs') \
    (printf 'c\tgeneral\t0\t0\tNeurotto') (printf 'd\tgeneral\t0\t0\tneural') (printf 'e\tgeneral\t0\t0\tother')
set -l fn1 (__tcz_landing_find neu -- $fnm)
set -l fn2 (__tcz_landing_find neu -- $fnm[1..2])
set -l fn3 (__tcz_landing_find neu -- $fnm[1] $fnm[5])
t "search: the closest match -- a name that starts with the text (the first of two), else one with a word that does, else one that has it inside; then every match in list order" "3 1 2 3 4|2 1 2|1 1" "$fn1|$fn2|$fn3"
# An exact name comes before all of them: the whole name, or a claude session's project.
set -l fnn (printf 'a\tgeneral\t0\t0\tneuro-cli') (printf '/h/Neurotto\tprojects\t0\t0\tNeurotto · 1h') \
    (printf '/h/Neuro\tprojects\t0\t0\tNeuro · 2h') (printf 'b\tclaude\t0\t0\tNeurotto · some task') (printf 'c\tclaude\t0\t0\tNeuro · some task')
set -l fnx1 (__tcz_landing_find neuro -- $fnn[1..3])
set -l fnx2 (__tcz_landing_find neuro -- $fnn[4..5])
set -l fnx3 (__tcz_landing_find neuro -- $fnn[1..2])
t "search: neuro picks the project Neuro listed after neuro-cli and Neurotto, and the session of Neuro after Neurotto's; neuro-cli only starts with it" "3 1 2 3|2 1 2|1 1 2" "$fnx1|$fnx2|$fnx3"
set -l fnw1 (__tcz_landing_find liv -- (printf 'a\tgeneral\t0\t0\tolives') (printf 'b\tgeneral\t0\t0\ttmux-lives'))
set -l fnw2 (__tcz_landing_find FIX -- (printf 'a\tgeneral\t0\t0\txfix') (printf 'b\tgeneral\t0\t0\ta fix'))
t "search: a word starts after any character that is no letter or digit, case ignored" "2 1 2|2 1 2" "$fnw1|$fnw2"
set -l fn4 (__tcz_landing_find NEURO -- $fnm)
set -l fn5 (__tcz_landing_find 'fix n' -- $fnm)
t "search: case is ignored, and a space in the text is a space in the name" "3 1 2 3|2 2" "$fn4|$fn5"
set -l fnl
for n in axb a.b aab 'a*b' 'a[b' a+b 'a\\b' 'a(b'; set -a fnl (printf 'x\tgeneral\t0\t0\t%s' $n); end
set -l fnlgot
for n in a.b 'a*b' 'a[b' a+b 'a\\b' 'a(b'; set -a fnlgot (__tcz_landing_find $n -- $fnl | string join ,); end
t "search: regex characters are themselves" "2,2 4,4 5,5 6,6 7,7 8,8" "$fnlgot"
set -l fnp (printf '/h/projects/pi\tprojects\t0\t0\tpi · 2d') (printf 'x\tgeneral\t0\t0\tlive 2d')
set -l fnp1 (__tcz_landing_find 2d -- $fnp)
set -l fnp2 (__tcz_landing_find pi -- $fnp)
set -l fnp3 (__tcz_landing_find nosuch -- $fnp)
set -l fnp3rc $status
t "search: a project's age is not part of its name (2d finds the live row only); no match prints nothing" "2 2|1 1||1" "$fnp1|$fnp2|$fnp3|$fnp3rc"

# --- the chooser's search: the matching letters in a row ---
# Bold teal (44), then the row's own style again: none, a project's 247, the current session's 179, a parked row's faint.
set -l mk (printf '\e[22;1;38;5;44m'); set -l me (printf '\e[22;39m')
set -l mkproj (printf '/h/projects/neuro\tprojects\t0\t0\tneuro · 3d')
set -l mkplain (__tcz_popup_list_row 40 0 '' (printf 'n\tgeneral\t0\t0\tNeurotto') ur)
set -l mkplainwant (printf '\e[38;5;2m│\e[39m Ne%sur%sotto%s \e[0m\e[38;5;2m│\e[0m ' $mk $me (string repeat -n 27 ' '))
t "search row: a plain row -- the match in bold teal, then plain again" "$mkplainwant" "$mkplain"
set -l mkp (__tcz_popup_list_row 40 0 '' $mkproj UR)
set -l mkpwant (printf '\e[38;5;208m│\e[39m \e[38;5;247mne%sur%s\e[38;5;247mo\e[38;5;243m · 3d\e[39m%s \e[0m\e[38;5;208m│\e[0m ' $mk $me (string repeat -n 25 ' '))
t "search row: a project row -- back to its gray after the match" "$mkpwant" "$mkp"
set -l mkage (__tcz_popup_list_row 40 0 '' $mkproj 3d)
set -l mkagewant (__tcz_popup_list_row 40 0 '' $mkproj)
t "search row: a project's age is never marked" "$mkagewant" "$mkage"
set -l mkpk (__tcz_popup_list_row 40 0 '' "$pkrow" ux-l)
set -l mkpkwant (printf '\e[38;5;208m│\e[39m \e[2mtm%sux-l%s\e[2mives\e[22m%s \e[2m[exited]\e[22m \e[0m\e[38;5;208m│\e[0m ' $mk $me (string repeat -n 16 ' '))
t "search row: a parked row -- the match is bold, not faint, and the rest of the name faint again" "$mkpkwant" "$mkpk"
set -l mkcur (__tcz_popup_list_row 40 0 pk "$pkrow" ux-l)
set -l mkcurwant (printf '\e[38;5;179m❯\e[39m \e[38;5;179mtm%sux-l%s\e[38;5;179mives\e[39m%s \e[2m[exited]\e[22m \e[38;5;179m[current]\e[39m \e[0m\e[38;5;208m│\e[0m ' $mk $me (string repeat -n 6 ' '))
t "search row: the current session -- back to its yellow after the match" "$mkcurwant" "$mkcur"
set -l mkall (__tcz_popup_list_row 40 0 '' (printf 'b\tgeneral\t0\t0\tbanana') an)
t "search row: every occurrence is marked" "b$mk""an$me$mk""an$me""a" (string match -rg '(b.*a) ' -- "$mkall" | string trim)
set -l mkdot (__tcz_popup_list_row 40 0 '' (printf 'b\tgeneral\t0\t0\ta.b') .)
t "search row: regex characters are themselves -- only the dot of a.b is marked" "a$mk.$me""b" (string match -rg '(a.*b) ' -- "$mkdot" | string trim)
set -l mksel (__tcz_popup_list_row 40 1 '' "$pkrow" ux-l)
set -l mkselbase (__tcz_popup_list_row 40 1 '' "$pkrow")
set -l mkselhas (string match -q -- "*tm$mk""ux-l$me*" "$mksel"; and echo 1; or echo 0)
t "search row: under the pointer -- marked, the band and its edges where they are without a search" "1 3-37 2,38 3-37 2,38" "$mkselhas $(__tcp_bg $mksel band) $(__tcp_bg $mksel band-edge) $(__tcp_bg $mkselbase band) $(__tcp_bg $mkselbase band-edge)"
# At 20 columns the text area is 15: the name is cut to 14 characters and a …
set -l mkcutrow (printf 'c\tgeneral\t0\t0\tabcdefghijklmnopq')
set -l mkcut (__tcz_popup_list_row 20 0 '' $mkcutrow nop)
set -l mkcutwant (__tcz_popup_list_row 20 0 '' $mkcutrow)
set -l mkcut2 (__tcz_popup_list_row 20 0 '' $mkcutrow mn)
t "search row: a match the width cuts off is not marked; one that still shows is" "1 1" "$(test "$mkcut" = "$mkcutwant"; and echo 1; or echo 0) $(string match -q -- "*$mk""mn$me…*" "$mkcut2"; and echo 1; or echo 0)"
set -l mkw
for r in "$mkplain" "$mkp" "$mkage" "$mkpk" "$mkcur" "$mkall" "$mksel"; set -a mkw (string length --visible -- (vis "$r")); end
t "search row: every one keeps the width" "40 40 40 40 40 40 40 20 20" "$mkw $(string length --visible -- (vis "$mkcut")) $(string length --visible -- (vis "$mkcut2"))"
set -l mknone 0
for r in (printf 'n\tgeneral\t0\t0\tNeurotto') $mkproj "$pkrow" $FX[7]
    for s in 0 1
        set -l a (__tcz_popup_list_row 40 $s '' $r ''); set -l b (__tcz_popup_list_row 40 $s '' $r)
        test -n "$a"; and test "$a" = "$b"; and not string match -q '*38;5;44m*' -- "$a"; and set mknone (math $mknone + 1)
    end
end
t "search row (non-regression): an empty text marks nothing (4 kinds of row, on and off the pointer)" 8 "$mknone"
functions -e __tcp_bg

# ---------------------------------------------------------------------
# __tcz_popup_clip — the BOTTOM h lines (most recent last), trailing blank
# lines stripped, bottom-anchored (blank rows on top), each truncated to w cols.
# The very bottom of the preview must be the session's most recent line.
# ---------------------------------------------------------------------
set -g CB (__tcz_popup_clip 10 2 l1 l2 l3 l4)
t "clip keeps h lines"            2      (count $CB)
t "clip bottom row = most recent" "l4"   (vis "$CB[2]")
t "clip shows the TAIL not head"  "l3"   (vis "$CB[1]")
# trailing blank lines stripped so the bottom is real content, not whitespace
set -g CT (__tcz_popup_clip 10 2 top mid last '' '')
t "clip strips trailing blanks"   "last" (vis "$CT[2]")
t "clip row above the bottom"     "mid"  (vis "$CT[1]")
# short content bottom-anchored: padded to h with blank rows ON TOP, content at bottom
set -g CS (__tcz_popup_clip 10 3 only)
t "clip pads to exactly h rows"   3      (count $CS)
t "clip pins content to last row" "only" (vis "$CS[3]")
t "clip top row blank when short" ""     "$CS[1]"
# width truncation still applies, measured in COLUMNS (wide-char aware)
set -g CW (__tcz_popup_clip 7 1 aaaaa✅bbbbb)
t "clip truncates to w columns"   ok     (test (string length --visible "$CW[1]") -le 7; and echo ok; or echo OVER)
# __tcz_popup_preview must target through __tcz_session_target's exact "=name:"
# form, not plainly -- a bare or unslashed "=name" target can resolve against
# another session's WINDOW of the same name (see __tcz_session_target's own
# docstring). Non-empty-extraction check first so the body assertion below
# cannot pass vacuously against an empty $PV.
set -g PV (functions __tcz_popup_preview | string collect)
t "preview extraction is non-empty" yes (test -n "$PV"; and echo yes; or echo no)
t "preview targets through __tcz_session_target" yes (string match -q '*-t (__tcz_session_target*' -- "$PV"; and echo yes; or echo no)
t "preview goes through clip"  yes (string match -q '*__tcz_popup_clip*' -- "$PV"; and echo yes; or echo no)

# clip: an SGR-only trailing line counts as blank, so real content is bottom-anchored
set -g CBE (__tcz_popup_clip 10 2 real "$E"'[0m')
t "clip treats SGR-only line as blank"  real (vis "$CBE[2]")
# clip: each content line ends with a reset so colour can't bleed into the divider
set -g CRS (__tcz_popup_clip 10 1 "$E"'[31mhot')
t "clip line ends with reset"  yes (printf '%s' "$CRS[1]" | string match -qr '\x1b\[0m$'; and echo yes; or echo no)
# preview now captures WITH escapes
set -g PVE (functions __tcz_popup_preview | string collect)
t "preview uses capture-pane -e"  yes (string match -q '*capture-pane -e*' -- "$PVE"; and echo yes; or echo no)
t "preview still goes through clip"  yes (string match -q '*__tcz_popup_clip*' -- "$PVE"; and echo yes; or echo no)
# strip helper
# clip: a line that fits stays whole when it ends in a color escape, which string shorten alone would cut
set -g CEN (__tcz_popup_clip 4 2 "$E"'[2mlist'"$E"'[0m' "$E"'[2mlists'"$E"'[0m')
t "clip: a line that ends in color is cut only when it is too long" "list|lis…" "$(vis "$CEN[1]")|$(vis "$CEN[2]")"
t "strip_sgr removes colour"  abc (__tcz_strip_sgr (printf '%s[31mabc%s[0m' $E $E))
t "strip_sgr takes a list, blanks kept; nothing for none" "a||b 0" "$(__tcz_strip_sgr "$E"'[1ma' '' "b$E"'[0m' | string join '|') $(__tcz_strip_sgr | count)"

# ---------------------------------------------------------------------
# __tcz_popup_emit — a whole paint separates rows by real newlines (regression)
# command-sub `(printf '\n')` strips trailing newlines → all rows on one line
# ---------------------------------------------------------------------
set -g TAB (printf '\t')
# A trailing newline after the last row would scroll a full-height popup up one row each
# repaint, dropping the top line and flashing. 8 rows -> exactly 7 newlines, none trailing.
set -g __tcz_pe_prev; set -g __tcz_pe_force 1
__tcz_popup_emit (seq 8) > /tmp/tcz-emit-$fish_pid
set -g ENL (wc -l < /tmp/tcz-emit-$fish_pid | string trim)
rm -f /tmp/tcz-emit-$fish_pid
set -g __tcz_pe_prev; set -g __tcz_pe_force 1
t "emit: a whole paint puts newlines between rows only (8 rows, 7 newlines)" 7 "$ENL"

# --- what is drawn: previews, rows, frames and the painter's bytes, for recorded screens, as one checksum ---
# Plain, colored, wide, zero-width, cut and blank lines, at sizes with and without a preview, a page too small for a frame,
# a held move, a search and a scrolled list. Recorded from the code that drew line by line; a change here is a change on screen.
function __tcp_drawn --description 'draw the recorded screens at the test'"'"'s sizes'
    set -l wide (string repeat -n 70 ab); set -l rule (string repeat -n 130 ─)
    set -g __tcp_fill; for i in 1 2 3 4 5 6 7 8 9
        set -a __tcp_fill (printf '\e[38;5;%dmline %d \e[1mlorem ipsum\e[0m dolor \e[48;5;236m%s\e[0m %d' (math $i + 20) $i $wide $i)
    end
    set -g __tcp_mix (printf '\e[1m●\e[0m 日本語テスト \e[38;2;9;200;9mcolored, 漢字 as well\e[39m and plain') "  ⎿ ─── no color $wide" (printf '\e[32mok\e[39m') \
        (printf 'cafe\u0301 '(string repeat -n 30 x)) -- '-n %s %% \\ $HOME' (printf '\e[1;38;5;208m%s\e[0m' $rule) (printf '\e[7m%s\e[0m' $rule)
    set -g __tcp_short '$ ls' 'a  b' '' '$ ' (printf '\e[0m') '  ' ''
    function tmux; string match -rq '^=(?<n>[^:]*)' -- $argv[-1]; set -l v __tcp_$n; set -q $v[1]; and printf '%s\n' $$v; end
    set -l model (printf '%s\tgeneral\t0\t9\t%s\n' fill fill mix 'a name that is cut 日本語 here somewhere' short short) \
        (printf '%s\tclaude\t%s\t9\t%s\n' none 1 'app · task' c2 0 'b' c3 0 'app · another') (printf '/d/p\t%s\t0\t1000000000\tp · 2d' $__tcz_landing_groups[1])
    for n in fill mix short none
        for wh in '119 12' '40 5' '13 3' '1 2'
            __tcz_popup_preview $n (string split ' ' $wh)
        end
    end
    for lpr in '40 60 20' '30 0 12' '30 40 4' '30 40 1' '30 40 0' '30 0 0'
        set -l s (string split ' ' $lpr)
        set -e __tcz_pd_top
        for i in 0 1 2 4 5 1; __tcz_popup_frame $i $s fill 203 -- $model; end
        set -g __tcz_pf_keep 1; __tcz_popup_frame 2 $s '' 37 -- $model; set -g __tcz_pf_keep 0
        set -g __tcz_lp_find app; set -g __tcz_lp_hits 4 6
        __tcz_popup_frame 3 $s '' 37 -- $model
        set -e __tcz_lp_find __tcz_lp_hits
    end
    for rc in '24 100' '12 50' '4 80' '2 80'
        set -l s (string split ' ' $rc)
        set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
        for i in 0 1 2 2 4 1; __tcz_landing_paint $i $s (math $i % 2) landing '' -- $model; end
    end
    functions -e tmux; set -e __tcp_fill __tcp_mix __tcp_short __tcz_pd_top __tcz_lp_key
end
t "drawn: the recorded screens, byte for byte" "1252242305 47547" (__tcp_drawn | cksum | string join ' ')
# A paint starts no process of its own: seq is the one it used to.
set -g __tcp_seqs 0
function seq; set -g __tcp_seqs (math $__tcp_seqs + 1); command seq $argv; end
__tcp_drawn >/dev/null
t "drawn: ... without starting a seq" 0 "$__tcp_seqs"
functions -e seq __tcp_drawn; set -e __tcp_seqs
set -g __tcz_pe_prev; set -g __tcz_pe_force 1

# --- frame: a selection below the fold scrolls into view ---
set -g SCM
for i in (seq 12)
    set -a SCM (printf 's%s\tgeneral\t0\t0\trow%s' $i $i)
end
set -g SCD (__tcz_popup_frame 11 20 0 8 '' 203 -- $SCM)
t "frame: the selected row is on screen when the list overflows" 1 (string match -q -- "*$__tcz_landing_frame_glyphs[5] row12*" (vis "$SCD"); and echo 1; or echo 0)
set -g SCT (__tcz_popup_frame 0 20 0 8 '' 203 -- $SCM)
t "frame: a selection above the fold stays top-anchored (non-regression)" 1 (string match -q '*╭── general*' -- (vis "$SCT[1]"); and echo 1; or echo 0)

# --- frame: ↑ below the fold moves the pointer; the list scrolls only at the window's top ---
set -e __tcz_pd_top
set -l s11 (__tcz_popup_frame 11 20 0 8 '' 203 -- $SCM)
set -l s10 (__tcz_popup_frame 10 20 0 8 '' 203 -- $SCM)
set -l s10p (string match -q -- "*$__tcz_landing_frame_glyphs[5] row11*" (vis "$s10"); and echo 1; or echo 0)
t "frame: ↑ below the fold moves the pointer, the window stays" "1 1" (test -n "$s11[1]" -a "$s11[1]" = "$s10[1]"; and echo 1; or echo 0)" $s10p"
set -l s03 (__tcz_popup_frame 3 20 0 8 '' 203 -- $SCM)
t "frame: the window scrolls up once the pointer passes its top" 1 (string match -q -- "*$__tcz_landing_frame_glyphs[5] row4*" (vis "$s03[1]"); and echo 1; or echo 0)
set -e __tcz_pd_top

# --- frame: the list memo draws exactly what a full build draws ---
# The reference is the frame's list as it was built before the memo: the whole list with the pointer,
# the window walked from the first row (its own top, __tcp_ref_top). No preview column: the memo is the list's.
function __tcp_frame_ref --description '__tcp_frame_ref <sel> <listw> <rows> <current> -- <model lines...>'
    set -l sel $argv[1]; set -l listw $argv[2]; set -l rows $argv[3]; set -l current $argv[4]
    set -e argv[1..5]
    # The whole list with the pointer drawn in place; the window walked from its own top.
    set -l left (printf '%s\n' $argv | __tcz_popup_list_lines $listw $sel "$current")
    set -l top 0
    if test (count $left) -gt $rows
        set -l k (math "min($sel + 1, "(count $__tcz_pl_line)")")
        set -l line $__tcz_pl_line[$k]; set -l first $__tcz_pl_first[$k]
        set -q __tcp_ref_top; and set top $__tcp_ref_top
        test $first -le $top; and set top (math $first - 1)
        test $line -gt (math $top + $rows); and set top (math $line - $rows)
        set -l maxtop (math (count $left) - $rows)
        test $top -gt $maxtop; and set top $maxtop
        test $top -lt 0; and set top 0
    end
    set -g __tcp_ref_top $top
    set -l blankL (string repeat -n $listw ' ')
    for r in (seq $rows)
        set -l li (math $r + $top)
        set -l lseg $blankL
        test $li -le (count $left); and set lseg $left[$li]
        printf '%s\e[K\n' "$lseg"
    end
end
# 15 model rows, 14 drawn: junk has fewer than 5 fields and is skipped by both builds.
set -g MM (printf 'c1\tclaude\t0\t0\tc1') (printf 'c2\tclaude\t0\t0\tc2') \
    (printf 'c3\tclaude\t0\t0\tc3')
for i in 1 2 3 4; set -a MM (printf '/p/w%s\tworkspace\t0\t0\tw%s · 2h' $i $i); end
for i in 1 2 3; set -a MM (printf '/p/o%s\tother\t0\t0\to%s · 3d' $i $i); end
set -a MM (printf 'older\tolder\t0\t2\t▸ older (2)') (printf 'r1\tgeneral\t1\t0\trunning one') \
    (printf 'cur\tgeneral\t0\t0\tcur') junk (printf 'g2\tgeneral\t2\t0\tg2 with a display long enough to be cut')
functions -c __tcz_popup_list_lines __tcp_ll_bak
set -g LLREC /tmp/tcz-llrec-$fish_pid
rm -f $LLREC
function __tcz_popup_list_lines
    echo $argv[2] >> $LLREC
    __tcp_ll_bak $argv
end
set -g __tcp_n 0; set -g __tcp_d 0; set -g __tcp_p 0; set -g __tcp_s 0
function __tcp_memo_cmp --argument-names sel listw current --description 'build one frame both ways and count: compared, differing, with a pointer, scrolled'
    set -l a (__tcz_popup_frame $sel $listw 0 8 "$current" 203 -- $MM | string collect)
    set -l b (__tcp_frame_ref $sel $listw 8 "$current" -- $MM | string collect)
    set -g __tcp_n (math $__tcp_n + 1)
    test "$a" = "$b"; or set -g __tcp_d (math $__tcp_d + 1)
    string match -q -- "*$__tcz_landing_frame_glyphs[5]*" "$a"; and set -g __tcp_p (math $__tcp_p + 1)
    test "$__tcz_pd_top" -gt 0; and set -g __tcp_s (math $__tcp_s + 1)
end
set -e __tcz_pd_top; set -e __tcp_ref_top; set -e __tcz_pf_lkey
for s in (seq 0 14); __tcp_memo_cmp $s 20 cur; end
for s in (seq 14 -1 0); __tcp_memo_cmp $s 20 cur; end
set MM[5] (printf '/p/w2\tworkspace\t0\t0\tw2 · 5h')                  # one row's text changes
for s in 8 9 10; __tcp_memo_cmp $s 20 cur; end
for s in 4 5; __tcp_memo_cmp $s 20 ''; end                           # the current session changes
for s in 0 13 14 3 7; __tcp_memo_cmp $s 26 ''; end                   # the width changes; jumps
set -l mbuilds (string match -- -1 (cat $LLREC) | count)
set -l mscrolled (test $__tcp_s -gt 0; and echo 1; or echo 0)
t "frame: the list memo draws exactly what a full build draws (sweeps, a changed row, current, width, jumps), built once per input" "40 0 37 1 4" "$__tcp_n $__tcp_d $__tcp_p $mscrolled $mbuilds"
functions -e __tcz_popup_list_lines
functions -c __tcp_ll_bak __tcz_popup_list_lines
functions -e __tcp_ll_bak __tcp_memo_cmp __tcp_frame_ref
rm -f $LLREC
set -e __tcz_pd_top; set -e __tcp_ref_top

# --- frame: a search marks every match in the window, and only those, without rebuilding the list ---
# Row i of SCM is row<i>, on line i + 1 under the general rule. The window is 8 lines.
functions -c __tcz_popup_list_lines __tcp_ll_bak
functions -c __tcz_popup_list_row __tcp_lr_bak
set -g LLREC /tmp/tcz-llrec-$fish_pid
set -g LRREC /tmp/tcz-lrrec-$fish_pid
function __tcz_popup_list_lines; echo build >> $LLREC; __tcp_ll_bak $argv; end
function __tcz_popup_list_row; echo (string split -f1 \t -- "$argv[4]") >> $LRREC; __tcp_lr_bak $argv; end
function __tcp_marked --description 'the pointer and name of each frame line (argv) that carries a search mark, ; between'
    for l in (string match -- '*38;5;44m*' $argv); vis "$l" | string replace -r '^│? ?(.*?) +│.*$' '$1'; end | string join ';'
end
set -e __tcz_pd_top; set -e __tcz_pf_lkey
rm -f $LLREC $LRREC
__tcz_popup_frame 0 20 0 8 '' 203 -- $SCM >/dev/null
rm -f $LRREC; touch $LRREC
set -g __tcz_lp_find w1; set -g __tcz_lp_hits 1 10 11 12
set -l sm1 (__tcz_popup_frame 0 20 0 8 '' 203 -- $SCM)
set -g __tcz_lp_find w2; set -g __tcz_lp_hits 2
set -l sm2 (__tcz_popup_frame 0 20 0 8 '' 203 -- $SCM)
set -l smdrawn (string join , < $LRREC)
set -g __tcz_lp_find w1; set -g __tcz_lp_hits 1 10 11 12
set -l sm3 (__tcz_popup_frame 11 20 0 8 '' 203 -- $SCM)
set -l smbuilds (count < $LLREC)
t "frame: a search marks the matches in the window, the pointer's among them (rows 1 and 10-12 match: the top window shows 1, the bottom one 10-12)" "$__tcz_landing_frame_glyphs[5] row1|row2|row10;row11;$__tcz_landing_frame_glyphs[5] row12" "$(__tcp_marked $sm1)|$(__tcp_marked $sm2)|$(__tcp_marked $sm3)"
t "frame: typing redraws the pointer's row and the matches on screen; the list is built once" "s1,s1,s2 1" "$smdrawn $smbuilds"
set -g __tcz_lp_find row7; set -g __tcz_lp_hits 7
set -l sm5 (__tcz_popup_frame 0 20 0 8 '' 203 -- $SCM)
t "frame: a match on the window's last line is marked" "1 row7" "$(string match -q '*row7*' -- "$sm5[8]"; and echo 1; or echo 0) $(__tcp_marked $sm5)"
set -e __tcz_lp_find; set -e __tcz_lp_hits
set -l sm4 (__tcz_popup_frame 11 20 0 8 '' 203 -- $SCM)
t "frame: once the search is over nothing is marked" "8 " "$(count $sm4) $(__tcp_marked $sm4)"
functions -e __tcz_popup_list_lines __tcz_popup_list_row __tcp_marked
functions -c __tcp_ll_bak __tcz_popup_list_lines
functions -c __tcp_lr_bak __tcz_popup_list_row
functions -e __tcp_ll_bak __tcp_lr_bak
rm -f $LLREC $LRREC
set -e __tcz_pd_top

# --- landing: the painter skips an unchanged frame and diffs a changed one ---
set -g LPM (printf '/tmp/tcz-pa\tother\t0\t%s\tpa · 2h' (math (date +%s) - 7200)) \
    (printf '/tmp/tcz-pb\tother\t0\t%s\tpb · 5h' (math (date +%s) - 18000))
functions -c __tcz_popup_frame __tcp_frame_bak
set -g FREC /tmp/tcz-frec-$fish_pid
set -g LPOUT /tmp/tcz-lpout-$fish_pid
rm -f $FREC $LPOUT
function __tcz_popup_frame
    echo built >> $FREC
    __tcp_frame_bak $argv
end
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
__tcz_landing_paint 1 24 80 0 landing '' -- $LPM > $LPOUT
set -l lp1 (test (wc -c < $LPOUT) -gt 0; and echo 1; or echo 0)
set -l lprows (count $__tcz_pe_prev)
set -l lptw (string repeat -n 79 -- "$__tcz_landing_frame_glyphs[4]")
set -l lptvis (vis "$__tcz_pe_prev[1]")
set -l lptop (test "$lptvis" = "$lptw"; and echo 1; or echo 0)
set -l lplegend (string match -q '*n*new*r*resume*' -- (vis "$__tcz_pe_prev[2]"); and echo 1; or echo 0)
set -l lpline (string match -q -- "*$__tcz_landing_frame_glyphs[1]$__tcz_landing_frame_glyphs[2]$__tcz_landing_frame_glyphs[1]*" "$__tcz_pe_prev[3]"; and echo 1; or echo 0)
t "paint: 24 rows -- the top line, the legend with n new, the header line with its junction, then the frame" "24 1 1 1" "$lprows $lptop $lplegend $lpline"
__tcz_landing_paint 1 24 80 0 landing '' -- $LPM > $LPOUT
set -l lp2rc $status
set -l lp2bytes (wc -c < $LPOUT | string trim)
set -l lpbuilt (count (cat $FREC 2>/dev/null))
t "paint: an unchanged frame is neither rebuilt nor emitted" "1 1 0 1" "$lp1 $lp2rc $lp2bytes $lpbuilt"
# A move between two project rows: only the rows that differ are emitted.
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
__tcz_landing_paint 0 24 80 0 landing '' -- $LPM > /dev/null
set -l fa (__tcp_frame_bak 0 33 46 21 '' 203 -- $LPM)
set -l fb (__tcp_frame_bak 1 33 46 21 '' 203 -- $LPM)
set -l fdiff
for i in (seq (count $fb))
    test "$fa[$i]" = "$fb[$i]"; or set -a fdiff (math $i + 3)          # the frame starts on screen row 4
end
__tcz_landing_paint 1 24 80 0 landing '' -- $LPM > $LPOUT
set -l lpemitted (string match -rag '\e\[([0-9]+);1H' -- (cat $LPOUT))
set -l lpfull (string match -q '*'(printf '\e[H')'*' -- (cat $LPOUT | string collect); and echo 1; or echo 0)
set -l lpsome (test (count $fdiff) -gt 0 -a (count $fdiff) -lt 21; and echo 1; or echo 0)
set -l lpsame (test "$lpemitted" = "$fdiff"; and echo 1; or echo 0)
t "paint: a move between two project rows emits only the changed rows" "1 1 0" "$lpsome $lpsame $lpfull"
functions -e __tcz_popup_frame
functions -c __tcp_frame_bak __tcz_popup_frame
functions -e __tcp_frame_bak
rm -f $FREC $LPOUT
set -e __tcz_lp_key

# --- paint: the header (the top line, badge and legend, then the header line) over a mode-colored divider, every row of a 100x30 frame ---
functions -c __tcz_popup_preview __tcp_preview_bak
function __tcz_popup_preview; printf 'PV-%s\n' $argv[1]; end
function tmux; end
set -g BM (printf 'g1\tgeneral\t0\t0\tg1') (printf 'g2\tgeneral\t0\t0\tg2') \
    (printf 'cp\tclaude\t1\t0\tcp') (printf '/h/projects/pi\tprojects\t0\t0\tpi · 2d')
t "frame glyphs: the header line, its junction, the divider, the top line (the box-drawing fallback changes only this list), then the pointer: five entries" "▔ ▕ ▕ ─ 5" "$__tcz_landing_frame_glyphs[1..4] $(count $__tcz_landing_frame_glyphs)"
set -l g $__tcz_landing_frame_glyphs
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
__tcz_landing_paint 0 30 100 0 landing '' -- $BM > /dev/null
set -l bl $__tcz_pe_prev
set -l bdiv 0
for r in $bl[4..30]
    set -l dc (__tcp_cell $r 41)
    test (string length --visible -- (string sub -l 40 -- (vis "$r"))) -eq 40; and test "$dc" = "203$g[3]"; and set bdiv (math $bdiv + 1)
end
set -l bfirst (string match -q -- '╭── general*' (vis "$bl[4]"); and echo 1; or echo 0)
t "paint 100x30: 30 rows; the frame on rows 4-30 (the general rule on row 4), its list column 40 wide with the coral divider at column 41 on all 27" "30 1 27" "$(count $bl) $bfirst $bdiv"
set -l btw (string repeat -n 99 -- "$g[4]")
set -l btop (__tcp_cell $bl[1] 1) (__tcp_cell $bl[1] 41) (__tcp_cell $bl[1] 99)
set -l btvis (vis "$bl[1]")
t "paint: row 1 is the coral top line, as wide as the legend's 99 columns, with no junction over the divider" "203$g[4] 203$g[4] 203$g[4] 1" "$btop $(test "$btvis" = "$btw"; and echo 1; or echo 0)"
t "paint: row 2 opens with a coral LANDING badge, then the legend" "1 1" "$(string match -q -- (printf '\e[1;7;38;5;203m LANDING \e[0m')'*' $bl[2]; and echo 1; or echo 0) $(string match -q -- ' LANDING  ↑↓ move*' (vis $bl[2]); and echo 1; or echo 0)"
t "paint: no esc close on the landing" 0 (string match -q -- '*esc close*' (vis $bl[2]); and echo 1; or echo 0)
set -l bhead (__tcp_cell $bl[3] 1) (__tcp_cell $bl[3] 41)
set -l bvis (vis $bl[3])
set -l bwant (string repeat -n 40 $g[1])$g[2](string repeat -n 58 $g[1])
t "paint: row 3 is the coral header line, as wide as the legend's 99 columns, its junction over the divider" "203$g[1] 203$g[2] 1" "$bhead $(test "$bvis" = "$bwant"; and echo 1; or echo 0)"
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
__tcz_landing_paint 0 30 100 0 switch g2 -- $BM > /dev/null
set -l sl $__tcz_pe_prev
set -l stop (__tcp_cell $sl[1] 1) (__tcp_cell $sl[1] 99)
set -l stvis (vis "$sl[1]")
t "paint: the switcher's row 1 is the teal top line, 99 columns" "37$g[4] 37$g[4] 1" "$stop $(test "$stvis" = "$btw"; and echo 1; or echo 0)"
t "paint: the switcher's row 2 opens with a teal SWITCHING badge and ends with esc close" "1 1" "$(string match -q -- (printf '\e[1;7;38;5;37m SWITCHING \e[0m')'*' $sl[2]; and echo 1; or echo 0) $(string match -q -- ' SWITCHING  ↑↓ move*esc close*' (vis $sl[2]); and echo 1; or echo 0)"
set -l sdiv 0
for r in $sl[4..30]
    set -l dc (__tcp_cell $r 41)
    test "$dc" = "37$g[3]"; and set sdiv (math $sdiv + 1)
end
set -l sjunc (__tcp_cell $sl[3] 1) (__tcp_cell $sl[3] 41)
t "paint: the switcher's header line and divider are teal (row 3's line and junction, then all 27 frame rows)" "37$g[1] 37$g[2] 27" "$sjunc $sdiv"
# The pointer is on g1 and the current session is g2: the marker follows <current>, not the pointer.
set -l slv
for r in $sl[4..30]; set -a slv (vis "$r"); end
set -l slptr (string match -- "*$__tcz_landing_frame_glyphs[5] g1*" $slv)
set -l slcur (string match -- '*[current]*' $slv)
t "paint: the switcher marks the current session (g2, off the pointer) and not the pointer row (g1)" "1 0 1 1" "$(count $slptr) $(string match -q -- '*[current]*' $slptr; and echo 1; or echo 0) $(count $slcur) $(string match -q -- '*❯ g2*[current]*' $slcur; and echo 1; or echo 0)"
# Under 60 columns there is no preview: the same plain top line, and a header line with no junction.
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
__tcz_landing_paint 0 30 50 0 landing '' -- $BM > /dev/null
set -l nl $__tcz_pe_prev
set -l ntw (string repeat -n 49 -- "$g[4]")
set -l nhw (string repeat -n 49 -- "$g[1]")
set -l ntvis (vis "$nl[1]")
set -l nhvis (vis "$nl[3]")
t "paint 50x30 (no preview): 30 rows; row 1 the plain coral top line, row 3 the plain header line, 49 columns each" "30 203$g[4] 1 1" "$(count $nl) $(__tcp_cell $nl[1] 1) $(test "$ntvis" = "$ntw"; and echo 1; or echo 0) $(test "$nhvis" = "$nhw"; and echo 1; or echo 0)"
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
# A notice takes the legend's place until it is cleared; it is part of the paint key.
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
# The narrowest client each legend fits whole: 79 columns on the landing, 92 in the switcher.
set -l lgw
for c in 'landing 79' 'landing 78' 'switch 92' 'switch 91'
    set -l cm (string split ' ' -- $c)
    set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
    __tcz_landing_paint 0 30 $cm[2] 0 $cm[1] '' -- $BM > /dev/null
    set -a lgw (vis $__tcz_pe_prev[2])
end
t "paint: the landing legend, ␣ search after ⏎ open, fits 79 columns" " LANDING  ↑↓ move   ⏎ open    ␣ search  n new     r resume  x kill    d detach" "$lgw[1]"
t "paint: the switcher's legend fits 92 columns; one column less cuts the last word of either" " SWITCHING  ↑↓ move   ⏎ open    ␣ search  n new     r resume  x kill    d detach  esc close|d deta…|esc clo…" "$lgw[3]|$(string match -r 'd deta…$' -- $lgw[2])|$(string match -r 'esc clo…$' -- $lgw[4])"
# The launch key, with an app set (setup launch; the option as a refresh reads it, in the per-pass memo).
set -l lgl; set -l lglrc
for c in 'landing 89 cli --fast' 'landing 88 cli' 'switch 102 ~/bin/my.app x' 'switch 101 my.app' 'landing 89 neurotto-cli' 'landing 89'
    set -l cm (string split -m 2 ' ' -- $c)
    set -g __tcz_tmux_g_launch "$cm[3]"
    set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
    __tcz_landing_paint 0 30 $cm[2] 0 $cm[1] '' -- $BM > /dev/null
    set -a lgl (vis $__tcz_pe_prev[2])
end
t "paint: with an app set the legend shows its key after the search, and fits 89 columns" " LANDING  ↑↓ move   ⏎ open    ␣ search  ` cli     n new     r resume  x kill    d detach|d deta…" "$lgl[1]|$(string match -r 'd deta…$' -- $lgl[2])"
t "paint: ... the switcher's 102; a command's folder is left out and its dot is _, as in its session's name" " SWITCHING  ↑↓ move   ⏎ open    ␣ search  ` my_app  n new     r resume  x kill    d detach  esc close|esc clo…" "$lgl[3]|$(string match -r 'esc clo…$' -- $lgl[4])"
t "paint: ... a name over 7 columns is cut, its gap kept; with none set there is no launch key" "␣ search  ` neurot… n new|␣ search  n new" "$(string match -r '␣.*new' -- $lgl[5])|$(string match -r '␣.*new' -- $lgl[6])"
# A page already open shows a setting made meanwhile on its next refresh.
set -g __tcz_tmux_g_launch cli
for i in 1 2; __tcz_landing_paint 0 30 89 0 landing '' -- $BM > /dev/null; set -a lglrc $status; end
t "paint: a frame that differs only in the app is painted; the same one again is not" "0 1 1" "$lglrc $(string match -q '*` cli*' -- (vis $__tcz_pe_prev[2]); and echo 1; or echo 0)"
set -e __tcz_tmux_g_launch
# So do the commands that continue and resume Claude, in the preview of a project's row.
for c in 'continue ⏎ cldc' 'resume r cldr'
    set -l f (string split ' ' -- $c)
    set -l var __tcz_tmux_g_$f[1]
    __tcz_landing_paint 3 30 100 0 landing '' -- $BM > /dev/null
    set -l lgc; for r in $__tcz_pe_prev; set -a lgc (string match -r "$f[2] claude --$f[1]" -- (vis "$r")); end
    set -g $var $f[3]
    set -l lgcrc
    for i in 1 2; __tcz_landing_paint 3 30 100 0 landing '' -- $BM > /dev/null; set -a lgcrc $status; end
    for r in $__tcz_pe_prev; set -a lgc (string match -r "$f[2] $f[3]" -- (vis "$r")); end
    t "paint: a frame that differs only in the $f[1] command is painted; the same one again is not" "0 1|$f[2] claude --$f[1] $f[2] $f[3]" "$lgcrc|$lgc"
    set -g $var "claude --$f[1]"
end
# A search takes the legend's place. BM's rows: g1, g2, cp, pi.
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
set -g __tcz_lp_find ''; set -g __tcz_lp_hits
__tcz_landing_paint 1 30 100 0 landing '' -- $BM > /dev/null
set -l sp0 $__tcz_pe_prev[2]
set -g __tcz_lp_find g; set -g __tcz_lp_hits 1 2
__tcz_landing_paint 1 30 100 0 landing '' -- $BM > /dev/null
set -l sp1rc $status; set -l sp1 $__tcz_pe_prev[2]
__tcz_landing_paint 1 30 100 0 landing '' -- $BM > /dev/null
set -l sp2rc $status
set -g __tcz_lp_find gq; set -g __tcz_lp_hits
__tcz_landing_paint 1 30 100 0 switch '' -- $BM > /dev/null
set -l sp3 $__tcz_pe_prev[2]
t "paint: a search on the legend's row -- nothing typed yet, no count, and only esc does something" " LANDING   search     esc cancel" (vis $sp0)
t "paint: ... the text, which match the pointer is on, of how many" " LANDING   search g   2 of 2   ⏎ open    ↑↓ next   esc cancel" (vis $sp1)
t "paint: ... no match, when only esc does something" " SWITCHING   search gq   no match   esc cancel" (vis $sp3)
t "paint: ... the text in bold with a block cursor, no match in bold orange" "1 1" "$(string match -q -- (printf '*\e[1mg\e[7m \e[0m')'*' $sp1; and echo 1; or echo 0) $(string match -q -- (printf '*\e[1;38;5;208mno match\e[0m')'*' $sp3; and echo 1; or echo 0)"
t "paint: a frame that differs only in the search text is painted; the same one again is not" "0 1" "$sp1rc $sp2rc"
set -e __tcz_lp_find; set -e __tcz_lp_hits
set -e __tcz_lp_note
# A notice written at once (starting <app> …, the kill question) stays on the legend's row: cut as a painted one is.
functions -c __tcz_tty_size __tcp_tty_bak
functions -e __tcz_tty_size
function __tcz_tty_size; printf '%s\n' 24 40; end
set -l say1 (vis (__tcz_landing_say "starting "(string repeat -n 60 x)" …" | string replace (printf '\e[2;1H\e[K') ''))
set -l say2 (vis (__tcz_landing_say 'starting cli …' | string replace (printf '\e[2;1H\e[K') ''))
functions -e __tcz_tty_size
functions -c __tcp_tty_bak __tcz_tty_size
functions -e __tcp_tty_bak
t "say: cut to the 39 columns a 40-column page paints, ending in …; a short one is whole" "39 1|  starting cli …" "$(string length --visible -- "$say1") $(string match -q '  starting xxx*x…' -- "$say1"; and echo 1; or echo 0)|$say2"
functions -e __tcp_cell
functions -e tmux __tcz_popup_preview
functions -c __tcp_preview_bak __tcz_popup_preview
functions -e __tcp_preview_bak

# --- landing: the preview column for project rows ---
# __tcz_popup_preview is stubbed to a recorder: a project row must never
# reach capture-pane, and this suite must never reach a real tmux server.
functions -c __tcz_popup_preview __tcp_preview_bak
set -g PREC /tmp/tcz-prec-$fish_pid
rm -f $PREC
function __tcz_popup_preview
    echo $argv >> $PREC
end
set -g LDlive (printf 'alpha\tgeneral\t0\t0\talpha')
set -g LDproj (printf '/tmp/tcz-some/proj\tother\t0\t%s\tproj · 2h' (math (date +%s) - 7200))
set -g LDold (printf 'older\tolder\t0\t2\tolder (2)')
__tcz_popup_frame 0 20 30 8 '' 203 -- $LDproj $LDlive >/dev/null
__tcz_popup_frame 0 20 30 8 '' 203 -- $LDold $LDlive >/dev/null
set -l prec_proj (cat $PREC 2>/dev/null)
t "frame: a project row or the older row never calls capture-pane" "" "$prec_proj"
set -l dproj (__tcz_popup_frame 0 20 30 8 '' 203 -- $LDproj $LDlive | string join \n)
set dproj (vis "$dproj" | string join \n)
t "frame: a project row previews its folder" 1 (string match -q '*/tmp/tcz-some/proj*' -- "$dproj"; and echo 1; or echo 0)
rm -f $PREC
__tcz_popup_frame 1 20 30 8 '' 203 -- $LDproj $LDlive >/dev/null
set -l prec_live (cat $PREC 2>/dev/null)
t "frame: a live row still previews its session (non-regression)" "alpha 30 8" "$prec_live"
rm -f $PREC
__tcz_popup_frame 0 20 30 8 '' 203 -- (printf 'older\tgeneral\t0\t0\tolder') >/dev/null
set -l prec_lvo (cat $PREC 2>/dev/null)
t "frame: a live session named older still previews its session (the older row is told by category, not name)" "older 30 8" "$prec_lvo"
rm -f $PREC
functions -e __tcz_popup_preview
functions -c __tcp_preview_bak __tcz_popup_preview
functions -e __tcp_preview_bak

# --- landing: a held move rebuilds the list only; the preview catches up when input is quiet ---
# __tcz_popup_preview and tmux are stubbed to recorders: this suite never reaches a tmux server.
functions -c __tcz_popup_preview __tcp_preview_bak
set -g PREC2 /tmp/tcz-prec2-$fish_pid
set -g TREC /tmp/tcz-trec-$fish_pid
rm -f $PREC2 $TREC; touch $PREC2 $TREC
function __tcz_popup_preview
    echo $argv[1] >> $PREC2
    printf 'PV-%s\n' $argv[1]
end
set -g HM (printf 'alpha\tgeneral\t0\t0\talpha') (printf 'beta\tgeneral\t0\t0\tbeta')
set -g __tcz_pf_keep 0
set -l hf1 (__tcz_popup_frame 0 20 30 8 '' 203 -- $HM | string join \n)
set -g __tcz_pf_keep 1
set -l hf2 (__tcz_popup_frame 1 20 30 8 '' 203 -- $HM | string join \n)
set -g __tcz_pf_keep 0
set -l hf3 (__tcz_popup_frame 1 20 30 8 '' 203 -- $HM | string join \n)
set -l hcalls (cat $PREC2 | string join ,)
set -l hkept (string match -q '*PV-alpha*' -- "$hf2"; and string match -q -- "*$__tcz_landing_frame_glyphs[5] beta*" (vis "$hf2"); and echo 1; or echo 0)
set -l hnew (string match -q '*PV-beta*' -- "$hf3"; and echo 1; or echo 0)
t "frame: with __tcz_pf_keep the pointer moves and the preview column is reused, not captured" "alpha,beta 1 1" "$hcalls $hkept $hnew"
function tmux; echo $argv >> $TREC; end
set -g __tcz_pe_prev; set -g __tcz_pe_force 1; set -e __tcz_lp_key
__tcz_landing_paint 0 24 80 0 landing '' -- $HM > /dev/null
rm -f $PREC2 $TREC; touch $PREC2 $TREC
__tcz_landing_paint 1 24 80 1 landing '' -- $HM > /dev/null
set -l hpheld (cat $TREC | string match -e capture-pane | count)
set -l hpprev (cat $PREC2 | count)
__tcz_landing_paint 1 24 80 0 landing '' -- $HM > /dev/null
set -l hpquiet $status
set -l hpafter (cat $TREC | string match -e capture-pane | count)
set -l hpprev2 (cat $PREC2 | count)
functions -e tmux
t "paint: a held move captures nothing and keeps the preview; the quiet repaint of that row is not skipped, and captures" "0 0 0 1 1" "$hpheld $hpprev $hpquiet $hpafter $hpprev2"
rm -f $PREC2 $TREC
set -e __tcz_lp_key
functions -e __tcz_popup_preview
functions -c __tcp_preview_bak __tcz_popup_preview
functions -e __tcp_preview_bak

# --- landing: __tcz_landing_info ---
set -l linow (date +%s)
set -l li1 (__tcz_landing_info (printf '/p/x\tother\t0\t%s\tx · 2h' (math $linow - 7200)) 40 8)
set li1 (vis "$li1")
t "landing_info: project shows its folder" 1 (string match -q '*/p/x*' -- "$li1"; and echo 1; or echo 0)
t "landing_info: project shows its age" 1 (string match -q '*2h*' -- "$li1"; and echo 1; or echo 0)
# What Enter and r type: the commands that continue and resume Claude, as a refresh puts them in the per-pass memo.
set -l lic
for c in 'claude --continue|claude --resume' 'cldc --fast|cldr'
    set -l f (string split '|' -- $c)
    set -g __tcz_tmux_g_continue $f[1]; set -g __tcz_tmux_g_resume $f[2]
    set -l lil (__tcz_landing_info (printf '/p/x\tother\t0\t%s\tx · 2h' $linow) 40 8)
    set -a lic (vis "$lil[5]") (vis "$lil[6]")
end
set -g __tcz_tmux_g_continue 'claude --continue'; set -g __tcz_tmux_g_resume 'claude --resume'
t "landing_info: a project names what Enter and r type, the commands set or Claude's own" " ⏎ claude --continue| r claude --resume| ⏎ cldc --fast| r cldr" (string join '|' -- $lic)
set -l li4 (__tcz_landing_info (printf 'older\tolder\t0\t3\tolder (3)') 40 8)
set li4 (vis "$li4")
t "landing_info: the older row says how many, how old, and what Enter does" 1 (string match -q '*3 older projects*over 3w ago*show them*' -- "$li4"; and echo 1; or echo 0)
set -l li5 (__tcz_landing_info (printf 'inactive\tinactive\t0\tprojects 2 · older 25\t▸ inactive (27)') 40 8)
set li5 (vis "$li5")
t "landing_info: the inactive row lists what is behind it and what Enter does" 1 (string match -q '*inactive projects*projects 2 · older 25*show them*' -- "$li5"; and echo 1; or echo 0)
set -l li3 (__tcz_landing_info (printf '/a/very/long/folder/path/that/overflows\tother\t0\t%s\tpath · 2h' $linow) 12 2)
t "landing_info: never more than h lines" 2 (count $li3)
set -l li3w 0
for l in $li3
    set -l w (string length --visible -- (vis "$l"))
    test $w -gt $li3w; and set li3w $w
end
t "landing_info: every line fits w" 1 (test $li3w -le 12 -a $li3w -gt 0; and echo 1; or echo 0)

# ---------------------------------------------------------------------
# __tcz_popup_readkey — must accept SS3 (\eOA/\eOB) cursor keys, not only CSI
# (\e[A/\e[B); many terminals/tmux send SS3 in application-cursor-keys mode.
# Piped input has no tty (the stty calls no-op) but the byte parsing is what we test.
# ---------------------------------------------------------------------
t "readkey SS3 up"   up   (printf '\eOA' | __tcz_popup_readkey 2>/dev/null)
t "readkey SS3 down" down (printf '\eOB' | __tcz_popup_readkey 2>/dev/null)
t "readkey CSI up"   up   (printf '\e[A' | __tcz_popup_readkey 2>/dev/null)
t "readkey CSI down" down (printf '\e[B' | __tcz_popup_readkey 2>/dev/null)
t "readkey j=down"   down (printf 'j'    | __tcz_popup_readkey 2>/dev/null)
t "readkey k=up"     up   (printf 'k'    | __tcz_popup_readkey 2>/dev/null)
t "readkey x=kill"   kill (printf 'x'    | __tcz_popup_readkey 2>/dev/null)
t "readkey q=cancel" cancel (printf 'q'  | __tcz_popup_readkey 2>/dev/null)

# left/right (cap-picker's direction flip): CSI arrows + h/l, added alongside j/k/up/down.
t "readkey h=left"   left  (printf 'h'    | __tcz_popup_readkey 2>/dev/null)
t "readkey l=right"  right (printf 'l'    | __tcz_popup_readkey 2>/dev/null)
t "readkey CSI left"  left  (printf '\e[D' | __tcz_popup_readkey 2>/dev/null)
t "readkey CSI right" right (printf '\e[C' | __tcz_popup_readkey 2>/dev/null)

# text mode (a search being typed): every printable byte is itself, behind a +.
set -l rktbad
for i in (seq 32 126)
    set -l want (printf "\\x$(printf '%02x' $i)" | string collect)
    set -l got (printf '%s' "$want" | __tcz_popup_readkey text 2>/dev/null)
    test -n "$want"; and test "$got" = "+$want"; or set -a rktbad $i
end
t "readkey text: the 95 printable bytes come back as themselves behind a + (the codes that do not)" "" "$rktbad"
set -l rkt
for b in '\x7f' '\x08' '\e[A' '\e[B' '\eOA' '\r' '\e' '\t' ''
    set -a rkt (printf $b | __tcz_popup_readkey text 2>/dev/null)
end
t "readkey text: DEL and BS are back; the arrows, Return, Esc and Tab keep their tokens; an empty read is timeout" "back back up down up enter cancel tab timeout" "$rkt"
# A sequence no token stands for is read to its end: the n behind it is the next key, not ~n or ;5Dn.
set -l rkseq
for m in text timeout ''
    for q in '\e[3~' '\e[H' '\e[F' '\e[1;5D' '\e[15~' '\e[5;5~' '\eOP'
        set -a rkseq (printf "$q"n | begin; __tcz_popup_readkey $m; __tcz_popup_readkey $m; end 2>/dev/null | string join ,)
    end
end
t "readkey: Delete, Home, End, Ctrl-Left, F5, Ctrl-PgUp and F1 leave nothing behind, in every mode" "$(string repeat -n 5 'other,+n ')pgup,+n other,+n $(string repeat -n 2 "$(string repeat -n 5 'other,n ')pgup,n other,n " | string trim -r)" "$rkseq"
set -l rkob
for m in text timeout ''
    set -a rkob (printf '\e\x7f' | __tcz_popup_readkey $m 2>/dev/null)
end
t "readkey: Option-Backspace is back in text mode, cancel elsewhere" "back cancel cancel" "$rkob"
set -l rkto
for b in '\x7f' s n ''
    set -a rkto (printf $b | __tcz_popup_readkey timeout 2>/dev/null)
end
t "readkey timeout (non-regression): DEL is other, the letters their keys" "other s n timeout" "$rkto"
set -l rksl
for m in timeout ''
    set -a rksl (printf ' ' | __tcz_popup_readkey $m 2>/dev/null) (printf '`' | __tcz_popup_readkey $m 2>/dev/null)
end
t "readkey: Space is space and backtick launch (in text mode they are characters, above)" "space launch space launch" "$rksl"

# The landing app reads all that is waiting and keeps what it has not used (__tcz_rk_left, set only there).
function __tcp_keys --argument-names mode --description 'eight readkey tokens from stdin'
    for i in 1 2 3 4 5 6 7 8; __tcz_popup_readkey $mode; end 2>/dev/null
end
set -l kbbad; set -l kbn 0
for m in text timeout
    for q in '\e[B\e[B\e[Bq' 'cd "/x"\r' '\e[5~\e[3~j\eOA' '\e\e[An' 'y\e' '\e\x7fx\x7f\t' '\r\nx' 'é\x00j' ''
        set -e __tcz_rk_left
        set -l one (printf $q | __tcp_keys $m | string join ,)
        set -g __tcz_rk_left
        set -l all (printf $q | __tcp_keys $m | string join ,)
        set kbn (math $kbn + 1)
        test "$one" = "$all"; or set -a kbbad "$m $q: $one / $all"
    end
end
t "reader: bytes read in one go give the same tokens as bytes read one by one (18 inputs; those that do not)" "18 " "$kbn $kbbad"
set -g __tcz_rk_left
set -l kbk (printf '\e[B'(string repeat -n 60 j)q | __tcz_popup_readkey timeout 2>/dev/null) (count $__tcz_rk_left) $__tcz_rk_left[-1]
t "reader: the first key of a burst leaves the rest kept, every byte of it" "down 61 71" "$kbk"
set -g __tcz_rk_left
set -l kbs (sh -c 'printf "\033"; sleep 0.1; printf "[B"; sleep 0.1; printf "\033[5"; sleep 0.1; printf "~n"' | begin; __tcz_popup_readkey timeout; __tcz_popup_readkey timeout; __tcz_popup_readkey timeout; end 2>/dev/null)
t "reader: a key split across reads is one key (an arrow after its Esc, PgUp before its ~)" "down pgup n" "$kbs"
# The prompt and the drain take the kept bytes first.
function __tcz_landing_say; end
set -g __tcz_rk_left 79 6a
__tcz_landing_confirm 'kill s' </dev/null 2>/dev/null; set -l kbp $status (__tcz_popup_readkey timeout </dev/null 2>/dev/null)
set -g __tcz_rk_left
set -a kbp (printf 'nj' | begin; __tcz_landing_confirm 'kill s'; echo $status; __tcz_popup_readkey timeout; end 2>/dev/null)
t "prompt: it takes the key kept behind the x, one key only: what is right behind its y or n is the next key" "0 down 1 down" "$kbp"
functions -e __tcz_landing_say
set -g __tcz_rk_left 64 22 0d
__tcz_tty_drain other </dev/null 2>/dev/null; set -l kbd $status "$__tcz_rk_left"
set -g __tcz_rk_left 64 22
__tcz_tty_drain enter </dev/null 2>/dev/null; set -a kbd $status
begin; string repeat -N -n 3000 a; printf '\r'; end | begin; __tcz_popup_readkey timeout; __tcz_tty_drain other; echo $status; __tcz_popup_readkey timeout; end 2>/dev/null | read -laz kbb
t "drain: what is kept goes too, and tells whether the burst ended in Return; so does a burst of 3000 bytes, to its end" "0  1 a 0 timeout" "$kbd $kbb"
# The theme picker's other reader (__tcz_thp_readchar) reads the tty itself: nothing may be kept there.
set -e __tcz_rk_left
set -l kbt (printf '\e[Bqj' | begin; __tcz_popup_readkey timeout; cat; end 2>/dev/null)
t "reader (guard): without the landing app's list a key takes its own bytes only" "down qj" "$kbt"
set -e __tcz_rk_byte
functions -e __tcp_keys

# n: the landing app's new-shell key. The reader is shared, so the theme picker must
# have no case for it (it stays a harmless no-op there, as `other` was). Bodies captured first.
set -l rkn (printf 'n' | __tcz_popup_readkey 2>/dev/null)
t "readkey n=n (landing: a new shell)" n "$rkn"
set -l rkthp (functions __tcz_theme_picker | string collect)
set -l rkland (functions __tcz_landing | string collect)
set -l rkg1 (string match -qr '\bcase .*\bn\b' -- "$rkland"; and echo 1; or echo 0)
set -l rkg3 (string match -qr '\bcase n\b' -- "$rkthp"; and echo 1; or echo 0)
t "readkey n: the landing loop has a case for n; the theme picker has none" "1 0" "$rkg1 $rkg3"
# space and launch were other until the landing app took them. The theme picker, the reader's one other user, has no
# case for either, and its key loop no catch-all arm: they still do nothing there.
set -l rkarms (string split \n -- "$rkthp" | string match -r '^(?: {12}case (?:up down pgup pgdn|\'\*\'.*)|\s*case .*\b(?:space|launch)\b.*)$')
t "readkey (guard): the theme picker ignores space and launch as it ignored other" "case up down pgup pgdn" (string trim -- $rkarms | string join ', ')

# --- landing: the header line under the badge and legend ---
set -l g $__tcz_landing_frame_glyphs
set -l lb0 (__tcz_landing_header_line 33 46 80 203)
set -l lb1 (vis "$lb0")
set -l lb2 (vis (__tcz_landing_header_line 50 0 50 203))
set -l lb3 (vis (__tcz_landing_header_line 58 1 60 37))
set -l lbw1 (string repeat -n 33 $g[1])$g[2](string repeat -n 45 $g[1])
set -l lbw2 (string repeat -n 49 $g[1])
set -l lbw3 (string repeat -n 58 $g[1])$g[2]
t "header line: cols-1 wide, the junction over the divider (col 34 at 80 cols), in the color given" "1 1" "$(test "$lb1" = "$lbw1"; and echo 1; or echo 0) $(string match -q -- (printf '\e[38;5;203m')'*' "$lb0"; and echo 1; or echo 0)"
t "header line: no preview, no junction" "$lbw2" "$lb2"
t "header line: a one-column preview keeps the junction as its last cell" "$lbw3" "$lb3"

# ---------------------------------------------------------------------
# command modal — pure helpers
# ---------------------------------------------------------------------
# ---------------------------------------------------------------------
# command launcher legend (design B: categorized + keybind table)
# ---------------------------------------------------------------------
function flat --description 'collapse a fish list (multiline) to one SGR-stripped space-joined string'
    set -l s (string join ' ' $argv)
    string replace -a (printf '\n') ' ' -- (vis "$s")
end
set -g LG (flat (__tcz_modal_legend 1 M-m M-t M-r M-s))
t "legend title tmux-lives"     yes (string match -q '*tmux-lives*' -- "$LG"; and echo yes; or echo no)
t "legend session header"       yes (string match -q '*session*' -- "$LG"; and echo yes; or echo no)
t "legend scratch header"       yes (string match -q '*scratch*' -- "$LG"; and echo yes; or echo no)
t "legend config header"        yes (string match -q '*config*' -- "$LG"; and echo yes; or echo no)
t "legend says picker not switcher" yes (string match -q '*picker*' -- "$LG"; and string match -q '*switcher*' -- "$LG"; and echo no; or echo yes)
t "legend command keys p/n/c/g" yes (string match -q '*p*picker*n*new*' -- "$LG"; and string match -q '*c*clear*g*categorize*' -- "$LG"; and echo yes; or echo no)
t "legend scratch cmds t/r"     yes (string match -q '*t*toggle*r*resize*' -- "$LG"; and echo yes; or echo no)
t "legend config cmd b"         yes (string match -q '*b*bar color*' -- "$LG"; and echo yes; or echo no)
t "legend keys table shows binds+fns" yes (string match -q '*M-m*menu*M-r*resize*' -- "$LG"; and string match -q '*M-t*scratch*M-s*picker*' -- "$LG"; and echo yes; or echo no)
t "legend keys table honors configured binds" yes (string match -q '*C-a*menu*' -- (flat (__tcz_modal_legend 1 C-a M-t M-r M-s)); and echo yes; or echo no)
t "legend esc close"            yes (string match -q '*esc*close*' -- "$LG"; and echo yes; or echo no)
# every legend line must render at the same visible width so the borders line up
set -g LGW
for l in (__tcz_modal_legend 1 M-m M-t M-r M-s)
    set -a LGW (string length --visible -- (vis "$l"))
end
t "legend lines all equal width (aligned pipes)" 1 (printf '%s\n' $LGW | sort -u | wc -l | string trim)
# session header uses the picker's muted yellow-orange (179), not plain orange (208)
t "session header is picker-yellow (179)" yes (string match -q '*38;5;179m session*' -- (__tcz_modal_legend 1 M-m M-t M-r M-s | string collect); and echo yes; or echo no)

t "action p -> picker" picker (__tcz_modal_action p)
t "action n -> new" new (__tcz_modal_action n)
t "action c -> clear" clear (__tcz_modal_action c)
t "action g -> categorize" categorize (__tcz_modal_action g)
t "action t -> scratch" scratch (__tcz_modal_action t)
t "action r -> resize" resize (__tcz_modal_action r)
t "action b -> color" color (__tcz_modal_action b)
t "action esc -> close" close (__tcz_modal_action esc)
t "action q -> close" close (__tcz_modal_action q)
t "action z -> noop" noop (__tcz_modal_action z)

t "readkey p" p (printf 'p' | __tcz_modal_readkey 2>/dev/null)
t "readkey r" r (printf 'r' | __tcz_modal_readkey 2>/dev/null)
t "readkey n" n (printf 'n' | __tcz_modal_readkey 2>/dev/null)
t "readkey enter" enter (printf '\r' | __tcz_modal_readkey 2>/dev/null)
t "readkey bare esc" esc (printf '\e' | __tcz_modal_readkey 2>/dev/null)

# ---------------------------------------------------------------------
# modal display-menu fallback: builder emits label/key/command triples
# ---------------------------------------------------------------------
set -g MM (__tcz_modal_menu_args | string collect)
t "menu-args lists new" yes (string match -q '*new session*' -- "$MM"; and echo yes; or echo no)
t "menu-args lists scratch" yes (string match -q '*scratch*' -- "$MM"; and echo yes; or echo no)
t "menu-args lists bar color" yes (string match -q '*bar color*' -- "$MM"; and echo yes; or echo no)
t "menu-args binds key n to new" yes (string match -qr 'new session\nn\n' -- "$MM"; and echo yes; or echo no)
t "menu-args labels picker not switcher" yes (string match -qr 'picker\ns\n' -- "$MM"; and not string match -qr 'switcher\ns\n' -- "$MM"; and echo yes; or echo no)

test $FAIL -eq 0; and echo ALL PASS; or echo SOME FAILED
exit $FAIL
