// Shared bindings for the C and Rust drivers. Both use system OpenSSL and zlib.
// Only public, synthetic benchmark fixtures are used here.
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/sha.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

static void check(int ok) {
    if (!ok) abort();
}

static void save(const char *name, const void *data, size_t len) {
    FILE *file = fopen(name, "wb");
    check(file && fwrite(data, 1, len, file) == len && fclose(file) == 0);
}

static const char digits[] = "0123456789abcdef";
static void hex(const uint8_t *src, size_t len, char *out) {
    for (size_t i = 0; i < len; ++i) {
        out[2*i] = digits[src[i] >> 4];
        out[2*i+1] = digits[src[i] & 15];
    }
    out[2*len] = 0;
}

enum { S = 32768, N = 65536 };
static uint8_t data[N], digest[64], plain[S], b64[44000], encoded[44000], decoded[N];
static char hex_data[N+1], hex_out[N+1], digest_str[129];
static uint8_t unhex[256];
static size_t b64_len;

void init_standard(void) {
    const char block[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-";
    for (size_t i = 0; i < S; ++i) {
        data[i] = (uint8_t)(i*31+17);
        plain[i] = block[i % 64];
    }
    for (unsigned i = 0; i < 16; ++i) unhex[(unsigned)digits[i]] = i;
    b64_len = EVP_EncodeBlock(b64, plain, S);
    hex(plain, S, hex_data);
}

void sha256(unsigned i) {
    data[0] = (uint8_t)i;
    check(SHA256(data, S, digest) != NULL);
    hex(digest, 32, digest_str);
}

void md5(unsigned i) {
    data[0] = (uint8_t)i;
    check(EVP_Digest(data, S, digest, NULL, EVP_md5(), NULL));
    hex(digest, 16, digest_str);
}

void hmac_sha(unsigned i) {
    (void)i;
    static const char key[] = "0123456789abcdef0123456789abcdef";
    static const uint8_t msg[] =
        "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. "
        "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. "
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";
    check(HMAC(EVP_sha256(), key, sizeof(key)-1, msg, sizeof(msg)-1, digest, NULL) != NULL);
    hex(digest, 32, digest_str);
}

const char *hash_result(void) { return digest_str; }

uint64_t b64_enc(void) {
    return EVP_EncodeBlock(encoded, plain, S);
}

uint64_t b64_dec(void) {
    int len = EVP_DecodeBlock(decoded, b64, b64_len);
    check(len > 0);
    return len - (b64[b64_len - 1] == '=') - (b64[b64_len - 2] == '=');
}

uint64_t hex_ed(void) {
    hex(plain, S, hex_out);
    for (size_t i = 0; i < S; ++i) {
        decoded[i] = (unhex[(uint8_t)hex_data[2*i]] << 4) | unhex[(uint8_t)hex_data[2*i+1]];
    }
    return 3 * S;
}

void check_encoding(void) {
    check(memcmp(b64, encoded, b64_len) == 0 && memcmp(plain, decoded, S) == 0);
}

void check_hex(void) {
    check(memcmp(hex_data, hex_out, N) == 0 && memcmp(plain, decoded, S) == 0);
}

static uint8_t gz[N+4096], out[N+4096], key[32], pub[32];
static unsigned gzlen;
static EVP_CIPHER_CTX *ctx;

void init_production(void) {
    const char pat[] = "Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ";
    for (size_t i = 0; i < N; ++i) data[i] = pat[i % (sizeof(pat)-1)];
    for (unsigned i = 0; i < 32; ++i) key[i] = i+1;
    ctx = EVP_CIPHER_CTX_new();
    check(ctx != NULL);
}

void gz_enc(unsigned i) {
    (void)i;
    z_stream s = {0};
    check(deflateInit2(&s, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY) == Z_OK);
    s.next_in = data; s.avail_in = N;
    s.next_out = gz; s.avail_out = sizeof(gz);
    check(deflate(&s, Z_FINISH) == Z_STREAM_END);
    gzlen = s.total_out;
    check(deflateEnd(&s) == Z_OK);
}

void gz_dec(unsigned i) {
    (void)i;
    z_stream s = {0};
    check(inflateInit2(&s, 31) == Z_OK);
    s.next_in = gz; s.avail_in = gzlen;
    s.next_out = decoded; s.avail_out = sizeof(decoded);
    check(inflate(&s, Z_FINISH) == Z_STREAM_END && s.total_out == N);
    check(inflateEnd(&s) == Z_OK);
}

uint64_t crc_sum(void) { return crc32(0, data, N); }

static void seal(const EVP_CIPHER *cipher, unsigned i) {
    uint8_t iv[12] = {0};
    iv[10] = i >> 8; iv[11] = (uint8_t)i;
    int n, last;
    check(EVP_EncryptInit_ex(ctx, cipher, NULL, key, iv));
    check(EVP_EncryptUpdate(ctx, out, &n, data, N));
    check(EVP_EncryptFinal_ex(ctx, out+n, &last));
    check(n+last == N);
    check(EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, out+N));
}

void aes_gcm(unsigned i) { seal(EVP_aes_128_gcm(), i); }
void chacha(unsigned i) { seal(EVP_chacha20_poly1305(), i); }
void save_cipher(const char *name) { save(name, out, N+16); }

void x25519(unsigned i) {
    (void)i;
    static const uint8_t seed[] = {
        0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a
    };
    size_t len = sizeof(pub);
    EVP_PKEY *pk = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, seed, sizeof(seed));
    check(pk && EVP_PKEY_get_raw_public_key(pk, pub, &len) == 1 && len == sizeof(pub));
    EVP_PKEY_free(pk);
}

void sha384(unsigned i) {
    (void)i;
    check(SHA384(data, N, digest) != NULL);
    hex(digest, 48, digest_str);
}

void finish_production(void) {
    EVP_CIPHER_CTX_free(ctx);
    save("encoded.gz", gz, gzlen);
    save("decoded", decoded, N);
    save("x25519", pub, sizeof(pub));
}
