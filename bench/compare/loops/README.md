# Four checked loop workloads

Run from the repository root after `make`. This example uses logical
CPU 7 on Linux. Pick an available CPU and keep it fixed for all builds.

```sh
for seed in 173 5827; do
    taskset -c 7 python3 -B bench/compare/loops/run.py -n 40 --seed "$seed" \
        --clang clang --pgo --json "loops-$seed.json"
done
```

The runner verifies answers against Python, warms up each executable
once, shuffles the build order within each round and checks the answer
again on every run. Timing starts after input loading. It includes the
start signal and the reply. See [the tuning options](../sort/README.md#comparing-tuned-builds)
for tool requirements and the [profile definitions](../profiles.py)
for all flags. Training uses a different seed from the timed input.

## One machine and two inputs

The table shows median milliseconds over 40 rounds on a Ryzen 9 5950X
running Linux x86-64. Each row selects the fastest verified median per
language. Checked Luma at `639359f` used `--release --single-core`.
GCC 16.2 and Clang 23.1 used `-O3` and Rust 1.100.1 used
`-C opt-level=3`. The 12 competing builds include portable, native,
native with LTO and native with LTO and PGO. Clang was the fastest
C compiler in these eight rows. [All samples](samples.csv) include
every build, executable sizes and the slower rounds.

| Workload | Seed | Luma | C | Rust |
| --- | ---: | ---: | ---: | ---: |
| Nested loops | 173 | 0.0908 | 0.1168 | 0.1106 |
| Nested loops | 5827 | 0.0955 | 0.1217 | 0.1155 |
| Integer GCD | 173 | 1.0932 | 1.3272 | 2.0933 |
| Integer GCD | 5827 | 2.7914 | 3.0536 | 3.1154 |
| ASCII lower bound first | 173 | 0.1791 | 0.7218 | 0.7138 |
| ASCII lower bound first | 5827 | 0.1822 | 0.7332 | 0.7296 |
| ASCII upper bound first | 173 | 0.1804 | 0.7298 | 0.7043 |
| ASCII upper bound first | 5827 | 0.1847 | 0.7403 | 0.7330 |

The nested loop sums a masked expression over 1,024 by 1,024 pairs.
The compiler packs eligible checked sums into SSE2 lanes and guards
the input range. The GCD test runs Euclid's algorithm on 100,000
pairs. A single width check lets the generated loop use unsigned
32-bit division when both inputs fit. The two ASCII tests perform
32 passes over the same 32,769 bytes with the comparisons reversed.
These tests cover recognizable loop shapes. Changing the expression,
bounds or observable effects can change which optimizations apply.

## What changed in Luma

A [separate paired comparison](paired.csv) on CPU 9 ran the same
`loops.lm` source with Luma 0.10.11 and the 0.10.12 development build
at `9a923ab`. Each round ran both binaries in randomized order after
one warmup. For seed 5827 the median nested-loop time fell from
0.6996 to 0.0933 ms. GCD fell from 3.0561 to 2.7809 ms and the two
ASCII orders went from about 1.05 to 0.18 ms. The combined executable
grows because it contains both guarded fast paths and general code.
Compare [access logs](../logs/), [sorting](../sort/) and
[rendering](../render/) for workloads where Luma still trails.

## Repeat with the shift comparison change

The same commands on CPU 7 with checked Luma `fe473b8` produced the
following median times in milliseconds. Each compiler column uses the
fastest median of its verified builds. [All 40 rounds](recheck.csv)
include portable, native, LTO and PGO alternatives for GCC, Clang and
Rust. These are separate sessions, so differences from the earlier
table include changes in machine load.

| Workload | Seed | Luma | GCC | Clang | Rust |
| --- | ---: | ---: | ---: | ---: | ---: |
| Nested loops | 173 | 0.0968 | 0.2596 | 0.1245 | 0.1179 |
| Integer GCD | 173 | 1.1210 | 1.4497 | 1.3528 | 2.1486 |
| ASCII lower bound first | 173 | 0.1823 | 0.9376 | 0.7356 | 0.7318 |
| ASCII upper bound first | 173 | 0.1810 | 0.9292 | 0.7315 | 0.7255 |
| Nested loops | 5827 | 0.0947 | 0.2538 | 0.1217 | 0.1155 |
| Integer GCD | 5827 | 2.7718 | 3.2208 | 3.0288 | 3.0906 |
| ASCII lower bound first | 5827 | 0.1813 | 0.9287 | 0.7307 | 0.7247 |
| ASCII upper bound first | 5827 | 0.1808 | 0.9288 | 0.7310 | 0.7246 |
