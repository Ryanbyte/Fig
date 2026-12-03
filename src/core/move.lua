--- Move encoding helpers. See core/constants.lua for the bit layout.

local C = require("core.constants")

local Move = {}

local F_CAP, F_EP, F_DBL, F_CASTLE = C.F_CAP, C.F_EP, C.F_DBL, C.F_CASTLE

--- Build a move integer.
-- @param from mailbox square
-- @param to mailbox square
-- @param promo promotion piece type (2..5) or 0
-- @param flags OR of F_CAP / F_EP / F_DBL / F_CASTLE masks (already shifted)
function Move.new(from, to, promo, flags)
  return from | (to << 7) | (promo << 14) | flags
end

function Move.from(m) return m & 127 end
function Move.to(m) return (m >> 7) & 127 end
function Move.promo(m) return (m >> 14) & 7 end
function Move.is_capture(m) return m & F_CAP ~= 0 end
function Move.is_ep(m) return m & F_EP ~= 0 end
function Move.is_double_push(m) return m & F_DBL ~= 0 end
function Move.is_castle(m) return m & F_CASTLE ~= 0 end

--- Long algebraic (UCI) text for a move, e.g. "e2e4", "e7e8q", "e1g1".
function Move.to_uci(m)
  if m == 0 or m == nil then return "0000" end
  local s = C.SQ_NAMES[m & 127] .. C.SQ_NAMES[(m >> 7) & 127]
  local promo = (m >> 14) & 7
  if promo ~= 0 then s = s .. C.PROMO_CHARS[promo] end
  return s
end

return Move
