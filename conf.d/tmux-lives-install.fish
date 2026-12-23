# tmux-lives install/uninstall/status. All functions live here (one conf.d file
# per feature). No startup trigger — these are user-invoked commands.

# module-scope constant for the OKLCH conversion core below (__tmux_lives_rgb_to_oklch /
# __tmux_lives_oklch_to_linrgb use it for the atan2/cos/sin hue math).
set -q __tmux_lives_pi; or set -g __tmux_lives_pi (math "atan2(0, -1)")

# picker-render-cost Task 2: this file's own path, captured once at source time into a
# plain global rather than called fresh from inside __tmux_lives_engine_key. The two
# read the same value in the ordinary case, but only the captured-global form lets a
# test repoint __tmux_lives_install_src at a mutated COPY of this file and force the
# key to recompute against it -- a bare `status filename` call inside the function
# would always resolve back to this real file, ignoring any such override.
set -g __tmux_lives_install_src (status filename)

function __tmux_lives_key --description 'Effective switcher key: VARNAME unset -> DEFAULT; set (even empty) -> its value'
    set -l name $argv[1]
    set -q $name; or begin; echo $argv[2]; return; end
    echo $$name
end

function __tmux_lives_landing_enabled --description 'true (rc0) iff <value> means the landing kill switch is ON. The single rule both render_fragment and setup landing status must share: only the literal string "on" is on; anything else (off, garbage, empty) is off.'
    test "$argv[1]" = on
end

function __tmux_lives_render_fragment --description 'Emit the tmux.conf fragment (categorizer path + switcher key binds)'
    # $cat is interpolated unquoted into nested tmux+sh quote layers; assumes no spaces.
    set -l cat $argv[1]
    set -l pkey $argv[2]   # prefix-table key ('' = no prefix bind)
    set -l skey $argv[3]   # no-prefix/direct key ('' = no direct bind)
    set -l color $argv[4]  # ShellFish bar color baked into the client-attached hook ('' = none)
    set -l invert $argv[5]  # 1 = darker status bar; else lighter
    set -l modalkey $argv[6]   # root-table modal key ('' = no bind)
    set -l scratchkey $argv[7] # root-table scratch-toggle key ('' = no bind)
    set -l resizekey $argv[8]   # root-table scratch-resize-mode key ('' = no bind)
    set -l statusposkey $argv[9]   # root-table status-position toggle ('' = no bind)
    set -l statusviskey $argv[10]  # root-table status-visibility toggle ('' = no bind)
    set -l cursorstyle $argv[11]   # steady cursor-style (block|bar|underline) to stop the ShellFish cursor flicker; '' = leave tmux's default. See [[shellfish-cursor-flicker]].
    set -l themekey $argv[12]     # root-table theme-picker key ('' = no bind)
    set -l theme $argv[13]        # v6 harmony mode ('' or 'off' = legacy; write_fragment passes the effective default mono)
    set -l tlspan $argv[14]       #   14 lspan       lightness span
    set -l tpeakc $argv[15]       #   15 peakc       peak chroma
    set -l tpeakpos $argv[16]     #   16 peakpos     chroma peak position along the ramp
    set -l tarr $argv[17]         #   17 arrangement ramp-position-to-role pattern
    set -l syncterm $argv[18]     #   18 syncterm    TERM glob told to use synchronized output ('' = off)
    set -l landing $argv[19]      # landing-session kill switch: absent = on (unset universal default); '' is off
    test (count $argv) -ge 19; or set landing on
    set -l launch $argv[20]       # command the chooser's launch key runs ('' = none)
    set -l continue $argv[21]     # command that continues Claude in a folder ('' = claude --continue)
    set -l resume $argv[22]       # command that resumes a conversation there ('' = claude --resume)
    # Canonicalize once: whatever garbage argv[19] carries, everything downstream
    # (the branch below AND the commandeer line's trailing token) reads this same
    # literal on/off — the single shared rule is __tmux_lives_landing_enabled.
    set -l landingon off
    __tmux_lives_landing_enabled $landing; and set landingon on
    test "$theme" = off; and set theme ''
    set -l baseline (__tmux_lives_baseline_path)
    set -l state (__tmux_lives_state_path)
    set -l popup
    set -l menu
    if test -n "$pkey"
        set -a popup "    bind-key $pkey display-popup -B -E -w 100% -h 100% -- fish --no-config $cat landing switch '#{client_name}'"
        set -a menu  "    bind-key $pkey run-shell 'fish --no-config $cat menu'"
    end
    if test -n "$skey"
        set -a popup "    bind-key -n $skey display-popup -B -E -w 100% -h 100% -- fish --no-config $cat landing switch '#{client_name}'"
        set -a menu  "    bind-key -n $skey run-shell 'fish --no-config $cat menu'"
    end
    if test -n "$modalkey"
        set -a popup "    bind-key -n $modalkey display-popup -B -E -w 34 -h 15 -- fish --no-config $cat modal '#{client_name}' '$modalkey' '$scratchkey' '$resizekey' '$skey'"
        set -a menu  "    bind-key -n $modalkey run-shell 'fish --no-config $cat modal-menu'"
    end
    set -l f
    set -a f "# tmux-lives — managed fragment. Generated by 'tmux-lives setup'; edit the plugin, not this."
    set -a f "set -g @plugin 'tmux-plugins/tmux-resurrect'"
    set -a f "set -g @plugin 'tmux-plugins/tmux-continuum'"
    set -a f "set -g @resurrect-strategy-nvim 'session'"
    set -a f "set -g @resurrect-strategy-vim  'session'"
    set -a f "set -g @resurrect-capture-pane-contents 'on'"
    # Each save lists the claimed sessions beside it: a restore leaves those to their app.
    set -a f "set -g @resurrect-hook-post-save-layout 'fish --no-config $cat claims-save'"
    set -a f "set -g @continuum-save-interval '15'"
    set -a f "set -g status-interval 15"
    # Ported from tmux-sensible so it can be dropped. TPM loads plugins AFTER this
    # fragment, so sensible silently won every conflict — including overriding our
    # status-interval 15 with its own 5. escape-time is a SERVER option (-s): at the
    # default 500ms tmux swallows ESC long enough to lag vim and Claude's TUI.
    set -a f "set -s escape-time 0"
    set -a f "set -g focus-events on"
    # tmux's own default is 750ms, which flashes transient notices past unread —
    # including the M-r resize-mode hint this plugin emits with display-message.
    set -a f "set -g display-time 4000"
    # Pin a STEADY cursor so tmux's cstyle re-emission on redraw doesn't flicker the ShellFish
    # cursor (a steady style re-emitted is invisible). '' leaves tmux's default untouched.
    test -n "$cursorstyle"; and set -a f "set -g cursor-style $cursorstyle"
    # The OTHER ShellFish cursor fix. tmux picks, per client and only at attach, whether a
    # terminal can buffer synchronized output — from its own terminal identification, never
    # by asking the client. It knows Ghostty; it does not know ShellFish. So it wrote each
    # of Claude's frames unwrapped and ShellFish painted every intermediate state, ~21 cursor
    # hide/show pairs a second. ShellFish DOES implement DECSET 2026 — tmux simply never
    # finds out — so we tell it. Gated to tmux >= 3.7 for two independent reasons: only there
    # does this capability map to DECSET 2026 (3.3a emits the older iTerm2 DCS form, which we
    # have no evidence ShellFish reads), and only there can the bug exist at all, since older
    # tmux never answers the DECRQM query so Claude never enables sync. sort -V keeps 3.10 >
    # 3.7, which a numeric compare would get wrong. See [[shellfish-cursor-flicker]].
    set -l syncgate 'v=$(tmux -V | tr -dc 0-9.); test $(echo $v 3.7 | tr " " "\n" | sort -V | head -n1) = 3.7'
    test -n "$syncterm"; and set -a f "if-shell '$syncgate' \"set -as terminal-features '$syncterm:sync'\""
    set -a f "# macOS reports claude's version-named binary (versions/X.Y.Z) as the window"
    set -a f "# command; show 'claude' for a version-like name, pass everything else through."
    set -a f "set -g automatic-rename-format '#{?pane_in_mode,[tmux],#{?#{m:*.*.*,#{pane_current_command}},claude,#{pane_current_command}}}#{?pane_dead,[dead],}'"
    # Source the user's general config (~/.tmux-lives.conf) if present — applies to every
    # client at load (and is re-sourced on non-ShellFish attach). The baseline sets the clock
    # @var (@tmux_lives_status_right) + status-right-length; layout (window list, identity, caps) now lives in status-format[0] below.
    set -a f "set -g @tmux_lives_status_right \"%-I:%M %p · %b %-d \""
    set -a f "if-shell '[ -f $baseline ]' 'source-file $baseline'"
    # status-right = the time format via #{T:@var} (so strftime applies) + our tick.
    # It is INSTALLED, not assigned: a bare `set -g status-right` discards whatever is
    # already there, and tmux-continuum schedules its autosave by PREPENDING
    # #(continuum_save.sh) — the bar's refresh IS its scheduler, no daemon, no timer. So
    # overwriting the option stops session snapshots permanently and silently (observed
    # on macwork: 52h with no autosave across ten live sessions).
    # Recovery used to be accidental: this fragment emits the tpm run-line AFTER this
    # point, so tpm re-sourced continuum.tmux and it re-prepended itself. That repair is
    # skipped entirely whenever continuum's own `another_tmux_server_running` guard trips,
    # which is how macwork lost it for 52h. Merge instead of assign, and depend on nobody.
    # Plain run-shell (no -b) is SYNCHRONOUS in tmux 3.3a — verified — so the value is in
    # place before the fragment finishes sourcing.
    set -a f "run-shell \"fish --no-config $cat status-right-install '$color'\""
    # --- theme engine v6 (recipe): with a harmony mode in argv[13] the whole bar renders
    # from the 7-role palette (bar sep tabs active windows cap text) via
    # __tmux_lives_theme_render (seed + mode/lspan/peakc/peakpos/arrangement — a scheme is a
    # RECIPE, not stored hexes); otherwise the v2 path is unchanged.
    set -l tpal
    # declared OUTSIDE the if: fish's `set -l` scopes to the enclosing BLOCK (if/for/while),
    # not just the function — a `set -l` inside the `if` below would go out of scope at its
    # `end`, well before the themed branch (~L123) that needs it for @tmux_lives_mark_fg.
    set -l seedhex
    if test -n "$theme"
        set seedhex (__tmux_lives_seed_hex $color)
        test -n "$seedhex"; and set tpal (__tmux_lives_theme_render $seedhex "$theme" "$tlspan" "$tpeakc" "$tpeakpos" "$tarr")
    end
    set -l themed 0
    test (count $tpal) -eq 7; and set themed 1
    if test $themed -eq 1
        # bar = per-scheme recipe cell on seed's depth row (mono: seed); windows = accent-ring sample
        set -a f "set -g status-style bg=$tpal[1],fg=$tpal[5]"
    else
        set -l ss (__tmux_lives_derive_status $color $invert)
        test -n "$ss"; and set -a f "set -g status-style $ss"
    end
    # --- status bar overhaul: names-only window list, @option-driven caps, status-format[0] ---
    # Layout lives in status-format[0] (built by the categorizer's pure `status-format` verb);
    # every knob is a live-tunable @option so `tmux set -g @tmux_lives_*` retints with no re-render.
    # claude windows render like any other (coloring removed 2026-07-21; the ✦ presence mark remains)
    set -a f "set -g window-status-format '#W'"
    # picker-legibility-autoapply Task 6: active was computed on every apply
    # and pushed to @tmux_lives_active_fg, but nothing read it — it rendered
    # nowhere in any session. The current window is exactly what it was
    # evidently meant to colour; text_fg keeps its own consumer (centre
    # identity, below).
    set -a f "set -g window-status-current-format '#[bold]#[fg=#{@tmux_lives_active_fg}]#W#[fg=default]#[nobold]'"
    set -a f "set -g window-status-separator ' #[fg=#{@tmux_lives_sep_fg}]•#[fg=default] '"
    # cap/accent colors. Themed: the cap is a gradient sample. Legacy (theme off / no usable
    # seed): a flat neutral (the v2 geometric-harmony engine that used to pick a role color
    # here is gone). The bar's own background is status-style's, above.
    set -l capbg colour238
    test $themed -eq 1; and set capbg $tpal[6]
    set -l capfg (__tmux_lives_contrast_fg $capbg)                # readable fg for whichever cap shade/hue was picked
    # QUOTE the values: an unquoted #rrggbb hex is read as a tmux COMMENT (option set to empty). Single
    # quotes keep the '#5793f0' bg intact (harmless around the colourNNN default too).
    set -a f "set -g @tmux_lives_cap_bg '$capbg'"
    set -a f "set -g @tmux_lives_cap_fg '$capfg'"
    if test $themed -eq 1
        set -a f "set -g @tmux_lives_sep_fg '$tpal[2]'"           # sep = accent-ring sample; the • separators
        set -a f "set -g @tmux_lives_tabs_color '$tpal[3]'"       # tabs = kin of bar+cap (v3.3); Phase 2 wires ShellFish OSC
        set -a f "set -g @tmux_lives_active_fg '$tpal[4]'"        # active = accent-ring sample; the current window's name
        set -a f "set -g @tmux_lives_mark_fg '"(__tmux_lives_theme_mark "$tpal[1]" "$seedhex")"'"   # the ✦ mark = the seed's home base, floored to stay visible on bar
        set -a f "set -g @tmux_lives_text_fg '$tpal[7]'"          # text = the bar's contrast side; centre identity
    else
        set -a f "set -g @tmux_lives_sep_fg default"
        set -a f "set -g @tmux_lives_tabs_color ''"
        set -a f "set -g @tmux_lives_active_fg default"
        set -a f "set -g @tmux_lives_mark_fg default"
        set -a f "set -g @tmux_lives_text_fg default"
    end
    set -a f "set -g @tmux_lives_prefix_color colour214"
    set -a f "set -g @tmux_lives_resize_color colour208"
    set -a f "set -g @tmux_lives_heal_interval 120"        # color-only self-heal backstop seconds (0 = off)
    set -a f "set -g @tmux_lives_glyph_remote '"(printf '\U0000eb3a')"'"   # cod-remote
    set -a f "set -g @tmux_lives_glyph_local '"(printf '\U0000ea7a')"'"    # cod-vm
    # host-kind + status-format are computed at RENDER time by the categorizer (pure verbs).
    # Compute into a pre-declared var FIRST: a bad/absent $cat (e.g. a test's fake path) makes
    # the substitution fail, which would skip an inline `set -a f "..."(…)` statement entirely
    # (a broken fragment). This form leaves the var empty so the option line is still emitted
    # (empty value). 2>/dev/null keeps a bad path from leaking "No such file" to stderr.
    set -l hostkind ""; set hostkind (fish --no-config $cat host-kind 2>/dev/null)
    set -l sfmt ""; set sfmt (fish --no-config $cat status-format 2>/dev/null)
    set -a f "set -g @tmux_lives_host_kind '$hostkind'"
    set -a f "set -g @tmux_lives_claude ''"
    set -a f "set -g status-format[0] \"$sfmt\""
    # reapply the persisted status-position/visibility (written by the C-M-a/C-M-s toggles)
    set -a f "if-shell '[ -f $state ]' 'source-file $state'"
    if test -n "$popup"
        set -a f "if-shell 'tmux list-commands 2>/dev/null | grep -q display-popup' {"
        set -a f $popup
        set -a f "} {"
        set -a f $menu
        set -a f "}"
    end
    test -n "$scratchkey"; and set -a f "bind-key -n $scratchkey run-shell 'fish --no-config $cat scratch'"
    test -n "$themekey"; and set -a f "bind-key -n $themekey display-popup -B -E -w 52 -h 85% -- fish --no-config $cat theme-picker '#{client_name}'"
    if test -n "$resizekey"
        set -a f "bind-key -n $resizekey run-shell \"fish --no-config $cat resize-enter '#{client_name}'\""
        set -a f "bind-key -T tmuxlives-resize Left  { run-shell \"fish --no-config $cat scratch-resize L\" ; switch-client -T tmuxlives-resize }"
        set -a f "bind-key -T tmuxlives-resize Right { run-shell \"fish --no-config $cat scratch-resize R\" ; switch-client -T tmuxlives-resize }"
        set -a f "bind-key -T tmuxlives-resize Up    { run-shell \"fish --no-config $cat scratch-resize U\" ; switch-client -T tmuxlives-resize }"
        set -a f "bind-key -T tmuxlives-resize Down  { run-shell \"fish --no-config $cat scratch-resize D\" ; switch-client -T tmuxlives-resize }"
        set -a f "bind-key -T tmuxlives-resize h     { run-shell \"fish --no-config $cat scratch-orient h\" ; switch-client -T tmuxlives-resize }"
        set -a f "bind-key -T tmuxlives-resize w     { run-shell \"fish --no-config $cat scratch-orient w\" ; switch-client -T tmuxlives-resize }"
        set -a f "bind-key -T tmuxlives-resize x       run-shell \"fish --no-config $cat scratch-kill\""
        set -a f "bind-key -T tmuxlives-resize Escape  switch-client -T root"
        set -a f "bind-key -T tmuxlives-resize Enter   switch-client -T root"
    end
    test -n "$statusposkey"; and set -a f "bind-key -n $statusposkey run-shell 'fish --no-config $cat status-pos-toggle'"
    test -n "$statusviskey"; and set -a f "bind-key -n $statusviskey run-shell 'fish --no-config $cat status-vis-toggle'"
    set -a f "set-hook -g client-session-changed {"
    set -a f "    run-shell \"fish --no-config $cat retitle\""
    set -a f "    if-shell -F '#{m:shellfish-*,#{client_session}}' {"
    set -a f "        run-shell \"fish --no-config $cat commandeer '#{client_name}' '#{client_session}' $landingon\""
    set -a f "    }"
    set -a f "}"
    set -a f "set-hook -g client-attached {"
    set -a f "    run-shell \"fish --no-config $cat on-attach '#{client_pid}' '#{client_tty}' '$color'\""
    set -a f "}"
    # Close path (spec "When a session closes", measured on 3.3a + 3.7b):
    # remain-on-exit keeps a dying session's last pane around long enough for
    # pane-died to move its client to landing before the hook kills it itself
    # -- `detach-on-destroy off` was tried and rejected (moves the client to
    # an unrelated MRU session before any hook runs). after-new-window/
    # after-split-window evict a window/split opened inside landing back to a
    # real session. 'off' reproduces today's behaviour exactly. Nested
    # if-shell/run-shell reuse the brace-block form already proven above
    # (client-session-changed) rather than escaped-quote strings.
    if test "$landingon" = on
        set -a f "set -g remain-on-exit on"
        # #{q:...}, NOT '#{...}': a literal single-quote wrapper breaks the sh
        # command the instant a session name itself contains an apostrophe
        # (e.g. "bob's") -- tmux substitutes the raw value first, so the quotes
        # never balance and the handler silently never runs (measured: rc0 on
        # source-file, no stderr, pane stuck dead forever under remain-on-exit).
        # #{q:...} has tmux do the shell-quoting itself, so no wrapper is needed.
        # The `||` fallback closes the pane even if the fish invocation itself
        # can't run at all (fish removed from PATH, categorizer deleted by
        # `fisher remove`) -- otherwise remain-on-exit leaves it dead forever.
        set -a f "set-hook -g pane-died {"
        set -a f "    run-shell \"fish --no-config $cat pane-died #{q:pane_id} #{q:session_name} || tmux kill-pane -t #{q:pane_id}\""
        set -a f "}"
        for hook in after-new-window after-split-window
            set -a f "set-hook -g $hook {"
            set -a f "    if-shell -F '#{m:_landing-*,#{session_name}}' {"
            set -a f "        run-shell \"fish --no-config $cat landing-evict #{q:pane_id} #{q:session_name}\""
            set -a f "    }"
            set -a f "}"
        end
    else
        set -a f "set -g remain-on-exit off"
        set -a f "set-hook -gu pane-died"
        set -a f "set-hook -gu after-new-window"
        set -a f "set-hook -gu after-split-window"
    end
    # Single quotes keep the command as it was typed: in double quotes tmux would expand its $ and ~.
    for cmd in launch continue resume
        set -a f "set -g @tmux_lives_$cmd '"(string replace -a "'" "'\\''" -- "$$cmd")"'"
    end
    # `set -ga` appends UNCONDITIONALLY and this fragment is re-sourced on every reload,
    # so a bare append grows without bound — 54 copies of each name observed on a host
    # with ~18 days of uptime. Guard each: append only when absent.
    # `show -gv update-environment` prints ONE NAME PER LINE (it is an array option), so
    # `grep -qx` is the exact test — and -x is load-bearing, since a substring match would
    # let LC_TERMINAL_VERSION satisfy the LC_TERMINAL check and silently drop it.
    # FAIL CLOSED: capture first and `&&`. A bare `! tmux show … | grep -qx X` takes the
    # PIPELINE's status, which is grep's 1 when tmux is unreachable — the `!` flips that
    # to true and the unbounded growth comes straight back, silently. With `&&`, a failed
    # `show` short-circuits to status 1 and nothing is appended.
    for uev in LC_TERMINAL LC_TERMINAL_VERSION
        set -a f "if-shell 'ue=\$(tmux show -gv update-environment) && ! printf \"%s\\n\" \"\$ue\" | grep -qx $uev' 'set -ga update-environment \"$uev\"'"
    end
    set -a f "# Load declared plugins via TPM (setup clones them); without this they are"
    set -a f "# present but never sourced — no resurrect save/restore, no continuum autosave."
    set -a f "run '~/.tmux/plugins/tpm/tpm'"
    printf '%s\n' $f
