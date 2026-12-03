--- Endgame tablebases (src/native/egtb.c, data/egtb/*.fgtb).

local H = require("tests.helpers")
local Native = require("search.native")
local Search = require("search.search")
local Move = require("core.move")
local Position = require("board.position")

local function probe(fen)
  return Native.get().tb_probe(H.pos(fen))
end

local function have(name)
  local f = io.open(Native.default_egtb_path() .. "/" .. name .. ".fgtb", "rb")
  if f then f:close(); return true end
  return false
end

return function(T)
  T.test("egtb: KQK mate in one and KQK stalemate trap are exact", function()
    if not have("KQK") then T.skip("KQK table missing") end
    local r, d = probe("k7/8/1K6/8/8/8/7Q/8 w - - 0 1")
    T.eq(r, "win"); T.eq(d, 1)
    r, d = probe("k7/8/1K6/8/8/8/8/7Q b - - 0 1")    -- Qh1+ already given? no: black to move, not mated
    T.ok(r == "loss" or r == "draw")
    r, d = probe("k7/2Q5/1K6/8/8/8/8/8 b - - 0 1")   -- stalemate
    T.eq(r, "draw")
  end)

  T.test("egtb: KRK win is found and within the 31-ply KRK maximum", function()
    if not have("KRK") then T.skip("KRK table missing") end
    -- the deepest KRK wins need 16 moves = 31 plies; probe a position from that class
    local r, d = probe("8/8/8/8/8/8/1k6/R6K w - - 0 1")
    T.eq(r, "win")
    T.ok(d >= 1 and d <= 31, "dtm " .. tostring(d))
  end)

  T.test("egtb: colour-flipped positions give the same result", function()
    if not have("KRKP") then T.skip("KRKP table missing") end
    local pairs_ = {
      { "8/8/8/8/2k5/8/2p5/K6R w - - 0 1", "k6r/2P5/8/2K5/8/8/8/8 b - - 0 1" },
      { "8/4k3/8/3PK3/8/8/8/8 b - - 0 1", "8/8/8/8/3kp3/8/4K3/8 w - - 0 1" },
    }
    for _, p in ipairs(pairs_) do
      local r1, d1 = probe(p[1])
      local r2, d2 = probe(p[2])
      T.ok(r1 ~= nil, "no result for " .. p[1])
      T.eq(r1, r2, p[1])
      T.eq(d1, d2, p[1])
    end
  end)

  T.test("egtb: KPK defence, only Ke8 draws (tablebase agrees)", function()
    if not have("KPK") then T.skip("KPK table missing") end
    T.eq((probe("8/4k3/4P3/3K4/8/8/8/8 b - - 0 1")), "draw")
    T.eq((probe("4k3/8/4P3/3K4/8/8/8/8 w - - 0 1")), "draw")
    T.eq((probe("5k2/8/4P3/3K4/8/8/8/8 w - - 0 1")), "win")
  end)

  T.test("egtb: search plays the fastest tablebase win and reports the mate", function()
    if not have("KQKR") then T.skip("KQKR table missing") end
    local fen = "8/8/8/4k3/8/8/2r5/K2Q4 w - - 0 1"
    local r0, d0 = probe(fen)
    Search.clear_hash()
    local res = Search.go(H.pos(fen), { depth = 3 })
    T.ok(res.best ~= nil)
    if r0 == "win" then
      T.eq(Search.score_text(res.score), "mate " .. ((d0 + 1) // 2))
      -- the chosen move must keep the win with distance d0 - 1
      local pos = H.pos(fen)
      Position.make(pos, res.best)
      local r1, d1 = Native.get().tb_probe(pos)
      T.eq(r1, "loss"); T.eq(d1, d0 - 1)
    end
  end)

  T.test("egtb: following the tables converts KBNK in exactly the stored distance", function()
    if not have("KBNK") then T.skip("KBNK table missing") end
    local pos = H.pos("8/8/8/4k3/8/8/8/KBN5 w - - 0 1")
    local r, d = Native.get().tb_probe(pos)
    T.eq(r, "win")
    local plies = 0
    while plies < 200 do
      local res = Search.go(pos, { depth = 1 })
      if not res.best then break end
      Position.make(pos, res.best)
      plies = plies + 1
    end
    T.eq(plies, d, "mate took " .. plies .. " plies, table said " .. d)
    T.ok(pos:in_check())
  end)

  T.test("egtb: random won positions are converted in exactly the table's distance", function()
    local FEN = require("board.fen")
    local seed = 99
    local function rnd(n) seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 16) % n + 1 end  -- high bits: the low bits of this LCG cycle quickly
    local sets = { { "KQKR", "K", "Q", "k", "r" }, { "KRKP", "K", "R", "k", "p" }, { "KPK", "K", "P", "k" } }
    local converted = 0
    for _, set in ipairs(sets) do
      if have(set[1]) then
        local tries = 0
        while tries < 200 and converted < 30 do
          tries = tries + 1
          local board, ok = {}, true
          for i = 2, #set do
            local sq
            repeat sq = rnd(64) - 1 until not board[sq]
            local piece = set[i]
            if (piece == "P" or piece == "p") and (sq < 8 or sq >= 56) then ok = false end
            board[sq] = piece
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
            local pos = FEN.parse(table.concat(rows, "/") .. " w - - 0 1")
            if pos and not pos:is_attacked(pos.ksq[2], 0) then
              local res, d = Native.get().tb_probe(pos)
              if res == "win" and d <= 60 then
                local plies = 0
                while plies < 130 do
                  local r = Search.go(pos, { depth = 1 })
                  if not r.best then break end
                  Position.make(pos, r.best)
                  plies = plies + 1
                end
                T.eq(plies, d, set[1] .. " conversion length")
                converted = converted + 1
              end
            end
          end
        end
      end
    end
    if converted == 0 then T.skip("no tables") end
  end)

  T.test("egtb: 'Use EGTB false' and a missing path fall back to search", function()
    if not have("KQK") then T.skip("KQK table missing") end
    local fen = "8/8/8/4k3/8/8/8/K2Q4 w - - 0 1"
    Native.set_egtb(nil, false)
    local r = Search.go(H.pos(fen), { depth = 2 })
    T.ok(r.nodes > 30, "searched without tables")
    Native.set_egtb("/nonexistent", true)
    r = Search.go(H.pos(fen), { depth = 2 })
    T.ok(r.best ~= nil)
    Native.set_egtb("<default>", true)
    r = Search.go(H.pos(fen), { depth = 2 })
    T.ok(r.score > 30000, "tablebase mate score expected, got " .. r.score)
  end)
end
