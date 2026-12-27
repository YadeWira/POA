/* IMA ADPCM without a container (poaima.pas): the audio of FMOD's FSB5 banks, mode 7. Blocks of 36 bytes a
   channel: a header each (the sample, 16 bits; the step's index; 0), then the channels' nibbles, 4 bytes in
   turn, the low one first. 64 samples: the header's and 63; the last nibble says nothing and is 0.
   The header's index is the one the last block's 63 nibbles leave, its sample the one before it was coded.

   The sample is guessed from the ones before (a least squares, and filters that learn), and the nibble's four decisions
   coded by where the guess falls, in steps, from the last one. Integers only: the same bytes everywhere.
   Any bytes come back, whatever they are: what is not as above costs more, no more. */
#define IM_NC 12 /* context tables */
#define IM_NI 16 /* inputs: those, a bias, and two of the guess alone */
#define IM_NF 2 /* filters that learn a sample at a time, of 16 and 32 samples */
#define IM_LS 2 /* after them, the least squares */
#define IM_K 32 /* its samples: the channel's, or IM_KO and the other's last ones */
#define IM_KO 20
#define IM_TB 14 /* log2 of a table's lines of 16 counters */
#define IM_H 32 /* samples kept */
static const int16_t IM_ST[89] = {
    7,    8,    9,    10,   11,   12,   13,   14,   16,   17,   19,   21,    23,    25,    28,
    31,   34,   37,   41,   45,   50,   55,   60,   66,   73,   80,   88,    97,    107,   118,
    130,  143,  157,  173,  190,  209,  230,  253,  279,  307,  337,  371,   408,   449,   494,
    544,  598,  658,  724,  796,  876,  963,  1060, 1166, 1282, 1411, 1552,  1707,  1878,  2066,
    2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484,  7132,  7845,  8630,
    9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767};
static const int8_t IM_IX[8] = {-1, -1, -1, -1, 2, 4, 6, 8};
typedef struct {
  int16_t h[2 * IM_H]; /* the last samples, the newest at h[at], twice */
  int32_t w[IM_NF][IM_H]; /* the filters, 1 = 2^20 */
  int64_t en[IM_NF]; /* the energy of what each sees */
  int32_t o[IM_LS + 1], er[IM_LS + 1]; /* their guesses, times 8; how far off lately */
  int16_t y[IM_K + 64]; /* the block's samples, after the ones before it */
  int64_t cv[IM_K + 1][IM_K + 1]; /* what the least squares has seen */
  int32_t r[2 * IM_H], rw[IM_H], g2; /* the least squares' misses, as h, and the filter over them */
  int64_t re; /* their energy */
  int32_t lw[IM_K]; /* its solution, 1 = 2^24 */
  int32_t at, p, i, has, q[4], g;
} ImCh;
typedef struct {
  int16_t st16[4096], lgt[4096];
  uint16_t sq16[4096];
  int32_t rec[1024];
  uint32_t t[IM_NC][16 << IM_TB] V6_AL;
  int16_t w[3][4096 * IM_NI] V6_AL;
  uint16_t ap[2][1024 * 16 * 33];
  uint16_t hp[2][96][64], fl[8]; /* the headers' own */
  ImCh c[2];
  int64_t a[IM_K][FL6_K], b[1][FL6_K];
  int32_t lw[1][FL6_K];
  Fl6Work wk;
} ImM;

