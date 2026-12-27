/* libpoa's test, in C against poa.h, the way an archiver uses it (from
   PPA's pas/lib/test_lib.c, itself from PJA's):

     test_lib FILE...

   Each file through poa_compress and poa_decompress (a file POA does not
   take, or does not make smaller, must say so, and nothing else may fail),
   the same bytes on 1 and 2 threads; a damaged .poa refused. What a newer
   POA would write (a .poa format, a filter version or record)
   must give POA_E_VERSION. Several threads compressing at once must give
   the same bytes, and many short-lived threads must not run out of memory
   (nothing kept per thread). Then every file put
   together into one stream with bytes around them (and false signatures),
   through the filter in read sizes of 1 byte to 1 MiB, and back: the same
   bytes, every time. A damaged filter stream must give an error or other
   bytes, never a crash. Prints a line per check that fails and "N checks,
   M failures" at the end. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "poa.h"
#ifdef _WIN32
#include <windows.h>
#else
#include <pthread.h>
#endif

static int checks, failures;
static void check(int ok, const char *what, const char *name) {
  checks++;
  if (!ok) { failures++; printf("  FAIL  %s %s\n", what, name); }
}

typedef struct { const unsigned char *d; size_t n, p, step; } src_t;
typedef struct { unsigned char *d; size_t n, cap; } dst_t;

static ptrdiff_t rd(void *ctx, void *buf, size_t size) {
  src_t *s = ctx;
  size_t k = s->n - s->p;
  if (k > size) k = size;
  if (k > s->step) k = s->step;
  memcpy(buf, s->d + s->p, k);
  s->p += k;
  return (ptrdiff_t)k;
}
static int wr(void *ctx, const void *buf, size_t size) {
  dst_t *d = ctx;
  if (d->n + size > d->cap) {
    d->cap = (d->n + size) * 2 + 4096;
    d->d = realloc(d->d, d->cap);
    if (!d->d) return -1;
  }
  memcpy(d->d + d->n, buf, size);
  d->n += size;
  return 0;
}

static unsigned char *slurp(const char *name, size_t *n) {
  FILE *f = fopen(name, "rb");
  if (!f) return 0;
  fseek(f, 0, SEEK_END);
  long k = ftell(f);
  fseek(f, 0, SEEK_SET);
  unsigned char *d = malloc(k > 0 ? (size_t)k : 1);
  *n = fread(d, 1, (size_t)k, f);
  fclose(f);
  return d;
}

/* a filter stream through the decoder: its result */
static int filter_result(const unsigned char *a, size_t an) {
  src_t ia = {a, an, 0, 4096};
  dst_t o = {0};
  int r = poa_filter_decode(rd, &ia, wr, &o, 1);
  free(o.d);
  return r;
}

/* what a newer POA wrote: POA_E_VERSION, never POA_E_DATA nor a crash. poa
   is a .poa (poa_compress's): its format byte is byte 4 */
