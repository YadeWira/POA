/* Format 6's Theora: the whole path in C. A frame's packet is
   read to its symbols (th6_parse), written back from them (th6_write), and
   the symbols are coded by the model (th6_code, poath6m.h), which also
   rebuilds the picture (th6 reconstructs as the Theora I specification
   says), so that each block is coded knowing its prediction and the pixels
   around it. The order of the symbols, the geometry and the reconstruction
   follow the specification and libtheora (BSD, doc/theora-COPYING). */

#define T6_PAD 24 /* picture borders (vectors reach 16 px out) */
#define T6_EOB 0xFFFEu
#define T6_MAXOVER (8 * 65536)
#define T6_MAXROOM (64 << 20) /* a frame that may take more coded stays as bytes */

typedef struct {
  /* the setup */
  int32_t fw, fh, pf;
  uint8_t lf[64];
  uint16_t qm[2][3][64][64]; /* [inter][plane][qi][zigzag] */
  int32_t qr[2][3][64][64]; /* 4 << 16 over it */
  uint16_t qn[2][3][64][64]; /* 65535 over it, by row and column */
  struct {
    uint32_t code[32];
    int8_t len[32];
    int16_t child[32][2];
    int16_t lone;
    uint16_t lut[256];
  } hf[80];
  int32_t nhf[3], nvf[3], f0[3], nfrags, nsbs, sb0[3], nsb[3], nmbs, mbw, mbh;
  int32_t *sbmap; /* nsbs * 16: its fragments in Hilbert order, -1 outside */
  int32_t *mbord; /* nmbs: macro blocks (raster) in coded order */
  /* a frame's symbols */
  int32_t len, used; /* the packet's size; the bytes its symbols take */
  uint8_t ftype, nqis, qis[3], rsv, scheme, alpha[8], clc, hidx[4], tail;
  uint8_t emode,
      nbrk; /* how the end of block runs join: 0 all of them (4095 at most), 1 not from DC to AC, 2 cut at brk (blocks ended before) */
  int32_t brk[64];
  uint8_t *sbf; /* nsbs: 0 not coded, 1 partly, 2 fully */
  uint8_t *coded, *qii; /* nfrags */
  uint8_t *mode; /* nmbs, raster; 255: no luma block coded (mode 0) */
  int8_t *mv; /* nfrags of luma * 2 (inter four), raster */
  int8_t *mbmv; /* nmbs * 2: the vector read (modes 2 and 6) */
  uint16_t *tk; /* nfrags * 64: token | extra << 5 at its start */
  int32_t ntok; /* the tokens th6_parse read, without the ends of block */
  int32_t *list, ncoded, np[3]; /* the coded fragments in coded order */
  uint32_t *at; /* [65][atw]: the blocks with something at each place of the zigzag, a bit each in
                   coded order, by planes from atp; the last row takes those that end */
  int32_t atw, atp[3];
  uint8_t *next;
  /* the pictures: 0 current, 1 previous, 2 golden */
  uint8_t *pic[3][3];
  int32_t st[3];
  int32_t gold; /* 1: the golden frame is the previous one's picture */
  struct T6Model *m;
} T6;

static const uint8_t T6_ZZ[65] = {/* zigzag -> row * 8 + column; 64, past the end */
                                  0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,
                                  12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6,  7,  14, 21, 28,
                                  35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
                                  58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63, 64};
static const uint8_t T6_EXTRA[32] = {0, 0, 0, 2, 3, 4, 12, 3, 6, 0, 0, 0, 0, 1, 1, 1,
                                     1, 2, 3, 4, 5, 6, 10, 1, 1, 1, 1, 1, 3, 4, 2, 3};
static const uint8_t T6_ALPHA[7][8] = {
    {3, 4, 2, 0, 1, 5, 6, 7}, {3, 4, 0, 2, 1, 5, 6, 7}, {3, 2, 4, 0, 1, 5, 6, 7}, {3, 2, 0, 4, 1, 5, 6, 7},
    {0, 3, 4, 2, 1, 5, 6, 7}, {0, 5, 3, 4, 2, 1, 6, 7}, {0, 1, 2, 3, 4, 5, 6, 7}};

