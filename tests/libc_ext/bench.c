// tests/libc_ext/bench.c - builtins against glibc and OpenSSL. Best of 12.
#define _GNU_SOURCE
#include <openssl/evp.h>
#include <openssl/sha.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
typedef void *(*cpy)(void *, const void *, size_t); typedef int (*cmp)(const void *, const void *, size_t); typedef size_t (*len)(const char *);
typedef void *(*cal)(size_t, size_t); typedef void (*fre)(void *); typedef unsigned char *(*sha)(const unsigned char *, size_t, unsigned char *);
typedef int (*enc)(unsigned char *, const unsigned char *, int); typedef int (*clk)(clockid_t, struct timespec *);
extern char lc_memcpy[], lc_memmove[], lc_memcmp[], lc_strlen[], lc_calloc[], lc_free[], lc_SHA1[], lc_EVP_EncodeBlock[], lc_clock_gettime[]; extern uint64_t lcb_stack0;
static double now(void) { struct timespec t; clock_gettime(1, &t); return t.tv_sec * 1e9 + t.tv_nsec; }
static volatile size_t sink; static unsigned char A[1 << 21], B[1 << 21];
// The two sides alternate, so a change in clock speed or core affects both.
#define ROW(name, n, mine, ref) do { double b_[2] = {1e99, 1e99}; for (int r_ = 0; r_ < 24; r_++) { double t_ = now(); if (r_ & 1) for (long i = 0; i < (n); i++) { ref; } else for (long i = 0; i < (n); i++) { mine; } \
  t_ = (now() - t_) / (n); if (t_ < b_[r_ & 1]) b_[r_ & 1] = t_; } row(name, b_[0], b_[1]); } while (0)
static void row(const char *n, double a, double b) { printf("%-28s %10.1f %10.1f %7.2fx\n", n, a, b, b / a); }
int main(int c, char **v) { (void)c; lcb_stack0 = (uint64_t)v - 8; memset(A, 'x', sizeof A); memset(B, 'x', sizeof B); char nm[64];
  printf("%-28s %10s %10s %8s\n", "ns per call", "Luma", "libc", "speedup");
  size_t s[] = {8, 32, 200, 1024, 16384, 1 << 20};
  for (int k = 0; k < 6; k++) { size_t z = s[k]; long n = z > 100000 ? 200 : z > 2000 ? 20000 : 1000000; cpy volatile f = (cpy)(void *)lc_memcpy, g = memcpy;
    sprintf(nm, "memcpy %zu", z); ROW(nm, n, f(B, A, z), g(B, A, z)); }
  for (int k = 2; k < 6; k++) { size_t z = s[k]; long n = z > 100000 ? 200 : z > 2000 ? 20000 : 1000000; cpy volatile f = (cpy)(void *)lc_memmove, g = memmove;
    sprintf(nm, "memmove overlap %zu", z); ROW(nm, n, f(A + 17, A, z), g(A + 17, A, z)); } memset(A, 'x', sizeof A); memset(B, 'x', sizeof B);
  for (int k = 0; k < 6; k++) { size_t z = s[k]; long n = z > 100000 ? 200 : z > 2000 ? 20000 : 1000000; cmp volatile f = (cmp)(void *)lc_memcmp, g = memcmp;
    sprintf(nm, "memcmp %zu", z); ROW(nm, n, sink += f(B, A, z), sink += g(B, A, z)); }
  for (int k = 0; k < 5; k++) { size_t z = s[k]; long n = z > 2000 ? 20000 : 1000000; len volatile f = (len)(void *)lc_strlen, g = strlen; A[z] = 0;
    sprintf(nm, "strlen %zu", z); ROW(nm, n, sink += f((char *)A), sink += g((char *)A)); A[z] = 'x'; }
  size_t q[] = {24, 200, 4000, 100000};
  for (int k = 0; k < 4; k++) { size_t z = q[k]; cal volatile f = (cal)(void *)lc_calloc, g = calloc; fre volatile ff = (fre)(void *)lc_free, gf = free;
    sprintf(nm, "calloc+free %zu", z); ROW(nm, 200000, void *p = f(1, z); ff(p), void *p = g(1, z); gf(p)); }
  { cal volatile f = (cal)(void *)lc_calloc, g = calloc; fre volatile ff = (fre)(void *)lc_free, gf = free;
    static void *pa[1024], *pb[1024]; unsigned xa = 1, xb = 1;

#define MIX(C, F, x, p) x = x * 1103515245 + 12345; int j = x >> 22; if (p[j]) { F(p[j]); p[j] = 0; } else p[j] = C(1, 16 + (x >> 8) % 3000)
    ROW("mixed calloc/free <3 KiB", 200000, MIX(f, ff, xa, pa), MIX(g, gf, xb, pb)); }
  unsigned char m[20]; for (int k = 1; k < 6; k++) { size_t z = s[k]; long n = z > 100000 ? 20 : z > 2000 ? 1000 : 50000; sha volatile f = (sha)(void *)lc_SHA1, g = SHA1; sprintf(nm, "SHA1 %zu", z); ROW(nm, n, f(A, z, m), g(A, z, m)); }
  for (int k = 1; k < 5; k++) { size_t z = s[k]; long n = z > 2000 ? 5000 : 100000; enc volatile f = (enc)(void *)lc_EVP_EncodeBlock, g = EVP_EncodeBlock; sprintf(nm, "EVP_EncodeBlock %zu", z); ROW(nm, n, f(B + 2048, A, z), g(B + 2048, A, z)); } // not 2 MiB apart: that aliases
  { clk volatile f = (clk)(void *)lc_clock_gettime, g = clock_gettime; struct timespec t; ROW("clock_gettime", 200000, f(1, &t), g(1, &t)); }
  return 0; }
