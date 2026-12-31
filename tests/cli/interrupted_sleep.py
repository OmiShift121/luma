"""Verify Linux os.sleepMs resumes with the remaining interval after EINTR."""

from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile


def check(compiler, work):
    source = work / "sleep.lm"
    source.write_text('import * as os from "os";\nfunction main() { os.sleepMs(100); }\n')
    # Model a signal after 90 ms. Check the syscall arguments directly so
    # scheduling delays and emulator startup cannot make a short sleep pass.
    remaining = struct.pack("<qq", 0, 10_000_000).hex()
    interrupt = f"inject=nanosleep:error=EINTR:when=1:poke_exit=@arg2={remaining}"
    for target, runner in (("x86_64", []), ("linux-arm64", ["qemu-aarch64"])):
        exe = work / target
        subprocess.run([compiler, "build", "--target", target, "--release", source, "-o", exe],
                       check=True, timeout=30)
        trace = subprocess.run(["strace", "-e", "trace=nanosleep", "-e", interrupt, *runner, exe],
                               capture_output=True, text=True, check=True, timeout=10).stderr
        intervals = [int(ns) for ns in re.findall(r"nanosleep\(\{tv_sec=0, tv_nsec=(\d+)\}", trace)]
        if intervals != [100_000_000, 10_000_000]:
            raise AssertionError((target, trace))
        print("PASS", target, "resumed the remaining 10 ms")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]).resolve(), Path(tmp))
