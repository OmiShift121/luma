# Luma and C/POSIX: gap matrix

Checked on 2027-01-01 against Luma 0.11.0 on Linux x86-64. Entries marked (t) come from a
program that was compiled and run for this audit; the others from the compiler's tables
of names and its documentation. "Builtin" means a function in
[C library builtins](libc_builtins.md).

DONE: usable now. PARTIAL: usable with the stated gap. MISSING: no way to do it in Luma.

## Language and ABI

| Feature | State | Evidence or gap |
|---|---|---|
| Structs with C layout | DONE | (t) `u8` then `u32` puts the second field at offset 4 |
| `@packed` structs | DONE | (t) the same struct packed puts it at offset 1 |
| `sizeof`, `offsetof` | MISSING | (t) undeclared; field offsets can be found with `addrOf` |
| Chosen alignment | MISSING | (t) `@align(64)` compiles but has no effect. Any unknown attribute is accepted silently, which is a bug |
| Unions, bitfields | MISSING | (t) syntax errors |
| Function pointers | PARTIAL | `fnPtr(name)` for C callbacks, closures in Luma (t); no function-pointer type |
| `const` and `volatile` pointers | MISSING | (t) no such types; `memRead`/`memWrite` are the access primitives |
| Variadic C functions | MISSING | (t) `...` is a syntax error |
| Inline assembly | PARTIAL | (t) a fixed list of instructions, without operands |
| SIMD types | MISSING | (t) no vector types |
| 128-bit integers | MISSING | (t) |
| System V ABI, scalars | DONE | Up to 16 integer and float arguments |
| Structs passed by value to C | MISSING | Pass a pointer |
| AAPCS64 calls | PARTIAL | Object output for C linking is x86-64 |
| `extern "C"` in static programs | MISSING | (t) needs `--obj` or a linked program; the builtins do not |

## Memory

| Feature | State | Evidence or gap |
|---|---|---|
| malloc, calloc, realloc, free, malloc_trim | DONE | Builtin, tested |
| Guard pages for debugging | DONE | `LUMA_MALLOC_GUARD=1` |
| Arena or slab API | PARTIAL | `strMark`/`strRewind` for strings only |
| mmap, munmap, mprotect, madvise | MISSING | (t) undeclared; used inside the allocator, not exposed |

## Strings and formatting

| Feature | State | Evidence or gap |
|---|---|---|
| mem* and str* functions | DONE | Builtin: 13 functions, compared with glibc |
| printf-style formatting into a buffer | PARTIAL | `luma_snprintf`: integers, text, pointers; no floating point |
| Template strings, `padStart` | DONE | (t) |
| UTF-8 | PARTIAL | (t) strings are bytes: `"héllo".len()` is 6; no code point or case functions |
| Hex, Base32, Base64, Base64URL, URL encode and decode | DONE | Existing functions; also `EVP_EncodeBlock` |

## Cryptography and identifiers

| Feature | State | Evidence or gap |
|---|---|---|
| UUID v4, v7, parse, format | DONE | (t) `uuid` module |
| SHA-1, SHA-256, SHA-384, SHA-512, SHA-3, BLAKE2b | DONE | (t) SHA-256, SHA-512 and SHA3-256 |
| HMAC, HKDF, PBKDF2 | DONE | (t) HMAC and HKDF |
| AES-GCM, ChaCha20-Poly1305, X25519, Ed25519, P-256 ECDH | DONE | Existing functions, not audited here |
| Argon2id, scrypt | MISSING | Only PBKDF2 for passwords |
| CRC32 | DONE | Existing |
| xxHash, SipHash | MISSING | |
| Secure random bytes | DONE | `RAND_bytes`, `randomBytes` |
| Constant-time compare | DONE | `CRYPTO_memcmp` |

## Networking

| Feature | State | Evidence or gap |
|---|---|---|
| Sockets, epoll | DONE | Builtin, tested with 200 connections |
| Unix sockets | PARTIAL | (t) `socket(1, 1, 0)` works; addresses are written by hand |
| io_uring | MISSING | |
| inet_pton, inet_ntop | PARTIAL | `getaddrinfo` parses addresses; nothing prints them |
| DNS | DONE | `getaddrinfo`: hosts file, search list, A and AAAA, TCP fallback |
| TLS client with certificate checks | DONE | `SSL_*` with OpenSSL, tested with bad certificates |
| TLS without OpenSSL | **UNSAFE** | `tls.connect` encrypts but does not check who the server is. See below |

**`tls.connect` does not authenticate the server.** Reading
`compiler/backend/x86_64/prod_ext/tls.s` shows that the TLS 1.3 client skips the
Certificate and CertificateVerify messages, and the TLS 1.2 client does not check the
ServerKeyExchange signature. Nothing checks the certificate chain or the host name.
Anyone on the network path can impersonate the server. This predates the builtins and
has not been changed. It was found by reading the code, not by an attack test. Use
`SSL_*` for anything that matters.

## Operating system and concurrency

| Feature | State | Evidence or gap |
|---|---|---|
| signal, sigprocmask, signalfd | DONE | Builtin |
| sigaction with flags | MISSING | |
| Threads, mutexes, channels, atomics | DONE | (t) `sync` module |
| Read-write lock, condition variable, semaphore | MISSING | (t) |
| Memory orderings for atomics | MISSING | One ordering |
| Per-thread errno | PARTIAL | (t) in static programs; not in linked ones |
| Pipes, eventfd, shared memory | MISSING | |
| Processes | PARTIAL | `os.fork`, `exec`, `execOutput`, `kill`; no `waitpid` |

## Time, files, mathematics

| Feature | State | Evidence or gap |
|---|---|---|
| Clocks, localtime_r, strftime | DONE | Builtin |
| mktime, strptime, timerfd | MISSING | |
| openat, read, write, pread, pwrite, lseek, fsync, stat, fstat, mkdirat, unlinkat | DONE | Builtin, tested |
| Rename, list folder | DONE | Existing `fs` functions |
| Locks, inotify, sendfile, symbolic links | MISSING | |
| sqrt, sin, cos, tan, pow, exp, log and similar | DONE | (t) some |
| erf, gamma, hyperbolic functions, fma | MISSING | |

## Tooling

| Feature | State | Evidence or gap |
|---|---|---|
| Debug information (DWARF) | MISSING | (t) no `-g` |
| Address, memory or thread sanitizer | MISSING | Overflow and bounds checks are built in |
| Fuzzing | PARTIAL | Only for the builtins: `tests/libc_ext` |
| Benchmarks | PARTIAL | `tests/libc_ext/bench.c`, `echo.c` |

## What to do next

1. Authenticate the server in `tls.connect`, or make it refuse to connect by default.
2. Report unknown attributes instead of ignoring them.
3. `sizeof`, alignment, unions and `mmap`: the largest gaps for systems code.
4. An aarch64 version of the builtins.
