/* Format 6's Opus frames, 2 of 2: the symbols and the pulses, each a few decisions with the contexts and
   numbers that the rebuilt spectrum gives, and the calls (poaop6.pas). */
/* the groups of the first weights: theta, coarse, fine, boosts, the rest by element */
static int o6_grp(int s)
{
  return s < 48                        ? s
         : s >= 512 && s < 536         ? 48 + s - 512
         : s >= 720 && s < 736         ? 72 + s - 720
         : s >= 840 && s < 848         ? 88 + s - 840
         : s >= 880 && s < 900         ? 152 + s - 880
         : s >= 1024 && s < 1024 + 448 ? 96 + ((s - 1024) >> 3)
                                       : -1;
}
static inline int32_t o6_lg64(O6M *M, uint64_t v)
{
  int32_t s = 0;
  v += 1;
  if (v >> 40) {
    v >>= 30;
    s = 30 * 64;
  }
  if (v >> 20) {
    v >>= 12;
    s += 12 * 64;
    if (v >> 20) {
      v >>= 12;
      s += 12 * 64;
    }
  }
  return s + o6_lg(M, (int32_t)v);
}
static inline int32_t o6_angle(O6M *M, uint64_t hi, uint64_t lo)
{ return M->ang[v6_clp(o6_lg64(M, hi) - o6_lg64(M, lo), -512, 512) + 512]; }

/* the inputs, 8 at a time, each written whole: a vector's load does not wait for small stores */
#if POA_SSE2
V6_INL void o6_ins0(int16_t *d, const int16_t *s, int32_t a) /* d = s, with a in place 0 */
{ _mm_store_si128((__m128i *)d, _mm_insert_epi16(_mm_load_si128((const __m128i *)s), a, 0)); }
V6_INL void o6_ins67(int16_t *d, const int16_t *s, int32_t a, int32_t b)
{
  _mm_store_si128((__m128i *)d,
                  _mm_insert_epi16(_mm_insert_epi16(_mm_load_si128((const __m128i *)s), a, 6), b, 7));
}
/* the stretches of the two sets of weights, and with 3, of the first with 16 inputs only */
V6_INL void o6_dots(int32_t *r, const int16_t *st, const int16_t *w0, const int16_t *w1, const int32_t n,
                    const int32_t three)
{
  const __m128i *s = (const __m128i *)st, *v = (const __m128i *)w0, *w = (const __m128i *)w1;
  __m128i a = _mm_add_epi32(_mm_madd_epi16(s[0], v[0]), _mm_madd_epi16(s[1], v[1])),
          b = _mm_add_epi32(_mm_madd_epi16(s[0], w[0]), _mm_madd_epi16(s[1], w[1])), c = a;
  if (n > 16) {
    a = _mm_add_epi32(a, _mm_madd_epi16(s[2], v[2]));
    b = _mm_add_epi32(b, _mm_madd_epi16(s[2], w[2]));
  }
  a = _mm_add_epi32(_mm_unpacklo_epi32(a, b), _mm_unpackhi_epi32(a, b));
  if (three) c = _mm_add_epi32(c, _mm_shuffle_epi32(c, 0x4E));
  a = _mm_add_epi32(_mm_unpacklo_epi64(a, c), _mm_unpackhi_epi64(a, _mm_shuffle_epi32(c, 0x11)));
  a = _mm_srai_epi32(a, 14);
  a = _mm_max_epi16(_mm_min_epi16(_mm_packs_epi32(a, a), _mm_set1_epi16(2047)), _mm_set1_epi16(-2047));
  r[0] = (int16_t)_mm_extract_epi16(a, 0);
  r[1] = (int16_t)_mm_extract_epi16(a, 1);
  if (three) r[2] = (int16_t)_mm_extract_epi16(a, 2);
}
V6_INL void o6_train2(int16_t *w0, int16_t *w1, const int16_t *st, int32_t e0, int32_t e1, const int32_t n)
{
  const __m128i a = _mm_set1_epi16((int16_t)e0), b = _mm_set1_epi16((int16_t)e1), one = _mm_set1_epi16(1);
  int32_t i;
  for (i = 0; i < n; i += 8) {
    __m128i s = _mm_slli_epi16(_mm_load_si128((const __m128i *)(st + i)), 4), *v = (__m128i *)(w0 + i),
            *w = (__m128i *)(w1 + i);
    *v = _mm_adds_epi16(*v, _mm_srai_epi16(_mm_adds_epi16(_mm_mulhi_epi16(s, a), one), 1));
    *w = _mm_adds_epi16(*w, _mm_srai_epi16(_mm_adds_epi16(_mm_mulhi_epi16(s, b), one), 1));
  }
}
/* o6_upd, limit 250, of 8 counters: each step the upper half of a 16-bit product */
V6_INL void o6_upd8(const O6M *M, uint32_t *const *bs, int32_t sub, int32_t bit, uint32_t p0)
{
  const __m128i up = _mm_set1_epi16((int16_t)-(bit != 0));
#define L4(i)                                                                                                \
  _mm_unpacklo_epi64(                                                                                        \
      _mm_unpacklo_epi32(_mm_cvtsi32_si128((int)bs[i][sub]), _mm_cvtsi32_si128((int)bs[i + 1][sub])),        \
      _mm_unpacklo_epi32(_mm_cvtsi32_si128((int)bs[i + 2][sub]), _mm_cvtsi32_si128((int)bs[i + 3][sub])))
#define RN(i) M->rec[bs[i][sub] & 65535]
#define S4(i, v)                                                                                             \
  bs[i][sub] = (uint32_t)_mm_cvtsi128_si32(v);                                                               \
  bs[i + 1][sub] = (uint32_t)_mm_cvtsi128_si32(_mm_shuffle_epi32(v, 0x55));                                  \
  bs[i + 2][sub] = (uint32_t)_mm_cvtsi128_si32(_mm_unpackhi_epi64(v, v));                                    \
  bs[i + 3][sub] = (uint32_t)_mm_cvtsi128_si32(_mm_shuffle_epi32(v, 0xFF));
  const __m128i a = L4(0), b = L4(4), lo = _mm_set1_epi32(65535),
                r = _mm_setr_epi16((int16_t)RN(0), (int16_t)RN(1), (int16_t)RN(2), (int16_t)RN(3),
                                   (int16_t)RN(4), (int16_t)RN(5), (int16_t)RN(6), (int16_t)RN(7));
  __m128i n = _mm_packs_epi32(_mm_and_si128(a, lo), _mm_and_si128(b, lo)),
          p = _mm_packs_epi32(_mm_srai_epi32(a, 16), _mm_srai_epi32(b, 16)), d,
          z = _mm_cmpeq_epi16(n, _mm_setzero_si128());
  p = _mm_or_si128(_mm_andnot_si128(z, p), _mm_and_si128(z, _mm_set1_epi16((int16_t)p0)));
  d = _mm_mulhi_epu16(_mm_xor_si128(p, up), r);
  p = _mm_sub_epi16(p, _mm_sub_epi16(_mm_xor_si128(d, up), up));
  n = _mm_sub_epi16(n, _mm_cmplt_epi16(n, _mm_set1_epi16(250)));
  d = _mm_unpacklo_epi16(n, p);
  p = _mm_unpackhi_epi16(n, p);
  S4(0, d)
  S4(4, p)
#undef L4
#undef RN
#undef S4
}
#else
V6_INL void o6_upd8(const O6M *M, uint32_t *const *bs, int32_t sub, int32_t bit, uint32_t p0)
{
  int32_t i;
  for (i = 0; i < 8; i++) o6_upd(M, bs[i] + sub, bit, p0, 250);
}
V6_INL void o6_ins0(int16_t *d, const int16_t *s, int32_t a)
{
  v6_copy(d, s, 16);
  d[0] = (int16_t)a;
}
V6_INL void o6_ins67(int16_t *d, const int16_t *s, int32_t a, int32_t b)
{
  v6_copy(d, s, 12);
  d[6] = (int16_t)a;
  d[7] = (int16_t)b;
}
V6_INL void o6_dots(int32_t *r, const int16_t *st, const int16_t *w0, const int16_t *w1, const int32_t n,
                    const int32_t three)
{
  r[0] = v6_clp(v6_dot(st, w0, n) >> 14, -2047, 2047);
  r[1] = v6_clp(v6_dot(st, w1, n) >> 14, -2047, 2047);
  if (three) r[2] = v6_clp(v6_dot(st, w0, 16) >> 14, -2047, 2047);
}
V6_INL void o6_train2(int16_t *w0, int16_t *w1, const int16_t *st, int32_t e0, int32_t e1, const int32_t n)
{
  v6_train(w0, st, e0, n);
  v6_train(w1, st, e1, n);
}
#endif
/* a counter's stretch, less the prior's; seen less than 4 times, so much of it */
V6_INL int32_t o6_seen(const O6M *M, uint32_t v, int32_t prior)
{
  const int32_t n = (int32_t)(v & 65535), q = M->st16[v >> 20] - prior;
  return n < 4 ? q * n / 4 : q;
}

/* one decision; after the tables, their prior and the bias come the caller's numbers: with 8 tables, in st
   from 10 on (and the bias before them); with 5, s7 and st from 8 on */