static void versions(const unsigned char *poa, size_t pn) {
  unsigned char *p = malloc(pn);
  void *back = 0;
  size_t bn = 0;
  int bad = 0;
  memcpy(p, poa, pn);
  for (int v = 7; v < 256; v++) {
    p[4] = (unsigned char)v;
    bad += poa_decompress(p, pn, &back, &bn, 0, 1) != POA_E_VERSION;
    poa_free(back); back = 0;
  }
  check(bad == 0, "a .poa of format 7 to 255: POA_E_VERSION", "");
  p[4] = 0;
  check(poa_decompress(p, pn, &back, &bn, 0, 1) == POA_E_DATA, "a .poa of format 0: POA_E_DATA", "");
  poa_free(back);
  free(p);
  static const unsigned char f2[] = {'P', 'O', 'A', 'F', 2, 0xFF}, f1end[] = {'P', 'O', 'A', 'F', 1, 0xFF},
    f1cut[] = {'P', 'O', 'A', 'F', 1};
  check(filter_result(f2, sizeof f2) == POA_E_VERSION, "filter version 2: POA_E_VERSION", "");
  check(filter_result(f1end, sizeof f1end) == POA_OK, "filter version 1, empty", "");
  check(filter_result(f1cut, sizeof f1cut) == POA_E_DATA, "filter version 1 cut short: POA_E_DATA", "");
  bad = 0;
  for (int t = 0x02; t < 0xFF; t++) {
    /* a raw record first, then the unknown one */
    unsigned char s1[] = {'P', 'O', 'A', 'F', 1, 0x00, 0x01, 'x', (unsigned char)t, 0x01, 0x01, 0xFF};
    bad += filter_result(s1, sizeof s1) != POA_E_VERSION;
  }
  check(bad == 0, "filter records 02 to FE: POA_E_VERSION", "");
  bad = 0;
  for (int v = 7; v < 256; v++) {
    /* a file of 100 bytes whose .poa (30 bytes, a header alone) is of format v */
    unsigned char s1[5 + 3 + 30 + 1] = {'P', 'O', 'A', 'F', 1, 0x01, 100, 30, 'P', 'O', 'A', 0x1A, (unsigned char)v, 0, 100};
    s1[sizeof s1 - 1] = 0xFF;
    bad += filter_result(s1, sizeof s1) != POA_E_VERSION;
  }
  check(bad == 0, "a filter record whose .poa is of format 7 to 255: POA_E_VERSION", "");
  printf("what a newer POA wrote: POA_E_VERSION (.poa format, filter version and records)\n");
}

/* ---------- threads ---------- */

typedef struct { const unsigned char *d; size_t n; void *out; size_t on; int r; } work_t;

#ifdef _WIN32
static DWORD WINAPI worker(LPVOID arg) {
  work_t *w = arg;
  w->r = poa_compress(w->d, w->n, &w->out, &w->on, 1);
  return 0;
}
static void run_threads(work_t *w, int n) {
  HANDLE h[16];
  for (int k = 0; k < n; k++) h[k] = CreateThread(NULL, 0, worker, &w[k], 0, NULL);
  for (int k = 0; k < n; k++) { WaitForSingleObject(h[k], INFINITE); CloseHandle(h[k]); }
}
#else
static void *worker(void *arg) {
  work_t *w = arg;
  w->r = poa_compress(w->d, w->n, &w->out, &w->on, 1);
  return 0;
}
static void run_threads(work_t *w, int n) {
  pthread_t t[16];
  for (int k = 0; k < n; k++) pthread_create(&t[k], NULL, worker, &w[k]);
  for (int k = 0; k < n; k++) pthread_join(t[k], NULL);
}
#endif

/* the same file from 4 threads at once, 3 rounds, then 40 threads one after
   another (each its own models, given back when it returns): the same
   bytes as on the main thread, every time */
static void threads_test(const unsigned char *d, size_t n, const void *want, size_t wn, const char *name) {
  work_t w[16];
  int bad = 0;
  for (int round = 0; round < 3; round++) {
    for (int k = 0; k < 4; k++) { w[k].d = d; w[k].n = n; w[k].out = 0; w[k].on = 0; w[k].r = -1; }
    run_threads(w, 4);
    for (int k = 0; k < 4; k++) {
      bad += w[k].r != POA_OK || w[k].on != wn || memcmp(w[k].out, want, wn) != 0;
      poa_free(w[k].out);
    }
  }
  check(bad == 0, "4 threads at once: the same bytes", name);
  bad = 0;
  for (int k = 0; k < 40; k++) {
    w[0].d = d; w[0].n = n; w[0].out = 0; w[0].on = 0; w[0].r = -1;
    run_threads(w, 1);
    bad += w[0].r != POA_OK || w[0].on != wn || memcmp(w[0].out, want, wn) != 0;
    poa_free(w[0].out);
  }
  check(bad == 0, "40 short-lived threads: the same bytes", name);
  printf("threads (%s): 4 at once, 3 rounds, and 40 one after another: %s\n", name, bad ? "FAILED" : "the same bytes");
}

