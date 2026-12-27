/* The models' bit in C (poacm.pas declares it): the Vorbis model's
   (poavbmodel.pas, TVbModel.CodeBit; and CodeDigits whole), the FLAC, Theora and Speex models'
   (the same in the three) and the Opus model's; and format 4's FLAC
   residual filters (poaflpred.pas). The same integer
   arithmetic as the Pascal, step for step, so the same bits on every
   platform (the Pascal stays: the tests' statistics run it); FreePascal
   makes slow code of these loops (Vorbis: 30% of the time). No library
   and no runtime: built by pas/build_c.sh as PJA's C is. */
#include <stddef.h>
#include <stdint.h>

#define VB_IN 12
#define VB_NIN (VB_IN + 2)

typedef struct {
  /* set once */
  uint32_t *tab[VB_IN];
  intptr_t mask;
  const int32_t *rate;        /* RateTab[256] */
  const int16_t *stretch;     /* StretchTab[4096] */
  const int16_t *squash;      /* SquashTab[-2047..2047], pointer at -2047 */
  int32_t *w1, *w2, *w3;      /* the three mixers' weights, NIn = 14 */
  int32_t *wf;                /* [64][4] */
  uint16_t *apm1, *apm2, *apm3;
  int32_t limit, apmMode, mixRate, mix2Rate;
  /* per symbol */
  intptr_t base[VB_IN];
  int32_t priorSt;
  /* between predict and update */
  uint32_t *sp[VB_IN];
  int32_t st[VB_NIN];
  int32_t *w, *x2, *x3, *wl;
  int32_t s1, s2, s3, p1, p2, p3, pr;
  intptr_t i1, i2, i3;
} VbCore;

static inline int32_t sqz(const VbCore *c, int32_t d) { return c->squash[d + 2047]; }

static inline int32_t apm_refine(const VbCore *c, const uint16_t *t, int32_t pr, int32_t ctx, intptr_t *idx)
{
  int32_t s = c->stretch[pr] + 2048, lo = s >> 7, w = s & 127, r;
  intptr_t i = (intptr_t)ctx * 33 + lo;
  r = ((int32_t)t[i] * (128 - w) + (int32_t)t[i + 1] * w) >> 11;
  if (w >= 64) i++;
  *idx = i;
  if (r < 1) r = 1;
  if (r > 4095) r = 4095;
  return r;
}

static inline void apm_update(uint16_t *t, intptr_t i, int32_t bit)
{
  int32_t g = (bit << 16) + (bit << 5) - bit - bit;
  t[i] = (uint16_t)(t[i] + (g - (int32_t)t[i]) / 64);
}

/* the probability of a 1 in 12 bits (the coder gets it times 16) */
int32_t poa_vb_predict(VbCore *c, int32_t node, int32_t sel, int32_t sel2, int32_t sel3)
{
  int64_t d1 = 0, d2 = 0, d3 = 0;
  int32_t i, q, fs, pa, pa2, pa3;
  int32_t *w = c->w1 + (intptr_t)sel * VB_NIN;
  int32_t *x2 = c->w2 + (intptr_t)(sel2 & 1023) * VB_NIN;
  int32_t *x3 = c->w3 + (intptr_t)(sel3 & 1023) * VB_NIN;
  int32_t *wl;
  for (i = 0; i < VB_IN; i++) {
    uint32_t *p = c->tab[i] + ((c->base[i] + node) & c->mask);
    c->sp[i] = p;
    q = c->stretch[(*p & 0xFFFF) >> 4];
    c->st[i] = q;
  }
  c->st[VB_IN] = c->priorSt;
  c->st[VB_IN + 1] = 256;
  for (i = 0; i < VB_NIN; i++) {
    q = c->st[i];
    d1 += (int64_t)q * w[i];
    d2 += (int64_t)q * x2[i];
    d3 += (int64_t)q * x3[i];
  }
  c->s1 = (int32_t)(d1 >> 16); if (c->s1 > 2047) c->s1 = 2047; if (c->s1 < -2047) c->s1 = -2047;
  c->s2 = (int32_t)(d2 >> 16); if (c->s2 > 2047) c->s2 = 2047; if (c->s2 < -2047) c->s2 = -2047;
  c->s3 = (int32_t)(d3 >> 16); if (c->s3 > 2047) c->s3 = 2047; if (c->s3 < -2047) c->s3 = -2047;
  c->p1 = sqz(c, c->s1); c->p2 = sqz(c, c->s2); c->p3 = sqz(c, c->s3);
  wl = c->wf + (intptr_t)((sel >> 4) & 63) * 4;
  fs = (int32_t)(((int64_t)c->s1 * wl[0] + (int64_t)c->s2 * wl[1] + (int64_t)c->s3 * wl[2] + (int64_t)256 * wl[3]) >> 16);
  if (fs > 2047) fs = 2047;
  if (fs < -2047) fs = -2047;
  c->pr = sqz(c, fs);
  pa = apm_refine(c, c->apm1, c->pr, (sel * 4 + (node & 3)) & (16 * 64 - 1), &c->i1);
  c->w = w; c->x2 = x2; c->x3 = x3; c->wl = wl;
  if (c->apmMode == 0) return (c->pr + 3 * pa) / 4;
  i = node; if (i > 15) i = 15;
  pa2 = apm_refine(c, c->apm2, c->pr, ((sel2 & 1023) * 16 + i) & ((1 << 14) - 1), &c->i2);
  pa3 = apm_refine(c, c->apm3, c->pr, ((sel3 & 1023) * 8 + (node & 7)) & ((1 << 13) - 1), &c->i3);
  switch (c->apmMode) {
    case 1: return (2 * c->pr + 2 * pa + 2 * pa2 + 2 * pa3) / 8;
    case 2: return (c->pr + 3 * pa + 2 * pa2 + 2 * pa3) / 8;
    case 3: return (2 * c->pr + 2 * pa + 3 * pa2 + pa3) / 8;
    default: return (c->pr + pa + pa2 + pa3) / 4;
  }
}

void poa_vb_update(VbCore *c, int32_t bit)
{
  int32_t i, p, n, q, e1, e2, e3, err;
  uint32_t v;
  int32_t *w = c->w, *x2 = c->x2, *x3 = c->x3, *wl = c->wl;
  if (bit)
    for (i = 0; i < VB_IN; i++) {
      v = *c->sp[i]; p = (int32_t)(v & 0xFFFF); n = (int32_t)(v >> 16);
      p = p + (int32_t)(((uint32_t)(65535 - p) * (uint32_t)c->rate[n]) >> 16);
      if (p > 65503) p = 65503;
      if (n < c->limit) n++;
      *c->sp[i] = (uint32_t)p | ((uint32_t)n << 16);
    }
  else
    for (i = 0; i < VB_IN; i++) {
      v = *c->sp[i]; p = (int32_t)(v & 0xFFFF); n = (int32_t)(v >> 16);
      p = p - (int32_t)(((uint32_t)p * (uint32_t)c->rate[n]) >> 16);
      if (p < 32) p = 32;
      if (n < c->limit) n++;
      *c->sp[i] = (uint32_t)p | ((uint32_t)n << 16);
    }
  e1 = ((bit << 12) - c->p1) * c->mixRate;
  e2 = ((bit << 12) - c->p2) * c->mixRate;
  e3 = ((bit << 12) - c->p3) * c->mixRate;
  if (c->mixRate <= 16)
    for (i = 0; i < VB_NIN; i++) {
      q = c->st[i];
      w[i] += (q * e1) >> 14;
      x2[i] += (q * e2) >> 14;
      x3[i] += (q * e3) >> 14;
    }
  else
    for (i = 0; i < VB_NIN; i++) {
      w[i] += (int32_t)(((int64_t)c->st[i] * e1) >> 14);
      x2[i] += (int32_t)(((int64_t)c->st[i] * e2) >> 14);
      x3[i] += (int32_t)(((int64_t)c->st[i] * e3) >> 14);
    }
  err = ((bit << 12) - c->pr) * c->mix2Rate;
  wl[0] += (int32_t)(((int64_t)c->s1 * err) >> 14);
  wl[1] += (int32_t)(((int64_t)c->s2 * err) >> 14);
  wl[2] += (int32_t)(((int64_t)c->s3 * err) >> 14);
  wl[3] += (int32_t)(((int64_t)256 * err) >> 14);
  apm_update(c->apm1, c->i1, bit);
  if (c->apmMode != 0) { apm_update(c->apm2, c->i2, bit); apm_update(c->apm3, c->i3, bit); }
}

/* ---- the digits of a residue vector ---- */

/* POA_CHECK (the fuzzing build, tools/fuzz/run.sh): stop at an index out
   of its array, as the Pascal's range checks do */
#ifdef POA_CHECK
#define CHK(x) do { if (!(x)) __builtin_trap(); } while (0)
#else
#define CHK(x) do { } while (0)
#endif

/* The arithmetic coder's state (poacm.pas, TArith); enc: buf has room for
   what one vector writes. bad: decoding went past the end (8 bytes: poacm.pas). */
typedef struct {
  uint32_t x1, x2, x;
  int32_t enc;
  uint8_t *buf;
  intptr_t pos, len;
  int32_t bad;
} ArCore;

/* One vector of a grid book (poavbmodel.pas, TVbModel.CodeDigits, which
   fills this in; the same step for step). */
typedef struct {
  int32_t dims, lv, z;             /* values, digits a value has, the rank nearest zero */
  int32_t s, nch, j0, step;        /* stride between a channel's bins, channels, position */
  int32_t book, pass, shift;       /* shift: 32 - the tables' bits */
  int32_t sel2, sel3;
  uint32_t prev, val;              /* val: the entry, in or out */
  const int32_t *valq, *byrank;
  const int16_t *pri;              /* poa_vb_prior's */
  const int32_t *prioff;           /* where place k begins in it */
  int32_t *acc;
  const int32_t *pacc, *pacc2;     /* the last packet's, the one before's */
  intptr_t nacc, npacc, npacc2;
  const uint8_t *const *curve;     /* [nch]: the floor's level per bin */
  const intptr_t *ncurve;
} DigCore;

/* What a grid book's codeword lengths say about each decision, once a
   book. For place k and the digits before it (e, below lv^k), lv + 2
   values: [0] not zero, [1] above zero, [2 + r] farther from zero than
   rank r; each a stretched probability, or a mark: what the book leaves
   no choice about is not coded. [2 + z]: the one rank possible, or
   PRI_NONE when there are more. */
enum { PRI_NONE = -1, PRI_YES = 3000, PRI_NO = 3001, PRI_END = 3002, PRI_SKIP = 3003 };

/* a / (a + b) in 12 bits, stretched: a long division, bit by bit (a 64-bit
   one is a library call on 32-bit targets) */