V6_INL int32_t o6_core(O6M *M, ArCore *a, int16_t *st, uint32_t *const *bs, const int32_t C, const int32_t N,
                       int16_t *w0, int16_t *w1, uint8_t *c0, uint8_t *c1, int32_t nc, int32_t prior,
                       int32_t bit, int32_t sub, int32_t ap, int32_t s7)
{
  const uint32_t p0 = O6SQ(prior);
  int32_t i, s[3], v[8], fs, q, i1;
  ap = (ap & 4095) * 33;
  __builtin_prefetch(M->a9 + ap);
  __builtin_prefetch(M->a9 + ap + 32);
  for (i = 0; i < nc; i++) v[i] = prior + o6_seen(M, bs[i][sub], prior);
  for (; i < C; i++) v[i] = 0;
  if (C == 8) {
    v6_set8(st, v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]);
    o6_ins0(st + 8, st + 8, prior);
  } else v6_set8(st, v[0], v[1], v[2], v[3], v[4], prior, 256, s7);
  if (!*c1) v6_copy(w1, w0, 2 * (size_t)N);
  o6_dots(s, st, w0, w1, N, 0);
  fs = (s[0] + s[1]) >> 1;
  q = v6_clp((O6SQ(fs) + v6_apm(M->a9 + ap, fs, 0, &i1)) >> 1, 24, 65535 - 24);
  bit = ar_code(a, bit, q);
  q = bit << 16;
  /* rt9 is at most 90: the errors fit in 16 bits */
  o6_train2(w0, w1, st, ((q - O6SQ(s[0])) >> 1) * M->rt9[*c0] >> 8, ((q - O6SQ(s[1])) >> 1) * M->rt9[*c1] >> 8,
            N);
  *c0 = (uint8_t)(*c0 + (*c0 < 255));
  *c1 = (uint8_t)(*c1 + (*c1 < 255));
  v6_apu(M->a9 + ap, i1, bit ? 65535 : 0);
  if (C == 8) o6_upd8(M, bs, sub, bit, p0);
  else
    for (i = 0; i < nc; i++) o6_upd(M, bs[i] + sub, bit, p0, 250);
  return bit;
}
static __attribute__((noinline)) int32_t o6_bit(O6M *M, ArCore *a, int16_t *st, uint32_t *const *bs,
                                                int32_t prior, int32_t bit, int32_t sub, int32_t s0,
                                                int32_t s1, int32_t ap)
{
  s0 &= 4095;
  s1 &= 4095;
  /* 16 of the 24: no caller has more */
  return o6_core(M, a, st, bs, O6_C9, 16, M->w9[0] + s0 * O6_N9, M->w9[1] + s1 * O6_N9, &M->c9[0][s0],
                 &M->c9[1][s1], O6_C9, prior, bit, sub, ap, 0);
}
static __attribute__((noinline)) int32_t o6_bit5(O6M *M, ArCore *a, int16_t *st, uint32_t *const *bs,
                                                 int32_t nc, int32_t prior, int32_t bit, int32_t sub,
                                                 int32_t s0, int32_t s1, int32_t ap, int32_t s7)
{
  s0 &= 1023;
  s1 &= 1023;
  return o6_core(M, a, st, bs, O6_C5, O6_N5, M->w5[0] + s0 * O6_N5, M->w5[1] + s1 * O6_N5, &M->c5[0][s0],
                 &M->c5[1][s1], nc, prior, bit, sub, ap, s7);
}
/* the same for one decision a context: any slot of the table */
static inline void o6_slot1(O6M *M, uint32_t **bs, const uint32_t *cx, int32_t nc)
{
  int32_t t;
  for (t = 0; t < nc; t++) {
    bs[t] = M->t[t] + (v6_h3(cx[t], (uint32_t)t, 11) >> (32 - O6_TB));
    __builtin_prefetch(bs[t], 1);
  }
}
static inline void o6_slots(O6M *M, uint32_t **bs, const uint32_t *cx, int32_t nc)
{
  int32_t t;
  for (t = 0; t < nc; t++) {
    bs[t] = M->t[t] + ((v6_h3(cx[t], (uint32_t)t, 11) >> (32 - O6_TB)) & ~15u);
    __builtin_prefetch(bs[t], 1);
  }
}
/* a split is coming (before its angle): kind 0 a partition's halves (at off, n
   each), 1 mid and side */
