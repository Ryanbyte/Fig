--- Shared helpers for tests.

local C = require("core.constants")
local FEN = require("board.fen")
local Z = require("hashing.zobrist")

local H = {}

--- Parse a FEN or raise (tests only use valid FENs).
function H.pos(fen)
  local p, err = FEN.parse(fen)
  if not p then error("bad test FEN '" .. tostring(fen) .. "': " .. tostring(err), 2) end
  return p
end

--- Colour-mirror a FEN: flip ranks, swap piece colours, side, castling, ep.
-- A position and its mirror must have identical perft counts.
function H.mirror_fen(fen)
  local f = {}
  for tok in fen:gmatch("%S+") do f[#f + 1] = tok end
  local ranks = {}
  for r in (f[1] .. "/"):gmatch("([^/]*)/") do ranks[#ranks + 1] = r end
  local out = {}
  for i = 8, 1, -1 do
    out[#out + 1] = (ranks[i]:gsub("%a", function(c)
      if c:match("%u") then return c:lower() else return c:upper() end
    end))
  end
  local side = (f[2] == "w") and "b" or "w"
  local cs = f[3]
  if cs ~= "-" then
    cs = cs:gsub("%a", function(c)
      if c:match("%u") then return c:lower() else return c:upper() end
    end)
    -- canonical order KQkq
    local has = {}
    for ch in cs:gmatch(".") do has[ch] = true end
    cs = (has.K and "K" or "") .. (has.Q and "Q" or "") .. (has.k and "k" or "") .. (has.q and "q" or "")
  end
  local ep = f[4]
  if ep ~= "-" then
    local file, rank = ep:sub(1, 1), tonumber(ep:sub(2, 2))
    ep = file .. tostring(9 - rank)
  end
  return table.concat(out, "/") .. " " .. side .. " " .. cs .. " " .. ep .. " " .. (f[5] or "0") .. " " .. (f[6] or "1")
end

--- Snapshot everything make/unmake must restore.
function H.snapshot(pos)
  local s = { board = {}, count = {} }
  for i = 1, 120 do s.board[i] = pos.board[i] end
  for i = 1, 12 do s.count[i] = pos.count[i] end
  s.side, s.castle, s.ep, s.half, s.full = pos.side, pos.castle, pos.ep, pos.half, pos.full
  s.hash, s.n = pos.hash, pos.n
  s.ksq1, s.ksq2 = pos.ksq[1], pos.ksq[2]
  return s
end

--- Return nil if pos equals the snapshot, else a description of the first difference.
function H.diff(pos, s)
  for i = 1, 120 do
    if pos.board[i] ~= s.board[i] then return "board[" .. i .. "]" end
  end
  for i = 1, 12 do
    if pos.count[i] ~= s.count[i] then return "count[" .. i .. "]" end
  end
  for _, k in ipairs({ "side", "castle", "ep", "half", "full", "hash", "n" }) do
    if pos[k] ~= s[k] then return k end
  end
  if pos.ksq[1] ~= s.ksq1 or pos.ksq[2] ~= s.ksq2 then return "ksq" end
  return nil
end

--- Check internal consistency of a position: hash, piece counts, king squares.
-- Returns nil if consistent, else a description of the problem.
function H.check_consistent(pos)
  if Z.compute(pos) ~= pos.hash then return "incremental hash differs from recomputed hash" end
  local count = {}
  for i = 1, 12 do count[i] = 0 end
  for sq = 21, 98 do
    local p = pos.board[sq]
    if p ~= 0 and p ~= 13 then
      count[p] = count[p] + 1
      if p == 6 and pos.ksq[1] ~= sq then return "white king square wrong" end
      if p == 12 and pos.ksq[2] ~= sq then return "black king square wrong" end
    end
  end
  for i = 1, 12 do
    if count[i] ~= pos.count[i] then return "piece count wrong for piece " .. i end
  end
  if pos.hist[pos.n + 1] ~= pos.hash then return "history tail differs from hash" end
  return nil
end

--- Sorted list of UCI strings for an array of moves.
function H.uci_list(moves, n)
  local Move = require("core.move")
  local t = {}
  for i = 1, n or #moves do t[#t + 1] = Move.to_uci(moves[i]) end
  table.sort(t)
  return t
end

--- True if `moves` (UCI strings) contains `uci`.
function H.has(list, uci)
  for _, s in ipairs(list) do if s == uci then return true end end
  return false
end

H.C = C
return H
