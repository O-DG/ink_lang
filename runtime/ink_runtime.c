/* C runtime of the Ink native back end. The compiler embeds this file at the
   top of every C file it generates (after the definition of ink_files).

   - Objects are garbage collected by a precise mark-and-sweep collector. Roots
     are the "shadow stack": every reference a function holds lives in a slot
     of its frame's root array, so the collector never has to guess.
   - Every Int operation is checked, every index is bounds-checked, and deep
     recursion is stopped by a stack-depth check. */
#if defined(__clang__)
#pragma clang diagnostic ignored "-Wparentheses-equality"
#endif
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wunused-variable"
#endif
#define _CRT_RAND_S
#define _CRT_SECURE_NO_WARNINGS
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>
#include <errno.h>
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <io.h>
#include <fcntl.h>
#include <wchar.h>
#else
#include <limits.h>
#include <unistd.h>
#include <sys/stat.h>
#endif
/* Float results must not depend on the C compiler fusing a*b+c into one operation.
   (clang honours this pragma; with GCC also pass -ffp-contract=off.) */
#pragma STDC FP_CONTRACT OFF

/* Threads (INK_USE_THREAD, defined by the compiler when the program starts threads):
   every thread has its own heap, collector and shadow stack, so the state of the
   collector is thread-local and a collection never stops another thread. Values
   move between threads only as copies (see ink_copy_out). Tables of the process
   (open files, connections, devices, ...) are shared and claimed under one lock. */
#ifdef INK_USE_THREAD
#define INK_TLS _Thread_local
#if defined(_WIN32)
static SRWLOCK ink_res_mu = SRWLOCK_INIT;
#define INK_RES_LOCK() AcquireSRWLockExclusive(&ink_res_mu)
#define INK_RES_UNLOCK() ReleaseSRWLockExclusive(&ink_res_mu)
#else
#include <pthread.h>
static pthread_mutex_t ink_res_mu = PTHREAD_MUTEX_INITIALIZER;
#define INK_RES_LOCK() pthread_mutex_lock(&ink_res_mu)
#define INK_RES_UNLOCK() pthread_mutex_unlock(&ink_res_mu)
#endif
static INK_TLS int64_t ink_locked_r;
#define INK_LOCKED(call) (INK_RES_LOCK(), ink_locked_r = (int64_t)(call), INK_RES_UNLOCK(), ink_locked_r)
#else
#define INK_TLS
#define INK_RES_LOCK() ((void)0)
#define INK_RES_UNLOCK() ((void)0)
#define INK_LOCKED(call) (call)
#endif

typedef union Val { int64_t i; double f; struct Obj* p; } Val;
/* kind: 0 = slots described by map (NULL map = no references), 1 = n reference slots,
         2 = n raw bytes, 3 = n value slots without references */
typedef struct Obj { struct Obj* next; const uint8_t* map; uint32_t n; uint8_t kind; uint8_t mark; uint16_t pad; Val s[]; } Obj;
#define VI(x) ((Val){ .i = (int64_t)(x) })
#define VF(x) ((Val){ .f = (x) })
#define VP(x) ((Val){ .p = (x) })
#define BYTES(o) ((uint8_t*)(o)->s)

typedef struct Frame { struct Frame* prev; Obj** r; int n; } Frame;
static INK_TLS Frame* ink_top;
static INK_TLS Obj* ink_pin;
static INK_TLS Obj* ink_all;
static INK_TLS size_t ink_bytes, ink_limit = (size_t)8 << 20;
static INK_TLS size_t ink_live, ink_peak; /* bytes alive after the last collection; the most ever held */
static INK_TLS uint8_t ink_mem[65536];
static INK_TLS char* ink_stack_base;
static int ink_argc; static char** ink_argv;
static const char* const ink_trap_text[] = { "runtime error", "integer overflow", "division by zero", "index out of bounds",
  "pop from empty array", "unwrap of none", "panic", "shift amount out of range (must be 0..63)", "invalid array length",
  "float out of Int range (or NaN) in Int(x)", "stack overflow (recursion too deep)", "out of memory" };

#if defined(__GNUC__) || defined(__clang__)
#define INK_NORETURN __attribute__((noreturn))
#define INK_UNLIKELY(x) __builtin_expect(!!(x), 0)
#else
#define INK_NORETURN
#define INK_UNLIKELY(x) (x)
#endif

/* With -DINK_TRACE (as `ink run` and `ink test` build) every call between
   functions of the program records its source location, and a trap prints the
   call path. Without it the macros cost nothing. */
#if defined(INK_TRACE) && (defined(__GNUC__) || defined(__clang__))
enum { INK_TRACE_MAX = 256 };
static INK_TLS int ink_cs[INK_TRACE_MAX];
static INK_TLS int ink_csn;
#define INK_CALL(loc, e) __extension__ ({ if (ink_csn < INK_TRACE_MAX) ink_cs[ink_csn] = (loc); ink_csn++; __typeof__(e) ink_r_ = (e); ink_csn--; ink_r_; })
#define INK_CALLV(loc, e) ((void)(ink_csn < INK_TRACE_MAX ? (ink_cs[ink_csn] = (loc)) : 0), ink_csn++, (e), (void)ink_csn--)
#define INK_HAVE_TRACE 1
#else
#define INK_CALL(loc, e) (e)
#define INK_CALLV(loc, e) (e)
#endif
/* Where the program last called a standard function: the place to report when
   that function stops the program (it has no source lines of its own). */
static INK_TLS int ink_user_loc;
INK_NORETURN static void ink_trap(int kind, int loc) {
  int line, fi;
#ifdef INK_USE_THREAD
  {
    static volatile long ink_trapping;
#if defined(_WIN32)
    if (InterlockedExchange(&ink_trapping, 1) != 0) for (;;) Sleep(1000);
#else
    if (__atomic_exchange_n(&ink_trapping, 1, __ATOMIC_SEQ_CST) != 0) for (;;) pause();
#endif
  }
#endif
  if (loc == 0) loc = ink_user_loc;
  line = loc & 0xfffff; fi = (int)((unsigned)loc >> 20);
  fflush(stdout);
  fprintf(stderr, "%s: runtime error: %s", ink_files[0], ink_trap_text[kind]);
  if (line) { if (fi > 0 && fi < INK_NFILES) fprintf(stderr, " at %s:%d", ink_files[fi], line); else fprintf(stderr, " at line %d", line); }
  if (kind == 6) {
    uint32_t n = (uint32_t)ink_mem[24] | (uint32_t)ink_mem[25] << 8 | (uint32_t)ink_mem[26] << 16 | (uint32_t)ink_mem[27] << 24;
    if (n > 3072) n = 3072;
    fputs(": ", stderr);
    for (uint32_t i = 0; i < n; i++) { /* no terminal control sequences or fake extra lines from the program */
      uint8_t c = ink_mem[1024 + i];
      if (c == '\n') fputs("\\n", stderr); else fputc((c < 0x20 && c != '\t') || c == 0x7f ? '?' : c, stderr);
    }
  }
  fputc('\n', stderr);
#ifdef INK_HAVE_TRACE
  {
    int shown = 0;
    if (ink_csn > INK_TRACE_MAX) fprintf(stderr, "  ... %d more calls ...\n", ink_csn - INK_TRACE_MAX);
    for (int i = (ink_csn < INK_TRACE_MAX ? ink_csn : INK_TRACE_MAX) - 1; i >= 0; i--) {
      int l = ink_cs[i] & 0xfffff, f = (int)((unsigned)ink_cs[i] >> 20);
      if (++shown > 12 && i > 2) { fprintf(stderr, "  ... %d more calls ...\n", i - 2); i = 3; shown = -100; continue; }
      if (INK_NFILES > 1 && f < INK_NFILES) fprintf(stderr, "  called from %s:%d\n", ink_files[f], l); else fprintf(stderr, "  called from line %d\n", l);
    }
  }
#endif
  exit(3);
}

#ifndef INK_STACK_LIMIT
#define INK_STACK_LIMIT ((size_t)700 * 1024)
#endif
/* Signed distance: after inlining, a probe may sit slightly above the base. */
#define INK_ENTER() do { char ink_probe; if (INK_UNLIKELY((ptrdiff_t)(ink_stack_base - &ink_probe) > (ptrdiff_t)INK_STACK_LIMIT)) ink_trap(10, 0); } while (0)
/* Functions with a very large frame check that the whole frame fits before they
   touch it (the frame could otherwise reach past the stack's guard page). */
#define INK_ENTER_BIG(n) do { char ink_probe; if (INK_UNLIKELY((ptrdiff_t)(ink_stack_base - &ink_probe) + (ptrdiff_t)(n) > (ptrdiff_t)INK_STACK_LIMIT)) ink_trap(10, 0); } while (0)

/* ---- garbage collector ---- */
static INK_TLS Obj** ink_ms; static INK_TLS size_t ink_msn, ink_mscap;
static size_t ink_size(const Obj* o) { return sizeof(Obj) + (o->kind == 2 ? (size_t)o->n : (size_t)o->n * sizeof(Val)); }

/* Small objects come from size-class free lists carved out of large chunks
   (far cheaper than one malloc per object); large objects use malloc.
   Build with -DINK_SMALL_MAX=0 to send every object through malloc/free, so
   that AddressSanitizer can see a use after free (pools would reuse blocks). */
#ifndef INK_SMALL_MAX
#define INK_SMALL_MAX 256
#endif
#define INK_CLASS(size) (((size) + 15) >> 4)
static INK_TLS Obj* ink_free_list[INK_SMALL_MAX / 16 + 1];
static INK_TLS char* ink_chunk; static INK_TLS size_t ink_chunk_left;
static INK_TLS char* ink_chunks;  /* every chunk; its first 16 bytes hold the previous one */
static INK_TLS int ink_gc_off;    /* > 0 while objects are made that are not rooted yet */
static Obj* ink_raw_alloc(size_t size) {
  if (size <= INK_SMALL_MAX) {
    size_t cls = INK_CLASS(size), bytes = cls << 4;
    Obj* o = ink_free_list[cls];
    if (o) { ink_free_list[cls] = o->next; memset(o, 0, bytes); return o; }
    if (ink_chunk_left < bytes) {
      char* c = (char*)malloc((size_t)1 << 18);
      if (!c) return NULL;
      *(char**)c = ink_chunks; ink_chunks = c;
      ink_chunk = c + 16;
      ink_chunk_left = ((size_t)1 << 18) - 16;
    }
    o = (Obj*)ink_chunk;
    ink_chunk += bytes; ink_chunk_left -= bytes;
    memset(o, 0, bytes);
    return o;
  }
  return (Obj*)calloc(1, size);
}
static void ink_raw_free(Obj* o, size_t size) {
  if (size <= INK_SMALL_MAX) { size_t cls = INK_CLASS(size); o->next = ink_free_list[cls]; ink_free_list[cls] = o; }
  else free(o);
}
static void ink_mark(Obj* o) {
  if (!o || o->mark) return;
  o->mark = 1;
  if (o->kind >= 2 || (o->kind == 0 && !o->map)) return;
  if (ink_msn == ink_mscap) {
    ink_mscap = ink_mscap ? ink_mscap * 2 : 1024;
    ink_ms = (Obj**)realloc(ink_ms, ink_mscap * sizeof(Obj*));
    if (!ink_ms) ink_trap(11, 0);
  }
  ink_ms[ink_msn++] = o;
}
static void ink_gc(void) {
  for (Frame* f = ink_top; f; f = f->prev) for (int i = 0; i < f->n; i++) ink_mark(f->r[i]);
  ink_mark(ink_pin);
  while (ink_msn) {
    Obj* o = ink_ms[--ink_msn];
    if (o->kind == 1) { for (uint32_t i = 0; i < o->n; i++) ink_mark(o->s[i].p); }
    else { for (uint32_t i = 0; i < o->n; i++) if (o->map[i]) ink_mark(o->s[i].p); }
  }
  size_t live = 0;
  for (Obj** pp = &ink_all; *pp;) {
    Obj* o = *pp;
    if (o->mark) { o->mark = 0; live += ink_size(o); pp = &o->next; }
    else {
      size_t size = ink_size(o);
      *pp = o->next;
#ifdef INK_GC_STRESS
      memset(o, 0xdd, size); /* poison, so a use after collection fails loudly */
#endif
      ink_raw_free(o, size);
    }
  }
  ink_bytes = 0;
  ink_live = live;
  ink_limit = live > ((size_t)8 << 20) ? live : (size_t)8 << 20;
}
/* 0: bytes of objects held now (alive at the last collection plus everything
   allocated since); 1: the highest value that ever had. */
static int64_t ink_process_id(void);
/* which: 0 = bytes in use, 1 = the peak of that, 2 = the id of this process */
static int64_t ink_mem_stat(int64_t which) {
  size_t now = ink_live + ink_bytes;
  if (which == 2) return ink_process_id();
  if (now > ink_peak) ink_peak = now;
  return (int64_t)(which == 1 ? ink_peak : now);
}
static Obj* ink_alloc(uint8_t kind, uint32_t n, const uint8_t* map) {
  size_t size;
  /* with a 32-bit size_t, n * sizeof(Val) could wrap and give a block far smaller than n slots */
  if (INK_UNLIKELY(kind != 2 && (size_t)n > (SIZE_MAX - sizeof(Obj)) / sizeof(Val))) ink_trap(11, 0);
  if (INK_UNLIKELY(kind == 2 && (size_t)n > SIZE_MAX - sizeof(Obj))) ink_trap(11, 0);
  size = sizeof(Obj) + (kind == 2 ? (size_t)n : (size_t)n * sizeof(Val));
#ifdef INK_GC_STRESS
  if (!ink_gc_off) ink_gc(); /* collect before every allocation: any reference missing from the roots is freed at once */
#else
  if (INK_UNLIKELY(ink_bytes > ink_limit) && !ink_gc_off) ink_gc();
#endif
  Obj* o = ink_raw_alloc(size);
  if (INK_UNLIKELY(!o)) { if (ink_gc_off) ink_trap(11, 0); ink_gc(); o = ink_raw_alloc(size); if (!o) ink_trap(11, 0); }
  o->kind = kind; o->n = n; o->map = map; o->next = ink_all; ink_all = o;
  ink_bytes += size;
  if (INK_UNLIKELY(ink_live + ink_bytes > ink_peak)) ink_peak = ink_live + ink_bytes;
  return o;
}
static Obj* ink_obj(uint32_t n, const uint8_t* map) { return ink_alloc(0, n, map); }
static Obj* ink_box(Val v) { Obj* o = ink_alloc(0, 1, NULL); o->s[0] = v; return o; }
static const uint8_t ink_map_list[] = { 1, 0 };
static Obj* ink_str_new(int64_t n, int loc) {
  if (INK_UNLIKELY((uint64_t)n > 0x7ffffff0u)) ink_trap(8, loc);
  return ink_alloc(2, (uint32_t)n, NULL);
}
/* A list is (buffer, length). Element kind ek: 0 = values, 1 = references, 2 = bytes (Bool arrays).
   The buffer is pinned while the list object is allocated. */
#define INK_BUF_KIND(ek) ((uint8_t)((ek) == 1 ? 1 : (ek) == 2 ? 2 : 3))
static Obj* ink_list(int64_t cap, int ek) {
  Obj* buf = ink_alloc(INK_BUF_KIND(ek), (uint32_t)cap, NULL);
  ink_pin = buf;
  Obj* l = ink_alloc(0, 2, ink_map_list);
  ink_pin = NULL;
  l->s[0].p = buf;
  return l;
}
static void ink_push(Obj* l, Val v, int ek) {
  Obj* buf = l->s[0].p;
  int64_t len = l->s[1].i;
  if (len == (int64_t)buf->n) {
    if (INK_UNLIKELY(len > 0x3ffffff0)) ink_trap(8, 0);
    Obj* nb = ink_alloc(INK_BUF_KIND(ek), (uint32_t)(len * 2 + 4), NULL);
    buf = l->s[0].p;
    memcpy(nb->s, buf->s, ek == 2 ? (size_t)len : (size_t)len * sizeof(Val));
    l->s[0].p = nb;
    buf = nb;
  }
  if (ek == 2) BYTES(buf)[len] = (uint8_t)v.i; else buf->s[len] = v;
  l->s[1].i = len + 1;
}
static Val ink_pop(Obj* l, int ek, int loc) {
  int64_t len = l->s[1].i;
  Val v;
  if (INK_UNLIKELY(len == 0)) ink_trap(4, loc);
  if (ek == 2) v.i = BYTES(l->s[0].p)[len - 1];
  else { v = l->s[0].p->s[len - 1]; l->s[0].p->s[len - 1].i = 0; /* do not keep a stale reference alive */ }
  l->s[1].i = len - 1;
  return v;
}
static Obj* ink_repeat(Val v, int64_t n, int ek, int loc) {
  if (INK_UNLIKELY((uint64_t)n > 0x7ffffff0u)) ink_trap(8, loc);
  Obj* l = ink_list(n, ek);
  if (ek == 2) memset(BYTES(l->s[0].p), (int)v.i, (size_t)n);
  else { Val* s = l->s[0].p->s; for (int64_t i = 0; i < n; i++) s[i] = v; }
  l->s[1].i = n;
  return l;
}

/* ---- checked arithmetic ---- */
static inline int64_t ink_add(int64_t a, int64_t b, int loc) {
#if defined(__GNUC__) || defined(__clang__)
  int64_t r; if (INK_UNLIKELY(__builtin_add_overflow(a, b, &r))) ink_trap(1, loc); return r;
#else
  if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) ink_trap(1, loc); return a + b;
