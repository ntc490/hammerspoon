-- Public API: the verbs hotkeys call. Everything here is wrapped in log.verb,
-- which measures main-thread time and warns past the 50ms budget.

local Config     = require("wm.config")
local R          = require("wm.reconcile")
local layout     = require("wm.layout")
local stash      = require("wm.stash")
local Membership = require("wm.membership")
local apply      = require("wm.apply")
local place      = require("wm.place")
local log        = require("wm.log")

local M = { reconcile = R, log = log }

local function cfg() return R.cfg() end

local function withStrip(fn)
   local uuid = R.activeUUID()
   if not uuid then return end
   local strip = R.activeStrip()
   if not strip then return end
   return fn(strip, uuid)
end

local function refresh(strip, uuid, focus)
   R.applyStrip(uuid, strip, focus ~= false)
end

local function needEnabled()
   if not R.isReady() then R.alert("wm: starting up...") return false end
   if not R.isEnabled() then R.alert("wm: management is off (hyper-1)") return false end
   return true
end

--------------------------------------------------------------------- startup

function M.start(userCfg)
   local c = Config.merge(userCfg)
   -- A short animation keeps setFrame OFF the hotkey path: hs.window drives the
   -- move from its own timer, so the call returns in ~0.2ms instead of blocking
   -- for up to 120ms while the app relayouts (DESIGN.md §11).
   hs.window.animationDuration = c.animationDuration
   apply.DURATION = c.animationDuration
   hs.window.setFrameCorrectness = false -- doubles AX traffic per move
   log.budgetMs = c.budgetMs
   R.start(c, function(ms)
      log.i(string.format("wm ready (%.0fms)", ms))
   end)
   return M
end

------------------------------------------------------------------- mode keys

M.enable = log.verb("enable", function(cols)
   if R.enable(cols) then
      R.alert(cols == 2 and "Focus: side by side" or "Focus: single")
      -- Entering focus mode is when a lost app actually bites: its windows
      -- silently are not in the strip, and the symptom is a rotation that
      -- does nothing. Off the hotkey path, so the mode alert lands first.
      R.warnIfFilterLost(0.4)
   end
end)

M.disable = log.verb("disable", function()
   R.disable()
   R.alert("Focus off")
end)

M.toggle = log.verb("toggle", function()
   if R.isEnabled() then R.disable(); R.alert("Focus off")
   else R.enable(1); R.alert("Focus: single") end
end)

M.setCols = log.verb("setCols", function(n)
   if not R.isReady() then R.alert("wm: starting up...") return end
   if not R.isEnabled() then R.enable(n) return end
   withStrip(function(strip, uuid)
      strip:setCols(n)
      R.state.widths[uuid] = nil -- back to an even split
      refresh(strip, uuid, true)
      R.alert(n == 2 and "Side by side" or "Single")
   end)
end)

------------------------------------------------------------- moving around

-- hyper-j / hyper-k: cycle the ACTIVE column through the off-stage windows,
-- leaving the other column alone. The side-by-side rotation.
M.rotateActive = log.verb("rotateActive", function(dir)
   if not needEnabled() then return end
   withStrip(function(strip, uuid)
      if strip:count() <= strip.cols then
         R.alert("Nothing else in the strip")
         return
      end
      strip:rotateActiveSlot(dir)
      refresh(strip, uuid, true)
   end)
end)

-- hyper-n: slide the whole viewport along the strip.
M.scroll = log.verb("scroll", function(dir)
   if not needEnabled() then return end
   withStrip(function(strip, uuid)
      strip:scroll(dir)
      refresh(strip, uuid, true)
   end)
end)

-- hyper-h / hyper-l: focus between columns; at the edge, scroll.
M.focusSlot = log.verb("focusSlot", function(dir)
   if not needEnabled() then return end
   withStrip(function(strip, uuid)
      strip:focusSlot(dir)
      refresh(strip, uuid, true)
   end)
end)

-- hyper-shift-h / hyper-shift-l: reorder the strip.
M.moveActive = log.verb("moveActive", function(dir)
   if not needEnabled() then return end
   withStrip(function(strip, uuid)
      strip:moveActive(dir)
      refresh(strip, uuid, true)
   end)
end)

------------------------------------------------------------------- sizing