static int16_t prior_of(const int16_t *stretch, uint64_t a, uint64_t b)
{
  uint64_t den = a + b, r = a;
  int32_t p = 0, i;
  if (b == 0) return stretch[4095];
  for (i = 0; i < 12; i++) {
    r <<= 1; p <<= 1;
    if (r >= den) { r -= den; p |= 1; }
  }
  return stretch[p < 1 ? 1 : p];
}

void poa_vb_prior(const int16_t *stretch, int32_t lv, int32_t dims, int32_t z, const int32_t *byrank,
                  const uint64_t *const *mass, int16_t *out)
{
  uint32_t pw = 1, e;
  int32_t k, d, n, only;
  for (k = 0; k < dims; k++) {
    for (e = 0; e < pw; e++) {
      const uint64_t *m = mass[k] + e;
#define W(r) (m[(uint32_t)byrank[r] * pw])
      uint64_t up = 0, dn = 0, far;
      n = 0; only = z;
      for (d = 0; d < lv; d++) {
        out[2 + d] = PRI_END;
        if (W(d)) { n++; only = d; }
        if (d < z) dn += W(d);
        if (d > z) up += W(d);
      }
      out[0] = PRI_YES; out[1] = PRI_YES;
      if (n <= 1) out[2 + z] = (int16_t)only;    /* none at all: damaged input, anything decodes */
      else {
        out[2 + z] = PRI_NONE;
        if (W(z)) out[0] = prior_of(stretch, up + dn, W(z));
        if (up == 0) out[1] = PRI_NO;
        else if (dn) out[1] = prior_of(stretch, up, dn);
        for (far = up, d = z + 1; d < lv; d++) {
          far -= W(d);
          if (!far) break;
          out[2 + d] = W(d) ? prior_of(stretch, far, W(d)) : PRI_SKIP;
        }
        for (far = dn, d = z - 1; d >= 0; d--) {
          far -= W(d);
          if (!far) break;
          out[2 + d] = W(d) ? prior_of(stretch, far, W(d)) : PRI_SKIP;
        }
      }
#undef W
      out += lv + 2;
    }
    pw *= (uint32_t)lv;
  }
}

/* poacm.pas's Hash3; wraps around on purpose */
static inline uint32_t h3(uint32_t a, uint32_t b, uint32_t c)
{
  uint32_t h = a * 2654435761u + b * 2246822519u + c * 3266489917u;
  h ^= h >> 15; h *= 668265263u; h ^= h >> 13; h *= 2246822519u;
  return h ^ (h >> 16);
}
static inline uint32_t magq(int32_t m)
{
  uint32_t l, r;
  if (m <= 0) return 0;
  if (m <= 3) return (uint32_t)(m & 1) + 1;
  l = 31 - (uint32_t)__builtin_clz((uint32_t)m) - 1;
  r = 2 * l + (((uint32_t)m >> l) & 1) + 1;
  return r > 31 ? 31 : r;
}
static inline uint32_t sq(int32_t v) { return v < 0 ? magq(-v) | 32 : magq(v); }
static inline int32_t iabs(int32_t v) { return v < 0 ? -v : v; }
static inline void ar_shift(ArCore *a)
{
  while (((a->x1 ^ a->x2) & 0xFF000000u) == 0) {
    if (a->enc) CHK(a->pos < a->len);
    if (a->enc) a->buf[a->pos++] = (uint8_t)(a->x2 >> 24);
    else {
      a->x <<= 8;
      if (a->pos < a->len) a->x |= a->buf[a->pos];
      a->pos++;
      if (a->pos > a->len + 8) a->bad = 1;
    }
    a->x1 <<= 8; a->x2 = (a->x2 << 8) | 255;
  }
}
static inline int32_t ar_code(ArCore *a, int32_t bit, int32_t p16)
{
  uint32_t mid;
  if (p16 < 1) p16 = 1;
  if (p16 > 65535) p16 = 65535;
  mid = a->x1 + (uint32_t)(((uint64_t)(a->x2 - a->x1) * (uint32_t)p16) >> 16);
  if (!a->enc) bit = a->x <= mid;
  if (bit) a->x2 = mid; else a->x1 = mid + 1;
  ar_shift(a);
  return bit;
}
/* the same with no branch on the bit, p16 in 1..65535: where the work of learning it follows, which a wrong
   guess here would throw away (Vorbis; the others are faster with ar_code) */
static inline int32_t ar_codew(ArCore *a, int32_t bit, uint32_t p16)
{
  const uint32_t mid = a->x1 + (uint32_t)(((uint64_t)(a->x2 - a->x1) * p16) >> 16);
  uint32_t m;
  if (!a->enc) bit = a->x <= mid;
  m = bit ? ~0u : 0;
  a->x2 += (mid - a->x2) & m;
  a->x1 += (mid + 1 - a->x1) & ~m;
  ar_shift(a);
  return bit;
}

/* a byte of poaside.pas's models: four hashed contexts and the match's guess (e, or -1), mixed. The same
   arithmetic as poacm's TCtxTable and TMixer */
typedef struct {
  uint32_t key, v; /* key: the table (0..3) and the place in it, + 1; 0, free */
} SideSlot;
typedef struct {
  const int16_t *stretch, *squash; /* squash: of 0, in the table's middle */
  const int32_t *rate;
  uint32_t *t[4], *mt;
  int32_t *w;
  /* a file with few such bytes: only the counters in use, of the four tables, hashed; 1 << (32 - shift) slots,
     n taken, never so many that a byte's 32 have no room. 0: the tables, whole */
  SideSlot *map;
  uint32_t h[4];
  int32_t bits, e, ml, shift, n;
} SideCore;
static inline SideSlot *side_find(SideSlot *m, int32_t shift, uint32_t key)
{
  const uint32_t mask = 0xFFFFFFFFu >> shift;
  uint32_t i = key * 0x9E3779B1u >> shift;
  while (m[i].key && m[i].key != key) i = (i + 1) & mask;
  return m + i;
}
#define SIDE_AT(c, k, node) (h3((c)->h[k], node, 14) >> (32 - (c)->bits))
#define SIDE_KEY(c, k, at) (((uint32_t)(k) << (c)->bits | (at)) + 1)
/* n slots of one map into another, zeros; or to the tables, which are as new */
void poa_side_move(const SideSlot *from, int32_t n, SideSlot *to, int32_t shift)
{
  int32_t i;
  for (i = 0; i < n; i++)
    if (from[i].key) *side_find(to, shift, from[i].key) = from[i];
}
void poa_side_flat(const SideSlot *from, int32_t n, uint32_t *const *t, int32_t bits)
{
  int32_t i;
  for (i = 0; i < n; i++)
    if (from[i].key) t[(from[i].key - 1) >> bits][(from[i].key - 1) & ((1u << bits) - 1)] = from[i].v;
}
static inline void side_upd(const SideCore *c, uint32_t *s, int32_t bit)
{
  const uint32_t v = *s, n = v >> 16;
  int32_t p = (int32_t)(v & 0xFFFF);
  if (bit) p += ((65535 - p) * c->rate[n]) >> 16; else p -= (p * c->rate[n]) >> 16;
  if (p < 32) p = 32;
  if (p > 65503) p = 65503;
  *s = (uint32_t)p | (n + (n < 127)) << 16;
}
static inline __attribute__((always_inline)) int32_t side_byte(SideCore *c, ArCore *a, int32_t b, int map)
{
  uint32_t node = 1;
  int32_t i, k;
  for (i = 7; i >= 0; i--) {
    uint32_t *s[4], *ms = 0;
    int32_t x[6], bit = b >> i & 1, eb = 0, pr, err, *w = c->w + node * 6;
    int64_t dot = 0;
    for (k = 0; k < 4; k++) {
      const uint32_t at = SIDE_AT(c, k, node);
      if (map) {
        SideSlot *q = side_find(c->map, c->shift, SIDE_KEY(c, k, at));
        if (!q->key) {
          q->key = SIDE_KEY(c, k, at);
          q->v = 32768;
          c->n++;
        }
        s[k] = &q->v;
      } else s[k] = c->t[k] + at;
      x[k] = c->stretch[(*s[k] & 0xFFFF) >> 4];
    }
    x[4] = 0;
    x[5] = 256;
    if (c->e >= 0 && ((uint32_t)c->e | 0x100) >> (i + 1) == node) { /* only while the bits so far agree */
      eb = c->e >> i & 1;
      ms = c->mt + c->ml * 2 + eb;
      x[4] = c->stretch[(*ms & 0xFFFF) >> 4];
      if (!eb) x[4] = -x[4];
      w += 256 * 6;
    }
    for (k = 0; k < 6; k++) dot += (int64_t)x[k] * w[k];
    dot >>= 16;
    pr = c->squash[dot > 2047 ? 2047 : dot < -2047 ? -2047 : (int32_t)dot];
    bit = ar_code(a, bit, pr * 16);
    for (k = 0; k < 4; k++) side_upd(c, s[k], bit);
    if (ms) side_upd(c, ms, bit == eb);
    err = ((bit << 12) - pr) * 10;
    for (k = 0; k < 6; k++) w[k] = (int32_t)((uint32_t)w[k] + (uint32_t)((int64_t)x[k] * err >> 14));
    node = node << 1 | (uint32_t)bit;
  }
  return (int32_t)(node - 256);
}
int32_t poa_side_byte(SideCore *c, ArCore *a, int32_t b)
{ return c->map ? side_byte(c, a, b, 1) : side_byte(c, a, b, 0); }
/* up to n more bytes b, in a run of them that the match goes on guessing (c as poa_side_byte would have it for
   each: the same contexts, e = b): the same bits and the same models as that many calls of poa_side_byte, once
   these have nothing left to learn from another b. Every counter stays as it is; the weights only go on in a
   straight line, away from the bit's side of the guess, which is at its end already. Returns how many were done:
   0, not there yet; decoding, fewer than n too when another byte comes (not taken from the coder) */
