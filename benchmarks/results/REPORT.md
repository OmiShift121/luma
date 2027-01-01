# Benchmark results

Made by `benchmarks/report.py` from the JSON files in this folder. How each number is measured: `benchmarks/README.md`.

## Machine and languages

Apple M4 Max, 12 performance + 4 efficiency cores, 48 GB RAM, L1i 192 KB, L1d 128 KB, L2 16 MB. macOS 26.3.1, macOS-26.3.1-arm64-arm-64bit-Mach-O.

| Language | Version | Flags | Linkage | Path |
|---|---|---|---|---|
| Luma | luma 0.11.0 (81e5bd5 2027-01-01) | `build --release` | static, no libc | `<luma>/build/luma` |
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
| Luma | 1.22 MB, one file | 16,673 | 33,185 | 0.93 | 6.4 | 102 | 1.57 | 4.32 | 17.8 | 0.32 | 0.12 | 0.000 |
| Luma (before) | 1.34 MB, one file | 16,673 | 115,745 | 0.97 | 6.5 | 102 | 2.56 | 63.7 | 17.7 | 2.54 | 0.12 | 0.000 |
| C (Apple clang) | 1,973.4 MB | 33,440 | 34,136 | 1.02 | – | 92.9 | 1.50 | 4.66 | 19.0 | 0.30 | 0.24 | 3.60 |
| C (clang 22) | 1,514.6 MB | 33,440 | 34,128 | 1.00 | 172.5 | 94.1 | 1.87 | 4.70 | 13.6 | 0.30 | 0.46 | 3.51 |
| C++ (clang 22) | 1,514.6 MB | 35,360 | 35,952 | 0.96 | 172.7 | 93.8 | 1.86 | 4.68 | 13.4 | 0.30 | 0.46 | 3.47 |
| Rust | 1,943.9 MB | 302,432 | 302,720 | 1.05 | 2,560.6 | 93.8 | 1.51 | 28.3 | 48.5 | 2.19 | 0.25 | 3.39 |
| Zig | 250.4 MB | 207,240 | 223,736 | 1.19 | 2,756.2 | 94.8 | 1.51 | 4.71 | 24.3 | 0.86 | 0.30 | 3.50 |
| Go | 270.2 MB | 1,571,202 | 1,808,354 | 1.51 | 129.2 | 89.8 | 1.99 | 4.43 | 21.1 | 0.31 | 0.40 | 4.61 |
| Swift | 1,973.4 MB | 50,376 | 56,928 | 1.28 | – | 91.4 | 1.51 | 28.8 | 17.6 | 0.31 | 0.27 | 3.58 |
| Nim | 34.6 MB | 51,016 | 67,784 | 1.00 | – | 92.2 | 1.82 | 4.84 | 18.2 | 0.94 | 0.37 | 5.05 |
| OCaml | 329.2 MB | 316,168 | 1,170,752 | 1.31 | – | 139 | 2.04 | 56.1 | 51.2 | – | – | 7.02 |
| Blood | 248.4 MB | 118,648 | 168,528 | 1.04 | – | 90.9 | 1.52 | 4.33 | 10.6 | 0.31 | 0.090 | 4.46 |
| Java (HotSpot) | 373.7 MB | – | – | 16.47 | – | 82.6 | 1.62 | 24.1 | 4.91 | 0.40 | 0.36 | 3.37 |
| Node.js | 57.9 MB | – | – | 38.12 | – | 1,579 | 4.40 | 4.91 | 14.2 | 0.32 | 0.049 | 13.3 |
| Bun | 63.10 MB, one file | – | – | 7.45 | – | 615 | 4.14 | 4.92 | 21.6 | 0.34 | 0.049 | 8.15 |
| Deno | 125.8 MB | – | – | 8.51 | – | 269 | 3.90 | 41.8 | 12.9 | 2.58 | 0.12 | 11.6 |
| LuaJIT | 2.3 MB | – | – | 1.23 | – | 315 | 4.86 | 26.0 | 59.8 | – | – | 8.31 |
| Lua | 0.9 MB | – | – | 1.30 | – | 495 | 25.3 | 6.15 | 145 | – | – | 58.9 |
| Python | 92.4 MB | – | – | 10.59 | – | 1,986 | 44.4 | 6.36 | 88.2 | 0.30 | 0.25 | 119 |
| Ruby (YJIT) | 118.0 MB | – | – | 23.94 | – | 888 | 7.18 | 4.84 | 147 | 0.45 | 0.35 | 18.7 |
| PHP (JIT) | 125.1 MB | – | – | 35.93 | – | 373 | 17.8 | 5.17 | 19.7 | 0.99 | 0.064 | 41.5 |
| Perl | 0.10 MB, one file | – | – | 1.81 | – | 1,442 | 215 | 5.01 | 68.5 | 0.98 | 0.39 | 536 |
| Tcl | 0.10 MB, one file | – | – | 4.69 | – | 1,954 | 274 | – | 209 | – | – | 713 |
| zsh | 1.36 MB, one file | – | – | 1.66 | – | – | – | – | – | – | – | – |
| bash | 1.31 MB, one file | – | – | 1.05 | – | – | – | – | – | – | – | – |
| awk | 0.30 MB, one file | – | – | 0.85 | – | – | – | – | – | – | – | – |

