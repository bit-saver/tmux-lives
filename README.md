# tmux-lives

Categorized tmux session automation + persistence, packaged as a [fisher](https://github.com/jorgebucaran/fisher) plugin for fish.

It keeps tmux sessions self-categorizing (claude / running / general), lands every new tab on a per-tab chooser instead of auto-attaching one (see Landing page), prunes stale shells, persists across reboots (tmux-resurrect/continuum), and coexists with the ShellFish iOS app.

## Requirements

- tmux 3.3a or newer (the `set-hook` brace-block syntax used in the managed fragment requires it)
- fish 3.6 or newer
- [fisher](https://github.com/jorgebucaran/fisher)
- git (for TPM plugin cloning)

## Install

```fish
fisher install bit-saver/tmux-lives
tmux-lives setup install     # wires ~/.tmux.conf + plugins, then reloads a running tmux
```

That's it — `tmux-lives setup install` reloads tmux for you if it's running (otherwise the wiring loads when tmux next starts). On Linux (systemd) it also installs save-on-shutdown + restore-at-boot units; on macOS there are no launchd units — persistence is tmux-continuum's autosave plus restore on your first SSH login.

Run `tmux-lives setup verify` anytime to check install health, and `tmux-lives` to list every command. After `fisher install` you'll see a one-line reminder.

## Commands

All functionality is under one unified command:

```
tmux-lives setup <command> [options]   install / verify / teardown / keys / auto (see: tmux-lives setup -h)
tmux-lives update, u                   update the plugin via fisher (says if already up to date)

tmux-lives new, n [name]               start a new session (optional name)
tmux-lives claude                      go to this folder's Claude, or continue it in a new session
tmux-lives attach, a <name> [-t]       attach to a session (-t takes it)
tmux-lives picker, p [-t]              open the session switcher (-t takes it)
tmux-lives fix, f                      repair the SSH agent socket
tmux-lives categorize, c               re-categorize sessions (fix a bad name)
tmux-lives clear [-q|-x]               kill idle sessions (-q/-x also closes)
tmux-lives close, x, q                 kill the current session and exit (with landing on, the tab lands instead)
```

Create your own short aliases as desired, e.g. `alias ts="tmux-lives picker"`.

After an update, other running fish shells (and tmux panes) re-source themselves
automatically — instantly if they're sitting idle at a prompt, or as soon as a shell busy
with something in the foreground (e.g. Claude) returns to one. You only need to run
`exec fish` yourself in a shell when: the update removed or renamed a function (sourcing
can't unset one that no longer exists), or this is the very first update that carries the
auto-reload feature itself (already-open shells don't have the handler installed yet to
pick it up). The update note tells you which, if either, applies.

### Landing page

Every automatic entry into tmux (an SSH login, a new ShellFish tab, `tmux-lives picker` run outside tmux) and every tab whose session closes through tmux-lives lands on a **landing page** instead of attaching to an existing session, so a device never ends up attached twice to the same work session. The page is a private session per tab, named `_landing-N`, that runs a full-screen chooser with two sections, kept short. `general` comes first: every live session that is not Claude's, those with a command running first. `claude` comes last: your live Claude sessions, most recently attached first (marked `[here]` when this device already has a tab on one, `[attached]` when only another device does), and under them one gray row, `▸ inactive (N)`, that stands for every Claude project not running right now. Enter on it opens it: the projects with a conversation in the last 21 days appear in a box per directory by where they live: `projects` (`~/projects`), `workspace` (`~/workspace`), `work` (`~/Work`) and `other`, newest conversation first, and the older ones stay behind a `▸ older (N)` row that opens the same way. A session in which Claude last ran stays under claude after Claude exits, faint and marked `[exited]`, as long as it sits in that project's folder, and stands for its project, which is not listed again under inactive. A second terminal you open in the same folder is listed under general. Projects come from your interactive conversations in `~/.claude/projects` (not `claude -p` runs or the desktop and VS Code apps) that hold at least one prompt you typed, and a project's age is its last turn, so resuming a conversation and quitting at once does not bring it back to the top. A git worktree or a folder inside a repository counts as that repository, and your home folder, temp folders and the three group folders themselves never count. Only folders that still exist are listed. A coral line runs across the top, a coral `LANDING` badge opens the key legend under it, and a thin line in the same color runs under the legend and down between the list and the preview.

Keys: `↑↓` (or `j`/`k`) move and wrap around the ends of the list (hold one to scroll; the preview fills in when you let go) · `⏎` open the session, run `claude --continue` in the project (or the command set with `setup continue`, see below), or open the inactive or older row · `Space` searches as you type, every project included: the pointer goes to the closest match and the matching letters are marked (`↑↓` go from match to match, `⏎` opens the one under the pointer, `Esc` cancels) · `` ` `` (backtick) goes to your own app, starting it first when it is not running (see below; the legend shows the key once an app is set) · `n` starts a new shell in your home folder · `r` on a project row runs `claude --resume` instead (or the command set with `setup resume`) · `x` on a live session kills it (with a y/n confirm; any tab attached to it lands on a fresh landing page, and the legend's row says `killed <name>` until your next key) · `x` on a gray row hides it: a project leaves the list until you have a newer conversation there, and the inactive and older rows ask first, since they hide every project behind them (the legend reads `x hide` on a gray row; a second `x` within a second is ignored, so a double tap or a held key never hides the next project too; there is no undo key, so to get a project back, use it, or delete `projects-hidden.tsv` in tmux-lives' cache folder, `~/.cache/tmux-lives` unless `XDG_CACHE_HOME` points elsewhere) · `d` detaches this tab from tmux. `q` and `Esc` do nothing here on purpose. Opening a window or split inside a landing page gives you a real session in `$HOME` instead, so `prefix c` on the chooser never leaves you in a bare landing shell.

The same app is the switcher: `M-s`, `prefix S` and `tmux-lives picker` inside tmux open it full screen over your current session, with a teal `SWITCHING` badge, lines and divider in place of the coral `LANDING` ones. Your current session is marked `[current]` and the pointer starts on it. `⏎`, `n`, `r` and backtick act as they do on the landing page and then close the switcher; `x` kills the highlighted session or hides a gray row (kill the session you are in and your tab lands on a landing page, or detaches with landing off); `d` detaches this tab; `q` and `Esc` close it without doing anything.

When a session's last pane exits, `tmux-lives close` runs, or `tmux-lives clear -x` closes the current session, the tab moves to a fresh landing page instead of detaching (this is what makes `clear -x` land rather than exit with landing on). A session killed some other way (a hand-typed `tmux kill-session`, ShellFish's own session list) still detaches its tabs. `tmux-lives picker -t` and `attach -t` keep taking a session over as before (inside tmux, `picker -t` opens the switcher with take-over on). Landing pages never appear in the pickers, are cleaned up by the status tick when nobody is attached (a new one is spared for its first 10 seconds), and are removed if tmux-resurrect restores them. Landing needs the managed fragment that `tmux-lives setup install` writes, since that is what cleans landing pages up; without it, every entry keeps the pre-landing behavior.

```fish
tmux-lives setup landing status   # landing: ON | OFF
tmux-lives setup landing off      # back to auto-attaching a general session, detach on close
tmux-lives setup landing on       # the default when the setting was never touched
```

The switch takes effect at once for new logins, and reloads a running tmux for the close path (`remain-on-exit` and the `pane-died` hook, which `off` removes again).

If there is one app you open all the time, name it, and backtick on the landing page and in the switcher takes you to it, running or not:

```fish
tmux-lives setup launch notes          # backtick goes to the session notes, or runs notes first
tmux-lives setup launch                # shows what is set (launch: notes)
tmux-lives setup launch off            # no app (the default)
```

The command can be a script or one of your fish functions, with arguments (quote the whole command if it has quotes of its own). It has to make a detached tmux session (`tmux new-session -d`) named like its first word: `notes --today` makes `notes`, and for a path the folder is left out and a `.` becomes `_`, as tmux writes it (`~/bin/my.app` makes `my_app`). It runs in the background, outside tmux and with no terminal, so a step that attaches to the session fails harmlessly; it must not move a client itself (`tmux switch-client` would move whichever tab was active last). tmux-lives takes your tab there when the command ends. If there is no such session by then, or after about 10 seconds, the page says `could not start notes`.

### Continuing Claude

`tmux-lives claude`, run in a project's folder, takes you to the Claude of that folder, inside tmux or outside it. If a session already has Claude running in exactly that folder, your tab goes to the window and pane it runs in; otherwise a new session starts in the folder, `claude --continue` is typed into its shell, and your tab goes to it. The shell stays when Claude exits.

If you continue Claude with a command of your own, name it once and tmux-lives uses it everywhere it continues Claude: here, and for `⏎` on a project on the landing page and in the switcher, whose preview shows it. `r` there runs `claude --resume`, Claude's own list of the folder's conversations, and has a setting of its own:

```fish
tmux-lives setup continue mycc         # type mycc instead of claude --continue
tmux-lives setup continue              # shows what is set (continue: mycc)
tmux-lives setup continue off          # back to claude --continue (the default)
tmux-lives setup resume mycr           # the same for r, instead of claude --resume
```

The command is typed at the new session's prompt, so it can be one of your fish functions, with arguments (quote the whole command if it has quotes of its own).

### ShellFish/iTerm2 tab color & baseline

A `client-attached` hook colors ShellFish and iTerm2 tabs on attach — detected via `LC_TERMINAL` (`ShellFish` / `iTerm2`), the color escape goes straight to that client's tty and no one else's, while the title escape goes to every attached client regardless of terminal — and re-applies a baseline config for every other client. `setup color` also derives a global tmux **status bar** tint from the ShellFish color — lighter by default (`-i`/`--invert` for darker), visible to all clients; status text auto-tints to the bar color. `setup color --apply` (short `-a`) reapplies the currently-stored color to both surfaces — the client's tab OSC (ShellFish or iTerm2) and the tmux status bar — without retyping it (handy if a new tab came up without the color).

```fish
tmux-lives setup color "#1f6feb"            # set this server's tab/toolbar color (ShellFish + iTerm2)
tmux-lives setup color "#1f6feb" -i         # darker status bar
tmux-lives setup color                      # show the current color
tmux-lives setup color --apply              # reapply stored color live (tab OSC + status bar)
tmux-lives setup color ""                   # clear it

tmux-lives setup conf                       # show / seed ~/.tmux-lives.conf
tmux-lives setup conf edit                  # open it in $EDITOR
tmux-lives setup conf add "set -g mouse off"  # append a tmux command
tmux-lives setup conf reset                 # restore defaults (backs up to .bak)
```

`~/.tmux-lives.conf` is the general tmux-lives config — sourced by the managed fragment at load (every client) and re-applied on every attach from a client that isn't ShellFish or iTerm2. It is seeded once with active status-bar polish: `❯ #{session_name}` on the left, longer name lengths, a 12-hour month-first clock in `@tmux_lives_status_right`, and bold current window. Edit it freely; `tmux-lives setup conf reset` backs up your version to `.bak` and restores the defaults. The `client-attached` hook lives in the managed fragment, so it reaches a host when `tmux-lives setup install` (re)renders it — setting a color via `tmux-lives setup color …` re-renders automatically.

### Cursor flicker inside tmux

Two unrelated things make a terminal's cursor strobe inside tmux, and the managed fragment handles both.

The first is tmux re-emitting the cursor *style* on every redraw, which some terminals repaint on each time. Pinning a **steady** style makes the re-emission invisible; the fragment sets `cursor-style` from `tmux_lives_cursor_style` (default `block`; `''` leaves tmux's own default alone).

The second only shows up with a full-screen TUI doing continuous work. tmux decides, per client and only at attach time, whether a terminal can buffer **synchronized output** — and it decides from its own terminal identification, never by asking the client. Terminals it doesn't recognise get every frame written unwrapped, so each intermediate state is painted, including the cursor hide/show pair in every frame. The fragment tells tmux the terminal can sync, via `tmux_lives_sync_terminals` (default `xterm*`; `''` disables):

```fish
set -U tmux_lives_sync_terminals ''        # disable
set -U tmux_lives_sync_terminals 'xterm*'  # default
```

This is **gated to tmux 3.7 and newer** for two reasons: only there does the capability map to DECSET 2026 (older tmux emits an iTerm2-specific DCS form instead), and only there can the problem occur at all — older tmux never reports mode 2026 as available, so applications never turn synchronized output on in the first place. On tmux 3.3a the line is present but inert.

Both settings apply to clients that attach *after* the fragment loads. tmux never revisits a client's capabilities once it has attached, so an already-open terminal keeps its old behaviour until it reconnects.

### Theming

A theme is your **seed** color (set with `setup color`) plus a catalog **scheme** — a named recipe of five fields that turns your one seed hue into all seven bar colors.

**Harmony mode** sets how many hue families the palette uses and how they're spaced, always anchored on the seed's own hue: `mono` (one hue) · `analogous` (three hues, ±30°) · `complementary` (two hues, 180° apart) · `split` (three hues: the direct hue plus both neighbors of its complement) · `triadic` (three hues, 120° apart) · `tetradic` (four hues, two complementary pairs) · `square` (four hues, 90° apart).

The other three recipe fields shape the value ramp those hues get painted onto: **lightness span** is how wide a lightness window the seven roles spread across, centered on the seed's own lightness; **peak chroma** is how saturated the most vivid point on that ramp gets; **peak position** is where in the window the chroma peaks (0 = the ramp's darkest end, 1 = its lightest). **Arrangement** is one of six fixed patterns — `deep` · `bright` · `centre` · `split` · `stack` · `accent` — that decide which point on the ramp lands on which of the seven roles (`bar sep tabs active windows cap text`); it only reorders colors, it never substitutes one.

```fish
tmux-lives setup theme                      # the picker (M-k / M-m k do the same)
tmux-lives setup theme list                 # every catalog scheme as a 7-swatch strip
tmux-lives setup theme 'mono deep'          # or unquoted: tmux-lives setup theme mono deep -- both work
tmux-lives setup theme off                  # legacy look: derived bar, neutral cap
```

The catalog is the complete 7-mode × 6-arrangement grid — 42 schemes, one recipe per cell — with 14 curated (two arrangements per mode, chosen so every mode and every arrangement is reachable from a cold open). The picker opens on all 42 and `m` collapses it to the 14. `--place`, `--mode` and `--phase` — the old flags for choosing where the seed anchored — are gone: a scheme's recipe already encodes that choice, so all three now just error and point you at `setup theme list`.

Seven roles get colors — `bar`, `sep`, `tabs`, `active`, `windows`, `cap`, `text`. ShellFish and iTerm2 tabs wear the `tabs` role. Five are live `@options` (`@tmux_lives_sep_fg`, `@tmux_lives_text_fg`, …), so `tmux set -g @tmux_lives_… '#hex'` retunes one without re-rendering anything; `bar` and `windows` ride `status-style` (its `bg` and `fg`) directly rather than options of their own.

Rendering a scheme is real color math, so tmux-lives caches every scheme it renders to disk under `~/.cache/tmux-lives` (or `$XDG_CACHE_HOME/tmux-lives` if you have that set) — the picker's scheme list and `setup theme list` read from that cache, so opening the picker again for a seed you've already used is instant rather than re-rendering every scheme from scratch. The cache notices on its own when the plugin's theme engine has changed and starts fresh rather than ever serving stale colors, so there's nothing to manage by hand; deleting the directory yourself is always safe too — it's only a cache, and tmux-lives rebuilds whatever it needs the next time you open the picker.

#### The picker

`setup theme` with no arguments, `M-k`, or `M-m k` all open it. It shows a ShellFish tab chip when a ShellFish client is attached, a live preview of your bar, and a permanent seed section above the scheme list. **The popup's height adapts to your terminal** — it opens at 85% of your client's height rather than a fixed size, because a popup taller than the client refuses to open at all on tmux 3.3a rather than clamping to fit. So how many schemes you can see without scrolling depends on how tall your terminal is and whether you're editing the seed — a 62-row client gets a 52-row popup (85% of 62, floored), which shows roughly 35 schemes while browsing and 30 while editing; a short window just scrolls more, and a client under 30 rows won't open the picker at all (measured: 29 rows yields a 24-row popup and is refused, 30 rows yields 25 and is admitted).

Each row is a swatch strip, one colored cell per role, ordered by how much of your actual screen that role covers rather than by the engine's internal palette order: `tabs` gets the widest cells because it covers roughly 1.8x the area of `bar` on a real ShellFish client, then `bar`, then `cap`; a blank column marks the boundary before the four trim roles — `windows`, `sep`, `text`, `active` — that get one cell each. Press `o` to toggle sorting the list by color instead of catalog order. The selected row's marker is a left-half block (`▌`), not a right-half one — same width and height, but because the frame's own `│` inks the centre of its cell, the left-half glyph leaves half a column clear on **both** sides of the marker instead of crowding the first swatch.

The seed section is 4 rows while you're browsing and grows to 9 while you're editing it. Press `b` to enter edit mode: `↑↓` pick the R/G/B channel, `←→` move it by ±8 — a channel move only ever updates the seed shown in the color block, never a scheme strip. `a` rebuilds the scheme strips from the seed now showing and stays in the editor ("show me what this seed does"); `⏎` does the same rebuild and also leaves edit mode ("this is the seed — apply it and let me out"). `esc` leaves edit mode **without closing the picker** and puts the seed back to what it was when you pressed `b`. The scheme list below shifts when you toggle `b`, since the taller editor eats into it — a deliberate trade for a roomier editor over a list that never moves. Outside edit mode, `↑↓`/`←→` steer the scheme list instead, and `⇥` is ignored while you're editing. From edit mode, `t` opens a typed-hex entry screen with its own border (the picker popup itself has none, so an unframed screen used to float on your scrollback); `esc`/`⏎` there return you to edit mode rather than out of the picker.

Moving a channel does not redraw only the seed zone — every keypress still rebuilds the whole frame — but the scheme strips and the `current` row are served from a row cache and stay on the pre-edit seed the whole time you're dragging, so a slider move costs a frame redraw, not a re-render of every visible scheme. There is no recompute-after-a-pause any more — the cache is only rebuilt when you press `a` or `⏎`, never automatically.

The keys are:

`↑↓` move · `⇞⇟` page · `b` seed · `m` curated · `z` roll · `⇥` current/off · `a` apply · `⏎` save · `esc` close · `o` order · `M` mono.

`a` applies a scheme live without saving it, so you can audition; `⏎` commits. Outside edit mode, `esc` reverts whatever you were previewing — including an uncommitted seed change — and closes. A seed edit never reaches the real bar on its own: only an explicit `a` or `⏎` from the scheme list counts as adoption — configuration stays private until you ask for it. A ShellFish/iTerm2 tab's colour updates the moment you preview or revert, rather than lagging behind the ~15-second status-bar tick in either direction.

The list opens on the full 42-entry catalog. `m` collapses it down to just the curated 14 — press it again to bring the rest back. `M` swaps the whole list for a mono-only 36-row grid (the six mono catalog recipes crossed with all six arrangements); `m` is inert while `M` is on. `z` rolls a genuine recipe sampled from the measured-acceptable part of the full v6 space — not a catalog row at all — and pushes it into a session-local, 12-deep roll history; `⇥` cycles focus between the scheme list, the current/off list, and (once you've rolled at least once) that roll history, and `↑↓` steps back through past rolls while it has focus.

Your current theme and the `off` entry live in a second, untitled list at the bottom, reached with `⇥`. The current row is a live readout: its label is highlighted only while the theme you have saved is genuinely what is on the bar. Select it and press `a` to flip back to it for comparison against whatever you are auditioning.

#### Retired settings

`--vividness`, `--shape`, `--ease` and `--contrast` were accepted, stored and displayed for several versions but never affected the output — verified byte-identical across every catalog row at every value. They now error, and `fisher update` erases the stored values with a one-line notice. `--rotate` went with the v4 engine, replaced by `--place`; v6 then retired `--place` itself along with `--mode` and `--phase` (see the Theming section above) — all four of `--rotate`, `--place`, `--mode` and `--phase` are gone now, and a scheme is chosen by name instead. `--polarity` and `--range` went before `--rotate`. Old `cap`-engine settings migrate automatically on update.

### In-tmux command surface (launcher + scratch split + resize)

When a full-screen program occupies your pane, a few bindings let you drive tmux-lives without leaving it:

**Command launcher (`M-m`)** — a `display-popup` that draws a colored, categorized legend, then acts on a **single keypress** and closes: `p` picker · `n` new · `c` clear · `g` categorize · `t` scratch toggle · `r` resize (enters resize mode) · `b` set bar color (typed-input prompt) · `k` theme (opens the theme picker) · `Esc`/`q` close. Each action runs *after* the popup closes, so its result is visible (the picker/theme picker open once the launcher is gone — tmux doesn't allow a popup inside a popup). Falls back to a `display-menu` when `display-popup` is unavailable.

**Scratch split toggle (`M-t`)** — splits a throwaway shell pane beside the active pane (marked `@tmux_lives_scratch`). Press again to refocus the original pane and kill the scratch.

**Scratch resize mode (`M-r`)** — with a scratch pane open, enters a native tmux key-table (the panes stay fully visible, unlike a popup): arrows resize the scratch, `h`/`w` switch it side-by-side vs stacked, `x` closes it, `Esc`/`Enter` exit. Also reachable via the launcher's `r` key. If no scratch pane exists yet, it nudges you to open one first.

**Status-bar toggles (`C-M-a` / `C-M-s`)** — `Ctrl+Opt+A` flips the status bar between top and bottom; `Ctrl+Opt+S` hides/shows it. The chosen value is stored in `~/.config/tmux/tmux-lives-state.conf` (machine-owned) and reapplied on every load, so it survives new sessions and reboots. Configure or disable the keys with `setup keys --status-pos-key <k>` / `--status-vis-key <k>` (`''` disables).

**Colored picker preview** — the picker's right-pane preview shows the target session's real colors (`capture-pane -e` with ANSI-aware truncation), matching tmux's native `choose-tree`. A key-legend row at the top spells out the controls: `↑↓` move · `⏎` open · `s` search · `n` new · `r` resume · `x` kill · `d` detach · `esc` close.

Configure or disable the binds via `setup keys`:

```fish
tmux-lives setup keys --modal-key M-m    # default (command launcher)
tmux-lives setup keys --scratch-key M-t  # default (scratch toggle)
tmux-lives setup keys --resize-key M-r   # default (scratch resize mode)
tmux-lives setup keys --status-pos-key C-M-a  # default (status bar top/bottom)
tmux-lives setup keys --status-vis-key C-M-s  # default (status bar hide/show)
tmux-lives setup keys --theme-key M-k    # default (theme picker)
tmux-lives setup keys --modal-key ''     # disable a bind
```

These binds become live on your next `fisher update` / `tmux-lives update`. If any of `M-m`, `M-t`, `M-r`, `M-k`, `C-M-a`, or `C-M-s` collide with an existing terminal or tmux bind, rebind or disable them before updating.

## Uninstall

```fish
tmux-lives setup teardown
fisher remove bit-saver/tmux-lives
```

## Layout

- `conf.d/tmux.fish` — runtime (categorize, switcher, prune, restore, hooks)
- `functions/tmux-categorize.fish` — the categorizer (invoked by tmux as a script)
- `conf.d/tmux-lives-install.fish` — `tmux-lives` dispatcher + the `setup` group (install/verify/teardown/keys/auto)
- `tests/` — isolated test suites (`-L` sockets; never touch the real server)
- `docs/superpowers/` — design specs (plans live there only while in flight)

See `docs/superpowers/specs/` for the design.
