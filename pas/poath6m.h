/* The Theora model of format 6 and the picture's reconstruction
   (see poath6.h). Blocks are coded plane by plane in raster order, each one
   whole; a coefficient's contexts: the same one in the blocks at its left
   and above and when this block was last coded, the ones before it in the
   block, the prediction's own DCT, and what the pixels next to the block
   ask for at its left and upper edges. */

#define T6_INL inline __attribute__((always_inline))

/* ---- eight 16-bit lanes ---- */
#if POA_SSE2
typedef __m128i tv;
#define tv_add _mm_add_epi16
#define tv_sub _mm_sub_epi16
#define tv_mul(a, c) _mm_mulhi_epi16(a, _mm_set1_epi16((int16_t)(c)))
#define tv_sra _mm_srai_epi16
#define tv_sll _mm_slli_epi16
#define tv_ld(p) _mm_loadu_si128((const __m128i *)(p))
#define tv_st(p, v) _mm_storeu_si128((__m128i *)(p), v)
#define tv_set _mm_set1_epi16
/* eight rows and columns changed over: V, the vector; LO16.. its unpacks (AVX2: two blocks side by side) */
#define T6_TRANS(V, LO16, HI16)                                                                              \
  V a0 = LO16(r[0], r[4]), a1 = HI16(r[0], r[4]), a2 = LO16(r[1], r[5]), a3 = HI16(r[1], r[5]);              \
  V a4 = LO16(r[2], r[6]), a5 = HI16(r[2], r[6]), a6 = LO16(r[3], r[7]), a7 = HI16(r[3], r[7]);              \
  V b0 = LO16(a0, a4), b1 = HI16(a0, a4), b2 = LO16(a1, a5), b3 = HI16(a1, a5);                              \
  V b4 = LO16(a2, a6), b5 = HI16(a2, a6), b6 = LO16(a3, a7), b7 = HI16(a3, a7);                              \
  r[0] = LO16(b0, b4);                                                                                       \
  r[1] = HI16(b0, b4);                                                                                       \
  r[2] = LO16(b1, b5);                                                                                       \
  r[3] = HI16(b1, b5);                                                                                       \
  r[4] = LO16(b2, b6);                                                                                       \
  r[5] = HI16(b2, b6);                                                                                       \
  r[6] = LO16(b3, b7);                                                                                       \
  r[7] = HI16(b3, b7);
static inline void tv_tr(tv *r) { T6_TRANS(tv, _mm_unpacklo_epi16, _mm_unpackhi_epi16) }
static inline tv tv_ld8(const uint8_t *p)
{ return _mm_unpacklo_epi8(_mm_loadl_epi64((const __m128i *)p), _mm_setzero_si128()); }
static inline void tv_st8(uint8_t *p, tv v) { _mm_storel_epi64((__m128i *)p, _mm_packus_epi16(v, v)); }
#else
typedef struct {
  int16_t v[8];
} tv;
#define TV1(E)                                                                                               \
  {                                                                                                          \
    tv r;                                                                                                    \
    int32_t i;                                                                                               \
    for (i = 0; i < 8; i++) r.v[i] = (int16_t)(E);                                                           \
    return r;                                                                                                \
  }
static inline tv tv_add(tv a, tv b) TV1(a.v[i] + b.v[i]) static inline tv tv_sub(tv a, tv b)
    TV1(a.v[i] - b.v[i]) static inline tv tv_mulc(tv a, int16_t c) TV1((a.v[i] * c) >> 16)
#define tv_mul(a, c) tv_mulc(a, (int16_t)(c))
        static inline tv tv_sra(tv a, int32_t n) TV1(a.v[i] >> n) static inline tv tv_sll(tv a, int32_t n)
            TV1((uint16_t)a.v[i] << n) static inline tv tv_ldp(const int16_t *p) TV1(p[i])
#define tv_ld(p) tv_ldp((const int16_t *)(p))
                static inline void tv_stp(int16_t *p, tv v)
{
  int32_t i;
  for (i = 0; i < 8; i++) p[i] = v.v[i];
}
#define tv_st(p, x) tv_stp((int16_t *)(p), x)
static inline tv tv_set(int32_t c) TV1(c) static inline void tv_tr(tv *r)
{
  int32_t i, j;
  int16_t t;
  for (i = 0; i < 8; i++)
    for (j = i + 1; j < 8; j++) {
      t = r[i].v[j];
      r[i].v[j] = r[j].v[i];
      r[j].v[i] = t;
    }
}
static inline tv tv_ld8(const uint8_t *p) TV1(p[i]) static inline void tv_st8(uint8_t *p, tv v)
{
  int32_t i;
  for (i = 0; i < 8; i++) p[i] = (uint8_t)(v.v[i] < 0 ? 0 : v.v[i] > 255 ? 255 : v.v[i]);
}
#endif
#define C1 64277
#define C2 60547
#define C3 54491
#define C4 46341
#define C5 36410
#define C6 25080
#define C7 12785
#define T6_MU(a, c, ADD, MUL) ADD(MUL(a, (c) - 65536), a) /* c > 32767 */
#define MU(a, c) T6_MU(a, c, tv_add, tv_mul)

/* the specification's inverse DCT, one way on the eight lanes */
static inline void t6_idct1(tv *x)
{
  tv t0, t1, t2, t3, t4, t5, t6, t7, r;
  t0 = tv_add(x[0], x[4]);
  t0 = MU(t0, C4);
  t1 = tv_sub(x[0], x[4]);
  t1 = MU(t1, C4);
  t2 = tv_sub(tv_mul(x[2], C6), MU(x[6], C2));
  t3 = tv_add(MU(x[2], C2), tv_mul(x[6], C6));
  t4 = tv_sub(tv_mul(x[1], C7), MU(x[7], C1));
  t5 = tv_sub(MU(x[5], C3), MU(x[3], C5));
  t6 = tv_add(MU(x[5], C5), MU(x[3], C3));
  t7 = tv_add(MU(x[1], C1), tv_mul(x[7], C7));
  r = tv_add(t4, t5);
  t5 = tv_sub(t4, t5);
  t5 = MU(t5, C4);
  t4 = r;
  r = tv_add(t7, t6);
  t6 = tv_sub(t7, t6);
  t6 = MU(t6, C4);
  t7 = r;
  r = tv_add(t0, t3);
  t3 = tv_sub(t0, t3);
  t0 = r;
  r = tv_add(t1, t2);
  t2 = tv_sub(t1, t2);
  t1 = r;
  r = tv_add(t6, t5);
  t5 = tv_sub(t6, t5);
  t6 = r;
  x[0] = tv_add(t0, t7);
  x[1] = tv_add(t1, t6);
  x[2] = tv_add(t2, t5);
  x[3] = tv_add(t3, t4);
  x[4] = tv_sub(t3, t4);
  x[5] = tv_sub(t2, t5);
  x[6] = tv_sub(t1, t6);
  x[7] = tv_sub(t0, t7);
}
/* its transpose: the coefficients of eight values, so that two ways of it
   give the scale of the stream's coefficients */
