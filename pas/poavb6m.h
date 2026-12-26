/* Format 6's Vorbis, 2 of 3: the model's memory, its counters, mixers and tables. Integers only, 16-bit
   vectors with a plain C twin (POA_SSE2 0) that gives the same bytes. */
#define V6_INL static inline __attribute__((always_inline))
#define V6_AL __attribute__((aligned(64)))
#define V6_HN 4096 /* half the largest block */
#define V6_PAD 32
#define V6_LW (V6_HN + 2 * V6_PAD + 32)
#define V6_Z0 (-192)
#define V6_MAXC 8 /* channels */
#define V6_CLSN 4200 /* partitions of a residue */
#define V6_NC 5 /* context tables */
#define V6_NI 32 /* inputs: tables, prior, bias, 1; levels: 8 + 4 x 4 */
#define V6_NM 3 /* weight sets */
#define V6_TB 14 /* log2 of a table's lines of 16 counters */
#define V6_OC 12
#define V6_ON 16
#define V6_OB 16
#define V6_SGN 128 /* a packet's signature */
#define V6_KR 8 /* candidates */
#define V6_FKR 4
#define V6_RINGB 22 /* log2 of the bytes kept of earlier packets */
#define V6_HMAX 8192 /* packets kept */
#define V6_CRMAX (1 << 18) /* the search's credit: at most, and a packet's */
#define V6_CRPK 1024
#define V6_CRSYM 256
V6_INL void v6_zero(void *p, int64_t n)
{
  uint8_t *d = (uint8_t *)p;
  int64_t i;
  for (i = 0; i < n; i++) d[i] = 0;
}
V6_INL void v6_copy(void *p, const void *q, int64_t n)
{
  uint8_t *restrict d = (uint8_t *)p;
  const uint8_t *restrict s = (const uint8_t *)q;
  int64_t i;
  for (i = 0; i < n; i++) d[i] = s[i];
}
V6_INL int32_t v6_iab(int32_t v) { return v < 0 ? -v : v; }
V6_INL int32_t v6_clp(int32_t x, int32_t l, int32_t h) { return x < l ? l : x > h ? h : x; }
#define V6_MAXPK (1 << 20) /* the longest packet taken */
typedef struct {
  int used, fin[65], raw[65];
} V6Fl;
typedef struct {
  uint64_t off;
  int32_t n, np; /* values and classes of a channel */
} V6Kept;
typedef struct V6M {
  int16_t st16[4096], lgt[4096];
  uint16_t sq16[4096];
  int32_t rec[1024], cfn[1024];
  uint32_t t[V6_NC][16 << V6_TB] V6_AL; /* residues: counters, in lines of 16 */
  int16_t m[V6_NM][8192 * V6_NI] V6_AL; /* their mixers' weights */
  int32_t mf[4][V6_NM + 1];
  uint16_t ap[3][16384 * 33];
  uint32_t sg[5][1 << 14]; /* signs */
  int16_t ms[128 * 16] V6_AL;
  uint32_t ot[V6_OC][1 << V6_OB]; /* floors, classes, flags */
  int16_t ow[3][1024 * V6_ON] V6_AL;
  uint16_t oa[1024 * 33];
  uint32_t ocx[V6_OC];
  /* how far the arrays below have been written, so that a small packet clears little: acc, q8, sc and cu; cls;
     pq. rest: every fa and fx are 0 up to there */
  int32_t wr[V6_MAXC], wrc[V6_MAXC], wrp[2][V6_MAXC], rest[2][V6_MAXC];
  int32_t acc[V6_MAXC][V6_LW];
  int8_t q8[V6_MAXC][V6_LW];
  int16_t cu[V6_MAXC][V6_LW] V6_AL, sc[V6_MAXC][V6_LW] V6_AL, rm[V6_MAXC][V6_LW] V6_AL;
  int16_t pq[2][V6_MAXC][V6_LW] V6_AL, fa[2][V6_MAXC][V6_LW] V6_AL, fx[2][V6_MAXC][V6_LW] V6_AL;
  uint8_t curve[V6_MAXC][V6_HN + V6_PAD];
  V6Fl fl[V6_MAXC];
  int16_t pfin[2][V6_MAXC][65];
  int pfn[2][V6_MAXC];
  uint8_t cls[V6_MAXC][V6_CLSN + 80], pcls[2][V6_MAXC][V6_CLSN + 80];
  int32_t pe[2][V6_MAXC][1024];
  uint32_t last[V6_MAXC][16], prv[1 << 16];
  uint8_t ring[(1 << V6_RINGB) + 64];
  uint64_t head;
  V6Kept hp[V6_HMAX];
  uint8_t sig[V6_HMAX][V6_SGN / 2] V6_AL, sic[V6_HMAX][V6_SGN / 2] V6_AL, hk[V6_HMAX];
  uint16_t hd[V6_HMAX];
  int nh, hlo, rlast, fstop;
  int32_t credit; /* comparisons the search may still do */
  int kn, kcur, kref[V6_KR], kh[V6_KR], hr, fhit, fkn, chit[V6_MAXC];
  const uint8_t *fkc[V6_FKR][V6_MAXC], *rfin;
  const int8_t *kb[V6_KR];
  int kbn[V6_KR];
  int fnp[V6_FKR];
  int32_t off[8][V6_MAXC][V6_CLSN];
  uint32_t cw[V6_MAXC][V6_CLSN];
  uint16_t tmp[V6_HN];
  uint8_t out[V6_MAXPK + 64]; /* decoding: the packet; zeros past what is written */
  int64_t pend;
} V6M;
typedef struct {
  int32_t nch, chs[V6_MAXC], bf, book, pass, psz, posp, nzp, mxp, ncl;
} V6Part;

