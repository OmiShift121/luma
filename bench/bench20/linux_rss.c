// Run the benchmark from a small parent. A direct fork from Python can
// charge the child for the interpreter's resident pages before exec.
#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return 1e3 * t.tv_sec + 1e-6 * t.tv_nsec;
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    double start = now_ms();
    pid_t child = fork();
    if (child < 0) return 3;
    if (child == 0) {
        execvp(argv[1], argv + 1);
        perror(argv[1]);
        _exit(127);
    }
    int status;
    struct rusage usage;
    while (wait4(child, &status, 0, &usage) < 0) {
        if (errno != EINTR) return 4;
    }
    if (!WIFEXITED(status)) return 128 + WTERMSIG(status);
    if (WEXITSTATUS(status)) return WEXITSTATUS(status);
    fprintf(stderr, "\nLUMA_STATS %.6f %ld\n", now_ms() - start, usage.ru_maxrss);
    return 0;
}