#define T6_FDCT(V, ADD, SUB, MUL)                                                                            \
  V s0 = ADD(x[0], x[7]), s1 = ADD(x[1], x[6]), s2 = ADD(x[2], x[5]), s3 = ADD(x[3], x[4]);                  \
  V d0 = SUB(x[0], x[7]), d1 = SUB(x[1], x[6]), d2 = SUB(x[2], x[5]), d3 = SUB(x[3], x[4]);                  \
  V a = ADD(s0, s3), b = ADD(s1, s2), c = SUB(s0, s3), d = SUB(s1, s2), e;                                   \
  e = ADD(a, b);                                                                                             \
  x[0] = T6_MU(e, C4, ADD, MUL);                                                                             \
  e = SUB(a, b);                                                                                             \
  x[4] = T6_MU(e, C4, ADD, MUL);                                                                             \
  x[2] = ADD(T6_MU(c, C2, ADD, MUL), MUL(d, C6));                                                            \
  x[6] = SUB(MUL(c, C6), T6_MU(d, C2, ADD, MUL));                                                            \
  x[1] = ADD(ADD(T6_MU(d0, C1, ADD, MUL), T6_MU(d1, C3, ADD, MUL)),                                          \
             ADD(T6_MU(d2, C5, ADD, MUL), MUL(d3, C7)));                                                     \
  x[3] = SUB(SUB(T6_MU(d0, C3, ADD, MUL), MUL(d1, C7)),                                                      \
             ADD(T6_MU(d2, C1, ADD, MUL), T6_MU(d3, C5, ADD, MUL)));                                         \
  x[5] = ADD(SUB(T6_MU(d0, C5, ADD, MUL), T6_MU(d1, C1, ADD, MUL)),                                          \
             ADD(MUL(d2, C7), T6_MU(d3, C3, ADD, MUL)));                                                     \
  x[7] = ADD(SUB(MUL(d0, C7), T6_MU(d1, C5, ADD, MUL)),                                                      \
             SUB(T6_MU(d2, C3, ADD, MUL), T6_MU(d3, C1, ADD, MUL)));
static inline void t6_fdct1(tv *x) { T6_FDCT(tv, tv_add, tv_sub, tv_mul) }

/* ---- pictures ---- */
static void t6_border(uint8_t *p, int32_t st, int32_t w, int32_t h)
{
  int32_t x, y;
  for (y = 0; y < h; y++) {
    uint8_t *r = p + (intptr_t)y * st;
    for (x = 1; x <= T6_PAD; x++) {
      r[-x] = r[0];
      r[w - 1 + x] = r[w - 1];
    }
  }
  for (y = 1; y <= T6_PAD; y++)
    for (x = -T6_PAD; x < w + T6_PAD; x++) {
      p[x - (intptr_t)y * st] = p[x];
      p[x + (intptr_t)(h - 1 + y) * st] = p[x + (intptr_t)(h - 1) * st];
    }
}
/* the prediction of a block at o of reference r: vector in half (or, with
   sub, quarter) pixels */
