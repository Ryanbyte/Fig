/*
 * Endgame tablebases: generation (retrograde analysis), compression, probing.
 * Included by fig_core.c (single translation unit; uses its Engine,
 * move generator and make/unmake).
 *
 * TABLES
 *   Up to two non-king pieces. A table is named from White's side first, with
 *   the stronger side as "White" (e.g. KRKP: white K+R vs black K+P). Probing a
 *   position where the colours are the other way round flips colours (mirrors
 *   ranks, swaps colours and the side to move).
 *
 * VALUES (one byte per position, from the side to move's point of view)
 *   0          draw
 *   1..127     win,  distance to mate d = 2*b - 1 plies
 *   128..254   loss, distance to mate d = 2*(b - 128) plies (128 = mated)
 *   255        broken position (never probed; overwritten for compression)
 *   En passant and castling are ignored (the search handles them: it does not
 *   probe positions with castling rights or a capturable en-passant pawn).
 *
 * INDEX
 *   pawnless: white king reduced to the a1-d1-d4 triangle (10 squares) by the
 *             8 board symmetries; with pawns: white king on files a-d (32
 *             squares) by the left-right mirror. Then black king, then each
 *             non-king piece in table order (64 squares each), then the side
 *             to move:  idx = ((((wk * 64 + bk) * 64 + s1) * 64 + s2) * 2 + stm)
 *   Two identical pieces (KBBK) are indexed in both orders (both entries are
 *   computed, consistently).
 *
 * GENERATION (tb_generate)
 *   1. Every valid position is visited once: its legal moves are generated;
 *      captures and promotions leave the table and are looked up in the
 *      smaller tables (which must exist). Mates (loss 0), stalemates (draw),
 *      wins through such an exit, and positions whose every move is an exit
 *      into a lost position are scheduled.
 *   2. Positions are finalised in increasing distance-to-mate order (bucket
 *      queue). A finalised loss at distance L makes every predecessor (found by
 *      un-moves of the side that just moved, within the table) a win in L + 1.
 *      A finalised win makes each predecessor a loss candidate, which is
 *      confirmed by checking all of its moves forward (this avoids the double
 *      counting that move counters suffer from under symmetry reduction).
 *   3. Whatever is left is a draw.
 *
 * FILES  data/egtb/<NAME>.fgtb
 *   Four-piece tables store only the positions with "White" (the table's
 *   first side) to move; a position with the other side to move is resolved
 *   by a one-move search into stored positions (and smaller tables), which
 *   halves the files. Three-piece tables store both sides (they are tiny).
 *   "FGTB" | u32 version (2) | u64 entries stored | u32 block | u32 nblocks |
 *   u32 offsets[nblocks + 1] (relative to the data) | compressed blocks
 *   Each block of 16384 values is compressed with a small LZ77 coder:
 *   control byte c < 128: c + 1 literal bytes follow; c >= 128: copy
 *   (c & 127) + 3 bytes from u16 (little endian) bytes back. Broken positions
 *   are filled with the previous value first so they cost almost nothing.
 */

#define TB_COUNT 20
#define TB_BLOCK 16384
#define TB_CACHE 64
#define TB_UNKNOWN 254
#define TB_BROKEN 255
#define TB_DRAWMARK 253      /* generator only: final draw */

typedef struct {
  const char *name;
  int np;              /* non-king pieces */
  int pc[2];           /* piece codes in table orientation (white first) */
  int pawns;
  u64 n;
  unsigned char *raw;  /* uncompressed values (after generation) */
  unsigned char *file; /* compressed file contents */
  u32 nblocks;
  const unsigned char *blocks;
  const unsigned char *offs;   /* nblocks + 1 little-endian u32 */
  int half;            /* file stores only White-to-move positions */
  int state;           /* 0 = not tried, 1 = available, -1 = missing */
} TBTable;

typedef struct TBState {
  TBTable t[TB_COUNT];
  char path[1024];
  int enabled;
  int map1[13];               /* single non-king piece -> table id (+64 = colours flipped), -1 none */
  int map2[13][13];           /* two pieces (codes a <= b) -> table id (+64 flipped), -1 none */
  int ctab[TB_CACHE];         /* decompression cache */
  u32 cblk[TB_CACHE];
  unsigned cstamp[TB_CACHE];
  unsigned clock;
  unsigned char cdata[TB_CACHE][TB_BLOCK];
  i64 hits;
} TBState;

static const struct { const char *name; int np, a, b; } TB_DEFS[TB_COUNT] = {
  {"KQK", 1, 5, 0},   {"KRK", 1, 4, 0},   {"KPK", 1, 1, 0},
  {"KQKQ", 2, 5, 11}, {"KRKR", 2, 4, 10}, {"KBKB", 2, 3, 9}, {"KBKN", 2, 3, 8}, {"KNKN", 2, 2, 8},
  {"KQKR", 2, 5, 10}, {"KQKB", 2, 5, 9},  {"KQKN", 2, 5, 8}, {"KRKB", 2, 4, 9}, {"KRKN", 2, 4, 8},
  {"KBNK", 2, 3, 2},  {"KBBK", 2, 3, 3},
  {"KQKP", 2, 5, 7},  {"KRKP", 2, 4, 7},  {"KBKP", 2, 3, 7}, {"KNKP", 2, 2, 7}, {"KPKP", 2, 1, 7},
};

