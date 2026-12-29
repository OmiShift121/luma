"""Validate a completed Healthcheck soak and print a Markdown report."""

import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import statistics


def read_samples(lines, expected):
    rows = []
    end = None
    previous_time = previous_restart = 0
    for n, line in enumerate(lines, 1):
        row = json.loads(line)
        if end is not None:
            raise ValueError(f"line {n} follows the completion record")
        if row.get("complete") is True:
            end = row
            continue
        duration = row["active_seconds"] - previous_time
        if duration <= 0 or not math.isfinite(row["seconds"]) or row["seconds"] < duration - .001:
            raise ValueError(f"invalid window duration on line {n}")
        if row["restarts"] not in (previous_restart, previous_restart + 1) or (not rows and row["restarts"]):
            raise ValueError(f"invalid restart number on line {n}")
        if not 0 < row["connections"] <= row["requests"]:
            raise ValueError(f"invalid counts on line {n}")
        if not math.isfinite(row["p99_us"]) or row["p99_us"] < 0:
            raise ValueError(f"invalid latency on line {n}")
        for side in ("first", "last"):
            for role in ("watcher", "reader"):
                values = row[side][role]
                if min(values["rss_kib"], values["fds"]) < 0:
                    raise ValueError(f"invalid resource count on line {n}")
        previous_time, previous_restart = row["active_seconds"], row["restarts"]
        rows.append(row)
    if not rows or not end:
        raise ValueError("incomplete run, missing windows or completion record")
    if expected is not None and previous_time != expected:
        raise ValueError(f"expected {expected} active seconds, found {previous_time}")
    for key in ("requests", "connections"):
        if end[key] != sum(row[key] for row in rows):
            raise ValueError(f"{key} total differs from the completion record")
    if end["restarts"] != previous_restart or any(row["target"] != end["target"] for row in rows):
        raise ValueError("restart count or target mismatch")
    if not math.isfinite(end["wall_seconds"]) or end["wall_seconds"] < previous_time - .001:
        raise ValueError("invalid total wall time")
    return rows, end


def report(rows, end):
    active = rows[-1]["active_seconds"]
    wall = end["wall_seconds"]
    p99s = [row["p99_us"] for row in rows]
    groups = defaultdict(list)
    for row in rows:
        groups[row["restarts"]].append(row)
    yield f'# Healthcheck load test on {end["target"]}'
    yield ''
    yield (f'{end["requests"]:,} verified replies over {end["connections"]:,} connections '
           f'with {end["restarts"]} service restart{"s" if end["restarts"] != 1 else ""}. '
           f'The test ran for {active:,} active seconds '
           f'and {wall:,.3f} seconds including restarts.')
    yield ''
    yield (f'Throughput was {end["requests"]/wall:.3f} requests/s including restarts. '
           f'The median window p99 was {statistics.median(p99s):,.1f} µs. '
           f'The highest window p99 was {max(p99s):,.1f} µs.')
    yield ''
    yield 'Each row covers one pair of processes. Memory and open descriptors are first → last samples with a connection open.'
    yield ''
    yield '| Restarts | Requests/s while active | Worst window p99 (µs) | Watcher KiB | Reader KiB | Watcher FDs | Reader FDs |'
    yield '| ---: | ---: | ---: | ---: | ---: | ---: | ---: |'
    for restart, windows in groups.items():
        rate = sum(w["requests"] for w in windows) / sum(w["seconds"] for w in windows)
        peak = max(w["p99_us"] for w in windows)
        first, last = windows[0]["first"], windows[-1]["last"]
        values = [f'{first[role][key]} → {last[role][key]}'
                  for key in ("rss_kib", "fds") for role in ("watcher", "reader")]
        yield f'| {restart} | {rate:.3f} | {peak:,.1f} | ' + ' | '.join(values) + ' |'
    yield ''
    yield ('The request rate is paced. Each window stores its own p99. '
           'A whole-run latency percentile requires the individual latencies or a mergeable histogram.')


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--seconds", type=int, help="require this many active seconds")
    args = parser.parse_args()
    try:
        with args.log.open(encoding="utf-8") as source:
            result = read_samples(source, args.seconds)
        print("\n".join(report(*result)))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.error(str(exc))
