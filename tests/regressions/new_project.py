#!/usr/bin/env python3
"""`luma new` writes the target of this computer into luma.toml, so that `luma run` works at once.

On ARM64 Linux it wrote x86_64, and `luma run` refused to start the program.

Usage: new_project.py COMPILER
"""
import subprocess
import sys
import tempfile
from pathlib import Path


def main():
    luma = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory() as tmp:
        for command in (["new", "demo"], ["run"], ["run", "--release"]):
            where = Path(tmp) if command[0] == "new" else Path(tmp, "demo")
            p = subprocess.run([luma, *command], cwd=where, capture_output=True, text=True, timeout=60)
            if p.returncode:
                print(f"luma {' '.join(command)}: exit {p.returncode}\n{p.stdout}{p.stderr}")
                print(Path(tmp, "demo", "luma.toml").read_text())
                return 1
    print("new_project: PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
