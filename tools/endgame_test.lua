--- Endgame conversion test: does the engine actually win won endgames?
--
--   lua5.4 tools/endgame_test.lua [--nodes 20000] [--n 20] [--egtb both|on|off] [--seed 7]
--
-- For each material set, --n random positions that the tablebase says are won
-- for White (to move, at least 10 plies from mate) are played out: White is
-- the engine with a fixed node budget per move, Black defends perfectly from
-- the tablebase (it always picks the reply that loses slowest, or draws if it
-- can). A game is converted when White mates; it fails on stalemate, a
-- tablebase draw (White blundered the win), the 50-move rule or threefold
-- repetition. Run with the engine's tablebases on and off to see what they
-- add. Needs the tables in data/egtb (tools/gen_egtb.lua).
-- --only NAME runs one set; --verbose prints where a win was thrown away.

local script = (arg and arg[0]) or "tools/endgame_test.lua"
local here = script:match("^(.*[/\\])tools[/\\][^/\\]*$") or "./"
package.path = here .. "src/?.lua;" .. here .. "?.lua;" .. package.path

local FEN = require("board.fen")
local Position = require("board.position")
local Notation = require("utilities.notation")
local Search = require("search.search")
local Native = require("search.native")

local opt = { nodes = 20000, n = 20, egtb = "both", seed = 7, only = nil, verbose = false }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--nodes" then i = i + 1; opt.nodes = tonumber(arg[i])
    elseif a == "--n" then i = i + 1; opt.n = tonumber(arg[i])
    elseif a == "--egtb" then i = i + 1; opt.egtb = arg[i]
    elseif a == "--seed" then i = i + 1; opt.seed = tonumber(arg[i])
    elseif a == "--only" then i = i + 1; opt.only = arg[i]
    elseif a == "--verbose" then opt.verbose = true
    else io.stderr:write("unknown option " .. a .. "\n"); os.exit(2) end
    i = i + 1
  end
end

local SETS = {
  { "KQK", "K", "Q", "k" }, { "KRK", "K", "R", "k" }, { "KBBK", "K", "B", "B", "k" },
  { "KBNK", "K", "B", "N", "k" }, { "KPK", "K", "P", "k" }, { "KQKR", "K", "Q", "k", "r" },
  { "KRKN", "K", "R", "k", "n" }, { "KQKP", "K", "Q", "k", "p" }, { "KRKP", "K", "R", "k", "p" },
}

local core = Native.get()
local function tb_on(on) Native.set_egtb("<default>", on) end

local seed
local function rnd(n) seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 16) % n + 1 end  -- high bits: the low bits of this LCG cycle quickly

local function random_won(set)
  for _ = 1, 5000 do
    local board, ok = {}, true
    for i = 2, #set do
      local sq
      repeat sq = rnd(64) - 1 until not board[sq]
      local p = set[i]
      if (p == "P" or p == "p") and (sq < 8 or sq >= 56) then ok = false end
      board[sq] = p
    end
    if ok then
      local rows = {}
      for r = 7, 0, -1 do
        local row, e = "", 0
        for f = 0, 7 do
          local p = board[r * 8 + f]
          if p then if e > 0 then row = row .. e; e = 0 end; row = row .. p else e = e + 1 end
        end
        if e > 0 then row = row .. e end
        rows[#rows + 1] = row
      end
      local fen = table.concat(rows, "/") .. " w - - 0 1"
      local pos = FEN.parse(fen)
      if pos then
        local res, d = core.tb_probe(pos)
        if res == "win" and d >= 10 then return fen, d end
      end
    end
  end
end

-- Black's tablebase-perfect reply: a draw if one exists, else the slowest loss
local function defend(pos)
  local best, bestkey
  for _, m in ipairs(Notation.legal_moves(pos)) do
    Position.make(pos, m)
    local res, d = core.tb_probe(pos)        -- from White's side (to move)
    Position.unmake(pos)
    local key
    if res == "draw" then key = 1e6
    elseif res == "loss" then key = 2e6     -- White now loses: best of all for Black
    elseif res == "win" then key = d
    else key = -1 end                        -- outside the tables (should not happen)
    if not bestkey or key > bestkey then best, bestkey = m, key end
  end
  return best
end

local function play(fen, use_tb)
  local pos = FEN.parse(fen)
  local plies = 0
  while true do
    local legal = Notation.legal_moves(pos)
    if #legal == 0 then
      return pos:in_check() and pos.side == 1 and "mate" or "stalemate", plies
    end
    if pos.half >= 100 then return "50-move", plies end
    if pos:repetition_count() >= 3 then return "repetition", plies end
    if pos.side == 0 then
      tb_on(use_tb)
      Search.clear_hash()
      local r = Search.go(pos, { nodes = opt.nodes })
      Position.make(pos, r.best)
      tb_on(true)
      local res = core.tb_probe(pos)
      if res ~= "loss" and res ~= nil then
        if opt.verbose then
          Position.unmake(pos)
          print("    threw the win: " .. FEN.generate(pos) .. " played " .. Notation.to_san(pos, r.best))
        end
        return "threw the win", plies + 1
      end
    else
      tb_on(true)
      Position.make(pos, defend(pos))
    end
    plies = plies + 1
    if plies > 400 then return "too long", plies end
  end
end

local modes = opt.egtb == "both" and { true, false } or { opt.egtb == "on" }
print(string.format("endgame conversion: %d positions per set, White %d nodes per move, Black tablebase-perfect",
  opt.n, opt.nodes))
print(string.format("%-6s %-9s %10s %12s %12s  %s", "set", "engine", "converted", "plies used", "optimal", "failures"))
local totals = {}
for _, set in ipairs(SETS) do
  if opt.only and opt.only ~= set[1] then goto continue end
  tb_on(true)
  seed = opt.seed
  local fens = {}
  for _ = 1, opt.n do
    local fen, d = random_won(set)
    if fen then fens[#fens + 1] = { fen, d } end
  end
  if opt.verbose then for _, fd in ipairs(fens) do print("    start: " .. fd[1] .. "  dtm " .. fd[2]) end end
  for _, use_tb in ipairs(modes) do
    local won, used, optimal, fails = 0, 0, 0, {}
    for _, fd in ipairs(fens) do
      local result, plies = play(fd[1], use_tb)
      if result == "mate" then
        won = won + 1; used = used + plies; optimal = optimal + fd[2]
      else
        fails[result] = (fails[result] or 0) + 1
      end
    end
    local ftxt = {}
    for k, v in pairs(fails) do ftxt[#ftxt + 1] = k .. " " .. v end
    table.sort(ftxt)
    local label = use_tb and "EGTB on" or "EGTB off"
    totals[label] = totals[label] or { 0, 0 }
    totals[label][1] = totals[label][1] + won
    totals[label][2] = totals[label][2] + #fens
    print(string.format("%-6s %-9s %6d/%-3d %12s %12s  %s", set[1], label, won, #fens,
      won > 0 and string.format("%.1f", used / won) or "-", won > 0 and string.format("%.1f", optimal / won) or "-",
      table.concat(ftxt, ", ")))
  end
  ::continue::
end
for _, label in ipairs({ "EGTB on", "EGTB off" }) do
  if totals[label] then print(string.format("total %-9s %d/%d converted", label, totals[label][1], totals[label][2])) end
end
tb_on(true)