/* ---- bits ---- */
typedef struct {
  const uint8_t *p;
  int64_t len, at, pos, lim;
  uint64_t w;
  int32_t n;
} T6B;
typedef struct {
  uint64_t v;
} __attribute__((packed, may_alias)) T6U;
typedef struct {
  uint16_t v;
} __attribute__((packed, may_alias)) T6H;
static inline void t6_fill(T6B *b)
{
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
  if (b->n <= 56 && b->at + 8 <= b->len) { /* the bits past the whole bytes come again, the same */
    const int32_t k = (63 - b->n) >> 3;
    b->w |= __builtin_bswap64(((const T6U *)(b->p + b->at))->v) >> b->n;
    b->at += k;
    b->n += k * 8;
  }
#endif
  while (b->n <= 56) {
    b->w |= (uint64_t)(b->at < b->len ? b->p[b->at] : 0) << (56 - b->n);
    b->at++;
    b->n += 8;
  }
}
static inline void t6_open(T6B *b, const uint8_t *p, int64_t len)
{
  b->p = p;
  b->len = len;
  b->at = 0;
  b->pos = 0;
  b->w = 0;
  b->n = 0;
  b->lim = len * 8 + T6_MAXOVER;
  t6_fill(b);
}
static inline uint32_t t6_get(T6B *b, int32_t n)
{
  uint32_t v;
  if (!n) return 0;
  if (b->n < n) t6_fill(b);
  v = (uint32_t)(b->w >> (64 - n));
  b->w <<= n;
  b->n -= n;
  b->pos += n;
  return v;
}
typedef struct {
  uint8_t *p;
  int64_t cap, pos;
  uint64_t w;
  int32_t n, bad;
} T6W;
static inline void t6_flush(T6W *b, int32_t k)
{
  for (; k > 0; k--) {
    b->n -= 8;
    if (b->pos < b->cap) b->p[b->pos] = (uint8_t)(b->w >> b->n);
    else b->bad = 1;
    b->pos++;
  }
}
static inline void t6_put(T6W *b, uint32_t v, int32_t n) /* n <= 32, v within them */
{
  b->w = b->w << n | v;
  b->n += n;
  if (b->n >= 32) t6_flush(b, 4);
}

/* ---- the headers ---- */
static int32_t t6_ilog(uint32_t v)
{
  int32_t n = 0;
  while (v) {
    n++;
    v >>= 1;
  }
  return n;
}

/* 1: a frame size this reader takes */
int32_t th6_ident(T6 *t, const uint8_t *p, int32_t len)
{
  if (len < 42 || p[7] != 3) return 0;
  t->fw = (p[10] << 8 | p[11]) << 4;
  t->fh = (p[12] << 8 | p[13]) << 4;
  t->pf = (p[41] >> 3) & 3;
  return t->fw > 0 && t->fh > 0 && t->pf != 1 && (int64_t)t->fw * t->fh <= 2048 * 2048;
}

static int32_t t6_node(T6 *t, T6B *b, int32_t bk, int32_t depth, uint32_t path, int32_t *nn, int32_t *bad)
{
  int32_t node, c;
  if (b->pos > b->len * 8 || depth > 31) {
    *bad = 1;
    return -1;
  }
  if (t6_get(b, 1)) {
    int32_t tok = (int32_t)t6_get(b, 5);
    if (t->hf[bk].len[tok] >= 0) {
      *bad = 1;
      return -1;
    }
    t->hf[bk].len[tok] = (int8_t)depth;
    t->hf[bk].code[tok] = path;
    return -1 - tok;
  }
  node = (*nn)++;
  if (node > 31) {
    *bad = 1;
    return -1;
  }
  c = t6_node(t, b, bk, depth + 1, path << 1, nn, bad);
  if (*bad) return -1;
  t->hf[bk].child[node][0] = (int16_t)c;
  c = t6_node(t, b, bk, depth + 1, path << 1 | 1, nn, bad);
  if (*bad) return -1;
  t->hf[bk].child[node][1] = (int16_t)c;
  return node;
}

