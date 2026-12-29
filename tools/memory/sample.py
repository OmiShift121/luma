#!/usr/bin/env python3
"""Sample RSS, open descriptors, threads and CPU time of running Linux processes."""

import argparse
from contextlib import ExitStack
import json
import math
import os
import sys
import time


def read(directory, name):
    with os.fdopen(os.open(name, os.O_RDONLY, dir_fd=directory), "rb") as stream:
        return stream.read()


def kib(data, key):
    for line in data.splitlines():
        fields = line.split()
        if (len(fields) == 3 and fields[0] == key and fields[1].isdigit()
                and fields[2] == b"kB"):
            return int(fields[1])
    return None


def process_stat(raw):
    # The executable name can contain spaces, parentheses and arbitrary bytes.
    fields = raw.rsplit(b")", 1)[-1].split()
    if len(fields) < 20 or fields[0] in (b"Z", b"X"):
        raise ProcessLookupError("process exited")
    # Fields 3, 4, 14, 15, 20 and 22 in /proc/PID/stat.
    return {"state": fields[0].decode("ascii"), "ppid": int(fields[1]),
            "cpu_ticks": int(fields[11]) + int(fields[12]), "threads": int(fields[17]),
            "start_ticks": int(fields[19])}


def snapshot(directory):
    status = read(directory, "status")
    try:
        rss = kib(read(directory, "smaps_rollup"), b"Rss:")
    except (FileNotFoundError, PermissionError):
        rss = None
    source = "smaps_rollup"
    if rss is None:
        rss = kib(status, b"VmRSS:")
        source = "status"
    try:
        descriptors = os.open("fd", os.O_RDONLY | os.O_DIRECTORY, dir_fd=directory)
    except PermissionError:
        fds = None
    else:
        try:
            fds = len(os.listdir(descriptors))
        finally:
            os.close(descriptors)
    # Read stat last to discard a sample if the process exited mid-read.
    row = process_stat(read(directory, "stat"))
    return dict(row, rss_kib=rss, rss_source=source if rss is not None else None,
                vmhwm_kib=kib(status, b"VmHWM:"), fds=fds)


def publish(**row):
    print(json.dumps(row), flush=True)


class Monitor:
    def __init__(self, pid, stack):
        self.pid = pid
        # Use one directory handle throughout, even if the PID is reused.
        self.directory = os.open(f"/proc/{pid}", os.O_RDONLY | os.O_DIRECTORY)
        stack.callback(os.close, self.directory)
        self.first = self.last = None
        self.count = 0
        self.maxima = dict.fromkeys(("rss_kib", "vmhwm_kib", "fds", "threads"))

    def sample(self, start, quiet):
        try:
            row = snapshot(self.directory)
        except (FileNotFoundError, ProcessLookupError):
            if not self.count:
                raise ProcessLookupError(f"PID {self.pid} exited before the first sample")
            return False
        row["ms"] = round((time.monotonic() - start) * 1000, 3)
        if not self.first:
            self.first = row
        self.last = row
        self.count += 1
        for key, old in self.maxima.items():
            if row[key] is not None and (old is None or row[key] > old):
                self.maxima[key] = row[key]
        if not quiet:
            publish(kind="sample", pid=self.pid, **row)
        return True

    def finish(self, reason):
        ticks = self.last["cpu_ticks"] - self.first["cpu_ticks"]
        publish(kind="summary", pid=self.pid, reason=reason, samples=self.count,
                first=self.first, last=self.last, maxima=self.maxima,
                cpu_ms=round(ticks * 1000 / os.sysconf("SC_CLK_TCK"), 3))


def run(args):
    with ExitStack() as stack:
        pending = [Monitor(pid, stack) for pid in args.pid]
        start = time.monotonic()
        end = start + args.seconds if args.seconds else math.inf
        while pending:
            cycle = time.monotonic()
            for monitor in pending.copy():
                if not monitor.sample(start, args.summary_only):
                    monitor.finish("exited")
                    pending.remove(monitor)
            if not pending:
                break
            delay = min(end, cycle + args.interval_ms / 1000) - time.monotonic()
            if delay > 0:
                time.sleep(delay)
            if time.monotonic() >= end:
                for monitor in pending:
                    monitor.finish("duration")
                break


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pid", type=int, nargs="+", help="process IDs to observe")
    parser.add_argument("--interval-ms", type=int, default=250, help="minimum time between samples")
    parser.add_argument("--seconds", type=float, help="stop after this duration, default until exit")
    parser.add_argument("--summary-only", action="store_true", help="omit individual JSON samples")
    args = parser.parse_args()
    if not sys.platform.startswith("linux"):
        parser.error("this sampler needs Linux procfs")
    if len(set(args.pid)) != len(args.pid) or min(args.pid) <= 0:
        parser.error("specify distinct positive PIDs")
    if not 1 <= args.interval_ms <= 60000:
        parser.error("--interval-ms must be between 1 and 60000")
    if args.seconds is not None and not (0 < args.seconds < math.inf):
        parser.error("--seconds must be a positive finite duration")
    try:
        run(args)
    except OSError as exc:
        parser.exit(1, f"sample: {exc}\n")


if __name__ == "__main__":
    main()
