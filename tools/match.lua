--- Engine-vs-engine match runner with SPRT (pure Lua; one process per worker).
--
--   lua5.4 tools/match.lua --a DIR --b DIR [options]
--   lua5.4 tools/match.lua DIR_A DIR_B [games] [movetime_ms] [seed]   (old form)
--
-- DIR_A / DIR_B are Fig project roots (this repository, or a checkout of
-- another release). Each engine is loaded into its own module namespace, so two
-- versions play each other inside one Lua process. Results are always reported
-- from A's point of view: put the NEW engine in A and the baseline in B.
--
-- Limits (pick one; default --nodes 5000):
--   --nodes N           fixed node budget per move. Deterministic: immune to CPU
--                       load, and the same game replays identically.
--   --movetime MS       fixed CPU time per move.
--   --tc BASE+INC       simulated clock in seconds, e.g. 10+0.1 or 1+0.05; each
--                       side's clock is charged the CPU time of its search
--                       (os.clock is per process, so other processes on the
--                       machine do not distort it). Running out of time loses.
--
-- Match control:
--   --games N           maximum number of games (default: every opening twice)
--   --openings FILE     opening suite (default tools/openings.txt); every
--                       opening is played twice, colours swapped. When the
--                       suite is exhausted it is replayed with per-move limit
--                       jitter (--jitter, default 0.1 = +-10%) so the repeated
--                       games are not identical copies.
--   --sprt              stop as soon as the SPRT decides (H0 elo0, H1 elo1);
--                       it never decides before 8 pairs (16 games)
--   --elo0 E --elo1 E   SPRT hypotheses in logistic Elo (default 0 and 5)
--   --alpha A --beta B  SPRT error rates (default 0.05 / 0.05)
--   --concurrency N     run N worker processes (default 1). Only a tool may do
--                       this; the engine itself never starts processes.
--   --seta PATH=V       override a config value of engine A before it loads,
--   --setb PATH=V       e.g. --seta search.razor_margin=300 (repeatable).
--   --hash MB           transposition table size for both engines (default 16)
--   --maxplies N        game length cap, counted as a draw (default 400)
--   --noadj             disable adjudication (see below)
--   --pgn FILE          write all games as PGN
--   --seed N            seed for the jitter (default 1)
--   --quiet             only print the final summary and SPRT state changes
--   --check-openings    replay and search every opening instead of playing
--                       (--depth N, default 9); prints the score of each line.
--
-- Adjudication (on by default): a game is a win when the winning engine
-- reports >= +1000 cp and the losing engine <= -1000 cp on 4 consecutive moves
-- each; a draw when, after ply 80, both engines report |score| <= 10 cp for 8
-- consecutive moves each. Checkmate, stalemate, insufficient material,
-- threefold repetition and the fifty-move rule end games as usual. An engine
-- that crashes or returns an illegal move loses the game (reported).
--
-- Statistics: games are paired (same opening, colours swapped). Elo and its
-- 95% interval use the variance of the pair scores (pentanomial model), which
-- removes most of the opening-imbalance noise. The SPRT log-likelihood ratio
-- uses the usual normal approximation  LLR = N (s1-s0)(2m-s0-s1) / (2 var)
-- over N pairs with mean pair score m and variance var, where s0, s1 are the
-- expected scores under elo0, elo1. Bounds: log(beta/(1-alpha)) and
-- log((1-beta)/alpha) (+-2.94 for 0.05/0.05).

local script = (arg and arg[0]) or "tools/match.lua"
local here = script:match("^(.*[/\\])tools[/\\][^/\\]*$") or "./"
local interp = arg[-1] or "lua5.4"
local orig_args = {}
for i = 1, #arg do orig_args[i] = arg[i] end