/* bm: room for 512 * 64 bytes */
int32_t th6_setup(T6 *t, const uint8_t *p, int32_t len, uint8_t *bm)
{
  T6B b;
  int32_t n, i, k, nbm, nb, q, pl, qi, bad = 0;
  uint8_t nr[2][3], sz[2][3][64];
  uint16_t bi[2][3][65];
  uint32_t ac[64], dc[64];
  t6_open(&b, p, len);
  t6_get(&b, 28);
  t6_get(&b, 28);
  n = (int32_t)t6_get(&b, 3);
  for (i = 0; i < 64; i++) t->lf[i] = (uint8_t)t6_get(&b, n);
  n = (int32_t)t6_get(&b, 4) + 1;
  for (i = 0; i < 64; i++) ac[i] = t6_get(&b, n);
  n = (int32_t)t6_get(&b, 4) + 1;
  for (i = 0; i < 64; i++) dc[i] = t6_get(&b, n);
  nbm = (int32_t)t6_get(&b, 9) + 1;
  for (i = 0; i < nbm * 64; i++) bm[i] = (uint8_t)t6_get(&b, 8);
  nb = t6_ilog((uint32_t)(nbm - 1));
  for (q = 0; q < 2; q++)
    for (pl = 0; pl < 3; pl++) {
      int32_t sq = -1, sp = -1;
      if (q || pl)
        if (!t6_get(&b, 1)) {
          if (q && t6_get(&b, 1)) {
            sq = 0;
            sp = pl;
          } else {
            k = q * 3 + pl - 1;
            sq = k / 3;
            sp = k % 3;
          }
        }
      if (sq >= 0) {
        nr[q][pl] = nr[sq][sp];
        for (i = 0; i < 64; i++) sz[q][pl][i] = sz[sq][sp][i];
        for (i = 0; i < 65; i++) bi[q][pl][i] = bi[sq][sp][i];
        continue;
      }
      bi[q][pl][0] = (uint16_t)t6_get(&b, nb);
      for (qi = 0, k = 0; qi < 63;) {
        i = (int32_t)t6_get(&b, t6_ilog((uint32_t)(62 - qi))) + 1;
        sz[q][pl][k++] = (uint8_t)i;
        bi[q][pl][k] = (uint16_t)t6_get(&b, nb);
        qi += i;
      }
      if (qi > 63) return 0;
      nr[q][pl] = (uint8_t)k;
    }
  for (q = 0; q < 2; q++)
    for (pl = 0; pl < 3; pl++) {
      int32_t a = 0;
      for (k = 0; k < nr[q][pl]; k++) {
        int32_t R = sz[q][pl][k], e;
        const uint8_t *A, *B;
        if (bi[q][pl][k] >= nbm || bi[q][pl][k + 1] >= nbm) return 0;
        A = bm + 64 * bi[q][pl][k];
        B = bm + 64 * bi[q][pl][k + 1];
        for (e = 0; e <= R; e++)
          for (i = 0; i < 64; i++) {
            int32_t z = T6_ZZ[i], m = (2 * (R - e) * A[z] + 2 * e * B[z] + R) / (2 * R),
                    lo = i ? (q ? 16 : 8) : (q ? 32 : 16);
            uint32_t v = (i ? ac[a + e] : dc[a + e]) * (uint32_t)m / 100 * 4;
            if (v > 4096) v = 4096;
            if (v < (uint32_t)lo) v = (uint32_t)lo;
            t->qm[q][pl][a + e][i] = (uint16_t)v;
            t->qr[q][pl][a + e][i] = (int32_t)((4u << 16) / v);
            t->qn[q][pl][a + e][z] = (uint16_t)(65535 / v);
          }
        a += R;
      }
    }
  for (k = 0; k < 80; k++) {
    int32_t nn = 0, r;
    for (i = 0; i < 32; i++) {
      t->hf[k].len[i] = -1;
      t->hf[k].code[i] = 0;
    }
    r = t6_node(t, &b, k, 0, 0, &nn, &bad);
    if (bad || b.pos > b.len * 8) return 0;
    t->hf[k].lone = (int16_t)(r < 0 ? -1 - r : -1);
    for (i = 0; i < 256; i++) t->hf[k].lut[i] = 0;
    for (i = 0; i < 32; i++) {
      int32_t l = t->hf[k].len[i], j;
      if (l > 0 && l <= 8)
        for (j = 0; j < 1 << (8 - l); j++)
          t->hf[k].lut[(t->hf[k].code[i] << (8 - l)) + (uint32_t)j] = (uint16_t)(l << 8 | i);
    }
  }
  return 1;
}

/* the geometry, and where each array goes in the caller's block (zeroed):
   call with mem 0 for its size */
static uint8_t *t6_take(uint8_t *mem, int64_t *at, int64_t n)
{
  uint8_t *p = mem ? mem + *at : 0;
  *at += (n + 63) & ~(int64_t)63;
  return p;
}
int64_t th6_layout(T6 *t, uint8_t *mem)
{
  static const uint8_t SB[4][4] = {{0, 1, 14, 15}, {3, 2, 13, 12}, {4, 7, 8, 11}, {5, 6, 9, 10}}; /* [y][x] */
  int64_t at = 0;
  int32_t p, i, j, x, y, s, hd = !(t->pf & 1), vd = !(t->pf & 2);
  t->nhf[0] = t->fw >> 3;
  t->nvf[0] = t->fh >> 3;
  t->nfrags = t->nsbs = 0;
  for (p = 0; p < 3; p++) {
    if (p) {
      t->nhf[p] = t->nhf[0] >> hd;
      t->nvf[p] = t->nvf[0] >> vd;
    }
    t->f0[p] = t->nfrags;
    t->sb0[p] = t->nsbs;
    t->nfrags += t->nhf[p] * t->nvf[p];
    t->nsb[p] = ((t->nhf[p] + 3) >> 2) * ((t->nvf[p] + 3) >> 2);
    t->nsbs += t->nsb[p];
  }
  t->mbw = t->nhf[0] >> 1;
  t->mbh = t->nvf[0] >> 1;
  t->nmbs = t->mbw * t->mbh;
  t->sbmap = (int32_t *)t6_take(mem, &at, (int64_t)t->nsbs * 64);
  t->mbord = (int32_t *)t6_take(mem, &at, (int64_t)t->nmbs * 4);
  t->sbf = t6_take(mem, &at, t->nsbs);
  t->coded = t6_take(mem, &at, t->nfrags);
  t->qii = t6_take(mem, &at, t->nfrags);
  t->next = t6_take(mem, &at, t->nfrags);
  t->mode = t6_take(mem, &at, t->nmbs);
  t->mbmv = (int8_t *)t6_take(mem, &at, t->nmbs * 2);
  t->mv = (int8_t *)t6_take(mem, &at, (int64_t)t->f0[1] * 2);
  t->tk = (uint16_t *)t6_take(mem, &at, (int64_t)t->nfrags * 128);
  t->list = (int32_t *)t6_take(mem, &at, (int64_t)t->nfrags * 4);
  t->at = (uint32_t *)t6_take(mem, &at, (int64_t)(t->nfrags / 32 + 3) * 65 * 4);
  for (p = 0; p < 3; p++) {
    t->st[p] = t->nhf[p] * 8 + 2 * T6_PAD;
    for (i = 0; i < 3; i++) {
      int64_t n = (int64_t)t->st[p] * (t->nvf[p] * 8 + 2 * T6_PAD);
      uint8_t *q = t6_take(mem, &at, n);
      if (mem) {
        int64_t k;
        for (k = 0; k < n; k++) q[k] = 128;
      }
      t->pic[i][p] = mem ? q + T6_PAD * (int64_t)t->st[p] + T6_PAD : 0;
    }
  }
  if (!mem) return at;
  for (p = 0, s = 0, j = 0; p < 3; p++)
    for (y = 0; y < t->nvf[p]; y += 4)
      for (x = 0; x < t->nhf[p]; x += 4, s++) {
        int32_t a, b;
        static const uint8_t MX[4] = {0, 0, 1, 1}, MY[4] = {0, 1, 1, 0};
        for (i = 0; i < 16; i++) t->sbmap[s * 16 + i] = -1;
        for (a = 0; a < 4 && y + a < t->nvf[p]; a++)
          for (b = 0; b < 4 && x + b < t->nhf[p]; b++)
            t->sbmap[s * 16 + SB[a][b]] = t->f0[p] + (y + a) * t->nhf[p] + x + b;
        if (!p)
          for (i = 0; i < 4; i++) {
            a = (y >> 1) + MY[i];
            b = (x >> 1) + MX[i];
            if (a < t->mbh && b < t->mbw) t->mbord[j++] = a * t->mbw + b;
          }
      }
  return at;
}