static inline int32_t im_near(int64_t s) { return (int32_t)(s < -262144 ? -262144 : s > 262143 ? 262143 : s); }
static inline int32_t im_wt(int64_t w) { return (int32_t)(w < -(1 << 28) ? -(1 << 28) : w > 1 << 28 ? 1 << 28 : w); }
static void im_guess(ImCh *c, const ImCh *o)
{
  const int16_t *h = c->h + c->at;
  const int32_t n = o ? IM_KO : IM_K;
  int64_t s;
  int32_t j, k;
  for (j = 0; j < IM_NF; j++) {
    for (s = 0, k = 0; k < 16 << j; k++) s += (int64_t)c->w[j][k] * h[k];
    c->o[j] = im_near(s >> 17);
  }
  for (s = 0, k = 0; k < n; k++) s += (int64_t)c->lw[k] * h[k];
  if (o)
    for (; k < IM_K; k++) s += (int64_t)c->lw[k] * o->h[o->at + k - n];
  c->o[IM_LS] = im_near(s >> 21);
  /* the best guess: the least squares', and what a filter over its misses says of the next one */
  for (s = 0, k = 0; k < IM_H; k++) s += (int64_t)c->rw[k] * c->r[c->at + k];
  c->g2 = im_near(s >> 20);
  c->g = c->o[IM_LS] + c->g2;
}
static void im_learn(ImCh *c, int32_t x)
{
  const int16_t *h = c->h + c->at;
  const int32_t m = x * 8 - c->o[IM_LS];
  int32_t *r = c->r + c->at;
  int64_t g;
  int32_t j, k;
  for (j = 0; j <= IM_LS; j++) c->er[j] += (int32_t)(((int64_t)v6_iab(x * 8 - c->o[j]) * 16 - c->er[j]) >> 5);
  g = fl6_sdiv((int64_t)(m - c->g2) * (6 << 20), c->re + 4096);
  for (k = 0; k < IM_H; k++) c->rw[k] = im_wt(c->rw[k] + (g * r[k] >> 10));
  c->re += (int64_t)m * m - (int64_t)r[IM_H - 1] * r[IM_H - 1];
  for (j = 0; j < IM_NF; j++) {
    const int32_t n = 16 << j;
    /* 2^20 mu e x / energy; e is times 8 */
    g = fl6_sdiv((int64_t)(x * 8 - c->o[j]) * ((4 << j) << 20), c->en[j] + 65536);
    for (k = 0; k < n; k++) c->w[j][k] = im_wt(c->w[j][k] + (g * h[k] >> 8));
    c->en[j] += (int64_t)x * x - (int64_t)h[n - 1] * h[n - 1];
  }
  c->at = c->at ? c->at - 1 : IM_H - 1;
  c->h[c->at] = c->h[c->at + IM_H] = (int16_t)x;
  c->r[c->at] = c->r[c->at + IM_H] = m;
}
/* not -32768: two pairs of them do not fit in the 32 bits SSE2 adds products in */
static inline int16_t im_y(int32_t p) { return (int16_t)(p < -32767 ? -32767 : p); }
/* after a block: the least squares takes its samples in, and is solved again. o: the other channel; its
   samples up to the one before (late 1), or the same one's (0) */
