#include <stdbool.h>
#include <stdint.h>

_Static_assert(sizeof(long) == 8, "The renderer needs 64-bit coordinates");

int64_t generator(int64_t seed, int64_t steps) {
    for (int64_t i = 0; i < steps; ++i)
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    return seed;
}

int64_t primes(int64_t limit) {
    int64_t count = 0;
    for (int64_t n = 2; n <= limit; ++n) {
        int64_t d = 2;
        while (d*d <= n && n%d != 0) ++d;
        if (d*d > n) ++count;
    }
    return count;
}

// A hand-written alternative when only the final generator state is visible.
int64_t jump(int64_t seed, int64_t steps) {
    int64_t a = 1103515245, b = 12345;
    while (steps > 0) {
        if (steps & 1) seed = (a * seed + b) & 0x7fffffff;
        b = ((a + 1) * b) & 0x7fffffff;
        a = (a * a) & 0x7fffffff;
        steps >>= 1;
    }
    return seed;
}

// The driver caps the limit at ten million. All trial products fit in u32.
int64_t wheel(int64_t limit) {
    int64_t count = 0;
    for (uint32_t n = 2; n <= (uint32_t)limit; ++n) {
        if (n < 11) {
            if (n == 2 || n == 3 || n == 5 || n == 7) ++count;
            continue;
        }
        if (n % 2 == 0 || n % 3 == 0 || n % 5 == 0 || n % 7 == 0) continue;
        uint32_t d = 11;
        while (d*d <= n && n % d != 0 && n % (d+2) != 0) d += 6;
        if (d*d > n) ++count;
    }
    return count;
}

static long dot_ray(const long *axis, int x, int y) {
    return axis[0]*(2*x-39) + axis[1]*(2*y-39) + axis[2]*108;
}

/* Eye at (0,0,-5). Intersect a ray with each visible face plane.
   Keep the denominator d in the bounds tests to avoid rounding gaps. */
void draw_rays(uint8_t *pixels, const long *axes) {
    for (int face = 0; face < 3; ++face) {
        const long *a = axes + 3*face;
        const long *b = axes + 3*((face+1)%3);
        const long *c = axes + 3*((face+2)%3);
        long h = 5*a[2] - 1024;
        if (h <= 0) continue;
        for (int y = 0; y < 40; ++y) {
            for (int x = 0; x < 40; ++x) {
                long d = dot_ray(a, x, y);
                if (d <= 0) continue;
                long u = h*dot_ray(b, x, y) - 5*b[2]*d;
                long v = h*dot_ray(c, x, y) - 5*c[2]*d;
                if (u < 0) u = -u;
                if (v < 0) v = -v;
                long edge = u > v ? u : v;
                if (edge <= 1024*d)
                    pixels[y*40+x] = 1 + 3*face + (edge > 870*d) + (edge > 956*d);
            }
        }
    }
}

// A half-plane contains each pixel with x*col + y*row + origin >= 0.
typedef struct { long col, row, origin; } Plane;
typedef struct { long col, at, step; } Edge;

#define Q31 (1L << 31)

// The extreme rows occur at intersections of opposite x constraints.
static inline long bound(Plane v, Plane u0, Plane u1, bool first) {
    long num, den;
    if (v.col > 0) {
        num = u1.col*v.origin - v.col*u1.origin;
        den = v.col*u1.row - u1.col*v.row;
    } else {
        num = v.col*u0.origin - u0.col*v.origin;
        den = u0.col*v.row - v.col*u0.row;
    }
    return (first ? num + den - 1 : num) / den;
}

static inline Edge edge_at(Plane p, long top) {
    // Horizontal edges already clipped the row range.
    if (!p.col) return (Edge){0, 39*Q31, 0};
    long den = p.col < 0 ? -p.col : p.col;
    long step = (p.row * Q31) / den;
    // Compensate for truncation of the intercept and up to 39 steps.
    long at = (p.origin * Q31) / den + 41 + top*step;
    return (Edge){p.col, at, step};
}

