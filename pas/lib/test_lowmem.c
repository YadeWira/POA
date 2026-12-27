/* libpoa with almost no memory: every call has to come back, with
   POA_E_MEMORY (or POA_E_NOT_TAKEN from a compressor) or with a right
   result, the process has to live, and the library has to work again once
   there is memory (ytool, 12/2026: FreePascal's raise takes memory itself,
   and with none left it ended the host, exit 217).

     test_lowmem [-v] [-2] FILE.ogg...      -2: every other limit

   For each call and file, processes of 8 threads under limits that go from
   nothing to spare up to where most calls work: RLIMIT_AS on Unix, a job's
   process memory on Windows (or, in a 32-bit process where a job is not to
   be had, its addresses). macOS does not keep to RLIMIT_AS: nothing to see
   there. */
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#define PSAPI_VERSION 1      /* XP */
#include <windows.h>
#include <psapi.h>
#define popen _popen
#define pclose _pclose
#else
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#endif
#include "poa.h"

enum { THREADS = 8, ROUNDS = 3, STEPS = 24, CHILDREN = 4, OPN = 7 };
static const char *OPS[] = { "decompress", "vorbis_decompress", "compress", "filter_decode", "filter_encode",
  "7-Zip decode", "7-Zip encode" };
static uint8_t *orig, *stream; static void *packed, *pk; static size_t on, pn, sn, pkn, pkc;
static int op;

typedef struct { const uint8_t *d; size_t n, p; } src_t;
typedef struct { uint8_t *d; size_t n, cap; } dst_t;
static ptrdiff_t rd(void *c, void *b, size_t k) {
  src_t *s = c; if (k > s->n - s->p) k = s->n - s->p;
  memcpy(b, s->d + s->p, k); s->p += k; return (ptrdiff_t)k;
}
static int wr(void *c, const void *b, size_t k) {
  dst_t *d = c; if (d->n + k > d->cap) return 1;
  memcpy(d->d + d->n, b, k); d->n += k; return 0;
}

/* 7-Zip's way in (poa7z.c): Code is the fourth of a coder's functions, Read
   and Write the fourth of a stream's */
#ifdef _WIN32
#define COM __stdcall
#else
#define COM
#endif
typedef struct { uint32_t a; uint16_t b, c; uint8_t d[8]; } guid;
static const guid CODER = { 0x23170F69, 0x40C1, 0x278A, { 0, 0, 0, 4, 0, 5, 0, 0 } };
typedef int32_t (COM *create_t)(uint32_t, const guid *, void **);
typedef int32_t (COM *code_t)(void *, void *, void *, const uint64_t *, const uint64_t *, void *);
typedef struct { void **vt; void *s; } com_t;
static int32_t COM z_rd(void *t, void *b, uint32_t k, uint32_t *g) { *g = (uint32_t)rd(((com_t *)t)->s, b, k); return 0; }
static int32_t COM z_wr(void *t, const void *b, uint32_t k, uint32_t *g) {
  if (wr(((com_t *)t)->s, b, k)) return -1;
  if (g) *g = k;
  return 0;
}
static void *RVT[4] = { 0, 0, 0, (void *)z_rd }, *WVT[4] = { 0, 0, 0, (void *)z_wr };
#ifndef _WIN32
int32_t CreateDecoder(uint32_t, const guid *, void **);
int32_t CreateEncoder(uint32_t, const guid *, void **);
#endif
static void *coder(int encode) {
  void *o = NULL;
#ifdef _WIN32
  create_t f = (create_t)(void *)GetProcAddress(GetModuleHandleA("poa.dll"), encode ? "CreateEncoder" : "CreateDecoder");
#else
  create_t f = encode ? CreateEncoder : CreateDecoder;
#endif
  return f && !f(0, &CODER, &o) ? o : NULL;
}
static int z_code(void *c, src_t *s, dst_t *d) {
  com_t i = { RVT, s }, o = { WVT, d };
  uint32_t r = (uint32_t)((code_t)(*(void ***)c)[3])(c, &i, &o, NULL, NULL, NULL);
  return r == 0 ? 0 : r == 0x8007000E ? POA_E_MEMORY : (int)r;
}

