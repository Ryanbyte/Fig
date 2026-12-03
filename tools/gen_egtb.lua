--- Generate and verify the endgame tablebases (data/egtb/*.fgtb).
--
--   lua5.4 tools/gen_egtb.lua [--dir data/egtb] [--force] [--only NAME[,NAME]]
--   lua5.4 tools/gen_egtb.lua --verify [--only NAME]
--
-- Generation runs in the C core (src/native/egtb.c), in dependency order:
-- every table needs the smaller tables that captures and promotions lead to.
-- It is resumable: tables whose file already exists are skipped (unless
-- --force), and are loaded from disk when a later table needs them.
-- --verify re-checks every stored position against its successors (a won
-- position must have a move into a position lost for the opponent with
-- distance-to-mate one less, a lost position may only have moves into wins,
-- ...) and prints win/draw/loss counts and the longest mates.

local script = (arg and arg[0]) or "tools/gen_egtb.lua"
local here = script:match("^(.*[/\\])tools[/\\][^/\\]*$") or "./"
package.path = here .. "src/?.lua;" .. here .. "?.lua;" .. package.path

local opt = { dir = here .. "data/egtb", force = false, verify = false, only = nil }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--force" then opt.force = true
    elseif a == "--verify" then opt.verify = true
    elseif a == "--dir" then i = i + 1; opt.dir = arg[i]
    elseif a == "--only" then i = i + 1; opt.only = {}; for n in arg[i]:gmatch("[^,]+") do opt.only[n] = true end
    else io.stderr:write("unknown option " .. a .. "\n"); os.exit(2) end
    i = i + 1
  end
end

local Native = require("search.native")
local core = Native.get()
os.execute(string.format('mkdir -p "%s"', opt.dir))
core.tb_config(opt.dir, true)

local function exists(path)
  local f = io.open(path, "rb")
  if f then f:close(); return true end
  return false
end

local total = 0
for _, name in ipairs(core.tb_names()) do
  if opt.only and not opt.only[name] then goto continue end
  local path = opt.dir .. "/" .. name .. ".fgtb"
  if opt.verify then
    local t0 = os.clock()
    local st = core.tb_verify(name)
    if not st then
      print(string.format("%-5s missing or cannot be verified", name))
    else
      print(string.format("%-5s %9d positions  wins %9d  draws %9d  losses %9d  longest win %3d plies  longest loss %3d plies  errors %d  (%.1fs)",
        name, st.positions, st.wins, st.draws, st.losses, st.max_win, st.max_loss, st.errors, os.clock() - t0))
    end
  elseif exists(path) and not opt.force then
    local f = io.open(path, "rb"); local size = f:seek("end"); f:close()
    total = total + size
    print(string.format("%-5s exists (%d bytes)", name, size))
  else
    local t0 = os.clock()
    io.stdout:write(string.format("%-5s generating ... ", name)); io.stdout:flush()
    local ok, size, maxd = core.tb_generate(name, opt.dir)
    if not ok then print("FAILED: " .. tostring(size)); os.exit(1) end
    total = total + size
    print(string.format("%d bytes, longest mate %d plies, %.1fs", size, maxd, os.clock() - t0))
  end
  ::continue::
end
if not opt.verify then print(string.format("total %d bytes (%.1f MB)", total, total / 1048576)) end
