--- Opening book compiler.
--
--   lua5.4 tools/build_book.lua [--src data/book_src] [--out data/book.bin]
--                               [--filter [--depth 11] [--threshold -40] [--black-offset 40]]
--
-- SOURCE FORMAT (data/book_src/*.txt, written by hand)
--   PGN-style move trees in SAN from the start position:
--       e4! e5 Nf3 Nc6 (Nf6 Nxe5 d6) Bb5 a6
--   A parenthesis starts an alternative to the move just before it (as PGN
--   variations); they nest. Each line that starts outside any parenthesis
--   begins again from the start position. Move numbers ("12." / "12...") are
--   ignored, '#' starts a comment to the end of the line, {...} is a comment.
--   A move may carry a mark that sets its weight (a hand-set priority, not a
--   statistic):
--       Nf3!   30  preferred move
--       Nf3    10  normal book move
--       Nf3!?   4  occasional alternative
--       Nf3?    0  known to the book (so the reply is known) but never played;
--                  used for the opponent's inferior but common moves
--   The same move in the same position (also by transposition) gets the
--   highest weight it was given anywhere, except that a "?" anywhere makes it 0.
--   In a position where some move is marked "!", unmarked moves count as "!?"
--   (4): they are there to cover the opponent's sidelines, not as equal picks.
--
-- Every move is replayed with the engine's own move generator; an illegal or
-- ambiguous move aborts the build with the file, line and the position.
--
-- OUTPUT (data/book.bin)
--   "FGBK" | u32 version (1) | u32 entries |
--   entries sorted by position hash: i64 hash, u32 move, u16 weight  (14 bytes)
--   (string.pack format "<i8I4I2"). The hash is the engine's Zobrist key, so
--   transpositions share entries.
--
-- --filter searches every leaf of the tree (the position after the last move
-- of each line) to the given depth and gives weight 1 (never removed, just
-- avoided when there is an alternative) to the last move of lines that the
-- engine scores worse than --threshold cp for the side that played that move.
-- For Black the threshold is lowered by --black-offset (default 40), because
-- White's first-move advantage makes about -35 cp normal for Black in sound
-- openings. Moves already marked "?" are not searched. Every down-weighted line
-- is reported.

local script = (arg and arg[0]) or "tools/build_book.lua"
local here = script:match("^(.*[/\\])tools[/\\][^/\\]*$") or "./"
package.path = here .. "src/?.lua;" .. here .. "?.lua;" .. package.path

local C = require("core.constants")
local FEN = require("board.fen")
local Position = require("board.position")
local Notation = require("utilities.notation")
local Move = require("core.move")

local opt = { src = here .. "data/book_src", out = here .. "data/book.bin", filter = false, depth = 11,
  threshold = -40, black_offset = 40 }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--filter" then opt.filter = true
    elseif a == "--src" then i = i + 1; opt.src = arg[i]
    elseif a == "--out" then i = i + 1; opt.out = arg[i]
    elseif a == "--depth" then i = i + 1; opt.depth = tonumber(arg[i])
    elseif a == "--threshold" then i = i + 1; opt.threshold = tonumber(arg[i])
    elseif a == "--black-offset" then i = i + 1; opt.black_offset = tonumber(arg[i])
    else io.stderr:write("unknown option " .. a .. "\n"); os.exit(2) end
    i = i + 1
  end
end

local WEIGHT = { ["!"] = 30, [""] = 10, ["!?"] = 4, ["?"] = 0 }

local function list_files(dir)
  local files = {}
  local p = io.popen('ls "' .. dir .. '"/*.txt 2>/dev/null')
  if p then
    for line in p:lines() do files[#files + 1] = line end
    p:close()
  end
  table.sort(files)
  return files
end

-- entries[hash][move] = weight; forbidden[hash][move] = true
local entries, forbidden = {}, {}
local leaves = {}            -- { fen-free position clone, last move, mover, file, line }
local stats = { moves = 0, lines = 0, maxply = 0 }

local function add(hash, m, w)
  local e = entries[hash]
  if not e then e = {}; entries[hash] = e end
  if w == 0 then
    forbidden[hash] = forbidden[hash] or {}
    forbidden[hash][m] = true
  end
  if not e[m] or w > e[m] then e[m] = w end
end

local function fail(file, ln, pos, msg)
  io.stderr:write(string.format("%s:%d: %s\n  position: %s\n", file, ln, msg, FEN.generate(pos)))
  os.exit(1)
end

local function tokenize(text)
  text = text:gsub("{[^}]*}", " ")
  local toks = {}
  local ln = 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    ln = ln + 1
    line = line:gsub("#.*$", "")
    toks[#toks + 1] = { kind = "newline", ln = ln }
    for tok in line:gsub("%(", " ( "):gsub("%)", " ) "):gmatch("%S+") do
      if tok == "(" or tok == ")" then
        toks[#toks + 1] = { kind = tok, ln = ln }
      elseif not tok:match("^%d+%.+$") and not tok:match("^%d+%.%.%.$") then
        tok = tok:gsub("^%d+%.+", "")
        if tok ~= "" and tok ~= "*" and tok ~= "1-0" and tok ~= "0-1" and tok ~= "1/2-1/2" then
          toks[#toks + 1] = { kind = "move", text = tok, ln = ln }
        end
      end
    end
  end
  return toks
end

local function compile_file(path)
  local f = assert(io.open(path, "r"))
  local text = f:read("a")
  f:close()
  local name = path:match("[^/\\]+$")
  local toks = tokenize(text)
  local depth = 0
  local cur, prev = nil, nil          -- position now / before the last move
  local last_move, last_ply = nil, 0
  local stack = {}
  local function new_line()
    cur = FEN.parse(C.STARTPOS_FEN)
    prev = nil
    last_move = nil
    last_ply = 0
    stats.lines = stats.lines + 1
  end
  local function record_leaf()
    if last_move and prev then
      leaves[#leaves + 1] = { pos = cur:clone(), move = last_move, hash = prev.hash, file = name, ln = stack.ln or 0 }
    end
  end
  local pending_leaf = false
  for _, t in ipairs(toks) do
    if t.kind == "newline" then
      if depth == 0 and cur and last_move then record_leaf(); last_move = nil end
      if depth == 0 then cur = nil end
    elseif t.kind == "(" then
      if not prev then fail(name, t.ln, cur or FEN.parse(C.STARTPOS_FEN), "variation without a preceding move") end
      record_leaf()
      stack[#stack + 1] = { cur = cur, prev = prev, last_move = last_move, ply = last_ply }
      cur = prev:clone()
      prev = nil
      last_move = nil
      last_ply = last_ply - 1
      depth = depth + 1
    elseif t.kind == ")" then
      if depth == 0 then fail(name, t.ln, cur or FEN.parse(C.STARTPOS_FEN), "unbalanced ')'") end
      record_leaf()
      local s = table.remove(stack)
      cur, prev, last_move, last_ply = s.cur, s.prev, s.last_move, s.ply
      depth = depth - 1
      pending_leaf = false
    else
      if not cur then new_line() end
      local san, mark = t.text:match("^(.-)([!?]*)$")
      if WEIGHT[mark] == nil then fail(name, t.ln, cur, "unknown mark '" .. mark .. "' on " .. t.text) end
      local m, err = Notation.parse_san(cur, san)
      if not m then fail(name, t.ln, cur, "illegal or ambiguous move " .. t.text .. " (" .. tostring(err) .. ")") end
      add(cur.hash, m, WEIGHT[mark])
      prev = cur:clone()
      Position.make(cur, m)
      last_move = m
      last_ply = last_ply + 1
      if last_ply > stats.maxply then stats.maxply = last_ply end
      stats.moves = stats.moves + 1
      stack.ln = t.ln
    end
  end
  if depth ~= 0 then fail(name, #toks, cur or FEN.parse(C.STARTPOS_FEN), "unbalanced '('") end
  if cur and last_move then record_leaf() end
end

local files = list_files(opt.src)
assert(#files > 0, "no source files in " .. opt.src)
for _, path in ipairs(files) do
  local before = stats.moves
  compile_file(path)
  print(string.format("%-28s %5d moves", path:match("[^/\\]+$"), stats.moves - before))
end

-- forbidden marks override
for h, set in pairs(forbidden) do
  for m in pairs(set) do entries[h][m] = 0 end
end

-- Sibling rule: where the author marked a move "!" in a position, the
-- unmarked moves beside it were written to cover the opponent's sidelines
-- (2.a3 against 1...e5, say), not as equal choices, so they drop from 10 to 4
-- (an occasional choice, as if marked "!?").
local sibling_capped = 0
for _, moves in pairs(entries) do
  local has_main = false
  for _, w in pairs(moves) do if w >= 30 then has_main = true end end
  if has_main then
    for m, w in pairs(moves) do
      if w == 10 then moves[m] = 4; sibling_capped = sibling_capped + 1 end
    end
  end
end
print(string.format("sibling rule: %d unmarked moves beside a \"!\" move set to 4", sibling_capped))

-- optional engine sanity filter
if opt.filter then
  local Search = require("search.search")
  local lowered, checked = 0, 0
  local seen = {}
  for _, lf in ipairs(leaves) do
    local key = lf.hash .. ":" .. lf.move
    if not seen[key] and (entries[lf.hash][lf.move] or 0) > 0 then
      seen[key] = true
      checked = checked + 1
      Search.clear_hash()
      local r = Search.go(lf.pos, { depth = opt.depth })
      local mover_score = -r.score        -- r.score is for the side to move after the book move
      local limit = opt.threshold - (lf.pos.side == 0 and opt.black_offset or 0)   -- side 0 to move: Black moved
      if mover_score < limit then
        entries[lf.hash][lf.move] = 1
        lowered = lowered + 1
        print(string.format("  down-weighted (%+d cp for the mover): %s line %d, last move %s, %s",
          mover_score, lf.file, lf.ln, Move.to_uci(lf.move), FEN.generate(lf.pos)))
      end
    end
  end
  print(string.format("filter: %d leaves searched at depth %d, %d down-weighted (threshold %d cp for White, %d for Black)",
    checked, opt.depth, lowered, opt.threshold, opt.threshold - opt.black_offset))

end

-- write
local recs = {}
local npos, nplay = 0, 0
for h, moves in pairs(entries) do
  npos = npos + 1
  local playable = false
  for m, w in pairs(moves) do
    recs[#recs + 1] = { h, m, w }
    if w > 0 then playable = true end
  end
  if playable then nplay = nplay + 1 end
end
table.sort(recs, function(a, b)
  if a[1] ~= b[1] then return a[1] < b[1] end
  if a[3] ~= b[3] then return a[3] > b[3] end
  return a[2] < b[2]
end)
local parts = { "FGBK", string.pack("<I4I4", 1, #recs) }
for _, r in ipairs(recs) do parts[#parts + 1] = string.pack("<i8I4I2", r[1], r[2], r[3]) end
local out = assert(io.open(opt.out, "wb"))
out:write(table.concat(parts))
out:close()
print(string.format("book: %d lines, %d moves read, %d positions (%d with a playable move), %d entries, longest line %d plies -> %s (%d bytes)",
  stats.lines, stats.moves, npos, nplay, #recs, stats.maxply, opt.out, 12 + 14 * #recs))