static void t6_mc(uint8_t *P, const uint8_t *r, int32_t st, int32_t dx, int32_t dy, int32_t qx, int32_t qy)
{
  int32_t ax = qx ? 3 : 1, ay = qy ? 3 : 1, sx = 1 + qx, sy = 1 + qy, mx, my, ex, ey, y;
  const uint8_t *a, *b;
  mx = dx < 0 ? -(-dx >> sx) : dx >> sx;
  my = dy < 0 ? -(-dy >> sy) : dy >> sy;
  ex = (dx < 0 ? -dx : dx) & ax ? (dx < 0 ? -1 : 1) : 0;
  ey = (dy < 0 ? -dy : dy) & ay ? (dy < 0 ? -1 : 1) : 0;
  a = r + my * (intptr_t)st + mx;
  b = a + ey * (intptr_t)st + ex;
  if (a == b)
    for (y = 0; y < 8; y++) ((T6U *)(P + y * 8))->v = ((const T6U *)(a + y * (intptr_t)st))->v;
  else
#if POA_SSE2
    for (y = 0; y < 8; y++) {
      const __m128i p = _mm_loadl_epi64((const __m128i *)(a + y * (intptr_t)st)),
                    q = _mm_loadl_epi64((const __m128i *)(b + y * (intptr_t)st));
      const __m128i up = _mm_and_si128(_mm_xor_si128(p, q), _mm_set1_epi8(1)); /* what avg rounds up */
      _mm_storel_epi64((__m128i *)(P + y * 8), _mm_sub_epi8(_mm_avg_epu8(p, q), up));
    }
#else
    for (y = 0; y < 8; y++) {
      int32_t x;
      for (x = 0; x < 8; x++)
        P[y * 8 + x] = (uint8_t)((a[y * (intptr_t)st + x] + b[y * (intptr_t)st + x]) >> 1);
    }
#endif
}
#if POA_SSE2
static inline int32_t t6_ld4(const uint8_t *p)
{ return (int32_t)(p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24); }
#else
static inline int32_t t6_lfl(int32_t r, int32_t l)
{
  int32_t a = r < 0 ? -r : r;
  if (a >= 2 * l) return 0;
  if (a >= l) a = 2 * l - a;
  return r < 0 ? -a : a;
}
#endif
static void t6_lf1(uint8_t *p, intptr_t s, intptr_t o, int32_t l) /* across an edge: s; along it: o */
{
#if POA_SSE2
  const __m128i z = _mm_setzero_si128(), l2 = _mm_set1_epi16((int16_t)(2 * l));
  __m128i a, b, c, d, r, g;
  if (o == 1) {
    a = tv_ld8(p - 2 * s);
    b = tv_ld8(p - s);
    c = tv_ld8(p);
    d = tv_ld8(p + s);
  } else { /* four columns of eight rows */
    __m128i x[4], y;
    int32_t i;
    for (i = 0; i < 4; i++)
      x[i] = _mm_unpacklo_epi8(_mm_cvtsi32_si128(t6_ld4(p + i * o - 2)),
                               _mm_cvtsi32_si128(t6_ld4(p + (i + 4) * o - 2))); /* rows i, i + 4 */
    a = _mm_unpacklo_epi8(x[0], x[2]);
    b = _mm_unpacklo_epi8(x[1], x[3]);
    y = _mm_unpacklo_epi8(a, b); /* columns 0, 1 */
    d = _mm_unpackhi_epi8(a, b);
    a = _mm_unpacklo_epi8(y, z);
    b = _mm_unpackhi_epi8(y, z);
    c = _mm_unpacklo_epi8(d, z);
    d = _mm_unpackhi_epi8(d, z);
  }
  r = _mm_sub_epi16(c, b);
  r = _mm_add_epi16(_mm_add_epi16(r, _mm_slli_epi16(r, 1)), _mm_sub_epi16(a, d));
  r = _mm_srai_epi16(_mm_add_epi16(r, _mm_set1_epi16(4)), 3);
  g = _mm_srai_epi16(r, 15);
  r = _mm_sub_epi16(_mm_xor_si128(r, g), g);
  r = _mm_max_epi16(_mm_min_epi16(r, _mm_sub_epi16(l2, r)), z); /* up to l, then down to 0 at 2 l */
  r = _mm_sub_epi16(_mm_xor_si128(r, g), g);
  b = _mm_packus_epi16(_mm_add_epi16(b, r), z);
  c = _mm_packus_epi16(_mm_sub_epi16(c, r), z);
  if (o == 1) {
    _mm_storel_epi64((__m128i *)(p - s), b);
    _mm_storel_epi64((__m128i *)p, c);
  } else {
    b = _mm_unpacklo_epi8(b, c);
#define T6PUT2(i)                                                                                            \
  {                                                                                                          \
    const int32_t v_ = _mm_extract_epi16(b, i);                                                              \
    p[(i) * o - 1] = (uint8_t)v_;                                                                            \
    p[(i) * o] = (uint8_t)(v_ >> 8);                                                                         \
  }
    T6PUT2(0) T6PUT2(1) T6PUT2(2) T6PUT2(3) T6PUT2(4) T6PUT2(5) T6PUT2(6) T6PUT2(7)
  }
#else
  int32_t i;
  for (i = 0; i < 8; i++, p += o) {
    int32_t r = t6_lfl((p[-2 * s] - 3 * p[-s] + 3 * p[0] - p[s] + 4) >> 3, l), u = p[-s] + r, v = p[0] - r;
    p[-s] = (uint8_t)(u < 0 ? 0 : u > 255 ? 255 : u);
    p[0] = (uint8_t)(v < 0 ? 0 : v > 255 ? 255 : v);
  }
#endif
}
static void t6_loop(T6 *t)
{
  int32_t p, x, y, l = t->lf[t->qis[0]];
  if (!l) return;
  for (p = 0; p < 3; p++) {
    int32_t w = t->nhf[p], h = t->nvf[p];
    const uint8_t *c = t->coded + t->f0[p];
    intptr_t st = t->st[p];
    for (y = 0; y < h; y++)
      for (x = 0; x < w; x++) {
        const uint8_t *q = c + (intptr_t)y * w + x;
        uint8_t *o;
        if (!*q) continue;
        o = t->pic[0][p] + y * 8 * st + x * 8;
        if (x) t6_lf1(o, 1, st, l);
        if (y) t6_lf1(o, st, 1, l);
        if (x + 1 < w && !q[1]) t6_lf1(o + 8, 1, st, l);
        if (y + 1 < h && !q[w]) t6_lf1(o + 8 * st, st, 1, l);
      }
  }
}

/* ---- 16-bit vectors: products summed, and a step of the weights ---- */
static inline uint32_t h8(uint32_t a, uint32_t b)
{
  uint32_t h = (a ^ b * 0x9E3779B1u) * 0x85EBCA6Bu;
  h ^= h >> 15;
  return h * 0xC2B2AE3Du;
}
/* both: n a multiple of 8, the vectors aligned to 16 */
static inline int32_t v8dot(const int16_t *a, const int16_t *b, int32_t n)
{
  int32_t i;
#if POA_SSE2
  __m128i x = _mm_madd_epi16(_mm_load_si128((const __m128i *)a), _mm_load_si128((const __m128i *)b));
  for (i = 8; i < n; i += 8)
    x = _mm_add_epi32(x, _mm_madd_epi16(_mm_load_si128((const __m128i *)(a + i)),
                                        _mm_load_si128((const __m128i *)(b + i))));
  x = _mm_add_epi32(x, _mm_shuffle_epi32(x, 0x4E));
  x = _mm_add_epi32(x, _mm_shuffle_epi32(x, 0xB1));
  return _mm_cvtsi128_si32(x);
#else
  uint32_t s = 0;
  for (i = 0; i < n; i++) s += (uint32_t)((int32_t)a[i] * b[i]);
  return (int32_t)s;
#endif
}
static inline void v8train(int16_t *w, const int16_t *st, int32_t e, int32_t n)
{
  int32_t i;
#if POA_SSE2
  const __m128i ee = _mm_set1_epi16((int16_t)e), one = _mm_set1_epi16(1);
  for (i = 0; i < n; i += 8) {
    __m128i s = _mm_slli_epi16(_mm_load_si128((const __m128i *)(st + i)), 4);
    __m128i d = _mm_srai_epi16(_mm_adds_epi16(_mm_mulhi_epi16(s, ee), one), 1);
    _mm_store_si128((__m128i *)(w + i), _mm_adds_epi16(_mm_load_si128((const __m128i *)(w + i)), d));
  }
#else
  for (i = 0; i < n; i++) {
    int32_t t = w[i] + ((((int32_t)(int16_t)(st[i] * 16) * (int16_t)e >> 16) + 1) >> 1);
    w[i] = (int16_t)(t > 32767 ? 32767 : t < -32768 ? -32768 : t);
  }
#endif
}

/* ---- the model's engine ---- */
#define T6_NC 6
#define T6_NI 24
#define T6_NS 4
#define T6_SPARE 16
#define T6_SETS 4096
typedef struct T6Model {
  int16_t st16[4096], lg[4096], lgi[4096]; /* lgi: lg for an input */
  uint16_t sq16[4096];
  uint16_t rec[256];
  int16_t w[T6_NS][T6_SETS * T6_NI] __attribute__((aligned(64)));
  uint32_t *tb[T6_NC]; /* 8 << bits each, in lines of 8, and T6_SPARE: a decision's node goes to 15 */
  int32_t bits;
  uint32_t cnt[T6_NS][T6_SETS];
  int16_t mf[16][8] __attribute__((aligned(16)));
  uint16_t ap[T6_SETS * 33];
  int16_t sw[3][1024 * 16] __attribute__((aligned(16)));
  uint16_t scnt[3][1024];
  uint16_t dir[8192]; /* plain adaptive bits */
  int8_t *pm; /* nfrags * 64: the block when last coded, within +-127 */
  uint8_t *pcoded, *eob, *psbf, *pmode, *pqii;
  int8_t *bmv; /* the frame before; bmv: the vectors in use, luma fragments */
  uint8_t pq, pem, phidx[4], psch, pal[8], pclc, pnq;
} T6Model;