/* ---- a frame read ---- */
static int32_t t6_sbrun(T6B *b)
{
  static const uint8_t BASE[7] = {1, 2, 4, 6, 10, 18, 34}, EX[7] = {0, 1, 1, 2, 3, 4, 12};
  int32_t k = 0;
  while (k < 6 && t6_get(b, 1)) k++;
  return BASE[k] + (int32_t)t6_get(b, EX[k]);
}
static int32_t t6_blkrun(T6B *b)
{
  static const uint8_t BASE[6] = {1, 3, 5, 7, 11, 15}, EX[6] = {1, 1, 1, 2, 2, 4};
  int32_t k = 0;
  while (k < 5 && t6_get(b, 1)) k++;
  return BASE[k] + (int32_t)t6_get(b, EX[k]);
}
static int32_t t6_mvc(T6B *b, int32_t clc)
{
  int32_t m, k;
  if (clc) {
    m = (int32_t)t6_get(b, 5);
    return t6_get(b, 1) ? -m : m;
  }
  k = (int32_t)t6_get(b, 3);
  switch (k) {
    case 0: return 0;
    case 1: return 1;
    case 2: return -1;
    case 3: m = 2; break;
    case 4: m = 3; break;
    default: m = (4 << (k - 5)) + (int32_t)t6_get(b, k - 3);
  }
  return t6_get(b, 1) ? -m : m;
}
static const uint8_t T6_GRPEND[5] = {1, 6, 15, 28, 64};

/* how many positions a token covers (0: end of block) */
static inline int32_t t6_span(int32_t tok, int32_t eb)
{
  if (tok < 7) return 0;
  if (tok < 9) return eb + 1;
  if (tok < 23) return 1;
  if (tok < 28) return tok - 21;
  if (tok == 28) return 7 + (eb & 3);
  if (tok == 29) return 11 + (eb & 7);
  if (tok == 30) return 2;
  return 3 + (eb & 1);
}
/* the value at its last position */
static inline int32_t t6_val(int32_t tok, int32_t eb)
{
  int32_t m, s;
  if (tok < 9) return 0;
  if (tok < 13) {
    m = (tok - 7) >> 1;
    return tok & 1 ? m : -m;
  }
  if (tok < 17) {
    m = tok - 10;
    return eb ? -m : m;
  }
  if (tok < 23) {
    static const uint8_t B[6] = {7, 9, 13, 21, 37, 69};
    int32_t n = T6_EXTRA[tok] - 1;
    m = B[tok - 17] + (eb & ((1 << n) - 1));
    s = eb >> n;
  } else if (tok < 30) {
    m = 1;
    s = eb >> (T6_EXTRA[tok] - 1);
  } else if (tok == 30) {
    m = 2 + (eb & 1);
    s = eb >> 1;
  } else {
    m = 2 + ((eb >> 1) & 1);
    s = eb >> 2;
  }
  return s ? -m : m;
}

/* the coded fragments in coded order, from sbf and coded */
static void t6_mklist(T6 *t)
{
  int32_t p, s, i, f, n = 0, o = 0;
  for (p = 0; p < 3; p++) {
    for (s = t->sb0[p]; s < t->sb0[p] + t->nsb[p]; s++)
      for (i = 0; i < 16; i++) {
        f = t->sbmap[s * 16 + i];
        if (f >= 0 && t->coded[f]) t->list[n++] = f;
      }
    t->np[p] = n - o;
    o = n;
  }
  t->ncoded = n;
}
/* every coded block at the first place */
static void t6_start(T6 *t)
{
  int32_t p, i;
  for (p = 0, i = 0; p < 3; p++) {
    t->atp[p] = i;
    i += (t->np[p] + 31) >> 5;
  }
  t->atw = i;
  for (i *= 65; i > 0; i--) t->at[i - 1] = 0;
  for (p = 0; p < 3; p++)
    for (i = 0; i < t->np[p]; i++) t->at[t->atp[p] + (i >> 5)] |= 1u << (i & 31);
}
static inline int32_t t6_mbany(const T6 *t, int32_t mb)
{
  int32_t f = (mb / t->mbw) * 2 * t->nhf[0] + (mb % t->mbw) * 2;
  return t->coded[f] | t->coded[f + 1] | t->coded[f + t->nhf[0]] | t->coded[f + t->nhf[0] + 1];
}
static const uint8_t T6_BX[4] = {0, 1, 0, 1}, T6_BY[4] = {0, 0, 1, 1};