#define SQZ(s) M->sq16[(s) + 2048]
V6_INL int32_t v6_lg(const V6M *M, int32_t x)
{
  uint32_t v, l;
  if (x < 4096) return M->lgt[x];
  v = (uint32_t)x + 1;
  l = 31 - (uint32_t)__builtin_clz(v);
  return (int32_t)(l * 64 + ((v >> (l - 6)) & 63));
}
V6_INL uint32_t v6_h2(uint32_t a, uint32_t b)
{
  uint32_t h = (a ^ b * 0x9E3779B1u) * 0x85EBCA6Bu;
  h ^= h >> 15;
  return h * 0xC2B2AE3Du;
}
V6_INL uint32_t v6_h3(uint32_t a, uint32_t b, uint32_t c)
{
  uint32_t h = a * 2654435761u + b * 2246822519u + c * 3266489917u;
  h ^= h >> 15;
  h *= 668265263u;
  h ^= h >> 13;
  h *= 2246822519u;
  return h ^ (h >> 16);
}
#if POA_SSE2
#define LDU(p) _mm_loadu_si128((const __m128i *)(p))
V6_INL int32_t v6_dot(const int16_t *a, const int16_t *b, int n)
{
  __m128i x = _mm_madd_epi16(_mm_load_si128((const __m128i *)a), _mm_load_si128((const __m128i *)b));
  int i;
  for (i = 8; i < n; i += 8)
    x = _mm_add_epi32(x, _mm_madd_epi16(_mm_load_si128((const __m128i *)(a + i)),
                                        _mm_load_si128((const __m128i *)(b + i))));
  x = _mm_add_epi32(x, _mm_shuffle_epi32(x, 0x4E));
  x = _mm_add_epi32(x, _mm_shuffle_epi32(x, 0xB1));
  return _mm_cvtsi128_si32(x);
}
/* eight inputs, whole: no load waits for eight small stores */
V6_INL void v6_set8(int16_t *d, int a, int b, int c, int e, int f, int g, int h, int i)
{
  _mm_store_si128((__m128i *)d, _mm_setr_epi16((int16_t)a, (int16_t)b, (int16_t)c, (int16_t)e, (int16_t)f,
                                               (int16_t)g, (int16_t)h, (int16_t)i));
}
V6_INL void v6_train(int16_t *w, const int16_t *st, int32_t e, int n)
{
  __m128i ee = _mm_set1_epi16((int16_t)e), one = _mm_set1_epi16(1);
  int i;
  for (i = 0; i < n; i += 8) {
    __m128i s = _mm_slli_epi16(_mm_load_si128((const __m128i *)(st + i)), 4),
            d = _mm_srai_epi16(_mm_adds_epi16(_mm_mulhi_epi16(s, ee), one), 1);
    _mm_store_si128((__m128i *)(w + i), _mm_adds_epi16(_mm_load_si128((const __m128i *)(w + i)), d));
  }
}
V6_INL void put8(int16_t *d, const int16_t *s, int sub)
{ _mm_store_si128((__m128i *)d, _mm_sub_epi16(LDU(s), _mm_set1_epi16((int16_t)sub))); }
/* four of a, then four of b less sub */
V6_INL void put44(int16_t *d, const int16_t *a, const int16_t *b, int sub)
{
  _mm_store_si128((__m128i *)d, _mm_unpacklo_epi64(_mm_loadl_epi64((const __m128i *)a),
                                                   _mm_sub_epi16(_mm_loadl_epi64((const __m128i *)b),
                                                                 _mm_set1_epi16((int16_t)sub))));
}
V6_INL int32_t v6_sad(const uint8_t *a, const uint8_t *b, int n)
{
  __m128i s = _mm_setzero_si128();
  int i;
  for (i = 0; i < n; i += 16)
    s = _mm_add_epi64(
        s, _mm_sad_epu8(_mm_load_si128((const __m128i *)(a + i)), _mm_load_si128((const __m128i *)(b + i))));
  return _mm_cvtsi128_si32(s) + _mm_cvtsi128_si32(_mm_srli_si128(s, 8));
}
#else
V6_INL int32_t v6_dot(const int16_t *a, const int16_t *b, int n)
{
  int i;
  int32_t s = 0;
  for (i = 0; i < n; i++) s = (int32_t)((uint32_t)s + (uint32_t)(a[i] * b[i]));
  return s;
}
V6_INL void v6_train(int16_t *w, const int16_t *st, int32_t e, int n)
{
  int i;
  for (i = 0; i < n; i++)
    w[i] = (int16_t)v6_clp(w[i] + ((((int16_t)(st[i] * 16) * e >> 16) + 1) >> 1), -32768, 32767);
}
V6_INL void v6_set8(int16_t *d, int a, int b, int c, int e, int f, int g, int h, int i)
{
  d[0] = (int16_t)a;
  d[1] = (int16_t)b;
  d[2] = (int16_t)c;
  d[3] = (int16_t)e;
  d[4] = (int16_t)f;
  d[5] = (int16_t)g;
  d[6] = (int16_t)h;
  d[7] = (int16_t)i;
}
V6_INL void put8(int16_t *d, const int16_t *s, int sub)
{
  int i;
  for (i = 0; i < 8; i++) d[i] = (int16_t)(s[i] - sub);
}
V6_INL void put44(int16_t *d, const int16_t *a, const int16_t *b, int sub)
{
  int i;
  for (i = 0; i < 4; i++) {
    d[i] = a[i];
    d[4 + i] = (int16_t)(b[i] - sub);
  }
}
V6_INL int32_t v6_sad(const uint8_t *a, const uint8_t *b, int n)
{
  int i, s = 0;
  for (i = 0; i < n; i++) s += v6_iab(a[i] - b[i]);
  return s;
}
#endif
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
V6_INL int32_t v6_apm(const uint16_t *t, int32_t s, int32_t ctx, int32_t *idx)
{
  int32_t x = s + 2048, lo = x >> 7, w = x & 127, i = ctx * 33 + lo;
  *idx = i + (w >> 6);
  return t[i] + ((t[i + 1] - t[i]) * w >> 7);
}
V6_INL void v6_apu(uint16_t *t, int32_t i, int32_t tgt)
{ t[i] = (uint16_t)(t[i] + ((tgt - (int32_t)t[i]) >> 6)); }
/* a counter: probability (16 bits), times seen (16); the mean of what was seen, then a slow average. Never
   seen, it is 0 and starts from p0. The step is a product's upper half, and goes where it is: in 32 bits */
V6_INL uint32_t v6_upc(const V6M *M, uint32_t v, int32_t tgt, uint32_t p0, uint32_t lim)
{
  const uint32_t n = v & 65535;
  if (!n) v = p0 << 16;
  return v + (((uint32_t)tgt - (v >> 16)) * (uint32_t)M->rec[n] & 0xFFFF0000u) + (n < lim);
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
V6_INL int v6_sign(V6M *M, ArCore *a, int bit, int32_t prior, const uint32_t *cx, int sel, const int16_t *sc,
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