#endif
}
static inline int64_t ink_sub(int64_t a, int64_t b, int loc) {
#if defined(__GNUC__) || defined(__clang__)
  int64_t r; if (INK_UNLIKELY(__builtin_sub_overflow(a, b, &r))) ink_trap(1, loc); return r;
#else
  if ((b < 0 && a > INT64_MAX + b) || (b > 0 && a < INT64_MIN + b)) ink_trap(1, loc); return a - b;
#endif
}
static inline int64_t ink_mul(int64_t a, int64_t b, int loc) {
#if defined(__GNUC__) || defined(__clang__)
  int64_t r; if (INK_UNLIKELY(__builtin_mul_overflow(a, b, &r))) ink_trap(1, loc); return r;
#else
  if (a == 0 || b == 0) return 0;
  if ((a == -1 && b == INT64_MIN) || (b == -1 && a == INT64_MIN)) ink_trap(1, loc);
  { int64_t r = (int64_t)((uint64_t)a * (uint64_t)b); if (r / b != a) ink_trap(1, loc); return r; }
#endif
}
/* Wrapping arithmetic that reports overflow instead of trapping (used by loop pre-checks). */
static inline int64_t ink_addo(int64_t a, int64_t b, int64_t* r) {
#if defined(__GNUC__) || defined(__clang__)
  return __builtin_add_overflow(a, b, r);
#else
  *r = (int64_t)((uint64_t)a + (uint64_t)b); return (b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b);
#endif
}
static inline int64_t ink_subo(int64_t a, int64_t b, int64_t* r) {
#if defined(__GNUC__) || defined(__clang__)
  return __builtin_sub_overflow(a, b, r);
#else
  *r = (int64_t)((uint64_t)a - (uint64_t)b); return (b < 0 && a > INT64_MAX + b) || (b > 0 && a < INT64_MIN + b);
#endif
}
static inline int64_t ink_mulo(int64_t a, int64_t b, int64_t* r) {
#if defined(__GNUC__) || defined(__clang__)
  return __builtin_mul_overflow(a, b, r);
#else
  *r = (int64_t)((uint64_t)a * (uint64_t)b);
  if (a == 0 || b == 0) return 0;
  if ((a == -1 && b == INT64_MIN) || (b == -1 && a == INT64_MIN)) return 1;
  return *r / b != a;
#endif
}
static inline int64_t ink_neg(int64_t a, int loc) { if (INK_UNLIKELY(a == INT64_MIN)) ink_trap(1, loc); return -a; }
static inline int64_t ink_div(int64_t a, int64_t b, int loc) {
  if (INK_UNLIKELY(b == 0)) ink_trap(2, loc);
  if (INK_UNLIKELY(b == -1 && a == INT64_MIN)) ink_trap(1, loc);
  return a / b;
}
static inline int64_t ink_rem(int64_t a, int64_t b, int loc) {
  if (INK_UNLIKELY(b == 0)) ink_trap(2, loc);
  return b == -1 ? 0 : a % b;
}
static inline int64_t ink_shl(int64_t a, int64_t b, int loc) { if (INK_UNLIKELY((uint64_t)b > 63)) ink_trap(7, loc); return (int64_t)((uint64_t)a << b); }
static inline int64_t ink_shr(int64_t a, int64_t b, int loc) {
  if (INK_UNLIKELY((uint64_t)b > 63)) ink_trap(7, loc);
  return a < 0 ? ~(~a >> b) : a >> b; /* arithmetic shift without relying on implementation-defined behaviour */
}
static inline int64_t ink_f2i(double x, int loc) { if (INK_UNLIKELY(!(x >= -9223372036854775808.0 && x < 9223372036854775808.0))) ink_trap(9, loc); return (int64_t)x; }
static inline int64_t ink_sidx(const Obj* s, int64_t i, int loc) { if (INK_UNLIKELY((uint64_t)i >= (uint64_t)s->n)) ink_trap(3, loc); return BYTES(s)[i]; }
static inline int64_t ink_bits(double x) { int64_t r; memcpy(&r, &x, 8); return r; }
static inline double ink_from_bits(int64_t b) { double r; memcpy(&r, &b, 8); return r; }
#define INK_BOUNDS(LIST_, INDEX_, LOC_) do { if (INK_UNLIKELY((uint64_t)(INDEX_) >= (uint64_t)(LIST_)->s[1].i)) ink_trap(3, (LOC_)); } while (0)

/* ---- scratch memory and host interface (same layout as the WASI-based back ends) ---- */
static inline uint32_t ink_ld32(int64_t a) { uint32_t p = (uint32_t)a & 0xfffc; return (uint32_t)ink_mem[p] | (uint32_t)ink_mem[p + 1] << 8 | (uint32_t)ink_mem[p + 2] << 16 | (uint32_t)ink_mem[p + 3] << 24; }
static inline void ink_st32(int64_t a, int64_t v) { uint32_t p = (uint32_t)a & 0xfffc; ink_mem[p] = (uint8_t)v; ink_mem[p + 1] = (uint8_t)(v >> 8); ink_mem[p + 2] = (uint8_t)(v >> 16); ink_mem[p + 3] = (uint8_t)(v >> 24); }
static inline int64_t ink_ld8(int64_t a) { return ink_mem[(uint32_t)a & 0xffff]; }
static inline void ink_st8(int64_t a, int64_t v) { ink_mem[(uint32_t)a & 0xffff] = (uint8_t)v; }
static inline int64_t ink_ld64(int64_t a) { uint64_t r = 0; uint32_t p = (uint32_t)a & 0xfff8; for (int i = 7; i >= 0; i--) r = r << 8 | ink_mem[p + i]; return (int64_t)r; }
static inline void ink_st64(int64_t a, uint64_t v) { uint32_t p = (uint32_t)a & 0xfff8; for (int i = 0; i < 8; i++) { ink_mem[p + i] = (uint8_t)v; v >>= 8; } }
static FILE* ink_fds[64];
/* A file opened by the program has the id slot | generation << 6, so a copy of a
   closed File (in another thread) cannot reach the next file in the same slot.
   Ids 4..63 are the standard library's own short-lived files. */
static uint32_t ink_fd_gen[64];
static int ink_fd_index(int64_t id) {
  if (id >= 4 && id < 64) return (int)id;
  if (id < 64 || id >= ((int64_t)1 << 30)) return -1;
  int s = (int)(id & 63);
  if (s < 4 || !ink_fds[s] || ink_fd_gen[s] != (uint32_t)(id >> 6)) return -1;
  return s;
}
static int64_t ink_fd_new_id(int s) {
  ink_fd_gen[s] = (ink_fd_gen[s] + 1) & 0xffffff;
  if (ink_fd_gen[s] == 0) ink_fd_gen[s] = 1;
  return (int64_t)s | (int64_t)ink_fd_gen[s] << 6;
}
static FILE* ink_file(int64_t fd, int out) {
  if (fd == 1 && out) return stdout;
  if (fd == 2 && out) return stderr;
  if (fd == 0 && !out) return stdin;
  { int s = ink_fd_index(fd); if (s >= 0) return ink_fds[s]; }
  return NULL;
}
static int ink_range(uint32_t ptr, uint32_t len) { return (uint64_t)ptr + len <= sizeof(ink_mem); }
static int64_t ink_fd_write(int64_t fd, int64_t iov, int64_t n, int64_t nw) {
  FILE* f = ink_file(fd, 1);
  uint32_t total = 0;
  if (!f) return 8;
  if (fd == 2) fflush(stdout); /* keep the order of standard output and error output */
  for (int64_t i = 0; i < n && i < 16; i++) {
    uint32_t ptr = ink_ld32(iov + i * 8), len = ink_ld32(iov + i * 8 + 4);
    if (!ink_range(ptr, len)) return 21;
    total += (uint32_t)fwrite(ink_mem + ptr, 1, len, f);
  }
  if (fd == 2) fflush(stderr);
  (void)0;
  ink_st32(nw, total);
  return 0;
}
static int64_t ink_fd_read(int64_t fd, int64_t iov, int64_t n, int64_t nr) {
  FILE* f = ink_file(fd, 0);
  uint32_t total = 0;
  if (!f) return 8;
  if (n > 0) {
    uint32_t ptr = ink_ld32(iov), len = ink_ld32(iov + 4);
    if (!ink_range(ptr, len)) return 21;
    if (fd == 0) { /* line-wise, so interactive input is delivered as soon as a line is complete */
      fflush(stdout);
      while (total < len) { int c = getc(f); if (c == EOF) break; ink_mem[ptr + total++] = (uint8_t)c; if (c == '\n') break; }
    } else total = (uint32_t)fread(ink_mem + ptr, 1, len, f);
  }
  ink_st32(nr, total);
  return 0;
}
/* The wall clock: nanoseconds since 1970-01-01 UTC. */
static int64_t ink_wall(int64_t ptr) {
  struct timespec ts;
  if (timespec_get(&ts, TIME_UTC) != TIME_UTC) return 52;
  ink_st64(ptr, (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec);
  return 0;
}
/* A clock that only moves forward (nanoseconds from an arbitrary start). */
static int64_t ink_clock(int64_t ptr) {
#if defined(_WIN32)
  LARGE_INTEGER freq, now;
  if (!QueryPerformanceFrequency(&freq) || !QueryPerformanceCounter(&now) || freq.QuadPart <= 0) return 52;
  ink_st64(ptr, (uint64_t)(now.QuadPart / freq.QuadPart) * 1000000000u + (uint64_t)(now.QuadPart % freq.QuadPart) * 1000000000u / (uint64_t)freq.QuadPart);
  return 0;
#else
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 52;
  ink_st64(ptr, (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec);
  return 0;
#endif
}
static int64_t ink_sleep(int64_t ms) {
  if (ms <= 0) return 0;
  if (ms > 3600000) ms = 3600000; /* at most an hour at a time */
  fflush(stdout);
#if defined(_WIN32)
  Sleep((DWORD)ms);
#else
  {
    struct timespec nap, left;
    nap.tv_sec = (time_t)(ms / 1000); nap.tv_nsec = (long)(ms % 1000) * 1000000;
    while (nanosleep(&nap, &left) != 0 && errno == EINTR) nap = left;
  }
#endif
  return 0;
}
/* ---- file sandbox ----
   File access is confined to regular files below the current directory:
   only relative paths without "..", no device names, no symbolic links or
   junctions, and no file with more than one hard link (a hard link cannot be
   told apart from the file it shares, so such files are refused). The checks
   are made on the file that was actually opened, never on a path looked up a
   second time, so swapping a directory for a link while a program runs cannot
   redirect it outside. */
INK_NORETURN static void ink_exit(int64_t code) { fflush(stdout); fflush(stderr); exit((int)code); }
#if defined(_WIN32)
static int ink_device_name(const char* p, size_t n) { /* CON, NUL, COM1, LPT1, ... (with any extension) */
  static const char* const names[] = { "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "COM", "LPT" };
  char base[8];
  size_t len = 0;
  while (len < n && p[len] != '.') len++;
  while (len > 0 && (p[len - 1] == ' ' || p[len - 1] == '.')) len--;
  if (len == 0 || len > 7) return 0;
  for (size_t i = 0; i < len; i++) base[i] = (char)((p[i] >= 'a' && p[i] <= 'z') ? p[i] - 32 : p[i]);
  base[len] = 0;
  for (int i = 0; i < 6; i++) if (strcmp(base, names[i]) == 0) return 1;
  for (int i = 6; i < 8; i++) if (len == 4 && strncmp(base, names[i], 3) == 0 && base[3] >= '0' && base[3] <= '9') return 1;
  return 0;
}
/* Is the real location of the open handle h the directory root or below it? */
static int ink_inside(HANDLE h, const wchar_t* root) {
  static INK_TLS wchar_t fin[1100];
  size_t n = wcslen(root);
  DWORD len = GetFinalPathNameByHandleW(h, fin, 1100, 0);
  if (len == 0 || len >= 1100) return 0;
  if (n > 0 && root[n - 1] == L'\\') n--;
  return _wcsnicmp(root, fin, n) == 0 && fin[n] == L'\\';
}
static FILE* ink_open_checked(const char* path, int writing, int64_t* err) {
  static INK_TLS wchar_t w[1100], root[1100];
  BY_HANDLE_FILE_INFORMATION info;
  memset(&info, 0, sizeof info);
  HANDLE h;
  int created = 0, fd;
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) { *err = 28; return NULL; }
  for (wchar_t* c = w; *c; c++) if (*c == L'/') *c = L'\\';
  {
    HANDLE d = CreateFileW(L".", 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    DWORD len;
    if (d == INVALID_HANDLE_VALUE) { *err = 29; return NULL; }
    len = GetFinalPathNameByHandleW(d, root, 1100, 0);
    CloseHandle(d);
    if (len == 0 || len >= 1100) { *err = 29; return NULL; }
  }
  {
    DWORD attrs = GetFileAttributesW(w); /* only to give a precise error for directories */
    if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) && !(attrs & FILE_ATTRIBUTE_REPARSE_POINT)) { *err = 31; return NULL; }
  }
  /* Open the file itself (a link at the end is opened as the link, not followed), never truncating yet. */
  /* FILE_SHARE_DELETE: a writer opens with DELETE access, so a reader must allow it (read_file of a file this program has open for writing) */
  h = CreateFileW(w, writing ? (GENERIC_WRITE | DELETE) : GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                  OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (writing == 3 && h != INVALID_HANDLE_VALUE) { CloseHandle(h); *err = 20; return NULL; } /* create only: it exists */
  if (h == INVALID_HANDLE_VALUE && writing && GetLastError() == ERROR_FILE_NOT_FOUND) {
    h = CreateFileW(w, GENERIC_WRITE | DELETE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    created = h != INVALID_HANDLE_VALUE;
  }
  if (h == INVALID_HANDLE_VALUE) {
    DWORD e = GetLastError();
    *err = (e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND) ? 44 : e == ERROR_ACCESS_DENIED ? 2
         : (e == ERROR_FILE_EXISTS || e == ERROR_ALREADY_EXISTS) ? 20 : 29;
    return NULL;
  }
  /* every check is made on this handle: the object that will be read or written */
  if (GetFileType(h) != FILE_TYPE_DISK || !GetFileInformationByHandle(h, &info)
      || (info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY))
      || info.nNumberOfLinks != 1 || !ink_inside(h, root)) {
    if (created) { FILE_DISPOSITION_INFO del = { TRUE }; SetFileInformationByHandle(h, FileDispositionInfo, &del, sizeof del); }
    CloseHandle(h);
    *err = (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 31 : 76;
    return NULL;
  }
  if (writing == 1 && !SetEndOfFile(h)) { CloseHandle(h); *err = 29; return NULL; } /* position is 0: truncate */
  if (writing == 2 && SetFilePointer(h, 0, NULL, FILE_END) == INVALID_SET_FILE_POINTER && GetLastError() != NO_ERROR) { CloseHandle(h); *err = 29; return NULL; }
  fd = _open_osfhandle((intptr_t)h, writing ? (_O_WRONLY | _O_BINARY) : (_O_RDONLY | _O_BINARY));
  if (fd < 0) { CloseHandle(h); *err = 29; return NULL; }
  {
    FILE* f = _fdopen(fd, writing ? "wb" : "rb");
    if (!f) { _close(fd); *err = 29; return NULL; }
    return f;
  }
}
#else
#include <fcntl.h>
static FILE* ink_open_checked(const char* path, int writing, int64_t* err) {
  char part[1024];
  struct stat st;
  int dir = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC), fd;
  const char* p = path;
  FILE* f;
  if (dir < 0) { *err = 29; return NULL; }
  /* walk down from the current directory one component at a time, never following a link */
  for (;;) {
    const char* e = strchr(p, '/');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n >= sizeof part) { close(dir); *err = 28; return NULL; }
    memcpy(part, p, n);
    part[n] = 0;
    if (!e) break;
    p = e + 1;
    if (n == 0 || (n == 1 && part[0] == '.')) continue;
    {
      int next = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
      int saved = errno;
      close(dir);
      if (next < 0) { *err = saved == ENOENT ? 44 : (saved == ELOOP || saved == ENOTDIR) ? 76 : saved == EACCES ? 2 : 29; return NULL; }
      dir = next;
    }
  }
  if (part[0] == 0 || (part[0] == '.' && part[1] == 0)) { close(dir); *err = 31; return NULL; }
  fd = openat(dir, part, (writing == 3 ? (O_WRONLY | O_CREAT | O_EXCL) : writing ? (O_WRONLY | O_CREAT) : O_RDONLY) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0666);
  {
    int saved = errno;
    close(dir);
    if (fd < 0) { *err = saved == ENOENT ? 44 : saved == EEXIST ? 20 : saved == ELOOP ? 76 : saved == EISDIR ? 31 : saved == EACCES ? 2 : 29; return NULL; }
  }
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1) {
    *err = (fstat(fd, &st) == 0 && S_ISDIR(st.st_mode)) ? 31 : 76;
    close(fd);
    return NULL;
  }
  { int flags = fcntl(fd, F_GETFL); if (flags >= 0) fcntl(fd, F_SETFL, flags & ~O_NONBLOCK); }
  if (writing == 1 && ftruncate(fd, 0) != 0) { close(fd); *err = 29; return NULL; }
  if (writing == 2 && lseek(fd, 0, SEEK_END) < 0) { close(fd); *err = 29; return NULL; }
  f = fdopen(fd, writing ? "wb" : "rb");
  if (!f) { close(fd); *err = 29; return NULL; }
  return f;
}
#endif
#if defined(_WIN32) && !defined(INK_NO_SANDBOX)
/* The real path of the current directory ("\\?\C:\..."), for comparisons with ink_inside. */
static int ink_win_root(wchar_t* root, DWORD cap) {
  HANDLE d = CreateFileW(L".", 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  DWORD len;
  if (d == INVALID_HANDLE_VALUE) return 0;
  len = GetFinalPathNameByHandleW(d, root, cap, 0);
  CloseHandle(d);
  return len > 0 && len < cap;
}
/* Opens an existing regular file of the program's directory with the given
   access, under the checks of ink_open_checked (not a link, not a directory,
   one name only, really inside). What is then done through the handle
   (delete, rename) applies to the file that was checked. */
static HANDLE ink_win_checked(const char* path, DWORD access, const wchar_t* root, int64_t* err) {
  static INK_TLS wchar_t w[1100];
  BY_HANDLE_FILE_INFORMATION info;
  HANDLE h;
  memset(&info, 0, sizeof info);
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) { *err = 28; return INVALID_HANDLE_VALUE; }
  for (wchar_t* c = w; *c; c++) if (*c == L'/') *c = L'\\';
  h = CreateFileW(w, access, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                  FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (h == INVALID_HANDLE_VALUE) {
    DWORD e = GetLastError();
    *err = (e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND) ? 44 : e == ERROR_ACCESS_DENIED ? 2 : 29;
    return INVALID_HANDLE_VALUE;
  }
  if (GetFileType(h) != FILE_TYPE_DISK || !GetFileInformationByHandle(h, &info)
      || (info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY))
      || info.nNumberOfLinks != 1 || !ink_inside(h, root)) {
    CloseHandle(h);
    *err = (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 31 : 76;
    return INVALID_HANDLE_VALUE;
  }
  return h;
}
/* Whether something exists under the relative path (no file is created). */
static int ink_win_exists(const char* path) {
  static INK_TLS wchar_t w[1100];
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) return 0;
  for (wchar_t* c = w; *c; c++) if (*c == L'/') *c = L'\\';
  return GetFileAttributesW(w) != INVALID_FILE_ATTRIBUTES;
}
/* Takes away a file of size 0 that a failed rename left behind. The path is opened
   once more, and every check (a regular file, inside, not a link, size 0) is made on
   that handle, which then deletes it. (A file of size 0 that another program put under
   that name in the meantime would be taken away too.) */
static int ink_win_delete(HANDLE h);
static void ink_win_drop_empty(const char* path, const wchar_t* root) {
  int64_t e = 29;
  LARGE_INTEGER size;
  HANDLE h = ink_win_checked(path, DELETE | FILE_READ_ATTRIBUTES, root, &e);
  if (h == INVALID_HANDLE_VALUE) return;
  if (GetFileSizeEx(h, &size) && size.QuadPart == 0) ink_win_delete(h);
  CloseHandle(h);
}
/* Deletes the file behind h. The name goes at once even if another program still
   has the file open (POSIX semantics, Windows 10 1709 and later); older systems
   remove it when the last handle closes. */
