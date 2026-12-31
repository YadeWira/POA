/* Format 6's FLAC frames (poafl6.pas): parsed, predicted and coded whole.

   The frame's parameters are coded first (all the subframes'), then its
   samples, the two channels of a pair together, sample by sample, then
   the residuals' partition and Rice parameters, which the residuals all
   but give away. A sample is predicted from left and right (whatever the
   subframes hold: side, mid) by
     - least squares over the last FL6_N samples of both channels, solved
       again every FL6_B samples (an integer Cholesky; the covariances
       from the lagged products of each block and their shift structure),
     - a cascade of normalised LMS filters over what that leaves,
     - what the first channel's miss at this sample says of the second,
     - and a small least squares joining the cascade's stages with FLAC's
       own prediction.
   What is left is coded as its side, then in steps of a power of two near
   the recent misses' size, each step a decision with the mean of two
   adaptive probabilities, then the rest of the bits.
   Integers only. */
#include <stddef.h>
/* 32-bit x86: SSE2 here too (as PPA's part has it), and the stack, which
   FreePascal does not keep at 16, put right on the way in */
#if defined(__i386__) && !defined(POA_SCALAR)
#pragma GCC push_options
#pragma GCC target("sse2")
#define FL6_IN __attribute__((force_align_arg_pointer))
#define FL6_POP 1
#else
#define FL6_IN
#endif
#if defined(__SSE2__) && !defined(POA_SCALAR)
#include <immintrin.h>
#endif

#if defined(__aarch64__) && !defined(POA_SCALAR)
#include <arm_neon.h>
#endif

#define FL6_N 24 /* samples of each channel of a pair in the least squares */
#define FL6_N1 32 /* of a channel alone */
#define FL6_B 128
#define FL6_LAMS 3 /* forgetting: 1 - 2^-4 a block */
#define FL6_DEC(r) ((r) >> FL6_LAMS)
#define FL6_LOW 3 /* blocks of 256 samples far under the level before the scale follows */
#define FL6_SD 9
#define FL6_SK 15
#define FL6_ED 7
#define FL6_CL 512
#define FL6_ID 9
#define FL6_HB 22 /* frames of samples kept for repeats */
#define FL6_HMAX (64 << 20) /* their bytes at 4 a word, at most */
#define FL6_HT 19
#define FL6_HM g->hm /* the buffer grows up to 2^FL6_HB */
#define FL6_MM 24 /* the samples a repeat is found by */
#define FL6_ZT 50000
#define FL6_HS 7
#define FL6_MV 16
#define FL6_YB 20
#define FL6_WD 16
#define FL6_AL 250
#define FL6_ZN 2
#define FL6_ZG 32
#define FL6_REG 28
#define FL6_RC 2
#define FL6_SR 20
#define FL6_K 64
#define FL6_PAD (FL6_B + 96 > 160 ? (FL6_B + 96 + 15) & ~15 : 160)
#define FL6_MAXBS 65536
#define FL6_NL 4 /* 3, without the stage of 1024: 20% less time, 0.2% more on music, 2.5% on speech */
/* a stage's inputs: the first goes at FL6_LPAD, and after FL6_LAT the last ones go to the front again: few, so that
   they stay in the first cache. The weights come FL6_LW inputs after the start, a little under 4096 bytes: so a
   load of inputs never has the lower 12 bits of the address of a weight just stored, which would hold it back */
#define FL6_LPAD 1040
#define FL6_LAT 944
#define FL6_LW 2016
#define FL6_ST (FL6_NL + 1)
#define FL6_Q 8 /* fraction bits of a prediction */

typedef struct {
  int32_t type, wasted, order, prec, shift, meth, po, bps;
  int32_t coef[32];
  uint8_t *rice; /* a partition's parameter; 32 + bits: escaped */
  int32_t *x; /* the samples, less the wasted bits */
  int32_t *fp; /* FLAC's prediction of each */
  int32_t dup, src; /* the samples of channel src again: 1; and its parameters: 2 */
} Fl6Sub;

typedef struct {
  int32_t blocking, bsc, src, chan, ssc, bs, nch, bsx, srx, ibps;
  int64_t num;
  int32_t numsame;
  Fl6Sub s[8];
} Fl6Frame;

/* what is too large for the stack (a Windows compiler asks its library for
   more than a page of it) */
typedef struct {
  /* the right sides' rows too, two at most, and three more: they go by four */
  uint64_t l[FL6_K + 5][FL6_K + 4] __attribute__((aligned(32)));
  int64_t T[FL6_K + 1][FL6_K + 1], A[FL6_K][FL6_K + 4];
  int32_t hb[2][FL6_B + FL6_K + 8];
  uint64_t sum[512];
} Fl6Work;

/* one adaptive LMS stage */
typedef struct {
  int32_t n, qw, mu; /* mu: 2^16 / 1 */
  int64_t pw;
  int32_t g, p, inv, r;
  int16_t v[FL6_LW] __attribute__((aligned(32))); /* its inputs, the newest last: at [at - 1] */
  int16_t w[1024 + 8];
} Fl6Lms;

typedef struct {
  int32_t *y; /* [FL6_PAD + FL6_MAXBS]: the samples, history first */
  int32_t w[FL6_K]; /* Q24 */
  int16_t *y16; /* the same, for the depths up to 16 */
  int16_t wh[2][FL6_K],
      wl[2][FL6_K] __attribute__((aligned(16))); /* by channel, the oldest first: Q10 and 10 bits more */
  Fl6Lms l[FL6_NL];
  int32_t ea[FL6_NL]; /* running mean of each stage's miss, x128 */
  int32_t lr; /* the stages' scale: the miss in Q8 >> lr */
  int64_t lev; /* running mean of the least squares' miss, Q8 x 256 */
  int64_t sum; /* of its last samples' miss, Q8 */
  int64_t low; /* the largest of the last ones, all far under lev... */
  int32_t nlow; /* ...and how many */
  int64_t p1;
  int32_t v0; /* its miss in the stages' scale */
} Fl6Chan;

typedef struct {
  int32_t nc, n, k;
  Fl6Chan c[2];
  int64_t *cv[3]; /* (n + 1)^2 each: 00, 11, 01 */
  int32_t fill; /* samples since the last solution */
  int32_t at; /* where the stages' next inputs go */
  int64_t in[3]; /* the misses' covariance: 00, 11, 01 */
  int32_t rho; /* Q16 */
  /* repeats: the samples, where the ones hashed were seen, the one followed */
  /* one, of both channels, when the samples are of 16 bits: 4 bytes a frame, or 2 of a channel alone. Else 3 bytes
     a sample, and apart what the byte over them differs in from their sign's: a right channel worked out from a side
     may not fit in 24 bits. Nobody touches that until there is one (far) */
  uint8_t *hist[2], *top8[2];
  int32_t far, near[2][32]; /* near: the last ones, when they are of 3 bytes */
  uint32_t *tab, hm, hp, mp, h, top;
  int32_t ml, miss;
  uint16_t mf[2][3][16][4][3];
} Fl6Group;

typedef struct {
  int64_t c[FL6_ST * FL6_ST], b[FL6_ST];
  int32_t g[FL6_ST];
  int32_t lr, k;
} Fl6Stack;

typedef struct { /* a channel's running sizes for the coder, Q8 x 16.. */
  int64_t a1, a2, a3;
} Fl6Sz;

typedef struct {
  uint16_t p, n;
} Fl6P;

typedef struct {
  int32_t narrow, ngroup, nchan;
  int32_t gof[8], gix[8];
  Fl6Group g[8];
  Fl6Stack st[12];
  Fl6Sz sz[8];
  Fl6P *t1, *t2; /* [64 * 64 * 4 * 5 * 16] */
  uint16_t sgn[3][64], mant[16][8][4];
  int32_t ls[8], ld[8];
  int32_t zr[8];
  uint32_t zh[8];
  uint16_t zf[16][256];
  /* parameters */
  uint16_t pm[1 << 16];
  int32_t lh[7], lsub[12][8], lco[12][32], maxpo;
  int64_t lastnum;
  int32_t havelast, lastbs;
  Fl6Frame fr;
  Fl6Work wk;
} Fl6;

/* n / d; without the compiler's library where the machine has no such
   division (this object is linked without it) */
static uint64_t fl6_udiv(uint64_t n, uint64_t d)
{
#if UINTPTR_MAX > 0xFFFFFFFFu
  return n / d;
#else
  uint64_t q = 0;
  int32_t i;
  if (!((n | d) >> 32)) return (uint32_t)n / (uint32_t)d;
  if (n < d) return 0;
  i = __builtin_clzll(d) - __builtin_clzll(n);
  for (d <<= i; i >= 0; i--, d >>= 1) {
    q <<= 1;
    if (n >= d) {
      n -= d;
      q |= 1;
    }
  }
  return q;
#endif
}
static inline int64_t fl6_sdiv(int64_t n, int64_t d)
{
  return n < 0 ? -(int64_t)fl6_udiv(-(uint64_t)n, (uint64_t)d) : (int64_t)fl6_udiv((uint64_t)n, (uint64_t)d);
}

static uint32_t fl6_rs[192];

/* 1 / sqrt(s / 2^64) for s > 0: r in Q30, (1, 2], times 2^*e */
static uint32_t fl6_rsqrt(uint64_t s, int32_t *e)
{
  int32_t z = __builtin_clzll(s) & ~1;
  uint64_t r, t;
  uint32_t m;
  *e = z >> 1;
  m = (uint32_t)((s << z) >> 32); /* [2^30, 2^32) */
  r = fl6_rs[(m >> 25) - 32 + 0];
  /* r (3 - m r^2) / 2, twice */
  t = (r * r) >> 30;
  t = (t * m) >> 32;
  r = (r * ((3ull << 30) - t)) >> 31;
  t = (r * r) >> 30;
  t = (t * m) >> 32;
  r = (r * ((3ull << 30) - t)) >> 31;
  if (r > 1ull << 31) r = 1ull << 31;
  return (uint32_t)r;
}

static void fl6_tab(void)
{
  int32_t i;
  for (i = 0; i < 96; i++) { /* m in [i+32, i+33) / 128 */
    uint64_t t = fl6_udiv(((uint64_t)128 << 40) * 2, (uint32_t)(2 * i + 65)), r = 0, b; /* 1/m Q40 */
    t <<= 20; /* Q60: sqrt is Q30 */
    for (b = 1ull << 31; b; b >>= 1)
      if ((r + b) * (r + b) <= t) r += b;
    fl6_rs[i] = (uint32_t)(r > (1u << 31) ? 1u << 31 : r);
  }
}

/* v 2^s, for any s */
static inline int64_t shs(int64_t v, int32_t s)
{
  if (s > 63) return 0;
  return s >= 0 ? (int64_t)((uint64_t)v << s) : v >> (s < -63 ? 63 : -s);
}

/* w (Q24): the solution of A w = b, k unknowns. A (Q60, its diagonal
   under 1) by rows of `stride`, its upper half; after a row's k values those of the nb right sides, Q60 (and
   three more may be read). */
#define FL6_BI (1 << 30)
/* d[t]: the sum of u[q] v[q] for q < n, u the t-th of four rows, 32-bit values in 64-bit lanes, mod 2^64. v is
   0 from n to the next multiple of 4 */
#define FL6_ROW (FL6_K + 4)
static inline void fl6_udot4(uint64_t *d, const uint64_t *u, const uint64_t *v, int32_t n)
{
  int32_t i;
#if defined(__SSE2__) && !defined(POA_SCALAR)
  __m128i s0 = _mm_setzero_si128(), s1 = s0, s2 = s0, s3 = s0;
#define FL6_UM(t) _mm_mul_epu32(y, _mm_load_si128((const __m128i *)(u + (t) * FL6_ROW + i)))
  for (i = 0; i < n; i += 2) {
    const __m128i y = _mm_load_si128((const __m128i *)(v + i));
    s0 = _mm_add_epi64(s0, FL6_UM(0));
    s1 = _mm_add_epi64(s1, FL6_UM(1));
    s2 = _mm_add_epi64(s2, FL6_UM(2));
    s3 = _mm_add_epi64(s3, FL6_UM(3));
  }
#undef FL6_UM
  _mm_storeu_si128((__m128i *)d, _mm_add_epi64(_mm_unpacklo_epi64(s0, s1), _mm_unpackhi_epi64(s0, s1)));
  _mm_storeu_si128((__m128i *)(d + 2), _mm_add_epi64(_mm_unpacklo_epi64(s2, s3), _mm_unpackhi_epi64(s2, s3)));
#else
  int32_t t;
  for (t = 0; t < 4; t++, u += FL6_ROW)
    for (d[t] = 0, i = 0; i < n; i++) d[t] += (uint64_t)(uint32_t)u[i] * (uint32_t)v[i];
#endif
}
#ifdef POA_AVX2
#define FL6_AVX 1
#define FL6_T2 __attribute__((target("avx2")))
/* and what fl6_solve does with them: the n-th values of the four rows u, their sums rs with them */
static inline FL6_T2 void fl6_next4a(uint64_t *u, uint64_t *rs, const int64_t *a, const uint64_t *v, int32_t n,
                                     uint64_t c, int32_t e, int32_t r)
{
  __m256i s0 = _mm256_setzero_si256(), s1 = s0, s2 = s0, s3 = s0;
  int32_t i;
#define FL6_UM(t) _mm256_mul_epu32(y, _mm256_load_si256((const __m256i *)(u + (t) * FL6_ROW + i)))
  for (i = 0; i < n; i += 4) {
    const __m256i y = _mm256_load_si256((const __m256i *)(v + i));
    s0 = _mm256_add_epi64(s0, FL6_UM(0));
    s1 = _mm256_add_epi64(s1, FL6_UM(1));
    s2 = _mm256_add_epi64(s2, FL6_UM(2));
    s3 = _mm256_add_epi64(s3, FL6_UM(3));
  }
#undef FL6_UM
  s0 = _mm256_add_epi64(_mm256_unpacklo_epi64(s0, s1), _mm256_unpackhi_epi64(s0, s1));
  s2 = _mm256_add_epi64(_mm256_unpacklo_epi64(s2, s3), _mm256_unpackhi_epi64(s2, s3));
  s0 = _mm256_add_epi64(_mm256_permute2x128_si256(s0, s2, 0x20), _mm256_permute2x128_si256(s0, s2, 0x31));
  s1 = _mm256_loadu_si256((const __m256i *)rs);
  s0 = _mm256_sub_epi64(_mm256_loadu_si256((const __m256i *)a), s0);
  s0 = _mm256_add_epi64(s0, _mm256_add_epi64(_mm256_slli_epi64(s1, 30), _mm256_set1_epi64x((int64_t)c)));
  { /* fl6_mr and fl6_unit: held a hair under 2, not at it, for 32 bits; times r (0.7 at least) that is over 1
       all the same */
    const __m256i lim = _mm256_set1_epi64x((((int64_t)1 << 61) - 1) >> e), one = _mm256_set1_epi64x(1 << 30),
                  low = _mm256_sub_epi64(_mm256_setzero_si256(), lim), bias = _mm256_set1_epi64x((int64_t)1 << 33);
    s0 = _mm256_blendv_epi8(s0, lim, _mm256_cmpgt_epi64(s0, lim));
    s0 = _mm256_blendv_epi8(s0, low, _mm256_cmpgt_epi64(low, s0));
    /* >> 30: only its lower 32 bits are asked for; then the product's, its sign kept */
    s0 = _mm256_srli_epi64(_mm256_sll_epi64(s0, _mm_cvtsi32_si128(e)), 30);
    s0 = _mm256_mul_epi32(s0, _mm256_set1_epi32(r));
    s0 = _mm256_sub_epi64(_mm256_srli_epi64(_mm256_add_epi64(s0, _mm256_slli_epi64(bias, 30)), 30), bias);
    s0 = _mm256_add_epi64(s0, one); /* 0 to 2^31 */
    s0 = _mm256_andnot_si256(_mm256_cmpgt_epi64(_mm256_setzero_si256(), s0), s0);
    s2 = _mm256_add_epi64(one, one);
    s0 = _mm256_blendv_epi8(s0, s2, _mm256_cmpgt_epi64(s0, s2));
  }
  _mm256_storeu_si256((__m256i *)rs, _mm256_add_epi64(s1, s0));
  {
    const __m128i x = _mm256_castsi256_si128(s0), y = _mm256_extracti128_si256(s0, 1);
    _mm_storel_epi64((__m128i *)(u + n), x);
    _mm_storeh_pd((double *)(u + FL6_ROW + n), _mm_castsi128_pd(x));
    _mm_storel_epi64((__m128i *)(u + 2 * FL6_ROW + n), y);
    _mm_storeh_pd((double *)(u + 3 * FL6_ROW + n), _mm_castsi128_pd(y));
  }
}
/* a[q] -= (l[q] - 2^30) s, q < n and up to the next multiple of 4 */
static inline FL6_T2 void fl6_backa(int64_t *a, const uint64_t *l, int32_t s, int32_t n)
{
  const __m256i y = _mm256_set1_epi32(s), one = _mm256_set1_epi64x(1 << 30);
  int32_t i;
  for (i = 0; i < n; i += 4)
    _mm256_storeu_si256(
        (__m256i *)(a + i),
        _mm256_sub_epi64(_mm256_loadu_si256((const __m256i *)(a + i)),
                         _mm256_mul_epi32(
                             _mm256_sub_epi32(_mm256_load_si256((const __m256i *)(l + i)), one), y)));
}
#endif

