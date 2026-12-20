# tmux-lives — fish plugin

**tmux-lives** is a standalone, cross-platform **fisher plugin** (`bit-saver/tmux-lives`) providing tmux
automation: categorized sessions, a popup session picker, persistence across reboots, ShellFish/iTerm2
coexistence, and a generated OKLCH theme engine for the status bar and tab colours. Extracted from
`~/.config/fish`; shipped and live on Linux (rocket) and macOS (macwork).

---

## ⚠ This file is pruned, not append-only

**When you write here, you also prune here.** Before adding a cycle narrative, delete the narrative it
supersedes. A paragraph describing an engine that no longer exists in the codebase is not history worth
carrying — it is a live-looking claim about dead code. The pre-prune text and the deep war stories: "Where
the history lives", below. **Budget: keep this file under ~40 KB.** If a cycle needs more than a few
paragraphs, the detail belongs in a memory file or a spec, with a pointer from here.

---

## Deployment — the one rule that never bends

**A Claude session NEVER deploys.** Finished changes reach the live `~/.config/fish/` only via the
**user's own `fisher update`**, run by them in their interactive fish.

- Never `cp` a change into `~/.config/fish/{conf.d,functions}/`, and never edit `~/.tmux.conf` or set
  universal variables to ship something.
- `fisher install`/`update` also *hang* in the Claude bash sandbox (parallel fetch needs job control).
- If a change needs live verification, push it and ask for a `fisher update`.
- ✅ **Temporary test edits to a live file are allowed** for observation, if restored **byte-identical**
  afterwards and proved with a `diff` — restore via `git show <installed-commit>:<path> > <live-path>`.

See memory `[[deploy_via_fisher_update_only]]`.

---

## Layout

| Path | What |
|---|---|
| `conf.d/tmux.fish` | Shell-side: autostart, session creation, `tmux-lives <verb>` dispatcher, the `--on-variable` reload handler, the Alt+S shell keybind |
| `conf.d/tmux-lives-install.fish` | Install side: `tmux-lives setup …`, the fragment renderer/writer, the theme engine (v6), post-update note |
| `functions/tmux-categorize.fish` | The categorizer — run as a **script** (`fish --no-config $cat <verb>`), never autoloaded. Session naming, the status tick, the landing app (chooser and switcher), the theme picker, OSC emission |
| `tests/test-*.fish` | The gate — 9 suites |
| `tests/tick-rate-ab.fish`, `tests/truncate-perf.fish` | Hand-run, not `test-*`: tick-rate-ab samples a live pty window; truncate-perf times `__tcz_popup_truncate` |
| `docs/superpowers/specs/` | Design docs for shipped features, still accurate |
| `docs/history/` | Archived prose. Not guidance |

`docs/superpowers/plans/` holds only in-flight plans (now: none) — **plans are deleted once
their work ships**; git is the archive. Specs for shipped features stay.

---

## Live wiring

Installed by fisher to `~/.config/fish/{conf.d/tmux.fish, conf.d/tmux-lives-install.fish,
functions/tmux-categorize.fish}`, tracked in `fish_plugins` + `_fisher_plugins`.

`~/.tmux.conf` **sources a managed fragment** — its last lines are
`source-file ~/.config/tmux/tmux-lives.conf` then the TPM run-line. All tmux-lives wiring (categorize
tick, key binds, ShellFish commandeer (`client-session-changed`) + `client-attached` hooks, `LC_TERMINAL`
passthrough, resurrect/continuum declarations, theme `@options`, the status-format) lives in that
**rendered fragment**, `tmux-lives setup`-managed — never hand-edited or hardcoded in `~/.tmux.conf`.

New fragment wiring goes live on `fisher update` alone (`_tmux_lives_post_update` re-renders the fragment
when one exists); `tmux-lives setup install` is the from-scratch path.

**Two user-owned config surfaces** the fragment respects: `~/.tmux-lives.conf` (general user config,
sourced at fragment load and re-applied on non-ShellFish attach; `setup conf edit|add|reset`) and
`~/.config/tmux/tmux-lives-state.conf` (machine-owned status position/visibility toggles, sourced
*after* the style setup so it wins).

**TPM loads plugins AFTER our fragment**, so a plugin silently wins every conflict with it — why
`tmux-sensible` was dropped and its three useful settings ported into the fragment.

---

## Command surface

Everything is `tmux-lives <verb>`. Help-page order: meta cluster `help` · `setup` · `update`, then the
session cluster `new/attach/picker/fix/categorize/clear/close` (aliases `u`, `n/a/p/f/c/x|q`).

- `setup install | verify | teardown | keys | auto | color | conf | cap | theme | landing` — the setup
  subcommands also work top-level as a **hidden**, undocumented shortcut (`tmux-lives auto on`).
- `update`/`u` wraps `fisher update bit-saver/tmux-lives` and reports whether anything actually changed
  (cksum digest before/after), diverting fisher's output to a temp file via `>file` — **not** a `(…)`
  capture, which breaks fisher's background-job fetch.
