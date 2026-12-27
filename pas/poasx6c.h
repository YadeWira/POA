/* Format 6's Speex, 2 of 2: the walk through a packet and its fields' contexts */
static const int8_t S6_NB[9][8] = {{0},
                                   {3, 1, 1, 0, 0, 0, 0, 0},
                                   {3, 1, 0, 0, 5, 0, 4, 4},
                                   {3, 0, 0, 7, 5, 1, 4, 5},
                                   {3, 0, 0, 7, 5, 1, 5, 7},
                                   {5, 0, 0, 7, 7, 3, 8, 6},
                                   {5, 0, 0, 7, 7, 3, 8, 8},
                                   {5, 0, 0, 7, 7, 3, 8, 6},
                                   {3, 1, 1, 0, 0, 0, 2, 5}};
static const int8_t S6_WB[5][3] = {{0}, {0, 0, 0}, {4, 5, 0}, {5, 7, 1}, {5, 7, 1}};
static const int8_t *const S6_CB[9] = {0,        0,         SX_E10_16, SX_E10_32, SX_E8_128,
                                       SX_E5_64, SX_E5_256, SX_E5_64,  SX_E20_32};
static const int32_t S6_OL[32] = {
    16,   21,    28,    38,    50,    67,    89,    118,   157,   209,   279,
    371,  493,   656,   873,   1162,  1546,  2057,  2738,  3643,  4848,  6451,
    8585, 11424, 15202, 20230, 26920, 35823, 47671, 63437, 84417, 112336}; /* 16 exp(q / 3.5) */
static const int16_t S6_S3[8] = {63, 167, 318, 438, 569, 736, 961, 1359}, S6_S1[2] = {722, 1077};
/* the spectrum's codebooks for s6_near: entries 1, 2 or 4 times over, by pairs of values, a 0 in the tenth's place
   of the ones of five */
static const int8_t *const S6_LC[5] = {SX_L, SX_L_low1, SX_L_low2, SX_L_high1, SX_L_high2};
static const int8_t S6_LM[5] = {4, 2, 1, 2, 1};
static void s6_neartab(Sx6 *M)
{
  int32_t s, i, k;
  for (s = 0; s < 5; s++)
    for (k = 0; k < (s ? 6 : 10); k++)
      for (i = 0; i < 64; i++)
        M->lc[s][k / 2][i * 2 + k % 2] = (int16_t)(s && k == 5 ? 0 : S6_LC[s][i * (s ? 5 : 10) + k] * S6_LM[s]);
}
/* the entry of codebook s nearest to a target of 10 values, or 5 and a 0 (all under 2^13: sums of a few entries) */
static int32_t s6_near(const Sx6 *M, int32_t s, const int32_t *t)
{
  const int32_t n = s ? 3 : 5;
  int32_t i, k, b = 0;
#if POA_SSE2
  __m128i e[16], m = _mm_set1_epi32(INT32_MAX), q;
  for (i = 0; i < 16; i++) e[i] = _mm_setzero_si128();
  for (k = 0; k < n; k++) {
    const __m128i *c = (const __m128i *)M->lc[s][k];
    q = _mm_set1_epi32((int32_t)((uint32_t)t[2 * k + 1] << 16 | (uint16_t)t[2 * k]));
    for (i = 0; i < 16; i++) {
      const __m128i x = _mm_sub_epi16(q, _mm_load_si128(c + i));
      e[i] = _mm_add_epi32(e[i], _mm_madd_epi16(x, x));
    }
  }
#define S6_MIN(a, b)                                                                                         \
  (q = _mm_cmpgt_epi32(a, b), _mm_or_si128(_mm_and_si128(q, b), _mm_andnot_si128(q, a)))
  for (i = 0; i < 16; i++) m = S6_MIN(m, e[i]);
  m = S6_MIN(m, _mm_shuffle_epi32(m, 0x4E));
  m = S6_MIN(m, _mm_shuffle_epi32(m, 0xB1));
  for (i = 0; !(b = _mm_movemask_ps(_mm_castsi128_ps(_mm_cmpeq_epi32(m, e[i])))); i++);
  return i * 4 + __builtin_ctz((uint32_t)b);
#else
  int32_t e[64], x, y;
  for (i = 0; i < 64; i++) e[i] = 0;
  for (k = 0; k < n; k++)
    for (i = 0; i < 64; i++) {
      x = t[2 * k] - M->lc[s][k][i * 2];
      y = t[2 * k + 1] - M->lc[s][k][i * 2 + 1];
      e[i] += x * x + y * y;
    }
  for (i = 1; i < 64; i++)
    if (e[i] < e[b]) b = i;
  return b;
#endif
}
#define CX(i, v) (M->s.cx[i] = (int32_t)(v))
#define F(el, nb, set) s6_f(M, el, nb, set, 0)
static int32_t s6_ilog(const Sx6 *M, uint64_t e) /* 64 log2 */
{
  int32_t s = 0;
  while (e > 4094) {
    e >>= 2;
    s += 128;
  }
  return M->lgt[e] + s;
}
/* how much the last S6_W samples follow the ones a lag before: 0..7 */
static int32_t s6_voiced(const Sx6 *M, const int32_t *x, int32_t lag)
{
  static const int16_t T[7] = {-192, -128, -91, -64, -43, -27, -12}; /* 64 log2 of 1/8 to 7/8 */
  int16_t b[S6_W] V6_AL, c[S6_W] V6_AL;
  int32_t i, mx = 1, sh = 0, d, e;
  const int32_t *o = x - S6_W, *l = o - lag;
  for (i = 0; i < S6_W; i++) mx |= ((o[i] ^ o[i] >> 31) - (o[i] >> 31)) | ((l[i] ^ l[i] >> 31) - (l[i] >> 31));
  while (mx >> sh > 4095) sh++;
  for (i = 0; i < S6_W; i++) {
    b[i] = (int16_t)(o[i] >> sh);
    c[i] = (int16_t)(l[i] >> sh);
  }
  d = v6_dot(b, c, S6_W);
  if (d <= 0) return 0;
  e = 2 * s6_ilog(M, (uint64_t)d) - s6_ilog(M, (uint64_t)v6_dot(b, b, S6_W) + 64) -
      s6_ilog(M, (uint64_t)v6_dot(c, c, S6_W) + 64);
  for (i = 0; i < 7 && e >= T[i];) i++;
  return i;
}

