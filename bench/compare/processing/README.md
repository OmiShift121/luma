# Vector growth, JSON integers and ASCII folding

Run from the repository root with Python 3.9+, `rustc` 1.66+ and a built Luma compiler:

```sh
python3 bench/compare/processing/run.py --rounds 45
python3 bench/compare/run_all.py --only processing -n 5
```

To compare against an earlier compiler, pass its executable with `--baseline`.
On Linux, `--cpu` pins the harness and its children to one available CPU.
The following commands reproduce the two input sets below:

```sh
python3 bench/compare/processing/run.py --baseline /path/to/older/luma \
  --cpu 2 --rounds 45 --cc gcc --checked-rust --json processing.json
python3 bench/compare/processing/run.py --baseline /path/to/older/luma \
  --cpu 2 --rounds 45 --cc gcc --checked-rust --json holdout.json \
  --seed 96 --appends 65539 --integers 3173 --nonnegative --bytes 16393 --batches 4
```

## Timed work

| Case | Default workload |
| --- | --- |
| `append` | Grow an empty vector with 262,144 signed 64-bit values, sum the elements in order and release the vector. |
| `append32` | Same loop with signed 32-bit elements and a signed 64-bit sum. |
| `json` | Scan a flat JSON array of 8,000 integers 16 times, summing signed decimal values. Input is valid by construction. The scanner handles only this subset of JSON. |
| `fold` | Lowercase 32 KiB of printable ASCII into a new buffer, then compute a 64-bit FNV-1a hash. Repeat 16 times. |
| `inline` | Fold each byte during hashing, using the same input and 16 passes. |

`--cases` selects workloads. The default seed is 173. Each vector element is
`(i ^ seed) + seed`, increasing the seed by one for each additional vector
in the same process. No implementation reserves the final capacity. The JSON
generator samples integers from −9,999 through 9,999, or 0 through 9,999 with
`--nonnegative`. Python computes the expected sums and hashes independently,
including wrapping the accumulated checksum to 64 bits. A mismatch stops the run.

The harness warms each case once and shuffles program order each round.
Each child loads its input and signals readiness. Timing starts when Python
sends `go` and ends when it receives the checksum, including one pipe exchange.
`--batches` repeats whole workloads in that process and divides elapsed time
by the repeat count. It changes allocation and cache reuse. `--json` saves
the timed samples and medians in nanoseconds per workload.

Luma uses `--release --single-core` with overflow and bounds checks. Rust
uses `-C opt-level=3 -C target-cpu=native`; `--checked-rust` adds a second
build with `-C overflow-checks=yes`. The optional `--cc` build uses GCC or
Clang with `-std=c11 -O3 -march=native`. C doubles capacity with `realloc`.
Rust's `black_box` and a compiler barrier in C keep repeated reads observable.
All three implementations use wrapping hash arithmetic.

## Linux x86_64 measurements

Intel Xeon (Sapphire Rapids) VM, Linux 6.12, CPU 2, Rust 1.101.0 and GCC 14.2.
Each cell is the median of 45 rounds in **milliseconds per workload**.
These are independent workloads. The input distribution, allocator and CPU
can all affect rankings.

| Default input | Luma `cce0948` (ms) | Luma `6f8f402` (ms) | Rust (ms) | Checked Rust (ms) | GCC (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Append i64 + sum | 2.0450 | 1.6368 | 1.5617 | 1.7257 | 1.4801 |
| Append i32 + sum | 1.4095 | 0.7294 | 0.6923 | 0.8542 | 0.6110 |
| JSON integers | 2.2918 | 1.5576 | 0.7925 | 1.4396 | 1.2677 |
| Lowercase + hash | 4.6985 | 1.0264 | 0.7276 | 0.7287 | 2.6430 |
| Inline lowercase + hash | 1.5886 | 1.0268 | 0.7264 | 0.7264 | 1.8753 |

| Second input, four workloads per process | Luma `cce0948` (ms) | Luma `6f8f402` (ms) | Rust (ms) | Checked Rust (ms) | GCC (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Append i64 + sum | 0.3550 | 0.2837 | 0.1650 | 0.1994 | 0.1370 |
| Append i32 + sum | 0.3606 | 0.1970 | 0.1113 | 0.1515 | 0.0941 |
| JSON integers | 0.5412 | 0.3324 | 0.1443 | 0.2922 | 0.2814 |
| Lowercase + hash | 2.1429 | 0.5573 | 0.3519 | 0.3521 | 1.2600 |
| Inline lowercase + hash | 0.3974 | 0.3585 | 0.3470 | 0.3413 | 0.6454 |

Both Luma builds ran the same source. In a second 45-round run with the
default input, Luma again took about 20% less time for i64 appends, 47%
less for i32 appends, 31% less for JSON and 78% less for lowercase then
hash. Inline folding varied more: 11% less time on the repeat versus 35%
in the first run. Both Rust builds remained faster on text; the checked
build had the lowest inline median on the second input. See
[warm file reads](../files/README.md) for the effect of moving string
checks into a separate helper.

## Changing one expression

`loop_shapes.py` takes two functions from the [race emitter](../../race/build.py)
and changes one expression in each. Run on Linux x86-64 with Python 3.11+:

```sh
python3 bench/compare/processing/loop_shapes.py --baseline /path/to/older/luma \
  --cpu 2 --rounds 32 --json loops-2.json
python3 bench/compare/processing/loop_shapes.py --baseline /path/to/older/luma \
  --cpu 1 --rounds 32 --json loops-1.json
```

Both compilers use `--release --single-core` with checks on. Each process
runs seeds 1 through 14 after the `go` signal. The timer includes one pipe
exchange and any file reads. The script checks the sum against the Python
kernels, drops one warmup process per build, then rotates all four builds
through each position. Each cell is the median elapsed time per call over
32 processes on a Linux 6.12 Xeon (Sapphire Rapids) VM. Baseline: `30a2fde`.

| CPU | Kernel | Original before (ms) | Original after (ms) | Variant before (ms) | Variant after (ms) |
| ---: | --- | ---: | ---: | ---: | ---: |
| 2 | Primes | 0.9889 | 0.9855 | 3.0991 | 1.0070 |
| 2 | Decimal scan | 0.4015 | 0.3899 | 1.4608 | 0.3926 |
| 1 | Primes | 0.9968 | 1.0157 | 3.1732 | 1.0071 |
| 1 | Decimal scan | 0.3776 | 0.3779 | 1.4062 | 0.3775 |

The variants put `x` first in `x >= d * d` or group `c - 48` before adding
it to `value * 10`. Both decimal expressions agree for these five-digit
inputs. Near `i64` limits the intermediate sum can overflow in just one
spelling. The [codegen tests](../../../tests/cli/loop_shapes.py) check
both paths and the location of the failing operator.
