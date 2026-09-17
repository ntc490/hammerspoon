-- The reconciler: the piece that stops the model drifting from reality.
--
-- The old config mirrored window state in globals that only its own hotkeys
-- updated, so Cmd-Tab, Dock clicks and closing windows silently desynced it.
-- Here the strip owns only ORDER and INTENT; everything else is observed
-- through one subscribed hs.window.filter and re-established on every event.
--
-- Performance rules this file must obey (DESIGN.md §10, all measured):
--   * hs.window.allWindows/visibleWindows/get are BANNED here. get(id) is 37ms.
--   * The filter MUST stay subscribed -- unsubscribed getWindows() is 3100ms.
--   * Hold hs.window userdata; never re-resolve by id.
--   * Filter construction is 3150ms, so it happens off the config-load path.

local Strip      = require("wm.strip")
local layout     = require("wm.layout")
local stash      = require("wm.stash")
local apply      = require("wm.apply")
local Membership = require("wm.membership")
local log        = require("wm.log")

local M = {}

local S = {
   cfg        = nil,
   enabled    = false,
   ready      = false,
   wf         = nil,
   members    = nil,
   strips     = {},  -- screenUUID -> Strip
   meta       = {},  -- winId -> { origFrame, app, bundleID, screenUUID }
   floating   = {},  -- winId -> true
   touched    = {},  -- winId -> abstime ns
   concealed  = {},  -- winId -> true; our model of what is off stage
   parkedMin  = {},  -- winId -> true; floating window YOU minimized, held down
   viewRatio  = {},  -- screenUUID -> number
   widths     = {},  -- screenUUID -> { fractions }
   busy       = false,
   pending    = nil,
}

M.state = S

local TOUCH_WINDOW_NS = 400e6 -- ignore our own echo events for 400ms
local COALESCE        = 0.12  -- one reconcile per burst of events

--------------------------------------------------------------------- helpers

local function touch(id) if id then S.touched[id] = hs.timer.absoluteTime() end end

local function recentlyTouched(id)
   local t = S.touched[id]
   return t and (hs.timer.absoluteTime() - t) < TOUCH_WINDOW_NS
end

local function screenUUID(win)
   local ok, scr = pcall(function() return win:screen() end)
   if not ok or not scr then return nil end
   local oku, uuid = pcall(function() return scr:getUUID() end)
   return oku and uuid or nil
end

local function screenByUUID(uuid)
   for _, scr in ipairs(hs.screen.allScreens()) do
      local ok, u = pcall(function() return scr:getUUID() end)
      if ok and u == uuid then return scr end
   end
   return nil
end

local function stripFor(uuid, create)
   if not uuid then return nil end
   if not S.strips[uuid] and create then S.strips[uuid] = Strip.new(1) end
   return S.strips[uuid]
end

local function currentUUID()
   local w = hs.window.focusedWindow()
   local u = w and screenUUID(w)
   if u then return u end
   local ok, uuid = pcall(function() return hs.screen.mainScreen():getUUID() end)
   return ok and uuid or nil
end

function M.activeStrip() return stripFor(currentUUID(), true) end
function M.activeUUID() return currentUUID() end

local function findEntry(id)
   for uuid, strip in pairs(S.strips) do
      local i = strip:indexOf(id)
      if i then return strip, i, uuid end
   end
   return nil
end
M.findEntry = findEntry

local function countForApp(bundleID)
   local n = 0
   for _, strip in pairs(S.strips) do
      for _, e in ipairs(strip.entries) do
         if e.bundleID == bundleID then n = n + 1 end
      end
   end
   return n
end

local function alert(msg)
   if S.cfg and S.cfg.alerts then hs.alert.show(msg) end
end
M.alert = alert

--------------------------------------------------------------- adopt/release

