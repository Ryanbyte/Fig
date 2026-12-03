--- Move notation: UCI long algebraic and Standard Algebraic Notation (SAN).
--
-- Notation.parse_uci(pos, text)  -> move | nil, err
-- Notation.to_san(pos, move)     -> string        (move must be legal)
-- Notation.parse_san(pos, text)  -> move | nil, err
-- Notation.legal_moves(pos)      -> array of legal moves
--
-- All functions leave `pos` exactly as they found it.

local C = require("core.constants")
local Move = require("core.move")
local Position = require("board.position")
local Movegen = require("movegen.movegen")

local Notation = {}

local make, unmake = Position.make, Position.unmake
local PTYPE = C.PTYPE

local PIECE_LETTER = { [2] = "N", [3] = "B", [4] = "R", [5] = "Q", [6] = "K" }
local LETTER_TO_TYPE = { N = 2, B = 3, R = 4, Q = 5, K = 6 }

--- Array of all legal moves in `pos`.
function Notation.legal_moves(pos)
  local list = {}
  local n = Movegen.generate_legal(pos, list)
  for i = n + 1, #list do list[i] = nil end
  return list
end

--- Parse a UCI move such as "e2e4" or "e7e8q" against the legal moves of `pos`.
function Notation.parse_uci(pos, text)
  if type(text) ~= "string" then return nil, "move must be a string" end
  text = text:lower()
  local f, t, pr = text:match("^([a-h][1-8])([a-h][1-8])([nbrq]?)$")
  if not f then return nil, "malformed move '" .. text .. "'" end
  local from, to = C.NAME_TO_SQ[f], C.NAME_TO_SQ[t]
  local promo = (pr ~= "") and C.CHAR_TO_PROMO[pr] or 0
  for _, m in ipairs(Notation.legal_moves(pos)) do
    if Move.from(m) == from and Move.to(m) == to and Move.promo(m) == promo then
      return m
    end
  end
  return nil, "illegal move '" .. text .. "'"
end

--- SAN for a legal move, with disambiguation and check / mate suffix.
function Notation.to_san(pos, m)
  local board = pos.board
  local from, to, promo = Move.from(m), Move.to(m), Move.promo(m)
  local piece = board[from]
  local pt = PTYPE[piece]
  local san

  if Move.is_castle(m) then
    san = (to > from) and "O-O" or "O-O-O"
  else
    local capture = Move.is_capture(m)
    local to_name = C.SQ_NAMES[to]
    local from_name = C.SQ_NAMES[from]
    if pt == 1 then
      san = capture and (from_name:sub(1, 1) .. "x" .. to_name) or to_name
      if promo ~= 0 then san = san .. "=" .. PIECE_LETTER[promo] end
    else
      -- disambiguation: other legal moves of the same piece type to `to`
      local same_file, same_rank, ambiguous = false, false, false
      for _, o in ipairs(Notation.legal_moves(pos)) do
        local of = Move.from(o)
        if o ~= m and Move.to(o) == to and of ~= from and PTYPE[board[of]] == pt then
          ambiguous = true
          local on = C.SQ_NAMES[of]
          if on:sub(1, 1) == from_name:sub(1, 1) then same_file = true end
          if on:sub(2, 2) == from_name:sub(2, 2) then same_rank = true end
        end
      end
      local dis = ""
      if ambiguous then
        if not same_file then dis = from_name:sub(1, 1)
        elseif not same_rank then dis = from_name:sub(2, 2)
        else dis = from_name end
      end
      san = PIECE_LETTER[pt] .. dis .. (capture and "x" or "") .. to_name
    end
  end

  if make(pos, m) then
    if pos:in_check() then
      san = san .. (Movegen.has_legal_move(pos) and "+" or "#")
    end
    unmake(pos)
  end
  return san
end

--- Parse SAN (tolerates 0-0 castling, missing x, trailing +#!?).
function Notation.parse_san(pos, text)
  if type(text) ~= "string" then return nil, "move must be a string" end
  local s = text:gsub("[%+#!%?]", ""):gsub("0", "O")
  local legal = Notation.legal_moves(pos)

  if s == "O-O" or s == "O-O-O" then
    local kingside = (s == "O-O")
    for _, m in ipairs(legal) do
      if Move.is_castle(m) and ((Move.to(m) > Move.from(m)) == kingside) then return m end
    end
    return nil, "castling not legal"
  end

  local letter, ff, fr, x, dest, pr = s:match("^([NBRQK]?)([a-h]?)([1-8]?)(x?)([a-h][1-8])=?([NBRQnbrq]?)$")
  if not dest then return nil, "malformed SAN '" .. text .. "'" end
  local pt = (letter == "") and 1 or LETTER_TO_TYPE[letter]
  local to = C.NAME_TO_SQ[dest]
  local promo = (pr ~= "") and C.CHAR_TO_PROMO[pr:lower()] or 0

  local found
  for _, m in ipairs(legal) do
    local from = Move.from(m)
    if Move.to(m) == to and PTYPE[pos.board[from]] == pt and Move.promo(m) == promo then
      local fn = C.SQ_NAMES[from]
      if (ff == "" or fn:sub(1, 1) == ff) and (fr == "" or fn:sub(2, 2) == fr) then
        if found then return nil, "ambiguous SAN '" .. text .. "'" end
        found = m
      end
    end
  end
  if not found then return nil, "illegal SAN '" .. text .. "'" end
  return found
end

return Notation
