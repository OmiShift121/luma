"""Round descriptions, summaries and equal-weight placement scoring."""

import csv
import json
from statistics import median

from build import LANGS

ROUNDS = [
    ("Nested loops", "1,024 × 1,024 iterations", "ms"),
    ("Fibonacci", "Recursive calls  /  n = 29 or 30", "ms"),
    ("Prime numbers", "Trial division up to 60,000 + seed", "ms"),
    ("Integer math", "650,000 modular arithmetic steps", "ms"),
    ("Matrix multiply", "96 × 96 matrices  /  double precision", "ms"),
    ("Quicksort", "32,768 keys  /  Lomuto partition", "ms"),
    ("Radix sort", "8 × 32,768 keys  /  two 8-bit digits", "ms"),
    ("Text processing", "ASCII case folding and hashing  /  16 passes", "ms"),
    ("JSON numbers", "8,000 integers in a flat array  /  16 passes", "ms"),
    ("Dynamic arrays", "262,144 appends and a checksum", "ms"),
    ("File reads", "64 × 32 KiB  /  warm file cache", "ms"),
    ("TCP ping-pong", "4-byte ping and reply  /  one open connection", "round trips/s"),
    ("HTTP • 8 clients", "One core  /  fresh connections", "req/s"),
    ("HTTP • 128 clients", "One core  /  fresh connections", "req/s"),
    ("HTTP keep-alive", "One core  /  one persistent connection", "req/s"),
    ("HTTP • 4 cores", "4 worker processes  /  32 clients", "req/s"),
    ("Startup time", "Launch, print 42 and exit  /  warm file cache", "ms"),
    ("Peak memory", "Resident memory during the compute suite", "MiB"),
    ("Artifact size", "Print 42  /  native or bytecode, runtime excluded", "B"),
    ("Build time", "Print 42  /  warm toolchains and dependencies", "ms"),
]
LOGOS = dict(zip(LANGS, ["luma", "c", "rust", "zig", "go", "csharp", "java", "bun", "nodejs", "python"]))
COLORS = dict(
    zip(
        LANGS,
        [
            "#8261fa",
            "#397ffa",
            "#e76d42",
            "#f39a16",
            "#00bdd6",
            "#b247ce",
            "#ed4256",
            "#ed82a4",
            "#45b35a",
            "#e6bc28",
        ],
    )
)


def rank(values, i):
    sign = -1 if 11 <= i <= 15 else 1
    return sorted(LANGS, key=lambda k: sign * values[k] if values[k] is not None else float("inf"))


class Race:
    def __init__(self, out):
        self.out = out
        machine = json.loads((out / "machine.json").read_text())
        self.cpu = machine["cpu"].strip().lstrip(": ").replace("AMD ", "").split(" 16-Core")[0].upper()
        raw = json.loads((out / "compute.json").read_text())
        self.net = json.loads((out / "network.json").read_text())
        self.samples = []
        self.results = []
        self.order = []
        self.points = [dict.fromkeys(LANGS, 0)]
        self.wins = [dict.fromkeys(LANGS, 0)]
        for i in range(len(ROUNDS)):
            values = {}
            for k in LANGS:
                if 11 <= i <= 15:
                    values[k] = [pair[0] for pair in self.net[k][i - 11]]
                else:
                    values[k] = raw[k][i if i < 11 else i - 5]
                    if i == 17:
                        values[k] = [v / 1024 for v in values[k]]
            self.samples.append(values)
            final = self.partial(i, 1)
            self.results.append(final)
            order = rank(final, i)
            self.order.append(order)
            scores = self.points[-1].copy()
            wins = self.wins[-1].copy()
            if i < 16:
                for pos, k in enumerate(order):
                    scores[k] += 10 - pos
                wins[order[0]] += 1
            self.points.append(scores)
            self.wins.append(wins)

    def partial(self, i, fraction):
        return {
            k: median(v[: max(1, round(len(v) * fraction))]) if v else None
            for k, v in self.samples[i].items()
        }

    def standings(self, i):
        return sorted(LANGS, key=lambda k: (-self.points[i][k], -self.wins[i][k], k))

    def export(self):
        with (self.out / "results.csv").open("w", newline="") as f:
            writer = csv.writer(f)
            writer.writerow(
                [
                    "round",
                    "workload",
                    "language",
                    "rank",
                    "median",
                    "unit",
                    "samples",
                    "p99_us_median",
                    "points",
                ]
            )
            for i, (title, _, unit) in enumerate(ROUNDS):
                for j, k in enumerate(self.order[i]):
                    val = self.results[i][k]
                    tail = median(pair[1] for pair in self.net[k][i - 11]) if 11 <= i <= 15 else ""
                    writer.writerow(
                        [
                            i + 1,
                            title,
                            k,
                            j + 1 if val is not None else "",
                            val if val is not None else "N/A",
                            unit,
                            len(self.samples[i][k]),
                            tail,
                            10 - j if i < 16 else 0,
                        ]
                    )
        with (self.out / "standings.csv").open("w", newline="") as f:
            writer = csv.writer(f)
            writer.writerow(["place", "language", "points", "round_wins"])
            for i, k in enumerate(self.standings(20)):
                writer.writerow([i + 1, k, self.points[-1][k], self.wins[-1][k]])
