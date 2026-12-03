--- Sampling profiler for Fig (pure Lua, debug library only).
--
--   lua5.4 tools/profile.lua [options]
--
--   --root DIR       engine project root to profile (default: this repository)
--   --depth N        fixed search depth per position (default 8)
--   --interval N     VM instructions between samples (default 1000)
--   --top N          rows in the function tables (default 30)
--   --lines N        rows in the source-line table (default 40)
--   --set NAME       position set: all (default), mid, end
--   --noprof         only time the clean run (no hook), print nps per position
--
-- Method: debug.sethook(f, "", interval) fires every `interval` VM
-- instructions. Each sample is attributed to the function and source line on
-- top of the Lua stack, and is weighted by the CPU time (os.clock) that passed
-- since the previous sample. The weighting matters: a count hook only counts
-- Lua VM instructions, so time spent inside C library functions
-- (string.byte, table.concat, ...) would otherwise be invisible; with the
-- weight it is charged to the Lua line that called the C function.
-- "Inclusive" time walks the whole stack and charges each distinct function on
-- it once; to keep the hook cheap the walk is done on every 8th sample only,
-- weighted by all the time accumulated since the previous walk. Only
-- Search.go is profiled (FEN parsing and clear_hash between positions are not).
--
-- A clean (hook-free) run is done first so that the reported nodes and nps are
-- not distorted by the profiler; the profiled run repeats the same searches
-- (the node counts must match, which also proves the search is deterministic).

local script = (arg and arg[0]) or "tools/profile.lua"
local here = script:match("^(.*[/\\])tools[/\\][^/\\]*$") or "./"

local opt = { root = here, depth = 8, interval = 1000, top = 30, lines = 40, set = "all", noprof = false }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--noprof" then opt.noprof = true
    elseif a:sub(1, 2) == "--" and arg[i + 1] then
      local k = a:sub(3)
      local v = arg[i + 1]
      if opt[k] == nil then io.stderr:write("unknown option " .. a .. "\n"); os.exit(2) end
      opt[k] = tonumber(v) or v
      i = i + 1
    else
      io.stderr:write("unknown option " .. a .. "\n"); os.exit(2)
    end
    i = i + 1
  end
end
if opt.root:sub(-1) ~= "/" then opt.root = opt.root .. "/" end
package.path = opt.root .. "src/?.lua;" .. opt.root .. "?.lua;" .. package.path

local FEN = require("board.fen")
local Search = require("search.search")
local Move = require("core.move")

