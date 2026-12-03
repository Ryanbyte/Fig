local H = require("tests.helpers")
local C = require("core.constants")
local Move = require("core.move")
local Book = require("search.book")
local Position = require("board.position")
local Notation = require("utilities.notation")
local Uci = require("protocol.uci")

return function(T)
  T.test("book file loads and has at least 3000 positions", function()
    T.ok(Book.size() >= 3000, "only " .. Book.size() .. " positions")
  end)

  T.test("every book move reachable from the start position is legal", function()
    -- depth-first walk over all book moves (any weight); transpositions visited once
    local seen, visited, bad = {}, 0, 0
    local function walk(pos, depth)
      if seen[pos.hash] or depth > 40 then return end
      seen[pos.hash] = true
      local recs = Book.records(pos)
      if #recs == 0 then return end
      visited = visited + 1
      local legal = {}
      for _, m in ipairs(Notation.legal_moves(pos)) do legal[m] = true end
      for _, r in ipairs(recs) do
        if not legal[r.move] then bad = bad + 1
        else
          Position.make(pos, r.move)
          walk(pos, depth + 1)
          Position.unmake(pos)
        end
      end
    end
    walk(H.pos(C.STARTPOS_FEN), 0)
    T.eq(bad, 0, "illegal book moves")
    T.ok(visited >= 3000, "only " .. visited .. " book positions reachable")
  end)

  T.test("book answers the start position with legal moves; variety 0 is deterministic", function()
    local pos = H.pos(C.STARTPOS_FEN)
    for _ = 1, 30 do
      local m = Book.pick(pos)
      T.ok(m ~= nil, "no book move in the start position")
      T.ok(Position.make(pos:clone(), m), "illegal book move")
    end
    Book.set_variety(0)
    local first = Book.pick(pos)
    for _ = 1, 10 do T.eq(Book.pick(pos), first) end
    T.eq(first, Book.moves(pos)[1].move)
    Book.set_variety(require("config").book_variety)
  end)

  T.test("moves marked '?' are known but never played", function()
    -- 1.e4 e5 2.Nf3 f6? is in the book with weight 0; White's reply is known
    local pos = H.pos(C.STARTPOS_FEN)
    for _, u in ipairs({ "e2e4", "e7e5", "g1f3" }) do Position.make(pos, Notation.parse_uci(pos, u)) end
    local f6 = Notation.parse_uci(pos, "f7f6")
    local w
    for _, e in ipairs(Book.records(pos)) do if e.move == f6 then w = e.weight end end
    T.eq(w, 0)
    for _ = 1, 50 do T.neq(Book.pick(pos), f6) end
    Position.make(pos, f6)
    T.ok(Book.pick(pos) ~= nil, "the reply to 2...f6 should be in the book")
  end)

  T.test("book is silent outside known positions and beyond Book Depth", function()
    T.eq(Book.pick(H.pos("8/8/4k3/8/8/4K3/4P3/8 w - - 0 1")), nil)
    Book.set_depth(0)
    T.eq(Book.pick(H.pos(C.STARTPOS_FEN)), nil)
    Book.set_depth(require("config").book_depth)
  end)

  T.test("missing book file: no book, no error", function()
    Book.set_file("/nonexistent/book.bin")
    T.eq(Book.pick(H.pos(C.STARTPOS_FEN)), nil)
    T.eq(Book.size(), 0)
    Book.set_file(nil)
    T.ok(Book.size() > 0)
  end)

  T.test("UCI: book for clock games and movetime, never for depth/nodes/infinite", function()
    local out = {}
    local u = Uci.new({ read = function() return nil end, write = function(t) out[#out + 1] = t end })
    u:handle("position startpos")
    u:handle("go wtime 60000 btime 60000")
    local joined = table.concat(out, "\n")
    T.ok(joined:find("book move", 1, true), "clock game should use the book")
    T.ok(not joined:find("info depth", 1, true), "book move should not search")
    out = {}
    u:handle("go movetime 50")
    T.ok(table.concat(out, "\n"):find("book move", 1, true), "go movetime uses the book")
    for _, cmd in ipairs({ "go depth 2", "go nodes 500" }) do
      out = {}
      u:handle(cmd)
      joined = table.concat(out, "\n")
      T.ok(joined:find("info depth", 1, true), cmd .. " must search")
      T.ok(not joined:find("book move", 1, true), cmd .. " must not use the book")
    end
    out = {}
    u:handle("setoption name OwnBook value false")
    u:handle("go wtime 1000 btime 1000")
    T.ok(not table.concat(out, "\n"):find("book move", 1, true), "OwnBook=false must disable the book")
    u:handle("setoption name OwnBook value true")
    u:handle("setoption name Book Depth value 0")
    out = {}
    u:handle("go wtime 1000 btime 1000")
    T.ok(not table.concat(out, "\n"):find("book move", 1, true), "Book Depth 0 must disable the book")
    u:handle("setoption name Book Depth value 16")
  end)

  T.test("rare first moves and dubious replies are known but never played", function()
    -- regression: 1.h3 was once picked at the start position because the
    -- lines that teach the book to answer rare moves were unmarked
    local pos = H.pos(C.STARTPOS_FEN)
    local w = {}
    for _, r in ipairs(Book.records(pos)) do w[Move.to_uci(r.move)] = r.weight end
    for _, u in ipairs({ "a2a3", "h2h3", "a2a4", "b2b4", "f2f3", "g2g4", "g1h3", "b1a3", "h2h4", "f2f4" }) do
      T.ok(w[u] ~= nil, u .. " should stay in the book (so Black knows the reply)")
      T.eq(w[u], 0, u .. " must never be played")
    end
    local hits = { e2e4 = 0, d2d4 = 0 }
    Book.set_variety(25)
    for _ = 1, 400 do
      local m = Book.pick(pos)
      local u = m and Move.to_uci(m)
      if hits[u] then hits[u] = hits[u] + 1 end
    end
    T.ok(hits.e2e4 + hits.d2d4 >= 360, "1.e4/1.d4 should dominate at the default variety")
    Position.make(pos, Notation.parse_uci(pos, "e2e4"))
    for _, r in ipairs(Book.records(pos)) do
      local u = Move.to_uci(r.move)
      if u == "a7a6" or u == "b8a6" or u == "h7h6" or u == "a7a5" then T.eq(r.weight, 0, "1.e4 " .. u) end
    end
  end)

  T.test("UCI lists the book and tablebase options", function()
    local out = {}
    local u = Uci.new({ read = function() return nil end, write = function(t) out[#out + 1] = t end })
    u:handle("uci")
    local joined = table.concat(out, "\n")
    for _, o in ipairs({ "Book File", "Book Depth", "Book Variety", "Use EGTB", "EGTB Path" }) do
      T.ok(joined:find("option name " .. o, 1, true), o .. " not listed")
    end
  end)
end
