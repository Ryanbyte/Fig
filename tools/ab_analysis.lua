--- Alpha-beta analysis: how many nodes does the search need, and how far is
-- it from the theoretical alpha-beta minimum?
--
--   lua5.4 tools/ab_analysis.lua [--depth 12] [--set mid|end|all] [--root DIR]
--
-- For each depth 1..D every position is searched from scratch (empty hash)
-- and the node counts and alpha-beta counters of the C core (core.stats())
-- are summed over the set. With b = the average number of moves generated at
-- an interior node, the table compares the search with:
--
--   minimax          b^d leaves: every move searched to full depth
--   minimal tree     b^ceil(d/2) + b^floor(d/2) - 1 leaves (Knuth & Moore
--                    1975): the fewest leaves plain alpha-beta can visit, with
--                    perfect move ordering and no other pruning
--
-- The engine's counts include quiescence nodes and extensions, but it also
-- prunes far below the minimal tree (null move, late-move reductions and
-- pruning, futility, transposition-table cutoffs), which is why it can come
-- in under the "minimal" alpha-beta tree. Columns:
--
--   nodes      all nodes (main search + quiescence)
--   main       interior nodes of the main search (moves generated)
--   EBF        effective branching factor, nodes(d) / nodes(d-1)
--   FH1        share of beta cutoffs produced by the first move searched
--              (move-ordering quality; ~90% and above is good)
--   cut@       average position of the cutting move (1 = first)
--   b          average moves generated per interior node

local script = (arg and arg[0]) or "tools/ab_analysis.lua"
local here = script:match("^(.*[/\\])tools[/\\][^/\\]*$") or "./"
local opt = { depth = 12, set = "mid", root = here }
do
  local i = 1
  while i <= #arg do
    local a, v = arg[i], arg[i + 1]
    if a == "--depth" then opt.depth = tonumber(v)
    elseif a == "--set" then opt.set = v
    elseif a == "--root" then opt.root = v
    else io.stderr:write("unknown option " .. a .. "\n"); os.exit(2) end
    i = i + 2
  end
end
if opt.root:sub(-1) ~= "/" then opt.root = opt.root .. "/" end
package.path = opt.root .. "src/?.lua;" .. opt.root .. "?.lua;" .. package.path

local FEN = require("board.fen")
local Search = require("search.search")
local Native = require("search.native")

-- the 20 positions of tools/profile.lua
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
local set = {}
if opt.set ~= "end" then for _, f in ipairs(MID) do set[#set + 1] = f end end
if opt.set ~= "mid" then for _, f in ipairs(ENDS) do set[#set + 1] = f end end

local core = Native.get()
local function fmt(x)
  if x >= 1e12 then return string.format("%.1e", x) end
  if x >= 1e9 then return string.format("%.1fG", x / 1e9) end
  if x >= 1e6 then return string.format("%.1fM", x / 1e6) end
  if x >= 1e4 then return string.format("%.0fk", x / 1e3) end
  return string.format("%.0f", x)
end

print(string.format("alpha-beta analysis: %d positions (%s), each searched from scratch per depth", #set, opt.set))
print(string.format("%3s %9s %9s %6s %6s %5s %5s %10s %10s %8s", "d", "nodes", "main", "EBF", "FH1",
  "cut@", "b", "minimax", "minimal", "vs min"))
local prev
local totals = {}
for d = 1, opt.depth do
  local s = { nodes = 0, qnodes = 0, inner = 0, generated = 0, fail_high = 0, fail_high_first = 0,
              fail_high_index_sum = 0, tt_cut = 0, null_cut = 0, rfp_cut = 0, lmp_skip = 0, researches = 0 }
  local t0 = os.clock()
  for _, fen in ipairs(set) do
    Search.clear_hash()
    Search.go(FEN.parse(fen), { depth = d })
    local st = core.stats()
    for k in pairs(s) do s[k] = s[k] + (st[k] or 0) end
  end
  local secs = os.clock() - t0
  local n = #set
  local b = s.inner > 0 and s.generated / s.inner or 0
  local minimax = b ^ d
  local minimal = b ^ math.ceil(d / 2) + b ^ math.floor(d / 2) - 1
  local per = s.nodes / n
  print(string.format("%3d %9s %9s %6s %5.1f%% %5.2f %5.1f %10s %10s %7sx", d, fmt(per), fmt(s.inner / n),
    prev and string.format("%.2f", s.nodes / prev) or "-",
    s.fail_high > 0 and 100 * s.fail_high_first / s.fail_high or 0,
    s.fail_high > 0 and s.fail_high_index_sum / s.fail_high or 0, b, fmt(minimax), fmt(minimal), per / minimal < 0.01 and string.format("%.0e", per / minimal) or string.format("%.2f", per / minimal)))
  prev = s.nodes
  totals = s
  totals.secs = secs
end
local s = totals
print(string.format("\nat depth %d (per position): %s nodes, %s in quiescence (%.0f%%), %.2fs total",
  opt.depth, fmt(s.nodes / #set), fmt(s.qnodes / #set), 100 * s.qnodes / math.max(1, s.nodes), s.secs))
print(string.format("cutoffs before moves are searched: TT %s, null move %s, reverse futility %s; late-move skips %s; re-searches %s",
  fmt(s.tt_cut / #set), fmt(s.null_cut / #set), fmt(s.rfp_cut / #set), fmt(s.lmp_skip / #set), fmt(s.researches / #set)))
