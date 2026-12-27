/* Format 6's Vorbis: what takes nearly all of the time, included twice by poavb6c.h: as it is, and for a CPU
   with AVX2 (V6_A2 1). The same numbers. */
#if !V6_A2
/* three sets of weights: their sums, each as a probability's stretch; and what they learn */
V6_INL void v6_dot3(int32_t *s, const int16_t *st, int16_t *const *w, int n)
{
  int i;
  for (i = 0; i < 3; i++) s[i] = v6_clp(v6_dot(st, w[i], n) >> 14, -2047, 2047);
}
V6_INL void v6_train3(int16_t *const *w, const int16_t *st, const int32_t *e, int n)
{
  int i;
  for (i = 0; i < 3; i++) v6_train(w[i], st, e[i], n);
}
/* one decision of a residue value */
V6_INL int v6_bit(V6M *M, ArCore *a, int bit, uint32_t *const *l, int16_t *st, int node, int32_t prior, int fl,
                  const int32_t *cs, int cf)
{
  int32_t s[3], er[3], fs, pr, q, i1, i2, i3, tgt, e, i;
  int16_t *const w[3] = {M->m[0] + cs[0] * V6_NI, M->m[1] + cs[1] * V6_NI, M->m[2] + cs[2] * V6_NI};
  int32_t *wf = M->mf[cf];
  const uint32_t pp = SQZ(prior);
  uint32_t *c0 = l[0] + node, *c1 = l[1] + node, *c2 = l[2] + node, *c3 = l[3] + node, *c4 = l[4] + node;
  const uint32_t v0 = *c0, v1 = *c1, v2 = *c2, v3 = *c3, v4 = *c4;
  /* where the prior alone would read them: mostly the lines that are read */
  __builtin_prefetch(M->ap[1] + ((cs[1] & 1023) * 16 + node) * 33 + ((prior + 2048) >> 7), 1);
  __builtin_prefetch(M->ap[2] + ((cs[2] & 1023) * 16 + node) * 33 + ((prior + 2048) >> 7), 1);
#define V6_IN(v) (prior + ((M->st16[v >> 20] - prior) * M->cfn[v & 1023] >> 16))
  v6_set8(st, V6_IN(v0), V6_IN(v1), V6_IN(v2), V6_IN(v3), V6_IN(v4), prior, 256, fl);
  v6_dot3(s, st, w, V6_NI);
  fs = v6_clp((int32_t)(((int64_t)s[0] * wf[0] + (int64_t)s[1] * wf[1] + (int64_t)s[2] * wf[2] +
                         (int64_t)256 * wf[3]) >>
                        16),
              -2047, 2047);
  pr = SQZ(fs);
  q = pr + v6_apm(M->ap[0], fs, cs[0] & 1023, &i1) + v6_apm(M->ap[1], fs, (cs[1] & 1023) * 16 + node, &i2) +
      v6_apm(M->ap[2], fs, (cs[2] & 1023) * 16 + node, &i3);
  bit = ar_codew(a, bit, (uint32_t)v6_clp(q >> 2, 32, 65504));
  q = bit << 16;
  tgt = q - bit;
  for (i = 0; i < 3; i++) {
    e = q - SQZ(s[i]);
    er[i] = ((e >> 1) * 18 >> 8) & -((uint32_t)(e + 3999) > 7998);
  }
  if (er[0] | er[1] | er[2]) v6_train3(w, st, er, V6_NI);
  e = ((q - pr) >> 4) * 2;
  wf[0] += (s[0] * e) >> 14;
  wf[1] += (s[1] * e) >> 14;
  wf[2] += (s[2] * e) >> 14;
  wf[3] += (256 * e) >> 14;
  v6_apu(M->ap[0], i1, tgt);
  v6_apu(M->ap[1], i2, tgt);
  v6_apu(M->ap[2], i3, tgt);
  *c0 = v6_upc(M, v0, tgt, pp, 250);
  *c1 = v6_upc(M, v1, tgt, pp, 250);
  *c2 = v6_upc(M, v2, tgt, pp, 250);
  *c3 = v6_upc(M, v3, tgt, pp, 250);
  *c4 = v6_upc(M, v4, tgt, pp, 250);
  return bit;
}
#endif
#if V6_A2
/* a decision's inputs that stay for the whole value, as they are and for the mixers' learning */
typedef struct {
  __m128i h;
  __m256i s, t;
} V6In;
/* x * 16, 16 bits, less its last factor of 4: the rest of the product's shift is vpmulhrsw's */
#define V6_X4(x) _mm256_srai_epi16(_mm256_slli_epi16(x, 4), 2)
/* two 32 or 16 bits side by side, and four */
#define V6_2D(a, b) _mm_insert_epi32(_mm_cvtsi32_si128((int)(a)), (int)(b), 1)
#define V6_2W(a, b) _mm_insert_epi16(_mm_cvtsi32_si128(a), b, 1)
#define V6_4D(a, b, c, d) _mm_unpacklo_epi64(V6_2D(a, b), V6_2D(c, d))
#define V6_YMM(a, b) _mm256_inserti128_si256(_mm256_castsi128_si256(a), b, 1)
/* eight counters, v: v6_upc. rec is 131072 / (2 n + 3), which a float holds well enough to be cut the same */
V6_INL V6_TG __m256i v6_up8(__m256i v, __m256i n, int32_t tgt, uint32_t p0, int32_t lim)
{
  const __m256i r = _mm256_cvttps_epi32(_mm256_div_ps(
      _mm256_set1_ps(131072),
      _mm256_cvtepi32_ps(_mm256_add_epi32(_mm256_add_epi32(n, n), _mm256_set1_epi32(3)))));
  const __m256i no = _mm256_cmpeq_epi32(n, _mm256_setzero_si256());
  __m256i x = _mm256_or_si256(v, _mm256_and_si256(no, _mm256_set1_epi32((int)(p0 << 16)))), y;
  y = _mm256_mullo_epi32(_mm256_sub_epi32(_mm256_set1_epi32(tgt), _mm256_srli_epi32(x, 16)), r);
  x = _mm256_add_epi32(x, _mm256_slli_epi32(_mm256_srli_epi32(y, 16), 16));
  return _mm256_sub_epi32(x, _mm256_cmpgt_epi32(_mm256_set1_epi32(lim), n));
}
/* five, to where they are */
V6_INL V6_TG void v6_up5(uint32_t *c0, uint32_t *c1, uint32_t *c2, uint32_t *c3, uint32_t *c4, __m256i v,
                         __m256i n, int32_t tgt, uint32_t p0, int32_t lim)
{
  const __m256i x = v6_up8(v, n, tgt, p0, lim);
  const __m128i p = _mm256_castsi256_si128(x);
  *c0 = (uint32_t)_mm_cvtsi128_si32(p);
  *c1 = (uint32_t)_mm_extract_epi32(p, 1);
  *c2 = (uint32_t)_mm_extract_epi32(p, 2);
  *c3 = (uint32_t)_mm_extract_epi32(p, 3);
  *c4 = (uint32_t)_mm_cvtsi128_si32(_mm256_extracti128_si256(x, 1));
}
/* one decision of a residue value: v6_bit's sums, the five tables' together */
V6_INL V6_TG int v6_bit_a2(V6M *M, ArCore *a, int bit, uint32_t *const *l, const V6In *in, int node,
                           int32_t prior, int fl, const int32_t *cs, int cf)
{
  int32_t s[4] __attribute__((aligned(16))), fs, pr, q, i1, i2, i3, tgt, e;
  int16_t *const w0 = M->m[0] + cs[0] * V6_NI, *const w1 = M->m[1] + cs[1] * V6_NI,
                 *const w2 = M->m[2] + cs[2] * V6_NI;
  int32_t *wf = M->mf[cf];
  uint32_t *const c0 = l[0] + node, *const c1 = l[1] + node, *const c2 = l[2] + node, *const c3 = l[3] + node,
                  *const c4 = l[4] + node;
  const __m128i lo16 = _mm_set1_epi32(65535), v0 = V6_4D(*c0, *c1, *c2, *c3), v4 = _mm_cvtsi32_si128((int)*c4),
                n0 = _mm_and_si128(v0, lo16), n4 = _mm_and_si128(v4, lo16);
  __m256i s0, t0, x, y, z;
  __m128i d, k, p, o;
  __builtin_prefetch(M->ap[1] + ((cs[1] & 1023) * 16 + node) * 33 + ((prior + 2048) >> 7), 1);
  __builtin_prefetch(M->ap[2] + ((cs[2] & 1023) * 16 + node) * 33 + ((prior + 2048) >> 7), 1);
  /* the inputs: from prior to what the counter says, by a third for each time it was seen */
#define V6_ST(c) M->st16[*(c) >> 20]
  d = _mm_unpacklo_epi64(_mm_unpacklo_epi32(V6_2W(V6_ST(c0), V6_ST(c1)), V6_2W(V6_ST(c2), V6_ST(c3))),
                         _mm_cvtsi32_si128(V6_ST(c4)));
  p = _mm_set1_epi16((int16_t)prior);
  d = _mm_sub_epi16(d, p);
  k = _mm_packs_epi32(n0, n4);
  o = _mm_or_si128(_mm_and_si128(_mm_cmpeq_epi16(k, _mm_set1_epi16(1)), _mm_set1_epi16(21845)),
                   _mm_and_si128(_mm_cmpeq_epi16(k, _mm_set1_epi16(2)), _mm_set1_epi16(43690 - 65536)));
  d = _mm_add_epi16(_mm_mulhi_epi16(d, o), _mm_and_si128(d, _mm_cmpgt_epi16(k, _mm_set1_epi16(1))));
  d = _mm_add_epi16(d, p);
  d = _mm_blend_epi16(d, _mm_insert_epi16(_mm_setr_epi16(0, 0, 0, 0, 0, 0, 256, 0), fl, 7), 0xC0);
  s0 = _mm256_inserti128_si256(_mm256_castsi128_si256(d), in->h, 1);
#define V6_D(w)                                                                                              \
  _mm256_add_epi32(_mm256_madd_epi16(s0, *(const __m256i *)(w)),                                             \
                   _mm256_madd_epi16(in->s, *(const __m256i *)((w) + 16)))
  x = V6_D(w0);
  y = V6_D(w1);
  z = V6_D(w2);
  x = _mm256_hadd_epi32(_mm256_hadd_epi32(x, y), _mm256_hadd_epi32(z, z));
  p = _mm_srai_epi32(_mm_add_epi32(_mm256_castsi256_si128(x), _mm256_extracti128_si256(x, 1)), 14);
  p = _mm_max_epi32(_mm_min_epi32(p, _mm_set1_epi32(2047)), _mm_set1_epi32(-2047));
  _mm_store_si128((__m128i *)s, p);
  fs = v6_clp((int32_t)(((int64_t)s[0] * wf[0] + (int64_t)s[1] * wf[1] + (int64_t)s[2] * wf[2] +
                         (int64_t)256 * wf[3]) >>
                        16),
              -2047, 2047);
  pr = SQZ(fs);
  q = pr + v6_apm(M->ap[0], fs, cs[0] & 1023, &i1) + v6_apm(M->ap[1], fs, (cs[1] & 1023) * 16 + node, &i2) +
      v6_apm(M->ap[2], fs, (cs[2] & 1023) * 16 + node, &i3);
  bit = ar_codew(a, bit, (uint32_t)v6_clp(q >> 2, 32, 65504));
  q = bit << 16;
  tgt = q - bit;
  /* the weights */
  p = _mm_insert_epi32(_mm_insert_epi32(_mm_cvtsi32_si128(SQZ(s[0])), SQZ(s[1]), 1), SQZ(s[2]), 2);
  o = _mm_sub_epi32(_mm_blend_epi16(_mm_set1_epi32(q), _mm_setzero_si128(), 0xC0), p);
  p = _mm_and_si128(_mm_srai_epi32(_mm_madd_epi16(_mm_srai_epi32(o, 1), _mm_set1_epi32(18)), 8),
                    _mm_cmpgt_epi32(_mm_abs_epi32(o), _mm_set1_epi32(3999)));
  if (!_mm_testz_si128(p, p)) {
    t0 = V6_X4(s0);
#define V6_L(w, e)                                                                                           \
  {                                                                                                          \
    const __m256i g = e;                                                                                     \
    __m256i *const u = (__m256i *)(w);                                                                       \
    u[0] = _mm256_adds_epi16(u[0], _mm256_mulhrs_epi16(t0, g));                                              \
    u[1] = _mm256_adds_epi16(u[1], _mm256_mulhrs_epi16(in->t, g));                                           \
  }
    V6_L(w0, _mm256_broadcastw_epi16(p))
    V6_L(w1, _mm256_broadcastw_epi16(_mm_srli_si128(p, 4)))
    V6_L(w2, _mm256_broadcastw_epi16(_mm_srli_si128(p, 8)))
  }
  e = ((q - pr) >> 4) * 2;
  wf[0] += (s[0] * e) >> 14;
  wf[1] += (s[1] * e) >> 14;
  wf[2] += (s[2] * e) >> 14;
  wf[3] += (256 * e) >> 14;
  v6_apu(M->ap[0], i1, tgt);
  v6_apu(M->ap[1], i2, tgt);
  v6_apu(M->ap[2], i3, tgt);
  v6_up5(c0, c1, c2, c3, c4, V6_YMM(v0, v4), V6_YMM(n0, n4), tgt, (uint32_t)SQZ(prior), 250);
  return bit;
}
/* eight of v6_h2 */
V6_INL V6_TG __m256i v6_h8(__m256i a, __m256i b)
{
  a = _mm256_mullo_epi32(_mm256_xor_si256(a, _mm256_mullo_epi32(b, _mm256_set1_epi32((int)0x9E3779B1u))),
                         _mm256_set1_epi32((int)0x85EBCA6Bu));
  return _mm256_mullo_epi32(_mm256_xor_si256(a, _mm256_srli_epi32(a, 15)), _mm256_set1_epi32((int)0xC2B2AE3Du));
}
#undef V6_D
#undef V6_L
/* v6_sad8 with 32 bytes at a time */
V6_INL V6_TG void v6_sad8_a2(uint16_t *d, const uint8_t *a, const uint8_t *b)
{
  const __m256i x = *(const __m256i *)a, y = *(const __m256i *)(a + 32), *q = (const __m256i *)b;
  __m256i s, t;
#define V6_S2(k) _mm256_add_epi64(_mm256_sad_epu8(x, q[2 * (k)]), _mm256_sad_epu8(y, q[2 * (k) + 1]))
#define V6_S8(k)                                                                                             \
  _mm256_or_si256(_mm256_or_si256(V6_S2(k), _mm256_slli_epi64(V6_S2(k + 1), 16)),                            \
                  _mm256_or_si256(_mm256_slli_epi64(V6_S2(k + 2), 32), _mm256_slli_epi64(V6_S2(k + 3), 48)))
  s = V6_S8(0);
  t = V6_S8(4);
  s = _mm256_add_epi16(_mm256_unpacklo_epi64(s, t), _mm256_unpackhi_epi64(s, t));
  _mm_storeu_si128((__m128i *)d, _mm_add_epi16(_mm256_castsi256_si128(s), _mm256_extracti128_si256(s, 1)));
}
#undef V6_S2
#undef V6_S8
#endif
#if V6_A2
V6_INL V6_TG int v6_sign_a2(V6M *M, ArCore *a, int bit, int32_t prior, const uint32_t *cx, int sel,
                            const int16_t *sc, const int16_t *so)
{
  __m128i *const w = (__m128i *)(M->ms + sel * 16);
  const __m128i h = LDU(sc - 6);
  __m128i d, e, v0, v4, n0, n4;
  int s, p;
#define V6_CS(q) (M->sg[q] + (cx[q] >> 18))
  uint32_t *const c0 = V6_CS(0), *const c1 = V6_CS(1), *const c2 = V6_CS(2), *const c3 = V6_CS(3),
                  *const c4 = V6_CS(4);
  v0 = V6_4D(*c0, *c1, *c2, *c3);
  v4 = _mm_cvtsi32_si128((int)*c4);
  n0 = _mm_and_si128(v0, _mm_set1_epi32(65535));
  n4 = _mm_and_si128(v4, _mm_set1_epi32(65535));
  d = _mm_unpacklo_epi64(_mm_unpacklo_epi32(V6_2W(V6_ST(c0), V6_ST(c1)), V6_2W(V6_ST(c2), V6_ST(c3))),
                         V6_2W(V6_ST(c4), prior));
  /* never seen: the prior */
  e = _mm_cmpeq_epi16(_mm_packs_epi32(n0, n4), _mm_setr_epi16(0, 0, 0, 0, 0, -1, -1, -1));
  d = _mm_blendv_epi8(d, _mm_set1_epi16((int16_t)prior), e);
  d = _mm_insert_epi16(_mm_insert_epi16(d, so ? so[0] : 0, 6), so ? so[-1] : 0, 7);
  e = _mm_add_epi32(_mm_madd_epi16(d, w[0]), _mm_madd_epi16(h, w[1]));
  e = _mm_add_epi32(e, _mm_shuffle_epi32(e, 0x4E));
  e = _mm_add_epi32(e, _mm_shuffle_epi32(e, 0xB1));
  s = v6_clp(_mm_cvtsi128_si32(e) >> 14, -2047, 2047);
  p = SQZ(s);
  bit = ar_codew(a, bit, (uint32_t)p);
  e = _mm_set1_epi16((int16_t)((((bit << 16) - p) * 40) >> 12));
#define V6_L(k, x)                                                                                           \
  w[k] = _mm_adds_epi16(w[k], _mm_mulhrs_epi16(_mm_srai_epi16(_mm_slli_epi16(x, 4), 2), e));
  V6_L(0, d)
  V6_L(1, h)
#undef V6_L
#undef V6_ST
#undef V6_CS
  v6_up5(c0, c1, c2, c3, c4, V6_YMM(v0, v4), V6_YMM(n0, n4), bit ? 65535 : 0, (uint32_t)SQZ(prior), 255);
  return bit;
}
#else
V6_INL V6_TG int V6_F(v6_sign)(V6M *M, ArCore *a, int bit, int32_t prior, const uint32_t *cx, int sel, const int16_t *sc,
                   const int16_t *so)
{
  int16_t st[16] V6_AL;
  int i, s, p, tgt, x[5];
  int16_t *w = M->ms + sel * 16;
  uint32_t *sp[5], p0 = SQZ(prior);
  for (i = 0; i < 5; i++) {
    sp[i] = M->sg[i] + (cx[i] >> 18);
    x[i] = M->st16[*sp[i] >> 20];
    if (!*sp[i]) x[i] = prior; /* never seen */
  }
  v6_set8(st, x[0], x[1], x[2], x[3], x[4], prior, so ? so[0] : 0, so ? so[-1] : 0);
  put8(st + 8, sc - 6, 0);
  s = v6_clp(v6_dot(st, w, 16) >> 14, -2047, 2047);
  p = SQZ(s);
  bit = ar_codew(a, bit, (uint32_t)p);
  v6_train(w, st, (((bit << 16) - p) * 40) >> 12, 16);
  tgt = bit ? 65535 : 0;
  for (i = 0; i < 5; i++) *sp[i] = v6_upc(M, *sp[i], tgt, p0, 255);
  return bit;
}
#endif
/* one residue vector; pos: its place in the residue's own domain; returns the entry */
static V6_TG uint32_t V6_F(v6_vec)(V6M *M, ArCore *a, const V6Book *b, uint32_t val, V6Part *g, int pos,
                                   int step)
{
  const int lv = b->lv, z = b->z, bf = g->bf, nch = g->nch;
  int k, ci, bin, d, i, bit, hr = M->hr;
  uint32_t rest = val, e = 0, pw = 1;
#if V6_A2
  V6In in;
#define V6_BIT(b, node, pr, cf) v6_bit_a2(M, a, b, l, &in, node, pr, fl - 700, cs, cf)
#else
  int16_t st[V6_NI] V6_AL;
#define V6_BIT(b, node, pr, cf) v6_bit(M, a, b, l, st, node, pr, fl - 700, cs, cf)
#endif
  int32_t cs[V6_NM];
  uint32_t *l[V6_NC];
  if (nch > 1) {
    bin = (int)((uint64_t)(uint32_t)pos * g->rc >> 32);
    ci = pos - bin * nch;
  } else {
    ci = 0;
    bin = pos;
  }
  for (k = 0; k < b->dims; k++) {
    if (k) {
      if (nch > 1) {
        if (++ci == nch) {
          ci = 0;
          bin++;
        }
      } else bin += step;
    }
    const int c = g->chs[ci], j = bin + V6_PAD;
    /* all of the channel's arrays at one index */
    const intptr_t at = (intptr_t)c * V6_LW + j, ab = at + (intptr_t)bf * (V6_MAXC * V6_LW);
#define V6_AT(f) ((__typeof__(&M->f[0][0]))((uint8_t *)M + offsetof(V6M, f)))
#define V6_AB(f) ((__typeof__(&M->f[0][0][0]))((uint8_t *)M + offsetof(V6M, f)))
    const int16_t *pr = b->pri + b->prioff[k] + (intptr_t)e * (lv + 2);
    if (pr[2 + z] != V6P_NONE) {
      d = pr[2 + z];
      if (a->enc) rest = (uint32_t)((uint64_t)rest * b->rc >> 32);
    } else {
      const int cb = c > 0, two = nch > 1 || cb,
                oc = ci        ? g->chs[ci - 1]
                     : nch > 1 ? g->chs[1]
                     : cb      ? c - 1
                               : c,
                oj = cb ? 0 : -1;
      const intptr_t ao = (intptr_t)oc * V6_LW + j;
      const int16_t *cu = V6_AT(cu) + at, *co = V6_AT(cu) + ao, *fa = V6_AB(fx) + ab;
      const int32_t e0 = V6_AT(acc)[at], pz = pr[0] == V6P_YES ? 2047 : pr[0],
                    fl = FLV(V6_AT(curve)[at - V6_PAD]);
      const uint32_t base = (uint32_t)(g->book * 2 + cb) * 8 + (uint32_t)g->pass,
                     l0 = V6_LV(cu[0]) | (uint32_t)(e0 < 0) << 5, lp = two ? V6_LV(co[oj]) : 0,
                     la1 = V6_LV(cu[-1]);
      const int32_t lpq = V6_AB(pq)[ab], qpv = (int32_t)V6_LV(cu[0] > lpq ? cu[0] : lpq),
                    hq = v6_hqt[(hr + 4) >> 3], nq = g->nzp > 6 ? 7 : g->nzp, cbo = cb * 4096;
      const int rem = g->psz - g->posp - k,
                rq = v6_log[v6_clp(rem, 1, 17)];
      int dr = z, rk;
      if (M->kn) {
        int want = bin < g->kn ? g->kb[c * (intptr_t)g->kn + bin] : 0;
        want = want * 16 - e0;
        dr = b->near[v6_clp((want >> 4) + 512, 0, 1023)];
      }
      rk = dr - z;
#define V6_LINE(q, base, A)                                                                                  \
  (M->t[q] + ((size_t)(v6_h2(base, (uint32_t)(A) + ((uint32_t)q << 28)) >> (32 - V6_TB)) << 4))
#define V6_CTX(q, A)                                                                                         \
  {                                                                                                          \
    l[q] = V6_LINE(q, base, A);                                                                              \
    __builtin_prefetch(l[q], 1);                                                                             \
  }
      V6_CTX(0, lp | la1 << 6)
      V6_CTX(1, (uint32_t)bin | l0 << 16)
      V6_CTX(2, l0 | lp << 6 | (uint32_t)V6_LV(V6_AT(rm)[at]) << 12)
      V6_CTX(3, (uint32_t)rq | (uint32_t)nq << 3 | V6_LV(g->mxp + V6_Z0) << 6 | (uint32_t)g->ncl << 12)
      V6_CTX(4, (uint32_t)(v6_clp(rk, -15, 15) + 16) | (uint32_t)hq << 5)
      if (a->enc) {
        const uint32_t r = (uint32_t)((uint64_t)rest * b->rc >> 32);
        d = b->rankof[rest - r * (uint32_t)lv];
        rest = r;
      } else d = z;
#if V6_A2
#define V6_LD4(p) _mm_loadl_epi64((const __m128i *)(p))
      in.h = LDU(cu - 6);
      in.s = V6_YMM(_mm_unpacklo_epi64(V6_LD4(two ? co - 2 : v6_zeros),
                                       _mm_sub_epi16(V6_LD4(fa - 2), _mm_set1_epi16((int16_t)(fl + 192)))),
                    _mm_unpacklo_epi64(V6_LD4(V6_AT(rm) + at - 2), V6_LD4(V6_AB(pq) + ab - 2)));
      in.t = V6_X4(in.s);
#else
      put8(st + 8, cu - 6, 0);
      put44(st + 16, two ? co - 2 : v6_zeros, fa - 2, fl + 192);
      put44(st + 24, V6_AT(rm) + at - 2, V6_AB(pq) + ab - 2, 0);
#endif
      const uint32_t sa = two ? V6_SG(V6_AT(acc)[ao + oj]) : 0;
#if V6_A2
      /* the sign's lines: before the first decision, which is half of the time that it is not 0 */
      uint32_t c5[8] __attribute__((aligned(32)));
      _mm256_store_si256(
          (__m256i *)c5,
          v6_h8(_mm256_set1_epi32((int)base),
                _mm256_setr_epi32((int)l0, (int)(sa | lp << 2 | V6_SG(V6_AT(acc)[at - 1]) << 8 | 1u << 28),
                                  (int)((e ^ (uint32_t)k << 24) + (2u << 28)), (int)((uint32_t)bin | 3u << 28),
                                  (int)((dr > z ? 2u : dr < z) | (uint32_t)hq << 2 | 4u << 28), 0, 0, 0)));
      for (i = 0; i < 5; i++) __builtin_prefetch(M->sg[i] + (c5[i] >> 18), 1);
#endif
      if (pr[0] == V6P_YES) bit = 1;
      else {
        cs[0] = (g->book & 15) * 64 + ((bin >> 3) & 63) + cbo;
        cs[1] = ((((pz + 2048) >> 7) * 32 + qpv) & 1023) + cbo;
        cs[2] = hq * 32 + v6_clp(rk, -7, 7) + 8 + cbo;
        bit = V6_BIT(d != z, 0, pz, 0);
      }
      if (!bit) d = z;
      else {
        int tv, t;
        int32_t q;
        if (pr[1] == V6P_YES) bit = 1;
        else if (pr[1] == V6P_NO) bit = 0;
        else {
#if !V6_A2
          uint32_t c5[5];
          c5[0] = v6_h2(base, l0);
          c5[1] = v6_h2(base, sa | lp << 2 | V6_SG(V6_AT(acc)[at - 1]) << 8 | 1u << 28);
          c5[2] = v6_h2(base, (e ^ (uint32_t)k << 24) + (2u << 28));
          c5[3] = v6_h2(base, (uint32_t)bin | 3u << 28);
          c5[4] = v6_h2(base, (dr > z ? 2u : dr < z) | (uint32_t)hq << 2 | 4u << 28);
#endif
          bit = V6_F(v6_sign)(M, a, d > z, v6_clp(pr[1], -2047, 2047), c5,
                        (hq > 3) + 2 * (hq > 8) + 4 * (int)V6_SG(e0) + 12 * (int)sa + 36 * cb, V6_AT(sc) + at,
                        two ? V6_AT(sc) + ao : 0);
        }
        t = bit * 2 - 1; /* no branch: half of them would be wrong guesses */
        tv = (d - z) * t - 1;
        for (i = 0;; i++) {
          q = pr[2 + z + t * (i + 1)];
          if (q == V6P_END) break;
          if (q != V6P_SKIP) {
            cs[0] = 1024 + (g->book & 31) * 32 + (i < 15 ? i : 15) * 2 + bit + cbo;
            cs[1] = 1024 + ((((q + 2048) >> 7) * 32 + qpv) & 1023) + cbo;
            cs[2] = 1024 + hq * 32 + v6_clp(rk * t - i, -3, 3) + 4 + 8 * (i > 2 ? 2 : i) + cbo;
            if (!V6_BIT(tv > i, 1 + (i < 14 ? i : 14), q, 1 + (i > 0)))
              break;
          }
        }
        d = z + t * (1 + i);
      }
      if (M->kn) hr += ((255 & -(d == dr)) - hr) / 8 & -((d != z) | (dr != z));
    }
    d = b->byrank[d];
    e += (uint32_t)d * pw;
    pw *= (uint32_t)lv;
    d = b->valq[d];
    v6_setval(M, c, j, d, g);
  }
  M->hr = hr;
  g->posp += b->dims;
  return e;
}
/* the K nearest by floors (sg) or, with sc, by floors and classes: the floors' distances are kept in hd as
   far as fstop. The newest first; an equal one that is older does not go in, so it ends when none can be
   nearer. What it compares is limited by the symbols the packets have: tiny ones, by the million, do not
   take many times what their symbols do */