static int ink_win_delete(HANDLE h) {
  struct { DWORD Flags; } ex = { 0x1 | 0x2 }; /* FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_POSIX_SEMANTICS */
  FILE_DISPOSITION_INFO del = { TRUE };
  if (SetFileInformationByHandle(h, (FILE_INFO_BY_HANDLE_CLASS)21 /* FileDispositionInfoEx */, &ex, sizeof ex)) return 1;
  return SetFileInformationByHandle(h, FileDispositionInfo, &del, sizeof del) != 0;
}
/* Renames the file behind h to the absolute path `to` (replacing a file there). */
static int ink_win_rename(HANDLE h, const wchar_t* to) {
  size_t n = wcslen(to);
  size_t size = sizeof(FILE_RENAME_INFO) + (n + 1) * sizeof(wchar_t);
  FILE_RENAME_INFO* info = (FILE_RENAME_INFO*)calloc(1, size);
  BOOL ok;
  if (!info) return 0;
  info->ReplaceIfExists = TRUE;
  info->RootDirectory = NULL;
  info->FileNameLength = (DWORD)(n * sizeof(wchar_t));
  memcpy(info->FileName, to, n * sizeof(wchar_t));
  ok = SetFileInformationByHandle(h, FileRenameInfo, info, (DWORD)size);
  free(info);
  return ok != 0;
}
#endif
#if !defined(_WIN32) && !defined(INK_NO_SANDBOX)
/* Walks from the current directory to the directory that holds the last part of
   `path`, one component at a time and never through a link. Returns that
   directory's descriptor (the caller closes it) and copies the last part to
   `part`, or returns -1 and sets *err. What is then done relative to the
   descriptor (openat, unlinkat, renameat, fdopendir) cannot be redirected by
   swapping a directory of the path for a link meanwhile. */
static int ink_walk_parent(const char* path, char* part, size_t cap, int64_t* err) {
  int dir = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  const char* p = path;
  if (dir < 0) { *err = 29; return -1; }
  for (;;) {
    const char* e = strchr(p, '/');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n >= cap) { close(dir); *err = 28; return -1; }
    memcpy(part, p, n);
    part[n] = 0;
    while (e && e[1] == '/') e++;
    if (!e || e[1] == 0) break; /* the last component (a trailing slash is allowed) */
    p = e + 1;
    if (n == 0 || (n == 1 && part[0] == '.')) continue;
    {
      int next = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
      int saved = errno;
      close(dir);
      if (next < 0) { *err = saved == ENOENT ? 44 : (saved == ELOOP || saved == ENOTDIR) ? 76 : saved == EACCES ? 2 : 29; return -1; }
      dir = next;
    }
  }
  return dir;
}
#endif
/* Tools that are trusted with the whole file system (such as the Ink compiler
   itself) are built with -DINK_NO_SANDBOX. */
static FILE* ink_open_plain(const char* path, int writing, int64_t* err) {
  FILE* f;
#if defined(_WIN32)
  static INK_TLS wchar_t w[1100];
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) { *err = 28; return NULL; }
  if (writing == 3) { f = _wfopen(w, L"rb"); if (f) { fclose(f); *err = 20; return NULL; } }
  f = _wfopen(w, writing == 2 ? L"ab" : writing ? L"wb" : L"rb");
#else
  if (writing == 3) { f = fopen(path, "rb"); if (f) { fclose(f); *err = 20; return NULL; } }
  f = fopen(path, writing == 2 ? "ab" : writing ? "wb" : "rb");
#endif
  if (!f) *err = errno == ENOENT ? 44 : errno == EACCES ? 2 : 29;
  return f;
}
static int64_t ink_path_open(int64_t ptr, int64_t len, int64_t oflags) {
  char path[1024];
  int64_t err = 29;
  if (len <= 0 || len >= (int64_t)sizeof(path) || !ink_range((uint32_t)ptr, (uint32_t)len)) return 28;
  memcpy(path, ink_mem + (uint32_t)ptr, (size_t)len);
  path[len] = 0;
  if (strlen(path) != (size_t)len) return 28;
#ifdef INK_NO_SANDBOX
  {
    int fd0 = 4;
    while (fd0 < 64 && ink_fds[fd0]) fd0++;
    if (fd0 == 64) return 33;
    FILE* f0 = ink_open_plain(path, (oflags & 16) ? 2 : (oflags & 4) ? 3 : (oflags & 1) != 0, &err);
    if (!f0) return err;
    ink_fds[fd0] = f0;
    ink_st32(12, (uint32_t)ink_fd_new_id(fd0));
    return 0;
  }
#endif
  if (path[0] == '/' || strchr(path, '\\') || strchr(path, ':')) return 76;
  for (const char* p = path; *p;) { /* no ".." component, no device names */
    const char* e = strchr(p, '/');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n == 2 && p[0] == '.' && p[1] == '.') return 76;
#if defined(_WIN32)
    if (ink_device_name(p, n)) return 76; /* only Windows reserves these names */
#endif
    p += n + (e ? 1 : 0);
  }
  int fd = 4;
  while (fd < 64 && ink_fds[fd]) fd++;
  if (fd == 64) return 33;
  FILE* f = ink_open_checked(path, (oflags & 16) ? 2 : (oflags & 4) ? 3 : (oflags & 1) != 0, &err);
  if (!f) return err;
  ink_fds[fd] = f;
  ink_st32(12, (uint32_t)ink_fd_new_id(fd));
  return 0;
}
/* Directory listing. The entries of the directory at ptr..ptr+len are read when
   index is 0 and kept; entry `index` is copied to dst. Returns its length, -1
   after the last entry, or minus an error code (44 no such directory, 76
   outside the program's directory, 28 invalid). A directory's name ends in '/'. */
#if !defined(_WIN32)
#include <dirent.h>
#endif
static INK_TLS char* ink_dir_names;
static INK_TLS size_t ink_dir_len, ink_dir_cap;
static INK_TLS int ink_dir_count;
static int ink_dir_add(const char* name, int is_dir) {
  size_t n = strlen(name);
  if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) return 1;
  if (ink_dir_len + n + 3 > ink_dir_cap) {
    size_t cap = ink_dir_cap ? ink_dir_cap * 2 : 4096;
    char* grown;
    while (cap < ink_dir_len + n + 3) cap *= 2;
    grown = (char*)realloc(ink_dir_names, cap);
    if (!grown) return 0;
    ink_dir_names = grown; ink_dir_cap = cap;
  }
  memcpy(ink_dir_names + ink_dir_len, name, n);
  ink_dir_len += n;
  if (is_dir) ink_dir_names[ink_dir_len++] = '/';
  ink_dir_names[ink_dir_len++] = 0;
  ink_dir_count++;
  return 1;
}
static int64_t ink_dir_entry(int64_t ptr, int64_t len, int64_t index, int64_t dst) {
  char path[1024];
  if (index == 0) {
    if (len <= 0 || len >= (int64_t)sizeof(path) - 4 || !ink_range((uint32_t)ptr, (uint32_t)len)) return -28;
    memcpy(path, ink_mem + (uint32_t)ptr, (size_t)len);
    path[len] = 0;
    if (strlen(path) != (size_t)len) return -28;
#ifndef INK_NO_SANDBOX
    if (path[0] == '/' || strchr(path, '\\') || strchr(path, ':')) return -76;
    for (const char* p = path; *p;) { /* no ".." component */
      const char* e = strchr(p, '/');
      size_t n = e ? (size_t)(e - p) : strlen(p);
      if (n == 2 && p[0] == '.' && p[1] == '.') return -76;
      p += n + (e ? 1 : 0);
    }
#endif
    ink_dir_len = 0; ink_dir_count = 0;
#if defined(_WIN32)
    {
      static INK_TLS wchar_t w[1100];
      WIN32_FIND_DATAW fd;
      HANDLE h;
      DWORD attr;
      char name[1024];
      size_t n = strlen(path);
      if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) return -28;
      attr = GetFileAttributesW(w);
      if (attr == INVALID_FILE_ATTRIBUTES || !(attr & FILE_ATTRIBUTE_DIRECTORY)) return -44;
#ifndef INK_NO_SANDBOX
      if (attr & FILE_ATTRIBUTE_REPARSE_POINT) return -76; /* a link or junction may lead outside */
      { /* also when a junction is an earlier part of the path: the real place of the directory decides */
        static INK_TLS wchar_t root[1100];
        HANDLE d = CreateFileW(L".", 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
        HANDLE t;
        DWORD rl;
        int inside;
        if (d == INVALID_HANDLE_VALUE) return -29;
        rl = GetFinalPathNameByHandleW(d, root, 1100, 0);
        CloseHandle(d);
        if (rl == 0 || rl >= 1100) return -29;
        for (wchar_t* c = w; *c; c++) if (*c == L'/') *c = L'\\';
        t = CreateFileW(w, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
        if (t == INVALID_HANDLE_VALUE) return -44;
        /* the current directory itself is "inside" too */
        {
          static INK_TLS wchar_t fin[1100];
          DWORD fl = GetFinalPathNameByHandleW(t, fin, 1100, 0);
          size_t rn = wcslen(root);
          if (rn > 0 && root[rn - 1] == L'\\') rn--;
          inside = fl > 0 && fl < 1100 && _wcsnicmp(root, fin, rn) == 0 && (fin[rn] == L'\\' || fin[rn] == 0);
        }
        CloseHandle(t);
        if (!inside) return -76;
      }
#endif
      memcpy(path + n, "/*", 3);
      if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) return -28;
      h = FindFirstFileW(w, &fd);
      if (h == INVALID_HANDLE_VALUE) return GetLastError() == ERROR_FILE_NOT_FOUND ? -1 : -44;
      do {
        if (WideCharToMultiByte(CP_UTF8, 0, fd.cFileName, -1, name, (int)sizeof(name), NULL, NULL) > 0)
          if (!ink_dir_add(name, (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0)) { FindClose(h); return -29; }
      } while (FindNextFileW(h, &fd));
      FindClose(h);
    }
#else
    {
      DIR* d;
      struct dirent* e;
#ifndef INK_NO_SANDBOX
      /* no part of the path may be a link, also not the directory itself: it is
         reached one component at a time and opened without following a link */
      int dfd;
      {
        char part[1024];
        int64_t werr = 29;
        int pfd = ink_walk_parent(path, part, sizeof part, &werr);
        if (pfd < 0) return -werr;
        if (part[0] == 0 || (part[0] == '.' && part[1] == 0)) {
          dfd = pfd;
        } else {
          struct stat lst;
          int saved;
          dfd = openat(pfd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
          saved = errno;
          if (dfd < 0) {
            int is_link = fstatat(pfd, part, &lst, AT_SYMLINK_NOFOLLOW) == 0 && S_ISLNK(lst.st_mode);
            close(pfd);
            return is_link || saved == ELOOP ? -76 : saved == EACCES ? -2 : -44;
          }
          close(pfd);
        }
      }
      d = fdopendir(dfd);
      if (!d) { close(dfd); return -44; }
      while ((e = readdir(d)) != NULL) {
        struct stat st;
        /* a link to a directory is listed as a plain name: it is not a directory of this tree */
        int is_dir = fstatat(dfd, e->d_name, &st, AT_SYMLINK_NOFOLLOW) == 0 && S_ISDIR(st.st_mode);
        if (!ink_dir_add(e->d_name, is_dir)) { closedir(d); return -29; }
      }
      closedir(d);
#else
      d = opendir(path);
      if (!d) return errno == EACCES ? -2 : -44;
      while ((e = readdir(d)) != NULL) {
        char full[2100];
        struct stat st;
        int is_dir;
        snprintf(full, sizeof(full), "%s/%s", path, e->d_name);
        is_dir = stat(full, &st) == 0 && S_ISDIR(st.st_mode);
        if (!ink_dir_add(e->d_name, is_dir)) { closedir(d); return -29; }
      }
      closedir(d);
#endif
    }
#endif
  }
  if (index < 0 || index >= ink_dir_count) return -1;
  {
    const char* p = ink_dir_names;
    size_t n;
    for (int64_t i = 0; i < index; i++) p += strlen(p) + 1;
    n = strlen(p);
    if (n > 4096 || !ink_range((uint32_t)dst, (uint32_t)n)) return -28;
    memcpy(ink_mem + (uint32_t)dst, p, n);
    return (int64_t)n;
  }
}
/* Removes a file. It is opened first under the rules of reading (a regular file
   inside the program's directory, not reached through a link), so nothing else
   can be removed. Returns 0, or an error code as path_open does. */
static int64_t ink_file_remove(int64_t ptr, int64_t len) {
  char path[1024];
  int64_t err = 29;
  FILE* f;
  if (len <= 0 || len >= (int64_t)sizeof(path) || !ink_range((uint32_t)ptr, (uint32_t)len)) return 28;
  memcpy(path, ink_mem + (uint32_t)ptr, (size_t)len);
  path[len] = 0;
  if (strlen(path) != (size_t)len) return 28;
#ifdef INK_NO_SANDBOX
  f = ink_open_plain(path, 0, &err);
#else
  if (path[0] == '/' || strchr(path, '\\') || strchr(path, ':')) return 76;
  for (const char* p = path; *p;) {
    const char* e = strchr(p, '/');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n == 2 && p[0] == '.' && p[1] == '.') return 76;
    p += n + (e ? 1 : 0);
  }
  f = ink_open_checked(path, 0, &err);
#endif
  if (!f) return err;
  fclose(f);
#if defined(_WIN32)
#ifdef INK_NO_SANDBOX
  {
    static INK_TLS wchar_t w[1100];
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) return 28;
    return DeleteFileW(w) ? 0 : 2;
  }
#else
  { /* deleted through the handle of the file that was checked, not by looking the path up again */
    static INK_TLS wchar_t root[1100];
    int64_t e2 = 29;
    HANDLE h;
    int ok;
    if (!ink_win_root(root, 1100)) return 29;
    h = ink_win_checked(path, DELETE, root, &e2);
    if (h == INVALID_HANDLE_VALUE) return e2;
    ok = ink_win_delete(h);
    CloseHandle(h);
    return ok ? 0 : 2;
  }
#endif
#elif !defined(INK_NO_SANDBOX)
  { /* removed relative to the directory reached without links, not by looking the path up again */
    char part[1024];
    int64_t werr = 29;
    int pfd = ink_walk_parent(path, part, sizeof part, &werr);
    int r, saved;
    if (pfd < 0) return werr;
    r = unlinkat(pfd, part, 0);
    saved = errno;
    close(pfd);
    return r == 0 ? 0 : (saved == EACCES || saved == EPERM ? 2 : 29);
  }
#else
  return unlink(path) == 0 ? 0 : (errno == EACCES || errno == EPERM ? 2 : 29);
#endif
}
static int64_t ink_process_id(void) {
#if defined(_WIN32)
  return (int64_t)GetCurrentProcessId();
#else
  return (int64_t)getpid();
#endif
}
/* A path argument of a file function: copied out of the program's memory and
   checked the way ink_file_remove checks it. Returns 0 or an error code. */
static int64_t ink_fs_path(int64_t ptr, int64_t len, char* path, size_t cap) {
  if (len <= 0 || len >= (int64_t)cap || !ink_range((uint32_t)ptr, (uint32_t)len)) return 28;
  memcpy(path, ink_mem + (uint32_t)ptr, (size_t)len);
  path[len] = 0;
  if (strlen(path) != (size_t)len) return 28;
#ifndef INK_NO_SANDBOX
  if (path[0] == '/' || strchr(path, '\\') || strchr(path, ':')) return 76;
  for (const char* p = path; *p;) {
    const char* e = strchr(p, '/');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n == 2 && p[0] == '.' && p[1] == '.') return 76;
    p += n + (e ? 1 : 0);
  }
#endif
  return 0;
}
static FILE* ink_fs_open(const char* path, int writing, int64_t* err) {
#ifdef INK_NO_SANDBOX
  return ink_open_plain(path, writing, err);
#else
  return ink_open_checked(path, writing, err);
#endif
}
/* op 1: the size of a file in bytes. op 2: rename the file at the first path to
   the second, replacing a file that is there. Both files are opened first under
   the rules of reading and writing (regular files inside the program's
   directory, not reached through a link). Returns a value >= 0, or minus an
   error code as path_open gives. */
/* Creates (make != 0) or removes an empty directory. The directory must end up,
   or be, inside the program's directory and may not be reached through a link.
   Returns 0 or an error code: 20 = it exists already, 55 = not empty, 44 = no
   such directory (or parent), 76 = outside, 2 = refused. */
static int64_t ink_dir_op(const char* path, int make) {
#ifdef INK_NO_SANDBOX
#if defined(_WIN32)
  static INK_TLS wchar_t w[1100];
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) return 28;
  if (make) return CreateDirectoryW(w, NULL) ? 0 : (GetLastError() == ERROR_ALREADY_EXISTS ? 20 : GetLastError() == ERROR_PATH_NOT_FOUND ? 44 : 2);
  return RemoveDirectoryW(w) ? 0 : (GetLastError() == ERROR_DIR_NOT_EMPTY ? 55 : GetLastError() == ERROR_FILE_NOT_FOUND || GetLastError() == ERROR_PATH_NOT_FOUND ? 44 : 2);
#else
  if (make) return mkdir(path, 0777) == 0 ? 0 : (errno == EEXIST ? 20 : errno == ENOENT ? 44 : errno == EACCES ? 2 : 29);
  return rmdir(path) == 0 ? 0 : (errno == ENOTEMPTY || errno == EEXIST ? 55 : errno == ENOENT ? 44 : errno == EACCES ? 2 : 29);
