/*
 * fig_core: the Fig search core in C.
 *
 * Board representation, move generation, make/unmake, static exchange
 * evaluation, static evaluation, transposition table and the PVS search all
 * live here. Everything else (UCI, FEN, SAN, rules, opening book, time
 * allocation, configuration, tests) stays in Lua. The Lua side passes the
 * configuration, the Zobrist keys and the material+PST tables once (init),
 * then a position per call; the C side never modifies Lua data.
 *
 * Conventions shared with the Lua code (src/core/constants.lua):
 *   10x12 mailbox, board[1..120], playable squares 21..98, padding = 13;
 *   pieces 1..6 white P N B R Q K, 7..12 black; move = packed integer
 *   (from | to << 7 | promo << 14 | flags). Index 0 of the board array is
 *   padding too (a knight jump from a1 reads board[0]).
 *
 * The first version of this file is a faithful port of the v1.2 Lua engine:
 * same move order, same pruning, same table sizes and replacement rules, same
 * integer arithmetic (Lua's floor division // and floor() are reproduced with
 * fdiv/floor, never C's truncating division), so a fixed-depth search visits
 * exactly the same nodes as the Lua engine did. tests/search/test_native.lua
 * checks the bench node signatures.
 *
 * All state is in an Engine struct allocated per luaopen call, so two engines
 * loaded from the same file (tools/match.lua with config overrides) do not
 * share anything.
 */
#include "lua_min.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifndef FIG_NO_THREADS
#include <pthread.h>
#endif

typedef int64_t i64;
typedef uint64_t u64;
typedef uint32_t u32;

#define MAX_PLY 128               /* config.max_ply (checked at init) */
#define PLY_SLOTS (MAX_PLY + 10)
#define MAX_MOVES 256

#define F_CAP (1 << 17)
#define F_EP (1 << 18)
#define F_DBL (1 << 19)
#define F_CASTLE (1 << 20)

#define MATE 32000
#define INF 32500
#define MATE_BOUND (MATE - 256)

#define LOWER 1
#define UPPER 2
#define EXACT 3

#define HIST_MAX 16384
#define BAD_CAPTURE (-25000)
#define ECACHE (1 << 16)
#define EMASK (ECACHE - 1)
#define CONT_SIZE (768 * 768)
#define MAX_THREADS 16
#define HIST_SIZE (13 * 128 + 1)
#define PCACHE (1 << 13)          /* pawn-structure cache entries */

static const int PTYPE[14] = {0, 1, 2, 3, 4, 5, 6, 1, 2, 3, 4, 5, 6, 0};
static const int PCOLOR[14] = {-1, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, -2};
static const int KN[8] = {21, 19, 12, 8, -8, -12, -19, -21};
static const int KG[8] = {10, -10, 1, -1, 11, 9, -9, -11};
static const int BD[4] = {11, 9, -9, -11};
static const int RD[4] = {10, -10, 1, -1};
static const int VICTIM[7] = {0, 1, 3, 3, 5, 9, 10};       /* MVV-LVA, by type */
static const int VALUE[7] = {0, 100, 320, 330, 500, 900, 0}; /* delta pruning / SEE gate */
static const int SEE_VAL[7] = {0, 100, 320, 330, 500, 900, 20000};

/* Lua floor division for ints */
static inline int fdiv(int a, int b) {
  int q = a / b;
  if ((a % b != 0) && ((a < 0) != (b < 0))) q--;
  return q;
}

/* ------------------------------------------------------------------------- */
/* engine state                                                               */
/* ------------------------------------------------------------------------- */

typedef struct {
  /* search parameters (config.search) */
  int aspiration_window, aspiration_min_depth;
  int null_move, null_move_min_depth, null_base, null_div;
  int razoring, razor_margin;
  int lmr, lmr_min_depth, lmr_min_moves;
  int futility, futility_margin[4];
  int reverse_futility, reverse_futility_margin;
  int check_extension, use_tt, delta_margin;
  int contempt, max_depth;

  /* evaluation parameters (config.eval / config.material) */
  int tempo, bishop_pair_mg, bishop_pair_eg;
  int doubled_mg, doubled_eg, isolated_mg, isolated_eg, backward_mg, backward_eg;
  int supported_mg, supported_eg, phalanx_mg, phalanx_eg, center_atk_mg, center_atk_eg;
  int passed_mg[8], passed_eg[8];
  double blocked_factor;
  int rook_open_mg, rook_open_eg, rook_semi_mg, rook_semi_eg, rook_7th_mg, rook_7th_eg;
  int outpost_mg, outpost_eg, outpost_sup_mg, outpost_sup_eg, undev_mg, undev_eg;
  int mob_mg[6], mob_eg[6], mob_base[6];         /* by piece type 2..5 */
  int shield_front, shield_second, shield_missing, open_near_king, semi_near_king;
  int attack_w[6];                                /* by piece type 2..5 */
  double attack_mult[9];
  double attack_div;
  int attack_cap;
  int tp_mg[6], tp_eg[6];                         /* threat by pawn, victim type 2..5 */
  int tm_mg, tm_eg;
  int pkd[8];
  int noqueen_div, drawish_margin;
  int mop_center, mop_distance, mop_margin;
  double opp_bishops;
  int eg_val[6];                                  /* endgame material by type 1..5 */
  int vmg[13][121], veg[13][121];                 /* material + PST, black negative */
} Params;

/*
 * Everything the evaluation derives from the pawns alone, cached by pawn key.
 * The entry is a pure function of the pawn placement (and the constant
 * parameters), so the cache can never return a stale value and needs no
 * clearing; a lookup gives exactly what recomputation would.
 */
typedef struct PawnEntry {
  u64 key;
  int valid;
  int pcount[2][10];            /* pawns per file (index = file + 1, 0 and 9 empty) */
  int rmin[2][10];              /* least advanced pawn per file (relative rank), 8 if none */
  int rank1[2];                 /* pawns on the relative 2nd rank (for rook on the 7th) */
  int mg[2], eg[2];             /* isolated/backward/supported/phalanx/centre/doubled */
  int npass[2], pass_sq[2][8];  /* passed pawns */
} PawnEntry;

typedef struct Engine {
  Params P;

  /* Zobrist keys */
  u64 zp[13][121], zside, zcastle[16], zep[9];

  /* position */
  int board[121];
  int side, castle, ep, half;
  u64 hash;
  int ksq[2];
  int count[13];
  /* incrementally maintained: piece lists, material + PST sums, pawn key */
  int plist[13][16], pidx[121];
  int psq_mg, psq_eg;
  u64 pkey;
  int n;                       /* moves made since the position was set up */
  int cap;                     /* allocated length of the arrays below */
  u64 *hist;                   /* hist[1..n+1]: hash after each move */
  int *u_move, *u_cap, *u_castle, *u_ep, *u_half;

  /* transposition table */
  u64 *tt_key, *tt_data;
  u64 tt_size, tt_mask;
  int tt_age;

  /* evaluation cache */
  u64 ec_k[ECACHE];
  int ec_v[ECACHE];

  /* pawn-structure cache (see PawnEntry) */
  struct PawnEntry *pcache;

  /* evaluation scratch (index 0 = white, 1 = black) */
  unsigned char zone[2][121];
  int atk_units[2], atk_count[2];

  /* search state */
  i64 nodes;
  /* alpha-beta statistics (counters only; they never influence the search) */
  i64 st_inner, st_qnodes, st_fh, st_fh1, st_fh_idx, st_gen, st_ttcut, st_nullcut, st_rfp, st_lmp, st_researches;
  int stopped, can_stop;
  clock_t start_clock;
  double soft_ms, hard_ms;     /* < 0: none */
  i64 node_limit;              /* < 0: none */
  int root_hint;
  int moves[PLY_SLOTS][MAX_MOVES], scores[PLY_SLOTS][MAX_MOVES];
  int killers[PLY_SLOTS][2];
  int pv[PLY_SLOTS][PLY_SLOTS], pv_len[PLY_SLOTS];
  int history[HIST_SIZE], counter[HIST_SIZE];
  int cur_key[PLY_SLOTS], cur_ck[PLY_SLOTS], evals[PLY_SLOTS];
  int quiets[PLY_SLOTS][MAX_MOVES], quiets_ck[PLY_SLOTS][MAX_MOVES];
  int *cont1, *cont2;
  int LMR[65][65];
  int sq64[121];
  int scratch[MAX_MOVES];

  /* endgame tablebases (egtb.c) */
  struct TBState *tb;

  /* info callback during go() */
  lua_State *L;
  int info_idx;                /* stack index of the info function, 0 = none */

  /* Lazy SMP (see the section "parallel search") */
  int nthreads;                /* threads per search, 1 = this engine only */
  int is_helper, thread_id;
  volatile int *smp_stop;      /* helpers: set by the main thread to end the search */
  int use_wall;                /* time with the wall clock (several threads share the CPU clock) */
  double start_wall;
  int go_max_depth;
  struct Engine *helpers[MAX_THREADS];
  volatile int smp_stop_flag;
  int done_depth, done_score, done_pv[PLY_SLOTS], done_pv_n;   /* helpers: last completed iteration */
} Engine;

/* ------------------------------------------------------------------------- */
/* position                                                                   */
/* ------------------------------------------------------------------------- */

static u64 ep_key(Engine *e, int ep, int side) {
  const int *b = e->board;
  if (ep == 0) return 0;
  if (side == 0) {
    if (b[ep - 9] == 1 || b[ep - 11] == 1) return e->zep[ep % 10];
  } else {
    if (b[ep + 9] == 7 || b[ep + 11] == 7) return e->zep[ep % 10];
  }
  return 0;
}

/*
 * NEAR_KNIGHT / NEAR_KING[b - a + 120]: 1 if a knight / king on a attacks b.
 * LINE_DIR is defined further down with make_fast().
 */
static unsigned char NEAR_KNIGHT[241], NEAR_KING[241];
static int LINE_DIR[241];

/*
 * Is square sq attacked by side `by`? Works from the attacker's piece lists:
 * pawns by two board lookups, the king and knights by a table lookup on the
 * square difference, and each slider only when LINE_DIR says it is on a
 * matching line with sq, by walking the squares between. A middlegame side
 * has at most a handful of sliders, so this replaces eight ray scans from sq
 * by a few table lookups and one short walk. Same result as the ray scan.
 */
static int attacked(const Engine *e, int sq, int by) {
  const int *b = e->board;
  const int *l;
  int off = by * 6, i, n;
  if (by == 0) {
    if (b[sq - 9] == 1 || b[sq - 11] == 1) return 1;
  } else {
    if (b[sq + 9] == 7 || b[sq + 11] == 7) return 1;
  }
  if (NEAR_KING[sq - e->ksq[by] + 120]) return 1;
  l = e->plist[2 + off]; n = e->count[2 + off];
  for (i = 0; i < n; i++) if (NEAR_KNIGHT[sq - l[i] + 120]) return 1;
  for (int p = 3; p <= 5; p++) {                   /* bishop, rook, queen */
    l = e->plist[p + off]; n = e->count[p + off];
    for (i = 0; i < n; i++) {
      int s = l[i], d = LINE_DIR[sq - s + 120], t;
      if (d == 0) continue;
      if (p != 5 && ((d == 9 || d == -9 || d == 11 || d == -11) != (p == 3))) continue;
      t = s + d;
      while (t != sq && b[t] == 0) t += d;
      if (t == sq) return 1;
    }
  }
  return 0;
}

static inline int in_check(Engine *e) {
  return attacked(e, e->ksq[e->side], 1 - e->side);
}

/*
 * Piece-list and incremental-sum maintenance. Every change of the board goes
 * through these three helpers, which keep count[], the piece lists, the
 * material + PST sums and the pawn key in step. The order inside a piece list
 * is irrelevant: every use of the lists is an order-independent sum.
 */
static inline void pl_add(Engine *e, int p, int sq) {
  int k = e->count[p]++;
  e->plist[p][k] = sq;
  e->pidx[sq] = k;
  e->psq_mg += e->P.vmg[p][sq];
  e->psq_eg += e->P.veg[p][sq];
  if (p == 1 || p == 7) e->pkey ^= e->zp[p][sq];
}

static inline void pl_remove(Engine *e, int p, int sq) {
  int k = e->pidx[sq], last = --e->count[p];
  int moved = e->plist[p][last];
  e->plist[p][k] = moved;
  e->pidx[moved] = k;
  e->psq_mg -= e->P.vmg[p][sq];
  e->psq_eg -= e->P.veg[p][sq];
  if (p == 1 || p == 7) e->pkey ^= e->zp[p][sq];
}

static inline void pl_move(Engine *e, int p, int from, int to) {
  int k = e->pidx[from];
  e->plist[p][k] = to;
  e->pidx[to] = k;
  e->psq_mg += e->P.vmg[p][to] - e->P.vmg[p][from];
  e->psq_eg += e->P.veg[p][to] - e->P.veg[p][from];
  if (p == 1 || p == 7) e->pkey ^= e->zp[p][from] ^ e->zp[p][to];
}

static const int CASTLE_MASK_SQ[6][2] = {{21, 15 & ~2}, {28, 15 & ~1}, {25, 15 & ~3},
                                         {91, 15 & ~8}, {98, 15 & ~4}, {95, 15 & ~12}};
static int castle_mask[121];