int32_t poa_side_run(const SideCore *c, ArCore *a, int32_t b, int32_t n)
{
  int32_t d[8][6], p[8], *ws[8], i, k, done = 0;
  for (i = 7; i >= 0; i--) {
    const uint32_t node = ((uint32_t)b | 0x100) >> (i + 1);
    const int32_t bit = b >> i & 1;
    const uint32_t *ms = c->mt + c->ml * 2 + bit;
    int32_t x[6], *w = c->w + (256 + node) * 6, err, still = 1, pr;
    uint32_t v;
    int64_t dot = 0;
    for (k = 0; k < 4; k++) {
      const uint32_t at = SIDE_AT(c, k, node);
      uint32_t was;
      if (c->map) {
        const SideSlot *q = side_find(c->map, c->shift, SIDE_KEY(c, k, at));
        if (!q->key) return 0;
        was = q->v;
      } else was = c->t[k][at];
      v = was;
      side_upd(c, &v, bit);
      if (v != was) return 0;
      x[k] = c->stretch[(v & 0xFFFF) >> 4];
    }
    v = *ms;
    side_upd(c, &v, 1);
    if (v != *ms) return 0;
    x[4] = c->stretch[(v & 0xFFFF) >> 4];
    if (!bit) x[4] = -x[4];
    x[5] = 256;
    for (k = 0; k < 6; k++) dot += (int64_t)x[k] * w[k];
    dot >>= 16;
    pr = c->squash[dot > 2047 ? 2047 : dot < -2047 ? -2047 : (int32_t)dot];
    err = ((bit << 12) - pr) * 10;
    for (k = 0; k < 6; k++) {
      d[i][k] = (int32_t)((int64_t)x[k] * err >> 14);
      still &= !d[i][k];
      if (w[k] > 1 << 30 || w[k] < -(1 << 30)) return 0;
    }
    if (!still && (bit ? dot < 2047 || err < 0 : dot > -2047 || err > 0)) return 0;
    ws[i] = w;
    p[i] = pr * 16 < 1 ? 1 : pr * 16;
  }
  if (n > 1 << 16) n = 1 << 16; /* 2^16 steps of less than 2^13: the weights stay far from 32 bits */
  while (done < n && !a->bad) {
    const ArCore was = *a;
    if (a->enc && a->len - a->pos < 40) break; /* eight decisions: at most four bytes each */
    for (i = 7; i >= 0; i--)
      if (ar_code(a, b >> i & 1, p[i]) != (b >> i & 1)) { *a = was; goto end; }
    done++;
  }
end:
  for (i = 0; i < 8; i++) for (k = 0; k < 6; k++) ws[i][k] += d[i][k] * done;
  return done;
}

static inline int32_t vb_bit(VbCore *c, ArCore *a, int32_t bit, int32_t node, int32_t sel, int32_t sel2, int32_t sel3)
{
  bit = ar_code(a, bit, poa_vb_predict(c, node, sel, sel2, sel3) * 16);
  poa_vb_update(c, bit);
  return bit;
}

void poa_vb_digits(VbCore *c, ArCore *a, DigCore *g)
{
  const int32_t lv = g->lv, s = g->s;
  int32_t *acc = g->acc;
  const int32_t z = g->z;
  int32_t d, k, j, ci, bin, flv, x, nzc = 0, bit, i, sel, mg, sel2 = g->sel2, sel3 = g->sel3;
  uint32_t rest = a->enc ? g->val : 0, e = 0, pw = 1;
  const int16_t *pr;
#define ACC(i) ((uintptr_t)(intptr_t)(i) < (uintptr_t)g->nacc ? acc[i] : 0)
#define PRV(i) ((uintptr_t)(intptr_t)(i) < (uintptr_t)g->npacc ? g->pacc[i] : 0)
#define BIT(b, node) vb_bit(c, a, b, node, sel, sel2, sel3)
  for (k = 0; k < g->dims; k++) {
    j = g->j0 + k * g->step;
    if (s > 1) { ci = (int32_t)((uint32_t)j % (uint32_t)g->nch); bin = (int32_t)((uint32_t)j / (uint32_t)g->nch); } else { ci = 0; bin = j; }
    CHK(j >= 0 && j < g->nacc && ci < g->nch && lv >= 1 && z >= 0 && z < lv);
    flv = bin < g->ncurve[ci] ? g->curve[ci][bin] : 0;
    pr = g->pri + g->prioff[k] + (intptr_t)e * (lv + 2);
    if (pr[2 + z] != PRI_NONE) { d = pr[2 + z]; if (a->enc) rest /= (uint32_t)lv; }
    else {
      int32_t a1 = ACC(j - s), a2 = ACC(j - 2 * s), a3 = ACC(j - 3 * s), ap, e0 = acc[j], e1 = ACC(j + s);
      int32_t pv = PRV(j), pvn = iabs(PRV(j - s)) + iabs(PRV(j + s)), pz = pr[0] == PRI_YES ? c->stretch[4095] : pr[0];
      uint32_t base = h3((uint32_t)g->book | ((uint32_t)ci << 16) | ((uint32_t)(g->pass & 7) << 20), 77, 13);
      uint32_t qpv = sq(pv), qa1 = sq(a1), qap, qe0 = sq(e0), qpvn = magq(pvn);
      ap = g->nch > 1 ? (ci > 0 ? ACC(j - 1) : ACC(j + 1)) : 0;
      qap = sq(ap);
#define CTX(q, A, B, C) { c->base[q] = (intptr_t)(h3(h3(A, B, C), q, 7) >> g->shift); __builtin_prefetch(c->tab[q] + c->base[q], 1); }
      CTX(0, base, e | ((uint32_t)k << 24), (uint32_t)(bin >> 5) + 1)
      CTX(1, base, (uint32_t)(bin >> 2), qe0 + 64 * qap + 98)
      CTX(2, base, e | ((uint32_t)k << 24), g->prev * 3 + 3)
      CTX(3, base, (uint32_t)(bin >> 1) | ((uint32_t)(e == 0) << 20), 4)
      CTX(4, base, qa1 | (sq(a2) << 6) | (sq(a3) << 12), 5)
      CTX(5, base, qe0 | (sq(e1) << 6), 6)
      CTX(6, base, qpv | (qpvn << 6), 7)
      CTX(7, base, qap | (qa1 << 6), 8)
      CTX(8, base, (uint32_t)(bin >> 3), qpv + 64 * qa1 + 99)
      CTX(9, base, (uint32_t)nzc | ((uint32_t)k << 4) | (qpv << 8), 14)
      CTX(10, base, sq(j < g->npacc2 ? g->pacc2[j] : 0) | (qpv << 6) | (qa1 << 12), 15)
      CTX(11, base, magq(iabs(a1) + iabs(a2) + iabs(a3) + iabs(ap)) | ((uint32_t)(flv >> 3) << 6) | (qpvn << 11), 16)
      mg = (int32_t)magq(iabs(a1) + iabs(ap) + iabs(pv)); if (mg > 15) mg = 15;
      x = (int32_t)magq(iabs(e0) + iabs(pv)); if (x > 31) x = 31;
      sel3 = (int32_t)((uint32_t)(pz + 2048) >> 7) * 32 + x;
      if (a->enc) {
        x = (int32_t)(rest % (uint32_t)lv); rest /= (uint32_t)lv;
        d = 0; while (g->byrank[d] != x) d++;
      } else d = z;
      sel = 13 * 16 + mg;
      if (pr[0] == PRI_YES) bit = 1;
      else {
        c->priorSt = pz;
        sel2 = (g->book & 15) * 64 + ((bin >> 4) & 63);
        bit = BIT(d != z, 0);
      }
      if (!bit) d = z;
      else {
        int32_t tv, b2, st, q;
        sel = 13 * 16 + 16 + mg;
        if (pr[1] == PRI_YES) bit = 1;
        else if (pr[1] == PRI_NO) bit = 0;
        else {
          c->priorSt = pr[1];
          sel2 = (g->book & 31) * 32 + 1 + (ap > 0) + 2 * (ap < 0);
          bit = BIT(d > z, 1);
        }
        sel = 13 * 16 + 32 + mg;
        if (bit) { tv = d - z - 1; st = 1; } else { tv = z - d - 1; st = -1; }
        for (i = 0;; i++) {
          q = pr[2 + z + st * (i + 1)];
          if (q == PRI_END) break;
          if (q != PRI_SKIP) {
            c->priorSt = q;
            sel2 = (g->book & 31) * 32 + 4 + 2 * (i & 7) + bit + 16 * (i > 7);
            b2 = BIT(tv > i, i < 12 ? 2 + 2 * i + bit : 26 + bit);
            if (!b2) break;
          }
        }
        d = bit ? z + 1 + i : z - 1 - i;
      }
    }
    CHK(d >= 0 && d < lv);
    d = g->byrank[d];
    e += (uint32_t)d * pw; pw *= (uint32_t)lv;
    d = g->valq[d];
    if (d != 0 && nzc < 15) nzc++;
    acc[j] += d;
    if (iabs(acc[j]) > 1 << 24) acc[j] = 0;
  }
  g->val = e; g->sel2 = sel2; g->sel3 = sel3;
}
#undef ACC
#undef PRV
#undef BIT
#undef CTX

/* The FLAC, Theora and Speex models' bit (poaflmodel.pas, poathmodel.pas,
   poasxmodel.pas: CodeBit, the same in the three): 8 tables, two mixers
   of 9 inputs, two APMs. */
#define M8_IN 8
#define M8_NIN (M8_IN + 1)

typedef struct {
  uint32_t *tab[M8_IN];
  intptr_t mask;
  const int32_t *rate;
  const int16_t *stretch;
  const int16_t *squash;      /* at -2047 */
  int32_t *w1, *w2;
  uint16_t *ap1, *ap2;
  intptr_t base[M8_IN];
  uint32_t *sp[M8_IN];
  int32_t st[M8_NIN];
  int32_t *w, *x2;
  int32_t pr1, pr2;
  intptr_t i1, i2;
} M8Core;

static inline int32_t sqz8(const M8Core *c, int32_t d) { return c->squash[d + 2047]; }

static inline int32_t apm_refine8(const M8Core *c, const uint16_t *t, int32_t pr, int32_t ctx, intptr_t *idx)
{
  int32_t s = c->stretch[pr] + 2048, lo = s >> 7, w = s & 127, r;
  intptr_t i = (intptr_t)ctx * 33 + lo;
  r = ((int32_t)t[i] * (128 - w) + (int32_t)t[i + 1] * w) >> 11;
  if (w >= 64) i++;
  *idx = i;
  if (r < 1) r = 1;
  if (r > 4095) r = 4095;
  return r;
}

int32_t poa_m8_predict(M8Core *c, int32_t sub, int32_t mixSel, int32_t sel2, int32_t apCtx)
{
  int64_t d1 = 0, d2 = 0;
  int32_t i, q, s1, s2, pm, p1, p2, p;
  int32_t *w = c->w1 + (intptr_t)(mixSel & 4095) * M8_NIN;
  int32_t *x2 = c->w2 + (intptr_t)(sel2 & 4095) * M8_NIN;
  for (i = 0; i < M8_IN; i++) {
    uint32_t *t = c->tab[i] + ((c->base[i] + sub) & c->mask);
    c->sp[i] = t;
    c->st[i] = c->stretch[(*t & 0xFFFF) >> 4];
  }
  c->st[M8_IN] = 256;
  for (i = 0; i < M8_NIN; i++) {
    q = c->st[i];
    d1 += (int64_t)q * w[i];
    d2 += (int64_t)q * x2[i];
  }
  s1 = (int32_t)(d1 >> 16); if (s1 > 2047) s1 = 2047; if (s1 < -2047) s1 = -2047;
  s2 = (int32_t)(d2 >> 16); if (s2 > 2047) s2 = 2047; if (s2 < -2047) s2 = -2047;
  c->pr1 = sqz8(c, s1); c->pr2 = sqz8(c, s2);
  pm = sqz8(c, (s1 + s2) / 2);
  p1 = apm_refine8(c, c->ap1, pm, apCtx & 4095, &c->i1);
  p2 = apm_refine8(c, c->ap2, pm, (apCtx * 16 + sub) & 65535, &c->i2);
  p = (2 * pm + p1 + p2) >> 2;
  if (p < 1) p = 1;
  if (p > 4095) p = 4095;
  c->w = w; c->x2 = x2;
  return p;
}

