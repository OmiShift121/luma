"""Build the actual programs and validate their output before saving timings."""

import argparse
import json
import os
import platform
import random
import subprocess as sp
import time
from pathlib import Path

import kernels

from build import EXT, LANGS, ROOT, SAMPLES, WARM, prepare, source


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


def cpu(out, core):
    out.mkdir(exist_ok=True, parents=True)
    os.chdir(out)
    kernels.inputs()
    rng = random.Random(379)
    order = LANGS.copy()
    rng.shuffle(order)
    results = {}
    count = WARM + SAMPLES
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
        for j in range(16):
            start = time.monotonic_ns()
            s = sp.check_output(run, timeout=None, stderr=sp.STDOUT)
            dt = (time.monotonic_ns() - start) / 1e6
            if s.strip() != b"42":
                raise ValueError((lang, s))
            if j:
                launches.append(dt)
        os.sched_setaffinity(0, allowed)
        file = tiny / {"java": "Race.class", "cs": "bin/race/Race.dll"}.get(e, "app")
        size = [file.stat().st_size] if cmd else []
        cmd, run = prepare(lang, folder, source(e))
        if cmd:
            sp.run(cmd, cwd=folder, stdout=sp.DEVNULL, check=True, timeout=120)
        # Timestamp flushed, newline-terminated checksums in the reader. Ignore
        # process launch and the first five results of each kernel.
        ticks, answers = [], []
        with sp.Popen([*prefix, *run], stdout=sp.PIPE, stderr=sp.STDOUT, bufsize=0) as proc:
            if proc.stdout.readline().strip() != b"0":
                raise ValueError(f"no start marker from {lang}")
            ticks.append(time.monotonic_ns())
            for i in range(len(kernels.TESTS) * count):
                buf = proc.stdout.readline()
                ticks.append(time.monotonic_ns())
                answers.append(int(buf))
                if i == len(kernels.TESTS) * count - 2:
                    status = Path(f"/proc/{proc.pid}/status").read_text()
                    rss = int(status.split("VmHWM:")[1].split()[0])
            if proc.wait(timeout=10):
                raise ValueError(f"{lang} failed")
        if reference is None:
            reference = answers
        if answers != reference:
            raise ValueError(
                (lang, [(i, x, y) for i, (x, y) in enumerate(zip(answers, reference)) if x != y][:5])
            )
        measurements = [
            [(ticks[j + 1] - ticks[j]) / 1e6 for j in range(i + WARM, i + count)]
            for i in range(0, len(answers), count)
        ]
        results[lang] = measurements + [launches, [rss], size, builds]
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
        luma=sp.check_output([ROOT / "build/luma", "-vV"], text=True),
    )
    save(out / "machine.json", versions)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--cpu", type=int, default=4)
    args = parser.parse_args()
    cpu(args.out.resolve(), args.cpu)
