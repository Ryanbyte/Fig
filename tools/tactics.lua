--- Run (or verify) the tactical / regression suite in tools/tactics_suite.lua.
--
--   lua5.4 tools/tactics.lua [--time MS | --depth N | --nodes N] [--root DIR]
--                            [--filter TEXT] [--quiet]
--   lua5.4 tools/tactics.lua --verify [--vtime MS] [--adepth N] [--margin CP]
--   lua5.4 tools/tactics.lua --fens          (print id, FEN and solutions)
--   --part K/N  only the K-th of N interleaved slices of the suite (K = 1..N),
--               e.g. to verify in two processes
--
-- Run mode: every position gets a fresh search (hash and history cleared) with
-- the given limit (default --time 1000, i.e. 1 s of CPU per position) using the
-- engine in --root (default: this repository; e.g. a checkout of an older release as the
-- baseline). A position counts as solved when the engine's best move is one
-- of the listed solutions. Prints the solved count per category and in total,
-- plus the "solve time": the CPU time of the first completed iteration from
-- which the engine's best move was a solution and stayed one until the end
-- (an unsolved position counts as the full time limit). The summed solve time
-- keeps measuring progress when the solved count is already at the maximum.
--
-- Verify mode (checks the suite itself, not the engine): searches each
-- position for --vtime ms (default 10000) and, separately, scores EVERY legal
-- root move with a fixed-depth search of the reply position (--adepth,
-- default 7). It reports the deep-search move and score, the best listed
-- solution and the best non-solution move. The value of the solution is the
-- better of its fixed-depth score and the deep-search score (when the deep
-- search chose a solution), because long wins such as pawn breakthroughs are
-- beyond the fixed-depth reply search. A position is flagged when
--   * a listed solution is not legal SAN in the position,
--   * the side not to move is in check (illegal position),
--   * some non-solution move scores within --margin cp (default 100) of the
--     best solution (or is an equally fast mate), i.e. the solution is not
--     clearly unique, or
--   * the deep search prefers a non-solution move.

-- Library use (tests): set TACTICS_LIBRARY = true (and optionally TACTICS_ROOT,
-- the repository root) before dofile(); the file then returns the Tactics table
-- without parsing arguments or touching package.path.
local LIB = rawget(_G, "TACTICS_LIBRARY")
local script = (not LIB and arg and arg[0]) or "tools/tactics.lua"
local here = rawget(_G, "TACTICS_ROOT") or script:match("^(.*[/\\])tools[/\\][^/\\]*$") or "./"

local opt = { root = here, time = nil, depth = nil, nodes = nil, filter = nil, quiet = false,
  verify = false, vtime = 10000, adepth = 7, margin = 100, fens = false, part = nil }
if not LIB then
  local flags = { quiet = true, verify = true, fens = true }
  local i = 1
  while i <= #arg do
    local a = arg[i]
    local k = a:match("^%-%-(.+)$")
    if not k or opt[k] == nil and not (k == "time" or k == "depth" or k == "nodes" or k == "filter" or k == "part") then
      io.stderr:write("unknown option " .. a .. "\n"); os.exit(2)
    end
    if flags[k] then opt[k] = true
    else
      i = i + 1
      opt[k] = tonumber(arg[i]) or arg[i]
    end
    i = i + 1
  end
end
if not opt.time and not opt.depth and not opt.nodes then opt.time = 1000 end
if opt.root:sub(-1) ~= "/" then opt.root = opt.root .. "/" end
if not LIB then package.path = opt.root .. "src/?.lua;" .. opt.root .. "?.lua;" .. package.path end

local C = require("core.constants")
local FEN = require("board.fen")
local Position = require("board.position")
local Movegen = require("movegen.movegen")
local Notation = require("utilities.notation")
local Move = require("core.move")
local Search = require("search.search")

-- the suite lives next to this script (independent of --root)
local suite_path = here .. "tools/tactics_suite.lua"
local SUITE = dofile(suite_path)

local Tactics = {}

-- position construction -----------------------------------------------------------
local LETTERS = { K = "k", Q = "q", R = "r", B = "b", N = "n", P = "p" }