void poa_m8_update(M8Core *c, int32_t bit)
{
  int32_t i, p, n, q, e1, e2;
  uint32_t v;
  if (bit)
    for (i = 0; i < M8_IN; i++) {
      v = *c->sp[i]; p = (int32_t)(v & 0xFFFF); n = (int32_t)(v >> 16);
      p = p + (int32_t)(((uint32_t)(65535 - p) * (uint32_t)c->rate[n]) >> 16);
      if (p > 65503) p = 65503;
      if (n < 127) n++;
      *c->sp[i] = (uint32_t)p | ((uint32_t)n << 16);
    }
  else
    for (i = 0; i < M8_IN; i++) {
      v = *c->sp[i]; p = (int32_t)(v & 0xFFFF); n = (int32_t)(v >> 16);
      p = p - (int32_t)(((uint32_t)p * (uint32_t)c->rate[n]) >> 16);
      if (p < 32) p = 32;
      if (n < 127) n++;
      *c->sp[i] = (uint32_t)p | ((uint32_t)n << 16);
    }
  e1 = ((bit << 12) - c->pr1) * 10;
  e2 = ((bit << 12) - c->pr2) * 10;
  for (i = 0; i < M8_NIN; i++) {
    q = c->st[i];
    c->w[i] += (q * e1) >> 14;
    c->x2[i] += (q * e2) >> 14;
  }
  apm_update(c->ap1, c->i1, bit);
  apm_update(c->ap2, c->i2, bit);
}

/* The Opus model's bit (poaopmodel.pas, TOpModel.CodeBit): 8 tables and a
   prior, three mixers of 10 inputs, a second layer, two APMs. */
#define O8_IN 8
#define O8_NIN (O8_IN + 2)

typedef struct {
  uint32_t *tab[O8_IN];
  intptr_t mask;
  const int32_t *rate;
  const int16_t *stretch;
  const int16_t *squash;      /* at -2047 */
  int32_t *w1, *w2, *w3, *wf;
  uint16_t *ap1, *ap2;
  intptr_t base[O8_IN];
  int32_t prior;
  uint32_t *sp[O8_IN];
  int32_t st[O8_NIN];
  int32_t *w, *x2, *x3, *wl;
  int32_t s1, s2, s3, pr1, pr2, pr3, pm;
  intptr_t i1, i2;
} O8Core;

static inline int32_t apm_refine_t(const int16_t *stretch, const uint16_t *t, int32_t pr, int32_t ctx, intptr_t *idx)
{
  int32_t s = stretch[pr] + 2048, lo = s >> 7, w = s & 127, r;
  intptr_t i = (intptr_t)ctx * 33 + lo;
  r = ((int32_t)t[i] * (128 - w) + (int32_t)t[i + 1] * w) >> 11;
  if (w >= 64) i++;
  *idx = i;
  if (r < 1) r = 1;
  if (r > 4095) r = 4095;
  return r;
}

int32_t poa_o8_predict(O8Core *c, int32_t sub, int32_t mixSel, int32_t sel2, int32_t sel3, int32_t apCtx)
{
  int64_t d1 = 0, d2 = 0, d3 = 0;
  int32_t i, q, fs, p1, p2, p;
  int32_t *w = c->w1 + (intptr_t)mixSel * O8_NIN;
  int32_t *x2 = c->w2 + (intptr_t)(sel2 & 4095) * O8_NIN;
  int32_t *x3 = c->w3 + (intptr_t)(sel3 & 4095) * O8_NIN;
  int32_t *wl;
  for (i = 0; i < O8_IN; i++) {
    uint32_t *t = c->tab[i] + ((c->base[i] + sub) & c->mask);
    c->sp[i] = t;
    c->st[i] = c->stretch[(*t & 0xFFFF) >> 4];
  }
  c->st[O8_IN] = c->prior;
  c->st[O8_IN + 1] = 256;
  for (i = 0; i < O8_NIN; i++) {
    q = c->st[i];
    d1 += (int64_t)q * w[i];
    d2 += (int64_t)q * x2[i];
    d3 += (int64_t)q * x3[i];
  }
  c->s1 = (int32_t)(d1 >> 16); if (c->s1 > 2047) c->s1 = 2047; if (c->s1 < -2047) c->s1 = -2047;
  c->s2 = (int32_t)(d2 >> 16); if (c->s2 > 2047) c->s2 = 2047; if (c->s2 < -2047) c->s2 = -2047;
  c->s3 = (int32_t)(d3 >> 16); if (c->s3 > 2047) c->s3 = 2047; if (c->s3 < -2047) c->s3 = -2047;
  c->pr1 = c->squash[c->s1 + 2047]; c->pr2 = c->squash[c->s2 + 2047]; c->pr3 = c->squash[c->s3 + 2047];
  wl = c->wf + (intptr_t)(mixSel & 255) * 4;
  fs = (int32_t)(((int64_t)c->s1 * wl[0] + (int64_t)c->s2 * wl[1] + (int64_t)c->s3 * wl[2] + (int64_t)256 * wl[3]) >> 16);
  if (fs > 2047) fs = 2047;
  if (fs < -2047) fs = -2047;
  c->pm = c->squash[fs + 2047];
  p1 = apm_refine_t(c->stretch, c->ap1, c->pm, apCtx & 1023, &c->i1);
  p2 = apm_refine_t(c->stretch, c->ap2, c->pm, (apCtx * 7 + mixSel) & 4095, &c->i2);
  p = (2 * c->pm + p1 + p2) >> 2;
  if (p < 1) p = 1;
  if (p > 4095) p = 4095;
  c->w = w; c->x2 = x2; c->x3 = x3; c->wl = wl;
  return p;
}

void poa_o8_update(O8Core *c, int32_t bit)
{
  int32_t i, p, n, q, e1, e2, e3, err;
  uint32_t v;
  if (bit)
    for (i = 0; i < O8_IN; i++) {
      v = *c->sp[i]; p = (int32_t)(v & 0xFFFF); n = (int32_t)(v >> 16);
      p = p + (int32_t)(((uint32_t)(65535 - p) * (uint32_t)c->rate[n]) >> 16);
      if (p > 65503) p = 65503;
      if (n < 127) n++;
      *c->sp[i] = (uint32_t)p | ((uint32_t)n << 16);
    }
  else
    for (i = 0; i < O8_IN; i++) {
      v = *c->sp[i]; p = (int32_t)(v & 0xFFFF); n = (int32_t)(v >> 16);
      p = p - (int32_t)(((uint32_t)p * (uint32_t)c->rate[n]) >> 16);
      if (p < 32) p = 32;
      if (n < 127) n++;
      *c->sp[i] = (uint32_t)p | ((uint32_t)n << 16);
    }
  e1 = ((bit << 12) - c->pr1) * 10;
  e2 = ((bit << 12) - c->pr2) * 10;
  e3 = ((bit << 12) - c->pr3) * 10;
  for (i = 0; i < O8_NIN; i++) {
    q = c->st[i];
    c->w[i] += (q * e1) >> 14;
    c->x2[i] += (q * e2) >> 14;
    c->x3[i] += (q * e3) >> 14;
  }
  err = ((bit << 12) - c->pm) * 2;
  c->wl[0] += (int32_t)(((int64_t)c->s1 * err) >> 14);
  c->wl[1] += (int32_t)(((int64_t)c->s2 * err) >> 14);
  c->wl[2] += (int32_t)(((int64_t)c->s3 * err) >> 14);
  c->wl[3] += (int32_t)(((int64_t)256 * err) >> 14);
  apm_update(c->ap1, c->i1, bit);
  apm_update(c->ap2, c->i2, bit);
}

/* The FLAC residuals' filters (poaflpred.pas, TFpFilter: the same layout):
   sign-sign LMS over 16-bit inputs, weights bounded to 2^24, predictions
   to 2^20. */
#define FP_N 32
#define FP_WLIM (1 << 24)
#define FP_PLIM (1 << 20)

typedef struct {
  int32_t n, sh;
  int32_t w[FP_N], x[FP_N], a[FP_N];
  int32_t avg;
} FpFilter;

int32_t poa_fp_predict(FpFilter *f)
{
  int64_t d = 0;
  int32_t i;
  for (i = 0; i < f->n; i++) d += (int64_t)f->w[i] * f->x[i];
  d = (d + ((int64_t)1 << (f->sh - 1))) >> f->sh;
  if (d > FP_PLIM) d = FP_PLIM;
  if (d < -FP_PLIM) d = -FP_PLIM;
  return (int32_t)d;
}

void poa_fp_update(FpFilter *f, int32_t err, int32_t v)
{
  int32_t i, m, av, n = f->n;
  if (err > 0)
    for (i = 0; i < n; i++) {
      int32_t u = f->w[i] + f->a[i];
      f->w[i] = u > FP_WLIM ? FP_WLIM : u < -FP_WLIM ? -FP_WLIM : u;
    }
  else if (err < 0)
    for (i = 0; i < n; i++) {
      int32_t u = f->w[i] - f->a[i];
      f->w[i] = u > FP_WLIM ? FP_WLIM : u < -FP_WLIM ? -FP_WLIM : u;
    }
  for (i = n - 1; i >= 1; i--) { f->x[i] = f->x[i - 1]; f->a[i] = f->a[i - 1]; }
  f->x[0] = v;
  av = v < 0 ? -v : v;
  if (av > f->avg * 3) m = 32;
  else if (av > (f->avg * 4) / 3) m = 16;
  else if (av > 0) m = 8;
  else m = 0;
  if (v < 0) m = -m;
  f->a[0] = m;
  f->a[1] = f->a[1] / 2;
  f->a[8] = f->a[8] / 2;
  f->avg = f->avg + (av - f->avg) / 16;
}

/* A FLAC residual whole (poaflmodel.pas, TFlModel.Res, and poaflpred.pas,
   TFlPred.Expect and Residual, step for step): what it should be from the
   ones before it, the bit length of what is left in the model's contexts,
   the bits under the top one, the sign, and everything the next one
   needs. FpState is TFpState and FlCore TFlCore, the same layouts. */
typedef struct {
  FpFilter f1, f2;
  int32_t p1, p2, p3;
  int32_t w3[3], x3[3];
  int32_t pad;
  int64_t lenr, lend, e;
} FpState;