void poa_o6_split(O6M *M, int32_t b, int32_t stereo, int32_t slot, int32_t depth, int32_t off, int32_t n)
{
  int32_t t, j;
  uint64_t lo, hi;

  M->s.kind = stereo;
  M->s.slot = slot;
  M->s.node = ((1 << (depth & 7)) + (stereo ? 0 : off / (2 * n))) & 31;
  for (t = 0; t < 3; t++) {
    if (t == 2 && (stereo || !M->x.other[slot])) {
      M->s.pred[t] = -1;
      continue;
    }
    {
      const int32_t *restrict p = (stereo ? M->x.pn0[t][0] : M->x.pn[t][slot]) + 8 + off,
                              *restrict q = stereo ? M->x.pn0[t][1] + 8 : p + n;
      uint32_t l = 0, h = 0, m = 0, sh;
      /* the squares' sum in 32 bits: at most 88 of them */
      for (j = 0; j < n; j++) m |= (uint32_t)p[j] | (uint32_t)q[j];
      sh = m >> 12 ? 20 - (uint32_t)__builtin_clz(m) : 0;
      for (j = 0; j < n; j++) {
        uint32_t u = (uint32_t)p[j] >> sh, v = (uint32_t)q[j] >> sh;
        l += u * u;
        h += v * v;
      }
      lo = l;
      hi = h;
    }
    M->s.pred[t] = M->x.have || t == 2 ? o6_angle(M, hi, lo) : -1;
  }
  M->s.pred[3] = stereo ? M->s.lst[b] : M->s.lth[slot][b][M->s.node];
  M->s.pred[4] = stereo ? M->s.lsts[b] : M->s.lths[slot][b][M->s.node];
  M->s.pred[5] = stereo ? (b > 0 && M->s.stcur >= 0 ? M->s.stcur : -1) : -1;
}
/* cumulative weight of the values below x in the original pdf */
static inline int32_t o6_cum(int32_t kind, int32_t qn, int32_t x)
{
  int32_t h;
  if (x > qn + 1) x = qn + 1;
  if (kind == 3) {
    h = qn / 2 + 1;
    return x <= h ? 3 * x : 3 * h + x - h;
  }
  if (kind == 4) {
    h = qn >> 1;
    return x <= h + 1 ? x * (x + 1) / 2 : (h + 1) * (h + 1) - (qn + 1 - x) * (qn + 2 - x) / 2;
  }
  return x;
}
static inline int32_t o6_st(O6M *M, int32_t w1, int32_t w0)
{
  const int32_t a = w1 <= 256 ? M->lg32[w1] : o6_lg(M, w1 * 32), b = w0 <= 256 ? M->lg32[w0] : o6_lg(M, w0 * 32);
  return v6_clp((a - b) * 355 >> 7, -2047, 2047);
}
/* the counters by the last angles as they were: k, their hash; t: with the place's own too */
static inline uint32_t *o6_thq(O6M *M, int32_t t, uint32_t k, int32_t node)
{
  uint32_t *s = M->thq[t] + (v6_h3(k, (uint32_t)node, (uint32_t)t + 1) >> (32 - O6_TB));
  __builtin_prefetch(s, 1);
  return s;
}
void poa_o6_theta(O6M *M, ArCore *a, O6Sym *g)
{
  int32_t enc = a->enc, range = (int32_t)g->range, qn = range - 1, nb = g->nb, node = 1, i, t, bit = 0, lo,
          mid, hi,
          k = M->s.kind      ? 0
              : g->kind == 4 ? 1
                             : 2,
          d = 0, w0, w1, b = g->band, th;
  int32_t p[6];
  uint32_t cx[O6_C5];
  uint32_t *bs[O6_C5], *tq[2], *nx[2][2]; /* nx: the next decision's, asked for before this one is made */
  int16_t st[O6_N5] V6_AL;
  int32_t v7[9] = {0}; /* the inputs from 7 on */
  for (t = 0; t < 6; t++) p[t] = M->s.pred[t] < 0 ? -1 : M->s.pred[t] * qn / 256; /* in 1/64 of a step */
  const uint32_t tk = v6_h3((uint32_t)((b * 32 + M->s.node) * 4 + M->s.kind * 2 + M->s.slot), g->range,
                            (uint32_t)M->thl),
                 tk2 = v6_h3(tk, (uint32_t)M->s.pred[3], 0);
  tq[0] = o6_thq(M, 0, tk, 1);
  tq[1] = o6_thq(M, 1, tk2, 1);
  lo = 0;
  for (i = nb - 1; i >= 0; i--, d++) {
    int32_t z = 0;
    mid = lo + (1 << i);
    hi = o6_min(lo + (2 << i), range);
    if (mid >= range) {
      node = node * 2;
      tq[0] = o6_thq(M, 0, tk, node);
      tq[1] = o6_thq(M, 1, tk2, node);
      continue;
    } /* only one side */
    w0 = o6_cum(g->kind, qn, mid) - o6_cum(g->kind, qn, lo);
    w1 = o6_cum(g->kind, qn, hi) - o6_cum(g->kind, qn, mid);
    {
      int32_t bn[6], x;
      for (t = 0; t < 6; t++) {
        if (p[t] < 0) {
          bn[t] = 15;
          v7[t] = 0;
          continue;
        }
        x = p[t] - (mid * 64 - 32); /* past the middle */
        bn[t] = v6_clp((x * 4 >> (i + 6)) + 6, 0, 13);
        v7[t] = v6_clp(x * 256 >> (i + 6), -1024, 1024);
      }
      z = k * 16 + o6_min(d, 15);
      v7[6] = (p[0] < 0 ? 0 : v6_clp((p[0] - mid * 64 + 32) * 1024 / (qn * 8), -1024, 1024));
      cx[0] = v6_h3((uint32_t)z, (uint32_t)(bn[0] * 16 + bn[1]), 0);
      cx[1] = v6_h3((uint32_t)z, (uint32_t)(bn[1] * 16 + bn[2]), (uint32_t)bn[5]);
      cx[2] = v6_h3((uint32_t)z, (uint32_t)(bn[3] * 16 + bn[4]), 0);
      cx[3] = v6_h3((uint32_t)z, (uint32_t)(b * 32 + M->s.node), (uint32_t)(node + (g->range << 9)));
      cx[4] = v6_h3((uint32_t)z, (uint32_t)((b * 32 + M->s.node) * 4 + M->s.kind * 2 + M->s.slot),
                    (uint32_t)(node + (g->range << 9)) + (uint32_t)(M->s.pred[3] + 1) * 0x9E3779B1u);
      o6_slot1(M, bs, cx, 5);
      if (i)
        for (t = 0; t < 2; t++) {
          nx[t][0] = o6_thq(M, 0, tk, node * 2 + t);
          nx[t][1] = o6_thq(M, 1, tk2, node * 2 + t);
        }
      for (t = 0; t < 2; t++) {
        const int32_t kx = (int32_t)(*tq[t] & 65535), qx = M->st16[*tq[t] >> 20];
        v7[7 + t] = (kx < 4 ? qx * kx / 4 : qx);
      }
    }
    v6_set8(st + 8, v7[1], v7[2], v7[3], v7[4], v7[5], v7[6], v7[7], v7[8]);
    bit = o6_bit5(M, a, st, bs, 5, o6_st(M, w1, w0), enc ? (g->val >> i) & 1 : 0, 0, z,
                  48 + b * 16 + o6_min(d, 15),
                  z * 16 + (p[1] < 0 ? 15 : v6_clp((p[1] - mid * 64 + 32) * 4 / (64 << i) + 6, 0, 14)), v7[0]);
    o6_upd(M, tq[0], bit, 32768, 250);
    o6_upd(M, tq[1], bit, 32768, 250);
    if (i) {
      tq[0] = nx[bit][0];
      tq[1] = nx[bit][1];
    }
    node = node * 2 + bit;
    if (bit) lo = mid;
  }
  if (!enc) g->val = lo;
  M->thl = g->val;
  th = (enc ? g->val : lo) * 16384 / qn;
  {
    int32_t *l = M->s.kind ? &M->s.lst[b] : &M->s.lth[M->s.slot][b][M->s.node],
            *s = M->s.kind ? &M->s.lsts[b] : &M->s.lths[M->s.slot][b][M->s.node];
    *l = th;
    *s = *s < 0 ? th : *s + ((th - *s) >> 3);
    if (M->s.kind) M->s.stcur = th;
  }
}
static inline int32_t o6_vq(O6M *M, int32_t v)
{ return v6_clp((o6_lg(M, v) - 320) / 32, 0, 7); } /* half octaves from 32 (.2 dB) */
static void o6_more(O6M *M, int32_t b, int32_t c)
{
  const int32_t *now = M->x.e[c], *old = M->x.he[0][c];
  int32_t s = M->x.start;
  M->s.more[0] = old[b] + (b > s + 1 ? now[b - 2] - old[b - 2] : 0);
  M->s.more[1] = c && b + 1 < M->x.end ? old[b] + M->x.e[0][b + 1] - M->x.he[0][0][b + 1]
                                       : old[b] + (b > s ? (now[b - 1] - old[b - 1]) >> 1 : 0);
  M->s.more[2] = 2 * old[b] - M->x.he[1][c][b];
  M->s.more[3] = c && b > s ? old[b] + now[b - 1] - old[b - 1] + M->x.e[0][b] - M->x.he[0][0][b] -
                                  M->x.e[0][b - 1] + M->x.he[0][0][b - 1]
                            : old[b];
}
/* the mean step so far in this frame */
static int32_t o6_cur(O6M *M, int32_t b, int32_t c)
{
  int32_t i, s = 0, n = 0;
  for (i = b - 1; i >= M->x.start && i >= b - 3; i--) {
    s += v6_iab(M->x.e[c][i] - M->x.he[0][c][i]);
    n++;
  }
  if (c) {
    s += 2 * v6_iab(M->x.e[0][b] - M->x.he[0][0][b]);
    n += 2;
  }
  return n ? s / n : M->s.vol[c][b];
}
/* ---- energies: what band b of channel c should be (Q10), six ways */
static void o6_epred(O6M *M, int32_t b, int32_t c, int32_t *p, int32_t fine)
{
  const int32_t *now = M->x.e[c], *old = M->x.he[0][c], *slow = M->s.es[c];
  int32_t o = old[b], t;
  if (!M->x.frames) {
    for (t = 0; t < 6; t++) p[t] = 0;
    return;
  }
  p[0] = o;
  p[1] = slow[b];
  p[2] = b > M->x.start ? o + (now[b - 1] - old[b - 1]) : o;
  p[3] = b > M->x.start ? slow[b] + (now[b - 1] - slow[b - 1]) : slow[b];
  if (c) {
    p[4] = o + (M->x.e[0][b] - M->x.he[0][0][b]);
    p[5] = M->x.e[0][b] + (slow[b] - M->s.es[0][b]);
  } else {
    p[4] = b > M->x.start + 1 ? o + (now[b - 1] - old[b - 1] + now[b - 2] - old[b - 2]) / 2 : p[2];
    p[5] = M->x.he[1][c][b];
  }
  if (fine && b + 1 < M->x.end)
    p[3] = o + (now[b - (b > M->x.start)] - old[b - (b > M->x.start)] + now[b + 1] - old[b + 1]) / 2;
}
void poa_o6_lap(O6M *M, int32_t fs, int32_t decay)
{
  M->s.lab = fs;
  M->s.lde = decay;
}
/* P(q >= t) of the Laplace pdf, in 1/32768 */
static int32_t o6_lapc(O6M *M, int32_t t)
{
  int32_t s, f, i, fs = M->s.lab, m = t > 0 ? t : 1 - t; /* S(t) for t > 0; S(t) = 1 - S(1 - t) */
  s = (32768 - fs) / 2;
  f = ((32768 - 32 - fs) * (16384 - M->s.lde)) >> 15;
  for (i = 1; i < m && f > 0; i++) {
    s -= f + 1;
    f = (int32_t)((int64_t)f * M->s.lde >> 14);
  }
  if (s < 1) s = 1;
  return t > 0 ? s : 32768 - s;
}
void poa_o6_coarse(O6M *M, ArCore *a, int32_t b, int32_t c, int32_t *v)
{
  int32_t enc = a->enc, q = *v, p[6], old = M->x.e[c][b] < -9 * 1024 ? -9 * 1024 : M->x.e[c][b],
          base = ((M->x.intra ? 0 : o6_pc[M->x.lm]) * old >> 15) + M->x.eprev[c], t, T, dir = 0, n = 0, bit,
          w1, w0, best;
  uint32_t cx[O6_C5];
  uint32_t *bs[O6_C5];
  int16_t st[O6_N5] V6_AL;
  int32_t v7[9] = {0}; /* the inputs from 7 on */
  o6_epred(M, b, c, p, 0);
  o6_more(M, b, c);
  best = (p[1] + p[2] + p[3] + p[4]) / 4;
  T = v6_clp(((best - base) >> 10) + 1, -30, 30);
  for (;; n++) {
    int32_t bn[6], x, s1;
    if (T > 200 || T < -200) break;
    for (t = 0; t < 6; t++) {
      x = p[t] - base - (T * 1024 - 512);
      bn[t] = v6_clp((x >> 8) + 8, 0, 15);
      v7[t] = v6_clp(x >> 2, -1024, 1024);
    }
    for (t = 0; t < 3; t++)
      v7[6 + t] = v6_clp((M->s.more[t] - base - (T * 1024 - 512)) >> 2, -1024, 1024);
    s1 = o6_lapc(M, T);
    if (!dir) {
      w1 = s1;
      w0 = 32768 - s1;
    } else if (dir > 0) {
      w1 = s1;
      w0 = o6_lapc(M, T - 1) - s1;
    } else {
      w1 = s1 - o6_lapc(M, T + 1);
      w0 = 32768 - s1;
    }
    {
      uint32_t z = (uint32_t)((dir + 1) * 4 + o6_min(n, 3)) + 4096;
      cx[0] = v6_h3(z, (uint32_t)(bn[0] * 16 + bn[1]), 0);
      cx[1] = v6_h3(z, (uint32_t)(bn[2] * 16 + bn[4]), 0);
      cx[2] = v6_h3(z, (uint32_t)(M->x.transient * 2 + M->x.htr[0]), (uint32_t)(b * 16 + bn[1]));
      cx[3] = v6_h3(z, (uint32_t)(M->x.lm * 4 + M->x.intra * 2 + c), (uint32_t)(b * 64 + T + 32));
      cx[4] = v6_h3(z, (uint32_t)(bn[4] * 16 + bn[5]), (uint32_t)c);
      o6_slot1(M, bs, cx, 5);
    }
    v6_set8(st + 8, v7[1], v7[2], v7[3], v7[4], v7[5], v7[6], v7[7], v7[8]);
    bit = o6_bit5(M, a, st, bs, 5, o6_st(M, v6_clp(w1, 1, 32768), v6_clp(w0, 1, 32768)), enc ? q >= T : 0, 0,
                  512 + (dir + 1) * 8 + o6_min(n, 3) + (c ? 4 : 0), 600 + b * 4 + dir + 1,
                  2048 + (dir + 1) * 256 + bn[2] * 16 + bn[1], v7[0]);
    if (!dir) dir = bit ? 1 : -1;
    else if (dir > 0 ? !bit : bit) break;
    if (dir > 0) T++;
    else T--;
  }
  if (!enc) *v = dir > 0 ? T - 1 : T;
}
void poa_o6_fine(O6M *M, ArCore *a, int32_t b, int32_t c, int32_t bits, int32_t *v)
{
  int32_t enc = a->enc, p[6], lo = 0, i, t, bit, base = M->x.e[c][b] - 512;
  uint32_t cx[O6_C5];
  uint32_t *bs[O6_C5];
  int16_t st[O6_N5] V6_AL;
  int32_t v7[9] = {0}; /* the inputs from 7 on */
  int32_t vq, cq;
  const uint32_t fk = (uint32_t)(((b * 2 + c) * 16 + bits) * 256 + M->lfx[c][b]);
  o6_epred(M, b, c, p, 1);
  o6_more(M, b, c);
  vq = o6_vq(M, M->s.vol[c][b]);
  cq = o6_vq(M, o6_cur(M, b, c));
  for (i = bits - 1; i >= 0; i--) {
    int32_t wd = 1024 >> (bits - i), mid = base + (lo + (1 << i)) * (1024 >> bits), d = bits - 1 - i, bn[6],
            x; /* wd: half the interval */
    if (d >= 2) {
      /* noise, but where a frame comes again as it was */
      uint32_t *fb = M->fb + (v6_h3(fk, (uint32_t)lo, (uint32_t)i) >> 20);
      const int32_t pb = (*fb & 65535) ? (int32_t)(*fb >> 16) : 32768;
      bit = ar_code(a, enc ? *v >> i & 1 : 0, M->hf > 170 ? v6_clp(pb, 256, 65280) : 32768);
      M->hf += (((pb > 32768) == bit && pb != 32768 ? 255 : 0) - M->hf) >> 4;
      o6_upd(M, fb, bit, 32768, 30);
      if (bit) lo += 1 << i;
      continue;
    }
    for (t = 0; t < 6; t++) {
      x = p[t] - mid;
      bn[t] = v6_clp(x * 4 / wd + 8, 0, 15);
      v7[t] = v6_clp(x / 2, -1024, 1024);
    }
    for (t = 0; t < 3; t++) v7[6 + t] = v6_clp((M->s.more[t] - mid) / 2, -1024, 1024);
    {
      uint32_t z = (uint32_t)d + 8192;
      cx[0] = v6_h3(z, (uint32_t)(bn[0] * 16 + bn[1]), 0);
      cx[1] = v6_h3(z, (uint32_t)(bn[2] * 16 + bn[4]), 0);
      cx[3] = v6_h3(z, (uint32_t)(b * 2 + c), (uint32_t)bn[4]);
      cx[2] = v6_h3(z, (uint32_t)(vq * 8 + cq), (uint32_t)bn[0]);
      cx[4] = v6_h3(z, fk, (uint32_t)lo);
      o6_slot1(M, bs, cx, 5);
    }
    v6_set8(st + 8, v7[1], v7[2], v7[3], v7[4], v7[5], v7[6], v7[7], v7[8]);
    bit = o6_bit5(M, a, st, bs, 5, 0, enc ? *v >> i & 1 : 0, 0, 720 + d * 2 + c, 740 + b * 4 + d,
                  3072 + d * 256 + bn[0] * 16 + bn[1], v7[0]);
    if (bit) lo += 1 << i;
  }
  if (!enc) *v = lo;
  M->lfx[c][b] = (int16_t)lo;
}
/* the boosts libopus would give from the energies as they are known here */
static int32_t med3(int32_t a, int32_t b, int32_t c)
{
  int32_t l = o6_min(a, b), h = a > b ? a : b;
  return c < l ? l : c > h ? h : c;
}
static int32_t med5(const int32_t *x)
{
  int32_t v[5], i, j, t;
  v6_copy(v, x, sizeof v);
  for (i = 1; i < 5; i++)
    for (j = i; j > 0 && v[j] < v[j - 1]; j--) {
      t = v[j];
      v[j] = v[j - 1];
      v[j - 1] = t;
    }
  return v[2];
}
static void o6_dynpred(O6M *M)
{
  int32_t f[2][21], c, i, last, en = M->x.end;
  if (en < 6) {
    v6_zero(M->dyn, sizeof M->dyn);
    return;
  }
  for (c = 0; c < M->x.cc; c++) {
    const int32_t *e = M->x.e[c];
    int32_t *g = f[c], t;
    g[0] = e[0];
    last = 0;
    for (i = 1; i < en; i++) {
      if (e[i] > e[i - 1] + 512) last = i;
      g[i] = o6_min(g[i - 1] + 1536, e[i]);
    }
    for (i = last - 1; i >= 0; i--) g[i] = o6_min(g[i], o6_min(g[i + 1] + 2048, e[i]));
    for (i = 2; i < en - 2; i++) {
      t = med5(e + i - 2) - 1024;
      if (g[i] < t) g[i] = t;
    }
    t = med3(e[0], e[1], e[2]) - 1024;
    if (g[0] < t) g[0] = t;
    if (g[1] < t) g[1] = t;
    t = med3(e[en - 3], e[en - 2], e[en - 1]) - 1024;
    if (g[en - 2] < t) g[en - 2] = t;
    if (g[en - 1] < t) g[en - 1] = t;
  }
  for (i = 0; i < en; i++) {
    int32_t v, w = M->x.cc * ((o6_eb[i + 1] - o6_eb[i]) << M->x.lm);
    if (M->x.cc == 2) {
      int32_t a = f[0][i], b = f[1][i];
      if (b < a - 4096) b = a - 4096;
      if (a < b - 4096) a = b - 4096;
      v = (v6_clp(M->x.e[0][i] - a, 0, 1 << 20) + v6_clp(M->x.e[1][i] - b, 0, 1 << 20)) / 2;
    } else v = v6_clp(M->x.e[0][i] - f[0][i], 0, 1 << 20);
    if (i < 8) v *= 2;
    if (i >= 12) v /= 2;
    if (v > 4096) v = 4096;
    M->dyn[i] = (w < 6 ? v : w > 48 ? v * 8 : v * w / 6) >> 6;
  } /* boosts, Q4 */
}
void poa_o6_dyn(O6M *M, ArCore *a, int32_t b, int32_t more, int32_t logp, int32_t *v)
{
  int32_t bit, x, pb, lb, d, j;
  uint32_t cx[O6_C5];
  uint32_t *bs[O6_C5];
  int16_t st[O6_N5] V6_AL;
  int32_t v7[9] = {0}; /* the inputs from 7 on */
  if (b == M->x.start && !more) {
    o6_dynpred(M);
    v6_copy(M->s.pboost, M->s.boost, sizeof M->s.boost);
    v6_zero(M->s.boost, sizeof M->s.boost);
  }
  j = M->s.boost[b];
  pb = o6_min(M->s.pboost[b], 15);
  lb = b > M->x.start ? o6_min(M->s.boost[b - 1], 7) : 0;
  d = M->dyn[b];
  x = d - (j * 16 + 8);
  v7[0] = v6_clp(x * 8, -1024, 1024);
  v7[1] = v6_clp((pb - j) * 64, -1024, 1024);
  v7[2] = (o6_min(d, 128) * 4);
  v7[3] = (o6_min(j, 15) * 32);
  {
    uint32_t z = (uint32_t)o6_min(j, 7) + 12288;
    int32_t bd = o6_min(o6_lg(M, d) / 24, 31), bx = v6_clp((x >> 3) + 8, 0, 15);
    cx[0] = v6_h3(z, (uint32_t)bx, (uint32_t)pb);
    cx[1] = v6_h3(z, (uint32_t)bd, (uint32_t)b);
    cx[2] = v6_h3(z, (uint32_t)(lb * 32 + bd), (uint32_t)(M->x.transient * 2 + M->x.htr[0]));
    cx[3] = v6_h3(z, (uint32_t)(o6_min(j, 63) * 4 + (pb > j)),
                  (uint32_t)(b > M->x.start && b < 20 ? o6_min(M->s.pboost[b + 1], 3) : 0));
    cx[4] = v6_h3(z, (uint32_t)(lb * 8 + M->x.transient), (uint32_t)b);
    o6_slot1(M, bs, cx, 5);
    v6_set8(st + 8, v7[1], v7[2], v7[3], v7[4], v7[5], v7[6], v7[7], v7[8]);
    bit = o6_bit5(M, a, st, bs, 5, M->st16[4096 >> logp], a->enc ? *v : 0, 0, 840 + o6_min(j, 7),
                  850 + b * 2 + (j > 0), 3584 + o6_min(pb, 7) * 16 + bx, v7[0]);
  }
  if (bit) M->s.boost[b]++;
  *v = bit;
}
/* the frame's energies are known: the slow ones (before poa_o6_end) */
static void o6_slow(O6M *M)
{
  int32_t c, b;

  for (c = 0; c < 2; c++)
    for (b = 0; b < 21; b++) {
      int32_t e = M->x.e[M->x.cc == 1 ? 0 : c][b];
      if (e < -9 * 1024) e = -9 * 1024;
      M->s.vol[c][b] += (v6_iab(e - M->x.he[0][c][b]) - M->s.vol[c][b]) >> 3;
      M->s.es[c][b] = M->x.frames ? M->s.es[c][b] + ((e - M->s.es[c][b]) >> 3) : e;
    }
  M->s.stcur = -1;
}

