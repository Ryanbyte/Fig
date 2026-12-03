# Development log

> This log was written while the engine was called *LuaChess*; names below
> have been updated to Fig. It refers to `versions/` snapshots and
> `tools/crosscheck.lua`, which were development-only and are not part of the
> Fig release. Raw outputs it cites are in `docs/reports/`.

Every engine change is recorded here with how it was measured and whether it
was kept. Elo figures are logistic Elo from `tools/match.lua`, from the point of
view of the new engine (A), with 95% intervals from the pentanomial (pair)
variance. Nothing is claimed that was not measured; wide intervals are reported
as wide.

Format of a change entry:

| Change | Limit | Games | W/D/L | Elo [95%] | SPRT (0, +5) | Kept |
|---|---|---|---|---|---|---|

## Phase 0: measurement infrastructure (no engine code changed)

`src/`, `config.lua` and `main.lua` are byte-identical to the uploaded v1.2
(checked with `diff -r`); `versions/v1.2/` is a snapshot of them. The bench
node signature is unchanged.

### Environment

* No `lua5.4`, `lua5.3` or `lua` binary is installed on the development
  machine, and package installs are blocked. Two interpreters were available
  anyway:
  * `texlua` (LuaTeX 1.17) is a **Lua 5.3.6** interpreter; `lua5.3` is a shell
    wrapper around it.
  * The system has the **Lua 5.4.6** shared library (`liblua5.4.so.0`) but no
    front end and no headers. A ~50-line C `main()` (the `lua script.lua args`
    subset of the stock `lua.c`, prototypes declared by hand) was compiled
    against it and installed as `lua5.4`. This is test tooling only and not
    part of the project; the engine stays pure Lua.
* CPU: 2 cores, Intel Xeon @ 2.30 GHz. All times are CPU seconds (`os.clock`).
* Every number below was measured on both interpreters where stated.

### Baseline: v1.2 as uploaded

| Measurement | Lua 5.4.6 | Lua 5.3.6 |
|---|---|---|
| Test suite (`tests/run_tests.lua`) | 144/144 pass, 40.6 s | 144/144 pass, 59.0 s |
| Bench signature, depth 5 (`benchmarks/bench.lua 5`) | 28,978 nodes | 28,978 nodes |
| Bench signature, depth 8 / 9 | 126,979 / 241,674 nodes | same |
| Bench search nps, depth 5 (0.4 s run, noisy) | 69,000-75,000 | 59,900 |
| Bench search nps, depth 9 (4 s run) | 61,200 | - |
| perft startpos d4 / kiwipete d3 | 1.03 M / 1.16 M nps | 0.73 M / 0.63 M nps |
| Evaluations/s (kiwipete, no cache) | 93,000 | 65,200 |
| Profile set, 20 positions, depth 8 (`tools/profile.lua --noprof`) | 227,144 nodes, 74,800-76,300 nps (3 runs) | 227,144 nodes, 57,600-62,000 nps |
|   12 middlegame positions | 68,400-69,900 nps | 52,500-56,500 nps |
|   8 endgame positions | 115,600-125,900 nps | 97,400-104,500 nps |
| Tactical suite, 106 positions, 50 ms each | 92 / 106 | - |
| Tactical suite, 200 ms each | 104 / 106 | - |
| Tactical suite, 1000 ms each | 106 / 106, total solve time 1,418 ms | - |

The README's "about 32,000 nodes" for the depth-5 bench is stale; the code as
uploaded searches 28,978 nodes on both interpreters. Repeated nps runs on this
machine vary by about +-1% (5.4) to +-4% (5.3).

### Where the time goes (baseline profile, Lua 5.4, depth 8, 20 positions)

Full output: `docs/reports/profiles/v1.2_lua54_depth8.txt` (and `..._lua53_...`).
Self time / inclusive time of `Search.go`:

| Function | Self | Inclusive |
|---|---|---|
| `Eval.evaluate` (body) | 17.5% | 49.3% |
| `eval_pieces` (mobility, outposts, threats, pawn structure per colour) | 25.7% | 25.9% |
| `mark_zone` + `eval_king` | 4.8% | 5.1% |
| `is_attacked` (in_check + legality test after make) | 12.2% | 11.3% |
| `score_moves` (incl. SEE for captures) | 5.6% | 11.3% |
| `see_ge` + `least_attacker` | 6.6% | 6.7% |
| `generate` + `generate_captures` | 10.6% | 10.4% |
| `pick` (selection sort step) | 4.5% | 4.8% |
| `make` + `unmake` | 5.6% | 11.4% (make incl. is_attacked) |
| TT probe/store | 0.6% | 0.5% |