typedef struct {
  FpState *ps;                /* the predictor's state for this signal; 0: none (format 3) */
  int32_t *r0;                /* channel 0's residuals in this frame */
  int64_t *ema, *ema2;        /* by channel, as the next four */
  int32_t *hn1, *hn2, *hn3, *lastsign;
  uint8_t *other;             /* [65536] */
  uint16_t *mantp;            /* [48][2][4] */
  uint16_t *signp;            /* [3][16][2] */
  uint16_t *mbitp;            /* [16][2][2] */
  uint16_t *msignp;           /* [16][2] */
  int32_t *hist;              /* [1 << 22] */
  uint32_t *hashpos;          /* [1 << 20] */
  uint32_t hpos, matchptr;
  int32_t matchlen, shift;
  int32_t ch, assign, subkind, predorder, ricek, escbits, pos;
  int32_t pch, pnchan, pbs;   /* the predictor's channel, channels and block size */
  int32_t bad;                /* set: a residual out of range (decoding) */
} FlCore;

#define FL_HMASK ((1u << 22) - 1)
#define FL_LIM ((int64_t)1 << 40)

static inline int32_t bitlen(uint64_t v) { return v ? 64 - __builtin_clzll(v) : 0; }
static inline int32_t min32(int32_t a, int32_t b) { return a < b ? a : b; }
static inline int32_t clampi(int64_t v, int32_t l) { return v > l ? l : v < -l ? -l : (int32_t)v; }
static inline int32_t sign3(int32_t v) { return (v > 0) - (v < 0); }

static inline int32_t fl_direct(ArCore *a, int32_t bit, uint16_t *pr)
{
  int32_t p = *pr;
  if (p < 64) p = 64;
  if (p > 65472) p = 65472;
  bit = ar_code(a, bit, p);
  if (bit) *pr = (uint16_t)(*pr + ((65535 - *pr) >> 5)); else *pr = (uint16_t)(*pr - (*pr >> 5));
  return bit;
}

static inline void fl_slots(M8Core *c, const uint32_t *cx, int32_t shift)
{
  int32_t i;
  for (i = 0; i < M8_IN; i++) c->base[i] = (intptr_t)(h3(cx[i], (uint32_t)i, 17) >> shift) & ~(intptr_t)15;
}

static int64_t fp_expect(FpState *s, const FlCore *g)
{
  int32_t n = g->pos;
  s->p1 = poa_fp_predict(&s->f1);
  s->p2 = poa_fp_predict(&s->f2);
  s->p3 = 0;
  if (g->pch == 1 && g->pnchan == 2 && n < g->pbs) {
    s->x3[0] = n > 0 ? g->r0[n - 1] : 0;
    s->x3[1] = g->r0[n];
    s->x3[2] = n + 1 < g->pbs ? g->r0[n + 1] : 0;
    s->p3 = clampi(((int64_t)s->w3[0] * s->x3[0] + (int64_t)s->w3[1] * s->x3[1] +
                    (int64_t)s->w3[2] * s->x3[2] + 512) >> 10, FP_PLIM);
  }
  s->e = (int64_t)s->p1 + s->p2 + s->p3;
  return s->lend > s->lenr ? 0 : s->e;
}

static void fp_residual(FpState *s, const FlCore *g, int64_t r)
{
  int32_t i, e, r16, n = g->pos;
  int64_t d;
  if (r > FL_LIM) r = FL_LIM;
  if (r < -FL_LIM) r = -FL_LIM;
  r16 = clampi(r, 32767);
  if (g->pch == 0 && n < g->pbs) g->r0[n] = r16;
  d = r - s->e;
  if (d > FL_LIM) d = FL_LIM;
  if (d < -FL_LIM) d = -FL_LIM;
  s->lenr += ((int64_t)bitlen((uint64_t)(r < 0 ? -r : r)) * 1024 - s->lenr) / 256;
  s->lend += ((int64_t)bitlen((uint64_t)(d < 0 ? -d : d)) * 1024 - s->lend) / 256;
  if (g->pch == 1 && g->pnchan == 2) {
    e = r16 - s->p1 - s->p2 - s->p3;
    if (e) for (i = 0; i < 3; i++)
      s->w3[i] = clampi((int64_t)s->w3[i] + (e > 0 ? 4 : -4) * sign3(s->x3[i]), FP_WLIM);
  }
  e = r16 - s->p1;
  poa_fp_update(&s->f2, e - s->p2, e);
  poa_fp_update(&s->f1, r16 - s->p1, r16);
}

/* the place in hashpos of the last six residuals, v the newest (not in
   hist yet, at n) */
static inline uint32_t fl_hash(const FlCore *g, int32_t v, uint32_t n)
{
  uint32_t k, h = (uint32_t)v * 2654435761u + 1;
  for (k = 1; k <= 5; k++) h = (h + (uint32_t)g->hist[(n - k) & FL_HMASK]) * 2654435761u + 1;
  return h >> 12;
}

void poa_fl_res(M8Core *c, ArCore *a, FlCore *g, int64_t *pv0)
{
  int32_t enc = a->enc, ch = g->ch, pos = g->pos, i, b, node, on, mp, ml, pnb, nb, kq, h1, h2, h3v, aq, aq2, oth;
  int32_t mix, sel2, pref, sg;
  int64_t v = *pv0, r0 = v, ex = g->ps ? fp_expect(g->ps, g) : 0, pv = 0, mm;
  uint64_t m = 0, pm = 0;
  uint32_t cx[M8_IN], base, h;
  /* hashpos and hist are read all over: asked for as early as they are known */
  if (enc) __builtin_prefetch(&g->hashpos[fl_hash(g, (int32_t)v, g->hpos)]);
  if (enc) v -= ex;
  kq = g->ricek >= 0 ? g->ricek : 32 + min32(g->escbits, 15);
  h1 = g->hn1[ch]; h2 = g->hn2[ch]; h3v = g->hn3[ch];
  aq = bitlen((uint64_t)g->ema[ch] >> 2);
  aq2 = bitlen((uint64_t)g->ema2[ch] >> 2);
  oth = ch > 0 && pos < 65536 ? g->other[pos] : 63;
  mp = g->matchlen > 0;
  ml = 0; pnb = 0;
  if (mp) {
    pv = (int64_t)g->hist[g->matchptr & FL_HMASK] - ex;
    pm = (uint64_t)(pv < 0 ? -pv : pv);
    pnb = bitlen(pm);
    ml = min32(bitlen((uint64_t)g->matchlen), 15);
  }
  base = (uint32_t)ch * 64 + (uint32_t)g->assign * 1024;
  cx[0] = h3(base, (uint32_t)kq, (uint32_t)h1);
  cx[1] = h3(base + 1, (uint32_t)(kq * 64 + h1), (uint32_t)h2);
  cx[2] = h3(base + 2, (uint32_t)kq, (uint32_t)aq);
  cx[3] = h3(base + 3, (uint32_t)(aq * 64 + h1), 0);
  cx[4] = h3(base + 4, (uint32_t)(kq * 64) + (uint32_t)min32(pos - g->predorder, 7), (uint32_t)g->subkind);
  cx[5] = h3(base + 5, (uint32_t)(kq * 64 + aq2), (uint32_t)aq);
  if (mp) cx[6] = h3(base + 6, (uint32_t)(ml * 64 + pnb), (uint32_t)(kq * 64 + min32(h1, 63)));
  else cx[6] = h3(base + 6, (uint32_t)(h1 * 64 + h2), (uint32_t)h3v + 65536);
  cx[7] = h3(base + 7, (uint32_t)(kq * 64 + oth), (uint32_t)h1);
  sel2 = 2048 + ((aq * 64 + min32(h1, 63)) & 1023) + (ml >= 3 ? 1024 : 0);
  mix = (kq * 64 + min32(h1, 63)) & 4095;
  fl_slots(c, cx, g->shift);
  nb = 0;
  if (enc) { m = (uint64_t)(v < 0 ? -v : v); nb = bitlen(m); }
  /* the bit length, 6 bits from the top */
  node = 1;
  for (i = 5; i >= 0; i--) {
    if (node >= 16) {
      int32_t j;
      for (j = 0; j < M8_IN; j++) cx[j] = h3(cx[j], (uint32_t)node, 77);
      fl_slots(c, cx, g->shift);
      node = 1;
    }
    b = enc ? (nb >> i) & 1 : 0;
    b = ar_code(a, b, poa_m8_predict(c, node, mix, sel2, 2048 + kq * 32 + (5 - i) * 4 + min32(h1, 3)) * 16);
    poa_m8_update(c, b);
    node = node * 2 + b;
    if (!enc) nb = nb * 2 + b;
  }
  if (!enc && nb > 41 + (g->ps != 0)) { g->bad = 1; return; }
  if (!enc && nb > 0) m = 1;
  on = mp && nb == pnb;
  pref = 1;
  for (i = nb - 2; i >= 0; i--) {
    b = enc ? (int32_t)(m >> i) & 1 : 0;
    if (on) {
      int32_t pb = (int32_t)(pm >> i) & 1;
      b = fl_direct(a, b, g->mbitp + ml * 4 + (i >= nb - 3) * 2 + pb);
      on = b == pb;
    } else if (i >= nb - 3) {
      CHK(nb < 48);
      b = fl_direct(a, b, g->mantp + nb * 8 + (nb - 2 - i) * 4 + (pref & 3));
    } else
      b = ar_code(a, b, 32768);
    if (i >= nb - 3) pref = pref * 2 + b;
    if (!enc) m = m * 2 + (uint64_t)b;
  }
  /* the sign */
  if (m) {
    sg = enc ? v < 0 : 0;
    if (mp && m == pm) sg = fl_direct(a, sg, g->msignp + ml * 2 + (pv < 0));
    else sg = fl_direct(a, sg, g->signp + g->lastsign[ch] * 32 + min32(nb, 15) * 2 + (kq >= 32));
    if (!enc) v = sg ? -(int64_t)m : (int64_t)m;
    g->lastsign[ch] = 1 + sg;
  } else {
    if (!enc) v = 0;
    g->lastsign[ch] = 0;
  }
  g->hn3[ch] = h2; g->hn2[ch] = h1; g->hn1[ch] = nb;
  mm = (int64_t)m < FL_LIM ? (int64_t)m : FL_LIM;
  g->ema[ch] += (mm * 16 - g->ema[ch]) / 8;
  g->ema2[ch] += (mm * 16 - g->ema2[ch]) / 64;
  if (ch == 0 && pos < 65536) g->other[pos] = (uint8_t)nb;
  v = enc ? r0 : v + ex;
  *pv0 = v;
  /* the match model (TFlModel.Remember) */
  h = fl_hash(g, (int32_t)v, g->hpos);
  __builtin_prefetch(&g->hashpos[h]);
  on = mp && g->hist[g->matchptr & FL_HMASK] == (int32_t)v;
  g->hist[g->hpos & FL_HMASK] = (int32_t)v;
  if (g->ps) fp_residual(g->ps, g, v);
  g->hpos++;
  if (on) { g->matchptr++; if (g->matchlen < 65535) g->matchlen++; }
  else g->matchlen = 0;
  if (g->hpos >= 6) {
    if (!g->matchlen && g->hashpos[h] && g->hpos - g->hashpos[h] < FL_HMASK) {
      g->matchptr = g->hashpos[h];
      g->matchlen = 1;
      __builtin_prefetch(&g->hist[g->matchptr & FL_HMASK]);
    }
    g->hashpos[h] = g->hpos;
  }
}

