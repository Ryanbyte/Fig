--- Static exchange evaluation (implemented in the C core).
--
--   SEE.ge(board, move, threshold) -> true if the capture sequence started by
--   `move` on its destination square gains at least `threshold` centipawns for
--   the side making it, assuming both sides always recapture with their least
--   valuable attacker and may stop at any time. Promotions are not evaluated
--   specially. `board` is not modified.

local Native = require("search.native")

local SEE = {}

SEE.VALUE = { 100, 320, 330, 500, 900, 20000 }

function SEE.ge(board, m, threshold)
  return Native.get().see_ge(board, m, threshold)
end

return SEE
