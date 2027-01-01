"""Linux clock and library bindings for the existing macOS workload sources."""


def zig(src):
    start = src.index('var g_freq:')
    stop = src.index('const HEX_LUT')
    src = src[:start] + '''inline fn nowNs() i64 {
    const stamp = std.os.linux.clock_gettime;
    var ts: std.os.linux.timespec = undefined;
    if (stamp(.MONOTONIC, &ts) != 0) unreachable;
    return ts.sec * 1_000_000_000 + ts.nsec;
}

''' + src[stop:]
    return '\n'.join(line for line in src.splitlines() if 'cntfrq_el0' not in line)


def luajit(src, libcrypto):
    start = src.index('uint8_t *CC_SHA256')
    stop = src.index('local ts =')
    src = src[:start] + '''
uint8_t *SHA256(const void *, size_t, uint8_t *);
uint8_t *MD5(const void *, size_t, uint8_t *);
const void *EVP_sha256(void);
uint8_t *HMAC(const void *, const void *, int, const void *, size_t, void *, unsigned *);
]]
local crypto = ffi.load("''' + libcrypto + '''")
''' + src[stop:]
    return (src.replace('clock_gettime(6, ts) -- CLOCK_MONOTONIC on macOS', 'clock_gettime(1, ts)')
            .replace('ffi.C.CC_SHA256', 'crypto.SHA256')
            .replace('ffi.C.CC_MD5', 'crypto.MD5')
            .replace('ffi.C.CCHmac(2, key_b, #key_s, msg_b, #msg_s, dig)',
                     'crypto.HMAC(crypto.EVP_sha256(), key_b, #key_s, msg_b, #msg_s, dig, nil)'))


def nim(src):
    start = src.index('#include <CommonCrypto')
    stop = src.index('static inline uint64_t nim_wyrand_loop')
    src = src[:start] + '''
#include <time.h>
#include <openssl/hmac.h>
#include <openssl/md5.h>
#include <openssl/sha.h>
static inline int64_t nim_now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000000000LL + ts.tv_nsec;
}
static void nim_hmac(unsigned ignored, const void *k, size_t kn,
                     const void *m, size_t mn, void *out) {
    HMAC(EVP_sha256(), k, kn, m, mn, out, NULL);
}
''' + src[stop:]
    src = '\n'.join(line for line in src.splitlines() if 'nimInitFreq' not in line)
    return (src.replace('CC_SHA256', 'SHA256').replace('CC_MD5', 'MD5')
            .replace('header: "<CommonCrypto/CommonDigest.h>"', 'nodecl')
            .replace('importc: "CCHmac", header: "<CommonCrypto/CommonHMAC.h>"',
                     'importc: "nim_hmac", nodecl'))


def lua(src):
    """Run the actual iteration counts instead of extrapolating from small loops."""
    return (src.replace('315, 319 do last', '0, 319 do last')
            .replace('1, 500 do last', '1, 20000 do last')
            .replace('1, 32 do s', '1, 320 do s')
            .replace('1, 12 do s3', '1, 240 do s3')
            .replace(' * (320 / 5)', '').replace(' * (20000 / 500)', '')
            .replace('1e9 * 10, s1 * 10', '1e9, s1')
            .replace('1e9 * 10, s2 * 10', '1e9, s2')
            .replace('1e9 * 20, s3 * 20', '1e9, s3'))


def swift(src):
    return (src.replace('import CommonCrypto', '')
            .replace('CC_SHA256(', 'bench_sha256(')
            .replace('CC_MD5(', 'bench_md5(')
            .replace('CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256), key, key.count,',
                     'bench_hmac(key, Int32(key.count),'))
