/* Format 6's Opus frames, 1 of 2: the model's memory, and the spectrum of a CELT frame rebuilt in integers
   from its symbols (the bands' energies and shapes as libopus has them, near enough), so that the next
   symbols are predicted from what was heard and not from the symbols before. */
#define O6_N 960 /* bins of a channel, with room */
#define O6_H 2
#define O6_C5 5 /* tables and inputs of the symbols with numbers of their own */
#define O6_N5 16
#define O6_C9 8 /* of the rest */
#define O6_N9 24
#define O6_TB 18 /* log2 of a table's counters */
#define O6_NP 24 /* the pulses' inputs and weight sets */
#define O6_WORTH 1400 /* 1/65536 of a decision, a pulse */
#define O6_SR 40 /* the signs' weights' rate */
#define O6_SP 1408
#define O6_VK 130
typedef struct {
  int32_t lm, cc, start, end, transient, spread, intra, frames, ps_, po_;
  int32_t e[2][21]; /* band energies, log2, Q10 (this frame) */
  int32_t eprev[2]; /* the coarse predictor */
  int32_t bandn[2][21];
  int32_t x[2][176]; /* the band in hand: X (mid, left), Y (side, right); Q14 */
  int32_t u[2][176]; /* its magnitudes, with a guess for what is not coded */
  int32_t have, hs;
  /* history: [age][channel][bin], normalised, and the energies */
  int32_t he[O6_H][2][21], hlm[O6_H], htr[O6_H];
  int32_t cx[2][O6_N], cu[2][O6_N];
  /* running shapes, normalised, Q14: left, right, mid, side; the last frame and slower */
  int32_t s1[4][O6_N], s2[4][O6_N];
  int32_t pn[3][2][176 + 16]; /* the predictions in coding order: last, slow, the other half */
  int32_t pn0[3][2][176 + 16];
  int32_t cr[2][O6_N], cn[2][O6_N]; /* running products left x right, mid x side, and of their magnitudes */
  int32_t pc[176 + 16], xc[2][176]; /* the correlation expected (Q8), coding order; x in coding order */
  int32_t ms, o_, ch;
  int32_t other[2], uc[2][176]; /* uc: u in coding order, kept for the other half */
} O6X;
typedef struct {
  int32_t lth[2][21][32]; /* the last angle of each split (Q14; -1 none) */
  int32_t lths[2][21][32]; /* slower */
  int32_t lst[21], lsts[21]; /* the last stereo angle of each band */
  int32_t stcur; /* the stereo angle of the band below, this frame, less its prediction */
  int32_t kind, node, slot, pred[6];
  int32_t es[2][21]; /* energies, slow */
  int32_t vol[2][21]; /* how much they move from frame to frame; slow */
  int32_t more[4];
  int32_t boost[21], pboost[21];
  int32_t lab, lde; /* the Laplace pdf in hand */
} O6S;
typedef struct {
  int32_t *y;
  int32_t band, depth, n, k; /* pulses */
  int32_t el, info, nb, kind, param, prev, last, fl16, val; /* a symbol */
  uint32_t range;
  const uint8_t *icdf;
} O6Sym;
typedef struct O6M {
  int16_t st16[4096], lgt[4096];
  uint16_t sq16[4096];
  int32_t rec[256], rt9[256]; /* rates: counters, mixers */
  int16_t rtp[256], ang[1025], lg32[257], lg64[O6_VK + 1]; /* o6_lg of 32 k, 64 k */
  int16_t pri[2][177 * O6_VK]; /* the pulses' prior: none here; no more here */
  uint32_t t[O6_C9][1 << O6_TB] V6_AL;
  int16_t w5[2][1024 * O6_N5] V6_AL, w9[2][4096 * O6_N9] V6_AL;
  uint16_t a9[33 * 4096];
  uint8_t c5[2][1024], c9[2][4096], cp[2][O6_SP];
  int16_t wp[2][O6_SP * O6_NP] V6_AL, sw[80 * 8] V6_AL;
  uint16_t ap[33 * 1024];
  uint32_t tp[4 * 2 * 800], sg[2][8192], sksg[64];
  int16_t shp[4][17][32]; /* the shell splits' original pdf, by node */
  uint8_t sho[4][17];
  int32_t dyn[21];
  /* what repeats: the last vector of each place, the last angles and fine bits, exact */
  int16_t ly[2][808], lthx[2][21][32], lstx[21], lfx[2][21];
  uint8_t ln[2][808];
  int32_t hit; /* how much of late was as the last time, 0..255 */
  int32_t hf; /* the low fine bits, foreseen: 0..255 */
  /* the inputs for what comes again (tq): what they take off the error, a pulse; vectors left with them, and
     until they are tried again */
  int32_t gain, on, off;
  uint32_t thq[2][1 << O6_TB]; /* the angles, by the last ones as they were */
  int32_t thl; /* the frame's last */
  uint16_t seen[1 << 16]; /* the bands lately coded, hashed: one that comes again... */
  int32_t sn; /* ...raises this, and turns the exact contexts on */
  uint32_t sq[1 << O6_TB]; /* the signs, by the bands as they were */
  uint32_t rd[2][8 * 16]; /* how often the exact contexts are right, signs and pulses: by count and run */
  int32_t rn[2]; /* right in a row */
  uint32_t spl[1616], spv[202 * 27]; /* the signs by place, and by the ones before */
  uint32_t fb[4096], tq[3][1 << O6_TB];
  uint32_t rp[8 * 4 * 8], rs[8 * 4 * 4];
  O6S s;
  O6X x;
} O6M;
#define O6SQ(s) M->sq16[(s) + 2048]
V6_INL int32_t o6_min(int32_t a, int32_t b) { return a < b ? a : b; }
V6_INL int32_t o6_lg(const O6M *M, int32_t x) /* 64 * log2(1 + x) */
{
  uint32_t v, l;
  if (x < 4096) return M->lgt[x];
  v = (uint32_t)x + 1;
  l = 31 - (uint32_t)__builtin_clz(v);
  return (int32_t)(l * 64 + ((v >> (l - 6)) & 63));
}
/* a counter: probability (16 bits), times seen (16); not a branch on the bit nor on the first time */
V6_INL void o6_upd(const O6M *M, uint32_t *s, int32_t bit, uint32_t p0, uint32_t lim)
{
  const uint32_t n = *s & 65535, v = n ? *s : p0 << 16, up = 0 - (uint32_t)(bit != 0),
                 d = ((v >> 16) ^ (up & 65535)) * (uint32_t)M->rec[n] & 0xFFFF0000u;
  *s = v - ((d ^ up) - up) + (n < lim);
}

