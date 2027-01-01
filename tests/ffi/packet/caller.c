#include "packet.h"

_Static_assert(sizeof(struct Summary) == 16, "unexpected Summary size");
_Static_assert(offsetof(struct Summary, tag) == 4, "tag offset");
_Static_assert(offsetof(struct Summary, version) == 6, "version offset");
_Static_assert(offsetof(struct Summary, reserved) == 7, "reserved offset");
_Static_assert(offsetof(struct Summary, score) == 8, "score offset");

typedef int64_t (*Adjust)(int64_t, int64_t);

int64_t invoke(int64_t callback, int64_t value, int64_t bias) {
    Adjust adjust = (Adjust)(uintptr_t)callback;
    return adjust(value, bias) + 13;
}

int probe(void) {
    const uint8_t bytes[] = {1, 0, 128, 255};
    struct Summary out = {.reserved = 0xa5};
    int64_t data = (int64_t)(uintptr_t)bytes;
    int64_t result = (int64_t)(uintptr_t)&out;
    if (summarize(0, 1, result, 16) != -1 || summarize(data, -1, result, 16) != -1 ||
        summarize(data, 4097, result, 16) != -1 || summarize(data, 4, 0, 16) != -1 ||
        summarize(data, 4, result, 15) != -1 || out.count || out.score || out.tag || out.version)
        return 1;
    if (summarize(data, sizeof(bytes), result, sizeof(out)) != 0 ||
        out.count != 4 || out.tag != 0x1234 || out.version != 1 ||
        out.reserved != 0xa5 || out.score != 4294967296LL + 384 + 13)
        return 2;
    if (summarize(0, 0, result, sizeof(out)) != 0 || out.count != 0 ||
        out.score != 4294967296LL + 13 || out.reserved != 0xa5)
        return 3;
    return 0;
}