static V6_TG int V6_F(v6_find)(V6M *M, const uint8_t *sg, const uint8_t *sc, int kind, int prefer, int K,
                               int *ref, int *sco)
{
  const int lo = M->hlo;
  int i, k = 0, j, worst = 1 << 30;
  for (i = M->nh - 1; i >= lo; i--) {
    const int h = i & (V6_HMAX - 1);
    int d;
    /* eight at once: those that go in, few, by themselves */
    if ((i & 7) == 7 && k == K && worst > 3 && M->credit >= 8 && i - 7 >= lo && (!sc || i - 7 > M->fstop) &&
        prefer >> 3 != i >> 3) {
      uint16_t s8[8], *t = M->hd + h - 7;
      const uint8_t *kd = M->hk + h - 7;
      int n, m;
      if (sc) {
        V6_F(v6_sad8)(s8, sc, M->sic[h - 7]);
        for (j = 0; j < 8; j++) s8[j] = (uint16_t)(s8[j] + t[j]);
        t = s8;
      } else V6_F(v6_sad8)(t, sg, M->sig[h - 7]);
      m = v6_which(kd, kind, t, (worst >> 2) - 1, &n);
      M->credit -= n;
      i -= 7;
      while (m) {
        const int q = 31 - __builtin_clz((uint32_t)m);
        m ^= 1 << q;
        d = t[q] * 4 + 3;
        if (d >= worst) continue;
        for (j = K - 1; j > 0 && sco[j - 1] > d; j--) {
          sco[j] = sco[j - 1];
          ref[j] = ref[j - 1];
        }
        sco[j] = d;
        ref[j] = i + q;
        worst = sco[K - 1];
        if (worst <= 3) { /* it may end before the block does: from there on, one by one */
          for (j = 0; j < q; j++) M->credit += kd[j] == kind;
          i += q;
          break;
        }
      }
      continue;
    }
    if (worst <= 3 && (prefer < 0 || i < prefer)) break;
    if (M->hk[h] != kind) continue;
    if (M->credit <= 0) break;
    M->credit--;
    if (sc) {
      d = i > M->fstop ? M->hd[h] : v6_sad(sg, M->sig[h], V6_SGN / 2);
      if (d * 4 >= worst) continue;
      d += v6_sad(sc, M->sic[h], V6_SGN / 2);
    } else {
      d = v6_sad(sg, M->sig[h], V6_SGN / 2);
      M->hd[h] = (uint16_t)d;
    }
    d = d * 4 + (i != prefer ? 3 : 0);
    if (k < K || d < worst) {
      if (k < K) k++;
      for (j = k - 1; j > 0 && sco[j - 1] > d; j--) {
        sco[j] = sco[j - 1];
        ref[j] = ref[j - 1];
      }
      sco[j] = d;
      ref[j] = i;
      if (k == K) worst = sco[k - 1];
    }
  }
  if (!sc) M->fstop = i;
  return k;
}
#undef V6_BIT
#undef V6_AT
#undef V6_AB
#undef V6_LINE
#undef V6_CTX
/* ---- floors, classes, flags ---- */
#if V6_A2
/* v6_dot3's sums of three */
#define V6_S3(x, y, z)                                                                                       \
  {                                                                                                          \
    x = _mm256_hadd_epi32(_mm256_hadd_epi32(x, y), _mm256_hadd_epi32(z, z));                                 \
    p = _mm_srai_epi32(_mm_add_epi32(_mm256_castsi256_si128(x), _mm256_extracti128_si256(x, 1)), 14);        \
    p = _mm_max_epi32(_mm_min_epi32(p, _mm_set1_epi32(2047)), _mm_set1_epi32(-2047));                        \
  }
