# Benchmark results

Made by `benchmarks/report.py` from the JSON files in this folder. How each number is measured: `benchmarks/README.md`.

## Machine and languages

Apple M4 Max, 12 performance + 4 efficiency cores, 48 GB RAM, L1i 192 KB, L1d 128 KB, L2 16 MB. macOS 26.3.1, macOS-26.3.1-arm64-arm-64bit-Mach-O.

| Language | Version | Flags | Linkage | Path |
|---|---|---|---|---|
| Luma | luma 0.12.0 (b3493a6 2027-01-02) | `build --release` | static, no libc | `./build/luma` |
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
| Java (HotSpot) | ? | – | JIT runtime | `/opt/homebrew/opt/openjdk/bin/java` |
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
| awk | ? | – | interpreter | `/usr/bin/awk` |

## All languages, macOS arm64 (native)

Times are medians in milliseconds; lower is better. Binary sizes are stripped bytes. `Kernels` is the program with every test in this table. `fib` is listed apart because Luma rewrites that recursion into a loop.

| Language | Toolchain installed | Hello bytes | Kernels bytes | Startup | Compile 500 functions | Loop | Calls (tak) | Memory/string | Allocator | SHA-1 1 MB | Base64 1 MB | fib |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Luma | 1.09 MB, one file | 16,673 | 33,185 | 0.92 | 5.5 | 61.3 | 1.18 | 3.91 | 4.32 | 0.30 | 0.040 | 0.000 |
| Luma (before) | 1.34 MB, one file | 16,673 | 115,745 | 0.91 | 6.8 | 98.6 | 2.51 | 59.9 | 17.1 | 2.50 | 0.10 | 0.000 |
| C (Apple clang) | 1,973.4 MB | 33,440 | 34,136 | 0.94 | – | 92.7 | 1.49 | 4.62 | 18.7 | 0.30 | 0.24 | 3.55 |
| C (clang 22) | 1,514.6 MB | 33,440 | 34,128 | 0.96 | 170.1 | 94.2 | 1.83 | 4.68 | 12.8 | 0.30 | 0.46 | 3.41 |
| C++ (clang 22) | 1,514.6 MB | 35,360 | 35,952 | 0.95 | 171.3 | 94.5 | 1.85 | 4.68 | 12.6 | 0.30 | 0.46 | 3.43 |
| Rust | 1,943.9 MB | 302,432 | 319,232 | 1.05 | 2,574.4 | 93.0 | 1.49 | 27.2 | 50.6 | 2.19 | 0.25 | 3.33 |
| Zig | 250.4 MB | 207,240 | 223,736 | 1.18 | 2,768.7 | 95.4 | 1.49 | 4.69 | 24.3 | 0.84 | 0.29 | 3.41 |
| Go | 270.2 MB | 1,571,202 | 1,808,466 | 1.50 | 127.7 | 89.6 | 1.96 | 4.36 | 20.4 | 0.30 | 0.41 | 4.53 |
| Swift | 1,973.4 MB | 50,376 | 56,928 | 1.25 | – | 91.0 | 1.50 | 28.6 | 17.9 | 0.31 | 0.27 | 3.51 |
| Nim | 34.6 MB | 51,016 | 67,864 | 0.97 | – | 92.5 | 1.81 | 4.82 | 17.2 | 0.93 | 0.34 | 4.99 |
| OCaml | 329.2 MB | 316,168 | 1,170,752 | 1.30 | – | 139 | 2.03 | 75.1 | 50.9 | – | – | 7.07 |
| Blood | 248.4 MB | 118,648 | 168,528 | 1.02 | – | 90.6 | 1.50 | 4.31 | 10.8 | 0.30 | 0.083 | 4.45 |
| Java (HotSpot) | 373.7 MB | – | – | 15.96 | – | 68.0 | 1.53 | 22.9 | 4.81 | 0.36 | 0.35 | 3.38 |
| Node.js | 57.9 MB | – | – | 37.99 | – | 1,445 | 4.36 | 4.70 | 13.3 | 0.30 | 0.040 | 13.3 |
| Bun | 63.10 MB, one file | – | – | 7.24 | – | 553 | 3.95 | 4.67 | 20.1 | 0.30 | 0.039 | 7.84 |
| Deno | 125.8 MB | – | – | 8.60 | – | 251 | 3.78 | 41.7 | 12.8 | 2.42 | 0.098 | 11.3 |
| LuaJIT | 2.3 MB | – | – | 1.22 | – | 297 | 4.80 | 24.3 | 58.2 | – | – | 8.51 |
| Lua | 0.9 MB | – | – | 1.27 | – | 479 | 24.8 | 6.15 | 142 | – | – | 58.3 |
| Python | 92.6 MB | – | – | 10.64 | – | 1,955 | 44.5 | 6.23 | 88.2 | 0.30 | 0.24 | 119 |
| Ruby (YJIT) | 118.0 MB | – | – | 23.83 | – | 865 | 7.03 | 4.79 | 142 | 0.30 | 0.36 | 18.2 |
| PHP (JIT) | 125.1 MB | – | – | 35.84 | – | 122 | 17.1 | 4.86 | 19.3 | 0.97 | 0.061 | 39.9 |
| Perl | 0.10 MB, one file | – | – | 1.74 | – | 1,407 | 208 | 4.76 | 66.5 | 0.95 | 0.36 | 528 |
| Tcl | 0.10 MB, one file | – | – | 4.51 | – | 1,883 | 266 | – | 207 | – | – | 681 |
| zsh | 1.36 MB, one file | – | – | 1.68 | – | – | – | – | – | – | – | – |
| bash | 1.31 MB, one file | – | – | 1.03 | – | – | – | – | – | – | – | – |
| awk | 0.30 MB, one file | – | – | 0.83 | – | – | – | – | – | – | – | – |


