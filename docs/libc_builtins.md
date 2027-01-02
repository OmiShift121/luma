# C library builtins

On Linux x86-64 these C functions are part of the compiler. Call them inside
`unsafe`, with no `extern "C"` declaration and no import:

```ts
function main() {
    unsafe {
        const fd = socket(2, 2049, 0);          // AF_INET, SOCK_STREAM | SOCK_NONBLOCK
        if (fd < 0) { println(memRead32(__errno_location())); }
        close(fd);
    }
}
```

Other targets report `E0501`. A function, import or `extern` of your own with the
same name takes precedence.

## How a call is compiled

| Program | Where the code comes from |
|---|---|
| Static (the default) | Hand-written assembly in `compiler/backend/x86_64/libc_ext/`. Only the routines a program reaches are added to it. No libc. |
| Linked (`-l...`, `--obj`) | The platform's C library. `SHA1`, `EVP_EncodeBlock`, `RAND_bytes`, `CRYPTO_memcmp` and `luma_snprintf` still use the assembly. |
| Uses an `SSL_*`, `TLS_*` or `ERR_*` function | Linked, and `-lssl -lcrypto` is added automatically. |

Calls follow the System V ABI. A failed system call returns -1 and stores the
positive error number in the calling thread's `__errno_location()`.

## `str` and `ptr`

A `str` is one pointer to bytes that end in a NUL, so it can be passed wherever a
signature below says `str`. It is not a pointer-and-length pair: text with a NUL
inside ends there for these functions. A `ptr` is a plain address, held as an
`i64`. The two do not convert implicitly:

```ts
unsafe function ptrOf(s: str): ptr { let v = s; return memRead(addrOf(v)) as ptr; }
unsafe function text(p: ptr): str { return strstr(p, ""); }   // same bytes, not a copy
```

The `str` from `text` is valid only as long as the memory behind `p`. Free only
what `malloc`, `calloc`, `realloc`, `strdup` or `strndup` returned.

## TLS

`SSL_*` is OpenSSL, not an assembly implementation. Certificate checking is too
easy to get subtly and silently wrong, so the builtins link a maintained library.
The cost: building needs `cc` and the OpenSSL development package on a Linux
x86-64 host, the result is dynamically linked, and `luma test` cannot run it.

OpenSSL does not check the server by default. A client has to ask for it:

```ts
SSL_CTX_set_verify(ctx, 1, 0);                        // SSL_VERIFY_PEER
SSL_CTX_load_verify_locations(ctx, caFile, 0);
SSL_ctrl(ssl, 55, 0, host);                           // server name indication
SSL_set1_host(ssl, host);                             // the name the certificate must have
```

`tests/libc_ext/tls_get.lm` is a complete nonblocking client.

## Limits

- Only Linux x86-64.
- In linked programs, threads that Luma starts share the C library's thread
  block, so `errno` is not separate for each thread there. It is in static ones.
- `getaddrinfo` sorts results by part of RFC 6724, and does not use mDNS or NSS.
- `localtime_r` ignores the leap seconds of the `right/` zones.
- `luma_snprintf` takes its values as 64-bit slots and has no floating point.
- `LUMA_MALLOC_GUARD=1` puts each block next to an unmapped page, to find overruns.
  It is slow and uses much more memory. Programs built with `--release` ignore it.

## Differences from glibc

- With a rule-only `TZ` such as `EST5EDT,M3.2.0,M11.1.0`, glibc applies 1970's
  switch dates to every earlier year, and its rules fail from about year 5.88
  million. Here the rule applies to every year.
- `getaddrinfo` rejects `::1%` and returns 127.0.0.1 once for `localhost`.

## Signatures

<!-- signatures -->
## Allocator

- `calloc(count: u64, size: u64): ptr`
- `realloc(memory: ptr, size: u64): ptr`
- `free(memory: ptr)`
- `malloc_trim(keep: u64): i32`
- `malloc(size: u64): ptr`

## Memory and strings

- `memcpy(to: ptr, from: ptr, size: u64): ptr`
- `memmove(to: ptr, from: ptr, size: u64): ptr`
- `memcmp(a: ptr, b: ptr, size: u64): i32`
- `memmem(text: ptr, size: u64, needle: str, needleSize: u64): ptr`
- `strlen(text: ptr): u64`
- `strcmp(a: ptr, b: ptr): i32`
- `strdup(text: ptr): ptr`
- `strndup(text: ptr, size: u64): ptr`
- `strstr(text: ptr, needle: str): str`
- `strchr(text: str, byte: i32): ptr`
- `strcasecmp(a: ptr, b: str): i32`
- `strncasecmp(a: ptr, b: str, size: u64): i32`
- `CRYPTO_memcmp(a: ptr, b: ptr, size: u64): i32`

