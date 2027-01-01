#!/usr/bin/env python3
"""Compile every test and example for every target. A program a target cannot support has to end
in an error message, never in a crash or a hang.

Usage: no_crash.py COMPILER [TARGET...]
"""
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def main():
    luma = str(Path(sys.argv[1]).resolve())
    targets = sys.argv[2:]
    if not targets:
        text = subprocess.run([luma, "targets", "list"], capture_output=True, text=True).stdout
        targets = [t for t in re.findall(r"^\s*([a-z][\w-]*)", text, re.M)]
    sources = sorted(p for d in ("tests/run", "tests/regressions", "tests/runtime", "examples") for p in (ROOT / d).rglob("*.lm"))
    if not targets or not sources:
        sys.exit("no_crash: nothing to compile")

    with tempfile.TemporaryDirectory(prefix="luma-crash-") as tmp:
        def compile_one(job):
            number, source, target = job
            out = Path(tmp, str(number))
            p = subprocess.Popen([luma, "build", str(source), "-o", str(out), "--target", target],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                message = p.communicate(timeout=20)[0]
            except subprocess.TimeoutExpired:
                p.kill()                 # not waited for: macOS can take minutes to release a crashed process
                return f"{target} {source.relative_to(ROOT)}: no result after 20 s"
            out.unlink(missing_ok=True)
            if p.returncode < 0 or p.returncode > 2:
                return f"{target} {source.relative_to(ROOT)}: exit {p.returncode}"
            if p.returncode and not message:
                return f"{target} {source.relative_to(ROOT)}: failed without a message"
            return None

        jobs = [(i, s, t) for i, (s, t) in enumerate((s, t) for t in targets for s in sources)]
        with ThreadPoolExecutor(4) as pool:
            bad = [r for r in pool.map(compile_one, jobs) if r]
    for line in bad[:20]:
        print(line)
    if bad:
        sys.exit(f"no_crash: FAIL, {len(bad)} of {len(jobs)}")
    print(f"no_crash: PASS ({len(sources)} programs, {len(targets)} targets)")


if __name__ == "__main__":
    main()