static void unmake(Engine *e) {
  int n = e->n;
  int m = e->u_move[n];
  int *b = e->board;
  int from = m & 127, to = (m >> 7) & 127, promo = (m >> 14) & 7;
  int side = 1 - e->side;
  int piece, captured;
  if (promo != 0) {
    int promoted = promo + 6 * side;
    piece = 1 + 6 * side;
    pl_remove(e, promoted, to);
    pl_add(e, piece, from);
  } else {
    piece = b[to];
    pl_move(e, piece, to, from);
  }
  b[from] = piece;
  captured = e->u_cap[n];
  if (m & F_EP) {
    int cs = side == 0 ? to - 10 : to + 10;
    b[to] = 0;
    b[cs] = captured;
    pl_add(e, captured, cs);
  } else {
    b[to] = captured;
    if (captured != 0) pl_add(e, captured, to);
  }
  if (m & F_CASTLE) {
    int rook = 4 + 6 * side;
    if (to > from) { b[from + 3] = rook; b[from + 1] = 0; pl_move(e, rook, from + 1, from + 3); }
    else { b[from - 4] = rook; b[from - 1] = 0; pl_move(e, rook, from - 1, from - 4); }
  }
  if (piece == 6 || piece == 12) e->ksq[side] = from;
  e->castle = e->u_castle[n];
  e->ep = e->u_ep[n];
  e->half = e->u_half[n];
  e->hash = e->hist[n];
  e->side = side;
  e->n = n - 1;
}

/* make a pseudo-legal move without verifying legality (caller knows it is legal) */
static void make_unchecked(Engine *e, int m) {
  int *b = e->board;
  int from = m & 127, to = (m >> 7) & 127, promo = (m >> 14) & 7;
  int side = e->side;
  int piece = b[from];
  int n = e->n + 1;
  int captured, placed, newep, them, castle;
  u64 h = e->hash;

  e->u_move[n] = m;
  e->u_castle[n] = e->castle;
  e->u_ep[n] = e->ep;
  e->u_half[n] = e->half;

  if (e->ep != 0) h ^= ep_key(e, e->ep, side);
  h ^= e->zcastle[e->castle];

  b[from] = 0;
  h ^= e->zp[piece][from];

  if (m & F_EP) {
    int cs = side == 0 ? to - 10 : to + 10;
    captured = b[cs];
    b[cs] = 0;
    h ^= e->zp[captured][cs];
    pl_remove(e, captured, cs);
  } else {
    captured = b[to];
    if (captured != 0) {
      h ^= e->zp[captured][to];
      pl_remove(e, captured, to);
    }
  }
  e->u_cap[n] = captured;

  placed = piece;
  if (promo != 0) {
    placed = promo + 6 * side;
    pl_remove(e, piece, from);
    pl_add(e, placed, to);
  } else {
    pl_move(e, piece, from, to);
  }
  b[to] = placed;
  h ^= e->zp[placed][to];

  if (m & F_CASTLE) {
    int rook = 4 + 6 * side, rf, rt;
    if (to > from) { rf = from + 3; rt = from + 1; } else { rf = from - 4; rt = from - 1; }
    b[rf] = 0;
    b[rt] = rook;
    h ^= e->zp[rook][rf] ^ e->zp[rook][rt];
    pl_move(e, rook, rf, rt);
  }
  if (piece == 6 || piece == 12) e->ksq[side] = to;

  castle = e->castle & castle_mask[from] & castle_mask[to];
  e->castle = castle;
  h ^= e->zcastle[castle];

  newep = (m & F_DBL) ? (from + to) / 2 : 0;
  e->ep = newep;
  them = 1 - side;
  if (newep != 0) h ^= ep_key(e, newep, them);
  h ^= e->zside;

  if (piece == 1 || piece == 7 || captured != 0) e->half = 0; else e->half++;

  e->side = them;
  e->n = n;
  e->hash = h;
  e->hist[n + 1] = h;
}

/* make a pseudo-legal move; returns 0 (and undoes it) if it leaves the king attacked */
static int make(Engine *e, int m) {
  int side = e->side;
  make_unchecked(e, m);
  if (attacked(e, e->ksq[side], 1 - side)) {
    unmake(e);
    return 0;
  }
  return 1;
}

/*
 * LINE_DIR[b - a + 120]: the king/queen direction leading from square a to
 * square b along a line, 0 if they are not on a common rank, file or diagonal.
 * In the 10-wide mailbox every on-board difference belongs to one direction.
 * (Declared above, with attacked().)
 */

/*
 * Same result as make(), but cheaper for the common case. When the side to
 * move is not in check, a move by a piece other than the king (and not en
 * passant) can only be illegal if that piece is pinned to its king: it stands
 * on a line with the king, nothing is between them, an enemy slider of the
 * right kind is behind it, and the move leaves that line. That is checked with
 * one or two ray walks instead of a full attack test after the move. Illegal
 * moves are rejected before anything is changed. King moves, en passant,
 * castling and positions in check use the full test.
 */
static int make_fast(Engine *e, int m, int incheck) {
  int *b = e->board;
  if (!incheck && !(m & (F_EP | F_CASTLE))) {
    int from = m & 127, piece = b[from];
    if (piece != 6 && piece != 12) {
      int ksq = e->ksq[e->side];
      int d = LINE_DIR[from - ksq + 120];
      if (d != 0) {
        int s = ksq + d;
        while (s != from && b[s] == 0) s += d;
        if (s == from) {
          int p, diag = d == 9 || d == -9 || d == 11 || d == -11;
          s = from + d;
          while (b[s] == 0) s += d;
          p = b[s];
          if (e->side == 0 ? (diag ? (p == 9 || p == 11) : (p == 10 || p == 11))
                           : (diag ? (p == 3 || p == 5) : (p == 4 || p == 5))) {
            int to = (m >> 7) & 127;
            if (LINE_DIR[to - ksq + 120] != d) return 0;   /* pinned piece leaves the pin line */
          }
        }
      }
      make_unchecked(e, m);
      return 1;
    }
  }
  return make(e, m);
}

static void make_null(Engine *e) {
  int n = e->n + 1;
  u64 h = e->hash;
  e->u_move[n] = 0;
  e->u_castle[n] = e->castle;
  e->u_ep[n] = e->ep;
  e->u_half[n] = e->half;
  e->u_cap[n] = 0;
  if (e->ep != 0) h ^= ep_key(e, e->ep, e->side);
  h ^= e->zside;
  e->ep = 0;
  e->half++;
  e->side = 1 - e->side;
  e->n = n;
  e->hash = h;
  e->hist[n + 1] = h;
}

static void unmake_null(Engine *e) {
  int n = e->n;
  e->ep = e->u_ep[n];
  e->half = e->u_half[n];
  e->hash = e->hist[n];
  e->side = 1 - e->side;
  e->n = n - 1;
}

static int is_repetition(Engine *e) {
  int n = e->n, lo = n + 1 - e->half, i;
  u64 h = e->hash;
  if (lo < 1) lo = 1;
  for (i = n - 1; i >= lo; i -= 2)
    if (e->hist[i] == h) return 1;
  return 0;
}

static int has_non_pawn_material(Engine *e) {
  const int *c = e->count;
  if (e->side == 0) return c[2] + c[3] + c[4] + c[5] > 0;
  return c[8] + c[9] + c[10] + c[11] > 0;
}

/* ------------------------------------------------------------------------- */
/* move generation (same order as src/movegen/movegen.lua)                    */
/* ------------------------------------------------------------------------- */

#define PQ (5 << 14)
#define PR (4 << 14)
#define PB (3 << 14)
#define PN (2 << 14)

static int generate(Engine *e, int *list) {
  const int *b = e->board;
  int side = e->side, enemy = 1 - side, ep = e->ep;
  int dir = side == 0 ? 10 : -10;
  int n = 0, sq, i, k;
  for (sq = 21; sq <= 98; sq++) {
    int p = b[sq], pt;
    if (PCOLOR[p] != side) continue;
    pt = PTYPE[p];
    if (pt == 1) {
      int t1 = sq + dir, r = sq / 10 - 2, c;
      int promoting = side == 0 ? (r == 6) : (r == 1);
      int start = side == 0 ? (r == 1) : (r == 6);
      if (b[t1] == 0) {
        if (promoting) {
          int base = sq | (t1 << 7);
          list[n] = base | PQ; list[n + 1] = base | PR; list[n + 2] = base | PB; list[n + 3] = base | PN;
          n += 4;
        } else {
          list[n++] = sq | (t1 << 7);
          if (start) {
            int t2 = t1 + dir;
            if (b[t2] == 0) list[n++] = sq | (t2 << 7) | F_DBL;
          }
        }
      }
      c = sq + dir - 1;
      for (k = 0; k < 2; k++, c += 2) {
        int q = b[c];
        if (PCOLOR[q] == enemy) {
          int base = sq | (c << 7) | F_CAP;
          if (promoting) {
            list[n] = base | PQ; list[n + 1] = base | PR; list[n + 2] = base | PB; list[n + 3] = base | PN;
            n += 4;
          } else {
            list[n++] = base;
          }
        } else if (c == ep) {
          list[n++] = sq | (c << 7) | F_CAP | F_EP;
        }
      }
    } else if (pt == 2 || pt == 6) {
      const int *off = pt == 2 ? KN : KG;
      for (i = 0; i < 8; i++) {
        int t = sq + off[i], q = b[t];
        if (q == 0) list[n++] = sq | (t << 7);
        else if (PCOLOR[q] == enemy) list[n++] = sq | (t << 7) | F_CAP;
      }
    } else {
      const int *dirs = pt == 3 ? BD : (pt == 4 ? RD : KG);
      int nd = pt == 5 ? 8 : 4;
      for (i = 0; i < nd; i++) {
        int d = dirs[i], t = sq + d, q = b[t];
        while (q == 0) {
          list[n++] = sq | (t << 7);
          t += d;
          q = b[t];
        }
        if (PCOLOR[q] == enemy) list[n++] = sq | (t << 7) | F_CAP;
      }
    }
  }
  /* castling (fully legal) */
  if (side == 0) {
    if ((e->castle & 3) && b[25] == 6 && !attacked(e, 25, 1)) {
      if ((e->castle & 1) && b[28] == 4 && b[26] == 0 && b[27] == 0 && !attacked(e, 26, 1) &&
          !attacked(e, 27, 1))
        list[n++] = 25 | (27 << 7) | F_CASTLE;
      if ((e->castle & 2) && b[21] == 4 && b[24] == 0 && b[23] == 0 && b[22] == 0 &&
          !attacked(e, 24, 1) && !attacked(e, 23, 1))
        list[n++] = 25 | (23 << 7) | F_CASTLE;
    }
  } else {
    if ((e->castle & 12) && b[95] == 12 && !attacked(e, 95, 0)) {
      if ((e->castle & 4) && b[98] == 10 && b[96] == 0 && b[97] == 0 && !attacked(e, 96, 0) &&
          !attacked(e, 97, 0))
        list[n++] = 95 | (97 << 7) | F_CASTLE;
      if ((e->castle & 8) && b[91] == 10 && b[94] == 0 && b[93] == 0 && b[92] == 0 &&
          !attacked(e, 94, 0) && !attacked(e, 93, 0))
        list[n++] = 95 | (93 << 7) | F_CASTLE;
    }
  }
  return n;
}

/* captures, en passant and queen promotions (quiescence) */
static int generate_captures(Engine *e, int *list) {
  const int *b = e->board;
  int side = e->side, enemy = 1 - side, ep = e->ep;
  int dir = side == 0 ? 10 : -10;
  int n = 0, sq, i, k;
  for (sq = 21; sq <= 98; sq++) {
    int p = b[sq], pt;
    if (PCOLOR[p] != side) continue;
    pt = PTYPE[p];
    if (pt == 1) {
      int r = sq / 10 - 2, c;
      int promoting = side == 0 ? (r == 6) : (r == 1);
      if (promoting) {
        int t1 = sq + dir;
        if (b[t1] == 0) list[n++] = sq | (t1 << 7) | PQ;
      }
      c = sq + dir - 1;
      for (k = 0; k < 2; k++, c += 2) {
        int q = b[c];
        if (PCOLOR[q] == enemy) {
          int base = sq | (c << 7) | F_CAP;
          if (promoting) {
            list[n] = base | PQ; list[n + 1] = base | PR; list[n + 2] = base | PB; list[n + 3] = base | PN;
            n += 4;
          } else {
            list[n++] = base;
          }
        } else if (c == ep) {
          list[n++] = sq | (c << 7) | F_CAP | F_EP;
        }
      }
    } else if (pt == 2 || pt == 6) {
      const int *off = pt == 2 ? KN : KG;
      for (i = 0; i < 8; i++) {
        int t = sq + off[i];
        if (PCOLOR[b[t]] == enemy) list[n++] = sq | (t << 7) | F_CAP;
      }
    } else {
      const int *dirs = pt == 3 ? BD : (pt == 4 ? RD : KG);
      int nd = pt == 5 ? 8 : 4;
      for (i = 0; i < nd; i++) {
        int d = dirs[i], t = sq + d, q = b[t];
        while (q == 0) { t += d; q = b[t]; }
        if (PCOLOR[q] == enemy) list[n++] = sq | (t << 7) | F_CAP;
      }
    }
  }
  return n;
}

static int has_legal_move(Engine *e) {
  int list[MAX_MOVES];
  int cnt = generate(e, list), i;
  for (i = 0; i < cnt; i++) {
    if (make(e, list[i])) { unmake(e); return 1; }
  }
  return 0;
}

static int generate_legal(Engine *e, int *out) {
  int list[MAX_MOVES];
  int cnt = generate(e, list), i, n = 0;
  for (i = 0; i < cnt; i++) {
    if (make(e, list[i])) { unmake(e); out[n++] = list[i]; }
  }
  return n;
}

static i64 perft(Engine *e, int depth) {
  int list[MAX_MOVES];
  int cnt, i;
  i64 total = 0;
  if (depth == 0) return 1;
  cnt = generate(e, list);
  for (i = 0; i < cnt; i++) {
    if (make(e, list[i])) {
      total += perft(e, depth - 1);
      unmake(e);
    }
  }
  return total;
}

/* ------------------------------------------------------------------------- */
/* static exchange evaluation (src/search/see.lua)                            */
/* ------------------------------------------------------------------------- */