### Compile speed

| Program | Language | Median ms | Min | Max | Runs | CPU/wall | Peak MB |
|---|---|---|---|---|---|---|---|
| small | Luma | 1.6 | 1.5 | 1.7 | 7 | 0.74 | 2.5 |
| small | Luma (before) | 2.0 | 1.8 | 2.5 | 7 | 0.73 | 2.6 |
| small | C (clang 22) | 91.8 | 88.8 | 92.0 | 7 | 1.67 | 52.2 |
| small | C++ (clang 22) | 90.4 | 88.5 | 100.0 | 7 | 1.60 | 54.3 |
| small | Rust | 1,306.1 | 1,290.0 | 1,356.1 | 7 | 1.03 | 194.0 |
| small | Zig | 1,236.2 | 1,228.7 | 1,243.8 | 7 | 1.38 | 159.0 |
| small | Go | 78.7 | 77.3 | 81.1 | 7 | 2.36 | 58.3 |
| medium | Luma | 6.4 | 5.9 | 6.6 | 5 | 0.92 | 6.7 |
| medium | Luma (before) | 6.5 | 6.3 | 6.8 | 5 | 0.91 | 6.7 |
| medium | C (clang 22) | 172.5 | 169.6 | 174.5 | 5 | 6.06 | 59.9 |
| medium | C++ (clang 22) | 172.7 | 171.3 | 173.7 | 5 | 6.04 | 61.8 |
| medium | Rust | 2,560.6 | 2,553.1 | 2,574.1 | 5 | 1.02 | 221.4 |
| medium | Zig | 2,756.2 | 2,746.5 | 2,769.0 | 5 | 1.17 | 245.6 |
| medium | Go | 129.2 | 124.5 | 130.5 | 5 | 3.53 | 111.8 |
| large | Luma | 76.5 | 75.8 | 77.3 | 3 | 0.97 | 83.1 |
| large | Luma (before) | 75.7 | 74.8 | 77.0 | 3 | 0.97 | 83.2 |
| large | C (clang 22) | 2,018.1 | 2,005.8 | 2,081.6 | 3 | 9.88 | 236.5 |
| large | C++ (clang 22) | 1,991.0 | 1,966.7 | 2,002.4 | 3 | 10.07 | 238.4 |
| large | Go | 1,202.5 | 1,183.9 | 1,205.9 | 3 | 5.43 | 1,026.5 |
| large | Zig | 21,107.3 | 21,061.4 | 21,153.1 | 2 | 1.02 | 695.9 |
| large | Rust | 20,266.2 | 20,251.7 | 20,280.7 | 2 | 1.00 | 838.2 |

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
| Compiler, macOS | bytes | 1,336,920 | 1,222,344 | -8.6% |
| Compiler builds itself, 1 job | ms | 7,367 | 7,478 | +1.5% |
| Compiler builds itself, 2 jobs | ms | 3,870 | 3,907 | +1.0% |
| Compiler builds itself, 4 jobs | ms | 2,598 | 2,609 | +0.4% |
| Compiler builds itself, 8 jobs | ms | 2,404 | 2,424 | +0.8% |
| Compiler builds itself, 16 jobs | ms | 2,378 | 2,280 | -4.1% |
| hello program, macOS | bytes | 16,673 | 16,673 | +0.0% |
| compute program, macOS | bytes | 16,673 | 16,673 | +0.0% |
| kernels program, macOS | bytes | 115,745 | 33,185 | -71.3% |
| Compile small program | ms | 2.04 | 1.57 | -23.3% |
| Compile small program, peak memory | MB | 2.56 | 2.52 | -1.8% |
| Compile medium program | ms | 6.55 | 6.37 | -2.8% |
| Compile medium program, peak memory | MB | 6.70 | 6.66 | -0.7% |
| Compile large program | ms | 75.7 | 76.5 | +1.1% |
| Compile large program, peak memory | MB | 83.2 | 83.1 | -0.1% |
| Startup, macOS | ms | 0.97 | 0.93 | -4.8% |
| loop kernel, macOS | ms | 102 | 102 | +0.1% |
| tak kernel, macOS | ms | 2.56 | 1.57 | -38.7% |
| mem kernel, macOS | ms | 63.7 | 4.32 | -93.2% |
| churn kernel, macOS | ms | 17.7 | 17.8 | +0.6% |
| sha1 kernel, macOS | ms | 2.54 | 0.32 | -87.6% |
| b64 kernel, macOS | ms | 0.12 | 0.12 | -2.5% |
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

