# Access log reporting

[report.py](report.py) creates a batch of rotated access logs, builds
[Luma](report.lm), [C](report.c) and [Rust](report.rs) reporters and
checks their output against a Python regular expression and integer sums.
To reproduce the comparison from the repository root, run

```sh
make
python3 -B bench/compare/logs/report.py --check --rows 50000
python3 -B bench/compare/logs/report.py --clang clang --pgo -n 40 --json report.json
```

The default build uses checked Luma release mode on a single core, GCC
`-O3` and Rust `opt-level=3`. Set `CC` to choose a different C compiler.
`--clang clang` adds Clang. `--tuned` adds native CPU and native LTO
builds. `--pgo` includes those profiles and trains each C and Rust LTO
build on a second batch with the same number of rows and a different
seed. This needs a compatible `llvm-profdata` and compiler profiling
runtimes. On Linux, prefix the command with `taskset -c 5` to keep all
processes on logical CPU 5 if that CPU is available.

## Input and output

Each file has up to 65,534 bytes. Each program reuses a 65,535-byte
buffer and rejects a full buffer to detect truncation. Records have
three unquoted ASCII fields, one per line. For example,

```text
200,4096,501
503,27,500001
404,,30
```

The first field is a three-digit HTTP status from 100 through 599.
Response size in bytes and elapsed time in microseconds each accept one
through nine digits. Files use LF or CRLF. The final line can omit its
newline. The example produces

```text
requests=2 errors=1 bytes=4123 slow=1 peak_us=500001 invalid=1
```

All reporters use a single forward scan, accumulate decimal digits and
commit a row only after validating all three fields. They count 5xx
responses, requests taking over 500,000 microseconds and malformed rows
separately. An unreadable or oversized file prints `input error` and
exits with code 2. The differential checks cover both failures, empty
files, embedded NUL bytes, malformed rows, exact field limits, line
endings, threshold values and a maximum-size input.

## What the measurement includes

The default workload is 200,000 rows (`--rows`) with variable field
widths, about 1% malformed records and a mix of line endings. Set
`--seed` to change it. Each invocation includes process startup, file
opens, reads, parsing, aggregation, summary output and process exit.
Generation, compilation and the Python comparison are outside the timed
interval. The harness verifies every binary on the entire batch before
timing, randomizes order each round and checks every timed output.
Repeated reads normally use the OS page cache.

The JSON contains the seed, summary, compiler versions, flags, executable
sizes and individual wall times. With five or more rounds the shared
[comparison helper](../profiles.py) also reports paired time differences
against each language's fastest median build. A positive difference
means Luma took longer. A single machine and input distribution cannot
establish a general speed ranking.

The original [run.py](run.py) remains available for the small two-column
CSV startup comparison. Its format and workload differ from this study.

## Checked byte loops on x86-64

Use `--baseline-luma` to include a second compiler in every round.
Both compile the same reporter with the same flags. Each must pass the
edge cases and match the Python result on every timed run. The runner
always compares the build passed to `--luma` with the other builds.

```sh
for seed in 123456789 422462129; do
  taskset -c 5 python3 -B bench/compare/logs/report.py \
    --baseline-luma /path/to/older/luma --clang clang --pgo \
    --seed "$seed" -n 48 --json "logs-$seed.json"
done
```

The x86-64 backend can load a byte directly from a checked fixed array,
increment a private counter without a branch and jump back to the top
of a range loop from an early `continue`. The reporter source stayed
the same. Its binary shrank by 19 bytes.

On Linux 7.4.0 on a Ryzen 9 5950X, we compared `560604a` and `9faaa30`
on 200,000 rows in 48 files. The table shows median milliseconds
for Luma and the fastest profile of each other compiler. The
[48 rounds](checked-loops.csv) include all 14 builds. The host also
ran tests on other cores.

| Seed | Luma before | Luma after | GCC 16.2 | Clang 23.1 | Rust 1.100.1 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 123456789 | 7.777 | 6.014 | 5.354 | 6.728 | 6.417 |
| 422462129 | 7.755 | 5.990 | 5.362 | 6.704 | 6.419 |

The paired median reduction was 22.5% and 22.8%. Luma finished ahead
of Clang and Rust on both seeds. GCC with native tuning, LTO and PGO
finished first. Luma took 13.1% and 11.4% longer than that build.

## Measuring the x86-64 branch change

On a Ryzen 9 5950X running Linux x86-64, the same Luma source took
about 31% less time after the compiler started emitting direct branches
for chained conditions. Both Luma compilers were built from `cb88763`.
The second included only the x86-64 change in `639359f`. Each study used
CPU 5, 200,000 rows in 48 files, 40 rounds and all 13 build profiles
including PGO. Times below are medians in milliseconds. The C and Rust
columns use the fastest build of each compiler in the second study.

| Seed | Luma before | Luma after | GCC 16.2 LTO + PGO | Clang 23.1 | Rust 1.100.1 LTO |
| --- | ---: | ---: | ---: | ---: | ---: |
| 123456789 | 10.493 | 7.170 | 5.274 | 6.615 | 6.259 |
| 422462129 | 10.304 | 7.138 | 5.244 | 6.664 | 6.313 |

[All samples](samples.csv) include both studies and each build.
The Luma executable shrank from 3,991 to 3,558 bytes. GCC, Clang and
Rust still finished this workload faster. The two Luma compilers ran
in separate studies, so their medians are descriptive. The paired
intervals in each JSON file compare builds within that study.