/* least valuable attacker of colour `side` on sq; returns square (0 = none), type in *pt */
static int least_attacker(const int *b, int sq, int side, int *pt) {
  int base = side * 6, i, qsq = 0;
  int kn, bi, ro, qu, kg;
  if (side == 0) {
    if (b[sq - 9] == 1) { *pt = 1; return sq - 9; }
    if (b[sq - 11] == 1) { *pt = 1; return sq - 11; }
  } else {
    if (b[sq + 9] == 7) { *pt = 1; return sq + 9; }
    if (b[sq + 11] == 7) { *pt = 1; return sq + 11; }
  }
  kn = 2 + base;
  for (i = 0; i < 8; i++) {
    int t = sq + KN[i];
    if (b[t] == kn) { *pt = 2; return t; }
  }
  bi = 3 + base; ro = 4 + base; qu = 5 + base;
  for (i = 0; i < 4; i++) {
    int d = BD[i], t = sq + d, p = b[t];
    while (p == 0) { t += d; p = b[t]; }
    if (p == bi) { *pt = 3; return t; }
    if (p == qu && !qsq) qsq = t;
  }
  for (i = 0; i < 4; i++) {
    int d = RD[i], t = sq + d, p = b[t];
    while (p == 0) { t += d; p = b[t]; }
    if (p == ro) { *pt = 4; return t; }
    if (p == qu && !qsq) qsq = t;
  }
  if (qsq) { *pt = 5; return qsq; }
  kg = 6 + base;
  for (i = 0; i < 8; i++) {
    int t = sq + KG[i];
    if (b[t] == kg) { *pt = 6; return t; }
  }
  return 0;
}

static int see_ge(int *b, int m, int threshold) {
  int from = m & 127, to = (m >> 7) & 127;
  int piece = b[from], pt = PTYPE[piece];
  int victim, ep_sq = 0, swap, stm, res, i, nrem;
  int rem_sq[40], rem_pc[40];
  if (m & F_EP) {
    victim = 1;
    ep_sq = piece == 1 ? to - 10 : to + 10;
  } else {
    victim = PTYPE[b[to]];
  }
  swap = (victim > 0 ? SEE_VAL[victim] : 0) - threshold;
  if (swap < 0) return 0;
  swap = SEE_VAL[pt] - swap;
  if (swap <= 0) return 1;

  stm = piece > 6 ? 1 : 0;
  nrem = 1;
  rem_sq[0] = from; rem_pc[0] = piece;
  b[from] = 0;
  if (ep_sq) {
    rem_sq[1] = ep_sq; rem_pc[1] = b[ep_sq];
    b[ep_sq] = 0;
    nrem = 2;
  }
  res = 1;
  for (;;) {
    int apt, asq, dummy;
    stm = 1 - stm;
    asq = least_attacker(b, to, stm, &apt);
    if (!asq) break;
    res ^= 1;
    if (apt == 6) {
      if (least_attacker(b, to, 1 - stm, &dummy)) res ^= 1;
      break;
    }
    swap = SEE_VAL[apt] - swap;
    if (swap < res) break;
    rem_sq[nrem] = asq; rem_pc[nrem] = b[asq];
    nrem++;
    b[asq] = 0;
  }
  for (i = 0; i < nrem; i++) b[rem_sq[i]] = rem_pc[i];
  return res == 1;
}

/* ------------------------------------------------------------------------- */
/* static evaluation (src/evaluation/eval.lua v1.2)                           */
/* ------------------------------------------------------------------------- */

static int CENTER[130];
static int CENTER_DIST[121];
static int IS_SQUARE[130];

static inline int cheb(int a, int b) {
  int df = a % 10 - b % 10, dr = a / 10 - b / 10;
  if (df < 0) df = -df;
  if (dr < 0) dr = -dr;
  return df > dr ? df : dr;
}

static inline int king_distance(int a, int b) {
  int df = a % 10 - b % 10, dr = a / 10 - b / 10;
  if (df < 0) df = -df;
  if (dr < 0) dr = -dr;
  return df + dr;
}

/* truncating division toward zero (colour symmetric), as eval.lua's idiv */
static inline int idiv(int x, int n) { return x >= 0 ? x / n : -((-x) / n); }

static void mark_zone(Engine *e, int ci, int ksq, unsigned char v) {
  unsigned char *z = e->zone[ci];
  int i;
  z[ksq] = v;
  for (i = 0; i < 8; i++) {
    int t = ksq + KG[i];
    if (IS_SQUARE[t]) z[t] = v;
  }
}

static int insufficient_material(Engine *e) {
  const int *c = e->count;
  int knights, bishops, seen = -1, sq;
  if (c[1] + c[7] + c[4] + c[10] + c[5] + c[11] > 0) return 0;
  knights = c[2] + c[8];
  bishops = c[3] + c[9];
  if (knights + bishops <= 1) return 1;
  if (knights > 0) return 0;
  for (sq = 21; sq <= 98; sq++) {
    int p = e->board[sq];
    if (p == 3 || p == 9) {
      int col = ((sq % 10 - 1) + (sq / 10 - 2)) % 2;
      if (seen == -1) seen = col; else if (seen != col) return 0;
    }
  }
  return 1;
}

/* pawn-only terms for both colours (isolated, backward, supported, phalanx,
   centre attacks, doubled) plus file statistics and the passed-pawn list */
static void compute_pawns(Engine *e, PawnEntry *pe) {
  const Params *P = &e->P;
  const int *b = e->board;
  int ci, i, f;
  for (ci = 0; ci < 2; ci++) {
    const int *list = e->plist[ci == 0 ? 1 : 7];
    int n = e->count[ci == 0 ? 1 : 7];
    for (f = 0; f < 10; f++) { pe->pcount[ci][f] = 0; pe->rmin[ci][f] = 8; }
    pe->rank1[ci] = 0;
    for (i = 0; i < n; i++) {
      int sq = list[i], r = sq / 10 - 2, rel = ci == 0 ? r : 7 - r;
      f = sq % 10;
      pe->pcount[ci][f]++;
      if (rel < pe->rmin[ci][f]) pe->rmin[ci][f] = rel;
      if (rel == 1) pe->rank1[ci]++;
    }
  }
  for (ci = 0; ci < 2; ci++) {
    int ei = 1 - ci, mg = 0, eg = 0;
    int dir = ci == 0 ? 10 : -10;
    int own_pawn = ci == 0 ? 1 : 7, enemy_pawn = ci == 0 ? 7 : 1;
    const int *pc = pe->pcount[ci], *rm = pe->rmin[ci], *erm = pe->rmin[ei];
    const int *list = e->plist[own_pawn];
    int n = e->count[own_pawn];
    pe->npass[ci] = 0;
    for (i = 0; i < n; i++) {
      int sq = list[i], r = sq / 10 - 2, rel = ci == 0 ? r : 7 - r, lim = 7 - rel;
      f = sq % 10;
      if (erm[f - 1] >= lim && erm[f] >= lim && erm[f + 1] >= lim) pe->pass_sq[ci][pe->npass[ci]++] = sq;
      if (pc[f - 1] == 0 && pc[f + 1] == 0) {
        mg += P->isolated_mg; eg += P->isolated_eg;
      } else if (rm[f - 1] > rel && rm[f + 1] > rel) {
        int stop = sq + dir, a1, a2;
        if (ci == 0) { a1 = b[stop + 9]; a2 = b[stop + 11]; }
        else { a1 = b[stop - 9]; a2 = b[stop - 11]; }
        if (a1 == enemy_pawn || a2 == enemy_pawn) { mg += P->backward_mg; eg += P->backward_eg; }
      }
      if (b[sq - dir - 1] == own_pawn || b[sq - dir + 1] == own_pawn) {
        mg += P->supported_mg * rel;
        eg += P->supported_eg * rel;
      }
      if (b[sq + 1] == own_pawn) { mg += P->phalanx_mg; eg += P->phalanx_eg; }
      if (CENTER[sq + dir - 1]) { mg += P->center_atk_mg; eg += P->center_atk_eg; }
      if (CENTER[sq + dir + 1]) { mg += P->center_atk_mg; eg += P->center_atk_eg; }
    }
    for (f = 1; f <= 8; f++) {
      int kk = pc[f];
      if (kk > 1) { mg += P->doubled_mg * (kk - 1); eg += P->doubled_eg * (kk - 1); }
    }
    pe->mg[ci] = mg;
    pe->eg[ci] = eg;
  }
}

static const PawnEntry *probe_pawns(Engine *e) {
  PawnEntry *pe = &e->pcache[e->pkey & (PCACHE - 1)];
  if (!pe->valid || pe->key != e->pkey) {
    compute_pawns(e, pe);
    pe->key = e->pkey;
    pe->valid = 1;
  }
  return pe;
}

static void eval_pieces(Engine *e, const PawnEntry *pe, int ci, int eksq, int oksq, int *out_mg, int *out_eg) {
  const Params *P = &e->P;
  const int *b = e->board;
  int ei = 1 - ci;
  int enemy_color = ei;
  int dir = ci == 0 ? 10 : -10;
  int own_pawn = ci == 0 ? 1 : 7;
  int home = ci == 0 ? 21 : 91;
  int off = ci * 6;
  const int *pc = pe->pcount[ci], *epc = pe->pcount[ei];
  const int *erm = pe->rmin[ei];
  const unsigned char *ez = e->zone[ei];
  int mg = pe->mg[ci], eg = pe->eg[ci];
  int units = 0, nattack = 0;
  int i, k, n, f, ek_rel;
  const int *list;

  /* passed pawns: blocked and king-distance parts depend on other pieces */
  for (i = 0; i < pe->npass[ci]; i++) {
    int sq = pe->pass_sq[ci][i], r = sq / 10 - 2, rel = ci == 0 ? r : 7 - r, stop = sq + dir;
    int bm = P->passed_mg[rel], be = P->passed_eg[rel];
    if (b[stop] != 0) {
      bm = (int)floor(bm * P->blocked_factor);
      be = (int)floor(be * P->blocked_factor);
    }
    mg += bm;
    eg += be;
    eg += (cheb(eksq, stop) - cheb(oksq, stop)) * P->pkd[rel];
  }

  /* pawns attacking minor pieces, rooks and queens */
  list = e->plist[own_pawn]; n = e->count[own_pawn];
  for (i = 0; i < n; i++) {
    int sq = list[i], q1 = b[sq + dir - 1], q2 = b[sq + dir + 1];
    if (PCOLOR[q1] == enemy_color) {
      int t = PTYPE[q1];
      if (t >= 2 && t <= 5) { mg += P->tp_mg[t]; eg += P->tp_eg[t]; }
    }
    if (PCOLOR[q2] == enemy_color) {
      int t = PTYPE[q2];
      if (t >= 2 && t <= 5) { mg += P->tp_mg[t]; eg += P->tp_eg[t]; }
    }
  }

  /* knights */
  list = e->plist[2 + off]; n = e->count[2 + off];
  for (i = 0; i < n; i++) {
    int sq = list[i], moves = 0, z = 0, r, rel;
    for (k = 0; k < 8; k++) {
      int t = sq + KN[k], q = b[t];
      if (q == 0) moves++;
      else if (PCOLOR[q] == enemy_color) {
        int tq = PTYPE[q];
        moves++;
        if (tq == 4 || tq == 5) { mg += P->tm_mg; eg += P->tm_eg; }
      }
      if (ez[t]) z++;
    }
    mg += (moves - P->mob_base[2]) * P->mob_mg[2];
    eg += (moves - P->mob_base[2]) * P->mob_eg[2];
    if (z > 0) { units += P->attack_w[2] * z; nattack++; }
    f = sq % 10;
    r = sq / 10 - 2;
    rel = ci == 0 ? r : 7 - r;
    if (rel >= 3 && rel <= 5) {
      int lim = 7 - rel;
      if (erm[f - 1] >= lim && erm[f + 1] >= lim) {
        mg += P->outpost_mg; eg += P->outpost_eg;
        if (b[sq - dir - 1] == own_pawn || b[sq - dir + 1] == own_pawn) {
          mg += P->outpost_sup_mg; eg += P->outpost_sup_eg;
        }
      }
    }
    if (sq == home + 1 || sq == home + 6) { mg += P->undev_mg; eg += P->undev_eg; }
  }

  /* bishops */
  list = e->plist[3 + off]; n = e->count[3 + off];
  for (i = 0; i < n; i++) {
    int sq = list[i], moves = 0, z = 0;
    for (k = 0; k < 4; k++) {
      int d = BD[k], t = sq + d, q = b[t];
      while (q == 0) {
        moves++;
        if (ez[t]) z++;
        t += d;
        q = b[t];
      }
      if (PCOLOR[q] == enemy_color) {
        int tq = PTYPE[q];
        moves++;
        if (ez[t]) z++;
        if (tq == 4 || tq == 5) { mg += P->tm_mg; eg += P->tm_eg; }
      }
    }
    mg += (moves - P->mob_base[3]) * P->mob_mg[3];
    eg += (moves - P->mob_base[3]) * P->mob_eg[3];
    if (z > 0) { units += P->attack_w[3] * z; nattack++; }
    if (sq == home + 2 || sq == home + 5) { mg += P->undev_mg; eg += P->undev_eg; }
  }
  if (n >= 2) { mg += P->bishop_pair_mg; eg += P->bishop_pair_eg; }

  /* rooks */
  ek_rel = ci == 0 ? (eksq / 10 - 2) : 7 - (eksq / 10 - 2);
  list = e->plist[4 + off]; n = e->count[4 + off];
  for (i = 0; i < n; i++) {
    int sq = list[i], moves = 0, z = 0, r, rel;
    for (k = 0; k < 4; k++) {
      int d = RD[k], t = sq + d, q = b[t];
      while (q == 0) {
        moves++;
        if (ez[t]) z++;
        t += d;
        q = b[t];
      }
      if (PCOLOR[q] == enemy_color) {
        moves++;
        if (ez[t]) z++;
      }
    }
    mg += (moves - P->mob_base[4]) * P->mob_mg[4];
    eg += (moves - P->mob_base[4]) * P->mob_eg[4];
    if (z > 0) { units += P->attack_w[4] * z; nattack++; }
    f = sq % 10;
    if (pc[f] == 0) {
      if (epc[f] == 0) { mg += P->rook_open_mg; eg += P->rook_open_eg; }
      else { mg += P->rook_semi_mg; eg += P->rook_semi_eg; }
    }
    r = sq / 10 - 2;
    rel = ci == 0 ? r : 7 - r;
    if (rel == 6 && (ek_rel == 7 || pe->rank1[ei] > 0)) { mg += P->rook_7th_mg; eg += P->rook_7th_eg; }
  }

  /* queens */
  list = e->plist[5 + off]; n = e->count[5 + off];
  for (i = 0; i < n; i++) {
    int sq = list[i], moves = 0, z = 0;
    for (k = 0; k < 8; k++) {
      int d = KG[k], t = sq + d, q = b[t];
      while (q == 0) {
        moves++;
        if (ez[t]) z++;
        t += d;
        q = b[t];
      }
      if (PCOLOR[q] == enemy_color) {
        moves++;
        if (ez[t]) z++;
      }
    }
    mg += (moves - P->mob_base[5]) * P->mob_mg[5];
    eg += (moves - P->mob_base[5]) * P->mob_eg[5];
    if (z > 0) { units += P->attack_w[5] * z; nattack++; }
  }

  e->atk_units[ci] = units;
  e->atk_count[ci] = nattack;
  *out_mg = mg;
  *out_eg = eg;
}