/* s 2^e r, s Q60 (kept where that is under 2), r and the result Q30 */
static inline int64_t fl6_mr(int64_t s, int32_t e, int32_t r)
{
  int64_t lim = ((int64_t)1 << 61) >> e;
  if (s > lim) s = lim;
  if (s < -lim) s = -lim;
  return (((s << e) >> 30) * (int64_t)r) >> 30;
}

static inline int64_t fl6_unit(int64_t s) { return s > FL6_BI ? FL6_BI : s < -FL6_BI ? -FL6_BI : s; }

static inline __attribute__((always_inline)) void fl6_solve(Fl6Work *wk, const int32_t k, const int64_t *a,
                                                            const int32_t nb, int32_t (*w)[FL6_K],
                                                            int32_t reg, const int64_t *ridge, int32_t two,
                                                            int32_t stride, const int32_t avx)
{
  /* the factor's rows, each value + 2^30 so that it is not negative; then those of the right sides, which go
     the same way. By columns: the rows of one do not wait for each other */
  uint64_t (*restrict l)[FL6_ROW] = wk->l;
  int32_t r[FL6_K], e[FL6_K], i, j, q, t;
  uint64_t rs[FL6_K + 5], d[4]; /* each row's sum so far */
  int64_t s, acc[FL6_K + 4];
  (void)avx;
  for (i = 0; i < k + nb; i++) rs[i] = 0;
  for (j = 0; j < k; j++) {
    uint64_t *lj = l[j];
    const int64_t *aj = a + j * stride, di = aj[j], rg = ridge[j & two];
    uint64_t v = 0, c;
    for (q = 0; q < j; q++) v += (uint64_t)(uint32_t)lj[q] * (uint32_t)lj[q];
    s = (int64_t)((uint64_t)(di + (di >> reg) + rg + ((int64_t)1 << 22)) - v + (rs[j] << 31) -
                  ((uint64_t)j << 60));
    {
      int64_t m = (di >> (reg + 2)) + (rg >> 2) + ((int64_t)1 << 20);
      int32_t x;
      uint32_t u;
      if (s < m) s = m;
      u = fl6_rsqrt((uint64_t)s << 3, &x); /* 1 / sqrt(s / 2^60) = u 2^x / sqrt(2) */
      r[j] = (int32_t)(((uint64_t)u * 1518500250u) >> 31);
      e[j] = x;
    }
    for (q = j; q < ((j + 3) & ~3); q++) lj[q] = 0;
    /* sum (u - B)(v - B) = sum uv - B (sum u + sum v) + j B^2 */
    c = (rs[j] << 30) - ((uint64_t)j << 60);
    for (i = j + 1; i < k + nb; i += 4) {
#ifdef FL6_AVX
      if (avx) {
        fl6_next4a(l[i], rs + i, aj + i, lj, j, c, e[j], r[j]);
        continue;
      }
#endif
      fl6_udot4(d, l[i], lj, j);
      for (t = i; t < i + 4 && t < k + nb; t++) {
        s = fl6_unit(fl6_mr((int64_t)((uint64_t)aj[t] - d[t - i] + (rs[t] << 30) + c), e[j], r[j]));
        l[t][j] = (uint64_t)(s + FL6_BI);
        rs[t] += (uint64_t)(s + FL6_BI);
      }
    }
  }
  for (t = 0; t < nb; t++) {
    for (i = 0; i < k; i++) acc[i] = ((int64_t)l[k + t][i] - FL6_BI) << 24;
    for (; i & 3; i++) acc[i] = 0;
    for (i = k - 1; i >= 0; i--) {
      s = fl6_mr(acc[i], e[i], r[i]);
      if (s > INT32_MAX) s = INT32_MAX;
      if (s < -INT32_MAX) s = -INT32_MAX;
      w[t][i] = (int32_t)s;
#ifdef FL6_AVX
      if (avx) fl6_backa(acc, l[i], (int32_t)s, i);
      else
#endif
        for (q = 0; q < i; q++) acc[q] -= (int64_t)((int32_t)(uint32_t)l[i][q] - FL6_BI) * s;
    }
  }
}

/* ---- the least squares ---- */

#define CV(m, i, j) (m)[(i) * n1 + (j)]
/* the sum of x[i] y[i], n a multiple of 8 */
static inline int64_t fl6_dot16(const int16_t *x, const int16_t *y, int32_t n)
{
  int32_t i;
#if defined(__SSE2__) && !defined(POA_SCALAR)
  __m128i s = _mm_setzero_si128(), m, g;
  int64_t d;
  for (i = 0; i < n; i += 8) {
    m = _mm_madd_epi16(_mm_loadu_si128((const __m128i *)(x + i)), _mm_loadu_si128((const __m128i *)(y + i)));
    g = _mm_srai_epi32(m, 31);
    s = _mm_add_epi64(s, _mm_add_epi64(_mm_unpacklo_epi32(m, g), _mm_unpackhi_epi32(m, g)));
  }
  s = _mm_add_epi64(s, _mm_unpackhi_epi64(s, s));
  _mm_storel_epi64((__m128i *)&d, s);
  return d;
#else
  int64_t d = 0;
  for (i = 0; i < n; i++) d += x[i] * y[i];
  return d;
#endif
}

/* the sum of x[i] y[i], 32-bit values, over a block; x[n] and y[n] are read (and not used) */
static inline int64_t fl6_dotb(const int32_t *x, const int32_t *y)
{
  int64_t u = 0;
  int32_t t;
  for (t = 0; t < FL6_B; t++) u += (int64_t)x[t] * y[t];
  return u;
}
#ifdef FL6_AVX
static inline FL6_T2 int64_t fl6_sum4(__m256i d)
{
  __m128i r = _mm_add_epi64(_mm256_castsi256_si128(d), _mm256_extracti128_si256(d, 1));
  int64_t v;
  _mm_storel_epi64((__m128i *)&v, _mm_add_epi64(r, _mm_unpackhi_epi64(r, r)));
  return v;
}
static inline FL6_T2 int64_t fl6_dotba(const int32_t *x, const int32_t *y)
{
  __m256i d = _mm256_setzero_si256(), f = d;
  int32_t t;
#define FL6_ML(o)                                                                                            \
  _mm256_mul_epi32(_mm256_loadu_si256((const __m256i *)(x + t + o)),                                         \
                   _mm256_loadu_si256((const __m256i *)(y + t + o)))
  for (t = 0; t < FL6_B; t += 8) {
    d = _mm256_add_epi64(d, FL6_ML(0));
    f = _mm256_add_epi64(f, FL6_ML(1)); /* the odd ones */
  }
#undef FL6_ML
  return fl6_sum4(_mm256_add_epi64(d, f));
}
static inline FL6_T2 int64_t fl6_dot16a(const int16_t *x, const int16_t *y, int32_t n)
{
  __m256i s = _mm256_setzero_si256(), m, g;
  int32_t i;
  for (i = 0; i < n; i += 16) {
    m = _mm256_madd_epi16(_mm256_loadu_si256((const __m256i *)(x + i)), _mm256_loadu_si256((const __m256i *)(y + i)));
    g = _mm256_srai_epi32(m, 31);
    s = _mm256_add_epi64(s, _mm256_add_epi64(_mm256_unpacklo_epi32(m, g), _mm256_unpackhi_epi32(m, g)));
  }
  return fl6_sum4(s);
}
#define FL6_DOTB(x, y) (avx ? fl6_dotba(x, y) : fl6_dotb(x, y))
#define FL6_DOT16(x, y, n) (avx ? fl6_dot16a(x, y, n) : fl6_dot16(x, y, n))
#else
#define FL6_DOTB(x, y) fl6_dotb(x, y)
#define FL6_DOT16(x, y, n) fl6_dot16(x, y, n)
#endif

static inline __attribute__((always_inline)) void fl6_olsb(Fl6Work *wk, Fl6Group *g, int32_t end,
                                                           int32_t wide, int32_t ysh, const int32_t avx)
{
  int32_t n = g->n, n1 = n + 1, m, i, j, e = end - 1, s = end - FL6_B, c, d, k = g->k, sc[2] = {0, 0};
  int64_t (*restrict T)[FL6_K + 1] = wk->T, (*restrict A)[FL6_K + 4] = wk->A;
  int32_t w[2][FL6_K], (*restrict hb)[FL6_B + FL6_K + 8] = wk->hb;
  int32_t *h[2];
  for (c = 0; c < g->nc; c++) {
    int32_t *y = g->c[c].y + s - n1;
    for (i = 0; i < FL6_B + n1; i++) hb[c][i] = y[i] >> ysh;
    h[c] = hb[c] + n1; /* h[c][0]: sample s */
  }
  e -= s; /* the block's last */
  for (m = 0; m < (g->nc == 2 ? 3 : 1); m++) {
    const int32_t *x = h[m == 1], *y = h[m >= 1];
    int64_t *cv = g->cv[m];
    if (!wide) {
      const int16_t *xs = g->c[m == 1].y16 + s, *ys = g->c[m >= 1].y16 + s;
      for (j = 0; j <= n; j++) T[0][j] = FL6_DOT16(xs, ys - j, FL6_B);
      if (m == 2)
        for (j = 1; j <= n; j++) T[j][0] = FL6_DOT16(xs - j, ys, FL6_B);
    } else
      for (j = 0; j <= n; j++) {
        T[0][j] = FL6_DOTB(x, y - j);
        if (m == 2) T[j][0] = FL6_DOTB(x - j, y);
      }
    for (i = 0; i < n; i++) {
      int64_t xo = x[-1 - i], xn = x[e - i];
      for (j = m == 2 ? 0 : i; j < n; j++) T[i + 1][j + 1] = T[i][j] + xo * y[-1 - j] - xn * y[e - j];
    }
    for (i = 0; i <= n; i++) {
      int64_t *r = cv + i * n1;
      for (j = m == 2 ? 0 : i; j <= n; j++) r[j] += T[i][j] - FL6_DEC(r[j]);
    }
  }
  /* each channel's scale: its largest square just under 2^60 */
  for (c = 0; c < g->nc; c++) {
    int64_t mx = 1;
    int32_t z;
    for (i = 0; i <= n; i++)
      if (CV(g->cv[c], i, i) > mx) mx = CV(g->cv[c], i, i);
    z = __builtin_clzll((uint64_t)mx) - 4; /* mx << z < 2^60 */
    sc[c] = z >> 1; /* z floors for the odd */
    if (z & 1 && z < 0) sc[c] = (z - 1) / 2;
  }
  if (g->nc == 1)
    for (i = 0; i < n; i++) {
      for (j = i; j < n; j++) A[i][j] = shs(CV(g->cv[0], i + 1, j + 1), 2 * sc[0]);
      A[i][n] = shs(CV(g->cv[0], 0, i + 1), 2 * sc[0]);
    }
  else {
    /* the unknowns by age: left, right, left... */
    int32_t s2 = sc[0] + sc[1];
    for (i = 0; i < n; i++) {
      int64_t *restrict p = A[2 * i], *restrict q = A[2 * i + 1];
      if (sc[0] >= 0 && sc[1] >= 0) { /* nearly always: to the left, by less than 64 */
        const int64_t *restrict u = &CV(g->cv[0], i + 1, 1), *restrict v = &CV(g->cv[2], i + 1, 1),
                      *restrict x = &CV(g->cv[1], i + 1, 1), *restrict y = &CV(g->cv[2], 1, i + 1);
        const int32_t a = 2 * sc[0], b = 2 * sc[1];
        for (j = i; j < n; j++) {
          p[2 * j] = (int64_t)((uint64_t)u[j] << a);
          p[2 * j + 1] = (int64_t)((uint64_t)v[j] << s2);
        }
        for (j = i; j < n; j++) {
          q[2 * j] = (int64_t)((uint64_t)y[j * n1] << s2);
          q[2 * j + 1] = (int64_t)((uint64_t)x[j] << b);
        }
      } else for (j = i; j < n; j++) {
        p[2 * j] = shs(CV(g->cv[0], i + 1, j + 1), 2 * sc[0]);
        p[2 * j + 1] = shs(CV(g->cv[2], i + 1, j + 1), s2);
        q[2 * j] = shs(CV(g->cv[2], j + 1, i + 1), s2);
        q[2 * j + 1] = shs(CV(g->cv[1], i + 1, j + 1), 2 * sc[1]);
      }
      p[2 * n] = shs(CV(g->cv[0], 0, i + 1), 2 * sc[0]);
      q[2 * n] = shs(CV(g->cv[2], 0, i + 1), s2);
      p[2 * n + 1] = shs(CV(g->cv[2], i + 1, 0), s2);
      q[2 * n + 1] = shs(CV(g->cv[1], 0, i + 1), 2 * sc[1]);
    }
  }
  /* the ridge: what the solution misses by, squared, some times over */
  {
    int64_t r[2] = {0, 0}, u;
    for (c = 0; c < g->nc; c++) {
      u = g->c[c].lev >> (8 + ysh);
      r[c] = (u * u) >> 16;
    }
    if (g->nc == 1) r[1] = r[0];
    u = (r[0] + r[1]) >> 1;
    u = (u * FL6_RC >> 4) + 1;
    for (c = 0; c < g->nc; c++) {
      r[c] = shs(u, 2 * sc[c]);
      if (r[c] > (int64_t)1 << 58) r[c] = (int64_t)1 << 58;
    }
    fl6_solve(wk, k, &A[0][0], g->nc, w, FL6_REG, r, g->nc == 2, FL6_K + 4, avx);
  }
  for (c = 0; c < g->nc; c++)
    for (i = 0; i < k; i++) {
      int64_t v;
      d = g->nc == 2 ? i & 1 : 0;
      j = g->nc == 2 ? i >> 1 : i;
      v = shs(w[c][i], sc[d] - sc[c]);
      if (sc[d] - sc[c] > 30) v = 0;
      if (wide)
        g->c[c].w[d * n + n - 1 - j] = v > INT32_MAX ? INT32_MAX : v < -INT32_MAX ? -INT32_MAX : (int32_t)v;
      else {
        v = (v + 8) >> 4;
        v = v > (1 << 25) - 1 ? (1 << 25) - 1 : v < -(1 << 25) ? -(1 << 25) : v;
        g->c[c].wh[d][n - 1 - j] = (int16_t)(v >> 10);
        g->c[c].wl[d][n - 1 - j] = (int16_t)(v & 1023);
      }
    }
}

