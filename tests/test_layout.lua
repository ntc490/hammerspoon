package.path = "/Users/ncrapo/personal/hammerspoon/?.lua;" .. package.path
local layout = require("wm.layout")
local T = require("tests.harness")

-- A secondary display to the right of the primary: x=1920. The old config
-- computed x from screenFrame.w alone and put windows on the wrong screen.
local LAPTOP    = { x = 0,    y = 25, w = 1920, h = 1055 }
local SECONDARY = { x = 1920, y = 0,  w = 2560, h = 1440 }

T.group("viewRect")

T.test("full ratio spans the whole screen", function()
   local v = layout.viewRect(LAPTOP, 1)
   T.eq(v.x, 0); T.eq(v.w, 1920); T.eq(v.y, 25); T.eq(v.h, 1055)
end)

T.test("partial ratio is centred on the screen", function()
   local v = layout.viewRect(LAPTOP, 0.5)
   T.eq(v.w, 960); T.eq(v.x, 480)
end)

T.test("REGRESSION: view respects screen origin x", function()
   local v = layout.viewRect(SECONDARY, 0.5)
   T.eq(v.w, 1280)
   T.eq(v.x, 1920 + 640) -- must be offset by the screen's own x
   T.ok(v.x >= SECONDARY.x, "view must start within its own screen")
end)

T.group("columns")

T.test("single column, no padding, fills the view", function()
   local r = layout.columns(LAPTOP, { cols = 1, viewRatio = 1 })
   T.eq(#r, 1); T.eq(r[1].x, 0); T.eq(r[1].w, 1920); T.eq(r[1].h, 1055)
end)

T.test("outer padding insets all four sides", function()
   local r = layout.columns(LAPTOP, { cols = 1, viewRatio = 1, outerPadding = 16 })
   T.eq(r[1].x, 16); T.eq(r[1].y, 41)
   T.eq(r[1].w, 1920 - 32); T.eq(r[1].h, 1055 - 32)
end)

T.test("two equal columns tile the box with inner padding between", function()
   local r = layout.columns(LAPTOP, { cols = 2, viewRatio = 1,
                                      outerPadding = 16, innerPadding = 8 })
   T.eq(#r, 2)
   T.eq(r[1].x, 16)
   T.eq(r[1].w, (1920 - 32 - 8) / 2)
   T.eq(r[2].x, r[1].x + r[1].w + 8)
   T.eq(r[2].x + r[2].w, 1920 - 16) -- right edge lands exactly on the box
   T.ok(r[1].x + r[1].w <= r[2].x, "columns must not overlap")
end)

T.test("uneven widths split proportionally", function()
   local r = layout.columns(LAPTOP, { cols = 2, viewRatio = 1, widths = { 0.7, 0.3 } })
   T.near(r[1].w / (r[1].w + r[2].w), 0.7, 0.001)
end)

T.test("widths are normalised when they do not sum to 1", function()
   local r = layout.columns(LAPTOP, { cols = 2, viewRatio = 1, widths = { 3, 1 } })
   T.near(r[1].w / (r[1].w + r[2].w), 0.75, 0.001)
end)

T.test("REGRESSION: two columns on a secondary display stay on it", function()
   local r = layout.columns(SECONDARY, { cols = 2, viewRatio = 2/3,
                                         outerPadding = 16, innerPadding = 8 })
   for i, rect in ipairs(r) do
      T.ok(rect.x >= SECONDARY.x,
           ("column %d starts at %.0f, before screen x=%d"):format(i, rect.x, SECONDARY.x))
      T.ok(rect.x + rect.w <= SECONDARY.x + SECONDARY.w,
           ("column %d overflows the right edge"):format(i))
   end
end)

T.test("REGRESSION: y derives from screen origin, not zero", function()
   local r = layout.columns(LAPTOP, { cols = 1, viewRatio = 1 })
   T.eq(r[1].y, 25) -- below the menu bar, not 0
end)

T.test("narrow view is centred and never exceeds the screen", function()
   for _, ratio in ipairs({ 0.33, 0.5, 0.66, 1 }) do
      local r = layout.columns(SECONDARY, { cols = 1, viewRatio = ratio, outerPadding = 16 })
      T.ok(r[1].x >= SECONDARY.x, "ratio " .. ratio .. ": left edge on screen")
      T.ok(r[1].x + r[1].w <= SECONDARY.x + SECONDARY.w, "ratio " .. ratio .. ": right edge on screen")
   end
end)

T.group("nextPreset")

T.test("cycles forward and wraps", function()
   local p = { 1.0, 0.66, 0.5 }
   T.eq(layout.nextPreset(p, 1.0, 1), 0.66)
   T.eq(layout.nextPreset(p, 0.66, 1), 0.5)
   T.eq(layout.nextPreset(p, 0.5, 1), 1.0)
end)

T.test("cycles backward and wraps", function()
   local p = { 1.0, 0.66, 0.5 }
   T.eq(layout.nextPreset(p, 1.0, -1), 0.5)
end)

T.test("snaps to nearest when current is not a preset", function()
   T.eq(layout.nextPreset({ 1.0, 0.66, 0.5 }, 0.64, 1), 0.5)
end)

T.group("framesMatch")

T.test("tolerates terminal cell snapping", function()
   T.ok(layout.framesMatch({x=0,y=0,w=800,h=600}, {x=0,y=0,w=793,h=588}, 20))
   T.ok(not layout.framesMatch({x=0,y=0,w=800,h=600}, {x=0,y=0,w=700,h=600}, 20))
end)

T.done()
