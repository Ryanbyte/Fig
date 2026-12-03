--- Search: iterative-deepening PVS negamax with quiescence (C core).
--
--   Search.go(pos, limits, opts) -> result
--
-- limits (UCI names, milliseconds): depth, nodes, movetime, wtime, btime,
--   winc, binc, movestogo, infinite
-- opts: { info = function(line), move_overhead = ms, infinite_limit_s = s }
-- result: { best = move|nil, ponder = move|nil, score, depth, nodes, time_ms,
--           pv = {moves...} }
--
-- The search itself runs in C (src/native/fig_core.c, loaded through
-- search/native.lua); this module computes the time allocation
-- (search/timeman.lua) and hands the position over. `pos` is never modified.
--
-- Ply numbering: the root is ply 1. A side that is checkmated at ply p scores
-- -(MATE - p), so "mate in N moves" is (MATE - |score|) // 2.
--
-- Time is CPU time (C clock(), the same clock as Lua's os.clock()).

local C = require("core.constants")
local config = require("config")
local Timeman = require("search.timeman")
local Native = require("search.native")

local Search = {}

local MATE, MATE_BOUND = C.MATE, C.MATE_BOUND

local function score_text(score)
  if score >= MATE_BOUND then return "mate " .. ((MATE - score + 1) // 2) end
  if score <= -MATE_BOUND then return "mate -" .. ((MATE + score + 1) // 2) end
  return "cp " .. score
end
Search.score_text = score_text

--- Run a search on `position` (which is left unchanged).
function Search.go(position, limits, opts)
  limits, opts = limits or {}, opts or {}
  local core = Native.get()
  local overhead = opts.move_overhead or config.move_overhead_ms
  local soft_ms, hard_ms = Timeman.allocate(limits, position.side, overhead)
  -- Never run unbounded: with no depth, node or time limit (infinite, a bare
  -- "go", or clock values that only concern the other side) use the cap.
  if not hard_ms and not limits.depth and not limits.nodes then
    local lim = (opts.infinite_limit_s or config.infinite_limit_s) * 1000
    soft_ms, hard_ms = lim, lim
  end
  return core.go(position, {
    soft_ms = soft_ms, hard_ms = hard_ms, nodes = limits.nodes, depth = limits.depth,
    infinite = limits.infinite and true or false,
  }, opts.info)
end

--- Resize the transposition table (megabytes).
function Search.set_hash(mb) Native.set_hash(mb) end

--- Clear the hash table and all move-ordering history (new game).
function Search.clear_hash() Native.get().clear_hash() end

return Search
