# Performance and strength

All numbers were measured on the development machine (2 cores, Xeon
2.3 GHz, CPU seconds). The full measurement history is in
[DEVLOG.md](DEVLOG.md) and the raw outputs are in [reports/](reports/).

## Speed

Measured on the development machine (2 cores, Xeon 2.3 GHz; CPU seconds;
details in `docs/DEVLOG.md`). Search speed on the 20-position profile set
(`tools/profile.lua --depth 11 --noprof`):

| | v1.2 (pure Lua) | v2.0 / v2.1 (C core) |
|---|---|---|
| all 20 positions | ~70,000 nps | ~1,850,000-1,950,000 nps |
| 12 middlegames | ~68,000 nps | ~1,700,000 nps |
| 8 endgames | ~120,000 nps | ~3,300,000 nps |

The C core searches exactly the same tree as v1.2 did (the bench signature,
28,978 nodes at depth 5, is unchanged and checked by the tests), so the gain
is pure speed: about 27 times more nodes per second. `perft` in
`benchmarks/bench.lua` still measures the Lua move generator (about 1M nps),
which the UCI layer uses for move parsing and game rules; the C generator runs
perft at about 30M nps.

## Alpha-beta efficiency

`lua5.4 tools/ab_analysis.lua --depth 13` compares the search with plain
minimax and with the minimal tree of perfectly ordered alpha-beta
(Knuth & Moore): with about 39 moves per position, minimax needs 4.5e20
leaves at depth 13 and perfect alpha-beta 1.3e11, while the engine searches
about 273,000 nodes per middlegame position (effective branching factor
about 1.7), thanks to null-move pruning, late-move reductions and the
other pruning on top of alpha-beta. 89-91% of cutoffs come from the first
move searched. See `docs/reports/ab_analysis.txt` and `docs/DEVLOG.md`.

With `Threads 2` on a 2-core machine the engine searches about 3 M nodes per
second and scored +68 Elo [+27, +111] against itself on one thread at
100 ms per move.

## Strength testing

`tools/match.lua` plays two versions of the engine against each other inside
one Lua process (each is loaded into its own module namespace):

```
lua5.4 tools/match.lua --a . --b ../fig-previous --nodes 5000 --sprt --concurrency 2
```

Fixed-node (deterministic), fixed-time and simulated-clock games, a suite of
148 hand-written balanced openings played with both colours, pentanomial SPRT
and Elo intervals. See `docs/TESTING.md`.

v2.0 (C core) against v1.2 (pure Lua) at equal CPU time: +58 =2 -0 at
1 s + 0.01 s, +96 =3 -1 at 5 s + 0.05 s, +39 =1 -0 at 20 s + 0.2 s, i.e. at
least about +490 Elo at every time control (95% lower bounds; the scores are
too lopsided for a precise point estimate). Measured with the older runner at
100 ms per move, v1.1 scored +49 =13 -18 (69%, about +140 Elo, +/- 76) against
v1.0. No rating against other engines is claimed.

## Strength work in v1.2

Measured with `tools/match.lua` (engine vs the previous release inside one Lua
process, 4 random opening plies played with both colours, 50-100 ms per move,
single core). Results from A's (old engine's) point of view; Elo is the new
engine's gain:

| Change | Games | Result |
|---|---|---|
| search upgrades (v1.1 -> search part of v1.2) | 40 @ 50 ms | +117 Elo (+/- 106) |
| evaluation terms on top of that | 100 @ 50 ms | +60 Elo (+/- 63) |
| full v1.2 vs v1.1 | 90 @ 50 ms | +62 Elo (+/- 66) |
| full v1.2 vs v1.1 | 44 @ 100 ms | +24 Elo (+/- ~100) |
| mobility ignoring pawn-attacked squares (tried, **not kept**) | 70 @ 50 ms | -40 Elo (+/- 74) |

The error bars are wide (a few dozen games per run on one core), so read this
as "clearly not weaker and probably roughly 50-100 Elo stronger at short time
controls", not as a precise rating. The development sandbox had no Lua 5.4, so
everything was built and measured on a Lua 5.3 interpreter; the code uses only
features common to 5.3 and 5.4.
