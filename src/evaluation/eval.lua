--- Static evaluation (implemented in the C core, src/native/fig_core.c).
--
-- Returns centipawns from the point of view of the side to move.
--
-- Terms (all weights live in config.lua):
--   material + piece-square tables (Michniewski), tapered middlegame/endgame
--   pawn structure: doubled, isolated, backward, supported, phalanx, passed
--                   (reduced when blocked), pawns attacking the centre
--   pieces: bishop pair, rooks on open / semi-open files and the 7th rank,
--           knight outposts, undeveloped minor pieces, mobility
--   threats: pawns attacking pieces, minor pieces attacking rooks / queens
--   king safety: pawn shield, open files near the king, attacker "danger"
--   endgame: passed-pawn king distance, mop-up, opposite-coloured bishops and
--            pawnless "minor piece up" scaling, dead positions
--   tempo bonus for the side to move
--
-- Both colours are scored by the same code using relative ranks, and the score
-- is converted to the side-to-move perspective before any rounding, so a
-- position and its colour-mirrored twin evaluate identically (tests check it).
-- Phase: N=1, B=1, R=2, Q=4 summed over both sides (24 at the start); the
-- final score is (mg * phase + eg * (24 - phase)) / 24.

local Native = require("search.native")

local Eval = {}

--- Evaluate `pos` (unchanged); centipawns from the side to move's view.
function Eval.evaluate(pos)
  return Native.get().evaluate(pos)
end

return Eval
