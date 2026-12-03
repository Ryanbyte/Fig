local H = require("tests.helpers")
local C = require("core.constants")
local Position = require("board.position")
local Rules = require("board.rules")
local Notation = require("utilities.notation")

local function play(pos, moves)
  for _, u in ipairs(moves) do
    local m, err = Notation.parse_uci(pos, u)
    if not m then error("cannot play " .. u .. ": " .. tostring(err), 2) end
    Position.make(pos, m)
  end
end

local function insufficient(fen) return Rules.insufficient_material(H.pos(fen)) end

return function(T)
  T.test("insufficient material: dead positions", function()
    T.eq(insufficient("4k3/8/8/8/8/8/8/4K3 w - - 0 1"), true, "K v K")
    T.eq(insufficient("4k3/8/8/8/8/8/8/3NK3 w - - 0 1"), true, "KN v K")
    T.eq(insufficient("4k3/8/8/8/8/8/8/3BK3 w - - 0 1"), true, "KB v K")
    T.eq(insufficient("3bk3/8/8/8/8/8/8/4K3 w - - 0 1"), true, "K v KB")
    T.eq(insufficient("4kb2/8/8/8/8/8/8/2B1K3 w - - 0 1"), true, "KB v KB same colour")
    T.eq(insufficient("4k3/8/8/8/8/4B3/8/2B1K3 w - - 0 1"), true, "KBB v K, same-coloured bishops")
  end)

  T.test("insufficient material: live positions", function()
    T.eq(insufficient("4k3/8/8/8/8/8/3P4/4K3 w - - 0 1"), false, "pawn")
    T.eq(insufficient("4k3/8/8/8/8/8/8/3RK3 w - - 0 1"), false, "rook")
    T.eq(insufficient("4k3/8/8/8/8/8/8/3QK3 w - - 0 1"), false, "queen")
    T.eq(insufficient("4k3/8/8/8/8/8/8/2NNK3 w - - 0 1"), false, "KNN v K")
    T.eq(insufficient("4k1n1/8/8/8/8/8/8/3NK3 w - - 0 1"), false, "KN v KN")
    T.eq(insufficient("2b1k3/8/8/8/8/8/8/2B1K3 w - - 0 1"), false, "KB v KB opposite colours")
    T.eq(insufficient("4k3/8/8/8/8/8/8/2BBK3 w - - 0 1"), false, "KBB v K opposite colours")
    T.eq(insufficient("4k3/8/8/8/8/8/8/2NBK3 w - - 0 1"), false, "KNB v K")
    T.eq(insufficient(C.STARTPOS_FEN), false)
  end)

  T.test("insufficient material tracks promotions and captures", function()
    local pos = H.pos("4k3/P7/8/8/8/8/8/4K3 w - - 0 1")
    T.eq(Rules.insufficient_material(pos), false, "pawn still on board")
    play(pos, { "a7a8n" })
    T.eq(Rules.insufficient_material(pos), true, "promoted to a knight: K+N v K is dead")
    Position.unmake(pos)
    play(pos, { "a7a8q" })
    T.eq(Rules.insufficient_material(pos), false, "promoted to a queen")
    -- capturing the last rook leaves a dead position
    pos = H.pos("4k3/8/8/8/8/8/2r5/N3K3 w - - 0 1")
    T.eq(Rules.insufficient_material(pos), false)
    play(pos, { "a1c2" })                               -- knight takes the rook: K+N v K
    T.eq(Rules.insufficient_material(pos), true)
    -- but a rook capturing a rook is still a live position (K+R v K)
    pos = H.pos("4k3/8/8/8/8/8/r7/R3K3 w - - 0 1")
    play(pos, { "a1a2" })
    T.eq(Rules.insufficient_material(pos), false)
  end)

  T.test("checkmate: result goes to the mating side", function()
    local s = Rules.status(H.pos("R6k/6pp/8/8/8/8/8/K7 b - - 0 1"))
    T.eq(s.over, true); T.eq(s.result, "1-0"); T.eq(s.reason, "checkmate")
    -- fool's mate
    local pos = H.pos(C.STARTPOS_FEN)
    play(pos, { "f2f3", "e7e5", "g2g4", "d8h4" })
    s = Rules.status(pos)
    T.eq(s.result, "0-1"); T.eq(s.reason, "checkmate")
  end)

  T.test("stalemate is a draw", function()
    local s = Rules.status(H.pos("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1"))
    T.eq(s.over, true); T.eq(s.result, "1/2-1/2"); T.eq(s.reason, "stalemate")
  end)

  T.test("ongoing game", function()
    local s = Rules.status(H.pos(C.STARTPOS_FEN), true)
    T.eq(s.over, false); T.eq(s.result, "*"); T.eq(s.reason, nil)
  end)

  T.test("threefold is claimable, fivefold is automatic", function()
    local pos = H.pos(C.STARTPOS_FEN)
    local cycle = { "g1f3", "g8f6", "f3g1", "f6g8" }
    play(pos, cycle)                               -- 2nd occurrence
    T.eq(Rules.is_threefold(pos), false)
    play(pos, cycle)                               -- 3rd occurrence
    T.eq(Rules.is_threefold(pos), true)
    T.eq(Rules.status(pos, false).over, false)
    local s = Rules.status(pos, true)
    T.eq(s.over, true); T.eq(s.reason, "threefold repetition")
    play(pos, cycle)                               -- 4th
    T.eq(Rules.is_fivefold(pos), false)
    T.eq(Rules.status(pos, false).over, false)
    play(pos, cycle)                               -- 5th
    T.eq(Rules.is_fivefold(pos), true)
    s = Rules.status(pos, false)
    T.eq(s.over, true); T.eq(s.reason, "fivefold repetition")
  end)

  T.test("fifty-move is claimable, seventy-five-move is automatic", function()
    local fen = "4k3/8/8/8/8/8/8/4K2R w - - %d 80"
    local p100 = H.pos(string.format(fen, 100))
    T.eq(Rules.is_fifty_move(p100), true)
    T.eq(Rules.status(p100, false).over, false)
    T.eq(Rules.status(p100, true).reason, "fifty-move rule")
    T.eq(Rules.is_fifty_move(H.pos(string.format(fen, 99))), false)
    local p150 = H.pos(string.format(fen, 150))
    T.eq(Rules.status(p150, false).reason, "seventy-five-move rule")
  end)

  T.test("checkmate on the 75th move still counts as mate", function()
    local s = Rules.status(H.pos("R6k/6pp/8/8/8/8/8/K7 b - - 150 100"))
    T.eq(s.reason, "checkmate"); T.eq(s.result, "1-0")
  end)

  T.test("irreversible move resets repetition window", function()
    local pos = H.pos(C.STARTPOS_FEN)
    play(pos, { "g1f3", "g8f6", "f3g1", "f6g8", "g1f3", "g8f6", "f3g1", "f6g8" })
    T.eq(pos:repetition_count(), 3)
    play(pos, { "e2e4" })
    T.eq(Rules.is_threefold(pos), false)
    T.eq(pos.half, 0)
  end)

  T.test("insufficient material is reported by status()", function()
    local s = Rules.status(H.pos("4k3/8/8/8/8/8/8/3BK3 w - - 0 1"))
    T.eq(s.over, true); T.eq(s.reason, "insufficient material"); T.eq(s.result, "1/2-1/2")
  end)
end