end

function __tmux_lives_save_unit_text --description 'systemd save-on-shutdown unit text'
    set -l user $argv[1]; set -l uid $argv[2]
    printf '%s\n' \
        "[Unit]" \
        "Description=Save user tmux sessions (resurrect) before shutdown" \
        "DefaultDependencies=no" "Before=shutdown.target" \
        "After=user@$uid.service" "Conflicts=shutdown.target" "" \
        "[Service]" "Type=oneshot" "RemainAfterExit=yes" "ExecStart=/usr/bin/true" \
        "ExecStop=/usr/bin/su - $user -c 'tmux run-shell ~/.tmux/plugins/tmux-resurrect/scripts/save.sh'" "" \
        "[Install]" "WantedBy=multi-user.target"
end

function __tmux_lives_restore_unit_text --description 'systemd restore-at-boot unit text'
    set -l user $argv[1]; set -l uid $argv[2]
    printf '%s\n' \
        "[Unit]" "Description=Restore user tmux sessions (resurrect) at boot" \
        "After=multi-user.target user@$uid.service" "" \
        "[Service]" "Type=oneshot" \
        "ExecStart=/usr/bin/su - $user -c 'fish -c __tmux_restore'" "" \
        "[Install]" "WantedBy=multi-user.target"
end

function __tmux_lives_ensure_source_line --description 'Idempotently source the fragment before the TPM run-line'
    set -l tmux_conf $argv[1]; set -l fragment $argv[2]
    set -l line "source-file $fragment"
    test -f $tmux_conf; or touch $tmux_conf
    grep -qF -- "$line" $tmux_conf; and return 0
    if grep -q "tpm/tpm" $tmux_conf
        set -l tmp (mktemp)
        awk -v L="$line" '/tpm\/tpm/ && !d {print L; d=1} {print}' $tmux_conf > $tmp
        mv $tmp $tmux_conf
    else
        printf '%s\n' "$line" >> $tmux_conf
    end
end

function __tmux_lives_persistence_note --description 'macOS/non-systemd persistence model (for tmux-lives setup)'
    echo "no systemd — persistence via continuum autosave + restore on first SSH login"
end

function __tmux_lives_persistence_status --description 'macOS/non-systemd persistence status line'
    echo "OK persistence via continuum autosave + first-access restore"
end

function __tmux_lives_reload --description 'source the tmux config into a running server (no-op if none)'
    set -l conf $argv[1]
    test -n "$conf"; or set conf "$HOME/.tmux.conf"
    # No server yet (fresh host): nothing to reload — the fragment loads when tmux starts.
    tmux list-sessions >/dev/null 2>&1; or return 0
    tmux source-file "$conf" 2>/dev/null
end

function __tmux_lives_write_fragment --description 'Render the managed fragment, wire ~/.tmux.conf, reload tmux'
    set -l cat "$__fish_config_dir/functions/tmux-categorize.fish"
    # Defense-in-depth: never render/wire/reload a fragment whose categorizer path
    # does not exist (e.g. a stray call with a test's temp $__fish_config_dir). Returning
    # here — before any write — keeps a rogue event from corrupting the live fragment.
    test -f $cat; or return
    set -l tmuxdir "$HOME/.config/tmux"
    set -l fragment "$tmuxdir/tmux-lives.conf"
    mkdir -p $tmuxdir
    __tmux_lives_render_fragment $cat (__tmux_lives_key tmux_lives_prefix_key S) (__tmux_lives_key tmux_lives_switcher_key M-s) (__tmux_lives_key tmux_lives_bar_color '') (__tmux_lives_key tmux_lives_status_invert 0) (__tmux_lives_key tmux_lives_modal_key M-m) (__tmux_lives_key tmux_lives_scratch_key M-t) (__tmux_lives_key tmux_lives_resize_key M-r) (__tmux_lives_key tmux_lives_status_pos_key C-M-a) (__tmux_lives_key tmux_lives_status_vis_key C-M-s) (__tmux_lives_key tmux_lives_cursor_style block) (__tmux_lives_key tmux_lives_theme_key M-k) (__tmux_lives_key tmux_lives_theme mono) (__tmux_lives_key tmux_lives_theme_lspan 0.55) (__tmux_lives_key tmux_lives_theme_peakc 0.11) (__tmux_lives_key tmux_lives_theme_peakpos 0.50) (__tmux_lives_key tmux_lives_theme_arrangement deep) (__tmux_lives_key tmux_lives_sync_terminals 'xterm*') (__tmux_lives_key tmux_lives_landing on) (__tmux_lives_key tmux_lives_launch '') (__tmux_lives_key tmux_lives_continue '') (__tmux_lives_key tmux_lives_resume '') > $fragment
    __tmux_lives_ensure_source_line "$HOME/.tmux.conf" $fragment
    __tmux_lives_reload
end

function __tmux_lives_setup --description 'tmux-lives: install fragment + tmux.conf wiring + TPM plugins + systemd units'
    set -l tmuxdir "$HOME/.config/tmux"
    set -l fragment "$tmuxdir/tmux-lives.conf"

    set -l tpm "$HOME/.tmux/plugins/tpm"
    test -d $tpm; or git clone -q https://github.com/tmux-plugins/tpm $tpm
    for p in tmux-resurrect tmux-continuum
        set -l d "$HOME/.tmux/plugins/$p"
        test -d $d; or git clone -q https://github.com/tmux-plugins/$p $d
    end
    echo "tmux-lives setup: TPM + resurrect + continuum present"

    __tmux_lives_write_fragment
    echo "tmux-lives setup: wrote $fragment"
    echo "tmux-lives setup: ensured source-file line in ~/.tmux.conf"

    __tmux_lives_seed_baseline (__tmux_lives_baseline_path)
    echo "tmux-lives setup: baseline file at "(__tmux_lives_baseline_path)" (edit: tmux-lives setup conf edit)"

    if type -q systemctl
        set -l user (id -un); set -l uid (id -u)
        echo "tmux-lives setup: installing systemd units (sudo required)…"
        __tmux_lives_save_unit_text $user $uid | sudo tee /etc/systemd/system/tmux-resurrect-save.service >/dev/null
        __tmux_lives_restore_unit_text $user $uid | sudo tee /etc/systemd/system/tmux-resurrect-restore.service >/dev/null
        sudo systemctl daemon-reload
        sudo systemctl enable --now tmux-resurrect-save.service
        sudo systemctl enable tmux-resurrect-restore.service
        echo "tmux-lives setup: systemd units installed + enabled"
    else
        echo "tmux-lives setup: "(__tmux_lives_persistence_note)
    end
    set -l had_server 0
    tmux list-sessions >/dev/null 2>&1; and set had_server 1
    if test $had_server -eq 1
        echo "tmux-lives setup: done — reloaded the running tmux; the switcher + persistence are live now."
    else
        echo "tmux-lives setup: done — start tmux to load the fragment."
    end
    echo "tmux-lives setup: run 'tmux-lives setup verify' anytime to check the install."
end

function __tmux_lives_remove_source_line --description 'Remove the fragment source-file line'
    set -l tmux_conf $argv[1]; set -l fragment $argv[2]
    test -f $tmux_conf; or return 0
    set -l tmp (mktemp)
    grep -vF -- "source-file $fragment" $tmux_conf > $tmp
    mv $tmp $tmux_conf
end

function __tmux_lives_teardown_hooks --description 'internal: undo the landing close-path server options (remain-on-exit is global — teardown and the off switch must both restore it). Honors the tmux_lives_tmux_socket test seam; no-op with no server.'
    if set -q tmux_lives_tmux_socket
        command tmux -L $tmux_lives_tmux_socket list-sessions >/dev/null 2>&1; or return 0
        command tmux -L $tmux_lives_tmux_socket set -g remain-on-exit off 2>/dev/null
        command tmux -L $tmux_lives_tmux_socket set-hook -gu pane-died 2>/dev/null
        command tmux -L $tmux_lives_tmux_socket set-hook -gu after-new-window 2>/dev/null
        command tmux -L $tmux_lives_tmux_socket set-hook -gu after-split-window 2>/dev/null
    else
        tmux list-sessions >/dev/null 2>&1; or return 0
        tmux set -g remain-on-exit off 2>/dev/null
        tmux set-hook -gu pane-died 2>/dev/null
        tmux set-hook -gu after-new-window 2>/dev/null
        tmux set-hook -gu after-split-window 2>/dev/null
    end
end

function __tmux_lives_teardown --description 'tmux-lives: remove fragment + tmux.conf wiring + systemd units'
    set -l fragment "$HOME/.config/tmux/tmux-lives.conf"
    __tmux_lives_remove_source_line "$HOME/.tmux.conf" $fragment
    rm -f $fragment
    __tmux_lives_teardown_hooks
    echo "tmux-lives teardown: removed fragment + source-file line"
    if type -q systemctl
        echo "tmux-lives teardown: removing systemd units (sudo)…"
        sudo systemctl disable --now tmux-resurrect-save.service 2>/dev/null
        sudo systemctl disable tmux-resurrect-restore.service 2>/dev/null
        sudo rm -f /etc/systemd/system/tmux-resurrect-{save,restore}.service
        sudo systemctl daemon-reload
        echo "tmux-lives teardown: systemd units removed"
    end
    echo "tmux-lives teardown: done. (TPM plugins under ~/.tmux/plugins left in place.)"
end

function __tmux_lives_status_lines --description 'One status line per tmux-lives layer'
    set -l cat "$__fish_config_dir/functions/tmux-categorize.fish"
    set -l fragment "$HOME/.config/tmux/tmux-lives.conf"
    set -l r
    test -f "$__fish_config_dir/conf.d/tmux.fish"; and set -a r "OK conf.d/tmux.fish deployed"; or set -a r "MISSING conf.d/tmux.fish (fisher install …)"
    test -f $cat; and set -a r "OK categorizer deployed"; or set -a r "MISSING categorizer"
    test -f $fragment; and set -a r "OK tmux fragment present"; or set -a r "MISSING tmux fragment (run tmux-lives setup)"
    grep -qF -- "source-file $fragment" "$HOME/.tmux.conf" 2>/dev/null; and set -a r "OK ~/.tmux.conf sources fragment"; or set -a r "MISSING source-file line"
    test -d "$HOME/.tmux/plugins/tmux-resurrect"; and set -a r "OK tmux-resurrect present"; or set -a r "MISSING tmux-resurrect"
    if type -q systemctl
        systemctl is-enabled tmux-resurrect-save.service >/dev/null 2>&1; and set -a r "OK save service enabled"; or set -a r "MISSING save service (run tmux-lives setup)"
    else
        set -a r (__tmux_lives_persistence_status)
    end
    set -l pk (__tmux_lives_key tmux_lives_prefix_key S); test -n "$pk"; or set pk '(off)'
    set -l sk (__tmux_lives_key tmux_lives_switcher_key M-s); test -n "$sk"; or set sk '(off)'
    set -a r "OK switcher keys: prefix=$pk  no-prefix=$sk"
    set -l bc (__tmux_lives_key tmux_lives_bar_color ''); test -n "$bc"; or set bc '(none)'
    if test "$bc" = '(none)'
        set -a r "OK bar color: $bc"
    else
        set -l bdir lighter; test (__tmux_lives_key tmux_lives_status_invert 0) = 1; and set bdir darker
        set -a r "OK bar color: $bc (status bar: $bdir)"
    end
    set -l bf (__tmux_lives_baseline_path)
    test -e $bf; and set -a r "OK baseline $bf present"; or set -a r "OK baseline $bf (none yet)"
    printf '%s\n' $r
end

function __tmux_lives_help_hint --description 'Pointer to the tmux-lives help command'
    echo 'Run `tmux-lives` to see all commands.'
end

function __tmux_lives_box --argument-names title --description 'frame stdin lines in a rounded, orange-bordered box titled <title>'
    set -l ORG (printf '\e[38;5;208m')
    set -l RST (printf '\e[0m')
    set -l lines
    while read -l l
        set -a lines "$l"
    end
    # content-field width = widest line, measured in DISPLAY columns; at least wide
    # enough for the title that sits in the top edge
    set -l cw 0
    for l in $lines
        set -l w (string length --visible -- "$l")
        test $w -gt $cw; and set cw $w
    end
    set -l tw (string length --visible -- "$title")
    set -l tmin (math "$tw + 2")
    test $tmin -gt $cw; and set cw $tmin
    # top edge:  ╭─ <title> ─…─╮   (frame orange, title in the default fg)
    printf '%s╭─ %s%s%s %s╮%s\n' $ORG $RST "$title" $ORG (string repeat -n (math "$cw - $tw - 1") ─) $RST
    # content rows:  │ <line padded to cw> │
    # NB: pad goes through a quoted var — an inline (string repeat -n 0 …) yields ZERO
    # args (not one empty string), which would shift the trailing printf args.
    for l in $lines
        set -l pad (string repeat -n (math "$cw - "(string length --visible -- "$l")) ' ')
        printf '%s│%s %s%s %s│%s\n' $ORG $RST "$l" "$pad" $ORG $RST
    end
    # bottom edge:  ╰─…─╯
    printf '%s╰%s╯%s\n' $ORG (string repeat -n (math "$cw + 2") ─) $RST
end

function __tmux_lives_help_lines --description 'tmux-lives help content (unframed; alias-first columns)'
    printf '%s\n' \
        'categorized tmux sessions, switcher & persistence' \
        '' \
        'USAGE' \
        '  tmux-lives <command> [options]' \
        ''
    # alias-first rows — printf field widths align the columns (alias 2, command+args 28).
    # close keeps its `q` alias in the dispatcher but the help shows only `x`.
    printf '%-2s%-28s%s\n' '' 'setup <command> [options]' 'run `tmux-lives setup -h` for details'
    printf '%-2s%-28s%s\n' '' '' 'install · verify · teardown · keys · auto'
    printf '%-2s%-28s%s\n' u 'update' 'update the plugin (fisher update)'
    echo ''
    printf '%-2s%-28s%s\n' n 'new [name]' 'create a new session (optional name)'
    printf '%-2s%-28s%s\n' '' 'claude' "go to this folder's Claude, or continue it"
    printf '%-2s%-28s%s\n' a 'attach <name> [-t]' 'attach to a session (-t takes it)'
    printf '%-2s%-28s%s\n' p 'picker [-t]' 'open the session switcher (-t takes it)'
    printf '%-2s%-28s%s\n' f 'fix' 'repair the SSH agent socket'
    printf '%-2s%-28s%s\n' c 'categorize' 're-categorize sessions (fix a bad name)'
    printf '%-2s%-28s%s\n' '' 'clear [-q|-x]' 'kill idle sessions (-q/-x also closes)'
    printf '%-2s%-28s%s\n' x 'close' 'kill the current session and exit'
end

function __tmux_lives_help --description 'tmux-lives command list'
    __tmux_lives_help_lines | __tmux_lives_box 'tmux-lives'
end

function __tmux_lives_keys_cmd --description 'tmux-lives setup keys [-p K] [-s K]'
    if test (count $argv) -eq 0
        echo "switcher keys: prefix="(__tmux_lives_key tmux_lives_prefix_key S)"  no-prefix="(__tmux_lives_key tmux_lives_switcher_key M-s)
        return 0
    end
    set -l changed 0
    while test (count $argv) -ge 2
        switch $argv[1]
            case -p --prefix-key
                set -U tmux_lives_prefix_key $argv[2]; set changed 1; set -e argv[1..2]
            case -s --switcher-key
                set -U tmux_lives_switcher_key $argv[2]; set changed 1; set -e argv[1..2]
            case --modal-key
                set -U tmux_lives_modal_key $argv[2]; set changed 1; set -e argv[1..2]
            case --scratch-key
                set -U tmux_lives_scratch_key $argv[2]; set changed 1; set -e argv[1..2]
            case --resize-key
                set -U tmux_lives_resize_key $argv[2]; set changed 1; set -e argv[1..2]
            case --status-pos-key
                set -U tmux_lives_status_pos_key $argv[2]; set changed 1; set -e argv[1..2]
            case --status-vis-key
                set -U tmux_lives_status_vis_key $argv[2]; set changed 1; set -e argv[1..2]
            case --theme-key
                set -U tmux_lives_theme_key $argv[2]; set changed 1; set -e argv[1..2]
            case '*'
                echo "tmux-lives setup keys: unknown option '$argv[1]'" >&2; return 1
        end
    end
    if test (count $argv) -gt 0
        echo "tmux-lives setup keys: incomplete option '$argv[1]'" >&2; return 1
    end
    test $changed -eq 1; and __tmux_lives_write_fragment
end

function __tmux_lives_seed_hex --argument-names css --description 'css color (#rrggbb / #rgb / rgb()) -> #rrggbb, lowercased; anything else (named colors, color(p3 ...)) -> nothing'
    set -l color (string lower -- "$css")
    test -n "$color"; or return
    set -l m (string match -rg '^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$' -- $color)
    if test (count $m) -eq 3
        echo $color
        return
    end
    set m (string match -rg '^#([0-9a-f])([0-9a-f])([0-9a-f])$' -- $color)
    if test (count $m) -eq 3
        echo "#$m[1]$m[1]$m[2]$m[2]$m[3]$m[3]"
        return
    end
    set m (string match -rg '^rgba?\(\s*([0-9]+)\s*,\s*([0-9]+)\s*,\s*([0-9]+)' -- $color)
    if test (count $m) -eq 3
        set -l r $m[1]; set -l g $m[2]; set -l b $m[3]
        for v in r g b
            set -l x $$v
            test "$x" -gt 255; and set $v 255
        end
        printf '#%02x%02x%02x\n' $r $g $b
    end
end

