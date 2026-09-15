-- Window-API cost benchmark. Answers: which calls are safe in a hotkey path?
--
-- Run:  require("tools.bench").run()   -- prints, and writes /tmp/hs-bench.json
--
-- Read-only: never moves, minimizes or focuses a window.
--
-- Measured findings that shaped wm/ (2026-09-14, 9 GUI apps / 8 windows):
--   * hs.window.get(id) costs ~28 ms  -- it is built on allWindows(). NEVER use
--     it in a hot path. Hold hs.window userdata instead.
--   * An UNSUBSCRIBED window filter re-scans on every getWindows(): ~3100 ms.
--     Subscribing is what activates the cache; after that, getWindows() is 1 ms.
--   * Per-window AX reads are cheap (frame+isMinimized < 2 ms worst case).
--   * minimize()/unminimize() block the main thread for < 0.3 ms; the Dock
--     animation is async and does not freeze Hammerspoon.

local M = {}

local function timeit(label, n, fn)
   pcall(fn) -- warmup: discard first-call AX handshake
   local t0 = hs.timer.absoluteTime()
   local ok, err
   for _ = 1, n do ok, err = pcall(fn) end
   local ms = (hs.timer.absoluteTime() - t0) / 1e6 / n
   return { label = label, ms = ms, n = n, err = (not ok) and tostring(err) or nil }
end

function M.run()
   local results = {}
   local function add(r)
      results[#results + 1] = r
      print(string.format("%-46s %9.3f ms  (n=%d)%s", r.label, r.ms, r.n,
         r.err and ("  ERR: " .. r.err) or ""))
   end

   local guiApps = 0
   for _, a in ipairs(hs.application.runningApplications()) do
      if a:kind() == 1 then guiApps = guiApps + 1 end
   end
   print(string.format("\n=== %d GUI apps, %d screens ===", guiApps, #hs.screen.allScreens()))

   -- Tier 1: local, no Accessibility IPC.
   add(timeit("screen:frame()", 50, function() return hs.screen.mainScreen():frame() end))
   add(timeit("hs.application.frontmostApplication()", 50, function()
      return hs.application.frontmostApplication() end))
   add(timeit("hs.window.focusedWindow()", 50, function() return hs.window.focusedWindow() end))

   -- Tier 2: single AX round trip on held userdata. Cheap -- this is the budget we spend.
   local w = hs.window.focusedWindow()
   if w then
      add(timeit("win:id()", 50, function() return w:id() end))
      add(timeit("win:frame()", 50, function() return w:frame() end))
      add(timeit("win:isMinimized()", 50, function() return w:isMinimized() end))
      add(timeit("win:isStandard()", 50, function() return w:isStandard() end))
      add(timeit("win:application():name()", 50, function() return w:application():name() end))
   end

   -- Tier 3: fan-out across every app. BANNED from hot paths.
   add(timeit("hs.window.allWindows()          [BANNED]", 3, function()
      return hs.window.allWindows() end))
   add(timeit("hs.window.visibleWindows()      [BANNED]", 3, function()
      return hs.window.visibleWindows() end))
   add(timeit("hs.window.get(id)               [BANNED]", 3, function()
      return hs.window.get(w and w:id() or 0) end))
   add(timeit("CURRENT clearWorkspace() scan", 3, function()
      local out = {}
      for _, win in ipairs(hs.window.visibleWindows()) do
         local f = win:frame()
         out[#out + 1] = { f.w, f.h, win:role(), win:application():name() }
      end
      return out
   end))

   -- Tier 4: the proposed architecture. A SUBSCRIBED filter, and held userdata.
   local t0 = hs.timer.absoluteTime()
   local wf = hs.window.filter.new(false):setDefaultFilter({ visible = true })
   wf:subscribe({ hs.window.filter.windowCreated, hs.window.filter.windowDestroyed,
                  hs.window.filter.windowMinimized, hs.window.filter.windowUnminimized,
                  hs.window.filter.windowFocused, hs.window.filter.windowMoved },
                function() end)
   add({ label = "filter new+subscribe (ONE TIME, deferred)",
         ms = (hs.timer.absoluteTime() - t0) / 1e6, n = 1 })

   add(timeit("wf:getWindows() [cached, subscribed]", 20, function() return wf:getWindows() end))

   local held = wf:getWindows()
   add(timeit("held userdata: frame+min, all " .. #held, 20, function()
      local out = {}
      for _, win in ipairs(held) do out[#out + 1] = { win:frame(), win:isMinimized() } end
      return out
   end))
   add(timeit("held userdata: frame+min, dirty set of 2", 20, function()
      local out = {}
      for i = 1, math.min(2, #held) do
         out[#out + 1] = { held[i]:frame(), held[i]:isMinimized() }
      end
      return out
   end))

   -- Per-app breakdown: identifies a slow app rather than blaming the manager.
   local perApp = {}
   for _, win in ipairs(held) do
      local s = hs.timer.absoluteTime()
      for _ = 1, 10 do win:frame(); win:isMinimized() end
      local ms = (hs.timer.absoluteTime() - s) / 1e6 / 10
      local ok, nm = pcall(function() return win:application():name() end)
      perApp[#perApp + 1] = { app = ok and nm or "?", ms = ms }
      print(string.format("   per-app  %-24s %9.3f ms", ok and nm or "?", ms))
   end

   wf:delete() -- a live filter costs CPU; never leak one from a benchmark

   local f = io.open("/tmp/hs-bench.json", "w")
   f:write(hs.json.encode({ guiApps = guiApps, windows = #held,
                            results = results, perApp = perApp }, true))
   f:close()
   print("\nwrote /tmp/hs-bench.json")
   return results
end

return M
