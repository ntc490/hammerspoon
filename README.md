# Nathan's Hammerspoon Config

A niri-style scrolling window manager for macOS. One or two windows on stage at
a time, everything else concealed in a strip you rotate through.

See [DESIGN.md](DESIGN.md) for the model, the measured performance constraints,
and why it works the way it does.

## Layout

```
init.lua       config + key bindings, nothing else
wm/            the window manager
  strip.lua      ordered window list + viewport   (pure, unit tested)
  layout.lua     screen -> view rect -> columns   (pure, unit tested)
  membership.lua roster: what's in the rotation
  reconcile.lua  keeps the model matched to reality
  stash.lua      how windows leave the stage (pluggable)
  apply.lua      window moves, with the async hazards handled
  config.lua     defaults + per-screen overrides
  log.lua        logging + latency budget warnings
tests/         unit tests -- ./tests/run.sh (plain lua, no Hammerspoon)
tools/bench.lua window-API cost benchmark
tools/hs       run Lua inside the running Hammerspoon from a shell
```

## Concepts

**The strip** is an ordered list of your working windows. A **viewport** of one
or two columns slides along it; whatever is outside the viewport is concealed
behind whatever is on stage.

**Membership** is declared, not snapshotted. The `roster` in `init.lua` lists
the apps that belong in your rotation; everything else **floats** — left where
it is, never moved, never rotated. So Activity Monitor and a file-save dialog
never end up in your cycle, and you never have to prune them out.

## Key bindings

`hyper` = ⌃⌥⌘ (window management and app jumps).
`shyper` = hyper + shift (variants, display, reload).

### Modes
| Key | Action |
|---|---|
| hyper-1 | single column |
| hyper-2 | two columns, side by side |
| hyper-0 / hyper-esc | management off; restore every window |

### Moving around
| Key | Action |
|---|---|
| hyper-h / hyper-l | previous / next window; in two-column mode moves focus between columns and scrolls at the edge |
| **hyper-j / hyper-k** | **cycle the active column only — the other column stays put** |
| shyper-h / shyper-l | move the focused window along the strip (reorder) |
| hyper-tab | jump to any window in the strip |

### Sizing
| Key | Action |
|---|---|
| hyper-r | cycle width presets (like niri's hyper-r) |
| hyper-, / hyper-. | shrink / grow the managed region |
| hyper-/ | reset width |
| hyper-m | maximize the focused column, and back |

### Membership
| Key | Action |
|---|---|
| hyper-a | add the focused window to the strip |
| shyper-a | adopt every visible window (the old snapshot, on demand) |
| hyper-x | remove the focused window from the strip |
| shyper-x | clear strip membership entirely |
| hyper-u | pop out of / back into rotation — stays on top and focused so you can drag it; floated windows are never moved, concealed or rotated, and stay put across reloads |

### Apps and misc
| Key | Action |
|---|---|
| hyper-i / hyper-f / hyper-t / hyper-o | kitty / Firefox / Teams / Obsidian |
| shyper-p | rotate display portrait / landscape |
| shyper-r | reload Hammerspoon |
| hyper-d | dump state + latency stats to the console |

Pressing an app key for something not in the strip adds it and brings it to the
active column. Pressing it repeatedly cycles that app's windows.

## Notes

Cmd-Tab is not fought. Focusing a concealed window promotes it into the active
column; focusing a *floating* window leaves your layout completely alone.

Concealed windows are hidden at the app level, so nothing renders behind the
window on stage — a transparent terminal shows your wallpaper, not another
window. `stashBackend` in `init.lua` trades that against latency; see
[DESIGN.md](DESIGN.md) §5 for the measurements.

`init.lua` currently enables `hs.allowAppleScript(true)` so benchmarks can be
driven from a shell. Remove that line when you no longer want it.
