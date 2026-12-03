--- Game-end rules: insufficient material, repetition, move-count draws and
-- overall game status.
--
-- Rules.insufficient_material(pos)   dead position by material alone
-- Rules.is_threefold(pos)            current position seen 3+ times (claimable)
-- Rules.is_fivefold(pos)             current position seen 5+ times (automatic)
-- Rules.is_fifty_move(pos)           halfmove clock >= 100 (claimable)
-- Rules.is_seventy_five_move(pos)    halfmove clock >= 150 (automatic)
-- Rules.status(pos, claim_draws)     -> { over, result, reason }
--
-- Result strings are PGN style: "1-0", "0-1", "1/2-1/2" or "*" (ongoing).
--
-- Precedence follows FIDE: checkmate and stalemate come first (a mate on the
-- 75th move is still a mate); then the automatic draws (fivefold, 75-move,
-- insufficient material); the claimable draws (threefold, 50-move) are only
-- reported when `claim_draws` is true.
--
-- Only positions since the last irreversible move can repeat, and Position
-- keeps the hash history for that window, so repetition counts are exact for
-- games set up with "position ... moves ..." and conservative (they cannot
-- see earlier moves) for a bare FEN.

local Movegen = require("movegen.movegen")

local Rules = {}

--- Colour of a square: 0 or 1, equal for squares of the same colour.
local function square_color(sq)
  local file = sq % 10 - 1
  local rank = sq // 10 - 2
  return (file + rank) % 2
end

--- True when neither side can ever deliver checkmate by any sequence of legal
-- moves (a "dead position" decided by material):
--   K v K, K+minor v K, and any mix of bishops that all stand on squares of
--   one colour (with no knights).
-- K+N v K+N and K+N+N v K are NOT dead (mate is possible if the defender
-- cooperates), so they are not reported here.
function Rules.insufficient_material(pos)
  local c = pos.count
  if c[1] + c[7] + c[4] + c[10] + c[5] + c[11] > 0 then return false end  -- pawns, rooks, queens
  local knights = c[2] + c[8]
  local bishops = c[3] + c[9]
  if knights + bishops <= 1 then return true end
  if knights > 0 then return false end

  -- only bishops: dead iff they all share one square colour
  local board = pos.board
  local seen = -1
  for sq = 21, 98 do
    local p = board[sq]
    if p == 3 or p == 9 then
      local col = square_color(sq)
      if seen == -1 then seen = col elseif seen ~= col then return false end
    end
  end
  return true
end

function Rules.is_threefold(pos) return pos:repetition_count() >= 3 end
function Rules.is_fivefold(pos) return pos:repetition_count() >= 5 end
function Rules.is_fifty_move(pos) return pos.half >= 100 end
function Rules.is_seventy_five_move(pos) return pos.half >= 150 end

--- Evaluate the game state of `pos`.
-- @param claim_draws when true, threefold repetition and the fifty-move rule
--        end the game too (as a player would claim them)
-- @return { over = bool, result = "1-0"|"0-1"|"1/2-1/2"|"*", reason = string|nil }
function Rules.status(pos, claim_draws)
  if not Movegen.has_legal_move(pos) then
    if pos:in_check() then
      -- the side to move is mated
      return { over = true, result = (pos.side == 0) and "0-1" or "1-0", reason = "checkmate" }
    end
    return { over = true, result = "1/2-1/2", reason = "stalemate" }
  end
  if Rules.is_fivefold(pos) then
    return { over = true, result = "1/2-1/2", reason = "fivefold repetition" }
  end
  if Rules.is_seventy_five_move(pos) then
    return { over = true, result = "1/2-1/2", reason = "seventy-five-move rule" }
  end
  if Rules.insufficient_material(pos) then
    return { over = true, result = "1/2-1/2", reason = "insufficient material" }
  end
  if claim_draws then
    if Rules.is_threefold(pos) then
      return { over = true, result = "1/2-1/2", reason = "threefold repetition" }
    end
    if Rules.is_fifty_move(pos) then
      return { over = true, result = "1/2-1/2", reason = "fifty-move rule" }
    end
  end
  return { over = false, result = "*" }
end

return Rules
