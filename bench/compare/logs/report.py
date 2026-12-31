#!/usr/bin/env python3
"""Check and time end-to-end access log reporting on rotated files."""

import argparse
import json
import os
from pathlib import Path
import platform
import random
import re
import statistics
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from profiles import compare, compile_binary, profile, profiles

EXT = ".exe" if os.name == "nt" else ""
VALID = re.compile(rb"([1-5][0-9]{2}),([0-9]{1,9}),([0-9]{1,9})")
BAD = (b"", b"599,99,", b"200,0,1,2", b"600,0,0", b"099,1,1", b"500,,1", b"500,-1,0",
       b"403,0,1\0", b"200,1,1000000000", b"200,00x,11", b"200,0000000000,0", b"\xff")


def reference(files):
    """Independent byte grammar. Never decode or trim malformed records."""
    requests = errors = size = slow = peak = invalid = 0
    for path in files:
        raw = path.read_bytes().replace(b"\r\n", b"\n")
        if not raw:
            continue
        for line in raw.removesuffix(b"\n").split(b"\n"):
            row = VALID.fullmatch(line)
            if not row:
                invalid += 1
                continue
            status, length, duration = map(int, row.groups())
            requests += 1
            errors += status >= 500
            size += length
            slow += duration > 500000
            peak = max(peak, duration)
    return (f"requests={requests} errors={errors} bytes={size} slow={slow} "
            f"peak_us={peak} invalid={invalid}\n").encode()


def write(directory, name, data):
    file = directory / name
    file.write_bytes(data)
    return file


def generate(directory, count, seed):
    directory.mkdir()
    rng = random.Random(seed)
    files = []
    data = bytearray()
    for _ in range(count):
        if rng.randrange(100) == 0:
            row = rng.choice(BAD)
        else:
            status = rng.choice((100, 200, 200, 200, 201, 204, 301, 404, 429, 500, 503))
            length = rng.randrange(rng.choice((100, 10000, 1000000000)))
            duration = rng.randrange(rng.choice((100, 100000, 3000000)))
            row = f"{status},{length},{duration}".encode()
        row += b"\r\n" if rng.randrange(8) == 0 else b"\n"
        if len(data) + len(row) > 65534:
            files.append(write(directory, f"{len(files)}.log", data))
            data.clear()
        data.extend(row)
    files.append(write(directory, f"{len(files)}.log", data))
    return files


def invoke(binary, files, expected, code=0):
    cmd = [binary, *(path.name for path in files)]
    start = time.perf_counter_ns()
    result = subprocess.run(cmd, cwd=files[0].parent, stdout=subprocess.PIPE, timeout=30)
    elapsed = (time.perf_counter_ns() - start) / 1e6
    if result.returncode != code or result.stdout.replace(b"\r\n", b"\n") != expected:
        raise RuntimeError(f"{binary.name} returned {result.returncode} and {result.stdout!r}, "
                           f"expected {code} and {expected!r} on {files[0]}")
    return elapsed


def verify(programs, root):
    fixtures = [
        b"", b"\n\n", b"200,0,0", b"100,1,2\r\n499,9,500000\n500,99,500001\n",
        b"599,999999999,999999999\n200,000000001,00001\r\n200,1,0\r",
        b"\n".join(BAD) + b"\n200,3,4\n", b"\0" * 65526 + b"\n200,0,0",
    ]
    files = [write(root, f"case{i}", data) for i, data in enumerate(fixtures)]
    for case in [[f] for f in files] + [files]:
        expected = reference(case)
        for binary in programs:
            invoke(binary, case, expected)
    for problem in (root / "missing", write(root, "full", b"0" * 65535)):
        for binary in programs:
            invoke(binary, [files[2], problem], b"input error\n", code=2)