- Help pages are framed by `__tmux_lives_box` with content from `__tmux_lives_help_lines` /
  `__tmux_lives_setup_help_lines` (frame and content kept separate so ordering is testable unframed).
  ⚠ It measures with `string length --visible` and pads via a **quoted** variable — an inline
  `(string repeat -n 0 …)` expands to **zero args** and silently shifts the trailing printf fields.

⚠ **Every catalog scheme name is two words** (`mono deep`, `complementary bright`) —
`__tmux_lives_theme_cmd`'s `case '*'` **accumulates** positionals into one name so both quoted and
unquoted forms work; `list`/`off` are matched by earlier arms and unaffected.

Keys (all configurable via `setup keys`, `''` disables, baked into the fragment):
`prefix S` / `M-s` switcher (the landing app, switch mode) · `M-m` single-shot launcher · `M-t` scratch
split · `M-r` resize key-table · `M-k` theme picker · `C-M-a` status position · `C-M-s` status visibility.

**Alt+S also works at a bare prompt outside tmux.** fish's preset `alt-s` prepends sudo to the previous
command; a plain `conf.d` bind outranks it. **`bind -M insert` is required** — a vi prompt starts in insert
mode, so a default-mode-only bind is never reachable.

---

## Dev loop and the gate

```
edit → run the gate → commit + push. Stop there.
```

Gate:

```fish
for t in tests/test-*.fish; fish $t; end          # then again with: fish --no-config $t
```

- Run **each mode as its own foreground Bash call** with an explicit `timeout: 600000`. The harness still
  backgrounds a call at ~180 s: send a long suite to a log, start nothing else, wait for its completion
  notice, grep the log. Re-running repeats the backgrounding; killing a run leaks its test servers.
- **Never** wrap the suite in a shell `timeout` — it truncates with no trailer and reads as a false clean.
- Capture failures with `grep -E '^FAIL'`, **never `tail -1`** — that hides which assertion fired.
- Current: **9/9 `ALL PASS` in both modes.** `test-tmux-install.fish` reports **971 plain / 970 `--no-config`**
  on every host. **The 1-count delta between modes is BY DESIGN** (one isolation assertion gated on plain
  fish) — do not "fix" it.
- `test-tmux-categorize.fish` and `test-tmux-auto.fish` print `ALL PASS` with **no count** — judge by the
  absence of `FAIL` lines. Only `test-tmux-install.fish`, `test-generic.fish` (3) and
  `test-tmux-status.fish` (18) report numbers.
- Sweep leaked `-L` sockets from `/tmp/tmux-1000/` after heavy runs. **Never touch `default`**; leave
  `neurotest*` alone. Killing a tmux server does **not** unlink its socket file.

### Test isolation

Every `tests/test-*.fish` opens with an identical **self-re-exec guard**: it mints a throwaway dir,
points `XDG_CONFIG_HOME` at it, and relaunches the suite under it. **Fish binds its universal store at
process startup**, so re-exec is the only mechanism, and it **fails closed** on mktemp failure.

Load-bearing details, each of which was a bug once:
- Mode is preserved across the re-exec via `test (count $fish_function_path) -gt 0`.
  **`set -q __fish_initialized` is a trap** — it is itself a universal, so in the child's fresh store it
  reads unset under plain fish too, misclassifying every run as `--no-config`.
- `test-generic.fish` greps every suite for the **anchor line** `if not set -q TMUX_LIVES_TEST_UVARS`, not
  the bare name (a comment mentioning it defeated the first version).

**Known isolation hole, unfixed:** the `tmux_lives_funcs_file` seam is a *variable*, so the
`XDG_CONFIG_HOME` redirect misses it. `test-tmux-auto.fish` closes the shim hole structurally: a PATH shim
pinned to the suite's `-L` socket with `-f /dev/null`, `TMUX`/`TMUX_PANE` erased, a recorder categorizer
stub. Copy that prologue into any new suite. See `[[tmux_test_isolation]]`.

**A third $HOME seam:** `tmux_lives_render_cache_dir` — the categorize and install suites set it.
⚠ The directory is shared (the landing app keeps `projects.tsv` there): its prune deletes only
`<digits>-<hex6>.tsv` files. Any suite that can start a landing app must export
`tmux_lives_claude_projects_dir` / `tmux_lives_project_cache` (auto, categorize, install do). Real-cache
brackets check this run's **footprint** (seam rows, its own fixture folders — a row's last field — no data
rows left under its header), never an mtime: the user's landing apps rewrite `projects.tsv` mid-run.

---

## Session naming

Two layers, since 2026-08-18 (spec `docs/superpowers/specs/2026-08-18-session-naming-design.md`):

1. A **safe tmux address** — `__tcz_project_name`, collision-suffixed by `__tcz_unique`. Never carries
   arbitrary `--name` text, so `tmux ls` / `-t` targets stay predictable.
2. A separate human **display** — `__tcz_display_name`: `"project · task"` for a claude session,
   project alone for anything else. Composed into `@tmux_lives_display`, read by
   `__tcz_status_identity` (precedence `@tmux_lives_name` > `@tmux_lives_display` > raw name).