The table has medians. Languages with a garbage collector do part of their work in a few slow runs, which a median leaves out. Mean time for Base64: Luma 0.0409 ms, Bun 0.0500 ms, Node.js 0.0541 ms, PHP (JIT) 0.0595 ms, Blood 0.0808 ms.
### Compile speed

| Program | Language | Median ms | Min | Max | Runs | CPU/wall | Peak MB |
|---|---|---|---|---|---|---|---|
| small | Luma | 1.4 | 1.4 | 1.6 | 7 | 0.69 | 2.6 |
| small | Luma (before) | 1.5 | 1.5 | 1.8 | 7 | 0.73 | 2.6 |
| small | C (clang 22) | 91.4 | 86.4 | 92.3 | 7 | 1.46 | 51.8 |
| small | C++ (clang 22) | 90.7 | 87.5 | 91.6 | 7 | 1.65 | 53.9 |
| small | Rust | 1,287.1 | 1,284.6 | 1,301.2 | 7 | 1.03 | 193.8 |
| small | Zig | 1,240.7 | 1,225.4 | 1,253.4 | 7 | 1.37 | 158.5 |
| small | Go | 77.3 | 75.8 | 81.2 | 7 | 2.45 | 58.5 |
| medium | Luma | 5.5 | 5.1 | 6.8 | 5 | 0.88 | 6.8 |
| medium | Luma (before) | 6.8 | 6.3 | 8.8 | 5 | 0.92 | 6.7 |
| medium | C (clang 22) | 170.1 | 168.0 | 178.8 | 5 | 6.00 | 59.8 |
| medium | C++ (clang 22) | 171.3 | 169.1 | 174.0 | 5 | 6.03 | 61.9 |
| medium | Rust | 2,574.4 | 2,559.0 | 2,588.7 | 5 | 1.02 | 221.1 |
| medium | Zig | 2,768.7 | 2,760.0 | 2,788.9 | 5 | 1.18 | 237.9 |
| medium | Go | 127.7 | 126.0 | 129.2 | 5 | 3.48 | 112.6 |
| large | Luma | 54.0 | 52.8 | 54.5 | 3 | 0.98 | 83.2 |
| large | Luma (before) | 76.2 | 75.8 | 76.3 | 3 | 0.98 | 83.2 |
| large | C (clang 22) | 2,000.3 | 1,993.4 | 2,028.3 | 3 | 9.92 | 236.2 |
| large | C++ (clang 22) | 1,999.1 | 1,988.9 | 2,039.0 | 3 | 9.97 | 238.0 |
| large | Go | 1,228.4 | 1,188.4 | 1,247.3 | 3 | 5.53 | 1,133.3 |
| large | Zig | 20,722.1 | 20,654.2 | 20,790.1 | 2 | 1.02 | 701.0 |
| large | Rust | 20,212.2 | 20,177.0 | 20,247.4 | 2 | 1.00 | 837.9 |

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
| Luma | 234 | 147 | 1,824 | 20,974 | 1.26 | 773 | 9,422 | 176 | 73,484 | 6,160 | 478,261 | 147 | 201 | 232 | 5,916 |
| Luma (before) | 234 | 147 | 1,824 | 41,582 | 1.21 | 774 | 8,168 | 177 | 73,480 | 6,156 | 473,173 | 147 | 216 | 258 | 5,916 |
| C (gcc) | 14,472 | 14,384 | 14,480 | 14,752 | 7.38 | 729 | 4,001 | 280 | 72,816 | 6,968 | 490,007 | 142 | 162 | 222 | 6,768 |
| C (gcc, static) | 676,296 | 672,200 | 676,288 | 6,650,336 | 4.54 | 729 | 4,005 | 280 | 73,176 | 7,180 | 482,273 | 147 | 175 | 228 | 7,280 |
| C (clang) | 14,504 | 14,424 | 14,512 | 14,784 | 7.33 | 733 | 4,003 | 282 | 72,816 | 6,988 | 484,264 | 144 | 172 | 225 | 6,768 |
| Rust | 377,840 | 374,576 | 381,776 | 403,856 | 2.41 | 367 | 2,055 | 425 | 78,964 | 3,396 | 479,579 | 144 | 205 | 227 | 3,184 |
| Zig | 239,840 | 3,416 | 241,040 | 260,976 | 2.12 | 889 | 2,945 | 215 | 71,468 | 71,468 | 473,072 | 150 | 217 | 249 | 5,420 |
| Go | 1,503,392 | 1,212,576 | 1,507,488 | 2,379,936 | 14.50 | 1,017 | 2,400 | 2,471 | 111,572 | 47,452 | 288,523 | 181 | 502 | 861 | 52,956 |