static int eval_king(Engine *e, const PawnEntry *pe, int ci, int ksq) {
  const Params *P = &e->P;
  const int *b = e->board;
  int ei = 1 - ci, mg = 0;
  int f = ksq % 10, r = ksq / 10 - 2;
  int rel = ci == 0 ? r : 7 - r;
  int n;
  if (rel <= 1) {
    int dir = ci == 0 ? 10 : -10, own = ci == 0 ? 1 : 7, ff;
    const int *pc = pe->pcount[ci], *epc = pe->pcount[ei];
    for (ff = f - 1; ff <= f + 1; ff++) {
      if (ff >= 1 && ff <= 8) {
        int off = ff - f;
        if (b[ksq + dir + off] == own) mg += P->shield_front;
        else if (b[ksq + 2 * dir + off] == own) mg += P->shield_second;
        else if (ff != f) mg += P->shield_missing;
        if (pc[ff] == 0) mg += epc[ff] == 0 ? P->open_near_king : P->semi_near_king;
      }
    }
  }
  n = e->atk_count[ei];
  if (n > 0) {
    int u = e->atk_units[ei], pen;
    if (n > 8) n = 8;
    pen = (int)floor((double)(u * u) * P->attack_mult[n] / P->attack_div);
    if (pen > P->attack_cap) pen = P->attack_cap;
    if (e->count[5 + 6 * ei] == 0) pen = fdiv(pen, P->noqueen_div);
    mg -= pen;
  }
  return mg;
}

static int evaluate(Engine *e) {
  const Params *P = &e->P;
  const int *count = e->count;
  const PawnEntry *pe;
  int mg, eg, wk, bk, wmg, weg, bmg, beg, wm, bm, phase;

  if (count[1] + count[7] + count[4] + count[10] + count[5] + count[11] == 0 && insufficient_material(e))
    return 0;

  pe = probe_pawns(e);
  mg = e->psq_mg;
  eg = e->psq_eg;

  wk = e->ksq[0]; bk = e->ksq[1];
  mark_zone(e, 0, wk, 1);
  mark_zone(e, 1, bk, 1);
  eval_pieces(e, pe, 0, bk, wk, &wmg, &weg);
  eval_pieces(e, pe, 1, wk, bk, &bmg, &beg);
  mark_zone(e, 0, wk, 0);
  mark_zone(e, 1, bk, 0);

  mg += wmg - bmg + eval_king(e, pe, 0, wk) - eval_king(e, pe, 1, bk);
  eg += weg - beg;

  wm = count[1] * P->eg_val[1] + count[2] * P->eg_val[2] + count[3] * P->eg_val[3] +
       count[4] * P->eg_val[4] + count[5] * P->eg_val[5];
  bm = count[7] * P->eg_val[1] + count[8] * P->eg_val[2] + count[9] * P->eg_val[3] +
       count[10] * P->eg_val[4] + count[11] * P->eg_val[5];
  if (wm - bm >= P->mop_margin && count[7] == 0)
    eg += CENTER_DIST[bk] * P->mop_center + (14 - king_distance(wk, bk)) * P->mop_distance;
  else if (bm - wm >= P->mop_margin && count[1] == 0)
    eg -= CENTER_DIST[wk] * P->mop_center + (14 - king_distance(wk, bk)) * P->mop_distance;

  if (eg > 0 && count[1] == 0 &&
      (wm - count[1] * P->eg_val[1]) - (bm - count[7] * P->eg_val[1]) <= P->drawish_margin)
    eg = idiv(eg, 4);
  else if (eg < 0 && count[7] == 0 &&
           (bm - count[7] * P->eg_val[1]) - (wm - count[1] * P->eg_val[1]) <= P->drawish_margin)
    eg = idiv(eg, 4);

  if (e->side == 1) { mg = -mg; eg = -eg; }

  if (count[3] == 1 && count[9] == 1 &&
      count[2] + count[8] + count[4] + count[10] + count[5] + count[11] == 0) {
    int ws = e->plist[3][0], bs = e->plist[9][0];
    if (((ws % 10 + ws / 10) & 1) != ((bs % 10 + bs / 10) & 1)) eg = (int)floor(eg * P->opp_bishops);
  }

  phase = count[2] + count[3] + count[8] + count[9] + 2 * (count[4] + count[10]) + 4 * (count[5] + count[11]);
  if (phase > 24) phase = 24;
  return fdiv(mg * phase + eg * (24 - phase), 24) + P->tempo;
}

#include "egtb.c"

/* ------------------------------------------------------------------------- */
/* transposition table (src/search/tt.lua layout and replacement)             */
/* ------------------------------------------------------------------------- */

static u64 slots_for_mb(lua_Integer mb) {
  u64 want = (u64)(mb * 1024 * 1024) / 32, n = 1;
  while (n * 2 <= want) n *= 2;
  return n;
}

static int tt_resize(Engine *e, lua_Integer mb) {
  u64 n = slots_for_mb(mb);
  u64 *k = (u64 *)calloc(n, sizeof(u64)), *d = (u64 *)calloc(n, sizeof(u64));
  if (!k || !d) { free(k); free(d); return 0; }
  free(e->tt_key);
  free(e->tt_data);
  e->tt_key = k;
  e->tt_data = d;
  e->tt_size = n;
  e->tt_mask = n - 1;
  e->tt_age = 0;
  return 1;
}

static void tt_clear(Engine *e) {
  memset(e->tt_key, 0, e->tt_size * sizeof(u64));
  memset(e->tt_data, 0, e->tt_size * sizeof(u64));
  e->tt_age = 0;
}

static inline int tt_probe(Engine *e, u64 key, int *mv, int *depth, int *flag, int *score) {
  u64 i = key & e->tt_mask;
  u64 d = e->tt_data[i];
  /* the key slot holds key ^ data: an entry torn by a concurrent write from
     another search thread fails this test and reads as a miss */
  if ((e->tt_key[i] ^ d) == key) {
    if (d != 0) {
      *mv = (int)(d & 0x1FFFFF);
      *depth = (int)((d >> 21) & 0xFF);
      *flag = (int)((d >> 29) & 3);
      *score = (int)((d >> 31) & 0xFFFF) - 32768;
      return 1;
    }
  }
  return 0;
}

static inline void tt_store(Engine *e, u64 key, int move, int depth, int flag, int score) {
  u64 i = key & e->tt_mask;
  u64 old = e->tt_data[i];
  if ((e->tt_key[i] ^ old) == key && old != 0) {
    if (move == 0) move = (int)(old & 0x1FFFFF);
  } else if (old != 0) {
    int old_depth = (int)((old >> 21) & 0xFF), old_age = (int)((old >> 47) & 0xFF);
    if (old_age == e->tt_age && depth < old_depth) return;
  }
  if (depth > 255) depth = 255; else if (depth < 0) depth = 0;
  {
    u64 d = (u64)move | ((u64)depth << 21) | ((u64)flag << 29) | ((u64)(score + 32768) << 31) |
            ((u64)e->tt_age << 47);
    e->tt_data[i] = d;
    e->tt_key[i] = key ^ d;
  }
}

static int tt_hashfull(Engine *e) {
  u64 n = e->tt_size < 1000 ? e->tt_size : 1000, i;
  int used = 0;
  if (n == 0) return 0;
  for (i = 0; i < n; i++) {
    u64 d = e->tt_data[i];
    if (d != 0 && (int)((d >> 47) & 0xFF) == e->tt_age) used++;
  }
  return (int)(used * 1000 / (int)n);
}

/* ------------------------------------------------------------------------- */
/* search (src/search/search.lua v1.2)                                        */
/* ------------------------------------------------------------------------- */

static inline int static_eval_of(Engine *e) {
  u64 h = e->hash;
  int i = (int)(h & EMASK), v;
  if (e->ec_k[i] == h) return e->ec_v[i];
  v = evaluate(e);
  e->ec_k[i] = h;
  e->ec_v[i] = v;
  return v;
}

static inline void update_hist(int *tbl, int idx, int bonus) {
  int h = tbl[idx];
  int ab = bonus < 0 ? -bonus : bonus;
  tbl[idx] = h + bonus - fdiv(h * ab, HIST_MAX);
}

static double wall_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

/* CPU time with one thread (as always); wall-clock time when several threads
   search, since the CPU clock then counts all of them */
static inline double elapsed_ms(Engine *e) {
  if (e->use_wall) return wall_ms() - e->start_wall;
  return (double)(clock() - e->start_clock) * 1000.0 / (double)CLOCKS_PER_SEC;
}

static void check_time(Engine *e) {
  if (e->is_helper) { if (*e->smp_stop) e->stopped = 1; return; }
  if (!e->can_stop) return;
  if (e->node_limit >= 0 && e->nodes >= e->node_limit) { e->stopped = 1; return; }
  if (e->hard_ms >= 0 && elapsed_ms(e) >= e->hard_ms) e->stopped = 1;
}

static void score_moves(Engine *e, int *list, int n, int *scores, int ply, int tt_move, int counter_move,
                        int pck1, int pck2) {
  int *b = e->board;
  int b1 = pck1 >= 0 ? pck1 * 768 : -1, b2 = pck2 >= 0 ? pck2 * 768 : -1;
  int k1 = e->killers[ply][0], k2 = e->killers[ply][1];
  int i;
  for (i = 0; i < n; i++) {
    int m = list[i], s;
    if (m == tt_move) {
      s = 1000000;
    } else if (m & F_CAP) {
      int victim = (m & F_EP) ? 1 : PTYPE[b[(m >> 7) & 127]];
      int attacker = PTYPE[b[m & 127]];
      int promo = (m >> 14) & 7;
      s = VICTIM[victim] * 16 - attacker + promo * 100;
      if (promo == 0 && VALUE[victim] < VALUE[attacker] && !see_ge(b, m, 0)) s -= 30000;
      else s += 100000;
    } else {
      int promo = (m >> 14) & 7;
      if (promo != 0) s = promo == 5 ? 95000 : 20000 + promo;
      else if (m == k1) s = 90000;
      else if (m == k2) s = 89999;
      else if (m == counter_move) s = 89000;
      else {
        int pc = b[m & 127], to = (m >> 7) & 127, ck;
        s = e->history[(pc << 7) | to];
        ck = (pc - 1) * 64 + e->sq64[to];
        if (b1 >= 0) s += fdiv(e->cont1[b1 + ck], 2);
        if (b2 >= 0) s += fdiv(e->cont2[b2 + ck], 2);
      }
    }
    scores[i] = s;
  }
}

static inline int pick(int *list, int *scores, int i, int n) {
  int bi = i, bs = scores[i], j;
  for (j = i + 1; j < n; j++) {
    int s = scores[j];
    if (s > bs) { bi = j; bs = s; }
  }
  if (bi != i) {
    int t = list[i]; list[i] = list[bi]; list[bi] = t;
    t = scores[i]; scores[i] = scores[bi]; scores[bi] = t;
  }
  return list[i];
}

static inline int to_tt(int score, int ply) {
  if (score >= MATE_BOUND) return score + ply;
  if (score <= -MATE_BOUND) return score - ply;
  return score;
}

static inline int from_tt(int score, int ply) {
  if (score >= MATE_BOUND) return score - ply;
  if (score <= -MATE_BOUND) return score + ply;
  return score;
}

