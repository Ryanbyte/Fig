--- Fig entry point.
--
--   lua5.4 main.lua                    UCI engine on stdin/stdout
--   lua5.4 main.lua --play [options]   play against the engine in the console
--   lua5.4 main.lua --perft N [fen]    perft with divide
--   lua5.4 main.lua --bench [depth]    fixed-depth benchmark
--   lua5.4 main.lua --version | --help
--
-- --play options: --black (you play Black), --fen "<fen>", --time <ms>, --depth <n>

local script = (arg and arg[0]) or "main.lua"
local root = script:match("^(.*[/\\])[^/\\]*$") or "./"
package.path = root .. "src/?.lua;" .. root .. "?.lua;" .. package.path

local config = require("config")

local function usage()
  io.stdout:write([[
Fig ]] .. config.engine.version .. [[ - a chess engine in Lua with a C search core

  lua5.4 main.lua                    run as a UCI engine (stdin/stdout)
  lua5.4 main.lua --play [options]   play in the console
        --black        you play Black (engine moves first)
        --fen "<fen>"  start from a position
        --time <ms>    engine thinking time per move (default 2000)
        --depth <n>    fixed search depth instead of time
  lua5.4 main.lua --perft N [fen]    perft divide to depth N
  lua5.4 main.lua --bench [depth]    fixed-depth benchmark
  lua5.4 main.lua --version
]])
end

local function run_uci()
  local Uci = require("protocol.uci")
  io.stdout:setvbuf("line")
  local uci = Uci.new({
    read = function() return io.read("l") end,
    write = function(s) io.stdout:write(s, "\n"); io.stdout:flush() end,
    err = function(s) io.stderr:write(s, "\n") end,
  })
  uci:run()
end

local function run_play(args)
  local opts = {
    read = function() return io.read("l") end,
    write = function(s) io.stdout:write(s, "\n"); io.stdout:flush() end,
    engine_white = false,
  }
  local i = 2
  while i <= #args do
    local a = args[i]
    if a == "--black" then opts.engine_white = true
    elseif a == "--fen" then i = i + 1; opts.fen = args[i]
    elseif a == "--time" then i = i + 1; opts.movetime_ms = tonumber(args[i])
    elseif a == "--depth" then i = i + 1; opts.depth = tonumber(args[i])
    else io.stderr:write("unknown option " .. a .. "\n"); os.exit(2) end
    i = i + 1
  end
  require("protocol.console").run(opts)
end

local function run_perft(args)
  local depth = tonumber(args[2])
  if not depth then usage(); os.exit(2) end
  local FEN = require("board.fen")
  local Perft = require("movegen.perft")
  local fen = args[3] or require("core.constants").STARTPOS_FEN
  local pos, err = FEN.parse(fen)
  if not pos then io.stderr:write("invalid FEN: " .. tostring(err) .. "\n"); os.exit(1) end
  local t0 = os.clock()
  local res, total = Perft.divide(pos, depth)
  for _, r in ipairs(res) do print(r.move .. ": " .. r.nodes) end
  local dt = os.clock() - t0
  print("\nNodes searched: " .. total)
  io.stderr:write(string.format("%.2fs, %.0f nps\n", dt, dt > 0 and total / dt or 0))
end

local mode = arg[1]
if mode == nil then run_uci()
elseif mode == "--play" then run_play(arg)
elseif mode == "--perft" then run_perft(arg)
elseif mode == "--bench" then
  local ok, bench = pcall(require, "benchmarks.bench")
  if not ok then io.stderr:write("benchmark module not available: " .. tostring(bench) .. "\n"); os.exit(1) end
  bench.run(tonumber(arg[2]))
elseif mode == "--version" then print(config.engine.name .. " " .. config.engine.version)
elseif mode == "--help" or mode == "-h" then usage()
else usage(); os.exit(2) end