/* what the original coder gave the values below x, in all */
static inline int32_t o6_wgt(const O6Sym *g, int32_t x)
{
  if (g->kind == 2) return x ? (1 << g->param) - g->icdf[x - 1] : 0;
  if (g->kind == 1) return x == 1 ? (1 << g->param) - 1 : x ? 1 << g->param : 0;
  return g->kind ? o6_cum(g->kind, g->param, x) : x;
}
/* the rest, SILK's too: a tree of decisions, the highest bit first */

void poa_o6_sym(O6M *M, ArCore *a, O6Sym *g, int32_t ncx, const uint32_t *gx, const int32_t *nx)
{
  int32_t enc = a->enc, nb = g->nb, node = 1, sub = 1, i, d = 0, t, bit, lo = 0, range = (int32_t)g->range,
          el = g->el;
  int32_t w0, w1;
  uint32_t cx[O6_C9], z = 0;
  uint32_t *bs[O6_C9];
  int16_t st[16] V6_AL;
  int32_t prior;
  const uint32_t bnd = (uint32_t)(g->band + 1), info = (uint32_t)g->info;
  if (ncx)
    v6_set8(st + 8, 0, 256, v6_clp(nx[0], -1024, 1024), v6_clp(nx[1], -1024, 1024),
            v6_clp(nx[2], -1024, 1024), v6_clp(nx[3], -1024, 1024), 0, 0);
  else v6_set8(st + 8, 0, 256, 0, 0, 0, 0, 0, 0);
  for (i = nb - 1; i >= 0; i--, d++) {
    int32_t mid = lo + (1 << i), hi = o6_min(lo + (2 << i), range);
    if (!(d & 3)) {
      z = (uint32_t)(20000 + el * 1024 + node * (d > 0));
      sub = 1;
      if (ncx) {
        for (t = 0; t < 6; t++) cx[t] = v6_h3(z, gx[t], (uint32_t)t);
        cx[6] = v6_h3(z, bnd, info);
      } else {
        cx[0] = v6_h3(z, bnd, info);
        cx[1] = v6_h3(z, (uint32_t)g->prev, 1);
        cx[2] = v6_h3(z, (uint32_t)g->last, 2);
        cx[3] = v6_h3(z, bnd, (uint32_t)g->prev + 77);
        cx[4] = v6_h3(z, info, g->range);
        cx[5] = v6_h3(z, bnd * 64 + info, (uint32_t)g->last + 99);
        cx[6] = v6_h3(z, (uint32_t)g->fl16, 3);
      }
      {
        int32_t pv = g->prev, sh = i >= 3 ? i - 3 : 0,
                ok = d == 0 ||
                     (pv >> (i + 1)) == node - (1 << d); /* as last time so far, and how it went on */
        cx[7] = v6_h3(z - (uint32_t)(node * (d > 0)) + (uint32_t)d, ok ? (uint32_t)((pv >> sh) & 15) + 1 : 0,
                      ncx ? 5 : bnd);
      }
      o6_slots(M, bs, cx, 8);
    }
    if (mid >= range) bit = 0;
    else {
      if (range <= 32) {
        const int32_t cm = o6_wgt(g, mid);
        w0 = cm - o6_wgt(g, lo);
        w1 = o6_wgt(g, hi) - cm;
      } else {
        w0 = mid - lo;
        w1 = hi - mid;
      }
      prior = w0 <= 0 ? 2047 : w1 <= 0 ? -2047 : o6_st(M, w1, w0);
      bit = o6_bit(M, a, st, bs, prior, enc ? (g->val >> i) & 1 : 0, sub, 1024 + el * 8 + o6_min(d, 7),
                   1536 + (((int32_t)bnd * 37 + (int32_t)info * 11 + el * 101) & 511) * 4 + o6_min(d, 3),
                   3700 + o6_min(el * 6 + o6_min(d, 5), 390));
    }
    node = node * 2 + bit;
    sub = sub * 2 + bit;
    if (bit) lo = mid;
  }
  if (!enc) g->val = lo;
}

