-- Tiny test harness so wm/strip.lua and wm/layout.lua can be checked with plain
-- `lua`, without Hammerspoon. Run: make test  (or tests/run.sh)
local T = { pass = 0, fail = 0, failures = {}, currentGroup = "" }

function T.group(name)
   T.currentGroup = name
   print("\n" .. name)
end

function T.test(name, fn)
   local ok, err = pcall(fn)
   if ok then
      T.pass = T.pass + 1
      print("  ok   " .. name)
   else
      T.fail = T.fail + 1
      local label = T.currentGroup .. " / " .. name
      T.failures[#T.failures + 1] = label .. "\n       " .. tostring(err)
      print("  FAIL " .. name .. "\n       " .. tostring(err))
   end
end

local function fmt(v)
   if type(v) == "number" and v ~= math.floor(v) then return string.format("%.4f", v) end
   return tostring(v)
end

function T.ok(cond, msg)
   if not cond then error(msg or "expected truthy", 2) end
end

function T.eq(got, want, msg)
   if got ~= want then
      error((msg and (msg .. ": ") or "") ..
            ("expected %s, got %s"):format(fmt(want), fmt(got)), 2)
   end
end

function T.near(got, want, tol, msg)
   tol = tol or 0.0001
   if math.abs(got - want) > tol then
      error((msg and (msg .. ": ") or "") ..
            ("expected %s +/- %s, got %s"):format(fmt(want), fmt(tol), fmt(got)), 2)
   end
end

function T.list(got, want, msg)
   local g = table.concat(got, ",")
   local w = table.concat(want, ",")
   if g ~= w then
      error((msg and (msg .. ": ") or "") .. ("expected [%s], got [%s]"):format(w, g), 2)
   end
end

function T.done()
   print(("\n%d passed, %d failed"):format(T.pass, T.fail))
   if T.fail > 0 then
      print("\nFAILURES:")
      for _, f in ipairs(T.failures) do print("  " .. f) end
      os.exit(1)
   end
   os.exit(0)
end

return T