/* the filter's encoder stores a file it has no memory to recompress: a
   longer stream than the usual one. Kept, and decoded once the limit is
   off */
typedef struct { int n[3]; uint8_t *room, *odd; size_t oddn; void *enc, *dec; } w_t;
static int odd(w_t *w, const void *d, size_t n) {
  if (n > on + sn + 65536) return 2;
  memcpy(w->odd, d, n); w->oddn = n; return 0;
}

static int wrong(const char *what, int r) { fprintf(stderr, "%s: error %d under the limit\n", what, r); return 2; }

/* 0 a result, 1 an error that says so, 2 wrong */
static int one(w_t *w) {
  void *o = NULL; size_t n = 0; int r, bad;
  if (op == 0) {
    r = poa_decompress(packed, pn, &o, &n, 0, 1);
    if (r) return r == POA_E_MEMORY ? 1 : wrong(OPS[op], r);
    bad = n != on || memcmp(o, orig, n); poa_free(o); return bad ? 2 : 0;
  }
  if (op == 1) {
    uint32_t *s = NULL; size_t c = 0;
    r = poa_vorbis_decompress(packed, pn, &o, &n, &s, &c, 0, 1);
    if (r) return r == POA_E_MEMORY ? 1 : wrong(OPS[op], r);
    bad = n != pkn || c != pkc || memcmp(o, pk, n); poa_free(o); poa_free(s); return bad ? 2 : 0;
  }
  if (op == 2) {
    r = poa_compress(orig, on, &o, &n, 2);
    if (r) return r == POA_E_MEMORY || r == POA_E_NOT_TAKEN ? 1 : wrong(OPS[op], r);
    bad = n != pn || memcmp(o, packed, n);   /* the same bytes as ever, or an error */ poa_free(o); return bad ? 2 : 0;
  }
  uint8_t *room = w->room;
  int dec = op == 3 || op == 5;
  src_t s = { dec ? stream : orig, dec ? sn : on, 0 };
  dst_t d = { room, 0, on + sn + 65536 };
  r = op == 3 ? poa_filter_decode(rd, &s, wr, &d, 2) : op == 4 ? poa_filter_encode(rd, &s, wr, &d, 2)
      : z_code(dec ? w->dec : w->enc, &s, &d);
  if (r) return r == POA_E_MEMORY ? 1 : wrong(OPS[op], r);
  if (dec) return d.n != on || memcmp(d.d, orig, on) ? 2 : 0;
  return d.n == sn && !memcmp(d.d, stream, sn) ? 0 : odd(w, d.d, d.n);
}

/* every thread there: macOS has no pthread_barrier */
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t all = PTHREAD_COND_INITIALIZER;
static int here, turn;
static void meet(void) {
  pthread_mutex_lock(&lock);
  int t = turn;
  if (++here == THREADS + 1) { here = 0; turn++; pthread_cond_broadcast(&all); }
  else while (t == turn) pthread_cond_wait(&all, &lock);
  pthread_mutex_unlock(&lock);
}
static void *work(void *a) {
  w_t *w = a;
  meet();   /* every thread is there before the limit */
  meet();
  for (int i = 0; i < ROUNDS; i++) w->n[one(w)]++;
  return NULL;
}

#ifdef _WIN32
static HANDLE job;
/* where a job is not to be had (inside another one, before Windows 8), in a
   32-bit process: the addresses taken, all but `spare` */