static void t6_tables(T6Model *m)
{
  static const uint16_t S[129] = {
      22,    25,    28,    32,    36,    41,    47,    53,    60,    68,    77,    87,    98,    111,   126,
      143,   162,   184,   208,   236,   267,   302,   342,   387,   439,   497,   562,   636,   720,   815,
      922,   1042,  1179,  1333,  1506,  1701,  1921,  2168,  2446,  2758,  3108,  3500,  3938,  4427,  4971,
      5577,  6249,  6992,  7812,  8714,  9702,  10782, 11955, 13226, 14595, 16062, 17625, 19282, 21025, 22849,
      24743, 26695, 28693, 30723, 32768, 34813, 36843, 38841, 40793, 42687, 44511, 46254, 47911, 49474, 50941,
      52310, 53581, 54754, 55834, 56822, 57724, 58544, 59287, 59959, 60565, 61109, 61598, 62036, 62428, 62778,
      63090, 63368, 63615, 63835, 64030, 64203, 64357, 64494, 64614, 64721, 64816, 64900, 64974, 65039, 65097,
      65149, 65194, 65234, 65269, 65300, 65328, 65352, 65374, 65393, 65410, 65425, 65438, 65449, 65459, 65468,
      65476, 65483, 65489, 65495, 65500, 65504, 65508, 65511, 65514};
  int32_t i, k;
  for (i = 0; i < 4096; i++)
    m->sq16[i] = (uint16_t)((S[i >> 5] * (32 - (i & 31)) + S[(i >> 5) + 1] * (i & 31) + 16) >> 5);
  for (i = 0, k = 1; i < 4096; i++) {
    while (k < 4095 && m->sq16[k] < i * 16 + 8) k++;
    m->st16[i] = (int16_t)(k - 2048);
  }
  for (i = 0; i < 4096; i++) { /* 64 * log2(1 + i) */
    uint32_t v = (uint32_t)i + 1, l = 31 - (uint32_t)__builtin_clz(v), r = l;
    uint64_t q = (uint64_t)v << (31 - l);
    for (k = 0; k < 7; k++) {
      q = q * q >> 31;
      r <<= 1;
      if (q >> 32) {
        q >>= 1;
        r |= 1;
      }
    }
    m->lg[i] = (int16_t)((r + 1) >> 1);
    m->lgi[i] = (int16_t)(m->lg[i] * 26 >> 4);
  }
  for (i = 0; i < 256; i++) { m->rec[i] = (uint16_t)(131072 / (2 * i + 3)); }
}

/* which of the first weights a set starts from: 22 rows for each mixer */
static int32_t t6_row(int32_t q, int32_t c)
{
  if (!q) return c < 3584 ? c % 14 : 14 + ((c - 3584) >> 4 & 7);
  if (c >= 3584) return 14 + ((c - 3584) >> 6 & 7);
  if (c < 512) return c >> 8;
  c = 2 + ((c - 512) >> (q == 2 ? 4 : 5));
  return c > 13 ? 13 : c;
}
#include "poath6w.h"

/* bits: of the tables' lines, 12 to 16 */
int64_t th6_model_size(const T6 *t, int32_t bits)
{
  return (int64_t)sizeof(T6Model) + 64 + T6_NC * (((int64_t)32 << bits) + T6_SPARE * 4) +
         (int64_t)t->nfrags * 67 + t->nsbs + (int64_t)t->nmbs + 2 * (int64_t)t->f0[1] + 1024;
}

void th6_model_init(T6 *t, uint8_t *mem, int32_t bits) /* mem: zeroed, aligned to 64 */
{
  T6Model *m = (T6Model *)mem;
  int32_t i, k, q;
  uint8_t *p = mem + ((sizeof(T6Model) + 63) & ~(uintptr_t)63);
  t->m = m;
  m->bits = bits;
  t6_tables(m);
  for (q = 0; q < T6_NC; q++) {
    m->tb[q] = (uint32_t *)p;
    p += ((int64_t)32 << bits) + T6_SPARE * 4;
  }
  for (q = 0; q < T6_NS; q++)
    for (i = 0; i < T6_SETS; i++)
      for (k = 0; k < T6_NI; k++) m->w[q][i * T6_NI + k] = T6_W0[q][t6_row(q, i)][k];
  for (q = 0; q < 3; q++)
    for (i = 0; i < 1024; i++)
      for (k = 0; k < 16; k++) m->sw[q][i * 16 + k] = T6_SW0[q][i & 3][k];
  for (i = 0; i < 16; i++) {
    for (k = 0; k < 8; k++) m->mf[i][k] = k < T6_NS ? 16384 / T6_NS : 0;
  }
  for (i = 0; i < 4096; i++)
    for (k = 0; k < 33; k++) {
      uint16_t v = m->sq16[k * 128 > 4095 ? 4095 : k * 128];
      m->ap[i * 33 + k] = v;
    }
  for (i = 0; i < 8192; i++) m->dir[i] = 32768;
  for (q = 0; q < T6_NC; q++)
    for (i = 0; i < (8 << bits) + T6_SPARE; i++) m->tb[q][i] = 0x80000000u;
  m->pm = (int8_t *)p;
  p += (int64_t)t->nfrags * 64;
  m->pcoded = p;
  p += t->nfrags;
  m->eob = p;
  p += t->nfrags;
  m->psbf = p;
  p += t->nsbs;
  m->pmode = p;
  p += t->nmbs;
  m->pqii = p;
  p += t->nfrags;
  m->bmv = (int8_t *)p;
}