static int32_t s6_nb(Sx6 *M)
{
  int32_t n2 = 0, ne = 0, v, k, i, j, id, adv, sm, dsf, c = M->s.pm[0], on = M->md != S6_READ;
  const int8_t *N;
  uint32_t inv;
  for (;;) {
    if (M->pos + 5 > M->lim) return 0;
    for (i = 0; i < S6_NC; i++) CX(i, 0);
    v = F(S6_FLAG, 1, 0);
    if (v) {
      M->fail = 1;
      return 0;
    }
    CX(0, c);
    CX(1, c * 16 + (M->s.f0[0] >> 1));
    CX(2, M->s.f0[1]);
    CX(3, c * 256 + M->s.f0[1] * 16 + M->s.f0[2]);
    CX(4, 1);
    CX(5, 2);
    sm = F(S6_MODE, 4, c);
    if (sm == 15) return 0;
    if (sm == 14) {
      CX(0, 0);
      id = F(S6_INID, 4, 0);
      adv = id < 2 ? 1 : id < 8 ? 4 : id < 10 ? 8 : id < 12 ? 16 : id < 14 ? 32 : 64;
      while (adv > 0) {
        k = adv > 8 ? 8 : adv;
        CX(0, id);
        CX(1, id * 256 + adv);
        v = F(S6_INDATA, k, id);
        adv -= k;
      }
    } else if (sm == 13) {
      id = F(S6_USIZE, 4, 0);
      v = F(S6_UDATA, 5, 0);
      for (i = 0; i < id; i++) {
        CX(0, i);
        CX(1, v);
        CX(2, i * 256 + v);
        v = F(S6_UDATA, 8, 0);
      }
    } else if (sm > 8) {
      M->fail = 1;
      return 0;
    } else break;
  }
  M->s.f0[2] = M->s.f0[1];
  M->s.f0[1] = c;
  M->s.pm[0] = sm;
  if (on) {
    for (i = 0; i < S6_EH; i++) {
      M->exc[i] = M->exc[i + S6_FR];
      M->inn[i] = M->inn[i + S6_FR];
    }
    for (i = 0; i < S6_FR; i++) M->exc[S6_EH + i] = M->inn[S6_EH + i] = 0;
  }
  if (!sm) return 1;
  N = S6_NB[sm];
  dsf = N[6] ? 40 / N[6] : 0;
  inv = dsf ? 0xFFFFFFFFu / (uint32_t)dsf + 1 : 0;
  /* the spectrum */
  {
    int32_t cur[10];
    for (i = 0; i < 10; i++) cur[i] = 0;
    for (i = 0; i < N[0]; i++) {
      const int32_t *o = M->s.f0 + 8 + 0, *q = M->s.f1 + 8;
      int32_t st = N[0] == 3 && i == 2 ? 3 : i, p = i ? M->s.ls[0] : 64, b = st;
      CX(0, b);
      CX(1, b | o[st] << 4);
      CX(2, b | p << 4 | (i > 1 ? M->s.ls[1] : 64) << 11);
      CX(3, b | p << 4 | o[st] << 11);
      CX(4, b | o[st] << 4 | q[st] << 11);
      CX(5, b | p << 4 | o[0] << 11);
      {
        const int32_t d = st ? 5 : 10, of = st > 2 ? 5 : 0, mu = S6_LM[st];
        int32_t t[10];
        t[5] = 0;
        if (on) {
          for (k = 0; k < d; k++) t[k] = M->s.plsp[of + k] - cur[of + k];
          ne = s6_near(M, st, t);
          for (k = 0; k < d; k++) t[k] = M->s.plsa[of + k] / 16 - cur[of + k];
          n2 = s6_near(M, st, t);
        }
        CX(5, b | n2 << 4);
        CX(4, b | ne << 4);
        CX(3, b | ne << 4 | o[st] << 10);
        v = F(S6_LSP, 6, 1024 + st * 64 + ne);
        if (on)
          for (k = 0; k < d; k++) cur[of + k] += S6_LC[st][v * d + k] * mu;
      }
      M->s.ls[1] = i ? M->s.ls[0] : 64;
      M->s.ls[0] = v;
      M->s.f1[8 + st] = M->s.f0[8 + st];
      M->s.f0[8 + st] = v;
    }
    if (on)
      for (i = 0; i < 10; i++) M->s.plsa[i] += (cur[i] * 16 - M->s.plsa[i]) / 2;
    if (on)
      for (i = 0; i < 10; i++) M->s.plsp[i] = cur[i];
  }
  {
    int32_t ol = 0, qe;
    if (N[1]) {
      CX(0, 0);
      CX(1, M->s.f0[3]);
      CX(2, M->s.lt);
      CX(3, sm);
      CX(4, M->s.f0[3] >> 2);
      CX(5, M->s.f0[3] * 128 + M->s.f1[3]);
      ol = F(S6_OLP, 7, 0);
      M->s.f1[3] = M->s.f0[3];
      M->s.f0[3] = ol;
    }
    if (N[2]) {
      CX(0, 0);
      CX(1, M->s.f0[4]);
      CX(2, M->s.f0[4] * 16 + M->s.f1[4]);
      CX(3, M->s.f0[5]);
      CX(4, sm);
      CX(5, ol);
      v = F(S6_FG, 4, 0);
      M->s.f1[4] = M->s.f0[4];
      M->s.f0[4] = v;
    }
    CX(0, sm);
    CX(1, M->s.f0[5]);
    CX(2, M->s.f0[5] * 32 + M->s.f1[5]);
    CX(3, M->s.f0[5] * 64 + M->s.f0[8]);
    CX(4, M->s.f0[5] * 1024 + M->s.lsg * 128 + (M->s.lpgs >> 3));
    CX(5, M->s.f0[8] | c << 8);
    qe = F(S6_QE, 5, M->s.f0[5]);
    M->s.f1[5] = M->s.f0[5];
    M->s.f0[5] = qe;
    if (sm == 1) {
      CX(0, M->s.f0[6]);
      for (i = 1; i < 6; i++) CX(i, 0);
      v = F(S6_EXTRA, 4, 0);
      M->s.f0[6] = v;
    }
    for (j = 0; j < 4; j++) {
      if (on) s6_find(M);
      int32_t T = M->s.lt, g = 0, sg = 0, en, ab = 0, nc = 0, g0 = 64, lp = 0;
      int32_t *x = M->exc + S6_EH + j * 40, *y = M->inn + S6_EH + j * 40, P[48];
      const int8_t *G;
      int64_t ey = 0, ep = 0;
      if (N[3]) {
        CX(0, sm);
        CX(1, T);
        CX(2, T * 256 + M->s.f1[7]);
        CX(3, 5000 + qe);
        CX(4, T * 256 + (M->s.lpgs >> 2));
        CX(5, M->s.f1[7]);
        v = F(S6_PITCH, 7, 128 + j);
        nc = on ? s6_voiced(M, x, v + 17) : 0;
        ab = v - T;
        ab = ab < 0 ? -ab : ab;
        ab = ab > 7 ? 7 : ab;
        M->s.f1[7] = T;
        T = M->s.lt = v;
      } else if (N[1]) T = ol;
      if (N[4]) {
        CX(0, sm);
        CX(1, M->s.lgi);
        CX(2, M->s.lgi * 8 + ab);
        CX(3, ab | nc << 3);
        CX(4, M->s.lgi | M->s.f1[18] << 7);
        CX(5, M->s.f0[8] | nc << 7);
        v = F(S6_PG, N[4], ab * 8 + nc);
        M->s.f1[18] = M->s.lgi;
        g = M->s.lgi = v;
      }
      /* the long-term prediction */
      for (i = 0; i < 48; i++) P[i] = 0;
      if (on && N[4]) {
        int32_t t1 = T + 17;
        G = (N[4] == 7 ? SX_G7 : SX_G5) + g * 4;
        g0 = G[0] + G[1] + G[2] + 96;
        M->s.lpgs = g0 < 0 ? 0 : g0 > 255 ? 255 : g0;
        for (i = 0; i < 3; i++) {
          const int32_t pp = t1 + 1 - i, gg = G[2 - i] + 32;
          for (k = 0; k < 40; k++)
            if (k < pp) P[k + 4] += gg * x[k - pp];
            else if (k < pp + t1) P[k + 4] += gg * x[k - pp - t1];
        }
        for (i = 4; i < 44; i++) {
          P[i] = v6_clp(P[i] >> 6, -(1 << 21), 1 << 21);
          ep += (int64_t)P[i] * P[i];
        }
      }
      lp = s6_ilog(M, (uint64_t)ep + 40) / 2 - 170 - s6_ilog(M, (uint64_t)S6_OL[qe]);
      lp = lp < -256 ? 0 : lp > 255 ? 31 : (lp + 256) >> 4;
      if (N[5]) {
        CX(0, sm * 8 + M->s.lsg);
        CX(1, M->s.lgi);
        CX(2, lp * 8 + M->s.lsg);
        CX(3, M->s.lsg * 64 + M->s.f1[19] * 8 + j);
        CX(4, ab * 8 + M->s.lsg);
        CX(5, lp * 256 + (M->s.lpgs >> 2));
        v = F(S6_SG, N[5], j * 8 + M->s.lsg);
        M->s.f1[19] = M->s.lsg;
        sg = M->s.lsg = v;
      }
      en = (int32_t)((int64_t)S6_OL[qe] * (N[5] == 3 ? S6_S3[sg] : N[5] == 1 ? S6_S1[sg] : 1024) >> 10);
      en = en < 1 ? 1 : en;
      {
        int32_t p1 = 0, p2 = 0, nn = N[6] * (sm == 7 ? 2 : 1);
        const int8_t *cb = S6_CB[sm];
        int32_t pv[10]; /* the prediction's level under each sub-vector, in eighths of en */
        for (i = 0; i < N[6]; i++) pv[i] = 0;
        if (on && N[4])
          for (i = 0; i < N[6]; i++) {
            int32_t pe = 0;
            for (k = 0; k < dsf; k++) pe += v6_iab(P[4 + i * dsf + k]);
            pe = (int32_t)((uint64_t)(uint32_t)pe * inv >> 32) * 8 / en; /* pe / dsf: under 2^26 */
            pv[i] = pe > 15 ? 15 : pe;
          }
        for (i = 0; i < nn; i++) {
          const int32_t o = i >= N[6], ii = o ? i - N[6] : i, b = sm | o << 4;
          uint8_t *u = M->s.sh[0][j][0] + i;
          const int32_t pe = pv[ii];
          if (on && i + 1 < nn) { /* what the next one asks for, but for what this one is */
            const int32_t o1 = i + 1 >= N[6], b1 = sm | o1 << 4;
            s6_ahead(M, S6_SHAPE, 0, b1 | M->s.f0[8] << 5);
            s6_ahead(M, S6_SHAPE, 3, b1 | pv[o1 ? i + 1 - N[6] : i + 1] << 5 | sg << 9);
            s6_ahead(M, S6_SHAPE, 4, b1 | (o1 ? i + 1 - N[6] : i + 1) << 5 | j << 8 | u[1] << 10);
            s6_ahead(M, S6_SHAPE, 5, b1 | u[21] << 5 | u[1] << 13);
          }
          CX(0, b | M->s.f0[8] << 5);
          CX(1, b | ii << 5 | p1 << 8 | p2 << 16);
          CX(2, b | p1 << 5);
          CX(3, b | pe << 5 | sg << 9);
          CX(4, b | ii << 5 | j << 8 | u[0] << 10);
          CX(5, b | u[20] << 5 | u[0] << 13);
          v = F(S6_SHAPE, N[7], 2048 + (M->s.hs[0] >> 2) * 256 + sm * 16 + pe);
          M->s.hs[0] = v == u[0] ? (M->s.hs[0] > 13 ? 15 : M->s.hs[0] + 2) : M->s.hs[0] * 3 / 4;
          u[20] = u[0];
          u[0] = (uint8_t)v;
          p2 = p1;
          p1 = v;
          if (on)
            for (k = 0; k < dsf; k++)
              y[ii * dsf + k] += (int32_t)((int64_t)cb[v * dsf + k] * en * (o ? 465 : 1024) >> 15);
        }
      }
      if (on) {
        for (k = 0; k < 40; k++) {
          x[k] = v6_clp(y[k] + P[k + 4], -(1 << 21), 1 << 21);
          ey += (int64_t)y[k] * y[k];
        }
      }
      M->s.li[0][j] = s6_ilog(M, (uint64_t)ey + 40) / 2 - 170;
      ey = 0;
      if (on)
        for (k = 0; k < 40; k++) ey += (int64_t)x[k] * x[k];
      M->s.li[1][j] = s6_ilog(M, (uint64_t)ey + 40) / 2 - 170;
    }
  }
  return 1;
}
static int32_t s6_wb(Sx6 *M, int32_t ly)
{
  int32_t v, i, j, sm, c = M->s.pm[ly];
  const int8_t *N;
  int32_t *o = M->s.f0 + 20 + ly * 6, *q = M->s.f1 + 20 + ly * 6;
  for (i = 0; i < S6_NC; i++) CX(i, ly * 256 + c * 16 + (i & 1 ? M->s.pm[0] : 0));
  v = s6_f(M, S6_WFLAG, 1, ly, 1);
  if (M->fail) return 0;
  if (!v) {
    M->s.pm[ly] = 5;
    return 1;
  }
  sm = F(S6_WMODE, 3, ly);
  M->s.pm[ly] = sm;
  if (!sm) return 1;
  if (sm > 4 || (ly == 2 && sm != 1)) {
    M->fail = 1;
    return 0;
  }
  N = S6_WB[sm];
  for (i = 0; i < 2; i++) {
    const int32_t b = ly * 2 + i, p = i ? o[0] : 64;
    CX(0, b);
    CX(1, b | o[i] << 3);
    CX(2, b | p << 3);
    CX(3, b | p << 3 | o[i] << 10);
    CX(4, b | o[i] << 3 | q[i] << 10);
    CX(5, b | M->s.f0[8] << 3 | (i ? p : 0) << 10);
    v = F(S6_WLSP, 6, b);
    q[i] = o[i];
    o[i] = v;
  }
  for (j = 0; j < 4; j++) {
    if (!N[0]) {
      int32_t e = M->s.li[0][j], x, x2;
      /* the gain is the band's level over the low band's innovation's: 8 steps to e */
      x = M->s.lfe[ly] - e + 640;
      x2 = (M->s.lfe[ly] + q[2]) / 2 - e + 640;
      if (ly == 2) x = x2 = 0;
      x = x < 0 ? 0 : x > 1279 ? 1279 : x;
      x2 = x2 < 0 ? 0 : x2 > 1279 ? 1279 : x2;
      CX(0, ly * 4);
      CX(1, ly | (x >> 2) << 2);
      CX(2, ly | o[2] << 2);
      CX(3, ly | (x >> 4) << 2 | o[2] << 9);
      CX(4, ly | (x2 >> 3) << 2);
      CX(5, ly | (x >> 4) << 2 | o[0] << 9);
      v = F(S6_FOLD, 5, ly * 128 + (x >> 4));
      q[2] = M->s.lfe[ly];
      M->s.lfe[ly] = e + v * 185 / 16;
      o[2] = v;
    } else {
      int32_t p1 = 0, p2 = 0, k, g;
      const int32_t nn = N[0] * (sm == 4 ? 2 : 1);
      CX(0, sm);
      CX(1, sm | o[3] << 3);
      CX(2, sm | o[3] << 3 | q[3] << 7);
      CX(3, sm | j << 3 | o[3] << 5);
      CX(4, sm | o[0] << 3);
      CX(5, sm | (M->s.li[1][j] >> 5) << 3);
      g = F(S6_QGC, 4, o[3]);
      q[3] = o[3];
      o[3] = g;
      for (i = 0; i < nn; i++) {
        k = i >= N[0] ? i - N[0] : i;
        if (N[2]) {
          CX(0, i);
          CX(1, p1);
          CX(2, k);
          CX(3, p2);
          CX(4, sm);
          CX(5, g);
          v = F(S6_WSIGN, 1, sm);
          p2 = v;
        }
        {
          uint8_t *u = M->s.sh[1][j][0] + i;
          CX(0, sm | (i >= N[0]) << 3 | g << 4);
          CX(1, sm | i << 3);
          CX(2, sm | p1 << 3 | (N[2] ? p2 : 0) << 11);
          CX(3, sm | g << 3);
          CX(4, sm | i << 3 | j << 8 | u[0] << 10);
          CX(5, sm | u[20] << 5 | u[0] << 13);
          v = F(S6_WSHAPE, N[1], 3072 + (M->s.hs[1] >> 2) * 256 + sm * 16 + g);
          M->s.hs[1] = v == u[0] ? (M->s.hs[1] > 13 ? 15 : M->s.hs[1] + 2) : M->s.hs[1] * 3 / 4;
          u[20] = u[0];
          u[0] = (uint8_t)v;
        }
        p1 = v;
      }
    }
  }
  return 1;
}
static int32_t s6_packet(Sx6 *M)
{
  int32_t f, i;
  for (f = 0; f < M->fpp; f++) {
    if (M->md != S6_READ) s6_find(M);
    if (!s6_nb(M)) break;
    if (M->mode > 0 && !s6_wb(M, 1)) break;
    if (M->mode > 1 && !s6_wb(M, 2)) break;
  }
  if (M->fail) return 0;
  i = (int32_t)(-M->pos & 7);
  for (f = 0; f < S6_NC; f++) CX(f, i);
  (void)s6_f(M, S6_TAIL, i, 0, 0);
  return !M->fail;
}
/* reading leaves the model's memory as it was */
static int32_t s6_walk(Sx6 *M)
{
  int32_t r;
  M->pos = 0;
  M->fail = 0;
  if (M->md != S6_READ) return s6_packet(M);
  v6_copy(&M->keep, &M->s, sizeof M->s);
  r = s6_packet(M);
  v6_copy(&M->s, &M->keep, sizeof M->s);
  return r;
}