static const int16_t o6_eb[22] = {0,  1,  2,  3,  4,  5,  6,  7,  8,  10, 12,
                                  14, 16, 20, 24, 28, 34, 40, 48, 60, 78, 100};
static const uint8_t o6_mean[21] = {103, 100, 92, 85, 81, 77, 72, 70, 78, 75, 73,
                                    71,  78,  74, 69, 72, 70, 74, 76, 71, 60};
static const int32_t o6_pc[4] = {29440, 26112, 21248, 16384}, o6_bc[4] = {30147, 22282, 12124, 6554};
static const uint16_t o6_e2[33] = {32768, 33486, 34219, 34968, 35734, 36516, 37316, 38133, 38968,
                                   39821, 40693, 41584, 42495, 43425, 44376, 45348, 46341, 47356,
                                   48393, 49452, 50535, 51642, 52773, 53928, 55109, 56316, 57549,
                                   58809, 60097, 61413, 62757, 64132, 65535};
/* v * 2^(e / 1024) */
static inline int32_t o6_scale(int32_t v, int32_t e)
{
  int32_t i = e >> 10, f = e & 1023,
          m = o6_e2[f >> 5] + (((o6_e2[(f >> 5) + 1] - o6_e2[f >> 5]) * (f & 31)) >> 5);
  int64_t r = (int64_t)v * m;
  i = i > 12 ? 12 : i < -24 ? -24 : i;
  r >>= 15 - (i > 0 ? 0 : i);
  if (i > 0) r <<= i;
  return r > (1 << 28) ? 1 << 28 : r < -(1 << 28) ? -(1 << 28) : (int32_t)r;
}
static inline uint32_t o6_sqrt(uint64_t v)
{
  uint64_t r = 0, b;
  if (!v) return 0;
  b = (uint64_t)1 << ((63 - __builtin_clzll(v)) & ~1);
  while (b) { /* no branch on the bits: nothing foresees them */
    const uint64_t t = r + b, m = 0 - (uint64_t)(v >= t);
    v -= t & m;
    r = (r >> 1) + (b & m);
    b >>= 2;
  }
  return (uint32_t)r;
}
static int32_t o6_cos(int32_t x) /* quarter turn in Q14 -> Q15 */
{
#define FM(a, b) ((16384 + (int32_t)(int16_t)(a) * (int16_t)(b)) >> 15)
  int32_t x2 = (4096 + x * x) >> 13;
  if (x <= 0) return 32767;
  if (x >= 16384) return 0;
  return 1 + (32767 - x2) + FM(x2, -7651 + FM(x2, 8277 + FM(-626, x2)));
#undef FM
}
static void o6_haar(int32_t *x, int32_t n0, int32_t stride)
{
  int32_t i, j;
  n0 >>= 1;
  for (i = 0; i < stride; i++)
    for (j = 0; j < n0; j++) {
      int32_t *a = x + stride * 2 * j + i, *b = a + stride;
      int64_t p = *a, q = *b;
      *a = (int32_t)((p + q) * 23170 >> 15);
      *b = (int32_t)((p - q) * 23170 >> 15);
    }
}
/* the same for magnitudes: both take the rms */
static void o6_haarm(int32_t *x, int32_t n0, int32_t stride)
{
  int32_t i, j;
  n0 >>= 1;
  for (i = 0; i < stride; i++)
    for (j = 0; j < n0; j++) {
      int32_t *a = x + stride * 2 * j + i, *b = a + stride, m = (*a + *b + 1) >> 1;
      *a = *b = m;
    }
}
static const uint8_t o6_ord[30] = {1, 0, 3, 0,  2, 1,  7, 0,  4, 3, 6, 1,  5, 2,  15,
                                   0, 8, 7, 12, 3, 11, 4, 14, 1, 9, 6, 13, 2, 10, 5};
