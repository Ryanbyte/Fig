local H = require("tests.helpers")
local Notation = require("utilities.notation")
local SEE = require("search.see")

-- hand-computed exchange values: value of the capture for the side making it
local CASES = {
  -- { fen, move, exact SEE value }
  { "4k3/8/8/3p4/8/8/8/3RK3 w - - 0 1", "d1d5", 100 },                     -- undefended pawn
  { "4k3/8/4p3/3p4/8/8/8/3RK3 w - - 0 1", "d1d5", -400 },                  -- rook takes defended pawn
  { "4k3/8/4p3/3p4/4P3/8/8/4K3 w - - 0 1", "e4d5", 0 },                    -- pawn trade
  { "k2r4/3r4/8/3p4/8/8/3R4/3RK3 w - - 0 1", "d2d5", -400 },               -- x-ray batteries
  { "1k1r3q/1ppn3p/p4b2/4p3/8/P2N2P1/1PP1R1BP/2K1Q3 w - - 0 1", "d3e5", -220 },
}

return function(T)
  T.test("see: hand-computed exchanges are exact", function()
    for _, c in ipairs(CASES) do
      local pos = H.pos(c[1])
      local m = Notation.parse_uci(pos, c[2])
      T.ok(m, "bad move " .. c[2])
      T.ok(SEE.ge(pos.board, m, c[3]), c[1] .. " " .. c[2] .. " should be >= " .. c[3])
      T.ok(not SEE.ge(pos.board, m, c[3] + 1), c[1] .. " " .. c[2] .. " should be < " .. (c[3] + 1))
    end
  end)

  T.test("see: board is restored", function()
    for _, c in ipairs(CASES) do
      local pos = H.pos(c[1])
      local snap = H.snapshot(pos)
      SEE.ge(pos.board, Notation.parse_uci(pos, c[2]), 0)
      T.eq(H.diff(pos, snap), nil)
    end
  end)

  T.test("see: en passant capture of an undefended pawn", function()
    local pos = H.pos("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1")
    local m = Notation.parse_uci(pos, "e5d6")
    T.ok(SEE.ge(pos.board, m, 100) and not SEE.ge(pos.board, m, 101))
  end)
end