**The project name comes from the ACTIVE PANE's cwd** (2026-08-29), not `#{session_path}`: a git-root
walk via `__tcz_git_root`, then that root's basename, else the path's own basename.

- `test -e`, **not `-d`** — in a linked worktree or a submodule `.git` is a regular *file*, and this
  project uses `git worktree` for isolated builds.
- **Never** a `git rev-parse` subprocess — per-session forks burned four cores on macOS.
- A generic walk result (`__tcz_generic_dir`) counts as "no repo found" and falls back to the path's own
  basename — else a dotfiles repo at `$HOME/.git` collides every non-project directory.
- `session_path` is **strictly dominated**: it equals the pane path until a `cd` and is stale after one.

Sessions are born in the **invoking shell's cwd**, except `__tcz_commandeer`, which pins `$HOME` (its `run-shell`
executes at the tmux **server's** cwd).

Restored claude breadcrumbs **are stamped** (`@tmux_auto_name`, and the claude mark). The breadcrumb branch still `continue`s past the idle-kill; that half is
load-bearing. `__tmux_usable_save` picks the save: continuum can leave `last` dangling or a save doubled (two
saves in one second; naming spec, 12-20). **A claimed session is never revived** (resurrect drops options, so a copy loses its
claim): the fragment's `@resurrect-hook-post-save-layout` runs `claims-save`, listing claimed sessions
in `tmux-lives-claims` beside each save; dispose kills a listed one with no client.

Duplicate displays get a **bracketed ordinal** — `Sonos [1]` / `Sonos [2]` (a bare trailing number reads
as an iteration count), every member numbered, ordered by **sorted session name**.

**Known, deliberately not fixed:** `__tcz_snapshot`/`__tcz_overview` consult only the `@tmux_lives_name`
claim, never ownership — a hand-named session still renders its *project* in the chooser.

---

## The status tick and its cost

The status bar's `#(…)` job **is** the scheduler (no daemon): the `tick` verb every `status-interval` (15).

**`status-right` is MERGED, not assigned.** tmux-continuum schedules its autosave by *prepending*
`#(continuum_save.sh)` to `status-right`; a bare `set -g status-right` discarded it and silently killed
snapshotting. `__tcz_status_right_merge` keeps a foreign prefix and replaces only our own part. The
prefix is kept **only** if it is nothing but `#(…)` groups and whitespace — a looser "contains `#(`"
test would weld a user's decorated `#(uptime) %H:%M` on forever, and tmux's *default* status-right must
be dropped or we paint two clocks. Driven by a plain `run-shell`, which is **synchronous** in tmux 3.3a
(only `-b` backgrounds).

**An app's own `status-right`** (the Neurotto CLI's) hides the global one: the clock cap then shows our copy,
`@tmux_lives_right`. `@tmux_lives_state` (session, styled text) is an app's state, after the name.

`set -ga update-environment` is guarded per name with `show -gv` + `grep -qx` — **`show -gv` prints one
name per line**, so `-x` is exact and load-bearing (a substring match lets `LC_TERMINAL_VERSION` satisfy
the `LC_TERMINAL` check), and `&&` makes it **fail closed** (a bare `! tmux … | grep` misreads "absent").

**Two batching layers, both one snapshot per pass, flushed at the top of `__tcz_main`:**

- `__tcz_tmux_load` — four tmux calls per pass (`show -g`, `list-sessions -F`, `list-panes -a -F`, a
  lazily-loaded `list-clients -F`), taking the tick from **44 client spawns to 9** steady-state.
- `__tcz_ps_load` — one `ps` snapshot pair per pass, feeding all pid helpers.

⚠ **Both flush functions must use a GLOB, never a regex:** `string match -r` with a prefix pattern returns
the matched **substring**, so it erased only a variable literally named `__tcz_tmux_` and silently left every
real entry (shipped once in `__tcz_ps_flush`).

**Staleness rule:** a memoized read is stale the moment something in the same pass writes what it reads.
Flush **after the write**, not before each read — a flush-per-read-site rule is easy to omit and
impossible to notice missing. `@tmux_lives_display` deliberately stays **live** (not memoized):
`__tcz_tmux_flush` is a coarse glob whose blast radius would evict the pane/client memos too.

**Emission is deduped.** The tick emits OSC title/colour only when the value changed for that tty
(per-tty cache in `@tmux_lives_emit_<tty>_{title,color}`); discrete events force-emit.
`__tcz_set_claude_opt` dedups for the same reason: **any** bar redraw re-emits the cursor (the strobe, below).

⚠ `test "$x" = (__tcz_emit_get …)` **throws** when nothing is cached: capture into a variable, then quote it.

Details: `[[tick_tmux_call_batching]]`. A tick self-rate-limit was **DROPPED unbuilt** (user's call).

---

## ShellFish / iTerm2 integration

Detection reads the attaching client's process environ (`/proc/<pid>/environ` on Linux, `ps eww` on
macOS) via `__tcz_pid_environ`; `__tcz_client_terminal` maps a pid to `shellfish` / `iterm2` / `other`
from `LC_TERMINAL`.

- **ShellFish** gets the bar colour as an OSC written directly to `#{client_tty}` (only that tab sees
  it); **iTerm2** mirrors it via an OSC 6 tab-colour triplet.
