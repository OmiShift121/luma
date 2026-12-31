#define _GNU_SOURCE
#include <assert.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

extern int64_t stringLength(const char *);
extern void copyText(char *, int64_t, int64_t, const char *);
extern _Bool equalText(const char *, int64_t, int64_t, const char *);

int main(void) {
    long page = sysconf(_SC_PAGESIZE);
    assert(page > 0);
    long size = 2 * page;
    char *data = mmap(NULL, size + page, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(data != MAP_FAILED);
    assert(mprotect(data, size, PROT_READ | PROT_WRITE) == 0);
    memset(data, 'x', size - 1);
    char *dst = mmap(NULL, size + page, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(dst != MAP_FAILED);
    assert(mprotect(dst, size, PROT_READ | PROT_WRITE) == 0);

    // Some strings cross the first page boundary.
    // The last readable byte is NUL. Try every start alignment and length,
    // leaving NULs before the string to catch unmasked aligned-down reads.
    for (long i = 0; i < size; ++i) {
        char *s = data + i;
        long len = size - 1 - i;
        assert(stringLength(s) == len);
        // Copy right up to a second guard page, leaving the prefix alone.
        memset(dst + i, 0, len + 1);
        copyText(dst, size, i + 1, s);
        assert(dst[i] == 0 && memcmp(dst + i + 1, s, len) == 0);
        assert(equalText(dst, size, i + 1, s));
        if (len > 0) {
            dst[size - 1] = 0;
            assert(!equalText(dst, size, i + 1, s));
            s[len / 2] = 0;
            assert(stringLength(s) == len / 2);
            s[len / 2] = 'x';
            s[0] = 0;
        }
    }
    // A forward loop must read the bytes it has already overwritten.
    char both[16] = "abcdefghijk";
    copyText(both, sizeof both, 2, both);
    assert(memcmp(both, "ababababababa", 13) == 0);
    assert(munmap(dst, size + page) == 0);
    assert(munmap(data, size + page) == 0);
}
