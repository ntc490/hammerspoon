-- Defaults and per-screen overrides. init.lua passes a table that is merged
-- over this, so the user config stays short.

local M = {}

M.defaults = {
   -- Membership (DESIGN.md §4): bundle IDs that auto-adopt into the strip.
   -- Everything else floats -- left alone, never minimized, never rotated.
   roster = {},

   -- Apps that never join the rotation at all -- left exactly where you put
   -- them, never moved, never concealed. Use for something you always want
   -- parked in a corner. (hyper-u does the same thing per-window, on the
   -- fly, and now persists across reloads.)
   alwaysFloat = {},

   -- Beyond this many windows of one app, extra windows float. Keeps a browser
   -- with 11 tabs-as-windows from swamping the rotation.
   maxPerApp = 3,

   -- Never considered at all, not even as floating.
   ignoreApps = {
      ["Hammerspoon"] = true,
      ["Notification Center"] = true,
      ["Control Center"] = true,
      ["Spotlight"] = true,
      ["Dock"] = true,
      ["loginwindow"] = true,
      ["Screenshot"] = true,
   },

   -- Apps whose windows snap to character cells and never land on the exact
   -- frame we ask for; verified once after a delay instead of spin-retried.
   cellSnappingApps = {
      ["net.kovidgoyal.kitty"]      = true,
      ["com.googlecode.iterm2"]     = true,
      ["com.github.wez.wezterm"]    = true,
      ["org.alacritty"]             = true,
      ["com.apple.Terminal"]        = true,
   },

   innerPadding = 8,
   outerPadding = 16,

   -- hyper-w placement layer (wm/place.lua). The corner preset is the "park
   -- Teams in the bottom right" size. Either absolute pixels or, when <= 1, a
   -- fraction of the screen; it is capped at a fraction of whatever display it
   -- lands on, so a size tuned for the big monitor shrinks on the laptop
   -- instead of hanging off the edge.
   cornerSize = { w = 520, h = 760 },

   -- Seconds. NOT decoration: an animated setFrame is driven by hs.window's own
   -- timer and returns almost immediately, where a synchronous one blocks the
   -- hotkey until the app finishes relayout. 0 makes every resize verb slow.
   animationDuration = 0.12,
   frameTolerance = 20, -- px; cell snapping means exact comparison never converges

   -- Per-screen. Keys are hs.screen:getUUID(); "default" applies to the rest.
   screens = {
      default = {
         viewRatio = 1.0,
         presets1  = { 1.0, 0.75, 0.6 },  -- column width presets when cols=1
         presets2  = { 0.5, 0.62, 0.38 }, -- focused column's share when cols=2
      },
   },

   -- Phase 2 leaves this off deliberately. Auto-floating on a hand-resize reads
   -- well on paper, but windowMoved is the noisiest event macOS emits and apps
   -- self-resize on restore, so false positives silently unmanage a window.
   -- Revisit once the reconciler has been lived with.
   floatOnManualResize = false,

   -- "hide"     : app:hide() for apps fully off stage, minimize for siblings of
   --              an on-stage window. Concealed windows are not rendered, so
   --              nothing shows through a transparent terminal. Default.
   -- "stack"    : fastest, but concealed windows sit directly behind the stage
   --              window and show through anything transparent.
   -- "minimize" : classic Dock minimize; ~1 press in 5 stalls ~300ms.
   -- "spaces"   : EXPERIMENTAL. Concealed windows move to a dedicated space.
   --              The only genuinely per-window option, so no protectedApps
   --              dance and no Dock entries for same-app siblings. Creates one
   --              extra desktop per display the first time it conceals
   --              anything, and remembers it across reloads.
   stashBackend = "hide",
   logLevel     = "info",
   budgetMs     = 50,
   alerts       = true,
}

local function deepcopy(t)
   if type(t) ~= "table" then return t end
   local out = {}
   for k, v in pairs(t) do out[k] = deepcopy(v) end
   return out
end

function M.merge(user)
   local cfg = deepcopy(M.defaults)
   for k, v in pairs(user or {}) do
      if type(v) == "table" and type(cfg[k]) == "table" and k ~= "roster" then
         for k2, v2 in pairs(v) do
            if type(v2) == "table" and type(cfg[k][k2]) == "table" then
               for k3, v3 in pairs(v2) do cfg[k][k2][k3] = v3 end
            else
               cfg[k][k2] = v2
            end
         end
      else
         cfg[k] = deepcopy(v)
      end
   end
   -- roster as a set for O(1) lookup, keeping the list for display
   cfg.rosterSet = {}
   for _, b in ipairs(cfg.roster or {}) do cfg.rosterSet[b] = true end
   cfg.alwaysFloatSet = {}
   for _, b in ipairs(cfg.alwaysFloat or {}) do cfg.alwaysFloatSet[b] = true end
   return cfg
end

function M.forScreen(cfg, uuid)
   local s = cfg.screens[uuid] or {}
   local d = cfg.screens.default
   return {
      viewRatio = s.viewRatio or d.viewRatio,
      presets1  = s.presets1  or d.presets1,
      presets2  = s.presets2  or d.presets2,
   }
end

return M
