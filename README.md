# tmux-park

Shelve a tmux window or a whole session to disk, then bring it back when you
want it. Parked things are invisible to [tmux-resurrect] and [tmux-continuum].
Sort of like tab groups in browsers.

## What park actually does

**Parking kills the processes. It does not suspend them.**

There is no way to freeze a running process and revive it later from a tmux
plugin, so park saves layout, working directories, window and pane names,
zoom, and which programs were running and then kills the window or session.

To prevent any close by accident, park refuses to touch busy panes without
confirmation (see `@park-confirm`) and hard-refuses a configurable list of
commands outright.

## Requirements

tmux 2.4 or newer, and bash.

`fzf` gives you a nicer picker when it's present but without it there's a plain
numbered fallback. `jq` is **not** required. tmux-resurrect is optional and if it's
installed park stays out of its way (see below), and if it isn't, park ignores
it entirely.

## Install

### Without a plugin manager

Clone it anywhere and add one line to your tmux config:

```tmux
run '~/.tmux/plugins/tmux-park/park.tmux'
```

Reload with `tmux source-file ~/.tmux.conf`

### With [TPM]

If using TPM, the usual line works:

```tmux
set -g @plugin 'you/tmux-park'
```

then `prefix + I` to install.

For a **local checkout that isn't published**, TPM can still load it. TPM
sources every `*.tmux` file in `~/.tmux/plugins/<name>/`, and only needs git for
`prefix + I`. Put (or symlink) the plugin there and declare it:

```sh
ln -s /path/to/tmux-park ~/.tmux/plugins/tmux-park
```

```tmux
set -g @plugin 'local/tmux-park'   # only the part after the last '/' matters
```

TPM maps that to `~/.tmux/plugins/tmux-park/` and sources it. Don't press
`prefix + I` for this one as it would try to clone a repo that doesn't exist
(harmless, but it reports a failure). `prefix + U` will likewise skip it.

Put the `@plugin` line with your others, above `run '~/.tmux/plugins/tpm/tpm'`.

## Key bindings

**Nothing is bound by default.**

This is my own keys config that works for me:

```tmux
set -g @park-menu-key    'P'   # prefix + P  -> menu (park window/session, browse, doctor)
set -g @park-list-key    'L'   # prefix + L  -> browse parked entries directly
# set -g @park-window-key  'W' # prefix + W  -> park current window, no menu
# set -g @park-session-key 'S' # prefix + S  -> park current session, no menu
```

## Usage

**Park something.** `prefix + P` opens a menu:
park this window
park this session
browse what's parked
run doctor

The window or session disappears and its processes are killed.

If any pane is doing something, anything that isn't an idle shell, you get a
confirmation screen listing exactly what will die, and you must type `YES`.
Panes running `ssh`, `psql`, `docker` and other potentially damaging are refused outright.

