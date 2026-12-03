--- Loader for the C search core (src/native/fig_core.c).
--
--   Native.get() -> core module (built and initialised on first use)
--
-- The core is compiled automatically: on first use (and whenever the C source
-- changes) this module runs the system C compiler and writes
--   src/native/build/fig_core.so   (macOS: .so as well, a loadable bundle)
--   src/native/build/fig_core.stamp  checksum of the sources it was built from
-- Compiler: $CC if set, otherwise the first of cc, gcc, clang that works.
-- Compiler output goes to src/native/build/build.log, never to stdout (stdout
-- is the UCI channel). Building takes a second or two and happens once.
--
-- The module needs no Lua headers and is not linked against liblua: it uses a
-- subset of the C API that is identical in Lua 5.3 and 5.4 (see
-- src/native/lua_min.h), and the symbols come from the running interpreter.
-- One build therefore works with both versions.
--
-- Loading is lazy, so "uci" / "isready" never wait for a build.
--
-- Initialisation passes everything the C side needs from Lua: config.search
-- and config.eval values, the material + piece-square tables and the Zobrist
-- keys. Config overrides made before the first use (tools/match.lua --seta) are
-- therefore honoured. Every load creates an independent engine instance.

local config = require("config")
local C = require("core.constants")
local Z = require("hashing.zobrist")
local PST = require("evaluation.pst")

local Native = {}

local core            -- the loaded module (nil until first use)
local hash_mb = config.hash_mb
local threads                       -- nil until set: config.threads
local egtb_path, use_egtb      -- set from config on first use, changed by UCI options

-- paths ------------------------------------------------------------------------
-- Resolved once, when this module is loaded: package.path may point somewhere
-- else by the time the core is first used (tools/match.lua loads two engine
-- roots one after the other, and each loads its core lazily).
local SRC_DIR
do
  local p = package.searchpath("search.native", package.path)
  if not p then error("search.native: cannot locate myself on package.path") end
  SRC_DIR = (p:match("^(.*)[/\\]search[/\\]native%.lua$")) or "."
end
local function src_dir() return SRC_DIR end

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("a")
  f:close()
  return s
end