local function adopt(win, appName, bundleID, atFront)
   local id = win:id()
   if not id then return nil end
   local uuid = screenUUID(win)
   if not uuid then return nil end

   local okf, frame = pcall(function() return win:frame() end)
   S.meta[id] = {
      origFrame  = okf and frame or nil,
      app        = appName,
      bundleID   = bundleID,
      screenUUID = uuid,
   }
   S.floating[id] = nil

   local strip = stripFor(uuid, true)
   local entry = { id = id, win = win, app = appName, bundleID = bundleID }
   if atFront then
      strip:insert(entry)
      strip:promote(id)
   else
      strip:append(entry)
   end
   log.d("adopted " .. tostring(appName) .. " (" .. tostring(id) .. ")")
   return entry
end
M.adopt = adopt

-- Remove from management and put the window back where it was found.
local function release(id, restoreFrame)
   local strip, i = findEntry(id)
   local entry = strip and strip:get(i)
   if strip then strip:removeAt(i) end
   local m = S.meta[id]
   if entry and entry.win then
      stash.restore(entry.win)
      if restoreFrame and m and m.origFrame then
         pcall(function() entry.win:setFrame(m.origFrame, 0) end)
      end
      touch(id)
   end
   -- Keep app identity: a released window usually becomes floating, and
   -- protectedApps needs its bundleID. Drop only the restore geometry.
   if m then
      S.meta[id] = { app = m.app, bundleID = m.bundleID }
   end
   return entry
end
M.release = release

------------------------------------------------------------------ the stage

