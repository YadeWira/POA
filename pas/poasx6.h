/* Format 6's Speex packets (poasx6.pas): one walk reads a packet to its fields, codes them, or decodes them
   and writes the packet back. The fields and their widths follow libspeex 1.2 (see poaspeex.pas). Beside them,
   the low band's excitation is rebuilt, roughly and in integers, the same both ways: it says how much the voice
   follows its pitch, how loud the innovation is, and what the pulses may be. */
#include "poasx6t.h"
#define S6_NC 6 /* context tables */
#define S6_NI 8 /* inputs: those, a bias, and the field where the last ones were seen before */
#define S6_W 80 /* samples the voicing is measured over */
#define S6_EH 512 /* excitation kept */
#define S6_FR 160 /* a frame of it */
#define S6_TAPE 65536 /* the most fields in a packet */
#define S6_ML 12 /* fields that must be the same */
enum {
  S6_FLAG,
  S6_MODE,
  S6_INID,
  S6_INDATA,
  S6_USIZE,
  S6_UDATA,
  S6_LSP,
  S6_OLP,
  S6_FG,
  S6_QE,
  S6_EXTRA,
  S6_PITCH,
  S6_PG,
  S6_SG,
  S6_SIGN,
  S6_SHAPE,
  S6_WFLAG,
  S6_WMODE,
  S6_WLSP,
  S6_FOLD,
  S6_QGC,
  S6_WSIGN,
  S6_WSHAPE,
  S6_TAIL,
  S6_EL
};
enum { S6_READ, S6_CODE, S6_DECODE };
/* what the fields before say of the next ones */
typedef struct {
  int32_t f0[40], f1[40]; /* the last fields, and the ones before */
  int32_t pm[3]; /* the layers' last submodes */
  int32_t cx[S6_NC];
  /* the pulses' entries by layer, subframe and place: the last frame's and the one before's;
     how often they were the last frame's lately, 0..15 */
  uint8_t sh[2][4][2][20];
  int32_t hs[2];
  int32_t lt, lgi, lsg, lpgs, li[2][4], lfe[3], ls[2], plsp[10], plsa[10];
} S6Past;
typedef struct {
  int16_t st16[4096], lgt[4096];
  uint16_t sq16[4096];
  uint32_t rec[1024]; /* 2^17 / (2 n + 3), in both halves */
  int32_t bits; /* log2 of a table's places: 14 to 20 */
  uint32_t *tb[S6_NC];
  int16_t w[2][4096 * S6_NI] V6_AL;
  uint16_t ap[4096 * 33];
  int16_t lc[5][5][128] V6_AL; /* s6_near's */
  int32_t mode, fpp; /* the header's */
  /* the packet */
  int32_t md, n, at, fail;
  const uint8_t *in;
  uint8_t *out;
  int64_t pos, lim; /* in bits */
  ArCore *a;
  S6Past s, keep;
  int32_t exc[S6_EH + S6_FR], inn[S6_EH + S6_FR]; /* the last S6_EH before the frame, then it */
  /* the fields so far, and where the last S6_ML of them were seen */
  uint16_t *hist; /* 2^(bits + 2) */
  uint32_t *seen, hm; /* 2^(bits - 1); hist's mask */
  uint32_t hp, mp, hh; /* the next one's place, the one it may be like, the last ones hashed */
  int32_t ml, miss; /* fields the same so far; the ones wrong lately */
  uint32_t mc[32 * 4];
  int32_t tape[S6_TAPE];
} Sx6;