/* SILK's shell splits: p pulses at level lev, the v in the first half. gx: the
   pulses near on the left and expected on the right, those a pitch period
   before each half, the split's place, the frame's type */
void poa_o6_shell(O6M *M, ArCore *a, const uint8_t *icdf, int32_t lev, int32_t p, const int32_t *gx,
                  int32_t *v)
{
  int32_t enc = a->enc, nb = 32 - __builtin_clz((uint32_t)p), node = 1, lo = 0, i, x, d = 0, bit;
  const int32_t l = gx[0], r = gx[1], la = gx[2], lb = gx[3], idx = gx[4], ty = gx[5], z = lev * 17 + p,
                dl = o6_lg(M, l) - o6_lg(M, r), da = o6_lg(M, la) - o6_lg(M, lb);
  int16_t *pr = M->shp[lev][p];
  uint32_t cx[5];
  uint32_t *bs[5];
  int16_t st[O6_N5] V6_AL;
  int32_t v7[9] = {0}; /* the inputs from 7 on */
  if (!M->sho[lev][p]) {
    int32_t cum[33]; /* the original pdf at each node, once */
    M->sho[lev][p] = 1;
    cum[0] = 0;
    for (x = 0; x <= p; x++) cum[x + 1] = 256 - icdf[x];
    for (x = 1; x < 1 << nb; x++) {
      int32_t dd = 31 - __builtin_clz((uint32_t)x), ii = nb - 1 - dd, l0 = (x - (1 << dd)) << (ii + 1),
              md = l0 + (1 << ii), hh = o6_min(l0 + (2 << ii), p + 1);
      pr[x] = (int16_t)(md > p               ? -2047
                        : cum[md] == cum[l0] ? 2047
                        : cum[hh] == cum[md] ? -2047
                                             : o6_st(M, cum[hh] - cum[md], cum[md] - cum[l0]));
    }
  }
  cx[0] = v6_h3((uint32_t)(z + 30000), (uint32_t)(o6_min(l, 15) * 16 + o6_min(r, 15)), 0);
  cx[1] = v6_h3((uint32_t)(z + 30000), (uint32_t)(o6_min(la, 15) * 16 + o6_min(lb, 15)), 1);
  cx[2] = v6_h3((uint32_t)(z + 30000), (uint32_t)(idx * 8 + ty), 2);
  cx[3] = v6_h3((uint32_t)(z + 30000),
                (uint32_t)(v6_clp(dl / 24 + 8, 0, 15) * 16 + v6_clp(da / 24 + 8, 0, 15)), 3);
  o6_slots(M, bs, cx, 4);
  v7[0] = (dl * 2);
  v7[1] = (da * 2);
  v7[2] = (gx[6] * 128);
  v7[3] = (gx[7] * 128);
  v7[4] = (v6_clp(dl * p, -2047, 2047));
  v7[5] = v6_clp(da * p, -2047, 2047);
  v6_set8(st + 8, v7[1], v7[2], v7[3], v7[4], v7[5], v7[6], v7[7], v7[8]);
  for (i = nb - 1; i >= 0; i--, d++) {
    if (lo + (1 << i) > p) {
      node *= 2;
      continue;
    }
    bit = o6_bit5(M, a, st, bs, 4, pr[node], enc ? (*v >> i) & 1 : 0, node & 15, 880 + lev * 5 + d,
                  900 + lev * 17 + p, 3000 + lev * 5 + d, v7[0]);
    node = node * 2 + bit;
    if (bit) lo += 1 << i;
  }
  if (!enc) *v = lo;
}
static void o6_sksign(O6M *M, ArCore *a, int32_t j, int32_t info, int32_t icdf0, int32_t *v)
{
  uint32_t *s = &M->sksg[(j * 8 + info) & 63];
  int32_t p0 = icdf0 * 256, p = (*s & 65535) ? (int32_t)(*s >> 16) : p0;
  p = v6_clp(p, 256, 65280);
  *v = ar_code(a, *v, p);
  o6_upd(M, s, *v, (uint32_t)p0, 255);
}
/* SILK's shell blocks and signs whole, with Opus's range coder in here (poaopus.pas's, which copies its state in and
   out: IcdfP and what it calls, the same step by step) */
