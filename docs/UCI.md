# UCI reference

Fig implements the [Universal Chess Interface](https://www.wbec-ridderkerk.nl/html/UCIProtocol.html).
Run `./fig` (or `lua5.4 main.lua`) and talk to it on stdin/stdout. Only UCI
text is written to stdout; diagnostics go to stderr.

## Engine identity

```
id name Fig 2.2
id author Fig contributors
```

Both come from `config.engine` in `config.lua`.

## Commands

| Command | Notes |
|---|---|
| `uci` | Prints `id`, the options below and `uciok`. |
| `isready` | Replies `readyok`. |
| `ucinewgame` | Resets the position, clears the hash table and history. |
| `position startpos [moves ...]` | Moves in UCI long algebraic form (`e2e4`, `e7e8q`). |
| `position fen <fen> [moves ...]` | Malformed FENs are rejected with an `info string`. |
| `go ...` | See below. |
| `stop` | Releases a held `bestmove` after `go infinite` (see Limitations). |
| `ponderhit` | Accepted and ignored (pondering is not supported). |
| `setoption name <name> [value <value>]` | Names are case-insensitive and may contain spaces. Out-of-range values are clamped. |
| `quit` | Exits (also on end of input). |
| `d` / `display` | *Extension:* prints the board, FEN and hash. |
| `eval` | *Extension:* static evaluation, side-to-move perspective, in centipawns. |
| `perft <depth>` | *Extension:* perft divide on the current position (also `go perft <depth>`). |

Unknown commands get `info string unknown command: ...`; the engine never
exits on bad input.

### `go` parameters

| Parameter | Supported |
|---|---|
| `wtime btime winc binc movestogo` | yes (clock games; time management in `src/search/timeman.lua`) |
| `movetime <ms>` | yes |
| `depth <n>` | yes (1-64) |
| `nodes <n>` | yes (always single-threaded, so results are repeatable) |
| `infinite`, `ponder`, bare `go` | bounded by the `Infinite Limit` option; `bestmove` is then held until `stop` |
| `mate` | parsed, treated as an ordinary search |
| `searchmoves` | no |

The opening book is consulted only for clock games and `go movetime`, never
for `go depth`, `go nodes` or `go infinite`, so analysis always shows a
searched evaluation.

### Search output

```
info depth 12 score cp 34 nodes 1843021 nps 1902134 time 969 hashfull 112 pv e2e4 e7e5 g1f3
bestmove e2e4 ponder e7e5
```

Mate scores are reported as `score mate N` (negative when Fig is being
mated). Tablebase positions are scored with exact mate distances; when a
tablebase move is played directly at the root, `bestmove` may come without
`info` lines.

## Options

| Option | Type | Default | Range | Description |
|---|---|---|---|---|
| `Hash` | spin | 16 | 1-1024 | Transposition table size in MB. |
| `Threads` | spin | 1 | 1-16 | Search threads (Lazy SMP). 1 keeps searches deterministic; set to the number of cores for strength. |
| `Clear Hash` | button | | | Empties the transposition table. |
| `Move Overhead` | spin | 30 | 0-5000 | Milliseconds subtracted from every time allocation for GUI / network latency. |
| `Infinite Limit` | spin | 10 | 1-3600 | Seconds a `go infinite` / `go ponder` search runs before it stops on its own. |
| `OwnBook` | check | true | | Use the built-in opening book. |
| `Book File` | string | `<default>` | | Path of the book; `<default>` = `data/book.bin`. |
| `Book Depth` | spin | 16 | 0-100 | Last game ply at which the book is used. |
| `Book Variety` | spin | 25 | 0-100 | 0 = always the best-weighted move, 100 = proportional to the weights. |
| `Use EGTB` | check | true | | Probe the endgame tablebases. |
| `EGTB Path` | string | `<default>` | | Directory of the `.fgtb` tables; `<default>` = `data/egtb`. |

Defaults come from `config.lua` (see [CONFIGURATION.md](CONFIGURATION.md)).

## Limitations

* A `stop` sent during a search is read only after the search ends (standard
  Lua cannot read stdin without blocking). Use time, depth or node limits.
* `go infinite` is bounded by `Infinite Limit`.
* No pondering, no `searchmoves`, no MultiPV.
* Single-threaded searches measure CPU time; with `Threads` > 1 the wall clock
  is used.

## Example session

```
> uci
< id name Fig 2.2
< ...
< uciok
> setoption name Threads value 2
> setoption name Hash value 128
> isready
< readyok
> position startpos moves e2e4 c7c5
> go wtime 60000 btime 60000 winc 1000 binc 1000
< info depth 1 ...
< bestmove g1f3 ponder d7d6
> quit
```
