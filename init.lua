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

-- Two tiers. `hyper` already contains shift, so there is no "hyper-shift"
-- chord; dropping shift gives `alt` -- which doubles as the variant tier and as
-- your existing app-jump chord.
local hyper = { "cmd", "shift", "alt", "ctrl" } -- primary window-management verbs
local alt   = { "cmd", "alt", "ctrl" }          -- app jumps + variants + reload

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
-- hyper (cmd-shift-alt-ctrl) : window management
-- alt   (cmd-alt-ctrl)       : app jumps, variants, reload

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
bind(hyper, "N", function() wm.scroll(1)  end)      -- slide the whole viewport
bind(hyper, "P", function() wm.scroll(-1) end)

-- reorder the strip
bind(alt, "H", function() wm.moveActive(-1) end)
bind(alt, "L", function() wm.moveActive(1)  end)

-- sizing. hyper-r matches your niri width key; the preset lists are short, so
-- cycling forward wraps round rather than needing a reverse binding.
bind(hyper, "R", function() wm.widthPreset(1) end)
bind(hyper, ",", function() wm.adjustView(-0.05) end)
bind(hyper, ".", function() wm.adjustView(0.05)  end)
bind(hyper, "/", function() wm.resetView() end)
bind(hyper, "F", function() wm.maximizeToggle() end)

-- membership (DESIGN.md section 4)
bind(hyper, "A",     function() wm.addWindow() end)       -- add focused window
bind(alt,   "A",     function() wm.adoptAllVisible() end) -- the old snapshot, on demand
bind(hyper, "X",     function() wm.removeWindow() end)    -- drop from rotation
bind(alt,   "X",     function() wm.clearStrip() end)      -- start membership over
bind(hyper, "space", function() wm.toggleFloat() end)
bind(hyper, "tab",   function() wm.chooser() end)
bind(hyper, "D",     function() wm.dump() end)

-- app jumps (unchanged chord, so your muscle memory survives)
bind(alt, "I", function() wm.focusApp(APPS.terminal) end)
bind(alt, "F", function() wm.focusApp(APPS.browser)  end)
bind(alt, "T", function() wm.focusApp(APPS.teams)    end)
bind(alt, "O", function() wm.focusApp(APPS.notes)    end)

-- display rotation
local function isPortrait()
   local f = hs.screen.mainScreen():frame()
   return f.w < f.h
end
bind(alt, "P", function()
   hs.screen.primaryScreen():rotate(isPortrait() and 0 or 90)
end)

-- reload moved off hyper-R, which is now the width preset key
bind(alt, "R", function() hs.reload() end)

hs.alert.show("Config loaded")
