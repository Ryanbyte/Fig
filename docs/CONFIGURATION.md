# Configuration

Every tunable number in Fig lives in [`config.lua`](../config.lua) at the
project root. Nothing in `src/` needs to be edited to change how the engine
behaves. UCI options (see [UCI.md](UCI.md)) override the matching fields at
runtime, so most users never need to touch this file.

Evaluation values are centipawns. Pairs are `{ middlegame, endgame }` and are
blended by game phase (tapered evaluation).

## Engine and resources

| Field | Default | Meaning | UCI option |
|---|---|---|---|
| `engine.name`, `engine.version`, `engine.author` | `Fig`, `1.0`, `Fig contributors` | Reported by `uci` and `--version`. | |
| `hash_mb` (`hash_mb_min`, `hash_mb_max`) | 16 (1, 1024) | Transposition table size. | `Hash` |
| `threads` (`threads_max`) | 1 (16) | Search threads. | `Threads` |
| `move_overhead_ms` | 30 | Latency margin per move. | `Move Overhead` |
| `infinite_limit_s` | 10 | Bound for `go infinite`. | `Infinite Limit` |
| `max_depth` | 64 | Deepest iteration. | |
| `max_ply` | 128 | Compiled into the C core as `MAX_PLY`; the core refuses a different value. Do not change without editing `src/native/fig_core.c`. | |
| `contempt` | 0 | Score of a draw for the side to move. | |

## Opening book and tablebases

| Field | Default | Meaning | UCI option |
|---|---|---|---|
| `book_file` | `nil` = `data/book.bin` | Book path. | `Book File` |
| `book_depth` | 16 | Last ply the book is used at. | `Book Depth` |
| `book_variety` | 25 | Randomness of book choices (0-100). | `Book Variety` |
| `egtb_path` | `nil` = `data/egtb` | Tablebase directory. | `EGTB Path` |
| `use_egtb` | `true` | Probe tablebases. | `Use EGTB` |

## Evaluation (`config.material`, `config.eval`)

* `material.mg` / `material.eg`: piece values.
* Pawn structure: `doubled_pawn`, `isolated_pawn`, `backward_pawn`,
  `supported_pawn`, `phalanx_pawn`, `center_pawn_attack`, passed-pawn tables
  `passed_pawn_mg` / `passed_pawn_eg` (by relative rank), `blocked_passer_factor`,
  `passed_king_distance`.
* Pieces: `bishop_pair`, `rook_open_file`, `rook_semi_open_file`,
  `rook_seventh`, `knight_outpost`, `knight_outpost_supported`,
  `undeveloped_minor`, `mobility` (per piece: mg weight, eg weight, baseline).
* King safety: `shield_front`, `shield_second`, `shield_missing`,
  `open_file_near_king`, `semi_open_file_near_king`, `attack_weight`,
  `attack_count_mult`, `attack_penalty_divisor`, `attack_penalty_cap`,
  `no_queen_attack_div`.
* Threats: `threat_by_pawn_mg` / `_eg`, `threat_minor_major`.
* Endgames: `mop_up_center`, `mop_up_distance`, `mop_up_margin`,
  `opposite_bishops_scale`, `drawish_margin`.
* `tempo`: bonus for the side to move.

## Search (`config.search`)

Switches: `null_move`, `razoring`, `lmr`, `futility`, `reverse_futility`,
`check_extension`, `use_tt`. Margins and thresholds: `aspiration_window`,
`aspiration_min_depth`, `null_move_min_depth`, `null_base`, `null_div`,
`razor_margin`, `lmr_min_depth`, `lmr_min_moves`, `futility_margin`,
`reverse_futility_margin`, `delta_margin`.

## Changing values safely

Any change to evaluation or search parameters changes the search tree, so
the bench node signature test (`tests/search/test_native.lua`) will fail.
That is intended: measure the change first, then update the signature.

```
lua5.4 tools/match.lua --a . --b . --setb search.razor_margin=300 --nodes 3000 --sprt
```

`--seta` / `--setb` override any `config` field for one side of a match
without editing the file. See [TESTING.md](TESTING.md).