typedef struct {
  uint32_t rng, val, ext, offs, endoffs, storage;
  int32_t rem, nbits, err, enc;
  uint8_t *buf;
} O6Ec;
typedef struct {
  O6M *M; /* 0: a check, with no model */
  ArCore *a;
  O6Ec *e, *s;          /* s: the encoder beside a check, or 0 */
  uint8_t *tape;        /* a check's symbols go here... */
  const uint8_t *known; /* ...and come from here, or 0 */
  const uint8_t *const *code, *ofs; /* the tables, by level and where p's begins */
  int32_t *q, *hp; /* magnitudes; what is before each */
  int32_t ty, lag; /* lag 0: none */
} O6Shell;
static void ec_byte(O6Ec *e, uint32_t v)
{
  if (e->offs + e->endoffs >= e->storage) e->err = 1;
  else e->buf[e->offs++] = (uint8_t)v;
}
static void ec_carry(O6Ec *e)
{
  const uint32_t c = e->val >> 23;
  e->val = (e->val << 8) & 0x7FFFFFFFu;
  if (c == 255) {
    e->ext++;
    return;
  }
  if (e->rem >= 0) ec_byte(e, (uint32_t)e->rem + (c >> 8));
  for (; e->ext > 0; e->ext--) ec_byte(e, (255 + (c >> 8)) & 255);
  e->rem = (int32_t)(c & 255);
}
static void ec_put(O6Ec *e, const uint8_t *t, int32_t v)
{
  const uint32_t r = e->rng >> 8;
  if (v > 0) {
    e->val += e->rng - r * t[v - 1];
    e->rng = r * (uint32_t)(t[v - 1] - t[v]);
  } else e->rng -= r * t[v];
  for (; e->rng <= 1u << 23; e->rng <<= 8, e->nbits += 8) ec_carry(e);
}
static int32_t ec_get(O6Shell *g, const uint8_t *t)
{
  O6Ec *e = g->e, *s = g->s;
  const uint32_t r = e->rng >> 8;
  uint32_t hi = e->rng, lo;
  int32_t v = 0;
  if (g->known) {
    v = *g->known++;
    if (v) hi = r * t[v - 1];
    lo = r * t[v];
  } else
    for (; lo = r * t[v], e->val < lo; v++) hi = lo; /* the last is 0 */
  e->val -= lo;
  if (s) {
    s->val += e->rng - hi;
    *g->tape++ = (uint8_t)v;
  }
  for (e->rng = hi - lo; e->rng <= 1u << 23; e->rng <<= 8, e->nbits += 8) {
    int32_t x = e->rem;
    if (s) ec_carry(s);
    e->rem = e->offs < e->storage ? e->buf[e->offs++] : 0;
    x = (x << 8 | e->rem) >> 1;
    e->val = ((e->val << 8) + (255 & ~(uint32_t)x)) & 0x7FFFFFFFu;
  }
  return v;
}
/* the split of the p pulses at place z on into two halves of h = 1 << lev, and theirs, depth first; next: the
   pulses in the 2 h after them, or what is expected */
static void o6_split4(O6Shell *g, int32_t lev, int32_t idx, int32_t z, int32_t p, int32_t next)
{
  const int32_t h = 1 << lev;
  int32_t v = 0, i;
  if (p <= 0) {
    for (i = 0; i < 2 * h; i++) {
      g->q[z + i] = 0;
      if (g->M) g->hp[z + i + 1] = g->hp[z];
    }
    return;
  }
  {
    const uint8_t *t = g->code[lev] + g->ofs[p];
    if (!g->e->enc) v = ec_get(g, t);
    if (g->M) {
      /* s[j] - s[i]: the pulses in i..j-1, from here. Near on the left and expected on the right, in 1/4 of a
         pulse a place */
      const int32_t *s = g->hp + z;
      int32_t gx[8];
      gx[0] = lev == 0 ? (s[0] - s[-2]) * 2 : lev < 3 ? s[0] - s[-4] : (s[0] - s[-8]) >> 1;
      gx[1] = (next >> 1) * 4 >> lev;
      gx[2] = gx[3] = 0;
      gx[4] = idx;
      gx[5] = g->ty;
      gx[6] = o6_min(s[0] - s[-1], 7);
      gx[7] = o6_min(s[-1] - s[-2], 7);
      /* a pitch period (16 or more) before each half and a place more on each side, the half's own twice */
      if (g->lag && z - g->lag >= -318) {
        s -= g->lag;
        gx[2] = s[h + 1] - s[-1] + s[h] - s[0];
        gx[3] = s[o6_min(2 * h + 1, g->lag)] - s[h - 1] + s[2 * h] - s[h];
      }
      poa_o6_shell(g->M, g->a, t, lev, p, gx, &v);
    }
    if (g->e->enc) ec_put(g->e, t, v);
  }
  if (lev) {
    o6_split4(g, lev - 1, 2 * idx, z, v, p - v);
    o6_split4(g, lev - 1, 2 * idx + 1, z + h, p - v, next >> 1);
    return;
  }
  g->q[z] = v;
  g->q[z + 1] = p - v;
  if (g->M) {
    g->hp[z + 1] = g->hp[z] + v;
    g->hp[z + 2] = g->hp[z] + p;
  }
}
void poa_o6_shells(O6Shell *g, int32_t z, int32_t p, int32_t next) { o6_split4(g, 3, 0, z, p, next); }
/* n signs of blocks with j pulses (6: or more), of type info */
void poa_o6_signs(O6Shell *g, int32_t j, int32_t info, int32_t icdf0, int32_t n)
{
  const uint8_t t[2] = {(uint8_t)icdf0, 0};
  int32_t v = 0;
  while (n-- > 0) {
    if (!g->e->enc) v = ec_get(g, t);
    if (g->M) o6_sksign(g->M, g->a, j, info, icdf0, &v);
    if (g->e->enc) ec_put(g->e, t, v);
  }
}
/* a counter's stretch, 0 if never seen */
V6_INL int32_t o6_cst(const O6M *M, uint32_t v) { return M->st16[(v & 65535) ? v >> 20 : 2048]; }
/* the same, the less the fewer times seen */
V6_INL int32_t o6_csn(const O6M *M, uint32_t v)
{ return M->st16[v >> 20] * o6_min((int32_t)(v & 65535), 32) / 32; }
/* a pulse's sign: how it went with the other half's (xo, where that has a
   pulse), what the place and the signs before it say (h), and the last time's
   (ls, 0: none; rs: its counter), and what it was after the same band as this
   (lq, 0: not asked) */
