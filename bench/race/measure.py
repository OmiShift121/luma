"""Build the actual programs and validate their output before saving timings."""

import argparse
import contextlib
import json
import os
import platform
import random
import socket
import struct
import subprocess as sp
import sys
import time
from pathlib import Path

import kernels

from build import EXT, LANGS, ROOT, SAMPLES, WARM, prepare, source

COMPUTE_TIMEOUT = 180
COMPUTE_LAUNCHES = 3
# Python 3.11 lacks the Linux x86-64 socket constant.
STAMP = getattr(socket, "SO_TIMESTAMPNS", 35)
TIMESPEC = struct.Struct("qq")


def save(path, obj):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(obj, indent=2) + "\n")
    tmp.replace(path)


def time_build(folder, e, cmd, prefix):
    samples = []
    if cmd:
        for value in [41, 43, 44, 45, 46, 42]:
            # Change a literal to force compilation while keeping dependencies hot.
            (folder / ("Race." + e)).write_text(source(e, tiny=True).replace("42", str(value)))
            start = time.monotonic_ns()
            sp.run([*prefix, *cmd], cwd=folder, stdout=sp.DEVNULL, check=True)
            dt = (time.monotonic_ns() - start) / 1e6
            if value != 41:
                samples.append(dt)
    return samples


def peak_rss_kib(pid):
    # A process can exit before the reader consumes the last buffered answers.
    # Its status may disappear or survive briefly without memory accounting.
    try:
        lines = Path(f"/proc/{pid}/status").read_bytes().splitlines()
    except OSError:
        return None
    for line in lines:
        fields = line.split()
        if len(fields) == 3 and fields[0] == b"VmHWM:" and fields[2] == b"kB":
            if fields[1].isdigit() and len(fields[1]) <= 20:
                return int(fields[1])
    return None


def clock_offset():
    # SO_TIMESTAMPNS uses realtime. Retry if preempted between clock reads.
    for _ in range(5):
        before = time.monotonic_ns()
        wall = time.time_ns()
        after = time.monotonic_ns()
        if after - before < 10_000:
            return wall - (before + after) // 2
    raise ValueError("could not compare realtime and monotonic clocks")


def checksum_lines(rx, lang, deadline):
    pending = b""
    previous = 0
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError
        rx.settimeout(remaining)
        data, control, flags, _ = rx.recvmsg(128, socket.CMSG_SPACE(TIMESPEC.size))
        if not data and not control and not flags:
            if pending:
                raise ValueError(f"{lang}: unterminated checksum")
            return
        stamps = [b for level, kind, b in control if (level, kind) == (socket.SOL_SOCKET, STAMP)]
        if flags or not data or len(stamps) != 1 or len(stamps[0]) != TIMESPEC.size:
            raise ValueError(f"{lang}: truncated output or missing timestamp: {data!r}")
        # Some runtimes write digits and newline separately. Time the newline.
        pending += data
        if len(pending) > 128:
            raise ValueError(f"{lang}: oversized checksum")
        if b"\n" not in pending:
            continue
        line, pending = pending.split(b"\n", 1)
        if pending:
            raise ValueError(f"{lang}: batched checksum writes")
        if not line.removeprefix(b"-").isdigit():
            raise ValueError(f"{lang}: invalid checksum: {line!r}")
        sec, nsec = TIMESPEC.unpack(stamps[0])
        tick = sec * 1_000_000_000 + nsec
        if tick <= previous:
            raise ValueError(f"{lang}: non-increasing checksum timestamps")
        previous = tick
        yield line, tick


@contextlib.contextmanager
def compute_output(lang, command):
    if platform.system() != "Linux" or platform.machine() not in ("x86_64", "aarch64"):
        raise RuntimeError("compute measurements require Linux x86-64 or ARM64")
    # SEQPACKET preserves write boundaries and signals EOF after queued writes.
    rx, tx = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    with rx, tx:
        rx.setsockopt(socket.SOL_SOCKET, STAMP, 1)
        tx.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 512 * 1024)
        deadline = time.monotonic() + COMPUTE_TIMEOUT
        offset = clock_offset()
        with sp.Popen(command, stdout=tx, stderr=sp.STDOUT) as proc:
            tx.close()
            try:
                yield proc, checksum_lines(rx, lang, deadline)
                if proc.wait(timeout=min(10, deadline - time.monotonic())):
                    raise ValueError(f"{lang} failed")
            except (TimeoutError, sp.TimeoutExpired) as exc:
                raise TimeoutError(f"{lang} compute timed out") from exc
            finally:
                if proc.returncode is None:
                    proc.kill()
        if abs(clock_offset() - offset) > 50_000:
            raise ValueError(f"{lang}: wall clock changed during measurement")


