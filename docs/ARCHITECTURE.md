# Architecture

## Lua front end, C search core
Since v2.0 the engine has two layers:

* **Lua** (`src/` except `src/native/`): UCI and console protocol, FEN, SAN and
  UCI move parsing, the Lua position and move generator (used for parsing,
  legality of input moves, game rules and perft), the opening book, time
  allocation (`search/timeman.lua`), configuration and all tests and tools.
* **C** (`src/native/fig_core.c`): its own copy of the board, move
  generation, make/unmake, SEE, evaluation, transposition table and the whole
  PVS search. `search/search.lua`, `evaluation/eval.lua`, `search/see.lua` and
  `search/tt.lua` are thin facades with the same API as before.

`search/native.lua` builds and loads the core. The build is automatic: on
first use it compiles the C file with the system compiler into
`src/native/build/fig_core.so` and records a checksum of the sources in
`fig_core.stamp`, so it recompiles only when the C source changes. It
builds to a temporary name and renames, so concurrent processes never load a
half-written file. The module includes `lua_min.h`, which declares only the
part of the Lua C API that is identical in 5.3 and 5.4; it is not linked
against liblua (the symbols come from the host interpreter), so it needs no
Lua headers and one build loads in both versions.

Interface: `init(params)` receives a flat table built from `config.lua` (search
and evaluation parameters), the material + piece-square tables computed from
`evaluation/pst.lua`, and the Zobrist keys from `hashing/zobrist.lua`, so the two
layers hash and evaluate identically. `go(pos, limits, info)` copies the Lua
position (board, side, castling, ep, clocks, hash and the hash history for
repetitions) into the core and returns the usual result table; the Lua
position is never modified. `evaluate`, `see_ge`, `perft`, `legal_moves`,
`set_hash`, `clear_hash`, `tt_size` serve the facades and tests.

All core state is in an `Engine` struct allocated per `luaopen` call and bound
to the module's functions as an upvalue, so two engines loaded from the same
file (a self-match with different settings in `tools/match.lua`) are
independent.

The first C version is a faithful port of the v1.2 Lua engine: same move order,
pruning, table sizes and replacement rules, and Lua's arithmetic reproduced
exactly (floor division `//` via `fdiv`, `math.floor` via `floor`, never C's
truncating division). It therefore searches exactly the same trees, which the
bench signature test (`tests/search/test_native.lua`) verifies. (During
development a cross-check tool also compared legal moves, evaluation and SEE
against the pure-Lua v1.2; that tool and the old-release snapshots it needed
are not shipped.)

Speed-only changes made in C (search results unchanged):
* incremental piece lists, material + PST sums and a pawn-only Zobrist key,
  maintained by three helpers (`pl_add`, `pl_remove`, `pl_move`) that every
  board change goes through; evaluation no longer scans the board;
* a pawn-structure cache (8192 entries) keyed by the pawn key, holding the
  pawn-only terms, file statistics and the passed-pawn list. Its entries are a
  pure function of the pawn placement, so it can never be stale;
* `make_fast`: when the side to move is not in check, a non-king, non-ep move
  is legal unless the piece is pinned, which is checked with one or two ray
  walks (`LINE_DIR` table) instead of a full attack test after the move.

## Module resolution
`main.lua`, `tests/run_tests.lua` and `benchmarks/bench.lua` set
`package.path = root.."src/?.lua;"..root.."?.lua"`, so modules are required as
`core.constants`, `board.position`, `search.search`, and so on.

## Board
* 10x12 mailbox in a flat array `1..120`; `square = 21 + file + 10*rank`
  (a1 = 21, h8 = 98). Off-board cells hold 13, empty squares 0, so a ray that
  leaves the board stops on a plain table read.
* Pieces: white 1..6 (P N B R Q K), black 7..12. `PTYPE` / `PCOLOR` tables map
  a piece to its type / colour (`PCOLOR[empty] = -1`, `PCOLOR[offboard] = -2`,
  so a single comparison tests "enemy piece").
* Colours: WHITE = 0, BLACK = 1.

## Moves
One integer: `from | to<<7 | promo<<14 | flags` with `F_CAP = 1<<17`,
`F_EP = 1<<18`, `F_DBL = 1<<19`, `F_CASTLE = 1<<20` (en passant also sets
`F_CAP`). A castling move is encoded as the king move; the rook move is implied.

## Position
`Position.make(pos, m)` plays a pseudo-legal move and returns `true` if it was
legal; if it left the mover's king attacked it undoes itself and returns
`false`. Hashes are updated incrementally. The history array `hist[1..n+1]`
holds the hash after every move, which gives repetition detection that also
sees the game history from a `position ... moves ...` command. Undo data is in
the `u_*` stacks.

## Zobrist hashing
Fixed-seed splitmix64 keys. The en-passant file is hashed only when an
en-passant capture is actually possible, so positions that differ only by an
unusable ep square hash identically (as the repetition rule requires).

## Move generation
`generate` produces pseudo-legal moves into a caller-owned list.
Castling is verified completely in the generator (not in check, empty squares,
transit and destination squares unattacked). `generate_captures` produces
captures, en passant and queen promotions for quiescence.
`generate_legal` / `has_legal_move` filter through make/unmake.

## Search (C core; was `search/search.lua` up to v1.2)
Root ply is 1. Mate scores are `±(MATE - ply)`; the number of moves to mate is
`(MATE - |score|) // 2`. Per-ply move and score lists are preallocated;
move ordering uses lazy selection sort. The PV is a triangular array.
Transposition-table scores are stored ply-independent for mates.