static __attribute__((noinline)) void fl6_ols(Fl6Work *wk, Fl6Group *g, int32_t end, int32_t wide, int32_t ysh)
{ fl6_olsb(wk, g, end, wide, ysh, 0); }
#ifdef FL6_AVX
static __attribute__((noinline)) FL6_T2 void fl6_olsa(Fl6Work *wk, Fl6Group *g, int32_t end, int32_t wide,
                                                      int32_t ysh)
{ fl6_olsb(wk, g, end, wide, ysh, 1); }
#define FL6_OLS (avx ? fl6_olsa : fl6_ols)
#else
#define FL6_OLS fl6_ols
#endif

/* ---- the LMS stages ---- */

static inline int32_t sat16(int64_t v) { return v > 32767 ? 32767 : v < -32767 ? -32767 : (int32_t)v; }

/* w[i] += (x[i] g / 2^16 + 1) / 2 on the last inputs, then the next
   prediction with the inputs one on: x[1 .. n] */
static int32_t fl6_lms(int16_t *restrict w, const int16_t *restrict x, int32_t n, int32_t g)
{
#if defined(__SSE2__) && !defined(POA_SCALAR)
  __m128i G = _mm_set1_epi16((int16_t)g), one = _mm_set1_epi16(1), d = _mm_setzero_si128(), f = d;
  int16_t *we = w + n;
#define FL6_L(o, d)                                                                                          \
  do {                                                                                                       \
    __m128i a = _mm_mulhi_epi16(_mm_loadu_si128((const __m128i *)(x + o)), G);                               \
    a = _mm_adds_epi16(_mm_srai_epi16(_mm_add_epi16(a, one), 1), _mm_load_si128((const __m128i *)(w + o)));  \
    _mm_store_si128((__m128i *)(w + o), a);                                                                  \
    d = _mm_add_epi32(d, _mm_madd_epi16(a, _mm_loadu_si128((const __m128i *)(x + o + 1))));                  \
  } while (0)
  for (; w != we; w += 16, x += 16) {
    FL6_L(0, d);
    FL6_L(8, f);
  }
  d = _mm_add_epi32(d, f);
  d = _mm_add_epi32(d, _mm_shuffle_epi32(d, 0x4E));
  d = _mm_add_epi32(d, _mm_shuffle_epi32(d, 0xB1));
  return _mm_cvtsi128_si32(d);
#elif defined(__aarch64__) && !defined(POA_SCALAR)
  int16x8_t G = vdupq_n_s16((int16_t)g);
  int32x4_t d = vdupq_n_s32(0), f = d;
  int32_t i;
  for (i = 0; i < n; i += 8) {
    int16x8_t a = vld1q_s16(x + i), y = vld1q_s16(x + i + 1);
    a = vuzp2q_s16(vreinterpretq_s16_s32(vmull_s16(vget_low_s16(a), vget_low_s16(G))),
                   vreinterpretq_s16_s32(vmull_high_s16(a, G)));
    a = vqaddq_s16(vrshrq_n_s16(a, 1), vld1q_s16(w + i));
    vst1q_s16(w + i, a);
    d = vmlal_s16(d, vget_low_s16(a), vget_low_s16(y));
    f = vmlal_high_s16(f, a, y);
  }
  return vaddvq_s32(vaddq_s32(d, f));
#else
  int32_t i;
  uint32_t d = 0;
  for (i = 0; i < n; i++) {
    int32_t u = w[i] + ((((x[i] * g) >> 16) + 1) >> 1);
    w[i] = (int16_t)(u = u > 32767 ? 32767 : u < -32768 ? -32768 : u);
    d += (uint32_t)(u * x[i + 1]);
  }
  return (int32_t)d;
#endif
}

#ifdef FL6_AVX
/* the same with 16 at a time; the same numbers */
static inline FL6_T2 int32_t fl6_lms_avx2(int16_t *restrict w,
                                                                   const int16_t *restrict x, int32_t n,
                                                                   int32_t g)
{
  __m256i G = _mm256_set1_epi16((int16_t)g), one = _mm256_set1_epi16(1), d = _mm256_setzero_si256(), f = d;
  int16_t *we = w + n;
  __m128i r;
#define FL6_L2(o, d)                                                                                         \
  do {                                                                                                       \
    __m256i a = _mm256_mulhi_epi16(_mm256_loadu_si256((const __m256i *)(x + o)), G);                         \
    a = _mm256_adds_epi16(_mm256_srai_epi16(_mm256_add_epi16(a, one), 1),                                    \
                          _mm256_loadu_si256((const __m256i *)(w + o)));                                     \
    _mm256_storeu_si256((__m256i *)(w + o), a);                                                              \
    d = _mm256_add_epi32(d, _mm256_madd_epi16(a, _mm256_loadu_si256((const __m256i *)(x + o + 1))));         \
  } while (0)
  if (n == 16) FL6_L2(0, d);
  else if (n == 32) {
    FL6_L2(0, d);
    FL6_L2(16, f);
  } else
    for (; w != we; w += 128, x += 128) { /* by this many it does not wait for the loop */
      FL6_L2(0, d);
      FL6_L2(16, f);
      FL6_L2(32, d);
      FL6_L2(48, f);
      FL6_L2(64, d);
      FL6_L2(80, f);
      FL6_L2(96, d);
      FL6_L2(112, f);
    }
  d = _mm256_add_epi32(d, f);
  r = _mm_add_epi32(_mm256_castsi256_si128(d), _mm256_extracti128_si256(d, 1));
  r = _mm_add_epi32(r, _mm_shuffle_epi32(r, 0x4E));
  r = _mm_add_epi32(r, _mm_shuffle_epi32(r, 0xB1));
  return _mm_cvtsi128_si32(r);
}
#endif

/* the stages' rates: 2^(17 + qw) mu / sqrt(n * power) */
static void fl6_rate(Fl6Lms *l)
{
  int32_t e;
  uint32_t r;
  uint64_t v;
  r = fl6_rsqrt((uint64_t)(l->pw + l->n) * (uint32_t)l->n, &e); /* r 2^(e-30) = 2^32 / sqrt(n pw) */
  /* g = mu 2^(17 + qw - 32) r 2^(e - 30), mu Q16 */
  v = (uint64_t)r * (uint32_t)l->mu; /* < 2^47 */
  e = 17 + l->qw - 32 - 30 - 16 + e;
  v = e >= 0 ? v << (e > 16 ? 16 : e) : e < -63 ? 0 : v >> -e;
  l->g = v > 32767 * 256 / FL6_CL ? 32767 * 256 / FL6_CL : (int32_t)v;
}

/* ---- the state ---- */

#define FL6_TCTX (9 * 32 * 32)
#define FL6_MEM(n)                                                                                           \
  ((n) * (8 * (FL6_PAD + FL6_MAXBS + 8) + 8 * FL6_MAXBS + 32768  +                                             \
          3 * (FL6_K + 1) * (FL6_K + 1) * 8 + (4 << FL6_HT)) +                                               \
   2 * FL6_TCTX * 16 * (int32_t)sizeof(Fl6P) + 65536)

#define FL6_LN {1024, 256, 32, 16}
#define FL6_LQ {17, 16, 15, 14}
static const int32_t fl6_ln[FL6_NL] = FL6_LN, fl6_lq[FL6_NL] = FL6_LQ;
#define FL6_MU {1638, 2621, 1966, 2621}
static const int32_t fl6_lmu[FL6_NL] = FL6_MU;
static uint16_t fl6_rt[256];

FL6_IN int64_t poa_fl6_size(int32_t nch) { return (int64_t)sizeof(Fl6) + FL6_MEM(nch); }

/* s: poa_fl6_size(nch) bytes of zeros, aligned to 32; nch channels */
FL6_IN void poa_fl6_init(Fl6 *s, int32_t nch, int32_t bps)
{
  uint8_t *m = (uint8_t *)(s + 1);
  int32_t i, j, c, g;
  s->narrow = bps <= 16;
  m += (16 - ((uintptr_t)m & 15)) & 15;
#define TAKE(p, t, n)                                                                                        \
  do {                                                                                                       \
    p = (t *)m;                                                                                              \
    m += (((size_t)(n) * sizeof(t)) + 15) & ~(size_t)15;                                                     \
  } while (0)
  TAKE(s->t1, Fl6P, FL6_TCTX * 16);
  TAKE(s->t2, Fl6P, FL6_TCTX * 16);
  for (i = 0; i < FL6_TCTX * 16; i++) s->t1[i].p = s->t2[i].p = 32768;
  for (i = 0; i < 16 * 256; i++) ((uint16_t *)s->zf)[i] = 32768;
  for (i = 0; i < 3 * 64; i++) ((uint16_t *)s->sgn)[i] = 32768;
  for (i = 0; i < 16 * 8 * 4; i++) ((uint16_t *)s->mant)[i] = 32768;
  for (i = 0; i < 1 << 16; i++) s->pm[i] = 32768;
  s->nchan = nch;
  /* pairs: the front two, the fourth and fifth (or the last two) */
  for (c = 0, g = 0; c < nch; g++) {
    int32_t two = nch == 1   ? 0
                  : c == 0   ? 1
                  : nch == 3 ? 0
                  : nch == 4 ? c == 2
                  : nch == 5 ? c == 3
                  : nch >= 6 ? c == 4 || c == 6
                             : 0;
    Fl6Group *q = &s->g[g];
    if (c + 1 >= nch) two = 0;
    q->nc = 1 + two;
    q->n = two ? FL6_N : FL6_N1;
    q->k = q->n * q->nc;
    q->at = FL6_LPAD;
    for (i = 0; i < 3; i++)
      if (i == 0 || two) TAKE(q->cv[i], int64_t, (q->n + 1) * (q->n + 1));
    TAKE(q->tab, uint32_t, 1 << FL6_HT);
    for (i = 0; i < 2 * 3 * 16 * 4 * 3; i++) ((uint16_t *)q->mf)[i] = 32768;
    for (q->top = 1, i = 0; i < FL6_MM; i++) q->top *= 2654435761u;
    for (j = 0; j < q->nc; j++, c++) {
      Fl6Chan *h = &q->c[j];
      s->gof[c] = g;
      s->gix[c] = j;
      TAKE(h->y, int32_t, FL6_PAD + FL6_MAXBS + 8);
      TAKE(h->y16, int16_t, FL6_PAD + FL6_MAXBS + 8);
      h->lr = -1;
      for (i = 0; i < FL6_NL; i++) {
        h->l[i].n = fl6_ln[i];
        h->l[i].qw = fl6_lq[i];
        h->l[i].mu = fl6_lmu[i];
      }
    }
  }
  s->ngroup = g;
  for (c = 0; c < nch; c++) {
    TAKE(s->fr.s[c].x, int32_t, FL6_MAXBS + 8);
    TAKE(s->fr.s[c].fp, int32_t, FL6_MAXBS + 8);
    TAKE(s->fr.s[c].rice, uint8_t, 32768);
  }
  s->havelast = 0;
}

/* ---- the coder's pieces ---- */

/* n bits at even odds, many at a time where the range allows */
static inline uint32_t fl6_raw(ArCore *a, uint32_t v, int32_t n)
{
  uint32_t out = 0;
  while (n > 0) {
    int32_t m = n > 12 ? 12 : n;
    uint32_t r = a->x2 - a->x1, b;
    if (r < 1u << 20) {
      m = 1;
      b = (uint32_t)ar_code(a, (int32_t)(v >> (n - 1)) & 1, 32768);
    } else {
      r >>= m;
      if (a->enc) b = (v >> (n - m)) & ((1u << m) - 1);
      else {
        b = (a->x - a->x1) / r;
        if (b >> m) b = (1u << m) - 1;
      }
      a->x1 += b * r;
      if (b != (1u << m) - 1) a->x2 = a->x1 + r - 1;
      ar_shift(a);
    }
    out = out << m | b;
    n -= m;
  }
  return out;
}

static inline int32_t fl6_ad(ArCore *a, uint16_t *p, int32_t bit, int32_t r)
{
  int32_t q = *p;
  if (q < 48) q = 48;
  if (q > 65488) q = 65488;
  bit = ar_code(a, bit, q);
  if (bit) *p = (uint16_t)(*p + ((65535 - *p) >> r));
  else *p = (uint16_t)(*p - (*p >> r));
  return bit;
}

/* the same, for bits near even: no branch on them */
static inline int32_t fl6_adb(ArCore *a, uint16_t *p, int32_t bit, int32_t r)
{
  const uint32_t v = *p, q = v < 48 ? 48 : v > 65488 ? 65488 : v,
                 mid = a->x1 + (uint32_t)(((uint64_t)(a->x2 - a->x1) * q) >> 16);
  uint32_t m;
  if (!a->enc) bit = a->x <= mid;
  m = 0u - (uint32_t)bit;
  a->x2 = (mid & m) | (a->x2 & ~m);
  a->x1 = (a->x1 & m) | ((mid + 1) & ~m);
  ar_shift(a);
  *p = (uint16_t)(v + (((v ^ (m & 65535)) >> r ^ ~m) - ~m)); /* towards 65535, or 0 */
  return bit;
}

static inline int32_t fl6_two(ArCore *a, Fl6P *x, Fl6P *y, int32_t bit)
{
  int32_t p = x->p, q = y->p, t = bit;
  bit = ar_code(a, t, (p + q + 1) >> 1);
  t = bit ? 65535 : 0;
  p += ((t - p) * (int32_t)(fl6_rt[x->n] >> 1)) >> 15;
  q += ((t - q) * (int32_t)(fl6_rt[y->n] >> 1)) >> 15;
  x->p = (uint16_t)(p < 24 ? 24 : p > 65511 ? 65511 : p);
  y->p = (uint16_t)(q < 24 ? 24 : q > 65511 ? 65511 : q);
  if (x->n < FL6_AL) x->n++;
  if (y->n < FL6_AL) y->n++;
  return bit;
}

/* a tree of n bits (n <= 8) in the context c */
static uint32_t fl6_tree(Fl6 *s, ArCore *a, uint32_t c, uint32_t v, int32_t n)
{
  uint32_t node = 1;
  int32_t i;
  for (i = n - 1; i >= 0; i--)
    node =
        node * 2 + (uint32_t)fl6_ad(a, &s->pm[(c * 256 + node) & ((1 << 16) - 1)], (int32_t)(v >> i) & 1, 4);
  return node - (1u << n);
}

/* a magnitude's class on eighths of a bit */
static inline int32_t flog8(int64_t v)
{
  int32_t n = bitlen((uint64_t)v);
  return n < 4 ? (int32_t)v : n * 8 + (int32_t)((v >> (n - 4)) & 7);
}

static inline void fl6_size(Fl6 *s, int32_t ch, int64_t p, int32_t x)
{
  Fl6Sz *z = &s->sz[ch];
  int64_t e = ((int64_t)x * 256 - p);
  if (e < 0) e = -e;
  e <<= 4;
  z->a1 += (e - z->a1) >> 3;
  z->a2 += (e - z->a2) >> 5;
  z->a3 += (e - z->a3) >> 7;
}

