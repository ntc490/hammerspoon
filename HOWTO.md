# HOWTO

`hyper` = ⌘⇧⌥⌃ · `alt` = ⌘⌥⌃

## Start

`alt-r` reloads. The window inventory takes ~3s to build; management stays
**off** until you press `hyper-1`. Nothing moves before that.

## The loop

| | |
|---|---|
| `hyper-1` | one window on stage |
| `hyper-2` | two, side by side |
| `hyper-j` / `hyper-k` | **cycle the active column only** — the other stays put |
| `hyper-n` / `hyper-p` | slide both columns along the strip |
| `hyper-h` / `hyper-l` | focus left / right column (scrolls at the edge) |
| `hyper-tab` | jump to any window |
| `hyper-0` | off — everything back where it was |

`alt-i` `alt-f` `alt-t` `alt-o` → kitty, Firefox, Teams, Obsidian. Press again
to cycle that app's windows. An app not yet in the strip joins it.

⌘-Tab works. Tabbing to a concealed window promotes it; tabbing to a floating
window leaves your layout alone.

## What's in the rotation

Only apps in `roster` (top of `init.lua`). Everything else **floats** — never
moved, never rotated. That's why Activity Monitor stays out of your cycle.

| | |
|---|---|
| `hyper-a` | add this window |
| `hyper-x` | drop this window |
| `hyper-space` | float / unfloat |
| `alt-a` | adopt everything visible (the old snapshot, on demand) |
| `alt-x` | clear membership |

Membership survives `hyper-0`, so toggling off and back on returns you to the
same working set.

## Size

| | |
|---|---|
| `hyper-r` | cycle width presets (wraps) |
| `hyper-,` / `hyper-.` | shrink / grow the managed region |
| `hyper-/` | reset |
| `hyper-f` | maximize the focused column, and back |

Presets are per-screen. The BenQ starts at 66% of the panel; the default screen
starts at 100%.

## When it misbehaves

- `hyper-d` — dumps strip, frames, membership and per-verb latency to the
  Hammerspoon console. Start here.
- `hyper-0` then `hyper-1` — rebuilds the stage from live state.
- `alt-r` — reload.
- Console warns `verb X took Nms (budget 50ms)` and names any slow app.

## Config

All in `init.lua`:

- `roster` — bundle IDs in the rotation. `hyper-d` prints bundle IDs.
- `screens` — per-display `viewRatio` and presets, keyed by UUID (`hyper-d`
  prints it).
- `maxPerApp` — default 3; extra windows of one app float.
- `stashBackend` — how concealed windows disappear:
  - `"hide"` (default) — app-level hide. Nothing renders behind the stage
    window, so a transparent terminal shows the wallpaper. ~37ms typical.
  - `"minimize"` — classic Dock. Usually instant, but ~1 press in 5 stalls
    ~290ms.
  - `"stack"` — fastest, but concealed windows sit behind the stage window and
    **show through transparency**. Only if all your windows are opaque.

## Dev

```
./tests/run.sh                      # 44 unit tests, no Hammerspoon needed
./tools/hs <<< 'return 1+1'         # run Lua in the live Hammerspoon
echo 'require("tools.bench").run()' | ./tools/hs   # window-API benchmark
```

`init.lua` enables `hs.allowAppleScript(true)` for `tools/hs`. Remove it when
you're done — while it's on, any local process can run Lua in Hammerspoon.

Design rationale and measurements: [DESIGN.md](DESIGN.md).
