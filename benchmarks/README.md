# Benchmarks

Luma against every language installed on the machine, on the same work.

```sh
benchmarks/run_all.sh                                # everything, then the tables
python3 benchmarks/bench.py startup size             # only some steps
BENCH_LANGS=Luma,C,Rust python3 benchmarks/bench.py kernels
python3 benchmarks/report.py                         # tables from the saved results
```

`LUMA_BEFORE=/path/to/older/luma-tree` adds an older build as "Luma (before)".
Results are in `results/*.json`, the tables in `results/REPORT.md`.

On a Mac, run the Linux suite in a container. It needs gcc, clang, libssl-dev, zlib1g-dev and libzstd-dev:

```sh
python3 benchmarks/linux_bench.py build DIR          # on the Mac: Luma, Rust, Zig, Go
docker run --rm --platform linux/amd64 -v "$PWD":/w -v DIR:/d IMAGE python3 /w/benchmarks/linux_bench.py measure /d
```

## What is measured

| Step | Measurement |
|---|---|
| `inventory` | CPU, caches, memory, and the version, path, flags and installed size of each language |
| `size` | Bytes of hello, empty, compute and kernels programs, before and after `strip` |
| `startup` | 60 launches of hello in three rounds, after 3 warm-up launches in each round |
| `compile` | 1×10, 10×50 and 50×200 functions (files × functions), new text every time, compiler caches emptied |
| `kernels` | Five rounds over all languages: loop, `tak` calls, `fib`, memory and string work, allocator, SHA-1 of 1 MB, Base64 of 1 MB |
| `selfbuild` | The compiler building itself with 1, 2, 4 … all cores, and again with nothing or one file changed |
| `linux_bench.py` | memcpy, memmove, memcmp, strlen and memmem at 16 B to 16 MB, SHA-1, Base64, allocator, memory after free, TCP echo with epoll |

## Rules

- Every program prints a checksum and the scripts stop if two languages disagree. That also keeps compilers from removing the work.
- Every language gets its normal best release flags, the local CPU's instructions and link-time optimisation where it has it. The flags are in the results.
- The kernels print after the last timed run. A program that writes a line after each run keeps a second core
  awake, and an Apple processor then runs about 2% slower.
- The first runs are not counted. Results keep the median, minimum, maximum, standard deviation and number of runs.
- C and C++ compile one process per file on all cores. Other compilers decide for themselves.

## Read with care

- Luma turns `fib` into a loop, so its time says nothing about calls. Use `tak` for that.
- SHA-1 and Base64 use what each language offers: its library, or portable code when it has none. They compare what a user gets, not how well compilers translate one source.
- Luma programs are static and contain no C library. C programs use the system's shared one, which is not counted in their size. The static C rows do count it.
- A JIT language pays for its start once. The kernels do not include it, `startup` does.
- "Toolchain installed" is the whole folder, which for some languages includes documentation or several compilers. "One file" means the whole toolchain is one executable. A dash means its files are spread over system folders and were not measured.
