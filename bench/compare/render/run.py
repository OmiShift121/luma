"""Verify and time two cube renderers, a generator and trial division on Linux x86-64."""
import argparse
import json
import math
import os
from pathlib import Path
import platform
import random
import shutil
import statistics
import struct
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FRAMES = 1024
WORKLOADS = ("rays", "spans", "generator", "jump", "primes", "wheel")


def sine(phase):
    """Bhaskara's approximation on a 1,024-step circle."""
    x = phase % 512
    p = x * (512 - x)
    y = 16 * p * 1024 // (5 * 512 * 512 - 4 * p)
    return -y if phase & 512 else y


def unscale(value):
    return -((-value) // 1024) if value < 0 else value // 1024


def camera(phase):
    yaw = 105 + phase * 6
    pitch = 15 + unscale(sine(154 + phase * 3) * 88)
    s, c = sine(yaw), sine(yaw + 256)
    t, u = sine(pitch), sine(pitch + 256)
    axes = [(c, unscale(s * t), -unscale(s * u)),
            (0, u, t),
            (s, -unscale(c * t), unscale(c * u))]
    return [(-x, -y, -z) if z < 0 else (x, y, z) for x, y, z in axes]


def reference(axes):
    """Exact integer projection. Test each pixel against the three nested squares."""
    frame = bytearray(1600)
    for face, normal in enumerate(axes):
        h = 5 * normal[2] - 1024
        if h <= 0:
            continue
        # Project onto the other two axes without dividing by ray depth.
        tangents = [tuple(h * v - 5 * axis[2] * w for v, w in zip(axis, normal))
                    for index, axis in enumerate(axes) if index != face]
        for y in range(40):
            a, b, c = (axis[1] * (2 * y - 39) + axis[2] * 108
                       for axis in [normal, *tangents])
            for x in range(40):
                dx = 2 * x - 39
                d = normal[0] * dx + a
                if d <= 0:
                    continue
                edge = max(abs(tangents[0][0] * dx + b), abs(tangents[1][0] * dx + c))
                if edge <= 1024 * d:
                    frame[40 * y + x] = 3 * face + 1 + (edge > 870 * d) + (edge > 956 * d)
    return frame


def fixture(seed, steps, limit):
    data = bytearray(struct.pack("<3q", seed, steps, limit))
    frames = bytearray()
    for i in range(FRAMES):
        axes = camera(i)
        for axis in axes:
            data.extend(struct.pack("<3q", *axis))
        frames.extend(reference(axes))
    # The first 256 frames also have an independent recorded TinyKernel result.
    checksum = 0
    for pixel in frames[:256 * 1600]:
        checksum = (checksum * 33 + pixel) & 0xffffffff
    if checksum != 970090750:
        raise RuntimeError(f"reference camera checksum changed to {checksum}")
    data.extend(frames)
    return data


def generator(seed, steps):
    # The geometric series is integral. Reduce modulo (factor - 1) * modulus
    # before dividing to keep the reference small even for long runs.
    factor, increment, modulus = 1103515245, 12345, 1 << 31
    power = pow(factor, steps, modulus * (factor - 1))
    series = (power - 1) // (factor - 1)
    return (power * seed + increment * series) % modulus


def prime_count(limit):
    sieve = bytearray([1]) * (limit + 1)
    for p in range(2, math.isqrt(limit) + 1):
        if sieve[p]:
            for i in range(p * p, limit + 1, p):
                sieve[i] = 0
    return sum(sieve[2:])


def build(args, folder):
    driver = folder / "driver.o"
    subprocess.run([args.cc, "-std=c11", "-O2", "-c", HERE / "driver.c", "-o", driver],
                   check=True)
    commands = {
        "Luma": [str(args.luma.resolve()), "build", "--release", "--single-core", "--obj"],
        "GCC": [args.cc, "-std=c11", "-O3", "-c"],
        "Clang": [args.clang, "-std=c11", "-O3", "-c"],
        "Rust": [args.rustc, "--edition=2021", "--crate-type=staticlib",
                 "-C", "opt-level=3", "-C", "panic=abort"],
    }
    if args.native:
        for name in ("GCC", "Clang"):
            commands[name].append("-march=native")
        commands["Rust"].extend(["-C", "target-cpu=native"])
    if args.checked:
        for name in ("GCC", "Clang"):
            commands[name + "-trap"] = commands[name] + ["-ftrapv"]
        commands["Rust-checked"] = commands["Rust"] + ["-C", "overflow-checks=yes"]
    builds = {}
    for name, flags in commands.items():
        lang = name.split("-")[0]
        ext = {"Luma": "lm", "Rust": "rs"}.get(lang, "c")
        check = {"Luma": "on", "Rust": "off"}.get(lang, "signed overflow undefined")
        if "-" in name:
            check = "signed traps" if ext == "c" else "on"
        version_flag = "-V" if ext == "lm" else "--version"
        version = subprocess.check_output([flags[0], version_flag], text=True).splitlines()[0]
        print(f"{version}  {' '.join(flags[1:])}  overflow={check}", flush=True)
        obj = folder / (name + (".a" if ext == "rs" else ".o"))
        subprocess.run([*flags, HERE / f"workloads.{ext}", "-o", obj],
                       check=True, stdout=subprocess.DEVNULL)
        subprocess.run([args.cc, "-no-pie", "-Wl,-z,noexecstack", driver, obj,
                        "-lm", "-lpthread", "-ldl", "-o", folder / name], check=True)
        builds[name] = {"version": version, "flags": flags[1:], "overflow": check,
                        "samples_ns": {k: [] for k in WORKLOADS}}
    return builds


def run(args, folder):
    builds = build(args, folder)
    inputs = fixture(args.seed, args.steps, args.limit)
    want = [generator(args.seed + i, args.steps) for i in range(16)]
    want.append(prime_count(args.limit))
    order = list(builds)
    rng = random.Random(72)
    for i in range(args.n + 1):
        rng.shuffle(order)
        for name in order:
            output = subprocess.check_output([folder / name], input=inputs, timeout=30)
            fields = [int(v) for v in output.split()]
            times = fields[len(want):]
            if fields[:len(want)] != want or len(times) != len(WORKLOADS) or min(times) <= 0:
                raise RuntimeError(f"{name} returned {output!r}, expected {want} and six timings")
            if i:
                for key, elapsed in zip(WORKLOADS, times):
                    builds[name]["samples_ns"][key].append(elapsed)
    print(f"Verified {FRAMES * 1600:,} pixels and frame guards per renderer on every run, "
          f"first of 16 generator results={want[0]}, primes={want[-1]}")
    print(f"Median ms over {args.n} runs after one warmup")
    print(" " * 14 + "".join(f"{workload:>12}" for workload in WORKLOADS))
    for name, row in builds.items():
        medians = [statistics.median(row["samples_ns"][k]) / 1e6 for k in WORKLOADS]
        print(f"{name:<14}" + "".join(f"{v:12.4f}" for v in medians))
    if args.json:
        data = {"platform": platform.platform(), "cpus": sorted(os.sched_getaffinity(0)),
                "frames": FRAMES, "seed": args.seed, "steps": args.steps, "limit": args.limit,
                "generator": want[:-1], "prime_count": want[-1], "results": builds}
        args.json.write_text(json.dumps(data, indent=2) + "\n", encoding="utf8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build/luma")
    parser.add_argument("--cc", default=os.environ.get("GCC", "gcc"), help="GCC driver")
    parser.add_argument("--clang", default=os.environ.get("CLANG", "clang"))
    parser.add_argument("--rustc", default=os.environ.get("RUSTC", "rustc"))
    parser.add_argument("--native", action="store_true", help="enable native CPU tuning in C and Rust")
    parser.add_argument("--checked", action="store_true", help="add C and Rust overflow trap controls")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--steps", type=int, default=2000000)
    parser.add_argument("--limit", type=int, default=100000)
    parser.add_argument("-n", type=int, default=3, help="timed rounds after one warmup")
    parser.add_argument("--json", type=Path, help="save machine-readable samples and settings")
    args = parser.parse_args()
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        parser.error("these objects require a Linux x86-64 host")
    for tool in (str(args.luma.resolve()), args.cc, args.clang, args.rustc):
        if not shutil.which(tool):
            parser.error(f"compiler unavailable: {tool}. Specify --luma, --cc, --clang or --rustc.")
    if args.n < 1 or not 0 <= args.seed < 1 << 31:
        parser.error("use at least one round and a nonnegative 31-bit seed")
    if not 0 <= args.steps <= 100000000 or not 0 <= args.limit <= 10000000:
        parser.error("steps must be in 0..100000000 and limit in 0..10000000")
    with tempfile.TemporaryDirectory() as tmp:
        run(args, Path(tmp))


if __name__ == "__main__":
    main()
