--- UCI protocol handler.
--
--   local uci = Uci.new{ read = fn() -> line|nil, write = fn(text), err = fn(text) }
--   uci:run()
--
-- Pure Lua cannot poll stdin without blocking, so the engine cannot be
-- interrupted while it thinks. Consequences:
--   * "go infinite" / "go ponder" run a bounded search (Infinite Limit option,
--     seconds) and then hold the "bestmove" line until "stop" (or "quit"/EOF)
--     arrives, which is what a GUI expects.
--   * "stop" sent *during* a normal search is read after it finishes.
-- Diagnostics go to stderr (opts.err); only protocol text goes to stdout.
--
-- Supported: uci, isready, ucinewgame, position, go (depth nodes movetime
-- wtime btime winc binc movestogo infinite ponder perft; searchmoves and mate
-- are parsed and ignored), stop, quit, setoption, plus the debug commands
-- d, eval, perft N, bench.

local C = require("core.constants")
local config = require("config")
local FEN = require("board.fen")
local Position = require("board.position")
local Move = require("core.move")
local Notation = require("utilities.notation")
local Perft = require("movegen.perft")
local Search = require("search.search")
local Book = require("search.book")
local Eval = require("evaluation.eval")
local Native = require("search.native")

local Uci = {}
Uci.__index = Uci

local OPTIONS = {
  { name = "Hash", type = "spin", default = config.hash_mb, min = config.hash_mb_min, max = config.hash_mb_max },
  { name = "Threads", type = "spin", default = config.threads or 1, min = 1, max = config.threads_max or 16 },
  { name = "Clear Hash", type = "button" },
  { name = "Move Overhead", type = "spin", default = config.move_overhead_ms, min = 0, max = 5000 },
  { name = "Infinite Limit", type = "spin", default = config.infinite_limit_s, min = 1, max = 3600 },
  { name = "OwnBook", type = "check", default = true },
  { name = "Book File", type = "string", default = "<default>" },
  { name = "Book Depth", type = "spin", default = config.book_depth, min = 0, max = 100 },
  { name = "Book Variety", type = "spin", default = config.book_variety, min = 0, max = 100 },
  { name = "Use EGTB", type = "check", default = config.use_egtb ~= false },
  { name = "EGTB Path", type = "string", default = "<default>" },
}

function Uci.new(opts)
  local self = setmetatable({}, Uci)
  self.read = opts.read
  self.write = opts.write
  self.err = opts.err or function() end
  self.pos = FEN.parse(C.STARTPOS_FEN)
  self.move_overhead = config.move_overhead_ms
  self.infinite_limit_s = config.infinite_limit_s
  self.own_book = true
  self.pending_best = nil      -- "bestmove ..." line held back after an infinite search
  return self
end

function Uci:send(text) self.write(text) end

