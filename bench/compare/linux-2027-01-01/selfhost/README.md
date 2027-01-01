# Luma self-hosting measurements on Linux

## Development build on Linux x86-64

[Revision `fd10b0b`](https://github.com/luma-lang/luma/commit/fd10b0bc0d869791b1d2abbf6994938dcce76862) ran
on logical CPU 12 of an AMD Ryzen 9 5950X with Linux 7.4.0. Both Luma
compilers report version 0.11.0. The development build includes the new
diagnostics, worker support and editor commands.

### Rebuilding the same compiler

Each row uses the same source tree and one compiler process per command.
The [40 recorded rounds](samples/rebuild-fd10b0b.json) followed two warmups.
We measured process launch through exit, checked every binary against its
compiler's first output and excluded the verification time.

| Compiler | Median check | Median rebuild | Rebuilt binary |
| --- | ---: | ---: | ---: |
| Assembly compiler | 49.66 ms | 61.50 ms | 907,073 B |
| Self-hosted compiler | 34.22 ms | 50.65 ms | 1,149,323 B |

### Running the generated programs

[Ten measured launches](samples/programs-fd10b0b.json) followed one warmup
for each program. Each program ran in each position twice. Each launch
included startup, file reads, eleven workloads with fourteen seeds each,
and output. All 154 answers matched the Python reference on every launch.
These whole-program times include more work than the individual kernel
timings below. Compare programs within this table.

| Program | Median runtime | Executable |
| --- | ---: | ---: |
| Luma, assembly compiler | 103.11 ms | 8,495 B |
| Luma, self-hosted compiler | 141.98 ms | 9,045 B |
| C, Clang `-O3` | 156.25 ms | 28,920 B |
| Rust, `rustc -O` | 157.22 ms | 544,080 B |
| Go, `go build` | 205.02 ms | 2,501,937 B |

The self-hosted compiler rebuilt itself faster. The assembly compiler
produced the fastest and smallest executable in this run. Times vary by
machine, workload and compiler flags. The C, Rust and Go binaries use
their toolchains' default linking and debug information settings.

From the repository root, build and test the revision above, then run

```sh
make
make bootstrap BOOTSTRAP_SEED=build/luma
taskset -c 12 python3 -B bench/race/compare_compilers.py --rust --go --output build/programs.json
taskset -c 12 python3 -B bench/selfhost.py --rounds 40 --sort --output build/rebuild.json
```

## Earlier measurements

On January 1, 2027 we timed [ab5a0f4](https://github.com/luma-lang/luma/commit/ab5a0f44a2dc00d8bb7df270ffbd349f00bd5393)
on a Ryzen 9 5950X running Linux 7.4.0. Each run used one logical CPU.
The first run used CPU 5. Its sibling thread was busy during a spot check,
so we repeated the experiment on CPU 12. Both runs are included. Lower
times are better.

Self-hosted Luma rebuilt the compiler faster than the assembly compiler
in both runs. The difference on CPU 12 was 5.11 ms, or 9.4%. Luma
finished first in 39 of 40 rounds on CPU 12 and 10 of 40 on CPU 5.
TinyCC had the lowest median on CPU 5. For the eleven shared workloads,
the assembly compiler produced the fastest programs on both CPUs.

## Rebuilding the compilers

The two Luma rows build the same Luma source. TinyCC compiles its own C
source and reuses a configured runtime and system libraries. The amounts of
work differ. This comparison measures the wait for a working compiler on
each project. The next section compares programs solving the same problems.

Each entry gives the median followed by the minimum over 40 rounds.
[The runner](../../../selfbuild.py) shuffled the order in every round
and excluded two warmups. It timed compiler launch through exit with a fresh
output file and warm inputs. It excluded configuration, bootstrap,
validation and disk synchronization.

| Compiler build | CPU 12 (ms) | CPU 5 (ms) | Output bytes |
| --- | ---: | ---: | ---: |
| Luma built with Luma | 49.31 / 48.12 | 84.07 / 48.37 | 985,335 |
| Luma built with assembly compiler | 54.42 / 51.97 | 86.68 / 53.98 | 757,743 |
| TinyCC built with TinyCC | 54.69 / 53.68 | 83.35 / 53.43 | 440,044 |

Both self-hosted compilers reproduced their own executable byte for
byte. Each reference compiler built and ran its project's hello example.
Every timed output matched its reference. The raw [CPU 5](samples/selfbuild-cpu5.json)
and [CPU 12](samples/selfbuild-cpu12.json) reports include the command
lines, individually timed runs, compiler revisions and output hashes.

## Generated programs

Each of the five entries produced all 154 expected answers per launch.
Run time sums the medians of eleven kernels. Each launch uses five warmup
inputs and nine timed inputs per kernel, with five launches per compiler.
Build, check and repair show CPU 12 medians over seven warm rounds. The
repair cycle rejects an invalid edit and accepts its correction. Compiler
checks vary in scope. Times are milliseconds. Bytes measure the generated
benchmark executable.

| Compiler | Run CPU 12 | Run CPU 5 | Build | Check | Repair | Bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Luma assembly | 7.317 | 7.204 | 2.00 | 1.61 | 3.42 | 8,527 |
| Luma self-hosted | 13.330 | 13.707 | 1.92 | 1.66 | 3.43 | 7,245 |
| C (GCC) | 10.900 | 10.629 | 308.42 | 22.90 | 48.94 | 20,832 |
| Rust | 10.568 | 10.807 | 3036.14 | 52.66 | 114.49 | 424,512 |
| Go | 13.819 | 13.574 | 115.71 | 118.02 | 171.59 | 1,622,176 |

[CPU 12 samples](samples/compute-cpu12.json) and [CPU 5 samples](samples/compute-cpu5.json)
include per-kernel timings and exact flags for Luma, GCC 16.2.0,
Rust 1.100.1 and Go 1.27.5. On CPU 5, the [previous revision](samples/baseline-cpu5.json)
took 12.904 ms for self-hosted output. The checked build took 13.707 ms.
These runs were separate and subject to host load. The previous compiler
missed some integer traps, so their safety behavior also differs.

## Cost of checking operations

The [CPU 5](samples/generations-cpu5.txt) and [CPU 12](samples/generations-cpu12.txt)
generation comparisons interleave the earlier self-hosted compiler
(`e42a740`), the current one and the full compiler on the same current
sources. On CPU 12 the previous compiler took 45.95 ms to build these
sources. The current compiler took 49.58 ms. The two compilers emit
different executables. Only the current self-hosted compiler reproduced
the current verified binary. Each program's output was checked on every run.
The math checksum
was 337164071 and the sort checksum was 89674. Adding runtime checks grew
self-hosted release math from 2,638 to 2,865 bytes, sort from 5,599 to
5,829 bytes and hello from 1,035 to 1,083 bytes.

In a separate Linux x86-64 Healthcheck run, 48 probes ran for 400 cycles.
Before loop storage reuse, sampled RSS rose from 940 to 10,944 KiB. After
reuse it stayed at 100 KiB with three open files. The [regression test](../../../../tests/cli/selfhost_libraries.py)
checks the release memory bound. The optimization requires temporary
values to stay local to a loop iteration.

### Linux ARM64 under QEMU

These [emulated results](samples/arm64-qemu.json) include emulator startup.
They measure the cost under QEMU and cannot predict native ARM64 timing.
Each cell shows the median and minimum of 40 shuffled runs on CPU 5 after
two warmups. We cross-compiled both revisions with `--target linux-arm64 --release`
and compared stdout on every run to the full compiler's native output.

| Program | Previous (ms) | Checked (ms) | Previous bytes | Checked bytes |
| --- | ---: | ---: | ---: | ---: |
| Math | 243.25 / 238.62 | 326.70 / 319.85 | 3427 | 3675 |
| Sort | 82.68 / 81.12 | 93.71 / 92.18 | 5809 | 6141 |

## Reproduce the measurements

Use the Luma revision above and a separate checkout of
[TinyCC at ec246b3](https://github.com/TinyCC/tinycc/tree/ec246b34fea6d0ff5851f954194a9cfa392067ce).
Run `./configure && make tcc libtcc1.a` in the TinyCC checkout.
On systems with nonstandard C library locations, set the include paths,
library paths, startup directory and interpreter at configure time.
Save a copy of `build/luma-selfhost` built at `e42a740` to compare generations.

```sh
make
make bootstrap BOOTSTRAP_SEED=build/luma
make selfhost-parity
taskset -c 12 python3 -B bench/selfbuild.py --tinycc ../tinycc --rounds 40 --output build/selfbuild.json
taskset -c 12 python3 -B bench/bench20/compute.py --only Luma,Luma-Selfhost,C,Rust,Go --rounds 7 --launches 5 --output build/compute.json
taskset -c 12 python3 -B bench/selfhost.py --sort --rounds 40 --previous /path/to/previous/luma-selfhost
```

Choose an available logical CPU and fresh output file names for each run.