static __attribute__((noinline)) int32_t o6_sign(O6M *M, ArCore *a, const int32_t *y, int32_t sl, int32_t off,
                                                 int32_t j, int32_t mag, int32_t neg, int32_t xo, int32_t at,
                                                 int32_t ls, uint32_t *rs, int32_t set, uint32_t *lq, int32_t h)
{
  int32_t sg = 0, t2, u, pp, same, q, x0 = 0, x1 = 0, x2 = 0, x3 = 0, x5 = 0, x7 = 0, lb = 0;
  uint32_t *s1 = 0, *s2 = 0, *s3 = M->spl + at, *s4 = M->spv + (at >> 3) * 27 + h, *rq = 0;
  int16_t *w;
  int16_t tx[8] V6_AL;
  if (xo) {
    const int32_t pc = M->x.pc[8 + off + j], z = v6_clp((pc >> 5) + 8, 0, 15),
                  rel = o6_min(o6_lg(M, v6_iab(xo) >> 4) / 64, 7), l = M->x.ms * 32 + rel * 4 + o6_min(mag, 3);
    int32_t nl = 0;
    const int32_t *xc = M->x.xc[!sl] + off;
    sg = xo < 0;
    for (t2 = 1; t2 <= 3 && t2 <= j; t2++)
      nl += sign3(y[j - t2]) * sign3(xc[j - t2]) * (1 + (t2 == 1));
    s1 = M->sg[0] + (M->x.ms * 1024 + z * 64 + rel * 8 + o6_min(mag, 3) * 2);
    s2 = M->sg[1] + (M->x.ms * 2048 + (nl + 4) * 128 + rel * 8 + o6_min(mag, 3) * 2);
    x0 = o6_cst(M, *s1);
    x1 = o6_cst(M, *s2);
    x2 = pc * 2;
    x3 = nl * 128;
    x5 = pc * rel / 4;
    set = l;
  } else set += 64;
  w = M->sw + set * 8;
  if (ls) {
    q = o6_cst(M, *rs);
    x7 = (ls < 0) != sg ? -q : q;
  }
  if (lq && (*lq & 65535)) {
    lb = (*lq >> 31) != 0;
    rq = M->rd[0] + o6_min((int32_t)(*lq & 65535), 7) * 16 + M->rn[0];
    q = o6_cst(M, *rq);
    if (!ls || v6_iab(q) > v6_iab(x7)) x7 = lb == !sg ? q : -q;
  }
  t2 = -sg; /* x ^ t2 - t2: -x if the other's is negative */
  v6_set8(tx, x0, x1, x2, x3, (o6_csn(M, *s3) ^ t2) - t2, x5, (o6_csn(M, *s4) ^ t2) - t2, x7);
  pp = O6SQ(v6_clp(v6_dot(tx, w, 8) >> 14, -2047, 2047));
  u = ar_code(a, !neg, v6_clp(sg ? 65536 - pp : pp, 64, 65472));
  same = u != sg;
  v6_train(w, tx, (((same << 16) - pp) >> 1) * O6_SR >> 8, 8);
  if (xo) {
    o6_upd(M, s1, same, 32768, 250);
    o6_upd(M, s2, same, 32768, 250);
  }
  o6_upd(M, s3, u, 32768, 250);
  o6_upd(M, s4, u, 32768, 250);
  if (ls) o6_upd(M, rs, u == (ls > 0), 32768, 250);
  if (rq) {
    o6_upd(M, rq, u == lb, 32768, 250);
    M->rn[0] = u == lb ? o6_min(M->rn[0] + 1, 15) : M->rn[0] >> 2;
  }
  if (lq) o6_upd(M, lq, u, 32768, 250);
  return !u;
}
/* what a coefficient's decisions share */
typedef struct {
  int16_t sb[16] V6_AL, st[O6_NP] V6_AL; /* its inputs; a decision's */
  uint32_t *tb, *tq[3];
  const int16_t *pri;
  int16_t *w0_, *w1;
  uint8_t *c0_, *c1;
  int32_t apc, rpc, pm, r, mag, won;
} O6P;
/* are there more than m pulses? xt: with the inputs for what comes again (tq) */
V6_INL int32_t o6_more1(O6M *M, ArCore *a, O6P *e, const int32_t m, const int32_t xt)
{
  const int32_t ni = xt ? O6_NP : 16;
  int32_t q, bit;
  const int32_t t = o6_min(m, 3), prior = e->pri[(m ? 177 * O6_VK : 0) - m];
  const uint32_t pp = O6SQ(prior);
  int16_t *const w0 = e->w0_ + t * (32 * O6_NP);
  uint8_t *const c0 = e->c0_ + t * 32;
  int32_t i1, fs, pr, pa, s[3], s14 = 0;
  uint32_t *rp = 0, *rq = 0;
  int32_t lb = 0;
  if (e->pm >= m) {
    rp = M->rp + (e->rpc + t * 2 + (e->pm > m));
    s14 = o6_cst(M, *rp);
  }
  o6_ins0(e->st, e->sb, prior);
  o6_ins67(e->st + 8, e->sb + 8, s14, prior + o6_seen(M, e->tb[t], prior));
  if (xt) {
    const uint32_t x = e->tq[2][t];
    q = 0;
    if (x & 65535) {
      lb = (int32_t)(x >> 31);
      rq = M->rd[1] + o6_min((int32_t)(x & 65535), 7) * 16 + M->rn[1];
      q = o6_cst(M, *rq);
      q = lb ? q : -q;
    }
    v6_set8(e->st + 16, o6_seen(M, e->tq[0][t], prior), o6_seen(M, e->tq[1][t], prior), o6_seen(M, x, prior), q,
            0, 0, 0, 0);
  }
  o6_dots(s, e->st, w0, e->w1, ni, xt);
  fs = (s[0] + s[1]) >> 1;
  pr = O6SQ(fs);
  pa = v6_apm(M->ap, fs, o6_min(m, 7) * 128 + e->apc, &i1);
  q = v6_clp((pr + pa) >> 1, 24, 65535 - 24);
  bit = ar_code(a, e->mag > m, q);
  q = bit << 16;
  if (xt) e->won += v6_iab(q - O6SQ(s[2])) - v6_iab(q - O6SQ(s[0]));
  /* rtp is at most 72: the errors fit in 16 bits */
  o6_train2(w0, e->w1, e->st, ((q - O6SQ(s[0])) >> 1) * M->rtp[*c0] >> 8,
            ((q - O6SQ(s[1])) >> 1) * M->rtp[*e->c1] >> 8, ni);
  *c0 = (uint8_t)(*c0 + (*c0 < 255));
  *e->c1 = (uint8_t)(*e->c1 + (*e->c1 < 255));
  v6_apu(M->ap, i1, bit ? 65535 : 0);
  o6_upd(M, e->tb + t, bit, pp, 250);
  if (xt) {
    o6_upd(M, e->tq[0] + t, bit, pp, 250);
    o6_upd(M, e->tq[1] + t, bit, pp, 250);
    o6_upd(M, e->tq[2] + t, bit, pp, 250);
  }
  if (rp) o6_upd(M, rp, bit, 32768, 250);
  if (rq) {
    o6_upd(M, rq, bit == lb, 32768, 250);
    M->rn[1] = bit == lb ? o6_min(M->rn[1] + 1, 15) : M->rn[1] >> 2;
  }
  return bit;
}
V6_INL void o6_pul(O6M *M, ArCore *ac, O6Sym *g, const int32_t xt)
{
  ArCore ar = *ac, *a = &ar;
  int32_t enc = a->enc, n = g->n, k = g->k, r = k, a1 = 0, a2 = 0, a3 = 0;
  int32_t j, nn, m, mag, bit, sl = M->x.ps_, off = M->x.po_, oth = M->x.other[sl], R0 = 0, R1 = 0, R2 = 0;
  uint32_t band = (uint32_t)g->band;
  const int32_t *restrict p0 = M->x.pn[0][sl] + 8 + off, *restrict p1 = M->x.pn[1][sl] + 8 + off,
                          *restrict p2 = M->x.pn[2][sl] + 8 + off;
  int32_t *restrict y = g->y;
  int32_t L0_[178], *L0 = L0_ + 1, L2_[178], *L2 = L2_ + 1;
  O6P e;
  const int32_t lkn = o6_lg(M, k) - o6_lg(M, n), dens = o6_min(7, k * 2 / n), jbs = 4096 / n;
  const int32_t at = (o6_eb[band] << 3) + off, sc = M->x.ms ? sl : M->x.ch, hs = M->hit >> 5;
  int16_t *ly = M->ly[sc] + at;
  const int32_t rep = M->ln[sc][at] == n;
  int32_t miss = 0,
          sgr = 2; /* coefficients not as the last time; the signs: 0 the same, 1 turned, 2 not known */
  int32_t sh = 0; /* the last three signs: 0 none, 1 plus, 2 minus; the last one times 9 */
  uint32_t lh = 0;
  uint32_t *tb = M->tp + ((o6_eb[band] << 3) + off) * 4 + sl * 3200;
  for (j = 0; j < n; j++) {
    R0 += p0[j];
    R1 += p1[j];
    L0[j] = o6_lg(M, p0[j]);
  }
  e.won = 0;
  L0[-1] = L0[0];
  L0[n] = 0;
  if (oth) {
    for (j = 0; j < n; j++) {
      R2 += p2[j];
      L2[j] = o6_lg(M, p2[j]);
    }
    L2[-1] = L2[0];
    L2[n] = 0;
  }
  if (xt)
    for (j = 0; j < n; j++) lh = (lh + (uint32_t)(ly[j] + 128) + 1) * 0x9E3779B1u;
  lh = v6_h3(lh, (uint32_t)(at + sc * 1024), (uint32_t)(rep ? k : 0));
  for (j = 0; j < n; j++, tb += 4) {
    nn = n - j;
    if (!r) {
      for (; j < n; j++) y[j] = 0;
      break;
    }
    if (nn == 1) mag = r;
    else {
      const int32_t lr = M->lg64[r], lgr = M->lgt[r], lnn = M->lgt[nn];
      int32_t l0 = lr - o6_lg(M, R0), l1 = lr - o6_lg(M, R1),
              m0 = l0 + L0[j], m1 = l1 + o6_lg(M, p1[j]), m2, s12 = 0, s0b, s1b;
      e.r = r;
      e.pm = rep ? v6_iab(ly[j]) : -1;
      e.mag = enc ? v6_iab(y[j]) : 0;
      e.tb = tb;
      e.pri = M->pri[0] + nn * O6_VK + r;
      if (oth) {
        int32_t l2 = lr - o6_lg(M, R2);
        m2 = l2 + L2[j];
        R2 -= p2[j];
        if (R2 < 1) R2 = 1;
        s12 = v6_clp(2 * l2 + L2[j - 1] + L2[j + 1] - 512, -2047, 2047);
      } else m2 = lr - lnn;
      R0 -= p0[j];
      if (R0 < 1) R0 = 1;
      R1 -= p1[j];
      if (R1 < 1) R1 = 1;
      v6_set8(e.sb, 0, 256, M->lgt[a1] * 2, M->lgt[a2] * 2, M->lgt[a3] * 2, v6_clp(m0 - 256, -2047, 2047),
              v6_clp(m1 - 256, -2047, 2047), v6_clp(m2 - 256, -2047, 2047));
      v6_set8(e.sb + 8, lkn, lgr - lnn, j * jbs >> 4,
              v6_clp(2 * l0 + L0[j - 1] + L0[j + 1] - 512, -2047, 2047), s12, lgr, 0, 0);
      s0b = v6_clp((m1 - 64) / 32, 0, 30);
      s1b = ((int32_t)band * 8 + dens) * 8 + o6_min(a1, 7);
      e.apc = o6_min(r, 15) * 8 + o6_min(nn >> 1, 7);
      e.rpc = (hs * 4 + o6_min(miss, 3)) * 8;
      e.w0_ = M->wp[0] + s0b * O6_NP;
      e.w1 = M->wp[1] + s1b * O6_NP;
      e.c0_ = M->cp[0] + s0b;
      e.c1 = M->cp[1] + s1b;
      __builtin_prefetch(M->ap + e.apc * 33);
      __builtin_prefetch(M->ap + e.apc * 33 + 32);
      __builtin_prefetch(e.pri - O6_VK);
      if (xt) {
        e.tq[0] = M->tq[0] + (v6_h3((uint32_t)(at + j + sc * 1024), (uint32_t)(rep ? o6_min(e.pm, 14) : 15),
                                  (uint32_t)o6_min(r, 15)) >>
                                (32 - O6_TB) &
                            ~3u);
        e.tq[1] = M->tq[1] +
                (v6_h3((uint32_t)(at + j + sc * 1024), (uint32_t)(n * 256 + k), (uint32_t)r) >> (32 - O6_TB) &
                 ~3u);
        e.tq[2] = M->tq[2] + (v6_h3(lh, (uint32_t)j, (uint32_t)r) >> (32 - O6_TB) & ~3u);
      }
      /* the first apart: most are, and there much is known */
      m = 0;
      if (o6_more1(M, a, &e, 0, xt))
        for (m = 1; m < r && o6_more1(M, a, &e, m, xt); m++) {}
      mag = m;
    }
    if (mag > 0) {
      const int32_t ls = rep ? ly[j] : 0;
      bit = o6_sign(M, a, y, sl, off, j, mag, enc ? y[j] < 0 : 0, oth ? M->x.xc[!sl][off + j] : 0,
                    at + j + sc * 808, ls, M->rs + (hs * 4 + o6_min(miss, 3)) * 4 + sgr, ls ? 1 + hs : 0,
                    xt ? M->sq + (v6_h3(lh, (uint32_t)j, (uint32_t)mag) >> (32 - O6_TB)) : 0, sh);
      if (ls) sgr = bit != (ls < 0);
      y[j] = bit ? -mag : mag;
      sh = (sh * 171 >> 9) + 9 + bit * 9; /* sh / 3 */
    } else {
      y[j] = 0;
      sh = sh * 171 >> 9;
    }
    lh = (lh ^ (uint32_t)(y[j] + 128)) * 0x85EBCA6Bu;
    miss += rep && v6_iab(ly[j]) != mag;
    r -= mag;
    a3 = a2;
    a2 = a1;
    a1 = mag;
  }
  for (j = 0; j < n; j++) ly[j] = (int16_t)y[j];
  M->ln[sc][at] = (uint8_t)n;
  M->hit += ((rep && !miss ? 255 : 0) - M->hit) >> 3;
  if (k >= 4) { /* a band that comes again as it was: the exact contexts, for a while */
    uint32_t h = (uint32_t)(at + sc * 1024);
    uint16_t *sn;
    for (j = 0; j < n; j++) h = (h ^ (uint32_t)(y[j] + 128)) * 0x85EBCA6Bu, h ^= h >> 15;
    h *= 0x9E3779B1u;
    sn = M->seen + (h >> 16);
    if (*sn == (uint16_t)(h | 1)) {
      if (M->sn < 64) M->sn += 4;
    } else if (M->sn > 0) M->sn--;
    *sn = (uint16_t)(h | 1);
    if (M->sn >= 32) M->on = 4096;
  }
  if (xt) {
    M->gain += (e.won / k - M->gain) >> 7;
    if (M->gain > O6_WORTH) M->on = o6_min(M->on + 1, 4096);
    else if (!--M->on) M->off = 8192;
  } else if (!--M->off) {
    M->on = 512;
    M->gain = 0;
  }
  *ac = ar;
}
static __attribute__((noinline)) void o6_pul1(O6M *M, ArCore *a, O6Sym *g) { o6_pul(M, a, g, 1); }
static __attribute__((noinline)) void o6_pul0(O6M *M, ArCore *a, O6Sym *g) { o6_pul(M, a, g, 0); }
void poa_o6_pulses(O6M *M, ArCore *a, O6Sym *g)
{
  if (M->on > 0) o6_pul1(M, a, g);
  else o6_pul0(M, a, g);
}
/* the frame is over; silence: it was one */
void poa_o6x_end(O6M *M, int32_t silence)
{
  if (silence) poa_o6x_silence(M);
  o6_slow(M);
  o6_age(M);
}
int64_t poa_o6_size(void) { return sizeof(O6M); }
static void o6_angles(O6M *M)
{
  /* atan(2^-k) in 1/2^8 of 1/16384 of a quarter turn */
  static const int32_t at[20] = {2097152, 1238021, 654136, 332050, 166669, 83416, 41718, 20860, 10430, 5215,
                                 2608,    1304,    652,    326,    163,    81,    41,    20,    10,    5};
  int i, k;
  /* the angle whose tangent is 2^(i / 128), i up to 512: 90 degrees less the one of 2^(-i / 128) */
  for (i = 0; i <= 512; i++) {
    int32_t x = 1 << 24, y = o6_scale(1 << 24, -i * 8), z = 0, t;
    for (k = 0; k < 20; k++) {
      t = x;
      if (y > 0) {
        x += y >> k;
        y -= t >> k;
        z += at[k];
      } else {
        x -= y >> k;
        y += t >> k;
        z -= at[k];
      }
    }
    z = (z + 128) >> 8;
    M->ang[512 - i] = (int16_t)z;
    M->ang[512 + i] = (int16_t)(16384 - z);
  }
}
/* v: V(n, k), the vectors of n values with k pulses, saturated: rows of 131. The prior of "none here", of
   "no more here" when there was one, with every vector as likely */