- **Everything else** triggers `tmux source-file ~/.tmux-lives.conf` to re-apply the user's own settings
  so ShellFish's forced options don't leak.
- Tab title is `[<h>] <dir> [(C)]`, `<h>` the **first character** of the short hostname (the tab strip is
  the scarcest space in the UI); `(C)` when any pane runs claude.
- A tab that drops its colour with no re-attach (iOS suspend/resume, mosh reconnect) is caught by a
  **colour-only backstop** re-emit every `@tmux_lives_heal_interval` seconds (default 120).

**The cursor strobe — there are TWO, check which before acting.** The discriminator needs no tooling:

| | Fires when | Fix |
|---|---|---|
| #1 | **Any** redraw, so an idle pane strobes too | `set -g cursor-style block` — a steady style is invisible when re-emitted. tmux's `cstyle` feature re-emits the style on every redraw and ShellFish resets the cursor each time |
| #2 | **Only** inside an actively-working Claude pane | `terminal-features xterm*:sync` |

#2's mechanism: tmux picks synchronized-output support **per client, at attach, from its own terminal
identification, and never asks the client** (`tmux info`: `Sync: [missing]` for ShellFish, present for
Ghostty). Gated to **tmux ≥3.7** (3.3a never answers DECRQM, so it's immune); the probe uses `sort -V` (a
numeric compare gets 3.10 > 3.7 wrong). Universal `tmux_lives_sync_terminals`, fragment argv[18]; it and
`tmux_lives_cursor_style` are **`set -U`-only** (no `setup` setter — known wart).

⚠ **Three testing traps here** — see `[[shellfish_cursor_flicker]]`.

---

## Theme engine — where it actually stands

**v6 is wired and live in production code.** `__tmux_lives_render_fragment`
and `__tmux_lives_theme_roll` still call `__tmux_lives_theme_render` directly — the fragment runs at
setup/update time and must never let a cache miss break a live apply, and `theme_roll` samples a fresh
recipe per attempt so there is nothing to cache. `__tmux_lives_theme_apply_live`,
`__tmux_lives_theme_list`, and the picker (`__tcz_theme_picker`) instead call the file-cached front,
`__tmux_lives_theme_render_cached` (see "The render cache", below). The v5 engine is **deleted**;
only `__tmux_lives_theme_relationships` survives, because `__tmux_lives_migrate_v4`'s reset
branch still calls it.

A theme is now a **catalog scheme NAME resolving to a five-field recipe** (`mode Lspan peakC peakPos
arrangement`) via `__tmux_lives_theme_recipe`. **The recipe is the stored identity** — the name is a
label, never persisted as such.

```
tmux-lives setup theme <scheme>|list|off
```

**Catalog: 42 rows, 14 curated.** `__tmux_lives_theme_catalog_v6` is the complete 7-mode × 6-arrangement
grid — one tuned recipe per cell, curation only *removes*. `_v6_default` flags the 14 curated rows (two
arrangements per mode, all reachable cold); `_v6_rest` is the other 28, appended when expanded (no
header). `mono deep` is the one hand-placed row — kept for being the user's repeatedly-favourite palette,
not for being the most robust (bound-1 margin 0.0050 vs ≥0.0113 elsewhere).

**Migration (`__tmux_lives_migrate_v6`) resets to `mono deep`, preserving only the seed.** Idempotent, runs
on `fisher update`.

In the theme picker `z` **rolls the real recipe space** (session-local 12-entry history).

### The tie-break is structural, not a float comparison

`__tmux_lives_theme_rampidx` gives every role an **integer** ramp index; `constrain`'s swap compares
ramp-index distance, not lightness, so two roles can't silently exchange on a sub-0.005 perturbation.

### The v6 pipeline

Four pure stages, composed by `__tmux_lives_theme_render`:

1. **`__tmux_lives_theme_anchors`** — seed hue + harmony mode → 1–4 hue angles (the classical set); the
   seed is anchor one in every mode, why `analogous` uses offsets `0 -30 30`.
2. **`__tmux_lives_theme_ramp`** — seven `(L,C)` pairs, with lightness span/peak chroma/peak position as
   **independent** dimensions; the window is positioned so the seed's own L falls inside it.
3. **`__tmux_lives_theme_arrange`** — six named permutations of ramp position onto role, a **PURE
   PERMUTATION**. Anything that substitutes a colour belongs in `constrain`, not here.
4. **`__tmux_lives_theme_constrain`** — four stages in a **fixed, load-bearing order**: big-role lightness
   clamp → big-role chroma clamp → no-white → **text-contrast floor LAST** (legibility is correctness,
   and every earlier stage can move `bar` or `text`).

Roles: `bar sep tabs active windows cap text`. "Big three" = `bar`/`tabs`/`cap`.

### The three bounds

Reverse-engineered from palettes the user had already praised, then confirmed 7/7 by blind prediction
(`[[three_bounds_palette_rule]]`; hue placement is not a factor — see Standing decisions).

