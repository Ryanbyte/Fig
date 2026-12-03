# Fig user guide

This guide covers everything you can do with Fig once it is installed. For
installation see the [README](../README.md); for the UCI command and option
reference see [UCI.md](UCI.md); for tuning see [CONFIGURATION.md](CONFIGURATION.md).

- [Running Fig](#running-fig)
- [Using Fig with a chess GUI](#using-fig-with-a-chess-gui)
- [Console mode](#console-mode)
- [Analysis board (Python GUI)](#analysis-board-python-gui)
- [Opening book](#opening-book)
- [Endgame tablebases](#endgame-tablebases)
- [Limitations](#limitations)
- [Troubleshooting](#troubleshooting)

## Running Fig

```
./fig                          # UCI engine on stdin/stdout
./fig --play                   # play White against the engine in a terminal
./fig --play --black --time 5000
./fig --perft 5 [fen]          # perft divide
./fig --bench [depth]          # benchmark
./fig --version | --help
```

`./fig` is a small shell launcher that runs `main.lua` with the first Lua
5.4 or 5.3 interpreter it finds (`lua5.4`, `lua54`, `lua5.3`, `lua53`,
`lua`). Set `FIG_LUA=/path/to/lua` to choose one. Running
`lua5.4 main.lua ...` directly works exactly the same.

The first search compiles the C core into `src/native/build/` (about a
second, once; again only when the C source changes). Run `make build` to do
this ahead of time, for example when packaging. Compiler output goes to
`src/native/build/build.log` and a one-line note to stderr, never to stdout.

## Using Fig with a chess GUI

Fig speaks UCI, so it works with any UCI GUI (Arena, Cute Chess, BanksiaGUI,
Scid vs PC, En Croissant, ...). Add a new UCI engine and point it at the
`fig` launcher in the Fig folder (use the absolute path). Diagnostics go to
stderr; only UCI text goes to stdout.

Recommended settings: `Threads` = number of cores (or one less), `Hash` = 64-256
MB. Leave `OwnBook` and `Use EGTB` on.

On Windows there is no automatic build of the C core: compile
`src/native/fig_core.c` into `src/native/build/fig_core.dll` against your
Lua DLL, and point the GUI at a `.bat` file that runs `lua main.lua`.

## Console mode

`./fig --play` shows the board and accepts SAN (`Nf3`, `exd5`,
`O-O`, `e8=Q`) or UCI (`g1f3`) moves. Commands: `board fen undo new flip
time <ms> depth <n> hint eval help quit`. Options: `--black`, `--fen "<fen>"`,
`--time <ms>`, `--depth <n>`.

## Analysis board (Python GUI)

```
python3 gui.py
```

A dark **analysis board** for the engine (no bots, no clocks).

* **Board:** move either side by drag or click, step through moves (buttons,
  Left / Right / Home / End), play a different move mid-line to branch, Undo,
  Reset, Flip, six themes, eval bar, captured pieces, legal-move dots, last-move
  and check highlights, right-click marks and right-drag arrows.
* **Rendering:** the board is drawn in layers and only what changed is
  redrawn: dragging and move animation move a single canvas item instead of
  rebuilding the ~250-item board on every mouse event or frame. A lifted piece
  is enlarged with a shadow and the target square is outlined; moves slide
  with a 160 ms ease-out; the eval bar glides to new values.
* **Live engine:** switch *Engine* on to get the evaluation, depth, nodes,
  nodes/s and best line (SAN) for the position shown, plus a best-move arrow.
  **Depth is adjustable from 1 to 64** (the engine's `max_depth`) with an
  optional time limit (No limit, 2 s ... 5 min). *Apply* restarts the search
  with new settings; *Stop* aborts it.
* **Stopping deep searches:** the Lua engine cannot be interrupted, so the GUI
  stops a running search by restarting the engine process (the hash table is
  lost, nothing else). Moving to another position, turning the engine off or
  pressing Stop therefore never makes you wait for a depth-30 search to end.
* **Game Review:** pick any depth 1-64 and a per-position time cap, then every
  position is searched and each move is labelled Brilliant, Great, Best,
  Excellent, Good, Book, Inaccuracy, Mistake, Miss or Blunder (from the change
  in win chance). You get accuracy per side, an estimated rating, counts, an
  evaluation graph (click to jump), board badges, "Best was ..." hints and the
  opening name. A progress bar with Cancel is shown while it runs.
* **Games:** import PGN or FEN (paste or file), copy FEN, copy / save PGN with
  `[%eval]` comments after a review. Settings are kept in
  `~/.fig_gui.json`.

Deep searches still take a while: with the C core depth 20+ can take tens of
seconds per position, so for Game Review a time cap (default 10 s) remains
sensible unless you really want every position searched to full depth.

Lua loads automatically: a system Lua 5.4 is used if present, otherwise the
embedded Lua from the `lupa` package (`lua_runner.py` makes lupa's Lua symbols
visible to the engine's C module; this path could not be tested on the
development machine, so if the C core fails to load under lupa, install a
system Lua 5.4) (installed with pip on first run, as is
`Pillow`). `python3 gui.py --lua /path/to/lua` forces a specific Lua. On Linux
you may need `python3-tk`.

Notes: the engine has no MultiPV, so one best line is shown; Great / Brilliant
are heuristics, not any particular site's exact algorithm. The GUI switches the
engine's opening book off (analysis wants a searched evaluation); the
tablebases stay on, so endgame evaluations are exact.

Code layout: `gui.py` (Tk interface), `chesslib.py` (board model, SAN, UCI
engine wrapper), `analysis.py` (score maths, classification, openings, PGN).
Python tests (no Lua or display needed):
`python3 -m unittest discover -s tests/python -p "test_*.py"`

## Opening book

```
lua5.4 tools/build_book.lua --filter      # recompile data/book.bin (about a minute)
```

The sources in `data/book_src/*.txt` are PGN-style move lists in SAN, one
line per variation, written by hand; a mark sets a move's weight (`!` 30,
none 10, `!?` 4, `?` 0 = known but never played, used for the opponent's
sidelines). Weights are priorities, not game statistics. Where a move in a
position is marked `!`, unmarked moves beside it count as `!?`. The compiler
replays every move with the engine's move generator (an illegal move stops
the build with file and line) and `--filter` searches the end of every line
to depth 11, giving weight 1 to lines that end worse than -40 cp for White
or -80 cp for Black; the report is `docs/reports/book_filter_report.txt`.

UCI options: `OwnBook` (default on), `Book File` (`<default>` =
`data/book.bin`), `Book Depth` (plies, default 16), `Book Variety` (0 =
always the best-weighted move, 100 = proportional to the weights; default
25). A missing or broken book file just means no book.

## Endgame tablebases

```
lua5.4 tools/gen_egtb.lua                 # (re)generate missing tables, about 4.5 minutes
lua5.4 tools/gen_egtb.lua --verify        # re-check every position (about 30 minutes)
lua5.4 tools/endgame_test.lua             # do won endings get won? (EGTB on vs off)
```

`data/egtb/*.fgtb` holds 20 tables (exact sizes in `docs/DEVLOG.md`;
17,267,949 bytes in total). They store the distance to mate in plies for
every position, are compressed in 16 KB blocks and load lazily, one block at
a time. The engine probes them at every search node with at most four men
(no castling rights, no capturable en-passant pawn) and returns exact mate
scores; at the root it plays the table's best move directly unless a
repetition or the fifty-move rule could change the result. Against perfect
tablebase defence, the engine converted 270 of 270 random won positions with
the tables (always by the shortest mate) and 217 of 270 without them
(KBNK 0/30, KQKR 16/30). UCI options: `Use EGTB` (default on), `EGTB Path`
(`<default>` = `data/egtb`). Missing tables simply mean no probing.

## Limitations

These come from the Lua front end and were kept unchanged when the search
moved to C (reading stdin is still done in Lua):

* **The engine cannot be interrupted while it thinks.** Standard Lua has no
  non-blocking stdin read, so a `stop` sent during a search is only read once
  the search ends. Use `go movetime`, clock-based or `go depth` searches.
* **`go infinite` / `go ponder` are bounded.** The search runs for at most
  `Infinite Limit` seconds (default 10), then the engine holds the `bestmove`
  line until it receives `stop` (or `quit`/EOF). A bare `go` is treated the same
  way.
* **Time is CPU time** (`os.clock` in Lua, `clock()` in C: the same clock).
  It tracks wall-clock time closely while the process is busy searching.
* No pondering, no `searchmoves`.
* `Threads` defaults to 1 so that searches are repeatable; set it to the
  number of cores (or one less) for strength. With more than one thread,
  time is measured on the wall clock.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `fig: no Lua interpreter found` | Install Lua 5.4 (`apt install lua5.4`, `brew install lua`) or set `FIG_LUA`. |
| `could not compile the C search core` | Install a C compiler (`gcc`, `clang`, or Xcode command-line tools on macOS). See `src/native/build/build.log`. `CC` is honoured. |
| GUI says the engine did not respond | Make sure the GUI runs `fig` with an absolute path, and run `./fig` once by hand so the core is built. |
| Search does not stop on `stop` | Expected: see [Limitations](#limitations). Use time or depth limits. |
| No book / tablebase moves | Check `OwnBook` / `Use EGTB` and the `Book File` / `EGTB Path` options; missing files are silently ignored. |
| Analysis board will not start on Linux | Install Tk: `apt install python3-tk`. |