-- options ---------------------------------------------------------------------
local opt = {
  a = nil, b = nil, games = nil, nodes = nil, movetime = nil, tc = nil,
  openings = here .. "tools/openings.txt", jitter = 0.1,
  sprt = false, elo0 = 0, elo1 = 5, alpha = 0.05, beta = 0.05,
  concurrency = 1, hash = 16, maxplies = 400, noadj = false, pgn = nil, seed = 1,
  quiet = false, check_openings = false, depth = 9,
  worker = nil, out = nil, stopfile = nil,
}
local seta, setb = {}, {}
do
  local flags = { sprt = true, noadj = true, quiet = true, ["check-openings"] = true }
  local i = 1
  local positional = {}
  while i <= #arg do
    local a = arg[i]
    if a:sub(1, 2) == "--" then
      local k = a:sub(3)
      if flags[k] then
        opt[(k:gsub("%-", "_"))] = true
      else
        local v = arg[i + 1]
        if v == nil then error("missing value for " .. a) end
        i = i + 1
        if k == "seta" then seta[#seta + 1] = v
        elseif k == "setb" then setb[#setb + 1] = v
        elseif opt[k] ~= nil or k == "a" or k == "b" or k == "games" or k == "nodes"
            or k == "movetime" or k == "tc" or k == "pgn" or k == "worker" or k == "out"
            or k == "stopfile" then
          opt[k] = tonumber(v) or v
        else
          error("unknown option " .. a)
        end
      end
    else
      positional[#positional + 1] = a
    end
    i = i + 1
  end
  -- old positional form: dirA dirB [games] [movetime] [seed]
  if positional[1] then opt.a = positional[1] end
  if positional[2] then opt.b = positional[2] end
  if positional[3] then opt.games = tonumber(positional[3]) end
  if positional[4] then opt.movetime = tonumber(positional[4]) end
  if positional[5] then opt.seed = tonumber(positional[5]) end
end
if not opt.check_openings then
  assert(opt.a and opt.b, "usage: match.lua --a DIR --b DIR [options]  (see the header of tools/match.lua)")
end
opt.a = opt.a or here
if not opt.nodes and not opt.movetime and not opt.tc then opt.nodes = 5000 end
local tc_base, tc_inc
if opt.tc then
  local b, inc = tostring(opt.tc):match("^([%d%.]+)%+?([%d%.]*)$")
  assert(b, "bad --tc, expected BASE+INC in seconds")
  tc_base, tc_inc = tonumber(b) * 1000, (tonumber(inc) or 0) * 1000
end

-- engine loading --------------------------------------------------------------
local std = {}
for k in pairs(package.loaded) do std[k] = true end
local base_path = package.path

local function parse_value(v)
  if v == "true" then return true elseif v == "false" then return false end
  return tonumber(v) or v
end

-- set config field "a.b.c" (numeric path parts index arrays)
local function set_path(tbl, path, value)
  local parts = {}
  for p in path:gmatch("[^%.]+") do parts[#parts + 1] = tonumber(p) or p end
  for j = 1, #parts - 1 do
    tbl = tbl[parts[j]]
    if type(tbl) ~= "table" then error("bad config path " .. path) end
  end
  if tbl[parts[#parts]] == nil then error("unknown config field " .. path) end
  tbl[parts[#parts]] = value
end

local function load_engine(root, overrides)
  for k in pairs(package.loaded) do if not std[k] then package.loaded[k] = nil end end
  if root:sub(-1) ~= "/" then root = root .. "/" end
  package.path = root .. "src/?.lua;" .. root .. "?.lua;" .. base_path
  local e = { root = root }
  -- config first, so overrides are seen by modules that snapshot it at load time
  e.config = require("config")
  for _, ov in ipairs(overrides or {}) do
    local path, v = ov:match("^([^=]+)=(.*)$")
    assert(path, "bad override " .. ov)
    set_path(e.config, path, parse_value(v))
  end
  e.C = require("core.constants")
  e.Position = require("board.position")
  e.FEN = require("board.fen")
  e.Rules = require("board.rules")
  e.Movegen = require("movegen.movegen")
  e.Notation = require("utilities.notation")
  e.Move = require("core.move")
  e.Search = require("search.search")
  e.Search.set_hash(opt.hash)
  return e
end

-- opening suite ---------------------------------------------------------------
local function read_openings(path)
  local f = assert(io.open(path, "r"), "cannot open opening file " .. path)
  local list = {}
  local ln = 0
  for line in f:lines() do
    ln = ln + 1
    if not line:match("^%s*#") and line:match("%S") then
      local moves, label = line:match("^([^|]*)|?%s*(.-)%s*$")
      local mv = {}
      for tok in moves:gmatch("%S+") do mv[#mv + 1] = tok end
      if #mv > 0 then list[#list + 1] = { san = mv, label = label, line = ln } end
    end
  end
  f:close()
  return list
end

-- convert SAN lines to UCI with the reference engine (rejects illegal lines)
local function resolve_openings(ref, list)
  local ok = {}
  for _, o in ipairs(list) do
    local pos = ref.FEN.parse(ref.C.STARTPOS_FEN)
    local uci, bad = {}, nil
    for j, san in ipairs(o.san) do
      local m, err = ref.Notation.parse_san(pos, san)
      if not m then bad = string.format("ply %d '%s': %s", j, san, tostring(err)); break end
      uci[#uci + 1] = ref.Move.to_uci(m)
      ref.Position.make(pos, m)
    end
    if bad then
      io.stderr:write(string.format("opening line %d (%s) rejected: %s\n", o.line, o.label, bad))
    elseif not ref.Movegen.has_legal_move(pos) then
      io.stderr:write(string.format("opening line %d ends the game; rejected\n", o.line))
    else
      o.uci = uci
      ok[#ok + 1] = o
    end
  end
  return ok
end

-- check-openings mode ---------------------------------------------------------
if opt.check_openings then
  local ref = load_engine(opt.a)
  local list = resolve_openings(ref, read_openings(opt.openings))
  print(string.format("%d legal openings; searching each to depth %d with %s", #list, opt.depth, opt.a))
  local scores = {}
  for i, o in ipairs(list) do
    local pos = ref.FEN.parse(ref.C.STARTPOS_FEN)
    for _, u in ipairs(o.uci) do ref.Position.make(pos, ref.Notation.parse_uci(pos, u)) end
    ref.Search.clear_hash()
    local r = ref.Search.go(pos, { depth = opt.depth })
    local white = (pos.side == 0) and r.score or -r.score
    scores[i] = white
    print(string.format("%3d  line %3d  %+5d  %-34s %s", i, o.line, white, o.label, table.concat(o.san, " ")))
  end
  local hist = { 0, 0, 0, 0 }
  for _, s in ipairs(scores) do
    local a = math.abs(s)
    if a <= 30 then hist[1] = hist[1] + 1 elseif a <= 60 then hist[2] = hist[2] + 1
    elseif a <= 100 then hist[3] = hist[3] + 1 else hist[4] = hist[4] + 1 end
  end
  print(string.format("|score| <= 30: %d   31..60: %d   61..100: %d   > 100: %d", hist[1], hist[2], hist[3], hist[4]))
  return
end

-- the game --------------------------------------------------------------------
local A = load_engine(opt.a, seta)
local B = load_engine(opt.b, setb)
local ref = A
local OPENINGS = resolve_openings(ref, read_openings(opt.openings))
assert(#OPENINGS > 0, "no usable openings")
local NOPEN = #OPENINGS
local max_games = opt.games or 2 * NOPEN
local max_pairs = (max_games + 1) // 2

local clock = os.clock

-- tiny deterministic RNG (xorshift, 32-bit) for the limit jitter
local function rng(seed)
  local s = (seed * 2654435761) & 0xffffffff
  if s == 0 then s = 1 end
  return function()
    s = s ~ ((s << 13) & 0xffffffff); s = s ~ (s >> 17); s = s ~ ((s << 5) & 0xffffffff)
    return s / 4294967296
  end
end

--- Play one game. Returns result ("1-0"/"0-1"/"1/2-1/2"), reason, info table.
local function play(white, black, opening, jitter_rand)
  local players = { [0] = white, [1] = black }
  local posW = white.FEN.parse(white.C.STARTPOS_FEN)
  local posB = black.FEN.parse(black.C.STARTPOS_FEN)
  local judge = ref.FEN.parse(ref.C.STARTPOS_FEN)
  local san = {}
  local function apply(uci)
    local m = ref.Notation.parse_uci(judge, uci)
    if not m then return false end
    san[#san + 1] = ref.Notation.to_san(judge, m)
    ref.Position.make(judge, m)
    white.Position.make(posW, white.Notation.parse_uci(posW, uci))
    black.Position.make(posB, black.Notation.parse_uci(posB, uci))
    return true
  end
  for _, u in ipairs(opening.uci) do assert(apply(u)) end
  white.Search.clear_hash(); black.Search.clear_hash()
  local pos_of = { [0] = posW, [1] = posB }
  local clocks = { [0] = tc_base, [1] = tc_base }
  local last_score = { [0] = 0, [1] = 0 }
  local win_run, draw_run = 0, 0
  local info = { san = san, plies = 0 }
  local inc_of = tc_inc
  for ply = 1, opt.maxplies do
    local st = ref.Rules.status(judge, true)
    if st.over then return st.result, st.reason, info end
    local side = judge.side
    local eng = players[side]
    local limits
    local scale = jitter_rand and (1 + opt.jitter * (2 * jitter_rand() - 1)) or 1
    if opt.nodes then
      limits = { nodes = math.max(1, math.floor(opt.nodes * scale)) }
    elseif opt.movetime then
      limits = { movetime = math.max(1, math.floor(opt.movetime * scale)) }
    else
      limits = { wtime = math.floor(clocks[0]), btime = math.floor(clocks[1]), winc = inc_of, binc = inc_of }
    end
    local t0 = clock()
    local ok, r = pcall(eng.Search.go, pos_of[side], limits, {})
    local used = (clock() - t0) * 1000
    local loser = side == 0 and "0-1" or "1-0"
    if not ok then
      info.error = tostring(r)
      return loser, "crash", info
    end
    if opt.tc then
      clocks[side] = clocks[side] - used
      if clocks[side] < 0 then return loser, "time forfeit", info end
      clocks[side] = clocks[side] + inc_of
    end
    if not r.best then return "1/2-1/2", "no move returned", info end
    local uci = ref.Move.to_uci(r.best)
    if not apply(uci) then
      info.error = "illegal move " .. uci
      return loser, "illegal move", info
    end
    info.plies = ply
    -- adjudication (scores are from the mover's point of view)
    last_score[side] = r.score
    if not opt.noadj then
      local s, o = last_score[side], last_score[1 - side]
      if s >= 1000 and o <= -1000 then win_run = win_run + 1
      elseif s <= -1000 and o >= 1000 then win_run = win_run + 1
      else win_run = 0 end
      if win_run >= 8 then
        return (s > 0) == (side == 0) and "1-0" or "0-1", "adjudicated win", info
      end
      if #san > 80 and math.abs(s) <= 10 and math.abs(o) <= 10 then draw_run = draw_run + 1 else draw_run = 0 end
      if draw_run >= 16 then return "1/2-1/2", "adjudicated draw", info end
    end
  end
  return "1/2-1/2", "max plies", info
end

local function score_for_a(res, a_is_white)
  if res == "1-0" then return a_is_white and 1 or 0 end
  if res == "0-1" then return a_is_white and 0 or 1 end
  return 0.5
end

local pgn_file
local function pgn_write(pair, game, white_name, black_name, res, reason, info, label)
  if not pgn_file then return end
  pgn_file:write(string.format('[Event "Fig match"]\n[Round "%d.%d"]\n[White "%s"]\n[Black "%s"]\n[Result "%s"]\n[Opening "%s"]\n[Termination "%s"]\n\n',
    pair, game, white_name, black_name, res, label or "", reason or ""))
  local parts = {}
  for i, s in ipairs(info.san) do
    if i % 2 == 1 then parts[#parts + 1] = ((i + 1) // 2) .. "." end
    parts[#parts + 1] = s
  end
  parts[#parts + 1] = res
  local line, out = "", {}
  for _, p in ipairs(parts) do
    if #line + #p + 1 > 79 then out[#out + 1] = line; line = p
    else line = (line == "") and p or (line .. " " .. p) end
  end
  out[#out + 1] = line
  pgn_file:write(table.concat(out, "\n"), "\n\n")
  pgn_file:flush()
end

--- Play pair p (1-based). Returns a record.
local function play_pair(p)
  local oi = (p - 1) % NOPEN + 1
  local cycle = (p - 1) // NOPEN
  local o = OPENINGS[oi]
  local rec = { pair = p, s = {}, reason = {}, plies = {}, err = {} }
  for g = 1, 2 do
    local jr = (cycle > 0 and opt.jitter > 0) and rng(opt.seed * 1000003 + p * 7 + g) or nil
    local a_white = (g == 1)
    local res, reason, info
    if a_white then res, reason, info = play(A, B, o, jr) else res, reason, info = play(B, A, o, jr) end
    rec.s[g] = score_for_a(res, a_white)
    rec.reason[g] = reason
    rec.plies[g] = info.plies
    rec.err[g] = info.error
    pgn_write(p, g, a_white and "A" or "B", a_white and "B" or "A", res, reason, info, o.label)
  end
  return rec
end

-- statistics ------------------------------------------------------------------
local function logistic(elo) return 1 / (1 + 10 ^ (-elo / 400)) end
local function elo_of(s)
  if s <= 0 then return -math.huge elseif s >= 1 then return math.huge end
  return -400 * math.log(1 / s - 1, 10)
end
local function erf(x)          -- Abramowitz & Stegun 7.1.26
  local sign = x < 0 and -1 or 1
  x = math.abs(x)
  local t = 1 / (1 + 0.3275911 * x)
  local y = 1 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * math.exp(-x * x)
  return sign * y
end

local MIN_PAIRS = 8
local LA = math.log(opt.beta / (1 - opt.alpha))
local LB = math.log((1 - opt.beta) / opt.alpha)

local function stats(recs)
  local w, d, l = 0, 0, 0
  local penta = { [0] = 0, 0, 0, 0, 0 }
  local n, sum, sum2 = 0, 0, 0
  local reasons = {}
  for _, r in pairs(recs) do
    for g = 1, 2 do
      if r.s[g] == 1 then w = w + 1 elseif r.s[g] == 0 then l = l + 1 else d = d + 1 end
      reasons[r.reason[g]] = (reasons[r.reason[g]] or 0) + 1
    end
    local x = (r.s[1] + r.s[2]) / 2
    penta[math.floor(x * 4 + 0.5)] = penta[math.floor(x * 4 + 0.5)] + 1
    n = n + 1; sum = sum + x; sum2 = sum2 + x * x
  end
  local st = { w = w, d = d, l = l, pairs = n, penta = penta, reasons = reasons }
  if n == 0 then return st end
  local m = sum / n
  local var = sum2 / n - m * m
  -- With few pairs (or two identical deterministic engines) the sample variance
  -- can be ~0, which would make the LLR explode; real engine matches have a
  -- per-pair variance of roughly 0.03..0.15, so floor it well below that.
  if var < 0.01 then var = 0.01 end
  st.score = m
  st.elo = elo_of(m)
  local se = math.sqrt(var / n)
  st.elo_lo = elo_of(math.max(m - 1.96 * se, 1e-4))
  st.elo_hi = elo_of(math.min(m + 1.96 * se, 1 - 1e-4))
  local s0, s1 = logistic(opt.elo0), logistic(opt.elo1)
  st.llr = n * (s1 - s0) * (2 * m - s0 - s1) / (2 * var)
  st.los = (w + l > 0) and 0.5 * (1 + erf((w - l) / math.sqrt(2 * (w + l)))) or 0.5
  return st
end

local function fmt_stats(st)
  if not st.score then return "no games" end
  return string.format("+%d =%d -%d  (%d games)  score %.1f%%  Elo %+.1f [%+.1f, %+.1f]  LOS %.1f%%  LLR %.2f [%.2f, %.2f]",
    st.w, st.d, st.l, st.w + st.d + st.l, st.score * 100, st.elo, st.elo_lo, st.elo_hi,
    st.los * 100, st.llr, LA, LB)
end

local function limit_text()
  if opt.nodes then return opt.nodes .. " nodes/move" end
  if opt.movetime then return opt.movetime .. " ms/move" end
  return "tc " .. opt.tc
end

-- worker mode: play pairs k, k+n, ... and append records to a file ---------------
local function rec_line(r)
  return string.format("PAIR %d %s %s %s|%s %d %d %s|%s\n", r.pair, r.s[1], r.s[2],
    (r.reason[1]:gsub("%s", "_")), (r.reason[2]:gsub("%s", "_")), r.plies[1], r.plies[2],
    ((r.err[1] or "-"):gsub("[%s|]", "_")), ((r.err[2] or "-"):gsub("[%s|]", "_")))
end
local function parse_rec(line)
  local p, s1, s2, r1, r2, p1, p2, e1, e2 = line:match("^PAIR (%d+) (%S+) (%S+) ([^|]*)|(%S+) (%d+) (%d+) ([^|]*)|(%S+)")
  if not p then return nil end
  return { pair = tonumber(p), s = { tonumber(s1), tonumber(s2) },
    reason = { (r1:gsub("_", " ")), (r2:gsub("_", " ")) }, plies = { tonumber(p1), tonumber(p2) },
    err = { e1 ~= "-" and e1 or nil, e2 ~= "-" and e2 or nil } }
end

local function file_exists(path)
  local f = io.open(path, "r")
  if f then f:close(); return true end
  return false
end

if opt.pgn then pgn_file = assert(io.open(opt.pgn, "a")) end

if opt.worker then
  local k, n = tostring(opt.worker):match("^(%d+)/(%d+)$")
  k, n = tonumber(k), tonumber(n)
  local out = assert(io.open(opt.out, "w"))
  local ok, err = pcall(function()
    for p = k + 1, max_pairs, n do
      if opt.stopfile and file_exists(opt.stopfile) then break end
      out:write(rec_line(play_pair(p)))
      out:flush()
    end
  end)
  if not ok then out:write("ERROR " .. tostring(err):gsub("\n", " | ") .. "\n") end
  out:write("DONE\n")
  out:close()
  return
end

-- main ------------------------------------------------------------------------
print(string.format("match: A=%s  B=%s  %s  openings=%d  max games=%d  %s  concurrency=%d  (%s)",
  opt.a, opt.b, limit_text(), NOPEN, max_pairs * 2,
  opt.sprt and string.format("SPRT elo0=%g elo1=%g alpha=%g beta=%g", opt.elo0, opt.elo1, opt.alpha, opt.beta) or "no SPRT",
  opt.concurrency, _VERSION))
if #seta > 0 then print("  A overrides: " .. table.concat(seta, " ")) end
if #setb > 0 then print("  B overrides: " .. table.concat(setb, " ")) end

local recs, done = {}, 0
local t0 = os.time()
local verdict
local function report(r)
  done = done + 1
  local st = stats(recs)
  if not opt.quiet then
    local o = OPENINGS[(r.pair - 1) % NOPEN + 1]
    print(string.format("pair %3d %-28s A(w) %-3s A(b) %-3s | %s  [%ds]", r.pair, o.label:sub(1, 28),
      r.s[1] == 1 and "1" or (r.s[1] == 0 and "0" or "1/2"),
      r.s[2] == 1 and "1" or (r.s[2] == 0 and "0" or "1/2"), fmt_stats(st), os.time() - t0))
    for g = 1, 2 do
      if r.err[g] then print(string.format("    game %d: %s (%s)", g, r.reason[g], r.err[g])) end
    end
    io.stdout:flush()
  end
  -- the SPRT may only stop the match after MIN_PAIRS pairs
  if opt.sprt and st.llr and not verdict and st.pairs >= MIN_PAIRS then
    local at = string.format(" at %d games, LLR %.2f, %s", st.w + st.d + st.l, st.llr, fmt_stats(st))
    if st.llr >= LB then verdict = "H1 accepted (A is stronger by about elo1 or more)" .. at
    elseif st.llr <= LA then verdict = "H0 accepted (A is not stronger by elo1)" .. at end
    if verdict and opt.quiet then print("SPRT decided: " .. verdict) end
  end
end

if opt.concurrency <= 1 then
  for p = 1, max_pairs do
    local r = play_pair(p)
    recs[p] = r
    report(r)
    if verdict then break end
  end
else
  local tag = string.format("/tmp/fig_match_%d_%d", os.time(), math.random(1, 1e9))
  local stopfile = tag .. ".stop"
  local outs = {}
  for k = 0, opt.concurrency - 1 do
    local args = {}
    for _, a in ipairs(orig_args) do args[#args + 1] = string.format("%q", a) end
    local skip_next = false
    local filtered = {}
    for _, a in ipairs(args) do
      if skip_next then skip_next = false
      elseif a == '"--concurrency"' or a == '"--pgn"' then skip_next = true
      else filtered[#filtered + 1] = a end
    end
    outs[k] = string.format("%s.%d.out", tag, k)
    local cmd = string.format('%s %q %s --worker %d/%d --out %q --stopfile %q%s > %s.%d.log 2>&1 & echo $! > %s.%d.pid',
      interp, script, table.concat(filtered, " "), k, opt.concurrency, outs[k], stopfile,
      opt.pgn and string.format(" --pgn %q", opt.pgn .. "." .. k) or "", tag, k, tag, k)
    os.execute(cmd)
  end
  local finished = {}
  local seen = {}
  local worker_failed = false
  while true do
    os.execute("sleep 1")
    local all_done = true
    for k = 0, opt.concurrency - 1 do
      local f = io.open(outs[k], "r")
      local wd = false
      if f then
        for line in f:lines() do
          if line == "DONE" then wd = true
          elseif line:sub(1, 6) == "ERROR " then
            if not seen["err" .. k] then
              seen["err" .. k] = true
              io.stderr:write("worker " .. k .. " failed: " .. line:sub(7) .. "\n")
              worker_failed = true
            end
          else
            local r = parse_rec(line)
            if r and not seen[r.pair] then
              seen[r.pair] = true
              recs[r.pair] = r
              report(r)
            end
          end
        end
        f:close()
      end
      finished[k] = finished[k] or wd
      if not finished[k] then all_done = false end
    end
    -- a worker that dies without writing DONE (killed, out of memory) would
    -- hang the match: treat a vanished worker process as finished and failed
    for k = 0, opt.concurrency - 1 do
      if not finished[k] then
        local pf = io.open(string.format("%s.%d.pid", tag, k), "r")
        local pid = pf and pf:read("l")
        if pf then pf:close() end
        if pid and not os.execute("kill -0 " .. pid .. " 2>/dev/null") then
          -- re-read once: it may have finished between the read and the check
          local f = io.open(outs[k], "r")
          local txt = f and f:read("a") or ""
          if f then f:close() end
          if not txt:find("DONE", 1, true) then
            io.stderr:write("worker " .. k .. " died without finishing\n")
            worker_failed = true
            finished[k] = true
          end
        end
      end
    end
    all_done = true
    for k = 0, opt.concurrency - 1 do if not finished[k] then all_done = false end end
    if (verdict or worker_failed) and not file_exists(stopfile) then
      local f = io.open(stopfile, "w"); f:write("stop\n"); f:close()
    end
    if all_done then break end
  end
  for k = 0, opt.concurrency - 1 do
    os.remove(outs[k])
    os.remove(string.format("%s.%d.pid", tag, k))
    local logf = io.open(string.format("%s.%d.log", tag, k), "r")
    if logf then
      local txt = logf:read("a"); logf:close()
      if txt:match("%S") then io.stderr:write("worker " .. k .. " log:\n" .. txt) end
      os.remove(string.format("%s.%d.log", tag, k))
    end
  end
  os.remove(stopfile)
end

local st = stats(recs)
print(string.rep("-", 78))
print(string.format("RESULT A=%s B=%s %s: %s", opt.a, opt.b, limit_text(), fmt_stats(st)))
if st.penta then
  print(string.format("pair scores (A): 0:%d 0.5:%d 1:%d 1.5:%d 2:%d", st.penta[0], st.penta[1], st.penta[2], st.penta[3], st.penta[4]))
  local rs = {}
  for k, v in pairs(st.reasons) do rs[#rs + 1] = k .. "=" .. v end
  table.sort(rs)
  print("terminations: " .. table.concat(rs, ", "))
end
if opt.sprt then print("SPRT: " .. (verdict or "no decision (game limit reached)")) end