-- FNV-1a (32 bit) over a string, to detect source changes
local function checksum(s, h)
  h = h or 2166136261
  for i = 1, #s, 4096 do
    local chunk = { s:byte(i, math.min(i + 4095, #s)) }
    for j = 1, #chunk do
      h = ((h ~ chunk[j]) * 16777619) & 0xffffffff
    end
  end
  return h
end

local is_windows = package.config:sub(1, 1) == "\\"

local function shell_ok(cmd)
  local ok = os.execute(cmd)
  return ok == true or ok == 0
end

local function is_macos()
  if is_windows then return false end
  return shell_ok("uname -s 2>/dev/null | grep Darwin >/dev/null 2>&1")
end

--- Compile the core if needed; returns the path of the loadable module.
function Native.build(force)
  local dir = src_dir()
  local src = dir .. "/native/fig_core.c"
  local hdr = dir .. "/native/lua_min.h"
  local tbsrc = dir .. "/native/egtb.c"          -- #included by fig_core.c
  local out_dir = dir .. "/native/build"
  local out = out_dir .. "/fig_core.so"
  local stamp_path = out_dir .. "/fig_core.stamp"
  local log = out_dir .. "/build.log"

  local s_src, s_hdr, s_tb = read_file(src), read_file(hdr), read_file(tbsrc)
  if not s_src or not s_hdr or not s_tb then error("fig: C source not found at " .. src) end
  -- -pthread for the parallel search (Threads option); if a compiler cannot
  -- build with it, the core is built without threads (Threads stays 1)
  local flags_mac = "-O2 -fPIC -pthread -bundle -undefined dynamic_lookup"
  local flags_unix = "-O2 -fPIC -pthread -shared"
  local flags = is_macos() and flags_mac or flags_unix
  local want = string.format("%08x", checksum(flags, checksum(s_tb, checksum(s_hdr, checksum(s_src)))))

  if not force and read_file(stamp_path) == want and read_file(out) then return out end

  if is_windows then
    error("fig: automatic build of the C core is not supported on Windows; " ..
      "build src/native/fig_core.c into " .. out .. " manually (it must link against your Lua DLL)")
  end
  shell_ok(string.format('mkdir -p "%s"', out_dir))
  io.stderr:write("fig: building the C search core (one time)...\n")

  local compilers = {}
  if os.getenv("CC") and os.getenv("CC") ~= "" then compilers[1] = os.getenv("CC") end
  for _, c in ipairs({ "cc", "gcc", "clang" }) do compilers[#compilers + 1] = c end

  -- build to a unique temporary name, then rename: concurrent builds
  -- (e.g. two match workers starting at once) never see a half-written file
  local tmp = string.format("%s.%d%s.tmp", out, os.time(), tostring({}):match("0x(%x+)") or "")
  local built = false
  for _, variant in ipairs({ flags, flags:gsub(" %-pthread", "") .. " -DFIG_NO_THREADS" }) do
    for _, cc in ipairs(compilers) do
      local cmd = string.format('%s %s -o "%s" "%s" -lm > "%s" 2>&1', cc, variant, tmp, src, log)
      if shell_ok(cmd) and read_file(tmp) then built = true; break end
    end
    if built then break end
  end
  if not built then
    os.remove(tmp)
    local msg = read_file(log) or ""
    error("fig: could not compile the C search core (tried " .. table.concat(compilers, ", ") ..
      "). A C compiler is required. Compiler output:\n" .. msg)
  end
  local ok, err = os.rename(tmp, out)
  if not ok then os.remove(tmp); error("fig: cannot install " .. out .. ": " .. tostring(err)) end
  local f = io.open(stamp_path, "wb")
  if f then f:write(want); f:close() end
  return out
end

-- parameters ---------------------------------------------------------------------
--- Flat parameter table for fig_core.init (built from the current config).
function Native.params()
  local ev, mat, sc = config.eval, config.material, config.search
  local P = {
    max_ply = config.max_ply, max_depth = config.max_depth, contempt = config.contempt,

    aspiration_window = sc.aspiration_window, aspiration_min_depth = sc.aspiration_min_depth,
    null_move = sc.null_move, null_move_min_depth = sc.null_move_min_depth,
    null_base = sc.null_base, null_div = sc.null_div,
    razoring = sc.razoring, razor_margin = sc.razor_margin,
    lmr = sc.lmr, lmr_min_depth = sc.lmr_min_depth, lmr_min_moves = sc.lmr_min_moves,
    futility = sc.futility, futility_margin = sc.futility_margin,
    reverse_futility = sc.reverse_futility, reverse_futility_margin = sc.reverse_futility_margin,
    check_extension = sc.check_extension, use_tt = sc.use_tt, delta_margin = sc.delta_margin,

    tempo = ev.tempo,
    bishop_pair_mg = ev.bishop_pair[1], bishop_pair_eg = ev.bishop_pair[2],
    doubled_mg = ev.doubled_pawn[1], doubled_eg = ev.doubled_pawn[2],
    isolated_mg = ev.isolated_pawn[1], isolated_eg = ev.isolated_pawn[2],
    backward_mg = ev.backward_pawn[1], backward_eg = ev.backward_pawn[2],
    supported_mg = ev.supported_pawn[1], supported_eg = ev.supported_pawn[2],
    phalanx_mg = ev.phalanx_pawn[1], phalanx_eg = ev.phalanx_pawn[2],
    center_atk_mg = ev.center_pawn_attack[1], center_atk_eg = ev.center_pawn_attack[2],
    passed_mg = ev.passed_pawn_mg, passed_eg = ev.passed_pawn_eg,
    blocked_factor = ev.blocked_passer_factor,
    rook_open_mg = ev.rook_open_file[1], rook_open_eg = ev.rook_open_file[2],
    rook_semi_mg = ev.rook_semi_open_file[1], rook_semi_eg = ev.rook_semi_open_file[2],
    rook_7th_mg = ev.rook_seventh[1], rook_7th_eg = ev.rook_seventh[2],
    outpost_mg = ev.knight_outpost[1], outpost_eg = ev.knight_outpost[2],
    outpost_sup_mg = ev.knight_outpost_supported[1], outpost_sup_eg = ev.knight_outpost_supported[2],
    undev_mg = ev.undeveloped_minor[1], undev_eg = ev.undeveloped_minor[2],
    mob_mg = { ev.mobility.knight[1], ev.mobility.bishop[1], ev.mobility.rook[1], ev.mobility.queen[1] },
    mob_eg = { ev.mobility.knight[2], ev.mobility.bishop[2], ev.mobility.rook[2], ev.mobility.queen[2] },
    mob_base = { ev.mobility.knight[3], ev.mobility.bishop[3], ev.mobility.rook[3], ev.mobility.queen[3] },
    shield_front = ev.shield_front, shield_second = ev.shield_second, shield_missing = ev.shield_missing,
    open_near_king = ev.open_file_near_king, semi_near_king = ev.semi_open_file_near_king,
    attack_w = { ev.attack_weight.knight, ev.attack_weight.bishop, ev.attack_weight.rook, ev.attack_weight.queen },
    attack_mult = ev.attack_count_mult,
    attack_div = ev.attack_penalty_divisor, attack_cap = ev.attack_penalty_cap,
    tp_mg = { ev.threat_by_pawn_mg[2], ev.threat_by_pawn_mg[3], ev.threat_by_pawn_mg[4], ev.threat_by_pawn_mg[5] },
    tp_eg = { ev.threat_by_pawn_eg[2], ev.threat_by_pawn_eg[3], ev.threat_by_pawn_eg[4], ev.threat_by_pawn_eg[5] },
    tm_mg = ev.threat_minor_major[1], tm_eg = ev.threat_minor_major[2],
    pkd = ev.passed_king_distance,
    noqueen_div = ev.no_queen_attack_div, drawish_margin = ev.drawish_margin,
    mop_center = ev.mop_up_center, mop_distance = ev.mop_up_distance, mop_margin = ev.mop_up_margin,
    opp_bishops = ev.opposite_bishops_scale,
    eg_val = { mat.eg.pawn, mat.eg.knight, mat.eg.bishop, mat.eg.rook, mat.eg.queen },
  }

  -- material + PST: vmg[piece][sq], black values negative (as eval.lua v1.2)
  local names = { "pawn", "knight", "bishop", "rook", "queen" }
  local vmg, veg = {}, {}
  for p = 1, 12 do vmg[p] = {}; veg[p] = {} end
  for t = 1, 6 do
    local mgv = (t <= 5) and mat.mg[names[t]] or 0
    local egv = (t <= 5) and mat.eg[names[t]] or 0
    local tmg, teg = PST.mg[t], PST.eg[t]
    for sq = 21, 98 do
      if C.IS_SQUARE[sq] then
        local f, r = sq % 10 - 1, sq // 10 - 2
        local iw = (7 - r) * 8 + f + 1
        local ib = r * 8 + f + 1
        vmg[t][sq] = mgv + tmg[iw]
        veg[t][sq] = egv + teg[iw]
        vmg[t + 6][sq] = -(mgv + tmg[ib])
        veg[t + 6][sq] = -(egv + teg[ib])
      end
    end
  end
  P.vmg, P.veg = vmg, veg

  -- Zobrist keys (castle and ep shifted to 1-based arrays)
  P.zpiece = Z.piece
  P.zside = Z.side
  P.zcastle = {}
  for mask = 0, 15 do P.zcastle[mask + 1] = Z.castle[mask] end
  P.zep = Z.ep
  return P
end

--- The core module, built and initialised on first use.
function Native.get()
  if core then return core end
  local path = Native.build()
  local open, err = package.loadlib(path, "luaopen_fig_core")
  if not open then
    -- a stale or foreign binary: rebuild once and retry
    path = Native.build(true)
    open, err = package.loadlib(path, "luaopen_fig_core")
    if not open then error("fig: cannot load the C search core " .. path .. ": " .. tostring(err)) end
  end
  local m = open()
  m.init(Native.params())
  m.set_hash(hash_mb)
  if threads == nil then threads = config.threads or 1 end
  m.set_threads(threads)
  if egtb_path == nil then egtb_path = Native.default_egtb_path() end
  if use_egtb == nil then use_egtb = config.use_egtb ~= false end
  m.tb_config(egtb_path, use_egtb)
  core = m
  return core
end

--- Project root (the directory holding src/ and data/).
function Native.root()
  return (SRC_DIR:match("^(.*)[/\\]src$")) or "."
end

--- Default tablebase directory: config.egtb_path or <root>/data/egtb.
function Native.default_egtb_path()
  if config.egtb_path and config.egtb_path ~= "" then return config.egtb_path end
  return Native.root() .. "/data/egtb"
end

--- Tablebase settings (UCI "EGTB Path" / "Use EGTB"); nil keeps the current value.
function Native.set_egtb(path, enabled)
  if path ~= nil then egtb_path = (path == "" or path == "<default>") and Native.default_egtb_path() or path end
  if enabled ~= nil then use_egtb = enabled end
  if core then core.tb_config(egtb_path or Native.default_egtb_path(), use_egtb ~= false) end
end

--- Search threads per go (UCI "Threads"); returns the number in effect
-- (always 1 if the core was built without thread support).
function Native.set_threads(n)
  threads = n
  if core then return core.set_threads(n) end
  return n
end

--- Remember / apply the hash size (MB).
function Native.set_hash(mb)
  hash_mb = mb
  if core then core.set_hash(mb) end
end

return Native