-- 20 fixed positions: 12 middlegames (opening-ish to complex), 8 endgames.
local MID = {
  "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
  "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
  "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
  "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
  "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
  "r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w KQ - 0 8",
  "2r2rk1/1bqnbppp/p2ppn2/1p6/3NP3/1BN1BP2/PPPQ2PP/2KR3R w - - 0 12",
  "r1bqkb1r/pppp1ppp/2n2n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 4 4",
  "rnbqk2r/ppp1bppp/4pn2/3p4/2PP4/2N2N2/PP2PPPP/R1BQKB1R w KQkq - 4 5",
  "r2q1rk1/pp1nbppp/2p1pn2/3p1b2/2PP4/1PN1PN2/PB3PPP/R2QKB1R w KQ - 1 9",
  "r1b2rk1/2q1bppp/p2ppn2/1p6/3NP3/1BN1B3/PPP1QPPP/R4RK1 w - - 0 12",
  "3r1rk1/pp3ppp/2n1b3/2qp4/8/2PB1N2/P1Q2PPP/R4RK1 b - - 3 17",
}
local ENDS = {
  "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
  "8/5pk1/6p1/7p/5P1P/6P1/5K2/8 w - - 0 40",
  "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1",
  "8/8/4k3/3p4/3P4/4K3/8/8 w - - 0 1",
  "8/pp3k2/2p1rp2/8/2P5/1P3K2/P4P2/4R3 w - - 0 30",
  "8/8/1p2k1p1/p1p1p2p/P1P1P2P/1P2K1P1/8/8 w - - 0 40",
  "4r1k1/5ppp/8/3R4/8/6P1/5PKP/8 w - - 0 35",
  "8/5k2/3b4/8/3B4/2P5/1P3K2/8 w - - 0 45",
}
local POS = {}
if opt.set ~= "end" then for _, f in ipairs(MID) do POS[#POS + 1] = { f, "mid" } end end
if opt.set ~= "mid" then for _, f in ipairs(ENDS) do POS[#POS + 1] = { f, "end" } end end

local clock = os.clock

local hook_on, hook_off = function() end, function() end

local function run_all(verbose)
  local res, total_n, total_t = {}, 0, 0
  local by = { mid = { 0, 0 }, ["end"] = { 0, 0 } }
  for i, e in ipairs(POS) do
    local p = FEN.parse(e[1])
    Search.clear_hash()
    local t = clock()
    hook_on()                       -- only the search itself is profiled
    local r = Search.go(p, { depth = opt.depth })
    hook_off()
    local dt = clock() - t
    res[i] = r.nodes
    total_n, total_t = total_n + r.nodes, total_t + dt
    by[e[2]][1] = by[e[2]][1] + r.nodes
    by[e[2]][2] = by[e[2]][2] + dt
    if verbose then
      print(string.format("%2d. %-3s %-6s nodes %9d  %6.2fs  %7.0f nps", i, e[2], Move.to_uci(r.best),
        r.nodes, dt, dt > 0 and r.nodes / dt or 0))
    end
  end
  return res, total_n, total_t, by
end

print(string.format("Fig profile: root=%s depth=%d positions=%d (%s)", opt.root, opt.depth, #POS, _VERSION))
print(string.rep("-", 72))
collectgarbage("collect")
local clean_nodes, cn, ct, by = run_all(true)
print(string.rep("-", 72))
print(string.format("clean run: %d nodes in %.2fs = %.0f nps", cn, ct, cn / ct))
for _, k in ipairs({ "mid", "end" }) do
  if by[k][2] > 0 then
    print(string.format("  %-3s positions: %d nodes, %.2fs, %.0f nps", k, by[k][1], by[k][2], by[k][1] / by[k][2]))
  end
end
if opt.noprof then return end

-- profiled run --------------------------------------------------------------
local getinfo = debug.getinfo
local self_fn, self_line, incl_fn, fname = {}, {}, {}, {}
local samples, last = 0, clock()
local seen, nseen = {}, 0
local incl_acc = 0
local function hook()
  local now = clock()
  local w = now - last
  local info = getinfo(2, "Sln")
  if info then
    samples = samples + 1
    local fkey = info.short_src .. ":" .. info.linedefined
    if not fname[fkey] and info.name then fname[fkey] = info.name end
    self_fn[fkey] = (self_fn[fkey] or 0) + w
    local lkey = info.short_src .. ":" .. info.currentline
    self_line[lkey] = (self_line[lkey] or 0) + w
    -- inclusive: every distinct function on the stack, once (every 8th sample)
    incl_acc = incl_acc + w
    nseen = 0
    local level = 2
    if samples & 7 ~= 0 then level = 1e9 end
    while level < 1e9 do
      local fi = getinfo(level, "Sn")
      if not fi then break end
      if fi.what ~= "C" then
        local k = fi.short_src .. ":" .. fi.linedefined
        if not fname[k] and fi.name then fname[k] = fi.name end
        local dup = false
        for j = 1, nseen do if seen[j] == k then dup = true; break end end
        if not dup then
          nseen = nseen + 1; seen[nseen] = k
          incl_fn[k] = (incl_fn[k] or 0) + incl_acc
        end
      end
      level = level + 1
    end
    if level < 1e9 then incl_acc = 0 end
  end
  last = clock()        -- exclude the hook's own cost from the next weight
end

hook_on = function() last = clock(); debug.sethook(hook, "", opt.interval) end
hook_off = function() debug.sethook() end
collectgarbage("collect")
local prof_nodes, _, pt = run_all(false)

for i = 1, #POS do
  if prof_nodes[i] ~= clean_nodes[i] then
    print(string.format("WARNING: position %d node count differs under the hook (%d vs %d)", i,
      prof_nodes[i], clean_nodes[i]))
  end
end

local function sorted(tbl)
  local arr, tot = {}, 0
  for k, v in pairs(tbl) do arr[#arr + 1] = { k, v }; tot = tot + v end
  table.sort(arr, function(a, b) return a[2] > b[2] end)
  return arr, tot
end

local _, measured = sorted(self_fn)
print(string.format("profiled run: %.2fs CPU in Search.go, %d samples, %.2fs attributed (rest = hook overhead)",
  pt, samples, measured))

local function short(k) return (k:gsub("^.-src/", ""):gsub("^%.%.%.", "")) end

local function print_fn_table(title, tbl)
  local arr = sorted(tbl)
  print(string.rep("-", 72))
  print(title)
  print(string.format("  %6s  %-28s %s", "time%", "function", "defined at"))
  for i = 1, math.min(opt.top, #arr) do
    local k, v = arr[i][1], arr[i][2]
    print(string.format("  %5.1f%%  %-28s %s", v / measured * 100, fname[k] or "?", short(k)))
  end
end

print_fn_table("SELF time by function", self_fn)
print_fn_table("INCLUSIVE time by function", incl_fn)

local larr = sorted(self_line)
print(string.rep("-", 72))
print("SELF time by source line")
local src_cache = {}
local function line_text(k)
  local file, ln = k:match("^(.*):(%d+)$")
  if not file then return "" end
  if src_cache[file] == nil then
    local path = file:gsub("^%.%.%.", "")
    local f = io.open(path, "r") or io.open(opt.root .. path, "r")
    local lines = false
    if f then
      lines = {}
      for l in f:lines() do lines[#lines + 1] = l end
      f:close()
    end
    src_cache[file] = lines
  end
  local lines = src_cache[file]
  if not lines then return "" end
  return ((lines[tonumber(ln)] or ""):gsub("^%s+", ""):sub(1, 60))
end
for i = 1, math.min(opt.lines, #larr) do
  local k, v = larr[i][1], larr[i][2]
  print(string.format("  %5.1f%%  %-26s %s", v / measured * 100, short(k), line_text(k)))
end
