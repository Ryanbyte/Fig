--- Transposition table facade. The table itself lives in the C core
-- (src/native/fig_core.c): two arrays of 64-bit words per slot,
--   key   full Zobrist key
--   data  move (21 bits) | depth (8) << 21 | flag (2) << 29 |
--         (score + 32768) (16) << 31 | age (8) << 47
-- Slot = key & (size - 1); replacement: always for the same position,
-- otherwise only over entries from older searches or of no greater depth.

local Native = require("search.native")

local TT = {}

TT.LOWER, TT.UPPER, TT.EXACT = 1, 2, 3

--- Number of slots used for `mb` megabytes (32 bytes per slot, power of two).
function TT.slots_for_mb(mb)
  local want = (mb * 1024 * 1024) // 32
  local n = 1
  while n * 2 <= want do n = n * 2 end
  return n
end

function TT.resize(mb) Native.set_hash(mb) end
function TT.clear() Native.get().clear_hash() end
function TT.size() return Native.get().tt_size() end

return TT
