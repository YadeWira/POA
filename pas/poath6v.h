/* Format 6's Theora, a block for a CPU with AVX2: t6_block's numbers (poath6c.h includes it) */
#define YSUB _mm256_sub_epi16
#define YADD _mm256_add_epi16
#define YMUL(a, c) _mm256_mulhi_epi16(a, _mm256_set1_epi16((int16_t)(c)))
static inline T6_AVX void t6_fdct1_a2(__m256i *x) { T6_FDCT(__m256i, YADD, YSUB, YMUL) }
static inline T6_AVX void t6_tr_a2(__m256i *r)
{ T6_TRANS(__m256i, _mm256_unpacklo_epi16, _mm256_unpackhi_epi16) }
#undef YSUB
#undef YADD
#undef YMUL
/* the DCT of the prediction P (F, Q: over the quantizers, times 8, up to 4095) and that of its difference with
   the other picture, g (G, R) */
static inline T6_AVX void t6_pred_a2(int16_t *F, uint16_t *Q, int16_t *G, uint16_t *R, const uint8_t *P,
                                    const uint8_t *g, intptr_t s, const uint16_t *qn)
{
  __m256i r[8];
  int32_t i;
  for (i = 0; i < 8; i++) {
    const __m128i p = tv_ld8(P + i * 8);
    r[i] = T6_YMM(_mm_slli_epi16(_mm_sub_epi16(p, _mm_set1_epi16(128)), 2),
                  _mm_slli_epi16(_mm_sub_epi16(tv_ld8(g + i * s), p), 1));
  }
  t6_fdct1_a2(r);
  t6_tr_a2(r);
  t6_fdct1_a2(r);
  t6_tr_a2(r);
  for (i = 0; i < 8; i++) {
    __m256i x = _mm256_srai_epi16(r[i], 1), q;
    x = _mm256_blend_epi32(x, _mm256_srai_epi16(x, 1), 15);
    _mm_storeu_si128((__m128i *)(F + i * 8), _mm256_castsi256_si128(x));
    _mm_storeu_si128((__m128i *)(G + i * 8), _mm256_extracti128_si256(x, 1));
    q = _mm256_broadcastsi128_si256(tv_ld(qn + i * 8));
    q = _mm256_min_epu16(_mm256_mulhi_epu16(_mm256_slli_epi16(_mm256_abs_epi16(x), 3), q),
                         _mm256_set1_epi16(4095));
    _mm_storeu_si128((__m128i *)(Q + i * 8), _mm256_castsi256_si128(q));
    _mm_storeu_si128((__m128i *)(R + i * 8), _mm256_extracti128_si256(q, 1));
  }
}
/* t6_around, with C: l, u and v up to 7, three bits each; W = |w| */
static inline T6_AVX void t6_around_a2(uint16_t *A, uint16_t *B, uint16_t *C, uint8_t *V, uint8_t *W,
                                      const int8_t *l, const int8_t *u, const int8_t *ul, const int8_t *ur,
                                      const int8_t *v, const int8_t *w)
{
  int32_t i;
#define T6A(p) _mm_abs_epi8(_mm_loadu_si128((const __m128i *)((p) + i)))
#define T6W(x) _mm256_cvtepu8_epi16(x)
  for (i = 0; i < 64; i += 16) {
    const __m128i a = T6A(l), b = T6A(u), e = T6A(v), k = _mm_set1_epi8(7);
    const __m256i h = T6W(_mm_add_epi8(a, b));
    _mm_storeu_si128((__m128i *)(V + i), e);
    _mm_storeu_si128((__m128i *)(W + i), T6A(w));
    _mm256_storeu_si256((__m256i *)(A + i), h);
    _mm256_storeu_si256((__m256i *)(B + i), _mm256_add_epi16(_mm256_add_epi16(h, h),
                                                             T6W(_mm_add_epi8(T6A(ul), T6A(ur)))));
    /* l + 8 u by bytes, and 64 v over them */
    _mm256_storeu_si256(
        (__m256i *)(C + i),
        _mm256_or_si256(T6W(_mm_or_si128(_mm_min_epu8(a, k), _mm_slli_epi16(_mm_min_epu8(b, k), 3))),
                        _mm256_slli_epi16(T6W(_mm_min_epu8(e, k)), 6)));
  }
#undef T6A
#undef T6W
}
/* two columns of a prediction, those at bit k of its rows */
static inline T6_AVX __m128i t6_two_a2(const uint8_t *P, int32_t k)
{
  const __m256i o = _mm256_set1_epi64x(65535);
  const __m128i n = _mm_cvtsi32_si128(k);
  __m256i a = _mm256_and_si256(_mm256_srl_epi64(_mm256_loadu_si256((const __m256i *)P), n), o),
          b = _mm256_and_si256(_mm256_srl_epi64(_mm256_loadu_si256((const __m256i *)(P + 32)), n), o);
  a = _mm256_packus_epi32(a, b);
  a = _mm256_packus_epi32(a, a);
  return _mm_unpacklo_epi32(_mm256_castsi256_si128(a), _mm256_extracti128_si256(a, 1));
}
static inline T6_AVX __m128i t6_col_a2(const uint8_t *p, intptr_t s) /* two columns of a picture */
{
#define T6I(x, i) _mm_insert_epi16(x, ((const T6H *)(p + (i) * s))->v, i)
  __m128i x = _mm_cvtsi32_si128(((const T6H *)p)->v);
  x = T6I(T6I(T6I(x, 1), 2), 3);
  return T6I(T6I(T6I(T6I(x, 4), 5), 6), 7);
#undef T6I
}
/* (a0 - p0) * 10 - (a1 - p1) * 2 */
static inline T6_AVX __m128i t6_ten_a2(__m128i a0, __m128i a1, __m128i p0, __m128i p1)
{
  const __m128i x = _mm_sub_epi16(a0, p0);
  const __m128i y = _mm_sub_epi16(_mm_add_epi16(_mm_slli_epi16(x, 2), x), _mm_sub_epi16(a1, p1));
  return _mm_add_epi16(y, y);
}
/* the edges' DCT: left, right, top and bottom side by side */
static inline T6_AVX void t6_edges_a2(__m128i *o, const uint8_t *c, const uint8_t *n, intptr_t s,
                                     const uint8_t *P, int32_t hasl, int32_t hasr, int32_t hast, int32_t hasb)
{
  __m128i L = _mm_setzero_si128(), R = L, T = L, B = L, p, q, r[8];
  const __m128i lo = _mm_set1_epi16(255);
  int32_t i;
#define T6LO(x) _mm_and_si128(x, lo)
#define T6HI(x) _mm_srli_epi16(x, 8)
  if (hasl) {
    p = t6_col_a2(c - 2, s);
    q = t6_two_a2(P, 0);
    L = t6_ten_a2(T6HI(p), T6LO(p), T6LO(q), T6HI(q));
  }
  if (hasr) {
    p = t6_col_a2(n + 8, s);
    q = t6_two_a2(P, 48);
    R = t6_ten_a2(T6LO(p), T6HI(p), T6HI(q), T6LO(q));
  }
#undef T6LO
#undef T6HI
  if (hast) T = t6_ten_a2(tv_ld8(c - s), tv_ld8(c - 2 * s), tv_ld8(P), tv_ld8(P + 8));
  if (hasb) B = t6_ten_a2(tv_ld8(n + 8 * s), tv_ld8(n + 9 * s), tv_ld8(P + 56), tv_ld8(P + 48));
  p = _mm_unpacklo_epi16(L, R);
  q = _mm_unpacklo_epi16(T, B);
  r[0] = _mm_unpacklo_epi32(p, q);
  r[2] = _mm_unpackhi_epi32(p, q);
  p = _mm_unpackhi_epi16(L, R);
  q = _mm_unpackhi_epi16(T, B);
  r[4] = _mm_unpacklo_epi32(p, q);
  r[6] = _mm_unpackhi_epi32(p, q);
  for (i = 0; i < 8; i += 2) r[i + 1] = _mm_unpackhi_epi64(r[i], r[i]);
  t6_fdct1(r);
  for (i = 0; i < 8; i++) {
    p = _mm_cvtepi16_epi32(r[i]);
    o[i] = _mm_add_epi32(p, p);
  }
}
/* by T6_EK of a place: whether its column and its row are odd (the right and the bottom edge's sign), or 0
   (t6_edge's shift) */