#endif
#elif defined(_WIN32)
  static INK_TLS wchar_t w[1100], root[1100];
  BY_HANDLE_FILE_INFORMATION info;
  HANDLE h, d;
  DWORD len;
  int created = 0, inside;
  memset(&info, 0, sizeof info);
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, w, 1050) <= 0) return 28;
  for (wchar_t* c = w; *c; c++) if (*c == L'/') *c = L'\\';
  d = CreateFileW(L".", 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  if (d == INVALID_HANDLE_VALUE) return 29;
  len = GetFinalPathNameByHandleW(d, root, 1100, 0);
  CloseHandle(d);
  if (len == 0 || len >= 1100) return 29;
  if (make) {
    if (!CreateDirectoryW(w, NULL)) {
      DWORD e = GetLastError();
      return e == ERROR_ALREADY_EXISTS ? 20 : e == ERROR_PATH_NOT_FOUND ? 44 : 2;
    }
    created = 1;
  }
  /* every check is made on the directory itself, opened without following a link at the end */
  h = CreateFileW(w, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                  FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
  if (h == INVALID_HANDLE_VALUE) {
    DWORD e = GetLastError();
    return (e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND) ? 44 : 2;
  }
  inside = GetFileInformationByHandle(h, &info) && (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
      && !(info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) && ink_inside(h, root);
  CloseHandle(h);
  if (!inside) {
    /* a directory just made through a link to somewhere else is taken away again */
    if (created) RemoveDirectoryW(w);
    return (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || created ? 76 : 54;
  }
  if (make) return 0;
  if (!RemoveDirectoryW(w)) {
    DWORD e = GetLastError();
    return e == ERROR_DIR_NOT_EMPTY ? 55 : e == ERROR_ACCESS_DENIED ? 2 : 29;
  }
  return 0;
#else
  char part[1024];
  int dir = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC), r, saved;
  const char* p = path;
  if (dir < 0) return 29;
  /* walk down one component at a time, never following a link, to the parent */
  for (;;) {
    const char* e = strchr(p, '/');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    if (n >= sizeof part) { close(dir); return 28; }
    memcpy(part, p, n);
    part[n] = 0;
    while (e && e[1] == '/') e++;
    if (!e || e[1] == 0) break; /* the last component (a trailing slash is allowed) */
    p = e + 1;
    if (n == 0 || (n == 1 && part[0] == '.')) continue;
    {
      int next = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
      saved = errno;
      close(dir);
      if (next < 0) return saved == ENOENT ? 44 : (saved == ELOOP || saved == ENOTDIR) ? 76 : saved == EACCES ? 2 : 29;
      dir = next;
    }
  }
  if (part[0] == 0 || (part[0] == '.' && part[1] == 0)) { close(dir); return 28; }
  if (make) {
    r = mkdirat(dir, part, 0777);
    saved = errno;
    close(dir);
    return r == 0 ? 0 : (saved == EEXIST ? 20 : saved == ENOENT ? 44 : saved == EACCES ? 2 : 29);
  }
  r = unlinkat(dir, part, AT_REMOVEDIR);
  saved = errno;
  close(dir);
  return r == 0 ? 0 : (saved == ENOTEMPTY || saved == EEXIST ? 55 : saved == ENOENT ? 44 : saved == ENOTDIR ? 54 : saved == EACCES ? 2 : 29);
#endif
}
static int64_t ink_file_op(int64_t op, int64_t ptr, int64_t len, int64_t ptr2, int64_t len2) {
  char a[1024], b[1024];
  int64_t err = ink_fs_path(ptr, len, a, sizeof a);
  FILE* f;
  if (op == 6 || op == 7) { /* 6: hand what was written to the system; 7: also to the disk */
    FILE* h = ink_fd_index(ptr) >= 0 ? ink_fds[ink_fd_index(ptr)] : NULL;
    if (!h) return -28;
    if (fflush(h) != 0) return -29;
    if (op == 7) {
#if defined(_WIN32)
      if (!FlushFileBuffers((HANDLE)_get_osfhandle(_fileno(h)))) return -29;
#else
      if (fsync(fileno(h)) != 0) return -29;
#endif
    }
    return 0;
  }
  if (op == 5) { /* move the position of the open file `ptr` to byte `len` */
    FILE* h = ink_fd_index(ptr) >= 0 ? ink_fds[ink_fd_index(ptr)] : NULL;
    if (!h || len < 0) return -28;
#if defined(_WIN32)
    return _fseeki64(h, len, SEEK_SET) == 0 ? 0 : -29;
#else
    return fseeko(h, (off_t)len, SEEK_SET) == 0 ? 0 : -29;
#endif
  }
  if (err) return -err;
  if (op == 3 || op == 4) return -ink_dir_op(a, op == 3);
  err = 29;
  f = ink_fs_open(a, 0, &err);
  if (!f) return -err;
  if (op == 1) {
    int64_t size = -29;
#if defined(_WIN32)
    if (_fseeki64(f, 0, SEEK_END) == 0) size = _ftelli64(f);
#else
    if (fseeko(f, 0, SEEK_END) == 0) size = (int64_t)ftello(f);
#endif
    fclose(f);
    return size < 0 ? -29 : size;
  }
  fclose(f);
  if (op != 2) return -28;
  err = ink_fs_path(ptr2, len2, b, sizeof b);
  if (err) return -err;
#if defined(_WIN32) && !defined(INK_NO_SANDBOX)
  int b_existed = ink_win_exists(b);
#endif
  err = 29;
  f = ink_fs_open(b, 2, &err); /* append mode: creates it if missing, never truncates */
  if (!f) return -err;
  fclose(f);
#if defined(_WIN32)
#ifdef INK_NO_SANDBOX
  {
    static INK_TLS wchar_t wa[1100], wb[1100];
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, a, -1, wa, 1050) <= 0) return -28;
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, b, -1, wb, 1050) <= 0) return -28;
    return MoveFileExW(wa, wb, MOVEFILE_REPLACE_EXISTING) ? 0 : -2;
  }
#else
  { /* The file that was checked is renamed through its handle. Afterwards its real place is
       looked at: if a directory of the target was swapped for a link meanwhile and the file
       landed outside, it is moved back and the call fails. */
    static INK_TLS wchar_t root[1100], wb[1100], full[2300], to[2400], back[2300];
    int64_t e2 = 29;
    HANDLE h;
    DWORD fl;
    if (!ink_win_root(root, 1100)) return -29;
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, b, -1, wb, 1050) <= 0) return -28;
    for (wchar_t* c = wb; *c; c++) if (*c == L'/') *c = L'\\';
    /* the same name every other file function uses: GetFullPathNameW applies the Win32
       rules ("." and "\\\\" parts, trailing dots and spaces) that a "\\?\" path skips */
    fl = GetFullPathNameW(wb, 2300, full, NULL);
    if (fl == 0 || fl >= 2300) { if (!b_existed) ink_win_drop_empty(b, root); return -28; }
    if (full[0] == L'\\' && full[1] == L'\\') { wcscpy(to, L"\\\\?\\UNC\\"); wcscat(to, full + 2); }
    else { wcscpy(to, L"\\\\?\\"); wcscat(to, full); }
    h = ink_win_checked(a, DELETE | SYNCHRONIZE, root, &e2);
    if (h == INVALID_HANDLE_VALUE) { if (!b_existed) ink_win_drop_empty(b, root); return -e2; }
    {
      DWORD bl = GetFinalPathNameByHandleW(h, back, 2300, 0);
      if (bl == 0 || bl >= 2300) { CloseHandle(h); if (!b_existed) ink_win_drop_empty(b, root); return -29; }
    }
    if (!ink_win_rename(h, to)) { CloseHandle(h); if (!b_existed) ink_win_drop_empty(b, root); return -2; }
    if (!ink_inside(h, root)) {
      ink_win_rename(h, back);
      CloseHandle(h);
      return -76;
    }
    CloseHandle(h);
    return 0;
  }
#endif
#elif !defined(INK_NO_SANDBOX)
  { /* both names relative to directories reached without links */
    char pa[1024], pb[1024];
    int64_t werr = 29;
    int da = ink_walk_parent(a, pa, sizeof pa, &werr), db, r, saved;
    if (da < 0) return -werr;
    db = ink_walk_parent(b, pb, sizeof pb, &werr);
    if (db < 0) { close(da); return -werr; }
    r = renameat(da, pa, db, pb);
    saved = errno;
    close(da);
    close(db);
    return r == 0 ? 0 : (saved == EACCES || saved == EPERM ? -2 : -29);
  }
#else
  return rename(a, b) == 0 ? 0 : (errno == EACCES || errno == EPERM ? -2 : -29);
#endif
}
/* (called under the lock in a program with threads: see INK_LOCKED in the compiler) */
static int64_t ink_fd_close(int64_t fd) {
  int s = ink_fd_index(fd);
  if (s < 0 || !ink_fds[s]) return 8;
  int r = fclose(ink_fds[s]);
  ink_fds[s] = NULL;
  ink_fd_gen[s] = (ink_fd_gen[s] + 1) & 0xffffff; /* every id of the slot stops working */
  return r ? 29 : 0;
}
static int64_t ink_args_sizes(int64_t argc_ptr, int64_t size_ptr) {
  uint64_t size = 0;
  for (int i = 0; i < ink_argc; i++) size += strlen(ink_argv[i]) + 1;
  ink_st32(argc_ptr, ink_argc);
  ink_st32(size_ptr, (int64_t)(size > 0xffffffffu ? 0xffffffffu : size));
  return 0;
}
static int64_t ink_args_get(int64_t argv_ptr, int64_t buf_ptr) {
  uint32_t p = (uint32_t)buf_ptr;
  for (int i = 0; i < ink_argc; i++) {
    uint32_t n = (uint32_t)strlen(ink_argv[i]) + 1;
    if (!ink_range(p, n) || !ink_range((uint32_t)argv_ptr + (uint32_t)i * 4, 4)) return 21;
    ink_st32(argv_ptr + i * 4, p);
    memcpy(ink_mem + p, ink_argv[i], n);
    p += n;
  }
  return 0;
}
/* The value of an environment variable, copied to dst (at most cap bytes).
   Returns its length, or -1 if it is not set or does not fit. */
static int64_t ink_env_get(int64_t ptr, int64_t len, int64_t dst, int64_t cap) {
  char name[256];
  if (len <= 0 || len >= (int64_t)sizeof(name) || !ink_range((uint32_t)ptr, (uint32_t)len)) return -1;
  if (cap < 0 || cap > 65536 || !ink_range((uint32_t)dst, (uint32_t)cap)) return -1;
  memcpy(name, ink_mem + (uint32_t)ptr, (size_t)len);
  name[len] = 0;
  if (strlen(name) != (size_t)len || strchr(name, '=')) return -1;
#if defined(_WIN32)
  {
    static INK_TLS wchar_t wn[300], wv[32768];
    DWORD n;
    int out;
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name, -1, wn, 300) <= 0) return -1;
    SetLastError(0);
    n = GetEnvironmentVariableW(wn, wv, 32768);
    if (n == 0) return GetLastError() == ERROR_ENVVAR_NOT_FOUND ? -1 : 0;
    if (n >= 32768) return -1;
    out = WideCharToMultiByte(CP_UTF8, 0, wv, (int)n, (char*)ink_mem + (uint32_t)dst, (int)cap, NULL, NULL);
    return out > 0 ? out : -1;
  }
#else
  {
    const char* v = getenv(name);
    size_t n;
    if (!v) return -1;
    n = strlen(v);
    if (n > (size_t)cap) return -1;
    memcpy(ink_mem + (uint32_t)dst, v, n);
    return (int64_t)n;
  }
#endif
}
/* ---- other programs (effect `proc`) ----
   A program with the `proc` effect can run other programs. The person running
   it can restrict that with the environment variable INK_ALLOW_PROC: a comma
   separated list, each entry exactly the name the Ink program uses, e.g.
   "git,cc" ("*" allows every program, an empty value none). Without the
   variable every program may be run.
   No shell is involved: the arguments reach the program as they are given.
   On Windows batch files (.bat, .cmd) are refused, because cmd.exe would
   re-interpret their arguments. Every run has a time limit; when it expires
   the program (and, where the system allows it, the programs it started) is
   stopped. Input and output go through temporary files that are removed
   automatically.
   Results: >= 0 ok, -1 not allowed, -2 cannot start, -3 failed, -4 timed out,
   -6 too many open files, -7 invalid argument. */
#ifdef INK_USE_PROC
#if !defined(_WIN32)
#include <sys/types.h>
#include <sys/wait.h>
#include <signal.h>
#include <fcntl.h>
#endif
enum { INK_PROC_MAX_WAIT = 3600000 /* ms: no run is longer than an hour */, INK_PROC_MAX_ARGS = 1024 };

