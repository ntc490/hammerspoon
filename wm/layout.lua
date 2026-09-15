-- Frame math: screen -> view rect -> column rects. Pure -- no `hs.*` calls, so
-- it is testable under plain `lua`. See tests/test_layout.lua.
--
-- Three nested steps, which keeps the two different "width" knobs separate:
--   1. screen frame   -- from hs.screen:frame(), already excludes menubar/Dock
--   2. view rect      -- `viewRatio` of screen width, horizontally centred.
--                        This is the ultrawide "don't span the whole monitor".
--   3. column rects   -- the view split among N columns by `widths` fractions
--
-- Every rect is computed from screenFrame.x/.y, never from .w/.h alone. That is
-- the bug class that made the old config place windows on the wrong display.

local M = {}

local function clamp(v, lo, hi) return math.max(lo, math.min(v, hi)) end

-- The managed region of a screen: a centred slice of width `viewRatio`.
function M.viewRect(screenFrame, viewRatio)
   local ratio = clamp(viewRatio or 1, 0.1, 1)
   local w = screenFrame.w * ratio
   return {
      x = screenFrame.x + (screenFrame.w - w) / 2,
      y = screenFrame.y,
      w = w,
      h = screenFrame.h,
   }
end

-- Normalise column width fractions to sum to 1.
function M.normalizeWidths(widths, cols)
   local out = {}
   if widths and #widths >= cols then
      local sum = 0
      for i = 1, cols do sum = sum + (widths[i] or 0) end
      if sum > 0 then
         for i = 1, cols do out[i] = (widths[i] or 0) / sum end
         return out
      end
   end
   for i = 1, cols do out[i] = 1 / cols end
   return out
end

-- Rects for each column, left to right.
-- opts: viewRatio, cols, widths, outerPadding, innerPadding
function M.columns(screenFrame, opts)
   opts = opts or {}
   local cols   = math.max(1, opts.cols or 1)
   local outer  = opts.outerPadding or 0
   local inner  = opts.innerPadding or 0
   local view   = M.viewRect(screenFrame, opts.viewRatio)
   local widths = M.normalizeWidths(opts.widths, cols)

   -- usable box inside the view, after outer padding on all four sides
   local boxX = view.x + outer
   local boxY = view.y + outer
   local boxW = view.w - (2 * outer)
   local boxH = view.h - (2 * outer)

   -- horizontal space available to the columns themselves
   local avail = boxW - (inner * (cols - 1))
   if avail < 1 then avail = boxW end

   local rects, x = {}, boxX
   for i = 1, cols do
      local w = avail * widths[i]
      -- last column absorbs rounding so the right edge lands exactly on the box
      if i == cols then w = (boxX + boxW) - x end
      rects[i] = { x = x, y = boxY, w = w, h = boxH }
      x = x + w + inner
   end
   return rects, view
end

-- Cycle a value through a preset list, returning the next one after `current`.
-- Used by the width-preset key; tolerant of `current` not being in the list.
function M.nextPreset(presets, current, dir)
   if not presets or #presets == 0 then return current end
   local idx, best = 1, math.huge
   for i, p in ipairs(presets) do
      local d = math.abs(p - (current or presets[1]))
      if d < best then best, idx = d, i end
   end
   local n = #presets
   local nxt = ((idx - 1 + ((dir or 1) >= 0 and 1 or -1)) % n) + 1
   return presets[nxt]
end

-- Do two rects match within tolerance? Terminals snap to character cells, so an
-- exact comparison never converges (DESIGN.md §11).
function M.framesMatch(a, b, tol)
   if not a or not b then return false end
   tol = tol or 20
   return math.abs(a.x - b.x) <= tol and math.abs(a.y - b.y) <= tol
      and math.abs(a.w - b.w) <= tol and math.abs(a.h - b.h) <= tol
end

return M
