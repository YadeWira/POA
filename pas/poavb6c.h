/* Format 6's Vorbis, 3 of 3: a packet through the model, whole.

   First its flags and floors; then every class of the packet, then the residue, partition by partition with
   all its passes: a value is coded knowing the level (log2) of the values around it, in this packet, the
   last one of its size and the other channel. The earlier packets most like this one, by floors and classes,
   are looked for among the last 8192 (4 MB of them) and say what each value may be: trackers' loops and
   samples come back as nearly the same packet. */
static const uint8_t v6_hqt[33] = {0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3,  3,  3,  3, 4,
                                   4, 4, 4, 5, 5, 5, 6, 6, 7, 7, 8, 9, 10, 11, 11, 11};
enum { V6P_NONE = -30001, V6P_YES = 3000, V6P_NO = 3001, V6P_END = 3002, V6P_SKIP = 3003 };
static const int16_t v6_zeros[4] = {0};
#define FLV(x) ((x) * 93 >> 4) /* a floor's step in the levels' units */
#define V6_LV(x) ((uint32_t)((x) + 192) >> 5)
#define V6_SG(v) ((uint32_t)((v) < 0) + 2 * (uint32_t)((v) > 0))
V6_INL void v6_setval(V6M *M, int c, int j, int32_t d, V6Part *g)
{
  int32_t *A = &M->acc[c][j], x;
  *A += d;
  if (v6_iab(*A) > 1 << 24) *A = 0;
  x = v6_iab(*A);
  M->q8[c][j] = (int8_t)v6_clp(*A / 16, -127, 127);
  x = M->lgt[x > 4000 ? 4000 : x];
  M->cu[c][j] = (int16_t)(x + V6_Z0);
  M->sc[c][j] = (int16_t)(*A < 0 ? -x : x);
  g->nzp += d != 0;
  g->mxp = x > g->mxp ? x : g->mxp;
}
/* one residue vector; pos: its place in the residue's own domain; returns the entry */
static uint32_t v6_vec(V6M *M, ArCore *a, const V6Book *b, uint32_t val, V6Part *g, int pos, int step)
{
  const int lv = b->lv, z = b->z, bf = g->bf, nch = g->nch;
  int k, ci, bin, d, i, bit;
  uint32_t rest = val, e = 0, pw = 1;
  int16_t st[V6_NI] V6_AL;
  int32_t cs[V6_NM];
  uint32_t *l[V6_NC];
  if (nch > 1) {
    ci = pos % nch;
    bin = pos / nch;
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
    const int16_t *pr = b->pri + b->prioff[k] + (intptr_t)e * (lv + 2);
    if (pr[2 + z] != V6P_NONE) {
      d = pr[2 + z];
      if (a->enc) rest /= (uint32_t)lv;
    } else {
      const int cb = c > 0, two = nch > 1 || cb,
                oc = ci        ? g->chs[ci - 1]
                     : nch > 1 ? g->chs[1]
                     : cb      ? c - 1
                               : c,
                oj = cb ? 0 : -1;
      const int16_t *cu = M->cu[c] + j, *co = M->cu[oc] + j, *fa = M->fx[bf][c] + j;
      const int32_t e0 = M->acc[c][j], pz = pr[0] == V6P_YES ? 2047 : pr[0], fl = FLV(M->curve[c][bin]);
      const uint32_t base = (uint32_t)(g->book * 2 + cb) * 8 + (uint32_t)g->pass,
                     l0 = V6_LV(cu[0]) | (uint32_t)(e0 < 0) << 5, lp = two ? V6_LV(co[oj]) : 0,
                     la1 = V6_LV(cu[-1]);
      const int32_t lpq = M->pq[bf][c][j], qpv = (int32_t)V6_LV(cu[0] > lpq ? cu[0] : lpq),
                    hq = v6_hqt[(M->hr + 4) >> 3], nq = g->nzp > 6 ? 7 : g->nzp, cbo = cb * 4096;
      const int rem = g->psz - g->posp - k,
                rq = (rem > 1) + (rem > 2) + (rem > 4) + (rem > 8) + (rem > 16);
      int dr = z, rk;
      if (M->kn) {
        const int kk = M->kcur;
        int want = bin < M->kbn[kk] ? M->kb[kk][c * M->kbn[kk] + bin] : 0;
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
      V6_CTX(2, l0 | lp << 6 | (uint32_t)V6_LV(M->rm[c][j]) << 12)
      V6_CTX(3, (uint32_t)rq | (uint32_t)nq << 3 | V6_LV(g->mxp + V6_Z0) << 6 | (uint32_t)g->ncl << 12)
      V6_CTX(4, (uint32_t)(v6_clp(rk, -15, 15) + 16) | (uint32_t)hq << 5)
      { /* the next value's line that is known before this one is coded: the others wait for it */
        const int n = ci + 1 < nch ? ci + 1 : 0, nc = g->chs[n], nj = j + (n ? 0 : nch > 1 ? 1 : step);
        if (nj < V6_LW) {
          const uint32_t nl = V6_LV(M->cu[nc][nj]) | (uint32_t)(M->acc[nc][nj] < 0) << 5;
          __builtin_prefetch(V6_LINE(1, (uint32_t)(g->book * 2 + (nc > 0)) * 8 + (uint32_t)g->pass,
                                     (uint32_t)(nj - V6_PAD) | nl << 16), 1);
        }
      }
      if (a->enc) {
        d = b->rankof[rest % (uint32_t)lv];
        rest /= (uint32_t)lv;
      } else d = z;
      put8(st + 8, cu - 6, 0);
      put44(st + 16, two ? co - 2 : v6_zeros, fa - 2, fl + 192);
      put44(st + 24, M->rm[c] + j - 2, M->pq[bf][c] + j - 2, 0);
      if (pr[0] == V6P_YES) bit = 1;
      else {
        cs[0] = (g->book & 15) * 64 + ((bin >> 3) & 63) + cbo;
        cs[1] = ((((pz + 2048) >> 7) * 32 + qpv) & 1023) + cbo;
        cs[2] = hq * 32 + v6_clp(rk, -7, 7) + 8 + cbo;
        bit = v6_bit(M, a, d != z, l, st, 0, pz, fl - 700, cs, 0);
      }
      if (!bit) d = z;
      else {
        int tv, t;
        int32_t q;
        if (pr[1] == V6P_YES) bit = 1;
        else if (pr[1] == V6P_NO) bit = 0;
        else {
          uint32_t c5[5];
          const uint32_t sa = two ? V6_SG(M->acc[oc][j + oj]) : 0;
          c5[0] = v6_h2(base, l0);
          c5[1] = v6_h2(base, sa | lp << 2 | V6_SG(M->acc[c][j - 1]) << 8 | 1u << 28);
          c5[2] = v6_h2(base, (e ^ (uint32_t)k << 24) + (2u << 28));
          c5[3] = v6_h2(base, (uint32_t)bin | 3u << 28);
          c5[4] = v6_h2(base, (dr > z ? 2u : dr < z) | (uint32_t)hq << 2 | 4u << 28);
          bit = v6_sign(M, a, d > z, v6_clp(pr[1], -2047, 2047), c5,
                        (hq > 3) + 2 * (hq > 8) + 4 * (int)V6_SG(e0) + 12 * (int)sa + 36 * cb, M->sc[c] + j,
                        two ? M->sc[oc] + j : 0);
        }
        if (bit) {
          tv = d - z - 1;
          t = 1;
        } else {
          tv = z - d - 1;
          t = -1;
        }
        for (i = 0;; i++) {
          q = pr[2 + z + t * (i + 1)];
          if (q == V6P_END) break;
          if (q != V6P_SKIP) {
            cs[0] = 1024 + (g->book & 31) * 32 + (i < 15 ? i : 15) * 2 + bit + cbo;
            cs[1] = 1024 + ((((q + 2048) >> 7) * 32 + qpv) & 1023) + cbo;
            cs[2] = 1024 + hq * 32 + v6_clp(rk * t - i, -3, 3) + 4 + 8 * (i > 2 ? 2 : i) + cbo;
            if (!v6_bit(M, a, tv > i, l, st, 1 + (i < 14 ? i : 14), q, fl - 700, cs, 1 + (i > 0)))
              break;
          }
        }
        d = z + t * (1 + i);
      }
      if (M->kn) {
        const int hr = M->hr;
        M->hr = hr + (((255 & -(d == dr)) - hr) / 8 & -((d != z) | (dr != z)));
      }
    }
    d = b->byrank[d];
    e += (uint32_t)d * pw;
    pw *= (uint32_t)lv;
    d = b->valq[d];
    v6_setval(M, c, j, d, g);
  }
  g->posp += b->dims;
  return e;
}
#include "poavb6w.h"
static int16_t v6_prio(const V6M *M, uint64_t a, uint64_t b)
{
  int k;
  if (!b) return M->st16[4095];
  /* to 20 bits: a division of 32 (one of 64 is a library call where the machine has 32) */
  k = 64 - __builtin_clzll(a | b);
  k = k > 19 ? k - 19 : 0;
  a >>= k;
  b >>= k;
  return M->st16[v6_clp((int32_t)(((uint32_t)a << 12) / (uint32_t)(a + b)), 1, 4095)];
}
/* what a grid book's lengths say of each decision (poacore.c, poa_v6_prior) and the rank nearest a value */
static int v6_prior(const V6M *M, V6Setup *s, V6Book *b, int64_t *left)
{
  int k, d, r, lv = b->lv, n = 0;
  uint32_t pw = 1, e;
  int64_t q, at;
  b->z = 0;
  for (d = 1; d < lv; d++)
    if (v6_iab(b->valq[b->byrank[d]]) < v6_iab(b->valq[b->byrank[b->z]])) b->z = d;
  for (d = 0; d < 1024; d++) {
    int want = (d - 512) * 16, bd = 1 << 30, dr = b->z;
    for (r = 0; r < lv; r++) {
      int w = v6_iab(b->valq[b->byrank[r]] - want);
      if (w < bd) {
        bd = w;
        dr = r;
      }
    }
    b->near[d] = (uint8_t)dr;
  }
  V6_NEW(b->prioff, 4 * (int64_t)b->dims);
  for (k = 0, q = 1; k < b->dims; k++) {
    b->prioff[k] = n;
    n += (int)(q * (lv + 2));
    q *= lv;
  }
  if ((*left -= n) < 0) return 0;
  V6_NEW(b->pri, 2 * (int64_t)n);
  at = s->at;
  for (k = 0, pw = 1; k < b->dims; k++, pw *= (uint32_t)lv) {
    uint64_t *ms; /* taken for this k only */
    int i;
    V6_NEW(ms, (int64_t)pw * lv * 8);
    for (i = 0; i < b->entries; i++)
      if (b->len[i]) ms[(uint32_t)i % (pw * lv)] += 1ull << (32 - b->len[i]);
    for (e = 0; e < pw; e++) {
      int16_t *o = b->pri + b->prioff[k] + e * (lv + 2);
      uint64_t up = 0, dn = 0, far;
      int nn = 0, only = b->z, z = b->z;
#define WW(r) ms[e + (uint32_t)b->byrank[r] * pw]
      for (d = 0; d < lv; d++) {
        o[2 + d] = V6P_END;
        if (WW(d)) {
          nn++;
          only = d;
        }
        if (d < z) dn += WW(d);
        if (d > z) up += WW(d);
      }
      o[0] = o[1] = V6P_YES;
      if (nn <= 1) {
        o[2 + z] = (int16_t)only;
        continue;
      }
      o[2 + z] = V6P_NONE;
      if (WW(z)) o[0] = v6_prio(M, up + dn, WW(z));
      if (!up) o[1] = V6P_NO;
      else if (dn) o[1] = v6_prio(M, up, dn);
      for (far = up, d = z + 1; d < lv; d++) {
        far -= WW(d);
        if (!far) break;
        o[2 + d] = WW(d) ? v6_prio(M, far, WW(d)) : V6P_SKIP;
      }
      for (far = dn, d = z - 1; d >= 0; d--) {
        far -= WW(d);
        if (!far) break;
        o[2 + d] = WW(d) ? v6_prio(M, far, WW(d)) : V6P_SKIP;
      }
    }
    for (i = 0; i < (int)(pw * lv); i++) ms[i] = 0;
    s->at = at;
  }
  return 1;
}
/* log2(v) in 1/2^32 and 2^-x, x in 1/2^32: integers only, the same everywhere */
static int64_t ilog2q(uint64_t v)
{
  int l = 63 - __builtin_clzll(v), i;
  uint64_t m = l > 31 ? v >> (l - 31) : v << (31 - l);
  int64_t r = l;
  for (i = 0; i < 32; i++) {
    const uint64_t q = m * m, u = q >> 63;
    m = q >> (31 + u);
    r = r * 2 + (int64_t)u;
  }
  return r;
}
/* 256 ln(p / (1 - p)), its inverse, and 64 log2(1 + x) */
static void v6_tabs(int16_t *st16, uint16_t *sq16, int16_t *lgt)
{
  int i, k;
  const int64_t LN2 = 2977044472ll;
  uint64_t e = 1ull << 40; /* ln 2 in 1/2^32; e = exp(-i / 256) in 1/2^40 */
  for (i = 0; i < 2048; i++) {
    const int64_t l = ilog2q((uint64_t)(2 * i + 1)), d = ilog2q((uint64_t)(8191 - 2 * i)) - l,
                  x = ((d >> 8) * LN2 + (1ll << 47)) >> 48;
    st16[4095 - i] = (int16_t)v6_clp((int32_t)x, -2047, 2047);
    st16[i] = (int16_t)-st16[4095 - i];
    lgt[2 * i] = (int16_t)((l * 64 + (1ll << 31)) >> 32);
    lgt[2 * i + 1] = (int16_t)(lgt[i] + 64);
  }
  /* p and 1 - p at i / 256 from the middle; exp(-1/256) = 4278222848.7 / 2^32 */
  for (i = 0; i <= 2048; i++) {
    /* 2^57 / (2^40 + e), bit by bit, halved and rounded */
    uint64_t up = 0, rest = 1ull << 57;
    int32_t p;
    for (k = 17; k >= 0; k--) {
      const uint64_t d = ((1ull << 40) + e) << k, u = rest >= d;
      rest -= d & (0 - u);
      up |= u << k;
    }
    up = (up + 1) >> 1;
    p = v6_clp((int32_t)up, 16, 65520);
    if (i < 2048) sq16[2048 + i] = (uint16_t)p;
    sq16[2048 - i] = (uint16_t)v6_clp((int32_t)(65536 - up), 16, 65520);
    e = (e >> 8) * 4278222849ull >> 24;
  }
}
/* what a model starts with, besides zeros */
static void v6_start(V6M *M)
{
  int i, k, q;
  uint16_t row[33];
  for (k = 0; k < 33; k++) row[k] = M->sq16[v6_clp(k * 128, 0, 4095)];
  for (i = 0; i < V6_NM; i++)
    for (q = 0; q < 8192; q++)
      v6_copy(M->m[i] + q * V6_NI, V6_W0[i][(q >> 12) * 2 + ((q & 4095) >= 1024)], 2 * V6_NI);
  for (i = 0; i < 4; i++)
    for (k = 0; k < V6_NM; k++) M->mf[i][k] = 65536 / V6_NM;
  for (i = 0; i < 3; i++)
    for (q = 0; q < (i ? 16384 : 1024); q++) v6_copy(M->ap[i] + q * 33, row, sizeof row);
  for (q = 0; q < 128; q++) v6_copy(M->ms + q * 16, V6_SW0[q], 32);
  for (q = 0; q < 1024; q++) {
    v6_copy(M->ow[0] + q * V6_ON, V6_OW0[0][q >> 4], 2 * V6_ON);
    v6_copy(M->ow[1] + q * V6_ON, V6_OW0[1][q >> 5], 2 * V6_ON);
    v6_copy(M->ow[2] + q * V6_ON, V6_OW0[2][q >> 6], 2 * V6_ON);
    v6_copy(M->oa + q * 33, row, sizeof row);
  }
  for (i = 0; i < V6_MAXC; i++)
    for (k = 0; k < V6_LW; k++) M->cu[i][k] = M->rm[i][k] = M->pq[0][i][k] = M->pq[1][i][k] = V6_Z0;
  M->rlast = -1;
}
static void v6_init(V6M *M) /* M: zeros */
{
  int i;
  /* a write first in every huge page of what is always used: Linux gives a page that is read first in small
     ones when it is written */
  for (i = 0; i < (int)offsetof(V6M, ring); i += 1 << 21) ((volatile uint8_t *)M)[i] = 0;
  v6_tabs(M->st16, M->sq16, M->lgt);
  for (i = 0; i < 1024; i++) {
    M->rec[i] = 131072 / (2 * i + 3);
    M->cfn[i] = i < 3 ? i * 65536 / 3 : 65536;
  }
  v6_start(M);
}
/* a model that has coded a file, wherever it stopped, as v6_init left it. The first tables never change;
   off, cw and tmp are a packet's own, written before they are read */
static void v6_reset(V6M *M)
{
  const int64_t ring = M->head >> V6_RINGB ? (int64_t)sizeof M->ring : (int64_t)M->head;
  const int n = M->nh < V6_HMAX ? M->nh : V6_HMAX;
#define V6_Z(from, to) v6_zero((uint8_t *)M + offsetof(V6M, from), (int64_t)(offsetof(V6M, to) - offsetof(V6M, from)))
  v6_zero(M->ring, ring);
  v6_zero(M->hp, n * (int64_t)sizeof M->hp[0]);
  v6_zero(M->sig, n * (int64_t)sizeof M->sig[0]);
  v6_zero(M->sic, n * (int64_t)sizeof M->sic[0]);
  v6_zero(M->hk, n);
  v6_zero(M->out, M->pend);
  V6_Z(t, m);
  V6_Z(mf, ap);
  V6_Z(sg, ms);
  V6_Z(ot, ow);
  V6_Z(ocx, ring);
  M->head = 0;
  V6_Z(hd, off);
  M->pend = 0;
  v6_start(M);
}

/* ---- floors, classes, flags ---- */
#define V6_OSP(i, node)                                                                                      \
  (M->ot[i] + (((M->ocx[i] >> (32 - V6_OB)) + (uint32_t)(node) * 0x9E5u) & ((1u << V6_OB) - 1)))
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
static uint32_t v6_oraw(V6M *M, ArCore *a, uint32_t v, int nb, int tag, const uint32_t *c)
{
  uint32_t r = 0, node = 1;
  int d;
  v6_oslot(M, c, 1);
  for (d = nb - 1; d >= 0; d--) {
    const int i = d < 15 ? d : 15, nx = d ? (int)(node * 2 & 0xffffff) : -1,
              b = v6_other(M, a, v >> d & 1, (int)(node & 0xffffff), 0, tag * 16 + i, 512 + tag * 32 + i * 2,
                           tag * 64 + 32 + i * 2, nx, nx + 1);
    r |= (uint32_t)b << d;
    node = node << 1 | (uint32_t)b;
  }
  return r;
}
static uint32_t v6_ocode(V6M *M, ArCore *a, uint32_t v, const V6Book *b, int bi, int tag, const uint32_t *c,
                         int s2)
{
  int node = 0, d = 0;
  v6_oslot(M, c, 0);
  for (;;) {
    int bit = a->enc ? b->code[v] >> (b->len[v] - 1 - d) & 1 : 0, i = d < 15 ? d : 15;
    if (!b->tree[node][0]) bit = 1;
    else if (!b->tree[node][1]) bit = 0;
    else bit = v6_other(M, a, bit, node, 0, tag * 16 + i, (bi & 31) * 32 + i * 2, tag * 64 + i * 4 + s2,
                        b->tree[node][0], b->tree[node][1]);
    node = b->tree[node][bit];
    d++;
    if (node < 0) return (uint32_t)(-node - 1);
    if (!node) {
      a->bad = 1;
      return 0;
    }
  }
}
V6_INL int v6_fpred(const V6Floor *f, const int *fin, int i)
{
  int l = f->lo[i], h = f->hi[i], dy = fin[h] - fin[l],
      off = v6_iab(dy) * (f->x[i] - f->x[l]) / (f->x[h] - f->x[l]);
  return dy < 0 ? fin[l] - off : fin[l] + off;
}
V6_INL int v6_unfold(const V6Floor *f, int pr, int v)
{
  int hr = f->range - pr, lr = pr, room = (hr < lr ? hr : lr) * 2, r;
  if (!v) return pr;
  if (v >= room) r = hr > lr ? v - lr + pr : pr - v + hr - 1;
  else r = v & 1 ? pr - (v + 1) / 2 : pr + v / 2;
  return v6_clp(r, 0, 255);
}
V6_INL int v6_fold(const V6Floor *f, int pr, int fin)
{
  int hr = f->range - pr, lr = pr, room = (hr < lr ? hr : lr) * 2, d = fin - pr, r;
  if (!d) r = 0;
  else if (d > 0 && 2 * d < room) r = 2 * d;
  else if (d < 0 && -2 * d - 1 < room) r = -2 * d - 1;
  else r = hr > lr ? d + lr : -d + hr - 1;
  return v6_clp(r, 0, 1022);
}
static void v6_curve(const V6Floor *f, const V6Fl *t, uint8_t *cv, int n)
{
  int j, k;
  for (j = 0; j < f->nx; j++) {
    int s0 = f->sorted[j], x0 = f->x[s0], y0 = t->fin[s0] * f->mult, x1 = n, y1 = y0, dy, ad, dq, dr, q = 0,
        r = 0, adx;
    if (x0 >= n) break;
    if (j + 1 < f->nx) {
      x1 = f->x[f->sorted[j + 1]];
      y1 = t->fin[f->sorted[j + 1]] * f->mult;
    }
    adx = x1 - x0;
    if (adx <= 0) continue;
    dy = y1 - y0;
    ad = v6_iab(dy);
    dq = ad / adx;
    dr = ad % adx;
    if (x1 > n) x1 = n;
    for (k = x0; k < x1; k++) {
      cv[k] = (uint8_t)v6_clp(dy < 0 ? y0 - q : y0 + q, 0, 255);
      q += dq;
      r += dr;
      if (r >= adx) {
        r -= adx;
        q++;
      }
    }
  }
}
V6_INL uint32_t v6_magq(int32_t m)
{
  uint32_t l, r;
  if (m <= 0) return 0;
  if (m <= 3) return (uint32_t)(m & 1) + 1;
  l = 31 - (uint32_t)__builtin_clz((uint32_t)m) - 1;
  r = 2 * l + (((uint32_t)m >> l) & 1) + 1;
  return r > 31 ? 31 : r;
}

/* ---- earlier packets ---- */
/* the K nearest by floors (sg) or, with sc, by floors and classes: the floors' distances are kept in hd as
   far as fstop. The newest first; an equal one that is older does not go in, so it ends when none can be
   nearer. What it compares is limited by the symbols the packets have: tiny ones, by the million, do not
   take many times what their symbols do */
static int v6_find(V6M *M, const uint8_t *sg, const uint8_t *sc, int kind, int prefer, int K, int *ref,
                   int *sco)
{
  const int lo = M->hlo;
  int i, k = 0, j, worst = 1 << 30;
  for (i = M->nh - 1; i >= lo; i--) {
    const int h = i & (V6_HMAX - 1);
    int d;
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
V6_INL const uint8_t *v6_blob(const V6M *M, int i)
{ return M->ring + (M->hp[i & (V6_HMAX - 1)].off & ((1u << V6_RINGB) - 1)); }

static uint32_t v6_vecg(V6M *M, ArCore *a, const V6Book *b, uint32_t val, V6Part *g, int pos, int step)
{ /* a vector of a book that is no small grid: by its tree */
  const int nch = g->nch;
  int k, ci = nch > 1 ? pos % nch : 0, bin = nch > 1 ? pos / nch : pos, c = g->chs[ci];
  const int j = bin + V6_PAD;
  uint32_t cx[V6_OC], bs = 11 | (uint32_t)g->book << 8 | (uint32_t)(c > 0) << 20, e, x,
                      A = V6_LV(M->cu[c][j - 1]), B = V6_LV(M->pq[g->bf][c][j]), C = V6_LV(M->rm[c][j]),
                      D = V6_LV(M->cu[c][j - 2]), O = c ? V6_LV(M->cu[c - 1][j]) : 0,
                      F = M->curve[c][bin] >> 3;
  cx[0] = v6_h3(bs, 0, 1);
  cx[1] = v6_h3(bs, A, 2);
  cx[2] = v6_h3(bs, B, 3);
  cx[3] = v6_h3(bs, C, 4);
  cx[4] = v6_h3(bs, A | B << 6, 5);
  cx[5] = v6_h3(bs, O | A << 6, 6);
  cx[6] = v6_h3(bs, (uint32_t)bin, 7);
  cx[7] = v6_h3(bs, (uint32_t)bin | B << 12, 8);
  cx[8] = v6_h3(bs, A | D << 6, 9);
  cx[10] = v6_h3(bs, F | C << 6, 11);
  cx[11] = v6_h3(bs, O | B << 6 | A << 12, 12);
  {
    const int kk = M->kcur;
    int want = M->kn && bin < M->kbn[kk] ? M->kb[kk][c * M->kbn[kk] + bin] : 0;
    cx[9] = v6_h3(bs, (uint32_t)(want + 128) | (uint32_t)v6_hqt[(M->hr + 4) >> 3] << 8, 10);
  }
  e = v6_ocode(M, a, val, b, g->book, 11, cx, 0);
  if (!b->valq) return e;
  for (k = 0, x = e; k < b->dims; k++, x /= (uint32_t)b->lv) {
    if (k) {
      if (nch > 1) {
        if (++ci == nch) {
          ci = 0;
          bin++;
        }
      } else bin += step;
    }
    v6_setval(M, g->chs[ci], bin + V6_PAD, b->valq[x % (uint32_t)b->lv], g);
  }
  return e;
}
/* each decision of a class, from the class book's lengths: [k][e][node], stretched */
static int v6_classpri(const V6M *M, V6Setup *s, V6Res *q)
{
  const int n = q->ncls;
  int nb = 0, k, node, d;
  size_t pw = 1, e;
  while (1 << nb < n) nb++;
  q->nb = nb;
  for (k = 0; k < s->bk[q->cbook].dims; k++, pw *= (size_t)n) {
    V6_NEW(q->cpri[k], 2 * ((int64_t)pw << nb));
    for (e = 0; e < pw; e++)
      for (node = 1, d = 0; node < 1 << nb; node++) {
        const uint64_t *w = q->mass[k] + e * n;
        uint64_t w0 = 0, w1 = 0;
        int x, sh, lo, mid, hi;
        while (node >> (d + 1)) d++;
        sh = nb - d;
        lo = (node - (1 << d)) << sh;
        mid = lo + (1 << (sh - 1));
        hi = lo + (1 << sh);
        for (x = lo; x < mid && x < n; x++) w0 += w[x];
        for (x = mid; x < hi && x < n; x++) w1 += w[x];
        q->cpri[k][(e << nb) + (size_t)node] = !w1 ? V6P_NO : !w0 ? V6P_YES : v6_prio(M, w1, w0);
      }
  }
  return 1;
}
static uint32_t v6_class(V6M *M, ArCore *a, const V6Setup *s, const V6Res *q, int nch, int bf, int c, int pc,
                         uint32_t val)
{
  const V6Book *b = &s->bk[q->cbook];
  const int cpc = b->dims, n = q->ncls;
  const int nb = q->nb;
  int k, x;
  uint32_t e = 0, cx[V6_OC], pw = 1;
  const uint8_t *P = M->pcls[bf][c] + 8, *C = M->cls[c] + 8;
  for (k = 1; k < cpc; k++) pw *= (uint32_t)n;
  for (k = 0; k < cpc; k++, pw /= (uint32_t)n) {
    const int16_t *w = q->cpri[k] + ((size_t)e << nb);
    const int part = pc + k;
    uint32_t pe = v6_magq(part < 1024 ? M->pe[bf][c][part] : 0), lvl = 0, pc1 = C[part - 1],
             pc2 = C[part - 2], pp = P[part], pn = P[part - 1] + 64u * P[part + 1],
             ocl = c ? M->cls[c - 1][8 + part] : 0,
             bs = v6_h3((uint32_t)q->cbook | (uint32_t)bf << 8, 55, 21);
    int bin = q->begin + part * q->psz + q->psz / 2, hv = 0, node = 1, bb;
    const int v = a->enc ? (int)(val / pw % (uint32_t)n) : 0;
    if (nch > 1) bin /= nch;
    if (bin < V6_HN) lvl = M->curve[c][bin];
    cx[0] = v6_h3(bs, pp, 1);
    cx[1] = v6_h3(bs, pp | pc1 << 8, 2);
    cx[2] = v6_h3(bs, pc1 | pc2 << 8, 3);
    cx[3] = v6_h3(bs, pp | pn << 8, 4);
    cx[4] = v6_h3(bs, ocl | pp << 8, 5);
    cx[5] = v6_h3(bs, pe | pp << 8, 6);
    cx[6] = v6_h3(bs, pe | lvl >> 3 << 8, 7);
    cx[7] = v6_h3(bs, (uint32_t)part | pp << 16, 8);
    cx[8] = v6_h3(bs, (uint32_t)k | e << 4, 12);
    cx[9] = v6_h3(bs, lvl >> 4 | pp << 8 | pc1 << 16, 14);
    cx[10] = v6_h3(bs, pe | pc1 << 8, 15);
    cx[11] = v6_h3(bs, 0, 16);
    if (M->fkn) {
      uint32_t t2 = 0, rc = part < M->fnp[0] ? M->fkc[0][c][part] : 0;
      cx[11] = v6_h3(bs, rc | (uint32_t)M->chit[c] << 8, 16);
      cx[0] = v6_h3(bs, pp | rc << 8, 1);
      for (x = 0; x < M->fkn; x++) t2 += part < M->fnp[x] ? M->fkc[x][c][part] : 0;
      cx[3] = v6_h3(bs, t2 * 2 / (uint32_t)M->fkn | pc1 << 8, 17);
    }
    v6_oslot(M, cx, 1);
    for (bb = nb - 1; bb >= 0; bb--) {
      const int pr = w[node];
      if (pr >= V6P_YES) x = pr == V6P_YES;
      else {
        int sel = 256 + (node & 15) + 16 * (int)(pe >> 2);
        if (sel > 383) sel = 383;
        x = v6_other(M, a, v >> bb & 1, node, pr, sel, (int)pp * 16 + (node & 15),
                     (q->cbook & 15) * 16 + (node & 15), bb ? node * 2 : -1, bb ? node * 2 + 1 : -1);
      }
      hv = hv * 2 + x;
      node = node * 2 + x;
    }
    if (hv >= n) hv = n - 1;
    if (M->fkn) {
      int h = M->chit[c];
      M->chit[c] = part < M->fnp[0] && M->fkc[0][c][part] == hv + 1 ? (h < 7 ? h + 1 : 7) : h >> 1;
    }
    e = e * (uint32_t)n + (uint32_t)hv;
    M->cls[c][8 + part] = (uint8_t)(hv + 1);
  }
  return e;
}
/* what the engine takes; other streams keep their packets as bytes */
static int v6_ok(const V6Setup *s)
{
  int i, j, k;
  if (!s->ok || s->ch > V6_MAXC || s->b1 > 2 * V6_HN) return 0;
  for (i = 0; i < s->nres; i++) {
    const V6Res *q = &s->res[i];
    int32_t L = s->b1 / 2 * s->ch;
    if (q->end < L) L = q->end;
    if (!q->mass[0] || s->bk[q->cbook].dims > 8 || s->bk[q->cbook].entries < 1 ||
        (L > q->begin && (L - q->begin) / q->psz + 8 > V6_CLSN - 16))
      return 0;
    for (j = 0; j < q->ncls; j++)
      for (k = 0; k < 8; k++)
        if (q->books[j][k] >= 0) {
          const V6Book *b = &s->bk[q->books[j][k]];
          if (b->dims > 32 || (q->type == 0 && q->psz < b->dims)) return 0;
        }
  }
  return 1;
}
V6_INL int v6_p0b(int p, int nch) { return nch > 1 ? p / nch : p; }
/* 4 for an equal value that is not 0, -1 for a different one */
static int v6_likeness(const int8_t *a, const int8_t *b, int n)
{
  int i = 0, g = 0;
#if POA_SSE2
  __m128i z = _mm_setzero_si128(), t = z;
  for (; i + 16 <= n; i += 16) {
    __m128i x = LDU(a + i), y = LDU(b + i), q = _mm_cmpeq_epi8(x, y),
            o = _mm_andnot_si128(_mm_cmpeq_epi8(x, z), q);
    /* bias 1 a byte: 1 + 4 equal, 1 + 0 both zero, 1 - 1 different */
    t = _mm_add_epi64(
        t, _mm_sad_epu8(_mm_add_epi8(_mm_and_si128(q, _mm_set1_epi8(1)), _mm_and_si128(o, _mm_set1_epi8(4))),
                        z));
  }
  g = _mm_cvtsi128_si32(t) + _mm_cvtsi128_si32(_mm_srli_si128(t, 8)) - i;
#endif
  for (; i < n; i++) g += a[i] != b[i] ? -1 : a[i] ? 4 : 0;
  return g;
}
/* one packet: s->y holds its symbols (encoding) or gets them; 0: damaged */
static int v6_packet(V6M *M, ArCore *a, V6Setup *s)
{
  const int enc = a->enc;
  int kind;
  V6Syms *const y = &s->y;
  int p = 0, mode, bf, N, c, i, j, k, nz[V6_MAXC], sm, cand, any;
  const V6Map *m;
  uint32_t cx[V6_OC], v;
  uint8_t sg[V6_SGN] V6_AL;
  V6Part g;
#define VAL (enc ? y->v[p] : 0)
#define DONE(x, what)                                                                                        \
  {                                                                                                          \
    v = (x);                                                                                                 \
    if (!enc) {                                                                                              \
      y->v[p] = v;                                                                                           \
      s->yb[p] = (int16_t)(what);                                                                            \
      y->n = p + 1;                                                                                          \
    }                                                                                                        \
    p++;                                                                                                     \
  }
#define RAWS(nb, tag) DONE(v6_oraw(M, a, VAL, nb, tag, cx), -1 - (nb))
#define CODS(b, tag, s2) DONE(v6_ocode(M, a, VAL, &s->bk[b], b, tag, cx, s2), b)
#define BASIC(tag, c, i)                                                                                     \
  {                                                                                                          \
    uint32_t bs = (tag) | (uint32_t)(c) << 8 | (uint32_t)(i) << 16, L = M->last[c][tag];                     \
    for (k = 0; k < V6_OC; k++)                                                                              \
      cx[k] = v6_h3(bs, k < 8 ? L & ((1u << k) - 1) : L & ((1u << 2 * k) - 1), 99 + (uint32_t)k);            \
  }
  if (!enc) y->n = 0;
  v6_zero(sg, V6_SGN);
  BASIC(0, 0, 0) RAWS(s->modebits, 0) mode = (int)v;
  M->last[0][0] = M->last[0][0] << 1 | (v & 1);
  if (mode >= s->nmode) return 0;
  bf = s->mbf[mode];
  N = (bf ? s->b1 : s->b0) / 2;
  kind = v6_ilog((uint32_t)N) * 16 + s->ch;
  m = &s->map[s->mmap[mode]];
  if (bf)
    for (i = 1; i < 3; i++) {
      BASIC(i, 0, 0) cx[1] = v6_h3(M->last[0][0] & 255, (uint32_t)i, 5);
      RAWS(1, i) M->last[0][i] = M->last[0][i] << 1 | v;
    }
  /* the packet after the one that was like the last: what the floors begin with */
  i = M->rlast + 1;
  cand = M->rlast >= 0 && i < M->nh && i >= M->hlo && M->hk[i & (V6_HMAX - 1)] == kind ? i : -1;
  M->rfin = cand >= 0 ? v6_blob(M, cand) : 0;
  M->fhit = 4;
#define FHIT(x)                                                                                              \
  {                                                                                                          \
    if (M->rfin)                                                                                             \
      M->fhit =                                                                                              \
          M->rfin[c * 65 + (x)] == (uint8_t)t->fin[x] ? (M->fhit < 7 ? M->fhit + 1 : 7) : M->fhit >> 1;      \
  }
  for (c = 0; c < s->ch; c++) {
    const int fi = m->sfl[m->mux[c]];
    const V6Floor *f = &s->fl[fi];
    V6Fl *t = &M->fl[c];
    const uint32_t bfl = (uint32_t)bf;
    nz[c] = 0;
    if (f->type == 1) {
      const int yb = v6_ilog((uint32_t)f->range - 1);
      int yi = 2;
      uint32_t l1 = 0;
      const int ps = M->pfn[bf][c] == f->nx, po = M->pfn[1 - bf][c] == f->nx,
                oc = c && M->fl[c - 1].used == f->nx;
      const int16_t *P = M->pfin[bf][c], *PO = M->pfin[1 - bf][c];
      const int *O = c ? M->fl[c - 1].fin : 0;
      BASIC(3, c, bf) RAWS(1, 3) M->last[c][3] = M->last[c][3] << 1 | v;
      t->used = v ? f->nx : 0;
      if (!v) {
        v6_zero(M->curve[c], (size_t)N);
        M->pfn[bf][c] = 0;
        continue;
      }
      nz[c] = 1;
      for (i = 0; i < 2; i++) {
        uint32_t pv = ps ? (uint32_t)P[i] + 1 : 0, ov = oc ? (uint32_t)O[i] + 1 : 0,
                 p1 = i ? (uint32_t)t->fin[0] + 1 : 0, pvo = po ? (uint32_t)PO[i] + 1 : 0,
                 bs = (uint32_t)(4 + i) | bfl << 8 | (uint32_t)fi << 9;
        cx[0] = v6_h3(bs, M->rfin ? M->rfin[c * 65 + i] | (uint32_t)M->fhit << 8 | 1u << 16 : 0, 1);
        cx[1] = v6_h3(bs, pv, 2);
        cx[2] = v6_h3(bs, ov, 3);
        cx[3] = v6_h3(bs, pv | ov << 8, 4);
        cx[4] = v6_h3(bs, p1, 5);
        cx[5] = v6_h3(bs, p1 | pv << 8, 6);
        cx[6] = v6_h3(bs, pvo, 7);
        cx[7] = v6_h3(bs, pvo | pv << 8, 8);
        cx[8] = v6_h3(bs, (uint32_t)c, 9);
        cx[9] = v6_h3(bs, (uint32_t)c | pv << 8, 10);
        cx[10] = v6_h3(bs, p1 | ov << 8, 11);
        cx[11] = v6_h3(bs, pvo | ov << 8, 12);
        RAWS(yb, 4 + i) t->raw[i] = t->fin[i] = (int)v;
        FHIT(i)
      }
      for (i = 0; i < f->parts; i++) {
        const int cc = f->pcls[i], sb = f->csub[cc];
        int cv = 0;
        if (sb) {
          uint32_t bs = 6 | (uint32_t)f->cmast[cc] << 8,
                   *H = &M->prv[v6_h3((uint32_t)(c * 2 + bf), (uint32_t)i, 6) >> 16], pv = *H & 0xffff,
                   pv2 = *H >> 16,
                   ot = c ? M->prv[v6_h3((uint32_t)((c - 1) * 2 + bf), (uint32_t)i, 6) >> 16] & 0xffff : 0,
                   fp0 = (uint32_t)(yi > 2 ? t->fin[yi - 1] : t->fin[1]);
          cx[0] = v6_h3(bs, (uint32_t)i, 1);
          cx[1] = v6_h3(bs, l1, 2);
          cx[2] = v6_h3(bs, pv, 3);
          cx[3] = v6_h3(bs, ot, 4);
          cx[4] = v6_h3(bs, (uint32_t)i | pv << 8, 5);
          cx[5] = v6_h3(bs, pv | ot << 16, 6);
          cx[6] = v6_h3(bs, pv | l1 << 16, 7);
          cx[7] = v6_h3(bs, (uint32_t)(i | c << 8), 8);
          cx[8] = v6_h3(bs, pv | pv2 << 16, 9);
          cx[9] = v6_h3(bs, l1 | ot << 16, 10);
          cx[10] = v6_h3(bs, fp0 >> 2 | (uint32_t)i << 8, 11);
          cx[11] = v6_h3(bs, 0, 12);
          CODS(f->cmast[cc], 6, pv != 0) cv = (int)v;
          l1 = v + 1;
          *H = pv << 16 | (v + 1);
        }
        for (j = 0; j < f->cdim[cc]; j++, yi++) {
          const int b = f->sub[cc][cv & ((1 << sb) - 1)], pr = v6_fpred(f, t->fin, yi);
          cv >>= sb;
          v = 0;
          if (b >= 0) {
            const int lo = f->lo[yi], hi = f->hi[yi], x0 = f->x[lo], x1 = f->x[hi], xx = f->x[yi];
            const uint32_t bs = 7 | (uint32_t)b << 8, r1 = (uint32_t)t->raw[yi - 1], yy = (uint32_t)yi << 16,
                           fp = ps ? (uint32_t)v6_fold(f, pr, P[yi]) + 1 : 0,
                           fo = po ? (uint32_t)v6_fold(f, pr, PO[yi]) + 1 : 0,
                           fc = oc ? (uint32_t)v6_fold(f, pr, O[yi]) + 1 : 0;
            uint32_t et = 0, eo = 0;
            /* the last packet's value and the other channel's, moved as the two neighbours have moved */
#define MOVED(R)                                                                                             \
  v6_clp((R)[yi] + ((t->fin[lo] - (R)[lo]) * (x1 - xx) + (t->fin[hi] - (R)[hi]) * (xx - x0)) / (x1 - x0), 0, \
         f->range - 1)
            if (ps) et = (uint32_t)v6_fold(f, pr, MOVED(P)) + 1;
            if (oc) eo = (uint32_t)v6_fold(f, pr, MOVED(O)) + 1;
            cx[0] =
                M->rfin
                    ? v6_h3(bs, (uint32_t)v6_fold(f, pr, M->rfin[c * 65 + yi]) | (uint32_t)M->fhit << 10, 13)
                    : v6_h3(bs, (uint32_t)yi, 1);
            cx[1] = v6_h3(bs, r1, 2);
            cx[2] = v6_h3(bs, et, 3);
            cx[3] = v6_h3(bs, eo, 4);
            cx[4] = v6_h3(bs, r1 | (uint32_t)(yi > 3 ? t->raw[yi - 2] : 0) << 8, 5);
            cx[5] = v6_h3(bs, fo | yy, 6);
            cx[6] = v6_h3(bs, fp | r1 << 16, 7);
            cx[7] = v6_h3(bs, (uint32_t)(t->raw[lo] | t->raw[hi] << 8), 8);
            cx[8] = v6_h3(bs, (uint32_t)pr, 9);
            cx[9] = v6_h3(bs, eo | et << 11, 10);
            cx[10] = v6_h3(bs, fo | fp << 11, 11);
            cx[11] = v6_h3(bs, eo | fc << 11, 12);
            CODS(b, 7, (fp > 1) + 2 * (fc > 1))
          }
          t->raw[yi] = (int)v;
          t->fin[yi] = v6_unfold(f, pr, (int)(v > 1023 ? 1023 : v));
          FHIT(yi)
        }
      }
      v6_curve(f, t, M->curve[c], N);
      M->pfn[bf][c] = f->nx;
      for (i = 0; i < f->nx; i++) M->pfin[bf][c][i] = (int16_t)t->fin[i];
      if (c < 2) {
        const int w = s->ch > 1 ? 32 : 64;
        for (i = 0; i < w && i < f->nx; i++) sg[c * w + i] = (uint8_t)t->fin[i];
      }
    } else {
      uint32_t l1 = 0, l2 = 0;
      int bk;
      M->pfn[bf][c] = 0;
      t->used = 0;
      v6_zero(M->curve[c], (size_t)N);
#define GEN(bs_, pos)                                                                                        \
  {                                                                                                          \
    uint32_t bs = (bs_) | bfl << 24, *H = &M->prv[v6_h3((uint32_t)(c * 2 + bf), (uint32_t)(pos), bs) >> 16], \
             pv = *H & 0xffff, pv2 = *H >> 16,                                                               \
             ot = c ? M->prv[v6_h3((uint32_t)((c - 1) * 2 + bf), (uint32_t)(pos), bs) >> 16] & 0xffff : 0,   \
             rf = M->rfin && (pos) < 64 ? M->rfin[c * 65 + 1 + (pos)] : 0;                                   \
    cx[0] = v6_h3(bs, (uint32_t)(pos), 1);                                                                   \
    cx[1] = v6_h3(bs, l1, 2);                                                                                \
    cx[2] = v6_h3(bs, pv, 3);                                                                                \
    cx[3] = v6_h3(bs, ot, 4);                                                                                \
    cx[4] = v6_h3(bs, l1 | l2 << 16, 5);                                                                     \
    cx[5] = v6_h3(bs, pv | ot << 16, 6);                                                                     \
    cx[6] = v6_h3(bs, pv | l1 << 16, 7);                                                                     \
    cx[7] = v6_h3(bs, (uint32_t)((pos) | c << 8), pv + 8);                                                   \
    cx[8] = v6_h3(bs, pv | pv2 << 16, 9);                                                                    \
    cx[9] = v6_h3(bs, l1 | ot << 16, 10);                                                                    \
    cx[10] = v6_h3(bs, (uint32_t)(pos) | l1 << 8, 11);                                                       \
    cx[11] = v6_h3(bs, rf | (uint32_t)M->fhit << 8 | (uint32_t)(pos) << 16, 12);                             \
  }
#define GDONE(bs_, pos, sp)                                                                                  \
  {                                                                                                          \
    uint32_t *H = &M->prv[v6_h3((uint32_t)(c * 2 + bf), (uint32_t)(pos), (bs_) | bfl << 24) >> 16];          \
    *H = *H << 16 | ((v + 1) & 0xffff);                                                                      \
    l2 = l1;                                                                                                 \
    l1 = v + 1;                                                                                              \
    if ((sp) < 65) {                                                                                         \
      t->fin[sp] = (int)(v & 255);                                                                           \
      FHIT(sp)                                                                                               \
    }                                                                                                        \
  }
      v6_zero(t->fin, sizeof t->fin);
      GEN(8, 0) RAWS(f->ampbits, 8) GDONE(8, 0, 0) t->used = v ? 1 : 0;
      if (c < 2) sg[c * 32] = (uint8_t)(v >> (f->ampbits > 6 ? f->ampbits - 6 : 0));
      if (!v) continue;
      GEN(9, 0) RAWS(v6_ilog((uint32_t)f->nb), 9) GDONE(9, 0, 64) if ((int)v >= f->nb) return 0;
      bk = f->books[v];
      for (i = 0, j = 1; i < f->order; i += s->bk[bk].dims, j++) {
        GEN(10 | (uint32_t)bk << 8, i)
        CODS(bk, 10, 0)
        GDONE(10 | (uint32_t)bk << 8, i, i + 1) if (c < 2 && j < 32) sg[c * 32 + j] = (uint8_t)(v & 63);
      }
      nz[c] = 1;
    }
  }
  for (c = any = 0; c < s->ch; c++) any |= nz[c];
  /* the packets whose floors are the nearest: for the classes. A silent packet has none to code */
  M->fkn = 0;
  if (any) {
    int rf[V6_KR], so[V6_KR];
    M->fkn = v6_find(M, sg, 0, kind, cand, V6_FKR, rf, so);
    if (M->fkn) cand = rf[0];
    for (k = 0; k < M->fkn; k++) {
      const uint8_t *b = v6_blob(M, rf[k]);
      int np = M->fnp[k] = M->hp[rf[k] & (V6_HMAX - 1)].np;
      for (c = 0; c < s->ch; c++) M->fkc[k][c] = b + s->ch * 65 + c * np;
    }
    for (c = 0; c < s->ch; c++) M->chit[c] = 4;
  }
  for (i = 0; i < m->steps; i++)
    if (nz[m->mag[i]] || nz[m->ang[i]]) nz[m->mag[i]] = nz[m->ang[i]] = 1;
  for (c = 0; c < s->ch; c++) {
    const int n = M->wr[c];
    v6_zero(M->acc[c], 4 * (size_t)n);
    v6_zero(M->q8[c], (size_t)n);
    v6_zero(M->sc[c], 2 * (size_t)n);
    for (i = 0; i < n; i++) M->cu[c][i] = V6_Z0;
    v6_zero(M->cls[c], (size_t)M->wrc[c]);
    M->wr[c] = M->wrc[c] = 0;
  }
  M->kn = 0;
  M->hr = 128;
  g.bf = bf;
  /* residues: first every class of the packet, then the values */
  {
    struct {
      const V6Res *q;
      int nc, nch, dn[V6_MAXC], chs[V6_MAXC], lb, parts, p0, p1;
    } R[16];
    int nr = 0, r, pp = p;
    for (sm = 0; sm < m->sub; sm++) {
      const V6Res *q = &s->res[m->sres[sm]];
      int nc = 0, any = 0, L = N, le, cpc = s->bk[q->cbook].dims, pc, ps;
      R[nr].q = q;
      R[nr].nch = 1;
      for (c = 0; c < s->ch; c++)
        if (m->mux[c] == sm) {
          R[nr].chs[nc] = c;
          R[nr].dn[nc++] = nz[c];
          any |= nz[c];
        }
      if (!nc || !any) continue;
      if (q->type == 2) {
        L *= nc;
        R[nr].nch = nc;
        nc = 1;
        R[nr].dn[0] = 1;
      }
      R[nr].nc = nc;
      R[nr].lb = q->begin < L ? q->begin : L;
      le = q->end < L ? q->end : L;
      if (le <= R[nr].lb) continue;
      R[nr].parts = (le - R[nr].lb) / q->psz;
      const int parts = R[nr].parts, *dn = R[nr].dn, *chs = R[nr].chs;
      R[nr].p0 = pp;
      for (c = 0; c < nc; c++) {
        j = parts + cpc + 24;
        if (dn[c] && j > M->wrc[chs[c]]) M->wrc[chs[c]] = j < (int)sizeof M->cls[0] ? j : (int)sizeof M->cls[0];
      }
      if (enc) {
        int p2 = pp;
        for (pc = 0; pc < parts;) {
          for (c = 0; c < nc; c++)
            if (dn[c]) {
              uint32_t t = M->cw[c][pc] = y->v[p2++];
              for (j = cpc - 1; j >= 0; j--) {
                M->cls[chs[c]][8 + pc + j] = (uint8_t)(t % (uint32_t)q->ncls);
                t /= (uint32_t)q->ncls;
              }
            }
          for (j = 0; j < cpc && pc < parts; j++, pc++)
            for (c = 0; c < nc; c++)
              if (dn[c]) {
                int b = q->books[M->cls[chs[c]][8 + pc]][0];
                if (b >= 0) p2 += v6_nvec(q, &s->bk[b]);
              }
        }
        for (c = 0; c < nc; c++) v6_zero(M->cls[chs[c]], (size_t)(parts + cpc + 16));
      }
      for (pc = 0; pc < parts; pc += cpc)
        for (c = 0; c < nc; c++)
          if (dn[c]) M->cw[c][pc] = v6_class(M, a, s, q, R[nr].nch, bf, chs[c], pc, M->cw[c][pc]);
      if (a->bad) return 0;
      /* where every symbol of the residue is in the packet; its values now, as the classes are known */
      for (ps = 0; ps < q->npass; ps++)
        for (pc = 0; pc < parts;) {
          if (!ps)
            for (c = 0; c < nc; c++)
              if (dn[c]) {
                if (!enc) {
                  y->v[pp] = M->cw[c][pc];
                  s->yb[pp] = (int16_t)q->cbook;
                }
                pp++;
              }
          for (j = 0; j < cpc && pc < parts; j++, pc++)
            for (c = 0; c < nc; c++)
              if (dn[c]) {
                int b = q->books[M->cls[chs[c]][8 + pc] - 1][ps];
                M->off[ps][chs[c]][pc] = pp;
                if (b >= 0) {
                  int n = v6_nvec(q, &s->bk[b]);
                  if (!enc) {
                    for (i = 0; i < n; i++) s->yb[pp + i] = (int16_t)b;
                  }
                  pp += n;
                }
              }
        }
      R[nr].p1 = pp;
      nr++;
    }
    if (!enc) y->n = pp;
    for (r = 0; r < nr && r < 2; r++) {
      const int w = nr > 1 || (R[r].nc > 1) ? 32 : 64;
      for (c = 0; c < R[r].nc && c < 2 && r + c < 2; c++)
        for (i = 0; i < w && i < R[r].parts; i++)
          sg[64 + (r + c) * 32 + i] = (uint8_t)(M->cls[R[r].chs[c]][8 + i] * 6);
    }
    M->kcur = 0;
    if (any) {
      int sco[V6_KR];
      M->kn = v6_find(M, sg, sg + V6_SGN / 2, kind, cand, V6_KR, M->kref, sco);
      M->hr = !M->kn || sco[0] >= 200 ? 40 : sco[0] < 8 ? 230 : 128;
    }
    for (k = 0; k < M->kn; k++) {
      const V6Kept *h = &M->hp[M->kref[k] & (V6_HMAX - 1)];
      M->kb[k] = (const int8_t *)v6_blob(M, M->kref[k]) + s->ch * (65 + h->np);
      M->kbn[k] = h->n < N ? h->n : N;
      M->kh[k] = 0;
    }
    if (M->kn)
      for (c = 0; c < s->ch; c++) {
        uint16_t *const t = M->tmp;
        int mx = 0, kn = M->kn;
        for (k = 0; k < kn; k++)
          if (M->kbn[k] > mx) mx = M->kbn[k];
        v6_zero(t, 2 * (size_t)mx);
        for (k = 0; k < kn; k++) {
          const int8_t *b = M->kb[k] + c * M->kbn[k];
          const int n = M->kbn[k];
          for (i = 0; i < n; i++) t[i] = (uint16_t)(t[i] + (b[i] < 0 ? -b[i] : b[i]));
        }
        const int32_t mu = 65536 * 32 / kn;
        int16_t *rm = M->rm[c] + V6_PAD;
        for (i = 0; i < mx; i++)
          rm[i] = (int16_t)(t[i] ? v6_lg(M, (int32_t)((uint32_t)t[i] * (uint32_t)mu >> 16)) - 256 : -256);
        for (; i < N + V6_PAD; i++) rm[i] = -256;
      }
    for (r = 0; r < nr; r++) {
      const V6Res *q = R[r].q;
      const int parts = R[r].parts, nc = R[r].nc, nch = R[r].nch, lb = R[r].lb;
      int pc, ps, w;
      g.nch = nch;
      g.psz = q->psz;
      if (nch > 1) v6_copy(g.chs, R[r].chs, sizeof g.chs);
      for (pc = 0; pc < parts; pc++) {
        for (ps = 0; ps < q->npass; ps++)
          for (c = 0; c < nc; c++)
            if (R[r].dn[c]) {
              const int ch = R[r].chs[c], b = q->books[M->cls[ch][8 + pc] - 1][ps];
              if (b < 0) continue;
              const V6Book *bk = &s->bk[b];
              const int cnt = v6_nvec(q, bk), p0 = lb + pc * q->psz,
                        step = q->type == 0 ? q->psz / bk->dims : 1;
              uint32_t *V = y->v + M->off[ps][ch][pc];
              g.book = b;
              g.pass = ps;
              g.posp = g.nzp = 0;
              g.mxp = 0;
              g.ncl = M->cls[ch][9 + pc];
              if (nch == 1) g.chs[0] = ch;
              for (w = 0; w < nch; w++) {
                int to = V6_PAD + v6_p0b(p0 + q->psz, nch) + bk->dims + 1;
                if (to > V6_LW) to = V6_LW;
                if (to > M->wr[g.chs[w]]) M->wr[g.chs[w]] = to;
              }
              for (w = 0; w < cnt; w++) {
                const int pos = q->type == 0 ? p0 + w : p0 + w * bk->dims;
                V[w] =
                    bk->pri ? v6_vec(M, a, bk, V[w], &g, pos, step) : v6_vecg(M, a, bk, V[w], &g, pos, step);
              }
              if (a->bad) return 0;
            }
        /* which of the earlier packets is it the most like, now */
        if (M->kn > 1) {
          const int b0 = v6_p0b(lb + pc * q->psz, nch), b1 = v6_p0b(lb + (pc + 1) * q->psz, nch);
          int bk = 0;
          for (k = 0; k < M->kn; k++) {
            int gg = 0, c2;
            for (c2 = 0; c2 < (nch > 1 ? nch : nc); c2++) {
              const int ch = nch > 1 ? g.chs[c2] : R[r].chs[c2];
              const int8_t *A = M->q8[ch] + V6_PAD, *B = M->kb[k] + ch * M->kbn[k];
              const int e = b1 < M->kbn[k] ? b1 : M->kbn[k];
              gg += v6_likeness(A + b0, B + b0, e - b0);
            }
            M->kh[k] += gg * 16 - M->kh[k] / 8;
            if (M->kh[k] > M->kh[bk]) bk = k;
          }
          if (bk != M->kcur && M->kh[bk] > M->kh[M->kcur] + 32) {
            M->kcur = bk;
            if (M->hr < 128) M->hr = 128;
          }
        }
      }
      for (c = 0; c < nc; c++)
        if (R[r].dn[c]) {
          const int ch = R[r].chs[c];
          v6_copy(M->pcls[bf][ch], M->cls[ch], (size_t)(parts + 24));
          for (pc = 0; pc < parts && pc < 1024; pc++) {
            int e = 0, c2;
            const int b0 = v6_p0b(lb + pc * q->psz, nch), b1 = v6_p0b(lb + (pc + 1) * q->psz, nch);
            for (c2 = 0; c2 < nch; c2++) {
              const int32_t *A = M->acc[nch > 1 ? g.chs[c2] : ch] + V6_PAD;
              for (j = b0; j < b1; j++) e += v6_iab(A[j]);
            }
            M->pe[bf][ch][pc] = e;
          }
        }
    }
    p = pp;
  }
  if (enc && p != y->n) return 0;
  M->credit = v6_clp(M->credit + V6_CRPK + V6_CRSYM * p, 0, V6_CRMAX);
  /* the packet becomes the last one, and is kept */
  for (c = 0; c < s->ch; c++) {
    int16_t *fa = M->fa[bf][c] + V6_PAD;
    const uint8_t *cv = M->curve[c];
    {
      const int n = M->wr[c] < N + V6_PAD ? M->wr[c] : N + V6_PAD, o = M->wrp[bf][c];
      v6_copy(M->pq[bf][c], M->cu[c], 2 * (size_t)n);
      for (i = n; i < o && i < N + V6_PAD; i++) M->pq[bf][c][i] = V6_Z0;
      M->wrp[bf][c] = o > N + V6_PAD ? o : n;
    }
    if (!M->fl[c].used && !M->wr[c]) { /* silent: they go to 0 */
      int16_t *fx = M->fx[bf][c] + V6_PAD, z = 0;
      if (M->rest[bf][c] >= N) continue;
      for (i = 0; i < N; i++) {
        fa[i] = (int16_t)(fa[i] + ((int16_t)-fa[i] >> 3));
        fx[i] = (int16_t)(fa[i] >> 3);
        z |= fa[i];
      }
      if (!z) M->rest[bf][c] = N;
    } else {
      M->rest[bf][c] = 0;
      const int16_t *sc = M->sc[c] + V6_PAD;
      int16_t *fx = M->fx[bf][c] + V6_PAD;
      for (i = 0; i < N; i++) {
        const int16_t x = (int16_t)(sc[i] < 0 ? -sc[i] : sc[i]),
                      L = (int16_t)((x + (x ? 128 : 0) + FLV(cv[i])) * 8),
                      t = (int16_t)(fa[i] + ((int16_t)(L - fa[i]) >> 3));
        fa[i] = t;
        fx[i] = (int16_t)(t >> 3);
      }
    }
  }
  {
    int np = 0, n = 0, h = M->nh & (V6_HMAX - 1), len;
    uint8_t *b;
    for (c = 0; c < s->ch; c++)
      if (M->wr[c] - V6_PAD > n) n = M->wr[c] - V6_PAD;
    n = n < N ? (n + 31) & ~31 : N;
    for (; n > 0; n -= 32) {
      int any = 0;
      for (c = 0; c < s->ch; c++)
        for (i = n - 32; i < n; i++) any |= M->q8[c][V6_PAD + i];
      if (any) break;
    }
    if (n < 0) n = 0;
    for (c = 0; c < s->ch; c++) {
      int e = v6_clp(M->wrc[c], 0, V6_CLSN);
      while (e > 0 && !M->cls[c][7 + e]) e--;
      if (e > np) np = e;
    }
    len = s->ch * (65 + np + n);
    if ((M->head & ((1u << V6_RINGB) - 1)) + (uint32_t)len > (1u << V6_RINGB))
      M->head = (M->head | ((1u << V6_RINGB) - 1)) + 1;
    M->hp[h].off = M->head;
    M->hp[h].n = n;
    M->hp[h].np = np;
    b = M->ring + (M->head & ((1u << V6_RINGB) - 1));
    M->head += (uint32_t)len;
    v6_copy(M->sig[h], sg, V6_SGN / 2);
    v6_copy(M->sic[h], sg + V6_SGN / 2, V6_SGN / 2);
    M->hk[h] = (uint8_t)kind;
    for (c = 0; c < s->ch; c++, b += 65)
      for (i = 0; i < 65; i++) b[i] = M->fl[c].used ? (uint8_t)M->fl[c].fin[i] : 0;
    for (c = 0; c < s->ch; c++, b += np) v6_copy(b, M->cls[c] + 8, (size_t)np);
    for (c = 0; c < s->ch; c++, b += n) v6_copy(b, M->q8[c] + V6_PAD, (size_t)n);
    M->rlast = M->kn ? M->kref[M->kcur] : any ? -1 : cand;
    M->nh++;
    if (M->hlo < M->nh - V6_HMAX + 1) M->hlo = M->nh - V6_HMAX + 1;
    while (M->hlo < M->nh && M->head - M->hp[M->hlo & (V6_HMAX - 1)].off > (1u << V6_RINGB)) M->hlo++;
  }
  return !a->bad;
}
/* the packet's end: nearly always the bits to the byte's end, zeros */
static void v6_tail(V6M *M, ArCore *a, const uint8_t *p, int64_t at, int64_t *tail)
{
  uint32_t cx[V6_OC];
  int i, std = 1;
  int64_t k, t = *tail;
  const int pad = (int)(-at & 7);
  if (a->enc) {
    std = t == pad;
    for (k = 0; std && k < t; k++)
      if (p[(at + k) >> 3] >> ((at + k) & 7) & 1) std = 0;
  }
  for (i = 0; i < V6_OC; i++) cx[i] = v6_h3(12, (uint32_t)i, 3);
  std = (int)v6_oraw(M, a, (uint32_t)std, 1, 12, cx);
  if (std) {
    *tail = -pad;
    return;
  }
  for (i = 0; i < V6_OC; i++) cx[i] = v6_h3(13, (uint32_t)i, 3);
  *tail = v6_oraw(M, a, (uint32_t)t, 24, 13, cx);
}
static uint32_t v6_tbits(V6M *M, ArCore *a, uint32_t v, int nb, uint32_t last)
{
  uint32_t cx[V6_OC];
  int i;
  for (i = 0; i < V6_OC; i++) cx[i] = v6_h3(14, (uint32_t)i, last & ((1u << i) - 1));
  return v6_oraw(M, a, v, nb, 14, cx);
}
static int v6_bw(V6M *M, int64_t *pos, uint32_t v, int n)
{
  int64_t by = *pos >> 3;
  uint64_t w = (uint64_t)v << (*pos & 7);
  int i, k = (int)(*pos & 7) + n;
  if (by + 8 > (int64_t)sizeof M->out) return 0;
  for (i = 0; k > 0; i++, k -= 8, w >>= 8) M->out[by + i] |= (uint8_t)w;
  *pos += n;
  return 1;
}

/* ---- what poavb6.pas calls ---- */
int64_t poa_v6_size(void) { return sizeof(V6M); }
void poa_v6_init(uint8_t *m) { v6_init((V6M *)m); } /* m: zeros, aligned to 64 */
void poa_v6_reset(uint8_t *m) { v6_reset((V6M *)m); } /* m: after any calls, as after poa_v6_init */

/* A stream's two headers into mem (cap bytes, zeros, aligned to 16): 1 when its packets can be coded, 0 when
   they cannot, -1 when mem is too small. */
int32_t poa_v6_setup(const uint8_t *m, uint8_t *mem, int64_t cap, const uint8_t *id, int32_t idn,
                     const uint8_t *su, int32_t sun)
{
  const V6M *M = (const V6M *)m;
  V6Setup *s = (V6Setup *)mem;
  int64_t left = 1 << 23;
  int i;
  if (cap < (int64_t)sizeof(V6Setup)) return -1;
  s->cap = cap;
  s->at = (sizeof(V6Setup) + 15) & ~(int64_t)15;
  if (sun > 1 << 24 || !v6_ident(s, id, idn) || !v6_setup(s, su, sun) || !v6_ok(s)) goto no;
  for (i = 0; i < s->nbooks; i++)
    if (s->bk[i].grid && !v6_prior(M, s, &s->bk[i], &left)) goto no;
  for (i = 0; i < s->nres; i++)
  {
    V6Res *q = &s->res[i];
    int j, k;
    for (j = 0; j < i && (s->res[j].cbook != q->cbook || s->res[j].ncls != q->ncls); j++) {}
    if (j == i) {
      if (!v6_classpri(M, s, q)) goto no;
      continue;
    }
    q->nb = s->res[j].nb;
    for (k = 0; k < 8; k++) q->cpri[k] = s->res[j].cpri[k];
  }
  if (!v6_room(s)) goto no;
  return 1;
no:
  return s->lack ? -1 : 0;
}
/* how much of mem the last setup took */
int64_t poa_v6_used(const uint8_t *mem) { return ((const V6Setup *)mem)->at; }
/* encoding: 0, or the most bytes the packet takes when poa_v6_encode codes it */
int32_t poa_v6_check(uint8_t *mem, const uint8_t *p, int32_t n)
{
  V6Setup *s = (V6Setup *)mem;
  if (n < 1 || n > V6_MAXPK || !v6_parse(s, p, n)) return 0;
  return (int32_t)s->y.room;
}
int32_t poa_v6_encode(uint8_t *m, uint8_t *mem, ArCore *a, const uint8_t *p, int32_t n)
{
  V6M *M = (V6M *)m;
  V6Setup *s = (V6Setup *)mem;
  const int64_t at = s->y.tail;
  int64_t t = (int64_t)n * 8 - at, k;
  uint32_t l = 0;
  if (!v6_packet(M, a, s)) return 0;
  v6_tail(M, a, p, at, &t);
  for (k = 0; k < t; k += 8) {
    int j, nb = t - k < 8 ? (int)(t - k) : 8;
    uint32_t v = 0;
    for (j = 0; j < nb; j++) v |= (uint32_t)(p[(at + k + j) >> 3] >> ((at + k + j) & 7) & 1) << j;
    l = l << 8 | v6_tbits(M, a, v, nb, l);
  }
  return 1;
}
/* decoding: the bytes of the packet, which *out has until the next call; -1: damaged (the model cannot go on) */
int32_t poa_v6_decode(uint8_t *m, uint8_t *mem, ArCore *a, const uint8_t **out)
{
  V6M *M = (V6M *)m;
  V6Setup *s = (V6Setup *)mem;
  int64_t pos = 1, t = 0, k;
  int i;
  uint32_t l = 0;
  v6_zero(M->out, M->pend);
  M->pend = 0;
  if (!v6_packet(M, a, s)) return -1;
  M->pend = sizeof M->out; /* until the end is known */
  for (i = 0; i < s->y.n; i++) {
    const uint32_t v = s->y.v[i];
    const int b = s->yb[i];
    int n = -1 - b;
    uint32_t w = v;
    if (b >= 0) {
      const V6Book *q = &s->bk[b];
      if (v >= (uint32_t)q->entries || !(n = q->len[v])) return -1;
      w = q->rev[v];
    }
    if (!v6_bw(M, &pos, w, n)) return -1;
  }
  v6_tail(M, a, 0, pos, &t);
  if (t <= 0) pos -= t;
  else
    for (k = 0; k < t; k += 8) {
      const int nb = t - k < 8 ? (int)(t - k) : 8;
      const uint32_t v = v6_tbits(M, a, 0, nb, l);
      l = l << 8 | v;
      if (a->bad || !v6_bw(M, &pos, v, nb)) return -1;
    }
  if (a->bad || (pos & 7) || pos > (int64_t)V6_MAXPK * 8) return -1;
  M->pend = pos >> 3;
  *out = M->out;
  return (int32_t)M->pend;
}