static inline void s6_upd(const Sx6 *M, uint32_t *s, int32_t bit)
{
  uint32_t v = *s, n = v & 1023, p = v >> 10; /* 22 bits of probability */
  const uint32_t r = M->rec[n] & 65535, m = bit ? 4194303 : 0;
  p ^= m; /* from the bit's end */
  p -= (p >> 16) * r + ((p & 65535) * r >> 16);
  *s = (p ^ m) << 10 | (n + (n < 1023));
}
#if POA_SSE2
/* four of them */
static inline __m128i s6_upd4(__m128i v, __m128i r, __m128i m)
{
  const __m128i k = _mm_set1_epi32(1023), n = _mm_and_si128(v, k);
  __m128i p = _mm_xor_si128(_mm_srli_epi32(v, 10), m);
  p = _mm_sub_epi32(p, _mm_add_epi32(_mm_mulhi_epu16(p, r), _mm_srli_epi32(_mm_mullo_epi16(p, r), 16)));
  return _mm_or_si128(_mm_slli_epi32(_mm_xor_si128(p, m), 10), _mm_sub_epi32(n, _mm_cmpgt_epi32(k, n)));
}
#endif
/* the first line of table i that a field el will ask for in the context cx */
static inline void s6_ahead(const Sx6 *M, int32_t el, int32_t i, int32_t cx)
{
  __builtin_prefetch(
      M->tb[i] + (((v6_h2((uint32_t)(el * 64 + i), (uint32_t)cx) + 0x9E3779B1u) >> (36 - M->bits)) << 4), 1);
}
/* a field of nb bits, by the contexts M->s.cx; set: the second mixer's weights */
static __attribute__((noinline)) int32_t s6_sym(Sx6 *M, int32_t el, int32_t v, int32_t nb, int32_t set)
{
  int32_t i, k, node = 1, bit, like = -1;
  uint32_t h[S6_NC], *ln[S6_NC];
  int32_t loc = 1;
  int16_t st[S6_NI] V6_AL;
  for (i = 0; i < S6_NC; i++) h[i] = v6_h2((uint32_t)(el * 64 + i), (uint32_t)M->s.cx[i]);
  if (M->ml) {
    like = M->hist[M->mp & M->hm];
    like = like >> 8 == el ? (like & 255) | 1 << nb : -1;
  }
  for (k = nb - 1; k >= 0; k--) {
    if ((nb - 1 - k) % 4 == 0) { /* four bits' decisions in a line of the cache */
      for (i = 0; i < S6_NC; i++) {
        ln[i] = M->tb[i] + (((h[i] + (uint32_t)node * 0x9E3779B1u) >> (36 - M->bits)) << 4);
        __builtin_prefetch(ln[i], 1);
      }
      loc = 1;
    }
    if (k && (nb - k) % 4 == 0) /* the next lines, either way: they come while this bit is coded */
      for (i = 0; i < S6_NC; i++) {
        const uint32_t *t = M->tb[i];
        const uint32_t x = h[i] + (uint32_t)node * 2 * 0x9E3779B1u;
        __builtin_prefetch(t + ((x >> (36 - M->bits)) << 4), 1);
        __builtin_prefetch(t + (((x + 0x9E3779B1u) >> (36 - M->bits)) << 4), 1);
      }
    uint32_t *mc = 0;
    int32_t p, q, s0, s1, p0, p1, e, i1, lb = 0;
    const int32_t sel = (el * 128 + (node < 128 ? node : 127)) & 4095;
    int16_t *w0 = M->w[0] + sel * S6_NI, *w1 = M->w[1] + (set & 4095) * S6_NI;
    const uint32_t v0 = ln[0][loc], v1 = ln[1][loc], v2 = ln[2][loc], v3 = ln[3][loc], v4 = ln[4][loc],
                   v5 = ln[5][loc];
    int32_t lk = 0;
    if (like >= 0 && like >> (k + 1) == node) {
      lb = like >> k & 1;
      mc = M->mc + (v6_clp(M->ml >> 2, 0, 15) * 2 + (k == nb - 1)) * 4 + (M->miss < 3 ? M->miss : 3);
      p = M->st16[*mc >> 20];
      lk = lb ? p : -p;
    }
#if POA_SSE2
    const __m128i va = _mm_setr_epi32((int32_t)v0, (int32_t)v1, (int32_t)v2, (int32_t)v3),
                  vb = _mm_setr_epi32((int32_t)v4, (int32_t)v5, 1023, 1023), kn = _mm_set1_epi32(1023);
    /* a counter seen fewer than four times says less */
    _mm_store_si128(
        (__m128i *)st,
        _mm_srai_epi16(
            _mm_mullo_epi16(_mm_setr_epi16(M->st16[v0 >> 20], M->st16[v1 >> 20], M->st16[v2 >> 20],
                                           M->st16[v3 >> 20], M->st16[v4 >> 20], M->st16[v5 >> 20], 256,
                                           (int16_t)lk),
                            _mm_min_epi16(_mm_packs_epi32(_mm_and_si128(va, kn), _mm_and_si128(vb, kn)),
                                          _mm_set1_epi16(4))),
            2));
#else
#define S6_IN(v) (M->st16[(v) >> 20] * (int32_t)(((v) & 1023) < 4 ? (v) & 1023 : 4) >> 2)
    v6_set8(st, S6_IN(v0), S6_IN(v1), S6_IN(v2), S6_IN(v3), S6_IN(v4), S6_IN(v5), 256, lk);
#endif
    s0 = v6_clp(v6_dot(st, w0, S6_NI) >> 14, -2047, 2047);
    s1 = v6_clp(v6_dot(st, w1, S6_NI) >> 14, -2047, 2047);
    p0 = SQZ(s0);
    p1 = SQZ(s1);
    e = v6_clp((s0 + s1) >> 1, -2047, 2047);
    q = (3 * SQZ(e) + v6_apm(M->ap, e, sel, &i1)) >> 2;
    q = v6_clp(q, 32, 65504);
    bit = ar_code(M->a, v >> k & 1, (uint32_t)q);
#ifdef S6_STAT
    S6_STAT(el, bit, q);
#endif
    e = bit ? 65535 : 0;
    v6_train(w0, st, ((e - p0) >> 1) * 30 >> 8, S6_NI);
    v6_train(w1, st, ((e - p1) >> 1) * 30 >> 8, S6_NI);
    v6_apu(M->ap, i1, e);
#if POA_SSE2
    {
      const __m128i m = _mm_set1_epi32(bit ? 4194303 : 0);
      __m128i a = s6_upd4(va,
                          _mm_setr_epi32((int32_t)M->rec[v0 & 1023], (int32_t)M->rec[v1 & 1023],
                                         (int32_t)M->rec[v2 & 1023], (int32_t)M->rec[v3 & 1023]),
                          m),
              b = s6_upd4(vb, _mm_setr_epi32((int32_t)M->rec[v4 & 1023], (int32_t)M->rec[v5 & 1023], 0, 0), m);
      ln[0][loc] = (uint32_t)_mm_cvtsi128_si32(a);
      ln[1][loc] = (uint32_t)_mm_cvtsi128_si32(_mm_shuffle_epi32(a, 0x55));
      ln[2][loc] = (uint32_t)_mm_cvtsi128_si32(_mm_unpackhi_epi32(a, a));
      ln[3][loc] = (uint32_t)_mm_cvtsi128_si32(_mm_shuffle_epi32(a, 0xFF));
      ln[4][loc] = (uint32_t)_mm_cvtsi128_si32(b);
      ln[5][loc] = (uint32_t)_mm_cvtsi128_si32(_mm_shuffle_epi32(b, 0x55));
    }
#else
    for (i = 0; i < S6_NC; i++) s6_upd(M, ln[i] + loc, bit);
#endif
    if (mc) s6_upd(M, mc, bit == lb);
    node = node * 2 + bit;
    loc = loc * 2 + bit;
  }
  v = node - (1 << nb);
  /* where the last fields were the same */
  if (M->ml) {
    if (like == node) {
      M->mp++;
      if (M->ml < 1024) M->ml++;
      if (M->ml % 16 == 0 && M->miss) M->miss--;
    } else {
      M->mp++;
      M->ml = M->ml > 16 ? 16 : M->ml;
      if (++M->miss > 7) M->ml = M->miss = 0;
    }
  }
  M->hist[M->hp++ & M->hm] = (uint16_t)(el << 8 | v);
  return v;
}