/* The packets of the first logical stream of an Ogg file (no CRC check,
   pages in order): enough to take a Vorbis file apart for poa_vorbis_*. */
static size_t ogg_packets(const unsigned char *d, size_t n, unsigned char **pk, uint32_t **sz) {
  size_t cnt = 0, cap = 0, pos = 0, len = 0, have = 0;
  unsigned char *cur = 0;
  uint32_t serial = 0;
  int first = 1;
  *pk = 0; *sz = 0;
  size_t pkn = 0;
  while (pos + 27 <= n && memcmp(d + pos, "OggS", 4) == 0) {
    uint32_t s = d[pos + 14] | d[pos + 15] << 8 | d[pos + 16] << 16 | (uint32_t)d[pos + 17] << 24;
    int nseg = d[pos + 26];
    size_t data = pos + 27 + nseg, k = data;
    if (first) { serial = s; first = 0; }
    for (int i = 0; i < nseg && s == serial; i++) {
      int l = d[pos + 27 + i];
      if (have + l > cap) { cap = (have + l) * 2 + 64; cur = realloc(cur, cap); }
      memcpy(cur + have, d + k, l); have += l; k += l;
      if (l < 255) {
        *pk = realloc(*pk, pkn + have + 1); memcpy(*pk + pkn, cur, have); pkn += have;
        *sz = realloc(*sz, (cnt + 1) * sizeof **sz); (*sz)[cnt++] = (uint32_t)have;
        have = 0;
      }
    }
    for (int i = 0; i < nseg; i++) len += d[pos + 27 + i];
    pos = data + len;
    len = 0;
  }
  free(cur);
  return cnt;
}

static uint32_t crc32z(const unsigned char *p, size_t n) {
  uint32_t c = 0xFFFFFFFFu;
  for (size_t i = 0; i < n; i++) {
    c ^= p[i];
    for (int j = 0; j < 8; j++) c = c & 1 ? (c >> 1) ^ 0xEDB88320u : c >> 1;
  }
  return ~c;
}

/* poa_vorbis_*: a Vorbis file's audio packets, without its pages and
   headers, with the setup given and by its CRC32; then back */