Order of ideas inside a node: draw checks (repetition, 50-move), mate-distance
pruning, check extension, TT probe, static evaluation (through a small
hash-keyed cache) and the "improving" flag, reverse futility, null move
(reduction grows with the eval margin), internal iterative reduction, move loop
with late-move pruning, losing-capture pruning and futility pruning, PVS and
late-move reductions (adjusted by history, improving and killers), and on a
quiet beta cutoff: killer, counter-move and history bonus plus a malus for the
quiets searched before it. Quiescence probes/stores the TT at depth 0 and skips
captures with SEE < 0.

Move ordering: TT move, winning/equal captures (MVV-LVA; SEE is only consulted
when the victim is worth less than the attacker), promotions, killers, counter
move, quiets by history (range +-16384), losing captures last.

`search/see.lua` is a swap-algorithm static exchange evaluator working on the
mailbox with x-ray discovery; it lifts pieces off the board temporarily and
restores them.

Time management: after each iteration the soft limit is scaled by best-move
stability (stop early when the move has been stable, think longer when it
changed or the score dropped).

`Search.go` never runs unbounded: with no depth, node or usable time limit it
falls back to `config.infinite_limit_s`.

## Transposition table (C core)
Two parallel 64-bit arrays (`key`, `data`). `data` packs move (21 bits),
depth (8), bound flag (2), score (16, offset) and age (8). The slot count is a
power of two derived from the Hash option with the v1.2 formula (32 bytes per
slot), so the C table has the same number of slots as the Lua one had (it
actually uses 16 bytes per slot).

## Evaluation (C core)
Material/PST sums and piece lists are maintained incrementally, pawn-file data
and pawn-only terms come from the pawn cache; both colours are then scored by the same function using relative ranks, which
makes the evaluation exactly colour-symmetric (verified by tests). The score is
converted to the side-to-move perspective *before* rounding for the same
reason. See the header comment in the file for the list of terms.

## UCI (`protocol/uci.lua`)
Reads through an injected `read` function and writes through `write`, so the
whole protocol can be driven by tests without real stdin/stdout.

## Measurement tooling (`tools/`)
Not part of the engine. `tools/match.lua` loads two project roots into separate
module namespaces by clearing `package.loaded` and switching `package.path`
between the loads; each engine keeps its own module-level search state. The
config module is required first so that `--seta/--setb` overrides are seen by
modules that copy config values into locals at load time. `tools/profile.lua`
and `tools/tactics.lua` take `--root DIR` the same way, so a checkout of any
earlier release can be measured with the current tools.

## Opening book (`search/book.lua`, `tools/build_book.lua`)
`data/book.bin` is "FGBK", a version and an entry count, then 14-byte
records (`<i8I4I2`: Zobrist key, packed move, weight) sorted by key. The
reader loads the file on the first probe and finds a position by binary
search with `string.unpack`, so nothing is parsed up front. Moves are checked
against the legal moves of the actual position before use (protection
against hash collisions). Pick: weight^k with k = 1 + 3 (100 - variety) / 100,
so variety 0 strongly prefers the highest weight and 100 is proportional.
The book applies while the game is shorter than `Book Depth` plies.

## Endgame tablebases (`native/egtb.c`)
Part of the C core (included by `fig_core.c`, so it shares the board,
move generator and `make`/`unmake`). Index: white king (10 squares in the
pawnless symmetry triangle, 32 in the mirrored half for pawn tables), black
king, up to two more pieces, side to move. Diagonal "twin" indices (white king
on the long diagonal) are kept consistent during generation. Generation is
retrograde by distance to mate in plies with a bucket queue; losses are
confirmed by a forward check over the in-table moves, exits are valued from
smaller tables. A double push that can be answered en passant is valued as
the better of the stored position and the capture (stored positions carry no
en-passant rights). Files: format version 2, block-compressed (LZ77, 16 KB
blocks); 4-man files keep White to move only and resolve Black to move by a
one-move search. In the search, nodes with at most four men are probed after
the repetition and fifty-move checks; `tb_score` turns a table value into a
mate score, or into +/-1000 when the fifty-move counter plus the distance
exceeds 100 plies.

## Python GUI rendering (`gui.py`)
The canvas is drawn in tagged layers: `static` (frame and squares, rebuilt
only on size / flip / theme changes; square colours are changed in place),
`coord`, `piece` (rebuilt when the position or the hidden squares change),
`ovl` (targets, badges, arrows), `hover`, `float` (the dragged or animating
piece, moved with `canvas.move`), `bar` and `pbar`. Each layer keeps a key of
the state it last drew and is skipped when the key is unchanged; `_restack`
restores the stacking order after rebuilds.

## Parallel search (C core, Lazy SMP)
`Threads` > 1 starts helper threads in `go()` (pthreads). Each helper is a
separate `Engine` with its own position copy, history, move stacks, eval and
pawn caches; only the transposition table arrays are shared. Table entries
are written as (key xor data, data) so torn entries are rejected. Helpers run
their own iterative deepening (odd ones one ply ahead), never call into Lua,
never probe the endgame tables, and poll a stop flag set by the main thread.
After the main thread's search ends it stops and joins the helpers and plays
the deepest completed iteration among all threads. With one thread or a
node limit no helper starts and the search is exactly the single-threaded
one.
