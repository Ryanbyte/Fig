--- Opening book (data/book.bin, built by tools/build_book.lua from the
-- hand-written sources in data/book_src/).
--
--   Book.pick(pos) -> move | nil      choose a book move for the position
--   Book.moves(pos) -> { {move=, weight=}, ... } | nil   all book moves (GUI, tests)
--   Book.size() -> number of distinct book positions
--   Book.set_file(path) / Book.set_depth(plies) / Book.set_variety(0..100)
--
-- The file is loaded lazily on first use and kept as one Lua string; lookups
-- binary-search the sorted 14-byte records with string.unpack, so no Lua table
-- is created per entry. A missing or damaged file just means "no book".
--
-- Weights are hand-set priorities (30 preferred, 10 normal, 4 occasional,
-- 0 = known but never played). Variety 0 always plays the highest weight;
-- variety 100 picks proportionally to the weights; in between the weights are
-- raised to a power that grows as variety falls. Every chosen move is checked
-- against the legal moves, so the book can never produce an illegal move.
--
-- The UCI front end consults the book only for clock games and "go movetime"
-- when OwnBook is on; "go depth", "go nodes" and "go infinite" (analysis)
-- never use it.

local config = require("config")
local Notation = require("utilities.notation")

local Book = {}

local REC = 14
local data, count = nil, 0
local loaded = false
local file_path = nil
local max_depth = config.book_depth or 16
local variety = config.book_variety or 25

local function default_path()
  local p = package.searchpath("search.book", package.path) or ""
  local root = p:match("^(.*)[/\\]src[/\\]search[/\\]book%.lua$") or "."
  return root .. "/data/book.bin"
end

local function load()
  if loaded then return data ~= nil end
  loaded = true
  data, count = nil, 0
  local path = file_path or config.book_file or default_path()
  local f = io.open(path, "rb")
  if not f then return false end
  local s = f:read("a")
  f:close()
  if #s < 12 or s:sub(1, 4) ~= "FGBK" then return false end
  local version, n = string.unpack("<I4I4", s, 5)
  if version ~= 1 or #s ~= 12 + REC * n then return false end
  data, count = s, n
  return true
end

local function hash_at(i) return (string.unpack("<i8", data, 13 + (i - 1) * REC)) end

--- First record index with hash >= h (1-based), or count + 1.
local function lower_bound(h)
  local lo, hi = 1, count + 1
  while lo < hi do
    local mid = (lo + hi) // 2
    if hash_at(mid) < h then lo = mid + 1 else hi = mid end
  end
  return lo
end

--- All book moves for `pos` (weight order, highest first), or nil.
function Book.moves(pos)
  if not load() then return nil end
  local i = lower_bound(pos.hash)
  local out
  while i <= count do
    local h, m, w = string.unpack("<i8I4I2", data, 13 + (i - 1) * REC)
    if h ~= pos.hash then break end
    out = out or {}
    out[#out + 1] = { move = m, weight = w }
    i = i + 1
  end
  if not out then return nil end
  -- keep only legal moves (protects against hash collisions)
  local legal = {}
  for _, m in ipairs(Notation.legal_moves(pos)) do legal[m] = true end
  local res = {}
  for _, e in ipairs(out) do if legal[e.move] then res[#res + 1] = e end end
  return #res > 0 and res or nil
end

--- Raw records for `pos` (no legality filter; used by the tests).
function Book.records(pos)
  if not load() then return {} end
  local i = lower_bound(pos.hash)
  local out = {}
  while i <= count do
    local h, m, w = string.unpack("<i8I4I2", data, 13 + (i - 1) * REC)
    if h ~= pos.hash then break end
    out[#out + 1] = { move = m, weight = w }
    i = i + 1
  end
  return out
end

--- Game ply of a position (0 at the start position).
local function game_ply(pos) return (pos.full - 1) * 2 + pos.side end

--- Choose a book move for `pos`, or nil.
function Book.pick(pos)
  if game_ply(pos) >= max_depth then return nil end
  local list = Book.moves(pos)
  if not list then return nil end
  local best = list[1]
  if best.weight == 0 then return nil end
  if variety <= 0 then return best.move end
  local expo = 1 + 3 * (100 - variety) / 100
  local total = 0
  for _, e in ipairs(list) do if e.weight > 0 then total = total + e.weight ^ expo end end
  local r = math.random() * total
  for _, e in ipairs(list) do
    if e.weight > 0 then
      r = r - e.weight ^ expo
      if r <= 0 then return e.move end
    end
  end
  return best.move
end

--- Number of distinct positions in the book.
function Book.size()
  if not load() then return 0 end
  local n, last = 0, nil
  for i = 1, count do
    local h = hash_at(i)
    if h ~= last then n = n + 1; last = h end
  end
  return n
end

--- Number of records (position, move) in the book.
function Book.entries() return load() and count or 0 end

function Book.set_file(path)
  file_path = (path ~= nil and path ~= "" and path ~= "<default>") and path or nil
  loaded = false
end
function Book.set_depth(plies) max_depth = plies end
function Book.set_variety(v) variety = v end
function Book.get_settings() return { depth = max_depth, variety = variety, file = file_path or default_path() } end

return Book
