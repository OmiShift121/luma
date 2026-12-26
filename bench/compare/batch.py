"""Shared build flags and ready/go protocol for single-threaded comparisons."""

import os
from pathlib import Path
import subprocess
import threading
import time


EXE = ".exe" if os.name == "nt" else ""
LUMA = Path(__file__).resolve().parents[2] / "build" / ("luma" + EXE)


def build(args, directory, source):
    programs = {}
    for name, compiler in (("Luma", args.luma), ("Before", args.baseline)):
        if compiler:
            binary = directory / (name + EXE)
            subprocess.run([compiler.resolve(), "build", "--release", "--single-core",
                            source.with_suffix(".lm"), "-o", binary], check=True)
            programs[name] = binary
    programs["Rust"] = directory / ("Rust" + EXE)
    subprocess.run(["rustc", "-C", "opt-level=3", "-C", "target-cpu=native",
                    source.with_suffix(".rs"), "-o", programs["Rust"]], check=True)
    return programs


def timed_run(directory, cmd, expected):
    with subprocess.Popen(cmd, cwd=directory, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
        timer = threading.Timer(60, child.kill)
        timer.start()
        try:
            if child.stdout.readline().strip() != b"ready":
                raise RuntimeError(f"{cmd}: setup failed")
            start = time.perf_counter_ns()
            child.stdin.write(b"go\n")
            child.stdin.flush()
            result = child.stdout.readline().strip()
            elapsed = time.perf_counter_ns() - start
            if child.wait() or result != str(expected).encode():
                raise RuntimeError(f"{cmd}: expected {expected}, got {result!r} (exit {child.returncode})")
            return elapsed
        finally:
            timer.cancel()
            if child.poll() is None:
                child.kill()
