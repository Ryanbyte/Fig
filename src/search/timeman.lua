--- Time management.
--
-- Timeman.allocate(limits, side, overhead_ms) -> soft_ms, hard_ms
--
--   soft  target time: iterative deepening does not start an iteration that is
--         unlikely to finish once the soft limit is mostly used
--   hard  absolute limit: the search aborts as soon as it is exceeded
--
-- Both are nil when the search is bounded only by depth / nodes / "infinite".
-- `limits` uses the UCI "go" parameter names (all times in milliseconds):
--   movetime, wtime, btime, winc, binc, movestogo, infinite, depth, nodes

local Timeman = {}

local DEFAULT_MOVES_TO_GO = 30

function Timeman.allocate(limits, side, overhead_ms)
  overhead_ms = overhead_ms or 0
  if limits.movetime then
    local t = math.max(1, limits.movetime - overhead_ms)
    return t, t
  end

  local time = (side == 0) and limits.wtime or limits.btime
  if not time then return nil, nil end
  local inc = ((side == 0) and limits.winc or limits.binc) or 0

  local mtg = limits.movestogo
  if not mtg or mtg < 1 then mtg = DEFAULT_MOVES_TO_GO end
  if mtg > 50 then mtg = 50 end

  local usable = math.max(1, time - overhead_ms)
  local soft = usable / mtg + inc * 0.75
  -- hard limit: a few times the target, but never more than most of the clock
  local hard = math.min(soft * 4, usable * 0.8)
  if soft > hard then soft = hard end
  soft = math.max(1, math.floor(soft))
  hard = math.max(soft, math.floor(hard))
  -- with very little time left, never plan past what remains
  if hard > usable - 1 then hard = math.max(1, usable - 1) end
  if soft > hard then soft = hard end
  return soft, hard
end

return Timeman