static void vorbis_packets(const char *name) {
  size_t n;
  unsigned char *d = slurp(name, &n), *pk = 0;
  uint32_t *sz = 0;
  if (!d) { check(0, "read", name); return; }
  size_t cnt = ogg_packets(d, n, &pk, &sz);
  check(cnt > 3 && pk[0] == 1 && sz[0] == 30, "a Vorbis file for poa_vorbis_*", name);
  if (cnt <= 3) { free(d); free(pk); free(sz); return; }
  int ch = pk[11], b0 = 1 << (pk[28] & 15), b1 = 1 << (pk[28] >> 4);
  uint32_t rate = pk[12] | pk[13] << 8 | pk[14] << 16 | (uint32_t)pk[15] << 24;
  const unsigned char *setup = pk + sz[0] + sz[1], *audio = setup + sz[2];
  size_t total = 0;
  for (size_t i = 3; i < cnt; i++) total += sz[i];
  for (int bycrc = 0; bycrc < 2; bycrc++) {
    void *c = 0, *bp = 0;
    size_t cn = 0, bn = 0, bc = 0;
    uint32_t *bs = 0;
    int r = poa_vorbis_compress(ch, rate, crc32z(setup, sz[2]), bycrc ? 0 : setup, bycrc ? 0 : sz[2], b0, b1,
                                audio, sz + 3, cnt - 3, &c, &cn, 1);
    if (bycrc && r == POA_E_NOT_TAKEN) { printf("poa_vorbis: %s's setup is not in the dictionary\n", name); continue; }
    check(r == POA_OK && cn < total, bycrc ? "poa_vorbis_compress, setup by CRC32" : "poa_vorbis_compress", name);
    if (r != POA_OK) continue;
    r = poa_vorbis_decompress(c, cn, &bp, &bn, &bs, &bc, 0, 1);
    check(r == POA_OK && bc == cnt - 3 && bn == total && memcmp(bp, audio, total) == 0
          && memcmp(bs, sz + 3, bc * sizeof *bs) == 0, "poa_vorbis_decompress: the same packets", name);
    poa_free(bp); poa_free(bs); bp = 0; bs = 0;
    r = poa_vorbis_decompress(c, cn, &bp, &bn, &bs, &bc, total - 1, 1);
    check(r == POA_E_MEMORY, "poa_vorbis_decompress, max_size below the packets: POA_E_MEMORY", name);
    poa_free(bp); poa_free(bs); bp = 0; bs = 0;
    /* a plain .poa of an Ogg file is not one of these */
    void *q = 0; size_t qn = 0;
    if (poa_compress(d, n, &q, &qn, 1) == POA_OK) {
      r = poa_vorbis_decompress(q, qn, &bp, &bn, &bs, &bc, 0, 1);
      check(r == POA_E_DATA, "poa_vorbis_decompress of another .poa: POA_E_DATA", name);
      poa_free(bp); poa_free(bs); bp = 0; bs = 0;
    }
    poa_free(q);
    int refused = 0;
    for (int k = 0; k < 200; k++) {                /* damaged: refused or other packets, no crash */
      unsigned char *e = malloc(cn);
      memcpy(e, c, cn);
      e[(k * 7919u + 13) % cn] ^= (unsigned char)(1 + k % 255);
      r = poa_vorbis_decompress(e, cn, &bp, &bn, &bs, &bc, 0, 1);
      refused += r != POA_OK;
      poa_free(bp); poa_free(bs); bp = 0; bs = 0;
      free(e);
    }
    printf("poa_vorbis%s: %zu packets, %zu -> %zu bytes, back; %d of 200 damaged refused\n",
           bycrc ? " (setup by CRC32)" : "", cnt - 3, total, cn, refused);
    poa_free(c);
  }
  {                                                /* bad arguments, an unknown setup */
    void *c = 0; size_t cn = 0;
    check(poa_vorbis_compress(0, rate, 0, setup, sz[2], b0, b1, audio, sz + 3, cnt - 3, &c, &cn, 1) == POA_E_ARG,
          "poa_vorbis_compress, 0 channels: POA_E_ARG", name);
    check(poa_vorbis_compress(ch, rate, 0, setup, sz[2], b0, b1, audio, sz + 3, cnt - 3, 0, &cn, 1) == POA_E_ARG,
          "poa_vorbis_compress, null out: POA_E_ARG", name);
    check(poa_vorbis_compress(ch, rate, 0x12345678u, 0, 0, b0, b1, audio, sz + 3, cnt - 3, &c, &cn, 1) == POA_E_NOT_TAKEN,
          "poa_vorbis_compress, an unknown setup CRC32: POA_E_NOT_TAKEN", name);
    check(poa_vorbis_compress(ch, rate, 0, setup, sz[2], 300, b1, audio, sz + 3, cnt - 3, &c, &cn, 1) == POA_E_NOT_TAKEN,
          "poa_vorbis_compress, a block size not a power of two: POA_E_NOT_TAKEN", name);
    check(poa_vorbis_decompress(0, 5, 0, 0, 0, 0, 0, 1) == POA_E_ARG, "poa_vorbis_decompress, null: POA_E_ARG", name);
  }
  free(d); free(pk); free(sz);
}

static unsigned char *twice;   /* a file POA takes, room for two */
static size_t twice_n;

/* IMA ADPCM as FMOD's: a sound made here (integers only: the same one
   everywhere), so that its stream's bytes can be told too */
