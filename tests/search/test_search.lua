local H = require("tests.helpers")
local C = require("core.constants")
local Move = require("core.move")
local FEN = require("board.fen")
local Position = require("board.position")
local Notation = require("utilities.notation")
local Search = require("search.search")
local Timeman = require("search.timeman")

local function go(fen, limits, clear)
  if clear ~= false then Search.clear_hash() end
  local pos = H.pos(fen)
  local snap = H.snapshot(pos)
  local r = Search.go(pos, limits)
  return r, pos, snap
end

local function uci(r) return r.best and Move.to_uci(r.best) or "none" end

return function(T)
  T.test("mate in 1 (back rank)", function()
    local r = go("6k1/5ppp/8/8/8/8/8/R3K3 w - - 0 1", { depth = 4 })
    T.eq(uci(r), "a1a8")
    T.eq(Search.score_text(r.score), "mate 1")
  end)

  T.test("mate in 1 (scholar's mate)", function()
    local r = go("r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 4 4", { depth = 4 })
    T.eq(uci(r), "h5f7")
    T.eq(Search.score_text(r.score), "mate 1")
  end)

  T.test("mate in 2 (rook ladder)", function()
    local r = go("7k/8/8/8/8/8/R7/1R2K3 w - - 0 1", { depth = 6 })
    T.eq(Search.score_text(r.score), "mate 2")
    -- playing the PV must actually checkmate
    local pos = H.pos("7k/8/8/8/8/8/R7/1R2K3 w - - 0 1")
    T.ok(#r.pv >= 3, "PV too short")
    for _, m in ipairs(r.pv) do T.ok(Position.make(pos, m), "illegal PV move") end
    T.eq(pos:in_check(), true)
    T.eq(require("movegen.movegen").has_legal_move(pos), false)
  end)

  T.test("mate score survives table reuse (mate distance stored correctly)", function()
    local fen = "7k/8/8/8/8/8/R7/1R2K3 w - - 0 1"
    local a = go(fen, { depth = 6 })
    local b = go(fen, { depth = 6 }, false)       -- reuse the filled TT
    T.eq(Search.score_text(a.score), "mate 2")
    T.eq(Search.score_text(b.score), "mate 2")
  end)

  T.test("captures a hanging queen", function()
    local r = go("4k3/8/8/3q4/8/8/8/3RK3 w - - 0 1", { depth = 4 })
    T.eq(uci(r), "d1d5")
    T.ok(r.score > 300, "score " .. r.score)
  end)

  T.test("sees a knight fork", function()
    -- Nc7+ forks king e8 and rook a8 (wins the rook; the a2 pawn keeps it from being a dead draw)
    local r = go("r3k3/8/8/3N4/8/8/P7/4K3 w - - 0 1", { depth = 5 })
    T.eq(uci(r), "d5c7")
    T.ok(r.score > 300, "score " .. r.score)
  end)

  T.test("avoids a back-rank mate in 1", function()
    local fen = "6k1/5ppp/8/8/8/8/8/R3K3 b - - 0 1"
    local r = go(fen, { depth = 4 })
    local pos = H.pos(fen)
    Position.make(pos, r.best)
    local reply = Search.go(pos, { depth = 2 })
    T.ok(reply.score < 30000 - 256, "engine allowed mate: " .. uci(r))
  end)

  T.test("does not stalemate when it can mate", function()
    local r = go("7k/8/6K1/8/8/8/8/5Q2 w - - 0 1", { depth = 4 })
    T.neq(uci(r), "f1f7", "played the stalemating move")
    T.eq(Search.score_text(r.score), "mate 1")
  end)

  T.test("fifty-move rule: everything is a draw at halfmove clock 100", function()
    local r = go("4k3/8/8/8/8/8/8/4KQ2 w - - 99 100", { depth = 3 })
    T.eq(r.score, 0)
  end)

  T.test("returns no move when checkmated or stalemated", function()
    T.eq(go("R6k/6pp/8/8/8/8/8/K7 b - - 0 1", { depth = 3 }).best, nil)
    T.eq(go("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1", { depth = 3 }).best, nil)
  end)

  T.test("search restores the position exactly", function()
    for _, f in ipairs({
      C.STARTPOS_FEN,
      "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
      "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
    }) do
      local r, pos, snap = go(f, { depth = 4 })
      T.eq(H.diff(pos, snap), nil, f)
      T.eq(H.check_consistent(pos), nil, f)
      T.ok(r.best)
    end
  end)

  T.test("PV is a legal move sequence and starts with the best move", function()
    local fens = {
      C.STARTPOS_FEN,
      "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
      "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
    }
    for _, f in ipairs(fens) do
      local r = go(f, { depth = 5 })
      T.eq(r.pv[1], r.best)
      local pos = H.pos(f)
      for i, m in ipairs(r.pv) do
        local ok = false
        for _, l in ipairs(Notation.legal_moves(pos)) do if l == m then ok = true end end
        T.ok(ok, "PV move " .. i .. " (" .. Move.to_uci(m) .. ") illegal in " .. f)
        Position.make(pos, m)
      end
    end
  end)

  T.test("deterministic: same position and depth give the same result", function()
    local f = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"
    local a = go(f, { depth = 5 })
    local b = go(f, { depth = 5 })
    T.eq(a.best, b.best); T.eq(a.score, b.score); T.eq(a.nodes, b.nodes)
  end)

  T.test("node limit stops the search", function()
    local r = go(C.STARTPOS_FEN, { nodes = 3000 })
    T.ok(r.best)
    T.ok(r.nodes < 3000 + 4096, "searched " .. r.nodes)
  end)

  T.test("movetime limit is respected", function()
    local t0 = os.clock()
    local r = go("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
      { movetime = 300 })
    local dt = (os.clock() - t0) * 1000
    T.ok(r.best)
    T.ok(dt < 300 + 150, string.format("took %.0f ms", dt))
    T.ok(r.depth >= 1)
  end)

  T.test("depth 1 always completes even with a tiny time budget", function()
    local r = go(C.STARTPOS_FEN, { movetime = 1 })
    T.ok(r.best)
    T.ok(r.depth >= 1)
  end)

  T.test("info callback receives well-formed lines", function()
    local lines = {}
    local pos = H.pos(C.STARTPOS_FEN)
    Search.clear_hash()
    Search.go(pos, { depth = 3 }, { info = function(l) lines[#lines + 1] = l end })
    T.eq(#lines, 3)
    T.ok(lines[3]:match("^info depth 3 score cp %-?%d+ nodes %d+ nps %d+ time %d+ hashfull %d+ pv %S+"), lines[3])
  end)

  T.test("search never returns an illegal best move (many positions)", function()
    local seed = 31337
    local function rnd(n) seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 16) % n + 1 end
    local list = {}
    local pos = H.pos(C.STARTPOS_FEN)
    for _ = 1, T.options.quick and 8 or 25 do
      local legal = Notation.legal_moves(pos)
      if #legal == 0 then break end
      local r = Search.go(pos, { depth = 3 })
      local ok = false
      for _, m in ipairs(legal) do if m == r.best then ok = true end end
      T.ok(ok, "illegal best move in " .. FEN.generate(pos))
      -- play a random move to wander through the opening / middlegame
      Position.make(pos, legal[rnd(#legal)])
    end
  end)

  T.test("self-play: the engine plays legal moves until the game ends or 60 plies", function()
    local Rules = require("board.rules")
    Search.clear_hash()
    local pos = H.pos(C.STARTPOS_FEN)
    local plies = 0
    local limit = T.options.quick and 30 or 60
    while plies < limit do
      local s = Rules.status(pos, true)
      if s.over then break end
      local r = Search.go(pos, { depth = 3 })
      T.ok(r.best, "no move in " .. FEN.generate(pos))
      local legal = false
      for _, m in ipairs(Notation.legal_moves(pos)) do if m == r.best then legal = true end end
      T.ok(legal, "illegal move " .. Move.to_uci(r.best) .. " in " .. FEN.generate(pos))
      T.ok(Position.make(pos, r.best))
      T.eq(H.check_consistent(pos), nil)
      plies = plies + 1
    end
    T.ok(plies >= 20 or Rules.status(pos, true).over)
  end)

  T.test("timeman: movetime", function()
    local s, h = Timeman.allocate({ movetime = 1000 }, 0, 30)
    T.eq(s, 970); T.eq(h, 970)
    s, h = Timeman.allocate({ movetime = 10 }, 0, 30)
    T.eq(s, 1); T.eq(h, 1)
  end)

  T.test("timeman: sudden death and increments", function()
    local s, h = Timeman.allocate({ wtime = 60000, btime = 30000 }, 0, 30)
    T.ok(s >= 1900 and s <= 2100, "soft " .. s)       -- ~60000/30
    T.ok(h >= s and h < 60000)
    local s2 = Timeman.allocate({ wtime = 60000, btime = 30000 }, 1, 30)
    T.ok(s2 < s, "black has less time")
    local s3 = Timeman.allocate({ wtime = 60000, winc = 2000 }, 0, 30)
    T.ok(s3 > s, "increment adds time")
    local s4 = Timeman.allocate({ wtime = 60000, movestogo = 2 }, 0, 30)
    T.ok(s4 > s * 5, "few moves to go gives more time per move")
  end)

  T.test("timeman: low clock never plans past what is left", function()
    local s, h = Timeman.allocate({ wtime = 50, btime = 50 }, 0, 30)
    T.ok(s >= 1 and h >= s and h <= 50)
    s, h = Timeman.allocate({ wtime = 10, btime = 10 }, 0, 30)
    T.ok(s >= 1 and h >= 1)
  end)

  T.test("timeman: unbounded searches have no limits", function()
    local s, h = Timeman.allocate({ infinite = true }, 0, 30)
    T.eq(s, nil); T.eq(h, nil)
    s, h = Timeman.allocate({ depth = 8 }, 0, 30)
    T.eq(s, nil); T.eq(h, nil)
  end)
end
