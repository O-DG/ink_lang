// C reference implementations of bench/bench.ink, for a native-code comparison.
//
//   cc -O2 bench.c -o bench            plain C: no overflow or bounds checks
//   cc -O2 -DCHECKED bench.c -o bench  "safe C": the checks Ink always performs
//                                      (trap on signed overflow and on out-of-bounds access)
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <time.h>

typedef int64_t i64;

#ifdef CHECKED
static void die(const char *m) { fprintf(stderr, "trap: %s\n", m); exit(3); }
static inline i64 ADD(i64 a, i64 b) { i64 r; if (__builtin_add_overflow(a, b, &r)) die("integer overflow"); return r; }
static inline i64 SUB(i64 a, i64 b) { i64 r; if (__builtin_sub_overflow(a, b, &r)) die("integer overflow"); return r; }
static inline i64 MUL(i64 a, i64 b) { i64 r; if (__builtin_mul_overflow(a, b, &r)) die("integer overflow"); return r; }
#define IDX(i, n) (((uint64_t)(i) < (uint64_t)(n)) ? (i) : (die("index out of bounds"), 0))
#else
#define ADD(a, b) ((a) + (b))
#define SUB(a, b) ((a) - (b))
#define MUL(a, b) ((a) * (b))
#define IDX(i, n) (i)
#endif

static i64 fib(i64 n) { return n < 2 ? n : ADD(fib(SUB(n, 1)), fib(SUB(n, 2))); }

static i64 sieve(i64 n) {
  unsigned char *composite = calloc((size_t)n, 1);
  i64 count = 0;
  for (i64 i = 2; i < n; i++) {
    if (!composite[IDX(i, n)]) {
      count = ADD(count, 1);
      for (i64 j = MUL(i, i); j < n; j = ADD(j, i)) composite[IDX(j, n)] = 1;
    }
  }
  free(composite);
  return count;
}

static i64 collatz(i64 limit) {
  i64 best = 0, best_start = 0;
  for (i64 start = 1; start < limit; start++) {
    i64 n = start, steps = 0;
    while (n != 1) {
      if ((n & 1) == 0) n = n >> 1; else n = ADD(MUL(3, n), 1);
      steps = ADD(steps, 1);
    }
    if (steps > best) { best = steps; best_start = start; }
  }
  return best_start;
}

static double matmul(i64 n) {
  i64 nn = MUL(n, n);
  double *a = calloc((size_t)nn, sizeof(double)), *b = calloc((size_t)nn, sizeof(double)), *c = calloc((size_t)nn, sizeof(double));
  for (i64 i = 0; i < n; i++) for (i64 j = 0; j < n; j++) {
    a[IDX(ADD(MUL(i, n), j), nn)] = (double)(i + j) / (double)n;
    b[IDX(ADD(MUL(i, n), j), nn)] = (double)(i - j) / (double)n;
  }
  for (i64 i = 0; i < n; i++) for (i64 k = 0; k < n; k++) {
    double aik = a[IDX(ADD(MUL(i, n), k), nn)];
    for (i64 j = 0; j < n; j++) c[IDX(ADD(MUL(i, n), j), nn)] += aik * b[IDX(ADD(MUL(k, n), j), nn)];
  }
  double sum = 0;
  for (i64 i = 0; i < nn; i++) sum += c[IDX(i, nn)];
  free(a); free(b); free(c);
  return sum;
}

typedef struct { double x, y, z, vx, vy, vz, mass; } Body;

