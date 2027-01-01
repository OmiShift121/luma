#!/usr/bin/env python3
"""The same source gives the same program, whichever computer compiles it.

Builds every test and example for every target, twice, and compares the two. With
--write FILE the SHA-256 of each build is saved, and with --compare FILE it is checked against
the list another host wrote. Differences between hosts came from processor flags that the ARM64
translation of the compiler lost, from alignment inside routines that are copied as bytes, and
from statements the translation dropped.

Usage: same_bytes.py COMPILER [--write FILE | --compare FILE]
"""
import hashlib
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def main():
    luma = str(Path(sys.argv[1]).resolve())
    mode, name = (sys.argv[2:4] + [None, None])[:2]
    sources = sorted(p for d in ("tests/run", "tests/regressions", "tests/fs", "tests/net", "examples") for p in (ROOT / d).rglob("*.lm"))
    listed = subprocess.run([luma, "targets", "list"], capture_output=True, text=True).stdout
    targets = re.findall(r"^\s*([a-z][\w-]*)", listed, re.M)
    jobs = [(s, t, f) for s in sources for t in targets for f in ((), ("--release",))]

    def build(job):
        source, target, flags = job
        found = []
        with tempfile.TemporaryDirectory() as tmp:
            for n in range(2):
                out = Path(tmp, "x")
                # An empty home: packages installed on one of the hosts would make a difference.
                p = subprocess.run([luma, "build", str(source.relative_to(ROOT)), "-o", str(out), "--target", target, *flags],
                                   cwd=ROOT, env={**os.environ, "HOME": tmp}, capture_output=True, timeout=60)
                found.append(hashlib.sha256(out.read_bytes()).hexdigest() if p.returncode == 0 else f"exit {p.returncode}")
                out.unlink(missing_ok=True)
        label = " ".join((str(source.relative_to(ROOT)), target, *flags))
        return f"{label}: {found[0]}", found[0] == found[1]

    with ThreadPoolExecutor(8) as pool:
        results = list(pool.map(build, jobs))
    lines = [line for line, _ in results]
    bad = [f"two builds differ: {line}" for line, same in results if not same]
    if mode == "--write":
        Path(name).write_text("\n".join(lines) + "\n")
    elif mode == "--compare":
        other = set(Path(name).read_text().splitlines())
        bad += [f"differs from {name}: {line}" for line in lines if line not in other]
    print("\n".join(bad[:20]), end="\n" if bad else "")
    if bad:
        print(f"same_bytes: FAIL ({len(bad)} of {len(lines)})")
        return 1
    print(f"same_bytes: PASS ({len(lines)} builds{', same as ' + name if mode == '--compare' else ''})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
