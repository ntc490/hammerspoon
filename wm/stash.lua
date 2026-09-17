-- How a managed window leaves the stage. Pluggable, because there is no single
-- right answer: the options trade visual correctness against latency.
--
-- MEASURED under key-repeat (holding the rotate key), which is the case that
-- matters:
--   minimize()     0.4 ms   unminimize()  183.0 ms   <- Dock animation blocks
--   app:hide()     1-3 ms   app:unhide()   38-42 ms
--   raise()        6.2 ms
--   setFrame off-screen: REFUSED -- macOS clamps, leaving a ~40px sliver
--
-- A backend gets the whole pass at once (`apply(plan)`) rather than one window
-- at a time, because the best option ("hide") needs app-level knowledge: you
-- cannot hide an app that still has a window on stage.

local apply  = require("wm.apply")
local layout = require("wm.layout")

local M = {}
M.backends = {}

local function frameIfNeeded(e, rect, ctx)
   if not rect then return end
   local okf, cur = pcall(function() return e.win:frame() end)
   if not okf or not layout.framesMatch(cur, rect, 2) then
      apply.frame(e.win, rect, {
         touch        = ctx.touch,
         cellSnapping = e.cellSnapping,
         tolerance    = ctx.tolerance,
      })
   end
end

local function minimizeIfNeeded(e, ctx)
   local mini = false
   pcall(function() mini = e.win:isMinimized() end)
   if not mini then
      pcall(function() e.win:minimize() end)
      ctx.touch(e.id)
   end
end

-- Bring a window on stage without the visible two-step.
--
-- Order matters: setFrame WORKS on a minimized window and survives the restore
-- (verified), so the window is sized while still concealed and reappears
-- already correct. Framing after unminimize instead makes it pop up at its old
-- size and snap a moment later -- the jumping you see.
local function revealFramed(e, ctx)
   frameIfNeeded(e, e.rect, ctx)
   local mini = false
   pcall(function() mini = e.win:isMinimized() end)
   if mini then
      pcall(function() e.win:unminimize() end)
      ctx.touch(e.id)
      -- some apps ignore a frame set while minimized; correct it now that it is
      -- visible, but only if it actually landed wrong
      frameIfNeeded(e, e.rect, ctx)
   end
end

-- Raise stage windows so the focused one ends on top, settling z-order once
-- instead of raising in slot order and then re-raising on focus.
local function raiseInOrder(plan, ctx)
   if plan.skipRaise then return end
   local active = plan.activeSlot or 1
   for i, e in ipairs(plan.stage) do
      if i ~= active then
         pcall(function() e.win:raise() end)
         ctx.touch(e.id)
      end
   end
   local a = plan.stage[active]
   if a then
      pcall(function() a.win:raise() end)
      ctx.touch(a.id)
   end
end

--------------------------------------------------------------------- hide

-- Default. Concealed windows are genuinely not rendered, so nothing bleeds
-- through a transparent terminal -- the wallpaper shows, as it should.
--
-- app:hide() is per-APP, so it only works for an app with no window on stage.
-- An app that has one window on stage and others concealed (three kitty
-- windows, say) falls back to minimizing just those siblings.
M.backends.hide = {
   name = "hide",
   concealNeedsRect = false,

   apply = function(plan, ctx)
      -- Apps we must NOT hide: app:hide() hides every window of an app, so an
      -- app is off limits if it still has a window on stage OR has a floating
      -- window the user deliberately kept out of the rotation.
      local protected = {}
      for _, e in ipairs(plan.stage) do
         if e.bundleID then protected[e.bundleID] = true end
      end
      for b in pairs(ctx.protectedApps or {}) do protected[b] = true end

      -- 1. Conceal siblings of on-stage apps FIRST, while their app may still
      --    be hidden. minimize works on a hidden app's window and survives the
      --    unhide (verified), so they never flash on screen in step 2.
      for _, e in ipairs(plan.conceal) do
         if e.bundleID and protected[e.bundleID] then minimizeIfNeeded(e, ctx) end
      end

      -- 2. Reveal the stage. Done before hiding anything else, so the incoming
      --    window is already up and there is no frame with a bare desktop.
      for _, e in ipairs(plan.stage) do
         local app = e.win:application()
         local isHidden = false
         pcall(function() isHidden = app:isHidden() end)
         if isHidden then
            pcall(function() app:unhide() end)
            ctx.touch(e.id)
         end
         revealFramed(e, ctx)
      end

      -- 3. Now conceal whole apps that have nothing on stage.
      --    Un-minimize first: hiding an app does not clear its minimized
      --    windows from the Dock, so a sibling minimized in step 1 would sit
      --    there indefinitely and pile up as you rotate. Hidden is the single
      --    concealment state for a fully off-stage app.
      local hidden = {}
      for _, e in ipairs(plan.conceal) do
         if e.bundleID and not protected[e.bundleID] and not hidden[e.bundleID] then
            hidden[e.bundleID] = true
            local app = e.win:application()
            for _, c in ipairs(plan.conceal) do
               if c.bundleID == e.bundleID then
                  local mini = false
                  pcall(function() mini = c.win:isMinimized() end)
                  if mini then
                     pcall(function() c.win:unminimize() end)
                     ctx.touch(c.id)
                  end
               end
            end
            local isHidden = false
            pcall(function() isHidden = app:isHidden() end)
            if not isHidden then
               pcall(function() app:hide() end)
               ctx.touch(e.id)
            end
         end
      end

      raiseInOrder(plan, ctx)
   end,
}

