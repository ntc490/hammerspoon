package.path = "/Users/ncrapo/personal/hammerspoon/?.lua;" .. package.path
local Strip = require("wm.strip")
local T = require("tests.harness")

local function mk(names, cols)
   local s = Strip.new(cols or 1)
   for i, n in ipairs(names) do
      s:append({ id = i, app = n, bundleID = "com.test." .. n })
   end
   return s
end

-- names of the windows currently on stage, left to right
local function stage(s)
   local out = {}
   for _, i in ipairs(s:visibleIndices()) do out[#out + 1] = s.entries[i].app end
   return out
end
local function order(s)
   local out = {}
   for _, e in ipairs(s.entries) do out[#out + 1] = e.app end
   return out
end

T.group("basics")

T.test("empty strip is safe to query", function()
   local s = Strip.new(1)
   T.ok(s:isEmpty())
   T.eq(s:activeIndex(), nil)
   T.eq(s:activeEntry(), nil)
   T.list(stage(s), {})
   T.eq(s:scroll(1), false)
   T.eq(s:rotateActiveSlot(1), false)
end)

T.test("indexOf and entryById find entries", function()
   local s = mk({ "kitty", "firefox", "teams" })
   T.eq(s:indexOf(2), 2)
   T.eq(s:entryById(2).app, "firefox")
   T.eq(s:indexOf(99), nil)
end)

T.group("viewport")

T.test("cols=1 shows one window", function()
   local s = mk({ "kitty", "firefox", "teams" }, 1)
   T.list(stage(s), { "kitty" })
end)

T.test("cols=2 shows two adjacent windows", function()
   local s = mk({ "kitty", "firefox", "teams" }, 2)
   T.list(stage(s), { "kitty", "firefox" })
end)

T.test("viewport never repeats an entry when cols exceeds count", function()
   local s = mk({ "kitty" }, 2)
   T.list(stage(s), { "kitty" })
   local s2 = mk({ "kitty", "firefox" }, 3)
   T.list(stage(s2), { "kitty", "firefox" })
end)

T.group("scroll: slides the whole viewport")

T.test("cols=1 scroll advances through the strip and wraps", function()
   local s = mk({ "kitty", "firefox", "teams" }, 1)
   s:scroll(1); T.list(stage(s), { "firefox" })
   s:scroll(1); T.list(stage(s), { "teams" })
   s:scroll(1); T.list(stage(s), { "kitty" }, "must wrap")
   s:scroll(-1); T.list(stage(s), { "teams" }, "must wrap backwards")
end)

T.test("cols=2 scroll slides both slots by one", function()
   local s = mk({ "a", "b", "c", "d" }, 2)
   T.list(stage(s), { "a", "b" })
   s:scroll(1); T.list(stage(s), { "b", "c" })
   s:scroll(1); T.list(stage(s), { "c", "d" })
end)

T.test("scroll does not reorder the strip", function()
   local s = mk({ "a", "b", "c" }, 1)
   s:scroll(1); s:scroll(1)
   T.list(order(s), { "a", "b", "c" })
end)

T.group("rotateActiveSlot: the side-by-side request")

T.test("swaps only the active slot, pinning the other", function()
   local s = mk({ "a", "b", "c", "d" }, 2)
   T.list(stage(s), { "a", "b" })
   s.active = 1
   s:rotateActiveSlot(1)
   local st = stage(s)
   T.eq(st[2], "b", "the non-active column must not move")
   T.ok(st[1] ~= "a", "the active column must have changed")
   T.eq(st[1], "c", "should pull in the next off-stage window")
end)

T.test("rotating the second slot leaves the first alone", function()
   local s = mk({ "a", "b", "c", "d" }, 2)
   s.active = 2
   s:rotateActiveSlot(1)
   local st = stage(s)
   T.eq(st[1], "a", "the non-active column must not move")
   T.eq(st[2], "c")
end)

T.test("never pulls in a window already on stage", function()
   local s = mk({ "a", "b", "c" }, 2)
   s.active = 1
   s:rotateActiveSlot(1)
   local st = stage(s)
   T.ok(st[1] ~= st[2], "the two columns must show different windows")
   T.eq(st[1], "c")
end)

T.test("cols=1: rotating does NOT reorder the strip", function()
   -- With one column there is no column to pin, so rotate == scroll. Reordering
   -- here would shift the positions hyper-tab and moveActive refer to.
   local s = mk({ "a", "b", "c", "d" }, 1)
   s:rotateActiveSlot(1)
   T.list(stage(s), { "b" })
   T.list(order(s), { "a", "b", "c", "d" }, "strip order must be untouched")
   s:rotateActiveSlot(1)
   T.list(stage(s), { "c" })
   T.list(order(s), { "a", "b", "c", "d" })
end)

T.test("cols=1: rotate and scroll agree", function()
   local a, b = mk({ "a", "b", "c", "d" }, 1), mk({ "a", "b", "c", "d" }, 1)
   for _ = 1, 3 do a:rotateActiveSlot(1); b:scroll(1) end
   T.list(stage(a), stage(b))
   T.list(order(a), order(b))
end)

T.test("no-op when everything is already on stage", function()
   local s = mk({ "a", "b" }, 2)
   T.eq(s:rotateActiveSlot(1), false)
   T.list(stage(s), { "a", "b" })
end)

T.test("cycles through every off-stage window in order, then repeats", function()
   -- REGRESSION: a naive active<->target swap oscillates a,c,a,c forever.
   local s = mk({ "a", "b", "c", "d", "e" }, 2)
   s.active = 1
   local seen = {}
   for _ = 1, 4 do
      s:rotateActiveSlot(1)
      local st = stage(s)
      seen[#seen + 1] = st[1]
      T.eq(st[2], "b", "pinned column must survive every rotation")
   end
   T.list(seen, { "c", "d", "e", "a" }, "must walk the strip, not oscillate")
end)

T.test("reverse rotation walks the other way", function()
   local s = mk({ "a", "b", "c", "d", "e" }, 2)
   s.active = 1
   local seen = {}
   for _ = 1, 4 do
      s:rotateActiveSlot(-1)
      seen[#seen + 1] = stage(s)[1]
   end
   T.list(seen, { "e", "d", "c", "a" })
end)

T.test("forward then back returns to the starting window", function()
   local s = mk({ "a", "b", "c", "d", "e" }, 2)
   s.active = 1
   s:rotateActiveSlot(1)
   s:rotateActiveSlot(-1)
   T.list(stage(s), { "a", "b" })
end)

T.group("focusSlot")

T.test("moves focus between columns", function()
   local s = mk({ "a", "b", "c" }, 2)
   T.eq(s.active, 1)
   s:focusSlot(1); T.eq(s.active, 2)
end)

T.test("scrolls when moving past the right edge", function()
   local s = mk({ "a", "b", "c" }, 2)
   s.active = 2
   s:focusSlot(1)
   T.list(stage(s), { "b", "c" }, "should have scrolled instead of overflowing")
   T.eq(s.active, 2)
end)

T.test("scrolls when moving past the left edge", function()
   local s = mk({ "a", "b", "c" }, 2)
   s.active = 1
   s:focusSlot(-1)
   T.list(stage(s), { "c", "a" })
end)

T.group("insert and remove")

T.test("insert lands right after the active slot", function()
   local s = mk({ "a", "b", "c" }, 1)
   s:scroll(1) -- active is now "b"
   s:insert({ id = 99, app = "new" })
   T.list(order(s), { "a", "b", "new", "c" })
end)

T.test("insert into an empty strip works", function()
   local s = Strip.new(1)
   s:insert({ id = 1, app = "only" })
   T.list(order(s), { "only" })
   T.eq(s:activeEntry().app, "only")
end)

T.test("removing the active entry keeps the viewport valid", function()
   local s = mk({ "a", "b", "c" }, 1)
   s:scroll(1)
   T.eq(s:activeEntry().app, "b")
   s:removeId(2)
   T.list(order(s), { "a", "c" })
   T.ok(s:activeEntry() ~= nil, "must still have an active entry")
end)

T.test("removing the last entry resets the viewport", function()
   local s = mk({ "only" }, 1)
   s:removeId(1)
   T.ok(s:isEmpty())
   T.eq(s.first, 1)
   T.eq(s:activeIndex(), nil)
end)

T.test("removing past the end clamps the viewport", function()
   local s = mk({ "a", "b", "c" }, 1)
   s:scroll(1); s:scroll(1) -- active is "c", first=3
   s:removeId(3)
   T.ok(s:activeEntry() ~= nil)
   T.ok(s.first <= s:count())
end)

T.group("moveActive: reordering")

T.test("moves the focused window along the strip and follows it", function()
   local s = mk({ "a", "b", "c" }, 1)
   T.eq(s:activeEntry().app, "a")
   s:moveActive(1)
   T.list(order(s), { "b", "a", "c" })
   T.eq(s:activeEntry().app, "a", "focus must follow the moved window")
end)

T.test("moveActive in cols=2 keeps focus on the window", function()
   local s = mk({ "a", "b", "c", "d" }, 2)
   s.active = 1
   s:moveActive(1)
   T.eq(s:activeEntry().app, "a")
end)

T.group("promote")

T.test("brings an off-stage window into the active slot", function()
   local s = mk({ "a", "b", "c", "d" }, 2)
   s.active = 1
   s:promote(4) -- "d"
   T.eq(stage(s)[1], "d")
   T.eq(stage(s)[2], "b", "other column untouched")
end)

T.test("promoting an on-stage window just moves focus", function()
   local s = mk({ "a", "b", "c" }, 2)
   s.active = 1
   s:promote(2) -- "b" is already in slot 2
   T.eq(s.active, 2)
   T.list(stage(s), { "a", "b" }, "no reordering needed")
end)

T.test("promoting an unknown id is a no-op", function()
   local s = mk({ "a", "b" }, 1)
   T.eq(s:promote(999), false)
end)

T.group("setCols")

T.test("clamps the active slot when shrinking", function()
   local s = mk({ "a", "b", "c" }, 2)
   s.active = 2
   s:setCols(1)
   T.eq(s.active, 1)
   T.eq(#stage(s), 1)
end)

T.done()
