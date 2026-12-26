#!/usr/bin/env python3
"""Compare warm file operations in release builds, excluding startup and setup."""

import argparse
import json
import os
from pathlib import Path
import platform
import random
import statistics
import subprocess
import tempfile
import threading
import time


HERE = Path(__file__).resolve().parent
EXE = ".exe" if os.name == "nt" else ""
CASES = ("read-text", "read-bytes", "write-text", "write-bytes", "create-bytes")


def build(args, directory):
    programs = {}
    for name, compiler in (("Luma", args.luma), ("Before", args.baseline)):
        if compiler:
            binary = directory / (name + EXE)
            subprocess.run([compiler.resolve(), "build", "--release", "--single-core",
                            HERE / "io.lm", "-o", binary], check=True)
            programs[name] = binary
    programs["Rust"] = directory / ("Rust" + EXE)
    subprocess.run(["rustc", "-C", "opt-level=3", "-C", "target-cpu=native",
                    HERE / "io.rs", "-o", programs["Rust"]], check=True)
    return programs


def timed_run(directory, program, op, size, count, expected):
    cmd = [program, op, str(size), str(count)]
    with subprocess.Popen(cmd, cwd=directory, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
        timer = threading.Timer(60, child.kill)
        timer.start()
        try:
            if child.stdout.readline().strip() != b"ready":
                raise RuntimeError(f"{cmd}: setup failed")
            start = time.perf_counter_ns()
            child.stdin.write(b"go\n")
            child.stdin.flush()
            result = child.stdout.readline().strip()
            elapsed = time.perf_counter_ns() - start
            if child.wait() or result != str(expected).encode():
                raise RuntimeError(f"{cmd}: expected {expected}, got {result!r} (exit {child.returncode})")
            return elapsed
        finally:
            timer.cancel()
            if child.poll() is None:
                child.kill()


def compare(args, programs, directory, size, op):
    # Bound process-lifetime string allocations and the number of new files.
    cap = 16384 if op.startswith("read") else 256 if op == "create-bytes" else 1024
    count = min(cap, max(1, args.mib * 1024 * 1024 // size))
    variants = {name: (path, op) for name, path in programs.items()}
    if op == "read-text":
        variants["Rust-reuse"] = programs["Rust"], "reuse-text"
    if op == "read-bytes":
        variants["Rust-owned"] = programs["Rust"], "read-owned"
    if op == "write-text":
        variants["Rust-in-place"] = programs["Rust"], "overwrite-text"
    if op == "write-bytes":
        variants["Rust-in-place"] = programs["Rust"], "overwrite"

    payload = (directory / ("text" if op.endswith("text") else "bytes")).read_bytes()
    expected = count * size
    if op.startswith("read"):
        expected += count * (payload[0] + payload[size // 2] + payload[-1])
    other = (directory / "other").read_bytes()
    out = directory / "out"
    samples = {name: [] for name in variants}
    order = list(variants)
    rng = random.Random(size)
    for run in range(args.rounds + 1):
        rng.shuffle(order)
        for name in order:
            if op.startswith("write"):
                out.write_bytes(b"!" * size)
            elapsed = timed_run(directory, *variants[name], size, count, expected)
            if op == "create-bytes":
                for i in range(count):
                    path = directory / f"new-{i}"
                    if path.read_bytes() != bytes([i & 1]) + payload[1:]:
                        raise RuntimeError(f"{name}: wrong contents in {path}")
                    path.unlink()
            elif op == "write-bytes":
                if out.read_bytes() != bytes([(count - 1) & 1]) + payload[1:]:
                    raise RuntimeError(f"{name}: binary output mismatch")
            elif op == "write-text" and out.read_bytes() != (payload, other)[(count - 1) & 1]:
                raise RuntimeError(f"{name}: text output mismatch")
            if run:
                samples[name].append(elapsed / count)
    medians = {name: statistics.median(values) for name, values in samples.items()}
    times = "  ".join(f"{name} {ns/1000:.3f}" for name, ns in medians.items())
    best = min(ns for name, ns in medians.items() if name.startswith("Rust"))
    print(f"{op:12} {size:8} B x {count:5}   {times}   best Rust/Luma {best/medians['Luma']:.2f}x",
          flush=True)
    return dict(op=op, bytes=size, count=count, ns_per_op=samples, median_ns=medians)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=HERE.parents[2] / "build" / ("luma" + EXE))
    parser.add_argument("--baseline", type=Path, help="Earlier Luma compiler for the same source")
    parser.add_argument("--rounds", type=int, default=9)
    parser.add_argument("--mib", type=int, default=32, help="Target MiB per batch, subject to operation caps")
    parser.add_argument("--sizes", type=int, nargs="+", default=[64, 4096, 61440, 1048576])
    parser.add_argument("--cases", choices=CASES, nargs="+", default=CASES)
    parser.add_argument("--cpu", type=int, help="Pin the harness and children to one CPU on Linux")
    parser.add_argument("--json", type=Path, help="Save every timed sample in nanoseconds per operation")
    args = parser.parse_args()
    if args.rounds < 1 or not 1 <= args.mib <= 256 or not all(1 <= n <= 16 << 20 for n in args.sizes):
        parser.error("use positive rounds, 1..256 MiB and file sizes from 1 byte to 16 MiB")
    if args.cpu is not None:
        os.sched_setaffinity(0, {args.cpu})
    info = dict(system=platform.platform(), cpu=args.cpu, rounds=args.rounds, mib=args.mib,
                rust=subprocess.check_output(["rustc", "--version"], text=True).strip(),
                luma=subprocess.check_output([args.luma.resolve(), "--version"], text=True).strip())
    if args.baseline:
        info["baseline"] = subprocess.check_output([args.baseline.resolve(), "--version"], text=True).strip()
    print(info)
    results = []
    with tempfile.TemporaryDirectory(prefix="luma-io-") as tmp:
        directory = Path(tmp).resolve()
        programs = build(args, directory)
        print(f"Median microseconds per operation, warm cache, no fsync, directory {directory}")
        for size in args.sizes:
            rng = random.Random(size)
            (directory / "bytes").write_bytes(rng.randbytes(size))
            for filename in ("text", "other"):
                (directory / filename).write_bytes(rng.randbytes(size).translate(
                    bytes(32 + i % 95 for i in range(256))))
            for op in args.cases:
                if size > 0xFF00 and op.endswith("text"):
                    print(f"{op:12} {size:8} B: exceeds the fs.readFile limit")
                    continue
                results.append(compare(args, programs, directory, size, op))
    if args.json:
        args.json.write_text(json.dumps(dict(info=info, results=results), indent=2) + "\n")


if __name__ == "__main__":
    main()
