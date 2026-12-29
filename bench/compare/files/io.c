#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef unsigned char byte;

static size_t number(const char *s, size_t max) {
    char *end;
    errno = 0;
    uintmax_t n = strtoumax(s, &end, 10);
    if (*s < '0' || *s > '9' || errno || *end || !n || n > max) exit(EXIT_FAILURE);
    return n;
}

// A cache line boundary avoids the slow page offset of some malloc buffers.
static byte *buffer(size_t size) {
    void *data;
    if (posix_memalign(&data, 64, size + 1)) exit(EXIT_FAILURE);
    return data;
}

static void start(void) {
    char line[8];
    if (puts("ready") < 0 || fflush(stdout) ||
        !fgets(line, sizeof line, stdin) || strcmp(line, "go\n")) exit(EXIT_FAILURE);
}

static void read_file(const char *path, byte *buf, size_t size, bool text) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) exit(EXIT_FAILURE);
    // Allow one extra byte to catch oversized text fixtures without a separate EOF read.
    size_t capacity = size + text;
    size_t used = 0;
    while (used < size) {
        ssize_t n = read(fd, buf + used, capacity - used);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        used += (size_t)n;
    }
    if (close(fd) || used != size) exit(EXIT_FAILURE);
}

static void write_file(const char *path, const byte *buf, size_t size, bool in_place) {
    int fd = open(path, O_WRONLY | O_CREAT | (in_place ? 0 : O_TRUNC), 0666);
    if (fd < 0) exit(EXIT_FAILURE);
    if (in_place) {
        struct stat st;
        if (fstat(fd, &st) || (st.st_size != (off_t)size && ftruncate(fd, 0)))
            exit(EXIT_FAILURE);
    }
    size_t used = 0;
    while (used < size) {
        ssize_t n = write(fd, buf + used, size - used);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        used += (size_t)n;
    }
    if (close(fd) || used != size) exit(EXIT_FAILURE);
}

int main(int argc, char **argv) {
    if (argc != 4) return 1;
    const char *op = argv[1];
    // Match the harness limits so the buffer, path array and total all fit.
    size_t size = number(argv[2], 16 << 20);
    size_t count = number(argv[3], 16384);
    uint64_t total = 0;
    byte *buf = buffer(size);
    byte *other = NULL;
    char (*paths)[32] = NULL;

    bool read_text = !strcmp(op, "read-text") || !strcmp(op, "read-helper-text");
    if (read_text || !strcmp(op, "read-bytes")) {
        const char *path = read_text ? "text" : "bytes";
        if (!read_text) read_file(path, buf, size, false);
        start();
        for (size_t i = 0; i < count; ++i) {
            read_file(path, buf, size, read_text);
            total += size + buf[0] + buf[size / 2] + buf[size - 1];
        }
    } else if (!strcmp(op, "write-text") || !strcmp(op, "overwrite-text")) {
        bool in_place = !strcmp(op, "overwrite-text");
        other = buffer(size);
        read_file("text", buf, size, true);
        read_file("other", other, size, true);
        start();
        for (size_t i = 0; i < count; ++i) {
            write_file("out", (i & 1) ? other : buf, size, in_place);
            total += size;
        }
    } else {
        bool create = !strcmp(op, "create-bytes");
        bool in_place = !strcmp(op, "overwrite");
        if (!create && !in_place && strcmp(op, "write-bytes")) return 1;
        read_file("bytes", buf, size, false);
        if (create) {
            paths = calloc(count, sizeof *paths);
            if (!paths) return 1;
            for (size_t i = 0; i < count; ++i) {
                int n = snprintf(paths[i], sizeof *paths, "new-%zu", i);
                if (n < 0 || (size_t)n >= sizeof *paths) return 1;
            }
        }
        start();
        for (size_t i = 0; i < count; ++i) {
            buf[0] = i & 1;
            write_file(create ? paths[i] : "out", buf, size, in_place);
            total += size;
        }
    }
    if (printf("%" PRIu64 "\n", total) < 0 || fflush(stdout)) return 1;
    free(paths);
    free(other);
    free(buf);
    return 0;
}
