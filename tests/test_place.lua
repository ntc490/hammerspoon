package.path = "/Users/ncrapo/personal/hammerspoon/?.lua;" .. package.path
local place = require("wm.place")
local T = require("tests.harness")

local LAPTOP    = { x = 0,    y = 25, w = 1440, h = 875 }
local SECONDARY = { x = 1920, y = 0,  w = 2560, h = 1440 }
local SMALL     = { x = 0,    y = 0,  w = 800,  h = 600 }

local OPTS = { outerPadding = 16, innerPadding = 8 }

local function rect(kind, sf, extra)
   local o = { outerPadding = OPTS.outerPadding, innerPadding = OPTS.innerPadding }
   for k, v in pairs(extra or {}) do o[k] = v end
   return place.rect(kind, sf, o)
end

T.group("halves")

T.test("left and right split the screen with the inner gutter between them", function()
   local l, r = rect("left", LAPTOP), rect("right", LAPTOP)
   T.eq(l.x, 16)
   T.eq(l.w, 700)
   T.eq(r.x - (l.x + l.w), 8, "gutter between the halves")
   T.eq(r.x + r.w, LAPTOP.x + LAPTOP.w - 16, "right edge sits on the outer padding")
   T.eq(l.h, r.h)
end)

T.test("top and bottom split the screen the same way", function()
   local t, b = rect("top", LAPTOP), rect("bottom", LAPTOP)
   T.eq(t.y, 41)
   T.eq(b.y - (t.y + t.h), 8, "gutter between the halves")
   T.eq(b.y + b.h, LAPTOP.y + LAPTOP.h - 16, "bottom edge sits on the outer padding")
   T.eq(t.w, b.w)
end)

T.test("REGRESSION: right half respects the screen origin x", function()
   -- The old pushRight() computed x from frame.w alone, so on a second display
   -- it placed the window back on the primary.
   local r = rect("right", SECONDARY)
   T.ok(r.x >= SECONDARY.x, "must start within its own screen")
   T.eq(r.x + r.w, SECONDARY.x + SECONDARY.w - 16)
end)

T.test("REGRESSION: vertical halves respect the screen origin y", function()
   local t = rect("top", LAPTOP)
   T.eq(t.y, LAPTOP.y + 16, "must start below the menubar, not at 0")
end)

T.group("center and full")

T.test("center at viewRatio 1 is the full padded screen", function()
   local c, f = rect("center", LAPTOP, { viewRatio = 1 }), rect("full", LAPTOP)
   T.eq(c.x, f.x); T.eq(c.y, f.y); T.eq(c.w, f.w); T.eq(c.h, f.h)
end)

T.test("center at viewRatio < 1 is a narrower box, still centred", function()
   local c = rect("center", SECONDARY, { viewRatio = 0.5 })
   T.eq(c.w, 1280 - 32)
   local leftGap  = c.x - SECONDARY.x
   local rightGap = (SECONDARY.x + SECONDARY.w) - (c.x + c.w)
   T.eq(leftGap, rightGap, "equal margins on both sides")
end)

T.test("REGRESSION: center respects the screen origin x", function()
   -- The old pushFull() computed x as (desktop.w - w)/2, dropping desktop.x.
   local c = rect("center", SECONDARY, { viewRatio = 0.6 })
   T.ok(c.x >= SECONDARY.x, "must start within its own screen")
end)

T.group("corner")

T.test("anchored to the bottom right, inset by the outer padding", function()
   local c = rect("corner", SECONDARY, { corner = { w = 520, h = 760 } })
   T.eq(c.w, 520); T.eq(c.h, 760)
   T.eq(c.x + c.w, SECONDARY.x + SECONDARY.w - 16)
   T.eq(c.y + c.h, SECONDARY.y + SECONDARY.h - 16)
end)

T.test("a size tuned for the big monitor shrinks on a small screen", function()
   local c = rect("corner", SMALL, { corner = { w = 520, h = 760 } })
   T.eq(c.w, 800 * 0.6, "capped at a fraction of the screen width")
   T.eq(c.h, 600 * 0.95, "capped at a fraction of the screen height")
   T.ok(c.x >= SMALL.x, "stays on screen")
   T.ok(c.y >= SMALL.y, "stays on screen")
end)

T.test("a size <= 1 is read as a fraction of the screen", function()
   local c = rect("corner", LAPTOP, { corner = { w = 0.25, h = 0.5 } })
   T.eq(c.w, 360); T.eq(c.h, 437.5)
end)

T.test("no configured size falls back to a sane box", function()
   local c = rect("corner", LAPTOP)
   T.ok(c.w > 0 and c.h > 0)
   T.eq(c.x + c.w, LAPTOP.x + LAPTOP.w - 16)
end)

T.group("unknown kinds")

T.test("an unknown kind returns nil rather than a guess", function()
   T.eq(rect("diagonal", LAPTOP), nil)
end)

T.test("every advertised kind produces a rect", function()
   for _, kind in ipairs(place.KINDS) do
      local r = rect(kind, LAPTOP, { viewRatio = 1 })
      T.ok(r and r.w > 0 and r.h > 0, kind .. " must produce a usable rect")
   end
end)

T.done()
