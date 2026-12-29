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
