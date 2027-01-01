// Linux bindings for the three CommonCrypto calls in the Swift workload.
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/sha.h>
#include <stdlib.h>

static inline void bench_sha256(const unsigned char *data, size_t size, unsigned char *out) {
    if (!SHA256(data, size, out)) abort();
}

static inline void bench_md5(const unsigned char *data, size_t size, unsigned char *out) {
    if (!EVP_Digest(data, size, out, NULL, EVP_md5(), NULL)) abort();
}

static inline void bench_hmac(const unsigned char *key, int key_size,
                              const unsigned char *msg, size_t size, unsigned char *out) {
    if (!HMAC(EVP_sha256(), key, key_size, msg, size, out, NULL)) abort();
}