/* 0: not a frame this reader takes */
int32_t th6_parse(T6 *t, const uint8_t *p, int32_t len)
{
  T6B B, *b = &B;
  int32_t i, j, k, s, f, n, run, flag, full, z, pl, g, start, eobs,
      ends = 0, last = -1, lastn = 0, dcb = -1,
      lz = 0; /* ends: blocks ended; last: ends after the last run when no token has followed */
  t->len = len;
  t6_open(b, p, len);
  if (len < 1 || t6_get(b, 1)) return 0;
  t->ftype = (uint8_t)t6_get(b, 1);
  t->nqis = 1;
  t->qis[0] = (uint8_t)t6_get(b, 6);
  t->qis[1] = t->qis[2] = 0;
  t->rsv = 0;
  if (t6_get(b, 1)) {
    t->nqis = 2;
    t->qis[1] = (uint8_t)t6_get(b, 6);
    if (t6_get(b, 1)) {
      t->nqis = 3;
      t->qis[2] = (uint8_t)t6_get(b, 6);
    }
  }
  t->scheme = 1;
  t->clc = 0;
  if (!t->ftype) {
    t->rsv = (uint8_t)t6_get(b, 3);
    for (i = 0; i < t->nsbs; i++) t->sbf[i] = 2;
    for (i = 0; i < t->nfrags; i++) t->coded[i] = 1;
    for (i = 0; i < t->nmbs; i++) t->mode[i] = 1;
  } else {
    int32_t np = 0;
    flag = (int32_t)t6_get(b, 1);
    for (s = 0; s < t->nsbs;) {
      run = t6_sbrun(b);
      full = run >= 4129;
      do {
        t->sbf[s++] = (uint8_t)flag;
        np += flag;
      } while (--run > 0 && s < t->nsbs);
      if (full && s < t->nsbs) flag = (int32_t)t6_get(b, 1);
      else flag ^= 1;
    }
    if (np < t->nsbs) {
      flag = (int32_t)t6_get(b, 1);
      s = 0;
      while (t->sbf[s]) s++;
      do {
        run = t6_sbrun(b);
        full = run >= 4129;
        for (; s < t->nsbs; s++) {
          if (t->sbf[s] == 1) continue;
          if (run <= 0) break;
          run--;
          t->sbf[s] = (uint8_t)(flag * 2);
        }
        if (full && s < t->nsbs) flag = (int32_t)t6_get(b, 1);
        else flag ^= 1;
      } while (s < t->nsbs);
    }
    flag = np ? !t6_get(b, 1) : 0;
    run = 0;
    for (s = 0; s < t->nsbs; s++)
      for (i = 0; i < 16; i++) {
        f = t->sbmap[s * 16 + i];
        if (f < 0) continue;
        if (t->sbf[s] != 1) {
          t->coded[f] = t->sbf[s] >> 1;
          continue;
        }
        if (run <= 0) {
          run = t6_blkrun(b);
          flag ^= 1;
        }
        run--;
        t->coded[f] = (uint8_t)flag;
      }
    t->scheme = (uint8_t)t6_get(b, 3);
    if (!t->scheme) {
      for (i = 0; i < 8; i++) t->alpha[i] = 0;
      for (i = 0; i < 8; i++) t->alpha[t6_get(b, 3)] = (uint8_t)i;
    } else
      for (i = 0; i < 8; i++) t->alpha[i] = T6_ALPHA[t->scheme - 1][i];
    for (j = 0; j < t->nmbs; j++) {
      i = t->mbord[j];
      if (!t6_mbany(t, i)) {
        t->mode[i] = 255;
        continue;
      }
      if (t->scheme == 7) k = (int32_t)t6_get(b, 3);
      else
        for (k = 0; k < 7 && t6_get(b, 1);) k++;
      t->mode[i] = t->alpha[k];
    }
    t->clc = (uint8_t)t6_get(b, 1);
    for (j = 0; j < t->nmbs; j++) {
      i = t->mbord[j];
      k = t->mode[i];
      if (k == 2 || k == 6) {
        t->mbmv[i * 2] = (int8_t)t6_mvc(b, t->clc);
        t->mbmv[i * 2 + 1] = (int8_t)t6_mvc(b, t->clc);
      } else if (k == 7) {
        int32_t f1 = (i / t->mbw) * 2 * t->nhf[0] + (i % t->mbw) * 2;
        for (k = 0; k < 4; k++) {
          f = f1 + T6_BY[k] * t->nhf[0] + T6_BX[k];
          t->mv[f * 2] = t->mv[f * 2 + 1] = 0;
          if (t->coded[f]) {
            t->mv[f * 2] = (int8_t)t6_mvc(b, t->clc);
            t->mv[f * 2 + 1] = (int8_t)t6_mvc(b, t->clc);
          }
        }
      }
    }
  }
  if (b->pos > b->lim) return 0;
  t6_mklist(t);
  n = t->ncoded;
  for (i = 0; i < n; i++) t->qii[t->list[i]] = 0;
  if (n && t->nqis > 1) {
    int32_t n1 = 0;
    flag = (int32_t)t6_get(b, 1);
    for (i = 0; i < n;) {
      run = t6_sbrun(b);
      full = run >= 4129;
      do {
        t->qii[t->list[i++]] = (uint8_t)flag;
        n1 += flag;
      } while (--run > 0 && i < n);
      if (full && i < n) flag = (int32_t)t6_get(b, 1);
      else flag ^= 1;
    }
    if (t->nqis == 3 && n1) {
      i = 0;
      while (!t->qii[t->list[i]]) i++;
      flag = (int32_t)t6_get(b, 1);
      do {
        run = t6_sbrun(b);
        full = run >= 4129;
        for (; i < n; i++) {
          if (!t->qii[t->list[i]]) continue;
          if (run <= 0) break;
          run--;
          t->qii[t->list[i]] += (uint8_t)flag;
        }
        if (full && i < n) flag = (int32_t)t6_get(b, 1);
        else flag ^= 1;
      } while (i < n);
    }
  }
  /* the tokens */
  for (i = 0; i < n; i++) t->next[t->list[i]] = 0; /* 1: a run of zeros, whose value must follow */
  t6_start(t);
  t->hidx[0] = (uint8_t)t6_get(b, 4);
  t->hidx[1] = (uint8_t)t6_get(b, 4);
  eobs = 0;
  g = 0;
  t->emode = t->nbrk = 0;
  t->ntok = 0;
  for (z = 0; z < 64; z++) {
    if (z == 1) {
      t->hidx[2] = (uint8_t)t6_get(b, 4);
      t->hidx[3] = (uint8_t)t6_get(b, 4);
    }
    while (z >= T6_GRPEND[g]) g++;
    for (pl = 0, start = 0; pl < 3; start += t->np[pl], pl++) {
      const int32_t bk = g * 16 + t->hidx[(z > 0) * 2 + (pl > 0)];
      const int32_t *l = t->list + start;
      uint32_t *q = t->at + z * t->atw + t->atp[pl], m;
      for (i = 0; i < t->np[pl]; i += 32, q++)
       for (m = *q; m; m &= m - 1) {
        int32_t tok, eb, sp;
        f = l[i + __builtin_ctz(m)];
        if (eobs > 0) {
          if (t->next[f]) return 0;
          t->tk[f * 64 + z] = T6_EOB;
          ends++;
          lz = z;
          if (eobs != 0x7FFFFFFF) eobs--;
          continue;
        }
        t6_fill(b);
        tok = t->hf[bk].lut[b->w >> 56];
        if (tok) {
          t6_get(b, tok >> 8);
          tok &= 255;
        } else if (t->hf[bk].lone >= 0) tok = t->hf[bk].lone;
        else {
          int32_t nd = 0;
          do nd = t->hf[bk].child[nd][t6_get(b, 1)];
          while (nd > 0);
          if (!nd) return 0;
          tok = -1 - nd;
        }
        eb = (int32_t)t6_get(b, T6_EXTRA[tok]);
        /* what the model does not say: a run of zeros with no value after it, or a short one in the long token */
        if ((t->next[f] && (tok < 9 || tok > 22)) || (tok == 8 && eb < 8)) return 0;
        if (tok < 7) {
          eobs = tok < 3 ? tok + 1 : tok < 6 ? (4 << (tok - 3)) + eb : eb ? eb : 0x7FFFFFFF;
          if (last == ends && lastn != 4095) {
            if (!lz && z) dcb = ends;
            if (t->nbrk == 64) return 0;
            t->brk[t->nbrk++] = ends;
          }
          last = ends + eobs;
          lastn = eobs;
          lz = z;
          t->tk[f * 64 + z] = T6_EOB;
          ends++;
          if (eobs != 0x7FFFFFFF) eobs--;
          continue;
        }
        last = -1;
        t->ntok++;
        t->tk[f * 64 + z] = (uint16_t)(tok | eb << 5);
        sp = z + t6_span(tok, eb);
        if (sp > 63 + (tok > 8)) return 0;
        t->next[f] = tok < 9;
        q[(sp - z) * t->atw] |= m & -m;
      }
    }
    if (b->pos > b->lim) return 0;
  }
  if (t->nbrk) t->emode = t->nbrk == 1 && dcb >= 0 ? 1 : 2;
  i = (int32_t)(-b->pos & 7);
  t->tail = (uint8_t)t6_get(b, i);
  if (b->pos > b->lim) return 0;
  t->used = (int32_t)((b->pos + 7) >> 3);
  return 1;
}

