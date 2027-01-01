#include <stdint.h>

static inline int32_t clip(int32_t x) {
    return x < INT16_MIN ? INT16_MIN : x > INT16_MAX ? INT16_MAX : x;
}

int16_t c_clamp(int16_t sample, int16_t gain, int16_t mix, int16_t offset) {
    int32_t x = clip((int32_t)sample * gain);
    x = clip(x + mix);
    return clip(x - offset);
}

int16_t c_overflow(int16_t sample, int16_t gain, int16_t mix, int16_t offset) {
    int16_t x;
    if (__builtin_mul_overflow(sample, gain, &x))
        x = ((sample < 0) != (gain < 0)) ? INT16_MIN : INT16_MAX;
    if (__builtin_add_overflow(x, mix, &x))
        x = mix < 0 ? INT16_MIN : INT16_MAX;
    if (__builtin_sub_overflow(x, offset, &x))
        x = offset > 0 ? INT16_MIN : INT16_MAX;
    return x;
}

// A hand-tuned comparison using the same Xtensa instruction as Luma.
static inline int32_t clip_s3(int32_t x) {
    __asm__("clamps %0, %1, 15" : "=a"(x) : "a"(x));
    return x;
}

int16_t c_asm(int16_t sample, int16_t gain, int16_t mix, int16_t offset) {
    int32_t x = clip_s3((int32_t)sample * gain);
    x = clip_s3(x + mix);
    return clip_s3(x - offset);
}
