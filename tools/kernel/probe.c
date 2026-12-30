// Linux user-mode caller for the object produced from component.lm.
typedef __INT64_TYPE__ i64;
extern i64 accountBytes(i64 address, i64 bytes);
#ifdef LUMA_ARRAY_PROBE
extern i64 slotValue(i64 index, i64 value);
#endif

static volatile unsigned int calls;
static volatile i64 observed;

i64 recordTotal(i64 bytes)
{
    ++calls;
    observed = bytes;
    // Make the callback's return distinguishable from its argument.
    return bytes ^ 1;
}

int probe(void)
{
    i64 pair[2] __attribute__((aligned(8)));
    i64 address = (i64)(__UINTPTR_TYPE__)pair;

    pair[0] = 4096;
    pair[1] = 512;
    if (accountBytes(0, 16) != -1 || accountBytes(address, 8) != -1 || calls)
        return 1;
    if (accountBytes(address, 16) != 4609 || calls != 1 || observed != 4608)
        return 2;

    // Exercise both halves of a 64-bit argument and return value on 32-bit CPUs.
    pair[0] = 0x1234567800000000LL;
    pair[1] = 0x44332211;
    if (accountBytes(address, 16) != 0x1234567844332210LL ||
        calls != 2 || observed != 0x1234567844332211LL)
        return 3;

    pair[0] = -1;
    if (accountBytes(address, 16) != -1 || calls != 2)
        return 4;
    pair[0] = 0x7fffffffffffffffLL;
    pair[1] = 1;
    if (accountBytes(address, 16) != -1 || calls != 2)
        return 5;

#ifdef LUMA_ARRAY_PROBE
    // Each result includes the unsigned byte offset and a neighboring 7.
    if (slotValue(0, 11) != 21 || slotValue(1, -140) != -5)
        return 6;
    if (slotValue(2, 0x1234567800000000LL) != 0x123456780000000cLL ||
        slotValue(3, 17) != 279)
        return 7;
#endif
    return 0;
}