local function split(line)
  local t = {}
  for tok in line:gmatch("%S+") do t[#t + 1] = tok end
  return t
end

function Uci:flush_pending()
  if self.pending_best then
    self:send(self.pending_best)
    self.pending_best = nil
  end
end

function Uci:cmd_uci()
  self:send(string.format("id name %s %s", config.engine.name, config.engine.version))
  self:send("id author " .. config.engine.author)
  for _, o in ipairs(OPTIONS) do
    if o.type == "spin" then
      self:send(string.format("option name %s type spin default %d min %d max %d", o.name, o.default, o.min, o.max))
    elseif o.type == "check" then
      self:send(string.format("option name %s type check default %s", o.name, tostring(o.default)))
    elseif o.type == "string" then
      self:send(string.format("option name %s type string default %s", o.name, o.default))
    else
      self:send(string.format("option name %s type %s", o.name, o.type))
    end
  end
  self:send("uciok")
end

function Uci:cmd_setoption(tokens)
  -- setoption name <words> [value <words>]
  local name, value, mode = {}, {}, nil
  for i = 2, #tokens do
    local t = tokens[i]
    if t == "name" and not mode then mode = "name"
    elseif t == "value" and mode == "name" then mode = "value"
    elseif mode == "name" then name[#name + 1] = t
    elseif mode == "value" then value[#value + 1] = t end
  end
  name = table.concat(name, " "):lower()
  value = table.concat(value, " ")
  local n = tonumber(value)

  if name == "hash" then
    if n then Search.set_hash(math.max(config.hash_mb_min, math.min(config.hash_mb_max, math.floor(n)))) end
  elseif name == "clear hash" then
    Search.clear_hash()
  elseif name == "move overhead" then
    if n then self.move_overhead = math.max(0, math.min(5000, math.floor(n))) end
  elseif name == "ownbook" then
    self.own_book = (value:lower() ~= "false")
  elseif name == "infinite limit" then
    if n then self.infinite_limit_s = math.max(1, math.min(3600, math.floor(n))) end
  elseif name == "book file" then
    Book.set_file(value)
  elseif name == "book depth" then
    if n then Book.set_depth(math.max(0, math.min(100, math.floor(n)))) end
  elseif name == "book variety" then
    if n then Book.set_variety(math.max(0, math.min(100, math.floor(n)))) end
  elseif name == "threads" then
    local n = tonumber(value)
    if n then Native.set_threads(math.max(1, math.min(config.threads_max or 16, math.floor(n)))) end
  elseif name == "use egtb" then
    Native.set_egtb(nil, value:lower() ~= "false")
  elseif name == "egtb path" then
    Native.set_egtb(value, nil)
  else
    self:send("info string unknown option: " .. name)
  end
end

function Uci:cmd_position(tokens)
  local i = 2
  local pos
  if tokens[i] == "startpos" then
    pos = FEN.parse(C.STARTPOS_FEN)
    i = i + 1
  elseif tokens[i] == "fen" then
    local parts = {}
    i = i + 1
    while i <= #tokens and tokens[i] ~= "moves" do
      parts[#parts + 1] = tokens[i]
      i = i + 1
    end
    local p, e = FEN.parse(table.concat(parts, " "))
    if not p then
      self:send("info string invalid FEN: " .. tostring(e))
      return
    end
    pos = p
  else
    self:send("info string position: expected 'startpos' or 'fen'")
    return
  end

  if tokens[i] == "moves" then
    for j = i + 1, #tokens do
      local m, e = Notation.parse_uci(pos, tokens[j])
      if not m then
        self:send("info string illegal move in position command: " .. tokens[j])
        break
      end
      Position.make(pos, m)
    end
  end
  self.pos = pos
end

--- Parse "go" parameters into a limits table.
function Uci.parse_go(tokens)
  local limits = {}
  local numeric = {
    depth = true, nodes = true, movetime = true, wtime = true, btime = true,
    winc = true, binc = true, movestogo = true, mate = true, perft = true,
  }
  local i = 2
  while i <= #tokens do
    local t = tokens[i]
    if numeric[t] then
      local v = tonumber(tokens[i + 1])
      if v then limits[t] = math.floor(v) end
      i = i + 2
    elseif t == "infinite" or t == "ponder" then
      limits.infinite = true
      i = i + 1
    elseif t == "searchmoves" then
      -- ignored: consume move tokens
      i = i + 1
      while i <= #tokens and tokens[i]:match("^[a-h][1-8][a-h][1-8][nbrq]?$") do i = i + 1 end
    else
      i = i + 1
    end
  end
  return limits
end

function Uci:cmd_go(tokens)
  self:flush_pending()
  local limits = Uci.parse_go(tokens)
  -- a bare "go" (or one with no usable limit) behaves like "go infinite"
  if not (limits.depth or limits.nodes or limits.movetime or limits.wtime
          or limits.btime or limits.infinite or limits.perft) then
    limits.infinite = true
  end

  if limits.perft then
    self:cmd_perft(limits.perft)
    return
  end

  -- opening book: for clock games and "go movetime", never for analysis
  -- searches ("go depth", "go nodes", "go infinite")
  if self.own_book and (limits.wtime or limits.btime or limits.movetime)
     and not (limits.infinite or limits.depth or limits.nodes) then
    local bm = Book.pick(self.pos)
    if bm then
      self:send("info string book move")
      self:send("bestmove " .. Move.to_uci(bm))
      return
    end
  end

  local result = Search.go(self.pos, limits, {
    info = function(line) self:send(line) end,
    move_overhead = self.move_overhead,
    infinite_limit_s = self.infinite_limit_s,
  })

  local line
  if not result.best then
    line = "bestmove 0000"
  else
    line = "bestmove " .. Move.to_uci(result.best)
    if result.ponder then line = line .. " ponder " .. Move.to_uci(result.ponder) end
  end

  if limits.infinite then
    self.pending_best = line          -- released by "stop", "quit" or EOF
  else
    self:send(line)
  end
end

function Uci:cmd_perft(depth)
  depth = tonumber(depth) or 1
  local t0 = os.clock()
  local results, total = Perft.divide(self.pos, depth)
  for _, r in ipairs(results) do self:send(string.format("%s: %d", r.move, r.nodes)) end
  local dt = os.clock() - t0
  self:send("")
  self:send(string.format("Nodes searched: %d", total))
  self:send(string.format("info string perft time %.0f ms nps %.0f", dt * 1000, dt > 0 and total / dt or 0))
end

function Uci:cmd_display()
  self:send(self.pos:to_string())
  self:send("")
  self:send("Fen: " .. FEN.generate(self.pos))
  self:send(string.format("Key: %016x", self.pos.hash))
  self:send("Eval (side to move): " .. Eval.evaluate(self.pos))
end

--- Handle one input line. Returns false when the engine should quit.
function Uci:handle(line)
  local tokens = split(line)
  local cmd = tokens[1]
  if not cmd then return true end

  if cmd == "quit" then
    self:flush_pending()
    return false
  elseif cmd == "stop" then
    self:flush_pending()
  elseif cmd == "uci" then
    self:cmd_uci()
  elseif cmd == "isready" then
    self:send("readyok")
  elseif cmd == "ucinewgame" then
    self:flush_pending()
    Search.clear_hash()
    self.pos = FEN.parse(C.STARTPOS_FEN)
  elseif cmd == "setoption" then
    self:cmd_setoption(tokens)
  elseif cmd == "position" then
    self:flush_pending()
    self:cmd_position(tokens)
  elseif cmd == "go" then
    self:cmd_go(tokens)
  elseif cmd == "ponderhit" then
    -- not supported: pondering searches are bounded, nothing to do
  elseif cmd == "d" or cmd == "display" then
    self:cmd_display()
  elseif cmd == "eval" then
    self:send("Eval (side to move): " .. Eval.evaluate(self.pos))
  elseif cmd == "perft" then
    self:cmd_perft(tokens[2])
  else
    self:send("info string unknown command: " .. cmd)
  end
  return true
end

--- Main loop: read lines until "quit" or end of input.
function Uci:run()
  while true do
    local line = self.read()
    if not line then
      self:flush_pending()
      break
    end
    local ok, result = pcall(self.handle, self, line)
    if not ok then
      self.err("error handling '" .. line .. "': " .. tostring(result))
      self:send("info string internal error: " .. tostring(result):gsub("\n.*", ""))
    elseif result == false then
      break
    end
  end
end

return Uci