def measure_compute(lang, command):
    count = WARM + SAMPLES
    total = len(kernels.TESTS) * count
    ticks, answers, peaks = [], [], []
    with compute_output(lang, command) as (proc, lines):
        marker, start = next(lines, (None, None))
        if marker != b"0":
            raise ValueError(f"no start marker from {lang}")
        ticks.append(start)
        for i, (buf, tick) in enumerate(lines):
            if i >= total:
                raise ValueError(f"{lang}: extra checksum")
            ticks.append(tick)
            answers.append(int(buf))
            # Sample during warmup and after the final timed result.
            if i % count == WARM - 2 or i == total - 1:
                rss = peak_rss_kib(proc.pid)
                if rss is not None:
                    peaks.append(rss)
        if len(answers) != total:
            raise ValueError(f"{lang}: received {len(answers)} of {total} checksums")
    if not peaks:
        print(f"{lang} memory unavailable (no VmHWM sample)", file=sys.stderr)
    measurements = [
        [(ticks[j + 1] - ticks[j]) / 1e6 for j in range(i + WARM, i + count)]
        for i in range(0, total, count)
    ]
    return measurements, answers, [max(peaks)] if peaks else []


def measure_series(lang, command):
    """Keep every sample from independent launches, checking each result."""
    times, answers, peaks = measure_compute(lang, command)
    for _ in range(COMPUTE_LAUNCHES - 1):
        more, actual, rss = measure_compute(lang, command)
        if actual != answers:
            raise ValueError(f"{lang}: checksums changed between launches")
        for samples, batch in zip(times, more, strict=True):
            samples.extend(batch)
        peaks.extend(rss)
    return times, answers, [max(peaks)] if peaks else []


def cpu(out, core):
    out.mkdir(exist_ok=True, parents=True)
    os.chdir(out)
    kernels.inputs()
    rng = random.Random(379)
    order = LANGS.copy()
    rng.shuffle(order)
    results = {}
    prefix = ["taskset", "-c", str(core)]
    reference = None
    for lang in order:
        print("Measuring", lang, flush=True)
        folder = out / "programs" / lang
        e = EXT[lang]
        tiny = folder / "start"
        cmd, run = prepare(lang, tiny, source(e, tiny=True))
        builds = time_build(tiny, e, cmd, prefix)
        launches = []
        allowed = os.sched_getaffinity(0)
        os.sched_setaffinity(0, {core})
        try:
            for j in range(16):
                start = time.monotonic_ns()
                s = sp.check_output(run, timeout=None, stderr=sp.STDOUT)
                dt = (time.monotonic_ns() - start) / 1e6
                if s.strip() != b"42":
                    raise ValueError((lang, s))
                if j:
                    launches.append(dt)
        finally:
            os.sched_setaffinity(0, allowed)
        file = tiny / {"java": "Race.class", "cs": "bin/race/Race.dll"}.get(e, "app")
        size = [file.stat().st_size] if cmd else []
        cmd, run = prepare(lang, folder, source(e))
        if cmd:
            sp.run(cmd, cwd=folder, stdout=sp.DEVNULL, check=True, timeout=120)
        measurements, answers, memory = measure_series(lang, [*prefix, *run])
        if reference is None:
            reference = answers
        if answers != reference:
            raise ValueError(
                (lang, [(i, x, y) for i, (x, y) in enumerate(zip(answers, reference)) if x != y][:5])
            )
        results[lang] = measurements + [launches, memory, size, builds]
        save(out / "compute.json", results)
    save(out / "checksums.json", reference)
    versions = {}
    for cmd in [
        "gcc --version",
        "rustc --version",
        "go version",
        "zig version",
        "bun --version",
        "node --version",
        "python3 --version",
        "dotnet --version",
        "java -version",
    ]:
        versions[cmd.split()[0]] = sp.check_output(cmd.split(), stderr=sp.STDOUT, text=True).splitlines()[
            0
        ]
    versions.update(
        system=platform.platform(),
        cpu=Path("/proc/cpuinfo").read_text().split("model name")[1].splitlines()[0],
        core=core,
        compute_launches=COMPUTE_LAUNCHES,
        samples_per_launch=SAMPLES,
        luma=sp.check_output([ROOT / "build/luma", "-vV"], text=True),
    )
    save(out / "machine.json", versions)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--cpu", type=int, default=4)
    args = parser.parse_args()
    cpu(args.out.resolve(), args.cpu)
