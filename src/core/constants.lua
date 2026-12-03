--- Core constants shared by every module.
--
-- BOARD LAYOUT
-- The board is a 10x12 "mailbox" stored in a flat array indexed 1..120.
-- Playable squares are 21..98:  a1 = 21, h1 = 28, a8 = 91, h8 = 98.
--   square = 21 + file + 10 * rank     (file, rank in 0..7)
--   file   = square % 10 - 1
--   rank   = square // 10 - 2
-- Every other cell holds OFFBOARD, so a ray or knight jump that leaves the
-- board is detected by a plain table read instead of explicit bounds checks.
--
-- PIECES
-- White pieces are 1..6, black pieces are 7..12 (type + 6 * color).
--
-- MOVE ENCODING (one Lua integer)
--   bits  0..6   from square
--   bits  7..13  to square
--   bits 14..16  promotion piece type (0 = none, 2..5 = N,B,R,Q)
--   bit  17      capture flag (also set for en passant)
--   bit  18      en passant flag
--   bit  19      double pawn push flag
--   bit  20      castling flag (king move; rook move is implied)

local C = {}

C.WHITE = 0
C.BLACK = 1

C.PAWN, C.KNIGHT, C.BISHOP, C.ROOK, C.QUEEN, C.KING = 1, 2, 3, 4, 5, 6

C.EMPTY = 0
C.OFFBOARD = 13

C.WP, C.WN, C.WB, C.WR, C.WQ, C.WK = 1, 2, 3, 4, 5, 6
C.BP, C.BN, C.BB, C.BR, C.BQ, C.BK = 7, 8, 9, 10, 11, 12

-- piece -> piece type (1..6); empty/offboard -> 0
C.PTYPE = { [0] = 0, 1, 2, 3, 4, 5, 6, 1, 2, 3, 4, 5, 6, [13] = 0 }
-- piece -> color; empty = -1, offboard = -2 (never equals a real color)
C.PCOLOR = { [0] = -1, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, [13] = -2 }

C.PIECE_CHARS = { [0] = ".", "P", "N", "B", "R", "Q", "K", "p", "n", "b", "r", "q", "k" }
C.CHAR_TO_PIECE = {
  P = 1, N = 2, B = 3, R = 4, Q = 5, K = 6,
  p = 7, n = 8, b = 9, r = 10, q = 11, k = 12,
}
C.PROMO_CHARS = { [2] = "n", [3] = "b", [4] = "r", [5] = "q" }
C.CHAR_TO_PROMO = { n = 2, b = 3, r = 4, q = 5 }

-- Squares
C.A1, C.H1, C.A8, C.H8 = 21, 28, 91, 98
C.E1, C.E8 = 25, 95

local FILES = "abcdefgh"
C.SQ_NAMES = {}
C.NAME_TO_SQ = {}
for rank = 0, 7 do
  for file = 0, 7 do
    local sq = 21 + file + 10 * rank
    local name = FILES:sub(file + 1, file + 1) .. tostring(rank + 1)
    C.SQ_NAMES[sq] = name
    C.NAME_TO_SQ[name] = sq
  end
end

--- Iterate/flag helper: true for the 64 playable squares.
C.IS_SQUARE = {}
for sq = 21, 98 do
  local f = sq % 10
  C.IS_SQUARE[sq] = (f >= 1 and f <= 8)
end

-- Direction offsets
C.KNIGHT_OFFSETS = { 21, 19, 12, 8, -8, -12, -19, -21 }
C.KING_OFFSETS = { 10, -10, 1, -1, 11, 9, -9, -11 }
C.BISHOP_DIRS = { 11, 9, -9, -11 }
C.ROOK_DIRS = { 10, -10, 1, -1 }

-- Castling right bits
C.CASTLE_WK, C.CASTLE_WQ, C.CASTLE_BK, C.CASTLE_BQ = 1, 2, 4, 8

-- Castling rights surviving a move that touches a given square.
-- castle &= MASK[from] & MASK[to]
C.CASTLE_MASK = {}
for sq = 1, 120 do C.CASTLE_MASK[sq] = 15 end
C.CASTLE_MASK[21] = 15 & ~2            -- a1
C.CASTLE_MASK[28] = 15 & ~1            -- h1
C.CASTLE_MASK[25] = 15 & ~3            -- e1
C.CASTLE_MASK[91] = 15 & ~8            -- a8
C.CASTLE_MASK[98] = 15 & ~4            -- h8
C.CASTLE_MASK[95] = 15 & ~12           -- e8

-- Move flag masks (see header)
C.F_CAP = 1 << 17
C.F_EP = 1 << 18
C.F_DBL = 1 << 19
C.F_CASTLE = 1 << 20

C.STARTPOS_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

-- Score constants (centipawns)
C.MATE = 32000
C.INF = 32500
C.MATE_BOUND = C.MATE - 256      -- scores beyond this are "mate in N"

return C
