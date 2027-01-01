#include <stddef.h>
#include <stdint.h>

// The caller owns the input bytes and the output record for the whole call.
struct Summary {
    uint32_t count;
    uint16_t tag;
    uint8_t version;
    uint8_t reserved;
    int64_t score;
};

int64_t summarize(int64_t data, int64_t size, int64_t result, int64_t capacity);
int64_t invoke(int64_t callback, int64_t value, int64_t bias);