static void im_solve(ImM *M, ImCh *c, const ImCh *o, int32_t late)
{
  const int16_t *v[IM_K + 1];
  const int32_t n = o ? IM_KO : IM_K;
  int32_t i, j, z, m = 1 + (c->er[IM_LS] >> 7); /* in 32 bits: no 64-bit division there without a library */
  int64_t mx = 1, g;
  m = (1 << 20) / (m > 1000 ? 1000000 : m * m); /* a block counts by how well it was guessed */
  m = v6_clp(m, 1, 4096); /* not much more than others: a flat stretch would rule for a hundred blocks */
  for (i = 0; i <= n; i++) v[i] = c->y + IM_K - i;
  for (; i <= IM_K; i++) v[i] = o->y + IM_K - (i - n - 1) - late;
  for (i = 0; i <= IM_K; i++)
    for (j = 0; j <= i; j++) c->cv[i][j] += fl6_dot16(v[i], v[j], 64) * m - (c->cv[i][j] >> 3);
  for (i = 0; i <= IM_K; i++) mx = c->cv[i][i] > mx ? c->cv[i][i] : mx;
  if (mx < 1024) { /* silence: what the decay leaves is no matrix to solve */
    for (i = 0; i < IM_K; i++) c->lw[i] = 0;
    return;
  }
  z = __builtin_clzll((uint64_t)mx) - 4; /* mx 2^z under 2^60 */
  for (i = 0; i < IM_K; i++) {
    for (j = 0; j <= i; j++) M->a[i][j] = shs(c->cv[i + 1][j + 1], z);
    M->b[0][i] = shs(c->cv[i + 1][0], z);
  }
  g = shs(1 << 20, z);
  if (z > 40 || g > 1ll << 58) g = 1ll << 58;
  {
    const int64_t rg[2] = {g, g};
    fl6_solve(&M->wk, IM_K, &M->a[0][0], (const int64_t(*)[FL6_K])M->b, 1, M->lw, 20, rg, 0, FL6_K);
  }
  for (i = 0; i < IM_K; i++) c->lw[i] = M->lw[0][i];
}
static void im_step(ImCh *c, int32_t q)
{
  const int32_t st = IM_ST[c->i], d = (st >> 3) + (q & 1 ? st >> 2 : 0) + (q & 2 ? st >> 1 : 0) + (q & 4 ? st : 0);
  c->p = v6_clp(q & 8 ? c->p - d : c->p + d, -32768, 32767);
  c->i = v6_clp(c->i + IM_IX[q & 7], 0, 88);
  c->q[3] = c->q[2];
  c->q[2] = c->q[1];
  c->q[1] = c->q[0];
  c->q[0] = q;
}
static inline int32_t im_own(ArCore *a, uint16_t *p, int32_t bit, int32_t sh)
{
  bit = ar_code(a, bit, *p);
  *p = (uint16_t)(bit ? *p + ((65535 - *p) >> sh) : *p - (*p >> sh));
  return bit;
}
static int32_t im_raw(ArCore *a, int32_t v, int32_t n)
{
  int32_t r = 0;
  while (n-- > 0) r = r * 2 + ar_code(a, v >> n & 1, 32768);
  return r;
}
static inline void im_upd(const ImM *M, uint32_t *s, int32_t bit)
{
  uint32_t v = *s, n = v & 1023, p = v >> 10;
  if (bit) p += (uint32_t)(((uint64_t)(4194303 - p) * (uint32_t)M->rec[n]) >> 16);
  else p -= (uint32_t)(((uint64_t)p * (uint32_t)M->rec[n]) >> 16);
  *s = p << 10 | (n + (n < 1023));
}
/* where a guess falls: d times 8, in 1/m of a step */
static inline int32_t im_q(int32_t d, int32_t st, int32_t m, int32_t top)
{
  const int32_t n = v6_iab(d) * m, r = (n + 4 * st) / (8 * st);
  return top + (d < 0 ? -(r > top ? top : r) : r > top ? top : r);
}
/* a nibble */
static int32_t im_sym(ImM *M, ArCore *a, ImCh *c, const ImCh *o, int32_t v)
{
  const int32_t st = IM_ST[c->i], b = c->p * 8, *q = c->q;
  const int32_t d = c->g - b, e8 = im_q(d, st, 8, 160), e4 = im_q(d, st, 4, 80), e1 = im_q(d, st, 1, 20),
                f2 = im_q(c->o[0] - b, st, 4, 60), f3 = im_q(c->o[1] - b, st, 4, 60),
                f4 = im_q(c->o[IM_LS] - b, st, 8, 160), f5 = im_q(c->o[IM_LS] - b, st, 3, 45);
  int32_t bs = 0, cf, k, i, node = 1, bit, oq = o ? o->q[0] + 1 : 0, od = 0;
  uint32_t *ln[IM_NC];
  int16_t in[IM_NI] V6_AL;
  int32_t cx[IM_NC];
  for (i = 1; i <= IM_LS; i++)
    if (c->er[i] < c->er[bs]) bs = i;
  /* how sure the guess is: its error lately, in steps */
  cf = v6_clp((M->lgt[v6_clp(c->er[bs] >> 4, 0, 4095)] - M->lgt[st * 8 > 4095 ? 4095 : st * 8]) / 16 + 12, 0, 23);
  if (st * 8 > 4095 || c->er[bs] >> 4 > 4095)
    cf = v6_clp((M->lgt[v6_clp(c->er[bs] >> 8, 0, 4095)] - M->lgt[v6_clp(st >> 1, 0, 4095)]) / 16 + 12, 0, 23);
  if (o) od = im_q(o->p * 8 - o->g, IM_ST[o->i], 2, 12) + 1; /* what the other channel had that was not guessed */
  cx[0] = e8;
  cx[1] = e4 * 32 + cf;
  cx[2] = f4 * 128 + c->i;
  cx[3] = f2 * 256 + q[0] * 16 + (q[1] & 15);
  cx[4] = f4 * 512 + cf;
  cx[5] = e4 * 128 + (q[0] & 7) * 8 + (q[1] & 7);
  cx[6] = f5 * 1024 + (c->i >> 1) * 8 + (q[0] & 7);
  cx[7] = f4;
  cx[8] = (e1 * 32 + od) * 32 + oq;
  cx[9] = (e1 * 32 + cf) * 32 + (q[0] & 7) + (q[1] & 7) + (q[2] & 7);
  cx[10] = f5 * 4096 + f3 * 32 + (c->i >> 2);
  cx[11] = e8 * 32 + od;
  for (i = 0; i < IM_NC; i++) {
    ln[i] = M->t[i] + ((v6_h2((uint32_t)i, (uint32_t)cx[i]) >> (32 - IM_TB)) << 4);
    __builtin_prefetch(ln[i], 1);
  }
  in[12] = 256;
  in[15] = 0;
  for (k = 3; k >= 0; k--) {
    const int32_t s0 = c->i * 16 + node, s1 = cf * 16 + node, s2 = (e1 * 4 + (q[0] >> 2 & 1) * 2 + (q[1] >> 2 & 1)) * 16 + node;
    int16_t *w[3];
    int32_t p[3], s[3], t, i0, i1, r, e;
    for (i = 0; i < IM_NC; i++) in[i] = M->st16[ln[i][node] >> 20];
    {
      const uint32_t x0 = ln[0][node], x1 = ln[1][node];
      t = (int32_t)(x1 & 1023);
      in[13] = (int16_t)(t < 30 ? 0 : in[1]);
      t = (int32_t)(x0 & 1023);
      in[14] = (int16_t)(t < 30 ? 0 : in[0]);
    }
    w[0] = M->w[0] + s0 * IM_NI;
    w[1] = M->w[1] + s1 * IM_NI;
    w[2] = M->w[2] + (s2 & 4095) * IM_NI;
    for (i = 0, t = 0; i < 3; i++) {
      s[i] = v6_clp(v6_dot(in, w[i], IM_NI) >> 14, -2047, 2047);
      p[i] = SQZ(s[i]);
      t += s[i];
    }
    t = v6_clp(t * 342 >> 10, -2047, 2047);
    r = (2 * SQZ(t) + v6_apm(M->ap[0], t, s0 & 16383, &i0) + v6_apm(M->ap[1], t, (e4 & 255) * 16 + node, &i1)) >> 2;
    r = v6_clp(r, 32, 65504);
    bit = ar_code(a, v >> k & 1, r);
    e = bit ? 65535 : 0;
    for (i = 0; i < 3; i++) v6_train(w[i], in, ((e - p[i]) >> 1) * 30 >> 8, IM_NI);
    v6_apu(M->ap[0], i0, e);
    v6_apu(M->ap[1], i1, e);
    for (i = 0; i < IM_NC; i++) im_upd(M, ln[i] + node, bit);
    node = node * 2 + bit;
  }
  return node & 15;
}
/* a header: what is as said is a flag; the sample, by how far the guess was */
static void im_head(ImM *M, ArCore *a, ImCh *c, uint8_t *b)
{
  int32_t x = (int16_t)(b[0] | b[1] << 8), i = b[2], z = b[3], k, n, v, s;
  uint16_t *hp;
  if (im_own(a, M->fl + c->has, i != c->i, 5)) i = im_raw(a, i, 8);
  else i = c->i;
  if (im_own(a, M->fl + 2, z != 0, 5)) z = im_raw(a, z, 8);
  else z = 0;
  c->i = i > 88 ? 88 : i;
  s = c->has ? v6_clp((c->g + 4) >> 3, -32768, 32767) : 0;
  hp = M->hp[c->has][c->i];
  /* the difference, wrapped to 16 bits: how many bits, then those; the first two by what they were */
  v = (int16_t)(x - s);
  k = v < 0 ? 1 : 0;
  v = v6_iab(v);
  for (n = 0; v >> n; n++) {}
  {
    int32_t node = 1, j;
    for (j = 4; j >= 0; j--) node = node * 2 + im_own(a, hp + node, n >> j & 1, 5);
    n = node & 31;
    if (n > 16) {
      a->bad = 1;
      n = 0;
    }
  }
  if (n) {
    int32_t r = 1, j = n - 1;
    if (j) j--, r = r * 2 + im_own(a, hp + 32 + (n < 16 ? n : 15), v >> j & 1, 6);
    v = r << j | im_raw(a, v & ((1 << j) - 1), j);
    if (ar_code(a, k, 32768)) v = -v;
  } else v = 0;
  x = (int16_t)(s + v);
  b[0] = (uint8_t)x;
  b[1] = (uint8_t)(x >> 8);
  b[2] = (uint8_t)i;
  b[3] = (uint8_t)z;
  c->p = x;
}
int64_t poa_im_size(void) { return (int64_t)sizeof(ImM); }
void poa_im_init(ImM *M) /* zeros, aligned to 64 */
{
  int32_t i, j, k;
  v6_tabs(M->st16, M->sq16, M->lgt);
  for (i = 0; i < 1024; i++) M->rec[i] = 131072 / (2 * i + 3);
  for (j = 0; j < IM_NC; j++)
    for (i = 0; i < 16 << IM_TB; i++) M->t[j][i] = 0x80000000u;
  for (j = 0; j < 3; j++)
    for (i = 0; i < 4096; i++)
      for (k = 0; k < IM_NC; k++) M->w[j][i * IM_NI + k] = (int16_t)2000;
  for (j = 0; j < 2; j++)
    for (i = 0; i < 1024 * 16; i++)
      for (k = 0; k < 33; k++) M->ap[j][i * 33 + k] = M->sq16[k * 128 > 4095 ? 4095 : k * 128];
  for (j = 0; j < 2; j++)
    for (i = 0; i < 96; i++)
      for (k = 0; k < 64; k++) M->hp[j][i][k] = 32768;
  for (i = 0; i < 8; i++) M->fl[i] = 8192;
  fl6_tab();
  for (j = 0; j < 2; j++)
    for (i = 0; i <= IM_LS; i++) {
      M->c[j].er[i] = 1 << 12;
      if (i == IM_LS) break;
      M->c[j].w[i][0] = 2 << 20;
      M->c[j].w[i][1] = -(1 << 20);
    }
}
/* a sound of n bytes, 1 or 2 channels: coded from b, or decoded into it. 0: damaged, or no room left
   (nothing is gained) */