static inline int32_t t6_cl(int32_t v, int32_t l) { return v > l ? l : v < -l ? -l : v; }
#define T6SQ(s) m->sq16[(s) + 2048]
static inline int32_t t6_lg(const T6Model *m, int32_t x)
{ return x < 4096 ? m->lg[x] : 768 + (x > 65535 ? 256 : (x >> 8)); }
static inline void t6_upd(const T6Model *m, uint32_t *s, int32_t bit, uint32_t lim)
{
  uint32_t v = *s, n = v & 65535, p = v >> 16;
  if (bit) p += ((65535 - p) * (uint32_t)m->rec[n]) >> 16;
  else p -= (p * (uint32_t)m->rec[n]) >> 16;
  if (n < lim) n++;
  *s = p << 16 | n;
}
/* ar_code, always in place (a call would put t6_bit's vectors away); p in 1..65535 */
static __attribute__((noinline)) void t6_shift(ArCore *a) { ar_shift(a); }
static T6_INL int32_t t6_ac(ArCore *a, int32_t bit, int32_t p)
{
  const uint32_t mid = a->x1 + (uint32_t)(((uint64_t)(a->x2 - a->x1) * (uint32_t)p) >> 16);
  if (!a->enc) bit = a->x <= mid;
  if (bit) a->x2 = mid;
  else a->x1 = mid + 1;
  if (!((a->x1 ^ a->x2) >> 24)) t6_shift(a);
  return bit;
}
/* a plain adaptive bit */
static inline int32_t t6_dir(T6Model *m, ArCore *a, int32_t bit, int32_t c, int32_t sh)
{
  uint16_t *p = m->dir + c;
  bit = t6_ac(a, bit, t6_cl(*p - 32768, 32768 - 24) + 32768);
  if (bit) *p = (uint16_t)(*p + ((65535 - *p) >> sh));
  else *p = (uint16_t)(*p - (*p >> sh));
  return bit;
}
static inline int32_t t6_dirs(T6Model *m, ArCore *a, int32_t v, int32_t nb, int32_t c,
                              int32_t sh) /* nb bits by a tree of them */
{
  int32_t i, k = 1;
  for (i = nb - 1; i >= 0; i--) k = k * 2 + t6_dir(m, a, (v >> i) & 1, c + k, sh);
  return k - (1 << nb);
}
static inline int32_t t6_apm(const uint16_t *t, int32_t s, int32_t c, intptr_t *ix)
{
  int32_t q = s + 2048, l = q >> 7, f = q & 127;
  intptr_t i = (intptr_t)c * 33 + l;
  *ix = i + (f >= 64);
  return (t[i] * (128 - f) + t[i + 1] * f) >> 7;
}
/* one mixed decision: st, its T6_NI inputs, those from T6_NC on set by the
   caller; ln, the tables' lines; node < 16; cs, the weight sets */
