"""Full compiler: distinguish reversed string ranges from invalid endpoints."""
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


CASES = {
    "reversed": "slice start 4 is after end 1",
    "zero": "slice start 5 is after end 0",
    "end": "index 9, length 5",
    "start": "index 6, length 5",
    "negative": "index -1, length 5",
}


def check(compiler, out, target, runner, release):
    source = Path(__file__).with_suffix(".lm")
    flags = ["--release"] if release else []
    if target:
        flags += ["--target", target]
    subprocess.run([compiler, "build", *flags, source.name, "-o", out], cwd=source.parent,
                   check=True, stdout=subprocess.DEVNULL, timeout=20)
    for case, detail in CASES.items():
        result = subprocess.run([*runner, out, case], cwd=out.parent, capture_output=True,
                                text=True, timeout=5)
        location = "in function 'cut'" if release else "at slice_bounds.lm:4:"
        want = f"index out of bounds ({detail}) {location}"
        assert result.returncode == 101 and not result.stdout and want in result.stderr, (
            target, flags, case, result)


if __name__ == "__main__":
    targets = [(None, [])]
    if sys.platform == "linux" and platform.machine() == "x86_64" and shutil.which("qemu-aarch64"):
        targets.append(("linux-arm64", ["qemu-aarch64"]))
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / ("cut.exe" if sys.platform == "win32" else "cut")
        for target, runner in targets:
            for release in (False, True):
                check(Path(sys.argv[1]).resolve(), out, target, runner, release)
    print("PASS reversed string slices and ordinary endpoint diagnostics")
