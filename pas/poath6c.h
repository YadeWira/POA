/* The contexts of the Theora model (see poath6m.h) */
#define T6D_HEAD 0
#define T6D_HIDX 1024
#define T6D_VX 4096 /* the bits below a value's class */
#define T6D_SPLIT 6000
#define T6S_OTHER 3584 /* weight sets past the coefficients' */

/* a decision of the frame's side information: cx, T6_NC contexts; k, a kind
   (0..31) with 16 nodes; num: numeric inputs */
static inline void t6_oline(T6Model *m, uint32_t **ln, const uint32_t *cx, int32_t kind)
{
  int32_t i;
  for (i = 0; i < T6_NC; i++) ln[i] = t6_line(m, i, 0x10000000u + (uint32_t)kind * 16 + (uint32_t)i, cx[i]);
}
static int32_t t6_obit(T6Model *m, ArCore *a, int32_t bit, int16_t *st, uint32_t *const *ln, int32_t kind,
                       int32_t node, int32_t c2, int32_t c3)
{
  int32_t cs[4];
#define K3(x) ((x) > 3 ? 3 : (x))
#define K7(x) ((x) > 7 ? 7 : (x))
  cs[0] = T6S_OTHER + kind * 16 + node;
  cs[1] = T6S_OTHER + ((kind & 7) * 64 + (c2 & 15) * 4 + (node & 3));
  cs[2] = T6S_OTHER + ((kind & 7) * 64 + (c3 & 15) * 4 + (node & 3));
  cs[3] = cs[0];
  st[T6_NC] = 256;
  return T6_BITM(m, a, bit, st, ln, node, cs, 8 + (kind & 7));
}

static void t6_flags(T6 *t, ArCore *a)
{
  T6Model *m = t->m;
  int32_t p, s = 0, x, y, i, k;
  uint32_t cx[8] = {0}, *ln[T6_NC];
  int16_t st[T6_NI] __attribute__((aligned(64)));
  for (i = 0; i < T6_NI; i++) st[i] = 0;
  /* the super blocks */
  for (p = 0; p < 3; p++) {
    int32_t w = (t->nhf[p] + 3) >> 2, h = (t->nvf[p] + 3) >> 2;
    for (y = 0; y < h; y++)
      for (x = 0; x < w; x++, s++) {
        int32_t L = x ? t->sbf[s - 1] : 3, U = y ? t->sbf[s - w] : 3, D = x && y ? t->sbf[s - w - 1] : 3,
                R = y && x + 1 < w ? t->sbf[s - w + 1] : 3;
        const uint8_t *q = m->psbf + s;
        int32_t P = q[0],
                pn = (x ? q[-1] : 0) + (x + 1 < w ? q[1] : 0) + (y ? q[-w] : 0) + (y + 1 < h ? q[w] : 0),
                lu = 0;
        if (p) {
          int32_t lw = (t->nhf[0] + 3) >> 2, lh = (t->nvf[0] + 3) >> 2, sx = t->nhf[0] > t->nhf[p],
                  sy = t->nvf[0] > t->nvf[p], a1, b1;
          for (a1 = y << sy; a1 < (y + 1) << sy && a1 < lh; a1++)
            for (b1 = x << sx; b1 < (x + 1) << sx && b1 < lw; b1++) lu += t->sbf[a1 * lw + b1];
          if (p == 2) lu = lu * 3 + t->sbf[s - t->nsb[1]];
        }
        cx[0] = (uint32_t)(L * 4 + U) | (uint32_t)(!!p) << 8;
        cx[1] = (uint32_t)(P * 16 + pn) | (uint32_t)(!!p) << 8;
        cx[2] = (uint32_t)(((L * 4 + U) * 4 + D) * 4 + R) | (uint32_t)P << 10 | (uint32_t)(!!p) << 9;
        cx[3] = (uint32_t)lu * 4 + (uint32_t)p;
        cx[4] = (uint32_t)(lu * 4 + p) * 16 + (uint32_t)(L * 4 + U);
        cx[5] = (uint32_t)(lu * 4 + p) * 64 + (uint32_t)(P * 16 + pn);
        t6_oline(m, ln, cx, 0 + !!p);
        st[8] = (int16_t)((L - 1) * 128);
        st[9] = (int16_t)((U - 1) * 128);
        st[10] = (int16_t)((P - 1) * 128);
        st[11] = (int16_t)(pn * 32 - 128);
        st[12] = (int16_t)(lu * 32 - 128);
        k = a->enc ? t->sbf[s] : 0;
        k = !t6_obit(m, a, k > 0, st, ln, !!p, 1, L, P) ? 0 : 1 + t6_obit(m, a, k > 1, st, ln, !!p, 2, L, P);
        t->sbf[s] = (uint8_t)k;
      }
  }
  /* the blocks of those partly coded, in the stream's order: its runs have
     a price, which the encoder weighs; 2: not known yet */
  for (s = 0; s < t->nsbs; s++)
    for (i = 0; i < 16; i++) {
      k = t->sbmap[s * 16 + i];
      if (k < 0) continue;
      if (t->sbf[s] != 1) t->coded[k] = t->sbf[s] >> 1;
      else t->coded[k] |= 2;
    }
  for (i = 0; i < T6_NI; i++) st[i] = 0;
  {
    int32_t run = 0, was = 0, r0 = 0, r1 = 0;
    for (p = 0; p < 3; p++) {
      const int32_t w = t->nhf[p], h = t->nvf[p], sx = t->nhf[0] > w, sy = t->nvf[0] > h;
      const int32_t sw = (w + 3) >> 2;
      int32_t sx0 = 0, sy0 = 0; /* the super block's place */
      for (s = t->sb0[p]; s < t->sb0[p] + t->nsb[p]; s++, sx0++) {
        if (sx0 == sw) {
          sx0 = 0;
          sy0++;
        }
        if (t->sbf[s] == 1)
          for (i = 0; i < 16; i++) {
            static const int8_t OX[8] = {-1, 0, 1, 0, -1, 1, -1, 1}, OY[8] = {0, -1, 0, 1, -1, -1, 1, 1};
            static const int16_t TV[3] = {-128, 128, 0};
            static const uint8_t HX[16] = {0, 1, 1, 0, 0, 0, 1, 1, 2, 2, 3, 3, 3, 2, 2, 3},
                                 HY[16] = {0, 0, 1, 1, 2, 3, 3, 2, 2, 3, 3, 2, 1, 1, 0, 0};
            const int32_t f = t->sbmap[s * 16 + i];
            int32_t n = 0, kn = 0, nx = 0, nd = 0, lu = 0, i2, r2, P, hi, in;
            uint8_t *c = t->coded + f;
            const uint8_t *q = m->pcoded + f;
            uint32_t nb = 0, ty = (uint32_t)!!p;
            if (f < 0) continue;
            x = sx0 * 4 + HX[i];
            y = sy0 * 4 + HY[i];
            in = x > 0 && y > 0 && x + 1 < w && y + 1 < h;
            for (k = 0; k < 8; k++) {
              int32_t X = x + OX[k], Y = y + OY[k], v = 2, o = OY[k] * w + OX[k];
              if (in || (X >= 0 && Y >= 0 && X < w && Y < h)) {
                v = c[o] - (c[o] == 3);
                if (k < 4) nx += q[o] & 1;
                else nd += q[o] & 1;
              }
              kn += 1 - (v >> 1);
              n += v & 1;
              st[8 + k] = TV[v];
              nb = nb * 3 + (uint32_t)v;
            }
            P = q[0] & 1;
            hi = q[0];
            if (p) {
              int32_t X = x << sx, Y = y << sy;
              const uint8_t *l = t->coded + Y * t->nhf[0] + X;
              for (k = 0; k <= sy; k++)
                for (i2 = 0; i2 <= sx; i2++) lu += l[k * t->nhf[0] + i2];
              if (p == 2) lu += 5 + 5 * c[-w * h];
            }
            r2 = run < 11 ? run : run < 15 ? 11 : run < 30 ? 12 : 13;
            {
              int32_t pe = m->eob[f], z = P * 16 + nx * 2 + (nd > 1);
              pe = pe > 3 ? 3 : pe;
              cx[0] = nb;
              cx[1] = nb / 81 | (uint32_t)lu << 8 | ty << 16;
              cx[2] = nb / 81 | (uint32_t)z << 8 | (uint32_t)(hi >> 1 & 7) << 12 | ty << 16;
              cx[3] = (uint32_t)pe | (uint32_t)z << 2 | (uint32_t)n << 8 | ty << 12;
              cx[4] = (uint32_t)(was << 5 | run) | (uint32_t)(n * 2 > kn) << 6 | (uint32_t)i << 8 |
                      (uint32_t)P << 16 | ty << 28;
              cx[5] = (uint32_t)(z | lu << 8 | n << 12) | ty << 16;
              t6_oline(m, ln, cx, 2 + !!p);
            }
            st[16] = (int16_t)(P * 256 - 128);
            st[17] = (int16_t)(nx * 64 - 128);
            st[18] = (int16_t)(nd * 64 - 128);
            st[19] = (int16_t)(p ? (lu % 5) * 64 - 128 : 0);
            st[20] = (int16_t)(p == 2 ? c[-w * h] * 256 - 128 : 0);
            st[21] = (int16_t)(was ? 128 : -128);
            st[22] = (int16_t)(was ? r2 * 16 : -r2 * 16);
            k = t6_obit(m, a, *c & 1, st, ln, 2 + !!p, 0, kn ? n * 7 / kn * 2 + P : P,
                        nx * 3 + (lu % 5 + 1) / 2);
            *c = (uint8_t)k;
            if (k == was) run += run < 31;
            else {
              r1 = r0;
              r0 = run;
              run = 1;
            }
            was = k;
          }
      }
    }
  }
}

