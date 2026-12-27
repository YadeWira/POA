/* Format 6's Vorbis, 1 of 3: the setup header and the packets, read to their symbols (included by poacore.c;
   poavb6m.h is the model, poavb6c.h what it codes a packet with, poavb6v.h its busiest part).

   A stream's setup, with what is worked out of it and room for the symbols of its longest packet, is one
   block of memory that the caller gives (poa_v6_setup says when it is too small). The checks are those of
   poavorbis.pas, and a few limits more: what is past them goes to the older model. */
typedef struct {
  const uint8_t *d;
  int64_t pos, end;
  int eop;
} V6Bits;
static inline uint32_t v6_bits(V6Bits *b, int n)
{
  uint64_t v = 0;
  int64_t by;
  int sh, i;
  if (n == 0) return 0;
  if (b->pos + n > b->end) {
    b->eop = 1;
    b->pos = b->end;
    return 0;
  }
  by = b->pos >> 3;
  sh = b->pos & 7;
  for (i = 0; i * 8 < n + sh; i++) v |= (uint64_t)b->d[by + i] << (8 * i);
  b->pos += n;
  return (uint32_t)((v >> sh) & ((1ull << n) - 1));
}
typedef struct {
  int32_t dims, entries, lv, grid, z, lookup, used;
  uint8_t *len;
  uint32_t *code, *rev;
  int32_t (*tree)[2];
  int32_t ntree;
  int32_t *fast; /* 1024: (entry << 5 | len) + 1, or 0 */
  int32_t *mult;
  int64_t minv, delta;
  int32_t *valq, *byrank, *rankof;
  uint8_t near[1024];
  int16_t *pri;
  int32_t *prioff;
  uint32_t rc; /* 2^32 / lv, rounded up: a division of what is under 65536 */
  int32_t room; /* the most bytes a symbol takes, coded */
} V6Book;
typedef struct {
  int32_t type, parts, pcls[32], cdim[16], csub[16], cmast[16], sub[16][8], mult, rbits, nx, x[65], lo[65],
      hi[65], sorted[65], range;
  int32_t order, rate, bark, ampbits, ampoff, nb, books[16];
} V6Floor;
typedef struct {
  int32_t type, begin, end, psz, ncls, cbook, books[64][8];
  uint64_t *mass[8];
  int npass, nb;
  int16_t *cpri[8];
} V6Res;
typedef struct {
  int32_t sub, steps, mag[256], ang[256], mux[256], sfl[16], sres[16];
} V6Map;
/* the symbols of a packet, in its order */
typedef struct {
  uint32_t *v;
  int n;
  int64_t tail; /* the bit after the last one */
  int64_t room; /* the most bytes the packet takes, coded */
  uint8_t *cl; /* a residue's classes */
} V6Syms;
typedef struct {
  int32_t ch, rate, b0, b1, nbooks, nfl, nres, nmap, nmode, modebits, ok, ident;
  int32_t mbf[64], mmap[64];
  V6Book bk[256];
  V6Floor fl[64];
  V6Res res[64];
  V6Map map[64];
  /* what is above, and the symbols of a packet below, in one block: at of cap bytes taken */
  int64_t at, cap;
  int32_t lack; /* it ran out: the caller gives a larger one */
  int32_t maxsym; /* the most symbols a packet has */
  V6Syms y;
  int16_t *yb; /* decoding, what each symbol is: a book, or -1 - bits */
} V6Setup;
/* n bytes of the setup's block, zeros */
static void *v6_new(V6Setup *s, int64_t n)
{
  uint8_t *p = (uint8_t *)s + s->at;
  if (n < 0 || n > s->cap - s->at) {
    s->lack = 1;
    return 0;
  }
  s->at += (n + 15) & ~(int64_t)15;
  return p;
}
#define V6_NEW(p, n)                                                                                         \
  if (!((p) = v6_new(s, (int64_t)(n)))) return 0
