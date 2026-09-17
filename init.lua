-- Nathan's Hammerspoon config.
--
-- Window management lives in wm/ -- a niri-style scrolling strip. See DESIGN.md
-- for the model, the measured performance constraints, and why it is built this
-- way. This file is configuration and key bindings only.
--
-- The previous single-file implementation is in git history (before this
-- commit) if you need to refer back to it.

-- TEMPORARY (2026-09-14): enables `osascript -e 'tell application "Hammerspoon"
-- to execute lua code "..."'` so benchmarks can be driven from a shell during
-- the window-manager rewrite. While this is on, any local process can execute
-- arbitrary Lua here. Remove when DESIGN.md implementation is done.
hs.allowAppleScript(true)

-- Two tiers. `hyper` is ctrl-alt-cmd; adding shift gives the variant tier.
local hyper = { "cmd", "alt", "ctrl" }            -- window management + app jumps
local shyper = { "cmd", "shift", "alt", "ctrl" }  -- variants, display, reload

--------------------------------------------------------------------- config

local APPS = {
   terminal = "net.kovidgoyal.kitty",
   browser  = "org.mozilla.firefox",
   teams    = "com.microsoft.teams2",
   notes    = "md.obsidian",
}

local wm = require("wm").start({
   -- Your working set. These auto-adopt into the rotation; everything else
   -- floats -- left alone, never minimized, never rotated (DESIGN.md §4).
   roster = {
      APPS.terminal,
      APPS.browser,
      APPS.teams,
      APPS.notes,
   },

   maxPerApp = 3,

   innerPadding = 8,
   outerPadding = 16,

   screens = {
      -- Applies to any screen without its own entry below.
      default = {
         viewRatio = 1.0,
         presets1  = { 1.0, 0.75, 0.6 },
         presets2  = { 0.5, 0.62, 0.38 },
      },
      -- BenQ PD3220U (3840x2135). Keyed by UUID so docking, rotating or
      -- rescaling the display can never silently change which branch runs --
      -- the old config guessed from frame width, which is fragile.
      -- hyper-d prints the UUID of any screen you want to add here.
      ["56A96CFC-7F21-168E-0857-D6964E3302DB"] = {
         viewRatio = 0.66,                      -- don't span the whole panel
         presets1  = { 0.66, 0.5, 0.4, 1.0 },   -- hyper-r cycles these
         presets2  = { 0.5, 0.62, 0.38 },
      },
   },

   logLevel = "info",
})

------------------------------------------------------------------- bindings
-- hyper  (cmd-alt-ctrl)       : window management + app jumps
-- shyper (cmd-shift-alt-ctrl) : variants, display rotation, reload

local function bind(mods, key, fn) hs.hotkey.bind(mods, key, fn) end

-- modes
bind(hyper, "1",      function() wm.setCols(1) end)
bind(hyper, "2",      function() wm.setCols(2) end)
bind(hyper, "0",      function() wm.disable() end)
bind(hyper, "escape", function() wm.disable() end)

-- moving around
bind(hyper, "H", function() wm.focusSlot(-1) end)   -- focus column left
bind(hyper, "L", function() wm.focusSlot(1)  end)   -- focus column right
bind(hyper, "J", function() wm.rotateActive(1)  end) -- cycle ACTIVE column only
bind(hyper, "K", function() wm.rotateActive(-1) end)
-- No separate scroll keys: h/l already scroll once you push past the edge, and
-- with one column h/l and j/k are the same motion anyway. wm.scroll() is still
-- there if you ever want to bind it.

-- reorder the strip
bind(shyper, "H", function() wm.moveActive(-1) end)
bind(shyper, "L", function() wm.moveActive(1)  end)

-- sizing. hyper-r matches your niri width key; the preset lists are short, so
-- cycling forward wraps round rather than needing a reverse binding.
bind(hyper, "R", function() wm.widthPreset(1) end)
bind(hyper, ",", function() wm.adjustView(-0.05) end)
bind(hyper, ".", function() wm.adjustView(0.05)  end)
bind(hyper, "/", function() wm.resetView() end)
bind(hyper, "M", function() wm.maximizeToggle() end) -- M, so F stays Firefox

-- placement layer: hyper-w, then one letter. A leader rather than a chord
-- because every letter the old config used for placement -- h l j k x -- is now
-- strip motion or membership, and F is Firefox. Places the focused window and
-- exits; it works with management on or off.
--
-- A placement does NOT unmanage the window, so on something still in the
-- rotation the reconciler pulls it back to its column. hyper-u first if you
-- want it to stick -- that is the deliberate split between "park it" and
-- "put it there".
local placeMode = hs.hotkey.modal.new(hyper, "W")

local placeKeys = {
   h = "left",   l = "right",
   k = "top",    j = "bottom",
   c = "center", f = "full",
   b = "corner",              -- bottom corner, sized by cfg.cornerSize
}

-- The timer is stored on the modal, not in a local: an unretained hs.timer is
-- garbage collected before it fires (DESIGN.md §10), and this one is what stops
-- a stray hyper-w from leaving the layer up, swallowing h/j/k/l.
function placeMode:entered()
   self._alert = hs.alert.show("place  h l k j  c f  b", 2)
   if self._timer then self._timer:stop() end
   self._timer = hs.timer.doAfter(2, function() self:exit() end)
end

function placeMode:exited()
   if self._timer then self._timer:stop(); self._timer = nil end
   if self._alert then hs.alert.closeSpecific(self._alert); self._alert = nil end
end

for key, kind in pairs(placeKeys) do
   placeMode:bind({}, key, function() placeMode:exit(); wm.place(kind) end)
end
placeMode:bind({}, "escape", function() placeMode:exit() end)

-- membership (DESIGN.md section 4)
bind(hyper,  "A",     function() wm.addWindow() end)       -- add focused window
bind(shyper, "A",     function() wm.adoptAllVisible() end) -- the old snapshot, on demand
bind(hyper,  "X",     function() wm.removeWindow() end)    -- drop from rotation
bind(shyper, "X",     function() wm.clearStrip() end)      -- start membership over
bind(hyper,  "U",     function() wm.toggleFloat() end)     -- Unmanage / park it
bind(hyper,  "tab",   function() wm.chooser() end)
bind(hyper,  "D",     function() wm.dump() end)
bind(shyper, "W",     function() wm.rebuildFilter() end) -- filter lost an app

-- app jumps: unchanged from the original config, so muscle memory survives
bind(hyper, "I", function() wm.focusApp(APPS.terminal) end)
bind(hyper, "F", function() wm.focusApp(APPS.browser)  end)
bind(hyper, "T", function() wm.focusApp(APPS.teams)    end)
bind(hyper, "O", function() wm.focusApp(APPS.notes)    end)

-- display rotation
local function isPortrait()
   local f = hs.screen.mainScreen():frame()
   return f.w < f.h
end
bind(shyper, "P", function()
   hs.screen.primaryScreen():rotate(isPortrait() and 0 or 90)
end)

-- reload: back on shift-cmd-alt-ctrl-R, where it was originally
bind(shyper, "R", function() hs.reload() end)

hs.alert.show("Config loaded")
