# Luma, Calx and Blood on one CPU

The [Luma](workloads.lm), [Calx](workloads.calx) and [Blood](workloads.blood)
programs implement the same four workloads. In the [latest run](50874dc/)
Luma parsed fixed-width logs fastest on both seeds. Calx led on variable-width
logs and binary search. All three finished the GCD workload in about 15 ms.

The programs, inputs and flags stayed the same between runs. The original
measurements below show where Luma spent time before the x86-64 compiler
changes. Both runs include the raw samples and build timings.

## Run it

From the Luma repository root on Linux x86-64 with AVX2, install Make, GNU
binutils, Python 3, CMake, Ninja, Clang and LLD. Follow the
[Blood setup](BLOOD.md) to include Blood, or omit `--blood blood`.
Build [Calx](https://github.com/ellipog/calx/tree/4796615b05b6b1a7b761f7d928bc030bc4d1d241)
in a separate directory. Keep the checkout there while running the benchmark.

```sh
make
calx_dir=$(mktemp -d)
git clone https://github.com/ellipog/calx "$calx_dir"
git -C "$calx_dir" checkout --detach 4796615b05b6b1a7b761f7d928bc030bc4d1d241
cmake -S "$calx_dir/compiler" -B "$calx_dir/build/compiler" -G Ninja \
    -DCMAKE_CXX_COMPILER=clang++ -DCMAKE_BUILD_TYPE=Release
ninja -C "$calx_dir/build/compiler"
calx="$calx_dir/build/compiler/calx"
python3 -B bench/compare/calx/run.py --calx "$calx" --blood blood \
    --cpu 5 -n 48 --json build/calx-runtime.json
python3 -B bench/compare/calx/run.py --calx "$calx" --blood blood \
    --cpu 5 --builds-only -n 5 --json build/calx-builds.json
```

Choose an available logical CPU with a quiet sibling. Repeat `--seed` to
change the default inputs of 173 and 5827. With three languages a multiple
of six runtime rounds gives each launch order equal weight. To check the
Luma implementation and recorded runtime statistics with just Python and
the Luma compiler, run `python3 -B bench/compare/calx/check.py`.

## What each invocation does

- **GCD** generates 500,000 pairs of 16-bit values, computes each greatest
  common divisor by Euclid's algorithm and sums the results.
- **Search** builds a sorted array of 32,768 signed 64-bit integers with
  duplicate keys. It finds the first key at least as large as each of
  250,000 queries by binary search and sums the insertion positions.
- **Logs** reads 128 files of 6,000 ASCII `status,bytes` records each
  (7,680,000 bytes in all). One pass over the digits and separators counts
  requests, counts responses with status ≥500 and sums transferred bytes.
  Inputs are valid, LF-terminated records. Each file fits within Luma's
  [text file size limit](../../../docs/ai/parts/modules.md). Calx and Blood
  read byte buffers. Luma indexes the ASCII bytes of the file as text.
- **Fixed-width logs** reads the same files and computes the same totals.
  It assumes each record is ten bytes, uses the first status digit to
  detect errors and converts five byte-count digits at fixed offsets.
  Only the general parser handles varying field widths. Neither checks
  for malformed records.

For the numeric cases the executable takes the seed at runtime and advances
a 32-bit linear congruential generator using 64-bit arithmetic. The log
generator runs in Python before timing. The [runner](run.py) checks stdout
byte for byte against Python's `math.gcd`, `bisect_left` or totals formed
directly from the generated records. It also checks seeds 0 and 4,294,967,295,
an empty file and statuses 499 and 500 before timing.

## Original runtime results at `92b1d8a`

Each cell gives median / minimum wall time in milliseconds for 48 runs
after one warmup per executable and case. Timing covers process launch,
input generation inside the numeric programs or warm file reads for logs,
computation, output and exit. It excludes compilation, Python input
preparation and comparison of the output. All 1,152 timed outputs matched.

| Workload | Seed | Luma | Calx | Blood |
| --- | ---: | ---: | ---: | ---: |
| GCD | 173 | 15.590 / 14.711 | 15.609 / 15.148 | 15.532 / 15.109 |
| GCD | 5827 | 15.368 / 15.055 | 15.392 / 14.462 | 15.407 / 15.003 |
| Search | 173 | 16.278 / 15.895 | 16.205 / 15.415 | 16.209 / 15.665 |
| Search | 5827 | 16.154 / 15.754 | 15.907 / 15.509 | 15.976 / 15.605 |
| Logs | 173 | 9.540 / 9.114 | 6.820 / 6.426 | 9.133 / 8.730 |
| Logs | 5827 | 9.736 / 9.144 | 6.852 / 6.317 | 9.113 / 8.501 |
| Fixed-width logs | 173 | 5.857 / 5.416 | 4.271 / 3.956 | 4.485 / 4.138 |
| Fixed-width logs | 5827 | 5.957 / 5.533 | 4.407 / 4.047 | 4.536 / 4.131 |

For each round the runner computes `100 × (Luma time / other time − 1)`.
Positive values mean Luma took longer. The table gives the median paired
difference and its 95% percentile interval from 10,000 bootstrap samples.
Differences computed from the two overall medians can vary from these
paired estimates. For both numeric workloads each comparison had at least
one seed whose interval included zero.

| Workload | Seed | Luma vs Calx (%) | Luma vs Blood (%) |
| --- | ---: | ---: | ---: |
| GCD | 173 | −1.07 [−1.50, −0.40] | −0.41 [−1.09, +0.74] |
| GCD | 5827 | −0.14 [−0.76, +0.18] | −0.57 [−1.08, −0.05] |
| Search | 173 | +0.89 [−0.55, +2.28] | +0.14 [−0.52, +1.21] |
| Search | 5827 | +1.46 [+0.78, +2.22] | +1.07 [+0.59, +1.63] |
| Logs | 173 | +41.10 [+38.62, +42.37] | +5.38 [+3.10, +6.81] |
| Logs | 5827 | +42.08 [+40.18, +44.32] | +6.96 [+5.73, +8.81] |
| Fixed-width logs | 173 | +37.58 [+34.79, +41.10] | +33.21 [+31.50, +34.51] |
| Fixed-width logs | 5827 | +36.44 [+34.14, +38.58] | +31.86 [+28.31, +34.68] |

[Raw runtime samples](samples.json) include nanoseconds in round order,
expected output, flags, versions and executable sizes. The runner pins
itself and its children to the chosen CPU and shuffles all six permutations
once per block of six rounds. Medians and intervals describe this run.
Frequency changes and other work on the host can affect small differences.

## Original build results at `92b1d8a`

The [build measurements](builds.json) give five fresh builds and five
unchanged rebuilds per compiler on CPU 5. Each trial starts with a new
source directory and empty build caches. It times the compiler command
twice, reusing the source and output path the second time. Compiler order
rotates between trials. Each rebuilt program passes the edge checks.

The timings include command startup, compilation, any runtime components
the tool builds and linking. Installed toolchains and the operating system
file cache remain in place. An unchanged rebuild may reuse cached results.
The table shows median / minimum times. Building the compilers themselves
is outside the measurement.

| Compiler | Fresh build (ms) | Unchanged rebuild (ms) | Timed executable (bytes) |
| --- | ---: | ---: | ---: |
| Luma | 0.593 / 0.572 | 0.556 / 0.534 | 5,315 |
| Calx | 3,684.432 / 3,598.338 | 14.487 / 14.326 | 242,576 |
| Blood | 1,071.869 / 1,055.943 | 28.725 / 27.342 | 143,360 |

Sizes are the compiler outputs used for the timed runs, with no separate
stripping step. Luma produced a standalone Linux executable.
The Calx and Blood executables depend on
shared libraries whose sizes are excluded. Calx also embeds line tables.
Its five separate build trials produced files of 242,552–242,560 bytes.

## Environment

The host ran NixOS 27.05, Linux 7.4.0 and glibc 2.44 on a Ryzen 9 5950X
(16 cores, 32 threads). Logical CPU 5 shares a core with CPU 21.
The runner used Python 3.14.11. Clang and LLD were both 23.1.7.

| Compiler | Revision | Application flags |
| --- | --- | --- |
| Luma 0.10.12 | `92b1d8aeaca567756205ce077ecbaf3fb53ca506` | `build --release --single-core` |
| Calx 0.1.0-dev | `4796615b05b6b1a7b761f7d928bc030bc4d1d241` | `build --release --jobs 1` |
| Blood 0.0.28 | `c3b7430d145ebedb7248e0b92a86780d14c8c211` | `build --release --opt 3` |

The local Luma compiler source differed from that revision only in license
comments. Luma and Blood retained their overflow checks. Calx uses
[wrapping arithmetic](https://github.com/ellipog/calx/blob/4796615b05b6b1a7b761f7d928bc030bc4d1d241/docs/reference/integers.md).
All values here fit within signed 64-bit range. All builds retained array
bounds checks. Calx's release build uses Clang at `-O3 -march=x86-64-v3`
with ThinLTO. Blood also targets x86-64-v3. The comparison uses each
compiler's release settings without profile-guided optimization.
