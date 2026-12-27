// Fixed loopback exchanges. The caller selects the protocol at build time.
#include <arpa/inet.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "wire.h"

static pthread_barrier_t start;
struct worker {
    int port, requests;
    long *elapsed;
};

static long now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000000000L + t.tv_nsec;
}

static int dial(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    struct sockaddr_in addr = {.sin_family=AF_INET, .sin_port=htons(port),
                               .sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    if (fd < 0 || setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one)
        || connect(fd, (void *)&addr, sizeof addr)) {
        perror("connect");
        exit(2);
    }
    return fd;
}

static void *run(void *arg) {
    struct worker *w = arg;
    char buf[sizeof reply];
    int fd = keep ? dial(w->port) : -1;
    pthread_barrier_wait(&start);
    for (int i = 0; i < w->requests; ++i) {
        long t = now();
        if (!keep) fd = dial(w->port);
        if (send(fd, request, sizeof request - 1, MSG_NOSIGNAL) != sizeof request - 1
            || recv(fd, buf, sizeof reply - 1, MSG_WAITALL) != sizeof reply - 1
            || memcmp(buf, reply, sizeof reply - 1)
            || (!keep && recv(fd, buf, 1, 0) != 0)) {
            fprintf(stderr, "invalid exchange on %d\n", w->port);
            exit(3);
        }
        if (!keep) close(fd);
        w->elapsed[i] = now() - t;
    }
    if (keep) close(fd);
    return NULL;
}

static int cmp(const void *a, const void *b) {
    long x = *(const long *)a, y = *(const long *)b;
    return (x > y) - (x < y);
}

int main(int argc, char **argv) {
    if (argc < 4) return 1;
    int count = atoi(argv[1]), clients = atoi(argv[2]);
    if (clients < 1 || clients > 128 || count < clients || count % clients) return 1;
    long *elapsed = calloc(count, sizeof(long));
    struct worker workers[128];
    pthread_t ids[128];
    pthread_barrier_init(&start, NULL, clients + 1);
    for (int i = 0; i < clients; ++i) {
        workers[i] = (struct worker){atoi(argv[3 + i % (argc - 3)]), count / clients,
                                     elapsed + i * (count / clients)};
        if (pthread_create(&ids[i], NULL, run, &workers[i])) return 1;
    }
    long t = now();
    pthread_barrier_wait(&start);
    for (int i = 0; i < clients; ++i) pthread_join(ids[i], NULL);
    long duration = now() - t;
    qsort(elapsed, count, sizeof(long), cmp);
    printf("%.2f %.2f\n", count * 1e9 / duration, elapsed[count * 99 / 100] / 1000.);
    free(elapsed);
}
