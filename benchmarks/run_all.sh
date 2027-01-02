#!/bin/sh
# Run every benchmark on this machine and print the tables.
# LUMA_BEFORE=/path/to/older/luma-tree (already built) adds a before/after comparison.
# Close other programs first: these are timings.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/.."
make
BENCH_WORK=${BENCH_WORK:-$(mktemp -d)}
export BENCH_WORK
python3 benchmarks/bench.py inventory size startup compile kernels selfbuild
if [ "$(uname -s)-$(uname -m)" = Linux-x86_64 ]; then
    python3 benchmarks/linux_bench.py build "$BENCH_WORK/linux"
    python3 benchmarks/linux_bench.py measure "$BENCH_WORK/linux"
else
    echo "The Linux suite (C library calls, allocator, TCP echo) needs Linux x86-64; see benchmarks/README.md"
fi
python3 benchmarks/report.py > benchmarks/results/REPORT.md
cat benchmarks/results/REPORT.md