/* a sample, given its prediction p (Q8) */
static inline int32_t fl6_sample(Fl6 *s, ArCore *a, int32_t ch, int64_t p, int32_t x)
{
  Fl6Sz *z = &s->sz[ch];
  int32_t enc = a->enc, k, r1, r2, r3, l2, base, set, up, j, kj, i, b, m, pref, sub;
  int32_t pi = (int32_t)(p >> 8), fr = (int32_t)(p & 255);
  uint32_t d = 0, t, rem;
  Fl6P *t1, *t2;
  k = bitlen((uint64_t)(z->a1 + 2 * z->a2 + z->a3) >> 14) - 1;
  if (k < 0) k = 0;
  base = (k + 12) * 8;
  l2 = flog8(z->a2 + 1024) - base;
  r1 = clamp3((flog8(z->a1 + 1024) - base) >> 1, 15) + 16;
  r2 = clamp3(l2, 15) + 16;
  r3 = clamp3(flog8(z->a3 + 1024) - base, 15) + 16;
  if (enc) {
    up = x > pi;
    d = up ? (uint32_t)x - (uint32_t)pi - 1 : (uint32_t)pi - (uint32_t)x;
  } else up = 0;
  if (k >= 3) up = fl6_adb(a, &s->sgn[2][s->ls[ch]], up, 9);
  else up = fl6_adb(a, &s->sgn[k > 1][(k > 1 ? 0 : k * 32) + (fr >> 5) * 4 + (clamp3(l2 >> 2, 1) + 1)], up, 6);
  s->ls[ch] = 1 + up;
  set = k >= 2 ? 0 : 1 + k * 4 + (up ? fr >> 6 : 3 - (fr >> 6));
  t1 = s->t1 + ((set * 32 + r2) * 32 + r1) * 16;
  t2 = s->t2 + ((set * 32 + r2) * 32 + r3) * 16;
  for (t = 0, j = 0, kj = k;;) {
    int32_t q = j < 15 ? j : 15;
    b = fl6_two(a, t1 + q, t2 + q, enc ? d - t >= 1u << kj : 0);
    if (!b) break;
    t += 1u << kj;
    j++;
    if (j >= 8 && !(j & 1) && kj < 31) kj++;
    if (j > 60) {
      a->bad = 1;
      break;
    }
  }
  if (kj) {
    rem = d - t;
    m = kj;
    pref = 1;
    sub = (l2 + 31) & 7;
    for (i = 0; i < 1; i++) {
      m--;
      b = fl6_adb(a, &s->mant[j < 15 ? j : 15][sub][pref], enc ? (int32_t)(rem >> m) & 1 : 0, 7);
      pref = pref * 2 + b;
      if (!enc) t += (uint32_t)b << m;
    }
    if (m) {
      uint32_t w = fl6_raw(a, enc ? rem & ((1u << m) - 1) : 0, m);
      if (!enc) t += w;
    }
  }
  if (!enc) x = (int32_t)((uint32_t)pi + (uint32_t)up + ((t ^ (0u - (uint32_t)up ^ ~0u)) + 1u - (uint32_t)up)); /* + 1 + t, or - t */
  fl6_size(s, ch, p, x);
  return x;
}

/* ---- the samples of a pair, or of a channel alone ---- */

static void fl6_scale(Fl6Chan *h, int32_t at, int32_t want)
{
  int32_t d = want - h->lr, i, j;
  if (h->lr >= 0 && d)
    for (i = 0; i < FL6_NL; i++) {
      int64_t t;
      Fl6Lms *l = &h->l[i];
      l->pw = 0;
      for (j = at - l->n; j < at; j++) { l->v[j] = (int16_t)sat16(shs(l->v[j], -d)); }
      for (j = at - l->n; j < at; j++) l->pw += l->v[j] * l->v[j];
      t = shs(h->ea[i], -d); /* to a scale far lower: no more than a miss can be */
      h->ea[i] = t > 1 << 23 ? 1 << 23 : (int32_t)t;
      t = shs(l->p, -d);
      l->p = t > 1 << 17 ? 1 << 17 : t < -(1 << 17) ? -(1 << 17) : (int32_t)t;
    }
  h->lr = want;
}

/* the stages' scale, by the level of the miss, and with it the stacks';
   n: the samples of the frame so far. A level that has fallen by far is
   taken at once: its mean over 1024 samples would hold for thousands. */
static __attribute__((noinline)) int32_t fl6_level(Fl6Group *g, Fl6Stack *const *stk, int32_t ibps, int32_t n)
{
  int32_t c, i, w, lm = 0;
  for (c = 0; c < g->nc; c++) {
    Fl6Chan *h = &g->c[c];
    if (h->lr < 0) h->lev = (int64_t)1 << (ibps + 3);
    if (n) { /* the sum, of 256 samples: x256 already */
      if (h->sum < h->lev >> 4) {
        if (h->sum > h->low) h->low = h->sum;
        if (++h->nlow == FL6_LOW) {
          if (h->low >= 1 << 16) h->lev = h->low; /* under a unit a sample: silence, the sound comes back */
          h->low = h->nlow = 0;
        }
      } else h->low = h->nlow = 0;
    }
    h->sum = 0;
    w = bitlen((uint64_t)h->lev >> 8) - 9;
    if (w < 0) w = 0;
    if (h->lr < 0 || w > h->lr || w < h->lr - 1) fl6_scale(h, g->at, w);
    if (h->lr > lm) lm = h->lr;
  }
  for (c = 0; c < g->nc; c++) {
    Fl6Stack *t = stk[c];
    if (t->lr != lm) {
      int32_t d = 2 * (t->lr - lm);
      int64_t mx = 0;
      for (i = 0; i < FL6_ST; i++)
        if (t->c[i * FL6_ST + i] > mx) mx = t->c[i * FL6_ST + i];
      if (d > 0 && bitlen((uint64_t)mx) + d > 40)
        d = 40 - bitlen((uint64_t)mx); /* far louder then: its weight held */
      for (i = 0; i < FL6_ST * FL6_ST; i++) t->c[i] = shs(t->c[i], d);
      for (i = 0; i < FL6_ST; i++) t->b[i] = shs(t->b[i], d);
      t->lr = lm;
    }
  }
  return lm;
}

/* w y for the depths up to 16, Q20 */
static inline int64_t fl6_dotw(const int16_t *wh, const int16_t *wl, const int16_t *y, int32_t n)
{
  int32_t i;
#if defined(__SSE2__) && !defined(POA_SCALAR)
  __m128i h = _mm_setzero_si128(), l = h;
  for (i = 0; i < n; i += 8) {
    __m128i a = _mm_loadu_si128((const __m128i *)(y + i));
    h = _mm_add_epi32(h, _mm_madd_epi16(a, _mm_loadu_si128((const __m128i *)(wh + i))));
    l = _mm_add_epi32(l, _mm_madd_epi16(a, _mm_loadu_si128((const __m128i *)(wl + i))));
  }
  { /* the two sums at once */
    __m128i a = _mm_unpacklo_epi32(h, l), b = _mm_unpackhi_epi32(h, l);
    int64_t r;
    a = _mm_add_epi32(a, b);
    a = _mm_add_epi32(a, _mm_unpackhi_epi64(a, a));
    _mm_storel_epi64((__m128i *)&r, a);
    return ((int64_t)(int32_t)r << 10) + (int32_t)(r >> 32);
  }
#else
  uint32_t h = 0, l = 0;
  for (i = 0; i < n; i++) {
    h += (uint32_t)(wh[i] * y[i]);
    l += (uint32_t)(wl[i] * y[i]);
  }
  return ((int64_t)(int32_t)h << 10) + (int32_t)l;
#endif
}

static inline int64_t fl6_dot32(const int32_t *w, const int32_t *y, int32_t n)
{
  int64_t d = 0;
  int32_t i;
  for (i = 0; i < n; i++) d += (int64_t)w[i] * y[i];
  return d;
}

#ifdef FL6_AVX
/* the same, n a multiple of 8 */
static inline FL6_T2 int64_t fl6_dot32a(const int32_t *w, const int32_t *y, int32_t n)
{
  __m256i d = _mm256_setzero_si256();
  __m128i r;
  int64_t v;
  int32_t i;
  for (i = 0; i < n; i += 8) {
    const __m256i a = _mm256_loadu_si256((const __m256i *)(w + i)),
                  b = _mm256_loadu_si256((const __m256i *)(y + i));
    d = _mm256_add_epi64(d, _mm256_add_epi64(_mm256_mul_epi32(a, b), _mm256_mul_epi32(_mm256_shuffle_epi32(a, 0xF5),
                                                                                      _mm256_shuffle_epi32(b, 0xF5))));
  }
  r = _mm_add_epi64(_mm256_castsi256_si128(d), _mm256_extracti128_si256(d, 1));
  r = _mm_add_epi64(r, _mm_unpackhi_epi64(r, r));
  _mm_storel_epi64((__m128i *)&v, r);
  return v;
}
#define FL6_DOT32(w, y, n) (avx ? fl6_dot32a(w, y, n) : fl6_dot32(w, y, n))
#else
#define FL6_DOT32(w, y, n) fl6_dot32(w, y, n)
#endif

static inline int32_t cl20(int64_t v)
{ return v > 1 << 20 ? 1 << 20 : v < -(1 << 20) ? -(1 << 20) : (int32_t)v; }

/* five unknowns: too few for AVX2 to help */
static __attribute__((noinline)) void fl6_stack(Fl6Work *wk, Fl6Stack *t)
{
  static const int64_t z0[1] = {0};
  int64_t mx = 1, M[FL6_ST][FL6_ST + 4];
  int32_t W[1][FL6_K], z, i, j;
  for (i = 0; i < FL6_ST; i++)
    if (t->c[i * FL6_ST + i] > mx) mx = t->c[i * FL6_ST + i];
  z = (__builtin_clzll((uint64_t)mx) - 4) & ~1;
  for (i = 0; i < FL6_ST; i++) {
    for (j = 0; j <= i; j++) M[j][i] = shs(t->c[i * FL6_ST + j], z);
    M[i][i] += (int64_t)32768 << (z > 40 ? 40 : z < 0 ? 0 : z);
    M[i][FL6_ST] = shs(t->b[i], z);
  }
  fl6_solve(wk, FL6_ST, &M[0][0], 1, W, FL6_SR, z0, 0, FL6_ST + 4, 0);
  for (i = 0; i < FL6_ST; i++) t->g[i] = W[0][i];
}

#ifdef FL6_AVX
/* what the stack learns from a sample (fl6_body has the plain loop); four at a time, over the diagonal too, where
   nobody looks */
static inline FL6_T2 void fl6_learna(Fl6Stack *t, const int32_t *xs, int64_t e)
{
  const __m256i x = _mm256_cvtepi32_epi64(_mm_loadu_si128((const __m128i *)xs)),
                top = _mm256_set1_epi64x((int64_t)1 << (63 - FL6_SD));
  const int64_t l = xs[FL6_ST - 1];
  int32_t i;
#define FL6_LN4(p, y)                                                                                        \
  do {                                                                                                       \
    const __m256i v = _mm256_loadu_si256((const __m256i *)(p)),                                              \
                  q = _mm256_sub_epi64(_mm256_xor_si256(_mm256_srli_epi64(v, FL6_SD), top), top);            \
    _mm256_storeu_si256((__m256i *)(p),                                                                      \
                        _mm256_add_epi64(v, _mm256_sub_epi64(_mm256_mul_epi32(x, _mm256_set1_epi64x(y)), q))); \
  } while (0)
  for (i = 0; i < FL6_ST; i++) FL6_LN4(t->c + i * FL6_ST, xs[i]);
  FL6_LN4(t->b, e);
#undef FL6_LN4
  t->c[FL6_ST * FL6_ST - 1] += l * l - (t->c[FL6_ST * FL6_ST - 1] >> FL6_SD);
  t->b[FL6_ST - 1] += l * e - (t->b[FL6_ST - 1] >> FL6_SD);
}
#endif

/* the repeats' buffer: the bytes it should have for the frame at hand, or 0
   when it is large enough; then the new one, of zeros, what the old one had
   kept. Its parts are `apart` bytes in all, or `bytes` if 0: with the most from
   the start (memory not touched is not taken), they grow where they are */
static int32_t fl6_histw(const Fl6 *s) /* a frame's bytes */
{
  int32_t j, w = 0;
  if (!s->narrow) return 4 * s->nchan;
  for (j = 0; j < s->ngroup; j++) w += 2 * s->g[j].nc;
  return w;
}
static int64_t fl6_histn(const Fl6 *s) /* the most frames */
{
  int64_t most = 1 << FL6_HB;
  while (most * 4 * (s->narrow ? s->ngroup : s->nchan) > FL6_HMAX) most >>= 1;
  return most;
}
#define FL6_HPAD 256 /* 16 bytes after each part: a word is written whole, 4 bytes, and one part must not reach
                        the next, which may be moved to a larger buffer yet */
FL6_IN int64_t poa_fl6_histmost(const Fl6 *s) /* the bytes it may come to have */
{ return fl6_histn(s) * fl6_histw(s) + FL6_HPAD; }
FL6_IN int64_t poa_fl6_hist(const Fl6 *s)
{
  int64_t n = s->g[0].hm ? (int64_t)s->g[0].hm + 1 : 0, m = n ? n : 65536, at = 0, most = fl6_histn(s);
  int32_t j;
  for (j = 0; j < s->ngroup; j++)
    if (s->g[j].hp > at) at = s->g[j].hp;
  at += s->fr.bs;
  if (n >= most || at <= n) return 0;
  while (m < at) m *= 2;
  if (m > most) m = most;
  return m * fl6_histw(s) + FL6_HPAD;
}
/* a part: w bytes a frame; where the next one goes */
static uint8_t *fl6_histat(uint8_t **h, uint8_t *p, int64_t had, int64_t d, int32_t w)
{
  int64_t i;
  if (had && *h != p)
    for (i = 0; i < had * w; i++) p[i] = (*h)[i];
  *h = p;
  return p + d * w + 16;
}
FL6_IN void poa_fl6_sethist(Fl6 *s, uint8_t *p, int64_t bytes, int64_t apart)
{
  const int32_t w = fl6_histw(s);
  const int64_t n = fl6_sdiv(bytes - FL6_HPAD, w), d = apart ? fl6_sdiv(apart - FL6_HPAD, w) : n,
                had = s->g[0].hm ? (int64_t)s->g[0].hm + 1 : 0;
  int32_t j, c;
  for (j = 0; j < s->ngroup; j++) {
    Fl6Group *g = &s->g[j];
    if (s->narrow) p = fl6_histat(&g->hist[0], p, had, d, 2 * g->nc);
    else
      for (c = 0; c < g->nc; c++) p = fl6_histat(&g->hist[c], p, had, d, 3);
  }
  for (j = 0; j < s->ngroup; j++) {
    Fl6Group *g = &s->g[j];
    if (!s->narrow)
      for (c = 0; c < g->nc; c++) p = fl6_histat(&g->top8[c], p, g->far ? had : 0, d, 1);
    g->hm = (uint32_t)n - 1;
  }
}
/* a frame's word in it, of w bytes; and put there: with the start of the next one, the oldest, which nobody reads */
static inline int32_t fl6_was(const Fl6Group *g, int32_t c, uint32_t i, const int32_t w, const int32_t far)
{
  uint32_t v;
  uint16_t h;
  if (w == 2) {
    __builtin_memcpy(&h, g->hist[0] + (size_t)i * 2, 2);
    return h;
  }
  __builtin_memcpy(&v, g->hist[c] + (size_t)i * (uint32_t)w, 4);
  if (w == 3) v = (uint32_t)((int32_t)(v << 8) >> 8);
  if (w == 3 && far) v ^= (uint32_t)g->top8[c][i] << 24;
  return (int32_t)v;
}
static inline void fl6_keep(Fl6Group *g, int32_t c, uint32_t i, const int32_t w, int32_t v)
{
  uint8_t *p = g->hist[c] + (size_t)i * (uint32_t)w;
  if (w == 2) __builtin_memcpy(p, &v, 2); /* each its own: clang calls memcpy for a size it does not know yet */
  else __builtin_memcpy(p, &v, 4);
}
static __attribute__((noinline)) void fl6_far(Fl6Group *g, uint32_t i, int32_t two, const int32_t *D)
{
  int32_t c;
  g->far = 1;
  for (c = 0; c <= two; c++)
    g->top8[c][i] = (uint8_t)(((uint32_t)D[c] ^ (uint32_t)((int32_t)((uint32_t)D[c] << 8) >> 8)) >> 24);
}

/* follows a repeat, or looks for one: D what the channels held. two: two
   words a frame; else D[0] is both channels. w: a word's bytes */