-- Place the strip's visible entries into their column rects and stash the rest.
local function applyStrip(uuid, strip, focusActive)
   if strip:isEmpty() then return end
   local scr = screenByUUID(uuid)
   if not scr then return end

   local sc = require("wm.config").forScreen(S.cfg, uuid)
   local ratio = S.viewRatio[uuid] or sc.viewRatio
   local rects = layout.columns(scr:frame(), {
      cols         = strip.cols,
      viewRatio    = ratio,
      widths       = S.widths[uuid],
      outerPadding = S.cfg.outerPadding,
      innerPadding = S.cfg.innerPadding,
   })

   local visSlot = {}
   for slot, idx in ipairs(strip:visibleIndices()) do visSlot[idx] = slot end

   -- Build the whole pass, then hand it to the backend in one go. The hide
   -- backend needs app-level knowledge (you cannot hide an app that still has
   -- a window on stage), which a per-window interface cannot express.
   local plan = { stage = {}, conceal = {}, activeSlot = strip.active }
   if stash.concealNeedsRect() then
      plan.concealRect = rects[math.min(strip.active, #rects)] or rects[1]
   end

   for i = 1, strip:count() do
      local e = strip:get(i)
      local slot = visSlot[i]
      local item = {
         win          = e.win,
         id           = e.id,
         bundleID     = e.bundleID,
         cellSnapping = S.cfg.cellSnappingApps[e.bundleID or ""] or false,
      }
      if slot then
         item.rect = rects[slot] or rects[#rects]
         plan.stage[#plan.stage + 1] = item
         S.concealed[e.id] = nil
      else
         plan.conceal[#plan.conceal + 1] = item
         S.concealed[e.id] = true
      end
   end

   -- Apps with a floating (deliberately unmanaged) window must never be hidden
   -- wholesale -- see stash.backends.hide.
   local protectedApps = {}
   for id in pairs(S.floating) do
      local m = S.meta[id]
      if m and m.bundleID then
         protectedApps[m.bundleID] = true
      else
         local w = S.wfIndex and S.wfIndex[id]
         if w then
            local ok, b = pcall(function() return w:application():bundleID() end)
            if ok and b then protectedApps[b] = true end
         end
      end
   end

   -- Only settle z-order when the stage actually changed. Raising on every
   -- reconcile would shove a floating window back underneath each time one
   -- fires, which is what made a popped-out window impossible to grab.
   local key = tostring(strip.activeSlot)
   for _, e in ipairs(plan.stage) do key = key .. ":" .. tostring(e.id) end
   key = key .. "/" .. tostring(strip.active)
   local stageChanged = (S.lastStageKey ~= key)
   S.lastStageKey = key
   plan.skipRaise = not stageChanged

   pcall(function()
      stash.apply(plan, {
         touch          = touch,
         tolerance      = S.cfg.frameTolerance,
         protectedApps  = protectedApps,
      })
   end)

   if focusActive then
      local e = strip:activeEntry()
      if e and e.win then
         -- Deferred only to keep focus() (which can spike to ~800ms) off the
         -- hotkey path. Z-order is already correct from the backend's raise, so
         -- this no longer causes a visible change.
         S.focusTimer = hs.timer.doAfter(0.05, function()
            pcall(function() e.win:focus() end)
            touch(e.id)
         end)
      end
   end
end
M.applyStrip = applyStrip

---------------------------------------------------------------- reconcile

-- Full pass. Measured at ~4ms for 8 windows on held userdata, comfortably
-- inside the 50ms budget, so the dirty-set optimisation in the design is not
-- needed yet -- simpler code wins until the numbers say otherwise.
local function reconcile(reason, focusActive)
   if not S.enabled or not S.ready or S.busy then return end
   S.busy = true

   local okAll, err = pcall(function()
      local wins = S.wf:getWindows() -- cached: ~1.8ms
      local live = {}
      for _, w in ipairs(wins) do
         local id = w:id()
         if id then live[id] = w end
      end
      S.wfIndex = live
      S.members:pruneExcluded(live)

      -- 1. drop entries whose windows are gone
      for uuid, strip in pairs(S.strips) do
         for i = strip:count(), 1, -1 do
            local e = strip:get(i)
            if not live[e.id] then
               strip:removeAt(i)
               S.meta[e.id] = nil
               log.d("dropped dead window " .. tostring(e.app))
            else
               e.win = live[e.id] -- refresh userdata, never re-resolve by id
            end
         end
         if strip:isEmpty() then S.strips[uuid] = nil end
      end

      -- 2. classify anything new
      for id, w in pairs(live) do
         if not findEntry(id) and S.floating[id] then
            -- A floating window still needs its app recorded: protectedApps is
            -- what stops app:hide() from hiding a window you deliberately
            -- parked, and release() clears meta when a window leaves the strip.
            -- Without this the parked window's own app gets hidden out from
            -- under it.
            local m = S.meta[id]
            if not (m and m.bundleID) then
               local _, appName, bundleID = S.members:classify(w)
               S.meta[id] = { app = appName, bundleID = bundleID,
                              origFrame = m and m.origFrame or nil }
            end
         elseif not findEntry(id) and not S.floating[id] then
            local cls, appName, bundleID = S.members:classify(w)
            if cls == Membership.MANAGED then
               if S.cfg.maxPerApp > 0 and countForApp(bundleID) >= S.cfg.maxPerApp then
                  S.floating[id] = true
                  log.d("floating extra window of " .. tostring(appName) .. " (maxPerApp)")
               else
                  adopt(w, appName, bundleID, false)
               end
            elseif cls == Membership.FLOATING then
               S.floating[id] = true
               if not S.meta[id] then
                  S.meta[id] = { app = appName, bundleID = bundleID }
               end
            end
         end
      end

      -- 2b. INVARIANT: never leave a window concealed that we no longer manage.
      --     Windows dropped past maxPerApp, excluded with hyper-x, or orphaned
      --     by a strip rebuild would otherwise sit minimized in the Dock
      --     forever -- the pile you end up clicking through by hand.
      for id in pairs(S.concealed) do
         if not findEntry(id) then
            -- A floating window is deliberately unmanaged: if you popped it out
            -- and minimized it yourself, that is your decision, not an orphan
            -- to clean up. Restoring it here is what made a parked window
            -- un-minimize itself.
            if not S.floating[id] then
               local w = live[id]
               if w then
                  stash.restore(w)
                  touch(id)
                  log.d("restored orphaned concealed window " .. tostring(id))
               end
            end
            S.concealed[id] = nil
         end
      end

      -- 2c. Hold down a floating window you minimized yourself.
      --     Observed, not event-driven: our own operations set the touch guard,
      --     and some apps (kitty) restore their minimized windows in reaction,
      --     so the event for it is indistinguishable from our own echo.
      local focusedNow = hs.window.focusedWindow()
      local focusedId = focusedNow and focusedNow:id() or nil
      for id in pairs(S.floating) do
         local w = live[id]
         if not w or findEntry(id) then
            S.parkedMin[id] = nil
         else
            local mini = false
            pcall(function() mini = w:isMinimized() end)
            if mini then
               S.parkedMin[id] = true          -- you put it away; remember that
            elseif S.parkedMin[id] then
               if focusedId == id then
                  S.parkedMin[id] = nil        -- you brought it back; let go
               else
                  pcall(function() w:minimize() end)
                  touch(id)
                  log.d("re-minimized parked window " .. tostring(id))
               end
            end
         end
      end

      -- 3. put the stage in order
      if not S.suspendApply then
         for uuid, strip in pairs(S.strips) do
            applyStrip(uuid, strip, focusActive)
         end
      end
   end)

   S.busy = false
   if not okAll then log.e("reconcile(" .. tostring(reason) .. ") failed: " .. tostring(err)) end
end
M.reconcile = reconcile

local function scheduleReconcile(reason)
   if S.pending then S.pending:stop() end
   S.pending = hs.timer.doAfter(COALESCE, function()
      S.pending = nil
      reconcile(reason, false)
   end)
end
M.scheduleReconcile = scheduleReconcile

------------------------------------------------------------------- events

local function onEvent(win, appName, event)
   if not S.enabled or not S.ready then return end
   local ok, id = pcall(function() return win and win:id() end)
   if not ok then return end

   -- The touch guard exists to stop us misreading our own echo as user intent.
   -- It must NOT skip reconciliation: an app can change its own windows in
   -- reaction to what we just did (kitty restores minimized siblings when its
   -- other windows are minimized), and that drift still has to be repaired.
   local echo = id and recentlyTouched(id)

   if not echo then
      if event == hs.window.filter.windowCreated then
         local title = ""
         pcall(function() title = tostring(win:title()):sub(1, 40) end)
         log.i(string.format("window CREATED: %s %q (managed=%s, strip=%d)",
            tostring(appName), title, tostring(S.enabled),
            (function() local n = 0
               for _, st in pairs(S.strips) do n = n + st:count() end
               return n end)()))
      end

      -- You minimized a window you had already popped out of the rotation.
      -- Recorded here as well as by observation in reconcile(), because some
      -- apps restore the window before the next reconcile gets to look at it.
      if event == hs.window.filter.windowMinimized and id and S.floating[id] then
         S.parkedMin[id] = true
         log.d("parked (minimized while floating): " .. tostring(id))
      end

      -- You brought a parked window back yourself: stop holding it down.
      if event == hs.window.filter.windowFocused and id and S.parkedMin[id] then
         S.parkedMin[id] = nil
         log.d("unparked (you focused it): " .. tostring(id))
      end

      if event == hs.window.filter.windowFocused and id then
         local strip, i = findEntry(id)
         if strip then
            if not strip:isVisible(i) then
               strip:promote(id)
               log.d("promoted externally-focused " .. tostring(appName))
            else
               for slot, idx in ipairs(strip:visibleIndices()) do
                  if idx == i then strip.active = slot break end
               end
            end
         end
      end
   end

   scheduleReconcile(event)
end

------------------------------------------------------------------ lifecycle

-- Constructing the filter costs ~3.15s and freezes the main thread, so it never
-- runs on the load path -- and, for the same reason, a rebuild is something you
-- ask for rather than something that happens to you.
local function buildFilter(cfg, onReady)
   local t0 = hs.timer.absoluteTime()

   -- A replaced filter must let go of its subscriptions, or the old one keeps
   -- delivering events into onEvent alongside the new one.
   if S.wf then pcall(function() S.wf:unsubscribeAll() end) end

   -- setDefaultFilter{} and NOT {visible=true}: stashed windows are
   -- minimized, and a visible-only filter drops them, losing the rotation.
   S.wf = hs.window.filter.new(false):setDefaultFilter({})
   for name in pairs(cfg.ignoreApps) do S.wf:rejectApp(name) end

   -- Subscribing is what turns on the incremental cache. Without it every
   -- getWindows() re-scans and costs 3100ms.
   -- Deliberately narrow. Every subscribed event type costs main-thread work
   -- inside the filter when it fires, and our own minimize/unminimize
   -- generate bursts of them. windowVisible/windowNotVisible are redundant
   -- with windowMinimized/windowUnminimized for our purposes and double the
   -- per-rotation event load.
   S.wf:subscribe({
      hs.window.filter.windowCreated,
      hs.window.filter.windowDestroyed,
      hs.window.filter.windowMinimized,
      hs.window.filter.windowUnminimized,
      hs.window.filter.windowFocused,
   }, onEvent)

   S.ready = true
   local ms = (hs.timer.absoluteTime() - t0) / 1e6
   log.i(string.format("window inventory ready in %.0fms", ms))
   if onReady then onReady(ms) end
end

-- hs.window.filter loses an app silently. It fails to attach the per-app
-- watcher -- the console shows "Unable to fetch NSRunningApplication for pid N"
-- and "wfilter: <app> (0) is STILL not registered" -- and that app's windows
-- never enter the inventory again. Because the manager only ever looks at the
-- filter, such a window is not floating and not excluded: it does not exist.
-- The strip quietly shrinks to whatever survived, rotation becomes a no-op on a
-- one-entry strip, and the only cure is a reload you have to think to do.
--
-- Observed 2026-09-16/17 for Firefox, kitty and Teams in turn, each time
-- shortly after a burst of screen layout changes -- i.e. dock/undock.
--
-- Checked against the ROSTER only: that is a handful of bundle IDs, where
-- hs.window.allWindows() is a ~28ms full scan we would rather not run on a
-- timer. Returns a list of app names the filter cannot see.
function M.checkFilterHealth()
   if not S.ready or not S.wf then return {} end

   local live = {}
   for _, w in ipairs(S.wf:getWindows()) do
      local id = w:id()
      if id then live[id] = true end
   end

   local missing = {}
   for bundleID in pairs(S.cfg.rosterSet or {}) do
      local app = hs.application.get(bundleID)
      if app then
         local okw, wins = pcall(function() return app:allWindows() end)
         if okw and wins then
            for _, w in ipairs(wins) do
               local id = w:id()
               local oks, std = pcall(function() return w:isStandard() end)
               if id and oks and std and not live[id] then
                  missing[#missing + 1] = app:name() or bundleID
                  break -- one report per app is enough
               end
            end
         end
      end
   end
   return missing
end

-- Detection is worth running at more than one moment. Of the five losses seen
-- in the console so far, three followed a dock/undock, one followed windows
-- being moved between spaces, and one had no identified trigger at all -- so a
-- screen-change hook alone would miss cases. Pressing hyper-1 is the other
-- moment you actually care whether the inventory is complete.
function M.warnIfFilterLost(delay)
   if S.healthTimer then S.healthTimer:stop() end
   S.healthTimer = hs.timer.doAfter(delay or 0.4, function()
      local missing = M.checkFilterHealth()
      if #missing > 0 then
         local names = table.concat(missing, ", ")
         log.w("window filter lost " .. names .. " -- shyper-w rebuilds it")
         alert("wm: lost " .. names .. " - shyper-w to rebuild")
      end
   end)
end

-- Rebuilds the inventory without a full config reload. Deliberately manual
-- (shyper-w): it blocks Hammerspoon for ~3s, which is not something to inflict
-- on you automatically in the middle of typing.
function M.rebuildFilter()
   if not S.cfg then return false end
   S.ready = false
   alert("wm: rebuilding inventory...")
   -- Off this call so the alert actually paints before the freeze. Retained,
   -- because an unreferenced hs.timer is collected before it fires.
   S.rebuildTimer = hs.timer.doAfter(0.05, function()
      buildFilter(S.cfg, function(ms)
         alert(string.format("wm: inventory rebuilt (%.0fms)", ms))
         if S.enabled then scheduleReconcile("rebuildFilter") end
      end)
   end)
   return true
end

function M.start(cfg, onReady)
   S.cfg = cfg
   S.members = Membership.new(cfg)
   stash.use(cfg.stashBackend)
   log.setLevel(cfg.logLevel)
   log.budgetMs = cfg.budgetMs

   -- Bring home anything a previous run parked on a stash space. A reload while
   -- windows were concealed would otherwise leave them on a desktop the manager
   -- no longer knows about. No-op unless the spaces backend has been used.
   local swept = stash.sweepStashSpaces()
   if swept > 0 then log.i("swept " .. swept .. " window(s) off the stash space") end

   -- Filter construction costs ~3.15s. Off the load path, or every hyper-R
   -- reload freezes Hammerspoon for three seconds.
   -- The timer MUST be retained: an unreferenced hs.timer is garbage collected
   -- before it fires, and the inventory silently never gets built.
   S.startTimer = hs.timer.doAfter(0.5, function()
      buildFilter(cfg, onReady)
   end)

   S.screenWatcher = hs.screen.watcher.newWithActiveScreen(function()
      log.i("screen layout changed")
      S.strips = {}
      scheduleReconcile("screenChange")

      -- Dock/undock is the main trigger. Check once the layout has settled --
      -- a burst of screen events fires several of these, and only the last
      -- one should do the work.
      M.warnIfFilterLost(3.0)
   end)
   S.screenWatcher:start()
end

function M.isReady() return S.ready end
function M.isEnabled() return S.enabled end

function M.enable(cols)
   if not S.ready then
      alert("wm: still starting up")
      return false
   end
   S.enabled = true
   local focused = hs.window.focusedWindow()

   -- Build the strips without touching any window yet, so the focused window
   -- can be promoted before anything is placed. One pass, not two.
   S.suspendApply = true
   reconcile("enable:scan", false)
   S.suspendApply = false

   if cols then
      for _, st in pairs(S.strips) do st:setCols(cols) end
   end
   if focused and focused:id() then
      local st = select(1, findEntry(focused:id()))
      if st then st:promote(focused:id()) end
   end

   for uuid, st in pairs(S.strips) do applyStrip(uuid, st, true) end
   return true
end

function M.disable()
   S.enabled = false
   if S.pending then S.pending:stop(); S.pending = nil end
   local focused = hs.window.focusedWindow()

   for uuid, strip in pairs(S.strips) do
      for _, e in ipairs(strip.entries) do
         local m = S.meta[e.id]
         stash.restore(e.win)
         if m and m.origFrame then
            local win, frame = e.win, m.origFrame
            S.restoreTimers = S.restoreTimers or {}
            S.restoreTimers[#S.restoreTimers + 1] = hs.timer.doAfter(
               apply.UNSTASH_DELAY, function()
                  pcall(function() win:setFrame(frame, 0) end)
               end)
         end
         touch(e.id)
      end
   end
   -- Anything we concealed that is no longer in a strip must still come back,
   -- or it is stranded in the Dock with nothing left to restore it.
   for id in pairs(S.concealed) do
      local w = S.wfIndex and S.wfIndex[id]
      if w then stash.restore(w) end
      S.concealed[id] = nil
   end

   S.parkedMin = {}

   -- membership survives the toggle; only the layout is undone
   if focused then
      S.refocusTimer = hs.timer.doAfter(apply.UNSTASH_DELAY * 2, function()
         pcall(function() focused:focus() end)
      end)
   end
end

function M.members() return S.members end
function M.cfg() return S.cfg end
function M.touch(id) touch(id) end
function M.floatingIds() return S.floating end
function M.setFloating(id, v) S.floating[id] = v end
function M.strips() return S.strips end
function M.meta() return S.meta end

return M
