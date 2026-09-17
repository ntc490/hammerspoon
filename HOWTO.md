# HOWTO

`hyper` = ⌃⌥⌘ · `shyper` = hyper + shift

## Start

`shyper-r` reloads. The window inventory takes ~3s to build; management stays
**off** until you press `hyper-1`. Nothing moves before that.

## The loop

| | |
|---|---|
| `hyper-1` | one window on stage |
| `hyper-2` | two, side by side |
| `hyper-j` / `hyper-k` | **cycle the active column only** — the other stays put |
| `hyper-h` / `hyper-l` | previous / next window (in 2-col: move between columns, scrolling at the edge) |
| `hyper-tab` | jump to any window |
| `hyper-0` | off — everything back where it was |

`hyper-i` `hyper-f` `hyper-t` `hyper-o` → kitty, Firefox, Teams, Obsidian. Press again
to cycle that app's windows. An app not yet in the strip joins it.

⌘-Tab works. Tabbing to a concealed window promotes it; tabbing to a floating
window leaves your layout alone.

## What's in the rotation

Only apps in `roster` (top of `init.lua`). Everything else **floats** — never
moved, never rotated. That's why Activity Monitor stays out of your cycle.

| | |
|---|---|
| `hyper-u` | **pop this window out of rotation / put it back** (U for unmanage) |
| `hyper-a` | add this window |
| `hyper-x` | drop this window (one-way; same as floating it) |
| `shyper-a` | adopt everything visible (the old snapshot, on demand) |
| `shyper-x` | clear membership |

Membership survives `hyper-0`, so toggling off and back on returns you to the
same working set.

### Parking a window in a corner

Focus it, press `hyper-u`, then drag and resize it wherever you like. It stays
on top and keeps focus when it pops out, so you can grab it straight away. A
floating window is never moved, resized, concealed or rotated — it just stays
there. `hyper-u` again puts it back in rotation.

This survives a config reload (the exclusion is remembered by window), but not
the app quitting — a new window is a new window. For something you *always*
want parked, put its bundle ID in `alwaysFloat` in `init.lua` instead.

If you want it gone rather than parked, minimize it after `hyper-u` and it
stays minimized: kitty restores its own minimized windows when its siblings are
touched, so the manager holds it down for you. Focus it again (Dock click, or
un-minimize it) and the hold is released immediately.

Note that pop-out dialogs (a Teams chat window, say) are `AXDialog` and are
ignored entirely — they already float and never join the rotation.

## Size

| | |
|---|---|
| `hyper-r` | cycle width presets (wraps) |
| `hyper-,` / `hyper-.` | shrink / grow the managed region |
| `hyper-/` | reset |
| `hyper-m` | maximize the focused column, and back |

Presets are per-screen. The BenQ starts at 66% of the panel; the default screen
starts at 100%.

## Putting a window somewhere

`hyper-w`, then one letter. Places the focused window and exits; `esc` or two
seconds of nothing cancels.

| | |
|---|---|
| `h` / `l` | left / right half |
| `k` / `j` | top / bottom half |
| `c` | centered — the same box a single managed column gets |
| `f` | full screen (minus padding) |
| `b` | bottom-right corner, at `cornerSize` — the Teams park |

These are the old `pushLeft`/`pushRight`/`pushFull` keys, back. They work
whether management is on or off. It is a leader key rather than a chord because
every letter the old config used for this — `h l j k x` — is now strip motion or
membership.

A placement **does not** take the window out of the rotation. On a managed
window the reconciler pulls it back to its column, by design: a placement key
should never quietly unmanage something. Press `hyper-u` first if you want it to
stick, which is also what you want for the Teams corner.

## When it misbehaves

- `hyper-d` — dumps strip, frames, membership, which windows are floating and
  why, filter health, and per-verb latency. Start here.
- `shyper-w` — **rebuild the window inventory.** See below.
- `hyper-0` then `hyper-1` — rebuilds the stage from live state.
- `shyper-r` — reload.
- Console warns `verb X took Nms (budget 50ms)` and names any slow app.

### "Nothing rotates and one app won't minimize"

`hs.window.filter` loses an app sometimes — reliably around dock/undock. Its
per-app watcher fails to attach and that app's windows drop out of the inventory
entirely: not floating, not excluded, **absent**. The strip shrinks to whatever
survived, and rotating a one-window strip does nothing.

The console shows it as:

```
ERROR:   LuaSkin: Unable to fetch NSRunningApplication for pid: 45714
Warning: wfilter: Firefox (0) is STILL not registered
```

After a screen change the manager checks for this and alerts
`wm: lost Firefox - shyper-w to rebuild`. `shyper-w` rebuilds the inventory
(~3s freeze, no config reload). `hyper-d` reports it too, as
`** FILTER LOST: <app>`.

It is a manual key on purpose: the rebuild blocks Hammerspoon for about three
seconds, which is not something to inflict on you mid-keystroke.

## Config

All in `init.lua`:

- `roster` — bundle IDs in the rotation. `hyper-d` prints bundle IDs.
- `screens` — per-display `viewRatio` and presets, keyed by UUID (`hyper-d`
  prints it).
- `cornerSize` — `{ w, h }` for `hyper-w b`. Pixels, or a fraction of the
  screen when ≤ 1. Capped at a fraction of whatever display it lands on, so a
  size tuned for the big monitor shrinks on the laptop instead of hanging off
  the edge.
- `maxPerApp` — default 3; extra windows of one app float. Note that with N
  windows of one app in the strip, N-1 sit minimized in the Dock (hiding is
  per-app, so siblings of an on-stage window must be minimized). Set it to 1 if
  you would rather have no Dock entries.
- `stashBackend` — how concealed windows disappear:
  - `"hide"` (default) — app-level hide. Nothing renders behind the stage
    window, so a transparent terminal shows the wallpaper. ~37ms typical.
  - `"minimize"` — classic Dock. Usually instant, but ~1 press in 5 stalls
    ~290ms.
  - `"stack"` — fastest, but concealed windows sit behind the stage window and
    **show through transparency**. Only if all your windows are opaque.

## Dock

The manager sizes windows to `screen:frame()`, which excludes whatever the Dock
reserves. With the Dock pinned visible that is ~85px off the bottom of every
window, so it is set to auto-hide (`defaults write com.apple.dock autohide
-bool true`). Turn it back with `-bool false` and `killall Dock`.

## Dev

```
./tests/run.sh                      # 59 unit tests, no Hammerspoon needed
./tools/hs <<< 'return 1+1'         # run Lua in the live Hammerspoon
echo 'require("tools.bench").run()' | ./tools/hs   # window-API benchmark
```

`init.lua` enables `hs.allowAppleScript(true)` for `tools/hs`. Remove it when
you're done — while it's on, any local process can run Lua in Hammerspoon.

Design rationale and measurements: [DESIGN.md](DESIGN.md).