static const int TRI_SQ[10] = {0, 1, 2, 3, 9, 10, 11, 18, 19, 27};   /* a1 b1 c1 d1 b2 c2 d2 c3 d3 d4 */
static int TRI_IDX[64];
static int MB64[64];          /* 0..63 -> mailbox */

static inline int flipc(int p) { return p == 0 ? 0 : (p > 6 ? p - 6 : p + 6); }

static void tb_init_tables(void) {
  static int done = 0;
  int s, i;
  if (done) return;
  done = 1;
  for (s = 0; s < 64; s++) { TRI_IDX[s] = -1; MB64[s] = 21 + (s & 7) + 10 * (s >> 3); }
  for (i = 0; i < 10; i++) TRI_IDX[TRI_SQ[i]] = i;
}

static TBState *tb_new(void) {
  TBState *S = (TBState *)calloc(1, sizeof(TBState));
  int i, a, b;
  if (!S) return NULL;
  tb_init_tables();
  for (a = 0; a < 13; a++) { S->map1[a] = -1; for (b = 0; b < 13; b++) S->map2[a][b] = -1; }
  for (i = 0; i < TB_COUNT; i++) {
    TBTable *t = &S->t[i];
    int x, y;
    t->name = TB_DEFS[i].name;
    t->np = TB_DEFS[i].np;
    t->pc[0] = TB_DEFS[i].a;
    t->pc[1] = TB_DEFS[i].b;
    t->pawns = (t->pc[0] == 1 || t->pc[0] == 7 || (t->np == 2 && (t->pc[1] == 1 || t->pc[1] == 7)));
    t->n = (u64)(t->pawns ? 32 : 10) * 64 * (t->np == 2 ? 64 * 64 : 64) * 2;
    t->half = t->np == 2;
    if (t->np == 1) {
      S->map1[t->pc[0]] = i;
      S->map1[flipc(t->pc[0])] = i + 64;
    } else {
      x = t->pc[0]; y = t->pc[1];
      S->map2[x < y ? x : y][x < y ? y : x] = i;
      x = flipc(t->pc[0]); y = flipc(t->pc[1]);
      if (S->map2[x < y ? x : y][x < y ? y : x] < 0) S->map2[x < y ? x : y][x < y ? y : x] = i + 64;
    }
  }
  S->enabled = 1;
  for (i = 0; i < TB_CACHE; i++) S->ctab[i] = -1;
  return S;
}

static void tb_free_data(TBState *S) {
  int i;
  for (i = 0; i < TB_COUNT; i++) {
    free(S->t[i].raw); S->t[i].raw = NULL;
    free(S->t[i].file); S->t[i].file = NULL;
    S->t[i].state = 0;
  }
  for (i = 0; i < TB_CACHE; i++) S->ctab[i] = -1;
}

/* ---- index -------------------------------------------------------------- */

/* squares 0..63 in table orientation; returns the index */
static u64 tb_index(const TBTable *t, int wk, int bk, const int *s, int stm) {
  int i, sq[2], wki;
  u64 idx;
  for (i = 0; i < t->np; i++) sq[i] = s[i];
  if ((wk & 7) > 3) {                                  /* mirror files */
    wk ^= 7; bk ^= 7;
    for (i = 0; i < t->np; i++) sq[i] ^= 7;
  }
  if (!t->pawns) {
    if ((wk >> 3) > 3) {                               /* mirror ranks */
      wk ^= 56; bk ^= 56;
      for (i = 0; i < t->np; i++) sq[i] ^= 56;
    }
    if ((wk >> 3) > (wk & 7)) {                        /* transpose (a1-h8 diagonal) */
#define TRANSP(x) ((((x) & 7) << 3) | ((x) >> 3))
      wk = TRANSP(wk); bk = TRANSP(bk);
      for (i = 0; i < t->np; i++) sq[i] = TRANSP(sq[i]);
#undef TRANSP
    }
    wki = TRI_IDX[wk];
  } else {
    wki = (wk >> 3) * 4 + (wk & 7);
  }
  idx = (u64)wki * 64 + (u64)bk;
  for (i = 0; i < t->np; i++) idx = idx * 64 + (u64)sq[i];
  return idx * 2 + (u64)stm;
}

static void tb_decode(const TBTable *t, u64 idx, int *wk, int *bk, int *s, int *stm) {
  int i, wki;
  *stm = (int)(idx & 1); idx >>= 1;
  for (i = t->np - 1; i >= 0; i--) { s[i] = (int)(idx & 63); idx >>= 6; }
  *bk = (int)(idx & 63); idx >>= 6;
  wki = (int)idx;
  *wk = t->pawns ? ((wki / 4) << 3) | (wki % 4) : TRI_SQ[wki];
}

static int SQ64_OF(int mb) { return (mb / 10 - 2) * 8 + (mb % 10 - 1); }

/*
 * In pawnless tables a position whose (canonical) white king stands on the
 * a1-d4 diagonal has a second index: its mirror image in that diagonal is the
 * same position but is not transposed by tb_index. The generator must treat
 * both entries alike; tb_twin returns the other index (or idx itself).
 */
static u64 tb_twin(const TBTable *t, u64 idx) {
  int wk, bk, s[2], stm, i;
  if (t->pawns) return idx;
  tb_decode(t, idx, &wk, &bk, s, &stm);
  if ((wk >> 3) != (wk & 7)) return idx;
#define TRANSP(x) ((((x) & 7) << 3) | ((x) >> 3))
  bk = TRANSP(bk);
  for (i = 0; i < t->np; i++) s[i] = TRANSP(s[i]);
#undef TRANSP
  return tb_index(t, wk, bk, s, stm);
}