int32_t poa_im_code(ImM *M, ArCore *a, uint8_t *b, int64_t n, int32_t ch)
{
  int64_t k;
  int32_t x, s;
  for (k = 0; k + 36 * ch <= n; k += 36 * ch) {
    uint8_t *d = b + k + 4 * ch;
    if (a->bad || (a->enc && a->pos + 128 * ch > a->len)) return 0;
    for (x = 0; x < ch; x++) {
      ImCh *c = M->c + x;
      im_guess(c, ch > 1 ? M->c + 1 - x : 0);
      im_head(M, a, c, b + k + 4 * x);
      im_learn(c, c->p);
      c->y[IM_K] = im_y(c->p);
      c->has = 1;
    }
    for (s = 0; s < 63; s++)
      for (x = 0; x < ch; x++) {
        ImCh *c = M->c + x;
        uint8_t *u = d + (s >> 3) * 4 * ch + 4 * x + (s >> 1 & 3);
        int32_t q;
        im_guess(c, ch > 1 ? M->c + 1 - x : 0);
        q = im_sym(M, a, c, ch > 1 ? M->c + 1 - x : 0, s & 1 ? *u >> 4 : *u & 15);
        if (!a->enc) *u = (uint8_t)(s & 1 ? *u | q << 4 : q);
        im_step(c, q);
        im_learn(c, c->p);
        c->y[IM_K + 1 + s] = im_y(c->p);
      }
    for (x = 0; x < ch; x++) {
      uint8_t *u = d + 7 * 4 * ch + 4 * x + 3;
      int32_t q = *u >> 4;
      q = im_own(a, M->fl + 3, q != 0, 5) ? im_raw(a, q, 4) : 0;
      if (!a->enc) *u = (uint8_t)(*u | q << 4);
      im_solve(M, M->c + x, ch > 1 ? M->c + 1 - x : 0, !x);
    }
    for (x = 0; x < ch; x++) v6_copy(M->c[x].y, M->c[x].y + 64, IM_K * 2);
  }
  if (a->enc && a->pos + 2 * (n - k) + 16 > a->len) return 0;
  for (; k < n; k++) b[k] = (uint8_t)im_raw(a, b[k], 8);
  return !a->bad;
}
