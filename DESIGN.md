# Plan: a niri-style window manager for Hammerspoon

Status: proposal, not implemented. Written 2026-09-14 against `init.lua` @ 03aa08d.

## 1. What's there now, and why it drifts

The current config keeps a hand-maintained mirror of macOS window state in three
globals — `state`, `savedWindows`, `workingWindowSet` — and mutates that mirror
only from its own hotkeys. Every path that changes windows *without* going
through a hotkey (⌘-Tab, Dock click, clicking a window, an app opening a new
window, a window closing, plugging in a monitor) desynchronizes the mirror, and
nothing ever puts it back. That's the root cause of the bug you remember; the
individual glitches below are downstream of it.

Concrete defects found while reading:

| Line | Defect |
|---|---|
| 121, 124 | `FOCUSED` is never defined. `state == FOCUSED` is `state == nil` → always false, so `clearWorkspace` never early-returns and `state` is set to `nil`. The whole mode guard is dead. |
| 129-133 | Because of the above, every `focusSingle` appends to `savedWindows` again. Press it three times and you have three stale copies of your layout; `restoreWorkspace` replays all of them. |
| 310-318 | `focusDouble` is non-functional: `focusedWindow2` is always `nil`, the right-hand window is never chosen, `frameR` is computed and discarded. |
| 357 | `if isWideScreen then` tests the *function object*, which is always truthy. `pushFull` always takes the ultrawide branch, including on the laptop. |
| 194, 212, 344 | Frame math uses `screenFrame.w` without adding `screenFrame.x`. Correct on the primary display, wrong on any secondary display (windows land on the wrong screen or off-center). |
| 22, 29 | `isWideScreen()` runs once at load and scans *all* screens, so it never reacts to docking and can be decided by a display you aren't using. **Measured: the BenQ reports `frame()` as 3840×2135, so the `f.w > 2560` test does fire** — an earlier draft of this document guessed HiDPI scaling would report ~1920 and it was wrong. The real defects here are the one-shot evaluation and classifying by size instead of identity. |
| 420 | `w:role()` in the dump hotkey is called on a `{win=...}` table → runtime error every time you dump the working set. |
| 97-118 | `swapWindowWithRegistryId` appends then `table.remove`s, so ring order churns unpredictably; the rotation order is not stable. |
| 51-63 | `isVisible` doesn't check `isMinimized()` or `isStandard()`, and tests `f.w == 0` twice. Sheets, palettes and popovers get managed. |
| 302, 303 | `success` and `focusWindows` are accidental globals; `focusWindows` is written and never read. |
| 219-295 | `getLargestWindow` / `centerFocusedWindow2` are dead code — nothing binds them. `focusOther()` is empty but bound to ⌘⌥⌃-O. |
| — | Windows are stored as live `hs.window` userdata with no revalidation, so entries go stale when an app quits and later `:setFrame()` calls silently do nothing. Note this is a *staleness* bug, not a performance one — holding userdata turns out to be the fast path (§10), so the fix is revalidation, not re-resolution. |
| README | Documents hyper-w/p/o/l bindings that don't exist in `init.lua`. |

## 2. The one design change that matters

**Stop mirroring window state. Derive it, and reconcile continuously.**

The manager owns an *ordering* and an *intent* (how many columns, how wide).
It does not own "which windows are minimized" — macOS owns that, and macOS will
change it behind your back. So:

- The persistent model is a **stable ordered list of windows** per workspace,
  plus a viewport offset. Nothing else. Entries hold live `hs.window` userdata
  keyed by id — re-resolving an id costs 37 ms (§10), so the objects are held and
  revalidated against the window filter's cache, never looked up on demand.
- Everything else (is it minimized? where is it? does it still exist?) is
  *observed* rather than assumed — but observation goes through an
  event-maintained cache, never a fresh fan-out query. See §10; the distinction
  between "cached" and "authoritative" is what makes this different from the
  current design, not the absence of caching.
- A **reconciler** runs before every command *and* on every relevant
  `hs.window.filter` event, and re-establishes a small set of invariants.

The payoff: ⌘-Tab stops being a bug and becomes a feature. You ⌘-Tab to a
stashed app, macOS un-minimizes it, the reconciler notices "there are 2 windows
on stage but the layout says 1", and resolves it by the documented rule —
*the newly focused window takes the active column, the previous occupant goes
back to the stash*. Which is exactly what you wanted the hotkey to do anyway.

### Invariants