/* table id (+64 when flipped) for the material on the engine board, -1 none,
   -2 trivially drawn (bare kings, a single minor piece) */
static int tb_material(const TBState *S, const Engine *e) {
  const int *c = e->count;
  int n = c[1] + c[2] + c[3] + c[4] + c[5] + c[7] + c[8] + c[9] + c[10] + c[11];
  int p, a = 0, b = 0;
  if (n == 0) return -2;
  if (n > 2) return -1;
  for (p = 1; p <= 11; p++) {
    if (p == 6) continue;
    if (c[p] == 2) { a = b = p; break; }
    if (c[p] == 1) { if (!a) a = p; else b = p; }
  }
  if (n == 1) {
    if (a == 2 || a == 3 || a == 8 || a == 9) return -2;
    return S->map1[a];
  }
  return S->map2[a][b];
}

/* index of the engine position in table id (flip = colours swapped) */
static u64 tb_key(const Engine *e, const TBTable *t, int flip) {
  int s[2], i, wk, bk, stm, used[13] = {0};
  if (!flip) {
    wk = SQ64_OF(e->ksq[0]); bk = SQ64_OF(e->ksq[1]); stm = e->side;
  } else {
    wk = SQ64_OF(e->ksq[1]) ^ 56; bk = SQ64_OF(e->ksq[0]) ^ 56; stm = 1 - e->side;
  }
  for (i = 0; i < t->np; i++) {
    int code = flip ? flipc(t->pc[i]) : t->pc[i];
    int sq = SQ64_OF(e->plist[code][used[code]++]);
    s[i] = flip ? sq ^ 56 : sq;
  }
  return tb_index(t, wk, bk, s, stm);
}

/* ---- compression ---------------------------------------------------------- */

static size_t lz_compress(const unsigned char *in, size_t n, unsigned char *out) {
  static int head[1 << 14], prev[TB_BLOCK];
  size_t i = 0, o = 0, lit_start = 0;
  int k;
  for (k = 0; k < (1 << 14); k++) head[k] = -1;
#define FLUSH_LIT(upto) \
  while (lit_start < (upto)) { \
    size_t run = (upto) - lit_start; if (run > 128) run = 128; \
    out[o++] = (unsigned char)(run - 1); memcpy(out + o, in + lit_start, run); o += run; lit_start += run; }
  while (i < n) {
    int best_len = 0, best_off = 0;
    if (i + 3 <= n) {
      unsigned h = ((unsigned)in[i] * 506832829u + (unsigned)in[i + 1] * 2654435761u + in[i + 2]) >> 18 & ((1 << 14) - 1);
      int cand = head[h], depth = 0;
      while (cand >= 0 && depth < 32) {
        int len = 0;
        while (i + len < n && len < 130 && in[cand + len] == in[i + len]) len++;
        if (len > best_len) { best_len = len; best_off = (int)i - cand; }
        cand = prev[cand];
        depth++;
      }
      prev[i] = head[h];
      head[h] = (int)i;
    }
    if (best_len >= 3) {
      size_t j;
      FLUSH_LIT(i);
      out[o++] = (unsigned char)(128 + best_len - 3);
      out[o++] = (unsigned char)(best_off & 255);
      out[o++] = (unsigned char)(best_off >> 8);
      for (j = 1; j < (size_t)best_len && i + j + 3 <= n; j++) {   /* index skipped positions */
        unsigned h2 = ((unsigned)in[i + j] * 506832829u + (unsigned)in[i + j + 1] * 2654435761u + in[i + j + 2]) >> 18 & ((1 << 14) - 1);
        prev[i + j] = head[h2];
        head[h2] = (int)(i + j);
      }
      i += best_len;
      lit_start = i;
    } else {
      i++;
    }
  }
  FLUSH_LIT(n);
#undef FLUSH_LIT
  return o;
}

static void lz_decompress(const unsigned char *in, size_t n, unsigned char *out, size_t cap) {
  size_t i = 0, o = 0;
  while (i < n && o < cap) {
    unsigned c = in[i++];
    if (c < 128) {
      size_t run = c + 1;
      if (o + run > cap) run = cap - o;
      memcpy(out + o, in + i, run);
      i += c + 1;
      o += run;
    } else {
      size_t len = (c & 127) + 3, off = (size_t)in[i] | ((size_t)in[i + 1] << 8), j;
      i += 2;
      for (j = 0; j < len && o < cap; j++, o++) out[o] = out[o - off];
    }
  }
}

static u32 rd32(const unsigned char *p) { return (u32)p[0] | ((u32)p[1] << 8) | ((u32)p[2] << 16) | ((u32)p[3] << 24); }
static void wr32(unsigned char *p, u32 v) { p[0] = v & 255; p[1] = (v >> 8) & 255; p[2] = (v >> 16) & 255; p[3] = v >> 24; }

