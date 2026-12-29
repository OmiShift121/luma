#include "example.h"

uint64_t sumBytes(const uint8_t *bytes, size_t size) {
    uint64_t total = 0;
    for (size_t i = 0; i < size; ++i) total += bytes[i];
    return total;
}
