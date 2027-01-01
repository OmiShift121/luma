#!/usr/bin/env python3
"""Interleave Linux assembly compiler builds, checks and generated programs."""

import argparse
from contextlib import chdir
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import random
import statistics
import subprocess
import time

from compute import linux_specs, measure, suite


def compare_compilers(compilers, work, source, expected, rounds, launches):
    """Check each executable before comparing launch order and kernel times."""
    program = work / "loops.lm"
    program.write_text(source)
    result = {}
    cases = {"hello": suite.ROOT / "examples/scripts/hello.lm",
             "http": suite.ROOT / "examples/http_realworld/main.lm",
             "loops": program}
    order = list(compilers)
    rng = random.Random(2027)
    for name, compiler in compilers.items():
        version = subprocess.check_output([compiler, "-V"], text=True).strip()
        if "native self-hosted" in version or not version.startswith("luma "):
            raise ValueError(f"Expected a full Luma compiler, got {version}")
        result[name] = {"compiler": version, "sha256": sha256(compiler.read_bytes()).hexdigest(),
                        "timings_ms": {}, "programs": {},
                        "kernels_ms": {k: [] for k in suite.KERNEL_NAMES}}

    for label, src in cases.items():
        for mode in ("check", "build"):
            for i in range(rounds + 3):
                rng.shuffle(order)
                for name in order:
                    binary = work / name
                    command = [compilers[name], mode]
                    if label == "loops":
                        command.append("--single-core")
                    command.append(src)
                    if mode == "build":
                        binary.unlink(missing_ok=True)
                        command += ["--release", "-o", binary]
                    start = time.perf_counter_ns()
                    subprocess.run(command, stdout=subprocess.DEVNULL, check=True)
                    ms = (time.perf_counter_ns() - start) / 1e6
                    if i >= 3:
                        result[name]["timings_ms"].setdefault(f"{label}-{mode}", []).append(ms)
                    if mode == "build":
                        blob = binary.read_bytes()
                        meta = {"bytes": len(blob), "sha256": sha256(blob).hexdigest()}
                        if result[name]["programs"].setdefault(label, meta) != meta:
                            raise SystemExit(f"Unstable {label} binary from {name}")

    for i in range(launches):
        order = order[1:] + order[:1]
        for name in order:
            values, actual, _ = measure.measure_compute(name, [str(work / name)])
            if actual != expected:
                raise SystemExit(f"Bad answers from {name}, launch {i+1}")
            for kernel, times in zip(suite.KERNEL_NAMES, values, strict=True):
                result[name]["kernels_ms"][kernel].extend(times)
    for name, row in result.items():
        times = {k: round(statistics.median(v), 4) for k, v in row["timings_ms"].items()}
        row["compute_ms"] = sum(statistics.median(v) for v in row["kernels_ms"].values())
        print(name, times, round(row["compute_ms"], 4))
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=60)
    parser.add_argument("--launches", type=int, default=12)
    args = parser.parse_args()
    if min(args.rounds, args.launches) < 1 or args.output.exists():
        parser.error("Use positive counts and a new output path")
    compilers = {"baseline": args.baseline.resolve(), "candidate": suite.ROOT / "build/luma"}
    if args.previous:
        compilers["previous"] = args.previous.resolve()
    with suite.compute_cases() as (work, languages, make_bad), chdir(work):
        source = linux_specs(languages, make_bad)["Luma"]["src"]
        answers = [f(seed) for f in suite.kernels.TESTS
                   for seed in range(1, measure.WARM + measure.SAMPLES + 1)]
        rows = compare_compilers(compilers, work, source, answers, args.rounds, args.launches)
    report = {"revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=suite.ROOT, text=True).strip(),
              "platform": platform.platform(), "cpu_affinity": sorted(os.sched_getaffinity(0)),
              "rounds": args.rounds, "launches": args.launches, "answers": answers, "results": rows}
    args.output.write_text(json.dumps(report, indent=2) + "\n")