/* ---- format 5's FLAC residual ----

   Fewer decisions than poa_fl_res, so less time. What the cascade
   expects plus, while it helps, a filter over the 256 residuals before;
   then the bit length of what is left coded up or down from the one the
   running mean says, each step a decision of five contexts read straight
   from small tables and mixed once; the four bits under the top one; the
   rest at even odds; the sign. The match model follows its match past a
   residual that differs. No Pascal twin: this is the definition. FlLong
   is TFlLong and Fl5Core TFl5Core (poaflmodel.pas), the same layouts. */
#define FL5_IN 5
#define FL5_LONG 256
#define FL5_BUF 4096

typedef struct {
  int64_t lr, ld;             /* running means of the bit length (flog), without the filter and with it */
  int64_t mr, md;             /* and of the magnitude */
  int32_t at, avg, p, ready;
  int16_t w[FL5_LONG];        /* the weights; x[at] the newest input, s its step */
  int16_t x[FL5_BUF + FL5_LONG], s[FL5_BUF + FL5_LONG];
} FlLong;

typedef struct {
  const int32_t *rate;
  const int16_t *stretch, *squash;
  uint32_t *t[FL5_IN];        /* [1 << 18] each: a probability and its count */
  int32_t *w;                 /* [128][FL5_IN + 1] */
  uint16_t *mant;             /* [64][16] */
} Fl5Core;

/* a magnitude on a scale of a quarter of a bit, 0 to 163 up to FL_LIM */
static inline int32_t flog(int64_t v)
{
  int32_t n = bitlen((uint64_t)v);
  if (n < 3) return (int32_t)v;
  return n * 4 + (int32_t)((v >> (n - 3)) & 3);
}

static inline int64_t abs64(int64_t v) { return v < 0 ? -v : v; }
static inline int32_t clamp3(int32_t v, int32_t l) { return v > l ? l : v < -l ? -l : v; }

static int32_t fl5_dot(const int16_t *restrict w, const int16_t *restrict x)
{
  int32_t i, d = 0;
  for (i = 0; i < FL5_LONG; i++) d += (int32_t)w[i] * x[i];
  return d;
}

static void fl5_step(int16_t *restrict w, const int16_t *restrict s, int32_t up)
{
  int32_t i;
  if (up) for (i = 0; i < FL5_LONG; i++) w[i] = (int16_t)(w[i] + s[i]);
  else for (i = 0; i < FL5_LONG; i++) w[i] = (int16_t)(w[i] - s[i]);
}

static int64_t fl5_expect(FlLong *l)
{
  if (!l->ready) { l->ready = 1; l->at = FL5_BUF; }
  CHK(l->at >= 0 && l->at <= FL5_BUF);
  l->p = (int32_t)(((int64_t)fl5_dot(l->w, l->x + l->at) + 8192) >> 14);
  return l->ld >= l->lr || l->md > l->mr ? 0 : l->p;
}

/* r: the residual less what the cascade expects */
static void fl5_update(FlLong *l, int64_t r)
{
  int32_t v = clampi(r, 32767), av = v < 0 ? -v : v, k;
  int64_t d, m;
  if (r > FL_LIM) r = FL_LIM;
  if (r < -FL_LIM) r = -FL_LIM;
  d = r - l->p;
  m = abs64(r);
  l->mr += (m * 256 - l->mr) / 512;
  l->lr += ((int64_t)flog(m) * 1024 - l->lr) / 512;
  m = abs64(d);
  l->md += (m * 256 - l->md) / 512;
  l->ld += ((int64_t)flog(m) * 1024 - l->ld) / 512;
  if (d) fl5_step(l->w, l->s + l->at, d > 0);
  if (--l->at < 0) {
    for (k = FL5_LONG - 2; k >= 0; k--) {
      l->x[FL5_BUF - FL5_LONG + 1 + k] = l->x[k];
      l->s[FL5_BUF - FL5_LONG + 1 + k] = l->s[k];
    }
    l->at = FL5_BUF - FL5_LONG;
  }
  l->x[l->at] = (int16_t)v;
  k = av > l->avg * 3 ? 4 : av > l->avg ? 2 : av ? 1 : 0;
  l->s[l->at] = (int16_t)(v < 0 ? -k : k);
  l->avg += (av - l->avg) / 16;
}

static inline int32_t fl5_bit(const Fl5Core *f, ArCore *a, int32_t bit, const uint32_t *s, int32_t sub, int32_t sel)
{
  int32_t i, st[FL5_IN], p, e, n;
  uint32_t *sp[FL5_IN], v;
  int32_t *w = f->w + (sel * 16 + sub) * (FL5_IN + 1);
  int64_t d;
  CHK(sel >= 0 && sel < 8 && sub >= 0 && sub < 16);
  d = (int64_t)256 * w[FL5_IN];
  for (i = 0; i < FL5_IN; i++) {
    CHK(s[i] + (uint32_t)sub < 1u << 18);
    sp[i] = f->t[i] + s[i] + sub;
    st[i] = f->stretch[(*sp[i] & 0xFFFF) >> 4];
    d += (int64_t)st[i] * w[i];
  }
  d >>= 16;
  if (d > 2047) d = 2047;
  if (d < -2047) d = -2047;
  p = f->squash[d + 2047];
  if (p < 1) p = 1;
  if (p > 4095) p = 4095;
  bit = ar_code(a, bit, p * 16);
  e = ((bit << 12) - p) * 6;
  for (i = 0; i < FL5_IN; i++) {
    w[i] += (st[i] * e) >> 14;
    v = *sp[i];
    p = (int32_t)(v & 0xFFFF);
    n = (int32_t)(v >> 16);
    if (bit) {
      p += (int32_t)(((uint32_t)(65535 - p) * (uint32_t)f->rate[n]) >> 16);
      if (p > 65503) p = 65503;
    } else {
      p -= (int32_t)(((uint32_t)p * (uint32_t)f->rate[n]) >> 16);
      if (p < 32) p = 32;
    }
    if (n < 127) n++;
    *sp[i] = (uint32_t)p | ((uint32_t)n << 16);
  }
  w[FL5_IN] += (256 * e) >> 14;
  return bit;
}

void poa_fl5_res(Fl5Core *f, ArCore *a, FlCore *g, FlLong *l, int64_t *pv0)
{
  int32_t enc = a->enc, ch = g->ch, pos = g->pos, i, b, c, on, mp, ml = 0, pnb = 0, nb = 0;
  int32_t kq, h1, h2, h3v, e, q1, q2, oth, sel, sg, pref, rel;
  int64_t v = *pv0, r0 = v, ex0 = fp_expect(g->ps, g), ex = ex0 + fl5_expect(l), pv = 0, mm;
  uint64_t m = 0, pm = 0;
  uint32_t s[FL5_IN], h;
  uint16_t *q;
  if (enc) {
    __builtin_prefetch(&g->hashpos[fl_hash(g, (int32_t)v, g->hpos)]);
    v -= ex;
    m = (uint64_t)abs64(v);
    nb = bitlen(m);
  }
  kq = g->ricek >= 0 ? g->ricek : 32 + min32(g->escbits, 15);
  h1 = g->hn1[ch]; h2 = g->hn2[ch]; h3v = g->hn3[ch];
  q1 = flog(g->ema[ch] * 4);  /* ema is x16, ema2 x64 */
  q2 = flog(g->ema2[ch]);
  e = min32(bitlen((uint64_t)g->ema2[ch] >> 6), 40);
  oth = ch > 0 && pos < 65536 ? g->other[pos] : 63;
  mp = g->matchlen > 0;
  if (mp) {
    pv = (int64_t)g->hist[g->matchptr & FL_HMASK] - ex;
    pm = (uint64_t)abs64(pv);
    pnb = bitlen(pm);
    ml = min32(bitlen((uint64_t)g->matchlen), 15);
  }
  s[0] = ((uint32_t)(q2 & 255) * 32 + (uint32_t)(clamp3(q1 - q2, 15) + 15)) * 16;
  s[1] = ((uint32_t)((clamp3(h1 - e, 5) + 5) * 121 + (clamp3(h2 - e, 5) + 5) * 11 + clamp3(h3v - e, 5) + 5) * 4 +
          (uint32_t)(q2 & 3)) * 16;
  s[2] = ((uint32_t)kq * 64 + (uint32_t)e) * 16;
  s[3] = ((uint32_t)(oth & 63) * 64 + (uint32_t)e) * 16;
  s[4] = (mp ? 1 + (uint32_t)ml * 32 + (uint32_t)(clamp3(pnb - e, 15) + 15) : 0) * 16;
  sel = (ch != 0) * 2 + (ml >= 3) + (pos - g->predorder >= 63) * 4;
  /* the bit length: above e or not, then one step at a time */
  c = e;
  if (fl5_bit(f, a, nb > e, s, 0, sel)) {
    for (c++, i = 1; c < 43 && fl5_bit(f, a, nb > c, s, min32(i, 7), sel); i++) c++;
  } else {
    for (i = 8; c > 0 && fl5_bit(f, a, nb < c, s, min32(i, 15), sel); i++) c--;
  }
  nb = c;
  if (!enc) {
    if (nb > 42) { g->bad = 1; return; }
    if (nb > 0) m = 1;
  }
  /* the bits under the top one: against the match's while they agree */
  on = mp && nb == pnb;
  rel = (clamp3(nb - e, 7) + 8) * 4 + (q2 & 3);
  pref = 1;
  for (i = nb - 2; i >= 0; i--) {
    b = enc ? (int32_t)(m >> i) & 1 : 0;
    if (on) {
      int32_t pb = (int32_t)(pm >> i) & 1;
      b = fl_direct(a, b, g->mbitp + ml * 4 + (i >= nb - 3) * 2 + pb);
      on = b == pb;
    } else if (i >= nb - 4)
      b = fl_direct(a, b, f->mant + rel * 16 + pref);
    else
      b = ar_code(a, b, 32768);
    if (i >= nb - 4) pref = pref * 2 + b;
    if (!enc) m = m * 2 + (uint64_t)b;
  }
  /* the sign */
  if (m) {
    sg = enc ? v < 0 : 0;
    if (mp && m == pm) sg = fl_direct(a, sg, g->msignp + ml * 2 + (pv < 0));
    else {
      q = g->signp + g->lastsign[ch] * 32 + min32(nb, 15) * 2;
      sg = ar_code(a, sg, *q < 64 ? 64 : *q > 65472 ? 65472 : *q);
      if (sg) *q = (uint16_t)(*q + ((65535 - *q) >> 7)); else *q = (uint16_t)(*q - (*q >> 7));
    }
    if (!enc) v = sg ? -(int64_t)m : (int64_t)m;
    g->lastsign[ch] = 1 + sg;
  } else if (!enc) v = 0;
  g->hn3[ch] = h2; g->hn2[ch] = h1; g->hn1[ch] = nb;
  mm = (int64_t)m < FL_LIM ? (int64_t)m : FL_LIM;
  g->ema[ch] += (mm * 16 - g->ema[ch]) / 8;
  g->ema2[ch] += (mm * 64 - g->ema2[ch]) / 32;
  if (ch == 0 && pos < 65536) g->other[pos] = (uint8_t)nb;
  v = enc ? r0 : v + ex;
  *pv0 = v;
  h = fl_hash(g, (int32_t)v, g->hpos);
  __builtin_prefetch(&g->hashpos[h]);
  on = mp && g->hist[g->matchptr & FL_HMASK] == (int32_t)v;
  g->hist[g->hpos & FL_HMASK] = (int32_t)v;
  fl5_update(l, v - ex0);
  fp_residual(g->ps, g, v);
  /* the match model */
  g->hpos++;
  if (on) { g->matchptr++; if (g->matchlen < 65535) g->matchlen++; }
  else if (g->matchlen >= 16) { g->matchptr++; g->matchlen >>= 2; }
  else g->matchlen = 0;
  if (g->hpos >= 6) {
    if (!g->matchlen && g->hashpos[h] && g->hpos - g->hashpos[h] < FL_HMASK) {
      g->matchptr = g->hashpos[h];
      g->matchlen = 1;
      __builtin_prefetch(&g->hist[g->matchptr & FL_HMASK]);
    }
    g->hashpos[h] = g->hpos;
  }
}