static void o6_deint(int32_t *x, int32_t n0, int32_t stride, int32_t had, int32_t back)
{
  int32_t t[176], i, j, n = n0 * stride;
  const uint8_t *o = o6_ord + stride - 2;
  for (i = 0; i < stride; i++) {
    int32_t k = had ? o[i] : i;
    for (j = 0; j < n0; j++)
      if (back) t[j * stride + i] = x[k * n0 + j];
      else t[k * n0 + j] = x[j * stride + i];
  }
  v6_copy(x, t, sizeof(int32_t) * (size_t)n);
}
/* the products fit: a leaf's |x| is at most 2^14, its norm too, and turning keeps it */
static void o6_rot1(int32_t *x, int32_t len, int32_t stride, int32_t c, int32_t s)
{
  int32_t i, a, b;
#define RC (c * a - s * b + 16384) >> 15
#define RS (c * b + s * a + 16384) >> 15
  if (stride == 1) { /* each step takes what the one before gave: in a register */
    if (len < 2) return;
    a = x[0];
    for (i = 0; i < len - 1; i++) {
      b = x[i + 1];
      x[i] = RC;
      a = RS;
    }
    x[len - 1] = a;
    b = x[len - 2];
    for (i = len - 3; i >= 0; i--) {
      a = x[i];
      x[i + 1] = RS;
      b = RC;
    }
    x[0] = b;
    return;
  }
  for (i = 0; i < len - stride; i++) {
    a = x[i];
    b = x[i + stride];
    x[i + stride] = RS;
    x[i] = RC;
  }
  for (i = len - 2 * stride - 1; i >= 0; i--) {
    a = x[i];
    b = x[i + stride];
    x[i + stride] = RS;
    x[i] = RC;
  }
#undef RC
#undef RS
}
static void o6_rot(int32_t *x, int32_t len, int32_t dir, int32_t stride, int32_t k, int32_t spread)
{
  static const uint8_t sf[3] = {15, 10, 5};
  int32_t g, th, c, s, st2 = 0, i;
  if (2 * k >= len || !spread) return;
  g = (len << 15) / (len + sf[spread - 1] * k);
  th = (int32_t)(((int64_t)g * g >> 15) >> 2); /* theta = g^2 / 2 of a quarter turn: Q14 */
  c = o6_cos(th);
  s = o6_cos(16384 - th);
  if (len >= 8 * stride) {
    st2 = 1;
    while ((st2 * st2 + st2) * stride + (stride >> 2) < len) st2++;
  }
  len /= stride;
  for (i = 0; i < stride; i++) {
    if (dir < 0) {
      if (st2) o6_rot1(x + i * len, len, st2, s, c);
      o6_rot1(x + i * len, len, 1, c, s);
    } else {
      o6_rot1(x + i * len, len, 1, c, -s);
      if (st2) o6_rot1(x + i * len, len, st2, s, -c);
    }
  }
}
static void o6_age(O6M *M) /* the frame is done: it becomes history */
{
  int32_t c;
  v6_copy(M->x.he[1], M->x.he[0], sizeof M->x.he[0]);
  M->x.hlm[1] = M->x.hlm[0];
  M->x.htr[1] = M->x.htr[0];
  if (M->x.cc == 1) {
    v6_copy(M->x.cx[1], M->x.cx[0], sizeof M->x.cx[0]);
    v6_copy(M->x.cu[1], M->x.cu[0], sizeof M->x.cu[0]);
    v6_copy(M->x.e[1], M->x.e[0], sizeof M->x.e[0]);
  }
  v6_copy(M->x.he[0], M->x.e, sizeof M->x.e);
  M->x.hlm[0] = M->x.lm;
  M->x.htr[0] = M->x.transient;
  {
    int32_t j, fz = 3, n = 100 << M->x.lm;
    if (M->x.hlm[1] != M->x.lm) v6_zero(M->x.s2, sizeof M->x.s2);
    if (M->x.hlm[1] != M->x.lm) fz = 0;
    for (c = 0; c < (M->x.cc == 2 ? 4 : 1); c++) {
      int32_t *restrict s1 = M->x.s1[c], *restrict s2 = M->x.s2[c];
      const int32_t *restrict l = M->x.cx[0], *restrict r = M->x.cx[1], *restrict ul = M->x.cu[0],
                              *restrict ur = M->x.cu[1];
      const int32_t kz = M->x.hlm[1] != M->x.lm ? 0 : -1;
      if (c < 2)
        for (j = 0; j < n; j++) s1[j] = M->x.cu[c][j] + ((kz & (s1[j] - M->x.cu[c][j])) >> 3);
      else
        for (j = 0; j < n; j++) {
          int32_t d = c == 2 ? l[j] + r[j] : r[j] - l[j], f = (ul[j] + ur[j]) >> 3;
          d = (d < 0 ? -d : d) * 23170 >> 15;
          d = d < f ? f : d;
          s1[j] = d + ((kz & (s1[j] - d)) >> 3);
        }
      for (j = 0; j < n; j++) s2[j] += ((s1[j] << 4) - s2[j]) >> fz;
    }
    if (M->x.cc == 2) {
      const int32_t *restrict l = M->x.cx[0], *restrict r = M->x.cx[1];
      for (j = 0; j < n; j++) {
        int32_t a = l[j] * r[j] >> 10, b = (r[j] * r[j] - l[j] * l[j]) >> 11;
        M->x.cr[0][j] += (a - M->x.cr[0][j]) >> fz;
        M->x.cr[1][j] += (b - M->x.cr[1][j]) >> fz;
        M->x.cn[0][j] += ((a < 0 ? -a : a) - M->x.cn[0][j]) >> fz;
        M->x.cn[1][j] += ((b < 0 ? -b : b) - M->x.cn[1][j]) >> fz;
      }
    } else {
      v6_copy(M->x.s1[1], M->x.s1[0], sizeof M->x.s1[0]);
      v6_copy(M->x.s2[1], M->x.s2[0], sizeof M->x.s2[0]);
    }
  }
  M->x.frames++;
}
void poa_o6x_frame(O6M *M, int32_t lm, int32_t cc, int32_t start, int32_t end, int32_t transient,
                   int32_t intra)
{
  M->x.lm = lm;
  M->x.cc = cc;
  M->x.start = start;
  M->x.end = end;
  M->x.transient = transient;
  M->x.intra = intra;
  v6_zero(M->x.cx, sizeof M->x.cx);
  v6_zero(M->x.cu, sizeof M->x.cu);
  M->x.eprev[0] = M->x.eprev[1] = 0;
}
void poa_o6x_spread(O6M *M, int32_t s) { M->x.spread = s; }
void poa_o6x_silence(O6M *M)
{
  int32_t c, i;
  for (c = 0; c < 2; c++)
    for (i = 0; i < 21; i++) M->x.e[c][i] = -28 * 1024;
}
void poa_o6x_coarse(O6M *M, int32_t b, int32_t c, int32_t q)
{
  int32_t old = M->x.e[c][b] < -9 * 1024 ? -9 * 1024 : M->x.e[c][b], co = M->x.intra ? 0 : o6_pc[M->x.lm],
          be = M->x.intra ? 4915 : o6_bc[M->x.lm];
  if (q > 40) q = 40;
  if (q < -40) q = -40;
  M->x.e[c][b] = v6_clp((co * old >> 15) + M->x.eprev[c] + q * 1024, -28 * 1024, 40 * 1024);
  M->x.eprev[c] = v6_clp(M->x.eprev[c] + q * 1024 - (be * q >> 5), -64 * 1024, 64 * 1024);
}
void poa_o6x_fine(O6M *M, int32_t b, int32_t c, int32_t q, int32_t bits)
{ M->x.e[c][b] += ((2 * q + 1) << 9 >> bits) - 512; }
void poa_o6x_final(O6M *M, int32_t b, int32_t c, int32_t q, int32_t bits)
{ M->x.e[c][b] += (2 * q - 1) * 512 >> (bits + 1); }
/* a leaf: n coefficients at off of slot s, the pulses y (null: none) */
void poa_o6x_leaf(O6M *M, int32_t s, int32_t off, int32_t n, int32_t k, int32_t bb, int32_t gain,
                  const int32_t *y)
{
  int32_t *restrict x = M->x.x[s] + off, *restrict u = M->x.u[s] + off, i, g, r;
  if (!y) {
    g = (gain << 14) / (int32_t)(o6_sqrt((uint64_t)n << 16) << 7);
    for (i = 0; i < n; i++) {
      x[i] = 0;
      u[i] = g * 3 >> 2;
    }
    return;
  }
  for (i = r = 0; i < n; i++) r += y[i] * y[i];
  g = (gain << 14) / (int32_t)o6_sqrt((uint64_t)r << 14);
  /* |y| * g is at most 2^22: |y| is no more than the root of r */
  for (i = 0; i < n; i++) {
    const int32_t v = (y[i] * g + 128) >> 8, z = y[i] ? 0 : -1;
    x[i] = v;
    u[i] = (v6_iab(v) & ~z) | ((g * 5 >> 12) & z);
  }
  o6_rot(x, n, -1, bb, k, M->x.spread);
}
/* a[i] / b[i], b at least 1. As doubles it is exact: the quotient is never nearer a whole number, from below,
   than 1 / b */
