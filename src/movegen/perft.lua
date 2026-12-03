--- Perft: counts leaf nodes of the legal move tree to verify move generation.
--
-- Perft.perft(pos, depth)   -> node count
-- Perft.divide(pos, depth)  -> sorted array of { move = uci, nodes = n }, total

local Position = require("board.position")
local Movegen = require("movegen.movegen")
local Move = require("core.move")

local Perft = {}

local make, unmake = Position.make, Position.unmake
local generate = Movegen.generate

--- Count legal move-tree leaves to `depth` plies (depth 0 counts 1).
function Perft.perft(pos, depth)
  if depth <= 0 then return 1 end
  local lists = {}

  local function rec(d)
    local list = lists[d]
    if not list then list = {}; lists[d] = list end
    local cnt = generate(pos, list)
    local nodes = 0
    if d == 1 then
      -- bulk count: a move is a leaf if it is legal
      for i = 1, cnt do
        if make(pos, list[i]) then
          unmake(pos)
          nodes = nodes + 1
        end
      end
      return nodes
    end
    for i = 1, cnt do
      if make(pos, list[i]) then
        nodes = nodes + rec(d - 1)
        unmake(pos)
      end
    end
    return nodes
  end

  return rec(depth)
end

--- Per-root-move node counts, sorted by move text.
function Perft.divide(pos, depth)
  local results, total = {}, 0
  local list = {}
  local cnt = generate(pos, list)
  for i = 1, cnt do
    local m = list[i]
    if make(pos, m) then
      local nodes = (depth <= 1) and 1 or Perft.perft(pos, depth - 1)
      unmake(pos)
      results[#results + 1] = { move = Move.to_uci(m), nodes = nodes }
      total = total + nodes
    end
  end
  table.sort(results, function(a, b) return a.move < b.move end)
  return results, total
end

return Perft
