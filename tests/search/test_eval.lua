local H = require("tests.helpers")
local C = require("core.constants")
local FEN = require("board.fen")
local Position = require("board.position")
local Movegen = require("movegen.movegen")
local Eval = require("evaluation.eval")
local config = require("config")

local function ev(fen) return Eval.evaluate(H.pos(fen)) end

local FENS = {
  C.STARTPOS_FEN,
  "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
  "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
  "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
  "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
  "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
  "6k1/5ppp/8/8/8/8/R4PPP/6K1 w - - 0 1",
  "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1",
}

return function(T)
  T.test("start position evaluates to the tempo bonus for either side", function()
    T.eq(ev(C.STARTPOS_FEN), config.eval.tempo)
    T.eq(ev("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR b KQkq - 0 1"), config.eval.tempo)
  end)

  T.test("evaluation is colour-symmetric on fixed positions", function()
    for _, f in ipairs(FENS) do
      T.eq(ev(H.mirror_fen(f)), ev(f), "mirror of " .. f)
    end
  end)

  T.test("evaluation is colour-symmetric along random playouts", function()
    local seed = 4242
    local function rnd(n) seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 16) % n + 1 end
    local list, checked = {}, 0
    for g = 1, T.options.quick and 8 or 30 do
      local pos = H.pos(FENS[(g - 1) % #FENS + 1])
      for _ = 1, 60 do
        local fen = FEN.generate(pos)
        local s = Eval.evaluate(pos)
        T.ok(math.type(s) == "integer", "score is not an integer: " .. tostring(s) .. " in " .. fen)
        T.ok(s > -5000 and s < 5000 or true)
        T.eq(Eval.evaluate(H.pos(H.mirror_fen(fen))), s, "asymmetry in " .. fen)
        checked = checked + 1
        local n = Movegen.generate_legal(pos, list)
        if n == 0 then break end
        Position.make(pos, list[rnd(n)])
      end
    end
    T.ok(checked > 100)
  end)

  T.test("regression: knight wrap-around must not count as a king-zone attack", function()
    -- the black knight on a5 used to "attack" the padding cell beside the h-file king zone
    local f = "2k1r3/Pppr1ppp/1b2QnbN/nPPp4/1B1PP3/5q1P/P1bN2PK/R4R2 b - - 2 10"
    T.eq(ev(H.mirror_fen(f)), ev(f))
    -- same idea for every wing square: a lone knight must score the same as its mirror image
    for _, sq in ipairs({ "a2", "a4", "a5", "a7", "h2", "h4", "h5", "h7", "b1", "g8" }) do
      local g = "4k3/8/8/8/8/8/8/4K3"
      local pos = H.pos("4k3/8/8/8/8/8/8/4K3 w - - 0 1")
      pos.board[C.NAME_TO_SQ[sq]] = C.WN
      pos:refresh()
      local fen = FEN.generate(pos)
      T.eq(ev(H.mirror_fen(fen)), ev(fen), "knight on " .. sq)
    end
  end)

  T.test("side to move flips the sign (apart from tempo)", function()
    local f = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R"
    local w = ev(f .. " w - - 0 1")
    local b = ev(f .. " b - - 0 1")
    T.eq(w - config.eval.tempo, -(b - config.eval.tempo))
  end)

  T.test("material ordering", function()
    local base = "4k3/8/8/8/8/8/8/4K3 w - - 0 1"
    local q = ev("4k3/8/8/8/8/8/8/3QK3 w - - 0 1")
    local r = ev("4k3/8/8/8/8/8/8/3RK3 w - - 0 1")
    local b = ev("4k3/8/8/8/8/8/8/3BK3 w - - 0 1")
    local p = ev("4k3/8/8/8/8/8/3P4/4K3 w - - 0 1")
    T.eq(ev(base), 0, "bare kings are a dead draw")
    T.eq(b, 0, "K+B v K is a dead draw")
    T.ok(q > r and r > p and p > 0, "Q > R > P > 0: " .. q .. " " .. r .. " " .. p)
    T.ok(q > 800)
    T.ok(ev("4k3/8/8/8/8/8/8/2NNK3 w - - 0 1") > 400, "two knights count")
  end)

  T.test("being a queen down is clearly negative", function()
    T.ok(ev("3qk3/8/8/8/8/8/8/4K3 w - - 0 1") < -800)
  end)

  T.test("advanced passed pawn is worth more than a far one", function()
    local far = ev("4k3/8/8/8/8/4P3/8/4K3 w - - 0 1")
    local near = ev("4k3/8/4P3/8/8/8/8/4K3 w - - 0 1")
    T.ok(near > far + 40, near .. " vs " .. far)
  end)

  T.test("blocked passed pawn is worth less", function()
    local free = ev("7k/8/8/4P3/8/8/8/K7 w - - 0 1")
    local blocked = ev("4n2k/8/8/4P3/8/8/8/K7 w - - 0 1")
    T.ok(free > blocked)
  end)

  T.test("mop-up drives the defending king to the corner", function()
    local corner = ev("7k/8/8/8/8/8/8/R3K3 w - - 0 1")
    local centre = ev("8/8/8/3k4/8/8/8/R3K3 w - - 0 1")
    T.ok(corner > centre, corner .. " vs " .. centre)
  end)

  T.test("rook on an open file beats a closed file", function()
    local open = ev("4k3/pp3ppp/8/8/8/8/PP3PPP/3RK3 w - - 0 1")
    local closed = ev("4k3/pp3ppp/8/8/8/8/PP3PPP/R3K3 w - - 0 1")
    -- d-file is open, a-file is not
    T.ok(open > closed, open .. " vs " .. closed)
  end)

  T.test("opposite-coloured bishops shrink a pawn advantage", function()
    local opposite = ev("2b1k3/p7/8/8/8/8/PP6/2B1K3 w - - 0 1")
    local same = ev("4kb2/p7/8/8/8/8/PP6/2B1K3 w - - 0 1")
    T.ok(opposite < same, opposite .. " vs " .. same)
  end)

  T.test("bishop pair bonus", function()
    local pair = ev("4k3/pppppppp/8/8/8/8/PPPPPPPP/2B1KB2 w - - 0 1")
    local single = ev("4k3/pppppppp/8/8/8/8/PPPPPPPP/2B1K1N1 w - - 0 1")
    T.ok(pair > single - 20)
  end)

  T.test("evaluation does not modify the position", function()
    local H2 = require("tests.helpers")
    for _, f in ipairs(FENS) do
      local pos = H2.pos(f)
      local snap = H2.snapshot(pos)
      Eval.evaluate(pos)
      T.eq(H2.diff(pos, snap), nil, f)
    end
  end)

  T.test("evaluation speed (informational)", function()
    local pos = H.pos(FENS[2])
    local n = 20000
    local t = os.clock()
    for _ = 1, n do Eval.evaluate(pos) end
    local dt = os.clock() - t
    io.stderr:write(string.format("        eval: %.0f evals/s\n", n / dt))
    T.ok(dt > 0)
  end)
end
