--- Benchmarks: perft speed, evaluation speed, fixed-depth search.
--
--   lua5.4 benchmarks/bench.lua [search_depth]      (default depth 5)
--   lua5.4 main.lua --bench [search_depth]
--
-- Everything printed is measured on the machine running it (os.clock, CPU
-- seconds). Search results are deterministic for a given depth (the table and
-- history are cleared before each position), so the node total is a stable
-- fingerprint of the search; the speeds are not.

local Bench = {}

local script = (arg and arg[0]) or "benchmarks/bench.lua"
if not package.loaded["core.constants"] then
  local root = script:match("^(.*[/\\])benchmarks[/\\][^/\\]*$") or "./"
  package.path = root .. "src/?.lua;" .. root .. "?.lua;" .. package.path
end

local FEN = require("board.fen")
local Perft = require("movegen.perft")
local Eval = require("evaluation.eval")
local Search = require("search.search")
local Move = require("core.move")

local POSITIONS = {
  "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
  "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
  "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
  "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
  "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
  "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
  "r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w KQ - 0 8",
  "2r2rk1/1bqnbppp/p2ppn2/1p6/3NP3/1BN1BP2/PPPQ2PP/2KR3R w - - 0 12",
  "8/5pk1/6p1/7p/5P1P/6P1/5K2/8 w - - 0 40",
  "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1",
}

function Bench.run(depth)
  depth = depth or 5
  print("Fig benchmark (CPU seconds measured with os.clock)")
  print(string.rep("-", 64))

  -- perft ----------------------------------------------------------------------
  local pos = FEN.parse(POSITIONS[1])
  local t = os.clock()
  local n = Perft.perft(pos, 4)
  local dt = os.clock() - t
  print(string.format("perft startpos depth 4: %d nodes in %.2fs = %.0f nps", n, dt, n / dt))
  pos = FEN.parse(POSITIONS[2])
  t = os.clock()
  n = Perft.perft(pos, 3)
  dt = os.clock() - t
  print(string.format("perft kiwipete depth 3: %d nodes in %.2fs = %.0f nps", n, dt, n / dt))

  -- evaluation -----------------------------------------------------------------
  pos = FEN.parse(POSITIONS[2])
  local reps = 20000
  t = os.clock()
  for _ = 1, reps do Eval.evaluate(pos) end
  dt = os.clock() - t
  print(string.format("evaluation (kiwipete): %d evals in %.2fs = %.0f evals/s", reps, dt, reps / dt))

  -- search ---------------------------------------------------------------------
  print(string.rep("-", 64))
  print(string.format("fixed-depth search, depth %d", depth))
  local total_nodes, total_time = 0, 0
  for i, fen in ipairs(POSITIONS) do
    local p = FEN.parse(fen)
    Search.clear_hash()
    local r = Search.go(p, { depth = depth })
    local secs = r.time_ms / 1000
    total_nodes = total_nodes + r.nodes
    total_time = total_time + secs
    print(string.format("%2d. %-9s %-7s nodes %8d  %6.2fs  %7.0f nps",
      i, Move.to_uci(r.best), Search.score_text(r.score), r.nodes, secs,
      secs > 0 and r.nodes / secs or 0))
  end
  print(string.rep("-", 64))
  print(string.format("total nodes %d, time %.2fs, %.0f nps", total_nodes, total_time,
    total_time > 0 and total_nodes / total_time or 0))
  return { nodes = total_nodes, seconds = total_time }
end

-- run directly: lua5.4 benchmarks/bench.lua [depth]
if script:match("bench%.lua$") and not package.loaded["protocol.uci"] and arg and arg[0] == script then
  Bench.run(tonumber(arg[1]))
end

return Bench
