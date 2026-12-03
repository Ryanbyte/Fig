--- Position: board state with make/unmake.
--
-- Fields
--   board[1..120]   mailbox (see core/constants.lua)
--   side            0 = white to move, 1 = black to move
--   castle          bitmask: 1 = WK, 2 = WQ, 4 = BK, 8 = BQ
--   ep              en-passant target square, or 0
--   half, full      halfmove clock / fullmove number
--   hash            Zobrist hash of the current position
--   ksq[1], ksq[2]  king squares (white, black)
--   count[1..12]    number of pieces of each kind on the board
--   n               number of moves made since the position was set up
--   hist[1..n+1]    hash after each move; hist[n+1] is the current hash
--   u_*[1..n]       undo information per made move
--
-- make() returns true if the move was legal. An illegal move (one that leaves
-- the mover's king attacked) is automatically undone and false is returned.

local C = require("core.constants")
local Z = require("hashing.zobrist")

local PTYPE = C.PTYPE
local CASTLE_MASK = C.CASTLE_MASK
local F_CAP, F_EP, F_DBL, F_CASTLE = C.F_CAP, C.F_EP, C.F_DBL, C.F_CASTLE
local ZP, ZC, Z_SIDE = Z.piece, Z.castle, Z.side
local ep_key = Z.ep_key

local KN = C.KNIGHT_OFFSETS
local KG = C.KING_OFFSETS

local Position = {}
Position.__index = Position

--- Create an empty position (no pieces, white to move).
function Position.new()
  local board = {}
  for i = 1, 120 do board[i] = 13 end
  for sq = 21, 98 do
    if C.IS_SQUARE[sq] then board[sq] = 0 end
  end
  local pos = setmetatable({
    board = board,
    side = 0,
    castle = 0,
    ep = 0,
    half = 0,
    full = 1,
    hash = 0,
    ksq = { 0, 0 },
    count = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    n = 0,
    hist = {},
    u_move = {},
    u_cap = {},
    u_castle = {},
    u_ep = {},
    u_half = {},
  }, Position)
  pos.hist[1] = 0
  return pos
end

--- Recompute derived data (king squares, piece counts, hash) from the board.
-- Called by the FEN parser; also useful in tests.
function Position:refresh()
  local board = self.board
  local count = self.count
  for i = 1, 12 do count[i] = 0 end
  for sq = 21, 98 do
    local p = board[sq]
    if p ~= 0 and p ~= 13 then
      count[p] = count[p] + 1
      if p == 6 then self.ksq[1] = sq elseif p == 12 then self.ksq[2] = sq end
    end
  end
  self.hash = Z.compute(self)
  self.n = 0
  self.hist = { self.hash }
end

--- Deep copy of the position (history included).
function Position:clone()
  local p = Position.new()
  for i = 1, 120 do p.board[i] = self.board[i] end
  p.side, p.castle, p.ep = self.side, self.castle, self.ep
  p.half, p.full, p.hash = self.half, self.full, self.hash
  p.ksq[1], p.ksq[2] = self.ksq[1], self.ksq[2]
  for i = 1, 12 do p.count[i] = self.count[i] end
  p.n = self.n
  for i = 1, self.n + 1 do p.hist[i] = self.hist[i] end
  for i = 1, self.n do
    p.u_move[i] = self.u_move[i]
    p.u_cap[i] = self.u_cap[i]
    p.u_castle[i] = self.u_castle[i]
    p.u_ep[i] = self.u_ep[i]
    p.u_half[i] = self.u_half[i]
  end
  return p
end

--- Is `sq` attacked by any piece of color `by`?
local function is_attacked(board, sq, by)
  if by == 0 then
    if board[sq - 9] == 1 or board[sq - 11] == 1 then return true end
  else
    if board[sq + 9] == 7 or board[sq + 11] == 7 then return true end
  end

  local kn, kg, bi, ro, qu
  if by == 0 then kn, kg, bi, ro, qu = 2, 6, 3, 4, 5 else kn, kg, bi, ro, qu = 8, 12, 9, 10, 11 end

  for i = 1, 8 do
    if board[sq + KN[i]] == kn then return true end
    if board[sq + KG[i]] == kg then return true end
  end

  -- diagonal sliders
  local d = 11
  local s = sq + d
  local p = board[s]
  while p == 0 do s = s + d; p = board[s] end
  if p == bi or p == qu then return true end
  d = 9; s = sq + d; p = board[s]
  while p == 0 do s = s + d; p = board[s] end
  if p == bi or p == qu then return true end
  d = -9; s = sq + d; p = board[s]
  while p == 0 do s = s + d; p = board[s] end
  if p == bi or p == qu then return true end
  d = -11; s = sq + d; p = board[s]
  while p == 0 do s = s + d; p = board[s] end
  if p == bi or p == qu then return true end

  -- orthogonal sliders
  d = 10; s = sq + d; p = board[s]
  while p == 0 do s = s + d; p = board[s] end
  if p == ro or p == qu then return true end
  d = -10; s = sq + d; p = board[s]
  while p == 0 do s = s + d; p = board[s] end
  if p == ro or p == qu then return true end
  d = 1; s = sq + d; p = board[s]
  while p == 0 do s = s + d; p = board[s] end
  if p == ro or p == qu then return true end
  d = -1; s = sq + d; p = board[s]
  while p == 0 do s = s + d; p = board[s] end
  if p == ro or p == qu then return true end

  return false
end
Position.is_attacked_raw = is_attacked

--- Is square `sq` attacked by color `by`?
function Position:is_attacked(sq, by)
  return is_attacked(self.board, sq, by)
end

--- Is the side to move in check?
function Position:in_check()
  local side = self.side
  return is_attacked(self.board, self.ksq[side + 1], 1 - side)
end

--- Undo the last move made with make().
local function unmake(pos)
  local n = pos.n
  local m = pos.u_move[n]
  local board = pos.board
  local from = m & 127
  local to = (m >> 7) & 127
  local promo = (m >> 14) & 7
  local side = 1 - pos.side                -- the side that made the move
  local count = pos.count

  local piece
  if promo ~= 0 then
    piece = 1 + 6 * side                   -- it was a pawn before promoting
    local promoted = promo + 6 * side
    count[promoted] = count[promoted] - 1
    count[piece] = count[piece] + 1
  else
    piece = board[to]
  end
  board[from] = piece

  local captured = pos.u_cap[n]
  if m & F_EP ~= 0 then
    board[to] = 0
    board[(side == 0) and (to - 10) or (to + 10)] = captured
    count[captured] = count[captured] + 1
  else
    board[to] = captured
    if captured ~= 0 then count[captured] = count[captured] + 1 end
  end

  if m & F_CASTLE ~= 0 then
    local rook = 4 + 6 * side
    if to > from then                      -- kingside
      board[from + 3] = rook
      board[from + 1] = 0
    else                                   -- queenside
      board[from - 4] = rook
      board[from - 1] = 0
    end
  end

  if piece == 6 or piece == 12 then pos.ksq[side + 1] = from end

  pos.castle = pos.u_castle[n]
  pos.ep = pos.u_ep[n]
  pos.half = pos.u_half[n]
  pos.hash = pos.hist[n]
  if side == 1 then pos.full = pos.full - 1 end
  pos.side = side
  pos.n = n - 1
end
Position.unmake = unmake

--- Make a (pseudo-legal) move. Returns true if legal, false if it left the
-- mover's king in check (the move is then already undone).
local function make(pos, m)
  local board = pos.board
  local from = m & 127
  local to = (m >> 7) & 127
  local promo = (m >> 14) & 7
  local side = pos.side
  local piece = board[from]
  local n = pos.n + 1
  local count = pos.count

  pos.u_move[n] = m
  pos.u_castle[n] = pos.castle
  pos.u_ep[n] = pos.ep
  pos.u_half[n] = pos.half

  local h = pos.hash
  local ep = pos.ep
  if ep ~= 0 then h = h ~ ep_key(board, ep, side) end
  h = h ~ ZC[pos.castle]

  board[from] = 0
  h = h ~ ZP[piece][from]

  local captured = 0
  if m & F_EP ~= 0 then
    local cs = (side == 0) and (to - 10) or (to + 10)
    captured = board[cs]
    board[cs] = 0
    h = h ~ ZP[captured][cs]
    count[captured] = count[captured] - 1
  else
    captured = board[to]
    if captured ~= 0 then
      h = h ~ ZP[captured][to]
      count[captured] = count[captured] - 1
    end
  end
  pos.u_cap[n] = captured

  local placed = piece
  if promo ~= 0 then
    placed = promo + 6 * side
    count[piece] = count[piece] - 1
    count[placed] = count[placed] + 1
  end
  board[to] = placed
  h = h ~ ZP[placed][to]

  if m & F_CASTLE ~= 0 then
    local rook = 4 + 6 * side
    local rf, rt
    if to > from then rf, rt = from + 3, from + 1 else rf, rt = from - 4, from - 1 end
    board[rf] = 0
    board[rt] = rook
    h = h ~ ZP[rook][rf] ~ ZP[rook][rt]
  end

  if piece == 6 or piece == 12 then pos.ksq[side + 1] = to end

  local castle = pos.castle & CASTLE_MASK[from] & CASTLE_MASK[to]
  pos.castle = castle
  h = h ~ ZC[castle]

  local newep = 0
  if m & F_DBL ~= 0 then newep = (from + to) // 2 end
  pos.ep = newep

  local them = 1 - side
  if newep ~= 0 then h = h ~ ep_key(board, newep, them) end
  h = h ~ Z_SIDE

  if piece == 1 or piece == 7 or captured ~= 0 then pos.half = 0 else pos.half = pos.half + 1 end
  if side == 1 then pos.full = pos.full + 1 end

  pos.side = them
  pos.n = n
  pos.hash = h
  pos.hist[n + 1] = h

  if is_attacked(board, pos.ksq[side + 1], them) then
    unmake(pos)
    return false
  end
  return true
end
Position.make = make

--- Make a null move (pass). Used by null-move pruning; never leaves the
-- mover in check because the caller verifies the side to move is not in check.
function Position:make_null()
  local n = self.n + 1
  self.u_move[n] = 0
  self.u_castle[n] = self.castle
  self.u_ep[n] = self.ep
  self.u_half[n] = self.half
  self.u_cap[n] = 0
  local h = self.hash
  if self.ep ~= 0 then h = h ~ ep_key(self.board, self.ep, self.side) end
  h = h ~ Z_SIDE
  self.ep = 0
  self.half = self.half + 1
  self.side = 1 - self.side
  self.n = n
  self.hash = h
  self.hist[n + 1] = h
end

function Position:unmake_null()
  local n = self.n
  self.ep = self.u_ep[n]
  self.half = self.u_half[n]
  self.hash = self.hist[n]
  self.side = 1 - self.side
  self.n = n - 1
end

--- True if the current position already occurred earlier in the same
-- reversible segment (single repetition; used inside search).
function Position:is_repetition()
  local hist, n, h = self.hist, self.n, self.hash
  local lo = n + 1 - self.half
  if lo < 1 then lo = 1 end
  for i = n - 1, lo, -2 do
    if hist[i] == h then return true end
  end
  return false
end

--- Number of times the current position has occurred (including now).
function Position:repetition_count()
  local hist, n, h = self.hist, self.n, self.hash
  local lo = n + 1 - self.half
  if lo < 1 then lo = 1 end
  local c = 1
  for i = n - 1, lo, -2 do
    if hist[i] == h then c = c + 1 end
  end
  return c
end

--- Does the side to move have any non-pawn, non-king material?
function Position:has_non_pawn_material()
  local c = self.count
  if self.side == 0 then
    return c[2] + c[3] + c[4] + c[5] > 0
  end
  return c[8] + c[9] + c[10] + c[11] > 0
end

--- ASCII diagram for debugging.
function Position:to_string()
  local lines = {}
  for rank = 7, 0, -1 do
    local row = {}
    for file = 0, 7 do
      row[#row + 1] = C.PIECE_CHARS[self.board[21 + file + 10 * rank]]
    end
    lines[#lines + 1] = tostring(rank + 1) .. "  " .. table.concat(row, " ")
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "   a b c d e f g h"
  return table.concat(lines, "\n")
end

return Position
