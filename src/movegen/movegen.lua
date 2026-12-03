--- Move generation.
--
-- generate(pos, list)           pseudo-legal moves; returns the move count
-- generate_captures(pos, list)  captures, en passant and queen promotions
--                               (used by quiescence search)
-- generate_legal(pos, list)     fully legal moves (make/unmake filtered)
-- has_legal_move(pos)           true if the side to move has any legal move
--
-- Pseudo-legal means a move may leave the mover's own king attacked;
-- Position.make() detects that and rejects the move. Castling is the one
-- exception: the generator verifies that the king is not in check, that the
-- squares between king and rook are empty, and that the king does not pass
-- through or land on an attacked square, so castling moves are always legal.
--
-- Lists are caller-owned arrays that are overwritten from index 1; entries
-- beyond the returned count are stale and must be ignored.
--
-- Promotions are generated in the order Q, R, B, N.

local C = require("core.constants")
local Position = require("board.position")

local PCOLOR, PTYPE = C.PCOLOR, C.PTYPE
local KN, KG = C.KNIGHT_OFFSETS, C.KING_OFFSETS
local BISHOP_DIRS, ROOK_DIRS = C.BISHOP_DIRS, C.ROOK_DIRS
local F_CAP, F_EP, F_DBL, F_CASTLE = C.F_CAP, C.F_EP, C.F_DBL, C.F_CASTLE
local is_attacked = Position.is_attacked_raw
local make, unmake = Position.make, Position.unmake

local Movegen = {}

-- Slider direction tables indexed by piece type (3 = bishop, 4 = rook, 5 = queen).
local SLIDER_DIRS = { [3] = BISHOP_DIRS, [4] = ROOK_DIRS, [5] = KG }

-- Squares from which a pawn of a given color makes a double push / promotes.
local START = { [0] = {}, [1] = {} }
local PROMO_FROM = { [0] = {}, [1] = {} }
for file = 0, 7 do
  START[0][21 + file + 10 * 1] = true      -- white pawns on rank 2
  START[1][21 + file + 10 * 6] = true      -- black pawns on rank 7
  PROMO_FROM[0][21 + file + 10 * 6] = true -- white pawn on rank 7 promotes
  PROMO_FROM[1][21 + file + 10 * 1] = true -- black pawn on rank 2 promotes
end

local PQ, PR, PB, PN = 5 << 14, 4 << 14, 3 << 14, 2 << 14

--- Generate all pseudo-legal moves into `list`; returns the number of moves.
function Movegen.generate(pos, list)
  local board = pos.board
  local side = pos.side
  local enemy = 1 - side
  local ep = pos.ep
  local dir = (side == 0) and 10 or -10
  local start, promo_from = START[side], PROMO_FROM[side]
  local n = 0

  for sq = 21, 98 do
    local p = board[sq]
    if PCOLOR[p] == side then
      local pt = PTYPE[p]
      if pt == 1 then
        local from = sq
        local t1 = sq + dir
        local promoting = promo_from[sq]
        if board[t1] == 0 then
          if promoting then
            local b = from | (t1 << 7)
            list[n + 1] = b | PQ; list[n + 2] = b | PR
            list[n + 3] = b | PB; list[n + 4] = b | PN
            n = n + 4
          else
            n = n + 1; list[n] = from | (t1 << 7)
            if start[sq] then
              local t2 = t1 + dir
              if board[t2] == 0 then
                n = n + 1; list[n] = from | (t2 << 7) | F_DBL
              end
            end
          end
        end
        local c = sq + dir - 1
        for _ = 1, 2 do
          local q = board[c]
          if PCOLOR[q] == enemy then
            local b = from | (c << 7) | F_CAP
            if promoting then
              list[n + 1] = b | PQ; list[n + 2] = b | PR
              list[n + 3] = b | PB; list[n + 4] = b | PN
              n = n + 4
            else
              n = n + 1; list[n] = b
            end
          elseif c == ep then
            n = n + 1; list[n] = from | (c << 7) | F_CAP | F_EP
          end
          c = c + 2
        end
      elseif pt == 2 then
        for i = 1, 8 do
          local t = sq + KN[i]
          local q = board[t]
          if q == 0 then
            n = n + 1; list[n] = sq | (t << 7)
          elseif PCOLOR[q] == enemy then
            n = n + 1; list[n] = sq | (t << 7) | F_CAP
          end
        end
      elseif pt == 6 then
        for i = 1, 8 do
          local t = sq + KG[i]
          local q = board[t]
          if q == 0 then
            n = n + 1; list[n] = sq | (t << 7)
          elseif PCOLOR[q] == enemy then
            n = n + 1; list[n] = sq | (t << 7) | F_CAP
          end
        end
      else
        local dirs = SLIDER_DIRS[pt]
        for i = 1, #dirs do
          local d = dirs[i]
          local t = sq + d
          local q = board[t]
          while q == 0 do
            n = n + 1; list[n] = sq | (t << 7)
            t = t + d
            q = board[t]
          end
          if PCOLOR[q] == enemy then
            n = n + 1; list[n] = sq | (t << 7) | F_CAP
          end
        end
      end
    end
  end

  -- castling ---------------------------------------------------------------
  local castle = pos.castle
  if side == 0 then
    if castle & 3 ~= 0 and board[25] == 6 and not is_attacked(board, 25, 1) then
      if castle & 1 ~= 0 and board[28] == 4 and board[26] == 0 and board[27] == 0
         and not is_attacked(board, 26, 1) and not is_attacked(board, 27, 1) then
        n = n + 1; list[n] = 25 | (27 << 7) | F_CASTLE
      end
      if castle & 2 ~= 0 and board[21] == 4 and board[24] == 0 and board[23] == 0 and board[22] == 0
         and not is_attacked(board, 24, 1) and not is_attacked(board, 23, 1) then
        n = n + 1; list[n] = 25 | (23 << 7) | F_CASTLE
      end
    end
  else
    if castle & 12 ~= 0 and board[95] == 12 and not is_attacked(board, 95, 0) then
      if castle & 4 ~= 0 and board[98] == 10 and board[96] == 0 and board[97] == 0
         and not is_attacked(board, 96, 0) and not is_attacked(board, 97, 0) then
        n = n + 1; list[n] = 95 | (97 << 7) | F_CASTLE
      end
      if castle & 8 ~= 0 and board[91] == 10 and board[94] == 0 and board[93] == 0 and board[92] == 0
         and not is_attacked(board, 94, 0) and not is_attacked(board, 93, 0) then
        n = n + 1; list[n] = 95 | (93 << 7) | F_CASTLE
      end
    end
  end

  return n
