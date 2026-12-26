#!/usr/bin/env python3
"""Time vector growth, flat integer arrays and ASCII folding in Luma and Rust."""

import argparse
import json
import os
from pathlib import Path
import platform
import random
import statistics
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import batch

CASES = ("append", "append32", "json", "fold", "inline")
MASK = (1 << 64) - 1


def workload(args, op):
    rng = random.Random(args.seed)
    if op.startswith("append"):
        expected = sum((i ^ seed) + seed for seed in range(args.seed, args.seed + args.batches)
                       for i in range(args.appends))
        return b"-", args.appends, "elements", expected
    if op == "json":
        lo = 0 if args.nonnegative else -9999
        values = [rng.randint(lo, 9999) for _ in range(args.integers)]
        data = json.dumps(values, separators=(",", ":")).encode()
        return data, len(values), "integers", (sum(values) * 16 * args.batches) & MASK
    data = bytes(rng.randrange(32, 127) for _ in range(args.bytes))
    h = 14695981039346656037
    for c in data.lower():
        h = ((h ^ c) * 1099511628211) & MASK
    return data, len(data), "bytes", (h * 16 * args.batches) & MASK


def compare(args, programs, directory, op):
    data, count, unit, expected = workload(args, op)
    (directory / "input").write_bytes(data)
    samples = {name: [] for name in programs}
    order = list(programs)
    rng = random.Random(args.seed)
    for run in range(args.rounds + 1):
        rng.shuffle(order)
        for name in order:
            cmd = [programs[name], op, str(args.batches), str(count), str(args.seed)]
            elapsed = batch.timed_run(directory, cmd, expected)
            if run:
                samples[name].append(elapsed / args.batches)
    medians = {name: statistics.median(times) for name, times in samples.items()}
    times = "  ".join(f"{name} {ns/1e6:.4f} ms" for name, ns in medians.items())
    print(f"{op:8} {count:7} {unit:8}  {times}", flush=True)
    return dict(op=op, count=count, unit=unit, passes=1 if op.startswith("append") else 16,
                checksum=expected, ns_per_workload=samples, median_ns=medians)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=batch.LUMA)
    parser.add_argument("--baseline", type=Path, help="Earlier Luma compiler for the same source")
    parser.add_argument("--cc", help="Also compare C with this GCC or Clang compiler")
    parser.add_argument("--checked-rust", action="store_true",
                        help="Add a Rust build with integer overflow checks enabled")
    parser.add_argument("--rounds", type=int, default=9)
    parser.add_argument("--batches", type=int, default=1, help="Workloads per child process")
    parser.add_argument("--appends", type=int, default=262144)
    parser.add_argument("--integers", type=int, default=8000)
    parser.add_argument("--nonnegative", action="store_true", help="Generate JSON integers from 0..9999")
    parser.add_argument("--bytes", type=int, default=32768)
    parser.add_argument("--seed", type=int, default=173)
    parser.add_argument("--cases", choices=CASES, nargs="+", default=CASES)
    parser.add_argument("--cpu", type=int, help="Pin the harness and children to one CPU on Linux")
    parser.add_argument("--json", type=Path, help="Save all timed samples in ns per workload")
    args = parser.parse_args()
    if args.rounds < 1 or not 1 <= args.batches <= 32 or not 0 <= args.seed <= 65535:
        parser.error("use positive rounds, 1..32 batches and a seed of 0..65535")
    # A signed four-digit integer and comma use up to six bytes. fs.readFile
    # accepts at most 65,280 bytes, including the surrounding JSON brackets.
    if not (1 <= args.appends <= 2**21 and 1 <= args.integers <= 10879 and 1 <= args.bytes <= 65280):
        parser.error("use 1..2097152 appends, 1..10879 integers and 1..65280 bytes")
    if args.cpu is not None:
        os.sched_setaffinity(0, {args.cpu})
    info = dict(system=platform.platform(), cpu=args.cpu, rounds=args.rounds,
                batches=args.batches, seed=args.seed, nonnegative=args.nonnegative,
                checked_rust=args.checked_rust,
                rust=subprocess.check_output(["rustc", "--version"], text=True).strip(),
                luma=subprocess.check_output([args.luma.resolve(), "--version"], text=True).strip())
    if args.baseline:
        info["baseline"] = subprocess.check_output([args.baseline.resolve(), "--version"], text=True).strip()
    if args.cc:
        info["cc"] = subprocess.check_output([args.cc, "--version"], text=True).splitlines()[0]
    print(info)
    with tempfile.TemporaryDirectory(prefix="luma-processing-") as tmp:
        directory = Path(tmp).resolve()
        programs = batch.build(args, directory, HERE / "processing")
        if args.checked_rust:
            binary = directory / ("Rust-checked" + batch.EXE)
            subprocess.run(["rustc", "-C", "opt-level=3", "-C", "target-cpu=native",
                            "-C", "overflow-checks=yes", HERE / "processing.rs", "-o", binary],
                           check=True)
            programs["Rust-checked"] = binary
        if args.cc:
            binary = directory / ("C" + batch.EXE)
            subprocess.run([args.cc, "-std=c11", "-O3", "-march=native",
                            HERE / "processing.c", "-o", binary], check=True)
            programs["C"] = binary
        results = [compare(args, programs, directory, op) for op in args.cases]
    if args.json:
        args.json.write_text(json.dumps(dict(info=info, results=results), indent=2) + "\n")


if __name__ == "__main__":
    main()