-- hyper-r: cycle width presets. With one column that is the view width (your
-- niri "main window percent"); with two it is the focused column's share.
M.widthPreset = log.verb("widthPreset", function(dir)
   if not needEnabled() then return end
   withStrip(function(strip, uuid)
      local sc = Config.forScreen(cfg(), uuid)
      if strip.cols == 1 then
         local cur = R.state.viewRatio[uuid] or sc.viewRatio
         local nxt = layout.nextPreset(sc.presets1, cur, dir)
         R.state.viewRatio[uuid] = nxt
         R.alert(string.format("Width %d%%", math.floor(nxt * 100 + 0.5)))
      else
         local vis = strip:visibleIndices()
         local slot = math.max(1, math.min(strip.active, #vis))
         local w = R.state.widths[uuid] or { 0.5, 0.5 }
         local cur = w[slot] or 0.5
         local nxt = layout.nextPreset(sc.presets2, cur, dir)
         local other = (1 - nxt) / math.max(1, strip.cols - 1)
         local nw = {}
         for i = 1, strip.cols do nw[i] = (i == slot) and nxt or other end
         R.state.widths[uuid] = nw
         R.alert(string.format("Column %d%%", math.floor(nxt * 100 + 0.5)))
      end
      refresh(strip, uuid, false)
   end)
end)

-- hyper-, / hyper-. : nudge the managed region (the ultrawide centring).
M.adjustView = log.verb("adjustView", function(delta)
   if not needEnabled() then return end
   withStrip(function(strip, uuid)
      local sc = Config.forScreen(cfg(), uuid)
      local cur = R.state.viewRatio[uuid] or sc.viewRatio
      local nxt = math.max(0.25, math.min(1.0, cur + delta))
      R.state.viewRatio[uuid] = nxt
      refresh(strip, uuid, false)
      R.alert(string.format("View %d%%", math.floor(nxt * 100 + 0.5)))
   end)
end)

M.resetView = log.verb("resetView", function()
   if not needEnabled() then return end
   withStrip(function(strip, uuid)
      R.state.viewRatio[uuid] = nil
      R.state.widths[uuid] = nil
      refresh(strip, uuid, false)
      R.alert("View reset")
   end)
end)

-- hyper-f: give the focused column the whole view, and back again.
M.maximizeToggle = log.verb("maximizeToggle", function()
   if not needEnabled() then return end
   withStrip(function(strip, uuid)
      if R.state.maxPrev and R.state.maxPrev[uuid] then
         local prev = R.state.maxPrev[uuid]
         R.state.maxPrev[uuid] = nil
         strip:setCols(prev)
         R.alert("Unmaximized")
      else
         R.state.maxPrev = R.state.maxPrev or {}
         R.state.maxPrev[uuid] = strip.cols
         strip:setCols(1)
         R.alert("Maximized")
      end
      refresh(strip, uuid, true)
   end)
end)

------------------------------------------------------------------ placement

-- hyper-w then a letter (see init.lua). Sets a frame on the focused window and
-- does nothing else -- no membership change, no float toggle. Works with
-- management on or off, which is the point: it is the old pushLeft/pushRight/
-- pushFull set, back.
--
-- On a window that is still in the rotation the reconciler will pull it back to
-- its column, by design: a placement key must never quietly unmanage something.
-- Pop it out with hyper-u first if you want the placement to stick.
local PLACE_LABEL = {
   left   = "Left half",     right  = "Right half",
   top    = "Top half",      bottom = "Bottom half",
   center = "Centered",      full   = "Full screen",
   corner = "Bottom corner",
}

M.place = log.verb("place", function(kind)
   local win = hs.window.focusedWindow()
   if not win then R.alert("Nothing focused") return end

   local screen = win:screen()
   if not screen then return end

   local c    = cfg()
   local sc   = Config.forScreen(c, screen:getUUID())
   local rect = place.rect(kind, screen:frame(), {
      outerPadding = c.outerPadding,
      innerPadding = c.innerPadding,
      viewRatio    = sc.viewRatio,
      corner       = c.cornerSize,
   })
   if not rect then R.alert("Unknown placement: " .. tostring(kind)) return end

   -- Terminals land on a character-cell boundary rather than the frame we ask
   -- for, so they get the single deferred correction pass (DESIGN.md §11).
   local bundleID
   pcall(function() bundleID = win:application():bundleID() end)

   apply.frame(win, rect, {
      touch        = R.touch,
      cellSnapping = c.cellSnappingApps[bundleID or ""] or false,
      tolerance    = c.frameTolerance,
   })
   R.alert(PLACE_LABEL[kind] or kind)
end)

---------------------------------------------------------- filter health

-- shyper-w: rebuild the window inventory without a full config reload.
--
-- hs.window.filter loses an app now and then -- reliably around dock/undock --
-- and when it does, that app's windows vanish from the manager entirely: not
-- floating, not excluded, just absent. The strip shrinks to whatever survived
-- and rotation stops doing anything, with nothing on screen to say why.
-- Detection lives in reconcile (checkFilterHealth, run after a screen change);
-- this is the cure, kept manual because it blocks for ~3s.
M.rebuildFilter = log.verb("rebuildFilter", function()
   R.rebuildFilter()
end)

--------------------------------------------------------------- membership

-- hyper-a: add the focused window to the strip even if it isn't on the roster.
M.addWindow = log.verb("addWindow", function()
   local win = hs.window.focusedWindow()
   if not win then return end
   if not R.isEnabled() then R.enable(1) end
   R.members():include(win, true)
   local id = win:id()
   R.setFloating(id, nil)
   if not R.findEntry(id) then
      local name, bundleID = R.members():appName(win)
      R.adopt(win, name, bundleID, true)
   end
   withStrip(function(strip, uuid)
      strip:promote(id)
      refresh(strip, uuid, true)
   end)
   R.alert("Added to strip")
end)

-- hyper-shift-a: your old behaviour, now an explicit one-shot -- pull every
-- visible window into the strip.
M.adoptAllVisible = log.verb("adoptAllVisible", function()
   if not R.isReady() then R.alert("wm: starting up...") return end
   if not R.isEnabled() then R.enable(1) end
   local n = 0
   for _, win in ipairs(R.state.wf:getWindows()) do
      local ok, minimized = pcall(function() return win:isMinimized() end)
      if ok and not minimized then
         local cls = R.members():classify(win)
         if cls ~= Membership.IGNORED then
            R.members():include(win, false)
            local id = win:id()
            R.setFloating(id, nil)
            if id and not R.findEntry(id) then
               local name, bundleID = R.members():appName(win)
               R.adopt(win, name, bundleID, false)
               n = n + 1
            end
         end
      end
   end
   R.reconcile("adoptAll", true)
   R.alert("Adopted " .. n .. " window" .. (n == 1 and "" or "s"))
end)

-- hyper-x: take the focused window out of the rotation; it floats where it is.
M.removeWindow = log.verb("removeWindow", function()
   local win = hs.window.focusedWindow()
   if not win then return end
   local id = win:id()
   if not R.findEntry(id) then R.alert("Not in the strip") return end
   R.members():exclude(win)
   R.release(id, false)
   R.setFloating(id, true)
   withStrip(function(strip, uuid) refresh(strip, uuid, false) end)
   R.alert("Removed from strip")
end)

-- hyper-shift-x: start membership over.
M.clearStrip = log.verb("clearStrip", function()
   R.disable()
   R.members():clearAdhoc()
   for uuid in pairs(R.strips()) do R.strips()[uuid] = nil end
   R.alert("Strip cleared")
end)

-- hyper-u: pop the focused window out of the rotation (or put it back).
--
-- When popping out, the window must stay on top and keep focus: otherwise the
-- strip immediately promotes the next window over the top of it and you have to
-- dig the thing back out before you can move it anywhere.
M.toggleFloat = log.verb("toggleFloat", function()
   local win = hs.window.focusedWindow()
   if not win then return end
   local id = win:id()

   if R.findEntry(id) then
      R.members():exclude(win)
      R.release(id, false)
      R.setFloating(id, true)
      -- Re-lay the strip WITHOUT focusing it, then put the popped-out window
      -- back on top and keep the keyboard there, ready to be dragged.
      withStrip(function(strip, uuid) refresh(strip, uuid, false) end)
      pcall(function() win:raise() end)
      pcall(function() win:focus() end)
      R.touch(id)
      R.alert("Popped out - drag it where you like")
   else
      R.members():include(win, false)
      R.setFloating(id, nil)
      R.state.parkedMin[id] = nil
      local name, bundleID = R.members():appName(win)
      if not R.findEntry(id) then R.adopt(win, name, bundleID, true) end
      withStrip(function(strip, uuid)
         strip:promote(id)
         refresh(strip, uuid, true)
      end)
      R.alert("Back in rotation")
   end
end)

------------------------------------------------------------------ app keys

-- Pressing an app hotkey is a statement of intent: if the app isn't in the
-- strip yet, it joins and takes the active column.
--
-- NEVER call launchOrFocusByBundleID for an app that already has windows.
-- macOS treats it as "reopen", and for an app whose windows are all MINIMIZED
-- that creates a brand new window (verified: 0 -> 1 windows per call). Pressing
-- the terminal key a few times while its windows were concealed is how you end
-- up with a pile of kitty windows.
local function revealExistingWindow(bundleID)
   local app = hs.application.get(bundleID)
   if not app then return nil end

   local ok, hidden = pcall(function() return app:isHidden() end)
   if ok and hidden then pcall(function() app:unhide() end) end

   -- Prefer the filter inventory: it already tracks minimized windows (verified)
   -- and costs a cached table walk instead of an AX query per app.
   local wins = {}
   local idx = R.state.wfIndex
   if idx then
      for _, w in pairs(idx) do
         local ok, b = pcall(function() return w:application():bundleID() end)
         if ok and b == bundleID then wins[#wins + 1] = w end
      end
   end
   if #wins == 0 then pcall(function() wins = app:allWindows() end) end

   -- prefer a window that is already usable, else un-minimize one
   local pick
   for _, w in ipairs(wins) do
      local oks, std = pcall(function() return w:isStandard() end)
      if oks and std then
         local okm, mini = pcall(function() return w:isMinimized() end)
         if not (okm and mini) then pick = w break end
         pick = pick or w
      end
   end
   if not pick then return nil end

   local okm, mini = pcall(function() return pick:isMinimized() end)
   if okm and mini then pcall(function() pick:unminimize() end) end
   return pick
end

M.focusApp = log.verb("focusApp", function(bundleID)
   -- 1. already in the strip: promote it, cycling that app's windows
   local strip = R.isReady() and R.activeStrip() or nil
   local uuid  = R.activeUUID()
   if R.isEnabled() and strip then
      local matches = {}
      for i, e in ipairs(strip.entries) do
         if e.bundleID == bundleID then matches[#matches + 1] = i end
      end
      if #matches > 0 then
         local activeIdx = strip:activeIndex()
         local pick = matches[1]
         for k, idx in ipairs(matches) do
            if idx == activeIdx then pick = matches[(k % #matches) + 1] break end
         end
         strip:promote(strip:get(pick).id)
         refresh(strip, uuid, true)
         return
      end
   end

   -- pressing the key is a statement of intent, so remember the app
   if R.isReady() and not cfg().rosterSet[bundleID] then
      R.members().adhocApps[bundleID] = true
      R.members():save()
   end

   -- 2. running with windows: reveal one. Never launch -- that spawns.
   local win = revealExistingWindow(bundleID)
   if win then
      if not R.isEnabled() then
         pcall(function() win:focus() end)
         return
      end
      R.touch(win:id())
      local id = win:id()
      R.setFloating(id, nil)
      if id and not R.findEntry(id) then
         local name, bid = R.members():appName(win)
         R.adopt(win, name, bid, true)
      end
      local st, u = R.activeStrip(), R.activeUUID()
      if st and id then
         st:promote(id)
         R.applyStrip(u, st, true)
      end
      return
   end

   -- 3. genuinely no windows: now it is safe to launch
   hs.application.launchOrFocusByBundleID(bundleID)
   if not R.isEnabled() then return end
   R.state.appTimer = hs.timer.doAfter(0.6, function()
      R.reconcile("focusApp", false)
      local w = hs.window.focusedWindow()
      if w and w:id() and R.findEntry(w:id()) then
         local st, u = R.activeStrip(), R.activeUUID()
         if st then st:promote(w:id()); R.applyStrip(u, st, true) end
      end
   end)
end)

-------------------------------------------------------------------- chooser

M.chooser = log.verb("chooser", function()
   local choices = {}
   for uuid, strip in pairs(R.strips()) do
      local visSet = {}
      for _, i in ipairs(strip:visibleIndices()) do visSet[i] = true end
      for i, e in ipairs(strip.entries) do
         local okt, title = pcall(function() return e.win:title() end)
         choices[#choices + 1] = {
            text    = (e.app or "?") .. ((okt and title and title ~= "") and (" - " .. title) or ""),
            subText = (visSet[i] and "on stage" or "stashed")
                      .. string.format("  -  strip position %d/%d", i, strip:count()),
            id      = e.id,
         }
      end
   end
   for id in pairs(R.floatingIds()) do
      local m = R.meta()[id]
      if m then
         choices[#choices + 1] = { text = (m.app or "?"), subText = "floating (not in rotation)", id = id }
      end
   end

   if #choices == 0 then R.alert("Strip is empty") return end

   -- Built once and reused: constructing an hs.chooser costs ~190ms, which is
   -- most of the budget for a key that should feel instant.
   if not M._chooser then
      M._chooser = hs.chooser.new(function(choice)
         if not choice then return end
         local strip, _, uuid = R.findEntry(choice.id)
         if strip then
            strip:promote(choice.id)
            R.applyStrip(uuid, strip, true)
         end
      end):placeholderText("Jump to window")
   end
   M._chooser:choices(choices)
   M._chooser:show()
end)

---------------------------------------------------------------------- debug

M.dump = log.verb("dump", function()
   print("\n===== wm state =====")
   print(string.format("ready=%s enabled=%s backend=%s",
      tostring(R.isReady()), tostring(R.isEnabled()), stash.current.name))
   for uuid, strip in pairs(R.strips()) do
      local scr = nil
      for _, s in ipairs(hs.screen.allScreens()) do
         local ok, u = pcall(function() return s:getUUID() end)
         if ok and u == uuid then scr = s end
      end
      local f = scr and scr:frame()
      print(string.format("\nscreen %s  %s  viewRatio=%.2f cols=%d first=%d active=%d",
         uuid:sub(1, 8), f and string.format("%dx%d at %d,%d", f.w, f.h, f.x, f.y) or "(gone)",
         R.state.viewRatio[uuid] or Config.forScreen(cfg(), uuid).viewRatio,
         strip.cols, strip.first, strip.active))
      local visSet = {}
      for _, i in ipairs(strip:visibleIndices()) do visSet[i] = true end
      for i, e in ipairs(strip.entries) do
         local okf, fr = pcall(function() return e.win:frame() end)
         local okm, mini = pcall(function() return e.win:isMinimized() end)
         print(string.format("  %2d %-20s %-8s %s %s", i, e.app or "?",
            visSet[i] and "STAGE" or "stash",
            (okm and mini) and "[min]" or "     ",
            okf and string.format("%4d,%4d %4dx%4d", fr.x, fr.y, fr.w, fr.h) or "(no frame)"))
      end
   end
   -- Name them. A bare count sends you back to the console to work out WHICH
   -- window is out of the rotation, which is the only question you actually
   -- have when something is not rotating.
   local mem = R.members()
   local nf = 0
   print("\nfloating windows (never moved, never rotated):")
   for id in pairs(R.floatingIds()) do
      nf = nf + 1
      local m = R.meta()[id]
      print(string.format("  id=%-7s %-20s %s", tostring(id), tostring(m and m.app or "?"),
         mem.excluded[id] and "[excluded: hyper-u puts it back]" or ""))
   end
   if nf == 0 then print("  (none)") end

   -- Filter health. When hs.window.filter loses an app, its windows are not
   -- floating and not excluded -- they are simply absent, and nothing else in
   -- this dump would show it.
   local missing = R.checkFilterHealth()
   print(string.format("\ninventory: filter sees %d window(s)", #R.state.wf:getWindows()))
   if #missing > 0 then
      print("  ** FILTER LOST: " .. table.concat(missing, ", ") ..
            " -- shyper-w rebuilds the inventory")
   end
   print("roster: " .. table.concat(mem:describe(), ", "))
   print("\nlatency (budget " .. log.budgetMs .. "ms):")
   print(log.report())
   print("====================\n")
   R.alert("State dumped to console")
end)

return M