static int tb_write_file(const TBTable *t, const unsigned char *vals, const char *dir, size_t *out_size) {
  char path[1200];
  u64 nstore = t->half ? t->n / 2 : t->n;
  u32 nb = (u32)((nstore + TB_BLOCK - 1) / TB_BLOCK), b;
  unsigned char *buf = (unsigned char *)malloc(TB_BLOCK), *cbuf = (unsigned char *)malloc(TB_BLOCK * 2 + 64);
  unsigned char *offs = (unsigned char *)malloc(4 * (size_t)(nb + 1)), hdr[24];
  FILE *f;
  u32 pos = 0;
  unsigned char last = 0;
  if (!buf || !cbuf || !offs) return 0;
  snprintf(path, sizeof path, "%s/%s.fgtb.tmp", dir, t->name);
  f = fopen(path, "wb");
  if (!f) { free(buf); free(cbuf); free(offs); return 0; }
  memcpy(hdr, "FGTB", 4);
  wr32(hdr + 4, 2);
  wr32(hdr + 8, (u32)(nstore & 0xffffffffu));
  wr32(hdr + 12, (u32)(nstore >> 32));
  wr32(hdr + 16, TB_BLOCK);
  wr32(hdr + 20, nb);
  fwrite(hdr, 1, 24, f);
  fwrite(offs, 1, 4 * (size_t)(nb + 1), f);       /* placeholder, rewritten below */
  for (b = 0; b < nb; b++) {
    u64 start = (u64)b * TB_BLOCK, k;
    size_t len = (size_t)((nstore - start) < TB_BLOCK ? (nstore - start) : TB_BLOCK), clen;
    for (k = 0; k < len; k++) {
      unsigned char v = vals[t->half ? (start + k) * 2 : start + k];
      if (v == TB_BROKEN) v = last;      /* never probed: make it compress */
      buf[k] = v;
      last = v;
    }
    wr32(offs + 4 * b, pos);
    clen = lz_compress(buf, len, cbuf);
    fwrite(cbuf, 1, clen, f);
    pos += (u32)clen;
  }
  wr32(offs + 4 * nb, pos);
  fseek(f, 24, SEEK_SET);
  fwrite(offs, 1, 4 * (size_t)(nb + 1), f);
  fclose(f);
  free(buf); free(cbuf); free(offs);
  {
    char final_path[1200];
    snprintf(final_path, sizeof final_path, "%s/%s.fgtb", dir, t->name);
    if (rename(path, final_path) != 0) return 0;
  }
  if (out_size) *out_size = 24 + 4 * (size_t)(nb + 1) + pos;
  return 1;
}

static int tb_load(TBState *S, int id) {
  TBTable *t = &S->t[id];
  char path[1200];
  FILE *f;
  long sz;
  if (t->raw || t->state == 1) return 1;
  if (t->state == -1) return 0;
  t->state = -1;
  snprintf(path, sizeof path, "%s/%s.fgtb", S->path, t->name);
  f = fopen(path, "rb");
  if (!f) return 0;
  fseek(f, 0, SEEK_END);
  sz = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (sz < 24) { fclose(f); return 0; }
  t->file = (unsigned char *)malloc((size_t)sz);
  if (!t->file || fread(t->file, 1, (size_t)sz, f) != (size_t)sz) { fclose(f); free(t->file); t->file = NULL; return 0; }
  fclose(f);
  if (memcmp(t->file, "FGTB", 4) != 0 || rd32(t->file + 4) != 2 ||
      ((u64)rd32(t->file + 8) | ((u64)rd32(t->file + 12) << 32)) != (t->half ? t->n / 2 : t->n) ||
      rd32(t->file + 16) != TB_BLOCK) {
    free(t->file); t->file = NULL;
    return 0;
  }
  t->nblocks = rd32(t->file + 20);
  t->offs = t->file + 24;
  t->blocks = t->offs + 4 * (size_t)(t->nblocks + 1);
  t->state = 1;
  return 1;
}

static int tb_value(TBState *S, int id, u64 idx) {
  TBTable *t = &S->t[id];
  u32 blk;
  int i, slot = -1;
  unsigned oldest = 0xffffffffu;
  if (t->raw) return t->raw[idx];
  if (t->half) idx >>= 1;            /* caller guarantees White to move */
  blk = (u32)(idx / TB_BLOCK);
  for (i = 0; i < TB_CACHE; i++) {
    if (S->ctab[i] == id && S->cblk[i] == blk) { S->cstamp[i] = ++S->clock; return S->cdata[i][idx % TB_BLOCK]; }
  }
  for (i = 0; i < TB_CACHE; i++) {
    if (S->ctab[i] < 0) { slot = i; break; }
    if (S->cstamp[i] < oldest) { oldest = S->cstamp[i]; slot = i; }
  }
  {
    u32 a = rd32(t->offs + 4 * (size_t)blk), b = rd32(t->offs + 4 * (size_t)(blk + 1));
    lz_decompress(t->blocks + a, b - a, S->cdata[slot], TB_BLOCK);
  }
  S->ctab[slot] = id;
  S->cblk[slot] = blk;
  S->cstamp[slot] = ++S->clock;
  return S->cdata[slot][idx % TB_BLOCK];
}

static int tb_probe_byte(TBState *S, Engine *e);
static int tb_child_byte(TBState *S, Engine *e);

/* value of a position with the table's second side to move, for files that
   store only the first side: search one move (children are stored positions
   or smaller tables) */
static int tb_probe_by_search(TBState *S, Engine *e) {
  int list[MAX_MOVES], n = generate(e, list), i, legal = 0, best_win = 1000, any_draw = 0, lose_max = -1;
  for (i = 0; i < n; i++) {
    int v;
    if (!make(e, list[i])) continue;
    legal++;
    v = tb_child_byte(S, e);
    unmake(e);
    if (v < 0) return -1;
    if (v == 0) any_draw = 1;
    else if (v >= 128) { int d = 2 * (v - 128); if (d + 1 < best_win) best_win = d + 1; }
    else { int d = 2 * v - 1; if (d > lose_max) lose_max = d; }
  }
  if (legal == 0) return in_check(e) ? 128 : 0;
  if (best_win < 1000) return 1 + (best_win - 1) / 2;
  if (any_draw) return 0;
  return 128 + (lose_max + 1) / 2;
}