static double nbody(i64 steps) {
  enum { N = 8 };
  Body *bodies[N];
  for (int i = 0; i < N; i++) {
    double f = (double)i;
    bodies[i] = malloc(sizeof(Body));
    *bodies[i] = (Body){ f, f * 0.5, 0.0 - f, 0.0, 0.1 * f, 0.0, 1.0 + f };
  }
  for (i64 step = 0; step < steps; step++) {
    for (i64 i = 0; i < N; i++) {
      Body *bi = bodies[IDX(i, N)];
      for (i64 j = i + 1; j < N; j++) {
        Body *bj = bodies[IDX(j, N)];
        double dx = bi->x - bj->x, dy = bi->y - bj->y, dz = bi->z - bj->z;
        double d2 = dx * dx + dy * dy + dz * dz + 0.01;
        double mag = 0.001 / (d2 * sqrt(d2));
        bi->vx = bi->vx - dx * bj->mass * mag; bi->vy = bi->vy - dy * bj->mass * mag; bi->vz = bi->vz - dz * bj->mass * mag;
        bj->vx = bj->vx + dx * bi->mass * mag; bj->vy = bj->vy + dy * bi->mass * mag; bj->vz = bj->vz + dz * bi->mass * mag;
      }
    }
    for (int i = 0; i < N; i++) { Body *b = bodies[i]; b->x += 0.001 * b->vx; b->y += 0.001 * b->vy; b->z += 0.001 * b->vz; }
  }
  double e = 0;
  for (int i = 0; i < N; i++) { Body *b = bodies[i]; e += 0.5 * b->mass * (b->vx * b->vx + b->vy * b->vy + b->vz * b->vz); free(b); }
  return e;
}

typedef struct Tree { struct Tree *l, *r; } Tree;
static Tree *build(i64 depth) {
  if (depth == 0) return NULL;
  Tree *t = malloc(sizeof(Tree));
  t->l = build(depth - 1); t->r = build(depth - 1);
  return t;
}
static i64 count(Tree *t) { return t == NULL ? 1 : ADD(ADD(count(t->l), count(t->r)), 1); }
static void release(Tree *t) { if (t) { release(t->l); release(t->r); free(t); } }
static i64 trees(i64 depth, i64 rounds) {
  i64 total = 0;
  for (i64 i = 0; i < rounds; i++) { Tree *t = build(depth); total = ADD(total, count(t)); release(t); }
  return total;
}

static i64 hash(i64 n) {
  i64 data[4096];
  for (i64 i = 0; i < 4096; i++) data[i] = (i * 31 + 7) & 255;
  uint64_t h = 1469598103934665603ULL;
  for (i64 round = 0; round < n; round++)
    for (i64 i = 0; i < 4096; i++) h = (h ^ (uint64_t)data[IDX(i, 4096)]) * 1099511628211ULL;
  return (i64)(h & 0xffffffff);
}

static double now_ms(void) { struct timespec ts; timespec_get(&ts, TIME_UTC); return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6; }

int main(int argc, char **argv) {
  // sizes come from the command line so the compiler cannot fold the benchmarks away
  i64 scale = argc > 1 ? atoll(argv[1]) : 1;
  double t;
  t = now_ms(); i64 r1 = fib(35 * scale); printf("fib(35) %lld %.0f\n", (long long)r1, now_ms() - t);
  t = now_ms(); i64 r2 = sieve(20000000 * scale); printf("sieve(2e7) %lld %.0f\n", (long long)r2, now_ms() - t);
  t = now_ms(); i64 r3 = collatz(1000000 * scale); printf("collatz(1e6) %lld %.0f\n", (long long)r3, now_ms() - t);
  t = now_ms(); double r4 = matmul(300 * scale); printf("matmul(300) %.8f %.0f\n", r4, now_ms() - t);
  t = now_ms(); double r5 = nbody(300000 * scale); printf("nbody(3e5) %.14f %.0f\n", r5, now_ms() - t);
  t = now_ms(); i64 r6 = trees(18 * scale, 20); printf("trees(18x20) %lld %.0f\n", (long long)r6, now_ms() - t);
  t = now_ms(); i64 r7 = hash(5000 * scale); printf("hash(5000x4k) %lld %.0f\n", (long long)r7, now_ms() - t);
  return 0;
}
