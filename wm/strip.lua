-- The strip: an ordered list of managed windows plus a viewport that slides
-- along it, niri-style. Pure data -- no `hs.*` calls anywhere in this file, so
-- it runs under plain `lua` in tests/. See tests/test_strip.lua.
--
-- Entries hold live hs.window userdata in `.win` (never re-resolved by id;
-- hs.window.get() costs 37ms -- see DESIGN.md §10), but this module only ever
-- stores and reorders them, never calls methods on them.

local M = {}
M.__index = M

function M.new(cols)
   return setmetatable({
      entries = {}, -- ordered; each { id, win, app, bundleID, origFrame }
      first   = 1,  -- viewport start index
      cols    = cols or 1,
      active  = 1,  -- which slot within the viewport has focus, 1..cols
   }, M)
end

function M:count() return #self.entries end
function M:isEmpty() return #self.entries == 0 end

-- 1-based wrap, so the strip is a ring
function M:wrap(i)
   local n = #self.entries
   if n == 0 then return nil end
   return ((i - 1) % n) + 1
end

function M:indexOf(id)
   for i, e in ipairs(self.entries) do
      if e.id == id then return i end
   end
   return nil
end

function M:get(i) return self.entries[i] end

function M:entryById(id)
   local i = self:indexOf(id)
   return i and self.entries[i] or nil
end

-- Indices currently on stage, in left-to-right slot order.
-- Never returns the same index twice, even when cols > #entries.
function M:visibleIndices()
   local n = #self.entries
   if n == 0 then return {} end
   local out, seen = {}, {}
   for k = 0, math.min(self.cols, n) - 1 do
      local i = self:wrap(self.first + k)
      if not seen[i] then
         seen[i] = true
         out[#out + 1] = i
      end
   end
   return out
end

function M:isVisible(i)
   for _, v in ipairs(self:visibleIndices()) do
      if v == i then return true end
   end
   return false
end

-- Index of the entry in the focused slot.
function M:activeIndex()
   local vis = self:visibleIndices()
   if #vis == 0 then return nil end
   local slot = math.max(1, math.min(self.active, #vis))
   return vis[slot]
end

function M:activeEntry()
   local i = self:activeIndex()
   return i and self.entries[i] or nil
end

-- Insert after index `afterIdx` (default: right after the active slot, so a
-- newly adopted window sits next to what you were looking at).
function M:insert(entry, afterIdx)
   local at
   if afterIdx == nil then
      local a = self:activeIndex()
      at = a and (a + 1) or (#self.entries + 1)
   else
      at = afterIdx + 1
   end
   at = math.max(1, math.min(at, #self.entries + 1))
   table.insert(self.entries, at, entry)
   return at
end

function M:append(entry)
   table.insert(self.entries, entry)
   return #self.entries
end

function M:removeAt(i)
   if not i or not self.entries[i] then return nil end
   local e = table.remove(self.entries, i)
   local n = #self.entries
   if n == 0 then
      self.first, self.active = 1, 1
   else
      if self.first > n then self.first = self:wrap(self.first) or 1 end
      local vis = self:visibleIndices()
      if self.active > #vis then self.active = math.max(1, #vis) end
   end
   return e
end

function M:removeId(id) return self:removeAt(self:indexOf(id)) end

-- Slide the whole viewport along the strip (niri focus-column-right).
function M:scroll(dir)
   if #self.entries == 0 then return false end
   self.first = self:wrap(self.first + dir)
   return true
end

-- Swap the active slot's occupant with the next entry that is NOT on stage,
-- leaving every other slot untouched. This is "rotate the focused app but keep
-- the side-by-side view".
-- NB: a plain swap of active<->target is wrong. It parks the outgoing window at
-- the position the next press searches first, so repeated presses oscillate
-- between two windows instead of cycling. Instead rotate the occupants of the
-- active slot and every off-stage position, which walks the whole strip.
function M:rotateActiveSlot(dir)
   local n = #self.entries
   if n <= self.cols then return false end -- nothing off stage to rotate in

   -- With a single column there is no "other column" to pin, so rotating is
   -- just scrolling -- and doing it by reordering would churn strip positions
   -- for no visible benefit, shifting what hyper-tab and moveActive refer to.
   if self.cols <= 1 then return self:scroll(dir) end

   local a = self:activeIndex()
   if not a then return false end

   -- the active slot, then every off-stage index in strip order after it
   local positions, i = { a }, a
   for _ = 1, n - 1 do
      i = self:wrap(i + 1)
      if not self:isVisible(i) then positions[#positions + 1] = i end
   end
   if #positions < 2 then return false end

   local vals = {}
   for k, p in ipairs(positions) do vals[k] = self.entries[p] end
   local m, step = #positions, (dir >= 0) and 1 or -1
   for k, p in ipairs(positions) do
      self.entries[p] = vals[((k - 1 + step) % m) + 1]
   end
   return true
end

-- Reorder: move the focused window one position along the strip, keeping focus
-- on it (niri move-column-left/right).
function M:moveActive(dir)
   local n = #self.entries
   if n < 2 then return false end
   local a = self:activeIndex()
   if not a then return false end
   local b = self:wrap(a + ((dir >= 0) and 1 or -1))
   self.entries[a], self.entries[b] = self.entries[b], self.entries[a]
   -- keep the viewport on the moved window
   if self:isVisible(b) then
      for slot, idx in ipairs(self:visibleIndices()) do
         if idx == b then self.active = slot break end
      end
   else
      self.first = self:wrap(self.first + ((dir >= 0) and 1 or -1))
      for slot, idx in ipairs(self:visibleIndices()) do
         if idx == b then self.active = slot break end
      end
   end
   return true
end

-- Move focus between slots; at the edge, scroll the viewport instead.
function M:focusSlot(dir)
   local vis = self:visibleIndices()
   if #vis == 0 then return false end
   local want = self.active + dir
   if want < 1 then
      self.active = 1
      return self:scroll(-1)
   elseif want > #vis then
      self.active = #vis
      return self:scroll(1)
   end
   self.active = want
   return true
end

-- Bring an existing entry into the active slot without disturbing slot count.
function M:promote(id)
   local i = self:indexOf(id)
   if not i then return false end
   if self:isVisible(i) then
      for slot, idx in ipairs(self:visibleIndices()) do
         if idx == i then self.active = slot return true end
      end
      return true
   end
   local a = self:activeIndex()
   if not a then
      self.first, self.active = i, 1
      return true
   end
   self.entries[a], self.entries[i] = self.entries[i], self.entries[a]
   return true
end

function M:setCols(n)
   self.cols = math.max(1, n)
   local vis = self:visibleIndices()
   if self.active > #vis then self.active = math.max(1, #vis) end
   return self.cols
end

return M
