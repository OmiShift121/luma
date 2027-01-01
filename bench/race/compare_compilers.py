#!/usr/bin/env python3
"""Verify 154 answers and time whole runs of the same eleven workloads."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile
import time

import build
import kernels


def capture(*cmd):
    return subprocess.check_output(cmd, text=True, timeout=60).strip()


def cpu_name():
    if platform.system() == "Darwin":
        return capture("sysctl", "-n", "machdep.cpu.brand_string")
    info = Path("/proc/cpuinfo")
    if info.exists():
        fields = {}
        for line in info.read_text().splitlines():
            key, sep, value = line.partition(":")
            if sep:
                fields.setdefault(key.strip(), value.strip())
        if "model name" in fields:
            return fields["model name"]
        if "CPU part" in fields:
            return " ".join(f"{key} {fields[key]}" for key in
                            ("CPU implementer", "CPU part", "CPU revision") if key in fields)
    return platform.processor() or platform.machine()


def run(args, work):
    kernels.inputs()
    # Both Luma compilers get identical, length-checked fixed buffers, as in
    # bench20/compute.py. Keep file reads inside the measured program.
    source = build.source("lm").replace(
        build.HEADER["lm"], 'import * as fs from "fs";\nimport * as os from "os";\n'
    )
    for name in ("text.dat", "numbers.json", "block.dat"):
        n = Path(name).stat().st_size
        source = source.replace(
            f'const text = load("{name}");',
            f'let text: u8[{n}] = [0; {n}]; '
            f'if (fs.readBytes("{name}", text) != {n}) {{ panic("bad length"); }}',
        )
    Path("race.lm").write_text(source)
    Path("race.c").write_text(build.source("c"))
    expected = [0] + [fn(seed) for fn in kernels.TESTS
                      for seed in range(1, build.WARM + build.SAMPLES + 1)]
    rows = {}
    commands = {
        "full": [args.luma, "build", "--release", "race.lm"],
        "selfhost": [args.selfhost, "build", "--release", "race.lm"],
        "clang": ["clang", "-O3", "race.c"],
    }
    if args.baseline:
        commands["baseline"] = [args.baseline, "build", "--release", "race.lm"]
    if args.rust:
        Path("race.rs").write_text(build.source("rs"))
        commands["rust"] = ["rustc", "-O", "race.rs"]
    if args.go:
        Path("race.go").write_text(build.source("go"))
        commands["go"] = ["go", "build", "race.go"]
    for name, cmd in commands.items():
        is_luma = name in {"full", "selfhost", "baseline"}
        flag = "-V" if is_luma else ("version" if name == "go" else "--version")
        version = capture(cmd[0], flag).splitlines()[0]
        if is_luma:
            prefix = "luma " if name == "baseline" else f"luma {args.version} ("
            if not version.startswith(prefix) or ("native self-hosted" in version) != (name == "selfhost"):
                raise SystemExit(f"Unexpected {name} compiler: {version}")
        binary = work / name
        # Go requires build flags before source files.
        invocation = [*cmd[:-1], "-o", binary, cmd[-1]] if name == "go" else [*cmd, "-o", binary]
        subprocess.run(invocation, timeout=120, check=True)
        rows[name] = {"version": version, "flags": cmd[1:], "bytes": binary.stat().st_size, "runs_ms": []}
        if is_luma:
            rows[name]["compiler_sha256"] = hashlib.sha256(cmd[0].read_bytes()).hexdigest()
    # Rotate execution order and discard a complete warmup for each entrant.
    names = list(commands)
    for r in range(1 + 2 * len(names)):
        start = r % len(names)
        for name in names[start:] + names[:start]:
            t0 = time.perf_counter_ns()
            output = subprocess.check_output([work / name], timeout=30)
            ms = (time.perf_counter_ns() - t0) / 1e6
            if [int(line) for line in output.splitlines()] != expected:
                raise SystemExit(f"Wrong answers from {name} on launch {r + 1}")
            if r:
                rows[name]["runs_ms"].append(ms)
    for name, row in rows.items():
        row["median_ms"] = statistics.median(row["runs_ms"])
        print(f"{name} verified {len(expected)-1} answers per launch, {row['median_ms']:.3f} ms, {row['bytes']} bytes")
    return {"system": platform.platform(), "arch": platform.machine(),
            "cpu": cpu_name(),
            "revision": capture("git", "-C", build.ROOT, "rev-parse", "HEAD"),
            "answers": expected[1:], "results": rows}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=build.ROOT / "build/luma")
    parser.add_argument("--selfhost", type=Path, default=build.ROOT / "build/luma-selfhost")
    parser.add_argument("--baseline", type=Path, help="also time an earlier assembly compiler")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--rust", action="store_true", help="include rustc -O")
    parser.add_argument("--go", action="store_true", help="include go build")
    args = parser.parse_args()
    args.luma, args.selfhost = args.luma.resolve(), args.selfhost.resolve()
    if args.baseline:
        args.baseline = args.baseline.resolve()
    args.version = (build.ROOT / "VERSION").read_text().strip()
    original = Path.cwd()
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory).resolve()
        try:
            os.chdir(work)
            report = run(args, work)
        finally:
            os.chdir(original)
    args.output.write_text(json.dumps(report, indent=2) + "\n")