function __tmux_lives_derive_status --description 'css color + invert(0/1) -> "bg=#rrggbb,fg=#rrggbb" for status-style; empty if unparseable'
    set -l invert $argv[2]
    set -l hexin (__tmux_lives_seed_hex $argv[1])
    test -n "$hexin"; or return
    set -l m (string match -rg '^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$' -- $hexin)
    set -l r (math "0x$m[1]"); set -l g (math "0x$m[2]"); set -l b (math "0x$m[3]")
    if test "$invert" = 1
        set r (math "round($r * 0.75)"); set g (math "round($g * 0.75)"); set b (math "round($b * 0.75)")
    else
        set r (math "round($r + (255 - $r) * 0.25)"); set g (math "round($g + (255 - $g) * 0.25)"); set b (math "round($b + (255 - $b) * 0.25)")
    end
    set -l hex (printf '#%02x%02x%02x' $r $g $b)
    # Tinted text (Light tint f=0.68): a hex shade of the bar's own hue, blended toward
    # white (dark bar) or black (light bar). Palette-independent; visible hue, still clearly
    # light/dark. fish `math` has no comparison operators -> integer luminance + test.
    set -l L (math "round(0.299 * $r + 0.587 * $g + 0.114 * $b)")
    set -l tr; set -l tg; set -l tb
    if test $L -gt 140
        set tr (math "round($r * 0.32)"); set tg (math "round($g * 0.32)"); set tb (math "round($b * 0.32)")
    else
        set tr (math "round($r + (255 - $r) * 0.68)"); set tg (math "round($g + (255 - $g) * 0.68)"); set tb (math "round($b + (255 - $b) * 0.68)")
    end
    echo "bg=$hex,fg="(printf '#%02x%02x%02x' $tr $tg $tb)
end

# --- OKLCH conversion core (perceptual color space; feeds the v2 palette engine) ---
# sRGB <-> linear-light helpers (IEC 61966-2-1).
function __tmux_lives_lin_decode --argument c --description 'sRGB channel [0,1] -> linear-light (IEC 61966-2-1 EOTF)'
    if test $c -le 0.04045; math "$c / 12.92"; else; math "(($c + 0.055) / 1.055) ^ 2.4"; end
end
function __tmux_lives_lin_encode --argument c --description 'linear-light channel [0,1] -> sRGB (IEC 61966-2-1 OETF); c already clipped to [0,1]'
    if test $c -le 0.0031308; math "$c * 12.92"; else; math "1.055 * ($c ^ (1 / 2.4)) - 0.055"; end
end
function __tmux_lives_clip01 --argument v --description 'clamp a number into [0,1]'
    if test $v -lt 0; echo 0; return; end
    if test $v -gt 1; echo 1; return; end
    echo $v
end
function __tmux_lives_hex_to_rgb01_uncached --argument hex --description 'uncached core: #rrggbb -> r,g,b (0-1) one per line'
    set -l h (string replace -r '^#' '' $hex)
    printf "%s\n" (math "0x"(string sub -s 1 -l 2 $h)"/255") (math "0x"(string sub -s 3 -l 2 $h)"/255") (math "0x"(string sub -s 5 -l 2 $h)"/255")
end
function __tmux_lives_hex_to_rgb01 --argument hex --description 'memoizing front for __tmux_lives_hex_to_rgb01_uncached. Pure function, so the memo is process-lifetime and needs no invalidation: the engine decodes the same hexes over and over (measured: 1,699 calls for 521 distinct hexes across one catalog render), and each decode is ~0.8ms of fish math.'
    set -l i (contains -i -- "$hex" $__tml_hr_keys)
    if test -n "$i"
        printf '%s\n' (string split ' ' -- $__tml_hr_vals[$i])
        return
    end
    set -l v (__tmux_lives_hex_to_rgb01_uncached $hex)
    set -ga __tml_hr_keys "$hex"
    set -ga __tml_hr_vals (string join ' ' $v)
    printf '%s\n' $v
end
function __tmux_lives_linrgb_to_hex --argument r g b --description 'linear-light r,g,b (unclamped) -> #rrggbb (gamma-encode + clip01 + round)'
    set -l re (__tmux_lives_clip01 (__tmux_lives_lin_encode (__tmux_lives_clip01 $r)))
    set -l ge (__tmux_lives_clip01 (__tmux_lives_lin_encode (__tmux_lives_clip01 $g)))
    set -l be (__tmux_lives_clip01 (__tmux_lives_lin_encode (__tmux_lives_clip01 $b)))
    printf "#%02x%02x%02x\n" (math "round($re*255)") (math "round($ge*255)") (math "round($be*255)")
end
function __tmux_lives_rgb_to_oklch_uncached --argument r g b --description 'uncached core: sRGB (0-1) -> OKLCH: prints L, C, H(deg 0-360) one per line'
    set -l rl (__tmux_lives_lin_decode $r); set -l gl (__tmux_lives_lin_decode $g); set -l bl (__tmux_lives_lin_decode $b)
    set -l l (math "0.4122214708*$rl + 0.5363325363*$gl + 0.0514459929*$bl")
    set -l m (math "0.2119034982*$rl + 0.6806995451*$gl + 0.1073969566*$bl")
    set -l s (math "0.0883024619*$rl + 0.2817188376*$gl + 0.6299787005*$bl")
    set -l lp (math "$l ^ (1/3)"); set -l mp (math "$m ^ (1/3)"); set -l sp (math "$s ^ (1/3)")
    set -l L (math "0.2104542553*$lp + 0.7936177850*$mp - 0.0040720468*$sp")
    set -l a (math "1.9779984951*$lp - 2.4285922050*$mp + 0.4505937099*$sp")
    set -l b (math "0.0259040371*$lp + 0.7827717662*$mp - 0.8086757660*$sp")
    set -l C (math "sqrt($a^2 + $b^2)")
    set -l H (math "atan2($b, $a) * 180 / $__tmux_lives_pi")
    if test $H -lt 0; set H (math "$H + 360"); end
    printf "%s\n" $L $C $H
end
function __tmux_lives_rgb_to_oklch --argument r g b --description 'memoizing front for __tmux_lives_rgb_to_oklch_uncached. Pure function, process-lifetime memo, keyed by the exact "$r $g $b" argument text -- same rationale as __tmux_lives_hex_to_rgb01 (measured: rgb_to_oklch is 0.8ms/call and the engine calls it thousands of times per catalog render for a small set of distinct triples).'
    set -l key "$r $g $b"
    set -l i (contains -i -- "$key" $__tml_ro_keys)
    if test -n "$i"
        printf '%s\n' (string split ' ' -- $__tml_ro_vals[$i])
        return
    end
    set -l v (__tmux_lives_rgb_to_oklch_uncached $r $g $b)
    set -ga __tml_ro_keys "$key"
    set -ga __tml_ro_vals (string join ' ' $v)
    printf '%s\n' $v
end
function __tmux_lives_oklch_to_linrgb --argument L C H --description 'OKLCH -> linear r,g,b (unclamped) one per line'
    set -l Hrad (math "$H * $__tmux_lives_pi / 180")
    set -l a (math "$C * cos($Hrad)"); set -l b (math "$C * sin($Hrad)")
    set -l lp (math "$L + 0.3963377774*$a + 0.2158037573*$b")
    set -l mp (math "$L - 0.1055613458*$a - 0.0638541728*$b")
    set -l sp (math "$L - 0.0894841775*$a - 1.2914855480*$b")
    set -l l (math "$lp ^ 3"); set -l m (math "$mp ^ 3"); set -l s (math "$sp ^ 3")
    printf "%s\n" (math "4.0767416621*$l - 3.3077115913*$m + 0.2309699292*$s") (math "-1.2684380046*$l + 2.6097574011*$m - 0.3413193965*$s") (math "-0.0041960863*$l - 0.7034186147*$m + 1.7076147010*$s")
end
function __tmux_lives_in_gamut --argument r g b --description 'linear r,g,b each in [0,1]? -> 1/0'
    for v in $r $g $b
        if test $v -lt 0; echo 0; return; end
        if test $v -gt 1; echo 0; return; end
    end
    echo 1
end
function __tmux_lives_gamut_chroma --argument L H Ctarget --description 'max in-gamut chroma <= Ctarget (12-iter bisection)'
    set -l rgb (__tmux_lives_oklch_to_linrgb $L $Ctarget $H)
    if test (__tmux_lives_in_gamut $rgb[1] $rgb[2] $rgb[3]) -eq 1; echo $Ctarget; return; end
    set -l lo 0; set -l hi $Ctarget
    set -l i 0
    while test $i -lt 12
        set i (math $i + 1)
        set -l mid (math "($lo + $hi) / 2")
        set -l rgb2 (__tmux_lives_oklch_to_linrgb $L $mid $H)
        if test (__tmux_lives_in_gamut $rgb2[1] $rgb2[2] $rgb2[3]) -eq 1; set lo $mid; else; set hi $mid; end
    end
    echo $lo
end
function __tmux_lives_oklch_hex --argument L C H --description 'OKLCH -> #rrggbb (chroma gamut-clamped, gamma-encoded, clipped)'
    set -l Cg (__tmux_lives_gamut_chroma $L $H $C)
    set -l rgb (__tmux_lives_oklch_to_linrgb $L $Cg $H)
    __tmux_lives_linrgb_to_hex $rgb[1] $rgb[2] $rgb[3]
end
function __tmux_lives_norm360 --argument h --description 'wrap a hue in degrees into [0,360)'
    set -l hh $h
    while test $hh -lt 0; set hh (math "$hh + 360"); end
    while test $hh -ge 360; set hh (math "$hh - 360"); end
    echo $hh
end
function __tmux_lives_theme_anchors --argument-names hue mode --description 'v6 harmony: a seed hue + a harmony mode -> 1-4 hue angles, wrapped into [0,360). Hues ONLY — no lightness, no chroma; those are the ramps job. The seeds own hue is always anchor one in every mode, so the seed anchors the palette rather than merely influencing it. This replaces the v5 signed-travel relationships, which walk an arc and therefore cannot produce SEPARATED hue families: triadic and square need hues to jump. Unknown mode -> nothing, status 1.'
    set -l offs
    switch "$mode"
        case mono
            set offs 0
        case analogous
            # 0 first, not -30: the seed must be anchor ONE in every mode.
            set offs 0 -30 30
        case complementary
            set offs 0 180
        case split
            set offs 0 150 210
        case triadic
            set offs 0 120 240
        case tetradic
            set offs 0 60 180 240
        case square
            set offs 0 90 180 270
        case '*'
            return 1
    end
    for o in $offs
        __tmux_lives_norm360 (math "$hue + $o")
    end
end

function __tmux_lives_theme_ramp --argument-names seedL Lspan peakC peakPos n --description 'v6 value structure: <n> (L, C) pairs, dark to light, one per line as "<L> <C>". Lightness spreads across a window of width <Lspan> positioned so the SEEDS OWN L falls inside it — that is how the seed stops being hue-only, which is the v5 defect this replaces (there, seed chroma and lightness were discarded entirely and every saturated seed converged on the same bar). Chroma peaks at <peakPos> (0 = darkest end, 1 = lightest) with maximum <peakC>, falling toward a floor away from the peak. The three are INDEPENDENT by design and by test: measured on 16 real palettes, peakC vs Lspan r = -0.29, so collapsing them into one "intensity" axis would be wrong.'
    test "$n" -lt 2; and return 1
    # Centre the window on the seed, then SHIFT (never shrink) to stay in gamut,
    # so a dark or light seed keeps the span the recipe asked for.
    set -l half (math "$Lspan / 2")
    set -l lo (math "$seedL - $half")
    set -l hi (math "$seedL + $half")
    if test "$lo" -lt 0.05
        set hi (math "$hi + (0.05 - $lo)")
        set lo 0.05
    end
    if test "$hi" -gt 0.97
        set lo (math "$lo - ($hi - 0.97)")
        set hi 0.97
    end
    test "$lo" -lt 0.05; and set lo 0.05
    set -l step (math "($hi - $lo) / ($n - 1)")
    # Chroma floor: away from the peak the ramp relaxes toward this rather than
    # to zero, so a muted recipe still reads as tinted rather than grey.
    set -l cfloor 0.012
    set -l far (math "max($peakPos, 1 - $peakPos)")
    # Defensive, not reachable: max(p, 1-p) >= 0.5 for every real p, so $far
    # can never fall below 0.0001 (it would require peakPos simultaneously
    # closer than 0.0001 to both 0 and 1). Kept as a fail-safe contract guard
    # against a future division by a near-zero $far, not a live path.
    test "$far" -lt 0.0001; and set far 1
    for i in (seq $n)
        set -l L (math "$lo + $step * ($i - 1)")
        set -l tpos (math "($i - 1) / ($n - 1)")
        set -l d (math "abs($tpos - $peakPos)")
        set -l frac (math "1 - ($d / $far)")
        test "$frac" -lt 0; and set frac 0
        set -l C (math "$cfloor + ($peakC - $cfloor) * $frac")
        test "$C" -lt 0; and set C 0
        printf '%s %s\n' $L $C
    end
end

function __tmux_lives_theme_arrangements --description 'v6: the six arrangement pattern names, fixed order. A fixed enumerable set rather than one of 7! orderings, so the roll space is a known size and every pattern is testable.'
    printf '%s\n' deep bright centre split stack accent
end

function __tmux_lives_theme_rampidx --argument-names pattern --description 'v6: an arrangement pattern -> its seven ramp indices, position i naming the ramp index that becomes role i (bar sep tabs active windows cap text). THE one home of the table: __tmux_lives_theme_arrange permutes with it and __tmux_lives_theme_constrain selects the text-floor swap partner with it, so the two cannot drift. Unknown pattern -> nothing, status 1.'
    switch "$pattern"
        case deep
            printf '%s\n' 1 4 2 6 5 3 7
        case bright
            printf '%s\n' 4 5 3 7 6 2 1
        case centre
            printf '%s\n' 3 5 2 6 7 4 1
        case split
            printf '%s\n' 1 3 4 5 6 2 7
        case stack
            printf '%s\n' 2 5 3 6 4 1 7
        case accent
            printf '%s\n' 3 5 4 6 2 1 7
        case '*'
            return 1
    end
end

function __tmux_lives_theme_arrange --argument-names pattern --description 'v6: seven ramp-ordered hexes (dark to light) in $argv[2..8] -> the same seven reordered into role order bar sep tabs active windows cap text. Each pattern is a permutation of ramp indices; position i names the ramp index that becomes role i. A PURE permutation — every output colour is one of the seven inputs, always. Unknown pattern -> nothing, status 1.'
    set -l hexes $argv[2..8]
    test (count $hexes) -eq 7; or return 1
    set -l idx (__tmux_lives_theme_rampidx "$pattern")
    test (count $idx) -eq 7; or return 1
    set -l out
    for i in $idx
        set -a out $hexes[$i]
    end
    printf '%s\n' $out
end