This confirms the static review: evaluation is half of all time (search nps
is close to evals/s), then attack tests, eager move scoring with SEE and
full-board move generation. The hottest single lines are the knight/king
loops of `is_attacked` (2.7% each), the selection sort in `pick` and the
78-square scans in `evaluate` and `generate`. The TT is not a cost factor.

### Tools added

* `tools/profile.lua`: sampling profiler (`debug.sethook` count hook every
  1000 VM instructions; each sample weighted by the CPU time since the
  previous one, so C library time is charged to the calling Lua line). Self
  time by function and by source line, inclusive time by function. Profiles
  only `Search.go`; checks that node counts are identical with and without the
  hook. `--noprof` gives clean nps per position and per position type.
* `tools/match.lua` (rewritten, old positional form still works):
  fixed nodes (deterministic), fixed movetime, or simulated clocks
  (`--tc 10+0.1`, time forfeits detected); pentanomial SPRT
  (default H0 = 0, H1 = +5 Elo, alpha = beta = 0.05; never decides before 8
  pairs); Elo with 95% interval and LOS; opening suite file; per-engine config
  overrides (`--seta search.razor_margin=300`, for SPSA later); worker
  processes (`--concurrency 2`); adjudication; PGN output; illegal moves and
  crashes are caught and scored as losses. Convention: A = new engine.
* `tools/openings.txt`: 160 hand-written opening lines (6-16 plies, SAN)
  covering 1.e4 e5, Sicilian, French, Caro-Kann, other 1.e4, QGD/QGA/Slav,
  Nimzo/QID/KID/Grunfeld/Benoni, Dutch, London/Colle, 1.c4, 1.Nf3 and others.
  All are legal (checked by the tests). `match.lua --check-openings` searched
  each to depth 9; the 12 lines v1.2 scores beyond +-100 cp (gambits and
  hypermodern lines it misjudges: Benko +181, Modern Benoni +151, Pirc 150
  attack +144, ...) are kept in the file but commented out, leaving **148
  openings = 296 games per pass**.
* `versions/v1.2/`: snapshot for matches against the original.
* `tools/tactics_suite.lua` + `tools/tactics.lua`: 106-position tactical /
  regression suite, see below.
* `tests/tools/test_tools.lua` (new `tools` test group, 4 tests): every
  opening line legal and >= 100 lines; the tactical suite loads with no
  errors, >= 100 positions, unique ids; mirrored twins evaluate exactly like
  their originals (40 more colour-symmetry checks); every mate in 1 is found at
  depth 2. The suite now has 148 tests.

### Tactical suite: how it was built and checked

66 positions composed by hand for this project (mates in 1-4, forks, pins and
skewers, discovered attacks, removing the defender, a pawn breakthrough, a
rook-endgame skewer, a KPK defence) plus 40 colour-mirrored twins generated by
the tool, 106 in total. No position is taken from a published test suite.

Verification (`tools/tactics.lua --verify`): each position was searched for
10 s and every legal root move was also scored separately (depth-6 search of
the reply). A position is flagged if a solution is illegal, the deep search
disagrees, or any non-solution move comes within 100 cp of the solution (or
mates as fast). Three rounds were needed; what the verification caught:

* 2 illegal positions (the side not to move was in check): M1-16, M1-22.
* Missed alternative solutions, added: M1-21 (Ne7# and Nh6# also mate),
  P-07 (Qh1+ skewers as well), D-01 (Nd6+ is also mate in 2).
* Wrong solution: D-01 was meant as "win the queen with discovered check",
  but Nf6+ (double check) mates in 2; the solution was changed.
* Broken ideas, repositioned: F-05 (the rook was simply hanging), F-12 (a
  second rook was hanging), P-02 (Re1 pinning the queen was stronger than the
  intended pawn push), P-09 (the pawn push to f6 blocked the bishop's own
  pinning diagonal; h6 is the correct version), P-10 (the skewer allowed a
  back-rank mate; White's king got luft), F-02.
* Dropped as not clearly best: a Greek-gift sacrifice (S-01), a skewer that
  only won the exchange for a pawn (P-08), one noisy mirrored twin (R-01b).

Final state: all 106 positions pass verification. The suite saturates for v1.2
at 1 s per position (106/106), so the useful signals are the solved count at
50-200 ms and the total solve time at 1000 ms.

### Match runner checks

* v1.2 vs its own snapshot at 2,000 nodes/move: every pair is the same game
  with colours swapped (pair score always 1), confirming determinism.
* v1.2 vs a deliberately broken copy (knight worth 150 cp, via `--setb`),
  `--tc 2+0.05 --sprt --elo1 50 --concurrency 2`: H1 accepted after 16 games
  (+12 =3 -1), no time forfeits. A first version accepted H1 after 2 pairs
  because the sample variance was ~0; fixed with a variance floor (0.01 per
  pair) and a minimum of 8 pairs before the SPRT may stop.
* Throughput: about 2.4 s per game at 2,000 nodes/move per process; at 5,000
  nodes/move a 400-game test takes roughly 20 minutes with 2 workers.
* Note on SPRT(0, +5): resolving a 5 Elo difference takes thousands of games.
  With the ~400-game budget per change most tests will end undecided with a
  95% interval of roughly +-30 Elo, and must be reported that way.

## Phase 1: search core in C (v2.0)

Requested change of constraints: the search module moves to C, everything else
stays Lua, no pure-Lua fallback, and the C code builds automatically. Because
evaluation (49%), attack tests (12%) and move generation (10%) dominated the
v1.2 profile, "the search" here means the whole search core: board, move
generation, make/unmake, SEE, evaluation, transposition table and PVS search.
A C search loop calling back into Lua for move generation and evaluation would
have gained almost nothing.

### Step 1: faithful port

`src/native/fig_core.c` (+ `lua_min.h`), loaded and auto-built by
`src/search/native.lua`; `search.lua`, `eval.lua`, `see.lua` and `tt.lua`
became thin facades with unchanged APIs.

Exactness checks:

| Check | Result |
|---|---|
| Bench signature depth 5 / 8 / 9 / 12 | 28,978 / 126,979 / 241,674 / 1,244,905, identical to v1.2, every position's node count, move and score identical (Lua 5.3 and 5.4) |
| Profile set, depth 8 | 227,144 nodes (identical) |
| `tools/crosscheck.lua`, 20,000 random-game positions | 0 mismatches in legal moves (set and order), evaluation, SEE |
| Mutation test of the cross-check | reference with one 1-cp weight change: 94 mismatches in 3,000 positions (the check is sensitive) |
| C perft, six standard positions | all reference values (~30M nps) |
| Fixed-node match C vs pure-Lua v1.2 (2,000 nodes/move) | every pair of games identical: the engines play the same moves |
| Test suite | 155/155 on Lua 5.3 and 5.4 (7 new tests in the `native` group) |

The same compiled module loads in Lua 5.3 (texlua) and Lua 5.4, because it
uses only the part of the C API that is identical in both and resolves the
symbols from the host interpreter.

### Step 2: speed changes in C that keep the search identical

Measured with callgrind instruction counts on the depth-9 profile set
(deterministic and immune to other processes), excluding the hash clearing
between positions:

| Change | Search instructions | Signature |
|---|---|---|
| port as is | 2.90 G | unchanged |
| pin test instead of a full attack test after most moves (`make_fast`) | 2.83 G (`is_attacked` -25%) | unchanged |
| 16x larger evaluation cache (exact-key, cannot change results) | eval work -3% only, but 12 MB more per instance and 2x clearing cost: **reverted** | unchanged |
| incremental piece lists, material+PST sums, pawn key; pawn-structure cache | 2.31 G (evaluation 1.29 G -> 0.70 G) | unchanged |

Total: -20% instructions for the same tree. The cross-check (which also
exercises the pawn cache across unrelated positions) still reports 0
mismatches, and all tests pass.

### Results

Speed (CPU nps, depth 11, 20-position profile set, no other load):

| | v1.2 Lua | v2.0 C | factor |
|---|---|---|---|
| all positions | ~70,000 | 1,890,000-1,960,000 (Lua 5.4), 1,840,000 (Lua 5.3) | ~27x |
| middlegames | ~68,000 | ~1,750,000 | ~26x |
| endgames | ~120,000 | ~3,300,000 | ~27x |

Tactical suite (106 positions):

| Limit per position | v1.2 | v2.0 |
|---|---|---|
| 50 ms | 92 / 106 | 106 / 106 |
| 200 ms | 104 / 106 | 106 / 106 |
| 1000 ms | 106 / 106, solve time 1,418 ms | 106 / 106, solve time 50 ms |

The suite is now saturated at every limit; harder positions are needed for it
to keep measuring anything.

Matches, v2.0 (A) vs pure-Lua v1.2 (B), equal CPU time, 148-opening suite:

| Time control | Games | W/D/L (A) | Score | Elo [95%] |
|---|---|---|---|---|
| 1 s + 0.01 s | 60 | +58 =2 -0 | 98.3% | +708 [+503, -] |
| 5 s + 0.05 s | 100 | +96 =3 -1 | 97.5% | +636 [+502, -] |
| 20 s + 0.2 s | 40 | +39 =1 -0 | 98.8% | +759 [+490, -] |

At these scores only the lower bound of the interval means anything: the
v2.0 engine is at least ~+490 Elo stronger than v1.2 at all three time
controls (the point estimates of +640 to +760 are not reliable). No time
forfeits, crashes or illegal moves in 200 games. Full outputs:
`docs/reports/match_v2.0_vs_v1.2_tc*.txt`. Snapshot for later matches:
`versions/v2.0/`.

### Bugs found and fixed on the way

* `search/native.lua` looked itself up on `package.path` at first use; inside
  `tools/match.lua`, `package.path` points at the other engine by then, so the
  workers crashed and the parent waited forever. The loader now resolves its
  directory when it is loaded.
* `tools/match.lua` workers now report a failure (`ERROR` line) instead of
  dying silently, and the parent checks worker PIDs, so a crashed or killed
  worker ends the match with a message instead of hanging it (tested by
  killing a worker mid-match).
* `lua_runner.py` (the GUI's embedded-Lua fallback via lupa) now loads lupa
  with global symbol visibility so the C module can find the Lua API. lupa is
  not installed on the development machine, so this path is untested.

### Not done in Phase 1 (deliberately)

Changes that alter the search (and so need match tests rather than a
signature check) were left for Phase 2: staged move generation with lazy SEE,
lazy evaluation, TT buckets and a larger default hash, check-aware move
generation. With the search core ~27x faster, the remaining speed work is
worth tens of percent, not multiples; search and evaluation improvements are
now the bigger lever.

## v2.1: opening book, endgame tablebases, GUI, optimisation

### Opening book

`data/book_src/*.txt` (eight hand-written files: open games, Sicilian,
French/Caro-Kann, other 1.e4, Queen's Gambit, Indian defences, other 1.d4,
flank openings) are compiled by `tools/build_book.lua` into `data/book.bin`.
Every move is replayed with the engine's move generator, so an illegal or
ambiguous move stops the build with the file and line. Weights are hand-set
marks, never statistics: `!` 30, no mark 10, `!?` 4, `?` 0 (kept so the
opponent's move is known, never played).

| | |
|---|---|
| source | 730 lines, 13,036 moves |
| compiled | 7,576 positions (7,573 with a playable move), 8,388 entries, longest line 32 plies |
| file | `data/book.bin`, 117,444 bytes (14 bytes per entry, sorted by Zobrist key, binary search at run time) |
| loading | lazy, on the first book probe; `uci` / `isready` do not touch it |

Engine sanity filter (`--filter`): the position after the last move of every
line is searched to depth 11; if the side that played the line's last move
stands worse than -40 cp (-80 cp for Black, since about -35 cp is normal for
Black in sound openings), that move gets weight 1. 697 leaves searched, 107
down-weighted; every one is listed in `docs/reports/book_filter_report.txt`. A first
version with a single -40 cp threshold for both colours down-weighted 263 of
697 lines, mostly sound Black defences the engine's evaluation dislikes, so the
threshold was made side-aware.

Problems found by inspecting the compiled book, and fixed:

* **1.h3 was played at the start position** (one game in about 50 with the
  default variety). The flank file teaches the book how to answer rare first
  moves (1.a3, 1.h3, 1.b4, ...), but those lines were unmarked, so the moves
  were also played with the normal weight. Rare White first moves are now
  marked `?`, 1.g3 and 1.b3 `!?`; dubious Black replies (1.e4 a6/Na6/h6/a5,
  1.d4 a6/h6/b5) `?`; 1...b6 and 1...Nc6 `!?`. A regression test checks the
  start position.
* **The same problem one level deeper** (2.a3 or 2.Ne2 after 1.e4 e5, 3.f3
  after 1.d4 Nf6, ...). Fixed with a rule in the compiler: in a position where
  the author marked a move `!`, the unmarked moves beside it are there to
  cover the opponent's sidelines, so they count as `!?` (131 moves). Where
  no move was marked, the main moves were marked `!` in the sources
  (25 nodes in the first five plies).
* Six illegal moves in the first drafts of the sources (castling through
  check, a pinned knight capturing, a knight move to an occupied square, ...)
  were caught by the compiler and corrected.

Tried and **rejected**: comparing the alternatives in every position with a
choice by an engine search (depth 9) and demoting moves more than 60 cp
below the best one. The engine's opening evaluations are too noisy for this:
1.e4 scored 8 / 30 / 36 cp at depths 9 / 11 / 13 and 1.d4 40 / 34 / 13, and
the pass demoted 1...c5 and 1...c6 against 1.e4 (70-80 cp "worse" than
1...e5) and dropped 1.e4 itself to 0.2% of games. Hand marks plus the
sibling rule were kept instead.

At the start position with the default `Book Variety` 25 the engine now plays
1.e4 and 1.d4 about 49% each and 1.Nf3 / 1.c4 / 1.g3 / 1.b3 rarely
(4,000 samples). UCI: `OwnBook`, `Book File`, `Book Depth` (default 16 plies),
`Book Variety` (0 = always the highest weight, 100 = proportional to the
weights). The book is used for clock games and `go movetime`, never for
`go depth`, `go nodes` or `go infinite`. The Python GUI turns `OwnBook` off,
since analysis wants a searched evaluation for every position.

### Endgame tablebases

Generated by the C core (`src/native/egtb.c`, driven by `tools/gen_egtb.lua`)
with retrograde analysis by distance to mate in plies: bucket queue by
distance, predecessor generation by un-moves, losses confirmed by a forward
check, exits (captures and promotions) valued from the smaller tables.
Pawnless tables use the 8-fold symmetry (white king in the a1-d1-d4
triangle, 10 squares), pawn tables the left-right mirror (32 squares).
Storage: one byte per position (0 draw, 1-127 win in 2b-1 plies, 128-254 loss
in 2(b-128) plies), LZ77-compressed in 16 KB blocks so a probe decompresses
one block. 4-man files store only White to move; Black to move is resolved
by a one-move search over stored positions. Tables load lazily, block by
block, on the first probe that needs them.

| Table | Size (bytes) | Longest mate (plies) | Generation |
|---|---|---|---|
| KQK | 36,934 | 20 | 0.2 s |
| KRK | 35,757 | 32 | 0.1 s |
| KPK | 59,721 | 56 | 0.2 s |
| KQKQ | 757,279 | 25 | 6.6 s |
| KRKR | 555,439 | 38 | 5.3 s |
| KBKB | 62,033 | 1 | 2.6 s |
| KBKN | 61,966 | 1 | 2.5 s |
| KNKN | 61,969 | 1 | 2.4 s |
| KQKR | 1,364,366 | 70 | 13.3 s |
| KQKB | 1,042,000 | 34 | 11.3 s |
| KQKN | 1,081,290 | 42 | 10.3 s |
| KRKB | 622,957 | 58 | 4.5 s |
| KRKN | 873,766 | 80 | 5.2 s |
| KBNK | 1,143,300 | 66 | 8.0 s |
| KBBK | 855,582 | 38 | 5.0 s |
| KQKP | 2,095,609 | 57 | 19.5 s |
| KRKP | 2,617,950 | 85 | 18.4 s |
| KBKP | 478,202 | 57 | 9.3 s |
| KNKP | 1,003,777 | 57 | 10.6 s |
| KPKP | 2,458,052 | 66 | 100 s |
| **total** | **17,267,949 (16.5 MB)** | | ~4.5 min |

Known maxima reproduced (in moves: KQK 10, KRK 16, KBBK 19, KBNK 33,
KQKQ 13, KRKR 19, KQKR 35, KQKB 17, KQKN 21, KRKB 29, KRKN 40), and
`tools/gen_egtb.lua --verify` re-derives every stored position from its
successors: **0 errors in all 20 tables** (`docs/reports/egtb_verify.txt`; about
30 minutes in total). Storing both sides to move for the 4-man tables came to
40.2 MB, over the 30 MB budget, so they were cut to White to move (16.5 MB).

Use in the engine: every search node with at most four men and no castling
rights or capturable en-passant pawn is probed after the repetition and
fifty-move checks; the result is an exact mate score (`MATE - ply - dtm`) or a
draw. If the fifty-move counter plus the distance to mate exceeds 100 plies,
a win is scored as +1000 instead of mate (it may be a draw in reality), so the
engine still makes progress. At the root the table's best move (shortest
win, longest defence) is played without a search, unless a root move repeats
a position of the game history or the fifty-move counter could run out first;
then the normal search decides with the tables probed below it. UCI:
`Use EGTB`, `EGTB Path`.

Endgame conversion test (`tools/endgame_test.lua`, new): 30 random won
positions per material set, White = the engine at 20,000 nodes per move,
Black = perfect tablebase defence (`docs/reports/endgame_test.txt`):

| Set | EGTB on: converted, plies (optimal) | EGTB off: converted |
|---|---|---|
| KQK | 30/30, 12.9 (12.9) | 30/30, 18.5 plies |
| KRK | 30/30, 21.0 (21.0) | 30/30, 25.6 plies |
| KBBK | 30/30, 25.5 (25.5) | 30/30, 45.6 plies |
| KBNK | 30/30, 48.1 (48.1) | **0/30** (50-move rule every time) |
| KPK | 30/30, 24.6 (24.6) | 25/30 (5 wins thrown away) |
| KQKR | 30/30, 30.1 (30.1) | 16/30 (9 fifty-move draws, 5 thrown) |
| KRKN | 30/30, 27.5 (27.5) | 27/30 |
| KQKP | 30/30, 15.5 (15.5) | 30/30, 21.9 plies |
| KRKP | 30/30, 27.0 (27.0) | 29/30 |
| **total** | **270/270, always the shortest mate** | 217/270 |

Bugs found and fixed:

* **En passant in KPKP** (1,794 verification errors in the first version):
  after a double pawn push that can be taken en passant, the position is not
  the stored one (the capture is an extra move), but the generator valued the
  push as if the capture did not exist. A stored position cannot carry
  en-passant rights, but it does not need to: the value of "S plus the
  capture" is the better of S's value and the capture's, and the capture
  leads into a smaller table. The generator now combines the two wherever it
  follows a double push (wins found backwards, losses checked forwards, plus
  a scheduled re-check for pushes that lose to the capture even when S is a
  draw), and probes of a position right after such a push use a one-move
  search. 5,446 KPKP positions changed result (wins 3,211,066 -> 3,213,028,
  draws 2,488,536 -> 2,485,090, losses 1,736,486 -> 1,737,970); 0 errors now.
  The other 19 tables cannot contain en passant and are unchanged.
* **Diagonal twins in pawnless tables** (634 errors in KQK, 1,393 in KRK, KRK
  maximum 34 instead of 32 plies): with the white king on the a1-h8 diagonal,
  two indices describe the same position, and the un-move pass only updated
  one of them. Both are now updated.
* **Root shortcut ignored repetitions and the fifty-move rule**: found by two
  existing tests (`search/fifty-move rule`, `native/repetitions`) that failed
  once tables were present; fixed as described above.
* **Weak random tests**: seven tests and tools drew random squares as
  `seed % n` from a power-of-two LCG, whose low bits repeat with a short
  period, so e.g. the endgame test drew the same KRKN position 30 times. They
  now use the high bits. All tests still pass with the wider coverage.

### Python GUI: rendering

The board used to be rebuilt from scratch (`canvas.delete("all")` and about
250 new canvas items) on every redraw, including every mouse-motion event
while dragging, every animation frame and every engine info line. It is now
drawn in layers addressed by tags: the 64 squares are created once per
size/theme/flip and recoloured in place; pieces are rebuilt only when the
position changes; dragging and move animation move a single canvas item;
engine updates touch only the arrows and the eval bar. Measured with
`tools/gui_redraw_bench.py` (headless, counts canvas calls; glyph pieces):

| Interaction | before: items created / canvas calls | after |
|---|---|---|
| redraw, nothing changed | 247 / 248 | 0 / 9 |
| press on a piece (select) | 249 / 250 | 2 / 12 |
| drag, per mouse-motion event | 249 / 250 | ~0 / ~1 (one-off: lift the piece, re-draw pieces once) |
| engine info line | 248 / 249 | 1 / 10 |
| animation frame | 247 / 248 | 0 / 1 |

Visual changes: a lifted piece is drawn 6% larger with a soft shadow and the
square under it is outlined; moves slide with a time-based ease-out (160 ms,
independent of the frame rate) and a dropped piece no longer slides back from
its origin; the eval bar glides to new values and has a midline; legal-move
dots take their shade from the square they are on; arrows start at the edge of
the origin square; check is a blended red; the board has a frame and shadow;
player bars show the king, an outlined box and a dot for the side to move;
window resizes are coalesced into one layout per burst. The Python tests
(17) pass unchanged.

### Optimisation

* **Attack test from piece lists** (`attacked()` replaces `is_attacked()`):
  pawns by two lookups, king and knights by a table on the square difference,
  each slider only when it is on a matching line (LINE_DIR), then one short
  walk. Same results by construction; bench signatures (28,978 at depth 5,
  462,848 on the depth-9 profile set with tables off) unchanged. Callgrind on
  the depth-9 profile set: attack test 245 M -> 140 M instructions, search
  total 2.32 G -> 2.21 G (-4.5%). Wall clock, depth-11 profile set, three
  alternating runs each with no other load: 1.77-1.82 M -> 1.85-1.89 M nps
  (about +3%).
* Compiler flags compared on the depth-11 bench (best of 3): -O2 1.70 M nps,
  -O3 1.72 M, -O2 -march=native 1.76 M, -O3 -march=native 1.70 M,
  -O3 -funroll-loops 1.73 M. All within noise, so the portable -O2 stays.
* The evaluation (eval_pieces 22% of instructions) and move scoring were
  inspected; the remaining cost is the mobility ray walks themselves, so
  nothing further was changed without a match test.
* Start-up: `uci` + `isready` + `quit` takes 3-4 ms; the book and the tables
  load only when first needed.

### Results

Test suite: 168/168 on Lua 5.4 and Lua 5.3 (new: book regression test, 8
tablebase tests; `docs/reports/test-results.txt`); Python tests 17/17.

Match, v2.1 (A, tables on) vs v2.0 (B), 5,000 nodes per move, no
adjudication, 148 openings with both colours: +107 =83 -106 (296 games),
Elo +1.2 [-10.0, +12.4]. The tables do not show up in a fixed-node match
from balanced openings: few of these games reach four men with the result
still open, and at 5,000 nodes the search already finds most short endgame
wins. Their effect is measured directly by the conversion test above (270/270
against 217/270). The book is not used in matches (the openings come from
the suite). Full output: `docs/reports/match_v2.1_vs_v2.0_nodes5000.txt`.

## v2.2: alpha-beta analysis, parallel search

### Alpha-beta analysis (`tools/ab_analysis.lua`, `core.stats()`)

The C core now counts, per search: interior and quiescence nodes, moves
generated, beta cutoffs, cutoffs by the first move searched, the position of
the cutting move, and cutoffs before any move is searched (transposition
table, null move, reverse futility), late-move skips and re-searches. The
counters never influence the search (bench signatures unchanged).
`core.stats()` returns them; `tools/ab_analysis.lua` searches the 12
middlegame positions of the profile set from scratch at each depth and
compares the node counts with plain minimax (b^d leaves) and with the
minimal tree of perfectly ordered alpha-beta (b^ceil(d/2) + b^floor(d/2) - 1
leaves, Knuth & Moore 1975), with b the measured average number of moves per
interior node (about 39). Excerpt (`docs/reports/ab_analysis.txt`):

| Depth | Nodes per position | EBF | First-move cutoffs | Minimax leaves | Minimal alpha-beta leaves |
|---|---|---|---|---|---|
| 5 | 3,617 | 1.76 | 90.0% | 9.3e7 | 62,000 |
| 9 | 33,000 | 2.15 | 90.5% | 2.1e14 | 9.4e7 |
| 13 | 273,000 | 1.71 | 89.2% | 4.5e20 | 1.3e11 |

What it shows: plain alpha-beta with perfect ordering would need about
b^(d/2) leaves, an effective branching factor of about sqrt(39) = 6.2. The
engine's effective branching factor is about 1.7 because null-move pruning,
late-move reductions and pruning, futility pruning and table cutoffs cut
far more than alpha-beta alone; from depth 5 on it visits fewer nodes than
even the perfect-ordering alpha-beta minimum (2e-6 of it at depth 13). Move
ordering is good but not top-tier: 89-91% of cutoffs come from the first move
(strong engines reach 92-95%), and the cutting move is on average the
1.26th. 37% of all nodes are quiescence nodes.

### Measured and rejected

| Change | Measurement | Result |
|---|---|---|
| Profile-guided optimisation (gcc -fprofile-generate / -use, trained on bench + profile set) | depth-12 profile set, best of 5, two rounds: 1.75 / 1.80 M nps plain vs 1.59 / 1.68 M nps PGO | slower, **rejected** |
| Lazy SEE (defer the SEE of captures in move scoring until the TT move has failed to cut; exact, signatures unchanged) | callgrind, depth-9 profile set: SEE -11 M instructions but bookkeeping more, total 2.514 G -> 2.533 G | **rejected** |
| Two-way transposition-table buckets (replace the older / shallower of two slots) | match vs v2.1, 100,000 nodes/move, 1 MB hash, 296 games: +84 =126 -86, Elo -2.3 [-31.9, +27.2]; time to depth 16 on 6 positions: -12% nodes at 1 MB, +15% at 16 MB | no measurable gain, **rejected** |

### Parallel search (Lazy SMP), kept

New UCI option `Threads` (1-16, default 1; `config.threads`). With more than
one thread, helper threads search the same root position at the same time
with their own board, move stacks, history tables and caches, sharing only the
transposition table; odd-numbered helpers start one ply deeper. The main
thread manages time and reports; at the end the result of the deepest
completed iteration of any thread is played. Details:

* Transposition-table entries are now stored as (key xor data, data), so an
  entry torn by two threads writing at once fails the key check and reads as
  a miss. With one thread this is the same table (signatures unchanged).
* Time is measured on the wall clock when several threads search (the CPU
  clock counts all threads); single-threaded searches still use CPU time as
  before.
* Helpers do not probe the endgame tables (the probe cache is not
  thread-safe); the main thread does, at every node, before any table
  lookup. Searches with a node limit stay on one thread, so they remain
  deterministic. Built with `-pthread`; if that fails the core is built
  without threads and `Threads` stays 1.
* The Python GUI's analysis engine uses up to 4 threads (cores - 1).

Measurements (2-core machine):

| | 1 thread | 2 threads |
|---|---|---|
| speed, 8 positions to depth 15 | 1.52-1.54 M nps | 2.91-3.11 M nps |
| wall time to depth 15 / 18 (8 positions) | 2.90-2.93 s / 12.93 s | 2.56-2.88 s / 11.54 s |
| match at 100 ms per move (wall clock), 150 games | | **+59 =61 -30, Elo +68.0 [+26.7, +111.4], LOS 99.9%** |

Time to a fixed depth improves only about 11% (helpers duplicate much of the
main thread's work, as is usual for Lazy SMP), but the extra nodes widen the
search and helpers often complete deeper iterations, which is what the match
measures. Full output: `docs/reports/match_threads2_vs_threads1_100ms.txt`. Stress
test: 21 searches with 4 threads over UCI (middlegames, tablebase endgames,
`go depth`), no failures.

Tests: 170/170 on Lua 5.4 and 5.3 (new: parallel search returns legal moves,
node-limited searches stay repeatable, Threads 1 reproduces the signature;
alpha-beta counters are consistent); Python 17/17.