Nanoseconds for each call:

| Operation, bytes | Luma | Luma (before) | C (gcc) | C (gcc, static) | C (clang) | Rust | Zig | Go |
|---|---|---|---|---|---|---|---|---|
| memcpy 16 | 8.51 | 8.53 | 5.64 | 5.84 | 5.97 | 5.18 | 8.20 | 5.61 |
| memcpy 1024 | 17.5 | 18.0 | 14.1 | 14.2 | 14.0 | 37.5 | 17.8 | 16.7 |
| memcpy 65536 | 843 | 756 | 756 | 790 | 730 | 2,016 | 638 | 677 |
| memcpy 16777216 | 309,278 | 309,000 | 321,222 | 310,611 | 310,333 | 523,958 | 308,931 | 308,708 |
| memmove 16 | 8.46 | 8.61 | 6.03 | 5.98 | 6.03 | 6.61 | 10.8 | 5.76 |
| memmove 1024 | 19.4 | 19.1 | 16.6 | 16.6 | 16.6 | 263 | 21.6 | 19.1 |
| memmove 65536 | 737 | 740 | 725 | 719 | 722 | 16,143 | 803 | 653 |
| memmove 16777216 | 258,708 | 267,625 | 273,014 | 256,597 | 256,042 | 4,180,097 | 253,264 | 261,139 |
| memcmp 16 | 4.09 | 3.66 | 3.01 | 3.72 | 3.00 | 5.75 | 7.04 | 2.90 |
| memcmp 1024 | 20.5 | 20.3 | 22.1 | 19.0 | 22.1 | 316 | 464 | 42.9 |
| memcmp 65536 | 1,108 | 1,042 | 963 | 1,006 | 980 | 18,159 | 26,672 | 2,765 |
| memcmp 16777216 | 389,055 | 388,639 | 397,500 | 400,917 | 400,403 | 4,804,944 | 7,453,264 | 787,333 |
| strlen 16 | 2.91 | 3.03 | 2.77 | 3.47 | 2.50 | 2.50 | 5.49 | 4.18 |
| strlen 1024 | 14.8 | 14.8 | 21.2 | 20.8 | 20.5 | 42.8 | 262 | 20.0 |
| strlen 65536 | 650 | 663 | 740 | 733 | 737 | 2,093 | 16,242 | 1,056 |
| strlen 16777216 | 180,583 | 180,389 | 194,097 | 192,931 | 193,653 | 597,403 | 4,212,903 | 277,917 |
| memmem 16 | 10.4 | 10.5 | 17.3 | 18.7 | 17.0 | 5.25 | 4.81 | 326 |
| memmem 1024 | 50.5 | 52.3 | 165 | 160 | 148 | 74.2 | 292 | 29.1 |
| memmem 65536 | 2,733 | 2,739 | 6,164 | 6,147 | 6,594 | 4,016 | 23,957 | 1,073 |
| memmem 16777216 | 703,597 | 696,944 | 1,593,389 | 1,608,333 | 1,583,917 | 1,035,514 | 4,306,403 | 282,167 |

## Luma before and after