// Flipping or exchanging the two coordinates leaves a square unchanged.
static inline Plane orient(long col, long row, long origin) {
    if (col < 0) return (Plane){-col, -row, -origin};
    return (Plane){col, row, origin};
}

// Overlap the first and last stores so every write stays within the span.
// Constant-size copies allow unaligned writes without violating aliasing rules.
static inline void fill_span(uint8_t *p, long width, uint64_t fill) {
    if (width >= 7) {
        __builtin_memcpy(p, &fill, 8);
        if (width >= 16) {
            __builtin_memcpy(p+8, &fill, 8);
            __builtin_memcpy(p+(width-15), &fill, 8);
            if (width >= 32) __builtin_memcpy(p+16, &fill, 8);
        }
        __builtin_memcpy(p+(width-7), &fill, 8);
    } else if (width >= 3) {
        __builtin_memcpy(p, &fill, 4);
        __builtin_memcpy(p+(width-3), &fill, 4);
    } else if (width >= 1) {
        __builtin_memcpy(p, &fill, 2);
        __builtin_memcpy(p+(width-1), &fill, 2);
    } else {
        *p = (uint8_t)fill;
    }
}

void draw_spans(uint8_t *pixels, const long *axes) {
    for (long face = 0; face < 3; face++) {
        const long *a = axes + 3*face;
        const long *b = axes + 3*((face+1)%3);
        const long *c = axes + 3*((face+2)%3);
        long h = 5*a[2] - 1024;
        if (h <= 0) continue;
        long dx = 2*a[0], dy = 2*a[1];
        long ux = h*2*b[0] - 5*b[2]*dx, uy = h*2*b[1] - 5*b[2]*dy;
        long vx = h*2*c[0] - 5*c[2]*dx, vy = h*2*c[1] - 5*c[2]*dy;
        long sd = 108*a[2] - 39*((dx+dy)/2);
        long su = -1024*108*b[2] - 39*((ux+uy)/2);
        long sv = -1024*108*c[2] - 39*((vx+vy)/2);

        Plane u = orient(ux, uy, su), v = orient(vx, vy, sv);
        if (v.col > u.col) {
            Plane tmp = u;
            u = v;
            v = tmp;
        }
        if (u.col*v.row < u.row*v.col)
            v = (Plane){-v.col, -v.row, -v.origin};
        for (int level = 2; level >= 0; level--) {
            long size = level == 2 ? 1024 : level == 1 ? 956 : 870;
            uint64_t fill = (1 + 3*face + level) * UINT64_C(0x0101010101010101);
            Plane u0 = {size*dx + u.col, size*dy + u.row, size*sd + u.origin};
            Plane v1 = {size*dx - v.col, size*dy - v.row, size*sd - v.origin};
            Plane v0 = {size*dx + v.col, size*dy + v.row, size*sd + v.origin};
            Plane u1 = {size*dx - u.col, size*dy - u.row, size*sd - u.origin};
            long top = bound(v0, u0, u1, true);
            long bottom = bound(v1, u0, u1, false);
            if (top < 0) top = 0;
            if (bottom > 39) bottom = 39;
            if (top > bottom) break;

            Edge left = edge_at(u0, top), right = edge_at(v1, top);
            Edge upper = edge_at(v0, top), lower = edge_at(u1, top);

            for (long y = top; y <= bottom; ++y) {
                long lo = left.at < 0 ? left.at : 0;
                long hi = lower.at < 39*Q31 ? lower.at : 39*Q31;
                if (right.col > 0) {
                    if (right.at < lo) lo = right.at;
                } else if (right.at < hi) hi = right.at;
                if (upper.col > 0) {
                    if (upper.at < lo) lo = upper.at;
                } else if (upper.at < hi) hi = upper.at;
                long first = -(lo >> 31), last = hi >> 31;
                if (first <= last)
                    fill_span(pixels + y*40 + first, last-first, fill);
                left.at += left.step;
                lower.at += lower.step;
                right.at += right.step;
                upper.at += upper.step;
            }
        }
    }
}