1. Every ID in the ring resolves to a live, standard, non-fullscreen window on this workspace.
2. Exactly `cols` ring entries are on stage (visible, framed to their column); every other ring entry is stashed.
3. The focused window is one of the on-stage windows (unless it's marked floating).
4. Every stage window's frame equals its computed column rect, within tolerance.

### Reconciliation rules

| Observation | Action |
|---|---|
| Ring entry no longer resolves | Drop it. If it was on stage, pull the next ring entry into the empty column. |
| A new **roster** window appears **and takes focus** | Adopt into the ring after the active column, promote it, stash the previous occupant. Same rule as the ⌘-Tab row below. |
| A new **roster** window appears **without taking focus** | Adopt into the ring after the active column, but leave it stashed. Your stage is not disturbed. |
| A new **non-roster** window appears | Float it. Not adopted, not framed, not stashed, never in rotation (§4). |
| A stashed ring window becomes visible (⌘-Tab, Dock click) | Promote to active column; demote the previous occupant to stash. Ring order unchanged. |
| A **floating** window takes focus (⌘-Tab to Activity Monitor) | Do nothing. It comes forward over the stage; the stage is not rearranged and nothing is stashed. |
| An on-stage window gets minimized externally | Stash it in the model too; pull the next ring entry into the column. |
| More than `cols` windows on stage | Keep the `cols` most recently focused; stash the rest. |
| An on-stage window is moved/resized by hand | Mark it floating and stop managing it (undo with hyper-u). Prevents fighting the user. |
| Screen layout changed | Rebuild per-screen workspaces; re-home windows to the screen they're actually on; recompute all frames. |

Three implementation details that make this robust:

- **Per-window touch timestamps, not a global mute flag.** After the manager
  moves or (un)minimizes a window, record `lastTouched[id] = now`. Events for
  that window inside ~400ms are ignored. A global "I'm busy" flag drops
  legitimate interleaved events; per-window doesn't.
- **Focus, not existence, is the promotion trigger.** `windowCreated` fires for
  windows that never come forward. Gate promotion on the window actually being
  frontmost (check `hs.window.frontmostWindow()` at reconcile time rather than
  trusting event order), so a background app popping a window can't steal the stage.
- **Coalesce.** Events arrive in bursts. Schedule reconcile via a single
  `hs.timer.doAfter(0.12)` that's reset on each event, so a burst produces one pass.

## 3. Layout model (borrowed from niri)

One workspace = one **strip** of columns. A **viewport** of 1 or 2 columns
slides along the strip; everything outside the viewport is stashed.

```
strip:   [kitty] [firefox] [teams] [obsidian] [slack]
                    └────── viewport (cols=2) ──────┘
                          on stage      stashed:  kitty, obsidian, slack
```

Geometry is computed in three nested steps, which cleanly separates the two
different "width" knobs you use:

1. **Screen frame** — `screen:frame()` (already excludes menu bar/Dock).
2. **View rect** — the managed region, `viewRatio` of the screen width,
   horizontally centered. This is your ultrawide "don't span the whole BenQ"
   setting. Per-screen, persisted. On the laptop it's 1.0.
3. **Column rects** — the view rect split among `cols` columns by
   `widths = {…}` fractions, minus `outerPadding` at the view edges and
   `innerPadding` between columns.

Modes are just `cols`:

- `cols = 1` — single focused app, centered. Your current "focus mode".
- `cols = 2` — side by side. Width split is adjustable; the focused column's
  preset drives it and the other takes the remainder.
- `off` — manager releases everything, restores saved frames, unminimizes the ring.

### The thing you specifically asked for

> *rotate whatever the currently selected app is, but keep the side-by-side view*

Two distinct motions, two distinct keys:

- **Cycle the active column** (`hyper-j` / `hyper-k`): the focused column swaps
  its occupant with the next/previous stashed window in the strip. The other
  column doesn't move. This is the one you described.
- **Scroll the viewport** (`hyper-h` / `hyper-l` past the edge): the whole
  2-wide window slides one position along the strip — the left window falls off,
  the right shifts left, a new one arrives. This is niri's `focus-column-right`.
  It shares the `h`/`l` keys rather than having its own pair: with one column
  every navigation motion collapses to "next window", so separate scroll keys
  were six keys doing one job. `wm.scroll()` remains in the API, unbound.

Plus **pinning** (`hyper-.`): mark a column pinned and viewport scrolling skips
over it, so you can keep a reference doc on the right while everything rotates
on the left.

### Width presets

`hyper-r` cycles the focused column's width through a preset list; `hyper-shift-r`
cycles backwards. Presets are per-screen-class, like niri's `preset-column-widths`:

- laptop, `cols=1`: `{1.0, 0.75, 0.6}`
- BenQ, `cols=1`: `{0.66, 0.5, 0.4, 1.0}`
- either, `cols=2`: `{0.5, 0.62, 0.38}` (focused column's share; other gets the rest)

This replaces `centerPadding` and the ±25px nudge keys entirely — same effect,
one key, no drift into weird states.

## 4. Membership: what's actually in the rotation

Your old model defined membership as *"whatever was visible when I switched
management on."* That has one real virtue — seeding the set takes one keystroke
— and two problems: it's implicit (you can't see or edit what got captured), and
it's frozen (changing your mind means toggling off and back on, losing the
layout). An earlier draft of this document was worse: it auto-adopted every
window that took focus, so a single glance at Activity Monitor would put it in
your rotation permanently.

The fix is to separate **three states** that the old config conflated, and to
make membership *declared* rather than *snapshotted*.

| State | Meaning | Rotates? | Gets framed? | Gets stashed? |
|---|---|---|---|---|
| **Managed** | in the strip — your working set | yes | yes | yes |
| **Floating** | known, deliberately not managed | no | no | **never** |
| **Ignored** | never considered at all | no | no | no |

"Stashed" is a sub-state of *managed*, not a fourth category — a stashed window
is one of your working apps that currently isn't on stage.

### The roster

Config declares a **roster**: the bundle IDs that are your working set. These
auto-adopt into the strip when they appear. Everything else floats — left
exactly where it is, never minimized, never in rotation.

```lua
roster = {
   "net.kovidgoyal.kitty",
   "org.mozilla.firefox",
   "com.microsoft.teams2",
   "md.obsidian",
}
```

This directly answers *"I typically have a set of focused apps that's a subset
of what's open."* It's **stable across sessions** — declared once, not
re-captured every time you enable focus mode — so Activity Monitor, Clockify,
System Settings, a file-save dialog and a scratch Finder window stay out of your
rotation permanently, without pruning.