--- Build a FEN from piece lists ("Kg1 Rd1 Pf2", ...).
function Tactics.build_fen(w, b, stm)
  local grid = {}
  for r = 1, 8 do grid[r] = {} end
  local function put(list, white)
    for tok in list:gmatch("%S+") do
      local pc, f, r = tok:match("^([KQRBNP])([a-h])([1-8])$")
      assert(pc, "bad piece token '" .. tok .. "'")
      local file, rank = f:byte() - 96, tonumber(r)
      assert(not grid[rank][file], "two pieces on " .. f .. r)
      grid[rank][file] = white and pc or LETTERS[pc]
    end
  end
  put(w, true)
  put(b, false)
  local rows = {}
  for rank = 8, 1, -1 do
    local s, empty = "", 0
    for file = 1, 8 do
      local p = grid[rank][file]
      if p then
        if empty > 0 then s = s .. empty; empty = 0 end
        s = s .. p
      else
        empty = empty + 1
      end
    end
    if empty > 0 then s = s .. empty end
    rows[#rows + 1] = s
  end
  return table.concat(rows, "/") .. " " .. stm .. " - - 0 1"
end

-- colour mirror of a piece list: swap colours, reflect ranks
local function mirror_list(list)
  local out = {}
  for tok in list:gmatch("%S+") do
    local pc, f, r = tok:match("^([KQRBNP])([a-h])([1-8])$")
    out[#out + 1] = pc .. f .. (9 - tonumber(r))
  end
  return table.concat(out, " ")
end

local function mirror_sq(sq)        -- mailbox square, rank reflected
  local f, r = sq % 10, sq // 10 - 2
  return (7 - r + 2) * 10 + f
end

--- Resolve the suite into { id, theme, fen, bm = {moves}, bm_san = {...} } entries.
-- Returns the list and a list of error strings.
function Tactics.load()
  local by_id, list, errors = {}, {}, {}
  for _, e in ipairs(SUITE) do by_id[e.id] = e end
  for _, e in ipairs(SUITE) do
    local src, flipped = e, false
    if e.flip then
      src = by_id[e.flip]
      flipped = true
      if not src then errors[#errors + 1] = e.id .. ": unknown flip source " .. e.flip; goto next end
    end
    do
      local w, b, stm = src.w, src.b, src.stm
      if flipped then w, b, stm = mirror_list(src.b), mirror_list(src.w), (src.stm == "w") and "b" or "w" end
      local ok, fen = pcall(Tactics.build_fen, w, b, stm)
      if not ok then errors[#errors + 1] = e.id .. ": " .. tostring(fen); goto next end
      local valid, why = FEN.validate(fen)
      if not valid then errors[#errors + 1] = e.id .. ": invalid FEN " .. fen .. " (" .. tostring(why) .. ")"; goto next end
      local pos = FEN.parse(fen)
      -- the side that is not to move must not be in check
      local them_king
      for sq = 21, 98 do
        if pos.board[sq] == ((pos.side == 0) and 12 or 6) then them_king = sq end
      end
      if them_king and pos:is_attacked(them_king, pos.side) then
        errors[#errors + 1] = e.id .. ": side not to move is in check"; goto next
      end
      if not Movegen.has_legal_move(pos) then errors[#errors + 1] = e.id .. ": no legal move"; goto next end
      local bm, bm_san = {}, {}
      local srcpos = flipped and FEN.parse(Tactics.build_fen(src.w, src.b, src.stm)) or pos
      for _, san in ipairs(src.bm) do
        local m = Notation.parse_san(srcpos, san)
        if not m then errors[#errors + 1] = e.id .. ": solution '" .. san .. "' is not legal"; goto next end
        if flipped then
          local from, to, promo = mirror_sq(Move.from(m)), mirror_sq(Move.to(m)), Move.promo(m)
          local found
          for _, lm in ipairs(Notation.legal_moves(pos)) do
            if Move.from(lm) == from and Move.to(lm) == to and Move.promo(lm) == promo then found = lm end
          end
          if not found then errors[#errors + 1] = e.id .. ": mirrored solution missing"; goto next end
          m = found
        end
        bm[#bm + 1] = m
        bm_san[#bm_san + 1] = Notation.to_san(pos, m)
      end
      list[#list + 1] = { id = e.id, theme = flipped and (src.theme .. " (mirrored)") or src.theme,
        fen = fen, bm = bm, bm_san = bm_san, category = e.id:match("^(%u+%d?)") }
    end
    ::next::
  end
  return list, errors
end

local function is_solution(entry, m)
  for _, b in ipairs(entry.bm) do if b == m then return true end end
  return false
end

-- run as a library (tests require this file with TACTICS_LIBRARY set)
if LIB then return Tactics end

local list, errors = Tactics.load()
for _, e in ipairs(errors) do io.stderr:write("suite error: " .. e .. "\n") end
if opt.part then
  local k, n = tostring(opt.part):match("^(%d+)/(%d+)$")
  k, n = tonumber(k), tonumber(n)
  local sub = {}
  for i, e in ipairs(list) do if (i - 1) % n == k - 1 then sub[#sub + 1] = e end end
  list = sub
end

if opt.fens then
  for _, e in ipairs(list) do print(string.format("%-8s %-60s %s", e.id, e.fen, table.concat(e.bm_san, " "))) end
  return
end

local MATE, MATE_BOUND = C.MATE, C.MATE_BOUND
local function score_str(s)
  if s >= MATE_BOUND then return "#" .. ((MATE - s + 1) // 2) end
  if s <= -MATE_BOUND then return "#-" .. ((MATE + s + 1) // 2) end
  return string.format("%+d", s)
end

if opt.verify then
  print(string.format("verify: %d positions, deep search %d ms, all root moves at depth %d, margin %d cp (%s)",
    #list, opt.vtime, opt.adepth, opt.margin, _VERSION))
  local flagged = 0
  for _, e in ipairs(list) do
    if opt.filter and not e.id:find(opt.filter, 1, true) then goto skip end
    do
      local pos = FEN.parse(e.fen)
      Search.clear_hash()
      local deep = Search.go(pos, { movetime = opt.vtime })
      -- score every root move: search the reply position, negate
      local best_sol, best_alt, best_alt_move = -math.huge, -math.huge, nil
      for _, m in ipairs(Notation.legal_moves(pos)) do
        Position.make(pos, m)
        local s
        if not Movegen.has_legal_move(pos) then
          s = pos:in_check() and MATE - 1 or 0
        else
          Search.clear_hash()
          local r = Search.go(pos, { depth = opt.adepth - 1 })
          s = -r.score
          if s >= MATE_BOUND then s = s - 1 elseif s <= -MATE_BOUND then s = s + 1 end
        end
        Position.unmake(pos)
        if is_solution(e, m) then
          if s > best_sol then best_sol = s end
        elseif s > best_alt then
          best_alt, best_alt_move = s, m
        end
      end
      if is_solution(e, deep.best) and deep.score > best_sol then best_sol = deep.score end
      local problems = {}
      if not is_solution(e, deep.best) then problems[#problems + 1] = "deep search plays " .. Notation.to_san(pos, deep.best) end
      if best_alt_move then
        local close
        if best_sol >= MATE_BOUND then close = best_alt >= best_sol
        else close = best_alt >= best_sol - opt.margin end
        if close then problems[#problems + 1] = "alternative " .. Notation.to_san(pos, best_alt_move) .. " " .. score_str(best_alt) end
      end
      if #problems > 0 then flagged = flagged + 1 end
      print(string.format("%-8s %-4s deep %-7s %-6s d%-2d | sol %-7s alt %-7s %-6s %s",
        e.id, #problems > 0 and "FLAG" or "ok", Notation.to_san(pos, deep.best), score_str(deep.score), deep.depth,
        score_str(best_sol), best_alt_move and Notation.to_san(pos, best_alt_move) or "-",
        best_alt_move and score_str(best_alt) or "", table.concat(problems, "; ")))
      io.stdout:flush()
    end
    ::skip::
  end
  print(string.format("%d flagged, %d suite errors", flagged, #errors))
  return
end

-- run mode -----------------------------------------------------------------------
local limits_text = opt.time and (opt.time .. " ms") or (opt.depth and ("depth " .. opt.depth)) or (opt.nodes .. " nodes")
print(string.format("tactics: %d positions, %s per position, engine %s (%s)", #list, limits_text, opt.root, _VERSION))
local solved, total = 0, 0
local solve_time = 0
local cat_s, cat_n, cats = {}, {}, {}
local t0 = os.clock()
local total_nodes = 0
for _, e in ipairs(list) do
  if opt.filter and not e.id:find(opt.filter, 1, true) then goto skip end
  do
    local pos = FEN.parse(e.fen)
    Search.clear_hash()
    local limits = { movetime = opt.time, depth = opt.depth, nodes = opt.nodes }
    -- track per-iteration best moves to find when the solution was first found for good
    local solved_since = nil
    local info = function(line)
      local t = tonumber(line:match(" time (%d+)"))
      local first = line:match(" pv (%S+)")
      local m = first and Notation.parse_uci(pos, first)
      if m and is_solution(e, m) then
        if not solved_since then solved_since = t end
      else
        solved_since = nil
      end
    end
    local r = Search.go(pos, limits, { info = info })
    total_nodes = total_nodes + r.nodes
    local ok = r.best and is_solution(e, r.best)
    local st = (ok and solved_since) or (opt.time or r.time_ms)
    if not ok then st = opt.time or r.time_ms end
    solve_time = solve_time + st
    total = total + 1
    if ok then solved = solved + 1 end
    local c = e.category
    if not cat_n[c] then cat_n[c] = 0; cat_s[c] = 0; cats[#cats + 1] = c end
    cat_n[c] = cat_n[c] + 1
    if ok then cat_s[c] = cat_s[c] + 1 end
    if not opt.quiet then
      print(string.format("%-8s %-6s %-8s %-7s d%-2d %5d ms  expected %-14s %s", e.id, ok and "ok" or "MISS",
        r.best and Notation.to_san(pos, r.best) or "-", score_str(r.score), r.depth, st,
        table.concat(e.bm_san, ","), e.theme))
    end
  end
  ::skip::
end
local parts = {}
for _, c in ipairs(cats) do parts[#parts + 1] = string.format("%s %d/%d", c, cat_s[c], cat_n[c]) end
print(string.rep("-", 72))
print("by category: " .. table.concat(parts, "  "))
print(string.format("SOLVED %d / %d  (%s per position, %.1fs total, %d nodes)  solve time %d ms", solved, total,
  limits_text, os.clock() - t0, total_nodes, solve_time))