/* a subframe starts: whether the last S6_ML fields were seen before */
static void s6_find(Sx6 *M)
{
  const uint32_t m = M->hm;
  uint32_t h = 0, *t;
  int32_t i;
  if (M->hp < S6_ML) return;
  for (i = 1; i <= S6_ML; i++) h = (h + M->hist[(M->hp - (uint32_t)i) & m] + 1) * 0x2F0B4C47u;
  t = M->seen + ((h ^ h >> 15) * 0x9E3779B1u >> (33 - M->bits));
  if (!M->ml && *t && M->hp != *t && M->hp - *t < m - 4096) {
    for (i = 1; i <= S6_ML && M->hist[(M->hp - (uint32_t)i) & m] == M->hist[(*t - (uint32_t)i) & m];) i++;
    if (i > S6_ML) {
      M->mp = *t;
      M->ml = S6_ML;
      M->miss = 0;
    }
  }
  *t = M->hp;
}

/* a field of the packet: read, coded or decoded. peek: a layer's flag, there only when it is 1 */
static int32_t s6_f(Sx6 *M, int32_t el, int32_t nb, int32_t set, int32_t peek)
{
  int32_t v = 0, i;
  if (!nb || M->fail) return 0;
  if (M->md == S6_READ) {
    if (!peek || (M->pos < M->lim && M->in[M->pos >> 3] >> (7 - (M->pos & 7)) & 1)) {
      if (M->pos + nb > M->lim) {
        M->fail = 1;
        return 0;
      }
      for (i = 0; i < nb; i++, M->pos++) v = v * 2 + (M->in[M->pos >> 3] >> (7 - (M->pos & 7)) & 1);
    }
    if (M->n >= S6_TAPE) {
      M->fail = 1;
      return 0;
    }
    M->tape[M->n++] = v;
    return v;
  }
  if (M->md == S6_CODE) v = M->tape[M->at++];
  v = s6_sym(M, el, v, nb, set);
  if (peek && !v) return 0;
  if (M->pos + nb > M->lim) {
    M->fail = 1;
    return 0;
  }
  if (M->md == S6_DECODE) { /* 8 bits at most: in a byte, or two */
    uint8_t *o = M->out + (M->pos >> 3);
    i = v << (16 - nb - (int32_t)(M->pos & 7));
    o[0] |= (uint8_t)(i >> 8);
    if (i & 255) o[1] |= (uint8_t)i;
  }
  M->pos += nb;
  return v;
}
#include "poasx6c.h"