Two refinements worth having:

- **`maxPerApp`** (default 3). Firefox with 11 windows open shouldn't contribute
  11 strip entries. Beyond the cap, additional windows of that app float.
- **An LRU cap on strip length** (default off). A safety valve if the strip
  still grows past comfort; least-recently-focused entries drop to floating and
  stay reachable through the chooser.

### Ad-hoc membership, because a roster is never quite right

The roster is the default, not a cage. Four gestures override it:

| Key | Action |
|---|---|
| `hyper-a` | add the focused window to the strip, roster or not — for today's odd app |
| `hyper-x` | remove the focused window from the strip; it floats where it stands |
| `hyper-u` | toggle floating for a managed window (keeps it on screen, out of rotation) |
| `hyper-⇧a` | **adopt every visible window** into the strip — your old behavior, on demand |

That last one is deliberate. You said you don't love the snapshot methodology,
and it shouldn't be *the* mechanism — but as an explicit one-shot seeding
command it's genuinely useful, and it costs nothing to keep now that it's a
command you invoke rather than an implicit side effect of switching modes.

**Pressing an app hotkey counts as a statement of intent.** `⌘⌥⌃-i` on a kitty
window that isn't in the strip adds it and brings it to the active column. So
the strip also grows naturally through normal use, without a separate gesture
and without adopting things you merely glanced at.

### Master switch

`hyper-0` / `hyper-esc` still turns management off entirely — restore every
saved frame, unminimize the whole strip, stop reacting to events. Strip
membership **survives** the toggle (persisted in `hs.settings`), so flipping
management off to deal with something and back on again returns you to the same
working set rather than re-snapshotting whatever happened to be visible. That's
the specific thing that made the old mode awkward to re-enter.

`hyper-⇧x` clears strip membership outright, for when you genuinely want to
start over.

### Visibility

Membership you can't see is membership you can't trust — the core complaint
about the old snapshot. So the menubar indicator shows strip length and position
(`◧ 2/5`), and `hyper-tab` opens an `hs.chooser` listing the strip in order,
marking each entry managed / stashed / floating, with the same view offering
add and remove. The debug dump (`hyper-d`) prints all three states.

## 5. Stashing: how windows leave the stage

The hardest trade-off in the whole design, and it is **visual correctness vs
latency**. Settled by measurement, then re-settled once transparency entered the
requirements.

### The constraint that decides it

A transparent terminal shows whatever is behind it. If concealed windows are
merely stacked behind the stage window, they show through — and the carefully
curated wallpaper does not. So a concealed window must genuinely **not render**,
which rules out anything that merely reorders or repositions windows.

### Measured primitives (key-repeat conditions)

| primitive | cost |
|---|---|
| `minimize()` | 0.4 ms |
| **`unminimize()`** | **183 ms** — Dock animation blocks the AX call |
| `app:hide()` | 1–3.5 ms |
| `app:unhide()` | 38–42 ms |
| `raise()` | 6.2 ms |
| off-screen `setFrame` | **refused** — macOS clamps, leaving a ~40px sliver |

The Dock minimize effect is already set to `scale` (the faster of the two), so
183 ms is the *best* case for unminimize, not the worst.

Re-measured in isolation on 2026-09-16 — one call, 0.7 s of settle either side —
`unminimize()` blocks **0.5 ms**, not 183 ms, and `app:unhide()` 1.6 ms rather
than 38–42 ms. Both numbers are real: the 183 ms is what you pay when the Dock
animation from the *previous* press is still in flight, which is exactly the
key-repeat case this table is about. Worth stating explicitly, because measuring
the primitive alone makes every backend look free.

### The three backends, same strip, 18 rotations each

Measured on one strip of 3 kitty windows + 2 single-window apps:

| backend | p50 | p90 | max | over 50ms | transparency-safe |
|---|---|---|---|---|---|
| **`hide`** (default) | 36.5 ms | 165.9 ms | 198 ms | 6/18 | **yes** |
| `stack` | 7.1 ms | 60.8 ms | 167 ms | 2/18 | **no** |
| `minimize` | 3.9 ms | 264.7 ms | 294 ms | 4/18 | yes |

- **`hide`** — `app:hide()` for apps with no window on stage; falls back to
  minimizing siblings of an on-stage window, since hide is per-app. Consistent,
  with the lowest tail of the two transparency-safe options.
- **`stack`** — fastest, and wrong here: concealed windows sit directly behind
  the stage window and show through anything transparent.
- **`minimize`** — usually instant, but roughly one press in five stalls for
  ~290 ms. A "mostly smooth with occasional freeze" profile.

`hide`'s tail comes **entirely from same-app siblings**: three kitty windows in
one strip means two of every five rotations must use minimize. A strip of
single-window apps rotates at a consistent ~40 ms.

### Where the Dock entries come from

`app:hide()` is per-app, so a window whose app still has something on stage
cannot be hidden — it has to be minimized, and a minimized window appears in the
Dock. With N windows of one app in the strip, **N-1 of them sit in the Dock**.
They are not new windows; they are your own windows, concealed. Rotating to one
restores it.

That is inherent to per-app hiding, and the lever is `maxPerApp`. At `1`, only
one window per app is in rotation and concealing it is always a clean
`app:hide()` with no Dock entry — at the cost that the app's other windows float
(visible, unmanaged) instead.

Two leaks made this much worse than it needed to be, both fixed:

- **Hiding an app did not clear its already-minimized siblings.** A sibling
  minimized while the app was on stage stayed in the Dock after the whole app
  was hidden. The backend now un-minimizes an app's windows before hiding it, so
  "hidden" is the single concealment state for a fully off-stage app.
