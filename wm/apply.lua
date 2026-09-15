-- Moving windows, with the two async hazards handled (DESIGN.md §11).
--
--  1. unminimize() returns before the window is actually back, so a setFrame
--     immediately after is dropped. Newly unstashed windows get their frame on
--     a short delay instead.
--  2. Terminals resize in character cells, so the frame you ask for is never
--     the frame you get. Verification happens ONCE, later, with tolerance --
--     never as a synchronous spin loop, which would never converge.

local layout = require("wm.layout")
local log    = require("wm.log")

local M = {}

-- Deferred callbacks keep a reference here: an unretained hs.timer is garbage
-- collected before it fires, which silently drops the work.
M._timers = {}

local function defer(sec, fn)
   local t
   t = hs.timer.doAfter(sec, function()
      M._timers[t] = nil
      fn()
   end)
   M._timers[t] = true
   return t
end

-- Measured: a setFrame issued 0.1-0.2s after unminimize lands mid Dock
-- animation and blocks the main thread for hundreds of ms. Past ~0.3s it is
-- fast again. Windows are pre-framed before stashing so this path is usually a
-- no-op, but when geometry changed while stashed we wait out the animation.
-- A short animation is not decoration: hs.window animates by driving frames
-- from its own timer, so setFrame returns in ~0.2ms instead of blocking the
-- hotkey for up to 120ms while the app relayouts. Measured on real windows.
M.DURATION = 0.12

-- What we last asked each window to become, so a reconcile landing mid-flight
-- doesn't re-issue the same move and cause jitter.
M.inFlight = {} -- id -> { rect, at }
M.INFLIGHT_NS = 600e6

M.UNSTASH_DELAY = 0.35
M.VERIFY_DELAY  = 0.25 -- single deferred check for cell-snapping apps

-- touch(id) marks a window as just-modified by us, so the resulting AX events
-- are ignored rather than treated as the user rearranging things.
-- True when we already asked this window for this rect and it may still be
-- animating toward it.
function M.isInFlight(id, rect, tol)
   local f = M.inFlight[id]
   if not f then return false end
   if (hs.timer.absoluteTime() - f.at) > M.INFLIGHT_NS then return false end
   return layout.framesMatch(f.rect, rect, tol or 2)
end

function M.frame(win, rect, opts)
   opts = opts or {}
   local touch = opts.touch or function() end
   local id = win:id()

   if id and M.isInFlight(id, rect) then return true end

   local dur = opts.duration or M.DURATION
   local ok = pcall(function() win:setFrame(rect, dur) end)
   if id then M.inFlight[id] = { rect = rect, at = hs.timer.absoluteTime() } end
   touch(id)
   if not ok then
      log.d("setFrame failed for window " .. tostring(id))
      return false
   end

   -- Only cell-snapping apps get a verification pass; everything else lands
   -- exactly and a second AX read would be wasted.
   if opts.cellSnapping then
      defer(M.VERIFY_DELAY, function()
         local okf, cur = pcall(function() return win:frame() end)
         if not okf or not cur then return end
         if not layout.framesMatch(cur, rect, opts.tolerance or 20) then
            log.d("re-framing cell-snapping window " .. tostring(id))
            pcall(function() win:setFrame(rect, opts.duration or M.DURATION) end)
            touch(id)
         end
      end)
   end
   return true
end

-- Unstash then frame, respecting the async gap.
function M.unstashAndFrame(win, rect, opts)
   opts = opts or {}
   local touch = opts.touch or function() end

   local minimized = false
   pcall(function() minimized = win:isMinimized() end)
   if minimized then
      pcall(function() win:unminimize() end)
      touch(win:id())
      -- Pre-framed on the way out, so only re-frame if geometry actually
      -- changed. Skipping the AX write entirely is what keeps this cheap.
      defer(M.UNSTASH_DELAY, function()
         local okf, cur = pcall(function() return win:frame() end)
         if okf and cur and layout.framesMatch(cur, rect, opts.tolerance or 20) then
            return
         end
         M.frame(win, rect, opts)
      end)
      return true
   end
   return M.frame(win, rect, opts)
end

return M