/* a signed difference within +-63 */
static int32_t t6_mvd(T6Model *m, ArCore *a, int32_t v, int16_t *st, const uint32_t *cx, int32_t kind,
                      int32_t c2, int32_t c3)
{
  uint32_t *ln[T6_NC];
  int32_t k = 0, j, s, u = v < 0 ? -v : v;
  t6_oline(m, ln, cx, kind);
  if (!t6_obit(m, a, u > 0, st, ln, kind, 0, c2, c3)) return 0;
  s = t6_obit(m, a, v < 0, st, ln, kind, 1, c2, c3);
  while (k < 10 && t6_obit(m, a, u >= T6_VB[k + 1], st, ln, kind, 2 + k, c2, c3)) k++;
  j = T6_VX[k];
  if (j) j = t6_dirs(m, a, u - T6_VB[k], j, 512 + k * 16, 5);
  u = T6_VB[k] + j;
  return s ? -u : u;
}
static inline int32_t t6_med(int32_t a, int32_t b, int32_t c)
{ return a < b ? (b < c ? b : a < c ? c : a) : (a < c ? a : b < c ? c : b); }

static void t6_modes(T6 *t, ArCore *a)
{
  T6Model *m = t->m;
  int32_t i, j, k, w = t->mbw, l1[2] = {0, 0}, l2[2] = {0, 0}, g[2] = {0, 0}, W = t->nhf[0];
  uint32_t cx[8] = {0}, *ln[T6_NC];
  int16_t st[T6_NI] __attribute__((aligned(64)));
  uint8_t *done = t->next; /* free until the tokens; one per macro block */
  for (i = 0; i < T6_NI; i++) st[i] = 0;
  for (i = 0; i < t->nmbs; i++) done[i] = 0;
  for (j = 0; j < t->nmbs; j++) {
    int32_t x, y, f, nb[4], pm, v, n = 0, mo, px[4], py[4], q = 0, d;
    int8_t *mv;
    int32_t mx = 0, my = 0, lx;
    i = t->mbord[j];
    x = i % w;
    y = i / w;
    f = y * 2 * W + x * 2;
    mv = m->bmv + f * 2;
    pm = m->pmode[i] & 15;
    if (pm > 7) pm = 8;
    n = t->coded[f] + t->coded[f + 1] + t->coded[f + W] + t->coded[f + W + 1];
    done[i] = 1;
    if (!n) {
      t->mode[i] = 255;
      for (k = 0; k < 4; k++) {
        d = (T6_BY[k] * W + T6_BX[k]) * 2;
        mv[d] = mv[d + 1] = 0;
      }
      continue;
    }
#define T6NB(q, C, o) nb[q] = (C) && done[i + (o)] ? (t->mode[i + (o)] > 7 ? 8 : t->mode[i + (o)]) : 9;
    T6NB(0, x > 0, -1)
    T6NB(1, y > 0, -w) T6NB(2, y > 0 && x > 0, -w - 1) T6NB(3, y > 0 && x + 1 < w, -w + 1) if (nb[3] == 9)
    { T6NB(3, x + 1 < w, 1) }
    if (nb[0] == 9 && x + 1 < w) { T6NB(0, 1, 1) }
    /* the vectors around: left, above, above right (or left) */
    for (k = 0; k < 4; k++) {
      static const int8_t OX[4] = {-1, 0, 2, -1}, OY[4] = {0, -1, -1, -1};
      int32_t X = x * 2 + OX[k], Y = y * 2 + OY[k];
      if (X >= 0 && Y >= 0 && X < W && done[(Y >> 1) * w + (X >> 1)] &&
          t->mode[(Y >> 1) * w + (X >> 1)] != 1) {
        px[q] = m->bmv[(Y * W + X) * 2];
        py[q] = m->bmv[(Y * W + X) * 2 + 1];
        q++;
      }
    }
    if (!q) {
      px[0] = l1[0];
      py[0] = l1[1];
    }
    if (q < 2) {
      px[1] = px[0];
      py[1] = py[0];
    }
    if (q < 3) {
      px[2] = l1[0];
      py[2] = l1[1];
    }
    {
      const int32_t ex = t6_med(px[0], px[1], px[2]), ey = t6_med(py[0], py[1], py[2]);
      lx = (!l1[0] && !l1[1]) | (!l2[0] && !l2[1]) << 1 | (l1[0] == l2[0] && l1[1] == l2[1]) << 2 |
           (ex == l1[0] && ey == l1[1]) << 3 | (ex == l2[0] && ey == l2[1]) << 4 | (!ex && !ey) << 5;
    }
    cx[0] = (uint32_t)(nb[0] * 10 + nb[1]);
    cx[1] = (uint32_t)(pm * 16 + n) | (uint32_t)t->scheme << 8;
    cx[2] = (uint32_t)((nb[0] * 10 + nb[1]) * 10 + pm);
    cx[3] = (uint32_t)((nb[2] * 10 + nb[3]) * 10 + nb[0]);
    cx[4] = (uint32_t)(lx * 10 + nb[0]) | (uint32_t)n << 12;
    cx[5] = (uint32_t)(t->scheme * 8 + n);
    t6_oline(m, ln, cx, 4);
    v = a->enc ? t->mode[i] : 0;
    for (k = 2, mo = 1; k >= 0; k--) mo = mo * 2 + t6_obit(m, a, (v >> k) & 1, st, ln, 4, mo, nb[0], nb[1]);
    t->mode[i] = (uint8_t)(mo &= 7);
    if (mo == 2 || mo == 6 || mo == 7) {
      int32_t b, pmx = mv[0], pmy = mv[1], sp, first = 1;
      for (b = 0; b < (mo == 7 ? 4 : 1); b++) {
        int32_t ex, ey, dx, dy, F = f + T6_BY[b] * W + T6_BX[b];
        int8_t *o = mo == 7 ? t->mv + F * 2 : t->mbmv + i * 2;
        if (mo == 7 && !t->coded[F]) {
          o[0] = o[1] = 0;
          mv[(F - f) * 2] = mv[(F - f) * 2 + 1] = 0;
          continue;
        }
        if (mo == 6) {
          ex = g[0];
          ey = g[1];
        } else if (b) {
          ex = l1[0];
          ey = l1[1];
        } else {
          ex = t6_med(px[0], px[1], px[2]);
          ey = t6_med(py[0], py[1], py[2]);
        }
        sp = iabs(px[0] - px[1]) + iabs(py[0] - py[1]);
        sp = t6_ml(sp);
        dx = a->enc ? o[0] - ex : 0;
        dy = a->enc ? o[1] - ey : 0;
#define T6MVX(E, P, O, L, V)                                                                                 \
  cx[0] = (uint32_t)(mo * 8 + sp * 64);                                                                      \
  cx[1] = (uint32_t)(E) + 200;                                                                               \
  cx[2] = (uint32_t)((P) - (E) + 128) | (uint32_t)mo << 9;                                                   \
  cx[3] = (uint32_t)(O) + 200 + (uint32_t)(mo == 7) * 512;                                                   \
  cx[4] = (uint32_t)((L) - (E) + 128);                                                                       \
  cx[5] = (uint32_t)(V[0] - (E) + 128) * 256 + (uint32_t)(V[1] - (E) + 128);
        T6MVX(ex, pmx, sp, l1[0], px) dx = t6_mvd(m, a, dx, st, cx, 5, sp, mo);
        T6MVX(ey, pmy, dx * 16 + 1024, l1[1], py) dy = t6_mvd(m, a, dy, st, cx, 6, sp, t6_ml(iabs(dx)));
        ex = t6_cl(ex + dx, 31);
        ey = t6_cl(ey + dy, 31);
        o[0] = (int8_t)ex;
        o[1] = (int8_t)ey;
        if (mo != 6) {
          if (first) {
            l2[0] = l1[0];
            l2[1] = l1[1];
            first = 0;
          }
          l1[0] = ex;
          l1[1] = ey;
          if (mo == 7) {
            mv[(F - f) * 2] = (int8_t)ex;
            mv[(F - f) * 2 + 1] = (int8_t)ey;
          }
        } else {
          g[0] = ex;
          g[1] = ey;
        }
        mx = ex;
        my = ey;
      }
    } else if (mo == 3) {
      mx = l1[0];
      my = l1[1];
    } else if (mo == 4) {
      mx = l2[0];
      my = l2[1];
      l2[0] = l1[0];
      l2[1] = l1[1];
      l1[0] = mx;
      l1[1] = my;
    }
    if (mo != 7)
      for (k = 0; k < 4; k++) {
        d = (T6_BY[k] * W + T6_BX[k]) * 2;
        mv[d] = (int8_t)mx;
        mv[d + 1] = (int8_t)my;
      }
  }
}

