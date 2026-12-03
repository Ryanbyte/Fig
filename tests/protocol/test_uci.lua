local H = require("tests.helpers")
local C = require("core.constants")
local Move = require("core.move")
local FEN = require("board.fen")
local Position = require("board.position")
local Notation = require("utilities.notation")
local Uci = require("protocol.uci")
local Console = require("protocol.console")
local Search = require("search.search")
local TT = require("search.tt")
local config = require("config")

--- Run a scripted UCI session; returns the output lines and the engine object.
local function session(lines)
  local out, i = {}, 0
  local uci = Uci.new({
    read = function() i = i + 1; return lines[i] end,
    write = function(s) out[#out + 1] = s end,
    err = function() end,
  })
  uci:run()
  return out, uci
end

local function find(out, pattern)
  for _, l in ipairs(out) do if l:match(pattern) then return l end end
end

local function count(out, pattern)
  local n = 0
  for _, l in ipairs(out) do if l:match(pattern) then n = n + 1 end end
  return n
end

return function(T)
  T.test("uci handshake lists id and options", function()
    local out = session({ "uci", "quit" })
    T.ok(find(out, "^id name Fig"))
    T.ok(find(out, "^id author"))
    T.ok(find(out, "^option name Hash type spin default %d+ min %d+ max %d+"))
    T.ok(find(out, "^option name Clear Hash type button"))
    T.ok(find(out, "^option name Move Overhead type spin"))
    T.ok(find(out, "^option name Infinite Limit type spin"))
    T.eq(out[#out], "uciok")
  end)

  T.test("isready and unknown commands", function()
    local out = session({ "isready", "blah blah", "", "quit" })
    T.ok(find(out, "^readyok$"))
    T.ok(find(out, "^info string unknown command: blah"))
  end)

  T.test("position + go returns a legal bestmove", function()
    local out = session({ "ucinewgame", "position startpos moves e2e4 e7e5 g1f3", "go depth 3", "quit" })
    local line = find(out, "^bestmove ")
    T.ok(line, "no bestmove")
    local mv = line:match("^bestmove (%S+)")
    local pos = H.pos("rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq - 1 2")
    T.ok(Notation.parse_uci(pos, mv), "illegal bestmove " .. mv)
  end)

  T.test("position fen with moves", function()
    local out = session({
      "position fen 6k1/5ppp/8/8/8/8/8/R3K3 w - - 0 1 moves e1e2",
      "d", "quit" })
    T.ok(find(out, "^Fen: 6k1/5ppp/8/8/8/8/4K3/R7 b %- %- 1 1$"), table.concat(out, "\n"))
  end)

  T.test("finds mate in one and reports it", function()
    local out = session({ "position fen 6k1/5ppp/8/8/8/8/8/R3K3 w - - 0 1", "go depth 3", "quit" })
    T.ok(find(out, "score mate 1"))
    T.ok(find(out, "^bestmove a1a8"))
  end)

  T.test("invalid FEN and illegal moves are reported, state kept", function()
    local out = session({
      "position fen not a fen",
      "position startpos moves e2e4 e2e4",
      "d", "quit" })
    T.ok(find(out, "^info string invalid FEN"))
    T.ok(find(out, "^info string illegal move in position command: e2e4"))
    -- the legal first move was applied before the illegal one stopped parsing
    T.ok(find(out, "^Fen: rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1$"))
  end)

  T.test("go with no legal move answers bestmove 0000", function()
    local out = session({ "position fen R6k/6pp/8/8/8/8/8/K7 b - - 0 1", "go depth 2", "quit" })
    T.ok(find(out, "^bestmove 0000$"))
  end)

  T.test("go movetime and clock-based searches return promptly", function()
    local t0 = os.clock()
    local out = session({
      "position startpos", "go movetime 100",
      "go wtime 2000 btime 2000 winc 0 binc 0", "quit" })
    T.eq(count(out, "^bestmove "), 2)
    T.ok(os.clock() - t0 < 1.5, "took too long")
  end)

  T.test("go infinite holds bestmove until stop", function()
    local out, uci = session({
      "setoption name Infinite Limit value 1",
      "position startpos", "go infinite", "isready", "stop", "quit" })
    local idx_best, idx_ready
    for i, l in ipairs(out) do
      if l:match("^bestmove") then idx_best = i end
      if l == "readyok" then idx_ready = i end
    end
    T.ok(idx_best and idx_ready)
    T.ok(idx_ready < idx_best, "bestmove must wait for stop")
    T.eq(uci.pending_best, nil)
  end)

  T.test("pending bestmove is released on quit and on EOF", function()
    local out = session({ "setoption name Infinite Limit value 1", "go infinite", "quit" })
    T.eq(count(out, "^bestmove "), 1)
    out = session({ "setoption name Infinite Limit value 1", "go infinite" })   -- EOF
    T.eq(count(out, "^bestmove "), 1)
  end)

  T.test("go perft and perft command", function()
    local out = session({ "position startpos", "go perft 3", "perft 2", "quit" })
    T.ok(find(out, "^Nodes searched: 8902$"))
    T.ok(find(out, "^Nodes searched: 400$"))
    T.ok(find(out, "^e2e4: 20$"))
  end)

  T.test("setoption Hash resizes the table; Clear Hash and others accepted", function()
    local out = session({
      "setoption name Hash value 2",
      "setoption name Clear Hash",
      "setoption name Move Overhead value 100",
      "setoption name Nonexistent value 1",
      "quit" })
    T.eq(TT.size(), TT.slots_for_mb(2))
    T.ok(find(out, "^info string unknown option: nonexistent"))
    Search.set_hash(config.hash_mb)       -- restore the default for other tests
    T.eq(TT.size(), TT.slots_for_mb(config.hash_mb))
  end)

  T.test("setoption parses multi-word names and clamps values", function()
    local _, uci = session({ "setoption name Move Overhead value 999999", "setoption name Infinite Limit value 0", "quit" })
    T.eq(uci.move_overhead, 5000)
    T.eq(uci.infinite_limit_s, 1)
  end)

  T.test("ucinewgame resets the position", function()
    local out = session({ "position startpos moves e2e4", "ucinewgame", "d", "quit" })
    T.ok(find(out, "^Fen: " .. C.STARTPOS_FEN:gsub("%-", "%%-") .. "$"))
  end)

  T.test("parse_go reads all parameters", function()
    local l = Uci.parse_go({ "go", "wtime", "1000", "btime", "2000", "winc", "5", "binc", "6",
      "movestogo", "20", "depth", "7", "nodes", "999", "movetime", "50", "infinite" })
    T.eq(l.wtime, 1000); T.eq(l.btime, 2000); T.eq(l.winc, 5); T.eq(l.binc, 6)
    T.eq(l.movestogo, 20); T.eq(l.depth, 7); T.eq(l.nodes, 999); T.eq(l.movetime, 50)
    T.eq(l.infinite, true)
    l = Uci.parse_go({ "go", "searchmoves", "e2e4", "d2d4", "depth", "3" })
    T.eq(l.depth, 3)
  end)

  T.test("engine survives garbage input", function()
    local out = session({ "setoption name Infinite Limit value 1", "go depth", "position", "position fen",
      "setoption", "setoption name", "perft x", "quit" })
    T.ok(#out > 0)
  end)

  T.test("end-to-end: real engine process over a pipe", function()
    local tmp = os.tmpname()
    local f = assert(io.open(tmp, "w"))
    f:write("uci\nisready\nposition startpos moves e2e4 e7e5\ngo depth 3\nquit\n")
    f:close()
    local cmd = string.format('lua5.4 "%smain.lua" < "%s" 2>/dev/null', T.root, tmp)
    local p = io.popen(cmd)
    if not p then os.remove(tmp); T.skip("io.popen unavailable") end
    local text = p:read("a")
    p:close()
    os.remove(tmp)
    T.ok(text:find("uciok", 1, true), "no uciok in: " .. text)
    T.ok(text:find("readyok", 1, true))
    T.ok(text:match("bestmove %S+"), "no bestmove in: " .. text)
  end)

  -- console mode -----------------------------------------------------------
  T.test("console: play a move, engine replies, undo, new, quit", function()
    local inputs = { "e4", "zzz", "undo", "new", "quit" }
    local i, out = 0, {}
    Console.run({
      read = function() i = i + 1; return inputs[i] end,
      write = function(s) out[#out + 1] = s end,
      depth = 2,
    })
    local text = table.concat(out, "\n")
    T.ok(text:find("Engine plays", 1, true), "engine did not reply")
    T.ok(text:find("Illegal or unrecognised move: zzz", 1, true))
  end)

  T.test("console: engine moves first when it has White; game over is reported", function()
    local inputs = { "quit" }
    local i, out = 0, {}
    Console.run({
      read = function() i = i + 1; return inputs[i] end,
      write = function(s) out[#out + 1] = s end,
      engine_white = true, depth = 2,
    })
    T.ok(table.concat(out, "\n"):find("Engine plays", 1, true))
    -- a mated position ends immediately
    i, out = 0, {}
    Console.run({
      read = function() i = i + 1; return ({ "quit" })[i] end,
      write = function(s) out[#out + 1] = s end,
      fen = "R6k/6pp/8/8/8/8/8/K7 b - - 0 1", depth = 2,
    })
    T.ok(table.concat(out, "\n"):find("checkmate", 1, true))
  end)
end