static inline void fl6_repeat(Fl6Group *g, const int32_t two, const int32_t w, const int32_t *D)
{
#define FL6_WAS(c, i) fl6_was(g, c, (i) & FL6_HM, w, far)
#define FL6_OLD(c) (w == 3 ? g->near[c][(g->hp - FL6_MM) & 31] : FL6_WAS(c, g->hp - FL6_MM))
  int32_t far = w == 3 && __builtin_expect(g->far, 0);
  uint32_t at = g->hp & FL6_HM, h, k;
  if (g->ml) {
    int32_t ok = FL6_WAS(0, g->mp) == D[0] && (!two || FL6_WAS(1, g->mp) == D[1]);
    g->mp++;
    if (ok) {
      if (g->ml < 65535) g->ml++;
      if ((g->ml & 63) == 0 && g->miss) g->miss--;
    } else {
      g->ml = g->ml >= 32 ? g->ml >> 2 : 0;
      g->miss++;
    }
  }
  h = g->h * 2654435761u + (uint32_t)D[0] - (uint32_t)FL6_OLD(0) * g->top;
  if (two) h += ((uint32_t)D[1] - (uint32_t)FL6_OLD(1) * g->top) * 40503u;
  g->h = h;
  if (w == 3) {
    g->near[0][g->hp & 31] = D[0];
    if (two) g->near[1][g->hp & 31] = D[1];
  }
  fl6_keep(g, 0, at, w, D[0]);
  if (two) fl6_keep(g, 1, at, w, D[1]);
  if (w == 3 && __builtin_expect(far || (((uint32_t)D[0] + (1u << 23)) | (two ? (uint32_t)D[1] + (1u << 23) : 0)) >> 24, 0)) {
    fl6_far(g, at, two, D);
    far = 1; /* the first one: this very call may look for a repeat and read it back */
  }
  g->hp++;
  h *= 2246822519u;
  if ((h & FL6_HS) == 0) {
    uint32_t *tp = &g->tab[h >> (32 - FL6_HT)];
    if (!g->ml && *tp && g->hp - *tp < FL6_HM - 64) {
      for (k = 1; k <= 32; k++)
        if (FL6_WAS(0, g->hp - k) != FL6_WAS(0, *tp - k) || (two && FL6_WAS(1, g->hp - k) != FL6_WAS(1, *tp - k)))
          break;
      if (k > FL6_MV) {
        g->ml = (int32_t)k - 1;
        g->mp = *tp;
        g->miss = 0;
      }
    }
    *tp = g->hp;
  }
#undef FL6_WAS
#undef FL6_OLD
}

#ifdef FL6_AVX
#define FL6_LMS(w, x, n, g) (avx ? fl6_lms_avx2(w, x, n, g) : fl6_lms(w, x, n, g))
#else
#define FL6_LMS fl6_lms
#endif

/* the stages' last inputs to the front */
static __attribute__((noinline)) void fl6_front(Fl6Group *g)
{
  const int32_t d = g->at - FL6_LPAD;
  int32_t c, i, j;
  for (c = 0; c < g->nc; c++)
    for (j = 0; j < FL6_NL; j++) {
      int16_t *v = g->c[c].l[j].v;
      for (i = FL6_LPAD - fl6_ln[j]; i < FL6_LPAD; i++) v[i] = v[i + d];
    }
  g->at = FL6_LPAD;
}

static inline __attribute__((always_inline)) void fl6_body(Fl6 *s, ArCore *ac, int32_t gi, int32_t c0,
                                                           const int32_t nc, const int32_t wide,
                                                           const int32_t avx)
{
  (void)avx;
  const int32_t N = nc == 2 ? FL6_N : FL6_N1;
  Fl6Group *g = &s->g[gi];
  Fl6Frame *f = &s->fr;
  Fl6Stack *stk[2];
  ArCore ar = *ac, *a = &ar;
  const int32_t nar = s->narrow;
  int32_t bs = f->bs, as = f->chan, n, c, i, j, lm, fill = g->fill, enc = ac->enc, at;
  int32_t A[2][2] = {{2, 0}, {0, 2}}, kind[2], ysh = f->ibps > FL6_YB ? f->ibps - FL6_YB : 0;
  int64_t lim[2];
  int32_t rc[2][32], ro[2];
  for (c = 0; c < nc; c++) kind[c] = f->nch == 2 ? c : 4 + c0 + c;
  if (f->nch == 2 && as >= 8) {
    if (as == 8) {
      A[1][0] = 2;
      A[1][1] = -2;
      kind[1] = 2;
    } else if (as == 9) {
      A[0][1] = -2;
      kind[0] = 2;
    } else {
      A[0][0] = A[0][1] = 1;
      A[1][0] = 2;
      A[1][1] = -2;
      kind[0] = 3;
      kind[1] = 2;
    }
  } else as = 0;
  for (c = 0; c < nc; c++) {
    stk[c] = &s->st[kind[c]];
    lim[c] = ((int64_t)1 << (f->s[c0 + c].bps + f->s[c0 + c].wasted - 1 + 8));
    /* FLAC's coefficients the oldest sample's first, zeros before to a multiple of 8 */
    ro[c] = 0;
    if (f->s[c0 + c].type > 1) {
      const Fl6Sub *u = &f->s[c0 + c];
      ro[c] = (u->order + 7) & ~7;
      for (i = 0; i < ro[c]; i++) rc[c][i] = i < ro[c] - u->order ? 0 : u->coef[ro[c] - 1 - i];
    }
  }
  lm = fl6_level(g, stk, f->ibps, 0);
  /* a value in Q8 to the stacks' scale */
#define SC(v) cl20(((v) << 3) >> lm)
  for (n = 0; n < bs; n++) {
    int64_t pc[2], q[FL6_NL][2], X[2] = {0, 0}, Y[2], base0 = 0, MV[2], e;
    int32_t fresh = (n & 15) == 0, mv = g->ml > 0, hit = 0;
    if ((n & 255) == 0 && n) lm = fl6_level(g, stk, f->ibps, n);
    for (c = 0; c < nc; c++) {
      Fl6Chan *h = &g->c[c];
      int64_t d = 0, u;
      if (wide) {
        for (j = 0; j < nc; j++) d += FL6_DOT32(h->w + j * N, g->c[j].y + FL6_PAD + n - N, N);
        d >>= 16;
      } else {
        for (j = 0; j < nc; j++) d += fl6_dotw(h->wh[j], h->wl[j], g->c[j].y16 + FL6_PAD + n - N, N);
        d >>= 12;
      }
      if (d > lim[c] * 4) d = lim[c] * 4;
      if (d < -lim[c] * 4) d = -lim[c] * 4;
      h->p1 = u = d;
      for (j = 0; j < FL6_NL; j++) u += q[j][c] = (int64_t)h->l[j].p << h->lr;
      pc[c] = u;
    }
    if (nc == 2 && fresh) {
      const int64_t *v = g->in;
      const int32_t *p = A[0], *r = A[1];
      int64_t den = p[0] * p[0] * v[0] + p[1] * p[1] * v[1] + 2 * p[0] * p[1] * v[2] + 1;
      int64_t num = p[0] * r[0] * v[0] + p[1] * r[1] * v[1] + (p[0] * r[1] + p[1] * r[0]) * v[2];
      int32_t z = bitlen((uint64_t)den) - 40;
      if (z > 0) {
        den >>= z;
        num >>= z;
      }
      if (den < 1) den = 1;
      g->rho = clampi(fl6_sdiv(num * 65536, den), 1 << 19);
    }
    if (__builtin_expect(mv, 0)) {
      int64_t m0 = fl6_was(g, 0, g->mp & FL6_HM, nar ? 2 * nc : 3, g->far),
              m1 = nc == 2 && !nar ? fl6_was(g, 1, g->mp & FL6_HM, 3, g->far) : 0;
      if (nar) {
        m1 = m0 >> 16;
        m0 = (int16_t)m0;
      }
      MV[0] = (A[0][0] * m0 + A[0][1] * m1) >> 1;
      MV[1] = (A[1][0] * m0 + A[1][1] * m1) >> 1;
    }
    for (c = 0; c < nc; c++) {
      Fl6Sub *u = &f->s[c0 + c];
      Fl6Stack *t = stk[c];
      int32_t wst = u->wasted, xs[FL6_ST], has = n >= u->order && u->type > 1, x = u->x[n], y = 0, z;
      int64_t base, p, cor;
      base = nc == 2 ? (A[c][0] * pc[0] + A[c][1] * pc[1]) >> 1 : pc[0];
      if (c) base += ((X[0] * 256 - base0) * g->rho) >> 16;
      else base0 = base;
      if (u->type == 0) {
        X[c] = (int64_t)x << wst;
        continue;
      }
      xs[0] = 0;
      if (has) {
        int64_t d;
        if (enc) d = u->fp[n]; /* poa_fl6_read's */
        else {
          if (n >= ro[c]) d = FL6_DOT32(rc[c], u->x + n - ro[c], ro[c]);
          else {
            const int32_t *xp = u->x + n - 1;
            for (d = 0, i = 0; i < u->order; i++) d += (int64_t)u->coef[i] * xp[-i];
          }
          d >>= u->shift;
          u->fp[n] = (int32_t)d;
        }
        xs[0] = SC((d << (8 + wst)) - base);
      }
      for (j = 0; j < FL6_NL; j++)
        xs[j + 1] = SC(nc == 2 ? (A[c][0] * q[j][0] + A[c][1] * q[j][1]) >> 1 : q[j][0]);
      for (cor = 0, i = 0; i < FL6_ST; i++) cor += (int64_t)t->g[i] * xs[i];
      p = base + (((cor >> 16) << lm) >> 11);
      if (p > lim[c]) p = lim[c];
      if (p < -lim[c]) p = -lim[c];
      p >>= wst;
      z = has && (s->zr[c0 + c] > FL6_ZT || ((s->zh[c0 + c] & ((1u << FL6_ZN) - 1)) == (1u << FL6_ZN) - 1 &&
                                             s->sz[c0 + c].a3 > FL6_ZG << 12));
      if (__builtin_expect(mv | z, 0) && !u->dup) {
        int32_t mx = 0;
        if (mv) {
          mx = (int32_t)(MV[c] >> wst);
          y = fl6_ad(a,
                     &g->mf[c][c ? 1 + hit : 0][min32(bitlen((uint64_t)g->ml), 15)][min32(g->miss, 3)]
                           [z ? 1 + (mx == u->fp[n]) : 0],
                     enc ? x == mx : 0, 5);
          hit = y;
          if (y) x = mx;
          else if (mx == u->fp[n]) z = 0;
        }
        if (!y && z) {
          y = fl6_ad(a, &s->zf[s->zr[c0 + c] >> 12][s->zh[c0 + c] & 255], enc ? x == u->fp[n] : 0, 5);
          if (y) x = u->fp[n];
        }
      }
      if (u->dup) {
        if (!enc) x = (int32_t)((uint32_t)f->s[u->src].x[n] << f->s[u->src].wasted) >> wst;
        fl6_size(s, c0 + c, p, x);
      } else if (y) fl6_size(s, c0 + c, p, x);
      else x = fl6_sample(s, a, c0 + c, p, x);
      u->x[n] = x;
      if (has) {
        y = x == u->fp[n];
        s->zr[c0 + c] += ((y ? 65535 : 0) - s->zr[c0 + c]) >> 6;
        s->zh[c0 + c] = s->zh[c0 + c] * 2 + (uint32_t)y;
      }
      X[c] = (int64_t)x << wst;
      /* the stack learns */
      e = SC(X[c] * 256 - base);
#ifdef FL6_AVX
      if (avx) fl6_learna(t, xs, e);
      else
#endif
        for (i = 0; i < FL6_ST; i++) {
          int64_t *cr = t->c + i * FL6_ST;
          for (j = 0; j <= i; j++) cr[j] += (int64_t)xs[i] * xs[j] - (cr[j] >> FL6_SD);
          t->b[i] += xs[i] * e - (t->b[i] >> FL6_SD);
        }
      if ((++t->k & FL6_SK) == 0) fl6_stack(&s->wk, t);
    }
    at = g->at;
    /* left and right */
    if (as == 0) {
      Y[0] = X[0];
      Y[1] = X[1];
    } else if (as == 8) {
      Y[0] = X[0];
      Y[1] = X[0] - X[1];
    } else if (as == 9) {
      Y[1] = X[1];
      Y[0] = X[0] + X[1];
    } else {
      int64_t m = X[0] * 2 + (X[1] & 1);
      Y[0] = (m + X[1]) >> 1;
      Y[1] = (m - X[1]) >> 1;
    }
    if (nar) {
      int32_t D = (int32_t)((uint32_t)Y[0] & 0xFFFF) | (nc == 2 ? (int32_t)((uint32_t)Y[1] << 16) : 0);
      fl6_repeat(g, 0, 2 * nc, &D);
    } else {
      int32_t D[2];
      D[0] = (int32_t)Y[0];
      D[1] = (int32_t)Y[1];
      fl6_repeat(g, nc == 2, 3, D);
    }
    if (nc == 2) {
      int64_t e0 = SC(Y[0] * 256 - pc[0]), e1 = SC(Y[1] * 256 - pc[1]);
      g->in[0] += e0 * e0 - (g->in[0] >> FL6_ID);
      g->in[1] += e1 * e1 - (g->in[1] >> FL6_ID);
      g->in[2] += e0 * e1 - (g->in[2] >> FL6_ID);
    }
    for (c = 0; c < nc; c++) {
      Fl6Chan *h = &g->c[c];
      int32_t v;
      h->y[FL6_PAD + n] = (int32_t)Y[c];
      if (!wide) h->y16[FL6_PAD + n] = (int16_t)sat16(Y[c]); /* not -32768: two of its squares do not fit */
      e = Y[c] * 256 - h->p1;
      h->sum += e < 0 ? -e : e;
      h->lev += ((e < 0 ? -e : e) * 256 - h->lev) >> 10;
      v = sat16(e >> h->lr);
      for (j = 0; j < FL6_NL; j++) {
        Fl6Lms *l = &h->l[j];
        const int32_t ln = fl6_ln[j];
        int32_t er = v - l->p, ae = er < 0 ? -er : er, r;
        int16_t *vp = l->v + at;
        if (fresh) {
          fl6_rate(l);
          l->inv = (int32_t)((1u << 31) / (uint32_t)(h->ea[j] + 128));
        }
        r = clampi(((int64_t)er * l->inv) >> 16, FL6_CL); /* er / its mean, Q8 */
        h->ea[j] += ((ae << 7) - h->ea[j]) >> FL6_ED;
        *vp = (int16_t)v;
        l->pw += v * v - (int32_t)vp[-ln] * vp[-ln];
        l->r = (l->g * r) >> 8;
        v = sat16(er);
      }
    }
    /* apart, so that the inputs just stored are in the cache when read whole */
    for (c = 0; c < nc; c++) {
      Fl6Lms *l = g->c[c].l;
#define FL6_NEXT(ln, qw)                                                                                     \
  l->p = (FL6_LMS(l->w, l->v + at - ln, ln, l->r)         + (1 << (qw - 1))) >> qw;                        \
  l++
      FL6_NEXT(1024, 17); /* FL6_LN and FL6_LQ, each length its own code */
      FL6_NEXT(256, 16);
      FL6_NEXT(32, 15);
      FL6_NEXT(16, 14);
    }
    g->at = ++at;
    if (at == FL6_LPAD + FL6_LAT) fl6_front(g);
    if (++fill == FL6_B) {
      fill = 0;
      FL6_OLS(&s->wk, g, FL6_PAD + n + 1, wide, ysh);
    }
  }
#undef SC
  g->fill = fill;
  *ac = ar;
  /* the history to the front */
  for (c = 0; c < nc; c++) {
    Fl6Chan *h = &g->c[c];
    for (i = 0; i < FL6_PAD; i++) {
      h->y[i] = h->y[i + bs];
      h->y16[i] = h->y16[i + bs];
    }
  }
}

#define FL6_G(name, at, nc, wide, avx)                                                                             \
  static __attribute__((noinline)) at void name(Fl6 *s, ArCore *a, int32_t gi, int32_t c0)                   \
  { fl6_body(s, a, gi, c0, nc, wide, avx); }