#if POA_SSE2
/* the four sets' sums, and 256; s0: the first eight inputs */
static inline __m128i t6_dots(__m128i s0, const int16_t *st, int16_t *const *w)
{
  __m128i d[4], a, b, c, e;
  const __m128i s1 = _mm_load_si128((const __m128i *)(st + 8)),
                s2 = _mm_load_si128((const __m128i *)(st + 16));
  int32_t i;
  for (i = 0; i < 4; i++) {
    const __m128i *q = (const __m128i *)w[i];
    d[i] = _mm_add_epi32(
        _mm_add_epi32(_mm_madd_epi16(s0, _mm_load_si128(q)), _mm_madd_epi16(s1, _mm_load_si128(q + 1))),
        _mm_madd_epi16(s2, _mm_load_si128(q + 2)));
  }
  a = _mm_unpacklo_epi32(d[0], d[1]);
  b = _mm_unpackhi_epi32(d[0], d[1]);
  c = _mm_unpacklo_epi32(d[2], d[3]);
  e = _mm_unpackhi_epi32(d[2], d[3]);
  a = _mm_add_epi32(a, b);
  c = _mm_add_epi32(c, e);
  a = _mm_srai_epi32(_mm_add_epi32(_mm_unpacklo_epi64(a, c), _mm_unpackhi_epi64(a, c)), 14);
  return _mm_max_epi16(_mm_min_epi16(_mm_packs_epi32(a, _mm_cvtsi32_si128(256)), _mm_set1_epi16(2047)),
                       _mm_set1_epi16(-2047));
}
static inline __m128i t6_step(__m128i w, __m128i x, __m128i e)
{ return _mm_adds_epi16(w, _mm_srai_epi16(_mm_adds_epi16(_mm_mulhi_epi16(x, e), _mm_set1_epi16(1)), 1)); }
#endif
static int32_t t6_bit(T6Model *m, ArCore *a, int32_t bit, int16_t *st, uint32_t *const *ln, int32_t node,
                      const int32_t *cs, int32_t cf)
{
  int32_t i, fs, pr, q;
  int16_t *wf = m->mf[cf], *w[4];
  intptr_t i1;
#if POA_SSE2
  /* the first eight inputs do not go through memory one by one: a load of them all would wait */
  __m128i s0 = _mm_setzero_si128(), nr = s0, cn, cp;
#define T6X(i)                                                                                               \
  {                                                                                                          \
    const uint32_t v_ = ln[i][node];                                                                         \
    s0 = _mm_insert_epi16(s0, m->st16[v_ >> 20], i);                                                         \
    nr = _mm_insert_epi16(nr, m->rec[v_ & 65535], i);                                                        \
  }
  T6X(0) T6X(1) T6X(2) T6X(3) T6X(4) T6X(5)
  { /* the six counters: their counts, their probabilities */
#define T6C(i) _mm_cvtsi32_si128((int32_t)ln[i][node])
    const __m128i a_ = _mm_unpacklo_epi64(_mm_unpacklo_epi32(T6C(0), T6C(1)),
                                          _mm_unpacklo_epi32(T6C(2), T6C(3))),
                  b_ = _mm_unpacklo_epi32(T6C(4), T6C(5));
    cp = _mm_packs_epi32(_mm_srai_epi32(a_, 16), _mm_srai_epi32(b_, 16));
    cn = _mm_packs_epi32(_mm_and_si128(a_, _mm_set1_epi32(65535)), _mm_and_si128(b_, _mm_set1_epi32(65535)));
  }
  s0 = _mm_srai_epi16(_mm_mullo_epi16(s0, _mm_min_epi16(cn, _mm_set1_epi16(4))), 2); /* less from the new */
  s0 = _mm_insert_epi16(s0, st[6], 6);
  s0 = _mm_insert_epi16(s0, st[7], 7);
#else
  for (i = 0; i < T6_NC; i++) {
    uint32_t v = ln[i][node], n = v & 65535;
    int32_t x = m->st16[v >> 20];
    st[i] = (int16_t)(n < 4 ? x * (int32_t)n >> 2 : x);
  }
#endif
  for (i = 0; i < 4; i++) w[i] = m->w[i] + (intptr_t)cs[i] * T6_NI;
#if POA_SSE2
  {
    const __m128i s = t6_dots(s0, st, w), f = _mm_load_si128((const __m128i *)wf);
    __m128i p, d = _mm_madd_epi16(s, f);
    d = _mm_add_epi32(d, _mm_shuffle_epi32(d, 0x4E));
    d = _mm_add_epi32(d, _mm_shuffle_epi32(d, 0xB1));
    fs = t6_cl(_mm_cvtsi128_si32(d) >> 14, 2047);
    pr = T6SQ(fs);
    p = _mm_add_epi16(s, _mm_set1_epi16(2048));
    p = _mm_insert_epi16(
        _mm_insert_epi16(_mm_insert_epi16(_mm_cvtsi32_si128(m->sq16[_mm_extract_epi16(p, 0)]),
                                          m->sq16[_mm_extract_epi16(p, 1)], 1),
                         m->sq16[_mm_extract_epi16(p, 2)], 2),
        m->sq16[_mm_extract_epi16(p, 3)], 3);
    q = (pr + t6_apm(m->ap, fs, cs[0], &i1)) >> 1;
    q = q < 32 ? 32 : q > 65504 ? 65504 : q;
    bit = t6_ac(a, bit, q);
    /* half the errors: (65535 or 0 - p) >> 1, signed */
    {
      const __m128i o = _mm_set1_epi16((int16_t)-bit), z = _mm_xor_si128(o, _mm_set1_epi16(-1));
      p = _mm_srli_epi16(_mm_xor_si128(p, o), 1);
      p = _mm_sub_epi16(_mm_xor_si128(p, z), z);
      cp = _mm_xor_si128(cp, o); /* t6_upd, six at once */
      cp = _mm_xor_si128(_mm_sub_epi16(cp, _mm_mulhi_epu16(cp, nr)), o);
      cn = _mm_min_epi16(_mm_add_epi16(cn, _mm_set1_epi16(1)), _mm_set1_epi16(250));
      nr = _mm_unpacklo_epi16(cn, cp);
      cn = _mm_unpackhi_epi16(cn, cp);
#define T6P(i, v, k) ln[i][node] = (uint32_t)_mm_cvtsi128_si32(k ? _mm_shuffle_epi32(v, k) : v);
      T6P(0, nr, 0) T6P(1, nr, 1) T6P(2, nr, 2) T6P(3, nr, 3) T6P(4, cn, 0) T6P(5, cn, 1)
    }
    d = _mm_mulhi_epi16(p, _mm_set1_epi16((int16_t)11520));
    if (_mm_movemask_epi8(
            _mm_cmpgt_epi16(_mm_max_epi16(p, _mm_sub_epi16(_mm_setzero_si128(), p)), _mm_set1_epi16(2000))) &
        255) {
      const __m128i x0 = _mm_slli_epi16(s0, 4),
                    x1 = _mm_slli_epi16(_mm_load_si128((const __m128i *)(st + 8)), 4),
                    x2 = _mm_slli_epi16(_mm_load_si128((const __m128i *)(st + 16)), 4);
      d = _mm_unpacklo_epi16(d, d);
#define T6TR(i, k)                                                                                           \
  {                                                                                                          \
    __m128i *v_ = (__m128i *)w[i];                                                                           \
    const __m128i e_ = _mm_shuffle_epi32(d, k);                                                              \
    _mm_store_si128(v_, t6_step(_mm_load_si128(v_), x0, e_));                                                \
    _mm_store_si128(v_ + 1, t6_step(_mm_load_si128(v_ + 1), x1, e_));                                        \
    _mm_store_si128(v_ + 2, t6_step(_mm_load_si128(v_ + 2), x2, e_));                                        \
  }
      T6TR(0, 0x00) T6TR(1, 0x55) T6TR(2, 0xAA) T6TR(3, 0xFF)
    }
    _mm_store_si128((__m128i *)wf, t6_step(f, _mm_slli_epi16(s, 1),
                                           _mm_set1_epi16((int16_t)((((bit ? 65535 : 0) - pr) >> 4) * 2))));
  }
#else
  {
    int16_t s[5];
    int32_t p[4], k, e, d = 0, big = 0;
    uint32_t u;
#define T6SAT(v) ((v) > 32767 ? 32767 : (v) < -32768 ? -32768 : (v))
#define T6STEP(w_, x_, e_)                                                                                   \
  {                                                                                                          \
    int32_t v_ = (w_) + ((((x_) * (e_) >> 16) + 1) >> 1);                                                    \
    (w_) = (int16_t)T6SAT(v_);                                                                               \
  }
    for (i = 0; i < 4; i++) {
      for (k = 0, u = 0; k < T6_NI; k++) u += (uint32_t)((int32_t)st[k] * w[i][k]);
      s[i] = (int16_t)t6_cl((int32_t)u >> 14, 2047);
    }
    s[4] = 256;
    for (i = 0; i < 5; i++) d += s[i] * wf[i];
    fs = t6_cl(d >> 14, 2047);
    pr = T6SQ(fs);
    q = (pr + t6_apm(m->ap, fs, cs[0], &i1)) >> 1;
    q = q < 32 ? 32 : q > 65504 ? 65504 : q;
    for (i = 0; i < 4; i++) p[i] = T6SQ(s[i]);
    bit = t6_ac(a, bit, q);
    for (i = 0; i < 4; i++) {
      p[i] = bit ? (65535 - p[i]) >> 1 : -(p[i] >> 1);
      big |= iabs(p[i]) > 2000;
    }
    if (big)
      for (i = 0; i < 4; i++) {
        e = p[i] * 11520 >> 16;
        for (k = 0; k < T6_NI; k++) T6STEP(w[i][k], st[k] * 16, e)
      }
    e = (((bit ? 65535 : 0) - pr) >> 4) * 2;
    for (i = 0; i < 5; i++) T6STEP(wf[i], s[i] * 2, e)
  }
#endif
  m->ap[i1] = (uint16_t)(m->ap[i1] + (((bit ? 65535 : 0) - m->ap[i1]) >> 6));
#if !POA_SSE2
  for (i = 0; i < T6_NC; i++) t6_upd(m, &ln[i][node], bit, (uint32_t)250);
#endif
  return bit;
}
#ifdef POA_AVX2
#define T6_AVX __attribute__((target("avx2")))
/* a decision's inputs that the caller sets: lanes 6 and 7 of the first eight, the other sixteen as they are and
   for the weights' learning */
typedef struct {
  __m128i a;
  __m256i s, t;
} T6In;
/* x * 16, 16 bits, less its last factor of 4: the rest of the product's shift is vpmulhrsw's */
#define T6_X4(x) _mm256_srai_epi16(_mm256_slli_epi16(x, 4), 2)
#define T6_2D(a, b) _mm_insert_epi32(_mm_cvtsi32_si128((int)(a)), (int)(b), 1)
#define T6_4D(a, b, c, d) _mm_unpacklo_epi64(T6_2D(a, b), T6_2D(c, d))
#define T6_YMM(a, b) _mm256_inserti128_si256(_mm256_castsi128_si256(a), b, 1)
/* t6_bit's numbers in two halves: the counters and the four sets' sums, which decisions of other nodes and
   other sets do not change, so that the next one's can be on their way while a bit is coded; then the rest */
