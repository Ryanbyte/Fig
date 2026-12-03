# Fig

**Fig is a UCI chess engine written in Lua with a C search core.** It ships
with a hand-written opening book, endgame tablebases for every ending with
up to four men that its tables cover, multi-threaded search, a terminal play
mode and a desktop analysis board.

* **Fast:** the C core searches about 1.9 M nodes per second on one core
  (about 27 times the pure-Lua engine it grew out of) and scales with Lazy SMP
  threads.
* **Self-building:** no Lua headers or libraries needed. The C core
  compiles itself with the system compiler the first time it searches.
* **Exact endgames:** 20 distance-to-mate tablebases (16.5 MB) and a 7,576-position
  opening book are included.
* **Well tested:** 170 Lua tests (perft, rules, search, protocol, book,
  tablebases) and 17 Python tests.

## Quick start

```
git clone <your-fig-repo-url> fig && cd fig
./fig --play          # play White against Fig in the terminal
./fig                 # run as a UCI engine (for chess GUIs)
python3 gui.py        # open the analysis board
```

## Requirements

| | |
|---|---|
| Lua | 5.4 or 5.3 (`lua5.4`, `lua5.3` or `lua` on PATH) |
| C compiler | `cc`, `gcc` or `clang` (`$CC` is honoured), used once to build the core |
| OS | Linux or macOS. On Windows the C module must be built by hand (see the [user guide](docs/USER_GUIDE.md#using-fig-with-a-chess-gui)) |
| Analysis board (optional) | Python 3 with Tk; `Pillow` and `lupa` (`pip install -r requirements.txt`, or installed automatically on first run) |

Install Lua with `sudo apt install lua5.4 build-essential` (Debian/Ubuntu)
or `brew install lua` (macOS).

## Installation

There is nothing to install. Unpack a release (or clone the repository)
anywhere and run `./fig`. To compile the C core ahead of time (for example
when packaging) run:

```
make build
```

## Usage

```
./fig                          # UCI engine on stdin/stdout
./fig --play [--black] [--time MS] [--depth N] [--fen "FEN"]
./fig --perft N [FEN]          # perft divide
./fig --bench [DEPTH]          # benchmark
./fig --version | --help
```

To use Fig in a chess GUI (Arena, Cute Chess, BanksiaGUI, En Croissant, ...)
add a UCI engine and point it at the `fig` file in this folder. Set
`Threads` to your core count and `Hash` to 64-256 MB for full strength.

## Documentation

| Document | Contents |
|---|---|
| [User guide](docs/USER_GUIDE.md) | GUIs, console mode, analysis board, opening book, tablebases, limitations, troubleshooting |
| [UCI reference](docs/UCI.md) | Commands, `go` parameters, every option |
| [Configuration](docs/CONFIGURATION.md) | Every field in `config.lua` |
| [Architecture](docs/ARCHITECTURE.md) | How the Lua front end and C core fit together; search, evaluation, book and tablebase internals |
| [Testing](docs/TESTING.md) | Test suite, measurement tools, match runner, SPRT |
| [Performance](docs/PERFORMANCE.md) | Speed, alpha-beta efficiency and strength measurements |
| [Development log](docs/DEVLOG.md) | Every engine change with how it was measured |
| [Changelog](CHANGELOG.md) | Release notes |
| [Contributing](CONTRIBUTING.md) | How to work on Fig |

## Features

| Area | What is implemented |
|---|---|
| Board | 10x12 mailbox, make/unmake with incremental Zobrist hashing (Lua and C); in C also incremental piece lists, material + PST sums and pawn key, and a pin test instead of a full attack test for most moves |
| Rules | castling, en passant, promotion, check/mate/stalemate, insufficient material, 3-fold / 5-fold repetition, 50 / 75-move rules |
| Move generation | pseudo-legal generator, separate captures + queen-promotion generator for quiescence, fully legal castling |
| Search (C) | PVS negamax, iterative deepening, aspiration windows, quiescence with delta pruning, SEE pruning and transposition-table cutoffs, transposition table, null move (eval-adaptive), LMR (history / improving aware), late-move pruning, futility and reverse-futility pruning, check extensions, internal iterative reduction, killers, counter moves, gravity-updated history with malus, MVV-LVA + SEE ordering (losing captures last), evaluation cache, mate-distance pruning, repetition and 50-move draws, stability-based time management; 1- and 2-ply continuation history (move ordering, LMR, history malus), razoring, SEE pruning of quiet moves, history pruning, stronger null-move reduction |
| Evaluation (C) | pawn-structure cache; tapered mg/eg: material, Michniewski PSTs, pawn structure (doubled/isolated/backward/supported/phalanx/passed), mobility, king safety, rooks on open files / 7th, knight outposts, bishop pair, mop-up, opposite-bishop scaling; pawn threats on pieces, minor-piece threats on rooks/queens, king distance to passed pawns in the endgame, weaker king attacks when the attacker has no queen, pawnless "minor piece up" endings scaled toward a draw |
| Protocol | UCI: `uci isready ucinewgame position go stop quit setoption`, plus `d`, `eval`, `perft` |
| Opening book | 730 hand-written lines (8 files in `data/book_src`), compiled to `data/book.bin`: 7,576 positions, 8,388 moves, 117 KB; hand-set weights, every line checked by an engine search; used for clock games and `go movetime`, never for `go depth` / `nodes` / `infinite` |
| Endgame tablebases | KQK KRK KPK, all 4-man pawnless sets (KQKQ KRKR KBKB KBKN KNKN KQKR KQKB KQKN KRKB KRKN KBNK KBBK) and KQKP KRKP KBKP KNKP KPKP; generated by the engine itself, distance to mate in plies, 16.5 MB; probed in the search (exact mate scores) and at the root (shortest win, longest defence), respecting repetitions and the fifty-move rule |
| Parallel search | Lazy SMP: `Threads` 1-16 helper threads sharing the transposition table (2 threads: +68 Elo at equal wall time on a 2-core machine); the result of the deepest completed iteration is played |
| Options | `Hash` (1–1024 MB), `Threads` (1-16), `Clear Hash`, `Move Overhead`, `Infinite Limit`, `OwnBook`, `Book File`, `Book Depth`, `Book Variety`, `Use EGTB`, `EGTB Path` |
| Tools | FEN parse/generate/validate, SAN and UCI move parsing, perft/divide; measurement tools: sampling profiler (`tools/profile.lua`), match runner with fixed nodes / time / clocks, SPRT and an opening suite (`tools/match.lua`), 106-position tactical suite (`tools/tactics.lua`), endgame conversion test (`tools/endgame_test.lua`); data tools: book compiler (`tools/build_book.lua`), tablebase generator / verifier (`tools/gen_egtb.lua`) |

All tunable numbers (evaluation weights, pruning margins, hash size, limits)
live in `config.lua`.

## Testing

```
make test             # full suite, about a minute (lua5.4 tests/run_tests.lua)
make test-quick       # about 10 seconds
make test-python      # analysis-board tests, no Lua or display needed
make test LUA=lua5.3  # run the suite on another interpreter
```

## Project layout

```
fig                      launcher script (finds Lua and runs main.lua)
main.lua                 entry point (UCI / --play / --perft / --bench)
config.lua               every tunable parameter
src/core/                constants, move encoding
src/hashing/             Zobrist keys
src/board/               position (make/unmake), FEN, rules
src/movegen/             Lua move generator, perft
src/evaluation/          evaluation facade, piece-square tables
src/search/              search / SEE / TT facades over the C core, native.lua
                         (builds and loads it), time management, opening book
src/protocol/            UCI, console mode
src/utilities/           UCI and SAN notation
src/native/              fig_core.c (C search core), egtb.c (tablebases),
                         lua_min.h; build/ is created on first use
data/book.bin            compiled opening book (sources in data/book_src/)
data/egtb/               endgame tablebases (*.fgtb)
gui.py, chesslib.py,     Python analysis board
analysis.py, lua_runner.py
assets/pieces/           piece images for the analysis board
tools/                   match runner, profiler, tactical suite, book compiler,
                         tablebase generator, endgame and alpha-beta analysis
tests/                   Lua and Python test suites
benchmarks/              benchmark script
docs/                    documentation; docs/reports/ holds raw measurement output
```

## License

Fig is released under the [MIT License](LICENSE). The piece images in
`assets/pieces/` have their own license: see
[assets/pieces/LICENSE.txt](assets/pieces/LICENSE.txt).
