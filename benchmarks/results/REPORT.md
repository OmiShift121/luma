# Benchmark results

Made by `benchmarks/report.py` from the JSON files in this folder. How each number is measured: `benchmarks/README.md`.

## Machine and languages

Apple M4 Max, 12 performance + 4 efficiency cores, 48 GB RAM, L1i 192 KB, L1d 128 KB, L2 16 MB. macOS 26.3.1, macOS-26.3.1-arm64-arm-64bit-Mach-O.

| Language | Version | Flags | Linkage | Path |
|---|---|---|---|---|
| Luma | luma 0.12.0 (5813af4 2027-01-02) | `build --release` | static, no libc | `./build/luma` |
| C (Apple clang) | Apple clang version 21.0.0 (clang-2100.1.1.101) | `-O3 -march=native -flto -Wl,-x` | dynamic libSystem | `/usr/bin/cc` |
| C (clang 22) | Homebrew clang version 22.1.8 | `-O3 -march=native -flto -Wl,-x` | dynamic libSystem | `/opt/homebrew/opt/llvm@22/bin/clang` |
| C++ (clang 22) | Homebrew clang version 22.1.8 | `-std=c++20 -O3 -march=native -flto -Wl,-x` | dynamic libSystem + libc++ | `/opt/homebrew/opt/llvm@22/bin/clang++` |
| Rust | rustc 1.100.0-nightly (bff8e12ff 2026-08-26) | `--edition=2021 -Copt-level=3 -Ctarget-cpu=native -Clto=fat -Ccodegen-units=1 -Cpanic=abort -Cstrip=symbols` | static std, dynamic libSystem | `~/.cargo/bin/rustc` |
| Zig | 0.17.1 | `build-exe -OReleaseFast -fstrip -mcpu=native` | static std, dynamic libSystem | `/opt/homebrew/bin/zig` |
| Go | go version go1.27.1 darwin/arm64 | `build -trimpath -ldflags=-s -w` | static std, dynamic libSystem | `/opt/homebrew/bin/go` |
| Swift | Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3 clang-2100.1.1.101) | `-Ounchecked -wmo` | dynamic Swift runtime | `/usr/bin/swiftc` |
| Nim | Nim Compiler Version 2.4.4 [MacOSX: arm64] | `c -d:danger --opt:speed -d:lto --mm:arc --passC:-march=native --hints:off` | static std, dynamic libSystem | `/opt/homebrew/bin/nim` |
| OCaml | 5.5.2 | `-O3 -unsafe -inline 200 -I +unix unix.cmxa` | static runtime, dynamic libSystem | `/opt/homebrew/bin/ocamlopt` |
| Blood | blood 0.0.28 (#43475fb3, store vintage #b6a0044a) | `build --release --opt 3 --lto full` | static std, dynamic libSystem | `~/.blood/bin/blood` |
| Java (HotSpot) | openjdk version "27" 2026-09-15 | – | JIT runtime | `/opt/homebrew/opt/openjdk/bin/java` |
| Node.js | v22.23.3 | – | JIT runtime | `/opt/homebrew/opt/node@22/bin/node` |
| Bun | 1.3.14 | – | JIT runtime | `~/.bun/bin/bun` |
| Deno | deno 2.9.8 (stable, release, aarch64-apple-darwin) | – | JIT runtime | `/opt/homebrew/bin/deno` |
| LuaJIT | LuaJIT 2.1.1795877850 -- Copyright (C) 2005-2026 Mike Pall. https://luajit.org/ | – | JIT runtime | `/opt/homebrew/bin/luajit` |
| Lua | Lua 5.5.1  Copyright (C) 1994-2026 Lua.org, PUC-Rio | – | interpreter | `/opt/homebrew/bin/lua` |
| Python | Python 3.15.2 | – | interpreter | `/opt/homebrew/bin/python3.15` |
| Ruby (YJIT) | ruby 4.0.7 (2026-09-15 revision 229531a6cf) +PRISM [arm64-darwin25] | – | interpreter + JIT | `/opt/homebrew/opt/ruby/bin/ruby` |
| PHP (JIT) | PHP 8.5.11 (cli) (built: Sep 22 2026 13:32:06) (NTS) | – | interpreter + JIT | `/opt/homebrew/bin/php` |
| Perl | This is perl 5, version 34, subversion 1 (v5.34.1) built for darwin-thread-multi-2level | – | interpreter | `/usr/bin/perl` |
| Tcl | 8.5.9 | – | interpreter | `/usr/bin/tclsh` |
| zsh | zsh 5.9 (arm64-apple-darwin25.0) | – | interpreter | `/bin/zsh` |
| bash | GNU bash, version 3.2.57(1)-release (arm64-apple-darwin25) | – | interpreter | `/bin/bash` |
| awk | awk version 20200816 | – | interpreter | `/usr/bin/awk` |

## All languages, macOS arm64 (native)

Times are medians in milliseconds; lower is better. Binary sizes are stripped bytes. `Kernels` is the program with every test in this table. `fib` is listed apart because Luma rewrites that recursion into a loop. Toolchains without a size are spread over system folders and were not measured.

| Language | Toolchain installed | Hello bytes | Kernels bytes | Startup | Compile 500 functions | Loop | Calls (tak) | Memory/string | Allocator | SHA-1 1 MB | Base64 1 MB | fib |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Luma | 1.09 MB, one file | 16,673 | 33,185 | 0.91 | 4.9 | 63.5 | 0.88 | 4.13 | 4.47 | 0.30 | 0.043 | 0.000 |
| Luma (before) | 1.34 MB, one file | 16,673 | 115,745 | 0.90 | 7.1 | 103 | 2.55 | 60.6 | 17.4 | 2.55 | 0.11 | 0.000 |
| C (Apple clang) | 1,973.4 MB | 33,440 | 34,136 | 0.93 | – | 94.6 | 1.50 | 4.65 | 18.8 | 0.30 | 0.24 | 3.63 |
| C (clang 22) | 1,514.6 MB | 33,440 | 34,128 | 0.96 | 169.4 | 96.4 | 1.86 | 4.71 | 13.0 | 0.30 | 0.46 | 3.58 |
| C++ (clang 22) | 1,514.6 MB | 35,360 | 35,952 | 0.95 | 169.9 | 95.5 | 1.87 | 4.71 | 13.1 | 0.30 | 0.46 | 3.54 |
| Rust | 1,943.9 MB | 302,432 | 319,232 | 1.05 | 2,563.6 | 95.1 | 1.50 | 28.3 | 52.0 | 2.19 | 0.25 | 3.44 |
| Zig | 250.4 MB | 207,240 | 223,736 | 1.17 | 2,755.6 | 96.3 | 1.50 | 4.71 | 24.3 | 0.87 | 0.29 | 3.50 |
| Go | 270.2 MB | 1,571,202 | 1,808,466 | 1.49 | 128.6 | 92.6 | 1.96 | 4.49 | 20.9 | 0.30 | 0.41 | 4.68 |
| Swift | 1,973.4 MB | 50,376 | 56,928 | 1.22 | – | 92.7 | 1.51 | 29.1 | 18.2 | 0.32 | 0.27 | 3.63 |
| Nim | 34.6 MB | 51,016 | 67,864 | 0.96 | – | 94.3 | 1.84 | 4.82 | 17.5 | 0.96 | 0.34 | 5.14 |
| OCaml | 329.2 MB | 316,168 | 1,170,752 | 1.29 | – | 142 | 2.05 | 77.6 | 50.3 | – | – | 7.21 |
| Blood | 248.4 MB | 118,648 | 168,528 | 1.03 | – | 93.2 | 1.51 | 4.33 | 11.0 | 0.30 | 0.084 | 4.60 |
| Java (HotSpot) | 373.7 MB | – | – | 15.69 | – | 69.6 | 1.56 | 23.3 | 4.93 | 0.39 | 0.35 | 3.30 |
| Node.js | 57.9 MB | – | – | 38.44 | – | 1,475 | 4.22 | 4.75 | 13.5 | 0.30 | 0.041 | 13.4 |
| Bun | 63.10 MB, one file | – | – | 7.21 | – | 570 | 3.97 | 4.69 | 20.3 | 0.30 | 0.039 | 7.79 |
| Deno | 125.8 MB | – | – | 8.56 | – | 255 | 3.79 | 47.9 | 13.0 | 2.46 | 0.096 | 11.3 |
| LuaJIT | 2.3 MB | – | – | 1.27 | – | 303 | 4.92 | 24.2 | 59.4 | – | – | 8.55 |
| Lua | 0.9 MB | – | – | 1.29 | – | 482 | 25.3 | 6.13 | 143 | – | – | 59.5 |
| Python | 92.6 MB | – | – | 10.69 | – | 1,954 | 44.7 | 6.27 | 87.3 | 0.30 | 0.24 | 120 |
| Ruby (YJIT) | 118.0 MB | – | – | 24.13 | – | 876 | 7.07 | 4.80 | 143 | 0.30 | 0.35 | 18.5 |
| PHP (JIT) | 125.1 MB | – | – | 36.32 | – | 124 | 17.3 | 4.92 | 19.2 | 0.97 | 0.061 | 40.2 |
| Perl | – | – | – | 1.76 | – | 1,426 | 210 | 4.79 | 66.2 | 0.95 | 0.36 | 523 |
| Tcl | – | – | – | 4.51 | – | 1,900 | 268 | – | 204 | – | – | 692 |
| zsh | – | – | – | 1.69 | – | – | – | – | – | – | – | – |
| bash | – | – | – | 1.04 | – | – | – | – | – | – | – | – |
| awk | – | – | – | 0.83 | – | – | – | – | – | – | – | – |


The table has medians. Languages with a garbage collector do part of their work in a few slow runs, which a median leaves out. Mean time for Base64: Luma 0.0427 ms, Bun 0.0485 ms, Node.js 0.0541 ms, PHP (JIT) 0.0599 ms, Blood 0.0825 ms.

### Compile speed

| Program | Language | Median ms | Min | Max | Runs | CPU/wall | Peak MB |
|---|---|---|---|---|---|---|---|
| small | Luma | 1.5 | 1.4 | 1.6 | 7 | 0.69 | 2.6 |
| small | Luma (before) | 1.6 | 1.5 | 1.7 | 7 | 0.73 | 2.6 |
| small | C (clang 22) | 89.1 | 88.5 | 96.2 | 7 | 1.59 | 51.7 |
| small | C++ (clang 22) | 89.7 | 88.4 | 92.5 | 7 | 1.72 | 54.2 |
| small | Rust | 1,296.0 | 1,291.3 | 1,317.6 | 7 | 1.03 | 193.6 |
| small | Zig | 1,252.7 | 1,239.6 | 1,261.0 | 7 | 1.36 | 158.7 |
| small | Go | 78.7 | 77.2 | 80.1 | 7 | 2.45 | 58.4 |
| medium | Luma | 4.9 | 4.8 | 5.3 | 5 | 0.89 | 6.8 |
| medium | Luma (before) | 7.1 | 6.3 | 8.8 | 5 | 0.92 | 6.7 |
| medium | C (clang 22) | 169.4 | 166.7 | 171.5 | 5 | 6.04 | 59.8 |
| medium | C++ (clang 22) | 169.9 | 169.3 | 182.2 | 5 | 6.02 | 61.9 |
| medium | Rust | 2,563.6 | 2,558.9 | 2,579.4 | 5 | 1.01 | 221.3 |
| medium | Zig | 2,755.6 | 2,751.4 | 2,790.3 | 5 | 1.17 | 237.9 |
| medium | Go | 128.6 | 124.4 | 133.0 | 5 | 3.37 | 120.5 |
| large | Luma | 51.9 | 51.0 | 52.5 | 3 | 0.97 | 83.2 |
| large | Luma (before) | 76.3 | 76.0 | 76.6 | 3 | 0.98 | 83.2 |
| large | C (clang 22) | 1,988.7 | 1,980.1 | 2,008.1 | 3 | 9.93 | 235.7 |
| large | C++ (clang 22) | 1,996.0 | 1,994.9 | 2,010.6 | 3 | 9.89 | 238.3 |
| large | Go | 1,190.1 | 1,168.0 | 1,218.2 | 3 | 5.56 | 1,096.2 |
| large | Zig | 20,646.8 | 20,590.8 | 20,702.9 | 2 | 1.02 | 699.3 |
| large | Rust | 20,139.2 | 20,124.8 | 20,153.7 | 2 | 1.00 | 837.8 |

## Linux arm64 (native CPU, in a virtual machine)

Times are medians in milliseconds; lower is better. Binary sizes are stripped bytes. `Kernels` is the program with every test in this table. `fib` is listed apart because Luma rewrites that recursion into a loop. Toolchains without a size are spread over system folders and were not measured.

| Language | Toolchain installed | Hello bytes | Kernels bytes | Startup | Compile 500 functions | Loop | Calls (tak) | Memory/string | Allocator | SHA-1 1 MB | Base64 1 MB | fib |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Luma | 1.05 MB, one file | 258 | 20,310 | 0.06 | 3.1 | 63.3 | 0.88 | 4.12 | 4.20 | 0.30 | 0.043 | 0.000 |
| Luma (before) | 2.33 MB, one file | 258 | 112,429 | 0.06 | 3.4 | 103 | 2.56 | 61.4 | 23.2 | 2.55 | 0.18 | 0.000 |
| C (gcc) | – | 67,600 | 67,696 | 0.17 | 880.0 | 94.1 | 1.00 | 4.92 | 8.19 | 0.30 | 0.36 | 1.87 |
| C (clang) | – | 67,632 | 67,728 | 0.41 | 112.1 | 94.8 | 1.51 | 4.92 | 8.03 | 0.30 | 0.27 | 3.42 |
| C++ (clang) | – | 67,632 | 67,920 | 0.41 | 124.6 | 96.5 | 1.51 | 4.95 | 7.97 | 0.31 | 0.26 | 3.40 |
| Rust | 4,187.5 MB | 330,000 | 330,000 | 0.22 | 4,420.1 | 95.6 | 1.51 | 28.6 | 22.5 | 2.16 | 0.27 | 3.41 |
| Zig | – | 210,824 | 222,248 | 0.14 | 3,310.1 | 96.9 | 1.51 | 5.46 | 19.1 | 0.88 | 0.38 | 3.49 |
| Go | – | 1,441,976 | 1,638,584 | 0.35 | 147.0 | 97.7 | 1.96 | 4.45 | 27.3 | 0.30 | 0.51 | 4.62 |
| OCaml | – | 477,672 | 1,695,472 | 0.30 | – | 142 | 2.05 | 69.1 | 39.9 | – | – | 4.79 |
| Java (HotSpot) | – | – | – | 13.42 | – | 66.7 | 1.54 | 20.2 | 10.3 | 0.41 | 0.35 | 3.29 |
| Node.js | – | – | – | 44.34 | – | 383 | 4.37 | 4.94 | 14.0 | 0.31 | 0.044 | 13.3 |
| LuaJIT | – | – | – | 0.29 | – | 302 | 5.02 | 35.1 | 61.6 | – | – | 8.38 |
| Lua | – | – | – | 0.34 | – | 467 | 20.3 | 6.63 | 156 | – | – | 56.5 |
| Python | – | – | – | 4.74 | – | 1,732 | 46.8 | 6.84 | 69.7 | 0.30 | 0.72 | 160 |
| Ruby (YJIT) | – | – | – | 23.01 | – | 1,027 | 43.0 | 5.03 | 146 | 0.99 | 0.43 | 120 |
| PHP (JIT) | – | – | – | 5.61 | – | 124 | 21.6 | 4.67 | 15.2 | 1.05 | 0.061 | 46.7 |
| Perl | – | – | – | 0.48 | – | 1,527 | 223 | 4.87 | 76.1 | 0.99 | 0.25 | 545 |
| bash | – | – | – | 0.38 | – | – | – | – | – | – | – | – |
| awk | – | – | – | 0.23 | – | – | – | – | – | – | – | – |


The table has medians. Languages with a garbage collector do part of their work in a few slow runs, which a median leaves out. Mean time for Base64: Luma 0.0426 ms, Node.js 0.0596 ms, PHP (JIT) 0.0603 ms, Perl 0.2573 ms, C++ (clang) 0.2661 ms.

### Compile speed

| Program | Language | Median ms | Min | Max | Runs | CPU/wall | Peak MB |
|---|---|---|---|---|---|---|---|
| small | Luma | 0.6 | 0.6 | 0.7 | 7 | 0.96 | 32.8 |
| small | Luma (before) | 0.5 | 0.5 | 0.7 | 7 | 0.96 | 30.8 |
| small | C (gcc) | 47.3 | 47.1 | 49.2 | 7 | 1.15 | 41.4 |
| small | C (clang) | 42.9 | 42.1 | 44.0 | 7 | 1.28 | 91.2 |
| small | C++ (clang) | 56.1 | 55.6 | 56.9 | 7 | 1.22 | 91.9 |
| small | Rust | 2,658.2 | 2,648.8 | 2,667.0 | 6 | 1.00 | 433.4 |
| small | Zig | 1,659.9 | 1,658.0 | 1,664.9 | 7 | 1.02 | 230.0 |
| small | Go | 75.7 | 68.1 | 81.2 | 7 | 1.44 | 53.9 |
| medium | Luma | 3.1 | 3.1 | 3.2 | 5 | 0.99 | 30.9 |
| medium | Luma (before) | 3.4 | 3.3 | 3.5 | 5 | 0.99 | 28.9 |
| medium | C (gcc) | 880.0 | 877.5 | 881.4 | 5 | 1.24 | 113.8 |
| medium | C (clang) | 112.1 | 111.7 | 116.0 | 5 | 6.62 | 93.2 |
| medium | C++ (clang) | 124.6 | 123.6 | 126.9 | 5 | 6.10 | 95.4 |
| medium | Rust | 4,420.1 | 4,413.7 | 4,429.1 | 4 | 1.00 | 484.8 |
| medium | Zig | 3,310.1 | 3,273.6 | 3,340.4 | 5 | 1.01 | 330.6 |
| medium | Go | 147.0 | 139.0 | 151.9 | 5 | 2.05 | 84.4 |
| large | Luma | 46.8 | 46.6 | 47.2 | 3 | 1.00 | 103.4 |
| large | Luma (before) | 51.6 | 51.4 | 52.3 | 3 | 1.00 | 101.4 |
| large | C (gcc) | 20,465.1 | 20,443.3 | 20,487.0 | 2 | 1.17 | 148.9 |
| large | C (clang) | 1,812.0 | 1,787.6 | 1,861.7 | 3 | 10.77 | 196.0 |
| large | C++ (clang) | 1,809.5 | 1,764.2 | 1,819.9 | 3 | 10.81 | 208.2 |
| large | Rust | 29,908.2 | 29,722.6 | 30,093.7 | 2 | 1.00 | 1,375.8 |
| large | Zig | 21,437.6 | 21,333.7 | 21,541.5 | 2 | 1.00 | 1,053.6 |
| large | Go | 1,751.6 | 1,742.9 | 1,752.6 | 3 | 3.33 | 776.7 |

Versions: Luma: luma 0.12.0 (2027-01-01); C (gcc): cc (Debian 14.2.0-19) 14.2.0; C (clang): Debian clang version 19.1.7 (3+b1); C++ (clang): Debian clang version 19.1.7 (3+b1); Rust: rustc 1.85.1 (4eb161250 2025-03-15) (built from a source tarball); Zig: 0.17.1; Go: go version go1.24.4 linux/arm64; OCaml: 5.3.0; Java (HotSpot): openjdk version "21.0.13.1" 2026-11-17; Node.js: v20.19.2; LuaJIT: LuaJIT 2.1.1737090214 -- Copyright (C) 2005-2025 Mike Pall. https://luajit.org/; Lua: Lua 5.4.7  Copyright (C) 1994-2024 Lua.org, PUC-Rio; Python: Python 3.13.5; Ruby (YJIT): ruby 3.3.14 (2026-11-19 revision f4c37f481b) [aarch64-linux-gnu]; PHP (JIT): PHP 8.4.29 (cli) (built: Dec 17 2026 07:02:15) (NTS); Perl: This is perl 5, version 40, subversion 1 (v5.40.1) built for aarch64-linux-gnu-thread-mult; bash: GNU bash, version 5.2.37(1)-release (aarch64-unknown-linux-gnu); awk: mawk 1.3.4 20250131.

## Linux x86-64

VirtualApple @ 2.50GHz, kernel 6.10.14-linuxkit. **This CPU is emulated (Rosetta), so compare rows with each other, not with native hardware.**

| Language | Linkage | Flags |
|---|---|---|
| Luma | static, no libc | `luma build --release --target x86_64` |
| C (gcc) | dynamic glibc + libcrypto | `gcc -O3 -march=native -flto -s` |
| C (gcc, static) | static glibc + libcrypto | `gcc -O3 -march=native -flto -s -static` |
| C (clang) | dynamic glibc + libcrypto | `clang -O3 -march=native -s` |
| Rust | static musl | `rustc --edition=2021 --target x86_64-unknown-linux-musl -Copt-level=3 -Ctarget-cpu=x86-64-v3 -Clto=fat -Ccodegen-units=1 -Cpanic=abort -Cstrip=symbols -Clinker=rust-lld -Clinker-flavor=ld.lld -Clink-self-contained=yes` |
| Zig | static, no libc | `zig build-exe -target x86_64-linux -mcpu=x86_64_v3 -OReleaseFast -fstrip -z norelro --cache-dir {d}` |
| Go | static, no libc | `CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v3 go build -trimpath -ldflags=-s -w` |

| Language | Hello bytes | Empty | Compute | Systems | Startup ms | SHA-1 MB/s | Base64 MB/s | Allocator ns/op | RSS with 64 MB | RSS after free | Echo requests/s | p50 µs | p95 | p99 | Server RSS KB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Luma | 234 | 147 | 1,811 | 14,478 | 1.27 | 789 | 8,896 | 173 | 73,504 | 6,192 | 475,232 | 147 | 217 | 238 | 5,960 |
| Luma (before) | 234 | 147 | 1,830 | 41,582 | 1.23 | 796 | 8,496 | 176 | 73,524 | 6,200 | 485,780 | 146 | 172 | 224 | 5,960 |
| C (gcc) | 14,472 | 14,384 | 14,480 | 14,752 | 7.33 | 635 | 3,960 | 287 | 72,708 | 7,004 | 488,341 | 140 | 164 | 225 | 6,656 |
| C (gcc, static) | 676,296 | 672,200 | 676,288 | 6,650,336 | 4.82 | 673 | 4,011 | 278 | 73,220 | 7,224 | 492,368 | 144 | 167 | 210 | 7,172 |
| C (clang) | 14,504 | 14,424 | 14,512 | 14,784 | 7.44 | 745 | 3,903 | 281 | 72,708 | 7,024 | 490,331 | 141 | 162 | 220 | 6,656 |
| Rust | 377,840 | 374,576 | 381,808 | 403,856 | 2.41 | 376 | 2,040 | 439 | 78,880 | 3,312 | 485,163 | 144 | 170 | 218 | 3,232 |
| Zig | 239,840 | 3,416 | 241,040 | 260,976 | 2.02 | 916 | 2,925 | 210 | 71,356 | 71,356 | 492,699 | 149 | 168 | 219 | 5,308 |
| Go | 1,503,392 | 1,212,576 | 1,507,488 | 2,379,936 | 14.36 | 1,019 | 2,395 | 2,670 | 113,804 | 47,748 | 289,301 | 181 | 500 | 847 | 53,196 |

Nanoseconds for each call:

| Operation, bytes | Luma | Luma (before) | C (gcc) | C (gcc, static) | C (clang) | Rust | Zig | Go |
|---|---|---|---|---|---|---|---|---|
| memcpy 16 | 7.01 | 8.18 | 5.71 | 5.69 | 5.97 | 4.97 | 7.92 | 5.28 |
| memcpy 1024 | 14.1 | 17.0 | 13.9 | 13.9 | 13.8 | 36.4 | 17.9 | 16.5 |
| memcpy 65536 | 844 | 801 | 714 | 795 | 762 | 1,973 | 618 | 660 |
| memcpy 16777216 | 301,208 | 302,764 | 299,944 | 300,986 | 305,889 | 515,389 | 300,222 | 297,944 |
| memmove 16 | 8.04 | 8.26 | 5.83 | 5.71 | 5.86 | 6.66 | 10.4 | 5.84 |
| memmove 1024 | 18.4 | 19.1 | 16.5 | 16.4 | 16.4 | 257 | 21.6 | 18.6 |
| memmove 65536 | 726 | 718 | 701 | 690 | 700 | 15,805 | 798 | 631 |
| memmove 16777216 | 248,319 | 253,667 | 242,403 | 248,347 | 248,583 | 4,112,625 | 265,347 | 247,986 |
| memcmp 16 | 2.87 | 3.95 | 3.00 | 3.88 | 3.01 | 5.77 | 6.86 | 2.90 |
| memcmp 1024 | 20.1 | 20.3 | 22.1 | 19.0 | 22.0 | 320 | 452 | 42.3 |
| memcmp 65536 | 1,125 | 1,045 | 1,024 | 983 | 1,089 | 18,136 | 28,463 | 2,710 |
| memcmp 16777216 | 383,055 | 384,139 | 387,111 | 392,583 | 391,167 | 4,842,792 | 7,444,611 | 779,118 |
| strlen 16 | 2.89 | 3.00 | 2.77 | 3.52 | 2.52 | 2.53 | 5.78 | 4.21 |
| strlen 1024 | 14.6 | 14.8 | 20.8 | 20.5 | 20.5 | 41.8 | 259 | 20.0 |
| strlen 65536 | 649 | 650 | 711 | 714 | 733 | 2,076 | 16,011 | 1,055 |
| strlen 16777216 | 179,889 | 181,972 | 193,458 | 193,097 | 189,208 | 592,500 | 4,145,764 | 268,139 |
| memmem 16 | 10.4 | 10.4 | 16.8 | 22.0 | 17.5 | 5.25 | 4.77 | 310 |
| memmem 1024 | 52.0 | 50.7 | 151 | 163 | 167 | 71.2 | 266 | 28.8 |
| memmem 65536 | 2,844 | 2,763 | 6,632 | 6,139 | 6,150 | 4,201 | 16,649 | 1,056 |
| memmem 16777216 | 686,375 | 699,646 | 1,598,965 | 1,604,958 | 1,700,639 | 995,493 | 4,605,139 | 271,430 |

## Luma before and after

| Measurement | Unit | Before | After | Change |
|---|---|---|---|---|
| Compiler, macOS | bytes | 1,336,920 | 1,090,248 | -18.5% |
| Compiler builds itself, 1 job | ms | 7,226 | 4,206 | -41.8% |
| Compiler builds itself, 2 jobs | ms | 3,825 | 2,242 | -41.4% |
| Compiler builds itself, 4 jobs | ms | 2,575 | 1,244 | -51.7% |
| Compiler builds itself, 8 jobs | ms | 2,331 | 889 | -61.9% |
| Compiler builds itself, 16 jobs | ms | 2,268 | 780 | -65.6% |
| hello program, macOS | bytes | 16,673 | 16,673 | +0.0% |
| compute program, macOS | bytes | 16,673 | 16,673 | +0.0% |
| kernels program, macOS | bytes | 115,745 | 33,185 | -71.3% |
| Compile small program | ms | 1.62 | 1.46 | -9.7% |
| Compile small program, peak memory | MB | 2.56 | 2.56 | +0.0% |
| Compile medium program | ms | 7.12 | 4.93 | -30.7% |
| Compile medium program, peak memory | MB | 6.70 | 6.75 | +0.7% |
| Compile large program | ms | 76.3 | 51.9 | -32.0% |
| Compile large program, peak memory | MB | 83.2 | 83.2 | +0.1% |
| Startup, macOS | ms | 0.90 | 0.91 | +0.3% |
| loop kernel, macOS | ms | 103 | 63.5 | -38.6% |
| tak kernel, macOS | ms | 2.55 | 0.88 | -65.7% |
| mem kernel, macOS | ms | 60.6 | 4.13 | -93.2% |
| churn kernel, macOS | ms | 17.4 | 4.47 | -74.3% |
| sha1 kernel, macOS | ms | 2.55 | 0.30 | -88.2% |
| b64 kernel, macOS | ms | 0.11 | 0.043 | -60.6% |
| Compiler, Linux arm64 | bytes | 2,333,304 | 1,049,080 | -55.0% |
| Compiler builds itself on Linux arm64, 1 job | ms | 5,141 | 2,627 | -48.9% |
| Compiler builds itself on Linux arm64, 2 jobs | ms | 2,700 | 1,395 | -48.3% |
| Compiler builds itself on Linux arm64, 4 jobs | ms | 2,057 | 760 | -63.1% |
| Compiler builds itself on Linux arm64, 8 jobs | ms | 1,896 | 594 | -68.7% |
| Compiler builds itself on Linux arm64, 16 jobs | ms | 1,839 | 524 | -71.5% |
| Startup, Linux arm64 | ms | 0.060 | 0.059 | -0.7% |
| loop kernel, Linux arm64 | ms | 103 | 63.3 | -38.5% |
| tak kernel, Linux arm64 | ms | 2.56 | 0.88 | -65.6% |
| mem kernel, Linux arm64 | ms | 61.4 | 4.12 | -93.3% |
| churn kernel, Linux arm64 | ms | 23.2 | 4.20 | -81.9% |
| sha1 kernel, Linux arm64 | ms | 2.55 | 0.30 | -88.2% |
| b64 kernel, Linux arm64 | ms | 0.18 | 0.043 | -75.6% |
| Compiler, Linux x86-64 | bytes | 2,132,576 | 897,552 | -57.9% |
| Compiler builds itself on Linux, 1 job | ms | 2,000 | 1,485 | -25.7% |
| Compiler builds itself on Linux, 2 jobs | ms | 1,182 | 877 | -25.8% |
| Compiler builds itself on Linux, 4 jobs | ms | 760 | 560 | -26.4% |
| Compiler builds itself on Linux, 8 jobs | ms | 542 | 394 | -27.2% |
| Compiler builds itself on Linux, 16 jobs | ms | 448 | 356 | -20.6% |
| hello program, Linux | bytes | 234 | 234 | +0.0% |
| empty program, Linux | bytes | 147 | 147 | +0.0% |
| compute program, Linux | bytes | 1,830 | 1,811 | -1.0% |
| systems program, Linux | bytes | 41,582 | 14,478 | -65.2% |
| Startup, Linux | ms | 1.23 | 1.27 | +3.4% |
| memcpy 16 bytes, Linux | ns | 8.18 | 7.01 | -14.3% |
| memcpy 1024 bytes, Linux | ns | 17.0 | 14.1 | -17.0% |
| memcpy 65536 bytes, Linux | ns | 801 | 844 | +5.4% |
| memcpy 16777216 bytes, Linux | ns | 302,764 | 301,208 | -0.5% |
| memmove 16 bytes, Linux | ns | 8.26 | 8.04 | -2.7% |
| memmove 1024 bytes, Linux | ns | 19.1 | 18.4 | -3.6% |
| memmove 65536 bytes, Linux | ns | 718 | 726 | +1.1% |
| memmove 16777216 bytes, Linux | ns | 253,667 | 248,319 | -2.1% |
| memcmp 16 bytes, Linux | ns | 3.95 | 2.87 | -27.2% |
| memcmp 1024 bytes, Linux | ns | 20.3 | 20.1 | -1.0% |
| memcmp 65536 bytes, Linux | ns | 1,045 | 1,125 | +7.6% |
| memcmp 16777216 bytes, Linux | ns | 384,139 | 383,055 | -0.3% |
| strlen 16 bytes, Linux | ns | 3.00 | 2.89 | -3.6% |
| strlen 1024 bytes, Linux | ns | 14.8 | 14.6 | -1.5% |
| strlen 65536 bytes, Linux | ns | 650 | 649 | -0.0% |
| strlen 16777216 bytes, Linux | ns | 181,972 | 179,889 | -1.1% |
| memmem 16 bytes, Linux | ns | 10.4 | 10.4 | +0.2% |
| memmem 1024 bytes, Linux | ns | 50.7 | 52.0 | +2.6% |
| memmem 65536 bytes, Linux | ns | 2,763 | 2,844 | +2.9% |
| memmem 16777216 bytes, Linux | ns | 699,646 | 686,375 | -1.9% |
| sha1 1048576 bytes, Linux | ns | 1,317,750 | 1,328,666 | +0.8% |
| base64 1048576 bytes, Linux | ns | 123,417 | 117,875 | -4.5% |
| Allocator, Linux | ns | 176 | 173 | -1.5% |
| Echo server rps, Linux | requests/s | 485,780 | 475,232 | -2.2% |
| Echo server p99_us, Linux | µs | 224 | 238 | +5.9% |
| Echo server rss_kb, Linux | KB | 5,960 | 5,960 | +0.0% |