typedef struct {
  __m256i v, n; /* the six counters; how many times each was seen */
  __m128i s0, s; /* the first eight inputs; the sums, and 256 */
} T6Sum;
static T6_INL T6_AVX void t6_sum_a2(const T6Model *m, T6Sum *o, const T6In *in, uint32_t *const *ln,
                                    int32_t node, const int32_t *cs)
{
  const uint32_t *const c0 = ln[0] + node, *const c1 = ln[1] + node, *const c2 = ln[2] + node,
                  *const c3 = ln[3] + node, *const c4 = ln[4] + node, *const c5 = ln[5] + node;
  const int16_t *const w0 = m->w[0] + (intptr_t)cs[0] * T6_NI, *const w1 = m->w[1] + (intptr_t)cs[1] * T6_NI,
                 *const w2 = m->w[2] + (intptr_t)cs[2] * T6_NI, *const w3 = m->w[3] + (intptr_t)cs[3] * T6_NI;
  const __m256i v = T6_YMM(T6_4D(*c0, *c1, *c2, *c3), T6_2D(*c4, *c5)),
                n = _mm256_and_si256(v, _mm256_set1_epi32(65535));
  __m256i y0, y1, y2, y3;
  __m128i s0, s;
#define T6_ST(c) m->st16[*(c) >> 20]
#define T6_2W(a, b) _mm_insert_epi16(_mm_cvtsi32_si128((uint16_t)(a)), b, 1)
  s0 = _mm_unpacklo_epi64(_mm_unpacklo_epi32(T6_2W(T6_ST(c0), T6_ST(c1)), T6_2W(T6_ST(c2), T6_ST(c3))),
                          T6_2W(T6_ST(c4), T6_ST(c5)));
  s = _mm_packs_epi32(_mm256_castsi256_si128(n), _mm256_extracti128_si256(n, 1));
  s0 = _mm_srai_epi16(_mm_mullo_epi16(s0, _mm_min_epi16(s, _mm_set1_epi16(4))), 2); /* less from the new */
  s0 = _mm_blend_epi16(s0, in->a, 0xC0);
#define T6_D(w)                                                                                              \
  _mm256_add_epi32(_mm256_madd_epi16(in->s, _mm256_loadu_si256((const __m256i *)((w) + 8))),                 \
                   _mm256_zextsi128_si256(_mm_madd_epi16(s0, *(const __m128i *)(w))))
  y0 = T6_D(w0);
  y1 = T6_D(w1);
  y2 = T6_D(w2);
  y3 = T6_D(w3);
#undef T6_D
  y0 = _mm256_hadd_epi32(_mm256_hadd_epi32(y0, y1), _mm256_hadd_epi32(y2, y3));
  s = _mm_srai_epi32(_mm_add_epi32(_mm256_castsi256_si128(y0), _mm256_extracti128_si256(y0, 1)), 14);
  s = _mm_max_epi16(_mm_min_epi16(_mm_packs_epi32(s, _mm_cvtsi32_si128(256)), _mm_set1_epi16(2047)),
                    _mm_set1_epi16(-2047));
  o->v = v;
  o->n = n;
  o->s0 = s0;
  o->s = s;
}
static T6_INL T6_AVX int32_t t6_end_a2(T6Model *m, ArCore *a, int32_t bit, const T6Sum *u, const T6In *in,
                                      uint32_t *const *ln, int32_t node, const int32_t *cs, int32_t cf)
{
  uint32_t *const c0 = ln[0] + node, *const c1 = ln[1] + node, *const c2 = ln[2] + node,
                  *const c3 = ln[3] + node, *const c4 = ln[4] + node, *const c5 = ln[5] + node;
  __m128i *const wf = (__m128i *)m->mf[cf];
  int16_t *const w0 = m->w[0] + (intptr_t)cs[0] * T6_NI, *const w1 = m->w[1] + (intptr_t)cs[1] * T6_NI,
                 *const w2 = m->w[2] + (intptr_t)cs[2] * T6_NI, *const w3 = m->w[3] + (intptr_t)cs[3] * T6_NI;
  const __m256i v = u->v, n = u->n;
  const __m128i s0 = u->s0, s = u->s;
  __m256i y0, r, o;
  __m128i p, d, f;
  int32_t fs, pr, q;
  intptr_t i1;
  f = *wf;
  d = _mm_madd_epi16(s, f);
  d = _mm_add_epi32(d, _mm_shuffle_epi32(d, 0x4E));
  d = _mm_add_epi32(d, _mm_shuffle_epi32(d, 0xB1));
  fs = t6_cl(_mm_cvtsi128_si32(d) >> 14, 2047);
  pr = T6SQ(fs);
  p = _mm_add_epi16(s, _mm_set1_epi16(2048));
  p = _mm_insert_epi16(_mm_insert_epi16(_mm_insert_epi16(_mm_cvtsi32_si128(m->sq16[_mm_extract_epi16(p, 0)]),
                                                         m->sq16[_mm_extract_epi16(p, 1)], 1),
                                        m->sq16[_mm_extract_epi16(p, 2)], 2),
                       m->sq16[_mm_extract_epi16(p, 3)], 3);
  q = (pr + t6_apm(m->ap, fs, cs[0], &i1)) >> 1;
  q = q < 32 ? 32 : q > 65504 ? 65504 : q;
  bit = t6_ac(a, bit, q);
  /* the counters: t6_upd, six at once. rec is 131072 / (2 n + 3), which a float holds well enough to be cut
     the same */
  r = _mm256_cvttps_epi32(_mm256_div_ps(
      _mm256_set1_ps(131072),
      _mm256_cvtepi32_ps(_mm256_add_epi32(_mm256_add_epi32(n, n), _mm256_set1_epi32(3)))));
  o = _mm256_set1_epi32((int32_t)((uint32_t)-bit << 16));
  y0 = _mm256_xor_si256(v, o);
  y0 = _mm256_xor_si256(_mm256_sub_epi16(y0, _mm256_mulhi_epu16(y0, _mm256_slli_epi32(r, 16))), o);
  y0 = _mm256_sub_epi32(y0, _mm256_cmpgt_epi32(_mm256_set1_epi32(250), n));
  d = _mm256_castsi256_si128(y0);
  *c0 = (uint32_t)_mm_cvtsi128_si32(d);
  *c1 = (uint32_t)_mm_extract_epi32(d, 1);
  *c2 = (uint32_t)_mm_extract_epi32(d, 2);
  *c3 = (uint32_t)_mm_extract_epi32(d, 3);
  d = _mm256_extracti128_si256(y0, 1);
  *c4 = (uint32_t)_mm_cvtsi128_si32(d);
  *c5 = (uint32_t)_mm_extract_epi32(d, 1);
  /* half the errors: (65535 or 0 - p) >> 1, signed */
  {
    const __m128i b = _mm_set1_epi16((int16_t)-bit), z = _mm_xor_si128(b, _mm_set1_epi16(-1));
    p = _mm_srli_epi16(_mm_xor_si128(p, b), 1);
    p = _mm_sub_epi16(_mm_xor_si128(p, z), z);
  }
  if (_mm_movemask_epi8(_mm_cmpgt_epi16(_mm_abs_epi16(p), _mm_set1_epi16(2000))) & 255) {
    const __m128i x0 = _mm_srai_epi16(_mm_slli_epi16(s0, 4), 2);
    d = _mm_mulhi_epi16(p, _mm_set1_epi16((int16_t)11520));
#define T6_L(w, k)                                                                                           \
  {                                                                                                          \
    const __m256i e_ = _mm256_broadcastw_epi16(_mm_srli_si128(d, 2 * (k)));                                  \
    __m256i *const u_ = (__m256i *)((w) + 8);                                                                \
    *(__m128i *)(w) = _mm_adds_epi16(*(__m128i *)(w), _mm_mulhrs_epi16(x0, _mm256_castsi256_si128(e_)));     \
    _mm256_storeu_si256(u_, _mm256_adds_epi16(_mm256_loadu_si256(u_), _mm256_mulhrs_epi16(in->t, e_)));      \
  }
    T6_L(w0, 0) T6_L(w1, 1) T6_L(w2, 2) T6_L(w3, 3)
#undef T6_L
  }
  *wf = _mm_adds_epi16(f, _mm_mulhrs_epi16(s, _mm_set1_epi16((int16_t)(((-bit & 65535) - pr) >> 4))));
  m->ap[i1] = (uint16_t)(m->ap[i1] + (((-bit & 65535) - m->ap[i1]) >> 6));
  return bit;
}
/* the same, called with the inputs in memory */
static T6_AVX int32_t t6_bitm_a2(T6Model *m, ArCore *a, int32_t bit, const int16_t *st, uint32_t *const *ln,
                                 int32_t node, const int32_t *cs, int32_t cf)
{
  T6In in;
  T6Sum u;
  in.a = _mm_load_si128((const __m128i *)st);
  in.s = _mm256_loadu_si256((const __m256i *)(st + 8));
  in.t = T6_X4(in.s);
  t6_sum_a2(m, &u, &in, ln, node, cs);
  return t6_end_a2(m, a, bit, &u, &in, ln, node, cs, cf);
}
#define T6_BEST(f) (poa_avx2 ? f##_a2 : f)
#define T6_BITM(...) (poa_avx2 ? t6_bitm_a2(__VA_ARGS__) : t6_bit(__VA_ARGS__))
#else
#define T6_BEST(f) f
#define T6_BITM t6_bit
#endif
static inline uint32_t *t6_line(T6Model *m, int32_t i, uint32_t a, uint32_t b)
{
  uint32_t *p = m->tb[i] + ((uintptr_t)(h8(a, b) >> (32 - m->bits)) << 3);
  __builtin_prefetch(p, 1);
  return p;
}
static const uint8_t T6_ML[36] = {0, 1, 2, 3, 4, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7, 7, 7, 7,
                                  7, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 9};
