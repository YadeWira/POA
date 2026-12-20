/* The models' bit in C (poacm.pas declares it): the Vorbis model's
   (poavbmodel.pas, TVbModel.CodeBit), the FLAC, Theora and Speex models'
   (the same in the three) and the Opus model's; and format 4's FLAC
   residual filters (poaflpred.pas). The same integer
   arithmetic as the Pascal, step for step, so the same bits on every
   platform (the Pascal stays: the tests' statistics run it); FreePascal
   makes slow code of these loops (Vorbis: 30% of the time). No library
   and no runtime: built by pas/build_c.sh as PJA's C is. */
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
