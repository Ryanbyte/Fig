--- Zobrist hashing.
--
-- Keys are generated with a fixed-seed splitmix64 so hashes are reproducible
-- between runs (useful for debugging and regression tests).
--
-- The en-passant file is hashed only when an en-passant capture is actually
-- possible for the side to move (a pawn stands next to the double-pushed
-- pawn). This makes two positions that differ only by an unusable ep square
-- hash identically, as the FIDE repetition rule requires.

local C = require("core.constants")

local Z = {}

local state = 0x9E3779B97F4A7C15 ~ 0x1234567890ABCDEF
local function next_random()
  state = state + 0x9E3779B97F4A7C15
  local z = state
  z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
  z = (z ~ (z >> 27)) * 0x94D049BB133111EB
  return z ~ (z >> 31)
end

-- piece[p][sq] for p in 1..12, sq in 1..120
Z.piece = {}
for p = 1, 12 do
  local row = {}
  for sq = 1, 120 do row[sq] = 0 end
  for sq = 21, 98 do
    if C.IS_SQUARE[sq] then row[sq] = next_random() end
  end
  Z.piece[p] = row
end

Z.side = next_random()

-- castle[mask] for mask 0..15: XOR of the keys of the rights present.
local castle_bits = { next_random(), next_random(), next_random(), next_random() }
Z.castle = {}
for mask = 0, 15 do
  local k = 0
  for bit = 0, 3 do
    if mask & (1 << bit) ~= 0 then k = k ~ castle_bits[bit + 1] end
  end
  Z.castle[mask] = k
end

-- ep[file] for file 0..7 (index file + 1)
Z.ep = {}
for f = 1, 8 do Z.ep[f] = next_random() end

--- Key contribution of the en-passant square (0 when ep is not capturable).
-- @param board mailbox board
-- @param ep en-passant target square (0 if none)
-- @param side side to move (the side that could capture)
function Z.ep_key(board, ep, side)
  if ep == 0 then return 0 end
  if side == 0 then
    -- white captures: white pawns stand diagonally behind the target square
    if board[ep - 9] == 1 or board[ep - 11] == 1 then
      return Z.ep[ep % 10]
    end
  else
    if board[ep + 9] == 7 or board[ep + 11] == 7 then
      return Z.ep[ep % 10]
    end
  end
  return 0
end

--- Compute a position's hash from scratch (used after FEN parsing and in tests).
function Z.compute(pos)
  local board = pos.board
  local h = 0
  for sq = 21, 98 do
    local p = board[sq]
    if p ~= 0 and p ~= 13 then h = h ~ Z.piece[p][sq] end
  end
  if pos.side == 1 then h = h ~ Z.side end
  h = h ~ Z.castle[pos.castle]
  h = h ~ Z.ep_key(board, pos.ep, pos.side)
  return h
end

return Z
