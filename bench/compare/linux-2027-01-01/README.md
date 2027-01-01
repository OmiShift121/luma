# Luma 0.11.0 development benchmarks on Linux

This page records the baseline. See the [follow-up measurements and fixes](verified/) and the [main compiler comparison](assembly/) for later runs.

On 1 January 2027, Luma's assembly compiler produced the fastest combined result in the desktop compute suite. The self-hosted compiler built the benchmark faster, but the programs it produced took longer to run. On the ARM64 device, the assembly compiler led both measurements.

The strongest evidence comes from **six matched workloads**. Luma took less time than the fastest tested C and Rust builds on two seeds in each case. The wider comparisons below report observed medians. Toolchains, library implementations and runtime guarantees differ, so those rankings apply only to these programs and settings.

## Machines and scope

- **Desktop** ran Linux x86-64 on an AMD Ryzen 9 5950X. The suites used separate CPU affinities and some ran concurrently. The file benchmarks used warm ext4 files with no fsync. Library benchmarks used one CPU. The web client used four separate CPUs.
- **ARM64** ran Debian 13 on a Tensor G4 with 4 KiB pages. The native executables ran on CPU 7. Its temporary files were on tmpfs. The comparison covers the toolchains available on that device. Phone frequency and temperature were uncontrolled.
- The compiler sources were [f5211f6](https://github.com/luma-lang/luma/commit/f5211f6a84a6d3f9306bb45dbb148899284f7b6e). The ARM64 compiler was cross-built with Clang and LLD. The bootstrap fix limited target substitution to the two host settings. Both self-hosted compilers reproduced byte-identical stages 2 and 3 and accepted the hello example with exit status zero.
- The reports retain the sample values. Machine-specific paths are represented by `{root}`, `{work}` and `{packages}`. The previous macOS results are separate.

## Matched comparisons

Each cell gives the reduction in Luma's median paired time for the two seeds, relative to the fastest tested implementation in that language for each seed. All paired 95% intervals excluded zero. There were 40 shuffled rounds per seed. The comparison included GCC 16.2, Clang 23.1.7 and Rust 1.100.1, with portable, native, LTO and profile-guided builds. Luma used release mode with safety checks.

| Workload | Against C | Against Rust |
| --- | ---: | ---: |
| Nested loops | 21.0%, 21.3% | 17.4%, 17.4% |
| Integer GCD | 14.9%, 8.1% | 47.6%, 10.3% |
| ASCII bounds, forward | 75.1%, 75.1% | 74.9%, 74.9% |
| ASCII bounds, reverse | 75.1%, 75.0% | 75.0%, 75.0% |
| Read 4 KiB | 3.2%, 2.8% | 2.6%, 3.5% |
| Replace 4 KiB in place | 1.5%, 2.0% | 2.8%, 3.3% |

[Loop seed 173](samples/loops-173.json) and [seed 5827](samples/loops-5827.json) include all outputs, build flags and samples. [File seed 0](samples/files-0.json) and [seed 5827](samples/files-5827.json) include aligned reads and in-place writes. The file intervals use the same [paired comparison](../profiles.py) as the loop suite.

## Compute and development loop

All 21 desktop entries matched all 154 expected values on each of three launches. The runtime column sums the medians of eleven kernels. The development measurements used five timed rounds on the desktop and three on ARM64. Checking can mean a syntax check, type check or full compilation depending on the tool. The repair cycle measures rejection of a bad edit followed by acceptance of the restored file.

| Host and compiler | Runtime (ms) | Build (ms) | Check (ms) | Repair (ms) |
| --- | ---: | ---: | ---: | ---: |
| x86-64 Luma | 7.391 | 1.97 | 1.90 | 3.60 |
| x86-64 Luma self-hosted | 20.565 | 1.79 | 1.65 | 3.47 |
| ARM64 Luma | 9.068 | 1.72 | 1.90 | 3.93 |
| ARM64 Luma self-hosted | 20.036 | 2.53 | 2.04 | 4.00 |

On x86-64 the next two runtime totals were C at 11.093 ms and Rust at 11.165 ms. Rust led the string and growing-buffer kernels, and Zig led number parsing. The self-hosted compiler's largest gaps versus Luma's assembly compiler were matrix, radix sort and quicksort. The ARM64 comparison ran one launch each of both Luma compilers, C, C++ and Python.

[Compute runner](../../bench20/compute.md) · [Desktop samples](samples/compute.json) · [ARM64 samples](samples/arm-compute.json)

## Files, TCP and HTTP

The desktop run covered 21 file entries and 20 socket entries. These are seven-round medians. Each file batch read or wrote a 4 KiB file 1,000 times at the same path. The client verified every reply in 5,000 sequential loopback exchanges on one persistent connection.

| Host and compiler | Read (ms) | Write (ms) | TCP echoes/s | HTTP replies/s |
| --- | ---: | ---: | ---: | ---: |
| x86-64 Luma | 2.634 | 4.496 | 52,210 | 52,334 |
| x86-64 Luma self-hosted | 2.752 | 112.424 | 50,516 | 50,351 |
| ARM64 Luma | 1.744 | 3.534 | 135,637 | 134,416 |
| ARM64 Luma self-hosted | 1.903 | 3.066 | 129,934 | 132,111 |

The desktop TCP and HTTP leads were small. C reached 52,261 HTTP replies/s. Write results were sensitive to truncation and file replacement strategy. With in-place writes available to C and Rust, the gap shrank to a few percent in the matched comparison above.

## Memory and compiler footprint

Among 22 desktop entries, both Luma hello programs measured 788 KiB peak RSS, close to the launcher floor. Both reached **18,688 KiB** during 200,000 string allocations. Nim used 1,596 KiB. The Luma churn program took 27.18 ms against 5.30 ms for C++. Compiling it took 832 KiB peak RSS with the assembly compiler and 784 KiB with the self-hosted one. These are single measurements of compilation and include some launcher overhead.

The ARM64 churn workload used StringBuilder for both compilers. Its memory and timing results cannot be compared directly with the desktop concatenation test.

[Memory and I/O runner](../../bench20/linux_io_memory.md) · [Desktop samples](samples/io-memory.json) · [ARM64 samples](samples/arm-io-memory.json)

## Standard library

The suite covered the 20 original entries. GCC and Clang ran separate C configurations, and Swift ran separately. The table shows five-round medians in milliseconds. Only implementations with matching generators took part in the random-number comparison. The clocks and path APIs differ between languages.

| Operation | Luma | Lowest observed time |
| --- | ---: | --- |
| Five million WyRand draws | 2.504 | Luma, 2.504 |
| Clock | 17.09 | Luma, 17.09 |
| Base64 encode | 1.211 | PHP, 0.398 |
| Base64 decode | 1.347 | PHP, 0.551 |
| Hex encode and decode | 2.032 | Bun, 1.695 |
| Path handling | 11.03 | Zig, 0.741 |
| SHA-256 | 26.43 | Python, 4.888 |
| MD5 | 12.31 | Go, 10.57 |
| HMAC | 27.55 | Go, 5.439 |

## Production libraries

The desktop suite ran ten configurations. Each measurement used a 64 KiB fixture where applicable. The table shows Luma's elapsed milliseconds per batch. Each compressor decoded its own output. The Luma stream was 841 bytes, compared with 292 bytes for the C and Rust bindings. The ARM64 run used three rounds with Luma and Python.

| Operation | x86-64 | ARM64 |
| --- | ---: | ---: |
| Gzip compress | 35.93 | 1.75 |
| Gzip decompress | 36.43 | 1.44 |
| CRC32 | 964.93 | 8.87 |
| AES-128-GCM | 16.94 | 15.53 |
| ChaCha20-Poly1305 | Failed | 33.66 |
| X25519 public key | 64.16 | 15.36 |
| SHA-384 | 76.92 | 29.47 |

**The x86-64 ChaCha20-Poly1305 process exited on SIGSEGV during warmup.** The runner recorded a failure and excluded its time. The other six Luma jobs passed their output checks. CRC32 had the largest desktop gap, with Bun completing the same batch in 8.35 ms.

[Library runner and validation](../../bench_stdlib/linux/) · [Desktop samples](samples/libraries.json) · [Separate Swift run](samples/swift.json) · [ARM64 samples](samples/arm-libraries.json)

## Web frameworks

Lumora had the highest observed one-core throughput on all five routes or request patterns. Each server ran three times with 64 persistent connections, 350 ms of warmup and a 1,050 ms timed window per route. The client checked every status and body. These short loopback runs do not establish sustained capacity at a fixed tail latency.

| One-core test | Lumora replies/s | Next highest replies/s |
| --- | ---: | --- |
| Plaintext | 105,436 | Bun.serve 92,110 |
| JSON | 102,744 | Bun.serve 86,690 |
| User lookup | 100,564 | Elysia 82,702 |
| JSON POST | 94,790 | Fiber 63,127 |
| Pipelined JSON, depth 16 | 1,344,847 | Bun.serve 925,857 |

The median per-run p99 for a single outstanding JSON request was 2.214 ms for Lumora and 2.317 ms for Bun.serve. A separate four-core Lumora run reached 267,917 JSON replies/s with a median p99 of 1.193 ms.

[Frameworks and reproduction](../../bench_frameworks/linux/) · [All 12 configurations](samples/frameworks.json)

## Compiler latency and binary size

The quick check averages 50 builds of `fib.lm`. The rebuild test separately interleaves 30 rounds of compiling the Luma compiler sources, after two warmups.

| Host | Average fib build | Hello bytes | Fib bytes | Assembly compiler rebuild | Self-hosted rebuild |
| --- | ---: | ---: | ---: | ---: | ---: |
| x86-64 | 0.743 ms | 403 | 2,918 | 49.69 ms | 46.36 ms |
| ARM64 | 0.539 ms | 419 | 1,244 | 80.45 ms | 89.09 ms |

[Compiler measurements](samples/compiler.txt) · [Quick check](../../run_bench.sh) · [Self-host comparison](../../selfhost.py)

## Repeat the desktop measurements

Use a quiet host. Adjust CPU numbers to match its topology. Put temporary files on the filesystem under test. Follow the linked runner guides for prerequisites and the web setup.

```sh
make && make bootstrap
taskset -c 5 python3 -B bench/bench20/compute.py --launches 3 --rounds 5 --output build/compute.json
taskset -c 7 python3 -B bench/bench20/linux_io_memory.py --rounds 7 --json build/io-memory.json
taskset -c 9 python3 -B bench/bench_stdlib/run_linux.py --rounds 5 --json build/libraries.json
taskset -c 9 bash bench/run_bench.sh
taskset -c 9 python3 -B bench/selfhost.py --sort --rounds 30
for seed in 173 5827
do
  taskset -c 14 python3 -B bench/compare/loops/run.py --clang clang --tuned --pgo --seed "$seed" -n 40 --json "build/loops-$seed.json"
done
for seed in 0 5827
do
  python3 -B bench/compare/files/run.py --cpu 14 --sizes 4096 --matched --clang clang --tuned --pgo --seed "$seed" --rounds 40 --mib 1 --cases read-bytes write-bytes --json "build/files-$seed.json"
done
```