static const uint8_t T6_MD[129] = {/* t6_ml of what is above 0, from -64 */
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 1, 2, 3, 4, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7, 7, 7, 7, 7, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,
    8, 8, 8, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9,
    9};
static inline int32_t t6_ml(int32_t x) { return T6_ML[x > 35 ? 35 : x]; } /* 0..9, of 0 and up */

/* values: 1..6, then 7-8, 9-12, 13-20, 21-36, 37-68, 69-580 */
static const uint16_t T6_VB[13] = {1, 2, 3, 4, 5, 6, 7, 9, 13, 21, 37, 69, 581};
static const uint8_t T6_VX[12] = {0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 9};

#include "poath6c.h"

/* ---- for poath6.pas: head, a block of th6_head() bytes, holds the T6;
   mem, a zeroed one aligned to 64 of the bytes poa_t6_setup gives ---- */
int64_t poa_t6_head(void) { return (int64_t)sizeof(T6) + 32768 + 64; }
int64_t poa_t6_setup(uint8_t *head, const uint8_t *id, int32_t idn, const uint8_t *su, int32_t sun,
                     int32_t bits)
{
  T6 *t = (T6 *)head;
  poa_cpu();
  if (!th6_ident(t, id, idn) || !th6_setup(t, su, sun, head + sizeof(T6))) return 0;
  return ((th6_layout(t, 0) + 63) & ~(int64_t)63) + th6_model_size(t, bits);
}
void poa_t6_start(uint8_t *head, uint8_t *mem, int32_t bits)
{
  T6 *t = (T6 *)head;
  const int64_t n = (th6_layout(t, mem) + 63) & ~(int64_t)63;
  th6_model_init(t, mem + n, bits);
}
/* the most bytes the frame read can take coded: 24 decisions of 11.5 bits
   at most for a value, one for each step of a run, the block's and the
   macro block's own */
static int64_t t6_room(const T6 *t)
{
  return 65536 + (int64_t)t->nsbs * 4 + (int64_t)t->nfrags * 6 + (int64_t)t->nmbs * 264 +
         (int64_t)t->ncoded * 96 + (int64_t)t->ntok * 36;
}
/* reads a frame and writes it back into out; not 0: it is the same, and
   poa_t6_code needs that many bytes for it */
int32_t poa_t6_check(uint8_t *head, const uint8_t *p, int32_t len, uint8_t *out, int32_t cap)
{
  T6 *t = (T6 *)head;
  int32_t i, u;
  if (!th6_parse(t, p, len)) return 0;
  u = t->used;
  if (!th6_write(t, out, cap) || t->used != u) return 0;
  for (i = 0; i < u; i++)
    if (out[i] != (i < len ? p[i] : 0)) return 0;
  {
    const int64_t n = t6_room(t);
    return n > T6_MAXROOM ? 0 : (int32_t)n;
  }
}
/* the frame poa_t6_check read, coded; or one decoded and written to out:
   the bytes it takes, -1 when it is damaged */
int32_t poa_t6_code(uint8_t *head, ArCore *a, uint8_t *out, int32_t cap)
{
  T6 *t = (T6 *)head;
  th6_code(t, a);
  if (a->bad) return -1;
  if (!a->enc && !th6_write(t, out, cap)) return -1;
  return t->used;
}