static int v6_ilog(uint32_t v)
{
  int r = 0;
  while (v) {
    r++;
    v >>= 1;
  }
  return r;
}
static int64_t v6_unpack16(uint32_t x)
{
  int64_t m = x & 0x1FFFFF, r;
  int e = (int)((x & 0x7FE00000) >> 21) - 788 + 4;
  if (x & 0x80000000u) m = -m;
  if (e >= 0) {
    if (e > 40) e = 40;
    r = m * ((int64_t)1 << e);
  } else if (e > -63) r = m >= 0 ? m >> -e : -((-m) >> -e);
  else r = 0;
  if (r > 1 << 20) r = 1 << 20;
  if (r < -(1 << 20)) r = -(1 << 20);
  return r;
}
static int v6_mkcodes(V6Setup *s, V6Book *b)
{
  uint32_t mk[33], e;
  int i, j, l, node;
  int64_t k;
  for (i = 0; i < 33; i++) mk[i] = 0;
  V6_NEW(b->code, (int64_t)b->entries * 4);
  b->used = 0;
  for (i = 0; i < b->entries; i++) {
    l = b->len[i];
    if (!l) continue;
    e = mk[l];
    if (l < 32 && (e >> l)) return 0;
    b->code[i] = e;
    b->used++;
    for (j = l; j >= 1; j--) {
      if (mk[j] & 1) {
        if (j == 1) mk[1]++;
        else mk[j] = mk[j - 1] << 1;
        break;
      }
      mk[j]++;
    }
    for (j = l + 1; j <= 32; j++)
      if ((mk[j] >> 1) == e) {
        e = mk[j];
        mk[j] = mk[j - 1] << 1;
      } else break;
  }
  if (b->used != 1)
    for (i = 1; i <= 32; i++)
      if (mk[i] & (0xFFFFFFFFu >> (32 - i))) return 0;
  k = b->used * 2 + 64;
  if (k > (int64_t)b->used * 34 + 4) k = (int64_t)b->used * 34 + 4;
  V6_NEW(b->tree, k * 8);
  b->ntree = 1;
  for (i = 0; i < b->entries; i++)
    if ((l = b->len[i])) {
      node = 0;
      for (j = l - 1; j >= 0; j--) {
        int v = b->code[i] >> j & 1;
        if (!j) {
          if (b->tree[node][v]) return 0;
          b->tree[node][v] = -(i + 1);
        } else {
          if (b->tree[node][v] < 0) return 0;
          if (!b->tree[node][v]) b->tree[node][v] = b->ntree++;
          node = b->tree[node][v];
        }
      }
    }
  V6_NEW(b->rev, (int64_t)b->entries * 4);
  for (i = 0; i < b->entries; i++)
    for (l = b->len[i], j = 0; j < l; j++) b->rev[i] |= (b->code[i] >> (l - 1 - j) & 1) << j;
  V6_NEW(b->fast, 4096);
  for (i = 0; i < b->entries; i++)
    if ((l = b->len[i]) && l <= 10) {
      uint32_t r = 0;
      for (j = 0; j < l; j++) r |= (b->code[i] >> (l - 1 - j) & 1) << j;
      for (; r < 1024; r += 1u << l) b->fast[r] = (i << 5 | l) + 1;
    }
  return 1;
}
static inline int v6_bk_dec(const V6Book *b, V6Bits *r)
{
  int node = 0;
  if (r->pos + 10 <= r->end) {
    int64_t by = r->pos >> 3;
    /* the third byte, or the second again when there is no need of it */
    const uint32_t v = r->d[by] | r->d[by + 1] << 8 | (uint32_t)r->d[by + 1 + (((r->pos & 7) + 9) >> 4)] << 16;
    int f;
    f = b->fast[(v >> (r->pos & 7)) & 1023];
    if (f) {
      f--;
      r->pos += f & 31;
      return f >> 5;
    }
  }
  for (;;) {
    int n;
    if (r->pos >= r->end) {
      r->eop = 1;
      return -1;
    }
    n = b->tree[node][r->d[r->pos >> 3] >> (r->pos & 7) & 1];
    r->pos++;
    if (n < 0) return -n - 1;
    if (!n) return -1;
    node = n;
  }
}
static int v6_lookup1(int e, int d)
{
  int r = 0, i;
  int64_t p;
  do {
    r++;
    p = 1;
    for (i = 0; i < d; i++) {
      p *= r + 1;
      if (p > e) break;
    }
  } while (p <= e);
  return r;
}
static int v6_book(V6Setup *s, V6Bits *r, V6Book *b, int64_t *left)
{
  int i, seqp = 0;
  int64_t p;
  if (v6_bits(r, 24) != 0x564342) return 0;
  b->dims = v6_bits(r, 16);
  b->entries = v6_bits(r, 24);
  if (!b->dims || !b->entries || b->entries > 1 << 18 || (*left -= b->entries) < 0) return 0;
  V6_NEW(b->len, b->entries);
  if (!v6_bits(r, 1)) {
    int sp = v6_bits(r, 1);
    for (i = 0; i < b->entries; i++)
      if (!sp || v6_bits(r, 1)) b->len[i] = v6_bits(r, 5) + 1;
  } else {
    int cur = 0, l = v6_bits(r, 5) + 1;
    while (cur < b->entries) {
      int n = v6_bits(r, v6_ilog(b->entries - cur));
      if (l > 32 || cur + n > b->entries) return 0;
      for (i = 0; i < n; i++) b->len[cur + i] = (uint8_t)l;
      cur += n;
      l++;
      if (r->eop) return 0;
    }
  }
  b->lookup = v6_bits(r, 4);
  if (b->lookup > 2) return 0;
  if (b->lookup) {
    uint32_t mn = v6_bits(r, 32), dl = v6_bits(r, 32);
    int vb = v6_bits(r, 4) + 1;
    seqp = v6_bits(r, 1);
    b->minv = v6_unpack16(mn);
    b->delta = v6_unpack16(dl);
    if (b->lookup == 2 && (int64_t)b->entries * b->dims > 1 << 20) return 0;
    b->lv = b->lookup == 1 ? v6_lookup1(b->entries, b->dims) : b->entries * b->dims;
    V6_NEW(b->mult, 4 * (int64_t)b->lv);
    for (i = 0; i < b->lv; i++) {
      b->mult[i] = v6_bits(r, vb);
      if (r->eop) return 0;
    }
  }
  if (r->eop || !v6_mkcodes(s, b)) return 0;
  if (b->lookup == 1 && b->lv >= 2 && !seqp) {
    for (p = 1, i = 0; i < b->dims; i++) {
      p *= b->lv;
      if (p > b->entries) break;
    }
    if (p == b->entries && b->lv > 64) {
      V6_NEW(b->valq, 4 * (int64_t)b->lv);
      for (i = 0; i < b->lv; i++) {
        int64_t v = b->minv + b->delta * b->mult[i];
        b->valq[i] = v > 1 << 20 ? 1 << 20 : v < -(1 << 20) ? -(1 << 20) : v;
      }
    }
  }
  if (b->lookup != 1 || b->lv < 2 || b->lv > 64 || seqp || b->entries > 65536 || b->dims > 32) return 1;
  for (p = 1, i = 0; i < b->dims; i++) {
    p *= b->lv;
    if (p > b->entries) return 1;
  }
  if (p != b->entries) return 1;
  b->grid = 1;
  b->rc = 0xFFFFFFFFu / (uint32_t)b->lv + 1;
  V6_NEW(b->valq, 4 * (int64_t)b->lv);
  V6_NEW(b->byrank, 4 * (int64_t)b->lv);
  V6_NEW(b->rankof, 4 * (int64_t)b->lv);
  for (i = 0; i < b->lv; i++) {
    int64_t v = b->minv + b->delta * b->mult[i];
    int k;
    if (v > 1 << 20) v = 1 << 20;
    if (v < -(1 << 20)) v = -(1 << 20);
    b->valq[i] = v;
    for (k = i; k > 0 && b->valq[b->byrank[k - 1]] > b->valq[i]; k--) b->byrank[k] = b->byrank[k - 1];
    b->byrank[k] = i;
  }
  for (i = 0; i < b->lv; i++) b->rankof[b->byrank[i]] = i;
  return 1;
}
static int v6_sig(const uint8_t *p, int n, int t)
{
  return n >= 7 && p[0] == t && p[1] == 'v' && p[2] == 'o' && p[3] == 'r' && p[4] == 'b' && p[5] == 'i' &&
         p[6] == 's';
}
static int v6_ident(V6Setup *s, const uint8_t *p, int n)
{
  V6Bits r = {p, 56, (int64_t)n * 8, 0};
  int a, b;
  if (n < 30 || !v6_sig(p, n, 1) || v6_bits(&r, 32)) return 0;
  s->ch = v6_bits(&r, 8);
  s->rate = v6_bits(&r, 32);
  v6_bits(&r, 32);
  v6_bits(&r, 32);
  v6_bits(&r, 32);
  a = v6_bits(&r, 4);
  b = v6_bits(&r, 4);
  if (!s->ch || !s->rate || a < 6 || a > 13 || b < a || b > 13 || !v6_bits(&r, 1)) return 0;
  s->b0 = 1 << a;
  s->b1 = 1 << b;
  s->ident = 1;
  return 1;
}
static int v6_setup(V6Setup *s, const uint8_t *p, int n)
{
  int32_t cells = 1 << 21; /* of the class books' tables, all together */
  V6Bits r = {p, 56, (int64_t)n * 8, 0};
  int i, j, k, e;
  int64_t left = 1 << 20;
  if (!s->ident || !v6_sig(p, n, 5)) return 0;
  s->nbooks = v6_bits(&r, 8) + 1;
  for (i = 0; i < s->nbooks; i++)
    if (!v6_book(s, &r, &s->bk[i], &left)) return 0;
  k = v6_bits(&r, 6) + 1;
  for (i = 0; i < k; i++)
    if (v6_bits(&r, 16)) return 0;
  s->nfl = v6_bits(&r, 6) + 1;
  for (i = 0; i < s->nfl; i++) {
    V6Floor *f = &s->fl[i];
    f->type = v6_bits(&r, 16);
    if (f->type == 0) {
      f->order = v6_bits(&r, 8);
      f->rate = v6_bits(&r, 16);
      f->bark = v6_bits(&r, 16);
      f->ampbits = v6_bits(&r, 6);
      f->ampoff = v6_bits(&r, 8);
      f->nb = v6_bits(&r, 4) + 1;
      for (j = 0; j < f->nb; j++)
        if ((f->books[j] = v6_bits(&r, 8)) >= s->nbooks) return 0;
      if (!f->order || !f->ampbits || f->ampbits > 32) return 0;
    } else if (f->type == 1) {
      int mc = -1;
      f->parts = v6_bits(&r, 5);
      for (j = 0; j < f->parts; j++) {
        f->pcls[j] = v6_bits(&r, 4);
        if (f->pcls[j] > mc) mc = f->pcls[j];
      }
      for (j = 0; j <= mc; j++) {
        f->cdim[j] = v6_bits(&r, 3) + 1;
        f->csub[j] = v6_bits(&r, 2);
        f->cmast[j] = -1;
        if (f->csub[j] && (f->cmast[j] = v6_bits(&r, 8)) >= s->nbooks) return 0;
        for (k = 0; k < 1 << f->csub[j]; k++)
          if ((f->sub[j][k] = (int)v6_bits(&r, 8) - 1) >= s->nbooks) return 0;
      }
      f->mult = v6_bits(&r, 2) + 1;
      f->rbits = v6_bits(&r, 4);
      f->x[0] = 0;
      f->x[1] = 1 << f->rbits;
      f->nx = 2;
      for (j = 0; j < f->parts; j++)
        for (k = 0; k < f->cdim[f->pcls[j]]; k++) {
          if (f->nx >= 65) return 0;
          f->x[f->nx++] = v6_bits(&r, f->rbits);
        }
      f->range = f->mult == 1 ? 256 : f->mult == 2 ? 128 : f->mult == 3 ? 86 : 64;
      for (j = 0; j < f->nx; j++)
        for (k = 0; k < j; k++)
          if (f->x[j] == f->x[k]) return 0;
      for (j = 2; j < f->nx; j++) {
        int lo = -1, hi = -1;
        for (k = 0; k < j; k++) {
          if (f->x[k] < f->x[j] && (lo < 0 || f->x[k] > f->x[lo])) lo = k;
          if (f->x[k] > f->x[j] && (hi < 0 || f->x[k] < f->x[hi])) hi = k;
        }
        if (lo < 0 || hi < 0) return 0;
        f->lo[j] = lo;
        f->hi[j] = hi;
      }
      for (j = 0; j < f->nx; j++) {
        for (k = j; k > 0 && f->x[f->sorted[k - 1]] > f->x[j]; k--) f->sorted[k] = f->sorted[k - 1];
        f->sorted[k] = j;
      }
    } else return 0;
    if (r.eop) return 0;
  }
  s->nres = v6_bits(&r, 6) + 1;
  for (i = 0; i < s->nres; i++) {
    V6Res *q = &s->res[i];
    int casc[64];
    V6Book *cb;
    int32_t pw;
    q->type = v6_bits(&r, 16);
    if (q->type > 2) return 0;
    q->begin = v6_bits(&r, 24);
    q->end = v6_bits(&r, 24);
    q->psz = v6_bits(&r, 24) + 1;
    q->ncls = v6_bits(&r, 6) + 1;
    q->cbook = v6_bits(&r, 8);
    if (q->cbook >= s->nbooks) return 0;
    for (j = 0; j < q->ncls; j++) {
      int lo = v6_bits(&r, 3), hi = 0;
      if (v6_bits(&r, 1)) hi = v6_bits(&r, 5);
      casc[j] = hi * 8 + lo;
    }
    q->npass = 0;
    for (j = 0; j < q->ncls; j++)
      for (k = 0; k < 8; k++)
        if (casc[j] >> k & 1) {
          if ((q->books[j][k] = v6_bits(&r, 8)) >= s->nbooks) return 0;
          if (k + 1 > q->npass) q->npass = k + 1;
        } else q->books[j][k] = -1;
    if (r.eop) return 0;
    cb = &s->bk[q->cbook];
    for (pw = 1, j = 0; j < cb->dims; j++) {
      pw *= q->ncls;
      if (pw > 65536) break;
    }
    if (!q->npass) q->npass = 1; /* no books at all: the class words are read all the same */
    /* what the class book's lengths say; residues alike share it */
    for (k = 0; k < i && (s->res[k].cbook != q->cbook || s->res[k].ncls != q->ncls); k++) {}
    if (k < i)
      for (j = 0; j < 8; j++) q->mass[j] = s->res[k].mass[j];
    else if (cb->dims <= 8 && pw <= 65536 && cb->entries <= pw) {
      int32_t qq = pw;
      for (j = 0; j < cb->dims; j++) {
        qq /= q->ncls;
        if ((cells -= pw / qq) < 0) return 0;
        V6_NEW(q->mass[j], pw / qq * 8);
        for (e = 0; e < cb->entries; e++)
          if (cb->len[e]) q->mass[j][e / qq] += 1ull << (32 - cb->len[e]);
      }
    }
  }
  s->nmap = v6_bits(&r, 6) + 1;
  for (i = 0; i < s->nmap; i++) {
    V6Map *m = &s->map[i];
    if (v6_bits(&r, 16)) return 0;
    m->sub = v6_bits(&r, 1) ? v6_bits(&r, 4) + 1 : 1;
    if (v6_bits(&r, 1)) {
      m->steps = v6_bits(&r, 8) + 1;
      for (j = 0; j < m->steps; j++) {
        m->mag[j] = v6_bits(&r, v6_ilog(s->ch - 1));
        m->ang[j] = v6_bits(&r, v6_ilog(s->ch - 1));
        if (m->mag[j] == m->ang[j] || m->mag[j] >= s->ch || m->ang[j] >= s->ch) return 0;
      }
    }
    if (v6_bits(&r, 2)) return 0;
    for (j = 0; j < s->ch; j++)
      if (m->sub > 1) {
        if ((m->mux[j] = v6_bits(&r, 4)) >= m->sub) return 0;
      } else m->mux[j] = 0;
    for (j = 0; j < m->sub; j++) {
      v6_bits(&r, 8);
      m->sfl[j] = v6_bits(&r, 8);
      m->sres[j] = v6_bits(&r, 8);
      if (m->sfl[j] >= s->nfl || m->sres[j] >= s->nres) return 0;
    }
    if (r.eop) return 0;
  }
  s->nmode = v6_bits(&r, 6) + 1;
  for (i = 0; i < s->nmode; i++) {
    s->mbf[i] = v6_bits(&r, 1);
    if (v6_bits(&r, 32)) return 0;
    if ((s->mmap[i] = v6_bits(&r, 8)) >= s->nmap) return 0;
  }
  if (!v6_bits(&r, 1) || r.eop) return 0;
  s->modebits = v6_ilog(s->nmode - 1);
  s->ok = 1;
  return 1;
}
/* symbols of a packet, in stream order; cls: decoded classes per vector for the caller */
static inline int v6_nvec(const V6Res *q, const V6Book *b) /* vectors in a partition */
{ return q->type == 0 ? q->psz / b->dims : (q->psz + b->dims - 1) / b->dims; }
#define V6_MAXROOM (64 << 20)
/* room for the symbols of the longest packet, as v6_parse and v_packet count them */
static int v6_room(V6Setup *s)
{
  int64_t big = 0, bcl = 0;
  int i, j, k, c;
  for (i = 0; i < s->nbooks; i++) {
    V6Book *b = &s->bk[i];
    int32_t n = 48; /* a class: 8 of 6 bits */
    for (j = 0; j < b->entries; j++)
      if (b->len[j] > n) n = b->len[j];
    if (b->pri) {
      k = b->z > b->lv - 1 - b->z ? b->z : b->lv - 1 - b->z;
      if (b->dims * (k + 2) > n) n = b->dims * (k + 2);
    }
    b->room = 2 * n; /* a decision takes less than 13 bits */
  }
  for (i = 0; i < s->nmap; i++) {
    const V6Map *m = &s->map[i];
    int64_t n = 3;
    for (c = 0; c < s->ch; c++) {
      const V6Floor *f = &s->fl[m->sfl[m->mux[c]]];
      n += 3;
      if (f->type == 0) n += f->order;
      else
        for (j = 0; j < f->parts; j++) n += 1 + f->cdim[f->pcls[j]];
    }
    for (j = 0; j < m->sub; j++) {
      const V6Res *q = &s->res[m->sres[j]];
      int64_t parts, v = 0;
      int32_t L = s->b1 / 2;
      int nc = 0;
      for (c = 0; c < s->ch; c++) nc += m->mux[c] == j;
      if (q->type == 2) {
        L *= nc;
        nc = nc > 0;
      }
      if (q->end < L) L = q->end;
      if (!nc || L <= q->begin) continue;
      parts = (L - q->begin) / q->psz;
      for (k = 0; k < 8; k++) {
        int mx = 0;
        for (c = 0; c < q->ncls; c++)
          if (q->books[c][k] >= 0) {
            const int x = v6_nvec(q, &s->bk[q->books[c][k]]);
            if (x > mx) mx = x;
          }
        v += mx;
      }
      n += nc * parts * (v + 1);
      parts = nc * (parts + s->bk[q->cbook].dims);
      if (parts > bcl) bcl = parts;
    }
    if (n > big) big = n;
  }
  s->maxsym = (int32_t)big;
  V6_NEW(s->y.v, 4 * big);
  V6_NEW(s->yb, 2 * big);
  V6_NEW(s->y.cl, bcl);
  return 1;
}
/* the packet's symbols to s->y: 1 if it was read to its end */
static int v6_parse(V6Setup *s, const uint8_t *p, int n)
{
  V6Syms *const y = &s->y;
  V6Bits r = {p, 1, (int64_t)n * 8, 0};
  int mode, bf, bs, c, i, j, k, e, nz[256], sm;
  const V6Map *m;
#define PUT(x, rm)                                                                                           \
  {                                                                                                          \
    y->v[y->n++] = (uint32_t)(x);                                                                            \
    y->room += rm;                                                                                           \
  }
#define RAW(n) PUT(v6_bits(&r, n), 2 * (n))
#define COD(b)                                                                                               \
  {                                                                                                          \
    e = v6_bk_dec(&s->bk[b], &r);                                                                            \
    if (e < 0) return 0;                                                                                     \
    PUT(e, s->bk[b].room)                                                                                    \
  }
  y->n = 0;
  y->room = 64;
  if (n < 1 || p[0] & 1) return 0;
  RAW(s->modebits)
  mode = y->v[0];
  if (r.eop || mode >= s->nmode) return 0;
  bf = s->mbf[mode];
  bs = bf ? s->b1 : s->b0;
  if (bf) {
    RAW(1)
    RAW(1)
  }
  m = &s->map[s->mmap[mode]];
  for (c = 0; c < s->ch; c++) {
    const V6Floor *f = &s->fl[m->sfl[m->mux[c]]];
    nz[c] = 0;
    if (f->type == 1) {
      int yb = v6_ilog(f->range - 1);
      RAW(1)
      if (!y->v[y->n - 1]) continue;
      RAW(yb)
      RAW(yb)
      for (i = 0; i < f->parts; i++) {
        int cc = f->pcls[i], cv = 0, sb = f->csub[cc];
        if (sb) { COD(f->cmast[cc]) cv = e; }
        for (j = 0; j < f->cdim[cc]; j++) {
          int b = f->sub[cc][cv & ((1 << sb) - 1)];
          cv >>= sb;
          if (b >= 0) COD(b)
        }
      }
      if (r.eop) return 0;
      nz[c] = 1;
    } else {
      RAW(f->ampbits)
      if (!y->v[y->n - 1]) continue;
      RAW(v6_ilog(f->nb))
      k = y->v[y->n - 1];
      if (r.eop || k >= f->nb) return 0;
      k = f->books[k];
      for (i = 0; i < f->order; i += s->bk[k].dims) COD(k) nz[c] = 1;
    }
  }
  for (i = 0; i < m->steps; i++)
    if (nz[m->mag[i]] || nz[m->ang[i]]) nz[m->mag[i]] = nz[m->ang[i]] = 1;
  for (sm = 0; sm < m->sub; sm++) {
    const V6Res *q = &s->res[m->sres[sm]];
    int nc = 0, any = 0, L = bs / 2, lb, le, parts, cpc, ps, pc, t;
    int dn[256];
    for (c = 0; c < s->ch; c++)
      if (m->mux[c] == sm) {
        dn[nc++] = nz[c];
        any |= nz[c];
      }
    if (!nc) continue;
    if (q->type == 2) {
      if (!any) continue;
      L *= nc;
      nc = 1;
      dn[0] = 1;
    }
    lb = q->begin < L ? q->begin : L;
    le = q->end < L ? q->end : L;
    if (le <= lb) continue;
    parts = (le - lb) / q->psz;
    cpc = s->bk[q->cbook].dims;
    uint8_t *const cl = y->cl;
    for (ps = 0; ps < 8; ps++)
      for (pc = 0; pc < parts;) {
        if (!ps)
          for (c = 0; c < nc; c++)
            if (dn[c]) {
              COD(q->cbook) t = e;
              for (j = cpc - 1; j >= 0; j--) {
                cl[c * (parts + cpc) + pc + j] = t % q->ncls;
                t /= q->ncls;
              }
            }
        for (j = 0; j < cpc && pc < parts; j++, pc++)
          for (c = 0; c < nc; c++)
            if (dn[c]) {
              int b = q->books[cl[c * (parts + cpc) + pc]][ps], cnt;
              if (b < 0) continue;
              cnt = v6_nvec(q, &s->bk[b]);
              while (cnt--) COD(b)
            }
      }
  }
  if (r.eop) return 0;
  y->tail = r.pos;
  y->room += 2 * ((int64_t)n * 8 - r.pos);
  return y->room < V6_MAXROOM;
}
