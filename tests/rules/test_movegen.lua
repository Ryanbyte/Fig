local H = require("tests.helpers")
local C = require("core.constants")
local Move = require("core.move")
local FEN = require("board.fen")
local Position = require("board.position")
local Movegen = require("movegen.movegen")
local Notation = require("utilities.notation")

local make, unmake = Position.make, Position.unmake

local SQ = C.NAME_TO_SQ

local function legal_ucis(fen)
  local pos = H.pos(fen)
  local list = Notation.legal_moves(pos)
  return H.uci_list(list), pos
end

--- Play a sequence of UCI moves, asserting each is legal.
local function play(pos, moves)
  for _, u in ipairs(moves) do
    local m, err = Notation.parse_uci(pos, u)
    if not m then error("cannot play " .. u .. ": " .. tostring(err), 2) end
    if not make(pos, m) then error("make rejected " .. u, 2) end
  end
end

-- Deterministic pseudo-random generator so failures are reproducible.
local function lcg(seed)
  local s = seed
  return function(n)
    s = (s * 6364136223846793005 + 1442695040888963407)
    return ((s >> 33) % n) + 1
  end
end

local START_FENS = {
  C.STARTPOS_FEN,
  "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
  "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
  "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
  "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
}

return function(T)
  T.test("initial position has 20 legal moves", function()
    local u = legal_ucis(C.STARTPOS_FEN)
    T.eq(#u, 20)
  end)

  T.test("make/unmake restores state and hash stays consistent (random playouts)", function()
    local games = T.options.quick and 6 or 25
    local plies = T.options.quick and 50 or 90
    local rnd = lcg(12345)
    local list = {}
    local checked = 0
    for g = 1, games do
      local pos = H.pos(START_FENS[(g - 1) % #START_FENS + 1])
      for _ = 1, plies do
        local cnt = Movegen.generate(pos, list)
        local snap = H.snapshot(pos)
        local legal = {}
        for i = 1, cnt do
          local m = list[i]
          if make(pos, m) then
            T.eq(H.check_consistent(pos), nil, "after " .. Move.to_uci(m))
            unmake(pos)
            legal[#legal + 1] = m
          end
          T.eq(H.diff(pos, snap), nil, "state not restored after " .. Move.to_uci(m))
          checked = checked + 1
        end
        if #legal == 0 then break end
        T.ok(make(pos, legal[rnd(#legal)]))
        -- FEN round trip of the live position preserves the hash
        local q = H.pos(FEN.generate(pos))
        T.eq(q.hash, pos.hash, "FEN round trip changed hash: " .. FEN.generate(pos))
      end
    end
    T.ok(checked > 1000)
  end)

  T.test("generate_captures equals captures + queen promotions of generate", function()
    local rnd = lcg(777)
    local a, b = {}, {}
    for g = 1, T.options.quick and 5 or 15 do
      local pos = H.pos(START_FENS[(g - 1) % #START_FENS + 1])
      for _ = 1, 70 do
        local na = Movegen.generate(pos, a)
        local expect = {}
        for i = 1, na do
          local m = a[i]
          if Move.is_capture(m) or Move.promo(m) == 5 then expect[#expect + 1] = m end
        end
        local nb = Movegen.generate_captures(pos, b)
        local got = {}
        for i = 1, nb do got[#got + 1] = b[i] end
        table.sort(expect); table.sort(got)
        T.eq(#got, #expect, "capture count differs in " .. FEN.generate(pos))
        for i = 1, #got do T.eq(got[i], expect[i], FEN.generate(pos)) end
        local legal = Notation.legal_moves(pos)
        if #legal == 0 then break end
        make(pos, legal[rnd(#legal)])
      end
    end
  end)

  T.test("illegal moves are rejected and leave the position untouched", function()
    -- white king on e1 attacked by rook e8; moving a pinned piece must fail
    local pos = H.pos("4r1k1/8/8/8/8/8/4B3/4K3 w - - 0 1")
    local snap = H.snapshot(pos)
    local m = Move.new(SQ["e2"], SQ["d3"], 0, 0)
    T.eq(make(pos, m), false)
    T.eq(H.diff(pos, snap), nil)
  end)

  T.test("en passant: generated, executed and undone", function()
    local u, pos = legal_ucis("rnbqkbnr/ppp1pppp/8/8/3pP3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 3")
    T.ok(H.has(u, "d4e3"))
    local snap = H.snapshot(pos)
    local m = Notation.parse_uci(pos, "d4e3")
    T.ok(Move.is_ep(m) and Move.is_capture(m))
    T.ok(make(pos, m))
    T.eq(pos.board[SQ["e4"]], 0, "captured pawn removed")
    T.eq(pos.board[SQ["e3"]], C.BP)
    T.eq(pos.half, 0)
    T.eq(H.check_consistent(pos), nil)
    unmake(pos)
    T.eq(H.diff(pos, snap), nil)
  end)

  T.test("en passant only right after a double push", function()
    local pos = H.pos(C.STARTPOS_FEN)
    play(pos, { "e2e4", "a7a6", "e4e5", "d7d5" })
    T.eq(pos.ep, SQ["d6"])
    T.ok(H.has(H.uci_list(Notation.legal_moves(pos)), "e5d6"))
    play(pos, { "h2h3", "h7h6" })
    T.eq(pos.ep, 0)
    T.eq(H.has(H.uci_list(Notation.legal_moves(pos)), "e5d6"), false)
  end)

  T.test("en passant that exposes the king along the rank is illegal", function()
    local u = legal_ucis("8/8/8/KPp4r/8/8/8/7k w - c6 0 1")
    T.eq(H.has(u, "b5c6"), false)
    T.ok(H.has(u, "b5b6"))
    -- same geometry without the rook: capture is fine
    u = legal_ucis("8/8/8/KPp5/8/8/8/7k w - c6 0 1")
    T.ok(H.has(u, "b5c6"))
  end)

  T.test("castling: both sides available on an empty back rank", function()
    local u = legal_ucis("4k3/8/8/8/8/8/8/R3K2R w KQ - 0 1")
    T.ok(H.has(u, "e1g1")); T.ok(H.has(u, "e1c1"))
    u = legal_ucis("r3k2r/8/8/8/8/8/8/4K3 b kq - 0 1")
    T.ok(H.has(u, "e8g8")); T.ok(H.has(u, "e8c8"))
  end)

  T.test("castling: not through or out of check, not into check", function()
    local u = legal_ucis("4kr2/8/8/8/8/8/8/R3K2R w KQ - 0 1")      -- f1 attacked
    T.eq(H.has(u, "e1g1"), false); T.ok(H.has(u, "e1c1"))
    u = legal_ucis("4k1r1/8/8/8/8/8/8/R3K2R w KQ - 0 1")           -- g1 attacked
    T.eq(H.has(u, "e1g1"), false); T.ok(H.has(u, "e1c1"))
    u = legal_ucis("3rk3/8/8/8/8/8/8/R3K2R w KQ - 0 1")            -- d1 attacked
    T.eq(H.has(u, "e1c1"), false); T.ok(H.has(u, "e1g1"))
    u = legal_ucis("4r1k1/8/8/8/8/8/8/R3K2R w KQ - 0 1")           -- in check
    T.eq(H.has(u, "e1g1"), false); T.eq(H.has(u, "e1c1"), false)
  end)

  T.test("castling: attacked b1 does not prevent queenside castling", function()
    local u = legal_ucis("1r2k3/8/8/8/8/8/8/R3K2R w KQ - 0 1")
    T.ok(H.has(u, "e1c1"))
  end)

  T.test("castling: blocked by pieces", function()
    local u = legal_ucis("4k3/8/8/8/8/8/8/RN2K1NR w KQ - 0 1")
    T.eq(H.has(u, "e1g1"), false); T.eq(H.has(u, "e1c1"), false)
  end)

  T.test("castling moves the rook and updates hash", function()
    local pos = H.pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
    local snap = H.snapshot(pos)
    play(pos, { "e1g1" })
    T.eq(pos.board[SQ["g1"]], C.WK); T.eq(pos.board[SQ["f1"]], C.WR)
    T.eq(pos.board[SQ["h1"]], 0); T.eq(pos.board[SQ["e1"]], 0)
    T.eq(pos.castle, 12)
    T.eq(pos.ksq[1], SQ["g1"])
    T.eq(H.check_consistent(pos), nil)
    unmake(pos)
    T.eq(H.diff(pos, snap), nil)
    play(pos, { "e1c1", "e8g8" })
    T.eq(pos.board[SQ["c1"]], C.WK); T.eq(pos.board[SQ["d1"]], C.WR)
    T.eq(pos.board[SQ["g8"]], C.BK); T.eq(pos.board[SQ["f8"]], C.BR)
    T.eq(pos.castle, 0)
    -- black cannot castle queenside here: the rook on d1 covers d8
    unmake(pos)
    T.eq(H.has(H.uci_list(Notation.legal_moves(pos)), "e8c8"), false)
    T.eq(H.check_consistent(pos), nil)
  end)

  T.test("castling rights are lost by king moves, rook moves and rook captures", function()
    local pos = H.pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
    play(pos, { "h1h2" }); T.eq(pos.castle, 2 | 4 | 8)
    play(pos, { "a8a7" }); T.eq(pos.castle, 2 | 4)
    play(pos, { "h2h8" })             -- rook captures h8 rook
    T.eq(pos.castle, 2)
    T.eq(H.check_consistent(pos), nil)
    pos = H.pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
    play(pos, { "e1d1" }); T.eq(pos.castle, 4 | 8)
  end)

  T.test("promotion: four choices, correct pieces, undone correctly", function()
    local u, pos = legal_ucis("8/P7/8/8/8/8/k6K/8 w - - 0 1")
    for _, s in ipairs({ "a7a8q", "a7a8r", "a7a8b", "a7a8n" }) do T.ok(H.has(u, s), s) end
    T.eq(H.has(u, "a7a8"), false)
    local snap = H.snapshot(pos)
    local m = Notation.parse_uci(pos, "a7a8n")
    T.ok(make(pos, m))
    T.eq(pos.board[SQ["a8"]], C.WN)
    T.eq(pos.count[C.WP], 0); T.eq(pos.count[C.WN], 1)
    T.eq(H.check_consistent(pos), nil)
    unmake(pos)
    T.eq(H.diff(pos, snap), nil)
  end)

  T.test("promotion with capture", function()
    local u, pos = legal_ucis("1n5k/P7/8/8/8/8/8/K7 w - - 0 1")
    T.ok(H.has(u, "a7b8q")); T.ok(H.has(u, "a7b8n"))
    local snap = H.snapshot(pos)
    local m = Notation.parse_uci(pos, "a7b8q")
    T.ok(Move.is_capture(m))
    T.ok(make(pos, m))
    T.eq(pos.count[C.BN], 0)
    T.eq(H.check_consistent(pos), nil)
    unmake(pos)
    T.eq(H.diff(pos, snap), nil)
  end)

  T.test("halfmove clock and fullmove number", function()
    local pos = H.pos(C.STARTPOS_FEN)
    play(pos, { "g1f3" }); T.eq(pos.half, 1); T.eq(pos.full, 1)
    play(pos, { "g8f6" }); T.eq(pos.half, 2); T.eq(pos.full, 2)
    play(pos, { "e2e4" }); T.eq(pos.half, 0)
    play(pos, { "f6e4" }); T.eq(pos.half, 0)    -- capture resets
    unmake(pos); T.eq(pos.half, 0)
    unmake(pos); T.eq(pos.half, 2)
  end)

  T.test("side to move toggles and is part of the hash", function()
    local a = H.pos(C.STARTPOS_FEN)
    local b = H.pos("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR b KQkq - 0 1")
    T.neq(a.hash, b.hash)
  end)

  T.test("transposition gives identical hash", function()
    local a, b = H.pos(C.STARTPOS_FEN), H.pos(C.STARTPOS_FEN)
    play(a, { "e2e4", "e7e5", "g1f3", "b8c6" })
    play(b, { "g1f3", "b8c6", "e2e4", "e7e5" })
    T.eq(a.hash, b.hash)
  end)

  T.test("en passant square is hashed only when capture is possible", function()
    -- after 1.e4 no black pawn can capture on e3, so the hash must equal the
    -- hash of the same position reached without an ep square
    local a = H.pos(C.STARTPOS_FEN)
    play(a, { "e2e4" })
    local b = H.pos("rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1")
    T.eq(a.hash, b.hash)
    -- with a black pawn on d4 the ep capture is possible, so hashes must differ
    local c = H.pos("4k3/8/8/8/3p4/8/4P3/4K3 w - - 0 1")
    play(c, { "e2e4" })
    local d = H.pos("4k3/8/8/8/3pP3/8/8/4K3 b - - 0 1")
    T.neq(c.hash, d.hash)
  end)

  T.test("null move: make/unmake restores state", function()
    for _, f in ipairs(START_FENS) do
      local pos = H.pos(f)
      local snap = H.snapshot(pos)
      pos:make_null()
      T.eq(pos.side, 1 - snap.side)
      T.eq(pos.ep, 0)
      T.eq(H.check_consistent(pos), nil, "hash after null move: " .. f)
      pos:unmake_null()
      T.eq(H.diff(pos, snap), nil, f)
    end
    -- with an ep square pending
    local pos = H.pos("rnbqkbnr/ppp1pppp/8/8/3pP3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 3")
    local snap = H.snapshot(pos)
    pos:make_null(); T.eq(pos.ep, 0)
    T.eq(H.check_consistent(pos), nil)
    pos:unmake_null()
    T.eq(H.diff(pos, snap), nil)
  end)

  T.test("repetition detection", function()
    local pos = H.pos(C.STARTPOS_FEN)
    T.eq(pos:repetition_count(), 1)
    play(pos, { "g1f3", "g8f6", "f3g1" })
    T.eq(pos:is_repetition(), false)
    play(pos, { "f6g8" })
    T.eq(pos:is_repetition(), true)
    T.eq(pos:repetition_count(), 2)
    play(pos, { "g1f3", "g8f6", "f3g1", "f6g8" })
    T.eq(pos:repetition_count(), 3)
    -- an irreversible move cuts the history
    play(pos, { "e2e4" })
    T.eq(pos:repetition_count(), 1)
  end)

  T.test("in_check / is_attacked", function()
    local pos = H.pos("4k3/8/8/8/8/8/4r3/4K3 w - - 0 1")
    T.eq(pos:in_check(), true)
    T.eq(pos:is_attacked(SQ["e1"], C.BLACK), true)
    T.eq(pos:is_attacked(SQ["a1"], C.BLACK), false)
    pos = H.pos(C.STARTPOS_FEN)
    T.eq(pos:in_check(), false)
    T.eq(pos:is_attacked(SQ["e3"], C.WHITE), true)
    T.eq(pos:is_attacked(SQ["e5"], C.WHITE), false)
    T.eq(pos:is_attacked(SQ["f6"], C.BLACK), true)
  end)

  T.test("has_non_pawn_material", function()
    T.eq(H.pos("4k3/pppp4/8/8/8/8/PPPP4/4K3 w - - 0 1"):has_non_pawn_material(), false)
    T.eq(H.pos("4k3/pppp4/8/8/8/8/PPPP4/3NK3 w - - 0 1"):has_non_pawn_material(), true)
    T.eq(H.pos("4k3/pppp4/8/8/8/8/PPPP4/3NK3 b - - 0 1"):has_non_pawn_material(), false)
  end)

  T.test("checkmate and stalemate positions have no legal moves", function()
    T.eq(Movegen.has_legal_move(H.pos("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1")), false)  -- stalemate
    T.eq(Movegen.has_legal_move(H.pos("R6k/6pp/8/8/8/8/8/K7 b - - 0 1")), false)  -- back-rank mate
    T.eq(Movegen.has_legal_move(H.pos(C.STARTPOS_FEN)), true)
  end)

  T.test("mating and stalemate positions: in_check distinguishes them", function()
    T.eq(H.pos("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1"):in_check(), false)
    T.eq(H.pos("R6k/6pp/8/8/8/8/8/K7 b - - 0 1"):in_check(), true)
  end)
end