/* probe the engine position: returns the value byte (0 draw, win/loss code),
   or -1 when no table applies or the table is missing. En passant rights of
   the probed position are ignored. */
static int tb_probe_byte(TBState *S, Engine *e) {
  int m = tb_material(S, e), id, flip, tstm;
  TBTable *t;
  if (m == -2) return 0;
  if (m < 0) return -1;
  id = m & 63;
  flip = m >= 64;
  t = &S->t[id];
  if (!tb_load(S, id)) return -1;
  tstm = flip ? 1 - e->side : e->side;
  if (t->half && !t->raw && tstm == 1) return tb_probe_by_search(S, e);
  return tb_value(S, id, tb_key(e, t, flip));
}

/*
 * Value byte of a position reached by a move. The tables store positions
 * without en-passant rights, so a position right after a double pawn push
 * that can be captured en passant is resolved by a one-move search instead
 * (whose moves include the en-passant capture).
 */
static int tb_child_byte(TBState *S, Engine *e) {
  if (e->ep && ep_key(e, e->ep, e->side)) return tb_probe_by_search(S, e);
  return tb_probe_byte(S, e);
}


/* ---- engine setup from table coordinates ------------------------------------ */

static void tb_setup(Engine *e, const TBTable *t, int wk, int bk, const int *s, int stm) {
  int i, sq;
  for (i = 0; i <= 120; i++) e->board[i] = 13;
  for (sq = 0; sq < 64; sq++) e->board[MB64[sq]] = 0;
  for (i = 0; i < 13; i++) e->count[i] = 0;
  e->psq_mg = e->psq_eg = 0;
  e->pkey = 0;
  e->board[MB64[wk]] = 6; pl_add(e, 6, MB64[wk]); e->ksq[0] = MB64[wk];
  e->board[MB64[bk]] = 12; pl_add(e, 12, MB64[bk]); e->ksq[1] = MB64[bk];
  for (i = 0; i < t->np; i++) { e->board[MB64[s[i]]] = t->pc[i]; pl_add(e, t->pc[i], MB64[s[i]]); }
  e->side = stm;
  e->castle = 0;
  e->ep = 0;
  e->half = 0;
  e->hash = 0;
  e->n = 0;
  e->hist[1] = 0;
}

static int tb_valid(const TBTable *t, int wk, int bk, const int *s, int stm, Engine *e) {
  int i, j, df, dr;
  if (wk == bk) return 0;
  for (i = 0; i < t->np; i++) {
    if (s[i] == wk || s[i] == bk) return 0;
    for (j = 0; j < i; j++) if (s[i] == s[j]) return 0;
    if ((t->pc[i] == 1 || t->pc[i] == 7) && ((s[i] >> 3) == 0 || (s[i] >> 3) == 7)) return 0;
  }
  df = (wk & 7) - (bk & 7); dr = (wk >> 3) - (bk >> 3);
  if (df < 0) df = -df;
  if (dr < 0) dr = -dr;
  if (df <= 1 && dr <= 1) return 0;
  tb_setup(e, t, wk, bk, s, stm);
  if (attacked(e, e->ksq[1 - stm], stm)) return 0;   /* side not to move in check */
  return 1;
}

/* ---- generation ------------------------------------------------------------- */

typedef struct { u32 *v; size_t n, cap; } TBBucket;

static int bucket_push(TBBucket *b, u32 x) {
  if (b->n == b->cap) {
    size_t cap = b->cap ? b->cap * 2 : 1024;
    u32 *nv = (u32 *)realloc(b->v, cap * sizeof(u32));
    if (!nv) return 0;
    b->v = nv;
    b->cap = cap;
  }
  b->v[b->n++] = x;
  return 1;
}

/*
 * En passant in the generator. A double pawn push that can be answered by an
 * en-passant capture leads to a position S_ep that the table cannot store:
 * the same squares as the stored position S, plus the capture. Its value for
 * the side to move is the better of S's value and the capture's, so it never
 * needs an entry of its own: wherever the generator follows such a push
 * (retrograde wins, forward loss checks) it combines val[S] with the value of
 * the capture, which is an exit into a smaller table. Values are in plies for
 * the side to move: odd = win, even = loss; EP_DRAW / EP_NONE as below.
 */
#define EP_NONE (-2)       /* no legal en-passant capture */
#define EP_DRAW (-1)
#define EP_MISSING (-3)    /* a needed table is not available */

static int tb_plies_rank(int p) {          /* higher is better for the side to move */
  if (p == EP_NONE) return -100000;
  if (p == EP_DRAW) return 0;
  return (p & 1) ? 10000 - p : -10000 + p;
}

/* best en-passant capture for the side to move (e->ep must be set), in plies */
static int tb_ep_plies(TBState *S, Engine *e) {
  int list[MAX_MOVES], n, i, best = EP_NONE;
  if (!e->ep || !ep_key(e, e->ep, e->side)) return EP_NONE;
  n = generate(e, list);
  for (i = 0; i < n; i++) {
    int m = list[i], v, p;
    if (!(m & F_EP)) continue;
    if (!make(e, m)) continue;
    v = tb_probe_byte(S, e);              /* child: the other side to move */
    unmake(e);
    if (v < 0) return EP_MISSING;
    p = v == 0 ? EP_DRAW : (v < 128 ? 2 * v : 2 * (v - 128) + 1);
    if (tb_plies_rank(p) > tb_plies_rank(best)) best = p;
  }
  return best;
}

