#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>

extern double norm(double x, double y);
extern float magnitude(float x);
extern const char *upper(const char *s);
extern const char *joinSuffix(const char *s);
extern const char *namePart(const char *s);
extern const char *parentPart(const char *s);
extern int64_t byteCount(const char *s);

static void *worker(void *arg) {
    const char *s = arg;
    for (int i = 0; i < 24000; ++i) {
        assert(strcmp(upper(s), s) == 0);
    }
    return NULL;
}

int main(void) {
    assert(norm(3.0, 4.0) == 5.0);
    assert(magnitude(-1.25f) == 1.25f);
    char input[32] = "abc";
    assert(strcmp(joinSuffix(input), "abc/suffix") == 0);
    strcpy(input, "abcdef");
    assert(strcmp(joinSuffix(input), "abcdef/suffix") == 0);
    assert(strcmp(namePart(input), "abcdef") == 0);
    strcpy(input, "x");
    assert(byteCount(input) == 1);
    strcpy(input, "hello/world");
    assert(strcmp(namePart(input), "world") == 0);
    strcpy(input, "t/k");
    assert(strcmp(parentPart(input), "t") == 0);

    const char *saved = upper("hello");
    char words[][8] = {"ALPHA", "BRAVO", "CHARLIE", "DELTA"};
    pthread_t threads[4];
    for (int i = 0; i < 4; ++i)
        assert(pthread_create(&threads[i], NULL, worker, words[i]) == 0);
    for (int i = 0; i < 4; ++i)
        assert(pthread_join(threads[i], NULL) == 0);
    assert(strcmp(saved, "HELLO") == 0);
    return 0;
}
