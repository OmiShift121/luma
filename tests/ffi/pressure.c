// Linux x86-64 System V ABI. Force the volatile register pool to change.
#include <assert.h>
#include <stdint.h>

extern void pressure(int64_t, int64_t, int64_t, int64_t *);

static int64_t value(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) {
    return (a + 3*b + 5*c + 7*d + 11*e + 13*f) & 65535;
}

int64_t clobber(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) {
    int64_t result = value(a, b, c, d, e, f);
    __asm__ volatile("mov $11, %%r8\n\tmov $13, %%r9\n\t"
                     "mov $17, %%r10\n\tmov $19, %%r11"
                     : : : "r8", "r9", "r10", "r11");
    return result;
}

int main(void) {
    int64_t output[34] = {-1};
    output[33] = -2;
    for (int64_t base = -29; base <= 29; ++base) {
        int64_t sum = 0;
        pressure(base, 17, -19, output + 1);
        for (int64_t i = 0; i < 32; ++i) {
            int64_t x = value(i, base, 17, -19, sum, i);
            int64_t y = value(x, -19, 17, base, i, sum);
            if (y < x) y += 9;
            sum += x + 17 + y;
            assert(output[i + 1] == sum);
        }
        assert(output[0] == -1 && output[33] == -2);
    }
}