function __tmux_lives_theme_floor_role --description 'v6: force ONE foreground role to clear <floor> OKLCH lightness against bar (role 1), by swapping with another unlocked foreground role first and nudging its lightness only if no swap suffices. Prints the seven role hexes. <locked> is a comma-separated list of role indices that may not donate — roles already floored by an earlier call, so a later role can never undo an earlier guarantee. Extracted verbatim from the single-role text floor; the comments below record review-caught defects and measured counter-examples that all still hold.'
    set -l floor $argv[1]
    set -l role $argv[2]
    set -l pat "$argv[3]"
    set -l lockcsv "$argv[4]"
    set -l out $argv[5..11]
    test (count $out) -eq 7; or return 1

    # The floor. Role 1 is bar, role 7 is text.
    set -l lb (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[1]))
    set -l lt (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[$role]))
    if test (math "abs($lt[1] - $lb[1])") -lt $floor
        # Find the colour furthest in lightness from bar and swap it into text,
        # preserving the permutation (the displaced colour takes text's old slot)
        # so no colour is dropped or duplicated.
        set -l best $role
        set -l bestd (math "abs($lt[1] - $lb[1])")
        # Spec constraint C2: candidates are the SMALL roles only — 2 sep,
        # 4 active, 5 windows. NOT (seq 2 6), which would include 3 tabs and
        # 6 cap. This is a restriction, not a shorthand: do not "simplify" it
        # back to a range. A swap is an EXCHANGE, so a big role chosen here
        # receives text's colour, and text is often light — measured at this
        # function's own contract boundary, cap came back at L 0.879756 from
        # an input whose big roles all entered at or below L 0.659, breaching
        # bound 3 by 0.18. The floor runs LAST, after both clamps, so nothing
        # downstream can catch that. No shipped arrangement table reaches the
        # case today (swept over 3,024 renders, `best` is only ever 7, 5, 4 or
        # 2, and restricting the range leaves all 3,024 byte-identical) — the
        # table is what a future task edits, which is why the restriction
        # belongs here rather than in the tables.
        #
        # This set (2 4 5) is the other half of the big-role set at :777
        # (1 3 6) — an unlinked partition, not a shared constant. Nothing
        # checks the two stay in sync; if either changes, check the other
        # by hand.
        set -l locked (string split ',' -- "$lockcsv")
        set -l cands
        for i in 2 4 5 7
            test $i -eq $role; and continue
            contains -- "$i" $locked; and continue
            set -a cands $i
        end
        # Selection is STRUCTURAL when the pattern is known: ramp indices are
        # integers and distinct by construction, so there is no tie to sit on
        # and no engine constant can flip which colour becomes text. The float
        # argmax it replaces had 188 of 2,142 floor-firing rows within 0.0005
        # of a tie, and a flip EXCHANGES two roles' colours (worst measured
        # 0.36 in lightness) — which would silently repaint a stored recipe.
        # Mirrors the float rule exactly: text is the incumbent and a
        # candidate must STRICTLY beat it.
        set -l ridx (__tmux_lives_theme_rampidx "$pat")
        if test (count $ridx) -eq 7
            set -l bd (math "abs($ridx[$role] - $ridx[1])")
            for i in $cands
                set -l d (math "abs($ridx[$i] - $ridx[1])")
                if test "$d" -gt "$bd"
                    set best $i
                    set bd $d
                end
            end
        else
            for i in $cands
                set -l li (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[$i]))
                set -l d (math "abs($li[1] - $lb[1])")
                if test "$d" -gt "$bestd"
                    set best $i
                    set bestd $d
                end
            end
        end
        # Task 3 investigated a donor-side guard here: before committing,
        # reject any donor that could not itself clear ITS OWN (lower) floor
        # with the colour this role is about to reject onto it -- a swap is
        # an EXCHANGE, so $best receives $out[$role]'s current, too-close
        # value. Investigated and NOT added: it would be dead code, because
        # the invariant it would protect is already guaranteed structurally
        # by two properties this loop and stage two already have:
        #   1. $best is drawn only from $cands, which excludes every LOCKED
        #      role -- i.e. only roles that have not yet had their OWN turn
        #      in this fixed, descending-floor loop (call order 7,4,5,2).
        #      Every unlocked candidate WILL get its own turn later, and once
        #      locked a role's value is never touched again -- so whatever a
        #      donor is left holding here is necessarily re-examined on its
        #      own terms before this function returns for the last time.
        #   2. That later turn's stage-two nudge computes its target
        #      lightness as bar's L +/- THAT ROLE'S OWN floor (see `$up`/`$dn`
        #      below) -- a formula that depends on bar and the role's own
        #      floor ONLY, never on whatever lightness the role currently
        #      holds. A donor left holding a rejected, too-close colour is
        #      therefore a transient state: its own turn pushes it to a
        #      floor-clearing lightness exactly as it would if no swap had
        #      ever touched it.
        # Verified, not just argued: a fixture built to chain this
        # donor-poisoning across all four floors (bar plus text, active,
        # windows and sep each within 0.001-0.03 of bar, so every role but
        # one lone far donor needs its own floor turn) still cleared every
        # floor when swept across bar L 0.10-0.695, five near-bar offsets,
        # all six arrangement patterns and the float fallback (~2,000 direct
        # `__tmux_lives_theme_constrain` checks): zero floor breaches, worst
        # margin 0.000001 (the nudge loop stops the instant it clears, so a
        # razor-thin margin is expected and is not itself a defect -- see the
        # "razor-thin sliver" note in stage two below). The same sweep run
        # with every role sharing one hue DID turn up a repeated hex between
        # two roles; traced to two INDEPENDENT no-white-ceiling clamps (both
        # this function's stage two and the earlier no-white pass in
        # __tmux_lives_theme_constrain push toward L 0.88 / C 0.055) landing
        # on the identical value by coincidence of sharing a hue, not a swap
        # copying instead of exchanging -- it vanished the moment each role
        # used a distinct hue. T3 in tests/test-tmux-install.fish pins the
        # adversarial fixture as permanent regression cover.
        if test $best -ne $role
            set -l tmp $out[$role]
            set out[$role] $out[$best]
            set out[$best] $tmp
        end
        # Stage two. A mid-ramp bar can have NOTHING far enough away inside its
        # own palette — measured, centre reaches only 0.309 and accent 0.358
        # against a 0.40 floor. Legibility is correctness, not taste, so push
        # text's LIGHTNESS to the floor while keeping its HUE and REQUESTING
        # the chroma it drew from the harmony. Only hue is actually guaranteed:
        # sRGB has little to no chroma headroom near white or black, so a push
        # toward the light or dark extreme can lose most of the requested
        # chroma (measured 20%-93% loss) even though the hue survives intact.
        # It stays a generated colour; only L is constrained, and only when the
        # swap was not enough.
        set -l lt2 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[$role]))
        if test (math "abs($lt2[1] - $lb[1])") -lt $floor
            set -l up (math "$lb[1] + $floor")
            set -l dn (math "$lb[1] - $floor")
            set -l newL $up
            set -l dir 1
            # 0.88, not 0.97: the light end must stay tinted, never near-white.
            # With bar clamped at 0.70 this makes the floor fall to the dark
            # side whenever the light side would breach, so the contrast floor
            # and the no-white rule stay simultaneously satisfiable.
            test "$up" -gt 0.88; and set newL $dn; and set dir -1
            # Encoding L,C,H to a hex and back is lossy (8-bit sRGB rounding),
            # so a target placed exactly ON the floor can round to just under
            # it (measured: accent lands 0.001 short of 0.40 without this).
            # Nudge outward in the same direction until the ACTUAL round-tripped
            # gap clears the floor, rather than trusting the requested L.
            set -l cand (__tmux_lives_oklch_hex $newL $lt2[2] $lt2[3])
            set -l tries 0
            while test $tries -lt 10
                set -l back (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $cand))
                test (math "abs($back[1] - $lb[1])") -ge $floor; and break
                set newL (math "$newL + $dir * 0.01")
                test "$newL" -gt 0.88; and set newL 0.88
                test "$newL" -lt 0.05; and set newL 0.05
                set cand (__tmux_lives_oklch_hex $newL $lt2[2] $lt2[3])
                set tries (math "$tries + 1")
            end
            # Verify the loop's OWN result rather than trusting it exited
            # clean — the loop can exhaust its budget without ever re-checking
            # the final nudge it computed, which would silently ship a `text`
            # that violates the one hard rule. Best effort, never silent: if
            # ten nudges were not enough, fall back to whichever extreme is
            # further from bar (0.88 or 0.05), which maximises the achievable
            # gap while staying inside the no-white ceiling. Review-caught:
            # this used to target a literal 0.97, ignoring the ceiling above.
            set -l final (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $cand))
            if test (math "abs($final[1] - $lb[1])") -lt $floor
                set -l dHi (math "abs(0.88 - $lb[1])")
                set -l dLo (math "abs($lb[1] - 0.05)")
                set -l extremeL 0.88
                test "$dLo" -gt "$dHi"; and set extremeL 0.05
                set cand (__tmux_lives_oklch_hex $extremeL $lt2[2] $lt2[3])
            end
            # C3 re-check. Review-caught: stage two SYNTHESISES a brand new
            # lightness on both exit paths above (the nudge loop and the
            # extreme fallback), and either can round-trip past the no-white
            # ceiling — in EITHER direction. A target placed just under 0.88
            # can round DOWN, which used to freeze the nudge loop's own
            # progress (every +0.01 nudge re-clamps to the SAME candidate,
            # ten times, with zero gap gained — measured: bar L 0.4798 stalls
            # at gap 0.399785 for all ten tries). A target placed AT 0.88 can
            # round UP past it on the loop's early-break exit (measured:
            # L 0.88045). The swap above never needs this: every OTHER role
            # already cleared C3 before the floor ran, so only stage two's
            # own synthesis can reintroduce a violation.
            set -l fo (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $cand))
            set -l fL $fo[1]
            set -l fC $fo[2]
            set -l fH $fo[3]
            set -l fchanged 0
            if test "$fL" -gt 0.88
                set fL 0.88
                set fchanged 1
            end
            if test "$fL" -gt 0.72; and test "$fC" -lt 0.055
                set fC 0.055
                set fchanged 1
            end
            if test $fchanged -eq 1
                # Push toward compliance AND the gap TOGETHER, not clamp then
                # hope. Review-caught (round 3): a clamp-only pass can erode
                # a gap that was already satisfied — a live counter-example,
                # bar L 0.479426, clamps text to L 0.874739, gap 0.395313.
                # The clamp direction and the gap direction do not actually
                # fight here: this branch is only reached with a LIGHT-side
                # target — the dir-flip pre-check above already routes
                # bar > (0.88 - $floor) to dark from the start, so
                # bar <= (0.88 - $floor) always holds here. That threshold
                # is 0.48 at the text floor of 0.40 and 0.73 at the glyph
                # floor of 0.15 — it is FLOOR-DEPENDENT, not the constant
                # this comment used to name. Which means 0.88 - bar >=
                # $floor by construction — pushing L all the way to the
                # SAME 0.88 ceiling the no-white clamp already respects is
                # always enough gap, except for a razor-thin
                # quantisation-defeated sliver right at bar ~ (0.88 -
                # $floor) (a live example at the text floor: bar L 0.4798,
                # the achievable window is ~0.0002 wide and rounding can
                # miss it entirely — ten +0.01 nudges all reclamp to the
                # SAME candidate with zero progress). So: nudge L UP toward
                # 0.88 whenever the gap is short (never down for that
                # reason — only the ceiling pulls L down), nudge C up
                # whenever it is short, and re-test all three conditions
                # together each pass.
                set -l lcand (__tmux_lives_oklch_hex $fL $fC $fH)
                set -l ftries 0
                set -l lok3 0
                while test $ftries -lt 20
                    set -l fback (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $lcand))
                    set -l flok 1
                    test "$fback[1]" -gt 0.88; and set flok 0
                    set -l fcok 1
                    test "$fback[1]" -gt 0.72; and test "$fback[2]" -lt 0.055; and set fcok 0
                    set -l fgapok 1
                    test (math "abs($fback[1] - $lb[1])") -lt $floor; and set fgapok 0
                    if test $flok -eq 1; and test $fcok -eq 1; and test $fgapok -eq 1
                        set lok3 1
                        break
                    end
                    test $flok -eq 0; and set fL 0.88
                    test $fcok -eq 0; and set fC (math "$fC + 0.005")
                    if test $fgapok -eq 0; and test "$fL" -lt 0.88
                        set fL (math "$fL + 0.01")
                        test "$fL" -gt 0.88; and set fL 0.88
                    end
                    set lcand (__tmux_lives_oklch_hex $fL $fC $fH)
                    set ftries (math "$ftries + 1")
                end
                if test $lok3 -eq 1
                    set cand $lcand
                else
                    # The razor-thin sliver above: light cannot reach the
                    # gap even AT the ceiling, which per the margin argument
                    # only happens for bar close to (0.88 - $floor) —
                    # comfortably inside the range where dark (bar -
                    # $floor) is UNCLAMPED and reaches the full $floor gap
                    # with room to spare, and nowhere near the no-white
                    # thresholds (L <= 0.72). That threshold is 0.48 at the
                    # text floor of 0.40 and 0.73 at the glyph floor of
                    # 0.15 — FLOOR-DEPENDENT, same as above.
                    set -l dn2 (math "$lb[1] - $floor")
                    test "$dn2" -lt 0.05; and set dn2 0.05
                    set -l dcand (__tmux_lives_oklch_hex $dn2 $lt2[2] $lt2[3])
                    set -l dtries 0
                    while test $dtries -lt 10
                        set -l dback (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $dcand))
                        test (math "abs($dback[1] - $lb[1])") -ge $floor; and break
                        set dn2 (math "$dn2 - 0.01")
                        test "$dn2" -lt 0.05; and set dn2 0.05
                        set dcand (__tmux_lives_oklch_hex $dn2 $lt2[2] $lt2[3])
                        set dtries (math "$dtries + 1")
                    end
                    set -l dback2 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $dcand))
                    set -l dgapok 1
                    test (math "abs($dback2[1] - $lb[1])") -lt $floor; and set dgapok 0
                    set -l dlok 1
                    test "$dback2[1]" -gt 0.88; and set dlok 0
                    set -l dcok 1
                    test "$dback2[1]" -gt 0.72; and test "$dback2[2]" -lt 0.055; and set dcok 0
                    if test $dgapok -eq 1; and test $dlok -eq 1; and test $dcok -eq 1
                        set cand $dcand
                    else
                        # Neither side holds both bounds for this bar. Not
                        # expected to be reachable — light was already
                        # pushed to its own ceiling and dark is normally
                        # unclamped whenever light's margin is this thin —
                        # but if it ever fires, that is a genuine conflict
                        # outside what this design has accounted for, worth
                        # reporting with the bar/lcand/dcand numbers rather
                        # than trusting this branch blindly. Defensive only:
                        # swept 7065 seed x mode x arrangement x Lspan x
                        # peakC x peakPos combinations (720 at the reviewer's
                        # exact shape, peakC 0.12 / peakPos 0.3; 4320 across
                        # 12 Lspans and 10 seeds at the same peakC/peakPos;
                        # 2025 additionally varying peakC 0.04-0.26 and
                        # peakPos 0.1-0.9) and never observed it fire. Keep
                        # whichever side reaches the larger gap so an
                        # unforeseen case is at least minimised, not
                        # silently pinned to one bound.
                        set -l fbacklast (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $lcand))
                        set -l lgap (math "abs($fbacklast[1] - $lb[1])")
                        set -l dgap (math "abs($dback2[1] - $lb[1])")
                        if test "$dgap" -gt "$lgap"
                            set cand $dcand
                        else
                            set cand $lcand
                        end
                    end
                end
            end
            set out[$role] $cand
        end
    end
    printf '%s\n' $out
end

function __tmux_lives_theme_floors --description 'v6: the foreground legibility staircase, role:floor, STRICTLY DESCENDING. Four floors and not one shared value, because a single floor pushes text, active and windows all to bar +/- floor, collapsing three roles onto two lightness values -- this project already measured that forcing similarity reads as LESS cohesive, since the small roles carry the palette curve. Descending order is load-bearing: roles are floored most-demanding first and locked, so the scarce high-contrast colours are allocated to the roles that need them most and no later swap can undo an earlier guarantee. Values are calibrated against a 210-render sweep, not derived; see the spec.'
    printf '%s\n' 7:0.40 4:0.32 5:0.26 2:0.15
end

function __tmux_lives_theme_constrain --description 'v6: seven arranged role hexes -> the same seven made ACCEPTABLE. arrange decides which colour goes where and stays a pure permutation; this decides what a colour must become. Order is load-bearing and fixed: big-role lightness clamp, big-role chroma clamp, no-white, then the text-contrast floor LAST because legibility is correctness and every earlier step can move bar or text.'
    set -l out $argv[1..7]
    test (count $out) -eq 7; or return 1
    # Optional 8th arg: the arrangement pattern. Production (render) ALWAYS
    # passes it. Direct callers with a synthetic fixture have no arrangement
    # and fall back to the lightness rule below, which is the only thing
    # available without ramp information.
    set -l pat "$argv[8]"

    # Bound 3: no large surface may be pale. The arrangement table keeps big
    # roles on ramp indices 1-4, but that is not sufficient — the window is
    # positioned by the seed's own lightness, so a light seed with a narrow span
    # can put EVERY position above the bound (measured: index 1 reaches L 0.77).
    #
    # The consequence is deliberate: big surfaces stay dark whatever the seed's
    # lightness. The seed still positions the ramp and so still shapes the small
    # roles and the overall spread — it just no longer drags the large surfaces
    # pale, which the user rejected at every seed it appeared at.
    #
    # Hue and chroma are REQUESTED here, not guaranteed — same framing as the
    # text floor below. __tmux_lives_oklch_hex gamut-clamps chroma internally,
    # and the sRGB ceiling shrinks as lightness drops and is HUE-DEPENDENT, not
    # monotonic (measured: at L 0.83 the ceiling ranges from C 0.150 at H 180 to
    # C 0.267 at H 140). Hue survives clamping intact (drift under 0.5 degrees,
    # measured even under gamut pressure). Chroma does not always: pulling a
    # saturated, light big role down to L 0.70 can lose real chroma when the
    # NEW, lower ceiling at L 0.70 is the binding constraint — measured up to
    # ~16% relative / ~0.04 absolute at a constructed near-gamut edge, worst
    # around H≈140, squarely in this project's default green/yellow-green seed
    # family. When the recipe stays inside the catalog's own peakC envelope
    # (0.105-0.180) and the gamut has headroom at both lightnesses — the common
    # case — the loss is negligible (measured under 1% / 0.001 absolute across a
    # hue sweep; pinned below). This is accepted, not accidental: consistent
    # with how the rest of this engine already treats chroma as a request the
    # gamut is free to shrink, not a promise.
    #
    # The target is 0.695, NOT the 0.70 bound itself, and the extra 0.005 is
    # QUANTISATION HEADROOM for the chroma clamp that runs next — not an
    # arbitrary tightening. That clamp re-encodes these same three roles at a
    # new chroma, and an 8-bit sRGB round trip at a different chroma MOVES
    # lightness: measured, #00ffff/square/0.35/0.14/0.3/centre left role 6 at
    # L 0.699986 here and L 0.70124 after the chroma clamp — a breach of a
    # bound this stage had already satisfied. Re-checking bound 3 after the
    # chroma clamp is the obvious fix and is the WRONG one: measured on a
    # 3,024-render sweep it clears all 46 bound-3 breaches but introduces 6
    # bound-2 breaches (meanC 0.09503), because re-encoding at a lower
    # lightness can round-trip to HIGHER chroma below the gamut cusp. The two
    # clamps genuinely fight at the quantisation floor, so the fix is to leave
    # the second one room rather than to let them take turns.
    #
    # 0.005 is sized off the measured erosion, not picked round: the worst
    # observed chroma-clamp overshoot was 0.00124 (max big-three L 0.701240
    # against a 0.70 target), and after this change the worst is 0.001282
    # against the 0.695 target — about four times the margin needed. Across
    # the same 3,024 renders bound 2, bound 3, no-white and the contrast floor
    # are all clean.
    #
    # 732 of those renders change, and NOT all of them by 0.005: the direct
    # nudge to a clamped big role is that small, but four discrete branches
    # downstream can amplify it — the chroma clamp's scale factor is a
    # function of all three big roles, and no-white, the floor's swap and
    # stage two's synthesis are each a threshold test. Measured worst case:
    # 0.136 comparing the palette's sorted lightnesses, 0.360 on a single
    # role. Palettes moving on this branch is expected; the bounds are what
    # this stage owes, not stability of any particular hex.
    for r in 1 3 6
        set -l lo (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[$r]))
        if test "$lo[1]" -gt 0.695
            set -l newL 0.695
            set -l cand (__tmux_lives_oklch_hex $newL $lo[2] $lo[3])
            set -l tries 0
            # Hex encoding is lossy, so a target placed exactly ON the bound can
            # round to just over it. Nudge until the ACTUAL round-tripped value
            # clears, rather than trusting the request.
            #
            # Budget exhaustion falls through to the last candidate whether or
            # not it cleared — deliberate, and never observed across the 3,024
            # swept renders: ten 0.01 steps move L by 0.10, two orders of
            # magnitude more than the ~0.001 of rounding error this loop exists
            # to absorb. A failure here would mean the sRGB round trip had
            # stopped being monotonic in L, which is a far larger problem than a
            # missed clamp, and silently shipping a slightly-pale big role is a
            # better outcome than refusing to render a palette at all.
            while test $tries -lt 10
                set -l back (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $cand))
                test "$back[1]" -le 0.695; and break
                set newL (math "$newL - 0.01")
                set cand (__tmux_lives_oklch_hex $newL $lo[2] $lo[3])
                set tries (math $tries + 1)
            end
            set out[$r] $cand
        end
    end

    # Bound 2: the three large surfaces must not compete for attention. Scale
    # all three together so their relative structure survives — flattening them
    # to a common value is what "less cohesive" meant.
    #
    # Consequence, stated because it is load-bearing: when a recipe's chroma
    # peak lands on a big role it is scaled down with the rest, so the palette's
    # peak belongs on a SMALL role. That is where it sits in the palette the
    # user likes most — sep carries 0.110 while nothing else exceeds 0.078.
    set -l bc1 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[1]))
    set -l bc3 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[3]))
    set -l bc6 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[6]))
    set -l meanC (math "($bc1[2] + $bc3[2] + $bc6[2]) / 3")
    #
    # Budget exhaustion falls through to the last computed scale whether or not
    # it cleared, exactly as the lightness clamp above does — deliberate, and
    # never observed across 3,024 swept renders. Ten 0.003 steps walk the target
    # from 0.095 to 0.065, over thirty times the ~0.0005 of round-trip error the
    # loop exists to absorb; failing that would mean the sRGB round trip had
    # stopped being monotonic in chroma. Shipping a big three a hair over the
    # bound beats refusing to render a palette.
    if test "$meanC" -gt 0.095
        set -l target 0.095
        set -l tries 0
        while test $tries -lt 10
            set -l k (math "$target / $meanC")
            set out[1] (__tmux_lives_oklch_hex $bc1[1] (math "$bc1[2] * $k") $bc1[3])
            set out[3] (__tmux_lives_oklch_hex $bc3[1] (math "$bc3[2] * $k") $bc3[3])
            set out[6] (__tmux_lives_oklch_hex $bc6[1] (math "$bc6[2] * $k") $bc6[3])
            set -l a1 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[1]))
            set -l a3 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[3]))
            set -l a6 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[6]))
            test (math "($a1[2] + $a3[2] + $a6[2]) / 3") -le 0.095; and break
            set target (math "$target - 0.003")
            set tries (math $tries + 1)
        end
    end

    # C3. No white. A near-neutral near-white reads as belonging to no palette;
    # a genuinely tinted light colour does not. Runs BEFORE the floor, so the
    # floor has the final say on legibility and cannot be undone by this pass.
    for r in (seq 7)
        set -l o (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $out[$r]))
        set -l L $o[1]
        set -l C $o[2]
        set -l H $o[3]
        set -l changed 0
        if test "$L" -gt 0.88
            set L 0.88
            set changed 1
        end
        # 0.055 against a 0.88 ceiling is satisfiable at EVERY hue, but not by
        # much: swept over all 360 degrees, the sRGB chroma ceiling at L 0.88
        # bottoms out at 0.057749 (H 269), so the floor clears the gamut by
        # 0.00275. Moving either constant — the floor up or the ceiling down —
        # can put the pair out of reach at the blue-violet end, and the nudge
        # loop below would then spend its whole budget without ever satisfying
        # both. Re-measure before touching either number.
        if test "$L" -gt 0.72; and test "$C" -lt 0.055
            set C 0.055
            set changed 1
        end
        if test $changed -eq 1
            set -l cand (__tmux_lives_oklch_hex $L $C $H)
            set -l tries 0
            # Hex encoding is lossy, so a target placed exactly ON either bound
            # can round to just past it (measured: a requested C of 0.055
            # round-trips to 0.054965, failing the very check that set it).
            # Nudge until the ACTUAL round-tripped values clear, rather than
            # trusting the request — same idiom as the two clamps above.
            while test $tries -lt 10
                set -l back (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $cand))
                set -l lok 1
                test "$back[1]" -gt 0.88; and set lok 0
                set -l cok 1
                test "$back[1]" -gt 0.72; and test "$back[2]" -lt 0.055; and set cok 0
                test $lok -eq 1; and test $cok -eq 1; and break
                test $lok -eq 0; and set L (math "$L - 0.005")
                test $cok -eq 0; and set C (math "$C + 0.005")
                set cand (__tmux_lives_oklch_hex $L $C $H)
                set tries (math "$tries + 1")
            end
            set out[$r] $cand
        end
    end

    # The foreground floors. Most-demanding first; each role LOCKS once
    # satisfied so a later role's swap cannot take its colour back. That
    # lock is the whole reason this terminates with all four guarantees
    # simultaneously true — this repo's single most-repeated defect shape
    # is "an invariant one stage establishes is not one a later stage is
    # obliged to preserve", confirmed ten times.
    #
    # `$lockcsv` is built into a variable rather than inlined as
    # `(string join ',' $flocked)` at the call site: on the FIRST iteration
    # $flocked is empty, and `string join` over an empty list prints nothing
    # at all -- a zero-output command substitution, which fish collapses to
    # ZERO arguments rather than one empty one (the exact gotcha this file's
    # CLAUDE.md already names). Inlined, that silently shifts every
    # positional argument after it by one, so __tmux_lives_theme_floor_role's
    # `test (count $out) -eq 7` fails on every call and constrain emits
    # nothing for every recipe -- caught here by running the suite, not by
    # inspection. `set -l lockcsv ''` guarantees ONE argument (an empty
    # string, not zero) every time, matching Task 1's own `''`-for-none
    # convention.
    set -l flocked
    for frow in (__tmux_lives_theme_floors)
        set -l ff (string split ':' -- $frow)
        set -l lockcsv ''
        test (count $flocked) -gt 0; and set lockcsv (string join ',' $flocked)
        set out (__tmux_lives_theme_floor_role $ff[2] $ff[1] "$pat" $lockcsv $out)
        set -a flocked $ff[1]
    end
    printf '%s\n' $out
