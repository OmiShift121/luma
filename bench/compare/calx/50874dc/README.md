# Single-core results after the x86-64 changes

On this Ryzen 9 5950X, Luma read 768,000 fixed-width log records in
3.75–3.93 ms. It took 5.7–6.6% less time than Calx and 10.4–11.3% less
than Blood in paired runs. With variable-width parsing Luma finished
ahead of Blood but took 16.5–17.7% longer than Calx.

The [original run](../README.md#original-runtime-results-at-92b1d8a) used
the same programs. Luma's executable shrank from 5,315 to 4,883 bytes.
The compiler now groups tests of the same value in a loop, folds proven
in-bounds string offsets into loads and multiplies by a constant without
saving the left operand on the stack. It still checks arithmetic overflow
and falls back to checked indexing when it cannot prove the access safe.

## Runtime

Each entry gives the median / minimum in milliseconds. All 1,152 timed
outputs agreed with the Python reference. The runner also checked the two
boundary seeds, an empty file and status codes 499 and 500.

| Workload | Seed | Luma | Calx | Blood |
| --- | ---: | ---: | ---: | ---: |
| GCD | 173 | 15.008 / 14.886 | 15.016 / 14.861 | 14.969 / 14.853 |
| Binary search | 173 | 15.794 / 15.534 | 15.442 / 15.196 | 15.522 / 15.314 |
| Logs | 173 | 7.532 / 6.464 | 6.411 / 5.989 | 8.606 / 8.287 |
| Fixed-width logs | 173 | 3.752 / 2.786 | 4.043 / 3.314 | 4.272 / 3.230 |
| GCD | 5827 | 14.976 / 14.858 | 15.024 / 14.851 | 15.010 / 14.840 |
| Binary search | 5827 | 15.767 / 15.520 | 15.447 / 15.219 | 15.555 / 15.276 |
| Logs | 5827 | 7.597 / 7.182 | 6.412 / 5.974 | 8.649 / 8.191 |
| Fixed-width logs | 5827 | 3.934 / 3.549 | 4.175 / 3.809 | 4.349 / 3.944 |

## Paired differences

Negative percentages mean Luma took less time. Each cell shows the
median percentage change across 48 rounds and the 95% bootstrap interval.
The GCD differences were below 0.2% in magnitude. Luma took 1.3–2.2%
longer than the other compilers' programs on binary search.

| Workload | Seed | Luma vs Calx (%) | Luma vs Blood (%) |
| --- | ---: | ---: | ---: |
| GCD | 173 | −0.05 [−0.41, +0.27] | +0.19 [+0.05, +0.44] |
| Binary search | 173 | +2.17 [+1.74, +2.60] | +1.96 [+1.38, +2.29] |
| Logs | 173 | +16.53 [+15.31, +18.57] | −11.72 [−13.08, −11.14] |
| Fixed-width logs | 173 | −5.69 [−8.10, −4.18] | −10.42 [−12.08, −9.12] |
| GCD | 5827 | −0.13 [−0.49, +0.16] | −0.09 [−0.39, +0.14] |
| Binary search | 5827 | +2.00 [+1.35, +2.55] | +1.27 [+0.92, +1.76] |
| Logs | 5827 | +17.66 [+15.08, +20.41] | −12.36 [−14.02, −11.32] |
| Fixed-width logs | 5827 | −6.64 [−8.25, −5.05] | −11.27 [−13.19, −9.87] |

## Build time and size

The build timings are median / minimum across five fresh directories.
Sizes refer to the executables used for the runtime comparison. Luma
produced a standalone executable. Calx and Blood used shared libraries
whose sizes are excluded. The Calx binary includes line tables.

| Compiler | Fresh build (ms) | Unchanged rebuild (ms) | Bytes |
| --- | ---: | ---: | ---: |
| Luma | 0.586 / 0.557 | 0.534 / 0.521 | 4,883 |
| Calx | 3,566.229 / 3,526.872 | 14.353 / 13.876 | 242,576 |
| Blood | 1,031.104 / 1,020.740 | 27.760 / 26.827 | 143,360 |

## Reproducing the run

Use [Luma `50874dc`](https://github.com/luma-lang/luma/tree/50874dcefa5c679fec49bf51769f4bb19b9d5997)
and the [original commands](../README.md#run-it) with CPU 5, Calx
`4796615b` and Blood 0.0.28. The [host and compiler flags](../README.md#environment)
were unchanged. Each timing includes process startup and exit. Log input
files were warm in the filesystem cache. Small differences can vary with
system load and CPU frequency.

The [runtime samples](samples.json) and [build trials](builds.json)
include flags, versions and timings in nanoseconds. From the repository
root, run `make` followed by `python3 -B bench/compare/calx/check.py`
to verify the stored statistics and test Luma against the reference outputs.