/* value of a child reached by a capture/promotion, in the child's view;
   returns -1 if the needed table is unavailable */
static int tb_exit_value(TBState *S, Engine *e) { return tb_probe_byte(S, e); }

/* un-move targets of the piece on mailbox square sq (moved by its colour) */
static int tb_unmoves(const Engine *e, int sq, int *out) {
  const int *b = e->board;
  int p = b[sq], pt = PTYPE[p], n = 0, i;
  if (pt == 1) {
    int white = p == 1, dir = white ? 10 : -10, r = sq / 10 - 2, back = sq - dir;
    if (white ? r >= 2 : r <= 5) {
      if (b[back] == 0) {
        out[n++] = back;
        if ((white ? r == 3 : r == 4) && b[back - dir] == 0) out[n++] = back - dir;
      }
    }
    return n;
  }
  if (pt == 2 || pt == 6) {
    const int *off = pt == 2 ? KN : KG;
    for (i = 0; i < 8; i++) if (b[sq + off[i]] == 0) out[n++] = sq + off[i];
    return n;
  }
  {
    const int *dirs = pt == 3 ? BD : (pt == 4 ? RD : KG);
    int nd = pt == 5 ? 8 : 4;
    for (i = 0; i < nd; i++) {
      int d = dirs[i], t = sq + d;
      while (b[t] == 0) { out[n++] = t; t += d; }
    }
  }
  return n;
}

/* move a piece without make/unmake bookkeeping (un-moves inside the table) */
static void tb_shift(Engine *e, int from, int to) {
  int p = e->board[from];
  e->board[to] = p;
  e->board[from] = 0;
  pl_move(e, p, from, to);
  if (p == 6) e->ksq[0] = to; else if (p == 12) e->ksq[1] = to;
}

/*
 * Forward check at level L: is the position on the board (index q, side to
 * move) lost, i.e. does every in-table move lead to a position already known
 * to be won for the opponent? Returns the longest such win in plies (the
 * position is then lost at that + 1), -1 if not (yet) lost, -2 if a table is
 * missing. Exits (captures, promotions) were summarised in pass 1 in aux[q].
 * A double push that allows an en-passant capture is valued as described
 * above tb_ep_plies().
 */
static int tb_lost_check(Engine *e, TBState *S, const TBTable *t, const unsigned char *val,
                         const unsigned char *aux, u64 q, int L) {
  int list2[MAX_MOVES], n2 = generate(e, list2), a, worst = aux[q];
  for (a = 0; a < n2; a++) {
    int m = list2[a], cv, eff;
    if ((m & F_CAP) || ((m >> 14) & 7)) continue;      /* exits: accounted in pass 1 */
    if (!make(e, m)) continue;
    cv = val[tb_key(e, t, 0)];
    eff = (cv < TB_DRAWMARK && (cv & 1)) ? cv : -1;    /* the opponent's win, or -1 */
    if (m & F_DBL) {
      int ve = tb_ep_plies(S, e);
      if (ve == EP_MISSING) { unmake(e); return -2; }
      if (ve >= 0 && (ve & 1)) {                       /* the capture wins for the opponent */
        if (eff < 0 || ve < eff) {
          /* S's own value is no faster win; if S is still open its win (if
             any) will be longer than L, so the capture decides once ve <= L */
          eff = (cv != TB_UNKNOWN || ve <= L) ? ve : -1;
        }
      }
    }
    unmake(e);
    if (eff < 0) return -1;                            /* unknown, draw or a loss for the opponent */
    if (eff > worst) worst = eff;
  }
  return worst;
}

