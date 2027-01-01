# Main compiler measurements on Linux x86-64

The [next comparison](latency/) covers the parser, vector allocation, compiler size and seven benchmark categories.
The [runtime comparison](runtime/) covers compiler latency, string allocation, TCP reads and HTTP throughput on top of `b30bd4b`.

On 1 January 2027 we compared release 0.10.12, [main at `5e6d0e4`](https://github.com/luma-lang/luma/commit/5e6d0e4)
and [the patch at `2c033ff`](https://github.com/luma-lang/luma/commit/2c033ff793d30b9b40afb8648249b87e6fa2db97).
All three are assembly compilers. The two newer builds report version 0.11.0.
We used Linux 7.4.0 on an AMD Ryzen 9 5950X, pinned to logical CPU 12.

## Where time changed

Times are in milliseconds. Negative percentages mean less time than main.
The [revision samples](revisions.json) include 180 measured runs per
compiler and command after three warmups. We shuffled the compilers within
each round, deleted the previous output before timing and verified each
new binary after timing. Hello and HTTP use default settings. The eleven
workloads use `--single-core`. All builds use `--release`.

| Task | 0.10.12 | Main | Patch | Change vs main |
| --- | ---: | ---: | ---: | ---: |
| Hello check | 0.249 | 0.287 | 0.242 | -15.8% |
| Hello build | 0.307 | 0.450 | 0.327 | -27.2% |
| HTTP check | 1.363 | 1.463 | 1.169 | -20.1% |
| HTTP build | 2.166 | 2.531 | 2.294 | -9.4% |
| Workload check | 0.385 | 0.431 | 0.368 | -14.7% |
| Workload build | 0.557 | 0.796 | 0.645 | -19.0% |
| Vector growth | 0.201 | 1.001 | 0.242 | -75.8% |
| Arithmetic | 1.842 | 1.841 | 1.425 | -22.6% |
| Eleven kernels | 6.455 | 7.258 | 6.082 | -16.2% |

The patch cut total compute time by 16.2% against main and 5.8% against
0.10.12. All three builds took less time than on main, though each remained
slower than on 0.10.12. The eleven-kernel executable grew from 8,523 to
8,636 bytes in this comparison.

The vector loop makes one push per iteration. For a known trip count
the compiler can request the space on the first allocation. Linux x86-64
retains at most one additional mapping of up to 4 MiB for large requests.
It offers those pages to the kernel with `MADV_FREE` and unmaps the region
if the hint fails. This can increase reported resident memory until the
kernel reclaims the pages. The arithmetic loop can use independent products
when the compiler proves that both original operations fit.

## Five toolchains

The [separate comparison](languages.json) used GCC 16.2.0 for C and C++,
Rust 1.100.1 and Go 1.27.5. The file records the build commands. Each
program ran four times. The revision comparison above used twelve launches
per version with rotating order. Every launch matched all 154 expected
answers, including warmups.

| Program | Eleven kernels (ms) | Executable (bytes) |
| --- | ---: | ---: |
| Luma | 6.069 | 8,640 |
| Rust | 10.441 | 424,512 |
| C | 10.886 | 20,832 |
| C++ | 12.157 | 21,768 |
| Go | 13.692 | 1,622,176 |

Both comparisons sum the eleven kernel medians. The runner measures
intervals between output writes, discarding the first five of fourteen
seeds per kernel for timing. Startup is excluded. Compare rows within a
table. Other inputs, target CPUs and linking options can change the order.

## Reproduce

From the project root, use separate worktrees for the two reference
compilers and build the candidate in the current checkout.

```sh
git worktree add --detach ../luma-baseline 5e6d0e4
git worktree add --detach ../luma-previous v0.10.12
make -C ../luma-baseline
make -C ../luma-previous
make
taskset -c 12 python3 -B bench/bench20/compare_main.py \
  --baseline ../luma-baseline/build/luma --previous ../luma-previous/build/luma \
  --rounds 180 --launches 12 --output build/revisions.json
taskset -c 12 python3 -B bench/bench20/compute.py \
  --only 'Luma,C,C++,Rust,Go' --rounds 3 --launches 4 --output build/languages.json
```