static int ink_proc_allowed(const char* program) {
#ifdef INK_NO_SANDBOX
  (void)program;
  return 1;
#else
  const char* list = getenv("INK_ALLOW_PROC");
  size_t n = strlen(program);
  if (!list) return 1; /* no list: no restriction */
  while (*list) {
    const char* e = strchr(list, ',');
    size_t len = e ? (size_t)(e - list) : strlen(list);
    if ((len == 1 && list[0] == '*') || (len == n && memcmp(list, program, n) == 0)) return 1;
    list += len + (e ? 1 : 0);
  }
  return 0;
#endif
}
static int ink_fd_slot(void) {
  int fd = 4;
  while (fd < 64 && ink_fds[fd]) fd++;
  return fd < 64 ? fd : -1;
}
/* An empty temporary file, open for reading and writing, that disappears when it is closed. */
static FILE* ink_proc_temp(void) {
#if defined(_WIN32)
  wchar_t dir[MAX_PATH + 2], path[MAX_PATH + 2];
  SECURITY_ATTRIBUTES sa;
  HANDLE h;
  int fd;
  FILE* f;
  DWORD n = GetTempPathW(MAX_PATH, dir);
  if (n == 0 || n > MAX_PATH - 14) return NULL;
  if (!GetTempFileNameW(dir, L"ink", 0, path)) return NULL;
  sa.nLength = sizeof(sa); sa.lpSecurityDescriptor = NULL; sa.bInheritHandle = TRUE;
  h = CreateFileW(path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, &sa, CREATE_ALWAYS,
                  FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, NULL);
  if (h == INVALID_HANDLE_VALUE) { DeleteFileW(path); return NULL; }
  fd = _open_osfhandle((intptr_t)h, _O_RDWR | _O_BINARY);
  if (fd < 0) { CloseHandle(h); return NULL; }
  f = _fdopen(fd, "w+b");
  if (!f) _close(fd);
  return f;
#else
  char path[1024];
  const char* dir = getenv("TMPDIR");
  int fd;
  FILE* f;
  if (!dir || !*dir || strlen(dir) > 900) dir = "/tmp";
  snprintf(path, sizeof(path), "%s/ink-proc-XXXXXX", dir);
  fd = mkstemp(path);
  if (fd < 0) return NULL;
  unlink(path);
  f = fdopen(fd, "w+b");
  if (!f) close(fd);
  return f;
#endif
}
/* A temporary file for the input of the next ink_proc_run; returns its descriptor. */
static int64_t ink_proc_open(int64_t unused) {
  int fd = ink_fd_slot();
  FILE* f;
  (void)unused;
  if (fd < 0) return -6;
  f = ink_proc_temp();
  if (!f) return -3;
  ink_fds[fd] = f;
  return fd;
}
#if defined(_WIN32)
/* Appends one argument to a command line, quoted the way CommandLineToArgvW and the C runtime split it. */
static int ink_proc_quote(wchar_t* cmd, size_t cap, size_t* pos, const char* arg) {
  static INK_TLS wchar_t w[32768];
  size_t p = *pos, i = 0;
  int quote;
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, arg, -1, w, 32767) <= 0) return 0;
  quote = w[0] == 0 || wcspbrk(w, L" \t\n\v\"") != NULL;
  if (p + 2 * wcslen(w) + 4 >= cap) return 0;
  if (p > 0) cmd[p++] = L' ';
  if (!quote) {
    while (w[i]) cmd[p++] = w[i++];
  } else {
    cmd[p++] = L'"';
    for (;;) {
      size_t slashes = 0;
      while (w[i] == L'\\') { slashes++; i++; }
      if (w[i] == 0) { for (size_t k = 0; k < 2 * slashes; k++) cmd[p++] = L'\\'; break; }
      if (w[i] == L'"') { for (size_t k = 0; k < 2 * slashes + 1; k++) cmd[p++] = L'\\'; }
      else { for (size_t k = 0; k < slashes; k++) cmd[p++] = L'\\'; }
      cmd[p++] = w[i++];
    }
    cmd[p++] = L'"';
  }
  cmd[p] = 0;
  *pos = p;
  return 1;
}
static int ink_proc_is_batch(const char* name) {
  size_t n = strlen(name);
  char ext[5];
  if (n > 0 && (name[n - 1] == '.' || name[n - 1] == ' ')) return 1; /* Windows drops these: the real name is not what it seems */
  if (n < 4) return 0;
  for (int i = 0; i < 4; i++) { char c = name[n - 4 + i]; ext[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c; }
  ext[4] = 0;
  return strcmp(ext, ".bat") == 0 || strcmp(ext, ".cmd") == 0;
}
#else
static int64_t ink_proc_now(void) { /* monotonic milliseconds */
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
#endif
/* Runs the program whose NUL-terminated arguments (the program name first) are
   at ptr..ptr+len, for at most timeout_ms.
   in_fd > 0: its input is the file in_fd (from ink_proc_open, closed here) and
   its output is captured: the result is out_fd + 64 * err_fd, two files to read
   and close. in_fd == 0: it shares this program's input and output; result 0.
   The exit status is stored at address 16 (8 bytes). */
/* Programs started in the background (timeout_ms == -1 in ink_proc_run): the
   program keeps running while this one goes on; ink_proc_wait collects it. */
enum { INK_MAX_BG = 16, INK_BG_BASE = 100000 };
/* id = INK_BG_BASE + slot + generation * INK_MAX_BG; busy: a thread waits on it now */
static uint32_t ink_bg_gen[INK_MAX_BG];
static uint8_t ink_bg_busy[INK_MAX_BG];
typedef struct {
  int used, finished, out_fd, err_fd;
  int64_t status;
#if defined(_WIN32)
  HANDLE proc, job;
#else
  pid_t pid;
#endif
} ink_bg_t;
static ink_bg_t ink_bg[INK_MAX_BG];
static int64_t ink_proc_run(int64_t ptr, int64_t len, int64_t in_fd, int64_t timeout_ms) {
  char* argv[INK_PROC_MAX_ARGS + 1];
  int argc = 0;
  int bg = timeout_ms == -1, slot = -1;
  FILE* in_f = NULL;
  FILE* out_f = NULL;
  FILE* err_f = NULL;
  int out_fd = -1, err_fd = -1;
  int64_t result = -3;
  int64_t status = 0;
  if (in_fd != 0) {
    INK_RES_LOCK();
    if (in_fd < 4 || in_fd >= 64 || !ink_fds[in_fd]) { INK_RES_UNLOCK(); return -7; }
    in_f = ink_fds[in_fd];
    ink_fds[in_fd] = NULL;
    INK_RES_UNLOCK();
  }
  if (len <= 0 || len > 32768 || !ink_range((uint32_t)ptr, (uint32_t)len) || ink_mem[(uint32_t)ptr + len - 1] != 0 || (timeout_ms < 1 && !bg) || (bg && !in_f)) { result = -7; goto done; }
  if (bg) {
    INK_RES_LOCK();
    for (int k = 0; k < INK_MAX_BG; k++) if (!ink_bg[k].used) { slot = k; break; }
    if (slot >= 0) ink_bg[slot].used = 2;
    INK_RES_UNLOCK();
    if (slot < 0) { result = -6; goto done; }
  }
  for (uint32_t p = 0; p < (uint32_t)len;) {
    if (argc == INK_PROC_MAX_ARGS) { result = -7; goto done; }
    argv[argc++] = (char*)ink_mem + (uint32_t)ptr + p;
    p += (uint32_t)strlen((char*)ink_mem + (uint32_t)ptr + p) + 1;
  }
  argv[argc] = NULL;
  if (argv[0][0] == 0) { result = -7; goto done; }
  if (!ink_proc_allowed(argv[0])) { result = -1; goto done; }
  if (timeout_ms > INK_PROC_MAX_WAIT) timeout_ms = INK_PROC_MAX_WAIT;
  if (in_f) {
    int full = 0;
    INK_RES_LOCK();
    out_fd = ink_fd_slot();
    if (out_fd < 0) full = 1;
    else if ((out_f = ink_proc_temp()) != NULL) {
      ink_fds[out_fd] = out_f;
      err_fd = ink_fd_slot();
      if (err_fd < 0) full = 1;
      else if ((err_f = ink_proc_temp()) != NULL) ink_fds[err_fd] = err_f;
    }
    INK_RES_UNLOCK();
    if (full) { result = -6; goto done; }
    if (!out_f || !err_f) goto done;
    if (fflush(in_f) != 0 || fseek(in_f, 0, SEEK_SET) != 0) goto done;
  }
  fflush(stdout);
  fflush(stderr);
#if defined(_WIN32)
  {
    static INK_TLS wchar_t cmd[32768];
    size_t pos = 0;
    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    HANDLE job;
    DWORD code = 0;
    if (ink_proc_is_batch(argv[0])) { result = -7; goto done; }
    for (int i = 0; i < argc; i++) if (!ink_proc_quote(cmd, 32767, &pos, argv[i])) { result = -7; goto done; }
    memset(&si, 0, sizeof(si));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES;
    if (in_f) {
      si.hStdInput = (HANDLE)_get_osfhandle(_fileno(in_f));
      si.hStdOutput = (HANDLE)_get_osfhandle(_fileno(out_f));
      si.hStdError = (HANDLE)_get_osfhandle(_fileno(err_f));
    } else {
      si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
      si.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
      si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
      SetHandleInformation(si.hStdInput, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
      SetHandleInformation(si.hStdOutput, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
      SetHandleInformation(si.hStdError, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    }
    { /* Only the three standard handles are handed on. Without this list the program would
         inherit every inheritable handle of this one: its sockets (a connection closed here
         would stay open there) and its own standard output (whoever reads it would wait for
         the started program to end). */
      STARTUPINFOEXW six;
      HANDLE list[3];
      DWORD nlist = 0;
      SIZE_T sz = 0;
      LPPROC_THREAD_ATTRIBUTE_LIST al = NULL;
      BOOL made = FALSE;
      HANDLE std3[3];
      std3[0] = si.hStdInput; std3[1] = si.hStdOutput; std3[2] = si.hStdError;
      for (int k = 0; k < 3; k++) {
        int seen = 0;
        if (std3[k] == NULL || std3[k] == INVALID_HANDLE_VALUE) continue;
        for (DWORD q = 0; q < nlist; q++) if (list[q] == std3[k]) seen = 1;
        if (!seen) list[nlist++] = std3[k];
      }
      memset(&six, 0, sizeof six);
      six.StartupInfo = si;
      six.StartupInfo.cb = sizeof six;
      if (nlist > 0) {
        InitializeProcThreadAttributeList(NULL, 1, 0, &sz);
        al = (LPPROC_THREAD_ATTRIBUTE_LIST)malloc(sz);
        if (al && InitializeProcThreadAttributeList(al, 1, 0, &sz)) {
          if (UpdateProcThreadAttribute(al, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, list, nlist * sizeof(HANDLE), NULL, NULL)) {
            six.lpAttributeList = al;
            made = CreateProcessW(NULL, cmd, NULL, NULL, TRUE, CREATE_SUSPENDED | EXTENDED_STARTUPINFO_PRESENT, NULL, NULL, &six.StartupInfo, &pi);
          }
          DeleteProcThreadAttributeList(al);
        }
        free(al);
      }
      /* where the list cannot be used (handles of an old console), start it the plain way */
      if (!made && !CreateProcessW(NULL, cmd, NULL, NULL, TRUE, CREATE_SUSPENDED, NULL, NULL, &si, &pi)) { result = -2; goto done; }
    }
    /* a job, so that a timeout can also stop what the program started */
    job = CreateJobObjectW(NULL, NULL);
    if (job && !AssignProcessToJobObject(job, pi.hProcess)) { CloseHandle(job); job = NULL; }
    ResumeThread(pi.hThread);
    if (bg) {
      INK_RES_LOCK();
      memset(&ink_bg[slot], 0, sizeof ink_bg[slot]);
      ink_bg[slot].used = 1; ink_bg[slot].out_fd = out_fd; ink_bg[slot].err_fd = err_fd;
      ink_bg[slot].proc = pi.hProcess; ink_bg[slot].job = job;
      CloseHandle(pi.hThread);
      ink_bg_gen[slot] = (ink_bg_gen[slot] + 1) % 1000000;
      result = INK_BG_BASE + slot + (int64_t)ink_bg_gen[slot] * INK_MAX_BG;
      INK_RES_UNLOCK();
      goto done;
    }
    if (WaitForSingleObject(pi.hProcess, (DWORD)timeout_ms) != WAIT_OBJECT_0) {
      if (job) TerminateJobObject(job, 1);
      TerminateProcess(pi.hProcess, 1);
      WaitForSingleObject(pi.hProcess, 5000);
      result = -4;
    } else {
      GetExitCodeProcess(pi.hProcess, &code);
      status = (int64_t)code;
      result = 0;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    if (job) CloseHandle(job);
  }
#else
  {
    int ep[2];
    int st = 0, child_errno = 0;
    ssize_t got;
    pid_t pid;
    int64_t deadline;
    struct timespec nap;
    long step = 200000; /* ns */
    if (pipe(ep) != 0) goto done;
    fcntl(ep[1], F_SETFD, FD_CLOEXEC);
    pid = fork();
    if (pid < 0) { close(ep[0]); close(ep[1]); result = -2; goto done; }
    if (pid == 0) {
      if (in_f) {
        dup2(fileno(in_f), 0); dup2(fileno(out_f), 1); dup2(fileno(err_f), 2);
        setpgid(0, 0); /* its own group, so that a timeout can stop everything it started */
      }
      for (int fd = 3; fd < 256; fd++) if (fd != ep[1]) close(fd);
      execvp(argv[0], argv);
      { int e = errno; if (write(ep[1], &e, sizeof(e)) < 0) { } }
      _exit(127);
    }
    if (in_f) setpgid(pid, pid);
    close(ep[1]);
    do { got = read(ep[0], &child_errno, sizeof(child_errno)); } while (got < 0 && errno == EINTR);
    close(ep[0]);
    if (got > 0) { /* exec failed */
      while (waitpid(pid, &st, 0) < 0 && errno == EINTR) { }
      result = -2;
      goto done;
    }
    if (bg) {
      INK_RES_LOCK();
      memset(&ink_bg[slot], 0, sizeof ink_bg[slot]);
      ink_bg[slot].used = 1; ink_bg[slot].out_fd = out_fd; ink_bg[slot].err_fd = err_fd;
      ink_bg[slot].pid = pid;
      ink_bg_gen[slot] = (ink_bg_gen[slot] + 1) % 1000000;
      result = INK_BG_BASE + slot + (int64_t)ink_bg_gen[slot] * INK_MAX_BG;
      INK_RES_UNLOCK();
      goto done;
    }
    deadline = ink_proc_now() + timeout_ms;
    for (;;) {
      pid_t r = waitpid(pid, &st, WNOHANG);
      if (r == pid) { result = 0; break; }
      if (r < 0 && errno != EINTR) goto done;
      if (ink_proc_now() >= deadline) {
        kill(in_f ? -pid : pid, SIGKILL);
        while (waitpid(pid, &st, 0) < 0 && errno == EINTR) { }
        result = -4;
        break;
      }
      nap.tv_sec = 0; nap.tv_nsec = step;
      nanosleep(&nap, NULL);
      if (step < 10000000) step *= 2;
    }
    if (result == 0) status = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + (WIFSIGNALED(st) ? WTERMSIG(st) : 0);
  }
#endif
  if (result == 0 && in_f) {
    if (fseek(out_f, 0, SEEK_SET) != 0 || fseek(err_f, 0, SEEK_SET) != 0) result = -3;
    else result = out_fd + 64 * (int64_t)err_fd;
  }
done:
  if (in_f) fclose(in_f);
  if (slot >= 0) { INK_RES_LOCK(); if (ink_bg[slot].used == 2) ink_bg[slot].used = 0; INK_RES_UNLOCK(); }
  if (result < 0) {
    INK_RES_LOCK();
    if (out_f) { fclose(out_f); ink_fds[out_fd] = NULL; }
    if (err_f) { fclose(err_f); ink_fds[err_fd] = NULL; }
    INK_RES_UNLOCK();
  } else if (!bg) {
    ink_st64(16, (uint64_t)status);
  }
  return result;
}
/* A program started in the background. mode 0: wait up to timeout_ms for it to
   end, stop it if it has not, and give its output like ink_proc_run (or -4).
   mode 1: 1 if it is still running, 0 if it has ended (it stays to be waited
   for). mode 2: stop it if it runs and forget it. -7 for an unknown id. */
static int64_t ink_proc_wait_slot(int s, int64_t timeout_ms, int64_t mode);
static int64_t ink_proc_wait(int64_t id, int64_t timeout_ms, int64_t mode) {
  int64_t rel = id - INK_BG_BASE;
  int s = (int)(rel % INK_MAX_BG);
  if (id < INK_BG_BASE || rel / INK_MAX_BG >= 1000000) return -7;
  INK_RES_LOCK();
  if (ink_bg[s].used != 1 || ink_bg_gen[s] != (uint32_t)(rel / INK_MAX_BG)) { INK_RES_UNLOCK(); return -7; }
  if (ink_bg_busy[s]) {
    /* another thread waits on it: it still runs as far as this one knows; it cannot be collected twice */
    INK_RES_UNLOCK();
    return mode == 1 || mode == 3 ? 1 : -7;
  }
  ink_bg_busy[s] = 1;
  INK_RES_UNLOCK();
  int64_t r = ink_proc_wait_slot(s, timeout_ms, mode);
  INK_RES_LOCK();
  ink_bg_busy[s] = 0;
  INK_RES_UNLOCK();
  return r;
}
static int64_t ink_proc_wait_slot(int s, int64_t timeout_ms, int64_t mode) {
  ink_bg_t* b;
  int timed_out = 0;
  int64_t result;
  b = &ink_bg[s];
  if (timeout_ms < 0) timeout_ms = 0;
  if (timeout_ms > INK_PROC_MAX_WAIT) timeout_ms = INK_PROC_MAX_WAIT;
  if (mode == 1 || mode == 2) timeout_ms = 0; /* mode 3: wait up to timeout_ms, do not collect */
  if (!b->finished) {
#if defined(_WIN32)
    if (WaitForSingleObject(b->proc, (DWORD)timeout_ms) == WAIT_OBJECT_0) {
      DWORD code = 0;
      GetExitCodeProcess(b->proc, &code);
      b->status = (int64_t)code;
      b->finished = 1;
    }
#else
    int st = 0;
    int64_t deadline = ink_proc_now() + timeout_ms;
    struct timespec nap;
    long step = 200000; /* ns */
    for (;;) {
      pid_t r = waitpid(b->pid, &st, WNOHANG);
      if (r == b->pid) {
        b->status = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + (WIFSIGNALED(st) ? WTERMSIG(st) : 0);
        b->finished = 1;
        break;
      }
      if (r < 0 && errno != EINTR) { b->status = 127; b->finished = 1; break; }
      if (ink_proc_now() >= deadline) break;
      nap.tv_sec = 0; nap.tv_nsec = step;
      nanosleep(&nap, NULL);
      if (step < 10000000) step *= 2;
    }
#endif
  }
  if (mode == 1 || mode == 3) return b->finished ? 0 : 1;
  if (!b->finished) {
    timed_out = 1;
#if defined(_WIN32)
    if (b->job) TerminateJobObject(b->job, 1);
    TerminateProcess(b->proc, 1);
    WaitForSingleObject(b->proc, 5000);
#else
    {
      int st = 0;
      kill(-b->pid, SIGKILL);
      while (waitpid(b->pid, &st, 0) < 0 && errno == EINTR) { }
    }
#endif
  }
#if defined(_WIN32)
  CloseHandle(b->proc);
  if (b->job) CloseHandle(b->job);
#endif
  {
    INK_RES_LOCK();
    int ofd = b->out_fd, efd = b->err_fd;
    int64_t bst = b->status;
    FILE* out_f = ink_fds[ofd];
    FILE* err_f = ink_fds[efd];
    b->used = 0; /* the slot may be claimed again from here on */
    if (mode == 2 || timed_out || !out_f || !err_f || fseek(out_f, 0, SEEK_SET) != 0 || fseek(err_f, 0, SEEK_SET) != 0) {
      if (out_f) { fclose(out_f); ink_fds[ofd] = NULL; }
      if (err_f) { fclose(err_f); ink_fds[efd] = NULL; }
      INK_RES_UNLOCK();
      return mode == 2 ? 0 : timed_out ? -4 : -3;
    }
    INK_RES_UNLOCK();
    ink_st64(16, (uint64_t)bst);
    result = ofd + 64 * (int64_t)efd;
  }
  return result;
}
#endif
/* ---- devices (effect `dev`) ----
   A program with the `dev` effect can open hardware devices by their system
   name (a serial port such as "COM3" or "/dev/ttyUSB0", a device file such as
   "/dev/i2c-1" or a file under /sys) and exchange bytes with them. The person
   running the program can restrict that with the environment variable
   INK_ALLOW_DEV (comma separated names, exact; "*" allows every device, an
   empty value none). Without the variable every device may be opened.
   Results: >= 0 ok, -1 not allowed, -2 cannot open, -3 failed, -5 not an open
   device, -6 too many open devices, -7 invalid argument, -9 end of input. */
#ifdef INK_USE_DEV
#if !defined(_WIN32)
#include <sys/types.h>
#include <fcntl.h>
#include <poll.h>
#include <termios.h>
typedef int ink_devh;
#else
typedef HANDLE ink_devh;
#endif
enum { INK_MAX_DEV = 32, INK_DEV_MAX_WAIT = 600000 };
static ink_devh ink_devs[INK_MAX_DEV];
static uint8_t ink_dev_used[INK_MAX_DEV];
static uint8_t ink_dev_serial_port[INK_MAX_DEV];
static uint64_t ink_dev_gen[INK_MAX_DEV];

static int ink_dev_allowed(const char* name) {
#ifdef INK_NO_SANDBOX
  (void)name;
  return 1;
#else
  const char* list = getenv("INK_ALLOW_DEV");
  size_t n = strlen(name);
  if (!list) return 1; /* no list: no restriction */
  while (*list) {
    const char* e = strchr(list, ',');
    size_t len = e ? (size_t)(e - list) : strlen(list);
    if ((len == 1 && list[0] == '*') || (len == n && memcmp(list, name, n) == 0)) return 1;
    list += len + (e ? 1 : 0);
  }
  return 0;
#endif
}
static int ink_dev_slot(int64_t id) {
  int slot = (int)(id & 0xff);
  if (id < 0 || slot >= INK_MAX_DEV || !ink_dev_used[slot] || (uint64_t)(id >> 8) != ink_dev_gen[slot]) return -1;
  return slot;
}
static int64_t ink_dev_ms(void) {
#if defined(_WIN32)
  return (int64_t)GetTickCount64();
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}
static int64_t ink_dev_open(int64_t ptr, int64_t len) {
  char name[1024];
  int slot = 0;
  ink_devh h;
  if (len <= 0 || len >= (int64_t)sizeof(name) - 8 || !ink_range((uint32_t)ptr, (uint32_t)len)) return -7;
  memcpy(name, ink_mem + (uint32_t)ptr, (size_t)len);
  name[len] = 0;
  if (strlen(name) != (size_t)len) return -7;
  if (!ink_dev_allowed(name)) return -1;
  while (slot < INK_MAX_DEV && ink_dev_used[slot]) slot++;
  if (slot == INK_MAX_DEV) return -6;
#if defined(_WIN32)
  {
    static INK_TLS wchar_t w[1100];
    char full[1040];
    /* "COM12" needs the device prefix; names that already have one are used as they are */
    if (name[0] == '\\') snprintf(full, sizeof(full), "%s", name);
    else snprintf(full, sizeof(full), "\\\\.\\%s", name);
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, full, -1, w, 1050) <= 0) return -7;
    h = CreateFileW(w, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) h = CreateFileW(w, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) h = CreateFileW(w, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return -2;
    { DCB dcb; memset(&dcb, 0, sizeof(dcb)); dcb.DCBlength = sizeof(dcb); ink_dev_serial_port[slot] = GetCommState(h, &dcb) ? 1 : 0; }
  }
#else
  h = open(name, O_RDWR | O_NOCTTY | O_NONBLOCK);
  if (h < 0) h = open(name, O_RDONLY | O_NOCTTY | O_NONBLOCK);
  if (h < 0) h = open(name, O_WRONLY | O_NOCTTY | O_NONBLOCK);
  if (h < 0) return -2;
  fcntl(h, F_SETFD, FD_CLOEXEC);
  ink_dev_serial_port[slot] = isatty(h) ? 1 : 0;
#endif
  ink_devs[slot] = h;
  ink_dev_used[slot] = 1;
  ink_dev_gen[slot]++;
  return (int64_t)(ink_dev_gen[slot] << 8) | slot;
}
static int64_t ink_dev_close(int64_t id) {
  int slot = ink_dev_slot(id);
  if (slot < 0) return -5;
#if defined(_WIN32)
  CloseHandle(ink_devs[slot]);
#else
  close(ink_devs[slot]);
#endif
  ink_dev_used[slot] = 0;
  return 0;
}
/* Serial line settings: the given speed, 8 data bits, no parity, 1 stop bit, no
   flow control, bytes passed through unchanged. */
static int64_t ink_dev_serial(int64_t id, int64_t baud) {
  int slot = ink_dev_slot(id);
  if (slot < 0) return -5;
  if (baud < 50 || baud > 4000000 || !ink_dev_serial_port[slot]) return -7;
#if defined(_WIN32)
  {
    DCB dcb;
    memset(&dcb, 0, sizeof(dcb));
    dcb.DCBlength = sizeof(dcb);
    if (!GetCommState(ink_devs[slot], &dcb)) return -3;
    dcb.BaudRate = (DWORD)baud; dcb.ByteSize = 8; dcb.Parity = NOPARITY; dcb.StopBits = ONESTOPBIT;
    dcb.fBinary = TRUE; dcb.fParity = FALSE; dcb.fOutxCtsFlow = FALSE; dcb.fOutxDsrFlow = FALSE;
    dcb.fDtrControl = DTR_CONTROL_ENABLE; dcb.fRtsControl = RTS_CONTROL_ENABLE;
    dcb.fOutX = FALSE; dcb.fInX = FALSE; dcb.fNull = FALSE; dcb.fAbortOnError = FALSE;
    return SetCommState(ink_devs[slot], &dcb) ? 0 : -7;
  }
#else
  {
    struct termios t;
    speed_t sp;
    switch (baud) {
      case 50: sp = B50; break; case 75: sp = B75; break; case 110: sp = B110; break; case 134: sp = B134; break;
      case 150: sp = B150; break; case 200: sp = B200; break; case 300: sp = B300; break; case 600: sp = B600; break;
      case 1200: sp = B1200; break; case 1800: sp = B1800; break; case 2400: sp = B2400; break; case 4800: sp = B4800; break;
      case 9600: sp = B9600; break; case 19200: sp = B19200; break; case 38400: sp = B38400; break;
#ifdef B57600
      case 57600: sp = B57600; break;
#endif
#ifdef B115200
      case 115200: sp = B115200; break;
#endif
#ifdef B230400
      case 230400: sp = B230400; break;
#endif
#ifdef B460800
      case 460800: sp = B460800; break;
#endif
#ifdef B921600
      case 921600: sp = B921600; break;
#endif
#ifdef B1000000
      case 1000000: sp = B1000000; break;
#endif
#ifdef B2000000
      case 2000000: sp = B2000000; break;
#endif
      default: return -7;
    }
    if (tcgetattr(ink_devs[slot], &t) != 0) return -3;
    t.c_iflag &= ~(tcflag_t)(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | ICRNL | IXON | IXOFF | IXANY);
    t.c_oflag &= ~(tcflag_t)OPOST;
    t.c_lflag &= ~(tcflag_t)(ECHO | ECHONL | ICANON | ISIG | IEXTEN);
    t.c_cflag &= ~(tcflag_t)(CSIZE | PARENB | CSTOPB);
#ifdef CRTSCTS
    t.c_cflag &= ~(tcflag_t)CRTSCTS;
#endif
    t.c_cflag |= CS8 | CREAD | CLOCAL;
    t.c_cc[VMIN] = 0; t.c_cc[VTIME] = 0;
    if (cfsetispeed(&t, sp) != 0 || cfsetospeed(&t, sp) != 0) return -7;
    return tcsetattr(ink_devs[slot], TCSANOW, &t) == 0 ? 0 : -3;
  }
#endif
}
/* Up to max bytes into ptr; 0 if nothing arrived within timeout_ms. */
static int64_t ink_dev_read(int64_t id, int64_t ptr, int64_t max, int64_t timeout_ms) {
  int slot = ink_dev_slot(id);
  if (slot < 0) return -5;
  if (max < 1 || max > 32768 || timeout_ms < 1 || !ink_range((uint32_t)ptr, (uint32_t)max)) return -7;
  if (timeout_ms > INK_DEV_MAX_WAIT) timeout_ms = INK_DEV_MAX_WAIT;
  fflush(stdout);
#if defined(_WIN32)
  {
    HANDLE h = ink_devs[slot];
    DWORD got = 0;
    if (ink_dev_serial_port[slot]) {
      /* return as soon as at least one byte is there, or when the time is over */
      COMMTIMEOUTS to;
      memset(&to, 0, sizeof(to));
      to.ReadIntervalTimeout = MAXDWORD; to.ReadTotalTimeoutMultiplier = MAXDWORD; to.ReadTotalTimeoutConstant = (DWORD)timeout_ms;
      if (!SetCommTimeouts(h, &to)) return -3;
      if (!ReadFile(h, ink_mem + (uint32_t)ptr, (DWORD)max, &got, NULL)) return -3;
      return (int64_t)got;
    }
    if (GetFileType(h) == FILE_TYPE_PIPE) {
      int64_t start = ink_dev_ms();
      for (;;) {
        DWORD avail = 0;
        if (!PeekNamedPipe(h, NULL, 0, NULL, &avail, NULL)) return GetLastError() == ERROR_BROKEN_PIPE ? -9 : -3;
        if (avail > 0) break;
        if (ink_dev_ms() - start >= timeout_ms) return 0;
        Sleep(1);
      }
    }
    if (!ReadFile(h, ink_mem + (uint32_t)ptr, (DWORD)max, &got, NULL)) return GetLastError() == ERROR_BROKEN_PIPE ? -9 : -3;
    return got == 0 ? -9 : (int64_t)got;
  }
#else
  {
    struct pollfd p;
    int64_t start = ink_dev_ms();
    for (;;) {
      int64_t left = timeout_ms - (ink_dev_ms() - start);
      ssize_t n;
      int r;
      if (left <= 0) return 0;
      p.fd = ink_devs[slot]; p.events = POLLIN; p.revents = 0;
      r = poll(&p, 1, (int)left);
      if (r < 0) { if (errno == EINTR) continue; return -3; }
      if (r == 0) return 0;
      n = read(ink_devs[slot], ink_mem + (uint32_t)ptr, (size_t)max);
      if (n > 0) return (int64_t)n;
      if (n == 0) {
        /* a serial line with nothing to read reports 0 too: only other devices end */
        if (!ink_dev_serial_port[slot]) return -9;
        { struct timespec nap; nap.tv_sec = 0; nap.tv_nsec = 1000000; nanosleep(&nap, NULL); }
        continue;
      }
      if (errno == EINTR || errno == EAGAIN) continue;
      return -3;
    }
  }
#endif
}
/* Writes len bytes from ptr within timeout_ms; the number written. */
static int64_t ink_dev_write(int64_t id, int64_t ptr, int64_t len, int64_t timeout_ms) {
  int slot = ink_dev_slot(id);
  if (slot < 0) return -5;
  if (len < 0 || len > 32768 || timeout_ms < 1 || !ink_range((uint32_t)ptr, (uint32_t)len)) return -7;
  if (timeout_ms > INK_DEV_MAX_WAIT) timeout_ms = INK_DEV_MAX_WAIT;
#if defined(_WIN32)
  {
    DWORD put = 0;
    if (ink_dev_serial_port[slot]) {
      COMMTIMEOUTS to;
      memset(&to, 0, sizeof(to));
      to.ReadIntervalTimeout = MAXDWORD; to.WriteTotalTimeoutConstant = (DWORD)timeout_ms;
      if (!SetCommTimeouts(ink_devs[slot], &to)) return -3;
    }
    if (!WriteFile(ink_devs[slot], ink_mem + (uint32_t)ptr, (DWORD)len, &put, NULL)) return -3;
    return (int64_t)put;
  }
#else
  {
    int64_t start = ink_dev_ms();
    int64_t done = 0;
    while (done < len) {
      struct pollfd p;
      int64_t left = timeout_ms - (ink_dev_ms() - start);
      ssize_t n;
      int r;
      if (left <= 0) break;
      p.fd = ink_devs[slot]; p.events = POLLOUT; p.revents = 0;
      r = poll(&p, 1, (int)left);
      if (r < 0) { if (errno == EINTR) continue; return -3; }
      if (r == 0) break;
      n = write(ink_devs[slot], ink_mem + (uint32_t)ptr + done, (size_t)(len - done));
      if (n > 0) { done += n; continue; }
      if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
      return -3;
    }
    return done;
  }
#endif
}
#endif
/* ---- foreign functions (effect `ffi`) ----
   A program with the `ffi` effect can load a shared library of the system and
   call its C functions with up to 8 integer or pointer arguments, and it can
   allocate, read and write raw memory to exchange data with them. This is the
   way to everything the system offers (device control calls, USB, graphics),
   and it is outside Ink's safety guarantees: a wrong address or a wrong
   argument list can crash or corrupt the program.
   The person running the program can restrict the libraries with the
   environment variable INK_ALLOW_FFI (comma separated names, exact; "*" allows
   every library, an empty value none). Without the variable every library may
   be loaded.
   Results: >= 0 ok, -1 not allowed, -2 cannot load / no such function,
   -5 not an open library, -6 too many libraries, -7 invalid argument. */
#ifdef INK_USE_FFI
#if !defined(_WIN32)
#include <dlfcn.h>
#endif
enum { INK_MAX_LIB = 32 };
static void* ink_libs[INK_MAX_LIB];
static char ink_lib_names[INK_MAX_LIB][264];
typedef int64_t (*ink_ffi_fn)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);

static int ink_ffi_allowed(const char* name) {
#ifdef INK_NO_SANDBOX
  (void)name;
  return 1;
#else
  const char* list = getenv("INK_ALLOW_FFI");
  size_t n = strlen(name);
  if (!list) return 1; /* no list: no restriction */
  while (*list) {
    const char* e = strchr(list, ',');
    size_t len = e ? (size_t)(e - list) : strlen(list);
    if ((len == 1 && list[0] == '*') || (len == n && memcmp(list, name, n) == 0)) return 1;
    list += len + (e ? 1 : 0);
  }
  return 0;
#endif
}
static int ink_ffi_name(char* out, size_t cap, int64_t ptr, int64_t len) {
  if (len <= 0 || len >= (int64_t)cap || !ink_range((uint32_t)ptr, (uint32_t)len)) return 0;
  memcpy(out, ink_mem + (uint32_t)ptr, (size_t)len);
  out[len] = 0;
  return strlen(out) == (size_t)len;
}
static int64_t ink_ffi_open(int64_t ptr, int64_t len) {
  char name[1024];
  int slot = 0;
  void* h;
  if (sizeof(void*) != 8) return -2; /* the calling convention used below needs a 64-bit system */
  if (!ink_ffi_name(name, sizeof(name), ptr, len)) return -7;
  if (!ink_ffi_allowed(name)) return -1;
  for (int i = 0; i < INK_MAX_LIB; i++) if (ink_libs[i] && strcmp(ink_lib_names[i], name) == 0) return i; /* already loaded */
  while (slot < INK_MAX_LIB && ink_libs[slot]) slot++;
  if (slot == INK_MAX_LIB) return -6;
#if defined(_WIN32)
  {
    static INK_TLS wchar_t w[1100];
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name, -1, w, 1050) <= 0) return -7;
    h = (void*)LoadLibraryW(w);
  }
#else
  h = dlopen(name, RTLD_NOW | RTLD_LOCAL);
#endif
  if (!h) return -2;
  ink_libs[slot] = h;
  snprintf(ink_lib_names[slot], sizeof(ink_lib_names[slot]), "%s", strlen(name) < sizeof(ink_lib_names[slot]) ? name : "");
  return slot;
}
/* Calls the function `name` of library `lib` with the nargs 64-bit values stored
   at address 4096; its result is stored at address 16. */
static int64_t ink_ffi_call(int64_t lib, int64_t ptr, int64_t len, int64_t nargs) {
  char name[256];
  int64_t a[8] = { 0, 0, 0, 0, 0, 0, 0, 0 };
  void* sym;
  ink_ffi_fn fn;
  if (lib < 0 || lib >= INK_MAX_LIB || !ink_libs[lib]) return -5;
  if (nargs < 0 || nargs > 8 || !ink_ffi_name(name, sizeof(name), ptr, len)) return -7;
  for (int i = 0; i < (int)nargs; i++) a[i] = ink_ld64(4096 + 8 * i);
#if defined(_WIN32)
  sym = (void*)GetProcAddress((HMODULE)ink_libs[lib], name);
#else
  sym = dlsym(ink_libs[lib], name);
#endif
  if (!sym) return -2;
  fflush(stdout);
  fflush(stderr);
  memcpy(&fn, &sym, sizeof(fn));
  ink_st64(16, (uint64_t)fn(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]));
  return 0;
}
static int64_t ink_ffi_alloc(int64_t size) {
  if (size < 1 || size > ((int64_t)1 << 31)) return 0;
  return (int64_t)(intptr_t)calloc(1, (size_t)size);
}
static int64_t ink_ffi_free(int64_t addr) {
  free((void*)(intptr_t)addr);
  return 0;
}
/* dir 0: len bytes from ptr (in the scratch memory) to addr; dir 1: from addr to ptr. */
static int64_t ink_ffi_copy(int64_t addr, int64_t ptr, int64_t len, int64_t dir) {
  if (addr == 0 || len < 0 || len > 32768 || !ink_range((uint32_t)ptr, (uint32_t)len)) return -7;
  if (dir == 0) memcpy((void*)(intptr_t)addr, ink_mem + (uint32_t)ptr, (size_t)len);
  else memcpy(ink_mem + (uint32_t)ptr, (void*)(intptr_t)addr, (size_t)len);
  return 0;
}
#endif
static void ink_init(int argc, char** argv) {
  ink_argc = argc; ink_argv = argv;
#if defined(_WIN32)
  /* bytes in, bytes out: no CR/LF translation and no Ctrl-Z end-of-file */
  _setmode(_fileno(stdin), _O_BINARY); _setmode(_fileno(stdout), _O_BINARY); _setmode(_fileno(stderr), _O_BINARY);
  { /* arguments as UTF-8 instead of the ANSI code page */
    int n = 0;
    wchar_t** wv = CommandLineToArgvW(GetCommandLineW(), &n);
    if (wv && n > 0) {
      char** av = (char**)calloc((size_t)n + 1, sizeof(char*));
      int ok = av != NULL;
      for (int i = 0; ok && i < n; i++) {
        int len = WideCharToMultiByte(CP_UTF8, 0, wv[i], -1, NULL, 0, NULL, NULL);
        av[i] = len > 0 ? (char*)malloc((size_t)len) : NULL;
        if (!av[i] || WideCharToMultiByte(CP_UTF8, 0, wv[i], -1, av[i], len, NULL, NULL) <= 0) ok = 0;
      }
      if (ok) { ink_argc = n; ink_argv = av; }
    }
  }
#endif
}
static int64_t ink_random(int64_t ptr, int64_t len) {
  if (len < 0 || !ink_range((uint32_t)ptr, (uint32_t)len)) return 21;
#if defined(_WIN32)
  for (int64_t i = 0; i < len; i++) { unsigned int v; if (rand_s(&v)) return 52; ink_mem[(uint32_t)ptr + i] = (uint8_t)v; }
  return 0;
#else
  FILE* f = fopen("/dev/urandom", "rb");
  if (!f) return 52;
  size_t got = fread(ink_mem + (uint32_t)ptr, 1, (size_t)len, f);
  fclose(f);
  return got == (size_t)len ? 0 : 52;
#endif
}

/* ---- network: outgoing TCP connections ----
   Compiled in only for programs that use the `net` effect. A connection is
   allowed only to a host:port pair listed in the environment variable
   INK_ALLOW_NET (comma separated, e.g. "example.com:80,127.0.0.1:5432");
   an empty value allows nothing, and without the variable every connection is
   allowed. A host *name* that resolves to a loopback,
   private, link-local or otherwise non-public address is refused (so a public
   name cannot be pointed at the local network); write "localhost" or the IP
   address to reach those. Sockets are non-blocking and every wait has a limit.
   A connection id is slot | generation << 8 with a 48-bit generation, so a
   closed id never refers to a later connection that reuses the slot (the
   generation would need 2^48 reuses to come back). Listener ids additionally
   carry bit 60, so a listener id is never a valid connection id.
   Results: >= 0 ok, -1 not allowed, -2 cannot resolve, -3 failed, -4 timed out,
   -5 not an open connection, -6 too many connections, -7 invalid argument,
   -8 the name resolves to a local address, -9 cannot listen on that address. */
#ifdef INK_USE_NET
#if defined(_WIN32)
#include <winsock2.h>
#include <ws2tcpip.h>
#if defined(_MSC_VER)
#pragma comment(lib, "ws2_32")
#endif
typedef SOCKET ink_sock;
#define INK_BADSOCK INVALID_SOCKET
#define ink_closesock closesocket
#else
#include <sys/types.h>
#include <sys/socket.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <fcntl.h>
typedef int ink_sock;
#define INK_BADSOCK (-1)
#define ink_closesock close
#endif
enum { INK_MAX_CONN = 250 /* a slot must fit in the low 8 bits of an id */, INK_NET_MAX_WAIT = 600000 /* ms: no single wait is longer than 10 minutes */ };
static ink_sock ink_conns[INK_MAX_CONN];
static uint8_t ink_conn_used[INK_MAX_CONN];
static uint64_t ink_conn_gen[INK_MAX_CONN];
#define INK_GEN_MASK ((uint64_t)0xffffffffffff) /* 48 bits */
#define INK_LISTEN_TAG ((int64_t)1 << 60)
static int ink_net_ready;

static int ink_net_init(void) {
  if (ink_net_ready) return 1;
#if defined(_WIN32)
  { WSADATA data; if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return 0; }
#endif
  ink_net_ready = 1;
  return 1;
}
static int64_t ink_net_now(void) { /* monotonic milliseconds */
#if defined(_WIN32)
  return (int64_t)GetTickCount64();
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}
static int ink_net_would_block(void) {
#if defined(_WIN32)
  return WSAGetLastError() == WSAEWOULDBLOCK;
#else
  return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR;
#endif
}
static int ink_net_same(const char* a, size_t n, const char* b) { /* case-insensitive, b is NUL-terminated */
  if (strlen(b) != n) return 0;
  for (size_t i = 0; i < n; i++) {
    char x = a[i], y = b[i];
    if (x >= 'A' && x <= 'Z') x = (char)(x + 32);
    if (y >= 'A' && y <= 'Z') y = (char)(y + 32);
    if (x != y) return 0;
  }
  return 1;
}
static int ink_net_allowed_in(const char* var, const char* host, int64_t port) {
  const char* list = getenv(var);
  if (!list) return 1; /* no list: no restriction */
  while (*list) {
    const char* end = strchr(list, ',');
    const char* colon;
    if (!end) end = list + strlen(list);
    colon = end;
    while (colon > list && colon[-1] != ':') colon--; /* just after the last ':' of this entry */
    if (colon > list && colon < end && (*colon != '0' || colon + 1 == end)) { /* no leading zeros */
      int64_t p = 0;
      const char* d = colon;
      while (d < end && *d >= '0' && *d <= '9' && p < 100000) p = p * 10 + (*d++ - '0');
      if (d == end && p == port && ink_net_same(list, (size_t)(colon - 1 - list), host)) return 1;
    }
    list = *end ? end + 1 : end;
  }
  return 0;
}
static int ink_net_local4(uint32_t a) { /* host byte order: anything that is not a public unicast address */
  return (a >> 24) == 0 || (a >> 24) == 10 || (a >> 24) == 127
    || (a >> 22) == 0x191           /* 100.64.0.0/10   shared address space */
    || (a >> 16) == 0xA9FE          /* 169.254.0.0/16  link local */
    || (a >> 20) == 0xAC1           /* 172.16.0.0/12 */
    || (a >> 8) == 0xC00000         /* 192.0.0.0/24    protocol assignments */
    || (a >> 8) == 0xC00002         /* 192.0.2.0/24    documentation */
    || (a >> 8) == 0xC05863         /* 192.88.99.0/24  6to4 relay */
    || (a >> 16) == 0xC0A8          /* 192.168.0.0/16 */
    || (a >> 17) == 0x6309          /* 198.18.0.0/15   benchmarking */
    || (a >> 8) == 0xC63364         /* 198.51.100.0/24 documentation */
    || (a >> 8) == 0xCB0071         /* 203.0.113.0/24  documentation */
    || (a >> 28) >= 0xE;            /* multicast, reserved, broadcast */
}
static uint32_t ink_net_v4at(const uint8_t* b) { return (uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3]; }
static int ink_net_local(const struct sockaddr* sa) {
  if (sa->sa_family == AF_INET) return ink_net_local4(ntohl(((const struct sockaddr_in*)sa)->sin_addr.s_addr));
  if (sa->sa_family == AF_INET6) {
    const uint8_t* b = ((const struct sockaddr_in6*)sa)->sin6_addr.s6_addr;
    int z8 = 1, z10 = 1;
    for (int i = 0; i < 8; i++) if (b[i]) z8 = 0;
    for (int i = 8; i < 10; i++) if (b[i]) z10 = 0;
    z10 = z10 && z8;
    if (z10 && b[10] == 0xff && b[11] == 0xff) return ink_net_local4(ink_net_v4at(b + 12));   /* ::ffff:a.b.c.d mapped */
    if (z10 && b[10] == 0 && b[11] == 0) return 1;                                              /* ::, ::1, ::a.b.c.d */
    if (z8 && b[8] == 0xff && b[9] == 0xff && b[10] == 0 && b[11] == 0) return ink_net_local4(ink_net_v4at(b + 12)); /* ::ffff:0:a.b.c.d */
    if (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b) {                        /* NAT64: 64:ff9b::/96, 64:ff9b:1::/48 */
      int wk = 1;
      for (int i = 4; i < 12; i++) if (b[i]) wk = 0;
      if (wk) return ink_net_local4(ink_net_v4at(b + 12));
      if (b[4] == 0 && b[5] == 1) return 1;                                                     /* local-use prefix */
    }
    if (b[0] == 0x20 && b[1] == 0x02) return ink_net_local4(ink_net_v4at(b + 2));             /* 6to4: 2002::/16 */
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0 && b[3] == 0) return 1;                      /* Teredo: 2001::/32 */
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) return 1;                /* documentation: 2001:db8::/32 */
    if (b[0] == 0x01 && b[1] == 0x00 && z8 == 0) { int d = 1; for (int i = 2; i < 8; i++) if (b[i]) d = 0; if (d) return 1; } /* discard: 100::/64 */
    if ((b[0] & 0xfe) == 0xfc) return 1;                                                        /* fc00::/7 unique local */
    if (b[0] == 0xfe && (b[1] & 0x80)) return 1;                                                /* fe80::/10 link local, fec0::/10 site local */
    if (b[0] == 0xff) return 1;                                                                 /* multicast */
    return 0;
  }
  return 1;
}
/* 1 = ready, 0 = timed out, -1 = error */
static int ink_net_wait(ink_sock s, int for_write, int64_t timeout_ms) {
  if (timeout_ms > INK_NET_MAX_WAIT) timeout_ms = INK_NET_MAX_WAIT;
  if (timeout_ms < 0) timeout_ms = 0;
#if defined(_WIN32)
  fd_set set, bad;
  struct timeval tv;
  int n;
  FD_ZERO(&set); FD_SET(s, &set); FD_ZERO(&bad); FD_SET(s, &bad);
  tv.tv_sec = (long)(timeout_ms / 1000); tv.tv_usec = (long)(timeout_ms % 1000) * 1000;
  n = select(0, for_write ? NULL : &set, for_write ? &set : NULL, &bad, &tv);
  return n < 0 ? -1 : n == 0 ? 0 : 1;
#else
  struct pollfd p;
  int n;
  p.fd = s; p.events = (short)(for_write ? POLLOUT : POLLIN); p.revents = 0;
  {
    int64_t start = ink_net_now(), left = timeout_ms;
    do { n = poll(&p, 1, (int)left); left = timeout_ms - (ink_net_now() - start); } while (n < 0 && errno == EINTR && left > 0);
    if (n < 0 && errno == EINTR) n = 0;
  }
  return n < 0 ? -1 : n == 0 ? 0 : 1;
#endif
}
/* Waits for a non-blocking connect to finish: 1 connected, 0 time is over, -1 failed. */
static int ink_net_connected(ink_sock s, int64_t timeout_ms) {
#if defined(_WIN32)
  /* Windows reports success in the write set and failure in the exception set.
     Reading SO_ERROR instead can take a whole timer tick (about 15 ms) right
     after a local connection completes, so it is not used here. */
  fd_set w, e;
  struct timeval tv;
  int n;
  if (timeout_ms > INK_NET_MAX_WAIT) timeout_ms = INK_NET_MAX_WAIT;
  if (timeout_ms < 0) timeout_ms = 0;
  FD_ZERO(&w); FD_SET(s, &w); FD_ZERO(&e); FD_SET(s, &e);
  tv.tv_sec = (long)(timeout_ms / 1000); tv.tv_usec = (long)(timeout_ms % 1000) * 1000;
  n = select(0, NULL, &w, &e, &tv);
  if (n < 0) return -1;
  if (n == 0) return 0;
  return FD_ISSET(s, &e) ? -1 : 1;
#else
  int ready = ink_net_wait(s, 1, timeout_ms);
  int failure = 0;
  socklen_t flen = (socklen_t)sizeof failure;
  if (ready == 1 && (getsockopt(s, SOL_SOCKET, SO_ERROR, (char*)&failure, &flen) != 0 || failure != 0)) ready = -1;
  return ready;
#endif
}
static void ink_net_nonblocking(ink_sock s) {
#if defined(_WIN32)
  u_long mode = 1;
  ioctlsocket(s, FIONBIO, &mode);
#else
  int flags = fcntl(s, F_GETFL, 0);
  if (flags >= 0) fcntl(s, F_SETFL, flags | O_NONBLOCK);
#endif
}
/* The scratch memory range [ptr, ptr + len) with the full 64-bit values checked. */
static int ink_net_range(int64_t ptr, int64_t len) { return ptr >= 0 && len >= 0 && ptr <= (int64_t)sizeof(ink_mem) && len <= (int64_t)sizeof(ink_mem) - ptr; }
static int64_t ink_net_connect(int64_t ptr, int64_t len, int64_t port, int64_t timeout_ms) {
  char host[256], service[8];
  struct addrinfo hints, *res = NULL, *ai;
  int literal, slot = -1;
  int64_t result = -3, start;
  if (len < 1 || len > 255 || !ink_net_range(ptr, len) || port < 1 || port > 65535 || timeout_ms < 1) return -7;
  memcpy(host, ink_mem + ptr, (size_t)len);
  host[len] = 0;
  if (strlen(host) != (size_t)len) return -7; /* a NUL inside the name */
  if (!ink_net_allowed_in("INK_ALLOW_NET", host, port)) return -1;
  if (!ink_net_init()) return -3;
  INK_RES_LOCK(); /* only a quick answer when every slot is taken: the slot is claimed later */
  for (int i = 0; i < INK_MAX_CONN; i++) if (!ink_conn_used[i]) { slot = i; break; }
  INK_RES_UNLOCK();
  if (slot < 0) return -6;
  snprintf(service, sizeof service, "%d", (int)port);
  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV; /* the port is a number: no lookup of service names */
  /* an IP literal is used exactly as written; only a name is resolved */
  literal = getaddrinfo(host, service, &hints, &res) == 0 && res;
  if (!literal) {
    if (res) { freeaddrinfo(res); res = NULL; }
    hints.ai_flags = AI_NUMERICSERV;
    if (getaddrinfo(host, service, &hints, &res) != 0 || !res) return -2;
  }
  start = ink_net_now();
  for (ai = res; ai; ai = ai->ai_next) {
    ink_sock s;
    int64_t left = timeout_ms - (ink_net_now() - start); /* one deadline for all addresses */
    if (!literal && !ink_net_same(host, (size_t)len, "localhost") && ink_net_local(ai->ai_addr)) { result = -8; continue; }
    if (left <= 0) { result = -4; break; }
    s = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
    if (s == INK_BADSOCK) continue;
#if defined(SO_NOSIGPIPE)
    { int one = 1; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, (const char*)&one, sizeof one); }
#endif
    ink_net_nonblocking(s);
    if (connect(s, ai->ai_addr, (int)ai->ai_addrlen) != 0) {
#if defined(_WIN32)
      int pending = WSAGetLastError() == WSAEWOULDBLOCK;
#else
      int pending = errno == EINPROGRESS;
#endif
      int ready = pending ? ink_net_connected(s, left) : -1;
      if (ready != 1) { ink_closesock(s); result = ready == 0 ? -4 : -3; continue; }
    }
    INK_RES_LOCK();
    slot = -1;
    for (int i = 0; i < INK_MAX_CONN; i++) if (!ink_conn_used[i]) { slot = i; break; }
    if (slot < 0) { INK_RES_UNLOCK(); ink_closesock(s); result = -6; break; }
    ink_conns[slot] = s;
    ink_conn_used[slot] = 1;
    ink_conn_gen[slot] = (ink_conn_gen[slot] + 1) & INK_GEN_MASK;
    result = slot | (int64_t)ink_conn_gen[slot] << 8;
    INK_RES_UNLOCK();
    break;
  }
  freeaddrinfo(res);
  return result;
}
/* The slot of an open connection id, or -1. */
static int ink_net_slot(int64_t id) {
  int64_t slot = id & 0xff;
  if (id < 0 || slot >= INK_MAX_CONN || !ink_conn_used[slot] || (uint64_t)(id >> 8) != ink_conn_gen[slot]) return -1;
  return (int)slot;
}
/* Sends at least one byte within timeout_ms; stores the milliseconds spent at
   scratch offset 16, so the caller can keep one deadline over many calls. */
