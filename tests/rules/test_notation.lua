local H = require("tests.helpers")
local C = require("core.constants")
local Move = require("core.move")
local Position = require("board.position")
local Movegen = require("movegen.movegen")
local Notation = require("utilities.notation")

local make = Position.make

local function san_of(fen, uci)
  local pos = H.pos(fen)
  local m = assert(Notation.parse_uci(pos, uci))
  return Notation.to_san(pos, m), pos
end

return function(T)
  T.test("SAN basics: pawn push, knight move, captures", function()
    T.eq(san_of(C.STARTPOS_FEN, "e2e4"), "e4")
    T.eq(san_of(C.STARTPOS_FEN, "g1f3"), "Nf3")
    T.eq(san_of("4k3/8/8/3p4/4P3/8/8/4K3 w - - 0 1", "e4d5"), "exd5")
    T.eq(san_of("4k3/8/8/8/8/8/8/R3K3 w - - 0 1", "a1a8"), "Ra8+")
  end)

  T.test("SAN castling", function()
    local f = "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1"
    T.eq(san_of(f, "e1g1"), "O-O")
    T.eq(san_of(f, "e1c1"), "O-O-O")
    -- castling that gives check: rook lands on f1 facing the king on f8
    T.eq(san_of("5k2/8/8/8/8/8/8/4K2R w K - 0 1", "e1g1"), "O-O+")
  end)

  T.test("SAN disambiguation by file, rank and both", function()
    T.eq(san_of("4k3/8/8/8/8/8/8/1N2KN2 w - - 0 1", "b1d2"), "Nbd2")
    T.eq(san_of("4k3/8/8/8/8/8/8/1N2KN2 w - - 0 1", "f1d2"), "Nfd2")
    T.eq(san_of("4k3/8/8/R7/8/8/8/R3K3 w - - 0 1", "a1a3"), "R1a3")
    T.eq(san_of("4k3/8/8/R7/8/8/8/R3K3 w - - 0 1", "a5a3"), "R5a3")
    local f = "4k3/8/8/8/8/Q7/8/Q1Q1K3 w - - 0 1"
    T.eq(san_of(f, "a1c3"), "Qa1c3")
    T.eq(san_of(f, "a3c3"), "Q3c3")
    T.eq(san_of(f, "c1c3"), "Qcc3")
  end)

  T.test("SAN check and mate suffixes", function()
    T.eq(san_of("4k3/8/8/8/8/8/8/4K2R w - - 0 1", "h1h8"), "Rh8+")
    T.eq(san_of("6k1/5ppp/8/8/8/8/8/R3K3 w - - 0 1", "a1a8"), "Ra8#")
  end)

  T.test("SAN promotion", function()
    local f = "8/P7/8/8/8/8/k6K/8 w - - 0 1"
    T.eq(san_of(f, "a7a8q"), "a8=Q+")
    T.eq(san_of(f, "a7a8n"), "a8=N")
    T.eq(san_of("1n5k/P7/8/8/8/8/8/K7 w - - 0 1", "a7b8q"), "axb8=Q+")
  end)

  T.test("parse_san accepts variants", function()
    local pos = H.pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
    local a = Notation.parse_san(pos, "O-O")
    local b = Notation.parse_san(pos, "0-0")
    local c = Notation.parse_san(pos, "O-O+")
    T.ok(a); T.eq(a, b); T.eq(a, c)
    T.eq(Move.to_uci(Notation.parse_san(pos, "O-O-O")), "e1c1")
    T.eq(Move.to_uci(Notation.parse_san(pos, "Rh8+")), "h1h8")
    T.eq(Move.to_uci(Notation.parse_san(pos, "Rxh8")), "h1h8")
  end)

  T.test("parse_san rejects bad or ambiguous input", function()
    local pos = H.pos("4k3/8/8/8/8/8/8/1N2KN2 w - - 0 1")
    local m, err = Notation.parse_san(pos, "Nd2")
    T.eq(m, nil); T.ok(err:find("ambiguous"))
    T.ok(Notation.parse_san(pos, "Nbd2"))
    T.eq(Notation.parse_san(pos, "Qd2"), nil)
    T.eq(Notation.parse_san(pos, "xyz"), nil)
    T.eq(Notation.parse_san(pos, "e5"), nil)
  end)

  T.test("parse_uci errors", function()
    local pos = H.pos(C.STARTPOS_FEN)
    T.ok(Notation.parse_uci(pos, "e2e4"))
    T.ok(Notation.parse_uci(pos, "E2E4"))
    T.eq(Notation.parse_uci(pos, "e2e5"), nil)
    T.eq(Notation.parse_uci(pos, "zz"), nil)
    T.eq(Notation.parse_uci(pos, ""), nil)
    T.eq(Notation.parse_uci(pos, nil), nil)
    local p2 = H.pos("8/P7/8/8/8/8/k6K/8 w - - 0 1")
    T.eq(Notation.parse_uci(p2, "a7a8"), nil)     -- promotion piece required
    T.ok(Notation.parse_uci(p2, "a7a8q"))
  end)

  T.test("SAN round trip for every legal move in many positions", function()
    local fens = {
      C.STARTPOS_FEN,
      "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
      "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
      "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
      "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
      "4k3/8/8/8/8/Q7/8/Q1Q1K3 w - - 0 1",
    }
    local seed = 99
    local function rnd(n) seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 16) % n + 1 end
    local tested = 0
    for _, f in ipairs(fens) do
      local pos = H.pos(f)
      for _ = 1, T.options.quick and 15 or 40 do
        local legal = Notation.legal_moves(pos)
        if #legal == 0 then break end
        for _, m in ipairs(legal) do
          local san = Notation.to_san(pos, m)
          local back, err = Notation.parse_san(pos, san)
          T.eq(back, m, "SAN '" .. san .. "' did not round-trip (" .. tostring(err) .. ")")
          tested = tested + 1
        end
        make(pos, legal[rnd(#legal)])
      end
    end
    T.ok(tested > 500)
  end)

  T.test("notation functions leave the position unchanged", function()
    local pos = H.pos("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
    local snap = H.snapshot(pos)
    for _, m in ipairs(Notation.legal_moves(pos)) do Notation.to_san(pos, m) end
    T.eq(H.diff(pos, snap), nil)
  end)
end