**Bring it back.** `prefix + P` → *browse parked*, or `prefix + L` if you bound
it. Pick an entry and press `enter`. A window returns to its original session
(recreated if it's gone); a session is recreated whole.

In the browser and menu, popup windows use Vim navigation bindings by default:

| key | action |
|---|---|
| `j` / `k` (or `ctrl-j`/`ctrl-k`, arrows) | move down / up |
| `g` / `G` | jump to first / last entry |
| `J` / `K` (or `ctrl-e`/`ctrl-y`) | scroll preview window |
| `i` (or `a`, `/`) | fuzzy find (type text to search) |
| `esc` | exit fuzzy find back to normal mode; cancel popup if in normal mode |
| `q` | cancel / close popup |
| `enter` | unpark |
| `ctrl-n` | unpark under a different session name |
| `ctrl-d` | delete the entry permanently |

The preview shows each window's panes, their directories, and the commands that
were running. A `!` marks a directory that no longer exists.

Entries stay on the shelf until you unpark or delete them indefinitely,
across reboots. Unparking removes the entry.

## Options

| Option | Default | Meaning |
|---|---|---|
| `@park-dir` | `${XDG_DATA_HOME:-$HOME/.local/share}/tmux/park` | where entries are stored |
| `@park-confirm` | `busy` | `busy` \| `always` \| `never` |
| `@park-safe-commands` | `zsh bash sh fish tmux dash ksh` | commands that don't count as busy |
| `@park-refuse-commands` | `ssh mosh sudo psql mysql docker vagrant` | refused outright unless forced |
| `@park-capture-pane-contents` | `on` | replay each pane's screen on unpark |
| `@park-capture-area` | `visible` | `visible` \| `full` \| `off` |
| `@park-restore-processes` | `on` | relaunch recorded programs on unpark |
| `@park-restore-timeout` | `6` | seconds to wait for a shell prompt first |
| `@park-install-resurrect-hook` | `on` | install the resurrect save filter |
| `@park-patch-resurrect-last` | `on` | update resurrect's save at park time |
| `@park-stale-days` | `90` | age at which `doctor` flags an entry |
| `@park-vim-mode` | `on` | `on` \| `off` — vim keys in popups (`j`/`k` move, `i` fuzzy find) |

Program restoration reuses your existing resurrect configuration —
`@resurrect-processes` and `@resurrect-default-processes`, including `:all:`,
`false`, `~substring` matching, and `name->replacement` strategies so it
behaves the same way resurrect is set to do.

## How it stays out of resurrect's way

Resurrect saves every session on the server via `list-panes -a` and has no
exclusion mechanism, so park removes parked records from resurrect's save files
in two places:

1. **On every save.** Park installs `@resurrect-hook-post-save-layout`, which
   resurrect runs after the save file is written but *before* it decides whether
   to publish it. This covers manual saves and continuum's timer-driven ones
   alike. It also closes a race that nothing else can: a continuum save that
   began before your park and finished after it would otherwise write the parked
   window straight back into `last`.

2. **At park time**, so the current save reflects reality immediately, by
   filtering `last` and swapping the symlink with an atomic rename.

A record is only ever dropped when it matches a parked entry **and** no window
with that session and index currently exists — so a parked entry whose names
collide with a live window can never cause that window to be dropped. If
filtering would empty a save file, the original is left untouched.

Park **never invokes resurrect's `save.sh`**. Resurrect stamps its save filename
to the second and truncates-then-compares, so two saves within the same second
delete the file `last` points at, leaving a dangling symlink and no restore
state at all. `doctor` detects and repairs that, whatever caused it.

An existing hook set by you or another plugin is preserved and chained, with its
arguments intact, not clobbered. If resurrect isn't installed, park works
standalone and the hook logic is a no-op.

## Diagnostics

```sh
scripts/doctor.sh            # report stale/foreign entries, missing dirs, hook status
scripts/doctor.sh --repair   # fix a dangling resurrect symlink, reclaim interrupted ops
```

Every operation is logged to `$@park-dir/park.log`.

## Design notes

- Killing the process is the last thing that happens. State is written to a staging
  directory, re-read and verified, synced, and atomically moved into the store.
  So hopefully any failure still leaves your window running.
- Window names, pane titles, and directories never enter a tmux command string.
  `run-shell` and `display-menu` expand their arguments as tmux *formats*, and
  `pane_title` can be set by any application, including a remote host over ssh,
  so a window named `#(...)` would otherwise be a code execution path.
- Manifests are tab-delimited with base64 free-text fields and each guarded by a
  leading `:`. Tab is IFS whitespace, so an empty field would otherwise collapse
  and shift every field after it.
- Concurrency is handled by rename not lock files (macOS has no `flock`).
- Restore is self-contained: it reads resurrect's *options* for consistency but
  never sources its internals.

## Limitations

- Grouped sessions and windows linked into more than one session are refused as
  they can't be represented faithfully, and killing them would affect sessions
  you didn't ask to park.
- Parking a session's only window is refused just park the session instead.
- A saved layout that doesn't fit the current terminal falls back to `tiled`
  with a warning.
- If a pane's directory is gone, unpark falls back to the nearest existing
  parent and skips that pane's program rather than launching it somewhere wrong.
- Entries parked on another host restore layout and directories but don't
  relaunch programs.

[tmux-resurrect]: https://github.com/tmux-plugins/tmux-resurrect
[tmux-continuum]: https://github.com/tmux-plugins/tmux-continuum
[TPM]: https://github.com/tmux-plugins/tpm