static int64_t ink_net_send(int64_t id, int64_t ptr, int64_t len, int64_t timeout_ms) {
  int slot = ink_net_slot(id), flags = 0;
  int64_t start = ink_net_now(), result;
  if (slot < 0) return -5;
  if (len < 1 || len > 65536 || timeout_ms < 0 || !ink_net_range(ptr, len)) return -7;
#if defined(MSG_NOSIGNAL)
  flags = MSG_NOSIGNAL;
#endif
  if (timeout_ms == 0) { /* no waiting: the bytes the connection takes right now (0 if none) */
    int n = (int)send(ink_conns[slot], (const char*)ink_mem + ptr, (int)len, flags);
    ink_st64(16, 0);
    if (n >= 0) return n;
    return ink_net_would_block() ? 0 : -3;
  }
  for (;;) {
    int64_t left = timeout_ms - (ink_net_now() - start);
    int ready, n;
    if (left <= 0) { result = -4; break; }
    ready = ink_net_wait(ink_conns[slot], 1, left);
    if (ready != 1) { result = ready == 0 ? -4 : -3; break; }
    n = (int)send(ink_conns[slot], (const char*)ink_mem + ptr, (int)len, flags);
    if (n > 0) { result = n; break; }
    if (n < 0 && ink_net_would_block()) continue;
    result = -3;
    break;
  }
  ink_st64(16, (uint64_t)(ink_net_now() - start));
  return result;
}
static int64_t ink_net_recv(int64_t id, int64_t ptr, int64_t max, int64_t timeout_ms) {
  int slot = ink_net_slot(id);
  int64_t start = ink_net_now();
  if (slot < 0) return -5;
  if (max < 1 || max > 65536 || timeout_ms < 1 || !ink_net_range(ptr, max)) return -7;
  fflush(stdout);
  for (;;) {
    int64_t left = timeout_ms - (ink_net_now() - start);
    int ready, n;
    if (left <= 0) return -4;
    ready = ink_net_wait(ink_conns[slot], 0, left);
    if (ready != 1) return ready == 0 ? -4 : -3;
    n = (int)recv(ink_conns[slot], (char*)ink_mem + ptr, (int)max, 0);
    if (n >= 0) return n;
    if (ink_net_would_block()) continue;
    return -3;
  }
}
static int64_t ink_net_close(int64_t id) {
  INK_RES_LOCK();
  int slot = ink_net_slot(id);
  if (slot < 0) { INK_RES_UNLOCK(); return -5; }
  ink_closesock(ink_conns[slot]);
  ink_conn_used[slot] = 0;
  INK_RES_UNLOCK();
  return 0;
}
/* ---- listening sockets ----
   A program may listen only on an IP address and port listed in the
   environment variable INK_ALLOW_LISTEN (e.g. "127.0.0.1:8080"); "host:0"
   permits a port chosen by the system. Names are not resolved. An IPv6
   listener accepts IPv6 only (listing "::" does not open IPv4 addresses). Accepted
   connections share the connection table (and its limit) with net_connect. */