end

function __tmux_lives_theme_render --argument-names seedHex mode Lspan peakC peakPos arrangement --description 'v6 entry point: a seed plus a RECIPE (mode, lightness span, peak chroma, peak position, arrangement) -> seven role hexes in order bar sep tabs active windows cap text. Composes the three pure stages plus constrain: anchors gives 1-4 hues, ramp gives seven (L, C) pairs, arrange maps them onto roles as a pure permutation, then constrain makes them ACCEPTABLE in four fixed stages: clamp big-role lightness (bound 3), clamp big-role chroma (bound 2), reject near-neutral near-whites, and apply the text-contrast floor LAST. All four, because a washed-out or over-hot palette is the chroma clamp and no-white doing their jobs, and a docstring naming only two sends that debugger to the wrong stage. Ramp positions take anchors ROUND-ROBIN (four anchors -> 1,2,3,4,1,2,3) so adjacent lightnesses carry different hues — contiguous blocks would read as several separate ramps rather than one palette. mono has a single anchor and needs no special case. Deterministic: the same recipe always renders the same palette, which is what lets a scheme be stored as a recipe rather than as seven hexes. Non-hex seed / unknown mode / unknown arrangement -> nothing.'
    # Reject a malformed seed BEFORE it ever reaches __tmux_lives_hex_to_rgb01:
    # that function has no shape check of its own, so a non-hex string (e.g.
    # "notacolour") reaches `math "0xno/255"` and fish's math diagnostics print
    # straight to stderr — they bypass in-process redirection entirely (2>
    # on the call, a begin/end wrapper, and a command substitution all fail to
    # silence it), so the only fix is never calling it with bad input.
    string match -qr '^#?[0-9a-fA-F]{6}$' -- "$seedHex"; or return 1
    set -l rgb (__tmux_lives_hex_to_rgb01 "$seedHex")
    # Defensive, not reachable: every string the shape check above admits is a
    # valid 6-hex-digit colour, and __tmux_lives_hex_to_rgb01 always emits
    # exactly 3 lines for one. Kept as a fail-safe contract guard, not a live
    # path — see the same note on the two guards immediately below it.
    test (count $rgb) -eq 3; or return
    set -l s (__tmux_lives_rgb_to_oklch $rgb[1] $rgb[2] $rgb[3])
    # Defensive, not reachable: __tmux_lives_rgb_to_oklch always prints
    # exactly L, C, H (3 lines) for any numeric r,g,b, which $rgb always is
    # once the two guards above have passed. Kept as a fail-safe contract
    # guard, not a live path.
    test (count $s) -eq 3; or return
    set -l anchors (__tmux_lives_theme_anchors $s[3] "$mode")
    test (count $anchors) -ge 1; or return
    set -l pairs (__tmux_lives_theme_ramp $s[1] "$Lspan" "$peakC" "$peakPos" 7)
    # Defensive, not reachable: called here with a literal n=7, and
    # __tmux_lives_theme_ramp only ever refuses (n < 2) or emits exactly n
    # lines — never anything in between. Kept as a fail-safe contract guard,
    # not a live path.
    test (count $pairs) -eq 7; or return
    set -l na (count $anchors)
    set -l hexes
    for i in (seq 7)
        set -l lc (string split ' ' -- $pairs[$i])
        # round-robin: 1,2,..,na,1,2,..
        set -l ai (math "(($i - 1) % $na) + 1")
        set -a hexes (__tmux_lives_oklch_hex $lc[1] $lc[2] $anchors[$ai])
    end
    set -l pal (__tmux_lives_theme_arrange "$arrangement" $hexes)
    test (count $pal) -eq 7; or return
    __tmux_lives_theme_constrain $pal $arrangement
end

