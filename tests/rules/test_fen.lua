local H = require("tests.helpers")
local FEN = require("board.fen")
local C = require("core.constants")

local ROUND_TRIP = {
  C.STARTPOS_FEN,
  "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
  "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
  "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
  "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
  "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
  "rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq e6 0 2",
  "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1",
  "4k3/8/8/8/8/8/8/4K3 w - - 37 80",
}

local BAD = {
  [""] = "empty string",
  ["8/8/8/8/8/8/8 w - - 0 1"] = "7 ranks",
  ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBN w KQkq - 0 1"] = "short rank",
  ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR x KQkq - 0 1"] = "bad side",
  ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkqZ - 0 1"] = "bad castling char",
  ["4k3/8/8/8/8/8/8/8 w - - 0 1"] = "no white king",
  ["4k3/8/8/8/8/8/8/3KK3 w - - 0 1"] = "two white kings",
  ["P3k3/8/8/8/8/8/8/4K3 w - - 0 1"] = "pawn on 8th rank",
  ["4k3/8/8/8/8/8/4q3/4K3 b - - 0 1"] = "side not to move in check",
  ["rnbqkbnr/pppppppp/9/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"] = "digit 9",
  ["rnbqkbnr/pppppppp/44/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"] = "adjacent digits",
  ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq e9 0 1"] = "bad ep square",
  ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - -1 1"] = "negative halfmove",
  ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 0"] = "fullmove 0",
  ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1 extra"] = "7 fields",
  ["rnbqkbnr/ppppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"] = "rank too long",
}

return function(T)
  T.test("round trip of valid FENs", function()
    for _, f in ipairs(ROUND_TRIP) do
      local p, w = FEN.parse(f)
      T.ok(p, "parse failed: " .. f .. " " .. tostring(w))
      T.eq(FEN.generate(p), f)
      T.eq(#w, 0, "unexpected warnings for " .. f)
    end
  end)

  T.test("hash after parse equals from-scratch hash", function()
    for _, f in ipairs(ROUND_TRIP) do
      T.eq(H.check_consistent(H.pos(f)), nil, f)
    end
  end)

  T.test("rejects malformed FENs", function()
    for f, why in pairs(BAD) do
      local p = FEN.parse(f)
      T.eq(p, nil, "accepted FEN that should fail (" .. why .. "): " .. f)
    end
  end)

  T.test("validate() wraps parse()", function()
    T.ok(FEN.validate(C.STARTPOS_FEN))
    local ok, err = FEN.validate("garbage")
    T.eq(ok, false)
    T.ok(err)
  end)

  T.test("four-field FEN defaults clocks", function()
    local p = H.pos("8/8/8/8/8/8/k7/4K3 w - -")
    T.eq(p.half, 0)
    T.eq(p.full, 1)
  end)

  T.test("impossible castling rights are normalised", function()
    local p, w = FEN.parse("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBN1 w KQkq - 0 1")
    T.eq(FEN.generate(p), "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBN1 w Qkq - 0 1")
    T.eq(#w, 1)
    p = FEN.parse("4k3/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
    T.eq(FEN.generate(p), "4k3/8/8/8/8/8/8/R3K2R w KQ - 0 1")
    p = FEN.parse("r3k2r/8/8/8/8/8/8/4K3 b KQkq - 0 1")
    T.eq(FEN.generate(p), "r3k2r/8/8/8/8/8/8/4K3 b kq - 0 1")
    -- king off its home square drops both rights
    p = FEN.parse("4k3/8/8/8/8/8/8/R2K3R w KQ - 0 1")
    T.eq(FEN.generate(p), "4k3/8/8/8/8/8/8/R2K3R w - - 0 1")
  end)

  T.test("impossible en passant squares are removed", function()
    local p, w = FEN.parse("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq e6 0 1")
    T.eq(p.ep, 0)
    T.eq(#w, 1)
    -- wrong rank for the side to move
    p = FEN.parse("rnbqkbnr/pppp1ppp/8/4p3/8/8/PPPPPPPP/RNBQKBNR b KQkq e6 0 1")
    T.eq(p.ep, 0)
    -- valid one is kept
    p = FEN.parse("rnbqkbnr/pppp1ppp/8/4p3/8/8/PPPPPPPP/RNBQKBNR w KQkq e6 0 2")
    T.eq(p.ep, C.NAME_TO_SQ["e6"])
  end)

  T.test("whitespace around FEN is tolerated", function()
    local p = FEN.parse("  " .. C.STARTPOS_FEN .. "\n")
    T.ok(p)
    T.eq(FEN.generate(p), C.STARTPOS_FEN)
  end)

  T.test("clone is independent and equal", function()
    local p = H.pos(ROUND_TRIP[2])
    local q = p:clone()
    T.eq(H.diff(q, H.snapshot(p)), nil)
    q.board[C.NAME_TO_SQ["a1"]] = 0
    T.neq(q.board[C.NAME_TO_SQ["a1"]], p.board[C.NAME_TO_SQ["a1"]])
  end)

  T.test("mirror_fen helper is an involution", function()
    for _, f in ipairs(ROUND_TRIP) do
      T.eq(H.mirror_fen(H.mirror_fen(f)), f)
    end
  end)
end
