# Changelog

Release notes for Fig. The full engineering history, with the measurement
behind every engine change, is in [docs/DEVLOG.md](docs/DEVLOG.md).

## 1.0 — first release as Fig

The engine formerly developed as *LuaChess* (last version 2.2) is renamed
**Fig** and released as version 1.0. Playing
strength and search behaviour are unchanged from LuaChess 2.2: the bench node
signature is identical and the full test suite passes on Lua 5.4 and 5.3.

### Renamed

* Engine name (`id name Fig 1.0`), author `Fig contributors`, console and
  analysis-board titles, log prefixes (`fig: ...`).
* C core: `src/native/luachess_core.c` → `src/native/fig_core.c`, Lua module
  `fig_core`, build output `src/native/build/fig_core.so`, compile-time switch
  `FIG_NO_THREADS`.
* Tablebase files: `*.lctb` → `*.fgtb`, file magic `LCTB` → `FGTB` (format
  otherwise unchanged; the shipped tables were converted in place).
* Opening book magic `LCBK` → `FGBK`.
* Analysis-board settings file: `~/.luachess_gui.json` → `~/.fig_gui.json`
  (old settings are not migrated).

### Added

* `fig` launcher script: finds Lua 5.4 / 5.3 and runs the engine; GUIs can
  point straight at it. `FIG_LUA` selects an interpreter.
* `Makefile` with `build`, `test`, `test-quick`, `test-python`, `bench`,
  `dist` and `clean` targets.
* Documentation: rewritten README, user guide, UCI reference, configuration
  reference, performance summary, contributing guide.
* `.gitignore` and `.gitattributes`.

### Removed from the release

* `versions/` (source snapshots of v1.2, v2.0 and v2.1 used for
  development matches) and `tools/crosscheck.lua`, which needed the v1.2
  snapshot. `tools/match.lua`, `tools/tactics.lua` and `tools/profile.lua`
  still accept the path of any other checkout to compare against.
* Raw measurement output moved from `docs/` to `docs/reports/`.

## Earlier releases (as LuaChess)

* **2.2:** Lazy SMP parallel search (`Threads`), alpha-beta efficiency analysis.
* **2.1:** opening book, endgame tablebases, Python analysis board, optimisation.
* **2.0:** search core moved to C (about 27× faster, identical search tree).
* **1.2 and earlier:** pure-Lua engine.