## Sockets and files

- `socket(family: i32, kind: i32, protocol: i32): i32`
- `bind(fd: i32, address: ptr, size: u32): i32`
- `listen(fd: i32, backlog: i32): i32`
- `accept4(fd: i32, address: ptr, size: ptr, flags: i32): i32`
- `connect(fd: i32, address: ptr, size: u32): i32`
- `setsockopt(fd: i32, level: i32, name: i32, value: ptr, size: u32): i32`
- `getsockopt(fd: i32, level: i32, name: i32, value: ptr, size: ptr): i32`
- `recv(fd: i32, to: ptr, size: u64, flags: i32): i64`
- `send(fd: i32, from: ptr, size: u64, flags: i32): i64`
- `read(fd: i32, to: ptr, size: u64): i64`
- `close(fd: i32): i32`
- `shutdown(fd: i32, how: i32): i32`
- `write(fd: i32, from: ptr, size: u64): i64`
- `pread(fd: i32, to: ptr, size: u64, offset: i64): i64`
- `pwrite(fd: i32, from: ptr, size: u64, offset: i64): i64`
- `lseek(fd: i32, offset: i64, whence: i32): i64`
- `fsync(fd: i32): i32`
- `openat(folder: i32, path: ptr, flags: i32, mode: u32): i32`
- `mkdirat(folder: i32, path: ptr, mode: u32): i32`
- `unlinkat(folder: i32, path: ptr, flags: i32): i32`
- `stat(path: ptr, out: ptr): i32`
- `fstat(fd: i32, out: ptr): i32`

## epoll

- `epoll_create1(flags: i32): i32`
- `epoll_ctl(ep: i32, op: i32, fd: i32, event: ptr): i32`
- `epoll_wait(ep: i32, events: ptr, max: i32, timeout: i32): i32`

## DNS

- `getaddrinfo(host: ptr, service: ptr, hints: ptr, result: ptr): i32`
- `freeaddrinfo(list: ptr)`

## errno

- `__errno_location(): ptr`

## Signals

- `signal(number: i32, handler: ptr): ptr`
- `sigemptyset(set: ptr): i32`
- `sigaddset(set: ptr, number: i32): i32`
- `sigprocmask(how: i32, set: ptr, old: ptr): i32`
- `signalfd(fd: i32, set: ptr, flags: i32): i32`

## Time

- `clock_gettime(clock: i32, out: ptr): i32`
- `time(out: ptr): i64`
- `localtime_r(seconds: ptr, out: ptr): ptr`
- `strftime(to: ptr, max: u64, format: str, parts: ptr): u64`

## TLS (OpenSSL)

- `TLS_client_method(): ptr`
- `SSL_CTX_new(method: ptr): ptr`
- `SSL_CTX_free(ctx: ptr)`
- `SSL_CTX_ctrl(ctx: ptr, command: i32, number: i64, data: ptr): i64`
- `SSL_CTX_set_verify(ctx: ptr, mode: i32, callback: ptr)`
- `SSL_CTX_load_verify_locations(ctx: ptr, file: str, folder: ptr): i32`
- `SSL_new(ctx: ptr): ptr`
- `SSL_set_fd(ssl: ptr, fd: i32): i32`
- `SSL_set_connect_state(ssl: ptr)`
- `SSL_ctrl(ssl: ptr, command: i32, number: i64, data: ptr): i64`
- `SSL_set1_host(ssl: ptr, host: ptr): i32`
- `SSL_do_handshake(ssl: ptr): i32`
- `SSL_read(ssl: ptr, to: ptr, size: i32): i32`
- `SSL_write(ssl: ptr, from: ptr, size: i32): i32`
- `SSL_get_error(ssl: ptr, result: i32): i32`
- `SSL_free(ssl: ptr)`
- `ERR_clear_error()`

## Digests, encoding and random bytes

- `SHA1(data: ptr, size: u64, out: ptr): ptr`
- `EVP_EncodeBlock(out: ptr, data: ptr, size: i32): i32`
- `RAND_bytes(out: ptr, size: i32): i32`

## Formatting

- `luma_snprintf(out: ptr, size: u64, format: str, args: ptr, count: u64): i32`