static uint32_t ima_rnd;
static int ima_noise(int n) { ima_rnd = ima_rnd * 1664525u + 1013904223u; return (int)((ima_rnd >> 16) % (unsigned)(2 * n + 1)) - n; }
static size_t ima_sound(unsigned char *b, int ch, int blocks, int loud) {
  static const int st[89] = {7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,73,80,88,97,107,118,
    130,143,157,173,190,209,230,253,279,307,337,371,408,449,494,544,598,658,724,796,876,963,1060,1166,1282,1411,1552,
    1707,1878,2066,2272,2499,2749,3024,3327,3660,4026,4428,4871,5358,5894,6484,7132,7845,8630,9493,10442,11487,12635,
    13899,15289,16818,18500,20350,22385,24623,27086,29794,32767};
  static const int ix[8] = {-1, -1, -1, -1, 2, 4, 6, 8};
  int x[2] = {0, 0}, v[2] = {900, -700}, idx[2] = {0, 0}, k, c, s;
  ima_rnd = 1;
  memset(b, 0, (size_t)blocks * 36 * ch);
  for (k = 0; k < blocks; k++, b += 36 * ch) {
    int p[2] = {0, 0};
    for (s = 0; s < 64; s++)
      for (c = 0; c < ch; c++) {
        /* two slow turns (a wave each), and noise */
        int y, d, q = 0, t = st[idx[c]], e;
        v[c] -= x[c] / (c ? 90 : 60);
        x[c] += v[c];
        y = loud == 1 ? (x[c] > 0 ? 32767 : -32768) : x[c] + ima_noise(200);
        if (loud == 2 && k % 200 >= 100) y = k % 200 < 170 ? 0 : 20000; /* silence, and a flat stretch */
        y = y > 32767 ? 32767 : y < -32768 ? -32768 : y;
        if (!s) {
          p[c] = y;
          b[4 * c] = (unsigned char)y; b[4 * c + 1] = (unsigned char)(y >> 8); b[4 * c + 2] = (unsigned char)idx[c];
          continue;
        }
        d = y - p[c];
        if (d < 0) { q = 8; d = -d; }
        e = t >> 3;
        if (d >= t) { q |= 4; d -= t; e += t; }
        if (d >= t >> 1) { q |= 2; d -= t >> 1; e += t >> 1; }
        if (d >= t >> 2) { q |= 1; e += t >> 2; }
        p[c] += q & 8 ? -e : e;
        p[c] = p[c] > 32767 ? 32767 : p[c] < -32768 ? -32768 : p[c];
        idx[c] += ix[q & 7];
        idx[c] = idx[c] < 0 ? 0 : idx[c] > 88 ? 88 : idx[c];
        b[4 * ch + (s - 1) / 8 * 4 * ch + 4 * c + ((s - 1) >> 1 & 3)] |= (unsigned char)((s - 1) & 1 ? q << 4 : q);
      }
  }
  return (size_t)blocks * 36 * ch;
}
static void ima(void) {
  /* what 0.8.0 writes for each: the streams' CRC32 */
  static const uint32_t want[6] = {0x2DDDB351u, 0xDC2562E0u, 0xEAA81EE4u, 0xAC0042F5u, 0x5FD12B9Fu, 0x78CD8CEAu};
  unsigned char *b = malloc(80000), *h;
  void *c = 0, *o = 0;
  size_t n, cn, on, i;
  int t, r;
  for (t = 0; t < 6; t++) {
    char name[24];
    sprintf(name, "ima sound %d", t);
    n = ima_sound(b, 1 + (t & 1), 500, t >> 1);
    if (t & 1) for (i = 0; i < 7; i++) b[n++] = (unsigned char)(i * 37);
    r = poa_ima_compress(1 + (t & 1), b, n, &c, &cn, 1);
    check(r == POA_OK && cn < n, "poa_ima_compress", name);
    if (r) continue;
    if (crc32z(c, cn) != want[t]) printf("  %s: %u bytes, CRC32 0x%08X\n", name, (unsigned)cn, (unsigned)crc32z(c, cn));
    check(crc32z(c, cn) == want[t], "poa_ima_compress: the bytes 0.8.0 writes", name);
    r = poa_ima_decompress(c, cn, &o, &on, 0, 2);
    check(r == POA_OK && on == n && !memcmp(o, b, n), "poa_ima_decompress", name);
    poa_free(o);
    check(poa_ima_decompress(c, cn, &o, &on, n - 1, 1) == POA_E_MEMORY && !o, "poa_ima_decompress, max_size", name);
    h = malloc(cn);
    for (i = 0; i < cn; i += i < 20 ? 1 : cn / 9) {
      memcpy(h, c, cn);
      h[i] ^= 0x40;
      r = poa_ima_decompress(h, cn, &o, &on, 1 << 20, 1);
      check(i == 4 ? r == POA_E_VERSION : r == POA_E_DATA || r == POA_E_MEMORY, "poa_ima_decompress, a changed byte", name);
      if (!r) poa_free(o);
    }
    for (i = 0; i < cn; i += i < 20 ? 1 : cn / 5) {
      r = poa_ima_decompress(c, i, &o, &on, 1 << 20, 1);
      check(r == POA_E_DATA, "poa_ima_decompress, cut short", name);
      if (!r) poa_free(o);
    }
    free(h);
    poa_free(c);
  }
  n = ima_sound(b, 1, 500, 0);
  check(poa_ima_compress(3, b, n, &c, &cn, 1) == POA_E_NOT_TAKEN, "poa_ima_compress, 3 channels", "");
  check(poa_ima_compress(0, b, n, &c, &cn, 1) == POA_E_ARG, "poa_ima_compress, 0 channels", "");
  check(poa_ima_compress(1, 0, n, &c, &cn, 1) == POA_E_ARG, "poa_ima_compress, null data", "");
  check(poa_ima_compress(1, b, 0, &c, &cn, 1) == POA_E_NOT_TAKEN, "poa_ima_compress, nothing", "");
  for (i = 0; i < n; i++) b[i] = (unsigned char)ima_noise(127);
  check(poa_ima_compress(1, b, n, &c, &cn, 1) == POA_E_NOT_TAKEN, "poa_ima_compress, noise", "");
  for (i = 0; i < n; i += 36) b[i + 2] = b[i + 3] = 0;
  for (i = 0; i < 400; i += i < 80 ? 1 : 13) { /* short ones of silence: smaller, or not taken; none lost */
    unsigned char z[400] = {0};
    r = poa_ima_compress(1 + (i & 1), z, i, &c, &cn, 1);
    check(i >= 72 ? r == POA_OK && cn < i && poa_ima_decompress(c, cn, &o, &on, 0, 1) == POA_OK && on == i && !memcmp(o, z, i)
                  : r == POA_OK || r == POA_E_NOT_TAKEN, "poa_ima_compress, a short one", "");
    if (i >= 72) poa_free(o);
    poa_free(c);
  }
  r = poa_ima_compress(1, b, n, &c, &cn, 1); /* the headers' bytes are saved, the noise is not */
  check(r == POA_OK && cn < n && poa_ima_decompress(c, cn, &o, &on, 0, 1) == POA_OK && on == n && !memcmp(o, b, n),
        "poa_ima_compress, noise with headers", "");
  poa_free(o);
  poa_free(c);
  free(b);
}