static void *held[4096]; static int heldn;
static int fill(size_t spare) {
  for (size_t k = (size_t)256 << 20; k >= 1 << 20; k /= 2)
    while (heldn < 4096 && (held[heldn] = VirtualAlloc(NULL, k, MEM_RESERVE, PAGE_NOACCESS))) heldn++;
  /* the last ones are of 1 MB */
  for (size_t s = 0; s < spare && heldn > 0; s += 1 << 20) VirtualFree(held[--heldn], 0, MEM_RELEASE);
  return 1;
}
static void limit(size_t spare) {
  PROCESS_MEMORY_COUNTERS_EX m; JOBOBJECT_EXTENDED_LIMIT_INFORMATION l;
  memset(&l, 0, sizeof l); memset(&m, 0, sizeof m);
  GetProcessMemoryInfo(GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS *)&m, sizeof m);
  l.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_PROCESS_MEMORY;
  l.ProcessMemoryLimit = m.PagefileUsage + spare;
  job = CreateJobObject(NULL, NULL);
  if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &l, sizeof l)
      || !AssignProcessToJobObject(job, GetCurrentProcess())) {
    job = NULL;
    if (sizeof(void *) == 4 && fill(spare)) return;
    fprintf(stderr, "no job limit (%lu)\n", GetLastError()); exit(96);
  }
}
static void unlimit(void) {
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION l; memset(&l, 0, sizeof l);
  while (heldn > 0) VirtualFree(held[--heldn], 0, MEM_RELEASE);
  if (job) SetInformationJobObject(job, JobObjectExtendedLimitInformation, &l, sizeof l);
}
#else
static struct rlimit was;
static void limit(size_t spare) {
  size_t p = 0; FILE *f = fopen("/proc/self/statm", "r"); struct rlimit l;
  if (f) { if (fscanf(f, "%zu", &p) != 1) p = 0; fclose(f); }
  getrlimit(RLIMIT_AS, &was); l = was; l.rlim_cur = p * (size_t)sysconf(_SC_PAGESIZE) + spare;
#ifdef __APPLE__
  setrlimit(RLIMIT_AS, &l);                       /* refused or not kept */
#else
  if (setrlimit(RLIMIT_AS, &l)) exit(96);
#endif
}
static void unlimit(void) { setrlimit(RLIMIT_AS, &was); }
#endif

static int load(const char *name) {
  FILE *f = fopen(name, "rb"); if (!f) { perror(name); return 0; }
  fseek(f, 0, SEEK_END); on = (size_t)ftell(f); rewind(f);
  orig = malloc(on + 1); if (fread(orig, 1, on, f) != on) return 0;
  fclose(f);
  if (poa_compress(orig, on, &packed, &pn, 1)) { printf("FAIL: compress %s\n", name); return 0; }
  stream = malloc(on + 65536);
  src_t s = { orig, on, 0 }; dst_t d = { stream, 0, on + 65536 };
  if (poa_filter_encode(rd, &s, wr, &d, 1)) return 0;
  sn = d.n;
  uint32_t *sz = NULL;
  if (poa_vorbis_decompress(packed, pn, &pk, &pkn, &sz, &pkc, 0, 1)) pkn = pkc = 0;
  poa_free(sz);
  return 1;
}