static int qsearch(Engine *e, int alpha, int beta, int ply) {
  const Params *P = &e->P;
  int is_pv, alpha_orig, tt_move = 0, incheck, best, stand = 0, n, legal = 0, best_move = 0, i;
  int *list, *scores;
  e->nodes++;
  e->st_qnodes++;
  if ((e->nodes & 2047) == 0) check_time(e);
  if (ply >= MAX_PLY) return static_eval_of(e);

  is_pv = beta - alpha > 1;
  alpha_orig = alpha;

  if (P->use_tt) {
    int mv, td, flag, ts;
    if (tt_probe(e, e->hash, &mv, &td, &flag, &ts)) {
      tt_move = mv;
      if (!is_pv) {
        ts = from_tt(ts, ply);
        if (flag == EXACT || (flag == LOWER && ts >= beta) || (flag == UPPER && ts <= alpha)) return ts;
      }
    }
  }

  incheck = in_check(e);
  list = e->moves[ply];
  scores = e->scores[ply];
  if (incheck) {
    best = -MATE + ply;
    n = generate(e, list);
  } else {
    stand = static_eval_of(e);
    if (stand >= beta) return stand;
    if (stand > alpha) alpha = stand;
    best = stand;
    n = generate_captures(e, list);
  }
  score_moves(e, list, n, scores, ply, tt_move, 0, -1, -1);

  for (i = 0; i < n; i++) {
    int m = pick(list, scores, i, n);
    if (!incheck && (m & F_CAP) && ((m >> 14) & 7) == 0) {
      int victim = (m & F_EP) ? 1 : PTYPE[e->board[(m >> 7) & 127]];
      if (stand + VALUE[victim] + P->delta_margin <= alpha) continue;
      if (scores[i] < BAD_CAPTURE && m != tt_move) continue;
    }
    if (make_fast(e, m, incheck)) {
      int score;
      legal++;
      score = -qsearch(e, -beta, -alpha, ply + 1);
      unmake(e);
      if (e->stopped) return 0;
      if (score > best) {
        best = score;
        best_move = m;
        if (score > alpha) {
          alpha = score;
          if (score >= beta) break;
        }
      }
    }
  }

  if (incheck && legal == 0) return -MATE + ply;

  if (P->use_tt) {
    int flag = best >= beta ? LOWER : (best > alpha_orig ? EXACT : UPPER);
    tt_store(e, e->hash, best_move, 0, flag, to_tt(best, ply));
  }
  return best;
}

static int negamax(Engine *e, int depth, int alpha, int beta, int ply, int is_pv, int can_null) {
  const Params *P = &e->P;
  int incheck, tt_move = 0, static_eval, improving;
  int *list, *scores, *quiets, *qcks, nquiets = 0, prev_key, counter_move, pck1, pck2, n;
  int alpha_orig, best, best_move, legal, searched, qcount, futile, lmp_limit, i;
  int *b = e->board;

  e->pv_len[ply] = ply - 1;
  e->nodes++;
  if ((e->nodes & 2047) == 0) check_time(e);
  if (e->stopped) return 0;

  incheck = in_check(e);

  if (ply > 1) {
    int a, bb;
    if (is_repetition(e)) return P->contempt;
    if (e->half >= 100 && (!incheck || has_legal_move(e))) return P->contempt;
    a = -MATE + ply;
    bb = MATE - ply - 1;
    if (alpha < a) alpha = a;
    if (beta > bb) beta = bb;
    if (alpha >= beta) return alpha;
    /* endgame tablebases: exact result */
    if (e->tb) {
      int tbv = tb_probe_search(e);
      if (tbv >= 0) return tb_score(e, tbv, ply);
    }
  }

  if (ply >= MAX_PLY - 1) return static_eval_of(e);

  if (incheck && P->check_extension) depth++;
  if (depth <= 0) return qsearch(e, alpha, beta, ply);

  if (P->use_tt) {
    int mv, td, flag, ts;
    if (tt_probe(e, e->hash, &mv, &td, &flag, &ts)) {
      tt_move = mv;
      if (!is_pv && td >= depth) {
        ts = from_tt(ts, ply);
        if (flag == EXACT || (flag == LOWER && ts >= beta) || (flag == UPPER && ts <= alpha)) {
          e->st_ttcut++;
          return ts;
        }
      }
    }
  }
  if (ply == 1 && tt_move == 0) tt_move = e->root_hint;

  static_eval = incheck ? -INF : static_eval_of(e);
  e->evals[ply] = static_eval;
  improving = 1;
  if (!incheck && ply >= 3) {
    int prev = e->evals[ply - 2];
    if (prev > -INF) improving = static_eval > prev;
  }

  if (!is_pv && !incheck) {
    if (P->reverse_futility && depth <= 5 && beta > -MATE_BOUND && beta < MATE_BOUND) {
      int margin = P->reverse_futility_margin * (improving ? depth - 1 : depth);
      if (margin < 0) margin = 0;
      if (static_eval - margin >= beta) { e->st_rfp++; return static_eval - margin; }
    }
    if (P->razoring && depth <= 2 && alpha > -MATE_BOUND && alpha < MATE_BOUND &&
        static_eval + P->razor_margin * depth <= alpha) {
      int v = qsearch(e, alpha, alpha + 1, ply);
      if (e->stopped) return 0;
      if (v <= alpha) return v;
    }
    if (P->null_move && can_null && depth >= P->null_move_min_depth && static_eval >= beta &&
        has_non_pawn_material(e)) {
      int r = P->null_base + fdiv(depth, P->null_div);
      int extra = fdiv(static_eval - beta, 200), score;
      if (extra > 2) extra = 2;
      r += extra;
      e->cur_key[ply] = 0;
      e->cur_ck[ply] = -1;
      make_null(e);
      score = -negamax(e, depth - 1 - r, -beta, -beta + 1, ply + 1, 0, 0);
      unmake_null(e);
      if (e->stopped) return 0;
      if (score >= beta) {
        if (score >= MATE_BOUND) score = beta;
        e->st_nullcut++;
        return score;
      }
    }
  }

  if (tt_move == 0 && depth >= 5 && !incheck && ply > 1) depth--;

  list = e->moves[ply];
  scores = e->scores[ply];
  quiets = e->quiets[ply];
  qcks = e->quiets_ck[ply];
  prev_key = e->cur_key[ply - 1];
  counter_move = e->counter[prev_key];
  pck1 = e->cur_ck[ply - 1];
  pck2 = ply >= 3 ? e->cur_ck[ply - 2] : -1;
  n = generate(e, list);
  score_moves(e, list, n, scores, ply, tt_move, counter_move, pck1, pck2);
  e->st_inner++;
  e->st_gen += n;

  alpha_orig = alpha;
  best = -INF;
  best_move = 0;
  legal = 0;
  searched = 0;
  qcount = 0;
  futile = P->futility && !is_pv && !incheck && depth <= 3 && alpha > -MATE_BOUND && alpha < MATE_BOUND &&
           static_eval + P->futility_margin[depth + 1 > 4 ? 3 : depth] <= alpha;
  lmp_limit = 3 + depth * depth;
  if (!improving) lmp_limit /= 2;

  for (i = 0; i < n; i++) {
    int m = pick(list, scores, i, n);
    int is_quiet = !(m & F_CAP) && ((m >> 14) & 7) == 0;
    int moved_piece = b[m & 127];
    int to = (m >> 7) & 127;
    int gives_check = -1;   /* -1 = not computed */

    if (searched > 0 && !is_pv && !incheck && alpha > -MATE_BOUND) {
      if (is_quiet) {
        int not_killer = m != e->killers[ply][0] && m != e->killers[ply][1];
        qcount++;
        if (depth <= 4 && qcount > lmp_limit && not_killer) { e->st_lmp++; continue; }
        if (not_killer && depth <= 3 && scores[i] < -2500 * depth) continue;
        if (depth <= 6 && not_killer && !see_ge(b, m, -45 * depth)) continue;
      } else if (depth <= 5 && scores[i] < BAD_CAPTURE && m != tt_move) {
        continue;
      }
    }

    if (make_fast(e, m, incheck)) {
      int new_depth, score, ck;
      legal++;
      if (futile && is_quiet && legal > 1) {
        gives_check = in_check(e);
        if (!gives_check) { unmake(e); continue; }
      }
      new_depth = depth - 1;
      e->cur_key[ply] = (moved_piece << 7) | to;
      ck = (moved_piece - 1) * 64 + e->sq64[to];
      e->cur_ck[ply] = ck;
      if (searched == 0) {
        score = -negamax(e, new_depth, -beta, -alpha, ply + 1, is_pv, 1);
      } else {
        int r = 0;
        if (P->lmr && depth >= P->lmr_min_depth && searched >= P->lmr_min_moves && is_quiet && !incheck) {
          if (gives_check < 0) gives_check = in_check(e);
          if (!gives_check) {
            int di = depth > 64 ? 64 : depth, mi = searched > 64 ? 64 : searched, hv;
            r = e->LMR[di][mi];
            if (is_pv) r--;
            if (!improving) r++;
            hv = e->history[e->cur_key[ply]];
            if (pck1 >= 0) hv += e->cont1[pck1 * 768 + ck];
            if (pck2 >= 0) hv += e->cont2[pck2 * 768 + ck];
            if (hv > 12000) r--; else if (hv < -6000) r++;
            if (m == e->killers[ply][0] || m == e->killers[ply][1]) r--;
            if (r < 0) r = 0;
            if (r > new_depth - 1) r = new_depth - 1;
            if (r < 0) r = 0;
          }
        }
        score = -negamax(e, new_depth - r, -alpha - 1, -alpha, ply + 1, 0, 1);
        if (score > alpha && r > 0) { e->st_researches++; score = -negamax(e, new_depth, -alpha - 1, -alpha, ply + 1, 0, 1); }
        if (score > alpha && score < beta) { e->st_researches++; score = -negamax(e, new_depth, -beta, -alpha, ply + 1, 1, 1); }
      }
      searched++;
      unmake(e);
      if (e->stopped) return 0;

      if (is_quiet) {
        quiets[nquiets] = (moved_piece << 7) | to;
        qcks[nquiets] = ck;
        nquiets++;
      }

      if (score > best) {
        best = score;
        best_move = m;
        if (score > alpha) {
          int *row = e->pv[ply], *child = e->pv[ply + 1];
          int cl = e->pv_len[ply + 1], j;
          alpha = score;
          row[ply] = m;
          for (j = ply + 1; j <= cl; j++) row[j] = child[j];
          e->pv_len[ply] = cl > ply ? cl : ply;

          if (score >= beta) {
            e->st_fh++;
            if (searched == 1) e->st_fh1++;
            e->st_fh_idx += searched;
            if (is_quiet) {
              int *k = e->killers[ply];
              int bonus = depth * depth * 12;
              if (k[0] != m) { k[1] = k[0]; k[0] = m; }
              e->counter[prev_key] = m;
              if (bonus > 1600) bonus = 1600;
              update_hist(e->history, (moved_piece << 7) | to, bonus);
              if (pck1 >= 0) update_hist(e->cont1, pck1 * 768 + ck, bonus);
              if (pck2 >= 0) update_hist(e->cont2, pck2 * 768 + ck, bonus);
              for (j = 0; j < nquiets - 1; j++) {
                update_hist(e->history, quiets[j], -bonus);
                if (pck1 >= 0) update_hist(e->cont1, pck1 * 768 + qcks[j], -bonus);
                if (pck2 >= 0) update_hist(e->cont2, pck2 * 768 + qcks[j], -bonus);
              }
            }
            break;
          }
        }
      }
    }
  }

  if (legal == 0) {
    if (incheck) return -MATE + ply;
    return P->contempt;
  }

  if (P->use_tt) {
    int flag = best >= beta ? LOWER : (best > alpha_orig ? EXACT : UPPER);
    tt_store(e, e->hash, best_move, depth > 0 ? depth : 0, flag, to_tt(best, ply));
  }
  return best;
}

/* ------------------------------------------------------------------------- */
/* Lua interface                                                              */
/* ------------------------------------------------------------------------- */

static Engine *get_engine(lua_State *L) {
  Engine *e = (Engine *)lua_touserdata(L, lua_upvalueindex(1));
  return e;
}

static lua_Number field_num(lua_State *L, int t, const char *k) {
  lua_Number v;
  int isnum = 0;
  lua_getfield(L, t, k);
  v = lua_tonumberx(L, -1, &isnum);
  if (!isnum) luaL_error(L, "fig_core.init: missing numeric parameter '%s'", k);
  lua_pop(L, 1);
  return v;
}

static int field_int(lua_State *L, int t, const char *k) { return (int)field_num(L, t, k); }

static int field_bool(lua_State *L, int t, const char *k) {
  int v;
  lua_getfield(L, t, k);
  v = lua_toboolean(L, -1);
  lua_pop(L, 1);
  return v;
}

/* read t[k][1..n] (Lua array) into out[off .. off+n-1] */
static void field_array(lua_State *L, int t, const char *k, int n, int off, int *out) {
  int i;
  lua_getfield(L, t, k);
  if (lua_type(L, -1) != LUA_TTABLE) luaL_error(L, "fig_core.init: missing array parameter '%s'", k);
  for (i = 1; i <= n; i++) {
    int isnum = 0;
    lua_rawgeti(L, -1, i);
    out[off + i - 1] = (int)lua_tonumberx(L, -1, &isnum);
    if (!isnum) luaL_error(L, "fig_core.init: bad element %d of '%s'", i, k);
    lua_pop(L, 1);
  }
  lua_pop(L, 1);
}

static void field_darray(lua_State *L, int t, const char *k, int n, double *out) {
  int i;
  lua_getfield(L, t, k);
  if (lua_type(L, -1) != LUA_TTABLE) luaL_error(L, "fig_core.init: missing array parameter '%s'", k);
  for (i = 1; i <= n; i++) {
    lua_rawgeti(L, -1, i);
    out[i - 1] = lua_tonumber(L, -1);
    lua_pop(L, 1);
  }
  lua_pop(L, 1);
}

static u64 int_at(lua_State *L, int t, lua_Integer i) {
  u64 v;
  lua_rawgeti(L, t, i);
  v = (u64)lua_tointeger(L, -1);
  lua_pop(L, 1);
  return v;
}

