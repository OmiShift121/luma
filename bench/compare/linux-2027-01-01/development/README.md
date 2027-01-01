# Luma 0.12 development measurements

On January 1, 2027, we ran [28ab456](https://github.com/luma-lang/luma/commit/28ab456fa5963de5cc32799a4926be40fdeb3a00)
on a Ryzen 9 5950X with Linux. Each experiment used one logical CPU.
The assembly compiler produced the fastest programs across the eleven
workloads. Programs from the self-hosted compiler finished second overall
on both cores. These results describe one machine and one suite.

## Generated programs

| Compiler | CPU 12 (ms) | CPU 4 (ms) | Build (ms) | Check (ms) | Program bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Luma assembly | 7.337 | 7.129 | 1.98 | 1.64 | 8,527 |
| Luma self-hosted | 10.066 | 9.914 | 1.82 | 1.65 | 7,763 |
| C (GCC) | 10.992 | 10.939 | 264.53 | 20.70 | 20,832 |
| Rust | 10.504 | 10.163 | 2986.43 | 52.03 | 424,512 |
| Go | 13.777 | 13.352 | 117.01 | 122.06 | 1,622,176 |

The first two columns sum the medians of eleven kernels. Each of five
launches used five warmups and nine timed inputs per kernel. All five
compilers matched the same 154 expected answers per launch. Build and
check times are medians from seven warm rounds on CPU 12. The scope
of compiler checks differs by language. See the individual kernels,
commands and samples for [CPU 12](samples/compute-cpu12.json) and
[CPU 4](samples/compute-cpu4.json).

The [0.11 comparison](../selfhost/) on CPU 12 measured 13.33 ms for
the self-hosted compiler's programs. The new run measured 10.07 ms.
The executable grew from 7,245 to 7,763 bytes. These runs took place
at different times, so the difference includes machine load.

## Rebuilding the compilers

| Compiler used to rebuild | Median (ms) | Minimum (ms) | Output bytes |
| --- | ---: | ---: | ---: |
| Luma self-hosted | 42.57 | 41.63 | 1,034,655 |
| Luma assembly | 57.35 | 55.34 | 851,191 |
| TinyCC | 54.12 | 53.16 | 440,044 |

The two Luma compilers built the same source. TinyCC built its own
C sources using a previously configured runtime and system libraries.
Each compiler had two warmups and 40 timed builds on CPU 12. The runner
shuffled their order and verified each compiler's output against its own
reference binary. See the [raw timings](samples/selfbuild-cpu12.json)
and [comparison with the previous self-hosted compiler](samples/generations-cpu12.txt).

## Linux ARM64

We compiled each `tests/run` program with `--release --target linux-arm64`
and compared stdout with its fixture under QEMU. The release compiler
passed 66 of 97 fixtures and this development revision passed all 97.
Across the 66 programs that passed in both versions, median executable
size fell from 2,815 to 1,515 bytes. The [per-program results](samples/arm64-release.json)
include guest memory mapping requests observed with `qemu-aarch64 -strace`.
Those counts do not measure peak resident memory or native execution speed.

## Reproduce the measurements

Follow the [TinyCC setup](../selfhost/#reproduce-the-measurements). Save
the self-hosted binary from `v0.11.0` before building the revision above.

```sh
make
make bootstrap BOOTSTRAP_SEED=build/luma
make selfhost-parity
taskset -c 12 python3 -B bench/selfbuild.py --tinycc ../tinycc --rounds 40 --output build/rebuild.json
taskset -c 12 python3 -B bench/selfhost.py --sort --rounds 40 --previous /path/to/v0.11.0/luma-selfhost
for cpu in 12 4; do
  taskset -c "$cpu" python3 -B bench/bench20/compute.py --only Luma,Luma-Selfhost,C,Rust,Go --rounds 7 --launches 5 --output "build/compute-$cpu.json"
done
```

Choose logical CPUs available on your host and fresh output paths.