| | Bound | Enforced? |
|---|---|---|
| 1 | Peak chroma **0.105–0.180** | **No, and no clamp can** — a dark seed's gamut caps peak chroma near 0.082 regardless of the recipe; it's the catalog's job (above) |
| 2 | Big-three **mean** chroma ≤ **0.095** | Yes — scaled down together so the three keep their relative structure rather than flattening to one value |
| 3 | Big-three max lightness ≤ **0.70** | Yes — **but the clamp targets 0.695** (quantisation headroom against the chroma clamp that runs next). Do not tidy to 0.70 — `[[three_bounds_palette_rule]]` |

### OKLCH facts that make an assertion unsatisfiable if guessed

`peakC` is gamut-capped **hue-dependently** (0.26 at purple, 0.15 at green); hue families need a 25°
tolerance counted **circularly**; the text floor needs **two** stages; stage two does **not** preserve
chroma. Full numbers: `[[theme_engine_v6]]`.

### The render cache

`__tmux_lives_theme_render_cached` file-caches `__tmux_lives_theme_render`, keyed on **engine key +
seed** — one file per pair (`<cache dir>/<engine key>-<seed>.tsv`), one line per five-field recipe. The
engine key is a **cksum of the install file's own bytes** (`__tmux_lives_engine_key`), so the cache
self-invalidates the moment the theme engine's code changes — no version constant to bump by hand. Lives
at `tmux_lives_render_cache_dir` (seam), else `$XDG_CACHE_HOME/tmux-lives`, else `$HOME/.cache/tmux-lives`.
A miss renders, appends one line, and prunes stale-engine files. **Never fails a render over the cache**
— an unreadable engine key or an uncreatable directory falls straight back to the raw renderer.

## The picker (theme + session)

The theme picker and the switcher (the landing app in switch mode) are `display-popup` UIs drawn by
`functions/tmux-categorize.fish`.

**Geometry facts, measured — not guessed:**
- A popup **taller than the client does not clamp: it refuses to open** (`height too large`). That is
  why the theme picker uses `-w 52 -h 85%` and not a constant.
- **No tmux command resizes an open popup**; `stty size` **does** report a popup's own size
  (`$LINES`/`$COLUMNS` not exported); `-w/-h` percentages work and are exact, `-w '#{client_width}'`
  is rejected.
- `WIN = rows - STATIC` (`STATIC_IDLE 17` / `STATIC_EDIT 22`), gated on the **stricter** `STATIC_EDIT`
  (25 popup rows = 30 client rows) — an idle-only floor once admitted a 20-row popup that overflowed
  the instant `b` was pressed.
- Both re-read `stty size` every pass and full-repaint on a change (tmux 3.3a shrinks an open popup
  with a shrinking client and grows it back). Below its floor, or under 52 columns, the theme picker shows
  the too-small message: only Esc acts (it still reverts a preview). Both popup verbs run under a
  process-level `2>/dev/null` re-exec (`__tcz_quiet_exec`): fish's own errors bypass an in-process redirect.

**Performance — four layers, all measured (`[[popup_geometry_and_perf]]`):**
1. **Construction** cost is the **number of fish command substitutions** (a call inside `(…)` is 19× a
   plain call): the row/static/swatch builders are memoized behind **one** helper (`__tcz_thp_reload`),
   which also makes a bare-integer row cache key legal.
2. **Emission.** `__tcz_popup_emit` diffs against `__tcz_pe_prev` and emits only changed rows in a sync
   wrapper, full-painting only when forced or the row **count** differs (a win in a keypress burst, a
   small loss on isolated keys). The landing app and switcher paint through it too.
3. **Input.** One rule on every held-key path: **discard, one step per frame.** ⚠ `stty min 0 time 0`
   must be re-asserted **inside** every drain loop (readkey's CSI branch leaves the tty blocking), and
   the arrow poll must never escalate its timeout or autorepeat outpaces it and the picker stalls.
4. **Rendering.** Colour-decode is memoized per process and the gamut clamp no longer forks `seq`; the
   scheme list reads the render cache (above).

**tmux 3.3a DROPS app-sent DECSET 2026**, so the sync wrapper never reaches ShellFish there: it paints
progressively, and the symptom is *stuttering*, not a frozen screen.

**Seed editor:** `a` rebuilds the strips and stays; `⏎` applies the seed and leaves: both **local**, no tmux
option, no tab OSC; applying the seed is not adopting a scheme. Stale strips (derived from `$stripseed`) render
faint.

**Auto-apply was built, tried live and REJECTED** ("wayyyy too much"): `[[config_vs_adoption]]`.

---

## macOS

Runtime-only persistence (continuum autosave + first-access restore), `/proc`→`ps` detection.

**`pgrep` is the expensive primitive on macOS and `ps` the cheap one — the Linux intuition inverts.**
`/usr/bin/pgrep` delegates to the `sysmond` **root daemon**, walking every process *and thread* per call,
unseen from inside. `pgrep` is **absent from the file** — `[[macos_pgrep_sysmond]]`.

**On macOS a native-install claude pane's `pane_current_command` is its version (`2.1.270`)**. Detect claude
with `__tcz_pane_is_claude`, never a literal cmd match.

**Two settled dead ends — do not re-chase:**
- **`reattach-to-user-namespace` as `default-command` is a proven no-op** (macOS 26.5.2):
  `docs/macos-gui-namespace-findings.md`.
- `ps -ww` is free insurance, not a fix: `docs/2026-08-18-verification-pgrep-sysmond-fix-on-macos.md`.

---

## Standing decisions — do not reopen

- **NO WHITE is a hard exclusion** (settled 2026-08-25, ban → prior → **ban**) — the user named the bias
  themselves and chose it anyway. Do not re-offer white "where it fits".
- **Non-mono harmony schemes are rejected** (2026-09-21, "way too crazy") — do not re-offer radical range.
- **Muted is a style the user LIKES.** The defect was ever only **fixedness**, not dimness — raising the
  ceiling relocates the single destination and costs a style they want.
- **Hue placement is NOT what makes a palette work**, refuted three ways. Do not build another
  hue-placement rule.
- **Cohesion is a curve, not uniformity.** Forcing one hue family read as *less* cohesive — the liked
  palette's tiny `sep` separators carry its **highest chroma**, and flattening crushed it. **Never
  hand-assign a role colour** — always sample the ramp.
- **ShellFish's tab bar is the optimization target**, not the tmux status bar (`tabs` ≈ 1.8× `bar` by
  area) — every colour mockup renders a ShellFish and a cmux view; ShellFish decides, cmux may veto.