static void t6_qiis(T6 *t, ArCore *a)
{
  T6Model *m = t->m;
  int32_t p, x, y, k, i, j, mbs, was = 0, run = 0, w2 = 0, r0 = 0, r1 = 0, h2 = 0;
  uint32_t cx[8] = {0}, *ln[T6_NC];
  int16_t st[T6_NI] __attribute__((aligned(64)));
  t6_mklist(t);
  if (t->nqis < 2) {
    for (i = 0; i < t->ncoded; i++) t->qii[t->list[i]] = 0;
    return;
  }
  for (i = 0; i < T6_NI; i++) st[i] = 0;
  for (i = 0; i < t->nfrags; i++) t->next[i] = 3;
  for (p = 0, j = 0; p < 3; p++) {
    const int32_t w = t->nhf[p], h = t->nvf[p], sx = t->nhf[0] > w, sy = t->nvf[0] > h;
    for (i = 0; i < t->np[p]; i++, j++) {
      const int32_t f = t->list[j];
      uint8_t *q = t->next + f;
      int32_t L, U, R, D, P, lu = 0, md, r2, n1;
      y = (f - t->f0[p]) / w;
      x = (f - t->f0[p]) - y * w;
      L = x ? q[-1] : 3;
      U = y ? q[-w] : 3;
      R = x + 1 < w ? q[1] : 3;
      D = y + 1 < h ? q[w] : 3;
      P = m->pcoded[f] & 1 ? m->pqii[f] : 3;
      n1 = (L == 1 || L == 2) + (U == 1 || U == 2) + (R == 1 || R == 2) + (D == 1 || D == 2);
      mbs = ((y << sy) >> 1) * t->mbw + ((x << sx) >> 1);
      md = t->mode[mbs] & 15;
      if (p) {
        lu = t->next[((y << sy) * t->nhf[0]) + (x << sx)] + 1;
        if (p == 2) lu = lu * 4 + t->next[f - w * h];
      }
      r2 = run < 6 ? run : run < 10 ? 6 : run < 18 ? 7 : run < 34 ? 8 : 9;
      cx[0] = (uint32_t)(was * 16 + r2) | (uint32_t)r0 << 8 | (uint32_t)r1 << 14 |
              (uint32_t)(run > 63 ? 63 : run) << 24;
      cx[1] = (uint32_t)(was * 16 + r2) | (uint32_t)(h2 & 255) << 8;
      cx[2] = (uint32_t)(P * 16 + md) | (uint32_t)was << 8;
      cx[3] = (uint32_t)(lu * 4 + p) | (uint32_t)was << 8;
      cx[4] = (uint32_t)((r2 * 4 + n1) * 4 + was) | (uint32_t)P << 8;
      cx[5] = (uint32_t)(((L * 4 + U) * 4 + D) * 4 + R) | (uint32_t)was << 8;
      for (k = 0; k < T6_NC; k++) cx[k] = cx[k] * 4 + t->nqis;
      t6_oline(m, ln, cx, 7);
      st[8] = (int16_t)(was ? 256 : -256);
      st[9] = (int16_t)(was ? r2 * 32 : -r2 * 32);
      st[10] = (int16_t)(n1 * 64 - 64);
      st[11] = (int16_t)(P == 3 ? 0 : P ? 128 : -128);
      k = a->enc ? t->qii[f] : 0;
      k = t6_obit(m, a, k > 0, st, ln, 7, 1, was * 4 + (r2 >> 2), P)
              ? (t->nqis > 2 ? 1 + t6_obit(m, a, k > 1, st, ln, 7, 2, w2 * 4 + (r2 >> 2), P) : 1)
              : 0;
      *q = t->qii[f] = (uint8_t)k;
      if ((k > 0) == was) run++;
      else {
        r1 = r0;
        r0 = run > 63 ? 63 : run;
        run = 1;
      }
      was = k > 0;
      if (k) w2 = k;
      h2 = h2 * 4 + k;
    }
  }
}