- **Nothing restored a window we concealed once it stopped being managed.**
  Windows dropped past `maxPerApp`, excluded with `hyper-x`, or orphaned when a
  strip was rebuilt stayed minimized with nothing left to restore them —
  accumulating in the Dock indefinitely. The reconciler now enforces: *never
  leave a window concealed that we no longer manage*, and `disable()` sweeps the
  same set.

Verified: 14 rotations with no growth in minimized windows, and everything we
concealed comes back on `disable()`.

**Window creation is now logged unconditionally** (app, title, whether
management was on, strip size). A window appearing on its own is the symptom of
a whole class of bug, and a timestamped record beats trying to reproduce it.

### One correctness trap in `hide`

`app:hide()` hides *every* window of an app, including ones deliberately
floated. The backend therefore treats an app as off-limits if it has a window on
stage **or** any floating window, and minimizes the siblings instead. Without
that, floating a window would make it vanish the moment its app's other windows
were concealed.

### Rejected

| Option | Why not |
|---|---|
| Move off-screen | macOS clamps to keep ~40px on screen — and that sliver lands exactly where the wallpaper shows. Verified, not assumed. |
| Shrink concealed windows tiny | Terminals reflow their grid on resize; destructive to scrollback and layout. |
| Window alpha = 0 | No usable AX attribute. |
| `hs.spaces.moveWindowToSpace` | Re-opened and built in 2026-09-16; see below. Still rejected, but not for the reason first recorded here. |

### Re-opened: the spaces backend, measured properly (2026-09-16)

The line above used to read "0.3s per operation — no better than minimize". That
number does not reproduce, so the backend was actually built (`stashBackend =
"spaces"`) and measured. The structural case for it is real: moving a window to
another space is the only genuinely **per-window** concealment, and every
complication in `hide` comes from being per-*app* — the `protectedApps` dance,
siblings that must be minimized instead of hidden, and the N-1 Dock entries that
leaves behind.

Four things had to be true for it to work at all. All four are, verified:

| | |
|---|---|
| `moveWindowToSpace` main-thread block | **2.6–3.1 ms**, 5/5 moves landed |
| the window filter still sees a window on another space | **yes** — otherwise reconcile would drop it from the strip and strand it |
| `frame` / `isMinimized` readable across spaces | **yes** |
| `setFrame` on a window parked on another space | **works** — so the pre-frame-while-concealed trick from §11 applies here too |

And then it lost anyway. Same strip (3 kitty windows), same session, 12
rotations each:

| backend | p50 | p90 | max | over 50ms |
|---|---|---|---|---|
| `hide` | **13.4 ms** | 337.1 ms | 369.5 ms | 2/12 |
| `spaces` | 32.3 ms | **249.1 ms** | **274.0 ms** | 3/12 |

A 3 ms primitive did **not** produce a 3 ms backend. Whatever the cost is, it is
not in `moveWindowToSpace` — it is in the surrounding space bookkeeping, and it
puts p50 nearly 2.5× worse than `hide` for a marginally shorter tail. So the old
conclusion stands even though the old number was wrong, which is its own lesson:
a rejected option recorded with a number but no method is worth re-testing.

(Both tails here are far worse than the 165.9 ms in the table above. That run
had 3 kitty windows + 2 single-window apps; this one is three windows of *one*
app, which is precisely the same-app-sibling case §5 identifies as where `hide`'s
tail comes from. Not a regression — a worse strip.)

**The finding that actually settles it.** After `disable()` *and* an explicit
sweep, **3 windows were still parked on the stash space** — the teardown
reported bringing 1 home. They were only recovered by removing the space by
hand. So the restore path is not reliable, and the failure mode is a window
stranded on a desktop the manager no longer knows about, where you will not
think to look for it. `hide` and `minimize` fail visibly, into the Dock; this
fails invisibly.

The backend is left in the tree, opt-in and marked experimental, because the
measurements above are worth keeping executable. It should not be used.

Switching is one config line: `stashBackend = "hide" | "stack" | "minimize"`.
The pluggable interface earned its keep — this question got re-opened twice.

## 6. Answering `ideas.txt`: "what to do about spaces?"

Key each workspace by `screenUUID .. ":" .. spaceID`. Subscribe to
`hs.spaces.watcher` and swap the active workspace on space change. Windows are
only ever adopted from the current space (`hs.window.filter.defaultCurrentSpace`).

Phase 1 can ignore spaces entirely (single-space assumption) as long as the key
is structured for it from day one — retrofitting the key later is the expensive
part, using it is cheap.

## 7. Multi-screen

Each screen gets its own independent strip and its own `viewRatio` / preset list,
keyed by `screen:getUUID()` and persisted in `hs.settings`. Rotation and
resizing act on the strip of the screen holding the focused window. A screen
watcher (`hs.screen.watcher.newWithActiveScreen`) triggers a full reconcile on
dock/undock, and `viewRatio` is looked up per-screen instead of from a global
`wideDisplay` computed once at load.

Add `hyper-[` / `hyper-]` to throw the focused window to the screen west/east,
removing it from one strip and inserting it into the other's active column.

Note on ultrawide detection: classify by **identity, not size**. The BenQ's
UUID is `56A96CFC-...`, and the config keys per-screen settings off
`screen:getUUID()` so docking, rotation and resolution changes can't silently
change which branch runs. (Guessing from `frame().w` happens to work here, but
it is the kind of thing that breaks when a display is rotated or scaled.)

