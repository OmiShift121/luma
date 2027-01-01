# Compiler latency and vector memory on Linux x86-64

On 1 January 2027 we compared the assembly compiler at [e83d03b](https://github.com/luma-lang/luma/commit/e83d03b4c0fc041df5eb3a6a94779675f695fea1) with [81e5bd5](https://github.com/luma-lang/luma/commit/81e5bd5d519aa593dad13098235e2172ba6a4093) and release 0.10.12. The host ran Linux 7.4.0 on a Ryzen 9 5950X. We pinned each suite to the CPUs recorded in its samples. Some suites overlapped on this desktop. Small differences can reflect scheduling and clock variation.

## Building and running the same source

The [revision comparison](samples/revisions.json) shuffled the compiler order for 180 timed checks and builds per case after three warmups on CPU 12. Every build produced a stable binary for that compiler. All three programs ran 40 times each in rotating order. All 154 answers matched on every launch. Times below are milliseconds. The last column compares elapsed time with 81e5bd5.

| Workload | 0.10.12 | 81e5bd5 | e83d03b | Change |
| --- | ---: | ---: | ---: | ---: |
| Hello check | 0.2586 | 0.2506 | 0.2489 | −0.7% |
| Hello build | 0.3181 | 0.3414 | 0.3207 | −6.0% |
| HTTP check | 1.3950 | 1.2011 | 1.0416 | −13.3% |
| HTTP build | 2.2771 | 2.4132 | 2.2016 | −8.8% |
| Benchmark check | 0.3954 | 0.3818 | 0.3553 | −6.9% |
| Benchmark build | 0.5745 | 0.6687 | 0.5721 | −14.4% |
| Vector growth | 0.2055 | 0.2462 | 0.1577 | −35.9% |
| Sum of 11 kernel medians | 6.5883 | 6.1972 | 6.1067 | −1.5% |

The HTTP build took 3.3% less time than 0.10.12. The other two builds were within 1% of that release. None reached a 10% reduction against 0.10.12. The compute total improved by 7.3%. It excludes startup and uses the last nine of fourteen seeds per kernel. The benchmark uses `--single-core`. Hello and HTTP use the default settings. All builds use `--release`.

The [larger project test](samples/project.json) compiled the same Luma compiler sources with each assembly compiler, alternating the order randomly over 40 rounds after two warmups. The median fell from 39.51 to 34.93 ms. Both outputs built the Hello example correctly. Both builds used 18,212 KiB peak RSS. This measures the assembly compiler compiling a project written in Luma.

## Memory and size

The [Linux compiler file](samples/footprint.json) shrank from 2,032,112 to 1,083,728 bytes. GNU as now omits repeated local absolute constants. Function and data symbols remain. On the benchmark build, median minor page faults fell from 115 to 95 in 40 runs. The small parent used to measure RSS can set a floor near 800 KiB. Use caution interpreting small differences there.

The compiler now emits a guarded SSE2 loop for eligible sequences pushed into empty i64 vectors. It keeps the scalar loop for existing storage or possible overflow. That increased the benchmark executable from 8,636 to 8,768 bytes. The [quick check](samples/quick.txt) gave a 403-byte Hello executable, 2,916-byte Fibonacci executable and 512-byte MBR. Five batches of 50 Fibonacci builds had a median batch average of 619 µs.

The [vector test](samples/vectors.json) first allocated 3,145,727 bytes and then reused the mapping for 120 vectors of 262,157 bytes. Each run checked the zeroed bytes and final result. The runtime now clears only the requested length. Both cases used two warmups and 40 measured pairs.

| Initial writes | 81e5bd5 median | e83d03b median | Peak RSS before | Peak RSS after |
| --- | ---: | ---: | ---: | ---: |
| Three locations | 31.80 ms | 1.45 ms | 3,072 KiB | 804 KiB |
| Every byte | 33.89 ms | 8.55 ms | 3,072 KiB | 3,072 KiB |

The [math comparison](samples/release.json) also verified the same checksum, 337164071, in debug and release, with default and single-core settings. Release math was 5,454 bytes with the absolute input path used here. Source path length affects the size of programs with diagnostics.

## Comparison with other implementations

These runs used e83d03b. Each row reports one workload on this machine.
The [compute and development suite](samples/compute.json) ran all 21
entries four times each and checked all 154 answers on every launch.
Luma's 5.96 ms total compares with 10.04 ms for the self-hosted compiler,
10.89 ms for Rust and 11.04 ms for C. The development loop measures
rejection of an invalid edit followed by acceptance of the repaired
source. The tools perform different amounts of checking.

| Workload | Luma median | Position in this run |
| --- | ---: | ---: |
| Compute, sum of eleven medians | 5.96 ms | 1 of 21 |
| Development, edit and repair | 3.31 ms | 1 of 21 |
| Memory, string allocation workload | 17.91 ms | 8 of 22 |
| File I/O, 1,000 reads | 2.71 ms | 3 of 21 |
| File I/O, 1,000 writes | 4.54 ms | 1 of 21 |
| TCP echo | 48,744 replies/s | 9 of 20 |
| HTTP keep-alive | 50,210 replies/s | 5 of 20 |
| Standard library, Base64 encoding | 1.29 ms | 2 of 21 |
| Standard library, path operations | 10.36 ms | 10 of 21 |
| Web framework, Lumora JSON | 105,169 replies/s | 1 of 11 |

The [memory, file and socket tests](samples/io-memory.json) used seven
rounds. The file tests repeatedly accessed a warm 4 KiB file. The socket
client verified 5,000 sequential replies over one connection. Lua had no
socket test and Tcl had no file or socket test. The [library samples](samples/libraries.json)
cover five rounds and include build commands and tool versions.

The [web framework test](samples/web.json) used 64 connections, three
rounds and a separate client on four CPUs. Lumora had the highest median
throughput on each of the five routes among the eleven single-core entries.
The four-core Lumora run is recorded separately. The client checked every
response. These tests used neither TLS nor a database.

## Rechecking after the division fixes

A [second comparison](samples/checked.json) at 2c48599 used 60 pairs per
command and 12 launches per compiler. All answers matched. Relative to
81e5bd5, the median paired time fell by 13.8% for the benchmark build and
36.9% for vector growth. The generated benchmark stayed at 8,768 bytes.
The Hello build took 0.312 ms against 0.308 ms for 0.10.12.

To repeat the measurements, follow the [compiler comparison guide](../../../../bench20/compute.md#compare-assembly-compiler-revisions)
and use the same baseline for the [vector test](../../../../bench20/vector_reuse.py).

```sh
python3 -B bench/bench20/vector_reuse.py --baseline ../luma-base/build/luma --output build/vectors.json
```
