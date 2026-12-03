# Testing

```
lua5.4 tests/run_tests.lua [--quick] [--filter text] [--list]
```

Exit status is 0 when everything passes. Tests are grouped by file:

| Group | File | Covers |
|---|---|---|
| fen | tests/rules/test_fen.lua | round trips, 16 malformed inputs, normalisation of impossible castling / ep |
| movegen | tests/rules/test_movegen.lua | make/unmake restoration and hash consistency on random playouts, captures generator, en passant (incl. rank pin), castling rules, promotions, clocks, null move, repetition |
| notation | tests/rules/test_notation.lua | SAN generation/parsing, disambiguation, round trip of every legal move in many positions |
| perft | tests/perft/test_perft.lua | 6 standard positions, 16 extra special-case positions, colour-mirror symmetry, divide |
| rules | tests/rules/test_rules.lua | insufficient material, 3/5-fold, 50/75-move, mate/stalemate status |
| eval | tests/search/test_eval.lua | symmetry, material ordering, passed pawns, mop-up, rook files, bishops |
| search | tests/search/test_search.lua | mates, tactics, draws, limits, PV legality, determinism, self-play, time management |
| uci | tests/protocol/test_uci.lua | protocol sessions, infinite-go handling, subprocess end-to-end, console mode |
| native | tests/search/test_native.lua | C core: bench node signature (per position), perft of the six standard positions, legal moves identical to the Lua generator over random games, Lua position untouched by a search, repetition through the game history, independent instances from one file, cached build |
| tools | tests/tools/test_tools.lua | match opening suite legal and >= 100 lines; tactical suite loads, >= 100 positions, unique ids; mirrored twins evaluate like their originals; every mate in 1 found at depth 2 |

`--quick` runs shallower perft depths and skips the slowest extra perft
positions (they are reported as SKIP, not PASS).

`docs/reports/test-results.txt` is a captured full run.

## Reference perft values
Start position d5 = 4,865,609; Kiwipete d4 = 4,085,603; position 3 d5 = 674,624;
position 4 d4 = 422,333; position 5 d4 = 2,103,487; position 6 d4 = 3,894,594.

## Measurement tools

Nothing counts as an improvement until it is measured. The tools below are
pure Lua; only the match runner's `--concurrency` option starts processes
(tools may, the engine never does).

### Bench node signature

`lua5.4 benchmarks/bench.lua 5` prints the total node count of a fixed-depth
search over 10 positions. Search is deterministic, so the count is a
fingerprint of search behaviour. v1.2 signatures: depth 5 = 28,978,
depth 8 = 126,979, depth 9 = 241,674 nodes (identical on Lua 5.3 and 5.4).

Rule for pure speed work: a refactor that should not change behaviour must
keep the signature identical. If it changes, behaviour changed: find the bug,
or treat the change as an Elo change and match-test it. The per-position
signature is pinned in `tests/search/test_native.lua`; an intentional
behaviour change updates it there (and records the match result in
`docs/DEVLOG.md`).

### Profiler

```
lua5.4 tools/profile.lua [--depth 8] [--set all|mid|end] [--root DIR] [--noprof]
```

20 fixed positions (12 middlegame, 8 endgame) at fixed depth. First a clean
run (nodes and nps per position and per position type), then a sampled run
with self time by function and by source line and inclusive time by function.
Re-profile after every speed change. Baselines: `docs/reports/profiles/`.

### Matches

```
lua5.4 tools/match.lua --a . --b ../fig-previous --nodes 5000 --sprt --concurrency 2
lua5.4 tools/match.lua --a . --b ../fig-previous --tc 10+0.1 --games 200
lua5.4 tools/match.lua --a . --b . --setb search.razor_margin=300 --nodes 3000
lua5.4 tools/match.lua --check-openings --depth 9
```

A is the new engine, B the reference. Openings come from `tools/openings.txt`
(148 active lines, each played with both colours). Fixed-node games are
deterministic; when the suite is replayed the per-move limit is jittered so
games differ. The header of `tools/match.lua` documents every option, the
adjudication rules and the statistics (pentanomial Elo interval, SPRT).
`--b` (and `--root` for the other tools) takes the path of any Fig checkout, for
example an earlier release unpacked next to this one.

### Tactical suite

```
lua5.4 tools/tactics.lua --time 1000 [--root ../fig-previous] [--filter F-]
lua5.4 tools/tactics.lua --verify [--part 1/2]
```

106 positions (66 hand-composed, 40 colour-mirrored twins) in
`tools/tactics_suite.lua`. Reports solved count by category and the total
"solve time". `--verify` re-checks the suite itself: every solution legal, the
deep search agrees, and no other move comes within 100 cp. Baseline v1.2:
92/106 at 50 ms, 104/106 at 200 ms, 106/106 at 1000 ms (solve time 1,418 ms).

### Opening book checks

```
lua5.4 tools/build_book.lua --filter
```

Every source move is replayed with the move generator (an illegal or
ambiguous move stops the build), and the end of every line is searched to
depth 11 (report: `docs/reports/book_filter_report.txt`). The `book` test group
checks that every stored move is legal in its position, the UCI options,
that the book is used only for clock games and `go movetime`, and (a
regression test) that rare first moves such as 1.h3 are stored but never
played while 1.e4 / 1.d4 make up at least 90% of picks.

### Tablebase checks

```
lua5.4 tools/gen_egtb.lua --verify        # every position re-derived from its successors
lua5.4 tools/endgame_test.lua [--n 30] [--nodes 20000] [--egtb both|on|off] [--only KBNK]
```

`--verify` recomputes each stored value from the values of all its successor
positions (including en-passant captures after double pushes) and reports
wins, draws, losses, the longest win and loss, and the number of mismatches:
0 in all 20 tables (`docs/reports/egtb_verify.txt`). The `egtb` test group checks
known results and the known maximum distances, that probes agree with the
generator, and plays random won KQKR / KRKP / KPK positions out with the
tables to check that each is mated in exactly the stored number of plies.
`tools/endgame_test.lua` plays won positions with the engine against a
perfect tablebase defender, with and without tables (`docs/reports/endgame_test.txt`).

### GUI rendering work

```
python3 tools/gui_redraw_bench.py [old_gui.py] gui.py
```

Runs the analysis board headlessly on the fake Tk used by the Python tests,
with a canvas that counts calls, and reports the canvas items created and
calls made per interaction (redraw, select, drag motion, engine info line,
animation frame).

### Alpha-beta analysis

```
lua5.4 tools/ab_analysis.lua [--depth 12] [--set mid|end|all] [--root DIR]
```

Searches each position from scratch at every depth up to `--depth` and
prints, per depth: nodes per position (all, and interior main-search
nodes), the effective branching factor, the share of cutoffs produced by the
first move searched, the average position of the cutting move, the average
number of moves per node b, and the leaf counts of minimax (b^d) and of the
minimal alpha-beta tree (b^ceil(d/2) + b^floor(d/2) - 1). The counters come
from `core.stats()` and do not influence the search. `--root` measures
another checkout.

### Parallel search

Compare threads at equal wall time with the match runner, one worker so the
helpers get the other cores:

```
lua5.4 tools/match.lua --a . --b . --seta threads=2 --movetime 100 --games 150 --concurrency 1
```