## 8. Proposed keymap

Two tiers. `hyper` is **⌃⌥⌘**; adding shift gives the variant tier. App jumps
stay exactly where the original config had them, so that muscle memory survives.

**Tier A — `hyper` (⌃⌥⌘): window management verbs and app jumps**

| Key | Action |
|---|---|
| `1` / `2` | cols = 1 / cols = 2 (adopting the focused window into the active column) |
| `0` or `esc` | manager off — restore all saved frames, unminimize the strip |
| `h` / `l` | move focus to the column left / right; at the edge, scroll the viewport |
| `⇧h` / `⇧l` | move the focused window left / right *within the strip* (reorder) |
| `j` / `k` | cycle the **active column** to the next / previous stashed window |
| `r` / `⇧r` | cycle focused column width preset forward / back |
| `,` / `.` | shrink / grow the **view rect** (the ultrawide centering); `⇧,`/`⇧.` reset |
| `m` | maximize the focused column to the full view rect (toggle) — `m`, so `f` stays Firefox |
| `u` | pop the focused window out of the rotation, or put it back. It stays raised and focused so it can be dragged immediately |
| `a` / `⇧a` | add focused window to the strip / adopt **all** visible windows (§4) |
| `x` / `⇧x` | remove focused window from the strip / clear strip membership entirely |
| `tab` | `hs.chooser` over the strip — fuzzy jump to any window |
| `d` | dump state to console (ring, viewport, frames, screen classification) |
| `p` | portrait / landscape rotate (unchanged) |

**Tier B — `shyper` (⌃⌥⌘⇧): variants, display, reload**

`h`/`l` reorder the strip, `a` adopts every visible window, `x` clears
membership, `p` rotates the display, `r` reloads — which puts reload back on
⌃⌥⌘⇧-R exactly where the original config had it.

**App jumps live on tier A**: `i` kitty, `f` firefox, `t` teams, `o` obsidian. New behavior: if the
app has a window in the strip, scroll/swap it into the active column; if not,
launch it and adopt it into the active column. Repeated presses cycle through
that app's windows.

`hyper-r` is the width preset, matching your niri key; reload moves to
`shyper-r`.

Optional: `hyper-w` enters an `hs.hotkey.modal` where bare `h/j/k/l/r/n` work
until `esc` — better for repeated resize nudges than holding four modifiers.

## 9. File layout

`init.lua` becomes a config file and nothing else. The engine moves into a
`wm/` directory:

```
init.lua          -- config table + wm.start(config) + hotkey table
wm/init.lua       -- public verbs (the functions hotkeys call)
wm/config.lua     -- defaults, per-screen overrides, merge
wm/strip.lua      -- ordered window list + viewport; pure data, no hs calls
wm/membership.lua -- roster, managed/floating/ignored classification, persistence
wm/reconcile.lua  -- invariants, event subscriptions, coalescing
wm/layout.lua     -- screen -> view rect -> column rects; pure math
wm/stash.lua      -- pluggable stash backend
wm/apply.lua      -- setFrame with retry + tolerance, unminimize sequencing
wm/ui.lua         -- alerts, menubar indicator, chooser
wm/log.lua        -- hs.logger wrapper
```

`~/.hammerspoon/init.lua` is already a symlink into this repo; `wm/` needs one
more symlink (`ln -s ~/personal/hammerspoon/wm ~/.hammerspoon/wm`) for `require`
to resolve.

Keeping `strip.lua` and `layout.lua` free of `hs.*` calls means both are
unit-testable with plain `lua` from the command line — worth it, since the
off-by-`screenFrame.x` class of bug is exactly what a test catches.

## 10. Performance: measured, not assumed

**Baseline measured 2026-09-14** on the laptop, 9 GUI apps / 8 windows, via
`tools/bench.lua`. Three of these numbers changed the design; one of them
reversed it. Re-run the harness after every phase.

### Measured cost

| Call | Cost | Verdict |
|---|---|---|
| `screen:frame()` | 0.006 ms | free |
| `win:id()` on held userdata | 0.002 ms | free |
| `win:isMinimized()` / `:isStandard()` | 0.03 ms | free |
| `win:frame()` | 0.07 ms | free |
| `hs.window.focusedWindow()` | 0.11 ms | fine |
| `win:application():name()` | 0.18 ms | cache at adoption |
| `win:minimize()` / `:unminimize()` | **0.3 ms** | main thread barely blocks |
| `hs.window.visibleWindows()` | **16 ms** | banned from hot paths |
| `hs.window.allWindows()` | **34 ms** | banned |
| **`hs.window.get(id)`** | **37 ms** | **banned — see below** |
| `wf:getWindows()` *unsubscribed* | **3100 ms** | **trap — see below** |
| `wf:getWindows()` *subscribed* | **1.8 ms** | the supported path |
| filter `new` + `subscribe` | **3150 ms, once** | must be deferred off load |

Per-app AX reads were uniformly cheap — worst case Finder at 2.0 ms; Firefox,
Teams and kitty all under 0.6 ms. **Slow individual apps are not the problem
here. Fan-out APIs are.**

### The three findings that changed the plan

**1. `hs.window.get(id)` costs 37 ms, so "store IDs, resolve lazily" is wrong.**
It is implemented on top of `allWindows()`. An earlier draft of this document
proposed exactly that, on the theory that holding `hs.window` userdata was
fragile. Measured, it is ~10× *slower than the code it was meant to replace*:
resolving an 8-window strip cost 224 ms, and even a 2-window dirty set cost
52 ms — the whole latency budget spent before doing any work.

