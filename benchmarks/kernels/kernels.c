// Kernels: see ../README.md. argv: kernel repetitions. Prints "checksum nanoseconds" per repetition.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#define SHA1 CC_SHA1
#else
#include <openssl/sha.h>
#endif
typedef int64_t i64;
static i64 now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000LL + t.tv_nsec; }
static i64 loop(void) { i64 x = 42, s = 0; for (int i = 0; i < 20000000; i++) { x = x * 16807 % 2147483647; if (x % 2 == 0) s += x % 7; else s ^= x / 8; } return s; }
static i64 tak(i64 x, i64 y, i64 z) { return y < x ? tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) : z; }
static i64 fib(i64 n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
#define N 1048576
static char *src, *dst;
static i64 mem(void) { i64 t = 0; for (int i = 0; i < 100; i++) { memcpy(dst, src, N); dst[N - 1 - i] = 1; t += (char *)memchr(dst, 1, N) - dst; t += memcmp(dst, src, N) == 0; } return t; }
static i64 churn(void) { static char *v[1024]; i64 t = 0; for (int i = 0; i < 1024; i++) { free(v[i]); v[i] = calloc(1, 1); }
  for (int i = 0; i < 1000000; i++) { char d[24], *p = d + 23; *p = 0; int n = i; do *--p = '0' + n % 10; while (n /= 10); size_t k = d + 23 - p; char *s = malloc(k + 5); memcpy(s, "key-", 4); memcpy(s + 4, p, k + 1); free(v[i % 1024]); v[i % 1024] = s; t += strlen(v[i * 7LL % 1024]); } return t; }
static const char A[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static i64 b64(void) { char *o = malloc(N / 3 * 4 + 8); size_t k = 0, i = 0; const unsigned char *s = (unsigned char *)src; for (; i + 2 < N; i += 3) { unsigned v = s[i] << 16 | s[i + 1] << 8 | s[i + 2]; o[k] = A[v >> 18]; o[k + 1] = A[v >> 12 & 63]; o[k + 2] = A[v >> 6 & 63]; o[k + 3] = A[v & 63]; k += 4; }
  if (i < N) { unsigned v = s[i] << 16 | (i + 1 < N ? s[i + 1] << 8 : 0); o[k++] = A[v >> 18]; o[k++] = A[v >> 12 & 63]; o[k++] = i + 1 < N ? A[v >> 6 & 63] : '='; o[k++] = '='; } i64 r = k + o[k / 2]; free(o); return r; }
int main(int c, char **v) { if (c < 3) return 2; src = malloc(N); dst = malloc(N); for (int i = 0; i < N; i++) src[i] = "0123456789abcdef"[i % 16];
  for (int r = atoi(v[2]); r-- > 0;) { char h[41]; i64 t = now(), x = 0; const char *k = v[1];
    if (!strcmp(k, "sha1")) { unsigned char m[20]; SHA1(src, N, m); t = now() - t; for (int i = 0; i < 20; i++) sprintf(h + 2 * i, "%02x", m[i]); printf("%s %lld\n", h, (long long)t); continue; }
    if (!strcmp(k, "loop")) x = loop(); else if (!strcmp(k, "tak")) x = tak(atoi("24"), 16, 8); else if (!strcmp(k, "fib")) x = fib(atoi("32")); else if (!strcmp(k, "mem")) x = mem(); else if (!strcmp(k, "churn")) x = churn(); else x = b64();
    t = now() - t; printf("%lld %lld\n", (long long)x, (long long)t); } }
