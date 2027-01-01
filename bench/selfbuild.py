#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Measure direct, warm compiler rebuilds on Linux x86-64.

Run make && make bootstrap in the Luma checkout. In a separate TinyCC
checkout, run ./configure && make to provide tcc, libtcc1.a and headers.
Then run python3 bench/selfbuild.py --tinycc DIR --output build/selfbuild.json.
Each project builds its own sources. The assembly row builds the same Luma
sources as the self-hosted row. TinyCC reuses its configured runtime library.
"""

import argparse
import hashlib
import json
import os
import platform
import random
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "compiler_selfhost/src"
LUMA = ROOT / "build/luma"
SELF = ROOT / "build/luma-selfhost"
LUMA_FLAGS = ["build", "--release", "--single-core"]
TCC_FLAGS = ["-B.", "-L."]
WARMUPS = 2


def digest(data):
    return hashlib.sha256(data).hexdigest()


def source_digest():
    # Include uncommitted Luma edits when the benchmark runs between commits.
    data = hashlib.sha256()
    for source in sorted(SRC.rglob("*.lm")):
        data.update(source.relative_to(SRC).as_posix().encode() + b"\0")
        data.update(source.read_bytes() + b"\0")
    return data.hexdigest()


def revision(directory):
    result = subprocess.run(["git", "rev-parse", "--verify", "HEAD"], cwd=directory,
                            text=True, capture_output=True, timeout=10)
    return result.stdout.strip() if result.returncode == 0 else None


def version(compiler, cwd, is_tcc):
    cmd = [compiler, "-v" if is_tcc else "--version"]
    line = subprocess.check_output(cmd, cwd=cwd, text=True, stderr=subprocess.STDOUT, timeout=10).strip()
    if not line.startswith("tcc version " if is_tcc else "luma "):
        raise SystemExit(f"Unexpected compiler version from {compiler.name}")
    return line.splitlines()[0]


def check_compiler(compiler, cwd, is_tcc, work):
    result = version(compiler, cwd, is_tcc)
    hello = work / "hello"
    hello.unlink(missing_ok=True)
    if is_tcc:
        cmd = [compiler, *TCC_FLAGS, "-o", hello, "examples/ex5.c"]
        expected = b"Hello World\n"
    else:
        cmd = [compiler, *LUMA_FLAGS, ROOT / "examples/scripts/hello.lm", "-o", hello]
        expected = b"Hello from Luma!\nAnswer = 42\n"
    subprocess.run(cmd, cwd=cwd, check=True, stdout=subprocess.DEVNULL, timeout=20)
    if subprocess.check_output([hello], timeout=5) != expected:
        raise SystemExit(f"Wrong hello output from {compiler.name}")
    return result


def rebuild(compiler, image, is_tcc):
    if is_tcc:
        return [compiler, *TCC_FLAGS, "-o", image, "tcc.c", "-lm", "-ldl", "-lpthread"]
    return [compiler, *LUMA_FLAGS, "main.lm", "-o", image]


def bootstrap_tcc(tinycc, work):
    compiler = tinycc / "tcc"
    for stage in range(1, 4):
        image = work / f"tcc-stage{stage}"
        subprocess.run(rebuild(compiler, image, True), cwd=tinycc, check=True,
                       stdout=subprocess.DEVNULL, timeout=30)
        check_compiler(image, tinycc, True, work)
        if stage == 3 and image.read_bytes() != compiler.read_bytes():
            raise SystemExit("TinyCC stages 2 and 3 differ")
        compiler = image
    return compiler


def measure(tinycc, work, rounds, seed):
    tcc = bootstrap_tcc(tinycc, work)
    rows = {}
    jobs = {}
    for name, compiler in (("luma_selfhost", SELF), ("luma_assembly", LUMA), ("tinycc", tcc)):
        is_tcc = name == "tinycc"
        cwd = tinycc if is_tcc else SRC
        image = work / name
        command = rebuild(compiler, image, is_tcc)
        subprocess.run(command, cwd=cwd, check=True, stdout=subprocess.DEVNULL, timeout=30)
        expected = image.read_bytes()
        if compiler != LUMA and expected != compiler.read_bytes():
            raise SystemExit(f"{name} did not reproduce its own executable")
        jobs[name] = command, cwd, image, expected
        rows[name] = {
            "compiler_version": version(compiler, cwd, is_tcc),
            "rebuilt_version": check_compiler(image, cwd, is_tcc, work),
            "compiler_bytes": compiler.stat().st_size,
            "output_bytes": len(expected),
            "output_sha256": digest(expected),
            "cwd": "{tinycc}" if is_tcc else "{root}/compiler_selfhost/src",
            "command": [str(arg).replace(str(work), "{work}").replace(str(ROOT), "{root}")
                        for arg in command],
            "samples_ms": [],
        }

    rng = random.Random(seed)
    for iteration in range(rounds + WARMUPS):
        for name in rng.sample(list(jobs), len(jobs)):
            command, cwd, image, expected = jobs[name]
            image.unlink()
            start = time.perf_counter_ns()
            # A timed wait with redirected stdout can poll in large time
            # increments. Block on process exit for the measured command.
            subprocess.run(command, cwd=cwd, stdout=subprocess.DEVNULL, check=True)
            elapsed = (time.perf_counter_ns() - start) / 1e6
            if image.read_bytes() != expected:
                raise SystemExit(f"Rebuilt bytes changed for {name} in iteration {iteration + 1}")
            if iteration >= WARMUPS:
                rows[name]["samples_ms"].append(elapsed)
    for name, row in rows.items():
        row["median_ms"] = statistics.median(row["samples_ms"])
        row["min_ms"] = min(row["samples_ms"])
        print(f"{name:15} {row['median_ms']:8.3f} ms median  {row['min_ms']:8.3f} ms min  "
              f"{row['output_bytes']:8} bytes")
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tinycc", type=Path, required=True, help="configured TinyCC checkout")
    parser.add_argument("--rounds", type=int, default=40)
    parser.add_argument("--seed", type=int, default=2027)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        parser.error("this benchmark requires Linux x86-64")
    if args.rounds < 1:
        parser.error("rounds must be positive")
    if args.output.exists():
        parser.error(f"output already exists {args.output}")
    tinycc = args.tinycc.resolve()
    for path in (SELF, LUMA, tinycc / "tcc", tinycc / "libtcc1.a", tinycc / "config.h"):
        if not path.is_file():
            parser.error(f"missing prerequisite {path}")
    cpu = next((line.split(":", 1)[1].strip() for line in Path("/proc/cpuinfo").read_text().splitlines()
                if line.startswith("model name")), None)
    report = {
        "system": {"os": platform.system(), "kernel": platform.release(), "arch": platform.machine(),
                   "cpu": cpu, "affinity": sorted(os.sched_getaffinity(0)), "python": platform.python_version()},
        "luma_revision": revision(ROOT),
        "luma_sources_sha256": source_digest(),
        "tinycc_revision": revision(tinycc),
        "tinycc_config_sha256": digest((tinycc / "config.h").read_bytes()),
        "tinycc_libtcc1_sha256": digest((tinycc / "libtcc1.a").read_bytes()),
        "rounds": args.rounds,
        "warmups": WARMUPS,
        "shuffle_seed": args.seed,
        "timing": "Wall clock from compiler launch through exit. Fresh output, warm inputs, no fsync.",
        "scope": "Different compiler sources. TinyCC uses an existing libtcc1.a and system libraries.",
        "validation": "Each self-built compiler reproduced itself. Each reference built and ran hello. "
                      "Every warmup and timed output matched its reference byte for byte.",
    }
    with tempfile.TemporaryDirectory() as tmp:
        report["results"] = measure(tinycc, Path(tmp), args.rounds, args.seed)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("x") as output:
        json.dump(report, output, indent=2)
        output.write("\n")


if __name__ == "__main__":
    main()