static int tb_generate(Engine *e, TBState *S, int id, const char *dir, char *err, size_t errsz,
                       size_t *out_size, int *out_max) {
  TBTable *t = &S->t[id];
  u64 N = t->n, idx;
  unsigned char *val = (unsigned char *)malloc((size_t)N);
  unsigned char *aux = (unsigned char *)calloc((size_t)N, 1);
  unsigned char *flg = (unsigned char *)calloc((size_t)N, 1);
  TBBucket bk[256], rc[256];     /* rc[L]: positions to re-check for a loss at level L */
  int list[MAX_MOVES], L, maxd = 0, ok = 0;
  memset(bk, 0, sizeof bk);
  memset(rc, 0, sizeof rc);
  if (!val || !aux || !flg) { snprintf(err, errsz, "out of memory"); goto done; }
  memset(val, TB_UNKNOWN, (size_t)N);

  /* pass 1: terminal positions and exits */
  for (idx = 0; idx < N; idx++) {
    int wk, bkk, s[2], stm, n, i, legal = 0, intable = 0, best_win = 255, lose_max = 0, cannot_lose = 0;
    tb_decode(t, idx, &wk, &bkk, s, &stm);
    if (!tb_valid(t, wk, bkk, s, stm, e)) { val[idx] = TB_BROKEN; continue; }
    n = generate(e, list);
    for (i = 0; i < n; i++) {
      int m = list[i];
      if (!make(e, m)) continue;
      legal++;
      if ((m & F_CAP) || ((m >> 14) & 7)) {
        int v = tb_exit_value(S, e);
        if (v < 0) { unmake(e); snprintf(err, errsz, "%s needs a table that is not available", t->name); goto done; }
        if (v == 0) cannot_lose = 1;
        else if (v >= 128) { int d = 2 * (v - 128); if (d + 1 < best_win) best_win = d + 1; }
        else { int d = 2 * v - 1; if (d > lose_max) lose_max = d; }
      } else {
        intable++;
        if (m & F_DBL) {
          /* a push the opponent wins against by capturing en passant: that
             loss of ours must be noticed even if S itself is never decided */
          int ve = tb_ep_plies(S, e);
          if (ve == EP_MISSING) { unmake(e); snprintf(err, errsz, "%s needs a table that is not available", t->name); goto done; }
          if (ve >= 0 && (ve & 1) && ve < 253 && !bucket_push(&rc[ve], (u32)idx)) { unmake(e); goto oom; }
        }
      }
      unmake(e);
    }
    if (legal == 0) {
      if (in_check(e)) { if (!bucket_push(&bk[0], (u32)idx)) goto oom; }
      else val[idx] = TB_DRAWMARK;
      continue;
    }
    aux[idx] = (unsigned char)lose_max;
    if (cannot_lose || best_win < 255) flg[idx] |= 1;   /* a drawing or winning exit: never lost */
    if (best_win < 255) { if (!bucket_push(&bk[best_win], (u32)idx)) goto oom; }
    else if (intable == 0 && !cannot_lose) {
      flg[idx] |= 2;
      if (!bucket_push(&bk[lose_max + 1], (u32)idx)) goto oom;
    }
  }

  /* pass 2: finalise in order of distance to mate */
  for (L = 0; L < 253; L++) {
    size_t k;
    /* re-checks: positions whose double push loses to an en-passant capture
       at this distance (see pass 1) */
    for (k = 0; k < rc[L].n; k++) {
      int wk, bkk, s[2], stm, r;
      idx = rc[L].v[k];
      if (val[idx] != TB_UNKNOWN || (flg[idx] & 3)) continue;
      tb_decode(t, idx, &wk, &bkk, s, &stm);
      tb_setup(e, t, wk, bkk, s, stm);
      r = tb_lost_check(e, S, t, val, aux, idx, L);
      if (r == -2) { snprintf(err, errsz, "%s needs a table that is not available", t->name); goto done; }
      if (r >= 0) {
        flg[idx] |= 2;
        if (r + 1 >= 253) { snprintf(err, errsz, "distance to mate too long"); goto done; }
        if (!bucket_push(&bk[r + 1], (u32)idx)) goto oom;
      }
    }
    for (k = 0; k < bk[L].n; k++) {
      int wk, bkk, s[2], stm, i, mover, sqs[3], ns = 0;
      idx = bk[L].v[k];
      if (val[idx] != TB_UNKNOWN) continue;
      val[idx] = (unsigned char)L;
      if (L > maxd) maxd = L;
      tb_decode(t, idx, &wk, &bkk, s, &stm);
      tb_setup(e, t, wk, bkk, s, stm);
      mover = 1 - stm;                              /* the side that made the last move */
      sqs[ns++] = e->ksq[mover];
      for (i = 0; i < t->np; i++) if ((t->pc[i] > 6) == (mover == 1)) sqs[ns++] = MB64[s[i]];
      for (i = 0; i < ns; i++) {
        int from = sqs[i], tg[32], nt = tb_unmoves(e, from, tg), j;
        for (j = 0; j < nt; j++) {
          u64 q;
          int win_at = L + 1;                       /* for an even L: the predecessor wins here */
          if (PTYPE[e->board[from]] == 1 && (tg[j] - from == 20 || from - tg[j] == 20)) {
            /* un-double-push: the real child is S plus an en-passant capture */
            int ve;
            e->ep = (from + tg[j]) / 2;
            ve = tb_ep_plies(S, e);
            e->ep = 0;
            if (ve == EP_MISSING) { snprintf(err, errsz, "%s needs a table that is not available", t->name); goto done; }
            if (ve != EP_NONE && (L & 1) == 0) {
              if (ve == EP_DRAW || (ve & 1)) win_at = -1;        /* capturing saves the opponent */
              else if (ve > L) win_at = ve + 1;                  /* capturing loses more slowly */
            }
          }
          tb_shift(e, from, tg[j]);
          e->side = mover;
          if (!attacked(e, e->ksq[stm], mover)) {    /* predecessor legal */
            u64 qs[2];
            int tw;
            qs[0] = tb_key(e, t, 0);
            qs[1] = tb_twin(t, qs[0]);
            for (tw = 0; tw < (qs[1] != qs[0] ? 2 : 1); tw++) {
              q = qs[tw];
              if (val[q] != TB_UNKNOWN) continue;
              if ((L & 1) == 0) {                                 /* we are lost: predecessor wins */
                if (win_at > 0) {
                  if (win_at >= 253) { snprintf(err, errsz, "distance to mate too long"); goto done; }
                  if (!bucket_push(&bk[win_at], (u32)q)) goto oom;
                }
              } else if (!(flg[q] & 3)) {                         /* we win: is the predecessor lost? */
                int r = tb_lost_check(e, S, t, val, aux, q, L);
                if (r == -2) { snprintf(err, errsz, "%s needs a table that is not available", t->name); goto done; }
                if (r >= 0) {
                  flg[q] |= 2;
                  if (r + 1 >= 253) { snprintf(err, errsz, "distance to mate too long"); goto done; }
                  if (!bucket_push(&bk[r + 1], (u32)q)) goto oom;
                }
              }
            }
          }
          e->side = stm;
          tb_shift(e, tg[j], from);
        }
      }
    }
  }

  /* pass 3: encode */
  for (idx = 0; idx < N; idx++) {
    int v = val[idx];
    if (v == TB_BROKEN) continue;
    if (v >= TB_DRAWMARK) val[idx] = 0;
    else if (v & 1) val[idx] = (unsigned char)(1 + (v - 1) / 2);
    else val[idx] = (unsigned char)(128 + v / 2);
  }
  if (!tb_write_file(t, val, dir, out_size)) { snprintf(err, errsz, "cannot write %s/%s.fgtb", dir, t->name); goto done; }
  free(t->raw);
  t->raw = val;            /* keep for the tables that depend on this one */
  val = NULL;
  t->state = 1;
  if (out_max) *out_max = maxd;
  ok = 1;
  goto done;
oom:
  snprintf(err, errsz, "out of memory");
done:
  for (L = 0; L < 256; L++) { free(bk[L].v); free(rc[L].v); }
  free(val); free(aux); free(flg);
  return ok;
}