/* ---- the blocks ---- */
static const int8_t T6Z0[64] = {0};
static const uint8_t T6_G[64] = {/* zigzag -> a grid of 10 a row with two empty rows and columns before */
                                 22, 23, 32, 42, 33, 24, 25, 34, 43, 52, 62, 53, 44, 35, 26, 27,
                                 36, 45, 54, 63, 72, 82, 73, 64, 55, 46, 37, 28, 29, 38, 47, 56,
                                 65, 74, 83, 92, 93, 84, 75, 66, 57, 48, 39, 49, 58, 67, 76, 85,
                                 94, 95, 86, 77, 68, 59, 69, 78, 87, 96, 97, 88, 79, 89, 98, 99};

static const int16_t T6_CL[129] = {/* what is up to 16 away, times 26, from -64 */
    -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416,
    -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416,
    -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416, -416,
    -416, -390, -364, -338, -312, -286, -260, -234, -208, -182, -156, -130, -104, -78, -52, -26,
    0, 26, 52, 78, 104, 130, 156, 182, 208, 234, 260, 286, 312, 338, 364, 390,
    416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416,
    416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416,
    416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416, 416,
    416};
/* the token of a value of 1 to 6 and its sign */
#define T6V(v) (uint16_t)((v) + 10), (uint16_t)((v) + 10 | 32)
static const uint16_t T6_VT[14] = {0, 0, 9, 10, 11, 12, T6V(3), T6V(4), T6V(5), T6V(6)};
/* the DCT of eight rows of small values, shifted up by n and back */
static inline void t6_fdct(int16_t *o, tv *r, int32_t n)
{
  int32_t i;
  for (i = 0; i < 8; i++) r[i] = tv_sll(r[i], n);
  t6_fdct1(r);
  tv_tr(r);
  t6_fdct1(r);
  tv_tr(r);
  for (i = 0; i < 8; i++) tv_st(o + i * 8, tv_sra(r[i], n));
}
/* |F| * 8 over the quantizers */
static inline void t6_quot(uint16_t *o, const int16_t *F, const uint16_t *qn)
{
  int32_t i;
#if POA_SSE2
  for (i = 0; i < 64; i += 8) {
    __m128i v = tv_ld(F + i);
    v = _mm_max_epi16(v, _mm_sub_epi16(_mm_setzero_si128(), v));
    _mm_storeu_si128((__m128i *)(o + i), _mm_mulhi_epu16(_mm_slli_epi16(v, 3), tv_ld(qn + i)));
  }
#else
  for (i = 0; i < 64; i++) {
    int32_t v = F[i] < 0 ? (int16_t)-F[i] : F[i];
    o[i] = (uint16_t)((uint32_t)(uint16_t)(v << 3) * qn[i] >> 16);
  }
#endif
}
/* magnitudes around: A = |l| + |u|, B = 2 A + |ul| + |ur|, V = |v| */
static inline void t6_around(uint16_t *A, uint16_t *B, uint8_t *V, const int8_t *l, const int8_t *u,
                             const int8_t *ul, const int8_t *ur, const int8_t *v)
{
  int32_t i;
#if POA_SSE2
  const __m128i z = _mm_setzero_si128();
#define T6ABS(p)                                                                                             \
  ({                                                                                                         \
    __m128i x_ = _mm_loadu_si128((const __m128i *)((p) + i)), g_ = _mm_cmpgt_epi8(z, x_);                    \
    _mm_sub_epi8(_mm_xor_si128(x_, g_), g_);                                                                 \
  })
  for (i = 0; i < 64; i += 16) {
    __m128i a = T6ABS(l), b = T6ABS(u), c = T6ABS(ul), d = T6ABS(ur), e = T6ABS(v), h;
    a = _mm_add_epi8(a, b);
    c = _mm_add_epi8(c, d);
    _mm_storeu_si128((__m128i *)(V + i), e);
    h = _mm_unpacklo_epi8(a, z);
    _mm_storeu_si128((__m128i *)(A + i), h);
    _mm_storeu_si128((__m128i *)(B + i), _mm_add_epi16(_mm_slli_epi16(h, 1), _mm_unpacklo_epi8(c, z)));
    h = _mm_unpackhi_epi8(a, z);
    _mm_storeu_si128((__m128i *)(A + i + 8), h);
    _mm_storeu_si128((__m128i *)(B + i + 8), _mm_add_epi16(_mm_slli_epi16(h, 1), _mm_unpackhi_epi8(c, z)));
  }
#else
  for (i = 0; i < 64; i++) {
    A[i] = (uint16_t)(iabs(l[i]) + iabs(u[i]));
    B[i] = (uint16_t)(2 * A[i] + iabs(ul[i]) + iabs(ur[i]));
    V[i] = (uint8_t)iabs(v[i]);
  }
#endif
}
static inline int32_t t6_l4(const int16_t *t, int32_t x) { return t[x < 4096 ? x : 4095]; }
/* what is left at an edge, over the quantizer (r = 4 << 16 over it), times 4 */
static inline int32_t t6_edge(int32_t v, int32_t r, int32_t c0)
{
  v = (int32_t)(((int64_t)v * r) >> 16);
  return v + ((v >> 1) & (c0 - 1) >> 3); /* c0 < 8: the shift, only of 0 */
}

/* the bits of a value past its class */
static T6_INL int32_t t6_more(T6Model *m, ArCore *a, int32_t v, int32_t kb, int32_t lE)
{
  int32_t n = T6_VX[kb], n1 = n > 3 ? 3 : n, x2 = v - T6_VB[kb], hi = lE < 192 ? 0 : (lE - 192) >> 5;
  if (!n) return T6_VB[kb];
  hi = t6_dirs(m, a, x2 >> (n - n1), n1, T6D_VX + ((kb - 6) * 16 + (hi > 15 ? 15 : hi)) * 8, 5);
  for (n -= n1; n > 0; n--) hi = hi * 2 + t6_dir(m, a, (x2 >> (n - 1)) & 1, T6D_VX + 768 + kb * 16 + n, 5);
  v = T6_VB[kb] + hi;
  return v > 580 ? 580 : v;
}
/* the token at tk: the zeros before its value (or before the next one's), that value and its sign */
static T6_INL int32_t t6_next(const uint16_t *tk, int32_t *r, int32_t *v, int32_t *neg)
{
  const int32_t tok = tk[0];
  if (tok != T6_EOB) {
    const int32_t k = t6_span(tok & 31, tok >> 5);
    int32_t x;
    if ((tok & 31) < 9) {
      *r = k;
      x = t6_val(tk[k] & 31, tk[k] >> 5);
    } else {
      *r = k - 1;
      x = t6_val(tok & 31, tok >> 5);
    }
    *neg = x < 0;
    *v = iabs(x);
  }
  return tok;
}
/* how a run and the value after it were put into tokens; sg, its sign */
static T6_INL void t6_tok(T6Model *m, ArCore *a, uint16_t *tk, int32_t z, int32_t run, int32_t v, int32_t sg)
{
  int32_t z0 = z - run, comb = run && ((v == 1 && run < 18) || (v < 4 && run < 4 && v > 1)), sp = 0;
  if (comb) sp = t6_dir(m, a, a->enc ? (tk[z0] & 31) < 9 : 0, T6D_SPLIT + run * 4 + v, 6);
  if (!a->enc) {
    if (v < 7) tk[z] = T6_VT[v * 2 + sg];
    else {
      int32_t T = 17;
      while (v >= T6_VB[T - 17 + 7]) T++;
      tk[z] = (uint16_t)(T | ((v - T6_VB[T - 11]) + (sg << (T6_EXTRA[T] - 1))) << 5);
    }
    if (run) { /* with the value in one, what was put at z is not read */
      int32_t T = (run < 9 ? 7 : 8) | (run - 1) << 5;
      if (comb && !sp) {
        T = v > 1 ? run == 1 ? 30 | (v - 2 + sg * 2) << 5 : 31 | (run - 2 + (v - 2) * 2 + sg * 4) << 5
            : run < 6 ? (22 + run) | sg << 5
            : run < 10 ? 28 | (run - 6 + sg * 4) << 5
                       : 29 | (run - 10 + sg * 8) << 5;
      }
      tk[z0] = (uint16_t)T;
    }
  }
}