#define FL6_NONE
FL6_G(fl6_g1n, FL6_NONE, 1, 0, 0)
FL6_G(fl6_g2n, FL6_NONE, 2, 0, 0)
FL6_G(fl6_g1w, FL6_NONE, 1, 1, 0)
FL6_G(fl6_g2w, FL6_NONE, 2, 1, 0)
#ifdef FL6_AVX
/* the same again for the machines that have AVX2 */
FL6_G(fl6_g1na, FL6_T2, 1, 0, 1)
FL6_G(fl6_g2na, FL6_T2, 2, 0, 1)
FL6_G(fl6_g1wa, FL6_T2, 1, 1, 1)
FL6_G(fl6_g2wa, FL6_T2, 2, 1, 1)
#endif

/* a pair, or a channel, that holds one value: nothing to code, and the
   history as if it had been so */
static void fl6_still(Fl6 *s, int32_t gi, int32_t c0)
{
  Fl6Group *g = &s->g[gi];
  Fl6Frame *f = &s->fr;
  int64_t X[2] = {0, 0}, Y[2];
  int32_t c, i, j, bs = f->bs;
  for (c = 0; c < g->nc; c++) X[c] = (int64_t)f->s[c0 + c].x[0] << f->s[c0 + c].wasted;
  Y[0] = X[0];
  Y[1] = X[1];
  if (f->nch == 2) {
    if (f->chan == 8) Y[1] = X[0] - X[1];
    else if (f->chan == 9) Y[0] = X[0] + X[1];
    else if (f->chan == 10) {
      int64_t m = X[0] * 2 + (X[1] & 1);
      Y[0] = (m + X[1]) >> 1;
      Y[1] = (m - X[1]) >> 1;
    }
  }
  if (g->at > FL6_LPAD) fl6_front(g);
  for (c = 0; c < g->nc; c++) {
    Fl6Chan *h = &g->c[c];
    for (i = 0; i < FL6_PAD; i++) {
      h->y[i] = i + bs < FL6_PAD ? h->y[i + bs] : (int32_t)Y[c];
      h->y16[i] = i + bs < FL6_PAD ? h->y16[i + bs] : (int16_t)sat16(Y[c]);
    }
    for (j = 0; j < FL6_NL; j++) {
      Fl6Lms *l = &h->l[j];
      const int32_t ln = fl6_ln[j], qw = fl6_lq[j];
      for (i = 0; i < FL6_LPAD; i++) l->v[i] = i + bs < FL6_LPAD ? l->v[i + bs] : 0;
      for (l->pw = 0, i = FL6_LPAD - ln; i < FL6_LPAD; i++) l->pw += (int32_t)l->v[i] * l->v[i];
      l->v[FL6_LPAD] = 0;
      l->p = 0;
      if (bs >= ln) continue;
      l->p = (fl6_lms(l->w, l->v + FL6_LPAD - 1 - ln, ln, 0) + (1 << (qw - 1))) >> qw;
    }
  }
}

/* the prediction of a subframe's sample n */
static inline int64_t fl6_lpc(const int32_t *co, int32_t order, int32_t shift, const int32_t *xp)
{
  int64_t d = 0;
  int32_t i;
  for (i = 0; i < order; i++) d += (int64_t)co[i] * xp[-i];
  return d >> shift;
}

/* channel c, which is another's again: its samples and FLAC's prediction of them */
static void fl6_copy(Fl6Frame *f, int32_t c)
{
  Fl6Sub *u = &f->s[c];
  const Fl6Sub *q = &f->s[u->src];
  int32_t i;
  if (u->type == 0) return;
  for (i = 0; i < f->bs; i++) {
    u->x[i] = (int32_t)((uint32_t)q->x[i] << q->wasted) >> u->wasted;
    if (i >= u->order && u->type > 1) u->fp[i] = (int32_t)fl6_lpc(u->coef, u->order, u->shift, u->x + i - 1);
  }
}

static void fl6_group(Fl6 *s, ArCore *a, int32_t gi, int32_t c0)
{
  if (s->fr.s[c0].dup && (s->g[gi].nc == 1 || (s->fr.s[c0 + 1].dup && s->fr.s[c0 + 1].src != c0))) {
    if (!a->enc) {
      fl6_copy(&s->fr, c0);
      if (s->g[gi].nc == 2) fl6_copy(&s->fr, c0 + 1);
    }
    return;
  }
  int32_t wide = s->fr.ibps > FL6_WD;
  if (s->fr.s[c0].type == 0 && (s->g[gi].nc == 1 || s->fr.s[c0 + 1].type == 0)) {
    fl6_still(s, gi, c0);
    return;
  }
#ifdef FL6_AVX
  if (poa_avx2) {
    if (s->g[gi].nc == 2) (wide ? fl6_g2wa : fl6_g2na)(s, a, gi, c0);
    else (wide ? fl6_g1wa : fl6_g1na)(s, a, gi, c0);
    return;
  }
#endif
  if (s->g[gi].nc == 2) {
    if (wide) fl6_g2w(s, a, gi, c0);
    else fl6_g2n(s, a, gi, c0);
  } else if (wide) fl6_g1w(s, a, gi, c0);
  else fl6_g1n(s, a, gi, c0);
}

/* ---- a frame's parameters ---- */

/* v of n bits: the last one again, or a tree */
static uint32_t fl6_same(Fl6 *s, ArCore *a, uint32_t c, uint32_t v, uint32_t last, int32_t n)
{
  if (fl6_ad(a, &s->pm[c * 256], v == last, 4)) return last;
  if (n > 8) return fl6_raw(a, v, n);
  return fl6_tree(s, a, c, v, n);
}

/* a signed number near 0, its size with the context c (of 64) */
static int32_t fl6_num(Fl6 *s, ArCore *a, uint32_t c, int32_t v)
{
  uint32_t m = (uint32_t)(v < 0 ? -(int64_t)v : v), n;
  int32_t sg;
  n = fl6_tree(s, a, c, (uint32_t)bitlen(m), 5);
  if (!n) return 0;
  if (n > 1) {
    uint32_t lo = 0;
    int32_t k = (int32_t)n - 1, b;
    b = fl6_ad(a, &s->pm[c * 256 + 64 + n], a->enc ? (int32_t)(m >> (k - 1)) & 1 : 0, 5);
    lo = (uint32_t)b << (k - 1);
    if (k > 1) lo |= fl6_raw(a, m & ((1u << (k - 1)) - 1), k - 1);
    m = 1u << k | lo;
  } else m = 1;
  sg = fl6_ad(a, &s->pm[c * 256 + 128 + n], v < 0, 5);
  return sg ? -(int32_t)m : (int32_t)m;
}

static inline int32_t fl6_kind(const Fl6Frame *f, int32_t c)
{
  if (f->nch != 2) return 4 + c;
  if (f->chan == 8) return c ? 2 : 0;
  if (f->chan == 9) return c ? 1 : 2;
  if (f->chan == 10) return c ? 2 : 3;
  return c;
}

/* the partitions: what a partition order would take, near enough, for the
   sums of the sizes u of its parts; the encoder kept the least */
static void fl6_rices(Fl6 *s, ArCore *a, int32_t c)
{
  Fl6Frame *f = &s->fr;
  Fl6Sub *u = &f->s[c];
  int32_t kd = fl6_kind(f, c), bs = f->bs, i, j, n, top, po, k, best = 0;
  uint64_t *restrict sum = s->wk.sum;
  uint64_t bc = ~0ull;
  int64_t r;
  u->meth = (int32_t)fl6_tree(s, a, 100, (uint32_t)u->meth, 2);
  for (top = 0; top < 8 && !(bs >> top & 1) && (bs >> (top + 1)) > u->order;) top++;
  /* sums at the finest order */
  n = bs >> top;
  for (i = 0, j = u->order; i < 1 << top; i++) {
    uint64_t t = 0;
    for (; j < (i + 1) * n; j++) {
      r = (int64_t)u->x[j] - u->fp[j];
      t += (uint64_t)(r < 0 ? -r : r);
    }
    sum[(1 << top) + i] = t;
  }
  for (i = (1 << top) - 1; i > 0; i--) sum[i] = sum[2 * i] + sum[2 * i + 1];
  for (po = 0; po <= min32(top, s->maxpo); po++) {
    uint64_t t = (uint64_t)4 << po;
    for (i = 0; i < 1 << po; i++) {
      uint64_t cnt = (uint64_t)((bs >> po) - (i ? 0 : u->order)), v = sum[(1 << po) + i], b1;
      k = cnt && v * 2 > cnt ? bitlen(fl6_udiv(v * 2, cnt)) - 1 : 0;
      b1 = cnt * (uint64_t)(k + 1) + ((v * 2) >> k) - (cnt >> 1);
      t += b1;
    }
    if (t < bc) {
      bc = t;
      best = po;
    }
  }
  {
    uint32_t cc = 101 + (uint32_t)min32(s->maxpo, 8);
    if (fl6_ad(a, &s->pm[cc * 256], u->po == best, 4)) u->po = best;
    else u->po = (int32_t)fl6_tree(s, a, cc, (uint32_t)u->po, 4);
  }
  if (u->po > s->maxpo) s->maxpo = u->po;
  if (!a->enc && ((bs >> u->po) << u->po != bs || (bs >> u->po) < u->order)) {
    a->bad = 1;
    return;
  }
  n = bs >> u->po;
  for (i = 0; i < 1 << u->po; i++) {
    uint64_t v, cnt = (uint64_t)(n - (i ? 0 : u->order));
    int32_t esc, last = s->lsub[kd][5];
    uint32_t cc;
    if (u->po <= top) v = sum[(1 << u->po) + i];
    else
      for (v = 0, j = i ? i * n : u->order; j < (i + 1) * n; j++) {
        r = (int64_t)u->x[j] - u->fp[j];
        v += (uint64_t)(r < 0 ? -r : r);
      }
    esc = fl6_ad(a, &s->pm[112 * 256 + min32(last >= 32, 1)], u->rice[i] >= 32, 5);
    if (esc) {
      u->rice[i] = (uint8_t)(32 + fl6_tree(s, a, 113, (uint32_t)u->rice[i] & 31, 5));
      s->lsub[kd][5] = u->rice[i];
      continue;
    }
    /* the mean size: the parameter is one of two */
    v = cnt ? fl6_udiv(v * 256, cnt) : 0;
    {
      int32_t l = bitlen(v), fr = l > 5 ? (int32_t)(v >> (l - 6)) & 31 : 0, k0 = l - 8,
              d; /* mean in [2^(k0-1), 2^k0) */
      if (k0 < 0) {
        fr = l < 6 ? 0 : fr >> 1;
        k0 = 0;
        cc = 114;
      } else cc = k0 < 2 ? 115 + (uint32_t)k0 : 117;
      cc = cc * 256 + (uint32_t)fr * 8;
      d = u->rice[i] - k0;
      if (fl6_ad(a, &s->pm[cc], d == 0, 5)) d = 0;
      else if (fl6_ad(a, &s->pm[cc + 1], d == 1, 5)) d = 1;
      else if (fl6_ad(a, &s->pm[cc + 2], d == -1, 5)) d = -1;
      else d = (int32_t)fl6_tree(s, a, 118, (uint32_t)u->rice[i], 5) - k0;
      u->rice[i] = (uint8_t)(k0 + d);
      if (u->rice[i] > 30) {
        u->rice[i] = 0;
        a->bad = 1;
      }
      s->lsub[kd][5] = u->rice[i];
    }
  }
}

static int32_t fl6_sext(uint32_t v, int32_t n) { return (int32_t)(v << (32 - n)) >> (32 - n); }

/* the frame in s->fr coded, or decoded into it. Its nch, ibps and what
   its header says of the size of a sample are the caller's (decoding, the
   header's fields come first and bps() is asked). */
static const uint8_t fl6_ssb[8] = {0, 8, 12, 0, 16, 20, 24, 32};

/* channel c is channel q again */
static int32_t fl6_twin(const Fl6Frame *f, int32_t q, int32_t c)
{
  const Fl6Sub *x = &f->s[q], *y = &f->s[c];
  int32_t i;
  for (i = 0; i < f->bs; i++)
    if ((uint32_t)x->x[i] << x->wasted != (uint32_t)y->x[i] << y->wasted) return 0;
  return 1;
}
/* and its parameters */
static int32_t fl6_alike(const Fl6Frame *f, const Fl6Sub *x, const Fl6Sub *y)
{
  int32_t i;
  if (x->type != y->type || x->wasted != y->wasted || x->prec != y->prec || x->shift != y->shift ||
      x->bps != y->bps)
    return 0;
  if (x->type < 8) return 1;
  if (x->meth != y->meth || x->po != y->po) return 0;
  for (i = 0; i < x->order; i++)
    if (x->coef[i] != y->coef[i]) return 0;
  for (i = 0; i < 1 << x->po; i++)
    if (x->rice[i] != y->rice[i]) return 0;
  (void)f;
  return 1;
}