-------------------------------------------------------------------- stack

-- Fastest, but concealed windows are still rendered directly behind the stage
-- window -- which shows through anything transparent. Fine for opaque windows.
M.backends.stack = {
   name = "stack",
   concealNeedsRect = true,

   apply = function(plan, ctx)
      for _, e in ipairs(plan.conceal) do
         frameIfNeeded(e, plan.concealRect, ctx)
      end
      for _, e in ipairs(plan.stage) do
         revealFramed(e, ctx)
      end
      raiseInOrder(plan, ctx)
   end,
}

----------------------------------------------------------------- minimize

-- Classic: concealed windows go to the Dock. Unambiguous and nothing is
-- secretly stacked, but unminimize blocks ~183ms, so roughly one press in five
-- stalls for a third of a second.
M.backends.minimize = {
   name            = "minimize",
   concealNeedsRect = false,

   apply = function(plan, ctx)
      -- Reveal first so the incoming window is up before the outgoing one goes
      -- to the Dock; concealing first leaves a frame showing bare desktop.
      for _, e in ipairs(plan.stage) do revealFramed(e, ctx) end
      for _, e in ipairs(plan.conceal) do minimizeIfNeeded(e, ctx) end
      raiseInOrder(plan, ctx)
   end,
}

-------------------------------------------------------------------- spaces

-- EXPERIMENTAL, opt-in: stashBackend = "spaces".
--
-- Concealed windows are moved to a dedicated space instead of being hidden or
-- minimized. The structural appeal is that it is genuinely PER WINDOW, and
-- every complication in `hide` comes from being per-APP: the protectedApps
-- dance, siblings that must be minimized instead of hidden, and the N-1 Dock
-- entries that leaves behind (DESIGN.md §5). None of that exists here.
--
-- Re-measured 2026-09-16 on the built-in display, because DESIGN.md §5 rejected
-- this at "0.3s per operation" and that number does not reproduce:
--   moveWindowToSpace        2.6-3.1 ms main-thread block, 5/5 moves landed
--   window filter            still sees a window parked on another space
--   frame / isMinimized      readable across spaces
--   setFrame                 WORKS on a window parked on another space
--
-- That last one matters: it means the pre-frame-while-concealed trick from §11
-- works here too, so a revealed window arrives already at stage geometry.

local SPACES_KEY = "wm.spaces.stash"
local spacesMap  = nil -- screenUUID -> spaceID, lazily read from hs.settings

local function stashMap()
   if not spacesMap then spacesMap = hs.settings.get(SPACES_KEY) or {} end
   return spacesMap
end

local function saveStashMap() hs.settings.set(SPACES_KEY, spacesMap or {}) end

local function spaceExists(screenUUID, id)
   for _, s in ipairs(hs.spaces.spacesForScreen(screenUUID) or {}) do
      if s == id then return true end
   end
   return false
end

