"""Compare peak RSS and elapsed time for reused Linux x86-64 vector storage."""

import argparse
import json
import os
from pathlib import Path
import random
import statistics
import tempfile

from linux_io_memory import measure, run

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, default=HERE.parents[1] / "build/luma")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=40)
    args = parser.parse_args()
    if args.rounds < 1 or args.output.exists():
        parser.error("Choose a positive round count and a new output file")
    rng = random.Random(2027)
    rows = {}
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        run(["cc", "-O2", HERE / "linux_rss.c", "-o", "rss"], folder)
        for name, compiler in (("baseline", args.baseline), ("candidate", args.candidate)):
            version = run([compiler.resolve(), "-V"], folder)[0].decode().strip()
            run([compiler.resolve(), "build", "--release", "--single-core",
                 HERE / "vector_reuse.lm", "-o", name], folder)
            rows[name] = {"version": version, "bytes": (folder / name).stat().st_size}
        for case, flags in (("sparse", []), ("filled", ["fill"])):
            for row in rows.values():
                row[case] = []
            for i in range(-2, args.rounds):
                for name in rng.sample(list(rows), len(rows)):
                    sample = measure([folder / name, *flags], folder, "run", b"11132\n")
                    if i >= 0:
                        rows[name][case].append(sample)
            for name, row in rows.items():
                print(case, name, {key: statistics.median(v[key] for v in row[case])
                                   for key in row[case][0]})
    report = {"affinity": sorted(os.sched_getaffinity(0)), "rounds": args.rounds, "results": rows}
    args.output.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
