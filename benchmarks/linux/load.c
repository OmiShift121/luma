// load PORT CONNECTIONS SECONDS: one 64-byte request at a time on each connection.
// Checks every reply. Prints: requests/s, p50, p95, p99 in microseconds, wrong replies.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <netinet/tcp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <time.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static int order(const void *a, const void *b) { float x = *(float *)a, y = *(float *)b; return (x > y) - (x < y); }
int main(int c, char **v) {
  if (c < 4) return 2;
  int one = 1, n = atoi(v[2]), ep = epoll_create1(0), *fd = calloc(n, sizeof *fd); double *sent = calloc(n, sizeof *sent), secs = atof(v[3]), start, x = 0;
  enum { MAX = 20000000 }; static float us[MAX]; static struct epoll_event ev[1024]; long done = 0, wrong = 0; char m[64], b[256];
  struct sockaddr_in a = {AF_INET, htons(atoi(v[1])), {htonl(0x7f000001)}, {0}};
  for (int i = 0; i < n; i++) { fd[i] = socket(AF_INET, SOCK_STREAM, 0); if (connect(fd[i], (void *)&a, sizeof a)) { perror("connect"); return 1; }
    setsockopt(fd[i], IPPROTO_TCP, TCP_NODELAY, &one, sizeof one); struct epoll_event e = {EPOLLIN, {.u64 = i}}; epoll_ctl(ep, EPOLL_CTL_ADD, fd[i], &e); }
  memset(m, 'm', 64); start = now(); for (int i = 0; i < n; i++) { sent[i] = now(); m[63] = i; if (send(fd[i], m, 64, 0) != 64) return 1; }
  while (x < start + secs) { int k = epoll_wait(ep, ev, 1024, 1000); if (k <= 0) return 1;
    for (int j = 0; j < k; j++) { int i = ev[j].data.u64; ssize_t r = recv(fd[i], b, sizeof b, 0); x = now(); if (r != 64 || b[0] != 'm' || b[63] != (char)i) { wrong++; if (r <= 0) return 1; }
      if (done < MAX) us[done++] = (x - sent[i]) * 1e6; sent[i] = x; m[63] = i; if (send(fd[i], m, 64, 0) != 64) return 1; } }
  qsort(us, done, sizeof *us, order); printf("%.0f %.1f %.1f %.1f %ld\n", done / (x - start), us[done / 2], us[(long)(done * .95)], us[(long)(done * .99)], wrong); return wrong != 0;
}
