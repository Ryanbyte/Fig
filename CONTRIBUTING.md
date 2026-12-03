# Contributing to Fig

Thanks for helping. Fig has one rule above all others: **nothing counts as an
improvement until it is measured.**

## Setup

```
sudo apt install lua5.4 lua5.3 build-essential python3-tk   # or brew install lua
make build
make test-quick
```

## Before you open a pull request

1. `make test` passes on Lua 5.4, and `make test LUA=lua5.3` passes too (the
   code uses only features common to both).
2. `make test-python` passes if you touched `gui.py`, `chesslib.py` or
   `analysis.py`.
3. stdout stays pure UCI: diagnostics go to stderr only.

## Changing the engine

* **Speed-only changes** (same search tree) must keep the bench node
  signature in `tests/search/test_native.lua` unchanged.
* **Changes to search or evaluation** change the signature. Measure them with
  the match runner against the unchanged engine, for example:

  ```
  git worktree add ../fig-base HEAD
  lua5.4 tools/match.lua --a . --b ../fig-base --nodes 5000 --sprt --concurrency 2
  ```

  If the change is kept, update the signature and record the result
  (games, W/D/L, Elo interval, SPRT verdict) in `docs/DEVLOG.md`, including
  changes that were tried and rejected.
* Tunable numbers belong in `config.lua`, not in `src/`.
* `MAX_PLY` in `src/native/fig_core.c` must match `config.max_ply`.

## Data files

* Opening book: edit `data/book_src/*.txt`, then
  `lua5.4 tools/build_book.lua --filter` (about a minute).
* Tablebases: `lua5.4 tools/gen_egtb.lua` regenerates missing tables;
  `--verify` re-checks every position (about 30 minutes).

## Layout and style

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the design and
[docs/TESTING.md](docs/TESTING.md) for the tools. Match the surrounding code:
two-space indentation in Lua and C, four in Python, and no new runtime
dependencies for the engine itself.
