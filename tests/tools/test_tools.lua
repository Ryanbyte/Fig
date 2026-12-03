--- Tests for the measurement tools' data: the match opening suite
-- (tools/openings.txt) and the tactical suite (tools/tactics_suite.lua).

local FEN = require("board.fen")
local Position = require("board.position")
local Notation = require("utilities.notation")
local Eval = require("evaluation.eval")
local Search = require("search.search")
local C = require("core.constants")

local function load_tactics(root)
  _G.TACTICS_LIBRARY = true
  _G.TACTICS_ROOT = root
  local ok, Tactics = pcall(dofile, root .. "tools/tactics.lua")
  _G.TACTICS_LIBRARY = nil
  _G.TACTICS_ROOT = nil
  assert(ok, Tactics)
  return Tactics
end

return function(T)
  T.test("match opening suite: at least 100 openings, every move legal", function()
    local f = assert(io.open(T.root .. "tools/openings.txt", "r"))
    local count = 0
    local ln = 0
    for line in f:lines() do
      ln = ln + 1
      if not line:match("^%s*#") and line:match("%S") then
        local moves = line:match("^([^|]*)")
        local pos = FEN.parse(C.STARTPOS_FEN)
        for san in moves:gmatch("%S+") do
          local m = Notation.parse_san(pos, san)
          T.ok(m, string.format("openings.txt line %d: illegal move %s", ln, san))
          Position.make(pos, m)
        end
        count = count + 1
      end
    end
    f:close()
    T.ok(count >= 100, "only " .. count .. " openings")
  end)

  T.test("tactical suite: at least 100 legal positions with legal solutions", function()
    local Tactics = load_tactics(T.root)
    local list, errors = Tactics.load()
    T.eq(#errors, 0, "suite errors: " .. table.concat(errors, "; "))
    T.ok(#list >= 100, "only " .. #list .. " positions")
    local ids = {}
    for _, e in ipairs(list) do
      T.ok(not ids[e.id], "duplicate id " .. e.id)
      ids[e.id] = true
      T.ok(#e.bm >= 1, e.id .. " has no solution")
    end
  end)

  T.test("tactical suite: mirrored twins evaluate like their originals", function()
    local Tactics = load_tactics(T.root)
    local list = Tactics.load()
    local by_id = {}
    for _, e in ipairs(list) do by_id[e.id] = e end
    local checked = 0
    for _, e in ipairs(list) do
      local src = e.id:match("^(.-)b$")
      if src and by_id[src] then
        T.eq(Eval.evaluate(FEN.parse(e.fen)), Eval.evaluate(FEN.parse(by_id[src].fen)),
          "evaluation differs between " .. src .. " and its mirror")
        checked = checked + 1
      end
    end
    T.ok(checked >= 30, "only " .. checked .. " mirrored pairs")
  end)

  T.test("tactical suite: every mate in 1 is found at depth 2", function()
    local Tactics = load_tactics(T.root)
    for _, e in ipairs(Tactics.load()) do
      if e.id:match("^M1") then
        local pos = FEN.parse(e.fen)
        Search.clear_hash()
        local r = Search.go(pos, { depth = 2 })
        local ok = false
        for _, m in ipairs(e.bm) do if m == r.best then ok = true end end
        T.ok(ok, e.id .. ": engine played " .. Notation.to_san(pos, r.best))
      end
    end
  end)
end