/* The address of the other side of a connection as text ("127.0.0.1:5000",
   "[::1]:5000") at ptr (at most 80 bytes); returns its length. */
static int64_t ink_net_peer(int64_t id, int64_t ptr) {
  int slot = ink_net_slot(id), n;
  struct sockaddr_storage ss;
  socklen_t sl = (socklen_t)sizeof ss;
  char host[64], serv[16];
  if (slot < 0) return -5;
  if (!ink_net_range(ptr, 80)) return -7;
  if (getpeername(ink_conns[slot], (struct sockaddr*)&ss, &sl) != 0) return -3;
  if (getnameinfo((struct sockaddr*)&ss, sl, host, (socklen_t)sizeof host, serv, (socklen_t)sizeof serv, NI_NUMERICHOST | NI_NUMERICSERV) != 0) return -3;
  n = snprintf((char*)ink_mem + ptr, 80, strchr(host, ':') ? "[%s]:%s" : "%s:%s", host, serv);
  return n > 0 && n < 80 ? n : -3;
}
enum { INK_MAX_LISTEN = 8 };
static ink_sock ink_listeners[INK_MAX_LISTEN];
static uint8_t ink_listen_used[INK_MAX_LISTEN];
static uint64_t ink_listen_gen[INK_MAX_LISTEN];

static int ink_listen_slot(int64_t id) {
  int64_t slot = id & 0xff;
  if (id < 0 || !(id & INK_LISTEN_TAG)) return -1;
  id &= ~INK_LISTEN_TAG;
  if (slot >= INK_MAX_LISTEN || !ink_listen_used[slot] || (uint64_t)(id >> 8) != ink_listen_gen[slot]) return -1;
  return (int)slot;
}
static int64_t ink_net_listen(int64_t ptr, int64_t len, int64_t port) {
  char host[256], service[8];
  struct addrinfo hints, *res = NULL;
  ink_sock s;
  int slot = -1;
  if (len < 1 || len > 255 || !ink_net_range(ptr, len) || port < 0 || port > 65535) return -7;
  memcpy(host, ink_mem + ptr, (size_t)len);
  host[len] = 0;
  if (strlen(host) != (size_t)len) return -7;
  if (!ink_net_allowed_in("INK_ALLOW_LISTEN", host, port)) return -1;
  if (!ink_net_init()) return -3;
  for (int i = 0; i < INK_MAX_LISTEN; i++) if (!ink_listen_used[i]) { slot = i; break; }
  if (slot < 0) return -6;
  snprintf(service, sizeof service, "%d", (int)port);
  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV | AI_PASSIVE;
  if (getaddrinfo(host, service, &hints, &res) != 0 || !res) return -7; /* only IP addresses */
  s = socket(res->ai_family, res->ai_socktype, res->ai_protocol);
  if (s == INK_BADSOCK) { freeaddrinfo(res); return -3; }
  {
#if defined(_WIN32)
    int one = 1; /* no other program may take over the port while it is in use */
    setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char*)&one, sizeof one);
#else
    int one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, (const char*)&one, sizeof one);
#endif
  }
  if (res->ai_family == AF_INET6) {
    int only = 1;
    setsockopt(s, IPPROTO_IPV6, IPV6_V6ONLY, (const char*)&only, sizeof only);
  }
  if (bind(s, res->ai_addr, (int)res->ai_addrlen) != 0 || listen(s, 128) != 0) { ink_closesock(s); freeaddrinfo(res); return -9; }
  freeaddrinfo(res);
  ink_net_nonblocking(s);
  ink_listeners[slot] = s;
  ink_listen_used[slot] = 1;
  ink_listen_gen[slot] = (ink_listen_gen[slot] + 1) & INK_GEN_MASK;
  return INK_LISTEN_TAG | slot | (int64_t)ink_listen_gen[slot] << 8;
}
static int64_t ink_net_accept(int64_t id, int64_t timeout_ms) {
  int lslot = ink_listen_slot(id), slot = -1;
  int64_t start = ink_net_now();
  if (lslot < 0) return -5;
  if (timeout_ms < 1) return -7;
  fflush(stdout);
  for (;;) {
    int64_t left = timeout_ms - (ink_net_now() - start);
    int ready;
    ink_sock s;
    if (left <= 0) return -4;
    ready = ink_net_wait(ink_listeners[lslot], 0, left);
    if (ready != 1) return ready == 0 ? -4 : -3;
    s = accept(ink_listeners[lslot], NULL, NULL);
    if (s == INK_BADSOCK) {
      if (ink_net_would_block()) continue;
#if !defined(_WIN32)
      if (errno == ECONNABORTED
#if defined(EPROTO)
        || errno == EPROTO
#endif
      ) continue;
#else
      if (WSAGetLastError() == WSAECONNRESET) continue;
#endif
      return -3;
    }
#if defined(SO_NOSIGPIPE)
    { int one = 1; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, (const char*)&one, sizeof one); }
#endif
    ink_net_nonblocking(s);
    INK_RES_LOCK();
    for (int i = 0; i < INK_MAX_CONN; i++) if (!ink_conn_used[i]) { slot = i; break; }
    if (slot < 0) { INK_RES_UNLOCK(); ink_closesock(s); return -6; }
    ink_conns[slot] = s;
    ink_conn_used[slot] = 1;
    ink_conn_gen[slot] = (ink_conn_gen[slot] + 1) & INK_GEN_MASK;
    { int64_t id = slot | (int64_t)ink_conn_gen[slot] << 8; INK_RES_UNLOCK(); return id; }
  }
}
static int64_t ink_net_port(int64_t id) {
  int lslot = ink_listen_slot(id);
  struct sockaddr_storage ss;
  socklen_t n = (socklen_t)sizeof ss;
  if (lslot < 0) return -5;
  if (getsockname(ink_listeners[lslot], (struct sockaddr*)&ss, &n) != 0) return -3;
  if (ss.ss_family == AF_INET) return ntohs(((struct sockaddr_in*)&ss)->sin_port);
  if (ss.ss_family == AF_INET6) return ntohs(((struct sockaddr_in6*)&ss)->sin6_port);
  return -3;
}
static int64_t ink_net_unlisten(int64_t id) {
  INK_RES_LOCK();
  int lslot = ink_listen_slot(id);
  if (lslot < 0) { INK_RES_UNLOCK(); return -5; }
  ink_closesock(ink_listeners[lslot]);
  ink_listen_used[lslot] = 0;
  INK_RES_UNLOCK();
  return 0;
}
/* ---- waiting for several sockets ----
   ids: n little-endian int64 values at ptr (connection or listener ids); one
   result byte per id follows them (1 = readable: data, end of stream or error
   for a connection, a waiting client for a listener). Returns the number of
   ready ids, 0 when the time ran out, or an error code. */
enum { INK_MAX_POLL = INK_MAX_CONN + INK_MAX_LISTEN };
static int64_t ink_net_poll(int64_t ptr, int64_t n, int64_t timeout_ms) {
#if defined(_WIN32)
  WSAPOLLFD fds[INK_MAX_POLL];
#else
  struct pollfd fds[INK_MAX_POLL];
#endif
  int count, ready = 0;
  if (n < 0 || n > INK_MAX_POLL || timeout_ms < 1 || !ink_net_range(ptr, n * 9)) return -7;
  if (timeout_ms > INK_NET_MAX_WAIT) timeout_ms = INK_NET_MAX_WAIT;
  if (n == 0) { /* nothing to watch: just wait */
    fflush(stdout);
#if defined(_WIN32)
    Sleep((DWORD)timeout_ms);
#else
    { struct timespec nap; nap.tv_sec = (time_t)(timeout_ms / 1000); nap.tv_nsec = (long)(timeout_ms % 1000) * 1000000; nanosleep(&nap, NULL); }
#endif
    return 0;
  }
  for (int64_t i = 0; i < n; i++) {
    uint64_t v = 0;
    int slot;
    int64_t id;
    for (int b = 7; b >= 0; b--) v = v << 8 | ink_mem[ptr + i * 8 + b];
    id = (int64_t)v;
    memset(&fds[i], 0, sizeof fds[i]);
    if (id >= 0 && (id & INK_LISTEN_TAG)) {
      slot = ink_listen_slot(id);
      if (slot < 0) return -5;
      fds[i].fd = ink_listeners[slot];
    } else {
      slot = ink_net_slot(id);
      if (slot < 0) return -5;
      fds[i].fd = ink_conns[slot];
    }
    fds[i].events = POLLIN;
  }
  fflush(stdout);
#if defined(_WIN32)
  count = WSAPoll(fds, (ULONG)n, (INT)timeout_ms);
#else
  {
    int64_t start = ink_net_now(), left = timeout_ms;
    do { count = poll(fds, (nfds_t)n, (int)left); left = timeout_ms - (ink_net_now() - start); } while (count < 0 && errno == EINTR && left > 0);
    if (count < 0 && errno == EINTR) count = 0;
  }
#endif
  if (count < 0) return -3;
  for (int64_t i = 0; i < n; i++) {
    int r = (fds[i].revents & (POLLIN | POLLHUP | POLLERR)) != 0;
    ink_mem[ptr + n * 8 + i] = (uint8_t)r;
    ready += r;
  }
  return ready;
}
#endif
#ifdef INK_USE_THREAD
/* ---- threads and channels ----
   A value crosses from one thread to another as a copy: ink_copy_out writes the
   objects it reaches into one malloc'd block (references become indexes), and
   ink_copy_in rebuilds them in the heap of the receiving thread. Static objects
   (string literals, ...) are immutable and marked, so they are shared, not copied. */
