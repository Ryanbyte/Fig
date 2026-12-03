--- FEN parsing, generation and validation.
--
-- FEN.parse(fen)  -> pos, warnings   on success
--                 -> nil, errmsg     on failure
--
-- Parsing is strict about structure (8 ranks, each summing to 8 files, known
-- piece letters, exactly one king per side, no pawns on the back ranks, the
-- side NOT to move must not be in check) and lenient about bookkeeping that
-- GUIs often get wrong:
--   * castling rights that are impossible (king or rook not on its home
--     square) are silently removed and reported in `warnings`;
--   * an en-passant square that cannot be real (wrong rank, occupied, or no
--     enemy pawn in front of it) is removed and reported in `warnings`;
--   * the halfmove clock and fullmove number are optional (default 0 and 1).

local C = require("core.constants")
local Position = require("board.position")

local FEN = {}

local CHAR_TO_PIECE = C.CHAR_TO_PIECE
local PIECE_CHARS = C.PIECE_CHARS

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Remove castling rights that cannot exist on this board.
-- @return the corrected mask and a list of human readable corrections
local function normalize_castling(board, castle)
  local fixed, notes = castle, {}
  local function drop(bit, why)
    if fixed & bit ~= 0 then
      fixed = fixed & ~bit
      notes[#notes + 1] = why
    end
  end
  if board[25] ~= 6 then
    drop(1, "removed K: white king not on e1")
    drop(2, "removed Q: white king not on e1")
  end
  if board[28] ~= 4 then drop(1, "removed K: no white rook on h1") end
  if board[21] ~= 4 then drop(2, "removed Q: no white rook on a1") end
  if board[95] ~= 12 then
    drop(4, "removed k: black king not on e8")
    drop(8, "removed q: black king not on e8")
  end
  if board[98] ~= 10 then drop(4, "removed k: no black rook on h8") end
  if board[91] ~= 10 then drop(8, "removed q: no black rook on a8") end
  return fixed, notes
end

--- Is the en-passant target plausible for the given side to move?
local function ep_is_valid(board, ep, side)
  if side == 0 then
    -- black just double-pushed: target on rank 6 (squares 71..78)
    if ep < 71 or ep > 78 then return false end
    if board[ep] ~= 0 then return false end
    if board[ep - 10] ~= 7 then return false end   -- the pushed black pawn on rank 5
    if board[ep + 10] ~= 0 then return false end   -- origin square (rank 7) must be empty
  else
    -- white just double-pushed: target on rank 3 (squares 41..48)
    if ep < 41 or ep > 48 then return false end
    if board[ep] ~= 0 then return false end
    if board[ep + 10] ~= 1 then return false end   -- the pushed white pawn on rank 4
    if board[ep - 10] ~= 0 then return false end   -- origin square (rank 2) must be empty
  end
  return true
end

--- Parse a FEN string into a Position.
function FEN.parse(fen)
  if type(fen) ~= "string" then return nil, "FEN must be a string" end
  fen = trim(fen)
  local fields = {}
  for tok in fen:gmatch("%S+") do fields[#fields + 1] = tok end
  if #fields < 4 then
    return nil, "FEN needs at least 4 fields (placement, side, castling, en passant)"
  end
  if #fields > 6 then return nil, "FEN has more than 6 fields" end

  local pos = Position.new()
  local board = pos.board
  local warnings = {}

  -- 1. piece placement ------------------------------------------------------
  local ranks = {}
  for r in (fields[1] .. "/"):gmatch("([^/]*)/") do ranks[#ranks + 1] = r end
  if #ranks ~= 8 then
    return nil, "piece placement must have 8 ranks, found " .. #ranks
  end
  local counts = {}
  for i = 1, 12 do counts[i] = 0 end
  for idx = 1, 8 do
    local rank = 8 - idx            -- first FEN rank is rank 8 (index 7)
    local file = 0
    local prev_digit = false
    for ch in ranks[idx]:gmatch(".") do
      local d = tonumber(ch)
      if d then
        if d < 1 or d > 8 then return nil, "invalid digit '" .. ch .. "' in rank " .. (rank + 1) end
        if prev_digit then return nil, "adjacent digits in rank " .. (rank + 1) end
        file = file + d
        prev_digit = true
      else
        local p = CHAR_TO_PIECE[ch]
        if not p then return nil, "invalid piece character '" .. ch .. "'" end
        if file > 7 then return nil, "rank " .. (rank + 1) .. " is too long" end
        board[21 + file + 10 * rank] = p
        counts[p] = counts[p] + 1
        file = file + 1
        prev_digit = false
      end
    end
    if file ~= 8 then
      return nil, "rank " .. (rank + 1) .. " does not describe exactly 8 files"
    end
  end

  if counts[6] ~= 1 then return nil, "white must have exactly one king" end
  if counts[12] ~= 1 then return nil, "black must have exactly one king" end
  if counts[1] > 8 or counts[7] > 8 then return nil, "more than 8 pawns for a side" end
  local wtotal, btotal = 0, 0
  for i = 1, 6 do wtotal = wtotal + counts[i]; btotal = btotal + counts[i + 6] end
  if wtotal > 16 or btotal > 16 then return nil, "more than 16 pieces for a side" end
  for f = 0, 7 do
    local lo, hi = board[21 + f], board[91 + f]
    if lo == 1 or lo == 7 or hi == 1 or hi == 7 then
      return nil, "pawn on the first or last rank"
    end
  end

  -- 2. side to move ---------------------------------------------------------
  if fields[2] == "w" then pos.side = 0
  elseif fields[2] == "b" then pos.side = 1
  else return nil, "side to move must be 'w' or 'b'" end

  -- 3. castling -------------------------------------------------------------
  local castle = 0
  if fields[3] ~= "-" then
    for ch in fields[3]:gmatch(".") do
      local bit = (ch == "K" and 1) or (ch == "Q" and 2) or (ch == "k" and 4) or (ch == "q" and 8)
      if not bit then return nil, "invalid castling character '" .. ch .. "'" end
      castle = castle | bit
    end
  end
  local notes
  castle, notes = normalize_castling(board, castle)
  for _, n in ipairs(notes) do warnings[#warnings + 1] = n end
  pos.castle = castle

  -- 4. en passant -----------------------------------------------------------
  local ep = 0
  if fields[4] ~= "-" then
    local sq = C.NAME_TO_SQ[fields[4]]
    if not sq then return nil, "invalid en passant square '" .. fields[4] .. "'" end
    if ep_is_valid(board, sq, pos.side) then
      ep = sq
    else
      warnings[#warnings + 1] = "removed impossible en passant square " .. fields[4]
    end
  end
  pos.ep = ep

  -- 5/6. clocks -------------------------------------------------------------
  if fields[5] then
    local h = tonumber(fields[5])
    if not h or h < 0 or h ~= math.floor(h) then return nil, "invalid halfmove clock" end
    pos.half = math.tointeger(h)
  end
  if fields[6] then
    local f = tonumber(fields[6])
    if not f or f < 1 or f ~= math.floor(f) then return nil, "invalid fullmove number" end
    pos.full = math.tointeger(f)
  end

  pos:refresh()

  -- 7. the side that just moved must not have left its king attacked ----------
  local mover = 1 - pos.side
  if pos:is_attacked(pos.ksq[mover + 1], pos.side) then
    return nil, "the side not to move is in check"
  end

  return pos, warnings
end

--- Convenience: true, or false plus an error message.
function FEN.validate(fen)
  local pos, err = FEN.parse(fen)
  if not pos then return false, err end
  return true
end

--- Generate the FEN string for a position.
function FEN.generate(pos)
  local board = pos.board
  local rows = {}
  for rank = 7, 0, -1 do
    local parts, empty = {}, 0
    for file = 0, 7 do
      local p = board[21 + file + 10 * rank]
      if p == 0 then
        empty = empty + 1
      else
        if empty > 0 then parts[#parts + 1] = tostring(empty); empty = 0 end
        parts[#parts + 1] = PIECE_CHARS[p]
      end
    end
    if empty > 0 then parts[#parts + 1] = tostring(empty) end
    rows[#rows + 1] = table.concat(parts)
  end

  local cs = ""
  if pos.castle & 1 ~= 0 then cs = cs .. "K" end
  if pos.castle & 2 ~= 0 then cs = cs .. "Q" end
  if pos.castle & 4 ~= 0 then cs = cs .. "k" end
  if pos.castle & 8 ~= 0 then cs = cs .. "q" end
  if cs == "" then cs = "-" end

  local ep = (pos.ep ~= 0) and C.SQ_NAMES[pos.ep] or "-"

  return string.format("%s %s %s %s %d %d",
    table.concat(rows, "/"),
    pos.side == 0 and "w" or "b",
    cs, ep, pos.half, pos.full)
end

return FEN