def run(args, root):
    programs = {}
    versions = {}
    if args.pgo:
        seed = args.seed ^ 0x40000000
        training = generate(root / "training", args.rows, seed)
        answer = reference(training)

        def train(binary):
            invoke(binary, training, answer)
            return seed

    builds = list(profiles(args))
    baseline = None
    if args.baseline_luma:
        # Use the same source and options and include the old compiler in
        # the same randomized rounds, even if it turns out to be faster.
        current = next(cmd for ext, label, cmd in builds if label == "lm")
        builds.append(("lm", "lm_before", [str(args.baseline_luma.resolve()), *current[1:]]))
        baseline = root / ("lm_before" + EXT)
    for ext, label, cmd in builds:
        tool = cmd[0]
        if tool not in versions:
            flag = "-V" if ext == "lm" else "--version"
            versions[tool] = subprocess.check_output([tool, flag], text=True).splitlines()[0]
            print(versions[tool], flush=True)
        source = HERE / f"report.{ext}"
        binary = root / (label + EXT)
        compile_binary(cmd, source, binary)
        programs[binary] = {"language": ext, "flags": cmd, "bytes": binary.stat().st_size,
                            "samples_ms": []}
        if args.pgo and label.endswith("_lto"):
            pgo = root / (label + "_pgo" + EXT)
            programs[pgo] = profile(cmd, source, pgo, ext, versions[tool], train)
            programs[pgo]["language"] = ext

    verify(programs, root)
    files = generate(root / "measurement", args.rows, args.seed)
    expected = reference(files)
    size = sum(path.stat().st_size for path in files)
    for binary in programs:
        invoke(binary, files, expected)
    print(f"Checked {len(programs)} builds against Python on edge cases and {args.rows} rows "
          f"in {len(files)} files ({size} bytes)")
    print(expected.decode().strip(), flush=True)
    if args.check:
        return

    order = list(programs)
    rng = random.Random(2026)
    for _ in range(args.n):
        rng.shuffle(order)
        for binary in order:
            programs[binary]["samples_ms"].append(invoke(binary, files, expected))
    for binary, row in programs.items():
        ms = statistics.median(row["samples_ms"])
        print(f"{binary.stem:18} median {ms:8.3f} ms   {size / ms / 1000:7.1f} MB/s   "
              f"{row['bytes']:8} B")
    pairs = compare(programs, baseline=baseline) if args.n >= 5 else []
    if args.json:
        report = {"platform": platform.platform(), "tools": versions, "seed": args.seed,
                  "rows": args.rows, "input_bytes": size, "files": len(files),
                  "summary": expected.decode().strip(), "paired": pairs,
                  "results": {exe.stem: row for exe, row in programs.items()}}
        if hasattr(os, "sched_getaffinity"):
            report["cpus"] = sorted(os.sched_getaffinity(0))
        args.json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=HERE.parents[2] / "build" / ("luma" + EXT))
    parser.add_argument("--baseline-luma", type=Path, help="also run a previous Luma compiler in each round")
    parser.add_argument("-n", type=int, default=20, help="timed rounds after verifying each build")
    parser.add_argument("--rows", type=int, default=200000)
    parser.add_argument("--seed", type=int, default=123456789)
    parser.add_argument("--clang", help="also use this Clang executable")
    parser.add_argument("--tuned", action="store_true", help="add native and native LTO profiles")
    parser.add_argument("--pgo", action="store_true", help="add tuned and profile-guided builds")
    parser.add_argument("--check", action="store_true", help="only check correctness")
    parser.add_argument("--json", type=Path, help="save flags, versions and individual timings")
    args = parser.parse_args()
    args.tuned |= args.pgo
    if args.n < 1 or not 1 <= args.rows <= 1_000_000:
        parser.error("choose a positive round count and 1 to 1000000 rows")
    if args.check and args.json:
        parser.error("--json records timed runs, omit --check")
    with tempfile.TemporaryDirectory(prefix="luma_logs_") as tmp:
        run(args, Path(tmp))


if __name__ == "__main__":
    main()