static int32_t t6_block(T6 *t, ArCore *a, int32_t pl, int32_t f, int32_t x, int32_t y, const uint8_t *P,
                        int32_t inter, int32_t rf, int32_t md, int32_t dcp, int16_t *F, int32_t *odc)
{
  T6Model *m = t->m;
  const int32_t w = t->nhf[pl], qi = t->qis[t->qii[f]], cls = (pl > 0) * 2 + inter, enc = a->enc;
  const intptr_t s = t->st[pl];
  const uint8_t *c = t->pic[0][pl] + y * 8 * s + x * 8;
  const uint16_t *qm = t->qm[inter][pl][qi];
  const int32_t *qr = t->qr[inter][pl][qi];
  const uint8_t *cd = t->coded + f;
  const int16_t *lgi = m->lgi, *lg = m->lg;
  int8_t *me = m->pm + (int64_t)f * 64;
  const int8_t *l, *u, *ul, *ur, *uv = pl == 2 ? me - (int64_t)w * t->nvf[2] * 64 : T6Z0;
  int8_t old[64];
  uint16_t *tk = t->tk + (int64_t)f * 64, A[66], B[64], PQ[65], GQ[64];
  uint8_t pv[66];
  int32_t z = 0, k, i, nz = 0, eL, eU, eP, dcq = dcp, lastv = 0, lastr = 0;
  int16_t st[T6_NI] __attribute__((aligned(64))), PF[64], GF[64], ED[32], AV[100];
  int32_t SL[8], ST[8], SR[8], SB[8];
  uint32_t *ln[T6_NC];
  int32_t cs[4];
#define K3(x) ((x) > 3 ? 3 : (x))
#define K7(x) ((x) > 7 ? 7 : (x))
  const int32_t hasl = x > 0, hast = y > 0, hasr = x + 1 < w && !cd[1], hasb = y + 1 < t->nvf[pl] && !cd[w],
                hd = hasl + hast > 1;
  {
    uint64_t *p = (uint64_t *)me, *o = (uint64_t *)old;
    for (i = 0; i < 8; i++) {
      o[i] = p[i];
      p[i] = 0;
    }
  }
  l = hasl && cd[-1] ? me - 64 : T6Z0;
  u = hast && cd[-w] ? me - (int64_t)w * 64 : T6Z0;
  ul = hasl && hast && cd[-w - 1] ? me - (int64_t)(w + 1) * 64 : T6Z0;
  ur = hast && x + 1 < w && cd[-w + 1] ? me - (int64_t)(w - 1) * 64 : T6Z0;
  eL = l != T6Z0 ? m->eob[f - 1] : 0;
  eU = u != T6Z0 ? m->eob[f - w] : 0;
  eP = m->eob[f];
  t6_around(A, B, pv, l, u, ul, ur, old);
  A[64] = A[65] = 0;
  pv[64] = pv[65] = 0;
  PQ[64] = 0;
  /* the prediction's DCT, and the edges' */
  {
    tv r[8];
    const tv b = tv_set(128);
    int16_t E[64];
    if (inter) {
      for (i = 0; i < 8; i++) r[i] = tv_sub(tv_ld8(P + i * 8), b);
      t6_fdct(PF, r, 2);
      t6_quot(PQ, PF, t->qn[inter][pl][qi]);
      {
        const uint8_t *g = t->pic[3 - rf][pl] + y * 8 * s + x * 8;
        for (i = 0; i < 8; i++) r[i] = tv_sub(tv_ld8(g + i * s), tv_ld8(P + i * 8));
        t6_fdct(GF, r, 1);
        t6_quot(GQ, GF, t->qn[inter][pl][qi]);
      }
    } else
      for (i = 0; i < 64; i++) PF[i] = GF[i] = 0, PQ[i] = GQ[i] = 0;
    for (i = 0; i < 64; i++) E[i] = 0;
#define T6EDGE(o, a0, a1, p0, p1) E[i * 8 + (o)] = (int16_t)(((a0) - (p0)) * 10 - ((a1) - (p1)) * 2)
    if (hasl)
      for (i = 0; i < 8; i++) T6EDGE(0, c[i * s - 1], c[i * s - 2], P[i * 8], P[i * 8 + 1]);
    if (hast)
      for (i = 0; i < 8; i++) T6EDGE(1, c[i - s], c[i - 2 * s], P[i], P[i + 8]);
    if (hasr) {
      const uint8_t *g = t->pic[1][pl] + y * 8 * s + x * 8 + 8;
      for (i = 0; i < 8; i++) T6EDGE(2, g[i * s], g[i * s + 1], P[i * 8 + 7], P[i * 8 + 6]);
    }
    if (hasb) {
      const uint8_t *g = t->pic[1][pl] + (y + 1) * 8 * s + x * 8;
      for (i = 0; i < 8; i++) T6EDGE(3, g[i], g[i + s], P[i + 56], P[i + 48]);
    }
    for (i = 0; i < 8; i++) r[i] = tv_ld(E + i * 8);
    t6_fdct1(r);
    tv_tr(r);
    for (i = 0; i < 4; i++) tv_st(ED + i * 8, r[i]);
    for (i = 0; i < 8; i++) {
      SL[i] = ED[i] * 2;
      ST[i] = ED[8 + i] * 2;
      SR[i] = ED[16 + i] * 2;
      SB[i] = ED[24 + i] * 2;
    } /* less what is coded of it */
  }
  for (i = 0; i < 100; i++) AV[i] = 0;
  for (i = 0; i < T6_NI; i++) st[i] = 0;
  st[T6_NC] = 256;
  for (;;) {
    /* at position z; no run going */
    int32_t r = 0, tok, v = 0, neg = 0, zz, uu, vv, el, et, nbm, own, q, qv, est, er, eb, lE, lp, ln2, lo2, le, lpv,
        run = 0;
    const int16_t *g;
    tok = enc ? t6_next(tk + z, &r, &v, &neg) : 0;
    for (;;) {
      zz = T6_ZZ[z];
      uu = zz & 7;
      vv = zz >> 3;
      q = qm[z];
      qv = qr[z];
      g = AV + T6_G[z];
      if (!z) {
        q = t->qm[inter][pl][t->qis[0]][0];
        qv = t->qr[inter][pl][t->qis[0]][0];
      }
      /* what the edges ask of this coefficient, times 4 */
      el = hasl ? t6_edge(SL[vv], qv, uu) : 0;
      et = hast ? t6_edge(ST[uu], qv, vv) : 0;
      er = hasr ? t6_edge((SR[vv] ^ -(uu & 1)) + (uu & 1), qv, uu) : 0;
      eb = hasb ? t6_edge((SB[uu] ^ -(vv & 1)) + (vv & 1), qv, vv) : 0;
      if (!z) {
        el -= dcp * 4;
        et -= dcp * 4;
        er -= dcp * 4;
        eb -= dcp * 4;
      }
      er = t6_cl(er, 2047);
      eb = t6_cl(eb, 2047);
      el = t6_cl(el, 2047);
      et = t6_cl(et, 2047);
      est = (el + et) >> hd;
      nbm = B[z];
      own = 2 * (g[-1] + g[-10]) + g[-11] + g[-2] + g[-20];
      lp = t6_l4(lg, PQ[zz]);
      ln2 = lg[nbm * 2]; /* the blocks' values are within 127, the edges within 2047: no need of t6_l4 */
      lo2 = t6_l4(lg, own * 2);
      le = lg[iabs(est)];
      lpv = lg[pv[z] * 8];
      lE = t6_l4(lg, nbm + (own * 55 >> 6) + pv[z] * 4);
      {
        const uint32_t base = (uint32_t)(z | cls << 6);
        ln[0] = t6_line(
            m, 0, base,
            (uint32_t)((nz ? t6_ml(lastv) : 10) | (lastr > 7 ? 7 : lastr) << 4 | (nz > 7 ? 7 : nz) << 7));
        ln[1] =
            t6_line(m, 1, base, (uint32_t)(K7(g[-1]) | K7(g[-10]) << 3 | K3(g[-11]) << 6 | (ln2 >> 5) << 8));
        ln[2] = t6_line(m, 2, base, (uint32_t)(lp >> 5 | (le >> 5) << 6));
        ln[3] = t6_line(
            m, 3, base,
            (uint32_t)(lpv >> 5 | (ln2 >> 6) << 6 | (uint32_t)(iabs(uv[z]) > 3 ? 3 : iabs(uv[z])) << 12));
        ln[4] = t6_line(m, 4, base >> 6, (uint32_t)(lE >> 4 | T6_MD[64 + z] << 7 | (lp >> 6) << 11));
        ln[5] = t6_line(m, 5, base, (uint32_t)(K7(iabs(l[z])) | K7(iabs(u[z])) << 3 | K7(pv[z]) << 6));
      }
#define T6IN(i, x, o) st[i] = (int16_t)(t6_l4(lgi, x) - (o))
#define T6IS(i, x, o) st[i] = (int16_t)(lgi[x] - (o))
      T6IS(7, nbm * 2, 260);
      T6IN(8, own * 2, 260);
      st[9] = z ? st[20] : (int16_t)(t6_l4(lgi, PQ[0]) - 312);
      T6IS(10, iabs(el), 208);
      T6IS(11, iabs(et), 208);
      T6IS(12, pv[z] * 8, 260);
      T6IS(13, iabs(uv[z]) * 8, 208);
      st[14] = T6_CL[64 + eL - z];
      st[15] = T6_CL[64 + eU - z];
      st[16] = T6_CL[64 + eP - z];
      st[17] = (int16_t)(nz * 26 - 208);
      T6IS(18, A[z + 1] * 4, 208);
      T6IS(19, (pv[z + 1] + pv[z + 2]) * 4, 208);
      T6IN(20, PQ[T6_ZZ[z + 1]], 312);
      T6IS(21, iabs(er), 208);
      T6IS(22, iabs(eb), 208);
      T6IN(23, GQ[zz], 208);
      if (!run) {
        cs[0] = (z * 4 + cls) * 14;
        cs[1] = (T6_MD[64 + eL - z] * 10 + T6_MD[64 + eU - z]) * 2;
        cs[2] = (T6_MD[64 + eP - z] * 16 + (lo2 >> 5 > 15 ? 15 : lo2 >> 5));
        cs[3] = (md * 4 + (nz > 3 ? 3 : nz)) * 8 + (qi >> 3);
        if (t6_bit(m, a, tok == T6_EOB, st, ln, 0, cs, 0)) {
          tk[z] = T6_EOB;
          goto done;
        }
      }
      cs[0] = (z * 4 + cls) * 14 + 1;
      cs[1] = 256 + (lE >> 4 > 31 ? 31 : lE >> 4) * 8 + (lp >> 6 > 7 ? 7 : lp >> 6);
      cs[3] = 256 + (md * 4 + (nz > 3 ? 3 : nz)) * 8 + (qi >> 3);
      cs[2] = 256 + (lp >> 6 > 9 ? 9 : lp >> 6) * 16 + (le >> 5 > 15 ? 15 : le >> 5);
      if (!t6_bit(m, a, run < r, st, ln, 1, cs, 1)) break;
      run++;
      z++;
      if (z == 64) {
        a->bad = 1;
        return 0;
      }
    }
    /* its magnitude */
    {
      int32_t kb = 0;
      const int32_t c1 = 512 + (lE >> 4 > 31 ? 31 : lE >> 4), c2 = 512 + (le >> 5 > 15 ? 15 : le >> 5),
                    c3 = 512 + md * 4 + (nz > 3 ? 3 : nz);
      while (kb < 11) {
        if (kb == 6)
          for (i = 0; i < T6_NC; i++)
            ln[i] = m->tb[i] + (((ln[i] - m->tb[i]) ^ 0x3558) & ((8 << m->bits) - 1));
        cs[0] = (z * 4 + cls) * 14 + 2 + kb;
        cs[1] = c1 + kb * 32;
        cs[2] = c2 + kb * 16;
        cs[3] = c3 + kb * 32;
        if (!t6_bit(m, a, v >= T6_VB[kb + 1], st, ln, kb < 6 ? 2 + kb : kb - 6, cs, 2 + (kb > 2 ? 2 : kb)))
          break;
        kb++;
      }
      v = t6_more(m, a, enc ? v : 0, kb, lE);
    }
    /* its sign */
    {
      int16_t ss[16] __attribute__((aligned(16)));
      const int32_t mg = v > 6 ? 6 : v, c0 = z * 4 + cls, c1 = (t6_ml(iabs(est) >> 1) * 8 + mg) * 4 + cls;
      int32_t s0, s1, p0, p1, p2;
      int16_t *w0 = m->sw[0] + c0 * 16, *w1 = m->sw[1] + c1 * 16,
              *w2 = m->sw[2] + ((t6_cl(old[z], 2) * 5 + t6_cl(l[z] + u[z], 2) + 12) * 32 +
                                (mg > 3 ? 3 : mg) * 4 + cls + (iabs(est) > 4 ? 16 : 0)) *
                                   16;
      int32_t s2, p3;
#if POA_SSE2
      { /* the same as below, stored whole for the loads that follow */
        const __m128i K0 = _mm_setr_epi16(2047, 2047, 2047, 2047, 3, 3, 3, 1),
                      K1 = _mm_setr_epi16(2047, 2047, 6, 3, 3, 0, 0, 0), o = _mm_setzero_si128();
        __m128i r0, r1;
        p0 = PQ[zz] * 2 * mg;
        p1 = GQ[zz] * 2 * mg;
        r0 = _mm_packs_epi32(_mm_setr_epi32(el * mg * 5 >> 1, et * mg * 5 >> 1, PF[zz] < 0 ? -p0 : p0,
                                            GF[zz] < 0 ? -p1 : p1),
                             _mm_setr_epi32(uv[z], l[z], u[z], 1));
        r1 = _mm_setr_epi16((int16_t)(er * mg * 2), (int16_t)(eb * mg * 2), old[z], ul[z], ur[z], 0, 0, 0);
        r0 = _mm_max_epi16(_mm_min_epi16(r0, K0), _mm_sub_epi16(o, K0));
        r1 = _mm_max_epi16(_mm_min_epi16(r1, K1), _mm_sub_epi16(o, K1));
        r0 = _mm_mullo_epi16(r0, _mm_setr_epi16(1, 1, 1, 1, 256, 256, 256, 256));
        r1 = _mm_mullo_epi16(r1, _mm_setr_epi16(1, 1, 256, 128, 128, 0, 0, 0));
        _mm_store_si128((__m128i *)ss, r0);
        _mm_store_si128((__m128i *)(ss + 8), r1);
      }
#else
      ss[0] = (int16_t)t6_cl(el * mg * 5 >> 1, 2047);
      ss[1] = (int16_t)t6_cl(et * mg * 5 >> 1, 2047);
      p0 = PQ[zz] * 2 * mg;
      ss[2] = (int16_t)t6_cl(PF[zz] < 0 ? -p0 : p0, 2047);
      p0 = GQ[zz] * 2 * mg;
      ss[3] = (int16_t)t6_cl(GF[zz] < 0 ? -p0 : p0, 2047);
      ss[4] = (int16_t)(t6_cl(uv[z], 3) * 256);
      ss[5] = (int16_t)(t6_cl(l[z], 3) * 256);
      ss[6] = (int16_t)(t6_cl(u[z], 3) * 256);
      ss[7] = 256;
      ss[8] = (int16_t)t6_cl(er * mg * 2, 2047);
      ss[9] = (int16_t)t6_cl(eb * mg * 2, 2047);
      ss[10] = (int16_t)(t6_cl(old[z], 6) * 256);
      ss[11] = (int16_t)(t6_cl(ul[z], 3) * 128);
      ss[12] = (int16_t)(t6_cl(ur[z], 3) * 128);
      for (k = 13; k < 16; k++) ss[k] = 0;
#endif
      s0 = t6_cl(v8dot(ss, w0, 16) >> 14, 2047);
      s1 = t6_cl(v8dot(ss, w1, 16) >> 14, 2047);
      p0 = T6SQ(s0);
      p1 = T6SQ(s1);
      s2 = t6_cl(v8dot(ss, w2, 16) >> 14, 2047);
      p3 = T6SQ(s2);
      p2 = T6SQ(t6_cl((s0 + s1 + s2) * 7 >> 4, 2047));
      p2 = p2 < 64 ? 64 : p2 > 65472 ? 65472 : p2;
      neg = t6_ac(a, neg, p2);
      p2 = neg << 16;
      v8train(w0, ss, ((p2 - p0) >> 1) * 28 >> 8, 16);
      v8train(w1, ss, ((p2 - p1) >> 1) * 20 >> 8, 16);
      v8train(w2, ss, ((p2 - p3) >> 1) * 12 >> 8, 16);
    }
    t6_tok(m, a, tk, z, run, v, neg);
    i = neg ? -v : v;
    me[z] = (int8_t)t6_cl(i, 127);
    AV[T6_G[z]] = (int16_t)v;
    lastv = v;
    lastr = run;
    nz++;
    if (!z) {
      i += dcp;
      dcq = i;
    }
    i = (int16_t)(i * q);
    F[zz] = (int16_t)i;
    k = (i * 46341) >> 16;
    {
      const int32_t kh = uu ? i : k, kv = vv ? i : k;
      SL[vv] -= kh;
      ST[uu] -= kv;
      SR[vv] -= uu & 1 ? -kh : kh;
      SB[uu] -= vv & 1 ? -kv : kv;
    }
    if (++z == 64) break;
  }
done:
  m->eob[f] = (uint8_t)z;
  *odc = dcq;
  return z;
}

