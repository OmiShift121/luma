#include <inttypes.h>
#include <stdio.h>

int main(int argc, char **argv) {
    unsigned char data[65535] = {0};
    int64_t requests = 0, errors = 0, bytes = 0, slow = 0, peak = 0, invalid = 0;
    for (int arg = 1; arg < argc; ++arg) {
        FILE *file = fopen(argv[arg], "rb");
        if (!file) {
            puts("input error");
            return 2;
        }
        setvbuf(file, NULL, _IONBF, 0);
        size_t size = fread(data, 1, sizeof data, file);
        int failed = ferror(file);
        if (fclose(file) || failed || size == sizeof data) {
            puts("input error");
            return 2;
        }
        size_t end = size;
        if (end && data[end - 1] != '\n') data[end++] = '\n';

        int64_t field = 0, digits = 0, number = 0, status = 0, length = 0;
        for (size_t i = 0; i < end; ++i) {
            int64_t c = data[i];
            if (c >= '0' && c <= '9' && digits < 9) {
                number = number * 10 + c - '0';
                ++digits;
                continue;
            }
            if (c == ',' && field == 0 && digits == 3 && number >= 100 && number < 600) {
                status = number;
                field = 1;
            } else if (c == ',' && field == 1 && digits > 0) {
                length = number;
                field = 2;
            } else if (c == '\n') {
                if (field == 2 && digits > 0) {
                    ++requests;
                    if (status >= 500) ++errors;
                    bytes += length;
                    if (number > 500000) ++slow;
                    if (number > peak) peak = number;
                } else {
                    ++invalid;
                }
                field = 0;
            } else if (c == '\r' && i + 1 < size && data[i + 1] == '\n') {
                continue;
            } else {
                field = 3;
            }
            number = 0;
            digits = 0;
        }
    }
    printf("requests=%" PRId64 " errors=%" PRId64 " bytes=%" PRId64
           " slow=%" PRId64 " peak_us=%" PRId64 " invalid=%" PRId64 "\n",
           requests, errors, bytes, slow, peak, invalid);
    return 0;
}