/* consistency check of a table against its successors; fills stats[] =
   { positions, wins, draws, losses, max win dtm, max loss dtm, errors } */
static int tb_verify(Engine *e, TBState *S, int id, i64 *stats) {
  TBTable *t = &S->t[id];
  u64 idx;
  int list[MAX_MOVES];
  if (!tb_load(S, id)) return 0;
  memset(stats, 0, 7 * sizeof(i64));
  for (idx = 0; idx < t->n; idx++) {
    int wk, bkk, s[2], stm, n, i, legal = 0, best_win = 1000, any_draw = 0, lose_max = -1, stored, expect;
    tb_decode(t, idx, &wk, &bkk, s, &stm);
    if (!tb_valid(t, wk, bkk, s, stm, e)) continue;
    stored = (t->half && !t->raw && stm == 1) ? tb_probe_by_search(S, e) : tb_value(S, id, idx);
    n = generate(e, list);
    for (i = 0; i < n; i++) {
      int v;
      if (!make(e, list[i])) continue;
      legal++;
      v = tb_child_byte(S, e);
      unmake(e);
      if (v < 0) return 0;
      if (v == 0) any_draw = 1;
      else if (v >= 128) { int d = 2 * (v - 128); if (d + 1 < best_win) best_win = d + 1; }
      else { int d = 2 * v - 1; if (d > lose_max) lose_max = d; }
    }
    if (legal == 0) expect = in_check(e) ? 128 : 0;
    else if (best_win < 1000) expect = 1 + (best_win - 1) / 2;
    else if (any_draw) expect = 0;
    else expect = 128 + (lose_max + 1) / 2;
    stats[0]++;
    if (stored == 0) stats[2]++;
    else if (stored < 128) { stats[1]++; if (2 * stored - 1 > stats[4]) stats[4] = 2 * stored - 1; }
    else { stats[3]++; if (2 * (stored - 128) > stats[5]) stats[5] = 2 * (stored - 128); }
    if (stored != expect) stats[6]++;
  }
  return 1;
}

/* ---- use in the search ------------------------------------------------------- */

/* tablebase probe for the search: value byte or -1. Positions with castling
   rights or a capturable en-passant pawn are not probed (tables ignore both). */
static inline int tb_probe_search(Engine *e) {
  TBState *S = e->tb;
  const int *c = e->count;
  if (!S || !S->enabled || e->castle) return -1;
  if (c[1] + c[2] + c[3] + c[4] + c[5] + c[7] + c[8] + c[9] + c[10] + c[11] > 2) return -1;
  if (e->ep && ep_key(e, e->ep, e->side)) return -1;
  {
    int b = tb_probe_byte(S, e);
    if (b >= 0) S->hits++;
    return b;
  }
}

/*
 * Search score of a tablebase result at `ply`: an exact mate score
 * (MATE - ply - dtm) for wins and losses, the contempt value for draws. If the
 * fifty-move counter plus the distance to mate exceeds 100 plies the result
 * may be a draw in reality (tables store distance to mate, not to the next
 * capture or pawn move), so it is scored as a clear but non-mate advantage
 * instead, which keeps the engine trying to make progress.
 */
static inline int tb_score(const Engine *e, int b, int ply) {
  int d;
  if (b == 0) return e->P.contempt;
  if (b < 128) {
    d = 2 * b - 1;
    if (e->half + d > 100) return 1000;
    return MATE - ply - d;
  }
  d = 2 * (b - 128);
  if (d > 0 && e->half + d > 100) return -1000;
  return -(MATE - ply - d);
}

/* rank a move result for the side to move at the root: higher is better */
static inline int tb_rank(int child_byte) {
  if (child_byte >= 128) return 10000 - 2 * (child_byte - 128);   /* child lost: we win, faster is better */
  if (child_byte == 0) return 0;
  return -10000 + (2 * child_byte - 1);                          /* child wins: we lose, slower is better */
}

/* best move by the tables among `moves`; returns 1 and the move / child byte, or 0 */
static int tb_best_move(Engine *e, const int *moves, int n, int *best, int *best_child) {
  int i, br = -1000000;
  *best = 0;
  for (i = 0; i < n; i++) {
    int b, r;
    if (!make(e, moves[i])) continue;
    b = tb_child_byte(e->tb, e);
    unmake(e);
    if (b < 0) return 0;
    r = tb_rank(b);
    if (r > br) { br = r; *best = moves[i]; *best_child = b; }
  }
  return *best != 0;
}
