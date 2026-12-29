"""Exercise the sampler against the Healthcheck watcher and HTTP reader."""

import argparse
from contextlib import ExitStack
import http.client
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from unittest.mock import patch

import sample

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "examples/healthcheck/tests"))
import soak

CLI = [sys.executable, "-B", Path(sample.__file__)]


def check_inputs():
    # A process name may itself contain closing parentheses and invalid UTF-8.
    stat = b"987 (weird) \xff) S 21 0 0 0 0 0 0 0 0 0 9 12 0 0 0 0 4 0 76"
    assert sample.process_stat(stat) == dict(state="S", ppid=21, cpu_ticks=21, threads=4,
                                            start_ticks=76)
    assert sample.kib(b"VmHWM: 32 MB", b"VmHWM:") is None
    status = b"Name: app\xff\nVmRSS: 113 kB\nVmHWM: 124 kB\n"
    with patch.object(sample, "read", side_effect=[status, PermissionError(), stat]), \
            patch.object(os, "open", side_effect=PermissionError()):
        row = sample.snapshot(0)
        assert row["rss_source"] == "status" and row["rss_kib"] == 113
        assert row["vmhwm_kib"] == 124 and row["fds"] is None

    pid = str(os.getpid())
    for args, expected in [(["-1"], 2), ([pid, pid], 2), (["99999999"], 1),
                           ([pid, "--interval-ms", "0"], 2), ([pid, "--seconds", "nan"], 2)]:
        proc = subprocess.run([*CLI, *args], capture_output=True, timeout=3)
        assert proc.returncode == expected and b"Traceback" not in proc.stderr, proc
    row = json.loads(subprocess.check_output([*CLI, pid, "--seconds", ".05", "--summary-only"],
                                             timeout=3))
    assert row["kind"] == "summary" and row["reason"] == "duration" and row["samples"] >= 1


def rows(path):
    # The last line may still be in flight.
    return [json.loads(line) for line in path.read_bytes().split(b"\n")[:-1]]


def wait_for(path, monitor, pid, after, fds=None):
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline:
        for row in rows(path)[after:]:
            if row["kind"] == "sample" and row["pid"] == pid and (fds is None or row["fds"] == fds):
                return row
        if monitor.poll() is not None:
            break
        time.sleep(.01)
    raise AssertionError((pid, fds, rows(path)[-4:]))


def exercise(root, luma):
    watch, server = soak.binaries(luma, root, "x86_64")
    (root / "state").write_text("ready\n")
    (root / "checks.conf").write_text("app ready ready state\nfile min-bytes 1 state\n")
    log = root / "samples.jsonl"
    with log.open("wb") as output, ExitStack() as cleanup:
        with soak.running(root, watch, server) as (addr, watcher, reader):
            pids = [watcher.pid, reader.pid]
            monitor = subprocess.Popen([*CLI, *map(str, pids), "--interval-ms", "10",
                                        "--seconds", "15"], stdout=output)
            cleanup.callback(monitor.wait)
            cleanup.callback(monitor.kill)
            first = wait_for(log, monitor, reader.pid, 0)
            baseline = first["fds"]
            assert baseline == len(list(Path(f"/proc/{reader.pid}/fd").iterdir()))
            with ExitStack() as clients:
                for _ in range(6):
                    client = http.client.HTTPConnection(*addr, timeout=3)
                    clients.callback(client.close)
                    client.request("GET", "/health", headers={"Connection": "keep-alive"})
                    response = client.getresponse()
                    assert response.status == 200 and json.loads(response.read())["failed"] == 0
                wait_for(log, monitor, reader.pid, len(rows(log)), baseline + 6)
            wait_for(log, monitor, reader.pid, len(rows(log)), baseline)
            result = soak.sample(addr, watcher, reader, .3, 40)
            assert result["requests"] >= 1
        assert monitor.wait(timeout=4) == 0

    for pid in pids:
        series = [row for row in rows(log) if row["pid"] == pid]
        *samples, summary = series
        assert summary["kind"] == "summary" and summary["reason"] == "exited"
        assert summary["samples"] == len(samples) and summary["cpu_ms"] >= 0
        assert len({row["start_ticks"] for row in samples}) == 1
        assert all(row["ppid"] == os.getpid() and row["threads"] >= 1 for row in samples)
        for name, value in summary["maxima"].items():
            observed = [row[name] for row in samples if row[name] is not None]
            assert observed and value == max(observed), (name, value)
        print("PASS", "watcher" if pid == watcher.pid else "HTTP reader", summary["maxima"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build/luma")
    args = parser.parse_args()
    if not __debug__:
        parser.error("enable Python assertions")
    check_inputs()
    with tempfile.TemporaryDirectory() as tmp:
        exercise(Path(tmp), args.luma.resolve())