/* ---- the Opus model's symbols whole (poaopmodel.pas: TOpModel.Sym but for
   the coarse energy, and TOpModel.Pulses; the same decisions, contexts and
   order, and the Pascal ones are kept as the reference) */
typedef struct {
  const uint64_t *v;           /* V(n, k), saturated: rows of 131 */
  uint8_t *pmag;               /* the band's magnitudes last time */
  int32_t *y;
  int32_t shift;               /* 32 - the tables' bits */
  uint32_t base;
  int32_t band, depth, n, k, useprev;
  /* a symbol */
  int32_t el, info, nb, kind, param, prev, last, fl16, ptheta, sel2, sel3, val;
  uint32_t range;
  const uint8_t *icdf;
} OpCore;

static inline int32_t o8_bit(O8Core *c, ArCore *a, int32_t bit, int32_t sub, int32_t sel, int32_t sel2, int32_t sel3, int32_t ap)
{
  bit = ar_code(a, bit, poa_o8_predict(c, sub, sel, sel2, sel3, ap) * 16);
  poa_o8_update(c, bit);
  return bit;
}

static inline void o8_slots(O8Core *c, const uint32_t *cx, int32_t shift)
{
  int32_t i;
  for (i = 0; i < O8_IN; i++) {
    c->base[i] = (intptr_t)(h3(cx[i], (uint32_t)i, 11) >> shift) & ~(intptr_t)15;
    __builtin_prefetch(c->tab[i] + c->base[i], 1);
  }
}

/* a * 4096 / b for a <= b, kept in 1..4095 (Ratio12): bit by bit, a 64-bit
   division is a library call on 32-bit targets */
static inline int32_t ratio12(uint64_t a, uint64_t b)
{
  int32_t i, q = 0;
  while (b > ((uint64_t)1 << 50)) { a >>= 1; b >>= 1; }
  if (!b) return 2048;
#if UINTPTR_MAX > 0xFFFFFFFFu
  (void)i;
  q = (int32_t)(a * 4096 / b);
#else
  if (a >= b) return 4095;
  for (i = 0; i < 12; i++) {
    a <<= 1; q <<= 1;
    if (a >= b) { a -= b; q |= 1; }
  }
#endif
  return q < 1 ? 1 : q > 4095 ? 4095 : q;
}

void poa_op_pulses(O8Core *c, ArCore *a, OpCore *g)
{
#define V(nn, kk) g->v[(intptr_t)(nn) * 131 + (kk)]
  int32_t enc = a->enc, n = g->n, k = g->k, r = k, a1 = 0, a2 = 0, a3 = 0, dens = min32(15, k * 4 / n);
  int32_t j, nn, m, mag, bit, pm, jb, pr, sel2, sel3;
  uint32_t base = g->base, band = (uint32_t)g->band, cx[O8_IN];
  uint64_t sge, w;
  for (j = 0; j < n; j++) {
    nn = n - j;
    if (!r) { g->y[j] = 0; continue; }
    if (nn == 1) mag = r;
    else {
      mag = enc ? iabs(g->y[j]) : 0;
      pm = g->useprev ? g->pmag[j] : 7;
      jb = j * 16 / n;
      cx[0] = h3(base, (uint32_t)(min32(r, 31) * 64 + min32(nn, 63)), 0);
      cx[1] = h3(base + 1, band * 256 + (uint32_t)(jb * 16 + dens), 0);
      cx[2] = h3(base + 2, (uint32_t)(min32(a1, 7) * 64 + min32(a2, 7) * 8), (uint32_t)min32(r, 15));
      cx[3] = h3(base + 3, (uint32_t)(pm * 64 + min32(a1, 7) * 8), (uint32_t)dens);
      cx[4] = h3(base + 4, (uint32_t)(min32(a1, 3) * 256 + min32(a2, 3) * 64 + min32(a3, 3) * 16),
                 (uint32_t)(min32(r, 15) * 64 + min32(nn, 63)));
      cx[5] = h3(base + 5, band * 64 + (uint32_t)(j & 63), (uint32_t)pm);
      cx[6] = h3(base + 6, (uint32_t)(n * 256 + min32(k, 255)), (uint32_t)min32(j, 255));
      cx[7] = h3(base + 7, (uint32_t)g->depth * 64 + band, (uint32_t)dens);
      o8_slots(c, cx, g->shift);
      sel2 = (g->band * 16 + dens) * 8 + min32(a1, 7);
      sel3 = (min32(r, 31) * 64 + min32(nn, 63)) * 2 + (pm < 7);
      sge = V(nn, r);
      for (m = 0; m < r; m++) {
        w = m ? 2 * V(nn - 1, r - m) : V(nn - 1, r);
        pr = ratio12(sge - w, sge);
        c->prior = c->stretch[pr];
        bit = o8_bit(c, a, mag > m, min32(m, 15), min32(m, 3) * 64 + min32(15, pr >> 8) * 4 + min32(a1, 3),
                     sel2, sel3, min32(m, 7) * 128 + min32(r, 15) * 8 + min32(pm, 7));
        if (!bit) break;
        sge -= w;
      }
      mag = m;
    }
    if (mag > 0) {
      c->prior = 0;
      cx[0] = h3(base + 20, band * 256 + (uint32_t)min32(j, 255), 0);
      cx[1] = h3(base + 21, (uint32_t)((j > 0 && g->y[j - 1] < 0) * 2 + (j > 0)), band);
      cx[2] = h3(base + 22, 0, 0);
      cx[3] = h3(base + 23, (uint32_t)mag, 0);
      cx[4] = h3(base + 24, (uint32_t)n, (uint32_t)j);
      cx[5] = h3(base + 25, 0, 1);
      cx[6] = h3(base + 26, 0, 2);
      cx[7] = h3(base + 27, 0, 3);
      o8_slots(c, cx, g->shift);
      bit = o8_bit(c, a, enc ? g->y[j] < 0 : 0, 0, 255, 4000 + min32(mag, 7), 4000 + min32(j, 63), 4000 + min32(mag, 7));
      g->y[j] = bit ? -mag : mag;
    } else g->y[j] = 0;
    r -= mag;
    a3 = a2; a2 = a1; a1 = mag;
  }
  for (j = 0; j < n; j++) g->pmag[j] = (uint8_t)min32(7, iabs(g->y[j]));
#undef V
}

/* the weight the original coder gave value x (PdfWeight) */
static inline int32_t op_weight(const OpCore *g, int32_t x)
{
  int32_t h;
  switch (g->kind) {
  case 1: return x == 1 ? 1 : (1 << g->param) - 1;
  case 2: return x == 0 ? (1 << g->param) - g->icdf[0] : (int32_t)g->icdf[x - 1] - g->icdf[x];
  case 3: return x <= g->param / 2 ? 3 : 1;
  case 4: h = g->param >> 1; return x <= h ? x + 1 : g->param + 1 - x;
  default: return 1;
  }
}

void poa_op_sym(O8Core *c, ArCore *a, OpCore *g)
{
  int32_t enc = a->enc, nb = g->nb, small = nb <= 4, node = 1, i, bit, lo, x, q;
  int32_t el = g->el, range = (int32_t)g->range;
  uint32_t base = g->base, bnd = (uint32_t)(g->band + 1), info = (uint32_t)g->info, ux, cx[O8_IN], w0, w1;
  for (i = nb - 1; i >= 0; i--) {
    if (!small || i == nb - 1) {
      ux = small ? 0 : (uint32_t)node;
      cx[0] = h3(base, bnd + 64 * info, ux);
      cx[1] = h3(base + 1, ux, (uint32_t)g->prev);
      cx[2] = h3(base + 2, ux, (uint32_t)g->last);
      cx[3] = h3(base + 3, bnd * 4096 + ux, (uint32_t)g->prev);
      cx[4] = h3(base + 4, ux, info * 4096 + g->range);
      cx[5] = h3(base + 5, bnd * 4096 + ux, info * 1024 + ((uint32_t)g->last & 1023));
      cx[6] = h3(base + 6, ux, (uint32_t)g->fl16);
      cx[7] = g->ptheta >= 0 ? h3(base + 7, ux * 64 + (uint32_t)g->ptheta, g->range * 64 + bnd) : h3(base + 7, ux, g->range);
      o8_slots(c, cx, g->shift);
    }
    c->prior = 0;
    if (g->kind || (g->range & (g->range - 1))) {
      lo = (node - (1 << (nb - 1 - i))) << (i + 1);
      w0 = w1 = 0;
      if (!g->kind) {          /* every value weighs 1 */
        q = range - lo;
        if (q > 0) { w0 = (uint32_t)min32(q, 1 << i); w1 = (uint32_t)min32(q, 2 << i) - w0; }
      } else
        for (x = lo; x < lo + (2 << i) && x < range; x++) {
          if (x < lo + (1 << i)) w0 += (uint32_t)op_weight(g, x); else w1 += (uint32_t)op_weight(g, x);
        }
      if (w0 + w1 > 0) {
        q = (int32_t)(w1 * 4096 / (w0 + w1));
        c->prior = c->stretch[q < 1 ? 1 : q > 4095 ? 4095 : q];
      }
      if (!w1) c->prior = -2047;
    }
    bit = o8_bit(c, a, enc ? (g->val >> i) & 1 : 0, small ? node : 0, 128 + (el & 31) * 4 + min32(3, nb - 1 - i),
                 g->sel2, g->sel3, el * 32 + (node & 31));
    node = node * 2 + bit;
  }
  if (!enc) g->val = node - (1 << nb);
}

