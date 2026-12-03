--- Tests for the C search core (src/native/fig_core.c) and its loader.

local H = require("tests.helpers")
local C = require("core.constants")
local FEN = require("board.fen")
local Position = require("board.position")
local Movegen = require("movegen.movegen")
local Native = require("search.native")
local Search = require("search.search")

-- The bench positions (benchmarks/bench.lua) and the node count of a depth-5
-- search of each. This is the search-behaviour signature: a pure speed change
-- must keep it; an intentional behaviour change updates it here and records
-- the new value (and the match result that justified it) in docs/DEVLOG.md.
-- Values for v1.2 (Lua) and the C port, which reproduces them exactly.
local SIGNATURE = {
  { "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", 1059 },
  { "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", 7686 },
  { "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 2000 },
  { "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", 3793 },
  { "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", 1300 },
  { "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10", 5889 },
  { "r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w KQ - 0 8", 2177 },
  { "2r2rk1/1bqnbppp/p2ppn2/1p6/3NP3/1BN1BP2/PPPQ2PP/2KR3R w - - 0 12", 4436 },
  { "8/5pk1/6p1/7p/5P1P/6P1/5K2/8 w - - 0 40", 585 },
  { "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1", 53 },
}

local PERFT = {
  { C.STARTPOS_FEN, 5, 4865609 },
  { "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", 4, 4085603 },
  { "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 5, 674624 },
  { "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", 4, 422333 },
  { "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", 4, 2103487 },
  { "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10", 4, 3894594 },
}

return function(T)
  T.test("native: bench node signature (depth 5) is unchanged", function()
    local total = 0
    for _, s in ipairs(SIGNATURE) do
      Search.clear_hash()
      local r = Search.go(H.pos(s[1]), { depth = 5 })
      T.eq(r.nodes, s[2], "node count changed for " .. s[1])
      total = total + r.nodes
    end
    T.eq(total, 28978)
  end)

  T.test("native: perft of the six standard positions", function()
    local core = Native.get()
    for _, p in ipairs(PERFT) do
      T.eq(core.perft(H.pos(p[1]), p[2]), p[3], "perft " .. p[2] .. " of " .. p[1])
    end
  end)

  T.test("native: legal moves match the Lua move generator (random games)", function()
    local core = Native.get()
    local seed = 4242
    local function rnd(n) seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 16) % n + 1 end
    local list = {}
    local games = T.options.quick and 10 or 40
    for _ = 1, games do
      local pos = H.pos(C.STARTPOS_FEN)
      for _ = 1, 120 do
        local n = Movegen.generate_legal(pos, list)
        local cm = core.legal_moves(pos)
        T.eq(#cm, n, "move count in " .. FEN.generate(pos))
        for i = 1, n do T.eq(cm[i], list[i], "move order in " .. FEN.generate(pos)) end
        if n == 0 then break end
        Position.make(pos, list[rnd(n)])
      end
    end
  end)

  T.test("native: search leaves the Lua position untouched", function()
    local pos = H.pos("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
    Position.make(pos, require("utilities.notation").parse_uci(pos, "e2a6"))
    local snap = H.snapshot(pos)
    Search.go(pos, { depth = 4 })
    T.eq(H.diff(pos, snap), nil)
  end)

  T.test("native: repetitions in the game history are seen by the search", function()
    -- White is a queen down. After Nf3 Kg8 Ng1 Kh8 the start position is back;
    -- now Nf3 repeats a position from the game history, which the search must
    -- score as a draw. Without the history the same position is lost.
    local Notation = require("utilities.notation")
    local fen = "7k/8/8/8/3q4/8/8/6NK w - - 0 1"
    local fresh = H.pos(fen)
    Search.clear_hash()
    local lost = Search.go(fresh, { depth = 4 })
    T.ok(lost.score < -500, "expected a lost score, got " .. lost.score)

    local pos = H.pos(fen)
    for _, u in ipairs({ "g1f3", "h8g8", "f3g1", "g8h8" }) do
      T.ok(Position.make(pos, Notation.parse_uci(pos, u)))
    end
    Search.clear_hash()
    local r = Search.go(pos, { depth = 4 })
    T.eq(r.score, 0, "repetition not scored as a draw")
    T.eq(require("core.move").to_uci(r.best), "g1f3")
  end)

  T.test("native: parallel search (Threads) finds legal moves and leaves Threads 1 exact", function()
    local pos = H.pos("r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10")
    local legal, list = {}, {}
    for i = 1, Movegen.generate_legal(pos, list) do legal[list[i]] = true end
    T.eq(Native.set_threads(2) >= 1, true, "set_threads returns the value in effect")
    for _ = 1, 3 do
      Search.clear_hash()
      local r = Search.go(pos, { depth = 9 })
      T.ok(legal[r.best], "best move is legal with two threads")
      T.ok(r.depth >= 9 and r.nodes > 0, "depth and node count reported")
      for _, m in ipairs(r.pv) do T.ok(m ~= 0, "PV has no null moves") end
    end
    -- a node-limited search stays on one thread, so it is deterministic
    Search.clear_hash()
    local a = Search.go(pos, { nodes = 20000 })
    Search.clear_hash()
    local b = Search.go(pos, { nodes = 20000 })
    T.eq(a.nodes, b.nodes, "node-limited searches are repeatable with Threads 2")
    T.eq(a.best, b.best)
    Native.set_threads(1)
    Search.clear_hash()
    local r1 = Search.go(pos, { depth = 5 })
    T.eq(r1.nodes, 5889, "Threads 1 reproduces the signature again")
  end)

  T.test("native: alpha-beta counters are reported and consistent", function()
    local core = Native.get()
    Search.clear_hash()
    local r = Search.go(H.pos(C.STARTPOS_FEN), { depth = 8 })
    local st = core.stats()
    T.eq(st.nodes, r.nodes)
    T.ok(st.inner > 0 and st.qnodes > 0 and st.inner + st.qnodes <= st.nodes, "node split")
    T.ok(st.fail_high_first <= st.fail_high and st.fail_high <= st.inner, "cutoff counts")
    T.ok(st.fail_high_index_sum >= st.fail_high, "cutoff move index is at least 1")
  end)

  T.test("native: two instances loaded from the same file are independent", function()
    local path = Native.build()
    local open = assert(package.loadlib(path, "luaopen_fig_core"))
    local a, b = open(), open()
    a.init(Native.params()); b.init(Native.params())
    a.set_hash(1); b.set_hash(4)
    T.ok(a.tt_size() ~= b.tt_size(), "instances share the hash table")
    T.eq(a.tt_size(), a.slots_for_mb(1))
    T.eq(b.tt_size(), b.slots_for_mb(4))
  end)

  T.test("native: the build is cached until the C source changes", function()
    local p1 = Native.build()
    local f = assert(io.open(p1, "rb")); f:close()
    local t0 = os.clock()
    local p2 = Native.build()
    T.eq(p1, p2)
    T.ok(os.clock() - t0 < 0.5, "a cached build should not recompile")
  end)
end