/* init(params): params is the flat table built by src/search/native.lua */
static int l_init(lua_State *L) {
  Engine *e = get_engine(L);
  Params *P = &e->P;
  int p, sq, i;
  luaL_checktype(L, 1, LUA_TTABLE);

  if (field_int(L, 1, "max_ply") != MAX_PLY)
    return luaL_error(L, "fig_core: config.max_ply must be %d (compiled in)", MAX_PLY);

  P->aspiration_window = field_int(L, 1, "aspiration_window");
  P->aspiration_min_depth = field_int(L, 1, "aspiration_min_depth");
  P->null_move = field_bool(L, 1, "null_move");
  P->null_move_min_depth = field_int(L, 1, "null_move_min_depth");
  P->null_base = field_int(L, 1, "null_base");
  P->null_div = field_int(L, 1, "null_div");
  P->razoring = field_bool(L, 1, "razoring");
  P->razor_margin = field_int(L, 1, "razor_margin");
  P->lmr = field_bool(L, 1, "lmr");
  P->lmr_min_depth = field_int(L, 1, "lmr_min_depth");
  P->lmr_min_moves = field_int(L, 1, "lmr_min_moves");
  P->futility = field_bool(L, 1, "futility");
  field_array(L, 1, "futility_margin", 4, 0, P->futility_margin);
  P->reverse_futility = field_bool(L, 1, "reverse_futility");
  P->reverse_futility_margin = field_int(L, 1, "reverse_futility_margin");
  P->check_extension = field_bool(L, 1, "check_extension");
  P->use_tt = field_bool(L, 1, "use_tt");
  P->delta_margin = field_int(L, 1, "delta_margin");
  P->contempt = field_int(L, 1, "contempt");
  P->max_depth = field_int(L, 1, "max_depth");

  P->tempo = field_int(L, 1, "tempo");
  P->bishop_pair_mg = field_int(L, 1, "bishop_pair_mg");
  P->bishop_pair_eg = field_int(L, 1, "bishop_pair_eg");
  P->doubled_mg = field_int(L, 1, "doubled_mg");
  P->doubled_eg = field_int(L, 1, "doubled_eg");
  P->isolated_mg = field_int(L, 1, "isolated_mg");
  P->isolated_eg = field_int(L, 1, "isolated_eg");
  P->backward_mg = field_int(L, 1, "backward_mg");
  P->backward_eg = field_int(L, 1, "backward_eg");
  P->supported_mg = field_int(L, 1, "supported_mg");
  P->supported_eg = field_int(L, 1, "supported_eg");
  P->phalanx_mg = field_int(L, 1, "phalanx_mg");
  P->phalanx_eg = field_int(L, 1, "phalanx_eg");
  P->center_atk_mg = field_int(L, 1, "center_atk_mg");
  P->center_atk_eg = field_int(L, 1, "center_atk_eg");
  field_array(L, 1, "passed_mg", 8, 0, P->passed_mg);
  field_array(L, 1, "passed_eg", 8, 0, P->passed_eg);
  P->blocked_factor = field_num(L, 1, "blocked_factor");
  P->rook_open_mg = field_int(L, 1, "rook_open_mg");
  P->rook_open_eg = field_int(L, 1, "rook_open_eg");
  P->rook_semi_mg = field_int(L, 1, "rook_semi_mg");
  P->rook_semi_eg = field_int(L, 1, "rook_semi_eg");
  P->rook_7th_mg = field_int(L, 1, "rook_7th_mg");
  P->rook_7th_eg = field_int(L, 1, "rook_7th_eg");
  P->outpost_mg = field_int(L, 1, "outpost_mg");
  P->outpost_eg = field_int(L, 1, "outpost_eg");
  P->outpost_sup_mg = field_int(L, 1, "outpost_sup_mg");
  P->outpost_sup_eg = field_int(L, 1, "outpost_sup_eg");
  P->undev_mg = field_int(L, 1, "undev_mg");
  P->undev_eg = field_int(L, 1, "undev_eg");
  field_array(L, 1, "mob_mg", 4, 2, P->mob_mg);       /* N B R Q -> types 2..5 */
  field_array(L, 1, "mob_eg", 4, 2, P->mob_eg);
  field_array(L, 1, "mob_base", 4, 2, P->mob_base);
  P->shield_front = field_int(L, 1, "shield_front");
  P->shield_second = field_int(L, 1, "shield_second");
  P->shield_missing = field_int(L, 1, "shield_missing");
  P->open_near_king = field_int(L, 1, "open_near_king");
  P->semi_near_king = field_int(L, 1, "semi_near_king");
  field_array(L, 1, "attack_w", 4, 2, P->attack_w);
  field_darray(L, 1, "attack_mult", 9, P->attack_mult);
  P->attack_div = field_num(L, 1, "attack_div");
  P->attack_cap = field_int(L, 1, "attack_cap");
  field_array(L, 1, "tp_mg", 4, 2, P->tp_mg);
  field_array(L, 1, "tp_eg", 4, 2, P->tp_eg);
  P->tm_mg = field_int(L, 1, "tm_mg");
  P->tm_eg = field_int(L, 1, "tm_eg");
  field_array(L, 1, "pkd", 8, 0, P->pkd);
  P->noqueen_div = field_int(L, 1, "noqueen_div");
  P->drawish_margin = field_int(L, 1, "drawish_margin");
  P->mop_center = field_int(L, 1, "mop_center");
  P->mop_distance = field_int(L, 1, "mop_distance");
  P->mop_margin = field_int(L, 1, "mop_margin");
  P->opp_bishops = field_num(L, 1, "opp_bishops");
  field_array(L, 1, "eg_val", 5, 1, P->eg_val);

  /* material + PST tables vmg[p][sq] / veg[p][sq], p = 1..12, sq = 1..120 */
  lua_getfield(L, 1, "vmg");
  lua_getfield(L, 1, "veg");
  for (p = 1; p <= 12; p++) {
    lua_rawgeti(L, -2, p);
    lua_rawgeti(L, -2, p);
    for (sq = 0; sq <= 120; sq++) {
      if (sq >= 21 && sq <= 98 && IS_SQUARE[sq]) {
        P->vmg[p][sq] = (int)int_at(L, -2, sq);
        P->veg[p][sq] = (int)int_at(L, -1, sq);
      } else {
        P->vmg[p][sq] = 0;
        P->veg[p][sq] = 0;
      }
    }
    lua_pop(L, 2);
  }
  lua_pop(L, 2);

  /* Zobrist keys */
  lua_getfield(L, 1, "zpiece");
  for (p = 1; p <= 12; p++) {
    lua_rawgeti(L, -1, p);
    for (sq = 0; sq <= 120; sq++) e->zp[p][sq] = sq >= 1 ? int_at(L, -1, sq) : 0;
    lua_pop(L, 1);
  }
  lua_pop(L, 1);
  for (sq = 0; sq <= 120; sq++) e->zp[0][sq] = 0;
  lua_getfield(L, 1, "zside");
  e->zside = (u64)lua_tointeger(L, -1);
  lua_pop(L, 1);
  lua_getfield(L, 1, "zcastle");          /* zcastle[mask + 1] for mask 0..15 */
  for (i = 0; i < 16; i++) e->zcastle[i] = int_at(L, -1, i + 1);
  lua_pop(L, 1);
  lua_getfield(L, 1, "zep");              /* zep[file + 1] for files 0..7 -> index by sq % 10 */
  e->zep[0] = 0;
  for (i = 1; i <= 8; i++) e->zep[i] = int_at(L, -1, i);
  lua_pop(L, 1);
  return 0;
}

/* copy a Lua position table into the engine */
static void load_position(lua_State *L, Engine *e, int t) {
  int i, n, sq;
  lua_getfield(L, t, "board");
  for (i = 0; i <= 120; i++) e->board[i] = 13;
  for (i = 1; i <= 120; i++) {
    lua_rawgeti(L, -1, i);
    e->board[i] = (int)lua_tointeger(L, -1);
    lua_pop(L, 1);
  }
  lua_pop(L, 1);
  e->side = field_int(L, t, "side");
  e->castle = field_int(L, t, "castle");
  e->ep = field_int(L, t, "ep");
  e->half = field_int(L, t, "half");
  lua_getfield(L, t, "hash");
  e->hash = (u64)lua_tointeger(L, -1);
  lua_pop(L, 1);
  n = field_int(L, t, "n");
  if (n < 0) n = 0;

  for (i = 0; i < 13; i++) e->count[i] = 0;
  e->ksq[0] = e->ksq[1] = 0;
  e->psq_mg = e->psq_eg = 0;
  e->pkey = 0;
  for (sq = 21; sq <= 98; sq++) {
    int p = e->board[sq];
    if (p != 0 && p != 13) {
      pl_add(e, p, sq);
      if (p == 6) e->ksq[0] = sq; else if (p == 12) e->ksq[1] = sq;
    }
  }

  if (n + MAX_PLY + 16 > e->cap) {
    int cap = n + MAX_PLY + 64;
    e->hist = (u64 *)realloc(e->hist, (size_t)(cap + 2) * sizeof(u64));
    e->u_move = (int *)realloc(e->u_move, (size_t)(cap + 2) * sizeof(int));
    e->u_cap = (int *)realloc(e->u_cap, (size_t)(cap + 2) * sizeof(int));
    e->u_castle = (int *)realloc(e->u_castle, (size_t)(cap + 2) * sizeof(int));
    e->u_ep = (int *)realloc(e->u_ep, (size_t)(cap + 2) * sizeof(int));
    e->u_half = (int *)realloc(e->u_half, (size_t)(cap + 2) * sizeof(int));
    if (!e->hist || !e->u_move || !e->u_cap || !e->u_castle || !e->u_ep || !e->u_half)
      luaL_error(L, "fig_core: out of memory");
    e->cap = cap;
  }
  /* only the reversible window is needed for repetition detection, but copy
     everything the Lua side has so behaviour is identical */
  lua_getfield(L, t, "hist");
  for (i = 1; i <= n + 1; i++) e->hist[i] = int_at(L, -1, i);
  lua_pop(L, 1);
  e->hist[n + 1] = e->hash;
  e->n = n;
}

static void push_move_list(lua_State *L, const int *moves, int n) {
  int i;
  lua_createtable(L, n, 0);
  for (i = 0; i < n; i++) {
    lua_pushinteger(L, moves[i]);
    lua_rawseti(L, -2, i + 1);
  }
}

static void score_text(char *buf, size_t sz, int score) {
  if (score >= MATE_BOUND) snprintf(buf, sz, "mate %d", (MATE - score + 1) / 2);
  else if (score <= -MATE_BOUND) snprintf(buf, sz, "mate -%d", (MATE + score + 1) / 2);
  else snprintf(buf, sz, "cp %d", score);
}

static void move_uci(int m, char *out) {
  static const char promo_chars[6] = {0, 0, 'n', 'b', 'r', 'q'};
  int from = m & 127, to = (m >> 7) & 127, promo = (m >> 14) & 7, k = 0;
  if (m == 0) { strcpy(out, "0000"); return; }
  out[k++] = (char)('a' + from % 10 - 1);
  out[k++] = (char)('1' + from / 10 - 2);
  out[k++] = (char)('a' + to % 10 - 1);
  out[k++] = (char)('1' + to / 10 - 2);
  if (promo) out[k++] = promo_chars[promo];
  out[k] = 0;
}

/* ------------------------------------------------------------------------- */
/* parallel search (Lazy SMP)                                                 */
/* ------------------------------------------------------------------------- */
/*
 * With Threads > 1, helper threads search the same root position at the same
 * time, each with its own board, move stacks, history tables and caches, and
 * all sharing the transposition table. Nothing else is shared: the helpers
 * only make the main thread's search faster by filling the table with
 * results it can reuse (move ordering and cutoffs), and odd-numbered helpers
 * start one ply deeper so the threads do not walk in lockstep. The main
 * thread alone decides the move, reports, and manages time; when it stops it
 * tells the helpers to stop and waits for them. Helpers do not probe the
 * endgame tables (the probing code is not thread-safe); the main thread still
 * does, before any table lookup. Searches with a node limit stay on one
 * thread so they remain deterministic. Built with FIG_NO_THREADS (no
 * pthreads), Threads is always 1.
 */
static Engine *smp_helper(Engine *e, int k) {
  Engine *h = e->helpers[k];
  if (h) return h;
  h = (Engine *)calloc(1, sizeof(Engine));
  if (!h) return NULL;
  h->cont1 = (int *)calloc(CONT_SIZE, sizeof(int));
  h->cont2 = (int *)calloc(CONT_SIZE, sizeof(int));
  h->pcache = (PawnEntry *)calloc(PCACHE, sizeof(PawnEntry));
  if (!h->cont1 || !h->cont2 || !h->pcache) {
    free(h->cont1); free(h->cont2); free(h->pcache); free(h);
    return NULL;
  }
  e->helpers[k] = h;
  return h;
}

/* copy the main engine's position, parameters and table pointers into h */
static int smp_sync(Engine *h, Engine *e, int id) {
  int *c1 = h->cont1, *c2 = h->cont2, cap = h->cap, i;
  PawnEntry *pc = h->pcache;
  u64 *hist = h->hist;
  int *um = h->u_move, *uc = h->u_cap, *ucs = h->u_castle, *ue = h->u_ep, *uh = h->u_half;
  memcpy(h, e, sizeof(Engine));
  h->cont1 = c1; h->cont2 = c2; h->pcache = pc;
  h->hist = hist; h->u_move = um; h->u_cap = uc; h->u_castle = ucs; h->u_ep = ue; h->u_half = uh;
  h->cap = cap;
  if (h->cap < e->cap) {
    int nc = e->cap;
    h->hist = (u64 *)realloc(h->hist, (size_t)(nc + 2) * sizeof(u64));
    h->u_move = (int *)realloc(h->u_move, (size_t)(nc + 2) * sizeof(int));
    h->u_cap = (int *)realloc(h->u_cap, (size_t)(nc + 2) * sizeof(int));
    h->u_castle = (int *)realloc(h->u_castle, (size_t)(nc + 2) * sizeof(int));
    h->u_ep = (int *)realloc(h->u_ep, (size_t)(nc + 2) * sizeof(int));
    h->u_half = (int *)realloc(h->u_half, (size_t)(nc + 2) * sizeof(int));
    if (!h->hist || !h->u_move || !h->u_cap || !h->u_castle || !h->u_ep || !h->u_half) return 0;
    h->cap = nc;
  }
  for (i = 0; i <= e->n + 1; i++) h->hist[i] = e->hist[i];
  h->tb = NULL;
  h->L = NULL;
  h->info_idx = 0;
  h->is_helper = 1;
  h->thread_id = id;
  h->smp_stop = &e->smp_stop_flag;
  h->nthreads = 1;
  for (i = 0; i < MAX_THREADS; i++) h->helpers[i] = NULL;
  h->nodes = 0;
  h->stopped = 0;
  h->root_hint = 0;
  h->done_depth = 0;
  h->done_pv_n = 0;
  return 1;
}

