#define _GNU_SOURCE
#include <assert.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

extern int64_t stringLength(const char *);

int main(void) {
    long page = sysconf(_SC_PAGESIZE);
    assert(page > 0);
    long size = 2 * page;
    char *data = mmap(NULL, size + page, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(data != MAP_FAILED);
    assert(mprotect(data, size, PROT_READ | PROT_WRITE) == 0);
    memset(data, 'x', size - 1);

    // Some strings cross the first page boundary.
    // The last readable byte is NUL. Try every start alignment and length,
    // leaving NULs before the string to catch unmasked aligned-down reads.
    for (long i = 0; i < size; ++i) {
        char *s = data + i;
        long len = size - 1 - i;
        assert(stringLength(s) == len);
        if (len > 0) {
            s[len / 2] = 0;
            assert(stringLength(s) == len / 2);
            s[len / 2] = 'x';
            s[0] = 0;
        }
    }
    assert(munmap(data, size + page) == 0);
}
