"""Check recorded samples and rerun Luma against the oracle without timing CI."""
import json
from pathlib import Path
from statistics import median
import subprocess
import tempfile

from run import HERE, check_edges, compare, logs, numeric, timed_run


def check_samples(record, rounds, languages):
    samples = record["samples_ns"]
    if set(samples) != languages:
        raise ValueError("Missing language in runtime samples")
    for name, times in samples.items():
        if len(times) != rounds or min(times) <= 0:
            raise ValueError(f"Invalid sample count or timing for {name}")
        if median(times) / 1e6 != record["median_ms"][name] or min(times) / 1e6 != record["min_ms"][name]:
            raise ValueError(f"Check the published statistics for {name}")
        if name != "Luma" and compare(samples["Luma"], times) != record["luma_time_change"][name]:
            raise ValueError(f"Check the paired change and interval for {name}")


def load_results(folder):
    data = json.loads((folder / "samples.json").read_bytes())
    builds = json.loads((folder / "builds.json").read_bytes())
    if len(builds["trials"]) != builds["rounds"] or not builds["trials"]:
        raise ValueError(f"Invalid build trial count in {folder.name}")
    languages = {"Luma", "Calx", "Blood"}
    for trial in builds["trials"]:
        if set(trial) != languages:
            raise ValueError(f"Missing build in {folder.name}")
        for name, build in trial.items():
            if min(build["build_ns"], build["rebuild_ns"], build["bytes"]) <= 0:
                raise ValueError(f"Invalid build data for {name}")
            if any(build[key] != data["builds"][name][key] for key in ("version", "flags")):
                raise ValueError(f"Build and runtime configurations differ for {name}")
    records = {(r["seed"], r["workload"]): r for r in data["results"]}
    if not records or len(records) != len(data["results"]):
        raise ValueError("Empty or duplicate results")
    for row in records.values():
        check_samples(row, data["rounds"], languages)
    return records


def check(exe):
    original = load_results(HERE)
    current = load_results(HERE / "50874dc")
    if original.keys() != current.keys():
        raise ValueError("Before and after measurements must cover the same cases")
    check_edges(exe.parent, {"Luma": exe})
    for seed in sorted({seed for seed, _ in original}):
        for args, expected in [*numeric(seed), *logs(exe.parent, seed)]:
            for records in (original, current):
                row = records.pop((seed, args[0]))
                if expected != row["expected"]:
                    raise ValueError(f"Oracle disagrees with stored output for {args[0]} seed {seed}")
            timed_run(exe, args, expected)
    if original:
        raise ValueError(f"Unknown cases {list(original)}")
    print("Verified outputs, build configurations and paired statistics for both runs")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exe = Path(directory).resolve() / "workloads"
        subprocess.run([HERE.parents[2] / "build/luma", "build", "--release", "--single-core",
                        "workloads.lm", "-o", exe], cwd=HERE, check=True)
        check(exe)