static void *smp_worker(void *arg) {
  Engine *h = (Engine *)arg;
  const Params *P = &h->P;
  int depth, score = 0;
  for (depth = 1 + (h->thread_id & 1); depth <= h->go_max_depth; depth++) {
    int window = P->aspiration_window, alpha = -INF, beta = INF, v = 0;
    if (depth >= P->aspiration_min_depth) { alpha = score - window; beta = score + window; }
    for (;;) {
      v = negamax(h, depth, alpha, beta, 1, 1, 0);
      if (h->stopped) break;
      if (v <= alpha && alpha > -INF) {
        beta = fdiv(alpha + beta, 2);
        alpha -= window * 2;
        if (alpha < -INF) alpha = -INF;
        window *= 2;
      } else if (v >= beta && beta < INF) {
        beta += window * 2;
        if (beta > INF) beta = INF;
        window *= 2;
      } else {
        break;
      }
    }
    if (h->stopped) break;
    score = v;
    if (h->pv_len[1] >= 1) {
      int i, n = h->pv_len[1];
      h->root_hint = h->pv[1][1];
      for (i = 1; i <= n; i++) h->done_pv[i - 1] = h->pv[1][i];
      h->done_score = v;
      h->done_pv_n = n;
      h->done_depth = depth;          /* written last: the main thread reads it after join */
    }
  }
  return NULL;
}

static i64 total_nodes(Engine *e) {
  i64 n = e->nodes;
  int k;
  for (k = 1; k < MAX_THREADS; k++) if (e->helpers[k]) n += e->helpers[k]->nodes;
  return n;
}

/*
 * go(position, limits, info) -> result table
 *   position: { board, side, castle, ep, half, hash, hist, n }
 *   limits:   { soft_ms, hard_ms (nil = none), nodes, depth, infinite }
 *             (time allocation is done in Lua by search/timeman.lua)
 *   info:     function(line) or nil
 */
static int l_go(lua_State *L) {
  Engine *e = get_engine(L);
  const Params *P = &e->P;
  int root[MAX_MOVES], root_n, max_depth, depth, score = 0, prev_best = -1, stable = 0, prev_score = 0;
  int timed, infinite, best = 0, res_depth = 0, res_score = 0, res_pv[PLY_SLOTS], res_pv_n = 0, isnum, i, tbroot;
  int smp;
#ifndef FIG_NO_THREADS
  int nh = 0;
  pthread_t tids[MAX_THREADS];
#endif
  lua_Number v;

  luaL_checktype(L, 1, LUA_TTABLE);
  luaL_checktype(L, 2, LUA_TTABLE);
  load_position(L, e, 1);

  lua_getfield(L, 2, "soft_ms");
  v = lua_tonumberx(L, -1, &isnum);
  e->soft_ms = isnum ? v : -1;
  lua_pop(L, 1);
  lua_getfield(L, 2, "hard_ms");
  v = lua_tonumberx(L, -1, &isnum);
  e->hard_ms = isnum ? v : -1;
  lua_pop(L, 1);
  lua_getfield(L, 2, "nodes");
  v = lua_tonumberx(L, -1, &isnum);
  e->node_limit = isnum ? (i64)v : -1;
  lua_pop(L, 1);
  lua_getfield(L, 2, "depth");
  v = lua_tonumberx(L, -1, &isnum);
  max_depth = isnum ? (int)v : P->max_depth;
  lua_pop(L, 1);
  infinite = field_bool(L, 2, "infinite");
  if (max_depth > P->max_depth) max_depth = P->max_depth;
  timed = e->hard_ms >= 0;

  e->L = L;
  e->info_idx = lua_type(L, 3) == LUA_TFUNCTION ? 3 : 0;

  e->nodes = 0;
  e->st_inner = e->st_qnodes = e->st_fh = e->st_fh1 = e->st_fh_idx = e->st_gen = 0;
  e->st_ttcut = e->st_nullcut = e->st_rfp = e->st_lmp = e->st_researches = 0;
  e->stopped = 0;
  e->can_stop = 0;
  smp = e->nthreads > 1 && e->node_limit < 0;
  e->use_wall = smp;
  if (smp) e->start_wall = wall_ms();
  for (i = 1; i < MAX_THREADS; i++) if (e->helpers[i]) e->helpers[i]->nodes = 0;
  e->start_clock = clock();
  e->root_hint = 0;

  for (i = 0; i < PLY_SLOTS; i++) { e->killers[i][0] = e->killers[i][1] = 0; }
  for (i = 0; i < HIST_SIZE; i++) { e->history[i] = fdiv(e->history[i], 4); e->counter[i] = 0; }
  for (i = 1; i < PLY_SLOTS; i++) { e->evals[i] = -INF; e->cur_key[i] = 0; e->cur_ck[i] = -1; }
  e->cur_key[0] = 0;
  e->cur_ck[0] = -1;
  e->tt_age = (e->tt_age + 1) & 255;

  root_n = generate_legal(e, root);
  /* tablebase position at the root: play the best move by the tables (fastest
     win, longest defence) without searching, and follow the tables for the PV */
  /*
   * Root tablebase shortcut: play the table's best move without searching.
   * Only when the table's answer is the game's answer: not when a root move
   * repeats a position of the game history (the search scores that as a
   * draw), and not when the fifty-move counter could run out before the mate
   * (tables count moves to mate, not to the next capture or pawn move). In
   * those cases the normal search runs; it probes the tables at every node
   * after its own repetition and fifty-move checks.
   */
  if (root_n > 0 && e->tb && (tbroot = tb_probe_search(e)) >= 0 && tbroot != 128 &&
      e->half + (tbroot == 0 ? 0 : tbroot < 128 ? 2 * tbroot - 1 : 2 * (tbroot - 128)) < 100) {
    int tbbest, child, rep = 0;
    for (i = 0; i < root_n && !rep; i++) {
      if (!make(e, root[i])) continue;
      rep = is_repetition(e);
      unmake(e);
    }
    if (!rep && tb_best_move(e, root, root_n, &tbbest, &child)) {
      int made = 0, list[MAX_MOVES];
      best = tbbest;
      res_depth = 1;
      res_score = tb_score(e, child == 0 ? 0 : (child >= 128 ? 1 + (2 * (child - 128) + 1 - 1) / 2 : 128 + (2 * child - 1 + 1) / 2), 1);
      res_pv[res_pv_n++] = tbbest;
      make(e, tbbest);
      made++;
      while (res_pv_n < 40 && tb_probe_search(e) > 0) {     /* stop at draws and mates */
        int n2 = generate_legal(e, list), mv, cb;
        if (n2 == 0 || !tb_best_move(e, list, n2, &mv, &cb)) break;
        res_pv[res_pv_n++] = mv;
        make(e, mv);
        made++;
      }
      while (made-- > 0) unmake(e);
      e->nodes = root_n;
      if (e->info_idx) {
        char line[1024], st[32], mv[8];
        size_t len;
        score_text(st, sizeof st, res_score);
        len = (size_t)snprintf(line, sizeof line, "info depth 1 score %s nodes %lld nps 0 time 0 hashfull 0 pv",
                               st, (long long)e->nodes);
        for (i = 0; i < res_pv_n && len + 8 < sizeof line; i++) {
          move_uci(res_pv[i], mv);
          len += (size_t)snprintf(line + len, sizeof line - len, " %s", mv);
        }
        lua_pushvalue(L, e->info_idx);
        lua_pushstring(L, line);
        lua_call(L, 1, 0);
      }
      goto finish;
    }
  }
  if (root_n > 0) {
    best = root[0];
#ifndef FIG_NO_THREADS
    if (smp && root_n > 1) {
      int k;
      e->smp_stop_flag = 0;
      for (k = 1; k < e->nthreads && k < MAX_THREADS; k++) {
        Engine *h = smp_helper(e, k);
        if (!h || !smp_sync(h, e, k)) break;
        h->go_max_depth = max_depth;
        if (pthread_create(&tids[nh], NULL, smp_worker, h) != 0) break;
        nh++;
      }
    }
#endif
    for (depth = 1; depth <= max_depth; depth++) {
      int window = P->aspiration_window, alpha = -INF, beta = INF, iter_score = 0;
      double ms, factor;
      if (depth >= P->aspiration_min_depth) { alpha = score - window; beta = score + window; }
      for (;;) {
        iter_score = negamax(e, depth, alpha, beta, 1, 1, 0);
        if (e->stopped) break;
        if (e->pv_len[1] >= 1) { best = e->pv[1][1]; e->root_hint = e->pv[1][1]; }
        if (iter_score <= alpha && alpha > -INF) {
          beta = fdiv(alpha + beta, 2);
          alpha = alpha - window * 2;
          if (alpha < -INF) alpha = -INF;
          window *= 2;
        } else if (iter_score >= beta && beta < INF) {
          beta = beta + window * 2;
          if (beta > INF) beta = INF;
          window *= 2;
        } else {
          break;
        }
      }
      if (e->stopped) {
        if (e->pv_len[1] >= 1) best = e->pv[1][1];
        break;
      }
      score = iter_score;
      res_score = score;
      res_depth = depth;
      res_pv_n = e->pv_len[1];
      for (i = 1; i <= res_pv_n; i++) res_pv[i - 1] = e->pv[1][i];
      e->can_stop = 1;

      ms = elapsed_ms(e);
      if (e->info_idx) {
        char line[4096], st[32], mv[8];
        size_t len;
        snprintf(st, sizeof st, "%s", "");
        score_text(st, sizeof st, score);
        i64 tn = total_nodes(e);
        len = (size_t)snprintf(line, sizeof line, "info depth %d score %s nodes %lld nps %lld time %lld hashfull %d pv",
                               depth, st, (long long)tn,
                               ms > 0 ? (long long)floor((double)tn * 1000.0 / ms) : 0LL,
                               (long long)floor(ms), tt_hashfull(e));
        for (i = 0; i < res_pv_n && len + 8 < sizeof line; i++) {
          move_uci(res_pv[i], mv);
          len += (size_t)snprintf(line + len, sizeof line - len, " %s", mv);
        }
        lua_pushvalue(L, e->info_idx);
        lua_pushstring(L, line);
        lua_call(L, 1, 0);
      }

      {
        int pv1 = res_pv_n >= 1 ? res_pv[0] : -1;
        if (pv1 == prev_best) stable++; else stable = 0;
        prev_best = pv1;
      }
      factor = 0.5;
      if (depth >= 6) {
        if (stable >= 3) factor = 0.35; else if (stable == 0) factor = 0.7;
        if (prev_score - score >= 30) factor = factor + 0.2;
      }
      prev_score = score;

      if (timed) {
        if (root_n == 1 && !infinite) break;
        if (e->soft_ms >= 0 && ms >= e->soft_ms * factor) break;
      }
      if (!infinite && score >= MATE_BOUND && (MATE - score) <= depth) break;
      if (e->node_limit >= 0 && e->nodes >= e->node_limit) break;
    }
  }
#ifndef FIG_NO_THREADS
  if (nh > 0) {
    int k, chosen = 0;
    e->smp_stop_flag = 1;
    for (i = 0; i < nh; i++) pthread_join(tids[i], NULL);
    e->nodes = total_nodes(e);
    /* play the result of the deepest completed iteration of any thread
       (ties go to the main thread) */
    for (k = 1; k <= nh; k++) {
      Engine *h = e->helpers[k];
      if (h && h->done_depth > res_depth && h->done_pv_n >= 1) {
        res_depth = h->done_depth;
        res_score = h->done_score;
        res_pv_n = h->done_pv_n;
        for (i = 0; i < res_pv_n; i++) res_pv[i] = h->done_pv[i];
        best = res_pv[0];
        chosen = k;
      }
    }
    if (chosen && e->info_idx) {
      char line[4096], st[32], mv[8];
      double ms = elapsed_ms(e);
      size_t len;
      score_text(st, sizeof st, res_score);
      len = (size_t)snprintf(line, sizeof line, "info depth %d score %s nodes %lld nps %lld time %lld hashfull %d pv",
                             res_depth, st, (long long)e->nodes,
                             ms > 0 ? (long long)floor((double)e->nodes * 1000.0 / ms) : 0LL,
                             (long long)floor(ms), tt_hashfull(e));
      for (i = 0; i < res_pv_n && len + 8 < sizeof line; i++) {
        move_uci(res_pv[i], mv);
        len += (size_t)snprintf(line + len, sizeof line - len, " %s", mv);
      }
      lua_pushvalue(L, e->info_idx);
      lua_pushstring(L, line);
      lua_call(L, 1, 0);
    }
  }
#endif

finish:
  lua_createtable(L, 0, 8);
  if (root_n > 0) { lua_pushinteger(L, best); lua_setfield(L, -2, "best"); }
  if (res_pv_n >= 2) { lua_pushinteger(L, res_pv[1]); lua_setfield(L, -2, "ponder"); }
  lua_pushinteger(L, res_score); lua_setfield(L, -2, "score");
  lua_pushinteger(L, res_depth); lua_setfield(L, -2, "depth");
  lua_pushinteger(L, (lua_Integer)e->nodes); lua_setfield(L, -2, "nodes");
  lua_pushinteger(L, root_n > 0 ? (lua_Integer)floor(elapsed_ms(e)) : 0); lua_setfield(L, -2, "time_ms");
  push_move_list(L, res_pv, res_pv_n); lua_setfield(L, -2, "pv");
  e->L = NULL;
  e->info_idx = 0;
  return 1;
}