FL6_IN void poa_fl6_frame(Fl6 *s, ArCore *a, int32_t sbps)
{
  Fl6Frame *f = &s->fr;
  int32_t h[7] = {0}, i, c, bps, enc = a->enc;
  int64_t want;
  if (enc) {
    h[0] = f->blocking;
    h[1] = f->bsc;
    h[2] = f->src;
    h[3] = f->ssc;
    h[4] = f->bsx;
    h[5] = f->srx;
    h[6] = 0;
  }
  i = 0;
  if (enc)
    for (i = 0; i < 6 && h[i] == s->lh[i];) i++;
  if (fl6_ad(a, &s->pm[256], i == 6, 4))
    for (i = 0; i < 6; i++) h[i] = s->lh[i];
  else {
    h[0] = (int32_t)fl6_same(s, a, 2, (uint32_t)h[0], (uint32_t)s->lh[0], 1);
    h[1] = (int32_t)fl6_same(s, a, 3, (uint32_t)h[1], (uint32_t)s->lh[1], 4);
    h[2] = (int32_t)fl6_same(s, a, 4, (uint32_t)h[2], (uint32_t)s->lh[2], 4);
    h[3] = (int32_t)fl6_same(s, a, 5, (uint32_t)h[3], (uint32_t)s->lh[3], 3);
    h[4] = (int32_t)fl6_same(s, a, 6, (uint32_t)h[4], (uint32_t)s->lh[4], 16);
    h[5] = (int32_t)fl6_same(s, a, 7, (uint32_t)h[5], (uint32_t)s->lh[5], 16);
  }
  for (i = 0; i < 6; i++) s->lh[i] = h[i];
  if (!enc) {
    f->blocking = h[0];
    f->bsc = h[1];
    f->src = h[2];
    f->ssc = h[3];
    f->bsx = h[4];
    f->srx = h[5];
    f->bs = h[1] == 0   ? 0
            : h[1] == 1 ? 192
            : h[1] < 6  ? 576 << (h[1] - 2)
            : h[1] < 8  ? h[4] + 1
                        : 256 << (h[1] - 8);
    if (f->bs < 1 || h[2] == 15 || h[3] == 3) {
      a->bad = 1;
      return;
    }
  }
  want = !s->havelast ? 0 : f->blocking ? s->lastnum + s->lastbs : s->lastnum + 1;
  if (fl6_ad(a, &s->pm[8 * 256 + f->blocking], f->num == want, 4)) f->num = want;
  else {
    uint32_t hi = fl6_raw(a, (uint32_t)(f->num >> 18), 18), lo = fl6_raw(a, (uint32_t)f->num & 0x3FFFF, 18);
    f->num = (int64_t)hi << 18 | lo;
  }
  s->lastnum = f->num;
  s->lastbs = f->bs;
  s->havelast = 1;
  f->chan = (int32_t)fl6_tree(s, a, 10 + (uint32_t)s->lh[6], (uint32_t)f->chan, 4);
  if (f->chan > 10) {
    a->bad = 1;
    return;
  }
  s->lh[6] = f->chan;
  f->nch = f->chan < 8 ? f->chan + 1 : 2;
  f->ibps = bps = f->ssc ? fl6_ssb[f->ssc] : sbps;
  if (f->nch != s->nchan || bps < 4 || bps > 24) {
    a->bad = 1;
    return;
  }
  for (c = 0; c < f->nch; c++) {
    Fl6Sub *u = &f->s[c];
    int32_t kd = fl6_kind(f, c), *l = s->lsub[kd],
            b = bps + ((f->chan == 8 && c == 1) || (f->chan == 9 && c == 0) || (f->chan == 10 && c == 1));
    u->dup = 0;
    if (c && f->chan < 8) {
      int32_t v = 0;
      if (enc) {
        for (v = c - 1; v >= 0 && !fl6_twin(f, v, c);) v--;
        v = v < 0 ? 0 : (v + 1) * 2 + fl6_alike(f, &f->s[v], u);
      }
      /* as in the last frame, or anew */
      if (fl6_ad(a, &s->pm[120 * 256 + (s->ld[c] > 0)], v == s->ld[c], 4)) v = s->ld[c];
      else v = (int32_t)fl6_tree(s, a, 121, (uint32_t)v, 4);
      if (v == 1 || (v >> 1) > c) {
        a->bad = 1;
        return;
      }
      s->ld[c] = v;
      if (v) {
        u->dup = 1 + (v & 1);
        u->src = (v >> 1) - 1;
      }
      if (u->dup == 2) {
        const Fl6Sub *q = &f->s[u->src];
        if (!enc) {
          u->type = q->type;
          u->wasted = q->wasted;
          u->order = q->order;
          u->prec = q->prec;
          u->shift = q->shift;
          u->bps = q->bps;
          for (i = 0; i < 32; i++) u->coef[i] = q->coef[i];
          if (u->type == 0)
            for (i = 0; i < f->bs; i++) u->x[i] = q->x[i];
        }
        continue;
      }
    }
    u->type = (int32_t)fl6_tree(s, a,
                                21 + (uint32_t)(l[0] < 2    ? l[0]
                                                : l[0] < 32 ? 2
                                                : l[0] < 40 ? 3
                                                            : 4),
                                (uint32_t)u->type, 6);
    u->wasted = (int32_t)fl6_same(s, a, 27, (uint32_t)u->wasted, (uint32_t)l[1], 5);
    l[0] = u->type;
    l[1] = u->wasted;
    u->bps = b - u->wasted;
    if (u->bps < 1 || (u->type > 1 && u->type < 8) || (u->type > 12 && u->type < 32)) {
      a->bad = 1;
      return;
    }
    u->order = u->type == 1 ? f->bs : u->type >= 32 ? u->type - 31 : u->type >= 8 ? u->type - 8 : 0;
    if (u->order > f->bs) {
      a->bad = 1;
      return;
    }
    if (u->type == 0) {
      int32_t v = (int32_t)((uint32_t)u->x[0] & (uint32_t)((1ull << u->bps) - 1));
      if (fl6_ad(a, &s->pm[28 * 256], v == 0, 4)) v = 0;
      else {
        const uint32_t hi = fl6_raw(a, (uint32_t)v >> 12, u->bps > 12 ? u->bps - 12 : 0);
        v = (int32_t)(hi << 12 | fl6_raw(a, (uint32_t)v & 4095, 12));
      }
      v = fl6_sext((uint32_t)v, u->bps);
      for (i = 0; i < f->bs; i++) u->x[i] = v;
    } else if (u->type >= 32) {
      int32_t lim, z;
      u->prec = (int32_t)fl6_same(s, a, 29, (uint32_t)u->prec, (uint32_t)l[2], 4); /* less one */
      l[2] = u->prec;
      u->shift = (int32_t)fl6_tree(s, a, 32 + (uint32_t)l[3], (uint32_t)u->shift, 5);
      l[3] = u->shift;
      lim = 1 << u->prec;
      for (i = 0; i < u->order; i++) {
        /* against the last of its kind, at this scale */
        int32_t p = 0;
        z = u->shift - l[4];
        if (i < l[6]) p = z >= 0 ? s->lco[kd][i] << min32(z, 15) : s->lco[kd][i] >> min32(-z, 31);
        p = p >= lim ? lim - 1 : p < -lim ? -lim : p;
        u->coef[i] = p + fl6_num(s, a, 64 + (uint32_t)min32(i, 31), u->coef[i] - p);
        if (u->coef[i] >= lim || u->coef[i] < -lim) {
          a->bad = 1;
          return;
        }
      }
      l[4] = u->shift;
      l[6] = u->order;
      for (i = 0; i < u->order; i++) s->lco[kd][i] = u->coef[i];
    } else if (u->type >= 8) {
      static const int8_t fx[5][4] = {{0}, {1}, {2, -1}, {3, -3, 1}, {4, -6, 4, -1}};
      for (i = 0; i < u->order; i++) u->coef[i] = fx[u->order][i];
      u->shift = 0;
    }
  }
}

/* the rest of it (between the two, the buffer for repeats may grow) */
FL6_IN void poa_fl6_samples(Fl6 *s, ArCore *a)
{
  Fl6Frame *f = &s->fr;
  int32_t c, g, c0;
  for (g = 0, c0 = 0; g < s->ngroup; c0 += s->g[g++].nc) fl6_group(s, a, g, c0);
  if (a->bad) return;
  for (c = 0; c < f->nch; c++) {
    if (f->s[c].type < 8) continue;
    if (f->s[c].dup < 2) fl6_rices(s, a, c);
    else if (!a->enc) {
      Fl6Sub *u = &f->s[c];
      const Fl6Sub *q = &f->s[u->src];
      u->meth = q->meth;
      u->po = q->po;
      for (g = 0; g < 1 << q->po; g++) u->rice[g] = q->rice[g];
    }
  }
}

/* ---- a frame's bytes, read and written ---- */

static uint8_t fl6_c8[256];
static uint16_t fl6_c16[4][256];
static void fl6_crctab(void)
{
  int32_t i, j;
  for (i = 0; i < 256; i++) {
    uint32_t c = (uint32_t)i, d = (uint32_t)i << 8;
    for (j = 0; j < 8; j++) {
      c = c & 128 ? (c << 1 ^ 7) & 255 : c << 1;
      d = d & 32768 ? (d << 1 ^ 0x8005) & 65535 : d << 1;
    }
    fl6_c8[i] = (uint8_t)c;
    fl6_c16[0][i] = (uint16_t)d;
  }
  for (j = 1; j < 4; j++)
    for (i = 0; i < 256; i++)
      fl6_c16[j][i] = (uint16_t)(fl6_c16[j - 1][i] << 8 ^ fl6_c16[0][fl6_c16[j - 1][i] >> 8]);
}
/* the tables, and what the machine has: once, at the program's start */
FL6_IN void poa_fl6_once(void)
{
  int32_t i;
  fl6_tab();
  poa_cpu();
  fl6_crctab();
  for (i = 0; i < 256; i++) fl6_rt[i] = (uint16_t)(655360 / (10 * i + 16));
}
static uint32_t fl6_crc8(const uint8_t *p, intptr_t n)
{
  uint32_t c = 0;
  while (n--) c = fl6_c8[c ^ *p++];
  return c;
}
static uint32_t fl6_crc16(const uint8_t *p, intptr_t n)
{
  uint32_t c = 0;
  for (; n >= 4; n -= 4, p += 4)
    c = fl6_c16[3][c >> 8 ^ p[0]] ^ fl6_c16[2][(c & 255) ^ p[1]] ^ fl6_c16[1][p[2]] ^ fl6_c16[0][p[3]];
  while (n--) c = (c << 8 & 0xFF00) ^ fl6_c16[0][c >> 8 ^ *p++];
  return c;
}

typedef struct {
  const uint8_t *p;
  int64_t pos, len;
  int32_t bad;
} Fl6Rd; /* in bits */
/* the 57 bits or more from here, on top */
static inline uint64_t fl6_peek(const Fl6Rd *b)
{
  intptr_t at = (intptr_t)(b->pos >> 3), n = (intptr_t)(b->len >> 3), i;
  uint64_t v = 0;
  if (at + 8 <= n) {
    __builtin_memcpy(&v, b->p + at, 8);
    v = __builtin_bswap64(v);
  } else
    for (i = 0; i < 8; i++) v = v << 8 | (at + i < n ? b->p[at + i] : 0);
  return v << (b->pos & 7);
}
static inline uint32_t fl6_get(Fl6Rd *b, int32_t n) /* n <= 32 */
{
  uint64_t v;
  if (!n) return 0;
  v = fl6_peek(b) >> (64 - n);
  b->pos += n;
  if (b->pos > b->len) {
    b->bad = 1;
    b->pos = b->len;
  }
  return (uint32_t)v;
}
static inline int32_t fl6_gets(Fl6Rd *b, int32_t n)
{ return n ? (int32_t)(fl6_get(b, n) << (32 - n)) >> (32 - n) : 0; }

/* a subframe's residuals to its samples, and FLAC's prediction of each; 0: one its channel could not hold */
static inline __attribute__((always_inline)) int32_t fl6_undo(Fl6Sub *u, int32_t bs, int32_t order, int64_t lim)
{
  int32_t *x = u->x, *fp = u->fp, i;
  const int32_t shift = u->shift;
  for (i = order; i < bs; i++) {
    int64_t p = 0, v;
    int32_t j;
#ifndef __clang__ /* which does it by itself */
#pragma GCC unroll 12
#endif
    for (j = order; j > 0; j--) p += (int64_t)u->coef[j - 1] * x[i - j]; /* the newest last: the next waits for it */
    p >>= shift;
    if (p >= 1 << 30 || p < -(1 << 30)) return 0;
    v = p + x[i];
    if (v >= lim || v < -lim) return 0;
    x[i] = (int32_t)v;
    fp[i] = (int32_t)p;
  }
  return 1;
}

static int32_t fl6_rdsub(Fl6Rd *b, Fl6Sub *u, int32_t bs, int32_t bps)
{
  static const int8_t fx[5][4] = {{0}, {1}, {2, -1}, {3, -3, 1}, {4, -6, 4, -1}};
  int32_t i, j, n, pb, cnt, order, *x = u->x;
  int64_t lim;
  if (fl6_get(b, 1)) return 0;
  u->type = (int32_t)fl6_get(b, 6);
  u->wasted = 0;
  u->order = 0;
  u->shift = 0;
  u->prec = 0;
  u->meth = 0;
  u->po = 0;
  if (fl6_get(b, 1)) {
    do
      if (++u->wasted >= bps) return 0;
    while (!fl6_get(b, 1));
  }
  u->bps = bps -= u->wasted;
  if (bps < 1) return 0;
  lim = (int64_t)1 << (bps - 1);
  if (u->type == 0) {
    int32_t v = fl6_gets(b, bps);
    for (i = 0; i < bs; i++) x[i] = v;
    return !b->bad;
  }
  if (u->type == 1) {
    u->order = bs;
    for (i = 0; i < bs; i++) x[i] = fl6_gets(b, bps);
    return !b->bad;
  }
  if (u->type >= 8 && u->type <= 12) {
    u->order = u->type - 8;
    if (u->order > bs) return 0;
    for (i = 0; i < u->order; i++) {
      x[i] = fl6_gets(b, bps);
      u->coef[i] = fx[u->order][i];
    }
  } else if (u->type >= 32) {
    u->order = u->type - 31;
    if (u->order > bs) return 0;
    for (i = 0; i < u->order; i++) x[i] = fl6_gets(b, bps);
    u->prec = (int32_t)fl6_get(b, 4);
    u->shift = (int32_t)fl6_get(b, 5);
    if (u->prec == 15 || u->shift > 15) return 0;
    for (i = 0; i < u->order; i++) u->coef[i] = fl6_gets(b, u->prec + 1);
  } else return 0;
  order = u->order;
  u->meth = (int32_t)fl6_get(b, 2);
  if (u->meth > 1) return 0;
  pb = 4 + u->meth;
  u->po = (int32_t)fl6_get(b, 4);
  cnt = bs >> u->po;
  if (cnt << u->po != bs || cnt < order) return 0;
  for (i = 0, n = order; i < 1 << u->po; i++) {
    int32_t k = (int32_t)fl6_get(b, pb), to = (i + 1) * cnt;
    if (k == (1 << pb) - 1) {
      k = (int32_t)fl6_get(b, 5);
      u->rice[i] = (uint8_t)(32 + k);
      for (; n < to; n++) x[n] = fl6_gets(b, k);
    } else {
      u->rice[i] = (uint8_t)k;
      for (; n < to; n++) {
        uint64_t v = fl6_peek(b);
        uint32_t q = 0, r;
        int32_t z;
        while (!(v >> 32)) { /* a long run of zeros */
          q += 32;
          b->pos += 32;
          if (b->pos >= b->len || q > 1u << 26) return 0;
          v = fl6_peek(b);
        }
        z = __builtin_clzll(v);
        b->pos += z + 1;
        q += (uint32_t)z;
        if (b->pos > b->len || (k && (uint64_t)q << k >> 31)) return 0;
        r = q << k;
        if (z + 1 + k <= 57) {
          if (k) r |= (uint32_t)(v << (z + 1) >> (64 - k));
          b->pos += k;
          if (b->pos > b->len) return 0;
        } else r |= fl6_get(b, k);
        x[n] = (int32_t)(r >> 1 ^ (0u - (r & 1)));
      }
    }
    if (b->bad) return 0;
  }
  /* the samples; one its channel could not hold is not for this model */
  for (i = 0; i < order; i++)
    if (x[i] >= lim || x[i] < -lim) return 0;
  (void)j;
  switch (order) { /* the usual ones, each its own loop */
#define FL6_UN(n)                                                                                            \
  case n: return fl6_undo(u, bs, n, lim);
    FL6_UN(2) FL6_UN(4) FL6_UN(6) FL6_UN(7) FL6_UN(8) FL6_UN(9) FL6_UN(10) FL6_UN(11) FL6_UN(12)
#undef FL6_UN
  }
  return fl6_undo(u, bs, order, lim);
}

/* the frame at p, of n bytes at most, into s->fr: its size, or 0 when it is
   not one this model codes */
FL6_IN intptr_t poa_fl6_read(Fl6 *s, const uint8_t *p, intptr_t n, int32_t sbps)
{
  Fl6Frame *f = &s->fr;
  Fl6Rd b = {p, 16, (int64_t)n * 8, 0};
  int32_t i, m, c, bps;
  uint32_t v;
  intptr_t e;
  if (n < 6 || p[0] != 0xFF || (p[1] & 0xFE) != 0xF8) return 0;
  f->blocking = p[1] & 1;
  f->bsc = (int32_t)fl6_get(&b, 4);
  f->src = (int32_t)fl6_get(&b, 4);
  f->chan = (int32_t)fl6_get(&b, 4);
  f->ssc = (int32_t)fl6_get(&b, 3);
  if (!f->bsc || f->src == 15 || f->chan > 10 || f->ssc == 3 || fl6_get(&b, 1)) return 0;
  v = fl6_get(&b, 8);
  if (v < 128) f->num = v;
  else {
    int32_t want;
    if (v < 0xC0 || v == 0xFF) return 0;
    for (m = 1; v >> (6 - m) & 1; m++);
    f->num = m > 5 ? 0 : v & ((1u << (6 - m)) - 1);
    for (i = 0; i < m; i++) {
      v = fl6_get(&b, 8);
      if ((v & 0xC0) != 0x80) return 0;
      f->num = f->num << 6 | (v & 63);
    }
    want = f->num < 128                ? 0
           : f->num < 2048             ? 1
           : f->num < 65536            ? 2
           : f->num < 1 << 21          ? 3
           : f->num < 1 << 26          ? 4
           : f->num < (int64_t)1 << 31 ? 5
                                       : 6;
    if (want != m) return 0;
  }
  f->bsx = f->srx = 0;
  if (f->bsc == 6) f->bsx = (int32_t)fl6_get(&b, 8);
  else if (f->bsc == 7) f->bsx = (int32_t)fl6_get(&b, 16);
  f->bs = f->bsc == 1  ? 192
          : f->bsc < 6 ? 576 << (f->bsc - 2)
          : f->bsc < 8 ? f->bsx + 1
                       : 256 << (f->bsc - 8);
  if (f->src == 12) f->srx = (int32_t)fl6_get(&b, 8);
  else if (f->src > 12) f->srx = (int32_t)fl6_get(&b, 16);
  e = (intptr_t)(b.pos >> 3);
  if (b.bad || fl6_get(&b, 8) != fl6_crc8(p, e)) return 0;
  f->nch = f->chan < 8 ? f->chan + 1 : 2;
  f->ibps = bps = f->ssc ? fl6_ssb[f->ssc] : sbps;
  if (f->nch != s->nchan || bps < 4 || bps > 24) return 0;
  for (c = 0; c < f->nch; c++)
    if (!fl6_rdsub(&b, &f->s[c], f->bs,
                   bps + ((f->chan == 8 && c == 1) || (f->chan == 9 && c == 0) || (f->chan == 10 && c == 1))))
      return 0;
  if (fl6_get(&b, (int32_t)(-b.pos & 7))) return 0;
  e = (intptr_t)(b.pos >> 3);
  if (fl6_get(&b, 16) != fl6_crc16(p, e) || b.bad) return 0;
  return e + 2;
}