static void o6_priors(O6M *M, const uint64_t *v)
{
  int i, k, z;
#define V(n, k) v[(n) * 131 + (k)]
  for (i = 2; i <= 176; i++)
    for (k = 0; k < O6_VK; k++) {
      uint64_t a = V(i, k), b = V(i - 1, k), s = 0, top = b;
      int sh = 0;
      M->pri[0][i * O6_VK + k] = M->st16[ratio12(a - b, a)];
      while (top >> 50) {
        top >>= 1;
        sh++;
      }
      for (z = 0; z <= k; z++) s += V(i - 1, z) >> sh;
      M->pri[1][i * O6_VK + k] = M->st16[ratio12(s - top, s)];
    }
#undef V
}
void poa_o6_init(O6M *M, const uint64_t *v) /* M: zeros */
{
  int i, k, q, g;
  v6_tabs(M->st16, M->sq16, M->lgt);
  for (i = 0; i < 256; i++) {
    M->rec[i] = 131072 / (2 * i + 3);
    M->rt9[i] = 30 + (i < 255 ? 60 * 16 / (16 + i) : 0);
    M->rtp[i] = (int16_t)(12 + (i < 255 ? 60 * 16 / (16 + i) : 0));
  }
  for (i = 0; i <= 256; i++) M->lg32[i] = (int16_t)o6_lg(M, i * 32);
  for (i = 0; i <= O6_VK; i++) M->lg64[i] = (int16_t)o6_lg(M, i * 64);
  M->on = 4096;
  o6_angles(M);
  o6_priors(M, v);
  for (q = 0; q < 2; q++) {
    for (i = 0; i < 1024; i++)
      for (k = 0; k <= O6_C5; k++) M->w5[q][i * O6_N5 + k] = k < O6_C5 ? 1500 : 8000;
    for (i = 0; i < 4096; i++)
      for (k = 0; k <= O6_C9; k++) M->w9[q][i * O6_N9 + k] = k < O6_C9 ? 1500 : 8000;
    for (i = 0; i < O6_SP; i++) {
      M->wp[q][i * O6_NP] = 15000;
      M->wp[q][i * O6_NP + 15] = 1000;
    }
    for (i = 0; i < 21; i++) {
      M->s.lst[i] = M->s.lsts[i] = -1;
      for (k = 0; k < 32; k++) M->s.lth[q][i][k] = M->s.lths[q][i][k] = -1;
    }
  }
  for (i = 0; i < 1472; i++)
    if ((g = o6_grp(i)) >= 0) {
      if (g >= 96 && g < 152) v6_copy(M->w9[0] + i * O6_N9, o6_w[g], sizeof o6_w[g]);
      else v6_copy(M->w5[0] + i * O6_N5, o6_w[g], 2 * O6_N5);
    }
  for (i = 0; i < 128; i++) v6_copy(M->wp[0] + i * O6_NP, o6_wp[i >> 5], sizeof o6_wp[0]);
  for (i = 0; i < 80 * 8; i++)
    M->sw[i] = i < 64 * 8 ? (i & 7) < 2 ? 6000 : (i & 7) < 4 ? 2000 : 0 : (i & 7) == 7 ? 16384 : 0;
  for (k = 0; k < 33; k++) {
    uint16_t p = M->sq16[v6_clp(k * 128, 0, 4095)];
    for (i = 0; i < 4096; i++) M->a9[i * 33 + k] = p;
    for (i = 0; i < 1024; i++) M->ap[i * 33 + k] = p;
  }
}