/* ---- and written ---- */
static void t6_psbrun(T6W *w, int32_t v)
{
  static const uint8_t BASE[7] = {1, 2, 4, 6, 10, 18, 34}, EX[7] = {0, 1, 1, 2, 3, 4, 12};
  int32_t k = 6;
  while (v < BASE[k]) k--;
  if (k < 6) t6_put(w, (1u << (k + 1)) - 2, k + 1);
  else t6_put(w, 63, 6);
  t6_put(w, (uint32_t)(v - BASE[k]), EX[k]);
}
static void t6_pmvc(T6W *w, int32_t clc, int32_t v)
{
  int32_t m = v < 0 ? -v : v, s = v < 0;
  if (clc) {
    t6_put(w, (uint32_t)(m << 1 | s), 6);
    return;
  }
  if (m < 2) t6_put(w, m ? 1u + (uint32_t)s : 0, 3);
  else if (m < 4) t6_put(w, (uint32_t)(m * 2 + 2 + s), 4);
  else {
    int32_t k = m < 8 ? 0 : m < 16 ? 1 : 2;
    t6_put(w, 5u + (uint32_t)k, 3);
    t6_put(w, (uint32_t)(m - (4 << k)), k + 2);
    t6_put(w, (uint32_t)s, 1);
  }
}
/* runs of a 0/1 value: seq(i) gives the i-th, -1 past the end */
#define T6_RUNS(NEXT)                                                                                        \
  {                                                                                                          \
    int32_t v_, c_ = -1, r_ = 0;                                                                             \
    for (;;) {                                                                                               \
      v_ = NEXT;                                                                                             \
      if (c_ < 0) {                                                                                          \
        if (v_ < 0) break;                                                                                   \
        t6_put(w, (uint32_t)v_, 1);                                                                          \
        c_ = v_;                                                                                             \
        r_ = 1;                                                                                              \
        continue;                                                                                            \
      }                                                                                                      \
      if (v_ == c_ && r_ < 4129) {                                                                           \
        r_++;                                                                                                \
        continue;                                                                                            \
      }                                                                                                      \
      t6_psbrun(w, r_);                                                                                      \
      if (v_ < 0) break;                                                                                     \
      if (r_ == 4129) t6_put(w, (uint32_t)v_, 1);                                                            \
      c_ = v_;                                                                                               \
      r_ = 1;                                                                                                \
    }                                                                                                        \
  }
