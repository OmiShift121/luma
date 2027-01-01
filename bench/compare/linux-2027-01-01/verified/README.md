# Linux measurements for Luma 0.11.0 development

On 1 January 2027, Luma built its own compiler faster than the assembly compiler on both Linux machines. Programs produced by the assembly compiler still finished the eleven compute kernels sooner. These are two different measurements.

| Workload | [Baseline](../) | Follow-up | Goal |
| --- | ---: | ---: | ---: |
| Self-hosted x86-64 compute | 20.565 ms | 12.789 ms | ≤7.39 ms |
| Self-hosted x86-64 file writes | 112.424 ms | 4.579 ms in suite, 4.391 ms paired | ≤4.50 ms |
| x86-64 CRC32 batch | 964.93 ms | 7.547 ms | ≤8.35 ms |
| Self-hosted x86-64 string loop, peak RSS | 18,688 KiB | 840 KiB in suite, 788 KiB paired | ≤1,596 KiB |
| Self-hosted ARM64 compiler rebuild | 89.09 ms | 70.82 ms | ≤80.45 ms |

The desktop was a Ryzen 9 5950X running Linux x86-64. The ARM64 device was a Tensor G4 running Debian 13 with 4 KiB pages. CPU affinity was fixed, but some desktop suites ran concurrently. Device temperature and clock speed were uncontrolled. Comparisons apply to the workloads and settings shown. See the [baseline study](../#matched-comparisons) for separately tuned C and Rust builds.

The baseline used [f5211f6](https://github.com/luma-lang/luma/commit/f5211f6). The wider follow-up used the source tree of [6e30f61](https://github.com/luma-lang/luma/commit/6e30f61). Two desktop reports recorded the previous HEAD during staging, so their `source_tree` fields identify the measured files. The [paired file and memory test](samples/paired.json) used [ba33dc3](https://github.com/luma-lang/luma/commit/ba33dc3). Final compute and rebuild runs used [256eb53](https://github.com/luma-lang/luma/commit/256eb53), tree `1117a87453255edf6b0b37869dab42333dab56ff`. Machine-specific paths in the [samples](samples/) use placeholders.

## Compute and development loop

All [21 desktop entries](samples/compute.json) matched 154 reference values per launch. In this run the assembly compiler's output led at 7.393 ms, followed by C at 10.927 ms and Rust at 12.054 ms. Self-hosted output took 13.824 ms, then [13.745 ms](samples/compute-current.json) after the string fixes. The [ARM64 comparison](samples/arm-compute.json) covered five entries with one launch each.

The final two-compiler runs sum eleven kernel medians over three launches. Build, check and repair measure the benchmark program over five rounds on [x86-64](samples/compute-final.json) and three on [ARM64](samples/arm-final.json). Repair includes rejecting a bad edit and accepting the correction.

| Host and compiler | Compute (ms) | Build (ms) | Check (ms) | Repair (ms) |
| --- | ---: | ---: | ---: | ---: |
| x86-64 assembly | 7.147 | 2.05 | 1.58 | 3.38 |
| x86-64 self-hosted | 12.789 | 1.98 | 1.65 | 3.50 |
| ARM64 assembly | 9.090 | 2.16 | 1.88 | 4.00 |
| ARM64 self-hosted | 19.210 | 2.23 | 1.95 | 3.98 |

Prime testing, radix sort and nested loops account for about 3.0 ms of the remaining 5.6 ms x86-64 difference. A separate 40-pair check of immediate shifts and multiplications reduced the kernel total from 13.736 to 13.230 ms. String processing increased from 1.077 to 1.114 ms in that comparison.

## Files, TCP and HTTP

The [desktop suite](samples/io-memory.json) ran seven rounds with 21 file entries and 20 socket entries. Each file batch read or replaced a warm 4 KiB file 1,000 times on ext4 without fsync. Socket clients checked 5,000 sequential replies on one loopback connection. The [ARM64 subset](samples/arm-io-memory.json) used tmpfs.

| Host and compiler | Read (ms) | Write (ms) | TCP echoes/s | HTTP replies/s |
| --- | ---: | ---: | ---: | ---: |
| x86-64 assembly | 2.662 | 4.451 | 49,012 | 47,764 |
| x86-64 self-hosted | 2.691 | 4.579 | 48,621 | 47,353 |
| ARM64 assembly | 2.118 | 3.106 | 134,419 | 134,214 |
| ARM64 self-hosted | 1.955 | 3.816 | 133,419 | 130,959 |

LuaJIT led the desktop socket tests at 49,307 TCP and 50,686 HTTP replies/s. Reusing same-size file storage reduced the self-hosted write median from 110.343 to 4.391 ms in [40 paired rounds](samples/paired.json). The assembly result moved from 4.415 to 4.444 ms. Both builds ran on CPU 7 with two warmups and shuffled order using seed 2027. The wider run exceeded the 4.50 ms goal by 0.079 ms.

## Memory and compiler footprint

Across [22 desktop entries](samples/io-memory.json), both Luma hello programs used 788 KiB peak RSS. During 200,000 temporary string allocations, the assembly and self-hosted programs reached 788 and 840 KiB respectively. Compiling that workload took 852 and 812 KiB peak RSS in a single measurement. The paired string test fell from 18,688 to 788 KiB for both compilers, near the launcher floor. Eligible loops reuse storage. A loop allocating multiple slabs per iteration can still grow.

## Standard library

The [desktop results](samples/libraries.json) cover 21 configurations including two C compilers. Luma led matching random-number generators at 2.497 ms for five million draws and clock calls at 17.159 ms. Paths took 11.066 ms in Luma and 0.709 ms in Zig. Clock and path APIs vary by language. The tables in the sample file retain the individual operations and missing entries.

## Production libraries

The ten desktop configurations used five rounds and a 64 KiB input where applicable. The x86-64 ChaCha20-Poly1305 batch now completes in 45.867 ms. A separate test compares the output with a known answer. [ARM64](samples/arm-libraries.json) took 32.344 ms over three rounds. CRC32 led the desktop batch at 7.547 ms, consistent with a [40-pair repeat](samples/runtime-pairs.json) at 7.50 ms. Gzip compression and decompression took 4.758 and 5.472 ms, down from 35.93 and 36.43 ms. Each decoder used its own stream. Luma produced 841 bytes against 292 bytes for GCC and Rust.

## Web frameworks

Lumora led all five one-core cases in the [framework run](samples/web.json). Each measurement used 64 loopback connections, 350 ms warmup, three 1.05-second samples and client CPUs separate from the server. The client verified replies. The four-core entry ran separately and reached 278,950 JSON replies/s.

| One-core endpoint | Lumora median replies/s |
| --- | ---: |
| Plaintext | 114,837 |
| JSON | 115,105 |
| User lookup | 107,291 |
| JSON POST | 105,219 |
| Pipelined JSON, depth 16 | 1,414,780 |

## Compiler latency and binary size

The [compiler logs](samples/compilers.txt) include intermediate and final trials. Rebuilding the compiler from Luma source took the following median times after two warmups, with order randomized within each round.

| Host | Rounds | Assembly compiler | Self-hosted compiler |
| --- | ---: | ---: | ---: |
| Ryzen 9 5950X | 40 | 50.38 ms | 42.80 ms |
| Tensor G4 | 30 | 74.75 ms | 70.82 ms |

The [quick check](../../../run_bench.sh) averages 50 builds of `fib.lm`. On x86-64 the median of five such averages was 0.784 ms. One earlier run under load took 15.896 ms. The assembly compiler produced a 403-byte hello, 2,916-byte Fibonacci executable and 512-byte MBR. ARM64 averaged 0.507 ms and produced 419, 1,245 and 512 bytes respectively.

The [release comparison](samples/release.json) interleaved 40 runs of the math example across four settings, after two warmups. Both assembly compilers printed checksum `337164071` and produced the same file sizes in each mode. Timings varied considerably, particularly with multiple cores.

| Mode | 0.10.12 min / median (ms) | 0.11.0 dev min / median (ms) | Math bytes |
| --- | ---: | ---: | ---: |
| Debug | 11.00 / 19.50 | 11.06 / 21.93 | 5,348 |
| Debug, single core | 40.68 / 42.35 | 40.61 / 43.18 | 2,649 |
| Release | 11.03 / 21.65 | 10.92 / 17.59 | 5,465 |
| Release, single core | 40.92 / 43.14 | 40.94 / 42.40 | 2,718 |

## Reproduction

Use the [desktop commands and prerequisites](../#repeat-the-desktop-measurements) and the [web runner](../../../bench_frameworks/linux/). For the final comparison, start from a clean build and change CPU numbers to match your host.

```sh
make && make bootstrap
taskset -c 5 python3 bench/bench20/compute.py --only Luma,Luma-Selfhost --launches 3 --rounds 5 --output build/final.json
taskset -c 9 python3 bench/selfhost.py --sort --rounds 40
```

On the Tensor G4, use CPU 7, three compute rounds and 30 rebuild rounds. The [bootstrap guide](../../../../compiler_selfhost/) describes language limits and stage verification. A successful rebuild alone cannot verify every program or every diagnostic.