typedef struct { Obj** objs; size_t n, cap; Obj** keys; uint32_t* idx; size_t tcap; } ink_cp_t;
static size_t ink_cp_hash(const Obj* o, size_t cap) { uint64_t h = (uint64_t)(uintptr_t)o * 0x9E3779B97F4A7C15ull; return (size_t)(h >> 20) & (cap - 1); }
static int ink_cp_grow(ink_cp_t* c) {
  size_t cap = c->tcap ? c->tcap * 2 : 256;
  Obj** keys = (Obj**)calloc(cap, sizeof(Obj*));
  uint32_t* idx = (uint32_t*)calloc(cap, sizeof(uint32_t));
  if (!keys || !idx) { free(keys); free(idx); return 0; }
  for (size_t i = 0; i < c->tcap; i++) if (c->keys[i]) {
    size_t h = ink_cp_hash(c->keys[i], cap);
    while (keys[h]) h = (h + 1) & (cap - 1);
    keys[h] = c->keys[i]; idx[h] = c->idx[i];
  }
  free(c->keys); free(c->idx);
  c->keys = keys; c->idx = idx; c->tcap = cap;
  return 1;
}
/* The encoded reference to o: 0 for none, a static object's address + 1, or (index + 1) * 2. */
static uint64_t ink_cp_ref(ink_cp_t* c, Obj* o) {
  if (!o) return 0;
  if (o->mark) return (uint64_t)(uintptr_t)o + 1;
  if ((c->n + 1) * 2 > c->tcap && !ink_cp_grow(c)) ink_trap(11, 0);
  size_t h = ink_cp_hash(o, c->tcap);
  while (c->keys[h]) {
    if (c->keys[h] == o) return ((uint64_t)c->idx[h] + 1) * 2;
    h = (h + 1) & (c->tcap - 1);
  }
  if (c->n >= 0xfffffff0u) ink_trap(11, 0);
  if (c->n == c->cap) {
    c->cap = c->cap ? c->cap * 2 : 64;
    c->objs = (Obj**)realloc(c->objs, c->cap * sizeof(Obj*));
    if (!c->objs) ink_trap(11, 0);
  }
  c->keys[h] = o; c->idx[h] = (uint32_t)c->n;
  c->objs[c->n++] = o;
  return ((uint64_t)c->n) * 2;
}
static int ink_is_ref_slot(const Obj* o, uint32_t i) { return o->kind == 1 || (o->kind == 0 && o->map && o->map[i]); }
static size_t ink_cp_payload(const Obj* o) { return o->kind == 2 ? ((size_t)o->n + 7) / 8 * 8 : (size_t)o->n * 8; }
/* Layout: count, root, then per object: kind | n << 8, map, payload. */
static uint64_t* ink_copy_out(Obj* root) {
  ink_cp_t c; memset(&c, 0, sizeof c);
  uint64_t r = ink_cp_ref(&c, root);
  for (size_t k = 0; k < c.n; k++) {
    Obj* o = c.objs[k];
    if (o->kind == 1 || (o->kind == 0 && o->map)) for (uint32_t i = 0; i < o->n; i++) if (ink_is_ref_slot(o, i)) ink_cp_ref(&c, o->s[i].p);
  }
  size_t words = 2;
  for (size_t k = 0; k < c.n; k++) words += 2 + ink_cp_payload(c.objs[k]) / 8;
  uint64_t* b = (uint64_t*)malloc(words * 8);
  if (!b) ink_trap(11, 0);
  b[0] = c.n; b[1] = r;
  size_t w = 2;
  for (size_t k = 0; k < c.n; k++) {
    Obj* o = c.objs[k];
    b[w++] = (uint64_t)o->kind | (uint64_t)o->n << 8;
    b[w++] = (uint64_t)(uintptr_t)o->map;
    if (o->kind == 2) { size_t p = ink_cp_payload(o); memset(b + w, 0, p); memcpy(b + w, o->s, o->n); w += p / 8; }
    else for (uint32_t i = 0; i < o->n; i++) {
      if (ink_is_ref_slot(o, i)) b[w++] = ink_cp_ref(&c, o->s[i].p);
      else memcpy(b + w++, &o->s[i], 8);
    }
  }
  free(c.objs); free(c.keys); free(c.idx);
  return b;
}
static Obj* ink_cp_get(Obj** tab, uint64_t r) {
  if (r == 0) return NULL;
  if (r & 1) return (Obj*)(uintptr_t)(r - 1);
  return tab[r / 2 - 1];
}
static Obj* ink_copy_in(const uint64_t* b) {
  size_t n = (size_t)b[0], w = 2;
  Obj** tab = (Obj**)malloc((n ? n : 1) * sizeof(Obj*));
  if (!tab) ink_trap(11, 0);
  ink_gc_off++;
  for (size_t k = 0; k < n; k++) {
    uint8_t kind = (uint8_t)(b[w] & 0xff); uint32_t cnt = (uint32_t)(b[w] >> 8);
    Obj* o = ink_alloc(kind, cnt, (const uint8_t*)(uintptr_t)b[w + 1]);
    tab[k] = o;
    w += 2 + ink_cp_payload(o) / 8;
  }
  w = 2;
  for (size_t k = 0; k < n; k++) {
    Obj* o = tab[k];
    w += 2;
    if (o->kind == 2) { memcpy(o->s, b + w, o->n); w += ink_cp_payload(o) / 8; }
    else for (uint32_t i = 0; i < o->n; i++) {
      if (ink_is_ref_slot(o, i)) o->s[i].p = ink_cp_get(tab, b[w++]);
      else memcpy(&o->s[i], b + w++, 8);
    }
  }
  Obj* root = ink_cp_get(tab, b[1]);
  ink_gc_off--;
  free(tab);
  return root;
}
/* Gives back the whole heap of a thread that ends. */
static void ink_heap_free(void) {
  for (Obj* o = ink_all; o;) { Obj* next = o->next; size_t size = ink_size(o); if (size > INK_SMALL_MAX) free(o); o = next; }
  while (ink_chunks) { char* prev = *(char**)ink_chunks; free(ink_chunks); ink_chunks = prev; }
  free(ink_ms);
  ink_all = NULL; ink_ms = NULL; ink_msn = ink_mscap = 0; ink_chunk = NULL; ink_chunk_left = 0;
  memset(ink_free_list, 0, sizeof ink_free_list);
}

#ifndef INK_MAX_THREAD
#define INK_MAX_THREAD 256
#endif
#ifndef INK_MAX_CHAN
#define INK_MAX_CHAN 4096
#endif
#if defined(_WIN32)
typedef CONDITION_VARIABLE ink_cond_t;
#define INK_COND_INIT(c) InitializeConditionVariable(c)
#define INK_COND_WAKE(c) WakeAllConditionVariable(c)
#else
typedef pthread_cond_t ink_cond_t;
#define INK_COND_INIT(c) pthread_cond_init(c, NULL)
#define INK_COND_WAKE(c) pthread_cond_broadcast(c)
#endif
/* Waits on c (the lock held) until woken or ms milliseconds pass (ms < 0: no limit); 0 when the time is up. */
static int ink_cond_wait(ink_cond_t* c, int64_t ms) {
#if defined(_WIN32)
  if (!SleepConditionVariableSRW(c, &ink_res_mu, ms < 0 ? INFINITE : (DWORD)(ms > 0x7ffffff0 ? 0x7ffffff0 : ms), 0)) return GetLastError() != ERROR_TIMEOUT;
  return 1;
#else
  if (ms < 0) { pthread_cond_wait(c, &ink_res_mu); return 1; }
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  ts.tv_sec += (time_t)(ms / 1000);
  ts.tv_nsec += (long)(ms % 1000) * 1000000L;
  if (ts.tv_nsec >= 1000000000L) { ts.tv_sec += 1; ts.tv_nsec -= 1000000000L; }
  return pthread_cond_timedwait(c, &ink_res_mu, &ts) != ETIMEDOUT;
#endif
}
static int64_t ink_now_ms(void) {
#if defined(_WIN32)
  return (int64_t)GetTickCount64();
#else
  struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}

typedef struct {
  int used, done, running;
  uint32_t gen;
  uint64_t* start;
#if defined(_WIN32)
  HANDLE h;
#else
  pthread_t h;
#endif
} ink_thr_t;
static ink_thr_t ink_thr[INK_MAX_THREAD];
static INK_TLS int ink_thr_self = -1; /* the slot of the running thread (-1: main) */
static int ink_thr_slot(int64_t id) {
  int s = (int)(id & 0xffff);
  if (id < 0 || s >= INK_MAX_THREAD || !ink_thr[s].used || ink_thr[s].gen != (uint32_t)(id >> 16)) return -1;
  return s;
}
static void ink_thr_body(ink_thr_t* t) {
  char base;
  ink_stack_base = &base;
  ink_thr_self = (int)(t - ink_thr);
  Obj* clo = ink_copy_in(t->start);
  free(t->start);
  t->start = NULL;
  {
    Obj* roots[1]; Frame fr;
    roots[0] = clo; fr.prev = ink_top; fr.r = roots; fr.n = 1; ink_top = &fr;
    ((void (*)(Obj*))(intptr_t)clo->s[0].i)(clo);
    ink_top = fr.prev;
  }
  fflush(stdout);
  ink_heap_free();
  INK_RES_LOCK();
  t->done = 1;
  INK_RES_UNLOCK();
}
#if defined(_WIN32)
static DWORD WINAPI ink_thr_main(LPVOID p) { ink_thr_body((ink_thr_t*)p); return 0; }
#else
static void* ink_thr_main(void* p) { ink_thr_body((ink_thr_t*)p); return NULL; }
#endif
/* Starts a thread running the closure clo (a copy of it); its id, or -1 when
   INK_MAX_THREAD threads have not been waited for, -2 if the system refuses. */
static int64_t ink_thread_start(Obj* clo) {
  uint64_t* start = ink_copy_out(clo);
  int s = -1;
  INK_RES_LOCK();
  for (int i = 0; i < INK_MAX_THREAD; i++) if (!ink_thr[i].used) { s = i; break; }
  if (s < 0) { INK_RES_UNLOCK(); free(start); return -1; }
  ink_thr_t* t = &ink_thr[s];
  t->used = 1; t->done = 0; t->gen = (t->gen + 1) & 0x7fffff; t->start = start;
  int64_t id = (int64_t)s | (int64_t)t->gen << 16;
#if defined(_WIN32)
  t->h = CreateThread(NULL, (SIZE_T)2 << 20, ink_thr_main, t, STACK_SIZE_PARAM_IS_A_RESERVATION, NULL);
  int ok = t->h != NULL;
#else
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, (size_t)2 << 20);
  int ok = pthread_create(&t->h, &attr, ink_thr_main, t) == 0;
  pthread_attr_destroy(&attr);
#endif
  if (!ok) { t->used = 0; t->start = NULL; INK_RES_UNLOCK(); free(start); return -2; }
  INK_RES_UNLOCK();
  return id;
}
/* Waits until the thread ends and forgets it: 0, -1 for an unknown id (or one already waited for),
   -2 when a thread would wait for itself. */
static int64_t ink_thread_wait(int64_t id) {
  INK_RES_LOCK();
  int s = ink_thr_slot(id);
  if (s >= 0 && s == ink_thr_self) { INK_RES_UNLOCK(); return -2; }
  if (s < 0 || ink_thr[s].running) { INK_RES_UNLOCK(); return -1; }
  ink_thr[s].running = 1; /* another wait for the same id fails */
  INK_RES_UNLOCK();
#if defined(_WIN32)
  WaitForSingleObject(ink_thr[s].h, INFINITE);
  CloseHandle(ink_thr[s].h);
#else
  pthread_join(ink_thr[s].h, NULL);
#endif
  INK_RES_LOCK();
  ink_thr[s].used = 0; ink_thr[s].running = 0;
  INK_RES_UNLOCK();
  return 0;
}
/* 1 if the thread has ended, 0 if it runs, -1 for an unknown id. */
static int64_t ink_thread_done(int64_t id) {
  INK_RES_LOCK();
  int s = ink_thr_slot(id);
  int64_t r = s < 0 ? -1 : ink_thr[s].done;
  INK_RES_UNLOCK();
  return r;
}

typedef struct ink_msg { struct ink_msg* next; uint64_t* value; } ink_msg;
typedef struct { int used, closed, waiting; uint32_t gen; ink_msg* head; ink_msg* tail; int64_t count; ink_cond_t cv; int cv_ready; } ink_chan_t;
static ink_chan_t ink_chans[INK_MAX_CHAN];
/* woken by every send and close: ink_chan_recv_any waits on it */
#if defined(_WIN32)
static CONDITION_VARIABLE ink_any_cv = CONDITION_VARIABLE_INIT;
#else
static pthread_cond_t ink_any_cv = PTHREAD_COND_INITIALIZER;
#endif
static INK_TLS uint32_t ink_any_turn; /* where the next search starts, so that no channel starves */
static int ink_chan_slot(int64_t id) {
  int s = (int)(id & 0xffff);
  if (id < 0 || s >= INK_MAX_CHAN || !ink_chans[s].used || ink_chans[s].gen != (uint32_t)(id >> 16)) return -1;
  return s;
}
/* A channel that is closed, empty and not waited on is forgotten (its id stops working). */
static void ink_chan_drop(int s) {
  ink_chan_t* c = &ink_chans[s];
  if (c->closed && !c->head && c->waiting == 0) c->used = 0;
}
static int64_t ink_chan_new(void) {
  INK_RES_LOCK();
  int s = -1;
  for (int i = 0; i < INK_MAX_CHAN; i++) if (!ink_chans[i].used) { s = i; break; }
  if (s < 0) { INK_RES_UNLOCK(); return -1; }
  ink_chan_t* c = &ink_chans[s];
  if (!c->cv_ready) { INK_COND_INIT(&c->cv); c->cv_ready = 1; }
  c->used = 1; c->closed = 0; c->waiting = 0; c->head = c->tail = NULL; c->count = 0;
  c->gen = (c->gen + 1) & 0x7fffffff;
  int64_t id = (int64_t)s | (int64_t)c->gen << 16;
  INK_RES_UNLOCK();
  return id;
}
/* Sends a copy of cell: 0, or 1 when the channel is closed (or unknown). */
static int64_t ink_chan_send(int64_t id, Obj* cell) {
  uint64_t* v = ink_copy_out(cell);
  ink_msg* m = (ink_msg*)malloc(sizeof(ink_msg));
  if (!m) ink_trap(11, 0);
  m->next = NULL; m->value = v;
  INK_RES_LOCK();
  int s = ink_chan_slot(id);
  if (s < 0 || ink_chans[s].closed) { INK_RES_UNLOCK(); free(v); free(m); return 1; }
  ink_chan_t* c = &ink_chans[s];
  if (c->tail) c->tail->next = m; else c->head = m;
  c->tail = m;
  c->count++;
  INK_COND_WAKE(&c->cv);
  INK_COND_WAKE(&ink_any_cv);
  INK_RES_UNLOCK();
  return 0;
}
/* Takes the oldest value, waiting up to ms milliseconds (ms < 0: no limit). 0: its copy is
   now in slot 0 of holder; 1: the channel is closed and empty (or unknown); 2: time is up. */
static int64_t ink_chan_recv(int64_t id, int64_t ms, Obj* holder) {
  if (ms > ((int64_t)1 << 40)) ms = -1; /* more than 34 years: no limit (and no overflow) */
  int64_t deadline = ms >= 0 ? ink_now_ms() + ms : 0;
  INK_RES_LOCK();
  int s = ink_chan_slot(id);
  if (s < 0) { INK_RES_UNLOCK(); return 1; }
  ink_chan_t* c = &ink_chans[s];
  uint32_t gen = c->gen;
  while (!c->head) {
    if (c->closed) { ink_chan_drop(s); INK_RES_UNLOCK(); return 1; }
    int64_t left = -1;
    if (ms >= 0) { left = deadline - ink_now_ms(); if (left <= 0) { INK_RES_UNLOCK(); return 2; } }
    c->waiting++;
    ink_cond_wait(&c->cv, left);
    c->waiting--;
    if (!c->used || c->gen != gen) { INK_RES_UNLOCK(); return 1; }
  }
  ink_msg* m = c->head;
  c->head = m->next;
  if (!c->head) c->tail = NULL;
  c->count--;
  ink_chan_drop(s);
  INK_RES_UNLOCK();
  Obj* v = ink_copy_in(m->value);
  free(m->value); free(m);
  holder->s[0].p = v;
  return 0;
}
/* Takes the oldest value of whichever of the n channels (ids as int64 at scratch ptr) has one,
   waiting up to ms milliseconds (ms < 0: no limit). The index of that channel (its value is
   in slot 0 of holder); -1 when the time is up; -2 when every channel is closed and empty. */
static int64_t ink_chan_recv_any(int64_t ptr, int64_t n, int64_t ms, Obj* holder) {
  int64_t ids[256];
  if (n < 1 || n > 256 || ptr < 0 || ptr + 8 * n > 65536) return -2;
  for (int64_t i = 0; i < n; i++) ids[i] = ink_ld64(ptr + 8 * i);
  if (ms > ((int64_t)1 << 40)) ms = -1;
  int64_t deadline = ms >= 0 ? ink_now_ms() + ms : 0;
  INK_RES_LOCK();
  for (;;) {
    int open = 0;
    uint32_t start = ink_any_turn++ % (uint32_t)n;
    for (int64_t k = 0; k < n; k++) {
      int64_t i = (start + k) % n;
      int s = ink_chan_slot(ids[i]);
      if (s < 0) continue;
      ink_chan_t* c = &ink_chans[s];
      if (c->head) {
        ink_msg* m = c->head;
        c->head = m->next;
        if (!c->head) c->tail = NULL;
        c->count--;
        ink_chan_drop(s);
        INK_RES_UNLOCK();
        Obj* v = ink_copy_in(m->value);
        free(m->value); free(m);
        holder->s[0].p = v;
        return i;
      }
      if (!c->closed) open++;
    }
    if (!open) { INK_RES_UNLOCK(); return -2; }
    int64_t left = -1;
    if (ms >= 0) { left = deadline - ink_now_ms(); if (left <= 0) { INK_RES_UNLOCK(); return -1; } }
    ink_cond_wait(&ink_any_cv, left);
  }
}
/* Closes the channel: values already sent can still be taken; then receivers get none. */
static int64_t ink_chan_close(int64_t id) {
  INK_RES_LOCK();
  int s = ink_chan_slot(id);
  if (s >= 0 && !ink_chans[s].closed) {
    ink_chans[s].closed = 1;
    INK_COND_WAKE(&ink_chans[s].cv);
    INK_COND_WAKE(&ink_any_cv);
    ink_chan_drop(s);
  }
  INK_RES_UNLOCK();
  return 0;
}
/* The number of values waiting in the channel (0 for an unknown one). */
static int64_t ink_chan_len(int64_t id) {
  INK_RES_LOCK();
  int s = ink_chan_slot(id);
  int64_t n = s < 0 ? 0 : ink_chans[s].count;
  INK_RES_UNLOCK();
  return n;
}
#endif