- **Colour/UI mockups must be a faithful facsimile of the real widget**, not abstract swatches.

---

## Traps that cost real time

**Environment**
- ⛔ **Every agent shell runs inside the user's LIVE tmux, so `TMUX` names his real server — and `TMUX`
  beats `TMUX_TMPDIR`.** Every ad-hoc tmux command in a probe names its socket (`-L name` / `-S path`);
  never a bare `kill-server`. A review agent killed the live server this way on 2026-09-29
  (`docs/2026-09-29-review-agent-killed-live-tmux-server.md`). Put this rule in every sub-agent prompt.
- **The agent Bash tool runs zsh.** A non-matching glob **aborts the whole command** (`rm -rf a/* b/*` can
  silently no-op) — use `find … -delete`. MULTIOS also leaks stdout into a stderr-only pipe count; wrap
  in `bash -c '…'`.
- **Never `find /` on this host** — two CIFS mounts park a whole-fs scan in uninterruptible D state.
- **The code-review-graph MCP indexes 0 files here** (no fish parser): the global "use the graph before
  Grep" rule does not apply in this repo.
- **When a subagent is editing a file, measure from `git show`, not the worktree** — a mid-edit
  measurement can be off by 100+ bytes and defer a real defect.

**fish** (see memory `[[fish_gotchas_that_lie]]` — these return a confidently *wrong* answer, not an error)
- `eval` returns status **0** on a parse error, and its `math` diagnostics **bypass in-process `2>`**.
- A variable is never word-split into command + args; a keyword arriving via expansion is rejected. There
  is **no** variable form of a seamed command — spell it out in both branches.
- **`printf --` is not an option terminator** — fish takes `--` as the format string and discards the
  rest, silently. See `[[fish_printf_dashdash]]`.
- Autoloaded functions **never reload** when their file changes (redefinition is **silent**); a
  **double-quoted** `"$x[(math …)]"` list index is an *error*, not an index (grep-guarded).
- A zero-output command substitution collapses the whole enclosing argument to an empty list, and
  `string match -r` with a prefix pattern returns the **matched substring**, not a boolean.

**tmux 3.3a** (see memory `[[tmux_target_quirks]]`)
- **A colon-less `-t` is read as a WINDOW target first**, so a bare name collides with window names (every
  Claude window is `claude`) and numbers; `=name` (no colon) misroutes too. The exact session form for
  option/window/pane/capture commands is `=name:` (`__tcz_session_target`, pure; `conf.d/tmux.fish` spells
  it inline). Session-typed commands (`has-session`, `rename-session`, `kill-session`, `switch-client`,
  `list-clients`) keep `=name`. A collision test must erase `TMUX`/`TMUX_PANE` and build in both creation
  orders, or it can pass by luck.
- An **unquoted `#hex`** option value is a tmux **comment** — the option silently goes empty and
  `source-file` still returns rc0.
- tmux **silently accepts an unknown `terminal-features` name**, and a `-L` test socket still loads
  `~/.tmux.conf` unless started `-f /dev/null`.

**Migrations** (see `[[theme_clobber_during_dev_is_fine]]`)
- **A migration that validates against its OWN version's vocabulary poisons every later version.** Guard
  each one first with `set -q <later-version-marker>; and return 0` — `__tmux_lives_migrate_v4` once ran
  unguarded before `_v6` and reset 36 of 42 v6 schemes on every `fisher update`. ⚠ An isolated call proves
  nothing about the chain: store a non-default recipe and run the migrations in
  `_tmux_lives_post_update`'s real order.
- **Standing rule: a version migration RESETS, it never preserves.** Keep the seed, erase retired
  universals, write the new default. No mapping logic.

