/* The zpaq-std plugin with almost no memory, on threads it has never seen:
   every call has to come back with a right result or an error, and work
   again once there is memory (pas/lib/test_lowmem.c is libpoa's).

     test_lowmem_zs PLUGIN FILE.ogg       Linux: RLIMIT_AS */
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

enum { THREADS = 8, STEPS = 24, REPS = 4 };
typedef struct {
  int abi; const char *name, *library; int min_level, max_level;
  size_t (*bound)(size_t, int);
  long long (*compress)(const void *, size_t, void *, size_t, int);
  long long (*decompress)(const void *, size_t, void *, size_t, int);
  long long (*query)(int, const void *, size_t);
  void *(*data)(int, size_t *);
} codec;
static const codec *z;
static int (*detect)(const char *, const void *, size_t);
static unsigned char *in, *st; static size_t n, sn, cap;
static pthread_barrier_t gate;
static int op;

/* 0 right, 1 an error, 2 wrong */
static int one(unsigned char *room) {
  long long r;
  if (op == 0) { r = z->compress(in, n, room, cap, 1); return r < 0 ? 1 : (size_t)r == sn && !memcmp(room, st, sn) ? 0 : 2; }
  if (op == 1) { r = z->decompress(st, sn, room, n, 1); return r < 0 ? 1 : (size_t)r == n && !memcmp(room, in, n) ? 0 : 2; }
  if (op == 2) { int d = detect("poa1", in, n); return d == 1 ? 0 : d == 2 || d == 0 ? 1 : 2; }
  r = z->query(2, st, sn); return r < 0 ? 1 : 0;
}
static void *work(void *room) {
  static int got[THREADS]; static int k; int *g = &got[__sync_fetch_and_add(&k, 1)];
  pthread_barrier_wait(&gate); pthread_barrier_wait(&gate);
  *g = one(room);
  return g;
}
static int child(size_t spare) {
  pthread_t t[THREADS]; int sum[3] = {0}; struct rlimit was, l; size_t pages = 0;
  alarm(60);
  pthread_barrier_init(&gate, NULL, THREADS + 1);
  for (int i = 0; i < THREADS; i++) if (pthread_create(&t[i], NULL, work, malloc(cap))) return 93;
  pthread_barrier_wait(&gate);
  FILE *f = fopen("/proc/self/statm", "r"); if (!f || fscanf(f, "%zu", &pages) != 1) return 92; fclose(f);
  getrlimit(RLIMIT_AS, &was); l = was; l.rlim_cur = pages * (size_t)sysconf(_SC_PAGESIZE) + spare;
  if (setrlimit(RLIMIT_AS, &l)) return 91;
  pthread_barrier_wait(&gate);
  for (int i = 0; i < THREADS; i++) { void *g; pthread_join(t[i], &g); sum[*(int *)g]++; }
  setrlimit(RLIMIT_AS, &was);
  unsigned char *room = malloc(cap);
  for (op = 0; op < 4; op++) if (one(room)) return 90;
  return sum[2] ? 97 : sum[1] ? 1 : 0;
}
int main(int argc, char **argv) {
  void *h = argc == 3 ? dlopen(argv[1], RTLD_NOW) : NULL;
  if (!h) { fprintf(stderr, "usage: test_lowmem_zs PLUGIN FILE.ogg\n"); return 2; }
  z = ((const codec *(*)(int))dlsym(h, "zpaqstd_codecs_v1"))(0);
  detect = (int (*)(const char *, const void *, size_t))dlsym(h, "zpaqstd_detect_v1");
  FILE *f = fopen(argv[2], "rb"); if (!f) return 2;
  fseek(f, 0, SEEK_END); n = (size_t)ftell(f); rewind(f); in = malloc(n);
  if (fread(in, 1, n, f) != n) return 2;
  fclose(f);
  /* the stream, made by another process: this one's children know nothing of the plugin yet */
  cap = z->bound(n, 1); int p[2]; if (pipe(p)) return 2;
  if (!fork()) { unsigned char *o = malloc(cap); long long r = z->compress(in, n, o, cap, 1); size_t w = 0;
    close(p[0]); while (r > 0 && w < (size_t)r) { ssize_t k = write(p[1], o + w, (size_t)r - w); if (k <= 0) break; w += (size_t)k; } _exit(0); }
  close(p[1]); st = malloc(cap); for (ssize_t k; (k = read(p[0], st + sn, cap - sn)) > 0;) sn += (size_t)k;
  wait(NULL); if (!sn) { fprintf(stderr, "not taken\n"); return 2; }
  int runs = 0, bad = 0, some = 0, last = 0;
  for (op = 0; op < 4; op++) for (int r = 0; r < REPS; r++) {
    size_t spare = 0;
    for (int i = 0; i < STEPS; i++) {
      fflush(stdout); pid_t c = fork(); if (!c) _exit(child(spare));
      int s; waitpid(c, &s, 0); runs++;
      if (!WIFEXITED(s) || WEXITSTATUS(s) > 1) { bad++; last = WIFEXITED(s) ? WEXITSTATUS(s) : 1000 + WTERMSIG(s); }
      else some += WEXITSTATUS(s);
      spare = spare ? spare + spare / 5 * 2 : 64 << 10;
    }
  }
  printf("low memory, plugin: %d processes, %d with calls refused, %d ended badly (last %d)\n", runs, some, bad, last);
  return bad || !some;
}