#define T6E1(k)                                                                                              \
  {1, (k) & 1 ? -1 : 1, 1, (k) & 2 ? -1 : 1, -((k) >> 2 & 1), -((k) >> 2 & 1), -((k) >> 3), -((k) >> 3)}
static const int32_t T6_ET[16][8] __attribute__((aligned(32))) = {
    T6E1(0), T6E1(1), T6E1(2),  T6E1(3),  T6E1(4),  T6E1(5),  T6E1(6),  T6E1(7),
    T6E1(8), T6E1(9), T6E1(10), T6E1(11), T6E1(12), T6E1(13), T6E1(14), T6E1(15)};
#define T6E8(a) a | 4, a | 1, a, a | 1, a, a | 1, a, a | 1
static const uint8_t T6_EK[64] = {T6E8(8), T6E8(2), T6E8(0), T6E8(2), T6E8(0), T6E8(2), T6E8(0), T6E8(2)};
/* what a block's contexts are made of */
typedef struct {
  __m128i RS[8]; /* what is left at the edges: left and right by row, top and bottom by column */
  __m128i has;   /* which edges there are */
  __m256i hi, hz, ht; /* the contexts' hash: the block's part, where the place goes, each table's start */
  __m128i hs, dc;
  const int16_t *lg, *lgi;
  const int32_t *qr;
  uint8_t *tb;
  int32_t qr0, hd, nz, eL, eU, eP;
  uint32_t c0;
  uint32_t AV[100]; /* the block's values, and up to 7 and 3 of them from bits 16 and 22 */
  uint16_t A[66], B[64], C[64], PQ[65], GQ[64];
  uint8_t pv[66], va[64];
  int16_t PF[64], GF[64];
} T6Blk;
/* a coefficient's: the tables' lines, the inputs, and what chooses the weights */
typedef struct {
  uint32_t *ln[T6_NC];
  T6In in;
  __m128i e; /* what the edges ask of it, times 4 */
  int32_t est, lE, lp, le, lo2;
} T6Ctx;
static T6_INL T6_AVX void t6_ctx_a2(const T6Blk *k, T6Ctx *o, int32_t z)
{
  const int16_t *const lg = k->lg, *const lgi = k->lgi;
  const int32_t zz = T6_ZZ[z];
  const uint32_t *const g = k->AV + T6_G[z];
  const uint32_t g1 = g[-1], g2 = g[-10], g3 = g[-11], v = k->pv[z], w = k->va[z];
  const int32_t own = (int32_t)((2 * (g1 + g2) + g3 + g[-2] + g[-20]) & 65535), nbm = k->B[z],
                pq = k->PQ[zz], lp = lg[pq], ln2 = lg[nbm * 2], lpv = lg[v * 8],
                lE = t6_l4(lg, nbm + (own * 55 >> 6) + (int32_t)v * 4);
  int32_t le;
  {
    const __m128i *const s = (const __m128i *)T6_ET[T6_EK[zz]], q = _mm_set1_epi32(z ? k->qr[z] : k->qr0);
    __m128i x = _mm_castpd_si128(_mm_loadh_pd(_mm_castsi128_pd(_mm_loadl_epi64(k->RS + (zz >> 3))),
                                              (const double *)(k->RS + (zz & 7)) + 1));
    /* t6_edge, the four at once */
    x = _mm_and_si128(_mm_sign_epi32(x, s[0]), k->has);
    x = _mm_blend_epi16(_mm_srli_epi64(_mm_mul_epi32(x, q), 16),
                        _mm_slli_epi64(_mm_mul_epi32(_mm_srli_epi64(x, 32), q), 16), 0xCC);
    x = _mm_add_epi32(x, _mm_and_si128(_mm_srai_epi32(x, 1), s[1]));
    if (!z) x = _mm_sub_epi32(x, k->dc);
    x = _mm_max_epi32(_mm_min_epi32(x, _mm_set1_epi32(2047)), _mm_set1_epi32(-2047));
    o->e = x;
    o->est = _mm_cvtsi128_si32(_mm_add_epi32(x, _mm_unpackhi_epi64(x, x))) >> k->hd;
    le = lg[iabs(o->est)];
  }
  o->lE = lE;
  o->lp = lp;
  o->le = le;
  o->lo2 = t6_l4(lg, own * 2);
  {
    __m256i b = T6_YMM(T6_4D(k->c0,
                             (g1 >> 16 & 7) | (g2 >> 13 & 56) | (g3 >> 16 & 192) | (uint32_t)(ln2 >> 5) << 8,
                             lp >> 5 | (le >> 5) << 6, lpv >> 5 | (ln2 >> 6) << 6 | K3(w) << 12),
                       T6_2D(lE >> 4 | T6_MD[64 + z] << 7 | (lp >> 6) << 11, k->C[z]));
    const __m256i a = _mm256_add_epi32(k->hi, _mm256_and_si256(_mm256_set1_epi32(z), k->hz));
    __m128i d;
    uint64_t x;
    /* h8, and where the lines are */
    b = _mm256_mullo_epi32(_mm256_xor_si256(a, _mm256_mullo_epi32(b, _mm256_set1_epi32((int32_t)0x9E3779B1u))),
                           _mm256_set1_epi32((int32_t)0x85EBCA6Bu));
    b = _mm256_mullo_epi32(_mm256_xor_si256(b, _mm256_srli_epi32(b, 15)),
                           _mm256_set1_epi32((int32_t)0xC2B2AE3Du));
    b = _mm256_add_epi32(_mm256_slli_epi32(_mm256_srl_epi32(b, k->hs), 5), k->ht);
#define T6_LN(i, at)                                                                                         \
  o->ln[i] = (uint32_t *)(k->tb + (at));                                                                     \
  __builtin_prefetch(o->ln[i], 1);
    d = _mm256_castsi256_si128(b);
    x = (uint64_t)_mm_cvtsi128_si64(d);
    T6_LN(0, (uint32_t)x)
    T6_LN(1, x >> 32)
    x = (uint64_t)_mm_extract_epi64(d, 1);
    T6_LN(2, (uint32_t)x)
    T6_LN(3, x >> 32)
    x = (uint64_t)_mm_cvtsi128_si64(_mm256_extracti128_si256(b, 1));
    T6_LN(4, (uint32_t)x)
    T6_LN(5, x >> 32)
#undef T6_LN
  }
  { /* the inputs: built in registers, since a load of what was just written in parts waits */
    const __m128i e = _mm_abs_epi32(o->e);
    const uint64_t x = (uint64_t)_mm_cvtsi128_si64(e), y = (uint64_t)_mm_extract_epi64(e, 1);
    __m128i p = _mm_cvtsi32_si128((uint16_t)t6_l4(lgi, own * 2)),
            q = _mm_cvtsi32_si128((uint16_t)T6_CL[64 + k->eP - z]);
#define T6_P(r, i, v) r = _mm_insert_epi16(r, v, i)
    T6_P(p, 1, lgi[pq]);
    T6_P(p, 2, lgi[(uint32_t)x]);
    T6_P(p, 3, lgi[(uint32_t)y]);
    T6_P(p, 4, lgi[v * 8]);
    T6_P(p, 5, lgi[w * 8]);
    T6_P(p, 6, T6_CL[64 + k->eL - z]);
    T6_P(p, 7, T6_CL[64 + k->eU - z]);
    T6_P(q, 1, k->nz * 26);
    T6_P(q, 2, lgi[k->A[z + 1] * 4]);
    T6_P(q, 3, lgi[(k->pv[z + 1] + k->pv[z + 2]) * 4]);
    T6_P(q, 4, lgi[k->PQ[T6_ZZ[z + 1]]]);
    T6_P(q, 5, lgi[x >> 32]);
    T6_P(q, 6, lgi[y >> 32]);
    T6_P(q, 7, lgi[k->GQ[zz]]);
#undef T6_P
    o->in.s = _mm256_sub_epi16(T6_YMM(p, q), _mm256_setr_epi16(260, 312, 208, 208, 260, 208, 0, 0, 0, 208, 208,
                                                               208, 312, 208, 208, 208));
    o->in.t = T6_X4(o->in.s);
    o->in.a = _mm_insert_epi16(_mm_setr_epi16(0, 0, 0, 0, 0, 0, 256, 0), lgi[nbm * 2] - 260, 7);
  }
}
static T6_AVX int32_t t6_block_a2(T6 *t, ArCore *a, int32_t pl, int32_t f, int32_t x, int32_t y,
                                  const uint8_t *P, int32_t inter, int32_t rf, int32_t md, int32_t dcp,
                                  int16_t *F, int32_t *odc)
{
  T6Model *m = t->m;
  const int32_t w = t->nhf[pl], qi = t->qis[t->qii[f]], cls = (pl > 0) * 2 + inter, enc = a->enc;
  const intptr_t s = t->st[pl], at = y * 8 * s + x * 8;
  const uint16_t *qm = t->qm[inter][pl][qi];
  const uint8_t *cd = t->coded + f;
  int8_t *me = m->pm + (int64_t)f * 64;
  const int8_t *l, *u, *ul, *ur, *uv = pl == 2 ? me - (int64_t)w * t->nvf[2] * 64 : T6Z0;
  int8_t old[64];
  uint16_t *tk = t->tk + (int64_t)f * 64;
  int32_t z = 0, i, nz = 0, dcq = dcp, lastv = 0, lastr = 0;
  T6Blk k;
  T6Ctx c;
  const int32_t hasl = x > 0, hast = y > 0, hasr = x + 1 < w && !cd[1], hasb = y + 1 < t->nvf[pl] && !cd[w];
  _mm256_storeu_si256((__m256i *)old, _mm256_loadu_si256((const __m256i *)me));
  _mm256_storeu_si256((__m256i *)(old + 32), _mm256_loadu_si256((const __m256i *)(me + 32)));
  _mm256_storeu_si256((__m256i *)me, _mm256_setzero_si256());
  _mm256_storeu_si256((__m256i *)(me + 32), _mm256_setzero_si256());
  l = hasl && cd[-1] ? me - 64 : T6Z0;
  u = hast && cd[-w] ? me - (int64_t)w * 64 : T6Z0;
  ul = hasl && hast && cd[-w - 1] ? me - (int64_t)(w + 1) * 64 : T6Z0;
  ur = hast && x + 1 < w && cd[-w + 1] ? me - (int64_t)(w - 1) * 64 : T6Z0;
  k.eL = l != T6Z0 ? m->eob[f - 1] : 0;
  k.eU = u != T6Z0 ? m->eob[f - w] : 0;
  k.eP = m->eob[f];
  k.A[64] = k.A[65] = 0;
  k.pv[64] = k.pv[65] = 0;
  k.PQ[64] = 0;
  t6_around_a2(k.A, k.B, k.C, k.pv, k.va, l, u, ul, ur, old, uv);
  if (inter) t6_pred_a2(k.PF, k.PQ, k.GF, k.GQ, P, t->pic[3 - rf][pl] + at, s, t->qn[inter][pl][qi]);
  else
    for (i = 0; i < 64; i++) k.PF[i] = k.GF[i] = 0, k.PQ[i] = k.GQ[i] = 0;
  t6_edges_a2(k.RS, t->pic[0][pl] + at, t->pic[1][pl] + at, s, P, hasl, hasr, hast, hasb);
  for (i = 0; i < 100; i++) k.AV[i] = 0;
  k.has = _mm_setr_epi32(-hasl, -hasr, -hast, -hasb);
  k.hd = hasl + hast > 1;
  k.dc = _mm_set1_epi32(dcp * 4);
  k.qr = t->qr[inter][pl][qi];
  k.qr0 = t->qr[inter][pl][t->qis[0]][0];
  k.lg = m->lg;
  k.lgi = m->lgi;
  k.tb = (uint8_t *)m->tb[0];
  k.hi = _mm256_setr_epi32(cls << 6, cls << 6, cls << 6, cls << 6, cls, cls << 6, 0, 0);
  k.hz = _mm256_setr_epi32(-1, -1, -1, -1, 0, -1, 0, 0);
  k.ht = _mm256_mullo_epi32(_mm256_setr_epi32(0, 1, 2, 3, 4, 5, 0, 0),
                            _mm256_set1_epi32((32 << m->bits) + T6_SPARE * 4));
  k.hs = _mm_cvtsi32_si128(32 - m->bits);
  for (;;) {
    /* at position z; no run going */
    int32_t r = 0, v = 0, neg = 0, run = 0, zz;
    const int32_t tok = enc ? t6_next(tk + z, &r, &v, &neg) : 0, mz = md * 4 + K3(nz);
    k.nz = nz;
    k.c0 = (uint32_t)((nz ? t6_ml(lastv) : 10) | K7(lastr) << 4 | K7(nz) << 7);
    t6_ctx_a2(&k, &c, z);
    for (;;) {
      T6Sum s0, s1;
      const int32_t c1[4] = {(z * 4 + cls) * 14 + 1,
                             256 + (c.lE >> 4 > 31 ? 31 : c.lE >> 4) * 8 + (c.lp >> 6 > 7 ? 7 : c.lp >> 6),
                             256 + (c.lp >> 6 > 9 ? 9 : c.lp >> 6) * 16 + (c.le >> 5 > 15 ? 15 : c.le >> 5),
                             256 + mz * 8 + (qi >> 3)};
      if (!run) {
        const int32_t c0[4] = {(z * 4 + cls) * 14, (T6_MD[64 + k.eL - z] * 10 + T6_MD[64 + k.eU - z]) * 2,
                               T6_MD[64 + k.eP - z] * 16 + (c.lo2 >> 5 > 15 ? 15 : c.lo2 >> 5),
                               mz * 8 + (qi >> 3)};
        t6_sum_a2(m, &s0, &c.in, c.ln, 0, c0);
        t6_sum_a2(m, &s1, &c.in, c.ln, 1, c1); /* mostly wanted, and ready by then */
        if (t6_end_a2(m, a, tok == T6_EOB, &s0, &c.in, c.ln, 0, c0, 0)) {
          tk[z] = T6_EOB;
          goto done;
        }
      } else t6_sum_a2(m, &s1, &c.in, c.ln, 1, c1);
      if (!t6_end_a2(m, a, run < r, &s1, &c.in, c.ln, 1, c1, 1)) break;
      run++;
      z++;
      if (z == 64) {
        a->bad = 1;
        return 0;
      }
      t6_ctx_a2(&k, &c, z);
    }
    /* its magnitude */
    {
      int32_t kb = 0;
      const int32_t c1 = 512 + (c.lE >> 4 > 31 ? 31 : c.lE >> 4), c2 = 512 + (c.le >> 5 > 15 ? 15 : c.le >> 5);
      while (kb < 11) {
        const int32_t node = kb < 6 ? 2 + kb : kb - 6, cs[4] = {(z * 4 + cls) * 14 + 2 + kb, c1 + kb * 32,
                                                               c2 + kb * 16, 512 + mz + kb * 32};
        T6Sum s0;
        if (kb == 6)
          for (i = 0; i < T6_NC; i++)
            c.ln[i] = m->tb[i] + (((c.ln[i] - m->tb[i]) ^ 0x3558) & ((8 << m->bits) - 1));
        t6_sum_a2(m, &s0, &c.in, c.ln, node, cs);
        if (!t6_end_a2(m, a, v >= T6_VB[kb + 1], &s0, &c.in, c.ln, node, cs, 2 + (kb > 2 ? 2 : kb))) break;
        kb++;
      }
      v = t6_more(m, a, enc ? v : 0, kb, c.lE);
    }
    zz = T6_ZZ[z];
    /* its sign */
    {
      const int32_t mg = v > 6 ? 6 : v, c0 = z * 4 + cls, ea = iabs(c.est),
                    c1 = (t6_ml(ea >> 1) * 8 + mg) * 4 + cls,
                    c2 = (t6_cl(old[z], 2) * 5 + t6_cl(l[z] + u[z], 2) + 12) * 32 + K3(mg) * 4 + cls +
                         (ea > 4 ? 16 : 0);
      __m256i *const w0 = (__m256i *)(m->sw[0] + c0 * 16), *const w1 = (__m256i *)(m->sw[1] + c1 * 16),
                     *const w2 = (__m256i *)(m->sw[2] + c2 * 16);
      const int32_t p0 = k.PQ[zz] * 2 * mg, p1 = k.GQ[zz] * 2 * mg;
      const __m128i K = _mm_setr_epi16(3, 3, 3, 1, 6, 3, 3, 0), G = _mm_set1_epi16(2047);
      __m128i p = _mm_srai_epi32(_mm_mullo_epi32(c.e, _mm_setr_epi32(mg * 5, mg * 4, mg * 5, mg * 4)), 1),
              q = _mm_setr_epi16(uv[z], l[z], u[z], 1, old[z], ul[z], ur[z], 0);
      __m256i ss, d0, d1, d2;
      int32_t s0, s1, s2, q0, q1, q2, pr;
      /* left, top, the predictions' own | the same place around, 1 || right, bottom | the others around */
      p = _mm_packs_epi32(_mm_shuffle_epi32(p, 0xD8), _mm_sign_epi32(T6_2D(p0, p1), T6_2D(k.PF[zz], k.GF[zz])));
      p = _mm_max_epi16(_mm_min_epi16(p, G), _mm_sub_epi16(_mm_setzero_si128(), G));
      q = _mm_max_epi16(_mm_min_epi16(q, K), _mm_sub_epi16(_mm_setzero_si128(), K));
      q = _mm_mullo_epi16(q, _mm_setr_epi16(256, 256, 256, 256, 256, 128, 128, 0));
      ss = T6_YMM(_mm_unpacklo_epi64(_mm_shuffle_epi32(p, 0x08), q),
                  _mm_blend_epi16(_mm_srli_si128(q, 4), _mm_srli_si128(p, 4), 3));
      d0 = _mm256_madd_epi16(ss, _mm256_loadu_si256(w0));
      d1 = _mm256_madd_epi16(ss, _mm256_loadu_si256(w1));
      d2 = _mm256_madd_epi16(ss, _mm256_loadu_si256(w2));
      d0 = _mm256_hadd_epi32(_mm256_hadd_epi32(d0, d1), _mm256_hadd_epi32(d2, d2));
      p = _mm_srai_epi32(_mm_add_epi32(_mm256_castsi256_si128(d0), _mm256_extracti128_si256(d0, 1)), 14);
      p = _mm_max_epi32(_mm_min_epi32(p, _mm_set1_epi32(2047)), _mm_set1_epi32(-2047));
      s0 = _mm_cvtsi128_si32(p);
      s1 = _mm_extract_epi32(p, 1);
      s2 = _mm_extract_epi32(p, 2);
      q0 = T6SQ(s0);
      q1 = T6SQ(s1);
      q2 = T6SQ(s2);
      pr = T6SQ(t6_cl((s0 + s1 + s2) * 7 >> 4, 2047));
      neg = t6_ac(a, neg, pr < 64 ? 64 : pr > 65472 ? 65472 : pr);
      pr = neg << 16;
      ss = T6_X4(ss);
#define T6_L(w, e)                                                                                           \
  _mm256_storeu_si256(w, _mm256_adds_epi16(_mm256_loadu_si256(w),                                            \
                                           _mm256_mulhrs_epi16(ss, _mm256_set1_epi16((int16_t)(e)))));
      T6_L(w0, ((pr - q0) >> 1) * 28 >> 8)
      T6_L(w1, ((pr - q1) >> 1) * 20 >> 8)
      T6_L(w2, ((pr - q2) >> 1) * 12 >> 8)
#undef T6_L
    }
    t6_tok(m, a, tk, z, run, v, neg);
    i = (v ^ -neg) + neg;
    me[z] = (int8_t)t6_cl(i, 127);
    k.AV[T6_G[z]] = (uint32_t)(v | K7(v) << 16 | K3(v) << 22);
    lastv = v;
    lastr = run;
    nz++;
    if (!z) {
      i += dcp;
      dcq = i;
    }
    i = (int16_t)(i * (z ? qm[z] : t->qm[inter][pl][t->qis[0]][0]));
    F[zz] = (int16_t)i;
    { /* off the edges, in halves, as they are read; as t6_ctx_a2, with no branches */
      const __m128i *const e = (const __m128i *)T6_ET[T6_EK[zz]], g = _mm_set1_epi32(i),
                          h = _mm_set1_epi32((i * 46341) >> 16);
      const __m128i d = _mm_sign_epi32(_mm_xor_si128(g, _mm_and_si128(_mm_xor_si128(g, h), e[1])), e[0]);
      __m128i *const rs = k.RS + (zz >> 3), *const tb = (__m128i *)((int32_t *)(k.RS + (zz & 7)) + 2);
      _mm_storel_epi64(rs, _mm_sub_epi32(_mm_loadl_epi64(rs), d));
      _mm_storel_epi64(tb, _mm_sub_epi32(_mm_loadl_epi64(tb), _mm_unpackhi_epi64(d, d)));
    }
    if (++z == 64) break;
  }
#undef T6_BIT
done:
  m->eob[f] = (uint8_t)z;
  *odc = dcq;
  return z;
}
