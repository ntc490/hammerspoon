-- Frame math for the hyper-w placement layer: the "shove this window over
-- there" keys from the pre-rework config, restored. Pure -- no `hs.*` calls, so
-- it is testable under plain `lua`. See tests/test_place.lua.
--
-- These are deliberately NOT strip operations. A placement sets a frame and
-- nothing else: no membership change, no float toggle, no promotion. On a
-- window that is still in the rotation the next reconcile pulls it back to its
-- column -- so placement is for floating windows (hyper-u) and for when
-- management is off (hyper-0). That is the chosen trade: a placement key can
-- never surprise you by quietly unmanaging something.
--
-- Every rect is computed from screenFrame.x/.y, never from .w/.h alone. The old
-- pushRight() and pushFull() both derived x from .w, which put the window on
-- the wrong display as soon as a second screen existed.

local M = {}

local function clamp(v, lo, hi) return math.max(lo, math.min(v, hi)) end

-- A dimension written either as absolute pixels or, when <= 1, as a fraction of
-- the screen. The corner size is tuned for a big monitor, so it is also capped
-- at a fraction of whatever screen it lands on -- on the laptop it shrinks
-- instead of hanging off the edge.
local function span(v, whole, maxFrac, fallbackFrac)
   if not v or v <= 0 then return whole * fallbackFrac end
   local px = (v <= 1) and (whole * v) or v
   return clamp(px, 120, whole * maxFrac)
end

local function cornerRect(sf, o, corner)
   local w = span(corner and corner.w, sf.w, 0.6,  0.3)
   local h = span(corner and corner.h, sf.h, 0.95, 0.8)
   return { x = sf.x + sf.w - o - w,
            y = sf.y + sf.h - o - h,
            w = w, h = h }
end

M.KINDS = { "left", "right", "top", "bottom", "center", "full", "corner" }

-- kind -> rect on `sf` (an hs.screen:frame(), so menubar and Dock are already
-- excluded). opts: outerPadding, innerPadding, viewRatio, corner = {w,h}.
-- Returns nil for an unknown kind, so the caller can alert rather than guess.
function M.rect(kind, sf, opts)
   opts = opts or {}
   local o = opts.outerPadding or 0
   local i = opts.innerPadding or 0

   -- The two halves share the inner gutter, exactly as two managed columns do.
   local halfW = (sf.w - (2 * o) - i) / 2
   local halfH = (sf.h - (2 * o) - i) / 2
   local full  = { x = sf.x + o, y = sf.y + o, w = sf.w - (2 * o), h = sf.h - (2 * o) }

   if kind == "left" then
      return { x = full.x, y = full.y, w = halfW, h = full.h }

   elseif kind == "right" then
      return { x = sf.x + sf.w - o - halfW, y = full.y, w = halfW, h = full.h }

   elseif kind == "top" then
      return { x = full.x, y = full.y, w = full.w, h = halfH }

   elseif kind == "bottom" then
      return { x = full.x, y = sf.y + sf.h - o - halfH, w = full.w, h = halfH }

   elseif kind == "center" then
      -- The same box a single managed column gets, so centering a floating
      -- window lines it up exactly with the stage rather than near it. On an
      -- ultrawide (viewRatio < 1) this is the old pushFull() behaviour, driven
      -- by config instead of an `isWideScreen` global.
      local ratio = clamp(opts.viewRatio or 1, 0.1, 1)
      local w = sf.w * ratio
      return { x = sf.x + ((sf.w - w) / 2) + o, y = full.y,
               w = w - (2 * o), h = full.h }

   elseif kind == "full" then
      return full

   elseif kind == "corner" then
      return cornerRect(sf, o, opts.corner)
   end

   return nil
end

return M