**Testing** (see memory `[[sdd_assertion_discipline]]`)
- **A test whose command substitution calls an undefined function does not fail** — fish aborts the whole
  statement, nothing prints, and a suite with no pass counter still reports `ALL PASS`. **A guard can
  also be green by sampling luck** — perturb the sampling grid before trusting a bounds ratchet.
- **A vacuous assertion is the default failure mode here** — grep guards match COMMENTS too (describing a
  banned shape in prose has tripped its own guard twice), so bound every body-grep to a variable defined
  *above* it and pair it with a positive count. **Modifying a pre-existing guard is the highest-risk edit
  in the file** — a retarget can silently shrink its capture and print a false pass unconditionally.
- **A rendered-output fixture can't pin an invariant the engine itself hunts for and relocates** — assert
  the table from source (`awk`-extract the block), with a vacuity guard.
- **Never `git checkout` to revert a mutation** with uncommitted work — it reverts to HEAD. Restore from a
  file copy taken beforehand and prove byte-identity with `diff`.
- **A mutation battery proves the mutations you chose were caught, not that your assertions are awake** —
  and the recurring shape, confirmed ten times, is that **an invariant one stage establishes is not one a
  later stage is obliged to preserve.** A fixed order is necessary, not sufficient.

---

## Landing session

Spec: `docs/superpowers/specs/2026-09-26-landing-session-design.md`.
Every automatic entry (login, outside-tmux `picker`, new ShellFish tab) and every closing tab lands on a
per-tab `_landing-N` chooser (`general`, then `claude`: live sessions, then one `▸ inactive (N)` row).

- **Identity is the NAME**, never a session option: `__tcz_is_landing` (categorizer) and `__tmux_is_landing`
  (shell side) must agree; `__tcz_free_name <prefix> <taken…>` mints `gen-N` and `_landing-N`. **Kill
  switch** = universal `tmux_lives_landing` (only the literal `on` is on; unset = on), fragment argv[19],
  `setup landing on|off|status`; `off` must equal pre-landing behavior exactly.