/* Opus's own numbering of the pulse vectors (poaopus.pas: Cwrsi, Icwrs).
   U(n, k) of RFC 6716, 4.3.4.2, whole, made as the program starts; wraps
   where no vector has that size. n up to 176, k to 130 */
static uint32_t op_u[177][132];
void poa_op_uinit(void)
{
  int32_t n, k;
  for (k = 1; k < 132; k++) { op_u[1][k] = 1; op_u[2][k] = (uint32_t)k * 2 - 1; }
  for (n = 3; n < 177; n++)
    for (k = 1; k < 132; k++) op_u[n][k] = op_u[n - 1][k] + op_u[n][k - 1] + op_u[n - 1][k - 1];
}

/* how many vectors there are */
uint32_t poa_op_urow(int32_t n, int32_t k) { return op_u[n][k] + op_u[n][k + 1]; }

void poa_op_unrank(int32_t n, int32_t k, uint32_t i, int32_t *y)
{
  int32_t j, yj, s;
  for (j = 0; j < n; j++) {
    const uint32_t *r = op_u[n - j];
    uint32_t p;
    if (!k) { for (; j < n; j++) y[j] = 0; return; }
    p = r[k + 1];
    s = i >= p ? -1 : 0;
    i -= p & (uint32_t)s;
    yj = k;
    while (r[k] > i) k--;       /* r[0] = 0 ends it */
    i -= r[k];
    yj -= k;
    y[j] = (yj + s) ^ s;
  }
}

uint32_t poa_op_rank(int32_t n, const int32_t *y, uint32_t *nc)
{
  int32_t j, m = iabs(y[n - 1]);
  uint32_t i = y[n - 1] < 0;
  for (j = n - 2; j >= 0; j--) {
    const uint32_t *r = op_u[n - j];
    i += r[m];
    m += iabs(y[j]);
    i += r[m + 1] & (0u - (y[j] < 0));      /* a sign: no branch */
  }
  *nc = op_u[n][m] + op_u[n][m + 1];
  return i;
}

/* CELT's bit allocation up to the bands' first shares (clt_compute_allocation and interp_bits2pulses as far
   as the first symbol it reads): e: the bands' edges, al: the table of 11 rows of 21, all of bands st..en-1.
   Gives their bits and thresholds, the band the skipping stops at and the bits given out. */
int32_t poa_op_alloc(const int16_t *e, const uint8_t *al, const int32_t *ofs, const int32_t *cap, int32_t st,
                     int32_t en, int32_t cc, int32_t lm, int32_t trim, int32_t total, int32_t *bits,
                     int32_t *thresh, int32_t *skip)
{
  int32_t w[21], tr[21], b1[21], b2[21], j, i, lo = 1, hi = 10, mid, sum, done, v;
  const int32_t fl = cc << 3;
  for (j = st; j < en; j++) {
    const int32_t n = e[j + 1] - e[j];
    w[j] = cc * n;
    v = 3 * n << lm << 3 >> 4;
    thresh[j] = v > fl ? v : fl;
    tr[j] = (w[j] * (trim - 5 - lm) * (en - j - 1) * (1 << (lm + 3)) >> 6) - (n << lm == 1 ? fl : 0);
  }
#define SHARE(row, j) (v = w[j] * al[(row) * 21 + (j)] << lm >> 2, v = v > 0 && v + tr[j] < 0 ? 0 : v > 0 ? v + tr[j] : v)
/* from the top band down: what is short of its threshold gets a floor or nothing, until one is not */
#define GIVE(x)                                                                                              \
  for (sum = done = 0, j = en - 1; j >= st; j--) {                                                           \
    v = x;                                                                                                   \
    done |= v >= thresh[j];                                                                                  \
    sum += done ? min32(v, cap[j]) : v >= fl ? fl : 0;                                                       \
  }
  while (lo <= hi) {
    mid = (lo + hi) >> 1;
    GIVE((SHARE(mid, j), v + ofs[j]))
    if (sum > total) hi = mid - 1;
    else lo = mid + 1;
  }
  hi = lo--;
  *skip = st;
  for (j = st; j < en; j++) {
    SHARE(lo, j);
    b1[j] = v + (lo > 0 ? ofs[j] : 0);
    if (hi >= 11) v = cap[j], v = v > 0 && v + tr[j] < 0 ? 0 : v > 0 ? v + tr[j] : v;
    else SHARE(hi, j);
    v += ofs[j] - b1[j];
    b2[j] = v > 0 ? v : 0;
    if (ofs[j] > 0) *skip = j;
  }
  for (lo = 0, hi = 64, i = 0; i < 6; i++) {
    mid = (lo + hi) >> 1;
    GIVE(b1[j] + (mid * b2[j] >> 6))
    if (sum > total) hi = mid;
    else lo = mid;
  }
  for (sum = done = 0, j = en - 1; j >= st; j--) {
    v = b1[j] + (lo * b2[j] >> 6);
    done |= v >= thresh[j];
    v = min32(done ? v : v >= fl ? fl : 0, cap[j]);
    bits[j] = v;
    sum += v;
  }
#undef SHARE
#undef GIVE
  return sum;
}

/* ---- the Theora and Speex models' symbols (poathmodel.pas: Generic and
   Token's path; poasxmodel.pas: Sym's bits). cx: the hashed contexts, set
   by the caller; salt: each model's own for the slots. */
typedef struct {
  uint32_t cx[M8_IN];
  uint32_t salt;
  int32_t shift;               /* 32 - the tables' bits */
  int32_t sel2, mix, mixcap;   /* first set: mix + the bits coded, up to mixcap */
  int32_t ap, apcap, apmul;    /* APM: ap + the bits coded, up to apcap, by apmul */
  int32_t nb, val;
  const uint8_t *nodeid;       /* [256]: a token tree's node -> its number */
  const int8_t *leaf;          /* [512]: heap index -> token, or -1 */
  const uint8_t *bits;         /* the token's path (encoding) */
} M8Sym;

static inline int32_t m8_bit(M8Core *c, ArCore *a, int32_t bit, int32_t sub, int32_t mix, int32_t sel2, int32_t ap)
{
  bit = ar_code(a, bit, poa_m8_predict(c, sub, mix, sel2, ap) * 16);
  poa_m8_update(c, bit);
  return bit;
}

static inline void m8_slots(M8Core *c, const M8Sym *g)
{
  int32_t i;
  for (i = 0; i < M8_IN; i++) {
    c->base[i] = (intptr_t)(h3(g->cx[i], (uint32_t)i, g->salt) >> g->shift) & ~(intptr_t)15;
    __builtin_prefetch(c->tab[i] + c->base[i], 1);
  }
}

/* nb bits of val from the top; four of them share the slots, then the
   contexts are hashed again with the bits so far */
void poa_m8_bits(M8Core *c, ArCore *a, M8Sym *g)
{
  int32_t enc = a->enc, i, j, b, node = 1, sub;
  uint32_t v = 0;
  m8_slots(c, g);
  for (i = g->nb - 1; i >= 0; i--) {
    if (node >= 16) {
      for (j = 0; j < M8_IN; j++) g->cx[j] = h3(g->cx[j], (uint32_t)node, 99);
      m8_slots(c, g);
      sub = 0;
      node = 1;
    } else sub = node;
    b = m8_bit(c, a, enc ? (g->val >> i) & 1 : 0, sub, g->mix + min32(g->nb - 1 - i, g->mixcap), g->sel2,
               g->ap + min32(g->nb - 1 - i, g->apcap) * g->apmul);
    node = node * 2 + b;
    v = v * 2 + (uint32_t)b;
  }
  if (!enc) g->val = (int32_t)v;
}

/* a token by its tree; val: the token, -1 if the bits lead to none */
void poa_m8_token(M8Core *c, ArCore *a, M8Sym *g)
{
  int32_t enc = a->enc, k = 0, j, b, node = 1, id, grp, cur = -1;
  do {
    id = node == 1 ? 0 : g->nodeid[node];
    grp = id >> 4;
    if (grp != cur) {
      if (cur >= 0) for (j = 0; j < M8_IN; j++) g->cx[j] = h3(g->cx[j], (uint32_t)grp, 77);
      m8_slots(c, g);
      cur = grp;
    }
    b = m8_bit(c, a, enc ? g->bits[k] : 0, id & 15, g->mix + id, g->sel2, g->ap + id * 64);
    node = node * 2 + b;
    k++;
    if (node >= 256) { g->val = -1; return; }
  } while (g->leaf[node] < 0);
  g->val = g->leaf[node];
}

/* ---- format 6 ---- */

/* its models' vectors: SSE2, or plain C with the same bytes (POA_SCALAR
   asks for it: the test that they are the same, .github/test.sh) */
#if defined(__SSE2__) && !defined(POA_SCALAR)
#define POA_SSE2 1
#include <emmintrin.h>
#else
#define POA_SSE2 0
#endif
/* AVX2 for the few loops that gain with it, where the CPU and the system have it */
#if defined(__x86_64__) && !defined(POA_SCALAR)
#define POA_AVX2 1
#include <cpuid.h>
#include <immintrin.h>
static int32_t poa_avx2;
static void poa_cpu(void)
{
  uint32_t a, b, c, d, x = 0, y = 0;
  if (!__get_cpuid(1, &a, &b, &c, &d) || !(c >> 27 & 1) || !(c >> 28 & 1)) return;
  __asm__ volatile("xgetbv" : "=a"(x), "=d"(y) : "c"(0));
  if ((x & 6) != 6 || !__get_cpuid_count(7, 0, &a, &b, &c, &d)) return;
  poa_avx2 = b >> 5 & 1;
}
#else
static void poa_cpu(void) {}
#endif

/* Theora */
#include "poath6.h"
#include "poath6m.h"

/* format 6's Vorbis packets (poavb6.pas) */
#include "poavb6.h"
#include "poavb6m.h"
#include "poavb6c.h"

/* format 6's Opus frames (poaop6.pas) */
#include "poaop6.h"
#include "poaop6w.h"
#include "poaop6c.h"

/* format 6's FLAC frames (poafl6.pas) */
#include "poafl6.h"

/* format 6's Speex packets (poasx6.pas) */
#include "poasx6.h"

/* IMA ADPCM, FMOD's (poaima.pas) */
#include "poaima.h"
