-- Membership (DESIGN.md §4): which windows are in the rotation at all.
--
--   managed  -- in the strip; rotates, gets framed, gets stashed
--   floating -- known, deliberately not managed; NEVER minimized or moved
--   ignored  -- not a real window, or an app we never touch
--
-- Membership is DECLARED (a roster of bundle IDs in config) rather than
-- SNAPSHOTTED from whatever happened to be visible, so it is stable across
-- sessions and you never prune Activity Monitor out of your rotation again.

local M = {}
M.__index = M

M.MANAGED  = "managed"
M.FLOATING = "floating"
M.IGNORED  = "ignored"

local SETTINGS_KEY  = "wm.membership.adhocApps"
local EXCLUDED_KEY  = "wm.membership.excluded"

function M.new(cfg)
   local self = setmetatable({
      cfg        = cfg,
      adhocApps  = {}, -- bundleID -> true; survives reloads
      adhocIds   = {}, -- window id -> true; this session only
      excluded   = {}, -- window id -> true; hyper-x, this session only
   }, M)
   self:load()
   return self
end

function M:load()
   local saved = hs.settings.get(SETTINGS_KEY)
   if type(saved) == "table" then
      for _, b in ipairs(saved) do self.adhocApps[b] = true end
   end
   -- Exclusions persist too: you pop a window out of the strip, park it in a
   -- corner, and it must still be parked after a config reload. Ids are stable
   -- for the life of a window, so this survives a reload but not the app
   -- quitting -- which is the right scope.
   local ex = hs.settings.get(EXCLUDED_KEY)
   if type(ex) == "table" then
      for _, id in ipairs(ex) do self.excluded[tonumber(id) or id] = true end
   end
end

function M:saveExcluded()
   local list = {}
   for id in pairs(self.excluded) do list[#list + 1] = id end
   table.sort(list)
   hs.settings.set(EXCLUDED_KEY, list)
end

-- Drop ids whose windows are really gone, so the list cannot grow without
-- bound. Requires several consecutive misses: the window filter is a live
-- cache and a window can briefly drop out of it while being hidden or
-- minimized. Pruning on a single miss silently un-excluded parked windows.
local PRUNE_AFTER_MISSES = 5

function M:pruneExcluded(liveIds)
   self.missed = self.missed or {}
   local changed = false
   for id in pairs(self.excluded) do
      if liveIds[id] then
         self.missed[id] = nil
      else
         local n = (self.missed[id] or 0) + 1
         self.missed[id] = n
         if n >= PRUNE_AFTER_MISSES then
            self.excluded[id] = nil
            self.missed[id] = nil
            changed = true
         end
      end
   end
   if changed then self:saveExcluded() end
end

function M:save()
   local list = {}
   for b in pairs(self.adhocApps) do list[#list + 1] = b end
   table.sort(list)
   hs.settings.set(SETTINGS_KEY, list)
end

-- Cheap structural rejection. Every call here is on held userdata and measured
-- well under 0.1ms, so this is safe to run per window per reconcile.
function M:isRealWindow(win)
   if not win then return false end
   local ok, standard = pcall(function() return win:isStandard() end)
   if not ok or not standard then return false end
   local okf, full = pcall(function() return win:isFullScreen() end)
   if okf and full then return false end
   return true
end

function M:appName(win)
   local ok, app = pcall(function() return win:application() end)
   if not ok or not app then return nil, nil end
   local okn, name = pcall(function() return app:name() end)
   local okb, bid = pcall(function() return app:bundleID() end)
   return okn and name or nil, okb and bid or nil
end

-- Returns state, appName, bundleID
function M:classify(win)
   if not self:isRealWindow(win) then return M.IGNORED end

   local name, bundleID = self:appName(win)
   if not name then return M.IGNORED end
   if self.cfg.ignoreApps[name] then return M.IGNORED, name, bundleID end

   if bundleID and self.cfg.alwaysFloatSet
      and self.cfg.alwaysFloatSet[bundleID] then
      return M.FLOATING, name, bundleID
   end

   local id = win:id()
   if id and self.excluded[id] then return M.FLOATING, name, bundleID end

   if (bundleID and self.cfg.rosterSet[bundleID])
      or (bundleID and self.adhocApps[bundleID])
      or (id and self.adhocIds[id]) then
      return M.MANAGED, name, bundleID
   end

   return M.FLOATING, name, bundleID
end

-- hyper-a: include this window even though it isn't on the roster.
function M:include(win, alsoApp)
   local id = win:id()
   if not id then return false end
   self.excluded[id] = nil
   self:saveExcluded()
   self.adhocIds[id] = true
   if alsoApp then
      local _, bundleID = self:appName(win)
      if bundleID then
         self.adhocApps[bundleID] = true
         self:save()
      end
   end
   return true
end

-- hyper-x: take this window out of the rotation; it floats where it stands.
function M:exclude(win)
   local id = win:id()
   if not id then return false end
   self.adhocIds[id] = nil
   self.excluded[id] = true
   self:saveExcluded()
   return true
end

function M:clearAdhoc()
   self.adhocApps = {}
   self.adhocIds = {}
   self.excluded = {}
   self:save()
   self:saveExcluded()
end

function M:describe()
   local apps = {}
   for b in pairs(self.cfg.rosterSet) do apps[#apps + 1] = b .. " (roster)" end
   for b in pairs(self.adhocApps) do apps[#apps + 1] = b .. " (added)" end
   table.sort(apps)
   return apps
end

return M
