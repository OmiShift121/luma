"""Compare adaptive and fixed radix sorts with the original quicksort harness."""
import argparse
import functools
import json
import os
from pathlib import Path
import platform
import random
import statistics
import subprocess
import sys
import tempfile
import time

import radix_checks

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(HERE.parent))
from profiles import compare, compile_binary, profile, profiles

SUFFIX = ".exe" if os.name == "nt" else ""
# Add scratch storage once, outside the measured program's 40-round loop.
EDITS = {
    "lm": ("let arr = [0; 10000];", "let scratch = [0; 10000];",
           "quickSort(arr, 0, arr.len() - 1);", "if (!radixSortI64(arr, scratch)) { return; }"),
    "c": ("int64_t arr[10000];", "int64_t scratch[10000];",
          "quick_sort(arr, 0, 9999);", "radix_sort(arr, scratch, 10000);"),
    "rs": ("let mut arr = [0i64; 10_000];", "let mut scratch = [0i64; 10_000];",
           "quick_sort(&mut arr, 0, 9999);", "radix_sort(&mut arr, &mut scratch);"),
}


@functools.cache
def expected(seed):
    checksum = 0
    for _ in range(40):
        values = []
        for _ in range(10000):
            seed = (seed * 1103515245 + 12345) % 2147483648
            values.append(seed % 2000001 - 1000000)
        values.sort()
        checksum += values[0] + values[5000] + values[-1]
    return b"edge_cases_ok: true\nall_sorted_ok: true\nchecksum: %d\n" % checksum


def variants(ext):
    if ext == "lm":
        yield "adaptive", []
    elif ext == "c":
        yield "radix8", []
        yield "radix11", ["-DDIGIT_BITS=11"]
        yield "adaptive", ["-DADAPTIVE"]
    else:
        yield "radix8", []
        yield "radix11", ["--cfg", "wide"]
        yield "adaptive", ["--cfg", "adaptive"]


def sources(folder, ext, seed):
    source = (HERE / f"sort.{ext}").read_text(encoding="utf8")
    literal = "123_456_789" if ext == "rs" else "123456789"
    decl, scratch, call, replacement = EDITS[ext]
    if any(source.count(x) != 1 for x in (literal, decl, call)):
        raise RuntimeError(f"Update the radix harness for sort.{ext}")
    source = source.replace(literal, str(seed))
    impl = ROOT / "std/core/sort.lm" if ext == "lm" else HERE / f"radix.{ext}"
    code = impl.read_text(encoding="utf8")
    quick = folder / f"quick.{ext}"
    variant = folder / f"variant.{ext}"
    check = folder / f"check.{ext}"
    quick.write_text(source, encoding="utf8")
    variant.write_text(code + "\n" + source.replace(decl, decl + "\n    " + scratch)
                       .replace(call, replacement), encoding="utf8")
    driver = radix_checks.DRIVER[ext]
    check.write_text(driver + code if ext == "lm" else code + driver, encoding="utf8")
    return quick, variant, check


def train(binary, ext, seed):
    # GCC keys the profile by source and output paths. Keep the source
    # file names fixed while switching between training and test seeds.
    training = seed ^ 0x40000000
    out = subprocess.check_output([binary], timeout=30)
    if out.replace(b"\r\n", b"\n") != expected(training):
        raise RuntimeError(f"invalid training result from {binary.name}")
    sources(binary.parent, ext, seed)
    return training


def run(args, folder):
    programs = {}
    checks = []
    versions = {}
    for ext, label, compiler in profiles(args):
        quick, variant, check = sources(folder, ext, args.seed)
        tool = compiler[0]
        if tool not in versions:
            flag = "-V" if ext == "lm" else "--version"
            versions[tool] = subprocess.check_output([tool, flag], text=True).splitlines()[0]
            print(versions[tool], flush=True)
        cases = list(variants(ext))
        if not args.check and not args.radix_only:
            cases.append(("quick", []))
        for name, flags in cases:
            binary = folder / f"{name}_{label}{SUFFIX}"
            cmd = compiler + flags
            if name != "quick":
                test = folder / ("test_" + binary.name)
                compile_binary(cmd, check, test)
                checks.append(test)
            if not args.check:
                src = quick if name == "quick" else variant
                compile_binary(cmd, src, binary)
                programs[binary] = {"language": ext, "flags": cmd, "bytes": binary.stat().st_size,
                                    "samples_ms": []}
                if args.pgo and label.endswith("_lto"):
                    pgo = folder / f"{name}_{label}_pgo{SUFFIX}"
                    sources(folder, ext, args.seed ^ 0x40000000)
                    programs[pgo] = profile(cmd, src, pgo, ext, versions[tool],
                                            lambda exe: train(exe, ext, args.seed))
                    programs[pgo]["language"] = ext

    arrays = radix_checks.verify(checks, args.seed)
    if programs:
        want = expected(args.seed)
        order = list(programs)
        rng = random.Random(72)
        for r in range(args.n + 1):
            rng.shuffle(order)
            for exe in order:
                start = time.perf_counter_ns()
                out = subprocess.check_output([exe], timeout=30)
                elapsed = (time.perf_counter_ns() - start) / 1e6
                if out.replace(b"\r\n", b"\n") != want:
                    raise RuntimeError(f"{exe.name} produced {out!r}, expected {want!r}")
                if r:
                    programs[exe]["samples_ms"].append(elapsed)
        for exe, row in programs.items():
            times = row["samples_ms"]
            print(f"{exe.stem:24} median {statistics.median(times):7.3f} ms  "
                  f"min {min(times):7.3f} ms  {row['bytes']:8} B")

    pairs = compare(programs) if programs and args.n >= 5 else []
    if args.json:
        data = {"platform": platform.platform(), "tools": versions, "seed": args.seed,
                "arrays_checked": arrays, "checked_builds": len(checks),
                "paired": pairs,
                "results": {exe.stem: row for exe, row in programs.items()}}
        if hasattr(os, "sched_getaffinity"):
            data["cpus"] = sorted(os.sched_getaffinity(0))
        args.json.write_text(json.dumps(data, indent=2) + "\n", encoding="utf8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-n", type=int, default=40, help="timed rounds after one warmup")
    parser.add_argument("--luma", type=Path, default=ROOT / "build" / ("luma" + SUFFIX))
    parser.add_argument("--seed", type=int, default=123456789, help="31-bit input generator seed")
    parser.add_argument("--check", action="store_true", help="only run differential tests")
    parser.add_argument("--radix-only", action="store_true", help="omit the quicksort controls")
    parser.add_argument("--clang", help="also test this Clang compiler")
    parser.add_argument("--tuned", action="store_true", help="add native CPU and native LTO builds")
    parser.add_argument("--pgo", action="store_true", help="include --tuned and profile-guided builds")
    parser.add_argument("--json", type=Path, help="write build settings and raw timings")
    args = parser.parse_args()
    if args.pgo:
        if args.check:
            parser.error("--pgo trains benchmark binaries and cannot be used with --check")
        args.tuned = True
    if args.n < 1:
        parser.error("use at least one round")
    if not 0 <= args.seed < (1 << 31):
        parser.error("seed must be between 0 and 2147483647")
    with tempfile.TemporaryDirectory() as tmp:
        run(args, Path(tmp))


if __name__ == "__main__":
    main()
