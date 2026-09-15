-- Logging plus the latency instrumentation DESIGN.md §10 requires.
-- The budget guard is not polish: a single stray hs.window.get() in a loop
-- costs 37ms and blows the 50ms hotkey budget, and without this it just feels
-- vaguely slow instead of pointing at the culprit.

local M = {}

local log = hs.logger.new("wm", "info")
M.log = log

M.budgetMs   = 50 -- hotkey press -> main thread released
M.slowCallMs = 10 -- warn on any single AX call slower than this

M.stats = {} -- verb name -> { n, totalMs, maxMs, overBudget }

function M.setLevel(level) log.setLogLevel(level) end

function M.d(...) log.d(...) end
function M.i(...) log.i(...) end
function M.w(...) log.w(...) end
function M.e(...) log.e(...) end

local function ms(since) return (hs.timer.absoluteTime() - since) / 1e6 end

-- Wrap a hotkey verb. Measures total main-thread time and warns over budget.
function M.verb(name, fn)
   return function(...)
      local t0 = hs.timer.absoluteTime()
      local ok, err = pcall(fn, ...)
      local took = ms(t0)

      local s = M.stats[name]
      if not s then s = { n = 0, totalMs = 0, maxMs = 0, overBudget = 0 }; M.stats[name] = s end
      s.n = s.n + 1
      s.totalMs = s.totalMs + took
      if took > s.maxMs then s.maxMs = took end

      if not ok then
         s.errors = (s.errors or 0) + 1
         log.ef("verb %s failed after %.1fms: %s", name, took, tostring(err))
         hs.alert.show("wm error in " .. name)
      elseif took > M.budgetMs then
         s.overBudget = s.overBudget + 1
         log.wf("verb %s took %.1fms (budget %dms)", name, took, M.budgetMs)
      else
         log.df("verb %s %.1fms", name, took)
      end
      return ok
   end
end

-- Wrap a single AX-touching call. Names the app so a slow app is identified
-- rather than the manager blamed for it.
function M.ax(label, who, fn)
   local t0 = hs.timer.absoluteTime()
   local ok, a, b = pcall(fn)
   local took = ms(t0)
   if took > M.slowCallMs then
      log.wf("slow AX call %s on %s: %.1fms", label, tostring(who), took)
   end
   if not ok then
      log.df("AX call %s on %s failed: %s", label, tostring(who), tostring(a))
      return nil
   end
   return a, b
end

function M.report()
   local rows = {}
   for name, s in pairs(M.stats) do
      rows[#rows + 1] = string.format(
         "  %-18s n=%-4d avg=%6.1fms max=%6.1fms over=%d%s",
         name, s.n, s.totalMs / math.max(1, s.n), s.maxMs, s.overBudget,
         s.errors and (" errors=" .. s.errors) or "")
   end
   table.sort(rows)
   return table.concat(rows, "\n")
end

return M
