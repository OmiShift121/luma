"""Check compute measurements when a child exits before procfs is sampled."""

import contextlib
import io
import sys
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "bench/race"), str(ROOT / "bench/compare")]

import measure
import run_all


def main():
    for status, expected in [
        (b"Name:\tapp\xff\nVmHWM:\t  4096 kB\n", 4096),
        (b"State:\tZ (zombie)\n", None),
        (b"VmHWM: \n", None),
        (b"VmHWM: unknown kB\n", None),
        (b"VmHWM: 19 MB\n", None),
    ]:
        with patch.object(Path, "read_bytes", return_value=status):
            assert measure.peak_rss_kib(1) == expected
            assert run_all.read_vmhwm_kib(1) == (expected or 0)
    for error in (FileNotFoundError, PermissionError, ProcessLookupError):
        with patch.object(Path, "read_bytes", side_effect=error):
            assert measure.peak_rss_kib(1) is None
            assert run_all.read_vmhwm_kib(1) == 0

    count = measure.WARM + measure.SAMPLES
    cmd = [sys.executable, "-c", f"for i in range({count + 1}): print(i)"]
    with patch.object(measure.kernels, "TESTS", ["test"]):
        for samples, expected in [([42, None], [42]), ([42, 68], [68]), ([None, None], [])]:
            stderr = io.StringIO()
            with patch.object(measure, "peak_rss_kib", side_effect=samples):
                with contextlib.redirect_stderr(stderr):
                    times, answers, memory = measure.measure_compute("test", cmd)
            assert len(times) == 1 and len(times[0]) == measure.SAMPLES
            assert answers == list(range(1, count + 1))
            assert memory == expected
            assert ("unavailable" in stderr.getvalue()) == (not expected)
        for code in ["print(0)", cmd[2] + "\nraise SystemExit(1)"]:
            try:
                measure.measure_compute("broken", [sys.executable, "-c", code])
            except ValueError:
                pass
            else:
                raise AssertionError("incomplete or failed benchmark accepted")


if __name__ == "__main__":
    main()