int main(int argc, char **argv) {
  setvbuf(stdout, NULL, _IONBF, 0);   /* every line out at once, even if a check hangs */
  ima();
  printf("%s\n", poa_version());
  unsigned char *all = 0;
  size_t alln = 0, taken = 0, insum = 0, outsum = 0;
  unsigned seed = 1;
  int versioned = 0, threaded = 0;
  for (int a = 1; a < argc; a++) {
    size_t n;
    unsigned char *d = slurp(argv[a], &n);
    if (!d) { check(0, "read", argv[a]); continue; }
    void *p = 0, *back = 0;
    size_t pn = 0, bn = 0;
    int r = poa_compress(d, n, &p, &pn, 2);
    check(r == POA_OK || r == POA_E_NOT_TAKEN, "compress", argv[a]);
    if (r == POA_OK && !versioned && pn > 40 && n > 8 && d[0] == 'O' && !(((unsigned char *)p)[5] & 1)) {
      versions(p, pn);
      versioned = 1;
    }
    if (r == POA_OK) {
      void *p2 = 0;                                /* again, on one thread */
      size_t pn2 = 0;
      check(poa_compress(d, n, &p2, &pn2, 1) == POA_OK && pn2 == pn && memcmp(p2, p, pn) == 0,
            "the same bytes on 1 thread", argv[a]);
      poa_free(p2);
      if (!threaded) { threads_test(d, n, p, pn, argv[a]); threaded = 1; }
      taken++; insum += n; outsum += pn;
      r = poa_decompress(p, pn, &back, &bn, 0, 2);
      check(r == POA_OK && bn == n && memcmp(back, d, n) == 0, "decompress", argv[a]);
      poa_free(back); back = 0;
      r = poa_decompress(p, pn, &back, &bn, n - 1, 1);
      check(r == POA_E_MEMORY, "decompress, max_size below the original: POA_E_MEMORY", argv[a]);
      poa_free(back);
      if (pn > 40) {                               /* one flipped byte: caught */
        ((unsigned char *)p)[pn / 2] ^= 0x55;
        back = 0;
        r = poa_decompress(p, pn, &back, &bn, 0, 1);
        check(r != POA_OK, "damaged .poa refused", argv[a]);
        poa_free(back);
      }
    }
    poa_free(p);
    if (!twice && taken && d[0] == 'O') {                  /* the first Ogg one taken, for the test of a file with no EOS */
      twice = malloc(2 * n + 4);
      memset(twice, 0, 2 * n + 4);
      memcpy(twice, d, n);
      twice_n = n;
    }
    /* the stream: some bytes, a false signature, the file */
    size_t junk = (seed = seed * 1103515245u + 12345u) % 3000;
    all = realloc(all, alln + junk + n + 12);
    for (size_t k = 0; k < junk; k++) all[alln++] = (unsigned char)((seed >> (k % 24)) ^ k);
    static const unsigned char fake[12] = {'O', 'g', 'g', 'S', 0, 2, 0, 0, 0, 0, 0, 13};
    memcpy(all + alln, fake, sizeof fake); alln += sizeof fake;
    memcpy(all + alln, d, n); alln += n;
    free(d);
  }
  printf("%zu of %d files taken: %zu -> %zu bytes as .poa\n", taken, argc - 1, insum, outsum);
  check(versioned, "an Ogg file for the version checks", "");
  check(threaded, "an Ogg file for the thread checks", "");
  {                                                /* null pointers: an error, not a crash */
    static const unsigned char some[8] = {'O', 'g', 'g', 'S', 0, 2, 0, 0};
    void *p = 0;
    size_t pn = 0;
    check(poa_compress(some, 8, NULL, &pn, 1) == POA_E_ARG, "compress, null out", "");
    check(poa_compress(some, 8, &p, NULL, 1) == POA_E_ARG, "compress, null out_size", "");
    check(poa_decompress(some, 8, NULL, &pn, 0, 1) == POA_E_ARG, "decompress, null out", "");
    check(poa_decompress(some, 8, &p, NULL, 0, 1) == POA_E_ARG, "decompress, null out_size", "");
    check(poa_compress(NULL, 0, &p, &pn, 1) == POA_E_NOT_TAKEN, "compress, nothing: not taken", "");
    check(poa_compress(some, 8, &p, &pn, 1) == POA_E_NOT_TAKEN, "compress, a signature alone: not taken", "");
    check(poa_filter_encode(NULL, NULL, NULL, NULL, 1) == POA_E_ARG, "filter, null functions", "");
    check(poa_filter_decode(NULL, NULL, NULL, NULL, 1) == POA_E_ARG, "filter decode, null functions", "");
  }
  static const size_t steps[] = {1 << 20, 4096, 1000, 7, 1};
  dst_t enc = {0};
  for (unsigned s = 0; s < sizeof steps / sizeof steps[0]; s++) {
    if (steps[s] < 1000 && alln > (8u << 20)) continue;   /* byte by byte only on small sets */
    src_t in = {all, alln, 0, steps[s]};
    dst_t e = {0}, b = {0};
    int r = poa_filter_encode(rd, &in, wr, &e, 4);
    check(r == POA_OK, "filter encode", "");
    src_t in2 = {e.d, e.n, 0, steps[s]};
    r = poa_filter_decode(rd, &in2, wr, &b, 4);
    check(r == POA_OK && b.n == alln && memcmp(b.d, all, alln) == 0, "filter round trip", "");
    if (s > 0) check(e.n == enc.n && memcmp(e.d, enc.d, e.n) == 0, "filter: the same stream whatever the reads", "");
    printf("filter, reads of %zu: %zu -> %zu bytes, %s\n", steps[s], alln, e.n,
           r == POA_OK && b.n == alln ? "back" : "NOT back");
    if (s == 0) enc = e; else free(e.d);
    free(b.d);
  }
  check(enc.n < alln, "filter: smaller", "");
  /* the same stream on one thread: the same bytes */
  {
    src_t in = {all, alln, 0, 1 << 20};
    dst_t e = {0};
    check(poa_filter_encode(rd, &in, wr, &e, 1) == POA_OK && e.n == enc.n && memcmp(e.d, enc.d, e.n) == 0,
          "filter: the same stream on 1 thread", "");
    free(e.d);
  }
  /* a file with no EOS page, then a copy of it: two records, the same bytes
     twice (what a coder after the filter in a solid block matches), not one
     of both files */
  {
    size_t cut = twice_n;
    while (cut > 0 && memcmp(twice + cut, "OggS", 4) != 0) cut--;   /* its last page */
    memmove(twice + cut, twice, cut);
    src_t in1 = {twice, cut, 0, 4096}, in2 = {twice, 2 * cut, 0, 4096};
    dst_t e1 = {0}, e2 = {0}, b = {0};
    check(cut > 0 && poa_filter_encode(rd, &in1, wr, &e1, 1) == POA_OK && e1.n < cut,
          "filter: a file with no EOS taken", "");
    check(poa_filter_encode(rd, &in2, wr, &e2, 2) == POA_OK && e2.n == 2 * e1.n - 6,   /* one magic, one end */
          "filter: a file with no EOS twice: the same record twice", "");
    src_t in3 = {e2.d, e2.n, 0, 4096};
    check(poa_filter_decode(rd, &in3, wr, &b, 1) == POA_OK && b.n == 2 * cut && memcmp(b.d, twice, b.n) == 0,
          "filter: a file with no EOS twice, round trip", "");
    printf("filter, a file with no EOS: %zu bytes; twice: %zu\n", e1.n, e2.n);
    free(e1.d); free(e2.d); free(b.d); free(twice);
  }
  /* damaged filter streams: about 300 bytes spread over the stream
     flipped, one at a time, and cut short at a few places */
  int bad = 0, same = 0;
  for (size_t k = 0; k < enc.n; k += enc.n / 300 + 1) {
    enc.d[k] ^= 0x41;
    src_t in = {enc.d, enc.n, 0, 1 << 20};
    dst_t b = {0};
    int r = poa_filter_decode(rd, &in, wr, &b, 1);
    if (r != POA_OK) bad++;
    else same += b.n == alln && memcmp(b.d, all, alln) == 0;
    free(b.d);
    enc.d[k] ^= 0x41;
  }
  for (size_t cut = 0; cut < enc.n; cut += enc.n / 7 + 1) {
    src_t in = {enc.d, cut, 0, 1 << 20};
    dst_t b = {0};
    check(poa_filter_decode(rd, &in, wr, &b, 1) != POA_OK, "cut filter stream refused", "");
    free(b.d);
  }
  printf("damaged filter streams: %d refused, %d decoded the same, the rest other bytes, no crash\n",
         bad, same);
  free(enc.d);
  free(all);
  for (int a = 1; a < argc; a++)
    if (strstr(argv[a], "vorbis_click.ogg")) vorbis_packets(argv[a]);
  printf("%d checks, %d failures\n", checks, failures);
  return failures != 0;
}
