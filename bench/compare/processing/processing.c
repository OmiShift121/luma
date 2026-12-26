#include <errno.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned char byte;

static uint64_t numbers(const byte *text, size_t len) {
    uint64_t sum = 0, value = 0;
    bool negative = false;
    for (size_t i = 0; i < len; ++i) {
        byte c = text[i];
        if (c >= '0' && c <= '9') {
            value = value * 10 + (c - '0');
        } else if (c == '-') {
            negative = true;
        } else if (c == ',' || c == ']') {
            sum += negative ? -value : value;
            value = 0;
            negative = false;
        }
    }
    return sum;
}

static byte lower(byte c) {
    return c >= 'A' && c <= 'Z' ? c + 32 : c;
}

static uint64_t hash(const byte *text, size_t len, bool fold_inline) {
    uint64_t h = UINT64_C(14695981039346656037);
    for (size_t i = 0; i < len; ++i) {
        byte c = fold_inline ? lower(text[i]) : text[i];
        h = (h ^ c) * UINT64_C(1099511628211);
    }
    return h;
}

static uint64_t folded_hash(const byte *text, size_t len) {
    byte *copy = malloc(len ? len : 1);
    if (!copy) exit(EXIT_FAILURE);
    for (size_t i = 0; i < len; ++i) copy[i] = lower(text[i]);
    uint64_t h = hash(copy, len, false);
    free(copy);
    return h;
}

// Make the buffer observable between building and reading it, as in Rust.
#define BLACK_BOX(p) __asm__ volatile ("" : : "r"(p) : "memory")

// The harness bounds keep every pushed value within int32_t.
#define DEFINE_APPEND(name, type)                                      \
    static uint64_t name(size_t count, uint64_t seed) {                \
        type *items = NULL;                                            \
        size_t capacity = 0;                                           \
        for (size_t i = 0; i < count; ++i) {                           \
            if (i == capacity) {                                       \
                capacity = capacity ? capacity * 2 : 4;                \
                items = realloc(items, capacity * sizeof *items);       \
                if (!items) exit(EXIT_FAILURE);                        \
            }                                                          \
            items[i] = (type)((i ^ seed) + seed);                      \
        }                                                              \
        BLACK_BOX(items);                                              \
        uint64_t sum = 0;                                              \
        for (size_t i = 0; i < count; ++i) sum += items[i];            \
        free(items);                                                   \
        return sum;                                                    \
    }

DEFINE_APPEND(append, int64_t)
DEFINE_APPEND(append32, int32_t)

static size_t number(const char *s, size_t max) {
    char *end;
    errno = 0;
    unsigned long n = strtoul(s, &end, 10);
    if (errno || end == s || *end || n > max) exit(EXIT_FAILURE);
    return n;
}

int main(int argc, char **argv) {
    if (argc != 5) return 1;
    const char *op = argv[1];
    size_t batches = number(argv[2], 32);
    size_t count = number(argv[3], 2097152);
    size_t seed = number(argv[4], 65535);
    byte input[65280 + 1];
    FILE *f = fopen("input", "rb");
    if (!f) return 1;
    size_t len = fread(input, 1, sizeof input, f);
    bool failed = ferror(f) || len == sizeof input;
    if (fclose(f) || failed) return 1;

    puts("ready");
    fflush(stdout);
    char line[8];
    if (!fgets(line, sizeof line, stdin) || strcmp(line, "go\n")) return 1;

    uint64_t total = 0;
    if (!strcmp(op, "append")) {
        for (size_t i = 0; i < batches; ++i) total += append(count, seed + i);
    } else if (!strcmp(op, "append32")) {
        for (size_t i = 0; i < batches; ++i) total += append32(count, seed + i);
    } else {
        bool json = !strcmp(op, "json"), fold = !strcmp(op, "fold");
        if (!json && !fold && strcmp(op, "inline")) return 1;
        for (size_t i = 0; i < batches * 16; ++i) {
            BLACK_BOX(input);
            if (json) total += numbers(input, len);
            else if (fold) total += folded_hash(input, len);
            else total += hash(input, len, true);
        }
    }
    printf("%" PRIu64 "\n", total);
    return fflush(stdout) != 0;
}
