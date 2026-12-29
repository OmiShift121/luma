# Signed integer sort

Run from the repository root with Python 3.9 or later, GCC and Rust. Use
`CC=clang` to substitute Clang or `--clang clang` to include both C compilers.

```sh
make
python3 bench/compare/sort/radix.py --check
python3 bench/compare/sort/radix.py -n 40
```

The default run builds ten programs. Each language runs quicksort and
the adaptive radix sort. C and Rust also run fixed 8-bit and 11-bit
passes. The adaptive implementations in [Luma](../../../std/core/sort.lm),
[C](radix.c) and [Rust](radix.rs) use insertion sort below 64 items and
skip already sorted runs. From 4,096 items they sample 128 keys. If
the range needs 17 to 21 bits, one scan checks every key and counts the
low 11 and high 10 bits together. An outlier restarts the sort with a full
range scan before either buffer changes.

[Correctness tests](radix_checks.py) feed each radix implementation
28 arrays and compare every output value with Python's `sorted()`.
Cases include empty inputs, duplicates, threshold sizes, both signed
limits, unequal key ranges and outliers immediately after the sample
or at the last element. Use `--check` to run just these tests.

## Comparing tuned builds

On Linux choose an available CPU and keep other work off that core.
The PGO comparison needs a compatible `llvm-profdata` on PATH, the
compiler profiling runtimes and a linker that handles LTO.

```sh
for seed in 123456789 422462129; do
  taskset -c 9 python3 bench/compare/sort/radix.py --radix-only --clang clang \
    --pgo --seed "$seed" -n 40 --json "radix-$seed.json"
done
```

- Luma uses `--release --single-core` with safety checks. C uses `-O3`
  and Rust uses `-C opt-level=3` with normal release overflow behavior.
- `--tuned` retains those builds and adds native CPU tuning, then native
  tuning with LTO. C uses `-march=native` and `-flto`. Rust uses
  `-C target-cpu=native` and `-C lto=fat -C codegen-units=1`.
- `--pgo` includes the tuned builds and adds profile-guided versions of
  the native LTO programs. Each trains on a separate seed, obtained by
  flipping bit 30 of the evaluation seed. The differential tests cover
  the underlying portable, native and LTO implementations. Each training
  run, warmup and timed run must also match an independently computed
  checksum and pass the harness's sortedness, sum and XOR checks.
- `--radix-only` skips the three languages' quicksort controls. The
  scripts add scratch space once, then repeat input generation, sorting
  and verification 40 times on 10,000 signed keys per process. Timings
  include startup. There is one warmup per binary before shuffled rounds.
- `--json` records the tools, build flags, executable sizes and raw
  samples. With five or more rounds the runner pairs each round with
  the fastest median build per language. It resamples the paired time
  differences 10,000 times. A positive percentage means Luma took longer.
  The intervals describe the selected pair. Confirm on a fresh seed before
  drawing conclusions.

## Local measurements

On CPU 9 of a Ryzen 9 5950X running Linux 7.4.0 x86-64, we ran the two
commands above with GCC 16.2.0, Clang 23.1.7, Rust 1.100.1 and Luma
0.10.11 (builds `cbf3c22` and `0aa48ff`, respectively). The table shows
the fastest median for each compiler in milliseconds per process.
All four used the adaptive implementation.

| Input seed | Luma | GCC | Clang | Rust |
| --- | ---: | ---: | ---: | ---: |
| 123456789 | 3.419 | 3.383 | 2.964 | 3.114 |
| 422462129 | 3.452 | 3.321 | 2.937 | 3.063 |

Clang's native build and Rust's native LTO build with PGO led on both
seeds. GCC was quickest with native LTO on the first seed and native LTO
with PGO on the second. On the second seed Luma took 14.92% longer than
Clang (paired 95% interval +14.00% to +17.77%) and 10.40% longer than
Rust (+9.75% to +16.47%). These paired percentages can differ from
ratios of the separate medians.

[Raw samples](samples.csv) cover 37 builds per seed. The first part of
each name identifies the algorithm. The next part identifies the compiler
(`c` is GCC, `clang` is Clang, `rs` is Rust and `lm` is Luma).
`_native` adds CPU tuning, `_lto` uses CPU tuning with LTO and
`_lto_pgo` adds profile feedback to the LTO build.

## Repeat with the shift comparison change

For a shift by 1 through 31 bits, the x86-64 compiler can now test
whether the result is zero with one unsigned comparison. With the same
Luma source and 100 shuffled rounds on CPU 10, median times dropped from
3.518 to 3.467 ms on the first input and from 3.520 to 3.455 ms on the
second. The executable stayed at 7,148 bytes in this test. The
older `0aa48ff` build was still faster at 3.430 and 3.414 ms in those
rounds. [Paired samples](shift.csv) compare `3c23244` and `fe473b8`
with that earlier build. Each round also ran a loop alignment
experiment, discarded because it slowed the ASCII workload.

We repeated the [37-build comparison](recheck.csv) on CPU 9 with
checked Luma `fe473b8`, using the same commands and toolchains as above.
Each entry is the fastest verified median in milliseconds for that compiler.

| Input seed | Luma | GCC | Clang | Rust |
| --- | ---: | ---: | ---: | ---: |
| 123456789 | 3.476 | 3.353 | 2.972 | 3.098 |
| 422462129 | 3.418 | 3.304 | 2.917 | 3.047 |

On the second input, Luma took 16.58% longer than native Clang in paired
rounds (95% interval +16.27% to +17.61%) and 12.25% longer than Rust
with native tuning, LTO and PGO (+11.75% to +13.05%).
