// A single host driver links against each implementation. Timing covers only
// the exported workloads. Inputs and expected frames come from run.py.
#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum { FRAMES = 1024, SIZE = 40 * 40, GUARD = 32, SEEDS = 16 };
typedef void (*Renderer)(uint8_t *, const int64_t *);
extern void draw_rays(uint8_t *, const int64_t *);
extern void draw_spans(uint8_t *, const int64_t *);
extern int64_t generator(int64_t seed, int64_t steps);
extern int64_t jump(int64_t seed, int64_t steps);
extern int64_t primes(int64_t limit);
extern int64_t wheel(int64_t limit);

static int64_t axes[FRAMES][9];
static uint8_t expected[FRAMES][SIZE];
static uint8_t frames[FRAMES][GUARD + SIZE + GUARD];

static int64_t now_ns(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) {
        perror("clock_gettime");
        exit(1);
    }
    return (int64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

static int64_t render(const char *name, Renderer draw) {
    memset(frames, 0xa5, sizeof(frames));
    for (int i = 0; i < FRAMES; ++i)
        memset(frames[i] + GUARD, 0, SIZE);

    int64_t start = now_ns();
    for (int i = 0; i < FRAMES; ++i)
        draw(frames[i] + GUARD, axes[i]);
    int64_t elapsed = now_ns() - start;

    for (int i = 0; i < FRAMES; ++i) {
        for (int j = 0; j < GUARD + SIZE + GUARD; ++j) {
            uint8_t want = j < GUARD || j >= GUARD + SIZE ? 0xa5 : expected[i][j - GUARD];
            if (frames[i][j] != want) {
                fprintf(stderr, "%s frame %d offset %d: expected %u, got %u\n",
                        name, i, j - GUARD, want, frames[i][j]);
                exit(1);
            }
        }
    }
    return elapsed;
}

int main(void) {
    int64_t params[3];
    if (fread(params, sizeof(params), 1, stdin) != 1 ||
        fread(axes, sizeof(axes), 1, stdin) != 1 ||
        fread(expected, sizeof(expected), 1, stdin) != 1 ||
        getchar() != EOF) {
        fputs("Invalid renderer fixture\n", stderr);
        return 1;
    }
    if (params[0] < 0 || params[0] > 0x7fffffff || params[1] < 0 ||
        params[1] > 100000000 || params[2] < 0 || params[2] > 10000000) return 1;
    int64_t values[SEEDS], direct[SEEDS];
    int64_t rays = render("rays", draw_rays);
    int64_t spans = render("spans", draw_spans);
    int64_t start = now_ns();
    for (int i = 0; i < SEEDS; ++i)
        values[i] = generator((params[0] + i) & 0x7fffffff, params[1]);
    int64_t after_loop = now_ns();
    for (int i = 0; i < SEEDS; ++i)
        direct[i] = jump((params[0] + i) & 0x7fffffff, params[1]);
    int64_t after_jump = now_ns();
    int64_t count = primes(params[2]);
    int64_t after_trial = now_ns();
    int64_t reduced = wheel(params[2]);
    int64_t end = now_ns();
    for (int i = 0; i < SEEDS; ++i) {
        if (values[i] != direct[i]) {
            fprintf(stderr, "Generator disagreement at seed offset %d\n", i);
            return 1;
        }
        printf("%" PRId64 " ", values[i]);
    }
    if (count != reduced) {
        fputs("Prime counts disagree\n", stderr);
        return 1;
    }
    printf("%" PRId64 " ", count);
    printf("%" PRId64 " %" PRId64 " %" PRId64 " %" PRId64 " %" PRId64 " %" PRId64 "\n",
           rays, spans, after_loop - start, after_jump - after_loop, after_trial - after_jump,
           end - after_trial);
    return 0;
}