#define S6_HEAD ((sizeof(Sx6) + 63) & ~(size_t)63)
int64_t poa_s6_size(int32_t bits) { return (int64_t)S6_HEAD + ((int64_t)(S6_NC * 4 + 8 + 2) << bits); }
void poa_s6_init(Sx6 *M, int32_t bits) /* M: zeros, aligned to 64 */
{
  int32_t i, k, q;
  uint32_t *p = (uint32_t *)((uint8_t *)M + S6_HEAD);
  M->bits = bits;
  for (q = 0; q < S6_NC; q++, p += 1 << bits) {
    M->tb[q] = p;
    for (i = 0; i < 1 << bits; i++) p[i] = 0x80000000u;
  }
  M->seen = p;
  M->hist = (uint16_t *)(p + (1 << (bits - 1)));
  M->hm = (4u << bits) - 1;
  v6_tabs(M->st16, M->sq16, M->lgt);
  s6_neartab(M);
  for (i = 0; i < 1024; i++) M->rec[i] = (uint32_t)(131072 / (2 * i + 3)) * 65537u;
  for (q = 0; q < 2; q++)
    for (i = 0; i < 4096; i++) {
      for (k = 0; k < S6_NC; k++) M->w[q][i * S6_NI + k] = 3500;
      M->w[q][i * S6_NI + 7] = 6000;
    }
  for (i = 0; i < 32 * 4; i++) M->mc[i] = 0xC0000000u;
  for (i = 0; i < 4096; i++)
    for (k = 0; k < 33; k++) M->ap[i * 33 + k] = M->sq16[k * 128 > 4095 ? 4095 : k * 128];
}
/* the stream's mode and frames a packet; what was learnt stays */
void poa_s6_stream(Sx6 *M, int32_t mode, int32_t fpp)
{
  M->mode = mode;
  M->fpp = fpp;
}
/* a packet, read to its fields: whether all of it is known */
int32_t poa_s6_read(Sx6 *M, const uint8_t *in, int32_t len)
{
  M->md = S6_READ;
  M->in = in;
  M->lim = (int64_t)len * 8;
  M->n = 0;
  return s6_walk(M);
}
/* that packet coded, or one decoded into out (zeros): the bytes its fields take; -1: damaged */
int32_t poa_s6_code(Sx6 *M, ArCore *a, uint8_t *out, int32_t len)
{
  M->md = a->enc ? S6_CODE : S6_DECODE;
  M->out = out;
  M->lim = (int64_t)len * 8;
  M->at = 0;
  M->a = a;
  if (!s6_walk(M) || a->bad) return -1;
  return (int32_t)(M->pos >> 3);
}