static int l_set_hash(lua_State *L) {
  Engine *e = get_engine(L);
  lua_Integer mb = luaL_checkinteger(L, 1);
  if (!tt_resize(e, mb)) return luaL_error(L, "fig_core: cannot allocate %d MB hash", (int)mb);
  memset(e->ec_k, 0, sizeof e->ec_k);
  return 0;
}

static int l_clear_hash(lua_State *L) {
  Engine *e = get_engine(L);
  tt_clear(e);
  memset(e->ec_k, 0, sizeof e->ec_k);
  memset(e->ec_v, 0, sizeof e->ec_v);
  memset(e->cont1, 0, CONT_SIZE * sizeof(int));
  memset(e->cont2, 0, CONT_SIZE * sizeof(int));
  memset(e->history, 0, sizeof e->history);
  memset(e->counter, 0, sizeof e->counter);
  return 0;
}

static int l_tt_size(lua_State *L) {
  lua_pushinteger(L, (lua_Integer)get_engine(L)->tt_size);
  return 1;
}

static int l_slots_for_mb(lua_State *L) {
  lua_pushinteger(L, (lua_Integer)slots_for_mb(luaL_checkinteger(L, 1)));
  return 1;
}

static int l_evaluate(lua_State *L) {
  Engine *e = get_engine(L);
  luaL_checktype(L, 1, LUA_TTABLE);
  load_position(L, e, 1);
  lua_pushinteger(L, evaluate(e));
  return 1;
}

static int l_see_ge(lua_State *L) {
  int b[121], i, m, thr;
  luaL_checktype(L, 1, LUA_TTABLE);
  for (i = 0; i <= 120; i++) b[i] = 13;
  for (i = 1; i <= 120; i++) {
    lua_rawgeti(L, 1, i);
    b[i] = (int)lua_tointeger(L, -1);
    lua_pop(L, 1);
  }
  m = (int)luaL_checkinteger(L, 2);
  thr = (int)luaL_checkinteger(L, 3);
  lua_pushboolean(L, see_ge(b, m, thr));
  return 1;
}

static int l_perft(lua_State *L) {
  Engine *e = get_engine(L);
  int depth = (int)luaL_checkinteger(L, 2);
  luaL_checktype(L, 1, LUA_TTABLE);
  load_position(L, e, 1);
  lua_pushinteger(L, (lua_Integer)perft(e, depth));
  return 1;
}

static int l_legal_moves(lua_State *L) {
  Engine *e = get_engine(L);
  int list[MAX_MOVES], n;
  luaL_checktype(L, 1, LUA_TTABLE);
  load_position(L, e, 1);
  n = generate_legal(e, list);
  push_move_list(L, list, n);
  return 1;
}

static void ensure_cap(Engine *e, int need) {
  if (need + 4 > e->cap) {
    int cap = need + 64;
    e->hist = (u64 *)realloc(e->hist, (size_t)(cap + 2) * sizeof(u64));
    e->u_move = (int *)realloc(e->u_move, (size_t)(cap + 2) * sizeof(int));
    e->u_cap = (int *)realloc(e->u_cap, (size_t)(cap + 2) * sizeof(int));
    e->u_castle = (int *)realloc(e->u_castle, (size_t)(cap + 2) * sizeof(int));
    e->u_ep = (int *)realloc(e->u_ep, (size_t)(cap + 2) * sizeof(int));
    e->u_half = (int *)realloc(e->u_half, (size_t)(cap + 2) * sizeof(int));
    e->cap = cap;
  }
}

static int tb_find(TBState *S, const char *name) {
  int i;
  for (i = 0; i < TB_COUNT; i++) if (strcmp(S->t[i].name, name) == 0) return i;
  return -1;
}

/* tb_config(path, enabled): set the tablebase directory (tables load lazily) */
static int l_tb_config(lua_State *L) {
  Engine *e = get_engine(L);
  const char *path = lua_tolstring(L, 1, NULL);
  if (!e->tb) e->tb = tb_new();
  if (!e->tb) return luaL_error(L, "fig_core: out of memory");
  if (path && strcmp(path, e->tb->path) != 0) {
    tb_free_data(e->tb);
    snprintf(e->tb->path, sizeof e->tb->path, "%s", path);
  }
  e->tb->enabled = lua_toboolean(L, 2);
  return 0;
}

/* tb_generate(name, dir) -> true, bytes, max_dtm | false, message */
static int l_tb_generate(lua_State *L) {
  Engine *e = get_engine(L);
  const char *name = lua_tolstring(L, 1, NULL), *dir = lua_tolstring(L, 2, NULL);
  char err[256] = "";
  size_t size = 0;
  int id, maxd = 0;
  if (!name || !dir) return luaL_error(L, "tb_generate(name, dir)");
  if (!e->tb) e->tb = tb_new();
  if (strcmp(dir, e->tb->path) != 0) { tb_free_data(e->tb); snprintf(e->tb->path, sizeof e->tb->path, "%s", dir); }
  id = tb_find(e->tb, name);
  if (id < 0) { lua_pushboolean(L, 0); lua_pushstring(L, "unknown table"); return 2; }
  ensure_cap(e, 64);
  if (!tb_generate(e, e->tb, id, dir, err, sizeof err, &size, &maxd)) {
    lua_pushboolean(L, 0); lua_pushstring(L, err); return 2;
  }
  lua_pushboolean(L, 1);
  lua_pushinteger(L, (lua_Integer)size);
  lua_pushinteger(L, maxd);
  return 3;
}

/* tb_verify(name) -> { positions, wins, draws, losses, max_win, max_loss, errors } | nil */
static int l_tb_verify(lua_State *L) {
  Engine *e = get_engine(L);
  const char *name = lua_tolstring(L, 1, NULL);
  i64 st[7];
  int id, i;
  static const char *keys[7] = {"positions", "wins", "draws", "losses", "max_win", "max_loss", "errors"};
  if (!e->tb || !name || (id = tb_find(e->tb, name)) < 0) { lua_pushnil(L); return 1; }
  ensure_cap(e, 64);
  if (!tb_verify(e, e->tb, id, st)) { lua_pushnil(L); return 1; }
  lua_createtable(L, 0, 7);
  for (i = 0; i < 7; i++) { lua_pushinteger(L, (lua_Integer)st[i]); lua_setfield(L, -2, keys[i]); }
  return 1;
}

/* tb_probe(pos) -> nil | "draw" / "win" / "loss", distance to mate in plies */
static int l_tb_probe(lua_State *L) {
  Engine *e = get_engine(L);
  int b;
  luaL_checktype(L, 1, LUA_TTABLE);
  load_position(L, e, 1);
  if (!e->tb) { lua_pushnil(L); return 1; }
  {
    int saved = e->tb->enabled;
    e->tb->enabled = 1;
    b = tb_probe_search(e);
    e->tb->enabled = saved;
  }
  if (b < 0) { lua_pushnil(L); return 1; }
  if (b == 0) { lua_pushstring(L, "draw"); lua_pushinteger(L, 0); }
  else if (b < 128) { lua_pushstring(L, "win"); lua_pushinteger(L, 2 * b - 1); }
  else { lua_pushstring(L, "loss"); lua_pushinteger(L, 2 * (b - 128)); }
  return 2;
}

static int l_tb_names(lua_State *L) {
  int i;
  lua_createtable(L, TB_COUNT, 0);
  for (i = 0; i < TB_COUNT; i++) { lua_pushstring(L, TB_DEFS[i].name); lua_rawseti(L, -2, i + 1); }
  return 1;
}

static int l_tb_hits(lua_State *L) {
  Engine *e = get_engine(L);
  lua_pushinteger(L, e->tb ? (lua_Integer)e->tb->hits : 0);
  return 1;
}

/* set_threads(n): search threads per go (1 = no helpers); returns the value in effect */
static int l_set_threads(lua_State *L) {
  Engine *e = get_engine(L);
  lua_Integer n = luaL_checkinteger(L, 1);
  if (n < 1) n = 1;
  if (n > MAX_THREADS) n = MAX_THREADS;
#ifdef FIG_NO_THREADS
  n = 1;
#endif
  e->nthreads = (int)n;
  lua_pushinteger(L, n);
  return 1;
}

/* core.stats() -> table of the last search's alpha-beta counters */
static int l_stats(lua_State *L) {
  Engine *e = get_engine(L);
  lua_createtable(L, 0, 12);
#define STAT(name, v) lua_pushinteger(L, (lua_Integer)(v)); lua_setfield(L, -2, name)
  STAT("nodes", e->nodes);
  STAT("qnodes", e->st_qnodes);
  STAT("inner", e->st_inner);
  STAT("generated", e->st_gen);
  STAT("fail_high", e->st_fh);
  STAT("fail_high_first", e->st_fh1);
  STAT("fail_high_index_sum", e->st_fh_idx);
  STAT("tt_cut", e->st_ttcut);
  STAT("null_cut", e->st_nullcut);
  STAT("rfp_cut", e->st_rfp);
  STAT("lmp_skip", e->st_lmp);
  STAT("researches", e->st_researches);
#undef STAT
  return 1;
}

static void init_tables(void) {
  static int done = 0;
  int sq, i;
  if (done) return;
  done = 1;
  for (i = 0; i < 130; i++) { IS_SQUARE[i] = 0; CENTER[i] = 0; }
  for (sq = 21; sq <= 98; sq++) {
    int f = sq % 10;
    IS_SQUARE[sq] = f >= 1 && f <= 8;
  }
  CENTER[54] = CENTER[55] = CENTER[64] = CENTER[65] = 1;
  for (sq = 0; sq <= 120; sq++) {
    CENTER_DIST[sq] = 0;
    castle_mask[sq] = 15;
  }
  for (sq = 21; sq <= 98; sq++) {
    if (IS_SQUARE[sq]) {
      int f = sq % 10 - 1, r = sq / 10 - 2;
      int df = f < 4 ? 3 - f : f - 4, dr = r < 4 ? 3 - r : r - 4;
      CENTER_DIST[sq] = df + dr;
    }
  }
  for (i = 0; i < 6; i++) castle_mask[CASTLE_MASK_SQ[i][0]] = CASTLE_MASK_SQ[i][1];
  for (i = 0; i <= 240; i++) LINE_DIR[i] = NEAR_KNIGHT[i] = NEAR_KING[i] = 0;
  for (i = 0; i < 8; i++) { NEAR_KNIGHT[KN[i] + 120] = 1; NEAR_KING[KG[i] + 120] = 1; }
  for (sq = 21; sq <= 98; sq++) {
    if (!IS_SQUARE[sq]) continue;
    for (i = 0; i < 8; i++) {
      int d = KG[i], t = sq + d;
      while (t >= 21 && t <= 98 && IS_SQUARE[t]) { LINE_DIR[t - sq + 120] = d; t += d; }
    }
  }
}

int luaopen_fig_core(lua_State *L) {
  static const luaL_Reg funcs[] = {
      {"init", l_init},           {"go", l_go},
      {"set_hash", l_set_hash},   {"clear_hash", l_clear_hash},
      {"tt_size", l_tt_size},     {"slots_for_mb", l_slots_for_mb},
      {"evaluate", l_evaluate},   {"see_ge", l_see_ge},
      {"perft", l_perft},         {"legal_moves", l_legal_moves},
      {"tb_config", l_tb_config}, {"tb_generate", l_tb_generate},
      {"tb_verify", l_tb_verify}, {"tb_probe", l_tb_probe},
      {"tb_names", l_tb_names},   {"tb_hits", l_tb_hits},
      {"stats", l_stats},         {"set_threads", l_set_threads},
      {NULL, NULL}};
  Engine *e;
  int d, m, sq;
  init_tables();
  e = (Engine *)calloc(1, sizeof(Engine));
  if (!e) return luaL_error(L, "fig_core: out of memory");
  e->nthreads = 1;
  e->cont1 = (int *)calloc(CONT_SIZE, sizeof(int));
  e->cont2 = (int *)calloc(CONT_SIZE, sizeof(int));
  e->pcache = (PawnEntry *)calloc(PCACHE, sizeof(PawnEntry));
  if (!e->cont1 || !e->cont2 || !e->pcache) return luaL_error(L, "fig_core: out of memory");
  for (d = 1; d <= 64; d++)
    for (m = 1; m <= 64; m++) e->LMR[d][m] = (int)floor(0.75 + log((double)d) * log((double)m) / 2.25);
  for (sq = 21; sq <= 98; sq++)
    if (IS_SQUARE[sq]) e->sq64[sq] = (sq / 10 - 2) * 8 + (sq % 10 - 1);
  for (d = 0; d < PLY_SLOTS; d++) {
    e->pv_len[d] = d - 1;
    e->cur_ck[d] = -1;
    e->evals[d] = -INF;
  }
  if (!tt_resize(e, 16)) return luaL_error(L, "fig_core: out of memory");

  lua_createtable(L, 0, 12);
  lua_pushlightuserdata(L, e);
  luaL_setfuncs(L, funcs, 1);
  lua_pushstring(L, "fig_core 1");
  lua_setfield(L, -2, "version");
  return 1;
}