So: **hold `hs.window` userdata directly**, indexed by id, sourced from the
filter's cached list. This is what the original `init.lua` did, and on
performance grounds it was right. Staleness — the real problem with userdata —
is handled by revalidating against the filter's cache on events, *not* by
re-resolving from the OS. Measured result of the corrected design:

| Path | Cost |
|---|---|
| dirty-set reconcile (2 windows, held userdata) | **1.3 ms** |
| full reconcile (8 windows, held userdata) | **4.0 ms** |
| rebuild id→window index from filter cache | 0.6 ms |
| *current `clearWorkspace()` scan, for comparison* | *29.5 ms* |

**2. An unsubscribed `hs.window.filter` does not cache anything.**
`wf:getWindows()` on a filter with no subscribers re-scans every single call:
**3100 ms each**. Subscribing is what turns on the incremental AX-observer
cache; after `:subscribe()` the same call is 1.8 ms. This is not obvious from
the docs and it is a silent 1700× performance cliff, so:
**the filter must be subscribed at construction, in the same function, always.**

**3. Filter construction costs 3.15 seconds.** Paid once, but on the config-load
path it would freeze Hammerspoon for three seconds on every `hyper-R` reload.
Build it from `hs.timer.doAfter(0, ...)` so load returns immediately, and have
hotkeys pressed during the warmup window either no-op with an alert or fall back
to a direct `focusedWindow()` path. Never block load on it.

### Rules the implementation must follow

1. **`hs.window.allWindows()`, `visibleWindows()`, `orderedWindows()` and
   `hs.window.get()` are banned outside of startup and explicit debug dumps.**
   Treat their appearance in a diff as a defect.
2. **One subscribed window filter is the only inventory**, built async at
   startup, scoped to GUI apps minus a deny-list — not `filter.new(true)`.
3. **Hold window userdata; never re-resolve by id.** Revalidate against the
   filter cache on events.
4. **Reconcile over a dirty set** (1–2 windows, ~1.3 ms), not globally. Full
   sweeps only on screen/space change, and async.
5. **Cache immutable facts at adoption** — `bundleID`, app name, id never change
   for a window's life. `app:name()` at 0.18 ms is the priciest common read.
6. **No polling.** Every update is event-driven.
7. **Keep `hs.window.setFrameCorrectness = false`** — it doubles AX traffic per
   move; terminal cell-snapping is handled by comparison tolerance instead.

### Budget and instrumentation

Target: **hotkey press → main thread released in < 50 ms.** The measured
dirty-set reconcile is 1.3 ms, so the budget has ~35× headroom — provided the
bans above hold. A single stray `hs.window.get()` in a loop is enough to blow it,
which is exactly why the timing wrappers are Phase 1 work and not polish:

- Every AX-touching call goes through a wrapper that logs any single call over
  10 ms, **naming the app**, so a misbehaving app is identified rather than the
  manager blamed.
- Every hotkey verb logs total main-thread time and warns above budget. This
  turns "feels sluggish" into a number and gives a regression signal.
- `tools/bench.lua` re-runs at the end of each phase. A phase that regresses the
  hot-path numbers is not done.

### Round two: what the implementation measured

The numbers above are all reads. Building the thing surfaced a second class of
cost — **writes** — that the read benchmark could not see:

| Finding | Effect |
|---|---|
| `unminimize()` blocks ~183 ms on the Dock animation | replaced the whole stash backend (§5) |
| synchronous `setFrame` blocks up to 120 ms per app | animate instead (§11) |
| animate-then-minimize makes minimize block | never pre-frame on the way out |
| `hs.window.filter:resume()` costs 3100 ms | pause/resume is unusable for suppressing our own events |
| constructing `hs.chooser` costs ~190 ms | build once, reuse |
| an unretained `hs.timer` is garbage collected before firing | every deferred callback must be retained, or it silently never runs |

That last one is not a performance issue but it cost the most time: the
inventory silently never built because `hs.timer.doAfter(0, ...)` was collected.

### Where it landed

| Verb | Time |
|---|---|
| `rotateActive` sustained at key-repeat | p50 10.3 ms, p90 29.9 ms, max 35 ms, **0 over budget** |
| `enable` | 15-19 ms (was 1185 ms before the write fixes) |
| every other verb measured | 6-40 ms |
| `chooser` first / cached | 91 ms / 9.6 ms |

The one genuinely open item is perceptual rather than numeric: whether stacking
ever feels confusing in Mission Control, where concealed windows show as a pile.
Nothing in a benchmark can answer that; it needs a few days of use.

## 11. Correctness and smoothness details that will bite otherwise

**Never "launch" an app that already has windows.**
`hs.application.launchOrFocusByBundleID` is treated by macOS as a *reopen*, and
for an app whose windows are all **minimized** that creates a brand new window.
Verified: 0 -> 1 windows per call, repeatedly. An app hotkey pressed a few times
while its windows were concealed is therefore a window factory — which is
exactly how a pile of kitty windows appears out of nowhere.

`focusApp` now resolves in three steps and only ever launches as a last resort:

1. in the strip -> promote it (cycling that app's windows);
2. running with windows (including minimized ones, which the filter inventory
   tracks) -> unhide the app, un-minimize one window, adopt and promote;
3. genuinely no windows -> now it is safe to launch.

Verified: five presses against an app with only minimized windows leaves exactly
one window.

### Ordering: why windows appeared to jump

The first working implementation was correct but visibly jumpy — windows
appeared, moved, and occasionally flashed. None of that was inherent; it was
four avoidable things in the order operations were issued.

Two macOS behaviours make the fix possible, both verified rather than assumed:

- **`setFrame` works on a minimized window** and the frame survives the restore.
- **`minimize` works on a window whose app is hidden** and survives `unhide`.

So the backend now runs in this order:

1. **Conceal siblings of on-stage apps first**, while their app may still be
   hidden. Previously an app was unhidden and *then* its siblings minimized,
   which made them flash on screen — literally an extra show-and-hide.
2. **Frame each incoming window while it is still concealed**, so it reappears
   already at stage geometry. Previously it was unminimized first and framed
   0.35 s later, so it popped up at its old size and snapped.
3. **Reveal the stage before concealing anything else**, so the incoming window
   is up before the outgoing one leaves. Concealing first left a frame showing
   bare desktop.
4. **Raise the focused window last**, settling z-order once instead of raising
   in slot order and re-raising on focus.

Also removed: a double un-minimize (the caller un-minimized, then the helper
checked and un-minimized again), and the 0.35 s deferred re-frame, which is
unnecessary once framing happens before the restore.

Measured after, sampling every 25 ms through a rotation:

| | before | after |
|---|---|---|
| visible states the incoming window passes through | 2 (old size, then snap) | **1** |
| frames with nothing visible | present | **0** |
| frames with an extra window visible | present | **0** |
| `cols=2` rotation p50 / p90 | 36.5 / 166 ms | **16.9 / 23.0 ms** |

Removing the redundant work made it faster as well as smoother, which is the
usual sign that the original sequence was doing things it did not need to.

### Parked windows, and an app that fights back

`hyper-u` pops a window out of the rotation; you can then minimize it to get it
out of the way entirely. That did not stick, and the cause was not in the
manager: **kitty restores its own minimized OS windows when its sibling windows
are minimized or restored** — which the manager does constantly while rotating.
Verified by instrumenting every un-minimize call site: not one of them was for
the parked window. Firefox, with a single window, never showed the behaviour.

So a floating window you minimized yourself is now *held down*: the state is
recorded both from the `windowMinimized` event and by observation during
reconcile, and re-applied if something else restores it. It is released the
moment you focus the window, so it can never fight you — verified: restore it
yourself and it stays up through further rotations.

### Placing a window: `hyper-w`, then a letter

The pre-rework config had `hyper-h/l/k/j` for the four halves and `hyper-x` for
full-with-padding. Every one of those letters is now strip motion or membership,
and `F` is Firefox, so the set came back as a **leader key** (`hs.hotkey.modal`)
rather than a chord: `hyper-w`, one letter, exits. It self-cancels after two
seconds, or on `esc` — an unnoticed stuck modal would swallow `h/j/k/l`, which
are the keys you reach for most.

The math lives in `wm/place.lua`, pure and unit-tested like `wm/layout.lua`.
Restoring the old functions surfaced the bug class that module's header warns
about: both `pushRight()` and `pushFull()` computed `x` from `frame.w` alone,
dropping `frame.x`, so on a second display they placed the window back on the
primary. Every rect is now derived from the screen's own origin, with regression
tests naming that specifically.

Two deliberate choices:

- **Centering reuses `viewRatio`**, so a centered floating window lands in
  exactly the box a single managed column would get, rather than near it. On an
  ultrawide that reproduces the old `isWideScreen` two-thirds behaviour, driven
  by per-screen config instead of a global.
- **A placement does not unmanage the window.** On something still in the
  rotation the reconciler pulls it straight back to its column, which makes
  placement effectively a no-op there. That is the trade taken on purpose: the
  alternative — placing implies floating — means a key you press for a quick
  look silently drops the window out of your rotation. `hyper-u` first, then
  place, is the explicit path, and it is what the Teams corner wants anyway.

Measured live, all six placements landing exactly on the computed rect:
**12–21 ms** per press, against a 50 ms budget.

Two structural bugs surfaced on the way:

- **The touch guard was suppressing reconciliation.** It exists to stop us
  misreading our own echo as user intent, but it was returning early *before*
  scheduling a reconcile. Drift that an app causes **in reaction to** what we
  just did was therefore never repaired — the exact case here. It now skips only
  the intent interpretation, never the reconcile.
- **Exclusions were pruned from a single snapshot** of a live-updating cache, so
  a window that briefly dropped out of the filter during a hide or minimize lost
  its exclusion permanently. Pruning now requires several consecutive misses.

### The window filter loses apps, and nothing noticed

Reported as "nothing rotates and Firefox won't minimize". The dump explained it
immediately once it named names:

```
screen 56A96CFC  3840x2135  viewRatio=0.66 cols=1
   1 kitty    STAGE
```

One entry. Rotation on a one-window strip is a no-op, so every motion key looked
dead, while mode toggling — which does not consult the inventory — kept working.

Firefox was neither floating nor excluded. It was **invisible**:

| source | count |
|---|---|
| `hs.window.allWindows()` | 8 — including Firefox id=63482, `isStandard=true` |
| `S.wf:getWindows()` | 7 — no Firefox |

The console had the cause, twice: `LuaSkin: Unable to fetch
NSRunningApplication for pid: 45714` (Firefox's pid) and `wfilter: Firefox (0)
is STILL not registered`. `hs.window.filter` had failed to attach its per-app
watcher. The same warning had fired for kitty and Teams on other days, each time
shortly after a burst of `screen layout changed` — dock/undock.

Because the manager only ever consults the filter, a window it cannot see does
not exist: never classified, never adopted, never stashed. There is no state to
inspect, which is exactly why this was hard to see — every internal structure
was perfectly consistent with a strip that genuinely had one window in it.

Three changes:

- **`checkFilterHealth()`** compares the filter's inventory against each roster
  app's own `allWindows()`. Roster-only and screen-change-triggered, because
  `hs.window.allWindows()` is a ~28ms full scan and this is not worth a timer.
- **`shyper-w` rebuilds the inventory** without a config reload. Manual on
  purpose: it blocks for ~3s, which is not something to inflict mid-keystroke.
  An alert names the lost app when detection fires.
- **`hyper-d` now names the floating windows** and prints filter health. A bare
  "floating windows: 3" sent the investigation back to the console for the one
  question anyone actually has, which is *which* window.

Verified by simulating the failure with `wf:rejectApp("Firefox")`: health goes
`{}` -> `{"Firefox"}` -> `{}` across a rebuild.

### A testing trap worth recording

`hs.timer.usleep` **blocks Hammerspoon's main thread**, so a test that sleeps
between steps freezes the very event loop it is trying to observe: no window
events are delivered, no timers fire, and no reconcile runs. Several
measurements here were wrong because of it, showing "the manager never reacted"
when the manager had simply never been allowed to run. Tests that involve events
must be chained with `hs.timer.doAfter`, never `usleep`.

### The other three


**Async minimize.** `unminimize()` returns before the window is actually
restored, so a `setFrame()` immediately after is dropped. Need an
`apply(win, frame)` helper that sets, then verifies **once, later**, via
`hs.timer.doAfter` — not a synchronous spin loop, and only for apps on a
known-liar list (see below).

**Animate window moves — a synchronous `setFrame` blocks the hotkey.**
`hs.window` animates by driving frames from its own timer, so an animated
`setFrame` returns almost immediately while a synchronous one blocks until the
app finishes relayout. Measured on real windows:

| app | `setFrame` sync | animated |
|---|---|---|
| kitty | 1.4 ms | 0.1 ms |
| Clockify | 50.5 ms | 0.3 ms |
| Activity Monitor | 120.0 ms | 0.3 ms |

So `animationDuration = 0.12`, and **not** 0. An earlier draft of this document
recommended 0 "for determinism"; measured, that choice alone made every
resize verb (width preset, column change, maximize) 250-700 ms. The animation is
not decoration, it is what keeps the AX write off the hotkey path.

Two consequences: a reconcile landing mid-animation must not re-issue the same
move (`apply.isInFlight` tracks the last requested rect per window), and a
window must never be animated and then immediately minimized — the minimize
blocks fighting the in-flight animation, which measured rotation at 735 ms until
the pre-framing that caused it was removed.

**Terminals snap to cells.** kitty and iTerm resize in character increments, so
the frame you set is never the frame you get. Frame comparison must use a
tolerance (~20px) or the retry loop above will spin forever and thrash.

## 12. Implementation phases

0. **Baseline.** ✅ Done 2026-09-14 — numbers in §10. It already reversed one
   design decision (`hs.window.get`) and exposed one cliff (unsubscribed
   filters). Re-run `tools/bench.lua` at the end of every phase below.
1. **Foundations.** Split files, add `log`, the timing wrappers and hotkey
   budget warnings (§10), `apply` (retry + tolerance), correct
   frame math with `screen.x`/`screen.y`, correct `isManageable` predicate
   (`isStandard`, not minimized, not fullscreen, role/subrole, app deny-list),
   per-screen config keyed by UUID. Fix the dump key. No behavior change yet —
   just a correct foundation. *Everything after this depends on it.*
   Re-run the benchmark; the `focusSingle` scan cost should drop sharply once
   `hs.window.filter` replaces the `visibleWindows()` fan-out.
2. **Strip + reconciler + membership + `cols=1`.** The real work. Gets
   single-column focus mode working correctly and makes ⌘-Tab behave.
   Membership (§4) ships here, not later — without the roster the strip adopts
   everything and the mode is unusable to live on. Ship and use it for a few
   days before going further.
3. **`cols=2`, cycling, pinning, width presets.** The side-by-side workflow.
   Re-run the benchmark, and specifically hold down the rotate key to check that
   repeated cycling stays responsive — this is where minimize-animation cost,
   if it's going to be a problem, will show up.
4. **Polish.** Menubar indicator and `hs.chooser` (both show membership state,
   §4), persistence across reloads, cross-screen throw.
5. **Optional.** Space-aware workspaces; `hs.spaces` stash backend experiment.

## 13. Decided

**New windows take the stage.** (Resolved 2026-09-14.) A window that opens and
takes focus goes front-and-center in the active column and the previous occupant
is stashed — identical to the ⌘-Tab rule, so there is one policy rather than two.
A window that opens *without* taking focus joins the strip silently and stays
stashed, so background apps can't hijack your stage. No per-app config needed.

## 14. Open questions

1. **Is minimize's Dock animation tolerable** at rotation speed, or should
   Phase 5's `hs.spaces` experiment get promoted earlier?
2. **`viewRatio` on the laptop** — always 1.0, or do you want the centered
   narrow view there too when reading?
3. **Floating-on-manual-resize** — is auto-floating on a hand resize the right
   reflex, or too surprising? The alternative is that the reconciler snaps the
   window straight back, which is more predictable but more annoying.
4. **Finder** is currently special-cased out of management. Keep it excluded, or
   manage it like anything else and put the desktop in the deny-list instead?