/* a picture's blocks; code: t6_block */
typedef int32_t T6Code(T6 *t, ArCore *a, int32_t pl, int32_t f, int32_t x, int32_t y, const uint8_t *P,
                       int32_t inter, int32_t rf, int32_t md, int32_t dcp, int16_t *F, int32_t *odc);
static T6_INL void t6_all(T6 *t, ArCore *a, T6Code *code)
{
  static const uint8_t RF[8] = {1, 0, 1, 1, 1, 2, 2, 1}; /* the picture each mode predicts from */
  T6Model *m = t->m;
  int32_t p, x, y;
  for (p = 0; p < 3; p++) {
    const int32_t w = t->nhf[p], h = t->nvf[p], sx = t->nhf[0] > w, sy = t->nvf[0] > h;
    const intptr_t s = t->st[p];
    int32_t last[3] = {0, 0, 0};
    int32_t *dc = (int32_t *)t->at; /* free here: each fragment's DC with its reference (low 2 bits) */
    for (y = 0; y < h; y++)
      for (x = 0; x < w; x++) {
        const int32_t f = t->f0[p] + y * w + x;
        uint8_t *o = t->pic[0][p] + y * 8 * s + x * 8;
        uint8_t P[64];
        int32_t i, k, r, mb, md, z, pd, d0;
        int16_t F[64];
        if (!t->coded[f]) {
          const uint8_t *q = t->pic[1][p] + y * 8 * s + x * 8;
          for (k = 0; x + k < w && !t->coded[f + k]; k++) dc[f + k] = 3; /* all of them in the row */
          for (i = 0; i < 8; i++)
            for (z = 0; z < k; z++) ((T6U *)(o + i * s + z * 8))->v = ((const T6U *)(q + i * s + z * 8))->v;
          x += k - 1;
          continue;
        }
        mb = ((y << sy) >> 1) * t->mbw + ((x << sx) >> 1);
        md = t->mode[mb];
        if (md > 7) md = 0;
        r = RF[md];
        if (!r)
          for (i = 0; i < 64; i++) P[i] = 128;
        else {
          int32_t dx = 0, dy = 0;
          const int8_t *v = m->bmv + ((y << sy) * t->nhf[0] + (x << sx)) * 2;
          int32_t W = t->nhf[0] * 2;
          if (md && md != 5) {
            if (md == 7 && p && (sx || sy)) {
              if (sx && sy) {
                dx = v[0] + v[2] + v[W] + v[W + 2];
                dy = v[1] + v[3] + v[W + 1] + v[W + 3];
                dx = (dx + (dx >> 31) + 2) >> 2;
                dy = (dy + (dy >> 31) + 2) >> 2;
              } else {
                dx = v[0] + v[2];
                dy = v[1] + v[3];
                dx = (dx + (dx >> 31) + 1) >> 1;
                dy = (dy + (dy >> 31) + 1) >> 1;
              }
            } else {
              dx = v[0];
              dy = v[1];
            }
          }
          t6_mc(P, t->pic[r][p] + y * 8 * s + x * 8, t->st[p], dx, dy, p && sx, p && sy);
        }
        /* the DC's prediction */
        {
          int32_t n = 0, A = 0, B = 0, C = 0, D = 0;
#define DCN(V, C1_, o_, b_)                                                                                  \
  if ((C1_) && (dc[f + (o_)] & 3) == r) {                                                                    \
    n |= b_;                                                                                                 \
    V = dc[f + (o_)] >> 2;                                                                                   \
  }
          DCN(A, x > 0, -1, 1)
          DCN(B, x > 0 && y > 0, -w - 1, 2) DCN(C, y > 0, -w, 4)
              DCN(D, y > 0 && x + 1 < w, -w + 1, 8) switch (n)
          {
            case 0: pd = last[r]; break;
            case 1:
            case 3: pd = A; break;
            case 2: pd = B; break;
            case 4:
            case 6:
            case 12: pd = C; break;
            case 5: pd = (A + C) / 2; break;
            case 8: pd = D; break;
            case 9:
            case 11:
            case 13: pd = (75 * A + 53 * D) / 128; break;
            case 10: pd = (B + D) / 2; break;
            case 14: pd = (3 * (B + D) + 10 * C) / 16; break;
            default:
              pd = (29 * (A + C) - 26 * B) / 32;
              if (pd - C > 128 || C - pd > 128) pd = C;
              else if (pd - A > 128 || A - pd > 128) pd = A;
              else if (pd - B > 128 || B - pd > 128) pd = B;
          }
        }
        for (i = 0; i < 64; i++) F[i] = 0;
        if (a->enc && a->len - a->pos < 4096) {
          a->bad = 1;
          return;
        }
        z = code(t, a, p, f, x, y, P, r > 0, r, md, pd, F, &d0);
        if (a->bad) return;
        d0 = (int16_t)d0;
        last[r] = d0;
        dc[f] = d0 * 4 + r;
        F[0] = (int16_t)(d0 * t->qm[r > 0][p][t->qis[0]][0]);
        {
          tv R[8];
          if (z < 2) {
            int32_t v = (d0 * t->qm[r > 0][p][t->qis[0]][0] + 15) >> 5;
            tv q = tv_set(v);
            for (i = 0; i < 8; i++) tv_st8(o + i * s, tv_add(tv_ld8(P + i * 8), q));
          } else {
            const tv e = tv_set(8);
            for (i = 0; i < 8; i++) R[i] = tv_ld(F + i * 8);
            tv_tr(R);
            t6_idct1(R);
            tv_tr(R);
            t6_idct1(R);
            for (i = 0; i < 8; i++) tv_st8(o + i * s, tv_add(tv_ld8(P + i * 8), tv_sra(tv_add(R[i], e), 4)));
          }
        }
      }
  }
}
static void t6_blocks(T6 *t, ArCore *a) { t6_all(t, a, t6_block); }
#ifdef POA_AVX2
#include "poath6v.h"
static T6_AVX void t6_blocks_a2(T6 *t, ArCore *a) { t6_all(t, a, t6_block_a2); }
#endif

