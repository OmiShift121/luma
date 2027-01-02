#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <malloc.h>
#include <netinet/tcp.h>
#include <openssl/evp.h>
#include <openssl/sha.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
typedef long long i64;
static i64 now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000LL + t.tv_nsec; }
static i64 rss(void) { char b[128] = {0}; FILE *f = fopen("/proc/self/statm", "r"); i64 a = 0, r = 0; if (fgets(b, 128, f)) sscanf(b, "%lld %lld", &a, &r); fclose(f); return r * 4; }
#define OPAQUE(p) __asm__ volatile("" : "+r"(p) : : "memory") // the compiler may not remove or hoist the call
static i64 run(const char *op, char *a, char *b, size_t n) {
  i64 loops = (1 << 26) / (n + 64), t = 0;
  if (!strcmp(op, "memcpy")) { for (i64 i = 0; i < loops; i++) { a[0] = i; OPAQUE(a); memcpy(b, a, n); OPAQUE(b); t += (unsigned char)b[0]; } }
  else if (!strcmp(op, "memmove")) { for (i64 i = 0; i < loops; i++) { a[0] = i; OPAQUE(a); memmove(a + 1, a, n); OPAQUE(a); t += (unsigned char)a[1]; } }
  else if (!strcmp(op, "memcmp")) { memcpy(b, a, n); b[n - 1] = 'y'; for (i64 i = 0; i < loops; i++) { OPAQUE(a); OPAQUE(b); t += memcmp(a, b, n) < 0; } }
  else if (!strcmp(op, "strlen")) { for (i64 i = 0; i < loops; i++) { OPAQUE(a); t += strlen(a); } }
  else if (!strcmp(op, "memmem")) { memcpy(a + n - 4, "abcd", 4); for (i64 i = 0; i < loops; i++) { OPAQUE(a); t += (char *)memmem(a, n, "abcd", 4) - a; } }
  else if (!strcmp(op, "sha1")) { unsigned char h[20]; SHA1((void *)a, n, h); for (int i = 0; i < 20; i++) t = t * 31 % 1000000007 + h[i]; }
  else if (!strcmp(op, "base64")) { t = EVP_EncodeBlock((void *)b, (void *)a, n); t += b[t / 2]; }
  else { static char *p[1024]; static i64 size[1024]; i64 x = 1; for (i64 i = 0; i < 200000; i++) { x = (x * 1103515245 + 12345) % 2147483648; i64 j = x / 65536 % 1024, s = 16 + x / 256 % 3000;
      if (!p[j]) { p[j] = calloc(1, s); p[j][0] = 1; size[j] = s; t += s; } else if (x / 4194304 % 4 == 0) { p[j] = realloc(p[j], size[j] + s); size[j] += s; t += p[j][0]; } else { free(p[j]); p[j] = 0; } }
    for (int j = 0; j < 1024; j++) { free(p[j]); p[j] = 0; } }
  return t;
}
static int serve(int port) {
  int one = 1, ep = epoll_create1(0), l = socket(2, SOCK_STREAM | SOCK_NONBLOCK, 0); struct sockaddr_in a = {AF_INET, htons(port), {htonl(0x7f000001)}, {0}}; static struct epoll_event ev[256]; static char b[65536];
  setsockopt(l, SOL_SOCKET, SO_REUSEADDR, &one, 4); if (bind(l, (void *)&a, 16) || listen(l, 1024)) return 1;
  struct epoll_event e = {EPOLLIN, {.u64 = l}}; epoll_ctl(ep, EPOLL_CTL_ADD, l, &e); puts("ready"); fflush(stdout);
  for (;;) { int n = epoll_wait(ep, ev, 256, -1); for (int i = 0; i < n; i++) { int fd = ev[i].data.u64;
      if (fd == l) { int k; while ((k = accept4(l, 0, 0, SOCK_NONBLOCK)) >= 0) { setsockopt(k, IPPROTO_TCP, TCP_NODELAY, &one, 4); struct epoll_event q = {EPOLLIN, {.u64 = k}}; epoll_ctl(ep, EPOLL_CTL_ADD, k, &q); } }
      else { ssize_t r = recv(fd, b, sizeof b, 0); if (r <= 0) { if (!r || errno != EAGAIN) close(fd); } else for (ssize_t at = 0; at < r;) { ssize_t w = send(fd, b + at, r - at, MSG_NOSIGNAL); if (w > 0) at += w; else if (errno != EAGAIN) break; } } } }
}
int main(int c, char **v) {
  if (c < 3) return 2;
  if (!strcmp(v[1], "serve")) return serve(atoi(v[2]));
  if (!strcmp(v[1], "rss")) { static char *p[32768]; for (int i = 0; i < 32768; i++) { p[i] = calloc(1, 2048); p[i][0] = 1; } i64 r = rss(); for (int i = 0; i < 32768; i++) free(p[i]); malloc_trim(0); printf("%lld %lld\n", r, rss()); return 0; }
  size_t n = atoll(v[2]); char *a = malloc(n + 65), *b = malloc(n * 4 / 3 + 65);
  for (int r = atoi(v[3]); r-- > 0;) { memset(a, 'x', n); a[n] = 0; memset(b, 'x', n); i64 t = now(), s = run(v[1], a, b, n); printf("%lld %lld\n", s, now() - t); }
}