/* a process under a limit: prints how many calls went each way */
static int child(int what, size_t spare, const char *name) {
  pthread_t t[THREADS]; static w_t w[THREADS]; int sum[3] = {0};
  op = what;
#ifndef _WIN32
  alarm(60);
#endif
  if (!load(name)) return 95;
  if (op == 1 && !pkc) return 94;                 /* not Vorbis alone */
  for (int i = 0; i < THREADS; i++) {
    w[i].room = malloc(on + sn + 65536); w[i].odd = malloc(on + sn + 65536);
    w[i].enc = coder(1); w[i].dec = coder(0);
    if (!w[i].enc || !w[i].dec) return 92;
    if (pthread_create(&t[i], NULL, work, &w[i])) return 93;
  }
  meet();
  limit(spare);
  meet();
  for (int i = 0; i < THREADS; i++) { pthread_join(t[i], NULL); for (int k = 0; k < 3; k++) sum[k] += w[i].n[k]; }
#ifdef _WIN32
  /* the library's blocks are the process heap's too: none written past its end (PJA's and PTA's find, 12/2026) */
  if (!HeapValidate(GetProcessHeap(), 0, NULL)) { fprintf(stderr, "the heap is damaged\n"); return 98; }
#endif
  unlimit();
  for (int i = 0; i < THREADS; i++) if (w[i].oddn) {
    src_t s = { w[i].odd, w[i].oddn, 0 }; dst_t d = { w[i].room, 0, on + sn + 65536 };
    int r = poa_filter_decode(rd, &s, wr, &d, 1);
    if (r || d.n != on || memcmp(d.d, orig, on)) { sum[2]++; fprintf(stderr, "a result under the limit does not come back: %d\n", r); }
  }
  /* the memory is back: so is the library */
  for (op = 0; op < OPN; op++) if ((op != 1 || pkc) && one(&w[0]) != 0) { sum[2]++; fprintf(stderr, "%s does not work after\n", OPS[op]); }
  printf("%d %d %d\n", sum[0], sum[1], sum[2]);
  fflush(stdout);
  return sum[2] ? 97 : 0;
}

int main(int argc, char **argv) {
  if (argc == 5 && !strcmp(argv[1], "--child"))
    return child(atoi(argv[2]), (size_t)strtoul(argv[3], NULL, 10), argv[4]);
  int bad = 0, runs = 0, verbose = 0, by = 1, tot[3] = {0};
  for (int a = 1; a < argc; a++) { if (!strcmp(argv[a], "-v")) verbose = 1; if (!strcmp(argv[a], "-2")) by = 2; }
  for (int a = 1; a < argc; a++) {
    if (argv[a][0] == '-') continue;
    for (int what = 0; what < OPN; what++) {
      int got[3] = {0}, died = 0, last = 0, none = 0;
      for (int i = 0; i < STEPS && !none; i += CHILDREN * by) {
        FILE *p[CHILDREN];
        fflush(stdout);
        for (int k = 0; k < CHILDREN; k++) {
          /* 0, then from 256 KB up by two fifths each */
          size_t spare = 0; char cmd[4096];
          for (int j = 0; j < i + k * by; j++) spare = spare ? spare + spare / 5 * 2 : 256 << 10;
          snprintf(cmd, sizeof cmd, "%s --child %d %lu %s", argv[0], what, (unsigned long)spare, argv[a]);
          if (!(p[k] = popen(cmd, "r"))) return 1;
        }
        for (int k = 0; k < CHILDREN; k++) {
          int c[3] = {0}, st;
          if (fscanf(p[k], "%d %d %d", &c[0], &c[1], &c[2]) != 3) memset(c, 0, sizeof c);
          st = pclose(p[k]);
#ifndef _WIN32
          st = WIFEXITED(st) ? WEXITSTATUS(st) : 1000 + WTERMSIG(st);
#endif
          if (st == 94) { none = 1; continue; }
          runs++;
          for (int q = 0; q < 3; q++) got[q] += c[q];
          if (st) { died++; last = st; if (verbose) printf("  step %d: %d\n", i + k * by, st); }
        }
      }
      if (none) continue;
      if (verbose || died) printf("%s%s %s: %d right, %d refused, %d wrong; %d of %d processes ended badly (last %d)\n",
        died ? "FAIL: " : "ok ", OPS[what], argv[a], got[0], got[1], got[2], died, STEPS / by, last);
      fflush(stdout);
      bad += died; for (int q = 0; q < 3; q++) tot[q] += got[q];
    }
  }
  printf("low memory: %d processes, %d calls right, %d refused, %d wrong, %d processes ended badly\n",
         runs, tot[0], tot[1], tot[2], bad);
#ifndef __APPLE__
  if (!tot[1]) bad++;                             /* the limits did nothing */
#endif
  return bad != 0 || !runs || !tot[0];
}
