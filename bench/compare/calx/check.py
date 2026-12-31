"""Check recorded samples and rerun Luma against the oracle without timing CI."""
import json
from pathlib import Path
from statistics import median
import subprocess
import tempfile

from run import HERE, check_edges, logs, numeric, timed_run


def check_samples(record, rounds, languages):
    samples = record["samples_ns"]
    if set(samples) != languages:
        raise ValueError("Missing language in runtime samples")
    for name, times in samples.items():
        if len(times) != rounds or min(times) <= 0:
            raise ValueError(f"Invalid sample count or timing for {name}")
        if median(times) / 1e6 != record["median_ms"][name] or min(times) / 1e6 != record["min_ms"][name]:
            raise ValueError(f"Check the published statistics for {name}")


def check(exe):
    data = json.loads((HERE / "samples.json").read_bytes())
    records = {(r["seed"], r["workload"]): r for r in data["results"]}
    if not records or len(records) != len(data["results"]):
        raise ValueError("Empty or duplicate results")
    check_edges(exe.parent, {"Luma": exe})
    for seed in sorted({seed for seed, _ in records}):
        for args, expected in [*numeric(seed), *logs(exe.parent, seed)]:
            row = records.pop((seed, args[0]))
            check_samples(row, data["rounds"], {"Luma", "Calx", "Blood"})
            if expected != row["expected"]:
                raise ValueError(f"Oracle disagrees with stored output for {args[0]} seed {seed}")
            timed_run(exe, args, expected)
    if records:
        raise ValueError(f"Unknown cases {list(records)}")
    print("Verified the Luma workloads, reference outputs and runtime sample statistics")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exe = Path(directory).resolve() / "workloads"
        subprocess.run([HERE.parents[2] / "build/luma", "build", "--release", "--single-core",
                        "workloads.lm", "-o", exe], cwd=HERE, check=True)
        check(exe)