/* the length of the FLAC frame at p, of n bytes at most (its CRCs right; depth: what STREAMINFO says), when it
   is a plain one: no other than poaflac.pas would say, which looks at the rest. 0: not one, or let it look */
FL6_IN intptr_t poa_fl6_span(const uint8_t *p, intptr_t n, int32_t depth)
{
  Fl6Rd b = {p, 16, (int64_t)n * 8, 0};
  int32_t bsc, src, chan, ssc, bs, nch, bps, c, i, m;
  uint32_t v;
  intptr_t e;
  if (n < 6 || p[0] != 0xFF || (p[1] & 0xFE) != 0xF8) return 0;
  bsc = (int32_t)fl6_get(&b, 4);
  src = (int32_t)fl6_get(&b, 4);
  chan = (int32_t)fl6_get(&b, 4);
  ssc = (int32_t)fl6_get(&b, 3);
  if (!bsc || src == 15 || chan > 10 || ssc == 3 || fl6_get(&b, 1)) return 0;
  v = fl6_get(&b, 8);
  if (v >= 128) {
    static const int64_t least[6] = {128, 2048, 65536, 1 << 21, 1 << 26, (int64_t)1 << 31};
    int64_t num;
    if (v < 0xC0 || v == 0xFF) return 0;
    for (m = 1; v >> (6 - m) & 1; m++);
    num = m > 5 ? 0 : v & ((1u << (6 - m)) - 1);
    for (i = 0; i < m; i++) {
      v = fl6_get(&b, 8);
      if ((v & 0xC0) != 0x80) return 0;
      num = num << 6 | (v & 63);
    }
    if (num < least[m - 1]) return 0;
  }
  bs = bsc == 1 ? 192 : bsc < 6 ? 576 << (bsc - 2) : bsc == 6 ? (int32_t)fl6_get(&b, 8) + 1
     : bsc == 7 ? (int32_t)fl6_get(&b, 16) + 1 : 256 << (bsc - 8);
  if (src > 11) (void)fl6_get(&b, src == 12 ? 8 : 16);
  e = (intptr_t)(b.pos >> 3);
  if (b.bad || fl6_get(&b, 8) != fl6_crc8(p, e)) return 0;
  nch = chan < 8 ? chan + 1 : 2;
  bps = ssc ? fl6_ssb[ssc] : depth;
  if (bps < 4 || bps > 24) return 0;
  for (c = 0; c < nch; c++) {
    int32_t d = bps + ((chan == 8 && c == 1) || (chan == 9 && c == 0) || (chan == 10 && c == 1)), type, order, pb,
            po, cnt;
    if (fl6_get(&b, 1)) return 0;
    type = (int32_t)fl6_get(&b, 6);
    if (fl6_get(&b, 1)) {
      do
        if (--d < 1) return 0;
      while (!fl6_get(&b, 1));
    }
    if (type < 2) {
      b.pos += type ? (int64_t)d * bs : d;
      if (b.pos > b.len) return 0;
      continue;
    }
    if (type >= 8 && type <= 12) order = type - 8;
    else if (type >= 32) order = type - 31;
    else return 0;
    if (order > bs) return 0;
    b.pos += (int64_t)d * order;
    if (b.pos > b.len) return 0;
    if (type >= 32) {
      int32_t prec = (int32_t)fl6_get(&b, 4);
      if (prec == 15) return 0;
      b.pos += 5 + (prec + 1) * order;
      if (b.pos > b.len) return 0;
    }
    pb = 4 + (int32_t)fl6_get(&b, 2);
    if (pb > 5) return 0;
    po = (int32_t)fl6_get(&b, 4);
    cnt = bs >> po;
    if (cnt << po != bs || cnt < order) return 0;
    for (i = 0; i < 1 << po; i++) {
      int32_t k = (int32_t)fl6_get(&b, pb), left = i ? cnt : cnt - order;
      if (b.bad) return 0;
      if (k == (1 << pb) - 1) {
        b.pos += (int64_t)fl6_get(&b, 5) * left;
        if (b.pos > b.len) return 0;
        continue;
      }
      while (left > 0) { /* the codes that are whole in 57 bits at a time */
        uint64_t w = fl6_peek(&b);
        int32_t z, at = 0;
        for (; left > 0 && w; left--) {
          z = __builtin_clzll(w) + 1 + k;
          if (at && at + z > 57) break;
          at += z;
          if (at > 57) { /* the first, a long one: its zeros are what counts */
            left--;
            break;
          }
          w = w << (z - k) << k;
        }
        b.pos += at ? at : 57; /* a run of zeros goes on */
        if (b.pos > b.len) return 0;
      }
    }
  }
  if (b.bad || fl6_get(&b, (int32_t)(-b.pos & 7))) return 0;
  e = (intptr_t)(b.pos >> 3);
  if (fl6_get(&b, 16) != fl6_crc16(p, e) || b.bad) return 0;
  return e + 2;
}

typedef struct {
  uint8_t *p;
  intptr_t at, len;
  uint64_t v;
  int32_t n, bad;
} Fl6Wr;
/* n <= 32 bits */
static inline void fl6_put(Fl6Wr *b, uint32_t v, int32_t n)
{
  b->v = b->v << n | (n < 32 ? v & ((1u << n) - 1) : v);
  b->n += n;
  if (b->n >= 32) {
    uint32_t w;
    b->n -= 32;
    w = __builtin_bswap32((uint32_t)(b->v >> b->n));
    if (b->at + 4 > b->len) {
      b->bad = 1;
      b->at = 0;
      if (b->len < 4) return;
    }
    __builtin_memcpy(b->p + b->at, &w, 4);
    b->at += 4;
  }
}
static void fl6_flush(Fl6Wr *b)
{
  if (b->n & 7) fl6_put(b, 0, 8 - (b->n & 7));
  while (b->n) {
    b->n -= 8;
    if (b->at >= b->len) {
      b->bad = 1;
      b->n = 0;
      return;
    }
    b->p[b->at++] = (uint8_t)(b->v >> b->n);
  }
}

static int32_t fl6_fits(int32_t v, int32_t n)
{ return n >= 32 || (v < (int32_t)(1u << (n - 1)) && v >= -(int32_t)(1u << (n - 1))); }

/* s->fr as bytes: their count, or 0 */
FL6_IN intptr_t poa_fl6_write(Fl6 *s, uint8_t *p, intptr_t cap)
{
  Fl6Frame *f = &s->fr;
  Fl6Wr b = {p, 0, cap, 0, 0, 0};
  int32_t i, m, c, n;
  if (cap < 8) return 0;
  fl6_put(&b, 0xFFF8u | (uint32_t)f->blocking, 16);
  fl6_put(&b, (uint32_t)(f->bsc << 12 | f->src << 8 | f->chan << 4 | f->ssc << 1), 16);
  if (f->num < 128) fl6_put(&b, (uint32_t)f->num, 8);
  else {
    m = f->num < 2048               ? 1
        : f->num < 65536            ? 2
        : f->num < 1 << 21          ? 3
        : f->num < 1 << 26          ? 4
        : f->num < (int64_t)1 << 31 ? 5
                                    : 6;
    fl6_put(&b, (0xFF00u >> (m + 1) & 255) | (m > 5 ? 0 : (uint32_t)(f->num >> (6 * m))), 8);
    for (i = m - 1; i >= 0; i--) fl6_put(&b, 128 | ((uint32_t)(f->num >> (6 * i)) & 63), 8);
  }
  if (f->bsc == 6) {
    if (f->bsx > 255) return 0;
    fl6_put(&b, (uint32_t)f->bsx, 8);
  } else if (f->bsc == 7) fl6_put(&b, (uint32_t)f->bsx, 16);
  if (f->src == 12) {
    if (f->srx > 255) return 0;
    fl6_put(&b, (uint32_t)f->srx, 8);
  } else if (f->src > 12) fl6_put(&b, (uint32_t)f->srx, 16);
  /* the header's sum: its bytes, whole, are in b or before */
  {
    uint32_t k = fl6_crc8(p, b.at);
    for (i = b.n - 8; i >= 0; i -= 8) k = fl6_c8[k ^ ((b.v >> i) & 255)];
    fl6_put(&b, k, 8);
  }
  for (c = 0; c < f->nch; c++) {
    const Fl6Sub *u = &f->s[c];
    int32_t pb = 4 + u->meth, cnt = f->bs >> u->po;
    fl6_put(&b, (uint32_t)u->type << 1 | (u->wasted > 0), 8);
    if (u->wasted) fl6_put(&b, 1, u->wasted);
    if (u->type == 0) {
      fl6_put(&b, (uint32_t)u->x[0], u->bps);
      continue;
    }
    for (i = 0; i < u->order; i++) {
      if (!fl6_fits(u->x[i], u->bps)) return 0;
      fl6_put(&b, (uint32_t)u->x[i], u->bps);
    }
    if (u->type == 1) continue;
    if (u->type >= 32) {
      fl6_put(&b, (uint32_t)(u->prec << 5 | u->shift), 9);
      for (i = 0; i < u->order; i++) fl6_put(&b, (uint32_t)u->coef[i], u->prec + 1);
    }
    if (u->meth > 1) return 0;
    fl6_put(&b, (uint32_t)(u->meth << 4 | u->po), 6);
    for (i = 0, n = u->order; i < 1 << u->po; i++) {
      int32_t k = u->rice[i], to = (i + 1) * cnt;
      if (k >= 32) {
        k -= 32;
        fl6_put(&b, (1u << pb) - 1, pb);
        fl6_put(&b, (uint32_t)k, 5);
        for (; n < to; n++) {
          int32_t r = u->x[n] - u->fp[n];
          if (k ? !fl6_fits(r, k) : r != 0) return 0;
          fl6_put(&b, (uint32_t)r, k);
        }
        continue;
      }
      if (k >= (1 << pb) - 1) return 0;
      fl6_put(&b, (uint32_t)k, pb);
      for (; n < to; n++) {
        int32_t r = u->x[n] - u->fp[n];
        uint32_t z = (uint32_t)r << 1 ^ (uint32_t)(r >> 31), q = z >> k;
        if (q + 1 + (uint32_t)k <= 32) fl6_put(&b, 1u << k | (z & ((1u << k) - 1)), (int32_t)q + 1 + k);
        else {
          if ((intptr_t)(q >> 3) > cap - b.at) return 0;
          for (; q >= 32; q -= 32) fl6_put(&b, 0, 32);
          fl6_put(&b, 1, (int32_t)q + 1);
          fl6_put(&b, z, k);
        }
      }
    }
    if (b.bad) return 0;
  }
  fl6_flush(&b);
  if (b.bad) return 0;
  fl6_put(&b, fl6_crc16(p, b.at), 16);
  fl6_flush(&b);
  return b.bad ? 0 : b.at;
}

/* how many in 256 of the residuals of the frame read are zero, the
   channels that do not move aside (0 if none moves) */
FL6_IN int32_t poa_fl6_zeros(const Fl6 *s)
{
  const Fl6Frame *f = &s->fr;
  int64_t z = 0, n = 0;
  int32_t c, i;
  for (c = 0; c < f->nch; c++) {
    const Fl6Sub *u = &f->s[c];
    int32_t y = 0, m = 0;
    if (u->type < 8) {
      if (u->type == 1) n += f->bs;
      continue;
    }
    for (i = u->order; i < f->bs; i++) {
      y += u->x[i] == u->fp[i];
      m |= u->x[i] ^ u->x[0];
    }
    if (m) {
      z += y;
      n += f->bs - u->order;
    }
  }
  return n ? (int32_t)fl6_sdiv(z * 256, n) : 0;
}

/* log2 of v > 0, in 1/256 */
static int32_t fl6_l2(uint64_t v)
{
  int32_t n = 63 - __builtin_clzll(v), f = (int32_t)((n > 16 ? v >> (n - 16) : v << (16 - n)) & 65535);
  return n * 256 + ((f + (int32_t)((int64_t)f * (65536 - f) * 22 >> 22)) >> 8);
}
/* 1: the residuals of the frame read take few values for their size (a
   square wave, clicks in silence), which the older model learns whole. h:
   FL6_FEW numbers, any. The encoder's choice alone. */
#define FL6_FEW 8192
#define FL6_FR 60 /* in 100: near even the estimate is not to be trusted */
FL6_IN int32_t poa_fl6_few(const Fl6 *s, uint16_t *h)
{
  const Fl6Frame *f = &s->fr;
  int64_t old = 0, now = 0;
  int32_t c, i;
  for (c = 0; c < f->nch; c++) {
    const Fl6Sub *u = &f->s[c];
    const int32_t at = u->type >= 8 ? u->order : 0, n = f->bs - at;
    uint64_t sum = 0;
    int64_t e = 0;
    int32_t d = 0;
    if (!u->type || n < 64) continue;
    for (i = 0; i < FL6_FEW; i++) h[i] = 0;
    for (i = at; i < f->bs; i++) {
      const int32_t r = u->type >= 8 ? u->x[i] - u->fp[i] : u->x[i];
      uint16_t *q = h + ((uint32_t)r * 2654435761u >> 19);
      sum += (uint64_t)(r < 0 ? -(int64_t)r : r);
      if (!*q) d++;
      if (*q < 65535) ++*q;
    }
    now += (int64_t)n * (fl6_l2(fl6_udiv(sum * 16, (uint32_t)n) + 4) - 4 * 256 + 624);
    if (d * 8 > n) {
      old += (int64_t)n * 32 * 256;
      continue;
    }
    for (i = 0; i < FL6_FEW; i++)
      if (h[i]) e += (int64_t)h[i] * fl6_l2(h[i]);
    old += (int64_t)n * fl6_l2((uint32_t)n) - e + (int64_t)d * (u->bps + 2) * 128;
  }
  return old * 100 < now * FL6_FR;
}

/* the number of the frame before, for the reader that codes the others */
FL6_IN void poa_fl6_last(const Fl6 *s, int64_t *num, int32_t *bs)
{
  *num = s->lastnum;
  *bs = s->lastbs;
}
FL6_IN void poa_fl6_setlast(Fl6 *s, int64_t num, int32_t bs)
{
  s->lastnum = num;
  s->lastbs = bs;
  s->havelast = bs >= 0; /* -1: no frame before */
}
FL6_IN int64_t poa_fl6_most(const Fl6 *s) { return (int64_t)s->fr.bs * s->fr.nch * 5 + 4096; }
/* the most it takes coded: a sample, a sign, 61 steps and a bit of under
   11.5 bits each and 31 even ones; a partition (no more
   than samples), 11 decisions; and the parameters */
FL6_IN int64_t poa_fl6_room(const Fl6 *s)
{ return (int64_t)s->fr.nch * ((int64_t)s->fr.bs * 112 + 4096) + 4096; }

#ifdef FL6_POP
#pragma GCC pop_options
#endif