end

--- Generate captures (including en passant) and queen promotions.
-- Non-capturing queen promotions are included because they swing material as
-- much as a capture; under-promotions are left to the main search.
function Movegen.generate_captures(pos, list)
  local board = pos.board
  local side = pos.side
  local enemy = 1 - side
  local ep = pos.ep
  local dir = (side == 0) and 10 or -10
  local promo_from = PROMO_FROM[side]
  local n = 0

  for sq = 21, 98 do
    local p = board[sq]
    if PCOLOR[p] == side then
      local pt = PTYPE[p]
      if pt == 1 then
        local from = sq
        local promoting = promo_from[sq]
        if promoting then
          local t1 = sq + dir
          if board[t1] == 0 then
            n = n + 1; list[n] = from | (t1 << 7) | PQ
          end
        end
        local c = sq + dir - 1
        for _ = 1, 2 do
          local q = board[c]
          if PCOLOR[q] == enemy then
            local b = from | (c << 7) | F_CAP
            if promoting then
              list[n + 1] = b | PQ; list[n + 2] = b | PR
              list[n + 3] = b | PB; list[n + 4] = b | PN
              n = n + 4
            else
              n = n + 1; list[n] = b
            end
          elseif c == ep then
            n = n + 1; list[n] = from | (c << 7) | F_CAP | F_EP
          end
          c = c + 2
        end
      elseif pt == 2 then
        for i = 1, 8 do
          local t = sq + KN[i]
          if PCOLOR[board[t]] == enemy then
            n = n + 1; list[n] = sq | (t << 7) | F_CAP
          end
        end
      elseif pt == 6 then
        for i = 1, 8 do
          local t = sq + KG[i]
          if PCOLOR[board[t]] == enemy then
            n = n + 1; list[n] = sq | (t << 7) | F_CAP
          end
        end
      else
        local dirs = SLIDER_DIRS[pt]
        for i = 1, #dirs do
          local d = dirs[i]
          local t = sq + d
          local q = board[t]
          while q == 0 do
            t = t + d
            q = board[t]
          end
          if PCOLOR[q] == enemy then
            n = n + 1; list[n] = sq | (t << 7) | F_CAP
          end
        end
      end
    end
  end

  return n
end

local scratch = {}

--- Generate fully legal moves into `list`; returns the count.
-- Slower than generate() because every move is made and unmade; intended for
-- the UCI layer, SAN conversion, tests and game-status detection.
function Movegen.generate_legal(pos, list)
  local cnt = Movegen.generate(pos, scratch)
  local n = 0
  for i = 1, cnt do
    local m = scratch[i]
    if make(pos, m) then
      unmake(pos)
      n = n + 1
      list[n] = m
    end
  end
  return n
end

--- True if the side to move has at least one legal move.
function Movegen.has_legal_move(pos)
  local cnt = Movegen.generate(pos, scratch)
  for i = 1, cnt do
    if make(pos, scratch[i]) then
      unmake(pos)
      return true
    end
  end
  return false
end

return Movegen
