#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#define SHA1 CC_SHA1
#else
#include <openssl/sha.h>
#endif
using i64 = int64_t; using std::string;
constexpr int N = 1048576; static string src, dst(N, 0);
static i64 loop() { i64 x = 42, s = 0; for (int i = 0; i < 20000000; i++) { x = x * 16807 % 2147483647; if (x % 2 == 0) s += x % 7; else s ^= x / 8; } return s; }
static i64 tak(i64 x, i64 y, i64 z) { return y < x ? tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) : z; }
static i64 fib(i64 n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
static i64 mem() { i64 t = 0; for (int i = 0; i < 100; i++) { memcpy(dst.data(), src.data(), N); dst[N - 1 - i] = 1; t += dst.find('\1'); t += dst == src; } return t; }
static i64 churn() { std::vector<string> v(1024); i64 t = 0; for (int i = 0; i < 1000000; i++) { v[i % 1024] = "key-" + std::to_string(i); t += v[i * 7LL % 1024].size(); } return t; }
static i64 b64() { static const char A[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"; string o; o.resize((N + 2) / 3 * 4); auto s = (const unsigned char *)src.data(); size_t k = 0; int i = 0;
  for (; i + 2 < N; i += 3, k += 4) { unsigned v = s[i] << 16 | s[i + 1] << 8 | s[i + 2]; o[k] = A[v >> 18]; o[k + 1] = A[v >> 12 & 63]; o[k + 2] = A[v >> 6 & 63]; o[k + 3] = A[v & 63]; }
  if (i < N) { unsigned v = s[i] << 16 | (i + 1 < N ? s[i + 1] << 8 : 0); o[k++] = A[v >> 18]; o[k++] = A[v >> 12 & 63]; o[k++] = i + 1 < N ? A[v >> 6 & 63] : '='; o[k++] = '='; } return o.size() + o[o.size() / 2]; }
int main(int, char **v) { for (int i = 0; i < N; i++) src += "0123456789abcdef"[i % 16]; string k = v[1];
  for (int r = atoi(v[2]); r-- > 0;) { auto t = std::chrono::steady_clock::now(); string o; volatile i64 a = 24, n = 32;
    if (k == "sha1") { unsigned char m[20]; SHA1((const unsigned char *)src.data(), N, m); char h[3]; for (auto b : m) { snprintf(h, 3, "%02x", b); o += h; } }
    else o = std::to_string(k == "loop" ? loop() : k == "tak" ? tak(a, 16, 8) : k == "fib" ? fib(n) : k == "mem" ? mem() : k == "churn" ? churn() : b64());
    long long d = std::chrono::nanoseconds(std::chrono::steady_clock::now() - t).count(); printf("%s %lld\n", o.c_str(), d); } }