-- The space concealed windows live on: created once per display and remembered
-- in hs.settings. The persistence is not an optimisation -- after a reload we
-- must still be able to find windows a previous run parked, or they are
-- stranded on a desktop with nothing left to bring them back.
local function stashSpace(screenUUID)
   local map = stashMap()
   local id  = map[screenUUID]
   if id and spaceExists(screenUUID, id) then return id end

   local before = {}
   for _, sp in ipairs(hs.spaces.spacesForScreen(screenUUID) or {}) do before[sp] = true end
   if not pcall(function() hs.spaces.addSpaceToScreen(screenUUID, true) end) then
      return nil
   end
   for _, sp in ipairs(hs.spaces.spacesForScreen(screenUUID) or {}) do
      if not before[sp] then
         map[screenUUID] = sp
         saveStashMap()
         return sp
      end
   end
   return nil
end

local function currentSpaceFor(win)
   local ok, sp = pcall(function()
      return hs.spaces.activeSpaceOnScreen(win:screen():getUUID())
   end)
   if ok and sp then return sp end
   local ok2, sp2 = pcall(hs.spaces.focusedSpace)
   return ok2 and sp2 or nil
end

local function onSpace(win, spaceID)
   for _, sp in ipairs(hs.spaces.windowSpaces(win) or {}) do
      if sp == spaceID then return true end
   end
   return false
end

local function moveToSpace(win, spaceID, ctx, id)
   if not spaceID then return end
   if onSpace(win, spaceID) then return end
   pcall(function() hs.spaces.moveWindowToSpace(win, spaceID) end)
   if ctx and id then ctx.touch(id) end
end

M.backends.spaces = {
   name = "spaces",
   concealNeedsRect = false,

   apply = function(plan, ctx)
      -- Reveal first, as every backend does: the incoming window must be up
      -- before the outgoing one leaves, or there is a frame of bare desktop.
      for _, e in ipairs(plan.stage) do
         moveToSpace(e.win, currentSpaceFor(e.win), ctx, e.id)
         -- A window can arrive here hidden or minimized -- by you, or by a
         -- previous backend if stashBackend was switched at runtime. Moving it
         -- to this space does not make a hidden app visible, so undo that too.
         local app = e.win:application()
         local isHidden = false
         pcall(function() isHidden = app:isHidden() end)
         if isHidden then
            pcall(function() app:unhide() end)
            ctx.touch(e.id)
         end
         revealFramed(e, ctx)
      end

      -- Frame BEFORE the move out, so the window is already at stage geometry
      -- when it comes back -- the same ordering that stopped the visible
      -- two-step with minimize (§11).
      for _, e in ipairs(plan.conceal) do
         local oku, uuid = pcall(function() return e.win:screen():getUUID() end)
         if oku and uuid then moveToSpace(e.win, stashSpace(uuid), ctx, e.id) end
      end

      raiseInOrder(plan, ctx)
   end,

   -- Leaving management: a moved window has to come back, or disabling the
   -- manager leaves it on a desktop you never chose.
   restore = function(win) moveToSpace(win, currentSpaceFor(win)) end,
}

-- Anything a previous run left parked comes home. Called from reconcile.start:
-- a reload while windows were concealed would otherwise strand them, and the
-- map is empty unless the spaces backend has actually been used.
function M.sweepStashSpaces()
   if not hs.spaces then return 0 end
   local map, n = stashMap(), 0
   for screenUUID, spaceID in pairs(map) do
      if spaceExists(screenUUID, spaceID) then
         local home = hs.spaces.activeSpaceOnScreen(screenUUID)
         for _, wid in ipairs(hs.spaces.windowsForSpace(spaceID) or {}) do
            local w = hs.window.get(wid)
            if w and home then
               pcall(function() hs.spaces.moveWindowToSpace(w, home) end)
               n = n + 1
            end
         end
      else
         map[screenUUID] = nil -- removed by hand since we made it
      end
   end
   saveStashMap()
   return n
end

M.current = M.backends.hide

function M.use(name)
   local b = M.backends[name]
   if not b then return false, "unknown stash backend: " .. tostring(name) end
   M.current = b
   return true
end

function M.apply(plan, ctx)        return M.current.apply(plan, ctx) end
function M.concealNeedsRect()      return M.current.concealNeedsRect end

-- Leaving management: whatever the backend did, the window must come back.
function M.restore(win)
   pcall(function()
      local app = win:application()
      if app and app:isHidden() then app:unhide() end
   end)
   pcall(function()
      if win:isMinimized() then win:unminimize() end
   end)
   -- A backend that moved the window somewhere else has to undo that too;
   -- unhide and unminimize cannot reach a window parked on another space.
   if M.current.restore then pcall(function() M.current.restore(win) end) end
end

return M
