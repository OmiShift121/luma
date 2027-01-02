// tests/libc_ext/echo.c - "echo serve PORT": C epoll echo server, the same
// design as echo_server.lm. "echo load PORT CONNS SECONDS": load generator;
// checks every reply and prints requests per second and latency.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/tcp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
static double now(void) { struct timespec t; clock_gettime(1, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static int cmpd(const void *a, const void *b) { float x = *(float *)a, y = *(float *)b; return (x > y) - (x < y); }
int main(int c, char **v) { if (c < 3) return 2; int one = 1; struct sockaddr_in a = {AF_INET, htons(atoi(v[2])), {htonl(0x7f000001)}, {0}}; static struct epoll_event ev[1024]; int ep = epoll_create1(0);
  if (!strcmp(v[1], "serve")) { int l = socket(2, SOCK_STREAM | SOCK_NONBLOCK, 0); setsockopt(l, 1, 2, &one, 4); if (bind(l, (void *)&a, 16) || listen(l, 1024)) return 1; struct epoll_event e = {EPOLLIN, {.u64 = l}}; epoll_ctl(ep, 1, l, &e); static char b[65536]; puts("ready"); fflush(stdout);
    for (;;) { int n = epoll_wait(ep, ev, 256, -1); for (int i = 0; i < n; i++) { int fd = ev[i].data.u64; if (fd == l) { int k; while ((k = accept4(l, 0, 0, SOCK_NONBLOCK)) >= 0) { setsockopt(k, 6, 1, &one, 4); struct epoll_event q = {EPOLLIN, {.u64 = k}}; epoll_ctl(ep, 1, k, &q); } }
        else { ssize_t r = recv(fd, b, 65536, 0); if (r <= 0) { if (!r || errno != EAGAIN) close(fd); } else { if (r >= 4 && !memcmp(b, "QUIT", 4)) return 0; for (ssize_t at = 0; at < r;) { ssize_t w = send(fd, b + at, r - at, MSG_NOSIGNAL); if (w > 0) at += w; else if (errno != EAGAIN) break; } } } } } }
  int n = atoi(v[3]); double secs = atof(v[4]), end; int *fd = calloc(n, 4); double *t = calloc(n, 8); static float lat[20000000]; long done = 0, wrong = 0; char m[64], b[256];
  for (int i = 0; i < n; i++) { fd[i] = socket(2, SOCK_STREAM, 0); if (connect(fd[i], (void *)&a, 16)) { perror("connect"); return 1; } setsockopt(fd[i], 6, 1, &one, 4); struct epoll_event e = {EPOLLIN, {.u64 = i}}; epoll_ctl(ep, 1, fd[i], &e); }
  memset(m, 'm', 64); end = now() + secs; double t0 = now(); for (int i = 0; i < n; i++) { t[i] = now(); m[63] = i; if (send(fd[i], m, 64, 0) != 64) return 1; }
  while (now() < end) { int k = epoll_wait(ep, ev, 1024, 1000); for (int j = 0; j < k; j++) { int i = ev[j].data.u64; ssize_t r = recv(fd[i], b, 256, 0); if (r != 64 || b[0] != 'm' || b[63] != (char)i) { wrong++; if (r <= 0) return 1; } double x = now(); if (done < 20000000) lat[done] = (x - t[i]) * 1e6; done++; t[i] = x; m[63] = i; if (send(fd[i], m, 64, 0) != 64) return 1; } }
  double el = now() - t0; qsort(lat, done, 4, cmpd); printf("%d connections: %.0f requests/s, p50 %.0f us, p99 %.0f us, %ld wrong\n", n, done / el, lat[done / 2], lat[(long)(done * .99)], wrong); if (c > 5) send(fd[0], "QUIT", 4, 0); return wrong != 0; }
