// Shared transport for the closed-loop benchmark. One request in flight
// per connection, local peers only. The handler parses each complete frame.
#include <arpa/inet.h>
#include <errno.h>
#include <inttypes.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

enum { ROWS = 8192, MAX_CLIENTS = 8, HEADER = 128, BODY = 256 };
static int64_t catalog[ROWS * 2];

extern int64_t service(const uint8_t *req, size_t size, const int64_t *data,
                       size_t count, uint8_t *out, size_t capacity);

static void require(int ok, const char *what) {
    if (!ok) {
        fprintf(stderr, "service transport failed during %s\n", what);
        exit(1);
    }
}

static uint64_t cpu_ns(void) {
    struct timespec t;
    require(!clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t), "process clock");
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

static long peak_rss(void) {
    FILE *f = fopen("/proc/self/status", "r");
    require(f != NULL, "reading process status");
    char line[256];
    long kib = 0;
    while (fgets(line, sizeof(line), f)) {
        if (sscanf(line, "VmHWM: %ld kB", &kib) == 1) break;
    }
    fclose(f);
    require(kib > 0, "reading peak RSS");
    return kib;
}

static void respond(int fd, const uint8_t *req, size_t len) {
    uint8_t frame[HEADER + BODY];
    uint8_t *body = frame + HEADER;
    int64_t size = service(req, len, catalog, ROWS * 2, body, BODY);
    const char *status = "200 OK";
    if (size == -400 || size == -404) {
        status = size == -400 ? "400 Bad Request" : "404 Not Found";
        const char *error = size == -400 ? "{\"error\":\"bad request\"}\n"
                                         : "{\"error\":\"unknown sku\"}\n";
        size = strlen(error);
        memcpy(body, error, size);
    }
    require(size > 0 && size <= BODY, "handler response size");
    // Write backwards into reserved header space to avoid copying the body.
    uint8_t *start = body - 4;
    memcpy(start, "\r\n\r\n", 4);
    int64_t n = size;
    do {
        *--start = '0' + n % 10;
        n /= 10;
    } while (n);
    const char fields[] = "\r\nContent-Type: application/json\r\nConnection: keep-alive\r\nContent-Length: ";
    start -= sizeof(fields) - 1;
    memcpy(start, fields, sizeof(fields) - 1);
    start -= strlen(status);
    memcpy(start, status, strlen(status));
    start -= 9;
    memcpy(start, "HTTP/1.1 ", 9);
    while (start < body + size) {
        ssize_t sent = send(fd, start, body + size - start, MSG_NOSIGNAL);
        if (sent < 0 && errno == EINTR) continue;
        require(sent > 0, "response send");
        start += sent;
    }
}

int main(int argc, char **argv) {
    require(argc == 5, "expected CATALOG CLIENTS WARMUP_EACH REQUESTS_EACH");
    int peers = atoi(argv[2]), warm = atoi(argv[3]), timed = atoi(argv[4]);
    require(peers >= 1 && peers <= MAX_CLIENTS && warm >= 0 && warm <= 1000000 &&
            timed > 0 && timed <= 1000000, "request counts");
    FILE *file = fopen(argv[1], "rb");
    require(file && fread(catalog, sizeof(catalog), 1, file) == 1 && fgetc(file) == EOF,
            "loading catalog");
    fclose(file);
    for (size_t i = 0; i < ROWS * 2; ++i) {
        require(catalog[i] >= 0 && catalog[i] <= 999999, "catalog values");
    }

    int listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t addrlen = sizeof(addr);
    require(!bind(listener, (struct sockaddr *)&addr, sizeof(addr)) &&
            !listen(listener, peers) &&
            !getsockname(listener, (struct sockaddr *)&addr, &addrlen), "loopback listener");
    printf("%u\n", (unsigned)ntohs(addr.sin_port));
    fflush(stdout);
    struct pollfd sockets[MAX_CLIENTS];
    for (int i = 0; i < peers; ++i) {
        int fd = accept(listener, NULL, NULL);
        int one = 1;
        require(fd >= 0 && !setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one)), "accept");
        sockets[i] = (struct pollfd){.fd = fd, .events = POLLIN};
    }
    close(listener);

    uint8_t data[MAX_CLIENTS][1024];
    size_t size[MAX_CLIENTS] = {0};
    int done[MAX_CLIENTS] = {0};
    int total = 0, active = peers;
    uint64_t start = cpu_ns(), elapsed = 0;
    while (active) {
        int events = poll(sockets, peers, 10000);
        if (events < 0 && errno == EINTR) continue;
        require(events > 0, "waiting for client");
        for (int i = 0; i < peers; ++i) {
            if (!sockets[i].revents) continue;
            int fd = sockets[i].fd;
            ssize_t n = recv(fd, data[i] + size[i], sizeof(data[i]) - size[i], 0);
            if (n < 0 && errno == EINTR) continue;
            require(n >= 0, "request receive");
            if (!n) {
                require(!size[i] && done[i] == warm + timed, "client EOF");
                close(fd);
                sockets[i].fd = -1;
                --active;
                continue;
            }
            size[i] += n;
            if (size[i] < 4 || memcmp(data[i] + size[i] - 4, "\r\n\r\n", 4)) {
                require(size[i] < sizeof(data[i]), "request limit");
                continue;
            }
            require(done[i] < warm + timed, "request count");
            respond(fd, data[i], size[i]);
            size[i] = 0;
            ++done[i];
            ++total;
            if (total == warm * peers) start = cpu_ns();
            if (total == (warm + timed) * peers) elapsed = cpu_ns() - start;
        }
    }
    printf("%d %" PRIu64 " %ld\n", total, elapsed, peak_rss());
}
