--- Fig configuration.
-- Every tunable parameter lives here so that nothing in src/ needs editing
-- to adjust engine behaviour. Values are centipawns unless stated otherwise.
-- UCI options (Hash, Move Overhead, ...) override the matching fields at
-- runtime.

local config = {}

config.engine = {
  name = "Fig",
  version = "1.0",
  author = "Fig contributors",
}

-- Transposition table size in megabytes (UCI option "Hash"). The slot count is
-- the largest power of two <= MB * 1024 * 1024 / 32 (the v1.2 formula, kept so
-- the C core searches like v1.2 did); the C table uses 16 bytes per slot.
config.hash_mb = 16
config.hash_mb_min = 1
config.hash_mb_max = 1024
config.threads = 1          -- search threads (UCI "Threads"); 1 keeps searches deterministic
config.threads_max = 16

-- Safety margin (milliseconds) subtracted from every time allocation to
-- account for GUI / pipe latency (UCI option "Move Overhead").
config.move_overhead_ms = 30

-- Pure Lua cannot poll stdin without blocking, so "go infinite" is run as a
-- bounded search; the engine then waits for "stop" before printing bestmove.
-- This is the bound in seconds (UCI option "Infinite Limit").
config.infinite_limit_s = 10

-- Hard cap on search depth and ply. max_ply is compiled into the C core
-- (src/native/fig_core.c, MAX_PLY); the core refuses a different value.
config.max_depth = 64
config.max_ply = 128

-- Opening book (data/book.bin, built by tools/build_book.lua). book_file nil =
-- <project>/data/book.bin. Depth = last game ply at which the book is used;
-- variety 0 = always the highest-weighted move, 100 = proportional to weights.
-- UCI options "OwnBook", "Book File", "Book Depth", "Book Variety".
config.book_file = nil
config.book_depth = 16
config.book_variety = 25

-- Endgame tablebases (data/egtb/*.fgtb, see src/native/egtb.c). nil path =
-- <project>/data/egtb. UCI options "EGTB Path" and "Use EGTB" override these.
-- Missing files are fine: positions without a table are simply searched.
config.egtb_path = nil
config.use_egtb = true

-- Score assigned to a draw (centipawns, side-to-move perspective).
config.contempt = 0

-- Material values (centipawns). King value is irrelevant for evaluation.
config.material = {
  mg = { pawn = 100, knight = 320, bishop = 330, rook = 500, queen = 900 },
  eg = { pawn = 120, knight = 300, bishop = 320, rook = 520, queen = 920 },
}

-- Evaluation feature weights, { middlegame, endgame }.
config.eval = {
  tempo = 8,
  bishop_pair = { 30, 50 },

  -- pawn structure
  doubled_pawn = { -10, -20 },
  isolated_pawn = { -10, -15 },
  backward_pawn = { -8, -10 },
  supported_pawn = { 4, 3 },        -- per relative rank step is added in code
  phalanx_pawn = { 3, 4 },
  center_pawn_attack = { 5, 0 },
  -- passed pawn bonus indexed by relative rank 0..7 (rank 1 .. rank 8)
  passed_pawn_mg = { 0, 5, 10, 20, 35, 60, 100, 0 },
  passed_pawn_eg = { 0, 10, 20, 40, 70, 120, 200, 0 },
  blocked_passer_factor = 0.5,

  -- pieces
  rook_open_file = { 20, 10 },
  rook_semi_open_file = { 10, 5 },
  rook_seventh = { 15, 25 },
  knight_outpost = { 15, 10 },
  knight_outpost_supported = { 10, 5 },
  undeveloped_minor = { -10, 0 },

  -- mobility: bonus per available square above the baseline
  mobility = {
    knight = { 4, 4, 4 },    -- { mg weight, eg weight, baseline squares }
    bishop = { 3, 3, 5 },
    rook   = { 2, 4, 6 },
    queen  = { 1, 2, 10 },
  },

  -- king safety
  shield_front = 10,        -- friendly pawn directly in front of the king
  shield_second = 5,        -- friendly pawn two ranks ahead
  shield_missing = -10,     -- no pawn shield on a file next to the king
  open_file_near_king = -15,
  semi_open_file_near_king = -8,
  attack_weight = { knight = 2, bishop = 2, rook = 3, queen = 5 },
  attack_count_mult = { 0, 0.4, 0.8, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0 },
  attack_penalty_divisor = 4,
  attack_penalty_cap = 400,

  -- threats: a pawn attacking a piece (indexed by victim type N,B,R,Q), a minor
  -- piece attacking a rook or queen
  threat_by_pawn_mg = { [2] = 30, [3] = 30, [4] = 45, [5] = 50 },
  threat_by_pawn_eg = { [2] = 20, [3] = 20, [4] = 30, [5] = 35 },
  threat_minor_major = { 25, 15 },
  -- endgame: weight per square of (enemy king distance - own king distance) to a
  -- passed pawn's stop square, by relative rank 0..7
  passed_king_distance = { 0, 0, 1, 2, 4, 6, 8, 0 },
  no_queen_attack_div = 2,     -- king-attack penalty is divided by this when the attacker has no queen
  drawish_margin = 350,        -- pawnless side ahead by no more than this (non-pawn cp) is scaled to 1/4

  -- endgame knowledge
  mop_up_center = 10,
  mop_up_distance = 4,
  mop_up_margin = 450,         -- minimum endgame material lead (cp) for mop-up to apply
  opposite_bishops_scale = 0.6,
}

-- Search tuning.
config.search = {
  aspiration_window = 30,
  aspiration_min_depth = 5,
  null_move = true,
  null_move_min_depth = 3,
  null_base = 3,                            -- null-move reduction = base + depth // div (+ eval bonus)
  null_div = 4,
  razoring = true,
  razor_margin = 280,                       -- per ply of remaining depth (depth <= 2)
  lmr = true,
  lmr_min_depth = 3,
  lmr_min_moves = 4,
  futility = true,
  futility_margin = { 0, 130, 260, 400 },   -- indexed by remaining depth 1..3
  reverse_futility = true,
  reverse_futility_margin = 110,            -- per ply of depth (depth <= 5)
  check_extension = true,
  use_tt = true,
  delta_margin = 200,
}

return config