static inline int32_t t6_nx(const T6 *t, int32_t *i, int32_t what)
{
  if (what == 0) return *i < t->nsbs ? t->sbf[(*i)++] == 1 : -1;
  if (what == 1) {
    while (*i < t->nsbs && t->sbf[*i] == 1) ++*i;
    return *i < t->nsbs ? t->sbf[(*i)++] >> 1 : -1;
  }
  if (what == 2) return *i < t->ncoded ? t->qii[t->list[(*i)++]] > 0 : -1;
  while (*i < t->ncoded && !t->qii[t->list[*i]]) ++*i;
  return *i < t->ncoded ? t->qii[t->list[(*i)++]] - 1 : -1;
}
static int32_t t6_peob(T6 *t, T6W *w, int32_t bk, int32_t r, int32_t *hold)
{
  int32_t tok = r < 4 ? r - 1 : r < 8 ? 3 : r < 16 ? 4 : r < 32 ? 5 : 6, l = t->hf[bk].len[tok];
  if (l < 0) return 0;
  t6_put(w, t->hf[bk].code[tok], l);
  t6_put(w, (uint32_t)(tok < 3 ? 0 : tok < 6 ? r - (4 << (tok - 3)) : r), T6_EXTRA[tok]);
  if (*hold) {
    t6_put(w, t->hidx[2], 4);
    t6_put(w, t->hidx[3], 4);
    *hold = 0;
  }
  return 1;
}

/* the frame's bytes, to out (cap bytes: t->len and 8 more at least); 0 when
   the symbols cannot be written. t->used: the bytes they take */