/* v6_other's lines at a node */
#define V6_OI(k, node)                                                                                       \
  _mm256_and_si256(_mm256_add_epi32(_mm256_srli_epi32(_mm256_loadu_si256((const __m256i *)(M->ocx + (k))),   \
                                                      32 - V6_OB),                                           \
                                    _mm256_set1_epi32((int)((uint32_t)(node) * 0x9E5u))),                    \
                   _mm256_set1_epi32((1 << V6_OB) - 1))
static V6_TG int v6_other_a2(V6M *M, ArCore *a, int bit, int node, int prior, int s1, int s2, int s3, int n0,
                             int n1)
{
  __m256i *const w0 = (__m256i *)(M->ow[0] + (s1 & 1023) * V6_ON),
                 *const w1 = (__m256i *)(M->ow[1] + (s2 & 1023) * V6_ON),
                 *const w2 = (__m256i *)(M->ow[2] + (s3 & 1023) * V6_ON);
  uint32_t ix[16] __attribute__((aligned(32))), u[16] __attribute__((aligned(32)));
  int32_t s[4] __attribute__((aligned(16)));
  const __m256i lo16 = _mm256_set1_epi32(65535);
  __m256i v, vv, n, nn, st, x, y, z;
  __m128i p, o;
  int i, fs, pr, pa, q, i1, tgt;
  _mm256_store_si256((__m256i *)ix, V6_OI(0, node));
  _mm256_store_si256((__m256i *)(ix + 8), V6_OI(8, node));
#define V6_OP(k) (M->ot[k] + ix[k])
#define V6_OL(k) *V6_OP(k)
#define V6_OT(k) M->st16[V6_OL(k) >> 20]
#define V6_O4(k) _mm_unpacklo_epi32(V6_2W(V6_OT(k), V6_OT(k + 1)), V6_2W(V6_OT(k + 2), V6_OT(k + 3)))
  v = V6_YMM(V6_4D(V6_OL(0), V6_OL(1), V6_OL(2), V6_OL(3)), V6_4D(V6_OL(4), V6_OL(5), V6_OL(6), V6_OL(7)));
  vv = _mm256_castsi128_si256(V6_4D(V6_OL(8), V6_OL(9), V6_OL(10), V6_OL(11)));
  vv = _mm256_inserti128_si256(vv, _mm_setzero_si128(), 1);
  n = _mm256_and_si256(v, lo16);
  nn = _mm256_and_si256(vv, lo16);
  /* a quarter of what the counter says for each time it was seen, to four */
  st = V6_YMM(_mm_unpacklo_epi64(V6_O4(0), V6_O4(4)), V6_O4(8));
  x = _mm256_permute4x64_epi64(_mm256_packs_epi32(n, nn), 0xD8);
  st = _mm256_mullo_epi16(st, _mm256_min_epi16(x, _mm256_set1_epi16(4)));
  st = _mm256_srai_epi16(_mm256_add_epi16(st, _mm256_srli_epi16(_mm256_srai_epi16(st, 15), 14)), 2);
  st = _mm256_blend_epi32(st, _mm256_set1_epi64x((int64_t)(256 << 16 | (prior & 65535))), 0xC0);
  x = _mm256_madd_epi16(st, *w0);
  y = _mm256_madd_epi16(st, *w1);
  z = _mm256_madd_epi16(st, *w2);
  V6_S3(x, y, z)
  _mm_store_si128((__m128i *)s, p);
  fs = (s[0] + s[1] + s[2]) / 3;
  pr = SQZ(fs);
  pa = v6_apm(M->oa, fs, s1 & 1023, &i1);
  bit = ar_codew(a, bit, (uint32_t)v6_clp((pr + pa) >> 1, 32, 65504));
  n0 = bit ? n1 : n0;
  if (n0 > 0) {
    _mm256_store_si256((__m256i *)u, V6_OI(0, n0));
    _mm256_store_si256((__m256i *)(u + 8), V6_OI(8, n0));
    for (i = 0; i < V6_OC; i++) __builtin_prefetch(M->ot[i] + u[i], 1);
  }
  q = bit << 16;
  tgt = q - bit;
  p = _mm_unpacklo_epi64(V6_2D(SQZ(s[0]), SQZ(s[1])), _mm_cvtsi32_si128(SQZ(s[2])));
  o = _mm_srai_epi32(_mm_sub_epi32(_mm_set1_epi32(q), p), 1);
  o = _mm_srai_epi32(_mm_madd_epi16(o, _mm_set1_epi32(40)), 8);
  st = V6_X4(st);
  *w0 = _mm256_adds_epi16(*w0, _mm256_mulhrs_epi16(st, _mm256_broadcastw_epi16(o)));
  *w1 = _mm256_adds_epi16(*w1, _mm256_mulhrs_epi16(st, _mm256_broadcastw_epi16(_mm_srli_si128(o, 4))));
  *w2 = _mm256_adds_epi16(*w2, _mm256_mulhrs_epi16(st, _mm256_broadcastw_epi16(_mm_srli_si128(o, 8))));
  v6_apu(M->oa, i1, tgt);
  _mm256_store_si256((__m256i *)u, v6_up8(v, n, tgt, (uint32_t)SQZ(prior), 127));
  _mm256_store_si256((__m256i *)(u + 8), v6_up8(vv, nn, tgt, (uint32_t)SQZ(prior), 127));
  for (i = 0; i < V6_OC; i++) V6_OL(i) = u[i];
  return bit;
}
/* v6_h3 of eight at a time */
#define V6_K(x) _mm256_set1_epi32((int)(x))
static V6_TG void v6_oslot_a2(V6M *M, const uint32_t *c, int node)
{
  uint32_t ix[16] __attribute__((aligned(32)));
  int i;
  for (i = 0; i < 16; i += 8) {
    __m256i h = i ? _mm256_castsi128_si256(LDU(c + 8)) : _mm256_loadu_si256((const __m256i *)c);
    h = _mm256_add_epi32(_mm256_mullo_epi32(h, V6_K(2654435761u)),
                         _mm256_mullo_epi32(_mm256_add_epi32(V6_K(i), _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7)),
                                            V6_K(2246822519u)));
    h = _mm256_add_epi32(h, V6_K(3266489917u * 7));
    h = _mm256_mullo_epi32(_mm256_xor_si256(h, _mm256_srli_epi32(h, 15)), V6_K(668265263u));
    h = _mm256_mullo_epi32(_mm256_xor_si256(h, _mm256_srli_epi32(h, 13)), V6_K(2246822519u));
    h = _mm256_xor_si256(h, _mm256_srli_epi32(h, 16));
    if (i) _mm_storeu_si128((__m128i *)(M->ocx + 8), _mm256_castsi256_si128(h));
    else _mm256_storeu_si256((__m256i *)M->ocx, h);
    h = _mm256_add_epi32(_mm256_srli_epi32(h, 32 - V6_OB), V6_K((uint32_t)node * 0x9E5u));
    _mm256_store_si256((__m256i *)(ix + i), _mm256_and_si256(h, V6_K((1 << V6_OB) - 1)));
  }
  for (i = 0; i < V6_OC; i++) __builtin_prefetch(M->ot[i] + ix[i], 1);
}
#undef V6_K
#undef V6_OI
#undef V6_OP
#undef V6_OL
#undef V6_OT
#undef V6_O4
#undef V6_S3
#else
/* n0, n1: the node after a 0 and after a 1, for its lines to come while this one learns; under 1: none */
static int v6_other(V6M *M, ArCore *a, int bit, int node, int prior, int s1, int s2, int s3, int n0, int n1)
{
  int16_t st[V6_ON] V6_AL;
  int16_t *w[3] = {M->ow[0] + (s1 & 1023) * V6_ON, M->ow[1] + (s2 & 1023) * V6_ON,
                   M->ow[2] + (s3 & 1023) * V6_ON};
  uint32_t *sp[V6_OC], p0 = SQZ(prior);
  int i, s[3], er[3], fs, pr, pa, q, i1, tgt;
  for (i = 0; i < V6_OC; i++) {
    uint32_t v;
    int n, x;
    sp[i] = V6_OSP(i, node);
    v = *sp[i];
    n = v & 65535;
    x = M->st16[v >> 20];
    st[i] = (int16_t)(x * (n < 4 ? n : 4) / 4);
  }
  st[12] = (int16_t)prior;
  st[13] = 256;
  st[14] = st[15] = 0;
  v6_dot3(s, st, w, V6_ON);
  fs = (s[0] + s[1] + s[2]) / 3;
  pr = SQZ(fs);
  pa = v6_apm(M->oa, fs, s1 & 1023, &i1);
  bit = ar_codew(a, bit, (uint32_t)v6_clp((pr + pa) >> 1, 32, 65504));
  n0 = bit ? n1 : n0;
  if (n0 > 0)
    for (i = 0; i < V6_OC; i++) __builtin_prefetch(V6_OSP(i, n0), 1);
  q = bit << 16;
  tgt = q - bit;
  for (i = 0; i < 3; i++) er[i] = ((q - SQZ(s[i])) >> 1) * 40 >> 8;
  v6_train3(w, st, er, V6_ON);
  v6_apu(M->oa, i1, tgt);
  for (i = 0; i < V6_OC; i++) *sp[i] = v6_upc(M, *sp[i], tgt, p0, 127);
  return bit;
}
static void v6_oslot(V6M *M, const uint32_t *c, int node)
{
  int i;
  for (i = 0; i < V6_OC; i++) {
    M->ocx[i] = v6_h3(c[i], (uint32_t)i, 7);
    __builtin_prefetch(V6_OSP(i, node), 1);
  }
}
#endif