static void o6_div(int32_t *restrict d, const int32_t *restrict a, const int32_t *restrict b, int32_t n)
{
  int32_t i = 0;
#if POA_SSE2
  for (; i + 1 < n; i += 2)
    _mm_storel_epi64((__m128i *)(d + i),
                     _mm_cvttpd_epi32(_mm_div_pd(_mm_cvtepi32_pd(_mm_loadl_epi64((const __m128i *)(a + i))),
                                                 _mm_cvtepi32_pd(_mm_loadl_epi64((const __m128i *)(b + i))))));
#endif
  for (; i < n; i++) d[i] = a[i] / b[i];
}
/* before a band's partitions: the predictions of slot s in coding order */
void poa_o6x_fwd(O6M *M, int32_t s, int32_t n, int32_t bb0, int32_t rec, int32_t td)
{
  int32_t k, t;
  for (t = 0; t < 3; t++) {
    int32_t b = bb0, nb = n / bb0, *m = M->x.pn[t][s] + 8;
    if (t == 2) {
      if (!M->x.other[s]) continue;
      v6_copy(m, M->x.uc[!s], sizeof(int32_t) * (size_t)n);
      continue;
    }
    v6_copy(m, M->x.pn0[t][s] + 8, sizeof(int32_t) * (size_t)n);
    for (k = 0; k < rec; k++) o6_haarm(m, n >> k, 1 << k);
    b >>= rec;
    nb <<= rec;
    for (k = 0; k < td; k++) {
      o6_haarm(m, nb, b);
      b <<= 1;
      nb >>= 1;
    }
    if (b > 1) o6_deint(m, nb >> rec, b << rec, bb0 == 1, 0);
  }
  if (M->x.other[s]) {
    int32_t b = bb0, nb = n / bb0, *m = M->x.pc + 8, o = M->x.o_, i;
    const int32_t *restrict cr = M->x.cr[M->x.ms] + o, *restrict cn = M->x.cn[M->x.ms] + o;
    int32_t nu[176], de[176]; /* each place and half the ones beside it; at most 2^21 */
    if (M->x.have) {
      for (i = 0; i < n; i++) {
        nu[i] = 2 * cr[i] * 256;
        de[i] = 2 * cn[i] + 8;
      }
      for (i = 1; i < n; i++) {
        nu[i] += cr[i - 1] * 256;
        de[i] += cn[i - 1];
      }
      for (i = 0; i + 1 < n; i++) {
        nu[i] += cr[i + 1] * 256;
        de[i] += cn[i + 1];
      }
      o6_div(m, nu, de, n);
    } else
      for (i = 0; i < n; i++) m[i] = 0;
    for (k = 0; k < rec; k++) o6_haarm(m, n >> k, 1 << k);
    b >>= rec;
    nb <<= rec;
    for (k = 0; k < td; k++) {
      o6_haarm(m, nb, b);
      b <<= 1;
      nb >>= 1;
    }
    if (b > 1) o6_deint(m, nb >> rec, b << rec, bb0 == 1, 0);
  }
}
void poa_o6x_inv(O6M *M, int32_t s, int32_t n, int32_t bb0, int32_t bb, int32_t rec, int32_t td)
{
  int32_t k, b = bb, nb = n / bb, *x = M->x.x[s], *u = M->x.u[s];
  v6_copy(M->x.uc[s], u, sizeof(int32_t) * (size_t)n);
  v6_copy(M->x.xc[s], x, sizeof(int32_t) * (size_t)n);
  M->x.other[!s] = 1;
  if (b > 1) {
    o6_deint(x, nb >> rec, b << rec, bb0 == 1, 1);
    o6_deint(u, nb >> rec, b << rec, bb0 == 1, 1);
  }
  for (k = 0; k < td; k++) {
    b >>= 1;
    nb <<= 1;
    o6_haar(x, nb, b);
    o6_haarm(u, nb, b);
  }
  for (k = 0; k < rec; k++) {
    o6_haar(x, n >> k, 1 << k);
    o6_haarm(u, n >> k, 1 << k);
  }
}
/* band b is coming: slot 0 is channel ch, or slots 0, 1 are mid, side */
void poa_o6x_band(O6M *M, int32_t b, int32_t ch, int32_t ms)
{
  int32_t o = o6_eb[b] << M->x.lm, n = (o6_eb[b + 1] - o6_eb[b]) << M->x.lm, i, s, t;
  M->x.have = M->x.hlm[0] == M->x.lm && M->x.frames;
  M->x.ms = ms;
  M->x.o_ = o;
  M->x.ch = ch;
  M->x.other[0] = 0;
  M->x.other[1] = 0;
  if (!ms && ch == 1) {
    M->x.other[0] = 1;
    v6_copy(M->x.uc[1], M->x.uc[0], sizeof M->x.uc[0]);
    v6_copy(M->x.xc[1], M->x.xc[0], sizeof M->x.xc[0]);
  }
  for (s = 0; s <= ms; s++)
    for (t = 0; t < 2; t++) {
      const int32_t *restrict h = (t ? M->x.s2 : M->x.s1)[ms ? 2 + s : ch] + o;
      int32_t *restrict d = M->x.pn0[t][s] + 8;
      if (!M->x.have) {
        for (i = 0; i < n; i++) d[i] = 1;
        continue;
      }
      /* the places beside, two on each side; past the ends, the last */
#define HH(k) h[v6_clp(k, 0, n - 1)]
#define D0(a, b, c, e, f) 8 * c + 4 * (b + e) + a + f + 1
#define D1(a, b, c, e, f) 8 * c + 2 * (b + e) + 1
#define DD(D, i0, i1)                                                                                        \
  for (i = i0; i < i1; i++) d[i] = D(HH(i - 2), HH(i - 1), h[i], HH(i + 1), HH(i + 2));
#define DS(D)                                                                                                \
  DD(D, 0, o6_min(n, 2))                                                                                     \
  for (i = 2; i < n - 2; i++) d[i] = D(h[i - 2], h[i - 1], h[i], h[i + 1], h[i + 2]);                        \
  DD(D, n > 4 ? n - 2 : 2, n)
      if (t) {
        DS(D1)
      } else {
        DS(D0)
      }
#undef HH
#undef D0
#undef D1
#undef DD
#undef DS
    }
}
/* mono or dual stereo: slot 0 is channel ch, done */
void poa_o6x_put(O6M *M, int32_t b, int32_t ch, int32_t sign0)
{
  int32_t o = o6_eb[b] << M->x.lm, n = (o6_eb[b + 1] - o6_eb[b]) << M->x.lm;
  if (n == 1) {
    M->x.x[0][0] = sign0 ? -16384 : 16384;
    M->x.u[0][0] = 16384;
  }
  v6_copy(M->x.cx[ch] + o, M->x.x[0], sizeof(int32_t) * (size_t)n);
  v6_copy(M->x.cu[ch] + o, M->x.u[0], sizeof(int32_t) * (size_t)n);
}
void poa_o6x_merge(O6M *M, int32_t b, int32_t mid, int32_t side, int32_t inv, int32_t itheta, int32_t sign)
{
  int32_t o = o6_eb[b] << M->x.lm, n = (o6_eb[b + 1] - o6_eb[b]) << M->x.lm, i, *x = M->x.x[0],
          *y = M->x.x[1];
  if (n == 2) {
    int32_t *x2 = itheta > 8192 ? y : x, *y2 = itheta > 8192 ? x : y, t;
    if (itheta > 8192) v6_copy(y, x, 8); /* it was coded in slot 0 */
    sign = 1 - 2 * sign;
    y2[0] = -sign * x2[1];
    y2[1] = sign * x2[0];
    for (i = 0; i < 2; i++) {
      x[i] = (int32_t)((int64_t)x[i] * mid >> 15);
      y[i] = (int32_t)((int64_t)y[i] * side >> 15);
      t = x[i];
      x[i] = t - y[i];
      y[i] = t + y[i];
    }
  } else {
    int64_t xp = 0, sd = 0, el, er;
    int32_t lg, rg;
    for (i = 0; i < n; i++) {
      x[i] = (int32_t)((int64_t)x[i] * mid >> 15);
      xp += (int64_t)x[i] * y[i];
      sd += (int64_t)y[i] * y[i] + (int64_t)x[i] * x[i];
    }
    el = sd - 2 * xp;
    er = sd + 2 * xp;
    if (el < 161061 || er < 161061)
      for (i = 0; i < n; i++) y[i] = x[i];
    else {
      lg = (1 << 28) / (int32_t)o6_sqrt((uint64_t)el);
      rg = (1 << 28) / (int32_t)o6_sqrt((uint64_t)er);
      for (i = 0; i < n; i++) {
        int64_t l = x[i] - y[i], r = x[i] + y[i];
        x[i] = (int32_t)(l * lg >> 14);
        y[i] = (int32_t)(r * rg >> 14);
      }
    }
  }
  if (inv)
    for (i = 0; i < n; i++) y[i] = -y[i];
  for (i = 0; i < n; i++) {
    M->x.cx[0][o + i] = x[i];
    M->x.cx[1][o + i] = y[i];
    /* what neither half coded: what the quantiser could have missed */
    M->x.cu[0][o + i] = v6_iab(x[i]);
    M->x.cu[1][o + i] = v6_iab(y[i]);
  }
}

void poa_o6x_at(O6M *M, int32_t s, int32_t off)
{
  M->x.ps_ = s;
  M->x.po_ = off;
}
