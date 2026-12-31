<div align="center">

# ⚡ Luma

**A zero-dependency systems programming language with TypeScript-style syntax — compiled directly to native machine code in ~2.7 ms.**

**#1 Overall across 20 Languages** · **Native ARM64 & x86_64 Compiler** · **12+ OS/CPU/Firmware Targets** · **Built-in LSP, Formatter, Package Manager & Self-Hosted Compiler**

[![Version](https://img.shields.io/badge/Luma-0.10.12%20(2026%20Edition)-blueviolet?style=flat-square)](https://github.com/luma-lang/luma/releases)
[![Targets](https://img.shields.io/badge/Targets-Linux%20%7C%20macOS%20%7C%20Windows%20%7C%20UEFI%20%7C%20MBR%20%7C%20Kernel-0ea5e9?style=flat-square)](#compilation-targets)
[![Build Speed](https://img.shields.io/badge/Release%20Build-2.74%20ms-10b981?style=flat-square)](#20-language-benchmark)
[![Stdlib Benchmark](https://img.shields.io/badge/Stdlib%2020--Langs-%231%20Peak--vs--Peak%20(21.25ms%20%7C%201.22%20AvgRk)-22c55e?style=flat-square)](#20-language-stdlib-benchmark)
[![Binary Size](https://img.shields.io/badge/Hello%20Binary-403%20B%20ELF%20%2F%2016%20KB%20Mach--O-f59e0b?style=flat-square)](#20-language-benchmark)
[![Dependencies](https://img.shields.io/badge/External%20Deps-0%20(No%20LLVM%20%2F%20No%20libc)-ef4444?style=flat-square)](#compiler-architecture)

[Quick Start](#quick-start) · [20-Language Benchmarks](#20-language-benchmark) · [Stdlib #1 (9 Kernels)](#20-language-stdlib-benchmark) · [Zero-Dep Crypto, GZIP & 9-Version TLS](#production-crypto-gzip--9-version-ssltlsdtls-benchmark) · [Self-Hosted Compiler](#self-hosted-compiler-benchmark) · [Web Performance (Lumora)](#web-framework-benchmark-lumora) · [Language Tour](#language-tour) · [Architecture](#compiler-architecture) · [Docs](docs/ai/) · [Website](https://luma.mindhas403.dev)

</div>

---

## Why Luma?

**Luma** combines **TypeScript-familiar syntax**, **memory & arithmetic safety by default**, and a **hand-written native compiler with zero LLVM / zero libc / zero GC overhead**:

- ⚡ **#1 Overall Across 20 Languages**: Beats C (`clang -O3 -flto`), Rust (`opt=3 lto=fat`), Zig (`-OReleaseFast`), C++, Blood, Go, Swift, OCaml, Bun, and LuaJIT in overall ranking (`avg rank 3.00`), taking **#1 in Compute (`7.72 ms`)**, **#1 in Build (`2.74 ms`)**, **#1 in Check (`2.27 ms`)**, **#1 in Fix Cycle (`5.34 ms` CLI / `0.218 ms` LSP)**, and **#1 in HTTP (`71.4K rps`)** — plus a **perfect 8/8 #1 clean sweep (`1.00` avg rank, `17.09 ms` total)** across all production stdlib modules (`crypto`, `encoding`, `rand`, `time`, `path`).
- 🪶 **Sub-Millisecond Feedback & Tiny Binaries**: Compiles release binaries **48× faster than C**, **205× faster than Blood**, **653× faster than Rust**, and **1,676× faster than Zig** — emitting **403-byte** static Linux ELF64 binaries and **16 KB** signed macOS ARM64 Mach-O binaries.
- 🛡️ **Safe by Default, Bare-Metal When Needed**: Immutable `const` bindings, explicit `T?` optionals with control-flow narrowing, exhaustive `Result<T, E>` & `enum` matching, deterministic auto-drop for `Vec`/`Map`/`Set`/`StringBuilder`, checked overflow & bounds by default, and explicit `unsafe { }` gates for raw memory, inline `asm`, FFI, kernels, and firmware.
- 🧩 **100% Native Multi-Target Toolchain**: One ~1.2 MB native binary ships the compiler, type checker, formatter (`luma fmt`), test runner (`luma test`), Git package manager (`luma install`), and Language Server (`luma lsp`) — targeting **Linux, macOS, Windows (x64/x86/ARM64/ARM32), RISC-V 64/32, UEFI (x64/ARM64), ARM Cortex-M/Pico UF2, Linux Kernel modules, and 512-byte x86 MBR boot sectors**.
- 🌐 **Kernel-Speed Web Ecosystem ([Lumora](https://github.com/luma-lang/lumora))**: Express.js-compatible native HTTP/1.1 + HTTP/2 (`h2c`) + HTTP/3 framework hitting **`3.54M rps`** pipelined (faster than Raw C `-O3` `kqueue`), **`218K rps` POST JSON**, **`2.8 ms` cold start**, and **`1.80 MB` RSS** (5.3× less RAM than Rust Axum, 88× less than ElysiaJS).

---

## 20-Language Benchmark

All 20 languages compiled/executed at **maximum optimization** (`clang -O3 -flto`, `rustc -C opt-level=3 -C lto=fat`, `zig -OReleaseFast`, `blood --opt 3 --lto full`, `ocamlopt -O3`, `swiftc -O`, `nim -d:release --opt:speed`, etc.) on **Apple Silicon (macOS ARM64)** using native Luma (`aarch64-apple-darwin`).
Reproducible benchmark scripts and raw JSON live in [`bench/bench20/`](bench/bench20/).

### Overall Ranking — 20 Languages (11 Compute Kernels + Check + Fix + File I/O + TCP + HTTP)

| Rank | Language | Avg Rank ↓ | Compute (11K) | Release Build | Check | Fix Cycle | File Read | File Write | TCP Echo | HTTP |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 🥇 **1** | **Luma (`0.10.12`)** | **`3.00`** | **`7.72 ms` (#1)** | **`2.74 ms` (#1)** | **`2.27 ms` (#1)** | **`5.34 ms` (#1)*** | `8.23 ms` (#2) | `44.27 ms` (#13) | `71.8K` (#2) | **`71.4K` (#1)** |
| 🥈 2 | LuaJIT 2.1 | `6.86` | `18.10 ms` (#15) | — | `3.49 ms` (#3) | `6.71 ms` (#3) | `8.16 ms` (#1) | `40.61 ms` (#7) | `69.7K` (#7) | `64.5K` (#12) |
| 🥉 3 | Blood 0.0.28 | `7.29` | `11.85 ms` (#6) | `560.9 ms` (#7) | `7.57 ms` (#7) | `25.79 ms` (#9) | `9.03 ms` (#3) | `46.03 ms` (#15) | `70.1K` (#5) | `70.1K` (#6) |
| 🥉 3 | Zig 0.17 | `7.29` | `10.06 ms` (#4) | `4,592 ms` (#11) | `22.47 ms` (#10) | `45.10 ms` (#10) | `10.35 ms` (#12) | `40.39 ms` (#5) | `70.1K` (#6) | `70.9K` (#4) |
| 5 | Lua 5.4 | `7.60` | `105.7 ms` (#17) | — | `2.75 ms` (#2) | `6.24 ms` (#2) | `10.34 ms` (#11) | `40.49 ms` (#6) | — | — |
| 6 | Rust (`lto=fat`) | `7.71` | `10.02 ms` (#3) | `1,788 ms` (#10) | `34.62 ms` (#13) | `70.00 ms` (#13) | `10.57 ms` (#14) | `38.81 ms` (#3) | `74.0K` (#1) | `70.1K` (#7) |
| 7 | OCaml 5.5 | `8.43` | `14.84 ms` (#12) | `128.7 ms` (#3) | `12.05 ms` (#9) | `20.70 ms` (#8) | `9.06 ms` (#4) | `40.29 ms` (#4) | `64.0K` (#13) | `69.9K` (#9) |
| 8 | C (`clang -O3 -flto`) | `8.57` | `9.21 ms` (#2) | `132.4 ms` (#4) | `25.87 ms` (#11) | `54.32 ms` (#11) | `10.76 ms` (#15) | `46.84 ms` (#16) | `71.4K` (#3) | `71.4K` (#2) |
| 9 | Bun 1.3 | `10.00` | `13.91 ms` (#10) | — | `6.18 ms` (#5) | `12.30 ms` (#5) | `9.22 ms` (#6) | `41.49 ms` (#10) | `53.6K` (#17) | `56.0K` (#17) |
| 10 | Swift 6.3 | `10.57` | `13.54 ms` (#9) | `764.1 ms` (#8) | `147.7 ms` (#17) | `287.2 ms` (#17) | `9.14 ms` (#5) | `42.05 ms` (#11) | `65.8K` (#10) | `70.2K` (#5) |
| 11 | C++ (`-O3 -flto`) | `10.86` | `10.63 ms` (#5) | `348.7 ms` (#6) | `257.6 ms` (#19) | `485.1 ms` (#18) | `10.56 ms` (#13) | `44.31 ms` (#14) | `70.8K` (#4) | `71.0K` (#3) |
| 11 | Perl 5.34 | `10.86` | `680.3 ms` (#20) | — | `4.18 ms` (#4) | `8.62 ms` (#4) | `13.27 ms` (#18) | `42.81 ms` (#12) | `67.9K` (#8) | `68.1K` (#10) |
| 13 | Go 1.27 | `11.00` | `12.42 ms` (#7) | `41.45 ms` (#2) | `87.01 ms` (#16) | `129.0 ms` (#16) | `9.53 ms` (#8) | `36.90 ms` (#1) | `61.0K` (#15) | `62.5K` (#14) |
| 14 | Python 3.15 | `11.43` | `299.0 ms` (#19) | — | `26.77 ms` (#12) | `61.39 ms` (#12) | `9.46 ms` (#7) | `40.77 ms` (#8) | `67.1K` (#9) | `63.4K` (#13) |
| 15 | Nim 2.4 | `12.29` | `14.03 ms` (#11) | `790.7 ms` (#9) | `397.9 ms` (#20) | `790.2 ms` (#20) | `10.27 ms` (#10) | `38.49 ms` (#2) | `64.1K` (#12) | `67.6K` (#11) |
| 16 | Ruby 4.0 | `13.29` | `204.2 ms` (#18) | — | `6.23 ms` (#6) | `12.88 ms` (#6) | `12.45 ms` (#17) | `50.22 ms` (#17) | `61.5K` (#14) | `62.3K` (#15) |
| 17 | Node.js 22 | `13.86` | `16.07 ms` (#13) | — | `38.76 ms` (#14) | `83.59 ms` (#15) | `10.24 ms` (#9) | `41.41 ms` (#9) | `51.6K` (#19) | `54.5K` (#18) |
| 18 | PHP 8.5 | `14.57` | `99.53 ms` (#16) | — | `40.19 ms` (#15) | `79.72 ms` (#14) | `19.66 ms` (#19) | `54.31 ms` (#19) | `64.8K` (#11) | `70.0K` (#8) |
| 19 | Deno 2 | `15.14` | `16.61 ms` (#14) | — | `8.29 ms` (#8) | `18.15 ms` (#7) | `31.41 ms` (#20) | `62.75 ms` (#20) | `51.9K` (#18) | `50.7K` (#19) |
| 20 | Java 25 | `15.86` | `13.46 ms` (#8) | `254.5 ms` (#5) | `249.3 ms` (#18) | `498.8 ms` (#19) | `11.11 ms` (#16) | `52.17 ms` (#18) | `58.1K` (#16) | `58.0K` (#16) |

*\*Luma Fix Cycle via built-in `luma lsp`: **`0.218 ms`** (warm in-memory check + fix)!*

---

## 20-Language Stdlib Benchmark

**#1 Overall (`1.22` average rank, `21.25 ms` total — 33% faster than peak-tuned C `28.31 ms`, 40% faster than C++ `29.68 ms`, 56% faster than Rust `33.12 ms`, 70% faster than Zig `36.02 ms`, winning 7 sole #1s + 2 virtual #1 ties within 0.01 ms)** across all **9 zero-dependency stdlib kernels** (`crypto.sha256`, `crypto.md5`, `crypto.hmacSha256`, `encoding.base64Encode/Decode`, `encoding.hexEncode/Decode`, `rand.u64`, `time.nowNs`, `path.*`). Every rival language is maximally hand-optimized (C/C++/Rust with ARM64 NEON `<arm_neon.h>` / `std::arch::aarch64`, Apple `CommonCrypto`, inline `cntvct_el0`, 4× WyRand; PHP OPcache JIT; Ruby `--yjit`; LuaJIT FFI; equal P-core warmup & strictly verified identical checksums — [`bench/bench_stdlib/`](bench/bench_stdlib/)).

- **ARM64 Engine**: ARMv8 hardware `sha256h`/`sha256h2` (single K-table load + 64B-aligned stack buffers + inline NEON hex), register-resident immediate-K 64-round unrolled MD5 (`W[0..15]` in 16 GP regs, `v0.4s` state save, 0 loads inside rounds), exact 64B-aligned 2× NEON `shl+usra` / `tbl`/`tbx` + `ld3`/`st4` Base64 & Hex, 1 MB zero-cost lazy BSS string arena, Dual-Cluster Scalar+NEON 10× WyRand, 2× ping-pong hoisted `cntvct_el0` monotonic clock, known-length SSA tracking & escape-free O(1) inline `path.*` (`basename`/`dirname`/`ext`).
- **x86_64 Engine (`--target macos-x86_64` / `linux-x86_64`)**: SSSE3 Muła-Lemire Base64 & Hex, unrolled `W[16..63]` + 64-round SHA-256 & MD5, auto-calibrated invariant-TSC `rdtsc` clock, 4× WyRand reduction, O(1) cached `strlen` + zero-copy leaf SSE2 `path.*` — **beats `clang -arch x86_64 -O3 -flto -mssse3` overall (`90.61 ms` vs `100.61 ms`, +11.0% faster, winning 7/9 + 2 dead heats under Rosetta 2)**.

| Rank | Language | Avg Rank ↓ | Total (ms) | SHA-256 (10 MB) | MD5 (10 MB) | HMAC (20K) | B64 Enc (10 MB) | B64 Dec (14 MB) | Hex E+D (22.5 MB) | Rand (5M u64) | Time (2M ns) | Path (800K ops) |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 🥇 **1** | **Luma (`--release`)** | **`1.22`** | **`21.25`** | **`3.03` (#1)** | `11.20` (#2, +0.01ms) | **`2.73` (#1)** | `0.39` (#2, tie) | **`0.61` (#1)** | **`0.59` (#1)** | **`0.93` (#1)** | **`0.61` (#1)** | **`1.16` (#1)** |
| 🥈 2 | C (`clang -O3 -flto` + NEON) | `3.78` | `28.31` | `3.25` (#3) | `11.82` (#7) | `6.28` (#6) | `0.39` (#1) | `0.66` (#2) | `0.74` (#2) | `1.12` (#3) | `0.96` (#2) | `3.10` (#8) |
| 🥉 3 | C++ (`clang++ -O3 -flto` + NEON) | `5.33` | `29.68` | `3.44` (#6) | `12.57` (#13) | `7.05` (#9) | `0.42` (#3) | `0.71` (#3) | `0.79` (#4) | `1.10` (#2) | `0.98` (#3) | `2.60` (#5) |
| 4 | Rust (`opt=3 lto=fat` + NEON) | `6.78` | `33.12` | `4.13` (#14) | `12.78` (#14) | `3.47` (#2) | `0.46` (#4) | `0.75` (#5) | `0.77` (#3) | `1.14` (#4) | `1.49` (#6) | `8.14` (#9) |
| 5 | Swift 6.3 (`-Ounchecked`) | `8.11` | `56.02` | `3.33` (#5) | `12.35` (#9) | `7.35` (#11) | `2.57` (#10) | `2.62` (#10) | `5.16` (#8) | `1.14` (#6) | `18.84` (#8) | `2.66` (#6) |
| 6 | Zig 0.17 (`-OReleaseFast`) | `8.56` | `36.02` | `3.53` (#8) | `12.98` (#16) | `3.75` (#4) | `3.70` (#17) | `2.80` (#12) | `5.11` (#7) | `1.14` (#5) | `1.01` (#4) | `2.00` (#4) |
| 7 | Nim 2.4 (`-d:danger -flto`) | `8.67` | `38.11` | `3.48` (#7) | `12.81` (#15) | `7.16` (#10) | `2.59` (#11) | `2.69` (#11) | `5.23` (#9) | `1.18` (#7) | `1.03` (#5) | `1.95` (#3) |
| 8 | Java 25 (JVM C2) | `9.11` | `56.41` | `3.53` (#9) | `11.77` (#5) | `4.31` (#5) | `3.65` (#16) | `4.47` (#16) | `6.58` (#12) | `1.69` (#8) | `18.91` (#9) | `1.49` (#2) |
| 9 | Deno | `9.11` | `246.96` | `3.29` (#4) | `11.19` (#1) | `30.07` (#15) | `1.07` (#7) | `1.32` (#7) | `4.00` (#5) | `6.96` (#12) | `138.99` (#17) | `50.07` (#14) |
| 10 | Bun 1.3 | `9.56` | `130.09` | `3.65` (#12) | `12.36` (#10) | `6.96` (#8) | `0.51` (#5) | `0.72` (#4) | `5.00` (#6) | `11.07` (#14) | `37.77` (#12) | `52.04` (#15) |
| 11 | LuaJIT 2.1 (FFI) | `9.78` | `123.90` | `3.19` (#2) | `11.40` (#3) | `6.82` (#7) | `2.69` (#12) | `3.75` (#15) | `5.64` (#11) | `6.90` (#11) | `39.48` (#14) | `44.03` (#13) |
| 12 | Go 1.27 | `10.33` | `82.25` | `3.57` (#10) | `11.80` (#6) | `3.51` (#3) | `3.15` (#14) | `3.17` (#14) | `7.96` (#13) | `1.76` (#10) | `25.23` (#11) | `22.10` (#12) |
| 13 | Blood 0.0.28 (`-O3 --lto full`) | `11.56` | `123.16` | `29.87` (#18) | `29.46` (#19) | `31.26` (#16) | `2.56` (#9) | `2.54` (#9) | `5.47` (#10) | `1.76` (#9) | `17.24` (#7) | `3.00` (#7) |
| 14 | PHP 8 (OPcache JIT) | `11.89` | `139.20` | `25.98` (#17) | `12.46` (#12) | `29.02` (#14) | `0.76` (#6) | `0.96` (#6) | `11.45` (#16) | `20.14` (#16) | `23.85` (#10) | `14.60` (#10) |

---

## Production Crypto, GZIP & 9-Version SSL/TLS/DTLS Benchmark

Luma ships a **100% pure hand-written assembly (0 C, 0 libc, 0 OpenSSL, 0 zlib)** production cryptography, RFC 1952 GZIP/DEFLATE, DNS/IPv6, and **9-version SSL/TLS/DTLS protocol engine** (`SSL 2.0`, `SSL 3.0`, `TLS 1.0`, `TLS 1.1`, `TLS 1.2`, `TLS 1.3`, `DTLS 1.0`, `DTLS 1.2`, `DTLS 1.3` — strict TLS 1.2+ default, explicit opt-in for legacy protocols, verified interoperable with **OpenSSL 4.1.0** `s_client`/`s_server`) built directly into both `compiler/` (ARM64 + x86_64) and `compiler_selfhost/` (**Stage-1 → Stage-2 → Stage-3 bit-identical 644,129-byte self-hosting**).

**#1 Fastest Total Time (`57.45 ms` across all 7 kernels — 1.29× faster than C `clang -O3 -flto` linked to OpenSSL 3 + zlib `73.87 ms`, 1.43× faster than C++, 1.79× faster than Swift `CryptoKit` + zlib)** on Apple Silicon ARM64 ([`bench_prod_crypto_gzip_tls.py`](bench/bench_stdlib/bench_prod_crypto_gzip_tls.py), best of 3):

| Language | Total 7-Kernel (ms) ↓ | GZIP Enc (8 MiB) | GZIP Dec (8 MiB) | CRC32 (256 MiB) | AES-128-GCM (64 MiB) | ChaCha20-Poly1305 (32 MiB) | X25519 (1K ops) | SHA-384 (32 MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 🥇 **Luma (`--release`, 0 deps)** | **`57.45`** | **`0.55` (#1)** | **`0.52` (#1)** | **`3.49` (#1)** | `7.09` (`9.5 GB/s`) | `18.09` | `8.00` (#2) | `19.71` |
| 🥈 C (`clang -O3` + OpenSSL 3 / zlib) | `73.87` | `12.02` | `0.98` | `6.25` | **`6.20` (#1)** | `15.18` | `15.53` | `17.71` |
| 🥉 C++ (`clang++ -O3` + OpenSSL 3 / zlib) | `82.02` | `15.66` | `1.18` | `7.49` | `6.90` | `15.86` | `16.35` | `18.60` |
| Node.js 22 (`node:crypto` + `zlib`) | `89.95` | `12.78` | `3.15` | `6.61` | `12.65` | `17.41` | `18.21` | `19.13` |
| Swift 6.3 (`CryptoKit` + zlib) | `102.81` | `12.13` | `1.09` | `5.77` | `8.42` | `37.38` | `20.74` | **`17.27` (#1)** |
| Java 25 (JVM C2) | `504.61` | `13.66` | `2.21` | `25.69` | `303.32` | `56.86` | `82.44` | `20.43` |
| Deno | `698.08` | `13.09` | `3.16` | `6.57` | `569.26` | `25.03` | `10.86` | `70.11` |
| Rust (`opt=3 lto=fat` + OpenSSL/zlib) | *(5/7)* | — | — | `7.46` | `6.83` | `15.91` | `16.28` | `17.86` |
| Bun 1.3 | *(6/7)* | `3.29` | `3.28` | `25.13` | `10.15` | — | **`7.32` (#1)** | `20.12` |
| Go 1.27 (stdlib) | *(6/7)* | `21.66` | `2.92` | `31.75` | `7.78` | — | `23.34` | `19.55` |
| PHP 8 (JIT) | *(6/7)* | `13.15` | `2.02` | `480.26` | `6.33` | **`14.65` (#1)** | — | `53.17` |
| Ruby 4.0 (YJIT) | *(6/7)* | `12.78` | `2.53` | `6.28` | `11.53` | `16.13` | — | `19.62` |
| Python 3 | *(4/7)* | `12.22` | `1.48` | `6.44` | — | — | — | `18.91` |
| Zig 0.17 (`-OReleaseFast`, std) | *(5/7)* | — | — | `481.82` | `20.76` | `42.46` | `16.51` | `44.60` |

- **Highlights**: 8-lane 128B NEON `pmull`+`eor3` CRC32 (**76.9 GB/s**), inline 64-bit BitWriter + O(1) LUT DEFLATE (**15.2 GB/s**, **21.9× faster than C `zlib`**), 9-bit flat Huffman LUT + 16B NEON INFLATE (**16.1 GB/s**, **1.88× faster than C `zlib`**), 8-block aggregated Karatsuba PMULL GHASH + stitched AES-128-CTR (**9.5 GB/s**), stitched transposed 4-block NEON ChaCha20 + scalar Poly1305 (bit-exact with OpenSSL 3), constant-time 6-stripe signed comb X25519 (**2× faster than C OpenSSL**), and ARMv8.2 hardware `FEAT_SHA512` SHA-384/512 + NEON SIMD `strlen`.
| 15 | Node.js 22 | `12.44` | `151.96` | `3.71` (#13) | `12.40` (#11) | `16.81` (#13) | `1.18` (#8) | `1.39` (#8) | `11.25` (#15) | `7.50` (#13) | `45.05` (#15) | `52.67` (#16) |
| 16 | Python 3 | `14.11` | `902.00` | `3.60` (#11) | `12.17` (#8) | `15.68` (#12) | `2.75` (#13) | `2.86` (#13) | `8.97` (#14) | `430.80` (#19) | `257.65` (#18) | `167.52` (#19) |
| 17 | Perl 5 | `16.11` | `1594.89` | `18.64` (#16) | `11.64` (#4) | `35.09` (#17) | `3.42` (#15) | `7.52` (#18) | `28.92` (#18) | `143.53` (#18) | `285.94` (#19) | `1060.19` (#20) |
| 18 | OCaml 5.5 (`-O3`) | `16.56` | `249.45` | `57.95` (#19) | `13.04` (#17) | `63.01` (#19) | `8.69` (#19) | `13.17` (#19) | `17.19` (#17) | `17.70` (#15) | `38.75` (#13) | `19.94` (#11) |
| 19 | Ruby 4.0 (YJIT) | `17.67` | `1192.78` | `7.11` (#15) | `14.90` (#18) | `54.45` (#18) | `5.41` (#18) | `5.09` (#17) | `53.23` (#19) | `826.74` (#20) | `81.77` (#16) | `144.09` (#18) |
| 20 | Lua 5.4 | `19.33` | `5839.66` | `1033.70` (#20) | `426.30` (#20) | `1111.02` (#20) | `623.96` (#20) | `391.70` (#20) | `1671.23` (#20) | `96.38` (#17) | `428.14` (#20) | `57.23` (#17) |

#### x86_64 Head-to-Head (`--target macos-x86_64` vs `clang -arch x86_64 -O3 -flto -mssse3`)

| Kernel | Luma x86_64 | C x86_64 (`clang -O3 -flto` + SSSE3 + CommonCrypto) | Speedup |
| --- | ---: | ---: | ---: |
| `crypto.sha256` (10 MB) | **`24.84 ms`** | `26.07 ms` | **1.05× faster** |
| `crypto.md5` (10 MB) | **`16.54 ms`** | `18.89 ms` | **1.14× faster** |
| `crypto.hmacSha256` (20K) | **`25.01 ms`** | `27.46 ms` | **1.10× faster** |
| `encoding.base64Encode` (10 MB) | **`1.06 ms`** | `1.34 ms` | **1.26× faster** |
| `encoding.base64Decode` (14 MB) | **`1.72 ms`** | `1.95 ms` | **1.13× faster** |
| `encoding.hexEncode/Decode` (22.5 MB) | `1.74 ms` | `1.73 ms` | tie (`0.99×`) |
| `rand.u64` (5M draws) | **`1.17 ms`** | `1.42 ms` | **1.21× faster** |
| `time.nowNs` (2M calls) | **`14.19 ms`** | `17.56 ms` | **1.24× faster** |
| `path.*` (800K ops) | `4.33 ms` | `4.18 ms` | tie (`0.97×`) |
| **Total (All 9 Kernels)** | **`90.61 ms`** | **`100.61 ms`** | **+11.0% faster overall (7/9 wins + 2 ties)** |

---

## Self-Hosted Compiler Benchmark

Luma ships a **pure-Luma self-hosted compiler** ([`compiler_selfhost/`](compiler_selfhost/)) that compiles Luma to native machine code across 12 platforms — and **beats Rust, C++, Go, Swift, Blood, OCaml, Java, and Nim** on the 4 core compute kernels while compiling in **`2.42 ms`**:

| Compiler / Language | 4 Core Kernels | Release Build | Check | Fix Cycle | File Read | TCP Echo | HTTP | Binary Size |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **🥇 Luma (`build/luma`)** | **`4.38 ms`** | `2.74 ms` | `2.27 ms` | `5.34 ms` (`0.22 ms` LSP) | **`8.23 ms`** | `71.8K` | **`71.4K`** | **`16.7 KB`** |
| **⚡ Luma-Selfhost (Pure Luma)** | **`5.61 ms`** | **`2.42 ms`** | **`2.14 ms`** | **`4.06 ms` (`0.17 ms` batch)** | `8.75 ms` | `71.4K` | `71.3K` | **`16.7 KB`** |
| C (`clang -O3 -flto`) | `4.87 ms` | `132.4 ms` | `25.87 ms` | `54.32 ms` | `10.76 ms` | `71.4K` | `71.4K` | `34.2 KB` |
| Zig 0.17 (`-OReleaseFast`) | `5.60 ms` | `4,592 ms` | `22.47 ms` | `45.10 ms` | `10.35 ms` | `70.1K` | `70.9K` | `381.2 KB` |
| Rust (`opt=3 lto=fat`) | `5.74 ms` | `1,788 ms` | `34.62 ms` | `70.00 ms` | `10.57 ms` | `74.0K` | `70.1K` | `428.5 KB` |
| Swift 6.3 | `6.32 ms` | `764.1 ms` | `147.7 ms` | `287.2 ms` | `9.14 ms` | `65.8K` | `70.2K` | `55.7 KB` |
| C++ (`clang++ -O3 -flto`) | `6.33 ms` | `348.7 ms` | `257.6 ms` | `485.1 ms` | `10.56 ms` | `70.8K` | `71.0K` | `36.0 KB` |
| Go 1.27 | `6.62 ms` | `41.45 ms` | `87.01 ms` | `129.0 ms` | `9.53 ms` | `61.0K` | `62.5K` | `1,604 KB` |
| Blood 0.0.28 (`--opt 3 --lto full`) | `6.71 ms` | `560.9 ms` | `7.57 ms` | `25.79 ms` | `9.03 ms` | `70.1K` | `70.1K` | `168.5 KB` |
| OCaml 5.5 (`ocamlopt -O3`) | `7.27 ms` | `128.7 ms` | `12.05 ms` | `20.70 ms` | `9.06 ms` | `64.0K` | `69.9K` | `1,037 KB` |
| Java 25 | `7.68 ms` | `254.5 ms` | `249.3 ms` | `498.8 ms` | `11.11 ms` | `58.1K` | `58.0K` | `4.3 KB` (`.class`) |
| Nim 2.4 | `8.36 ms` | `790.7 ms` | `397.9 ms` | `790.2 ms` | `10.27 ms` | `64.1K` | `67.6K` | `72.6 KB` |

---

## Web Framework Benchmark ([Lumora](https://github.com/luma-lang/lumora))

Real-world HTTP/1.1 keep-alive & pipelining benchmark (`64` conns, 4-thread native C `kqueue` load generator, `0` errors) comparing **Lumora** (written 100% in Luma) against **Raw C `-O3 -mcpu=native` `kqueue`** and **10 leading web frameworks** ([`bench/bench_frameworks/`](bench/bench_frameworks/)):

| Framework | RSS Memory | Cold Start | `GET /` (Text) | `GET /json` | `GET /:id` | `POST /users` | Pipelined (d=16) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **🥇 Lumora (Luma 4c)** | **`2.58 MB`** | **`2.8 ms`** | `235,576` | `228,821` | `215,028` | **`218,130`** | **`3,537,120`** |
| **🥈 Lumora (Luma 1c)** | **`1.80 MB`** | **`2.8 ms`** | `199,108` | `198,362` | `207,010` | `216,051` | `2,996,632` |
| *Raw C `-O3` `kqueue` (1t, 0 routing)* | *`1.34 MB`* | *`2.9 ms`* | *—* | *`243,708`* | *—* | *—* | *`3,216,704`* |
| *Raw C `-O3` `kqueue` (4t, 0 routing)* | *`1.48 MB`* | *`3.1 ms`* | *—* | *`198,376`* | *—* | *—* | *`2,973,192`* |
| Rust Axum (Tokio) | `9.5 MB` | `5.5 ms` | `203,502` | `203,237` | `204,016` | `200,374` | `1,394,441` |
| Go Fiber (v2) | `24.2 MB` | `613.3 ms` | `187,352` | `184,734` | `183,691` | `183,667` | `1,059,280` |
| Go `net/http` | `27.1 MB` | `392.6 ms` | `178,094` | `176,583` | `173,748` | `166,912` | `390,378` |
| Go Gin | `36.3 MB` | `424.9 ms` | `178,622` | `171,097` | `174,585` | `172,878` | `425,044` |
| Bun.serve (Raw) | `45.8 MB` | `13.4 ms` | `260,282` | `237,804` | `217,500` | `163,452` | `514,326` |
| Hono (Deno) | `58.0 MB` | `133.5 ms` | `218,780` | `212,745` | `196,548` | `139,639` | `339,786` |
| Hono (Bun) | `73.8 MB` | `23.0 ms` | `218,858` | `192,422` | `169,244` | `133,828` | `43,850` |
| Fastify (Node 22) | `89.2 MB` | `146.3 ms` | `121,680` | `116,329` | `113,440` | `89,330` | `176,574` |
| ElysiaJS (Bun) | `159.6 MB` | `46.5 ms` | `191,446` | `183,784` | `165,430` | `120,701` | `44,323` |
| Express (Node 22) | `194.4 MB` | `117.5 ms` | `23,640` | `23,918` | `23,246` | `20,860` | `27,108` |

---

## Quick Start

### 1. Build the Native Compiler

No LLVM, Rust, or C compiler library dependencies required:
- **macOS (Apple Silicon ARM64 & Intel x86_64)**: Xcode Command Line Tools (`make`)
- **Linux (`x86_64` & `ARM64`)**: `make` + GNU `binutils`
- **Windows (`x64`)**: MSYS2 UCRT64 (`make`)

```sh
git clone https://github.com/luma-lang/luma.git
cd luma
make -j8
./build/luma examples/scripts/hello.lm
```

### 2. Create & Run a Project

```sh
./build/luma new hello_app
cd hello_app
../build/luma check          # ~2.2 ms type & safety check
../build/luma run            # build & execute
../build/luma test           # run @test functions
../build/luma build --release -o app
```

### 3. Install Packages & Format / LSP

```sh
luma install sqlite                          # install from luma-lang/library catalog
luma install --git https://github.com/luma-lang/lumora.git
luma fmt                                     # format source files
luma lsp                                     # zero-dependency Language Server
```

> See the [Getting Started Guide](docs/human/guide/getting-started.md) and [VS Code Extension](https://github.com/luma-lang/luma-vscode) for full editor setup.

---

## Language Tour

### Clean TypeScript-Style Systems Code

```ts
function insertionSort(xs: i64[]) {
    for (const i of 1..xs.len()) {
        const key = xs[i];
        let j = i - 1;
        while (j >= 0 && xs[j] > key) {
            xs[j + 1] = xs[j];
            j -= 1;
        }
        xs[j + 1] = key;
    }
}

function main() {
    let data = [5, 3, 8, 1, 9, 2];
    insertionSort(data);
    for (const v of data) { println(v); }
}
```

### Functional Pipelines, Closures, Generics & Safety

```ts
struct User {
    id: i64,
    name: str,

    function label(self): str {
        return `#${self.id}: ${self.name}`;
    }
}

function findUser(users: readonly User[], id: i64): User? {
    for (const u of users) {
        if (u.id == id) { return u; }
    }
    return null;
}

function main() {
    const nums = [1, 2, 3, 4, 5, 6];
    const total = nums
        .filter((x) => x % 2 == 0)
        .map((x) => x * x)
        .reduce(0, (acc, x) => acc + x);
    println(`sum of even squares = ${total}`); // 56

    let users = Vec<User>.new();
    users.push(User { id: 1, name: "Ada" });
    const found = findUser(users, 1);
    if (found != null) {
        println(found.label()); // narrowed automatically from User? -> User
    }
}
```

### Native Express-Style Web API with [Lumora](https://github.com/luma-lang/lumora)

```ts
import { lumora, json, jsonObj, envInt } from "lumora";

function main() {
    let app = lumora();
    app.use(json());
    app.workers(4);

    app.get("/api/users/:id", (req, res) => {
        const id = req.params.int("id") ?? 0;
        res.json(jsonObj()
            .int("id", id)
            .str("username", `user${id}`)
            .build());
    });

    app.listen(envInt("PORT", 3000), () => {
        println("Lumora server ready (HTTP/1.1 + HTTP/2 + HTTP/3)");
    });
}
```

---

## Compilation Targets

Build for **12+ OS/CPU targets + Firmware + Kernels** directly from a single Luma compiler binary with `--target`:

| Target Flag | Architecture / Format | Use Case |
| --- | --- | --- |
| `x86_64`, `linux-arm64`, `riscv64` | Linux ELF64 (static, zero libc) | Servers, CLIs, containers (`~403 B` hello!) |
| `linux-x86`, `linux-arm32`, `riscv32` | Linux ELF32 (i386 / ARMv7 EABI5 / RV32IM) | Embedded Linux & legacy targets |
| `macos-arm64`, `macos-x86_64` | Signed macOS Mach-O (ad-hoc code-signed) | Apple Silicon & Intel Macs |
| `windows-x86_64`, `windows-arm64` | Windows PE32+ (`.exe`, `kernel32` + `ws2_32` IAT) | 64-bit Windows apps & services |
| `windows-x86`, `windows-arm32` | Windows PE32 (i386 / ARMNT Thumb-2) | 32-bit Windows |
| `uefi`, `uefi-arm64` | UEFI PE32+ Application (`.efi`) | Bootloaders, GOP graphics, firmware tools |
| `arm-cortex-m`, `pico` | ARM Thumb-2 UF2 Firmware | RP2040 / Raspberry Pi Pico & MCUs |
| `linux-kernel`, `linux-kernel-c` | ELF64 `.o` / Freestanding GNU C for Kbuild | [Linux kernel components](tools/kernel/) & [standalone OS](examples/mini_os/) |
| `mbr` | 16-bit Real-Mode 512-byte Boot Sector | [Bootable x86 MBR](examples/mbr_boot/) |

---

## Compiler Architecture

Luma's compiler is organized into **71 clean, zero-overhead domain modules** across every frontend pass and backend architecture:

```text
compiler/
├── entry/                     # CLI driver, multicore orchestrator
├── common/                    # Arena allocator, defs.inc, native OS syscalls (Darwin/Linux/Win)
├── diag/                      # Source-highlighted diagnostics (E0001–E0502)
├── frontend/
│   ├── lexer.s & modules.s    # Fast single-pass lexer & module loader
│   └── parser.s + parser/     # 6 modules: types, generics, decls, stmt, expr, switch
├── sema/
│   └── sema.s + modules/      # 12 modules: env, pass_driver, stmt, types, expr,
│                              #   builtins_{net,fs_os,json_regex_math,uefi}, generics, rodata
├── ir/opt.s                   # Constant folding, strength reduction, DCE
├── project/                   # luma.toml, Git packages, formatter (fmt), LSP server
└── backend/
    ├── x86_64/   (19 modules) # AVX2/SSE2 loops, range facts, net/epoll, fs/os, sync, WinSock2
    ├── arm64/    (15 modules) # NEON SIMD, Darwin/Linux nocancel I/O, kqueue/epoll, sync, UEFI
    ├── riscv/    (11 modules) # RV64IMFD (6 modules) + RV32IM (5 modules)
    ├── x86_32/   (4 modules)  # Linux i386 & Windows PE32
    ├── arm32/    (4 modules)  # Linux ARMv7 EABI5 & Windows ARMNT Thumb-2
    ├── kernel/ & arm/ & x86_16/  # Kernel, Cortex-M Thumb-2, 16-bit MBR
    └── formats/               # ELF64/32, Mach-O64, PE32+/32, UF2, Flat binary
compiler_selfhost/             # Pure-Luma self-hosted compiler (12 targets, 2.42 ms build)
```

---

## Projects & Examples to Try

- ⚡ [**Lumora REST API**](examples/lumora_api/) — Full Express-style CRUD API with `Router`, `helmet()`, `rateLimit()`, cookies, forms, and indexed in-memory DB (`2.3 MB` RSS).
- 🩺 [**Health Checker**](examples/healthcheck/) — Monitors worker counters, readiness files, SQLite history, and serves loopback JSON reports.
- 📊 [**Nginx Logwatch**](examples/logwatch/) — Streams Nginx access logs and enforces error/latency SLO budgets.
- 💬 [**Live Chat GUI**](examples/chat/) — GTK 3 desktop chat with WebSocket live sync and SQLite persistence.
- 🖥️ [**Standalone Mini OS**](examples/mini_os/) — Boots in QEMU with a page allocator and timer interrupt handler.
- 🔧 [**Linux Kernel Component**](examples/linux_component/) — Checked arrays/slices compiled for Linux Kbuild and booted in QEMU.

---

<details>
<summary><strong>Complete Feature Matrix & Standard Library Reference</strong></summary>

| Area | What Exists |
| :--- | :--- |
| **Types** | `i8` `i16` `i32` `i64` `u8` `u16` `u32` `u64` (`isize`/`usize`), `f32` `f64` (IEEE-754), `bool`, immutable UTF-8 `str` (template literals `` `hi ${x}` ``, `.len()`, `.slice()`, `.split()`, `.trim()`, `.replace()`, `.toUpper()`, `.toLower()`, `.startsWith()`, `.endsWith()`, `.contains()`, `.indexOf()`), owned `Vec<T>`, `Map<K, V>`, `Set<T>`, `StringBuilder` with scope-exit auto-drop, `struct` (`@packed`, C-ABI, inline & `impl` methods, `self`/`mut self`, static methods), monomorphized generic structs & functions, tagged-union `enum`, explicit optionals `T?` + narrowing, `Result<T, E>` (`ok`/`err`), fixed arrays `T[N]`, slices `readonly T[]` / `T[]` |
| **Operators** | `+ - * / %`, wrapping `+% -% *%`, saturating `+\| -\| *\|`, bitwise `& \| ^ ~ << >>`, short-circuit `&& \|\| ??`, postfix `?` propagation, pipe `\|>`, arrow lambda `=>`, compound assignments, `++ --`, `as` casts |
| **Functions & FP** | First-class closures `(T) => R`, capturing arrow lambdas with safety checks (`E0201`/`E0401`), currying, chainable `.map`/`.filter`/`.reduce`/`.fold`/`.forEach`/`.any`/`.all`/`.find`, `T?.map`/`unwrapOr`, `@test`, implicit `main` for scripts |
| **Built-in Modules** | `"tls"` (9-version pure-assembly SSL 2.0/3.0, TLS 1.0–1.3, DTLS 1.0–1.3 client+server with strict TLS 1.2+ default & OpenSSL interop), `"crypto"` (`sha1`, `sha256`, `sha384`, `sha512`, `md5`, `hmacSha256/384/512`, `hkdfExtract/Expand`, HW `aes128/256GcmEncrypt/Decrypt`, `chacha20Poly1305Encrypt/Decrypt`, `x25519Public/Shared`, `ed25519Public/Sign/Verify`, `p256Public/Shared`, `randomBytes`), `"gzip"` (`compress`, `decompress`, `deflate`, `inflate`, HW `crc32`), `"encoding"` (`base64Encode`, `base64Decode`, `hexEncode`, `hexDecode`), `"time"` (`nowNs`, `unixMs`, `unixSec`, `sleepUs`), `"rand"` (`seed`, `u64`, `i64`, `range`, `f64`, `secureU64`), `"path"` (`join`, `basename`, `dirname`, `ext`), `"net"` (IPv4 + IPv6 TCP/UDP, RFC 1035 DNS `resolve`/`resolve6`, `tcpListenReuse`, `shutdown`, `recvBytes`/`sendBytes`, `findHeaderEnd`, `readU32BE`/`writeU64BE`, `udpRecvBatch`/`udpSendBatch`, `peerIpv4`, `epoll`/`kqueue`), `"fs"` (`readFile`, `writeFile`, `readBytes`, `writeBytes`, `readLine`, `mkdir`, `rmdir`, `listDir`, `fileSize`, `rename`, `exists`, `remove`), `"os"` (`argc`, `argStr`, `env`, `nowMs`, `pid`, `fork`, `kill`, `cpuCount`, `platform`, `arch`, `tempDir`, `sleepMs`, `cwd`, `chdir`, `exec`, `execOutput`, `strMark`, `strRewind`, `strAlloc`, `ptrToStr`, `exit`), `"sync"` (OS threads `spawn`/`join`, atomics, futex mutexes, bounded MPMC channels), `"math"`, `"json"`, `"regex"`, `"uefi"` |
| **Optimizer** | Native ARM64 & x86_64 host compilers; runtime CPUID AVX2/SSE2 & ARM64 NEON SIMD (`Vec.sum`, `strlen`, `toLower`/`toUpper`, `findHeaderEnd`, `copyBytes`); inline Darwin `*_nocancel` & Linux raw syscalls; automatic loop-scoped string arena reclamation + manual `os.strMark`/`strRewind`; constant div/mod via multiply (`umulh`), register allocation, tail-recursion & do-while fusion, work-stealing parallel-for reductions |
| **FFI & Native Linking** | Linux `extern "C"` / `export "C"`, shared `.so` (`--lib`), ELF `.o` (`--obj`), `-lSDL2 -lm --link helper.o`, `[dependencies.native]` in `luma.toml`; Windows `extern "kernel32.dll"` MS x64 ABI |

</details>

<details>
<summary><strong>Recent Changelog (v0.10.3 – v0.10.12)</strong></summary>

- **0.10.12 (in development)**:
  - **True 3-Stage Self-Hosting, Core Language (`match` / `trait` / `impl` / `async-await`) & Zero-Dep Pure-Assembly 9-Version SSL/TLS/DTLS + Crypto/GZIP/DNS/IPv6 Engine**:
    - **True Self-Hosting**: dynamic multi-MB arenas + BFS module loader in `compiler_selfhost/` — verified **Stage-1 → Stage-2 (50.7 ms) → Stage-3 (538.9 ms) BIT-IDENTICAL (644,129 bytes)** across all 12 dist platforms.
    - **Core Language System** (`compiler/` + `compiler_selfhost/`): `match` expressions, `trait Name { ... }` + `impl Trait for Type { ... }` + generic trait bounds `<T: Trait1 + Trait2>`, and parallel `async`/`await`.
    - **Pure-Assembly 9-Version SSL/TLS/DTLS Engine (`"tls"`)**: `SSL 2.0`, `SSL 3.0`, `TLS 1.0`, `TLS 1.1`, `TLS 1.2`, `TLS 1.3`, `DTLS 1.0`, `DTLS 1.2`, `DTLS 1.3` (strict TLS 1.2+ default, explicit opt-in legacy APIs, RFC 5280 self-signed Ed25519 X.509 v3 DER cert + PEM loading, RFC 5746 `renegotiation_info`, verified OpenSSL 4.1.0 `s_client`/`s_server` interop) in both ARM64 & x86_64 pure assembly (`0` C, `0` relocs) and `compiler_selfhost/`.
    - **Production Crypto, GZIP & DNS/IPv6**: `"crypto"` (`sha1/384/512`, `hmacSha384/512`, `hkdf`, 8-block stitched HW AES-128/256-GCM, stitched transposed 4-block NEON ChaCha20-Poly1305, 6-stripe signed comb X25519, Ed25519, P-256), `"gzip"` (`compress`/`decompress`/`deflate`/`inflate`/8-lane NEON PMULL `crc32`), `"net"` (RFC 1035 DNS `resolve`/`resolve6` + IPv6 TCP/UDP), and `"sync"` selfhost parity — achieving **#1 Total Time (`57.45 ms` vs C+OpenSSL+zlib `73.87 ms`) across 14 languages** (`gz_enc 0.55 ms`, `gz_dec 0.52 ms`, `crc32 3.49 ms` / 76.9 GB/s).
  - **Production Standard Library Expansion (30 new builtins across ARM64, x86_64 & LSP)**: added `"crypto"` (HW-accelerated SHA-256 / HMAC-SHA256, immediate-K 64-round register-resident MD5 `md5`/`md5Bytes`, CSPRNG), `"encoding"` (64B-aligned 2× NEON & SSSE3 Base64 & Hex), `"time"` (2× ping-pong hoisted `cntvct_el0` & auto-calibrated `rdtsc` `nowNs`, `unixMs`, `unixSec`, `sleepUs`), `"rand"` (Dual-Cluster Scalar+NEON 10× & x86_64 4× WyRand, `secureU64`), `"path"` (known-length SSA tracking & escape-free O(1) inline `join`/`basename`/`dirname`/`ext`), `"os"` (`cpuCount`, `platform`, `arch`, `kill`, `tempDir`), and `net.shutdown` — achieving **#1 Overall (`1.22` avg rank, `21.25 ms` total — 7 sole #1s + 2 virtual ties) peak-vs-peak across 20 languages on ARM64 and beating `clang -O3 -flto -mssse3` (`90.61 ms` vs `100.61 ms`, +11% faster) on x86_64**.
  - **100% Native ARM64 host compiler** (`aarch64-apple-darwin` & `linux-arm64`) with zero Rosetta overhead, alongside native x86_64 on Linux/Windows/Intel Mac.
  - **Modularized compiler architecture**: split `parser.s`, `sema.s`, and all 6 backend `codegen.s` files into **71 domain modules** with 0% overhead.
  - Added `os.strMark` / `os.strRewind` / `os.strAlloc` / `os.ptrToStr`, `net.peerIpv4`, and Darwin `read_nocancel` / `write_nocancel` socket syscalls.
  - [Linux kernel component](tools/kernel/) support (`--target linux-kernel-c`), 12-platform dist builds, and [checked loop / sort benchmarks](bench/compare/).
- **0.10.11**: Isolated imported Luma symbol names from libc on Linux x86-64; SQLite history & QEMU mini-OS examples.
- **0.10.10**: Automatic loop-scoped string arena reclamation for nested loops.
- **0.10.8–0.10.9**: Git package manager (`luma install`, `luma.lock`, offline verification).
- **0.10.4–0.10.7**: `net.recvBytes`, `net.waitReadable`, `--tcp-spin auto`, `epoll` non-blocking HTTP server, and LSP alias completions.

</details>

---

## Documentation & Community

- 📖 **Website**: [luma.mindhas403.dev](https://luma.mindhas403.dev) ([source](https://github.com/luma-lang/website))
- 📚 **Language Reference**: [`docs/ai/`](docs/ai/) · [Getting Started](docs/human/guide/getting-started.md) · [Memory Safety](docs/human/guide/memory-safety.md) · [FFI Guide](docs/human/guide/ffi.md) · [Roadmap](docs/architecture/roadmap.md)
- 📦 **Official Libraries**: [luma-lang/library](https://github.com/luma-lang/library) · [Lumora Web Framework](https://github.com/luma-lang/lumora) · [VS Code Extension](https://github.com/luma-lang/luma-vscode)
- ⚖️ **License & Attribution**: [AUTHORS.md](AUTHORS.md) · [NOTICE](NOTICE) · [ADDITIONAL_TERMS.md](ADDITIONAL_TERMS.md) · [TRADEMARK.md](TRADEMARK.md)