- **Close path** = global `remain-on-exit on` + a `pane-died` hook → `session-close` (`__tcz_session_close`:
  land every client, then kill; shared with `close` and the app's `x`). Hook is `#{q:…}`-quoted with a
  `|| tmux kill-pane` fallback. ⚠ The handler resolves the session from the **pane id** (a tick can
  rename it mid-close); categorize never renames a session whose active pane is dead.
  **`detach-on-destroy off` is refuted** (MRU session first). `off` and teardown restore `remain-on-exit` and hooks.
- **Creation** — `__tcz_landing_new [client]` retries a lost name race; a failed switch kills only its own
  session, by id. Login/`picker` run `landing-new` then `exec tmux attach-session`; they and `close` go
  legacy on no name or **no managed fragment** (nothing would clean up). `picker -t` keeps take-over.
  `fisher update` respawns every live landing pane (`__tmux_lives_landing_respawn`).
- **Sweep** — the tick kills clientless `_landing-*` from the loaded memo (zero tmux calls when none);
  ⚠ it **spares any under 10 s old**: `landing-new` creates detached and the shell attaches later.
- **Excluded from** categorize/rename, snapshot+overview, both general-picks, `prune`, `clear`, tab titles
  and restore (a restored clientless landing is killed by name). `after-new-window`/`-split-window` hooks evict a
  window opened inside landing to a `gen-N` in `$HOME`.
- **App** — diff-painted (idle refresh: no write); live rows every 3 s (15 s once idle; seams
  `tmux_lives_landing_idle_after`/`_idle_refresh`), projects every 10th pass. `n` new shell, `d` detaches,
  `q`/Esc no-ops in landing mode. Held moves: no capture, `__tcz_pf_keep`
  reuses the last preview. **No work of its own may make a key wait:** the timed refresh is a background process
  (verb `landing-rows`, result file beside `projects.tsv`; an action drops it), the key reader takes all that is
  waiting and keeps the rest in `__tcz_rk_left` (drain and prompts read it too), and a paint runs no per-row `math`.
- **v4** — the category carries the layout: `general` (running folded in) first, `claude` live (overview order),
  then the fold rows (`__tcz_landing_fold_categories`): `inactive` stands for every idle project; the model's
  `--open` lists the recent ones by `<group>` plus `older`, `--all` everything (until the app restarts).
  Up/Down wrap, page keys stop. `__tcz_popup_list_row` draws a row;
  `__tcz_popup_list_lines` records `__tcz_pl_row/_line/_first`, memo-copied to `__tcz_pf_rrow/_rline/_rfirst`.
  Paint: top line, badge + legend, header line, frame, in the mode color (203/37).
  `landing switch <client> [--take]` = the switcher: no settle, Esc/actions
  close it, `x` on the current session lands the client.
- **v4.1** — `parked` = a live session, no claude, whose mark `@tmux_lives_claude_ran` (the project claude last
  ran in; one session per project has it; the categorizer's pass writes it) is the known project its active
  pane is in (`__tcz_landing_projects_at`, also the busy rule): after the claude rows, faint,
  `[exited]` (it gives way to the name), its project off the idle rows. Pointer =
  `__tcz_landing_frame_glyphs[5]` in the rail cell (tests read the list); the band (`__tcz_theme band`,
  `band-edge` at both ends) lies behind the text only. The pointer follows a session across a category change.
- **x** — live row: `__tcz_landing_confirm`, kill, pointer to a live neighbor. Gray row: `__tcz_landing_hide`
  (a fold row asks first). ⚠ An `x` within 1 s of the last `x` is ignored. `__tcz_lp_note` (`killed`/`hid`/`could not …`) replaces the legend until the
  next taken key; it is in the paint key.
- **Projects** — category = group (`__tcz_landing_groups`); 21+ days → `older` (seam
  `tmux_lives_landing_older_after`). A project needs an interactive transcript with a typed prompt and is dated
  by its last turn, never later than the file's mtime: one awk per changed directory, whole files by `getline`.
  ⚠ A directory written in the last 60 s keeps its cached row
  (seam `tmux_lives_project_settle`). `projects.tsv` v3: header + 4
  fields, cwd last; `projects-hidden.tsv` beside it (`folder`, `date`); `__tcz_read_file`/`__tcz_write_file`.
- **Input** — a key acts only alone: with more already pending it is typed-ahead or pasted text (ShellFish
  types `cd "<dir>"`⏎ into each new tab), drained to a 0.3 s gap unless a held move; CR LF is one ⏎. In a
  landing's first second (`settle`) a lone key waits 0.3 s, then acts; text without its ⏎ owes one, and an ⏎
  typed before the first paint is dropped. Tab and Space (search) bypass all of it.
- **Launch** (backtick) — `setup launch <command>` → `@tmux_lives_launch`; `__tcz_landing_launch` switches to the
  session named like its first word, first running the command outside tmux with no terminal (10 s at most). ⚠ It
  reaches the DEFAULT socket: a test or probe of it sets `TMUX_TMPDIR`.
- **Search** (Tab or Space, until he keeps one) — open = `__tcz_lp_find` is set; `__tcz_popup_readkey text` returns `+<char>`/`back`;
  `__tcz_landing_find` ranks the rows, `__tcz_lp_hits` are the matches (bold teal, redrawn over the memo, never
  rebuilt); the list is `--all` while it lasts, and Esc restores pointer and fold.

**Harness facts learned:**
- A `script` pty client needs `env SHELL=/bin/sh` (zsh mangles `=name`) and a long-lived silent stdin
  (`sleep N |`, or a FIFO held open read-write, whose writes are keystrokes: `__tcg_kbd_client`); a bare
  `script` forwards EOF as Ctrl-D and detaches within ~100 ms.
- `pane-died` is **window-scoped** (`show-hooks -gw`, not `-g`); `show-hooks` lists *unset* hook names, so
  assert on the `[N]` form. Test servers need `-f /dev/null` or the live fragment's hooks fire in them.

---

## Current state — 2026-12-20

Live on both: everything through `ab07eb5` (macwork by his word). Merged 12-20, awaiting `fisher update`: the
restore that survives a broken `last`, and arrow taps at 8 ms. Rocket restarts Sundays 03:30. **Open:** which
search key he keeps; whether opening a session restored after a restart continues its Claude. **Next:** the workspace-TUI sidebar (`[[landing-session]]`). ⛔ Vault on
hold since 12-08: the landing spec's vault copy is pending.

**Autostart needs a terminal and skips VS Code** (`__tmux_should_autostart`; why: `[[landing-session]]`).

### Theme work — ON HOLD since 2026-09-21/22

Target: the seed **verbatim** + its shades + greys (colour calls are Claude's); prototype
`artifacts/mockgen/v7proto.py`. Details and the open v7 question: `[[mono-first-not-radical]]`.

### Shipped — the rules they left behind

- **Legibility floors** — text 0.40 · active 0.32 · windows 0.26 · sep 0.15 · ✦ 0.15 against `bar`, in
  `__tmux_lives_theme_floor_role` (swap, then nudge; roles lock). ⚠ Do NOT prefer the dark nudge; the
  chroma cost is ACCEPTED — `[[three_bounds_palette_rule]]`.
- **Titles** — OSC **0** to every attached client; colour escapes stay terminal-gated
  (`[[iterm2_tab_titles]]`, `[[tmux_attach_hook_order]]`). A correct bar proves nothing about the title.

### Open

- **Login hardening pending** (a `has-session` guard before the attach `exec`); detach ends SSH: skip (12-01).
- Can-wait minors, iTerm2 real host, `close`'s help row, the rehearsal recipe: `[[landing-session]]`.

---

## Where the history lives

- **`docs/history/2026-09-02-claude-md-full-archive.md`** — the verbatim 231 KB `CLAUDE.md` as it stood
  before this prune. History, not guidance.
- **The memory store** (`~/.claude/projects/-home-bitsaver-workspace-tmux-lives/memory/`), indexed by
  `MEMORY.md` — the durable knowledge layer; **prefer adding depth there over growing this file.**
- **claude-mem:** history through **2026-06-17** is labelled `fish` — query `project: "fish"` too.