function __tmux_lives_render_cache_prune --argument-names dir ek --description 'picker-render-cost Task 2: delete stale-engine cache files under <dir> -- files of this cache'"'"'s OWN shape (<digits engine key>-<6 hex seed>.tsv) whose name does not start with "<ek>-". Anything else in the directory is never touched: it is shared (the landing app keeps projects.tsv there). Called after a fresh write so a bumped engine key sweeps its predecessors instead of the directory growing forever. Guarded on a NON-EMPTY <ek> before touching anything: the only glob used is the fixed "*.tsv" (the variable never appears inside a wildcard), and each candidate is filtered individually, so an empty <ek> can only make this return early -- never widen what gets deleted. This repo has shipped exactly the opposite bug before: an empty variable silently turning a narrow glob into a broad one.'
    if test -z "$dir"; or test -z "$ek"; or not test -d "$dir"
        return
    end
    for f in $dir/*.tsv
        test -e "$f"; or continue
        set -l b (path basename -- "$f")
        string match -qr '^[0-9]+-[0-9a-fA-F]{6}\.tsv$' -- $b; or continue
        string match -q -- "$ek-*" $b; and continue
        rm -f -- "$f"
    end
end

function __tmux_lives_theme_render_cached --argument-names seedHex mode Lspan peakC peakPos arrangement --description 'picker-render-cost Task 2: file-cached front for __tmux_lives_theme_render -- identical output, served from a per-(engine key, seed) cache file when present. Validates the seed SHAPE exactly like render() does, before anything reaches the decoder, for the same reason renders own comment gives: never pass a bad seed onward. One cache file per engine key + seed (<cache dir>/<engine key>-<seed without #>.tsv), one line per distinct recipe: "<mode> <Lspan> <peakC> <peakPos> <arrangement><TAB><7 hexes space-joined>". Reads the file ONCE per process -- skipped again for the same file, which is the pickers real usage: one seed, up to 42 recipe lookups -- into parallel-array globals keyed by the recipe text; a line with the wrong field count or a non-hex hex is dropped rather than served, and among duplicate keys the LAST one read wins, so a torn concurrent append can never surface a half-written entry. A miss renders via __tmux_lives_theme_render, appends ONE line with >> (a single short write -- two writers appending concurrently interleave their lines rather than one clobbering the other, unlike a read-whole-file-modify-write-back design would), prunes stale-engine files, and updates the in-process cache so a repeat lookup this same process never touches disk again. Never fails a render over the cache: an engine key that could not be determined ("nocache"), or a cache directory that cannot be created or written, falls back to calling __tmux_lives_theme_render directly, every time.'
    string match -qr '^#?[0-9a-fA-F]{6}$' -- "$seedHex"; or return 1
    set -l ek (__tmux_lives_engine_key)
    if test "$ek" = nocache
        __tmux_lives_theme_render "$seedHex" "$mode" "$Lspan" "$peakC" "$peakPos" "$arrangement"
        return
    end
    set -l dir (__tmux_lives_render_cache_path)
    set -l seedkey (string replace -r '^#' '' -- "$seedHex")
    set -l file "$dir/$ek-$seedkey.tsv"
    set -l key "$mode $Lspan $peakC $peakPos $arrangement"

    # Load once per process per file: re-read only when this process has not
    # seen this exact file yet (first call), or is now asked about a different
    # seed's file than the one it last loaded.
    if not set -q __tml_rc_loaded_file; or test "$__tml_rc_loaded_file" != "$file"
        set -g __tml_rc_keys
        set -g __tml_rc_vals
        if test -f "$file"
            for line in (cat "$file" 2>/dev/null)
                set -l f (string split \t -- $line)
                test (count $f) -eq 2; or continue
                set -l hexes (string split ' ' -- $f[2])
                test (count $hexes) -eq 7; or continue
                set -l bad 0
                for h in $hexes
                    string match -qr '^#[0-9a-fA-F]{6}$' -- "$h"; or set bad 1
                end
                test $bad -eq 0; or continue
                set -l i (contains -i -- "$f[1]" $__tml_rc_keys)
                if test -n "$i"
                    set __tml_rc_vals[$i] "$f[2]"
                else
                    set -ga __tml_rc_keys "$f[1]"
                    set -ga __tml_rc_vals "$f[2]"
                end
            end
        end
        set -g __tml_rc_loaded_file "$file"
    end

    set -l i (contains -i -- "$key" $__tml_rc_keys)
    if test -n "$i"
        printf '%s\n' (string split ' ' -- $__tml_rc_vals[$i])
        return
    end

    set -l hexes (__tmux_lives_theme_render "$seedHex" "$mode" "$Lspan" "$peakC" "$peakPos" "$arrangement")
    if test (count $hexes) -eq 7
        if mkdir -p "$dir" 2>/dev/null
            printf '%s\t%s\n' "$key" (string join ' ' $hexes) >> "$file" 2>/dev/null
            and __tmux_lives_render_cache_prune "$dir" "$ek"
            set -ga __tml_rc_keys "$key"
            set -ga __tml_rc_vals (string join ' ' $hexes)
        end
    end
    printf '%s\n' $hexes
end

function __tmux_lives_theme_mark --argument-names barhex seedhex --description 'v6: the ✦ presence glyph, which is the SEED rather than a palette role and so is not covered by render(). Returns the seed floored to the glyph threshold (0.15 OKLCH lightness) against bar, keeping hue and chroma. Measured: the shipped engine reaches dL 0.000 / WCAG 1.00 here — the mark is sometimes exactly the bar colour. A seed already clearing the floor is returned VERBATIM: the mark is the seeds home base and must stay the literal seed wherever it legibly can. Non-hex input (a colourNNN fallback, or "default" when the theme is off) is returned unchanged. Lives here, not inside render(), so renders seven-element contract is untouched.'
    # Reject a malformed hex BEFORE it ever reaches __tmux_lives_hex_to_rgb01,
    # same as __tmux_lives_theme_render above: that function has no shape
    # check of its own, so a short/long/non-hex string can still LOOK like it
    # produced 3 fields (a 5-char string like "12345" silently yields 3 wrong
    # RGB values — count alone is not a validity check) or, worse, reaches
    # `math "0x.."/255` on genuine garbage and fish's math diagnostics print
    # straight to stderr, bypassing in-process redirection entirely. The only
    # fix is never calling it with bad input. Both arguments are checked: a
    # bad bar is just as unsafe to feed onward as a bad seed.
    string match -qr '^#?[0-9a-fA-F]{6}$' -- "$barhex"; or begin
        echo "$seedhex"
        return
    end
    string match -qr '^#?[0-9a-fA-F]{6}$' -- "$seedhex"; or begin
        echo "$seedhex"
        return
    end
    set -l sb (__tmux_lives_hex_to_rgb01 "$barhex")
    set -l ss (__tmux_lives_hex_to_rgb01 "$seedhex")
    # Defensive, not reachable: every string the shape checks above admit is a
    # valid 6-hex-digit colour, and __tmux_lives_hex_to_rgb01 always emits
    # exactly 3 lines for one. Kept as a fail-safe contract guard, mirroring
    # __tmux_lives_theme_render's own comment at the same point.
    if test (count $sb) -ne 3; or test (count $ss) -ne 3
        echo "$seedhex"
        return
    end
    set -l lb (__tmux_lives_rgb_to_oklch $sb[1] $sb[2] $sb[3])
    set -l ls (__tmux_lives_rgb_to_oklch $ss[1] $ss[2] $ss[3])
    # Important 5 (final-fix-report): the mark's floor is the OTHER HALF of
    # the "text > active > windows > sep = mark" staircase the spec asserts —
    # __tmux_lives_theme_floors already owns sep's own floor (its "2:0.15"
    # row, role 2). Read it from there instead of hardcoding a second,
    # unlinked 0.15 literal: this was two independent numbers that happened
    # to agree, so changing sep's floor alone would have silently broken the
    # "sep = mark" half of the invariant with a green suite. The call is one
    # printf against a fixed 4-line table, not a hot path (theme_mark itself
    # runs once per render, never inside the picker's per-frame redraw loop).
    set -l floor (string match -rg '^2:([0-9.]+)$' -- (__tmux_lives_theme_floors))
    test -n "$floor"; or set floor 0.15
    if test (math "abs($ls[1] - $lb[1])") -ge $floor
        echo "$seedhex"
        return
    end
    set -l up (math "$lb[1] + $floor")
    set -l dn (math "$lb[1] - $floor")
    set -l newL $up
    set -l dir 1
    # Same ceiling as the floors: 0.88, never near-white.
    test "$up" -gt 0.88; and set newL $dn; and set dir -1
    set -l cand (__tmux_lives_oklch_hex $newL $ls[2] $ls[3])
    set -l tries 0
    while test $tries -lt 10
        set -l back (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $cand))
        test (math "abs($back[1] - $lb[1])") -ge $floor; and break
        set newL (math "$newL + $dir * 0.01")
        test "$newL" -gt 0.88; and set newL 0.88
        test "$newL" -lt 0.05; and set newL 0.05
        set cand (__tmux_lives_oklch_hex $newL $ls[2] $ls[3])
        set tries (math "$tries + 1")
    end
    # C3 re-check (Critical 2, final-fix-report/whole-branch review). Copied
    # in shape, not re-invented, from __tmux_lives_theme_floor_role's own C3
    # arm (see that function's "C3 re-check" comment for the full mechanism)
    # so the two stay recognisably the same fix: this nudge loop SYNTHESISES
    # a brand new lightness exactly like floor_role's stage two, and the same
    # 8-bit round trip can push it past the no-white ceiling (L>0.72 with
    # C<0.055) in EITHER direction — nothing here was re-checking that, so a
    # muted/near-neutral seed could ride the floor push straight into a
    # near-white mark. Measured: seed #9ca3af (L 0.7137, C 0.0192 — itself
    # fully no-white-compliant) against a bar 0.58 OKLCH-L away lands the
    # un-rechecked loop above at L 0.7397 / C 0.0203, a clear breach the
    # branch invented rather than inherited from the seed.
    set -l fo (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $cand))
    set -l fL $fo[1]
    set -l fC $fo[2]
    set -l fH $fo[3]
    set -l fchanged 0
    if test "$fL" -gt 0.88
        set fL 0.88
        set fchanged 1
    end
    if test "$fL" -gt 0.72; and test "$fC" -lt 0.055
        set fC 0.055
        set fchanged 1
    end
    if test $fchanged -eq 1
        set -l lcand (__tmux_lives_oklch_hex $fL $fC $fH)
        set -l ftries 0
        set -l lok3 0
        while test $ftries -lt 20
            set -l fback (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $lcand))
            set -l flok 1
            test "$fback[1]" -gt 0.88; and set flok 0
            set -l fcok 1
            test "$fback[1]" -gt 0.72; and test "$fback[2]" -lt 0.055; and set fcok 0
            set -l fgapok 1
            test (math "abs($fback[1] - $lb[1])") -lt $floor; and set fgapok 0
            if test $flok -eq 1; and test $fcok -eq 1; and test $fgapok -eq 1
                set lok3 1
                break
            end
            test $flok -eq 0; and set fL 0.88
            test $fcok -eq 0; and set fC (math "$fC + 0.005")
            if test $fgapok -eq 0; and test "$fL" -lt 0.88
                set fL (math "$fL + 0.01")
                test "$fL" -gt 0.88; and set fL 0.88
            end
            set lcand (__tmux_lives_oklch_hex $fL $fC $fH)
            set ftries (math "$ftries + 1")
        end
        if test $lok3 -eq 1
            set cand $lcand
        else
            set -l dn2 (math "$lb[1] - $floor")
            test "$dn2" -lt 0.05; and set dn2 0.05
            set -l dcand (__tmux_lives_oklch_hex $dn2 $ls[2] $ls[3])
            set -l dtries 0
            while test $dtries -lt 10
                set -l dback (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $dcand))
                test (math "abs($dback[1] - $lb[1])") -ge $floor; and break
                set dn2 (math "$dn2 - 0.01")
                test "$dn2" -lt 0.05; and set dn2 0.05
                set dcand (__tmux_lives_oklch_hex $dn2 $ls[2] $ls[3])
                set dtries (math "$dtries + 1")
            end
            set -l dback2 (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $dcand))
            set -l dgapok 1
            test (math "abs($dback2[1] - $lb[1])") -lt $floor; and set dgapok 0
            set -l dlok 1
            test "$dback2[1]" -gt 0.88; and set dlok 0
            set -l dcok 1
            test "$dback2[1]" -gt 0.72; and test "$dback2[2]" -lt 0.055; and set dcok 0
            if test $dgapok -eq 1; and test $dlok -eq 1; and test $dcok -eq 1
                set cand $dcand
            else
                set -l fbacklast (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $lcand))
                set -l lgap (math "abs($fbacklast[1] - $lb[1])")
                set -l dgap (math "abs($dback2[1] - $lb[1])")
                if test "$dgap" -gt "$lgap"
                    set cand $dcand
                else
                    set cand $lcand
                end
            end
        end
    end
    echo $cand
end

function __tmux_lives_theme_roll --argument-names seedHex pinMode --description 'v6: sample a recipe from the MEASURED acceptable ridge and return its five fields. Sampling the v6 core spec s documented envelope (peakC 0.01-0.26 uniform) satisfies bound 1 only 34.6% of the time; the region is a diagonal ridge that INVERTS — below peakC ~0.10 nothing passes at any position, and above ~0.20 the middle fails while the ends pass, because a mid-ramp peak sits where the gamut has headroom and overshoots the ceiling while an end peak is clipped back into range. peakC 0.13-0.18 x peakPos 0.3-0.85 measures ~95%, so this costs about one render. Rejects and resamples on a bound-1 miss, capped; on exhaustion returns the last candidate rather than nothing, because refusing to render is a worse outcome than one slightly-off palette. <pinMode> is optional (mono-only mode): when it names a real harmony mode, every attempt uses that mode instead of sampling one, and the fallback candidate carries it too since $r is seeded from the same $m each attempt — the accept/reject loop and the exhaustion path are otherwise untouched. An unrecognised value is ignored and the mode is sampled as before. Omitted, this samples $m exactly as before (same random draw, same call count) and is byte-identical to the unpinned roll.'
    set -l modes mono analogous complementary split triadic tetradic square
    set -l arrs (__tmux_lives_theme_arrangements)
    set -l r
    for attempt in (seq 8)
        set -l m $modes[(random 1 (count $modes))]
        test -n "$pinMode"; and contains -- "$pinMode" $modes; and set m "$pinMode"
        set -l a $arrs[(random 1 (count $arrs))]
        # Capture random into a var FIRST: fish performs NO command substitution
        # inside double-quoted math, so an inline roll would hand math the
        # LITERAL unexpanded text.
        set -l rs (random 30 70)
        set -l rc (random 130 180)
        set -l rp (random 30 85)
        set -l sp (math "$rs / 100")
        set -l pc (math "$rc / 1000")
        set -l po (math "$rp / 100")
        set r $m $sp $pc $po $a
        set -l p (__tmux_lives_theme_render $seedHex $m $sp $pc $po $a)
        test (count $p) -eq 7; or continue
        set -l peak 0
        for hx in $p
            set -l o (__tmux_lives_rgb_to_oklch (__tmux_lives_hex_to_rgb01 $hx))
            test "$o[2]" -gt "$peak"; and set peak $o[2]
        end
        if test "$peak" -ge 0.105; and test "$peak" -le 0.180
            printf '%s\n' $r
            return 0
        end
    end
    printf '%s\n' $r
    return 0
end

function __tmux_lives_contrast_fg --argument-names hex --description 'bg hex -> readable fg via WCAG relative luminance: #111111 (light-ish bg) or #f5f5f5 (dark bg), crossover 0.179. Non-hex input (e.g. a tmux colourNNN fallback from a caller) -> #f5f5f5, matching v1s unparseable fallback.'
    set -l m (string match -rg '^#([0-9a-f]{6})$' -- (string lower -- $hex))
    test (count $m) -eq 1; or begin; echo '#f5f5f5'; return; end
    set -l rgb (__tmux_lives_hex_to_rgb01 $hex)
    set -l Lrel (math "0.2126*"(__tmux_lives_lin_decode $rgb[1])" + 0.7152*"(__tmux_lives_lin_decode $rgb[2])" + 0.0722*"(__tmux_lives_lin_decode $rgb[3]))
    if test $Lrel -gt 0.179; echo "#111111"; else; echo "#f5f5f5"; end
end

function __tmux_lives_color_cmd --description 'tmux-lives setup color [<css-color>] [-i|--invert] [-a|--apply]: ShellFish tab color + derived status bar; --apply reapplies the stored color live'
    set -l invert 0
    set -l color
    set -l have_color 0
    set -l apply 0
    for a in $argv
        switch $a
            case -i --invert
                set invert 1
            case -a --apply
                set apply 1
            case '*'
                set color $a; set have_color 1
        end
    end
    if test $apply -eq 1
        if test $have_color -eq 1
            echo "tmux-lives setup color: --apply takes no color argument" >&2
            return 1
        end
        set -l c (__tmux_lives_key tmux_lives_bar_color '')
        if test -z "$c"
            echo "tmux-lives: no seed set — set one with: tmux-lives setup color \"#rrggbb\"" >&2
            return 1
        end
        set -l _theme (__tmux_lives_key tmux_lives_theme mono)
        if test "$_theme" != off
            __tmux_lives_theme_apply_live
        else
            set -l ss (__tmux_lives_derive_status $c (__tmux_lives_key tmux_lives_status_invert 0))
            if test -n "$ss"
                if set -q tmux_lives_tmux_socket
                    command tmux -L $tmux_lives_tmux_socket set -g status-style $ss 2>/dev/null
                else
                    tmux set -g status-style $ss 2>/dev/null
                end
            end
        end
        set -l cat "$__fish_config_dir/functions/tmux-categorize.fish"
        test -f $cat; and fish --no-config $cat recolor $c 2>/dev/null
        echo "tmux-lives: reapplied seed $c"
        return 0
    end
    if test (count $argv) -eq 0
        set -l c (__tmux_lives_key tmux_lives_bar_color '')
        set -l dir lighter; test (__tmux_lives_key tmux_lives_status_invert 0) = 1; and set dir darker
        test -n "$c"; and echo "seed: $c (status bar: $dir)"; or echo "seed: (none)"
        return 0
    end
    if test $have_color -eq 0
        echo "tmux-lives setup color: -i needs a color, e.g. tmux-lives setup color \"#1f6feb\" -i" >&2
        return 1
    end
    if test -n "$color"; and string match -qr '[^A-Za-z0-9#(),./% -]' -- $color
        echo "tmux-lives setup color: invalid color '$color' — use a CSS color (red, #1f6feb, rgb(...), color(p3 ...))" >&2
        return 1
    end
    # Normalize a bare 3/6-digit hex to #rrggbb so __tmux_lives_derive_status (which
    # requires the leading #) can parse it; named colours / rgb()/color() are left alone.
    if string match -qr '^[0-9A-Fa-f]{3}$' -- $color; or string match -qr '^[0-9A-Fa-f]{6}$' -- $color
        set color "#$color"
    end
    set -U tmux_lives_bar_color $color
    set -U tmux_lives_status_invert $invert
    __tmux_lives_write_fragment
    # Re-emit the ShellFish OSC to attached clients now, so their tab colour updates
    # without waiting for the next client-attached. The emit logic lives in the categorizer.
    set -l cat "$__fish_config_dir/functions/tmux-categorize.fish"
    test -f $cat; and fish --no-config $cat recolor $color 2>/dev/null
    if test -n "$color"
        set -l dir lighter; test $invert -eq 1; and set dir darker
        echo "tmux-lives: seed set to $color (drives the theme + ShellFish tabs; status bar $dir)"
    else
        echo "tmux-lives: seed cleared"
    end
end

# --- theme engine v3: user surface -------------------------------------------
function __tmux_lives_theme_relationships --description 'v5 relationship names (signed hue travels), one per line. SURVIVES the v5 engine deletion: __tmux_lives_migrate_v4'"'"'s reset branch still calls it to validate an old install'"'"'s stored theme name. The CLI/list/picker consumers this docstring used to name are gone.'
    printf '%s\n' mono wheat amber ember coral mint sage teal
end

# --- theme engine v6: catalog --------------------------------------------------
function __tmux_lives_theme_catalog_v6 --description 'v6 catalog: 42 schemes as name|mode|lspan|peakc|peakpos|arrangement|default (1 = in the curated 14). The COMPLETE 7-mode x 6-arrangement grid, one tuned recipe per cell, so nothing is arbitrary and curation later REMOVES rather than guesses. Names are descriptive (<mode> <arrangement>) on purpose: the set is provisional, generated rather than hand-picked, and meant to teach the space until real use replaces it. Generated from a 3,402-render sweep at three seeds keeping only recipes that satisfy all three bounds at ALL of them with a bound-1 margin >= 0.010, then filling cells by least-used (Lspan, peakC, peakPos) triple so the VALUE dimensions spread instead of collapsing onto one shape — collapse being precisely the v5 defect v6 exists to escape. mono deep is the one hand-placed row (the users repeatedly-favourite palette); its bound-1 margin is 0.0050 against >= 0.0113 everywhere else, so it is the least robust row in the catalog and is kept for being liked, not for being safe.'
    printf '%s\n' \
        'mono deep|mono|0.55|0.11|0.50|deep|1' \
        'mono bright|mono|0.50|0.17|0.55|bright|1' \
        'mono centre|mono|0.30|0.15|0.75|centre|0' \
        'mono split|mono|0.70|0.13|0.35|split|0' \
        'mono stack|mono|0.70|0.15|0.55|stack|0' \
        'mono accent|mono|0.30|0.17|0.75|accent|0' \
        'analogous deep|analogous|0.50|0.17|0.35|deep|0' \
        'analogous bright|analogous|0.70|0.13|0.55|bright|0' \
        'analogous centre|analogous|0.50|0.15|0.75|centre|1' \
        'analogous split|analogous|0.30|0.13|0.55|split|1' \
        'analogous stack|analogous|0.30|0.17|0.35|stack|0' \
        'analogous accent|analogous|0.70|0.15|0.75|accent|0' \
        'complementary deep|complementary|0.50|0.13|0.35|deep|0' \
        'complementary bright|complementary|0.30|0.17|0.55|bright|0' \
        'complementary centre|complementary|0.50|0.13|0.75|centre|0' \
        'complementary split|complementary|0.70|0.15|0.35|split|0' \
        'complementary stack|complementary|0.70|0.17|0.75|stack|1' \
        'complementary accent|complementary|0.30|0.15|0.35|accent|1' \
        'split deep|split|0.50|0.13|0.55|deep|1' \
        'split bright|split|0.70|0.17|0.55|bright|1' \
        'split centre|split|0.30|0.13|0.75|centre|0' \
        'split split|split|0.50|0.15|0.55|split|0' \
        'split stack|split|0.70|0.17|0.35|stack|0' \
        'split accent|split|0.30|0.15|0.55|accent|0' \
        'triadic deep|triadic|0.50|0.17|0.75|deep|0' \
        'triadic bright|triadic|0.70|0.13|0.75|bright|0' \
        'triadic centre|triadic|0.30|0.15|0.75|centre|1' \
        'triadic split|triadic|0.30|0.13|0.35|split|1' \
        'triadic stack|triadic|0.50|0.15|0.35|stack|0' \
        'triadic accent|triadic|0.70|0.17|0.55|accent|0' \
        'tetradic deep|tetradic|0.50|0.17|0.35|deep|0' \
        'tetradic bright|tetradic|0.30|0.13|0.55|bright|0' \
        'tetradic centre|tetradic|0.70|0.15|0.75|centre|0' \
        'tetradic split|tetradic|0.50|0.13|0.55|split|0' \
        'tetradic stack|tetradic|0.30|0.17|0.35|stack|1' \
        'tetradic accent|tetradic|0.50|0.15|0.75|accent|1' \
        'square deep|square|0.70|0.17|0.35|deep|1' \
        'square bright|square|0.70|0.13|0.75|bright|1' \
        'square centre|square|0.50|0.15|0.55|centre|0' \
        'square split|square|0.30|0.13|0.75|split|0' \
        'square stack|square|0.30|0.15|0.35|stack|0' \
        'square accent|square|0.50|0.17|0.55|accent|0'
end

function __tmux_lives_theme_catalog_v6_default --description 'v6: the curated 14 — catalog rows flagged default=1. Two arrangements per mode, chosen so all seven modes AND all six arrangements are reachable from a cold open.'
    # -e/--entire: a bare `-r '\|1$'` outputs only the matched substring ("|1"),
    # not the whole line, since the pattern isn't anchored at the start — the
    # same fish landmine the deleted v5 catalog_default function used to hit.
    __tmux_lives_theme_catalog_v6 | string match -re '\|1$'
end

function __tmux_lives_theme_catalog_v6_rest --description 'v6: the 28 non-curated rows, in catalog order. The picker appends these after the curated rows when expanded, with no header — colour ordering can interleave the two tiers, so a header would land between an arbitrary pair (removed by the legibility-floors-and-scheme-ordering plans Task 8).'
    # -v inverts; --entire is not needed with -v (it emits whole non-matching lines).
    __tmux_lives_theme_catalog_v6 | string match -rv '\|1$'
end

function __tmux_lives_theme_recipe --argument-names name --description 'v6: a catalog scheme NAME -> its five recipe fields (mode lspan peakc peakpos arrangement), one per line. The name is a label resolved by lookup and is never stored — the recipe is the identity. Unknown name -> nothing, status 1.'
    for e in (__tmux_lives_theme_catalog_v6)
        set -l f (string split '|' -- $e)
        if test "$f[1]" = "$name"
            printf '%s\n' $f[2] $f[3] $f[4] $f[5] $f[6]
            return 0
        end
    end
    return 1
end

function __tmux_lives_theme_mono_grid --description 'mono-only: the six mono catalog rows own (lspan, peakc, peakpos) triples crossed with all six arrangements -> 36 rows in the SAME name|mode|lspan|peakc|peakpos|arrangement|default shape __tmux_lives_theme_catalog_v6 uses, so anything that already walks the catalog needs no special-casing to walk this too. Triples are READ off __tmux_lives_theme_catalog_v6, never restated -- two unlinked copies of the same six numbers is a defect shape this project has already been bitten by twice, and it means a change to a mono catalog row moves this grid with it. A cell whose arrangement equals its triples own style (the diagonal) keeps the plain catalog name ("mono deep"); every other cell is named "mono <style>·<arrangement>" (U+00B7 MIDDLE DOT, the same separator __tcz_display_name already uses for "project · task"). Order is deterministic: triples in catalog order (the six mono rows, top to bottom), arrangements in __tmux_lives_theme_arrangements order. default is always 0 -- this grid sits outside the curated-14 mechanism entirely; it is a mode-scoped alternative to the catalog, not an addition to it.'
    set -l arrs (__tmux_lives_theme_arrangements)
    for e in (__tmux_lives_theme_catalog_v6)
        set -l f (string split '|' -- $e)
        test "$f[2]" = mono; or continue
        set -l style (string replace -r '^mono ' '' -- "$f[1]")
        set -l lspan $f[3]
        set -l peakc $f[4]
        set -l peakpos $f[5]
        for a in $arrs
            set -l name "mono $style"
            test "$a" = "$style"; or set name "mono $style·$a"
            printf '%s\n' "$name|mono|$lspan|$peakc|$peakpos|$a|0"
        end
    end
end

function __tmux_lives_theme_catalog_name --argument-names mode lspan peakc peakpos arrangement --description 'v6: the reverse of __tmux_lives_theme_recipe — five recipe fields -> the catalog NAME that resolves to them, or nothing (status 1) when no catalog row matches exactly. Because the catalog is the complete 7-mode x 6-arrangement grid, a <mode> <arrangement> pair is ALWAYS some valid catalog name — which is exactly why a caller cannot fall back to printing that pair unconditionally: for a stored recipe that does not match ANY row (a saved roll, functions/tmux-categorize.fish case z, is a real valid recipe built to deliberately match no catalog row) that pair names a real, different, wrong scheme. Callers must treat empty as a real outcome, not an error. Mirrors __tcz_thp_init'"'"'s own reverse lookup in the picker (functions/tmux-categorize.fish) — keep both in sync.'
    for e in (__tmux_lives_theme_catalog_v6)
        set -l f (string split '|' -- $e)
        if test "$f[2]" = "$mode"; and test "$f[3]" = "$lspan"; and test "$f[4]" = "$peakc"; and test "$f[5]" = "$peakpos"; and test "$f[6]" = "$arrangement"
            echo $f[1]
            return 0
        end
    end
    return 1
end

function __tmux_lives_theme_push --description 'internal: tmux set -g <option> <value> honoring the tmux_lives_tmux_socket test seam'
    if set -q tmux_lives_tmux_socket
        command tmux -L $tmux_lives_tmux_socket set -g $argv 2>/dev/null
    else
        tmux set -g $argv 2>/dev/null
    end
end

function __tmux_lives_theme_apply_live --description 'internal: push the effective v6 theme (or legacy when off/seedless) to the live server. With exactly 5 args (mode lspan peakc peakpos arrangement) pushes THOSE values instead of the universals — the picker preview path; writes no state.'
    set -l theme; set -l tlspan; set -l tpeakc; set -l tpeakpos; set -l tarr
    if test (count $argv) -eq 5
        set theme $argv[1]; set tlspan $argv[2]; set tpeakc $argv[3]; set tpeakpos $argv[4]; set tarr $argv[5]
    else
        set theme (__tmux_lives_key tmux_lives_theme mono)
        set tlspan (__tmux_lives_key tmux_lives_theme_lspan 0.55)
        set tpeakc (__tmux_lives_key tmux_lives_theme_peakc 0.11)
        set tpeakpos (__tmux_lives_key tmux_lives_theme_peakpos 0.50)
        set tarr (__tmux_lives_key tmux_lives_theme_arrangement deep)
    end
    set -l seed (__tmux_lives_seed_hex (__tmux_lives_key tmux_lives_bar_color ''))
    set -l tpal
    if test "$theme" != off; and test -n "$seed"
        set tpal (__tmux_lives_theme_render_cached $seed "$theme" "$tlspan" "$tpeakc" "$tpeakpos" "$tarr")
    end
    if test (count $tpal) -eq 7
        __tmux_lives_theme_push status-style "bg=$tpal[1],fg=$tpal[5]"
        __tmux_lives_theme_push @tmux_lives_sep_fg $tpal[2]
        __tmux_lives_theme_push @tmux_lives_tabs_color $tpal[3]
        __tmux_lives_theme_push @tmux_lives_active_fg $tpal[4]
        __tmux_lives_theme_push @tmux_lives_cap_bg $tpal[6]
        __tmux_lives_theme_push @tmux_lives_cap_fg (__tmux_lives_contrast_fg $tpal[6])
        # Critical 1 (final-fix-report, whole-branch review): this used to push the
        # bare seed, undoing __tmux_lives_theme_mark's floor one line after
        # write_fragment's source-file had just set the CORRECT (floored) value —
        # apply_live runs immediately after write_fragment at both save sites, so
        # the floor was inert on every live-apply path (setup theme <name>, the
        # picker's Enter save, every `a` preview) and only survived a cold server
        # start. Route through the same helper the fragment renderer uses, against
        # the SAME bar this palette just resolved ($tpal[1]) rather than the raw
        # seed.
        __tmux_lives_theme_push @tmux_lives_mark_fg (__tmux_lives_theme_mark $tpal[1] $seed)
        __tmux_lives_theme_push @tmux_lives_text_fg $tpal[7]
        return 0
    end
    # legacy (theme off, or no usable seed): derived bar + neutral cap + no-op role seeds
    set -l ss (__tmux_lives_derive_status (__tmux_lives_key tmux_lives_bar_color '') (__tmux_lives_key tmux_lives_status_invert 0))
    test -n "$ss"; and __tmux_lives_theme_push status-style $ss
    __tmux_lives_theme_push @tmux_lives_cap_bg colour238
    __tmux_lives_theme_push @tmux_lives_cap_fg (__tmux_lives_contrast_fg colour238)
    __tmux_lives_theme_push @tmux_lives_sep_fg default
    __tmux_lives_theme_push @tmux_lives_tabs_color ''
    __tmux_lives_theme_push @tmux_lives_active_fg default
    __tmux_lives_theme_push @tmux_lives_mark_fg default
    __tmux_lives_theme_push @tmux_lives_text_fg default
end

function __tmux_lives_theme_list --description 'tmux-lives setup theme list: every v6 catalog scheme + a 7-role strip at the current seed'
    set -l seed (__tmux_lives_seed_hex (__tmux_lives_key tmux_lives_bar_color ''))
    test -n "$seed"; or set seed '#3a3a3a'   # no seed configured yet -> neutral so strips still render
    for entry in (__tmux_lives_theme_catalog_v6)
        set -l f (string split '|' $entry)
        set -l pal (__tmux_lives_theme_render_cached $seed $f[2] $f[3] $f[4] $f[5] $f[6])
        test (count $pal) -eq 7; or continue
        set -l strip
        for hex in $pal
            set -l m (string match -rg '^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$' -- $hex)
            test (count $m) -eq 3; or continue
            set -a strip (printf '\e[48;2;%d;%d;%dm  \e[0m' (math "0x$m[1]") (math "0x$m[2]") (math "0x$m[3]"))
        end
        printf '%s %-20s %s\n' (string join '' $strip) $f[1] $pal[6]
    end
end

function __tmux_lives_theme_cmd --description 'tmux-lives setup theme [<scheme>|list|off]: the v6 bar theme, chosen by catalog scheme name (see: tmux-lives setup theme list)'
    if test (count $argv) -eq 0
        # inside tmux with display-popup: open the picker (the discovery surface);
        # otherwise print the current state.
        if set -q TMUX; and tmux list-commands 2>/dev/null | grep -q display-popup
            set -l cat "$__fish_config_dir/functions/tmux-categorize.fish"
            if test -f $cat
                set -l client (tmux display-message -p '#{client_name}' 2>/dev/null)
                tmux display-popup -B -E -w 52 -h 85% -- fish --no-config $cat theme-picker "$client"
                return 0
            end
        end
        set -l cur (__tmux_lives_key tmux_lives_theme mono)
        test "$cur" = off; and echo "theme: off (legacy bar colors)"; or begin
            set -l lspan (__tmux_lives_key tmux_lives_theme_lspan 0.55)
            set -l peakc (__tmux_lives_key tmux_lives_theme_peakc 0.11)
            set -l peakpos (__tmux_lives_key tmux_lives_theme_peakpos 0.50)
            set -l arr (__tmux_lives_key tmux_lives_theme_arrangement deep)
            # Whole-branch review I3: because the catalog is the complete 7x6
            # grid, "<mode> <arrangement>" is ALWAYS some real catalog name —
            # printing it unconditionally (the old behaviour) named a real,
            # DIFFERENT scheme for a stored recipe the user does not actually
            # have (e.g. a saved roll, which by construction matches no
            # catalog row). Resolve it for real instead of assuming the pair
            # always names itself.
            set -l name (__tmux_lives_theme_catalog_name $cur $lspan $peakc $peakpos $arr)
            if test -n "$name"
                echo "theme: $name"
            else
                echo "theme: $cur $arr (custom recipe)"
            end
            echo "  span: $lspan   peak chroma: $peakc   peak at: $peakpos"
        end
        return 0
    end
    set -l scheme; set -l have_scheme 0
    set -l i 1
    while test $i -le (count $argv)
        switch $argv[$i]
            case list
                __tmux_lives_theme_list
                return
            case off
                set -U tmux_lives_theme off
                __tmux_lives_write_fragment
                __tmux_lives_theme_apply_live
                echo "tmux-lives: theme off — legacy bar colors (re-enable with 'tmux-lives setup theme mono deep')"
                return 0
            case --place --mode --phase
                echo "tmux-lives setup theme: $argv[$i] was removed in v6 — a scheme is now a recipe (mode, lightness span, peak chroma, peak position, arrangement) chosen by name; see 'tmux-lives setup theme list'" >&2
                return 1
            case --vividness --shape --ease --contrast
                echo "tmux-lives setup theme: $argv[$i] was removed in v5.1 — it never affected the output" >&2
                return 1
            case --rotate
                echo "tmux-lives setup theme: --rotate was removed in v4 — a scheme now bundles its own hue arrangement; pick a different scheme by name (see 'tmux-lives setup theme list')" >&2
                return 1
            case '*'
                # Every catalog name is two words (e.g. "mono deep") and arrives here
                # unquoted from a real shell invocation — accumulate rather than
                # overwrite, or every scheme in the product is unreachable without
                # the caller quoting it (which nothing tells them to do).
                if test $have_scheme -eq 1
                    set scheme "$scheme $argv[$i]"
                else
                    set scheme $argv[$i]; set have_scheme 1
                end
        end
        set i (math $i + 1)
    end
    # Validate everything before mutating any state (same contract as setup cap).
    set -l rec
    if test $have_scheme -eq 1
        set rec (__tmux_lives_theme_recipe "$scheme")
        if test (count $rec) -ne 5
            echo "tmux-lives setup theme: unknown scheme '$scheme' — see 'tmux-lives setup theme list' (or: off)" >&2
            return 1
        end
        set -l seed (__tmux_lives_seed_hex (__tmux_lives_key tmux_lives_bar_color ''))
        if test -z "$seed"
            echo "tmux-lives setup theme: no seed color — set one first: tmux-lives setup color '#rrggbb' (hex or rgb(); named colors have no derivable hue)" >&2
            return 1
        end
    end
    if test $have_scheme -eq 1
        set -U tmux_lives_theme $rec[1]
        set -U tmux_lives_theme_lspan $rec[2]
        set -U tmux_lives_theme_peakc $rec[3]
        set -U tmux_lives_theme_peakpos $rec[4]
        set -U tmux_lives_theme_arrangement $rec[5]
    end
    # Persist into the fragment AND apply live (no reattach): write_fragment re-renders +
    # reloads; apply_live covers a server the reload can't reach (and the test seam).
    __tmux_lives_write_fragment
    __tmux_lives_theme_apply_live
    test $have_scheme -eq 1; and echo "tmux-lives: theme set to $scheme"
end

function __tmux_lives_baseline_path --description 'path to the user-owned non-ShellFish baseline file (seam: tmux_lives_baseline_conf)'
    # Default mirrors __tcz_on_attach's baseline path in functions/tmux-categorize.fish — keep in sync.
    set -q tmux_lives_baseline_conf; and echo $tmux_lives_baseline_conf; or echo "$HOME/.tmux-lives.conf"
end

function __tmux_lives_state_path --description 'path to the machine-owned status-toggle state file (seam: tmux_lives_state_file)'
    # Default mirrors __tcz_write_state's inline path in functions/tmux-categorize.fish — keep in sync.
    set -q tmux_lives_state_file; and echo $tmux_lives_state_file; or echo "$HOME/.config/tmux/tmux-lives-state.conf"
end

function __tmux_lives_funcs_path --description 'path to the record of shipped function names, used to spot removals across an update (seam: tmux_lives_funcs_file)'
    set -q tmux_lives_funcs_file; and echo $tmux_lives_funcs_file; or echo "$HOME/.config/tmux/tmux-lives-funcs"
end

function __tmux_lives_render_cache_path --description 'picker-render-cost Task 2: path to the render-cache DIRECTORY for the theme engine (seam: tmux_lives_render_cache_dir). Default $XDG_CACHE_HOME/tmux-lives when XDG_CACHE_HOME is set, else $HOME/.cache/tmux-lives -- same seam idiom as __tmux_lives_state_path / __tmux_lives_funcs_path above. Every test that can reach the cache MUST set the seam: this default resolves through $HOME exactly like the two seams above, and this repo has already truncated a real user file once by forgetting that.'
    if set -q tmux_lives_render_cache_dir
        echo $tmux_lives_render_cache_dir
    else if set -q XDG_CACHE_HOME
        echo "$XDG_CACHE_HOME/tmux-lives"
    else
        echo "$HOME/.cache/tmux-lives"
    end
end

function __tmux_lives_engine_key --description 'picker-render-cost Task 2: a short token that changes whenever the theme engine (this sourced file) changes, so a persisted render cache can detect it went stale without a constant that a future change must remember to bump by hand. cksum of the sourced install files own bytes ($__tmux_lives_install_src, captured at load time -- see the top of this file), reduced to cksums first field, memoized per process in __tml_engine_key_memo so it costs at most one subprocess however many recipes get looked up. When status filename was unavailable at load time, or the captured path is no longer readable, returns the literal token "nocache" instead of a wrong key -- __tmux_lives_theme_render_cached reads that token as "never persist, always render".'
    set -q __tml_engine_key_memo; and echo $__tml_engine_key_memo; and return
    set -l src "$__tmux_lives_install_src"
    if test -z "$src"; or not test -r "$src"
        set -g __tml_engine_key_memo nocache
        echo nocache
        return
    end
    set -l ck (string split ' ' -- (cksum < "$src"))
    set -g __tml_engine_key_memo "$ck[1]"
    echo "$ck[1]"
end

function __tmux_lives_shipped_functions --argument-names dir --description 'names of the functions this plugin defines, read from its installed files. Defaults to $__fish_config_dir; takes a directory so tests can point it at the repo.'
    test -n "$dir"; or set dir $__fish_config_dir
    set -l names
    for f in $dir/conf.d/tmux.fish $dir/conf.d/tmux-lives-install.fish $dir/functions/tmux-categorize.fish
        test -f $f; or continue
        # `function NAME --flags…` — the name is the first word after `function`
        for line in (string match -r '^function\s+\S+' < $f)
            set -a names (string split -f2 ' ' -- (string replace -r '\s+' ' ' -- $line))
        end
    end
    test -n "$names[1]"; or return
    printf '%s\n' $names | sort -u
end

function __tmux_lives_removed_functions --argument-names old new --description 'pure: names present in the OLD newline-separated set and absent from the NEW one. Sourcing an update cannot UNSET a function, so these linger in every already-running shell — including the one that ran the update.'
    test -n "$old"; or return
    set -l newset (string split \n -- $new | string trim)
    for n in (string split \n -- $old | string trim)
        test -n "$n"; or continue
        contains -- $n $newset; or echo $n
    end
end

function __tmux_lives_stale_shells --description 'pure: session names of tmux pane shells other than our own. Args: <own pane pid> then `list-panes` lines of "<pane_pid> <session> <cmd>". fisher sources an update into the shell that ran it, so only the OTHERS are stale.'
    set -l own $argv[1]
    for line in $argv[2..]
        set -l f (string split ' ' -- $line)
        test (count $f) -ge 2; or continue
        test "$f[1]" = "$own"; and continue
        echo $f[2]
    end
end

function __tmux_lives_shell_is_idle --description 'True when this shell owns its terminal — no foreground child is running. Compares the ttys foreground process group against the shells own pgid: Linux reads /proc/<pid>/stat, macOS falls back to ps, mirroring the __tcz_pid_comm/__tcz_pid_cmdline split. With no controlling tty (tpgid -1) it returns FALSE ON PURPOSE: the only consumer is a notice printed to a live terminal, so "unsure" must mean "do not print". Known edge, accepted: a long-running fish FUNCTION or loop that forks no child holds fish own dispatch loop for that statements ENTIRE runtime, not a small window — fish will not invoke ANY handler, this one included, until it returns to a between-jobs checkpoint. That deferral, not this predicate, is what actually keeps a notice from landing mid-foreground-command; by the time any handler (and so this check) runs at all, fish itself already guarantees nothing else is in the foreground. What this predicate still covers is narrower: the no-tty case above, and whatever tty state exists at the moment dispatch does happen (verified against a real pty; see the task-1 report for the transcript).'
    set -l pid $fish_pid
    set -l tp ''
    set -l pg ''
    if test -r /proc/$pid/stat
        # comm (field 2) is parenthesised and may itself contain spaces, so strip
        # through the LAST ") " before splitting. What remains is
        # [1]=state [2]=ppid [3]=pgrp [4]=session [5]=tty_nr [6]=tpgid
        set -l rest (string replace -r '^.*\) ' '' < /proc/$pid/stat)
        set -l f (string split ' ' -- $rest)
        set pg "$f[3]"
        set tp "$f[6]"
    else
        set -l out (ps -o tpgid=,pgid= -p $pid 2>/dev/null | string trim | string split -n ' ')
        set tp "$out[1]"
        set pg "$out[2]"
    end
    # Guard the numeric compares: a non-numeric field would make `test -gt` error
    # to stderr, and this runs inside an event handler where that lands on the tty.
    string match -qr '^-?[0-9]+$' -- "$tp"; or return 1
    string match -qr '^-?[0-9]+$' -- "$pg"; or return 1
    test "$tp" -gt 0; or return 1
    test "$tp" = "$pg"
end

function __tmux_lives_shell_reload --on-variable tmux_lives_reload_token --description 'Re-source this plugins conf.d files in place when an update announces itself, in shells that are ALREADY RUNNING -- including ones whose foreground is Claude. A shell receiving a FOREIGN notification defers handler dispatch until control returns to its own main loop, so such a shell fires once whatever is in its foreground exits, not while it is running. NB narrower than it first reads: a set -U in the SAME shell fires its own handler INLINE, mid-statement (verified), which is why the updating shell re-sources redundantly and prints from inside the fisher job. See __tmux_lives_shell_is_idle for the corrected framing. Only the two conf.d files are re-sourced; the categorizer under functions/ is deliberately excluded because it is only ever invoked as a script, never autoloaded (see the design doc). NB that exclusion is asserted by a test that greps this function, so do NOT name that file literally here. This handler re-sources the very file that defines it, which re-registers this --on-variable binding mid-dispatch -- that, not a double-fire (no set -U was ever observed firing a shell twice; that was a measurement artefact and is retracted), is why the dedup marker below exists. Prints ONLY when the shell is idle: the handler shares its stdout with whatever is drawing on the tty.'
    status is-interactive; or return
    test "$tmux_lives_autoreload" = 0; and return
    # Re-sourcing tmux-lives-install.fish below redefines THIS function while it
    # is still running, re-registering the --on-variable binding mid-dispatch.
    # That is the real reason this must be idempotent -- see the docstring.
    test "$__tmux_lives_reloaded_at" = "$tmux_lives_reload_token"; and return
    set -g __tmux_lives_reloaded_at $tmux_lives_reload_token
    for f in $__fish_config_dir/conf.d/tmux.fish $__fish_config_dir/conf.d/tmux-lives-install.fish
        test -r $f; and source $f
    end
    __tmux_lives_shell_is_idle; or return
    echo '↻ tmux-lives reloaded'
    commandline -f repaint
end

function __tmux_lives_update_note --argument-names refreshed removed sessions autoreloaded --description 'pure: the post-update advice. `removed`/`sessions` are space-separated. exec fish is recommended HERE only when a function was removed (sourcing cannot unset one); other shells are named because exec fish does not reach them, unless `autoreloaded` (4th, optional) says they already re-sourced themselves.'
    if test "$refreshed" -eq 1
        echo '✓ tmux-lives updated — tmux config refreshed + reloaded.'
    else
        echo '✓ tmux-lives updated.'
    end
    set -l rm (string split ' ' -- $removed | string match -v '')
    set -l ss (string split ' ' -- $sessions | string match -v '')
    if test -n "$rm[1]"
        echo "  ⚠ removed: $rm — run `exec fish` here too (sourcing cannot unset a function)."
    end
    if test -n "$ss[1]"
        set -l uniq (printf '%s\n' $ss | sort -u | string join ', ')
        # Only claim this shell is current when nothing was removed — otherwise the two
        # lines contradict each other.
        if test "$autoreloaded" = 1; and test -z "$rm[1]"
            # NOT "already refreshed" -- fish defers ALL event-handler dispatch (this
            # includes the re-source) until control returns to its main loop, so a shell
            # busy running something in the foreground (e.g. Claude) hasn't re-sourced
            # yet at the moment this note prints; it will the instant that job exits.
            echo "  Other shells refreshed automatically (busy ones catch up once idle): $uniq"
        else if test "$autoreloaded" = 1
            # They re-sourced (or will, once idle), but sourcing cannot unset a function there either.
            echo "  Other shells refreshed automatically (busy ones catch up once idle): $uniq — but run `exec fish` in each, since the removal above cannot be sourced away."
        else if test -n "$rm[1]"
            echo "  Other shells also run the old version: $uniq — run `exec fish` in each."
        else
            echo "  This shell is current. Other shells still run the old version: $uniq — run `exec fish` in each."
        end
    end
end

function __tmux_lives_stale_sessions --description 'session names of tmux pane shells other than this one — the shells an update did NOT reach. Empty outside tmux or when tmux is unreachable.'
    # Build the invocation with an if/else, matching every other seam site in this
    # file (:698, :916, :1252). The variable form this used to carry was broken TWO
    # different ways, and both are worth recording because each looks fine:
    #   set -l tm "command tmux -L $sock"  -> fish does NOT word-split, so the whole
    #       string became the command name: `Unknown command: 'command tmux -L …'`
    #   set -l tm command tmux -L $sock    -> a correct list, but fish refuses a
    #       KEYWORD arriving via expansion: `The expanded command is a keyword.`
    # There is no variable form that works, which is why the rest of the file
    # spells the command out in both branches.
    set -l lines
    if set -q tmux_lives_tmux_socket
        set lines (command tmux -L $tmux_lives_tmux_socket list-panes -a -F '#{pane_pid} #{session_name} #{pane_current_command}' 2>/dev/null)
    else
        set lines (tmux list-panes -a -F '#{pane_pid} #{session_name} #{pane_current_command}' 2>/dev/null)
    end
    test -n "$lines[1]"; or return
    # Ask tmux which pane we are in rather than assuming fish is the pane's own shell —
    # it is not when this runs from a nested or non-login shell, and then our own session
    # would be reported as stale. Fall back to $fish_pid outside tmux.
    set -l own
    if set -q tmux_lives_tmux_socket
        set own (command tmux -L $tmux_lives_tmux_socket display-message -p '#{pane_pid}' 2>/dev/null)
    else
        set own (tmux display-message -p '#{pane_pid}' 2>/dev/null)
    end
    test -n "$own"; or set own $fish_pid
    __tmux_lives_stale_shells $own $lines
end

function __tmux_lives_baseline_template --description 'print the default ~/.tmux-lives.conf (status-bar polish + non-ShellFish baseline)'
    printf '%s\n' \
        '# ~/.tmux-lives.conf — your general tmux-lives config.' \
        '# Sourced when tmux-lives loads (every client) and re-applied when a NON-ShellFish' \
        "# client attaches. Edit freely; 'tmux-lives setup conf reset' restores these defaults." \
        '' \
        '# --- status bar ---' \
        '# Layout (session name, window list, clock caps) is owned by the managed fragment via' \
        "# status-format[0]; tune it live with 'tmux set -g @tmux_lives_*'. This file only carries" \
        '# the clock content + its length, which the fragment renders inside the right cap.' \
        'set -g status-right-length 60' \
        '# status-right content goes through this var so tmux-lives keeps the categorize tick' \
        '# + continuum autosave attached (it sets the actual status-right). 12h, month-first:' \
        'set -g @tmux_lives_status_right "%b %-d · %-I:%M %p "' \
        '' \
        '# --- non-ShellFish baseline (re-applied when a non-ShellFish client attaches) ---' \
        "# Settings ShellFish's integration forces that you want undone for other clients." \
        '# Example:' \
        '# set -g mouse off'
end

function __tmux_lives_seed_baseline --argument-names f --description 'create the baseline file from the template iff absent (never overwrites)'
    test -e $f; and return 0
    __tmux_lives_baseline_template > $f
end

function __tmux_lives_conf_source --argument-names f --description 'source the user conf into tmux (honors the tmux_lives_tmux_socket test seam)'
    if set -q tmux_lives_tmux_socket
        command tmux -L $tmux_lives_tmux_socket source-file $f 2>/dev/null
    else
        tmux source-file $f 2>/dev/null
    end
end

function __tmux_lives_conf_cmd --description 'tmux-lives setup conf [edit|add <tmux-command>|reset]: manage ~/.tmux-lives.conf'
    set -l f (__tmux_lives_baseline_path)
    switch "$argv[1]"
        case ''
            echo "baseline file: $f"
            if test -e $f
                cat $f
            else
                echo "(does not exist yet — run 'tmux-lives setup conf edit' to create it)"
            end
        case edit
            __tmux_lives_seed_baseline $f
            set -l ed $EDITOR
            test -n "$ed"; or set ed vi
            $ed $f
        case add
            if test (count $argv) -lt 2
                echo "usage: tmux-lives setup conf add <tmux-command>" >&2
                return 1
            end
            __tmux_lives_seed_baseline $f
            printf '%s\n' (string join ' ' $argv[2..]) >> $f
            __tmux_lives_conf_source $f
            echo "tmux-lives: added to $f"
        case reset
            set -l backed 0
            test -e $f; and cp $f "$f.bak"; and set backed 1
            __tmux_lives_baseline_template > $f
            __tmux_lives_conf_source $f
            if test $backed -eq 1
                echo "tmux-lives: restored defaults to $f (previous version saved to $f.bak)"
            else
                echo "tmux-lives: wrote default $f"
            end
        case '*'
            echo "tmux-lives setup conf: unknown option '$argv[1]'" >&2
            echo "usage: tmux-lives setup conf [edit|add <tmux-command>|reset]" >&2
            return 1
    end
end

function __tmux_lives_setup_help_lines --description 'tmux-lives setup help content (unframed; tightened to fit an 80-col frame)'
    printf '%s\n' \
        'install & configuration' \
        '' \
        'install, i                  wire ~/.tmux.conf + plugins (systemd on Linux)' \
        'verify, v                   check install health + switcher keys' \
        'teardown                    remove the wiring (plugin & TPM kept)' \
        'keys                        show the current switcher keys' \
        "  -p, --prefix-key <key>    prefix-table bind (default: S; '' off)" \
        "  -s, --switcher-key <key>  no-prefix bind (default: M-s = Opt+s; '' off)" \
        "      --modal-key <key>     in-tmux command modal (default: M-m; '' off)" \
        "      --scratch-key <key>   scratch-split toggle (default: M-t; '' off)" \
        "      --resize-key <key>    scratch resize mode (default: M-r; '' off)" \
        "      --status-pos-key <key> status bar top/bottom (default: C-M-a; '' off)" \
        "      --status-vis-key <key> status bar hide/show  (default: C-M-s; '' off)" \
        "      --theme-key <key>     theme picker (default: M-k; '' off)" \
        'auto on|off|toggle|status   auto-attach to tmux on SSH login' \
        'color [<css>] [-i] [-a]     ShellFish tab/status; -i darker, -a reapply' \
        'theme [<scheme>|list|off]   seed-based bar theme; no-arg=picker' \
        'conf [edit|add|reset]       manage ~/.tmux-lives.conf (reset=defaults)' \
        'landing on|off|status       land every new tab on the chooser' \
        'launch [<command>|off]      app the backtick key opens on the chooser' \
        'continue [<command>|off]    command that continues Claude in a folder' \
        'resume [<command>|off]      command r types on a project in the chooser'
end

function __tmux_lives_setup_help --description 'tmux-lives setup command list'
    __tmux_lives_setup_help_lines | __tmux_lives_box 'tmux-lives setup'
end

function __tmux_lives_setup_dispatch
    switch "$argv[1]"
        case '' help -h --help
            __tmux_lives_setup_help
        case install i
            __tmux_lives_setup
        case verify v
            echo "tmux-lives verify:"
            __tmux_lives_status_lines | sed 's/^/  /'
        case teardown
            __tmux_lives_teardown
        case keys
            __tmux_lives_keys_cmd $argv[2..]
        case color
            __tmux_lives_color_cmd $argv[2..]
        case theme
            __tmux_lives_theme_cmd $argv[2..]
        case conf
            __tmux_lives_conf_cmd $argv[2..]
        case auto
            __tmux_lives_auto $argv[2..]
        case landing
            __tmux_lives_landing_cmd $argv[2..]
        case launch
            __tmux_lives_launch_cmd $argv[2..]
        case continue
            __tmux_lives_continue_cmd $argv[2..]
        case resume
            __tmux_lives_resume_cmd $argv[2..]
        case '*'
            echo "tmux-lives setup: unknown command '$argv[1]'" >&2
            __tmux_lives_setup_help >&2
            return 1
    end
end

function __tmux_lives_landing_cmd --description 'tmux-lives setup landing on|off|status: kill switch for the landing-session feature (unset universal = on)'
    switch "$argv[1]"
        case on
            set -U tmux_lives_landing on
            __tmux_lives_write_fragment
        case off
            set -U tmux_lives_landing off
            __tmux_lives_write_fragment
        case '' status
            if __tmux_lives_landing_enabled (__tmux_lives_key tmux_lives_landing on)
                echo "landing: ON"
            else
                echo "landing: OFF"
            end
        case '*'
            echo "usage: tmux-lives setup landing on|off|status" >&2
            return 1
    end
end

function __tmux_lives_command_cmd --argument-names name unset --description '__tmux_lives_command_cmd <name> <unset> [<command>|off]: tmux-lives setup <name>, for a setting that is a command: set or clear the universal tmux_lives_<name>, then say what is set (<unset>: nothing is)'
    set -l var tmux_lives_$name
    # The words as one line; a command that has quotes of its own comes quoted whole.
    set -l cmd (string join ' ' -- $argv[3..] | string trim)
    if test -n "$cmd"
        if test "$cmd" = off
            set -e $var
        else
            set -U $var "$cmd"
        end
        __tmux_lives_write_fragment
    end
    set -l current (__tmux_lives_key $var '')
    test -n "$current"; or set current $unset
    echo "$name: $current"
end

function __tmux_lives_launch_cmd --description 'tmux-lives setup launch [<command>|off]: the app the chooser'"'"'s backtick key opens, a command that makes a tmux session named like its first word'
    __tmux_lives_command_cmd launch none $argv
end

function __tmux_lives_continue_cmd --description 'tmux-lives setup continue [<command>|off]: the command typed to continue Claude in a folder (unset: must agree with __tcz_claude_cmd in tmux-categorize.fish)'
    __tmux_lives_command_cmd continue 'claude --continue' $argv
end

function __tmux_lives_resume_cmd --description 'tmux-lives setup resume [<command>|off]: the command r types on a project in the chooser (unset: as for continue)'
    __tmux_lives_command_cmd resume 'claude --resume' $argv
end

function __tmux_lives_digest --description 'cksum over the given files (tmux-lives update change-detection)'
    cat $argv 2>/dev/null | cksum
end

function __tmux_lives_update --description 'Update the tmux-lives plugin via fisher; stay quiet unless something changed'
    if not type -q fisher
        echo 'tmux-lives update: fisher not found — install fisher, or update manually' >&2
        return 1
    end
    # installed plugin files to watch for changes (overridable in tests)
    set -l files $tmux_lives_update_files
    test -n "$files"; or set files \
        $__fish_config_dir/conf.d/tmux.fish \
        $__fish_config_dir/conf.d/tmux-lives-install.fish \
        $__fish_config_dir/functions/tmux-categorize.fish
    set -l before (__tmux_lives_digest $files)
    # fisher reinstalls (and is noisy) on every update — divert its output to a file
    # (a redirect, NOT a `(…)` capture: that would break fisher's background-job fetch)
    # and only surface it if something actually changed, or if it failed.
    set -l log (mktemp)
    set -g _tmux_lives_updating 1   # silence the generic post-update note; we report below
    fisher update bit-saver/tmux-lives >$log 2>&1
    set -l rc $status
    set -e _tmux_lives_updating
    # The handler (which ran synchronously above, mid-`fisher update`) leaves the
    # autoreload verdict here for us -- see its docstring for why it can't just be
    # recomputed after the fact. Read it once and erase it immediately: `set -e` on an
    # unset var is silent (verified), so this is safe even when fisher failed before
    # the handler ran (rc -ne 0 below), and it can never leak into the next invocation.
    set -l autoreloaded 0
    set -q _tmux_lives_autoreloaded; and set autoreloaded $_tmux_lives_autoreloaded
    set -e _tmux_lives_autoreloaded
    # Handed over the same way: the functions the update removed.
    set -l removed $_tmux_lives_removed
    set -e _tmux_lives_removed
    if test $rc -ne 0
        cat $log >&2                # surface fisher's error
        rm -f $log
        return $rc
    end
    if test "$before" = (__tmux_lives_digest $files)
        echo 'tmux-lives: already up to date.'
    else
        cat $log                    # release fisher's output — something changed
        # The post-update handler already ran (fisher fired the event mid-`fisher update`) and
        # stayed silent: report what it found (handed over above), and which OTHER shells the
        # update did not reach.
        __tmux_lives_update_note 0 "$removed" "$(__tmux_lives_stale_sessions)" $autoreloaded
    end
    rm -f $log
end

function tmux-lives --description 'tmux-lives: unified command — setup/update/new/claude/attach/picker/fix/clear/close'
    set -l cmd $argv[1]
    switch "$cmd"
        case '' help -h --help
            __tmux_lives_help
        case picker p
            __tmux_lives_picker $argv[2..]
        case attach a
            __tmux_lives_attach $argv[2..]
        case new n
            __tmux_lives_new $argv[2..]
        case claude
            __tmux_lives_claude
        case close x q
            __tmux_lives_close
        case clear
            __tmux_lives_clear $argv[2..]
        case fix f
            __tmux_lives_fix
        case update u
            __tmux_lives_update
        case categorize c
            __tmux_categorize
        case setup
            __tmux_lives_setup_dispatch $argv[2..]
        case install i verify v teardown keys auto color conf landing launch continue resume
            # hidden shortcut: setup subcommands also work at top level (kept out of help)
            __tmux_lives_setup_dispatch $argv
        case '*'
            echo "tmux-lives: unknown command '$cmd'" >&2
            __tmux_lives_help >&2
            return 1
    end
end

function _tmux_lives_post_install --on-event tmux-lives-install_install --description 'Post-install guidance'
    printf '%s\n' \
        '✓ tmux-lives installed. One command finishes setup:' \
        '    tmux-lives setup install' \
        '  (wires tmux + plugins, then reloads tmux). '(__tmux_lives_help_hint)
end

function __tmux_lives_fragment_path --description 'path to the generated managed fragment (seam: tmux_lives_fragment_file)'
    set -q tmux_lives_fragment_file; and echo $tmux_lives_fragment_file; or echo "$HOME/.config/tmux/tmux-lives.conf"
end

function __tmux_lives_migrate_v2 --description 'one-time v2 cap -> v3 theme universal migration (idempotent; runs on fisher update). Reset-to-mono policy: geometric schemes have no arc equivalent.'
    set -l oldscheme ''
    set -q tmux_lives_cap; and set oldscheme $tmux_lives_cap
    if set -q tmux_lives_cap_key; and not set -q tmux_lives_theme_key
        set -U tmux_lives_theme_key $tmux_lives_cap_key
    end
    for old in tmux_lives_cap tmux_lives_cap_vividness tmux_lives_cap_wheel tmux_lives_cap_role tmux_lives_cap_key
        set -q $old; and set -e $old
    end
    test -n "$oldscheme"; and echo "tmux-lives: cap scheme '$oldscheme' has no v3 equivalent — theme is mono; tune with 'tmux-lives setup theme'"
    return 0
end

function __tmux_lives_migrate_v31 --description 'v3 -> v3.1 seed-anchored migration: polarity/range have no v3.1 meaning (the bar IS the seed; contrast defaults auto) — erase them (idempotent)'
    set -l had 0
    for old in tmux_lives_theme_polarity tmux_lives_theme_range
        set -q $old; and begin; set -e $old; set had 1; end
    end
    test $had -eq 1; and echo "tmux-lives: theme is now seed-anchored — polarity/range retired ('tmux-lives setup theme')"
    return 0
end

function __tmux_lives_migrate_v4 --description 'idempotent on fisher update: preserve the seed, retire tmux_lives_theme_rotate, and map a retired v3 scheme name onto v4 (mono/bar/derived). One notice when it changes anything.'
    # A v6 install is already past v4: tmux_lives_theme holds a v6 HARMONY MODE,
    # and six of the seven are not v5 relationship names — the reset branch below
    # would clobber the user's chosen scheme on every future fisher update.
    set -q tmux_lives_theme_arrangement; and return 0
    set -l changed 0
    if set -q tmux_lives_theme_rotate
        set -e tmux_lives_theme_rotate
        set changed 1
    end
    if set -q tmux_lives_theme
        if test "$tmux_lives_theme" != off; and not contains -- "$tmux_lives_theme" (__tmux_lives_theme_relationships)
            set -U tmux_lives_theme mono
            set -U tmux_lives_theme_place bar
            set -U tmux_lives_theme_mode derived
            set changed 1
        end
    end
    test $changed -eq 1; and echo "tmux-lives: theme migrated to v4 (relationships + placement); your seed color is preserved — see 'tmux-lives setup theme list'"
end

function __tmux_lives_migrate_v41 --description 'v4 -> v5 big-area migration: --place low|high meant "partway along the curve", and the big-area model has no curve to sit partway along — the seed anchors a large area (or the endcap). Rewrite a stored low/high to bar. Idempotent; runs on fisher update.'
    set -q tmux_lives_theme_place; or return 0
    contains -- "$tmux_lives_theme_place" low high; or return 0
    set -U tmux_lives_theme_place bar
    echo "tmux-lives: theme place low/high retired — the seed now anchors a large area; set to bar (see 'tmux-lives setup theme list')"
    return 0
end

function __tmux_lives_migrate_v51 --description 'v5 -> v5.1: vividness/shape/ease/contrast were accepted, stored and displayed but never reached the curve — verified byte-identical output across all 35 catalog rows at every value. Erase them; there is no value worth carrying because no value ever meant anything. Idempotent; runs on fisher update.'
    set -l had 0
    for v in tmux_lives_theme_vividness tmux_lives_theme_shape tmux_lives_theme_ease tmux_lives_theme_contrast
        if set -q $v
            # NOT `set -e -U`: under `fish --no-config` that silently fails to erase (the
            # universal store isn't live there) while the variable stays visibly set —
            # reproduced directly, and the sibling migrations (v2/v31/v4) already erase
            # scope-less for the same reason. A scope-less `set -e` erases whichever scope
            # the name is found in and works in both modes.
            set -e $v
            set had 1
        end
    end
    test $had -eq 1; and echo "tmux-lives: theme vividness/shape/ease/contrast retired — they never affected the output"
    return 0
end

function __tmux_lives_migrate_v52 --description 'v5.1 -> v5.2: auto-apply-on-dwell (theme-picker A toggle) is retired outright — the user tried it live and found it too disruptive, not merely defaulted off — so tmux_lives_theme_autoapply is now dead weight if a session ever pressed A. Erase it, scope-less like v51 (a scoped `set -e -U` silently no-ops under `fish --no-config`). Idempotent; runs on fisher update.'
    set -q tmux_lives_theme_autoapply; or return 0
    set -e tmux_lives_theme_autoapply
    echo "tmux-lives: theme-picker auto-apply retired — press a or ⏎ to apply a scheme"
    return 0
end

function __tmux_lives_migrate_v6 --description 'v5.2 -> v6: relationship/place/mode/phase have no v6 meaning — a scheme is a five-field RECIPE now, and no mapping from the old vocabulary would be trustworthy. Reset to the curated default (mono deep, the palette the user identified as their favourite) and PRESERVE THE SEED, which is the one thing that carries over. Leaves `off` alone. Scope-less `set -e`, like _v51/_v52: a scoped `set -e -U` silently no-ops under `fish --no-config`. Idempotent; runs on fisher update.'
    # Already migrated if the recipe fields exist; nothing stored at all is a
    # fresh install, which needs no notice either.
    set -q tmux_lives_theme_arrangement; and return 0
    set -q tmux_lives_theme_place; or set -q tmux_lives_theme_mode; or set -q tmux_lives_theme_phase; or set -q tmux_lives_theme; or return 0
    set -e tmux_lives_theme_place
    set -e tmux_lives_theme_mode
    set -e tmux_lives_theme_phase
    if test "$tmux_lives_theme" = off
        return 0
    end
    set -U tmux_lives_theme mono
    set -U tmux_lives_theme_lspan 0.55
    set -U tmux_lives_theme_peakc 0.11
    set -U tmux_lives_theme_peakpos 0.50
    set -U tmux_lives_theme_arrangement deep
    echo "tmux-lives: theme engine v6 — your old scheme has no v6 equivalent, so it is reset to 'mono deep' (your seed color is unchanged). Browse the rest with 'tmux-lives setup theme list' or the picker."
    return 0
end

function __tmux_lives_landing_respawn --description 'internal: after an update, respawn every live landing pane so it runs the new code (the app never exits on its own). Honors the tmux_lives_tmux_socket test seam; no-op with no server.'
    if set -q tmux_lives_tmux_socket
        command tmux -L $tmux_lives_tmux_socket list-sessions >/dev/null 2>&1; or return 0
        for s in (command tmux -L $tmux_lives_tmux_socket list-sessions -F '#{session_name}' 2>/dev/null | string match '_landing-*')
            command tmux -L $tmux_lives_tmux_socket respawn-pane -k -t "=$s:" 2>/dev/null
        end
    else
        tmux list-sessions >/dev/null 2>&1; or return 0
        for s in (tmux list-sessions -F '#{session_name}' 2>/dev/null | string match '_landing-*')
            tmux respawn-pane -k -t "=$s:" 2>/dev/null
        end
    end
end

function _tmux_lives_post_update --on-event tmux-lives-install_update --description 'Post-update: re-render the fragment (if set up) so new wiring lands, then note'
    # `fisher update` refreshes the plugin CODE but not the generated fragment. If this host
    # has been set up (the fragment exists), re-render it so new wiring (e.g. the client-attached
    # hook) lands without a manual `tmux-lives setup` — then reload tmux.
    __tmux_lives_migrate_v2
    __tmux_lives_migrate_v31
    __tmux_lives_migrate_v4
    __tmux_lives_migrate_v41
    __tmux_lives_migrate_v51
    __tmux_lives_migrate_v52
    __tmux_lives_migrate_v6
    set -l refreshed 0
    if test -e (__tmux_lives_fragment_path)
        __tmux_lives_write_fragment
        __tmux_lives_landing_respawn
        set refreshed 1
    end
    # Record which functions this version ships, so the NEXT update can spot removals.
    # fisher sources the new files into this shell, so a removed name would otherwise
    # linger here silently.
    set -l removed (__tmux_lives_removed_functions "$(__tmux_lives_read_funcs)" "$(__tmux_lives_shipped_functions)")
    __tmux_lives_write_funcs
    # Announce the update to every other running shell. MUST sit above the
    # `_tmux_lives_updating` early return: below it, plain `fisher update` would
    # refresh other shells while `tmux-lives update` silently would not, and the
    # divergence would be invisible until someone noticed the two paths disagree.
    # The event fires even when the value is unchanged (measured), so the digest
    # comparison here is the only thing stopping a no-op update — and fisher
    # always re-fetches, so no-op updates are the common case — from refreshing
    # every shell and printing in every idle one.
    set -l files $tmux_lives_update_files
    test -n "$files"; or set files \
        $__fish_config_dir/conf.d/tmux.fish \
        $__fish_config_dir/conf.d/tmux-lives-install.fish \
        $__fish_config_dir/functions/tmux-categorize.fish
    set -l dg (__tmux_lives_digest $files)
    set -l had ''
    set -q tmux_lives_reload_token; and set had $tmux_lives_reload_token
    set -l autoreloaded 0
    if test "$dg" != "$had"
        # A previously-set token means the other shells carry the handler. An
        # ABSENT one means this is the first update shipping the feature, so they
        # do not — and the old `exec fish` advice is still correct for them.
        # tmux_lives_autoreload is a universal opt-out, shared by every one of the
        # user's shells including this one (see __tmux_lives_shell_reload) -- when
        # it's 0, no shell's handler will actually re-source on this token bump,
        # so the note must not claim they did. The token itself still bumps
        # either way (harmless: every handler no-ops on it while opted out, and
        # it's what a later opt-back-in would want to already reflect).
        if test -n "$had"; and test "$tmux_lives_autoreload" != 0
            set autoreloaded 1
        end
        set -U tmux_lives_reload_token $dg
    end
    if set -q _tmux_lives_updating
        # `tmux-lives update` reports the result itself (below, via __tmux_lives_update),
        # but $autoreloaded is a local here and gone by the time that call runs -- fisher
        # has already returned and this function has already returned with it. Hand it
        # over the same way `_tmux_lives_updating` itself is handed the OTHER direction:
        # a plain global the wrapper reads once and erases immediately, so it can never
        # leak past this one `tmux-lives update` invocation or go stale for the next.
        # This runs every time (the event fires even on a no-op update, per above), so
        # it is always the CURRENT $autoreloaded -- 0 on a no-op, never a leftover 1.
        set -g _tmux_lives_autoreloaded $autoreloaded
        set -g _tmux_lives_removed $removed
        return
    end
    __tmux_lives_update_note $refreshed "$removed" "$(__tmux_lives_stale_sessions)" $autoreloaded
    __tmux_lives_help_hint
end

function __tmux_lives_read_funcs --description 'the function-name record from the previous update, or empty on first run'
    set -l p (__tmux_lives_funcs_path)
    test -f $p; and cat $p
end

function __tmux_lives_write_funcs --description 'record the function names this version ships, for the next update to diff against'
    set -l p (__tmux_lives_funcs_path)
    mkdir -p (path dirname $p) 2>/dev/null
    __tmux_lives_shipped_functions > $p 2>/dev/null
end
