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

## Fixed array indexing

On x86-64, some fixed `i64` array accesses copied the index to `rax`
immediately before using it in a memory operand. The compiler now uses
the original register when it can drop that copy. The bounds check still
runs when the compiler cannot prove the index is valid. Checked additions
and subtractions still trap on overflow.

We compared the same source with `926d1ac` and the updated compiler on
CPU 9 of a Ryzen 9 5950X running Linux 7.4.0. Both used
`--release --single-core`. The [paired runner](compare_luma.py) checks
the output of every process against a Python reference. For each seed it
randomizes the order within four warmup pairs and 80 measured pairs.
The [samples](index-paired.csv) include process startup. The final column
shows the median percentage change within pairs and a 95% bootstrap
interval from 4,000 resamples. Negative values mean less time.

```sh
taskset -c 9 python3 -B bench/compare/sort/compare_luma.py \
  /path/to/926d1ac/build/luma ./build/luma --csv index-paired.csv
```

| Seed | Before, ms | After, ms | Paired change (95% interval) |
| ---: | ---: | ---: | ---: |
| 123456789 | 3.524 | 3.384 | −3.84% (−4.95% to −2.34%) |
| 422462129 | 3.528 | 3.445 | −2.67% (−3.94% to −1.37%) |
| 42 | 3.610 | 3.455 | −4.85% (−6.58% to −2.80%) |
| 0 | 3.481 | 3.450 | −0.69% (−3.79% to +0.66%) |
| 2147483647 | 3.526 | 3.405 | −3.79% (−5.63% to −1.14%) |

Four seeds showed an improvement. The interval for seed 0 includes zero.

We also reran the [37-build comparison](index-tuned.csv) on CPU 9 with
the same flags and toolchains as above. Each value is the best median
time in milliseconds for that compiler over 40 rounds. The first set of
timings overlapped a test suite on the host. Compare implementations
within the same run. Use the paired measurements above to isolate the
compiler change.

| Input seed | Luma | GCC | Clang | Rust |
| --- | ---: | ---: | ---: | ---: |
| 123456789 | 3.651 | 3.580 | 3.288 | 3.390 |
| 422462129 | 3.381 | 3.347 | 3.004 | 3.113 |

The Luma binary shrank from 7,155 to 7,056 bytes in this harness.
On the first seed, Clang with native tuning and LTO led. Luma took
11.55% longer (95% interval +10.35% to +14.26%) and 9.94% longer
than native Rust (+5.48% to +13.34%). On the second seed, the fastest
Clang and Rust builds also used profile-guided optimization. Luma took
12.07% longer than Clang (+11.09% to +13.76%) and 8.07% longer than
Rust (+7.04% to +10.98%).

## Slice checks in the verification loop

On x86-64, the compiler can prove that both `xs[i]` and `xs[i - 1]`
are in bounds for an immutable counter in `1..xs.len()`. It can also
share return code between branches that return the same boolean.
This helps the loop that checks whether the result is sorted. The
radix implementation and input generator stayed the same.

We compared `9faaa30` and `132cc3b` on CPU 5 of the same Ryzen 9 5950X.
Run [compare_luma.py](compare_luma.py) with the two compiler paths
and `--rounds 100` to repeat the [five paired runs](slice-paired.csv).
The times include input generation, sorting and verification.

| Seed | Before (ms) | After (ms) | Paired time change | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| 123456789 | 3.274 | 3.196 | −2.74% | −3.52% to −2.11% |
| 422462129 | 3.319 | 3.226 | −2.68% | −3.65% to −2.02% |
| 42 | 3.296 | 3.230 | −2.30% | −3.04% to −1.64% |
| 0 | 3.285 | 3.210 | −2.60% | −3.03% to −1.93% |
| 2147483647 | 3.289 | 3.207 | −2.25% | −2.90% to −1.62% |

We also ran [all 37 builds](slice-tuned.csv) with `--radix-only --clang
clang --pgo -n 48` on CPU 5. Other cores were running tests. Each column
shows the best median in milliseconds for that compiler. Luma's
executable shrank from 7,056 to 6,906 bytes. Clang with native tuning,
LTO and PGO finished first on both seeds.

| Seed | Luma | GCC 16.2 | Clang 23.1 | Rust 1.100.1 |
| --- | ---: | ---: | ---: | ---: |
| 123456789 | 3.311 | 3.355 | 3.049 | 3.137 |
| 422462129 | 3.266 | 3.332 | 2.972 | 3.076 |
