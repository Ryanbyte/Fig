local H = require("tests.helpers")
local Perft = require("movegen.perft")

-- { name, fen, { expected node count for depth 1, 2, ... } }
local STANDARD = {
  { "startpos", "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
    { 20, 400, 8902, 197281, 4865609 } },
  { "kiwipete", "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    { 48, 2039, 97862, 4085603 } },
  { "position 3", "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
    { 14, 191, 2812, 43238, 674624 } },
  { "position 4", "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
    { 6, 264, 9467, 422333 } },
  { "position 5", "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
    { 44, 1486, 62379, 2103487 } },
  { "position 6", "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
    { 46, 2079, 89890, 3894594 } },
}

-- Extra positions targeting special cases: illegal en passant, castling
-- through check, promotion out of check, double check, stalemate tricks.
-- { fen, depth, nodes, run in --quick mode }
local EXTRA = {
  { "3k4/3p4/8/K1P4r/8/8/8/8 b - - 0 1", 6, 1134888, false },
  { "8/8/4k3/8/2p5/8/B2P2K1/8 w - - 0 1", 6, 1015133, false },
  { "8/8/1k6/2b5/2pP4/8/5K2/8 b - d3 0 1", 6, 1440467, false },
  { "5k2/8/8/8/8/8/8/4K2R w K - 0 1", 6, 661072, false },
  { "3k4/8/8/8/8/8/8/R3K3 w Q - 0 1", 6, 803711, false },
  { "r3k2r/1b4bq/8/8/8/8/7B/R3K2R w KQkq - 0 1", 4, 1274206, false },
  { "r3k2r/8/3Q4/8/8/5q2/8/R3K2R b KQkq - 0 1", 4, 1720476, false },
  { "2K2r2/4P3/8/8/8/8/8/3k4 w - - 0 1", 6, 3821001, false },
  { "8/8/1P2K3/8/2n5/1q6/8/5k2 b - - 0 1", 5, 1004658, false },
  { "4k3/1P6/8/8/8/8/K7/8 w - - 0 1", 6, 217342, true },
  { "8/P1k5/K7/8/8/8/8/8 w - - 0 1", 6, 92683, true },
  { "K1k5/8/P7/8/8/8/8/8 w - - 0 1", 6, 2217, true },
  { "8/k1P5/8/1K6/8/8/8/8 w - - 0 1", 7, 567584, true },
  { "8/8/2k5/5q2/5n2/8/5K2/8 b - - 0 1", 4, 23527, true },
  { "n1n5/PPPk4/8/8/8/8/4Kppp/5N1N b - - 0 1", 4, 182838, true },
  { "8/5bk1/8/2Pp4/8/1K6/8/8 w - d6 0 1", 6, 824064, false },
}

return function(T)
  for _, c in ipairs(STANDARD) do
    local name, fen, expected = c[1], c[2], c[3]
    T.test("perft " .. name .. " d1.." .. #expected, function()
      -- quick mode stops one ply short of the deepest reference value
      local top = T.options.quick and math.max(1, #expected - 1) or #expected
      for d = 1, top do
        T.eq(Perft.perft(H.pos(fen), d), expected[d], name .. " depth " .. d)
      end
    end)
  end

  for i, c in ipairs(EXTRA) do
    T.test(string.format("perft extra #%d d%d %s", i, c[2], c[1]), function()
      if T.options.quick and not c[4] then T.skip("slow; full mode only") end
      T.eq(Perft.perft(H.pos(c[1]), c[2]), c[3])
    end)
  end

  T.test("perft is colour-symmetric (mirrored positions match, depth 3)", function()
    local all = {}
    for _, c in ipairs(STANDARD) do all[#all + 1] = c[2] end
    for _, c in ipairs(EXTRA) do all[#all + 1] = c[1] end
    for _, fen in ipairs(all) do
      local mirrored = H.mirror_fen(fen)
      local a = Perft.perft(H.pos(fen), 3)
      local b = Perft.perft(H.pos(mirrored), 3)
      T.eq(b, a, "mirror mismatch for " .. fen .. " -> " .. mirrored)
    end
  end)

  T.test("divide sums to perft", function()
    local pos = H.pos(STANDARD[2][2])
    local res, total = Perft.divide(pos, 3)
    T.eq(total, 97862)
    T.eq(#res, 48)
    local sum = 0
    for _, r in ipairs(res) do sum = sum + r.nodes end
    T.eq(sum, total)
  end)
end
