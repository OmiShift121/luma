// Start a program N times. For each run print: wall_ns user_us sys_us peak_rss_kb exit_code
#define _GNU_SOURCE
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
extern char **environ;
static long long now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000LL + t.tv_nsec; }
int main(int c, char **v) {
  if (c < 3) return 2;
  posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a);
  posix_spawn_file_actions_addopen(&a, 0, "/dev/null", O_RDONLY, 0); posix_spawn_file_actions_addopen(&a, 1, "/dev/null", O_WRONLY, 0);
  for (int i = atoi(v[1]); i-- > 0;) {
    pid_t p; int s; struct rusage u; long long t = now();
    if (posix_spawnp(&p, v[2], &a, 0, v + 2, environ)) { perror(v[2]); return 1; }
    wait4(p, &s, 0, &u); t = now() - t;
#ifdef __APPLE__
    u.ru_maxrss /= 1024;
#endif
    printf("%lld %ld %ld %ld %d\n", t, u.ru_utime.tv_sec * 1000000L + u.ru_utime.tv_usec, u.ru_stime.tv_sec * 1000000L + u.ru_stime.tv_usec,
           u.ru_maxrss, WIFEXITED(s) ? WEXITSTATUS(s) : 128 + WTERMSIG(s));
  }
}
