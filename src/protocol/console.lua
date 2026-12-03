--- Interactive console game: play against the engine in a terminal.
--
--   Console.run{ read, write, fen, engine_white, movetime_ms, depth }
--
-- Moves are accepted in SAN (Nf3, exd5, O-O, e8=Q) or UCI (g1f3). Commands:
--   help, board, fen, undo, new, flip, time <ms>, depth <n>, hint, quit

local C = require("core.constants")
local FEN = require("board.fen")
local Position = require("board.position")
local Move = require("core.move")
local Notation = require("utilities.notation")
local Rules = require("board.rules")
local Search = require("search.search")
local Eval = require("evaluation.eval")

local Console = {}

local HELP = [[
Enter a move in SAN (e4, Nf3, exd5, O-O, e8=Q) or UCI (e2e4).
Commands: board  fen  undo  new  flip  time <ms>  depth <n>  hint  eval  quit]]

function Console.run(opts)
  local read, write = opts.read, opts.write
  local start_fen = opts.fen or C.STARTPOS_FEN
  local pos = assert(FEN.parse(start_fen))
  local engine_side = opts.engine_white and 0 or 1
  local movetime = opts.movetime_ms or 2000
  local depth = opts.depth

  local function show()
    write("")
    write(pos:to_string())
    write("")
  end

  local function think()
    local limits = depth and { depth = depth } or { movetime = movetime }
    return Search.go(pos, limits)
  end

  local function status()
    local s = Rules.status(pos, true)
    if s.over then
      write(string.format("Game over: %s (%s)", s.result, s.reason))
      return true
    end
    return false
  end

  write("Fig console. Type 'help' for commands.")
  show()

  while true do
    if status() then
      write("Type 'new' to start again or 'quit' to leave.")
    elseif pos.side == engine_side then
      local r = think()
      if not r.best then break end
      local san = Notation.to_san(pos, r.best)
      Position.make(pos, r.best)
      write(string.format("Engine plays %s  (%s, depth %d, %d nodes)",
        san, Search.score_text(r.score), r.depth, r.nodes))
      show()
      goto continue
    end

    do
      write(pos.side == 0 and "White to move > " or "Black to move > ")
      local line = read()
      if not line then break end
      line = line:gsub("^%s+", ""):gsub("%s+$", "")
      local cmd, arg = line:match("^(%S+)%s*(.*)$")
      if not cmd then goto continue end

      if cmd == "quit" or cmd == "exit" then break
      elseif cmd == "help" then write(HELP)
      elseif cmd == "board" then show()
      elseif cmd == "fen" then write(FEN.generate(pos))
      elseif cmd == "eval" then write("Eval (side to move): " .. Eval.evaluate(pos))
      elseif cmd == "new" then
        pos = assert(FEN.parse(start_fen)); Search.clear_hash(); show()
      elseif cmd == "flip" then
        engine_side = 1 - engine_side
      elseif cmd == "time" then
        local n = tonumber(arg)
        if n and n > 0 then movetime = math.floor(n); depth = nil; write("Engine thinks for " .. movetime .. " ms") else write("usage: time <ms>") end
      elseif cmd == "depth" then
        local n = tonumber(arg)
        if n and n > 0 then depth = math.floor(n); write("Engine searches to depth " .. depth) else write("usage: depth <n>") end
      elseif cmd == "undo" then
        local undone = 0
        while pos.n > 0 and undone < 2 do
          Position.unmake(pos); undone = undone + 1
          if pos.side ~= engine_side and undone >= 1 and pos.side == 1 - engine_side then break end
        end
        show()
      elseif cmd == "hint" then
        local r = think()
        if r.best then write("Hint: " .. Notation.to_san(pos, r.best)) end
      else
        local m = Notation.parse_san(pos, line)
        if not m then m = Notation.parse_uci(pos, line) end
        if m then
          Position.make(pos, m)
          show()
        else
          write("Illegal or unrecognised move: " .. line)
        end
      end
    end
    ::continue::
  end
end

return Console