int32_t th6_write(T6 *t, uint8_t *out, int32_t cap)
{
  T6W W = {out, cap, 0, 0, 0, 0}, *w = &W;
  int32_t i, j, k, s, f, n, run, flag, z, pl, g, start, eobr, eobb,
      ends = 0, nb = 0, hold = 0; /* hold: the AC codebooks follow a run that began in the DC pass */
  t6_put(w, 0, 1);
  t6_put(w, t->ftype, 1);
  t6_put(w, t->qis[0], 6);
  t6_put(w, t->nqis > 1, 1);
  if (t->nqis > 1) {
    t6_put(w, t->qis[1], 6);
    t6_put(w, t->nqis > 2, 1);
    if (t->nqis > 2) t6_put(w, t->qis[2], 6);
  }
  if (!t->ftype) t6_put(w, t->rsv, 3);
  else {
    int32_t inv[8] = {0}, np = 0;
    i = 0;
    T6_RUNS(t6_nx(t, &i, 0))
    i = 0;
    T6_RUNS(t6_nx(t, &i, 1))
    for (s = 0; s < t->nsbs; s++) np += t->sbf[s] == 1;
    if (np) {
      static const uint8_t BASE[6] = {1, 3, 5, 7, 11, 15}, EX[6] = {1, 1, 1, 2, 2, 4};
      flag = -1;
      run = 0;
      for (s = 0; s <= t->nsbs; s++) {
        if (s < t->nsbs && t->sbf[s] != 1) continue;
        for (i = 0; i < 16; i++) {
          if (s < t->nsbs) {
            f = t->sbmap[s * 16 + i];
            if (f < 0) continue;
            k = t->coded[f];
          } else k = -1;
          if (k == flag && run < 30) {
            run++;
            continue;
          }
          if (flag < 0) t6_put(w, (uint32_t)k, 1);
          else {
            if (k == flag) return 0;
            for (j = 5; run < BASE[j];) j--;
            if (j < 5) t6_put(w, (1u << (j + 1)) - 2, j + 1);
            else t6_put(w, 31, 5);
            t6_put(w, (uint32_t)(run - BASE[j]), EX[j]);
          }
          if (k < 0) break;
          flag = k;
          run = 1;
        }
      }
    }
    t6_put(w, t->scheme, 3);
    for (i = 7; i >= 0; i--) inv[t->alpha[i]] = i;
    if (!t->scheme)
      for (i = 0; i < 8; i++) t6_put(w, (uint32_t)inv[i], 3);
    for (j = 0; j < t->nmbs; j++) {
      i = t->mode[t->mbord[j]];
      if (i == 255) continue;
      k = inv[i];
      if (t->scheme == 7) t6_put(w, (uint32_t)k, 3);
      else if (k < 7) t6_put(w, (1u << (k + 1)) - 2, k + 1);
      else t6_put(w, 127, 7);
    }
    t6_put(w, t->clc, 1);
    for (j = 0; j < t->nmbs; j++) {
      i = t->mbord[j];
      k = t->mode[i];
      if (k == 2 || k == 6) {
        t6_pmvc(w, t->clc, t->mbmv[i * 2]);
        t6_pmvc(w, t->clc, t->mbmv[i * 2 + 1]);
      } else if (k == 7) {
        int32_t f1 = (i / t->mbw) * 2 * t->nhf[0] + (i % t->mbw) * 2;
        for (k = 0; k < 4; k++) {
          f = f1 + T6_BY[k] * t->nhf[0] + T6_BX[k];
          if (t->coded[f]) {
            t6_pmvc(w, t->clc, t->mv[f * 2]);
            t6_pmvc(w, t->clc, t->mv[f * 2 + 1]);
          }
        }
      }
    }
  }
  t6_mklist(t);
  n = t->ncoded;
  if (n && t->nqis > 1) {
    i = 0;
    T6_RUNS(t6_nx(t, &i, 2)) if (t->nqis > 2)
    {
      i = 0;
      T6_RUNS(t6_nx(t, &i, 3))
    }
  }
  t6_start(t);
  t6_put(w, t->hidx[0], 4);
  t6_put(w, t->hidx[1], 4);
  eobr = 0;
  eobb = 0;
  g = 0;
  for (z = 0; z < 64; z++) {
    if (z == 1) {
      if (eobr && t->emode == 1) {
        if (!t6_peob(t, w, eobb, eobr, &hold)) return 0;
        eobr = 0;
      }
      if (eobr) hold = 1;
      else {
        t6_put(w, t->hidx[2], 4);
        t6_put(w, t->hidx[3], 4);
      }
    }
    while (z >= T6_GRPEND[g]) g++;
    for (pl = 0, start = 0; pl < 3; start += t->np[pl], pl++) {
      const int32_t bk = g * 16 + t->hidx[(z > 0) * 2 + (pl > 0)];
      const int32_t *l = t->list + start;
      uint32_t *q = t->at + z * t->atw + t->atp[pl], m;
      for (i = 0; i < t->np[pl]; i += 32, q++)
       for (m = *q; m; m &= m - 1) {
        int32_t tok, eb, sp;
        f = l[i + __builtin_ctz(m)];
        tok = t->tk[f * 64 + z];
        if (tok == T6_EOB) {
          if (eobr && (eobr == 4095 || (t->emode == 2 && nb < t->nbrk && t->brk[nb] == ends))) {
            if (!t6_peob(t, w, eobb, eobr, &hold)) return 0;
            eobr = 0;
          }
          if (t->emode == 2 && nb < t->nbrk && t->brk[nb] == ends) nb++;
          if (!eobr++) eobb = bk;
          ends++;
          continue;
        }
        if (eobr) {
          if (!t6_peob(t, w, eobb, eobr, &hold)) return 0;
          eobr = 0;
        }
        eb = tok >> 5;
        tok &= 31;
        if (t->hf[bk].len[tok] < 0) return 0;
        t6_put(w, t->hf[bk].code[tok], t->hf[bk].len[tok]);
        t6_put(w, (uint32_t)eb, T6_EXTRA[tok]);
        sp = z + t6_span(tok, eb);
        if (sp > 64) return 0;
        q[(sp - z) * t->atw] |= m & -m;
      }
    }
  }
  if (eobr && !t6_peob(t, w, eobb, eobr, &hold)) return 0;
  i = (int32_t)(-(w->pos * 8 + w->n) & 7);
  t6_put(w, t->tail & ((1u << i) - 1), i);
  t6_flush(w, w->n >> 3);
  t->used = (int32_t)w->pos;
  return !w->bad;
}
