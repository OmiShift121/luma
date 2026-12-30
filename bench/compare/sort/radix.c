// Included in the same correctness and timing harness as quick_sort.
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#ifndef DIGIT_BITS
#define DIGIT_BITS 8
#endif

static void offsets(size_t *counts, int n) {
    size_t offset = 0;
    for (int i = 0; i < n; ++i) {
        size_t count = counts[i];
        counts[i] = offset;
        offset += count;
    }
}

#ifdef ADAPTIVE
// Match std/core/sort.lm. Round down so the low 11 bits need no subtraction.
static bool try_pair(int64_t *xs, int64_t *scratch, int n) {
    int64_t low = xs[0], high = xs[0];
    for (int i = 1; i < 128; ++i) {
        if (xs[i] < low) low = xs[i];
        if (xs[i] > high) high = xs[i];
    }
    uint64_t span = (uint64_t)high - (uint64_t)low;
    if (span < (1u << 16) || span >= (1u << 21)) return false;
    const int64_t mask = (1 << 21) - 1;
    int64_t margin = (mask - (int64_t)span) / 2;
    int64_t base = low < INT64_MIN + margin ? INT64_MIN : low - margin;
    if (base > INT64_MAX - mask) base = INT64_MAX - mask;
    base &= -INT64_C(2048);

    size_t lower[2048] = {0}, upper[1024] = {0};
    for (int i = 0; i < n; ++i) {
        uint64_t key = (uint64_t)xs[i] - (uint64_t)base;
        // Validate the entire interval before touching either slice.
        if (key >> 21) return false;
        ++lower[key & 2047];
        ++upper[key >> 11];
    }
    offsets(lower, 2048);
    for (int i = 0; i < n; ++i) {
        int64_t x = xs[i];
        scratch[lower[x & 2047]++] = x;
    }
    offsets(upper, 1024);
    for (int i = 0; i < n; ++i) {
        int64_t x = scratch[i];
        size_t digit = (((uint64_t)x - (uint64_t)base) >> 11) & 1023;
        xs[upper[digit]++] = x;
    }
    return true;
}
#endif

static void radix_digits(int64_t *xs, int64_t *scratch, int n, int64_t low, uint64_t span, int bits) {
    int64_t *src = xs, *dst = scratch;
    const int buckets = 1 << bits;
    const int mask = buckets - 1;
    for (int shift = 0; shift < 64 && (span >> shift); shift += bits) {
        size_t counts[2048];
        memset(counts, 0, buckets * sizeof(*counts));
        for (int i = 0; i < n; ++i)
            ++counts[(((uint64_t)src[i] - (uint64_t)low) >> shift) & mask];
        offsets(counts, buckets);
        for (int i = 0; i < n; ++i) {
            size_t digit = (((uint64_t)src[i] - (uint64_t)low) >> shift) & mask;
            dst[counts[digit]++] = src[i];
        }
        int64_t *tmp = src;
        src = dst;
        dst = tmp;
    }
    if (src != xs) memcpy(xs, src, n * sizeof(*xs));
}

static void radix_sort(int64_t *xs, int64_t *scratch, int n) {
    if (n < 2) return;
#ifdef ADAPTIVE
    if (n < 64) {
        for (int i = 1; i < n; ++i) {
            int64_t key = xs[i];
            int j = i;
            while (j > 0 && xs[j - 1] > key) {
                xs[j] = xs[j - 1];
                --j;
            }
            xs[j] = key;
        }
        return;
    }
    int i = 1;
    while (i < n && xs[i - 1] <= xs[i]) ++i;
    if (i == n || (n >= 4096 && try_pair(xs, scratch, n))) return;
#endif
    int64_t low = xs[0], high = xs[0];
    for (int i = 1; i < n; ++i) {
        if (xs[i] < low) low = xs[i];
        if (xs[i] > high) high = xs[i];
    }
    uint64_t span = (uint64_t)high - (uint64_t)low;
#ifdef ADAPTIVE
    if (n >= 4096 && span >> 16)
        radix_digits(xs, scratch, n, low, span, 11);
    else
        radix_digits(xs, scratch, n, low, span, 8);
#else
    _Static_assert(DIGIT_BITS == 8 || DIGIT_BITS == 11, "unsupported digit width");
    radix_digits(xs, scratch, n, low, span, DIGIT_BITS);
#endif
}