| Measurement | Unit | Before | After | Change |
|---|---|---|---|---|
| Compiler, macOS | bytes | 1,336,920 | 1,090,248 | -18.5% |
| Compiler builds itself, 1 job | ms | 7,335 | 4,282 | -41.6% |
| Compiler builds itself, 2 jobs | ms | 3,842 | 2,280 | -40.7% |
| Compiler builds itself, 4 jobs | ms | 2,574 | 1,258 | -51.1% |
| Compiler builds itself, 8 jobs | ms | 2,347 | 888 | -62.2% |
| Compiler builds itself, 16 jobs | ms | 2,278 | 789 | -65.4% |
| hello program, macOS | bytes | 16,673 | 16,673 | +0.0% |
| compute program, macOS | bytes | 16,673 | 16,673 | +0.0% |
| kernels program, macOS | bytes | 115,745 | 33,185 | -71.3% |
| Compile small program | ms | 1.52 | 1.42 | -6.7% |
| Compile small program, peak memory | MB | 2.56 | 2.58 | +0.6% |
| Compile medium program | ms | 6.84 | 5.50 | -19.6% |
| Compile medium program, peak memory | MB | 6.70 | 6.77 | +0.9% |
| Compile large program | ms | 76.2 | 54.0 | -29.2% |
| Compile large program, peak memory | MB | 83.2 | 83.2 | +0.1% |
| Startup, macOS | ms | 0.91 | 0.92 | +1.0% |
| loop kernel, macOS | ms | 98.6 | 61.3 | -37.8% |
| tak kernel, macOS | ms | 2.51 | 1.18 | -53.0% |
| mem kernel, macOS | ms | 59.9 | 3.91 | -93.5% |
| churn kernel, macOS | ms | 17.1 | 4.32 | -74.7% |
| sha1 kernel, macOS | ms | 2.50 | 0.30 | -87.9% |
| b64 kernel, macOS | ms | 0.10 | 0.040 | -62.0% |
| Compiler, Linux x86-64 | bytes | 2,132,576 | 1,073,680 | -49.7% |
| Compiler, Linux x86-64, both stripped | bytes | 1,061,392 | 1,073,680 | +1.2% |
| Compiler builds itself on Linux, 1 job | ms | 1,930 | 2,016 | +4.5% |
| Compiler builds itself on Linux, 2 jobs | ms | 1,133 | 1,197 | +5.6% |
| Compiler builds itself on Linux, 4 jobs | ms | 738 | 778 | +5.4% |
| Compiler builds itself on Linux, 8 jobs | ms | 520 | 549 | +5.6% |
| Compiler builds itself on Linux, 16 jobs | ms | 432 | 465 | +7.6% |
| hello program, Linux | bytes | 234 | 234 | +0.0% |
| empty program, Linux | bytes | 147 | 147 | +0.0% |
| compute program, Linux | bytes | 1,824 | 1,824 | +0.0% |
| systems program, Linux | bytes | 41,582 | 20,974 | -49.6% |
| Startup, Linux | ms | 1.21 | 1.26 | +3.4% |
| memcpy 16 bytes, Linux | ns | 8.53 | 8.51 | -0.1% |
| memcpy 1024 bytes, Linux | ns | 18.0 | 17.5 | -2.4% |
| memcpy 65536 bytes, Linux | ns | 756 | 843 | +11.5% |
| memcpy 16777216 bytes, Linux | ns | 309,000 | 309,278 | +0.1% |
| memmove 16 bytes, Linux | ns | 8.61 | 8.46 | -1.7% |
| memmove 1024 bytes, Linux | ns | 19.1 | 19.4 | +1.1% |
| memmove 65536 bytes, Linux | ns | 740 | 737 | -0.5% |
| memmove 16777216 bytes, Linux | ns | 267,625 | 258,708 | -3.3% |
| memcmp 16 bytes, Linux | ns | 3.66 | 4.09 | +11.7% |
| memcmp 1024 bytes, Linux | ns | 20.3 | 20.5 | +1.0% |
| memcmp 65536 bytes, Linux | ns | 1,042 | 1,108 | +6.4% |
| memcmp 16777216 bytes, Linux | ns | 388,639 | 389,055 | +0.1% |
| strlen 16 bytes, Linux | ns | 3.03 | 2.91 | -4.1% |
| strlen 1024 bytes, Linux | ns | 14.8 | 14.8 | +0.0% |
| strlen 65536 bytes, Linux | ns | 663 | 650 | -2.0% |
| strlen 16777216 bytes, Linux | ns | 180,389 | 180,583 | +0.1% |
| memmem 16 bytes, Linux | ns | 10.5 | 10.4 | -0.5% |
| memmem 1024 bytes, Linux | ns | 52.3 | 50.5 | -3.3% |
| memmem 65536 bytes, Linux | ns | 2,739 | 2,733 | -0.2% |
| memmem 16777216 bytes, Linux | ns | 696,944 | 703,597 | +1.0% |
| sha1 1048576 bytes, Linux | ns | 1,355,625 | 1,356,167 | +0.0% |
| base64 1048576 bytes, Linux | ns | 128,375 | 111,292 | -13.3% |
| Allocator, Linux | ns | 177 | 176 | -0.4% |
| Echo server rps, Linux | requests/s | 473,173 | 478,261 | +1.1% |
| Echo server p99_us, Linux | µs | 258 | 232 | -10.2% |
| Echo server rss_kb, Linux | KB | 5,916 | 5,916 | +0.0% |