/* one frame's symbols: coded, or decoded into t; its picture becomes the
   previous one of the next. a->bad: damaged */
void th6_code(T6 *t, ArCore *a)
{
  T6Model *m = t->m;
  int32_t i, k, p;
#define DB(v, c) t6_dir(m, a, v, c, 5)
  t->ftype = (uint8_t)DB(t->ftype, 0);
  k = DB(t->nqis > 1, 1);
  if (k) k += DB(t->nqis > 2, 2);
  t->nqis = (uint8_t)(k + 1);
  for (i = 0; i < t->nqis; i++) {
    int32_t c = 8 + i * 65 + t->ftype * 200;
    if (DB(t->qis[i] == m->pal[i + t->ftype * 4], c)) t->qis[i] = m->pal[i + t->ftype * 4];
    else t->qis[i] = (uint8_t)t6_dirs(m, a, t->qis[i], 6, c + 1, 5);
    m->pal[i + t->ftype * 4] = t->qis[i];
  }
  for (; i < 3; i++) t->qis[i] = 0;
  if (!t->ftype) {
    t->rsv = (uint8_t)t6_dirs(m, a, t->rsv, 3, 420, 4);
    t->scheme = 1;
    t->clc = 0;
    if (!a->enc) {
      for (i = 0; i < t->nsbs; i++) t->sbf[i] = 2;
      for (i = 0; i < t->nfrags; i++) t->coded[i] = 1;
      for (i = 0; i < t->nmbs; i++) t->mode[i] = 1;
    }
    for (i = 0; i < 2 * t->f0[1]; i++) m->bmv[i] = 0;
  } else {
    t->scheme = (uint8_t)t6_dirs(m, a, t->scheme, 3, 430 + m->psch * 8, 4);
    m->psch = t->scheme;
    if (!t->scheme)
      for (i = 0; i < 8; i++) t->alpha[i] = (uint8_t)t6_dirs(m, a, t->alpha[i], 3, 600 + i * 8, 4);
    else
      for (i = 0; i < 8; i++) t->alpha[i] = T6_ALPHA[t->scheme - 1][i];
    t->clc = (uint8_t)DB(t->clc, 500 + m->pclc);
    m->pclc = t->clc;
    t6_flags(t, a);
    t6_modes(t, a);
  }
  for (i = 0; i < 4; i++) {
    k = i + t->ftype * 4;
    t->hidx[i] = (uint8_t)t6_dirs(m, a, t->hidx[i], 4, T6D_HIDX + (k * 16 + m->phidx[i]) * 16, 4);
    m->phidx[i] = t->hidx[i];
  }
  t->emode = (uint8_t)t6_dirs(m, a, t->emode, 2, 510 + m->pem * 4, 4);
  m->pem = t->emode & 3;
  t->nbrk = t->emode == 2 ? (uint8_t)t6_dirs(m, a, t->nbrk, 7, 700, 4) : 0;
  if (t->nbrk > 64) {
    a->bad = 1;
    return;
  }
  for (i = 0; i < t->nbrk; i++)
    for (p = a->enc ? t->brk[i] : 0, t->brk[i] = 0, k = 23; k >= 0; k--)
      t->brk[i] = t->brk[i] * 2 + ar_code(a, (p >> k) & 1, 32768);
  t->tail = (uint8_t)t6_dirs(m, a, t->tail, 7, 860, 4);
  t6_qiis(t, a);
  T6_BEST(t6_blocks)(t, a);
  if (a->bad) return;
  t6_loop(t);
  for (p = 0; p < 3; p++) t6_border(t->pic[0][p], t->st[p], t->nhf[p] * 8, t->nvf[p] * 8);
  for (i = 0; i < t->nfrags; i++) { m->pcoded[i] = (uint8_t)(m->pcoded[i] << 1 | t->coded[i]); }
  for (i = 0; i < t->nfrags; i++)
    if (t->coded[i]) m->pqii[i] = t->qii[i];
  for (i = 0; i < t->nsbs; i++) m->psbf[i] = t->sbf[i];
  for (i = 0; i < t->nmbs; i++) m->pmode[i] = t->mode[i];
  /* the new previous picture; an intra frame is the golden one too */
  for (p = 0; p < 3; p++) {
    if (!t->ftype) {
      int64_t n = (int64_t)t->st[p] * (t->nvf[p] * 8 + 2 * T6_PAD), j;
      uint8_t *g = t->pic[2][p] - T6_PAD * (int64_t)t->st[p] - T6_PAD;
      const uint8_t *q = t->pic[0][p] - T6_PAD * (int64_t)t->st[p] - T6_PAD;
      for (j = 0; j < n; j++) g[j] = q[j];
    }
    {
      uint8_t *q = t->pic[0][p];
      t->pic[0][p] = t->pic[1][p];
      t->pic[1][p] = q;
    }
  }
}
